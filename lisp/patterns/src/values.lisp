;;;; Event values: fields maps and tuples. Structs over simple vectors.

(in-package #:nami-patterns)

(defstruct (fields (:constructor %make-fields (keys vals))
                   (:conc-name %fields-)
                   (:copier nil))
  (keys #() :type simple-vector :read-only t)
  (vals #() :type simple-vector :read-only t))

(setf (documentation 'fields 'type)
      "A fields map: an immutable ordered map from keyword keys to values. Make
one with the function FIELDS."
      (documentation 'fields-p 'function)
      "True when the argument is a fields map.")

(defmethod print-object ((f fields) stream)
  (print-unreadable-object (f stream)
    (format stream "FIELDS")
    (map nil (lambda (k v) (format stream " ~S ~S" k v))
         (%fields-keys f) (%fields-vals f))))

(defun fields (&rest key-value-pairs)
  "A fields map from alternating keyword keys and values."
  (when (oddp (length key-value-pairs))
    (error 'fields-error :value key-value-pairs
                         :detail "fields needs key-value pairs, got an odd number of arguments"))
  (let ((keys '()) (vals '()))
    (loop for (k v) on key-value-pairs by #'cddr
          do (unless (keywordp k)
               (error 'fields-error :value k
                                    :detail "field keys must be keywords"))
             (when (member k keys)
               (error 'fields-error :value k
                                    :detail (format nil "duplicate field key ~S" k)))
             (push k keys)
             (push v vals))
    (%make-fields (coerce (nreverse keys) 'simple-vector)
                  (coerce (nreverse vals) 'simple-vector))))

(defun field (f key &optional default)
  "The value of KEY in F, or DEFAULT."
  (let ((i (position key (%fields-keys f))))
    (if i (svref (%fields-vals f) i) default)))

(defun fields-keys (f)
  "The keys of F as a list, in insertion order."
  (coerce (%fields-keys f) 'list))

(defun merge-fields (a b)
  "Keys of A in order, then new keys of B; on a collision B wins."
  (let ((keys (fields-keys a))
        (vals (coerce (%fields-vals a) 'list)))
    (loop for k across (%fields-keys b)
          for v across (%fields-vals b)
          do (let ((i (position k keys)))
               (if i
                   (setf (nth i vals) v)
                   (setf keys (append keys (list k))
                         vals (append vals (list v))))))
    (%make-fields (coerce keys 'simple-vector) (coerce vals 'simple-vector))))

(defun map-fields (fn f)
  "A fields map with the same keys and the values (FN key value)."
  (%make-fields (copy-seq (%fields-keys f))
                (map 'simple-vector fn (%fields-keys f) (%fields-vals f))))

(defstruct (tuple (:constructor %make-tuple (vals))
                  (:conc-name %tuple-)
                  (:copier nil))
  (vals #() :type simple-vector :read-only t))

(setf (documentation 'tuple 'type)
      "A tuple: an immutable sequence of values, read as a chord by notation.
Make one with the function TUPLE."
      (documentation 'tuple-p 'function)
      "True when the argument is a tuple.")

(defmethod print-object ((tp tuple) stream)
  (print-unreadable-object (tp stream)
    (format stream "TUPLE")
    (map nil (lambda (v) (format stream " ~S" v)) (%tuple-vals tp))))

(defun tuple (&rest values)
  "A tuple of VALUES."
  (%make-tuple (coerce values 'simple-vector)))

(defun tuple-length (tuple)
  "The number of values in TUPLE."
  (length (%tuple-vals tuple)))

(defun tuple-ref (tuple i)
  "Element I of TUPLE, wrapping modulo the length."
  (let ((n (tuple-length tuple)))
    (when (zerop n)
      (error 'pattern-error :value tuple :detail "tuple-ref on an empty tuple"))
    (svref (%tuple-vals tuple) (mod i n))))

(defun tuple-values (tuple)
  "The values of TUPLE as a fresh list."
  (coerce (%tuple-vals tuple) 'list))

(defun value= (a b)
  "Value equality: numbers by eql, strings by string=, fields by key set and
value=, tuples elementwise, otherwise eql."
  (cond ((and (stringp a) (stringp b)) (string= a b))
        ((and (fields-p a) (fields-p b))
         (and (= (length (%fields-keys a)) (length (%fields-keys b)))
              (let ((missing (list nil)))
                (every (lambda (k)
                         (let ((vb (field b k missing)))
                           (and (not (eq vb missing))
                                (value= (field a k) vb))))
                       (%fields-keys a)))))
        ((and (tuple-p a) (tuple-p b))
         (and (= (tuple-length a) (tuple-length b))
              (every #'value= (%tuple-vals a) (%tuple-vals b))))
        (t (eql a b))))
