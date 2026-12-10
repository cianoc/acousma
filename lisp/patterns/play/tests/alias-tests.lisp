(in-package #:nami-play/tests)

(define-test no-export-clashes
  :parent nami-play/tests
  (let ((ours '())
        (clashes '()))
    (do-external-symbols (s :nami-play) (push (symbol-name s) ours))
    (do-external-symbols (s (nami-play::engine-package))
      (when (member (symbol-name s) ours :test #'string=)
        (push (symbol-name s) clashes)))
    (is equal '() clashes)))
