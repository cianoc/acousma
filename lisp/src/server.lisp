(in-package #:acousma)

;;;; Server lifecycle: launch the engine process, attach to its shared region
;;;; through the client library, send commands, and resolve their futures
;;;; from a receiver thread.
;;;;
;;;; Threads and locks (the client library allows one sender and one receiver
;;;; at a time, concurrently):
;;;; - Senders (any Lisp thread) are serialised by SEND-LOCK, which also
;;;;   guards the handle: it is detached only while SEND-LOCK is held.
;;;; - The receiver thread is the only caller of ac_recv. It drains replies
;;;;   independently of sending, as the engine stops draining commands while
;;;;   its reply ring is full.
;;;; - STATE-LOCK guards the pending-future table and the alive/released
;;;;   flags. It is never held while taking SEND-LOCK.
;;;; - The engine's stderr is copied line by line to the *ERROR-OUTPUT* of the
;;;;   thread that called BOOT by a drain thread, so the pipe never fills.

(define-condition engine-error (error)
  ((kind :initarg :kind :reader engine-error-kind)
   (node-id :initarg :node-id :initform 0 :reader engine-error-node-id)
   (message :initarg :message :initform "" :reader engine-error-message))
  (:report (lambda (c s)
             (format s "Acousma engine error ~S~:[~; (node ~:*~D)~]: ~A"
                     (engine-error-kind c)
                     (let ((n (engine-error-node-id c))) (and n (plusp n) n))
                     (engine-error-message c)))))

(define-condition engine-gone (error)
  ((pid :initarg :pid :initform nil :reader engine-gone-pid))
  (:report (lambda (c s)
             (format s "The Acousma engine~@[ (pid ~D)~] is gone." (engine-gone-pid c)))))

(define-condition command-ring-full (error)
  ((seconds :initarg :seconds :reader command-ring-full-seconds))
  (:report (lambda (c s)
             (format s "The Acousma command ring stayed full for ~A s." (command-ring-full-seconds c)))))

(define-condition engine-start-failed (error)
  ((message :initarg :message :reader engine-start-failed-message)
   (exit-code :initarg :exit-code :initform nil :reader engine-start-failed-exit-code)
   (stderr :initarg :stderr :initform nil :reader engine-start-failed-stderr))
  (:report (lambda (c s)
             (format s "The Acousma engine did not start: ~A~@[ (exit code ~D)~]~@[~%engine stderr:~%~A~]"
                     (engine-start-failed-message c)
                     (engine-start-failed-exit-code c)
                     (engine-start-failed-stderr c)))))

(defvar *server* nil "The server BOOT started last (NIL after QUIT).")

(defvar *servers* '()
  "Every server BOOT started that has not shut down, newest first; guarded by
*SERVERS-LOCK*. Propagation (propagate.lisp) loads changed synthdefs on each.")

(defvar *servers-lock* (bt2:make-lock :name "acousma servers"))

(defun live-servers ()
  "The servers of *SERVERS* that are alive."
  (remove-if-not #'server-alive-p (bt2:with-lock-held (*servers-lock*) (copy-list *servers*))))

(defvar *late-print-stream* nil
  "The stream the default notification hook prints :late lines to (the first
line, and the summaries); NIL means the global value of *ERROR-OUTPUT*. Other
notifications always go to *ERROR-OUTPUT*. The hook runs on the receiver
thread, so a test that captures the output sets the global value rather than
binding it.")

(defvar *late-clock*
  (lambda () (/ (%ac-host-now-ns) 1d9))
  "A function of no arguments that returns the time in seconds as a double
float, monotonic. The late printer reads it; tests replace it.")

(defconstant +late-window-seconds+ 1)

(defstruct (late-printer (:constructor make-late-printer ()))
  "The default hook's rate limiter for :late lines. Guarded by LOCK, which
nothing else takes and which is never held while writing."
  (lock (bt2:make-lock :name "acousma late printer"))
  (window-start nil)                    ; when the current one-second window opened
  (pending 0 :type fixnum)              ; late events since the last printed line
  (worst-ms 0d0 :type double-float))

(defvar *late-printer* (make-late-printer)
  "The late printer shared by every server in the process. Lines from different
servers' receivers can be printed out of order.")

(defun write-late-line (line)
  "Writes LINE, a string, as an acousma line to the late print stream. Call
without the printer's lock held."
  (let ((stream (or *late-print-stream* *error-output*)))
    (format stream "~&acousma: ~A~%" line)
    (force-output stream)))

(defun take-late-summary (printer now)
  "The pending summary as a string, after resetting the printer's pending
state and opening a new window at NOW. The state is reset before anything is
written, so a failed write drops the summary instead of retrying it. Call with
the printer's lock held."
  (prog1 (format nil "~D late event~:P in the last ~,1F s, worst ~,2F ms late"
                 (late-printer-pending printer)
                 (- now (late-printer-window-start printer))
                 (late-printer-worst-ms printer))
    (setf (late-printer-window-start printer) now
          (late-printer-pending printer) 0
          (late-printer-worst-ms printer) 0d0)))

(defun note-late-event (ms node-id &optional (printer *late-printer*))
  "Records one late event of MS milliseconds on NODE-ID. The first event after
a quiet second prints at once and opens a one-second window; later events in
the window are only counted. An event that arrives after the window has passed
with events pending first prints their summary line, and is then counted in
the new window. The lines are written after the printer's lock is released."
  (let ((lines '()))
    (bt2:with-lock-held ((late-printer-lock printer))
      (let* ((now (funcall *late-clock*))
             (start (late-printer-window-start printer))
             (expired (and start (>= now (+ start +late-window-seconds+)))))
        (when (and expired (plusp (late-printer-pending printer)))
          (push (take-late-summary printer now) lines)
          (setf expired nil))
        (if (or (null start) expired)
            (progn (push (format nil "late by ~,2F ms (node ~D)" ms node-id) lines)
                   (setf (late-printer-window-start printer) now))
            (progn (incf (late-printer-pending printer))
                   (setf (late-printer-worst-ms printer)
                         (max (late-printer-worst-ms printer) (coerce ms 'double-float)))))))
    (mapc #'write-late-line (nreverse lines))
    nil))

(defun flush-late-summary (&optional force (printer *late-printer*))
  "Prints the pending summary if its window has passed (or at once when FORCE
is true). The receiver calls it on each wake-up, and QUIT with FORCE, so no
count is lost. Returns true if it printed. A failed write signals the error
after the pending state has been reset."
  (when (plusp (late-printer-pending printer)) ; unlocked peek; rechecked below
    (let ((line (bt2:with-lock-held ((late-printer-lock printer))
                  (let ((now (funcall *late-clock*)))
                    (when (and (plusp (late-printer-pending printer))
                               (or force (>= now (+ (late-printer-window-start printer)
                                                    +late-window-seconds+))))
                      (take-late-summary printer now))))))
      (when line
        (write-late-line line)
        t))))

(defun flush-late-summary-safely (server &optional force)
  "FLUSH-LATE-SUMMARY, with a failure logged on SERVER as NOTIFY logs a hook
failure instead of signalled. For the receiver thread and QUIT."
  (handler-case (flush-late-summary force)
    (error (e) (log-message server "printing the late summary failed: ~A" e))))

(defun default-notification-hook (notification)
  "The default value of *NOTIFICATION-HOOK*. A :late notification prints the
first line at once, \"acousma: late by X ms (node N)\", then at most one line
per second: \"acousma: K late events in the last T s, worst X ms late\". The
receiver prints a pending summary when its second has passed, and QUIT prints
it too. (ENGINE-STATUS) gives the exact count. The limit, the summary and
QUIT's flush apply across all servers in the process, not to each server.
Anything else is printed as is.

Example, after BOOT, when no late line was printed in the last second:
  (funcall #'default-notification-hook '(:late :node-id 3 :late-ms 2.5))
prints acousma: late by 2.50 ms (node 3)"
  (if (eq (first notification) :late)
      (note-late-event (getf (rest notification) :late-ms 0) (getf (rest notification) :node-id))
      (progn
        (format *error-output* "~&acousma: ~S~%" notification)
        (force-output *error-output*))))

(defvar *notification-hook* #'default-notification-hook
  "A function of one plist, called on the receiver thread for each
notification: (:late :node-id n :late-by k :late-ms m) (K in frames, M in
milliseconds), or (:error :kind k :node-id n
:message m) for an ERROR that answers no request. It must not define ugens
or synthdefs (DEFUGEN, DEFSYNTH, PROPAGATE-UGEN): a propagation awaits its
LOAD replies on this thread while holding the lock definitions take (see
*DEFINITION-LOCK*). An error it signals is logged and the notification is
dropped.

It must not wait for an engine reply, because only the receiver thread
delivers replies: not ENGINE-STATUS (which signals an error at once when called
here), and not a PLAY that has to load a synthdef.

Example: (setf *notification-hook*
               (lambda (n) (when (eq (first n) :late) (push n my-late-events))))
sees every late notification, with no rate limit.")

(defconstant +recv-timeout-ms+ 50)
(defconstant +send-retry-seconds+ 2)
(defconstant +ready-timeout-seconds+ 5)
(defconstant +exit-wait-seconds+ 2)
(defconstant +stderr-tail-lines+ 50)

(defstruct (server (:constructor %make-server))
  "A running (or finished) engine process and the client's connection to it."
  process
  shm-name
  socket-path
  (handle nil)
  (log *error-output*)
  (send-lock (bt2:make-lock :name "acousma send"))
  ;; Guards the handle for NOW's timing reads, so NOW never waits behind a
  ;; sender. Lock order: send-lock, then timing-lock.
  (timing-lock (bt2:make-lock :name "acousma timing"))
  (last-now nil)                        ; the last value NOW returned (under timing-lock)
  (last-client-time nil)                ; the last value CLIENT-TIME returned (under timing-lock)
  (state-lock (bt2:make-lock :name "acousma state"))
  (pending (make-hash-table))
  (next-id 0 :type (unsigned-byte 64))
  (alive t)
  (released nil)
  (closed nil)
  (stop nil)
  (receiver nil)
  (stderr-thread nil)
  (stderr-tail '())
  (unmatched-replies 0)                 ; replies with no pending future (tests check 0)
  (ring-full-retries 0)                 ; ac_send calls that found the command ring full
  (profile :live)                       ; see profile.lisp
  (profile-overrides '())
  sample-rate
  block-size
  num-outputs
  output-latency
  (device-latency 0)                    ; D, frames (HELLO_OK)
  (callback-period 0)                   ; frames (HELLO_OK)
  ;; :LATE notifications the receiver has received (it alone increments it).
  (late-notifications-received 0 :type sb-ext:word)
  client-id
  ;; Nodes and synthdefs (nodes.lisp): NODES-LOCK guards the counter, the
  ;; node table, the free times and their heap; LOAD-LOCK the name bindings.
  (nodes-lock (bt2:make-lock :name "acousma nodes"))
  (node-counter 0 :type (unsigned-byte 48))
  ;; Node id -> synthdef, for the nodes PLAY started that are not yet past
  ;; their free time.
  (node-synthdefs (make-hash-table))
  ;; Node id -> its free time (seconds, a real), for those of them a FREE
  ;; was sent for.
  (node-free-times (make-hash-table))
  ;; A binary min-heap of (free time, node id) pairs ordered by free time, in
  ;; two parallel vectors (grown by doubling, never shrunk: the capacity
  ;; stays at the peak after a burst): one pair per FREE sent whose time has
  ;; not passed. A pair whose time is no longer its node's free time (an
  ;; earlier FREE replaced it) is stale, skipped when popped; FREE compacts
  ;; the heap when over half its pairs are stale (nodes.lisp).
  (free-heap-times (make-array 64) :type simple-vector)
  (free-heap-nodes (make-array 64) :type simple-vector)
  (free-heap-size 0 :type fixnum)
  (load-lock (bt2:make-lock :name "acousma synthdef loads"))
  ;; Display name -> the hash last sent in a LOAD_SYNTHDEF for it.
  (def-hashes (make-hash-table :test 'equal)))

(defmethod print-object ((s server) stream)
  (print-unreadable-object (s stream :type t :identity t)
    (format stream "~A ~:[dead~;alive~]" (server-shm-name s) (server-alive s))))

(setf (documentation 'server-device-latency 'function)
      "The device latency D of SERVER's engine, in frames at the engine's
sample rate, as reported at HELLO: from the callback's entry until its first
frame is heard. The null driver reports 0 unless SERVER was booted with
:REPORT-LATENCY.

Example: (server-device-latency (boot :driver :null :report-latency 512)) => 512")

(setf (documentation 'server-callback-period 'function)
      "The callback period of SERVER's audio device, in frames at the engine's
sample rate, as reported at HELLO. The null driver reports 0 unless SERVER
was booted with :REPORT-PERIOD. When the device reports no period, the block
size is reported instead (the engine warns at boot); :REPORT-PERIOD :NONE
makes the null driver take that path.

Example: (server-callback-period (boot :driver :null :report-period :none)) => 64

Example: (server-callback-period (boot :driver :null :report-period 256)) => 256")

(defun server-required-lead (&optional (server *server*))
  "The lead an event needs, in frames: SERVER's device latency D plus one
callback period (SERVER-DEVICE-LATENCY plus SERVER-CALLBACK-PERIOD, both from
HELLO). An event sent later than its onset minus this lead is late. Unlike
this function, SERVER-DEVICE-LATENCY and SERVER-CALLBACK-PERIOD take the
server explicitly (they are accessors of SERVER).

Example:
  (boot :driver :null :report-latency 512 :report-period 256)
  (server-required-lead) => 768
  (boot :driver :null :report-period :none)  ; warns; period = block size
  (server-callback-period *server*) => 64"
  (check-type server server)
  (+ (server-device-latency server) (server-callback-period server)))

(defun server-alive-p (server)
  "True while the engine is running and attached."
  (and (server-alive server) t))

(defun log-message (server format-control &rest args)
  (ignore-errors
   (let ((s (server-log server)))
     (format s "~&acousma: ~?~%" format-control args)
     (force-output s))))

(defun server-pid (server)
  (ignore-errors (uiop:process-info-pid (server-process server))))

;;; Shm names

(defvar *shm-counter* 0)
(defvar *shm-counter-lock* (bt2:make-lock :name "acousma shm counter"))

(defun next-shm-name ()
  "A fresh name /acm-<lisp pid>-<counter> (at most 31 characters)."
  (format nil "/acm-~D-~D" (%getpid)
          (bt2:with-lock-held (*shm-counter-lock*) (incf *shm-counter*))))

;;; Releasing the engine's resources

(defun release-engine (server)
  "Called once the engine has exited (or been killed): marks the server dead,
removes the shm name and socket file the engine may have left behind, fails
every pending future with ENGINE-GONE and detaches. Idempotent."
  (let ((pending '()))
    (bt2:with-lock-held ((server-state-lock server))
      (when (server-released server)
        (return-from release-engine nil))
      (setf (server-alive server) nil
            (server-released server) t)
      (maphash (lambda (id f) (declare (ignore id)) (push f pending)) (server-pending server))
      (clrhash (server-pending server)))
    ;; Ruling 15: a killed engine cannot unlink its names; nobody else will.
    (ignore-errors (%shm-unlink (server-shm-name server)))
    (when (server-socket-path server)
      (ignore-errors (uiop:delete-file-if-exists (server-socket-path server))))
    (let ((pid (server-pid server)))
      (dolist (f pending)
        (fail f (make-condition 'engine-gone :pid pid))))
    (bt2:with-lock-held ((server-send-lock server))
      (bt2:with-lock-held ((server-timing-lock server))
        (when (server-handle server)
          (%ac-detach (server-handle server))
          (setf (server-handle server) nil))))
    t))

;;; Sending

(defun unregister (server id)
  (bt2:with-lock-held ((server-state-lock server))
    (remhash id (server-pending server))))

(defun send-command (server type &rest fields)
  "Encodes and sends a command (see ENCODE-COMMAND for TYPE and FIELDS) and
returns its future. While the command ring is full, retries every 1 ms for up
to 2 s, then signals COMMAND-RING-FULL. Signals ENGINE-GONE if the engine is
not running.

The low-level protocol layer: a NEW_NODE or LOAD_SYNTHDEF sent with it
bypasses PLAY's rule (a node never starts on a version the client has not
successfully loaded on that server) and does not update the client's record
of loaded versions (nodes.lisp)."
  (declare (dynamic-extent fields))
  (bt2:with-lock-held ((server-send-lock server))
    (let* ((id (incf (server-next-id server)))
           (octets (apply #'encode-command type id fields))
           (future (make-future id))
           (deadline (+ (get-internal-real-time)
                        (* +send-retry-seconds+ internal-time-units-per-second))))
      ;; Registered before sending: the reply may arrive before ac_send returns.
      (bt2:with-lock-held ((server-state-lock server))
        (unless (server-alive server)
          (error 'engine-gone :pid (server-pid server)))
        (setf (gethash id (server-pending server)) future))
      (loop
        (let ((handle (server-handle server)))
          (unless (and handle (server-alive server))
            (unregister server id)
            (error 'engine-gone :pid (server-pid server)))
          (case (%ac-send handle octets)
            (1 (return future))
            (0 (incf (server-ring-full-retries server))
               (when (> (get-internal-real-time) deadline)
                 (unregister server id)
                 (error 'command-ring-full :seconds +send-retry-seconds+))
               (sleep 0.001))
            (t (unregister server id)
             (error "ac_send failed for request ~D (~D bytes)." id (length octets)))))))))

;;; Receiving

(defun notify (server notification)
  (handler-case (funcall *notification-hook* notification)
    (error (e) (log-message server "notification hook failed on ~S: ~A" notification e))))

(defun handle-reply (server reply)
  (let ((type (getf reply :type))
        (id (getf reply :request-id)))
    (if (eq type :late)
        (progn
          (sb-ext:atomic-incf (server-late-notifications-received server))
          (let ((late-by (getf reply :late-by)))
            (notify server (list :late :node-id (getf reply :node-id) :late-by late-by
                                       :late-ms (/ (* 1000d0 late-by) (server-sample-rate server))))))
        (let ((future (bt2:with-lock-held ((server-state-lock server))
                        (let ((f (gethash id (server-pending server))))
                          (when f (remhash id (server-pending server)))
                          f))))
          (cond
            ((and (null future) (eq type :error) (zerop id))
             (notify server (list :error :kind (getf reply :kind) :node-id (getf reply :node-id)
                                         :message (getf reply :message))))
            ((null future)
             (bt2:with-lock-held ((server-state-lock server))
               (incf (server-unmatched-replies server)))
             (log-message server "reply for no pending request: ~S" reply))
            ((eq type :ok) (fulfil future t))
            ((member type '(:hello-ok :status-ok)) (fulfil future (cddddr reply)))
            ((eq type :error)
             (fail future (make-condition 'engine-error :kind (getf reply :kind)
                                                        :node-id (getf reply :node-id)
                                                        :message (getf reply :message)))))))))

(defun copy-foreign-octets (buffer n)
  (let ((v (make-array n :element-type '(unsigned-byte 8))))
    (dotimes (i n v)
      (setf (aref v i) (cffi:mem-aref buffer :uint8 i)))))

(defun receiver-loop (server)
  "Receives and dispatches replies until SHUTDOWN sets STOP. If it stops for
any other reason (the engine exited, ac_recv rejected its arguments, or an
error), it releases the engine, so every pending future fails with
ENGINE-GONE instead of waiting forever."
  (let* ((capacity (* 128 1024))
         (buffer (cffi:foreign-alloc :uint8 :count capacity)))
    (unwind-protect
         (handler-case
             (loop
               (when (server-stop server) (return))
               (flush-late-summary-safely server)
               (let ((n (%ac-recv (server-handle server) buffer capacity +recv-timeout-ms+)))
                 (cond
                   ((plusp n)
                    (handler-case (handle-reply server (decode-reply (copy-foreign-octets buffer n)))
                      (error (e) (log-message server "dropped a reply: ~A" e))))
                   ((zerop n)
                    (unless (uiop:process-alive-p (server-process server))
                      (return)))
                   ((= n +recv-invalid+)
                    (log-message server "ac_recv rejected its arguments; receiver stopping")
                    (return))
                   (t                   ; -needed: grow; the message stays in the ring
                    (cffi:foreign-free buffer)
                    (setf buffer nil
                          capacity (- n)
                          buffer (cffi:foreign-alloc :uint8 :count capacity))))))
           (serious-condition (e)
             (log-message server "receiver failed: ~A" e)))
      (when buffer (cffi:foreign-free buffer))
      ;; SHUTDOWN joins this thread and then releases; otherwise nobody else
      ;; would. RELEASE-ENGINE is idempotent, and this thread is no longer in
      ;; ac_recv, so detaching here cannot race it.
      (unless (server-stop server)
        (flush-late-summary-safely server t)
        (ignore-errors (release-engine server))))))

;;; Boot

(defun start-stderr-drain (server stream)
  (setf (server-stderr-thread server)
        (bt2:make-thread
         (lambda ()
           (ignore-errors
            (loop for line = (read-line stream nil nil)
                  while line
                  do (bt2:with-lock-held ((server-state-lock server))
                       (push line (server-stderr-tail server))
                       (when (> (length (server-stderr-tail server)) +stderr-tail-lines+)
                         (setf (server-stderr-tail server)
                               (subseq (server-stderr-tail server) 0 +stderr-tail-lines+))))
                     (ignore-errors
                      (write-line line (server-log server))
                      (force-output (server-log server))))))
         :name "acousma engine stderr")))

(defun stderr-text (server)
  (let ((lines (bt2:with-lock-held ((server-state-lock server))
                 (reverse (server-stderr-tail server)))))
    (and lines (format nil "~{~A~^~%~}" lines))))

(defun read-ready-line (server)
  "The engine's READY line, or signals ENGINE-START-FAILED after
+READY-TIMEOUT-SECONDS+ or if stdout closes first."
  (let ((f (make-future))
        (out (uiop:process-info-output (server-process server))))
    (bt2:make-thread
     (lambda ()
       (handler-case
           (let ((line (read-line out nil nil)))
             (if line
                 (fulfil f line)
                 (fail f (make-condition 'engine-start-failed :message "the engine exited before READY"))))
         (error (e) (fail f e))))
     :name "acousma READY reader")
    (handler-case (await f :timeout +ready-timeout-seconds+)
      (future-timeout ()
        (error 'engine-start-failed
               :message (format nil "no READY line within ~D s" +ready-timeout-seconds+))))))

(defun format-number-arg (x)
  (if (integerp x) (princ-to-string x) (format nil "~F" (float x 1d0))))

(defun plusp-length (string)
  (plusp (length string)))

(declaim (ftype function read-build-environment-if-possible)) ; compiler/build.lisp

(defun boot (&key (driver :miniaudio) (sample-rate 48000) (block-size 64) (outputs 2) device
                  (profile :live) (overrides '()) report-latency report-period)
  "Starts an engine process, connects to it and says HELLO. Returns the
server and sets *SERVER*. DRIVER is :MINIAUDIO or :NULL. DEVICE (a string,
:MINIAUDIO only) picks the playback device by a case-insensitive match on its
name: a name equal to DEVICE, else the one name containing it; NIL is the
default device. Signals ENGINE-START-FAILED if the engine does not start
(the engine's message lists the device names when DEVICE matches none, or
several). PROFILE is a key of *SERVER-PROFILES* and OVERRIDES a plist of
that profile's settings (see PROFILE-SETTING); an unknown one is an error
naming the valid ones. Reads the build environment (see
REFRESH-BUILD-ENVIRONMENT).

REPORT-LATENCY and REPORT-PERIOD (frames, from 0 to 2^32 - 1; default NIL,
which is 0) are for the :NULL driver only, for tests: they set the device
latency and callback period the engine reports at HELLO (see
SERVER-DEVICE-LATENCY, SERVER-CALLBACK-PERIOD and SERVER-REQUIRED-LEAD) and
change nothing else. REPORT-PERIOD :NONE acts like a device that reports no
period: the engine reports the block size as the period and warns at boot
that the required lead may be understated. Given with :MINIAUDIO, either is
an error.

Examples:
  (boot :driver :null)                       ; offline engine, for tests
  (boot :device \"BlackHole\")               ; real-time, on that device
  (boot :driver :null :report-latency 512 :report-period 256)
  (server-required-lead) => 768"
  (check-type driver (member :miniaudio :null))
  (check-profile-overrides profile overrides)
  (check-type device (or null (and string (satisfies plusp-length))))
  (check-type report-latency (or null (unsigned-byte 32)))
  (check-type report-period (or null (unsigned-byte 32) (eql :none)))
  (when (and device (not (eq driver :miniaudio)))
    (error "~S ~S needs ~S ~S." :device device :driver :miniaudio))
  (loop for (option value) on (list :report-latency report-latency :report-period report-period) by #'cddr
        when (and value (not (eq driver :null)))
          do (error "~S is for the null driver only (~S ~S); ~S ~S reports the device's own latency and period."
                    option :driver :null :driver driver))
  (load-client-library)
  ;; The build environment (see REFRESH-BUILD-ENVIRONMENT); the engine does
  ;; not need Odin, so a failed read only warns here.
  (read-build-environment-if-possible)
  (let ((engine (uiop:native-namestring (engine-path)))
        (name (next-shm-name)))
    (unless (probe-file engine)
      (error 'engine-start-failed
             :message (format nil "~A not found (run `make engine`, or set ~S)" engine '*engine-path*)))
    (let* ((process (uiop:launch-program
                     (list* engine "--shm" name
                            "--sample-rate" (format-number-arg sample-rate)
                            "--block-size" (format-number-arg block-size)
                            "--outputs" (format-number-arg outputs)
                            "--driver" (string-downcase (symbol-name driver))
                            (append
                             (when device (list "--device" device))
                             (when report-latency (list "--report-latency" (format-number-arg report-latency)))
                             (when report-period
                               (list "--report-period" (if (eq report-period :none)
                                                           "none"
                                                           (format-number-arg report-period))))))
                     :input :stream :output :stream :error-output :stream))
           (server (%make-server :process process :shm-name name :log *error-output*
                                  :profile profile :profile-overrides (copy-list overrides)))
           (ok nil))
      (start-stderr-drain server (uiop:process-info-error-output process))
      (unwind-protect
           (handler-bind
               ((engine-start-failed
                  (lambda (c)
                    ;; Add the exit code and stderr, once the engine is gone.
                    (unless (engine-start-failed-stderr c)
                      (shutdown server)
                      (error 'engine-start-failed
                             :message (engine-start-failed-message c)
                             :exit-code (ignore-errors (uiop:wait-process process))
                             :stderr (or (stderr-text server) "(empty)"))))))
             (let* ((line (read-ready-line server))
                    (words (uiop:split-string line :separator " ")))
               (unless (and (= (length words) 3)
                            (string= (first words) "READY")
                            (string= (second words) name))
                 (error 'engine-start-failed :message (format nil "unexpected first line ~S" line)))
               (setf (server-socket-path server) (third words))
               (let ((handle (%ac-attach name (third words))))
                 (unless handle
                   (error 'engine-start-failed
                          :message (format nil "ac_attach failed for ~A ~A" name (third words))))
                 (setf (server-handle server) handle))
               (setf (server-receiver server)
                     (bt2:make-thread (lambda () (receiver-loop server)) :name "acousma receiver"))
               (let ((hello (await (send-command server :hello +protocol-version+) :timeout 5)))
                 (setf (server-client-id server) (getf hello :client-id)
                       (server-sample-rate server) (getf hello :sample-rate)
                       (server-block-size server) (getf hello :block-size)
                       (server-num-outputs server) (getf hello :num-outputs)
                       (server-output-latency server) (getf hello :output-latency)
                       (server-device-latency server) (getf hello :device-latency)
                       (server-callback-period server) (getf hello :callback-period)))
               (setf ok t)))
        (unless ok
          (shutdown server)))
      (bt2:with-lock-held (*servers-lock*) (push server *servers*))
      (setf *server* server))))

;;; Status

(defun engine-status (&optional (server *server*))
  "Asks SERVER's engine for its status (a STATUS round trip) and returns a
plist of counts, all integers:

  :CALLBACKS            device callbacks with at least one frame
  :LATE-CALLBACKS       callbacks more than 1.5 periods after the previous one
  :LIKELY-UNDERRUNS     times the frames delivered fell behind wall-clock time
                        x the sample rate by more than the device buffer
  :WORST-GAP-NS         the longest time between two callbacks, nanoseconds
  :OVERSIZED-CALLBACKS  callbacks asking for more frames than the engine's
                        block adapter holds (the excess was played as silence)
  :LATE-EVENTS          every late event the engine's RT thread detected,
                        including those whose notification was dropped
  :LATE-NOTIFICATIONS-DROPPED
                        late notifications the engine dropped: those dropped
                        because the RT thread's list of pending late reports
                        was full (the engine's Engine.late_dropped), plus
                        those dropped because the ring from the RT thread to
                        the control thread was full
                        (Control_Rt.late_reports_dropped)
  :LATE-NOTIFICATIONS-RECEIVED
                        :LATE notifications this client has received from
                        SERVER (counted by the receiver, before
                        *NOTIFICATION-HOOK* runs)

The fields are separate relaxed reads of the engine's counters, not one
snapshot: under load they can differ by what happens between the reads.
The first five are the device health estimates (miniaudio reports no
xruns); the null driver has no device and reports 0 for them. Waits up to 5
s for the reply (FUTURE-TIMEOUT); signals ENGINE-GONE if the engine is not
running. Called on SERVER's receiver thread (for example from
*NOTIFICATION-HOOK*) it signals an error at once, since that thread is the one
that would deliver the reply.

Example:
  (engine-status)
  => (:CALLBACKS 0 :LATE-CALLBACKS 0 :LIKELY-UNDERRUNS 0 :WORST-GAP-NS 0
      :OVERSIZED-CALLBACKS 0 :LATE-EVENTS 0 :LATE-NOTIFICATIONS-DROPPED 0
      :LATE-NOTIFICATIONS-RECEIVED 0)"
  (check-type server server)
  (when (eq (bt2:current-thread) (server-receiver server))
    (error "ENGINE-STATUS was called on the receiver thread (from ~
*NOTIFICATION-HOOK*?), which is the thread that delivers its reply; it would ~
only time out. Do not wait for engine replies in a notification hook."))
  (let ((status (await (send-command server :status) :timeout 5)))
    (append status
            (list :late-notifications-received (server-late-notifications-received server)))))

;;; Quit

(defun wait-for-exit (process seconds)
  "True if PROCESS exits within SECONDS."
  (loop with deadline = (+ (get-internal-real-time) (* seconds internal-time-units-per-second))
        do (unless (uiop:process-alive-p process) (return t))
           (when (> (get-internal-real-time) deadline) (return nil))
           (sleep 0.01)))

(defun shutdown (server)
  "Makes sure the engine has exited (closing its stdin, then killing it),
stops the receiver, releases everything and closes the streams. Idempotent."
  (let ((process (server-process server)))
    ;; EOF on stdin asks the engine to stop (and aborts a RENDER).
    (ignore-errors (close (uiop:process-info-input process)))
    (unless (wait-for-exit process +exit-wait-seconds+)
      (log-message server "engine (pid ~D) did not exit; killing it" (server-pid server))
      (ignore-errors (uiop:terminate-process process :urgent t)))
    (ignore-errors (uiop:wait-process process))
    (setf (server-stop server) t)
    (let ((receiver (server-receiver server)))
      (when (and receiver (not (eq receiver (bt2:current-thread))))
        ;; JOIN-THREAD signals if the thread exited abnormally.
        (handler-case (bt2:join-thread receiver)
          (error (e) (log-message server "receiver thread: ~A" e)))))
    (release-engine server)
    (let ((drain (server-stderr-thread server)))
      (when drain (ignore-errors (bt2:join-thread drain))))
    (ignore-errors (uiop:close-streams process))
    (bt2:with-lock-held (*servers-lock*) (setf *servers* (remove server *servers*)))
    nil))

(defun quit (&optional (server *server*))
  "Asks the engine to quit and waits for it to exit (killing it after 2 s),
then detaches. Idempotent, and safe after the engine has died."
  (when server
    (let ((first nil))
      (bt2:with-lock-held ((server-state-lock server))
        (unless (server-closed server)
          (setf (server-closed server) t
                first t)))
      (when first
        (when (server-alive server)
          (handler-case (await (send-command server :quit) :timeout 2)
            (error (e) (log-message server "QUIT: ~A" e))))
        (unwind-protect (shutdown server)
          (flush-late-summary-safely server t))))
    (when (eq *server* server)
      (setf *server* nil)))
  nil)
