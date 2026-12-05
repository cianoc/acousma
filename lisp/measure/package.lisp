(defpackage #:acousma/measure
  (:use #:cl)
  (:nicknames #:am)
  (:local-nicknames (#:ac #:acousma))
  (:export
   ;; The harness (harness.lisp)
   #:*harness-library-path*
   #:load-harness-library
   #:harness-error
   #:harness-error-message
   #:harness-library
   #:open-synthdef-library
   #:close-synthdef-library
   #:library-block-size
   #:library-sample-rate
   #:library-defs
   #:synthdef-info
   #:synthdef-info-name
   #:synthdef-info-params
   #:synthdef-info-num-in
   #:synthdef-info-num-out
   #:synthdef-info-latency
   #:run-synthdef
   #:fft-real
   #:window
   #:now-ns))
