(in-package #:nami-patterns/tests)

(define-test fields-basics
  :parent nami-patterns/tests
  (let ((f (fields :a 1 :b 2)))
    (is eql 2 (field f :b))
    (is eq :none (field f :z :none)))
  (fail (fields :a 1 :a 2) 'fields-error)
  (let ((m (merge-fields (fields :a 1 :b 2) (fields :b 3 :c 4))))
    (true (value= m (fields :a 1 :b 3 :c 4)))
    (is equal '(:a :b :c) (fields-keys m))))

(define-test value=-is-exact
  :parent nami-patterns/tests
  (false (value= 1 1.0))
  (true (value= 1/2 1/2))
  (true (value= (fields :a 1 :b 2) (fields :b 2 :a 1))))

(define-test tuple-wrap
  :parent nami-patterns/tests
  (is eql 2 (tuple-ref (tuple 1 2 3) 4)))

(define-test event-onset
  :parent nami-patterns/tests
  (false (event-onset-p (make-event :whole-start 0 :whole-end 1
                                    :part-start 1/2 :part-end 1 :value :x)))
  (true (event-onset-p (make-event :whole-start 0 :whole-end 1
                                   :part-start 0 :part-end 1/2 :value :x))))
