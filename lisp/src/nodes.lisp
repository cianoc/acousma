(in-package #:acousma)

;;;; Times, and playing nodes: PLAY, SET-PARAM, FREE and NOW.
;;;;
;;;; Times (spec: Time, scheduling and clocks):
;;;; - a real number is seconds of speaker time on the session timeline
;;;;   (sample time / sample rate). It is sent as the integer sample
;;;;   floor(t * sr) with the remainder, in [0, 1), as the event's frac
;;;;   (computed exactly, from the rational value of T);
;;;; - (SAMPLES n) is an exact sample time with frac 0. It addresses the
;;;;   engine's render position directly, so it is sent as n plus the output
;;;;   latency, which the engine subtracts again (offline the latency is 0, so
;;;;   seconds, speaker samples and render samples all agree);
;;;; - NIL means as soon as possible (time -1 on the wire).
;;;;
;;;; Parameter values are converted to double-float like DEFSYNTH literals:
;;;; single floats through their printed form, so 0.707 is sent as 0.707d0.

(define-condition unknown-param (error)
  ((synthdef :initarg :synthdef :reader unknown-param-synthdef)
   (param :initarg :param :reader unknown-param-param)
   (known :initarg :known :initform '() :reader unknown-param-known))
  (:report (lambda (c s)
             (format s "Synthdef ~S has no parameter ~S~:[ (it has none)~;; its parameters are ~:*~{~(~A~)~^, ~}~]."
                     (unknown-param-synthdef c) (unknown-param-param c)
                     (unknown-param-known c)))))

;;; Times

(defstruct (sample-time (:constructor samples (n)))
  "An exact sample time, made by (SAMPLES n)."
  (n 0 :type integer :read-only t))

(setf (documentation 'samples 'function)
      "The exact sample time N (an integer): the engine's render position N,
with no sub-sample fraction.")

(defmethod print-object ((s sample-time) stream)
  (if *print-readably*
      (call-next-method)
      (format stream "#<SAMPLES ~D>" (sample-time-n s))))

(defun seconds-to-samples (seconds sample-rate)
  "(values integer-sample frac) for SECONDS at SAMPLE-RATE: floor(seconds * sr)
and the remainder as a double in [0, 1), computed exactly."
  (check-type seconds real)
  (when (and (floatp seconds)
             (or (sb-ext:float-infinity-p seconds) (sb-ext:float-nan-p seconds)))
    (error "The time ~S is not finite." seconds))
  (multiple-value-bind (n remainder) (floor (* (rational seconds) (rational sample-rate)))
    (values n (coerce remainder 'double-float))))

(defun wire-time (server time)
  "(values time frac) for the wire: TIME is NIL, (SAMPLES n) or seconds."
  (etypecase time
    (null (values -1 0d0))
    (sample-time (values (+ (sample-time-n time) (server-output-latency server)) 0d0))
    (real (seconds-to-samples time (server-sample-rate server)))))

(defun current-server (server)
  (unless server
    (error "No Acousma server is running (call ~S first)." 'boot))
  (unless (server-alive-p server)
    (error 'engine-gone :pid (server-pid server)))
  server)

(defun timing-now-seconds (timing host-now sample-rate)
  "NOW's value for the engine timing record TIMING (a plist from %AC-TIMING)
read at HOST-NOW (monotonic ns): the render position extrapolated to HOST-NOW,
in seconds. The output latency is not subtracted: the engine applies it once,
when it converts a scheduled speaker time T to render time T - latency, so the
speaker time being heard is the render clock's current position."
  (/ (+ (getf timing :sample-time)
        (if (zerop (getf timing :host-ns))
            0
            (/ (* (- host-now (getf timing :host-ns)) sample-rate) 1d9)))
     sample-rate))

(defun now (&optional (server *server*))
  "The current speaker time in seconds on the session timeline, from the
engine's timing record: (sample_time + (host_now - host_ns) * sr / 1e9) / sr.
An event scheduled at (+ (NOW) d) is heard d seconds later (the engine
renders it early by the output latency). Before the engine has rendered its
first block (host_ns is 0) there is nothing to extrapolate from, and it is
sample_time / sr. With the offline :NULL driver the record is written only
while a RENDER runs, so the extrapolation there follows wall time."
  (let* ((server (current-server server))
         (timing (bt2:with-lock-held ((server-send-lock server))
                   (let ((handle (server-handle server)))
                     (unless handle (error 'engine-gone :pid (server-pid server)))
                     (%ac-timing handle)))))
    (unless timing
      (error "Cannot read the Acousma engine's timing record."))
    (timing-now-seconds timing (%ac-host-now-ns) (server-sample-rate server))))

;;; Parameters

(defun param-index (synthdef param)
  "The index of PARAM (a symbol, matched by name) in SYNTHDEF, or signals
UNKNOWN-PARAM."
  (let ((params (%synthdef-params synthdef)))
    (or (and (symbolp param)
             (position (symbol-name param) params
                       :key (lambda (p) (symbol-name (first p))) :test #'string=))
        (error 'unknown-param :synthdef (%synthdef-name synthdef) :param param
                              :known (mapcar #'first params)))))

(defun param-value (param value)
  (unless (realp value)
    (error "The value of parameter ~S must be a real number, not ~S." param value))
  (handler-case (real-to-double value)
    (arithmetic-error ()
      (error "The value ~S of parameter ~S does not fit in a double-float." value param))))

(defun encode-args (synthdef args)
  "ARGS (a plist of parameter names and numbers) as the flat (index value ...)
list of NEW_NODE."
  (unless (and (listp args) (evenp (length args)))
    (error "ARGS must be a plist of parameter names and values, not ~S." args))
  (loop for (param value) on args by #'cddr
        collect (param-index synthdef param)
        collect (param-value param value)))

;;; Synthdef libraries

(defun ensure-synthdef-loaded (server synthdef)
  "Builds SYNTHDEF for SERVER's block size and makes sure the engine binds
its display name (SYNTHDEF-LIBRARY-NAME) to that build's hash, sending
LOAD_SYNTHDEF (and awaiting the reply) unless the hash last sent for that
name on SERVER is this one. The engine keys libraries by hash: a hash it has
loaded already is only rebound to the name, so a redefinition, a revert, a
same-named synthdef from another package or another name with an identical
body costs one cheap LOAD. The caller holds SERVER's load lock until it has
sent the NEW_NODE that relies on the binding. Returns the library's path."
  (multiple-value-bind (library hash)
      (build-synthdef synthdef :block-size (server-block-size server))
    (let ((name (synthdef-library-name synthdef)))
      (unless (equal hash (gethash name (server-def-hashes server)))
        ;; Forget the old binding first: if the load fails, the engine's
        ;; binding is unknown, and the next PLAY loads again.
        (remhash name (server-def-hashes server))
        (await (send-command server :load-synthdef (uiop:native-namestring library) name)
               :timeout 60)
        (setf (gethash name (server-def-hashes server)) hash))
      library)))

;;; Nodes

(defun allocate-node-id (server synthdef)
  "A fresh node id, (client-id << 48) | counter (the counter starts at 1),
recorded as a node of SYNTHDEF."
  (bt2:with-lock-held ((server-nodes-lock server))
    (let ((id (logior (ash (server-client-id server) 48)
                      (incf (server-node-counter server)))))
      (setf (gethash id (server-node-synthdefs server)) synthdef)
      id)))

(defun node-synthdef (server node)
  (or (and (integerp node)
           (bt2:with-lock-held ((server-nodes-lock server))
             (gethash node (server-node-synthdefs server))))
      (error "~S is not a node started by ~S on ~S." node 'play server)))

(defun play (name &key at args (server *server*))
  "Starts a node of synthdef NAME at time AT (seconds, (SAMPLES n), or NIL
for as soon as possible) and returns its node id. ARGS is a plist of
parameter names and numbers, e.g. (:freq 440 :amp 0.1); the others keep
their defaults. The synthdef is built for the server's block size and
loaded first if needed (awaiting the load). Signals UNKNOWN-PARAM, before
anything is sent, for a name the synthdef does not have."
  (let* ((server (current-server server))
         (synthdef (find-synthdef name))
         (params (encode-args synthdef args)))
    (multiple-value-bind (time frac) (wire-time server at)
      ;; Held until NEW_NODE is sent, so no other load can remap the name
      ;; in between.
      (bt2:with-lock-held ((server-load-lock server))
        (ensure-synthdef-loaded server synthdef)
        (let ((id (allocate-node-id server synthdef)))
          (send-command server :new-node id (synthdef-library-name synthdef) time frac params)
          id)))))

(defun set-param (node param value &key at (server *server*))
  "Sets parameter PARAM (a keyword, matched by name) of NODE to VALUE at time
AT (as for PLAY). Returns the command's future. Signals UNKNOWN-PARAM,
before anything is sent, for a name NODE's synthdef does not have."
  (let* ((server (current-server server))
         (synthdef (node-synthdef server node))
         (index (param-index synthdef param))
         (value (param-value param value)))
    (multiple-value-bind (time frac) (wire-time server at)
      (send-command server :set-param node time frac index value))))

(defun free (node &key at (server *server*))
  "Frees NODE at time AT (as for PLAY): it outputs nothing from that sample
on. Returns the command's future."
  (let ((server (current-server server)))
    (node-synthdef server node)
    (multiple-value-bind (time frac) (wire-time server at)
      (send-command server :free-node node time frac))))
