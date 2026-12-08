(in-package #:acousma)

;;;; Loop IR -> Odin source for one synthdef library (synthdef ABI v2, see
;;;; engine/abi/abi.odin). Every exported proc is "c" and every helper
;;;; "contextless": nothing touches Odin's context or allocates.
;;;;
;;;; It prints the loop IR (loop-ir.lisp). Initialisation has three phases
;;;; (spec, "Initialisation in three phases"):
;;;;
;;;;   LOAD     computes the init values and init-rate ugen coefficients once
;;;;            into Shared, then builds Shared.image, the initial state: the
;;;;            parameter defaults, UPDATE run for every parameter, and the
;;;;            ugen state (0 unless the loop IR gives an initial value).
;;;;   PREPARE  copies the image into the instance (RESET does the same).
;;;;   START    writes the start arguments into s.p and runs UPDATE for each
;;;;            parameter whose value now differs, in bits, from its default.
;;;;
;;;; UPDATE recomputes the block values and block-rate coefficients, kept in
;;;; the state, after an event for a parameter they depend on; PROCESS splits
;;;; the block at each parameter event (the event's frac is ignored in this
;;;; plan) and runs SEGMENT over each piece [from, to): one fused loop per
;;;; region (loop-ir.lisp), its state loaded before the loop and stored after
;;;; it. A :per-sample region is a scalar loop. A :vector region, when
;;;; *VECTORIZE-ACROSS-TIME*, is a scalar prologue up to the next multiple of
;;;; 4 from the block start, a #simd[4]f64 loop (four samples of a channel at
;;;; a time, every operation the scalar code's, in its order, lane by lane;
;;;; libm functions are called on each lane), and a scalar epilogue; else
;;;; one scalar loop like a :per-sample one.
;;;;
;;;; Every node's value is the local n<id>, except in UPDATE, which reads
;;;; parameters as s.p[index] and block values as s.n<id>. A node of width N
;;;; is N scalar computations, one per channel, its channel k named n<id>c<k>
;;;; (loop-ir.lisp); an operand of width 1 is used on every channel, and a
;;;; :pack or :chan operand is read as the channel of the node it names. A
;;;; :const node is the package-level constant $c<id>, read through a local
;;;; copy, so no emitted expression is an Odin constant expression: Odin would
;;;; fold it at compile time (and reject a division by a zero it computes).
;;;;
;;;; In LOAD the copies, and the parameter defaults written into the image,
;;;; also go through opaque(), a volatile read, so that LLVM cannot fold an
;;;; init value at compile time either: it folds libm calls on constants
;;;; (sin, cos, ...) with the compiler's own libm, whose results can differ
;;;; in the last bit from the libm the synthdef links (seen on Linux, where
;;;; cos of a constant splay angle came out one ulp away from glibc's). Every
;;;; init value is then computed at run time by the linked libm, as the Lisp
;;;; references compute it.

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

(defun vector-expression-code (op args)
  "The Odin expression of OP over the f64x4 (#simd[4]f64) operand
expressions ARGS, lane by lane the same operations as EXPRESSION-CODE's.
(The helpers are declared by EMIT-HEADER.)"
  (flet ((compare (lanes)
           (format nil "intrinsics.simd_select(intrinsics.simd_lanes_~A(~A, ~A), f64x4(1), f64x4(0))"
                   lanes (first args) (second args))))
    (ecase op
      ((:min :max) (format nil "ieee_~(~A~)4(~A, ~A)" op (first args) (second args)))
      (:abs (format nil "intrinsics.simd_abs(~A)" (first args)))
      ((:floor :sqrt :sin :cos :tan :exp :log) (format nil "m_~(~A~)4(~A)" op (first args)))
      (:< (compare "lt")) (:<= (compare "le")) (:> (compare "gt")) (:>= (compare "ge"))
      (:= (compare "eq")) (:/= (compare "ne"))
      (:if (format nil "intrinsics.simd_select(intrinsics.simd_lanes_ne(~A, f64x4(0)), ~A, ~A)"
                   (first args) (second args) (third args))))))

(defun node-expression (op args &key vector)
  "The Odin expression of the arithmetic or expression-language IR op OP
over the operand expressions ARGS: f64, or f64x4 when VECTOR."
  (case op
    (:neg (format nil "(-~A)" (first args)))
    ((:+ :- :* :/) (format nil "(~A ~A ~A)" (first args) (symbol-name op) (second args)))
    (t (if vector (vector-expression-code op args) (expression-code op args)))))

(defun node-ugen-code (lir id k ref)
  "For channel K of the ugen node ID: (values coefficient-lines sample-lines),
localized to that channel, from the operand expressions (FUNCALL REF
operand-id channel). An input that does not expand gets the list of the
expressions of all its operand's channels. (Its kept coefficients are in
the loop IR.)"
  (destructuring-bind (op &rest operands) (rest (loop-ir-node lir id))
    (let ((ugen (find-ugen-by-op op)))
      (flet ((operands (role)
               (loop for i in (ugen-inputs-with-role ugen role)
                     for operand = (nth i operands)
                     collect (if (input-expands-p (nth i (ugen-inputs ugen)))
                                 (funcall ref operand k)
                                 (loop for j below (loop-ir-width lir operand)
                                       collect (funcall ref operand j))))))
        (multiple-value-bind (coefficient-lines sample-lines)
            (ugen-code ugen (operands :coef) (operands :signal))
          (let ((base (channel-base lir id k)))
            (values (localize base coefficient-lines)
                    (localize base sample-lines))))))))

