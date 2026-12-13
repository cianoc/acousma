;;;; Chords and chord symbols.
;;;;
;;;; A symbol chord's members are intervals counted in fifths (plus octaves),
;;;; so they work in any scale named by a chain of fifths: a major third is 4
;;;; fifths, 4 steps in 12-EDO, 6 in 19-EDO, 10 in 31-EDO.

(in-package #:nami-scales)

(defstruct (chord (:constructor %make-chord (symbol root octave members bass))
                  (:copier nil))
  (symbol nil :read-only t)
  (root nil :read-only t)
  (octave nil :read-only t)
  (members #() :type simple-vector :read-only t)
  (bass nil :read-only t))

(defmethod print-object ((c chord) stream)
  (print-unreadable-object (c stream :type t)
    (format stream "~S~@[ :OCTAVE ~D~]" (or (chord-symbol c) (chord-root c)) (chord-octave c))))

(setf (documentation 'chord 'type)
      "A chord: a root (a spelling such as :C, or an integer step), an
optional octave for the root, and its members, each a function and an
interval, ascending. Make one with the function CHORD.

Examples:
(typep (chord :cm7) 'chord)
=> T")

(setf (documentation 'chord-p 'function)
      "Return true when X is a CHORD.

Examples:
(chord-p (chord :g7))
=> T")

(setf (documentation 'chord-symbol 'function)
      "Return the chord symbol the CHORD was made from, a keyword, or nil.

Examples:
(chord-symbol (chord :c7b9))
=> :C7B9")

(setf (documentation 'chord-root 'function)
      "Return the CHORD's root: a spelling keyword without octave, or an
integer step.

Examples:
(chord-root (chord :b-m7))
=> :B-")

(setf (documentation 'chord-octave 'function)
      "Return the octave of the CHORD's root, or nil when the chord leaves it
to the chord tone.

Examples:
(chord-octave (chord :c9 :octave 3))
=> 3")

(setf (documentation 'chord-bass 'function)
      "Return the bass spelling of a slash CHORD, a keyword, or nil.

Examples:
(chord-bass (chord :c7/e))
=> :E")

(setf (documentation 'chord-members 'function)
      "Return the CHORD's members: a simple vector of (function . interval),
root first, in ascending order. A symbol chord's interval is (fifths .
octaves); an explicit one's is a number of steps.

Examples:
(map 'list #'car (chord-members (chord :cm7)))
=> (:ROOT :THIRD :FIFTH :SEVENTH)")

;;; Intervals in fifths: (fifths . octaves added)

(defparameter *intervals*
  '((:p1 0 . 0) (:m2 -5 . 0) (:maj2 2 . 0) (:m3 -3 . 0) (:maj3 4 . 0) (:p4 -1 . 0)
    (:aug4 6 . 0) (:dim5 -6 . 0) (:p5 1 . 0) (:aug5 8 . 0) (:m6 -4 . 0) (:maj6 3 . 0)
    (:dim7 -9 . 0) (:m7 -2 . 0) (:maj7 5 . 0)
    (:m9 -5 . 1) (:maj9 2 . 1) (:aug9 9 . 1) (:p11 -1 . 1) (:aug11 6 . 1)
    (:m13 -4 . 1) (:maj13 3 . 1)))

(defun iv (name) (cdr (assoc name *intervals*)))

(defparameter *bases*
  ;; longest first; each is (text . ((function . interval-name) ...))
  '(("MMAJ7" (:third . :m3) (:fifth . :p5) (:seventh . :maj7))
    ("MAJ13" (:third . :maj3) (:fifth . :p5) (:seventh . :maj7) (:ninth . :maj9) (:thirteenth . :maj13))
    ("MAJ9" (:third . :maj3) (:fifth . :p5) (:seventh . :maj7) (:ninth . :maj9))
    ("MAJ7" (:third . :maj3) (:fifth . :p5) (:seventh . :maj7))
    ("MAJ" (:third . :maj3) (:fifth . :p5))
    ("M7B5" (:third . :m3) (:fifth . :dim5) (:seventh . :m7))
    ("M13" (:third . :m3) (:fifth . :p5) (:seventh . :m7) (:ninth . :maj9) (:eleventh . :p11) (:thirteenth . :maj13))
    ("M11" (:third . :m3) (:fifth . :p5) (:seventh . :m7) (:ninth . :maj9) (:eleventh . :p11))
    ("M9" (:third . :m3) (:fifth . :p5) (:seventh . :m7) (:ninth . :maj9))
    ("M7" (:third . :m3) (:fifth . :p5) (:seventh . :m7))
    ("M6" (:third . :m3) (:fifth . :p5) (:sixth . :maj6))
    ("M" (:third . :m3) (:fifth . :p5))
    ("DIM7" (:third . :m3) (:fifth . :dim5) (:seventh . :dim7))
    ("DIM" (:third . :m3) (:fifth . :dim5))
    ("AUG" (:third . :maj3) (:fifth . :aug5))
    ("SUS2" (:second . :maj2) (:fifth . :p5))
    ("SUS4" (:fourth . :p4) (:fifth . :p5))
    ("6/9" (:third . :maj3) (:fifth . :p5) (:sixth . :maj6) (:ninth . :maj9))
    ("13" (:third . :maj3) (:fifth . :p5) (:seventh . :m7) (:ninth . :maj9) (:thirteenth . :maj13))
    ("11" (:third . :maj3) (:fifth . :p5) (:seventh . :m7) (:ninth . :maj9) (:eleventh . :p11))
    ("9" (:third . :maj3) (:fifth . :p5) (:seventh . :m7) (:ninth . :maj9))
    ("7" (:third . :maj3) (:fifth . :p5) (:seventh . :m7))
    ("6" (:third . :maj3) (:fifth . :p5) (:sixth . :maj6))
    ("5" (:fifth . :p5))
    ("" (:third . :maj3) (:fifth . :p5))))

(defparameter *modifiers*
  ;; (text remove-functions add-member)
  '(("SUS4" (:third :second) (:fourth . :p4))
    ("SUS2" (:third :fourth) (:second . :maj2))
    ("ADD13" () (:thirteenth . :maj13))
    ("ADD11" () (:eleventh . :p11))
    ("ADD9" () (:ninth . :maj9))
    ("B13" (:thirteenth) (:thirteenth . :m13))
    ("#11" (:eleventh) (:eleventh . :aug11))
    ("B9" (:ninth) (:ninth . :m9))
    ("#9" (:ninth) (:ninth . :aug9))
    ("B5" (:fifth) (:fifth . :dim5))
    ("#5" (:fifth) (:fifth . :aug5))))

(defun chord-error (symbol detail &optional position)
  (error 'pitch-error :pitch symbol :value position
                      :detail (if position
                                  (format nil "~A (at character ~D)" detail position)
                                  detail)))

(defun read-spelling (s start symbol)
  "A spelling (letter, then + - ^ or v) in S from START: (values keyword end)."
  (unless (and (< start (length s)) (member (char s start) *letters*))
    (chord-error symbol "a chord root or bass starts with a letter from A to G" start))
  (let ((end (or (position-if-not (lambda (c) (member c '(#\+ #\- #\^ #\V))) s :start (1+ start))
                 (length s))))
    (values (intern (subseq s start end) :keyword) end)))

(defun prefix-at (s pos prefix)
  (let ((end (+ pos (length prefix))))
    (and (<= end (length s)) (string= prefix s :start2 pos :end2 end))))

(defun parse-chord-symbol (symbol)
  "(values root members bass) for the chord SYMBOL keyword."
  (let ((s (symbol-name symbol)))
    (multiple-value-bind (root pos) (read-spelling s 0 symbol)
      (let* ((slash (let ((p (position #\/ s :start pos :from-end t)))
                      (and p (not (prefix-at s (1- p) "6/9")) p)))
             (body-end (or slash (length s)))
             (bass (when slash
                     (multiple-value-bind (b end) (read-spelling s (1+ slash) symbol)
                       (unless (= end (length s))
                         (chord-error symbol "unexpected text after the bass" end))
                       b)))
             (members (list (cons :root :p1))))
        ;; MIN is M
        (when (prefix-at s pos "MIN")
          (setf s (concatenate 'string (subseq s 0 pos) "M" (subseq s (+ pos 3)))
                body-end (- body-end 2)))
        (let ((base (find-if (lambda (b) (prefix-at s pos (car b))) *bases*)))
          (when (> (+ pos (length (car base))) body-end)
            (setf base (car (last *bases*))))
          (setf members (append members (copy-list (cdr base))))
          (incf pos (length (car base))))
        (loop while (< pos body-end)
              do (let ((m (find-if (lambda (m) (prefix-at s pos (first m))) *modifiers*)))
                   (unless m
                     (chord-error symbol "unknown chord symbol text" pos))
                   (setf members (remove-if (lambda (x) (member (car x) (second m))) members))
                   (push (third m) members)
                   (incf pos (length (first m)))))
        (values root members bass)))))

(defun interval-sort-key (interval)
  "Sort key for a symbol interval in 12-step terms (only to order members)."
  (destructuring-bind (fifths . octaves) interval
    (+ (mod (* fifths 7) 12) (* 12 octaves))))

(defun chord (root-or-symbol &key quality intervals octave bass)
  "Return a CHORD. ROOT-OR-SYMBOL is a chord symbol keyword, such as :C,
:CM7, :FMAJ7#11 or :C7/E, or, with QUALITY (a keyword such as :MAJ7) or
INTERVALS (a list of steps above the root, starting with 0), a root spelling
or an integer step. OCTAVE (an integer or nil) is the root's octave; nil
leaves it to the chord tone. BASS is a spelling keyword for a slash chord.

The grammar: a root letter with + (sharp) or - (flat); then one of nothing
(major), M or MIN (minor), MAJ, DIM, AUG, SUS2, SUS4, 5, 6, M6, 6/9, 7, 9, 11,
13, MAJ7, MAJ9, MAJ13, M7, M9, M11, M13, MMAJ7, M7B5 or DIM7; then any of
SUS2, SUS4, ADD9, ADD11, ADD13, B5, #5, B9, #9, #11, B13; then /BASS. A
keyword reads in upper case, so minor is always M and major seventh MAJ7;
- is always a flat. Anything else signals PITCH-ERROR naming the first
character not understood.

Examples:
(map 'list #'car (chord-members (chord :c7b9)))
=> (:ROOT :THIRD :FIFTH :SEVENTH :NINTH)
(chord-root (chord :e- :quality :m7))
=> :E-
(map 'list #'cdr (chord-members (chord :c :intervals '(0 3 7))))
=> (0 3 7)
(handler-case (chord :cxyz) (pitch-error () :signalled))
=> :SIGNALLED"
  (unless (or (null octave) (integerp octave))
    (error 'pitch-error :pitch root-or-symbol :detail "an octave must be an integer or nil"
                        :value octave))
  (cond (intervals
         (unless (and (consp intervals) (every #'integerp intervals)
                      (eql 0 (first intervals)) (apply #'< intervals))
           (error 'pitch-error :pitch root-or-symbol
                               :detail "intervals are ascending integers in steps, starting with 0"
                               :value intervals))
         (let ((root (if (integerp root-or-symbol)
                         root-or-symbol
                         (multiple-value-bind (r end)
                             (read-spelling (symbol-name root-or-symbol) 0 root-or-symbol)
                           (unless (= end (length (symbol-name root-or-symbol)))
                             (chord-error root-or-symbol "with :intervals the root is a spelling only" end))
                           r))))
           (%make-chord nil root octave
                        (coerce (loop for i in intervals
                                      for k from 0
                                      collect (cons (if (zerop k) :root nil) i))
                                'simple-vector)
                        bass)))
        (t
         (unless (keywordp root-or-symbol)
           (error 'pitch-error :pitch root-or-symbol :detail "a chord symbol is a keyword such as :cm7"))
         (let ((symbol (if quality
                           (intern (concatenate 'string (symbol-name root-or-symbol)
                                                (symbol-name quality))
                                   :keyword)
                           root-or-symbol)))
           (multiple-value-bind (root members slash-bass) (parse-chord-symbol symbol)
             (let ((resolved (mapcar (lambda (m) (cons (car m) (iv (cdr m)))) members)))
               (%make-chord symbol root octave
                            (coerce (stable-sort resolved #'< :key (lambda (m) (interval-sort-key (cdr m))))
                                    'simple-vector)
                            (or bass slash-bass))))))))
