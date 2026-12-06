(in-package #:nami-play/engine-tests)

(define-test engine-boots-null
  :parent nami-play/engine-tests
  (true (nami-play::null-engine-alive-p)))

;;; The test synth (nami-play::nami-test-sine, defined in engine-support.lisp)
;;; is a plain sine with a fixed amplitude and no envelope, so a note is
;;; silence, then a full-amplitude tone, then silence again after its free.

(defun note (&rest more)
  (apply #'nami-patterns:fields :instrument 'nami-play::nami-test-sine
         :freq 440 :amp 1/2 more))

(defun four-notes ()
  "Four notes on beats 0, 1, 2 and 3 of the first cycle, each half a beat."
  (let ((n (note :legato 1/2)))
    (nami-patterns:seq n n n n)))

(defmacro with-temp-wav ((path) &body body)
  "Binds PATH to a fresh WAV path in the temporary directory, deleted afterwards."
  `(let ((,path (merge-pathnames (format nil "nami-play-test-~36R.wav" (random (expt 36 8)
                                                                               (make-random-state t)))
                                 (uiop:temporary-directory))))
     (unwind-protect (progn ,@body)
       (uiop:delete-file-if-exists ,path))))

(defparameter *threshold* 0.05d0 "The absolute sample value that counts as sound.")
(defparameter *quiet-gap* 256 "Frames below the threshold that make a silence.")

(defun onset-frames (samples)
  "The frames at which SAMPLES (a vector of doubles) leave silence: the first
frame above *THRESHOLD* after at least *QUIET-GAP* frames at or below it (or
after the start). A sine is below the threshold twice a cycle, which is far
shorter than the gap."
  (let ((quiet *quiet-gap*) (out '()))
    (dotimes (i (length samples) (nreverse out))
      (if (> (abs (aref samples i)) *threshold*)
          (progn (when (>= quiet *quiet-gap*) (push i out))
                 (setf quiet 0))
          (incf quiet)))))

(defun frame-of (seconds rate)
  (round (* seconds rate)))

(defun silent-p (samples from to)
  "True when every frame of SAMPLES in [FROM, TO) is (nearly) zero."
  (loop for i from (max 0 from) below (min to (length samples))
        always (< (abs (aref samples i)) 1d-6)))

(defun check-four-notes (wav rate)
  "The onsets of WAV are within 64 frames of 0, 1/2, 1 and 3/2 s, and the
signal is silent from a margin after each note's end (an onset plus 1/4 s)
to the next onset."
  (let* ((samples (first (wav-data wav)))
         (starts '(0 1/2 1 3/2))
         (found (onset-frames samples)))
    (is = rate (wav-sample-rate wav))
    (is = (length starts) (length found))
    (loop for start in starts
          for frame in found
          for next in (append (rest starts) '(nil))
          do (true (<= (abs (- frame (frame-of start rate))) 64))
             (true (silent-p samples
                             (+ (frame-of (+ start 1/4) rate) 64)
                             (if next
                                 (- (frame-of next rate) 64)
                                 (length samples)))))))

(define-test render-onsets
  :parent nami-play/engine-tests
  (nami-play::build-test-sine)
  (dolist (rate '(48000 44100))
    (with-temp-wav (path)
      (is equal path (nami-play::render-pattern (four-notes) path :beats 4 :bpm 120
                                                                  :tail 1/2 :sample-rate rate))
      (let ((wav (read-wav path)))
        ;; 4 beats at 120 bpm are 2 s, plus the half second tail.
        (is = (frame-of 5/2 rate) (wav-frames wav))
        (check-four-notes wav rate)))))

(defun bad-then-good ()
  "A good note, an event without an instrument, then two good notes."
  (let ((n (note :legato 1/2)))
    (nami-patterns:seq n (nami-patterns:fields :freq 220) n n)))

(define-test render-bad-event
  :parent nami-play/engine-tests
  (nami-play::build-test-sine)
  ;; SKIP-EVENT drops the bad note; the other three are in the file.
  (with-temp-wav (path)
    (let ((errors 0))
      (handler-bind ((nami-play:bad-event (lambda (c)
                                            (declare (ignore c))
                                            (incf errors)
                                            (nami-play:skip-event))))
        (nami-play::render-pattern (bad-then-good) path :beats 4 :tail 1/2))
      (is = 1 errors)
      (is = 3 (length (onset-frames (first (wav-data (read-wav path))))))))
  ;; ABORT abandons the window at the bad note: the file is a whole, valid WAV
  ;; with the notes sent before it (one).
  (with-temp-wav (path)
    (handler-bind ((nami-play:bad-event (lambda (c)
                                          (declare (ignore c))
                                          (abort))))
      (nami-play::render-pattern (bad-then-good) path :beats 4 :tail 1/2))
    (is = 1 (length (onset-frames (first (wav-data (read-wav path)))))))
  ;; Leaving the render by a non-local exit writes nothing.
  (with-temp-wav (path)
    (is eq :left (handler-case (nami-play::render-pattern (bad-then-good) path
                                                          :beats 4 :tail 1/2)
                   (nami-play:bad-event () :left)))
    (false (probe-file path))))

(define-test render-pattern-float-times
  :parent nami-play/engine-tests
  (with-temp-wav (path)
    (flet ((outcome (&rest args)
             (handler-case (progn (apply #'nami-play::render-pattern (four-notes) path args)
                                  :rendered)
               (nami-patterns:time-not-rational () :time-not-rational))))
      (is eq :time-not-rational (outcome :beats 4 :bpm 120.0))
      (is eq :time-not-rational (outcome :beats 4.0))
      (is eq :time-not-rational (outcome :beats 4 :tail 0.5)))
    (false (probe-file path))))

(define-test live-on-null-driver
  :parent nami-play/engine-tests
  (nami-play::build-test-sine)
  (with-temp-wav (path)
    (multiple-value-bind (sent notifications)
        (nami-play::call-capturing-notifications
         (lambda ()
           (nami-play::call-with-null-engine
            (lambda (server)
              (let* ((backend (make-instance 'nami-play::stepped-backend :server server))
                     (scheduler (nami-play::make-scheduler backend :log (nami-play:make-rate-limited-log
                                                                         :stream (make-broadcast-stream))))
                     (nami-play::*scheduler* scheduler)
                     (sent 0))
                ;; The engine's own clock, read through ENGINE-BACKEND's method.
                (true (realp (nami-play::backend-now backend)))
                ;; The note path does not compile again: the build the backend
                ;; made is the one PLAY uses (the same hash), whatever the
                ;; global server.
                (is equal (nami-play::synthdef-hash-for 'nami-play::nami-test-sine 64)
                    (nth-value 1 (nami-play::call-without-global-server
                                  (lambda ()
                                    (nami-play::backend-build backend
                                                              'nami-play::nami-test-sine)))))
                (is eq :scheduled (nami-play:play-pattern 'lead (four-notes)))
                ;; A :null engine's clock stands still, so move the backend's by
                ;; hand: beat 0 is at 1/5 s, the notes are sent as the horizon
                ;; (the clock plus 1/5 s) passes their onsets.
                (loop for tenth from 0 to 20
                      do (setf (nami-play::backend-offset backend) (/ tenth 10))
                         (incf sent (nami-play::scheduler-step scheduler)))
                (nami-play:stop-all-patterns)
                ;; Let the engine process what it has been sent.
                (nami-play::render-server server path 5/2)
                (sleep 0.2)
                sent)))))
      (is = 4 sent)
      (false (find :error notifications :key #'first))
      ;; The engine has the notes: four, at 1/5 s plus a beat each.
      (let* ((rate 48000)
             (samples (first (wav-data (read-wav path))))
             (found (onset-frames samples)))
        (is = 4 (length found))
        (loop for k below 4 for frame in found
              do (true (<= (abs (- frame (frame-of (+ 1/5 (/ k 2)) rate))) 64)))))))

(define-test backend-builds-for-the-servers-block-size
  :parent nami-play/engine-tests
  ;; A server with another block size than the default: ENGINE-BACKEND's build
  ;; must be for that size, so PLAY does not build again.
  (nami-play::build-test-sine)
  (nami-play::call-with-null-engine
   (lambda (server)
     (let ((backend (nami-play::make-engine-backend server)))
       (is equal (nami-play::synthdef-hash-for 'nami-play::nami-test-sine 128)
           (nth-value 1 (nami-play::call-without-global-server
                         (lambda ()
                           (nami-play::backend-build backend 'nami-play::nami-test-sine)))))
       (isnt equal (nami-play::synthdef-hash-for 'nami-play::nami-test-sine 64)
             (nth-value 1 (nami-play::backend-build backend 'nami-play::nami-test-sine)))))
   :block-size 128))
