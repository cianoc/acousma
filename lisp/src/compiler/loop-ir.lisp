(in-package #:acousma)

;;;; Rate classes (spec, compiler stage 2) and the loop IR (stage 7) that
;;;; EMIT-SYNTHDEF prints.
;;;;
;;;; Every node of the graph IR gets a rate class:
;;;;
;;;;   :constant  a :const node
;;;;   :init      depends only on constants and (sample-rate), and is not a
;;;;              :const node: computed once per synthdef, in LOAD
;;;;   :block     depends on a parameter and on nothing :sample: constant
;;;;              between parameter events, computed in UPDATE
;;;;   :sample    depends on an audio input or on ugen state: computed every
;;;;              sample, in SEGMENT
;;;;
;;;; (:out nodes have none.) A ugen's coefficients (the code of its :coef
;;;; inputs) get the class of those inputs, a :constant one counting as
;;;; :init: init-rate coefficients are computed in LOAD and kept in Shared,
;;;; block-rate ones in UPDATE and kept in the state, and sample-rate ones
;;;; every sample.
;;;;
;;;; Arithmetic on constants is never folded here: it is init-rate, so the
;;;; emitted code computes it at run time in LOAD, in the order written.

(defparameter *rate-order* '(:constant :init :block :sample))

(defun slower-rate-p (a b)
  "True when rate class A is slower (changes less often) than B."
  (< (position a *rate-order*) (position b *rate-order*)))

(defun combined-rate (rates)
  "The rate class of a computation over values of RATES: the fastest of
them, and at least :init (a computation is never a :constant node)."
  (reduce (lambda (a b) (if (slower-rate-p a b) b a)) rates :initial-value :init))

(defun expression-op-p (op)
  "True when OP is an arithmetic or expression-language IR op computed from
its operands alone (no state)."
  (or (member op '(:+ :- :* :/ :neg))
      (and (find op *expression-operators* :key #'third)
           (not (eq op :sample-rate)))))

(defun node-rate-classes (ir)
  "A vector of the rate class of each node of IR, by id: :constant, :init,
:block or :sample (NIL for :out)."
  (let ((rates (make-array (length ir))))
    (dolist (node ir rates)
      (destructuring-bind (id op &rest operands) node
        (setf (aref rates id)
              (cond ((eq op :const) :constant)
                    ((eq op :sample-rate) :init)
                    ((eq op :param) :block)
                    ((eq op :input) :sample)
                    ((eq op :out) nil)
                    ((find-ugen-by-op op) :sample)
                    ((expression-op-p op)
                     (combined-rate (mapcar (lambda (i) (aref rates i)) operands)))
                    (t (error "Unknown IR op ~S." op))))))))

(defun node-param-deps (ir)
  "A vector of the parameter indices each node of IR depends on, by id."
  (let ((deps (make-array (length ir) :initial-element '())))
    (dolist (node ir deps)
      (destructuring-bind (id op &rest operands) node
        (setf (aref deps id)
              (case op
                (:param (list (first operands)))
                ((:const :out :input) '())
                (t (reduce #'union (mapcar (lambda (i) (aref deps i)) operands)
                           :initial-value '()))))))))

(defun ugen-role-operands (node role)
  "The operand ids of the ugen NODE (id op . operands) for its inputs with ROLE."
  (let ((ugen (find-ugen-by-op (second node))))
    (mapcar (lambda (i) (nth i (cddr node))) (ugen-inputs-with-role ugen role))))

;;; The loop IR. A step is (:value id), computing the value of node ID, or
;;; (:coefficients id), computing the coefficients of the ugen node ID.
;;; Later stages extend it (the initial state image, per-sample regions).

(defstruct (loop-ir (:constructor %make-loop-ir))
  (ir '() :read-only t)                 ; the graph IR
  (rates #() :read-only t)              ; NODE-RATE-CLASSES
  (coefficient-rates #() :read-only t)  ; by id: a ugen's coefficients' rate class, else NIL
  (load '() :read-only t)               ; steps computed once in LOAD, in IR order
  (update '() :read-only t)             ; ((param-index ...) (step ...)) groups, see LOWER-TO-LOOP-IR
  (segment '() :read-only t)            ; ids of the :sample nodes, in IR order
  (shared-values '()))                   ; ids of the init values kept in Shared (read outside LOAD)

(defun loop-ir-node (lir id)
  (nth id (loop-ir-ir lir)))

(defun loop-ir-rate (lir id)
  (aref (loop-ir-rates lir) id))

(defun step-reads (lir step)
  "The node ids STEP reads."
  (destructuring-bind (kind id) step
    (let ((node (loop-ir-node lir id)))
      (ecase kind
        (:value (cddr node))
        (:coefficients (ugen-role-operands node :coef))))))

(defun segment-node-reads (lir id)
  "The node ids the per-sample code of the :sample node ID reads."
  (let ((node (loop-ir-node lir id)))
    (cond ((eq (second node) :input) '())
          ((find-ugen-by-op (second node))
           (append (ugen-role-operands node :signal)
                   (when (eq (aref (loop-ir-coefficient-rates lir) id) :sample)
                     (ugen-role-operands node :coef))))
          (t (cddr node)))))

(defun loop-ir-output-reads (lir)
  "The node ids the :out nodes write."
  (loop for node in (loop-ir-ir lir)
        when (eq (second node) :out) append (cdddr node)))

(defun loop-ir-segment-reads (lir)
  "The node ids SEGMENT reads: by its per-sample code and the outputs."
  (remove-duplicates (append (loop for id in (loop-ir-segment lir)
                                   append (segment-node-reads lir id))
                             (loop-ir-output-reads lir))))

(defun loop-ir-update-steps (lir)
  (loop for (nil steps) in (loop-ir-update lir) append steps))

(defun lower-to-loop-ir (ir)
  "The loop IR of the graph IR IR:

LOAD: the init nodes and the coefficients of ugens whose :coef inputs are
all constant or init-rate, in IR order: computed once, into Shared.

UPDATE: the block nodes (but parameters) and the coefficients of ugens
whose fastest :coef input is block-rate, grouped by the parameters they
depend on, as ((param-index ...) (step ...)), the indices sorted: a group
is recomputed at start and after an event for one of its parameters. Steps
are in IR order within a group, and groups depending on fewer parameters
come first, so a step's inputs are recomputed before it.

SEGMENT: the sample nodes, in IR order (a ugen's sample-rate coefficients
are computed with it)."
  (let* ((rates (node-rate-classes ir))
         (deps (node-param-deps ir))
         (coefficient-rates (make-array (length ir) :initial-element nil))
         (load '())
         (block-steps '())
         (segment '()))
    (dolist (node ir)
      (destructuring-bind (id op &rest operands) node
        (declare (ignore operands))
        (let ((ugen (find-ugen-by-op op)))
          (when (and ugen (ugen-coefficients ugen))
            (let ((rate (combined-rate (mapcar (lambda (i) (aref rates i))
                                               (ugen-role-operands node :coef)))))
              (setf (aref coefficient-rates id) rate)
              (case rate
                (:init (push (list :coefficients id) load))
                (:block (push (list :coefficients id) block-steps))))))
        (case (aref rates id)
          (:init (push (list :value id) load))
          (:block (unless (eq op :param) (push (list :value id) block-steps)))
          (:sample (push id segment)))))
    (flet ((step-deps (step)
             (destructuring-bind (kind id) step
               (sort (copy-list
                      (if (eq kind :value)
                          (aref deps id)
                          (reduce #'union (mapcar (lambda (i) (aref deps i))
                                                  (ugen-role-operands (nth id ir) :coef))
                                  :initial-value '())))
                     #'<))))
      (let ((groups '()))               ; ((deps step ...) ...), newest first
        (dolist (step (nreverse block-steps))
          (let* ((d (step-deps step))
                 (group (assoc d groups :test #'equal)))
            (if group
                (push step (cdr group))
                (push (list d step) groups))))
        (let ((lir (%make-loop-ir
                    :ir ir :rates rates :coefficient-rates coefficient-rates
                    :load (nreverse load)
                    :update (stable-sort (mapcar (lambda (g) (list (first g) (reverse (rest g))))
                                                 (reverse groups))
                                         #'< :key (lambda (g) (length (first g))))
                    :segment (nreverse segment))))
          ;; Init values read outside LOAD are kept in Shared.
          (setf (loop-ir-shared-values lir)
                (sort (remove-duplicates
                       (remove-if-not (lambda (i) (eq (aref rates i) :init))
                                      (append (loop for step in (loop-ir-update-steps lir)
                                                    append (step-reads lir step))
                                              (loop-ir-segment-reads lir))))
                      #'<))
          lir)))))
