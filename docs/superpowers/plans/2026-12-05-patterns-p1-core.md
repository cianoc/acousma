# Nami Patterns P1: Pattern Core Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** The pattern core of Nami's musical layer: exact rational time, events with whole and part, pure queryable patterns, structure operators, time combinators and Tidal's standard transformations, chord tuples, rhythm inputs (step strings, rhythm trees, Euclid), seeded randomness and stateful generators with checkpoints, and a garbage benchmark. It needs only SBCL, Parachute and its own system.

**Architecture:**
- One ASDF system, `nami-patterns`, in `lisp/patterns/nami-patterns.asd`, with a Parachute test system and a benchmark system in the same file. It does not load or reference the engine's `acousma` system.
- A pattern is a struct holding one query function `(lambda (start end ctx emit))`. It calls `emit` once per event with five values `(whole-start whole-end part-start part-end value)`, so combinators pass events along without building event structs or intermediate lists. `query` collects the emitted events into a sorted list of `event` structs; `do-events` streams them with no collection.
- Time is in beats, always exact rationals. Everything that needs a cycle asks the context through one API (`cycle-of`, `cycle-start`, `cycle-end`). In P1 the context holds a fixed cycle length; in P2 the timeline answers the same calls with its bars.

**Tech Stack:** SBCL 2.6.11 (pinned in `lisp/patterns/sbcl-version`), ASDF, Parachute, `sb-thread` (for the generator cache lock). No other libraries.

**Spec:** `docs/superpowers/specs/2026-12-05-patterns-design.md` (the design; authoritative for this track). Relevant sections: "Time and events", "Beats, bars and cycles" (cycle part only), "Combining patterns", "Rhythm" (not mini-notation), "Generators", "Garbage", "Packaging", "Errors" (conditions only). Where this plan and the design disagree, the design wins, except where this plan says "Spec note".

## Scope

In P1 (design plan table, row P1): rational time, spans, events with whole/part, `<>`, query patterns, structure operators, time combinators, tuples, rhythm inputs (step strings, trees, Euclid), generators with seeding and checkpoints, the garbage benchmark. This plan also takes **Tidal's standard transformations and continuous signals** ("Combining patterns"), which the design's plan table does not assign to any plan; they need nothing from P2.

Not in P1: timelines, meters, tempo, swing levels, pitch, scales, harmony, mini-notation, alignment operators (P2); scores, renderers, players, error restarts and live error handling (P3); notation (P4); `jux`, `chop`, `striate`, `slice`.

## Spec notes (temporary shortcuts, each removed by the plan named)

