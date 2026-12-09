# Acousma Plan 3a: Compiler Core Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** The compiler becomes the one the spec describes for single-rate code: rate classes (constant, init, block, sample), load-phase hoisting with an initial state image, regions fused into one loop each, `z1` and `fb`, multichannel expansion, SIMD across channels and across time, and a public `defugen` in which the built-in ugens are rewritten. Builds run in parallel at low priority, CI runs on Linux amd64, and every engine thread and the harness flush denormals.

**Architecture:**
- **Lisp compiler** (`lisp/src/compiler/`): the graph IR gains widths and new ops (Tasks 5, 6, 9, 10). A new loop IR (`loop-ir.lisp`) sits between the graph IR and Odin: it assigns rate classes, forms regions and lists, per phase (load, update, segment), what each computes (Tasks 7, 8, 10, 12). `emit.lisp` prints Odin from the loop IR only. `defugen.lisp` parses user ugens into an IR template inlined at each call (Task 11).
- **Builds** (`build.lisp`, new `jobs.lisp`): a build queue with `:compile-jobs` workers from the server profile (Task 1).
- **Engine and harness:** a small C helper sets the floating-point mode (Task 3); protocol v3 binds several (library, descriptor, name) entries in one step (Task 5).
- **Measure** (`lisp/measure/`): the SIMD-vs-scalar contract, special values through parameters, and cost measurements (Tasks 12, 14, 15).

**Tech Stack:** Odin `dev-2026-12` (`tools/odin-version`), `base:intrinsics` for SIMD lanes, a C compiler and `ar` (as for `ma_info.c`); SBCL with ASDF, CFFI, bordeaux-threads, uiop and Parachute; GNU make; GitHub Actions (ubuntu-latest, amd64).

**Spec:** `docs/spec.md`. The sections are "Compiler pipeline and IR" (stages 2, 4, 6, 7, 8; fusion; SIMD across channels; updating ugens while running), "The language" (ugens, arithmetic and expansion, feedback, `defugen`), "Nodes" (three-phase init, starting mid-block), "Process and thread architecture" (floating-point state; server profiles), "Testing and measuring ugens" (cost; SIMD vs scalar contract). Where this plan and the spec disagree, the spec wins unless this plan says "Spec note".

## Scope

In this plan:
- **User carry-overs (2026-12-05):** parallel builds and `:compile-jobs` (Task 1); batching benchmarked against parallel builds, with the spec wording decided afterwards (Task 2); FTZ/DAZ in the engine and harness (Task 3); CI on ubuntu-latest amd64 (Task 4); unary `(- x)` and `(/ x)`, an explicit LOAD replacing the empty-name behaviour, a monotonic guard on `(now)` (Task 5); special values through parameters in contract tests (Task 14).
- **Roadmap row 3a:** the expression language that ugens are written in (Task 6); rate classes and load-phase hoisting (Task 7); the initial state image (Task 8); multichannel expansion (Task 9); per-sample regions, `z1`, `fb`, fusion and vectorising across time (Task 10); public `defugen` (Task 11); SIMD across channels and the SIMD-vs-scalar contract (Task 12); recompiling dependents when a ugen changes (Task 13); cost measurements (Task 15); Graphviz export (Task 16).

Not in this plan: typed parameters, ranges, loops, numeric types, band-limited oscillators (3b); lifecycle, buses, buffers, NaN protection, `:debug` builds (3c onward); oversampling and the frame domain (4); demand streams and spawning (5).

**Spec notes (temporary shortcuts, each to be removed by the plan named):**
- **Cost in nanoseconds, not cycles** (Task 15). Apple silicon has no user-mode cycle counter, so cost is measured with the monotonic clock. Permanent unless a later plan finds a portable cycle counter.
- **`:expand nil` inputs** receive the whole multichannel value, but until 3b's arrays the body can only use it through `mix` and `(chan x i)` with a literal `i` (Task 9).
- **SIMD across loop iterations** waits for 3b's loops. SIMD across instances stays "Later".
- **Compiler step 8, "kept off the cores used by the RT and worker threads":** not done. macOS has no affinity API; on Linux it lands with workers in plan 8.
- **"The compiler warns when start-phase work is heavy":** nothing in 3a puts heavy work in start; the warning comes with 3c's slabs and plan 5's spawning.
- **Batched rebuilds at a new block size and on project restore** (compiler step 8; block-size paragraph): not done. PLAY builds each synthdef the first time it plays at a block size. Only a ugen change rebuilds in batches. A caller can batch by hand with `(build-synthdefs names :block-size n)`. Lands with plan 9a (compiler service and boot-time rebuild).
- **Compiler step 8 and the two batching references** (spec "The language", block-size paragraph; "Build order and measured data") stay unchanged until Task 2's numbers are in and the user approves new wording.

## Global Constraints

- **Odin:** the release in `tools/odin-version` (`dev-2026-12`). Synthdef flags come from `tools/odin-flags-<os>`.
- **SBCL:** the release in `tools/sbcl-version` (`2.6.11`, from Task 4), on every machine. Other versions are refused. In the VM, non-interactive shells don't have `~/sbcl/bin` on `PATH`, so pass `SBCL=$HOME/sbcl/bin/sbcl`.
- **Synthdef builds:** each build is single-threaded (`-thread-count:1`) at low priority: `nice -n 10` on Linux; `taskpolicy` at utility QoS on macOS (Task 1). Emitted source imports only `engine:abi` and `base:intrinsics`, and declares libm functions directly (`foreign import libm "system:m"`), so a build pulls in no `core:` package. Every change to emitted code bumps `*compiler-version*`.
- **Exactness:** reference tests (`matches-reference`), golden tests (`matches-golden`), two-names, harness-vs-engine and SIMD-vs-scalar comparisons are bit-equal. No refactor in this plan may change a single output bit of an existing synthdef. If one does, stop and report; never loosen a comparison or regenerate a golden file.
- **No constant folding in Lisp.** Arithmetic on constants is computed by the emitted Odin (in `load` from Task 7), in the order written, so results are the ones the engine computes.
- **Standing user rules:** the spec is the source of truth; spec changes are proposed and approved before they are made, and land in the same commit as the code; never weaken or skip a test; every spectral measurement has at least one test with a non-bin-centred input and a known expected answer.
- **Platform:** macOS arm64 first, then Linux arm64 (OrbStack VM, `tools/linux-check.sh`) and Linux amd64 (CI, from Task 4). Shared libraries are `.dylib` or `.so`.
- **Audio:** f64 and planar inside the engine and harness. The RT thread never allocates, locks, waits or makes system calls. Every engine thread and every harness call runs with flush-to-zero (and denormals-are-zero on x86) from Task 3.
- **Protocol:** `PROTOCOL_VERSION :: 3` after Task 5; otherwise plan 2's wire format.
- **Content hash:** as plan 2 (IR, ugen fingerprints, compiler, ABI, Odin version, flags, block size, target), plus the `:simd` build option from Task 12. A ugen's fingerprint is its IR template from Task 11.
- **Timing-dependent assertions** (Task 1's `:max-concurrent` lower bound, Task 15's denormal ratio) are reported but not asserted when the `CI` environment variable is set; they stay asserted locally. Nothing else is relaxed under CI.
- **Tests:** Parachute for Lisp, `core:testing` for Odin, run from the repository root by `make test`. Real-time and loopback checks keep their own targets. Stage files by explicit path; never stage `.acousma-tabspaces-session.el`.
- **No path is assumed to be on `PATH`** (`*odin-path*`, `*engine-path*`, `*harness-library-path*`; `taskpolicy` and `nice` are looked up by absolute path).

## Review Focus

