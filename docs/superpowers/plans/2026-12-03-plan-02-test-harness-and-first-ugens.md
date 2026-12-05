# Acousma Plan 2: Test Harness, Measurements and First Ugens Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** An offline harness, written in Odin with a C ABI, that runs exactly the code the engine runs. On top of it, a Lisp framework of test signals, measurements and contract tests generated from ugen metadata, and a first set of ugens that all pass their contracts. Plan 1's open items are also fixed:
- synthdef build time;
- synthdef identity by content hash;
- the meaning of `host_ns` in the timing record.

It adds a loopback latency check, and the miniaudio driver on Linux.

**Architecture:**
- **Odin, new package `engine/dsp`:** FFT and windows. It is shared by the harness now and by the engine later (plan 4).
- **Odin, new C-ABI library `harness/`:** loads a synthdef library with the engine's own loader. It calls `load`, `prepare`, `start` and `process` directly, block by block, with inputs and events at exact sample positions. It has no threads.
- **Lisp:**
  - The compiler gains a ugen registry that carries metadata, plus a test-wrapper generator.
  - A new system `acousma/measure` holds the harness bindings, test signals, measurements, `deftest-ugen` and the contract-test generator.

**Tech Stack:** Odin `dev-2026-12` (as in `tools/odin-version`), `vendor:miniaudio`, `core:sys/posix`; CoreAudio (macOS, for the latency query); SBCL with ASDF, CFFI, bordeaux-threads, uiop and Parachute; GNU make. On Linux, PulseAudio is used for the headless real-time check.

**Spec:** `docs/spec.md`. The sections are "Testing and measuring ugens", "Synthdef identity", "Time, scheduling and clocks" (timing record), "Compiler pipeline and IR" (step 8) and "The language" (ugens and parameters). Where this plan and the spec disagree, the spec wins unless this plan says "Spec note".

## Scope

In this plan:
- **Plan-1 carry-overs, decided by the user on 2026-12-03:**
  - build time (Task 1);
  - synthdefs keyed by content hash, so identical definitions share one library (Task 2);
  - `host_ns` as the spec defines it, stamped once per callback (Task 3).
- **Spec "Testing and measuring ugens":**
  - the harness (Tasks 4–5);
  - test signals (Task 8);
  - measurements (Task 9);
  - `deftest-ugen` and contract tests (Task 10);
  - `.npy`/WAV export (Task 8).
- **A first set of ugens with metadata:** `sin-osc`, `saw`, `pulse`, `lpf`, `hpf`, `bpf` and `onepole` (Tasks 6–7).
- **User additions:**
  - a loopback latency measurement through BlackHole, which also corrects the CoreAudio output latency (Task 11);
  - the miniaudio driver on Linux, with a headless real-time check (Task 12).

Not in this plan:
- the public `defugen` (it needs the plan 3 language: state, `z1`, regions);
- typed parameters (`defparam-type`);
- SIMD, and with it the SIMD-vs-scalar contract;
- resampling export (plan 4);
- intermodulation, zipper-noise and envelope-timing measurements (envelopes are plan 3);
- trigger and note sequences as test signals (plan 5);
- noise ugens (per-node seeding is plan 5);
- batching several synthdefs into one library.

**Spec notes:**
- Contract "SIMD output matches scalar" is deferred to plan 3, which adds SIMD. Until then the generator lists it as skipped.
- "The harness also exports the engine's own … resampling": deferred to plan 4. FFT and windows are exported now.
- Built-in ugens are defined with an internal `define-ugen` macro, not the user-level `defugen`, until plan 3.

## Global Constraints

- **Odin:** the release in `tools/odin-version` (`dev-2026-12`). Synthdef flags come from `tools/odin-flags-<os>`.
- **Synthdef builds:** synthdefs are built "at low OS priority with -thread-count:1" (spec, compiler step 8), so keep `nice -n 10` and `-thread-count:1`. The emitted source imports only `engine:abi`. Math functions are declared directly against libm (`foreign import libm "system:m"`), so a build pulls in no `core:` packages.
- **No `_test.odin` files in packages that synthdefs import.** Odin compiles a package's `_test.odin` files into every build that imports it, which is what made plan 1's synthdef builds slow. Tests of `engine/abi` live in `engine/tests/`.
- **Platform:** macOS arm64 first, then Linux (`make && make test`, plus the headless real-time check from Task 12). Shared libraries are `.dylib` or `.so`, with the extension from one helper per language.
- **Audio:** f64 and planar inside the engine and harness. The RT thread never allocates, locks, waits or makes system calls.
- **Protocol:** after Task 2, `PROTOCOL_VERSION :: 2`. The wire format is otherwise exactly plan 1's: little-endian, 16-byte header.
- **Content hash:** "a 256-bit hash of everything that determines its compiled code (the graph IR, the versions of every ugen it inlines, Lisp compiler and Odin compiler versions, ABI version, build flags, the target CPU features and the engine block size …; not the sample rate)". After Task 2 the synthdef's name is not part of it.
- **Timing record:** `host_ns` is "the monotonic host time at which that block reaches the speakers" (spec, Shared-memory clients). Scheduled times are speaker time; `(samples n)` addresses the render position.
- **Determinism:** the harness and all test signals are deterministic. Seeded generators use a documented algorithm (Task 8), never `cl:random`.
- **Spectral measurements (user rule, 2026-12-04; applies to every later plan):** every spectral measurement has at least one test with a non-bin-centred input and a known expected answer. Tests that use only bin-centred inputs (e.g. `bin-sine`) can hide window leakage.
- **Tests:** Parachute for Lisp, `core:testing` for Odin, all run from the repository root by `make test`. Real-time, loopback and Linux real-time checks have their own targets and are not part of `make test`.
- **No path is assumed to be on `PATH`** (`*odin-path*`, `*engine-path*`, and from Task 5 `*harness-library-path*`). Foreign libraries are loaded at first use, never at load time, and are unloaded by the save hook (as in plan 1).

## Review Focus

1. **A harness run at a block size the library wasn't built for.** Expected: a Lisp error naming both block sizes before any foreign call, never silently wrong output. Test in Task 5.
2. **NaN, infinity or 1e300 fed into a ugen under test.** Expected: the harness and measurements never crash or hang. The contract report names the ugen, the input signal and the parameter values (with the seed) that produced non-finite output. Test in Task 10.
3. **A measurement given too short a signal, or a non-power-of-two length.** Expected: FFT-based measurements zero-pad to the next power of two and say so in the result. A signal shorter than the analysis needs (for example THD with fewer than 4 periods) signals `measurement-error` naming the minimum. Test in Task 9.
4. **Two names for one definition, one freed.** Expected: both play from one library. Freeing every node of one name, or redefining that name, leaves the other playing, and the library stays loaded while any node uses it. Test in Task 2.
5. **`(now)` read in a tight loop while the engine renders several blocks per callback.** Expected: it never decreases (plan 1 stamped each block of a burst with its own render time, so `now` could step back by up to about 4 ms). Tests in Task 3: once-per-callback stamping, and `now-never-decreases`.

