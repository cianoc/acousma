(in-package #:nami-play)

(defgeneric backend-now (backend)
  (:documentation "The backend's current time in seconds.

Examples:
  (backend-now (make-recording-backend))
  => 0"))

(defgeneric backend-build (backend instrument)
  (:documentation "Prepares INSTRUMENT (a synthdef symbol) for playing.

Examples:
  (backend-build (make-recording-backend) 'sine)
  => NIL"))

(defgeneric backend-note (backend instrument args onset end)
  (:documentation "Plays INSTRUMENT with ARGS (a plist) from ONSET to END, both in seconds.
Returns the note's id: a non-NIL object that identifies the note in the
backend's notifications (the engine backend's node id; the recording backend's
1-based index of the note in its recording), or NIL when the backend has none.

Examples:
  (let ((b (make-recording-backend)))
    (list (backend-note b 'sine '(:freq 440) 1 2)
          (backend-note b 'saw '() 3 4)
          (recording-notes b)))
  => (1 2 ((SINE (:FREQ 440) 1 2) (SAW NIL 3 4)))"))

(defgeneric backend-lead (backend)
  (:documentation "How long before a note's onset the backend must have received
it, in seconds. The scheduler counts a note sent later than that as late. A
recording backend's lead is 0 unless given (MAKE-RECORDING-BACKEND's :LEAD, or
SETF); the engine backend's is its server's output latency.

Examples:
  (backend-lead (make-recording-backend))
  => 0
  (backend-lead (make-recording-backend :lead 3/100))
  => 3/100"))

(defclass recording-backend ()
  ((now :initform 0 :initarg :now :accessor backend-now)
   (lead :initform 0 :initarg :lead :accessor backend-lead)
   (notes :initform '() :accessor %notes))
  (:documentation "A backend that only records notes, for tests. Make one with
MAKE-RECORDING-BACKEND. BACKEND-BUILD does nothing and BACKEND-NOTE records the
note, so RECORDING-NOTES returns what was played. Its clock is BACKEND-NOW,
which holds still until set, and its lead is BACKEND-LEAD, 0 until set.

Examples:
  (let ((b (make-recording-backend :now 1)))
    (setf (backend-now b) 5/2)
    (backend-now b))
  => 5/2"))

(setf (documentation '(setf backend-now) 'function)
      "Sets the time that a RECORDING-BACKEND reports, in seconds. Returns the
new time. Only the recording backend has a settable clock.

Examples:
  (let ((b (make-recording-backend)))
    (setf (backend-now b) 3)
    (backend-now b))
  => 3")

(setf (documentation '(setf backend-lead) 'function)
      "Sets the lead that a RECORDING-BACKEND reports, in seconds. Returns the
new lead. Only the recording backend has a settable lead.

Examples:
  (let ((b (make-recording-backend)))
    (setf (backend-lead b) 1/50)
    (backend-lead b))
  => 1/50")

(defun make-recording-backend (&key (now 0) (lead 0))
  "Makes a recording backend whose clock reads NOW seconds and whose lead is
LEAD seconds; set them with (setf backend-now) and (setf backend-lead).
Returns the backend.

Examples:
  (backend-now (make-recording-backend :now 3))
  => 3
  (backend-lead (make-recording-backend :lead 1/40))
  => 1/40"
  (make-instance 'recording-backend :now now :lead lead))

(defmethod backend-build ((b recording-backend) instrument)
  (declare (ignore instrument))
  nil)

(defmethod backend-note ((b recording-backend) instrument args onset end)
  (push (list instrument args onset end) (%notes b))
  (length (%notes b)))

(defun recording-notes (backend)
  "The notes recorded by BACKEND, oldest first, each (instrument args onset end).

Examples:
  (recording-notes (make-recording-backend))
  => NIL"
  (reverse (%notes backend)))

(defclass engine-backend ()
  ((server :initarg :server :reader backend-server
           :documentation "The engine client server the backend plays on."))
  (:documentation "A backend that plays on an engine client server object.
Make one with MAKE-ENGINE-BACKEND. BACKEND-NOW reads the server's clock,
BACKEND-BUILD builds the instrument's synthdef for the server's block size,
BACKEND-NOTE sends a play command at the onset and a free at the end and
returns the node id, and BACKEND-LEAD is the server's output latency.

Examples:
  (backend-server (make-instance 'engine-backend :server :a-server))
  => :A-SERVER"))

(setf (documentation 'backend-server 'function)
      "Returns the engine client server that an ENGINE-BACKEND plays on, as
given to MAKE-ENGINE-BACKEND.

Examples:
  (backend-server (make-engine-backend :a-server))
  => :A-SERVER
  (backend-server (make-engine-backend nil))
  => NIL")

(defun make-engine-backend (server)
  "Wraps the engine client SERVER (the value of its boot function) as a backend.

Examples:
  (typep (make-engine-backend nil) 'engine-backend)
  => T"
  (make-instance 'engine-backend :server server))

(defmethod backend-now ((b engine-backend))
  (engine:now (backend-server b)))

(defmethod backend-build ((b engine-backend) instrument)
  ;; For the block size of this backend's server, which is what ENGINE:PLAY
  ;; builds for: the client keys its libraries on it, so a default size could
  ;; make the note path build the instrument all over again.
  (let ((server (backend-server b)))
    (if server
        (engine:build-synthdef instrument :block-size (engine:server-block-size server))
        (engine:build-synthdef instrument))))

(defmethod backend-note ((b engine-backend) instrument args onset end)
  (let ((node (engine:play instrument :at onset :args args
                                      :server (backend-server b))))
    ;; A free that fails would leave the node playing for good: free it now
    ;; instead (a second failure is ignored), then signal the first error, so
    ;; it is logged.
    (handler-case (engine:free node :at end :server (backend-server b))
      (error (c)
        (ignore-errors (engine:free node :server (backend-server b)))
        (error c)))
    node))

(defmethod backend-lead ((b engine-backend))
  ;; Interim: the output latency L. A command must really reach the engine D
  ;; (the device latency) plus one callback period before its onset, but the
  ;; engine reports neither figure yet; L is the closest one it does report
  ;; (25.35 ms against 28.04 ms on a MacBook Pro at 256 x 3). Notes sent in the
  ;; gap still count as late through the engine's :LATE replies. Spec note 9.
  ;; The sample rate is a double: made exact, so margins stay exact rationals.
  (let ((server (backend-server b)))
    (/ (engine:server-output-latency server)
       (rational (engine:server-sample-rate server)))))

;;; Internal support for the tests, which cannot name the engine client
;;; themselves (only this package has the engine nickname).

(defun engine-package ()
  "The engine client's package."
  (symbol-package 'engine:play))

(defun null-engine-alive-p ()
  "Boots the engine with the :null driver, returns whether its server is
alive, and quits it."
  (let ((server (engine:boot :driver :null)))
    (unwind-protect (engine:server-alive-p server)
      (engine:quit server))))
