(in-package #:nami-play)

;;; A transport maps beats to engine seconds. The tempo is piecewise
;;; constant. The current segment is anchored: the time of ANCHOR-BEAT is
;;; ANCHOR-SECONDS, and beats run at BPM from there. PAST holds the earlier
;;; segments, newest first, each (start-beat start-seconds bpm), so that
;;; beats before a tempo change keep their times.

(defconstant +cycle+ 4
  "The length of a cycle in beats: 4. Cycle boundaries are where a replaced
player swaps in.

Examples:
  +cycle+
  => 4")

(defstruct (transport (:constructor %make-transport (bpm anchor-beat anchor-seconds))
                      (:copier nil))
  (bpm 120 :type rational)
  (anchor-beat 0 :type rational)
  (anchor-seconds 0 :type rational)
  (past '() :type list))

(defun check-bpm (bpm)
  (check-time bpm)
  (unless (plusp bpm)
    (error 'pattern-error :value bpm
                          :detail (format nil "bpm must be positive, got ~S" bpm))))

(defun make-transport (&key (bpm 120) (origin 0))
  "Makes a transport with tempo BPM (beats per minute) whose beat 0 falls at
ORIGIN seconds. BPM and ORIGIN must be exact rationals, and BPM positive; a
float signals TIME-NOT-RATIONAL and a non-positive BPM signals PATTERN-ERROR.
Returns the transport.

Examples:
  (beat->seconds (make-transport :bpm 120 :origin 10) 1)
  => 21/2
  (handler-case (make-transport :bpm 120.0) (time-not-rational () :signalled))
  => :SIGNALLED"
  (check-bpm bpm)
  (check-time origin)
  (%make-transport bpm 0 origin))

(defmethod beat->seconds ((transport transport) beat)
  "Returns the time in seconds, an exact rational, of BEAT (an exact
rational) on TRANSPORT. Beats before a tempo change keep the times they had.
A float BEAT signals TIME-NOT-RATIONAL.

Examples:
  (beat->seconds (make-transport :bpm 120 :origin 10) 3/2)
  => 43/4
  (beat->seconds (make-transport :bpm 60) 2)
  => 2"
  (check-time beat)
  (let ((b (transport-anchor-beat transport))
        (s (transport-anchor-seconds transport))
        (bpm (transport-bpm transport)))
    (when (< beat b)
      (let ((seg (or (find-if (lambda (seg) (<= (first seg) beat)) (transport-past transport))
                     (car (last (transport-past transport))))))
        (when seg (setf b (first seg) s (second seg) bpm (third seg)))))
    (+ s (* (- beat b) (/ 60 bpm)))))

(defmethod seconds->beat ((transport transport) seconds)
  "Returns the beat, an exact rational, that falls at SECONDS on TRANSPORT:
the inverse of BEAT->SECONDS. A float SECONDS signals TIME-NOT-RATIONAL.

Examples:
  (seconds->beat (make-transport :bpm 120 :origin 10) 21/2)
  => 1
  (seconds->beat (make-transport :bpm 60) 5/2)
  => 5/2"
  (check-time seconds)
  (let ((b (transport-anchor-beat transport))
        (s (transport-anchor-seconds transport))
        (bpm (transport-bpm transport)))
    (when (< seconds s)
      (let ((seg (or (find-if (lambda (seg) (<= (second seg) seconds)) (transport-past transport))
                     (car (last (transport-past transport))))))
        (when seg (setf b (first seg) s (second seg) bpm (third seg)))))
    (+ b (* (- seconds s) (/ bpm 60)))))

(defun set-transport-bpm (transport bpm at-beat)
  "Changes the tempo of TRANSPORT to BPM from AT-BEAT on, re-anchoring there:
beats before AT-BEAT keep their times, and later beats run at the new tempo.
AT-BEAT must not be before the last tempo change. BPM must be a positive exact
rational (a float signals TIME-NOT-RATIONAL). Returns TRANSPORT.

Examples:
  (let ((tr (make-transport :bpm 120 :origin 2)))
    (set-transport-bpm tr 60 4)
    (list (beat->seconds tr 3) (beat->seconds tr 6)))
  => (7/2 6)"
  (check-bpm bpm)
  (check-time at-beat)
  (when (< at-beat (transport-anchor-beat transport))
    (error 'pattern-error :value at-beat
                          :detail (format nil "tempo change at beat ~A is before the last one at beat ~A"
                                          at-beat (transport-anchor-beat transport))))
  (let ((seconds (beat->seconds transport at-beat)))
    (push (list (transport-anchor-beat transport) (transport-anchor-seconds transport)
                (transport-bpm transport))
          (transport-past transport))
    (setf (transport-bpm transport) bpm
          (transport-anchor-beat transport) at-beat
          (transport-anchor-seconds transport) seconds)
    transport))

(defun copy-transport (transport)
  "A copy of TRANSPORT that a tempo change can modify without touching the
original, which another thread may be reading. The segment list is shared:
SET-TRANSPORT-BPM only pushes onto it."
  (let ((new (%make-transport (transport-bpm transport)
                              (transport-anchor-beat transport)
                              (transport-anchor-seconds transport))))
    (setf (transport-past new) (transport-past transport))
    new))

(defun next-boundary (beat)
  "Returns the smallest cycle boundary (a multiple of +CYCLE+ beats) that is
at least BEAT, an exact rational.

Examples:
  (next-boundary 5)
  => 8
  (next-boundary 8)
  => 8"
  (check-time beat)
  (* +cycle+ (ceiling beat +cycle+)))
