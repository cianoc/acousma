# Acousma Plan 1: Walking Skeleton Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** The thinnest end-to-end path through the whole system: a `defsynth` written in Lisp compiles to Odin, builds to a shared library, loads into an out-of-process engine over shared memory, plays sample-accurately in real time on macOS, and renders the same score offline to a WAV that matches a Lisp reference implementation.

**Architecture:** Three deliverables in one repository. The engine is an Odin executable with a control thread and an RT (audio) thread joined by SPSC rings, a null driver for offline rendering and a miniaudio driver for real time. The client library is an Odin shared library with a C ABI that attaches to the engine's shared memory. The Lisp side (SBCL) loads the client library through CFFI, launches the engine process, compiles synth definitions to Odin and builds them with the `odin` executable.

**Tech Stack:** Odin (pinned release, see Global Constraints), `vendor:miniaudio`, `core:sys/posix`, `core:testing`; SBCL with ASDF, CFFI, bordeaux-threads, ironclad (SHA-256), uiop, Parachute; GNU make.

**Spec:** `docs/spec.md` (exported from the design doc). Plan 1 implements the parts of these spec sections listed under "Scope" below; everything else is deferred to later plans. Where this plan and the spec disagree, the spec wins unless this plan says "Spec note".

## Scope

In this plan:
- Spec "Process and thread architecture": engine process, control and RT threads, SPSC rings in shared memory, the wake-up socket, the garbage ring with its overflow list, one client.
- Spec "Synthdef ABI": `Synth_Desc`, `Port_Desc`, `Process_Ctx`, `Event_Header`, `Engine_Services` (empty function table plus `get_extension` returning nil), versioning checks, RTLD_NOW loading.
- Spec "Starting and ending mid-block": `start`, `frames`, sample-accurate start, set and free.
- Spec "Time": int64 sample time; scheduled times mean speaker time (output latency compensated); late events play at the next block with a late notification.
- Spec "Compiler pipeline": graph IR, content hash, Odin emission, build, cache. Only per-sample fused loops; no rate inference, SIMD or regions yet.
- Spec "Audio backends": null and miniaudio drivers, the block adapter, offline rendering to WAV (f32 and f64).
- Spec "Errors" and "Clients": structured errors, request IDs and futures.

Not in this plan (later plans): groups (all nodes are appended to one root list), clocks and beats, buses other than hardware outputs, buffers, NaN protection, FTZ/DAZ setup, lifecycle gate and envelopes, multiple clients, OSC, the timing DLL filter, code-page pre-touching, memory locking, schema-generated bindings.

## Global Constraints

- Odin: the release named in `tools/odin-version` (start with `dev-2026-12`, the version measured in the spec). Every Odin build reads flags from `tools/odin-flags-<os>` (written in Task 1).
- Platform: macOS on Apple Silicon (arm64) first. Linux must keep building (`make` on Linux) but is only tested after macOS passes. Shared libraries are `.dylib` on macOS and `.so` on Linux; all code gets the extension from one helper per language.
- Audio is f64 and planar inside the engine. Device I/O is f32 interleaved, converted at the driver boundary.
- Block size: a power of two, default 64, fixed at engine start. Sample rate: default 48000, fixed at engine start.
- The RT thread never allocates, locks, waits, makes system calls or touches the dynamic loader.
- Wire format: little-endian, exactly as in Task 4. Message header is 16 bytes: `size u32` (whole message), `type u16`, `flags u16`, `request_id u64`.
- `SYNTH_ABI_VERSION :: 1`; `PROTOCOL_VERSION :: 1`.
- Node IDs: `client_id << 48 | counter`; the single client in this plan has client ID 1.
- Lisp tests use Parachute; Odin tests use `core:testing`. All tests run from the repository root via `make test`.
- No path is assumed to be on `PATH`: the Lisp side reads the Odin executable from `*odin-path*` (default: env `ODIN_PATH`, else `"odin"`) and the engine executable from `*engine-path*` (default `build/acousma-engine` under the repository). Foreign libraries are loaded by a function called at boot, never at compile or load time, so a saved Lisp image works (the release form is one Lisp image per platform).

## Review Focus

1. **The engine dies while Lisp waits on a future.** Expected: every pending future fails within 1 s with an `engine-gone` condition; nothing hangs. Test in Task 12.
2. **An event scheduled in the past.** Expected: it takes effect at offset 0 of the next block and a late notification reports by how many samples. Test in Task 14.
3. **Device callbacks of varying size** (CoreAudio can change the frame count between calls). Expected: output identical to the null driver's for the same frames. Test in Task 11.
4. **A bad synthdef library** (wrong ABI version, struct too small, missing symbol, CPU features absent). Expected: a structured error naming the file; the engine keeps running. Test in Task 5.
5. **The client floods the command ring.** Expected: sends never drop or corrupt a message; the Lisp sender waits (bounded backoff) until space frees. Test in Task 3 and Task 12.

---

## Repository layout

```
Makefile
tools/odin-version                 # e.g. dev-2026-12
tools/odin-flags-darwin            # one flag per line, written in Task 1
tools/odin-flags-linux
engine/abi/abi.odin                # package abi: ABI structs and constants (shared with synthdefs)
engine/abi/abi_test.odin
engine/core/ring.odin              # package core: SPSC byte ring
engine/core/protocol.odin          # wire messages: encode/decode
engine/core/loader.odin            # synthdef loading and checks
engine/core/engine.odin            # Engine, Node, rt_process_block (single-threaded heart)
engine/core/control.odin           # control thread, RT message handling, garbage
engine/core/shm.odin               # shared region layout, create/attach, timing record (seqlock)
engine/core/wav.odin               # WAV writer and reader (f32, f64)
engine/core/*_test.odin
engine/driver/adapter.odin         # package driver: block adapter
engine/driver/null.odin
engine/driver/miniaudio.odin
engine/driver/adapter_test.odin
engine/main/main.odin              # package main: the engine executable
engine/testdata/fixture/fixture.odin     # hand-written synthdefs used by Odin tests
engine/testdata/bad_abi/bad_abi.odin     # abi_version = 99
engine/tests/e2e_test.odin         # launches the engine executable through the client library
client/client.odin                 # package client: C-ABI shared library ac_*
lisp/acousma.asd
lisp/src/…                         # see Tasks 12–14
lisp/tests/…
tests/golden/test-tone-48k-64.wav  # golden render, f64 WAV
docs/spec.md
```

