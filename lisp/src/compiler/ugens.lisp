(in-package #:acousma)

;;;; The ugens of this plan's language subset: their arity and the Odin they
;;;; lower to. Everything is f64, and the operation order written here is the
;;;; contract with the pure-Lisp reference renderer: change neither without
;;;; changing both (and *COMPILER-VERSION*).
;;;;
;;;;   saw: phase starts at 0. Each sample: y = 2*phase - 1, then
;;;;        phase += freq / sr, then phase -= floor(phase).
;;;;   lpf: Cytomic/TPT state-variable lowpass. At start and whenever FREQ or
;;;;        Q changes: g = tan(pi * min(freq, 0.49*sr) / sr), k = 1 / q,
;;;;        a1 = 1 / (1 + g*(g + k)), a2 = g*a1, a3 = g*a2. Each sample:
;;;;        v3 = x - ic2, v1 = a1*ic1 + a2*v3, v2 = ic2 + a2*ic1 + a3*v3,
;;;;        ic1 = 2*v1 - ic1, ic2 = 2*v2 - ic2, y = v2. State starts at 0.
;;;;
;;;; tan is libm's (declared as foreign procs from libm), the same function SBCL's TAN calls
;;;; for a double, so the reference renderer can match bit for bit.

(defparameter *compiler-version* "0.2.0"
  "The version of the defsynth compiler; part of every synthdef hash.")

(defparameter *ugen-arities*
  '(("SAW" :saw 1)
    ("LPF" :lpf 3))
  "Ugen operators by symbol name: (name op arity). Operators in a body are
matched by symbol name, so they work from any package.")

(defun find-ugen (symbol)
  "The (name op arity) entry for the operator SYMBOL, or NIL."
  (and (symbolp symbol)
       (assoc (symbol-name symbol) *ugen-arities* :test #'string=)))

;;; Odin text helpers

(defun odin-f64 (x)
  "An exact Odin f64 literal for the double X (a hex bit pattern)."
  (format nil "f64(0h~16,'0X)" (double-bits x)))

(defun odin-string-literal (string)
  "STRING as an Odin string literal."
  (with-output-to-string (s)
    (write-char #\" s)
    (loop for ch across string
          for code = (char-code ch)
          do (cond ((char= ch #\") (write-string "\\\"" s))
                   ((char= ch #\\) (write-string "\\\\" s))
                   ((or (< code 32) (= code 127)) (format s "\\x~2,'0X" code))
                   (t (write-char ch s))))
    (write-char #\" s)))

(defun odin-identifier (string)
  "STRING mapped to a valid Odin identifier: anything but ASCII letters and
digits becomes _, and a leading digit gets a s_ prefix."
  (let ((id (map 'string (lambda (ch)
                           (if (and (< (char-code ch) 128) (alphanumericp ch))
                               (char-downcase ch)
                               #\_))
                 string)))
    (if (or (zerop (length id)) (digit-char-p (char id 0)))
        (concatenate 'string "s_" id)
        id)))

;;; libm functions each op's code calls (declared by the emitter as m_<name>).

(defparameter *libm-functions*
  '((:saw "floor") (:lpf "tan"))
  "The libm functions each ugen's emitted code uses.")

(defun libm-functions-used (ir)
  "The names of the libm functions the nodes of IR use, sorted."
  (sort (remove-duplicates
         (loop for node in ir append (copy-list (rest (assoc (second node) *libm-functions*))))
         :test #'string=)
        #'string<))

;;; Per-ugen code. N is the node id; X, FREQ and Q are Odin expressions.

(defun saw-state-fields (n)
  (list (format nil "n~D_phase" n)))

(defun saw-sample-code (n freq)
  "Lines computing saw node N (local nN) inside the per-sample loop."
  (let ((ph (format nil "n~D_phase" n)))
    (list (format nil "n~D := (2 * ~A) - 1" n ph)
          (format nil "~A += ~A / sr" ph freq)
          (format nil "~A -= m_floor(~A)" ph ph))))

(defun lpf-state-fields (n coefficients-in-state)
  (append (list (format nil "n~D_ic1" n) (format nil "n~D_ic2" n))
          (when coefficients-in-state
            (list (format nil "n~D_a1" n) (format nil "n~D_a2" n) (format nil "n~D_a3" n)))))

(defun lpf-coefficient-code (n freq q)
  "Lines declaring lpf node N's coefficients nN_a1, nN_a2, nN_a3 (and nN_g,
nN_k) as locals, from the Odin expressions FREQ and Q; sr is in scope."
  (list (format nil "n~D_g := m_tan((~A * min(~A, ~A * sr)) / sr)"
                n (odin-f64 pi) freq (odin-f64 0.49d0))
        (format nil "n~D_k := 1 / ~A" n q)
        (format nil "n~D_a1 := 1 / (1 + (n~D_g * (n~D_g + n~D_k)))" n n n n)
        (format nil "n~D_a2 := n~D_g * n~D_a1" n n n)
        (format nil "n~D_a3 := n~D_g * n~D_a2" n n n)))

(defun lpf-sample-code (n x)
  "Lines computing lpf node N (local nN) from input X inside the per-sample
loop; the locals nN_ic1, nN_ic2, nN_a1, nN_a2, nN_a3 hold state and coefficients."
  (list (format nil "n~D_v3 := ~A - n~D_ic2" n x n)
        (format nil "n~D_v1 := (n~D_a1 * n~D_ic1) + (n~D_a2 * n~D_v3)" n n n n n)
        (format nil "n~D_v2 := (n~D_ic2 + (n~D_a2 * n~D_ic1)) + (n~D_a3 * n~D_v3)" n n n n n n)
        (format nil "n~D_ic1 = (2 * n~D_v1) - n~D_ic1" n n n)
        (format nil "n~D_ic2 = (2 * n~D_v2) - n~D_ic2" n n n)
        (format nil "n~D := n~D_v2" n n)))
