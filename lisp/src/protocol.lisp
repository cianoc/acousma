(in-package #:acousma)

;;;; Wire protocol v3, the Lisp side of engine/core/protocol.odin, which it
;;;; must match byte for byte.
;;;;
;;;; Little-endian, packed (no alignment). Header, 16 bytes: size u32 (whole
;;;; message), type u16, flags u16 (0), request_id u64. Strings are a u16
;;;; byte length followed by UTF-8. Doubles are IEEE 754 binary64 bit
;;;; patterns. Decoding is strict, like the engine's: the size field must
;;;; equal the length, every field must fit and the payload must be consumed
;;;; exactly; anything else signals MALFORMED-MESSAGE.

(defconstant +protocol-version+ 3)
(defconstant +header-size+ 16)

(defparameter *command-types*
  '((:hello . 1) (:load-synthdef . 2) (:new-node . 3) (:set-param . 4)
    (:free-node . 5) (:render . 6) (:quit . 7))
  "Command names and their type codes.")

(defconstant +msg-ok+ 100)
(defconstant +msg-hello-ok+ 101)
(defconstant +msg-error+ 102)
(defconstant +msg-late+ 103)

(defparameter *error-kinds*
  #(nil :bad-message :protocol-version :load-failed :unknown-synthdef
    :unknown-node :bad-param :not-offline :io-error :invalid-argument)
  "Error_Kind codes 1..9 as keywords, indexed by code.")

(define-condition malformed-message (error)
  ((reason :initarg :reason :reader malformed-message-reason))
  (:report (lambda (c s) (format s "Malformed Acousma message: ~A" (malformed-message-reason c)))))

(defun command-type-code (type)
  "TYPE is a code (1..7) or a keyword such as :SET-PARAM."
  (cond ((and (integerp type) (rassoc type *command-types*)) type)
        ((and (symbolp type) (cdr (assoc type *command-types*))))
        (t (error "Unknown Acousma command type ~S." type))))

;;; Doubles <-> bits

(defun double-bits (x)
  "The binary64 bit pattern of X (converted to double-float) as a u64."
  (ldb (byte 64 0) (sb-kernel:double-float-bits (float x 1d0))))

(defun bits-double (u)
  "The double-float whose binary64 bit pattern is the u64 U."
  (let ((hi (ldb (byte 32 32) u)))
    (sb-kernel:make-double-float (if (logbitp 31 hi) (- hi (ash 1 32)) hi)
                                 (ldb (byte 32 0) u))))

;;; Writer: an adjustable octet vector.

(defun put-uint (out value nbytes)
  (dotimes (i nbytes)
    (vector-push-extend (ldb (byte 8 (* 8 i)) value) out)))

(defun put-u8 (out v) (check-type v (unsigned-byte 8)) (put-uint out v 1))
(defun put-u16 (out v) (check-type v (unsigned-byte 16)) (put-uint out v 2))
(defun put-u32 (out v) (check-type v (unsigned-byte 32)) (put-uint out v 4))
(defun put-u64 (out v) (check-type v (unsigned-byte 64)) (put-uint out v 8))
(defun put-i64 (out v) (check-type v (signed-byte 64)) (put-uint out (ldb (byte 64 0) v) 8))
(defun put-f64 (out v) (check-type v real) (put-uint out (double-bits v) 8))

