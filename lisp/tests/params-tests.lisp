(in-package #:nami-engine/measure-tests)

;;;; Typed parameters (lisp/src/compiler/params.lisp; docs/spec.md, "The
;;;; language", Parameters): the parameter syntax, DEFPARAM-TYPE and the
;;;; built-in types, conversions inlined at the parameter (block rate), the
;;;; synth ABI v3 Param_Desc each parameter becomes, the integer value of an
;;;; :int or :enum parameter inside the synth, and the client's checks of
;;;; :int, :enum and :bool values (PARAM-TYPE-ERROR).

(defun param-compile-message (params body)
  "The message of the SYNTH-COMPILE-ERROR compiling PARAMS and BODY signals,
or NIL."
  (handler-case (progn (nami::define-synthdef 'param-bad params body) nil)
    (nami:synth-compile-error (c) (nami:synth-compile-error-message c))))

(defun define-param-p1 ()
  (nami::define-synthdef 'param-p1
    '((freq :type freq) (level :type db :default -12) (n :type midinote))
    '((out 0 (* level (sin-osc freq))) (out 1 n))))

(defun define-param-kinds ()
  (nami::define-synthdef 'param-kinds
    '((n :type midinote) (wave :type (:enum :sine :saw)) (gate :type bool)
      (freq :type freq))
    '((out 0 n) (out 1 wave) (out 2 gate) (out 3 freq))))

;;; The syntax, the built-in types and SYNTHDEF-PARAM-INFO

(define-test param-syntax
  (define-param-p1)
  (is equal '((:name "freq" :index 0 :kind :f64 :type nami::freq :default 440d0
               :range (20d0 20000d0) :curve :exp :units "Hz" :description nil)
              (:name "level" :index 1 :kind :f64 :type nami::db :default -12d0
               :range (-90d0 12d0) :curve :db :units "dB" :description nil)
              (:name "n" :index 2 :kind :int :type nami::midinote :default 60
               :range (0d0 127d0) :curve nil :units nil :description nil))
      (nami:synthdef-param-info 'param-p1))
  ;; SYNTHDEF-PARAMS is unchanged: names and double defaults.
  (is equal '(("freq" 440d0) ("level" -12d0) ("n" 60d0)) (nami:synthdef-params 'param-p1))
  ;; The old syntax is an f64 without a range, as before.
  (nami::define-synthdef 'param-old '((freq 440)) '((out 0 freq)))
  (is equal '((:name "freq" :index 0 :kind :f64 :type nil :default 440d0 :range nil
               :curve nil :units nil :description nil))
      (nami:synthdef-param-info 'param-old))
  (is equal '((0 :param 0 "freq" 440d0) (1 :out 0 0)) (nami:synthdef-ir 'param-old))
  ;; Keys override the type's; a range alone makes an f64 with that range.
  (nami::define-synthdef 'param-keys
    '((f :type freq :range (50 5000) :units "hertz" :description "Cutoff." :curve :lin)
      (x :range (-1 1)) (y :default 3/4))
    '((out 0 (+ f x y))))
  (is equal '((:name "f" :index 0 :kind :f64 :type nami::freq :default 440d0
               :range (50d0 5000d0) :curve :lin :units "hertz" :description "Cutoff.")
              (:name "x" :index 1 :kind :f64 :type nil :default 0d0 :range (-1d0 1d0)
               :curve nil :units nil :description nil)
              (:name "y" :index 2 :kind :f64 :type nil :default 0.75d0 :range nil
               :curve nil :units nil :description nil))
      (nami:synthdef-param-info 'param-keys))
  ;; Enums and bools.
  (define-param-kinds)
  (let ((info (nami:synthdef-param-info 'param-kinds)))
    (is equal '(:name "wave" :index 1 :kind :enum :type nil :default :sine :range (0d0 1d0)
                :curve nil :units nil :description nil :members (:sine :saw))
        (second info))
    (is equal '(:name "gate" :index 2 :kind :bool :type nami::bool :default nil :range (0d0 1d0)
                :curve nil :units nil :description nil)
        (third info)))
  (is equal '(("n" 60d0) ("wave" 0d0) ("gate" 0d0) ("freq" 440d0))
      (nami:synthdef-params 'param-kinds))
  (nami::define-synthdef 'param-enum-default
    '((wave :type (:enum :sine :saw :tri) :default :tri) (on :type bool :default t))
    '((out 0 (+ wave on))))
  (is equal '(("wave" 2d0) ("on" 1d0)) (nami:synthdef-params 'param-enum-default))
  ;; Compile errors name the parameter.
  (flet ((message-has (params &rest parts)
           (let ((m (param-compile-message params '((out 0 0)))))
             (true m "no error for ~S" params)
             (dolist (p parts)
               (true (and m (search p m)) "~S: ~S does not mention ~S" params m p)))))
    (message-has '((x :type nope)) "X" "NOPE")
    (message-has '((x :typo 3)) "X" ":TYPO")
    (message-has '((w :type (:enum :sine :saw) :default :tri)) "W" ":TRI" ":SINE")
    (message-has '((x :type buffer)) "X" "plan 3c")
    (message-has '((x :type bus)) "X" "plan 3c")
    (message-has '((n :type midinote :default 60.5d0)) "N" "integer")
    (message-has '((g :type bool :default 1)) "G" "T or NIL")
    (message-has '((x :range (1 0))) "X" "range")
    (message-has '((x :type freq :curve :log)) "X" ":LOG")
    (message-has '((w :type (:enum)) ) "W" "member")
    (message-has '((w :type (:enum :a :a))) "W" ":A")
    (message-has '((x 1 2)) "X")
    (message-has '((x :type freq) (x 2)) "X" "twice")))

(define-test param-built-in-types
  (flet ((type-of-name (name) (nami:find-param-type name)))
    (is equal '(:name nami::freq :base :f64 :range (20d0 20000d0) :curve :exp :units "Hz"
                :default 440d0 :description nil :convert nil)
        (type-of-name 'freq))
    (is equal '(:name nami::db :base :f64 :range (-90d0 12d0) :curve :db :units "dB"
                :default 0d0 :description nil :convert nami::db->amp)
        (type-of-name 'db))
    (is equal '(:name nami::amp :base :f64 :range (0d0 1d0) :curve :lin :units nil
                :default 1d0 :description nil :convert nil)
        (type-of-name 'amp))
    (is equal '(:name nami::pan :base :f64 :range (-1d0 1d0) :curve :lin :units nil
                :default 0d0 :description nil :convert nil)
        (type-of-name 'pan))
    (is equal '(:name nami::midinote :base :int :range (0d0 127d0) :curve nil :units nil
                :default 60 :description nil :convert nil)
        (type-of-name 'midinote))
    (is equal '(:name nami::ms :base :f64 :range (0d0 10000d0) :curve nil :units "ms"
                :default 10d0 :description nil :convert nil)
        (type-of-name 'ms))
    (is equal '(:name nami::seconds :base :f64 :range (0d0 3600d0) :curve nil :units "s"
                :default 1d0 :description nil :convert nil)
        (type-of-name 'seconds))
    (is equal '(:name nami::beats :base :f64 :range (0d0 1024d0) :curve nil :units "beats"
                :default 1d0 :description nil :convert nil)
        (type-of-name 'beats))
    (is equal '(:name nami::bool :base :bool :range nil :curve nil :units nil
                :default nil :description nil :convert nil)
        (type-of-name 'bool))
    (is eq nil (type-of-name 'no-such-type))))

(define-test param-defparam-type
  (is eq 'param-wave (nami:defparam-type param-wave :base (:enum :sine :saw :square) :default :saw
                       :description "Oscillator shape."))
  (is equal '(:name param-wave :base (:enum :sine :saw :square) :range nil :curve nil :units nil
              :default :saw :description "Oscillator shape." :convert nil)
      (nami:find-param-type 'param-wave))
  (nami:defparam-type param-gain :range (-60 6) :curve :db :units "dB" :default -6 :convert 'db->amp)
  (is eq 'nami::db->amp (getf (nami:find-param-type 'param-gain) :convert))
  (nami:defparam-type param-gain :range (-60 6) :curve :db :units "dB" :default -6 :convert #'db->amp)
  (is eq 'nami::db->amp (getf (nami:find-param-type 'param-gain) :convert))
  (nami::define-synthdef 'param-uses-type '((w :type param-wave) (g :type param-gain)) '((out 0 (+ w g))))
  (is equal '(("w" 1d0) ("g" -6d0)) (nami:synthdef-params 'param-uses-type))
  ;; Invalid definitions are errors at once.
  (fail (nami:defparam-type param-bad :base :complex))
  (fail (nami:defparam-type param-bad :curve :log))
  (fail (nami:defparam-type param-bad :range (2 1)))
  (fail (nami:defparam-type param-bad :units 3))
  (fail (nami:defparam-type param-bad :description 'x))
  (fail (nami:defparam-type param-bad :base :int :default 1/2))
  (fail (nami:defparam-type param-bad :base :bool :default 0))
  (fail (nami:defparam-type param-bad :base (:enum :a :b) :default :c))
  (fail (nami:defparam-type param-bad :base (:enum :a :b) :range (0 1)))
  (fail (nami:defparam-type param-bad :convert 'no-such-ugen))
  (fail (nami:defparam-type param-bad :convert 'lpf)) ; three inputs
  (fail (nami:defparam-type buffer))
  (is eq nil (nami:find-param-type 'param-bad)))

;;; Conversions and integer values in the synth

(defun ugen-reference-value (ugen x)
  "The Lisp reference of the one-input UGEN at X."
  (let ((ref (getf (nami:ugen-metadata ugen) :reference)))
    (funcall (funcall ref 48000) (list x))))

(defun constant-output-p (vector value)
  (every (lambda (x) (= (f64-bits x) (f64-bits value))) vector))

(define-test param-convert
  (at::with-scratch-synthdef-cache (cache)
    (nami::define-synthdef 'param-level '((level :type db :default -12)) '((out 0 level)))
    ;; The conversion node is block rate: in UPDATE, run when the parameter
    ;; changes, not per sample (no region at all).
    (let* ((ir (nami:synthdef-ir 'param-level))
           (rates (nami::loop-ir-rates (nami::lower-to-loop-ir ir))))
      ;; exp(level * c) is block rate; c = log(10) / 20 is init rate; no
      ;; node is computed per sample.
      (is eq :block (aref rates (first (find :exp ir :key #'second))))
      (is eq :block (aref rates (first (find :if ir :key #'second))))
      (loop for node in ir
            unless (eq (second node) :out)
              do (isnt eq :sample (aref rates (first node)) "~S is sample rate" node))
      (is equal '() (nami:synthdef-regions 'param-level)))
    (let ((want (ugen-reference-value 'db->amp -6d0)))
      ;; 10^(-6/20), to the last bits the reference gives.
      (true (< (abs (- want (expt 10d0 (/ -6d0 20d0)))) 1d-15))
      (true (constant-output-p
             (first (am:run-synthdef 'param-level :frames 200 :args '(:level -6)))
             want))
      (true (constant-output-p
             (first (am:run-synthdef 'param-level :frames 200 :args '(:level -6) :simd nil))
             want)))
    (true (constant-output-p (first (am:run-synthdef 'param-level :frames 64))
                             (ugen-reference-value 'db->amp -12d0)))
    ;; -90 dB and below give exactly 0; an event changes it from its offset.
    (dolist (db '(-90 -91 -1000))
      (true (constant-output-p (first (am:run-synthdef 'param-level :frames 64 :args (list :level db)))
                               0d0)))
    (let ((out (first (am:run-synthdef 'param-level :frames 128 :args '(:level 0)
                                                    :events '((100 :level -90))))))
      (true (constant-output-p (subseq out 0 100) 1d0))
      (true (constant-output-p (subseq out 100) 0d0)))))

(define-test param-db-amp-references
  ;; db->amp: 10^(x/20), and exactly 0 at -90 dB and below; amp->db its
  ;; inverse, -90 at and below db->amp's formula at -90 dB.
  (is = 0d0 (ugen-reference-value 'db->amp -90d0))
  (is = 0d0 (ugen-reference-value 'db->amp -120d0))
  (is = 1d0 (ugen-reference-value 'db->amp 0d0))
  (true (< (abs (- (ugen-reference-value 'db->amp 20d0) 10d0)) 1d-14))
  (is = -90d0 (ugen-reference-value 'amp->db 0d0))
  ;; The floor is db->amp's formula at -90 dB, before db->amp's floor to 0:
  ;; amp->db of exactly that value is exactly -90, and so is amp->db of
  ;; db->amp at -90 (0).
  (is = -90d0 (ugen-reference-value 'amp->db (exp (* -90d0 (/ (log 10d0) 20d0)))))
  (is = -90d0 (ugen-reference-value 'amp->db (ugen-reference-value 'db->amp -90d0)))
  (is = -90d0 (ugen-reference-value 'amp->db -1d0))
  (is = -90d0 (ugen-reference-value 'amp->db (* 0.999999d0 (expt 10d0 -4.5d0))))
  (true (> (ugen-reference-value 'amp->db (* 1.000001d0 (expt 10d0 -4.5d0))) -90d0))
  (true (< (abs (+ 90 (ugen-reference-value 'amp->db (* 1.000001d0 (expt 10d0 -4.5d0))))) 1d-4))
  (true (< (abs (- (ugen-reference-value 'amp->db 0.5d0) (* 20 (log 0.5d0 10)))) 1d-13))
  (true (< (abs (ugen-reference-value 'amp->db 1d0)) 1d-15))
  ;; The synth computes what the references compute.
  (at::with-scratch-synthdef-cache (cache)
    (nami::define-synthdef 'param-db-amp '((x 0d0)) '((out 0 (db->amp x)) (out 1 (amp->db x))))
    (dolist (x (list -120d0 -90d0 -89.9d0 -6d0 0d0 0.5d0 1d0 6d0 12d0 3.1622776601683795d-5 1d-6
                     (exp (* -90d0 (/ (log 10d0) 20d0)))))
      (destructuring-bind (to-amp to-db) (am:run-synthdef 'param-db-amp :frames 8 :args (list :x x))
        (true (constant-output-p to-amp (ugen-reference-value 'db->amp x)) "db->amp ~A" x)
        (true (constant-output-p to-db (ugen-reference-value 'amp->db x)) "amp->db ~A" x)))))

(define-test param-integer-values
  ;; An :int or :enum parameter is an i64 in the synth, converted from the
  ;; wire's f64 by D2: truncated toward zero, saturated, NaN 0. A bool is
  ;; the f64 as sent.
  (at::with-scratch-synthdef-cache (cache)
    (define-param-kinds)
    ;; n and wave become i64, and f64 again at OUT.
    (is equal '(:i64 :i64 :f64 :f64) (ir-elements 'param-kinds :convert))
    (flet ((run (&rest args)
             (mapcar (lambda (v) (aref v 0))
                     (am:run-synthdef 'param-kinds :frames 4 :args args))))
      (is equal '(60d0 0d0 0d0 440d0) (run))
      (is equal '(61d0 1d0 1d0 440d0) (run :n 61 :wave 1 :gate 1))
      (is equal '(60d0 1d0 0d0 440d0) (run :n 60.9d0 :wave 1.7d0))
      (is equal '(-60d0 0d0 0d0 440d0) (run :n -60.9d0))
      ;; 200 and 200d0, outside midinote's 0 to 127, arrive alike, as 200.
      (let ((sent-int (second (nami::encode-args (nami::find-synthdef 'param-kinds) '(:n 200))))
            (sent-float (second (nami::encode-args (nami::find-synthdef 'param-kinds) '(:n 200d0)))))
        (is equal (run :n sent-int) (run :n sent-float))
        (is equal '(200d0 0d0 0d0 440d0) (run :n sent-float)))
      (is equal (list (coerce (1- (expt 2 63)) 'double-float) 0d0 0d0 440d0) (run :n 1d300))
      (is equal (list (coerce (- (expt 2 63)) 'double-float) 0d0 0d0 440d0) (run :n -1d300))
      (is equal '(0d0 0d0 0d0 440d0) (run :n (nan))))
    ;; The Param_Desc of each kind.
    (let ((source (at::emitted-source 'param-kinds)))
      (dolist (line '("{name = \"n\", default_value = f64(0h404E000000000000), min = f64(0h0000000000000000), max = f64(0h405FC00000000000), kind = abi.PARAM_INT}"
                      "{name = \"wave\", default_value = f64(0h0000000000000000), min = f64(0h0000000000000000), max = f64(0h3FF0000000000000), kind = abi.PARAM_ENUM}"
                      "{name = \"gate\", default_value = f64(0h0000000000000000), min = f64(0h0000000000000000), max = f64(0h3FF0000000000000), kind = abi.PARAM_BOOL}"
                      "{name = \"freq\", default_value = f64(0h407B800000000000), min = f64(0h4034000000000000), max = f64(0h40D3880000000000)}"))
        (true (search line source) "no ~A" line)))
    ;; The harness reads the kinds back.
    (let ((lib (am:open-synthdef-library (nami:build-synthdef 'param-kinds :block-size 64)
                                         :block-size 64)))
      (unwind-protect
           (is equal '(("n" 60d0 0d0 127d0 :int 0) ("wave" 0d0 0d0 1d0 :enum 0)
                       ("gate" 0d0 0d0 1d0 :bool 0) ("freq" 440d0 20d0 20000d0 :f64 0))
               (am:synthdef-info-params (aref (am:library-defs lib) 0)))
        (am:close-synthdef-library lib)))))

;;; The client's checks

(defun param-type-error-of (thunk)
  (handler-case (progn (funcall thunk) nil)
    (nami:param-type-error (c) c)))

(define-test param-kinds-client
  (define-param-p1)
  (define-param-kinds)
  (let ((p1 (nami::find-synthdef 'param-p1))
        (kinds (nami::find-synthdef 'param-kinds)))
    ;; What is sent: enums as their index, bools as 1 or 0, ints as doubles.
    (is equal '(0 61d0 1 1d0 2 1d0) (nami::encode-args kinds '(:n 61 :wave :saw :gate t)))
    (is equal '(1 0d0 2 0d0) (nami::encode-args kinds '(:wave :sine :gate nil)))
    ;; An f64 out of its range is sent as is.
    (is equal '(0 1d6) (nami::encode-args p1 '(:freq 1000000)))
    (let ((c (param-type-error-of (lambda () (nami::encode-args p1 '(:n 60.5))))))
      (true c)
      (when c
        (is eq :n (nami:param-type-error-param c))
        (is eq 'param-p1 (nami:param-type-error-synthdef c))
        (is = 60.5 (nami:param-type-error-value c))
        (is eq :int (nami:param-type-error-expected c))))
    ;; An :int takes a whole number: an integer, or a float with no
    ;; fractional part that fits in an i64, sent exactly.
    (is equal '(0 60d0) (nami::encode-args kinds '(:n 60d0)))
    (is equal '(0 -3d0) (nami::encode-args kinds '(:n -3.0)))
    ;; Outside the declared range (midinote, 0 to 127) a whole float behaves
    ;; exactly as the same integer: both are sent unchanged.
    (is equal (nami::encode-args kinds '(:n 200)) (nami::encode-args kinds '(:n 200d0)))
    (is equal '(0 200d0) (nami::encode-args kinds '(:n 200d0)))
    (dolist (bad (list 60.5d0 (nan) sb-ext:double-float-positive-infinity 1d300 1/2))
      (let ((c (param-type-error-of (lambda () (nami::encode-args kinds (list :n bad))))))
        (true c "~S accepted for :n" bad)
        (when c
          (is eq :n (nami:param-type-error-param c))
          (is eq :int (nami:param-type-error-expected c)))))
    (dolist (bad '((:n :x) (:wave 1) (:wave :tri) (:gate 1) (:gate 0) (:gate :yes)))
      (true (param-type-error-of (lambda () (nami::encode-args kinds bad))) "~S accepted" bad))
    (let ((c (param-type-error-of (lambda () (nami::encode-args kinds '(:wave :tri))))))
      (is equal '(:enum :sine :saw) (nami:param-type-error-expected c))
      (let ((m (princ-to-string c)))
        (true (search ":SINE" m) "~A" m)
        (true (search ":SAW" m) "~A" m)
        (true (search ":TRI" m) "~A" m)))
    (let ((m (princ-to-string (param-type-error-of (lambda () (nami::encode-args kinds '(:gate 1)))))))
      (true (search "T or NIL" m) "~A" m)))
  ;; PLAY and SET-PARAM signal it before anything is sent.
  (at::with-scratch-synthdef-cache (cache)
    (at::with-null-server (s)
      (true (param-type-error-of (lambda () (nami:play 'param-p1 :args '(:n 60.5)))))
      (true (param-type-error-of (lambda () (nami:play 'param-kinds :args '(:wave :tri)))))
      (true (param-type-error-of (lambda () (nami:play 'param-kinds :args '(:gate 1)))))
      (let ((node (nami:play 'param-kinds :args '(:n 61 :wave :saw :gate t))))
        (true (typep (nami:set-param node :wave :sine) 'nami:future))
        (true (typep (nami:set-param node :gate nil) 'nami:future))
        (true (param-type-error-of (lambda () (nami:set-param node :n 1/2))))
        (true (param-type-error-of (lambda () (nami:set-param node :gate 1))))
        (nami:free node)))))

(define-test param-abi-version-matches-odin
  ;; The compiler's synth ABI version (in every hash) is engine/abi/abi.odin's.
  (let ((text (uiop:read-file-string (merge-pathnames "engine/abi/abi.odin" (nami:repository-root)))))
    (is = nami::+synth-abi-version+
        (parse-integer text :start (+ (search "SYNTH_ABI_VERSION ::" text) 20) :junk-allowed t))))

(define-test param-single-float-warnings
  ;; Single-float range bounds warn as single-float defaults do, in DEFSYNTH
  ;; and in DEFPARAM-TYPE.
  (flet ((warned-values (thunk)
           (let ((values '()))
             (handler-bind ((nami:single-float-literal
                              (lambda (c)
                                (setf values (append values (nami::single-float-literal-values c)))
                                (muffle-warning c))))
               (funcall thunk))
             values)))
    (is equal '(0.5f0 1.5f0)
        (warned-values (lambda () (nami::define-synthdef 'param-single '((x :range (0.5f0 1.5f0)))
                                    '((out 0 x))))))
    (is equal '(0.25f0)
        (warned-values (lambda () (nami::define-synthdef 'param-single '((x :default 0.25f0))
                                    '((out 0 x))))))
    (is equal '(0.75f0 0.5f0)
        (warned-values (lambda () (nami::register-param-type 'param-single-type
                                                             :range '(0.5f0 2) :default 0.75f0))))))