Build products go to `build/`: `build/acousma-engine`, `build/libacousma_client.<ext>`, `build/fixtures/<name>.<ext>`.

---

### Task 1: Repository scaffold and macOS build spike

Settles the Odin flags that work on macOS for synthdef libraries, before anything depends on them.

**Files:**
- Create: `Makefile`, `tools/odin-version`, `tools/odin-flags-darwin`, `tools/odin-flags-linux`, `.gitignore` (`build/`), `engine/testdata/fixture/fixture.odin` (minimal version), `engine/tests/spike_test.odin`

**Interfaces:**
- Produces: `make engine`, `make client`, `make fixtures`, `make test-odin`, `make test-lisp`, `make test` (runs both). `make fixtures` builds every directory under `engine/testdata/` to `build/fixtures/<dirname>.<ext>` with `-build-mode:dll -collection:engine=engine` plus the flags file. Flag files hold one flag per line; the Makefile and the Lisp compiler both read them.

- [ ] **Step 1: Write the spike test** `engine/tests/spike_test.odin`: `test_dylib_loads_with_rtld_now` opens `build/fixtures/fixture.<ext>` with `posix.dlopen(path, {.NOW, .LOCAL})`, looks up `synth_descriptors`, calls it, and asserts `count == 1`.
- [ ] **Step 2: Write the minimal fixture** exporting `synth_descriptors :: proc "c" (count: ^int) -> rawptr` that sets `count^ = 1` (the real descriptor comes in Task 2).
- [ ] **Step 3: Find the flag set.** Try, in order, adding each to `-build-mode:dll -o:speed`: `-no-thread-local`, `-default-to-nil-allocator`, `-no-crt`, and eager binding (`-extra-linker-flags:"-Wl,-bind_at_load"` on macOS, `-extra-linker-flags:"-Wl,-z,now"` on Linux). Keep each flag that builds and passes Step 4. If `-no-crt` is refused on Darwin, leave it out and note it in the flags file as a comment line (`# -no-crt unsupported on darwin`). Write the result to `tools/odin-flags-darwin`.
- [ ] **Step 4: Run** `make fixtures test-odin`. Expected: `test_dylib_loads_with_rtld_now` passes.
- [ ] **Step 5: Time it.** `time make fixtures` with the chosen flags; record the build time of the fixture in a comment at the top of the flags file (the spec expects roughly 70–150 ms per build on a desktop).
- [ ] **Step 6: Commit** `chore: scaffold repo; settle Odin dylib flags for macOS`.

---

### Task 2: ABI package

**Files:**
- Create: `engine/abi/abi.odin`, `engine/abi/abi_test.odin`
- Modify: `engine/testdata/fixture/fixture.odin` (real descriptors)

**Interfaces:**
- Produces (package `abi`; natural alignment, no `#packed`):
  - `SYNTH_ABI_VERSION :: 1`
  - `Synth_Desc`, `Port_Desc`, `Process_Ctx`, `Event_Header`, `Engine_Services` exactly as in the spec's "Synthdef ABI" code block, with `struct_size` as the first field of `Synth_Desc`, `Process_Ctx` and `Engine_Services`.
  - `Param_Desc :: struct { name: cstring, default_value: f64, min, max: f64 }` (more metadata in later plans; append only).
  - `Load_Env :: struct { struct_size: u32, sample_rate: f64, block_size: int }`
  - `Start_Args :: struct { struct_size: u32, count: int, indices: [^]u16, values: [^]f64 }`
  - Event types: `EVENT_PARAM :: 1` — payload `value: f64`, header `port` = parameter index, header `size` = 32.
  - CPU feature bits: `CPU_NEON :: 1 << 0`, `CPU_SSE42 :: 1 << 1`, `CPU_AVX2 :: 1 << 2`, `CPU_FMA :: 1 << 3`.
  - `PORT_SUM :: 0`, `PORT_REPLACE :: 1`.
- The fixture library now exports two synthdefs:
  - `"fixture_level"`: one parameter `level` (default 0.5), one out port (1 channel, fixed bus 0, sum). Writes `level` to every frame in `[start, start + frames)`, switching value at each `EVENT_PARAM` offset.
  - `"fixture_ramp"`: no parameters, one out port (1 channel, fixed bus 0, sum). Writes `f64(ctx.sample_time + i)` at frame `i`, so tests can read exact timing from the output.

- [ ] **Step 1: Write failing tests** in `abi_test.odin`:
  - `test_event_header_is_24_bytes`: `size_of(abi.Event_Header) == 24`.
  - `test_struct_size_first`: `offset_of(abi.Synth_Desc, struct_size) == 0`, same for `Process_Ctx` and `Engine_Services`.
  - `test_event_header_layout`: offsets `size 0, type 2, flags 4, port 6, offset 8, frac 12, node_id 16`.
- [ ] **Step 2: Run** `make test-odin`. Expected: FAIL (package missing).
- [ ] **Step 3: Implement** `engine/abi/abi.odin` and update the fixture to export both descriptors.
- [ ] **Step 4: Run** `make fixtures test-odin`. Expected: PASS; the Task 1 spike test now asserts `count == 2`.
- [ ] **Step 5: Commit** `feat(abi): ABI v1 structs and fixture synthdefs`.

---

### Task 3: SPSC byte ring

One ring type for both shared-memory (cross-process) and in-process queues. It holds no pointers, so it can live in shared memory.

**Files:**
- Create: `engine/core/ring.odin`, `engine/core/ring_test.odin`

