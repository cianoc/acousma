(in-package #:nami-play/tests)

(define-test log-rate-limit
  :parent nami-play/tests
  (let* ((time 0)
         (out (make-string-output-stream))
         (log (make-rate-limited-log :stream out :interval 10
                                     :clock (lambda () time)))
         (c (make-condition 'simple-error :format-control "boom"
                                          :format-arguments '()))
         (key '(p simple-error "boom")))
    (dotimes (i 5)
      (log-error log key c :player 'p)
      (incf time 1))
    (let ((text (get-output-stream-string out)))
      (is = 1 (count #\Newline text))
      (false (search "repeated" text)))
    (setf time 20)
    (log-error log key c :player 'p)
    (let ((text (get-output-stream-string out)))
      (is = 1 (count #\Newline text))
      (true (search "repeated 4 times" text)))
    (is = 6 (cdr (assoc key (log-counts log) :test #'equal)))))