---

## Repository layout (new and changed)

```
engine/abi/abi.odin                 # unchanged API; abi_test.odin moves out
engine/tests/abi_test.odin          # moved from engine/abi (Task 1)
engine/dsp/fft.odin                 # package dsp: real FFT, windows (Task 4)
engine/dsp/dsp_test.odin            # (dsp is not imported by synthdefs)
harness/harness.odin                # package harness: C-ABI library ah_* (Task 5)
harness/harness_test.odin
engine/driver/coreaudio_latency.odin  # #+build darwin (Task 11)
engine/tests/loopback/loopback.odin   # capture probe (Task 11)
lisp/src/compiler/ugens.lisp        # define-ugen registry (Task 6)
lisp/src/compiler/ugen-library.lisp # the first ugens (Task 7)
lisp/src/compiler/wrap.lisp         # test-wrapper synthdefs (Task 6)
lisp/measure/…                      # system acousma/measure (Tasks 5, 8–10)
lisp/tests/measure-tests.lisp, contract-tests.lisp
tools/bench-build.sh                # (Task 1)
tools/linux-check.sh                # (Task 12)
```

---

### Task 1: Fast synthdef builds

**Files:**
- Move: `engine/abi/abi_test.odin` → `engine/tests/abi_test.odin` (package `tests`, imports `engine:abi`)
- Modify:
  - `lisp/src/compiler/emit.lisp`, `ugens.lisp`: the emitted imports, and libm declarations instead of `core:math` and `core:c/libc`
  - `Makefile`: `TEST_PKGS`, plus a `bench-build` target
- Create: `tools/bench-build.sh`
- Test: `lisp/tests/compiler-tests.lisp`

**Interfaces:**
- Produces: emitted synthdefs import only `"engine:abi"`. They declare `foreign import libm "system:m"` with a contextless foreign block naming each math function they use: `tan`, `floor`, and from Task 7 `sin` and `exp`. Each function gets an `m_` prefix in Odin, so `m_tan :: proc(x: f64) -> f64`.
- Produces: `make bench-build` prints the best-of-5 wall time in ms of a clean build for (a) an empty library and (b) `test-tone`, using the exact command `build-synthdef` runs.

Context: measured on 2026-12-03, with `test-tone` on Linux in the OrbStack VM:
- 425 ms with plan 1's build;
- 151 ms after moving `abi_test.odin` out;
- 100 ms after also replacing the `core:math`/`core:c/libc` imports.

On a loaded M1 Max the same changes took it from about 490 ms to about 190 ms. The macOS link step alone has a floor of about 45 ms. lld 22 cannot link against the macOS 27.2 SDK ("unknown architecture arm64e.x1" in the `.tbd` files), so the default linker stays.

- [ ] **Step 1: Write failing tests** in `compiler-tests.lisp`:
  - `emitted-imports-only-abi`: the emitted source of `test-tone` contains `import "engine:abi"` and no other `import` line. It contains `foreign import libm "system:m"`.
  - `abi-package-has-no-tests`: `(directory "engine/abi/*_test.odin")` is empty.
- [ ] **Step 2: Run** `make test-lisp`. Expected: both FAIL.
- [ ] **Step 3: Implement.**
  - Move the test file and update `TEST_PKGS`.
  - Emit the libm foreign block, and bump `*compiler-version*` to `"0.2.0"`.
  - Write `tools/bench-build.sh`. It takes the cache directory as an argument, deletes it, runs SBCL to build both libraries five times each, and prints `empty: N ms` and `test-tone: N ms`.
- [ ] **Step 4: Run** `make test`. Expected: PASS. `matches-reference` and `matches-golden` still match exactly: libm's `tan`/`floor` are the same functions `core:c/libc` and `core:math` called.
  - **If `matches-golden` fails, stop and report.** It means `core:math.floor` was not libm's `floor`, and the golden file is in question. Do not regenerate the golden file.
- [ ] **Step 5: Run** `make bench-build` on macOS and record both numbers in the commit message.
- [ ] **Step 6: Commit** `perf(compiler): synthdef builds import only engine:abi`.

---

### Task 2: Synthdefs keyed by content hash (resolves plan 1 Ruling 16)

**Files:**
- Modify:
  - `engine/core/protocol.odin` (v2), `engine/core/loader.odin`, `engine/core/control.odin`
  - `lisp/src/protocol.lisp`, `lisp/src/nodes.lisp`, `lisp/src/compiler/build.lisp`, `lisp/src/compiler/emit.lisp`
- Test: `engine/core/protocol_test.odin`, `engine/core/control_test.odin`, `lisp/tests/e2e-tests.lisp`, `lisp/tests/compiler-tests.lisp`

**Interfaces:**
- Produces, wire protocol (`PROTOCOL_VERSION :: 2`; HELLO with version 1 gets `ERROR protocol_version`):
  - `LOAD_SYNTHDEF`: `path str, display_name str`.
    - If the library's hash is not loaded yet, it is loaded.
    - Either way, `display_name` is bound to that hash. The latest LOAD wins, so loading an already-loaded hash under a name is a cheap rebind.
  - `NEW_NODE`: unchanged from plan 1. Its `def_name` is a display name, which the engine resolves to the name's current hash. The node records the display name it was started with and the hash it resolved to.
- Produces, emitted `Synth_Desc`:
  - `hash` = the 32 bytes of the content hash;
  - `name` = the same hash as 64 lowercase hex characters.

  The library therefore contains no user-chosen name.
- Produces, engine:
  - The loader registers each descriptor under its hex hash. A later load of the same hash does not load the library again.
  - Two maps are kept on the control thread: hash → `Loaded_Def`, and display name → current hash.
  - A node keeps a reference on its `Loaded_Def`, so an old version stays loaded while its nodes run, even after its name is rebound.
  - Every error message about a node names it with `def_label(display_name: string, hash: string) -> string`, which gives `display_name@hash[0:6]` (for example `test-tone@0b41c2`). It uses the node's own recorded name, not whatever the name or hash maps to now.
  - SET_PARAM and NEW_NODE with a parameter index ≥ the synthdef's `num_params` reply ERROR with the message naming `def_label`. Use the existing error kind for an invalid parameter index if there is one; otherwise use `bad_message`.