**Interfaces:**
- Produces (package `core`):
  - `Ring :: struct` — `head: u64` and `tail: u64` each on their own 64-byte cache line (atomic, monotonically increasing byte counts), `capacity: u64` (power of two), followed in memory by the data area. `ring_bytes_needed(capacity: u64) -> int`.
  - `ring_init(r: ^Ring, capacity: u64)`
  - `ring_write(r: ^Ring, msg: []u8) -> bool` — writes one message (4-byte length prefix, padded to 8 bytes); returns false without writing anything if there is not enough space. Never blocks. A message never wraps: if it doesn't fit before the end, the writer writes a wrap marker (length `0xFFFFFFFF`) and continues at offset 0.
  - `ring_read(r: ^Ring, out: []u8) -> (n: int, ok: bool)` — copies the next message; `ok == false` when empty. If `out` is too small, returns `ok = false, n = needed` and leaves the message.
  - `ring_free_space(r: ^Ring) -> u64`
  - Memory order: writer stores data, then `head` with release; reader loads `head` with acquire, then reads data, then stores `tail` with release.

- [ ] **Step 1: Write failing tests:**
  - `test_ring_roundtrip`: capacity 256; write `"abc"`, read back `"abc"`; then empty.
  - `test_ring_full_returns_false`: capacity 64; write 24-byte messages until `ring_write` is false; the number written is 2 (each takes 4 + 24 padded to 32); reading one then allows one more write.
  - `test_ring_wraps`: capacity 128; 1,000 messages of lengths cycling 1..60 written and read alternately; every message reads back intact.
  - `test_ring_two_threads`: capacity 4096; a writer thread sends 1,000,000 messages each holding its sequence number (u64), retrying on false; the reader checks the sequence is exactly 0..999,999 with none missing or repeated.
- [ ] **Step 2: Run** `make test-odin`. Expected: FAIL.
- [ ] **Step 3: Implement** `ring.odin` with `core:sync` atomics.
- [ ] **Step 4: Run** `make test-odin`. Expected: PASS (run `test_ring_two_threads` 5 times in a row; all pass).
- [ ] **Step 5: Commit** `feat(core): SPSC byte ring`.

---

### Task 4: Wire protocol (Odin side)

**Files:**
- Create: `engine/core/protocol.odin`, `engine/core/protocol_test.odin`

**Interfaces:**
- Produces: `PROTOCOL_VERSION :: 1`; `Msg_Header :: struct { size: u32, type: u16, flags: u16, request_id: u64 }` (16 bytes); a tagged union `Command` and `Reply` with `decode_command(bytes: []u8) -> (Command, bool)` and `encode_reply(buf: []u8, r: Reply) -> int` (bytes written, 0 if `buf` too small). Strings are `u16` length + UTF-8 bytes, decoded as slices into the message (no allocation).
- Commands (client → engine):

| type | name | payload |
|---|---|---|
| 1 | HELLO | `protocol_version u32` |
| 2 | LOAD_SYNTHDEF | `path str` |
| 3 | NEW_NODE | `node_id u64, def_name str, time i64, frac f64, count u16, then count × (index u16, value f64)` |
| 4 | SET_PARAM | `node_id u64, time i64, frac f64, index u16, value f64` |
| 5 | FREE_NODE | `node_id u64, time i64, frac f64` |
| 6 | RENDER | `until i64, path str, format u8` (0 = f32, 1 = f64; null driver only) |
| 7 | QUIT | — |

  `time` is speaker time in samples; `-1` means "as soon as possible" (no late notification).
- Replies (engine → client), `request_id` echoes the command's:

| type | name | payload |
|---|---|---|
| 100 | OK | — |
| 101 | HELLO_OK | `client_id u16, protocol_version u32, sample_rate f64, block_size u32, num_outputs u32, output_latency i64` |
| 102 | ERROR | `kind u16, node_id u64, message str` |
| 103 | LATE (request_id 0) | `node_id u64, late_by i64` |

  Error kinds: `1 bad_message, 2 protocol_version, 3 load_failed, 4 unknown_synthdef, 5 unknown_node, 6 bad_param, 7 not_offline, 8 io_error`.

- [ ] **Step 1: Write failing tests** with these exact byte vectors (hex):
  - `test_decode_hello`: `14 00 00 00 01 00 00 00 01 00 00 00 00 00 00 00 01 00 00 00` → HELLO, request_id 1, version 1.
  - `test_decode_free_node`: `28 00 00 00 05 00 00 00 07 00 00 00 00 00 00 00 02 00 00 00 00 00 01 00 a0 0f 00 00 00 00 00 00 00 00 00 00 00 00 00 00` → FREE_NODE, request_id 7, node `0x0001000000000002`, time 4000, frac 0.
  - `test_decode_new_node`: `3f 00 00 00 03 00 00 00 09 00 00 00 00 00 00 00 01 00 00 00 00 00 01 00 09 00 74 65 73 74 2d 74 6f 6e 65 64 00 00 00 00 00 00 00 00 00 00 00 00 00 e0 3f 01 00 00 00 00 00 00 00 00 80 6b 40` → NEW_NODE, request_id 9, node `0x0001000000000001`, def `"test-tone"`, time 100, frac 0.5, one param (index 0, 220.0).
  - `test_decode_rejects_truncated`: each vector with its last byte removed → `ok == false`.
  - `test_encode_error_roundtrip`: encode ERROR(kind 5, node 3, "no such node") and decode the header and fields back.
- [ ] **Step 2: Run** `make test-odin`. Expected: FAIL.
- [ ] **Step 3: Implement** `protocol.odin`.
- [ ] **Step 4: Run** `make test-odin`. Expected: PASS.
- [ ] **Step 5: Commit** `feat(core): wire protocol v1`.

---

### Task 5: Synthdef loader

**Files:**
- Create: `engine/core/loader.odin`, `engine/core/loader_test.odin`, `engine/testdata/bad_abi/bad_abi.odin`

