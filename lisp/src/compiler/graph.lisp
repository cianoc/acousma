(in-package #:acousma)

;;;; The graph IR: a defsynth body becomes a list of nodes (id op . operands)
;;;; in topological order (every node's inputs have smaller ids). Ops:
;;;;
;;;;   (id :param index name default)  parameter INDEX (ids 0..n-1, declaration order)
;;;;   (id :param index name default min max)  the same, with a range (internal synthdefs)
;;;;   (id :const value)                a double-float constant
;;;;   (id :input k)                    audio input channel K (internal synthdefs: (%input k))
;;;;   (id :<ugen> input ...)           a ugen (see ugen-library.lisp), e.g. (id :lpf in freq q);
;;;;                                    inputs are node ids
;;;;   (id :+ a b)  (id :* a b)         n-ary + and * fold left into binary nodes
;;;;   (id :- a b)                      n-ary - (two or more arguments) folds left too
;;;;   (id :neg a)                      unary -, a sign flip (not 0 - a: (- 0d0) is -0d0)
;;;;   (id :/ a b)                      binary /; a divisor that is the constant 0 is an error
;;;;   (id :/ c a)                      unary / is the reciprocal: c is the constant 1d0
;;;;   (id :min a b)  (id :max a b)     binary min and max
;;;;   (id :abs a)                      absolute value
;;;;   (id :floor a)  (id :sqrt a) ...  libm functions of one operand: :floor :sqrt :sin :cos
;;;;                                    :tan :exp :log (emitted as calls of m_floor, ...)
;;;;   (id :< a b) ...                  comparisons :< :<= :> :>= := :/=, giving 1d0 or 0d0
;;;;   (id :if c a b)                   a where c /= 0 (NaN included) else b, per sample; both
;;;;                                    branches are evaluated (see *EXPRESSION-OPERATORS*)
;;;;   (id :sample-rate)                the sample rate
;;;;   (id :out bus channel ...)        BUS is a literal integer; channels are node ids
;;;;
;;;; let and let* create no nodes: a variable is another name for the node of
;;;; its value (and pi is the constant pi, like any literal).
;;;;
;;;; Identical subexpressions are shared: every node but :out is interned on
;;;; (op . operands). Operand order is kept as written (no reassociation), so
;;;; the arithmetic is exactly what the body says.

(define-condition synth-compile-error (error)
  ((name :initarg :name :initform nil :reader synth-compile-error-name)
   (form :initarg :form :initform nil :reader synth-compile-error-form)
   (message :initarg :message :reader synth-compile-error-message))
  (:report (lambda (c s)
             (format s "Cannot compile synthdef ~S: ~A~@[~%  in: ~S~]"
                     (synth-compile-error-name c)
                     (synth-compile-error-message c)
                     (synth-compile-error-form c)))))

(define-condition single-float-literal (style-warning)
  ((name :initarg :name :reader single-float-literal-name)
   (values :initarg :values :reader single-float-literal-values))
  (:report (lambda (c s)
             (let ((values (single-float-literal-values c)))
               (format s "Synthdef ~S: single-float literal~P ~{~S~^, ~} converted to ~
                          double-float through ~:[its~;their~] printed form. To read ~
                          literals as doubles, (setf ~S '~S)."
                       (single-float-literal-name c) (length values) values (rest values)
                       '*read-default-float-format* 'double-float)))))

(defvar *graph-name*)                   ; the synthdef being compiled, for errors
(defvar *single-floats*)                ; single-float literals seen, for the warning
(defvar *internal-ops* nil)             ; true while compiling an internal synthdef (wrap.lisp)

(defun compile-error (form control &rest args)
  (error 'synth-compile-error :name *graph-name* :form form
                              :message (apply #'format nil control args)))

(defun real-to-double (x)
  "The real X as a double-float. Single floats go through their printed form,
so 440.1 becomes 440.1d0 (not 440.1000061035156d0). Signals an
ARITHMETIC-ERROR if X does not fit."
  (etypecase x
    (double-float x)
    (single-float
     (if (or (sb-ext:float-infinity-p x) (sb-ext:float-nan-p x))
         (coerce x 'double-float)
         (let ((printed (with-standard-io-syntax
                          (let ((*read-default-float-format* 'single-float))
                            (prin1-to-string x)))))
           (with-standard-io-syntax
             (let ((*read-default-float-format* 'double-float)
                   (*read-eval* nil))
               (coerce (read-from-string printed) 'double-float))))))
    (rational (coerce x 'double-float))))

(defun literal-double (x form)
  "The real X as a double-float (see REAL-TO-DOUBLE). Single floats are
recorded for the style warning."
  (when (typep x 'single-float)
    (push x *single-floats*))
  (handler-case (real-to-double x)
    (arithmetic-error ()
      (compile-error form "~S does not fit in a double-float." x))))

;;; The graph under construction

(defstruct (graph (:constructor make-graph ()))
  (nodes (make-array 16 :adjustable t :fill-pointer 0))
  (table (make-hash-table :test 'equal))
  (params '()))                         ; ((symbol . index) ...)

(defun add-node (graph op operands &key (intern t))
  "The id of the node (OP . OPERANDS), creating it unless an identical one
exists (when INTERN)."
  (let ((key (cons op operands)))
    (or (and intern (gethash key (graph-table graph)))
        (let ((id (fill-pointer (graph-nodes graph))))
          (vector-push-extend (list* id op operands) (graph-nodes graph))
          (when intern (setf (gethash key (graph-table graph)) id))
          id))))

(defun proper-list-p (x)
  (handler-case (list-length x) (error () nil)))

(defun compile-expression (graph form)
  "Adds FORM's nodes to GRAPH; returns the id of its value."
  (cond
    ((realp form)
     (add-node graph :const (list (literal-double form form))))
    ((and (symbolp form) form (not (eq form t)) (not (keywordp form)))
     (let ((p (assoc form (graph-params graph))))
       (cond (p (cdr p))
             ((string= (symbol-name form) "PI") (add-node graph :const (list pi)))
             (t (compile-error form "~S is not bound: it is neither a parameter nor a let variable."
                               form)))))
    ((not (consp form))
     (compile-error form "~S is not a valid synth expression." form))
    ((not (proper-list-p form))
     (compile-error form "~S is not a proper list." form))
    ((not (symbolp (car form)))
     (compile-error form "~S is not an operator." (car form)))
    (t
     (let* ((op (car form))
            (args (cdr form))
            (name (symbol-name op)))
       (cond
         ((or (string= name "+") (string= name "*"))
          (when (null args)
            (compile-error form "~A needs at least one argument." name))
          (let ((ids (mapcar (lambda (a) (compile-expression graph a)) args))
                (kop (if (string= name "+") :+ :*)))
            (reduce (lambda (a b) (add-node graph kop (list a b))) ids)))
         ((string= name "-")
          (when (null args)
            (compile-error form "- needs at least one argument."))
          (let ((ids (mapcar (lambda (a) (compile-expression graph a)) args)))
            (if (rest ids)
                (reduce (lambda (a b) (add-node graph :- (list a b))) ids)
                (add-node graph :neg ids))))
         ((string= name "/")
          (unless (<= 1 (length args) 2)
            (compile-error form "/ takes 1 or 2 arguments, got ~D." (length args)))
          (let ((ids (mapcar (lambda (a) (compile-expression graph a)) args)))
            ;; (/ x) is 1 / x: the numerator is the constant 1d0.
            (when (null (rest ids))
              (setf ids (list (add-node graph :const (list 1d0)) (first ids))))
            (let ((divisor (aref (graph-nodes graph) (second ids))))
              (when (and (eq (second divisor) :const) (zerop (third divisor)))
                (compile-error form "Division by zero in ~S." form)))
            (add-node graph :/ ids)))
         ((or (string= name "LET") (string= name "LET*"))
          (compile-let graph form (string= name "LET*")))
         ((find name *expression-operators* :key #'first :test #'string=)
          (destructuring-bind (op-name arity kop)
              (find name *expression-operators* :key #'first :test #'string=)
            (unless (= (length args) arity)
              (compile-error form "~A takes ~D argument~:P, got ~D." op-name arity (length args)))
            (add-node graph kop (mapcar (lambda (a) (compile-expression graph a)) args))))
         ((find-ugen op)
          (let* ((ugen (find-ugen op))
                 (arity (length (ugen-inputs ugen))))
            (unless (= (length args) arity)
              (compile-error form "~A takes ~D argument~:P, got ~D."
                             (symbol-name (ugen-name ugen)) arity (length args)))
            (add-node graph (ugen-op ugen) (mapcar (lambda (a) (compile-expression graph a)) args))))
         ((and *internal-ops* (string= name "%INPUT"))
          (unless (and (= (length args) 1) (typep (first args) '(integer 0 1023)))
            (compile-error form "%INPUT takes one literal channel number, 0 to 1023."))
          (add-node graph :input (list (first args))))
         ((string= name "LIST")
          (compile-error form "(LIST ...) is only valid as the second argument of OUT."))
         ((string= name "OUT")
          (compile-error form "OUT is only valid as a top-level form of the body."))
         (t
          (compile-error form "Unknown operator ~S." op)))))))

(defun compile-let (graph form sequential)
  "Compiles (let ((name value) ...) body...), or let* when SEQUENTIAL; returns
the id of the last body form. A variable names the node of its value, so
no node is created for the binding itself. let values see the names bound
outside; let* values see the earlier bindings too."
  (let ((operator (symbol-name (car form))))
    (unless (and (cdr form) (proper-list-p (second form)))
      (compile-error form "~A needs a list of (name value) bindings." operator))
    (unless (cddr form)
      (compile-error form "~A needs at least one body form." operator))
    (let ((outer (graph-params graph))
          (bound '()))
      (dolist (binding (second form))
        (unless (and (consp binding) (proper-list-p binding) (= (length binding) 2)
                     (symbolp (first binding)) (first binding)
                     (not (eq (first binding) t)) (not (keywordp (first binding))))
          (compile-error form "A ~A binding must be (name value), not ~S." operator binding))
        (when (and (not sequential) (member (first binding) bound))
          (compile-error form "~S is bound twice in one ~A." (first binding) operator)))
      (let ((new '()))
        (dolist (binding (second form))
          (let ((id (compile-expression graph (second binding))))
            (push (first binding) bound)
            (if sequential
                (push (cons (first binding) id) (graph-params graph))
                (push (cons (first binding) id) new))))
        (dolist (b (reverse new)) (push b (graph-params graph))))
      (let ((last nil))
        (dolist (f (cddr form)) (setf last (compile-expression graph f)))
        (setf (graph-params graph) outer)
        last))))

(defun compile-out (graph form)
  "Adds the top-level FORM, which must be (out bus signal-or-list); returns
the number of channels."
  (unless (and (consp form) (proper-list-p form) (symbolp (car form))
               (string= (symbol-name (car form)) "OUT"))
    (compile-error form "A top-level body form must be (OUT bus signal), not ~S." form))
  (unless (= (length form) 3)
    (compile-error form "OUT takes 2 arguments (a bus and a signal or a (LIST ...)), got ~D."
                   (1- (length form))))
  (destructuring-bind (bus signal) (cdr form)
    (unless (typep bus '(integer 0 #.most-positive-fixnum))
      (compile-error form "The bus of OUT must be a literal non-negative integer, not ~S." bus))
    (let ((channels
            (if (and (consp signal) (symbolp (car signal))
                     (string= (symbol-name (car signal)) "LIST"))
                (progn
                  (unless (and (proper-list-p signal) (rest signal))
                    (compile-error signal "(LIST ...) in OUT needs at least one signal."))
                  (mapcar (lambda (s) (compile-expression graph s)) (rest signal)))
                (list (compile-expression graph signal)))))
      (add-node graph :out (list* bus channels) :intern nil)
      (length channels))))

(defun parse-params (params)
  "PARAMS as a list of (symbol default-double), checked."
  (unless (proper-list-p params)
    (compile-error params "The parameter list must be a list of (name default)."))
  (let ((seen '()))
    (loop for p in params
          collect (progn
                    (unless (and (consp p) (proper-list-p p) (= (length p) 2)
                                 (symbolp (first p)) (first p)
                                 (not (eq (first p) t)) (not (keywordp (first p))))
                      (compile-error p "A parameter must be (name default), not ~S." p))
                    (unless (realp (second p))
                      (compile-error p "The default of parameter ~S must be a number, not ~S."
                                     (first p) (second p)))
                    (when (member (symbol-name (first p)) seen :test #'string=)
                      (compile-error p "Parameter ~S is declared twice." (first p)))
                    (push (symbol-name (first p)) seen)
                    (list (first p) (literal-double (second p) p))))))

(defun build-graph (name params body &key param-ranges internal)
  "Compiles a defsynth's PARAMS and BODY forms. Returns (values ir params
num-outputs), where PARAMS is ((symbol default) ...). Signals
SYNTH-COMPILE-ERROR, and one SINGLE-FLOAT-LITERAL style warning if the
definition has single-float literals.

Internal synthdefs only: PARAM-RANGES is an alist (symbol lo hi) giving
parameters a range, and INTERNAL allows the internal op (%INPUT k)."
  (let ((*graph-name* name)
        (*single-floats* '())
        (*internal-ops* internal))
    (let* ((params (parse-params params))
           (graph (make-graph))
           (num-outputs 0))
      (loop for (symbol default) in params
            for index from 0
            for range = (rest (assoc symbol param-ranges))
            do (add-node graph :param (list* index (string-downcase (symbol-name symbol)) default
                                             (mapcar (lambda (x) (coerce x 'double-float)) range)))
               (push (cons symbol index) (graph-params graph)))
      (unless (and (proper-list-p body) body)
        (compile-error body "The body needs at least one (OUT bus signal) form."))
      (dolist (form body)
        (incf num-outputs (compile-out graph form)))
      (when *single-floats*
        (warn 'single-float-literal :name name :values (reverse *single-floats*)))
      (values (coerce (graph-nodes graph) 'list) params num-outputs))))
