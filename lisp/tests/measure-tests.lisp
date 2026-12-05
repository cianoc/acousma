(defpackage #:acousma/measure-tests
  (:use #:cl #:parachute)
  (:local-nicknames (#:ac #:acousma) (#:am #:acousma/measure) (#:at #:acousma/tests)))

(in-package #:acousma/measure-tests)

;;; The harness library (harness/harness.odin) through its Lisp bindings
;;; (lisp/measure/harness.lisp). The test-tone definition, the scratch build
;;; cache and the reference renderer come from acousma/tests.

(defmacro with-test-tone-library ((lib block-size) &body body)
  `(at::with-scratch-synthdef-cache (cache)
     (at::define-test-tone)
     (let ((,lib (am:open-synthdef-library (ac:build-synthdef 'at::test-tone :block-size ,block-size)
                                           :block-size ,block-size)))
       (unwind-protect (progn ,@body)
         (am:close-synthdef-library ,lib)))))

(define-test harness-matches-engine
  ;; The plan 1 score: start at sample 100, cutoff to 2000 at sample 1000,
  ;; free at 4000 (the run stops there).
  (with-test-tone-library (lib 64)
    (multiple-value-bind (ref-left ref-right) (at::reference-test-tone 4800)
      (let ((outs (am:run-synthdef lib :frames 4000
                                       :start-offset 100
                                       :args (list :freq at::*score-freq* :cutoff at::*score-cutoff*
                                                   :q at::*score-q* :amp at::*score-amp*)
                                       :events (list (list 1000 :cutoff at::*score-cutoff-2*)))))
        (is = 2 (length outs))
        (destructuring-bind (left right) outs
          (is = 4000 (length left))
          (true (typep left '(simple-array double-float (*))))
          (true (every #'zerop (subseq left 0 100)))
          (flet ((max-error (got want)
                   (loop for i from 100 below 4000
                         maximize (abs (- (aref got i) (aref want i))))))
            (true (<= (max-error left ref-left) 1d-12) "left differs by ~A" (max-error left ref-left))
            (true (<= (max-error right ref-right) 1d-12) "right differs by ~A" (max-error right ref-right))))))))

(define-test harness-block-size-mismatch
  (with-test-tone-library (lib 64)
    (is = 64 (am:library-block-size lib))
    (let ((err (handler-case (progn (am:run-synthdef lib :frames 256 :block-size 128) nil)
                 (am:harness-error (e) e))))
      (true err "no harness-error")
      (when err
        (let ((msg (princ-to-string err)))
          (true (search "64" msg) "~S does not name 64" msg)
          (true (search "128" msg) "~S does not name 128" msg))))))

(define-test harness-unknown-param
  (with-test-tone-library (lib 64)
    (fail (am:run-synthdef lib :frames 64 :args '(:nope 1d0)) am:harness-error)
    (fail (am:run-synthdef lib :frames 64 :events '((10 :nope 1d0))) am:harness-error)))

(define-test fft-from-lisp
  (let* ((n 1024)
         (x (make-array n :element-type 'double-float)))
    (dotimes (i n)
      (setf (aref x i) (sin (/ (* 2 pi 10 i) n))))
    (multiple-value-bind (re im) (am:fft-real x)
      (is = (1+ (/ n 2)) (length re))
      (is = (1+ (/ n 2)) (length im))
      (let ((mag (sqrt (+ (expt (aref re 10) 2) (expt (aref im 10) 2)))))
        (true (< (abs (- mag 512d0)) 1d-9) "magnitude at bin 10 is ~A" mag)))))

(define-test window-from-lisp
  (let ((w (am:window :hann 16)))
    (is = 16 (length w))
    (is = 0d0 (aref w 0))
    (is = 1d0 (aref w 8)))
  (is = 1d0 (aref (am:window :rect 8) 3))
  (fail (am:window :nope 8)))
