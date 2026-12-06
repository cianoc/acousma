;;;; The docstring examples of nami-patterns' exports run as tests.

(in-package #:nami-patterns/tests)

(defparameter *doc-part-1-symbols*
  '(;; conditions
    "pattern-error" "pattern-error-pattern" "pattern-error-start"
    "pattern-error-end" "pattern-error-context"
    "time-not-rational" "offending-value"
    "bad-span" "no-cycle" "fields-error"
    "pattern-function-error" "pattern-error-cause"
    "step-string-error" "rhythm-tree-error" "error-position"
    ;; time and context
    "check-time"
    "make-context" "context-cycle" "context-seed" "context-pass" "context-loop"
    "context-with"
    "cycle-of" "cycle-start" "cycle-end" "map-cycles"
    ;; values
    "fields" "field" "fields-keys" "merge-fields" "fields-p" "map-fields"
    "tuple" "tuple-p" "tuple-length" "tuple-ref" "tuple-values"
    "value="
    ;; events
    "make-event" "event-whole-start" "event-whole-end" "event-part-start"
    "event-part-end" "event-value" "event-onset-p"
    ;; patterns
    "make-pattern" "pattern-p" "pattern-meta" "query" "do-events"
    "to-pattern" "pure" "silence" "pmap" "pfilter" "pfilter-onsets"
    "bind" "join" "fast" "slow" "shift" "with-cycle" "cycle-number" "pass-number"
    "repeat-each-pass"
    ;; sequencing and passages
    "seq" "fastcat" "cat" "timecat" "stack"
    "passage" "passage-length" "then" "par" "fit" "loop-passage")
  "The exports documented in part 1 of the reference, by package.lisp group.")

(define-test doc-examples-part-1
  :parent nami-patterns/tests
  (is equal '()
      (uiop:symbol-call :nami-patterns/doc-tools :run-doc-examples
                        "nami-patterns" :symbols *doc-part-1-symbols*))
  (is equal '()
      (remove-if-not
       (lambda (sym)
         (member (symbol-name sym) *doc-part-1-symbols* :test #'string-equal))
       (uiop:symbol-call :nami-patterns/doc-tools :undocumented-exports
                         "NAMI-PATTERNS"))))
