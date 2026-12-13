(in-package #:nami-scales/tests)

(defun et12 () (find-scale :12-edo-a440))

(define-test step-freq-12-edo
  :parent nami-scales/tests
  (is = 440d0 (step-freq (et12) 69))
  (is = 880d0 (step-freq (et12) 81))
  (true (approx= 261.6255653005986d0 (step-freq (et12) 60) 1d-9))
  ;; a fractional step interpolates in cents
  (true (approx= (* 440d0 (expt 2d0 (/ 50d0 1200))) (step-freq (et12) 139/2) 1d-9)))

(define-test note-names-12-edo
  :parent nami-scales/tests
  (let ((s (et12)))
    (is = 60 (note-step s :c4))
    (is = 61 (note-step s :c+4))
    (is = 61 (note-step s :d-4))
    (is = 59 (note-step s :c-4))
    (is = 60 (note-step s :b+3))
    (is = 62 (note-step s :c++4))
    (is = 12 (note-step s :c0))
    (is = 69 (note-step s :a4))
    (is equal '(:c4 :b+3 :d--4) (step-names s 60))
    (is equal '(:c+4 :d-4 :b++3) (step-names s 61))
    (is equal '() (step-names s 5))     ; octave -1 has no keyword
    (is equal '() (step-names s 121/2))))

(define-test malformed-note-names
  :parent nami-scales/tests
  (dolist (k '(:h4 :c :c4+ :c-+4 :c^v4 :c+++4 :+4))
    (fail (note-step (et12) k) 'pitch-error))
  (fail (note-step (et12) "c4") 'pitch-error))

(define-test ups-and-downs
  :parent nami-scales/tests
  ;; 12-EDO: ^ and v are an error naming the tuning
  (handler-case (progn (note-step (et12) :c^4) (error "no error"))
    (pitch-error (c)
      (is eq :spelling (pitch-error-missing c))
      (is eq :12-edo (scale-error-value c))
      (true (search "12-EDO" (princ-to-string c)))))
  ;; 24-EDO: ^ is one step, a quarter-tone; a sharp is two steps
  (let ((s (find-scale :24-edo-a440)))
    (is = 121 (note-step s :c^4))
    (is = 122 (note-step s :c+4))
    (true (approx= 50d0 (ratio->cents (/ (step-freq s 121) (step-freq s 120))) 1d-9))
    (is eq :c^4 (first (step-names s 121))))
  ;; 31-EDO: ^^ is two steps, and a sharp (the apotome) is two steps
  (let ((s (find-scale :31-edo-a440)))
    (is = (+ 155 2) (note-step s :c^^4))
    (is = (+ 155 2) (note-step s :c+4))
    (is = (+ 155 1) (note-step s :c^4)))
  ;; 19-EDO: a sharp is one step
  (is = 96 (note-step (find-scale :19-edo-a440) :c+4))
  ;; a just tuning is not an equal division
  (fail (note-step (find-scale :just-c) :c^4) 'pitch-error))

(define-test just-scale
  :parent nami-scales/tests
  (let ((s (find-scale :just-c)))
    (is = 60 (note-step s :c4))
    (true (approx= (* 5/4 (step-freq s 60)) (step-freq s (note-step s :e4)) 1d-9))
    ;; exact: the ratio between steps is rational
    (is = 3/2 (nami-scales::step-ratio s 67))))

(define-test scales-without-names
  :parent nami-scales/tests
  (let ((bp (make-scale :bohlen-pierce :reference-step 0)))
    (fail (note-step bp :c4) 'pitch-error)
    (is equal '() (step-names bp 3))
    (is = 3 (round (/ (step-freq bp 13) (step-freq bp 0))))))

(define-test kbm-scales
  :parent nami-scales/tests
  (let ((k (read-kbm (make-string-input-stream
                      (format nil "12~%0~%127~%60~%69~%440~%12~%0~%x~%2~%3~%4~%5~%6~%7~%8~%9~%10~%11~%")))))
    (is = 64 (kbm-key-step k 64 :12-edo))
    (is eq nil (kbm-key-step k 61 :12-edo))
    (is eq nil (kbm-key-step k 73 :12-edo))
    (is = 48 (kbm-key-step k 48 :12-edo))
    (is = 440d0 (step-freq (scale-from-kbm :12-edo k) 69))))
