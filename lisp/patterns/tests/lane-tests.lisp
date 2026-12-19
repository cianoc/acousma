(in-package #:nami-patterns/tests)

(define-test lane-entry-kinds
  :parent nami-patterns/tests
  ;; :held (default)
  (let ((tl (make-timeline :name :main)))
    (timeline-set tl :section (bar 1) :intro)
    (timeline-set tl :section (bar 3) :verse)
    (is eq :intro (lane-at tl :section 0))
    (is eq :intro (lane-at tl :section 7))
    (is eq :verse (lane-at tl :section (bar 3)))
    (is eq :verse (lane-at tl :section (bar 10)))
    ;; :ramp (:linear, :exp, :sine, :smoothstep, numeric curve)
    (timeline-set tl :intensity 0 0 :kind :ramp :curve :linear)
    (timeline-set tl :intensity 4 1)
    (is eql 1/2 (lane-at tl :intensity 2))
    (is eql 1 (lane-at tl :intensity 4))
    (timeline-set tl :exp-lane 0 1 :kind :ramp :curve :exp)
    (timeline-set tl :exp-lane 4 16)
    (true (< (abs (- (lane-at tl :exp-lane 2) 4d0)) 1d-12))
    (dolist (curve '(:sine :smoothstep 2))
      (timeline-set tl :curved 0 0 :kind :ramp :curve curve)
      (timeline-set tl :curved 4 1)
      (let ((v (lane-at tl :curved 2)))
        (true (and (>= v 0) (<= v 1)))))
    ;; Non-numeric :ramp signals pattern-error
    (fail (timeline-set tl :bad 0 :not-a-number :kind :ramp) 'pattern-error)
    ;; :computed (pure function (snap beats pass); returning a function signals fields-error)
    (timeline-set tl :vel 0 (lambda (snap beats pass)
                              (declare (ignore snap))
                              (+ beats pass))
                  :kind :computed)
    (is eql 5 (lane-at tl :vel 2 :pass 3))
    (timeline-set tl :bad-fn 0 (lambda (snap beats pass)
                                 (declare (ignore snap beats pass))
                                 (lambda (x) x))
                  :kind :computed)
    (fail (lane-at tl :bad-fn 0) 'fields-error)
    (fail (query (with-timeline tl (segment 1 (lane :bad-fn))) 0 4) 'fields-error)
    ;; :pattern (queried at beats with pass)
    (timeline-set tl :accent 0 (seq 10 20 30 40) :kind :pattern)
    (is eql 10 (lane-at tl :accent 0))
    (is eql 20 (lane-at tl :accent 1))
    (is eql 40 (lane-at tl :accent 3))))

(define-test lane-remove-clear-and-errors
  :parent nami-patterns/tests
  (let ((tl (make-timeline :name :song)))
    ;; Missing :harmony / :scale / unset user lane signals timeline-error naming timeline, lane, bar, beat
    (handler-case (progn (harmony-at tl (bar 2 3/2)) (fail "expected timeline-error"))
      (timeline-error (c)
        (is eq :song (timeline-error-timeline c))
        (is eq :harmony (timeline-error-lane c))
        (is eql 2 (timeline-error-bar c))
        (is eql 3/2 (timeline-error-beat c))))
    (fail (scale-at tl (bar 1)) 'timeline-error)
    (fail (lane-at tl :kick-sample (bar 1)) 'timeline-error)
    ;; :default overrides error
    (is eq :fallback (lane-at tl :kick-sample (bar 1) :default :fallback))
    (is eql nil (lane-at tl :kick-sample (bar 1) :default nil))
    ;; Remove & clear
    (timeline-set tl :kick-sample (bar 1) :k1)
    (timeline-set tl :kick-sample (bar 3) :k2)
    (is eq :k2 (lane-at tl :kick-sample (bar 3)))
    (timeline-remove tl :kick-sample (bar 3))
    (is eq :k1 (lane-at tl :kick-sample (bar 3)))
    (timeline-clear tl :kick-sample)
    (fail (lane-at tl :kick-sample (bar 1)) 'timeline-error)
    ;; Built-in helpers: harmony-at, scale-at, nadai-at
    (is eql 4 (nadai-at tl (bar 1)))
    (let ((cmaj (nami-scales:find-scale :12-edo-a440))
          (ch (nami-scales:chord :cmaj)))
      (timeline-set tl :harmony (bar 1) ch)
      (timeline-set tl :scale (bar 1) cmaj)
      (timeline-set tl :nadai (bar 1) :tisra)
      (is eq ch (harmony-at tl (bar 1)))
      (is eq cmaj (scale-at tl (bar 1)))
      (is eql 3 (nadai-at tl (bar 1))))
    ;; Removing bar 1 :meter or 0 beats :tempo is rejected
    (fail (timeline-remove tl :meter (bar 1)) 'pattern-error)
    (fail (timeline-remove tl :tempo 0) 'pattern-error)))

(define-test snapshot-isolation
  :parent nami-patterns/tests
  (let ((tl (make-timeline :name :iso)))
    (timeline-set tl :intensity 0 10)
    (let ((snap (timeline-snapshot tl)))
      ;; Mutating tl after capturing snap does not affect snap
      (timeline-set tl :intensity 0 99)
      (is eql 10 (lane-at snap :intensity 0))
      (is eql 99 (lane-at tl :intensity 0)))
    ;; Mutating tl inside a :computed lane cannot mix versions within one snap
    (timeline-set tl :mutator 0 (lambda (s beat pass)
                                  (declare (ignore beat pass))
                                  (timeline-set tl :intensity 0 777)
                                  (lane-at s :intensity 0))
                  :kind :computed)
    (let ((snap (timeline-snapshot tl)))
      (is eql 99 (lane-at snap :mutator 0))
      (is eql 777 (lane-at tl :intensity 0)))))

(define-test derived-timelines-and-convert-position
  :parent nami-patterns/tests
  (let* ((parent (make-timeline :name :parent :tempo 120))
         (child (derive-timeline parent :name :child :ratio 3/2)))
    (is eq parent (timeline-parent child))
    (is eql 3/2 (timeline-ratio child))
    ;; Inherit parent lanes scaled by ratio: parent 2 beats = child 3 beats
    (timeline-set parent :section 0 :a)
    (timeline-set parent :section 2 :b)
    (is eq :a (lane-at child :section 2))
    (is eq :b (lane-at child :section 3))
    ;; Local override shadows without mutating parent
    (timeline-set child :section 3 :child-b)
    (is eq :child-b (lane-at child :section 3))
    (is eq :b (lane-at parent :section 2))
    ;; Derived snapshot freezes parent snapshot too
    (let ((csnap (timeline-snapshot child)))
      (timeline-set parent :section 0 :mutated-a)
      (is eq :a (lane-at csnap :section 0)))
    ;; convert-position across derived timelines (exact rational), including snapshot-to-timeline
    (is eql 3 (convert-position parent child 2))
    (is eql 2 (convert-position child parent 3))
    (is eql 3 (convert-position (timeline-snapshot parent) child 2))
    (is eql 2 (convert-position (timeline-snapshot child) parent 3))
    ;; convert-position across independent timelines (via beats->seconds / seconds->beats)
    (let ((t1 (make-timeline :tempo 120))
          (t2 (make-timeline :tempo 60)))
      ;; 4 beats at 120 bpm = 2s = 2 beats at 60 bpm
      (is eql 2 (convert-position t1 t2 4))
      (is eql 4 (convert-position t2 t1 2)))))

(define-test pattern-lane-uses-snapshot-and-bar-cycle
  :parent nami-patterns/tests
  (let ((tl (make-timeline :meter '(7 8))))
    (timeline-set tl :p 0 (seq 1 2 3 4 5 6 7) :kind :pattern)
    ;; 7/8 bar = 7/2 beats: 7/2 beats wraps back to 1; 1/2 beats is step 2
    (is eql 1 (lane-at tl :p 7/2))
    (is eql 2 (lane-at tl :p 1/2))
    ;; :pattern lane reading (lane :x) sees the same timeline snapshot
    (timeline-set tl :x 0 5)
    (timeline-set tl :q 0 (segment 1 (lane :x)) :kind :pattern)
    (is eql 5 (lane-at tl :q 0))))

(define-test derived-timeline-inherits-meter-and-tempo
  :parent nami-patterns/tests
  (let* ((p (make-timeline :name :p :tempo 120))
         (c (derive-timeline p :name :c :ratio 3/2)))
    ;; Inherited meter from parent
    (timeline-set p :meter (bar 1) (meter '(7 8)))
    (is eql 7/2 (meter-bar-length (meter-at c 0)))
    ;; Inherited tempo scaled by ratio, and beats->seconds agrees with convert-position
    (is eql 180 (tempo-at c 0))
    (is eql (beats->seconds p 2) (beats->seconds c 3))
    (is eql 3 (seconds->beats c (beats->seconds p 2)))
    ;; Local override stops inheriting that lane
    (timeline-set c :tempo 0 90)
    (is eql 90 (tempo-at c 0))
    (is eql 2 (beats->seconds c 3))
    ;; Parent meter still inherited
    (is eql 7/2 (meter-bar-length (meter-at c 0)))))

(define-test computed-lane-preserves-lists
  :parent nami-patterns/tests
  (let ((tl (make-timeline)))
    (timeline-set tl :register 0 (lambda (s b p) (declare (ignore s b p)) '(:bass (36 60))) :kind :computed)
    (is equal '(36 60) (register-at tl 0 :part :bass))
    (timeline-set tl :improper 0 (lambda (s b p) (declare (ignore s b p)) '(1 . 2)) :kind :computed)
    (timeline-set tl :nested-fn 0 (lambda (s b p) (declare (ignore s b p)) (list 1 #'car)) :kind :computed)
    (fail (lane-at tl :improper 0) 'fields-error)
    (fail (lane-at tl :nested-fn 0) 'fields-error)))

(define-test derived-timeline-meter-set-preserves-parent-map
  :parent nami-patterns/tests
  (let* ((p (make-timeline :name :p))
         (c (derive-timeline p :name :c :ratio 3/2)))
    (is eql 6 (bar->beats c (bar 2)))
    (timeline-set c :meter (bar 3) (meter '(3 4)))
    (is eql 6 (bar->beats c (bar 2)))
    (is eql 12 (bar->beats c (bar 3)))
    (is eql 15 (bar->beats c (bar 4))))
  ;; Parent with a meter change at bar 2 before child sets bar 4
  (let* ((p (make-timeline :name :p2))
         (c (derive-timeline p :name :c2 :ratio 3/2)))
    (timeline-set p :meter (bar 2) '(7 8))
    (timeline-set c :meter (bar 4) '(3 4))
    (is eql 6 (bar->beats c (bar 2)))
    (is eql 45/4 (bar->beats c (bar 3)))
    (is eql 33/2 (bar->beats c (bar 4)))))

(define-test derived-timeline-tempo-set-preserves-parent-map-and-convert-position
  :parent nami-patterns/tests
  (let* ((p (make-timeline :name :p :tempo 120))
         (c (derive-timeline p :name :c :ratio 3/2)))
    (timeline-set p :tempo 8 60)
    (timeline-set c :tempo 3 150)
    ;; Parent tempo change at 8 beats (= child 12 beats, bpm 90) survives local set
    (is eql 180 (tempo-at c 0))
    (is eql 150 (tempo-at c 3))
    (is eql 90 (tempo-at c 12)))
  ;; convert-position agrees with child's own tempo when locally overridden
  (let* ((p (make-timeline :name :p :tempo 120))
         (c (derive-timeline p :name :c :ratio 3/2)))
    (timeline-set c :tempo 0 60)
    (is eql 2 (convert-position p c 4))
    (is eql 4 (convert-position c p 2))))

(define-test pattern-lane-respects-seed-and-salt
  :parent nami-patterns/tests
  (let ((tl (make-timeline)))
    (timeline-set tl :r 0 (rand) :kind :pattern)
    (let ((p (with-timeline tl (segment 4 (lane :r)))))
      (let ((s0 (mapcar #'event-value (query p 0 4 (make-context :seed 0))))
            (s9 (mapcar #'event-value (query p 0 4 (make-context :seed 9))))
            (k9 (mapcar #'event-value (query p 0 4 (make-context :seed 0 :salt 9)))))
        (false (equal s0 s9))
        (false (equal s0 k9))))))
