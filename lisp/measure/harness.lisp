(in-package #:acousma/measure)

;;;; Bindings to the offline synthdef harness (harness/harness.odin,
;;;; build/libacousma_harness.<ext>): it loads a synthdef library and runs it
;;;; directly, block by block, as the engine would, with no engine process
;;;; and no audio device.
;;;;
;;;; As with the client library (lisp/src/ffi.lisp), nothing touches the
;;;; file system or the dynamic loader at load time: the harness library is
;;;; loaded at first use from *HARNESS-LIBRARY-PATH*, with :DONT-SAVE, and
;;;; unloaded by HARNESS-LIBRARY-SAVE-HOOK, so a saved image works. The
;;;; foreign functions are called through pointers looked up at load.

(defvar *harness-library-path* nil
  "The harness library. NIL means build/libacousma_harness.<ext> under the repository.")

(defun harness-library-path ()
  (or *harness-library-path*
      (merge-pathnames (format nil "build/libacousma_harness.~A" (ac:shared-library-extension))
                       (ac:repository-root))))

(define-condition harness-error (error)
  ((message :initarg :message :reader harness-error-message))
  (:report (lambda (c s) (write-string (harness-error-message c) s)))
  (:documentation "A harness call failed, or was refused before any foreign call."))

(defun harness-error (control &rest args)
  (error 'harness-error :message (apply #'format nil control args)))

;;; State set by LOAD-HARNESS-LIBRARY and cleared by HARNESS-LIBRARY-SAVE-HOOK.
(defvar *harness-library* nil
  "The native namestring of the loaded harness library, or NIL.")
(defvar *harness-symbols* (make-hash-table :test 'equal)
  "Export name -> foreign pointer, for the loaded harness library.")

(defparameter +harness-exports+
  '("ah_open" "ah_block_size" "ah_close" "ah_num_defs" "ah_def_info" "ah_new" "ah_start" "ah_run"
    "ah_set_ftz" "ah_ftz_enabled" "ah_free" "ah_last_error" "ah_now_ns" "ah_fft_real" "ah_window_fill"
    "ah_reset" "ah_state_equals_image" "ah_run_timed" "ah_run_grouped"))

