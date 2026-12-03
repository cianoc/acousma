(in-package #:acousma)

;;;; Futures: the result of one command, resolved by the receiver thread.
;;;; A future is resolved once, with a value (FULFIL) or a condition (FAIL);
;;;; later resolutions are ignored. AWAIT blocks until it is resolved, then
;;;; returns the value or signals the condition.

(defstruct (future (:constructor make-future (&optional request-id)))
  "The pending result of a command."
  (request-id nil)
  (lock (bt2:make-lock :name "acousma future"))
  (condvar (bt2:make-condition-variable :name "acousma future"))
  (state :pending :type (member :pending :fulfilled :failed))
  (value nil))

(define-condition future-timeout (error)
  ((future :initarg :future :reader future-timeout-future)
   (timeout :initarg :timeout :reader future-timeout-timeout))
  (:report (lambda (c s)
             (format s "No result within ~A s~@[ for request ~D~]."
                     (future-timeout-timeout c)
                     (future-request-id (future-timeout-future c))))))

(defmethod print-object ((f future) stream)
  (print-unreadable-object (f stream :type t :identity t)
    (format stream "~@[request ~D ~]~(~A~)" (future-request-id f) (future-state f))))

(defun future-done-p (future)
  "True once FUTURE has been fulfilled or failed."
  (not (eq (future-state future) :pending)))

(defun resolve (future state value)
  (bt2:with-lock-held ((future-lock future))
    (when (eq (future-state future) :pending)
      (setf (future-value future) value
            (future-state future) state)
      (bt2:condition-broadcast (future-condvar future))
      t)))

(defun fulfil (future value)
  "Resolves FUTURE with VALUE. True if this call resolved it."
  (resolve future :fulfilled value))

(defun fail (future condition)
  "Resolves FUTURE with CONDITION, which AWAIT signals. True if this call resolved it."
  (check-type condition condition)
  (resolve future :failed condition))

(defun await (future &key (timeout 5))
  "Waits up to TIMEOUT seconds (NIL: forever) for FUTURE. Returns its value, or
signals the condition it failed with, or FUTURE-TIMEOUT."
  (let ((deadline (and timeout
                       (+ (get-internal-real-time)
                          (round (* timeout internal-time-units-per-second))))))
    (multiple-value-bind (state value)
        (bt2:with-lock-held ((future-lock future))
          (loop while (eq (future-state future) :pending)
                do (if deadline
                       (let ((left (- deadline (get-internal-real-time))))
                         (when (<= left 0) (return))
                         (bt2:condition-wait (future-condvar future) (future-lock future)
                                             :timeout (/ left (float internal-time-units-per-second 1d0))))
                       (bt2:condition-wait (future-condvar future) (future-lock future))))
          (values (future-state future) (future-value future)))
      (ecase state
        (:fulfilled value)
        (:failed (error value))
        (:pending (error 'future-timeout :future future :timeout timeout))))))
