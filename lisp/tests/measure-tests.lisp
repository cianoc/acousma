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

;;; Test wrappers of ugens (lisp/src/compiler/wrap.lisp), run in the harness.

(defun input-spec (ugen name)
  (rest (at::ugen-input ugen name)))

(define-test wrapper-shape
  (at::with-scratch-synthdef-cache (cache)
    (multiple-value-bind (name path) (ac:ugen-test-synthdef 'lpf :block-size 64)
      (is equal '("freq" "q") (mapcar #'first (ac:synthdef-params name)))
      (is = 1 (ac:synthdef-num-outputs name))
      (let ((lib (am:open-synthdef-library path :block-size 64)))
        (unwind-protect
             (let ((info (aref (am:library-defs lib) 0)))
               (is = 1 (am:synthdef-info-num-in info))
               (is = 1 (am:synthdef-info-num-out info))
               (is equal '("freq" "q") (mapcar #'first (am:synthdef-info-params info)))
               (loop for (pname default min max) in (am:synthdef-info-params info)
                     for spec = (input-spec 'lpf pname)
                     do (is equal (getf spec :range) (list min max) "~A range" pname)
                        (is = (getf spec :default) default "~A default" pname)))
          (am:close-synthdef-library lib))))
    ;; A ranged :signal input (saw's freq) is a parameter, not an audio input.
    (multiple-value-bind (name path) (ac:ugen-test-synthdef 'saw :block-size 64)
      (is equal '("freq") (mapcar #'first (ac:synthdef-params name)))
      (let ((lib (am:open-synthdef-library path :block-size 64)))
        (unwind-protect
             (let ((info (aref (am:library-defs lib) 0)))
               (is = 0 (am:synthdef-info-num-in info))
               (is = 1 (am:synthdef-info-num-out info)))
          (am:close-synthdef-library lib))))))

(defun test-input-signal (frames)
  "A fixed input: two detuned sines and a step, deterministic."
  (let ((x (make-array frames :element-type 'double-float)))
    (dotimes (i frames x)
      (setf (aref x i) (+ (* 0.5d0 (sin (* 2 pi 220 (/ i 48000d0))))
                          (* 0.3d0 (sin (* 2 pi 3170 (/ i 48000d0))))
                          (if (< i 1000) 0d0 0.25d0))))))

(define-test reference-matches-emitted
  (at::with-scratch-synthdef-cache (cache)
    (let* ((frames 4096)
           (x (test-input-signal frames))
           (meta (ac:ugen-metadata 'lpf))
           (freq (getf (input-spec 'lpf "freq") :default))
           (q (getf (input-spec 'lpf "q") :default))
           (lib (am:open-synthdef-library (nth-value 1 (ac:ugen-test-synthdef 'lpf :block-size 64))
                                          :block-size 64)))
      (unwind-protect
           (let ((got (first (am:run-synthdef lib :frames frames :inputs (list x))))
                 (ref (funcall (getf meta :reference) 48000d0)))
             (is = frames (length got))
             (let ((mismatches
                     (loop for i below frames
                           for want = (funcall ref (list (aref x i) freq q))
                           unless (= (ac::double-bits want) (ac::double-bits (aref got i)))
                             collect (list i (aref got i) want))))
               (true (null mismatches) "~D samples differ, first ~S" (length mismatches)
                     (first mismatches))
               (true (> (reduce #'max got :key #'abs) 0.1d0))))
        (am:close-synthdef-library lib)))))

;;; Each ugen's emitted code against its reference, bit for bit: the test
;;; wrapper at default parameters, with an event at sample 3000 setting every
;;; :coef input to another in-range value; unranged :signal inputs read
;;; TEST-INPUT-SIGNAL.

(defparameter *event-values* '(("FREQ" . 2500d0) ("Q" . 3d0))
  "The value each :coef input (by name) takes at the event.")

(defun check-ugen-matches-reference (ugen &key (frames 8192) (event-at 3000))
  (at::with-scratch-synthdef-cache (cache)
    (let* ((meta (ac:ugen-metadata ugen))
           (inputs (getf meta :inputs))
           (x (test-input-signal frames))
           (events
             (loop for (name . spec) in inputs
                   when (eq (getf spec :role) :coef)
                     collect (let ((v (cdr (assoc (symbol-name name) *event-values*
                                                  :test #'string=)))
                                   (range (getf spec :range)))
                               (true v "no event value for ~A" name)
                               (true (< (first range) v (second range)) "~A out of range" name)
                               (true (/= v (getf spec :default)) "~A unchanged" name)
                               (list event-at (intern (symbol-name name) :keyword) v))))
           (lib (am:open-synthdef-library (nth-value 1 (ac:ugen-test-synthdef ugen :block-size 64))
                                          :block-size 64)))
      (unwind-protect
           (let* ((num-in (am:synthdef-info-num-in (aref (am:library-defs lib) 0)))
                  (got (first (am:run-synthdef lib :frames frames
                                                   :inputs (loop repeat num-in collect x)
                                                   :events events)))
                  (ref (funcall (getf meta :reference) 48000d0)))
             (is = frames (length got))
             (flet ((input-values (i)
                      ;; Every input's value at sample I, in declaration order.
                      (loop for (name . spec) in inputs
                            for event = (find (intern (symbol-name name) :keyword) events
                                              :key #'second)
                            collect (cond ((and event (>= i event-at)) (third event))
                                          ((or (eq (getf spec :role) :coef) (getf spec :range))
                                           (ac::ugen-input-default (cons name spec)))
                                          (t (aref x i))))))
               (let ((mismatches
                       (loop for i below frames
                             for want = (funcall ref (input-values i))
                             unless (= (ac::double-bits want) (ac::double-bits (aref got i)))
                               collect (list i (aref got i) want))))
                 (true (null mismatches) "~A: ~D samples differ, first ~S" ugen
                       (length mismatches) (first mismatches))))
             (true (> (reduce #'max got :key #'abs) 0.05d0) "~A output is silent" ugen))
        (am:close-synthdef-library lib)))))

(define-test sin-osc-matches-reference (check-ugen-matches-reference 'sin-osc))
(define-test saw-matches-reference (check-ugen-matches-reference 'saw))
(define-test pulse-matches-reference (check-ugen-matches-reference 'pulse))
(define-test lpf-matches-reference (check-ugen-matches-reference 'lpf))
(define-test hpf-matches-reference (check-ugen-matches-reference 'hpf))
(define-test bpf-matches-reference (check-ugen-matches-reference 'bpf))
(define-test onepole-matches-reference (check-ugen-matches-reference 'onepole))

(define-test subtraction-and-division-match
  ;; Audio-rate (saw) and control-rate operands, n-ary -, and / by a parameter.
  (at::with-scratch-synthdef-cache (cache)
    (ac:defsynth at::arith-run ((freq 300d0) (d 3d0) (c 0.25d0))
      (out 0 (list (- (saw freq) c 0.125d0) (/ (saw freq) d) (- d c) (/ c d))))
    (let ((lib (am:open-synthdef-library (ac:build-synthdef 'at::arith-run :block-size 64)
                                         :block-size 64)))
      (unwind-protect
           (let* ((frames 1000)
                  (outs (am:run-synthdef lib :frames frames :events '((500 :d 7d0))))
                  (saw (funcall (getf (ac:ugen-metadata 'saw) :reference) 48000d0)))
             (is = 4 (length outs))
             (let ((mismatches '()))
               (dotimes (i frames)
                 (let* ((s (funcall saw (list 300d0)))
                        (d (if (< i 500) 3d0 7d0))
                        (want (list (- (- s 0.25d0) 0.125d0) (/ s d) (- d 0.25d0) (/ 0.25d0 d))))
                   (loop for w in want
                         for o in outs
                         for ch from 0
                         unless (= (ac::double-bits w) (ac::double-bits (aref o i)))
                           do (push (list ch i (aref o i) w) mismatches))))
               (true (null mismatches) "~D samples differ, first ~S"
                     (length mismatches) (first (last mismatches)))))
        (am:close-synthdef-library lib)))))