**Interfaces:**
- Consumes: package `abi` (Task 2).
- Produces:
  - `Loaded_Def :: struct { desc: ^abi.Synth_Desc, lib: rawptr, shared: rawptr, refcount: int }` (one per synthdef in a library; the library handle is refcounted separately).
  - `Load_Error :: enum { None, Open_Failed, No_Descriptors, Abi_Mismatch, Struct_Too_Small, Cpu_Features_Missing }`
  - `load_library(path: string, env: ^abi.Load_Env, out: ^[dynamic]^Loaded_Def) -> (Load_Error, string)` — `dlopen(path, RTLD_NOW | RTLD_LOCAL)`; looks up `synth_descriptors`; for each descriptor checks `abi_version == SYNTH_ABI_VERSION`, `struct_size >= size_of(abi.Synth_Desc)` as of v1, and `cpu_features & ~host_cpu_features() == 0`; allocates `shared_size(sample_rate)` bytes (aligned 64) and calls `load`. The string is a human-readable message naming the file and the failed check.
  - `host_cpu_features() -> u64` — NEON on arm64; SSE4.2/AVX2/FMA from `core:sys/info` on x86-64.
  - `dylib_ext() -> string`.

- [ ] **Step 1: Write failing tests:**
  - `test_load_fixture`: loads `build/fixtures/fixture.<ext>`; two defs named `fixture_level` and `fixture_ramp`.
  - `test_load_missing_file`: returns `Open_Failed`; message contains the path.
  - `test_load_bad_abi`: `build/fixtures/bad_abi.<ext>` returns `Abi_Mismatch`; message contains `"99"`.
  - `test_load_missing_symbol`: a library without `synth_descriptors` (build `engine/testdata/no_symbol/` exporting nothing) returns `No_Descriptors`.
  - `test_load_cpu_features`: a fixture whose descriptor sets `cpu_features = 1 << 63` returns `Cpu_Features_Missing`. (Put it in `engine/testdata/bad_cpu/`.)
- [ ] **Step 2: Run** `make fixtures test-odin`. Expected: FAIL.
- [ ] **Step 3: Implement** `loader.odin` and the bad fixtures.
- [ ] **Step 4: Run** `make fixtures test-odin`. Expected: PASS.
- [ ] **Step 5: Commit** `feat(core): synthdef loader with version and CPU checks`.

---

### Task 6: Engine core (single-threaded)

The heart: sample-accurate start, set and free in one block-processing function, testable without threads.

**Files:**
- Create: `engine/core/engine.odin`, `engine/core/engine_test.odin`

**Interfaces:**
- Consumes: `Loaded_Def`, `load_library` (Task 5); `abi` types.
- Produces:
  - `Engine_Config :: struct { sample_rate: f64, block_size: int, num_outputs: int, max_nodes: int /*1024*/, max_pending: int /*4096*/, output_latency: i64 }`
  - `Node :: struct { id: u64, def: ^Loaded_Def, state: rawptr, start_time: i64, start_frac: f64, end_time: i64 /* -1 = none */, status: enum { Pending, Running, Done }, garbage_next: ^Node, … }` — the instance memory is allocated by the control side; the RT side only links it.
  - `Rt_Msg :: union { Rt_Start, Rt_Set, Rt_Free }` with `Rt_Start { node: ^Node }`, `Rt_Set { node_id: u64, time: i64, frac: f64, index: u16, value: f64 }`, `Rt_Free { node_id: u64, time: i64, frac: f64 }`. Times here are **render** times (speaker time minus `output_latency`; the control thread converts).
  - `engine_init(e: ^Engine, cfg: Engine_Config)` (allocates everything; control side)
  - `rt_post(e: ^Engine, m: Rt_Msg)` — inserts into a preallocated min-heap ordered by (time, arrival order).
  - `rt_process_block(e: ^Engine)` — for the block `[e.sample_time, e.sample_time + block_size)`:
    1. Pops due messages. A message whose time is before the block start is applied at offset 0 and a `Late { node_id, late_by }` is appended to `e.late_out` (a preallocated array the control thread drains); messages with time `-1` apply at offset 0 with no late report.
    2. Builds each running node's event list (`EVENT_PARAM` events at their offsets, packed, sorted).
    3. Calls `process` per node in insertion order: first block `start = offset`, `frames = block_size - start`; a node freed at offset `f` gets `frames = f - start` and becomes `Done`; outputs go to per-node scratch buffers zeroed before the call, then are summed into the hardware output buses per the node's out ports.
    4. Moves `Done` nodes to `e.garbage_out` (preallocated; Task 7 adds the overflow list).
    5. Advances `e.sample_time` by `block_size`.
  - `e.outputs: [][]f64` — `num_outputs` planar channels of `block_size`.

- [ ] **Step 1: Write failing tests** (block size 64, sample rate 48000, using `fixture_ramp` unless stated):
  - `test_start_mid_block`: start at render time 100. Blocks 0 and 1 (samples 0–127): output[0] is 0 at every sample below 100 and equals the sample index from 100 to 127.
  - `test_free_mid_block`: start at 0, free at 4000; samples 0–3999 equal their index, 4000 onward are 0; the node is in `garbage_out` after the block containing 4000.
  - `test_set_param_offset`: `fixture_level` started at 0 with level 0.5, set to 0.25 at time 1000: samples 0–999 are 0.5, 1000–1063 are 0.25 (checked in block 15).
  - `test_late_event`: process 2 blocks, then post a start at time 10. The node starts at offset 0 of block 2 (sample 128) and `late_out` holds `late_by = 118`.
  - `test_two_nodes_sum`: two `fixture_level` nodes at 0.5 and 0.25 sum to 0.75.
  - `test_same_time_keeps_order`: a set to 0.1 then a set to 0.2 at the same time leave the level at 0.2.
- [ ] **Step 2: Run** `make fixtures test-odin`. Expected: FAIL.
- [ ] **Step 3: Implement** `engine.odin`. Instance creation for tests goes through a helper `engine_make_node(e, def, id, params) -> ^Node` that allocates aligned state and calls `prepare` then `start` (control side, per spec "Nodes created from Lisp do prepare and start on the control thread").
- [ ] **Step 4: Run.** Expected: PASS.
- [ ] **Step 5: Commit** `feat(core): sample-accurate block processing`.

