#!/bin/sh
# Best-of-5 wall time (ms) of a clean synthdef build, for an empty library and
# for test-tone, using the exact command build-synthdef runs; then best-of-3
# for 20 distinct synthdefs at 1 job and at the :auto job count (on macOS, at
# both the utility and background QoS clamps), each synthdef in its own
# library; then the batched variants: one library holding the same 20
# synthdefs, the 20 split evenly into K batches built in parallel (K the
# :auto job count), and a single evaluation built plain and as a batch of
# one. Fails if SBCL does.
# Usage: tools/bench-build.sh [cache-dir]   (default build/bench-synthdefs)
set -e
cd "$(dirname "$0")/.."
CACHE="${1:-build/bench-synthdefs}"
case "$CACHE" in /*) ;; *) CACHE="$PWD/$CACHE" ;; esac
rm -rf "$CACHE"
mkdir -p "$CACHE"
SBCL="${SBCL:-sbcl}"
OUT="$CACHE.log"
status=0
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
  (flet ((best (name label &optional (fn (function ac:build-synthdef)))
           (let ((best nil))
             (dotimes (i 5)
               (uiop:delete-directory-tree ac:*synthdef-cache-directory* :validate t :if-does-not-exist :ignore)
               (ensure-directories-exist ac:*synthdef-cache-directory*)
               (let ((start (get-internal-real-time)))
                 (funcall fn name)
                 (let ((ms (round (* 1000 (- (get-internal-real-time) start))
                                  internal-time-units-per-second)))
                   (setf best (if best (min best ms) ms)))))
             (when label (format t "~A: ~D ms~%" label best))
             best)))
    (best (quote bench-empty) "empty")
    (let ((plain (best (quote test-tone) "test-tone"))
          (batched (best (quote test-tone) nil
                         (lambda (name) (ac::%build-batch (list name) :block-size 64)))))
      (format t "single evaluation: plain ~D ms, batched ~D ms~%" plain batched)))
  ;; 20 distinct synthdefs: test-tone scaled by 20 different constants.
  (let ((names (loop for i from 1 to 20
                     for name = (intern (format nil "BENCH-TONE-~D" i) :cl-user)
                     do (eval `(ac:defsynth ,name ((freq 220d0) (cutoff 1000d0) (q 0.707d0) (amp 0.25d0))
                                 (out 0 (list (* ,(* 0.05d0 i) amp (lpf (saw freq) cutoff q))
                                              (* ,(* 0.05d0 i) amp (lpf (saw freq) cutoff q))))))
                     collect name))
        (auto (ac:resolve-compile-jobs (ac:profile-setting :compile-jobs))))
    (flet ((run (jobs label)
             (let ((best nil))
               (dotimes (i 3)
                 (uiop:delete-directory-tree ac:*synthdef-cache-directory* :validate t :if-does-not-exist :ignore)
                 (ensure-directories-exist ac:*synthdef-cache-directory*)
                 (let ((start (get-internal-real-time)))
                   (ac::build-synthdefs-separately names :jobs jobs)
                   (let ((ms (round (* 1000 (- (get-internal-real-time) start))
                                    internal-time-units-per-second)))
                     (setf best (if best (min best ms) ms)))))
               (format t "~A: ~D ms~%" label best))))
      (run 1 "20 synthdefs, 1 job")
      (let ((best nil))
        (dotimes (i 3)
          (uiop:delete-directory-tree ac:*synthdef-cache-directory* :validate t :if-does-not-exist :ignore)
          (ensure-directories-exist ac:*synthdef-cache-directory*)
          (let ((start (get-internal-real-time)))
            (ac::%build-batch names :block-size 64)
            (let ((ms (round (* 1000 (- (get-internal-real-time) start))
                             internal-time-units-per-second)))
              (setf best (if best (min best ms) ms)))))
        (format t "rebuild 20, batched: ~D ms~%" best))
      ;; The 20 split evenly into AUTO batches, built at once.
      (let ((best nil)
            (groups (loop for k below auto
                          collect (loop for name in names
                                        for i from 0
                                        when (= k (mod i auto)) collect name))))
        (dotimes (i 3)
          (uiop:delete-directory-tree ac:*synthdef-cache-directory* :validate t :if-does-not-exist :ignore)
          (ensure-directories-exist ac:*synthdef-cache-directory*)
          (let* ((start (get-internal-real-time))
                 (cache ac:*synthdef-cache-directory*)
                 (threads (mapcar (lambda (group)
                                    (bt2:make-thread
                                     (lambda ()
                                       (let ((ac:*synthdef-cache-directory* cache))
                                         (ac::%build-batch group :block-size 64 :limit auto)))))
                                  (remove nil groups))))
            (mapc (function bt2:join-thread) threads)
            (let ((ms (round (* 1000 (- (get-internal-real-time) start))
                             internal-time-units-per-second)))
              (setf best (if best (min best ms) ms)))))
        (format t "rebuild 20, batched in ~D parallel batches: ~D ms~%" auto best))
      (let ((ac::*build-qos* :utility))
        (run auto (format nil "20 synthdefs, ~D jobs~A" auto #+darwin " (utility)" #-darwin "")))
      #+darwin
      (let ((ac::*build-qos* :background))
        (run auto (format nil "20 synthdefs, ~D jobs (background)" auto))))))' \
  --eval '(uiop:quit 0)' > "$OUT" 2>&1 || status=$?
if [ "$status" -ne 0 ]; then
  cat "$OUT" >&2
  rm -rf "$CACHE" "$OUT"
  echo "bench-build: SBCL failed (exit code $status)" >&2
  exit 1
fi
grep -E '^(empty|test-tone|20 synthdefs.*|rebuild 20, batched.*|single evaluation):' "$OUT"
rm -rf "$CACHE" "$OUT"
