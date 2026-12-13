# Nami timeline

One plan at a time, in priority order: engine (Server) and pattern or sound (Client) plans take turns on a single track.

Dates are estimates from progress so far (2026-12-12): a medium engine plan has taken about 5 days with review, a large one more. They assume steady work through the holidays and that usage limits don't stall work for long.

| Type | ID | Step | Description | Outcome | Expected |
| --- | --- | --- | --- | --- | --- |
| Server | — | Housekeeping | Licence in spec and `.asd` files, spec pointer to the patterns design, roadmap updates (Light tier) | Docs match the plan | Dec 13 |
| Server | 3b | Language types | Typed and array parameters, integer maths, ranges, loops, delays, local feedback; engine-client docs, README and guide | Delays, bit-level synthesis, a documented client | Dec 19 |
| Server | 3b2 | Language types, part 2 | Time values, seeded random ugens, stability checks, vectors and matrices with `solve-newton`, band-limited oscillators, aliasing, intermodulation and zipper measurements | Clean oscillators, physical models | Dec 24 |
| Server | 3c | Runtime | Envelopes, release, NaN protection, groups, buses, buffers, recording, value channels | First usable as an instrument | Dec 31 |
| Client | P2a | Scales and pitch | `nami-scales`: tunings, scales, modes, Scala, pitch types, chords | Notes by name, degree and ratio | Jan 4 |
| Client | P2b | Timelines | Lanes, meter with groupings and talas, tempo, swing, harmony, loops and position queries | Harmony and form over time | Jan 12 |
| Client | P2c | Alignment and playback | Alignment operators (`land-on`, tihai, korvai); the player extended to timelines, lanes and swing, live and offline (moved from P3) | Hear everything P2 adds | Jan 17 |
| Server | 3d | Proxies | Crossfading replacement of playing synths | Comfortable live coding | Jan 21 |
| Server | 3e | Engine hardening | Debug builds, memory locking, the rest of `engine-status`, logging, pause/run | Safer live performance, diagnostics | Jan 26 |
| Server | 4 | Multi-rate and delay compensation | Oversampling, spectral (FFT) processing, latency compensation, the resampler export | Alias-free distortion, spectral effects | Feb 7 |
| Server | 5 | Time | Clocks, tempo, beats and bars, transport, loop regions, demand streams, spawning, voices, tuning | Rhythmic music in beats and bars; server sequencing | Feb 19 |
| Server | 5b | MIDI input | MIDI in (libremidi, UMP, MPE), timestamped on the engine clocks | Play from a keyboard and controllers | Feb 24 |
| Client | P5 | Patterns on engine clocks | Timelines on engine clocks with loop regions, sample-accurate beat scheduling, live MIDI input | Full integration of patterns and engine | Mar 3 |
| Server | 7 | Samples and wavetables | Sample loading and streaming, sample maps, wavetables | Sampling and wavetable synthesis | Mar 11 |
| Server | 8 | Parallel groups | Multi-core processing | Larger patches, better performance | Mar 20 |
| Server | 8b | Native ugens and Faust | Wrapping C/C++ code as ugens, Faust import | More functionality | Mar 28 |
| Server | 9a | Clients and resilience | Multiple clients, OSC, crash recovery, device-loss handling | External controllers over OSC | Apr 6 |
| Server | 8c | Ugen library | Ugens from SuperCollider extensions, Csound, Pd, Max and Faust, tested against the originals (design to be written before it starts) | A large ugen library | Apr 20 |
| Client | S1 | Sound: editing and mastering | Versions, regions, editing, mastering basics, sample-rate conversion with plan 4's resampler, stretch and pitch (Rubber Band bound directly for offline use) | Offline audio manipulation | Apr 28 |
| Client | S2 | Sound: spectral | Spectral analysis and resynthesis, blur, freeze, stretch, morph (CDP-style) | Spectral sound manipulation | May 6 |
| Client | S3 | Sound: wavesets, granular, radical | Wavesets, granular, radical reshaping (CDP-style) | More offline manipulation | May 15 |
| Server | 9b2 | Real-time sound stretching | Rubber Band as a real-time ugen (shares S1's binding) | Live stretching and pitch shifting | May 18 |
| Server | 6 | Step sequencing | Step-seq node, sequence and event buffers, MIDI file playback in the engine | Hardware-style sequencing | May 24 |
| Client | P5b | Step-sequencer interplay | Patterns driving and reading engine step sequencers | Patterns and sequencers together | May 27 |
| Server | 9b | MIDI output | MIDI out, MIDI clock output, MIDI and OSC ugens | Drive external gear | May 31 |
| Client | P3 | Scores and MIDI files | Neutral score, Standard MIDI File writer | MIDI files from patterns | Jun 5 |
| Client | P4 | Notation | Notation model, quantiser, MusicXML and LilyPond | Scores from patterns | Jun 14 |
| Server | 10 | Plugin hosting | CLAP, then VST3 | Plugins inside Nami | Jun 27 |
| Server | 11 | Windows and release | WASAPI, then ASIO; release images per platform | Release | Jul 14 |

## Changes from the previous draft

- **Realistic durations:** about 5 days for a medium plan, 9–14 for a large one, instead of one week each. This moves the release from June 30 to about July 14.
- **P2 split into P2a, P2b and P2c**, as the pattern session proposed; extending the player to timelines, lanes and swing moved from P3 into P2c, so P2's features can be heard as soon as they exist. P3 keeps the neutral score and MIDI files.
- **MIDI:** input moves forward to 5b, straight after plan 5; output stays late in 9b.
- **P5 split:** P5 follows plan 5 and 5b; step-sequencer interplay becomes P5b, after plan 6.
- **S1:** binds Rubber Band itself for offline stretching (9b2 adds only the real-time ugen) and uses plan 4's resampler, so no interim resampler is built.
- **IDs:** native ugens and Faust are 8b, the ugen library 8c.
- **3b split** (2026-12-12): plan 3b's second half becomes 3b2, right after it. Later dates are not yet moved to make room.
