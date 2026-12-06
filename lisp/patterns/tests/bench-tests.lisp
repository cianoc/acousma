;;;; Tests for bench/bench.lisp: the benchmark runs, and its bytes per event
;;;; stay within the agreed garbage target (design doc, "Garbage").

(in-package #:nami-patterns/tests)

(define-test bench-runs
  :parent nami-patterns/tests
  (multiple-value-bind (events bytes per-event)
      (nami-patterns/bench:measure :bars 32)
    (true (> events 0))
    (true (>= bytes 0))
    (true (>= per-event 0)))
  (fail (nami-patterns/bench:measure :bars 16) 'pattern-error)
  ;; The agreed garbage target (design doc, "Garbage").
  (true (<= (nth-value 2 (nami-patterns/bench:measure)) 1300))
  (true (<= (nth-value 2 (nami-patterns/bench:measure :window 1)) 950)))
