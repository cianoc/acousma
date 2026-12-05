(in-package #:acousma)

;;;; The ugen registry. A ugen is defined once with DEFINE-UGEN: its inputs
;;;; (with roles, ranges and defaults), its state, the Odin it lowers to, a
;;;; pure-Lisp reference implementation, and metadata the test framework reads
;;;; (latency, characteristic frequency, ...). Everything is f64, and the
;;;; operation order of a ugen's Odin is the contract with its reference: change
;;;; neither without changing both (and the ugen's :VERSION).
;;;;
;;;; libm functions are declared as foreign procs (m_<name>): they are the same
;;;; functions SBCL's TAN, SIN, ... call for a double, so references can match
;;;; bit for bit.

(defparameter *compiler-version* "0.4.0"
  "The version of the defsynth compiler; part of every synthdef hash.")

;;; Odin text helpers

(defun odin-f64 (x)
  "An exact Odin f64 literal for the double X (a hex bit pattern)."
  (format nil "f64(0h~16,'0X)" (double-bits x)))

(defun odin-string-literal (string)
  "STRING as an Odin string literal."
  (with-output-to-string (s)
    (write-char #\" s)
    (loop for ch across string
          for code = (char-code ch)
          do (cond ((char= ch #\") (write-string "\\\"" s))
                   ((char= ch #\\) (write-string "\\\\" s))
                   ((or (< code 32) (= code 127)) (format s "\\x~2,'0X" code))
                   (t (write-char ch s))))
    (write-char #\" s)))

(defun odin-identifier (string)
  "STRING mapped to a valid Odin identifier: anything but ASCII letters and
digits becomes _, and a leading digit gets a s_ prefix."
  (let ((id (map 'string (lambda (ch)
                           (if (and (< (char-code ch) 128) (alphanumericp ch))
                               (char-downcase ch)
                               #\_))
                 string)))
    (if (or (zerop (length id)) (digit-char-p (char id 0)))
        (concatenate 'string "s_" id)
        id)))


;;; The registry

(defstruct (ugen (:constructor %make-ugen))
  (name nil :type symbol :read-only t)
  (op nil :type keyword :read-only t)        ; the IR op: the name as a keyword
  (inputs '() :read-only t)                  ; ((name :role r :range r :default d :units u) ...)
  (state '() :read-only t)                   ; state field names (symbols)
  (coefficients nil :read-only t)            ; (lambda (coef-operand ...) -> lines) or NIL
  (sample nil :read-only t)                  ; (lambda (signal-operand ...) -> lines)
  (reference nil :read-only t)               ; (lambda (sample-rate) -> (lambda (inputs) -> y))
  (latency 0 :read-only t)
  (min-block-size 1 :read-only t)
  (characteristic nil :read-only t)
  (max-output 1d6 :read-only t)
  (description nil :read-only t)
  (version 1 :read-only t)
  (libm '() :read-only t))                   ; libm functions the code calls, e.g. ("tan")

(defvar *ugens* (make-hash-table :test 'equal)
  "Ugens by symbol name. Operators in a body are matched by symbol name, so
they work from any package.")

(defun find-ugen (symbol)
  "The ugen named by SYMBOL's name, or NIL."
  (and (symbolp symbol) symbol
       (values (gethash (symbol-name symbol) *ugens*))))

(defun find-ugen-by-op (op)
  "The ugen whose IR op is the keyword OP, or NIL."
  (find-ugen op))

(defun input-name (input) (first input))
(defun input-role (input) (getf (rest input) :role))
(defun input-range (input) (getf (rest input) :range))
(defun input-default (input) (getf (rest input) :default))

(defun ugen-inputs-with-role (ugen role)
  "The positions of UGEN's inputs with ROLE, in declaration order."
  (loop for input in (ugen-inputs ugen)
        for i from 0
        when (eq (input-role input) role) collect i))

(defun normalize-ugen-input (ugen-name spec)
  "SPEC, (name &key (role :signal) range default units), checked, with every key present."
  (let ((spec (if (symbolp spec) (list spec) spec)))
    (destructuring-bind (name &key (role :signal) range default units) spec
      (unless (and (symbolp name) name (not (keywordp name)))
        (error "define-ugen ~S: input name ~S is not a symbol." ugen-name name))
      (unless (member role '(:signal :coef))
        (error "define-ugen ~S: input ~S has role ~S; expected :SIGNAL or :COEF." ugen-name name role))
      (when range
        (unless (and (consp range) (= (length range) 2) (every #'realp range)
                     (<= (first range) (second range)))
          (error "define-ugen ~S: input ~S has range ~S; expected (lo hi), lo <= hi."
                 ugen-name name range)))
      (unless (or (null default) (realp default))
        (error "define-ugen ~S: input ~S has default ~S; expected a number." ugen-name name default))
      (list name :role role
                 :range (and range (mapcar (lambda (x) (coerce x 'double-float)) range))
                 :default (and default (coerce default 'double-float))
                 :units units))))

(defun register-ugen (name inputs &key state coefficients sample reference (latency 0)
                                       (min-block-size 1) characteristic (max-output 1d6)
                                       description (version 1) libm)
  "Checks and registers ugen NAME; the function behind DEFINE-UGEN. Returns NAME."
  (check-type name (and symbol (not null) (not keyword)))
  (when (member (symbol-name name) '("+" "*" "OUT" "LIST" "PARAM" "CONST" "INPUT" "%INPUT")
                :test #'string=)
    (error "define-ugen: ~S names a built-in operator or IR op." name))
  (let ((inputs (mapcar (lambda (spec) (normalize-ugen-input name spec)) inputs)))
    (let ((names (mapcar (lambda (i) (symbol-name (input-name i))) inputs)))
      (unless (= (length names) (length (remove-duplicates names :test #'string=)))
        (error "define-ugen ~S: duplicate input names in ~S." name names)))
    (unless (functionp sample)
      (error "define-ugen ~S: :sample must be a function." name))
    (unless (or (null coefficients) (functionp coefficients))
      (error "define-ugen ~S: :coefficients must be a function or NIL." name))
    (when (and (find :coef inputs :key #'input-role) (null coefficients))
      (error "define-ugen ~S: it has :coef inputs but no :coefficients." name))
    (unless (functionp reference)
      (error "define-ugen ~S: :reference must be a function." name))
    (unless (every (lambda (s) (and (symbolp s) s (not (keywordp s)))) state)
      (error "define-ugen ~S: :state must be a list of symbols, not ~S." name state))
    (check-type latency (integer 0))
    (check-type min-block-size (integer 1))
    (check-type version (integer 0))
    (check-type max-output (real 0))
    (unless (every #'stringp libm)
      (error "define-ugen ~S: :libm must be a list of strings, not ~S." name libm))
    (when characteristic
      (unless (and (consp characteristic) (= (length characteristic) 2)
                   (member (first characteristic) '(:fundamental :cutoff :center))
                   (find (symbol-name (second characteristic)) inputs
                         :key (lambda (i) (symbol-name (input-name i))) :test #'string=))
        (error "define-ugen ~S: :characteristic ~S must be (:fundamental, :cutoff or :center input)."
               name characteristic)))
    (setf (gethash (symbol-name name) *ugens*)
          (%make-ugen :name name :op (intern (symbol-name name) :keyword)
                      :inputs inputs :state state :coefficients coefficients :sample sample
                      :reference reference :latency latency :min-block-size min-block-size
                      :characteristic characteristic
                      :max-output (coerce max-output 'double-float)
                      :description description :version version :libm libm))
    name))

(defmacro define-ugen (name (&rest inputs) &key state coefficients sample reference (latency 0)
                                                (min-block-size 1) characteristic (max-output 1d6)
                                                description (version 1) libm)
  "Defines ugen NAME, usable in DEFSYNTH bodies as (NAME input ...). Internal.

INPUTS: each (name &key (role :signal) range default units). A :SIGNAL input
is read every sample; a :COEF input is constant per segment, and the
coefficients that depend on it are recomputed at start and when it changes
(every sample if it is audio-rate). RANGE is (lo hi).

STATE: names of the per-instance state fields (zero at start).

COEFFICIENTS: (lambda (coef-input ...) -> lines) and SAMPLE: (lambda
(signal-input ...) -> lines), each called with the Odin expressions of the
:COEF (resp. :SIGNAL) inputs in declaration order, returning lines of Odin.
In those lines $name is a node-local name (a state field, a coefficient or a
temporary) and $out is the ugen's output, which SAMPLE must declare. sr (the
sample rate) is in scope. Coefficients that SAMPLE reads are kept in the
state when every :COEF input is constant per segment.

REFERENCE: (lambda (sample-rate) -> (lambda (inputs) -> y)), a fresh closure
per run taking the list of every input's value at one sample, in declaration
order, and implementing the same equations in the same order.

CHARACTERISTIC: NIL, (:fundamental input), (:cutoff input) or (:center
input). LIBM: names of the libm functions the code calls (as m_<name>).
VERSION is part of the hash of every synthdef using the ugen."
  `(register-ugen ',name ',inputs
                  :state ',state :coefficients ,coefficients :sample ,sample :reference ,reference
                  :latency ,latency :min-block-size ,min-block-size
                  :characteristic ',characteristic :max-output ,max-output
                  :description ,description :version ,version :libm ',libm))

(defun ugen-metadata (name)
  "A plist describing ugen NAME (a symbol, matched by name), or NIL: :NAME
:INPUTS (each (name :role :range :default :units)) :STATE :COEFFICIENTS
:SAMPLE :REFERENCE :LATENCY :MIN-BLOCK-SIZE :CHARACTERISTIC :MAX-OUTPUT
:DESCRIPTION :VERSION :LIBM."
  (let ((u (find-ugen name)))
    (and u
         (list :name (ugen-name u) :inputs (ugen-inputs u) :state (ugen-state u)
               :coefficients (ugen-coefficients u) :sample (ugen-sample u)
               :reference (ugen-reference u) :latency (ugen-latency u)
               :min-block-size (ugen-min-block-size u) :characteristic (ugen-characteristic u)
               :max-output (ugen-max-output u) :description (ugen-description u)
               :version (ugen-version u) :libm (ugen-libm u)))))

;;; Node-local names in ugen code: $name -> n<id>_name, $out -> n<id>.

(defun local-name-char-p (ch)
  (or (char<= #\a ch #\z) (char<= #\A ch #\Z) (char<= #\0 ch #\9) (char= ch #\_)))

(defun map-local-names (line fn)
  "LINE with every $name replaced by (FUNCALL FN name)."
  (with-output-to-string (s)
    (let ((i 0) (n (length line)))
      (loop while (< i n)
            do (let ((ch (char line i)))
                 (if (and (char= ch #\$) (< (1+ i) n) (local-name-char-p (char line (1+ i))))
                     (let ((end (or (position-if-not #'local-name-char-p line :start (1+ i)) n)))
                       (write-string (funcall fn (string-downcase (subseq line (1+ i) end))) s)
                       (setf i end))
                     (progn (write-char ch s) (incf i))))))))

(defun local-names-in (lines)
  "The $names used in LINES, in order of first use."
  (let ((names '()))
    (dolist (line lines (nreverse names))
      (map-local-names line (lambda (name) (pushnew name names :test #'string=) "")))))

(defun declared-local-names (lines)
  "The $names LINES declare (a line starting \"$name :=\"), in order."
  (loop for line in lines
        for trimmed = (string-left-trim '(#\Space #\Tab) line)
        for end = (and (> (length trimmed) 1) (char= (char trimmed 0) #\$)
                       (or (position-if-not #'local-name-char-p trimmed :start 1) (length trimmed)))
        when (and end (search " :=" trimmed :start2 end :end2 (min (length trimmed) (+ end 3))))
          collect (string-downcase (subseq trimmed 1 end))))

(defun localize (id lines)
  "LINES with their $names made local to node ID."
  (mapcar (lambda (line)
            (map-local-names line (lambda (name)
                                    (if (string= name "out")
                                        (format nil "n~D" id)
                                        (format nil "n~D_~A" id name)))))
          lines))

(defun ugen-code (ugen coef-operands signal-operands)
  "(values coefficient-lines sample-lines kept-coefficients) of UGEN for the
given operand expressions, with $names unexpanded. KEPT-COEFFICIENTS are the
coefficients SAMPLE reads, in declaration order."
  (let* ((coefficient-lines (and (ugen-coefficients ugen)
                                 (apply (ugen-coefficients ugen) coef-operands)))
         (sample-lines (apply (ugen-sample ugen) signal-operands))
         (used (local-names-in sample-lines)))
    (values coefficient-lines sample-lines
            (remove-if-not (lambda (name) (member name used :test #'string=))
                           (declared-local-names coefficient-lines)))))

(defun ugen-fingerprint (ugen)
  "What identifies UGEN's compiled code, for the content hash: its name,
version, state, libm functions and code for placeholder operands."
  (let ((coef (loop for i in (ugen-inputs-with-role ugen :coef) collect (format nil "<~D>" i)))
        (signal (loop for i in (ugen-inputs-with-role ugen :signal) collect (format nil "<~D>" i))))
    (multiple-value-bind (coefficient-lines sample-lines) (ugen-code ugen coef signal)
      (list (symbol-name (ugen-name ugen)) (ugen-version ugen)
            (mapcar #'symbol-name (ugen-state ugen)) (ugen-libm ugen)
            coefficient-lines sample-lines))))

(defun ugens-used (ir)
  "The ugens the nodes of IR use, sorted by name."
  (sort (remove-duplicates (loop for node in ir
                                 for u = (find-ugen-by-op (second node))
                                 when u collect u))
        #'string< :key (lambda (u) (symbol-name (ugen-name u)))))

(defun libm-functions-used (ir)
  "The names of the libm functions the nodes of IR use, sorted."
  (sort (remove-duplicates (loop for u in (ugens-used ir) append (copy-list (ugen-libm u)))
                           :test #'string=)
        #'string<))

;;; The ugens of plan 1, unchanged in code.

(define-ugen saw ((freq :range (0d0 24000d0) :default 440d0 :units "Hz"))
  ;; Phase starts at 0. Each sample: y = 2*phase - 1, then phase += freq / sr,
  ;; then phase -= floor(phase).
  :state (phase)
  :sample (lambda (freq)
            (list "$out := (2 * $phase) - 1"
                  (format nil "$phase += ~A / sr" freq)
                  "$phase -= m_floor($phase)"))
  :reference (lambda (sr)
               (let ((sr (coerce sr 'double-float))
                     (phase 0d0))
                 (declare (type double-float sr phase))
                 (lambda (inputs)
                   (let ((freq (coerce (first inputs) 'double-float))
                         (y (- (* 2d0 phase) 1d0)))
                     (declare (type double-float freq y))
                     (incf phase (/ freq sr))
                     (decf phase (ffloor phase))
                     y))))
  :characteristic (:fundamental freq)
  :libm ("floor")
  :description "Naive (aliasing) sawtooth from -1 to 1, rising.")

(defun lpf-reference-coefficients (freq q sr)
  "(values a1 a2 a3) of the Cytomic SVF, in the emitted order."
  (declare (type double-float freq q sr))
  (let* ((g (tan (/ (* pi (min freq (* 0.49d0 sr))) sr)))
         (k (/ 1d0 q))
         (a1 (/ 1d0 (+ 1d0 (* g (+ g k)))))
         (a2 (* g a1))
         (a3 (* g a2)))
    (values a1 a2 a3)))

(define-ugen lpf ((in)
                  (freq :role :coef :range (10d0 24000d0) :default 1000d0 :units "Hz")
                  (q :role :coef :range (0.1d0 40d0) :default 0.707d0))
  ;; Cytomic/TPT state-variable lowpass. Coefficients: g = tan(pi *
  ;; min(freq, 0.49*sr) / sr), k = 1 / q, a1 = 1 / (1 + g*(g + k)),
  ;; a2 = g*a1, a3 = g*a2. Each sample: v3 = x - ic2, v1 = a1*ic1 + a2*v3,
  ;; v2 = ic2 + a2*ic1 + a3*v3, ic1 = 2*v1 - ic1, ic2 = 2*v2 - ic2, y = v2.
  :state (ic1 ic2)
  :coefficients (lambda (freq q)
                  (list (format nil "$g := m_tan((~A * min(~A, ~A * sr)) / sr)"
                                (odin-f64 pi) freq (odin-f64 0.49d0))
                        (format nil "$k := 1 / ~A" q)
                        "$a1 := 1 / (1 + ($g * ($g + $k)))"
                        "$a2 := $g * $a1"
                        "$a3 := $g * $a2"))
  :sample (lambda (x)
            (list (format nil "$v3 := ~A - $ic2" x)
                  "$v1 := ($a1 * $ic1) + ($a2 * $v3)"
                  "$v2 := ($ic2 + ($a2 * $ic1)) + ($a3 * $v3)"
                  "$ic1 = (2 * $v1) - $ic1"
                  "$ic2 = (2 * $v2) - $ic2"
                  "$out := $v2"))
  :reference (lambda (sr)
               (let ((sr (coerce sr 'double-float))
                     (ic1 0d0) (ic2 0d0) (a1 0d0) (a2 0d0) (a3 0d0)
                     (last-freq nil) (last-q nil))
                 (declare (type double-float sr ic1 ic2 a1 a2 a3))
                 (lambda (inputs)
                   (destructuring-bind (x freq q) inputs
                     (let ((x (coerce x 'double-float))
                           (freq (coerce freq 'double-float))
                           (q (coerce q 'double-float)))
                       (declare (type double-float x freq q))
                       ;; Recompute at start and whenever freq or q changes.
                       (unless (and (eql freq last-freq) (eql q last-q))
                         (multiple-value-setq (a1 a2 a3) (lpf-reference-coefficients freq q sr))
                         (setf last-freq freq last-q q))
                       (let* ((v3 (- x ic2))
                              (v1 (+ (* a1 ic1) (* a2 v3)))
                              (v2 (+ (+ ic2 (* a2 ic1)) (* a3 v3))))
                         (declare (type double-float v3 v1 v2))
                         (setf ic1 (- (* 2d0 v1) ic1)
                               ic2 (- (* 2d0 v2) ic2))
                         v2))))))
  :characteristic (:cutoff freq)
  :libm ("tan")
  :description "Cytomic state-variable lowpass, 12 dB/octave.")
