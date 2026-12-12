# Roadmap: Nami patterns and sound

Nami is a Common Lisp library of patterns, functions of exact time in the style of TidalCycles. It lives under `lisp/patterns/` and is licensed GPL-3.0-or-later. Beside it is a sound library, `nami-sound` in `lisp/sound/`.

- The pattern design is `docs/superpowers/specs/2026-12-05-patterns-design.md`.
- The sound design is `docs/superpowers/specs/2026-12-05-sound-design.md`.

Each plan has its own branch (`patterns-p1-…`, `patterns-p1b-…`, and so on) and one pull request. A plan is written after the previous one has merged. The plans run in this order: P1 → P1b → P1c → P2a → P2b → P2c → S1 → P3 → P4 → S2 → S3 → P5.

| Plan | Contents | Needs the engine? |
|---|---|---|
| **P1. Core** (done) | Rational time, spans, events with whole/part, `<>`, query patterns, structure operators, time combinators, tuples, rhythm inputs (step strings, trees, Euclid), generators with seeding and checkpoints, the garbage benchmark | No |
| **P1b. Minimal player** (done) | Named players with trial redefinition, fixed tempo with a 4-beat cycle, a lookahead scheduler sending timed play/free through the current client, late-event count, stop, offline render to WAV. Documentation of everything exported so far: docstrings with examples that run as tests, generated reference docs, a README and a getting-started tutorial. Measurements of GC pauses under dense playback and of memory over a long run | Uses the current client only |
| **P1c. Syntax** (done) | `nami-syntax` readtable (`[ ]`, `{ }`, `#{ }`, `_`), lists as chords and vectors as arrays, the `!` operators (replacing `<>` and `p+ p- p* p/`), `play-pattern :from-start`, rhythm constructors with empty fields | No |
| **P2a. Scales and pitch** | Port and extend `music-scales` (exact ratios, Scala, subsets, frequency → note), pitch types, chords | No |
| **P2b. Timelines** | Timelines as lanes (built-in and user lanes; held, ramped, computed and patterned values; the suggested standard lanes) with meter (including additive groupings and talas with nadai), tempo, swing, harmony, loops and queries, cycle choice | No |
| **P2c. Alignment and bracket modifiers** | Alignment operators (`land-on`, eduppu offsets, tihai and korvai); modifiers inside `{ }` and `#{ }` (`*`, `/`, `@`, `?`, `(k,n)`, `!`; see the syntax design's amendment) in place of mini-notation strings | No |
| **S1. Sound: editing, envelopes, mastering basics** | `nami-sound` in `lisp/sound/`: versions and evaluation, named sounds, selections and regions, I/O, editing, channels, levels, loudness, limiter, dither, sample-rate conversion (interim), length and pitch changes (good and bad methods), envelopes, analysis, auditioning (external player; engine when 3c exists), stream processes through the harness | Offline render and the harness; engine playback once plan 3c exists |
| **P3. Scores, MIDI files, interim sound** | Neutral score, SMF writer, the interim engine renderer extended to timelines, lanes and swing (live and offline); named players extended from P1b | Uses the current client only |
| **P4. Notation** | Notation model, quantiser, MusicXML and LilyPond writers with microtonal accidentals. Notation draws only from note starts (events whose whole starts inside the part), never from leftover pieces of a note, which carry a value since P1 | No |
| **S2. Sound: spectral** | Spectral analysis objects; analysis and resynthesis, blur, freeze, time-stretch (phase vocoder, Paulstretch- and NessStretch-style), morph and cross-synthesis, spectral averaging, tracing, spectral transposition and pitch, spectral filtering and editing | Extra window functions proposed to the engine track |
| **S3. Sound: wavesets, granular, radical** | Wavesets (repeat, omit, interleave, reshape, substitute), granular (brassage, wrappage, texture), radical reshaping (shred, scrub, partial reversal) | Engine voice pools through offline render where they fit |
| **P5. Engine integration** | After engine plan 5: timelines on engine clocks with loop regions, beat scheduling, step-sequencer interplay, live MIDI when available | Yes |

P1's plan is `docs/superpowers/plans/2026-12-05-patterns-p1-core.md`. P1 also took Tidal's transformations and signals, beyond the core listed in its row.

**Documentation, every plan from P1b on:**
- Every exported symbol has a docstring giving what it does, its arguments and its return value, with at least one example.
- Reference docs in `docs/reference/<system>.md` are generated from the docstrings by a checked-in script. CI fails if a generated file is out of date.
- Examples in docstrings and guides run as tests.
- Guides go in `docs/guides/`.
