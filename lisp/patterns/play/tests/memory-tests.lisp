;;;; Memory over a simulated hour: the generator checkpoint caches stay
;;;; bounded (design doc, "Generators"; bound approved 2026-12-06).

(in-package #:nami-play/tests)

(define-test memory-bounded-over-an-hour
  :parent nami-play/tests
  ;; MEMORY-RUN renders a generator-heavy pattern (8 generators, 64 notes a
  ;; cycle) for a simulated hour at 120 bpm, free-running and looped over
  ;; (0 . 16), without the engine. Each run must end with fewer than 1,000
  ;; checkpoint-cache states and less than 1,000,000 bytes of heap growth.
  (let ((report (nami-play/measure:memory-run :hours 1 :quiet t)))
    (is = 2 (length (getf report :runs)))
    (dolist (run (getf report :runs))
      (let ((end (car (last (getf run :samples)))))
        (is = 60 (getf end :minutes))
        (true (> (getf run :notes) 0))
        (true (< (getf end :cache) 1000)
              "~S: ~:D cache states" (getf run :loop) (getf end :cache))
        (true (< (getf end :growth) 1000000)
              "~S: ~:D bytes of heap growth" (getf run :loop) (getf end :growth))))))