- Produces, Lisp:
  - `(synthdef-hash name block-size)` no longer includes the name.
  - Per server, `server-def-hashes` (display name → hash last sent in a LOAD) replaces `server-def-libraries`.
  - `play` sends LOAD_SYNTHDEF when the name's current hash differs from the recorded one, then NEW_NODE with the display name, which is the symbol name lowercased.

- [ ] **Step 1: Write failing tests:**
  - **Odin `test_load_by_hash`:** a fixture library whose descriptor name is a 64-character hex string.
    - Load it with display name `"a"`, then again with `"b"`. The library is opened once, and one `Loaded_Def` exists.
    - `NEW_NODE` for `"a"` and for `"b"` both succeed.
    - `NEW_NODE` for an unbound name replies `ERROR unknown_synthdef` naming it.
  - **Odin `test_errors_carry_node_name`:** two names bound to one hash, one node each. SET_PARAM with an out-of-range parameter index on each node gives two errors: one contains `a@<hash6>`, the other `b@<hash6>`.
  - **Odin `test_protocol_v2_roundtrip`:** encode and decode `LOAD_SYNTHDEF` and `NEW_NODE`. HELLO with version 1 is refused.
  - **Lisp `shared-library-for-identical-bodies`:** `(defsynth tone-a …)` and `(defsynth tone-b …)` with identical bodies have equal hashes and one cached path, and `build-synthdef` runs Odin once.
  - **Lisp `two-names-one-library-render`:** render offline.
    - `tone-a` plays during samples [0, 1000) and `tone-b` during [500, 2000). Free `tone-a` at 1000. `tone-b`'s output continues unchanged to 2000; compare per-node windows against the reference renderer.
    - Then redefine `tone-a` with a different body and play it on [2000, 3000) while a second `tone-b` node plays on [2000, 3000). Both sound as their own definitions.
  - **Odin `test_def_label`:** `def_label("test-tone", hash)` returns `"test-tone@0b41c2"` for a hash starting `0b41c2`.
  - **Lisp `errors-carry-node-name`:** `tone-a` and `tone-b` share one hash and have one node each. `(set-param node :cutoff …)` with an index forced out of range through the internal `send-command` gives an `engine-error` per node, each message naming its own node's name and short hash.
  - **Update `redefined-synthdef-plays-current-version`:** it must still pass unchanged.
- [ ] **Step 2: Run** `make test`. Expected: FAIL.
- [ ] **Step 3: Implement.**
  - Bump the protocol version on both sides. Remove the name from the hash input and bump `*compiler-version*` to `"0.3.0"`.
  - Regenerate nothing: the golden WAV does not depend on names.
- [ ] **Step 4: Run** `make test`. Expected: PASS.
- [ ] **Step 5: Commit** `feat: synthdefs are identified by content hash; names are display only`.

---

### Task 3: `host_ns` is physical: when the block reaches the speakers

**Files:**
- Modify:
  - `engine/core/shm.odin` (doc comment), `engine/core/control.odin` (`offline_render`)
  - `engine/driver/adapter.odin`, `engine/driver/null.odin`
  - `lisp/src/nodes.lisp` (`timing-now-seconds`, `now`), `lisp/src/server.lisp`
  - `README.md` if it mentions timing
- Test: `engine/driver/adapter_test.odin`, `lisp/tests/e2e-tests.lisp`

**Interfaces:**
- Produces, timing record semantics. Write these exactly in `shm.odin`'s comment:
  - `sample_time` S is the render sample at the start of a block.
  - `host_ns` H is physical: the monotonic host time at which render sample S reaches the speakers, as well as the engine can measure it. It is 0 when there is no wall clock (null driver).
  - `output_latency` L, in samples, is for scheduling only. It is the constant offset the engine applies to scheduled times: an event at speaker time T is rendered at sample T − L. L = device latency + FIFO depth + block.
