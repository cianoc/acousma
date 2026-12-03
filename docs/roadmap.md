# Acousma roadmap

Each plan is written with superpowers:writing-plans only after the previous plan is merged, so it builds on what implementation found. Each plan is finished on macOS, then checked on Linux.

| # | Plan | Ends with |
|---|---|---|
| 1 | Walking skeleton | defsynth → Odin library → engine process → sample-accurate playback in real time and offline, checked against a Lisp reference and a golden file |
| 2 | Test harness and first ugens | The Odin harness, Lisp test framework (Parachute) with contract tests, test signals, core measurements, a first set of ugens |
| 3 | Language depth | Per-sample regions, rate inference, fusion, SIMD across channels, loops, numeric types, typed parameters, lifecycle, silence detection, three-phase init, slabs and TLSF allocator, buses and buffers, taps |
| 4 | Multi-rate and delay compensation | Oversample, undersample, frame domain and stft, spectral buses, latency inside synths, then the bus graph and latency budget between nodes |
| 5 | Time | Clocks, tempo and meter maps, clock mirror, transport, demand streams, beat triggers, spawning, voice management and pools, tuning |
| 6 | Sequencing | step-seq node and sequence buffers, Lisp pattern library |
| 7 | Samples and wavetables | Loaders, streaming, sample maps, band-limited playback, wavetables with mipmaps |
| 8 | Parallel groups | Task DAG, per-worker accumulation, cost-aware packing |
| 9 | Integration | MIDI, OSC gateway, crash recovery, Faust import, native ugens with background jobs, Rubber Band |
| 10 | Plugin hosting | CLAP, then VST3 |
