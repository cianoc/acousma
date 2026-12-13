(in-package #:nami-scales/tests)

(defun env (&rest args) (apply #'make-pitch-env args))
(defun missing-of (pitch env)
  (handler-case (progn (resolve-step pitch env) :no-error)
    (pitch-error (c) (pitch-error-missing c))))

(define-test note-and-midi-defaults
  :parent nami-scales/tests
  (is = 440d0 (resolve-pitch :a4 (env)))
  (true (approx= (* 261.6255653005986d0 (expt 2d0 (/ 50d0 1200))) (resolve-pitch (midi 60.5) (env)) 1d-9))
  (is = 0 (resolve-step (note :c -1) (env)))
  (is = 11 (resolve-step (note :b -1) (env)))
  (is = -1 (resolve-step (note :c- -1) (env)))
  ;; with a scale set, note names and MIDI numbers use it
  (true (approx= (* 5/4 261.6255653005986d0) (resolve-pitch :e4 (env :scale :just-c)) 1d-9))
  (is = 64 (resolve-step (midi 64) (env :scale :just-c))))

(define-test degrees
  :parent nami-scales/tests
  (let ((cmaj (mode :major :c4)))
    (is = 64 (resolve-step (degree 2) (env :mode cmaj)))
    (is = 52 (resolve-step (degree 2 :octave -1) (env :mode cmaj)))
    (is eq :mode (missing-of (degree 2) (env)))
    ;; the degree's own mode wins over the environment's
    (is = 59 (resolve-step (degree 1 :mode (mode :minor :a3)) (env :mode cmaj)))
    ;; a degree in a just mode resolves in the mode's scale
    (multiple-value-bind (step scale) (resolve-step (degree 4) (env :mode (mode :major :c4 :scale :just-c)))
      (is = 67 step)
      (is eq :just-c (scale-name scale)))))

(define-test ratios-and-cents
  :parent nami-scales/tests
  (let ((just (env :scale :just-c)))
    ;; exact: lands on the step
    (is eql 67 (resolve-step (ratio-pitch 3/2 :above :c4) just))
    (is eql 76 (resolve-step (ratio-pitch 5/2 :above :c4) just))
    (true (approx= (* 3/2 (resolve-pitch :c4 just)) (resolve-pitch (ratio-pitch 3/2 :above :c4) just) 1d-9))
    ;; a 7/4 is no step of 5-limit just: a fractional step
    (true (not (integerp (resolve-step (ratio-pitch 7/4 :above :c4) just)))))
  (is = 660d0 (resolve-pitch (ratio-pitch 3/2 :above :a4) (env)))
  (is = 880d0 (resolve-pitch (cents 1200 :above :a4) (env)))
  ;; no :above: the mode root
  (is = 67 (resolve-step (ratio-pitch 3/2) (env :mode (mode :major :c4 :scale :just-c))))
  (is eq :mode (missing-of (ratio-pitch 3/2) (env)))
  (is = 300d0 (resolve-pitch (hz 300) (env))))

(define-test transposition
  :parent nami-scales/tests
  (is = 62 (resolve-step :c4 (env :transpose 2)))
  (is = 880d0 (resolve-pitch :a4 (env :transpose 12)))
  (is = 660d0 (resolve-pitch :a4 (env :transpose (ratio-pitch 3/2))))
  (is eql 67 (resolve-step :c4 (env :scale :just-c :transpose (ratio-pitch 3/2))))
  (true (approx= 880d0 (resolve-pitch :a4 (env :transpose (cents 1200))) 1d-9))
  ;; a frequency is not transposed
  (is = 300d0 (resolve-pitch (hz 300) (env :transpose 7)))
  (fail (make-pitch-env :transpose (ratio-pitch 3/2 :above :c4)) 'scale-error)
  (fail (make-pitch-env :transpose :up) 'scale-error))

(define-test pitch-arithmetic
  :parent nami-scales/tests
  (is equalp (degree 2) (pitch+ (degree 0) 2))
  (is equalp (degree -1 :octave 1) (pitch+ (degree 1 :octave 1) -2))
  (is equalp (midi 61) (pitch+ (midi 60) 1))
  (is equalp (cents 150 :above :c4) (pitch+ (cents 100 :above :c4) 50))
  (is equalp (chord-tone 3) (pitch+ (chord-tone 1) 2))
  (fail (pitch+ :c4 1) 'scale-error)
  (fail (pitch+ (chord-tone :third) 1) 'scale-error)
  (fail (pitch+ (hz 440) 1) 'scale-error)
  (fail (pitch+ (ratio-pitch 3/2) 1) 'scale-error))

(define-test pitch-predicates-and-errors
  :parent nami-scales/tests
  (true (pitch-p :c+4))
  (false (pitch-p :bd))
  (false (pitch-p :c))
  (false (pitch-p 440))
  (fail (degree :two) 'pitch-error)
  (fail (chord-tone :tenth) 'pitch-error)
  (fail (ratio-pitch 0) 'pitch-error)
  (fail (hz -1) 'pitch-error)
  (fail (note :c 1.5) 'pitch-error)
  (fail (resolve-pitch 60 (env)) 'pitch-error)
  (fail (resolve-pitch :c4 nil) 'scale-error))
