;;;; Conditions. Every report names what was wrong and the offending value.

(in-package #:nami-scales)

(define-condition scale-error (error)
  ((detail :initarg :detail :initform "scale error" :reader scale-error-detail)
   (value :initarg :value :initform nil :reader scale-error-value))
  (:report (lambda (c stream)
             (format stream "~A" (scale-error-detail c))
             (when (scale-error-value c)
               (format stream "~%  value: ~S" (scale-error-value c)))))
  (:documentation "The root of every error nami-scales signals: a malformed
tuning, scale, mode or chord. SCALE-ERROR-DETAIL gives the text and
SCALE-ERROR-VALUE the offending value (nil when there is none).

Examples:
(handler-case (error 'scale-error :detail \"boom\" :value 3)
  (scale-error (c) (list (scale-error-detail c) (scale-error-value c))))
=> (\"boom\" 3)"))

(define-condition pitch-error (scale-error)
  ((pitch :initarg :pitch :initform nil :reader pitch-error-pitch)
   (missing :initarg :missing :initform nil :reader pitch-error-missing))
  (:report (lambda (c stream)
             (format stream "~A" (scale-error-detail c))
             (when (pitch-error-pitch c)
               (format stream "~%  pitch: ~S" (pitch-error-pitch c)))
             (when (pitch-error-missing c)
               (format stream "~%  missing: ~S" (pitch-error-missing c)))
             (when (scale-error-value c)
               (format stream "~%  value: ~S" (scale-error-value c)))))
  (:documentation "A pitch could not be read or resolved. PITCH-ERROR-PITCH
gives the pitch; PITCH-ERROR-MISSING names what resolution needed and did not
have, one of :SCALE, :MODE, :HARMONY, :OCTAVE, :FUNCTION or :SPELLING, or nil
when the pitch itself is malformed.

Examples:
(handler-case (error 'pitch-error :detail \"no mode\" :pitch 2 :missing :mode)
  (pitch-error (c) (pitch-error-missing c)))
=> :MODE"))

(define-condition scala-error (scale-error)
  ((file :initarg :file :initform nil :reader scala-error-file)
   (line :initarg :line :initform nil :reader scala-error-line))
  (:report (lambda (c stream)
             (format stream "~@[~A:~]~@[~D: ~]~A"
                     (scala-error-file c) (scala-error-line c)
                     (scale-error-detail c))
             (when (scale-error-value c)
               (format stream "~%  value: ~S" (scale-error-value c)))))
  (:documentation "A Scala .scl or .kbm file was malformed.
SCALA-ERROR-FILE gives the file name (nil for a stream) and SCALA-ERROR-LINE
the line number, counted from 1.

Examples:
(handler-case (error 'scala-error :detail \"bad pitch\" :file \"a.scl\" :line 4)
  (scala-error (c) (princ-to-string c)))
=> \"a.scl:4: bad pitch\""))

(macrolet ((doc-reader (name text example result)
             `(setf (documentation ',name 'function)
                    ,(format nil "~A~%~%Examples:~%~A~%=> ~A" text example result))))
  (doc-reader scale-error-detail
              "Return the detail text of the SCALE-ERROR C."
              "(scale-error-detail (make-condition 'scale-error :detail \"bad\"))"
              "\"bad\"")
  (doc-reader scale-error-value
              "Return the offending value of the SCALE-ERROR C, or nil."
              "(scale-error-value (make-condition 'scale-error :value 7))" "7")
  (doc-reader pitch-error-pitch
              "Return the pitch of the PITCH-ERROR C, or nil."
              "(pitch-error-pitch (make-condition 'pitch-error :pitch :c4))" ":C4")
  (doc-reader pitch-error-missing
              "Return what resolution was missing for the PITCH-ERROR C (:SCALE,
:MODE, :HARMONY, :OCTAVE, :FUNCTION or :SPELLING), or nil."
              "(pitch-error-missing (make-condition 'pitch-error :missing :octave))" ":OCTAVE")
  (doc-reader scala-error-file
              "Return the file name of the SCALA-ERROR C, or nil for a stream."
              "(scala-error-file (make-condition 'scala-error :file \"a.scl\"))" "\"a.scl\"")
  (doc-reader scala-error-line
              "Return the line number, from 1, of the SCALA-ERROR C, or nil."
              "(scala-error-line (make-condition 'scala-error :line 3))" "3"))
