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

(define-test log-window-restarts
  :parent nami-play/tests
  (let* ((time 0)
         (out (make-string-output-stream))
         (log (make-rate-limited-log :stream out :interval 10
                                     :clock (lambda () time)))
         (c (make-condition 'simple-error :format-control "boom"
                                          :format-arguments '()))
         (key '(p simple-error "boom")))
    (flet ((at (when)
             (setf time when)
             (log-error log key c :player 'p)
             (get-output-stream-string out)))
      (is = 1 (count #\Newline (at 0)))
      (is string= "" (at 5))
      (true (search "repeated 1 times" (at 20)))
      ;; The window restarted at 20, so 25 is inside it.
      (is string= "" (at 25))
      (let ((text (at 31)))
        (is = 1 (count #\Newline text))
        (true (search "repeated 1 times" text)))
      ;; Nothing was suppressed since 31: no suffix.
      (let ((text (at 45)))
        (is = 1 (count #\Newline text))
        (false (search "repeated" text))))
    (is = 6 (cdr (assoc key (log-counts log) :test #'equal)))))

(define-test log-thread-safe
  :parent nami-play/tests
  (let* ((log (make-rate-limited-log :stream (make-broadcast-stream)))
         (c (make-condition 'simple-error :format-control "boom"
                                          :format-arguments '()))
         (threads (loop repeat 4
                        collect (sb-thread:make-thread
                                 (lambda ()
                                   (dotimes (j 5000)
                                     (log-error log (list 'p (mod j 7)) c)
                                     (log-counts log)))))))
    (mapc #'sb-thread:join-thread threads)
    (is = 20000 (reduce #'+ (log-counts log) :key #'cdr))
    (is = 7 (length (log-counts log)))))
