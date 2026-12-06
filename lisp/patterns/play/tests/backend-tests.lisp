(in-package #:nami-play/tests)

(define-test recording-backend
  :parent nami-play/tests
  (let ((b (make-recording-backend)))
    (is = 0 (backend-now b))
    (setf (backend-now b) 5)
    (is = 5 (backend-now b))
    (backend-build b 'sine)
    ;; The note ids are the notes' 1-based indices in the recording.
    (is = 1 (backend-note b 'sine '(:freq 440) 1 2))
    (is = 2 (backend-note b 'saw '() 3 4))
    (is equal '((sine (:freq 440) 1 2) (saw () 3 4)) (recording-notes b))
    (is = 0 (backend-lead b))
    (setf (backend-lead b) 3/100)
    (is = 3/100 (backend-lead b))
    (is = 1/40 (backend-lead (make-recording-backend :lead 1/40)))))
