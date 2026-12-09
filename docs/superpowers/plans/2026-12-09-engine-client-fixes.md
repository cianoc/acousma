# Acousma Engine-Client Fixes Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** The engine client is fast enough, and reports enough, for the pattern track's player (P1b) to play 1000 notes a second. The four changes:
- `play` costs under 50 µs and 2 KB;
- the driver estimates late callbacks and likely underruns;
- `(engine-status)` reads the engine's counters;
- the default printer rate-limits `:late`;
- HELLO_OK reports the lead a client needs.

**Architecture:**
- **Lisp client (`lisp/src/`):**
  - `play` remembers each synthdef version's content hash per block size, so a repeat play skips the build path.
  - The build environment is read only at defined points.
  - New exports: `engine-status`, `refresh-build-environment` and three HELLO readers.
- **Engine (`engine/`):**
  - The adapter estimates late callbacks and likely underruns from its one clock read per callback.
  - `core` owns a `Device_Counters` struct that the driver writes and the control thread reads.
  - Protocol v4 adds STATUS, two HELLO_OK fields, and null-driver report options.

**Tech Stack:** Odin `dev-2026-12`; SBCL 2.6.11 with ASDF, CFFI, bordeaux-threads, uiop and Parachute; GNU make; GitHub Actions (ubuntu-latest, amd64).

**Spec:** `docs/spec.md`. The relevant sections are:
- "Growable limits and introspection" (`engine-status`);
- "Clocks and time" / "Scheduling ahead";
- "Audio backends";
- compiler step 8 ("Emit Odin, build, cache").

The exact new spec wording is below, approved before any code. Each edit lands in the commit of the task named.

## Scope

**In this PR:** the four fixes the owner listed on 2026-12-09.

**Not in this PR:**
- the rename to Nami (the next PR, after P1b merges);
- the rest of `engine-status` (pools, buses, CPU per node: later plans);
- a periodic stats stream;
- macOS CoreAudio overload notifications.

**Spec notes (temporary shortcuts):**
- **`(engine-status)` is a first slice:** device and late-event counters only. The rest of the spec's list lands with the features it measures (3c slabs and pools, plan 8 CPU per node).

## Spec wording (owner approves before Task 1)

**S1, compiler step 8** (Task 1). Append to the end of the step-8 paragraph:

> `play` remembers each synthdef version's content hash for each block size, so a play that needs no build does no file-system, hashing or ASDF work. The build environment (the Odin flags file, the Odin version and path, and the cache directory) is read when a synthdef is defined or built, when a server boots, and by `(refresh-build-environment)`; a change made in between takes effect at the next of those, and until then plays keep the version already loaded.

**S2, the `(engine-status)` bullet** (Task 3). Replace the bullet with:

> - `(engine-status)`: capacity and usage for nodes, per-synthdef pools, buffer memory, buses, queue fill levels, CPU per node, xruns, late events. It is a STATUS round trip to the engine. Device health is estimated, since miniaudio reports no xruns. A **late callback** is one that arrives more than 1.5 periods after the previous one. A **likely underrun** is counted when the frames delivered since the first callback fall behind the elapsed wall-clock time × the sample rate by more than the device buffer (periods × period frames); the comparison then starts again from that callback. Both are reported with the worst gap between callbacks, here and when the engine closes. Late events are counted exactly, including those whose notification was dropped because a queue was full. `(engine-status)` also counts the dropped notifications: those dropped because the RT thread's list of pending late reports was full, plus those dropped because the ring from the RT thread to the control thread was full.

**S3, the late-events bullet in "Scheduling ahead"** (Task 4). Replace "- Late events play immediately and send a structured "late by N ms" notification." with:

> - Late events play immediately and send a structured "late by N ms" notification. Every notification reaches the client's notification hook. The default hook prints the first at once, then at most one summary line per second (how many, and the worst lateness). `(engine-status)` gives the exact total.

**S4, a new bullet after "The engine reports the minimum safe latency…"** (Task 3):

> - At HELLO the engine reports its device latency D and its callback period, in frames. An event sent after its onset minus D minus one period is late. `server-device-latency`, `server-callback-period` and `server-required-lead` (D plus one period, in frames) return them. The null driver reports 0 for both unless the server is booted with `:report-latency` and `:report-period`. These change only what is reported, for tests.

## Global Constraints

