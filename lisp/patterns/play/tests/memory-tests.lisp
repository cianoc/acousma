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

(define-test stall-run-smoke
  :parent nami-play/tests
  ;; STALL-RUN (test.sh measure-stall) reports, for each density, the first
  ;; step after a stall. Only its keys and the skip are checked here: the
  ;; measured numbers are reported, never asserted.
  (let ((reports (nami-play/measure:stall-run :densities '(16) :gap 10 :quiet t)))
    (is = 1 (length reports))
    (let ((r (first reports)))
      (is = 16 (getf r :events-per-second))
      (is = 10 (getf r :gap))
      (true (realp (getf r :first-step-seconds)))
      (true (integerp (getf r :bytes-consed)))
      (true (plusp (getf r :notes-sent)))
      (true (plusp (getf r :stalled-beats)))
      (is = 0 (getf r :dropped)))))
