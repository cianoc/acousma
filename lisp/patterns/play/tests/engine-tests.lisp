(defpackage #:nami-play/engine-tests
  (:use #:cl #:parachute))

(in-package #:nami-play/engine-tests)

(define-test nami-play/engine-tests)

(define-test engine-boots-null
  :parent nami-play/engine-tests
  (true (nami-play::null-engine-alive-p)))
