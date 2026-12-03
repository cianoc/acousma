(defpackage #:acousma
  (:use #:cl)
  (:nicknames #:ac)
  (:export
   ;; Paths and the client library (ffi.lisp)
   #:*odin-path*
   #:*engine-path*
   #:*client-library-path*
   #:shared-library-extension
   #:repository-root
   #:load-client-library
   ;; Wire protocol (protocol.lisp)
   #:+protocol-version+
   #:encode-command
   #:decode-reply
   #:malformed-message
   ;; Futures (futures.lisp)
   #:future
   #:make-future
   #:future-request-id
   #:fulfil
   #:fail
   #:await
   #:future-done-p
   #:future-timeout
   ;; Server lifecycle (server.lisp)
   #:*server*
   #:*notification-hook*
   #:server
   #:server-process
   #:server-shm-name
   #:server-socket-path
   #:server-sample-rate
   #:server-block-size
   #:server-num-outputs
   #:server-output-latency
   #:server-client-id
   #:server-alive-p
   #:boot
   #:send-command
   #:quit
   ;; Conditions
   #:engine-error
   #:engine-error-kind
   #:engine-error-node-id
   #:engine-error-message
   #:engine-gone
   #:command-ring-full
   #:engine-start-failed
   #:engine-start-failed-message
   #:engine-start-failed-exit-code
   #:engine-start-failed-stderr))
