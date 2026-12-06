;;;; Joins and patterned arguments.
;;;;
;;;; bind maps each event value of a pattern to a pattern and joins the
;;;; results, with Tidal's four joins: innerJoin, outerJoin, squeezeJoin and
;;;; unwrap. fast, slow and shift take a pattern of rationals through an inner
;;;; bind (Tidal's tParam). Every join emits out of order, so its patterns are
;;;; unordered and do-events sorts them.

(in-package #:nami-patterns)

(defun sect-whole (a-start a-end b-start b-end)
  "The intersection of two wholes as (values start end), or nil nil when
either is continuous. The caller checks start < end."
  (if (and a-start b-start)
      (values (max a-start b-start) (min a-end b-end))
      (values nil nil)))

(defun bind-inner (outer fn)
  "Wholes from the inner patterns: each inner pattern is queried over its
outer event's part, and its events are kept as they are."
  (%make-pattern
   (lambda (start end ctx emit)
     (%query outer start end ctx
             (lambda (ows owe ops ope ov)
               (declare (ignore ows owe))
               (%query (to-pattern (funcall fn ov)) ops ope ctx emit))))
   nil nil))

(defun bind-outer (outer fn)
  "Wholes from the outer events: each inner pattern is sampled where its
outer whole starts (where its part starts, for a continuous outer event). Each
discrete inner event active there gives an event with the outer whole and
part. A continuous inner event is sampled by a zero-width query at that point,
so a signal gives its value at the start, not over the whole."
  (%make-pattern
   (lambda (start end ctx emit)
     (%query outer start end ctx
             (lambda (ows owe ops ope ov)
               (let ((at (or ows ops))
                     (inner (to-pattern (funcall fn ov))))
                 (%query inner at (or owe ope) ctx
                         (lambda (iws iwe ips ipe iv)
                           (declare (ignore iwe ipe))
                           (when (and iws (= ips at))
                             (funcall emit ows owe ops ope iv))))
                 (%query inner at at ctx
                         (lambda (iws iwe ips ipe iv)
                           (declare (ignore iwe ips ipe))
                           (unless iws
                             (funcall emit ows owe ops ope iv))))))))
   nil nil))

(defun bind-mix (outer fn)
  "Tidal's unwrap: the whole is the intersection of the outer and inner
wholes (continuous when either is), the part the intersection of the parts."
  (%make-pattern
   (lambda (start end ctx emit)
     (%query outer start end ctx
             (lambda (ows owe ops ope ov)
               (%query (to-pattern (funcall fn ov)) ops ope ctx
                       (lambda (iws iwe ips ipe iv)
                         (multiple-value-bind (ws we) (sect-whole ows owe iws iwe)
                           (when (or (null ws) (< ws we))
                             (funcall emit ws we ips ipe iv))))))))
   nil nil))

(defun bind-squeeze (outer fn)
  "Each inner pattern's cycle (the cycle containing the outer whole's start) is
compressed into the outer whole. An inner whole that leaves its cycle is cut
to the outer whole."
  (%make-pattern
   (lambda (start end ctx emit)
     (%query outer start end ctx
             (lambda (ows owe ops ope ov)
               (let* ((from (or ows ops))
                      (to (or owe ope))
                      (cn (cycle-of ctx from))
                      (len (cycle-length-of ctx cn))
                      (base (cycle-start ctx cn))
                      (scale (/ len (- to from))) ; inner beats per outer beat
                      (inner (to-pattern (funcall fn ov))))
                 (flet ((in (time) (+ base (* (- time from) scale)))
                        (out (time) (+ from (/ (- time base) scale))))
                   (%query inner (in ops) (in ope) ctx
                           (lambda (iws iwe ips ipe iv)
                             (multiple-value-bind (ws we)
                                 (if (and ows iws)
                                     (sect-whole ows owe (out iws) (out iwe))
                                     (values nil nil))
                               (when (or (null ws) (< ws we))
                                 (funcall emit ws we (out ips) (out ipe) iv))))))))))
   nil nil))

(defun bind (p fn &key (mode :inner))
  "The events of P with each value v replaced by the events of the pattern
(FN v) (a plain value is (pure v); a function signals fields-error), joined as
in Tidal. MODE says whose wholes the result has:
  :inner   the inner patterns' (innerJoin);
  :outer   the outer events' (outerJoin); the inner pattern is sampled at the
           start of each outer whole;
  :squeeze each inner pattern's cycle is compressed into its outer event's
           whole (squeezeJoin);
  :mix     the intersection of the outer and inner wholes (unwrap)."
  (let ((p (to-pattern p))
        (fn (coerce fn 'function)))
    (ecase mode
      (:inner (bind-inner p fn))
      (:outer (bind-outer p fn))
      (:squeeze (bind-squeeze p fn))
      (:mix (bind-mix p fn)))))

(defun join (pp &key (mode :inner))
  "A pattern of patterns PP flattened: bind with the identity."
  (bind pp #'identity :mode mode))

;;; Patterned arguments

(defun fast (factor p)
  "P sped up by FACTOR about beat 0. FACTOR is a rational >= 0 (0 gives
silence) or a pattern of them, applied with an inner bind."
  (if (pattern-p factor)
      (let ((p (to-pattern p)))
        (bind factor (lambda (f) (%fast f p)) :mode :inner))
      (%fast factor p)))

(defun slow (factor p)
  "P slowed down by FACTOR about beat 0. FACTOR is a rational >= 0 (0 gives
silence) or a pattern of them, applied with an inner bind."
  (if (pattern-p factor)
      (let ((p (to-pattern p)))
        (bind factor (lambda (f) (%slow f p)) :mode :inner))
      (%slow factor p)))

(defun shift (amount p)
  "P moved later by AMOUNT beats (earlier when negative). AMOUNT is a
rational or a pattern of them, applied with an inner bind."
  (if (pattern-p amount)
      (let ((p (to-pattern p)))
        (bind amount (lambda (a) (%shift a p)) :mode :inner))
      (%shift amount p)))
