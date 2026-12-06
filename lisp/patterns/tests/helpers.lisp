;;;; Test helpers. Not in the :components list until Task 3, because they
;;;; use `query`, `make-context`, the event accessors and `value=`, which
;;;; Tasks 2 and 3 define.

(in-package #:nami-patterns/tests)

(defun evs (pattern start end &key (cycle 1) (seed 0) (pass 0) loop)
  "The events of PATTERN over [START, END) as lists (ws we ps pe value), in
query order. WS and WE are nil for a continuous event."
  (mapcar (lambda (e)
            (list (event-whole-start e) (event-whole-end e)
                  (event-part-start e) (event-part-end e)
                  (event-value e)))
          (query pattern start end
                 (make-context :cycle cycle :seed seed :pass pass :loop loop))))

(defun evs= (a b)
  "True when the event lists A and B have the same length and each pair is
equal: times by eql, values by value=."
  (and (= (length a) (length b))
       (every (lambda (x y)
                (and (eql (first x) (first y))
                     (eql (second x) (second y))
                     (eql (third x) (third y))
                     (eql (fourth x) (fourth y))
                     (value= (fifth x) (fifth y))))
              a b)))

(defun defragment (events)
  "Join adjacent fragments of one event: same whole, value=, and the first
fragment's part end is the next one's part start. EVENTS are (ws we ps pe
value) lists in query order. Continuous events are never joined."
  (let ((out '()))
    (dolist (e events (nreverse out))
      (let ((prev (first out)))
        (if (and prev
                 (first e)
                 (eql (first prev) (first e))
                 (eql (second prev) (second e))
                 (eql (fourth prev) (third e))
                 (value= (fifth prev) (fifth e)))
            (setf (first out)
                  (list (first prev) (second prev) (third prev) (fourth e)
                        (fifth prev)))
            (push e out))))))

(defun split-consistent-p (pattern start end mid &rest ctx-args)
  "True when querying [START, END) gives the same events as querying
[START, MID) and [MID, END) and defragmenting the two results together.
CTX-ARGS are keyword arguments for make-context."
  (let ((ctx (apply #'make-context ctx-args)))
    (flet ((q (s e)
             (mapcar (lambda (ev)
                       (list (event-whole-start ev) (event-whole-end ev)
                             (event-part-start ev) (event-part-end ev)
                             (event-value ev)))
                     (query pattern s e ctx))))
      (evs= (defragment (q start end))
            (defragment (append (q start mid) (q mid end)))))))