1. **Cycle from the context, not the timeline (until P2).** `make-context` takes `:cycle`, a positive rational number of beats (default 4, a fresh timeline's 4/4 bar) or `:free`. Cycles are uniform in P1. P2 makes the default cycle the timeline's bar, answering the same `cycle-of`/`cycle-start`/`cycle-end` calls.
2. **Pass and loop come from the caller (until P2).** `make-context` takes `:pass` (integer ≥ 0) and `:loop` (nil, or a cons `(start . end)` of beats). Patterns are queried in **position** time. P2's timelines compute both.
3. **`fit` takes beats (until P2).** The design's "`fit` to a number of bars" needs bar lengths from a timeline; P1's `fit` takes a length in beats.
4. **`nudge` sets the reserved timing field `:nudge`** (beats, rational). The renderer applies it (P3). The pattern's structure does not move, as in Tidal.
5. **Swing in P1 is Tidal's `swing-by` only.** The design's swing levels and the shared swing warp are P2.
6. **Tuples stay values until `expand-tuples`.** Arithmetic broadcasts over tuples. Renderers call `expand-tuples` (P3); notation reads tuples as chords (P4).
7. **Generators under a loop** need every queried position inside the loop region; a position outside it signals `pattern-error`. P2 defines generators across loop entry and `locate`.
8. **Garbage target.** P1 measures bytes consed per event and proposes a target to the user; the agreed number goes into the design's "Garbage" section in the same commit (Task 11).
9. **P1 pins SBCL itself.** `tools/sbcl-version` and `tools/ci-setup.sh` exist only on the engine's unmerged plan-3a branch, and P1 merges independently of it. So P1 has its own pin, `lisp/patterns/sbcl-version` (`2.6.11`, the same version), and its own CI setup, `lisp/patterns/ci-setup.sh`. Once both tracks are on `main`, a later plan can point these at the engine's files.

## Global Constraints

- **SBCL:** exactly the version in `lisp/patterns/sbcl-version` (`2.6.11`). `lisp/patterns/test.sh` refuses any other. In the Linux VM, pass `SBCL=$HOME/sbcl/bin/sbcl` (non-interactive shells don't have it on `PATH`).
- **Tests:** Parachute. Run everything with `lisp/patterns/test.sh` from the repository root; it exits nonzero on any failure.
- **Licence:** GPL-3.0-or-later. The `.asd` says `:license "GPL-3.0-or-later"`; the repository root gets `LICENSE` with the GPLv3 text (Task 1).
- **Files:** this track writes only under `lisp/patterns/`, `docs/superpowers/plans/2026-12-05-patterns-p1-core.md`, `docs/roadmap-patterns.md`, `docs/superpowers/specs/2026-12-05-patterns-design.md` (approved changes only), `LICENSE` and `.github/workflows/patterns.yml`. Never edit `engine/`, `harness/`, `lisp/src/`, `lisp/measure/`, `lisp/tests/`, `lisp/acousma.asd`, `Makefile`, `.github/workflows/ci.yml`, `docs/spec.md` or `docs/roadmap.md`. Stage files by explicit path.
- **No engine dependency:** `nami-patterns` depends on nothing but SBCL contribs; tests add Parachute only.
- **Exact time:** every time value (span bounds, `fast`/`slow`/`shift` factors, lengths, cycle length) is a Lisp `rational`. A float, or any non-rational, where a time is expected signals `time-not-rational`. Values (field contents, signal outputs) may be floats.
- **Purity:** a query is a pure function of `(pattern, span, context)`. The generator checkpoint cache is the only mutable state, and it never changes a result.
- **Events are data:** an event value is a number, keyword, symbol, string, `fields` map, `tuple`, or nil. Never a function.
- **Design rules:** the design doc is the source of truth; changes to it are proposed to the user and approved before they are made, and land in the same commit as the code. Never weaken or skip a test.
- **Package:** `nami-patterns`. CL names are never shadowed, so Tidal's `every` and `when` are `every-n` and `when-cycle`.

## Review Focus

1. **Floats as time** (`(fast 1.5 p)`, `(shift 0.25 p)`, a float span): must signal `time-not-rational`, never drift. Tested in Task 3.
2. **Queries split anywhere give the same events.** Querying `[a, b)` must equal querying `[a, m)` and `[m, b)` once fragments of one event are joined, for every combinator, with `m` off the event grid. Helper `split-consistent-p` (Task 3) is asserted for every new combinator in Tasks 3–10.
3. **Negative time.** `shift` and `off` move events before beat 0; cycle numbering must use `floor`, so `(pure :a)` over `[-1, 0)` with cycle 1 has whole `[-1, 0)`. Tested in Tasks 3 and 8.
4. **Cycle lengths other than 1.** Tidal's examples use cycle 1; a scaling bug shows only with other lengths. Every task with cycle-based operators has a test at cycle `7/2`.
5. **Far into a set.** At beat 10⁶ results stay exact and generators don't replay from the start. Tested in Tasks 4 (exactness) and 10 (checkpoints).

---

## File structure

```
lisp/patterns/
  nami-patterns.asd        ; nami-patterns, nami-patterns/tests, nami-patterns/bench
  sbcl-version             ; the pinned SBCL version, 2.6.11
  test.sh                  ; pinned-SBCL test runner; `test.sh bench` runs the benchmark
  ci-setup.sh              ; installs pinned SBCL, Quicklisp and Parachute for CI
  src/package.lisp         ; package and exports
  src/conditions.lisp      ; pattern-error and its subclasses
  src/time.lisp            ; time checks, context, cycle API
  src/values.lisp          ; fields maps, tuples, value=
  src/event.lisp           ; event struct
  src/pattern.lisp         ; pattern struct, query, do-events, pure, silence, pmap, fast, slow, shift, with-cycle
  src/sequence.lisp        ; seq, cat, timecat, stack, passages
  src/combine.lisp         ; combine, <>, arithmetic, expand-tuples
  src/join.lisp            ; joins and patterned arguments
  src/random.lisp          ; position hash, signals, randomness
  src/transform.lisp       ; Tidal transformations
  src/rhythm.lisp          ; steps, rhythm-tree, euclid
  src/generators.lisp      ; unfold, counter, walk, markov
  bench/bench.lisp         ; garbage benchmark
  tests/package.lisp, tests/helpers.lisp, tests/<area>-tests.lisp
LICENSE                    ; GPLv3 text
docs/roadmap-patterns.md
.github/workflows/patterns.yml
```

## Test helpers (Task 1 creates them; every task uses them)

- `(evs pattern start end &key (cycle 1) (seed 0) (pass 0) loop)` → a list of `(ws we ps pe value)` in `query` order. `ws`/`we` are nil for a continuous event.
- `(evs= a b)` → true when the lists have the same length and each pair is equal by `eql` on times and `value=` on values.
- `(split-consistent-p pattern start end mid &rest ctx-args)` → true when `(evs p start end)` equals the events of `[start, mid)` and `[mid, end)` after **defragmenting** both: adjacent fragments with the same whole and `value=` values are joined into one event.

---

### Task 1: System, runner, licence and roadmap

**Files:**
- Create: `LICENSE`, `lisp/patterns/sbcl-version`, `lisp/patterns/nami-patterns.asd`, `lisp/patterns/test.sh`, `lisp/patterns/src/package.lisp`, `lisp/patterns/tests/package.lisp`, `lisp/patterns/tests/helpers.lisp`, `lisp/patterns/tests/smoke-tests.lisp`, `docs/roadmap-patterns.md`

**Interfaces:**
- Produces: the systems (each with `:license "GPL-3.0-or-later"`) `nami-patterns` (`:pathname "src/"`, `:serial t`), `nami-patterns/tests` (depends on `nami-patterns` and `parachute`; `test-op` runs `(parachute:test :nami-patterns/tests)` and signals an error unless the status is `:passed`, as `lisp/acousma.asd` does). (`nami-patterns/bench` is added in Task 11.) Test package `nami-patterns/tests`, with all tests defined under the parent test `nami-patterns/tests`. Every later task appends its files to the `:components` lists.
- `lisp/patterns/test.sh [bench]`: `SBCL` defaults to `sbcl`. It compares `$SBCL --version` against `lisp/patterns/sbcl-version` and exits 1 with the message `SBCL version mismatch: <path> is '<have>', but nami-patterns requires exactly <pinned> (lisp/patterns/sbcl-version).` It then runs `$SBCL --noinform --non-interactive`, loads the `.asd` with `asdf:load-asd` (path relative to the repository root), and runs `(asdf:test-system :nami-patterns)`, exiting 1 on any error. With `bench`, it loads `nami-patterns/bench` and calls `(nami-patterns/bench:run)` instead.

- [ ] **Step 1:** Write `smoke-tests.lisp` with test `package-loads`: `(find-package :nami-patterns)` is non-nil.
- [ ] **Step 2:** Run `lisp/patterns/test.sh`. Expected: it fails, because the system doesn't exist yet.
- [ ] **Step 3:** Create the `.asd`, both packages, `helpers.lisp` (the `evs` helpers above, written against the names in Tasks 2–3; until they exist, leave them out of the components list) and `test.sh` (executable).
- [ ] **Step 4:** Run `lisp/patterns/test.sh`. Expected: passes. Run `SBCL=/bin/echo lisp/patterns/test.sh`. Expected: exit 1 with the mismatch message.
- [ ] **Step 5:** Write `docs/roadmap-patterns.md`: one paragraph on the track (design path, branch names `patterns-p1-…` to `patterns-p5-…`, one PR per plan, plans written after the previous one merges), then the P1–P5 table copied from the design's "Plan sequence", with this plan's path in the P1 row and a note that P1 also takes Tidal's transformations and signals.
- [ ] **Step 6:** Add `LICENSE`: copy the GPLv3 text from a local GNU package (for example `/opt/homebrew/Cellar/coreutils/*/COPYING`), and check that `shasum -a 256 LICENSE` is `3972dc9744f6499f0f9b2dbf76696f2ae7ad8af9b23dde66d6af86c9dfb36986` (the text at gnu.org/licenses/gpl-3.0.txt). If no local copy matches, stop and ask the user before downloading it.
- [ ] **Step 7:** Commit: `git add LICENSE lisp/patterns docs/roadmap-patterns.md && git commit -m "patterns: nami-patterns system, test runner, licence, roadmap"`

### Task 2: Time, context, values and events

**Files:**
- Create: `src/conditions.lisp`, `src/time.lisp`, `src/values.lisp`, `src/event.lisp`, `tests/time-tests.lisp`, `tests/values-tests.lisp`

**Interfaces:**
- Conditions: `pattern-error` (base, `error`), readers `pattern-error-pattern`, `pattern-error-start`, `pattern-error-end`, `pattern-error-context` (each may be nil). Subclasses: `time-not-rational` (reader `offending-value`), `bad-span`, `no-cycle`, `fields-error`, `pattern-function-error` (reader `pattern-error-cause`), `step-string-error` and `rhythm-tree-error` (reader `error-position`). Every report names the pattern (if known), the span and the offending value.
- `(check-time x) → x`, or signals `time-not-rational`. For a float, the report suggests the exact form from `rationalize`: `time must be an exact rational: use 1/2, not 0.5`. For any other non-rational: `time must be an exact rational, got :A`.
- `(make-context &key (cycle 4) (seed 0) (pass 0) loop) → context`. Readers: `context-cycle`, `context-seed`, `context-pass`, `context-loop`. `(context-with ctx &key cycle seed pass loop) → context`, a copy with the given slots changed.
- Cycle API: `(cycle-of ctx time) → integer` (floor); `(cycle-start ctx n) → rational`; `(cycle-end ctx n) → rational`. All signal `no-cycle` when the cycle is `:free`. `(map-cycles fn ctx start end)` calls `(fn n s e)` for each cycle piece of `[start, end)`, in order.
- `(fields &rest key-value-pairs) → fields` (keys are keywords; a duplicate key signals `fields-error`); `(field f key &optional default)`; `(fields-keys f) → list` in insertion order; `(merge-fields a b) → fields` (keys of `a` in order, then new keys of `b`; on a collision `b` wins); `(fields-p x)`; `(map-fields fn f) → fields`, which calls `(fn key value)`. There are no setters.
- `(tuple &rest values) → tuple`; `(tuple-p x)`; `(tuple-length t)`; `(tuple-ref t i)`, which wraps modulo the length (SuperCollider's rule); `(tuple-values t) → list`.
- `(value= a b)`: numbers by `eql`, strings by `string=`, fields by equal key sets (order ignored) and `value=` values, tuples elementwise, otherwise `eql`.
- `event` struct: `event-whole-start`, `event-whole-end` (both nil for continuous events), `event-part-start`, `event-part-end`, `event-value`. `(event-onset-p e)` is true when the whole exists and its start equals the part start.

- [ ] **Step 1:** Write the tests.
  - `check-time-accepts-rationals`: `(check-time 3/4)` is `3/4`; `(check-time 0.5)` and `(check-time 1d0)` signal `time-not-rational`.
  - `float-time-suggests-exact`: the report of `(check-time 0.5)` contains `use 1/2, not 0.5`; of `(check-time 0.1)`, `use 1/10, not 0.1`; of `(check-time :a)`, `got :A`.
  - `cycle-api`: with `(make-context :cycle 4)`: `(cycle-of ctx 7/2)` is 0, `(cycle-of ctx 8)` is 2, `(cycle-of ctx -1/2)` is -1, `(cycle-start ctx 2)` is 8, `(cycle-end ctx 2)` is 12. With `:cycle 7/2`: `(cycle-of ctx 7)` is 2.
  - `map-cycles-splits`: `[0, 9)` at cycle 4 gives `((0 0 4) (1 4 8) (2 8 9))`; `[-1, 1)` at cycle 1 gives `((-1 -1 0) (0 0 1))`.
  - `free-cycle`: `(cycle-of (make-context :cycle :free) 0)` signals `no-cycle`; `(make-context :cycle 0.5)` signals `time-not-rational`; `(make-context :cycle 0)` signals `bad-span`.
  - `fields-basics`: `(field (fields :a 1 :b 2) :b)` is 2; `(field f :z :none)` is `:none`; `(fields :a 1 :a 2)` signals `fields-error`; `(merge-fields (fields :a 1 :b 2) (fields :b 3 :c 4))` is `value=` to `(fields :a 1 :b 3 :c 4)`, with keys `(:a :b :c)`.
  - `value=-is-exact`: `(value= 1 1.0)` is false; `(value= 1/2 1/2)` is true; fields compare without regard to order.
  - `tuple-wrap`: `(tuple-ref (tuple 1 2 3) 4)` is 2.
  - `event-onset`: an event with whole `[0, 1)` and part `[1/2, 1)` is not an onset; with part `[0, 1/2)` it is.
- [ ] **Step 2:** Run `lisp/patterns/test.sh`. Expected: the new tests fail (undefined functions).
- [ ] **Step 3:** Implement. `fields` and `tuple` are structs over simple vectors (keys and values in parallel vectors for `fields`), never CLOS instances. `make-context` checks `:cycle` (positive rational or `:free`), `:seed` (integer), `:pass` (integer ≥ 0) and `:loop` (nil, or a cons of rationals with start < end).
- [ ] **Step 4:** Run `lisp/patterns/test.sh`. Expected: all pass.
- [ ] **Step 5:** Commit: `git add lisp/patterns && git commit -m "patterns: time, context, fields, tuples, events"`

### Task 3: Pattern core

**Files:**
- Create: `src/pattern.lisp`, `tests/pattern-tests.lisp`; add the helpers to the test components.

**Interfaces:**
- `(make-pattern fn &optional meta) → pattern`, where `fn` is `(lambda (start end ctx emit))`, `emit` is `(lambda (ws we ps pe value))`, and every emitted part lies inside `[start, end)`. The `meta` plist is free for later tasks (Task 9 stores the rhythm tree there). `(pattern-p x)`, `(pattern-meta p)`.
- `(query pattern start end &optional (ctx (make-context))) → list of event`, sorted stably by part start, then by whole start (continuous events first). `start` and `end` go through `check-time`; `start ≥ end` signals `bad-span`. Any error that is not a `pattern-error`, signalled while the query runs, is resignalled from inside `handler-bind` (so the original stack is still there) as `pattern-function-error`, with the pattern, span, context and cause.
- `(do-events ((var) pattern start end &optional ctx) &body body)`: the same events, the same checks and the same order, but `var` is bound to a reused event struct (valid only during `body`), with no list built.
- `(to-pattern x)`: a pattern is returned as is; any other value becomes `(pure x)`. A function signals `fields-error` ("events never contain functions"). Every function that takes a pattern accepts a plain value through `to-pattern`.
- `(pure value)`: one event per cycle, whole = the cycle. `silence`: a constant pattern with no events.
- `(pmap fn p)`: maps values. `(pfilter pred p)`: keeps events whose value satisfies `pred`. `(pfilter-onsets p)`: keeps only events that are onsets.
- `(fast factor p)`, `(slow factor p)`: scale time about beat 0. `factor` is a positive rational (Task 6 extends both to patterns); 0 gives `silence`; a negative factor signals `bad-span`.
- `(shift amount p)`: moves events later by `amount` beats (Tidal's `~>`). A negative amount moves them earlier.
- `(with-cycle p cycle)`: queries `p` with the context's cycle replaced (a positive rational or `:free`).
- `(cycle-number)`: a pattern whose value in each cycle is the cycle's integer number, with whole = the cycle. `(pass-number)`: one event per cycle whose value is `(context-pass ctx)`.
- `(repeat-each-pass p)`: queries `p` with `:pass 0`.

- [ ] **Step 1:** Write the tests (cycle 1 unless stated).
  - `pure-whole-cycles`: `(evs (pure :a) 0 2)` → `((0 1 0 1 :a) (1 2 1 2 :a))`; `(evs (pure :a) 1/2 3/2)` → `((0 1 1/2 1 :a) (1 2 1 3/2 :a))`; at cycle 4, `(evs (pure :a) 0 8 :cycle 4)` → `((0 4 0 4 :a) (4 8 4 8 :a))`.
  - `pure-negative-time`: `(evs (pure :a) -1 0)` → `((-1 0 -1 0 :a))`.
  - `fast-slow-shift`: `(evs (fast 2 :a) 0 1)` → `((0 1/2 0 1/2 :a) (1/2 1 1/2 1 :a))`; `(evs (slow 2 :a) 0 2)` → `((0 2 0 2 :a))`; `(evs (shift 1/4 :a) 0 1)` → `((-3/4 1/4 0 1/4 :a) (1/4 5/4 1/4 1 :a))`.
  - `time-args-must-be-rational`: `(query (fast 1.5 :a) 0 1)`, `(shift 0.25 :a)` and `(query (pure :a) 0 1.0)` signal `time-not-rational`; `(query (pure :a) 1 1)` signals `bad-span`.
  - `with-cycle-overrides`: `(evs (with-cycle :a 5) 0 10 :cycle 4)` → `((0 5 0 5 :a) (5 10 5 10 :a))`; `(query (with-cycle :a :free) 0 1)` signals `no-cycle`.
  - `cycle-and-pass-number`: `(evs (cycle-number) 0 3 :cycle 7/2)`. The cycles are `[0, 7/2)` and `[7/2, 7)`, and the query is `[0, 3)`, so this gives `((0 7/2 0 3 0))`. `(evs (pass-number) 0 1 :pass 3)` → `((0 1 0 1 3))`; `(evs (repeat-each-pass (pass-number)) 0 1 :pass 3)` → `((0 1 0 1 0))`.
  - `pure-query`: the same query twice gives `evs=` results.
  - `split-consistency`: `split-consistent-p` holds for `(fast 3 :a)` over `[0, 2)` split at `5/7`, and for `(shift 1/3 (slow 3/2 :a))` over `[-1, 4)` split at `1/5`, at cycles 1 and `7/2`.
  - `user-function-errors-are-wrapped`: `(query (pmap (lambda (v) (error "boom")) :a) 0 1)` signals `pattern-function-error`; its `pattern-error-cause` prints as "boom", and its start and end are 0 and 1.
  - `functions-are-not-values`: `(to-pattern #'car)` signals `fields-error`.
  - `do-events-matches-query`: the values collected from `do-events` over `(fast 3 :a)` `[0, 2)` equal those of `query`.
- [ ] **Step 2:** Run the tests. Expected: they fail.
- [ ] **Step 3:** Implement `src/pattern.lisp`. `pure` uses `map-cycles`. `query` collects into a list, then stable-sorts by part start. `do-events` collects nothing for simple patterns, but sorts through a per-thread reusable vector when the pattern emits out of order. The event struct is reused.
- [ ] **Step 4:** Run the tests. Expected: all pass.
- [ ] **Step 5:** Commit: `git add lisp/patterns && git commit -m "patterns: pattern core, query, pure, fast, slow, shift"`

### Task 4: Sequencing, stacking and finite passages

**Files:**
- Create: `src/sequence.lisp`, `tests/sequence-tests.lisp`

**Interfaces:**
- `(seq &rest ps)` (alias `fastcat`): within each cycle, child *i* of *k* plays its own cycle *n*, mapped linearly onto slot `[s + i(e−s)/k, s + (i+1)(e−s)/k)`. Wholes that extend past the slot keep their mapped extent; parts are clipped to the slot and the query.
- `(cat &rest ps)` (Tidal's `slowcat`): in cycle *n*, child *i = n mod k* plays its cycle *m = floor((n − i)/k)*, shifted so that its cycle *m* lands on cycle *n*.
- `(timecat &rest weight-pattern-pairs)`: like `seq`, with slot widths proportional to positive rational weights.
- `(stack &rest ps)`: all children; equal part starts keep argument order.
- **Passages** (finite; Euterpea): `(passage p length) → passage`, where `length` is beats (rational > 0). It is a finished piece: every event's whole and part are clipped to `[0, length)`, and events outside are dropped. `(passage-length x)`. `(then &rest passages)`: sequential, each shifted by the sum of the lengths before it. `(par &rest passages)`: parallel, length = max. `(fit length passage)`: scales time so the passage lasts `length` beats (Spec note 3). `(loop-passage passage)`: an infinite pattern repeating every `length` beats from beat 0 (and before 0). A passage is a pattern (`pattern-p` is true; it carries its length in `meta`), so every pattern function accepts it. `then`, `par` and `fit` signal `pattern-error` for an argument that is not a passage.

- [ ] **Step 1:** Write the tests (cycle 1 unless stated).
  - `seq-thirds`: `(evs (seq :a :b :c) 0 1)` → `((0 1/3 0 1/3 :a) (1/3 2/3 1/3 2/3 :b) (2/3 1 2/3 1 :c))`.
  - `seq-at-cycle-7/2`: the onsets of `(seq :a :b :c :d)` over `[0, 7/2)` at cycle `7/2` are `0 7/8 7/4 21/8`.
  - `seq-nested`: `(evs (seq :a (seq :b :c)) 0 1)` → `((0 1/2 0 1/2 :a) (1/2 3/4 1/2 3/4 :b) (3/4 1 3/4 1 :c))`.
  - `cat-tidal-indexing`: `(evs (cat (cycle-number) (cycle-number)) 0 4)` → values `0 0 1 1`, with wholes `[0,1) [1,2) [2,3) [3,4)`.
  - `cat-alternates`: the values of `(cat :a :b)` over `[0, 3)` are `:a :b :a`.
  - `timecat-weights`: `(evs (timecat 1 :a 3 :b) 0 1)` → `((0 1/4 0 1/4 :a) (1/4 1 1/4 1 :b))`.
  - `stack-order`: `(evs (stack :a (seq :b :c)) 0 1)` → `((0 1 0 1 :a) (0 1/2 0 1/2 :b) (1/2 1 1/2 1 :c))`.
  - `passage-bounds`: `(evs (passage (seq :a :b) 3/2) -1 3)` → `((0 1/2 0 1/2 :a) (1/2 1 1/2 1 :b) (1 3/2 1 3/2 :a))`.
  - `then-par-fit`: `(passage-length (then (passage :a 1) (passage :b 2)))` is 3, and its events over `[0, 3)` are `:a` `[0, 1)` and `:b` with whole `[1, 2)` and `[2, 3)`; `(passage-length (par (passage :a 1) (passage :b 2)))` is 2; `(passage-length (fit 4 (passage (seq :a :b) 2)))` is 4, and its onsets are `0 1 2 3`.
  - `loop-passage-repeats`: the onsets of `(loop-passage (then (passage :a 1/2) (passage :b 1/4)))` over `[-3/4, 3/2)` are `-3/4 -1/4 0 1/2 3/4 5/4`.
  - `far-future-exact`: `(evs (fast 13 (seq :a :b :c :d :e :f :g)) 1000000 1000001)` has 91 events, and every time is a rational whose denominator divides 91.
  - `split-consistency`: holds for `seq`, `cat`, `timecat`, `stack` and `loop-passage` examples above, split at `5/7`, at cycles 1 and `7/2`.
- [ ] **Step 2:** Run the tests. Expected: they fail.
- [ ] **Step 3:** Implement `src/sequence.lisp` through `map-cycles` and the cycle API (no assumption that cycles are uniform beyond what that API returns).
- [ ] **Step 4:** Run the tests. Expected: all pass.
- [ ] **Step 5:** Commit: `git add lisp/patterns && git commit -m "patterns: seq, cat, timecat, stack, passages"`

### Task 5: Combining values, `<>`, arithmetic and tuples

**Files:**
- Create: `src/combine.lisp`, `tests/combine-tests.lisp`

**Interfaces:**
- `(combine fn a b &key (structure :both)) → pattern`, where `structure` is `:left`, `:right` or `:both`, with Tidal's `appLeft`/`appRight`/`appBoth` meanings:
  - **`:left`:** for each event of `a`, query `b` over `a`'s whole (or its part, if continuous). Each overlapping `b` event gives an event with `a`'s whole, part = the intersection of the two parts, and value `(fn va vb)`.
  - **`:right`:** the mirror of `:left`.
  - **`:both`:** whole = the intersection of the wholes, part = the intersection of the parts. If either side is continuous, use the other side's whole.
- `(<> &rest ps)`: a left fold of `(combine #'merge-fields a b :structure :left)`. The first pattern gives the structure, and later fields win. `(merge-patterns structure &rest ps)` is the same with an explicit structure. A value that is neither `fields` nor nil signals `fields-error` naming it; nil merges as an empty map.
- Arithmetic: `(p+ a b &key (structure :both))`, and the same for `p-`, `p*`, `p/`, `pmin`, `pmax`. `(value-op fn va vb)` defines them:
  - numbers: `(fn va vb)`;
  - two tuples: elementwise to the longer length, with wraparound;
  - a tuple and a scalar: broadcast;
  - two `fields`: Tidal's union (the operation on keys in both, other keys kept);
  - `fields` and a number: the operation on every numeric field;
  - anything else: `fields-error`.
- `(expand-tuples p)`: an event whose value is a tuple becomes one event per element, with the same whole and part, in element order. A `fields` value with tuple fields becomes *n* = (longest tuple) events, where event *i* takes `(tuple-ref v i)` for each tuple field. Results that still contain tuples are expanded again.
- `(as-field key p)`: wraps each value `v` as `(fields key v)`. `(structure-only p)`: replaces every value with an empty `fields`.

- [ ] **Step 1:** Write the tests (cycle 1).
  - `left-structure`: `(evs (combine #'list (seq 1 2) (seq 10 20 30) :structure :left) 0 1)` → `((0 1/2 0 1/3 (1 10)) (0 1/2 1/3 1/2 (1 20)) (1/2 1 1/2 2/3 (2 20)) (1/2 1 2/3 1 (2 30)))`. Compare with `equal` on values here.
  - `right-structure`: the same with `:structure :right` → `((0 1/3 0 1/3 (1 10)) (1/3 2/3 1/3 1/2 (1 20)) (1/3 2/3 1/2 2/3 (2 20)) (2/3 1 2/3 1 (2 30)))`.
  - `both-structure`: `(evs (p+ (seq 1 2) (seq 10 20 30)) 0 1)` → `((0 1/3 0 1/3 11) (1/3 1/2 1/3 1/2 21) (1/2 2/3 1/2 2/3 22) (2/3 1 2/3 1 32))`.
  - `merge-fields-left`: `(evs (<> (seq (fields :s :bd) (fields :s :sn)) (fields :freq 440)) 0 1)` gives two half-cycle events, `(fields :s :bd :freq 440)` and `(fields :s :sn :freq 440)`. `(<> (fields :a 1) (fields :a 2))` has value `(fields :a 2)`.
  - `merge-rejects-non-fields`: `(query (<> :x (fields :a 1)) 0 1)` signals `fields-error`.
  - `arithmetic-on-fields`: the value of `(p+ (fields :n 1 :s :bd) (fields :n 10))` is `(fields :n 11 :s :bd)`. `(p* (fields :amp 1/2 :s :bd) 2)` gives `(fields :amp 1 :s :bd)`.
  - `tuple-broadcast`: the value of `(p+ (tuple 60 64) (tuple 0 12 24))` is `(tuple 60 76 84)`; of `(p+ (tuple 60 64 67) 12)`, `(tuple 72 76 79)`.
  - `expand-tuples`: `(evs (expand-tuples (tuple 60 64 67)) 0 1)` → three events with whole `[0, 1)`, values `60 64 67`. `(expand-tuples (fields :note (tuple 60 64 67) :amp (tuple 1/10 1/5)))` gives the values `(fields :note 60 :amp 1/10)`, `(fields :note 64 :amp 1/5)`, `(fields :note 67 :amp 1/10)`.
  - `as-field-and-structure`: `(as-field :s (seq :bd :sn))` gives the values `(fields :s :bd)` and `(fields :s :sn)`; `(structure-only (seq :a :b))` gives two events with empty `fields`.
  - `split-consistency` for each structure mode on the `left-structure` patterns, at cycles 1 and `7/2`.
- [ ] **Step 2:** Run the tests. Expected: they fail.
- [ ] **Step 3:** Implement. For the `b` events inside `:left`, `:right` and `:both`, collect into a per-call list (allocation measured by Task 11). Wrap user `fn` errors as Task 3 does.
- [ ] **Step 4:** Run the tests. Expected: all pass.
- [ ] **Step 5:** Commit: `git add lisp/patterns && git commit -m "patterns: structure operators, <>, arithmetic, tuples"`

### Task 6: Joins and patterned arguments

**Files:**
- Create: `src/join.lisp`, `tests/join-tests.lisp`; modify `src/pattern.lisp` (`fast`, `slow` and `shift` accept a pattern).

**Interfaces:**
- `(bind p fn &key (mode :inner))`, where `fn` maps a value to a pattern. With Tidal's meanings:
  - **`:inner`:** wholes come from the inner patterns;
  - **`:outer`:** wholes come from the outer events;
  - **`:squeeze`:** each inner pattern's cycle is compressed into its outer event's whole;
  - **`:mix`:** whole = the intersection.
- `(join pp &key (mode :inner))`: `bind` with the identity.
- `fast`, `slow` and `shift` take a rational or a pattern of rationals; a pattern argument is applied through an inner bind (Tidal's `tParam`). `(segment n p)` (Task 7) and `(ply n p)` (Task 8) use the same rule.

- [ ] **Step 1:** Write the tests (cycle 1).
  - `patterned-fast`: `(evs (fast (seq 1 2) (seq :a :b)) 0 1)` → `((0 1/2 0 1/2 :a) (1/2 3/4 1/2 3/4 :a) (3/4 1 3/4 1 :b))`.
  - `squeeze`: `(evs (bind (seq 1 2) (lambda (n) (if (= n 1) (seq :a :b) :c)) :mode :squeeze) 0 1)` → `((0 1/4 0 1/4 :a) (1/4 1/2 1/4 1/2 :b) (1/2 1 1/2 1 :c))`.
  - `outer-keeps-outer-wholes`: `(evs (bind (seq 1 2) (lambda (n) (seq :a :b)) :mode :outer) 0 1)` → `((0 1/2 0 1/2 :a) (1/2 1 1/2 1 :b))`.
  - `inner-keeps-inner-wholes`: `(evs (bind (pure 1) (lambda (n) (slow 2 :a)) :mode :inner) 0 1)` → `((0 2 0 1 :a))`.
  - `bind-rejects-functions-as-values`: `fn` returning a function signals `fields-error`.
  - `split-consistency` for `patterned-fast` and `squeeze`, at cycles 1 and `7/2`.
- [ ] **Step 2:** Run the tests. Expected: they fail.
- [ ] **Step 3:** Implement the four modes, then route `fast`, `slow` and `shift` through `:inner` when given a pattern.
- [ ] **Step 4:** Run the tests. Expected: all pass, Task 3's included.
- [ ] **Step 5:** Commit: `git add lisp/patterns && git commit -m "patterns: joins and patterned arguments"`

### Task 7: Signals and seeded randomness

**Files:**
- Create: `src/random.lisp`, `tests/random-tests.lisp`

**Interfaces:**
- `(rand-at seed pass time salt) → double-float` in [0, 1), exactly this algorithm (integers modulo 2⁶⁴; a negative integer contributes its two's complement):

```lisp
(defconstant +m64+ #xFFFFFFFFFFFFFFFF)
(defun mix64 (z)                         ; splitmix64 finaliser
  (setf z (logand (* (logxor z (ash z -30)) #xbf58476d1ce4e5b9) +m64+))
  (setf z (logand (* (logxor z (ash z -27)) #x94d049bb133111eb) +m64+))
  (logxor z (ash z -31)))
(defun hash-step (h x)
  (mix64 (logand (+ (logxor h (logand x +m64+)) #x9e3779b97f4a7c15) +m64+)))
;; h = mix64(seed); then hash-step with salt, pass, (numerator time), (denominator time);
;; result = (* (ash h -11) (scale-float 1d0 -53))
```

- **Signals:** continuous patterns (no whole). Each event's part is the queried piece of a cycle, and its value is computed at the part's midpoint. With x = the position within its cycle, in [0, 1):
  - `saw` = x; `isaw` = 1 − x;
  - `sine` = (sin 2πx + 1)/2; `cosine` = `sine` shifted by a quarter cycle;
  - `tri` = 2x for x < ½, else 2 − 2x;
  - `square` = 0 for x < ½, else 1.

  All signal values are `double-float`.
- `(rand &key (salt 0))`: a continuous pattern whose value at a midpoint *t* (beats) is `(rand-at seed pass t salt)`, with seed and pass from the context. `(irand n &key salt)` = `(floor (* r n))`. `(choose list &key salt)` = the `(floor (* r (length list)))`-th element.
- `(perlin &key (salt 0))`: at time *t* in cycle *n* with position *x*, let a = `(rand-at seed pass (cycle-start ctx n) salt)` and b = the same at `(cycle-start ctx (1+ n))`. The value is a + s(x)(b − a), with s(x) = 6x⁵ − 15x⁴ + 10x³.
- `(segment n p)`: samples `p` *n* times per cycle, as `(combine (lambda (a b) b) (fast n (pure nil)) p :structure :left)`.
- `(range lo hi p)` = p·(hi − lo) + lo, through `p+` and `p*`.
- `(degrade-by x p &key (salt 0))`: keeps events where `rand-at` at the midpoint of the event's whole (its part, if continuous) is ≥ x. `(undegrade-by x p &key salt)` keeps those < x. `(sometimes-by x fn p &key salt)` = `(stack (degrade-by x p) (funcall fn (undegrade-by x p)))`. Family: `sometimes` ½, `often` ¾, `rarely` ¼, `almost-never` 1/10, `almost-always` 9/10. `(some-cycles-by x fn p &key salt)` applies `fn` to whole cycles where `(rand-at seed pass (cycle-start ctx n) salt)` < x.
- Every random pattern accepts `:repeat-each-pass t`, which is `repeat-each-pass` around it.

- [ ] **Step 1:** Write the tests.
  - `rand-at-golden`: compare with `=`:
    - `(rand-at 0 0 0 0)` = `0.16526896395580137d0`
    - `(rand-at 0 0 1/2 0)` = `0.10317913945866874d0`
    - `(rand-at 1 0 1/2 0)` = `0.2629632991874741d0`
    - `(rand-at 0 1 1/2 0)` = `0.7565631994128048d0`
    - `(rand-at 0 0 1/2 1)` = `0.8937437767178207d0`
    - `(rand-at 0 0 -3/4 0)` = `0.7294369002100157d0`
    - `(rand-at 42 3 17/3 7)` = `0.6831857765762931d0`

    Also, the mean of `(rand-at 0 0 (/ i 7) 0)` over i < 100000 lies within 0.005 of 0.5.
  - `signals-sampled-at-midpoints`: `(segment 4 saw)` over `[0, 1)` has the values `0.125d0 0.375d0 0.625d0 0.875d0`; `tri`, `0.25d0 0.75d0 0.75d0 0.25d0`; `square`, `0d0 0d0 1d0 1d0`; `sine`'s first value is within 1d-12 of `(/ (+ 1 (sin (/ pi 4))) 2)`. At cycle 4, `(segment 4 saw)` over `[0, 4)` has the same values, with wholes one beat long.
  - `rand-follows-seed-pass-salt`: the value of `(segment 1 (rand))` over `[0, 1)` is `0.10317913945866874d0`; with `:seed 1`, `0.2629632991874741d0`; with `:pass 1`, `0.7565631994128048d0`; with `:pass 1` and `:repeat-each-pass t`, `0.10317913945866874d0`; and `(rand :salt 1)` gives `0.8937437767178207d0`.
  - `random-is-query-order-free`: for `(degrade-by 1/2 (fast 16 :x))`, querying `[0, 4)` gives the same events as `[2, 4)` followed by `[0, 2)`.
  - `degrade-matches-hash`: the onsets kept by `(degrade-by 1/2 (fast 16 :x))` over `[0, 1)` are exactly those whose `(rand-at 0 0 (+ onset 1/32) 0)` ≥ 1/2; `degrade-by` and `undegrade-by` together give every event once.
  - `sometimes-by`: `(sometimes-by 1/2 (lambda (p) (pmap (constantly :y) p)) (fast 16 :x))` has 16 events per cycle; those valued `:y` are exactly the ones `undegrade-by 1/2` keeps.
  - `perlin-formula`: `(segment 4 (perlin))` over `[0, 1)` has the first value a + s(1/8)(b − a), where a = `(rand-at 0 0 0 0)` and b = `(rand-at 0 0 1 0)` (within 1d-12).
  - `irand-and-choose`: every value of `(segment 64 (irand 8))` is an integer in [0, 8); every value of `(segment 64 (choose '(:a :b)))` is `:a` or `:b`, and both occur.
  - `split-consistency` for `(degrade-by 1/2 (fast 16 :x))` and `(segment 4 saw)`, at cycles 1 and `7/2`.
- [ ] **Step 2:** Run the tests. Expected: they fail.
- [ ] **Step 3:** Implement `src/random.lisp`.
- [ ] **Step 4:** Run the tests. Expected: all pass.
- [ ] **Step 5:** Commit: `git add lisp/patterns && git commit -m "patterns: signals and seeded randomness"`

### Task 8: Tidal's transformations

**Files:**
- Create: `src/transform.lisp`, `tests/transform-tests.lisp`

**Interfaces** (Tidal meanings; a cycle is the context's cycle):
- `(rev p)`: reverses each cycle.
- `(every-n n fn p &key (offset 0))`: applies `fn` in cycles where `(mod (- c offset) n)` is 0.
- `(when-cycle pred fn p)`: applies `fn` in cycles where `(pred c)` is true.
- `(whenmod a b fn p)`: applies `fn` in cycles where `(mod c a)` ≥ b.
- `(iter n p)`, `(iter-back n p)`: cycle *c* starts `(mod c n)`/n of a cycle later in the pattern (`iter-back`: earlier).
- `(palindrome p)`: `p` in even cycles, `(rev p)` in odd ones.
- `(superimpose fn p)` = `(stack p (funcall fn p))`; `(off amount fn p)` = `(superimpose (lambda (q) (funcall fn (shift amount q))) p)`.
- `(ply n p)`: each event's whole is divided into *n* equal events.
- `(linger fraction p)`: in each cycle, the first `fraction` of that cycle repeats to fill it. A negative `fraction` takes the last |fraction| instead.
- `(chunk n fn p)`: in cycle *c*, `fn` applies only to the `(mod c n)`-th of *n* equal parts (by whole start).
- `(within start end fn p)`: `fn` applies to events whose whole starts at a cycle position in [start, end); the rest are unchanged.
- `(swing-by amount n p)` = `(inside n (within 1/2 1 (lambda (q) (shift amount q))) p)`, where `(inside n fn p)` = `(fast n (funcall fn (slow n p)))`.
- `(nudge amount p)`: sets field `:nudge` to `amount` (beats, rational) in each `fields` value; a non-`fields` value signals `fields-error`.

- [ ] **Step 1:** Write the tests (cycle 1; the letters are `seq` values).
  - `rev`: `(seq :a :b :c)` → `:c :b :a` at thirds.
  - `every-n`: `(every-n 3 (lambda (q) (fast 2 q)) (seq :a :b))` over `[0, 3)`: cycle 0 is `a b a b` at quarters, cycles 1 and 2 are `a b` at halves. With `:offset 1`, cycle 1 is the fast one.
  - `whenmod`: `(whenmod 4 2 #'rev (seq :a :b))` over `[0, 4)` → `a b`, `a b`, `b a`, `b a`.
  - `iter`: `(iter 4 (seq :a :b :c :d))` in cycle 1 → `b c d a`; `iter-back` in cycle 1 → `d a b c`.
  - `palindrome`: `(seq :a :b :c)` over `[0, 2)` → `a b c`, then `c b a`.
  - `off`: `(evs (off 1/4 (lambda (q) (p+ q 12 :structure :left)) 0) 0 1)` → `((-3/4 1/4 0 1/4 12) (0 1 0 1 0) (1/4 5/4 1/4 1 12))`.
  - `ply`: `(ply 2 (seq :a :b))` → `a a b b` at quarters.
  - `linger`: `(linger 1/4 (seq :a :b :c :d))` → `a a a a`; `(linger -1/4 ...)` → `d d d d`.
  - `chunk`: `(chunk 4 (lambda (q) (pmap (constantly :z) q)) (seq :a :b :c :d))`: cycle 0 → `z b c d`, cycle 1 → `a z c d`.
  - `swing-by`: `(evs (swing-by 1/3 4 (fast 8 :x)) 0 1/4)` → `((-1/24 1/12 0 1/12 :x) (0 1/8 0 1/8 :x) (5/24 1/3 5/24 1/4 :x))`. The first is the previous quarter's swung note, which Tidal also lets overlap.
  - `nudge`: the value of `(nudge 1/16 (fields :s :bd))` is `(fields :s :bd :nudge 1/16)`; `(nudge 0.1 ...)` signals `time-not-rational`.
  - `transforms-at-cycle-7/2`: `(iter 4 (seq :a :b :c :d))` in cycle 1 at cycle `7/2` has onsets `7/2 35/8 21/4 49/8` and values `b c d a`; `(rev (seq :a :b))` at cycle `7/2` has `:b` on `[0, 7/4)`.
  - `negative-time`: `(rev (seq :a :b))` over `[-1, 0)` → `b a`.
  - `split-consistency` for `rev`, `iter`, `ply`, `linger`, `chunk` and `swing-by` above, at cycles 1 and `7/2`.
- [ ] **Step 2:** Run the tests. Expected: they fail.
- [ ] **Step 3:** Implement `src/transform.lisp`.
- [ ] **Step 4:** Run the tests. Expected: all pass.
- [ ] **Step 5:** Commit: `git add lisp/patterns && git commit -m "patterns: Tidal transformations"`

### Task 9: Rhythm inputs

**Files:**
- Create: `src/rhythm.lisp`, `tests/rhythm-tests.lisp`

**Interfaces:**
- `(steps string &key length)`: the `sc-sequencers` syntax. The string fills one cycle (or, with `:length`, a passage of `length` beats), divided equally among its steps:
  - `_` is a rest;
  - `-` extends the previous note's whole by one step. Directly after a group, or at the start, it is a rest;
  - spaces and `|` are ignored;
  - `( … )` is a group that subdivides one step;
  - a run of digits, optionally `/digits`, is a number value;
  - any other character is a value: the keyword of its upcased character.

  An unbalanced parenthesis signals `step-string-error` with the character position. An empty string is `silence`.
- `(rhythm-tree tree &key length)`: elements are:
  - a positive integer *n*: a note of proportion *n*;
  - a negative integer: a rest of proportion |n|;
  - `(:tie n)`: extends the previous note by proportion *n*;
  - `(n (children…))`: a group of proportion *n*, divided among its children by their proportions.

  The whole list fills one cycle (or `length` beats, as a passage). Note values are `:x`. Zero, non-integers, or a tie with no previous note signal `rhythm-tree-error` with the element's path. `(rhythm-tree-of p)` returns the tree from `pattern-meta`, for notation (P4).
- `(euclid k n &key (rotate 0) (value :x))`: Tidal's Bjorklund, *n* equal steps per cycle, each `true` step a note one step long. `rotate` *r* starts the sequence at step *r* (rotate left). A negative *k* gives the complement of `(euclid |k| n)`. *k* = 0 gives `silence`; |k| > n or n ≤ 0 signals `pattern-error`. The algorithm (Tidal's):

```
xs = k lists (1), ys = n−k lists (0), i = k, j = n−k
while min(i, j) > 1:
  if i > j:  xs, ys, i, j = zip-append(xs[0:j], ys), xs[j:], j, i−j
  else:      xs, ys, j    = zip-append(xs, ys[0:i]), ys[i:], j−i
result = concat(xs) ++ concat(ys)
```

- [ ] **Step 1:** Write the tests (cycle 1).
  - `steps-basic`: `(evs (steps "x-x_") 0 1)` → `((0 1/2 0 1/2 :x) (1/2 3/4 1/2 3/4 :x))`.
  - `steps-bars-and-spaces`: `(steps "x-x_ |x--x")` has eight steps (`x - x _ x - - x`), so its wholes are `[0, 1/4) [1/4, 3/8) [1/2, 7/8) [7/8, 1)`, all `:x`.
  - `steps-groups`: `(steps "x(xx)")` → wholes `[0, 1/2) [1/2, 3/4) [3/4, 1)`; `(steps "(xx)-")` → `[0, 1/4) [1/4, 1/2)` only; `(steps "-x")` → `[1/2, 1)` only.
  - `steps-values`: the values of `(steps "1 2 3/4 o")` are `1 2 3/4 :o`.
  - `steps-length`: `(steps "x-x_" :length 2)` is a passage of length 2, with wholes `[0, 1)` and `[1, 3/2)`, at any cycle.
  - `steps-errors`: `(steps "x(x")` signals `step-string-error` with position 1; `(steps ")")` with position 0.
  - `tree-basic`: the wholes of `(rhythm-tree '(1 1 (2 (1 1 1))))` are `[0, 1/4) [1/4, 1/2) [1/2, 2/3) [2/3, 5/6) [5/6, 1)`; `'(1 -1 2)` gives `[0, 1/4) [1/2, 1)`; `'(1 (:tie 1) 2)` gives `[0, 1/2) [1/2, 1)`.
  - `tree-meta`: `(rhythm-tree-of (rhythm-tree '(1 2)))` is `equal` to `'(1 2)`.
  - `tree-errors`: `'(0 1)`, `'(1.5)` and `'((:tie 1) 1)` signal `rhythm-tree-error`.
  - `euclid-tidal`: the onsets (in steps) of `(euclid k n)` match:
    - `(3 8)` x..x..x.
    - `(5 8)` x.xx.xx.
    - `(2 5)` x.x..
    - `(3 7)` x.x.x..
    - `(5 12)` x..x.x..x.x.
    - `(7 16)` x..x.x.x..x.x.x.
    - `(5 16)` x..x..x..x..x...
  - `euclid-rotate-invert`: `(euclid 3 8 :rotate 2)` has onsets `1/8 1/2 3/4`; `(euclid -3 8)` has onsets `1/8 1/4 1/2 5/8 7/8`; `(euclid 0 8)` has none; `(euclid 9 8)` signals `pattern-error`.
  - `rhythm-at-cycle-7/2`: `(steps "x-x_")` at cycle `7/2` gives wholes `[0, 7/4)` and `[7/4, 21/8)`.
  - `split-consistency` for `steps`, `rhythm-tree` and `euclid` examples, at cycles 1 and `7/2`.
- [ ] **Step 2:** Run the tests. Expected: they fail.
- [ ] **Step 3:** Implement. `steps` and `rhythm-tree` parse once, at construction, into a vector of `(start-fraction end-fraction value)`; queries map that vector into each cycle.
- [ ] **Step 4:** Run the tests. Expected: all pass.
- [ ] **Step 5:** Commit: `git add lisp/patterns && git commit -m "patterns: step strings, rhythm trees, Euclid"`

### Task 10: Stateful generators with checkpoints

**Files:**
- Create: `src/generators.lisp`, `tests/generator-tests.lisp`

**Interfaces:**
- `(unfold structure init step &key (region-start 0) (salt 0) repeat-each-pass) → pattern`. `step` is `(lambda (state value r) → (values output new-state))`, where `value` is the structure event's value and `r` = `(rand-at seed pass onset salt)`.
  - **Order:** structure events are taken in onset order, from the region start: `region-start` with no loop, or the loop start under a loop.
  - **Output:** each event gets the output computed at its onset; a fragment gets its whole's value.
  - **Before the region start:** nothing.
  - **Under a loop:** the order is pass-major. Pass *p* continues from the state at the end of pass *p − 1*, querying the structure with that pass's context. With `repeat-each-pass`, every pass starts from `init` with pass 0.
  - **Continuous structure** signals `pattern-error`. So does a position outside the loop (Spec note 7).
- **Checkpoints:** the state at the start of each cycle (with `:free`, every 16 beats), keyed by `(pass, cycle)`. The cache lives in the pattern, guarded by an `sb-thread` mutex. A query starts from the nearest checkpoint at or before its start.
- `counter`, `walk` and `markov` also accept `unfold`'s `:region-start`, `:salt` and `:repeat-each-pass`.
- `(counter structure &key (from 0) (by 1))`: outputs `from`, `from + by`, …
- `(walk structure &key (start 0) (max-step 1) low high)`: each step adds `(- (floor (* r (1+ (* 2 max-step)))) max-step)`, then clamps to `[low, high]` where given. The first output is `start`.
- `(markov structure table &key start)`: `table` is an alist `(state . choices)`; the next state is `(nth (floor (* r (length choices))) choices)`; the first output is `start`. A state missing from the table signals `pattern-error`.

- [ ] **Step 1:** Write the tests (cycle 1).
  - `counter-counts`: `(counter (seq :x :x :x))` over `[0, 2)` → `0 1 2 3 4 5`; querying `[1, 2)` first gives `3 4 5`.
  - `counter-before-start`: `(counter (seq :x :x) :region-start 1)` over `[0, 2)` → events only in `[1, 2)`, values `0 1`.
  - `counter-passes`: `(counter (seq :x :x))` with `:loop (0 . 2) :pass 1` over `[0, 2)` → `4 5 6 7`; with `:repeat-each-pass t` → `0 1 2 3`.
  - `outside-loop`: the same with `:loop (0 . 2)` over `[2, 3)` signals `pattern-error`.
  - `walk-bounded`: `(walk (fast 16 :x) :start 0 :max-step 2 :low -5 :high 5)` over `[0, 4)` starts at 0, has every value in [−5, 5] and every step |Δ| ≤ 2, and gives the same events whether queried as `[0, 4)` or as `[2, 4)` then `[0, 2)`.
  - `markov-follows-table`: with table `((:a :b :c) (:b :a) (:c :a :a :b))` and `:start :a` on `(fast 8 :x)` over `[0, 4)`: the first value is `:a`, and each next value is in the previous value's choices.
  - `checkpoints-limit-replay`: count `step` calls with a closure. On `(unfold (seq :x :x :x) 0 counting-step)`, where `counting-step` returns `(values state (1+ state))` and increments the counter, querying `[0, 1000)` and then `[500, 501)` makes at most 3 calls in the second query.
  - `far-future`: on a fresh `(counter (seq :x :x :x))`, querying `[100000, 100001)` gives values `300000 300001 300002` (cycle 1, three per cycle); a second query of `[100001, 100002)` makes at most 3 calls.
  - `concurrent-queries`: 4 threads each query `[0, 200)` of one fresh `walk` pattern; all four results are `evs=`.
  - `split-consistency` for `counter-counts` and `walk-bounded`, at cycles 1 and `7/2`.
- [ ] **Step 2:** Run the tests. Expected: they fail.
- [ ] **Step 3:** Implement `src/generators.lisp`. Fill missing checkpoints forward from the nearest earlier one, one cycle at a time, querying the structure one cycle at a time.
- [ ] **Step 4:** Run the tests. Expected: all pass.
- [ ] **Step 5:** Commit: `git add lisp/patterns && git commit -m "patterns: stateful generators with checkpoints"`

### Task 11: Garbage benchmark

**Files:**
- Create: `bench/bench.lisp`, `tests/bench-tests.lisp`; modify `docs/superpowers/specs/2026-12-05-patterns-design.md` ("Garbage", only after the user approves a target).

**Interfaces:**
- The system `nami-patterns/bench` (`:pathname "bench/"`, depends on `nami-patterns`), package `nami-patterns/bench`.
- `(nami-patterns/bench:reference-loop) → pattern`: a `stack` of four parts:
  - `(<> (as-field :s (steps "x-x_ |x--x")) (fields :amp 1/2))`;
  - `(degrade-by 1/4 (as-field :s (euclid 5 16)))`;
  - `(<> (as-field :note (seq 60 62 64 67)) (as-field :amp (segment 4 (range 1/4 1 saw))))`;
  - `(as-field :note (walk (fast 8 :x) :max-step 2 :low 48 :high 72))`.
- `(nami-patterns/bench:measure &key (bars 256) (window 1/8)) → (values events bytes bytes-per-event)`. It queries the reference loop at cycle 4 in consecutive `window`-beat windows through `do-events`, as a live renderer does. It warms up over the first 16 bars, then measures with `sb-ext:get-bytes-consed` around the remaining bars, after `(sb-ext:gc :full t)`.
- `(nami-patterns/bench:run)`: prints `nami-patterns bench: <events> events, <bytes> bytes, <bytes-per-event> bytes/event (window <w> beats)` once with window 1/8 and once with window 1.

- [ ] **Step 1:** Write `bench-tests.lisp`, test `bench-runs`: `(measure :bars 32)` returns events > 0 and bytes-per-event ≥ 0. There is deliberately no threshold until the user agrees a target.
- [ ] **Step 2:** Run the tests. Expected: they fail.
- [ ] **Step 3:** Implement `bench.lisp`.
- [ ] **Step 4:** Run `lisp/patterns/test.sh` (expected: pass), then `lisp/patterns/test.sh bench`, and record both lines.
- [ ] **Step 5:** Commit: `git add lisp/patterns && git commit -m "patterns: garbage benchmark"`
- [ ] **Step 6:** Stop and report the two numbers to the user, with a proposed target (the measured value rounded up, plus where the bytes go, from `sb-sprof :alloc` mode on the window-1/8 run), and a proposed edit to the design's "Garbage" section. After approval, add the agreed target as an assertion in `bench-runs`, make the design edit, and commit both together: `git commit -m "patterns: garbage target"`.

### Task 12: Linux check, CI and PR

P1 merges on its own: it does not wait for engine plan 3a.

**Files:**
- Create: `lisp/patterns/ci-setup.sh`, `.github/workflows/patterns.yml`

**Interfaces:**
- `lisp/patterns/ci-setup.sh <install-dir>` (Linux amd64) installs, into `<install-dir>`:
  - the SBCL release named in `lisp/patterns/sbcl-version`, from sbcl.org's binary at `https://downloads.sourceforge.net/project/sbcl/sbcl/<v>/sbcl-<v>-x86-64-linux-binary.tar.bz2`, installed with `INSTALL_ROOT=<dir>/sbcl-<v> sh install.sh`;
  - Quicklisp, with `parachute` loaded once.

  It writes `~/.sbclrc` to load Quicklisp, skips anything already installed (CI caches the directory), and writes `<install-dir>/path` with SBCL's `bin` directory.
- The workflow `patterns`: on push and pull_request, on `ubuntu-latest`. It reads `lisp/patterns/sbcl-version`, caches `~/nami-patterns-tools` keyed on that version and the hash of `ci-setup.sh`, runs `lisp/patterns/ci-setup.sh "$HOME/nami-patterns-tools"`, appends its `path` file to `$GITHUB_PATH`, then runs `lisp/patterns/test.sh` and `lisp/patterns/test.sh bench`.

- [ ] **Step 1:** Write both files, then commit: `git add lisp/patterns/ci-setup.sh .github/workflows/patterns.yml && git commit -m "ci: patterns track tests"`
- [ ] **Step 2:** Linux check: `orb -m acousma-linux bash -c 'rm -rf ~/nami-patterns-check && git clone -b patterns-p1-core /Users/cianoconnor/Projects/acousma ~/nami-patterns-check && cd ~/nami-patterns-check && SBCL=$HOME/sbcl/bin/sbcl lisp/patterns/test.sh && SBCL=$HOME/sbcl/bin/sbcl lisp/patterns/test.sh bench'`. Expected: all tests pass, and the bench lines print. Record the Linux bench numbers.
- [ ] **Step 3:** Push the branch to `upstream` and wait for the `patterns` workflow. Expected: green. A failure is fixed on the branch (never by weakening a test), then pushed again.
- [ ] **Step 4:** Open the PR with superpowers:finishing-a-development-branch. The PR body lists: the Spec notes, the bench numbers (macOS and Linux), the agreed garbage target, and the roadmap-patterns P1 row marked done.
