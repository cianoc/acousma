(in-package #:acousma)

;;;; Graph IR -> Odin source for one synthdef library (synthdef ABI v1, see
;;;; engine/abi/abi.odin). Every exported proc is "c" and every helper
;;;; "contextless": nothing touches Odin's context or allocates.
;;;;
;;;; Rate classes: :const (a :const node), :control (parameters and
;;;; arithmetic on parameters and constants: constant between parameter
;;;; events) and :audio (ugens, audio inputs, and arithmetic on them).
;;;; PROCESS splits the block at each parameter event (the event's frac is
;;;; ignored in this plan) and runs SEGMENT, one fused per-sample loop, over
;;;; each piece. Control values are computed once per segment, which gives the
;;;; same values as computing them per sample. A ugen whose :coef inputs are
;;;; not audio keeps the coefficients its per-sample code reads in the state,
;;;; computed at start and after an event for a parameter they depend on
;;;; (UPDATE); otherwise it computes them every sample.

(defun node-rates (ir)
  "A vector of the rate class of each node, by id."
  (let ((rates (make-array (length ir))))
    (dolist (node ir rates)
      (destructuring-bind (id op &rest operands) node
        (setf (aref rates id)
              (case op
                (:const :const)
                (:param :control)
                (:input :audio)
                (:sample-rate :control)
                ((:+ :- :* :/ :neg :min :max :abs :floor :sqrt :sin :cos :tan :exp :log
                  :< :<= :> :>= := :/= :if)
                 (let ((rs (mapcar (lambda (i) (aref rates i)) operands)))
                                 (cond ((member :audio rs) :audio)
                                       ((member :control rs) :control)
                                       (t :const))))
                (:out nil)
                (t (if (find-ugen-by-op op)
                       :audio
                       (error "Unknown IR op ~S." op)))))))))

(defun node-param-deps (ir)
  "A vector of the parameter indices each node depends on, by id."
  (let ((deps (make-array (length ir) :initial-element '())))
    (dolist (node ir deps)
      (destructuring-bind (id op &rest operands) node
        (setf (aref deps id)
              (case op
                (:param (list (first operands)))
                ((:const :out :input) '())
                (t (reduce #'union (mapcar (lambda (i) (aref deps i)) operands)
                           :initial-value '()))))))))

;;; The expression-language operators (graph.lisp), as Odin expressions of
;;; their operand expressions. Parenthesised, so they nest anywhere.

(defun libm-function-of-op (op)
  "The libm function name an expression IR op calls, or NIL."
  (find op '(:floor :sqrt :sin :cos :tan :exp :log) :test #'eq))

(defun expression-code (op args)
  "The Odin expression of the expression-language IR op OP over the operand
expressions ARGS. (The libm functions are declared by EMIT-HEADER as m_<name>.)"
  (flet ((compare (odin-op)
           (format nil "(f64(1) if ~A ~A ~A else f64(0))" (first args) odin-op (second args))))
    (ecase op
      (:sample-rate "sr")
      ;; IEEE 754-2019 minimum/maximum, written out (see EMIT-HEADER).
      ((:min :max) (format nil "ieee_~(~A~)(~A, ~A)" op (first args) (second args)))
      (:abs (format nil "abs(~A)" (first args)))
      ((:floor :sqrt :sin :cos :tan :exp :log) (format nil "m_~(~A~)(~A)" op (first args)))
      (:< (compare "<")) (:<= (compare "<=")) (:> (compare ">")) (:>= (compare ">="))
      (:= (compare "==")) (:/= (compare "!="))
      ;; Where c is not 0 (NaN is not 0); both a and b are already computed.
      (:if (format nil "(~A if ~A != 0 else ~A)" (second args) (first args) (third args))))))

(defun control-expression (ir id &optional (prefix ""))
  "An Odin expression for the :const or :control node ID in terms of s.p
and the constants (package-level, named with PREFIX), nested in IR order (one
operation per node)."
  (destructuring-bind (op &rest operands) (rest (nth id ir))
    (ecase op
      (:const (format nil "~An~D" prefix id))
      (:param (format nil "s.p[~D]" (first operands)))
      (:neg (format nil "(-~A)" (control-expression ir (first operands) prefix)))
      ((:+ :- :* :/) (format nil "(~A ~A ~A)"
                             (control-expression ir (first operands) prefix)
                             (symbol-name op)
                             (control-expression ir (second operands) prefix)))
      ((:min :max :abs :floor :sqrt :sin :cos :tan :exp :log :< :<= :> :>= := :/= :if :sample-rate)
       (expression-code op (mapcar (lambda (i) (control-expression ir i prefix)) operands))))))

(defun node-ugen-code (node ref &optional (coef-ref ref))
  "For the ugen NODE (id op . operands): (values coefficient-lines
sample-lines kept-coefficients), the lines localized to the node, from the
operand expressions (FUNCALL REF operand-id), or for :COEF inputs (FUNCALL
COEF-REF operand-id)."
  (destructuring-bind (id op &rest operands) node
    (let ((ugen (find-ugen-by-op op)))
      (flet ((operands (role ref)
               (mapcar (lambda (i) (funcall ref (nth i operands)))
                       (ugen-inputs-with-role ugen role))))
        (multiple-value-bind (coefficient-lines sample-lines kept)
            (ugen-code ugen (operands :coef coef-ref) (operands :signal ref))
          (values (localize id coefficient-lines)
                  (localize id sample-lines)
                  (mapcar (lambda (name) (format nil "n~D_~A" id name)) kept)))))))

(defun emit-lines (stream indent lines)
  (dolist (line lines)
    (dotimes (i indent) (write-char #\Tab stream))
    (write-line line stream)))

(defun substitute-prefix (template prefix)
  "TEMPLATE with each $ replaced by PREFIX: emitted package-level names are
written $name in the templates of EMIT-SYNTHDEF-BODY."
  (with-output-to-string (s)
    (loop for ch across template
          do (if (char= ch #\$) (write-string prefix s) (write-char ch s)))))

(defun emit-header (stream libm-functions)
  "The package clause, the import and the libm declarations of LIBM-FUNCTIONS
(names, as LIBM-FUNCTIONS-USED gives them)."
  (format stream "// Generated by the Acousma Lisp compiler ~A. Do not edit.~%" *compiler-version*)
  (format stream "package synth~%~%")
  (format stream "import \"engine:abi\"~%~%")
  ;; Only libm, not core:math or core:c/libc: those packages cost about
  ;; 300 ms of build time. Foreign procs with the c convention are
  ;; callable from contextless procs.
  ;; min and max as IEEE 754-2019 minimum and maximum: NaN if either input
  ;; is NaN, -0 below +0, independent of argument order. Not Odin's builtin
  ;; min/max (LLVM minnum, which differs between arm64 and x86-64 on NaN and
  ;; signed zeros). Equal operands are the same value, or the two zeros: the
  ;; bitwise OR of two equal values is the one with the sign bit set (-0), the
  ;; AND the one without (+0). Otherwise a NaN: a + b is a NaN. Selects only,
  ;; so it vectorises.
  (format stream "ieee_min :: #force_inline proc \"contextless\" (a, b: f64) -> f64 {~%")
  (format stream "	return a if a < b else (b if b < a else (transmute(f64)(transmute(u64)a | transmute(u64)b) if a == b else a + b))~%}~%~%")
  (format stream "ieee_max :: #force_inline proc \"contextless\" (a, b: f64) -> f64 {~%")
  (format stream "	return a if a > b else (b if b > a else (transmute(f64)(transmute(u64)a & transmute(u64)b) if a == b else a + b))~%}~%~%")
  (when libm-functions
    (format stream "foreign import libm \"system:m\"~%~%")
    (format stream "@(default_calling_convention = \"c\")~%foreign libm {~%")
    (dolist (f libm-functions)
      (format stream "	@(link_name = \"~A\") m_~A :: proc(x: f64) -> f64 ---~%" f f))
    (format stream "}~%~%")))

(defun emit-descriptor-table (stream descriptor-variables)
  "The exported synth_descriptors listing DESCRIPTOR-VARIABLES (names)."
  (format stream "descs := [~D]^abi.Synth_Desc{~{&~A~^, ~}}~%~%" (length descriptor-variables)
          descriptor-variables)
  (format stream "@(export)~%synth_descriptors :: proc \"c\" (count: ^int) -> [^]^abi.Synth_Desc {~%")
  (format stream "	count^ = len(descs)~%	return raw_data(descs[:])~%}~%~%"))

(defun emit-synthdef (stream &key name ir num-outputs hash block-size)
  "Writes the Odin source of a library holding synthdef NAME (a string) to
STREAM. HASH is the 64-digit hex content hash."
  (emit-header stream (libm-functions-used ir))
  (let ((descriptor (emit-synthdef-body stream :name name :ir ir :num-outputs num-outputs
                                               :hash hash :block-size block-size)))
    (emit-descriptor-table stream (list descriptor))))

(defun emit-synthdef-body (stream &key name ir num-outputs hash block-size (prefix ""))
  "Writes synthdef NAME's code, package-level names starting with PREFIX
(a valid Odin identifier start, \"\" for a library of one), and returns the
name of its descriptor variable. HASH is the 64-digit hex content hash.
EMIT-HEADER and EMIT-DESCRIPTOR-TABLE write the rest of a library."
  (let* ((rates (node-rates ir))
         (deps (node-param-deps ir))
         (params (remove :param ir :key #'second :test-not #'eq))
         (consts (remove :const ir :key #'second :test-not #'eq))
         (outs (remove :out ir :key #'second :test-not #'eq))
         (inputs (remove :input ir :key #'second :test-not #'eq))
         (num-params (length params))
         (num-inputs (if inputs (1+ (reduce #'max inputs :key #'third)) 0))
         (ident (odin-identifier name))
         (ref (lambda (id)                  ; a :const node is a package-level constant
                (format nil (if (eq (second (nth id ir)) :const) "~An~D" "~*n~D") prefix id)))
         (ugen-of (lambda (node) (find-ugen-by-op (second node))))
         (coef-operands (lambda (node)
                          (let ((u (funcall ugen-of node)))
                            (mapcar (lambda (i) (nth i (cddr node)))
                                    (ugen-inputs-with-role u :coef)))))
         (signal-operands (lambda (node)
                            (let ((u (funcall ugen-of node)))
                              (mapcar (lambda (i) (nth i (cddr node)))
                                      (ugen-inputs-with-role u :signal)))))
         ;; Coefficients in the state: the ugen has coefficients and none of
         ;; its :coef inputs is audio.
         (state-coefficients-p (lambda (node)
                                 (let ((u (funcall ugen-of node)))
                                   (and u (ugen-coefficients u)
                                        (notany (lambda (i) (eq (aref rates i) :audio))
                                                (funcall coef-operands node))))))
         (state-fields '())
         (loop-locals '()))           ; state fields loaded before the loop and stored after
    (flet ((out (control &rest args)
             (apply #'format stream (substitute-prefix control prefix) args)))
      ;; State fields
      (dolist (node ir)
        (let ((u (funcall ugen-of node)))
          (when u
            (let ((f (append (mapcar (lambda (s) (format nil "n~D_~(~A~)" (first node) (symbol-name s)))
                                     (ugen-state u))
                             (when (funcall state-coefficients-p node)
                               (nth-value 2 (node-ugen-code node ref))))))
              (setf state-fields (append state-fields f)
                    loop-locals (append loop-locals f))))))

      (out "// Synthdef ~A, block size ~D, hash ~A.~%" (odin-string-literal name) block-size hash)
      (out "$BLOCK_SIZE :: ~D~%$NUM_PARAMS :: ~D~%$NUM_IN :: ~D~%$NUM_OUT :: ~D~%~%"
           block-size num-params num-inputs num-outputs)

      ;; Constants
      (dolist (c consts)
        (out "$n~D :: ~A // ~S~%" (first c) (odin-f64 (third c)) (third c)))
      (when consts (out "~%"))

      ;; Tables
      (out "@(rodata)~%$params := [$NUM_PARAMS]abi.Param_Desc{~%")
      (dolist (p params)
        (destructuring-bind (index pname default
                             &optional (min sb-ext:double-float-negative-infinity)
                               (max sb-ext:double-float-positive-infinity))
            (cddr p)
          (declare (ignore index))
          (out "	{name = ~A, default_value = ~A, min = ~A, max = ~A},~%"
               (odin-string-literal pname) (odin-f64 default) (odin-f64 min) (odin-f64 max))))
      (out "}~%~%@(rodata)~%$out_ports := [~D]abi.Port_Desc{~%" (length outs))
      (dolist (o outs)
        (out "	{channels = ~D, bus_param = -1, bus = ~D, mode = abi.PORT_SUM},~%"
             (length (cdddr o)) (third o)))
      (out "}~%~%")

      ;; State and shared data
      (out "$State :: struct #align(64) {~%	p: [$NUM_PARAMS]f64,~%")
      (dolist (f state-fields) (out "	~A: f64,~%" f))
      (out "}~%~%$Shared :: struct {~%	sample_rate: f64,~%}~%~%")

      ;; Descriptor
      (out "~A_desc := abi.Synth_Desc {~%" ident)
      (out "	struct_size   = size_of(abi.Synth_Desc),~%")
      (out "	abi_version   = abi.SYNTH_ABI_VERSION,~%")
      (out "	name          = ~A,~%" (odin-string-literal name))
      (out "	hash          = {~{0x~A~^, ~}},~%"
           (loop for i below 64 by 2 collect (subseq hash i (+ i 2))))
      (out "	cpu_features  = 0,~%")
      (out "	state_size    = $state_size,~%")
      (out "	state_align   = align_of($State),~%")
      (out "	num_params    = $NUM_PARAMS,~%")
      (out "	params        = ~A,~%" (if params (substitute-prefix "raw_data($params[:])" prefix) "nil"))
      (out "	num_in        = $NUM_IN,~%")
      (out "	num_out       = $NUM_OUT,~%")
      (out "	num_out_ports = len($out_ports),~%")
      (out "	out_ports     = ~A,~%" (if outs (substitute-prefix "raw_data($out_ports[:])" prefix) "nil"))
      (out "	shared_size   = $shared_size,~%")
      (out "	load          = $load,~%")
      (out "	prepare       = $prepare,~%")
      (out "	start         = $start,~%")
      (out "	process       = $process,~%")
      (out "	reset         = $reset,~%")
      (out "}~%~%")
      ;; Lifecycle
      (out "$state_size :: proc \"c\" (sample_rate: f64) -> int {return size_of($State)}~%")
      (out "$shared_size :: proc \"c\" (sample_rate: f64) -> int {return size_of($Shared)}~%~%")
      (out "$load :: proc \"c\" (shared: rawptr, env: ^abi.Load_Env) {~%")
      (out "	(^$Shared)(shared).sample_rate = env.sample_rate~%}~%~%")
      (out "$prepare :: proc \"c\" (state: rawptr, shared: rawptr) {~%	(^$State)(state)^ = {}~%}~%~%")
      (out "$reset :: proc \"c\" (state: rawptr) {~%	(^$State)(state)^ = {}~%}~%~%")
      (out "$start :: proc \"c\" (state: rawptr, shared: rawptr, args: ^abi.Start_Args) {~%")
      (out "	s := (^$State)(state)~%")
      (when params
        (out "	for i in 0 ..< $NUM_PARAMS {s.p[i] = $params[i].default_value}~%")
        (out "	if args != nil {~%")
        (out "		for i in 0 ..< args.count {~%")
        (out "			if idx := int(args.indices[i]); idx < $NUM_PARAMS {s.p[idx] = args.values[i]}~%")
        (out "		}~%	}~%"))
      (out "	$update(s, (^$Shared)(shared).sample_rate, -1)~%}~%~%")

      ;; UPDATE: ugen coefficients held in the state.
      (out "// Recomputes what depends on parameter `changed` (-1: everything).~%")
      (out "$update :: proc \"contextless\" (s: ^$State, sr: f64, changed: int) {~%")
      (dolist (node ir)
        (when (funcall state-coefficients-p node)
          (let ((d (reduce #'union (mapcar (lambda (i) (aref deps i)) (funcall coef-operands node))
                           :initial-value '())))
            (multiple-value-bind (coefficient-lines sample-lines kept)
                (node-ugen-code node ref (lambda (i) (control-expression ir i prefix)))
              (declare (ignore sample-lines))
              (out "	if changed < 0~{ || changed == ~D~} {~%" (sort (copy-list d) #'<))
              (emit-lines stream 2 coefficient-lines)
              (dolist (k kept) (out "		s.~A = ~A~%" k k))
              (out "	}~%")))))
      (out "}~%~%")

      ;; SEGMENT: the fused per-sample loop over [from, to).
      (out "$segment :: #force_inline proc \"contextless\" (s: ^$State, sr: f64, ctx: ^abi.Process_Ctx, from, to: int) {~%")
      (loop for c below num-outputs
            do (out "	o~D := ctx.outputs[~D]~%" c c))
      (dolist (k (sort (mapcar #'third inputs) #'<))
        (out "	i~D := ctx.inputs[~D]~%" k k))
      ;; Control values used by the loop.
      (let ((used '()))
        (dolist (node ir)
          (destructuring-bind (id op &rest operands) node
            (declare (ignore id))
            (when (or (eq op :out) (eq (aref rates (first node)) :audio))
              (dolist (i (cond ((eq op :out) (rest operands))
                               ((eq op :input) '())
                               ;; Coefficients in the state: only :signal inputs are read per sample.
                               ((funcall state-coefficients-p node)
                                (funcall signal-operands node))
                               (t operands)))
                ;; Control nodes, and arithmetic on constants only (rate :const
                ;; but not a :const node, which is a package constant), are
                ;; computed once per segment, in IR order (no folding here).
                (when (or (eq (aref rates i) :control)
                          (and (eq (aref rates i) :const)
                               (not (eq (second (nth i ir)) :const))))
                  (pushnew i used))))))
        (dolist (i (sort used #'<))
          (out "	n~D := ~A~%" i (control-expression ir i prefix))))
      (dolist (f loop-locals) (out "	~A := s.~A~%" f f))
      (out "	for i in from ..< to {~%")
      (dolist (node ir)
        (destructuring-bind (id op &rest operands) node
          (when (eq (aref rates id) :audio)
            (emit-lines
             stream 2
             (case op
               (:input (list (format nil "n~D := i~D[i]" id (first operands))))
               (:neg (list (format nil "n~D := -~A" id (funcall ref (first operands)))))
               ((:min :max :abs :floor :sqrt :sin :cos :tan :exp :log :< :<= :> :>= := :/= :if)
                (list (format nil "n~D := ~A" id (expression-code op (mapcar ref operands)))))
               ((:+ :- :* :/) (list (format nil "n~D := ~A ~A ~A" id (funcall ref (first operands))
                                            (symbol-name op) (funcall ref (second operands)))))
               (t (multiple-value-bind (coefficient-lines sample-lines) (node-ugen-code node ref)
                    (append (unless (funcall state-coefficients-p node) coefficient-lines)
                            sample-lines))))))))
      (let ((channel 0))
        (dolist (o outs)
          (dolist (src (cdddr o))
            (out "		o~D[i] = ~A~%" channel (funcall ref src))
            (incf channel))))
      (out "	}~%")
      (dolist (f loop-locals) (out "	s.~A = ~A~%" f f))
      (out "}~%~%")

      ;; PROCESS: segments between parameter events.
      (out "$process :: proc \"c\" (state: rawptr, shared: rawptr, ctx: ^abi.Process_Ctx) {~%")
      (out "	s := (^$State)(state)~%")
      (out "	sr := (^$Shared)(shared).sample_rate~%")
      (out "	end := ctx.start + ctx.frames~%")
      (out "	pos := ctx.start~%")
      (when params
        (out "	ev := ctx.events~%")
        (out "	for _ in 0 ..< ctx.num_events {~%")
        (out "		h := (^abi.Event_Header)(ev)~%")
        (out "		if h.type == abi.EVENT_PARAM && int(h.port) < $NUM_PARAMS {~%")
        (out "			off := clamp(int(h.offset), pos, end)~%")
        (out "			$segment(s, sr, ctx, pos, off)~%")
        (out "			pos = off~%")
        (out "			s.p[h.port] = (^f64)(rawptr(uintptr(ev) + size_of(abi.Event_Header)))^~%")
        (out "			$update(s, sr, int(h.port))~%")
        (out "		}~%")
        (out "		ev = ev[h.size:]~%")
        (out "	}~%"))
      (out "	$segment(s, sr, ctx, pos, end)~%")
      (out "}~%~%"))
    (format nil "~A_desc" ident)))