1. **Flush-to-zero changing a bit-exact comparison.** A reference run in SBCL keeps subnormals; the engine and harness now flush them. Expected: no existing reference or golden test changes; tests that drive filters into the subnormal range either avoid it or compare against a reference that flushes the same way. Test in Task 3.
2. **Multichannel expansion with lists of different lengths, nested lists, and widths that don't fill a SIMD vector.** Expected: shorter lists wrap (SuperCollider's rule); nested lists expand recursively; a width-3 value padded to 4 lanes never writes a fourth output channel and its pad lane never reaches `mix`. Tests in Tasks 9 and 12.
3. **A parameter event, or a node start, at an offset that is not a multiple of the vector width.** Expected: the scalar prologue and epilogue around time-vectorised loops give exactly the scalar result, for `start` 0 to 7 and events at offsets 1, 2, 3 and 5. Tests in Tasks 10 and 12.
4. **The same `defugen` called twice in one synth, a `defugen` calling another, and redefining the inner one.** Expected: each call has its own state; redefining the inner ugen rebuilds every synthdef that uses it, directly or through the outer one, and switches them all or none. Tests in Tasks 11 and 13.
5. **Two builds of one synthdef at once, and one failing build among many.** Expected: one `odin build` per hash; a failing build reports that synthdef and its Odin output, and the other builds still finish. Tests in Task 1.

---

## Repository layout (new and changed)

```
.github/workflows/ci.yml            # (Task 4)
tools/ci-setup.sh                   # installs Odin, SBCL, Quicklisp for CI (Task 4)
tools/bench-build.sh                # 20-synthdef parallel benchmark (Task 1), batching (Task 2)
engine/fpenv/fpenv.c, fpenv.odin    # floating-point mode helper (Task 3)
engine/core/protocol.odin, control.odin   # protocol v3 LOAD (Task 5)
harness/harness.odin                # FTZ per call; timed runs (Tasks 3, 15)
lisp/src/profile.lisp               # server profiles (Task 1)
lisp/src/compiler/jobs.lisp         # build queue (Task 1)
lisp/src/compiler/graph.lisp        # new ops, let, widths, expansion, z1/fb (Tasks 5, 6, 9, 10)
lisp/src/compiler/loop-ir.lisp      # rate classes, regions, phases (Tasks 7, 8, 10, 12)
lisp/src/compiler/emit.lisp         # prints Odin from the loop IR (Tasks 7–12)
lisp/src/compiler/defugen.lisp      # public defugen (Task 11)
lisp/src/compiler/ugen-library.lisp # built-ins rewritten in defugen (Task 11)
lisp/src/compiler/propagate.lisp    # dependents and the all-or-nothing switch (Task 13)
lisp/src/compiler/graphviz.lisp     # (Task 16)
lisp/measure/contracts.lisp, measurements.lisp   # (Tasks 12, 14, 15)
```

---

### Task 1: Parallel synthdef builds and server profiles

**Files:**
- Create: `lisp/src/profile.lisp`, `lisp/src/compiler/jobs.lisp`
- Modify: `lisp/src/compiler/build.lisp`, `lisp/src/server.lisp` (`boot :profile`, `:overrides`), `lisp/acousma.asd`, `tools/bench-build.sh`, `Makefile`
- Test: `lisp/tests/compiler-tests.lisp`

**Interfaces:**
- Produces: `*server-profiles*`, a plist of profiles `(:live (...) :installation (...))`, each a plist of settings. This task defines `:compile-jobs` (default `:auto` in both); Task 13 adds `:propagate` (`:auto` in `:live`, `:explicit` in `:installation`).
- Produces: `(profile-setting key &optional (server *server*))`: the running server's profile with its overrides, else `*default-profile*` (`:live`) with `*profile-overrides*`.
- Produces: `boot` accepts `:profile` (default `:live`) and `:overrides` (a plist); an unknown profile or setting is an error naming the valid ones.
- Produces: `(resolve-compile-jobs setting &key cores audio-threads)` → a positive integer. `:auto` is 1 when `cores` ≤ 4, else `(max 1 (min 8 (- cores audio-threads 2)))`. An integer is used as given (must be ≥ 1). `cores` defaults to `(available-cpu-count)`: `sysctl -n hw.activecpu` on macOS, the affinity mask's count (`nproc`) on Linux. `audio-threads` defaults to 1 (the RT thread; plan 8 adds workers).
- Produces: `(build-synthdefs names &key block-size jobs)` → a list of `(library hash)` in the order of NAMES. It runs at most JOBS (default: the resolved `:compile-jobs`) builds at once on a pool of bordeaux threads. Names with the same hash share one build. It waits for every build; if any failed it then signals `synth-build-errors`, whose `synth-build-errors-failures` is a list of `synth-build-error`, after the successful libraries are in the cache.
- Produces: `build-synthdef` keeps its signature and builds through the same queue (one job).
- Produces: `(build-statistics)` → plist `:builds` (count of `odin build` runs, as `odin-build-count`) `:max-concurrent` (most builds observed running at once since the last `(reset-build-statistics)`).
- Produces: the build command's priority prefix: macOS `/usr/sbin/taskpolicy -c utility`; Linux `nice -n 10`. `*build-qos*` (`:utility` or `:background`, macOS only) selects the clamp, for the benchmark.

- [ ] **Step 1: Write failing tests** in `compiler-tests.lisp`:
  - `compile-jobs-auto`: `(resolve-compile-jobs :auto :cores c :audio-threads 1)` is 1, 1, 1, 3, 7, 8 for c = 1, 2, 4, 6, 10, 16; `(resolve-compile-jobs 3 :cores 2)` is 3; `(resolve-compile-jobs 0)` signals an error.
  - `profile-settings`: with no server, `(profile-setting :compile-jobs)` is `:auto`; binding `*profile-overrides*` to `(:compile-jobs 2)` gives 2; `(profile-setting :nope)` signals an error naming `:compile-jobs`.
  - `parallel-builds`: six distinct synthdefs built with `:jobs 3` give six libraries that exist; `:builds` grew by 6; `:max-concurrent` is at most 3, and at least 2 (timing-dependent: reported but not asserted when the `CI` environment variable is set).
  - `parallel-builds-sequential`: the same with `:jobs 1` gives `:max-concurrent` 1.
  - `parallel-builds-share-hash`: `(build-synthdefs '(a b a))`, where `b` has `a`'s body under another name, runs one `odin build` and returns three entries with one hash.
  - `parallel-builds-one-fails`: three synthdefs, the second forced to fail through `*build-flags-hook*` (test-only: a function of the synthdef name returning extra flags, not part of the hash) appending an invalid flag; `synth-build-errors` lists exactly that synthdef, and the first and third libraries exist.
- [ ] **Step 2: Run** `make test-lisp`. Expected: the new tests FAIL.
- [ ] **Step 3: Implement** the profile, the queue and the priority prefix. Fix plan 2's deferred minor: `bench-build.sh` must fail when SBCL fails (no `grep … || true` hiding errors).
- [ ] **Step 4: Extend `make bench-build`.** Keep the empty and test-tone lines. Add: 20 distinct synthdefs (test-tone with 20 different constant multipliers, so 20 hashes), clean cache, best of 3, at 1 job and at `:auto` (print the resolved count). On macOS, run the `:auto` case at both `:utility` and `:background` QoS. Output lines: `20 synthdefs, 1 job: N ms`, `20 synthdefs, J jobs (utility): N ms`, `20 synthdefs, J jobs (background): N ms`.
- [ ] **Step 5: Run** `make test` (PASS) and `make bench-build` on macOS; record every line in the commit message.
- [ ] **Step 6: Commit** `feat(compiler): parallel synthdef builds at low priority; server profiles`.

---

### Task 2: Batching benchmarked against parallel builds (spec checkpoint)

**Files:**
- Modify: `lisp/src/compiler/emit.lisp` (several synthdefs in one library), `lisp/src/compiler/build.lisp` (`%build-batch`, internal), `tools/bench-build.sh`
- Test: `lisp/tests/measure-tests.lisp`

