(in-package #:acousma)

;;;; Test wrappers: a generated synthdef around one ugen, for the harness
;;;; (acousma/measure) and the contract tests.
;;;;
;;;; The wrapper of ugen U has a parameter for each :coef input of U and for
;;;; each :signal input that has a range (in declaration order), with the
;;;; input's default and its range as the parameter's min and max. Its other
;;;; :signal inputs read audio input channels 0, 1, ... in declaration order,
;;;; and U's output goes to channel 0 of bus 0.

(defun ugen-input-default (input)
  "INPUT's default, else 0 clamped into its range."
  (or (input-default input)
      (let ((range (input-range input)))
        (if range
            (max (first range) (min (second range) 0d0))
            0d0))))

(defun ugen-test-synthdef-name (ugen)
  (intern (format nil "UGEN-TEST/~A" (symbol-name (ugen-name ugen))) '#:acousma))

(defun ugen-test-synthdef (ugen-name &key (block-size 64))
  "Defines and builds (for BLOCK-SIZE) the test wrapper of ugen UGEN-NAME (a
symbol, matched by name). Returns (values synthdef-name library-path). The
build is cached by content hash like any synthdef's."
  (let ((ugen (or (find-ugen ugen-name)
                  (error "No ugen named ~S is defined." ugen-name)))
        (params '())
        (ranges '())
        (args '())
        (channel 0))
    (dolist (input (ugen-inputs ugen))
      (let ((name (input-name input)))
        (if (or (eq (input-role input) :coef) (input-range input))
            (progn
              (push (list name (ugen-input-default input)) params)
              (when (input-range input)
                (push (cons name (input-range input)) ranges))
              (push name args))
            (progn
              (push `(%input ,channel) args)
              (incf channel)))))
    (let ((name (ugen-test-synthdef-name ugen)))
      (define-synthdef name (nreverse params)
                       `((out 0 (,(ugen-name ugen) ,@(nreverse args))))
                       :param-ranges ranges :internal t)
      (values name (build-synthdef name :block-size block-size)))))
