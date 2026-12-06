(in-package #:nami-play/tests)

(define-test recording-backend
  :parent nami-play/tests
  (let ((b (make-recording-backend)))
    (is = 0 (backend-now b))
    (setf (backend-now b) 5)
    (is = 5 (backend-now b))
    (backend-build b 'sine)
    (backend-note b 'sine '(:freq 440) 1 2)
    (backend-note b 'saw '() 3 4)
    (is equal '((sine (:freq 440) 1 2) (saw () 3 4)) (recording-notes b))))
