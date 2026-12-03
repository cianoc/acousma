# Acousma

A Common Lisp front end for an audio engine written in Odin. The engine runs as
a separate process; Lisp starts it, defines synths with `defsynth`, and talks to
it through shared-memory rings.

## Prerequisites

- Odin `dev-2026-12` (see `tools/odin-version`).
- SBCL.
- Quicklisp, with these libraries available: `cffi` and `bordeaux-threads`
  (needed by `acousma`), and `parachute` (needed only by the tests).
  `ironclad` is not used.
- Real-time audio works on macOS arm64 only. On Linux only the `:null`
  (offline) driver is supported for now.

## Build and test

    make                 # builds the engine and the client library into build/
    make test            # engine and Lisp tests; opens no audio device
    make test-realtime   # plays a one-second tone through the speakers (macOS)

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
