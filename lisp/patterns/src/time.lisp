;;;; Exact time, the context and the cycle API.

(in-package #:nami-patterns)

(defun check-time (x)
  "Return X when it is an exact rational, else signal time-not-rational."
  (cond ((typep x 'rational) x)
        ((and (floatp x) (or (sb-ext:float-infinity-p x) (sb-ext:float-nan-p x)))
         (error 'time-not-rational
                :value x
                :detail (format nil "time must be an exact rational, got ~S" x)))
        ((floatp x)
         (error 'time-not-rational
                :value x
                :detail (format nil "time must be an exact rational: use ~A, not ~A"
                                (rationalize x) x)))
        (t (error 'time-not-rational
                  :value x
                  :detail (format nil "time must be an exact rational, got ~S" x)))))

(defstruct (context (:constructor %make-context (cycle seed pass loop))
                    (:copier nil))
  (cycle 4 :read-only t)
  (seed 0 :read-only t)
  (pass 0 :read-only t)
  (loop nil :read-only t))

(setf (documentation 'context-cycle 'function)
      "The context's cycle length in beats (a positive rational), or :free."
      (documentation 'context-seed 'function)
      "The context's random seed, an integer."
      (documentation 'context-pass 'function)
      "The context's pass number, an integer >= 0."
      (documentation 'context-loop 'function)
      "The context's loop region, nil or a cons (start . end) of beats.")

(defun make-context (&key (cycle 4) (seed 0) (pass 0) loop)
  "A query context. CYCLE is a positive rational number of beats or :free,
SEED an integer, PASS an integer >= 0, LOOP nil or a cons of rationals
(start . end) with start < end."
  (unless (eq cycle :free)
    (check-time cycle)
    (unless (plusp cycle)
      (error 'bad-span :value cycle
                       :detail "cycle length must be a positive rational or :free")))
  (unless (integerp seed)
    (error 'pattern-error :value seed :detail "seed must be an integer"))
  (unless (and (integerp pass) (>= pass 0))
    (error 'pattern-error :value pass :detail "pass must be an integer >= 0"))
  (when loop
    (unless (consp loop)
      (error 'pattern-error :value loop
                            :detail "loop must be nil or a cons (start . end)"))
    (check-time (car loop))
    (check-time (cdr loop))
    (unless (< (car loop) (cdr loop))
      (error 'bad-span :start (car loop) :end (cdr loop) :value loop
                       :detail "loop start must be before loop end")))
  (%make-context cycle seed pass loop))

(defun context-with (ctx &key (cycle (context-cycle ctx)) (seed (context-seed ctx))
                           (pass (context-pass ctx)) (loop (context-loop ctx)))
  "A copy of CTX with the given slots changed."
  (make-context :cycle cycle :seed seed :pass pass :loop loop))

(defun cycle-length (ctx)
  (let ((c (context-cycle ctx)))
    (when (eq c :free)
      (error 'no-cycle :context ctx
                       :detail "this context has a free cycle (:free): there is no cycle to measure"))
    c))

(defun cycle-of (ctx time)
  "The integer index of the cycle containing TIME."
  (values (floor (check-time time) (cycle-length ctx))))

(defun check-cycle-index (n)
  (unless (integerp n)
    (error 'pattern-error :value n
                          :detail (format nil "a cycle index must be an integer, got ~S" n)))
  n)

(defun cycle-start (ctx n)
  "The start, in beats, of cycle N, an integer."
  (* (check-cycle-index n) (cycle-length ctx)))

(defun cycle-end (ctx n)
  "The end, in beats, of cycle N, an integer."
  (* (1+ (check-cycle-index n)) (cycle-length ctx)))

(defun cycle-length-of (ctx n)
  "The length in beats of cycle N, found through cycle-start and cycle-end."
  (- (cycle-end ctx n) (cycle-start ctx n)))

(defun map-cycles (fn ctx start end)
  "Call (FN n s e) for each cycle piece of [START, END), in order."
  (check-time start)
  (check-time end)
  (let ((len (cycle-length ctx)))
    (loop with n = (floor start len)
          for cs = (* n len)
          while (< cs end)
          do (funcall fn n (max start cs) (min end (+ cs len)))
             (incf n))))