- **Odin:** `tools/odin-version` (`dev-2026-12`).
- **SBCL:** exactly `tools/sbcl-version` (2.6.11). In the VM, pass `SBCL=$HOME/sbcl/bin/sbcl ODIN_PATH=$HOME/tools/odin-linux-arm64-nightly+2026-12-01/odin`.
- **Exactness:** no change to any synthdef's output, to the content hash, or to `*compiler-version*` (0.17.0). The hash input is unchanged; only when it is computed changes.
- **RT thread:** never allocates, locks, waits or makes system calls. New driver counters are plain fields on the RT side, published with relaxed atomics.
- **Protocol:** `PROTOCOL_VERSION :: 4` on both sides from Task 3. A v3 client is refused with the existing version-mismatch error.
- **Timing assertions:** the play-cost time limit and any timing-dependent check are reported, not asserted, when `CI` is set. Byte limits are asserted everywhere.
- **Standing rules:**
  - The spec is the source of truth, and edits land in the same commit as the code.
  - Never weaken or skip a test.
  - Every exported symbol gets a docstring with an example.
  - Stage files by explicit path. Never stage `.acousma-tabspaces-session.el`, `odin-issue-draft.md` or `docs/superpowers/specs/`.
- **Platform:** macOS arm64 first, then the Linux arm64 VM (`tools/linux-check.sh`) and Linux amd64 (CI).
- **Audio-device checks:** implementers never open a real device. The owner runs the miniaudio check in Task 5.

## Review Focus

1. **Redefining a synthdef, or a ugen it uses, between two plays on the same server.** Expected: the next play loads the new version, as today. The memo must never return a hash for an older version. Test in Task 1.
2. **Booting a second server at another block size, and playing the same synthdef on both.** Expected: each server gets the build for its own block size, and neither play touches the file system after the first. Test in Task 1.
3. **A device that stalls for several periods, then catches up.** Expected: one likely underrun and one late callback for the stall, not one per following callback. Test in Task 2, with the fake clock.
4. **A burst of 10,000 late events in one second.** Expected: at most two printed lines in that second, the hook called 10,000 times, and `(engine-status)` showing exactly 10,000 even if the engine's report queue overflowed. Test in Task 4.
5. **A v3 client against a v4 engine.** Expected: the existing version-mismatch error, naming both versions. Test in Task 3.

---

### Task 1: `play` without file-system, hashing or ASDF work

**Files:**
- Modify: `lisp/src/compiler/build.lisp`, `lisp/src/compiler/jobs.lisp`, `lisp/src/nodes.lisp`, `lisp/src/server.lisp` (boot reads the environment), `lisp/src/compiler/defsynth.lisp`, `lisp/src/package.lisp`, `docs/spec.md` (S1)
- Test: `lisp/tests/server-tests.lisp`

**Interfaces:**
- Produces `(refresh-build-environment)`. It re-reads the flags file, the Odin version and path, and the cache directory, and returns the new environment as a plist.
- `build-synthdef-1` takes the environment from the current snapshot, not from files.
- `play` looks up `(synthdef . block-size)` in a weak, `eq`-keyed memo on the synthdef object. It holds the hash and the environment snapshot it was computed under. A memo entry is valid only if its snapshot is the current one.

- [ ] **Step 1: Write failing tests**
  - `play-cost-benchmark`:
    - Boot a null-driver server and warm up with 100 play + free pairs of `test-tone`.
    - Time 2000 pairs. Assert the median per pair is under 50 µs (reported only under `CI`).
    - Assert bytes consed per pair (from `sb-ext:get-bytes-consed`) are under 2048.
    - Also record the 99th percentile and the maximum time per pair, timing each pair separately. They are reported, not asserted. The original problem had an 18 ms worst case.
  - `play-no-environment-reads`:
    - Count environment reads through a test-only `*build-environment-read-hook*`.
    - Assert 0 reads across 100 plays of an already-loaded synthdef.
  - `play-redefinition-reloads`:
    - Play, redefine the synthdef with a different body, then play.
    - Assert a LOAD was sent and the server's def-hash changed.
    - Repeat through a ugen change with `:propagate :explicit`, then `propagate-ugen`.
  - `play-flags-change-after-refresh`:
    - With `*synthdef-cache-directory*` in a temporary directory, bind `*odin-flags-file*` (new, test-visible) to a temporary copy.
    - Play, then append a comment line to the copy and play again: assert no rebuild.
    - Call `(refresh-build-environment)` and play: assert a new hash and one more `odin-build-count`.
  - `play-two-block-sizes-memo`:
    - Two null servers at 64 and 128, the same synthdef played on both.
    - Assert two hashes and 0 environment reads after the first play on each.
