;;;; Loopback latency test: plays clicks on a loopback device (BlackHole 2ch,
;;;; `brew install blackhole-2ch`), captures them with build/loopback-probe
;;;; (engine/tests/loopback/loopback.odin) and compares each click's arrival
;;;; host time with the prediction from the engine's timing record. It checks
;;;; that NOW and the scheduling conversion agree with the hardware, and that
;;;; the output latency L is right. It opens audio devices, so it is not part
;;;; of `make test`; run it with `make test-loopback` (macOS only for now).

(defpackage #:nami-engine/loopback-tests
  (:use #:cl #:parachute)
  (:local-nicknames (#:bt2 #:bordeaux-threads-2)
                    (#:at #:nami-engine/tests)))

(in-package #:nami-engine/loopback-tests)

(defparameter *loopback-device* "BlackHole 2ch"
  "The --device name for both the engine (playback) and the probe (capture).")

(defparameter *clicks* 10)
(defparameter *click-spacing* 3/10 "Seconds between clicks.")
(defparameter *lead* 1/2 "Seconds from NOW to the first click.")
(defparameter *match-window-ms* 50
  "An onset further than this from a click's predicted arrival is not that click's.")
(defparameter *max-mean-error-ms* 1)
(defparameter *max-std-ms* 1/2)

(defmacro with-scratch-synthdef-cache ((var) &body body)
  `(let* ((,var (merge-pathnames (format nil "build/test-loopback-synthdefs-~D/"
                                         (cffi:foreign-funcall "getpid" :int))
                                 (nami:repository-root)))
          (nami:*synthdef-cache-directory* ,var))
     (unwind-protect (progn ,@body)
       (uiop:delete-directory-tree ,var :validate t :if-does-not-exist :ignore))))

(defun define-click ()
  ;; One sample of 1.0 when started at sample n and freed at n + 1.
  (nami:defsynth click () (out 0 1)))

;;; The arithmetic (pure)

(defun predicted-arrival-ns (timing n sample-rate)
  "The host time (ns) at which a click scheduled at speaker time T = N / SR
reaches the speakers, from the timing record TIMING (a plist with
:SAMPLE-TIME S, :HOST-NS H, :OUTPUT-LATENCY L): the engine renders it at
sample T × SR − L = N − L, and render sample S reaches the speakers at H, so
H + ((N − L) − S) × 1e9 / SR."
  (let ((s (getf timing :sample-time))
        (h (getf timing :host-ns))
        (l (getf timing :output-latency)))
    (+ h (/ (* (- (- n l) s) 1000000000) sample-rate))))

(defun match-onsets (predictions onsets window-ns)
  "For each prediction (host ns), the onset (host ns) nearest to it within
WINDOW-NS, or NIL. Each onset matches at most one prediction."
  (let ((free (copy-list onsets)))
    (loop for p in predictions
          collect (let ((best nil))
                    (dolist (o free)
                      (when (and (<= (abs (- o p)) window-ns)
                                 (or (null best) (< (abs (- o p)) (abs (- best p)))))
                        (setf best o)))
                    (when best (setf free (remove best free :count 1)))
                    best))))

(defun mean (xs) (/ (reduce #'+ xs) (length xs)))

(defun standard-deviation (xs)
  "The sample standard deviation (n − 1); 0 for fewer than two values."
  (let ((n (length xs)))
    (if (< n 2)
        0
        (let ((m (mean xs)))
          (sqrt (/ (reduce #'+ (mapcar (lambda (x) (expt (- x m) 2)) xs)) (1- n)))))))

(define-test loopback-arithmetic
  ;; S = 48000 reaches the speakers at H = 10 s; L = 1000. A click at
  ;; N = 52000 renders at 51000, 3000 samples after S: 62.5 ms after H.
  (let ((timing (list :sample-time 48000 :host-ns 10000000000 :output-latency 1000)))
    (is = (+ 10000000000 62500000) (predicted-arrival-ns timing 52000 48000))
    ;; One sample later, 1e9/48000 ns later (exact rational).
    (is = (+ 10000000000 62500000 (/ 1000000000 48000))
        (predicted-arrival-ns timing 52001 48000)))
  (is equal '(105 nil 300) (match-onsets '(100 200 300) '(105 290 300 1000) 20))
  ;; Each onset is used once: the second prediction does not reuse 105.
  (is equal '(105 nil) (match-onsets '(100 110) '(105) 20))
  (is = 2 (mean '(1 2 3)))
  (is = 1 (standard-deviation '(1 2 3)))
  (is = 0 (standard-deviation '(5))))

;;; The click, offline: one sample of exactly 1.0 at the scheduled sample.

(define-test loopback-click-offline
  (define-click)
  (with-scratch-synthdef-cache (cache)
    (let ((wav (at::scratch-wav "loopback-click")))
      (unwind-protect
           (progn
             (nami:render-offline (lambda ()
                                  (let ((node (nami:play 'click :at (/ 1000 48000))))
                                    (nami:free node :at (/ 1001 48000))))
                                wav :duration (nami:samples 2048))
             (let* ((ch0 (first (at::read-wav wav)))
                    (nonzero (loop for i below (length ch0)
                                   unless (zerop (aref ch0 i)) collect i)))
               (is equal '(1000) nonzero)
               (is = 1d0 (aref ch0 1000))))
        (ignore-errors (delete-file wav))))))

;;; The probe

(defstruct probe process thread (lock (bt2:make-lock :name "loopback probe")) ready onsets)

(defun probe-path ()
  (merge-pathnames "build/loopback-probe" (nami:repository-root)))

(defun start-probe (device)
  "Starts build/loopback-probe on DEVICE and waits (up to 5 s) for READY.
Its stderr goes to ours."
  (let* ((path (uiop:native-namestring (probe-path))))
    (unless (probe-file path)
      (error "~A not found (run `make loopback-probe`)." path))
    (let* ((process (uiop:launch-program (list path "--device" device)
                                         :input :stream :output :stream :error-output :interactive))
           (probe (make-probe :process process)))
      (setf (probe-thread probe)
            (bt2:make-thread
             (lambda ()
               (loop with out = (uiop:process-info-output process)
                     for line = (read-line out nil nil)
                     while line
                     do (cond ((string= line "READY")
                               (bt2:with-lock-held ((probe-lock probe)) (setf (probe-ready probe) t)))
                              ((and (> (length line) 6) (string= "ONSET " line :end2 6))
                               (let ((ns (parse-integer line :start 6)))
                                 (bt2:with-lock-held ((probe-lock probe))
                                   (push ns (probe-onsets probe))))))))
             :name "loopback probe reader"))
      (loop with deadline = (+ (get-internal-real-time) (* 5 internal-time-units-per-second))
            until (bt2:with-lock-held ((probe-lock probe)) (probe-ready probe))
            do (unless (uiop:process-alive-p process)
                 (stop-probe probe)
                 (error "loopback-probe exited before READY (see its message above)."))
               (when (> (get-internal-real-time) deadline)
                 (stop-probe probe)
                 (error "loopback-probe: no READY within 5 s."))
               (sleep 0.01))
      probe)))

(defun probe-onset-list (probe)
  (bt2:with-lock-held ((probe-lock probe)) (reverse (probe-onsets probe))))

(defun stop-probe (probe)
  "Closes the probe's stdin (it exits on EOF), kills it if it lingers, joins the reader."
  (let ((process (probe-process probe)))
    (ignore-errors (close (uiop:process-info-input process)))
    (loop repeat 200 while (uiop:process-alive-p process) do (sleep 0.01))
    (when (uiop:process-alive-p process)
      (ignore-errors (uiop:terminate-process process :urgent t)))
    (ignore-errors (uiop:wait-process process))
    (when (probe-thread probe) (ignore-errors (bt2:join-thread (probe-thread probe))))
    (ignore-errors (uiop:close-streams process))))

;;; The hardware test

(defun read-timing (server)
  "The engine's timing record, read as NOW reads it."
  (bt2:with-lock-held ((nami::server-timing-lock server))
    (nami::%ac-timing (nami::server-handle server))))

(define-test loopback-latency
  (define-click)
  (with-scratch-synthdef-cache (cache)
    (let ((probe nil)
          (lock (bt2:make-lock :name "loopback test"))
          (late '())
          (old-hook nami:*notification-hook*))
      (unwind-protect
           (progn
             (nami:boot :driver :miniaudio :device *loopback-device*)
             (setf nami:*notification-hook*
                   (lambda (n)
                     (when (eq (first n) :late)
                       (bt2:with-lock-held (lock) (push n late)))))
             (setf probe (start-probe *loopback-device*))
             (sleep 0.3)                ; the engine rendering, the probe capturing
             ;; Build and load the synthdef first, so no PLAY waits for a build.
             (let ((server nami::*server*))
               (bt2:with-lock-held ((nami::server-load-lock server))
                 (nami::ensure-synthdef-loaded server (nami::find-synthdef 'click))))
             (let* ((server nami::*server*)
                    ;; Rational, so T = n / sr is exactly sample n (the wire
                    ;; time is floor(T × sr)).
                    (sr (rational (nami::server-sample-rate server)))
                    (block-size (nami::server-block-size server))
                    (n0 (ceiling (* (+ (nami:now) *lead*) sr)))
                    (step (round (* *click-spacing* sr)))
                    (ns (loop for i below *clicks* collect (+ n0 (* i step))))
                    (predictions '()))
               ;; Schedule every click (sample-exact: T = n / sr, a rational).
               (dolist (n ns)
                 (let ((node (nami:play 'click :at (/ n sr))))
                   (nami:free node :at (/ (1+ n) sr))))
               ;; Predict each click from a timing record read shortly before it.
               (dolist (n ns)
                 (loop while (< (nami:now) (- (/ n sr) 0.15)) do (sleep 0.01))
                 (push (predicted-arrival-ns (read-timing server) n sr) predictions))
               (setf predictions (nreverse predictions))
               (sleep (+ *click-spacing* 0.2)) ; the last click arrives and is reported
               (let* ((timing (read-timing server))
                      (l (getf timing :output-latency))
                      (onsets (probe-onset-list probe))
                      (matched (match-onsets predictions onsets (* *match-window-ms* 1000000)))
                      (errors (loop for p in predictions for o in matched
                                    when o collect (/ (- o p) 1d6))) ; ms
                      (ms->samples (lambda (ms) (* ms sr 1d-3))))
                 (format t "~&Loopback latency on ~S: sr ~D, block ~D, L ~D samples (~,3F ms; D = L - 2*block + 1 = ~D)~%"
                         *loopback-device* sr block-size l (* 1000 (/ l sr))
                         (- l (* 2 block-size) -1))
                 (format t "~&(The engine's startup line above gives D queried from CoreAudio and the period x periods estimate.)~%")
                 (loop for i from 1 for p in predictions for o in matched
                       do (if o
                              (let ((ms (/ (- o p) 1d6)))
                                (format t "~&  click ~2D: error ~8,3F ms ~9,2F samples~%"
                                        i ms (funcall ms->samples ms)))
                              (format t "~&  click ~2D: no onset within ~D ms of the prediction~%"
                                      i *match-window-ms*)))
                 (format t "~&  ~D onsets captured, ~D matched~%" (length onsets) (count-if #'identity matched))
                 (when errors
                   (let ((m (mean errors)) (sd (standard-deviation errors)))
                     (format t "~&  mean error ~,3F ms (~,2F samples), standard deviation ~,3F ms (~,2F samples)~%"
                             m (funcall ms->samples m) sd (funcall ms->samples sd))
                     (format t "~&  ~:[FAIL~;PASS~]: |mean| <= ~A ms and standard deviation <= ~A ms~%"
                             (and (= (length errors) *clicks*)
                                  (<= (abs m) *max-mean-error-ms*)
                                  (<= sd *max-std-ms*))
                             *max-mean-error-ms* (float *max-std-ms*))
                     (true (<= (abs m) *max-mean-error-ms*) "mean error ~,3F ms" m)
                     (true (<= sd *max-std-ms*) "standard deviation ~,3F ms" sd)))
                 (force-output)
                 (is = *clicks* (length errors) "clicks captured")
                 (false (bt2:with-lock-held (lock) late) "late notifications"))))
        (setf nami:*notification-hook* old-hook)
        (when probe (stop-probe probe))
        (nami:quit)))))
