# Nami Patterns P1c: Syntax, `!` Operators, Play From Start, Rhythm Values — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Make patterns quick to write. This plan adds:
- the `nami-syntax` readtable (`[ ]`, `{ }`, `#{ }`, `_`);
- lists that expand as chords, and vectors that don't;
- the `!` operators, which replace `<>` and `p+`/`p-`/`p*`/`p/`;
- `play-pattern :from-start`;
- rhythm constructors whose notes are empty fields maps.

**Architecture:**
- **Operators.** The `!` operators are plain functions in `nami-patterns` (`src/combine.lisp`) over `combine` and `merge-patterns`.
- **Lists.** A non-empty list in a value position becomes a tuple at the one place values are checked (`check-value`), so it behaves as a tuple everywhere.
- **Readtable.** `nami-syntax` is a separate system whose only dependency is `named-readtables`. Its reader macros find `nami-patterns` symbols at read time, by package name.
- **Play from start.** `:from-start` shifts a player's pattern so that its beat 0 is the swap beat.

**Tech Stack:** SBCL 2.6.11, pinned in `lisp/patterns/sbcl-version`; Parachute; `named-readtables` (Quicklisp); the engine client `acousma`, read-only.

**Spec:**
- `docs/superpowers/specs/2026-12-11-nami-syntax-design.md` (approved 2026-12-11; copied here from `docs/specs/`);
- `docs/superpowers/specs/2026-12-05-patterns-design.md`, edited in Task 1.

## Global Constraints

- **Engine files are off limits; never edit them.** The off-limits files are:
  - `engine/`, `harness/`, `client/`, `lisp/src/`, `lisp/measure/`, `lisp/tests/`;
  - `lisp/acousma.asd`, `Makefile`, `tools/`;
  - `docs/spec.md` and `docs/roadmap.md`.

  Only reading them, and running `make engine client`, are allowed.
- **The client goes through one alias**, as in P1b: only `nami-play`'s `defpackage` nickname and its `.asd` line name `acousma`.
- **Pinned SBCL** 2.6.11 with Parachute. `test.sh` refuses any other.
- **The standard readtable is never modified.** Nothing in `nami-patterns`, `nami-play` or the engine depends on `nami-syntax`. Every operator and function works without the readtable.
- **Never weaken or skip a test.** When a test uses a removed name (`<>`, `p+`, `p-`, `p*`, `p/`), rewrite it with the new operator and keep its assertions and expected values.
- **Garbage target** still holds: ≤ 1300 / ≤ 950 bytes per event (`test.sh bench`).
- **Documentation** (standing rule):
  - every export has a docstring with an `Examples:` block that runs as a test;
  - `docs/reference/<system>.md` is generated (`test.sh docs`), never hand-edited, and CI checks it;
  - the README and the tutorial run as written.
- **Licence:** `:license "GPL-3.0-or-later"` in every `defsystem`.
- **Measured numbers:** never add an assertion on one without the user's approval.
- **Commits** end with a `Co-Authored-By` trailer naming the model.
- **No posting outside this repository.**

## Review Focus

1. **`nil` is not a list value.**
   - `nil` stays the empty fields map, or "no value", everywhere.
   - Only a non-empty list (a cons) becomes a tuple.
   - Tested in Task 3.
2. **`_` only inside braces.**
   - A `_` nested in a sub-form (`{(f _) 1}`) and a `_` outside braces are left alone.
   - `{}` and `#{}` are `silence`.
   - Tested in Task 5.
3. **Replacing a `:from-start` player.**
   - The new pattern's beat 0 is the actual swap beat, including when the scheduler has sent past the trial's boundary.
   - Seeded random values on a replay match the first play.
   - Tested in Task 6.
4. **Folding three or more arguments.** `(!+ a b c)` equals `(!+ (!+ a b) c)`, with each step keeping the operator's structure. Fewer than two arguments signal `pattern-error`. Tested in Task 2.
5. **Patterns inside `[ ]`.** `[(seq 1 2) 3]` is `(stack (seq 1 2) 3)`, not a tuple holding a pattern. In a mixed list each plain value is held for the cycle, and the result sounds the same as a chord of the plain values stacked with the pattern. Tested in Task 3.

