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
Return a pattern. FN is called with each value of P; it returns a pattern or a
plain value. An unknown MODE signals an error.

Examples:

```lisp
(mapcar #'event-value (query (bind (seq 1 2) (lambda (v) (seq v 10))) 0 4))
=> (1 10)
(mapcar #'event-value
        (query (bind (seq 1 2) (lambda (v) (seq v 10)) :mode :squeeze) 0 4))
=> (1 10 2 10)
(mapcar #'event-part-end
        (query (bind (seq 1 2) (lambda (v) (seq v 10)) :mode :squeeze) 0 4))
=> (1 2 3 4)
```

### cat

`(&rest ps)`

Return the patterns PS one per cycle, in turn (Tidal's slowcat). In cycle
n, child i = n mod k plays its cycle m = floor((n - i) / k), shifted so that
its cycle m lands on cycle n. With no arguments the result is silence; with
one, that pattern.

Examples:

```lisp
(mapcar #'event-value (query (cat :a :b) 0 16))
=> (:A :B :A :B)
(mapcar #'event-part-start (query (cat :a :b) 0 16))
=> (0 4 8 12)
```

### check-time

`(x)`

Return X when it is an exact rational, else signal TIME-NOT-RATIONAL.
A float, infinity, NaN or non-number is not a time; for a finite float the
detail names the rational to write instead.

Examples:

```lisp
(check-time 3/2)
=> 3/2
(handler-case (check-time 0.5) (time-not-rational () :signalled))
=> :SIGNALLED
```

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

`(instance)`

The context's cycle length in beats (a positive rational), or :free.

Examples:

```lisp
(context-cycle (make-context))
=> 4
(context-cycle (make-context :cycle :free))
=> :FREE
```

### context-loop

`(instance)`

The context's loop region, nil or a cons (start . end) of beats.

Examples:

```lisp
(context-loop (make-context :loop '(0 . 8)))
=> (0 . 8)
(context-loop (make-context))
=> NIL
```

### context-pass

`(instance)`

The context's pass number, an integer >= 0; 0 for a context made without
one.

Examples:

```lisp
(context-pass (make-context))
=> 0
(context-pass (make-context :pass 2))
=> 2
```

### context-seed

`(instance)`

The context's random seed, an integer; 0 for a context made without one.

Examples:

```lisp
(context-seed (make-context))
=> 0
(context-seed (make-context :seed 7))
=> 7
```

### context-with

`(ctx &key (cycle (context-cycle ctx)) (seed (context-seed ctx)) (pass (context-pass ctx)) (loop (context-loop ctx)))`

Return a copy of CTX with the given slots changed. Slots not given keep
their value in CTX; the new values are checked as by MAKE-CONTEXT.

Examples:

```lisp
(context-cycle (context-with (make-context) :cycle 2))
=> 2
(context-seed (context-with (make-context :seed 5) :cycle 2))
=> 5
```

### counter

`(structure &key (from 0) (by 1) (region-start 0) (salt 0) repeat-each-pass)`

Counts the onsets of STRUCTURE: FROM, FROM + BY, ...

### cycle-end

`(ctx n)`

Return the end, in beats, of cycle N, an integer, in CTX.

Examples:

```lisp
(cycle-end (make-context) 2)
=> 12
```

### cycle-number

`nil`

Return a pattern with one event per cycle whose value is the cycle's
integer number, and whose whole is the cycle.

Examples:

```lisp
(mapcar #'event-value (query (cycle-number) 0 12))
=> (0 1 2)
```

### cycle-of

`(ctx time)`

Return the integer index of the cycle of CTX containing TIME, a rational.
Signal NO-CYCLE when the cycle of CTX is :free.

Examples:

```lisp
(cycle-of (make-context) 9)
=> 2
(cycle-of (make-context :cycle 1) -1/2)
=> -1
```

### cycle-start

`(ctx n)`

Return the start, in beats, of cycle N, an integer, in CTX.

Examples:

```lisp
(cycle-start (make-context) 2)
=> 8
(cycle-start (make-context :cycle 3/2) 2)
=> 3
```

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

Return true when the event E has a whole and the whole starts where the
part does. A fragment cut from the middle of a whole, and a continuous event,
are not onsets.

Examples:

```lisp
(mapcar #'event-onset-p (query (pure :a) 0 2))
=> (T)
(mapcar #'event-onset-p (query (pure :a) 2 6))
=> (NIL T)
```

### event-part-end

`(instance)`

Return the end of the event's part, a rational. The part lies inside the
span that was queried.

Examples:

```lisp
(event-part-end (first (query (seq :a :b) 0 1)))
=> 1
```

### event-part-start

`(instance)`

Return the start of the event's part, a rational.

Examples:

```lisp
(event-part-start (second (query (seq :a :b) 0 4)))
=> 2
```

### event-value

`(instance)`

Return the value of the event.

Examples:

```lisp
(event-value (first (query (seq :a :b) 0 4)))
=> :A
```

### event-whole-end

`(instance)`

Return the end of the event's whole, or nil when it is continuous.

Examples:

```lisp
(event-whole-end (first (query (seq :a :b) 0 4)))
=> 2
```

### event-whole-start

`(instance)`

Return the start of the event's whole, or nil when it is continuous.

Examples:

```lisp
(event-whole-start (first (query (seq :a :b) 0 4)))
=> 0
(event-whole-start (make-event :part-start 0 :part-end 1 :value 1))
=> NIL
```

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

Return P sped up by FACTOR about beat 0. FACTOR is a rational >= 0 (0 gives
silence) or a pattern of them, applied with an inner BIND. A negative FACTOR
signals BAD-SPAN, a float TIME-NOT-RATIONAL.

Examples:

```lisp
(mapcar #'event-part-start (query (fast 2 (seq :a :b)) 0 4))
=> (0 1 2 3)
(mapcar #'event-value (query (fast 2 (seq :a :b)) 0 4))
=> (:A :B :A :B)
```

### fastcat

`(&rest ps)`

Return the patterns PS in equal slots of each cycle: an alias of SEQ.

Examples:

```lisp
(mapcar #'event-value (query (fastcat :a :b :c) 0 4))
=> (:A :B :C)
```

### field

`(f key &optional default)`

Return the value of KEY in the fields map F, or DEFAULT (nil when not
given) when F has no such key.

Examples:

```lisp
(field (fields :note 60) :note)
=> 60
(field (fields :note 60) :amp :none)
=> :NONE
```

### fields

`(&rest key-value-pairs)`

Return a fields map from alternating keyword keys and values. An odd
number of arguments, a key that is not a keyword or a repeated key signals
FIELDS-ERROR.

Examples:

```lisp
(fields :note 60 :amp 1/2)
=> #<FIELDS :NOTE 60 :AMP 1/2>
(handler-case (fields :a 1 :a 2) (fields-error () :signalled))
=> :SIGNALLED
```

### fields-keys

`(f)`

Return the keys of the fields map F as a fresh list, in insertion order.

Examples:

```lisp
(fields-keys (fields :note 60 :amp 1/2))
=> (:NOTE :AMP)
```

### fields-p

`(object)`

Return true when the argument is a fields map.

Examples:

```lisp
(fields-p (fields :a 1))
=> T
(fields-p 3)
=> NIL
```

### fit

`(length passage)`

Return PASSAGE with time scaled so that it lasts LENGTH beats, a positive
rational, as a passage of that length.

Examples:

```lisp
(let ((p (fit 2 (passage (seq :a :b) 4))))
  (list (passage-length p)
        (mapcar #'event-part-start (query p 0 4))))
=> (2 (0 1))
```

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

Return the pattern of patterns PP flattened: BIND with the identity
function, so MODE is as for BIND (:inner, :outer, :squeeze or :mix).

Examples:

```lisp
(query (join (pure (seq :a :b))) 0 4)
=> (#<EVENT :A whole [0, 2) part [0, 2)> #<EVENT :B whole [2, 4) part [2, 4)>)
```

### linger

`(fraction p)`

In each cycle, the first FRACTION of the cycle repeated to fill it; a
negative FRACTION takes the last |FRACTION| instead. FRACTION is a nonzero
rational, |FRACTION| <= 1. A whole that reaches past the repeated part keeps
its extent.

### loop-passage

`(passage)`

Return an infinite pattern repeating PASSAGE every PASSAGE-LENGTH beats
from beat 0, and before it.

Examples:

```lisp
(let ((p (loop-passage (passage (seq :a :b) 4))))
  (list (mapcar #'event-value (query p 0 8))
        (mapcar #'event-value (query p -4 0))))
=> ((:A :B :A :B) (:A :B))
```

### make-context

`(&key (cycle 4) (seed 0) (pass 0) loop)`

Return a query context. CYCLE is a positive rational number of beats or
:free, SEED an integer, PASS an integer >= 0, LOOP nil or a cons of rationals
(start . end) with start < end. The defaults are a 4-beat cycle, seed 0,
pass 0 and no loop. A bad argument signals BAD-SPAN or PATTERN-ERROR; a float
cycle signals TIME-NOT-RATIONAL.

Examples:

```lisp
(context-cycle (make-context :cycle 2))
=> 2
(handler-case (make-context :cycle 0) (bad-span () :signalled))
=> :SIGNALLED
```

### make-event

`(&key whole-start whole-end part-start part-end value)`

Return an event made from the keywords :WHOLE-START, :WHOLE-END,
:PART-START, :PART-END and :VALUE. The whole bounds are nil for a continuous
event. The arguments are not checked. QUERY returns events of this type.

Examples:

```lisp
(make-event :whole-start 0 :whole-end 1 :part-start 0 :part-end 1/2 :value :a)
=> #<EVENT :A whole [0, 1) part [0, 1/2)>
(make-event :part-start 0 :part-end 1 :value 0.5)
=> #<EVENT 0.5 continuous part [0, 1)>
```

### make-pattern

`(fn &optional meta)`

Return a pattern from the query function FN, (lambda (start end ctx emit)).
FN calls EMIT, (lambda (ws we ps pe value)), once per event, with the whole
(WS, WE; nil and nil for a continuous event), the part (PS, PE), which lies
inside [START, END), and the value. A function as a value signals
FIELDS-ERROR. META is a plist, readable with PATTERN-META. The pattern is
unordered, so DO-EVENTS buffers and sorts its events.

Examples:

```lisp
(query (make-pattern
        (lambda (start end ctx emit)
          (declare (ignore ctx))
          (funcall emit 0 1 start (min end 1) :hit)))
       0 1/2)
=> (#<EVENT :HIT whole [0, 1) part [0, 1/2)>)
```

### map-cycles

`(fn ctx start end)`

Call (FN n s e) for each cycle piece of [START, END) in CTX, in order. N is
the cycle's index; S and E are the piece's bounds, the part of the cycle
inside the span. START and END must be rationals. Return nil.

Examples:

```lisp
(let ((pieces '()))
  (map-cycles (lambda (n s e) (push (list n s e) pieces)) (make-context) 2 9)
  (nreverse pieces))
=> ((0 2 4) (1 4 8) (2 8 9))
```

### map-fields

`(fn f)`

Return a fields map with the keys of the fields map F and, for each, the
value (FN key value).

Examples:

```lisp
(map-fields (lambda (key value) (declare (ignore key)) (* value 2))
            (fields :a 1 :b 2))
=> #<FIELDS :A 2 :B 4>
```

### markov

`(structure table &key start (region-start 0) (salt 0) repeat-each-pass)`

A Markov chain over the onsets of STRUCTURE. TABLE is an alist (state .
choices); the next state is chosen at random from the current state's
choices. START defaults to the first key. A state missing from TABLE
signals pattern-error.

### merge-fields

`(a b)`

Return a fields map of the keys of the fields map A in order, then the new
keys of the fields map B; on a collision B's value wins and keeps A's position.
Neither argument is changed.

Examples:

```lisp
(merge-fields (fields :a 1 :b 2) (fields :b 3 :c 4))
=> #<FIELDS :A 1 :B 3 :C 4>
```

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

Return the passages in parallel, as a passage whose length is the longest.
At least one passage is required, else PATTERN-ERROR is signalled; an argument
that is not a passage signals it too.

Examples:

```lisp
(let ((p (par (passage (pure :a) 4) (passage (pure :b) 2))))
  (list (passage-length p)
        (mapcar #'event-value (query p 0 8))
        (mapcar #'event-part-end (query p 0 8))))
=> (4 (:A :B) (4 2))
```

### pass-number

`nil`

Return a pattern with one event per cycle whose value is the pass of the
query context, and whose whole is the cycle.

Examples:

```lisp
(mapcar #'event-value (query (pass-number) 0 8 (make-context :pass 3)))
=> (3 3)
```

### passage

`(p length)`

Return P as a finished piece of LENGTH beats (a rational > 0): every
event's whole and part are clipped to [0, LENGTH), and events outside are
dropped. The result is a pattern whose meta holds :LENGTH. P is made a pattern
by TO-PATTERN. A LENGTH that is not positive signals BAD-SPAN.

Examples:

```lisp
(query (passage (seq :a :b) 3) 0 8)
=> (#<EVENT :A whole [0, 2) part [0, 2)> #<EVENT :B whole [2, 3) part [2, 3)>)
(pattern-meta (passage (seq :a :b) 3))
=> (:LENGTH 3)
```

### passage-length

`(x)`

Return the length in beats of the passage X. Signal PATTERN-ERROR when X is
not a passage.

Examples:

```lisp
(passage-length (passage (seq :a :b) 3))
=> 3
(handler-case (passage-length (pure 1)) (pattern-error () :not-a-passage))
=> :NOT-A-PASSAGE
```

### pattern-meta

`(instance)`

Return the META plist the pattern was made with. A passage keeps its
length there, under :LENGTH.

Examples:

```lisp
(pattern-meta (make-pattern (lambda (start end ctx emit)
                              (declare (ignore start end ctx emit)))
                            '(:name "x")))
=> (:NAME "x")
(pattern-meta (passage (pure 1) 4))
=> (:LENGTH 4)
```

### pattern-p

`(object)`

Return true when the argument is a pattern.

Examples:

```lisp
(pattern-p (pure 1))
=> T
(pattern-p 1)
=> NIL
```

### perlin

`(&key (salt 0) repeat-each-pass)`

Smooth noise: random values at the cycle starts, joined with the
smoothstep 6x^5 - 15x^4 + 10x^3.

### pfilter

`(pred p)`

Return the events of P whose value satisfies the predicate PRED. P is made
a pattern by TO-PATTERN.

Examples:

```lisp
(mapcar #'event-value (query (pfilter #'evenp (seq 1 2 3 4)) 0 4))
=> (2 4)
```

### pfilter-onsets

`(p)`

Return the events of P that are onsets: they have a whole that starts where
the part does. P is made a pattern by TO-PATTERN. Fragments cut off by the
query span, and continuous events, are dropped.

Examples:

```lisp
(length (query (shift 1/4 (seq :a :b)) 0 4))
=> 3
(length (query (pfilter-onsets (shift 1/4 (seq :a :b))) 0 4))
=> 2
```

### ply

`(n p)`

Each event of P repeated N times within its whole, as N equal events. N is
a positive integer or a pattern of them, applied with an inner bind. A
continuous event is left as it is.

### pmap

`(fn p)`

Return P with each value replaced by (FN value). P is made a pattern by
TO-PATTERN. A function result signals FIELDS-ERROR.

Examples:

```lisp
(mapcar #'event-value (query (pmap #'1+ (seq 1 2)) 0 4))
=> (2 3)
```

### pmax

`(a b &key (structure :both))`

The larger of A and B, with value-op.

### pmin

`(a b &key (structure :both))`

The smaller of A and B, with value-op.

### pure

`(value)`

Return a pattern with one event per cycle, with VALUE as its value and the
cycle as its whole. A function as VALUE signals FIELDS-ERROR.

Examples:

```lisp
(query (pure :x) 0 8)
=> (#<EVENT :X whole [0, 4) part [0, 4)> #<EVENT :X whole [4, 8) part [4, 8)>)
```

### query

`(pattern start end &optional (ctx (make-context)))`

Return the events of PATTERN over [START, END) as a list of events, sorted
stably by part start, then whole start (continuous events first). PATTERN is
made a pattern by TO-PATTERN. START and END are rationals with START < END,
else BAD-SPAN or TIME-NOT-RATIONAL is signalled. CTX defaults to
(make-context). An error that a pattern's function signals is wrapped as a
PATTERN-FUNCTION-ERROR; a PATTERN-ERROR passes through.

Examples:

```lisp
(query (seq :a :b) 0 4)
=> (#<EVENT :A whole [0, 2) part [0, 2)> #<EVENT :B whole [2, 4) part [2, 4)>)
(query (pure :a) 1 2)
=> (#<EVENT :A whole [0, 4) part [1, 2)>)
```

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

Return P queried with pass 0, so every pass repeats the first. P is made a
pattern by TO-PATTERN.

Examples:

```lisp
(mapcar #'event-value (query (pass-number) 0 8 (make-context :pass 3)))
=> (3 3)
(mapcar #'event-value
        (query (repeat-each-pass (pass-number)) 0 8 (make-context :pass 3)))
=> (0 0)
```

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

Return the patterns PS in equal slots of each cycle. Child i of k plays its
own cycle n, mapped onto the i-th k-th of cycle n. Wholes that extend past the
slot keep their mapped extent; parts are clipped to the slot and the query.
Arguments that are not patterns are made so by TO-PATTERN. With no arguments
the result is silence; with one, that pattern.

Examples:

```lisp
(query (seq :a :b) 0 4)
=> (#<EVENT :A whole [0, 2) part [0, 2)> #<EVENT :B whole [2, 4) part [2, 4)>)
(mapcar #'event-part-start (query (seq :a :b :c) 0 4))
=> (0 4/3 8/3)
```

### shift

`(amount p)`

Return P moved later by AMOUNT beats (earlier when negative). AMOUNT is a
rational or a pattern of them, applied with an inner BIND. A float AMOUNT
signals TIME-NOT-RATIONAL.

Examples:

```lisp
(query (shift 1 (pure :a)) 0 4)
=> (#<EVENT :A whole [-3, 1) part [0, 1)> #<EVENT :A whole [1, 5) part [1, 4)>)
(mapcar #'event-part-start (query (shift -1 (seq :a :b)) 0 4))
=> (0 1 3)
```

### slow

`(factor p)`

Return P slowed down by FACTOR about beat 0. FACTOR is a rational >= 0 (0
gives silence) or a pattern of them, applied with an inner BIND. A negative
FACTOR signals BAD-SPAN, a float TIME-NOT-RATIONAL.

Examples:

```lisp
(query (slow 2 (seq :a :b)) 0 8)
=> (#<EVENT :A whole [0, 4) part [0, 4)> #<EVENT :B whole [4, 8) part [4, 8)>)
```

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

Return all of the patterns PS at once. Events whose parts start together
stay in argument order. With no arguments the result is silence; with one,
that pattern.

Examples:

```lisp
(mapcar #'event-value (query (stack :a :b) 0 4))
=> (:A :B)
(length (query (stack (seq :a :b) (seq :c :d)) 0 4))
=> 4
```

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

Return the passages in sequence, each shifted by the sum of the lengths
before it, as a passage whose length is the sum. At least one passage is
required, else PATTERN-ERROR is signalled; an argument that is not a passage
signals it too.

Examples:

```lisp
(let ((p (then (passage (pure :a) 4) (passage (pure :b) 2))))
  (list (passage-length p)
        (mapcar #'event-value (query p 0 8))
        (mapcar #'event-part-start (query p 0 8))))
=> (6 (:A :B) (0 4))
```

### timecat

`(&rest weight-pattern-pairs)`

Return a pattern like SEQ, with slot widths proportional to the positive
rational weights: (timecat w1 p1 w2 p2 ...). A missing pattern, or a weight
that is not positive, signals PATTERN-ERROR or BAD-SPAN. With no arguments the
result is silence.

Examples:

```lisp
(mapcar #'event-part-end (query (timecat 3 :a 1 :b) 0 4))
=> (3 4)
(mapcar #'event-value (query (timecat 3 :a 1 :b) 0 4))
=> (:A :B)
```

### to-pattern

`(x)`

Return X when it is a pattern, else (pure X). A function signals
FIELDS-ERROR.

Examples:

```lisp
(mapcar #'event-value (query (to-pattern 5) 0 8))
=> (5 5)
(let ((p (pure 1))) (eq p (to-pattern p)))
=> T
```

### tuple

`(&rest values)`

Return a tuple of VALUES, in order.

Examples:

```lisp
(tuple 60 64 67)
=> #<TUPLE 60 64 67>
```

### tuple-length

`(tuple)`

Return the number of values in TUPLE.

Examples:

```lisp
(tuple-length (tuple 60 64 67))
=> 3
```

### tuple-p

`(object)`

Return true when the argument is a tuple.

Examples:

```lisp
(tuple-p (tuple 1))
=> T
(tuple-p (list 1))
=> NIL
```

### tuple-ref

`(tuple i)`

Return element I of TUPLE, an integer index that wraps modulo the length.
Signal PATTERN-ERROR for an empty tuple.

Examples:

```lisp
(tuple-ref (tuple 60 64 67) 1)
=> 64
(tuple-ref (tuple 60 64 67) 4)
=> 64
```

### tuple-values

`(tuple)`

Return the values of TUPLE as a fresh list.

Examples:

```lisp
(tuple-values (tuple 60 64 67))
=> (60 64 67)
```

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

Return true when A and B are equal as event values: numbers by eql (so 1
and 1.0 differ), strings by string=, fields maps by key set and value=
(insertion order is ignored), tuples elementwise, otherwise eql.

Examples:

```lisp
(value= (fields :a 1 :b 2) (fields :b 2 :a 1))
=> T
(value= (tuple 1 2) (tuple 1 3))
=> NIL
(value= 1 1.0)
=> NIL
```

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

Return P queried with the context's cycle replaced by CYCLE, a positive
rational number of beats or :free. P is made a pattern by TO-PATTERN. A bad
CYCLE signals BAD-SPAN.

Examples:

```lisp
(mapcar #'event-value (query (cycle-number) 0 8))
=> (0 1)
(mapcar #'event-value (query (with-cycle (cycle-number) 2) 0 8))
=> (0 1 2 3)
```

### within

`(start end fn p)`

FN applied to the events of P whose whole starts at a position in the cycle
within [START, END), as fractions of a cycle; the other events are unchanged.

## Macros

### do-events

`(((var) pattern start end &optional ctx) &body body)`

Run BODY with VAR bound to each event of PATTERN over [START, END), in
query order, and return nil. The syntax is
(do-events ((var) pattern start end [ctx]) body...); CTX defaults to
(make-context). The event is reused: it is valid only during BODY, so copy
what is needed out of it. Errors the pattern's functions signal are wrapped as
in QUERY; errors BODY signals are not.

Examples:

```lisp
(let ((seen '()))
  (do-events ((e) (seq :a :b) 0 4)
    (push (list (event-value e) (event-part-start e)) seen))
  (nreverse seen))
=> ((:A 0) (:B 2))
```

## Generic functions

### error-position

`(condition)`

Where the problem is, or nil. For a step-string-error, the 0-based
character index; for a rhythm-tree-error, the path of the bad element, as a
list of indices.

Examples:

```lisp
(handler-case (steps "(a b") (step-string-error (c) (error-position c)))
=> 0
(handler-case (rhythm-tree '(1 2 0)) (rhythm-tree-error (c) (error-position c)))
=> (2)
```

### offending-value

`(condition)`

The value that caused a pattern-error, or nil.

Examples:

```lisp
(handler-case (check-time 0.5) (pattern-error (c) (offending-value c)))
=> 0.5
```

### pattern-error-cause

`(condition)`

The original condition wrapped by a pattern-function-error.

Examples:

```lisp
(handler-case (query (pmap (lambda (x) (/ x 0)) (pure 1)) 0 1)
  (pattern-function-error (c) (type-of (pattern-error-cause c))))
=> DIVISION-BY-ZERO
```

### pattern-error-context

`(condition)`

The query context of a pattern-error, or nil.

Examples:

```lisp
(handler-case (cycle-of (make-context :cycle :free) 1)
  (pattern-error (c) (context-cycle (pattern-error-context c))))
=> :FREE
```

### pattern-error-end

`(condition)`

The end of the query span of a pattern-error, or nil.

Examples:

```lisp
(handler-case (query (pure 1) 2 1) (pattern-error (c) (pattern-error-end c)))
=> 1
```

### pattern-error-pattern

`(condition)`

The pattern a pattern-error was signalled for, or nil.

Examples:

```lisp
(handler-case (query (pmap (lambda (x) (/ x 0)) (pure 1)) 0 1)
  (pattern-error (c) (pattern-p (pattern-error-pattern c))))
=> T
(handler-case (check-time 0.5) (pattern-error (c) (pattern-error-pattern c)))
=> NIL
```

### pattern-error-start

`(condition)`

The start of the query span of a pattern-error, or nil.

Examples:

```lisp
(handler-case (query (pure 1) 2 1) (pattern-error (c) (pattern-error-start c)))
=> 2
(handler-case (check-time 0.5) (pattern-error (c) (pattern-error-start c)))
=> NIL
```

## Variables and symbol macros

### cosine

A continuous cosine wave between 0 and 1: sine delayed by a quarter
cycle, as in Tidal.

### isaw

A continuous pattern falling from 1 to 0 over each cycle.

### saw

A continuous pattern rising from 0 to 1 over each cycle.

### silence

The pattern with no events. Querying it gives nil.

Examples:

```lisp
(query silence 0 4)
=> NIL
(mapcar #'event-value (query (seq :a silence :b) 0 4))
=> (:A :B)
```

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
PATTERN-ERROR-START and PATTERN-ERROR-END hold the span when there is one.

Examples:

```lisp
(handler-case (query (pure 1) 2 1) (bad-span (c) (pattern-error-start c)))
=> 2
(handler-case (fast -1 (pure 1)) (bad-span (c) (offending-value c)))
=> -1
```

### fields-error

A fields map or an event value was malformed, for example a
function inside an event, an odd key-value list or a non-keyword key.

Examples:

```lisp
(handler-case (fields :a) (fields-error (c) (offending-value c)))
=> (:A)
(handler-case (pure #'car) (fields-error () :signalled))
=> :SIGNALLED
```

### no-cycle

A cycle was asked of a context whose cycle is :free.
PATTERN-ERROR-CONTEXT holds that context.

Examples:

```lisp
(handler-case (cycle-of (make-context :cycle :free) 1)
  (no-cycle (c) (context-cycle (pattern-error-context c))))
=> :FREE
```

### pattern-error

The root of every error this library signals. Its readers
give the detail text, the pattern, the span, the context and the offending
value, each nil when not known. The report prints the detail, then the
pattern, span and value when known.

Examples:

```lisp
(handler-case (error 'pattern-error :detail "boom")
  (pattern-error (c) (princ-to-string c)))
=> "boom"
(handler-case (query (pure 1) 2 1) (pattern-error () :signalled))
=> :SIGNALLED
```

### pattern-function-error

An error that is not a pattern-error was signalled by a
user function during a query. PATTERN-ERROR-CAUSE is the original condition;
the pattern, span and context are those of the query.

Examples:

```lisp
(handler-case (query (pmap (lambda (x) (/ x 0)) (pure 1)) 0 1)
  (pattern-function-error (c) (type-of (pattern-error-cause c))))
=> DIVISION-BY-ZERO
```

### rhythm-tree-error

A rhythm tree could not be parsed or was malformed.
ERROR-POSITION is the path of the bad element, as a list of indices, or nil.

Examples:

```lisp
(handler-case (rhythm-tree '(1 2 0)) (rhythm-tree-error (c) (error-position c)))
=> (2)
```

### step-string-error

A step string could not be parsed. ERROR-POSITION is the
0-based character index of the problem, or nil.

Examples:

```lisp
(handler-case (steps "(a b") (step-string-error (c) (error-position c)))
=> 0
```

### time-not-rational

A time value was not an exact rational (a float, infinity,
NaN or a non-number). CHECK-TIME signals it; the detail suggests the rational
to use in place of a float.

Examples:

```lisp
(handler-case (check-time 0.5) (time-not-rational (c) (offending-value c)))
=> 0.5
```

## Classes and types

### fields

A fields map: an immutable ordered map from keyword keys to values. Make
one with the function FIELDS. Keys keep their insertion order.

Examples:

```lisp
(typep (fields :note 60) 'fields)
=> T
(typep (list :note 60) 'fields)
=> NIL
```

### tuple

A tuple: an immutable sequence of values, read as a chord by notation.
Make one with the function TUPLE.

Examples:

```lisp
(typep (tuple 60 64 67) 'tuple)
=> T
(typep (list 60 64 67) 'tuple)
=> NIL
```

---

Generated by lisp/patterns/tools/reference.lisp; do not edit.