**Interfaces:**
- Produces (internal, benchmark only until the user decides): `(%build-batch names &key block-size path)` writes one library holding every synthdef in NAMES. Each descriptor's `name` and `hash` are that synthdef's own hash, as a single build would give it. Package-level identifiers are prefixed per synthdef (`s<k>_`). Returns the library path.
- Produces: `bench-build` lines `rebuild 20, batched: N ms` and `single evaluation: plain N ms, batched N ms` (a batch of one).

- [ ] **Step 1: Write failing tests** in `measure-tests.lisp`:
  - `batch-matches-single-builds`: a batch of three synthdefs (test-tone, a sine with a parameter, a filter on an audio input) loads in the harness with `ah_num_defs` 3; each descriptor's hash equals its synthdef's `synthdef-hash`; rendering each descriptor (2 s, with parameter events at offsets 0, 17 and 63) is bit-equal to rendering its single-build library.
- [ ] **Step 2: Run** `make test-lisp`. Expected: FAIL.
- [ ] **Step 3: Implement** the batched emission and the benchmark lines. Nothing outside the benchmark and this test calls `%build-batch`.
- [ ] **Step 4: Run** `make test` (PASS) and `make bench-build` on macOS and in the Linux VM.
- [ ] **Step 5: Commit** `perf(compiler): benchmark batched libraries against parallel builds`, with every number in the message.
- [ ] **Step 6: STOP and report to the user.** Give both machines' numbers for the 20-synthdef rebuild (1 job, `:auto` at utility and background QoS, batched) and for a single evaluation (plain, batched). Propose wording for compiler step 8, for the block-size paragraph in "The language" ("batched, about 150 ms per build …") and for "Build order and measured data" ("Further cuts, if ever needed: batching …"). Wait for approval. The approved wording, and any task the decision needs (for example using batches for block-size rebuilds), is added to this plan before work continues; the spec edit lands in the commit of the code it describes, or in its own commit if no code changes.

---

### Task 3: Flush denormals in every engine thread and in the harness

**Files:**
- Create: `engine/fpenv/fpenv.c`, `engine/fpenv/fpenv.odin` (package `fpenv`), `engine/tests/fpenv_test.odin`
- Modify: `engine/main/main.odin` (main thread: control loop and offline render), `engine/driver/miniaudio.odin` (start of each callback), `harness/harness.odin`, `lisp/measure/harness.lisp`, `Makefile` (`build/libacousma_fpenv.a`, linked by the engine and the harness)
- Test: `engine/tests/fpenv_test.odin`, `harness/harness_test.odin`, `lisp/tests/measure-tests.lisp`

**Interfaces:**
- Produces (C): `uint64_t acousma_fp_enable_ftz(void)` returns the previous mode and sets arm64 FPCR.FZ (bit 24), or x86-64 MXCSR FTZ (bit 15) and DAZ (bit 6); `void acousma_fp_restore(uint64_t)`; `int acousma_fp_ftz_enabled(void)`.
- Produces (Odin, `engine:fpenv`): `enable_ftz :: proc "c" () -> u64`, `restore :: proc "c" (old: u64)`, `ftz_enabled :: proc "c" () -> bool`. Synthdefs never import it.
- Produces: the harness sets FTZ for the duration of `ah_start` and `ah_run` and restores the caller's mode on return, so SBCL's own mode is untouched. `ah_set_ftz(inst, enabled: i32)` turns it off per instance (default on), for Task 15's denormal measurement. Lisp: `run-synthdef … :ftz t` (default).

- [ ] **Step 1: Write failing tests:**
  - Odin `test_ftz_flushes`: after `enable_ftz`, multiplying the smallest normal double (read through a pointer, so it is not folded) by 0.25 gives +0; after `restore`, it gives the subnormal 2^-1024.
  - Odin `test_engine_threads_ftz`: the fixture `engine/testdata/fp_probe` outputs its parameter (default: the smallest normal double) times 0.25 every sample. An offline render through the engine executable gives +0 on every sample; the same fixture run without FTZ gives the subnormal.
  - Lisp `harness-flushes-denormals`: `onepole` at 20 Hz fed `(denormal-tail …)` for 1 s produces no subnormal output with `:ftz t` and at least one with `:ftz nil`. SBCL's own mode is the same before and after the run.
  - Lisp `ftz-keeps-reference-tests-exact`: every existing `matches-reference` and `matches-golden` comparison runs with FTZ on (the default) and stays bit-equal.
- [ ] **Step 2: Run** `make test`. Expected: the new tests FAIL.
- [ ] **Step 3: Implement.** The engine's main thread enables FTZ before the control loop; the miniaudio callback enables it on entry each time (it costs one register write and miniaudio owns the thread).
- [ ] **Step 4: Run** `make test`. Expected: PASS. **If any existing reference or golden comparison fails, stop and report** the test, the sample index and both values, and propose a Lisp reference that flushes subnormals the way the engine does (rather than avoiding the signal). Do not loosen the comparison or change the test signal.
- [ ] **Step 5: Commit** `feat(engine): flush denormals on engine threads and in the harness`.

---

### Task 4: CI on Linux amd64

**Files:**
- Create: `.github/workflows/ci.yml`, `tools/ci-setup.sh`, `tools/sbcl-version`
- Modify: `README.md` (what CI runs; SBCL pinned like Odin), `Makefile` (SBCL version guard), `tools/linux-check.sh`

