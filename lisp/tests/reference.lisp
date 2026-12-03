(in-package #:acousma/tests)

;;; A pure-Lisp reference renderer for the end-to-end score: the test-tone
;;; synthdef (compiler-tests.lisp) started at sample 100 with :freq 220
;;; :cutoff 1000 :q 0.707 :amp 0.25, cutoff set to 2000 at sample 1000 and
;;; freed at sample 4000, at 48 kHz.
;;;
;;; The equations and their operation order are those the compiler emits
;;; (lisp/src/compiler/ugens.lisp), in double floats, so the engine's output
;;; should match to the last bit or nearly. Node lifetime follows
;;; engine/core/engine.odin: a node started at sample S outputs from S (zero
;;; before), a parameter set at sample T applies from T (the lpf
;;; coefficients are recomputed then), and a free at sample F ends the node
;;; with sample F - 1 (zero from F).

(defparameter *score-sample-rate* 48000d0)
(defparameter *score-start* 100)
(defparameter *score-set* 1000)
(defparameter *score-free* 4000)
(defparameter *score-freq* 220d0)
(defparameter *score-cutoff* 1000d0)
(defparameter *score-cutoff-2* 2000d0)
;; The score passes :q 0.707 (a single float); PLAY converts single floats
;; through their printed form, as DEFSYNTH does, so the engine gets 0.707d0.
(defparameter *score-q* 0.707d0)
(defparameter *score-amp* 0.25d0)

(defun lpf-coefficients (freq q sr)
  "(values a1 a2 a3), in the emitted order:
g = tan((pi * min(freq, 0.49 * sr)) / sr), k = 1 / q,
a1 = 1 / (1 + g * (g + k)), a2 = g * a1, a3 = g * a2."
  (declare (type double-float freq q sr))
  (let* ((g (tan (/ (* pi (min freq (* 0.49d0 sr))) sr)))
         (k (/ 1d0 q))
         (a1 (/ 1d0 (+ 1d0 (* g (+ g k)))))
         (a2 (* g a1))
         (a3 (* g a2)))
    (values a1 a2 a3)))

(defun reference-test-tone (frames)
  "The expected output of the score for FRAMES frames: (values left right),
two (simple-array double-float (FRAMES))."
  (let ((left (make-array frames :element-type 'double-float :initial-element 0d0))
        (right (make-array frames :element-type 'double-float :initial-element 0d0))
        (sr *score-sample-rate*)
        (freq *score-freq*)
        (q *score-q*)
        (amp *score-amp*)
        (phase 0d0) (ic1 0d0) (ic2 0d0)
        (a1 0d0) (a2 0d0) (a3 0d0))
    (declare (type double-float sr freq q amp phase ic1 ic2 a1 a2 a3))
    (multiple-value-setq (a1 a2 a3) (lpf-coefficients *score-cutoff* q sr))
    (loop for i from *score-start* below (min frames *score-free*)
          do (when (= i *score-set*)
               (multiple-value-setq (a1 a2 a3) (lpf-coefficients *score-cutoff-2* q sr)))
             ;; saw
             (let ((x (- (* 2d0 phase) 1d0)))
               (incf phase (/ freq sr))
               (decf phase (ffloor phase))
               ;; lpf
               (let* ((v3 (- x ic2))
                      (v1 (+ (* a1 ic1) (* a2 v3)))
                      (v2 (+ (+ ic2 (* a2 ic1)) (* a3 v3))))
                 (setf ic1 (- (* 2d0 v1) ic1)
                       ic2 (- (* 2d0 v2) ic2))
                 ;; (* amp (lpf ...)), the same value on both channels
                 (let ((y (* amp v2)))
                   (setf (aref left i) y
                         (aref right i) y)))))
    (values left right)))
