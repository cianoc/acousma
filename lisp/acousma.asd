;;;; Acousma: the Common Lisp side. The engine is a separate process (see
;;;; engine/main/main.odin); this system launches it and talks to it through
;;;; the C-ABI client library (client/client.odin) over shared-memory rings.

(defsystem "acousma"
  :description "Client for the Acousma audio engine."
  :version "0.1.0"
  :license "Proprietary"
  :depends-on ("cffi" "bordeaux-threads" "uiop")
  :pathname "src/"
  :serial t
  :components ((:file "package")
               (:file "ffi")
               (:file "protocol")
               (:file "futures")
               (:file "profile")
               (:file "server")
               (:file "compiler/ugens")
               (:file "compiler/ugen-library")
               (:file "compiler/graph")
               (:file "compiler/defsynth")
               (:file "compiler/loop-ir")
               (:file "compiler/emit")
               (:file "compiler/build")
               (:file "compiler/jobs")
               (:file "compiler/wrap")
               (:file "nodes")
               (:file "render"))
  :in-order-to ((test-op (test-op "acousma/tests"))))

(defsystem "acousma/tests"
  :description "Parachute tests for Acousma."
  :depends-on ("acousma" "parachute")
  :pathname "tests/"
  :serial t
  :components ((:file "package")
               (:file "protocol-tests")
               (:file "server-tests")
               (:file "compiler-tests")
               (:file "reference")
               (:file "e2e-tests"))
  ;; Signals an error when any test fails, so `asdf:test-system` (and the
  ;; Makefile's test-lisp, which exits nonzero on an error) sees the failure.
  ;; A BATCHED-BUILD-FALLBACK warning is an error here (see
  ;; CALL-WITH-BATCHED-BUILD-FALLBACK-AS-ERROR).
  :perform (test-op (o c)
             (uiop:symbol-call
              :acousma/tests :call-with-batched-build-fallback-as-error
              (lambda ()
                (let ((report (uiop:symbol-call :parachute :test :acousma/tests)))
                  (unless (eq (uiop:symbol-call :parachute :status report) :passed)
                    (error "acousma/tests failed")))))))

(defsystem "acousma/realtime-tests"
  :description "Real-time smoke tests for Acousma. They open the audio device
and play a tone; run them with `make test-realtime`, not `make test`."
  :depends-on ("acousma" "parachute")
  :pathname "tests/"
  :components ((:file "realtime-tests"))
  :perform (test-op (o c)
             (let ((report (uiop:symbol-call :parachute :test :acousma/realtime-tests)))
               (unless (eq (uiop:symbol-call :parachute :status report) :passed)
                 (error "acousma/realtime-tests failed")))))

(defsystem "acousma/loopback-tests"
  :description "The loopback latency test: plays clicks on a loopback device
(BlackHole) and captures them with build/loopback-probe. It opens audio
devices; run it with `make test-loopback`, not `make test`."
  :depends-on ("acousma" "acousma/tests" "parachute")
  :pathname "tests/"
  :components ((:file "loopback-tests"))
  :perform (test-op (o c)
             (let ((report (uiop:symbol-call :parachute :test :acousma/loopback-tests)))
               (unless (eq (uiop:symbol-call :parachute :status report) :passed)
                 (error "acousma/loopback-tests failed")))))

(defsystem "acousma/measure"
  :description "Measurement tools for Acousma: the offline synthdef harness
(harness/harness.odin) and, built on it, test signals and measurements."
  :depends-on ("acousma" "cffi" "parachute")
  :pathname "measure/"
  :serial t
  :components ((:file "package")
               (:file "harness")
               (:file "signals")
               (:file "export")
               (:file "measurements")
               (:file "contracts"))
  :in-order-to ((test-op (test-op "acousma/measure-tests"))))

(defsystem "acousma/measure-tests"
  :description "Parachute tests for acousma/measure, and the contract tests
generated from ugen metadata (run with one scratch synthdef cache)."
  :depends-on ("acousma/measure" "acousma/tests" "parachute")
  :pathname "tests/"
  :serial t
  :components ((:file "measure-tests")
               (:file "contract-tests"))
  ;; A BATCHED-BUILD-FALLBACK warning is an error here, as in acousma/tests.
  :perform (test-op (o c)
             (uiop:symbol-call
              :acousma/tests :call-with-batched-build-fallback-as-error
              (lambda ()
                (let ((measure (uiop:symbol-call :parachute :test :acousma/measure-tests))
                      (contract (uiop:symbol-call :acousma/contract-tests :run)))
                  (unless (eq (uiop:symbol-call :parachute :status measure) :passed)
                    (error "acousma/measure-tests failed"))
                  (unless (eq (uiop:symbol-call :parachute :status contract) :passed)
                    (error "acousma/contract-tests failed")))))))
