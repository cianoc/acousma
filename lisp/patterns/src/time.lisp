;;;; Exact time, the context and the cycle API.

(in-package #:nami-patterns)

(defun check-time (x)
  "Return X when it is an exact rational, else signal TIME-NOT-RATIONAL.
A float, infinity, NaN or non-number is not a time; for a finite float the
detail names the rational to write instead.

Examples:
(check-time 3/2)
=> 3/2
(handler-case (check-time 0.5) (time-not-rational () :signalled))
=> :SIGNALLED"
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

(defstruct (context (:constructor %make-context (cycle seed pass loop salt timeline &optional cycle-explicit))
                    (:copier nil))
  (cycle 4 :read-only t)
  (seed 0 :read-only t)
  (pass 0 :read-only t)
  (loop nil :read-only t)
  (salt 0 :read-only t)
  (timeline nil :read-only t)
  (cycle-explicit nil :read-only t))

(setf (documentation 'context-cycle 'function)
      "The context's cycle length in beats (a positive rational), :bar, or :free.

Examples:
(context-cycle (make-context))
=> 4
(context-cycle (make-context :cycle :free))
=> :FREE"
      (documentation 'context-seed 'function)
      "The context's random seed, an integer; 0 for a context made without one.

Examples:
(context-seed (make-context))
=> 0
(context-seed (make-context :seed 7))
=> 7"
      (documentation 'context-pass 'function)
      "The context's pass number, an integer >= 0; 0 for a context made without
one.

Examples:
(context-pass (make-context))
=> 0
(context-pass (make-context :pass 2))
=> 2"
      (documentation 'context-loop 'function)
      "The context's loop region, nil or a cons (start . end) of beats.

Examples:
(context-loop (make-context :loop '(0 . 8)))
=> (0 . 8)
(context-loop (make-context))
=> NIL"
      (documentation 'context-salt 'function)
      "The context's integer salt (for example a player's :salt); 0 by default.

Examples:
(context-salt (make-context))
=> 0
(context-salt (make-context :salt 3))
=> 3"
      (documentation 'context-timeline 'function)
      "The immutable TIMELINE-SNAPSHOT bound to CTX, or NIL.

Examples:
(context-timeline (make-context))
=> NIL
(timeline-snapshot-p (context-timeline (make-context :timeline (make-timeline))))
=> T")

(defun make-context (&key (cycle 4 cycle-p) (seed 0) (pass 0) loop (salt 0) timeline)
  "Return a query context. CYCLE is a positive rational number of beats, :BAR
(default when TIMELINE is given), or :FREE; SEED an integer; PASS an integer
>= 0; LOOP nil or a cons of rationals (start . end) with start < end; SALT an
integer (default 0); and TIMELINE a TIMELINE or TIMELINE-SNAPSHOT (captured as
an immutable snapshot). Defaults without TIMELINE are a 4-beat cycle, seed 0,
pass 0, no loop, salt 0, and no timeline.

Examples:
(context-cycle (make-context :cycle 2))
=> 2
(context-cycle (make-context :timeline (make-timeline)))
=> :BAR
(handler-case (make-context :cycle 0) (bad-span () :signalled))
=> :SIGNALLED"
  (let* ((snap (and timeline (timeline-snapshot timeline)))
         (cycle (if (and snap (not cycle-p)) :bar cycle)))
    (cond
      ((eq cycle :free) nil)
      ((eq cycle :bar)
       (unless snap
         (error 'pattern-error :value cycle
                               :detail "cycle :bar requires a :timeline")))
      (t
       (check-time cycle)
       (unless (plusp cycle)
         (error 'bad-span :value cycle
                          :detail "cycle length must be a positive rational, :bar, or :free"))))
    (unless (integerp seed)
      (error 'pattern-error :value seed :detail "seed must be an integer"))
    (unless (and (integerp pass) (>= pass 0))
      (error 'pattern-error :value pass :detail "pass must be an integer >= 0"))
    (unless (integerp salt)
      (error 'pattern-error :value salt :detail "salt must be an integer"))
    (when loop
      (unless (consp loop)
        (error 'pattern-error :value loop
                              :detail "loop must be nil or a cons (start . end)"))
      (check-time (car loop))
      (check-time (cdr loop))
      (unless (< (car loop) (cdr loop))
        (error 'bad-span :start (car loop) :end (cdr loop) :value loop
                         :detail "loop start must be before loop end")))
    (%make-context cycle seed pass loop salt snap cycle-p)))

(defun context-with (ctx &key (cycle (context-cycle ctx) cycle-p) (seed (context-seed ctx))
                           (pass (context-pass ctx)) (loop (context-loop ctx))
                           (salt (context-salt ctx)) (timeline (context-timeline ctx)))
  "Return a copy of CTX with the given slots changed. Slots not given keep
their value in CTX; the new values are checked as by MAKE-CONTEXT.

Examples:
(context-cycle (context-with (make-context) :cycle 2))
=> 2
(context-seed (context-with (make-context :seed 5) :cycle 2))
=> 5"
  (let ((nctx (make-context :cycle cycle :seed seed :pass pass :loop loop :salt salt :timeline timeline)))
    (if (or cycle-p (not (context-cycle-explicit ctx)))
        nctx
        (%make-context (context-cycle nctx) (context-seed nctx) (context-pass nctx)
                       (context-loop nctx) (context-salt nctx) (context-timeline nctx)
                       nil))))

(defun cycle-length (ctx)
  (let ((c (context-cycle ctx)))
    (when (eq c :free)
      (error 'no-cycle :context ctx
                       :detail "this context has a free cycle (:free): there is no cycle to measure"))
    c))

(defun bar-index->beats (snap bar-num)
  "Convert any integer BAR-NUM (1-based, including <= 0 for negative cycles)
to its start beat on SNAP."
  (let* ((segs (effective-meter-segments snap))
         (chosen (first segs)))
    (when (> bar-num 1)
      (dolist (seg segs)
        (when (<= (first seg) bar-num)
          (setf chosen seg))))
    (destructuring-bind (sbar sbeat blen m) chosen
      (declare (ignore m))
      (+ sbeat (* (- bar-num sbar) blen)))))

(defun cycle-of (ctx time)
  "Return the integer index of the cycle of CTX containing TIME, a rational.
Cycles are numbered from 0. Signal NO-CYCLE when the cycle of CTX is :free.

Examples:
(cycle-of (make-context) 9)
=> 2
(cycle-of (make-context :cycle 1) -1/2)
=> -1"
  (let ((c (cycle-length ctx)))
    (if (eq c :bar)
        (1- (snap-beats->bar-info (context-timeline ctx) (check-time time)))
        (values (floor (check-time time) c)))))

(defun check-cycle-index (n)
  (unless (integerp n)
    (error 'pattern-error :value n
                          :detail (format nil "a cycle index must be an integer, got ~S" n)))
  n)

(defun cycle-start (ctx n)
  "Return the start, in beats, of cycle N, an integer (numbered from 0), in CTX.

Examples:
(cycle-start (make-context) 2)
=> 8
(cycle-start (make-context :cycle 3/2) 2)
=> 3"
  (let ((c (cycle-length ctx))
        (idx (check-cycle-index n)))
    (if (eq c :bar)
        (bar-index->beats (context-timeline ctx) (1+ idx))
        (* idx c))))

(defun cycle-end (ctx n)
  "Return the end, in beats, of cycle N, an integer (numbered from 0), in CTX.

Examples:
(cycle-end (make-context) 2)
=> 12"
  (let ((c (cycle-length ctx))
        (idx (check-cycle-index n)))
    (if (eq c :bar)
        (bar-index->beats (context-timeline ctx) (+ 2 idx))
        (* (1+ idx) c))))

(defun cycle-length-of (ctx n)
  "The length in beats of cycle N, found through cycle-start and cycle-end."
  (- (cycle-end ctx n) (cycle-start ctx n)))

(defun map-cycles (fn ctx start end)
  "Call (FN n s e) for each cycle piece of [START, END) in CTX, in order. N is
the cycle's index (numbered from 0); S and E are the piece's bounds, the part
of the cycle inside the span. START and END must be rationals. Return nil.

Examples:
(let ((pieces '()))
  (map-cycles (lambda (n s e) (push (list n s e) pieces)) (make-context) 2 9)
  (nreverse pieces))
=> ((0 2 4) (1 4 8) (2 8 9))"
  (check-time start)
  (check-time end)
  (let ((len (cycle-length ctx)))
    (if (eq len :bar)
        (let ((tl (context-timeline ctx)))
          (loop with n = (1- (snap-beats->bar-info tl start))
                for cs = (bar-index->beats tl (1+ n))
                for ce = (bar-index->beats tl (+ 2 n))
                while (< cs end)
                do (funcall fn n (max start cs) (min end ce))
                   (incf n)))
        (loop with n = (floor start len)
              for cs = (* n len)
              while (< cs end)
              do (funcall fn n (max start cs) (min end (+ cs len)))
                 (incf n)))))