---

### Task 7: Control thread and the RT split

**Files:**
- Create: `engine/core/control.odin`, `engine/core/control_test.odin`

**Interfaces:**
- Consumes: Tasks 3–6.
- Produces:
  - `Control :: struct` owning the `Engine`, the loaded-def table (by name), the node table (by id), the control→RT ring (fixed-size `Rt_Msg` records), the RT→control ring for garbage and late reports, and a reply sink `proc(reply: Reply)`.
  - `control_handle_command(c: ^Control, cmd: Command)` — LOAD_SYNTHDEF loads and replies OK or ERROR(load_failed, message); NEW_NODE allocates and prepares the node, converts speaker time to render time (`time - output_latency`; `-1` stays `-1`), posts `Rt_Start`; SET_PARAM / FREE_NODE validate the node id and parameter index (ERROR unknown_node / bad_param) and post; QUIT sets a flag.
  - `rt_tick(c: ^Control)` — the RT thread's per-block entry: drains the control→RT ring into `rt_post`, calls `rt_process_block`, pushes garbage and late reports to the RT→control ring. If that ring is full, garbage goes onto an intrusive overflow list through `Node.garbage_next` (no allocation) and is drained into the ring on later ticks; a counter `overflow_used` increments once per episode.
  - `control_poll(c: ^Control)` — drains the RT→control ring: frees nodes (calls nothing in the synthdef; frees memory), sends LATE replies.

- [ ] **Step 1: Write failing tests** (single thread calling `control_handle_command`, `rt_tick` and `control_poll` in turn):
  - `test_new_node_unknown_def`: NEW_NODE for `"nope"` replies ERROR kind 4 naming `nope`.
  - `test_set_unknown_node`: replies ERROR kind 5.
  - `test_bad_param_index`: SET_PARAM index 7 on `fixture_level` replies ERROR kind 6.
  - `test_garbage_overflow`: RT→control ring sized to hold 2 messages; free 10 nodes in one block without calling `control_poll`; then poll repeatedly with ticks: all 10 nodes are freed, none twice, and `overflow_used == 1`.
  - `test_latency_conversion`: `output_latency = 256`; a NEW_NODE at speaker time 1000 starts at render sample 744.
- [ ] **Step 2: Run.** Expected: FAIL.
- [ ] **Step 3: Implement** `control.odin`.
- [ ] **Step 4: Run.** Expected: PASS.
- [ ] **Step 5: Commit** `feat(core): control/RT split with garbage overflow list`.

---

### Task 8: Null driver, WAV writer and RENDER

**Files:**
- Create: `engine/core/wav.odin`, `engine/core/wav_test.odin`, `engine/driver/null.odin`
- Modify: `engine/core/control.odin` (RENDER)

**Interfaces:**
- Produces:
  - `wav_write(path: string, channels: [][]f64, sample_rate: int, format: Wav_Format) -> bool` with `Wav_Format :: enum { F32, F64 }` (IEEE float, format tag 3; WAVE_FORMAT_EXTENSIBLE not needed). `wav_read(path: string) -> (channels: [][]f64, sample_rate: int, ok: bool)` for tests.
  - `null_run(c: ^Control, until: i64, path: string, format: Wav_Format)` — calls `rt_tick` as fast as possible until `e.sample_time >= until`, collecting `until` frames of output, writes the WAV, replies OK (or ERROR io_error). RENDER on a real-time driver replies ERROR not_offline.

- [ ] **Step 1: Write failing tests:**
  - `test_wav_roundtrip_f64`: 2 channels × 1000 frames of known values written and read back exactly.
  - `test_wav_roundtrip_f32`: same, equal within 1e-7.
  - `test_render_ramp`: through `control_handle_command`: LOAD fixture, NEW_NODE `fixture_ramp` at 100, FREE at 4000, RENDER until 4800 to `build/test-render.wav` f64 → read back: 4800 frames, sample 100 = 100.0, 3999 = 3999.0, 4000 = 0.0.
- [ ] **Step 2: Run.** Expected: FAIL.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run.** Expected: PASS.
- [ ] **Step 5: Commit** `feat: null driver and offline render to WAV`.

---

### Task 9: Shared region, timing record and the engine executable

**Files:**
- Create: `engine/core/shm.odin`, `engine/core/shm_test.odin`, `engine/main/main.odin`

**Interfaces:**
- Produces:
  - Shared region layout (`Shm_Header` at offset 0): `magic u32 = 0x314D4341 ("ACM1")`, `protocol_version u32`, `sample_rate f64`, `block_size u32`, `num_outputs u32`, `output_latency i64`, `cmd_ring_offset u64`, `reply_ring_offset u64`, `timing_offset u64`; then the command ring (client → engine, 1 MiB) and the reply ring (engine → client, 1 MiB), each 64-byte aligned.
  - `Timing :: struct { seq: u64 (atomic), sample_time: i64, host_ns: u64, output_latency: i64 }` written every block by the RT thread with a seqlock (seq odd while writing). `timing_read(t: ^Timing) -> Timing` retries until it sees an even, unchanged seq. `host_now_ns() -> u64` (monotonic: `clock_gettime(CLOCK_MONOTONIC)`).
  - `shm_create(name: string, size: int) -> (rawptr, bool)` / `shm_attach(name: string) -> (rawptr, int, bool)`. Names are `/acm-<pid>` (macOS limits POSIX shm names to 31 characters). The engine unlinks the name at exit.
  - Wake-up socket: the engine binds a Unix datagram socket at `/tmp/acm-<pid>.sock`; the client sends one byte after each ring write. The control thread waits with `poll` (timeout 10 ms) so it also services garbage and late reports when idle.
  - Executable flags: `--shm NAME --sample-rate 48000 --block-size 64 --outputs 2 --driver null|miniaudio`. On start it prints exactly one line to stdout, `READY <shm-name> <socket-path>`, then serves until QUIT or until stdin closes (the parent died).
  - HELLO: replies HELLO_OK with `client_id = 1`, or ERROR(protocol_version) if versions differ.

