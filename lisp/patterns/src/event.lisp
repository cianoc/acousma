;;;; Events: a value with a whole (nil when continuous) and a part.

(in-package #:nami-patterns)

(defstruct (event (:constructor make-event
                      (&key whole-start whole-end part-start part-end value))
                  (:copier nil))
  whole-start whole-end part-start part-end value)

(setf (documentation 'make-event 'function)
      "Make an event from :whole-start, :whole-end, :part-start, :part-end and
:value. The whole bounds are nil for a continuous event."
      (documentation 'event-whole-start 'function)
      "The start of the event's whole, or nil when it is continuous."
      (documentation 'event-whole-end 'function)
      "The end of the event's whole, or nil when it is continuous."
      (documentation 'event-part-start 'function)
      "The start of the event's part, a rational."
      (documentation 'event-part-end 'function)
      "The end of the event's part, a rational."
      (documentation 'event-value 'function)
      "The value of the event.")

(defmethod print-object ((e event) stream)
  (print-unreadable-object (e stream)
    (format stream "EVENT ~S" (event-value e))
    (if (event-whole-start e)
        (format stream " whole [~A, ~A)" (event-whole-start e) (event-whole-end e))
        (format stream " continuous"))
    (format stream " part [~A, ~A)" (event-part-start e) (event-part-end e))))

(defun event-onset-p (e)
  "True when E has a whole and the whole starts where the part does."
  (and (event-whole-start e)
       (= (event-whole-start e) (event-part-start e))))
