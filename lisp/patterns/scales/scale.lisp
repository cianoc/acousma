;;;; Scales: a tuning, a reference step and frequency, and note names.

(in-package #:nami-scales)

(defstruct (scale (:constructor %make-scale
                      (name tuning reference-step reference-freq naming
                       &aux
                         (ref-cents (float (tuning-step-cents tuning reference-step) 1d0))
                         (period-base (floor reference-step (tuning-size tuning)))
                         (period-freqs (period-freq-table tuning reference-step
                                                          reference-freq))
                         (period-ratio (float (step-value-ratio (tuning-period tuning))
                                              1d0))))
                  (:copier nil))
  (name nil :read-only t)
  (tuning nil :read-only t)
  (reference-step 0 :read-only t)
  (reference-freq 440d0 :read-only t)
  (naming nil :read-only t)
  ;; Caches, filled on first use: note keyword -> step, spelling string ->
  ;; offset from C, integer step -> Hz. They make a resolution that repeats
  ;; (the usual case while playing) do no parsing and no float arithmetic.
  (note-steps (make-hash-table :test 'eq :synchronized t) :read-only t)
  (spellings (make-hash-table :test 'equal :synchronized t) :read-only t)
  (freqs (make-hash-table :test 'eql :synchronized t) :read-only t)
  ;; For typed arithmetic that conses nothing: the reference step's cents;
  ;; the frequencies of the period holding the reference step (period number
  ;; PERIOD-BASE), each computed as STEP-FREQ defines it; and the period's
  ;; ratio. Any other integer step is one of these times a power of the period.
  (ref-cents 0d0 :type double-float :read-only t)
  (period-base 0 :type fixnum :read-only t)
  (period-freqs (make-array 1 :element-type 'double-float :initial-element 440d0)
   :type (simple-array double-float (*)) :read-only t)
  (period-ratio 2d0 :type double-float :read-only t))

(defconstant +freq-cache-limit+ 4096
  "The most integer steps whose frequencies one scale caches.")

(defmethod print-object ((scale scale) stream)
  (print-unreadable-object (scale stream :type t)
    (format stream "~@[~S ~]on ~S" (scale-name scale) (tuning-name (scale-tuning scale)))))

(setf (documentation 'scale 'type)
      "A scale: a tuning, the frequency of one of its steps (the reference),
and note names. Steps are numbered absolutely: step 0 is the tuning's first
step in octave -1, so in a 12-step scale C4 is step 60, as in MIDI. Make one
with MAKE-SCALE or SCALE-FROM-KBM; it is immutable.

Examples:
(typep (find-scale :12-edo-a440) 'scale)
=> T")

(setf (documentation 'scale-p 'function)
      "Return true when X is a SCALE.

Examples:
(scale-p (find-scale :just-c))
=> T")

(setf (documentation 'scale-name 'function)
      "Return the name of the SCALE, a keyword, or nil.

Examples:
(scale-name (find-scale :just-c))
=> :JUST-C")

(setf (documentation 'scale-tuning 'function)
      "Return the TUNING of the SCALE.

Examples:
(tuning-name (scale-tuning (find-scale :12-edo-a440)))
=> :12-EDO")

(setf (documentation 'scale-reference-step 'function)
      "Return the step of the SCALE whose frequency is given.

Examples:
(scale-reference-step (find-scale :12-edo-a440))
=> 69")

(setf (documentation 'scale-reference-freq 'function)
      "Return the frequency of the SCALE's reference step, a double-float in Hz.

Examples:
(scale-reference-freq (find-scale :12-edo-a440))
=> 440.0d0")

(defun octave-period-p (tuning)
  "True when TUNING's period is an octave: 2/1, or 1200 cents within 1e-3."
  (< (abs (- (step-value-cents (tuning-period tuning)) 1200)) 1d-3))

(defun default-naming (tuning)
  "Fifths naming for an equal division (ups allowed unless 12) or any
12-step tuning (named as 12-EDO, no ups); none otherwise."
  (let ((edo (tuning-edo tuning))
        (n (tuning-size tuning)))
    (cond ((and edo (octave-period-p tuning) (/= n 12)) (fifths-naming n))
          ((and edo (octave-period-p tuning)) (fifths-naming 12 :ups nil))
          ((= n 12) (fifths-naming 12 :fifth 7 :ups nil))
          (t nil))))

(defun table-naming (names)
  (cons :table
        (mapcar (lambda (entry)
                  (destructuring-bind (spelling . offset) entry
                    (unless (and (keywordp spelling) (integerp offset))
                      (error 'scale-error :detail "a name is (keyword . integer offset from C)"
                                          :value entry))
                    (cons (symbol-name spelling) offset)))
                names)))

(defun make-scale (tuning &key reference-step (reference-freq 440) names name)
  "Return a SCALE on TUNING (a tuning or a registered tuning's name).
REFERENCE-STEP (an integer step, or a note keyword) sounds at REFERENCE-FREQ
Hz (a positive real; 440 by default). NAMES is :DEFAULT (or nil), :NONE, or an
alist of (spelling . offset), a spelling keyword without octave and its
integer offset from the step of C in the same octave. By default an equal
division of the octave and any 12-step tuning are named from a chain of
fifths (a sharp is 7 fifths less 4 octaves), with ups and downs (^ v, one
step) in an equal division other than 12; other tunings have no names. NAME
is a keyword or nil; MAKE-SCALE does not register it.

Examples:
(step-freq (make-scale :12-edo :reference-step :a4 :reference-freq 432) 69)
=> 432.0d0
(note-step (make-scale :19-edo :reference-step :a4) :c+4)
=> 96
(note-step (make-scale :bohlen-pierce :reference-step 0 :names '((:j . 0) (:k . 1))) :k4)
=> 66"
  (let* ((tuning (find-tuning tuning))
         (naming (cond ((or (null names) (eq names :default)) (default-naming tuning))
                       ((eq names :none) nil)
                       ((listp names) (table-naming names))
                       (t (error 'scale-error :detail "names must be :default, :none or an alist"
                                              :value names)))))
    (unless (and (realp reference-freq) (plusp reference-freq))
      (error 'scale-error :detail "the reference frequency must be a positive real"
                          :value reference-freq))
    (let ((step (cond ((integerp reference-step) reference-step)
                      ((keywordp reference-step)
                       (unless naming
                         (error 'pitch-error :pitch reference-step :missing :spelling
                                             :detail "this tuning has no note names; give the reference as a step"))
                       (naming-note-step naming reference-step (tuning-size tuning)
                                         (tuning-name tuning)))
                      (t (error 'scale-error
                                :detail "the reference step must be an integer or a note keyword"
                                :value reference-step)))))
      (%make-scale name tuning step (float reference-freq 1d0) naming))))

(defun ref-ratio (tuning ref step)
  "The ratio of STEP above the step REF of TUNING: exact when both steps are
integers and their ratios rational, else a double-float."
  (if (integerp step)
      (let ((a (tuning-step-ratio tuning step))
            (b (tuning-step-ratio tuning ref)))
        (if (and (rationalp a) (rationalp b))
            (/ a b)
            (cents->ratio (- (tuning-step-cents tuning step) (tuning-step-cents tuning ref)))))
      (cents->ratio (- (tuning-step-cents tuning step) (tuning-step-cents tuning ref)))))

(defun step-ratio (scale step)
  "The ratio of STEP above the reference step of SCALE (see REF-RATIO)."
  (ref-ratio (scale-tuning scale) (scale-reference-step scale) step))

(defun period-freq-table (tuning ref ref-freq)
  "The frequencies of the steps of the period holding the step REF, which
sounds at REF-FREQ: the reference frequency times the exact ratio, rounded
once."
  (let* ((n (tuning-size tuning))
         (base (* n (floor ref n)))
         (v (make-array n :element-type 'double-float)))
    (dotimes (r n v)
      (setf (aref v r) (* ref-freq (float (ref-ratio tuning ref (+ base r)) 1d0))))))

(defun integer-step-freq (scale k)
  "The frequency of the integer step K: a step of the reference's period,
times the period's ratio to the power of the periods between. With an octave
period this is a power of two, which is exact, so the result is the same as
from the exact ratio."
  (declare (type fixnum k) (optimize speed))
  (let* ((pf (scale-period-freqs scale))
         (n (length pf)))
    (multiple-value-bind (q r) (floor k n)
      (let ((f (aref pf r))
            (dq (- q (scale-period-base scale)))
            (p (scale-period-ratio scale)))
        (declare (type double-float f) (type fixnum dq))
        (cond ((= p 2d0) (scale-float f dq))
              ((>= dq 0) (dotimes (i dq f) (setf f (* f p))))
              (t (dotimes (i (- dq) f) (setf f (/ f p)))))))))

(declaim (inline fractional-step-freq))
(defun fractional-step-freq (scale x)
  "The frequency of the real step X (a STEP-DOUBLE), interpolated in cents."
  (declare (type step-double x) (optimize speed))
  (* (the double-float (scale-reference-freq scale))
     (expt 2d0 (/ (- (real-step-cents (scale-tuning scale) x) (scale-ref-cents scale))
                  1200d0))))

(defun step-freq (scale step)
  "Return the frequency in Hz, a double-float, of the step STEP (a real) of
SCALE: the reference frequency times the ratio from the reference step to
STEP. A fractional step interpolates in cents.

Examples:
(step-freq (find-scale :12-edo-a440) 69)
=> 440.0d0
(step-freq (find-scale :12-edo-a440) 81)
=> 880.0d0
(step-freq (find-scale :just-c) 67)
=> 392.43834795089793d0"
  (unless (realp step)
    (error 'scale-error :detail "a step must be a real" :value step))
  (flet ((compute () (* (scale-reference-freq scale) (float (step-ratio scale step) 1d0))))
    (cond ((typep step 'fixnum)
           (let ((table (scale-freqs scale)))
             (or (gethash step table)
                 (let ((f (integer-step-freq scale step)))
                   (when (< (hash-table-count table) +freq-cache-limit+)
                     (setf (gethash step table) f))
                   f))))
          ((integerp step) (compute))
          ;; a double-float is passed on as it is: (FLOAT STEP 1D0) would
          ;; unbox and box it again
          ((typep step 'step-double) (fractional-step-freq scale step))
          (t (let ((x (float step 1d0)))
               (if (typep x 'step-double)
                   (fractional-step-freq scale x)
                   (compute)))))))

(defun note-step (scale keyword)
  "Return the integer step of SCALE named by the note KEYWORD (see
PARSE-NOTE). A name the scale cannot spell, ups or downs in 12-EDO or in a
tuning that is not an equal division, or a scale with no note names, signal
PITCH-ERROR with MISSING :SPELLING.

Examples:
(note-step (find-scale :12-edo-a440) :c4)
=> 60
(note-step (find-scale :12-edo-a440) :b+3)
=> 60
(handler-case (note-step (find-scale :12-edo-a440) :c^4)
  (pitch-error (c) (pitch-error-missing c)))
=> :SPELLING"
  (let ((naming (scale-naming scale))
        (tuning (scale-tuning scale)))
    (unless naming
      (error 'pitch-error :pitch keyword :missing :spelling
                          :detail (format nil "scale ~S has no note names" (scale-name scale))))
    (let ((table (scale-note-steps scale)))
      (or (gethash keyword table)
          (setf (gethash keyword table)
                (naming-note-step naming keyword (tuning-size tuning) (tuning-name tuning)))))))

(defun step-names (scale step)
  "Return the note keywords that spell the integer STEP of SCALE, preferred
first: fewest accidentals, sharps before flats, then letter order. Only
octaves 0 and above have names; a scale without names, or a fractional step,
gives nil.

Examples:
(step-names (find-scale :12-edo-a440) 60)
=> (:C4 :B+3 :D--4)
(first (step-names (find-scale :12-edo-a440) 61))
=> :C+4"
  (let ((naming (scale-naming scale)))
    (when (and naming (integerp step))
      (naming-step-names naming step (tuning-size (scale-tuning scale))))))

;;; Keyboard mappings

(defun kbm-key-step (kbm key tuning)
  "Return the step of TUNING (a tuning or its name) that the integer KEY plays
under KBM, or nil when KEY is unmapped (outside the first and last keys, or an
x entry). As in Scala, the middle key plays the tuning's first step (1/1): it
is the step at or below the middle key's number that is a whole number of
periods, so in a 12-step tuning a middle key of 60 is step 60, and in a 7-step
one step 56.

Examples:
(kbm-key-step (read-kbm (make-string-input-stream \"0
0
127
60
69
440
12
\")) 64 :12-edo)
=> 64"
  (when (and (<= (kbm-first-key kbm) key (kbm-last-key kbm)))
    (let* ((n (tuning-size (find-tuning tuning)))
           (base (* n (floor (kbm-middle-key kbm) n)))
           (rel (- key (kbm-middle-key kbm))))
      (if (zerop (kbm-size kbm))
          (+ base rel)
          (multiple-value-bind (rep idx) (floor rel (kbm-size kbm))
            (let ((degree (svref (kbm-mapping kbm) idx)))
              (when degree
                (+ base (* rep (kbm-period-degree kbm)) degree))))))))

(defun scale-from-kbm (tuning kbm &key name)
  "Return a SCALE on TUNING whose reference is the KBM's reference key at its
reference frequency, through the mapping (see KBM-KEY-STEP). An unmapped
reference key signals SCALA-ERROR.

Examples:
(step-freq (scale-from-kbm :12-edo (read-kbm (make-string-input-stream \"0
0
127
60
69
440
12
\"))) 57)
=> 220.0d0"
  (let ((step (kbm-key-step kbm (kbm-reference-key kbm) tuning)))
    (unless step
      (error 'scala-error :detail "the reference key is unmapped" :value (kbm-reference-key kbm)))
    (make-scale tuning :reference-step step :reference-freq (kbm-reference-freq kbm) :name name)))

;;; The registry

(defvar *scales* (make-hash-table :test 'eq) "Registered scales, by keyword name.")

(defun register-scale (scale)
  "Register SCALE under its name, replacing any scale of that name, and
return it. A scale without a name signals SCALE-ERROR.

Examples:
(scale-name (register-scale (make-scale :19-edo :reference-step :a4 :name :my-19)))
=> :MY-19"
  (unless (and (scale-p scale) (scale-name scale))
    (error 'scale-error :detail "only a scale with a name can be registered" :value scale))
  (setf (gethash (scale-name scale) *scales*) scale))

(defun find-scale (name)
  "Return the scale registered as NAME, a keyword; a SCALE is returned as it
is. An unknown name signals SCALE-ERROR. Built in: :12-EDO-A440 (12-EDO, A4 =
440 Hz), :19-EDO-A440, :24-EDO-A440, :31-EDO-A440, :53-EDO-A440, and :JUST-C
(5-limit just intonation on C4 = 261.6255653005986 Hz, 12-EDO's C4 at A440).

Examples:
(scale-reference-step (find-scale :24-edo-a440))
=> 138
(handler-case (find-scale :nope) (scale-error () :signalled))
=> :SIGNALLED"
  (if (scale-p name)
      name
      (or (gethash name *scales*)
          (error 'scale-error :detail "no scale of that name" :value name))))

(dolist (n '(12 19 24 31 53))
  (register-scale (make-scale (intern (format nil "~D-EDO" n) :keyword)
                              :reference-step :a4 :reference-freq 440
                              :name (intern (format nil "~D-EDO-A440" n) :keyword))))

(register-scale (make-scale :just-5-limit :reference-step :c4
                            :reference-freq 261.6255653005986d0 :name :just-c))