---

### Task 1: Spec and roadmap edits

**Files:**
- Modify: `docs/superpowers/specs/2026-12-05-patterns-design.md`
- Modify: `docs/roadmap-patterns.md`
- Add: `docs/superpowers/specs/2026-12-11-nami-syntax-design.md` (already copied in; keep it verbatim)

- [ ] **Step 1: Patterns design.**
  - Replace `<>` with `!>` at lines 76 and 82 (the operator, unchanged in meaning) and at line 281.
  - At line 109, say the `!` operators (see the syntax design) are the three structure forms.
  - At line 290, the fixed names become `!>` and the other `!` operators.
- [ ] **Step 2: Add the two approved wordings** (Proposals A and B at the end of this plan, as approved):
  - A in "Live use", after the `play-pattern` paragraph;
  - B in "Rhythm inputs".
- [ ] **Step 3: Roadmap.**
  - Add a row before P2: `| **P1c. Syntax** | nami-syntax readtable ([ ], { }, #{ }, _), lists as chords and vectors as arrays, the ! operators (replacing <> and p+ p- p* p/), play-pattern :from-start, rhythm constructors with empty fields | No |`.
  - Set the order line to `P1 → P1b → P1c → P2 → S1 → P3 → P4 → S2 → S3 → P5`.
- [ ] **Step 4: Commit:** `docs: P1c spec edits and roadmap row`.

### Task 1b: Skip ahead after a stall

Added 2026-12-12 at the user's request, after the P1b final-review fixes. Proposal C was approved 2026-12-12.

**Files:**
- Modify: `lisp/patterns/play/scheduler.lisp` (`scheduler-step`), `lisp/patterns/play/api.lisp` (`late-count`, `reset-late-count`)
- Modify: `docs/superpowers/specs/2026-12-05-patterns-design.md` (Proposal C, in "Live use")
- Test: `lisp/patterns/play/tests/scheduler-tests.lisp`, or the file that holds the dropped-note tests
- Measure: `lisp/patterns/play/measure.lisp`, plus a `test.sh` mode

