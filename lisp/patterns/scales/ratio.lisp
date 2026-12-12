;;;; Ratios and cents.

(in-package #:nami-scales)

(defun ratio->cents (ratio)
  "Return the size in cents of the frequency ratio RATIO, a positive real, as
a double-float: 1200 times its base-2 logarithm.

Examples:
(ratio->cents 2)
=> 1200.0d0
(round (ratio->cents 3/2))
=> 702"
  (unless (and (realp ratio) (plusp ratio))
    (error 'scale-error :detail "a ratio must be a positive real" :value ratio))
  (* 1200d0 (/ (log (float ratio 1d0)) (log 2d0))))

(defun cents->ratio (cents)
  "Return the frequency ratio of CENTS, a real, as a double-float: 2 to the
power CENTS/1200.

Examples:
(cents->ratio 1200)
=> 2.0d0
(cents->ratio 0)
=> 1.0d0"
  (unless (realp cents)
    (error 'scale-error :detail "cents must be a real" :value cents))
  (expt 2d0 (/ (float cents 1d0) 1200d0)))

;;; A step value is a rational (an exact ratio) or a double-float (cents).

(defun step-value-cents (v)
  "The cents of the step value V: a rational ratio or double-float cents."
  (if (rationalp v) (ratio->cents v) v))

(defun step-value-ratio (v)
  "The ratio of the step value V: exact for a rational, a double for cents."
  (if (rationalp v) v (cents->ratio v)))
