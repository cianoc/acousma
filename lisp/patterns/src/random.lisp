;;;; Signals and seeded randomness.
;;;;
;;;; A signal is a continuous pattern: it has no whole, and emits one event
;;;; per cycle piece of the queried span, with the value at the piece's
;;;; midpoint. A zero-width query [t, t] (the internal sampling convention)
;;;; emits exactly one event, the value at t, even on a cycle boundary.
;;;; Randomness is a pure hash of (seed, pass, time, salt), so it does not
;;;; depend on the order or the splitting of queries.

(in-package #:nami-patterns)

;;; The hash

(defconstant +m64+ #xFFFFFFFFFFFFFFFF)

(declaim (inline mix64 hash-step))
(defun mix64 (z)
  "The splitmix64 finaliser."
  (declare (type (unsigned-byte 64) z))
  (setf z (logand (* (logxor z (ash z -30)) #xbf58476d1ce4e5b9) +m64+))
  (setf z (logand (* (logxor z (ash z -27)) #x94d049bb133111eb) +m64+))
  (logxor z (ash z -31)))

(defun hash-step (h x)
  (declare (type (unsigned-byte 64) h)
           (type integer x))
  (mix64 (logand (+ (logxor h (logand x +m64+)) #x9e3779b97f4a7c15) +m64+)))

(defun rand-at (seed pass time salt)
  "A double-float in [0, 1), a pure hash of the integers SEED, PASS and SALT
and the rational TIME. A negative integer counts as its two's complement."
  (check-time time)
  (let ((h (mix64 (logand seed +m64+))))
    (setf h (hash-step h salt))
    (setf h (hash-step h pass))
    (setf h (hash-step h (numerator time)))
    (setf h (hash-step h (denominator time)))
    (* (ash h -11) (scale-float 1d0 -53))))

;;; Continuous patterns

(defun continuous (value-fn)
  "A continuous pattern whose value over a piece of a cycle is (VALUE-FN ctx
mid), MID being the piece's midpoint (the point itself for a zero-width
query). Emits in query order."
  (declare (type function value-fn))
  (%make-pattern
   (lambda (start end ctx emit)
     (if (= start end)
         (funcall emit nil nil start end (funcall value-fn ctx start))
         (map-cycles (lambda (n s e)
                       (declare (ignore n))
                       (funcall emit nil nil s e
                                (funcall value-fn ctx (/ (+ s e) 2))))
                     ctx start end)))
   nil t))

(defun cycle-position (ctx time)
  "The cycle number of TIME and its exact position within the cycle, [0, 1)."
  (let ((n (cycle-of ctx time)))
    (values n (/ (- time (cycle-start ctx n)) (cycle-length-of ctx n)))))

(defun signal-pattern (fn)
  "A signal: the continuous pattern of (FN x) at the position x in the cycle."
  (declare (type function fn))
  (continuous (lambda (ctx time)
                (funcall fn (nth-value 1 (cycle-position ctx time))))))

(defun %sine (x)
  (/ (+ 1d0 (sin (* 2 pi (coerce x 'double-float)))) 2))

(sb-ext:define-load-time-global +saw+
    (signal-pattern (lambda (x) (coerce x 'double-float))))
(sb-ext:define-load-time-global +isaw+
    (signal-pattern (lambda (x) (coerce (- 1 x) 'double-float))))
(sb-ext:define-load-time-global +sine+
    (signal-pattern #'%sine))
(sb-ext:define-load-time-global +cosine+
    ;; as in Tidal, sine delayed by a quarter cycle
    (signal-pattern (lambda (x) (%sine (- x 1/4)))))
(sb-ext:define-load-time-global +tri+
    (signal-pattern (lambda (x)
                      (coerce (if (< x 1/2) (* 2 x) (- 2 (* 2 x))) 'double-float))))
(sb-ext:define-load-time-global +square+
    (signal-pattern (lambda (x) (if (< x 1/2) 0d0 1d0))))

(define-symbol-macro saw +saw+)
(define-symbol-macro isaw +isaw+)
(define-symbol-macro sine +sine+)
(define-symbol-macro cosine +cosine+)
(define-symbol-macro tri +tri+)
(define-symbol-macro square +square+)

;;; Random patterns

(defun maybe-repeat (p repeat-each-pass)
  (if repeat-each-pass (repeat-each-pass p) p))

(defun rand (&key (salt 0) repeat-each-pass)
  "A continuous pattern of doubles in [0, 1): at the midpoint t of an event's
part, (rand-at seed pass t salt) with seed and pass from the context. With
REPEAT-EACH-PASS every pass gives the values of pass 0."
  (maybe-repeat
   (continuous (lambda (ctx time)
                 (rand-at (context-seed ctx) (context-pass ctx) time salt)))
   repeat-each-pass))

(defun irand (n &key (salt 0) repeat-each-pass)
  "A continuous pattern of random integers in [0, N)."
  (unless (and (integerp n) (plusp n))
    (error 'pattern-error :value n :detail "irand needs a positive integer"))
  (pmap (lambda (r) (floor (* r n)))
        (rand :salt salt :repeat-each-pass repeat-each-pass)))

(defun choose (list &key (salt 0) repeat-each-pass)
  "A continuous pattern choosing at random among the values of LIST."
  (let ((v (coerce list 'simple-vector)))
    (when (zerop (length v))
      (error 'pattern-error :value list :detail "choose needs a non-empty list"))
    (map nil #'check-value v)
    (pmap (lambda (r) (svref v (floor (* r (length v)))))
          (rand :salt salt :repeat-each-pass repeat-each-pass))))

(defun smoothstep (x)
  (* x x x (+ (* x (- (* 6 x) 15)) 10)))

(defun perlin (&key (salt 0) repeat-each-pass)
  "Smooth noise: random values at the cycle starts, joined with the
smoothstep 6x^5 - 15x^4 + 10x^3."
  (maybe-repeat
   (continuous
    (lambda (ctx time)
      (multiple-value-bind (n x) (cycle-position ctx time)
        (let* ((seed (context-seed ctx))
               (pass (context-pass ctx))
               (a (rand-at seed pass (cycle-start ctx n) salt))
               (b (rand-at seed pass (cycle-start ctx (1+ n)) salt)))
          (+ a (* (smoothstep (coerce x 'double-float)) (- b a)))))))
   repeat-each-pass))

;;; Sampling and ranges

(defun segment (n p)
  "P sampled N times per cycle, each sample at the midpoint of its slot."
  (combine (lambda (a b) (declare (ignore a)) b)
           (fast n (pure nil)) p :structure :left))

(defun range (lo hi p)
  "P scaled from [0, 1) to [LO, HI): p * (hi - lo) + lo. LO and HI are numbers
or patterns. With numbers, the structure of P is kept exactly and continuous
patterns stay continuous at every point (including a zero-width query on a
cycle boundary)."
  (if (or (pattern-p lo) (pattern-p hi))
      (p+ (p* p (p- hi lo) :structure :left) lo :structure :left)
      (let ((width (- hi lo)))
        (pmap (lambda (v) (value-op #'+ (value-op #'* v width) lo)) p))))

;;; Degrading

(defun degrade-where (keep-p p salt repeat-each-pass)
  "The events of P for which (KEEP-P r) is true, r being the hash at the
midpoint of the event's whole (its part, if continuous)."
  (let ((p (to-pattern p)))
    (maybe-repeat
     (%make-pattern
      (lambda (start end ctx emit)
        (let ((seed (context-seed ctx))
              (pass (context-pass ctx)))
          (%query p start end ctx
                  (lambda (ws we ps pe v)
                    (when (funcall keep-p
                                   (rand-at seed pass (/ (+ (or ws ps) (or we pe)) 2)
                                            salt))
                      (funcall emit ws we ps pe v))))))
      nil (pattern-ordered p))
     repeat-each-pass)))

(defun degrade-by (x p &key (salt 0) repeat-each-pass)
  "The events of P whose random value is at least X: each event is dropped
with probability X."
  (degrade-where (lambda (r) (>= r x)) p salt repeat-each-pass))

(defun undegrade-by (x p &key (salt 0) repeat-each-pass)
  "The events of P that degrade-by with the same X and SALT drops."
  (degrade-where (lambda (r) (< r x)) p salt repeat-each-pass))

(defun sometimes-by (x fn p &key (salt 0) repeat-each-pass)
  "P, with FN applied to the events chosen with probability X. With
REPEAT-EACH-PASS the whole result, FN's output included, repeats pass 0."
  (maybe-repeat (stack (degrade-by x p :salt salt)
                       (funcall fn (undegrade-by x p :salt salt)))
                repeat-each-pass))

(defmacro define-sometimes (name x doc)
  `(defun ,name (fn p &key (salt 0) repeat-each-pass)
     ,doc
     (sometimes-by ,x fn p :salt salt :repeat-each-pass repeat-each-pass)))

(define-sometimes sometimes 1/2 "FN applied to each event with probability 1/2.")
(define-sometimes often 3/4 "FN applied to each event with probability 3/4.")
(define-sometimes rarely 1/4 "FN applied to each event with probability 1/4.")
(define-sometimes almost-never 1/10 "FN applied to each event with probability 1/10.")
(define-sometimes almost-always 9/10 "FN applied to each event with probability 9/10.")

(defun some-cycles-by (x fn p &key (salt 0) repeat-each-pass)
  "P, with FN applied to whole cycles: cycle n is transformed when the hash at
its start is below X."
  (let* ((p (to-pattern p))
         (q (to-pattern (funcall fn p))))
    (maybe-repeat
     (%make-pattern
      (lambda (start end ctx emit)
        (let ((seed (context-seed ctx))
              (pass (context-pass ctx)))
          (map-cycles
           (lambda (n s e)
             (%query (if (< (rand-at seed pass (cycle-start ctx n) salt) x) q p)
                     s e ctx emit))
           ctx start end)))
      nil (and (pattern-ordered p) (pattern-ordered q)))
     repeat-each-pass)))

(setf (documentation 'saw 'variable)
      "A continuous pattern rising from 0 to 1 over each cycle."
      (documentation 'isaw 'variable)
      "A continuous pattern falling from 1 to 0 over each cycle."
      (documentation 'sine 'variable)
      "A continuous sine wave between 0 and 1: 0.5 at the start of the cycle,
peaking at a quarter."
      (documentation 'cosine 'variable)
      "A continuous cosine wave between 0 and 1: sine delayed by a quarter
cycle, as in Tidal."
      (documentation 'tri 'variable)
      "A continuous triangle wave: 0 rising to 1 at mid-cycle and back to 0."
      (documentation 'square 'variable)
      "A continuous square wave: 0 in the first half of each cycle, 1 in the
second.")
