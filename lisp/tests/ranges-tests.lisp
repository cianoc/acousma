(in-package #:nami-engine/tests)

;;;; Range analysis (lisp/src/compiler/ranges.lisp; docs/spec.md, "Compiler
;;;; pipeline and IR", stage 3): interval arithmetic over the graph IR,
;;;; rounded outward, with the reason a range is unbounded.

(defun define-range-synth ()
  (nami::define-synthdef 'range-a
    '((a :range (0 10)) (b :range (0 1)) (c :range (1/2 2)) (d :range (0 4)) (time 1)
      (f :type freq))
    '((out 0 a))))

(defun value-range (form)
  "(list lo hi source) of FORM in synthdef RANGE-A."
  (multiple-value-list (nami:synthdef-value-range 'range-a form)))

(defun near-below-p (lo x)
  "True when LO is at most X and within a relative 1e-12 of it."
  (<= (- x (* 1d-12 (max 1d0 (abs x)))) lo x))

(defun near-above-p (hi x)
  (<= x hi (+ x (* 1d-12 (max 1d0 (abs x))))))

(define-test range-arithmetic
  (define-range-synth)
  ;; Exact results are not widened.
  (is equal '(2d0 22d0 nil) (value-range '(* (+ a 1) 2)))
  (destructuring-bind (lo hi source) (value-range '(/ 1 b))
    (is = sb-ext:double-float-negative-infinity lo)
    (is = sb-ext:double-float-positive-infinity hi)
    (is eq :division (first source))
    (is equal '(/ 1 b) (second source)))
  (is equal '(0.5d0 2d0 nil) (value-range '(/ 1 c)))
  ;; An inexact bound is widened outward: 1/3 rounds to nearest, and the
  ;; bounds hold the exact values.
  (destructuring-bind (lo hi source) (value-range '(/ c 3))
    (false source)
    (true (< (rational lo) 1/6))
    (true (near-below-p lo (/ 0.5d0 3)))
    (true (> (rational hi) 2/3))
    (true (near-above-p hi (/ 2d0 3))))
  (destructuring-bind (lo hi source) (value-range '(sqrt (- d 1)))
    (declare (ignore lo hi))
    (is equal '(:function :sqrt (sqrt (- d 1))) source))
  (is equal '(0d0 2d0 nil) (value-range '(sqrt d)))
  (is equal '(:function :log (log d)) (third (value-range '(log d))))
  (is equal '(-1d0 1d0 nil) (value-range '(sin a)))
  (is equal '(-1d0 1d0 nil) (value-range '(cos (* a 1000))))
  (is equal '(0d0 1d0 nil) (value-range '(< a time)))
  (is equal '(-10d0 10d0 nil) (value-range '(if (< b 1/2) a (- a))))
  (is equal '(0d0 4d0 nil) (value-range '(min a d)))
  (is equal '(-1d0 3d0 nil) (value-range '(floor (- d 1/2))))
  (is equal '(0d0 10d0 nil) (value-range '(abs (- a))))
  ;; Overflow from bounded operands.
  (is eq :overflow (first (third (value-range '(* a 1d308 1d308))))))

(define-test range-integers
  (define-range-synth)
  ;; Within the type: exact.
  (is equal '(1d0 11d0 nil) (value-range '(+ (i32 a) 1)))
  ;; It can wrap: the type's limits.
  (is equal '(0d0 255d0 nil) (value-range '(+ (u8 a) 250)))
  (is equal '(-128d0 127d0 nil) (value-range '(* (i8 a) 100)))
  ;; Division by a range holding 0 gives 0 there (D2): still bounded.
  (is equal '(-10d0 10d0 nil) (value-range '(/ (i32 a) (i32 (- (* b 4) 2)))))
  (is equal '(0d0 3d0 nil) (value-range '(mod (i32 a) 4)))
  (is equal '(0d0 10d0 nil) (value-range '(logand (i32 a) 15)))
  (is equal '(-8d0 7d0 nil) (value-range '(wrap-bits (i32 a) 4)))
  ;; An unbounded float converted: the type's limits, still unbounded.
  (destructuring-bind (lo hi source) (value-range '(i16 time))
    (is = -32768d0 lo)
    (is = 32767d0 hi)
    (is equal '(:param "time") source))
  (is equal '(:param "time") (third (value-range '(f64 (+ (i16 time) 1))))))

(define-test range-sources
  (define-range-synth)
  (is equal '(:param "time") (third (value-range 'time)))
  (is equal '(:param "time") (third (value-range '(* 2 (+ time a)))))
  ;; A stateful ugen with no declared output range.
  (is equal '(:state nami::lpf) (third (value-range '(lpf (saw f) 1000 1))))
  (is equal '(:state nami::onepole) (third (value-range '(onepole a 100))))
  ;; Declared output ranges.
  (is equal '(-1d0 1d0 nil) (value-range '(saw f)))
  (is equal '(-1d0 1d0 nil) (value-range '(sin-osc f)))
  (is equal '(-1d0 1d0 nil) (value-range '(pulse f 1/2)))
  (is equal '(-1d0 1d0 nil) (value-range '(list (saw f) (saw (* f 2)))))
  ;; A declared range holds for bounded inputs only.
  (is equal '(:param "time") (third (value-range '(saw time))))
  ;; Bounded through a stateless ugen's body.
  (nami:defugen range-tri (x) (abs (- x 1)))
  (is equal '(0d0 9d0 nil) (value-range '(range-tri a)))
  ;; Feedback, the sample rate, z1, array parameters.
  (is eq :feedback (first (third (value-range '(fb (y) (+ y a))))))
  (is equal '(0d0 10d0 nil) (value-range '(z1 a)))
  (is equal '(:sample-rate) (third (value-range '(sample-rate))))
  (nami::define-synthdef 'range-arr '((xs :type (array :max 4) :default #(1 2))) '((out 0 1)))
  (is equal '(:param "xs") (third (multiple-value-list
                                   (nami:synthdef-value-range 'range-arr '(aref xs 1)))))
  (is equal '(0d0 4d0 nil) (multiple-value-list
                            (nami:synthdef-value-range 'range-arr '(f64 (length xs)))))
  ;; Nested ugens keep their declared ranges.
  (nami:defugen range-half (x) (* 1/2 (saw x)))
  (is equal '(-0.5d0 0.5d0 nil) (value-range '(range-half f)))
  ;; A declared range is taken as given.
  (nami:defugen range-claim (x) :output-range (0 3) (+ 1 (saw x)))
  (is equal '(0d0 3d0 nil) (value-range '(range-claim f))))

