(in-package #:nami-scales/tests)

(define-test degrees-across-octaves
  :parent nami-scales/tests
  (let ((m (mode :major :c4)))
    (is = 60 (degree-step m 0))
    (is = 72 (degree-step m 7))
    (is = 59 (degree-step m -1))
    (is = 48 (degree-step m -7))
    (is = 52 (degree-step m 2 :octave -1))
    (is = 76 (degree-step m 2 :octave 1))
    (is = 86 (degree-step m 15))))

(define-test fractional-degrees-interpolate-in-cents
  :parent nami-scales/tests
  (let* ((m (mode :major :c4)) (s (mode-scale m)))
    ;; halfway between A4 and B4 in cents is 100 cents above A4
    (true (approx= (* 440d0 (expt 2d0 1/12)) (step-freq s (degree-step m 11/2)) 1d-9))
    ;; halfway between B4 and C5: 50 cents above B4
    (true (approx= 143/2 (degree-step m 13/2) 1d-9))
    ;; just: halfway in cents between E (5/4) and F (4/3) above C4
    (let* ((jm (mode :major :c4 :scale :just-c))
           (js (mode-scale jm))
           (f (step-freq js (degree-step jm 5/2))))
      (true (approx= (/ (+ (ratio->cents 5/4) (ratio->cents 4/3)) 2)
                     (ratio->cents (/ f (step-freq js 60))) 1d-6)))
    ;; below the root
    (true (approx= 119/2 (degree-step m -1/2) 1d-6))))

(define-test modes-rotations-subsets
  :parent nami-scales/tests
  (let ((d (mode-rotate (mode :major :c4) 1)))
    (is equalp #(0 2 3 5 7 9 10) (mode-degrees d))
    (is = 62 (mode-root-step d))
    (is equalp (mode-degrees (mode :dorian :d4)) (mode-degrees d)))
  (is equalp #(0 2 3 5 7 8 10) (mode-degrees (mode-rotate (mode :major :c4) -2)))
  (let ((p (mode-subset (mode :major :c4) '(0 1 2 4 5))))
    (is = 67 (degree-step p 3))
    (is = 72 (degree-step p 5)))
  (fail (mode-subset (mode :major :c4) '(0 0 2)) 'scale-error)
  (fail (mode-subset (mode :major :c4) '(0 7)) 'scale-error)
  (fail (mode :no-such :c4) 'scale-error)
  (fail (make-mode :12-edo-a440 :c4 '(2 2 3 2 2)) 'scale-error)
  ;; every template fills a 12-step period
  (dolist (name '(:chromatic :major :minor :harmonic-minor :melodic-minor :neapolitan-minor
                  :hungarian-minor :ionian :dorian :phrygian :lydian :mixolydian :aeolian
                  :locrian :whole-tone :altered :major-pentatonic :minor-pentatonic
                  :suspended-pentatonic :blues-minor :japanese-pentatonic))
    (true (mode-p (mode name :c4)))))

(define-test bohlen-pierce-mode-crosses-its-period
  :parent nami-scales/tests
  (let* ((bp (make-scale :bohlen-pierce :reference-step 0 :reference-freq 100))
         (m (make-mode bp 0 '(2 1 1 2 1 2 1 2 1))))
    (is = 13 (degree-step m 9))
    (true (approx= 300d0 (step-freq bp (degree-step m 9)) 1d-9))
    (is = -11 (degree-step m -8))))

(define-test nearest
  :parent nami-scales/tests
  (multiple-value-bind (step names cents) (nearest-note (find-scale :12-edo-a440) 445d0)
    (is = 69 step)
    (is eq :a4 (first names))
    (true (approx= 19.56 cents 0.01)))
  (is = 70 (nearest-note (find-scale :12-edo-a440) 460))
  (is = 66 (nearest-note (find-scale :just-c) 370))
  (multiple-value-bind (d o c) (nearest-degree (mode :major :c4) 440)
    (is = 5 d) (is = 0 o) (true (approx= 0 c 1d-9)))
  (multiple-value-bind (d o) (nearest-degree (mode :major :c4) 1050)
    (is = 0 d) (is = 2 o))
  (fail (nearest-note (find-scale :12-edo-a440) 0) 'scale-error))
