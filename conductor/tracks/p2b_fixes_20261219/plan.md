# Plan: P2b-fixes

## Phase 1: Important fixes
- [ ] Task 1: `swing-by` (constant amount) and `with-swing` whole warping across meter/swing changes
- [ ] Task 2: Derived timeline `timeline-set` `:meter`/`:tempo` inheritance & `convert-position`

## Phase 2: Minor fixes & tidy-ups
- [ ] Task 3: Minor #3–#6 (`with-timeline` explicit outer cycle, straight swing gaps, `:pattern` lane seed/salt, `resolve-pitch-at` `timeline-error`)
- [ ] Task 4: Tidy-ups #7–#13 (`snapshot-with-lanes`, lock-free timeline `id`, `eql`, exported `mode-root-note`, `with-cycle` arg order + spec amendment, `workflow.md` variable, single `tools/sbcl-version`, regenerate reference docs)

## Phase 3: Verification & PR Gate
- [ ] Task 5: Full macOS suite (`test.sh`, `test.sh docs`, `test.sh bench`, `test.sh engine`), `nami-linux` VM check, push & open PR
