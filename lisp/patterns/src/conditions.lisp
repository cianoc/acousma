;;;; Conditions. Every report names the pattern (if known), the span and the
;;;; offending value.

(in-package #:nami-patterns)

(define-condition pattern-error (error)
  ((detail :initarg :detail :initform "pattern error" :reader pattern-error-detail)
   (pattern :initarg :pattern :initform nil :reader pattern-error-pattern)
   (start :initarg :start :initform nil :reader pattern-error-start)
   (end :initarg :end :initform nil :reader pattern-error-end)
   (context :initarg :context :initform nil :reader pattern-error-context)
   (value :initarg :value :initform nil :reader offending-value))
  (:report (lambda (c stream)
             (format stream "~A" (pattern-error-detail c))
             (when (pattern-error-pattern c)
               (format stream "~%  pattern: ~S" (pattern-error-pattern c)))
             (when (or (pattern-error-start c) (pattern-error-end c))
               (format stream "~%  span: [~A, ~A)"
                       (pattern-error-start c) (pattern-error-end c)))
             (when (offending-value c)
               (format stream "~%  value: ~S" (offending-value c)))))
  (:documentation "The root of every error this library signals. Its readers
give the detail text, the pattern, the span, the context and the offending
value, each nil when not known."))

(define-condition time-not-rational (pattern-error) ()
  (:documentation "A time value was not an exact rational (a float, infinity,
NaN or a non-number)."))
(define-condition bad-span (pattern-error) ()
  (:documentation "A span or time parameter was out of range: an empty or
reversed query span, a negative fast/slow factor, a bad cycle length or loop."))
(define-condition no-cycle (pattern-error) ()
  (:documentation "A cycle was asked of a context whose cycle is :free."))
(define-condition fields-error (pattern-error) ()
  (:documentation "A fields map or an event value was malformed, for example a
function inside an event, an odd key-value list or a non-keyword key."))

(define-condition pattern-function-error (pattern-error)
  ((cause :initarg :cause :initform nil :reader pattern-error-cause))
  (:documentation "An error that is not a pattern-error was signalled by a
user function during a query. PATTERN-ERROR-CAUSE is the original condition."))

(define-condition step-string-error (pattern-error)
  ((position :initarg :position :initform nil :reader error-position))
  (:documentation "A step string could not be parsed. ERROR-POSITION is the
0-based character index of the problem, or nil."))

(define-condition rhythm-tree-error (pattern-error)
  ((position :initarg :position :initform nil :reader error-position))
  (:documentation "A rhythm tree could not be parsed or was malformed.
ERROR-POSITION is the path
of the bad element, as a list of indices, or nil."))

(setf (documentation 'pattern-error-detail 'function)
      "The detail text of a pattern-error."
      (documentation 'pattern-error-pattern 'function)
      "The pattern a pattern-error was signalled for, or nil."
      (documentation 'pattern-error-start 'function)
      "The start of the query span of a pattern-error, or nil."
      (documentation 'pattern-error-end 'function)
      "The end of the query span of a pattern-error, or nil."
      (documentation 'pattern-error-context 'function)
      "The query context of a pattern-error, or nil."
      (documentation 'offending-value 'function)
      "The value that caused a pattern-error, or nil."
      (documentation 'pattern-error-cause 'function)
      "The original condition wrapped by a pattern-function-error."
      (documentation 'error-position 'function)
      "Where the problem is, or nil. For a step-string-error, the 0-based
character index; for a rhythm-tree-error, the path of the bad element, as a
list of indices.")
