(in-package #:nami-play/tests)

;;; Pitch values in fields resolve to Hz against the player's pitch environment.

(defun approx= (a b &optional (tolerance 1d-9)) (<= (abs (- a b)) tolerance))

(defun cmajor-env ()
  (nami-scales:make-pitch-env :mode (nami-scales:mode :major :c4)))

(define-test note-pitches-resolve
  :parent nami-play/tests
  (is equal '((sine (:freq 440.0d0) 21/2 43/4))
      (event-notes (test-event (nami-patterns:fields :instrument 'sine :freq :a4))
                   (test-transport)))
  (let ((note (first (event-notes (test-event (nami-patterns:fields :instrument 'sine
                                                                    :freq (nami-scales:degree 2)))
                                  (test-transport) (cmajor-env)))))
    (true (approx= 329.6275569128699d0 (getf (note-args note) :freq))))
  ;; a chord of degrees expands into notes
  (is = 3 (length (event-notes (test-event (nami-patterns:fields
                                            :instrument 'sine
                                            :freq (list (nami-scales:degree 0)
                                                        (nami-scales:degree 2)
                                                        (nami-scales:degree 4))))
                               (test-transport) (cmajor-env)))))

(define-test unresolvable-pitch-live-and-offline
  :parent nami-play/tests
  (let* ((s (test-scheduler))
         (pattern (nami-patterns:seq (nami-patterns:fields :instrument 'sine :freq (nami-scales:degree 1))
                                     (tone 2))))
    ;; the trial does not resolve pitches, so the player is published
    (nami-play::play-on s 'p pattern)
    (let ((log (quiet-log)) (backend (make-recording-backend)))
      (is = 1 (nami-play::render-window (nami-play::scheduler-players s) 0 4 (make-transport)
                                        backend log :live t))
      (is equal '(2) (freqs backend))
      (is = 1 (length (log-counts log))))
    ;; offline: signalled, with USE-VALUE, SKIP-EVENT and ABORT
    (let ((table (table-with 'p pattern))
          (restarts '()))
      (fail (nami-play::render-window table 0 4 (make-transport) (make-recording-backend) (quiet-log))
            'bad-event)
      (let ((backend (make-recording-backend)))
        (handler-bind ((bad-event (lambda (c)
                                    (setf restarts (mapcar #'restart-name (compute-restarts c)))
                                    (use-value 123))))
          (nami-play::render-window table 0 4 (make-transport) backend (quiet-log)))
        (is equal '(123 2) (freqs backend))
        (true (member 'use-value restarts))
        (true (member 'skip-event restarts))
        (true (member 'abort restarts))))))

(define-test players-keep-their-pitch-env
  :parent nami-play/tests
  (let ((s (test-scheduler))
        (backend (make-recording-backend)))
    (nami-play::play-on s 'p (nami-patterns:fields :instrument 'sine :freq (nami-scales:degree 0))
                        :pitch-env (nami-scales:make-pitch-env
                                    :mode (nami-scales:mode :minor :a3)))
    (nami-play::render-window (nami-play::scheduler-players s) 0 4 (make-transport)
                              backend (quiet-log) :live t)
    (true (approx= 220d0 (first (freqs backend))))
    (fail (nami-play::play-on s 'q (tone 1) :pitch-env :c-major) 'play-error)))
