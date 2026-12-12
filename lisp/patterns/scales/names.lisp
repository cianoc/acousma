;;;; Note names: letters, sharps and flats, ups and downs, octaves.
;;;;
;;;; A naming maps a spelling and an octave to a step. Two kinds:
;;;; - (:fifths n fifth ups-p): letters from a chain of fifths of FIFTH steps
;;;;   in an N-step period; a sharp is the apotome (7 fifths less 4 periods);
;;;;   UPS-P allows ^ and v (one step each). C in octave -1 is step 0, so C4 is
;;;;   step 60 in 12 steps, as MIDI.
;;;; - (:table . alist): explicit spellings (uppercase strings without an
;;;;   octave) to offsets from C of the same octave.

(in-package #:nami-scales)

(defparameter *letters* '(#\C #\D #\E #\F #\G #\A #\B))

(defun letter-fifths (letter)
  "Fifths from C to the natural LETTER."
  (ecase letter (#\C 0) (#\D 2) (#\E 4) (#\F -1) (#\G 1) (#\A 3) (#\B 5)))

(defun best-fifth (n)
  "The steps of the fifth nearest 3/2 in an N-step division of the octave."
  (round (* n (/ (log 1.5d0) (log 2d0)))))

(defun fifths-naming (n &key (fifth (best-fifth n)) (ups t))
  (list :fifths n fifth ups))

(defun natural-offset (naming letter)
  (destructuring-bind (n fifth ups) (rest naming)
    (declare (ignore ups))
    (mod (* (letter-fifths letter) fifth) n)))

(defun apotome (naming)
  (destructuring-bind (n fifth ups) (rest naming)
    (declare (ignore ups))
    (- (* 7 fifth) (* 4 n))))

(defun note-error (keyword detail &key missing value)
  (error 'pitch-error :pitch keyword :detail detail :missing missing :value value))

(defun split-octave (keyword)
  "The spelling string and the octave of the note KEYWORD: its trailing digits
are the octave. Signals PITCH-ERROR when there are none."
  (unless (keywordp keyword)
    (note-error keyword "a note name is a keyword such as :c4"))
  (let* ((s (symbol-name keyword))
         (start (position-if-not #'digit-char-p s :from-end t)))
    (when (or (null start) (= start (1- (length s))))
      (note-error keyword "a note name ends with its octave, digits 0 or more, as in :c4"))
    (values (subseq s 0 (1+ start)) (parse-integer s :start (1+ start)))))

(defun parse-note (keyword)
  "Parse the note name KEYWORD and return four values: the letter (a
keyword from :A to :G), the sharps (positive) or flats (negative), the ups
(positive, ^) or downs (negative, v), and the octave (0 or more; C4 is the
octave of MIDI note 60). Accidentals follow the letter: + sharp, - flat
(at most two), ^ up and v down (any number), and never both directions of one
kind. Anything else signals PITCH-ERROR.

Examples:
(multiple-value-list (parse-note :c4))
=> (:C 0 0 4)
(multiple-value-list (parse-note :d--3))
=> (:D -2 0 3)
(multiple-value-list (parse-note :e^^+5))
=> (:E 1 2 5)
(handler-case (parse-note :h4) (pitch-error () :signalled))
=> :SIGNALLED"
  (multiple-value-bind (spelling octave) (split-octave keyword)
    (let ((letter (char spelling 0)))
      (unless (member letter *letters*)
        (note-error keyword "a note name starts with a letter from A to G"))
      (let ((sharps (count #\+ spelling)) (flats (count #\- spelling))
            (ups (count #\^ spelling)) (downs (count #\V spelling :start 1)))
        (unless (= (length spelling) (+ 1 sharps flats ups downs))
          (note-error keyword "accidentals are + - ^ and v, after the letter"))
        (when (and (plusp sharps) (plusp flats))
          (note-error keyword "a note name cannot have both sharps and flats"))
        (when (and (plusp ups) (plusp downs))
          (note-error keyword "a note name cannot have both ups and downs"))
        (when (> (max sharps flats) 2)
          (note-error keyword "at most two sharps or two flats"))
        (values (intern (string letter) :keyword) (- sharps flats) (- ups downs) octave)))))

(defun naming-period (naming)
  (if (eq (first naming) :fifths) (second naming) (error "table naming has no period here")))

(defun spelling-offset (naming keyword spelling tuning-name)
  "The offset from C of the same octave of SPELLING under NAMING."
  (ecase (first naming)
    (:fifths
     (multiple-value-bind (letter acc ups) (parse-note keyword)
       (when (and (/= ups 0) (not (third (rest naming))))
         (note-error keyword
                     (format nil "^ and v are one step of an equal division other than 12; tuning ~S has none (in 12-EDO use + or -)"
                             tuning-name)
                     :missing :spelling :value tuning-name))
       (+ (natural-offset naming (char (symbol-name letter) 0))
          (* acc (apotome naming))
          ups)))
    (:table
     (or (cdr (assoc spelling (rest naming) :test #'string=))
         (note-error keyword (format nil "the scale has no note spelled ~A" spelling)
                     :missing :spelling)))))

(defun naming-note-step (naming keyword n tuning-name)
  "The step of the note KEYWORD under NAMING, for a tuning of N steps."
  (multiple-value-bind (spelling octave) (split-octave keyword)
    (+ (* (1+ octave) n) (spelling-offset naming keyword spelling tuning-name))))

(defun spelling-string (letter acc ups)
  (format nil "~A~A~A" letter
          (make-string (abs acc) :initial-element (if (minusp acc) #\- #\+))
          (make-string (abs ups) :initial-element (if (minusp ups) #\V #\^))))

(defun naming-step-names (naming step n)
  "Keywords spelling the integer STEP under NAMING, preferred first: fewest
accidentals (a sharp or flat counts as two ups), sharps before flats, ups
before downs, then letter order. Only octaves 0 and above can be written."
  (let ((found '()))
    (flet ((add (spelling offset cost tiebreak)
             (multiple-value-bind (q r) (floor (- step offset) n)
               (when (and (zerop r) (>= (1- q) 0))
                 (push (list cost tiebreak
                             (intern (format nil "~A~D" spelling (1- q)) :keyword))
                       found)))))
      (ecase (first naming)
        (:fifths
         (let ((max-ups (if (third (rest naming)) 2 0)))
           (loop for letter in *letters*
                 for li from 0
                 do (loop for acc from -2 to 2
                          do (loop for ups from (- max-ups) to max-ups
                                   do (add (spelling-string letter acc ups)
                                           (+ (natural-offset naming letter)
                                              (* acc (apotome naming)) ups)
                                           (+ (* 2 (abs acc)) (abs ups))
                                           (list (if (minusp acc) 1 0) (if (minusp ups) 1 0) li)))))))
        (:table
         (loop for (spelling . offset) in (rest naming)
               for i from 0
               do (add spelling offset 0 (list i 0 0))))))
    (mapcar #'third
            (stable-sort (nreverse found)
                         (lambda (a b)
                           (or (< (first a) (first b))
                               (and (= (first a) (first b))
                                    (let ((ta (second a)) (tb (second b)))
                                      (loop for x in ta for y in tb
                                            when (/= x y) return (< x y))))))))))
