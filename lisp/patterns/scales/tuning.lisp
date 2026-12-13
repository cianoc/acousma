;;;; Tunings: the steps of one period, as exact ratios or cents, and the period.

(in-package #:nami-scales)

(defstruct (tuning (:constructor %make-tuning
                       (name description steps period edo
                        &aux (cents (step-cents-table steps period))))
                   (:copier nil))
  (name nil :read-only t)
  (description nil :read-only t)
  (steps #() :type simple-vector :read-only t)
  (period 2 :read-only t)
  (edo nil :read-only t)
  ;; the cents of each step as a double-float, then the period's cents last,
  ;; for arithmetic that conses nothing (see INT-STEP-CENTS)
  (cents (make-array 1 :element-type 'double-float :initial-element 1200d0)
   :type (simple-array double-float (*)) :read-only t))

(defun step-cents-table (steps period)
  (let* ((n (length steps))
         (v (make-array (1+ n) :element-type 'double-float)))
    (dotimes (i n)
      (setf (aref v i) (float (step-value-cents (svref steps i)) 1d0)))
    (setf (aref v n) (float (step-value-cents period) 1d0))
    v))

;;; Typed step arithmetic. A step's cents and a frequency are computed with
;;; double-floats only, so a resolution that is not cached (a fractional step,
;;; a step past a scale's cache) conses nothing but its result.

(deftype step-double () '(double-float -1d15 1d15))

(declaim (inline int-step-cents real-step-cents))
(defun int-step-cents (tuning k)
  "The cents of the integer step K (a fixnum) of TUNING, a double-float."
  (declare (type fixnum k) (optimize speed))
  (let* ((c (tuning-cents tuning))
         (n (1- (length c))))
    (multiple-value-bind (q r) (floor k n)
      (+ (* (float q 1d0) (aref c n)) (aref c r)))))

(defun real-step-cents (tuning x)
  "The cents of the real step X (a STEP-DOUBLE) of TUNING, interpolated
linearly between its neighbouring integer steps."
  (declare (type step-double x) (optimize speed))
  (let* ((lo (floor x))
         (frac (- x (float lo 1d0)))
         (a (int-step-cents tuning lo))
         (b (int-step-cents tuning (1+ lo))))
    (+ a (* frac (- b a)))))

(defmethod print-object ((tuning tuning) stream)
  (print-unreadable-object (tuning stream :type t)
    (format stream "~@[~S ~]~D step~:P" (tuning-name tuning) (tuning-size tuning))))

(setf (documentation 'tuning 'type)
      "A tuning: the steps of one period above its first step, and the period.
Each step and the period is a rational (an exact frequency ratio) or a
double-float (a size in cents). Make one with MAKE-TUNING or READ-SCL; it is
immutable.

Examples:
(typep (find-tuning :12-edo) 'tuning)
=> T")

(setf (documentation 'tuning-p 'function)
      "Return true when X is a TUNING.

Examples:
(tuning-p (find-tuning :just-5-limit))
=> T
(tuning-p 12)
=> NIL")

(setf (documentation 'tuning-name 'function)
      "Return the name of the TUNING, a keyword, or nil.

Examples:
(tuning-name (find-tuning :19-edo))
=> :19-EDO")

(setf (documentation 'tuning-description 'function)
      "Return the description of the TUNING (a string, such as a Scala file's
description line), or nil.

Examples:
(tuning-description (make-tuning :edo 5 :description \"five\"))
=> \"five\"")

(setf (documentation 'tuning-steps 'function)
      "Return the steps of the TUNING: a simple vector whose first element is
1, then each step above it within one period, ascending. A rational is an exact
ratio; a double-float is cents.

Examples:
(tuning-steps (make-tuning :ratios '(5/4 3/2)))
=> #(1 5/4 3/2)
(tuning-steps (make-tuning :cents '(100.0d0)))
=> #(1 100.0d0)")

(setf (documentation 'tuning-period 'function)
      "Return the period of the TUNING: a rational ratio (2 for an octave) or a
double-float in cents.

Examples:
(tuning-period (find-tuning :bohlen-pierce))
=> 3")

(setf (documentation 'tuning-edo 'function)
      "Return the number of equal divisions of the TUNING's period when its
steps are equal in cents (within a millionth of a cent), else nil. Ups and downs
(the ^ and v accidentals) need it.

Examples:
(tuning-edo (find-tuning :31-edo))
=> 31
(tuning-edo (find-tuning :just-5-limit))
=> NIL")

(defun tuning-size (tuning)
  "Return the number of steps in one period of TUNING.

Examples:
(tuning-size (find-tuning :12-edo))
=> 12
(tuning-size (find-tuning :bohlen-pierce))
=> 13"
  (length (tuning-steps tuning)))

(defun check-step-value (v what)
  (unless (or (and (rationalp v) (plusp v)) (typep v 'double-float))
    (error 'scale-error
           :detail (format nil "~A must be a positive rational ratio or double-float cents" what)
           :value v)))

(defun detect-edo (steps period-cents)
  "N when the N STEPS are equal divisions of PERIOD-CENTS, within 1e-3 cents
(Scala files commonly give cents to five or six decimals)."
  (let ((n (length steps)))
    (when (loop for i from 0 below n
                always (< (abs (- (step-value-cents (svref steps i))
                                  (* i (/ period-cents n))))
                          1d-3))
      n)))

(defun build-tuning (steps period &key name description)
  "A tuning from STEPS (a list of step values above 1, ascending, below the
PERIOD) and PERIOD, validated. Signals SCALE-ERROR."
  (check-step-value period "the period")
  (let ((period-cents (step-value-cents period))
        (prev 0d0))
    (unless (plusp period-cents)
      (error 'scale-error :detail "the period must be larger than 1/1" :value period))
    (dolist (s steps)
      (check-step-value s "a step")
      (let ((c (step-value-cents s)))
        (unless (< prev c period-cents)
          (error 'scale-error
                 :detail "steps must ascend above 1/1 and stay below the period"
                 :value s))
        (setf prev c)))
    (when (and name (not (keywordp name)))
      (error 'scale-error :detail "a tuning's name must be a keyword" :value name))
    (let ((vec (coerce (cons 1 steps) 'simple-vector)))
      (%make-tuning name description vec period (detect-edo vec period-cents)))))

(defun make-tuning (&key ratios cents edo (period 2) period-cents name description)
  "Return a TUNING from exactly one of RATIOS (a list of rationals above 1,
ascending, below the period; 1/1 is implied), CENTS (a list of reals, likewise)
or EDO (a positive integer: equal divisions of the period). PERIOD is a
rational ratio, 2 by default; PERIOD-CENTS gives it in cents instead. NAME is
a keyword or nil; MAKE-TUNING does not register it (see REGISTER-TUNING).
DESCRIPTION is a string or nil. Signals SCALE-ERROR when the steps do not
ascend, stray outside the period, or more or fewer than one of RATIOS, CENTS
and EDO is given.

Examples:
(tuning-steps (make-tuning :ratios '(9/8 5/4)))
=> #(1 9/8 5/4)
(tuning-steps (make-tuning :edo 3))
=> #(1 400.0d0 800.0d0)
(tuning-period (make-tuning :edo 13 :period 3))
=> 3
(handler-case (make-tuning :ratios '(5/4 9/8)) (scale-error () :signalled))
=> :SIGNALLED"
  (unless (= 1 (count-if #'identity (list ratios cents edo)))
    (error 'scale-error :detail "give exactly one of :ratios, :cents and :edo"
                        :value (list :ratios ratios :cents cents :edo edo)))
  (when period-cents
    (unless (and (realp period-cents) (plusp period-cents))
      (error 'scale-error :detail "the period in cents must be a positive real"
                          :value period-cents))
    (setf period (float period-cents 1d0)))
  (unless (or (rationalp period) (typep period 'double-float))
    (error 'scale-error :detail "the period must be a rational ratio (or use :period-cents)"
                        :value period))
  (let ((steps
          (cond (ratios
                 (dolist (r ratios)
                   (unless (rationalp r)
                     (error 'scale-error :detail "a ratio must be a rational" :value r)))
                 ratios)
                (cents
                 (mapcar (lambda (c)
                           (unless (realp c)
                             (error 'scale-error :detail "cents must be reals" :value c))
                           (float c 1d0))
                         cents))
                (t
                 (unless (and (integerp edo) (plusp edo))
                   (error 'scale-error :detail "EDO must be a positive integer" :value edo))
                 (let ((pc (step-value-cents period)))
                   (loop for i from 1 below edo
                         collect (/ (* i pc) edo)))))))
    (build-tuning steps period :name name :description description)))

(defun tuning-step-cents (tuning step)
  "Return the size in cents, as a double-float, of the step STEP of TUNING
above its first step. STEP is any real: integers wrap across periods (negative
ones go down), and a fractional step interpolates linearly in cents between
its neighbouring steps.

Examples:
(tuning-step-cents (find-tuning :12-edo) 7)
=> 700.0d0
(tuning-step-cents (find-tuning :12-edo) -1)
=> -100.0d0
(tuning-step-cents (find-tuning :12-edo) 1/2)
=> 50.0d0"
  (unless (realp step)
    (error 'scale-error :detail "a step must be a real" :value step))
  (cond ((typep step 'fixnum) (int-step-cents tuning step))
        ((integerp step)
         (multiple-value-bind (q r) (floor step (tuning-size tuning))
           (+ (* q (step-value-cents (tuning-period tuning)))
              (step-value-cents (svref (tuning-steps tuning) r)))))
        (t (let ((x (float step 1d0)))
             (unless (typep x 'step-double)
               (error 'scale-error :detail "a step must lie within 1e15 of 0" :value step))
             (real-step-cents tuning x)))))

(defun tuning-step-ratio (tuning step)
  "Return the frequency ratio of the step STEP of TUNING above its first
step. Integer steps wrap across periods: step s of an n-step tuning is the
period to the power floor(s/n) times step (s mod n). The result is an exact
rational when the step and the period are rational, else a double-float. A
fractional STEP interpolates in cents and returns a double-float.

Examples:
(tuning-step-ratio (find-tuning :just-5-limit) 4)
=> 5/4
(tuning-step-ratio (find-tuning :just-5-limit) 16)
=> 5/2
(tuning-step-ratio (find-tuning :just-5-limit) -1)
=> 15/16
(tuning-step-ratio (find-tuning :bohlen-pierce) 13)
=> 3"
  (unless (realp step)
    (error 'scale-error :detail "a step must be a real" :value step))
  (if (integerp step)
      (multiple-value-bind (q r) (floor step (tuning-size tuning))
        (let ((base (svref (tuning-steps tuning) r))
              (period (tuning-period tuning)))
          (if (and (rationalp base) (rationalp period))
              (* (expt period q) base)
              (cents->ratio (tuning-step-cents tuning step)))))
      (cents->ratio (tuning-step-cents tuning step))))

;;; The registry

(defvar *tunings* (make-hash-table :test 'eq)
  "Registered tunings, by keyword name.")

(defun register-tuning (tuning)
  "Register TUNING under its name, replacing any tuning of that name, and
return it. A tuning without a name signals SCALE-ERROR.

Examples:
(tuning-name (register-tuning (make-tuning :edo 22 :name :my-22)))
=> :MY-22
(eq (find-tuning :my-22) (find-tuning :my-22))
=> T"
  (unless (and (tuning-p tuning) (tuning-name tuning))
    (error 'scale-error :detail "only a tuning with a name can be registered"
                        :value tuning))
  (setf (gethash (tuning-name tuning) *tunings*) tuning))

(defun find-tuning (name)
  "Return the tuning registered as NAME, a keyword. A TUNING is returned as it
is. An unknown name signals SCALE-ERROR. Built in: :12-EDO, :19-EDO, :24-EDO,
:31-EDO, :53-EDO, :JUST-5-LIMIT (a 12-step 5-limit just scale), :PYTHAGOREAN-12
and :BOHLEN-PIERCE (13 just steps in a 3/1 period).

Examples:
(tuning-size (find-tuning :53-edo))
=> 53
(handler-case (find-tuning :no-such) (scale-error () :signalled))
=> :SIGNALLED"
  (if (tuning-p name)
      name
      (or (gethash name *tunings*)
          (error 'scale-error :detail "no tuning of that name" :value name))))

(dolist (n '(12 19 24 31 53))
  (register-tuning (make-tuning :edo n :name (intern (format nil "~D-EDO" n) :keyword)
                                :description (format nil "~D equal divisions of the octave" n))))

(register-tuning
 (make-tuning :name :just-5-limit :description "5-limit just intonation, 12 steps"
              :ratios '(16/15 9/8 6/5 5/4 4/3 45/32 3/2 8/5 5/3 9/5 15/8)))

(register-tuning
 (make-tuning :name :pythagorean-12 :description "Pythagorean, 12 steps"
              :ratios '(256/243 9/8 32/27 81/64 4/3 729/512 3/2 128/81 27/16 16/9 243/128)))

(register-tuning
 (make-tuning :name :bohlen-pierce :period 3
              :description "Bohlen-Pierce, just, 13 steps in a 3/1 period"
              :ratios '(27/25 25/21 9/7 7/5 75/49 5/3 9/5 49/25 15/7 7/3 63/25 25/9)))
