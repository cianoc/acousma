(in-package #:acousma/tests)

;;; The defsynth compiler (lisp/src/compiler/). These tests read with the
;;; default *READ-DEFAULT-FLOAT-FORMAT* (single-float), so 440.1 below is a
;;; single float. Builds go to a scratch cache under build/, deleted afterwards.

;;; A LOAD_SYNTHDEF entry for synthdef NAME: its library, its hash (the
;;; descriptor's name) and its display name.

(defun load-entry (name &key (block-size 64))
  (multiple-value-bind (library hash) (ac:build-synthdef name :block-size block-size)
    (list (uiop:native-namestring library) hash (ac::synthdef-library-name name))))

(defun ir-ops (ir op)
  (remove op ir :key #'second :test-not #'eq))

(defmacro with-scratch-synthdef-cache ((var) &body body)
  `(let* ((,var (merge-pathnames (format nil "build/test-lisp-synthdefs-~D/"
                                         (cffi:foreign-funcall "getpid" :int))
                                 (ac:repository-root)))
          (ac:*synthdef-cache-directory* ,var))
     (unwind-protect (progn ,@body)
       (uiop:delete-directory-tree ,var :validate t :if-does-not-exist :ignore))))

(defun define-test-tone ()
  ;; The brief's definition, as written: 0.707 and 0.25 are single floats
  ;; here, so it warns (tested in SINGLE-FLOAT-LITERAL); keep the log quiet.
  (handler-bind ((ac:single-float-literal #'muffle-warning))
    (define-test-tone-1)))

(defun define-test-tone-1 ()
  (ac:defsynth test-tone ((freq 220) (cutoff 1000) (q 0.707) (amp 0.25))
    (out 0 (list (* amp (lpf (saw freq) cutoff q))
                 (* amp (lpf (saw freq) cutoff q))))))

(define-test ir-shape
  (define-test-tone)
  (let ((ir (ac:synthdef-ir 'test-tone)))
    ;; Ugens are inlined (defugen.lisp): no node is a ugen call. The two
    ;; identical (lpf (saw freq) cutoff q) are inlined once: one saw (one
    ;; state variable, its phase) and one lpf (two: ic1 and ic2).
    (is = 0 (count-if (lambda (node) (ac::find-ugen (second node))) ir))
    (is = 3 (length (ir-ops ir :fb-var)))
    (is = 1 (length (ir-ops ir :floor)) "one saw")
    (is = 1 (length (ir-ops ir :tan)) "one lpf")
    (let ((outs (ir-ops ir :out)))
      (is = 1 (length outs))
      ;; (id :out bus channel...)
      (is = 0 (third (first outs)))
      (is = 2 (length (cdddr (first outs))))
      ;; Both channels are the one (* amp lpf) node.
      (destructuring-bind (left right) (cdddr (first outs))
        (is = left right)
        (is eq :* (second (nth left ir)))
        (is equal '(:param 3) (subseq (rest (nth (third (nth left ir)) ir)) 0 2))))
    ;; Topological order: every input of a computed node is defined before it.
    (let ((seen '()))
      (dolist (node ir)
        (dolist (in (ac::node-inputs node))
          (true (member in seen) "~S uses ~S before its definition" node in))
        (push (first node) seen)))
    ;; Parameters keep declaration order, with double-float defaults.
    (is equal '(("freq" 220d0) ("cutoff" 1000d0) ("q" 0.707d0) ("amp" 0.25d0))
        (mapcar (lambda (p) (list (first p) (second p))) (ac:synthdef-params 'test-tone)))
    (is = 2 (ac:synthdef-num-outputs 'test-tone))))

(define-test hash-stable
  (define-test-tone)
  (let ((a (ac:synthdef-hash 'test-tone 64))
        (b (ac:synthdef-hash 'test-tone 64))
        (c (ac:synthdef-hash 'test-tone 128)))
    (is = 64 (length a))
    (true (every (lambda (ch) (find ch "0123456789abcdef")) a))
    (is string= a b)
    (isnt string= a c)))

(define-test sha-256-known-answers
  (is string= "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
      (ac::sha-256-hex ""))
  (is string= "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
      (ac::sha-256-hex "abc"))
  (is string= "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1"
      (ac::sha-256-hex "abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq")))

(define-test single-float-literal
  (let ((warning nil))
    (handler-bind ((style-warning (lambda (c)
                                    (setf warning c)
                                    (muffle-warning c))))
      (ac:defsynth single-float-tone () (out 0 (saw 440.1))))
    (true warning)
    (when warning
      (true (search "*READ-DEFAULT-FLOAT-FORMAT*" (princ-to-string warning))))
    (let ((consts (ir-ops (ac:synthdef-ir 'single-float-tone) :const)))
      (true (find 440.1d0 consts :key #'third)))))

(define-test unknown-form-errors
  (let ((c (handler-case (progn (ac:defsynth bad () (out 0 (wobble 3))) nil)
             (ac:synth-compile-error (e) e))))
    (true c)
    (when c
      (true (search "WOBBLE" (princ-to-string c)))))
  ;; A failed definition is not registered.
  (fail (ac:synthdef-ir 'bad))
  (fail (ac:defsynth bad2 () (out 0 undefined-param)) 'ac:synth-compile-error)
  ;; An input without a default is required; too many inputs is an error.
  (fail (ac:defsynth bad3 () (out 0 (lpf))) 'ac:synth-compile-error)
  (fail (ac:defsynth bad3 () (out 0 (saw 1 2))) 'ac:synth-compile-error)
  (fail (ac:defsynth bad4 () (out 0 (list 1 (list 2 3)))) 'ac:synth-compile-error)
  ;; A nested value cannot be written to a bus (a flat list expands: see
  ;; MULTICHANNEL-EXPANSION-IR).
  (fail (ac:defsynth bad5 () (out 0 (saw (list 1 (list 2 3))))) 'ac:synth-compile-error)
  (fail (ac:defsynth bad6 ((f 1)) (out f 1)) 'ac:synth-compile-error)
  (fail (ac:defsynth bad7 () (saw 3)) 'ac:synth-compile-error))

(define-test builds-and-loads
  (define-test-tone)
  (with-scratch-synthdef-cache (cache)
    (let* ((path (ac:build-synthdef 'test-tone :block-size 64))
           (hash (ac:synthdef-hash 'test-tone 64)))
      (true (probe-file path))
      (true (search hash (namestring path)))
      (true (uiop:subpathp path cache))
      ;; A second call is a cache hit: same file, not rebuilt.
      (let ((written (file-write-date path)))
        (sleep 1.1)
        (is equal path (ac:build-synthdef 'test-tone :block-size 64))
        (is = written (file-write-date path)))
      (with-null-server (s)
        ;; An OK reply resolves the future with T; an ERROR reply signals.
        (is eq t (ac:await (ac:send-command s :load-synthdef (list (load-entry 'test-tone)))
                           :timeout 10))))))

(define-test concurrent-builds-of-one-synthdef
  ;; Six threads of one process build the same fresh synthdef at once: their
  ;; scratch files must not collide, and both get the one complete library.
  (define-test-tone)
  (with-scratch-synthdef-cache (cache)
    (let* ((go (bt2:make-semaphore :name "test start"))
           (threads
             (loop repeat 6
                   collect (acousma/test-run:make-test-thread
                            (lambda ()
                              (let ((ac:*synthdef-cache-directory* cache))
                                (bt2:wait-on-semaphore go)
                                (handler-case (ac:build-synthdef 'test-tone :block-size 64)
                                  (error (e) e))))
                            :name "test build")))
           (results (progn (bt2:signal-semaphore go :count 6)
                           (mapcar #'acousma/test-run:join-test-thread threads))))
      (true (every #'pathnamep results) "a build failed: ~{~A~^; ~}"
            (remove-if #'pathnamep results))
      (when (every #'pathnamep results)
        (true (every (lambda (p) (equal p (first results))) results))
        (true (probe-file (first results)))
        (with-null-server (s)
          (is eq t (ac:await (ac:send-command s :load-synthdef (list (load-entry 'test-tone)))
                             :timeout 10))))
      ;; No scratch file is left behind.
      (is equal '() (remove-if (lambda (p) (member (pathname-name p) '("synth") :test #'string=))
                               (directory (merge-pathnames "*/*.*" cache)))))))

(define-test build-error-carries-odin-output
  (define-test-tone)
  (with-scratch-synthdef-cache (cache)
    ;; An unknown flag makes Odin fail; the condition carries its output.
    (let* ((ac::*extra-odin-flags* '("-definitely-not-a-flag"))
           (c (handler-case (progn (ac:build-synthdef 'test-tone :block-size 64) nil)
                (ac:synth-build-error (e) e))))
      (true c)
      (when c
        (true (plusp (length (ac:synth-build-error-output c))))
        (true (search "definitely-not-a-flag" (ac:synth-build-error-output c))))
      ;; Nothing that looks cached is left behind.
      (false (directory (merge-pathnames (format nil "*/synth.~A" (ac:shared-library-extension))
                                         cache))))))

(define-test test-tone-renders
  ;; A smoke test of the emitted process code through the engine (the exact
  ;; comparison against a Lisp reference renderer comes later): both channels
  ;; carry the same signal, at a plausible level for amp 0.25.
  (define-test-tone)
  (with-scratch-synthdef-cache (cache)
    (let ((wav (scratch-wav "test-tone")))
      (unwind-protect
           (with-null-server (s)
             (ac:await (ac:send-command s :load-synthdef (list (load-entry 'test-tone))) :timeout 10)
             (ac:await (ac:send-command s :new-node 1 "test-tone" -1 0 '(0 440)))
             (ac:await (ac:send-command s :render 4800 (uiop:native-namestring wav) :f64) :timeout 10)
             (let* ((samples (read-wav-f64 wav))
                    (peak (reduce #'max samples :key #'abs)))
               (is = 9600 (length samples))
               (true (loop for i below (length samples) by 2
                           always (= (aref samples i) (aref samples (1+ i)))))
               (true (< 0.05d0 peak 0.3d0) "peak ~F" peak)))
        (uiop:delete-file-if-exists wav)))))

(define-test constant-arithmetic-builds-and-renders
  ;; Arithmetic on constants only: as a ugen input, as an output, and as an
  ;; audio-rate lpf's freq and q (its input is audio, so its coefficients are
  ;; computed per sample).
  (ac:defsynth const-saw-freq () (out 0 (saw (+ 100 200))))
  (ac:defsynth const-output () (out 0 (* 0.5d0 0.5d0)))
  (ac:defsynth const-lpf-args ((f 1d0))
    (out 0 (lpf (saw (+ 100d0 (* 50d0 (saw f)))) (* 2d0 500d0) (+ 0.5d0 0.5d0))))
  (with-scratch-synthdef-cache (cache)
    (with-null-server (s)
      (dolist (name '(const-saw-freq const-output const-lpf-args))
        (is eq t (ac:await (ac:send-command s :load-synthdef (list (load-entry name)))
                           :timeout 10)
            "~S did not load" name)))
    ;; The constant output renders exactly 0.25 on bus 0.
    (let ((wav (scratch-wav "const-output")))
      (unwind-protect
           (with-null-server (s)
             (ac:await (ac:send-command s :load-synthdef (list (load-entry 'const-output)))
                       :timeout 10)
             (ac:await (ac:send-command s :new-node 1 "const-output" -1 0 '()))
             (ac:await (ac:send-command s :render 128 (uiop:native-namestring wav) :f64) :timeout 10)
             (let ((samples (read-wav-f64 wav)))
               (is = 256 (length samples))
               (true (loop for i below 256 by 2 always (= 0.25d0 (aref samples i))))))
        (uiop:delete-file-if-exists wav)))))

;;; Rate classes (loop-ir.lisp): constant, init, block, sample.

(defun define-rate-probe ()
  ;; Internal: it reads (%input 0). 0.7 is a single float here; keep the log quiet.
  (handler-bind ((ac:single-float-literal #'muffle-warning))
    (ac::define-synthdef 'rate-probe '((f 440))
                         '((out 0 (+ (* 2 pi) (* (sample-rate) 0.5) f
                                     (lpf (%input 0) f 0.7) (lpf (%input 0) 1000 0.7))))
                         :internal t)))

(defun rate-probe-sums (ir)
  "The four + nodes of RATE-PROBE's top-level sum, innermost first: it folds
left, ((((2pi + sr/2) + f) + lpf1) + lpf2)."
  (let ((sums (list (nth (fourth (first (ir-ops ir :out))) ir))))
    (loop repeat 3 do (push (nth (third (first sums)) ir) sums))
    sums))

(define-test rate-classes
  (define-rate-probe)
  (let* ((ir (ac:synthdef-ir 'rate-probe))
         (classes (ac::node-rate-classes ir)))
    (flet ((rate-of (node) (aref classes (first node))))
      (is = (length ir) (length classes))
      (let ((sums (rate-probe-sums ir)))
        (true (every (lambda (n) (eq :+ (second n))) sums))
        (destructuring-bind (two-pi half-sr) (mapcar (lambda (i) (nth i ir)) (cddr (first sums)))
          ;; (* 2 pi) multiplies two constants; (* (sample-rate) 0.5) the sample rate.
          (is equal '(:const :const) (mapcar (lambda (i) (second (nth i ir))) (cddr two-pi)))
          (is eq :sample-rate (second (nth (third half-sr) ir)))
          (is eq :init (rate-of two-pi))
          (is eq :init (rate-of half-sr)))
        ;; The sum folds left: init + init, then + f, then + each lpf.
        (is equal '(:init :block :sample :sample) (mapcar #'rate-of sums))
        ;; Each lpf's value (inlined) is computed every sample.
        (dolist (sum (cddr sums))
          (is eq :sample (aref classes (fourth sum)))))
      (is eq :init (rate-of (first (ir-ops ir :sample-rate))))
      (is eq :block (rate-of (first (ir-ops ir :param))))
      (is eq :sample (rate-of (first (ir-ops ir :input))))
      (dolist (node (ir-ops ir :fb-var)) (is eq :sample (rate-of node)))
      (dolist (node (ir-ops ir :const)) (is eq :constant (rate-of node)))
      ;; The lpf coefficients: init-rate for the constant cutoff, block-rate
      ;; for the parameter.
      (is equal '(:block :init) (sort (mapcar #'rate-of (ir-ops ir :tan)) #'string<)))))

(define-test loop-ir-phases
  (define-rate-probe)
  (let* ((ir (ac:synthdef-ir 'rate-probe))
         (lir (ac::lower-to-loop-ir ir))
         (classes (ac::node-rate-classes ir))
         (tans (mapcar #'first (ir-ops ir :tan))))
    (flet ((values-in (steps)
             (loop for (kind id) in steps when (eq kind :value) collect id)))
      ;; LOAD: every init node, in IR order, among them the coefficients of
      ;; the lpf with a constant cutoff (its tan).
      (is equal (loop for node in ir when (eq :init (aref classes (first node))) collect (first node))
          (values-in (ac::loop-ir-load lir)))
      (is = (length (ac::loop-ir-load lir)) (length (values-in (ac::loop-ir-load lir))))
      (is = 1 (count-if (lambda (id) (member id tans)) (values-in (ac::loop-ir-load lir))))
      ;; UPDATE: one group, for parameter 0: the block sum and the first
      ;; lpf's coefficients (its tan among them), every block node but the
      ;; parameter.
      (let ((update (ac::loop-ir-update lir)))
        (is = 1 (length update))
        (is equal '(0) (first (first update)))
        (is equal (loop for node in ir
                        when (and (eq :block (aref classes (first node))) (not (eq :param (second node))))
                          collect (first node))
            (values-in (second (first update))))
        (true (member (first (second (rate-probe-sums ir))) (values-in (second (first update)))))
        (is = 1 (count-if (lambda (id) (member id tans)) (values-in (second (first update))))))
      ;; SEGMENT: the sample nodes, in IR order.
      (is equal (loop for node in ir when (eq :sample (aref classes (first node))) collect (first node))
          (ac::loop-ir-segment lir)))))

(defun emitted-source (name)
  (with-output-to-string (s)
    (with-standard-io-syntax
      (ac::emit-synthdef s :name (string-downcase (symbol-name name))
                           :loop-ir (ac::lower-to-loop-ir (ac:synthdef-ir name))
                           :num-outputs (ac:synthdef-num-outputs name)
                           :hash (make-string 64 :initial-element #\0) :block-size 64))))

(defun proc-text (source name)
  "The text of the package-level proc NAME in SOURCE, from its declaration
to the closing brace in column 0."
  (let* ((start (search (format nil "~%~A :: " name) source))
         (end (and start (search (format nil "~%}~%") source :start2 (1+ start)))))
    (and start end (subseq source start end))))

(defun count-of (needle haystack)
  (loop with n = 0
        for i = (search needle haystack) then (search needle haystack :start2 (1+ i))
        while i do (incf n)
        finally (return n)))

(define-test constant-cutoff-hoisted
  ;; Single floats here: 0.7 warns. Quiet.
  (handler-bind ((ac:single-float-literal #'muffle-warning))
    (ac:defsynth hoist-constant-cutoff () (out 0 (lpf (saw 100) 1000 0.7)))
    (ac:defsynth hoist-param-cutoff ((cutoff 1000)) (out 0 (lpf (saw 100) cutoff 0.7))))
  (let ((source (emitted-source 'hoist-constant-cutoff)))
    (is = 1 (count-of "m_tan(" (proc-text source "load")))
    (is = 1 (count-of "m_tan(" source) "m_tan is called outside load"))
  (let ((source (emitted-source 'hoist-param-cutoff)))
    (is = 0 (count-of "m_tan(" (proc-text source "load")))
    (is = 1 (count-of "m_tan(" (proc-text source "update")))
    (is = 1 (count-of "m_tan(" source) "m_tan is called outside update")))

(defun render-mono (name frames)
  "Renders FRAMES frames of a node of synthdef NAME (no arguments) in a null
server; returns bus 0's samples."
  (let ((wav (scratch-wav (string-downcase (symbol-name name)))))
    (unwind-protect
         (with-null-server (s)
           (ac:await (ac:send-command s :load-synthdef (list (load-entry name))) :timeout 10)
           (ac:await (ac:send-command s :new-node 1 (ac::synthdef-library-name name) -1 0 '()))
           (ac:await (ac:send-command s :render frames (uiop:native-namestring wav) :f64) :timeout 10)
           (let ((samples (read-wav-f64 wav)))
             (loop for i below (length samples) by 2 collect (aref samples i))))
      (uiop:delete-file-if-exists wav))))

(define-test constant-zero-divisor-is-infinite
  ;; A divisor that is zero only after constant arithmetic passes the Lisp
  ;; check; the engine computes it (in load) as IEEE: 1/0 = +inf, 1/-0 = -inf.
  (ac:defsynth zero-after-arithmetic () (out 0 (/ 1 (- 1 1))))
  (ac:defsynth negative-zero-divisor () (out 0 (/ 1 (- 0d0))))
  (with-scratch-synthdef-cache (cache)
    (loop for (name expected) in `((zero-after-arithmetic ,sb-ext:double-float-positive-infinity)
                                   (negative-zero-divisor ,sb-ext:double-float-negative-infinity))
          do (let ((samples (handler-case (render-mono name 128)
                              (error (e) (format nil "~A" e)))))
               (true (listp samples) "~S: ~A" name samples)
               (when (listp samples)
                 (is = 128 (length samples))
                 (true (every (lambda (x) (eql x expected)) samples)
                       "~S: first sample ~S" name (first samples)))))))

;;; Identity: a synthdef's hash covers its body, not its name.

(defun define-tone-pair ()
  "Defines TONE-A and TONE-B with identical bodies: amp * saw(freq) on two channels."
  (ac:defsynth tone-a ((freq 220d0) (amp 0.25d0))
    (out 0 (list (* amp (saw freq)) (* amp (saw freq)))))
  (ac:defsynth tone-b ((freq 220d0) (amp 0.25d0))
    (out 0 (list (* amp (saw freq)) (* amp (saw freq))))))

(define-test shared-library-for-identical-bodies
  (define-tone-pair)
  (is string= (ac:synthdef-hash 'tone-a 64) (ac:synthdef-hash 'tone-b 64))
  (isnt string= (ac:synthdef-hash 'tone-a 64) (ac:synthdef-hash 'tone-a 128))
  (with-scratch-synthdef-cache (cache)
    (let* ((before (ac::odin-build-count))
           (a (ac:build-synthdef 'tone-a :block-size 64))
           (b (ac:build-synthdef 'tone-b :block-size 64)))
      (is equal a b)
      (is = 1 (- (ac::odin-build-count) before) "Odin ran ~D times"
          (- (ac::odin-build-count) before))
      ;; The library holds the hash, as its name and its bytes, and no
      ;; user-chosen name.
      (let ((hash (ac:synthdef-hash 'tone-a 64))
            (source (uiop:read-file-string (merge-pathnames "synth.odin" a))))
        (true (search (format nil "name          = \"~A\"," hash) source))
        (true (search (format nil "hash          = {0x~A, 0x~A," (subseq hash 0 2) (subseq hash 2 4))
                      source))
        (false (search "tone" (string-downcase source)))))))

(defun emitted-test-tone-source ()
  (define-test-tone)
  (with-output-to-string (s)
    (with-standard-io-syntax
      (ac::emit-synthdef s :name "test_tone" :loop-ir (ac::lower-to-loop-ir (ac:synthdef-ir 'test-tone))
                           :num-outputs 2 :hash (make-string 64 :initial-element #\0)
                           :block-size 64))))

(define-test emitted-imports-only-abi
  (let* ((source (emitted-test-tone-source))
         (lines (uiop:split-string source :separator '(#\Newline)))
         (imports (remove-if-not (lambda (l) (search "import " l)) lines)))
    (true (find "import \"engine:abi\"" lines :test #'string=))
    (true (find "foreign import libm \"system:m\"" lines :test #'string=))
    ;; base:intrinsics (allowed: Global Constraints) for opaque()'s volatile load.
    (is equal '("import \"engine:abi\"" "import \"base:intrinsics\"" "foreign import libm \"system:m\"")
        imports)))

(define-test abi-package-has-no-tests
  (is equal '() (directory (merge-pathnames "engine/abi/*_test.odin" (ac:repository-root)))))

;;; The ugen registry (ugens.lisp)

(defun ugen-input (ugen name)
  "The normalized input spec (name &key role range default units) NAME (a
string) of UGEN's metadata."
  (find name (getf (ac:ugen-metadata ugen) :inputs)
        :key (lambda (input) (symbol-name (first input))) :test #'string-equal))

(define-test registry-metadata
  (let ((lpf (ac:ugen-metadata 'lpf)))
    (true lpf)
    (is = 0 (getf lpf :latency))
    (is = 1 (getf lpf :min-block-size))
    (is equal '("IN" "FREQ" "Q") (mapcar (lambda (i) (symbol-name (first i))) (getf lpf :inputs)))
    (let ((in (ugen-input 'lpf "in"))
          (freq (ugen-input 'lpf "freq"))
          (q (ugen-input 'lpf "q")))
      ;; Inputs have no roles: rate classes decide what is a coefficient.
      (dolist (input (list in freq q))
        (false (member :role (rest input)) "~S has a role" input))
      (is equal nil (getf (rest in) :range))
      (is equal '(10d0 24000d0) (getf (rest freq) :range))
      (is equal '(0.1d0 40d0) (getf (rest q) :range))
      (is = 0.707d0 (getf (rest q) :default)))
    (is equal "FREQ" (symbol-name (second (getf lpf :characteristic))))
    (is eq :cutoff (first (getf lpf :characteristic)))
    (true (functionp (getf lpf :reference)))
    ;; The IR template replaces the Odin code generators.
    (false (member :coefficients lpf))
    (false (member :sample lpf))
    (let ((template (getf lpf :template)))
      (true template)
      (is equal '((0 :arg 0 1) (1 :arg 1 1) (2 :arg 2 1)) (subseq (getf template :nodes) 0 3))
      (is equal '(t t t) (getf template :expands))
      (is = 2 (count :fb-var (getf template :nodes) :key #'second) "ic1 and ic2")
      (is = 2 (count :fb (getf template :nodes) :key #'second)))
    (is equal '(ac::ic1 ac::ic2) (getf lpf :state))
    (is equal '("tan") (getf lpf :libm)))
  (let ((saw (ac:ugen-metadata 'saw)))
    (true saw)
    (is eq :fundamental (first (getf saw :characteristic)))
    (false (member :role (rest (ugen-input 'saw "freq")))))
  ;; Found by symbol name, from any package; unknown names give NIL.
  (is equal (ac:ugen-metadata 'lpf) (ac:ugen-metadata 'ac::lpf))
  (false (ac:ugen-metadata 'no-such-ugen)))

(define-test input-op-is-internal
  ;; (%input k) is not part of the user language.
  (fail (ac:defsynth uses-input () (out 0 (%input 0))) 'ac:synth-compile-error))

;;; The first ugens (ugen-library.lisp) and the - and / graph ops

(define-test first-ugens-metadata
  (flet ((characteristic (ugen)
           (let ((c (getf (ac:ugen-metadata ugen) :characteristic)))
             (list (first c) (symbol-name (second c)))))
         (input (ugen name key)
           (getf (rest (ugen-input ugen name)) key)))
    (dolist (u '(sin-osc saw pulse lpf hpf bpf onepole))
      (true (ac:ugen-metadata u) "~A is not defined" u)
      (is = 0 (getf (ac:ugen-metadata u) :latency) "~A latency" u))
    (is equal '(:fundamental "FREQ") (characteristic 'sin-osc))
    (is equal '(:fundamental "FREQ") (characteristic 'pulse))
    (is equal '(:cutoff "FREQ") (characteristic 'hpf))
    (is equal '(:center "FREQ") (characteristic 'bpf))
    (is equal '(:cutoff "FREQ") (characteristic 'onepole))
    (is equal '("sin" "floor") (getf (ac:ugen-metadata 'sin-osc) :libm))
    (is equal '("exp") (getf (ac:ugen-metadata 'onepole) :libm))
    (is equal '(0d0 24000d0) (input 'sin-osc "freq" :range))
    (is equal '("FREQ" "WIDTH")
        (mapcar (lambda (i) (symbol-name (first i))) (getf (ac:ugen-metadata 'pulse) :inputs)))
    (is equal '(0d0 1d0) (input 'pulse "width" :range))
    (is = 0.5d0 (input 'pulse "width" :default))
    (dolist (u '(hpf bpf))
      (is equal '("IN" "FREQ" "Q")
          (mapcar (lambda (i) (symbol-name (first i))) (getf (ac:ugen-metadata u) :inputs)))
      (is equal '(10d0 24000d0) (input u "freq" :range))
      (is equal '(0.1d0 40d0) (input u "q" :range))
      (is = 0.707d0 (input u "q" :default)))
    (is equal '("IN" "FREQ")
        (mapcar (lambda (i) (symbol-name (first i))) (getf (ac:ugen-metadata 'onepole) :inputs)))
    (is equal '(1d0 24000d0) (input 'onepole "freq" :range))
    (dolist (u '(sin-osc saw pulse lpf hpf bpf onepole))
      (dolist (i (getf (ac:ugen-metadata u) :inputs))
        (false (member :role (rest i)) "~A: ~S has a role" u i)))))

(define-test subtraction-and-division-ir
  (ac:defsynth arith ((a 1) (b 2) (c 3))
    (out 0 (list (- a b c) (/ a b))))
  (let ((ir (ac:synthdef-ir 'arith)))
    ;; - folds left into binary nodes, keeping operand order.
    (let ((subs (ir-ops ir :-)))
      (is = 2 (length subs))
      (is equal '(0 1) (cddr (first subs)))
      (is equal (list (first (first subs)) 2) (cddr (second subs))))
    (let ((divs (ir-ops ir :/)))
      (is = 1 (length divs))
      (is equal '(0 1) (cddr (first divs)))))
  (fail (ac:defsynth bad-sub () (out 0 (-))) 'ac:synth-compile-error)
  (fail (ac:defsynth bad-div () (out 0 (/ 1 2 3))) 'ac:synth-compile-error)
  (fail (ac:defsynth bad-div () (out 0 (/))) 'ac:synth-compile-error)
  ;; - and / are reserved, like + and *.
  (fail (ac::register-ugen '- '() '(1d0)))
  (fail (ac::register-ugen '/ '() '(1d0))))

(define-test unary-minus-and-reciprocal-ir
  (ac:defsynth unary ((x 2))
    (out 0 (list (- x) (/ x) (- 0d0) (/ x 4) 1d0)))
  (let* ((ir (ac:synthdef-ir 'unary))
         (neg (ir-ops ir :neg))
         (divs (ir-ops ir :/)))
    ;; (- x) is one :neg node on the parameter; (- 0d0) another on a constant,
    ;; not folded.
    (is = 2 (length neg))
    (is equal '(0) (cddr (first neg)))
    (is equal (list :const 0d0) (rest (nth (third (second neg)) ir)))
    (is = 0 (count :- ir :key #'second))
    ;; (/ x) is 1d0 / x; (/ x 4) is untouched.
    (is = 2 (length divs))
    (let ((const (nth (third (first divs)) ir)))
      (is equal (list :const 1d0) (rest const))
      (is = 0 (fourth (first divs))))
    (is eql 0 (third (second divs)))
    ;; The constant 1d0 is shared with any other 1d0 in the body.
    (is = 1 (count '(:const 1d0) ir :key #'rest :test #'equal))
    (is = (third (first divs)) (car (last (first (ir-ops ir :out)))) "the literal 1d0 is not interned"))
  ;; -0d0 and 0d0 are different constants, never merged.
  (ac:defsynth zeros () (out 0 (list (- 0d0) (- -0d0))))
  (is = 2 (count :const (ac:synthdef-ir 'zeros) :key #'second))
  ;; (/ 0) is a division by the constant zero.
  (fail (ac:defsynth bad-recip () (out 0 (/ 0))) 'ac:synth-compile-error)
  (fail (ac:defsynth bad-recip () (out 0 (/ 0d0))) 'ac:synth-compile-error)
  (fail (ac:defsynth bad-recip () (out 0 (/ -0d0))) 'ac:synth-compile-error))

(define-test divide-by-constant-zero
  (let ((c (handler-case (progn (ac:defsynth bad () (out 0 (/ 1 0))) nil)
             (ac:synth-compile-error (e) e))))
    (true c "no synth-compile-error")
    (when c
      (is equal '(/ 1 0) (ac:synth-compile-error-form c))
      (true (search "by zero" (ac:synth-compile-error-message c)) "~S does not say division by zero"
            (ac:synth-compile-error-message c))
      (true (search "(/ 1 0)" (princ-to-string c)) "~S does not name the form"
            (princ-to-string c))))
  (fail (ac:defsynth bad ((x 1)) (out 0 (/ x 0d0))) 'ac:synth-compile-error)
  (fail (ac:defsynth bad ((x 1)) (out 0 (/ x -0d0))) 'ac:synth-compile-error))

;;; The hash input prints strings by their characters, whatever their element
;;; type: FORMAT makes base-strings, the reader character strings. Strings
;;; reach it as parameter names in the IR and ugen names in the fingerprints.

(define-test hash-ignores-string-element-type
  (let ((literal "probe")
        (formatted (format nil "~A" "probe")))
    (true (typep formatted 'base-string))
    (false (typep literal 'base-string))
    (is string= literal formatted)
    (flet ((hash (name)
             ;; A synthdef whose parameter and (fake) ugen are named NAME.
             (ac:synthdef-hash (ac::%make-synthdef
                                :name 'hash-probe-synth
                                :ir (list (list 0 :param 0 name 1d0) (list 1 :out 0 0))
                                :params '((probe 1d0)) :num-outputs 1
                                :ugen-fingerprints (list (list name 1 '(:nodes ((0 :const 1d0))))))
                               64)))
      (let ((a (hash literal)))
        (is string= a (hash formatted))
        ;; A different name still hashes differently.
        (isnt string= a (hash "probf"))))))

(define-test hash-of-nan-literal
  ;; A NaN or infinite literal in the IR prints in the hash input (not
  ;; readably), so hashing it does not signal PRINT-NOT-READABLE.
  (let ((nan (sb-kernel:make-double-float #x7FF80000 0))) ; a quiet NaN
    (true (sb-ext:float-nan-p nan))
    (eval `(ac:defsynth nan-literal-synth () (out 0 (saw ,nan))))
    (eval `(ac:defsynth inf-literal-synth () (out 0 (saw ,sb-ext:double-float-positive-infinity))))
    (let ((h (ac:synthdef-hash 'nan-literal-synth 64)))
      (is = 64 (length h))
      (isnt string= h (ac:synthdef-hash 'inf-literal-synth 64)))))

;;; Parallel builds and server profiles (compiler/jobs.lisp, profile.lisp).

(define-test compile-jobs-auto
  (loop for (cores jobs) in '((1 1) (2 1) (4 1) (6 3) (10 7) (16 8))
        do (is = jobs (ac:resolve-compile-jobs :auto :cores cores :audio-threads 1)
               "~D cores" cores))
  (is = 3 (ac:resolve-compile-jobs 3 :cores 2))
  (fail (ac:resolve-compile-jobs 0))
  (fail (ac:resolve-compile-jobs :many)))

(define-test profile-settings
  (let ((ac:*server* nil))
    (is eq :auto (ac:profile-setting :compile-jobs))
    (let ((ac:*profile-overrides* '(:compile-jobs 2)))
      (is = 2 (ac:profile-setting :compile-jobs)))
    (let ((c (handler-case (progn (ac:profile-setting :nope) nil)
               (error (e) e))))
      (true c)
      (when c (true (search ":COMPILE-JOBS" (princ-to-string c)))))
    ;; boot rejects an unknown profile or setting before starting anything.
    (let ((c (handler-case (progn (ac:boot :driver :null :profile :nope) nil) (error (e) e))))
      (true c)
      (when c (true (search ":INSTALLATION" (princ-to-string c)))))
    (let ((c (handler-case (progn (ac:boot :driver :null :overrides '(:nope 1)) nil) (error (e) e))))
      (true c)
      (when c (true (search ":COMPILE-JOBS" (princ-to-string c)))))
    ;; *PROFILE-OVERRIDES* is checked like BOOT's :overrides: a value of the
    ;; wrong type is an error naming its setting, not used as given.
    (loop for (overrides key) in '(((:propagate :yes) :propagate)
                                   ((:compile-jobs 0) :compile-jobs))
          do (let ((c (let ((ac:*profile-overrides* overrides))
                        (handler-case (progn (ac:profile-setting key) nil)
                          (error (e) e)))))
               (true c "~S: no error" overrides)
               (when c
                 (true (search (prin1-to-string key) (princ-to-string c))
                       "~S: ~A" overrides c))))))

(define-test profile-setting-types-cover-profiles
  ;; Every setting of every profile has a type, and the profile's value is of it.
  (loop for (profile settings) on ac:*server-profiles* by #'cddr
        do (loop for (key value) on settings by #'cddr
                 for type-cell = (member key ac::*profile-setting-types*)
                 do (true type-cell "~S ~S has no type" profile key)
                    (when type-cell
                      (true (typep value (second type-cell))
                            "~S ~S = ~S is not of type ~S" profile key value (second type-cell))))))

(defun define-distinct-tones (n)
  "Defines synthdefs PAR-0 ... PAR-<n-1>, each its own constant, and returns their names."
  (loop for i below n
        for name = (intern (format nil "PAR-~D" i) '#:acousma/tests)
        do (eval `(ac:defsynth ,name () (out 0 ,(* 0.01d0 (1+ i)))))
        collect name))

(defun ci-p () (and (uiop:getenv "CI") t))

(define-test registry-reads-during-definitions
  ;; The registries are read from any thread (PLAY) while definitions write
  ;; them: a lookup during 200 new definitions (which grow and rehash
  ;; *SYNTHDEFS*) always finds the synthdef. The hazard it guards against is
  ;; probabilistic, so a pass does not prove the tables safe; it is the
  ;; :SYNCHRONIZED tables that do.
  (let ((names (loop for i below 200
                     collect (intern (format nil "REG-~D" i) '#:acousma/tests))))
    (ac:defsynth reg-probe () (out 0 0.5d0))
    (unwind-protect
         (let* ((reader (acousma/test-run:make-test-thread
                         (lambda ()
                           (loop repeat 20000
                                 count (ac::find-synthdef 'reg-probe nil)))
                         :name "acousma registry reader")))
           (loop for name in names
                 for i from 1
                 do (eval `(ac:defsynth ,name () (out 0 ,(* 0.001d0 i)))))
           (is = 20000 (acousma/test-run:join-test-thread reader) "lookups that found REG-PROBE"))
      (remhash 'reg-probe ac::*synthdefs*)
      (dolist (name names) (remhash name ac::*synthdefs*)))))

;;; BUILD-SYNTHDEFS batches the uncached hashes of one call; the parallel
;;; per-synthdef path below is its fallback, BUILD-SYNTHDEFS-SEPARATELY.

(define-test parallel-builds
  (let ((names (define-distinct-tones 6)))
    (with-scratch-synthdef-cache (cache)
      (ac:reset-build-statistics)
      (let* ((before (getf (ac:build-statistics) :builds))
             (results (ac::build-synthdefs-separately names :block-size 64 :jobs 3))
             (stats (ac:build-statistics)))
        (is = 6 (length results))
        (true (every (lambda (r) (probe-file (first r))) results))
        (is = 6 (length (remove-duplicates (mapcar #'second results) :test #'string=)))
        (is = 6 (- (getf stats :builds) before))
        (true (<= (getf stats :max-concurrent) 3))
        (if (ci-p)
            (format t "~&parallel-builds: max concurrent ~D (not asserted on CI)~%"
                    (getf stats :max-concurrent))
            (true (>= (getf stats :max-concurrent) 2)
                  "max concurrent ~D" (getf stats :max-concurrent)))))))

(define-test parallel-builds-sequential
  ;; PARALLEL-BUILDS with :jobs 1.
  (let ((names (define-distinct-tones 6)))
    (with-scratch-synthdef-cache (cache)
      (ac:reset-build-statistics)
      (let* ((before (getf (ac:build-statistics) :builds))
             (results (ac::build-synthdefs-separately names :block-size 64 :jobs 1))
             (stats (ac:build-statistics)))
        (is = 6 (length results))
        (true (every (lambda (r) (probe-file (first r))) results))
        (is = 6 (length (remove-duplicates (mapcar #'second results) :test #'string=)))
        (is = 6 (- (getf stats :builds) before))
        (is = 1 (getf stats :max-concurrent))))))

(define-test parallel-builds-share-hash
  (define-tone-pair)
  (with-scratch-synthdef-cache (cache)
    (let* ((before (ac::odin-build-count))
           (results (ac:build-synthdefs '(tone-a tone-b tone-a) :block-size 64 :jobs 3)))
      (is = 3 (length results))
      (is = 1 (length (remove-duplicates (mapcar #'second results) :test #'string=)))
      (is = 1 (- (ac::odin-build-count) before)))))

(define-test parallel-builds-one-fails
  (let ((names (define-distinct-tones 3)))
    (with-scratch-synthdef-cache (cache)
      (let* ((ac::*build-flags-hook*
               (lambda (name)
                 (and (eq name (second names)) '("-definitely-not-a-flag"))))
             (c (handler-case (progn (ac:build-synthdefs names :block-size 64 :jobs 3) nil)
                  (ac:synth-build-errors (e) e))))
        (true c)
        (when c
          (is equal (list (second names))
              (mapcar #'ac:synth-build-error-name (ac:synth-build-errors-failures c))))
        ;; The others built, and are cache hits now.
        (let ((before (ac::odin-build-count)))
          (true (probe-file (ac:build-synthdef (first names) :block-size 64)))
          (true (probe-file (ac:build-synthdef (third names) :block-size 64)))
          (is = 0 (- (ac::odin-build-count) before)))))))

(define-test split-batches-of-three-at-two-jobs
  ;; :SPLIT T deals three into two contiguous batches: PAR-0 and PAR-1 in
  ;; one library, PAR-2 alone, built as a normal single build.
  (let ((names (define-distinct-tones 3)))
    (with-scratch-synthdef-cache (cache)
      (let* ((before (ac::odin-build-count))
             (results (ac:build-synthdefs names :block-size 64 :jobs 2 :split t)))
        (is = 2 (- (ac::odin-build-count) before) "odin build ran ~D times"
            (- (ac::odin-build-count) before))
        (is = 3 (length results))
        (is equal (first (first results)) (first (second results)))
        (false (equal (first (first results)) (first (third results))))
        (true (search (second (third results)) (namestring (first (third results))))
              "~A is not PAR-2's own library" (first (third results)))
        (true (every (lambda (r) (probe-file (first r))) results))))))

;;; A batch that fails although each of its synthdefs builds on its own:
;;; BATCHED-BUILD-FALLBACK, a warning, which the test runner makes an error.

(defun make-batched-build-fallback ()
  (make-condition 'ac:batched-build-fallback
                  :names '(foo bar baz)
                  :error (make-condition 'ac:synth-build-error
                                         :name "batch of FOO BAR BAZ"
                                         :command '("odin" "build")
                                         :output "batch_only_failure: undeclared name")))

(define-test batched-build-fallback-report
  (let* ((c (make-batched-build-fallback))
         (report (let ((*package* (find-package '#:acousma/tests)))
                   (princ-to-string c))))
    (true (typep c 'warning))
    (is equal '(foo bar baz) (ac:batched-build-fallback-names c))
    (true (typep (ac:batched-build-fallback-error c) 'ac:synth-build-error))
    (true (search "A batched build of 3 synthdefs (FOO, BAR, BAZ) failed, but each built on its own; they are now in separate libraries. The batch's error:"
                  report)
          "report: ~A" report)
    (true (search "batch_only_failure: undeclared name" report) "report: ~A" report)))

(define-test batched-build-fallback-from-build-synthdefs
  ;; The flags hook breaks only its first two calls, the batch's (one per
  ;; synthdef), so the batch fails and each then builds on its own.
  (let ((names (define-distinct-tones 2)))
    (with-scratch-synthdef-cache (cache)
      (let* ((calls 0)
             (lock (bt2:make-lock))
             (ac::*build-flags-hook*
               (lambda (name)
                 (declare (ignore name))
                 (and (<= (bt2:with-lock-held (lock) (incf calls)) 2)
                      '("-definitely-not-a-flag"))))
             (warnings '())
             (results (handler-bind ((ac:batched-build-fallback
                                       (lambda (w)
                                         (push w warnings)
                                         (muffle-warning w))))
                        (ac:build-synthdefs names :block-size 64 :jobs 2))))
        (is = 1 (length warnings))
        (when warnings
          (is equal names (ac:batched-build-fallback-names (first warnings)))
          (true (search "definitely-not-a-flag"
                        (ac:synth-build-error-output
                         (ac:batched-build-fallback-error (first warnings))))))
        (is = 2 (length results))
        (is = 2 (length (remove-duplicates (mapcar #'first results) :test #'equal))
            "not in separate libraries")
        (true (every (lambda (r) (probe-file (first r))) results))))))

;;; Under the test systems' runner (ACOUSMA/TEST-RUN:RUN-SUITES) a fallback
;;; fails the test it happens in and the run goes on; one outside any test is
;;; recorded for the check run last.

(defpackage #:acousma/test-run-probes
  (:use)
  (:documentation "Home of tests run only from inside other tests."))

(define-test fallback-probe
  :home (find-package '#:acousma/test-run-probes)
  (warn (make-batched-build-fallback))
  (true t "the test goes on after the fallback"))

(defun run-inner-test (test)
  "Runs TEST with a quiet report and returns the report. *PARENT* and
*CONTEXT* are NIL for it, so neither its report nor its results are also
added to the test running it or that test's report."
  (let ((*parent* nil) (*context* nil))
    (test test :report 'quiet)))

(defun failed-descriptions (report)
  "The descriptions of REPORT's failed results that are not tests."
  (loop for r in (results-with-status :failed report)
        unless (typep r 'test-result)
          collect (or (description r) "")))

(define-test batched-build-fallback-fails-the-test-it-happens-in
  (destructuring-bind (report records)
      (acousma/test-run:call-with-batched-build-fallbacks-recorded
       (lambda ()
         (list (run-inner-test (find-test 'fallback-probe (find-package '#:acousma/test-run-probes)))
               acousma/test-run:*batched-build-fallbacks*)))
    (is eq :failed (status report))
    (let ((failed (failed-descriptions report)))
      (is = 1 (length failed) "failed results: ~S" failed)
      (when failed
        (dolist (part '("FOO" "BAR" "BAZ" "batch_only_failure: undeclared name"))
          (true (search part (first failed)) "~S not in ~A" part (first failed)))))
    ;; The run went on: the probe's TRUE after the fallback passed.
    (is = 1 (count-if (lambda (r) (and (not (typep r 'test-result))
                                       (eq :passed (status r))))
                      (results report)))
    (is = 1 (length records))
    (when records
      (destructuring-bind (names error-text test-name) (first records)
        (is equal '(foo bar baz) names)
        (true (search "batch_only_failure" error-text))
        (is eq 'fallback-probe test-name)))))

(define-test batched-build-fallback-outside-a-test-is-recorded
  (let ((records (acousma/test-run:call-with-batched-build-fallbacks-recorded
                  (lambda ()
                    ;; As outside any test.
                    (let ((*parent* nil) (*context* nil))
                      (warn (make-batched-build-fallback)))
                    acousma/test-run:*batched-build-fallbacks*))))
    (is = 1 (length records))
    (when records
      (destructuring-bind (names error-text test-name) (first records)
        (is equal '(foo bar baz) names)
        (true (search "batch_only_failure: undeclared name" error-text))
        (is eq nil test-name)))
    ;; The check run last fails with its details...
    (let ((report (let ((acousma/test-run:*batched-build-fallbacks* records))
                    (run-inner-test 'acousma/test-run:no-batched-build-fallback-outside-tests))))
      (is eq :failed (status report))
      (let ((text (format nil "~{~A~%~}" (failed-descriptions report))))
        (dolist (part '("FOO" "BAR" "BAZ" "batch_only_failure: undeclared name"))
          (true (search part text) "~S not in ~A" part text))))
    ;; ...and passes when every fallback was inside a test (which failed then).
    (let ((report (let ((acousma/test-run:*batched-build-fallbacks*
                          (list (list '(foo bar) "error" 'some-test))))
                    (run-inner-test 'acousma/test-run:no-batched-build-fallback-outside-tests))))
      (is eq :passed (status report)))))

(define-test run-suites-reports-fallbacks-and-goes-on
  ;; Three suites: the probe (a fallback inside a test), one that signals an
  ;; error, then a fallback outside any test followed by a passing suite.
  ;; Every suite runs; the probe's suite, the broken one and the check run
  ;; last fail.
  (let ((ran '()))
    (let ((failed (let ((*parent* nil) (*context* nil)
                        (*standard-output* (make-broadcast-stream))
                        (*error-output* (make-broadcast-stream)))
                    (acousma/test-run:run-suites
                     (list "probe"
                           (lambda ()
                             (push :probe ran)
                             (test (find-test 'fallback-probe
                                              (find-package '#:acousma/test-run-probes))
                                   :report 'quiet)))
                     (list "broken"
                           (lambda ()
                             (push :broken ran)
                             (error "a suite that cannot start")))
                     (list "outside"
                           (lambda ()
                             (push :outside ran)
                             (warn (make-batched-build-fallback))
                             (test 'batched-build-fallback-report :report 'quiet)))))))
      (is equal '(:outside :broken :probe) ran)
      (is equal '("probe" "broken" "no batched-build fallback outside tests") failed))))

(define-test fallback-thread-probe
  :home (find-package '#:acousma/test-run-probes)
  ;; A fallback in a test thread, which the join signals again here.
  (is eq :thread-done
      (acousma/test-run:join-test-thread
       (acousma/test-run:make-test-thread
        (lambda ()
          (warn (make-batched-build-fallback))
          :thread-done)))))

(define-test fallback-in-a-test-thread-fails-the-test
  (destructuring-bind (report records)
      (acousma/test-run:call-with-batched-build-fallbacks-recorded
       (lambda ()
         (list (run-inner-test (find-test 'fallback-thread-probe
                                          (find-package '#:acousma/test-run-probes)))
               acousma/test-run:*batched-build-fallbacks*)))
    (is eq :failed (status report))
    (let ((failed (failed-descriptions report)))
      (is = 1 (length failed) "failed results: ~S" failed)
      (when failed
        (dolist (part '("FOO" "BAR" "BAZ" "batch_only_failure: undeclared name"))
          (true (search part (first failed)) "~S not in ~A" part (first failed)))))
    ;; The thread's value came back: the IS in the probe passed.
    (is = 1 (count-if (lambda (r) (and (not (typep r 'test-result))
                                       (eq :passed (status r))))
                      (results report)))
    (is = 1 (length records))
    (when records
      (is equal '(foo bar baz) (first (first records)))
      (is eq 'fallback-thread-probe (third (first records))))))

(define-test other-warnings-pass-the-fallback-handler
  ;; The muffling handler is outside, so the runner's handler sees the
  ;; warning first and must leave it alone.
  (let ((passed '()))
    (destructuring-bind (value records)
        (handler-bind ((warning (lambda (w) (push w passed) (muffle-warning w))))
          (acousma/test-run:call-with-batched-build-fallbacks-recorded
           (lambda ()
             (warn "something else")
             (list :done acousma/test-run:*batched-build-fallbacks*))))
      (is eq :done value)
      (is = 1 (length passed))
      (is = 0 (length records)))))

;;; The fallback in split mode: each failed batch on its own.

(define-test split-fallback-warns-for-its-batch-only
  ;; Four tones at 2 jobs: batches (PAR-0 PAR-1) and (PAR-2 PAR-3). The hook
  ;; breaks PAR-0's first call only, which is its batch's, so that batch
  ;; fails and each of its synthdefs then builds alone; the other batch builds.
  (let ((names (define-distinct-tones 4)))
    (flet ((hook ()
             (let ((calls 0) (lock (bt2:make-lock)))
               (lambda (name)
                 (and (eq name (first names))
                      (= 1 (bt2:with-lock-held (lock) (incf calls)))
                      '("-definitely-not-a-flag"))))))
      ;; Muffled: one warning, naming that batch's synthdefs only.
      (with-scratch-synthdef-cache (cache)
        (let* ((ac::*build-flags-hook* (hook))
               (warnings '())
               (before (ac::odin-build-count))
               (results (handler-bind ((ac:batched-build-fallback
                                         (lambda (w) (push w warnings) (muffle-warning w))))
                          (ac:build-synthdefs names :block-size 64 :jobs 2 :split t))))
          ;; Two batches, then PAR-0 and PAR-1 alone.
          (is = 4 (- (ac::odin-build-count) before))
          (is = 1 (length warnings))
          (when warnings
            (is equal (subseq names 0 2) (ac:batched-build-fallback-names (first warnings))))
          (is = 4 (length results))
          (is equal (first (third results)) (first (fourth results)))
          (is = 3 (length (remove-duplicates (mapcar #'first results) :test #'equal)))))
      ;; Under the runner, outside any test: recorded, naming that batch only.
      (with-scratch-synthdef-cache (cache)
        (let* ((ac::*build-flags-hook* (hook))
               (records (acousma/test-run:call-with-batched-build-fallbacks-recorded
                         (lambda ()
                           (let ((*parent* nil) (*context* nil))
                             (ac:build-synthdefs names :block-size 64 :jobs 2 :split t))
                           acousma/test-run:*batched-build-fallbacks*))))
          (is = 1 (length records))
          (when records
            (is equal (subseq names 0 2) (first (first records)))
            (true (search "definitely-not-a-flag" (second (first records))))))))))

(define-test split-fallback-failed-batch-of-one
  ;; Three tones at 2 jobs: (PAR-0 PAR-1) and (PAR-2), and PAR-2 is broken.
  ;; Its single build is not repeated, and there is no warning.
  (let ((names (define-distinct-tones 3)))
    (with-scratch-synthdef-cache (cache)
      (let* ((ac::*build-flags-hook*
               (lambda (name) (and (eq name (third names)) '("-definitely-not-a-flag"))))
             (warnings '())
             (before (ac::odin-build-count))
             (c (handler-bind ((ac:batched-build-fallback
                                 (lambda (w) (push w warnings) (muffle-warning w))))
                  (handler-case (progn (ac:build-synthdefs names :block-size 64 :jobs 2 :split t)
                                       nil)
                    (ac:synth-build-errors (e) e)))))
        (is = 2 (- (ac::odin-build-count) before) "odin build ran ~D times"
            (- (ac::odin-build-count) before))
        (is = 0 (length warnings))
        (true c "no synth-build-errors")
        (when c
          (is equal (list (third names))
              (mapcar #'ac:synth-build-error-name (ac:synth-build-errors-failures c))))
        ;; The other two are cached, in one library.
        (let ((before (ac::odin-build-count))
              (paths (mapcar (lambda (n) (ac:build-synthdef n :block-size 64)) (subseq names 0 2))))
          (is = 0 (- (ac::odin-build-count) before))
          (is equal (first paths) (second paths)))))))

;;; Fix round 1: one process-wide limit, a checked worker hash, profile values.

(define-test builds-share-one-process-wide-limit
  (let ((a (define-distinct-tones 4))
        (b (loop for i from 10 below 14
                 for name = (intern (format nil "PAR-~D" i) '#:acousma/tests)
                 do (eval `(ac:defsynth ,name () (out 0 ,(* 0.01d0 (1+ i)))))
                 collect name)))
    (with-scratch-synthdef-cache (cache)
      (ac:reset-build-statistics)
      (let* ((cache-dir ac:*synthdef-cache-directory*)
             (threads (mapcar (lambda (names)
                                (acousma/test-run:make-test-thread
                                 (lambda ()
                                   (let ((ac:*synthdef-cache-directory* cache-dir))
                                     (ac::build-synthdefs-separately names :block-size 64 :jobs 2)))))
                              (list a b)))
             (results (mapcar #'acousma/test-run:join-test-thread threads))
             (max (getf (ac:build-statistics) :max-concurrent)))
        (is = 4 (length (first results)))
        (is = 4 (length (second results)))
        (true (<= max 2) "max concurrent ~D" max)
        (if (ci-p)
            (format t "~&builds-share-one-process-wide-limit: max concurrent ~D (lower bound not asserted on CI)~%" max)
            (true (>= max 2) "max concurrent ~D" max))))))

(define-test batches-share-one-process-wide-limit
  ;; Three threads each build a batch of two at once, with a limit of 2.
  (let ((groups (loop for g below 3
                      collect (loop for i below 2
                                    for name = (intern (format nil "PAR-~D" (+ 20 (* 2 g) i))
                                                       '#:acousma/tests)
                                    do (eval `(ac:defsynth ,name ()
                                                (out 0 ,(* 0.01d0 (+ 21 (* 2 g) i)))))
                                    collect name))))
    (with-scratch-synthdef-cache (cache)
      (ac:reset-build-statistics)
      (let* ((cache-dir ac:*synthdef-cache-directory*)
             (before (getf (ac:build-statistics) :builds))
             (threads (mapcar (lambda (names)
                                (acousma/test-run:make-test-thread
                                 (lambda ()
                                   (let ((ac:*synthdef-cache-directory* cache-dir))
                                     (ac:build-synthdefs names :block-size 64 :jobs 2)))))
                              groups))
             (results (mapcar #'acousma/test-run:join-test-thread threads))
             (stats (ac:build-statistics)))
        (is = 3 (- (getf stats :builds) before) "odin build ran ~D times"
            (- (getf stats :builds) before))
        (true (every (lambda (r) (= 2 (length r))) results))
        (true (<= (getf stats :max-concurrent) 2) "max concurrent ~D" (getf stats :max-concurrent))))))

(define-test build-thread-hash-mismatch-is-an-error
  (let ((names (define-distinct-tones 2)))
    (with-scratch-synthdef-cache (cache)
      ;; The caller hashes with another compiler version than the build threads see.
      (let* ((ac:*compiler-version* "bound only in the caller")
             (c (handler-case (progn (ac::build-synthdefs-separately names :block-size 64 :jobs 2) nil)
                  (error (e) e))))
        (true c)
        (when c
          (false (typep c 'ac:synth-build-errors))
          (true (search "differs" (princ-to-string c)))
          (true (search "PAR-" (princ-to-string c))))))))

(define-test profile-override-values-are-checked
  (let ((ac:*server* nil))
    (dolist (bad '(0 -1 :many 1.5))
      (let ((c (handler-case (progn (ac:boot :driver :null :overrides (list :compile-jobs bad)) nil)
                 (error (e) e))))
        (true c "~S accepted" bad)
        (when c (true (search ":COMPILE-JOBS" (princ-to-string c))))))
    ;; A dead server's profile is not used.
    (let ((dead (ac::%make-server :profile :live :profile-overrides '(:compile-jobs 5))))
      (setf (ac::server-alive dead) nil)
      (is eq :auto (ac:profile-setting :compile-jobs dead)))))

;;; The expression language: let, comparisons, if, min/max and libm functions
;;; (the bit-exact checks through the harness are in measure-tests.lisp).

(define-test let-makes-no-nodes
  (ac:defsynth let-ir ((x 2))
    (out 0 (let ((a (* x 3)) (b 5)) (+ a b))))
  (ac:defsynth let-ir-plain ((x 2))
    (out 0 (+ (* x 3) 5)))
  ;; Same nodes as the expression with the bindings substituted.
  (is equal (ac:synthdef-ir 'let-ir-plain) (ac:synthdef-ir 'let-ir)))

(define-test let-scoping
  ;; A let variable shadows a parameter, in its body only.
  (ac:defsynth shadow ((x 2))
    (out 0 (list (let ((x 5)) x) x)))
  (let ((ir (ac:synthdef-ir 'shadow)))
    (is equal '(:const 5d0) (rest (nth (fourth (first (ir-ops ir :out))) ir)))
    (is = 0 (fifth (first (ir-ops ir :out)))))
  ;; let: the values see the outer names; let*: each binding sees the earlier ones.
  (ac:defsynth let-parallel ((a 2)) (out 0 (let ((a 1) (b a)) b)))
  (ac:defsynth let-sequential ((a 2)) (out 0 (let* ((a 1) (b a)) b)))
  (let ((p (ac:synthdef-ir 'let-parallel)) (s (ac:synthdef-ir 'let-sequential)))
    (is eq :param (second (nth (fourth (first (ir-ops p :out))) p)))
    (is equal '(:const 1d0) (rest (nth (fourth (first (ir-ops s :out))) s))))
  ;; Several body forms: the value of the last.
  (ac:defsynth let-body ((a 2)) (out 0 (let ((b 3)) a b)))
  (let ((ir (ac:synthdef-ir 'let-body)))
    (is equal '(:const 3d0) (rest (nth (fourth (first (ir-ops ir :out))) ir))))
  ;; Unbound names name themselves; a binding's scope ends with its let.
  (let ((c (handler-case (progn (ac:defsynth unbound () (out 0 (let ((a 1)) (+ a zzz)))) nil)
             (ac:synth-compile-error (e) e))))
    (true c)
    (true (search "ZZZ" (string-upcase (ac:synth-compile-error-message c)))))
  (fail (ac:defsynth leaked () (out 0 (list (let ((a 1)) a) a))) 'ac:synth-compile-error)
  ;; One name twice: an error in let (naming it), allowed in let*, where the
  ;; later binding wins, as in CL.
  (let ((c (handler-case (progn (ac:defsynth twice () (out 0 (let ((dup 1) (dup 2)) dup))) nil)
             (ac:synth-compile-error (e) e))))
    (true c)
    (true (search "DUP" (string-upcase (ac:synth-compile-error-message c)))))
  (ac:defsynth star-twice () (out 0 (let* ((dup 1) (dup (+ dup 1))) dup)))
  (let ((ir (ac:synthdef-ir 'star-twice)))
    (is = 1 (length (ir-ops ir :+)))
    (is eq :+ (second (nth (fourth (first (ir-ops ir :out))) ir))))
  ;; A parameter named pi shadows the constant.
  (ac:defsynth pi-param ((pi 3d0)) (out 0 pi))
  (let ((ir (ac:synthdef-ir 'pi-param)))
    (is eq :param (second (nth (fourth (first (ir-ops ir :out))) ir)))
    (is = 0 (count :const ir :key #'second)))
  (fail (ac:defsynth let-parallel-bad () (out 0 (let ((a 1) (b a)) b))) 'ac:synth-compile-error)
  ;; Malformed lets.
  (fail (ac:defsynth bad-let () (out 0 (let ((a 1))))) 'ac:synth-compile-error)
  (fail (ac:defsynth bad-let () (out 0 (let (a) 1))) 'ac:synth-compile-error)
  (fail (ac:defsynth bad-let () (out 0 (let ((a 1 2)) a))) 'ac:synth-compile-error)
  (fail (ac:defsynth bad-let () (out 0 (let ((:k 1)) 1))) 'ac:synth-compile-error)
  (fail (ac:defsynth bad-let () (out 0 (let a 1))) 'ac:synth-compile-error))

(define-test expression-operators-ir
  (ac:defsynth ops ((x 0.5d0) (y 2d0))
    (out 0 (list (min x y) (max x y) (abs x) (floor x) (sqrt x) (sin x) (cos x) (tan x)
                 (exp x) (log x) (< x y) (<= x y) (> x y) (>= x y) (= x y) (/= x y)
                 (if x y 1d0) pi (sample-rate))))
  (let ((ir (ac:synthdef-ir 'ops)))
    (dolist (op '(:min :max :abs :floor :sqrt :sin :cos :tan :exp :log :< :<= :> :>= := :/= :if
                  :sample-rate))
      (is = 1 (length (ir-ops ir op)) "~S" op))
    (is equal '(0 1) (cddr (first (ir-ops ir :min))))
    (is equal '(0) (cddr (first (ir-ops ir :floor))))
    (is equal '(0 1) (subseq (cddr (first (ir-ops ir :if))) 0 2))
    (is equal '(:const 1d0) (rest (nth (fifth (first (ir-ops ir :if))) ir)))
    (true (find (list :const pi) ir :key #'rest :test #'equal))
    ;; Nothing is folded: constants stay operands.
    (ac:defsynth ops-consts () (out 0 (list (sin 1d0) (min 1d0 2d0) (< 1d0 2d0) (if 1d0 2d0 3d0))))
    (let ((ir (ac:synthdef-ir 'ops-consts)))
      (is = 1 (length (ir-ops ir :sin)))
      (is = 1 (length (ir-ops ir :min)))
      (is = 1 (length (ir-ops ir :<)))
      (is = 1 (length (ir-ops ir :if)))))
  ;; Argument counts.
  (fail (ac:defsynth bad () (out 0 (min 1))) 'ac:synth-compile-error)
  (fail (ac:defsynth bad () (out 0 (max 1 2 3))) 'ac:synth-compile-error)
  (fail (ac:defsynth bad () (out 0 (sin))) 'ac:synth-compile-error)
  (fail (ac:defsynth bad () (out 0 (floor 1 2))) 'ac:synth-compile-error)
  (fail (ac:defsynth bad () (out 0 (< 1))) 'ac:synth-compile-error)
  (fail (ac:defsynth bad () (out 0 (if 1 2))) 'ac:synth-compile-error)
  (fail (ac:defsynth bad () (out 0 (sample-rate 1))) 'ac:synth-compile-error)
  ;; The new operators are reserved names.
  (dolist (name '(let let* min max abs floor sqrt sin cos tan exp log < <= > >= = /= if pi
                  sample-rate))
    (fail (ac::register-ugen name '() '(1d0))
        'error)))

;;; Three-phase init (Task 8): LOAD builds the initial state image, PREPARE
;;; and RESET copy it, START updates only what its arguments change.

(defun proc-body-lines (source name)
  "The non-empty lines of the body of proc NAME in SOURCE, without the
declaration line."
  (let ((text (proc-text source name)))
    (remove "" (rest (uiop:split-string (subseq text (1+ (position #\{ text)))
                                        :separator '(#\Newline)))
            :test #'string=
            :key (lambda (line) (string-trim '(#\Space #\Tab) line)))))

(define-test prepare-is-a-copy
  (define-test-tone)
  (let ((source (emitted-source 'test-tone)))
    (dolist (name '("prepare" "reset"))
      (let ((lines (proc-body-lines source name)))
        (is = 1 (length lines) "~A: ~S" name lines)
        (true (search ".image" (first lines)) "~A does not copy the image: ~S" name lines)
        (is = 1 (count-of " = " (first lines)))
        (is = 0 (count-of "update(" (first lines)) "~A calls update" name)
        (is = 0 (count-of "m_" (first lines)) "~A calls libm" name)))
    ;; LOAD builds the image with UPDATE for every parameter; START never
    ;; writes the defaults and updates only changed parameters.
    (true (search "update(&sh.image, sh, -1)" (proc-text source "load")))
    (is = 0 (count-of "-1)" (proc-text source "start")))))

(define-test load-constants-are-opaque
  ;; LOAD reads constants and parameter defaults through opaque(), so LLVM
  ;; cannot fold init values (libm calls on constants) at compile time.
  (ac:defsynth opaque-probe ((a 1d0)) (out 0 (+ a (cos 0.5d0))))
  (let ((load (proc-text (emitted-source 'opaque-probe) "load")))
    (true (search "n1 := opaque(c1)" load) "~A" load)
    (true (search "opaque(params[i].default_value)" load) "~A" load)
    (true (search "m_cos(" load))))

(define-test loop-ir-layout
  ;; The state and Shared layout comes from the loop IR, in one place.
  (define-test-tone)
  (let* ((ir (ac:synthdef-ir 'test-tone))
         (lir (ac::lower-to-loop-ir ir))
         (classes (ac::node-rate-classes ir))
         ;; The saw's phase, then the lpf's ic1 and ic2.
         (vars (mapcar #'first (ir-ops ir :fb-var)))
         (tan (first (first (ir-ops ir :tan)))))
    (is = 3 (length vars))
    (is equal (mapcar (lambda (id) (format nil "n~D_prev" id)) vars)
        (ac::loop-ir-node-state-fields lir))
    ;; The cutoff and q are parameters: the coefficients are block values,
    ;; in the state (in UPDATE order).
    (is equal (loop for (nil id) in (ac::loop-ir-update-steps lir) collect (format nil "n~D" id))
        (ac::loop-ir-block-value-fields lir))
    (true (member (format nil "n~D" tan) (ac::loop-ir-block-value-fields lir) :test #'string=))
    (is eq :block (aref classes tan))
    (is equal (append (ac::loop-ir-node-state-fields lir) (ac::loop-ir-block-value-fields lir))
        (ac::loop-ir-state-fields lir))
    ;; Each state variable starts at its init, the constant 0, in the image.
    (let ((zero (fourth (nth (first vars) ir))))
      (is equal '(:const 0d0) (rest (nth zero ir)))
      (is equal (mapcar (lambda (id) (list (format nil "n~D_prev" id) zero 0)) vars)
          (ac::loop-ir-state-initial-values lir)))))

(defun define-two-group-probe ()
  ;; 0.5 is a single float here; keep the log quiet.
  (handler-bind ((ac:single-float-literal #'muffle-warning))
    (ac:defsynth two-group-probe ((a 100) (b 200))
      (out 0 (lpf (saw (* a 2)) (+ (* a 3) b) 0.5)))))

(define-test update-groups-ordered-by-dependencies
  ;; (* a 2) and (* a 3) depend on {a}; the cutoff and the lpf's coefficients
  ;; on {a, b}, and read (* a 3): the {a} group must come first.
  (define-two-group-probe)
  (let* ((ir (ac:synthdef-ir 'two-group-probe))
         (lir (ac::lower-to-loop-ir ir))
         (update (ac::loop-ir-update lir)))
    (is equal '((0) (0 1)) (mapcar #'first update))
    ;; {a}: (* a 2), the saw's (/ (* a 2) sr), and (* a 3), in IR order.
    (let* ((a*2 (find-if (lambda (n) (and (eq :* (second n)) (eql 0 (third n))
                                          (equal '(:const 2d0) (rest (nth (fourth n) ir)))))
                         ir))
           (a*3 (find-if (lambda (n) (and (eq :* (second n)) (eql 0 (third n))
                                          (equal '(:const 3d0) (rest (nth (fourth n) ir)))))
                         ir))
           (step (find-if (lambda (n) (and (eq :/ (second n)) (eql (first a*2) (third n)))) ir)))
      (true (and a*2 a*3 step))
      (is equal (list (list :value (first a*2)) (list :value (first step)) (list :value (first a*3)))
          (second (first update)))
      ;; {a, b}: the cutoff (+ (* a 3) b) first, then the lpf's coefficients
      ;; (its tan among them).
      (is equal (list :value (first (find (list :+ (first a*3) 1) ir :key #'rest :test #'equal)))
          (first (second (second update)))))
    (true (member (list :value (first (first (ir-ops ir :tan)))) (second (second update)) :test #'equal))
    (true (every (lambda (step) (equal '(0 1) (sort (copy-list (aref (ac::node-param-deps ir) (second step))) #'<)))
                 (second (second update))))
    ;; Emitted in that order.
    (let ((text (proc-text (emitted-source 'two-group-probe) "update")))
      (true (< (search "changed == 0 {" text) (search "changed == 0 || changed == 1 {" text))))))

;;; Multichannel expansion (Task 9): an expanded operation is one node of
;;; width N, and an expanded ugen call its template inlined once, N wide (the
;;; bit-exact checks through the harness are in measure-tests.lisp).

(defun node-width (ir id)
  (ac::value-type-width (aref (ac::ir-value-types ir) id)))

(defun svf-freq (ir tan)
  "The freq operand of the inlined SVF whose g is the :tan node TAN:
tan((pi * min(freq, 0.49 sr)) / sr)."
  (let* ((div (nth (third tan) ir))
         (mul (nth (third div) ir))
         (min (nth (fourth mul) ir)))
    (third min)))

(define-test multichannel-expansion-ir
  (ac:defsynth expand-ugen-ir () (out 0 (lpf (saw 100) (list 500 1000 2000) 0.7d0)))
  (let* ((ir (ac:synthdef-ir 'expand-ugen-ir))
         (tans (ir-ops ir :tan))
         (vars (ir-ops ir :fb-var))
         (packs (ir-ops ir :pack))
         (out (first (ir-ops ir :out))))
    ;; The lpf is inlined once, three channels wide: one tan, ic1 and ic2
    ;; three wide; the saw (one channel) has one phase.
    (is = 1 (length tans) "an expanded call is inlined once")
    (is = 3 (node-width ir (first (first tans))))
    (is equal '(1 3 3) (mapcar (lambda (n) (node-width ir (first n))) vars))
    ;; freq is a :pack of the three constants; in and q are width 1.
    (is = 1 (length packs))
    (is equal (first (first packs)) (svf-freq ir (first tans)))
    (is equal '(500d0 1000d0 2000d0) (mapcar (lambda (i) (third (nth i ir))) (cddr (first packs))))
    (is = 1 (length (cdddr out)))
    (is = 3 (node-width ir (fourth out)))
    (is = 3 (ac:synthdef-num-outputs 'expand-ugen-ir))
    ;; Every type's layout is reserved: NIL.
    (true (every (lambda (type) (null (ac::value-type-layout type)))
                 (remove nil (ac::ir-value-types ir)))))
  ;; Arithmetic expands the same way: one width-2 node.
  (ac:defsynth expand-list-ir () (out 0 (* (list 1 2) (sin-osc 440))))
  (let* ((ir (ac:synthdef-ir 'expand-list-ir))
         (product (nth (fourth (first (ir-ops ir :out))) ir)))
    (is eq :* (second product))
    (is eq :pack (second (nth (third product) ir)))
    (is = 2 (node-width ir (first product)))
    ;; The other products are the sin-osc's own, one channel.
    (is equal '(1) (remove-duplicates (mapcar (lambda (n) (node-width ir (first n)))
                                              (remove product (ir-ops ir :*)))))
    (is = 2 (ac:synthdef-num-outputs 'expand-list-ir)))
  ;; Lists of different lengths wrap the shorter: (x y) is repacked as (x y x).
  (ac:defsynth expand-wraps-ir ((a 1) (b 2) (c 3) (x 4) (y 5))
    (out 0 (+ (list a b c) (list x y))))
  (let* ((ir (ac:synthdef-ir 'expand-wraps-ir))
         (sum (first (ir-ops ir :+))))
    (is = 1 (length (ir-ops ir :+)))
    (is = 3 (node-width ir (first sum)))
    (is equal '(:pack 0 1 2) (rest (nth (third sum) ir)))
    (is equal '(:pack 3 4 3) (rest (nth (fourth sum) ir))))
  ;; Nested lists expand recursively: (* (list 1 (list 2 3)) 10) is (10 (20 30)),
  ;; one width-1 and one width-2 product; CHAN picks an element.
  (ac:defsynth expand-nested-ir ()
    (out 0 (chan (* (list 1 (list 2 3)) 10) 0))
    (out 1 (chan (* (list 1 (list 2 3)) 10) 1)))
  (let ((ir (ac:synthdef-ir 'expand-nested-ir)))
    (is equal '(1 2) (mapcar (lambda (n) (node-width ir (first n))) (ir-ops ir :*)))
    (is = 3 (ac:synthdef-num-outputs 'expand-nested-ir)))
  ;; An (OUT bus (LIST ...)) of width-1 signals writes them as before: no
  ;; :pack node; (LIST a) is a itself.
  (ac:defsynth out-list-ir ((a 1) (b 2)) (out 0 (list a b (list a))))
  (let ((ir (ac:synthdef-ir 'out-list-ir)))
    (is equal '(0 1 0) (cdddr (first (ir-ops ir :out))))
    (is = 0 (length (ir-ops ir :pack))))
  ;; CHAN of a flat value is one channel; MIX sums the channels left to right.
  (ac:defsynth mix-ir () (out 0 (mix (sin-osc (list 100 200 300)))))
  (let* ((ir (ac:synthdef-ir 'mix-ir))
         (outer (nth (fourth (first (ir-ops ir :out))) ir))
         (inner (nth (third outer) ir))
         (chans (ir-ops ir :chan))
         (sine (third (first chans))))
    (is = 1 (ac:synthdef-num-outputs 'mix-ir))
    ;; The sin-osc is one three-channel value; mix sums its channels left to
    ;; right: (c0 + c1) + c2.
    (is = 3 (node-width ir sine))
    (is equal '(0 1 2) (mapcar #'fourth chans))
    (true (every (lambda (c) (eql sine (third c))) chans))
    (is equal (list :+ (first (first chans)) (first (second chans))) (rest inner))
    (is equal (list :+ (first inner) (first (third chans))) (rest outer)))
  ;; A flat argument wider than 1 expands element by element beside a nested
  ;; one: (+ (list 1 2 3) (list 10 (list 20 30))) is (11 (22 32) 13).
  (ac:defsynth expand-flat-and-nested-ir ()
    (out 0 (chan (+ (list 1 2 3) (list 10 (list 20 30))) 0))
    (out 1 (chan (+ (list 1 2 3) (list 10 (list 20 30))) 1))
    (out 3 (chan (+ (list 1 2 3) (list 10 (list 20 30))) 2)))
  (let* ((ir (ac:synthdef-ir 'expand-flat-and-nested-ir))
         (sums (ir-ops ir :+)))
    (flet ((value-of (id) (third (nth id ir))))
      (is equal '(1 2 1) (mapcar (lambda (n) (node-width ir (first n))) sums))
      (is equal '((1d0 10d0) (3d0 10d0))
          (mapcar (lambda (n) (mapcar #'value-of (cddr n))) (remove 2 sums :key (lambda (n) (node-width ir (first n))))))
      (let ((wide (find 2 sums :key (lambda (n) (node-width ir (first n))))))
        (is equal 2d0 (value-of (third wide)))
        (is equal '(20d0 30d0) (mapcar #'value-of (cddr (nth (fourth wide) ir))))))
    (is = 4 (ac:synthdef-num-outputs 'expand-flat-and-nested-ir)))
  ;; The same for ugens: (lpf in (list 500 1000) (list 0.5 (list 0.7 0.9))) is
  ;; (lpf(500, 0.5) (lpf(1000, 0.7) lpf(1000, 0.9))): two inlined lpfs, one
  ;; and two channels wide. The second's g, from its one freq, is one
  ;; channel; its state (ic1, ic2) two.
  (ac:defsynth expand-flat-and-nested-lpf ()
    (out 0 (chan (lpf (saw 100) (list 500 1000) (list 0.5d0 (list 0.7d0 0.9d0))) 0))
    (out 1 (chan (lpf (saw 100) (list 500 1000) (list 0.5d0 (list 0.7d0 0.9d0))) 1)))
  (let* ((ir (ac:synthdef-ir 'expand-flat-and-nested-lpf))
         (tans (ir-ops ir :tan)))
    (is equal '(1 1) (mapcar (lambda (n) (node-width ir (first n))) tans))
    (is equal '(500d0 1000d0) (mapcar (lambda (n) (third (nth (svf-freq ir n) ir))) tans))
    ;; The saw's phase, the first lpf's ic1 and ic2, the second's.
    (is equal '(1 1 1 2 2) (mapcar (lambda (n) (node-width ir (first n))) (ir-ops ir :fb-var)))
    (is = 3 (ac:synthdef-num-outputs 'expand-flat-and-nested-lpf)))
  ;; SPLAY is width 2 whatever the width of its input.
  (dolist (n '(1 2 5))
    (eval `(ac:defsynth splay-ir () (out 0 (splay (sin-osc (list ,@(loop for i below n collect (* 100 (1+ i)))))))))
    (is = 2 (ac:synthdef-num-outputs 'splay-ir) "splay of ~D channels" n)))

(defun compile-error-of (thunk)
  (handler-case (progn (funcall thunk) nil)
    (ac:synth-compile-error (e) e)))

(define-test chan-out-of-range
  (let ((c (compile-error-of (lambda () (ac:defsynth bad-chan () (out 0 (chan (list 1 2) 2)))))))
    (true c "no synth-compile-error")
    (when c
      (is equal '(chan (list 1 2) 2) (ac:synth-compile-error-form c))
      (true (search "(CHAN (LIST 1 2) 2)" (princ-to-string c)) "~A" c)))
  (let ((c (compile-error-of (lambda () (ac:defsynth bad-chan () (out 0 (chan (* (list 1 (list 2 3)) 10) 2)))))))
    (true c "no synth-compile-error for a nested value")
    (when c (is equal '(chan (* (list 1 (list 2 3)) 10) 2) (ac:synth-compile-error-form c))))
  ;; The index must be a literal non-negative integer.
  (fail (ac:defsynth bad-chan ((i 0)) (out 0 (chan (list 1 2) i))) 'ac:synth-compile-error)
  (fail (ac:defsynth bad-chan () (out 0 (chan (list 1 2) -1))) 'ac:synth-compile-error)
  (fail (ac:defsynth bad-chan () (out 0 (chan (list 1 2)))) 'ac:synth-compile-error))

(define-test out-of-nested-value
  (let ((c (compile-error-of (lambda () (ac:defsynth bad-out () (out 0 (* (list 1 (list 2 3)) 10)))))))
    (true c "no synth-compile-error")
    (when c
      (is equal '(out 0 (* (list 1 (list 2 3)) 10)) (ac:synth-compile-error-form c))
      (true (search "CHAN" (ac:synth-compile-error-message c)) "~S does not suggest CHAN"
            (ac:synth-compile-error-message c))))
  ;; (OUT bus (LIST ...)) follows the same rule.
  (let ((c (compile-error-of (lambda () (ac:defsynth bad-out () (out 0 (list 1 (sin-osc (list 2 3)))))))))
    (true c "no synth-compile-error for (OUT bus (LIST ...))")
    (when c (true (search "CHAN" (ac:synth-compile-error-message c)))))
  ;; MIX, SPLAY and LIST are checked too.
  (fail (ac:defsynth bad-mix () (out 0 (mix))) 'ac:synth-compile-error)
  (fail (ac:defsynth bad-mix () (out 0 (mix 1 2))) 'ac:synth-compile-error)
  (fail (ac:defsynth bad-splay () (out 0 (splay (list 1 2) :width 3))) 'ac:synth-compile-error)
  (fail (ac:defsynth bad-splay () (out 0 (splay (list 1 2) :level-comp 1))) 'ac:synth-compile-error)
  (fail (ac:defsynth bad-splay () (out 0 (splay (list 1 2) :level))) 'ac:synth-compile-error)
  ;; SPLAY takes a flat value, and one-channel options.
  (fail (ac:defsynth bad-splay () (out 0 (splay (list 1 (list 2 3))))) 'ac:synth-compile-error)
  (fail (ac:defsynth bad-splay () (out 0 (splay (list 1 2) :spread (list 1 2)))) 'ac:synth-compile-error)
  ;; An option given twice is an error naming it.
  (let ((c (compile-error-of (lambda () (ac:defsynth bad-splay () (out 0 (splay (list 1 2) :level 1 :level 2)))))))
    (true c "no synth-compile-error for a repeated option")
    (when c (true (search ":LEVEL" (ac:synth-compile-error-message c)) "~S"
                  (ac:synth-compile-error-message c))))
  (fail (ac:defsynth bad-list () (out 0 (list))) 'ac:synth-compile-error)
  (dolist (name '(chan mix splay))
    (fail (ac::register-ugen name '() '(1d0))
        'error)))

;;; A ugen input declared :expand nil receives the whole value.

(defun register-sum-all ()
  "Defines the scratch ugen SUM-ALL: the sum of the channels of its one
non-expanding input, left to right."
  (eval '(ac:defugen sum-all ((xs :expand nil))
          :reference (lambda (sr) (declare (ignore sr))
                       (lambda (inputs) (reduce #'+ (first inputs))))
          (mix xs))))

(define-test expand-nil-input-ir
  (unwind-protect
       (progn
         (register-sum-all)
         (eval '(ac:defsynth sum-all-ir ((a 1) (b 2) (c 3)) (out 0 (sum-all (list a b c)))))
         (let* ((ir (ac:synthdef-ir 'sum-all-ir))
                (out (first (ir-ops ir :out)))
                (sum (nth (fourth out) ir)))
           ;; One channel: (a + b) + c, left to right.
           (is = 1 (node-width ir (first sum)))
           (is = 1 (ac:synthdef-num-outputs 'sum-all-ir))
           (is equal (list :+ (third sum) 2) (rest sum))
           (is equal '(:+ 0 1) (rest (nth (third sum) ir)))
           (is = 2 (length (ir-ops ir :+)))
           ;; The template for a three-channel argument is its own, cached.
           (is = 2 (hash-table-count (ac::ugen-templates (ac::find-ugen 'sum-all)))))
         ;; Its value cannot be nested.
         (fail (eval '(ac:defsynth sum-all-nested () (out 0 (sum-all (list 1 (list 2 3))))))
             'ac:synth-compile-error))
    (remhash "SUM-ALL" ac::*ugens*)))

;;; Per-sample regions (spec, compiler stage 4): z1, fb, and the regions the
;;; :sample nodes form.

(defun region-kinds (name)
  (mapcar (lambda (r) (getf r :kind)) (ac:synthdef-regions name)))

(define-test regions
  ;; Two independent chains: the lpf one (stateful) and arithmetic on an
  ;; input (stateless). 0.7 and 0.5 are single floats here: quiet.
  (handler-bind ((ac:single-float-literal #'muffle-warning))
    (ac::define-synthdef 'regions-two '()
                         '((out 0 (list (lpf (saw 100) 1000 0.7) (* (%input 0) 0.5))))
                         :internal t)
    (ac::define-synthdef 'regions-joined '()
                         '((out 0 (+ (lpf (saw 100) 1000 0.7) (* (%input 0) 0.5))))
                         :internal t))
  (let* ((ir (ac:synthdef-ir 'regions-two))
         (regions (ac:synthdef-regions 'regions-two))
         (classes (ac::node-rate-classes ir))
         (input (first (first (ir-ops ir :input))))
         (scaled (first (find-if (lambda (n) (and (eq :* (second n)) (eql input (third n)))) ir))))
    (is = 2 (length regions))
    (is equal '(:per-sample :vector) (sort (region-kinds 'regions-two) #'string<))
    (let ((per-sample (find :per-sample regions :key (lambda (r) (getf r :kind))))
          (vector (find :vector regions :key (lambda (r) (getf r :kind)))))
      ;; The inlined saw and lpf: every :sample node but the input and its product.
      (is equal (loop for node in ir
                      when (and (eq :sample (aref classes (first node)))
                                (not (member (first node) (list input scaled))))
                        collect (first node))
          (getf per-sample :nodes))
      (is = 3 (count-if (lambda (id) (eq :fb-var (second (nth id ir)))) (getf per-sample :nodes)))
      (is equal (list input scaled) (getf vector :nodes))
      (is = 1 (getf per-sample :width))
      (is = 1 (getf vector :width))))
  ;; Joined by +: one region, per-sample (it holds the lpf).
  (let* ((ir (ac:synthdef-ir 'regions-joined))
         (regions (ac:synthdef-regions 'regions-joined)))
    (is = 1 (length regions))
    (is eq :per-sample (getf (first regions) :kind))
    (is equal (loop for node in ir
                    when (eq :sample (aref (ac::node-rate-classes ir) (first node))) collect (first node))
        (getf (first regions) :nodes)))
  ;; z1 and fb make their region per-sample; a :pack joins its operands to
  ;; its reader; the width is the widest node's.
  (ac::define-synthdef 'regions-z1 '()
                       '((out 0 (* (list (%input 0) (%input 1)) (z1 (%input 0)))))
                       :internal t)
  (let ((regions (ac:synthdef-regions 'regions-z1)))
    (is = 1 (length regions))
    (is eq :per-sample (getf (first regions) :kind))
    (is = 2 (getf (first regions) :width)))
  (ac::define-synthdef 'regions-fb '() '((out 0 (fb (y) (+ (%input 0) (* 0.5d0 y))))) :internal t)
  (is equal '(:per-sample) (region-kinds 'regions-fb))
  ;; Constants, init and block values are inputs to a region, not in it.
  (ac::define-synthdef 'regions-inputs '((g 1d0))
                       '((out 0 (* (+ (%input 0) (sin 2d0)) g)))
                       :internal t)
  (let ((regions (ac:synthdef-regions 'regions-inputs))
        (ir (ac:synthdef-ir 'regions-inputs)))
    (is equal '(:vector) (region-kinds 'regions-inputs))
    (is equal (loop for node in ir
                    when (or (eq (second node) :input)
                             (eq :sample (aref (ac::node-rate-classes ir) (first node))))
                      collect (first node))
        (getf (first regions) :nodes))
    (is = 3 (length (getf (first regions) :nodes))))
  ;; No :sample node, no region.
  (ac:defsynth regions-none ((g 1d0)) (out 0 (* g 2d0)))
  (is equal '() (ac:synthdef-regions 'regions-none)))

(define-test z1-and-fb-ir
  (ac::define-synthdef 'z1-ir '() '((out 0 (z1 (list (%input 0) (%input 1))))) :internal t)
  (let* ((ir (ac:synthdef-ir 'z1-ir))
         (z1 (first (ir-ops ir :z1))))
    (is = 1 (length (ir-ops ir :z1)))
    (is = 2 (node-width ir (first z1)))
    (is eq :sample (aref (ac::node-rate-classes ir) (first z1))))
  ;; fb's variable takes the width of the body's value.
  (ac::define-synthdef 'fb-ir '()
                       '((out 0 (fb (y) (+ (* 0.1d0 (list (%input 0) (%input 1))) (* 0.9d0 y)))))
                       :internal t)
  (let* ((ir (ac:synthdef-ir 'fb-ir))
         (fb (first (ir-ops ir :fb))))
    (is = 1 (length (ir-ops ir :fb)))
    (is = 2 (node-width ir (first fb)))
    (is = 2 (node-width ir (third fb)))
    (is = 2 (ac:synthdef-num-outputs 'fb-ir)))
  ;; A body that picks a channel of its variable (cross-coupled feedback).
  (ac::define-synthdef 'fb-cross '()
                       '((out 0 (fb (y) (list (+ (%input 0) (* 0.5d0 (chan y 1)))
                                              (+ (%input 1) (* 0.5d0 (chan y 0)))))))
                       :internal t)
  (is = 2 (node-width (ac:synthdef-ir 'fb-cross)
                      (first (first (ir-ops (ac:synthdef-ir 'fb-cross) :fb)))))
  ;; Two fb forms with the same body are two feedback loops, not one.
  (ac::define-synthdef 'fb-two '()
                       '((out 0 (list (fb (y) (+ (%input 0) (* 0.5d0 y)))
                                      (fb (y) (+ (%input 0) (* 0.5d0 y))))))
                       :internal t)
  (is = 2 (length (ir-ops (ac:synthdef-ir 'fb-two) :fb))))

(define-test fb-variable-scope
  ;; An fb variable used outside its form is a compile error.
  (let ((c (compile-error-of (lambda ()
                               (ac:defsynth fb-outside ()
                                 (out 0 (+ (fb (y) (* 0.5d0 y)) y)))))))
    (true c "no synth-compile-error")
    (when c (is eq 'y (ac:synth-compile-error-form c))))
  (fail (ac:defsynth fb-bad () (out 0 (fb y (* 0.5d0 y)))) 'ac:synth-compile-error)
  (fail (ac:defsynth fb-bad () (out 0 (fb (y z) (* 0.5d0 y)))) 'ac:synth-compile-error)
  (fail (ac:defsynth fb-bad () (out 0 (fb (y)))) 'ac:synth-compile-error)
  (fail (ac:defsynth fb-bad () (out 0 (fb (:y) 1d0))) 'ac:synth-compile-error)
  (fail (ac:defsynth fb-bad () (out 0 (fb (y) (list 1d0 (list 2d0 3d0))))) 'ac:synth-compile-error)
  ;; No width of Y up to 64 fits: an error about FB's width, not CHAN's.
  (let ((c (compile-error-of (lambda () (ac:defsynth fb-too-wide () (out 0 (fb (y) (chan y 70))))))))
    (true c "no synth-compile-error")
    (when c
      (true (search "FB found no width" (ac:synth-compile-error-message c)) "~A"
            (ac:synth-compile-error-message c))))
  ;; An error in the body that Y's width does not change is reported as it is.
  (let ((c (compile-error-of (lambda () (ac:defsynth fb-unbound () (out 0 (fb (y) (+ y zz))))))))
    (true c "no synth-compile-error")
    (when c (is eq 'zz (ac:synth-compile-error-form c))))
  (fail (ac:defsynth z1-bad () (out 0 (z1))) 'ac:synth-compile-error)
  (fail (ac:defsynth z1-bad () (out 0 (z1 1d0 2d0))) 'ac:synth-compile-error)
  (dolist (name '(z1 fb))
    (fail (ac::register-ugen name '() '(1d0))
        'error)))

(define-test vectorize-is-part-of-the-hash
  (ac::define-synthdef 'vector-hash '() '((out 0 (* (%input 0) 2d0))) :internal t)
  (let ((on (let ((ac:*vectorize-across-time* t)) (ac:synthdef-hash 'vector-hash 64)))
        (off (let ((ac:*vectorize-across-time* nil)) (ac:synthdef-hash 'vector-hash 64))))
    (isnt equal on off))
  ;; The emitted segment: a loop over four samples at a time, of f64x4
  ;; (#simd[4]f64) values, only when vectorising.
  (flet ((segment (vectorize)
           (let ((ac:*vectorize-across-time* vectorize))
             (proc-text (emitted-source 'vector-hash) "segment"))))
    (true (search "f64x4 :: #simd[4]f64" (emitted-source 'vector-hash)))
    (true (search "i += 4" (segment t)))
    (true (search "f64x4" (segment t)))
    (false (search "i += 4" (segment nil)))
    (false (search "f64x4" (segment nil)))))

(define-test simd-is-part-of-the-hash
  ;; :simd (Task 12) is a build option: part of the hash, so the SIMD and
  ;; the scalar build are cached apart. *SIMD* is its default.
  (ac::define-synthdef 'simd-hash '() '((out 0 (z1 (list (%input 0) (%input 1))))) :internal t)
  (is eq t ac:*simd*)
  (let ((on (let ((ac:*simd* t)) (ac:synthdef-hash 'simd-hash 64)))
        (off (let ((ac:*simd* nil)) (ac:synthdef-hash 'simd-hash 64))))
    (isnt equal on off)
    (with-scratch-synthdef-cache (cache)
      (multiple-value-bind (path-on hash-on) (ac:build-synthdef 'simd-hash :block-size 64)
        (multiple-value-bind (path-off hash-off) (ac:build-synthdef 'simd-hash :block-size 64 :simd nil)
          (is equal on hash-on)
          (is equal off hash-off)
          (isnt equal (namestring path-on) (namestring path-off))))))
  ;; The width-2 per-sample region is one #simd[2]f64 vector per value with
  ;; :simd t, and scalar code per channel with :simd nil (which also emits
  ;; :vector regions as scalar loops).
  (flet ((segment (simd)
           (let ((ac:*simd* simd))
             (proc-text (emitted-source 'simd-hash) "segment"))))
    (true (search "f64x2" (segment t)))
    (false (search "f64x" (segment nil))))
  (ac::define-synthdef 'simd-hash-vector '() '((out 0 (* (%input 0) 2d0))) :internal t)
  ;; With :simd nil, *VECTORIZE-ACROSS-TIME* changes no code, nor the hash.
  (let ((ac:*simd* nil))
    (is equal
        (let ((ac:*vectorize-across-time* t)) (ac:synthdef-hash 'simd-hash-vector 64))
        (let ((ac:*vectorize-across-time* nil)) (ac:synthdef-hash 'simd-hash-vector 64))))
  (let ((ac:*simd* nil))
    (false (search "f64x4" (proc-text (emitted-source 'simd-hash-vector) "segment")))))

;;; DEFUGEN (Task 11): ugens written in the language, compiled once into an
;;; IR template and inlined at each call (the bit-exact checks through the
;;; harness are in measure-tests.lisp). Scratch ugens are removed after each
;;; test, so the contract tests never see them.

(defmacro with-scratch-ugens ((&rest names) &body body)
  `(unwind-protect (progn ,@body)
     (dolist (name ',names) (remhash (symbol-name name) ac::*ugens*))))

(defun define-dc-block ()
  "DC-BLOCK: y = (x - x[n-1]) + 0.995 y[n-1]."
  (eval '(ac:defugen dc-block ((x))
          :description "Test only: a DC blocker."
          (fb (y) (+ (- x (z1 x)) (* 0.995d0 y))))))

(defun define-leaky ()
  "LEAKY, y = x + g y[n-1], and DC-LEAKY, LEAKY of DC-BLOCK with g 0.25."
  (eval '(ac:defugen leaky ((x) (g :default 0.5d0)) (fb (y) (+ x (* g y)))))
  (eval '(ac:defugen dc-leaky ((x)) (leaky (dc-block x) :g 0.25d0))))

(defun define-state-probe ()
  "STATE-PROBE: three state variables, a starting at the constant 0.25, b at
1 / sr and c at sin(0.5) (init-rate), each output, then increased by STEP."
  (eval '(ac:defugen state-probe ((step :default 1d0))
          (state (a 0.25d0) (b (/ 1d0 (sample-rate))) (c (sin 0.5d0)))
          (let ((value (list a b c)))
            (setf a (+ a step) b (+ b step))
            (setf c (+ c step))
            value))))

(define-test defugen-keywords-defaults
  ;; (lpf x :q 2) is (lpf x 1000 2): freq takes its default. Same IR, so the
  ;; same code; inputs by keyword in any order.
  (ac::define-synthdef 'kw-a '() '((out 0 (lpf (%input 0) :q 2))) :internal t)
  (ac::define-synthdef 'kw-b '() '((out 0 (lpf (%input 0) 1000 2))) :internal t)
  (ac::define-synthdef 'kw-c '() '((out 0 (lpf :q 2 :in (%input 0)))) :internal t)
  (is equal (ac:synthdef-ir 'kw-b) (ac:synthdef-ir 'kw-a))
  (is equal (ac:synthdef-ir 'kw-b) (ac:synthdef-ir 'kw-c))
  (is string= (ac:synthdef-hash 'kw-b 64) (ac:synthdef-hash 'kw-a 64))
  ;; Errors name the ugen and the form.
  (flet ((check (body &rest parts)
           (let ((c (compile-error-of
                     (lambda () (ac::define-synthdef 'kw-bad '() `((out 0 ,body)) :internal t)))))
             (true c "~S: no synth-compile-error" body)
             (when c
               (is equal body (ac:synth-compile-error-form c))
               (dolist (part (cons "LPF" parts))
                 (true (search part (ac:synth-compile-error-message c)) "~S: ~S not in ~S"
                       body part (ac:synth-compile-error-message c)))))))
    (check '(lpf :q 2) "in" "required")
    (check '(lpf (%input 0) :cutoff 3) ":CUTOFF")
    (check '(lpf (%input 0) 1000 :freq 3) "freq" "twice")
    (check '(lpf (%input 0) 1 2 3) "at most 3")
    (check '(lpf (%input 0) :q) ":Q" "no value")
    (check '(lpf :q 2 (%input 0)) "keyword"))
  (fail (ac:defsynth kw-bad () (out 0 (lpf :freq 100))) 'ac:synth-compile-error))

(define-test defugen-template-and-calls-ir
  (with-scratch-ugens (dc-block)
    (define-dc-block)
    (let* ((meta (ac:ugen-metadata 'dc-block))
           (nodes (getf (getf meta :template) :nodes)))
      (is equal '(0 :arg 0 1) (first nodes))
      (is = 1 (count :z1 nodes :key #'second))
      (is = 1 (count :fb nodes :key #'second))
      (is equal '() (getf meta :state))
      (is equal "Test only: a DC blocker." (getf meta :description))
      (false (getf meta :reference))
      (is = 1 (getf meta :version)))
    ;; Two calls on different inputs: two inlined copies, each with its state.
    (ac::define-synthdef 'dc-two '() '((out 0 (list (dc-block (%input 0)) (dc-block (%input 1)))))
                         :internal t)
    (let ((ir (ac:synthdef-ir 'dc-two)))
      (is = 2 (length (ir-ops ir :fb)))
      (is = 2 (length (ir-ops ir :fb-var)))
      (is = 2 (length (ir-ops ir :z1)))
      (is = 0 (length (ir-ops ir :arg)) "a template placeholder is left"))
    ;; Two identical calls (the same values) are inlined once.
    (ac::define-synthdef 'dc-same '() '((out 0 (list (dc-block (%input 0)) (dc-block (%input 0)))))
                         :internal t)
    (is = 1 (length (ir-ops (ac:synthdef-ir 'dc-same) :fb)))
    ;; A two-channel argument: one copy, two channels wide, each channel
    ;; with its own state.
    (ac::define-synthdef 'dc-wide '() '((out 0 (dc-block (list (%input 0) (%input 1))))) :internal t)
    (let ((ir (ac:synthdef-ir 'dc-wide)))
      (is = 2 (ac:synthdef-num-outputs 'dc-wide))
      (dolist (op '(:fb :fb-var :z1))
        (is = 1 (length (ir-ops ir op)) "~S" op)
        (is = 2 (node-width ir (first (first (ir-ops ir op)))) "~S width" op)))))

(define-test defugen-nested-ir
  (with-scratch-ugens (dc-block leaky dc-leaky self-call)
    (define-dc-block)
    (define-leaky)
    (ac::define-synthdef 'dc-leaky-ir '() '((out 0 (dc-leaky (%input 0)))) :internal t)
    (let ((ir (ac:synthdef-ir 'dc-leaky-ir)))
      (is = 2 (length (ir-ops ir :fb)) "the two fb loops"))
    ;; The synthdef records the fingerprint of every ugen it inlines, the
    ;; inner ones too; each is the ugen's name, version, inputs and body.
    (let ((fingerprints (ac::%synthdef-ugen-fingerprints (ac::find-synthdef 'dc-leaky-ir))))
      (is equal '("DC-BLOCK" "DC-LEAKY" "LEAKY") (mapcar #'first fingerprints))
      (is equal (list "LEAKY" 1 (ac::canonical-forms
                                 (list :inputs (getf (ac:ugen-metadata 'leaky) :inputs)
                                       :body '((fb (y) (+ x (* g y)))))))
          (third fingerprints)))
    ;; A ugen cannot call itself: not when new (it is not defined yet)...
    (fail (eval '(ac:defugen self-call ((x)) (self-call x))) 'ac:synth-compile-error)
    (false (ac::find-ugen 'self-call))
    ;; ...nor when redefined; the old definition stays.
    (let ((c (handler-case (progn (eval '(ac:defugen leaky ((x)) (leaky x))) nil)
               (ac:synth-compile-error (e) e))))
      (true c "a recursive redefinition compiled")
      (when c (true (search "itself" (ac:synth-compile-error-message c)))))
    (is = 2 (length (getf (ac:ugen-metadata 'leaky) :inputs)))))

(define-test defugen-fingerprint-canonical
  ;; A gensym-named variable (from a macro) and the package a body was read
  ;; in do not change a ugen's fingerprint.
  (with-scratch-ugens (gensym-gain)
    (flet ((define-it ()
             (let ((g (gensym "GAIN")))
               (eval `(ac:defugen gensym-gain ((x)) (let ((,g 0.5d0)) (* ,g x)))))
             (ac::ugen-fingerprint (ac::find-ugen 'gensym-gain))))
      (let ((a (define-it))
            (b (define-it)))
        (is equal a b)
        (is equal '("LET" (((:uninterned 0) 0.5d0)) ("*" (:uninterned 0) "X"))
            (first (getf (third a) :body))))))
  (is equal (ac::canonical-forms (list (intern "X" :acousma) (intern "X" :cl-user)))
      (ac::canonical-forms (list (intern "X" :cl-user) (intern "X" :acousma))))
  ;; Two gensyms are told apart, by order of first appearance.
  (let ((g (gensym)) (h (gensym)))
    (is equal '((:uninterned 0) (:uninterned 1) (:uninterned 0))
        (ac::canonical-forms (list g h g)))))

(define-test defugen-fingerprint-in-hash
  ;; Under :propagate :explicit, so that redefining PROBE-GAIN does not
  ;; compile PROBE-GAIN-SYNTH again (propagation is tested in PROPAGATE-*).
  (unwind-protect
   (with-scratch-ugens (probe-gain)
   (let ((ac:*profile-overrides* '(:propagate :explicit)))
    (eval '(ac:defugen probe-gain ((x)) (* 0.5d0 x)))
    (ac::define-synthdef 'probe-gain-synth '() '((out 0 (probe-gain (%input 0)))) :internal t)
    (let ((ir (ac:synthdef-ir 'probe-gain-synth))
          (a (ac:synthdef-hash 'probe-gain-synth 64)))
      ;; The same body at a new version: the synthdef keeps the fingerprint
      ;; it was compiled with until it is compiled again; then only the
      ;; version differs, not the IR, and the hash changes.
      (eval '(ac:defugen probe-gain ((x)) :version 2 (* 0.5d0 x)))
      (is string= a (ac:synthdef-hash 'probe-gain-synth 64))
      (ac::define-synthdef 'probe-gain-synth '() '((out 0 (probe-gain (%input 0)))) :internal t)
      (is equal ir (ac:synthdef-ir 'probe-gain-synth))
      (let ((b (ac:synthdef-hash 'probe-gain-synth 64)))
        (isnt string= a b)
        ;; A different template changes it too.
        (eval '(ac:defugen probe-gain ((x)) :version 2 (* 0.25d0 x)))
        (ac::define-synthdef 'probe-gain-synth '() '((out 0 (probe-gain (%input 0)))) :internal t)
        (isnt string= b (ac:synthdef-hash 'probe-gain-synth 64))))))
    (remhash 'probe-gain-synth ac::*synthdefs*)))

(define-test defugen-expand-nil-width-errors
  ;; A non-expanding input takes its width from the call: PICK3 needs three
  ;; channels, so it is defined, and a call with two is an error there,
  ;; naming the ugen and the form.
  (with-scratch-ugens (pick3)
    (eval '(ac:defugen pick3 ((xs :expand nil)) (chan xs 2)))
    (true (ac::find-ugen 'pick3))
    ;; No one-channel template; its fingerprint does not need one.
    (false (getf (ac:ugen-metadata 'pick3) :template))
    (is equal (list "PICK3" 1 (list :inputs '(("XS" :range nil :default nil :units nil :expand nil))
                                    :body '(("CHAN" "XS" 2))))
        (ac::ugen-fingerprint (ac::find-ugen 'pick3)))
    (ac::define-synthdef 'pick3-three '() '((out 0 (pick3 (list 1d0 2d0 3d0)))) :internal t)
    (is = 1 (ac:synthdef-num-outputs 'pick3-three))
    (let ((c (handler-case
                 (progn (ac::define-synthdef 'pick3-two '() '((out 0 (pick3 (list 1d0 2d0))))
                                             :internal t)
                        nil)
               (ac:synth-compile-error (e) e))))
      (true c "a two-channel call of PICK3 compiled")
      (when c
        (true (search "PICK3" (princ-to-string c)) "~A" c)
        (true (search "(PICK3 (LIST 1.0d0 2.0d0))" (princ-to-string c)) "~A" c)))))

(define-test defugen-expand-nil-other-errors-at-definition
  ;; Only the errors that come from taking an :expand nil input as one
  ;; channel wait for the call; every other error in such a body is an error
  ;; at definition.
  (with-scratch-ugens (pick3 pick3-of bad-wide)
    (eval '(ac:defugen pick3 ((xs :expand nil)) (chan xs 2)))
    (flet ((fails-at-definition (form &rest parts)
             (let ((c (handler-case (progn (eval form) nil)
                        (ac:synth-compile-error (e) e))))
               (true c "~S was defined" form)
               (when c
                 (dolist (part parts)
                   (true (search part (princ-to-string c)) "~S not in ~A" part c))))))
      ;; A typo after the width-dependent CHAN.
      (fails-at-definition '(ac:defugen bad-wide ((xs :expand nil)) (+ (chan xs 2) undefined-thing))
                           "UNDEFINED-THING")
      ;; A forward reference.
      (fails-at-definition '(ac:defugen bad-wide ((xs :expand nil)) (later-ugen (chan xs 2)))
                           "LATER-UGEN" "defined before")
      (false (ac::find-ugen 'bad-wide))
      ;; A CHAN out of range on a value that does not come from the input.
      (fails-at-definition '(ac:defugen bad-wide ((xs :expand nil)) (+ (chan xs 2) (chan (list 1d0 2d0) 2)))
                           "out of range")
      (false (ac::find-ugen 'bad-wide))
      ;; A broken redefinition keeps the old definition.
      (fails-at-definition '(ac:defugen pick3 ((xs :expand nil)) (no-such-op (chan xs 2)))
                           "NO-SUCH-OP")
      (is equal '((chan xs 2)) (ac::ugen-body (ac::find-ugen 'pick3))))
    ;; PICK3 still works, also inside another ugen's body on that ugen's own
    ;; :expand nil input: defined, and checked at its calls.
    (eval '(ac:defugen pick3-of ((ys :expand nil)) (* 2d0 (pick3 ys))))
    (ac::define-synthdef 'pick3-of-three '() '((out 0 (pick3-of (list 1d0 2d0 3d0)))) :internal t)
    (is = 1 (ac:synthdef-num-outputs 'pick3-of-three))
    (fail (ac::define-synthdef 'pick3-of-two '() '((out 0 (pick3-of (list 1d0 2d0)))) :internal t)
        'ac:synth-compile-error)))

(define-test unread-sample-nodes-left-out
  ;; Channel 1 of a list of two audio inputs: input 0 is never read, so it is
  ;; not in SEGMENT (Odin rejects a local that is never used), nor is a
  ;; state variable whose value reaches no output.
  (ac::define-synthdef 'unread-input '() '((out 0 (chan (list (%input 0) (%input 1)) 1)))
                       :internal t)
  (let* ((ir (ac:synthdef-ir 'unread-input))
         (lir (ac::lower-to-loop-ir ir))
         (inputs (ir-ops ir :input)))
    (is = 2 (length inputs))
    (is equal (list (first (second inputs))) (ac::loop-ir-segment lir)))
  (ac::define-synthdef 'unread-state '()
                       '((out 0 (let ((ramp (fb (y) (+ y 1d0)))) (chan (list ramp 0.5d0) 1))))
                       :internal t)
  (let* ((ir (ac:synthdef-ir 'unread-state))
         (lir (ac::lower-to-loop-ir ir)))
    (true (ir-ops ir :fb-var))
    (is equal '() (ac::loop-ir-segment lir))
    (is equal '() (ac::loop-ir-state-initial-values lir))))

(define-test defugen-forward-reference-error
  ;; A ugen calling one not defined yet: the error says so.
  (with-scratch-ugens (uses-later)
    (let ((c (handler-case (progn (eval '(ac:defugen uses-later ((x)) (later-ugen x))) nil)
               (ac:synth-compile-error (e) e))))
      (true c)
      (when c
        (true (search "LATER-UGEN" (ac:synth-compile-error-message c)))
        (true (search "defined before" (ac:synth-compile-error-message c)))))))

(define-test defugen-errors
  (with-scratch-ugens (bad-ugen)
    (flet ((bad (form &rest parts)
             (let ((c (handler-case (progn (eval form) nil)
                        (ac:synth-compile-error (e) e))))
               (true c "~S compiled" form)
               (when c
                 (true (search "ugen BAD-UGEN" (princ-to-string c)) "~A" c)
                 (dolist (part parts)
                   (true (search part (ac:synth-compile-error-message c)) "~S not in ~S"
                         part (ac:synth-compile-error-message c)))))))
      ;; INIT is a constant or init-rate expression, one channel.
      (bad '(ac:defugen bad-ugen ((x)) (state (a x)) a) "init-rate")
      (bad '(ac:defugen bad-ugen ((x)) (state (a (z1 1d0))) a) "init-rate")
      (bad '(ac:defugen bad-ugen ((x)) (state (a (list 1d0 2d0))) a) "one channel")
      ;; SETF: at the top level only, of a state variable, one channel.
      (bad '(ac:defugen bad-ugen ((x)) (state (a 0d0)) (+ x (setf a 1d0))) "top level")
      (bad '(ac:defugen bad-ugen ((x)) (setf x 1d0) x) "not a state variable")
      (bad '(ac:defugen bad-ugen ((x)) (state (a 0d0)) (let ((a 1d0)) (setf a 2d0)) x)
           "not a state variable")
      (bad '(ac:defugen bad-ugen ((x)) (state (a 0d0)) (setf a (list x x)) a) "one channel")
      (bad '(ac:defugen bad-ugen ((x)) (state (a 0d0)) (setf a) a))
      ;; STATE: first, each variable once, then a value.
      (bad '(ac:defugen bad-ugen ((x)) x (state (a 0d0))) "first form")
      (bad '(ac:defugen bad-ugen ((x)) (state (a 0d0) (a 1d0)) a) "twice")
      (bad '(ac:defugen bad-ugen ((x)) (state (x 0d0)) x) "name of an input")
      (bad '(ac:defugen bad-ugen ((x)) (state (a 0d0))) "needs a form")
      ;; The value is flat; OUT is for synthdefs.
      (bad '(ac:defugen bad-ugen ((x)) (list x (list x x))) "flat")
      (bad '(ac:defugen bad-ugen ((x)) (out 0 x)))
      (bad '(ac:defugen bad-ugen ((x)) (+ x undefined-thing)) "UNDEFINED-THING"))
    (false (ac::find-ugen 'bad-ugen))
    ;; Malformed definitions are errors too.
    (fail (eval '(ac:defugen bad-ugen ((x :role :coef)) x)))
    (fail (eval '(ac:defugen bad-ugen ((x)) :nope 1 x)))
    (fail (eval '(ac:defugen bad-ugen ((x) (x)) x)))
    (fail (eval '(ac:defugen bad-ugen ((x)) :characteristic (:cutoff y) x)))
    (fail (eval '(ac:defugen bad-ugen ((x)))))
    (fail (eval '(ac:defugen let ((x)) x)))
    (false (ac::find-ugen 'bad-ugen)))
  ;; STATE and SETF are not part of DEFSYNTH bodies.
  (fail (ac:defsynth bad-setf ((a 1d0)) (out 0 (setf a 2d0))) 'ac:synth-compile-error)
  (fail (ac:defsynth bad-state () (out 0 (state (a 1d0)))) 'ac:synth-compile-error))

(define-test state-init-in-image-emitted
  ;; A state variable's init, :constant (a) or :init-rate (b from the sample
  ;; rate, c a libm call on a constant), is written into the image in LOAD;
  ;; START never assigns it.
  (with-scratch-ugens (state-probe)
    (define-state-probe)
    (ac::define-synthdef 'state-probe-synth '((step 1d0)) '((out 0 (state-probe step))) :internal t)
    (let* ((ir (ac:synthdef-ir 'state-probe-synth))
           (classes (ac::node-rate-classes ir))
           (vars (ir-ops ir :fb-var))
           (inits (mapcar #'fourth vars))
           (lir (ac::lower-to-loop-ir ir))
           (source (emitted-source 'state-probe-synth)))
      (is = 3 (length vars))
      (is equal '(:constant :init :init) (mapcar (lambda (i) (aref classes i)) inits))
      (is equal (loop for v in vars for i in inits collect (list (format nil "n~D_prev" (first v)) i 0))
          (ac::loop-ir-state-initial-values lir))
      (let ((load (proc-text source "load")))
        (loop for v in vars
              for i in inits
              do (true (search (format nil "sh.image.n~D_prev = n~D" (first v) i) load)
                       "the init of n~D is not in the image: ~A" (first v) load))
        ;; Before UPDATE, which may read the image.
        (true (< (search "_prev = " load) (search "update(&sh.image" load))))
      (dolist (proc '("start" "update" "prepare" "reset"))
        (is = 0 (count-of "_prev" (proc-text source proc)) "~A assigns state" proc)))))

;;; Propagation (Task 13): redefining a ugen rebuilds every synthdef that
;;; uses it, directly or through other ugens, all or nothing (spec,
;;; "Updating ugens and synthdefs while running"). Each test removes its
;;; ugens and synthdefs, so no later redefinition of these names sees them.

(defmacro with-propagation-scratch ((&key ugens synthdefs) &body body)
  `(unwind-protect (with-scratch-ugens ,ugens ,@body)
     (dolist (name ',synthdefs) (remhash name ac::*synthdefs*))))

(defun define-inner-outer ()
  "INNER, 0.5 x, and OUTER, which calls it: INNER(x) + 1."
  (eval '(ac:defugen inner ((x)) (* 0.5d0 x)))
  (eval '(ac:defugen outer ((x)) (+ (inner x) 1d0))))

(defun built-names (thunk)
  "Calls THUNK; returns the synthdef names built meanwhile (each library
build, alone or in a batch, asks *BUILD-FLAGS-HOOK* once per synthdef) and
the number of `odin build` runs."
  (let* ((names '())
         (lock (bt2:make-lock))
         (before (ac::odin-build-count))
         (ac::*build-flags-hook* (lambda (name)
                                   (bt2:with-lock-held (lock) (push name names))
                                   '())))
    (funcall thunk)
    (values (sort names #'string< :key #'symbol-name)
            (- (ac::odin-build-count) before))))

(define-test propagate-rebuilds-dependents
  (with-propagation-scratch (:ugens (inner outer) :synthdefs (prop-a prop-b prop-c))
    (with-scratch-synthdef-cache (cache)
      (define-inner-outer)
      (ac::define-synthdef 'prop-a '() '((out 0 (outer (%input 0)))) :internal t)
      (ac::define-synthdef 'prop-b '() '((out 0 (inner (%input 0)))) :internal t)
      (ac::define-synthdef 'prop-c '() '((out 0 (* 2d0 (%input 0)))) :internal t)
      ;; The ugens each uses, transitively.
      (is equal '("INNER" "OUTER") (mapcar #'symbol-name (ac:synthdef-dependencies 'prop-a)))
      (is equal '("INNER") (mapcar #'symbol-name (ac:synthdef-dependencies 'prop-b)))
      (is equal '() (ac:synthdef-dependencies 'prop-c))
      (let ((a (ac:synthdef-hash 'prop-a 64))
            (b (ac:synthdef-hash 'prop-b 64))
            (c (ac:synthdef-hash 'prop-c 64)))
        ;; The same definition again: nothing to rebuild.
        (multiple-value-bind (names runs)
            (built-names (lambda () (eval '(ac:defugen inner ((x)) (* 0.5d0 x)))))
          (is equal '() names)
          (is = 0 runs))
        (is string= a (ac:synthdef-hash 'prop-a 64))
        ;; A new body: A (through OUTER) and B are rebuilt, exactly those
        ;; two, in one batch; C is not.
        (multiple-value-bind (names runs)
            (built-names (lambda () (eval '(ac:defugen inner ((x)) (* 0.25d0 x)))))
          (is equal '("PROP-A" "PROP-B") (mapcar #'symbol-name names))
          (is = 1 runs "not one batched build"))
        (isnt string= a (ac:synthdef-hash 'prop-a 64))
        (isnt string= b (ac:synthdef-hash 'prop-b 64))
        (is string= c (ac:synthdef-hash 'prop-c 64))
        ;; A :version-only change (the same IR) propagates too: the
        ;; fingerprint, and so the hash, changes.
        (let ((ir (ac:synthdef-ir 'prop-b))
              (b (ac:synthdef-hash 'prop-b 64)))
          (eval '(ac:defugen inner ((x)) :version 2 (* 0.25d0 x)))
          (is equal ir (ac:synthdef-ir 'prop-b))
          (isnt string= b (ac:synthdef-hash 'prop-b 64)))
        ;; Rebuilt from their source with the new INNER, and cached.
        (true (find 0.25d0 (ir-ops (ac:synthdef-ir 'prop-a) :const) :key #'third))
        (true (ac::cached-library (ac:synthdef-hash 'prop-a 64)))
        (true (ac::cached-library (ac:synthdef-hash 'prop-b 64)))
        (is equal '("INNER" "OUTER") (mapcar #'symbol-name (ac:synthdef-dependencies 'prop-a)))))))

(define-test propagate-all-or-nothing
  (with-propagation-scratch (:ugens (inner outer) :synthdefs (prop2-a prop2-b))
    (with-scratch-synthdef-cache (cache)
      (define-inner-outer)
      (ac::define-synthdef 'prop2-a '() '((out 0 (outer (%input 0)))) :internal t)
      (ac::define-synthdef 'prop2-b '() '((out 0 (inner (%input 0)))) :internal t)
      (let ((a (ac:synthdef-hash 'prop2-a 64))
            (b (ac:synthdef-hash 'prop2-b 64))
            (builds (ac::odin-build-count))
            (c (handler-case (progn (eval '(ac:defugen inner ((x) (y)) (* x y))) nil)
                 (ac:ugen-propagation-error (e) e))))
        (true c "no ugen-propagation-error")
        (when c
          (is equal "INNER" (symbol-name (ac:ugen-propagation-error-ugen c)))
          ;; Every failing synthdef, with its error and its call site.
          (let ((failures (remove :ugen (ac:ugen-propagation-error-failures c)
                                  :key (lambda (f) (getf f :kind)))))
            (is equal '("PROP2-A" "PROP2-B")
                (mapcar (lambda (f) (symbol-name (getf f :name))) failures))
            (is equal '((outer (%input 0))) (getf (first failures) :forms))
            (is equal '((inner (%input 0))) (getf (second failures) :forms))
            (dolist (f failures)
              (true (typep (getf f :error) 'ac:synth-compile-error))))
          ;; OUTER, which calls INNER, is broken too.
          (let ((ugen (find :ugen (ac:ugen-propagation-error-failures c)
                            :key (lambda (f) (getf f :kind)))))
            (true ugen "OUTER is not listed")
            (when ugen
              (is equal "OUTER" (symbol-name (getf ugen :name)))
              (is equal '((inner x)) (getf ugen :forms))))
          ;; The message names each synthdef and form.
          (let ((text (princ-to-string c)))
            (dolist (part '("INNER" "PROP2-A" "PROP2-B" "(OUTER (%INPUT 0))" "(INNER (%INPUT 0))"))
              (true (search part text) "~S not in ~A" part text))))
        ;; Nothing changed: no build, the old hashes, the old INNER.
        (is = builds (ac::odin-build-count))
        (is string= a (ac:synthdef-hash 'prop2-a 64))
        (is string= b (ac:synthdef-hash 'prop2-b 64))
        (is = 1 (length (getf (ac:ugen-metadata 'inner) :inputs)))
        (is equal '((* 0.5d0 x)) (ac::ugen-body (ac::find-ugen 'inner)))
        ;; OUTER still compiles with the old INNER.
        (ac::define-synthdef 'prop2-a '() '((out 0 (outer (%input 0)))) :internal t)
        (is string= a (ac:synthdef-hash 'prop2-a 64))))))

(define-test propagate-explicit
  (is eq :auto (getf (ac::profile-settings :live) :propagate))
  (is eq :explicit (getf (ac::profile-settings :installation) :propagate))
  (fail (ac::check-profile-overrides :live '(:propagate :sometimes)))
  (with-propagation-scratch (:ugens (inner outer) :synthdefs (prop3-a prop3-b prop3-c))
    (with-scratch-synthdef-cache (cache)
      (let ((ac:*profile-overrides* '(:propagate :explicit)))
        (define-inner-outer)
        (ac::define-synthdef 'prop3-a '() '((out 0 (outer (%input 0)))) :internal t)
        (ac::define-synthdef 'prop3-b '() '((out 0 (inner (%input 0)))) :internal t)
        (ac::define-synthdef 'prop3-c '() '((out 0 (* 2d0 (%input 0)))) :internal t)
        (let ((a (ac:synthdef-hash 'prop3-a 64))
              (b (ac:synthdef-hash 'prop3-b 64))
              (c (ac:synthdef-hash 'prop3-c 64)))
          ;; Redefinition records the new ugen only.
          (multiple-value-bind (names runs)
              (built-names (lambda () (eval '(ac:defugen inner ((x)) (* 0.25d0 x)))))
            (is equal '() names)
            (is = 0 runs))
          (is equal '((* 0.25d0 x)) (ac::ugen-body (ac::find-ugen 'inner)))
          (is string= a (ac:synthdef-hash 'prop3-a 64))
          (is string= b (ac:synthdef-hash 'prop3-b 64))
          ;; PROPAGATE-UGEN does the rest.
          (multiple-value-bind (names runs)
              (built-names (lambda () (ac:propagate-ugen 'inner)))
            (is equal '("PROP3-A" "PROP3-B") (mapcar #'symbol-name names))
            (is = 1 runs))
          (isnt string= a (ac:synthdef-hash 'prop3-a 64))
          (isnt string= b (ac:synthdef-hash 'prop3-b 64))
          (is string= c (ac:synthdef-hash 'prop3-c 64))
          ;; A broken change is reported by PROPAGATE-UGEN; the synthdefs keep
          ;; their hashes.
          (let ((a (ac:synthdef-hash 'prop3-a 64)))
            (eval '(ac:defugen inner ((x) (y)) (* x y)))
            (fail (ac:propagate-ugen 'inner) 'ac:ugen-propagation-error)
            (is string= a (ac:synthdef-hash 'prop3-a 64))))))))

(define-test propagate-build-failure
  ;; A dependent whose Odin build fails: the error names it, with its build
  ;; error and its call site, and nothing changes.
  (with-propagation-scratch (:ugens (inner outer) :synthdefs (prop4-a prop4-b))
    (with-scratch-synthdef-cache (cache)
      (define-inner-outer)
      (ac::define-synthdef 'prop4-a '() '((out 0 (outer (%input 0)))) :internal t)
      (ac::define-synthdef 'prop4-b '() '((out 0 (inner (%input 0)))) :internal t)
      (let* ((a (ac:synthdef-hash 'prop4-a 64))
             (b (ac:synthdef-hash 'prop4-b 64))
             (c (let ((ac::*synthdef-source-hook*
                        (lambda (name)
                          (and (eq name 'prop4-b)
                               (format nil "prop4_probe := prop4_no_such_identifier~%")))))
                  (handler-case (progn (eval '(ac:defugen inner ((x)) (* 0.25d0 x))) nil)
                    (ac:ugen-propagation-error (e) e)))))
        (true c "no ugen-propagation-error")
        (when c
          (let ((failures (ac:ugen-propagation-error-failures c)))
            (is equal '(prop4-b) (mapcar (lambda (f) (getf f :name)) failures))
            (let ((f (first failures)))
              (is eq :synthdef (getf f :kind))
              (is equal '((inner (%input 0))) (getf f :forms))
              (true (typep (getf f :error) 'ac:synth-build-error))
              (true (search "prop4_no_such_identifier"
                            (ac:synth-build-error-output (getf f :error)))))))
        (is string= a (ac:synthdef-hash 'prop4-a 64))
        (is string= b (ac:synthdef-hash 'prop4-b 64))
        (is equal '((* 0.5d0 x)) (ac::ugen-body (ac::find-ugen 'inner)))))))

(define-test propagate-drops-test-wrappers
  ;; The generated test wrappers of a ugen (UGEN-TEST/<U>, and one per SIMD
  ;; width), made as measurement makes them, are not dependents: a
  ;; redefinition with an extra required input succeeds, drops them (nothing
  ;; is built), and the next wrapper is made from the new ugen.
  (with-scratch-ugens (inner)
    (with-scratch-synthdef-cache (cache)
      (eval '(ac:defugen inner ((x)) (* 0.5d0 x)))
      (let ((wrappers (list (ac:ugen-test-synthdef 'inner)
                            (ac:ugen-test-synthdef 'inner :width 2))))
        (unwind-protect
             (progn
               (dolist (w wrappers) (true (ac::find-synthdef w nil)))
               (is = 1 (length (ir-ops (ac:synthdef-ir (first wrappers)) :input)))
               (multiple-value-bind (names runs)
                   (built-names (lambda () (eval '(ac:defugen inner ((x) (y)) (* x y)))))
                 (is equal '() names)
                 (is = 0 runs))
               (is = 2 (length (getf (ac:ugen-metadata 'inner) :inputs)))
               (dolist (w wrappers)
                 (false (ac::find-synthdef w nil) "~S is still registered" w))
               ;; The next wrappers have the new inputs: two audio inputs, and
               ;; four at width 2.
               (is = 2 (length (ir-ops (ac:synthdef-ir (ac:ugen-test-synthdef 'inner)) :input)))
               (is = 4 (length (ir-ops (ac:synthdef-ir (ac:ugen-test-synthdef 'inner :width 2))
                                       :input))))
          (dolist (w wrappers) (remhash w ac::*synthdefs*)))))))

;;; Graphviz export (compiler/graphviz.lisp).

(defun graphviz-lines (name)
  (uiop:split-string (with-output-to-string (s) (ac:synthdef-graphviz name s))
                     :separator '(#\Newline)))

(defun graphviz-node-line-p (line)
  (let ((trimmed (string-left-trim " " line)))
    (and (> (length trimmed) 2) (string= "\"n" trimmed :end2 2)
         (search "[label=" trimmed))))

(defun graphviz-node-id (line)
  "The id of the node a DOT node line declares (\"n<id>\" [label=...)."
  (let ((start (+ 2 (search "\"n" line))))
    (parse-integer line :start start :end (position #\" line :start start))))

(defun graphviz-cluster (lines i)
  "The line after LINES' `  subgraph cluster_I {` line, and the ids of the
node lines from there up to the cluster's closing `  }` line, in order."
  (let ((rest (rest (member (format nil "  subgraph cluster_~D {" i) lines :test #'string=))))
    (values (first rest)
            (loop for l in (rest rest)
                  until (string= l "  }")
                  when (graphviz-node-line-p l) collect (graphviz-node-id l)))))

(define-test graphviz-shape
  (define-test-tone)
  (let* ((lines (graphviz-lines 'test-tone))
         (ir (ac:synthdef-ir 'test-tone))
         (live (ac::live-nodes ir)))
    (true (and (>= (length (first lines)) 7) (string= "digraph" (first lines) :end2 7)))
    ;; One node line per live node, each id once.
    (is = (count t live) (count-if #'graphviz-node-line-p lines))
    (dolist (node ir)
      (is = (if (aref live (first node)) 1 0)
          (count-if (lambda (l) (and (graphviz-node-line-p l)
                                     (search (format nil "\"n~D\" [" (first node)) l)))
                    lines)))
    ;; One cluster per region: cluster_I's first line is its label, with
    ;; region I's kind, and its node lines are region I's nodes, in order.
    (let ((regions (ac:synthdef-regions 'test-tone)))
      (is = (length regions) (count-if (lambda (l) (search "subgraph cluster_" l)) lines))
      (loop for r in regions
            for i from 0
            do (multiple-value-bind (label ids) (graphviz-cluster lines i)
                 (is equal (format nil "    label=\"region ~D: ~(~A~)\";" i (getf r :kind)) label)
                 (is equal (getf r :nodes) ids))))
    ;; An edge for each operand of each live node. (Every :input node is in
    ;; its region's cluster: GRAPHVIZ-INPUT-IN-CLUSTER.)
    (is = (loop for node in ir when (aref live (first node))
                sum (length (ac::dot-edges node)))
        (count-if (lambda (l) (search " -> " l)) lines))
    (is equal lines (graphviz-lines 'test-tone))
    (is string= "}" (car (last lines 2)))))

(define-test graphviz-input-in-cluster
  ;; lpf's test wrapper reads its input (an :input node) in a per-sample
  ;; region: its node line is inside that cluster, not at top level.
  (with-scratch-synthdef-cache (cache)
    (let ((wrapper (ac:ugen-test-synthdef 'lpf)))
      (unwind-protect
           (let* ((lines (graphviz-lines wrapper))
                  (inputs (ir-ops (ac:synthdef-ir wrapper) :input)))
             (is = 1 (length inputs))
             (dolist (node inputs)
               (let* ((id (first node))
                      (line (format nil "    \"n~D\" [" id))
                      (at (position-if (lambda (l) (and (>= (length l) (length line))
                                                        (string= line l :end2 (length line))))
                                       lines))
                      (opening (and at (position-if (lambda (l) (search "  subgraph cluster_" l))
                                                    lines :end at :from-end t)))
                      (closing (and at (position "  }" lines :test #'string= :start at))))
                 (true at "no cluster node line for n~D" id)
                 (true (and opening closing
                            (null (position "  }" lines :test #'string= :start opening :end at))
                            (search "subgraph cluster_" (nth opening lines)))
                       "n~D is not inside a cluster" id)
                 (false (find-if (lambda (l) (let ((top (format nil "  \"n~D\" [" id)))
                                               (and (>= (length l) (length top))
                                                    (string= top l :end2 (length top)))))
                                 lines)
                        "n~D has a top-level node line" id))))
        (remhash wrapper ac::*synthdefs*)))))

(define-test graphviz-docstring-example
  ;; Every line of SYNTHDEF-GRAPHVIZ's docstring example other than "..."
  ;; is a line of the real output for its synthdef, in order.
  (ac:defsynth tone ((freq 220d0)) (out 0 (* 0.1d0 (saw freq))))
  (unwind-protect
       (let* ((doc (documentation 'ac:synthdef-graphviz 'function))
              (example (loop for l in (uiop:split-string doc :separator '(#\Newline))
                             when (and (> (length l) 5) (string= "  ;; " l :end2 5))
                               collect (subseq l 5)))
              (lines (graphviz-lines 'tone)))
         (flet ((elided-p (e) (string= "..." (string-trim " " e))))
           (true (> (count-if-not #'elided-p example) 5))
           (let ((rest lines))
             (dolist (e example)
               (unless (elided-p e)
                 (let ((tail (member e rest :test #'string=)))
                   (true tail "~S is not in the output (in order)" e)
                   (setf rest (rest tail))))))))
    (remhash 'tone ac::*synthdefs*)))

(define-test graphviz-quoting
  ;; Ops such as :+ and :* and keywords are quoted; no label breaks the DOT.
  (define-test-tone)
  (let ((text (format nil "~{~A~%~}" (graphviz-lines 'test-tone))))
    (true (search " :*\\nw1 sample" text))
    (is string= "a\\\"b\\\\c\\n" (ac::dot-escape (format nil "a\"b\\c~%")))))

(define-test graphviz-dot-accepts
  (define-test-tone)
  (let ((dot (find-if #'probe-file '("/opt/homebrew/bin/dot" "/usr/bin/dot"))))
    (if dot
        (let ((text (with-output-to-string (s) (ac:synthdef-graphviz 'test-tone s))))
          (multiple-value-bind (out err code)
              (uiop:run-program (list dot "-Tsvg") :input (make-string-input-stream text)
                                                   :output :string :error-output :string
                                                   :ignore-error-status t)
            (is = 0 code "dot -Tsvg rejected the output: ~A" err)
            (true (search "<svg" out))))
        (skip "dot is not installed (looked for /opt/homebrew/bin/dot and /usr/bin/dot)"
          (true nil)))))
