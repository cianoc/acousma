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
