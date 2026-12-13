;;;; Event values: fields maps and tuples. Structs over simple vectors.

(in-package #:nami-patterns)

(defstruct (fields (:constructor %make-fields (keys vals))
                   (:conc-name %fields-)
                   (:copier nil))
  (keys #() :type simple-vector :read-only t)
  (vals #() :type simple-vector :read-only t))

(setf (documentation 'fields 'type)
      "A fields map: an immutable ordered map from keyword keys to values. Make
one with the function FIELDS. Keys keep their insertion order.

Examples:
(typep (fields :note 60) 'fields)
=> T
(typep (list :note 60) 'fields)
=> NIL"
      (documentation 'fields-p 'function)
      "Return true when the argument is a fields map.

Examples:
(fields-p (fields :a 1))
=> T
(fields-p 3)
=> NIL")

(defmethod print-object ((f fields) stream)
  (print-unreadable-object (f stream)
    (format stream "FIELDS")
    (map nil (lambda (k v) (format stream " ~S ~S" k v))
         (%fields-keys f) (%fields-vals f))))

(defun check-value (value)
  "Return VALUE as an event value. A non-empty list becomes a tuple, so it
plays as a chord, and a list among its elements becomes a tuple in turn. nil
stays nil, the empty fields map, and a vector stays one array value; other
values are returned as they are. A function, or a list with a function in it
or a list that is not proper, signals FIELDS-ERROR. A number or a fields map
is returned without consing.

Examples:
(check-value 60)
=> 60
(check-value '(60 64 67))
=> #<TUPLE 60 64 67>
(check-value '((60 64) 67))
=> #<TUPLE #<TUPLE 60 64> 67>
(check-value nil)
=> NIL
(check-value #(400 800))
=> #(400 800)
(handler-case (check-value #'car) (fields-error () :signalled))
=> :SIGNALLED"
  (typecase value
    (cons (check-list value))
    (function
     (error 'fields-error :value value
                          :detail "events never contain functions"))
    (t value)))

(defun check-list (list)
  "The tuple of the elements of the non-empty LIST, each checked."
  (when (cdr (last list))
    (error 'fields-error :value list
                         :detail "a list as a value must be a proper list"))
  (let ((vals (make-array (length list))))
    (loop for x in list
          for i from 0
          do (setf (svref vals i) (check-value x)))
    (%make-tuple vals)))

(defun fields (&rest key-value-pairs)
  "Return a fields map from alternating keyword keys and values. An odd
number of arguments, a key that is not a keyword or a repeated key signals
FIELDS-ERROR. A non-empty list as a value becomes a tuple, as for
CHECK-VALUE, so (fields :note '(60 64)) plays as a chord.

Examples:
(fields :note 60 :amp 1/2)
=> #<FIELDS :NOTE 60 :AMP 1/2>
(fields :note '(60 64))
=> #<FIELDS :NOTE #<TUPLE 60 64>>
(handler-case (fields :a 1 :a 2) (fields-error () :signalled))
=> :SIGNALLED"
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
             (push (check-value v) vals))
    (%make-fields (coerce (nreverse keys) 'simple-vector)
                  (coerce (nreverse vals) 'simple-vector))))

(defun field (f key &optional default)
  "Return the value of KEY in the fields map F, or DEFAULT (nil when not
given) when F has no such key.

Examples:
(field (fields :note 60) :note)
=> 60
(field (fields :note 60) :amp :none)
=> :NONE"
  (let ((i (position key (%fields-keys f))))
    (if i (svref (%fields-vals f) i) default)))

(defun fields-keys (f)
  "Return the keys of the fields map F as a fresh list, in insertion order.

Examples:
(fields-keys (fields :note 60 :amp 1/2))
=> (:NOTE :AMP)"
  (coerce (%fields-keys f) 'list))

(defun merge-fields (a b)
  "Return a fields map of the keys of the fields map A in order, then the new
keys of the fields map B; on a collision B's value wins and keeps A's position.
Neither argument is changed.

Examples:
(merge-fields (fields :a 1 :b 2) (fields :b 3 :c 4))
=> #<FIELDS :A 1 :B 3 :C 4>"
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
  "Return a fields map with the keys of the fields map F and, for each, the
value (FN key value), a list becoming a tuple as for CHECK-VALUE.

Examples:
(map-fields (lambda (key value) (declare (ignore key)) (* value 2))
            (fields :a 1 :b 2))
=> #<FIELDS :A 2 :B 4>"
  (%make-fields (copy-seq (%fields-keys f))
                (map 'simple-vector
                 (lambda (k v) (check-value (funcall fn k v)))
                 (%fields-keys f) (%fields-vals f))))

(defstruct (tuple (:constructor %make-tuple (vals))
                  (:conc-name %tuple-)
                  (:copier nil))
  (vals #() :type simple-vector :read-only t))

(setf (documentation 'tuple 'type)
      "A tuple: an immutable sequence of values, read as a chord by notation.
Make one with the function TUPLE.

Examples:
(typep (tuple 60 64 67) 'tuple)
=> T
(typep (list 60 64 67) 'tuple)
=> NIL"
      (documentation 'tuple-p 'function)
      "Return true when the argument is a tuple.

Examples:
(tuple-p (tuple 1))
=> T
(tuple-p (list 1))
=> NIL")

(defmethod print-object ((tp tuple) stream)
  (print-unreadable-object (tp stream)
    (format stream "TUPLE")
    (map nil (lambda (v) (format stream " ~S" v)) (%tuple-vals tp))))

(defun tuple (&rest values)
  "Return a tuple of VALUES, in order.

Examples:
(tuple 60 64 67)
=> #<TUPLE 60 64 67>"
  (%make-tuple (coerce values 'simple-vector)))

(defun tuple-length (tuple)
  "Return the number of values in TUPLE.

Examples:
(tuple-length (tuple 60 64 67))
=> 3"
  (length (%tuple-vals tuple)))

(defun tuple-ref (tuple i)
  "Return element I of TUPLE, an integer index that wraps modulo the length.
Signal PATTERN-ERROR for an empty tuple.

Examples:
(tuple-ref (tuple 60 64 67) 1)
=> 64
(tuple-ref (tuple 60 64 67) 4)
=> 64"
  (let ((n (tuple-length tuple)))
    (when (zerop n)
      (error 'pattern-error :value tuple :detail "tuple-ref on an empty tuple"))
    (svref (%tuple-vals tuple) (mod i n))))

(defun tuple-values (tuple)
  "Return the values of TUPLE as a fresh list.

Examples:
(tuple-values (tuple 60 64 67))
=> (60 64 67)"
  (coerce (%tuple-vals tuple) 'list))

(defun value= (a b)
  "Return true when A and B are equal as event values: numbers by eql (so 1
and 1.0 differ), strings by string=, fields maps by key set and value=
(insertion order is ignored), tuples elementwise, symbolic pitches by
NAMI-SCALES:PITCH=, otherwise eql.

Examples:
(value= (fields :a 1 :b 2) (fields :b 2 :a 1))
=> T
(value= (tuple 1 2) (tuple 1 3))
=> NIL
(value= 1 1.0)
=> NIL
(value= (nami-scales:degree 2) (nami-scales:degree 2))
=> T"
  (cond ((and (stringp a) (stringp b)) (string= a b))
        ((and (typep a 'structure-object) (nami-scales:pitch-p a))
         (and (nami-scales:pitch-p b) (nami-scales:pitch= a b)))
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
