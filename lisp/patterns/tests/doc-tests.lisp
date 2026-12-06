;;;; The docstring examples of nami-patterns' exports run as tests.

(in-package #:nami-patterns/tests)

(define-test doc-examples
  :parent nami-patterns/tests
  (is equal '()
      (uiop:symbol-call :nami-patterns/doc-tools :run-doc-examples
                        "nami-patterns")))

(define-test all-exports-documented
  :parent nami-patterns/tests
  (is equal '()
      (uiop:symbol-call :nami-patterns/doc-tools :undocumented-exports
                        "NAMI-PATTERNS")))
