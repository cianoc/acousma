# Nami Patterns P1b: Minimal Player Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Hear patterns. This plan adds:
- named players that a scheduler thread renders live through the existing engine client;
- an offline render to WAV;
- documentation for everything exported so far, with examples that run as tests;
- measurements of GC pauses and of memory over a long run.

**Architecture:**
- **`nami-play` is a new system.** It sits in `lisp/patterns/nami-play.asd`, with sources in `lisp/patterns/play/`, and reads the engine client (`acousma`) through one local alias.
- **A pure core:**
  - a transport that maps beats to seconds;
  - a player table that handles quantised replacement;
  - a window renderer that turns events into notes.
- **Backends.** The core sends notes to a backend:
  - the engine (live, through `play` and `free` with times in seconds);
  - a recording backend, for tests;
  - the engine's offline `render-offline`.
- **Live scheduling.** A thread renders each lookahead window, and the core never needs the thread to be tested.
- **Documentation tooling** is in `lisp/patterns/tools/`. It does two jobs:
  - it runs docstring and guide examples as Parachute tests;
  - it generates `docs/reference/<system>.md`, which CI checks for staleness.

**Tech Stack:**
- SBCL 2.6.11, pinned in `lisp/patterns/sbcl-version`.
- Parachute.
- `sb-thread`.
- The engine client `acousma`, with its Quicklisp dependencies `cffi` and `bordeaux-threads`.
- Odin `dev-2026-12` (`tools/odin-version`) to build the engine for the integration tests.

**Spec:** `docs/superpowers/specs/2026-12-05-patterns-design.md`. The relevant sections are "From events to synths", "Live use", "Errors", "Renderers" (item 1, the interim renderer), "Garbage" and "Packaging". The engine client's API is `lisp/src/` (read-only), and `docs/spec.md` is authoritative for engine timing. Where this plan and the design disagree, the design wins, except where this plan has a Spec note.

## Global Constraints

- **Engine files are off limits; never edit them.** The off-limits files are:
  - `engine/`, `harness/`, `client/`, `lisp/src/`, `lisp/measure/`, `lisp/tests/`;
  - `lisp/acousma.asd`, `Makefile`, `tools/`;
  - `docs/spec.md` and `docs/roadmap.md`.

  Only reading them, and running `make engine client`, are allowed. If the client lacks something this plan needs, stop and report it. Don't work around it inside engine files.
- **The client goes through one alias.** `nami-play` reaches the client only through the package-local nickname `engine` in its `defpackage`, plus the `"acousma"` entry in `nami-play.asd`'s `:depends-on`. Both lines carry the comment `; engine client name`. No other file names `acousma`, except `lisp/patterns/test.sh` and the tutorial's boot line.
- **Pinned SBCL.** Use exactly the SBCL in `lisp/patterns/sbcl-version` (2.6.11), with Parachute for tests. `test.sh` refuses any other SBCL.
- **Time is exact in beats.** Seconds appear only where beats become engine times, in the transport. A float tempo signals `time-not-rational` through `check-time`, or a `pattern-error` naming the value.
- **Never weaken or skip a test.** `nami-patterns`' garbage target (≤ 1300 / ≤ 950 bytes per event) must still pass.
- **Licence:** `:license "GPL-3.0-or-later"` in every `defsystem`.
- **Documentation** (standing rule):
  - Every exported symbol has a docstring giving what it does, its arguments, its return value, and at least one example under an `Examples:` heading (format in Task 1).
  - The examples run as tests.
  - `docs/reference/<system>.md` is generated, never hand-edited.
- **Measured numbers.** Never add an assertion on a measured number (GC pause, memory, lateness) without the user's approval. Task 12 proposes them.
- **Commits** end with a `Co-Authored-By` trailer naming the model that wrote them.
- **No posting outside this repository.**

## Spec notes (temporary shortcuts; all approved by the user, 2026-12-06)

1. **Fixed tempo transport until P3.**
   - Beat 0 is the engine time at which the scheduler starts, plus one lookahead.
   - The tempo is a single bpm (default 120), settable while playing. A change takes effect from the first window not yet sent.
   - The cycle is a fixed 4 beats.
   - There is no timeline, lane, meter or swing.
