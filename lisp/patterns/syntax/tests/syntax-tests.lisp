;;;; Tests for the nami-syntax readtable.

(defpackage #:nami-syntax/tests
  (:use #:cl #:parachute))

(in-package #:nami-syntax/tests)

(define-test nami-syntax/tests)

(defun rd (string)
  "Read STRING under the nami-syntax readtable, in CL-USER."
  (let ((*readtable* (named-readtables:find-readtable 'nami-syntax:syntax))
        (*package* (find-package "CL-USER")))
    (read-from-string string)))

(defun np (name) (find-symbol name "NAMI-PATTERNS"))

(defun events-of (pattern start end)
  (mapcar #'nami-patterns:event-value (nami-patterns:query pattern start end)))

(define-test brackets
  :parent nami-syntax/tests
  (is equal '(cl:list 1 2 3) (rd "[1 2 3]"))
  (is equal '(cl:list) (rd "[]"))
  (is equal `(cl:list 1 ,(rd "[2 3]")) (rd "[1 [2 3]]")))

(define-test braces
  :parent nami-syntax/tests
  (is equal `(,(np "SEQ") 1 ,(np "SILENCE") 3) (rd "{1 _ 3}"))
  (is equal `(,(np "CAT") 1 2) (rd "#{1 2}"))
  (is equal `(,(np "CAT") 1 ,(np "SILENCE")) (rd "#{1 _}"))
  (is eq (np "SILENCE") (rd "{}"))
  (is eq (np "SILENCE") (rd "#{}"))
  (is equal `(,(np "SEQ") 1 (,(np "SEQ") 2 3)) (rd "{1 {2 3}}")))

(define-test underscore
  :parent nami-syntax/tests
  ;; only a top-level element of braces is replaced
  (is equal `(,(np "SEQ") ,(rd "(f _)") 1) (rd "{(f _) 1}"))
  (is eq (find-symbol "_" "CL-USER") (second (second (rd "{(f _) 1}"))))
  (is equal `(,(np "SEQ") (,(np "SEQ") ,(np "SILENCE") 1) ,(np "SILENCE"))
      (rd "{{_ 1} _}"))
  (is eq (find-symbol "_" "CL-USER") (rd "_"))
  (is equal `(,(np "SEQ") (cl:list ,(find-symbol "_" "CL-USER")))
      (rd "{[_]}")))

(define-test keyword-underscore
  :parent nami-syntax/tests
  ;; a keyword :_ is not silence
  (is equal `(,(np "SEQ") :_ 1) (rd "{:_ 1}"))
  (is eq :_ (second (rd "{:_ 1}")))
  (is equal `(,(np "CAT") :_ ,(np "SILENCE")) (rd "#{:_ _}")))

(define-test symbols-split-at-closers
  :parent nami-syntax/tests
  (is equal `(,(np "SEQ") ,(intern "A" "CL-USER") ,(intern "B" "CL-USER"))
      (rd "{a b}"))
  (is equal `(cl:list ,(intern "X" "CL-USER")) (rd "[x]"))
  (is equal `(,(np "SEQ") ,(intern "A" "CL-USER")) (rd "{a}")))

(define-test hash-brace-argument
  :parent nami-syntax/tests
  (fail (rd "#2{a b}") 'reader-error))

(define-test read-suppress
  :parent nami-syntax/tests
  ;; A form skipped by #+(or) is read with *READ-SUPPRESS*: nothing signals.
  (is eql 7 (rd "#+(or) {1 _ 2} 7"))
  (is eql 7 (rd "#+(or) #{1 2} 7"))
  (is eql 7 (rd "#+(or) #2{1 2} 7"))
  (is eql 7 (rd "#+(or) [1 {2 #{3}}] 7"))
  ;; Nor when nami-patterns is not loaded (hidden here by a rename).
  (let ((package (find-package "NAMI-PATTERNS")))
    (unwind-protect
         (progn
           (rename-package package "NAMI-PATTERNS-HIDDEN-FOR-A-TEST")
           (is eql 7 (rd "#+(or) {1 _ 2} 7"))
           (is eql 7 (rd "#+(or) #{1 2} 7"))
           (fail (rd "{1 2}") 'reader-error))
      (rename-package package "NAMI-PATTERNS"))))

(define-test evaluation
  :parent nami-syntax/tests
  (let ((p (eval (rd "{60 [64 67]}"))))
    (is = 2 (length (events-of p 0 4)))
    (is equal 60 (first (events-of p 0 4)))
    (true (nami-patterns:tuple-p (second (events-of p 0 4))))
    (is equal '(64 67)
        (nami-patterns:tuple-values (second (events-of p 0 4)))))
  (is = 0 (length (events-of (eval (rd "{}")) 0 4)))
  (is equal '(1 2) (events-of (eval (rd "#{1 2}")) 0 8))
  (is equal '(1 3) (events-of (eval (rd "{1 _ 3}")) 0 4)))

(define-test closers
  :parent nami-syntax/tests
  (fail (rd "]") 'reader-error)
  (fail (rd "}") 'reader-error)
  (fail (rd "[1 2") 'end-of-file)
  (fail (rd "{1 2") 'end-of-file)
  (fail (rd "[1 2}") 'reader-error)
  (fail (rd "{1 2]") 'reader-error))

(define-test not-loaded
  :parent nami-syntax/tests
  ;; the package lookup is at read time; hide the package to see the error
  (let ((pkg (find-package "NAMI-PATTERNS")))
    (unwind-protect
         (progn
           (rename-package pkg "NAMI-PATTERNS-HIDDEN")
           (fail (rd "{1 2}") 'reader-error)
           (let ((c (handler-case (rd "{1 2}") (reader-error (c) c))))
             (true (search "nami-patterns" (princ-to-string c)))))
      (rename-package pkg "NAMI-PATTERNS"))))

(define-test standard-readtable-untouched
  :parent nami-syntax/tests
  (let ((*readtable* (copy-readtable nil)) (*package* (find-package "CL-USER")))
    (let ((sym (read-from-string "[1]")))
      (true (symbolp sym))
      (is equal "[1]" (symbol-name sym))
      (is eq sym (find-symbol "[1]" "CL-USER"))))
  (let ((*readtable* (copy-readtable nil)) (*package* (find-package "CL-USER")))
    (is equal "{1}" (symbol-name (read-from-string "{1}"))))
  ;; and the global readtable, which is what everything else uses
  (let ((*package* (find-package "CL-USER")))
    (is equal "[1]" (symbol-name (read-from-string "[1]")))))

(defun file-text (system file)
  (uiop:read-file-string (asdf:system-relative-pathname system file)))

(define-test nothing-depends-on-nami-syntax
  :parent nami-syntax/tests
  (false (search "nami-syntax" (file-text :nami-patterns "nami-patterns.asd")))
  (false (search "nami-syntax" (file-text :nami-patterns "nami-play.asd")))
  (is equal '("named-readtables")
      (asdf:system-depends-on (asdf:find-system :nami-syntax))))

(define-test doc-examples
  :parent nami-syntax/tests
  (is equal '()
      (uiop:symbol-call :nami-patterns/doc-tools :run-doc-examples
                        "nami-syntax" :readtable 'nami-syntax:syntax))
  (is equal '()
      (uiop:symbol-call :nami-patterns/doc-tools :undocumented-exports
                        "NAMI-SYNTAX")))