(defun load-harness-library ()
  "Loads the harness library from *HARNESS-LIBRARY-PATH* (once; again if the
path now names another file) and looks up its exports; returns its namestring.
Every function here calls it, so calling it directly is never required."
  (let ((path (uiop:native-namestring (harness-library-path))))
    (unless (equal path *harness-library*)
      (unless (probe-file path)
        (harness-error "Acousma harness library ~A not found (run `make harness`, or set ~S)."
                       path '*harness-library-path*))
      (unload-harness-library)
      (sb-alien:load-shared-object path :dont-save t)
      (setf *harness-library* path)
      (dolist (name +harness-exports+)
        (let ((p (cffi:foreign-symbol-pointer name)))
          (when (or (null p) (cffi:null-pointer-p p))
            (unload-harness-library)
            (harness-error "Acousma harness library ~A has no symbol ~A." path name))
          (setf (gethash name *harness-symbols*) p))))
    path))

(defun unload-harness-library ()
  "Unloads the harness library, if loaded, and forgets its exports."
  (when *harness-library*
    (sb-alien:unload-shared-object *harness-library*))
  (setf *harness-library* nil)
  (clrhash *harness-symbols*))

(defun harness-library-save-hook ()
  "On SB-EXT:*SAVE-HOOKS*: unloads the harness library so a saved image holds no
foreign state. Open HARNESS-LIBRARY objects do not survive saving."
  (unload-harness-library))

(pushnew 'harness-library-save-hook sb-ext:*save-hooks*)

(defmacro ah-call (name &rest args-and-result)
  "Calls harness export NAME (a string), loading the library if needed."
  `(progn
     (load-harness-library)
     (cffi:foreign-funcall-pointer (gethash ,name *harness-symbols*) () ,@args-and-result)))

(defun last-error ()
  (ah-call "ah_last_error" :string))

(defun check-status (status what)
  "Signals HARNESS-ERROR with the harness's message when STATUS is negative."
  (when (minusp status)
    (harness-error "~A: ~A" what (last-error)))
  status)

(defun now-ns ()
  "CLOCK_MONOTONIC in nanoseconds, from the harness (for timing runs)."
  (ah-call "ah_now_ns" :uint64))

;;; Foreign layouts (harness.odin Def_Info, engine/abi Param_Desc).

(cffi:defcstruct param-desc
  (name :pointer)
  (default-value :double)
  (min :double)
  (max :double))

(cffi:defcstruct def-info
  (name :pointer)
  (num-params :int32)
  (num-in :int32)
  (num-out :int32)
  (latency :int64)
  (params :pointer))

;;; Libraries

(defstruct (synthdef-info (:constructor make-synthdef-info (name params num-in num-out latency)))
  "One synthdef of a harness library. NAME is the descriptor name (for
compiler-built libraries the hex content hash); PARAMS is a list of
(name default min max), name a string."
  (name "" :type string :read-only t)
  (params '() :type list :read-only t)
  (num-in 0 :type fixnum :read-only t)
  (num-out 0 :type fixnum :read-only t)
  (latency 0 :type integer :read-only t))

(defclass harness-library ()
  ((pointer :initarg :pointer :accessor library-pointer)
   (path :initarg :path :reader library-path)
   (sample-rate :initarg :sample-rate :reader library-sample-rate)
   (block-size :initarg :block-size :reader library-block-size
               :documentation "The block size the library was built for, as given to OPEN-SYNTHDEF-LIBRARY.")
   (defs :initarg :defs :reader library-defs
         :documentation "A vector of SYNTHDEF-INFO, in descriptor order."))
  (:documentation "A synthdef library opened in the harness. Close it with CLOSE-SYNTHDEF-LIBRARY."))

(defmethod print-object ((lib harness-library) stream)
  (print-unreadable-object (lib stream :type t)
    (format stream "~A ~D Hz, block ~D~:[ (closed)~;~]"
            (file-namestring (library-path lib)) (library-sample-rate lib)
            (library-block-size lib) (library-pointer lib))))

(defun read-def-info (pointer i)
  (cffi:with-foreign-object (info '(:struct def-info))
    (check-status (ah-call "ah_def_info" :pointer pointer :int32 i :pointer info :int32) "ah_def_info")
    (cffi:with-foreign-slots ((name num-params num-in num-out latency params) info (:struct def-info))
      (make-synthdef-info
       (cffi:foreign-string-to-lisp name)
       (loop for k below num-params
             collect (let ((p (cffi:mem-aptr params '(:struct param-desc) k)))
                       (cffi:with-foreign-slots ((name default-value min max) p (:struct param-desc))
                         (list (cffi:foreign-string-to-lisp name) default-value min max))))
       num-in num-out latency))))

(defun open-synthdef-library (path &key (sample-rate 48000) block-size)
  "Opens the synthdef library at PATH in the harness: every synthdef's
shared data is built and `load` called at SAMPLE-RATE. BLOCK-SIZE, required,
is the block size the library was built for (BUILD-SYNTHDEF's :BLOCK-SIZE), a
power of two: `load` is given it in Load_Env.block_size, it is recorded, and
RUN-SYNTHDEF refuses any other. Returns a HARNESS-LIBRARY."
  (unless (and (typep block-size '(integer 1 #.(1- (expt 2 31))))
               (zerop (logand block-size (1- block-size))))
    (harness-error "open-synthdef-library: :block-size is required, a power of two (the block size ~A was built for), got ~S."
                   path block-size))
  (unless (and (realp sample-rate) (plusp sample-rate))
    (harness-error "open-synthdef-library: sample rate ~S is not a positive number." sample-rate))
  (let* ((native (uiop:native-namestring (merge-pathnames path)))
         ;; `load` runs with floating-point traps masked, as in the engine and
         ;; as for ah_start and ah_run: an init value such as 1 / 0 is +inf.
         (pointer (sb-int:with-float-traps-masked (:invalid :overflow :divide-by-zero)
                    (ah-call "ah_open" :string native :double (coerce sample-rate 'double-float)
                                       :int32 block-size :pointer))))
    (when (cffi:null-pointer-p pointer)
      (harness-error "open-synthdef-library: ~A" (last-error)))
    (handler-bind ((error (lambda (e) (declare (ignore e)) (ah-call "ah_close" :pointer pointer :void))))
      (make-instance 'harness-library
                     :pointer pointer :path native :sample-rate sample-rate :block-size block-size
                     :defs (coerce (loop for i below (ah-call "ah_num_defs" :pointer pointer :int32)
                                         collect (read-def-info pointer i))
                                   'vector)))))

(defun close-synthdef-library (lib)
  "Closes LIB. Safe to call more than once."
  (let ((p (library-pointer lib)))
    (when p
      (setf (library-pointer lib) nil)
      (ah-call "ah_close" :pointer p :void)))
  nil)

(defun library-load-block-size (lib)
  "The Load_Env.block_size LIB's synthdefs were loaded with, read back from
the harness."
  (ah-call "ah_block_size" :pointer (live-pointer lib) :int32))

;;; Running

(defun live-pointer (lib)
  (or (library-pointer lib)
      (harness-error "~A is closed." lib)))

(defun param-index (info param)
  "The index of PARAM (a keyword or symbol matched by name case-insensitively,
a string, or an index) in the synthdef INFO."
  (let ((params (synthdef-info-params info)))
    (or (etypecase param
          ((integer 0) (and (< param (length params)) param))
          ((or symbol string)
           (position (string param) params :key #'first :test #'string-equal)))
        (harness-error "Unknown parameter ~S; the synthdef has ~:[none~;~:*~{~(~A~)~^, ~}~]."
                       param (mapcar #'first params)))))

(defun double-vector (x what)
  (handler-case (coerce x '(simple-array double-float (*)))
    (error () (harness-error "~A: ~S is not a vector of reals." what x))))

(defun call-with-pinned (vectors fn)
  (if vectors
      (sb-sys:with-pinned-objects ((car vectors))
        (call-with-pinned (cdr vectors) fn))
      (funcall fn)))

(defun fill-pointer-array (array vectors)
  "Stores the data address of each (pinned) vector of VECTORS into the
foreign pointer ARRAY."
  (loop for v in vectors
        for i from 0
        do (setf (cffi:mem-aref array :pointer i) (sb-sys:vector-sap v))))

(defun arg-double (value param)
  "VALUE, a parameter value, as a double by the path PLAY uses
(ACOUSMA::REAL-TO-DOUBLE): a single float becomes the double of its printed
decimal, so 0.707 gives 0.707d0."
  (unless (realp value)
    (harness-error "run-synthdef: ~S ~S is not a real." param value))
  (handler-case (ac::real-to-double value)
    (arithmetic-error ()
      (harness-error "run-synthdef: ~S ~S does not fit in a double-float." param value))))

(defconstant +largest-single-below-one+ (- 1f0 single-float-negative-epsilon)
  "0.99999994f0: event fracs that round to 1.0 as single floats are clamped to it.")

(defun ftz-enabled-p ()
  "True if the calling thread flushes subnormal numbers to zero now (from the
harness). SBCL itself does not: RUN-SYNTHDEF sets the mode only inside its
harness calls."
  (eql 1 (ah-call "ah_ftz_enabled" :int32)))

(defun library-def-info (lib def what)
  (let ((defs (library-defs lib)))
    (if (and (integerp def) (< -1 def (length defs)))
        (aref defs def)
        (harness-error "~A: no synthdef ~S (the library has ~D)." what def (length defs)))))

(defun parse-start-args (info args start-offset what)
  "ARGS (a plist) as a list of (index . double), and START-OFFSET as
(values arg-list offset frac)."
  (let ((arg-list (loop for (k v) on args by #'cddr
                        collect (cons (param-index info k) (arg-double v k)))))
    (multiple-value-bind (offset frac) (floor start-offset)
      (unless (typep offset '(integer 0 #.(1- (expt 2 31))))
        (harness-error "~A: start offset ~S out of range." what start-offset))
      (values arg-list offset frac))))

(defun parse-run (lib info frames inputs events block-size what)
  "Checks a run of FRAMES frames; returns (values in-vectors event-list),
event-list sorted, each (pos index double single-frac). WHAT names the
caller in errors."
  (unless (eql block-size (library-block-size lib))
    (harness-error "~A: ~A was built for block size ~D, not ~D." what
                   (file-namestring (library-path lib)) (library-block-size lib) block-size))
  (unless (typep frames '(integer 0 #.(1- (expt 2 31))))
    (harness-error "~A: :frames must be a non-negative integer below 2^31, got ~S." what frames))
  (let ((num-in (synthdef-info-num-in info)))
    (values
     (when inputs
       (unless (= (length inputs) num-in)
         (harness-error "~A: ~D inputs given, the synthdef has ~D." what
                        (length inputs) num-in))
       (loop for x in inputs
             for v = (double-vector x (format nil "~A input" what))
             do (when (< (length v) frames)
                  (harness-error "~A: an input has ~D frames, need ~D." what
                                 (length v) frames))
             collect v))
     (stable-sort
      (mapcar (lambda (e)
                (destructuring-bind (pos param value &optional (frac 0)) e
                  (unless (typep pos '(integer 0))
                    (harness-error "~A: event ~S: position must be a non-negative integer." what e))
                  (unless (< pos frames)
                    (harness-error "~A: event ~S: position ~D is not below :frames ~D." what
                                   e pos frames))
                  (unless (and (realp frac) (<= 0 frac) (< frac 1))
                    (harness-error "~A: event ~S: frac must be a real in [0, 1)." what e))
                  (list pos (param-index info param)
                        (arg-double value param)
                        (min (coerce frac 'single-float) +largest-single-below-one+))))
              events)
      #'< :key #'first))))

;;; Instances. RUN-SYNTHDEF makes one per call; these give the steps one by
;;; one, for tests of the three init phases and of reuse.

(defstruct (synthdef-instance (:constructor %make-synthdef-instance (pointer lib info)))
  "An instance in the harness (ah_new): prepared, not yet started. Free it
with FREE-SYNTHDEF-INSTANCE."
  pointer lib info)

(defun live-instance-pointer (inst)
  (or (synthdef-instance-pointer inst)
      (harness-error "~A is freed." inst)))

(defun new-synthdef-instance (lib &key (def 0) (ftz t))
  "A new instance of synthdef DEF of LIB: zeroed state, then `prepare`.
FTZ is RUN-SYNTHDEF's, for its later START- and RENDER-SYNTHDEF-INSTANCE."
  (let* ((info (library-def-info lib def "new-synthdef-instance"))
         (pointer (ah-call "ah_new" :pointer (live-pointer lib) :int32 def :pointer)))
    (when (cffi:null-pointer-p pointer)
      (harness-error "ah_new: ~A" (last-error)))
    (let ((inst (%make-synthdef-instance pointer lib info)))
      (handler-bind ((error (lambda (e) (declare (ignore e)) (free-synthdef-instance inst))))
        (check-status (ah-call "ah_set_ftz" :pointer pointer :int32 (if ftz 1 0) :int32) "ah_set_ftz"))
      inst)))

(defun free-synthdef-instance (inst)
  "Frees INST. Safe to call more than once."
  (let ((p (synthdef-instance-pointer inst)))
    (when p
      (setf (synthdef-instance-pointer inst) nil)
      (ah-call "ah_free" :pointer p :void)))
  nil)

(defmacro with-synthdef-instance ((var lib &rest keys) &body body)
  "Runs BODY with VAR a NEW-SYNTHDEF-INSTANCE of LIB (KEYS are its keys), freed after."
  `(let ((,var (new-synthdef-instance ,lib ,@keys)))
     (unwind-protect (progn ,@body)
       (free-synthdef-instance ,var))))

(defun %start-instance (inst arg-list offset frac)
  (let ((nargs (length arg-list)))
    (cffi:with-foreign-objects ((idx :uint16 (max nargs 1)) (vals :double (max nargs 1)))
      (loop for (i . v) in arg-list
            for k from 0
            do (setf (cffi:mem-aref idx :uint16 k) i
                     (cffi:mem-aref vals :double k) v))
      ;; As in the engine, the synthdef's code runs with floating-point
      ;; traps masked: NaN or infinity in its inputs propagates as values
      ;; instead of trapping (SBCL enables :invalid, :overflow and
      ;; :divide-by-zero traps, and they apply to foreign code too).
      (sb-int:with-float-traps-masked (:invalid :overflow :divide-by-zero)
        (check-status (ah-call "ah_start" :pointer (live-instance-pointer inst)
                               :int32 offset :double (coerce frac 'double-float)
                               :int32 nargs :pointer idx :pointer vals :int32)
                      "run-synthdef: ah_start")))))

(defun %render-instance (inst frames block-size in-vectors event-list &optional block-ns)
  "Runs INST (started) for FRAMES frames; (values out-vectors elapsed-ns).
With BLOCK-NS, a (simple-array (unsigned-byte 64) (*)) of at least
ceiling(FRAMES / BLOCK-SIZE) elements, runs by ah_run_timed, which stores the
wall time of each block's `process` call in it."
  (let* ((num-in (synthdef-info-num-in (synthdef-instance-info inst)))
         (num-out (synthdef-info-num-out (synthdef-instance-info inst)))
         (pointer (live-instance-pointer inst))
         (out-vectors (loop repeat num-out
                            collect (make-array frames :element-type 'double-float :initial-element 0d0)))
         (nevents (length event-list))
         (elapsed nil))
    (when block-ns
      (unless (and (typep block-ns '(simple-array (unsigned-byte 64) (*)))
                   (>= (length block-ns) (ceiling frames block-size)))
        (harness-error "run-synthdef: block-ns must be a (simple-array (unsigned-byte 64) (*)) of at least ~D elements."
                       (ceiling frames block-size))))
    (cffi:with-foreign-objects ((ev-pos :int64 (max nevents 1)) (ev-param :uint16 (max nevents 1))
                                (ev-val :double (max nevents 1)) (ev-frac :float (max nevents 1))
                                (in-ptrs :pointer (max num-in 1)) (out-ptrs :pointer (max num-out 1)))
      (loop for (pos param value fr) in event-list
            for k from 0
            do (setf (cffi:mem-aref ev-pos :int64 k) pos
                     (cffi:mem-aref ev-param :uint16 k) param
                     (cffi:mem-aref ev-val :double k) value
                     (cffi:mem-aref ev-frac :float k) fr))
      (sb-int:with-float-traps-masked (:invalid :overflow :divide-by-zero)
        (call-with-pinned
         (append in-vectors out-vectors)
         (lambda ()
           (fill-pointer-array in-ptrs in-vectors)
           (fill-pointer-array out-ptrs out-vectors)
           (let* ((clock (gethash "ah_now_ns" *harness-symbols*))
                  (inputs (if in-vectors in-ptrs (cffi:null-pointer)))
                  (t0 (cffi:foreign-funcall-pointer clock () :uint64))
                  (status (if block-ns
                              (sb-sys:with-pinned-objects (block-ns)
                                (cffi:foreign-funcall-pointer
                                 (gethash "ah_run_timed" *harness-symbols*) ()
                                 :pointer pointer :int64 frames :int32 block-size
                                 :pointer inputs :pointer out-ptrs
                                 :int32 nevents :pointer ev-pos :pointer ev-param
                                 :pointer ev-val :pointer ev-frac
                                 :pointer (sb-sys:vector-sap block-ns) :int32))
                              (cffi:foreign-funcall-pointer
                               (gethash "ah_run" *harness-symbols*) ()
                               :pointer pointer :int64 frames :int32 block-size
                               :pointer inputs :pointer out-ptrs
                               :int32 nevents :pointer ev-pos :pointer ev-param
                               :pointer ev-val :pointer ev-frac :int32)))
                  (t1 (cffi:foreign-funcall-pointer clock () :uint64)))
             (setf elapsed (- t1 t0))
             (check-status status "run-synthdef: ah_run"))))))
    (values out-vectors elapsed)))

(defun %render-instance-grouped (inst frames block-size group-blocks in-vectors in-offset)
  "Runs INST (started and running: its start offset reached) for FRAMES more
frames, a whole number of groups of GROUP-BLOCKS blocks, with no events, by
ah_run_grouped; input channel C reads IN-VECTORS's Cth from frame IN-OFFSET.
Returns (values out-vectors group-ns elapsed-ns): the outputs, each group's
time (one clock read before its first `process` call and one after its last)
and the wall time of the call."
  (let* ((num-in (synthdef-info-num-in (synthdef-instance-info inst)))
         (num-out (synthdef-info-num-out (synthdef-instance-info inst)))
         (pointer (live-instance-pointer inst))
         (group-frames (* group-blocks block-size))
         (out-vectors (loop repeat num-out
                            collect (make-array frames :element-type 'double-float :initial-element 0d0)))
         (group-ns (make-array (floor frames (max group-frames 1)) :element-type '(unsigned-byte 64)
                                                                   :initial-element 0))
         (elapsed nil))
    (unless (and (typep group-blocks '(integer 1)) (zerop (mod frames group-frames)))
      (harness-error "run grouped: ~D frames is not a whole number of ~D-block groups." frames group-blocks))
    (when in-vectors
      (unless (= (length in-vectors) num-in)
        (harness-error "run grouped: ~D inputs given, the synthdef has ~D." (length in-vectors) num-in))
      (dolist (v in-vectors)
        (unless (and (typep v '(simple-array double-float (*))) (<= (+ in-offset frames) (length v)))
          (harness-error "run grouped: an input is shorter than ~D frames." (+ in-offset frames)))))
    (cffi:with-foreign-objects ((in-ptrs :pointer (max num-in 1)) (out-ptrs :pointer (max num-out 1)))
      (sb-int:with-float-traps-masked (:invalid :overflow :divide-by-zero)
        (call-with-pinned
         (append in-vectors out-vectors (list group-ns))
         (lambda ()
           (loop for v in in-vectors
                 for i from 0
                 do (setf (cffi:mem-aref in-ptrs :pointer i)
                          (sb-sys:sap+ (sb-sys:vector-sap v) (* 8 in-offset))))
           (fill-pointer-array out-ptrs out-vectors)
           (let* ((clock (gethash "ah_now_ns" *harness-symbols*))
                  (t0 (cffi:foreign-funcall-pointer clock () :uint64))
                  (status (cffi:foreign-funcall-pointer
                           (gethash "ah_run_grouped" *harness-symbols*) ()
                           :pointer pointer :int64 frames :int32 block-size :int32 group-blocks
                           :pointer (if in-vectors in-ptrs (cffi:null-pointer))
                           :pointer out-ptrs :pointer (sb-sys:vector-sap group-ns) :int32))
                  (t1 (cffi:foreign-funcall-pointer clock () :uint64)))
             (setf elapsed (- t1 t0))
             (check-status status "run grouped: ah_run_grouped"))))))
    (values out-vectors group-ns elapsed)))

(defun start-synthdef-instance (inst &key args (start-offset 0))
  "Runs `start` on INST with ARGS and START-OFFSET, as RUN-SYNTHDEF's."
  (multiple-value-bind (arg-list offset frac)
      (parse-start-args (synthdef-instance-info inst) args start-offset "start-synthdef-instance")
    (%start-instance inst arg-list offset frac))
  inst)

(defun render-synthdef-instance (inst &key frames inputs events
                                        (block-size (library-block-size (synthdef-instance-lib inst))))
  "Runs the started INST for FRAMES more frames, with INPUTS and EVENTS as
RUN-SYNTHDEF's (event positions from the start of this call); returns the
outputs and the wall time as RUN-SYNTHDEF does."
  (multiple-value-bind (in-vectors event-list)
      (parse-run (synthdef-instance-lib inst) (synthdef-instance-info inst)
                 frames inputs events block-size "render-synthdef-instance")
    (%render-instance inst frames block-size in-vectors event-list)))

(defun reset-synthdef-instance (inst)
  "Test-only: runs `reset` on INST (restoring its initial state image; with
flush-to-zero, as `prepare`) and
returns it to its state after NEW-SYNTHDEF-INSTANCE, ready to be started
again."
  (check-status (ah-call "ah_reset" :pointer (live-instance-pointer inst) :int32) "ah_reset")
  inst)

(defun state-equals-image-p (inst)
  "Test-only: true when INST's state bytes equal its synthdef's initial
state image (compiler-built synthdefs keep it at the start of Shared)."
  (= 1 (check-status (ah-call "ah_state_equals_image" :pointer (live-instance-pointer inst) :int32)
                     "ah_state_equals_image")))

(defvar *sample-rate* 48000
  "The sample rate measurements of ugens run at unless given :SAMPLE-RATE,
and RUN-SYNTHDEF opens a synthdef given by name at.")

(defvar *block-size* 64
  "The block size test wrappers of ugens are built and run at by
measurements, and RUN-SYNTHDEF builds a synthdef given by name for.")

(defun run-synthdef (lib &rest keys &key (def 0) frames inputs args events (start-offset 0)
                                        (block-size nil block-size-p) (ftz t)
                                        (simd t simd-p) (sample-rate *sample-rate* sample-rate-p))
  "Runs synthdef DEF (an index) of LIB for FRAMES frames and returns its
outputs: a list of (simple-array double-float (FRAMES)), one per output
channel; the second value is the wall time of `ah_run` in nanoseconds (by
`ah_now_ns`). A new instance is made, prepared and started for each call.

LIB is a HARNESS-LIBRARY, or the name of a synthdef (a symbol): that one is
built with BUILD-SYNTHDEF's :SIMD SIMD (default T: SIMD code; NIL: every
channel scalar code) for BLOCK-SIZE (default *BLOCK-SIZE*, 64), opened at
SAMPLE-RATE (default *SAMPLE-RATE*, 48000), run and closed, so SIMD or scalar code is chosen per run.
With a library they are the library's: SIMD and SAMPLE-RATE are then
refused (HARNESS-ERROR), as they were chosen when it was built and opened.

INPUTS is a list of vectors, one per input channel, at least FRAMES long
(NIL: silence). ARGS is a plist of parameter names (keywords) and values,
passed to `start` (a single float as the double of its decimal, as PLAY
converts it: :q 0.707 gives 0.707d0). EVENTS is a list of (position param value [frac]), position
in samples from the start of the run, below FRAMES (an event at or after
FRAMES signals HARNESS-ERROR), param a keyword, frac a real in [0, 1) (one that
rounds up to 1.0 as a single float is taken as the largest single below 1). START-OFFSET (a real;
its fractional part becomes the start frac) is when the instance starts: its
output is zero before. BLOCK-SIZE must be the one the library was built for;
any other signals HARNESS-ERROR before any foreign call.

FTZ (default T) runs the synthdef with flush-to-zero, as the engine does
(arm64 FPCR.FZ; x86-64 FTZ and DAZ): subnormal results and inputs are zero. The
harness sets the mode for the duration of ah_start and ah_run and restores the
caller's, so SBCL's own mode never changes. With FTZ NIL the harness forces
flush-to-zero off for those calls, whatever the caller's mode, so subnormal
values appear. (The synthdef's `load` and `prepare` always run flushing, as
the engine's do, so with FTZ NIL the block values no start argument changes
are still the ones `load` computed, flushing, into the initial state image.)"
  (declare (ignore def frames inputs args events start-offset ftz))
  (if (typep lib 'harness-library)
      (progn
        (when simd-p
          (harness-error "run-synthdef: :simd is chosen when a library is built; give a synthdef name to build it with :simd ~S."
                         simd))
        (when sample-rate-p
          (harness-error "run-synthdef: :sample-rate is chosen when a library is opened (~A)." lib))
        (apply #'%run-synthdef lib (remove-keys keys '(:simd :sample-rate))))
      (let* ((block-size (if block-size-p block-size *block-size*))
             (opened (progn
                       (unless (and lib (symbolp lib))
                         (harness-error "run-synthdef: ~S is not a harness library or a synthdef name." lib))
                       (open-synthdef-library (ac:build-synthdef lib :block-size block-size :simd simd)
                                              :sample-rate sample-rate :block-size block-size))))
        (unwind-protect
             (apply #'%run-synthdef opened (remove-keys keys '(:simd :sample-rate)))
          (close-synthdef-library opened)))))

(defun remove-keys (plist keys)
  "PLIST without the properties KEYS."
  (loop for (k v) on plist by #'cddr
        unless (member k keys) append (list k v)))

(defun %run-synthdef (lib &key (def 0) frames inputs args events (start-offset 0)
                            (block-size (library-block-size lib)) (ftz t))
  "RUN-SYNTHDEF on the harness library LIB."
  (let ((info (library-def-info lib def "run-synthdef")))
    ;; Every check before any foreign call.
    (multiple-value-bind (in-vectors event-list)
        (parse-run lib info frames inputs events block-size "run-synthdef")
      (multiple-value-bind (arg-list offset frac) (parse-start-args info args start-offset "run-synthdef")
        (with-synthdef-instance (inst lib :def def :ftz ftz)
          (%start-instance inst arg-list offset frac)
          (%render-instance inst frames block-size in-vectors event-list))))))

;;; Analysis

(defun fft-real (vector)
  "The unnormalised forward FFT of the real VECTOR (length a power of two,
2 to 2^24), by the engine's own FFT: (values re im), each a
(simple-array double-float (n/2+1))."
  (let* ((x (double-vector vector "fft-real"))
         (n (length x))
         (re (make-array (1+ (floor n 2)) :element-type 'double-float :initial-element 0d0))
         (im (make-array (1+ (floor n 2)) :element-type 'double-float :initial-element 0d0)))
    (unless (and (>= n 2) (zerop (logand n (1- n))))
      (harness-error "fft-real: length ~D is not a power of two of at least 2." n))
    (cffi:with-pointer-to-vector-data (px x)
      (cffi:with-pointer-to-vector-data (pre re)
        (cffi:with-pointer-to-vector-data (pim im)
          (check-status (ah-call "ah_fft_real" :int64 n :pointer px :pointer pre :pointer pim :int32)
                        "fft-real"))))
    (values re im)))

(defparameter +window-kinds+ '(:rect 0 :hann 1 :blackman-harris 2)
  "Window keyword -> engine/dsp Window value.")

(defun window (kind n)
  "A periodic analysis window of length N, by the engine's own code: KIND is
:RECT, :HANN or :BLACKMAN-HARRIS (4-term). A (simple-array double-float (N))."
  (let ((code (getf +window-kinds+ kind)))
    (unless code
      (harness-error "window: unknown kind ~S; known: ~{~S~^, ~}." kind
                     (loop for (k) on +window-kinds+ by #'cddr collect k)))
    (check-type n (integer 0))
    (let ((out (make-array n :element-type 'double-float :initial-element 0d0)))
      (cffi:with-pointer-to-vector-data (p out)
        (check-status (ah-call "ah_window_fill" :int32 code :int64 n :pointer p :int32) "window"))
      out)))