- Produces, engine stamping:
  - **Real-time drivers:** the adapter counts the frames the device has consumed. C is that count at callback entry, which is also the render index of the first frame this callback hands to the device. It reads `host_now_ns()` once at callback entry (t_cb). For each block it renders in that callback, with D = `device_latency_frames` (a field the driver sets: plan 1's estimate period × periods until Task 11 queries CoreAudio):

    ```
    H = t_cb + (S − C + D) × 1e9 / sr
    ```
  - **Null driver:** H = 0 (no wall clock).
- Produces, `(timing-now-seconds timing host-now sr)`:
  - With H ≠ 0: `(S + L + (host-now − H) × sr / 1e9) / sr`. That is the render sample being heard now, plus L, which gives the speaker time it was scheduled for. The loopback test (Task 11) measures how far L is from the real device delay.
  - With H = 0 (null driver): `(S + L) / sr`, the render position, with no wall-clock extrapolation. Offline time advances only by rendering.
  - `now` reads the timing record through its own lock, `server-timing-lock`, never `server-send-lock`. This fixes the final-review minor where `now` blocked behind a full ring.

- [ ] **Step 1: Write failing tests:**
  - **Odin `test_adapter_stamps_once_per_callback`:** block 64, sr 48000, D = 500.
    - Drive `adapter_pull` with callbacks of 100, 37 and 256 frames, none a multiple of the block.
    - Use a fake clock that returns a distinct, known time per callback and panics if called twice within one callback.
    - For every timing write, assert H = t_cb + (S − C + 500) × 1e9/48000 within 1 ns, where C is the total frames handed to the device before that callback (0, 100, 137).
    - Also assert C is the render index of the first frame each callback returns.
  - **Lisp `timing-now-seconds-conventions`:**
    - S = 96000, L = 480, H = 1e9, host-now = 1e9 + 1e7, sr = 48000 gives (96000 + 480 + 480)/48000.
    - H = 0 gives (96000 + 480)/48000 whatever host-now is.
    - Keep `now-agrees-with-scheduling` (plan 1 final fix), updated to the new formula.
  - **Lisp `now-never-decreases`:** offline engine (`:null`).
    - One thread sends 10 RENDER commands of 4096 frames each, sleeping 200 ms between them.
    - Another thread reads `(now)` 100,000 times. Each value is ≥ the previous one.
    - During each pause the value does not change; that is no wall-clock extrapolation.
    - After the last RENDER, `(now)` = 40960/48000 exactly.
  - **Lisp `now-not-blocked-by-full-ring`:** SIGSTOP the engine (as in plan 1's `ring-full-waits`) and fill the ring from one thread. `(now)` on another thread returns within 10 ms.
- [ ] **Step 2: Run.** Expected: FAIL.
- [ ] **Step 3: Implement.**
  - The clock source in the adapter is a proc field on `Adapter`, defaulting to `core.host_now_ns`, so tests can fake it.
  - `device_latency_frames` is an `Adapter` field.
  - The miniaudio driver sets L = D + FIFO depth + block, where D = period × periods for now, and prints D and L on its startup line.
- [ ] **Step 4: Run** `make test`. Expected: PASS.
- [ ] **Step 5: Commit** `fix(timing): host_ns is when the block reaches the speakers, stamped once per callback`.

---

### Task 4: `engine/dsp`: real FFT and windows

**Files:**
- Create: `engine/dsp/fft.odin`, `engine/dsp/window.odin`, `engine/dsp/dsp_test.odin`

**Interfaces:**
- Produces, package `dsp`. All procs are `"contextless"` and allocate nothing; the caller passes buffers.
  - `fft_real :: proc "contextless" (n: int, x: []f64, re: []f64, im: []f64, work: []f64) -> bool`
    - n is a power of two, 2..2^24; `x` has n samples; `re` and `im` get n/2 + 1 bins; `work` is scratch of 2n.
    - It returns false for a bad n or bad lengths.
    - Unnormalised forward transform: X[k] = Σ x[t]·e^(−2πikt/n).
  - `ifft_real :: proc "contextless" (n: int, re: []f64, im: []f64, x: []f64, work: []f64) -> bool` is the inverse, scaled by 1/n.
  - `Window :: enum u8 {Rect = 0, Hann = 1, Blackman_Harris = 2}`. Hann is periodic (`0.5 − 0.5 cos(2πt/n)`). Blackman-Harris is 4-term, with coefficients 0.35875, 0.48829, 0.14128, 0.01168, also periodic.
  - `window_fill :: proc "contextless" (w: Window, out: []f64)`.

- [ ] **Step 1: Write failing tests:**
  - `test_fft_matches_dft`: n ∈ {2, 8, 64, 1024}, random input (fixed seed). Every bin is within 1e-9 × n of a naive DFT.
  - `test_fft_roundtrip`: ifft(fft(x)) = x within 1e-12 for n = 4096.
  - `test_bin_sine`: a sine on bin 10 of n = 1024 with amplitude 1 gives |X[10]| = 512 ± 1e-9, and every other bin < 1e-9.
  - `test_windows`: Hann sum = n/2 within 1e-9. Blackman-Harris first value = 0.35875 − 0.48829 + 0.14128 − 0.01168. Bad n is rejected.
- [ ] **Step 2: Run** `make test-odin`. Expected: FAIL.
- [ ] **Step 3: Implement** an iterative radix-2 complex FFT of size n/2 with the standard real-input split. Precompute twiddles into `work`; no allocation.
- [ ] **Step 4: Run.** Expected: PASS.
- [ ] **Step 5: Commit** `feat(dsp): real FFT and analysis windows`.

---

### Task 5: The harness library and its Lisp bindings

**Files:**
- Create:
  - `harness/harness.odin` (package `harness`, built `-build-mode:dll` to `build/libacousma_harness.<ext>`), `harness/harness_test.odin`
  - `lisp/measure/package.lisp`, `lisp/measure/harness.lisp`
- Modify: `Makefile` (target `harness`, added to `all` and `test-odin`), `lisp/acousma.asd` (new system `acousma/measure` depending on `acousma`; its test system is `acousma/measure-tests`, run by `make test-lisp`)

**Interfaces:**
- Consumes: `core.load_library`, `abi.*`, `dsp.*` (Task 4).
- Produces, the C ABI. Handles are opaque; errors are returned as negative codes, with the message available from `ah_last_error`.
  - `ah_open :: proc "c" (path: cstring, sample_rate: f64) -> rawptr` loads the library and runs every descriptor's `shared_size` and `load` at `sample_rate`. It returns nil on failure.
  - `ah_close :: proc "c" (lib: rawptr)`
  - `ah_num_defs :: proc "c" (lib: rawptr) -> i32` and `ah_def_info :: proc "c" (lib: rawptr, i: i32, out: ^Def_Info) -> i32`, where `Def_Info :: struct {name: cstring, num_params, num_in, num_out: i32, latency: i64, params: [^]abi.Param_Desc}`.
  - `ah_new :: proc "c" (lib: rawptr, def: i32) -> rawptr` allocates aligned state and calls `prepare`.
  - `ah_start :: proc "c" (inst: rawptr, start_offset: i32, start_frac: f64, nargs: i32, idx: [^]u16, vals: [^]f64) -> i32` calls `start`.
  - `ah_run :: proc "c" (inst: rawptr, frames: i64, block_size: i32, inputs: [^][^]f64, outputs: [^][^]f64, nevents: i32, ev_pos: [^]i64, ev_param: [^]u16, ev_val: [^]f64, ev_frac: [^]f32) -> i32`
    - Inputs and outputs are planar, `frames` long.
    - Events are sorted by `ev_pos`, in absolute sample positions from the run's start.
    - It splits the run into calls of `block_size` frames, builds each call's packed `EVENT_PARAM` list exactly as the engine does, and sets `Process_Ctx.start` for the first block.
    - It returns frames processed, or a negative error.
  - `ah_free :: proc "c" (inst: rawptr)`.
  - `ah_last_error :: proc "c" () -> cstring`.
  - `ah_now_ns :: proc "c" () -> u64`.
  - `ah_fft_real` and `ah_window_fill`, which are C wrappers of the Task 4 procs.
- Produces, Lisp (package `acousma/measure`, nickname `am`):
  - `(open-synthdef-library path &key (sample-rate 48000) block-size)` → `harness-library`. `block-size` is required and recorded.
  - `(run-synthdef lib &key (def 0) frames inputs args events (start-offset 0) (block-size (library-block-size lib)))` → a list of `(simple-array double-float (*))`, one per output channel.
    - `inputs` is a list of double vectors; `args` is a plist of param keywords and values; `events` is a list of `(position param value)`.
    - It signals `harness-error` when `block-size` differs from the library's recorded block size, naming both (Review Focus 1).
  - `(close-synthdef-library lib)`; `*harness-library-path*`.
  - `(fft-real vector)` → `(values re im)`; `(window kind n)`.

- [ ] **Step 1: Write failing tests:**
  - **Odin `test_harness_runs_fixture`:** `fixture_level` at 48 kHz, block 64, 1000 frames, param event at 300 setting level 0.25. Output is 0.5 on [0, 300) and 0.25 on [300, 1000), exactly.
  - **Odin `test_harness_start_offset`:** start offset 10 gives zeros on [0, 10).
  - **Lisp `harness-matches-engine`:** build `test-tone`. `run-synthdef` of the plan 1 score (start at sample 100 with the same args, set `cutoff` to 2000 at 1000) matches `(reference-test-tone 4800)` within 1e-12 on [100, 4000). Pass the free at 4000 by stopping at 4000.
  - **Lisp `harness-block-size-mismatch`:** `run-synthdef` with `:block-size 128` on a 64-built library signals `harness-error` whose message contains `64` and `128`.
  - **Lisp `fft-from-lisp`:** `fft-real` of a bin-10 sine (n = 1024) has magnitude 512 at bin 10.
- [ ] **Step 2: Run** `make test`. Expected: FAIL.
- [ ] **Step 3: Implement.**
  - The harness is not real-time: it may allocate on its own heap.
  - It never uses the engine's rings or threads.
  - It calls the synthdef procs with the same contract the engine uses (`Process_Ctx` layout, event packing).
  - Reuse `core` code for event packing; don't copy it.
- [ ] **Step 4: Run** `make test`. Expected: PASS.
- [ ] **Step 5: Commit** `feat(harness): offline synthdef harness with C ABI and Lisp bindings`.

---

### Task 6: A ugen registry with metadata, and test wrappers

**Files:**
- Modify: `lisp/src/compiler/ugens.lisp` (registry), `graph.lisp`, `emit.lisp`
- Create: `lisp/src/compiler/wrap.lisp`
- Test: `lisp/tests/compiler-tests.lisp`

**Interfaces:**
- Produces, an internal macro:

  ```lisp
  (define-ugen name (&rest inputs) &key state coefficients sample reference
                                        (latency 0) (min-block-size 1) characteristic
                                        (max-output 1d6) description)
  ```

  - Each input is `(name &key (role :signal) range default units)`.
    - `role` is `:signal` (sampled per sample) or `:coef` (constant per segment; coefficients recompute at start and when it changes, as `lpf`'s freq and q do).
    - `range` is `(lo hi)` in doubles.
  - `state` is a list of state field names.
  - `coefficients` and `sample` are functions from operand Odin expressions to Odin lines.
  - `reference` is a function returning a Lisp closure `(lambda (inputs-at-sample) → y)`, made fresh per run, implementing the same equations in the same order. Task 9's comparisons and the contract tests use it.
  - `characteristic` is one of `nil`, `(:fundamental input)`, `(:cutoff input)` or `(:center input)`. It names the input whose value the measured characteristic frequency must track.
  - Ugens are found by symbol name as in plan 1. `(ugen-metadata 'lpf)` returns a plist of the above.
- Produces: `saw` and `lpf` re-expressed through `define-ugen`. The IR, the emitted per-sample code and the reference renderer are unchanged; the golden file must still match bit for bit.
- Produces, the internal graph op `(%input k)`. It reads audio input channel k from `Process_Ctx.inputs`, and sets `num_in` to 1 + the highest k. It is not part of the user language.
- Produces, `(ugen-test-synthdef ugen-name &key (block-size 64))` → the name of a generated, built synthdef.
  - Its parameters are the ugen's `:coef` inputs, plus any `:signal` inputs that have a range and are not fed by audio. Each has the ugen's default, min and max (Param_Desc `min`/`max` now come from ranges).
  - Its `:signal` inputs read `(%input k)` in declaration order.
  - Its output is the ugen's output on channel 0.
  - Wrappers are cached like any synthdef.

- [ ] **Step 1: Write failing tests:**
  - `registry-metadata`: `(getf (ugen-metadata 'lpf) :latency)` = 0. `lpf`'s `freq` input has role `:coef` and range `(10d0 24000d0)`, and `q` has range `(0.1d0 40d0)`.
  - `refactor-keeps-golden`: the existing `matches-golden` and `matches-reference` tests still pass.
  - `wrapper-shape`: the `ugen-test-synthdef` of `lpf` has params `(freq q)`, `num_in` 1 and `num_out` 1, and `Param_Desc` min/max equal the ranges (read via the harness `ah_def_info`).
  - `reference-matches-emitted`: for `lpf` with a fixed input signal, the harness output of the wrapper equals the `reference` closure's output bit for bit over 4096 samples.
- [ ] **Step 2: Run.** Expected: FAIL.
- [ ] **Step 3: Implement.** Move `saw` and `lpf` into `define-ugen` forms. Make the emitter generic over `:coef` versus `:signal` inputs, replacing plan 1's lpf-specific code paths.
  - **Bit-for-bit failures (applies to Tasks 6 and 7):** if a reference test fails, find the cause before changing anything.
    - Disassemble the built library (`otool -tV` or `objdump -d`) and look for fused multiply-add instructions (`fmadd`/`fmsub`/`fnmadd`).
    - Compare the operation order between the emitted code and the reference.
  - Report the cause to the controller. **Never loosen a tolerance or change a golden file on your own.** The controller takes it to the user.
- [ ] **Step 4: Run** `make test`. Expected: PASS.
- [ ] **Step 5: Commit** `refactor(compiler): ugen registry with metadata; test-wrapper synthdefs`.

---

### Task 7: The first ugens

**Files:**
- Create: `lisp/src/compiler/ugen-library.lisp`
- Test: `lisp/tests/compiler-tests.lisp`

**Interfaces:**
- Produces these ugens. All are f64, with state starting at 0 unless stated, and `latency` 0. The operation order below is the contract with each `reference`.
  - **`(sin-osc freq)`**
    - `freq`: `:signal`, range (0, 24000), units Hz.
    - Phase p starts at 0. Each sample: y = sin(2π·p), then p += freq/sr, then p −= floor(p).
    - Characteristic `(:fundamental freq)`.
  - **`(saw freq)`**: as plan 1. Range (0, 24000); characteristic `(:fundamental freq)`.
  - **`(pulse freq width)`**
    - `width`: `:signal`, range (0, 1), default 0.5.
    - Each sample: y = (p < width) ? 1 : −1, then the same phase update as `saw`.
    - Characteristic `(:fundamental freq)`.
  - **`(lpf in freq q)`, `(hpf in freq q)`, `(bpf in freq q)`**
    - These are the same Cytomic SVF as plan 1's `lpf`, with the same coefficients and state update.
    - Outputs: y = v2 for lpf; y = in − k·v1 − v2 for hpf; y = v1 for bpf (constant skirt gain).
    - `freq`: `:coef`, range (10, 24000). `q`: `:coef`, range (0.1, 40), default 0.707.
    - Characteristics `(:cutoff freq)`, `(:cutoff freq)` and `(:center freq)`.
  - **`(onepole in freq)`**
    - Coefficient `b = exp(−2π·min(freq, 0.49·sr)/sr)`, recomputed like `lpf`'s.
    - Each sample: y = (1 − b)·in + b·z, then z = y.
    - `freq`: `:coef`, range (1, 24000). Characteristic `(:cutoff freq)`, defined for a one-pole as the −3 dB point.
  - **Arithmetic `(- a b …)` and `(/ a b)`:** graph ops like plan 1's `+` and `*`. Division by a constant 0 is a compile error naming the form.
- Produces: emitted code uses `m_sin` and `m_exp` (libm), so the Lisp references match bit for bit.

- [ ] **Step 1: Write failing tests**, one per ugen:
  - **`<ugen>-matches-reference`:** the harness output of the ugen's test wrapper equals its `reference` closure bit for bit over 8192 samples. Each runs at default parameters, with a parameter event at sample 3000 changing every `:coef` input to another in-range value. Signal inputs are fed from a fixed deterministic signal.
  - **`divide-by-constant-zero`:** `(defsynth bad () (out 0 (/ 1 0)))` signals `synth-compile-error`.
- [ ] **Step 2: Run.** Expected: FAIL.
- [ ] **Step 3: Implement.** The same rule for bit-for-bit failures as Task 6, Step 3: find the cause (FMA contraction or something else) and report it. Never change a tolerance.
- [ ] **Step 4: Run** `make test`. Expected: PASS.
- [ ] **Step 5: Commit** `feat(ugens): sin-osc, pulse, hpf, bpf, onepole, subtraction and division`.

---

### Task 8: Test signals and export

**Files:**
- Create: `lisp/measure/signals.lisp`, `lisp/measure/export.lisp`
- Test: `lisp/tests/measure-tests.lisp`

**Interfaces:**
- Produces generators. Every one returns a fresh `(simple-array double-float (*))` of length n, deterministic.
  - **Basic shapes:**
    - `(impulse n &key (at 0) (amp 1d0))`
    - `(step-signal n &key (at 0))`
    - `(dc n value)`
    - `(silence n)`
  - **Tones:**
    - `(bin-sine n bin &key (fft-size n) (amp 1d0) (phase 0d0))` places the frequency exactly on FFT bin `bin` of `fft-size`.
    - `(multitone n bins &key (fft-size n) (amp 1d0))`
  - **Sweeps:**
    - `(linear-sweep n f0 f1 sr)`
    - `(exp-sweep n f0 f1 sr)` is the Farina exponential sweep. `(exp-sweep-inverse n f0 f1 sr)` returns its inverse filter.
  - **Noise:**
    - `(white-noise n &key (seed 1))` uses xoshiro256** seeded through splitmix64 from `seed`, mapped to [−1, 1) as `(u >> 11) × 2^−53 × 2 − 1`. The algorithm is fixed so outputs are identical across platforms and Lisp versions.
    - `(pink-noise n &key (seed 1))` is Paul Kellett's refined filter applied to `white-noise`.
  - **Bursts and extremes:**
    - `(burst n &key (at 0) (length 64) (freq 1000d0) (sr 48000))`
    - `(click n &key (at 0))`
    - `(denormal-tail n)`: an exponential decay from 1 that passes through the subnormal range within n samples.
    - `(special-values)` returns a list of named short signals: `:nan`, `:+inf`, `:-inf`, `:huge` (1d300), `:tiny` (least-positive-normalized-double-float), each 64 samples long.
  - **Parameter changes:** `(param-ramp param from to start end &key (steps 64))` and `(param-step param value at)` return event lists for `run-synthdef`.
  - **Export:**
    - `(write-npy path vector-or-vectors)` writes NumPy `.npy` version 1.0 with dtype `<f8`, shape (n,) or (channels, n).
    - `(write-wav path vectors sr &key (format :f64))` reuses the engine's WAV layout (format 3, f64 or f32).

- [ ] **Step 1: Write failing tests:**
  - `white-noise-known-values`: seed 1 gives the first three samples, with expected values taken from the reference C implementation, not from our code.
    - Transcribe Blackman and Vigna's public-domain `splitmix64.c` and `xoshiro256starstar.c` (prng.di.unimi.it) into `tools/xoshiro-ref.c`. It seeds the four state words from splitmix64(seed = 1), applies the same [−1, 1) mapping, and prints the first three values with `%.17g`.
    - Compile it with `cc` and hard-code its output in the test, with a comment giving the command that regenerates it.
    - Also assert the mean of 2^20 samples is within 0.005 of 0.
  - `exp-sweep-deconvolves`: convolving `exp-sweep` with `exp-sweep-inverse` (via `fft-real`) peaks at the expected lag, with peak-to-sidelobe ratio > 40 dB.
  - `bin-sine-on-bin`: FFT energy is outside bin `bin` < −200 dB relative.
  - `npy-roundtrip`: `write-npy`, then the header bytes match `"\x93NUMPY\x01\x00"`, the dict contains `'descr': '<f8'` and `'shape': (4,)`, and the payload is the doubles, little-endian.
  - `denormal-tail-reaches-subnormal`: some sample is subnormal and nonzero.
- [ ] **Step 2: Run.** Expected: FAIL.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run.** Expected: PASS.
- [ ] **Step 5: Commit** `feat(measure): deterministic test signals; npy and WAV export`.

---

### Task 9: Measurements

**Files:**
- Create: `lisp/measure/measurements.lisp`
- Test: `lisp/tests/measure-tests.lisp`

**Interfaces:**
- Produces. All take double vectors and a sample rate. FFT sizes are the next power of two ≥ the needed length, zero-padded, and the result plist records `:fft-size` and `:padded t/nil` (Review Focus 3). Errors are the condition `measurement-error`, which has a message naming the minimum length.
  - `*sample-rate*` (default 48000) is defined here in `acousma/measure`; Task 10's `deftest-ugen` binds it. The keyword is `:sample-rate`, as in the spec's example.
  - **`(impulse-response ugen-spec &key (sample-rate *sample-rate*) (n 65536))`**
    - Runs a ugen's test wrapper with an `impulse` input and returns the output.
    - `ugen-spec` is `(ugen-name . param-plist)`.
  - **`(measure-response ugen-spec &key (sample-rate *sample-rate*) (n 65536))`** → a `response` object holding the impulse response and its spectrum.
    - `(magnitude-at r hz)` is in dB, interpolated linearly in dB between bins.
    - `(phase-at r hz)` is in radians, unwrapped.
    - `(group-delay-at r hz)` is in samples, as −dφ/dω by central difference.
  - **`(thd signal sr f0 &key (harmonics 10))`** and **`(thd+n signal sr f0)`**
    - Both are dB relative to the fundamental.
    - Blackman-Harris window over the last 2^k samples (k chosen to cover at least 8 periods). Each harmonic's energy is summed over ±3 bins.
    - Fewer than 4 periods of f0 signals `measurement-error`.
  - **`(snr signal reference)`** in dB.
  - **`(dc-offset signal)`**.
  - **`(measured-latency output input)`**: the lag in samples of the cross-correlation peak, found by FFT, with lag ≥ 0.
  - **`(onset-sample signal &key (threshold 1d-9))`**: the first sample whose |x| > threshold.
  - **`(alias-energy signal sr f0)`**
    - The dB of energy not within ±3 bins of any k·f0 (k ≥ 1) below Nyquist, relative to total energy.
    - The spec's sweep form, `(saw :freq (sweep …))`, is computed per window over a sweep in plan 3, once rate-varying wrappers exist. This plan measures fixed f0.
  - **`(stable-p signal &key (bound 1d6))`**: every sample is finite and |x| ≤ bound.
  - **`(cost-ns-per-sample ugen-spec &key (sample-rate *sample-rate*) (frames 1048576) (repeat 5))`**: the best-of-repeat wall time from `ah_now_ns` around `ah_run`, divided by frames.
  - **`(characteristic-frequency ugen-spec kind &key (sample-rate *sample-rate*))`**:
    - `:fundamental` is the parabolic-interpolated FFT peak of the output;
    - `:cutoff` is the frequency where `magnitude-at` crosses −3.01 dB relative to its passband (DC for lowpass, Nyquist side for highpass), found by bisection on the interpolated response;
    - `:center` is the frequency of maximum magnitude.
  - **`(assert-db actual expected &key (tolerance 0.1d0) at-most at-least)`**: a Parachute-compatible check usable inside tests, as in the spec example.

- [ ] **Step 1: Write failing tests** (expected values derived by hand, given here):
  - `lpf-minus-3db-at-cutoff`: `lpf` freq 1000, q 0.707 at 48 kHz; `magnitude-at` 1000 Hz is −3.01 ± 0.1 dB, and at 10 kHz ≤ −40 dB. This is the spec's example.
  - `onepole-cutoff`: `characteristic-frequency` of `onepole` freq 1000 at 48 kHz is 1000 ± 2 Hz.
  - `thd-of-pure-sine`: `bin-sine` gives THD < −150 dB. `(+ x (* 0.01 x²))` built in Lisp gives THD −46.0 ± 0.5 dB (the second harmonic at 0.005 relative amplitude: 20·log10(0.005) = −46.02).
  - `latency-of-delayed-impulse`: input `impulse` at 0, output `impulse` at 17, gives `measured-latency` 17.
  - `alias-energy-of-sin-osc`: `sin-osc` at 1000 Hz, 48 kHz, gives alias energy < −120 dB. `saw` at 5000 Hz gives > −40 dB (naive saw aliases; this documents it).
  - `short-signal-errors`: `thd` on 100 samples at f0 = 100 Hz signals `measurement-error` whose message names the minimum.
  - `padding-reported`: `measure-response` with n = 1000 returns `:fft-size 1024 :padded t`.
- [ ] **Step 2: Run.** Expected: FAIL.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run.** Expected: PASS.
- [ ] **Step 5: Commit** `feat(measure): frequency, time-domain, distortion, aliasing, stability and cost measurements`.

---

### Task 10: `deftest-ugen` and generated contract tests

**Files:**
- Create: `lisp/measure/contracts.lisp`, `lisp/tests/contract-tests.lisp`
- Modify: `lisp/acousma.asd`

**Interfaces:**
- Produces `(deftest-ugen name &body body)`: a Parachute `define-test` in the current package that binds `*sample-rate*` (48000) and `*block-size*` (64) and builds wrappers on demand.
  - Inside it, `(lpf :freq 1000 :q 0.707)` written as a ugen spec form, with keyword args, is accepted by measurement functions. `ugen-spec` parses it.
- Produces `(define-contract-tests &key (ugens :all) (seed 1))`. It expands to one Parachute test per ugen, named `contract/<ugen>`, with these checks in order:
  1. **Latency:** for ugens with an audio input, feed an `impulse` at sample 0 at default parameters. `onset-sample` of the output, with a threshold of 1e-12, equals the declared `:latency`. Ugens with no audio input record "skipped: no audio input".
     - Use the onset, not the cross-correlation peak: a minimum-phase filter's impulse response peaks a few samples late although its latency is 0.
  2. **Bounded and finite:** 32 draws of parameter values from each input's range, using the Task 8 xoshiro with `seed`. For each draw, run 48000 samples with signal inputs fed by `white-noise`. Then run again with each of `(special-values)`: its 64 samples go at the start, followed by zeros.
     - The output must satisfy `stable-p` with `:max-output` for finite inputs.
     - For special-value inputs, the run must finish. Non-finite output is reported, not failed, so a filter fed NaN may output NaN.
     - A failure message names the ugen, the input signal, the parameter values and the seed (Review Focus 2).
  3. **Block size:** the wrapper built at block 64 and at `:min-block-size`, run on the same input with a parameter event at sample 1000, gives bit-identical output.
  4. **Sample rate:** for ugens with a `:characteristic`, the characteristic frequency at 44100, 48000 and 96000 Hz, with the input set to 1000 Hz, is 1000 Hz within 0.5% (spec: "a 1 kHz cutoff stays at 1 kHz at 44.1, 48 and 96 kHz").
  5. **SIMD vs scalar:** reported "skipped: no SIMD before plan 3".
  6. **Determinism:** two runs of the same configuration are bit-identical.
- `contract-tests.lisp` contains `(define-contract-tests)` plus the spec's example:

  ```lisp
  (deftest-ugen lpf-basics
    (let ((r (measure-response (lpf :freq 1000 :q 0.707) :sample-rate 48000)))
      (assert-db (magnitude-at r 1000) -3.01 :tolerance 0.1)
      (assert-db (magnitude-at r 10000) -40 :at-most t)))
  ```

- [ ] **Step 1: Write failing tests:**
  - **`contract-catches-a-bad-ugen`:** register a deliberately broken test-only ugen, `bad-gain` (y = 1e7·in), plus `drifting-osc`, whose frequency term is `freq/48000` instead of `freq/sr`, so it ignores the sample rate. Their contract tests fail at checks 2 and 4 respectively, with messages naming the check. Remove both from the registry after the test.
  - The real tests: every built-in ugen passes all contracts.
- [ ] **Step 2: Run** `make test-lisp`. Expected: FAIL.
- [ ] **Step 3: Implement.** Total run time of `define-contract-tests` for the seven ugens must stay under 60 s on the M1 Max; report it in the commit message.
- [ ] **Step 4: Run** `make test`. Expected: PASS.
- [ ] **Step 5: Commit** `feat(measure): deftest-ugen and contract tests generated from ugen metadata`.

---

### Task 11: Loopback latency measurement and the CoreAudio output latency

**Files:**
- Create:
  - `engine/driver/coreaudio_latency.odin` (`#+build darwin`)
  - `engine/tests/loopback/loopback.odin`, built to `build/loopback-probe`
  - `lisp/tests/loopback-tests.lisp`, in a system `acousma/loopback-tests` that `make test` does not run
- Modify:
  - `engine/main/main.odin`: `--device <substring>` selects the playback device by case-insensitive name match; no match gives an error listing the device names.
  - `engine/driver/miniaudio.odin`, `Makefile` (targets `loopback-probe`, `test-loopback`), `lisp/src/server.lisp` (`boot` accepts `:device`)

**Interfaces:**
- Produces, darwin: `coreaudio_output_latency_frames :: proc(device_name: string) -> (frames: int, ok: bool)`.
  - It sums `kAudioDevicePropertyLatency`, `kAudioDevicePropertySafetyOffset` and `kAudioDevicePropertyBufferFrameSize` on the output scope, plus `kAudioStreamPropertyLatency` of the first output stream.
  - The miniaudio driver uses that sum as the adapter's `device_latency_frames` D (Task 3), and L = D + FIFO depth + block. If the query fails, it falls back to period × periods and prints a warning.
  - The startup line prints both the queried and the estimated values.
- Produces, `build/loopback-probe --device <substring>`:
  - Captures from the named input device at 48 kHz, one channel.
  - For each capture callback it reads `host_now_ns()` at entry (t_cb). The onset's host time is:

    ```
    t_cb − (frames from the onset sample to the end of the buffer) × 1e9 / sr − input_latency_ns
    ```

    `input_latency_ns` is the input device's latency on the input scope: device latency + safety offset + first stream's latency, **without** the buffer frame size, because the (n − i) frames term already counts back from the end of the buffer. (Plan correction, 2026-12-05: the first wording included the buffer; the first hardware run showed the resulting −64-sample bias.)
  - Prints `ONSET <host_ns>` for every rising edge crossing 0.5, then ignores input for 100 ms.
  - Prints `READY` once capturing. It exits on stdin EOF.
- Produces, test `loopback-latency`:
  1. Boot with `:driver :miniaudio :device "BlackHole"` and start the probe on "BlackHole".
  2. Play 10 one-sample clicks of value 1.0, 300 ms apart. Each is a `defsynth click () (out 0 1)` started at speaker time T and freed at T + 1/sr.
  3. For each click, the predicted arrival host time is computed from the timing record. The click is rendered at sample T × sr − L, and render sample S reaches the speakers at H, so the prediction is H + ((T × sr − L) − S) × 1e9 / sr.
  4. Report per-click and mean error in ms and in samples.
  5. Pass when |mean error| ≤ 1 ms and the standard deviation ≤ 0.5 ms.

  The test checks that `(now)` and the scheduling conversion agree with the hardware, and that L is right.
- [ ] **Step 1: Write the probe, the latency query, `--device` and the test.**
  - Odin unit test `test_device_match`: substring matching over a fixed list of names.
  - Implementers do not run the loopback test (it needs BlackHole and changes audio routing).
- [ ] **Step 2:** `make && make test`. Expected: PASS. Regular tests don't open devices.
- [ ] **Step 3: Hardware check (the user runs it).**
  - The user needs BlackHole 2ch installed (`brew install blackhole-2ch`; it may ask to restart CoreAudio). The controller gives the exact command, `make test-loopback`, and what to look for: per-click errors and the pass line.
  - If the mean error is outside 1 ms, the report shows the queried versus the estimated latency, and the controller stops to discuss it with the user before changing anything.
- [ ] **Step 4: Commit** `feat(measure): loopback latency measurement; CoreAudio output latency query`. Put the measured mean and standard deviation in the commit message.

---

### Task 12: miniaudio on Linux and a headless real-time check

**Files:**
- Modify: `engine/driver/miniaudio.odin` (remove `#+build darwin`), `Makefile`, `README.md`
- Delete: `engine/driver/miniaudio_other.odin` (the Linux stub)
- Create: `tools/linux-check.sh`

**Interfaces:**
- Produces, `make miniaudio-lib` on Linux: builds Odin's `vendor/miniaudio` static library if it is missing (`make -C $(odin root)/vendor/miniaudio/src`; the Odin root comes from `odin root`). The `engine` target depends on it on Linux; on macOS it does nothing.
- Produces, `tools/linux-check.sh`, for an Ubuntu 24.04 machine with the toolchain installed:
  1. `make && make test`.
  2. Start PulseAudio with a null sink, `pulseaudio --start --exit-idle-time=-1`, then `pactl load-module module-null-sink sink_name=acousma_null`.
  3. Run `make test-realtime`.
  4. Print `LINUX CHECK PASSED` or the failing step.
  - miniaudio picks PulseAudio. The tests check the clock and that no LATE notifications arrive; there is nothing to listen to.
- `README.md`: Linux prerequisites:
  - clang, make, `libzstd-dev` (to build SBCL 2.6 from source), PulseAudio for the headless check;
  - SBCL 2.6.x, because Ubuntu's 2.2.9 lacks functions the client uses;
  - Odin `dev-2026-12` for linux-arm64 or linux-amd64.
- [ ] **Step 1:** Remove the stub. Make `make` build the miniaudio library on Linux.
- [ ] **Step 2: Run** `make && make test` on macOS. Expected: PASS, unchanged.
- [ ] **Step 3: Run** `tools/linux-check.sh` in the OrbStack machine `acousma-linux`. It already has Odin under `~/tools`, SBCL 2.6.11 in `~/sbcl`, and Quicklisp; install `pulseaudio` with apt. Expected: `LINUX CHECK PASSED`. Record anything that needed changing in the commit message.
- [ ] **Step 4: Commit** `feat(driver): miniaudio on Linux; headless real-time check`.

---

## Self-review notes

- **Spec coverage, "Testing and measuring ugens":**
  - The harness: load, prepare, start and process are called directly. Inputs, events and parameter changes are placed at exact positions. Sample rate and block size are chosen per run; CPU features wait for SIMD in plan 3. FFT and windows are exported (Tasks 4–5).
  - Lisp with Parachute and metadata access (Tasks 6, 10). `.npy` and WAV export (Task 8).
  - Test signals, except trigger and note sequences (Task 8).
  - Measurements, except intermodulation, zipper noise and envelope timing (Task 9).
  - Kinds of test: tolerances, golden files (plan 1), references (Tasks 6–7), property draws (Task 10).
  - Contract tests, except SIMD (Task 10).
- **Not covered here:** benchmarks tracked over time. `cost-ns-per-sample` exists, but storing history is left for when there is CI.
- **Plan-1 decisions folded in:**
  - build time (Task 1);
  - Ruling 16 (Task 2, user chose hash keying);
  - `host_ns` (Task 3);
  - final-review minors: per-burst stamping and `now` waiting on the send lock (Task 3), CoreAudio latency approximate (Task 11).
- **The spec's `-thread-count:1` is kept.** Measured after the Task 1 fixes, dropping it saved about 5%, within noise on a loaded machine. Not worth a spec change.
