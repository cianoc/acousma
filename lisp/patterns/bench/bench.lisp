;;;; The garbage benchmark: bytes consed per event when a renderer queries a
;;;; reference loop window by window, as a live renderer does.

(defpackage #:nami-patterns/bench
  (:use #:cl #:nami-patterns)
  (:export #:reference-loop #:measure #:run))

(in-package #:nami-patterns/bench)

(defconstant +bar+ 4 "Beats in a bar (the default cycle).")
(defconstant +warmup-bars+ 16)

(defun reference-loop ()
  "A stack of four parts: step-string drums with an amp, a degraded Euclid
rhythm, a melody with a segmented amp ramp, and a random walk."
  (stack
   (<> (as-field :s (steps "x-x_ |x--x")) (fields :amp 1/2))
   (degrade-by 1/4 (as-field :s (euclid 5 16)))
   (<> (as-field :note (seq 60 62 64 67))
       (as-field :amp (segment 4 (range 1/4 1 saw))))
   (as-field :note (walk (fast 8 :x) :max-step 2 :low 48 :high 72))))

(defun query-windows (pattern ctx first-bar end-bar window)
  "Query PATTERN over consecutive WINDOW-beat windows from FIRST-BAR to
END-BAR through do-events, returning the number of events seen. The callback
only increments a fixnum."
  (let ((events 0)
        (end (* end-bar +bar+)))
    (declare (type fixnum events))
    (loop for start = (* first-bar +bar+) then stop
          for stop = (+ start window)
          while (<= stop end)
          do (do-events ((e) pattern start stop ctx)
               (declare (ignore e))
               (incf events)))
    events))

(defun measure (&key (bars 256) (window 1/8))
  "Warm up over bars 0-15, collect garbage, then query bars 16 to BARS-1 in
consecutive WINDOW-beat windows. Returns (values events bytes
bytes-per-event), counted over the measured bars only. Builds a fresh
reference loop, so no generator cache carries over between calls."
  (unless (and (integerp bars) (> bars +warmup-bars+))
    (error 'pattern-error
           :value bars
           :detail (format nil "bench: bars must be an integer above ~D, got ~S"
                            +warmup-bars+ bars)))
  (let ((pattern (reference-loop))
        (ctx (make-context)))
    (query-windows pattern ctx 0 +warmup-bars+ window)
    (sb-ext:gc :full t)
    (let* ((before (sb-ext:get-bytes-consed))
           (events (query-windows pattern ctx +warmup-bars+ bars window))
           (bytes (- (sb-ext:get-bytes-consed) before)))
      (values events bytes (if (plusp events) (/ bytes events) 0)))))

(defun run ()
  "Print one line for window 1/8 and one for window 1."
  (dolist (window '(1/8 1))
    (multiple-value-bind (events bytes per-event) (measure :window window)
      (format t "nami-patterns bench: ~D events, ~D bytes, ~,1F bytes/event (window ~A beats)~%"
              events bytes (float per-event) window))))
