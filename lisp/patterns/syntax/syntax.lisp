;;;; The NAMI-SYNTAX:SYNTAX readtable: [ ], { }, #{ }, _ and #f( ).
;;;;
;;;; The standard readtable is never modified: SYNTAX is a copy of it with
;;;; these macro characters added. The reader macros find nami-patterns symbols
;;;; at read time, by package name, so this system does not depend on
;;;; nami-patterns.

(in-package #:nami-syntax)

(defun reader-fail (stream control &rest args)
  (error 'sb-int:simple-reader-error
         :stream stream :format-control control :format-arguments args))

(defun nami-symbol (name stream)
  "The nami-patterns symbol NAME, found now; a reader-error when nami-patterns
is not loaded."
  (let ((package (find-package "NAMI-PATTERNS")))
    (unless package
      (reader-fail stream "Cannot read ~A: load nami-patterns before reading with nami-syntax."
                   name))
    (or (find-symbol name package)
        (reader-fail stream "nami-patterns has no symbol ~A." name))))

(defun read-bracket (stream char)
  (declare (ignore char))
  (cons 'cl:list (read-delimited-list #\] stream t)))

(defun read-brace-elements (stream)
  "The elements up to the closing brace, each top-level symbol named _ replaced
by nami-patterns:silence. A _ nested in a sub-form is left alone."
  (mapcar (lambda (x)
            (if (and (symbolp x)
                     (not (keywordp x))
                     (string= (symbol-name x) "_"))
                (nami-symbol "SILENCE" stream)
                x))
          (read-delimited-list #\} stream t)))

(defun read-brace-form (stream operator)
  "The form for braces whose head is the nami-patterns symbol OPERATOR. Under
*READ-SUPPRESS* (a form skipped by #+ or #-) the elements are read and
skipped, and nil is returned, with no symbol looked up."
  (when *read-suppress*
    (read-delimited-list #\} stream t)
    (return-from read-brace-form nil))
  (let* ((head (nami-symbol operator stream))
         (elements (read-brace-elements stream)))
    (if elements
        (cons head elements)
        (nami-symbol "SILENCE" stream))))

(defun read-brace (stream char)
  (declare (ignore char))
  (read-brace-form stream "SEQ"))

(defun read-hash-brace (stream char arg)
  (declare (ignore char))
  (when (and arg (not *read-suppress*))
    (reader-fail stream "#{ takes no numeric argument."))
  (read-brace-form stream "CAT"))

(defun quote-instrument (items)
  "ITEMS with the value after each :INSTRUMENT key quoted when it is a symbol
other than a keyword. Only key positions (every other element, from the first)
count as keys."
  (loop for (key value) on items by #'cddr
        for rest on items by #'cddr
        collect key
        when (cdr rest)
          collect (if (and (eq key :instrument)
                           (symbolp value)
                           (not (keywordp value)))
                      (list 'cl:quote value)
                      value)))

(defun read-hash-f (stream char arg)
  "#f(k v ...) reads as (nami-patterns:fields k v ...), with a bare symbol after
:instrument quoted. Under *READ-SUPPRESS* the following form is read and
skipped, and nil is returned."
  (declare (ignore char))
  (when *read-suppress*
    (read stream t nil t)
    (return-from read-hash-f nil))
  (when arg
    (reader-fail stream "#f takes no numeric argument."))
  (unless (eql (peek-char nil stream t nil t) #\()
    (reader-fail stream "#f must be followed by a list, as in #f(:freq 440)."))
  (let* ((head (nami-symbol "FIELDS" stream))
         (items (read stream t nil t)))
    (unless (null (cdr (last items)))
      (reader-fail stream "#f needs a proper list of keys and values, not ~S." items))
    (cons head (quote-instrument items))))

(defun read-closer (stream char)
  (reader-fail stream "Unmatched close character ~S." char))

(named-readtables:defreadtable syntax
  (:merge :standard)
  (:macro-char #\[ 'read-bracket)
  (:macro-char #\] 'read-closer)
  (:macro-char #\{ 'read-brace)
  (:macro-char #\} 'read-closer)
  (:dispatch-macro-char #\# #\{ 'read-hash-brace)
  (:dispatch-macro-char #\# #\f 'read-hash-f))

(setf (documentation 'syntax 'cl:readtable)
      "The nami-syntax readtable: the standard one plus brackets, braces and a
silence. Use it with (named-readtables:in-readtable nami-syntax:syntax); load
nami-patterns first, because the reader finds its symbols at read time.

[a b c] reads as (list a b c): a list, which plays as a chord.
{a b c} reads as (nami-patterns:seq a b c), and #{a b c} as
(nami-patterns:cat a b c). A _ that is a top-level element of { } or #{ } reads
as nami-patterns:silence; a _ inside a nested form such as (f _) is left alone,
and a nested { } is read by the same rule. {} and #{} read as silence.
#f(:freq 440 :amp 0.2) reads as (nami-patterns:fields :freq 440 :amp 0.2), and
the values are evaluated as usual, except that a symbol other than a keyword
given as the value of :instrument is quoted: #f(:instrument tone) reads as
(nami-patterns:fields :instrument 'tone). To take the instrument from a
variable, call fields. #F is the same as #f.
] and } are terminating characters that signal a reader-error when unmatched.
In a form skipped by #+ or #- (read with *READ-SUPPRESS*), braces and #f signal
nothing, even with nami-patterns not loaded or a numeric argument to #{ or #f.

Examples:
[1 2 3]
=> (1 2 3)
(mapcar #'nami-patterns:event-value (nami-patterns:query {1 _ 3} 0 4))
=> (1 3)
(mapcar #'nami-patterns:event-value (nami-patterns:query #{1 2} 0 8))
=> (1 2)
(length (nami-patterns:query {1 {2 3}} 0 4))
=> 3
(length (nami-patterns:query {} 0 4))
=> 0
#f(:freq (* 2 220) :amp 1/4)
=> #<FIELDS :FREQ 440 :AMP 1/4>
(nami-patterns:field #f(:instrument tone) :instrument)
=> TONE")
