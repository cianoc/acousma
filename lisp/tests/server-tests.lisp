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

(defun read-wav-f64 (path)
  "The interleaved samples of a 64-bit float WAV written by the engine (56-byte header)."
  (let* ((octets (with-open-file (s path :element-type '(unsigned-byte 8))
                   (let ((v (make-array (file-length s) :element-type '(unsigned-byte 8))))
                     (read-sequence v s)
                     v)))
         (n (floor (- (length octets) 56) 8))
         (out (make-array n :element-type 'double-float)))
    (dotimes (i n out)
      (let ((u 0))
        (dotimes (b 8)
          (setf u (logior u (ash (aref octets (+ 56 (* 8 i) b)) (* 8 b)))))
        (setf (aref out i) (ac::bits-double u))))))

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

;;; :DEVICE is for :MINIAUDIO only and must be a non-empty string; both are
;;; refused before any engine starts (tests never open the audio device).
(define-test boot-device-argument-checks
  (let ((before ac:*server*))
    (fail (ac:boot :driver :null :device "BlackHole"))
    (fail (ac:boot :driver :miniaudio :device ""))
    (fail (ac:boot :driver :miniaudio :device 3))
    (is eq before ac:*server*)))

;;; :REPORT-LATENCY and :REPORT-PERIOD change only what the null driver
;;; reports at HELLO.
(define-test boot-report-latency-and-period
  (with-null-server (s)
    (is = 0 (ac:server-device-latency s))
    (is = 0 (ac:server-callback-period s))
    (is = 0 (ac:server-required-lead s))
    (is = 0 (ac:server-required-lead)))
  (let ((s (ac:boot :driver :null :report-latency 512 :report-period 256)))
    (unwind-protect
         (progn
           (is = 512 (ac:server-device-latency s))
           (is = 256 (ac:server-callback-period s))
           (is = 768 (ac:server-required-lead s))
           (is = 768 (ac:server-required-lead))
           (is = 0 (ac:server-output-latency s)))
      (ac:quit s))))

;;; :REPORT-PERIOD :NONE takes the engine's "device reports no period" path:
;;; the block size is reported as the period, with a warning at boot.
(define-test boot-report-period-none
  (let* ((log (make-string-output-stream))
         (s (let ((*error-output* log))
              (ac:boot :driver :null :block-size 128 :report-latency 512 :report-period :none))))
    (unwind-protect
         (progn
           (is = 128 (ac:server-callback-period s))
           (is = 512 (ac:server-device-latency s))
           (is = (+ 512 128) (ac:server-required-lead s)))
      (ac:quit s))
    ;; QUIT joins the stderr drain, so every engine line is in LOG now.
    (let ((text (get-output-stream-string log)))
      (true (search "reports no callback period" text) "~A" text)
      (true (search "understated" text) "~A" text)))
  ;; Without it: period 0, no warning.
  (let* ((log (make-string-output-stream))
         (s (let ((*error-output* log)) (ac:boot :driver :null))))
    (unwind-protect (is = 0 (ac:server-callback-period s))
      (ac:quit s))
    (false (search "reports no callback period" (get-output-stream-string log))))
  (fail (ac:boot :driver :null :report-period :nope))
  (fail (ac:boot :driver :miniaudio :report-period :none)))

;;; With :MINIAUDIO they are an error naming the option, before any engine
;;; starts (tests never open the audio device).
(define-test boot-report-options-null-only
  (let ((before ac:*server*))
    (dolist (option '(:report-latency :report-period))
      (let ((c (handler-case (progn (ac:boot :driver :miniaudio option 512) nil)
                 (error (e) e))))
        (true c "~S with :MINIAUDIO was accepted" option)
        (when c
          (let ((text (princ-to-string c)))
            (true (search (symbol-name option) (string-upcase text)) "~A" text)
            (true (search "NULL" (string-upcase text)) "~A" text)))))
    (fail (ac:boot :driver :null :report-latency -1))
    (fail (ac:boot :driver :null :report-period 1.5))
    (is eq before ac:*server*)))

;;; ENGINE-STATUS on a null server: every key, device counters 0.
(define-test engine-status-null
  (with-null-server (s)
    (let ((status (ac:engine-status s)))
      (is equal '(:callbacks :late-callbacks :likely-underruns :worst-gap-ns :oversized-callbacks
                  :late-events :late-notifications-dropped :late-notifications-received)
          (loop for key in status by #'cddr collect key))
      (loop for (key value) on status by #'cddr
            do (is eql 0 value "~S" key)))
    (is equal (ac:engine-status s) (ac:engine-status))))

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

(define-test boot-profile-and-overrides
  ;; A live server answers PROFILE-SETTING from its own profile and
  ;; overrides (also as *SERVER*); once quit, from *DEFAULT-PROFILE* and
  ;; *PROFILE-OVERRIDES*.
  (let ((ac:*profile-overrides* '())
        (ac:*server* nil))
    (let ((s (ac:boot :driver :null :profile :installation :overrides '(:compile-jobs 2))))
      (unwind-protect
           (progn
             (is eq :explicit (ac:profile-setting :propagate s))
             (is eql 2 (ac:profile-setting :compile-jobs s))
             (let ((ac:*server* s))
               (is eql 2 (ac:profile-setting :compile-jobs))
               (is eq :explicit (ac:profile-setting :propagate))))
        (ac:quit s))
      (is eq :auto (ac:profile-setting :compile-jobs s))
      (is eq :auto (ac:profile-setting :propagate s)))))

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

;;; The receiver thread stopping on its own (not through QUIT) must fail
;;; every pending future with ENGINE-GONE, as RENDER-OFFLINE awaits its RENDER
;;; with no timeout. Each test leaves a long RENDER pending, breaks the
;;; receiver, and checks the future fails within 1 s and QUIT still works.

(defun await-engine-gone (future)
  "(values caught elapsed-seconds) for awaiting FUTURE for up to 2 s."
  (let ((start (get-internal-real-time))
        (caught nil))
    (handler-case (ac:await future :timeout 2)
      (ac:engine-gone () (setf caught t))
      (ac:future-timeout () nil))
    (values caught (seconds-since start))))

(define-test receiver-stop-on-invalid-recv-fails-futures
  ;; A nil handle makes ac_recv return +RECV-INVALID+, which stops the receiver.
  (let* ((log (make-string-output-stream))
         (s (let ((*error-output* log)) (ac:boot :driver :null)))
         (real (ac::server-handle s))
         (wav (scratch-wav "recv-invalid")))
    (unwind-protect
         (let ((f (ac:send-command s :render 1000000000 (namestring wav) 0)))
           (sleep 0.1)
           (false (ac:future-done-p f))
           (bt2:with-lock-held ((ac::server-send-lock s))
             (setf (ac::server-handle s) (cffi:null-pointer)))
           (multiple-value-bind (caught elapsed) (await-engine-gone f)
             (true caught "the pending future did not fail with ENGINE-GONE")
             (true (< elapsed 1) "engine-gone took ~,3F s" elapsed))
           (false (ac:server-alive-p s))
           (fail (ac:send-command s :quit) 'ac:engine-gone))
      ;; RELEASE-ENGINE detached the stand-in handle (if it ran); the real
      ;; one is detached here, or put back for QUIT to detach.
      (bt2:with-lock-held ((ac::server-send-lock s))
        (if (ac::server-released s)
            (ac::%ac-detach real)
            (setf (ac::server-handle s) real)))
      (let ((start (get-internal-real-time)))
        (finish (ac:quit s))
        (true (< (seconds-since start) 5)))
      (false (uiop:process-alive-p (ac:server-process s)))
      (true (search "rejected its arguments" (get-output-stream-string log)))
      (uiop:delete-file-if-exists wav))))

(define-test receiver-error-fails-futures
  ;; An error inside the receive loop (here from PROCESS-ALIVE-P, which the
  ;; receiver calls on every idle poll) stops the receiver.
  (let* ((log (make-string-output-stream))
         (s (let ((*error-output* log)) (ac:boot :driver :null)))
         (process (ac:server-process s))
         (wav (scratch-wav "recv-error")))
    (unwind-protect
         (let ((f (ac:send-command s :render 1000000000 (namestring wav) 0)))
           (sleep 0.1)
           (false (ac:future-done-p f))
           (setf (ac::server-process s) :not-a-process)
           (multiple-value-bind (caught elapsed) (await-engine-gone f)
             (true caught "the pending future did not fail with ENGINE-GONE")
             (true (< elapsed 1) "engine-gone took ~,3F s" elapsed))
           (false (ac:server-alive-p s))
           (fail (ac:send-command s :quit) 'ac:engine-gone))
      (setf (ac::server-process s) process)
      (let ((start (get-internal-real-time)))
        (finish (ac:quit s))
        (true (< (seconds-since start) 5)))
      (false (uiop:process-alive-p process))
      (true (search "receiver failed" (get-output-stream-string log)))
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

;;; Saved images (global constraint: the release form is one Lisp image per
;;; platform). The client library must not be recorded in a saved core.

(defun copy-client-library (name)
  "A copy of the built client library at a scratch path under build/."
  (let ((copy (merge-pathnames (format nil "build/test-lisp-~A-~D.~A" name (cffi:foreign-funcall "getpid" :int)
                                       (ac:shared-library-extension))
                               (ac:repository-root))))
    (uiop:copy-file (merge-pathnames (format nil "build/libacousma_client.~A" (ac:shared-library-extension))
                                     (ac:repository-root))
                    copy)
    copy))

(defun shared-object-loaded-p (path)
  (let ((name (uiop:native-namestring path)))
    (find name sb-alien::*shared-objects* :key #'sb-alien::shared-object-namestring :test #'string=)))

(define-test save-hook-clears-client-library
  (let ((copy (copy-client-library "hook")))
    (unwind-protect
         (progn
           (ac:load-client-library)
           (true (shared-object-loaded-p (ac::client-library-path)))
           (ac::client-library-save-hook)
           (false ac::*client-library*)
           (false ac::*ac-send*)
           (false (shared-object-loaded-p (ac::client-library-path)))
           ;; The next load honours the current *client-library-path*.
           (let ((ac:*client-library-path* copy))
             (ac:load-client-library)
             (true (shared-object-loaded-p copy))
             (true ac::*ac-send*)
             (ac::client-library-save-hook)
             (false (shared-object-loaded-p copy)))
           ;; Saving with a connected engine is refused.
           (let ((s (ac:boot :driver :null)))
             (unwind-protect (fail (ac::client-library-save-hook))
               (ac:quit s))))
      (ac:load-client-library)
      (uiop:delete-file-if-exists copy))))

(defun run-sbcl (args)
  "Runs a child SBCL; returns (values output exit-code)."
  (multiple-value-bind (out err code)
      (uiop:run-program (cons (uiop:native-namestring sb-ext:*runtime-pathname*) args)
                        :output :string :error-output :string :ignore-error-status t)
    (values (concatenate 'string out err) code)))

(define-test saved-image-boots-again
  ;; A child loads the client library from a scratch copy, boots and quits an
  ;; engine, and saves a core. The copy is then deleted, and the saved core
  ;; must start and boot again from the default library path.
  (let* ((copy (copy-client-library "image"))
         (core (merge-pathnames (format nil "build/test-lisp-image-~D.core" (cffi:foreign-funcall "getpid" :int))
                                (ac:repository-root)))
         (asd (merge-pathnames "lisp/acousma.asd" (ac:repository-root))))
    (unwind-protect
         (progn
           (multiple-value-bind (out code)
               (run-sbcl (list "--noinform" "--non-interactive"
                               "--eval" (format nil "(asdf:load-asd ~S)" (uiop:native-namestring asd))
                               "--eval" "(asdf:load-system :acousma)"
                               "--eval" (format nil "(setf acousma:*client-library-path* ~S)" (uiop:native-namestring copy))
                               "--eval" "(progn (acousma:boot :driver :null) (acousma:quit))"
                               "--eval" "(setf acousma:*client-library-path* nil)"
                               "--eval" (format nil "(sb-ext:save-lisp-and-die ~S)" (uiop:native-namestring core))))
             (is = 0 code "saving failed:~%~A" out))
           (uiop:delete-file-if-exists copy)
           (multiple-value-bind (out code)
               (run-sbcl (list "--core" (uiop:native-namestring core) "--noinform" "--non-interactive" "--no-userinit"
                               "--eval" "(progn (acousma:boot :driver :null) (format t \"BOOTED ~A~%\" (acousma:server-sample-rate acousma:*server*)) (acousma:quit))"))
             (is = 0 code "the saved core failed:~%~A" out)
             (true (search "BOOTED 48000.0" out) "no BOOTED line:~%~A" out)))
      (uiop:delete-file-if-exists copy)
      (uiop:delete-file-if-exists core))))

;;; LOAD_SYNTHDEF entries (protocol v3). The fixture library
;;; build/fixtures/fixture.<ext> (make fixtures) holds two synthdefs,
;;; fixture_level and fixture_ramp.

(defun fixture-library ()
  (uiop:native-namestring
   (merge-pathnames (format nil "build/fixtures/fixture.~A" (ac:shared-library-extension))
                    (ac:repository-root))))

(define-test load-entries-bind-each-descriptor
  (with-null-server (s)
    (let* ((path (fixture-library))
           (wav (scratch-wav "load-entries")))
      (true (probe-file path) "~A is missing (run make fixtures)" path)
      ;; Two descriptors of one library, under display names of our choosing.
      (is eq t (ac:await (ac:load-synthdef-entries `((,path "fixture_level" "level")
                                                     (,path "fixture_ramp" "ramp"))
                                                   :server s)
                         :timeout 10))
      ;; Sent right after the LOAD, both names play.
      (is eq t (ac:await (ac:send-command s :new-node 1 "level" -1 0 '())))
      (is eq t (ac:await (ac:send-command s :new-node 2 "ramp" -1 0 '())))
      ;; The descriptor names themselves were not bound.
      (let ((c (handler-case (progn (ac:await (ac:send-command s :new-node 3 "fixture_ramp" -1 0 '()))
                                    nil)
                 (ac:engine-error (e) e))))
        (true c "fixture_ramp is bound")
        (when c (is eq :unknown-synthdef (ac:engine-error-kind c))))
      ;; Both run on bus 0 (summed): fixture_level holds 0.5, fixture_ramp is the
      ;; sample index, so output channel 0 at frame n is n + 0.5.
      (unwind-protect
           (progn
             (is eq t (ac:await (ac:send-command s :render 64 (uiop:native-namestring wav) :f64)
                                :timeout 10))
             (let ((samples (read-wav-f64 wav)))
               (is = 128 (length samples))
               (dolist (n '(0 1 10 63))
                 (is = (+ n 0.5d0) (aref samples (* 2 n)) "frame ~D" n))))
        (uiop:delete-file-if-exists wav)))))

(define-test load-entries-are-all-or-nothing
  (with-null-server (s)
    (let ((path (fixture-library)))
      (let ((c (handler-case (progn (ac:await (ac:load-synthdef-entries
                                               `((,path "fixture_level" "a")
                                                 (,path "no_such_descriptor" "b")
                                                 (,path "fixture_ramp" ""))
                                               :server s)
                                              :timeout 10)
                                    nil)
                 (ac:engine-error (e) e))))
        (true c "no engine-error")
        (when c
          (is eq :invalid-argument (ac:engine-error-kind c))
          (let ((msg (ac:engine-error-message c)))
            (true (search "no_such_descriptor" msg) "~S does not name entry 1" msg)
            (true (search "entry 2" msg) "~S does not name the empty name" msg)
            (false (search "entry 0" msg) "~S names a valid entry" msg))))
      ;; Nothing was bound.
      (let ((c (handler-case (progn (ac:await (ac:send-command s :new-node 1 "a" -1 0 '())) nil)
                 (ac:engine-error (e) e))))
        (true c "a was bound")
        (when c (is eq :unknown-synthdef (ac:engine-error-kind c)))))))

(define-test now-never-steps-back
  ;; The timing record's host time moves back by 1 ms between two reads: the
  ;; second (NOW) is the first, not 1 ms earlier. Forward steps still count.
  (let* ((sr 48000d0)
         (server (ac::%make-server :sample-rate sr :output-latency 0))
         (timing (list :seq 2 :sample-time 96000 :host-ns 5000000000 :output-latency 0))
         (first-read (ac::now-at server timing 5250000000))
         (back (ac::now-at server timing (- 5250000000 1000000)))
         (forward (ac::now-at server timing 5251000000)))
    (is = (/ (+ 96000 (* 0.25d0 sr)) sr) first-read)
    (is = first-read back)
    (is = (/ (+ 96000 (* 0.251d0 sr)) sr) forward)
    (true (> forward first-read))))

;;; Synthdefs built in one batch (ENSURE-SYNTHDEFS-LOADED): one LOAD, two
;;; entries with one path; the hashes it sent are recorded, so PLAY sends no
;;; LOAD for them until a definition changes.

(define-test batch-load-and-play
  (let* ((cache (merge-pathnames (format nil "build/test-lisp-batch-load-~D/"
                                         (cffi:foreign-funcall "getpid" :int))
                                 (ac:repository-root)))
         (ac:*synthdef-cache-directory* cache)
         (wav (scratch-wav "batch-load")))
    (ac:defsynth batch-play-a ((freq 330d0)) (out 0 (* 0.2d0 (saw freq))))
    (ac:defsynth batch-play-b ((freq 550d0)) (out 1 (* 0.3d0 (sin-osc freq))))
    (unwind-protect
         (with-null-server (s)
           (let* ((builds (ac::odin-build-count))
                  (commands (ac::server-next-id s))
                  (libraries (bt2:with-lock-held ((ac::server-load-lock s))
                               (ac::ensure-synthdefs-loaded s '(batch-play-a batch-play-b)))))
             (is = 1 (- (ac::odin-build-count) builds) "odin build ran ~D times"
                 (- (ac::odin-build-count) builds))
             (is equal (first libraries) (second libraries))
             (is = 1 (- (ac::server-next-id s) commands) "not one LOAD"))
           ;; Both bindings are recorded: each PLAY sends only its NEW_NODE.
           (let ((commands (ac::server-next-id s)))
             (ac:play 'batch-play-a :server s)
             (ac:play 'batch-play-b :server s)
             (is = 2 (- (ac::server-next-id s) commands) "PLAY sent a LOAD"))
           ;; Both play at once: a saw on channel 0, a sine on channel 1.
           (is eq t (ac:await (ac:send-command s :render 4800 (uiop:native-namestring wav) :f64)
                              :timeout 10))
           (let ((samples (read-wav-f64 wav)))
             (is = 9600 (length samples))
             (true (> (loop for i below 9600 by 2 maximize (abs (aref samples i))) 0.1d0)
                   "batch-play-a is silent")
             (true (> (loop for i from 1 below 9600 by 2 maximize (abs (aref samples i))) 0.1d0)
                   "batch-play-b is silent"))
           ;; A changed definition is loaded again: PLAY sends LOAD and NEW_NODE.
           (ac:defsynth batch-play-b ((freq 550d0)) (out 1 (* 0.25d0 (sin-osc freq))))
           (let ((commands (ac::server-next-id s)))
             (ac:play 'batch-play-b :server s)
             (is = 2 (- (ac::server-next-id s) commands) "PLAY sent no LOAD")))
      (uiop:delete-file-if-exists wav)
      (uiop:delete-directory-tree cache :validate t :if-does-not-exist :ignore))))

;;; Propagation while playing (Task 13): redefining a ugen loads its
;;; dependents again on the server, in one LOAD. A node started before
;;; keeps its library (the engine keeps libraries by hash); a node started
;;; after uses the new one. Errors about a node name it display-name@<the
;;; first 6 characters of its library's hash>, so an out-of-range SET_PARAM
;;; shows which library a node runs.

(defun node-label-message (server node)
  "The engine's error message for an out-of-range SET_PARAM on NODE."
  (handler-case (progn (ac:await (ac:send-command server :set-param node -1 0 99 0d0)) nil)
    (ac:engine-error (e) (ac:engine-error-message e))))

(define-test propagate-while-playing
  (let* ((cache (merge-pathnames (format nil "build/test-lisp-propagate-~D/"
                                         (cffi:foreign-funcall "getpid" :int))
                                 (ac:repository-root)))
         (ac:*synthdef-cache-directory* cache)
         (wav (scratch-wav "propagate")))
    (unwind-protect
         (progn
           (eval '(ac:defugen pw-inner ((x)) (* 0.5d0 x)))
           (ac:defsynth pw-b ((level 1d0)) (out 0 (pw-inner level)))
           (with-null-server (s)
             (let* ((old (ac:synthdef-hash 'pw-b (ac:server-block-size s)))
                    (n1 (ac:play 'pw-b :server s))
                    (commands (ac::server-next-id s)))
               (eval '(ac:defugen pw-inner ((x)) (* 0.25d0 x)))
               (is = 1 (- (ac::server-next-id s) commands) "not one LOAD")
               (let ((new (ac:synthdef-hash 'pw-b (ac:server-block-size s))))
                 (isnt string= old new)
                 (is string= new (gethash "pw-b" (ac::server-def-hashes s)))
                 ;; N1 keeps the old library.
                 (let ((msg (node-label-message s n1)))
                   (true (and msg (search (format nil "pw-b@~A" (subseq old 0 6)) msg))
                         "~S does not name the old library" msg))
                 ;; A new node uses the new one; PLAY sends no LOAD.
                 (let* ((commands (ac::server-next-id s))
                        (n2 (ac:play 'pw-b :server s)))
                   (is = 1 (- (ac::server-next-id s) commands) "PLAY sent a LOAD")
                   (let ((msg (node-label-message s n2)))
                     (true (and msg (search (format nil "pw-b@~A" (subseq new 0 6)) msg))
                           "~S does not name the new library" msg)))
                 ;; Both play: 0.5 (old) + 0.25 (new) on channel 0.
                 (is eq t (ac:await (ac:send-command s :render 64 (uiop:native-namestring wav) :f64)
                                    :timeout 10))
                 (let ((samples (read-wav-f64 wav)))
                   (is = 0.75d0 (aref samples 0))
                   (is = 0.75d0 (aref samples 126)))))))
      (remhash "PW-INNER" ac::*ugens*)
      (remhash 'pw-b ac::*synthdefs*)
      (uiop:delete-file-if-exists wav)
      (uiop:delete-directory-tree cache :validate t :if-does-not-exist :ignore))))

(define-test propagate-load-rejected
  ;; A server that rejects the LOAD does not stop the others, and does not
  ;; undo the change: PROPAGATION-LOAD-FAILED names it, with its error, once
  ;; the change is installed. The rejection is provoked with a synthdef
  ;; whose display name is empty (the engine refuses an empty name),
  ;; recorded as loaded on the server tried first (the newest).
  (let* ((cache (merge-pathnames (format nil "build/test-lisp-propagate-load-~D/"
                                         (cffi:foreign-funcall "getpid" :int))
                                 (ac:repository-root)))
         (ac:*synthdef-cache-directory* cache))
    (unwind-protect
         (progn
           (eval '(ac:defugen pl-inner ((x)) (* 0.5d0 x)))
           (ac:defsynth pl-good ((level 1d0)) (out 0 (pl-inner level)))
           (ac::define-synthdef '|| '((level 1d0)) '((out 0 (pl-inner level))))
           (with-null-server (good)
             (ac:play 'pl-good :server good)
             (with-null-server (bad)
               (setf (gethash "" (ac::server-def-hashes bad)) "not-a-hash")
               (let ((warnings '()))
                 (handler-bind ((ac:propagation-load-failed
                                  (lambda (w) (push w warnings) (muffle-warning w))))
                   (eval '(ac:defugen pl-inner ((x)) (* 0.25d0 x))))
                 (is = 1 (length warnings))
                 (let ((w (first warnings)))
                   (when w
                     (is equal "PL-INNER" (symbol-name (ac:propagation-load-failed-ugen w)))
                     (let ((failures (ac:propagation-load-failed-failures w)))
                       (is equal (list bad) (mapcar #'car failures))
                       (true (typep (cdr (first failures)) 'ac:engine-error)))
                     (true (search "installed" (princ-to-string w)) "~A" w)))
                 ;; Installed: the new body, and the good server has the new
                 ;; library.
                 (is equal '((* 0.25d0 x)) (ac::ugen-body (ac::find-ugen 'pl-inner)))
                 (is string= (ac:synthdef-hash 'pl-good (ac:server-block-size good))
                     (gethash "pl-good" (ac::server-def-hashes good)))
                 ;; The rejecting server: PLAY retries the LOAD (one command),
                 ;; is refused again, and starts no node: nothing else is
                 ;; sent. (The engine has no node-count query yet; the
                 ;; commands sent and the client's node table show it.)
                 (let ((commands (ac::server-next-id bad))
                       (nodes (hash-table-count (ac::server-node-synthdefs bad)))
                       (c (handler-case (progn (ac:play '|| :server bad) nil)
                            (ac:synthdef-load-refused (e) e)
                            (error (e) (list :other e)))))
                   (true (typep c 'ac:synthdef-load-refused) "not synthdef-load-refused: ~S" c)
                   (when (typep c 'ac:synthdef-load-refused)
                     (is eq bad (ac:synthdef-load-refused-server c))
                     (is eq '|| (ac:synthdef-load-refused-synthdef c))
                     (true (typep (ac:synthdef-load-refused-cause c) 'ac:engine-error))
                     (true (search "cannot play there until a LOAD succeeds" (princ-to-string c))))
                   (is = 1 (- (ac::server-next-id bad) commands) "not one LOAD and nothing else")
                   (is = nodes (hash-table-count (ac::server-node-synthdefs bad)))
                   ;; No loaded version is recorded for it there.
                   (false (nth-value 1 (gethash "" (ac::server-def-hashes bad)))))
                 ;; The good server plays the new version, with no LOAD.
                 (let* ((commands (ac::server-next-id good))
                        (n (ac:play 'pl-good :server good))
                        (sent (- (ac::server-next-id good) commands))
                        (new (ac:synthdef-hash 'pl-good (ac:server-block-size good)))
                        (msg (node-label-message good n)))
                   (is = 1 sent "PLAY sent a LOAD")
                   (true (and msg (search (format nil "pl-good@~A" (subseq new 0 6)) msg))
                         "~S does not name the new library" msg))))))
      (remhash "PL-INNER" ac::*ugens*)
      (remhash 'pl-good ac::*synthdefs*)
      (remhash '|| ac::*synthdefs*)
      (uiop:delete-directory-tree cache :validate t :if-does-not-exist :ignore))))

(define-test propagate-load-retried
  ;; A transient failure: the propagation's LOAD fails on the server (a
  ;; test-only hook fails it once in the client), the change is installed,
  ;; and the next PLAY there loads again and starts the new version.
  (let* ((cache (merge-pathnames (format nil "build/test-lisp-propagate-retry-~D/"
                                         (cffi:foreign-funcall "getpid" :int))
                                 (ac:repository-root)))
         (ac:*synthdef-cache-directory* cache))
    (unwind-protect
         (progn
           (eval '(ac:defugen pt-inner ((x)) (* 0.5d0 x)))
           (ac:defsynth pt-b ((level 1d0)) (out 0 (pt-inner level)))
           (with-null-server (s)
             (let* ((old (ac:synthdef-hash 'pt-b (ac:server-block-size s)))
                    (n1 (ac:play 'pt-b :server s))
                    (fail-once (list t))
                    (warnings '()))
               (let ((ac::*load-failure-hook* (lambda (name)
                                                (and (string= name "pt-b") (pop fail-once)))))
                 (handler-bind ((ac:propagation-load-failed
                                  (lambda (w) (push w warnings) (muffle-warning w))))
                   (eval '(ac:defugen pt-inner ((x)) (* 0.25d0 x)))))
               (is = 1 (length warnings))
               (let ((new (ac:synthdef-hash 'pt-b (ac:server-block-size s)))
                     (commands (ac::server-next-id s)))
                 (isnt string= old new)
                 ;; LOAD, then NEW_NODE.
                 (let ((n2 (ac:play 'pt-b :server s)))
                   (is = 2 (- (ac::server-next-id s) commands) "PLAY did not load again")
                   (let ((msg (node-label-message s n2)))
                     (true (and msg (search (format nil "pt-b@~A" (subseq new 0 6)) msg))
                           "~S does not name the new library" msg)))
                 (let ((msg (node-label-message s n1)))
                   (true (and msg (search (format nil "pt-b@~A" (subseq old 0 6)) msg))
                         "~S does not name the old library" msg))))))
      (remhash "PT-INNER" ac::*ugens*)
      (remhash 'pt-b ac::*synthdefs*)
      (uiop:delete-directory-tree cache :validate t :if-does-not-exist :ignore))))

(define-test propagate-load-timeout-and-unreachable
  ;; A LOAD that times out, or a server that cannot be reached, is like a
  ;; rejection: the propagation installs the change and warns, no loaded
  ;; version is recorded, a PLAY while it lasts signals that error and sends
  ;; nothing (no NEW_NODE), and the next PLAY after recovery loads again and
  ;; starts the new version. Both failures are simulated in the client by
  ;; the test-only *LOAD-FAILURE-HOOK*, so the server recovers.
  (let* ((cache (merge-pathnames (format nil "build/test-lisp-propagate-fail-~D/"
                                         (cffi:foreign-funcall "getpid" :int))
                                 (ac:repository-root)))
         (ac:*synthdef-cache-directory* cache))
    (unwind-protect
         (progn
           (eval '(ac:defugen px-inner ((x)) (* 0.5d0 x)))
           (ac:defsynth px-b ((level 1d0)) (out 0 (px-inner level)))
           (with-null-server (s)
             (ac:play 'px-b :server s)
             (loop for (failure type gain) in '((:timeout ac:future-timeout 0.25d0)
                                                (:unreachable ac:engine-gone 0.125d0))
                   do (let ((failing failure)
                            (warnings '()))
                        (let ((ac::*load-failure-hook*
                                (lambda (name) (and (string= name "px-b") failing))))
                          (handler-bind ((ac:propagation-load-failed
                                           (lambda (w) (push w warnings) (muffle-warning w))))
                            (eval `(ac:defugen px-inner ((x)) (* ,gain x))))
                          (is = 1 (length warnings) "~S: no warning" failure)
                          (when warnings
                            (true (typep (cdr (first (ac:propagation-load-failed-failures
                                                      (first warnings))))
                                         type)
                                  "~S: not a ~S" failure type))
                          (false (nth-value 1 (gethash "px-b" (ac::server-def-hashes s)))
                                 "~S: a loaded version is recorded" failure)
                          ;; While it lasts: the error, and nothing sent.
                          (let ((commands (ac::server-next-id s))
                                (nodes (hash-table-count (ac::server-node-synthdefs s)))
                                (c (handler-case (progn (ac:play 'px-b :server s) nil)
                                     (error (e) e))))
                            (true (typep c type) "~S: PLAY signalled ~S" failure c)
                            (is = 0 (- (ac::server-next-id s) commands) "~S: sent a command" failure)
                            (is = nodes (hash-table-count (ac::server-node-synthdefs s)))
                            (false (nth-value 1 (gethash "px-b" (ac::server-def-hashes s))))))
                        ;; Recovered: LOAD, then NEW_NODE, of the new version.
                        (let* ((new (ac:synthdef-hash 'px-b (ac:server-block-size s)))
                               (commands (ac::server-next-id s))
                               (n (ac:play 'px-b :server s))
                               (sent (- (ac::server-next-id s) commands))
                               (msg (node-label-message s n)))
                          (is = 2 sent "~S: PLAY did not load again" failure)
                          (is string= new (gethash "px-b" (ac::server-def-hashes s)))
                          (true (and msg (search (format nil "px-b@~A" (subseq new 0 6)) msg))
                                "~S: ~S does not name the new library" failure msg))))))
      (remhash "PX-INNER" ac::*ugens*)
      (remhash 'px-b ac::*synthdefs*)
      (uiop:delete-directory-tree cache :validate t :if-does-not-exist :ignore))))

(defun check-two-block-size-propagation (old builds commands built-after-switch warnings wavs)
  "The assertions of PROPAGATE-TWO-BLOCK-SIZES once PB-INNER is redefined.
OLD is ((server (name old-hash node) ...) ...), BUILDS the ODIN-BUILD-COUNT
and COMMANDS each server's SERVER-NEXT-ID before the change."
  (let ((servers (mapcar #'first old))
        (old-hashes (loop for (nil . entries) in old append (mapcar #'second entries))))
    (is = 0 (length warnings) "propagation-load-failed: ~A" warnings)
    ;; One batch per block size, both built before the switch.
    (is = 2 (- (ac::odin-build-count) builds) "odin build ran ~D times"
        (- (ac::odin-build-count) builds))
    (is equal '() built-after-switch "built after the switch: ~S" built-after-switch)
    ;; Each server: one command, its LOAD.
    (loop for s in servers
          for c in commands
          do (is = 1 (- (ac::server-next-id s) c) "block size ~D: not one LOAD"
                 (ac:server-block-size s)))
    (dolist (n '(pb-b pb-c))
      (isnt string= (ac:synthdef-hash n 64) (ac:synthdef-hash n 128)))
    (loop for (s . entries) in old
          for block-size = (ac:server-block-size s)
          do (loop for (n old-hash node) in entries
                   for label = (string-downcase (symbol-name n))
                   for new = (ac:synthdef-hash n block-size)
                   do (is string= new (gethash label (ac::server-def-hashes s)))
                      (false (member new old-hashes :test #'string=)
                             "~A@~D: the new hash is an old one" label block-size)
                      ;; The old node keeps its library.
                      (let ((msg (node-label-message s node)))
                        (true (and msg (search (format nil "~A@~A" label (subseq old-hash 0 6)) msg))
                              "~S does not name the old library" msg)))
             ;; A new node uses the new library; PLAY sends no LOAD.
             (let* ((new (ac:synthdef-hash 'pb-b block-size))
                    (c (ac::server-next-id s))
                    (node (ac:play 'pb-b :server s))
                    (sent (- (ac::server-next-id s) c))
                    (msg (node-label-message s node)))
               (is = 1 sent "block size ~D: PLAY sent a LOAD" block-size)
               (true (and msg (search (format nil "pb-b@~A" (subseq new 0 6)) msg))
                     "~S does not name the new library" msg)))
    ;; Each server plays old 0.5 + new 0.25 on channel 0, for one block.
    (loop for s in servers
          for wav in wavs
          for frames = (ac:server-block-size s)
          do (is eq t (ac:await (ac:send-command s :render frames (uiop:native-namestring wav) :f64)
                                :timeout 10))
             (let ((samples (read-wav-f64 wav)))
               (is = 0.75d0 (aref samples 0))
               (is = 0.75d0 (aref samples (* 2 (1- frames))))))))

(define-test propagate-two-block-sizes
  ;; Two servers at different block sizes, each with both dependents
  ;; loaded: the propagation builds one batch per block size before the
  ;; switch (no build once the new ugen is installed, so none at LOAD
  ;; time), then sends each server one LOAD of its own block size's
  ;; library. Old nodes keep their libraries; new nodes use the new ones.
  (let* ((cache (merge-pathnames (format nil "build/test-lisp-propagate-bs-~D/"
                                         (cffi:foreign-funcall "getpid" :int))
                                 (ac:repository-root)))
         (ac:*synthdef-cache-directory* cache)
         (wavs (list (scratch-wav "propagate-bs-64") (scratch-wav "propagate-bs-128"))))
    (unwind-protect
         (progn
           (eval '(ac:defugen pb-inner ((x)) (* 0.5d0 x)))
           (ac:defsynth pb-b ((level 1d0)) (out 0 (pb-inner level)))
           (ac:defsynth pb-c ((level 1d0)) (out 1 (pb-inner level)))
           (let ((s64 (ac:boot :driver :null :block-size 64)))
             (unwind-protect
                  (let ((s128 (ac:boot :driver :null :block-size 128)))
                    (unwind-protect
                         (let* ((old (loop for s in (list s64 s128)
                                           collect (cons s (loop for n in '(pb-b pb-c)
                                                                 collect (list n
                                                                               (ac:synthdef-hash n (ac:server-block-size s))
                                                                               (ac:play n :server s))))))
                                (builds (ac::odin-build-count))
                                (commands (list (ac::server-next-id s64) (ac::server-next-id s128)))
                                (built-after-switch '())
                                (warnings '()))
                           (dolist (n '(pb-b pb-c))
                             (isnt string= (ac:synthdef-hash n 64) (ac:synthdef-hash n 128)))
                           ;; Not part of the hash; called for every build.
                           (let ((ac::*build-flags-hook*
                                   (lambda (name)
                                     (when (equal '((* 0.25d0 x))
                                                  (ac::ugen-body (ac::find-ugen 'pb-inner)))
                                       (push name built-after-switch))
                                     nil)))
                             (handler-bind ((ac:propagation-load-failed
                                              (lambda (w) (push w warnings) (muffle-warning w))))
                               (eval '(ac:defugen pb-inner ((x)) (* 0.25d0 x)))))
                           (check-two-block-size-propagation old builds commands
                                                             built-after-switch warnings wavs))
                      (ac:quit s128)))
               (ac:quit s64))))
      (remhash "PB-INNER" ac::*ugens*)
      (remhash 'pb-b ac::*synthdefs*)
      (remhash 'pb-c ac::*synthdefs*)
      (dolist (wav wavs) (uiop:delete-file-if-exists wav))
      (uiop:delete-directory-tree cache :validate t :if-does-not-exist :ignore))))

;;; PLAY's fast path (spec, compiler step 8): a play that needs no build
;;; does no file-system, hashing or ASDF work. The synthdef version's hash
;;; for each block size is remembered, valid while the build environment
;;; snapshot it was computed under is the current one.

(defmacro with-play-scratch ((cache name) &body body)
  "BODY with *SYNTHDEF-CACHE-DIRECTORY* bound to the fresh directory CACHE
(build/test-lisp-NAME-<pid>/), deleted afterwards."
  `(let* ((,cache (merge-pathnames (format nil "build/test-lisp-~A-~D/" ,name
                                           (cffi:foreign-funcall "getpid" :int))
                                   (ac:repository-root)))
          (ac:*synthdef-cache-directory* ,cache))
     (unwind-protect (progn ,@body)
       (uiop:delete-directory-tree ,cache :validate t :if-does-not-exist :ignore))))

(defun percentile (sorted p)
  "The P-th percentile (0 < P <= 1) of the sorted vector SORTED, nearest rank."
  (aref sorted (max 0 (1- (ceiling (* p (length sorted)))))))

(defun render-position (server)
  "The null SERVER's render position, in samples."
  (bt2:with-lock-held ((ac::server-timing-lock server))
    (getf (ac::%ac-timing (ac::server-handle server)) :sample-time)))

(defun clock-resolution-ns ()
  "The smallest nonzero step seen between successive readings of the
client's monotonic clock (ac_host_now_ns), in ns."
  (loop with last = (ac::%ac-host-now-ns)
        with best = nil
        repeat 100000
        do (let ((now (ac::%ac-host-now-ns)))
             (when (and (> now last) (or (null best) (< (- now last) best)))
               (setf best (- now last)))
             (setf last now))
        finally (return best)))

(defun play-cost-pairs (server wav &key timed (pairs 2000) (segment 500))
  "Plays and frees PAIRS nodes of TEST-TONE on the null SERVER, in segments
of SEGMENT pairs, timing each pair on its own. TIMED NIL sends both with
:AT NIL; TIMED true sends them as the pattern player does, at times in
seconds (double-floats) ahead of the render position, the free 10 us after
the play. Each segment ends awaiting its last reply; the engine then
renders past it, so it forgets the freed nodes (outside the measurement).
Returns the per-pair times in ns (a vector) and the bytes consed per pair."
  (let ((args '(:freq 440d0 :amp 0.1d0))
        (sample-rate (ac:server-sample-rate server))
        (times (make-array pairs :element-type '(unsigned-byte 64)))
        (at (make-array (* 2 segment)))
        (bytes 0))
    (loop for start from 0 below pairs by segment
          for n = (min segment (- pairs start))
          do (let ((base (+ (render-position server) (* 2 (ac:server-block-size server)))))
               ;; The times, boxed, before the measurement: a pair every 20 us.
               (dotimes (k n)
                 (let ((seconds (/ (+ base (* k 0.96d0)) sample-rate)))
                   (setf (aref at (* 2 k)) seconds
                         (aref at (1+ (* 2 k))) (+ seconds 1d-5))))
               (let ((before (sb-ext:get-bytes-consed))
                     (last nil))
                 (dotimes (k n)
                   (let ((t0 (ac::%ac-host-now-ns)))
                     (setf last
                           (if timed
                               (ac:free (ac:play 'test-tone :args args :server server
                                                            :at (aref at (* 2 k)))
                                        :server server :at (aref at (1+ (* 2 k))))
                               (ac:free (ac:play 'test-tone :args args :server server)
                                        :server server)))
                     (setf (aref times (+ start k)) (- (ac::%ac-host-now-ns) t0))))
                 ;; Every reply of the segment handled (they arrive in order).
                 (ac:await last :timeout 10)
                 (incf bytes (- (sb-ext:get-bytes-consed) before)))
               (ac:await (ac:send-command server :render
                                          (+ base (ceiling (* n 0.96d0))
                                             (* 2 (ac:server-block-size server)))
                                          (uiop:native-namestring wav) :f64)
                         :timeout 10)))
    (values times (/ bytes (float pairs 1d0)))))

(define-test play-cost-benchmark
  ;; 2000 PLAY + FREE pairs of an already loaded synthdef, each pair timed
  ;; on its own with the client's monotonic clock, after 100 warm-up pairs:
  ;; untimed (:AT NIL), then timed as the pattern player sends them (both at
  ;; a time in seconds). The median is asserted locally (reported only under
  ;; CI); p99 and the maximum are reported. Bytes consed per pair are
  ;; asserted everywhere. The clock's resolution is printed with them (on
  ;; macOS the figures come in whole microseconds).
  (define-test-tone)
  (with-play-scratch (cache "play-cost")
    (let ((wav (scratch-wav "play-cost")))
      (unwind-protect
           (with-null-server (s)
             (play-cost-pairs s wav :pairs 100 :segment 100)
             (play-cost-pairs s wav :pairs 100 :segment 100 :timed t)
             (format t "~&play-cost-benchmark: clock resolution ~D ns~%" (clock-resolution-ns))
             (dolist (timed '(nil t))
               (multiple-value-bind (times bytes-per-pair) (play-cost-pairs s wav :timed timed)
                 (let* ((pairs (length times))
                        (sorted (sort (copy-seq times) #'<))
                        (median-us (/ (percentile sorted 1/2) 1000d0))
                        (p99-us (/ (percentile sorted 99/100) 1000d0))
                        (max-us (/ (aref sorted (1- pairs)) 1000d0))
                        (label (if timed "timed" "untimed")))
                   (format t "~&play-cost-benchmark: ~A play + free pair: median ~,1F us, p99 ~,1F us, ~
max ~,1F us, ~,1F bytes consed~%"
                           label median-us p99-us max-us bytes-per-pair)
                   (if (uiop:getenv "CI")
                       (format t "~&play-cost-benchmark: the median is not asserted on CI~%")
                       (true (< median-us 50) "~A: median ~,1F us per pair" label median-us))
                   (true (< bytes-per-pair 2048) "~A: ~,1F bytes consed per pair"
                         label bytes-per-pair)))))
        (uiop:delete-file-if-exists wav)))))

(define-test play-no-environment-reads
  ;; 100 plays of a loaded synthdef read nothing of the build environment.
  (define-test-tone)
  (with-play-scratch (cache "play-no-reads")
    (with-null-server (s)
      (ac:free (ac:play 'test-tone :server s) :server s)
      (let ((reads 0))
        (let ((ac::*build-environment-read-hook* (lambda () (incf reads))))
          (dotimes (i 100)
            (ac:free (ac:play 'test-tone :server s) :server s)))
        (is = 0 reads "~D environment reads" reads)))))

;;; The client's node table (spec, Nodes, Lifecycle): each node PLAY
;;; started is remembered with its free time, the earliest time a FREE of it
;;; is scheduled for. SET-PARAM at or after it, or once it has passed, is
;;; refused with UNKNOWN-NODE; FREE then does nothing and returns NIL. Entries
;;; are dropped once their free time has passed, so the table stays bounded.

(defmacro with-node-table-server ((var wav) &body body)
  "BODY with VAR a null server with TEST-TONE loaded, and WAV a scratch WAV
path for :RENDER (deleted afterwards)."
  `(progn
     (define-test-tone)
     (with-play-scratch (cache "node-table")
       (let ((,wav (scratch-wav "node-table")))
         (unwind-protect
              (with-null-server (,var)
                (ac:free (ac:play 'test-tone :server ,var) :server ,var)
                ,@body)
           (uiop:delete-file-if-exists ,wav))))))

(defun render-to (server position wav)
  "Renders the null SERVER up to the absolute frame POSITION."
  (ac:await (ac:send-command server :render position (uiop:native-namestring wav) :f64)
            :timeout 10)
  (is = position (render-position server)))

(defmacro sends ((server count) &body body)
  "BODY's values, checking that it sent COUNT commands on SERVER."
  (let ((before (gensym)) (values (gensym)))
    `(let* ((,before (ac::server-next-id ,server))
            (,values (multiple-value-list (progn ,@body))))
       (is = ,count (- (ac::server-next-id ,server) ,before) "commands sent")
       (values-list ,values))))

(defun node-table-count (server)
  (hash-table-count (ac::server-node-synthdefs server)))

(define-test node-table-set-param-before-free-time
  (with-node-table-server (s wav)
    (let ((node (ac:play 'test-tone :server s :at (ac:samples 1000))))
      (true (sends (s 1) (ac:free node :server s :at (ac:samples 2000))))
      ;; Before the free time, by samples and by seconds: sent.
      (true (sends (s 1) (ac:set-param node :freq 330 :server s :at (ac:samples 1999))))
      (true (sends (s 1) (ac:set-param node :freq 330 :server s :at (/ 1999.5d0 48000))))
      ;; NIL is now (0), before the free time.
      (true (sends (s 1) (ac:set-param node :freq 330 :server s)))
      (render-to s 1024 wav)
      (true (sends (s 1) (ac:set-param node :freq 330 :server s :at (ac:samples 1500)))))))

(define-test node-table-set-param-at-or-after-free-time
  (with-node-table-server (s wav)
    (let ((node (ac:play 'test-tone :server s :at (ac:samples 1000))))
      (ac:free node :server s :at (ac:samples 2000))
      (dolist (at (list (ac:samples 2000) (ac:samples 2001) (/ 2000 48000)
                        (ac:samples 4000) 1))
        (let ((c (sends (s 0)
                   (handler-case (progn (ac:set-param node :freq 330 :server s :at at) nil)
                     (ac:unknown-node (c) c)))))
          (true c "set-param at ~S was not refused" at)
          (when c
            (is eql node (ac:unknown-node-node c))
            (is eq s (ac:unknown-node-server c)))))
      ;; Times compare exactly: the double nearest 2000/48000 is just below
      ;; it (it is sent as sample 1999, frac 0.99...), so it is before the
      ;; free time. Still in the table: its free time has not passed.
      (true (< (rational (/ 2000 48000d0)) 2000/48000))
      (true (sends (s 1) (ac:set-param node :freq 330 :server s :at (/ 2000 48000d0))))
      (true (sends (s 1) (ac:set-param node :freq 330 :server s :at (ac:samples 1999)))))))

(define-test node-table-untimed-free
  (with-node-table-server (s wav)
    (let ((node (ac:play 'test-tone :server s)))
      (true (sends (s 1) (ac:free node :server s)))
      (sends (s 0) (fail (ac:set-param node :freq 330 :server s) 'ac:unknown-node))
      (sends (s 0) (fail (ac:set-param node :freq 330 :server s :at 10) 'ac:unknown-node))
      ;; Its free time (now) has passed: a second free does nothing.
      (is eq nil (sends (s 0) (ac:free node :server s)))
      (is eq nil (sends (s 0) (ac:free node :server s :at (ac:samples 0)))))))

(define-test node-table-two-frees
  (with-node-table-server (s wav)
    (let ((node (ac:play 'test-tone :server s :at (ac:samples 100))))
      (true (sends (s 1) (ac:free node :server s :at (ac:samples 3000))))
      (true (sends (s 1) (ac:set-param node :freq 330 :server s :at (ac:samples 2500))))
      ;; An earlier free is sent and becomes the free time.
      (true (sends (s 1) (ac:free node :server s :at (ac:samples 2000))))
      (sends (s 0) (fail (ac:set-param node :freq 330 :server s :at (ac:samples 2500))
                       'ac:unknown-node))
      (true (sends (s 1) (ac:set-param node :freq 330 :server s :at (ac:samples 1999))))
      ;; A free at or after the free time does nothing.
      (is eq nil (sends (s 0) (ac:free node :server s :at (ac:samples 2000))))
      (is eq nil (sends (s 0) (ac:free node :server s :at (/ 2000 48000))))
      (is eq nil (sends (s 0) (ac:free node :server s :at (ac:samples 3000))))
      ;; The stale heap entry (3000) does not drop the node early, nor
      ;; outlive the node.
      (render-to s 1984 wav)
      (true (sends (s 1) (ac:set-param node :freq 330 :server s :at (ac:samples 1999))))
      (render-to s 2048 wav)
      (sends (s 0) (fail (ac:set-param node :freq 330 :server s :at (ac:samples 1999))
                       'ac:unknown-node))
      (render-to s 3008 wav)
      (is eq nil (sends (s 0) (ac:free node :server s)))
      (is = 0 (node-table-count s))
      (is = 0 (ac::server-free-heap-size s)))))

(define-test node-table-after-free-time-passed
  (with-node-table-server (s wav)
    (let ((node (ac:play 'test-tone :server s :at (ac:samples 100))))
      (ac:free node :server s :at (ac:samples 1024))
      (render-to s 960 wav)
      (true (sends (s 1) (ac:set-param node :freq 330 :server s :at (ac:samples 500))))
      ;; At the free time it has passed: refused, though scheduled earlier.
      (render-to s 1024 wav)
      (sends (s 0) (fail (ac:set-param node :freq 330 :server s :at (ac:samples 500))
                       'ac:unknown-node))
      (is = 0 (node-table-count s))
      ;; FREE does nothing, whenever it is scheduled.
      (is eq nil (sends (s 0) (ac:free node :server s :at (ac:samples 500))))
      (is eq nil (sends (s 0) (ac:free node :server s)))
      (is eq nil (sends (s 0) (ac:free node :server s :at 5))))))

(define-test node-table-never-started
  (with-node-table-server (s wav)
    (let* ((node (ac:play 'test-tone :server s))
           (cid (ac:server-client-id s))
           (counter (ldb (byte 48 0) node)))
      (dolist (bad (list (logior (ash cid 48) (1+ counter)) ; not yet started
                         (ash cid 48)                        ; counter 0
                         (logior (ash (1+ cid) 48) counter)  ; another client's
                         -1 :foo 1.5 nil))
        (let ((c (sends (s 0)
                   (handler-case (progn (ac:set-param bad :freq 330 :server s) nil)
                     (ac:unknown-node (c) c)))))
          (true c "set-param on ~S was not refused" bad)
          (when c
            (is equal bad (ac:unknown-node-node c))
            (is eq s (ac:unknown-node-server c))
            (true (search "never started" (princ-to-string c)))))
        (sends (s 0) (fail (ac:free bad :server s) 'ac:unknown-node))
        (sends (s 0) (fail (ac:free bad :server s :at 10) 'ac:unknown-node)))
      (true (typep (make-condition 'ac:unknown-node :node 1 :server s) 'error)))))

(define-test node-table-bounded
  ;; 100,000 PLAY + timed FREE pairs in rounds of 500 (the engine holds at
  ;; most 1024 nodes): each round schedules its notes ahead of the render
  ;; position, half by (SAMPLES n), half in seconds, each freed 1 sample after
  ;; it starts, then the next round renders past them. The table and the
  ;; free-time heap never hold more than the notes not yet past their free
  ;; time.
  (with-node-table-server (s wav)
    (let* ((rounds 200) (per-round 500)
           ;; A round's notes span 64 + 2 * 500 samples; :RENDER renders
           ;; whole blocks.
           (round-frames 1088)
           (sr 48000)
           (start (get-internal-real-time))
           (max-count 0) (max-heap 0)
           (free-times (make-array per-round))
           (position (render-position s)))
      (flet ((not-passed ()
               (let ((now (* (rational (ac:now s)) sr)))
                 (count-if (lambda (f) (> f now)) free-times))))
        (dotimes (r rounds)
          (when (plusp r)
            (setf position (+ position round-frames))
            (render-to s position wav))
          (let ((base (+ position 64)))
            (dotimes (k per-round)
              (let* ((onset (+ base (* 2 k)))
                     (node (if (evenp k)
                               (ac:play 'test-tone :server s :at (ac:samples onset))
                               (ac:play 'test-tone :server s :at (/ onset sr)))))
                (setf (aref free-times k) (1+ onset))
                (if (evenp k)
                    (ac:free node :server s :at (ac:samples (1+ onset)))
                    (ac:free node :server s :at (/ (1+ onset) sr))))))
          (setf max-count (max max-count (node-table-count s))
                max-heap (max max-heap (ac::server-free-heap-size s))))
        (let ((pending (not-passed))
              (count (node-table-count s))
              (heap (ac::server-free-heap-size s)))
          (format t "~&node-table-bounded: ~D pairs in ~,1F s; at the end ~D entries, ~
heap ~D, ~D notes not past their free time; at most ~D entries, heap ~D~%"
                  (* rounds per-round) (seconds-since start) count heap pending
                  max-count max-heap)
          (true (<= count pending) "~D entries, ~D notes pending" count pending)
          (true (<= heap pending) "heap ~D, ~D notes pending" heap pending)
          (true (<= max-count per-round) "at most ~D entries" max-count)
          (true (<= max-heap per-round) "heap at most ~D" max-heap)
          (true (< (length (ac::server-free-heap-times s)) (* 4 per-round))
                "heap capacity ~D" (length (ac::server-free-heap-times s))))
        ;; Once rendered past, the next call drops them all.
        (render-to s (+ position round-frames) wav)
        (is eq nil (ac:free (logior (ash (ac:server-client-id s) 48) 1) :server s))
        (is = 0 (node-table-count s))
        (is = 0 (ac::server-free-heap-size s))))))

;;; The client time (a NIL time in SET-PARAM and FREE, and the clock the
;;; node table drops entries by) never goes back, relative to itself or, on
;;; a device, to NOW. Offline it stays exact.

(define-test client-time-never-steps-back
  (let* ((sr 48000d0)
         (server (ac::%make-server :sample-rate sr :output-latency 0))
         (timing (list :seq 2 :sample-time 96000 :host-ns 5000000000 :output-latency 0))
         (first-read (ac::client-time-at server timing 5250000000))
         (back (ac::client-time-at server timing (- 5250000000 1000000))))
    (is = (/ (+ 96000 (* 0.25d0 sr)) sr) first-read)
    (is = first-read back)
    ;; NOW returned a later value: the client time is not earlier than it.
    (let ((now (ac::now-at server timing 5260000000)))
      (true (>= (ac::client-time-at server timing 5250000000) now))))
  ;; Offline (host time 0): exact, and not raised to NOW's double.
  (let* ((server (ac::%make-server :sample-rate 48000d0 :output-latency 0))
         (timing (list :seq 2 :sample-time 1024 :host-ns 0 :output-latency 0)))
    (setf (ac::server-last-now server) (/ 1025 48000d0))
    (is eql 1024/48000 (ac::client-time-at server timing 0))
    (setf (ac::server-last-client-time server) 1025/48000)
    (is eql 1025/48000 (ac::client-time-at server timing 0))))

(define-test node-table-untimed-set-param-after-clock-steps-back
  ;; An earlier call saw the client time at 1 s; the raw clock now reads
  ;; earlier (render position 0, standing in for a device's step back). An
  ;; untimed SET-PARAM is at 1 s, so at the free time, and refused.
  (with-node-table-server (s wav)
    (let ((node (ac:play 'test-tone :server s)))
      (true (sends (s 1) (ac:free node :server s :at 1)))
      (true (sends (s 1) (ac:set-param node :freq 330 :server s)))
      (setf (ac::server-last-client-time s) 1)
      (sends (s 0) (fail (ac:set-param node :freq 330 :server s) 'ac:unknown-node))
      (is eq nil (sends (s 0) (ac:free node :server s))))))

(defun process-stopped-p (pid)
  "True when process PID is stopped (state T): from /proc/PID/stat where it
exists (Linux), else from ps (macOS)."
  (let ((stat (format nil "/proc/~D/stat" pid)))
    (if (probe-file stat)
        (let* ((line (uiop:read-file-line stat))
               (state (string-left-trim " " (subseq line (1+ (position #\) line :from-end t))))))
          (and (plusp (length state)) (char= #\T (char state 0))))
        (let ((state (string-trim '(#\Space #\Newline)
                                  (uiop:run-program (list "ps" "-o" "stat=" "-p" (princ-to-string pid))
                                                    :output :string :ignore-error-status t))))
          (and (plusp (length state)) (char= #\T (char state 0)))))))

(defun stop-engine (server)
  "Sends SIGSTOP to SERVER's engine and waits (up to 5 s) until it is really
stopped: kill returns once the signal is sent, and the engine may run on,
draining the command ring, until the signal is delivered. True once it is."
  (let ((pid (uiop:process-info-pid (ac:server-process server))))
    (sb-unix:unix-kill pid sb-unix:sigstop)
    (loop repeat 500
          when (process-stopped-p pid) return t
          do (sleep 0.01))))

(defun fill-command-ring (server)
  "Fills SERVER's command ring (its engine must be stopped) with commands to
an unknown node, sent as SEND-COMMAND does but without waiting: SET_PARAMs,
then FREE_NODEs. A FREE_NODE is shorter than a SET_PARAM, so the room a
SET_PARAM no longer fits in may still hold one; after the FREE_NODEs no
FREE_NODE, nor any longer command (NEW_NODE), fits. Returns their futures.
Gives up after 1,000,000 commands of each kind (the 1 MiB ring holds far
fewer), so a running engine cannot make it loop forever."
  (let ((futures '()))
    (flet ((fill-with (encode)
             (loop repeat 1000000
                   do (let* ((id (incf (ac::server-next-id server)))
                             (octets (funcall encode id))
                             (future (ac::make-future id)))
                        (bt2:with-lock-held ((ac::server-state-lock server))
                          (setf (gethash id (ac::server-pending server)) future))
                        (unless (= 1 (ac::%ac-send (ac::server-handle server) octets))
                          (ac::unregister server id)
                          (return))
                        (push future futures)))))
      (fill-with (lambda (id)
                   (ac::encode-command :set-param id #x0001000000000063 -1 0d0 0 1d0)))
      (fill-with (lambda (id)
                   (ac::encode-command :free-node id #x0001000000000063 -1 0d0))))
    futures))

(define-test node-table-failed-sends
  ;; With the engine stopped and its command ring full, FREE and PLAY signal
  ;; COMMAND-RING-FULL (after 2 s each). A failed FREE puts the free time
  ;; back as it was (or removes it); a failed PLAY leaves nothing behind.
  (with-node-table-server (s wav)
    (let* ((pid (uiop:process-info-pid (ac:server-process s)))
           (a (ac:play 'test-tone :server s :at (ac:samples 100)))
           (b (ac:play 'test-tone :server s :at (ac:samples 100)))
           (count nil)
           (futures '()))
      (true (ac:free a :server s :at (ac:samples 3000)))
      (ac:await (ac:set-param b :freq 330 :server s) :timeout 10)
      (unwind-protect
           (progn
             ;; Fill the ring only once the engine is stopped, so nothing
             ;; drains it; a second pass after a settle must add nothing.
             (unless (stop-engine s)
               (error "The engine did not stop within 5 s."))
             (setf futures (fill-command-ring s))
             (true (plusp (length futures)))
             (sleep 0.02)
             (let ((more (fill-command-ring s)))
               (setf futures (append more futures))
               (is = 0 (length more) "the ring drained after the engine stopped"))
             (fail (ac:free a :server s :at (ac:samples 2000)) 'ac:command-ring-full)
             (fail (ac:free b :server s) 'ac:command-ring-full)
             (setf count (node-table-count s))
             (fail (ac:play 'test-tone :server s :at (ac:samples 100)) 'ac:command-ring-full)
             (is = count (node-table-count s) "a failed PLAY left an entry"))
        (sb-unix:unix-kill pid sb-unix:sigcont))
      ;; Every filler reply, within one 10 s deadline in all.
      (let ((deadline (+ (get-internal-real-time) (* 10 internal-time-units-per-second))))
        (dolist (f futures)
          (handler-case
              (ac:await f :timeout (max 0 (/ (- deadline (get-internal-real-time))
                                             internal-time-units-per-second)))
            (ac:engine-error ()))))
      ;; A: the free time is 3000 again.
      (true (sends (s 1) (ac:set-param a :freq 330 :server s :at (ac:samples 2500))))
      (true (sends (s 1) (ac:free a :server s :at (ac:samples 2000))))
      (sends (s 0) (fail (ac:set-param a :freq 330 :server s :at (ac:samples 2500))
                       'ac:unknown-node))
      ;; B: no free time; the retried FREE is sent.
      (true (sends (s 1) (ac:set-param b :freq 330 :server s)))
      (true (sends (s 1) (ac:free b :server s)))
      (sends (s 0) (fail (ac:set-param b :freq 330 :server s) 'ac:unknown-node))
      ;; The failed PLAY's id was allocated, so FREE of it does nothing.
      (is eq nil (sends (s 0) (ac:free (1+ b) :server s)))
      (is = 0 (ac::server-unmatched-replies s)))))

(define-test node-table-stale-pairs-compacted
  ;; The bad case for stale heap pairs: each note gets a far-future fallback
  ;; FREE (10 s ahead) and then an earlier one, so every fallback pair goes
  ;; stale. The heap is compacted: never more than twice the notes not past
  ;; their free time, plus one.
  (with-node-table-server (s wav)
    (let* ((rounds 40) (per-round 500) (round-frames 1088) (sr 48000)
           (max-heap 0)
           (free-times (make-array per-round))
           (position (render-position s)))
      (dotimes (r rounds)
        (when (plusp r)
          (incf position round-frames)
          (render-to s position wav))
        (let ((base (+ position 64)))
          (dotimes (k per-round)
            (let* ((onset (+ base (* 2 k)))
                   (node (ac:play 'test-tone :server s :at (ac:samples onset))))
              (setf (aref free-times k) (1+ onset))
              (ac:free node :server s :at (+ (/ onset sr) 10))
              (ac:free node :server s :at (/ (1+ onset) sr))
              (setf max-heap (max max-heap (ac::server-free-heap-size s))))))
        (let ((pending (count-if (lambda (f) (> f (* (rational (ac:now s)) sr))) free-times))
              (heap (ac::server-free-heap-size s)))
          (true (<= heap (1+ (* 2 pending))) "round ~D: heap ~D, ~D pending" r heap pending)))
      (format t "~&node-table-stale-pairs-compacted: heap at most ~D~%" max-heap)
      (true (<= max-heap (1+ (* 2 per-round))) "heap at most ~D" max-heap)
      (true (<= (node-table-count s) per-round)))))

(define-test unreadable-environment-warns-once
  ;; Two DEFSYNTHs while the environment cannot be read give one warning.
  ;; Any successful read (here a refresh) clears the list, so the same
  ;; message warns again after it.
  (let ((warnings 0)
        (ac::*build-environment-warned* '()))
    (flet ((counting (thunk)
             (handler-bind ((warning (lambda (w)
                                       (when (search "could not read the build environment"
                                                     (princ-to-string w))
                                         (incf warnings)
                                         (muffle-warning w)))))
               (funcall thunk))))
      (unwind-protect
           (progn
             (let ((ac::*build-environment-read-hook* (lambda () (error "no odin here"))))
               (counting (lambda ()
                           (ac:defsynth warn-once-a ((freq 330d0)) (out 0 (* 0.2d0 (saw freq))))
                           (ac:defsynth warn-once-b ((freq 330d0)) (out 0 (* 0.2d0 (saw freq))))))
               (is = 1 warnings "~D warnings" warnings))
             ;; A different message warns again.
             (let ((ac::*build-environment-read-hook* (lambda () (error "still no odin"))))
               (counting (lambda ()
                           (ac:defsynth warn-once-c ((freq 330d0)) (out 0 (* 0.2d0 (saw freq))))))
               (is = 2 warnings "~D warnings" warnings)
               (is = 2 (length ac::*build-environment-warned*)))
             ;; A successful refresh clears the list; the first message warns again.
             (ac:refresh-build-environment)
             (is = 0 (length ac::*build-environment-warned*))
             (let ((ac::*build-environment-read-hook* (lambda () (error "no odin here"))))
               (counting (lambda ()
                           (ac:defsynth warn-once-a ((freq 330d0)) (out 0 (* 0.2d0 (saw freq))))))
               (is = 3 warnings "~D warnings" warnings)))
        (dolist (name '(warn-once-a warn-once-b warn-once-c))
          (remhash name ac::*synthdefs*))))))

(define-test play-redefinition-reloads
  ;; A new version of a synthdef is loaded by the next PLAY: a redefinition
  ;; at once; a ugen change under :propagate :explicit once PROPAGATE-UGEN
  ;; has run (until then plays keep the version already loaded).
  (with-play-scratch (cache "play-redefine")
    (unwind-protect
         (let ((ac:*profile-overrides* '(:propagate :explicit)))
           (eval '(ac:defugen pr-inner ((x)) (* 0.5d0 x)))
           (ac:defsynth pr-a ((level 1d0)) (out 0 (* level 0.5d0)))
           (ac:defsynth pr-b ((level 1d0)) (out 0 (pr-inner level)))
           (let ((s (ac:boot :driver :null :overrides '(:propagate :explicit))))
             (unwind-protect
                  (flet ((sent (thunk)
                           (let ((commands (ac::server-next-id s)))
                             (funcall thunk)
                             (- (ac::server-next-id s) commands)))
                         (loaded (name) (gethash name (ac::server-def-hashes s))))
                    ;; A redefinition with another body.
                    (ac:play 'pr-a :server s)
                    (let ((old (loaded "pr-a")))
                      (is = 1 (sent (lambda () (ac:play 'pr-a :server s))) "PLAY sent a LOAD")
                      (ac:defsynth pr-a ((level 1d0)) (out 0 (* level 0.25d0)))
                      (is = 2 (sent (lambda () (ac:play 'pr-a :server s))) "PLAY sent no LOAD")
                      (true (and old (loaded "pr-a")))
                      (isnt string= old (loaded "pr-a"))
                      (is string= (ac:synthdef-hash 'pr-a 64) (loaded "pr-a")))
                    ;; A ugen change, not propagated: plays keep the loaded version.
                    (ac:play 'pr-b :server s)
                    (let ((old (loaded "pr-b")))
                      (eval '(ac:defugen pr-inner ((x)) (* 0.25d0 x)))
                      (is = 1 (sent (lambda () (ac:play 'pr-b :server s))) "PLAY sent a LOAD")
                      (is string= old (loaded "pr-b"))
                      ;; PROPAGATE-UGEN loads the new version; PLAY then uses it.
                      (is = 2 (sent (lambda ()
                                      (ac:propagate-ugen 'pr-inner)
                                      (ac:play 'pr-b :server s)))
                          "not one LOAD and one NEW_NODE")
                      (true (loaded "pr-b"))
                      (isnt string= old (loaded "pr-b"))
                      (is string= (ac:synthdef-hash 'pr-b 64) (loaded "pr-b"))
                      (is = 1 (sent (lambda () (ac:play 'pr-b :server s))) "PLAY sent a LOAD")))
               (ac:quit s))))
      (remhash "PR-INNER" ac::*ugens*)
      (remhash 'pr-a ac::*synthdefs*)
      (remhash 'pr-b ac::*synthdefs*))))

(define-test play-flags-change-after-refresh
  ;; A change to the flags file takes effect at REFRESH-BUILD-ENVIRONMENT
  ;; (or the next definition, build or boot), not at the next PLAY.
  (with-play-scratch (cache "play-flags")
    (let ((flags (merge-pathnames "odin-flags-copy" cache)))
      (ensure-directories-exist flags)
      (uiop:copy-file (ac::odin-flags-file) flags)
      (unwind-protect
           (let ((ac::*odin-flags-file* flags))
             (define-test-tone)
             (with-null-server (s)
               (let ((builds (ac::odin-build-count)))
                 (ac:play 'test-tone :server s)
                 (is = 1 (- (ac::odin-build-count) builds))
                 (let ((old (gethash "test-tone" (ac::server-def-hashes s))))
                   (with-open-file (out flags :direction :output :if-exists :append)
                     (format out "~&# a comment~%"))
                   (ac:play 'test-tone :server s)
                   (is = 1 (- (ac::odin-build-count) builds) "PLAY rebuilt")
                   (is string= old (gethash "test-tone" (ac::server-def-hashes s)))
                   (ac:refresh-build-environment)
                   (ac:play 'test-tone :server s)
                   (is = 2 (- (ac::odin-build-count) builds) "no rebuild after the refresh")
                   (true (gethash "test-tone" (ac::server-def-hashes s)))
                   (isnt string= old (gethash "test-tone" (ac::server-def-hashes s)))))))
        ;; The snapshot read under the binding served it only.
        (is equal (ac::odin-flags-file)
            (ac::build-environment-flags-file (ac::current-build-environment)))
        (false (equal flags (ac::build-environment-flags-file (ac::current-build-environment))))))))

(define-test play-build-reads-flags
  ;; A PLAY that has to build (here: the first at a new block size) reads
  ;; the build environment first, so an edited flags file takes effect
  ;; there without REFRESH-BUILD-ENVIRONMENT.
  (with-play-scratch (cache "play-build-flags")
    (let ((flags (merge-pathnames "odin-flags-copy" cache)))
      (ensure-directories-exist flags)
      (uiop:copy-file (ac::odin-flags-file) flags)
      (let ((ac::*odin-flags-file* flags))
        (define-test-tone)
        (let ((s64 (ac:boot :driver :null :block-size 64)))
          (unwind-protect
               (let ((s128 (ac:boot :driver :null :block-size 128)))
                 (unwind-protect
                      (progn
                        (ac:play 'test-tone :server s64)
                        (let ((old-128 (ac:synthdef-hash 'test-tone 128))
                              (builds (ac::odin-build-count))
                              (reads 0))
                          (with-open-file (out flags :direction :output :if-exists :append)
                            (format out "~&# a comment~%"))
                          (let ((ac::*build-environment-read-hook* (lambda () (incf reads))))
                            (ac:play 'test-tone :server s128))
                          (is = 1 reads "~D environment reads" reads)
                          (is = 1 (- (ac::odin-build-count) builds) "not one build")
                          (let ((loaded (gethash "test-tone" (ac::server-def-hashes s128))))
                            (true loaded)
                            (isnt string= old-128 loaded)
                            (is string= (ac:synthdef-hash 'test-tone 128) loaded))))
                   (ac:quit s128)))
            (ac:quit s64)))))))

(define-test odin-version-follows-the-executable
  ;; The Odin version is asked again (one `odin version` run) only when the
  ;; executable changes, at the next read: here a DEFSYNTH. The snapshot
  ;; read while *ODIN-PATH* is bound serves that binding only.
  (with-play-scratch (cache "fake-odin")
    (let ((odin (merge-pathnames "odin" cache))
          (global-version (ac::build-environment-odin-version (ac::current-build-environment))))
      (flet ((write-odin (version)
               (let ((tmp (merge-pathnames "odin-new" cache)))
                 (with-open-file (out tmp :direction :output :if-exists :supersede)
                   (format out "#!/bin/sh~%echo \"~A version ~A\"~%" (uiop:native-namestring odin) version))
                 (uiop:run-program (list "chmod" "+x" (uiop:native-namestring tmp)))
                 (rename-file tmp odin)))
             (runs () (car ac::*odin-version-runs*))
             (version () (ac::build-environment-odin-version (ac::current-build-environment))))
        (ensure-directories-exist odin)
        (write-odin "dev-fake-1")
        (unwind-protect
             (let ((ac:*odin-path* (uiop:native-namestring odin)))
               (let ((before (runs)))
                 (ac:defsynth fake-odin-a () (out 0 0.5d0))
                 (is equal "dev-fake-1" (version))
                 (is = 1 (- (runs) before) "not one odin version run")
                 (ac:defsynth fake-odin-a () (out 0 0.25d0))
                 (is equal "dev-fake-1" (version))
                 (is = 1 (- (runs) before) "odin version ran for an unchanged executable")
                 ;; Upgraded in place (a new file, another size).
                 (write-odin "dev-fake-22")
                 (ac:defsynth fake-odin-a () (out 0 0.125d0))
                 (is equal "dev-fake-22" (version))
                 (is = 2 (- (runs) before) "odin version did not run again")))
          (remhash 'fake-odin-a ac::*synthdefs*))
        ;; Outside the binding: the global snapshot is the real Odin's.
        (is equal global-version (version))
        (isnt equal "dev-fake-22" (version))))))

(define-test play-two-block-sizes-memo
  ;; One synthdef on servers at block sizes 64 and 128: two hashes, both
  ;; remembered, so later plays on either read nothing of the environment.
  (define-test-tone)
  (with-play-scratch (cache "play-two-bs")
    (let ((s64 (ac:boot :driver :null :block-size 64)))
      (unwind-protect
           (let ((s128 (ac:boot :driver :null :block-size 128)))
             (unwind-protect
                  (progn
                    (ac:play 'test-tone :server s64)
                    (ac:play 'test-tone :server s128)
                    (let ((h64 (gethash "test-tone" (ac::server-def-hashes s64)))
                          (h128 (gethash "test-tone" (ac::server-def-hashes s128)))
                          (reads 0))
                      (true (and h64 h128))
                      (isnt string= h64 h128)
                      (is string= (ac:synthdef-hash 'test-tone 64) h64)
                      (is string= (ac:synthdef-hash 'test-tone 128) h128)
                      (let ((ac::*build-environment-read-hook* (lambda () (incf reads))))
                        (dotimes (i 10)
                          (ac:play 'test-tone :server s64)
                          (ac:play 'test-tone :server s128)))
                      (is = 0 reads "~D environment reads" reads)
                      (is string= h64 (gethash "test-tone" (ac::server-def-hashes s64)))
                      (is string= h128 (gethash "test-tone" (ac::server-def-hashes s128)))))
               (ac:quit s128)))
        (ac:quit s64)))))

(define-test refresh-always-asks-odin
  ;; REFRESH-BUILD-ENVIRONMENT runs `odin version` whatever the executable's
  ;; identity says; a DEFSYNTH asks again only when the identity changed.
  ;; Here the fake odin is rewritten in place to the same size with its
  ;; mtime restored, so its identity is unchanged (tried again if a second
  ;; boundary changed its ctime meanwhile).
  (with-play-scratch (cache "refresh-odin")
    (let ((odin (merge-pathnames "odin" cache))
          (ref (merge-pathnames "odin-ref" cache)))
      (flet ((write-odin (version &key in-place)
               (with-open-file (out odin :direction :output
                                         :if-exists (if in-place :overwrite :supersede)
                                         :if-does-not-exist :create)
                 (format out "#!/bin/sh~%echo \"odin version ~A\"~%" version))
               (uiop:run-program (list "chmod" "+x" (uiop:native-namestring odin))))
             (version () (ac::build-environment-odin-version (ac::current-build-environment)))
             (odin-id () (ac::odin-identity (uiop:native-namestring odin))))
        (ensure-directories-exist odin)
        (unwind-protect
             (let ((ac:*odin-path* (uiop:native-namestring odin))
                   (unchanged nil))
               (loop repeat 5 until unchanged
                     do (write-odin "dev-fake-A")
                        (ac:defsynth refresh-odin-a () (out 0 0.5d0))
                        (let ((before (odin-id)))
                          (uiop:run-program (list "cp" "-p" (uiop:native-namestring odin)
                                                  (uiop:native-namestring ref)))
                          (write-odin "dev-fake-B" :in-place t)
                          (uiop:run-program (list "touch" "-r" (uiop:native-namestring ref)
                                                  (uiop:native-namestring odin)))
                          (setf unchanged (equal before (odin-id)))))
               (true unchanged "the fake odin's identity changed every time")
               (when unchanged
                 (ac:defsynth refresh-odin-a () (out 0 0.25d0))
                 (is equal "dev-fake-A" (version) "DEFSYNTH asked an unchanged odin again")
                 (is equal "dev-fake-B" (getf (ac:refresh-build-environment) :odin-version))
                 (is equal "dev-fake-B" (version))))
          (remhash 'refresh-odin-a ac::*synthdefs*))))))

;;; Rate-limited late printing

(defclass locked-line-stream (sb-gray:fundamental-character-output-stream)
  ((lock :initform (bt2:make-lock :name "line stream"))
   (first-write :initform nil)          ; internal real time of the first character
   (line-ends :initform '())            ; internal real times of each newline, newest first
   (chars :initform (make-array 0 :element-type 'character :adjustable t :fill-pointer t)))
  (:documentation "A character stream that several threads may write and read."))

(defmethod sb-gray:stream-write-char ((s locked-line-stream) char)
  (bt2:with-lock-held ((slot-value s 'lock))
    (unless (slot-value s 'first-write) (setf (slot-value s 'first-write) (get-internal-real-time)))
    (when (char= char #\Newline) (push (get-internal-real-time) (slot-value s 'line-ends)))
    (vector-push-extend char (slot-value s 'chars)))
  char)

(defmethod sb-gray:stream-line-column ((s locked-line-stream))
  (bt2:with-lock-held ((slot-value s 'lock))
    (let ((chars (slot-value s 'chars)))
      (if (or (zerop (length chars)) (char= (aref chars (1- (length chars))) #\Newline)) 0 1))))

(defun stream-lines (s)
  "The lines written to the locked-line-stream S so far."
  (bt2:with-lock-held ((slot-value s 'lock))
    (uiop:split-string (coerce (slot-value s 'chars) 'string) :separator '(#\Newline))))

(defun late-lines (s)
  (remove-if-not (lambda (l) (search "acousma: " l)) (stream-lines s)))

(defclass failing-stream (sb-gray:fundamental-character-output-stream)
  ((attempts :initform 0))
  (:documentation "A stream that signals an error on every write."))

(defmethod sb-gray:stream-write-char ((s failing-stream) char)
  (declare (ignore char))
  (incf (slot-value s 'attempts))
  (error "the stream is closed"))

(defmethod sb-gray:stream-line-column ((s failing-stream)) 0)

(define-test late-printer-rate-limit
  (let* ((out (make-instance 'locked-line-stream))
         (now 0d0)
         (printer (ac::make-late-printer))
         (ac::*late-print-stream* out)
         (ac::*late-clock* (lambda () now)))
    (dotimes (i 10000)
      (setf now (* 0.9d0 (/ i 10000d0)))
      (ac::note-late-event (if (= i 5000) 7.5d0 1.0d0) 3 printer))
    (is equal '("acousma: late by 1.00 ms (node 3)") (late-lines out))
    (setf now 1.1d0)
    (ac::note-late-event 2.0d0 3 printer)
    (let ((lines (late-lines out)))
      (is = 2 (length lines))
      (is equal "acousma: 9999 late events in the last 1.1 s, worst 7.50 ms late" (second lines)))
    ;; The event at 1.1 s is pending in the new window; the periodic flush
    ;; prints it once that window has passed, and not before.
    (setf now 1.5d0)
    (false (ac::flush-late-summary nil printer))
    (setf now 2.2d0)
    (true (ac::flush-late-summary nil printer))
    (is equal "acousma: 1 late event in the last 1.1 s, worst 2.00 ms late" (third (late-lines out)))
    ;; Nothing pending: the next event after the window prints at once.
    (setf now 5d0)
    (ac::note-late-event 4.0d0 9 printer)
    (is equal "acousma: late by 4.00 ms (node 9)" (fourth (late-lines out)))
    ;; A forced flush (QUIT) prints what is pending.
    (setf now 5.1d0)
    (ac::note-late-event 1.0d0 9 printer)
    (true (ac::flush-late-summary t printer))
    (is = 5 (length (late-lines out)))))

(defmacro with-late-capture ((out hook-count) &body body)
  "BODY with the global late print stream OUT (a locked-line-stream), the
default hook wrapped to count notifications in HOOK-COUNT (a place), a fresh
late printer (the receiver thread reads the global values), and everything
restored afterwards."
  (let ((old-hook (gensym "OLD-HOOK")) (old-stream (gensym "OLD-STREAM"))
        (old-printer (gensym "OLD-PRINTER")))
    `(let ((,out (make-instance 'locked-line-stream))
           (,old-hook ac:*notification-hook*)
           (,old-stream ac::*late-print-stream*)
           (,old-printer ac::*late-printer*))
       (setf ac::*late-print-stream* ,out
             ac::*late-printer* (ac::make-late-printer)
             ac:*notification-hook* (lambda (n)
                                      (sb-ext:atomic-incf (car ,hook-count))
                                      (funcall ,old-hook n)))
       (unwind-protect (progn ,@body)
         (setf ac:*notification-hook* ,old-hook
               ac::*late-print-stream* ,old-stream
               ac::*late-printer* ,old-printer)))))

(defun schedule-late-notes (s count)
  "Starts COUNT notes at sample 10 in rounds of at most 500 (the engine's node
limit is 1024) and renders past them, so each starts late; frees them after
each round. :RENDER takes the absolute frame to render up to."
  (let ((wav (scratch-wav "late-burst"))
        (position 1024))
    (unwind-protect
         (progn
           (ac:await (ac:send-command s :render position (namestring wav) :f64) :timeout 10)
           (loop for remaining = count then (- remaining n)
                 while (plusp remaining)
                 for n = (min 500 remaining)
                 do (let ((nodes (loop repeat n collect (ac:play 'test-tone :at (ac:samples 10) :server s))))
                      (incf position 1024)
                      (ac:await (ac:send-command s :render position (namestring wav) :f64) :timeout 10)
                      (dolist (node nodes) (ac:free node :server s)))))
      (uiop:delete-file-if-exists wav))))

(defun wait-until (predicate seconds)
  "True once PREDICATE is, polling for up to SECONDS."
  (let ((deadline (+ (get-internal-real-time) (* seconds internal-time-units-per-second))))
    (loop (when (funcall predicate) (return t))
          (when (> (get-internal-real-time) deadline) (return nil))
          (sleep 0.005))))

(define-test late-printing-end-to-end
  (define-test-tone)
  (with-play-scratch (cache "late-e2e")
    (let ((count (list 0)))
      (with-late-capture (out count)
        (with-null-server (s)
          (let ((start (get-internal-real-time)))
            (schedule-late-notes s 2000)
            (true (wait-until (lambda () (>= (car count) 2000)) 20)
                  "~D of 2000 notifications reached the hook" (car count))
            (let* ((elapsed (/ (- (get-internal-real-time) start) internal-time-units-per-second))
                   (ends (bt2:with-lock-held ((slot-value out 'lock))
                           (reverse (slot-value out 'line-ends))))
                   (second-units internal-time-units-per-second))
              (format t "~&late-printing-end-to-end: ~D lines in ~,2F s~%" (length ends) elapsed)
              ;; The whole run: at most 2 lines, plus 1 for each full second.
              (true (<= (length ends) (+ 2 (floor elapsed)))
                    "~D lines in ~,2F s" (length ends) elapsed)
              ;; No one-second sliding window holds more than 2 lines.
              (true (loop for (a nil c) on ends
                          never (and c (< (- c a) second-units)))
                    "three lines within one second: ~S" ends)))
          (is = 2000 (car count))
          (is = 2000 (getf (ac:engine-status s) :late-events))
          (is = 2000 (getf (ac:engine-status s) :late-notifications-received)))))))

(define-test engine-status-refuses-on-the-receiver-thread
  ;; A hook that asks for the status would wait for a reply that only the
  ;; receiver thread (itself) can deliver: it gets an error at once.
  (define-test-tone)
  (with-play-scratch (cache "status-in-hook")
    (let ((out (make-instance 'locked-line-stream))
          (old-hook ac:*notification-hook*)
          (old-stream ac::*late-print-stream*)
          (old-printer ac::*late-printer*)
          (result nil))
      (setf ac::*late-print-stream* out
            ac::*late-printer* (ac::make-late-printer)
            ac:*notification-hook*
            (lambda (n)
              (when (and (eq (first n) :late) (null result))
                (let ((start (get-internal-real-time)))
                  (setf result
                        (list (handler-case (progn (ac:engine-status) :no-error)
                                (error (e) e))
                              (/ (- (get-internal-real-time) start)
                                 internal-time-units-per-second 1.0)))))))
      (unwind-protect
           (with-null-server (s)
             (schedule-late-notes s 5)
             (true (wait-until (lambda () result) 10) "the hook never ran")
             (true (typep (first result) 'error) "no error: ~S" (first result))
             (true (< (second result) 1.0) "the error took ~,2F s" (second result))
             ;; The receiver is still running: a status round trip from here answers.
             (true (getf (ac:engine-status s) :callbacks)))
        (setf ac:*notification-hook* old-hook
              ac::*late-print-stream* old-stream
              ac::*late-printer* old-printer)))))

(define-test late-summary-without-another-event
  ;; A burst and then silence: the receiver prints the summary on its own,
  ;; with no further event and no QUIT. Timing, so the bound is only
  ;; reported on CI.
  (define-test-tone)
  (with-play-scratch (cache "late-silence")
    (let ((count (list 0)))
      (with-late-capture (out count)
        (with-null-server (s)
          (schedule-late-notes s 50)
          (let* ((seen (wait-until (lambda () (and (rest (bt2:with-lock-held ((slot-value out 'lock))
                                                              (slot-value out 'line-ends)))
                                              (find-if (lambda (l) (search "late events in the last" l))
                                                       (late-lines out))))
                                   5))
                 (t0 (slot-value out 'first-write))
                 (seen-first (and t0 t))
                 (ends (bt2:with-lock-held ((slot-value out 'lock)) (reverse (slot-value out 'line-ends))))
                 (took (if (second ends) (/ (- (second ends) t0) internal-time-units-per-second 1.0) 99)))
            (true seen-first "no late line appeared")
            (format t "~&late-summary-without-another-event: summary ~,2F s after the first line~%" took)
            (true seen "no summary line appeared")
            (if (uiop:getenv "CI")
                (format t "~&late-summary-without-another-event: the 1.5 s bound is not asserted on CI~%")
                (true (<= took 1.5) "the summary took ~,2F s" took))))))))

(define-test late-print-failure-is-contained
  ;; A stream that signals on write must not stop the receiver or the
  ;; server's QUIT, and a failed summary is dropped, not retried.
  (define-test-tone)
  (with-play-scratch (cache "late-print-fail")
    (let ((count (list 0))
          (s (ac:boot :driver :null))
          (old-hook ac:*notification-hook*)
          (old-stream ac::*late-print-stream*)
          (old-printer ac::*late-printer*)
          (failing (make-instance 'failing-stream)))
      (unwind-protect
           (progn
             (setf ac::*late-printer* (ac::make-late-printer)
                   ac::*late-print-stream* failing
                   ac:*notification-hook* (lambda (n)
                                            (sb-ext:atomic-incf (car count))
                                            (funcall old-hook n)))
             ;; A pending summary whose window has passed, printed by the receiver.
             (let ((printer ac::*late-printer*))
               (setf (ac::late-printer-window-start printer) (- (funcall ac::*late-clock*) 5d0)
                     (ac::late-printer-pending printer) 3
                     (ac::late-printer-worst-ms printer) 1d0))
             (true (wait-until (lambda () (zerop (ac::late-printer-pending ac::*late-printer*))) 3)
                   "the receiver did not try the summary")
             (true (plusp (slot-value failing 'attempts)))
             ;; The receiver is still running: a STATUS round trip answers.
             (true (getf (ac:engine-status s) :callbacks))
             (let ((attempts (slot-value failing 'attempts)))
               (sleep 0.3)
               (is = attempts (slot-value failing 'attempts) "the failed summary was retried"))
             ;; So is a later late event (the hook fails, the receiver goes on).
             (schedule-late-notes s 5)
             (true (wait-until (lambda () (>= (car count) 5)) 10))
             (true (getf (ac:engine-status s) :callbacks))
             (setf (ac::late-printer-pending ac::*late-printer*) 2
                   ;; The window starts 60 s from now, so the receiver's own flush can
                   ;; never print: only QUIT's forced flush can.
                   (ac::late-printer-window-start ac::*late-printer*) (+ (funcall ac::*late-clock*) 60d0)))
        (setf ac:*notification-hook* old-hook))
      (unwind-protect
           (let ((attempts (slot-value failing 'attempts)))
             (ac:quit s)
             (false (eq ac:*server* s) "QUIT left *SERVER* set")
             ;; Only QUIT's forced flush can have tried the summary.
             (true (> (slot-value failing 'attempts) attempts) "no write was attempted")
             (is = 0 (ac::late-printer-pending ac::*late-printer*)))
        (setf ac::*late-print-stream* old-stream
              ac::*late-printer* old-printer)
        (ac:quit s)))))