- [ ] **Step 1: Write failing tests:**
  - `test_shm_create_attach`: create, write a byte pattern, attach from a second mapping, read it back; unlink.
  - `test_timing_seqlock`: a writer thread updates `sample_time` and `host_ns` (always equal to each other) 1,000,000 times; a reader thread calls `timing_read` repeatedly and never sees them differ.
- [ ] **Step 2: Run.** Expected: FAIL.
- [ ] **Step 3: Implement** `shm.odin` and `main.odin` (null driver path only; miniaudio comes in Task 11). The RT thread for the null driver is a plain thread that runs `rt_tick` only when a RENDER is in progress.
- [ ] **Step 4: Run** `make engine test-odin`; then by hand `build/acousma-engine --shm /acm-test --driver null` prints `READY /acm-test /tmp/acm-<pid>.sock` and exits when stdin is closed (Ctrl-D).
- [ ] **Step 5: Commit** `feat(engine): executable, shared region and timing record`.

---

### Task 10: Client library and end-to-end Odin test

**Files:**
- Create: `client/client.odin`, `engine/tests/e2e_test.odin`

**Interfaces:**
- Produces C-ABI exports in `build/libacousma_client.<ext>`:
  - `ac_attach(shm_name: cstring, socket_path: cstring) -> rawptr` (nil on failure)
  - `ac_detach(h: rawptr)`
  - `ac_send(h: rawptr, msg: [^]u8, len: i32) -> i32` — 1 sent, 0 ring full (caller retries), -1 error. Sends the wake byte after a successful write.
  - `ac_recv(h: rawptr, buf: [^]u8, cap: i32, timeout_ms: i32) -> i32` — bytes copied, 0 on timeout, `-needed` if `cap` is too small. Waits by polling the reply ring every 0.5 ms (Spec note: a reply wake-up socket can replace this later).
  - `ac_timing(h: rawptr, out: ^Timing) -> i32` and `ac_host_now_ns() -> u64`.

- [ ] **Step 1: Write the failing e2e test** `test_engine_process_render`: launches `build/acousma-engine --shm /acm-e2e --driver null` with `core:os/os2` process APIs, reads the READY line, attaches, sends HELLO (expects HELLO_OK, sample rate 48000, block 64), LOAD_SYNTHDEF of the fixture, NEW_NODE `fixture_ramp` at 100, FREE at 4000, RENDER 4800 f64 to `build/e2e.wav`, waits for OK, checks the WAV as in `test_render_ramp`, sends QUIT and asserts the process exits with status 0 within 2 s.
- [ ] **Step 2: Run** `make engine client test-odin`. Expected: FAIL.
- [ ] **Step 3: Implement** `client.odin`.
- [ ] **Step 4: Run.** Expected: PASS.
- [ ] **Step 5: Commit** `feat(client): C-ABI client library; e2e render through the engine process`.

---

### Task 11: miniaudio driver and the block adapter

**Files:**
- Create: `engine/driver/adapter.odin`, `engine/driver/adapter_test.odin`, `engine/driver/miniaudio.odin`
- Modify: `engine/main/main.odin` (`--driver miniaudio`)

**Interfaces:**
- Produces:
  - `Adapter :: struct` with a preallocated interleaved f32 FIFO of capacity `max_callback_frames + block_size` (default `max_callback_frames = 4096`).
  - `adapter_pull(a: ^Adapter, out: []f32, frames: int, render: proc(user: rawptr) -> [][]f64, user: rawptr)` — while the FIFO holds fewer than `frames` frames, calls `render` (one engine block, planar f64) and appends it converted to interleaved f32; then copies `frames` frames out. A request larger than `max_callback_frames` fills the rest with zeros and counts an overrun.
  - miniaudio device: playback, f32, `num_outputs` channels, the engine sample rate, `periodSizeInFrames = 4 * block_size`. The device callback is the RT thread: it calls `adapter_pull` with `render` = `rt_tick` plus a timing-record update. Reported `output_latency` = the device's internal period size × periods + `block_size` (the adapter's worst case).

- [ ] **Step 1: Write failing tests:**
  - `test_adapter_matches_direct`: render source = `fixture_ramp` engine; pull with callback sizes cycling `[100, 37, 512, 64, 1, 333]` until 20,000 frames; the concatenated output equals (as f32) a direct render of 20,000 frames.
  - `test_adapter_oversize_request`: a request of `max_callback_frames + 1` returns zeros for the excess and `overruns == 1`.
- [ ] **Step 2: Run.** Expected: FAIL.
- [ ] **Step 3: Implement** the adapter and `miniaudio.odin` (with `vendor:miniaudio`).
- [ ] **Step 4: Run** `make test-odin`. Expected: PASS. Then by hand: `build/acousma-engine --driver miniaudio --shm /acm-rt` starts, the timing record's `sample_time` advances by about 48,000 per second (check with a small `engine/tests/rt_probe` program or the Lisp smoke test in Task 15), and Activity Monitor shows no runaway CPU.
- [ ] **Step 5: Commit** `feat(driver): miniaudio driver with block adapter`.

---

### Task 12: Lisp client: ASDF systems, FFI, protocol, futures, server lifecycle

**Files:**
- Create: `lisp/acousma.asd`, `lisp/src/package.lisp`, `lisp/src/ffi.lisp`, `lisp/src/protocol.lisp`, `lisp/src/futures.lisp`, `lisp/src/server.lisp`, `lisp/tests/package.lisp`, `lisp/tests/protocol-tests.lisp`, `lisp/tests/server-tests.lisp`

