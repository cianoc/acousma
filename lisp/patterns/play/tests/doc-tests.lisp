;;;; The docstring examples of nami-play's exports run as tests.
;;;;
;;;; Some examples call STOP-PATTERN, STOP-ALL-PATTERNS, RESET-LATE-COUNT,
;;;; SHUTDOWN-SCHEDULER and PLAY-PATTERN, which act on the global scheduler.
;;;; The runs bind *SCHEDULER* to NIL (and *TEMPO* to its default), so they
;;;; see no scheduler and cannot touch one that a live session has running. No
;;;; example starts a thread.

(in-package #:nami-play/tests)

(defun call-without-scheduler (function)
  (let ((nami-play::*scheduler* nil) (nami-play::*tempo* 120))
    (funcall function)))

(define-test doc-examples
  :parent nami-play/tests
  (is equal '()
      (call-without-scheduler
       (lambda ()
         (uiop:symbol-call :nami-patterns/doc-tools :run-doc-examples "nami-play")))))

(define-test all-exports-documented
  :parent nami-play/tests
  (is equal '()
      (uiop:symbol-call :nami-patterns/doc-tools :undocumented-exports "NAMI-PLAY")))
