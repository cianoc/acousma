;;;; Tests for src/transform.lisp.

(in-package #:nami-patterns/tests)

(defun tvals (p start end &rest args)
  (mapcar #'fifth (apply #'evs p start end args)))

(defun abcd () (seq :a :b :c :d))

(defun to-z (q) (pmap (constantly :z) q))

(define-test rev
  :parent nami-patterns/tests
  (is equal '((0 1/3 0 1/3 :c) (1/3 2/3 1/3 2/3 :b) (2/3 1 2/3 1 :a))
      (evs (rev (seq :a :b :c)) 0 1)))

(define-test every-n
  :parent nami-patterns/tests
  (let ((p (every-n 3 (lambda (q) (fast 2 q)) (seq :a :b))))
    (is equal '((0 1/4 0 1/4 :a) (1/4 1/2 1/4 1/2 :b) (1/2 3/4 1/2 3/4 :a)
                (3/4 1 3/4 1 :b)
                (1 3/2 1 3/2 :a) (3/2 2 3/2 2 :b)
                (2 5/2 2 5/2 :a) (5/2 3 5/2 3 :b))
        (evs p 0 3)))
  (let ((p (every-n 3 (lambda (q) (fast 2 q)) (seq :a :b) :offset 1)))
    (is equal '((0 1/2 0 1/2 :a) (1/2 1 1/2 1 :b)
                (1 5/4 1 5/4 :a) (5/4 3/2 5/4 3/2 :b) (3/2 7/4 3/2 7/4 :a)
                (7/4 2 7/4 2 :b)
                (2 5/2 2 5/2 :a) (5/2 3 5/2 3 :b))
        (evs p 0 3))))

(define-test when-cycle
  :parent nami-patterns/tests
  (is equal '(:a :b :b :a :a :b)
      (tvals (when-cycle #'oddp #'rev (seq :a :b)) 0 3)))

(define-test whenmod
  :parent nami-patterns/tests
  (is equal '(:a :b :a :b :b :a :b :a)
      (tvals (whenmod 4 2 #'rev (seq :a :b)) 0 4)))

(define-test iter
  :parent nami-patterns/tests
  (is equal '(:a :b :c :d) (tvals (iter 4 (abcd)) 0 1))
  (is equal '(:b :c :d :a) (tvals (iter 4 (abcd)) 1 2))
  (is equal '(:d :a :b :c) (tvals (iter-back 4 (abcd)) 1 2)))

(define-test palindrome
  :parent nami-patterns/tests
  (is equal '(:a :b :c :c :b :a) (tvals (palindrome (seq :a :b :c)) 0 2)))

(define-test off
  :parent nami-patterns/tests
  (is equal '((-3/4 1/4 0 1/4 12) (0 1 0 1 0) (1/4 5/4 1/4 1 12))
      (evs (off 1/4 (lambda (q) (p+ q 12 :structure :left)) 0) 0 1)))

(define-test superimpose
  :parent nami-patterns/tests
  (is equal '(:a :z) (tvals (superimpose #'to-z :a) 0 1)))

(define-test ply
  :parent nami-patterns/tests
  (is equal '((0 1/4 0 1/4 :a) (1/4 1/2 1/4 1/2 :a)
              (1/2 3/4 1/2 3/4 :b) (3/4 1 3/4 1 :b))
      (evs (ply 2 (seq :a :b)) 0 1)))

(define-test linger
  :parent nami-patterns/tests
  (is equal '((0 1/4 0 1/4 :a) (1/4 1/2 1/4 1/2 :a)
              (1/2 3/4 1/2 3/4 :a) (3/4 1 3/4 1 :a))
      (evs (linger 1/4 (abcd)) 0 1))
  (is equal '(:d :d :d :d) (tvals (linger -1/4 (abcd)) 0 1)))

(define-test chunk
  :parent nami-patterns/tests
  (let ((p (chunk 4 #'to-z (abcd))))
    (is equal '(:z :b :c :d) (tvals p 0 1))
    (is equal '(:a :z :c :d) (tvals p 1 2))))

(define-test within
  :parent nami-patterns/tests
  (is equal '(:a :b :z :z) (tvals (within 1/2 1 #'to-z (abcd)) 0 1))
  (is equal '(:z :z :c :d) (tvals (within 0 1/2 #'to-z (abcd)) 0 1)))

(define-test swing-by
  :parent nami-patterns/tests
  (is equal '((-1/24 1/12 0 1/12 :x) (0 1/8 0 1/8 :x) (5/24 1/3 5/24 1/4 :x))
      (evs (swing-by 1/3 4 (fast 8 :x)) 0 1/4)))

(define-test nudge
  :parent nami-patterns/tests
  (true (value= (fields :s :bd :nudge 1/16)
                (first (tvals (nudge 1/16 (fields :s :bd)) 0 1))))
  (fail (nudge 0.1 (fields :s :bd)) 'time-not-rational)
  (fail (query (nudge 1/16 :bd) 0 1) 'fields-error))

(define-test transforms-at-cycle-7/2
  :parent nami-patterns/tests
  (let ((es (evs (iter 4 (abcd)) 7/2 7 :cycle 7/2)))
    (is equal '(7/2 35/8 21/4 49/8) (mapcar #'first es))
    (is equal '(:b :c :d :a) (mapcar #'fifth es)))
  (is equal '(0 7/4 0 7/4 :b)
      (first (evs (rev (seq :a :b)) 0 7/2 :cycle 7/2))))

(define-test negative-time
  :parent nami-patterns/tests
  (is equal '(:b :a) (tvals (rev (seq :a :b)) -1 0)))

(define-test zero-width-span-passes-through
  :parent nami-patterns/tests
  (let ((ctx (make-context :cycle 1)))
    (dolist (p (list (rev saw) (iter 4 saw) (iter-back 4 saw) (linger 1/4 saw)
                     (linger -1/4 saw) (ply 2 saw) (every-n 2 #'rev saw)
                     (palindrome saw) (within 0 1/2 #'rev saw)
                     (chunk 2 #'rev saw) (superimpose #'rev saw)))
      (let ((n 0))
        (nami-patterns::%query p 1/3 1/3 ctx
                               (lambda (&rest args)
                                 (declare (ignore args))
                                 (incf n)))
        (true (plusp n))))))

(define-test unordered-transforms-sort
  :parent nami-patterns/tests
  (let ((got '()))
    (do-events ((e) (rev (seq :a :b :c)) 0 1 (make-context :cycle 1))
      (push (event-value e) got))
    (is equal '(:c :b :a) (nreverse got))))

(define-test transforms-split-consistency
  :parent nami-patterns/tests
  (dolist (cycle '(1 7/2))
    (dolist (p (list (rev (seq :a :b :c))
                     (iter 4 (abcd))
                     (ply 3 (seq :a :b))
                     (ply (seq 2 3) (seq :a :b))
                     (linger 1/4 (abcd))
                     (chunk 4 #'to-z (abcd))
                     (swing-by 1/3 4 (fast 8 :x))))
      (let ((a (* 2 cycle)) (b (* 3 cycle)))
        (true (split-consistent-p p a b (+ a (* 2/5 cycle)) :cycle cycle))
        (true (split-consistent-p p a b (+ a (* 1/2 cycle)) :cycle cycle))))))

(define-test ply-takes-a-pattern
  :parent nami-patterns/tests
  ;; ply 2 in the first half of the cycle, ply 3 in the second
  (is equal '((0 1/4 0 1/4 :a) (1/4 1/2 1/4 1/2 :a)
              (1/2 2/3 1/2 2/3 :b) (2/3 5/6 2/3 5/6 :b) (5/6 1 5/6 1 :b)
              (1 5/4 1 5/4 :a) (5/4 3/2 5/4 3/2 :a)
              (3/2 5/3 3/2 5/3 :b) (5/3 11/6 5/3 11/6 :b) (11/6 2 11/6 2 :b))
      (evs (ply (seq 2 3) (seq :a :b)) 0 2 :cycle 1))
  (fail (query (ply (seq 2 -1) :a) 0 1 (make-context :cycle 1)) 'pattern-error))

(defun swing-note-starts (cycle end)
  "Whole starts of the events of the swung pattern over [0, END)."
  (mapcar #'first (evs (swing-by 1/3 4 (fast 8 :x)) 0 end :cycle cycle)))

(define-test swing-by-scales-with-the-cycle
  :parent nami-patterns/tests
  ;; cycle 4: slices are 1 beat, the swung note moves from 1/2 to 1/2 + 1/3
  (true (member 5/6 (swing-note-starts 4 2)))
  (true (not (member 1/2 (remove-if-not (lambda (e) (= (third e) (first e)))
                                        (evs (swing-by 1/3 4 (fast 8 :x)) 0 2 :cycle 4)))))
  ;; cycle 7/2: slices are 7/8 beat, notes are 7/16 apart; the swung note
  ;; moves from 7/16 to 7/16 + 1/3 * 7/8
  (true (member 35/48 (swing-note-starts 7/2 7/4)))
  (true (member (+ 7/8 35/48) (swing-note-starts 7/2 7/2)))
  ;; a later cycle gives the same offsets within it
  (true (member (+ 4 5/6) (mapcar #'first
                                   (evs (swing-by 1/3 4 (fast 8 :x)) 4 6 :cycle 4)))))
