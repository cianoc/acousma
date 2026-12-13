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
