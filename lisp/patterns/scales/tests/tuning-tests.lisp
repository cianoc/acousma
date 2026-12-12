(in-package #:nami-scales/tests)

(define-test tuning-steps-and-periods
  :parent nami-scales/tests
  (let ((just (find-tuning :just-5-limit)))
    (is = 5/4 (tuning-step-ratio just 4))
    (is = 5/2 (tuning-step-ratio just 16))
    (is = 15/16 (tuning-step-ratio just -1))
    (is = 1 (tuning-step-ratio just 0))
    (true (rationalp (tuning-step-ratio just -25))))
  (let ((et (find-tuning :12-edo)))
    (true (approx= 1.4983070768766815d0 (tuning-step-ratio et 7) 1d-12))
    (is = 700d0 (tuning-step-cents et 7))
    (is = -1200d0 (tuning-step-cents et -12))
    (is = 12 (tuning-edo et)))
  (is = 3 (tuning-step-ratio (find-tuning :bohlen-pierce) 13))
  (is = 9 (tuning-step-ratio (find-tuning :bohlen-pierce) 26))
  (is eq nil (tuning-edo (find-tuning :bohlen-pierce))))

(define-test fractional-steps-interpolate-in-cents
  :parent nami-scales/tests
  (let ((just (find-tuning :just-5-limit)))
    ;; halfway in cents between 5/4 and 4/3
    (true (approx= (/ (+ (ratio->cents 5/4) (ratio->cents 4/3)) 2)
                   (tuning-step-cents just 9/2)))
    ;; across the period: between 15/8 and 2
    (true (approx= (/ (+ (ratio->cents 15/8) 1200d0) 2)
                   (tuning-step-cents just 23/2)))
    ;; below the first step
    (true (approx= (/ (+ (ratio->cents 15/16) 0d0) 2)
                   (tuning-step-cents just -1/2)))))

(define-test make-tuning-validates
  :parent nami-scales/tests
  (fail (make-tuning :ratios '(5/4 9/8)) 'scale-error)
  (fail (make-tuning :ratios '(1 5/4)) 'scale-error)
  (fail (make-tuning :ratios '(5/2)) 'scale-error)
  (fail (make-tuning :ratios '(1.25)) 'scale-error)
  (fail (make-tuning :edo 0) 'scale-error)
  (fail (make-tuning :edo 12 :ratios '(3/2)) 'scale-error)
  (fail (make-tuning) 'scale-error)
  (fail (make-tuning :edo 12 :period 2.0) 'scale-error)
  (is = 1200d0 (tuning-step-cents (make-tuning :edo 12 :period-cents 1200) 12))
  (is = 31 (tuning-edo (make-tuning :cents (loop for i from 1 below 31
                                                  collect (/ (* i 1200d0) 31)))))
  (fail (find-tuning :no-such-tuning) 'scale-error)
  (fail (register-tuning (make-tuning :edo 5)) 'scale-error))
