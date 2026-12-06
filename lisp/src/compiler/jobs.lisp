(in-package #:acousma)

;;;; Parallel synthdef builds. Each `odin build` is single-threaded and runs
;;;; at low priority (see PRIORITY-COMMAND); BUILD-SYNTHDEFS runs several at
;;;; once on a pool of threads, as many as the :COMPILE-JOBS profile setting
;;;; allows.

(define-condition synth-build-errors (error)
  ((failures :initarg :failures :reader synth-build-errors-failures))
  (:report (lambda (c s)
             (let ((failures (synth-build-errors-failures c)))
               (format s "~D synthdef build~:P failed: ~{~S~^, ~}."
                       (length failures) (mapcar #'synth-build-error-name failures))
               (dolist (f failures)
                 (format s "~%~%~A" f))))))

;;; How many jobs

(defvar *cpu-count* nil "Cached by AVAILABLE-CPU-COUNT.")

(defun cpu-count-save-hook () (setf *cpu-count* nil))
(pushnew 'cpu-count-save-hook sb-ext:*save-hooks*)

(defun cpu-count-tool ()
  "argv of the command printing the usable CPU count, or NIL. Looked up by
absolute path, not through PATH."
  #+darwin (and (probe-file "/usr/sbin/sysctl") (list "/usr/sbin/sysctl" "-n" "hw.activecpu"))
  #-darwin (let ((nproc (find-if #'probe-file '("/usr/bin/nproc" "/bin/nproc"))))
             (and nproc (list nproc))))

(defun available-cpu-count ()
  "The number of CPUs this process may use: `sysctl -n hw.activecpu` on macOS,
`nproc` (which honours the affinity mask) on Linux. At least 1; if the
count cannot be found, warns once and answers 1."
  (or *cpu-count*
      (setf *cpu-count*
            (let* ((tool (cpu-count-tool))
                   (n (and tool
                           (ignore-errors
                            (parse-integer (uiop:run-program tool :output :string)
                                           :junk-allowed t)))))
              (cond ((and n (>= n 1)) n)
                    (t (warn "Cannot find the CPU count (~:[no tool found~;~:*~A failed~]); ~
assuming 1, so synthdef builds run one at a time. Set :compile-jobs to an integer."
                             (car (cpu-count-tool)))
                       1))))))

(defun resolve-compile-jobs (setting &key (cores (available-cpu-count)) (audio-threads 1))
  "The number of concurrent builds for the :COMPILE-JOBS SETTING. :AUTO is 1
when CORES is at most 4, else (max 1 (min 8 (- cores audio-threads 2))): a
machine with few cores keeps them for audio. An integer is used as given
(at least 1)."
  (cond ((eq setting :auto)
         (if (<= cores 4)
             1
             (max 1 (min 8 (- cores audio-threads 2)))))
        ((typep setting '(integer 1)) setting)
        (t (error "~S is not :AUTO or a positive integer (:compile-jobs)." setting))))

;;; The pool

(defmacro with-captured-specials ((&rest vars) &body body)
  "Returns a function running BODY with VARS bound, in another thread, to
their values in this one."
  (let ((temps (mapcar (lambda (v) (gensym (symbol-name v))) vars)))
    `(let ,(mapcar #'list temps vars)
       (lambda ()
         (let ,(mapcar #'list vars temps)
           ,@body)))))

(defun build-synthdefs (names &key (block-size (default-block-size))
                                (jobs (resolve-compile-jobs (profile-setting :compile-jobs))))
  "Builds the synthdefs NAMES for BLOCK-SIZE and returns a list of (library
hash) in the order of NAMES. Names with one hash share one build. When two
or more hashes are not cached they are built together, in one batched
library (%BUILD-BATCH), each under its own hash, so they share its path. If
that build fails, they are built one by one in parallel instead (see
BUILD-SYNTHDEFS-SEPARATELY): the ones that build are cached and the failures
are signalled together as SYNTH-BUILD-ERRORS, each with its own error. JOBS
(default: the :COMPILE-JOBS setting) is the limit on `odin build` runs in
the whole process, and the size of the fallback's thread pool."
  (check-type block-size (integer 1))
  (check-type jobs (integer 1))
  (let ((pending '())                   ; (hash . name) of each uncached hash
        (batch-error nil))
    (dolist (name names)
      (let ((hash (synthdef-hash name block-size)))
        (unless (or (find hash pending :key #'car :test #'string=)
                    (cached-library hash))
          (push (cons hash name) pending))))
    (when (>= (length pending) 2)
      (handler-case (%build-batch (mapcar #'cdr (reverse pending)) :block-size block-size :limit jobs)
        ;; Rebuilt one by one below, which names the failing synthdefs.
        (synth-build-error (e) (setf batch-error e))))
    ;; After a batch every hash is cached, so this builds nothing.
    (prog1 (build-synthdefs-separately names :block-size block-size :jobs jobs)
      (when batch-error
        (warn "A batched build failed, but each of its synthdefs built on its own:~%~A"
              batch-error)))))

(defun build-synthdefs-separately (names &key (block-size (default-block-size))
                                           (jobs (resolve-compile-jobs (profile-setting :compile-jobs))))
  "Builds each of the synthdefs NAMES for BLOCK-SIZE in its own library and
returns a list of (library hash) in the order of NAMES; a cached hash
(CACHED-LIBRARY) is not rebuilt. Names with one hash share one build. Waits
for every build; if any failed, then signals SYNTH-BUILD-ERRORS listing the
failures, once the libraries that did build are in the cache. JOBS is both
the size of this call's thread pool and the limit on `odin build` runs in
the whole process: builds from other threads, and BUILD-SYNTHDEF, count
towards it. BUILD-SYNTHDEFS's fallback when a batch fails."
  (check-type block-size (integer 1))
  (check-type jobs (integer 1))
  (let* ((hashes (mapcar (lambda (name) (synthdef-hash name block-size)) names))
         (unique '())
         (results (make-hash-table :test 'equal)) ; hash -> library
         (failures '())
         (other-error nil)             ; (name . condition), the first non-build error
         (lock (bt2:make-lock :name "acousma build queue")))
    (loop for name in names for hash in hashes
          do (pushnew (cons hash name) unique :key #'car :test #'string=))
    (setf unique (nreverse unique))
    (flet ((work ()
             (loop
               (let ((job (bt2:with-lock-held (lock) (pop unique))))
                 (unless job (return))
                 (handler-case
                     (multiple-value-bind (library hash) (build-synthdef-1 (cdr job) block-size jobs)
                       ;; The worker computes its own hash; a mismatch would file the
                       ;; wrong library under the caller's hash.
                       (unless (string= hash (car job))
                         (error "the build thread's hash ~A differs from the caller's ~A; ~
something affecting the hash is bound differently in build threads" hash (car job)))
                       (bt2:with-lock-held (lock) (setf (gethash (car job) results) library)))
                   (synth-build-error (e)
                     (bt2:with-lock-held (lock) (push e failures)))
                   (error (e)
                     (bt2:with-lock-held (lock)
                       (setf other-error (or other-error (cons (cdr job) e))))))))))
      (let ((count (min jobs (length unique))))
        (if (<= count 1)
            (work)
            (let ((threads
                    (loop repeat count
                          collect (bt2:make-thread
                                   (with-captured-specials (*synthdef-cache-directory*
                                                            *extra-odin-flags* *build-flags-hook*
                                                            *build-qos* *odin-path*)
                                     (work))
                                   :name "acousma synthdef build"))))
              (mapc #'bt2:join-thread threads)))))
    (when other-error
      (error "Building synthdef ~S failed: ~A" (car other-error) (cdr other-error)))
    (when failures
      (error 'synth-build-errors
             :failures (sort failures #'<
                             :key (lambda (f) (or (position (synth-build-error-name f) names) 0)))))
    (mapcar (lambda (hash) (list (gethash hash results) hash)) hashes)))

(defun build-synthdef (name &key (block-size (default-block-size)))
  "Builds synthdef NAME for BLOCK-SIZE and returns the library's path,
<cache>/<hash>/synth.<ext> (or, if the hash was built in a batch, that
batch's library), and the hash as a second value. A cache hit
returns without building, so identical bodies under different names share
one build. It is one job of the build queue (see BUILD-SYNTHDEFS) and runs in
the calling thread, at low priority and on one thread; a failure signals
SYNTH-BUILD-ERROR with Odin's output."
  (check-type block-size (integer 1))
  (build-synthdef-1 name block-size (resolve-compile-jobs (profile-setting :compile-jobs))))