(defun put-str (out s)
  (let ((octets (sb-ext:string-to-octets (if (pathnamep s) (uiop:native-namestring s) s)
                                         :external-format :utf-8)))
    (unless (<= (length octets) #xffff)
      (error "String of ~D UTF-8 bytes is too long for the wire (max 65535)." (length octets)))
    (put-u16 out (length octets))
    (loop for b across octets do (vector-push-extend b out))))

(defun render-format-code (format)
  (case format
    ((0 :f32) 0)
    ((1 :f64) 1)
    (t (error "RENDER format must be 0, 1, :F32 or :F64, not ~S." format))))

(defun encode-command (type request-id &rest fields)
  "Encodes a command as a simple (unsigned-byte 8) vector. TYPE is a code or
keyword; FIELDS are, in order:

  1 :hello          protocol-version
  2 :load-synthdef  entries: a non-empty list of (path descriptor display-name),
                    path a string or pathname, the others strings
  3 :new-node       node-id def-name time frac params
  4 :set-param      node-id time frac index value
  5 :free-node      node-id time frac
  6 :render         until path format (0 or :f32, 1 or :f64)
  7 :quit

PARAMS is a flat list of alternating parameter index and value, e.g. (0 220).
TIME is in samples (-1 = as soon as possible). Every f64 field (frac, value)
accepts any real and is converted to double-float."
  (let* ((code (command-type-code type))
         (out (make-array 64 :element-type '(unsigned-byte 8) :adjustable t :fill-pointer 0))
         (arity (ecase code (1 1) (2 1) (3 5) (4 5) (5 3) (6 3) (7 0))))
    (unless (= (length fields) arity)
      (error "Command ~S takes ~D field~:P, got ~D: ~S." type arity (length fields) fields))
    (check-type request-id (unsigned-byte 64))
    (put-u32 out 0)                     ; size, patched below
    (put-u16 out code)
    (put-u16 out 0)                     ; flags
    (put-u64 out request-id)
    (destructuring-bind (&optional a b c d e) fields
      (ecase code
        (1 (put-u32 out a))
        (2 (check-type a cons)
         (unless (and (<= 1 (length a) #xffff)
                      (every (lambda (entry) (and (listp entry) (= (length entry) 3))) a))
           (error "LOAD_SYNTHDEF entries must be a list of 1 to 65535 (path descriptor display-name): ~S." a))
         (put-u16 out (length a))
         (dolist (entry a)
           (dolist (field entry) (put-str out field))))
        (3 (check-type e list)
         (unless (evenp (length e))
           (error "NEW_NODE parameters must alternate index and value: ~S." e))
         (put-u64 out a) (put-str out b) (put-i64 out c) (put-f64 out d)
         (put-u16 out (/ (length e) 2))
         (loop for (index value) on e by #'cddr
               do (put-u16 out index) (put-f64 out value)))
        (4 (put-u64 out a) (put-i64 out b) (put-f64 out c) (put-u16 out d) (put-f64 out e))
        (5 (put-u64 out a) (put-i64 out b) (put-f64 out c))
        (6 (put-i64 out a) (put-str out b) (put-u8 out (render-format-code c)))
        (7)))
    (let ((result (make-array (length out) :element-type '(unsigned-byte 8))))
      (replace result out)
      (let ((size (length result)))
        (dotimes (i 4) (setf (aref result i) (ldb (byte 8 (* 8 i)) size))))
      result)))

;;; Reader

(defun decode-reply (octets)
  "Decodes one reply message (a vector of octets) into a plist:

  (:type :ok       :request-id r)
  (:type :hello-ok :request-id r :client-id c :protocol-version v
                   :sample-rate f :block-size b :num-outputs n :output-latency l)
  (:type :error    :request-id r :kind k :node-id n :message m)
  (:type :late     :request-id 0 :node-id n :late-by k)

KIND is one of :BAD-MESSAGE :PROTOCOL-VERSION :LOAD-FAILED :UNKNOWN-SYNTHDEF
:UNKNOWN-NODE :BAD-PARAM :NOT-OFFLINE :IO-ERROR :INVALID-ARGUMENT. Signals MALFORMED-MESSAGE."
  (let ((pos 0)
        (len (length octets)))
    (labels ((bad (fmt &rest args)
               (error 'malformed-message :reason (apply #'format nil fmt args)))
             (take (n)
               (when (> (+ pos n) len)
                 (bad "truncated (needs ~D more bytes at offset ~D of ~D)" n pos len))
               (prog1 pos (incf pos n)))
             (uint (n)
               (let ((start (take n)) (v 0))
                 (dotimes (i n v)
                   (setf v (logior v (ash (aref octets (+ start i)) (* 8 i)))))))
             (i64 () (let ((u (uint 8))) (if (logbitp 63 u) (- u (ash 1 64)) u)))
             (f64 () (bits-double (uint 8)))
             (str ()
               (let* ((n (uint 2))
                      (start (take n))
                      (bytes (make-array n :element-type '(unsigned-byte 8))))
                 (replace bytes octets :start2 start :end2 (+ start n))
                 (handler-case (sb-ext:octets-to-string bytes :external-format :utf-8)
                   (error () (bad "string is not valid UTF-8"))))))
      (when (< len +header-size+)
        (bad "~D bytes is shorter than the ~D-byte header" len +header-size+))
      (let ((size (uint 4))
            (type (uint 2))
            (request-id (progn (uint 2) (uint 8))))
        (unless (= size len)
          (bad "size field ~D but ~D bytes" size len))
        (let ((plist
                (cond
                  ((= type +msg-ok+)
                   (list :type :ok :request-id request-id))
                  ((= type +msg-hello-ok+)
                   (list :type :hello-ok :request-id request-id
                         :client-id (uint 2) :protocol-version (uint 4)
                         :sample-rate (f64) :block-size (uint 4)
                         :num-outputs (uint 4) :output-latency (i64)))
                  ((= type +msg-error+)
                   (let ((code (uint 2)))
                     (unless (<= 1 code 9)
                       (bad "unknown error kind ~D" code))
                     (list :type :error :request-id request-id
                           :kind (aref *error-kinds* code) :node-id (uint 8) :message (str))))
                  ((= type +msg-late+)
                   (list :type :late :request-id request-id :node-id (uint 8) :late-by (i64)))
                  (t (bad "unknown reply type ~D" type)))))
          (unless (= pos len)
            (bad "~D trailing bytes" (- len pos)))
          plist)))))
