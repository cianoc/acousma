(in-package #:nami-patterns/tests)

(define-test timeline-loops-and-elapsed
  :parent nami-patterns/tests
  (let ((tl (make-timeline :name :looped)))
    (is eql nil (timeline-loop tl))
    ;; Without loop: elapsed->position returns (values elapsed 0)
    (is equal '(10 0) (multiple-value-list (elapsed->position tl 10)))
    (is equal 10 (position->next-elapsed tl 10 4))
    (is eql nil (position->next-elapsed tl 2 4))
    ;; (set-loop tl 4) -> bars 1..4 = [0, 16)
    (set-loop tl 4)
    (is equal '(0 . 16) (timeline-loop tl))
    (is equal '(0 . 16) (timeline-loop (timeline-snapshot tl)))
    ;; (set-loop tl (bar 5) (bar 9)) -> [16, 32)
    (set-loop tl (bar 5) (bar 9))
    (is equal '(16 . 32) (timeline-loop tl))
    ;; elapsed->position inside and before loop
    (is equal '(8 0) (multiple-value-list (elapsed->position tl 8)))
    (is equal '(16 0) (multiple-value-list (elapsed->position tl 16)))
    (is equal '(20 0) (multiple-value-list (elapsed->position tl 20)))
    (is equal '(16 1) (multiple-value-list (elapsed->position tl 32)))
    (is equal '(33/2 2) (multiple-value-list (elapsed->position tl (+ 48 1/2))))
    ;; position->next-elapsed
    (is eql 20 (position->next-elapsed tl 20 16))
    (is eql 36 (position->next-elapsed tl 20 21))
    (is eql 36 (position->next-elapsed tl 20 36))
    ;; Across meter change: bar 1 = 4/4 (4), bar 2 = 7/8 (7/2) -> 2-bar loop = [0, 15/2)
    (let ((tm (make-timeline)))
      (timeline-set tm :meter (bar 2) (meter '(7 8)))
      (set-loop tm 2)
      (is equal '(0 . 15/2) (timeline-loop tm))
      (is equal '(1/2 2) (multiple-value-list (elapsed->position tm 31/2))))
    ;; Clear and invalid loops
    (set-loop tl nil)
    (is eql nil (timeline-loop tl))
    (fail (set-loop tl 0) 'bad-span)
    (fail (set-loop tl -2) 'bad-span)
    (fail (set-loop tl (bar 5) (bar 5)) 'bad-span)
    (fail (set-loop tl (bar 5) (bar 3)) 'bad-span)
    (fail (set-loop tl 1.5) 'time-not-rational)))

(define-test four-level-swing-resolution
  :parent nami-patterns/tests
  (let ((tl (make-timeline :name :swung)))
    ;; No swing set -> (values 0 nil)
    (is equal '(0 nil) (multiple-value-list (resolve-swing tl 0)))
    ;; Level 4: timeline overall
    (timeline-set tl :swing (bar 1) '(:amount 1/3 :every 1/2))
    (is equal '(1/3 1/2) (multiple-value-list (swing-at tl 0)))
    (is equal '(1/3 1/2) (multiple-value-list (resolve-swing tl 0)))
    ;; Level 3: timeline per-part (:drums 1/2, :bass (:scale 1/2))
    (timeline-set tl :swing (bar 2) '(:drums (:amount 1/2 :every 1/4)
                                       :bass (:scale 1/2)
                                       :default (:amount 1/3 :every 1/2)))
    (is equal '(1/2 1/4) (multiple-value-list (resolve-swing tl (bar 2) :part :drums)))
    (is equal '(1/6 1/2) (multiple-value-list (resolve-swing tl (bar 2) :part :bass)))
    (is equal '(1/3 1/2) (multiple-value-list (resolve-swing tl (bar 2) :part :keys)))
    ;; Level 2: player-swing overrides and scales Level 3/4
    (is equal '(1/4 1/2) (multiple-value-list
                           (resolve-swing tl (bar 2) :part :drums :player-swing '(:amount 1/4 :every 1/2))))
    (is equal '(1/4 1/4) (multiple-value-list
                           (resolve-swing tl (bar 2) :part :drums :player-swing '(:scale 1/2))))
    ;; Level 1: pattern-swing overrides and scales Level 2
    (is equal '(1/8 1/4) (multiple-value-list
                           (resolve-swing tl (bar 2) :part :drums
                                                     :player-swing '(:scale 1/2)
                                                     :pattern-swing '(:scale 1/2))))
    (is equal '(1/3 1) (multiple-value-list
                         (resolve-swing tl (bar 2) :part :drums
                                                   :player-swing 1/4
                                                   :pattern-swing '(:amount 1/3 :every 1))))
    ;; with-swing warps pattern using resolved swing and preserves phrase length
    (let* ((p (with-swing '(:amount 1/3 :every 1) (seq :a :b)))
           (ph (with-swing '(:amount 1/3 :every 1) (phrase (seq :a :b) 1))))
      (is evs= '((0 2/3 0 2/3 :a) (2/3 1 2/3 1 :b)) (evs p 0 1 :cycle 1))
      (is eql 1 (phrase-length ph))
      (is evs= (evs p 0 1 :cycle 1)
          (defragment (append (evs p 0 1/2 :cycle 1) (evs p 1/2 1 :cycle 1)))))))
