Step	Status	What gets built	What you can do afterwards
1. Walking skeleton	Done	Engine process, Lisp client, compiler, real-time and offline playback	Play a test synth from the REPL
2. Test harness, first ugens	Done	Measurement and test framework, first oscillators and filters, Linux real-time	Simple synths at exact times; no envelopes yet
3a. Compiler core	In progress (paused at a checkpoint)	Parallel and batched builds, CI, if and expressions, rate classes, multichannel expansion, z1/fb, fused and SIMD code, your own ugens with defugen	Real sound design with your own ugens
3b. Language types	Planned	Typed parameters, ranges, loops, delays, integer maths, band-limited oscillators	Clean oscillators, delays, bit-level synthesis
3c. Runtime	Planned	Envelopes and release, NaN protection, groups, buses, buffers, recording, value channels	First usable as an instrument
3d. Proxies	Planned	Crossfading replacement of playing synths	Comfortable live coding
3e. Engine hardening	Planned	Debug builds, memory locking, engine-status, logging, pause/run	Robustness and diagnostics
4. Multi-rate, delay compensation	Planned	Oversampling, spectral (FFT) processing, latency compensation, the resampler export	Alias-free distortion, spectral effects
5. Time	Planned	Clocks, tempo, beats and bars, transport, loop regions (new, from the pattern design), demand streams, spawning, voices, tuning	Rhythmic music in beats and bars
7. Samples and wavetables	Planned	Sample loading and streaming, sample maps, wavetables	Sampling and wavetable synthesis
6. Step sequencers	Planned (moved after 7)	The step-seq node and sequence buffers. The Lisp pattern library is no longer here: it's the pattern track's job	Hardware-style sequencing in the engine
8. Parallel groups	Planned	Multi-core processing	Larger patches
Native ugens and Faust	Planned (moved from 9b)	Wrapping C/C++ code as ugens, Faust import	The Faust libraries
Ugen library expansion	To be designed	Ugens from SuperCollider extensions, Csound, Pd, Max and Faust, tested against the originals	A large ugen library
9a. Clients and resilience	Lower priority	Multiple clients, OSC, crash recovery, device-loss handling	Control from other programs
9b. MIDI and the rest	Lower priority	MIDI in and out, time-stretching	Keyboards and controllers
10. Plugin hosting	Lower priority	CLAP, then VST3	Your plugins inside synths
11. Windows and release	Lower priority	Windows, one release image per platform	Handing it to others

Alongside it, the pattern session's track (pure Lisp):

Step	What it builds	Needs the engine?
P1	Pattern core: time, events, Tidal-style operators, rhythms, generators	No (in progress)
P2	Pitch and scales, harmony, timelines with lanes, talas, the mini-notation	No
S1	Sound editing: versions, regions, editing, mastering basics, stretch and pitch	No (listening through the engine after 3c)
P3	MIDI files, interim sound through today's client	Current client only
P4	Notation: MusicXML and LilyPond	No
S2	Spectral sound processing	No
S3	Wavesets, granular, radical reshaping	Partly (granular through the engine)
P5	Patterns on engine clocks and loops	Yes, after engine plan 5
