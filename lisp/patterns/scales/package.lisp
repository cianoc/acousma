(defpackage #:nami-scales
  (:use #:cl)
  (:export
   ;; conditions
   #:scale-error #:scale-error-detail #:scale-error-value
   #:pitch-error #:pitch-error-pitch #:pitch-error-missing
   #:scala-error #:scala-error-file #:scala-error-line))