- [ ] **Step 2: Run** `make test-lisp`. Expected: FAIL. The benchmark should fail with about 0.7 ms and about 590 KB per pair on macOS.
- [ ] **Step 3: Implement** the snapshot and the memo.
  - Read the environment at load time, on `define-synthdef`, on every build entry point and at `boot`.
  - The memo stores no strings.
  - Trim the allocation that remains in `play` and `free` (`encode-args`, `wire-time`, `send-command`) until the byte limit holds. Record the per-pair breakdown in the report.
  - Add S1 to the spec.
- [ ] **Step 4: Run** `make test` (fasl cache cleared). Expected: PASS. Record the median, 99th percentile and maximum time, and the bytes, per pair on macOS and in the VM in the commit message.
- [ ] **Step 5: Commit** `perf(client): play skips the build path when nothing changed`.

### Task 2: late callbacks and likely underruns in the adapter

**Files:**
- Modify: `engine/driver/adapter.odin`, `engine/driver/miniaudio.odin`, `engine/core/` (new `Device_Counters`, in `control.odin` or a new `device.odin`)
- Test: `engine/driver/adapter_test.odin`

**Interfaces:**
- `core.Device_Counters` holds these fields, each an `i64` written with relaxed atomic stores:
  - `callbacks`
  - `late_callbacks`
  - `likely_underruns`
  - `worst_gap_ns`
  - `oversized_callbacks` (today's `overruns`, renamed in the report text)
- The adapter writes them through a pointer.
- `adapter_init` gains the period and periods: `period_frames`, `periods`.

Algorithm, in `adapter_pull`, using the existing `t_cb`:
- **Gap:** `gap = t_cb - prev_t_cb` from the second callback on. Update `worst_gap_ns`. When `gap > 1.5 × period_frames / sample_rate` (in ns), increment `late_callbacks`.
- **Likely underrun:**
  - Keep `base_t` and `base_frames` (frames delivered when `base_t` was set), both set at the first callback.
  - At each callback, `expected = (t_cb - base_t) × sample_rate / 1e9` and `shortfall = expected - (frames_delivered - base_frames)`.
  - When `shortfall > periods × period_frames`, increment `likely_underruns` and set `base_t = t_cb`, `base_frames = frames_delivered`.

- [ ] **Step 1: Write failing tests** with the fake clock:
  - Steady callbacks at exactly one period: everything 0, and `worst_gap_ns` is one period.
  - One gap of 2 periods: 1 late callback, 0 likely underruns.
  - A stall of `periods + 2` periods, then callbacks at the normal rate: 1 late callback and 1 likely underrun, and no more over the next 100 callbacks.
  - Callbacks 1.4 periods apart, with frames keeping pace: 0 late callbacks.
  - A slow drift where each callback is 1% late: likely underruns grow only when the shortfall passes the buffer, and the count matches the closed-form number.
- [ ] **Step 2: Run** `make test-odin`. Expected: FAIL.
- [ ] **Step 3: Implement** the counters and the algorithm.
  - `miniaudio_close` prints: `N callbacks, L late callbacks (gap over 1.5 periods), U likely underruns, worst gap X ms (estimates: miniaudio reports no xruns); O oversized callbacks`.
- [ ] **Step 4: Run** `make test`. Expected: PASS.
- [ ] **Step 5: Commit** `feat(driver): estimate late callbacks and likely underruns`.

### Task 3: protocol v4, STATUS and the HELLO lead

**Files:**
- Modify:
  - `engine/core/protocol.odin`, `engine/core/control.odin`, `engine/core/engine.odin` (a total late counter), `engine/main/main.odin` (`--report-latency`, `--report-period`; pass `Device_Counters` and D / period to control)
  - `lisp/src/protocol.lisp`, `lisp/src/server.lisp`, `lisp/src/package.lisp`
  - `docs/spec.md` (S2, S4)
- Test: `engine/core/protocol_test.odin`, `engine/core/control_test.odin`, `engine/tests/engine_exe_test.odin`, `lisp/tests/protocol-tests.lisp`, `lisp/tests/server-tests.lisp`

**Interfaces:**
- **`PROTOCOL_VERSION :: 4`** on both sides.
- **HELLO_OK** appends `device_latency u32` and `callback_period u32` after `output_latency`.
- **`MSG_STATUS = 8`** (no payload) and **`MSG_STATUS_OK = 104`**. The reply carries u64 fields in this order:
  - `callbacks`, `late_callbacks`, `likely_underruns`, `worst_gap_ns`, `oversized_callbacks`;
  - `late_events`: every late event the RT thread detected, counted on the RT side, including those whose report was dropped;
  - `late_notifications_dropped`: the sum of two engine counters, `Engine.late_dropped` (a late report not added because the RT thread's pending list `late_out` was full) and `Control_Rt.late_reports_dropped` (a late report not written because the RT-to-control ring was full). The docstring of `engine-status` names both.
- **`(engine-status &optional (server *server*))`** returns a plist with those keys as keywords, plus `:late-notifications-received`, a client-side count.
- **`server-device-latency`, `server-callback-period`, `server-required-lead`** return integers in frames.
- **`boot`** gains `:report-latency` and `:report-period` (default nil), passed only to the null driver; with miniaudio they are an error.

- [ ] **Step 1: Write failing tests:**
  - Odin encode/decode vectors for v4 HELLO_OK and STATUS / STATUS_OK.
  - `test_hello_old_versions_refused` extended to v3.
  - A control test: inject 3 late events with the late ring full, then STATUS reports `late_events = 3` and `late_notifications_dropped >= 1`.
  - engine_exe: `--report-latency 512 --report-period 256` appears in HELLO_OK.
  - Lisp: protocol vectors; `boot :report-latency 512 :report-period 256` gives `server-required-lead` 768; `(engine-status)` on a null server returns every key, with device counters 0.
- [ ] **Step 2: Run** `make test`. Expected: FAIL.
- [ ] **Step 3: Implement.**
  - The null driver's `Device_Counters` stay zero.
  - Add S2 and S4 to the spec, and docstrings with examples for every new export.
- [ ] **Step 4: Run** `make test`. Expected: PASS.
- [ ] **Step 5: Commit** `feat(protocol): v4 with STATUS and the client's required lead`.

### Task 4: rate-limited `:late` printing

**Files:**
- Modify: `lisp/src/server.lisp` (`default-notification-hook`, a client counter), `docs/spec.md` (S3)
- Test: `lisp/tests/server-tests.lisp`

**Interfaces:**
- **`default-notification-hook`** passes non-late notifications through as today.
- For `:late`, it prints the first at once: `acousma: late by X ms (node N)`. After that it prints at most one line per second: `acousma: K late events in the last T s, worst X ms late`.
- The receiver thread prints any pending summary once its second has passed, even if no further late event arrives. If the receiver's wait has no timeout, give it one, so it wakes at least every 250 ms. A pending summary is also printed at `quit`, so no count is lost.
- **The client counter** behind `:late-notifications-received` is incremented by the receiver thread for every `:late` reply.

- [ ] **Step 1: Write failing tests:**
  - **The printer on its own:** with an injectable clock and a string stream, 10,000 calls at clock 0.0–0.9 s print exactly 1 line. A call at 1.1 s prints the summary line with `9999 late events` and the right worst value.
  - **A burst, then silence:** a burst of late events, then none. The summary line appears within about 1.5 s of the burst's first event, with no further event or `quit`.
  - **End to end on a null server:** schedule 2,000 notes in the past. Assert at most 2 lines printed in one second, the hook called 2,000 times, and `(getf (engine-status) :late-events)` = 2,000.
- [ ] **Step 2: Run** `make test-lisp`. Expected: FAIL.
- [ ] **Step 3: Implement.** Add S3 to the spec.
- [ ] **Step 4: Run** `make test`. Expected: PASS.
- [ ] **Step 5: Commit** `feat(client): rate-limit late printing; exact late totals`.

### Task 5: checks

- [ ] **Step 1:** Run `tools/linux-check.sh` in the VM. Expected: LINUX CHECK PASSED. Record the Task 1 benchmark there.
- [ ] **Step 2:** Confirm amd64 CI is green on the branch.
- [ ] **Step 3: Owner's device check.** Give the owner the exact command to boot with `:driver :miniaudio`, play 1000 notes a second for 10 s, and print `(engine-status)` and the close line. Expected: no `:late` lines, late callbacks and likely underruns 0, and a `server-required-lead` that matches the device line on stderr. Wait for the owner's report.
- [ ] **Step 4:** Commit any fixes, one per problem, each with a test.

### Task 6: bounded node table (added after the final review)

The client's `node-synthdefs` table grew by one entry per note (about 35 bytes; about 126 MB an hour at 1000 notes a second). The owner chose to fix it here, by scheduled free times. Nodes that end on their own wait for engine node-end reports (plan 3c).

**Spec wording S5** (owner-approved). Add a bullet to "Nodes: ABI, lifecycle, voices and spawning", Lifecycle, right after "`(release n)` ends a note; `(free n)` stops immediately…":

> - The client remembers each node's synthdef, so that `set-param` can check parameter names before anything is sent. The rules use scheduled times, not the time a command is sent. A node's free time is the time its `free` is scheduled for (the earliest, if it was freed more than once); a `free` with no time is scheduled for now. A `set-param` scheduled at or after the node's free time is refused with `unknown-node` before anything is sent, and so is any `set-param` sent once that free time has passed. A `free` scheduled at or after the node's free time, or sent once that time has passed, does nothing and returns nil: its goal is already met. `set-param` or `free` on a node `play` never started is refused with `unknown-node`. The client drops a node's entry once its free time has passed, so the table holds only nodes that are running and not yet past their free time. A node that ends on its own (its envelopes finish, or `:dur` releases it) stays in the table until the engine reports node ends (plan 3c).

**Roadmap** (`docs/roadmap.md`, row 3c): after "`node-state`" in the lifecycle list, add: "node-end reports from the engine, so the client drops nodes that end on their own (envelopes, `:dur`), not only those freed by a timed `free`".

**Files:**
- Modify: `lisp/src/nodes.lisp`, `lisp/src/server.lisp` (the table and a free-time queue), `lisp/src/package.lisp` (export `unknown-node`), `docs/spec.md` (S5), `docs/roadmap.md`
- Test: `lisp/tests/server-tests.lisp`

**Interfaces:**
- **`unknown-node`**: a new exported condition, a subclass of `error`, with `node` and `server` slots, and a docstring with an example.
- **Free time:** each table entry records the node's earliest scheduled free time, in the client's engine-time seconds. A `free` with no time uses the client's current time.
- **Dropping entries:** a priority queue ordered by free time. `play`, `set-param` and `free` drop the entries whose free time has passed, in amortised O(log n) per call.
- **Node ids:** a node id is "started by `play`" when its client-id part is this server's and its counter is at most `server-node-counter`. This tells a dropped node (where `free` does nothing) from one never started (`unknown-node`), at no memory cost.
- **`free` returns:** the command's future when it sends, nil when it does nothing.
- **Speed:** the Task 1 limits still hold: under 50 µs median and 2 KB per play + free pair, measured by `play-cost-benchmark`.

- [ ] **Step 1: Write failing tests:**
  - **Bounded table:** 100,000 play + timed free pairs on a null server, rendering so the free times pass. At the end, the entry count is at most the number of notes whose free time has not yet passed.
  - **`set-param` before the free time** is sent.
  - **`set-param` at or after the free time** signals `unknown-node` and sends nothing.
  - **Untimed `free`:** a later `set-param` signals `unknown-node`.
  - **Two frees:** the earlier free time wins, and a second `free` scheduled at or after it returns nil and sends nothing.
  - **`set-param` sent after the free time has passed**, even if scheduled earlier, signals `unknown-node`.
  - **`free` after the free time has passed** returns nil and sends nothing.
  - **Never started:** `set-param` and `free` on a node `play` never started signal `unknown-node`.
- [ ] **Step 2: Run** `make test-lisp`. Expected: FAIL.
- [ ] **Step 3: Implement.** Add S5 to the spec and the roadmap line, and update the `play`, `set-param` and `free` docstrings.
- [ ] **Step 4: Run** `make test`. Expected: PASS, including `play-cost-benchmark`.
- [ ] **Step 5: Commit** `fix(client): the node table stays bounded; free after the free time is a no-op`.
