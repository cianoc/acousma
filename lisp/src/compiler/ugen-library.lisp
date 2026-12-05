(in-package #:acousma)

;;;; The ugens (see DEFINE-UGEN in ugens.lisp). Each comment states the
;;;; equations in the operation order that both the Odin and the reference
;;;; follow; the two must match bit for bit (lisp/tests/measure-tests.lisp).

;;; Oscillators. The phase p starts at 0 and, after each sample's output, is
;;; updated as p += freq / sr, then p -= floor(p).

(defun phase-update-lines (freq)
  "The Odin of the oscillator phase update, for the operand FREQ."
  (list (format nil "$phase += ~A / sr" freq)
        "$phase -= m_floor($phase)"))

(define-ugen saw ((freq :range (0d0 24000d0) :default 440d0 :units "Hz"))
  ;; Phase starts at 0. Each sample: y = 2*phase - 1, then phase += freq / sr,
  ;; then phase -= floor(phase).
  :state (phase)
  :sample (lambda (freq)
            (list* "$out := (2 * $phase) - 1"
                   (phase-update-lines freq)))
  :reference (lambda (sr)
               (let ((sr (coerce sr 'double-float))
                     (phase 0d0))
                 (declare (type double-float sr phase))
                 (lambda (inputs)
                   (let ((freq (coerce (first inputs) 'double-float))
                         (y (- (* 2d0 phase) 1d0)))
                     (declare (type double-float freq y))
                     (incf phase (/ freq sr))
                     (decf phase (ffloor phase))
                     y))))
  :characteristic (:fundamental freq)
  :libm ("floor")
  :description "Naive (aliasing) sawtooth from -1 to 1, rising.")

(define-ugen sin-osc ((freq :range (0d0 24000d0) :default 440d0 :units "Hz"))
  ;; Each sample: y = sin((2*pi) * phase), then the phase update.
  :state (phase)
  :sample (lambda (freq)
            (list* (format nil "$out := m_sin(~A * $phase)" (odin-f64 (* 2 pi)))
                   (phase-update-lines freq)))
  :reference (lambda (sr)
               (let ((sr (coerce sr 'double-float))
                     (phase 0d0))
                 (declare (type double-float sr phase))
                 (lambda (inputs)
                   (let ((freq (coerce (first inputs) 'double-float))
                         (y (sin (* (* 2d0 pi) phase))))
                     (declare (type double-float freq y))
                     (incf phase (/ freq sr))
                     (decf phase (ffloor phase))
                     y))))
  :characteristic (:fundamental freq)
  :libm ("sin" "floor")
  :description "Sine oscillator from -1 to 1, starting at phase 0.")

(define-ugen pulse ((freq :range (0d0 24000d0) :default 440d0 :units "Hz")
                    (width :range (0d0 1d0) :default 0.5d0))
  ;; Each sample: y = 1 if phase < width else -1, then the phase update.
  :state (phase)
  :sample (lambda (freq width)
            (list* (format nil "$out := f64(1) if $phase < ~A else f64(-1)" width)
                   (phase-update-lines freq)))
  :reference (lambda (sr)
               (let ((sr (coerce sr 'double-float))
                     (phase 0d0))
                 (declare (type double-float sr phase))
                 (lambda (inputs)
                   (destructuring-bind (freq width) inputs
                     (let ((freq (coerce freq 'double-float))
                           (width (coerce width 'double-float)))
                       (declare (type double-float freq width))
                       (let ((y (if (< phase width) 1d0 -1d0)))
                         (incf phase (/ freq sr))
                         (decf phase (ffloor phase))
                         y))))))
  :characteristic (:fundamental freq)
  :libm ("floor")
  :description "Naive (aliasing) pulse wave: 1 for the first WIDTH of each period, else -1.")

;;; The Cytomic/TPT state-variable filter. Coefficients: g = tan(pi *
;;; min(freq, 0.49*sr) / sr), k = 1 / q, a1 = 1 / (1 + g*(g + k)), a2 = g*a1,
;;; a3 = g*a2. Each sample: v3 = x - ic2, v1 = a1*ic1 + a2*v3, v2 = ic2 +
;;; a2*ic1 + a3*v3, ic1 = 2*v1 - ic1, ic2 = 2*v2 - ic2; then the output:
;;; lowpass v2, highpass (x - k*v1) - v2, bandpass v1.

(defun svf-coefficient-lines (freq q)
  (list (format nil "$g := m_tan((~A * min(~A, ~A * sr)) / sr)"
                (odin-f64 pi) freq (odin-f64 0.49d0))
        (format nil "$k := 1 / ~A" q)
        "$a1 := 1 / (1 + ($g * ($g + $k)))"
        "$a2 := $g * $a1"
        "$a3 := $g * $a2"))

(defun svf-sample-lines (x output)
  "The SVF's per-sample Odin for input operand X; OUTPUT is the Odin
expression of the output."
  (list (format nil "$v3 := ~A - $ic2" x)
        "$v1 := ($a1 * $ic1) + ($a2 * $v3)"
        "$v2 := ($ic2 + ($a2 * $ic1)) + ($a3 * $v3)"
        "$ic1 = (2 * $v1) - $ic1"
        "$ic2 = (2 * $v2) - $ic2"
        ;; Not FORMAT: that makes a base-string, which prints differently
        ;; in the content hash than the literal lpf had before.
        (concatenate 'string "$out := " output)))

(defun svf-reference-coefficients (freq q sr)
  "(values a1 a2 a3 k) of the Cytomic SVF, in the emitted order."
  (declare (type double-float freq q sr))
  (let* ((g (tan (/ (* pi (min freq (* 0.49d0 sr))) sr)))
         (k (/ 1d0 q))
         (a1 (/ 1d0 (+ 1d0 (* g (+ g k)))))
         (a2 (* g a1))
         (a3 (* g a2)))
    (values a1 a2 a3 k)))

(defun make-svf-reference (sr output)
  "A reference closure (see DEFINE-UGEN) of the SVF with inputs (x freq q);
OUTPUT is (lambda (x k v1 v2) -> y)."
  (let ((sr (coerce sr 'double-float))
        (ic1 0d0) (ic2 0d0) (a1 0d0) (a2 0d0) (a3 0d0) (k 0d0)
        (last-freq nil) (last-q nil))
    (declare (type double-float sr ic1 ic2 a1 a2 a3 k)
             (type function output))
    (lambda (inputs)
      (destructuring-bind (x freq q) inputs
        (let ((x (coerce x 'double-float))
              (freq (coerce freq 'double-float))
              (q (coerce q 'double-float)))
          (declare (type double-float x freq q))
          ;; Recompute at start and whenever freq or q changes.
          (unless (and (eql freq last-freq) (eql q last-q))
            (multiple-value-setq (a1 a2 a3 k) (svf-reference-coefficients freq q sr))
            (setf last-freq freq last-q q))
          (let* ((v3 (- x ic2))
                 (v1 (+ (* a1 ic1) (* a2 v3)))
                 (v2 (+ (+ ic2 (* a2 ic1)) (* a3 v3))))
            (declare (type double-float v3 v1 v2))
            (setf ic1 (- (* 2d0 v1) ic1)
                  ic2 (- (* 2d0 v2) ic2))
            (funcall output x k v1 v2)))))))

(define-ugen lpf ((in)
                  (freq :role :coef :range (10d0 24000d0) :default 1000d0 :units "Hz")
                  (q :role :coef :range (0.1d0 40d0) :default 0.707d0))
  ;; The SVF; y = v2.
  :state (ic1 ic2)
  :coefficients #'svf-coefficient-lines
  :sample (lambda (x) (svf-sample-lines x "$v2"))
  :reference (lambda (sr)
               (make-svf-reference sr (lambda (x k v1 v2)
                                        (declare (ignore x k v1))
                                        v2)))
  :characteristic (:cutoff freq)
  :libm ("tan")
  :description "Cytomic state-variable lowpass, 12 dB/octave.")

(define-ugen hpf ((in)
                  (freq :role :coef :range (10d0 24000d0) :default 1000d0 :units "Hz")
                  (q :role :coef :range (0.1d0 40d0) :default 0.707d0))
  ;; The SVF; y = (x - k*v1) - v2.
  :state (ic1 ic2)
  :coefficients #'svf-coefficient-lines
  :sample (lambda (x) (svf-sample-lines x (format nil "(~A - ($k * $v1)) - $v2" x)))
  :reference (lambda (sr)
               (make-svf-reference sr (lambda (x k v1 v2)
                                        (declare (type double-float x k v1 v2))
                                        (- (- x (* k v1)) v2))))
  :characteristic (:cutoff freq)
  :libm ("tan")
  :description "Cytomic state-variable highpass, 12 dB/octave.")

(define-ugen bpf ((in)
                  (freq :role :coef :range (10d0 24000d0) :default 1000d0 :units "Hz")
                  (q :role :coef :range (0.1d0 40d0) :default 0.707d0))
  ;; The SVF; y = v1 (constant skirt gain: the peak gain is q).
  :state (ic1 ic2)
  :coefficients #'svf-coefficient-lines
  :sample (lambda (x) (svf-sample-lines x "$v1"))
  :reference (lambda (sr)
               (make-svf-reference sr (lambda (x k v1 v2)
                                        (declare (ignore x k v2))
                                        v1)))
  :characteristic (:center freq)
  :libm ("tan")
  :description "Cytomic state-variable bandpass, constant skirt gain.")

;;; One-pole lowpass.

(define-ugen onepole ((in)
                      (freq :role :coef :range (1d0 24000d0) :default 1000d0 :units "Hz"))
  ;; Coefficient: b = exp(((-2*pi) * min(freq, 0.49*sr)) / sr). Each sample:
  ;; y = (1 - b)*x + b*z, then z = y.
  :state (z)
  :coefficients (lambda (freq)
                  (list (format nil "$b := m_exp((~A * min(~A, ~A * sr)) / sr)"
                                (odin-f64 (* -2 pi)) freq (odin-f64 0.49d0))))
  :sample (lambda (x)
            (list (format nil "$out := ((1 - $b) * ~A) + ($b * $z)" x)
                  "$z = $out"))
  :reference (lambda (sr)
               (let ((sr (coerce sr 'double-float))
                     (z 0d0) (b 0d0) (last-freq nil))
                 (declare (type double-float sr z b))
                 (lambda (inputs)
                   (destructuring-bind (x freq) inputs
                     (let ((x (coerce x 'double-float))
                           (freq (coerce freq 'double-float)))
                       (declare (type double-float x freq))
                       ;; Recompute at start and whenever freq changes.
                       (unless (eql freq last-freq)
                         (setf b (exp (/ (* (* -2d0 pi) (min freq (* 0.49d0 sr))) sr))
                               last-freq freq))
                       (let ((y (+ (* (- 1d0 b) x) (* b z))))
                         (declare (type double-float y))
                         (setf z y)
                         y))))))
  :characteristic (:cutoff freq)
  :libm ("exp")
  :description "One-pole lowpass, 6 dB/octave.")
