;;;; Stateful generators: patterns whose next value depends on the last.
;;;;
;;;; An unfold steps a state through the onsets of a structure pattern, in
;;;; onset order, from the start of its region (region-start, or the loop
;;;; start under a loop). Each event's output is computed at its onset; every
;;;; fragment of the event carries it.
;;;;
;;;; Checkpoints: the state at the start of each grid segment is cached, keyed
;;;; by (pass, grid index). The grid is the region start, then each cycle
;;;; start after it (with a :free cycle, each multiple of 16 beats after it).
;;;; Checkpoints of one pass always form a prefix of its grid, so they live in
;;;; a vector. A query starts from the checkpoint at or before its earliest
;;;; onset, filling any missing ones forward one segment at a time. The cache
;;;; never changes a result: it holds only states the replay would compute.
;;;;
;;;; Under a loop (ls . le) (spec note 7) the region is [ls, le), every
;;;; queried position must lie inside it, and passes run in order: pass p
;;;; starts from the state at the end of pass p - 1, and replays with pass p's
;;;; context. With repeat-each-pass every pass is pass 0, starting from init.

(in-package #:nami-patterns)

;;; Checkpoint spacing, in beats, for a :free cycle.
(defconstant +free-grid-beats+ 16)

(defstruct (unfold-pass (:constructor make-unfold-pass ()))
  "The checkpoints of one pass: STATES holds the state at each grid point,
from index 0 (the region start). END is the state at the loop end, once
known."
  (states (make-array 8 :adjustable t :fill-pointer 0))
  (end nil)
  (end-p nil))

(defstruct (unfolding (:constructor make-unfolding
                          (structure init step salt region-start repeat)))
  "What an unfold pattern closes over: its arguments, its checkpoint cache
and the mutex guarding the cache. CACHE maps (seed cycle loop) to a table
from pass to unfold-pass."
  structure init step salt region-start repeat
  (lock (sb-thread:make-mutex :name "unfold checkpoints") :read-only t)
  (cache (make-hash-table :test 'equal) :read-only t))

;;; The grid of one run: the region start R, the context's cycle, and the
;;; loop end LE (nil without a loop).

(defun grid-index (ctx r time)
  "The index of the grid segment containing TIME (>= R)."
  (if (eq (context-cycle ctx) :free)
      (- (floor time +free-grid-beats+) (floor r +free-grid-beats+))
      (- (cycle-of ctx time) (cycle-of ctx r))))

(defun grid-point (ctx r k)
  "The start of grid segment K: R for 0, else the start of the Kth cycle (or
16-beat block) after R's."
  (cond ((zerop k) r)
        ((eq (context-cycle ctx) :free)
         (* +free-grid-beats+ (+ (floor r +free-grid-beats+) k)))
        (t (cycle-start ctx (+ (cycle-of ctx r) k)))))

(defun continuous-structure-error (u start end)
  (error 'pattern-error
         :pattern (unfolding-structure u) :start start :end end
         :detail "a generator's structure must be discrete: a continuous event has no onset"))

(defun segment-onsets (u a b ctx)
  "The onsets of the structure in [A, B), as (ws we value) lists, sorted
stably by whole start. Only an event's onset fragment (part start = whole
start) counts, so an event split across segments is taken once."
  (let ((onsets '()))
    (%query (unfolding-structure u) a b ctx
            (lambda (ws we ps pe v)
              (declare (ignore pe))
              (unless ws (continuous-structure-error u a b))
              (when (and (= ps ws) (<= a ws) (< ws b))
                (push (list ws we v) onsets))))
    (stable-sort (nreverse onsets) #'< :key #'first)))

(defun advance-segment (u ctx r le k state collect)
  "Step STATE through the onsets of grid segment K (cut at LE when LE is
given) with CTX; return the state after it. COLLECT, when given, is called
with each onset (ws we value) and its output."
  (let* ((a (grid-point ctx r k))
         (b (grid-point ctx r (1+ k)))
         (b (if (and le (> b le)) le b))
         (step (unfolding-step u))
         (seed (context-seed ctx))
         (pass (context-pass ctx))
         (salt (unfolding-salt u)))
    (dolist (o (segment-onsets u a b ctx) state)
      (multiple-value-bind (out new)
          (funcall step state (third o) (rand-at seed pass (first o) salt))
        (when collect (funcall collect o out))
        (setf state new)))))

(defun record-segment-end (pd ctx r le k state)
  "Record STATE, the state after segment K, in PD: as checkpoint K + 1, or as
the end state when segment K reaches the loop end."
  (let ((states (unfold-pass-states pd)))
    (if (and le (>= (grid-point ctx r (1+ k)) le))
        (unless (unfold-pass-end-p pd)
          (setf (unfold-pass-end pd) state
                (unfold-pass-end-p pd) t))
        (when (= (fill-pointer states) (1+ k))
          (vector-push-extend state states)))))

(defun pass-data (passes pass)
  (or (gethash pass passes)
      (setf (gethash pass passes) (make-unfold-pass))))

(defun pass-context (ctx pass)
  (if (= pass (context-pass ctx)) ctx (context-with ctx :pass pass)))

(defun state-at (u passes ctx r le pass k)
  "The state of PASS at grid point K, filling checkpoints forward from the
nearest earlier one. CTX is any context of this run; PASS's own is used."
  (let* ((pd (pass-data passes pass))
         (states (unfold-pass-states pd))
         (pctx (pass-context ctx pass)))
    (when (zerop (fill-pointer states))
      (vector-push-extend (pass-start-state u passes ctx r le pass) states))
    (loop for i = (1- (fill-pointer states))
          while (< i k)
          do (record-segment-end
              pd pctx r le i
              (advance-segment u pctx r le i (aref states i) nil)))
    (aref states k)))

(defun pass-end-state (u passes ctx r le pass)
  "The state of PASS at the loop end LE."
  (let ((pd (pass-data passes pass)))
    (unless (unfold-pass-end-p pd)
      ;; LAST is the final segment: the largest K whose grid point is < LE.
      (let ((last (loop for k from 0
                        while (< (grid-point ctx r (1+ k)) le)
                        finally (return k)))
            (pctx (pass-context ctx pass)))
        (record-segment-end
         pd pctx r le last
         (advance-segment u pctx r le last
                          (state-at u passes ctx r le pass last) nil))))
    (unfold-pass-end pd)))

(defun pass-start-state (u passes ctx r le pass)
  "The state at the start of PASS: init, or under a loop the end state of
the pass before. Earlier passes are completed in order, not recursively."
  (if (or (null le) (zerop pass))
      (unfolding-init u)
      (let ((state nil))
        (loop for q from 0 below pass
              do (setf state (pass-end-state u passes ctx r le q)))
        state)))

(defun run-passes (u ctx)
  "The pass table for CTX's seed, cycle and loop."
  (let ((key (list (context-seed ctx) (context-cycle ctx) (context-loop ctx)))
        (cache (unfolding-cache u)))
    (or (gethash key cache)
        (setf (gethash key cache) (make-hash-table)))))

(defun unfold-query (u start end ctx emit)
  (let* ((loop (context-loop ctx))
         (r (if loop (car loop) (unfolding-region-start u)))
         (le (cdr loop))
         (pass (if (unfolding-repeat u) 0 (context-pass ctx)))
         (qctx (pass-context ctx pass))
         (fragments '()))
    (when (and loop (or (< start (car loop)) (> end le)))
      (error 'pattern-error
             :pattern (unfolding-structure u) :start start :end end :context ctx
             :value loop
             :detail "a generator under a loop needs every queried position inside the loop"))
    (%query (unfolding-structure u) start end qctx
            (lambda (ws we ps pe v)
              (unless ws (continuous-structure-error u start end))
              (when (>= ws r)
                (push (list ws we ps pe v) fragments))))
    (when fragments
      (setf fragments (nreverse fragments))
      (let* ((a (reduce #'min fragments :key #'first))
             (b (reduce #'max fragments :key #'first))
             (passes (run-passes u qctx))
             (pd (pass-data passes pass))
             ;; whole start -> list of (we value output used-part-starts)
             (outputs (make-hash-table)))
        (let ((state (state-at u passes qctx r le pass (grid-index qctx r a))))
          (loop for k from (grid-index qctx r a)
                while (<= (grid-point qctx r k) b)
                do (setf state
                         (advance-segment
                          u qctx r le k state
                          (lambda (o out)
                            (when (<= a (first o) b)
                              (push (list (second o) (third o) out '())
                                    (gethash (first o) outputs))))))
                   (record-segment-end pd qctx r le k state)))
        (maphash (lambda (ws entries)
                   (setf (gethash ws outputs) (nreverse entries)))
                 outputs)
        (dolist (f fragments)
          (destructuring-bind (ws we ps pe v) f
            ;; Identical events (same whole and value) take their outputs in
            ;; emission order: the Nth fragment at a part start gets the Nth.
            (let ((entry (find-if (lambda (e)
                                    (and (eql (first e) we)
                                         (value= (second e) v)
                                         (not (member ps (fourth e)))))
                                  (gethash ws outputs))))
              (unless entry
                (error 'pattern-error
                       :pattern (unfolding-structure u) :start start :end end
                       :value v
                       :detail "a generator's structure gave an event here that it does not give when queried cycle by cycle"))
              (push ps (fourth entry))
              (funcall emit ws we ps pe (third entry)))))))))

(defun unfold (structure init step &key (region-start 0) (salt 0) repeat-each-pass)
  "A pattern that steps a state through the onsets of STRUCTURE, in onset
order from REGION-START (the loop start under a loop). STEP is (lambda
(state value r)) returning (values output new-state): VALUE is the structure
event's value and R is (rand-at seed pass onset SALT). Each event's value is
the output at its onset. Events starting before the region give nothing.
Under a loop pass p continues from the end of pass p - 1; with
REPEAT-EACH-PASS every pass starts from INIT as pass 0. Continuous structure,
and under a loop a position outside it, signal pattern-error."
  (let ((structure (to-pattern structure)))
    (check-time region-start)
    (unless (integerp salt)
      (error 'pattern-error :value salt :detail "salt must be an integer"))
    (let ((u (make-unfolding structure init (coerce step 'function) salt
                             region-start repeat-each-pass)))
      (%make-pattern
       (lambda (start end ctx emit)
         (unless (= start end)
           (sb-thread:with-recursive-lock ((unfolding-lock u))
             (unfold-query u start end ctx emit))))
       nil nil))))

(defun counter (structure &key (from 0) (by 1) (region-start 0) (salt 0)
                            repeat-each-pass)
  "Counts the onsets of STRUCTURE: FROM, FROM + BY, ..."
  (unless (and (numberp from) (numberp by))
    (error 'pattern-error :value (list from by)
                          :detail "counter needs numbers for :from and :by"))
  (unfold structure from
          (lambda (state value r)
            (declare (ignore value r))
            (values state (+ state by)))
          :region-start region-start :salt salt
          :repeat-each-pass repeat-each-pass))

(defun walk (structure &key (start 0) (max-step 1) low high (region-start 0)
                         (salt 0) repeat-each-pass)
  "A random walk over the onsets of STRUCTURE, from START. Each step moves by
a random integer in [-MAX-STEP, MAX-STEP], then clamps to [LOW, HIGH] where
given."
  (unless (numberp start)
    (error 'pattern-error :value start :detail "walk needs a number for :start"))
  (unless (and (integerp max-step) (>= max-step 0))
    (error 'pattern-error :value max-step
                          :detail "walk needs an integer :max-step >= 0"))
  (unless (and (or (null low) (realp low)) (or (null high) (realp high)))
    (error 'pattern-error :value (list low high)
                          :detail "walk needs real numbers or nil for :low and :high"))
  (unfold structure start
          (lambda (state value r)
            (declare (ignore value))
            (let ((next (+ state (- (floor (* r (1+ (* 2 max-step)))) max-step))))
              (when low (setf next (max low next)))
              (when high (setf next (min high next)))
              (values state next)))
          :region-start region-start :salt salt
          :repeat-each-pass repeat-each-pass))

(defun markov (structure table &key start (region-start 0) (salt 0)
                                 repeat-each-pass)
  "A Markov chain over the onsets of STRUCTURE. TABLE is an alist (state .
choices); the next state is chosen at random from the current state's
choices. START defaults to the first key. A state missing from TABLE
signals pattern-error."
  (unless (and table (listp table)
               (every (lambda (e) (and (consp e) (consp (cdr e)))) table))
    (error 'pattern-error :value table
                          :detail "markov needs an alist of (state . non-empty choices)"))
  (unfold structure (if (null start) (car (first table)) start)
          (lambda (state value r)
            (declare (ignore value))
            (let ((choices (cdr (assoc state table :test #'value=))))
              (unless choices
                (error 'pattern-error :value state
                                      :detail "markov: state missing from the table"))
              (values state (nth (floor (* r (length choices))) choices))))
          :region-start region-start :salt salt
          :repeat-each-pass repeat-each-pass))
