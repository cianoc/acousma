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

;;; Test signals and export (lisp/measure/signals.lisp, export.lisp).

(define-test white-noise-known-values
  ;; Expected values come from the reference C implementation, not from our
  ;; Lisp code. Regenerate with:
  ;;   cc -O1 -o "$TMPDIR/xoshiro-ref" tools/xoshiro-ref.c && "$TMPDIR/xoshiro-ref"
  (let ((x (am:white-noise 3 :seed 1))
        (want '(0.40584366631770097d0 0.040873239877713852d0 0.148211400039445d0)))
    (true (typep x '(simple-array double-float (*))))
    (loop for w in want for i from 0
          do (is = w (aref x i))))
  (let* ((n (expt 2 20))
         (x (am:white-noise n))
         (mean (/ (loop for v across x sum v) n)))
    (true (<= (abs mean) 0.005d0) "mean ~A" mean)
    (true (every (lambda (v) (and (>= v -1d0) (< v 1d0))) x))
    (true (equalp x (am:white-noise n)))
    (false (equalp x (am:white-noise n :seed 2)))))

(defun complex-product-ifft (a b)
  "Linear convolution of real vectors A and B through `am:fft-real`, with the
inverse transform done by forward transforms (y = Re(A' + jB')/N for a
Hermitian spectrum split as real and imaginary parts)."
  (let* ((len (+ (length a) (length b) -1))
         (size (loop with s = 2 while (< s len) do (setf s (* 2 s)) finally (return s)))
         (pa (make-array size :element-type 'double-float :initial-element 0d0))
         (pb (make-array size :element-type 'double-float :initial-element 0d0)))
    (replace pa a)
    (replace pb b)
    (multiple-value-bind (ar ai) (am:fft-real pa)
      (multiple-value-bind (br bi) (am:fft-real pb)
        (let ((yr (make-array size :element-type 'double-float))
              (yi (make-array size :element-type 'double-float)))
          ;; Full Hermitian spectrum of the product.
          (dotimes (k (1+ (floor size 2)))
            (setf (aref yr k) (- (* (aref ar k) (aref br k)) (* (aref ai k) (aref bi k)))
                  (aref yi k) (+ (* (aref ar k) (aref bi k)) (* (aref ai k) (aref br k)))))
          (loop for k from (1+ (floor size 2)) below size
                do (setf (aref yr k) (aref yr (- size k))
                         (aref yi k) (- (aref yi (- size k)))))
          ;; y[t] = (1/N) sum_m (yr cos(th) - yi sin(th)), th = 2 pi m t / N, for the
          ;; Hermitian Y; that is (Re DFT(yr)[t] + Im DFT(yi)[t]) / N, the spectra
          ;; of real inputs being extended past N/2 by conjugate symmetry.
          (multiple-value-bind (cr ci) (am:fft-real yr)
            (declare (ignore ci))
            (multiple-value-bind (dr di) (am:fft-real yi)
              (declare (ignore dr))
              (let ((out (make-array len :element-type 'double-float)))
                (dotimes (tt len out)
                  (let ((upper (> tt (floor size 2))))
                    (setf (aref out tt)
                          (/ (if upper
                                 (- (aref cr (- size tt)) (aref di (- size tt)))
                                 (+ (aref cr tt) (aref di tt)))
                             size))))))))))))

(define-test exp-sweep-deconvolves
  (let* ((n 8192) (sr 48000d0)
         (sweep (am:exp-sweep n 100d0 20000d0 sr :fade 400))
         (inverse (am:exp-sweep-inverse n 100d0 20000d0 sr))
         (y (complex-product-ifft sweep inverse))
         (peak-at (position (reduce #'max y :key #'abs) y :key #'abs)))
    (is = (1- n) peak-at)
    (let ((sidelobe (loop for i from 0 below (length y)
                          unless (<= (abs (- i peak-at)) 32)
                            maximize (abs (aref y i)))))
      (true (> (* 20 (log (/ (abs (aref y peak-at)) sidelobe) 10)) 40)
            "peak-to-sidelobe ~A dB" (* 20 (log (/ (abs (aref y peak-at)) sidelobe) 10))))))

(define-test bin-sine-on-bin
  (let* ((n 1024) (bin 37)
         (x (am:bin-sine n bin)))
    (multiple-value-bind (re im) (am:fft-real x)
      (let ((total 0d0) (outside 0d0))
        (dotimes (k (length re))
          (let ((p (+ (expt (aref re k) 2) (expt (aref im k) 2))))
            (incf total p)
            (unless (= k bin) (incf outside p))))
        (true (< (* 10 (log (/ (max outside 1d-300) total) 10)) -200)
              "outside energy ~A dB" (* 10 (log (/ (max outside 1d-300) total) 10)))))
    ;; fft-size larger than n: the sine is still exactly on that bin of a bigger FFT.
    (let ((y (am:bin-sine 256 5 :fft-size 1024 :amp 0.5d0 :phase 0.25d0)))
      (is = 256 (length y))
      (is = (* 0.5d0 (sin 0.25d0)) (aref y 0)))))

(define-test basic-signals
  (is equalp #(0d0 0d0 2d0 0d0) (am:impulse 4 :at 2 :amp 2d0))
  (is equalp #(0d0 0d0 1d0 1d0) (am:step-signal 4 :at 2))
  (is equalp #(3d0 3d0) (am:dc 2 3d0))
  (is equalp #(0d0 0d0 0d0) (am:silence 3))
  (is equalp (am:linear-sweep 100 100d0 1000d0 48000d0) (am:linear-sweep 100 100d0 1000d0 48000d0))
  (is = 0d0 (aref (am:linear-sweep 10 100d0 1000d0 48000d0) 0))
  (true (typep (am:pink-noise 100) '(simple-array double-float (*))))
  (is = 100 (length (am:burst 100 :at 10 :length 20)))
  (is = 100 (length (am:click 100 :at 10)))
  (is = 64 (length (am:multitone 64 '(3 5 7)))))

(define-test denormal-tail-reaches-subnormal
  (let* ((x (am:denormal-tail 4096)))
    (is = 1d0 (aref x 0))
    (true (some (lambda (v) (and (/= v 0d0) (< (abs v) least-positive-normalized-double-float))) x))))

(define-test special-values-and-param-events
  (let ((sv (am:special-values)))
    (is equal '(:nan :+inf :-inf :huge :tiny) (mapcar #'car sv))
    (true (every (lambda (e) (= 64 (length (cdr e)))) sv)))
  (is equal '((10 :cutoff 5d0)) (am:param-step :cutoff 5d0 10))
  (let ((ev (am:param-ramp :cutoff 0d0 1d0 100 200 :steps 4)))
    (is = 4 (length ev))
    (is = 100 (first (first ev)))
    (is = 1d0 (third (car (last ev))))
    (true (every (lambda (e) (eq :cutoff (second e))) ev))))

(defun read-file-bytes (path)
  (with-open-file (s path :element-type '(unsigned-byte 8))
    (let ((v (make-array (file-length s) :element-type '(unsigned-byte 8))))
      (read-sequence v s)
      v)))

(define-test npy-roundtrip
  (let ((path (merge-pathnames (format nil "acousma-npy-test-~D.npy" (get-universal-time))
                               (uiop:temporary-directory)))
        (x (make-array 4 :element-type 'double-float :initial-contents '(1d0 -2d0 0.5d0 3.25d0))))
    (unwind-protect
         (progn
           (am:write-npy path x)
           (let* ((b (read-file-bytes path))
                  (hlen (+ (aref b 8) (* 256 (aref b 9))))
                  (header (map 'string #'code-char (subseq b 10 (+ 10 hlen)))))
             (is equalp #(#x93 78 85 77 80 89 1 0) (subseq b 0 8))
             (is = 0 (mod (+ 10 hlen) 64))
             (true (search "'descr': '<f8'" header))
             (true (search "'shape': (4,)" header))
             (is char= #\Newline (char header (1- hlen)))
             (is = (+ 10 hlen 32) (length b))
             (dotimes (i 4)
               (let ((u 0))
                 (dotimes (j 8) (setf u (logior u (ash (aref b (+ 10 hlen (* 8 i) j)) (* 8 j)))))
                 (is = (aref x i)
                     (sb-kernel:make-double-float (let ((hi (ldb (byte 32 32) u)))
                                                    (if (logbitp 31 hi) (- hi (expt 2 32)) hi))
                                                  (ldb (byte 32 0) u)))))))
      (ignore-errors (delete-file path)))
    ;; Two channels: shape (2, 4).
    (unwind-protect
         (progn (am:write-npy path (list x x))
                (let* ((b (read-file-bytes path))
                       (header (map 'string #'code-char (subseq b 10 (+ 10 (aref b 8) (* 256 (aref b 9)))))))
                  (true (search "'shape': (2, 4)" header))))
      (ignore-errors (delete-file path)))))

(define-test wav-layout
  (let ((path (merge-pathnames (format nil "acousma-wav-test-~D.wav" (get-universal-time))
                               (uiop:temporary-directory)))
        (l (make-array 3 :element-type 'double-float :initial-contents '(0.5d0 0.25d0 -1d0)))
        (r (make-array 3 :element-type 'double-float :initial-contents '(1d0 2d0 3d0))))
    (flet ((u32 (b o) (loop for i below 4 sum (ash (aref b (+ o i)) (* 8 i))))
           (u16 (b o) (+ (aref b o) (* 256 (aref b (1+ o))))))
      (unwind-protect
           (dolist (fmt '(:f64 :f32))
             (am:write-wav path (list l r) 48000 :format fmt)
             (let* ((b (read-file-bytes path))
                    (bps (if (eq fmt :f64) 8 4))
                    (data (* 3 2 bps)))
               (is equalp #(82 73 70 70) (subseq b 0 4))
               (is = (+ 48 data) (u32 b 4))
               (is = 3 (u16 b 20))
               (is = 2 (u16 b 22))
               (is = 48000 (u32 b 24))
               (is = (* 48000 2 bps) (u32 b 28))
               (is = (* 2 bps) (u16 b 32))
               (is = (* 8 bps) (u16 b 34))
               (is = 3 (u32 b 44))
               (is = data (u32 b 52))
               (is = (+ 56 data) (length b))
               ;; interleaved: second frame, left sample is 0.25 in the first sample slot.
               (when (eq fmt :f32)
                 (is = (sb-kernel:make-single-float (let ((u (u32 b (+ 56 8)))) (if (logbitp 31 u) (- u (expt 2 32)) u)))
                     0.25f0))))
        (ignore-errors (delete-file path))))))
