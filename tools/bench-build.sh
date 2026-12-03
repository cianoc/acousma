#!/bin/sh
# Best-of-5 wall time (ms) of a clean synthdef build, for an empty library and
# for test-tone, using the exact command build-synthdef runs.
# Usage: tools/bench-build.sh [cache-dir]   (default build/bench-synthdefs)
set -e
cd "$(dirname "$0")/.."
CACHE="${1:-build/bench-synthdefs}"
case "$CACHE" in /*) ;; *) CACHE="$PWD/$CACHE" ;; esac
rm -rf "$CACHE"
mkdir -p "$CACHE"
SBCL="${SBCL:-sbcl}"
"$SBCL" --noinform --non-interactive \
  --eval '(asdf:load-asd (merge-pathnames "lisp/acousma.asd" (uiop:getcwd)))' \
  --eval '(asdf:load-system :acousma)' \
  --eval "(defparameter cl-user::*cache* \"$CACHE/\")" \
  --eval '
(let ((ac:*synthdef-cache-directory* (pathname cl-user::*cache*)))
  (handler-bind ((ac:single-float-literal (function muffle-warning)))
    (ac:defsynth bench-empty ()
      (out 0 0d0))
    (ac:defsynth test-tone ((freq 220) (cutoff 1000) (q 0.707) (amp 0.25))
      (out 0 (list (* amp (lpf (saw freq) cutoff q))
                   (* amp (lpf (saw freq) cutoff q))))))
  (flet ((best (name label)
           (let ((best nil))
             (dotimes (i 5)
               (uiop:delete-directory-tree ac:*synthdef-cache-directory* :validate t :if-does-not-exist :ignore)
               (ensure-directories-exist ac:*synthdef-cache-directory*)
               (let ((start (get-internal-real-time)))
                 (ac:build-synthdef name)
                 (let ((ms (round (* 1000 (- (get-internal-real-time) start))
                                  internal-time-units-per-second)))
                   (setf best (if best (min best ms) ms)))))
             (format t "~A: ~D ms~%" label best))))
    (best (quote bench-empty) "empty")
    (best (quote test-tone) "test-tone")))' \
  --eval '(uiop:quit 0)' 2>&1 | grep -E '^(empty|test-tone):|rror|debugger' || true
rm -rf "$CACHE"
