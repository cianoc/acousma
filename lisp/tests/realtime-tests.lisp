;;;; Real-time smoke tests: these open the audio device and play a tone, so
;;;; they are not part of acousma/tests and `make test` does not run them.
;;;; Run them with `make test-realtime` and listen.

(defpackage #:acousma/realtime-tests
  (:use #:cl #:parachute)
  (:local-nicknames (#:ac #:acousma) (#:bt2 #:bordeaux-threads-2)))

(in-package #:acousma/realtime-tests)

(defmacro with-scratch-synthdef-cache ((var) &body body)
  `(let* ((,var (merge-pathnames (format nil "build/test-realtime-synthdefs-~D/"
                                         (cffi:foreign-funcall "getpid" :int))
                                 (ac:repository-root)))
          (ac:*synthdef-cache-directory* ,var))
     (unwind-protect (progn ,@body)
       (uiop:delete-directory-tree ,var :validate t :if-does-not-exist :ignore))))

(defun define-test-tone ()
  ;; 0.707 and 0.25 are single floats here, so defsynth warns; keep the log quiet.
  (handler-bind ((ac:single-float-literal #'muffle-warning))
    (ac:defsynth test-tone ((freq 220) (cutoff 1000) (q 0.707) (amp 0.25))
      (out 0 (list (* amp (lpf (saw freq) cutoff q))
                   (* amp (lpf (saw freq) cutoff q)))))))

;;; Real-time scheduling needs the engine rendering before the clock is read.
(defun wait-until-rendering ()
  (sleep 0.3))

(define-test realtime-clock-advances
  (let ((ok nil))
    (unwind-protect
         (progn
           (ac:boot :driver :miniaudio)
           (wait-until-rendering)
           (let ((t0 (ac:now)))
             (sleep 1)
             (let ((dt (- (ac:now) t0)))
               (setf ok t)
               (true (<= 0.98 dt 1.02) "now advanced by ~,4F s over 1 s" dt))))
      (ac:quit))
    (true ok)))

(define-test realtime-play
  (define-test-tone)
  (with-scratch-synthdef-cache (cache)
    (let ((lock (bt2:make-lock :name "realtime test"))
          (received '())
          (old-hook ac:*notification-hook*))
      (unwind-protect
           (progn
             (ac:boot :driver :miniaudio)
             ;; The hook runs on the receiver thread: set the global value.
             (setf ac:*notification-hook*
                   (lambda (n) (bt2:with-lock-held (lock) (push n received))))
             (wait-until-rendering)
             ;; Build and load the synthdef (no node, so no sound) before
             ;; timing: the first PLAY would otherwise spend its 0.2 s lead
             ;; building, and arrive late.
             (let ((server ac::*server*))
               (bt2:with-lock-held ((ac::server-load-lock server))
                 (ac::ensure-synthdef-loaded server (ac::find-synthdef 'test-tone))))
             (let ((start (ac:now)))
               (format t "~&Playing test-tone for 1 s now...~%")
               (force-output)
               (let ((node (ac:play 'test-tone :at (+ start 0.2))))
                 (ac:free node :at (+ start 1.2)))
               ;; Wait for the free to pass, with margin for late reports.
               (loop while (< (ac:now) (+ start 1.7)) do (sleep 0.05))
               (let ((late (bt2:with-lock-held (lock)
                             (remove :late received :key #'first :test-not #'eq))))
                 (false late "late notifications: ~S" late))))
        (setf ac:*notification-hook* old-hook)
        (ac:quit)))))
