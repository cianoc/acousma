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
  (needed by `acousma`), and `parachute` (needed only by the tests).
  `ironclad` is not used.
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

    make                 # builds the engine and the client library into build/
    make test            # engine and Lisp tests; opens no audio device
    make test-realtime   # plays a one-second tone through the speakers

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
`:driver :null` to open no audio device.
