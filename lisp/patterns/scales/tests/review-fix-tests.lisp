(in-package #:nami-scales/tests)

;;; Findings of the whole-branch review, each pinned by a test.

(define-test kbm-irregular-tuning
  :parent nami-scales/tests
  ;; a 7-note just tuning on a linear keyboard: the middle key plays 1/1
  (let* ((tu (make-tuning :ratios '(9/8 5/4 4/3 3/2 5/3 15/8)))
         (k (read-kbm (make-string-input-stream
                       (format nil "0~%0~%127~%60~%60~%261.6255653005986~%7~%"))))
         (tab (key-table (scale-from-kbm tu k) :kbm k)))
    (true (< (abs (- (* 261.6255653005986d0 9/8) (aref tab 61))) 1d-9))
    (true (< (abs (- 261.6255653005986d0 (aref tab 60))) 1d-9))
    (true (< (abs (- (* 2 261.6255653005986d0) (aref tab 67))) 1d-9))
    (is = 56 (kbm-key-step k 60 tu))))

(define-test cents-period-edo-has-names
  :parent nami-scales/tests
  (let* ((tu (read-scl (make-string-input-stream
                        (format nil "19-EDO~%19~%~{~,5F~%~}" (loop for i from 1 to 19
                                                                   collect (* i (/ 1200d0 19)))))))
         (scale (make-scale tu :reference-step 0)))
    (is = 19 (tuning-edo tu))
    (is = 96 (note-step scale :c^4))))

(define-test chord-positions-ascend
  :parent nami-scales/tests
  (let* ((env (make-pitch-env :harmony (chord :c9 :octave 4)))
         (steps (loop for i from -6 to 11 collect (resolve-step (chord-tone i) env))))
    (true (every #'< steps (rest steps))))
  (let ((env (make-pitch-env :harmony (chord :cm :octave 4))))
    (is = 72 (resolve-step (chord-tone 4) env))
    (is = 55 (resolve-step (chord-tone 0) env))))

(define-test note-spelling-rejects-digits
  :parent nami-scales/tests
  (fail (note :c4 3) 'pitch-error))

(define-test chord-roots-take-ups
  :parent nami-scales/tests
  (let ((env (make-pitch-env :scale :31-edo-a440 :harmony (chord :c^m7 :octave 4))))
    (is = (1+ (note-step (find-scale :31-edo-a440) :c4))
        (resolve-step (chord-tone :root) env)))
  (fail (resolve-step (chord-tone :root) (make-pitch-env :harmony (chord :c^ :octave 4)))
        'pitch-error))
