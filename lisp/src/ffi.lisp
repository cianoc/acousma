(in-package #:acousma)

;;;; Paths and the C-ABI client library (client/client.odin).
;;;;
;;;; Nothing here touches the file system or the dynamic loader at compile or
;;;; load time: path defaults are resolved when used, and the library is
;;;; loaded by LOAD-CLIENT-LIBRARY, which BOOT calls. A saved Lisp image
;;;; therefore works, and so does setting the variables after loading.
;;;;
;;;; The foreign functions are called through pointers looked up by
;;;; LOAD-CLIENT-LIBRARY (not DEFCFUN, which would make SBCL warn about an
;;;; undefined alien when the library is not loaded yet).

(defvar *odin-path* nil
  "The Odin executable. NIL means the environment variable ODIN_PATH, else \"odin\".")

(defvar *engine-path* nil
  "The engine executable. NIL means build/acousma-engine under the repository.")

(defvar *client-library-path* nil
  "The client library. NIL means build/libacousma_client.<ext> under the repository.")

(defun shared-library-extension ()
  "The file extension of shared libraries on this platform: \"dylib\" or \"so\"."
  #+darwin "dylib"
  #-darwin "so")

(defun repository-root ()
  "The repository directory: the parent of the directory holding acousma.asd."
  (uiop:pathname-parent-directory-pathname (asdf:system-source-directory "acousma")))

(defun odin-path ()
  (or *odin-path*
      (let ((env (uiop:getenv "ODIN_PATH")))
        (and env (plusp (length env)) env))
      "odin"))

(defun engine-path ()
  (or *engine-path* (merge-pathnames "build/acousma-engine" (repository-root))))

(defun client-library-path ()
  (or *client-library-path*
      (merge-pathnames (format nil "build/libacousma_client.~A" (shared-library-extension))
                       (repository-root))))

;;; Function pointers, set by LOAD-CLIENT-LIBRARY.
(defvar *client-library* nil)
(defvar *ac-attach* nil)
(defvar *ac-detach* nil)
(defvar *ac-send* nil)
(defvar *ac-recv* nil)
(defvar *ac-timing* nil)
(defvar *ac-host-now-ns* nil)

(defun load-client-library ()
  "Loads the client library from *CLIENT-LIBRARY-PATH* (once) and looks up its
exports. Called by BOOT; safe to call any number of times."
  (unless (and *client-library* (cffi:foreign-library-loaded-p *client-library*))
    (let ((path (uiop:native-namestring (client-library-path))))
      (unless (probe-file path)
        (error "Acousma client library ~A not found (run `make client`, or set ~S)."
               path '*client-library-path*))
      (setf *client-library* (cffi:load-foreign-library path))))
  ;; Looked up every time: after an image restart the addresses change.
  (flet ((sym (name)
           (let ((p (cffi:foreign-symbol-pointer name)))
             (when (or (null p) (cffi:null-pointer-p p))
               (error "Acousma client library has no symbol ~A." name))
             p)))
    (setf *ac-attach* (sym "ac_attach")
          *ac-detach* (sym "ac_detach")
          *ac-send* (sym "ac_send")
          *ac-recv* (sym "ac_recv")
          *ac-timing* (sym "ac_timing")
          *ac-host-now-ns* (sym "ac_host_now_ns")))
  *client-library*)

;;; Thin wrappers. See client/client.odin for the contract of each.

(defconstant +recv-invalid+ (- (expt 2 31))
  "ac_recv's result for invalid arguments (I32_MIN).")

(defun %ac-attach (shm-name socket-path)
  "A handle (foreign pointer), or NIL on failure."
  (let ((h (cffi:foreign-funcall-pointer *ac-attach* () :string shm-name :string socket-path :pointer)))
    (if (cffi:null-pointer-p h) nil h)))

(defun %ac-detach (handle)
  (cffi:foreign-funcall-pointer *ac-detach* () :pointer handle :void))

(defun %ac-send (handle octets)
  "1 sent, 0 ring full, -1 error. OCTETS is a simple (unsigned-byte 8) vector."
  (declare (type (simple-array (unsigned-byte 8) (*)) octets))
  (cffi:with-pointer-to-vector-data (p octets)
    (cffi:foreign-funcall-pointer *ac-send* () :pointer handle :pointer p :int32 (length octets) :int32)))

(defun %ac-recv (handle buffer capacity timeout-ms)
  "Bytes received into the foreign BUFFER, 0 on timeout, -needed if CAPACITY is
too small, +RECV-INVALID+ for invalid arguments."
  (cffi:foreign-funcall-pointer *ac-recv* () :pointer handle :pointer buffer
                                :int32 capacity :int32 timeout-ms :int32))

(defun %ac-timing (handle)
  "The engine's timing record as a plist, or NIL on error."
  (cffi:with-foreign-object (out :uint64 4)
    (when (= 1 (cffi:foreign-funcall-pointer *ac-timing* () :pointer handle :pointer out :int32))
      (list :seq (cffi:mem-aref out :uint64 0)
            :sample-time (cffi:mem-aref out :int64 1)
            :host-ns (cffi:mem-aref out :uint64 2)
            :output-latency (cffi:mem-aref out :int64 3)))))

(defun %ac-host-now-ns ()
  (cffi:foreign-funcall-pointer *ac-host-now-ns* () :uint64))

;;; libc

(defun %getpid ()
  (cffi:foreign-funcall "getpid" :int))

(defun %shm-unlink (name)
  "Removes the shared memory object NAME; true if it existed."
  (zerop (cffi:foreign-funcall "shm_unlink" :string name :int)))
