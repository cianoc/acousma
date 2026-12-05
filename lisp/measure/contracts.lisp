(in-package #:acousma/measure)

;;;; DEFTEST-UGEN, and contract tests generated from ugen metadata
;;;; (docs/spec.md, "Contract tests for every ugen"). Both expand into
;;;; Parachute tests. Wrappers are built on demand by UGEN-WRAPPER-PATH, into
;;;; the current synthdef cache (ACOUSMA:*SYNTHDEF-CACHE-DIRECTORY*).

;;; deftest-ugen

(defun ugen-operators (body)
  "The symbols in operator position anywhere in BODY that name a registered
ugen and can be bound by MACROLET (not in a locked package)."
  (let ((found '()))
    (labels ((walk (form)
               (when (consp form)
                 (let ((head (car form)))
                   (when (and (symbolp head) head (not (keywordp head))
                              (ac::find-ugen head)
                              (not (special-operator-p head))
                              (not (and (symbol-package head)
                                        (sb-ext:package-locked-p (symbol-package head)))))
                     (pushnew head found)))
                 ;; Walk a proper or dotted list.
                 (loop for tail = form then (cdr tail)
                       while (consp tail)
                       do (walk (car tail))))))
      (walk body))
    (nreverse found)))

(defmacro deftest-ugen (name &body body)
  "Defines the Parachute test NAME in the current package, running BODY with
*SAMPLE-RATE* bound to 48000 and *BLOCK-SIZE* to 64. In BODY, a form whose
operator names a ugen, such as (lpf :freq 1000 :q 0.707), evaluates its
arguments and returns the ugen spec (lpf :freq 1000 :q 0.707), which the
measurement functions accept (see UGEN-SPEC); this shadows any function of
that name within BODY. Wrappers are built on demand."
  `(parachute:define-test ,name
     (let ((*sample-rate* 48000)
           (*block-size* 64))
       (macrolet ,(loop for op in (ugen-operators body)
                        collect `(,op (&rest args) (list* 'list '',op args)))
         ,@body))))

;;; Contract runs

(defun ugen-param-inputs (ugen)
  "The inputs of UGEN that are parameters of its test wrapper (each :coef
input and each ranged :signal input; see ACOUSMA::UGEN-TEST-SYNTHDEF), in
declaration order."
  (remove-if-not (lambda (input)
                   (or (eq (ac::input-role input) :coef) (ac::input-range input)))
                 (ac::ugen-inputs (ac::find-ugen ugen))))

(defun ugen-audio-input-count (ugen)
  (- (length (ac::ugen-inputs (ac::find-ugen ugen))) (length (ugen-param-inputs ugen))))

(defun input-keyword (input)
  (intern (symbol-name (ac::input-name input)) :keyword))

(defun log-uniform-p (input)
  "Frequency-like inputs (units Hz, range above 0) are drawn log-uniformly."
  (let ((range (ac::input-range input)))
    (and range (equal (getf (rest input) :units) "Hz")
         (plusp (first range)) (< (first range) (second range)))))

(defun draw-params (ugen count seed)
  "COUNT parameter plists for UGEN's wrapper, each value drawn from its
input's range by the xoshiro256** of WHITE-NOISE seeded with SEED:
log-uniform for frequency-like inputs (LOG-UNIFORM-P), else uniform; an
unranged :coef input keeps its default."
  (let* ((inputs (ugen-param-inputs ugen))
         (u (white-noise (* count (max 1 (length inputs))) :seed seed))
         (k 0))
    (loop repeat count
          collect (loop for input in inputs
                        for x = (/ (+ (aref u k) 1d0) 2d0) ; [0, 1)
                        for range = (ac::input-range input)
                        do (incf k)
                        append (list (input-keyword input)
                                     (cond ((null range) (ac::ugen-input-default input))
                                           ((log-uniform-p input)
                                            (* (first range)
                                               (expt (/ (second range) (first range)) x)))
                                           (t (+ (first range) (* x (- (second range) (first range)))))))))))

(defun event-params (ugen)
  "Events at sample 0-relative position (filled in by the caller): each
parameter moves to a quarter of the way through its range (three quarters
if that is its default)."
  (loop for input in (ugen-param-inputs ugen)
        for range = (ac::input-range input)
        when range
          collect (let* ((lo (first range)) (hi (second range))
                         (v (+ lo (* 0.25d0 (- hi lo)))))
                    (list (input-keyword input)
                          (if (= v (ac::ugen-input-default input))
                              (+ lo (* 0.75d0 (- hi lo)))
                              v)))))

(defmacro with-wrapper ((lib ugen &key (block-size '*block-size*) (sample-rate '*sample-rate*))
                        &body body)
  (let ((bs (gensym "BLOCK-SIZE")))
    `(let* ((,bs ,block-size)
            (,lib (open-synthdef-library (ugen-wrapper-path ,ugen ,bs)
                                         :sample-rate ,sample-rate :block-size ,bs)))
       (unwind-protect (progn ,@body)
         (close-synthdef-library ,lib)))))

(defun run-output (lib frames &key args events inputs)
  (first (run-synthdef lib :frames frames :args args :events events :inputs inputs)))

(defun first-difference (a b)
  "The first index where A and B differ bit for bit, or NIL."
  (or (mismatch a b :test (lambda (x y) (= (double-bits x) (double-bits y))))
      nil))

(defun peak (x)
  "The largest |x| in X, or :NAN if X has a NaN."
  (if (some #'sb-ext:float-nan-p x)
      :nan
      (loop for v across x maximize (abs v))))

;;; Recording results in the current Parachute test

(defparameter +contract-checks+
  '((1 . "latency") (2 . "bounded") (3 . "block size") (4 . "sample rate")
    (5 . "simd vs scalar") (6 . "determinism")))

(defun format-params (plist)
  "PLIST as (:name value ...), with no package prefixes or line breaks."
  (format nil "(~{~(~S~) ~F~^ ~})" plist))

(defun check-label (check ugen)
  (format nil "contract ~D (~A) ~(~A~)" check (cdr (assoc check +contract-checks+)) ugen))

(defun record (ok check ugen control &rest args)
  "Records a result: passed if OK, else failed, described by CHECK's label
and the formatted message."
  (let ((description (let ((*print-pretty* nil))
                       (format nil "~A: ~?" (check-label check ugen) control args))))
    (parachute:true ok "~A" description)))

(defun record-skip (check ugen reason)
  (parachute:skip ("~A: skipped: ~A" (check-label check ugen) reason)
    (parachute:true t)))

(defun note (check ugen control &rest args)
  "Records a passing result that reports something (and prints it)."
  (let ((description (let ((*print-pretty* nil))
                       (format nil "~A: ~?" (check-label check ugen) control args))))
    (format t "~&~A~%" description)
    (parachute:true t "~A" description)))

;;; The checks

(defparameter +bounded-draws+ 32)
(defparameter +bounded-frames+ 48000)
(defparameter +sample-rate-tolerance+ 0.005d0 "0.5%.")
(defparameter +characteristic-test-frequency+ 1000d0
  "Not on an FFT bin at any of the tested rates (the standing rule for spectral checks).")

(defun check-latency (ugen)
  (let ((latency (ac::ugen-latency (ac::find-ugen ugen)))
        (n (ugen-audio-input-count ugen)))
    (if (zerop n)
        (record-skip 1 ugen "no audio input")
        (let* ((frames (+ 4096 latency))
               (out (with-wrapper (lib ugen)
                      (run-output lib frames
                                  :inputs (cons (impulse frames)
                                                (loop repeat (1- n) collect (silence frames))))))
               (onset (onset-sample out :threshold 1d-12)))
          (record (eql onset latency) 1 ugen
                  "impulse at sample 0, default params: output onset at ~:[no sample~;~:*sample ~D~], declared latency ~D"
                  onset latency)))))

(defun check-bounded (ugen seed)
  (let* ((max-output (ac::ugen-max-output (ac::find-ugen ugen)))
         (n (ugen-audio-input-count ugen))
         (frames +bounded-frames+)
         (noise (white-noise frames :seed seed))
         (specials (loop for (name . values) in (special-values)
                         collect (let ((x (silence frames)))
                                   (replace x values)
                                   (cons name x))))
         (draws (draw-params ugen +bounded-draws+ seed))
         ;; special name -> (count-non-finite . first-params); unfinished runs
         (non-finite (mapcar (lambda (s) (list (car s) 0 nil)) specials)))
    (with-wrapper (lib ugen)
      (dolist (params draws)
        (let ((out (run-output lib frames :args params
                                          :inputs (loop repeat n collect noise))))
          (record (stable-p out :bound max-output) 2 ugen
                  "input white-noise, params ~A, seed ~D: output must be finite with |y| <= ~F; peak |y| = ~F"
                  (format-params params) seed max-output (peak out)))
        (when (plusp n)
          (loop for (name . x) in specials
                for entry = (assoc name non-finite)
                do (let ((out (handler-case (run-output lib frames :args params
                                                                   :inputs (loop repeat n collect x))
                                (harness-error (e)
                                  (record nil 2 ugen
                                          "input ~(~S~) (64 samples, then zeros), params ~A, seed ~D: the run did not finish: ~A"
                                          name (format-params params) seed e)
                                  nil))))
                     (when (and out (not (stable-p out :bound most-positive-double-float)))
                       (incf (second entry))
                       (unless (third entry) (setf (third entry) params))))))))
    (if (zerop n)
        (record-skip 2 ugen "special values: no audio input")
        (loop for (name count params) in non-finite
              do (if (plusp count)
                     (note 2 ugen "input ~(~S~) (64 samples, then zeros), seed ~D: non-finite output in ~D of ~D runs, first with params ~A (reported, not a failure)"
                           name seed count +bounded-draws+ (format-params params))
                     (record t 2 ugen "input ~(~S~) (64 samples, then zeros), seed ~D: finite output in all ~D runs"
                             name seed +bounded-draws+))))))

(defun reference-run (ugen seed block-size &key (frames 8192) (event-at 1000))
  "UGEN's output at BLOCK-SIZE: white noise (SEED) on every audio input,
default params, and every ranged parameter moved at sample EVENT-AT."
  (let ((n (ugen-audio-input-count ugen))
        (noise (white-noise frames :seed seed)))
    (with-wrapper (lib ugen :block-size block-size)
      (run-output lib frames
                  :inputs (loop repeat n collect noise)
                  :events (loop for (param value) in (event-params ugen)
                                collect (list event-at param value))))))

(defun check-block-size (ugen seed)
  (let* ((min (ac::ugen-min-block-size (ac::find-ugen ugen)))
         (a (reference-run ugen seed 64))
         (b (reference-run ugen seed min))
         (i (first-difference a b)))
    (record (null i) 3 ugen
            "white-noise (seed ~D), params moved at sample 1000 to ~A: block 64 and block ~D ~:[are bit-identical~;~:*first differ at sample ~D (~F vs ~F)~]"
            seed (format-params (reduce #'append (event-params ugen))) min i (and i (aref a i)) (and i (aref b i)))))

(defun check-sample-rate (ugen)
  (let ((characteristic (ac::ugen-characteristic (ac::find-ugen ugen))))
    (if (null characteristic)
        (record-skip 4 ugen "no :characteristic")
        (destructuring-bind (kind input) characteristic
          (let ((spec (list ugen (intern (symbol-name input) :keyword) +characteristic-test-frequency+))
                (want +characteristic-test-frequency+))
            (dolist (sr '(44100 48000 96000))
              (let ((f (handler-case (characteristic-frequency spec kind :sample-rate sr)
                         (measurement-error (e)
                           (record nil 4 ugen "at ~D Hz, ~(~A~) = ~F Hz: ~A" sr input want e)
                           nil))))
                (when f
                  (let ((err (/ (abs (- f want)) want)))
                    (record (<= err +sample-rate-tolerance+) 4 ugen
                            "at ~D Hz, ~(~A~) = ~F Hz: ~(~A~) frequency ~,3F Hz (error ~,3F%, at most ~,1F%)"
                            sr input want kind f (* 100 err) (* 100 +sample-rate-tolerance+)))))))))))

(defun check-determinism (ugen seed)
  (let* ((a (reference-run ugen seed 64))
         (b (reference-run ugen seed 64))
         (i (first-difference a b)))
    (record (null i) 6 ugen
            "white-noise (seed ~D), params moved at sample 1000: two runs ~:[are bit-identical~;~:*first differ at sample ~D~]"
            seed i)))

(defun run-contract-checks (ugen seed)
  "Runs the contract checks of UGEN (a symbol, matched by name) in order,
recording results in the current Parachute test."
  (unless (ac::find-ugen ugen)
    (error "No ugen named ~S is defined." ugen))
  (let ((*sample-rate* 48000)
        (*block-size* 64))
    (check-latency ugen)
    (check-bounded ugen seed)
    (check-block-size ugen seed)
    (check-sample-rate ugen)
    (record-skip 5 ugen "no SIMD before plan 3")
    (check-determinism ugen seed)))

(defun registered-ugen-names ()
  (sort (loop for u being the hash-values of ac::*ugens* collect (ac::ugen-name u))
        #'string< :key #'symbol-name))

(defmacro define-contract-tests (&key (ugens :all) (seed 1))
  "Defines a Parachute test contract/<ugen> in the current package for each
of UGENS (a list of names, or :ALL for every ugen registered when the form is
expanded), running its contract checks in order: (1) latency, (2) bounded
and finite output, (3) block-size independence, (4) sample-rate
independence of the characteristic frequency, (5) SIMD vs scalar (skipped
until plan 3), (6) determinism. Parameters are drawn with SEED. Each
failure's message names the check, the ugen, the input signal, the
parameters and the seed."
  (check-type seed integer)
  (let ((names (if (eq ugens :all) (registered-ugen-names) ugens)))
    (dolist (name names)
      (unless (ac::find-ugen name)
        (error "define-contract-tests: no ugen named ~S." name)))
    `(progn
       ,@(loop for name in names
               collect `(parachute:define-test ,(intern (format nil "CONTRACT/~A" (symbol-name name)))
                          (run-contract-checks ',name ,seed)))
       ',(length names))))
