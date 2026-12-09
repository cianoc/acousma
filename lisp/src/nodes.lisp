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
read at HOST-NOW (monotonic ns), in seconds of speaker time. The record says
render sample S reaches the speakers at host time H, and L is the output
latency the engine subtracts from scheduled times. With H nonzero:
(S + L + (HOST-NOW - H) * sr / 1e9) / sr, the render sample being heard now
plus L, which is the speaker time it was scheduled for. With H = 0 (the null
driver, no wall clock): (S + L) / sr, the render position, not extrapolated."
  (let ((s (getf timing :sample-time))
        (h (getf timing :host-ns))
        (l (getf timing :output-latency)))
    (/ (+ s l (if (zerop h)
                  0
                  (/ (* (- host-now h) sample-rate) 1d9)))
       sample-rate)))

(defun now-at (server timing host-now)
  "NOW's value for TIMING read at HOST-NOW on SERVER (see TIMING-NOW-SECONDS),
never less than the last value returned for SERVER (SERVER-LAST-NOW). The value
is computed first; reading and updating SERVER-LAST-NOW happen under
SERVER-TIMING-LOCK. The engine stamps each block's host time
from the device callback, so successive timing records can put a block's
speaker time slightly earlier than the last one did; the clamp keeps NOW from
stepping back. (A DLL filter over the timing records replaces it later.)"
  (let ((value (timing-now-seconds timing host-now (server-sample-rate server))))
    (bt2:with-lock-held ((server-timing-lock server))
      (let ((last (server-last-now server)))
        (when (and last (< value last))
          (setf value last)))
      (setf (server-last-now server) value))))

