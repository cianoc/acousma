;;;; Generalized timeline lanes, copy-on-write mutations, and derived timelines.

(in-package #:nami-patterns)

;;; Copy-on-write helpers

(defun snapshot-with-lanes (snap lanes &key (loop (timeline-snapshot-loop snap) loop-p)
                                         (meter-segs (timeline-snapshot-meter-segments snap))
                                         (tempo-segs (timeline-snapshot-tempo-segments snap)))
  (%make-timeline-snapshot
   (timeline-snapshot-id snap)
   (timeline-snapshot-name snap)
   (timeline-snapshot-beat-unit snap)
   (timeline-snapshot-ratio snap)
   (timeline-snapshot-parent-snapshot snap)
   (1+ (timeline-snapshot-version snap))
   lanes
   (if loop-p loop (timeline-snapshot-loop snap))
   meter-segs
   tempo-segs))

(defun timeline-set (tl lane pos value &key (kind :held) (curve :linear))
  "Set LANE on TL at POS (a BAR-POS or exact rational beat) to VALUE and
return TL. KIND is :HELD (default), :RAMP (numeric; CURVE is :LINEAR, :EXP,
:SINE, :SMOOTHSTEP, or a positive real exponent), :COMPUTED (pure function
(lambda (snap beat pass) ...)), or :PATTERN (a pattern queried at beat).

Examples:
(let ((tl (make-timeline)))
  (timeline-set tl :section (bar 1) :intro)
  (lane-at tl :section 0))
=> :INTRO"
  (when (eq kind :pattern)
    (setf value (to-pattern value)))
  (when (and (eq kind :computed) (not (functionp value)))
    (error 'pattern-error :value value
                          :detail "computed lane entry requires a function"))
  (when (and (eq kind :ramp)
             (not (or (null curve)
                      (member curve '(:linear :exp :sine :smoothstep) :test #'eq)
                      (and (realp curve) (plusp curve)))))
    (error 'pattern-error :value curve
                          :detail (format nil "unknown or non-positive ramp curve ~S" curve)))
  (%timeline-set tl lane pos value :kind kind :curve curve))

(defun timeline-remove (tl lane pos)
  "Remove the entry at POS in LANE on TL and return TL. Removing the anchor
entry at bar 1 of :METER or beat 0 of :TEMPO signals PATTERN-ERROR.

Examples:
(let ((tl (make-timeline)))
  (timeline-set tl :section (bar 1) :a)
  (timeline-set tl :section (bar 2) :b)
  (timeline-remove tl :section (bar 2))
  (lane-at tl :section (bar 2)))
=> :A"
  (unless (keywordp lane)
    (error 'pattern-error :value lane :detail (format nil "lane name must be a keyword, got ~S" lane)))
  (sb-thread:with-mutex ((%timeline-lock tl))
    (let* ((snap (%timeline-snapshot tl))
           (lanes (copy-alist (timeline-snapshot-lanes snap)))
           (cell (assoc lane lanes))
           (meter-segs (timeline-snapshot-meter-segments snap))
           (tempo-segs (timeline-snapshot-tempo-segments snap)))
      (when cell
        (cond
          ((eq lane :meter)
           (unless (and (bar-pos-p pos) (= (bar-pos-beat pos) 1))
             (error 'pattern-error :value pos :detail "meter entries are keyed by (bar n 1)"))
           (let ((bar-num (bar-pos-bar pos)))
             (when (= bar-num 1)
               (error 'pattern-error :value pos :detail "cannot remove bar 1 anchor from :meter lane"))
             (let ((entries (remove bar-num (cdr cell) :key #'lane-entry-pos :test #'eql)))
               (setf (cdr cell) entries
                     meter-segs (build-meter-segments entries)))))
          ((eq lane :tempo)
           (let ((beat (snap-bar->beat snap pos)))
             (when (zerop beat)
               (error 'pattern-error :value pos :detail "cannot remove beat 0 anchor from :tempo lane"))
             (let ((entries (remove beat (cdr cell) :key #'lane-entry-pos :test #'eql)))
               (setf (cdr cell) entries
                     tempo-segs (build-tempo-segments entries)))))
          (t
           (let* ((beat (snap-bar->beat snap pos))
                  (entries (remove beat (cdr cell) :key #'lane-entry-pos :test #'eql)))
             (if entries
                 (setf (cdr cell) entries)
                 (setf lanes (remove lane lanes :key #'car :test #'eq)))))))
      (setf (%timeline-snapshot tl)
            (snapshot-with-lanes snap lanes :meter-segs meter-segs :tempo-segs tempo-segs))))
  tl)

(defun timeline-clear (tl lane)
  "Remove all entries in LANE on TL (keeping the bar 1 / beat 0 anchor for
:METER and :TEMPO) and return TL.

Examples:
(let ((tl (make-timeline)))
  (timeline-set tl :section (bar 1) :a)
  (timeline-clear tl :section)
  (lane-at tl :section (bar 1) :default :none))
=> :NONE"
  (unless (keywordp lane)
    (error 'pattern-error :value lane :detail (format nil "lane name must be a keyword, got ~S" lane)))
  (sb-thread:with-mutex ((%timeline-lock tl))
    (let* ((snap (%timeline-snapshot tl))
           (lanes (copy-alist (timeline-snapshot-lanes snap)))
           (cell (assoc lane lanes))
           (meter-segs (timeline-snapshot-meter-segments snap))
           (tempo-segs (timeline-snapshot-tempo-segments snap)))
      (when cell
        (cond
          ((eq lane :meter)
           (let ((entries (list (first (cdr cell)))))
             (setf (cdr cell) entries
                   meter-segs (build-meter-segments entries))))
          ((eq lane :tempo)
           (let ((entries (list (or (find 0 (cdr cell) :key #'lane-entry-pos :test #'eql)
                                    (first (cdr cell))))))
             (setf (cdr cell) entries
                   tempo-segs (build-tempo-segments entries))))
          (t
           (setf lanes (remove lane lanes :key #'car :test #'eq)))))
      (setf (%timeline-snapshot tl)
            (snapshot-with-lanes snap lanes :meter-segs meter-segs :tempo-segs tempo-segs))))
  tl)

;;; Lane evaluation

(defun eval-ramp-value (v0 v1 b0 b1 beat curve)
  (unless (and (realp v0) (realp v1))
    (error 'pattern-error :value (list v0 v1)
                          :detail "ramped lane requires numeric endpoints"))
  (cond
    ((= v0 v1) v0)
    ((or (eq curve :linear) (null curve))
     (+ v0 (* (- v1 v0) (/ (- beat b0) (- b1 b0)))))
    ((eq curve :exp)
     (unless (and (plusp v0) (plusp v1))
       (error 'pattern-error :value (list v0 v1)
                             :detail "exponential ramp requires positive endpoints"))
     (let ((u (coerce (/ (- beat b0) (- b1 b0)) 'double-float)))
       (* (coerce v0 'double-float)
          (expt (/ (coerce v1 'double-float) (coerce v0 'double-float)) u))))
    (t
     (let* ((u (/ (- beat b0) (- b1 b0)))
            (w (eval-curve-u u curve)))
       (+ (coerce v0 'double-float)
          (* (- (coerce v1 'double-float) (coerce v0 'double-float)) w))))))

(defun sample-pattern-at (pattern beat pass)
  (let ((ctx (make-context :pass pass))
        (found nil)
        (hit nil))
    (%query pattern beat beat ctx
            (lambda (ws we ps pe v)
              (declare (ignore we ps pe))
              (when (and (null ws) (not hit))
                (setf found v hit t))))
    (unless hit
      (%query pattern beat (+ beat 1/1024) ctx
              (lambda (ws we ps pe v)
                (declare (ignore we))
                (when (and (not hit) (or (null ws) (and (<= ps beat) (< beat pe))))
                  (setf found v hit t)))))
    found))

(defun eval-lane-entries (snap lane entries beat pass)
  "Evaluate ENTRIES of LANE at BEAT on SNAP. Returns (values val found-p)."
  (declare (ignore lane))
  (when (null entries)
    (return-from eval-lane-entries (values nil nil)))
  (let ((active nil)
        (next nil))
    (loop for tail on entries
          for e = (first tail)
          do (when (<= (lane-entry-pos e) beat)
               (setf active e
                     next (second tail))))
    (unless active
      (return-from eval-lane-entries (values nil nil)))
    (ecase (lane-entry-kind active)
      (:held
       (values (lane-entry-value active) t))
      (:ramp
       (if (null next)
           (values (lane-entry-value active) t)
           (values (eval-ramp-value (lane-entry-value active)
                                    (lane-entry-value next)
                                    (lane-entry-pos active)
                                    (lane-entry-pos next)
                                    beat
                                    (lane-entry-curve active))
                   t)))
      (:computed
       (let ((res (funcall (lane-entry-value active) snap beat pass)))
         (values (check-value res) t)))
      (:pattern
       (values (sample-pattern-at (lane-entry-value active) beat pass) t)))))

(defun snap-lane-at (snap lane beat pass)
  "Search SNAP and its parent chain (scaling BEAT by ratio) for LANE."
  (cond
    ((eq lane :meter)
     (values (nth-value 3 (snap-beat->bar-info snap beat)) t))
    ((eq lane :tempo)
     (values (tempo-at snap beat) t))
    (t
     (let ((entries (cdr (assoc lane (timeline-snapshot-lanes snap)))))
       (multiple-value-bind (val found-p)
           (eval-lane-entries snap lane entries beat pass)
         (if found-p
             (values val t)
             (let ((psnap (timeline-snapshot-parent-snapshot snap)))
               (if psnap
                   (snap-lane-at psnap lane (/ beat (timeline-snapshot-ratio snap)) pass)
                   (values nil nil)))))))))

(defun lane-at (tl lane pos &key (pass 0) (default nil default-p))
  "Read LANE at POS (BAR-POS or exact rational beat) on TL (a TIMELINE or
TIMELINE-SNAPSHOT). PASS is the loop pass number (default 0). Walks derived
parents if unset locally. If still unset, returns DEFAULT when provided, else
signals TIMELINE-ERROR naming timeline, lane, bar and beat.

Examples:
(let ((tl (make-timeline)))
  (timeline-set tl :section (bar 1) :verse)
  (lane-at tl :section (bar 1)))
=> :VERSE"
  (unless (keywordp lane)
    (error 'pattern-error :value lane :detail (format nil "lane name must be a keyword, got ~S" lane)))
  (let* ((snap (timeline-snapshot tl))
         (beat (snap-bar->beat snap pos)))
    (multiple-value-bind (val found-p)
        (snap-lane-at snap lane beat pass)
      (cond
        (found-p val)
        (default-p default)
        (t
         (multiple-value-bind (bar-num beat-in)
             (snap-beat->bar-info snap beat)
           (error 'timeline-error
                  :timeline (timeline-snapshot-name snap)
                  :lane lane
                  :bar bar-num
                  :beat beat-in
                  :detail (format nil "no ~S entry on timeline ~S at bar ~A, beat ~A"
                                  lane (timeline-snapshot-name snap) bar-num beat-in))))))))

;;; Derived timelines & position conversion

(defun derive-timeline (parent &key name (ratio 1) (meter '(4 4)) (tempo 120) (beat-unit 1/4))
  "Create a new TIMELINE derived from PARENT with speed RATIO (exact positive
rational; child-beat = parent-beat * RATIO). Unset lanes inherit from PARENT.

Examples:
(let* ((p (make-timeline :name :main))
       (c (derive-timeline p :name :poly :ratio 3/2)))
  (convert-position p c 2))
=> 3"
  (make-timeline :name name :meter meter :tempo tempo :beat-unit beat-unit
                 :parent parent :ratio ratio))

(defun timeline-root-and-ratio (tl)
  (loop with cur = (timeline-snapshot tl)
        with acc = 1
        while (timeline-snapshot-parent-snapshot cur)
        do (setf acc (* acc (timeline-snapshot-ratio cur))
                 cur (timeline-snapshot-parent-snapshot cur))
        finally (return (values (timeline-snapshot-id cur) acc))))

(defun convert-position (from-tl to-tl pos)
  "Convert POS (a BAR-POS or exact rational beat) on FROM-TL to the exact
corresponding beat on TO-TL. Derived timelines sharing an ancestor convert by
exact rational ratio; independent timelines convert via seconds.

Examples:
(let ((a (make-timeline :tempo 120))
      (b (make-timeline :tempo 60)))
  (convert-position a b 4))
=> 2"
  (let ((from-beat (bar->beat from-tl pos)))
    (multiple-value-bind (r1 k1) (timeline-root-and-ratio from-tl)
      (multiple-value-bind (r2 k2) (timeline-root-and-ratio to-tl)
        (if (eq r1 r2)
            (* from-beat (/ k2 k1))
            (seconds->beat to-tl (beat->seconds from-tl from-beat)))))))

;;; Built-in lane accessors

(defun harmony-at (tl pos &key (pass 0))
  "Return the harmony value at POS on TL. Signals TIMELINE-ERROR if unset.

Examples:
(let ((tl (make-timeline)))
  (timeline-set tl :harmony (bar 1) :cmaj)
  (harmony-at tl (bar 1)))
=> :CMAJ"
  (lane-at tl :harmony pos :pass pass))

(defun scale-at (tl pos &key (pass 0))
  "Return the scale (or mode) value at POS on TL. Signals TIMELINE-ERROR if unset.

Examples:
(let ((tl (make-timeline)))
  (timeline-set tl :scale (bar 1) :ionian)
  (scale-at tl (bar 1)))
=> :IONIAN"
  (lane-at tl :scale pos :pass pass))

(defun nadai-at (tl pos &key (pass 0) (default 4))
  "Return the integer nadai (gati) subdivision at POS on TL (default 4).

Examples:
(let ((tl (make-timeline)))
  (timeline-set tl :nadai (bar 1) :tisra)
  (nadai-at tl (bar 1)))
=> 3"
  (nadai-subdivision (lane-at tl :nadai pos :pass pass :default default)))

;;; Loops

(defun set-loop (tl start &optional (end nil end-p))
  "Set the loop region on TL and return TL.
- (set-loop tl nil): clear the loop.
- (set-loop tl n): loop bars 1 through N (i.e. [bar 1, bar N+1)).
- (set-loop tl start end): loop [START, END) where START and END are BAR-POS
  or exact rational beats with START < END.

Examples:
(let ((tl (make-timeline)))
  (set-loop tl 4)
  (timeline-loop tl))
=> (0 . 16)"
  (sb-thread:with-mutex ((%timeline-lock tl))
    (let* ((snap (%timeline-snapshot tl))
           (new-loop
             (cond
               ((null start) nil)
               ((not end-p)
                (check-time start)
                (unless (and (integerp start) (plusp start))
                  (error 'bad-span :value start
                                   :detail (format nil "loop bar count must be a positive integer, got ~S" start)))
                (cons (snap-bar->beat snap (bar 1))
                      (snap-bar->beat snap (bar (1+ start)))))
               (t
                (let ((ls (snap-bar->beat snap start))
                      (le (snap-bar->beat snap end)))
                  (unless (< ls le)
                    (error 'bad-span :start ls :end le :value (cons start end)
                                     :detail "loop start must be before loop end"))
                  (cons ls le))))))
      (setf (%timeline-snapshot tl)
            (snapshot-with-lanes snap (timeline-snapshot-lanes snap) :loop new-loop))))
  tl)

(defun timeline-loop (tl)
  "Return the loop region of TL (a TIMELINE or TIMELINE-SNAPSHOT) as
(START-BEAT . END-BEAT), or NIL when no loop is active.

Examples:
(timeline-loop (make-timeline))
=> NIL"
  (timeline-snapshot-loop (timeline-snapshot tl)))

(defun elapsed->position (tl elapsed)
  "Convert monotonic ELAPSED beats on TL to (values POSITION-BEAT PASS).
When a loop (LS . LE) is active and ELAPSED >= LS, wraps POSITION-BEAT into
[LS, LE) and increments PASS from 0; otherwise returns (values ELAPSED 0).

Examples:
(let ((tl (make-timeline)))
  (set-loop tl 4)
  (multiple-value-list (elapsed->position tl 20)))
=> (4 1)"
  (check-time elapsed)
  (let ((lp (timeline-loop tl)))
    (if (and lp (>= elapsed (car lp)))
        (let ((ls (car lp))
              (len (- (cdr lp) (car lp))))
          (multiple-value-bind (pass rem) (floor (- elapsed ls) len)
            (values (+ ls rem) pass)))
        (values elapsed 0))))

(defun position->next-elapsed (tl target from)
  "Return the smallest elapsed beat >= FROM on TL that lands at TARGET
(a BAR-POS or exact rational beat), or NIL if TARGET is unreachable (past FROM
with no loop wrapping it).

Examples:
(let ((tl (make-timeline)))
  (set-loop tl 4)
  (position->next-elapsed tl 4 10))
=> 20"
  (let* ((snap (timeline-snapshot tl))
         (target-beat (snap-bar->beat snap target))
         (from-beat (snap-bar->beat snap from))
         (lp (timeline-snapshot-loop snap)))
    (if (and lp (<= (car lp) target-beat) (< target-beat (cdr lp)))
        (if (<= from-beat target-beat)
            target-beat
            (let ((len (- (cdr lp) (car lp))))
              (+ target-beat (* (ceiling (- from-beat target-beat) len) len))))
        (when (>= target-beat from-beat)
          target-beat))))

;;; 4-level swing resolution

(defun swing-plist-p (spec)
  (and (consp spec)
       (keywordp (first spec))
       (not (member (first spec) '(:amount :every :scale) :test #'eq))))

(defun parse-swing-level (spec)
  "Parse a single swing setting SPEC. Returns (values kind value every) where
KIND is :AMOUNT, :SCALE, or NIL."
  (cond
    ((null spec) (values nil nil nil))
    ((realp spec)
     (check-swing-amount spec)
     (values :amount spec nil))
    ((and (consp spec) (eq (first spec) :scale))
     (let ((factor (second spec))
           (every (getf (cddr spec) :every)))
       (check-time factor)
       (when (minusp factor)
         (error 'bad-span :value factor :detail "swing :scale factor must not be negative"))
       (when every (check-swing-subdivision every))
       (values :scale factor every)))
    ((and (consp spec) (keywordp (first spec)))
     (let ((amt (getf spec :amount))
           (every (getf spec :every)))
       (when amt (check-swing-amount amt))
       (when every (check-swing-subdivision every))
       (values (if amt :amount nil) amt every)))
    (t (error 'pattern-error :value spec :detail (format nil "invalid swing spec ~S" spec)))))

(defun apply-swing-level (amt every spec)
  (multiple-value-bind (kind val ev) (parse-swing-level spec)
    (ecase kind
      ((nil) (values amt (or ev every)))
      (:amount (values val (or ev every)))
      (:scale
       (let ((scaled (* amt val)))
         (check-swing-amount scaled)
         (values scaled (or ev every)))))))

(defun swing-at (tl pos &key part (pass 0))
  "Return (values AMOUNT EVERY) from TL's :SWING lane at POS (for PART when
given), or (values 0 NIL) when unset.

Examples:
(let ((tl (make-timeline)))
  (timeline-set tl :swing (bar 1) '(:amount 1/3 :every 1/2))
  (multiple-value-list (swing-at tl 0)))
=> (1/3 1/2)"
  (resolve-swing tl pos :part part :pass pass))

(defun resolve-swing (tl pos &key part pattern-swing player-swing (pass 0))
  "Resolve swing across the 4-level hierarchy at POS on TL:
1. PATTERN-SWING, 2. PLAYER-SWING, 3. timeline PART entry, 4. timeline overall.
Any level may be a rational amount, (:AMOUNT s :EVERY sub), or (:SCALE factor)
scaling the level below it. Returns (values AMOUNT EVERY).

Examples:
(let ((tl (make-timeline)))
  (timeline-set tl :swing (bar 1) '(:amount 1/3 :every 1/2))
  (multiple-value-list (resolve-swing tl 0 :player-swing '(:scale 1/2))))
=> (1/6 1/2)"
  (let* ((raw (and tl (lane-at tl :swing pos :pass pass :default nil)))
         (overall-spec (cond
                         ((null raw) nil)
                         ((swing-plist-p raw) (getf raw :default))
                         (t raw)))
         (part-spec (when (and part (swing-plist-p raw))
                      (getf raw part)))
         (amt 0)
         (every nil))
    (dolist (spec (list overall-spec part-spec player-swing pattern-swing))
      (when spec
        (multiple-value-setq (amt every) (apply-swing-level amt every spec))))
    (values amt every)))

(defun with-swing (swing-spec p &key part)
  "Apply swing SWING-SPEC (resolved against the context's timeline when
present, for optional PART) to P using SWING-WARP/SWING-UNWARP. A phrase keeps
its length.

Examples:
(mapcar #'event-whole-end
        (query (with-swing '(:amount 1/3 :every 1) (seq :a :b)) 0 1 (make-context :cycle 1)))
=> (2/3 1)"
  (let ((p (to-pattern p)))
    (keep-length
     (%make-pattern
      (lambda (start end ctx emit)
        (let ((tl (context-timeline ctx)))
          (multiple-value-bind (amt every)
              (resolve-swing tl start :part part :pattern-swing swing-spec
                                        :pass (context-pass ctx))
            (let ((sub (or every 1)))
              (if (zerop amt)
                  (%query p start end ctx emit)
                  (if (= start end)
                      (swing-subdivision p amt sub 0 start end ctx emit)
                      (each-over-piece
                       (lambda (j from to s e)
                         (declare (ignore j from to))
                         (swing-subdivision p amt sub 0 s e ctx emit))
                       sub start end)))))))
      nil nil)
     p)))
