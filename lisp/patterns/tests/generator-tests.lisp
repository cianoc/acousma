;;;; Tests for src/generators.lisp.

(in-package #:nami-patterns/tests)

(defun gen-values (p start end &rest ctx-args)
  (mapcar #'fifth (apply #'evs p start end ctx-args)))

(defun signals-pattern-error-p (thunk)
  (handler-case (progn (funcall thunk) nil)
    (pattern-error () t)))

(defun counting-unfold (structure)
  "An unfold of STRUCTURE that counts like counter. Returns the pattern and
a function giving the number of step calls so far."
  (let ((calls 0))
    (values (unfold structure 0
                    (lambda (state value r)
                      (declare (ignore value r))
                      (incf calls)
                      (values state (1+ state))))
            (lambda () calls))))

(define-test counter-counts
  :parent nami-patterns/tests
  (is equal '(0 1 2 3 4 5) (gen-values (counter (seq :x :x :x)) 0 2))
  (let ((c (counter (seq :x :x :x))))
    (is equal '(3 4 5) (gen-values c 1 2))
    (is equal '(0 1 2 3 4 5) (gen-values c 0 2)))
  (is equal '(10 13 16) (gen-values (counter (seq :x :x :x) :from 10 :by 3) 0 1))
  ;; a zero-width span emits nothing and does not error
  (let ((out '()))
    (nami-patterns::%query (counter (seq :x :x)) 1/2 1/2 (make-context :cycle 1)
                           (lambda (&rest e) (push e out)))
    (is eq nil out)))

(define-test counter-fragments
  :parent nami-patterns/tests
  ;; a fragment carries its whole's output; the event is counted once
  (let ((c (counter (slow 2 (seq :x :x :x)))))
    (is evs= '((2/3 4/3 2/3 1 1) (2/3 4/3 1 4/3 1))
        (append (evs c 2/3 1) (evs c 1 4/3)))
    (is equal '(0 1 2 3 4) (gen-values c 0 3))))

(define-test counter-before-start
  :parent nami-patterns/tests
  (let ((es (evs (counter (seq :x :x) :region-start 1) 0 2)))
    (is equal '(0 1) (mapcar #'fifth es))
    (true (every (lambda (e) (<= 1 (first e))) es)))
  ;; an event that starts before the region start yields nothing
  (is eq nil (gen-values (counter (slow 2 :x) :region-start 1) 0 2))
  (true (signals-pattern-error-p
         (lambda () (counter (seq :x) :region-start 0.5)))))

(define-test counter-passes
  :parent nami-patterns/tests
  (is equal '(4 5 6 7)
      (gen-values (counter (seq :x :x)) 0 2 :loop '(0 . 2) :pass 1))
  (is equal '(0 1 2 3)
      (gen-values (counter (seq :x :x) :repeat-each-pass t) 0 2
                  :loop '(0 . 2) :pass 1))
  ;; a later pass first, then an earlier one, on the same pattern
  (let ((c (counter (seq :x :x))))
    (is equal '(14 15) (gen-values c 1 2 :loop '(0 . 2) :pass 3))
    (is equal '(4 5 6 7) (gen-values c 0 2 :loop '(0 . 2) :pass 1))))

(define-test outside-loop
  :parent nami-patterns/tests
  (true (signals-pattern-error-p
         (lambda () (evs (counter (seq :x :x)) 2 3 :loop '(0 . 2)))))
  (true (signals-pattern-error-p
         (lambda () (evs (counter (seq :x :x)) -1 1 :loop '(0 . 2))))))

(define-test continuous-structure
  :parent nami-patterns/tests
  (true (signals-pattern-error-p (lambda () (evs (counter saw) 0 1)))))

(define-test walk-bounded
  :parent nami-patterns/tests
  (let* ((mk (lambda () (walk (fast 16 :x) :start 0 :max-step 2 :low -5 :high 5)))
         (es (evs (funcall mk) 0 4))
         (vs (mapcar #'fifth es)))
    (is = 64 (length vs))
    (is eql 0 (first vs))
    (true (every (lambda (v) (<= -5 v 5)) vs))
    (true (every (lambda (a b) (<= (abs (- b a)) 2)) vs (rest vs)))
    ;; not constant: the walk moves
    (true (remove 0 vs))
    (let ((w (funcall mk)))
      (let* ((late (evs w 2 4))
             (early (evs w 0 2)))
        (is evs= es (append early late))))))

(define-test markov-follows-table
  :parent nami-patterns/tests
  (let* ((table '((:a :b :c) (:b :a) (:c :a :a :b)))
         (vs (gen-values (markov (fast 8 :x) table :start :a) 0 4)))
    (is = 32 (length vs))
    (is eq :a (first vs))
    (true (every (lambda (a b) (member b (cdr (assoc a table)))) vs (rest vs)))
    ;; :start defaults to the first table key
    (is eq :a (first (gen-values (markov (fast 8 :x) table) 0 1))))
  (true (signals-pattern-error-p
         (lambda () (evs (markov (fast 8 :x) '((:a :b))) 0 1)))))

(define-test checkpoints-limit-replay
  :parent nami-patterns/tests
  (multiple-value-bind (p calls) (counting-unfold (seq :x :x :x))
    (evs p 0 1000)
    (let ((before (funcall calls)))
      (is equal '(1500 1501 1502) (gen-values p 500 501))
      (true (<= (- (funcall calls) before) 3)))))

(define-test far-future
  :parent nami-patterns/tests
  (is equal '(300000 300001 300002)
      (gen-values (counter (seq :x :x :x)) 100000 100001))
  (multiple-value-bind (p calls) (counting-unfold (seq :x :x :x))
    (is equal '(300000 300001 300002) (gen-values p 100000 100001))
    (let ((before (funcall calls)))
      (is equal '(300003 300004 300005) (gen-values p 100001 100002))
      (true (<= (- (funcall calls) before) 3)))))

(define-test checkpoints-free-cycle
  :parent nami-patterns/tests
  ;; with :free the grid is every 16 beats; values match a cycle-length query
  (let ((p (counter (with-cycle (seq :x :x) 1))))
    (is equal '(80 81) (gen-values p 40 41 :cycle :free))
    (is equal '(0 1 2 3) (gen-values p 0 2 :cycle :free))))

(define-test concurrent-queries
  :parent nami-patterns/tests
  (let* ((w (walk (fast 4 :x) :max-step 2))
         (threads (loop repeat 4
                        collect (sb-thread:make-thread (lambda () (evs w 0 200)))))
         (results (mapcar #'sb-thread:join-thread threads)))
    (is = 800 (length (first results)))
    (true (every (lambda (r) (evs= (first results) r)) (rest results)))))

(define-test generator-split-consistency
  :parent nami-patterns/tests
  (dolist (cycle '(1 7/2))
    (let ((c (counter (seq :x :x :x)))
          (w (walk (fast 16 :x) :start 0 :max-step 2 :low -5 :high 5)))
      (true (split-consistent-p c 0 8 5/3 :cycle cycle))
      (true (split-consistent-p c 1 9 13/3 :cycle cycle))
      (true (split-consistent-p w 0 4 3/2 :cycle cycle))
      (true (split-consistent-p w 1 8 7/3 :cycle cycle)))))