(define-test range-ir
  (define-range-synth)
  ;; IR-RANGES over a synthdef by name, a range by node id (NIL for OUT).
  (let ((ranges (nami:ir-ranges 'range-a nil)))
    (is = 0d0 (nami:range-lo (aref ranges 0)))
    (is = 10d0 (nami:range-hi (aref ranges 0)))
    (is equal '(:param "time") (nami:range-unbounded-source (aref ranges 4)))
    (false (aref ranges (1- (length ranges)))))
  ;; PARAM-RANGES gives or overrides parameter ranges.
  (let ((ranges (nami:ir-ranges (nami:synthdef-ir 'range-a) '((time 0 5) ("a" -1 1)))))
    (is = 5d0 (nami:range-hi (aref ranges 4)))
    (is = -1d0 (nami:range-lo (aref ranges 0)))))

;;; Soundness: random expression trees, evaluated in double-float at random
;;; points inside the input ranges, never fall outside the analysed range,
;;; and a bounded result is never NaN.

(defparameter *range-sound-inputs*
  '((a 0d0 10d0) (b -1d0 1d0) (c 0.5d0 2d0) (d -3d0 0.25d0)))

(defparameter *range-sound-ops*
  '((+ 2) (- 2) (* 2) (/ 2) (min 2) (max 2) (abs 1) (- 1) (sqrt 1) (log 1) (sin 1)
    (cos 1) (floor 1) (if 3) (< 2) (>= 2)))

(defun random-range-tree (depth state)
  (if (or (zerop depth) (< (random 1d0 state) 0.2d0))
      (if (< (random 1d0 state) 0.75d0)
          (first (nth (random (length *range-sound-inputs*) state) *range-sound-inputs*))
          (nth (random 6 state) '(0 1 2 -1/2 3/4 10)))
      (destructuring-bind (op arity) (nth (random (length *range-sound-ops*) state) *range-sound-ops*)
        (cons op (loop repeat arity collect (random-range-tree (1- depth) state))))))

(defun nan-p (x) (/= x x))

(defun range-reference (tree env)
  "TREE evaluated in double-float as the emitted code does (NaN where libm
gives NaN, ieee_min and ieee_max propagating NaN)."
  (sb-int:with-float-traps-masked (:overflow :invalid :divide-by-zero :inexact :underflow)
    (let* ((inf sb-ext:double-float-positive-infinity)
           (nan (- inf inf)))
      (labels ((finite (p) (<= (abs p) most-positive-double-float))
               (ev (x)
                 (cond ((symbolp x) (cdr (assoc x env)))
                       ((realp x) (coerce x 'double-float))
                       (t (destructuring-bind (p &optional q r) (mapcar #'ev (rest x))
                            (ecase (first x)
                              (+ (+ p q))
                              (- (if q (- p q) (- p)))
                              (* (* p q))
                              (/ (/ p q))
                              (min (cond ((< p q) p) ((< q p) q) ((= p q) p) (t nan)))
                              (max (cond ((> p q) p) ((> q p) q) ((= p q) p) (t nan)))
                              (abs (abs p))
                              (sqrt (cond ((nan-p p) p) ((< p 0) nan) ((zerop p) p) (t (sqrt p))))
                              (log (cond ((nan-p p) p) ((< p 0) nan) ((zerop p) (- inf))
                                         ((= p inf) p) (t (log p))))
                              (sin (if (finite p) (sin p) nan))
                              (cos (if (finite p) (cos p) nan))
                              (floor (if (finite p) (ffloor p) p))
                              (if (if (/= p 0) q r))
                              (< (if (< p q) 1d0 0d0))
                              (>= (if (>= p q) 1d0 0d0))))))))
        (ev tree)))))

(define-test range-sound
  (nami::define-synthdef 'range-sound
    (loop for (name lo hi) in *range-sound-inputs* collect (list name :range (list lo hi)))
    '((out 0 a)))
  (let ((state (sb-ext:seed-random-state 6))
        (failures '()))
    (dotimes (tree-index 30)
      (let ((tree (random-range-tree 4 state)))
        (multiple-value-bind (lo hi source) (nami:synthdef-value-range 'range-sound tree)
          (dotimes (k 2000)
            (let* ((env (loop for (name ilo ihi) in *range-sound-inputs*
                              collect (cons name (case (random 8 state)
                                                   (0 ilo)
                                                   (1 ihi)
                                                   (t (+ ilo (random (- ihi ilo) state)))))))
                   (x (range-reference tree env)))
              (unless (if (nan-p x) source (<= lo x hi))
                (push (list tree env x lo hi source) failures)))))))
    (is eq nil (first failures))))