2. **Numeric field values only.**
   - Symbolic pitches, degrees and other non-numeric values are an event error.
   - Pitch resolution comes with P2/P3 timelines and scales.
   - The renderer calls `expand-tuples` first, so a tuple of numbers plays as several notes.
3. **`:instrument` holds the synthdef's own symbol**, as given to `defsynth` (for example `'sine`). An event without `:instrument` is an event error. There is no default instrument, because the design's anti-goals forbid hidden defaults.
4. **Notes end with a timed `free`** at the end of their whole, scaled by `:legato`. Releases come after the engine's lifecycle work.
5. **Synthdefs are built before playback.**
   - `play-pattern` builds (`build-synthdef`) every instrument found in its trial window, in the caller's thread, so the scheduler rarely compiles.
   - An instrument that first appears later is built in the scheduler thread on first use, and its first events may be late. Late events are counted.
6. **Offline renders offer two restarts:** `skip-event` and `abort`. `use-value` comes in P3.
7. **Three blocks aren't run.** They are tagged `lisp no-run`, and the guide runner skips them: in the tutorial (`docs/guides/getting-started.md`), the block that loads the systems and the `(engine:boot)` block, which needs an audio device (the runner boots the `:null` driver instead); in `lisp/patterns/README.md`, the block that loads the systems (the test session has loaded them already). Every other `lisp` block in the tutorial and the README runs.
8. **`nami-scales` has no documentation yet.** It doesn't exist yet; P2 creates it and documents it under this plan's rules.
9. **The engine backend's lead is the output latency L.** A note must reach the engine D + one callback period before its onset, but the engine reports neither figure yet, only L (25.35 ms against 28.04 ms on a MacBook Pro at 256 × 3). Notes sent in the gap are still counted through the engine's :LATE replies. The engine session is asked to report D and the callback period.

## Review Focus

1. **Window seams.**
   - A note whose onset lies exactly on a window boundary is sent once.
   - A note that crosses a boundary is never re-triggered, because only onset fragments trigger.
   - Tested in Task 6 with windows that are not aligned to the event grid.
2. **Replacement at the swap.**
   - No onset is played by both the old and the new version.
   - The old version's notes already sent end with their own frees.
   - The swap lands on a cycle boundary even when the window doesn't. Tested in Task 6.
3. **Tempo changes while playing.**
   - Notes already sent keep their times.
   - The next window starts exactly where the last ended, in beats, with no gap and no duplicate.
   - Tested in Task 6.
4. **The scheduler thread never dies from user code.**
   - A pattern query error, an unknown parameter, a non-numeric field or an error inside a backend is logged (rate-limited), and the thread carries on.
   - Only `engine-gone` stops it, with a log line.
   - Tested in Task 7 with a backend that raises errors.
5. **Falling behind.**
   - After a stall longer than the lookahead, notes whose onset has passed are counted late.
   - Notes more than one lookahead in the past are dropped, and counted as dropped, rather than flooding the engine.
   - Tested in Task 7 with a manual clock.

---

### Task 1: Documentation tooling

**Files:**
- Create:
  - `lisp/patterns/tools/doc-tools.lisp`
  - `lisp/patterns/tools/reference.lisp`
  - `lisp/patterns/tools/tests/doc-tools-tests.lisp`
- Modify: `lisp/patterns/nami-patterns.asd` (add the systems `nami-patterns/doc-tools` and `nami-patterns/doc-tests`), `lisp/patterns/test.sh`, `.github/workflows/patterns.yml`

**Interfaces:**
- **Docstring example format.**
  - Examples follow a line that is exactly `Examples:`, or `Examples (engine):`, after trimming.
  - Each example is a form, optionally followed by a line starting with `=>`. The rest of that line is the expected printed result: `prin1` with `*print-pretty*` nil.
  - A form without `=>` runs only for its effect, for example as setup.
  - Forms are read in the system's user package, for example `nami-patterns-user`, which uses `cl` and the system. That package is defined by the tooling.
- **`(doc-examples symbol package-name) → list of (form-string expected-or-nil engine-p)`**: the examples parsed from all of SYMBOL's docstrings (function, variable, type).
- **`(run-doc-examples system-name &key engine) → list of failures`**. It evaluates every example of every external symbol in order. A failure is `(symbol form expected actual-or-condition)`. With `:engine nil`, the `Examples (engine):` blocks are left for the engine suite. They aren't run in this call, but they are run there.
- **`(undocumented-exports package-name) → list`**: every external symbol that is fbound, a class, a condition type, a special variable or a symbol macro, and that lacks a docstring or lacks an `Examples:` section.
- **`(run-guide-examples path &key engine) → failures`**. It reads a Markdown file and treats each fenced block tagged `lisp` as examples, in the same format and in order, in the package that the block's first `(in-package …)` names. Blocks tagged `lisp no-run` are skipped and must be listed in Spec note 7.
- **`(write-reference system-name path)`** writes the reference page:
  - **Header:** the system name and its description.
  - **Sections:** one per kind (functions, macros, generic functions, variables and symbol macros, conditions, classes and types), each sorted alphabetically.
  - **Entries:** each gives the symbol, its lambda list and its docstring verbatim, with examples as a code block.
  - **Footer:** the line `Generated by lisp/patterns/tools/reference.lisp; do not edit.`

  Output is deterministic: the same exports give byte-identical files.
- **`test.sh docs`** regenerates `docs/reference/nami-patterns.md`, plus `nami-play.md` once that system exists.
- **CI step** "Reference is current": runs `lisp/patterns/test.sh docs && git diff --exit-code docs/reference`.

- [ ] **Step 1:** Write tests in `doc-tools-tests.lisp`, using a fixture package defined in the test file:
  - `parse-examples`: a docstring with two examples, one with `=>` and one without, parses into two entries. `Examples (engine):` sets engine-p.
  - `run-examples-pass-fail`: a correct `=>` passes; a wrong one gives a failure carrying the actual printed value; a signalled error gives a failure carrying the condition.
  - `undocumented`: an export with no docstring, or with a docstring but no `Examples:`, is listed.
  - `reference-deterministic`: writing the fixture's reference twice gives identical bytes, the expected section headings, and the footer line.
  - `guide-runner`: a temporary Markdown file with one `lisp` block, one `lisp no-run` block and one prose code block runs only the first block.
- [ ] **Step 2:** Run `lisp/patterns/test.sh`. Expected: the new tests fail.
- [ ] **Step 3:** Implement. Read examples with `*read-eval*` nil. Compare printed results as strings.
- [ ] **Step 4:** Run `lisp/patterns/test.sh`. Expected: pass.
- [ ] **Step 5:** Commit: `patterns: documentation tooling (examples as tests, generated reference)`.

### Task 2: Document nami-patterns, part 1

The exports in `package.lisp` under: conditions; time and context; values; events; patterns; sequencing and passages.

**Files:** Modify the matching `lisp/patterns/src/*.lisp` files. Create the test file `lisp/patterns/tests/doc-tests.lisp`.

- [ ] **Step 1:** Use the cl-api-docs skill. Write each docstring:
  - what the symbol does, its arguments, its return value;
  - an `Examples:` section with at least one example whose expected result was taken from running it.
  - Use printed events, for example `(query (seq :a :b) 0 4)` with the context default.
  - Keep existing docstring facts; reword for completeness only.
- [ ] **Step 2:** Add the test `doc-examples-part-1` in `doc-tests.lisp`. It runs `run-doc-examples` restricted to this group's symbols and asserts no failures.
- [ ] **Step 3:** Run `lisp/patterns/test.sh`. Expected: pass.
- [ ] **Step 4:** Commit: `patterns: document core exports`.

### Task 3: Document nami-patterns, part 2, and generate its reference

The groups: combining values; signals and randomness; transformations; rhythm inputs; stateful generators.

**Files:** Modify the matching src files and `doc-tests.lisp`. Create `docs/reference/nami-patterns.md`, generated.

- [ ] **Step 1:** Write the docstrings as in Task 2. Randomness examples show exact values for the default seed.
- [ ] **Step 2:** Replace the two group tests with:
  - `doc-examples`: `run-doc-examples "nami-patterns"` has no failures;
  - `all-exports-documented`: `(undocumented-exports "NAMI-PATTERNS")` is empty.
- [ ] **Step 3:** Run `lisp/patterns/test.sh docs`, then `lisp/patterns/test.sh`. Expected: pass, and `git diff --exit-code docs/reference` is clean after a second `test.sh docs`.
- [ ] **Step 4:** Commit: `patterns: document all exports, generated reference`.

### Task 4: nami-play skeleton, rate-limited log, backends, engine build in CI

**Files:**
- Create:
  - `lisp/patterns/nami-play.asd`, with systems `nami-play`, `nami-play/tests`, `nami-play/engine-tests` and `nami-play/measure`;
  - `lisp/patterns/play/package.lisp`, `log.lisp`, `backend.lisp`;
  - `lisp/patterns/play/tests/package.lisp`, `log-tests.lisp`, `backend-tests.lisp`.
- Modify:
  - `lisp/patterns/test.sh`: it loads `lisp/acousma.asd` and `nami-play.asd`. Plain `test.sh` also runs `nami-play/tests`. `test.sh engine` runs `nami-play/engine-tests`; it needs `build/acousma-engine` and the client library, and fails with a message naming `make engine client` if they're missing.
  - `lisp/patterns/ci-setup.sh`: it installs Odin `dev-2026-12` for linux-amd64 from the odin-lang GitHub release, and Quicklisp's `cffi` and `bordeaux-threads`.
  - `.github/workflows/patterns.yml`: cache Odin, run `make engine client`, and run `test.sh engine`. Add `lisp/**` and `tools/odin-version` to `paths`.

**Interfaces:**
- **Package `nami-play`** uses `cl` and `nami-patterns`, with `(:local-nicknames (#:engine #:acousma)) ; engine client name`.
- **`(make-rate-limited-log &key (stream *error-output*) (interval 10) clock)`, where CLOCK is a function of no arguments returning seconds (default: wall time)**, with `(log-error log key condition &key player)`:
  - The first occurrence of a KEY prints one line: the player, the condition's type and report.
  - Later occurrences within INTERVAL seconds are counted.
  - The next occurrence after INTERVAL prints `… (repeated N times)`, then resets.
  - KEY is `(player condition-type report-string)`.
  - `(log-counts log)` returns an alist of KEY → total.
  - `*log*` is the player log.
- **Backend protocol**, generic functions:
  - `(backend-now b) → seconds`;
  - `(backend-build b instrument)`;
  - `(backend-note b instrument args onset-seconds end-seconds)`.

  There are two backends:
  - `recording-backend`, which has a settable `now` and keeps a list `(instrument args onset end)` for each note;
  - `engine-backend`, a wrapper for a client server object. It sends `(engine:play instrument :at onset :args args)`, then `(engine:free node :at end)`. `backend-build` calls `engine:build-synthdef`.

- [ ] **Step 1:** Write the tests:
  - `log-rate-limit`: with a manual clock, 5 errors with the same key within the interval print one line. After the interval, the next error prints a line containing "repeated 4 times".
  - `recording-backend`: notes are kept in order.
  - `no-export-clashes`: no symbol name is exported by both `nami-play` and the engine client package (found through the `engine` alias). This guards the names `play-pattern`, `stop-pattern`, `stop-all-patterns`, `pattern-tempo` and `render-pattern`, chosen to follow the design's `play-pattern` and to avoid the client's `play` and its specified transport names `stop`, `play` and `tempo` (docs/spec.md).
- [ ] **Step 2:** Run `lisp/patterns/test.sh`. Expected: fail.
- [ ] **Step 3:** Implement the code. Then write the CI changes, and check them by running `make engine client` in the worktree.
- [ ] **Step 4:** Run `lisp/patterns/test.sh`. Expected: pass.
- [ ] **Step 5:** Commit: `play: nami-play skeleton, rate-limited log, backends; CI builds the engine`.

### Task 5: Events to notes

**Files:** Create `lisp/patterns/play/notes.lisp` and `tests/notes-tests.lisp`.

**Interfaces:**
- `(event-notes event transport) → list of (instrument args onset-seconds end-seconds)`, for an onset event.
  - The value goes through `expand-tuples`.
  - Reserved fields aren't sent: `:instrument :part :voice :rest :legato :nudge`.
  - `:rest` true gives no notes.
  - The onset is `whole-start + nudge`.
  - The end is `onset + (whole-end − whole-start) × legato`, where legato defaults to 1.
  - Beats become seconds through `transport`.
  - `args` is a fresh plist of the remaining fields in key order.
- **Conditions**, both subtypes of `play-error`, which is a `pattern-error`:
  - `bad-event`: carries the event, the player, the reason and the offending field. It covers a non-fields value, a missing `:instrument`, a non-numeric field and a non-positive legato.
  - `unknown-parameter` wraps `engine:unknown-param`, naming the field and the instrument.

- [ ] **Step 1:** Write the tests, with a fixed transport (120 bpm, origin 10 s):
  - `simple-note`: an event over `[1, 3/2)` with `(fields :instrument 'sine :freq 440 :amp 1/4)` gives `(sine (:freq 440 :amp 1/4) 21/2 43/4)`.
  - `reserved-not-sent`: `:part`, `:voice`, `:legato` and `:nudge` are absent from the args.
  - `nudge-and-legato`: `:nudge 1/8 :legato 1/2` gives onset `10 + (1+1/8)/2` and end `onset + 1/8`.
  - `tuples-expand`: `:freq (tuple 440 550)` gives two notes.
  - `rest-silent`: `:rest t` gives no notes.
  - `bad-events`: a missing `:instrument`, a `:freq :c4` and a non-fields value each signal `bad-event` naming the field.
- [ ] **Step 2:** Run the tests. Expected: fail.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** Run the tests. Expected: pass.
- [ ] **Step 5:** Commit: `play: events to notes`.

### Task 6: Transport, players and window rendering (pure core)

**Files:** Create `lisp/patterns/play/transport.lisp`, `players.lisp`, `tests/transport-tests.lisp` and `tests/players-tests.lisp`.

**Interfaces:**
- **`(make-transport &key (bpm 120) origin)`**:
  - `(beat->seconds tr beat)` and `(seconds->beat tr s)` are exact rationals.
  - `(set-transport-bpm tr bpm at-beat)` re-anchors at AT-BEAT, so beats before it keep their times.
  - The cycle is 4 beats, as `+cycle+`.
- **A player** is `(name current pending swap-beat context)`. PENDING replaces CURRENT at SWAP-BEAT, a cycle boundary.
- **`(render-window players from-beat to-beat transport backend log &key live) → note-count`.** For each player it queries `[from, to)` and sends notes:
  - `current` is used before `swap-beat`, and `pending` from it on.
  - Only onset fragments become notes.
  - Errors:
    - when LIVE, a query error logs and skips that player for the window; a per-note error logs and skips that note;
    - when not LIVE, a per-note error signals with restarts `skip-event` and `abort`, and a query error signals.
- **`(next-boundary beat)`** returns the smallest multiple of 4 that is ≥ BEAT.
- **`(replace-player table name pattern horizon-beat)`** runs the trial:
  - It queries PATTERN over `[s, s + window-beats)`, where `s = (next-boundary horizon-beat)`.
  - On success, it sets `pending` and `swap-beat = s`, and returns `(values :scheduled s)`.
  - On error, it logs the error, keeps the old player, and returns `(values :kept condition)`.
  - If NAME is new, the player starts at `s` instead.

- [ ] **Step 1:** Write the tests, with the recording backend:
  - `beats-seconds`: at 120 bpm with origin 2, beat 3 is at 7/2 s. After the tempo changes to 60 at beat 4, beat 6 is at 4 + 2 = 6 s, and beat 3 is still at 7/2 s. A float bpm signals.
  - `window-seams` (Review Focus 1): `(fast 3 (fields :instrument 'sine :freq 1))` rendered in windows of 5/7 beats over `[0, 8)` gives the same notes as one window over `[0, 8)`: 24 notes, each sent once.
  - `crossing-note-once`: a note with whole `[0, 2)`, rendered in windows of 1/2, is sent once.
  - `swap` (Review Focus 2):
    - Player A is `(fast 2 …)`.
    - It is replaced at horizon beat 5 by B. B's trial succeeds, so the swap is at beat 8.
    - Windows of 3/4 render onsets of A before 8 and of B from 8.
    - No onset at 8 comes from A, and every onset before 8 that was already sent remains.
  - `trial-fails`: a replacement whose query errors returns `:kept`. A keeps playing, and the log holds one entry.
  - `tempo-seam` (Review Focus 3): render `[0, 4)`, change the bpm at beat 4, then render `[4, 8)`. The notes are contiguous in beats, and their seconds follow both tempos.
  - `live-errors-contained`: when live, a player whose query errors and a note with an unknown field are both logged. Another player's notes still arrive.
  - `offline-restarts`: when not live, a bad note signals `bad-event`, and invoking `skip-event` continues with the rest.
- [ ] **Step 2:** Run the tests. Expected: fail.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** Run the tests. Expected: pass.
- [ ] **Step 5:** Commit: `play: transport, players, window rendering`.

### Task 7: The live scheduler and the public API

**Files:** Create `lisp/patterns/play/scheduler.lisp`, `api.lisp` and `tests/scheduler-tests.lisp`.

**Interfaces** (exported from `nami-play`):
- **`(play-pattern name pattern &key (seed 0)) → (values status swap-beat)`.**
  - It starts the scheduler on the current `engine:*server*` if the scheduler isn't running. If there is no server, it signals a `play-error`.
  - It runs `replace-player`, then `backend-build` on each instrument found in the trial window.
  - STATUS is `:scheduled` or `:kept`. With `:kept`, the condition is the third value.
- **`(stop-pattern name)`**: the player renders nothing from the next unsent window on. Notes already sent end with their frees. **`(stop-all-patterns)`** does this for every player.
- **`(pattern-tempo)`**, and **`(setf (pattern-tempo) bpm)`**, which applies from the next unsent window.
- **`*lookahead*`** (seconds, default 1/5) and **`*tick*`** (seconds, default 1/50).
- **`(late-count) → (values late dropped engine-late min-margin)`**, and **`(reset-late-count)`** (Task 12b):
  - LATE counts notes sent less than the backend's lead (`backend-lead`) before their onset, or reported late by the engine although sent in time; each note counts once;
  - DROPPED counts notes more than `*lookahead*` past their onset, which are not sent;
  - ENGINE-LATE counts `:late` notifications. These come through a wrapper on `engine:*notification-hook*`, installed while the scheduler runs, which chains to the previous hook and restores it on shutdown;
  - MIN-MARGIN is the smallest `onset - lead - now` of the notes sent since the last reset, in seconds, or NIL.
- **`(pattern-players) → list of names`**.
- **`(shutdown-scheduler)`**.
- **The thread loop** runs once per `*tick*`:
  - `to = (seconds->beat (+ (backend-now b) *lookahead*))`.
  - It renders `[horizon, to)` live, then sets `horizon = to`.
  - It catches every `error`. `engine-gone` stops the scheduler with a log line; anything else goes to the log, and the loop continues.
- **Scheduler state** is guarded by one mutex. API calls and the loop never hold it while talking to the engine.

> **Note (2026-12-06, Task 15, approved by the user):** the hook no longer chains `:late` and `:error` notifications to the client's default printing hook. It counts each `:late` as before and logs it to the scheduler's rate-limited log as an `engine-late-note` under the key `(nil engine-late-note)`; each `:error` is logged as an `engine-notification-error` under `(nil engine-notification-error KIND)`. Both are still passed to a previous hook that is not the client's default (recorded when nami-play loads, as `*client-default-hook*`). Other notification types go to the previous hook as before.

- [ ] **Step 1:** Write the tests, with the recording backend and a manual clock, driving `scheduler-step` directly; the thread is tested separately:
  - `step-advances`: with a step at now = 0, then now = 0.1 and 0.2 s, the horizons are contiguous and the notes are complete.
  - `stall-late-and-dropped` (Review Focus 5):
    - Set now to 2 s after the last step, with lookahead 1/5.
    - Notes with onset within the last 1/5 s are sent and counted in LATE.
    - Older ones are counted in DROPPED and not sent.
  - `backend-errors-contained` (Review Focus 4): a backend whose `backend-note` signals on every third note doesn't stop the steps. The log counts the errors.
  - `stop-and-stop-all`: after `stop-pattern`, no new notes come from that player; after `stop-all-patterns`, none from any.
  - `thread-runs`: a real thread with the recording backend's clock tied to wall time, running for 0.5 s with a dense pattern. Notes arrive, `shutdown-scheduler` joins the thread, and the notification hook is restored.
- [ ] **Step 2:** Run the tests. Expected: fail.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** Run the tests. Expected: pass.
- [ ] **Step 5:** Commit: `play: live scheduler, play-pattern/stop-pattern/pattern-tempo, late counts`.

### Task 8: Offline render to WAV, and engine integration tests

**Files:** Create `lisp/patterns/play/render.lisp`, `tests/engine-tests.lisp` and `tests/wav.lisp` (a minimal WAV reader for tests).

**Interfaces:**
- **`(render-pattern pattern path &key beats (bpm 120) (tail 1) (seed 0) (sample-rate 48000) (format :f32)) → path`.**
  - It calls `engine:render-offline` with a thunk that renders `[0, beats)` not live, through an engine backend on the offline server.
  - The duration is `beats` converted to seconds, plus `tail` seconds.
  - Event errors signal, with the restarts `skip-event` and `abort`.
- **Engine suite** (`test.sh engine`): it defines a test synth, `(engine:defsynth nami-test-sine (freq amp) …)`, using the client's ugens. It then runs:
  - **`render-onsets`:**
    - Render a pattern of four notes, `(fields :instrument 'nami-test-sine :freq 440 :amp 1/2)` at beats `0, 1, 2, 3` with legato 1/2, at 120 bpm, to a temporary WAV.
    - Read the WAV back. Signal energy starts within one block (64 frames) of 0, 0.5, 1.0 and 1.5 s, and is silent between the ends of the notes and the next onsets.
    - Do this at two sample rates, 48000 and 44100. At 44100, a beat is not a whole number of frames.
  - **`render-bad-event`:** with `skip-event` invoked by a handler, rendering still produces a file.
  - **`live-on-null-driver`:**
    - Boot with `:driver :null`, then `play-pattern` a pattern.
    - Step the scheduler manually, using `scheduler-step` with an engine backend.
    - The engine receives the notes, and no error notifications arrive.
  - **`doc-examples-engine`:** run every `Examples (engine):` block.
- [ ] **Step 1:** Write the tests.
- [ ] **Step 2:** Run `make engine client`, then `lisp/patterns/test.sh engine`. Expected: fail.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** Run `lisp/patterns/test.sh engine`. Expected: pass.
- [ ] **Step 5:** Commit: `play: offline render to WAV, engine integration tests`.

### Task 9: Document nami-play and generate its reference

**Files:** Modify the `lisp/patterns/play/*.lisp` files and create `play/tests/doc-tests.lisp`. Create `docs/reference/nami-play.md`, generated.

- [ ] **Step 1:** Write a docstring with examples for every `nami-play` export, using the cl-api-docs skill. Use `Examples (engine):` where an example needs a server.
- [ ] **Step 2:** Write the tests:
  - `doc-examples` (non-engine);
  - `all-exports-documented` for `"NAMI-PLAY"`.

  The engine examples run in the Task 8 suite.
- [ ] **Step 3:** Run `test.sh docs`, `test.sh` and `test.sh engine`. Expected: pass, with the reference clean.
- [ ] **Step 4:** Commit: `play: document exports, generated reference`.

### Task 10: README and getting-started tutorial

**Files:** Create `lisp/patterns/README.md` (cl-readme skill) and `docs/guides/getting-started.md` (cl-tutorial skill). Modify `play/tests/engine-tests.lisp`.

- [ ] **Step 1:** Write the README:
  - what `nami-patterns` and `nami-play` are;
  - installing them (SBCL 2.6.11, Quicklisp, `make engine client`);
  - a first example.
- [ ] **Step 2:** Write the tutorial, with every step run while writing it:
  1. load the systems;
  2. boot the engine (the `lisp no-run` block of Spec note 7);
  3. define a synth;
  4. `play-pattern` a pattern;
  5. change it while it plays, with `play-pattern` under the same name;
  6. `stop-pattern`;
  7. `render-pattern` to WAV.
- [ ] **Step 3:** Add the test `guide-examples`. It boots `:null` and runs `run-guide-examples` on `docs/guides/getting-started.md` with `:engine t`, plus the README's `lisp` blocks. There must be no failures.
- [ ] **Step 4:** Run `lisp/patterns/test.sh engine`. Expected: pass.
- [ ] **Step 5:** Commit: `docs: nami patterns README and getting-started tutorial`.

### Task 11: Measurement harness

**Files:** Create `lisp/patterns/play/measure/measure.lisp`. Modify `lisp/patterns/test.sh` so `test.sh measure-gc` and `test.sh measure-memory` run the two measurements.

**Interfaces** (package `nami-play/measure`):
- **`(gc-pause-run &key (seconds 60) (events-per-second 1000) (lookahead 1/5) (driver :miniaudio)) → plist`**:
  - It boots the engine and defines a short-envelope test synth.
  - It plays `(fast 2000 …)`, which gives 1,000 notes per second at 120 bpm with a 4-beat cycle.
  - It records every GC with `sb-ext:*after-gc-hooks*`: the duration of each pause, from the change in `sb-ext:*gc-real-time*`, and when it happened.
  - It returns `(:events n :gcs k :worst-pause s :mean-pause s :lookahead s :late l :dropped d :engine-late e)`, and prints them.
- **`(memory-run &key (hours 1) (bpm 120) loop) → plist`**:
  - It renders a generator-heavy pattern offline, without the engine and through a discarding backend, for HOURS of beats: `walk`, `markov` and `counter` stacked over 8 parts.
  - It runs once free-running, and once with `:loop (0 . 16)`, so the number of passes grows.
  - It reports:
    - heap use (`sb-kernel:dynamic-usage` after a full GC) at the start, and at every simulated 10 minutes;
    - the growth;
    - the generator checkpoint-cache size.

  The cache size comes from a new internal function in `nami-patterns`, `%generator-cache-size` (the number of stored states, summed over runs and passes), which is not exported.

- [ ] **Step 1:** Write a smoke test, `measure-smoke`, in the engine suite. It calls `(gc-pause-run :seconds 2 :driver :null)` and `(memory-run :hours 1/60)`, and checks that the plists have the keys. It makes no assertions on the numbers.
- [ ] **Step 2:** Implement, and run the smoke test.
- [ ] **Step 3:** Commit: `play: GC-pause and memory measurement harness`.

### Task 12: Measure, report, agree assertions

- [ ] **Step 1: GC pauses.**
  - Run `test.sh measure-gc` (60 s) in the Linux VM, on miniaudio with the PulseAudio null sink, set up as `tools/linux-check.sh` does. That is real time, with nothing to hear.
  - On macOS, the user runs it on their audio device; audio-device checks are theirs. Give them, in the report, the exact commands (from the worktree: `make engine client`, then `lisp/patterns/test.sh measure-gc`) and what to send back: the printed plist line, the SBCL version line, and whether anything sounded wrong.
- [ ] **Step 2: Memory.** Run `test.sh measure-memory` for a simulated hour, free-running and looped, on macOS and in the Linux VM. Report heap growth and the generator cache size at every simulated 10 minutes, next to the GC-pause results.
- [ ] **Step 3: Stop and report to the user.**
  - The worst GC pause against the lookahead.
  - The late, dropped and engine-late counts. The expectation is 0.
  - Heap growth and cache size per hour, with a proposed bound if growth is significant.
  - The proposed assertions, if any: for example, "worst pause < lookahead / 2" in a CI-safe short run, or a cache bound with an eviction rule.
- [ ] **Step 4:** After approval, add the agreed assertions and any agreed cache bound, plus a design edit if the bound changes the "Generators" section. Commit them together: `play: agreed measurement assertions`.

### Task 13: Linux check, CI and PR

- [ ] **Step 1: Linux check.** Clone the branch in the `acousma-linux` VM, then run `make engine client`, `lisp/patterns/test.sh`, `test.sh engine`, `test.sh bench` and `test.sh docs`, then `git diff --exit-code docs/reference`. All pass.
- [ ] **Step 2: CI.** Push to `upstream` and wait for the `patterns` workflow to go green. Fix any failure on the branch, never by weakening a test.
- [ ] **Step 3: PR.** Open it with superpowers:finishing-a-development-branch. The PR body lists:
  - the Spec notes;
  - the measurements (GC pauses with the lookahead, the late counts, heap and cache growth);
  - the agreed assertions;
  - the roadmap P1b row marked done.
