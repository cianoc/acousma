(in-package #:acousma)

;;;; DEFSYNTH and the synthdef registry.

(defstruct (synthdef (:constructor %make-synthdef) (:conc-name %synthdef-))
  (name nil :type symbol :read-only t)
  (ir '() :read-only t)
  (params '() :read-only t)             ; ((symbol default) ...) in index order
  (num-outputs 0 :read-only t)          ; channels, counted from the widths of the OUT values
  (ugen-fingerprints '() :read-only t)) ; UGEN-FINGERPRINT of each ugen it inlines, by name,
                                        ; taken when it was defined

(defvar *synthdefs* (make-hash-table :test 'eq)
  "Defined synthdefs by name (a symbol).")

(defun find-synthdef (name &optional (errorp t))
  "The synthdef named NAME (a symbol, or a synthdef, returned as is)."
  (cond ((synthdef-p name) name)
        ((gethash name *synthdefs*))
        (errorp (error "No synthdef named ~S is defined." name))))

(defun define-synthdef (name params body &key param-ranges internal)
  "Compiles and registers synthdef NAME; the function behind DEFSYNTH.
PARAM-RANGES and INTERNAL are for internal synthdefs (see BUILD-GRAPH)."
  (check-type name (and symbol (not null)))
  (multiple-value-bind (ir params num-outputs ugens)
      (build-graph name params body :param-ranges param-ranges :internal internal)
    (setf (gethash name *synthdefs*)
          (%make-synthdef :name name :ir ir :params params :num-outputs num-outputs
                          :ugen-fingerprints (mapcar (lambda (u) (ugen-fingerprint (gethash u *ugens*)))
                                                     ugens)))
    name))

(defmacro defsynth (name (&rest params) &body body)
  "Defines synthdef NAME. PARAMS is a list of (parameter default); parameters
are double-floats, numbered from 0 in the order written. The BODY forms are
(OUT bus signal), BUS a literal integer: the signal's channels go to
consecutive channels from BUS. Signals are numbers, parameter names,
ugen calls such as (SAW freq), (SIN-OSC freq), (PULSE freq width), (LPF in
freq q), (HPF in freq q), (BPF in freq q) and (ONEPOLE in freq) (see
ugen-library.lisp; inputs by position, then by keyword, as (LPF x :q 2), a
missing one taking its default) or of ugens defined with DEFUGEN, (+ a b ...), (- a b ...), (- a) (a sign flip), (* a b ...), (/ a b) and (/ a)
(the reciprocal); (min a b), (max a b), (abs x), (floor x), (sqrt x), (sin x), (cos x),
(tan x), (exp x), (log x); the comparisons (< a b), (<= a b), (> a b), (>= a b), (= a b)
and (/= a b), giving 1 or 0; (if c a b), a where c is not 0 (NaN included) and b
otherwise, chosen per sample with both branches evaluated every sample (as in
SuperCollider, so stateful ugens in either branch keep advancing); pi and
(sample-rate); and (let ((name value) ...) body ...) and let*, which name
signals (no nodes are created for the names; a name shadows a parameter).

Feedback of one sample: (z1 x) is x's value one sample earlier (0 at the
node's first sample), and (fb (y) expr) is expr's value, in which y names
that value one sample earlier (0 at the first sample; y is bound only
inside the form). Both keep their state per channel and make the code
around them run one sample at a time (see SYNTHDEF-REGIONS).

Multichannel expansion follows SuperCollider: (list a b ...) of
one-channel signals is a signal of that many channels; a list holding a
wider signal is nested. A call with a multichannel argument is computed on
every channel (one-channel arguments are used by every channel, and shorter
lists wrap), and a nested argument expands the call into one per element,
recursively. (chan signal i), I a literal, is element I of a nested signal
or channel I of a flat one; (mix signal) sums the channels left to right;
(splay signal &key (spread 1) (level 1) (center 0) (level-comp t)) spreads
the channels across two, as SuperCollider's Splay.ar. OUT takes a flat
signal only.

The definition is compiled to the graph IR when the DEFSYNTH form is
evaluated (anything else in the body is a SYNTH-COMPILE-ERROR then);
BUILD-SYNTHDEF turns it into a library. Single-float literals are converted
through their printed form, with a style warning. Returns NAME."
  `(define-synthdef ',name ',params ',body))

(defun synthdef-ir (name)
  "The graph IR of synthdef NAME: a list of nodes (id op . operands) in
topological order (see graph.lisp)."
  (%synthdef-ir (find-synthdef name)))

(defun synthdef-params (name)
  "Synthdef NAME's parameters in index order, as a list of (name default):
the library's parameter name (a lowercase string) and the double-float default."
  (mapcar (lambda (p) (list (string-downcase (symbol-name (first p))) (second p)))
          (%synthdef-params (find-synthdef name))))

(defun synthdef-num-outputs (name)
  "The number of output channels of synthdef NAME: the widths of its OUT
signals, summed."
  (%synthdef-num-outputs (find-synthdef name)))

(defun synthdef-library-name (name)
  "The synthdef's display name in the engine: the symbol name, lowercased.
The library itself is named by its content hash."
  (string-downcase (symbol-name (%synthdef-name (find-synthdef name)))))
