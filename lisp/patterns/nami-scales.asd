;;;; Nami scales: tunings, scales, modes, chords and symbolic pitch for
;;;; nami-patterns. It depends on nothing but SBCL; the tests add Parachute.

(defsystem "nami-scales"
  :description "Nami scales: tunings, Scala files, scales, modes, chords and symbolic pitch."
  :version "0.1.0"
  :license "GPL-3.0-or-later"
  :pathname "scales/"
  :serial t
  :components ((:file "package")
               (:file "conditions")
               (:file "ratio")
               (:file "tuning")
               (:file "scala")
               (:file "names")
               (:file "scale")
               (:file "mode")
               (:file "nearest")
               (:file "pitch")
               (:file "chord")
               (:file "resolve")
               (:file "key-table"))
  :in-order-to ((test-op (test-op "nami-scales/tests"))))

(defsystem "nami-scales/tests"
  :description "Parachute tests for nami-scales."
  :license "GPL-3.0-or-later"
  :depends-on ("nami-scales" "nami-patterns/doc-tools" "parachute")
  :pathname "scales/tests/"
  :serial t
  :components ((:file "package")
               (:file "condition-tests")
               (:file "tuning-tests")
               (:file "scala-tests")
               (:file "scale-tests")
               (:file "mode-tests")
               (:file "pitch-tests")
               (:file "chord-tests")
               (:file "key-table-tests")
               (:file "review-fix-tests")
               (:file "cache-tests"))
  :perform (test-op (o c)
             (let ((report (uiop:symbol-call :parachute :test :nami-scales/tests)))
               (unless (eq (uiop:symbol-call :parachute :status report) :passed)
                 (error "nami-scales/tests failed")))))
