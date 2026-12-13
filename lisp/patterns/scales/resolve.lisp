;;;; Resolving symbolic pitch against a pitch environment.

(in-package #:nami-scales)

(defstruct (pitch-env (:constructor %make-pitch-env (scale mode harmony transpose))
                      (:copier nil))
  (scale nil :read-only t)
  (mode nil :read-only t)
  (harmony nil :read-only t)
  (transpose 0 :read-only t))

(defmethod print-object ((e pitch-env) stream)
  (print-unreadable-object (e stream :type t)
    (format stream "~@[scale ~S ~]~@[mode ~S ~]~@[harmony ~S ~]transpose ~S"
            (and (pitch-env-scale e) (scale-name (pitch-env-scale e)))
            (and (pitch-env-mode e) (mode-name (pitch-env-mode e)))
            (pitch-env-harmony e) (pitch-env-transpose e))))

(setf (documentation 'pitch-env 'type)
      "A pitch environment: the scale, mode, harmony and transposition that
symbolic pitches resolve against. Until timelines exist it is given
explicitly; later the timeline builds one at each event's position. Make one
with MAKE-PITCH-ENV.

Examples:
(typep (make-pitch-env) 'pitch-env)
=> T")

(setf (documentation 'pitch-env-p 'function)
      "Return true when X is a PITCH-ENV.

Examples:
(pitch-env-p (make-pitch-env :scale :just-c))
=> T")

(defun make-pitch-env (&key scale mode harmony (transpose 0))
  "Return a PITCH-ENV. SCALE is a scale or a registered scale's name, or nil
(then the mode's scale, else :12-EDO-A440, serves note names and MIDI
numbers). MODE is a MODE or nil, for degrees. HARMONY is a CHORD, a chord
symbol keyword, or nil, for chord tones. TRANSPOSE moves every pitch but a
frequency: a real number of steps, or a pitch made by RATIO-PITCH or CENTS
with no ABOVE, as an interval.

Examples:
(resolve-pitch :a4 (make-pitch-env :transpose 12))
=> 880.0d0
(resolve-pitch :a4 (make-pitch-env :transpose (ratio-pitch 3/2)))
=> 660.0d0"
  (let ((scale (and scale (find-scale scale)))
        (harmony (if (keywordp harmony) (chord harmony) harmony)))
    (unless (or (null mode) (mode-p mode))
      (error 'scale-error :detail "MODE must be a mode or nil" :value mode))
    (unless (or (null harmony) (chord-p harmony))
      (error 'scale-error :detail "HARMONY must be a chord, a chord symbol or nil" :value harmony))
    (unless (or (realp transpose)
                (and (typep transpose '(or %ratio %cents))
                     (null (if (%ratio-p transpose) (%ratio-above transpose) (%cents-above transpose)))))
      (error 'scale-error :detail "TRANSPOSE is a number of steps, or RATIO-PITCH or CENTS with no :above"
                          :value transpose))
    (%make-pitch-env scale mode harmony transpose)))

(defun env-scale (env)
  (or (pitch-env-scale env)
      (and (pitch-env-mode env) (mode-scale (pitch-env-mode env)))
      (find-scale :12-edo-a440)))

(defun missing (pitch what detail)
  (error 'pitch-error :pitch pitch :missing what :detail detail))

(defun naming-of (scale pitch)
  (or (scale-naming scale)
      (missing pitch :spelling
               (format nil "scale ~S has no note names" (scale-name scale)))))

(defun spelled-step (scale spelling octave pitch)
  "The step of SPELLING (a string, no octave) in OCTAVE (any integer)."
  (let* ((naming (naming-of scale pitch))
         (n (tuning-size (scale-tuning scale)))
         (table (scale-spellings scale)))
    (+ (* (1+ octave) n)
       (or (gethash spelling table)
           (setf (gethash spelling table)
                 (spelling-offset naming pitch spelling (tuning-name (scale-tuning scale))))))))

(defun exact-step (scale ratio)
  "The integer step whose ratio to the reference is exactly RATIO (a
rational), or nil."
  (let ((guess (nearest-note scale (* (scale-reference-freq scale) (float ratio 1d0)))))
    (loop for k from (1- guess) to (1+ guess)
          for r = (step-ratio scale k)
          when (and (rationalp r) (= r ratio)) return k)))

(defun freq-step (scale freq)
  "The real step of SCALE that sounds at FREQ (Hz), interpolated in cents."
  (let* ((tuning (scale-tuning scale))
         (target (freq-cents scale freq))
         (s (nearest-note scale freq)))
    (if (= target (tuning-step-cents tuning s))
        s
        (let ((lo (if (< target (tuning-step-cents tuning s)) (1- s) s)))
          (cents-to-step tuning target lo (1+ lo))))))

(defun ratio-step (scale base-step r)
  "The step R (a ratio) above BASE-STEP: exact when possible."
  (let ((base (if (integerp base-step) (step-ratio scale base-step) nil)))
    (or (and (rationalp base) (rationalp r) (exact-step scale (* base r)))
        (freq-step scale (* (step-freq scale base-step) (float r 1d0))))))

(defun chord-root-step (chord scale pitch at-octave)
  (let ((root (chord-root chord)))
    (if (integerp root)
        root
        (let ((octave (or at-octave (chord-octave chord))))
          (unless octave
            (missing pitch :octave
                     "the chord's root has no octave: give the chord :octave, or the chord tone :at-octave"))
          (spelled-step scale (symbol-name root) octave pitch)))))

(defun member-offset (scale member pitch)
  "Steps above the root of a chord MEMBER (function . interval)."
  (let ((interval (cdr member)))
    (if (integerp interval)
        interval
        (let ((naming (naming-of scale pitch)))
          (unless (eq (first naming) :fifths)
            (missing pitch :spelling "a chord symbol needs a scale named by fifths"))
          (destructuring-bind (n fifth ups) (rest naming)
            (declare (ignore ups))
            (+ (mod (* (car interval) fifth) n) (* (cdr interval) n)))))))

(defun chord-tone-step (pitch env)
  (let* ((chord (or (pitch-env-harmony env)
                    (missing pitch :harmony "a chord tone needs a harmony in the pitch environment")))
         (scale (env-scale env))
         (n (tuning-size (scale-tuning scale)))
         (root (chord-root-step chord scale pitch (%chord-tone-at-octave pitch)))
         (members (chord-members chord))
         (which (%chord-tone-which pitch))
         (shift (* n (%chord-tone-octave pitch))))
    (+ shift
       (cond ((integerp which)
              ;; each pass through the members starts a whole number of
              ;; periods above the last, clear of the chord's top member
              (multiple-value-bind (q r) (floor (1- which) (length members))
                (let ((span (* n (ceiling (1+ (loop for m across members
                                                     maximize (member-offset scale m pitch)))
                                          n))))
                  (+ root (* q span) (member-offset scale (svref members r) pitch)))))
             ((eq which :bass)
              (let ((bass (or (chord-bass chord)
                              (missing pitch :function "this chord has no bass (it is not a slash chord)"))))
                (let ((b (spelled-step scale (symbol-name bass) 0 pitch)))
                  ;; the bass is the nearest step of its spelling below the root
                  (- b (* n (ceiling (- b root -1) n))))))
             (t
              (let ((m (find which members :key #'car)))
                (unless m
                  (missing pitch :function
                           (format nil "chord ~S has no ~(~A~)" (or (chord-symbol chord) (chord-root chord))
                                   which)))
                (+ root (member-offset scale m pitch))))))))

(defun base-step (pitch env)
  "(values step scale freq-or-nil) of PITCH before transposition."
  (etypecase pitch
    (keyword
     (let ((scale (env-scale env)))
       (values (note-step scale pitch) scale nil)))
    (%note
     (let ((scale (env-scale env)))
       (values (spelled-step scale (%note-spelling pitch) (%note-octave pitch) pitch) scale nil)))
    (%midi
     (values (%midi-n pitch) (env-scale env) nil))
    (%hz
     ;; the step is worked out only when asked for (RESOLVE-STEP), since
     ;; resolving to Hz does not need it
     (let ((f (%hz-f pitch)))
       (values nil (env-scale env) (if (typep f 'double-float) f (float f 1d0)))))
    (%degree
     (let ((mode (or (%degree-mode pitch) (pitch-env-mode env)
                     (missing pitch :mode "a degree needs a mode: give one to DEGREE or in the pitch environment"))))
       (values (degree-step mode (%degree-n pitch) :octave (%degree-octave pitch))
               (mode-scale mode) nil)))
    (%chord-tone
     (values (chord-tone-step pitch env) (env-scale env) nil))
    ((or %ratio %cents)
     (let ((above (if (%ratio-p pitch) (%ratio-above pitch) (%cents-above pitch))))
       (multiple-value-bind (step scale)
           (if above
               (multiple-value-bind (s sc f) (base-step above env)
                 (values (or s (freq-step sc f)) sc))
               (let ((mode (or (pitch-env-mode env)
                               (missing pitch :mode "a ratio or cents pitch with no :above is measured from the mode root"))))
                 (values (mode-root-step mode) (mode-scale mode))))
         (if (%ratio-p pitch)
             (let ((r (%ratio-r pitch)))
               (values (ratio-step scale step r) scale
                       (* (step-freq scale step) (float r 1d0))))
             (let ((f (* (step-freq scale step) (cents->ratio (%cents-c pitch)))))
               (values (freq-step scale f) scale f))))))))

(defun %resolve (pitch env)
  "(values step scale freq-or-nil) of PITCH in ENV, transposed."
  (unless (pitch-env-p env)
    (error 'scale-error :detail "resolution needs a pitch environment (MAKE-PITCH-ENV)" :value env))
  (unless (pitch-p pitch)
    (error 'pitch-error :pitch pitch :detail "not a pitch"))
  (multiple-value-bind (step scale freq) (base-step pitch env)
    (let ((tr (pitch-env-transpose env)))
      (cond ((or (%hz-p pitch) (eql tr 0)) (values step scale freq))
            ((realp tr) (values (+ step tr) scale nil))
            ((%ratio-p tr)
             (values (ratio-step scale step (%ratio-r tr)) scale
                     (* (or freq (step-freq scale step)) (float (%ratio-r tr) 1d0))))
            (t (let ((f (* (or freq (step-freq scale step)) (cents->ratio (%cents-c tr)))))
                 (values (freq-step scale f) scale f)))))))

(defun resolve-step (pitch env)
  "Return the step that PITCH resolves to in the pitch environment ENV, and
the scale it is a step of, as two values. The step is an integer when the
pitch lands exactly on one (ratio pitches in a rational tuning included), else
a real. A degree uses its mode's scale; other pitches use the environment's
scale (see MAKE-PITCH-ENV). Missing context signals PITCH-ERROR, whose
MISSING names it: :MODE, :HARMONY, :OCTAVE, :FUNCTION or :SPELLING.

Examples:
(resolve-step :c4 (make-pitch-env))
=> 60
(resolve-step (degree 4) (make-pitch-env :mode (mode :minor :a3)))
=> 64
(handler-case (resolve-step (degree 4) (make-pitch-env))
  (pitch-error (c) (pitch-error-missing c)))
=> :MODE"
  (multiple-value-bind (step scale freq) (%resolve pitch env)
    (values (or step (freq-step scale freq)) scale)))

(defun fractional-degree-hz (pitch env)
  "The Hz of PITCH when it is a fractional degree (a double-float, as from a
glide or a signal, or a ratio such as 5/2) in ENV transposed by a whole
number of steps (or none), computed without boxing its step; else nil, and
RESOLVE-PITCH takes the general path, which gives the same result."
  (when (and (%degree-p pitch) (pitch-env-p env))
    (let ((n (%degree-n pitch))
          (tr (pitch-env-transpose env))
          (mode (or (%degree-mode pitch) (pitch-env-mode env))))
      (when (and mode (typep tr 'fixnum) (typep n '(or double-float ratio)))
        (let ((shift (* (%degree-octave pitch) (period-steps mode))))
          (when (typep shift 'fixnum)
            (if (typep n 'double-float)
                (when (typep n '(double-float -1d12 1d12))
                  (fractional-degree-freq mode n shift tr))
                ;; num/den in double-floats is the correctly rounded value,
                ;; as (FLOAT N 1D0) is, but stays unboxed
                (let ((num (numerator n)) (den (denominator n)))
                  (when (and (typep num '(integer #.(- (expt 2 53)) #.(expt 2 53)))
                             (typep den '(integer 1 #.(expt 2 53))))
                    (let ((d (/ (float num 1d0) (float den 1d0))))
                      (when (< -1d12 d 1d12)
                        (fractional-degree-freq mode d shift tr))))))))))))

(defun resolve-pitch (pitch env)
  "Return the frequency in Hz, a double-float, that PITCH resolves to in the
pitch environment ENV (see RESOLVE-STEP for the rules and errors).

Examples:
(resolve-pitch :a4 (make-pitch-env))
=> 440.0d0
(resolve-pitch (chord-tone :third) (make-pitch-env :harmony (chord :a :octave 4)))
=> 554.3652619537442d0
(resolve-pitch (ratio-pitch 3/2 :above :a4) (make-pitch-env))
=> 660.0d0"
  (or (fractional-degree-hz pitch env)
      (multiple-value-bind (step scale freq) (%resolve pitch env)
        (or freq (step-freq scale step)))))
