(in-package #:nami-play/engine-tests)

;;; A minimal WAV reader for the tests: RIFF/WAVE with a fmt chunk and a data
;;; chunk, unknown chunks skipped. Reads IEEE float (format 3, 32 or 64 bit),
;;; PCM of 16 bits (format 1) and WAVE_FORMAT_EXTENSIBLE over those.

(defstruct (wav (:constructor make-wav (sample-rate channels frames data)))
  sample-rate channels frames
  data)                                 ; one (simple-array double-float) per channel

(defun wav-octets (path)
  (with-open-file (s path :element-type '(unsigned-byte 8))
    (let ((v (make-array (file-length s) :element-type '(unsigned-byte 8))))
      (read-sequence v s)
      v)))

(defun le (octets start n &optional signed)
  (let ((v 0))
    (dotimes (i n)
      (setf v (logior v (ash (aref octets (+ start i)) (* 8 i)))))
    (if (and signed (logbitp (1- (* 8 n)) v)) (- v (ash 1 (* 8 n))) v)))

(defun tag (octets start)
  (map 'string #'code-char (subseq octets start (+ start 4))))

(defun decode-sample (octets pos format bits)
  (cond ((and (= format 3) (= bits 32))
         (coerce (sb-kernel:make-single-float (le octets pos 4 t)) 'double-float))
        ((and (= format 3) (= bits 64))
         (sb-kernel:make-double-float (le octets (+ pos 4) 4 t) (le octets pos 4)))
        ((and (= format 1) (= bits 16))
         (/ (le octets pos 2 t) 32768d0))
        (t (error "unsupported WAV sample format ~D, ~D bits" format bits))))

(defun read-wav (path)
  "Reads the WAV file at PATH into a WAV."
  (let ((o (wav-octets path))
        (format nil) (channels nil) (rate nil) (bits nil) (data nil))
    (unless (and (string= (tag o 0) "RIFF") (string= (tag o 8) "WAVE"))
      (error "~A is not a RIFF/WAVE file" path))
    (loop with pos = 12
          while (<= (+ pos 8) (length o))
          do (let ((id (tag o pos)) (size (le o (+ pos 4) 4)) (body (+ pos 8)))
               (cond ((string= id "fmt ")
                      (setf format (le o body 2) channels (le o (+ body 2) 2)
                            rate (le o (+ body 4) 4) bits (le o (+ body 14) 2))
                      (when (= format #xFFFE) ; extensible: the sub-format leads
                        (setf format (le o (+ body 24) 2))))
                     ((string= id "data")
                      (setf data (cons body (min size (- (length o) body))))))
               (setf pos (+ body size (mod size 2)))))
    (unless (and format data)
      (error "~A has no fmt or data chunk" path))
    (let* ((width (/ bits 8))
           (frames (floor (cdr data) (* width channels)))
           (out (loop repeat channels
                      collect (make-array frames :element-type 'double-float))))
      (dotimes (i frames)
        (dotimes (c channels)
          (setf (aref (nth c out) i)
                (decode-sample o (+ (car data) (* width (+ (* i channels) c))) format bits))))
      (make-wav rate channels frames out))))
