;;;; How the test systems run their suites (see their test-op in
;;;; lisp/acousma.asd). Under the suites a batched build that falls back
;;;; (AC:BATCHED-BUILD-FALLBACK: the batch failed, but each of its synthdefs
;;;; built on its own) is a bug. It fails the test it happens in, through
;;;; Parachute's own results, and the run goes on; one outside any test is
;;;; recorded and fails NO-BATCHED-BUILD-FALLBACK-OUTSIDE-TESTS, run last.

(defpackage #:acousma/test-run
  (:use #:cl #:parachute)
  (:local-nicknames (#:ac #:acousma))
  (:export #:run-suites
           #:call-with-batched-build-fallbacks-recorded
           #:*batched-build-fallbacks*
           #:no-batched-build-fallback-outside-tests))

(in-package #:acousma/test-run)

(defvar *batched-build-fallbacks* '()
  "Each batched-build fallback seen by CALL-WITH-BATCHED-BUILD-FALLBACKS-RECORDED,
newest first, as (names error-text test): the batch's synthdef names, the
batch error's report, and the name of the test it happened in (NIL outside
any test).")

(defun current-test-result ()
  "The result of the Parachute test running now, or NIL outside any test."
  (and (typep *parent* 'test-result) *parent*))

(defun note-batched-build-fallback (c)
  "The handler of CALL-WITH-BATCHED-BUILD-FALLBACKS-RECORDED: records C,
fails the current test (if any) with a result naming the batch's synthdefs
and its error, and muffles C."
  (let* ((names (ac:batched-build-fallback-names c))
         (error-text (princ-to-string (ac:batched-build-fallback-error c)))
         (test (current-test-result))
         (report (princ-to-string c)))
    (push (list names error-text (and test (name (expression test))))
          *batched-build-fallbacks*)
    (when test
      ;; A failed result in the current test, as FALSE would add: its value,
      ;; the warning's report, is not NIL.
      (eval-in-context *context*
                       (make-instance 'comparison-result
                                      :expression `(no-batched-build-fallback ,names)
                                      :value-form `(batched-build-fallback ,names)
                                      :body (lambda () report)
                                      :expected 'nil
                                      :comparison 'eql
                                      :description report)))
    (muffle-warning c)))

(defun call-with-batched-build-fallbacks-recorded (thunk)
  "Calls THUNK with each AC:BATCHED-BUILD-FALLBACK it signals handled by
NOTE-BATCHED-BUILD-FALLBACK (recorded, failing the current test, muffled);
other warnings pass. *BATCHED-BUILD-FALLBACKS* starts empty for the call.
Returns THUNK's values."
  (let ((*batched-build-fallbacks* '()))
    (handler-bind ((ac:batched-build-fallback #'note-batched-build-fallback))
      (funcall thunk))))

(define-test no-batched-build-fallback-outside-tests
  ;; Run last by RUN-SUITES. A fallback inside a test failed that test already.
  (let ((outside (remove-if #'third (reverse *batched-build-fallbacks*))))
    (is = 0 (length outside)
        "~D batched build~:P fell back outside any test:~{~%~%~{Synthdefs ~{~S~^, ~}; the batch's error:~%~A~}~}"
        (length outside) (mapcar (lambda (f) (list (first f) (second f))) outside))))

(defun run-suites (&rest suites)
  "Runs SUITES, (name thunk) lists whose thunk runs a Parachute suite and
returns its report, in order, under CALL-WITH-BATCHED-BUILD-FALLBACKS-RECORDED,
then NO-BATCHED-BUILD-FALLBACK-OUTSIDE-TESTS. Returns the names of those
that did not pass, the last one named \"no batched-build fallback outside
tests\"."
  (call-with-batched-build-fallbacks-recorded
   (lambda ()
     (let ((failed (loop for (name thunk) in suites
                         unless (eq :passed (status (funcall thunk)))
                           collect name)))
       (if (eq :passed (status (test 'no-batched-build-fallback-outside-tests)))
           failed
           (append failed (list "no batched-build fallback outside tests")))))))
