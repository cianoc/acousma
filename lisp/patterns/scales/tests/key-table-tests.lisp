(in-package #:nami-scales/tests)

(define-test key-tables
  :parent nami-scales/tests
  (let ((tab (key-table (find-scale :12-edo-a440))))
    (is = 128 (length tab))
    (is = 440d0 (aref tab 69))
    (is = 880d0 (aref tab 81))
    (true (typep tab '(simple-array double-float (128)))))
  (let* ((k (read-kbm (make-string-input-stream
                       (format nil "12~%0~%127~%60~%69~%440~%12~%0~%x~%2~%3~%4~%5~%6~%7~%8~%9~%10~%11~%"))))
         (tab (key-table (scale-from-kbm :12-edo k) :kbm k)))
    (is = 0d0 (aref tab 61))
    (is = 0d0 (aref tab 73))
    (is = 440d0 (aref tab 69)))
  (fail (key-table (find-scale :12-edo-a440) :keys 0) 'scale-error))

(define-test pitch-equality
  :parent nami-scales/tests
  (true (pitch= (degree 2 :mode (mode :major :c4)) (degree 2 :mode (mode :major :c4))))
  (false (pitch= (degree 2) (midi 2)))
  (false (pitch= (ratio-pitch 3/2 :above :c4) (ratio-pitch 3/2 :above :d4)))
  (true (pitch= (ratio-pitch 3/2 :above (degree 1)) (ratio-pitch 3/2 :above (degree 1)))))
