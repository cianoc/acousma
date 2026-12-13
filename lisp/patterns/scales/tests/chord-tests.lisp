(in-package #:nami-scales/tests)

(defun chord-steps (symbol)
  "The steps above the root of the chord SYMBOL in 12-EDO."
  (let ((e (make-pitch-env :harmony (chord symbol :octave -1))))
    (loop for i from 1 to (length (chord-members (chord symbol)))
          collect (- (resolve-step (chord-tone i) e) (resolve-step (chord-tone 1) e)))))

(define-test chord-symbol-grammar
  :parent nami-scales/tests
  (loop for (symbol steps) in
        '((:c (0 4 7)) (:cm (0 3 7)) (:cmin (0 3 7)) (:cmaj (0 4 7)) (:c5 (0 7))
          (:caug (0 4 8)) (:cdim (0 3 6)) (:csus2 (0 2 7)) (:csus4 (0 5 7))
          (:c6 (0 4 7 9)) (:cm6 (0 3 7 9)) (:c6/9 (0 4 7 9 14))
          (:c7 (0 4 7 10)) (:cmaj7 (0 4 7 11)) (:cm7 (0 3 7 10)) (:cmmaj7 (0 3 7 11))
          (:cm7b5 (0 3 6 10)) (:cdim7 (0 3 6 9))
          (:c9 (0 4 7 10 14)) (:cmaj9 (0 4 7 11 14)) (:cm9 (0 3 7 10 14))
          (:c11 (0 4 7 10 14 17)) (:cm11 (0 3 7 10 14 17))
          (:c13 (0 4 7 10 14 21)) (:cmaj13 (0 4 7 11 14 21)) (:cm13 (0 3 7 10 14 17 21))
          (:c7sus4 (0 5 7 10)) (:c7sus2 (0 2 7 10)) (:cadd9 (0 4 7 14)) (:cmadd9 (0 3 7 14))
          (:cadd11 (0 4 7 17)) (:c7b5 (0 4 6 10)) (:c7#5 (0 4 8 10))
          (:c7b9 (0 4 7 10 13)) (:c7#9 (0 4 7 10 15)) (:g7#9#5 (0 4 8 10 15))
          (:fmaj7#11 (0 4 7 11 18)) (:c9#11 (0 4 7 10 14 18)) (:c13b9 (0 4 7 10 13 21))
          (:c7b13 (0 4 7 10 20)) (:b-m7 (0 3 7 10)) (:d-maj9 (0 4 7 11 14))
          (:f+dim7 (0 3 6 9)) (:c7/e (0 4 7 10)) (:cm7/b- (0 3 7 10)))
        do (is equal steps (chord-steps symbol) "~S" symbol))
  (is eq :b- (chord-root (chord :b-m7)))
  (is eq :e (chord-bass (chord :c7/e)))
  (is eq nil (chord-bass (chord :c6/9)))
  (dolist (bad '(:h7 :cxyz :c7/q :cmaj7q :c/))
    (fail (chord bad) 'pitch-error))
  (handler-case (chord :cmaj7q)
    (pitch-error (c) (is = 5 (scale-error-value c)))))

(define-test chord-tones-by-position-and-function
  :parent nami-scales/tests
  (let ((cm (make-pitch-env :harmony (chord :cm :octave 4))))
    (is = 63 (resolve-step (chord-tone 2) cm))
    (is = 72 (resolve-step (chord-tone 4) cm))
    (is = 55 (resolve-step (chord-tone 0) cm))
    (is = 51 (resolve-step (chord-tone -1) cm))
    (is = 63 (resolve-step (chord-tone :third) cm))
    (is = 75 (resolve-step (chord-tone :third :octave 1) cm))
    (is eq :function (missing-of (chord-tone :seventh) cm)))
  (let ((c7/e (make-pitch-env :harmony (chord :c7/e :octave 4))))
    (is = 64 (resolve-step (chord-tone :third) c7/e))
    (is = 60 (resolve-step (chord-tone 1) c7/e))
    (is = 52 (resolve-step (chord-tone :bass) c7/e)))
  ;; the octave: from the chord tone's :at-octave, else the chord's, else an error
  (let ((no-octave (make-pitch-env :harmony :g7)))
    (is eq :octave (missing-of (chord-tone 1) no-octave))
    (is = 43 (resolve-step (chord-tone 1 :at-octave 2) no-octave)))
  (is = 31 (resolve-step (chord-tone 1 :at-octave 1) (make-pitch-env :harmony (chord :g :octave 4))))
  (is eq :harmony (missing-of (chord-tone 1) (make-pitch-env)))
  (is eq :function (missing-of (chord-tone :bass) (make-pitch-env :harmony (chord :c :octave 4)))))

(define-test chords-in-other-tunings
  :parent nami-scales/tests
  ;; 31-EDO: a major third is 10 steps, a minor seventh 26
  (let ((e (make-pitch-env :scale :31-edo-a440 :harmony (chord :c7 :octave 4))))
    (is = 10 (- (resolve-step (chord-tone :third) e) (resolve-step (chord-tone 1) e)))
    (is = 26 (- (resolve-step (chord-tone :seventh) e) (resolve-step (chord-tone 1) e))))
  ;; just: the major third of C is 5/4
  (let ((e (make-pitch-env :scale :just-c :harmony (chord :c :octave 4))))
    (true (approx= 5/4 (/ (resolve-pitch (chord-tone :third) e) (resolve-pitch :c4 e)) 1d-12)))
  ;; explicit intervals in steps
  (let ((e (make-pitch-env :scale :19-edo-a440 :harmony (chord :c :intervals '(0 5 11) :octave 4))))
    (is = (+ 95 5) (resolve-step (chord-tone 2) e))
    (is eq :function (missing-of (chord-tone :third) e)))
  ;; a scale without fifths naming cannot spell a chord symbol
  (let ((e (make-pitch-env :scale (make-scale :bohlen-pierce :reference-step 0
                                                             :names '((:c . 0) (:e . 4)))
                           :harmony (chord :c :octave 4))))
    (is eq :spelling (missing-of (chord-tone :third) e))))
