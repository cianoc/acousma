(defpackage #:nami-play
  (:use #:cl #:nami-patterns)
  (:local-nicknames (#:engine #:acousma)) ; engine client name
  (:export #:make-rate-limited-log #:log-error #:log-counts #:*log*
           #:backend-now #:backend-build #:backend-note
           #:recording-backend #:make-recording-backend #:recording-notes
           #:engine-backend #:make-engine-backend #:backend-server))
