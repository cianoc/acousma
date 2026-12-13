(in-package #:nami-scales/tests)

(define-test pitch-error-report
  :parent nami-scales/tests
  (let ((c (make-condition 'pitch-error :detail "no mode" :pitch 2 :missing :mode)))
    (is string= (format nil "no mode~%  pitch: 2~%  missing: :MODE")
        (princ-to-string c))
    (is eq :mode (pitch-error-missing c))))

(define-test scala-error-report
  :parent nami-scales/tests
  (is string= "a.scl:4: bad pitch"
      (princ-to-string (make-condition 'scala-error :detail "bad pitch"
                                                    :file "a.scl" :line 4))))

;;; Every export is documented, and its examples run.
(define-test doc-examples
  :parent nami-scales/tests
  (is equal '()
      (uiop:symbol-call :nami-patterns/doc-tools :run-doc-examples "nami-scales")))

(define-test all-exports-documented
  :parent nami-scales/tests
  (is equal '()
      (uiop:symbol-call :nami-patterns/doc-tools :undocumented-exports "NAMI-SCALES")))
