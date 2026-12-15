;;;; Tidal's transformations: rev, every-n, iter, ply, linger, chunk, within,
;;;; swing-by, nudge and friends.
;;;;
;;;; Cycles are found only through the cycle API. A transformation that works
;;;; per cycle queries each cycle piece of the span separately, so a result
;;;; never depends on how the query was split. Most of these may emit out of
;;;; query order (reflection, repetition, merging two patterns), so they are
;;;; unordered unless the comment says otherwise.
;;;;
;;;; A function argument FN is called once, with the pattern, when the
;;;; transformation is built; its result goes through to-pattern.

(in-package #:nami-patterns)

;;; Helpers

(defun each-cycle-piece (fn ctx start end)
  "Call (FN n s e) for each cycle piece of [START, END), like map-cycles. A
zero-width span gives one call, for the cycle containing START."
  (if (= start end)
      (funcall fn (cycle-of ctx start) start end)
      (map-cycles fn ctx start end)))

(defun check-count (n what)
  "N when it is a positive integer, else a pattern-error naming WHAT."
  (unless (and (integerp n) (plusp n))
    (error 'pattern-error :value n
                          :detail (format nil "~A needs a positive integer, got ~S"
                                          what n)))
  n)

(defun check-integer (n what)
  (unless (integerp n)
    (error 'pattern-error :value n
                          :detail (format nil "~A needs an integer, got ~S" what n)))
  n)

(defun per-cycle (p q chooser)
  "A pattern that plays Q in the cycles where (CHOOSER n) is true, else P. A
cycle piece is queried whole, so wholes keep their extent. A phrase P keeps
its length."
  (keep-length
   (%make-pattern
    (lambda (start end ctx emit)
      (each-cycle-piece
       (lambda (n s e)
         (%query (if (funcall chooser n) q p) s e ctx emit))
       ctx start end))
    nil
    (and (pattern-ordered p) (pattern-ordered q)))
   p))

(defun with-source-shift (p amount start end ctx emit)
  "Query P over [START + AMOUNT, END + AMOUNT) and emit its events moved by
-AMOUNT."
  (%query p (+ start amount) (+ end amount) ctx
          (lambda (ws we ps pe v)
            (funcall emit
                     (and ws (- ws amount)) (and we (- we amount))
                     (- ps amount) (- pe amount) v))))

(defun event-position (ctx ws ps)
  "(values n pos): the cycle containing an event's whole start (its part
start when it is continuous) and the position in it as a fraction of the
cycle."
  (let* ((time (or ws ps))
         (n (cycle-of ctx time))
         (cs (cycle-start ctx n)))
    (values n (/ (- time cs) (- (cycle-end ctx n) cs)))))

(defun select-by-position (p q pred)
  "The events of Q whose whole start (part start, if continuous) is in a cycle
n at position pos for which (PRED n pos) is true, and the other events of P.
A phrase P keeps its length."
  (keep-length
   (%make-pattern
    (lambda (start end ctx emit)
      (%query q start end ctx
              (lambda (ws we ps pe v)
                (multiple-value-bind (n pos) (event-position ctx ws ps)
                  (when (funcall pred n pos)
                    (funcall emit ws we ps pe v)))))
      (%query p start end ctx
              (lambda (ws we ps pe v)
                (multiple-value-bind (n pos) (event-position ctx ws ps)
                  (unless (funcall pred n pos)
                    (funcall emit ws we ps pe v))))))
    nil nil)
   p))

;;; Reflection and rotation

(defun mirrored (p sum s e ctx emit)
  "Query P over [SUM - E, SUM - S) and emit its events mirrored about SUM/2:
a time t becomes SUM - t, so a whole or part [a, b) becomes [SUM - b, SUM - a)."
  (%query p (- sum e) (- sum s) ctx
          (lambda (ws we ps pe v)
            (funcall emit
                     (and we (- sum we)) (and ws (- sum ws))
                     (- sum pe) (- sum ps) v))))

