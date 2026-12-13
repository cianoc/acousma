;;;; Scala .scl (scales) and .kbm (keyboard mappings), read and written.
;;;; Format: https://www.huygens-fokker.org/scala/scl_format.html

(in-package #:nami-scales)

(defstruct (kbm (:constructor %make-kbm (size first-key last-key middle-key
                                         reference-key reference-freq
                                         period-degree mapping))
                (:copier nil))
  (size 0 :read-only t)
  (first-key 0 :read-only t)
  (last-key 127 :read-only t)
  (middle-key 60 :read-only t)
  (reference-key 69 :read-only t)
  (reference-freq 440d0 :read-only t)
  (period-degree 12 :read-only t)
  (mapping #() :type simple-vector :read-only t))

(setf (documentation 'kbm 'type)
      "A Scala keyboard mapping (.kbm), from READ-KBM: which keys map to which
scale degrees, and the reference key and frequency.

Examples:
(typep (read-kbm (make-string-input-stream \"0
0
127
60
69
440.0
12
\")) 'kbm)
=> T")

(macrolet ((doc (name text)
             `(setf (documentation ',name 'function)
                    ,(format nil "~A~%~%Examples:~%(~(~A~) (read-kbm (make-string-input-stream \"! a.kbm~%12~%0~%127~%60~%69~%440.0~%12~%0~%x~%2~%3~%4~%5~%6~%7~%8~%9~%10~%11~%\")))~%=> ~A"
                             text name
                             (ecase name
                               (kbm-p "T")
                               (kbm-size "12")
                               (kbm-first-key "0")
                               (kbm-last-key "127")
                               (kbm-middle-key "60")
                               (kbm-reference-key "69")
                               (kbm-reference-freq "440.0d0")
                               (kbm-period-degree "12")
                               (kbm-mapping "#(0 NIL 2 3 4 5 6 7 8 9 10 11)"))))))
  (doc kbm-p "Return true when X is a KBM.")
  (doc kbm-size "Return the size of the KBM's mapping pattern; 0 means a linear mapping, key k to degree k minus the middle key.")
  (doc kbm-first-key "Return the first key the KBM maps; keys below it are unmapped.")
  (doc kbm-last-key "Return the last key the KBM maps; keys above it are unmapped.")
  (doc kbm-middle-key "Return the KBM's middle key, where the first entry of the mapping (degree 0) is.")
  (doc kbm-reference-key "Return the KBM's reference key, the key whose frequency is given.")
  (doc kbm-reference-freq "Return the frequency of the KBM's reference key, a double-float in Hz.")
  (doc kbm-period-degree "Return the scale degree the KBM treats as the formal octave: one repeat of its mapping moves by this many degrees.")
  (doc kbm-mapping "Return the KBM's mapping: a simple vector of scale degrees, nil for an unmapped key (x)."))

;;; Lines

(defun source-lines (source)
  "Call with the lines of SOURCE (a stream, or a pathname or namestring) and
its file name (nil for a stream). Returns (values lines file)."
  (flet ((slurp (s) (loop for line = (read-line s nil) while line collect line)))
    (etypecase source
      (stream (values (slurp source) nil))
      ((or string pathname)
       (with-open-file (s source :external-format :latin-1)
         (values (slurp s) (namestring source)))))))

(defun first-token (line)
  "The first whitespace-separated token of LINE, or nil when it is blank."
  (let* ((blank '(#\Space #\Tab #\Return))
         (start (position-if-not (lambda (c) (member c blank)) line)))
    (when start
      (subseq line start (or (position-if (lambda (c) (member c blank)) line :start start)
                             (length line))))))

(defun comment-line-p (line)
  (and (plusp (length line)) (char= (char line 0) #\!)))

(defun scala-fail (file line detail &optional value)
  (error 'scala-error :file file :line line :detail detail :value value))

(defun all-digits-p (s)
  (and (plusp (length s)) (every #'digit-char-p s)))

(defun parse-scala-integer (token file line what)
  (let ((neg (and (plusp (length token)) (char= (char token 0) #\-))))
    (unless (and token (all-digits-p (if neg (subseq token 1) token)))
      (scala-fail file line (format nil "~A must be an integer" what) token))
    (parse-integer token)))

(defun parse-scala-decimal (token file line what)
  "TOKEN as a double-float: digits with one dot, no sign and no exponent, or
plain digits."
  (let ((dot (position #\. token)))
    (unless (and token
                 (if dot
                     (and (= 1 (count #\. token))
                          (every #'digit-char-p (remove #\. token))
                          (> (length token) 1))
                     (all-digits-p token)))
      (scala-fail file line (format nil "~A must be a non-negative decimal number" what) token))
    (let ((*read-default-float-format* 'double-float)
          (*read-eval* nil)
          (text (cond ((null dot) (concatenate 'string token ".0"))
                      ((zerop dot) (concatenate 'string "0" token))
                      ((= dot (1- (length token))) (concatenate 'string token "0"))
                      (t token))))
      (coerce (read-from-string text) 'double-float))))

(defun parse-scala-pitch (token file line)
  "A Scala pitch token: with a dot, cents (a double-float); otherwise a ratio
n/d or an integer n (n/1)."
  (cond ((null token) (scala-fail file line "missing pitch"))
        ((find #\. token) (parse-scala-decimal token file line "a pitch in cents"))
        (t (let ((slash (position #\/ token)))
             (if slash
                 (let ((n (subseq token 0 slash)) (d (subseq token (1+ slash))))
                   (unless (and (all-digits-p n) (all-digits-p d))
                     (scala-fail file line "a ratio must be n/d with positive integers" token))
                   (let ((den (parse-integer d)))
                     (when (zerop den)
                       (scala-fail file line "a ratio's denominator must not be 0" token))
                     (/ (parse-integer n) den)))
                 (progn
                   (unless (all-digits-p token)
                     (scala-fail file line "a pitch must be cents (with a dot), n/d or n" token))
                   (parse-integer token)))))))

;;; .scl

(defun read-scl (source &key name)
  "Read a Scala scale from SOURCE (a stream, or a pathname or namestring) and
return a TUNING whose description is the file's description line and whose
NAME is the keyword NAME (nil by default). Lines starting with ! are comments.
After the description comes the number of pitches, then one pitch per line
(only the first token counts): with a dot it is cents, otherwise a ratio n/d
or an integer n meaning n/1. The last pitch is the period. Pitches must
ascend. Any malformed line, too few pitches, or extra pitches signal
SCALA-ERROR with the file name and line number.

Examples:
(tuning-steps (read-scl (make-string-input-stream \"! test.scl
!
A small scale
 3
!
5/4
 701.955 fifth
2
\")))
=> #(1 5/4 701.955d0)
(handler-case (read-scl (make-string-input-stream \"x
2
5/4
3/0
\"))
  (scala-error (c) (scala-error-line c)))
=> 4"
  (multiple-value-bind (lines file) (source-lines source)
    (let ((description nil) (count nil) (pitches '()) (last-line 0))
      (loop for line in lines
            for n from 1
            do (setf last-line n)
               (cond ((comment-line-p line))
                     ((null description)
                      (setf description (string-trim '(#\Space #\Tab #\Return) line)))
                     ((null count)
                      (setf count (parse-scala-integer (first-token line) file n
                                                       "the number of pitches"))
                      (unless (plusp count)
                        (scala-fail file n "the number of pitches must be at least 1" count)))
                     ((< (length pitches) count)
                      (let ((p (parse-scala-pitch (first-token line) file n)))
                        (when (and (rationalp p) (not (plusp p)))
                          (scala-fail file n "a ratio must be positive" p))
                        (let ((prev (if pitches (step-value-cents (car (first pitches))) 0d0)))
                          (unless (> (step-value-cents p) prev)
                            (scala-fail file n "pitches must ascend above 1/1" p)))
                        (push (cons p n) pitches)))
                     ((first-token line)
                      (scala-fail file n "more pitches than the count says" (first-token line)))))
      (cond ((null description) (scala-fail file (1+ last-line) "no description line"))
            ((null count) (scala-fail file (1+ last-line) "no pitch count"))
            ((< (length pitches) count)
             (scala-fail file (1+ last-line)
                         (format nil "~D pitches given, ~D expected" (length pitches) count))))
      (let ((values (mapcar #'car (reverse pitches))))
        (build-tuning (butlast values) (car (last values))
                      :name name :description description)))))

(defun scala-pitch-string (v)
  (if (rationalp v)
      (format nil "~D/~D" (numerator v) (denominator v))
      (let ((s (let ((*read-default-float-format* 'double-float))
                 (prin1-to-string v))))
        (if (find-if (lambda (c) (member c '(#\e #\E #\d #\D))) s)
            (format nil "~,12F" v)
            s))))

(defun write-scl (tuning stream)
  "Write TUNING to STREAM in Scala .scl format: a comment line, the
description (or the name, or \"Nami tuning\"), the count, then each step after
the first and the period, ratios as n/d and cents with a dot. READ-SCL reads it
back to the same steps and period. Returns TUNING.

Examples:
(let ((text (with-output-to-string (s) (write-scl (make-tuning :ratios '(3/2)) s))))
  (tuning-steps (read-scl (make-string-input-stream text))))
=> #(1 3/2)"
  (format stream "! written by nami-scales~%~A~% ~D~%"
          (or (tuning-description tuning)
              (and (tuning-name tuning) (string-downcase (tuning-name tuning)))
              "Nami tuning")
          (tuning-size tuning))
  (loop for i from 1 below (tuning-size tuning)
        do (format stream "~A~%" (scala-pitch-string (svref (tuning-steps tuning) i))))
  (format stream "~A~%" (scala-pitch-string (tuning-period tuning)))
  tuning)

;;; .kbm

(defun read-kbm (source)
  "Read a Scala keyboard mapping from SOURCE (a stream, or a pathname or
namestring) and return a KBM. Lines starting with ! are comments. In order:
the map size, the first and last keys mapped, the middle key, the reference
key, the reference frequency, the degree that is the formal octave, then one
line per mapping entry, a scale degree or x for an unmapped key. Malformed or
missing lines, or extra entries, signal SCALA-ERROR with the file name and line.

Examples:
(kbm-mapping (read-kbm (make-string-input-stream \"! a.kbm
3
0
127
60
69
440
3
0
x
2
\")))
=> #(0 NIL 2)"
  (multiple-value-bind (lines file) (source-lines source)
    (let ((header '()) (mapping '()) (size nil) (last-line 0))
      (loop for line in lines
            for n from 1
            for token = (first-token line)
            do (setf last-line n)
               (cond ((comment-line-p line))
                     ((< (length header) 7)
                      (push (if (= (length header) 5)
                                (parse-scala-decimal token file n "the reference frequency")
                                (parse-scala-integer token file n "a mapping header field"))
                            header)
                      (when (= (length header) 1)
                        (setf size (first header))
                        (when (minusp size)
                          (scala-fail file n "the map size must not be negative" size))))
                     ((< (length mapping) size)
                      (push (if (equal token "x")
                                nil
                                (parse-scala-integer token file n "a mapping entry (or x)"))
                            mapping))
                     (token (scala-fail file n "more mapping entries than the map size" token))))
      (when (< (length header) 7)
        (scala-fail file (1+ last-line) "the mapping header needs 7 lines"))
      (when (< (length mapping) size)
        (scala-fail file (1+ last-line)
                    (format nil "~D mapping entries given, ~D expected" (length mapping) size)))
      (destructuring-bind (period-degree freq ref middle last first sz) header
        (unless (plusp freq)
          (scala-fail file nil "the reference frequency must be positive" freq))
        (%make-kbm sz first last middle ref freq period-degree
                   (coerce (reverse mapping) 'simple-vector))))))
