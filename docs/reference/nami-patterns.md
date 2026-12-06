# nami-patterns

Nami patterns: TidalCycles-style functions of exact time.

## Functions

### <>

`(&rest ps)`

The patterns PS merged as fields with the structure of the first: events
of the first pattern are fragmented where later ones change, and later fields
win.

### almost-always

`(fn p &key (salt 0) repeat-each-pass)`

FN applied to each event with probability 9/10.

### almost-never

`(fn p &key (salt 0) repeat-each-pass)`

FN applied to each event with probability 1/10.

### as-field

`(key p)`

P with each value v replaced by (fields KEY v).

### bind

`(p fn &key (mode :inner))`

The events of P with each value v replaced by the events of the pattern
(FN v) (a plain value is (pure v); a function signals fields-error), joined as
in Tidal. MODE says whose wholes the result has:
  :inner   the inner patterns' (innerJoin);
  :outer   the outer events' (outerJoin); the inner pattern is sampled at the
           start of each outer whole;
  :squeeze each inner pattern's cycle is compressed into its outer event's
           whole (squeezeJoin);
  :mix     the intersection of the outer and inner wholes (unwrap).

### cat

`(&rest ps)`

The patterns PS one per cycle, in turn (Tidal's slowcat). In cycle n, child
i = n mod k plays its cycle m = floor((n - i) / k), shifted so that its cycle
m lands on cycle n.

### check-time

`(x)`

Return X when it is an exact rational, else signal time-not-rational.

### choose

`(list &key (salt 0) repeat-each-pass)`

A continuous pattern choosing at random among the values of LIST.

### chunk

`(n fn p)`

In cycle c, FN applied to the (mod c N)-th of N equal parts of P, chosen by
whole start. N is a positive integer.

### combine

`(fn a b &key (structure :both))`

A pattern of the events of A and B joined by (FN va vb). STRUCTURE says
whose wholes the result has, as in Tidal: :left (A's, one event per overlap
with B), :right (B's), or :both (the intersection of the two).

### context-cycle

`(sb-kernel:instance)`

The context's cycle length in beats (a positive rational), or :free.

### context-loop

`(sb-kernel:instance)`

The context's loop region, nil or a cons (start . end) of beats.

### context-pass

`(sb-kernel:instance)`

The context's pass number, an integer >= 0.

### context-seed

`(sb-kernel:instance)`

The context's random seed, an integer.

### context-with

`(ctx &key (cycle (context-cycle ctx)) (seed (context-seed ctx)) (pass (context-pass ctx)) (loop (context-loop ctx)))`

A copy of CTX with the given slots changed.

### counter

`(structure &key (from 0) (by 1) (region-start 0) (salt 0) repeat-each-pass)`

Counts the onsets of STRUCTURE: FROM, FROM + BY, ...

### cycle-end

`(ctx n)`

The end, in beats, of cycle N, an integer.

### cycle-number

`nil`

One event per cycle whose value is the cycle's integer number.

### cycle-of

`(ctx time)`

The integer index of the cycle containing TIME.

### cycle-start

`(ctx n)`

The start, in beats, of cycle N, an integer.

### degrade-by

`(x p &key (salt 0) repeat-each-pass)`

The events of P whose random value is at least X: each event is dropped
with probability X.

### euclid

`(k n &key (rotate 0) (value :x))`

K notes spread as evenly as possible over N equal steps per cycle (Tidal's
Bjorklund), each note one step long. ROTATE r starts the sequence at step r.
A negative K gives the complement of (euclid |K| N). K = 0 is silence.

### event-onset-p

`(e)`

True when E has a whole and the whole starts where the part does.

### event-part-end

`(sb-kernel:instance)`

The end of the event's part, a rational.

### event-part-start

`(sb-kernel:instance)`

The start of the event's part, a rational.

### event-value

`(sb-kernel:instance)`

The value of the event.

### event-whole-end

`(sb-kernel:instance)`

The end of the event's whole, or nil when it is continuous.

### event-whole-start

`(sb-kernel:instance)`

The start of the event's whole, or nil when it is continuous.

### every-n

`(n fn p &key (offset 0))`

FN applied to P in the cycles c where (mod (- c OFFSET) N) is 0. N is a
positive integer, OFFSET an integer.

### expand-tuples

`(p)`

P with each tuple value turned into one event per element, with the same
whole and part. A fields value with tuple fields gives as many events as its
longest tuple, event i taking element i (wrapping) of each tuple field.

### fast

`(factor p)`

P sped up by FACTOR about beat 0. FACTOR is a rational >= 0 (0 gives
silence) or a pattern of them, applied with an inner bind.

### fastcat

`(&rest ps)`

An alias of seq.

### field

`(f key &optional default)`

The value of KEY in F, or DEFAULT.

### fields

`(&rest key-value-pairs)`

A fields map from alternating keyword keys and values.

### fields-keys

`(f)`

The keys of F as a list, in insertion order.

### fields-p

`(sb-kernel::object)`

True when the argument is a fields map.

### fit

`(length passage)`

PASSAGE with time scaled so that it lasts LENGTH beats.

### irand

`(n &key (salt 0) repeat-each-pass)`

A continuous pattern of random integers in [0, N).

### iter

`(n p)`

P with cycle c starting (mod c N)/N of a cycle later in the pattern. N is a
positive integer. Cycle c plays source cycle c, shifted: it shows the source
from (mod c N)/N of a cycle into cycle c, and so on into cycle c+1. For a
pattern that varies by cycle this differs from Tidal's slowcat-based code,
which steps through source cycles N times more slowly; it matches Tidal's
documentation of iter.

### iter-back

`(n p)`

Like iter, but cycle c starts (mod c N)/N of a cycle earlier.

### join

`(pp &key (mode :inner))`

A pattern of patterns PP flattened: bind with the identity.

### linger

`(fraction p)`

In each cycle, the first FRACTION of the cycle repeated to fill it; a
negative FRACTION takes the last |FRACTION| instead. FRACTION is a nonzero
rational, |FRACTION| <= 1. A whole that reaches past the repeated part keeps
its extent.

### loop-passage

`(passage)`

An infinite pattern repeating PASSAGE every length beats from beat 0, and
before it.

### make-context

`(&key (cycle 4) (seed 0) (pass 0) loop)`

A query context. CYCLE is a positive rational number of beats or :free,
SEED an integer, PASS an integer >= 0, LOOP nil or a cons of rationals
(start . end) with start < end.

### make-event

`(&key whole-start whole-end part-start part-end value)`

Make an event from :whole-start, :whole-end, :part-start, :part-end and
:value. The whole bounds are nil for a continuous event.

### make-pattern

`(fn &optional meta)`

A pattern from the query function FN, (lambda (start end ctx emit)). FN
calls EMIT, (lambda (ws we ps pe value)), once per event, with every part
inside [start, end). A function as a value signals fields-error. META is a
plist for later use. The pattern is unordered, so do-events buffers and sorts
its events.

### map-cycles

`(fn ctx start end)`

Call (FN n s e) for each cycle piece of [START, END), in order.

### map-fields

`(fn f)`

A fields map with the same keys and the values (FN key value).

### markov

`(structure table &key start (region-start 0) (salt 0) repeat-each-pass)`

A Markov chain over the onsets of STRUCTURE. TABLE is an alist (state .
choices); the next state is chosen at random from the current state's
choices. START defaults to the first key. A state missing from TABLE
signals pattern-error.

### merge-fields

`(a b)`

Keys of A in order, then new keys of B; on a collision B wins.

### merge-patterns

`(structure &rest ps)`

The patterns PS merged as fields, left to right, later fields winning, with
the given STRUCTURE (:left, :right or :both) at each step.

### nudge

`(amount p)`

P with the field :nudge set to AMOUNT (beats, rational) in every value,
which must be a fields map. The structure of P does not move; the renderer
applies the nudge.

### off

`(amount fn p)`

P stacked with (FN P) moved later by AMOUNT beats (a rational or a pattern
of them).

### often

`(fn p &key (salt 0) repeat-each-pass)`

FN applied to each event with probability 3/4.

### p*

`(a b &key (structure :both))`

A and B multiplied with value-op.

### p+

`(a b &key (structure :both))`

A and B added with value-op. STRUCTURE is :left, :right or :both.

### p-

`(a b &key (structure :both))`

B subtracted from A with value-op.

### p/

`(a b &key (structure :both))`

A divided by B with value-op.

### palindrome

`(p)`

P in even cycles and (rev P) in odd ones. Cycle c plays source cycle c, so a
pattern that varies by cycle plays its own cycles in order. For such patterns
this differs from Tidal's slowcat-based code, which plays source cycle (floor c
2) in both; it matches Tidal's documentation of palindrome and Strudel's
palindrome.

### par

`(&rest passages)`

The passages in parallel. The length is the longest.

### pass-number

`nil`

One event per cycle whose value is the context's pass.

### passage

`(p length)`

P as a finished piece of LENGTH beats (a rational > 0): every event's whole
and part are clipped to [0, LENGTH), and events outside are dropped.

### passage-length

`(x)`

The length in beats of the passage X. Signals pattern-error when X is not a
passage.

### pattern-meta

`(sb-kernel:instance)`

The META plist given when the pattern was made.

### pattern-p

`(sb-kernel::object)`

True when the argument is a pattern.

### perlin

`(&key (salt 0) repeat-each-pass)`

Smooth noise: random values at the cycle starts, joined with the
smoothstep 6x^5 - 15x^4 + 10x^3.

### pfilter

`(pred p)`

The events of P whose value satisfies PRED.

### pfilter-onsets

`(p)`

The events of P that are onsets: they have a whole that starts where the
part does.

### ply

`(n p)`

Each event of P repeated N times within its whole, as N equal events. N is
a positive integer or a pattern of them, applied with an inner bind. A
continuous event is left as it is.

### pmap

`(fn p)`

P with each value replaced by (FN value).

### pmax

`(a b &key (structure :both))`

The larger of A and B, with value-op.

### pmin

`(a b &key (structure :both))`

The smaller of A and B, with value-op.

### pure

`(value)`

One event per cycle with VALUE, whole = the cycle.

### query

`(pattern start end &optional (ctx (make-context)))`

The events of PATTERN over [START, END) as a list of event structs, sorted
stably by part start, then whole start (continuous events first).

### rand

`(&key (salt 0) repeat-each-pass)`

A continuous pattern of doubles in [0, 1): at the midpoint t of an event's
part, (rand-at seed pass t salt) with seed and pass from the context. With
REPEAT-EACH-PASS every pass gives the values of pass 0.

### rand-at

`(seed pass time salt)`

A double-float in [0, 1), a pure hash of the integers SEED, PASS and SALT
and the rational TIME. A negative integer counts as its two's complement.

### range

`(lo hi p)`

P scaled from [0, 1) to [LO, HI): p * (hi - lo) + lo. LO and HI are numbers
or patterns. With numbers, the structure of P is kept exactly and continuous
patterns stay continuous at every point (including a zero-width query on a
cycle boundary).

### rarely

`(fn p &key (salt 0) repeat-each-pass)`

FN applied to each event with probability 1/4.

### repeat-each-pass

`(p)`

P queried with pass 0, so every pass repeats the first.

### rev

`(p)`

P with each cycle played backwards.

### rhythm-tree

`(tree &key length)`

A pattern from the rhythm tree TREE, one cycle long (or, with LENGTH, a
passage of LENGTH beats). Elements: a positive integer n is a note of
proportion n; a negative one a rest; (:tie n) extends the previous note;
(n (children...)) is a group of proportion n. Notes are :x. The tree is kept
in the pattern's meta (see rhythm-tree-of). Bad elements signal
rhythm-tree-error with the element's path.

### rhythm-tree-of

`(pattern)`

The rhythm tree PATTERN was made from, or nil.

### segment

`(n p)`

P sampled N times per cycle, each sample at the midpoint of its slot.

### seq

`(&rest ps)`

The patterns PS in equal slots of each cycle. Child i of k plays its own
cycle n, mapped onto the i-th k-th of cycle n. Wholes that extend past the slot
keep their mapped extent; parts are clipped to the slot and the query.

### shift

`(amount p)`

P moved later by AMOUNT beats (earlier when negative). AMOUNT is a
rational or a pattern of them, applied with an inner bind.

### slow

`(factor p)`

P slowed down by FACTOR about beat 0. FACTOR is a rational >= 0 (0 gives
silence) or a pattern of them, applied with an inner bind.

### some-cycles-by

`(x fn p &key (salt 0) repeat-each-pass)`

P, with FN applied to whole cycles: cycle n is transformed when the hash at
its start is below X.

### sometimes

`(fn p &key (salt 0) repeat-each-pass)`

FN applied to each event with probability 1/2.

### sometimes-by

`(x fn p &key (salt 0) repeat-each-pass)`

P, with FN applied to the events chosen with probability X. With
REPEAT-EACH-PASS the whole result, FN's output included, repeats pass 0.

### stack

`(&rest ps)`

All of the patterns PS at once. Events whose parts start together stay in
argument order.

### steps

`(string &key length)`

A pattern from the step string STRING, one cycle long (or, with LENGTH, a
passage of LENGTH beats), divided equally among its steps. `_` is a rest; `-`
extends the previous note by one step (after a group, or at the start, it is a
rest); spaces and `|` are ignored; `( ... )` subdivides one step; digits with
an optional `/digits` are a number; any other character is the keyword of its
upcased character. An unbalanced parenthesis signals step-string-error with
its position.

### structure-only

`(p)`

P with every value replaced by an empty fields map.

### superimpose

`(fn p)`

P stacked with (FN P).

### swing-by

`(amount n p)`

Every second of N equal slices of the cycle moved later by AMOUNT, a
fraction of a slice (rational or pattern): inside N (within 1/2 1 (shift
AMOUNT cycles)). A slice is a Nth of the context's cycle, whatever its length.

### then

`(&rest passages)`

The passages in sequence, each shifted by the sum of the lengths before it.
The length is the sum.

### timecat

`(&rest weight-pattern-pairs)`

Like seq, with slot widths proportional to the positive rational weights:
(timecat w1 p1 w2 p2 ...).

### to-pattern

`(x)`

X when it is a pattern, else (pure X). A function signals fields-error.

### tuple

`(&rest values)`

A tuple of VALUES.

### tuple-length

`(tuple)`

The number of values in TUPLE.

### tuple-p

`(sb-kernel::object)`

True when the argument is a tuple.

### tuple-ref

`(tuple i)`

Element I of TUPLE, wrapping modulo the length.

### tuple-values

`(tuple)`

The values of TUPLE as a fresh list.

### undegrade-by

`(x p &key (salt 0) repeat-each-pass)`

The events of P that degrade-by with the same X and SALT drops.

### unfold

`(structure init step &key (region-start 0) (salt 0) repeat-each-pass)`

A pattern that steps a state through the onsets of STRUCTURE, in onset
order from REGION-START (the loop start under a loop). STEP is (lambda
(state value r)) returning (values output new-state): VALUE is the structure
event's value and R is (rand-at seed pass onset SALT). STEP must not mutate
STATE: cached checkpoints share it. Each event's value is the output at its
onset; simultaneous events are stepped in the structure's emission order,
and identical simultaneous events (same whole and value) are matched to
their outputs in that order. An event with no onset in the region (it
starts before it, or the structure never gives its onset fragment) yields
nothing, except that an onset-less fragment identical in whole and value to
a real event carries that event's output: the two can't be told apart.
Renderers trigger only on onsets, so this changes no sound.
Under a loop pass p continues from the end of pass p - 1; with
REPEAT-EACH-PASS every pass starts from INIT as pass 0. Continuous structure,
and under a loop a position outside it, signal pattern-error.

### value-op

`(fn va vb)`

Apply the numeric function FN to two event values. Numbers: (FN va vb).
Two tuples: elementwise, to the longer length, wrapping. A tuple and a number:
broadcast. Two fields maps: the union, FN on the keys in both. Fields and a
number: FN on every numeric field. Anything else signals fields-error.

### value=

`(a b)`

Value equality: numbers by eql, strings by string=, fields by key set and
value=, tuples elementwise, otherwise eql.

### walk

`(structure &key (start 0) (max-step 1) low high (region-start 0) (salt 0) repeat-each-pass)`

A random walk over the onsets of STRUCTURE, from START. Each step moves by
a random integer in [-MAX-STEP, MAX-STEP], then clamps to [LOW, HIGH] where
given.

### when-cycle

`(pred fn p)`

FN applied to P in the cycles c where (PRED c) is true.

### whenmod

`(a b fn p)`

FN applied to P in the cycles c where (mod c A) >= B. A is a positive
integer, B an integer.

### with-cycle

`(p cycle)`

P queried with the context's cycle replaced by CYCLE, a positive rational
or :free.

### within

`(start end fn p)`

FN applied to the events of P whose whole starts at a position in the cycle
within [START, END), as fractions of a cycle; the other events are unchanged.

## Macros

### do-events

`(((var) pattern start end &optional ctx) &body body)`

Run BODY with VAR bound to each event of PATTERN over [START, END), in
query order. The event struct is reused: it is valid only during BODY.

## Generic functions

### error-position

`(condition)`

Where the problem is, or nil. For a step-string-error, the 0-based
character index; for a rhythm-tree-error, the path of the bad element, as a
list of indices.

### offending-value

`(condition)`

The value that caused a pattern-error, or nil.

### pattern-error-cause

`(condition)`

The original condition wrapped by a pattern-function-error.

### pattern-error-context

`(condition)`

The query context of a pattern-error, or nil.

### pattern-error-end

`(condition)`

The end of the query span of a pattern-error, or nil.

### pattern-error-pattern

`(condition)`

The pattern a pattern-error was signalled for, or nil.

### pattern-error-start

`(condition)`

The start of the query span of a pattern-error, or nil.

## Variables and symbol macros

### cosine

A continuous cosine wave between 0 and 1: sine delayed by a quarter
cycle, as in Tidal.

### isaw

A continuous pattern falling from 1 to 0 over each cycle.

### saw

A continuous pattern rising from 0 to 1 over each cycle.

### silence

The pattern with no events.

### sine

A continuous sine wave between 0 and 1: 0.5 at the start of the cycle,
peaking at a quarter.

### square

A continuous square wave: 0 in the first half of each cycle, 1 in the
second.

### tri

A continuous triangle wave: 0 rising to 1 at mid-cycle and back to 0.

## Conditions

### bad-span

A span or time parameter was out of range: an empty or
reversed query span, a negative fast/slow factor, a bad cycle length or loop.

### fields-error

A fields map or an event value was malformed, for example a
function inside an event, an odd key-value list or a non-keyword key.

### no-cycle

A cycle was asked of a context whose cycle is :free.

### pattern-error

The root of every error this library signals. Its readers
give the detail text, the pattern, the span, the context and the offending
value, each nil when not known.

### pattern-function-error

An error that is not a pattern-error was signalled by a
user function during a query. PATTERN-ERROR-CAUSE is the original condition.

### rhythm-tree-error

A rhythm tree could not be parsed or was malformed.
ERROR-POSITION is the path
of the bad element, as a list of indices, or nil.

### step-string-error

A step string could not be parsed. ERROR-POSITION is the
0-based character index of the problem, or nil.

### time-not-rational

A time value was not an exact rational (a float, infinity,
NaN or a non-number).

## Classes and types

### fields

A fields map: an immutable ordered map from keyword keys to values. Make
one with the function FIELDS.

### tuple

A tuple: an immutable sequence of values, read as a chord by notation.
Make one with the function TUPLE.

---

Generated by lisp/patterns/tools/reference.lisp; do not edit.
