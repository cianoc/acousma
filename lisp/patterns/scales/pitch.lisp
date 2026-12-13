;;;; Symbolic pitch values. They stay symbolic in events and are resolved
;;;; against a pitch environment (resolve.lisp).

(in-package #:nami-scales)

(defstruct (%note (:constructor %make-note (spelling octave)) (:copier nil))
  (spelling "" :read-only t) (octave 0 :read-only t))
(defstruct (%degree (:constructor %make-degree (n octave mode)) (:copier nil))
  (n 0 :read-only t) (octave 0 :read-only t) (mode nil :read-only t))
(defstruct (%chord-tone (:constructor %make-chord-tone (which octave at-octave)) (:copier nil))
  (which 1 :read-only t) (octave 0 :read-only t) (at-octave nil :read-only t))
(defstruct (%ratio (:constructor %make-ratio (r above)) (:copier nil))
  (r 1 :read-only t) (above nil :read-only t))
(defstruct (%cents (:constructor %make-cents (c above)) (:copier nil))
  (c 0 :read-only t) (above nil :read-only t))
(defstruct (%midi (:constructor %make-midi (n)) (:copier nil))
  (n 60 :read-only t))
(defstruct (%hz (:constructor %make-hz (f)) (:copier nil))
  (f 440 :read-only t))

(defmethod print-object ((p %note) s)
  (print-unreadable-object (p s) (format s "NOTE :~A ~D" (%note-spelling p) (%note-octave p))))
(defmethod print-object ((p %degree) s)
  (print-unreadable-object (p s)
    (format s "DEGREE ~A~:[~; :OCTAVE ~:*~D~]~@[ :MODE ~A~]" (%degree-n p)
            (and (/= 0 (%degree-octave p)) (%degree-octave p))
            (and (%degree-mode p) (or (mode-name (%degree-mode p)) "?")))))
(defmethod print-object ((p %chord-tone) s)
  (print-unreadable-object (p s)
    (format s "CHORD-TONE ~S~:[~; :OCTAVE ~:*~D~]~@[ :AT-OCTAVE ~D~]" (%chord-tone-which p)
            (and (/= 0 (%chord-tone-octave p)) (%chord-tone-octave p))
            (%chord-tone-at-octave p))))
(defmethod print-object ((p %ratio) s)
  (print-unreadable-object (p s) (format s "RATIO-PITCH ~A~@[ :ABOVE ~S~]" (%ratio-r p) (%ratio-above p))))
(defmethod print-object ((p %cents) s)
  (print-unreadable-object (p s) (format s "CENTS ~A~@[ :ABOVE ~S~]" (%cents-c p) (%cents-above p))))
(defmethod print-object ((p %midi) s)
  (print-unreadable-object (p s) (format s "MIDI ~A" (%midi-n p))))
(defmethod print-object ((p %hz) s)
  (print-unreadable-object (p s) (format s "HZ ~A" (%hz-f p))))

(defun note-keyword-p (x)
  "True when X is a keyword that reads as a note name."
  (and (keywordp x)
       (handler-case (progn (parse-note x) t)
         (pitch-error () nil))))

(defun pitch-p (x)
  "Return true when X is a symbolic pitch: a note keyword such as :C4, or a
value made by NOTE, DEGREE, CHORD-TONE, RATIO-PITCH, CENTS, MIDI or HZ.

Examples:
(pitch-p :c4)
=> T
(pitch-p (degree 2))
=> T
(pitch-p :bd)
=> NIL
(pitch-p 60)
=> NIL"
  (or (note-keyword-p x)
      (typep x '(or %note %degree %chord-tone %ratio %cents %midi %hz))))

(defun note (name &optional octave)
  "Return a note pitch. With no OCTAVE, NAME is a full note keyword (see
PARSE-NOTE) and is returned as it is. With OCTAVE (any integer, negative
included), NAME is a spelling without an octave, such as :C or :B-.

Examples:
(note :c4)
=> :C4
(note :c -1)
=> #<NOTE :C -1>
(handler-case (note :h -1) (pitch-error () :signalled))
=> :SIGNALLED"
  (cond ((null octave) (parse-note name) name)
        (t (unless (integerp octave)
             (error 'pitch-error :pitch name :detail "an octave must be an integer"
                                 :value octave))
           (unless (and (keywordp name) (notany #'digit-char-p (symbol-name name)))
             (error 'pitch-error :pitch name
                                 :detail "a spelling is a keyword such as :c, with no octave"))
           ;; validate the spelling by parsing it with a placeholder octave
           (parse-note (intern (format nil "~A0" (symbol-name name)) :keyword))
           (%make-note (symbol-name name) octave))))

(defun degree (n &key (octave 0) mode)
  "Return a degree pitch: degree N (a real; 0 is the root, fractions lie
between degrees in cents) of MODE, OCTAVE periods up. MODE nil means the mode
of the pitch environment it is resolved in.

Examples:
(degree 2)
=> #<DEGREE 2>
(resolve-pitch (degree 2 :mode (mode :major :c4)) (make-pitch-env))
=> 329.6275569128699d0"
  (unless (realp n) (error 'pitch-error :pitch n :detail "a degree must be a real"))
  (unless (integerp octave) (error 'pitch-error :pitch n :detail "an octave must be an integer"
                                                :value octave))
  (unless (or (null mode) (mode-p mode))
    (error 'pitch-error :pitch n :detail "a degree's mode must be a mode or nil" :value mode))
  (%make-degree n octave mode))

(defparameter *chord-functions*
  '(:root :second :third :fourth :fifth :sixth :seventh :ninth :eleventh :thirteenth :bass))

(defun chord-tone (which &key (octave 0) at-octave)
  "Return a chord-tone pitch: a note of the current harmony. WHICH is a
position, an integer counting the chord's notes upwards from the root, 1
(positions past the chord continue an octave up, and 0 and below go down), or
a function: :ROOT, :SECOND, :THIRD, :FOURTH, :FIFTH, :SIXTH, :SEVENTH, :NINTH,
:ELEVENTH, :THIRTEENTH, or :BASS for a slash chord's bass. AT-OCTAVE sets the
root's octave, overriding the chord's; OCTAVE then moves by whole periods.

Examples:
(chord-tone 3)
=> #<CHORD-TONE 3>
(chord-tone :third :octave 1)
=> #<CHORD-TONE :THIRD :OCTAVE 1>"
  (unless (or (integerp which) (member which *chord-functions*))
    (error 'pitch-error :pitch which
                        :detail "a chord tone is an integer position or a function such as :third"))
  (unless (integerp octave)
    (error 'pitch-error :pitch which :detail "an octave must be an integer" :value octave))
  (unless (or (null at-octave) (integerp at-octave))
    (error 'pitch-error :pitch which :detail "AT-OCTAVE must be an integer" :value at-octave))
  (%make-chord-tone which octave at-octave))

(defun check-above (above)
  (unless (or (null above) (pitch-p above))
    (error 'pitch-error :pitch above :detail "ABOVE must be a pitch or nil")))

(defun ratio-pitch (r &key above)
  "Return the pitch a frequency ratio R (a positive real; rationals stay
exact) above the pitch ABOVE, or above the mode root of the pitch environment
when ABOVE is nil.

Examples:
(ratio-pitch 3/2 :above :c4)
=> #<RATIO-PITCH 3/2 :ABOVE :C4>
(resolve-step (ratio-pitch 5/4 :above :c4) (make-pitch-env :scale :just-c))
=> 64"
  (unless (and (realp r) (plusp r))
    (error 'pitch-error :pitch r :detail "a ratio must be a positive real"))
  (check-above above)
  (%make-ratio r above))

(defun cents (c &key above)
  "Return the pitch C cents (a real) above the pitch ABOVE, or above the mode
root of the pitch environment when ABOVE is nil.

Examples:
(resolve-pitch (cents 1200 :above :a4) (make-pitch-env))
=> 880.0d0"
  (unless (realp c) (error 'pitch-error :pitch c :detail "cents must be a real"))
  (check-above above)
  (%make-cents c above))

(defun midi (n)
  "Return the pitch of MIDI note number N, a real (fractions allowed): step N
of the pitch environment's scale, 12-EDO at A = 440 Hz when none is set.

Examples:
(resolve-pitch (midi 69) (make-pitch-env))
=> 440.0d0"
  (unless (realp n) (error 'pitch-error :pitch n :detail "a MIDI note must be a real"))
  (%make-midi n))

(defun hz (f)
  "Return the pitch of the frequency F in Hz, a positive real. Transposition
in the pitch environment does not move it.

Examples:
(resolve-pitch (hz 300) (make-pitch-env :transpose 12))
=> 300.0d0"
  (unless (and (realp f) (plusp f))
    (error 'pitch-error :pitch f :detail "a frequency must be a positive real"))
  (%make-hz f))

(defun pitch+ (pitch n)
  "Return PITCH moved by the real N in its own unit: degrees for a degree,
positions for a chord tone given by position, semitones (steps) for a MIDI
pitch, cents for a cents pitch. Note names, functional chord tones, ratio
pitches and frequencies signal SCALE-ERROR, since no unit is implied.

Examples:
(pitch+ (degree 0) 2)
=> #<DEGREE 2>
(pitch+ (midi 60) -12)
=> #<MIDI 48>
(handler-case (pitch+ :c4 1) (scale-error () :signalled))
=> :SIGNALLED"
  (unless (realp n) (error 'scale-error :detail "a pitch moves by a real" :value n))
  (typecase pitch
    (%degree (%make-degree (+ (%degree-n pitch) n) (%degree-octave pitch) (%degree-mode pitch)))
    (%chord-tone
     (unless (and (integerp (%chord-tone-which pitch)) (integerp n))
       (error 'scale-error :detail "only a chord tone by position moves, by a whole number"
                           :value (list pitch n)))
     (%make-chord-tone (+ (%chord-tone-which pitch) n) (%chord-tone-octave pitch)
                       (%chord-tone-at-octave pitch)))
    (%midi (%make-midi (+ (%midi-n pitch) n)))
    (%cents (%make-cents (+ (%cents-c pitch) n) (%cents-above pitch)))
    (t (error 'scale-error
              :detail "this pitch has no unit to move by a number (use a degree, MIDI or cents pitch)"
              :value (list pitch n)))))

(defun pitch= (a b)
  "Return true when the pitches A and B are the same symbolic pitch: the same
kind, with numbers compared by eql (so 2 and 2.0 differ) and modes and
pitches inside compared in the same way. Note keywords compare by eq.

Examples:
(pitch= (degree 2) (degree 2))
=> T
(pitch= (degree 2) (degree 2.0))
=> NIL
(pitch= :c4 :c4)
=> T"
  (labels ((same (x y)
             (cond ((and (numberp x) (numberp y)) (eql x y))
                   ((and (stringp x) (stringp y)) (string= x y))
                   ((or (pitch-p x) (pitch-p y)) (and (pitch-p x) (pitch-p y) (pitch= x y)))
                   (t (equalp x y)))))
    (and (eq (type-of a) (type-of b))
         (typecase a
           (keyword (eq a b))
           (%note (and (same (%note-spelling a) (%note-spelling b)) (same (%note-octave a) (%note-octave b))))
           (%degree (and (same (%degree-n a) (%degree-n b)) (same (%degree-octave a) (%degree-octave b))
                         (same (%degree-mode a) (%degree-mode b))))
           (%chord-tone (and (same (%chord-tone-which a) (%chord-tone-which b))
                             (same (%chord-tone-octave a) (%chord-tone-octave b))
                             (same (%chord-tone-at-octave a) (%chord-tone-at-octave b))))
           (%ratio (and (same (%ratio-r a) (%ratio-r b)) (same (%ratio-above a) (%ratio-above b))))
           (%cents (and (same (%cents-c a) (%cents-c b)) (same (%cents-above a) (%cents-above b))))
           (%midi (same (%midi-n a) (%midi-n b)))
           (%hz (same (%hz-f a) (%hz-f b)))
           (t nil)))))
