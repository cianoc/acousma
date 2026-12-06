;;;; Combining values: structure operators, <>, arithmetic and tuples.
;;;;
;;;; combine joins two patterns event by event with Tidal's appLeft, appRight
;;;; and appBoth. The results are unordered (a driving event's fragments are
;;;; emitted in the other side's order, and later driving events may start
;;;; earlier than those fragments' parts), so do-events sorts them.

(in-package #:nami-patterns)

(defun sect-start (a b) (max a b))
(defun sect-end (a b) (min a b))

(defun combine-driven (fn a b a-first)
  "Tidal's appLeft: the structure comes from A. For each event of A, B is
queried over A's whole (its part when A's event is continuous). Each
overlapping B event gives an event with A's whole, the intersection of the
parts, and the value (FN va vb) when A-FIRST is true. With A-FIRST false A's
value is passed second, (FN vb va), which is how :right calls it with the
roles swapped."
  (%make-pattern
   (lambda (start end ctx emit)
     (%query a start end ctx
             (lambda (ws we ps pe va)
               (let ((others '()))
                 (%query b (or ws ps) (or we pe) ctx
                         (lambda (bws bwe bps bpe vb)
                           (declare (ignore bws bwe))
                           (push (list bps bpe vb) others)))
                 (dolist (o (nreverse others))
                   (let ((s (sect-start ps (first o)))
                         (e (sect-end pe (second o))))
                     (when (< s e)
                       (funcall emit ws we s e
                                (check-value
                                 (if a-first
                                     (funcall fn va (third o))
                                     (funcall fn (third o) va)))))))))))
   nil nil))

(defun combine-both (fn a b)
  "Tidal's appBoth: the whole is the intersection of the wholes (the other
side's whole when one is continuous), the part the intersection of the parts."
  (%make-pattern
   (lambda (start end ctx emit)
     (let ((others '()))
       (%query b start end ctx
               (lambda (ws we ps pe vb) (push (list ws we ps pe vb) others)))
       (setf others (nreverse others))
       (%query a start end ctx
               (lambda (aws awe aps ape va)
                 (dolist (o others)
                   (destructuring-bind (bws bwe bps bpe vb) o
                     (let ((ps (sect-start aps bps))
                           (pe (sect-end ape bpe)))
                       (when (< ps pe)
                         (let ((ws (cond ((and aws bws) (sect-start aws bws))
                                         (aws aws)
                                         (t bws)))
                               (we (cond ((and awe bwe) (sect-end awe bwe))
                                         (awe awe)
                                         (t bwe))))
                           (when (or (null ws) (< ws we))
                             (funcall emit ws we ps pe
                                      (check-value (funcall fn va vb)))))))))))))
   nil nil))

(defun combine (fn a b &key (structure :both))
  "A pattern of the events of A and B joined by (FN va vb). STRUCTURE says
whose wholes the result has, as in Tidal: :left (A's, one event per overlap
with B), :right (B's), or :both (the intersection of the two)."
  (let ((a (to-pattern a))
        (b (to-pattern b)))
    (ecase structure
      (:left (combine-driven fn a b t))
      (:right (combine-driven fn b a nil))
      (:both (combine-both fn a b)))))

;;; Merging fields

(defun merge-values (a b)
  "The union of two fields values, B winning. nil is an empty map."
  (flet ((check (v)
           (cond ((null v) (fields))
                 ((fields-p v) v)
                 (t (error 'fields-error :value v
                                         :detail (format nil "<> needs fields values, got ~S" v))))))
    (merge-fields (check a) (check b))))

(defun merge-patterns (structure &rest ps)
  "The patterns PS merged as fields, left to right, later fields winning, with
the given STRUCTURE (:left, :right or :both) at each step."
  (if (null ps)
      silence
      (reduce (lambda (a b) (combine #'merge-values a b :structure structure))
              (mapcar #'to-pattern ps))))

(defun <> (&rest ps)
  "The patterns PS merged as fields with the structure of the first: events
of the first pattern are fragmented where later ones change, and later fields
win."
  (apply #'merge-patterns :left ps))

;;; Arithmetic

(defun value-op (fn va vb)
  "Apply the numeric function FN to two event values. Numbers: (FN va vb).
Two tuples: elementwise, to the longer length, wrapping. A tuple and a number:
broadcast. Two fields maps: the union, FN on the keys in both. Fields and a
number: FN on every numeric field. Anything else signals fields-error."
  (cond ((and (numberp va) (numberp vb)) (funcall fn va vb))
        ((and (tuple-p va) (tuple-p vb))
         (let ((n (max (tuple-length va) (tuple-length vb))))
           (when (or (zerop (tuple-length va)) (zerop (tuple-length vb)))
             (value-op-error va vb))
           (apply #'tuple (loop for i below n
                                collect (value-op fn (tuple-ref va i) (tuple-ref vb i))))))
        ((and (tuple-p va) (numberp vb))
         (apply #'tuple (mapcar (lambda (x) (value-op fn x vb)) (tuple-values va))))
        ((and (numberp va) (tuple-p vb))
         (apply #'tuple (mapcar (lambda (x) (value-op fn va x)) (tuple-values vb))))
        ((and (fields-p va) (fields-p vb))
         (let ((result va))
           (loop for k across (%fields-keys vb)
                 for v across (%fields-vals vb)
                 do (let ((missing (list nil)))
                      (let ((old (field result k missing)))
                        (setf result
                              (merge-fields result
                                            (fields k (if (eq old missing)
                                                          v
                                                          (value-op fn old v))))))))
           result))
        ((and (fields-p va) (numberp vb))
         (map-fields (lambda (k x) (declare (ignore k))
                       (if (or (numberp x) (tuple-p x)) (value-op fn x vb) x))
                     va))
        ((and (numberp va) (fields-p vb))
         (map-fields (lambda (k x) (declare (ignore k))
                       (if (or (numberp x) (tuple-p x)) (value-op fn va x) x))
                     vb))
        (t (value-op-error va vb))))

(defun value-op-error (va vb)
  (error 'fields-error :value (list va vb)
                       :detail (format nil "cannot do arithmetic on ~S and ~S" va vb)))

(defmacro define-arithmetic (name fn doc)
  `(defun ,name (a b &key (structure :both))
     ,doc
     (combine (lambda (va vb) (value-op ,fn va vb)) a b :structure structure)))

(define-arithmetic p+ #'+ "A and B added with value-op. STRUCTURE is :left, :right or :both.")
(define-arithmetic p- #'- "B subtracted from A with value-op.")
(define-arithmetic p* #'* "A and B multiplied with value-op.")
(define-arithmetic p/ #'/ "A divided by B with value-op.")
(define-arithmetic pmin #'min "The smaller of A and B, with value-op.")
(define-arithmetic pmax #'max "The larger of A and B, with value-op.")

;;; Tuples

(defun needs-expansion-p (v)
  (or (tuple-p v)
      (and (fields-p v) (some #'tuple-p (%fields-vals v)))))

(defun expand-value (v fn)
  "Call FN on each plain value V expands to, in order."
  (cond ((tuple-p v)
         (dolist (x (tuple-values v)) (expand-value x fn)))
        ((needs-expansion-p v)
         (let ((n (loop for x across (%fields-vals v)
                        when (tuple-p x) maximize (tuple-length x))))
           (dotimes (i n)
             (expand-value (map-fields (lambda (k x) (declare (ignore k))
                                         (if (tuple-p x) (tuple-ref x i) x))
                                       v)
                           fn))))
        (t (funcall fn v))))

(defun expand-tuples (p)
  "P with each tuple value turned into one event per element, with the same
whole and part. A fields value with tuple fields gives as many events as its
longest tuple, event i taking element i (wrapping) of each tuple field."
  (let ((p (to-pattern p)))
    (%make-pattern
     (lambda (start end ctx emit)
       (%query p start end ctx
               (lambda (ws we ps pe v)
                 (if (needs-expansion-p v)
                     (expand-value v (lambda (x) (funcall emit ws we ps pe x)))
                     (funcall emit ws we ps pe v)))))
     nil (pattern-ordered p))))

;;; Fields helpers

(defun as-field (key p)
  "P with each value v replaced by (fields KEY v)."
  (pmap (lambda (v) (fields key v)) p))

(defun structure-only (p)
  "P with every value replaced by an empty fields map."
  (let ((empty (fields)))
    (pmap (lambda (v) (declare (ignore v)) empty) p)))
