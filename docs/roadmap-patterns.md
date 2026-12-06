# Roadmap: Nami patterns

Nami is a Common Lisp library of patterns, functions of exact time in the style of TidalCycles, living under `lisp/patterns/` and licensed GPL-3.0-or-later. The design is `docs/superpowers/specs/2026-12-05-patterns-design.md`. The track is built in five plans, on branches `patterns-p1-…` to `patterns-p5-…`, one pull request per plan. Each plan is written after the previous one has merged.

| Plan | Contents | Needs the engine? |
|---|---|---|
| **P1. Core** (done) | Rational time, spans, events with whole/part, `<>`, query patterns, structure operators, time combinators, tuples, rhythm inputs (step strings, trees, Euclid), generators with seeding and checkpoints, the garbage benchmark | No |
| **P2. Pitch, harmony and timelines** | Port and extend `music-scales` (exact ratios, Scala, subsets, frequency → note), pitch types, chords, timelines as lanes (built-in and user lanes; held, ramped, computed and patterned values; the suggested standard lanes) with meter (including additive groupings and talas with nadai), tempo, swing, harmony, loops and queries, cycle choice, alignment operators (`land-on`, eduppu offsets, tihai and korvai), mini-notation | No |
| **P3. Scores, MIDI files, interim sound** | Neutral score, SMF writer, interim engine renderer in seconds (live and offline), named players | Uses the current client only |
| **P4. Notation** | Notation model, quantiser, MusicXML and LilyPond writers with microtonal accidentals | No |
| **P5. Engine integration** | After engine plan 5: timelines on engine clocks with loop regions, beat scheduling, step-sequencer interplay, live MIDI when available | Yes |

P1's plan is `docs/superpowers/plans/2026-12-05-patterns-p1-core.md`. P1 also takes Tidal's transformations and signals, beyond the core listed in its row.
