(in-package #:nami-scales/tests)

;;; Parsed note names, note steps, spellings and step frequencies are cached;
;;; the caches change no result and are shared safely between threads.

(define-test caches-keep-results
  :parent nami-scales/tests
  (let ((s12 (make-scale :12-edo :reference-step :a4))
        (s19 (make-scale :19-edo :reference-step :a4)))
    (dotimes (i 2)
      (is = 61 (note-step s12 :c+4))
      (is = 96 (note-step s19 :c+4))
      (fail (note-step s12 :c^4) 'pitch-error)
      (true (pitch-p :c4))
      (false (pitch-p :bd))
      (fail (parse-note :h4) 'pitch-error)
      (is = 440d0 (step-freq s12 69))
      (is = 261.6255653005986d0 (resolve-pitch (note :c 4) (make-pitch-env :scale s12)))
      (is = 196d0 (round-to (resolve-pitch (chord-tone :root)
                                           (make-pitch-env :scale s12 :harmony (chord :g7 :octave 3)))))))
  ;; the step frequency is computed once per scale and step
  (let ((s (make-scale :12-edo :reference-step :a4)))
    (true (eq (step-freq s 61) (step-freq s 61)))))

(defun round-to (x) (/ (round (* x 100)) 100d0))

(define-test caches-across-threads
  :parent nami-scales/tests
  (let* ((s (make-scale :31-edo :reference-step :a4))
         (env (make-pitch-env :scale s))
         (names '(:c4 :c^4 :dv4 :e+4 :f-4 :g^^4 :a4 :b-3))
         (expected (mapcar (lambda (k) (resolve-pitch k (make-pitch-env :scale (make-scale :31-edo :reference-step :a4))))
                           names))
         (threads (loop repeat 4
                        collect (sb-thread:make-thread
                                 (lambda ()
                                   (loop repeat 2000
                                         always (equal expected
                                                       (mapcar (lambda (k) (resolve-pitch k env)) names))))))))
    (true (every #'sb-thread:join-thread threads))))

;;; Past the cache's limit a step's frequency is computed on every call: the
;;; result is the same and the cache does not grow.
(define-test freq-cache-limit
  :parent nami-scales/tests
  (let* ((s (make-scale :12-edo :reference-step :a4))
         (limit nami-scales::+freq-cache-limit+))
    (loop for k from 0 below limit do (step-freq s k))
    (is = limit (hash-table-count (nami-scales::scale-freqs s)))
    (let ((beyond (+ limit 100)))
      (true (< (abs (- (log (* 440d0 (expt 2d0 (/ (- beyond 69) 12d0))))
                       (log (step-freq s beyond))))
               1d-12))
      (is = (step-freq s beyond) (resolve-pitch (midi beyond) (make-pitch-env :scale s)))
      (false (nth-value 1 (gethash beyond (nami-scales::scale-freqs s)))))
    (is = limit (hash-table-count (nami-scales::scale-freqs s)))
    ;; steps cached before the limit was reached still are
    (true (eq (step-freq s 69) (step-freq s 69)))))

;;; Fractional steps and degrees are computed with typed double-floats; the
;;; frequency is the same whichever way it is reached.
(define-test fractional-resolution-agrees
  :parent nami-scales/tests
  (dolist (m (list (mode :dorian :d4) (mode :minor :a3 :scale :just-c)
                   (make-mode :31-edo-a440 :d4 '(5 3 5 5 5 3 5))
                   (make-mode (make-scale :bohlen-pierce :reference-step 0) 0 '(2 1 2 1 2 1 2 1 1))))
    (let ((env (make-pitch-env :mode m)))
      (loop for d from -12.25d0 to 12d0 by 0.37d0
            do (multiple-value-bind (step scale) (resolve-step (degree d) env)
                 (true (= (step-freq scale step) (resolve-pitch (degree d) env))))
               (multiple-value-bind (step scale) (resolve-step (degree d :octave 1) env)
                 (true (= (step-freq scale step) (resolve-pitch (degree d :octave 1) env)))))
      (let ((tenv (make-pitch-env :mode m :transpose 3)))
        (dolist (d '(5/2 -7/3 2.5d0 -1.75d0 4d0))
          (multiple-value-bind (step scale) (resolve-step (degree d) tenv)
            (true (= (step-freq scale step) (resolve-pitch (degree d) tenv))))
          (multiple-value-bind (step scale) (resolve-step (degree d) env)
            (true (= (step-freq scale step) (resolve-pitch (degree d) env))))))
      ;; an integral double-float degree lands on the integer step
      (is = (resolve-pitch (degree 2) env) (resolve-pitch (degree 2d0) env))))
  ;; a fractional step past the cache, and a double step, agree with cents
  (let ((s (find-scale :12-edo-a440)))
    (true (< (abs (- (step-freq s 60.5d0) (* 440d0 (expt 2d0 (/ (- 60.5d0 69) 12))))) 1d-9))
    (is = (step-freq s 60.5d0) (step-freq s 121/2))))
