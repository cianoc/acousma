;;;; Tests for src/join.lisp.

(in-package #:nami-patterns/tests)

(define-test patterned-fast
  :parent nami-patterns/tests
  (is equal '((0 1/2 0 1/2 :a) (1/2 3/4 1/2 3/4 :a) (3/4 1 3/4 1 :b))
      (evs (fast (seq 1 2) (seq :a :b)) 0 1)))

(define-test patterned-slow-and-shift
  :parent nami-patterns/tests
  (is equal '((0 1 0 1 :a) (1 2 1 2 :b))
      (evs (slow (pure 2) (seq :a :b)) 0 2))
  (is equal '((-1/2 1/2 0 1/2 :a) (1/2 3/2 1/2 1 :a))
      (evs (shift (seq 1/2 1/2) :a) 0 1))
  (fail (evs (fast (seq 0.5) :a) 0 1) 'time-not-rational))

(define-test squeeze
  :parent nami-patterns/tests
  (is equal '((0 1/4 0 1/4 :a) (1/4 1/2 1/4 1/2 :b) (1/2 1 1/2 1 :c))
      (evs (bind (seq 1 2) (lambda (n) (if (= n 1) (seq :a :b) :c)) :mode :squeeze)
           0 1)))

(define-test outer-keeps-outer-wholes
  :parent nami-patterns/tests
  (is equal '((0 1/2 0 1/2 :a) (1/2 1 1/2 1 :b))
      (evs (bind (seq 1 2) (lambda (n) (declare (ignore n)) (seq :a :b)) :mode :outer)
           0 1)))

(define-test inner-keeps-inner-wholes
  :parent nami-patterns/tests
  (is equal '((0 2 0 1 :a))
      (evs (bind (pure 1) (lambda (n) (declare (ignore n)) (slow 2 :a)) :mode :inner)
           0 1)))

(define-test mix-intersects-wholes
  :parent nami-patterns/tests
  (is equal '((0 1/2 0 1/2 :a) (1/2 1 1/2 1 :a))
      (evs (bind (seq 1 2) (lambda (n) (declare (ignore n)) (slow 2 :a)) :mode :mix)
           0 1)))

(define-test join-flattens
  :parent nami-patterns/tests
  ;; the inner patterns' wholes are whole cycles, cut by the outer parts
  (is equal '((0 1 0 1/2 :a) (0 1 1/2 1 :b))
      (evs (join (pmap #'pure (seq :a :b))) 0 1))
  (is equal '((0 1/2 0 1/2 :a) (1/2 1 1/2 1 :b))
      (evs (join (pmap #'pure (seq :a :b)) :mode :squeeze) 0 1)))

(define-test bind-rejects-functions-as-values
  :parent nami-patterns/tests
  (dolist (mode '(:inner :outer :squeeze :mix))
    (fail (evs (bind (pure 1) (lambda (n) (declare (ignore n)) #'identity) :mode mode) 0 1)
          'fields-error)))

(define-test join-split-consistency
  :parent nami-patterns/tests
  (dolist (cycle '(1 7/2))
    (dolist (p (list (fast (seq 1 2) (seq :a :b))
                     (bind (seq 1 2) (lambda (n) (if (= n 1) (seq :a :b) :c)) :mode :squeeze)
                     (bind (seq 1 2) (lambda (n) (declare (ignore n)) (slow 2 :a)) :mode :mix)
                     (bind (seq 1 2) (lambda (n) (declare (ignore n)) (seq :a :b)) :mode :outer)))
      (true (split-consistent-p p 0 1 2/5 :cycle cycle))
      (true (split-consistent-p p 0 3 4/3 :cycle cycle))
      (true (split-consistent-p p -2 4 5/7 :cycle cycle)))))
