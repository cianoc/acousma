# Acousma

A Common Lisp front end for an audio engine written in Odin. The engine runs as
a separate process; Lisp starts it, defines synths with `defsynth`, and talks to
it through shared-memory rings.

## Prerequisites

- Odin `dev-2026-12` (see `tools/odin-version`).
- A C compiler (`cc`) and `ar`: `make` compiles `engine/driver/ma_info.c`, the
  small helper through which the engine reads miniaudio's structs.
- SBCL.
- Quicklisp, with these libraries available: `cffi` and `bordeaux-threads`
  (needed by `acousma`), and `parachute` (needed by the tests and, at run
  time, by `acousma/measure`, whose `deftest-ugen` and contract tests are
  Parachute tests). `ironclad` is not used.
- Real-time audio (the `:miniaudio` driver) works on macOS arm64 and on
  Linux, where miniaudio picks PulseAudio, ALSA or JACK. On Linux `make`
  first builds Odin's `vendor/miniaudio` static library (`make miniaudio-lib`),
  which Odin ships prebuilt only for macOS and Windows.

### Linux prerequisites

Checked on Ubuntu 24.04 (arm64) with `tools/linux-check.sh`:

- clang and make; `libzstd-dev` (to build SBCL 2.6 from source); PulseAudio
  (`pulseaudio`, `pulseaudio-utils`) for the headless real-time check.
- SBCL 2.6.x, built from source: Ubuntu's SBCL 2.2.9 lacks functions the client
  uses.
- Odin `dev-2026-12` for linux-arm64 or linux-amd64.

## Build and test

    make                 # builds into build/: the engine, the client library,
                         # the offline harness (libacousma_harness) and the
                         # miniaudio helper libacousma_ma_info.a (cc and ar)
    make test            # engine and Lisp tests; opens no audio device
    make test-realtime   # plays a one-second tone through the speakers
    make test-loopback   # latency through a loopback device (macOS, BlackHole 2ch:
                         # `brew install blackhole-2ch`); opens audio devices
    make bench-build     # best-of-5 clean build times of synthdef libraries

On Linux, `tools/linux-check.sh` runs `make && make test`, starts PulseAudio
with a null sink (`acousma_null`) and runs `make test-realtime` against it, so
it needs no sound card; it prints `LINUX CHECK PASSED` or the failing step.

## Quickstart

From the repository root, in an SBCL REPL:

    (asdf:load-asd (merge-pathnames "lisp/acousma.asd" (uiop:getcwd)))
    (asdf:load-system :acousma)
    (acousma:defsynth test-tone ((freq 220) (cutoff 1000) (q 0.707) (amp 0.25))
      (out 0 (list (* amp (lpf (saw freq) cutoff q)) (* amp (lpf (saw freq) cutoff q)))))
    (acousma:boot)
    (acousma:play 'test-tone :args '(:freq 330))   ; you should hear a tone
    (sleep 2)
    (acousma:quit)

`boot` uses the real-time `:miniaudio` driver by default; pass
`:driver :null` to open no audio device. `(acousma:boot :device "BlackHole")`
picks the playback device by a case-insensitive match on its name (a name
equal to it, else the one name containing it); the engine's own flag is
`build/acousma-engine --driver miniaudio --device NAME`. If the name matches
no device, or several, the engine's message lists the device names.

## Measuring ugens

The system `acousma/measure` runs synthdef libraries offline through the
harness (`build/libacousma_harness`, built by `make`), with no engine process
and no audio device, and measures them: frequency response, THD, THD+N,
alias energy, latency, cost. It also defines `deftest-ugen` and the contract
tests generated from ugen metadata (as Parachute tests, so it needs
`parachute`). From the repository root:

    (asdf:load-asd (merge-pathnames "lisp/acousma.asd" (uiop:getcwd)))
    (asdf:load-system :acousma/measure)
    (let ((r (acousma/measure:measure-response '(lpf :freq 1000 :q 0.707d0))))
      (acousma/measure:magnitude-at r 1000))   ; about -3.01 dB

The package has no global nickname; give it a package-local one, e.g.
`(:local-nicknames (#:am #:acousma/measure))`. `(asdf:test-system
:acousma/measure)` runs its tests and the contract tests.