(defun scalar-node-lines (lir id k ref)
  "The per-sample lines of channel K of the :sample node ID, one sample at
index i, with operands (FUNCALL REF operand-id channel)."
  (destructuring-bind (op &rest operands) (rest (loop-ir-node lir id))
    (let ((base (channel-base lir id k)))
      (cond ((eq op :input) (list (format nil "~A := i~D[i]" base (first operands))))
            ((find-ugen-by-op op)
             (multiple-value-bind (coefficient-lines sample-lines) (node-ugen-code lir id k ref)
               (append (when (eq (aref (loop-ir-coefficient-rates lir) id) :sample)
                         coefficient-lines)
                       sample-lines)))
            ;; z1: the value kept from the last sample, then keep this one's.
            ((eq op :z1) (list (format nil "~A := ~A_prev" base base)
                               (format nil "~A_prev = ~A" base (funcall ref (first operands) k))))
            ;; fb: the variable is its form's value kept from the last
            ;; sample; the form stores its value there after every reader.
            ((eq op :fb-var) (list (format nil "~A := ~A_prev" base base)))
            ((eq op :fb) (list (format nil "~A := ~A" base (funcall ref (second operands) k))
                               (format nil "~A_prev = ~A" (channel-base lir (first operands) k) base)))
            (t (list (format nil "~A := ~A" base
                             (node-expression op (mapcar (lambda (o) (funcall ref o k)) operands)))))))))

(defun vector-node-lines (lir id k ref)
  "The lines of channel K of the node ID of a :vector region on four
samples, from index i: f64x4 values, operands (FUNCALL REF operand-id
channel)."
  (destructuring-bind (op &rest operands) (rest (loop-ir-node lir id))
    (let ((base (channel-base lir id k)))
      (if (eq op :input)
          (list (format nil "~A := intrinsics.unaligned_load((^f64x4)(&i~D[i]))" base (first operands)))
          (list (format nil "~A := ~A" base
                        (node-expression op (mapcar (lambda (o) (funcall ref o k)) operands)
                                         :vector t)))))))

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

