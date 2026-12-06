# Nami patterns

Two Common Lisp systems for writing music as patterns. `nami-patterns` is a
library of patterns in the style of TidalCycles: a pattern is a function from a
span of time to the events in it, and time is exact (rationals, counted in
beats). `nami-play` plays those patterns on the Acousma audio engine, live or
offline to a WAV file.

```lisp
(mapcar #'event-value (query (every-n 2 #'rev (seq 1 2 3 4)) 0 8))
=> (4 3 2 1 1 2 3 4)
```

`seq` fits its steps into one cycle (4 beats), `every-n` reverses every second
cycle, and `query` returns the events between beats 0 and 8. `nami-patterns`
depends on nothing but SBCL and runs without the engine.

## Installation

The systems are not in Quicklisp. Clone the repository and build the engine
first; see the top-level `README.md` for the Odin and C toolchain it needs.

- SBCL 2.6.11 exactly. `lisp/patterns/test.sh` refuses any other version, and
  the version is pinned in `lisp/patterns/sbcl-version`.
- Quicklisp, with `cffi`, `bordeaux-threads` and `parachute` available.
- From the repository root, build the engine and the client library:

      make engine client

Then, in SBCL from the repository root:

```lisp no-run
(asdf:load-asd (merge-pathnames "lisp/acousma.asd" (uiop:getcwd)))
(asdf:load-asd (merge-pathnames "lisp/patterns/nami-patterns.asd" (uiop:getcwd)))
(asdf:load-asd (merge-pathnames "lisp/patterns/nami-play.asd" (uiop:getcwd)))
(ql:quickload :nami-play)
```

`nami-play` depends on `nami-patterns` and on `acousma`, the engine's Lisp
client. To use the patterns alone, load only `nami-patterns.asd` and
`(asdf:load-system :nami-patterns)`.

## Usage

Patterns are built from values, `fields` maps and combinators, and queried for
events:

```lisp
(mapcar #'event-part-start (query (euclid 3 8) 0 4))
=> (0 3/2 3)
```

To play, boot the engine, define a synth, and give `play-pattern` a name and a
pattern whose values are `fields` maps with an `:instrument`. The getting
started guide walks through this, and through `render-pattern` for offline
renders.

## Tests

From the repository root:

    lisp/patterns/test.sh            # nami-patterns and nami-play, no engine
    lisp/patterns/test.sh engine     # tests that boot the engine
    lisp/patterns/test.sh docs       # regenerate docs/reference

## Documentation

- [Getting started](../../docs/guides/getting-started.md): play a pattern, change it while it plays, stop it and render it to a file.
- [nami-patterns reference](../../docs/reference/nami-patterns.md)
- [nami-play reference](../../docs/reference/nami-play.md)

## Status

Early. `nami-play` plays at a fixed tempo with a 4-beat cycle and numeric field
values only; the API will change as timelines and scales arrive.

## License

GPL-3.0-or-later. See [LICENSE](../../LICENSE).