**Interfaces:**
- **`+stall-lookaheads+` = 4.** A step whose horizon is more than 4 × `*lookahead*` (0.8 s at the default 1/5) before its clock reading is a stall.
- **A stall step:**
  - sets the horizon to the beat at that reading, on the same transport (beat 0 doesn't move), and renders `[that beat, beat(now + lookahead))` as usual;
  - never queries `[old horizon, that beat)`;
  - adds the skipped span to the scheduler's stall totals: beats, and seconds through the transport;
  - logs one line through the scheduler's log, keyed `(:scheduler :stall)`: `stalled ~,1F s; skipped beats ~A–~A`;
  - counts no note in the skipped span as dropped or late;
  - still performs pending swaps whose swap beat is before the window's end, as now.
- **`late-count`** returns six values: the current four, then `STALLED-BEATS` (a rational) and `STALLED-SECONDS` (a real).
- **`reset-late-count`** zeroes both new values.

- [ ] **Step 1: Failing tests** (manual clock, recording backend, `(seq a b c d)` at the default tempo):
  - **A 0.5 s gap** (under the threshold) still renders the whole gap. Its notes are counted as now: late, or dropped by the existing rule. No stall is logged.
  - **A 10 s gap:**
    - The next step sends no note whose onset is before the step's now.
    - The first note sent is on the original beat grid; its beat is an integer multiple of the `seq`'s step from beat 0.
    - DROPPED doesn't change.
    - `STALLED-BEATS` equals the skipped span (20 beats at 120 bpm, minus the part of the horizon already sent).
    - `STALLED-SECONDS` equals that span in seconds.
    - Exactly one stall line is logged.
  - **Two stalls** sum their totals.
  - **`reset-late-count`** zeroes them.
  - **A pending replacement** whose swap beat falls in the skipped span has taken over after the stall step.
  - **The threshold boundary:**
    - a gap of exactly 4 lookaheads is not a stall;
    - one just over it is.
- [ ] **Step 2: Run:** FAIL.
- [ ] **Step 3: Implement.**
  - The stall check happens under the scheduler lock, where the horizon is read.
  - Update `scheduler-step`'s, `late-count`'s and `reset-late-count`'s docstrings and examples (`(0 0 0 NIL 0 0)`).
  - Add Proposal C to the patterns design.
- [ ] **Step 4: Measurement (report only, no assertion).**
  - `test.sh measure-stall` plays a generator pattern (`(pmap … (walk …))` or `rand-at`, whatever the generator suite uses for a stepped generator) on the counting backend at two densities: 16 notes/s, and 1000 notes/s (the `measure-gc` density). A generator's catch-up cost grows with the notes in the gap.
  - It advances a manual clock by 3600 s, then times the first `scheduler-step` and reports its seconds and bytes consed.
  - Run both densities on the Mac and on the Linux VM, and put all four results in the PR.
  - If a first window takes longer than one lookahead, list it in the PR as an open item, with the number and a suggestion for bounding it. Don't change the design.
- [ ] **Step 5: Run** all suites, `engine` and `docs`. Commit.

### Task 2: The `!` operators; remove `<>` and `p+`/`p-`/`p*`/`p/`

**Files:**
- Modify: `lisp/patterns/src/combine.lisp`, `lisp/patterns/src/package.lisp`
- Modify every user of the removed names: `src/random.lisp`, `src/transform.lisp` (docstrings), `tests/combine-tests.lisp`, `tests/transform-tests.lisp`, `bench/bench.lisp`, `docs/guides/getting-started.md`, `lisp/patterns/README.md`
- Regenerate: `docs/reference/nami-patterns.md`

**Interfaces:**
- Produces, all `(&rest patterns)`, needing at least 2 (fewer signal `pattern-error`), folding left to right:

  | Group | Structure | Values |
  |---|---|---|
  | `!>`, `!<` | left | fields merged; right wins / left wins |
  | `>!`, `<!` | right | right wins / left wins |
  | `!>!`, `!<!` | both | right wins / left wins |
  | `!+ +! !+!`, `!- -! !-!`, `!* *! !*!`, `!/ /! !/!`, `!% %! !%!` | left / right / both | `value-op` with `+ - * / mod` |

- Keeps `combine`, `merge-patterns`, `value-op`, `pmin`, `pmax`.
- Removes `<>`, `p+`, `p-`, `p*`, `p/` from the package.

- [ ] **Step 1: Write failing tests** in `combine-tests.lisp`, using `(seq 1 2)` and `(seq 10 20 30)` over [0, 4) as in `combine`'s docstring:
  - **Structure:**
    - `(!+ (seq 1 2) (seq 10 20 30))` gives `combine … :structure :left`'s events;
    - `+!` gives `:right`'s;
    - `!+!` gives `:both`'s.
  - **Merges:**
    - `(!> (fields :a 1) (fields :a 2))` → `#<FIELDS :A 2>`;
    - `(!< (fields :a 1) (fields :a 2))` → `#<FIELDS :A 1>`;
    - `>!` and `<!` take the right side's wholes;
    - `!>!` and `!<!` take the intersection.
  - **`!%`:** `(!% (seq 7 9) 4)` → `(3 1)`.
  - **Fold:** `(!+ 1 (seq 10 20) 100)` equals `(!+ (!+ 1 (seq 10 20)) 100)`, event for event.
  - **Arity:** `(!+ 1)` and `(!>)` signal `pattern-error`.
  - **Removal:** `(find-symbol "<>" :nami-patterns)` and `(find-symbol "P+" :nami-patterns)` are not external.
- [ ] **Step 2: Run** `lisp/patterns/test.sh`. Expected: FAIL; the new names are undefined.
- [ ] **Step 3: Implement.**
  - A macro defines each operator family from `(structure value-fn)`.
  - "Left wins" merges call `merge-values` with its arguments swapped.
  - Each operator gets a docstring with examples.
  - `merge-values`' error message suggests `structure-only` or `as-field` (see Task 4).
- [ ] **Step 4: Rewrite every use of the removed names.**
  - `(<> a b …)` → `(!> a b …)`.
  - `(p+ a b)` → `(!+! a b)`; `(p+ a b :structure :left)` → `(!+ a b)`; `:right` → `(+! a b)`; likewise for `-`, `*` and `/`.
  - Expected values stay as they are.
- [ ] **Step 5: Run** `lisp/patterns/test.sh`, `test.sh engine`, `test.sh bench` and `test.sh docs`. Expected: all pass and bench within target. Commit the regenerated reference.
- [ ] **Step 6: Commit:** `feat(patterns): ! operators replace <> and p+ p- p* p/`.

### Task 3: Lists expand, vectors don't

**Files:**
- Modify: `src/pattern.lisp` (`check-value`, `pure`, `to-pattern`, `pmap`), `src/values.lisp` (`fields`, `map-fields`), `src/rhythm.lisp`, `src/random.lisp` (callers of `check-value`)
- Modify: `play/notes.lisp` (`event-notes`' error for a vector field)
- Test: `tests/values-tests.lisp` or the nearest existing file; `play/tests/notes-tests.lisp`

**Interfaces:**
- **`check-value`** returns the normalised value:
  - a cons becomes `(apply #'tuple …)`, recursively for elements that are conses;
  - `nil`, vectors and all other values are returned as they are;
  - functions signal, as now.
  - Every caller uses its return value.
- **`to-pattern`** of a cons:
  - if any element is a pattern, `(apply #'stack (mapcar #'to-pattern list))`. A mixed list such as `[60 (seq 62 64)]` is therefore a `stack` in which each plain value is held for the cycle (`(pure 60)`). After `expand-tuples` this sounds the same as a chord of the plain values stacked with the pattern;
  - otherwise `(pure list)`, a tuple.
- **`fields`** and **`map-fields`** normalise their values the same way.

- [ ] **Step 1: Write failing tests:**
  - `(event-value (first (query (pure '(60 64 67)) 0 4)))` is `value=` to `(tuple 60 64 67)`;
  - `(fields :note '(60 64))` has a tuple `:note`;
  - `(mapcar #'event-value (query (expand-tuples (pure '(60 64))) 0 4))` → `(60 64)`;
  - `(pmap (lambda (v) (list v (+ v 7))) (seq 60 62))` gives tuples;
  - nested `'((60 64) 67)` gives a tuple holding a tuple;
  - `(pure nil)` keeps `nil`;
  - `(merge-patterns :left (fields :a 1) nil)` still treats `nil` as an empty map;
  - `(pure #(400 800))` keeps the vector, and `expand-tuples` leaves it whole;
  - `(to-pattern (list (seq 1 2) 3))` gives the same events as `(stack (seq 1 2) 3)`;
  - mixed list: `(to-pattern (list 60 (seq 62 64)))` over [0, 4) gives `60` with whole [0, 4) and `62` and `64` with wholes [0, 2) and [2, 4) (compare sorted by onset, then value). `(expand-tuples (to-pattern (list 60 64 (seq 62 65))))` gives the same onsets and values as `(stack (pure (tuple 60 64)) (seq 62 65))` after `expand-tuples`;
  - in `nami-play`, an event with `:freqs #(400 800)` signals `bad-event`. Its message names `:freqs`, says a vector is one array value, and says that synth parameters can't take arrays yet: array parameters arrive with engine plan 3b. Assert the message contains `:FREQS`, `array` and `3b`.
- [ ] **Step 2: Run:** FAIL.
- [ ] **Step 3: Implement** per Interfaces. Update `check-value`'s, `to-pattern`'s and `fields`' docstrings with a list example.
- [ ] **Step 4: Run** all suites, `bench` and `docs`. Expected: pass. Commit.

### Task 4: Rhythm constructors give empty fields

**Files:** `src/rhythm.lisp`, `tests/rhythm-tests.lisp`, and every test, docstring and guide example that expects `:X` from `euclid` or `rhythm-tree`.

**Interfaces:**
- `euclid`'s `:value` defaults to `(fields)`.
- `rhythm-tree` gains `&key length (value (fields))`.
- `steps` is unchanged.

- [ ] **Step 1: Failing tests:**
  - `(!> (euclid 3 8) (fields :freq 48))` gives three events of `#<FIELDS :FREQ 48>` at 0, 3/2 and 3;
  - the same with `rhythm-tree '(1 -1 2)`;
  - `(euclid 2 4 :value :hit)` still gives `:HIT`;
  - `(!> (steps "x _ x") (fields :freq 48))` signals `fields-error`, and its message contains `structure-only`.
- [ ] **Step 2: Run:** FAIL. **Step 3: Implement**, and update the expected `:X` values in existing tests and docstrings to `#<FIELDS>`. **Step 4: Run** all suites and `docs`. Commit.

### Task 5: The `nami-syntax` system

**Files:**
- Create: `lisp/patterns/nami-syntax.asd`, `lisp/patterns/syntax/package.lisp`, `lisp/patterns/syntax/syntax.lisp`, `lisp/patterns/syntax/tests/syntax-tests.lisp`
- Modify:
  - `lisp/patterns/ci-setup.sh`: add `:named-readtables` to the quickload;
  - `lisp/patterns/test.sh`: test `nami-syntax`, and load its `.asd`;
  - `lisp/patterns/tools/doc-tools.lisp`: readtable support;
  - `test.sh docs`: generate `docs/reference/nami-syntax.md`.

**Interfaces:**
- Package `nami-syntax`, exporting `syntax`: the named readtable, `(:merge :standard)`.
- **`[a b c]`** reads as `(cl:list a b c)`.
- **`{a b c}`** reads as `(nami-patterns:seq a b c)`, and **`#{a b c}`** as `(nami-patterns:cat a b c)`.
  - The symbols are found at read time with `(find-symbol "SEQ" "NAMI-PATTERNS")`.
  - If `nami-patterns` isn't loaded, a `reader-error` says to load it first.
  - A top-level element that is a symbol named `"_"` becomes `nami-patterns:silence`.
  - `{}` and `#{}` read as `silence`.
- **`]` and `}`** are terminating macro characters that signal on an unmatched closer, as `)` does.
- **Doc tools:**
  - `run-doc-examples` takes `:readtable`;
  - `run-guide-examples` honours a block's leading `(named-readtables:in-readtable …)` as it honours `in-package`, for that block and later ones.

- [ ] **Step 1: Failing tests** (read with `(let ((*readtable* (named-readtables:find-readtable 'nami-syntax:syntax))) (read-from-string …))`):
  - `"[1 2 3]"` → `(list 1 2 3)`;
  - `"{1 _ 3}"` → `(seq 1 silence 3)`;
  - `"#{1 2}"` → `(cat 1 2)`;
  - `"{(f _) 1}"` keeps the inner `_`;
  - `"{1 {2 3}}"` nests;
  - evaluating `{60 [64 67]}` and querying it over [0, 4) gives `60` then the tuple `64 67`;
  - `"]"` alone signals `reader-error`;
  - the standard readtable still reads `"[1]"` as the symbol `[1]`;
  - `nami-patterns.asd` and `nami-play.asd` don't mention `nami-syntax`.
- [ ] **Step 2: Run:** FAIL. **Step 3: Implement**, with docstrings and examples run through the new `:readtable` option. **Step 4: Run** all suites, `docs` and `bench`. Commit, including `docs/reference/nami-syntax.md`.

### Task 6: `play-pattern :from-start`

**Files:** `play/api.lisp`, `play/players.lisp`, `play/tests/players-tests.lisp`, `play/tests/engine-tests.lisp`

**Interfaces:**
- `(play-pattern name pattern &key (seed 0) (from-start :default))`.
- `:default` means T for a passage (a pattern whose meta has `:length`) and NIL otherwise.
- With T, the player plays `(shift swap-beat pattern)`, where `swap-beat` is the swap beat actually used, so the pattern's beat 0 falls there.
- The trial queries the same shifted pattern.

- [ ] **Step 1: Failing tests** (recording backend, manual clock):
  - with the scheduler already past beat 8, `(play-pattern 'p (passage (seq a b) 4))` plays `a` and `b` at the swap beat and the swap beat + 2, then nothing;
  - `:from-start nil` on the same passage plays nothing;
  - a cyclic `(seq a b)` with the default stays in phase with absolute beats;
  - `:from-start t` on it starts its cycle 0 at the swap;
  - replacing a `:from-start` player whose trial boundary was passed shifts by the later swap beat;
  - a seeded `(rand-at …)` pattern played twice from start gives the same values both times.
- [ ] **Step 2: Run:** FAIL. **Step 3: Implement**, and update `play-pattern`'s docstring with an example. **Step 4: Run** all suites, `engine` and `docs`. Commit.

### Task 7: README and tutorial

**Files:** `lisp/patterns/README.md`, `docs/guides/getting-started.md`

- [ ] **Step 1: README.** Use the `!` operators. Add a short section on `nami-syntax` (`in-readtable`, the four brackets, lists vs vectors).
- [ ] **Step 2: Tutorial.**
  - Rewrite the merge steps with `!>` and brackets, opting in with `(named-readtables:in-readtable nami-syntax:syntax)`.
  - Show a rhythm merged with values: `(!> (euclid 3 8) (fields …))`.
  - Show a passage played once with `play-pattern`.
  - Add editor notes: the readtable is picked up by SLIME and Sly from the `in-readtable` form; paredit and smartparens pair `{ }` and `[ ]`.
- [ ] **Step 3: Run** `test.sh engine` (the guide runner) and `test.sh docs`. Expected: pass. Commit.

### Task 8: Linux check, CI and PR

- [ ] **Step 1:** Run the Linux VM check: `make engine client`; `test.sh`, `engine`, `bench` and `docs`; then `git diff --exit-code docs/reference`.
- [ ] **Step 2:** Push to `upstream`; the `patterns` workflow goes green.
- [ ] **Step 3:** Open the PR. The body lists:
  - the removed names and what replaces them;
  - the approved spec wordings;
  - the roadmap row.

---

## Proposals for the user (spec wording, to approve before Task 1)

**A. Play from start** (patterns design, "Live use"):

> `play-pattern` takes `:from-start`. With `:from-start t`, the pattern's beat 0 is placed at the swap beat. A passage, or anything that begins at beat 0, then plays from its beginning whenever it is played, and its cycle and pass numbers (and so its seeded random choices) count from there. With `:from-start nil`, the pattern keeps absolute beats from the scheduler's start, so players stay in phase with each other. The default is `t` for a passage (a pattern with a length) and `nil` otherwise: a passage plays once from the swap and ends, and a cyclic pattern keeps its phase.

**B. Rhythm values** (patterns design, "Rhythm inputs"):

> The notes of `euclid` and `rhythm-tree` are empty fields maps by default (their `:value` key overrides it), so a rhythm takes its values from a merge: `(!> (euclid 3 8) (fields :freq 48))`. `steps` keeps its values (numbers and keywords), because a step string also writes values; `(structure-only (steps …))` makes it a pure rhythm. A merge given a value that is not a fields map signals `fields-error`, whose message suggests `structure-only` or `as-field`.

**C. Stalls** (patterns design, "Live use"; added 2026-12-12):

> If the scheduler finds itself more than four lookaheads behind its clock (0.8 s at the default lookahead of 1/5 s), as after the computer sleeps or a pattern function stops in the debugger, it skips ahead: it resumes from now on the same beat grid, so every player stays in phase, and it does not query the missed span. Every note in that span would be dropped anyway, since it is more than a lookahead late. It logs one line (`stalled X s; skipped beats A–B`) and adds the span, in beats and in seconds, to the stall totals of `late-count`; no note in it counts as late or dropped. Below the threshold, nothing is skipped, and the late and dropped counts stay exact. A generator still steps through the skipped beats when it is next queried, because its state depends on every step.
