;;;; Sequencing, stacking and finite passages.
;;;;
;;;; seq, cat and timecat place their children in cycles through the cycle
;;;; API only (cycle-start, cycle-end, map-cycles), so they assume nothing
;;;; about cycles beyond what it returns. They are ORDERED when every child is:
;;;; the parts of one child's events lie inside that child's slot (or cycle),
;;;; slots of one cycle are disjoint and in increasing order, and cycles come
;;;; in increasing order, so the emission order is the query order.
;;;;
;;;; A passage is a pattern whose meta plist holds :length (beats). Meta is
;;;; always read as a plist, and the patterns built here start a fresh one,
;;;; since their structure differs from their inputs'.

(in-package #:nami-patterns)

;;; Slotted sequences

(defun slotted (children fractions)
  "A pattern that, in each cycle, plays child i in the slot given by
FRACTIONS (a list of (start . end) fractions of the cycle). Child i plays its
own cycle n, mapped linearly onto the slot."
  (let ((children (coerce children 'simple-vector))
        (fractions (coerce fractions 'simple-vector)))
    (%make-pattern
     (lambda (start end ctx emit)
       (map-cycles
        (lambda (n s e)
          (let* ((cs (cycle-start ctx n))
                 (clen (- (cycle-end ctx n) cs)))
            (dotimes (i (length children))
              (let* ((f (svref fractions i))
                     (ss (+ cs (* clen (car f))))
                     (se (+ cs (* clen (cdr f))))
                     (qs (max s ss))
                     (qe (min e se)))
                (when (< qs qe)
                  (let ((scale (/ clen (- se ss))))
                    (flet ((back (time) (+ ss (/ (- time cs) scale))))
                      (declare (inline back))
                      (%query (svref children i)
                              (+ cs (* (- qs ss) scale))
                              (+ cs (* (- qe ss) scale))
                              ctx
                              (lambda (ws we ps pe v)
                                (funcall emit
                                         (and ws (back ws)) (and we (back we))
                                         (back ps) (back pe) v))))))))))
        ctx start end))
     nil
     (every #'pattern-ordered children))))

(defun seq (&rest ps)
  "Return the patterns PS in equal slots of each cycle. Child i of k plays its
own cycle n, mapped onto the i-th k-th of cycle n. Wholes that extend past the
slot keep their mapped extent; parts are clipped to the slot and the query.
Arguments that are not patterns are made so by TO-PATTERN. With no arguments
the result is silence; with one, that pattern.

Examples:
(query (seq :a :b) 0 4)
=> (#<EVENT :A whole [0, 2) part [0, 2)> #<EVENT :B whole [2, 4) part [2, 4)>)
(mapcar #'event-part-start (query (seq :a :b :c) 0 4))
=> (0 4/3 8/3)"
  (let* ((children (mapcar #'to-pattern ps))
         (k (length children)))
    (cond ((zerop k) silence)
          ((= k 1) (first children))
          (t (slotted children
                      (loop for i below k collect (cons (/ i k) (/ (1+ i) k))))))))

(defun fastcat (&rest ps)
  "Return the patterns PS in equal slots of each cycle: an alias of SEQ.

Examples:
(mapcar #'event-value (query (fastcat :a :b :c) 0 4))
=> (:A :B :C)"
  (apply #'seq ps))

(defun timecat (&rest weight-pattern-pairs)
  "Return a pattern like SEQ, with slot widths proportional to the positive
rational weights: (timecat w1 p1 w2 p2 ...). A missing pattern, or a weight
that is not positive, signals PATTERN-ERROR or BAD-SPAN. With no arguments the
result is silence.

Examples:
(mapcar #'event-part-end (query (timecat 3 :a 1 :b) 0 4))
=> (3 4)
(mapcar #'event-value (query (timecat 3 :a 1 :b) 0 4))
=> (:A :B)"
  (when (oddp (length weight-pattern-pairs))
    (error 'pattern-error :value weight-pattern-pairs
                          :detail "timecat takes weight and pattern pairs"))
  (let ((weights '()) (children '()))
    (loop for (w p) on weight-pattern-pairs by #'cddr
          do (check-time w)
             (unless (plusp w)
               (error 'bad-span :value w :detail "timecat weights must be positive"))
             (push w weights)
             (push (to-pattern p) children))
    (setf weights (nreverse weights) children (nreverse children))
    (if (null children)
        silence
        (let ((total (reduce #'+ weights))
              (acc 0))
          (slotted children
                   (loop for w in weights
                         collect (prog1 (cons (/ acc total) (/ (+ acc w) total))
                                   (incf acc w))))))))

(defun cat (&rest ps)
  "Return the patterns PS one per cycle, in turn (Tidal's slowcat). In cycle
n, child i = n mod k plays its cycle m = floor((n - i) / k), shifted so that
its cycle m lands on cycle n. With no arguments the result is silence; with
one, that pattern.

Examples:
(mapcar #'event-value (query (cat :a :b) 0 16))
=> (:A :B :A :B)
(mapcar #'event-part-start (query (cat :a :b) 0 16))
=> (0 4 8 12)"
  (let* ((children (coerce (mapcar #'to-pattern ps) 'simple-vector))
         (k (length children)))
    (cond ((zerop k) silence)
          ((= k 1) (svref children 0))
          (t (%make-pattern
              (lambda (start end ctx emit)
                (map-cycles
                 (lambda (n s e)
                   (let* ((i (mod n k))
                          (m (floor (- n i) k))
                          (shift (- (cycle-start ctx n) (cycle-start ctx m))))
                     (%query (svref children i) (- s shift) (- e shift) ctx
                             (lambda (ws we ps pe v)
                               (funcall emit
                                        (and ws (+ ws shift)) (and we (+ we shift))
                                        (+ ps shift) (+ pe shift) v)))))
                 ctx start end))
              nil
              (every #'pattern-ordered children))))))

(defun stack (&rest ps)
  "Return all of the patterns PS at once. Events whose parts start together
stay in argument order. With no arguments the result is silence; with one,
that pattern.

Examples:
(mapcar #'event-value (query (stack :a :b) 0 4))
=> (:A :B)
(length (query (stack (seq :a :b) (seq :c :d)) 0 4))
=> 4"
  (let ((children (mapcar #'to-pattern ps)))
    (case (length children)
      (0 silence)
      (1 (first children))
      (t (%make-pattern
          (lambda (start end ctx emit)
            (dolist (c children)
              (%query c start end ctx emit)))
          nil nil)))))

;;; Passages

(defun passage-length (x)
  "Return the length in beats of the passage X. Signal PATTERN-ERROR when X is
not a passage. Transformations keep or change the length; see PASSAGE.

Examples:
(passage-length (passage (seq :a :b) 3))
=> 3
(handler-case (passage-length (pure 1)) (pattern-error () :not-a-passage))
=> :NOT-A-PASSAGE"
  (let ((len (and (pattern-p x) (getf (pattern-meta x) :length))))
    (unless len
      (error 'pattern-error :value x
                            :detail "expected a passage (a pattern with a length)"))
    len))

(defun check-length (length)
  (check-time length)
  (unless (plusp length)
    (error 'bad-span :value length
                     :detail "a passage length must be a positive rational"))
  length)

(defun passage (p length)
  "Return P as a finished piece of LENGTH beats (a rational > 0): every
event's whole and part are clipped to [0, LENGTH), and events outside are
dropped. The result is a pattern whose meta holds :LENGTH. P is made a pattern
by TO-PATTERN. A LENGTH that is not positive signals BAD-SPAN.

The length survives transformation. The ! operators, COMBINE, PMAP, AS-FIELD,
STRUCTURE-ONLY and NUDGE keep the length of the side whose structure is kept;
with structure from both sides, the shorter of two lengths, or the one there
is. FAST and SLOW by a number scale it, and SHIFT by a number changes it by
the amount (a negative amount cuts the start; with no length left, the result
is silence). REV reverses the whole passage. The other transformations keep
the length, cutting at its end any event they move past it. A patterned
amount (FAST, SLOW, SHIFT, PLY, OFF, SWING-BY, SEGMENT) makes the result
endless.

Examples:
(query (passage (seq :a :b) 3) 0 8)
=> (#<EVENT :A whole [0, 2) part [0, 2)> #<EVENT :B whole [2, 3) part [2, 3)>)
(pattern-meta (passage (seq :a :b) 3))
=> (:LENGTH 3)
(passage-length (fast 2 (!> (passage (euclid 3 8) 4) (fields :note 60))))
=> 2
(pattern-meta (fast (seq 1 2) (passage (seq :a :b) 4)))
=> NIL"
  (check-length length)
  (clip-to-length (to-pattern p) length))

(defun then (&rest passages)
  "Return the passages in sequence, each shifted by the sum of the lengths
before it, as a passage whose length is the sum. At least one passage is
required, else PATTERN-ERROR is signalled; an argument that is not a passage
signals it too.

Examples:
(let ((p (then (passage (pure :a) 4) (passage (pure :b) 2))))
  (list (passage-length p)
        (mapcar #'event-value (query p 0 8))
        (mapcar #'event-part-start (query p 0 8))))
=> (6 (:A :B) (0 4))"
  (when (null passages)
    (error 'pattern-error :detail "then needs at least one passage"))
  (let ((total 0)
        (shifted '()))
    (dolist (p passages)
      (push (shift total (clip-to-length p (passage-length p))) shifted)
      (incf total (passage-length p)))
    (clip-to-length (apply #'stack (nreverse shifted)) total)))

(defun par (&rest passages)
  "Return the passages in parallel, as a passage whose length is the longest.
At least one passage is required, else PATTERN-ERROR is signalled; an argument
that is not a passage signals it too.

Examples:
(let ((p (par (passage (pure :a) 4) (passage (pure :b) 2))))
  (list (passage-length p)
        (mapcar #'event-value (query p 0 8))
        (mapcar #'event-part-end (query p 0 8))))
=> (4 (:A :B) (4 2))"
  (when (null passages)
    (error 'pattern-error :detail "par needs at least one passage"))
  (clip-to-length (apply #'stack passages)
                  (reduce #'max (mapcar #'passage-length passages))))

(defun fit (length passage)
  "Return PASSAGE with time scaled so that it lasts LENGTH beats, a positive
rational, as a passage of that length.

Examples:
(let ((p (fit 2 (passage (seq :a :b) 4))))
  (list (passage-length p)
        (mapcar #'event-part-start (query p 0 4))))
=> (2 (0 1))"
  (check-length length)
  (clip-to-length (fast (/ (passage-length passage) length) passage) length))

(defun loop-passage (passage)
  "Return an infinite pattern repeating PASSAGE every PASSAGE-LENGTH beats
from beat 0, and before it.

Examples:
(let ((p (loop-passage (passage (seq :a :b) 4))))
  (list (mapcar #'event-value (query p 0 8))
        (mapcar #'event-value (query p -4 0))))
=> ((:A :B :A :B) (:A :B))"
  (let ((len (passage-length passage)))
    (%make-pattern
     (lambda (start end ctx emit)
       (loop for j = (floor start len) then (1+ j)
             for off = (* j len)
             while (< off end)
             do (flet ((back (time) (+ time off)))
                  (declare (inline back))
                  (%query passage
                          (- (max start off) off) (- (min end (+ off len)) off)
                          ctx
                          (lambda (ws we ps pe v)
                            (funcall emit
                                     (and ws (back ws)) (and we (back we))
                                     (back ps) (back pe) v))))))
     nil (pattern-ordered passage))))