(defun now (&optional (server *server*))
  "The current speaker time in seconds on the session timeline, from the
engine's timing record (see TIMING-NOW-SECONDS): the render sample being
heard now plus the output latency. An event scheduled at (+ (NOW) d) is heard
d seconds later. With the offline :NULL driver there is no wall clock: NOW is
the render position, and it advances only by rendering. On a real device
the record follows the jitter of the callback time the engine stamps from, so
NOW is held at the last value it returned (see NOW-AT): it never steps back,
though it may pause for a moment when the record does. L is nominal: the true
render-to-speaker delay of a block is count + D (count, the frames ahead of
it in its callback, is up to the callback size - 1). Reads the record under
SERVER-TIMING-LOCK, so it never waits for a sender (a full command ring holds
SERVER-SEND-LOCK)."
  (let* ((server (current-server server))
         (timing (bt2:with-lock-held ((server-timing-lock server))
                   (let ((handle (server-handle server)))
                     (unless handle (error 'engine-gone :pid (server-pid server)))
                     (%ac-timing handle)))))
    (unless timing
      (error "Cannot read the Acousma engine's timing record."))
    (now-at server timing (%ac-host-now-ns))))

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

(define-condition synthdef-load-refused (engine-error)
  ((server :initarg :server :reader synthdef-load-refused-server)
   (synthdef :initarg :synthdef :reader synthdef-load-refused-synthdef
             :documentation "The synthdef's name (a symbol).")
   (cause :initarg :cause :reader synthdef-load-refused-cause
          :documentation "The ENGINE-ERROR of the failed LOAD."))
  (:documentation "Signalled by PLAY when the LOAD of the synthdef's current
version fails (the engine rejected it). Nothing else was sent: no node was
started. The engine binds a LOAD all or nothing, so it still holds the
version it held before under that name (if any), and the synthdef cannot
play on that server until a LOAD succeeds; the next PLAY tries again. Its
kind, node id and message are the cause's.")
  (:report (lambda (c s)
             (format s "~A rejected the LOAD of synthdef ~S, so no node was started. The engine ~
still holds the version it had before under that name (if any); ~S cannot play there until a ~
LOAD succeeds (the next PLAY tries again). The engine's error:~%~A"
                     (synthdef-load-refused-server c) (synthdef-load-refused-synthdef c)
                     (synthdef-load-refused-synthdef c) (synthdef-load-refused-cause c)))))

(defvar *load-failure-hook* nil
  "Test only: NIL, or a function of a display name (a string). A LOAD with an
entry for which it returns true fails in the client, after the bindings are
forgotten and before anything is sent: :TIMEOUT signals FUTURE-TIMEOUT, as if
no reply came in time; :UNREACHABLE signals ENGINE-GONE, as if the server
could not be reached; any other true value signals an ENGINE-ERROR (kind
:INVALID-ARGUMENT), as if the engine had rejected it.")

(defun load-synthdef-entries (entries &key (server *server*))
  "Sends one LOAD_SYNTHDEF (protocol v3) for ENTRIES, a non-empty list of
(path descriptor display-name) strings (path may be a pathname), and returns
its future. The engine opens each library once, checks every entry (the
library opens, it holds a descriptor of that name, the display name is not
empty) and, only if all pass, binds every display name to its descriptor in
one step: a NEW-NODE sent after the reply (or even right after the LOAD, the
engine handles commands in order) sees all of them. If any entry fails
nothing is bound and the future signals one ENGINE-ERROR naming each failing
entry. For a compiled synthdef the descriptor is its hash.

The low-level protocol layer: it bypasses PLAY's rule (a node never starts
on a version the client has not successfully loaded on that server) and
does not update the client's record of loaded versions, which PLAY and
propagation rely on."
  (send-command (current-server server) :load-synthdef entries))

(defun load-built-synthdefs (server built names)
  "Makes SERVER's engine bind each display name of NAMES to the hash of the
matching (library hash) of BUILT, sending one LOAD_SYNTHDEF (and awaiting
the reply) with an entry for each name whose hash last sent on SERVER
differs; a name given twice ends on its last entry, as in the engine. Then
records the hashes sent. Synthdefs built in one batch share a path."
  (let ((entries '()))
    (loop for (library hash) in built
          for name in names
          do (setf entries (remove name entries :key #'third :test #'string=))
             (unless (equal hash (gethash name (server-def-hashes server)))
               (push (list (uiop:native-namestring library) hash name) entries)))
    (when entries
      (setf entries (nreverse entries))
      ;; Forget the old bindings first: if the load fails, the engine's
      ;; bindings are unknown, and the next PLAY loads again.
      (dolist (e entries) (remhash (third e) (server-def-hashes server)))
      (let ((failure (and *load-failure-hook* (some *load-failure-hook* (mapcar #'third entries)))))
        (case failure
          ((nil))
          (:timeout (error 'future-timeout :future (make-future 0) :timeout 60))
          (:unreachable (error 'engine-gone :pid (server-pid server)))
          (t (error 'engine-error :kind :invalid-argument
                                  :message "LOAD failed by *LOAD-FAILURE-HOOK* (test only)"))))
      (await (load-synthdef-entries entries :server server) :timeout 60)
      (dolist (e entries) (setf (gethash (third e) (server-def-hashes server)) (second e))))))

(defun ensure-synthdef-loaded (server synthdef)
  "Makes sure the engine binds SYNTHDEF's display name (SYNTHDEF-LIBRARY-NAME)
to its hash for SERVER's block size (MEMOIZED-SYNTHDEF-HASH), sending one
LOAD_SYNTHDEF entry (and awaiting the reply) unless the hash last sent for
that name on SERVER is this one; only then is it built (or found in the
cache). So when nothing
changed this does no file-system, hashing or ASDF work. The engine keys
libraries by hash: a hash it has loaded already is only rebound to the
name, so a redefinition, a revert, a same-named synthdef from another
package or another name with an identical body costs one cheap LOAD. The
caller holds SERVER's load lock until it has sent the NEW_NODE that relies
on the binding. When a LOAD is needed, the build environment is read
first (see REFRESH-BUILD-ENVIRONMENT). Returns the hash."
  (let* ((block-size (server-block-size server))
         (hash (memoized-synthdef-hash synthdef block-size))
         (name (synthdef-library-name synthdef))
         (loaded (gethash name (server-def-hashes server))))
    (unless (and loaded (string= hash loaded))
      ;; A LOAD, and so maybe a build: read the build environment first, as
      ;; every build does (spec, compiler step 8), and hash under it.
      (read-build-environment)
      (multiple-value-bind (new-hash env) (memoized-synthdef-hash synthdef block-size)
        (setf hash new-hash)
        (unless (and loaded (string= hash loaded))
          (let ((library (build-synthdef-1 synthdef block-size
                                           (resolve-compile-jobs (profile-setting :compile-jobs))
                                           :env env :hash hash)))
            (load-built-synthdefs server (list (list library hash)) (list name))))))
    hash))

(defun ensure-synthdefs-loaded (server synthdefs)
  "ENSURE-SYNTHDEF-LOADED for several SYNTHDEFS at once: builds them with
BUILD-SYNTHDEFS (the uncached ones in one batched library) and sends one
LOAD_SYNTHDEF with an entry for each that needs one. Records each hash sent,
so a later PLAY of any of them sends no LOAD until its hash changes. The
caller holds SERVER's load lock. Returns the libraries, in order."
  (let ((built (build-synthdefs synthdefs :block-size (server-block-size server))))
    (load-built-synthdefs server built (mapcar #'synthdef-library-name synthdefs))
    (mapcar #'first built)))

;;; Propagation (compiler/propagate.lisp)

(defun servers-with-loaded (synthdefs)
  "Each live server with the SYNTHDEFS whose display name it has loaded, as
(server . synthdefs); servers with none are left out."
  (loop for server in (live-servers)
        for loaded = (bt2:with-lock-held ((server-load-lock server))
                       (remove-if-not (lambda (d)
                                        (nth-value 1 (gethash (synthdef-library-name d)
                                                              (server-def-hashes server))))
                                      synthdefs))
        when loaded collect (cons server loaded)))

(defun propagation-block-sizes (synthdefs)
  "The block sizes to build SYNTHDEFS for before they replace the old ones:
those of the live servers where any of them is loaded, else the default
block size."
  (or (remove-duplicates (mapcar (lambda (entry) (server-block-size (car entry)))
                                 (servers-with-loaded synthdefs)))
      (list (default-block-size))))

(defun reload-propagated-synthdefs (synthdefs)
  "Once SYNTHDEFS (built) have replaced the old ones in the registry: sends
each live server where any of them is loaded one LOAD_SYNTHDEF with an entry
for each of those whose hash changed (ENSURE-SYNTHDEFS-LOADED). Running
nodes keep their libraries, which the engine keeps by hash. Every server is
tried; returns (server . error) for each whose LOAD failed, in order."
  (let ((failures '()))
    (dolist (entry (servers-with-loaded synthdefs))
      (let ((server (car entry)))
        (handler-case
            (bt2:with-lock-held ((server-load-lock server))
              (ensure-synthdefs-loaded server (cdr entry)))
          (error (e) (push (cons server e) failures)))))
    (nreverse failures)))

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
loaded first if needed (awaiting the load), after reading the build
environment. A play that needs neither (this version of the synthdef is
loaded on SERVER, and the build environment has not been read differently
since) does no file-system, hashing or ASDF work: its hash is remembered
per synthdef version and block size (see REFRESH-BUILD-ENVIRONMENT for when
a change to the environment takes effect). Signals UNKNOWN-PARAM, before
anything is sent, for a name the synthdef does not have. If the LOAD fails,
no node is started and nothing more is sent: it signals
SYNTHDEF-LOAD-REFUSED if the engine rejected the LOAD, else the timeout
(FUTURE-TIMEOUT) or connection error (ENGINE-GONE, ...). Either way no
loaded version is recorded for the synthdef on SERVER, so the next PLAY
sends the LOAD again: a node started by PLAY never runs a version the client
has not successfully loaded on that server."
  (let* ((server (current-server server))
         (synthdef (find-synthdef name))
         (params (encode-args synthdef args)))
    (multiple-value-bind (time frac) (wire-time server at)
      ;; Held until NEW_NODE is sent, so no other load can remap the name
      ;; in between.
      (bt2:with-lock-held ((server-load-lock server))
        ;; A rejected LOAD (the engine still holds what it held before)
        ;; starts no node.
        (handler-case (ensure-synthdef-loaded server synthdef)
          (engine-error (e)
            (error 'synthdef-load-refused
                   :server server :synthdef (%synthdef-name synthdef) :cause e
                   :kind (engine-error-kind e) :node-id (engine-error-node-id e)
                   :message (engine-error-message e))))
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
on. Returns the command's future. Signals an error, before anything is sent,
if NODE is not a node PLAY started on SERVER."
  (let ((server (current-server server)))
    ;; The node stays in the client's table: a SET-PARAM sent after a timed
    ;; FREE, for a time before it, is valid. (The table grows by one entry
    ;; per node; it can be pruned once the engine reports node ends.)
    (node-synthdef server node)
    (multiple-value-bind (time frac) (wire-time server at)
      (send-command server :free-node node time frac))))
