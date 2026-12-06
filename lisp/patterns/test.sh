#!/bin/sh
# Run the nami-patterns tests, the documentation tooling tests and the
# nami-play tests that need no engine; with `engine`, the nami-play tests that
# boot the engine (make engine client first); with `bench`, the garbage
# benchmark; with `docs`, regenerate docs/reference.
# Usage: lisp/patterns/test.sh [engine|bench|docs]   (from anywhere; SBCL overrides sbcl)
set -u
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
SBCL=${SBCL:-sbcl}
pinned=$(cat "$here/sbcl-version")
have=$($SBCL --version | awk '{print $2}')
if [ "$have" != "$pinned" ]; then
  echo "SBCL version mismatch: $SBCL is '$have', but nami-patterns requires exactly $pinned (lisp/patterns/sbcl-version)." >&2
  exit 1
fi
cd "$root" || exit 1
if [ "${1:-}" = engine ]; then
  case $(uname -s) in Darwin) ext=dylib ;; *) ext=so ;; esac
  for f in build/acousma-engine "build/libacousma_client.$ext"; do
    if [ ! -e "$f" ]; then
      echo "missing $f: run 'make engine client' first." >&2
      exit 1
    fi
  done
  form='(handler-case (asdf:test-system :nami-play/engine-tests) (error (c) (format *error-output* "~&ERROR: ~A~%" c) (finish-output) (sb-ext:exit :code 1 :abort t)))'
elif [ "${1:-}" = bench ]; then
  form='(progn (asdf:load-system :nami-patterns/bench) (uiop:symbol-call :nami-patterns/bench :run))'
elif [ "${1:-}" = docs ]; then
  form='(progn (asdf:load-system :nami-play) (asdf:load-system :nami-patterns/doc-tools) (dolist (name (list "nami-patterns" "nami-play")) (uiop:symbol-call :nami-patterns/doc-tools :write-reference name (merge-pathnames (format nil "docs/reference/~A.md" name) (uiop:getcwd)))))'
else
  # Run both suites even when the first fails; exit nonzero on any failure.
  form='(let ((ok t)) (dolist (s (list :nami-patterns :nami-patterns/doc-tests :nami-play)) (handler-case (asdf:test-system s) (error (c) (format *error-output* "~&ERROR: ~A~%" c) (setf ok nil)))) (unless ok (finish-output) (sb-ext:exit :code 1 :abort t)))'
fi
exec "$SBCL" --noinform --non-interactive \
  --eval '(require :asdf)' \
  --eval '(let ((s (merge-pathnames "quicklisp/setup.lisp" (user-homedir-pathname)))) (when (and (probe-file s) (not (find-package :ql))) (load s)))' \
  --eval '(handler-bind ((error (lambda (c) (format *error-output* "~&ERROR: ~A~%" c) (sb-ext:exit :code 1 :abort t)))) (dolist (f (list "lisp/acousma.asd" "lisp/patterns/nami-patterns.asd" "lisp/patterns/nami-play.asd")) (asdf:load-asd (merge-pathnames f (uiop:getcwd)))))' \
  --eval "(handler-bind ((error (lambda (c) (format *error-output* \"~&ERROR: ~A~%\" c) (sb-ext:exit :code 1 :abort t)))) $form)"
