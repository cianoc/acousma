#!/bin/sh
# Run the nami-patterns tests (or, with `bench`, the garbage benchmark).
# Usage: lisp/patterns/test.sh [bench]   (from anywhere; SBCL overrides sbcl)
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
if [ "${1:-}" = bench ]; then
  form='(progn (asdf:load-system :nami-patterns/bench) (uiop:symbol-call :nami-patterns/bench :run))'
else
  form='(asdf:test-system :nami-patterns)'
fi
exec "$SBCL" --noinform --non-interactive \
  --eval '(require :asdf)' \
  --eval '(handler-bind ((error (lambda (c) (format *error-output* "~&ERROR: ~A~%" c) (sb-ext:exit :code 1 :abort t)))) (asdf:load-asd (merge-pathnames "lisp/patterns/nami-patterns.asd" (uiop:getcwd))))' \
  --eval "(handler-bind ((error (lambda (c) (format *error-output* \"~&ERROR: ~A~%\" c) (sb-ext:exit :code 1 :abort t)))) $form)"
