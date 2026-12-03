(in-package #:acousma/tests)

;;; These tests launch build/acousma-engine with the null driver (make engine
;;; client). Every test quits its engine, whatever happens.

(defun shm-exists-p (name)
  "True when the POSIX shared memory object NAME exists."
  (let ((fd (cffi:foreign-funcall "shm_open" :string name :int 0 :int))) ; O_RDONLY
    (when (>= fd 0)
      (cffi:foreign-funcall "close" :int fd :int)
      t)))

(defun seconds-since (start)
  (/ (- (get-internal-real-time) start) internal-time-units-per-second))

(defun scratch-wav (name)
  (merge-pathnames (format nil "build/test-lisp-~A-~D.wav" name (cffi:foreign-funcall "getpid" :int))
                   (ac:repository-root)))

(defmacro with-null-server ((var) &body body)
  `(let ((,var (ac:boot :driver :null)))
     (unwind-protect (progn ,@body)
       (ac:quit ,var))))

(define-test boot-hello
  (let ((s (ac:boot :driver :null)))
    (unwind-protect
         (progn
           (is eq s ac:*server*)
           (true (ac:server-alive-p s))
           (is eql 48000d0 (ac:server-sample-rate s))
           (is = 64 (ac:server-block-size s))
           (is = 2 (ac:server-num-outputs s))
           (is = 0 (ac:server-output-latency s))
           (is = 1 (ac:server-client-id s))
           (true (shm-exists-p (ac:server-shm-name s)))
           (true (probe-file (ac:server-socket-path s))))
      (ac:quit))
    (false (uiop:process-alive-p (ac:server-process s)))
    (false (ac:server-alive-p s))
    (false ac:*server*)))

(define-test boot-failure-reports-stderr
  ;; Block size 3 is rejected by the engine: exit 1 with a diagnostic.
  (let* ((before ac:*server*)
         (log (make-string-output-stream))
         (c (handler-case (let ((*error-output* log))
                            (ac:boot :driver :null :block-size 3)
                            nil)
              (ac:engine-start-failed (e) e))))
    (true c)
    (when c
      (is eql 1 (ac:engine-start-failed-exit-code c))
      (true (search "block-size" (ac:engine-start-failed-stderr c))))
    (is eq before ac:*server*)))

(define-test boot-without-engine-executable
  (let ((ac:*engine-path* #p"/nonexistent/acousma-engine"))
    (fail (ac:boot :driver :null) 'ac:engine-start-failed)))

(define-test quit-is-idempotent-and-clean
  (let* ((s (ac:boot :driver :null))
         (name (ac:server-shm-name s))
         (sock (ac:server-socket-path s)))
    (ac:quit s)
    (finish (ac:quit s))
    (false (uiop:process-alive-p (ac:server-process s)))
    (false (shm-exists-p name))
    (false (probe-file sock))
    (fail (ac:send-command s :quit) 'ac:engine-gone)))

(define-test shm-names-are-unique
  (with-null-server (a)
    (with-null-server (b)
      (isnt equal (ac:server-shm-name a) (ac:server-shm-name b))
      (true (<= (length (ac:server-shm-name a)) 31))
      (true (ac:server-alive-p a))
      (true (ac:server-alive-p b)))))

(define-test engine-gone-fails-futures
  (let* ((s (ac:boot :driver :null))
         (name (ac:server-shm-name s))
         (sock (ac:server-socket-path s))
         (wav (scratch-wav "gone")))
    (unwind-protect
         ;; RENDER runs on the engine's control thread, so this reply will not
         ;; come for a long time.
         (let ((f (ac:send-command s :render 1000000000 (namestring wav) 0)))
           (sleep 0.1)
           (false (ac:future-done-p f))
           (uiop:terminate-process (ac:server-process s) :urgent t)
           (let ((start (get-internal-real-time))
                 (caught nil))
             (handler-case (ac:await f :timeout 2)
               (ac:engine-gone () (setf caught t)))
             (let ((elapsed (seconds-since start)))
               (true caught)
               (true (< elapsed 1) "engine-gone took ~,3F s" elapsed)))
           (false (ac:server-alive-p s))
           ;; Ruling 15: the stale shm name and socket file are removed.
           (false (shm-exists-p name))
           (false (probe-file sock))
           (fail (ac:send-command s :quit) 'ac:engine-gone))
      (ac:quit s)
      (uiop:delete-file-if-exists wav))))

(define-test ring-full-waits
  ;; The engine is stopped (SIGSTOP) for 0.5 s while 50,000 SET_PARAMs to an
  ;; unknown node go out, so the 1 MiB command ring fills and the sender has
  ;; to wait; then it continues. Every command must get exactly its ERROR.
  (with-null-server (s)
    (let* ((n 50000)
           (pid (uiop:process-info-pid (ac:server-process s)))
           (futures (make-array n))
           (ids (make-hash-table))
           (unknown-node 0)
           (other 0))
      (sb-unix:unix-kill pid sb-unix:sigstop)
      (let ((resumer (bt2:make-thread (lambda () (sleep 0.5) (sb-unix:unix-kill pid sb-unix:sigcont))
                                      :name "test resumer")))
        (unwind-protect
             (dotimes (i n)
               (setf (aref futures i) (ac:send-command s :set-param #x0001000000000063 -1 0 0 1)))
          (bt2:join-thread resumer)))
      (true (plusp (ac::server-ring-full-retries s)) "the command ring never filled")
      (loop for f across futures
            do (setf (gethash (ac:future-request-id f) ids) t)
               (handler-case (progn (ac:await f :timeout 10) (incf other))
                 (ac:engine-error (e)
                   (if (and (eq (ac:engine-error-kind e) :unknown-node)
                            (= (ac:engine-error-node-id e) #x0001000000000063))
                       (incf unknown-node)
                       (incf other)))
                 (error () (incf other))))
      (is = n unknown-node)
      (is = 0 other)
      (is = n (hash-table-count ids))
      ;; No reply arrived for an id without a pending future (a duplicate).
      (is = 0 (ac::server-unmatched-replies s)))))
