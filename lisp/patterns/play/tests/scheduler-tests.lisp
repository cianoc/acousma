(in-package #:nami-play/tests)

;;; The scheduler, driven step by step with the recording backend's manual
;;; clock (tests bind the global scheduler so the public API uses it), and
;;; once as a real thread on wall time.

(defmacro with-scheduler ((var backend &rest args) &body body)
  "Binds VAR to a manual scheduler on BACKEND, made the global one, with a
quiet log and the default tempo."
  `(let* ((nami-play::*tempo* 120)
          (,var (nami-play::make-scheduler ,backend :log (quiet-log) ,@args))
          (nami-play::*scheduler* ,var))
     ,@body))

(defun step-at (scheduler backend now)
  (setf (backend-now backend) now)
  (multiple-value-list (nami-play::scheduler-step scheduler)))

(defun dense (freq)
  "Four onsets a beat: one every 1/8 s at 120 bpm."
  (nami-patterns:fast 16 (tone freq)))

(define-test step-advances
  :parent nami-play/tests
  (let ((backend (make-recording-backend)))
    (with-scheduler (s backend :lookahead 1/5)
      (is eq :scheduled (play-pattern 'a (nami-patterns:fast 64 (tone 1))))
      ;; Beat 0 is at 1/5 s (the start plus one lookahead). Each step renders
      ;; from the horizon to the beat at now + lookahead.
      (is equal '(0 0 0) (step-at s backend 0))
      ;; Onsets every 1/16 beat: k = 0..3 in [0, 1/5), k = 4..6 in [1/5, 2/5).
      (is equal '(4 0 1/5) (step-at s backend 1/10))
      (is equal '(3 1/5 2/5) (step-at s backend 1/5))
      ;; A clock that does not advance (or goes back) sends nothing.
      (is equal '(0 2/5 2/5) (step-at s backend 1/5))
      (is equal '(0 2/5 2/5) (step-at s backend 1/10))
      ;; Onsets every 1/16 beat in [0, 2/5): k = 0..6, each once, at 1/5 + k/32 s.
      (is equal (loop for k from 0 to 6 collect (+ 1/5 (/ k 32)))
          (onsets backend))
      (is equal '(0 0 0) (multiple-value-list (late-count))))))

(define-test stall-late-and-dropped
  :parent nami-play/tests
  (let ((backend (make-recording-backend)))
    (with-scheduler (s backend :lookahead 1/5)
      (play-pattern 'a (dense 1))
      (step-at s backend 0)
      (step-at s backend 1/10)
      (step-at s backend 1/5)
      (is equal '(1/5 13/40) (onsets backend))
      ;; Stall: 2 s after the last step. The window is [2/5, 22/5) beats,
      ;; onsets k/4 for k = 2..17 at 1/5 + k/8 s. Now is 11/5 s: onsets before
      ;; 2 s (k = 2..14) are more than a lookahead late and dropped; k = 15
      ;; (83/40 s) is late but sent; k = 16 (11/5 s, exactly now) and k = 17
      ;; are on time.
      (is equal '(3 2/5 22/5) (step-at s backend 11/5))
      (is equal '(1/5 13/40 83/40 11/5 93/40) (onsets backend))
      (is equal '(1 13 0) (multiple-value-list (late-count)))
      (reset-late-count)
      (is equal '(0 0 0) (multiple-value-list (late-count))))))

(defclass flaky-backend (recording-backend)
  ((calls :initform 0 :accessor flaky-calls))
  (:documentation "Signals on every third note."))

(defmethod backend-note ((b flaky-backend) instrument args onset end)
  (when (zerop (mod (incf (flaky-calls b)) 3))
    (error "flaky backend"))
  (call-next-method))

(define-test backend-errors-contained
  :parent nami-play/tests
  (let ((backend (make-instance 'flaky-backend)))
    (with-scheduler (s backend :lookahead 1/5)
      (play-pattern 'a (dense 1))
      (loop for now from 0 to 2 by 1/10
            do (step-at s backend now))
      ;; Up to 11/5 s: onsets 1/5 + k/8 < 11/5, k = 0..15.
      (is = 16 (flaky-calls backend))
      (is = 11 (length (recording-notes backend)))
      (let ((counts (log-counts (nami-play::scheduler-log s))))
        (is = 1 (length counts))
        (is = 5 (cdr (first counts)))))))

(define-test stop-and-stop-all
  :parent nami-play/tests
  (let ((backend (make-recording-backend)))
    (with-scheduler (s backend :lookahead 1/5)
      (is equal '(:scheduled 0) (multiple-value-list (play-pattern 'a (dense 1))))
      (play-pattern 'b (dense 2))
      (play-pattern 'c (dense 3))
      (is equal '(a b c) (sort (pattern-players) #'string< :key #'symbol-name))
      (step-at s backend 0)
      (step-at s backend 1)
      (is equal '(1 2 3) (sort (remove-duplicates (freqs backend)) #'<))
      (stop-pattern 'a)
      (is equal '(b c) (sort (pattern-players) #'string< :key #'symbol-name))
      (let ((before (length (recording-notes backend))))
        (step-at s backend 2)
        (let ((new (nthcdr before (freqs backend))))
          (true new)
          (is equal '(2 3) (sort (remove-duplicates new) #'<))))
      (stop-all-patterns)
      (is equal '() (pattern-players))
      (let ((before (length (recording-notes backend))))
        (step-at s backend 3)
        (is = before (length (recording-notes backend))))
      ;; A failing trial keeps the old state; the condition is the third value.
      (multiple-value-bind (status swap condition) (play-pattern 'q (boom))
        (is eq :kept status)
        (is eq nil swap)
        (true (typep condition 'error)))
      (is equal '() (pattern-players)))))

(define-test seed-reaches-player
  :parent nami-play/tests
  (let ((backend (make-recording-backend)))
    (with-scheduler (s backend :lookahead 1/5)
      (flet ((player () (gethash 'a (nami-play::scheduler-players s))))
        (play-pattern 'a (dense 1) :seed 7)
        (is = 7 (nami-patterns:context-seed (nami-play::player-pending-context (player))))
        (step-at s backend 1)
        (is = 7 (nami-patterns:context-seed (nami-play::player-context (player))))
        ;; A replacement's seed applies from its swap.
        (is equal '(:scheduled 4) (multiple-value-list (play-pattern 'a (dense 2) :seed 8)))
        (is = 7 (nami-patterns:context-seed (nami-play::player-context (player))))
        (is = 8 (nami-patterns:context-seed (nami-play::player-pending-context (player))))
        (step-at s backend 3)
        (is = 8 (nami-patterns:context-seed (nami-play::player-context (player))))))))

(define-test tempo-at-horizon
  :parent nami-play/tests
  (let ((backend (make-recording-backend)))
    (with-scheduler (s backend :lookahead 1/5)
      (play-pattern 'a (dense 1))
      (is = 120 (pattern-tempo))
      (step-at s backend 0)
      (step-at s backend 1/10)
      (step-at s backend 1/5)
      (let ((sent (recording-notes backend)))
        (is equal '(1/5 13/40) (onsets backend))
        ;; The horizon is beat 2/5, at 2/5 s. From there a beat is 1 s.
        (is = 60 (setf (pattern-tempo) 60))
        (is = 60 (pattern-tempo))
        ;; Now 1/2: the window is [2/5, 7/10) beats; onset 1/2 beat at 1/2 s
        ;; (at 120 bpm it would have been 9/20 s).
        (is equal '(1 2/5 7/10) (step-at s backend 1/2))
        (is equal sent (subseq (recording-notes backend) 0 2))
        (is equal '(1/5 13/40 1/2) (onsets backend))
        ;; The note's end follows the new tempo too: 1/4 beat = 1/4 s.
        (is = 3/4 (fourth (third (recording-notes backend)))))
      (fail (setf (pattern-tempo) 60.0) 'nami-patterns:time-not-rational)
      (fail (setf (pattern-tempo) 0) 'nami-patterns:pattern-error)
      (is = 60 (pattern-tempo)))))

(define-test no-server
  :parent nami-play/tests
  (let ((nami-play::*scheduler* nil)
        (server (find-symbol "*SERVER*" (nami-play::engine-package))))
    (progv (list server) (list nil)
      (fail (play-pattern 'a (tone 1)) 'play-error))
    (is eq nil nami-play::*scheduler*)
    (is equal '() (pattern-players))
    (is equal '(0 0 0) (multiple-value-list (late-count)))
    (is eq nil (shutdown-scheduler))))

(defclass wall-backend (recording-backend) ()
  (:documentation "A recording backend whose clock is wall time, exact."))

(defmethod backend-now ((b wall-backend))
  (/ (get-internal-real-time) internal-time-units-per-second))

(define-test thread-runs
  :parent nami-play/tests
  (let* ((hook-symbol (find-symbol "*NOTIFICATION-HOOK*" (nami-play::engine-package)))
         (original (symbol-value hook-symbol))
         (seen '())
         (previous (lambda (n) (push n seen)))
         (backend (make-instance 'wall-backend))
         (nami-play::*scheduler* nil)
         (nami-play::*tempo* 120))
    (setf (symbol-value hook-symbol) previous)
    (unwind-protect
         ;; As PLAY-PATTERN does when it starts the scheduler: the player
         ;; goes in at horizon 0, then the thread starts.
         (let ((s (nami-play::make-scheduler backend :log (quiet-log))))
           (setf nami-play::*scheduler* s)
           (is equal '(:scheduled 0)
               (multiple-value-list (play-pattern 'a (nami-patterns:fast 64 (tone 1)))))
           (is eq s (nami-play::launch-scheduler s))
           (true (sb-thread:thread-alive-p (nami-play::scheduler-thread s)))
           ;; The scheduler's hook counts :late and chains to the previous one.
           (true (not (eq previous (symbol-value hook-symbol))))
           (funcall (symbol-value hook-symbol) '(:late :node-id 1 :late-by 10))
           (funcall (symbol-value hook-symbol) '(:error :kind 1 :node-id 2 :message "x"))
           (is = 2 (length seen))
           (is = 1 (nth-value 2 (late-count)))
           (sleep 1/2)
           (let ((thread (nami-play::scheduler-thread s)))
             (is eq nil (shutdown-scheduler))
             (false (sb-thread:thread-alive-p thread)))
           (is eq previous (symbol-value hook-symbol))
           ;; Idempotent.
           (is eq nil (shutdown-scheduler))
           (let ((n (length (recording-notes backend))))
             (true (plusp n))
             (is = n (length (remove-duplicates (onsets backend))))
             ;; Nothing more arrives after shutdown.
             (sleep 1/10)
             (is = n (length (recording-notes backend))))
           (is equal '() (pattern-players)))
      (shutdown-scheduler)
      (setf (symbol-value hook-symbol) original))))

(define-test thread-survives-errors
  :parent nami-play/tests
  (let* ((backend (make-instance 'wall-backend))
         (nami-play::*scheduler* nil)
         (nami-play::*tempo* 120))
    (unwind-protect
         (let ((s (nami-play::make-scheduler backend :log (quiet-log))))
           ;; A player whose query fails on every window, installed directly.
           (setf (gethash 'q (nami-play::scheduler-players s))
                 (nami-play::make-player 'q (boom) nil 0 (nami-patterns:make-context)))
           (setf nami-play::*scheduler* s)
           (play-pattern 'a (nami-patterns:fast 64 (tone 1)))
           (nami-play::launch-scheduler s)
           (sleep 3/10)
           (true (sb-thread:thread-alive-p (nami-play::scheduler-thread s)))
           (true (plusp (length (recording-notes backend))))
           (true (plusp (reduce #'+ (log-counts (nami-play::scheduler-log s)) :key #'cdr))))
      (shutdown-scheduler))))

(define-test launch-reanchors
  :parent nami-play/tests
  ;; Time spent before the thread starts (building instruments) moves beat 0.
  (let* ((backend (make-recording-backend))
         (nami-play::*scheduler* nil)
         (nami-play::*tempo* 120)
         (s (nami-play::make-scheduler backend :log (quiet-log) :lookahead 1/5)))
    (is = 1/5 (beat->seconds (nami-play::scheduler-transport s) 0))
    (setf nami-play::*scheduler* s)
    (play-pattern 'a (dense 1))
    (setf (backend-now backend) 10)
    (unwind-protect
         (progn
           (nami-play::launch-scheduler s)
           (is = 51/5 (beat->seconds (nami-play::scheduler-transport s) 0))
           (setf (backend-now backend) 101/10)
           (sleep 1/5))
      (shutdown-scheduler))
    (is = 51/5 (third (first (recording-notes backend))))))

(defclass gone-backend (wall-backend)
  ((gone :initform nil :accessor gone-p))
  (:documentation "Once GONE-P, every note signals the client's ENGINE-GONE."))

(defmethod backend-note ((b gone-backend) instrument args onset end)
  (when (gone-p b)
    (error (find-symbol "ENGINE-GONE" (nami-play::engine-package))))
  (call-next-method))

(define-test engine-gone-stops-thread
  :parent nami-play/tests
  (let* ((hook-symbol (find-symbol "*NOTIFICATION-HOOK*" (nami-play::engine-package)))
         (original (symbol-value hook-symbol))
         (gone (find-symbol "ENGINE-GONE" (nami-play::engine-package)))
         (backend (make-instance 'gone-backend))
         (nami-play::*scheduler* nil)
         (nami-play::*tempo* 120)
         (log (quiet-log)))
    (unwind-protect
         (let ((s (nami-play::make-scheduler backend :log log)))
           (setf nami-play::*scheduler* s)
           (play-pattern 'a (dense 1))
           (nami-play::launch-scheduler s)
           (setf (gone-p backend) t)
           (sb-thread:join-thread (nami-play::scheduler-thread s) :default nil :timeout 5)
           (false (sb-thread:thread-alive-p (nami-play::scheduler-thread s)))
           (is eq original (symbol-value hook-symbol))
           (true (find gone (log-counts log) :key (lambda (e) (second (car e)))))
           (is equal '() (pattern-players)))
      (shutdown-scheduler)
      (setf (symbol-value hook-symbol) original))))
