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
;;;;   :sample    depends on an audio input or on state (a ugen's, z1's or
;;;;              fb's): computed every sample, in SEGMENT
;;;;
;;;; (:out nodes have none.) :pack and :chan nodes compute nothing (they name
;;;; channels of other nodes): they get the fastest class of their operands,
;;;; :constant included, and no phase computes them. A ugen's coefficients (the code of its :coef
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

(defun feedback-op-p (op)
  "True for the IR ops with one sample of state of their own: :z1, :fb-var
and :fb (graph.lisp)."
  (member op '(:z1 :fb-var :fb)))

(defun alias-op-p (op)
  "True for the ops that compute nothing but name channels of other nodes."
  (member op '(:pack :chan)))

(defun node-inputs (node)
  "The node ids NODE (id op . operands) reads: its operands but literals."
  (destructuring-bind (op &rest operands) (rest node)
    (case op
      ((:const :param :input :sample-rate :fb-var) '())
      (:chan (list (first operands)))
      (:out (rest operands))
      (t operands))))

(defun node-rate-classes (ir)
  "A vector of the rate class of each node of IR, by id: :constant, :init,
:block or :sample (NIL for :out)."
  (let ((rates (make-array (length ir))))
    (dolist (node ir rates)
      (destructuring-bind (id op &rest operands) node
        (declare (ignore operands))
        (flet ((input-rates () (mapcar (lambda (i) (aref rates i)) (node-inputs node))))
          (setf (aref rates id)
                (cond ((eq op :const) :constant)
                      ((eq op :sample-rate) :init)
                      ((eq op :param) :block)
                      ((eq op :input) :sample)
                      ((eq op :out) nil)
                      ((alias-op-p op)
                       (reduce (lambda (a b) (if (slower-rate-p a b) b a)) (input-rates)))
                      ((find-ugen-by-op op) :sample)
                      ((feedback-op-p op) :sample)
                      ((expression-op-p op) (combined-rate (input-rates)))
                      (t (error "Unknown IR op ~S." op)))))))))

(defun node-param-deps (ir)
  "A vector of the parameter indices each node of IR depends on, by id."
  (let ((deps (make-array (length ir) :initial-element '())))
    (dolist (node ir deps)
      (setf (aref deps (first node))
            (if (eq (second node) :param)
                (list (third node))
                (reduce #'union (mapcar (lambda (i) (aref deps i)) (node-inputs node))
                        :initial-value '()))))))

(defun ugen-role-operands (node role)
  "The operand ids of the ugen NODE (id op . operands) for its inputs with ROLE."
  (let ((ugen (find-ugen-by-op (second node))))
    (mapcar (lambda (i) (nth i (cddr node))) (ugen-inputs-with-role ugen role))))

;;; The loop IR. A step is (:value id), computing the value of node ID, or
;;; (:coefficients id), computing the coefficients of the ugen node ID, on
;;; each of its channels. Later stages extend it (per-sample regions).
;;;
;;; A node of width N is computed as N scalar computations for now, one per
;;; channel (Task 12 packs them into SIMD lanes). Channel k of node ID is
;;; named n<id> when the node is width 1, else n<id>c<k>; its ugen variables
;;; are that name, _, the variable's name.
;;;
;;; It also holds the layout of the state and of Shared, as Odin field names
;;; (all f64): the state is p (the parameters), then STATE-FIELDS; Shared is
;;; the initial state image (a whole State), sample_rate, then SHARED-FIELDS.
;;; A field named n<id> (n<id>c<k>) holds node ID's value (channel k), and
;;; n<id>_<name> (n<id>c<k>_<name>) a ugen's state variable or kept
;;; coefficient. The channels of one variable of a width-N node are N
;;; consecutive fields, channel 0 first, so that they can become one vector
;;; of N lanes.

(defstruct (loop-ir (:constructor %make-loop-ir))
  (ir '() :read-only t)                 ; the graph IR
  (nodes #() :read-only t)              ; the graph IR as a vector, by id
  (types #() :read-only t)              ; IR-VALUE-TYPES
  (rates #() :read-only t)              ; NODE-RATE-CLASSES
  (coefficient-rates #() :read-only t)  ; by id: a ugen's coefficients' rate class, else NIL
  (kept-coefficients #() :read-only t)  ; by id: a ugen's kept coefficient names, else NIL
  (load '() :read-only t)               ; steps computed once in LOAD, in IR order
  (update '() :read-only t)             ; ((param-index ...) (step ...)) groups, see LOWER-TO-LOOP-IR
  (segment '() :read-only t)            ; ids of the :sample nodes, in IR order
  ;; The layout, set by LOWER-TO-LOOP-IR:
  (shared-values '())                   ; ids of the init values kept in Shared (read outside LOAD)
  (ugen-state-fields '())               ; the state of the nodes in SEGMENT (NODE-STATE-FIELDS), in order
  (regions '())                         ; LOOP-IR-REGIONS's
  (load-coefficient-fields '())         ; kept init-rate coefficients, in Shared
  (update-coefficient-fields '())       ; kept block-rate coefficients, in the state
  (block-value-fields '())              ; the block values, in the state, in UPDATE order
  (state-initial-values '()))           ; ((field . id) ...): image fields set to node ID's value
                                        ; (a :constant or :init node) in LOAD; the rest are 0

(defun loop-ir-node (lir id)
  (aref (loop-ir-nodes lir) id))

(defun loop-ir-rate (lir id)
  (aref (loop-ir-rates lir) id))

(defun loop-ir-width (lir id)
  (value-type-width (aref (loop-ir-types lir) id)))

(defun resolve-channel (lir id k)
  "The node and channel that channel K of node ID is, through :pack and
:chan: (values node-id channel), the node computed by a phase or a
parameter, constant or input. A width-1 node is the same on every channel."
  (let ((node (loop-ir-node lir id))
        (k (if (= (loop-ir-width lir id) 1) 0 k)))
    (case (second node)
      (:pack (resolve-channel lir (nth k (cddr node)) 0))
      (:chan (resolve-channel lir (third node) (fourth node)))
      (t (values id k)))))

(defun channel-base (lir id k)
  "The name of channel K of the computed node ID: n<id>, or n<id>c<k> when
the node is wider than 1."
  (if (= (loop-ir-width lir id) 1)
      (format nil "n~D" id)
      (format nil "n~Dc~D" id k)))

(defun node-channel-bases (lir id)
  (loop for k below (loop-ir-width lir id) collect (channel-base lir id k)))

(defun channel-fields (lir id names)
  "The fields of variables NAMES of node ID: per name, one per channel."
  (loop for name in names
        append (mapcar (lambda (base) (format nil "~A_~A" base name)) (node-channel-bases lir id))))

(defun resolved-reads (lir ids)
  "The computed nodes (and parameters, constants and inputs) that reading
the nodes IDS reads, through :pack and :chan."
  (loop for id in ids
        for node = (loop-ir-node lir id)
        append (if (alias-op-p (second node))
                   (resolved-reads lir (node-inputs node))
                   (list id))))

(defun step-reads (lir step)
  "The node ids STEP reads."
  (destructuring-bind (kind id) step
    (let ((node (loop-ir-node lir id)))
      (resolved-reads lir (ecase kind
                            (:value (cddr node))
                            (:coefficients (ugen-role-operands node :coef)))))))

(defun segment-node-reads (lir id)
  "The node ids the per-sample code of the :sample node ID reads."
  (let ((node (loop-ir-node lir id)))
    (resolved-reads
     lir
     ;; (An :fb node reads its variable: it stores its value there.)
     (cond ((member (second node) '(:input :fb-var)) '())
           ((find-ugen-by-op (second node))
            (append (ugen-role-operands node :signal)
                    (when (eq (aref (loop-ir-coefficient-rates lir) id) :sample)
                      (ugen-role-operands node :coef))))
           (t (cddr node))))))

(defun loop-ir-output-reads (lir)
  "The node ids the :out nodes write."
  (resolved-reads lir (loop for node in (loop-ir-ir lir)
                            when (eq (second node) :out) append (cdddr node))))

(defun loop-ir-segment-reads (lir)
  "The node ids SEGMENT reads: by its per-sample code and the outputs."
  (remove-duplicates (append (loop for id in (loop-ir-segment lir)
                                   append (segment-node-reads lir id))
                             (loop-ir-output-reads lir))))

(defun node-state-fields (lir id)
  "The state fields of the :sample node ID, on every channel: a ugen's state
variables, the previous value (prev) of a :z1 or :fb-var node, else none.
(An :fb node's state is its variable's.)"
  (let* ((op (second (loop-ir-node lir id)))
         (ugen (find-ugen-by-op op)))
    (cond (ugen (channel-fields lir id (mapcar (lambda (f) (string-downcase (symbol-name f)))
                                               (ugen-state ugen))))
          ((member op '(:z1 :fb-var)) (channel-fields lir id '("prev"))))))

(defun loop-ir-update-steps (lir)
  (loop for (nil steps) in (loop-ir-update lir) append steps))

(defun loop-ir-state-fields (lir)
  "The state's fields after p, in order."
  (append (loop-ir-ugen-state-fields lir) (loop-ir-update-coefficient-fields lir)
          (loop-ir-block-value-fields lir)))

(defun loop-ir-shared-fields (lir)
  "Shared's fields after the image and sample_rate, in order."
  (append (loop for id in (loop-ir-shared-values lir) append (node-channel-bases lir id))
          (loop-ir-load-coefficient-fields lir)))

(defun loop-ir-kept-coefficient-fields (lir id)
  "The fields of the kept coefficients of the ugen node ID, on every channel."
  (channel-fields lir id (aref (loop-ir-kept-coefficients lir) id)))

(defun steps-coefficient-ugens (steps)
  "The ugen node ids of the :coefficients steps among STEPS, in order."
  (loop for (kind id) in steps when (eq kind :coefficients) collect id))

(defun ugen-kept-coefficients (ugen)
  "The names of the coefficients the per-sample code of UGEN reads
(UGEN-CODE's kept coefficients), in declaration order. Operand expressions
do not change which are kept."
  (nth-value 2 (ugen-code ugen (ugen-placeholder-operands ugen :coef)
                          (ugen-placeholder-operands ugen :signal))))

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
         (types (ir-value-types ir))
         (nodes (coerce ir 'vector))
         (coefficient-rates (make-array (length ir) :initial-element nil))
         (kept (make-array (length ir) :initial-element nil))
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
              (setf (aref coefficient-rates id) rate
                    (aref kept id) (ugen-kept-coefficients ugen))
              (case rate
                (:init (push (list :coefficients id) load))
                (:block (push (list :coefficients id) block-steps))))))
        (unless (alias-op-p op)
          (case (aref rates id)
            (:init (push (list :value id) load))
            (:block (unless (eq op :param) (push (list :value id) block-steps)))
            (:sample (push id segment))))))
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
                    :ir ir :nodes nodes :types types
                    :rates rates :coefficient-rates coefficient-rates
                    :kept-coefficients kept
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
          (setf (loop-ir-regions lir) (find-regions lir))
          ;; The layout.
          (let ((update-steps (loop-ir-update-steps lir)))
            (setf (loop-ir-ugen-state-fields lir)
                  (loop for id in (loop-ir-segment lir) append (node-state-fields lir id))
                  (loop-ir-load-coefficient-fields lir)
                  (loop for id in (steps-coefficient-ugens (loop-ir-load lir))
                        append (loop-ir-kept-coefficient-fields lir id))
                  (loop-ir-update-coefficient-fields lir)
                  (loop for id in (steps-coefficient-ugens update-steps)
                        append (loop-ir-kept-coefficient-fields lir id))
                  (loop-ir-block-value-fields lir)
                  (loop for (kind id) in update-steps
                        when (eq kind :value) append (node-channel-bases lir id))))
          lir)))))

;;; Regions (spec, compiler stage 4). The :sample nodes form regions: the
;;; connected components of the graph of :sample nodes and the :sample
;;; nodes they read (through :pack and :chan). Constant, init and block
;;; values a region reads are its inputs, not part of it. Each region is one
;;; fused loop, its state loaded before the loop and stored after it. As
;;; every read between :sample nodes is inside one region, no value crosses
;;; from one region to another: each writes its own outputs.
;;;
;;; A region is :per-sample when it holds a node with state (a ugen, :z1,
;;; :fb-var or :fb): its samples depend on the one before. Otherwise it is
;;; :vector (arithmetic, expression operators, libm calls and audio inputs
;;; only), and can be computed several samples at a time.

(defun find-regions (lir)
  "The regions of the loop IR LIR, ordered by their first node: each a plist
(:kind k :nodes (id ...) :width w), nodes in IR order, w the widest node's
width."
  (let* ((segment (loop-ir-segment lir))
         (parent (make-hash-table)))
    (labels ((root (id)
               (let ((p (gethash id parent id)))
                 (if (= p id) id (setf (gethash id parent) (root p)))))
             (join (a b)
               (let ((ra (root a)) (rb (root b)))
                 (unless (= ra rb)
                   (setf (gethash (max ra rb) parent) (min ra rb))))))
      (dolist (id segment)
        (setf (gethash id parent) id))
      (dolist (id segment)
        (dolist (r (segment-node-reads lir id))
          (when (eq (loop-ir-rate lir r) :sample)
            (join id r))))
      (let ((groups '()))                 ; ((root id ...) ...), newest first, ids reversed
        (dolist (id segment)
          (let ((group (assoc (root id) groups)))
            (if group
                (push id (cdr group))
                (push (list (root id) id) groups))))
        (loop for (nil . ids) in (sort groups #'< :key #'first)
              for nodes = (reverse ids)
              collect (list :kind (if (some (lambda (id)
                                              (let ((op (second (loop-ir-node lir id))))
                                                (or (find-ugen-by-op op) (feedback-op-p op))))
                                            nodes)
                                      :per-sample
                                      :vector)
                            :nodes nodes
                            :width (reduce #'max nodes :key (lambda (id) (loop-ir-width lir id)))))))))

(defun region-kind (region) (getf region :kind))
(defun region-nodes (region) (getf region :nodes))

(defun synthdef-regions (name)
  "The regions of synthdef NAME: a list of (:kind k :nodes (id ...) :width
w), one per connected component of its :sample nodes (graph IR ids, in IR
order), ordered by first node. K is :per-sample when the region holds a
node with state (a ugen, z1 or fb), else :vector; W is its widest node's
width. Each region is emitted as one fused loop; a :vector region is
vectorised across time (see *VECTORIZE-ACROSS-TIME*)."
  (loop-ir-regions (lower-to-loop-ir (synthdef-ir name))))