**Interfaces:**
- Consumes: the client library exports (Task 10), the wire protocol (Task 4).
- Produces (package `acousma`, nickname `ac`):
  - Systems: `acousma` (client + compiler), `acousma/tests` (Parachute; `asdf:test-system` runs it).
  - `*odin-path*`, `*engine-path*`, `*client-library-path*` (see Global Constraints).
  - `(load-client-library)` — CFFI `load-foreign-library` from `*client-library-path*`; called by `boot`, never at load time.
  - `(encode-command type request-id &rest fields) → (unsigned-byte 8) vector` and `(decode-reply bytes) → plist`. Field order and types exactly as Task 4.
  - `(make-future)`, `(fulfil future value)`, `(fail future condition)`, `(await future &key (timeout 5)) → value` (signals the stored condition, or `ac:future-timeout`).
  - `(boot &key (driver :miniaudio) (sample-rate 48000) (block-size 64) (outputs 2)) → server`, sets `*server*`. Launches the engine with `uiop:launch-program` (stdin and stdout as pipes), reads `READY`, attaches, starts a receiver thread that calls `ac_recv` (timeout 50 ms), resolves futures by request id and passes LATE replies to `*notification-hook*` (a function of one plist; default logs to `*error-output*`). The receiver also checks `uiop:process-alive-p` on each timeout; when the engine is gone it fails every pending future with `ac:engine-gone` and marks the server dead.
  - `(send-command server type &rest fields) → future` — retries `ac_send` while it returns 0, sleeping 1 ms between tries, for up to 2 s, then signals `ac:command-ring-full`.
  - `(quit &optional (server *server*))` — QUIT, waits for exit (2 s), detaches; kills the process if it didn't exit.
  - Conditions: `ac:engine-error` (slots `kind`, `node-id`, `message`; `kind` is a keyword from Task 4's list, e.g. `:unknown-node`), `ac:engine-gone`, `ac:future-timeout`, `ac:command-ring-full`.

- [ ] **Step 1: Write failing tests:**
  - `protocol-vectors`: `(encode-command 1 1 1)` equals the HELLO vector from Task 4; FREE_NODE and NEW_NODE (fields as in Task 4) equal their vectors byte for byte.
  - `boot-hello`: `(boot :driver :null)` succeeds; the server's sample rate is 48000.0d0 and block size 64; `(quit)` returns and the process has exited.
  - `engine-gone-fails-futures`: boot null; send a RENDER whose reply will not come quickly (until = 10^9 frames); kill the engine process; `(await f :timeout 2)` signals `engine-gone` within 1 s.
  - `ring-full-waits`: boot null; send 50,000 SET_PARAM commands to an unknown node as fast as possible (each must produce an ERROR reply); every future resolves to an `engine-error` with kind `:unknown-node` (none lost).
- [ ] **Step 2: Run** `make test-lisp`. Expected: FAIL.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run.** Expected: PASS.
- [ ] **Step 5: Commit** `feat(lisp): client, protocol, futures and server lifecycle`.

---

### Task 13: Lisp compiler: defsynth to a loaded library

**Files:**
- Create: `lisp/src/compiler/graph.lisp`, `lisp/src/compiler/ugens.lisp`, `lisp/src/compiler/emit.lisp`, `lisp/src/compiler/build.lisp`, `lisp/src/compiler/defsynth.lisp`, `lisp/tests/compiler-tests.lisp`

**Interfaces:**
- Produces:
  - `(defsynth name ((param default) ...) body)` — parameters are f64 with a default; body forms in this plan: numbers, parameter names, `(saw freq)`, `(lpf in freq q)`, `(+ a b ...)`, `(* a b ...)`, `(out bus signal-or-list)` where `bus` is a literal integer and a list gives consecutive channels. Anything else is a compile-time `ac:synth-compile-error` naming the form.
  - Literal single floats in a body are converted through their printed form (`440.1` becomes `440.1d0`, not `440.1000061d0`) and signal a `style-warning` suggesting `(setf *read-default-float-format* 'double-float)`.
  - `(synthdef-ir name)` → the graph IR, a list of nodes `(id op . inputs)` in topological order, e.g. `(3 :lpf 2 1 0)`.
  - `(synthdef-hash name block-size)` → lowercase hex SHA-256 of the printed IR (with `*print-readably*`), `*compiler-version*` (`"0.1.0"`), ABI version, the Odin version string (`odin version` output, cached), the flags file contents, block size and the target (`"darwin-arm64"` etc.).
  - `(build-synthdef name &key block-size) → path` — emits `<cache>/<hash>/synth.odin` (cache = `(uiop:xdg-cache-home "acousma" "synthdefs")`), runs `nice -n 10 <odin> build <dir> -build-mode:dll -thread-count:1 -collection:engine=<repo>/engine -out:<dir>/synth.<ext>` plus the flags file; returns the cached path without building when it exists. Build failures signal `ac:synth-build-error` with Odin's output.
  - The emitted synthdef (one per library, named after the Lisp symbol, lowercased) implements the ABI: `shared` holds the sample rate; `prepare` zeroes the state; `start` copies `Start_Args` over the defaults; `process` walks the event list and runs the fused per-sample loop over each segment between parameter events.
  - Ugen algorithms (must match the Lisp reference in Task 14 exactly):
    - `saw`: phase starts at 0. Each sample: `y = 2*phase - 1`, then `phase += freq / sr`, then `phase -= floor(phase)`.
    - `lpf`: Cytomic/TPT state-variable lowpass. On every parameter change (and at start): `g = tan(pi * min(freq, 0.49*sr) / sr)`, `k = 1 / q`, `a1 = 1 / (1 + g*(g + k))`, `a2 = g*a1`, `a3 = g*a2`. Each sample: `v3 = x - ic2`, `v1 = a1*ic1 + a2*v3`, `v2 = ic2 + a2*ic1 + a3*v3`, `ic1 = 2*v1 - ic1`, `ic2 = 2*v2 - ic2`, `y = v2`. State starts at 0.

- [ ] **Step 1: Write failing tests:**
  - `ir-shape`: `(defsynth test-tone ((freq 220) (cutoff 1000) (q 0.707) (amp 0.25)) (out 0 (list (* amp (lpf (saw freq) cutoff q)) (* amp (lpf (saw freq) cutoff q)))))` (`let` is not in this plan's subset). The IR has exactly one `:saw`, one `:lpf` and one `:*` node (identical subexpressions are shared by hashing nodes), and an `:out` with two channels.
  - `hash-stable`: the hash is identical across two calls and changes when block size is 128 instead of 64.
  - `single-float-literal`: a `defsynth` containing `440.1` (read as single float) signals `style-warning` and the IR constant is `440.1d0`.
  - `unknown-form-errors`: `(defsynth bad () (out 0 (wobble 3)))` signals `synth-compile-error` mentioning `WOBBLE`.
  - `builds-and-loads`: `(build-synthdef 'test-tone)` produces a library that the engine (booted with `:driver :null`) loads with an OK reply.
- [ ] **Step 2: Run** `make test-lisp`. Expected: FAIL.
- [ ] **Step 3: Implement.** Common subexpressions are shared by interning IR nodes on `(op . inputs)`.
- [ ] **Step 4: Run.** Expected: PASS. Note the build time of `test-tone` in the commit message.
- [ ] **Step 5: Commit** `feat(lisp): defsynth compiles to an Odin synthdef library`.

---

### Task 14: Playing and rendering from Lisp; reference and golden tests

**Files:**
- Create: `lisp/src/nodes.lisp`, `lisp/src/render.lisp`, `lisp/tests/reference.lisp`, `lisp/tests/e2e-tests.lisp`, `tests/golden/test-tone-48k-64.wav`

**Interfaces:**
- Consumes: Tasks 12–13.
- Produces:
  - Times: a real number is seconds of speaker time on the session timeline (sample time / sample rate); `(samples n)` is an exact sample time; `nil` means as soon as possible (`time = -1`).
  - `(play name &key at args) → node-id` — builds and loads the synthdef if needed (awaiting the load), allocates the id `(logior (ash 1 48) counter)`, sends NEW_NODE; `args` is a plist of parameter names and numbers.
  - `(set-param node param value &key at)`, `(free node &key at)` — unknown parameter names signal `ac:unknown-param` in Lisp before anything is sent.
  - `(now)` → current speaker time in seconds from the timing record: `(sample_time + (host_now - host_ns) * sr / 1e9) / sr` (corrected after final review: output latency is applied once, by the engine).
  - `(render-offline thunk path &key (duration 1) (sample-rate 48000) (block-size 64) (format :f64))` — boots a `:null` engine, binds `*server*`, calls `thunk` (which schedules with absolute times), sends RENDER for `duration` seconds, awaits it, quits, returns `path`.
  - Test helper `(reference-test-tone frames)` in `lisp/tests/reference.lisp`: computes the expected 2-channel output of the score below in Lisp double floats with the Task 13 equations.
- The score used by the tests (`test-tone` from Task 13): start at `(samples 100)` with `:freq 220 :cutoff 1000 :q 0.707 :amp 0.25`; set `cutoff` to 2000 at `(samples 1000)`; free at `(samples 4000)`; render 4800 frames at 48 kHz, block size 64.

- [ ] **Step 1: Write failing tests:**
  - `matches-reference`: render the score to `build/test-tone.wav` (f64); every sample of both channels is within `1d-9` of `(reference-test-tone 4800)`; samples 0–99 and 4000–4799 are exactly 0.
  - `matches-golden`: the same render is within `1d-6` of `tests/golden/test-tone-48k-64.wav` (generated by the first passing run of `matches-reference` and committed; the looser tolerance allows other platforms' `tan`).
  - `late-notification`: in a `:null` engine render, schedule a node at `(samples 10)` after rendering has passed sample 1000 (render 1024 frames first, then schedule, then render more): `*notification-hook*` receives `(:late :node-id … :late-by n)` with `n >= 1014`.
  - `unknown-param`: `(set-param node :nope 1)` signals `unknown-param`.
- [ ] **Step 2: Run** `make test-lisp`. Expected: FAIL.
- [ ] **Step 3: Implement.** Generate the golden file once `matches-reference` passes, then commit it.
- [ ] **Step 4: Run.** Expected: PASS.
- [ ] **Step 5: Commit** `feat(lisp): play, set, free and offline render; reference and golden tests`.

---

### Task 15: Real-time smoke test and quickstart

**Files:**
- Create: `lisp/tests/realtime-tests.lisp` (in a separate system `acousma/realtime-tests`, not run by `make test`), `README.md`

**Interfaces:**
- Consumes: everything above.

- [ ] **Step 1: Write the tests:**
  - `realtime-clock-advances`: `(boot :driver :miniaudio)`; `(now)` read twice 1 s apart differs by `1 ± 0.02` s; `(quit)`.
  - `realtime-play`: play `test-tone` at `(+ (now) 0.2)` and free it at `(+ (now) 1.2)`; no LATE notifications arrive; `quit` exits cleanly.
- [ ] **Step 2: Run** `make test-realtime` (new Makefile target). Expected: PASS, and the tone is audible for one second.
- [ ] **Step 3: Write `README.md`**: prerequisites (Odin version from `tools/odin-version`, SBCL, Quicklisp with cffi, bordeaux-threads, ironclad, parachute), `make`, `make test`, and a 6-line REPL session booting the engine and playing `test-tone`.
- [ ] **Step 4: On Linux:** `make && make test` (null driver tests only; real-time later). Record anything that needed changing.
- [ ] **Step 5: Commit** `test: real-time smoke test; README quickstart`.

---

## Self-review notes

- Spec coverage for Plan 1's scope: thread split, rings, garbage overflow (Tasks 3, 7); ABI and versioning (2, 5); mid-block start/free and parameter events (6); speaker-time scheduling and late notification (7, 14); compiler, hash and cache (13); null and miniaudio drivers, adapter, offline WAV (8, 11); structured errors and futures (4, 12); client liveness via stdin closing (9). Deferred items are listed under Scope.
- Spec note in this plan: the client waits on replies by polling every 0.5 ms (Task 10).
