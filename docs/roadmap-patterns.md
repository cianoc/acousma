# Roadmap: Nami patterns and sound

Nami is a Common Lisp library of patterns, functions of exact time in the style of TidalCycles. It lives under `lisp/patterns/` and is licensed GPL-3.0-or-later. Beside it is a sound library, `nami-sound` in `lisp/sound/`.

- The pattern design is `docs/superpowers/specs/2026-12-05-patterns-design.md`.
- The sound design is `docs/superpowers/specs/2026-12-05-sound-design.md`.

Each plan has its own branch (`patterns-p1-…`, `patterns-p1b-…`, and so on) and one pull request. A plan is written after the previous one has merged. Pattern and sound plans take turns with the engine plans on one track; the full order, with dates, is in `roadmap.md` at the repository root. The pattern and sound plans run in this order: P1 → P1b → P1c → P2a → P2b → P2c → P5 → S1 → S2 → S3 → P5b → P3 → P4.

| Plan | Contents | Needs the engine? |
|---|---|---|
| **P1. Core** (done) | Rational time, spans, events with whole/part, `<>`, query patterns, structure operators, time combinators, tuples, rhythm inputs (step strings, trees, Euclid), generators with seeding and checkpoints, the garbage benchmark | No |
| **P1b. Minimal player** (done) | Named players with trial redefinition, fixed tempo with a 4-beat cycle, a lookahead scheduler sending timed play/free through the current client, late-event count, stop, offline render to WAV. Documentation of everything exported so far: docstrings with examples that run as tests, generated reference docs, a README and a getting-started tutorial. Measurements of GC pauses under dense playback and of memory over a long run | Uses the current client only |
| **P1c. Syntax** (done) | `nami-syntax` readtable (`[ ]`, `{ }`, `#{ }`, `_`), lists as chords and vectors as arrays, the `!` operators (replacing `<>` and `p+ p- p* p/`), `play-pattern :from-start`, rhythm constructors with empty fields | No |
| **P2a. Scales and pitch** | `nami-scales`: port and extend `music-scales` (exact ratios, Scala, subsets, frequency → note), pitch types, chords, the engine key table; the player resolves pitches against an interim `:pitch-env` | Uses the current client only |
| **P2b. Timelines** ([decisions](superpowers/specs/2026-12-15-p2b-decisions.md)) | Timelines as lanes (built-in and user lanes; held, ramped, computed and patterned values; the suggested standard lanes) with meter (including additive groupings and talas with nadai), tempo, swing, harmony, loops and queries, cycle choice | No |
| **P2c. Alignment, bracket modifiers and playback** | Alignment operators (`land-on`, eduppu offsets, tihai and korvai); modifiers inside `{ }` and `#{ }` (`*`, `/`, `@`, `?`, `(k n)`, `!`; see the syntax design's amendment) in place of mini-notation strings; then the player extended to timelines, lanes and swing, live and offline (moved from P3). **Timeline garbage note (from P2b):** `measure-timeline` is `3198.6` bytes/event (asserted `<= 3600`) vs `1059.1` no-timeline baseline (`+1069.2` from `:cycle :bar` bar-cycle math, `+371.9` from lane lookups, compounding when both are active); P2c lever is caching bar-boundary lookups and reducing consing in `bar-index->beat`, `snap-beat->bar-info` and `lane-at` (and checking the `1225` bytes/event target against the `1059` baseline measured here). **P2c follow-ups (from P2b review):** (1) `sample-pattern-at` (`lanes.lisp`) calls `%query` directly, so outside a query a `:pattern` lane containing `with-timeline` on another timeline still takes a new snapshot per subquery; (2) store timeline ID on the `timeline` handle so `query-timeline-snapshot` avoids locking just to read the ID, and avoid consing a new list in `effective-meter-segments` on every call for derived timelines; (3) `evict-stale-timeline-runs` will thrash once players hold snapshots of different versions of the same timeline (each evicting the other's run every window); (4) store lane and loop entries as written (bar or beat) after writing a spec amendment first | Uses the current client only |
| **P5. Patterns on engine clocks** | After engine plans 5 (time) and 5b (MIDI input): timelines on engine clocks with loop regions, sample-accurate beat scheduling, live MIDI input | Yes |
| **S1. Sound: editing, envelopes, mastering basics** | `nami-sound` in `lisp/sound/`: versions and evaluation, named sounds, selections and regions, I/O, editing, channels, levels, loudness, limiter, dither, sample-rate conversion with engine plan 4's resampler, length and pitch changes (good and bad methods; Rubber Band bound directly for offline stretching), envelopes, analysis, auditioning, stream processes through the harness | Offline render, the harness and plan 4's resampler |
| **S2. Sound: spectral** | Spectral analysis objects; analysis and resynthesis, blur, freeze, time-stretch (phase vocoder, Paulstretch- and NessStretch-style), morph and cross-synthesis, spectral averaging, tracing, spectral transposition and pitch, spectral filtering and editing | Extra window functions proposed to the engine track |
| **S3. Sound: wavesets, granular, radical** | Wavesets (repeat, omit, interleave, reshape, substitute), granular (brassage, wrappage, texture), radical reshaping (shred, scrub, partial reversal) | Engine voice pools through offline render where they fit |
| **P5b. Step-sequencer interplay** | After engine plan 6: patterns driving and reading engine step sequencers | Yes |
| **P3. Scores and MIDI files** | Neutral score, Standard MIDI File writer | No |
| **P4. Notation** | Notation model, quantiser, MusicXML and LilyPond writers with microtonal accidentals. Notation draws only from note starts (events whose whole starts inside the part), never from leftover pieces of a note, which carry a value since P1 | No |

P1's plan is `docs/superpowers/plans/2026-12-05-patterns-p1-core.md`. P1 also took Tidal's transformations and signals, beyond the core listed in its row.

**Documentation, every plan from P1b on:**
- Every exported symbol has a docstring giving what it does, its arguments and its return value, with at least one example.
- Reference docs in `docs/reference/<system>.md` are generated from the docstrings by a checked-in script. CI fails if a generated file is out of date.
- Examples in docstrings and guides run as tests.
- Guides go in `docs/guides/`.
