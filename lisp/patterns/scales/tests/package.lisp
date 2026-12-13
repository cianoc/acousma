(defpackage #:nami-scales/tests
  (:use #:cl #:parachute #:nami-scales))

(in-package #:nami-scales/tests)

;;; The parent of every test in this system.
(define-test nami-scales/tests)

(defun approx= (a b &optional (tolerance 1d-9))
  "True when the reals A and B differ by at most TOLERANCE."
  (<= (abs (- a b)) tolerance))