(defun rev (p &key over)
  "Return P played backwards. A phrase is reversed whole: its wholes and parts
are mirrored about the middle of the phrase, and it keeps its length. An
endless pattern has each cycle reversed, mirrored about the middle of the
cycle; with OVER, a positive rational number of beats, each OVER-beat span
from beat 0 is reversed instead. The result of an endless pattern is endless.
OVER with a phrase signals PATTERN-ERROR, OVER not positive BAD-SPAN, and a
float OVER TIME-NOT-RATIONAL. P is made a pattern by TO-PATTERN.

Examples:
(mapcar #'event-value (query (rev (seq 1 2 3)) 0 4))
=> (3 2 1)
(mapcar #'event-value (query (rev (seq 1 (seq 2 3))) 0 4))
=> (3 2 1)
(let ((p (rev (phrase (seq 1 2) 3))))
  (list (phrase-length p) (query p 0 4)))
=> (3 (#<EVENT 2 whole [0, 1) part [0, 1)> #<EVENT 1 whole [1, 3) part [1, 3)>))
(mapcar #'event-value (query (rev (slow 2 (seq 1 2 3 4))) 0 8))
=> (2 1 4 3)
(mapcar #'event-value (query (rev (slow 2 (seq 1 2 3 4)) :over 8) 0 8))
=> (4 3 2 1)
(handler-case (rev (phrase (seq 1 2) 4) :over 2)
  (pattern-error () :signalled))
=> :SIGNALLED"
  (let* ((p (to-pattern p))
         (length (pattern-length p)))
    (when over
      (when length
        (error 'pattern-error
               :value over
               :detail "rev's :over applies only to an endless pattern; a phrase is reversed whole"))
      (check-time over)
      (unless (plusp over)
        (error 'bad-span :value over :detail "rev's :over must be a positive rational")))
    (cond
      (length
       (%make-pattern
        (lambda (start end ctx emit)
          (let ((qs (max start 0))
                (qe (min end length)))
            (when (< qs qe)
              (mirrored p length qs qe ctx emit))))
        (length-meta length) nil))
      (over
       (%make-pattern
        (lambda (start end ctx emit)
          ;; Span j is [j OVER, (j + 1) OVER); a zero-width query samples the
          ;; span containing START.
          (loop for j = (floor start over) then (1+ j)
                for from = (* j over)
                for to = (+ from over)
                do (mirrored p (+ from to) (max start from) (min end to) ctx emit)
                while (< to end)))
        nil nil))
      (t
       (%make-pattern
        (lambda (start end ctx emit)
          (each-cycle-piece
           (lambda (n s e)
             (mirrored p (+ (cycle-start ctx n) (cycle-end ctx n)) s e ctx emit))
           ctx start end))
        nil nil)))))

(defun iter-by (n p direction what)
  (check-count n what)
  (let ((p (to-pattern p)))
    (keep-length
     (%make-pattern
      (lambda (start end ctx emit)
        (each-cycle-piece
         (lambda (c s e)
           (with-source-shift p (* direction (cycle-length-of ctx c) (/ (mod c n) n))
                              s e ctx emit))
         ctx start end))
      nil (pattern-ordered p))
     p)))

(defun iter (n p)
  "Return P with cycle c starting (mod c N)/N of a cycle later in the
pattern. N must be a positive integer, else PATTERN-ERROR is signalled. Cycle
c plays source cycle c, shifted: it shows the source from (mod c N)/N of a
cycle into cycle c, and so on into cycle c+1. For a pattern that varies by
cycle this differs from Tidal's slowcat-based code, which steps through source
cycles N times more slowly; it matches Tidal's documentation of iter.

Examples:
(mapcar #'event-value (query (iter 4 (seq 1 2 3 4)) 0 16))
=> (1 2 3 4 2 3 4 1 3 4 1 2 4 1 2 3)"
  (iter-by n p 1 "iter"))

(defun iter-back (n p)
  "Return P like ITER, but with cycle c starting (mod c N)/N of a cycle
earlier. N is as for ITER.

Examples:
(mapcar #'event-value (query (iter-back 4 (seq 1 2 3 4)) 0 16))
=> (1 2 3 4 4 1 2 3 3 4 1 2 2 3 4 1)"
  (iter-by n p -1 "iter-back"))

;;; Conditions on the cycle

(defun every-n (n fn p &key (offset 0))
  "Return P with FN applied to it in the cycles c where (mod (- c OFFSET) N)
is 0. FN is called once, with P (a phrase without its length, so FN works
cycle by cycle), and its result is made a pattern by TO-PATTERN; a phrase
keeps its length. N must be a positive integer and OFFSET an integer, else
PATTERN-ERROR is signalled.

Examples:
(mapcar #'event-value (query (every-n 2 #'rev (seq 1 2)) 0 12))
=> (2 1 1 2 2 1)
(mapcar #'event-value (query (every-n 2 #'rev (seq 1 2) :offset 1) 0 12))
=> (1 2 2 1 1 2)"
  (check-count n "every-n")
  (check-integer offset "every-n offset")
  (let ((p (to-pattern p)))
    (per-cycle p (to-pattern (funcall fn (drop-length p)))
               (lambda (c) (zerop (mod (- c offset) n))))))

(defun when-cycle (pred fn p)
  "Return P with FN applied to it in the cycles c where (PRED c) is true. PRED
takes the cycle number, an integer. FN is called once, with P (a phrase
without its length, so FN works cycle by cycle), and its result is made a
pattern by TO-PATTERN; a phrase keeps its length.

Examples:
(mapcar #'event-value (query (when-cycle #'oddp #'rev (seq 1 2)) 0 12))
=> (1 2 2 1 1 2)"
  (let ((p (to-pattern p)))
    (per-cycle p (to-pattern (funcall fn (drop-length p))) pred)))

(defun whenmod (a b fn p)
  "Return P with FN applied to it in the cycles c where (mod c A) >= B. A
must be a positive integer and B an integer, else PATTERN-ERROR is signalled.
FN is called once, with P (a phrase without its length, so FN works cycle by
cycle), and its result is made a pattern by TO-PATTERN; a phrase keeps its
length.

Examples:
(mapcar #'event-value (query (whenmod 4 2 #'rev (seq 1 2)) 0 16))
=> (1 2 1 2 2 1 2 1)"
  (check-count a "whenmod")
  (check-integer b "whenmod")
  (let ((p (to-pattern p)))
    (per-cycle p (to-pattern (funcall fn (drop-length p)))
               (lambda (c) (>= (mod c a) b)))))

(defun palindrome (p)
  "Return the phrase P followed by (rev P), the whole phrase backwards, as a
phrase of twice the length. An endless P plays P in even cycles and (rev P)
in odd ones. Cycle c plays source cycle c, so a pattern that varies by cycle
plays its own cycles in order. For such patterns this differs from Tidal's
slowcat-based code, which plays source cycle (floor c 2) in both; it matches
Tidal's documentation of palindrome and Strudel's palindrome.

Examples:
(mapcar #'event-value (query (palindrome (seq 1 2 3)) 0 12))
=> (1 2 3 3 2 1 1 2 3)
(let ((p (palindrome (phrase (seq 1 2 3 4) 4))))
  (list (phrase-length p) (mapcar #'event-value (query p 0 8))))
=> (8 (1 2 3 4 4 3 2 1))"
  (let ((p (to-pattern p)))
    (if (pattern-length p)
        (then p (rev p))
        (per-cycle p (rev p) #'oddp))))

;;; Layering

(defun superimpose (fn p)
  "Return P stacked with (FN P). FN is called once, with P, and its result
is made a pattern by TO-PATTERN.

Examples:
(mapcar #'event-value
        (query (superimpose (lambda (p) (!+! p 10)) (seq 1 2)) 0 4))
=> (1 11 2 12)"
  (let ((p (to-pattern p)))
    (keep-length (stack p (to-pattern (funcall fn p))) p)))

(defun off (amount fn p)
  "Return P stacked with (FN (shift AMOUNT P)): the copy moved later by
AMOUNT beats, a rational or a pattern of them, before FN is applied. FN is
called once, with the shifted pattern. Events of the shifted copy that began
before the query span show with their parts clipped to it. A phrase P keeps
its length, the copy cut at its end, unless AMOUNT is a pattern: then the
result is endless.

Examples:
(query (off 1/2 #'identity (pure :a)) 0 4)
=> (#<EVENT :A whole [-7/2, 1/2) part [0, 1/2)> #<EVENT :A whole [0, 4) part [0, 4)> #<EVENT :A whole [1/2, 9/2) part [1/2, 4)>)
(mapcar #'event-value
        (query (off 1 (lambda (p) (!+! p 10)) (seq 1 2)) 0 4))
=> (1 12 11 2 12)"
  (let ((result (superimpose (lambda (q) (funcall fn (shift amount q))) p)))
    (if (pattern-p amount) (drop-length result) result)))

;;; Subdividing

(defun ply (n p)
  "Return P with each event repeated N times within its whole, as N equal
events. N is a positive integer or a pattern of them, applied with an inner
BIND; any other N signals PATTERN-ERROR. A continuous event is left as it
is. P is made a pattern by TO-PATTERN. A phrase keeps its length, unless N is
a pattern: then the result is endless.

Examples:
(query (ply 2 (seq 1 2)) 0 4)
=> (#<EVENT 1 whole [0, 1) part [0, 1)> #<EVENT 1 whole [1, 2) part [1, 2)> #<EVENT 2 whole [2, 3) part [2, 3)> #<EVENT 2 whole [3, 4) part [3, 4)>)
(mapcar #'event-value (query (ply (seq 1 2) (seq :a :b)) 0 4))
=> (:A :B :B)
(query (ply 2 saw) 0 4)
=> (#<EVENT 0.5d0 continuous part [0, 4)>)"
  (if (pattern-p n)
      (let ((p (to-pattern p)))
        (bind n (lambda (k) (ply k p)) :mode :inner))
      (ply-by n p)))

(defun ply-by (n p)
  (check-count n "ply")
  (let ((p (to-pattern p)))
    (if (= n 1)
        p
        (%make-pattern
         (lambda (start end ctx emit)
           (%query p start end ctx
                   (lambda (ws we ps pe v)
                     (if (null ws)
                         (funcall emit ws we ps pe v)
                         (let ((d (/ (- we ws) n)))
                           (dotimes (i n)
                             (let* ((sub-start (+ ws (* i d)))
                                    (sub-end (+ sub-start d))
                                    (lo (max ps sub-start))
                                    (hi (min pe sub-end)))
                               (when (or (< lo hi)
                                         (and (= ps pe) (<= sub-start ps)
                                              (< ps sub-end)))
                                 (funcall emit sub-start sub-end lo hi v)))))))))
         (length-meta (pattern-length p)) nil))))

(defun linger (fraction p)
  "Return P with the first FRACTION of each cycle repeated to fill it; a
negative FRACTION takes the last |FRACTION| of the cycle instead. FRACTION is
a nonzero rational with |FRACTION| <= 1, else BAD-SPAN is signalled. A whole
that reaches past the repeated part keeps its extent.

Examples:
(mapcar #'event-value (query (linger 1/4 (seq 1 2 3 4 5 6 7 8)) 0 4))
=> (1 2 1 2 1 2 1 2)
(mapcar #'event-value (query (linger -1/2 (seq 1 2 3 4)) 0 4))
=> (3 4 3 4)
(handler-case (linger 0 (seq 1)) (bad-span () :signalled))
=> :SIGNALLED"
  (check-time fraction)
  (when (or (zerop fraction) (> (abs fraction) 1))
    (error 'bad-span :value fraction
                     :detail "linger needs a nonzero fraction between -1 and 1"))
  (let ((p (to-pattern p)))
    (keep-length
     (%make-pattern
      (lambda (start end ctx emit)
        (each-cycle-piece
         (lambda (n s e)
           (let* ((cs (cycle-start ctx n))
                  (ce (cycle-end ctx n))
                  (len (* (abs fraction) (- ce cs)))
                  (from (if (minusp fraction) (- ce len) cs)))
             (loop for k = (floor (- s cs) len) then (1+ k)
                   for rep-start = (+ cs (* k len))
                   for rep-end = (+ rep-start len)
                   do (with-source-shift p (- from rep-start)
                        (max s rep-start) (min e rep-end) ctx emit)
                   while (< rep-end e))))
         ctx start end))
      nil nil)
     p)))

;;; Applying a function to part of a cycle

(defun within (start end fn p)
  "Return P with FN applied to the events whose whole starts at a position
in the cycle within [START, END), given as fractions of a cycle (rationals);
the other events are unchanged. For a continuous event the part start counts.
FN is called once, with P (a phrase without its length, so FN works cycle by
cycle), and its result is made a pattern by TO-PATTERN; a phrase keeps its
length.

Examples:
(mapcar #'event-value
        (query (within 1/2 1 (lambda (p) (!+! p 10)) (seq 1 2 3 4)) 0 4))
=> (1 2 13 14)"
  (check-time start)
  (check-time end)
  (let ((p (to-pattern p)))
    (select-by-position p (to-pattern (funcall fn (drop-length p)))
                        (lambda (n pos)
                          (declare (ignore n))
                          (and (<= start pos) (< pos end))))))

(defun chunk (n fn p)
  "Return P with FN applied, in cycle c, to the (mod c N)-th of N equal parts
of the cycle, from 0, chosen by whole start. N must be a positive integer,
else PATTERN-ERROR is signalled. FN is called once, with P (a phrase without
its length, so FN works cycle by cycle), and its result is made a pattern by
TO-PATTERN; a phrase keeps its length.

Examples:
(mapcar #'event-value
        (query (chunk 4 (lambda (p) (!+! p 10)) (seq 1 2 3 4)) 0 16))
=> (11 2 3 4 1 12 3 4 1 2 13 4 1 2 3 14)"
  (check-count n "chunk")
  (let ((p (to-pattern p)))
    (select-by-position p (to-pattern (funcall fn (drop-length p)))
                        (lambda (c pos)
                          (= (floor (* pos n)) (mod c n))))))

(defun check-swing-amount (s)
  "Check that S is an exact rational in [0, 1)."
  (check-time s)
  (when (or (minusp s) (>= s 1))
    (error 'bad-span :value s
                     :detail (format nil "swing amount must be in [0, 1), got ~S" s)))
  s)

(defun check-swing-subdivision (sub)
  "Check that SUB is a positive exact rational."
  (check-time sub)
  (unless (plusp sub)
    (error 'bad-span :value sub
                     :detail (format nil "swing subdivision must be positive, got ~S" sub)))
  sub)

(defun swing-warp (amount subdivision time)
  "Warp TIME within each SUBDIVISION-beat grid starting at 0 by swing AMOUNT
(an exact rational in [0, 1)). The first half of each subdivision is stretched
and the second half compressed so the midpoint moves to (1 + AMOUNT)/2 of
SUBDIVISION, while subdivision boundaries stay fixed.

Examples:
(swing-warp 1/3 1 1/2)
=> 2/3
(swing-warp 1/2 1 1/2)
=> 3/4"
  (check-swing-amount amount)
  (check-swing-subdivision subdivision)
  (check-time time)
  (if (zerop amount)
      time
      (let* ((rem (mod time subdivision))
             (base (- time rem))
             (half (/ subdivision 2))
             (off (* (/ (+ 1 amount) 2) subdivision)))
        (if (< rem half)
            (+ base (* rem (+ 1 amount)))
            (+ base off (* (- rem half) (- 1 amount)))))))

(defun swing-unwarp (amount subdivision time)
  "Return the unwarped time corresponding to warped TIME under SWING-WARP with
swing AMOUNT (in [0, 1)) and SUBDIVISION.

Examples:
(swing-unwarp 1/3 1 2/3)
=> 1/2
(swing-unwarp 1/2 1 3/4)
=> 1/2"
  (check-swing-amount amount)
  (check-swing-subdivision subdivision)
  (check-time time)
  (if (zerop amount)
      time
      (let* ((rem (mod time subdivision))
             (base (- time rem))
             (half (/ subdivision 2))
             (off (* (/ (+ 1 amount) 2) subdivision)))
        (if (< rem off)
            (+ base (/ rem (+ 1 amount)))
            (+ base half (/ (- rem off) (- 1 amount)))))))

(defun swing-subdivision (p amt sub cs s e ctx emit)
  (check-swing-amount amt)
  (let ((us (+ cs (swing-unwarp amt sub (- s cs))))
        (ue (+ cs (swing-unwarp amt sub (- e cs)))))
    (%query p us ue ctx
            (lambda (ws we ps pe v)
              (funcall emit
                       (and ws (+ cs (swing-warp amt sub (- ws cs))))
                       (and we (+ cs (swing-warp amt sub (- we cs))))
                       (+ cs (swing-warp amt sub (- ps cs)))
                       (+ cs (swing-warp amt sub (- pe cs)))
                       v)))))

(defun swing-by (amount n p)
  "Return P with time warped within each of N equal subdivisions of the cycle
using SWING-WARP. AMOUNT is an exact rational in [0, 1) or a pattern of them
(sampled at each subdivision start): 0 is straight, 1/3 puts the offbeat at
2/3 of the subdivision (triplet feel), and 1/2 puts it at 3/4. Both start and
end of every event's whole and part pass through the warp, so swung notes keep
no gaps and no overlaps. N must be a positive integer. A phrase keeps its
length unless AMOUNT is a pattern, in which case the result is endless.

Unlike Tidal's swingBy (which shifts the second half by a fraction of the whole
subdivision), AMOUNT here is a fraction of the offbeat's own half-subdivision
slot (twice Tidal's unit).

Examples:
(query (swing-by 1/3 4 (fast 2 (seq 60 62 64 67))) 0 2)
=> (#<EVENT 60 whole [0, 2/3) part [0, 2/3)> #<EVENT 62 whole [2/3, 1) part [2/3, 1)> #<EVENT 64 whole [1, 5/3) part [1, 5/3)> #<EVENT 67 whole [5/3, 2) part [5/3, 2)>)"
  (check-count n "swing-by")
  (unless (pattern-p amount)
    (check-swing-amount amount))
  (let* ((p (to-pattern p))
         (result
           (%make-pattern
            (lambda (start end ctx emit)
              (each-cycle-piece
               (lambda (c s e)
                 (let* ((cs (cycle-start ctx c))
                        (ce (cycle-end ctx c))
                        (sub (/ (- ce cs) n)))
                   (if (= s e)
                       (let* ((j (floor (- s cs) sub))
                              (sub-start (+ cs (* j sub)))
                              (sub-end (+ sub-start sub)))
                         (if (pattern-p amount)
                             (%query amount sub-start sub-end ctx
                                     (lambda (ws we ps pe amt)
                                       (declare (ignore we))
                                       (when (or (null ws) (and (<= ps sub-start) (< sub-start pe)))
                                         (swing-subdivision p amt sub cs s e ctx emit))))
                             (swing-subdivision p amount sub cs s e ctx emit)))
                       (loop for j = (floor (- s cs) sub) then (1+ j)
                             for sub-start = (+ cs (* j sub))
                             for sub-end = (+ sub-start sub)
                             for qs = (max s sub-start)
                             for qe = (min e sub-end)
                             while (< sub-start e)
                             do (if (pattern-p amount)
                                    (%query amount sub-start sub-end ctx
                                            (lambda (ws we ps pe amt)
                                              (declare (ignore we))
                                              (when (or (null ws) (and (<= ps sub-start) (< sub-start pe)))
                                                (swing-subdivision p amt sub cs qs qe ctx emit))))
                                    (swing-subdivision p amount sub cs qs qe ctx emit))))))
               ctx start end))
            nil nil)))
    (if (pattern-p amount) result (keep-length result p))))

;;; Fields

(defun nudge (amount p)
  "Return P with the field :nudge set to AMOUNT, a rational number of beats,
in every value. Every value must be a fields map, else FIELDS-ERROR is
signalled when the pattern is queried. A float AMOUNT signals
TIME-NOT-RATIONAL. The events of P do not move; the renderer applies the
nudge. A phrase keeps its length.

Examples:
(query (nudge 1/8 (seq (fields :note 60) (fields :note 62))) 0 4)
=> (#<EVENT #<FIELDS :NOTE 60 :NUDGE 1/8> whole [0, 2) part [0, 2)> #<EVENT #<FIELDS :NOTE 62 :NUDGE 1/8> whole [2, 4) part [2, 4)>)
(handler-case (query (nudge 1/8 (seq 60)) 0 4) (fields-error () :signalled))
=> :SIGNALLED"
  (check-time amount)
  (let ((nudge-fields (fields :nudge amount)))
    (pmap (lambda (v)
            (unless (fields-p v)
              (error 'fields-error :value v
                                   :detail "nudge needs fields values"))
            (merge-fields v nudge-fields))
          p)))