**Interfaces:**
- Produces: a workflow on `push` (every branch) and `pull_request`, job `linux-amd64` on `ubuntu-latest`: checkout, `tools/ci-setup.sh`, `make`, `make test`. It caches the Odin and SBCL downloads and Quicklisp by version.
- Produces: `tools/ci-setup.sh <install-dir>`: installs the Odin release named in `tools/odin-version` for linux-amd64, the SBCL release named in `tools/sbcl-version` (from sbcl.org's binary release), Quicklisp and the systems `lisp/acousma.asd` needs. It prints the versions it installed. It installs nothing that `make test` doesn't need (no PulseAudio: the real-time checks are not run in CI).

- Produces (user decision, 2026-12-05): `tools/sbcl-version` holds `2.6.11`. SBCL is pinned like Odin, because the bit-exact references depend on how SBCL compiles floating point. For example, Ubuntu's SBCL 2.2.9 fuses `(- x (* k v))` into one FMSUB on arm64, and `hpf-matches-reference` then fails by 1 ulp.
  - Every Lisp target in the Makefile (`test-lisp` and the others that run `$(SBCL)`) first checks that `$(SBCL) --version` is exactly that version. Any other version, older or newer, is refused with a message naming both versions and the `SBCL=` override.
  - `tools/ci-setup.sh` and `tools/linux-check.sh` read the same file.

- [ ] **Step 0: SBCL guard test.** Write a fake `sbcl` script in a temporary directory that prints `SBCL 2.2.9.debian`. `make test-lisp SBCL=<it>` must fail before running any test, and its output must name `2.2.9.debian` and `2.6.11`. Add this check to `make test`, as a shell test the Makefile runs. Then write the guard so the check passes.
- [ ] **Step 1: Write** `tools/ci-setup.sh` and `.github/workflows/ci.yml`.
- [ ] **Step 2: Push the branch** to `upstream` and watch the run (`gh run watch`). Expected first time: either green, or amd64 failures that nothing has tested before.
- [ ] **Step 3: Fix amd64 failures** one commit each, with a test that fails before the fix where one is possible. **If a failure is a struct-layout mismatch in an Odin binding (like plan 2's `pthread_mutex_t`), stop and report** with the sizes measured, before working around it.
- [ ] **Step 4: Run** `make test` locally and confirm the CI run on the branch is green. Record the run URL in the commit message.
- [ ] **Step 5: Commit** `ci: build and test on Linux amd64`.

---

### Task 5: Unary minus and reciprocal; protocol v3 LOAD; monotonic `(now)`

**Files:**
- Modify: `lisp/src/compiler/graph.lisp`, `emit.lisp`; `engine/core/protocol.odin`, `control.odin`; `lisp/src/protocol.lisp`, `server.lisp`, `nodes.lisp`; the multi-descriptor fixture tests in `engine/core/control_test.odin` and `lisp/tests/server-tests.lisp`; `README.md`
- Test: `lisp/tests/compiler-tests.lisp`, `reference.lisp`, `protocol-tests.lisp`, `server-tests.lisp`; `engine/core/protocol_test.odin`, `control_test.odin`

**Interfaces:**
- Produces: `(- x)` → IR `(id :neg x)`, emitted as `-x`. `(/ x)` → `(id :/ c x)` where `c` is the constant 1d0; a constant-0 operand is still an error.
- Produces: `PROTOCOL_VERSION :: 3`. `Load_Synthdef` is a list of entries, each `{path, descriptor, display_name}` (all strings, `descriptor` being the descriptor's `name` in its library, which for compiled synthdefs is the hash). The control thread validates every entry first: the library opens, the descriptor exists, the display name is non-empty. If any entry fails, nothing is bound and the reply is one `invalid_argument` error naming each failing entry. Otherwise every name is bound in one control step, so a NEW_NODE sent after the LOAD sees all of them. The empty-display-name rule is removed.
- Produces (Lisp): `(load-synthdef-entries entries &key server)` → a future; `ensure-synthdef-loaded` sends one entry.
- Produces: `now` never returns less than the last value it returned for that server (`server-last-now`, read and updated under the timing lock). The docstring loses "monotonic only offline". Plan 5's DLL filter replaces this guard.

- [ ] **Step 1: Write failing tests:**
  - `unary-minus` and `reciprocal`: `(- x)` and `(/ x)` over a test signal match `(- x)` and `(/ 1d0 x)` in Lisp bit for bit; `(- -0d0)` gives +0d0 and `(- 0d0)` gives -0d0 (sign flip, not subtraction from 0); `(/ 0)` is a compile error.
  - Odin `test_load_entries_atomic`: a LOAD with two valid entries and one naming a missing descriptor binds nothing and replies with one error naming that entry; the same LOAD without the bad entry binds both.
  - Odin `test_load_rejects_empty_name`: an entry with an empty display name is an error.
  - Lisp `load-entries-bind-each-descriptor`: the two-descriptor fixture loads with explicit entries and both names play.
  - `now-never-steps-back`: with a fake timing record whose host time moves backwards by 1 ms between two reads, the second `(now)` equals the first.
- [ ] **Step 2: Run** `make test`. Expected: FAIL.
- [ ] **Step 3: Implement.** Bump `*compiler-version*`.
- [ ] **Step 4: Run** `make test`. Expected: PASS.
- [ ] **Step 5: Commit** `feat: unary minus and reciprocal; protocol v3 binds load entries atomically; now never steps back`.

---

### Task 5b: Batched builds, with a per-synthdef fallback (user decision, 2026-12-05)

Decided at Task 2's checkpoint (option A). It comes after Task 5 because a batched library holds several descriptors, and only protocol v3's LOAD entries name the descriptor to bind.

**Files:**
- Modify: `lisp/src/compiler/jobs.lisp` (`build-synthdefs` batches), `lisp/src/compiler/build.lisp` (`%build-batch` becomes the batch builder; the cache maps each hash to its library and descriptor), `lisp/src/nodes.lisp` (LOAD entries carry the batched library's path and the synthdef's hash as descriptor), `tools/bench-build.sh`, `docs/spec.md`
- Test: `lisp/tests/compiler-tests.lisp`, `lisp/tests/server-tests.lisp`

**Interfaces:**
- Consumes: Task 1's `build-synthdefs`, process-wide limit and `synth-build-errors`; Task 2's `%build-batch`; Task 5's LOAD entries `{path, descriptor, display_name}`.
- Produces: `build-synthdefs` builds every uncached hash of one call in one batched library when there are two or more; with one it builds a single library as before. It still returns `(library hash)` per name, in the order of NAMES; batched synthdefs share the library path.
- Produces: the cache finds a hash that was built in a batch. `<cache>/<hash>/` records the batch library's path, so a later `build-synthdef` or `build-synthdefs` of that hash is a cache hit with 0 builds. Only a complete batch library is recorded, like a single build's rename.
- Produces: **the fallback.** If a batched build fails, each synthdef of the batch is rebuilt on its own, in parallel up to `:compile-jobs` (through the process-wide limit). The ones that build are cached and returned. Then `synth-build-errors` lists exactly the failing synthdefs, each with its own error, as for parallel builds today.
- Task 13's propagation keeps its all-or-nothing switch: it uses these per-synthdef results, and replaces nothing in the registry unless all succeed.
- The engine already unloads a library with its last def (control.odin), so a batched library stays loaded while any of its synthdefs is bound or running, and needs no engine change.

- [ ] **Step 1: Write failing tests:**
  - `batch-build-five`: `build-synthdefs` on five uncached synthdefs runs exactly 1 `odin build` (statistics `:builds`). Each returned library holds its synthdef's descriptor under its hash. Rendering each in the harness (2 s, parameter events at offsets 0, 17 and 63) is bit-equal to its single-build library.
  - `batch-cache-hit`: after `batch-build-five`, `build-synthdef` of any of the five, and `build-synthdefs` of all five, run 0 builds and return the batch library.
  - `batch-fallback-one-broken`: a batch of five in which one synthdef uses a test-only ugen whose Odin does not compile. The first build is the batch (it fails), then the five single builds follow. Four libraries end up in the cache, each loading and rendering. `synth-build-errors` lists exactly one failure, naming the broken synthdef.
  - Server test `batch-load-and-play`: two synthdefs built in one batch are loaded with one v3 LOAD (two entries, one path) and both play at once (`:driver :null`, offline render, both non-silent).
- [ ] **Step 2: Run** `make test`. Expected: FAIL.
- [ ] **Step 3: Implement.** Bump `*compiler-version*` only if emitted code changes.
- [ ] **Step 4: Bench.** Add `rebuild 20, batched in K parallel batches: N ms` for K = the `:auto` job count (the 20 split evenly). Run `make bench-build` on macOS and in the VM (`SBCL=$HOME/sbcl/bin/sbcl`). Report every number. The decision on splitting large batches is the user's; this task only measures it.
- [ ] **Step 5: Spec**, in this task's commit. Use the approved wording (below) for compiler step 8, the block-size paragraph, "Build order and measured data", and the `:compile-jobs` row of the server-profiles table with its `:auto` sentence. Update the measured numbers to this task's bench if they differ.
- [ ] **Step 6: Run** `make test`. Expected: PASS.
- [ ] **Step 7: Commit** `feat(compiler): build synthdefs that arrive together in one library, with a per-synthdef fallback`, with the bench numbers in the message.

Approved spec wording (2026-12-05):

- Step 8: "8. **Emit Odin, build, cache.** Each synthdef becomes Odin source built into a shared library, at low OS priority (utility QoS on macOS, `nice` on Linux) with -thread-count:1 and kept off the cores used by the RT and worker threads, so compiling during a performance doesn't take CPU from the audio. Builds that arrive together (a ugen change recompiling its dependents, a new block size, restoring a project) go into one batched library, each synthdef registered under its own hash. If a batched build fails, its synthdefs are rebuilt one by one, in parallel up to `:compile-jobs`, so only the failing ones are reported and the rest are kept; a ugen change still switches its dependents all or nothing. Independent builds run in parallel up to the profile's `:compile-jobs`. Libraries are cached by content hash, so re-evaluating an unchanged definition is instant."
- Block-size paragraph: replace "(batched, about 150 ms per build plus a few ms per synthdef)" with "(in one batched library: about 200 ms plus about 13 ms per synthdef on a 10-core Mac, 90 ms plus 14 ms in a Linux arm64 VM)".
- Build order and measured data: replace "each extra synthdef in a batch adds about 4 ms" and "Further cuts, if ever needed: batching, and trimming or caching the runtime." with the paragraph "**Measured again in plan 3a** (Odin dev-2026-12; 10-core Mac / 9-core Linux arm64 VM): a single build takes about 220 / 100 ms. Twenty synthdefs take 4.6 / 2.1 s one at a time, 1.15 / 0.52 s in parallel at 7 / 6 jobs, and 0.47 / 0.37 s batched into one library; each extra synthdef in a batch adds about 13 ms. Background QoS on macOS is about 10× slower than utility, so builds use utility. Further cuts, if ever needed: building large batches in parallel, and trimming or caching the runtime."
- Server profiles table: the row "| Concurrent synthdef builds (`:compile-jobs`) | `:auto` | `:auto` |", and below the table: "`:auto` is 1 on machines with 4 cores or fewer, else cores − audio threads − 2, at most 8."

---

### Task 6: The expression language

**Files:**
- Modify: `lisp/src/compiler/graph.lisp`, `emit.lisp`, `defsynth.lisp` (docstring)
- Test: `lisp/tests/compiler-tests.lisp`, `reference.lisp`

**Interfaces:**
- Produces, in defsynth bodies (and in `defugen` bodies from Task 11), each a graph-IR op emitted as the Odin shown:
  - `(let ((v expr) ...) body...)` and `let*`: lexical names, shadowing parameters; the value of the last body form. They create no IR nodes of their own.
  - `(min a b)`, `(max a b)` → `min`, `max`; `(abs x)` → `abs`.
  - `(floor x)`, `(sqrt x)`, `(sin x)`, `(cos x)`, `(tan x)`, `(exp x)`, `(log x)` → libm `m_floor`, `m_sqrt`, `m_sin`, `m_cos`, `m_tan`, `m_exp`, `m_log`.
  - `(< a b)`, `(<= a b)`, `(> a b)`, `(>= a b)`, `(= a b)`, `(/= a b)` → 1d0 or 0d0.
  - `(if c a b)` → `a if c != 0 else b`, selected per sample (SuperCollider semantics, user decision 2026-12-05): both branches are evaluated every sample, so stateful ugens in either branch always advance, and `if` vectorises like any other operator.
  - `pi` → the constant pi (double); `(sample-rate)` → the sample rate.
- Produces: the ugen registry's reserved names (`register-ugen`) include every new operator.

- [ ] **Step 1: Write failing tests:**
  - `if-untaken-branch-advances`: `(if gate (saw 100) 0)` with `gate` a parameter set to 0 for the first 4800 samples, then 1: from sample 4800 the output equals a `saw` at 100 Hz that has run from sample 0 (its phase advanced while the branch was not selected), not one starting at phase 0. (Task 11 repeats it with a user `defugen` in the branch.)
  - For each operator, a synthdef applying it to one or two test signals (a sine sweep from -3 to 3 and a seeded noise; for `log` and `sqrt`, values from 0 to 10 including 0) renders bit-equal to the same expression evaluated in Lisp sample by sample (SBCL's `floor`/`sin`/… on doubles call the same libm). `let` shadowing a parameter uses the local; `let*` sees earlier bindings; `let` does not; an unbound name is a compile error naming it; `(if c a b)` with `c` = NaN picks `a` (NaN != 0).
- [ ] **Step 2: Run** `make test-lisp`. Expected: FAIL.
- [ ] **Step 3: Implement.** Bump `*compiler-version*`.
- [ ] **Step 4: Run** `make test`. Expected: PASS.
- [ ] **Step 5: Document `if` in the spec** (user-approved, 2026-12-05): in "The language", next to "Arithmetic broadcasts", add that `(if c a b)` evaluates both branches every sample and selects per sample, as in SuperCollider, so stateful ugens in either branch keep advancing and `if` vectorises.
- [ ] **Step 6: Commit** `feat(compiler): let, comparisons, if, min/max and libm functions in synth bodies` (code and spec together).

---

### Task 7: Rate classes and load-phase hoisting

**Files:**
- Create: `lisp/src/compiler/loop-ir.lisp`
- Modify: `lisp/src/compiler/emit.lisp` (prints from the loop IR only)
- Test: `lisp/tests/compiler-tests.lisp`

**Interfaces:**
- Produces: `(node-rate-classes ir)` → a vector of `:constant`, `:init`, `:block` or `:sample` per node (spec stage 2):
  - `:constant`: a `:const` node.
  - `:init`: depends only on constants and `(sample-rate)`, and is not a `:const` node.
  - `:block`: depends on a parameter and on nothing `:sample`. Constant between parameter events.
  - `:sample`: depends on an audio input or on ugen state.
- Produces: `(lower-to-loop-ir ir)` → a `loop-ir` struct with `:load` (init nodes, computed once into `Shared` in `load`), `:update` (block nodes grouped by the parameters they depend on, recomputed at start and after an event for one of those parameters), `:segment` (sample nodes, in IR order). `emit-synthdef` takes the loop IR.
- Produces: a ugen's per-sample coefficients that are block-rate are kept in the state and computed in UPDATE, as now; ones that are init-rate are computed in `load` and kept in `Shared`.

- [ ] **Step 1: Write failing tests:**
  - `rate-classes`: for `(defsynth r ((f 440)) (out 0 (+ (* 2 pi) (* (sample-rate) 0.5) f (lpf (%input 0) f 0.7) (lpf (%input 0) 1000 0.7))))`, the classes of `(* 2 pi)` and `(* (sample-rate) 0.5)` are `:init`, `f` is `:block`, both `lpf` nodes `:sample`, the constants `:constant`.
  - `constant-cutoff-hoisted`: the emitted source of a synthdef with `(lpf x 1000 0.7)` calls `m_tan` in `load` and nowhere else; with `(lpf x cutoff 0.7)` it calls `m_tan` in `update` only.
  - `rates-keep-outputs`: every existing reference, golden, two-names and harness-vs-engine test passes unchanged (they are the exactness check for this refactor).
- [ ] **Step 2: Run** `make test-lisp`. Expected: FAIL.
- [ ] **Step 3: Implement.** Bump `*compiler-version*`.
- [ ] **Step 4: Run** `make test`. Expected: PASS, with no change to any existing comparison (if one changes, stop and report).
- [ ] **Step 5: Commit** `feat(compiler): rate classes; init-rate values computed once in load`.

---

### Task 8: Three-phase init with an initial state image

**Files:**
- Modify: `lisp/src/compiler/loop-ir.lisp`, `emit.lisp`
- Test: `lisp/tests/compiler-tests.lisp`, `measure-tests.lisp`

**Interfaces:**
- Produces, in emitted code (spec "Initialisation in three phases"):
  - `load`: computes the init values, then builds `Shared.image`: a `State` with the parameter defaults and every block value computed for them (UPDATE for all parameters).
  - `prepare`: copies `Shared.image` into the instance; nothing else.
  - `start`: writes the start arguments into `s.p` and runs UPDATE only for the parameters whose value differs from the default (compared bit for bit).
  - `reset`: copies `Shared.image`.
- Produces (harness, test-only): `ah_state_equals_image(inst) -> i32`, comparing the instance's state bytes with the library's image.

- [ ] **Step 1: Write failing tests:**
  - `prepare-is-a-copy`: emitted `prepare` and `reset` each contain one assignment from `image` and no call.
  - `start-without-args-is-image`: in the harness, after `ah_start` with no arguments, `ah_state_equals_image` is 1; with a changed cutoff it is 0.
  - `start-args-equal-defaults`: starting with arguments equal to the defaults renders bit-equal to starting with none.
  - Existing reference and golden tests unchanged.
- [ ] **Step 2: Run** `make test-lisp`. Expected: FAIL.
- [ ] **Step 3: Implement.** Bump `*compiler-version*`.
- [ ] **Step 4: Run** `make test`. Expected: PASS.
- [ ] **Step 5: Commit** `feat(compiler): load builds an initial state image; prepare copies it`.

---

### Task 9: Multichannel expansion

**Files:**
- Modify: `lisp/src/compiler/graph.lisp`, `loop-ir.lisp`, `emit.lisp`, `defsynth.lisp`
- Test: `lisp/tests/compiler-tests.lisp`, `reference.lisp`

**Interfaces:**
- Produces: every IR node has a width (spec stage 1: "width stays part of each value's type … rather than becoming unrelated copies", with a `:layout` slot reserved and always NIL). An expanded call is one IR node of width N whose operands are width N or width 1 (broadcast), not N copies; that is what Task 12 packs into SIMD lanes. Operands of other widths are first repacked to width N by a `:pack` node (wrapping). A nested value is a Lisp tree of node references; expansion recurses into it, and only flat values become IR nodes. `(list a b ...)` builds a width-N value from its elements' channels in order. A call whose arguments include a width-N value expands into N calls (SuperCollider's rules): lists of different lengths wrap the shorter; a width-1 argument is used by every call; nested lists expand recursively. Arithmetic and every Task 6 operator expand the same way.
- Produces: `(out bus sig)` writes width(sig) consecutive channels from BUS; `(out bus (list …))` is the same rule.
- Produces: `(mix sig)` → width 1, the channels summed left to right; `(splay sig &key (spread 1) (level 1) (center 0) (level-comp t))` → width 2, following SuperCollider's `Splay.ar`: for N channels, position i is `(i * 2/(N-1) - 1) * spread + center` (`center` when N = 1); each channel is panned equal-power, left `cos((pos+1)·π/4)`, right `sin((pos+1)·π/4)`; the sum is scaled by `level`, times `sqrt(1/N)` when `level-comp`.
- Produces: `(chan sig i)` with a literal I → channel I of SIG (error if out of range).
- Produces: a ugen input declared with `:expand nil` (Task 11's `defugen`; until then the internal registry) receives the whole value without expansion.
- Produces: `(synthdef-num-outputs name)` counts channels from widths.

- [ ] **Step 1: Write failing tests** (each output compared bit for bit with the same arithmetic in Lisp):
  - `expand-list`: `(out 0 (* (list 1 2) (sin-osc 440)))` has 2 outputs equal to 1×sine and 2×sine.
  - `expand-wraps`: `(+ (list a b c) (list x y))` gives `(a+x b+y c+x)`.
  - `expand-nested`: `(* (list 1 (list 2 3)) 10)` is the nested value `(10 (20 30))` (SuperCollider's rule); `(out 0 (chan v 0))` and `(out 1 (chan v 1))` of it write 10, 20 and 30 on channels 0, 1 and 2.
  - `expand-ugen`: `(lpf noise (list 500 1000 2000) 0.7)` gives three filters with independent state, each bit-equal to a single `lpf` at that cutoff.
  - `mix-and-splay`: `mix` of width 3 equals the left-to-right sum; `splay` of width 1, 2 and 5 matches the formula above, computed in Lisp.
  - `chan-out-of-range`, and `out` of a nested value, are compile errors naming the form (the second suggests `chan`).
- [ ] **Step 2: Run** `make test-lisp`. Expected: FAIL.
- [ ] **Step 3: Implement.** Bump `*compiler-version*`.
- [ ] **Step 4: Run** `make test`. Expected: PASS.
- [ ] **Step 5: Commit** `feat(compiler): multichannel expansion, mix, splay and chan`.

---

### Task 10: Regions, `z1` and `fb`, fusion, and vectorising across time

**Files:**
- Modify: `lisp/src/compiler/graph.lisp` (`z1`, `fb`), `loop-ir.lisp` (regions), `emit.lisp`
- Test: `lisp/tests/compiler-tests.lisp`, `reference.lisp`

**Interfaces:**
- Produces: `(z1 x)`: the previous sample's value of X, 0 before the node's first sample. `(fb (y) expr)`: the value of EXPR, in which Y is EXPR's value one sample earlier (0 at the first sample). Both are state, per channel; both make their region per-sample (spec, Feedback table). An `fb` variable used outside its form is a compile error.
- Produces: `(synthdef-regions name)` → a list of regions, each `(:kind k :nodes (id ...) :width w)`. Regions are the connected components of `:sample` nodes. A region is `:per-sample` if it holds a stateful node (a ugen with state, `z1` or `fb`), else `:vector` (stateless arithmetic and libm calls only). Each region is one fused loop (spec "Why fusion matters"): its state is loaded before the loop and stored after it, and values crossing between regions go through block-sized local arrays.
- Produces: a `:vector` region is emitted over `[from, to)` as a scalar prologue up to the next multiple of 4 from the block start, a `#simd[4]f64` loop, and a scalar epilogue (spec "Starting and ending mid-block"). libm calls in a vector are applied lane by lane through `base:intrinsics` (`simd_extract`, `simd_replace`), so each lane calls the same libm function as the scalar code.

- [ ] **Step 1: Write failing tests:**
  - `z1-delays`: `(z1 x)` of a ramp is the ramp delayed by one sample with 0 first, across block boundaries, and starting mid-block (`start` 13) the first output frame is 0.
  - `fb-onepole`: `(fb (y) (+ (* 0.1 x) (* 0.9 y)))` matches the recursion in Lisp bit for bit, including across parameter events.
  - `regions`: a synthdef with two independent chains (one with `lpf`, one pure arithmetic on an input) has one `:per-sample` and one `:vector` region; a chain joined by `+` is one region.
  - `vector-region-exact`: a `:vector` synthdef (`(* (+ (%input 0) 0.5) (sin (%input 1)))`) rendered with `start` from 0 to 7 and parameter events at offsets 1, 2, 3 and 5 is bit-equal to the same synthdef built with vectorising off (`*vectorize-across-time*` NIL, part of the hash) and to the Lisp evaluation.
  - Existing reference and golden tests unchanged.
- [ ] **Step 2: Run** `make test-lisp`. Expected: FAIL.
- [ ] **Step 3: Implement.** Bump `*compiler-version*`.
- [ ] **Step 4: Run** `make test` (PASS) and `make bench-build`. **If importing `base:intrinsics` adds more than 10% to the empty or test-tone build time, stop and report.**
- [ ] **Step 5: Commit** `feat(compiler): regions, z1 and fb; stateless regions vectorised across time`.

---

### Task 11: Public `defugen`, and the built-in ugens rewritten in it

**Files:**
- Create: `lisp/src/compiler/defugen.lisp`
- Modify: `lisp/src/compiler/ugens.lisp` (the registry holds IR templates; `define-ugen` removed), `ugen-library.lisp` (built-ins in `defugen`), `wrap.lisp`, `lisp/measure/contracts.lisp` (wrapper parameters from ranges, not roles), `lisp/src/package.lisp` (export `defugen`), `README.md`
- Test: `lisp/tests/compiler-tests.lisp`, `measure-tests.lisp`, `contract-tests.lisp`

**Interfaces:**
- Produces:
  ```lisp
  (defugen name (input-spec ...)
    [:description string] [:version n] [:latency n] [:characteristic (kind input)]
    [:max-output x] [:min-block-size n] [:reference fn]
    form ...)
  ```
  An input spec is `name` or `(name &key range default units (expand t))`. The body is the Task 6 language plus `z1` and `fb`, and:
  - `(state (var init) ...)` as the first body form: per-instance, per-channel variables. INIT is a constant or init-rate expression; its value goes into the initial state image built in `load` (Task 8), not into `start`;
  - `(setf var expr)` at body top level: later forms in the same sample see the new value, and so does the next sample;
  - the value of the last form is the ugen's output.
- Produces: a call `(name arg ...)` takes inputs positionally, then keyword arguments for the rest (`(lpf x :q 2)`); missing inputs use their defaults; an input without a default is required. Arity and keyword errors name the ugen and the form.
- Produces: the body is parsed once into an IR template at definition (spec "a compile cache") and inlined at each call with fresh state. A ugen may call other ugens. Coefficient caching needs no roles: rate classes decide (Task 7). The fingerprint in the hash is the template plus `:version`.
- Produces: `saw`, `sin-osc`, `pulse`, `lpf`, `hpf`, `bpf` and `onepole` rewritten with `defugen`, with the same equations in the same operation order as their references in plan 2, so outputs stay bit-equal. Their `:reference` closures are unchanged. `ugen-metadata` replaces `:coefficients` and `:sample` with `:template` and keeps its other keys; `:role` is gone from inputs, and the test wrapper makes a parameter of every input with a `:range` (others read audio inputs).
- Produces: contract checks that need a reference (block-size comparison) compare the harness at block 64 with the harness at `:min-block-size` when a ugen has no `:reference`.

- [ ] **Step 1: Write failing tests:**
  - `defugen-basic`: a user `defugen` (a DC blocker: `(fb (y) (+ (- x (z1 x)) (* 0.995 y)))`) matches its Lisp recursion bit for bit.
  - `defugen-two-calls-own-state`: one synth calling it twice on different inputs gives two independent outputs, each equal to a single call.
  - `defugen-nested`: a `defugen` calling another matches the composed recursion.
  - `defugen-keywords-defaults`: `(lpf x :q 2)` equals `(lpf x 1000 2)`; a missing required input and an unknown keyword are compile errors naming the ugen.
  - `defugen-expands`: a `defugen` called with a width-2 input gives two channels with their own state.
  - `state-init-in-image`: a `defugen` with `(state (x 0.25))` has 0.25 in the image (`ah_state_equals_image` is 1 right after `ah_start`), and the emitted `start` does not assign it.
  - `if-untaken-branch-advances-defugen`: the same with a user `defugen` oscillator in the branch: `(if gate (saw 100) 0)` with `gate` a parameter set to 0 for the first 4800 samples, then 1: from sample 4800 the output equals a `saw` at 100 Hz that has run from sample 0 (its phase advanced while the branch was not selected), not one starting at phase 0.
  - `builtins-still-exact`: every built-in's `matches-reference`, the golden test and every contract test pass unchanged.
- [ ] **Step 2: Run** `make test`. Expected: FAIL.
- [ ] **Step 3: Implement.** Bump `*compiler-version*`. **If any built-in cannot be made bit-equal to its reference, stop and report** the ugen, the sample and both values.
- [ ] **Step 4: Run** `make test`. Expected: PASS.
- [ ] **Step 5: Commit** `feat(compiler): public defugen; built-in ugens written in it`.

---

### Task 12: SIMD across channels, and the SIMD-vs-scalar contract

**Files:**
- Modify: `lisp/src/compiler/loop-ir.lisp`, `emit.lisp`, `build.lisp` (`:simd` option), `wrap.lisp` (wide wrappers), `lisp/measure/contracts.lisp` (check 5), `harness.lisp`
- Test: `lisp/tests/compiler-tests.lisp`, `contract-tests.lisp`, `measure-tests.lisp`

**Interfaces:**
- Produces: a `:per-sample` region of width N ≥ 2 is emitted with its values and state as `#simd[W]f64`: W = 2 for N = 2, W = 4 for N = 3 or 4, and groups of 4 (then 2, then 1) for N > 4 (spec "SIMD across channels"). Planar inputs and outputs are transposed at region entry and exit. Pad lanes compute on zeros and are never stored to an output or reduced by `mix`. libm calls are applied lane by lane as in Task 10.
- Produces: `build-synthdef … :simd` (default T; NIL emits every channel as scalar code). The option is part of the hash. `run-synthdef` and `ugen-spec` accept `:simd` and build accordingly (spec: "CPU features (SIMD or scalar) are chosen per run").
- Produces: contract check 5, "SIMD vs scalar": for each ugen, a width-2 and a width-4 wrapper (each lane with its own drawn parameters and its own noise input) built with `:simd t` and `:simd nil`; outputs must be bit-equal, lane by lane, and each lane equal to a width-1 run with that lane's parameters. A failure names the ugen, width, lane, parameters, seed and first differing sample.

- [ ] **Step 1: Write failing tests:**
  - `simd-width-3-no-pad-leak`: a width-3 `lpf` chain writes exactly 3 output channels; `mix` of it equals the scalar sum; the emitted source uses `#simd[4]f64`.
  - `simd-mid-block`: a width-2 synth with `start` 5 and an event at offset 3 is bit-equal to its `:simd nil` build.
  - Contract check 5 runs (no longer skipped) for every built-in ugen and passes.
- [ ] **Step 2: Run** `make test`. Expected: FAIL.
- [ ] **Step 3: Implement.** Bump `*compiler-version*`.
- [ ] **Step 4: Run** `make test`. Expected: PASS. **If SIMD and scalar outputs differ in any bit, stop and report** (for example a fused multiply-add in one path); do not add a tolerance.
- [ ] **Step 5: Commit** `feat(compiler): SIMD across channels; SIMD-vs-scalar contract`.

---

### Task 13: Recompiling dependents when a ugen changes

**Files:**
- Create: `lisp/src/compiler/propagate.lisp`
- Modify: `lisp/src/compiler/defsynth.lisp` (keep the source and the ugens used, transitively), `defugen.lisp`, `lisp/src/profile.lisp` (`:propagate`), `lisp/src/nodes.lisp`
- Test: `lisp/tests/compiler-tests.lisp`, `server-tests.lisp`

**Interfaces:**
- Produces: `(synthdef-dependencies name)` → the ugens it uses, transitively through ugens that call ugens.
- Produces: redefining a ugen with `defugen` (profile `:propagate :auto`) recompiles every dependent synthdef (spec "Updating ugens and synthdefs while running"): it rebuilds their graphs from their stored source, builds them all with `build-synthdefs`, and only if every one succeeds replaces them all in the registry at once and, on each running server where any of them is loaded, sends one protocol v3 LOAD with an entry for each. If any fails, nothing changes and `ugen-propagation-error` lists every failing synthdef with its error and the call site (the form in its body that calls the ugen).
- Produces: with `:propagate :explicit` (the `:installation` profile), redefinition only records the new ugen; `(propagate-ugen name)` does the above.
- Running nodes keep their library (hash identity); new nodes use the new version.

- [ ] **Step 1: Write failing tests:**
  - `propagate-rebuilds-dependents`: `outer` calls `inner`; synthdefs `a` (uses `outer`) and `b` (uses `inner`). Redefining `inner` changes both hashes and runs exactly 2 builds; `c`, which uses neither, keeps its hash.
  - `propagate-all-or-nothing`: redefining `inner` with an extra required input breaks `a`'s and `b`'s call sites; `ugen-propagation-error` lists both with their forms; both keep their old hashes and the registry still has the old `inner`.
  - `propagate-explicit`: under `:propagate :explicit` the hashes stay until `(propagate-ugen 'inner)`.
  - Server test `propagate-while-playing`: a node of `b` playing before the redefinition keeps playing with the old library (its `def_label` shows the old short hash); a node started after it uses the new one.
- [ ] **Step 2: Run** `make test`. Expected: FAIL.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** `make test`. Expected: PASS.
- [ ] **Step 5: Commit** `feat(compiler): redefining a ugen rebuilds its dependents, all or nothing`.

---

### Task 14: Special values through parameters in contract tests

**Files:**
- Modify: `lisp/measure/contracts.lisp` (check 2)
- Test: `lisp/tests/contract-tests.lisp`

**Interfaces:**
- Produces: check 2 ("no NaN or unbounded output") also sets each parameter of the wrapper to NaN, +inf, -inf, 1d300 and -1d300, once as a start argument and once as an event at frame 1000, with the other parameters at their defaults. As for special audio inputs (user ruling, plan 2), non-finite output is reported, not failed: one note per (ugen, parameter, value, start or event) naming the first non-finite sample. The check fails only if a run errors, crashes the harness or does not finish.

- [ ] **Step 1: Write the failing test** `special-values-through-parameters`: for `saw` (whose `freq` is a parameter of its wrapper), the contract run records a note for `freq` = NaN at start, and completes for every value.
- [ ] **Step 2: Run** `make test-lisp`. Expected: FAIL.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** `make test`. Expected: PASS. List every note it produces in the commit message (this is the oscillator NaN-frequency coverage plan 2 listed as a known concern).
- [ ] **Step 5: Commit** `test(measure): contract tests feed special values through parameters`.

---

### Task 15: Cost measurements

**Files:**
- Modify: `harness/harness.odin` (`ah_run_timed`, `ah_run_grouped`), `lisp/measure/harness.lisp`, `measurements.lisp`, `package.lisp`
- Test: `harness/harness_test.odin`, `lisp/tests/measure-tests.lisp`

**Interfaces:**
- Produces: `ah_run_timed(inst, …same as ah_run…, block_ns: [^]u64)` writes each block's wall time from the monotonic clock.
- Produces: `ah_run_grouped(inst, frames, block_size, group_blocks, inputs, outputs, group_ns: [^]u64) -> i32` runs a running instance for FRAMES (a whole number of groups of GROUP_BLOCKS blocks), reads the clock once before and once after each group's `process` calls, writes one time per group, and gives `ah_run`'s output bit for bit.
- Produces: `(measure-cost spec &key (frames 480000) block-size sample-rate (simd t) (ftz t))` → plist `:ns-per-sample`, `:ns-per-block`, `:max-ns-per-block`, `:blocks`, `:groups`, `:group-blocks`. SPEC is a ugen spec or a synthdef name. The first 16 blocks are a warm-up and are not counted. Blocks stay 64 frames, but the clock ticks every 41.67 ns on Apple silicon, so the counted blocks are timed in groups of consecutive blocks, each group sized to take at least about 10 µs on the measuring machine (a per-block run sizes the groups and gives `:max-ns-per-block`; a grouped run, `ah_run_grouped`, reads the clock once before and once after each group's `process` calls): `:ns-per-sample` is the median over groups of group time / group frames, `:ns-per-block` is that times the block size, `:max-ns-per-block` is the slowest single block, `:blocks` is the number of blocks counted (frames/64 − 16), and `:groups` is the number of whole groups. At least 32 groups are required; fewer signals `measurement-error` naming the frames needed.
- Produces: `(simd-gain spec &key width)` → plist `:scalar` and `:simd` (each a `measure-cost` plist for a width-WIDTH wrapper) and `:ratio` (scalar ns per sample / SIMD ns per sample).
- Produces: `(denormal-cost spec &key (ftz t))` → plist `:normal`, `:decaying` (cost on `(denormal-tail …)` input) and `:ratio`. Spec "cost spikes from denormals on decaying input".

- [ ] **Step 1: Write failing tests:**
  - Odin `test_run_timed`: every block time is nonzero and the sum is at most the wall time around the call.
  - Odin `test_run_grouped`: refused before start and before running, for a partial group and for a null `group_ns`; every group time is nonzero, their sum is at most the wall time, and the output equals `ah_run`'s (`fixture_ramp`).
  - `measure-cost-plausible`: for `lpf`, `:ns-per-sample` is positive and finite, `:blocks` = frames/64 − 16, `:groups` = floor(`:blocks` / `:group-blocks`) and at least 32, and too few frames for 32 groups signals `measurement-error`.
  - `simd-gain-reports`: `(simd-gain '(lpf) :width 4)` returns both costs and a positive ratio (no threshold: the gain is reported, not asserted).
  - `denormal-cost-with-ftz`: with `:ftz t`, the `onepole` ratio is below 1.5 (timing-dependent: reported but not asserted when the `CI` environment variable is set). (With `:ftz nil` the ratio is reported only: Apple silicon handles subnormals at full speed, so no spike is asserted.)
- [ ] **Step 2: Run** `make test`. Expected: FAIL.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** `make test`. Expected: PASS. Record `simd-gain` for `lpf` at widths 2 and 4, and `denormal-cost` for `onepole` with FTZ on and off, on macOS and in the Linux VM, in the commit message.
- [ ] **Step 5: Commit** `feat(measure): cost per sample, SIMD gain and denormal cost`.

---

### Task 16: Graphviz export

**Files:**
- Create: `lisp/src/compiler/graphviz.lisp`
- Modify: `lisp/src/package.lisp` (export)
- Test: `lisp/tests/compiler-tests.lisp`

**Interfaces:**
- Produces: `(synthdef-graphviz name &optional (stream *standard-output*))` writes a DOT `digraph` of the graph IR: one node per IR node labelled with its op, width and rate class, edges from operands, and one `cluster` per region labelled with its kind.

- [ ] **Step 1: Write failing tests:** the output for test-tone starts with `digraph`, has one node line per IR node and one cluster per region; if `dot` is found by absolute path (`/opt/homebrew/bin/dot`, `/usr/bin/dot`), `dot -Tsvg` accepts it (otherwise the test records a skip naming the missing program).
- [ ] **Step 2: Run** `make test-lisp`. Expected: FAIL.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** `make test`. Expected: PASS.
- [ ] **Step 5: Commit** `feat(compiler): Graphviz export of the graph IR`.

---

### Task 17: Linux check

**Files:** none new (fixes only, if needed)

- [ ] **Step 1: Run** `tools/linux-check.sh` in the `acousma-linux` VM (arm64). Expected: LINUX CHECK PASSED, with the engine's startup line.
- [ ] **Step 2: Confirm** the latest CI run on the branch (amd64) is green.
- [ ] **Step 3: Run** `make bench-build` in the VM and record the numbers (for the PR).
- [ ] **Step 4: Commit** any fixes, one per problem, each with a test where one is possible.

---

## Self-review notes

- **Spec coverage (roadmap row 3a):** parallel builds and profiles (1); batching benchmark (2); batched builds with a per-synthdef fallback (5b); FTZ/DAZ (3); CI (4); unary `-` and `/`, explicit LOAD, monotonic `now` (5); expression language for ugens (6); rate classes and load hoisting (7); three-phase init and state image (8); expansion, `mix`, `splay`, `:expand nil` (9); per-sample regions, `z1`, `fb`, fusion, vectorising across time (10); public `defugen` (11); SIMD across channels and its contract (12); transitive recompile and all-or-nothing switch (13); special values through parameters (14); cost measurements (15); Graphviz (16); Linux check (17).
- **Stops built in:** Task 2 (spec wording after the numbers); Task 3 (a reference changed by FTZ); Task 4 (an amd64 layout mismatch); Tasks 7, 11 and 12 (any lost bit of exactness).
- **Order:** Task 6's language comes before `defugen` (11); rate classes (7) before the state image (8) and regions (10); expansion (9) before SIMD across channels (12); `defugen` (11) before SIMD (12) so every ugen is IR that the SIMD lowering can read; protocol v3 (5) before batched builds (5b) and propagation (13), which use its multi-entry LOAD.
