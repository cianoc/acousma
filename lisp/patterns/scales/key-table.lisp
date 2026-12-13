;;;; The per-key frequency table an engine tuning takes.

(in-package #:nami-scales)

(defun key-table (scale &key (keys 128) kbm)
  "Return a (simple-array double-float (KEYS)) of the frequency in Hz of each
key from 0 below KEYS (128 by default) in SCALE. Without KBM, key k plays
step k. With KBM (see READ-KBM), key k plays the step KBM-KEY-STEP gives, and
an unmapped key holds 0d0. This is the Lisp side of the engine's per-key
tuning table; its exact format is fixed by the engine plan that adds tunings.

Examples:
(aref (key-table (find-scale :12-edo-a440)) 69)
=> 440.0d0
(length (key-table (find-scale :just-c) :keys 256))
=> 256"
  (unless (and (integerp keys) (plusp keys))
    (error 'scale-error :detail "KEYS must be a positive integer" :value keys))
  (let ((scale (find-scale scale))
        (table (make-array keys :element-type 'double-float :initial-element 0d0)))
    (dotimes (k keys table)
      (let ((step (if kbm (kbm-key-step kbm k (scale-tuning scale)) k)))
        (when step
          (setf (aref table k) (step-freq scale step)))))))
