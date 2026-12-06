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

Examples:
  (let ((b (make-recording-backend)))
    (backend-note b 'sine '(:freq 440) 1 2)
    (recording-notes b))
  => ((SINE (:FREQ 440) 1 2))"))

(defclass recording-backend ()
  ((now :initform 0 :initarg :now :accessor backend-now)
   (notes :initform '() :accessor %notes))
  (:documentation "A backend that only records notes, for tests."))

(defun make-recording-backend (&key (now 0))
  "Makes a recording backend whose clock reads NOW seconds; set it with
(setf backend-now). Returns the backend.

Examples:
  (backend-now (make-recording-backend :now 3))
  => 3"
  (make-instance 'recording-backend :now now))

(defmethod backend-build ((b recording-backend) instrument)
  (declare (ignore instrument))
  nil)

(defmethod backend-note ((b recording-backend) instrument args onset end)
  (push (list instrument args onset end) (%notes b))
  nil)

(defun recording-notes (backend)
  "The notes recorded by BACKEND, oldest first, each (instrument args onset end).

Examples:
  (recording-notes (make-recording-backend))
  => NIL"
  (reverse (%notes backend)))

(defclass engine-backend ()
  ((server :initarg :server :reader backend-server))
  (:documentation "A backend that plays on an engine client server object."))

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
    (engine:free node :at end :server (backend-server b))
    nil))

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
