(in-package #:nami-patterns/tests)

(define-test package-loads
  :parent nami-patterns/tests
  (true (find-package :nami-patterns)))
