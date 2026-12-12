(in-package #:nami-scales/tests)

(defun scl (text) (read-scl (make-string-input-stream text)))
(defun kbm-of (text) (read-kbm (make-string-input-stream text)))

(defun scl-error-line (text)
  (handler-case (progn (scl text) :no-error)
    (scala-error (c) (scala-error-line c))))

(define-test read-scl-basic
  :parent nami-scales/tests
  (let ((tn (scl (format nil "! test.scl~%!~%A small scale~% 3~%!~%5/4~% 701.955 fifth~%2~%"))))
    (is equalp #(1 5/4 701.955d0) (tuning-steps tn))
    (is = 2 (tuning-period tn))
    (is string= "A small scale" (tuning-description tn)))
  ;; a bare integer is a ratio n/1; a token after the value is ignored
  (is = 3 (tuning-period (scl (format nil "x~%1~%3 tritave~%"))))
  ;; 700 without a dot is the ratio 700/1, so it does not ascend into 2/1
  (is = 4 (scl-error-line (format nil "x~%2~%700~%2/1~%")))
  ;; ".5"-style and "5."-style decimals
  (is equalp #(1 0.5d0) (tuning-steps (scl (format nil "x~%2~%.5~%1200.~%"))))
  ;; an empty description line is still the description
  (is string= "" (tuning-description (scl (format nil "~%1~%2/1~%"))))
  ;; trailing blank lines are fine
  (true (tuning-p (scl (format nil "x~%1~%2/1~%~%~%")))))

(define-test read-scl-errors
  :parent nami-scales/tests
  (is = 4 (scl-error-line (format nil "x~%2~%5/4~%3/0~%")))
  (is = 3 (scl-error-line (format nil "x~%2~%-100.0~%2/1~%")))
  (is = 3 (scl-error-line (format nil "x~%2~%5/4abc~%2/1~%")))
  (is = 3 (scl-error-line (format nil "x~%2~%1.2e3~%2/1~%")))
  (is = 2 (scl-error-line (format nil "x~%two~%")))
  (is = 2 (scl-error-line (format nil "x~%0~%")))
  (is = 4 (scl-error-line (format nil "x~%3~%5/4~%")))
  (is = 5 (scl-error-line (format nil "x~%2~%5/4~%2/1~%9/4~%")))
  (is = 4 (scl-error-line (format nil "x~%2~%3/2~%5/4~%")))
  (is = 3 (scl-error-line (format nil "x~%2~%~%5/4~%"))))

(define-test read-scl-file-names-the-file
  :parent nami-scales/tests
  (let ((path (merge-pathnames "data/bad.scl" (asdf:system-relative-pathname
                                               :nami-scales "scales/tests/"))))
    (handler-case (progn (read-scl path) (fail-test))
      (scala-error (c)
        (true (search "bad.scl" (scala-error-file c)))
        (is = 6 (scala-error-line c))
        (true (search "bad.scl:6:" (princ-to-string c)))))
    (let ((good (read-scl (merge-pathnames "data/just.scl" (asdf:system-relative-pathname
                                                            :nami-scales "scales/tests/")))))
      (is equalp (tuning-steps (find-tuning :just-5-limit)) (tuning-steps good)))))

(defun fail-test () (error "expected a scala-error"))

(define-test write-scl-round-trips
  :parent nami-scales/tests
  (dolist (tn (list (find-tuning :just-5-limit) (find-tuning :31-edo)
                    (find-tuning :bohlen-pierce)
                    (make-tuning :cents '(100.123456789d0 203.5d0) :period-cents 1210.25d0)))
    (let ((back (scl (with-output-to-string (s) (write-scl tn s)))))
      (is equalp (tuning-steps tn) (tuning-steps back))
      (is eql (tuning-period tn) (tuning-period back)))))

(define-test read-kbm-basic-and-errors
  :parent nami-scales/tests
  (let ((k (kbm-of (format nil "! a.kbm~%12~%0~%127~%60~%69~%440.0~%12~%0~%1~%2~%3~%4~%5~%6~%7~%8~%9~%10~%11~%"))))
    (is = 12 (kbm-size k))
    (is = 440d0 (kbm-reference-freq k))
    (is = 69 (kbm-reference-key k)))
  (is equalp #(0 nil 2) (kbm-mapping (kbm-of (format nil "3~%0~%127~%60~%69~%440~%3~%0~%x~%2~%"))))
  (is equalp #() (kbm-mapping (kbm-of (format nil "0~%0~%127~%60~%69~%440~%12~%"))))
  (flet ((line-of (text) (handler-case (progn (kbm-of text) :no-error)
                           (scala-error (c) (scala-error-line c)))))
    (is = 9 (line-of (format nil "3~%0~%127~%60~%69~%440~%3~%0~%y~%2~%")))
    (is = 6 (line-of (format nil "3~%0~%127~%60~%69~%-440~%3~%")))
    (is = 10 (line-of (format nil "3~%0~%127~%60~%69~%440~%3~%0~%1~%")))
    (is = 10 (line-of (format nil "2~%0~%127~%60~%69~%440~%3~%0~%1~%2~%")))))
