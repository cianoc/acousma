;;;; Frequency to the nearest note or degree.

(in-package #:nami-scales)

(defun freq-cents (scale freq)
  "The absolute cents (on the tuning's step-0 axis) of FREQ in SCALE."
  (unless (and (realp freq) (plusp freq))
    (error 'scale-error :detail "a frequency must be a positive real" :value freq))
  (+ (tuning-step-cents (scale-tuning scale) (scale-reference-step scale))
     (ratio->cents (/ (float freq 1d0) (scale-reference-freq scale)))))

(defun nearest-note (scale freq)
  "Return three values for the frequency FREQ (Hz, a positive real) in SCALE:
the nearest integer step, its note names (see STEP-NAMES), and how far FREQ
is from that step, in cents (positive when FREQ is higher).

Examples:
(multiple-value-bind (step names) (nearest-note (find-scale :12-edo-a440) 445)
  (list step (first names)))
=> (69 :A4)
(round (nth-value 2 (nearest-note (find-scale :12-edo-a440) 445)) 1/100)
=> 1956"
  (let* ((tuning (scale-tuning scale))
         (target (freq-cents scale freq))
         (period (step-value-cents (tuning-period tuning)))
         (n (tuning-size tuning))
         (s (round (* target n) period)))
    (flet ((dist (k) (abs (- target (tuning-step-cents tuning k)))))
      (loop while (< (dist (1+ s)) (dist s)) do (incf s))
      (loop while (< (dist (1- s)) (dist s)) do (decf s)))
    (values s (step-names scale s) (- target (tuning-step-cents tuning s)))))

(defun nearest-degree (mode freq)
  "Return three values for the frequency FREQ (Hz) in MODE: the nearest
degree (from 0 below the mode's size), its octave relative to the root's
(0 for the root's period), and how far FREQ is from it, in cents.

Examples:
(multiple-value-bind (degree octave) (nearest-degree (mode :major :c4) 440)
  (list degree octave))
=> (5 0)
(multiple-value-bind (degree octave) (nearest-degree (mode :major :c4) 130)
  (list degree octave))
=> (0 -1)"
  (let* ((scale (mode-scale mode))
         (tuning (scale-tuning scale))
         (target (freq-cents scale freq))
         (period (step-value-cents (tuning-period tuning)))
         (q (floor (- target (tuning-step-cents tuning (mode-root-step mode))) period))
         (best nil))
    (loop for octave from (1- q) to (1+ q)
          do (loop for d from 0 below (mode-size mode)
                   for diff = (- target (tuning-step-cents tuning (degree-step mode d :octave octave)))
                   when (or (null best) (< (abs diff) (abs (third best))))
                     do (setf best (list d octave diff))))
    (values-list best)))