(defun vector-libm-functions (lir)
  "The names of the libm functions the vectorised regions of the loop IR LIR
call (none unless *VECTORIZE-ACROSS-TIME*), sorted."
  (and *vectorize-across-time*
       (sort (remove-duplicates
              (loop for region in (loop-ir-regions lir)
                    when (eq (region-kind region) :vector)
                      append (loop for id in (region-nodes region)
                                   for f = (libm-function-of-op (second (loop-ir-node lir id)))
                                   when f collect (string-downcase (symbol-name f))))
              :test #'string=)
             #'string<)))

(defun emit-header (stream libm-functions &optional vector-libm-functions)
  "The package clause, the import and the libm declarations of LIBM-FUNCTIONS
(names, as LIBM-FUNCTIONS-USED gives them), and the four-lane versions of
VECTOR-LIBM-FUNCTIONS (as VECTOR-LIBM-FUNCTIONS gives them)."
  (format stream "// Generated by the Acousma Lisp compiler ~A. Do not edit.~%" *compiler-version*)
  (format stream "package synth~%~%")
  (format stream "import \"engine:abi\"~%import \"base:intrinsics\"~%~%")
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
  ;; opaque(x) is x, read back through a volatile load: the optimiser cannot
  ;; know its value, so nothing computed from it is folded (see the file
  ;; comment).
  (format stream "opaque :: #force_inline proc \"contextless\" (x: f64) -> f64 {~%")
  (format stream "	y := x~%	return intrinsics.volatile_load(&y)~%}~%~%")
  ;; Four samples of a channel, for :vector regions (see the file comment),
  ;; and ieee_min and ieee_max on them: the same selects, lane by lane.
  (format stream "f64x4 :: #simd[4]f64~%~%")
  (dolist (op '("min" "max"))
    (format stream "ieee_~A4 :: #force_inline proc \"contextless\" (a, b: f64x4) -> f64x4 {~%" op)
    (format stream "	ties := intrinsics.simd_select(intrinsics.simd_lanes_eq(a, b), transmute(f64x4)(transmute(#simd[4]u64)a ~A transmute(#simd[4]u64)b), a + b)~%"
            (if (string= op "min") "|" "&"))
    (format stream "	return intrinsics.simd_select(intrinsics.simd_lanes_~A(a, b), a, intrinsics.simd_select(intrinsics.simd_lanes_~A(b, a), b, ties))~%}~%~%"
            (if (string= op "min") "lt" "gt") (if (string= op "min") "lt" "gt")))
  (when libm-functions
    (format stream "foreign import libm \"system:m\"~%~%")
    (format stream "@(default_calling_convention = \"c\")~%foreign libm {~%")
    (dolist (f libm-functions)
      (format stream "	@(link_name = \"~A\") m_~A :: proc(x: f64) -> f64 ---~%" f f))
    (format stream "}~%~%")
    ;; A libm function on four lanes: the scalar function on each lane, so
    ;; every lane gets exactly the scalar code's result.
    (dolist (f vector-libm-functions)
      (format stream "m_~A4 :: #force_inline proc \"contextless\" (x: f64x4) -> f64x4 {~%	y := x~%" f)
      (dotimes (lane 4)
        (format stream "	y = intrinsics.simd_replace(y, ~D, m_~A(intrinsics.simd_extract(x, ~D)))~%" lane f lane))
      (format stream "	return y~%}~%~%"))))

(defun emit-descriptor-table (stream descriptor-variables)
  "The exported synth_descriptors listing DESCRIPTOR-VARIABLES (names)."
  (format stream "descs := [~D]^abi.Synth_Desc{~{&~A~^, ~}}~%~%" (length descriptor-variables)
          descriptor-variables)
  (format stream "@(export)~%synth_descriptors :: proc \"c\" (count: ^int) -> [^]^abi.Synth_Desc {~%")
  (format stream "	count^ = len(descs)~%	return raw_data(descs[:])~%}~%~%"))


(defun emit-synthdef (stream &key name loop-ir num-outputs hash block-size)
  "Writes the Odin source of a library holding synthdef NAME (a string),
whose LOOP-IR is LOWER-TO-LOOP-IR's, to STREAM. HASH is the 64-digit hex
content hash."
  (emit-header stream (libm-functions-used (loop-ir-ir loop-ir)) (vector-libm-functions loop-ir))
  (let ((descriptor (emit-synthdef-body stream :name name :loop-ir loop-ir :num-outputs num-outputs
                                               :hash hash :block-size block-size)))
    (emit-descriptor-table stream (list descriptor))))

(defun emit-synthdef-body (stream &key name loop-ir num-outputs hash block-size (prefix ""))
  "Writes synthdef NAME's code from its LOOP-IR, package-level names
starting with PREFIX (a valid Odin identifier start, \"\" for a library of
one), and returns the name of its descriptor variable. HASH is the 64-digit
hex content hash. EMIT-HEADER and EMIT-DESCRIPTOR-TABLE write the rest of a
library."
  (let* ((lir loop-ir)
         (ir (loop-ir-ir lir))
         (rates (loop-ir-rates lir))
         (params (remove :param ir :key #'second :test-not #'eq))
         (consts (remove :const ir :key #'second :test-not #'eq))
         (outs (remove :out ir :key #'second :test-not #'eq))
         (inputs (remove :input ir :key #'second :test-not #'eq))
         (num-params (length params))
         (num-inputs (if inputs (1+ (reduce #'max inputs :key #'third)) 0))
         (ident (odin-identifier name))
         (update-steps (loop-ir-update-steps lir))
         ;; Channel K of node ID, as an operand.
         (local (lambda (id k)
                  (multiple-value-bind (id k) (resolve-channel lir id k)
                    (channel-base lir id k))))
         ;; UPDATE reads parameters and block values from the state.
         (update-ref (lambda (id k)
                       (multiple-value-bind (id k) (resolve-channel lir id k)
                         (let ((node (loop-ir-node lir id)))
                           (cond ((eq (second node) :param) (format nil "s.p[~D]" (third node)))
                                 ((eq (aref rates id) :block) (format nil "s.~A" (channel-base lir id k)))
                                 (t (channel-base lir id k)))))))
         (load-coefficients (loop-ir-load-coefficient-fields lir))
         (update-coefficients (loop-ir-update-coefficient-fields lir))
         (initial-values (loop-ir-state-initial-values lir))
         (shared-fields (loop-ir-shared-fields lir))
         (state-fields (loop-ir-state-fields lir)))
    (labels ((out (control &rest args)
               (apply #'format stream (substitute-prefix control prefix) args))
             (reads-of (steps)
               (sort (remove-duplicates (loop for step in steps append (step-reads lir step))) #'<))
             (emit-constant-locals (ids &key opaque)
               ;; Local copies of the constants among IDS (see the file
               ;; comment), through opaque() when OPAQUE.
               (dolist (i ids)
                 (when (eq (aref rates i) :constant)
                   (out (if opaque "	n~D := opaque($c~D)~%" "	n~D := $c~D~%") i i))))
             (emit-step (step ref indent)
               ;; A LOAD or UPDATE step: its lines on every channel, with
               ;; operands (FUNCALL REF id channel).
               (destructuring-bind (kind id) step
                 (let ((node (loop-ir-node lir id)))
                   (dotimes (k (loop-ir-width lir id))
                     (ecase kind
                       (:value
                        (emit-lines stream indent
                                    (list (format nil "~A ~A ~A" (funcall ref id k)
                                                  (if (eq (aref rates id) :block) "=" ":=")
                                                  (node-expression
                                                   (second node)
                                                   (mapcar (lambda (o) (funcall ref o k)) (cddr node)))))))
                       (:coefficients
                        (emit-lines stream indent (nth-value 0 (node-ugen-code lir id k ref))))))))))
      (out "// Synthdef ~A, block size ~D, hash ~A.~%" (odin-string-literal name) block-size hash)
      (out "$BLOCK_SIZE :: ~D~%$NUM_PARAMS :: ~D~%$NUM_IN :: ~D~%$NUM_OUT :: ~D~%~%"
           block-size num-params num-inputs num-outputs)

      ;; Constants
      (dolist (c consts)
        (out "$c~D :: ~A // ~S~%" (first c) (odin-f64 (third c)) (third c)))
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
             (reduce #'+ (cdddr o) :key (lambda (id) (loop-ir-width lir id))) (third o)))
      (out "}~%~%")

      ;; State and shared data
      (out "$State :: struct #align(64) {~%	p: [$NUM_PARAMS]f64,~%")
      (dolist (f state-fields) (out "	~A: f64,~%" f))
      ;; Layout rule: the image is Shared's first field, at offset 0, so the
      ;; harness (ah_state_equals_image) finds it at the start of shared.
      (out "}~%~%$Shared :: struct {~%	image: $State, // the initial state; first, at offset 0~%	sample_rate: f64,~%")
      (dolist (f shared-fields) (out "	~A: f64,~%" f))
      (out "}~%~%")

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

      ;; LOAD: init values and init-rate coefficients, once, into Shared;
      ;; then the initial state image. (The loader zeroes Shared, so every
      ;; image field not written here is 0.)
      (out "$load :: proc \"c\" (shared: rawptr, env: ^abi.Load_Env) {~%")
      (out "	sh := (^$Shared)(shared)~%")
      (out "	sr := env.sample_rate~%")
      (out "	sh.sample_rate = sr~%")
      (emit-constant-locals (sort (remove-duplicates (append (reads-of (loop-ir-load lir))
                                                             (mapcar #'cdr initial-values)))
                                  #'<)
                            :opaque t)
      (dolist (step (loop-ir-load lir)) (emit-step step local 1))
      (dolist (f shared-fields) (out "	sh.~A = ~A~%" f f))
      (when params
        (out "	for i in 0 ..< $NUM_PARAMS {sh.image.p[i] = opaque($params[i].default_value)}~%"))
      (loop for (f . id) in initial-values do (out "	sh.image.~A = n~D~%" f id))
      (out "	$update(&sh.image, sh, -1)~%")
      (out "}~%~%")

      (out "$prepare :: proc \"c\" (state: rawptr, shared: rawptr) {~%	(^$State)(state)^ = (^$Shared)(shared).image~%}~%~%")
      (out "$reset :: proc \"c\" (state: rawptr, shared: rawptr) {~%	(^$State)(state)^ = (^$Shared)(shared).image~%}~%~%")
      ;; START: the state is the image (PREPARE or RESET ran first).
      (out "$start :: proc \"c\" (state: rawptr, shared: rawptr, args: ^abi.Start_Args) {~%")
      (when params
        (out "	s := (^$State)(state)~%")
        (out "	if args != nil {~%")
        (out "		for i in 0 ..< args.count {~%")
        (out "			if idx := int(args.indices[i]); idx < $NUM_PARAMS {s.p[idx] = args.values[i]}~%")
        (out "		}~%")
        (out "		for i in 0 ..< $NUM_PARAMS {~%")
        (out "			if transmute(u64)s.p[i] != transmute(u64)$params[i].default_value {$update(s, (^$Shared)(shared), i)}~%")
        (out "		}~%")
        (out "	}~%"))
      (out "}~%~%")

      ;; UPDATE: block values and block-rate coefficients, held in the state.
      (out "// Recomputes what depends on parameter `changed` (-1: everything).~%")
      (out "$update :: proc \"contextless\" (s: ^$State, sh: ^$Shared, changed: int) {~%")
      (when (steps-coefficient-ugens update-steps)
        (out "	sr := sh.sample_rate~%"))
      (let ((reads (reads-of update-steps)))
        (emit-constant-locals reads)
        (dolist (i reads)
          (when (eq (aref rates i) :init)
            (dolist (f (node-channel-bases lir i)) (out "	~A := sh.~A~%" f f)))))
      (loop for (deps steps) in (loop-ir-update lir)
            do (out "	if changed < 0~{ || changed == ~D~} {~%" deps)
               (dolist (step steps)
                 (emit-step step update-ref 2)
                 (when (eq (first step) :coefficients)
                   (dolist (f (loop-ir-kept-coefficient-fields lir (second step)))
                     (out "		s.~A = ~A~%" f f))))
               (out "	}~%"))
      (out "}~%~%")

      ;; SEGMENT: one fused loop per region over [from, to).
      (out "$segment :: #force_inline proc \"contextless\" (s: ^$State, sh: ^$Shared, ctx: ^abi.Process_Ctx, from, to: int) {~%")
      (out "	sr := sh.sample_rate~%")
      (loop for c below num-outputs
            do (out "	o~D := ctx.outputs[~D]~%" c c))
      (dolist (k (sort (mapcar #'third inputs) #'<))
        (out "	i~D := ctx.inputs[~D]~%" k k))
      ;; Values from the slower phases, read by the loops.
      (dolist (i (sort (loop-ir-segment-reads lir) #'<))
        (let ((node (loop-ir-node lir i)))
          (ecase (aref rates i)
            (:constant (out "	n~D := $c~D~%" i i))
            (:init (dolist (f (node-channel-bases lir i)) (out "	~A := sh.~A~%" f f)))
            (:block (if (eq (second node) :param)
                        (out "	n~D := s.p[~D]~%" i (third node))
                        (dolist (f (node-channel-bases lir i)) (out "	~A := s.~A~%" f f))))
            (:sample))))
      (dolist (f load-coefficients) (out "	~A := sh.~A~%" f f))
      (dolist (f update-coefficients) (out "	~A := s.~A~%" f f))
      (let* ((regions (loop-ir-regions lir))
             ;; Each output channel as (channel node-id node-channel), the
             ;; node the one a phase computes (through :pack and :chan).
             (out-channels (let ((channel -1))
                             (loop for o in outs
                                   append (loop for src in (cdddr o)
                                                append (loop for k below (loop-ir-width lir src)
                                                             collect (multiple-value-bind (id k)
                                                                         (resolve-channel lir src k)
                                                                       (list (incf channel) id k)))))))
             (region-of (make-hash-table)))
        (loop for region in regions
              do (dolist (id (region-nodes region)) (setf (gethash id region-of) region)))
        (labels ((region-outputs (region)
                   (remove-if-not (lambda (oc) (eq (gethash (second oc) region-of) region)) out-channels))
                 (emit-scalar-loop (region indent header)
                   ;; HEADER, then REGION's nodes and outputs, one sample at a time.
                   (emit-lines stream indent (list header))
                   (dolist (id (region-nodes region))
                     (dotimes (k (loop-ir-width lir id))
                       (emit-lines stream (1+ indent) (scalar-node-lines lir id k local))))
                   (loop for (c id k) in (region-outputs region)
                         do (emit-lines stream (1+ indent)
                                        (list (format nil "o~D[i] = ~A" c (channel-base lir id k)))))
                   (emit-lines stream indent (list "}"))))
          (dolist (region regions)
            (let ((state (loop for id in (region-nodes region) append (node-state-fields lir id))))
              (if (and *vectorize-across-time* (eq (region-kind region) :vector))
                  ;; Prologue, four samples at a time from a multiple of 4, epilogue.
                  (let* ((outer '())
                         (vref (lambda (id k)
                                 (multiple-value-bind (id k) (resolve-channel lir id k)
                                   (let ((base (channel-base lir id k)))
                                     (if (eq (aref rates id) :sample)
                                         base
                                         (progn (pushnew base outer :test #'string=)
                                                (format nil "b_~A" base)))))))
                         (vector-lines
                           (append (loop for id in (region-nodes region)
                                         append (loop for k below (loop-ir-width lir id)
                                                      append (vector-node-lines lir id k vref)))
                                   (loop for (c id k) in (region-outputs region)
                                         collect (format nil "intrinsics.unaligned_store((^f64x4)(&o~D[i]), ~A)"
                                                         c (channel-base lir id k))))))
                    (out "	{~%")
                    (dolist (base (reverse outer)) (out "		b_~A := f64x4(~A)~%" base base))
                    (out "		i := from~%")
                    (out "		head := min(to, (from + 3) &~~ 3)~%")
                    (emit-scalar-loop region 2 "for ; i < head; i += 1 {")
                    (out "		for ; i + 4 <= to; i += 4 {~%")
                    (emit-lines stream 3 vector-lines)
                    (out "		}~%")
                    (emit-scalar-loop region 2 "for ; i < to; i += 1 {")
                    (out "	}~%"))
                  (progn
                    (dolist (f state) (out "	~A := s.~A~%" f f))
                    (emit-scalar-loop region 1 "for i in from ..< to {")
                    (dolist (f state) (out "	s.~A = ~A~%" f f))))))
          ;; Outputs of values computed outside SEGMENT.
          (let ((rest (remove-if (lambda (oc) (gethash (second oc) region-of)) out-channels)))
            (when rest
              (out "	for i in from ..< to {~%")
              (loop for (c id k) in rest
                    do (out "		o~D[i] = ~A~%" c (funcall local id k)))
              (out "	}~%")))))
      (out "}~%~%")

      ;; PROCESS: segments between parameter events.
      (out "$process :: proc \"c\" (state: rawptr, shared: rawptr, ctx: ^abi.Process_Ctx) {~%")
      (out "	s := (^$State)(state)~%")
      (out "	sh := (^$Shared)(shared)~%")
      (out "	end := ctx.start + ctx.frames~%")
      (out "	pos := ctx.start~%")
      (when params
        (out "	ev := ctx.events~%")
        (out "	for _ in 0 ..< ctx.num_events {~%")
        (out "		h := (^abi.Event_Header)(ev)~%")
        (out "		if h.type == abi.EVENT_PARAM && int(h.port) < $NUM_PARAMS {~%")
        (out "			off := clamp(int(h.offset), pos, end)~%")
        (out "			$segment(s, sh, ctx, pos, off)~%")
        (out "			pos = off~%")
        (out "			s.p[h.port] = (^f64)(rawptr(uintptr(ev) + size_of(abi.Event_Header)))^~%")
        (out "			$update(s, sh, int(h.port))~%")
        (out "		}~%")
        (out "		ev = ev[h.size:]~%")
        (out "	}~%"))
      (out "	$segment(s, sh, ctx, pos, end)~%")
      (out "}~%~%"))
    (format nil "~A_desc" ident)))
