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
cycle piece is queried whole, so wholes keep their extent."
  (%make-pattern
   (lambda (start end ctx emit)
     (each-cycle-piece
      (lambda (n s e)
        (%query (if (funcall chooser n) q p) s e ctx emit))
      ctx start end))
   nil
   (and (pattern-ordered p) (pattern-ordered q))))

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
n at position pos for which (PRED n pos) is true, and the other events of P."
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
   nil nil))

;;; Reflection and rotation

(defun rev (p)
  "P with each cycle played backwards."
  (let ((p (to-pattern p)))
    (%make-pattern
     (lambda (start end ctx emit)
       (each-cycle-piece
        (lambda (n s e)
          (let ((sum (+ (cycle-start ctx n) (cycle-end ctx n))))
            (%query p (- sum e) (- sum s) ctx
                    (lambda (ws we ps pe v)
                      (funcall emit
                               (and we (- sum we)) (and ws (- sum ws))
                               (- sum pe) (- sum ps) v)))))
        ctx start end))
     nil nil)))

(defun iter-by (n p direction what)
  (check-count n what)
  (let ((p (to-pattern p)))
    (%make-pattern
     (lambda (start end ctx emit)
       (each-cycle-piece
        (lambda (c s e)
          (with-source-shift p (* direction (cycle-length-of ctx c) (/ (mod c n) n))
                             s e ctx emit))
        ctx start end))
     nil (pattern-ordered p))))

(defun iter (n p)
  "P with cycle c starting (mod c N)/N of a cycle later in the pattern. N is a
positive integer. Cycle c plays source cycle c, shifted: it shows the source
from (mod c N)/N of a cycle into cycle c, and so on into cycle c+1. For a
pattern that varies by cycle this differs from Tidal's slowcat-based code,
which steps through source cycles N times more slowly; it matches Tidal's
documentation of iter and Strudel."
  (iter-by n p 1 "iter"))

(defun iter-back (n p)
  "Like iter, but cycle c starts (mod c N)/N of a cycle earlier."
  (iter-by n p -1 "iter-back"))

;;; Conditions on the cycle

(defun every-n (n fn p &key (offset 0))
  "FN applied to P in the cycles c where (mod (- c OFFSET) N) is 0. N is a
positive integer, OFFSET an integer."
  (check-count n "every-n")
  (check-integer offset "every-n offset")
  (let ((p (to-pattern p)))
    (per-cycle p (to-pattern (funcall fn p))
               (lambda (c) (zerop (mod (- c offset) n))))))

(defun when-cycle (pred fn p)
  "FN applied to P in the cycles c where (PRED c) is true."
  (let ((p (to-pattern p)))
    (per-cycle p (to-pattern (funcall fn p)) pred)))

(defun whenmod (a b fn p)
  "FN applied to P in the cycles c where (mod c A) >= B. A is a positive
integer, B an integer."
  (check-count a "whenmod")
  (check-integer b "whenmod")
  (let ((p (to-pattern p)))
    (per-cycle p (to-pattern (funcall fn p))
               (lambda (c) (>= (mod c a) b)))))

(defun palindrome (p)
  "P in even cycles and (rev P) in odd ones. Cycle c plays source cycle c, so a
pattern that varies by cycle plays its own cycles in order. For such patterns
this differs from Tidal's slowcat-based code, which plays source cycle (floor c
2) in both; it matches Tidal's documentation of palindrome and Strudel's
palindrome."
  (let ((p (to-pattern p)))
    (per-cycle p (rev p) #'oddp)))

;;; Layering

(defun superimpose (fn p)
  "P stacked with (FN P)."
  (let ((p (to-pattern p)))
    (stack p (to-pattern (funcall fn p)))))

(defun off (amount fn p)
  "P stacked with (FN P) moved later by AMOUNT beats (a rational or a pattern
of them)."
  (superimpose (lambda (q) (funcall fn (shift amount q))) p))

;;; Subdividing

(defun ply (n p)
  "Each event of P repeated N times within its whole, as N equal events. N is
a positive integer or a pattern of them, applied with an inner bind. A
continuous event is left as it is."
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
         nil nil))))

(defun linger (fraction p)
  "In each cycle, the first FRACTION of the cycle repeated to fill it; a
negative FRACTION takes the last |FRACTION| instead. FRACTION is a nonzero
rational, |FRACTION| <= 1. A whole that reaches past the repeated part keeps
its extent."
  (check-time fraction)
  (when (or (zerop fraction) (> (abs fraction) 1))
    (error 'bad-span :value fraction
                     :detail "linger needs a nonzero fraction between -1 and 1"))
  (let ((p (to-pattern p)))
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
     nil nil)))

;;; Applying a function to part of a cycle

(defun within (start end fn p)
  "FN applied to the events of P whose whole starts at a position in the cycle
within [START, END), as fractions of a cycle; the other events are unchanged."
  (check-time start)
  (check-time end)
  (let ((p (to-pattern p)))
    (select-by-position p (to-pattern (funcall fn p))
                        (lambda (n pos)
                          (declare (ignore n))
                          (and (<= start pos) (< pos end))))))

(defun chunk (n fn p)
  "In cycle c, FN applied to the (mod c N)-th of N equal parts of P, chosen by
whole start. N is a positive integer."
  (check-count n "chunk")
  (let ((p (to-pattern p)))
    (select-by-position p (to-pattern (funcall fn p))
                        (lambda (c pos)
                          (= (floor (* pos n)) (mod c n))))))

(defun inside (n fn p)
  "FN applied to P slowed by N, then sped up by N again."
  (fast n (to-pattern (funcall fn (slow n p)))))

(defun shift-by-cycles (amount p)
  "P moved later by AMOUNT cycles (a rational or a pattern of them), where the
length of a cycle is read from the context at each query."
  (let ((p (to-pattern p)))
    (unless (pattern-p amount) (check-time amount))
    (%make-pattern
     (lambda (start end ctx emit)
       (let ((len (cycle-length-of ctx (cycle-of ctx start))))
         (%query (shift (if (pattern-p amount)
                            (pmap (lambda (a) (* a len)) amount)
                            (* amount len))
                        p)
                 start end ctx emit)))
     nil nil)))

(defun swing-by (amount n p)
  "Every second of N equal slices of the cycle moved later by AMOUNT, a
fraction of a slice (rational or pattern): inside N (within 1/2 1 (shift
AMOUNT cycles)). A slice is a Nth of the context's cycle, whatever its length."
  (inside n (lambda (q)
              (within 1/2 1 (lambda (r) (shift-by-cycles amount r)) q))
          p))

;;; Fields

(defun nudge (amount p)
  "P with the field :nudge set to AMOUNT (beats, rational) in every value,
which must be a fields map. The structure of P does not move; the renderer
applies the nudge."
  (check-time amount)
  (let ((nudge-fields (fields :nudge amount)))
    (pmap (lambda (v)
            (unless (fields-p v)
              (error 'fields-error :value v
                                   :detail "nudge needs fields values"))
            (merge-fields v nudge-fields))
          p)))
