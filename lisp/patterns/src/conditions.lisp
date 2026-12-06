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
               (format stream "~%  value: ~S" (offending-value c))))))

(define-condition time-not-rational (pattern-error) ())
(define-condition bad-span (pattern-error) ())
(define-condition no-cycle (pattern-error) ())
(define-condition fields-error (pattern-error) ())

(define-condition pattern-function-error (pattern-error)
  ((cause :initarg :cause :initform nil :reader pattern-error-cause)))

(define-condition step-string-error (pattern-error)
  ((position :initarg :position :initform nil :reader error-position)))

(define-condition rhythm-tree-error (pattern-error)
  ((position :initarg :position :initform nil :reader error-position)))
