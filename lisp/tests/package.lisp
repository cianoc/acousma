(defpackage #:acousma/tests
  (:use #:cl #:parachute)
  (:local-nicknames (#:ac #:acousma)))

(in-package #:acousma/tests)

(defun call-with-batched-build-fallback-as-error (thunk)
  "Calls THUNK, making each AC:BATCHED-BUILD-FALLBACK it signals an error:
under the test suite a batch that fails although each of its synthdefs
builds on its own is a bug. The test systems' test-op wraps its run in this.
A test that means to provoke the warning muffles it in a handler of its own."
  (handler-bind ((ac:batched-build-fallback
                   (lambda (c)
                     (error "A batched build fell back to separate libraries, which is an error under the test suite:~%~A"
                            c))))
    (funcall thunk)))
