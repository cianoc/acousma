(in-package #:nami-play)

;;; A transport maps beats to engine seconds. It is anchored: the time of
;;; ANCHOR-BEAT is ANCHOR-SECONDS, and beats run at BPM from there. Changing
;;; the tempo later re-anchors at the change point (Task 6).

(defstruct (transport (:constructor %make-transport (bpm anchor-beat anchor-seconds))
                      (:copier nil))
  (bpm 120 :type rational)
  (anchor-beat 0 :type rational)
  (anchor-seconds 0 :type rational))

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
  (check-time bpm)
  (check-time origin)
  (unless (plusp bpm)
    (error 'pattern-error :value bpm
                          :detail (format nil "bpm must be positive, got ~S" bpm)))
  (%make-transport bpm 0 origin))

(defun beat->seconds (transport beat)
  "Returns the time in seconds, an exact rational, of BEAT (an exact
rational) on TRANSPORT. A float BEAT signals TIME-NOT-RATIONAL.

Examples:
  (beat->seconds (make-transport :bpm 120 :origin 10) 3/2)
  => 43/4
  (beat->seconds (make-transport :bpm 60) 2)
  => 2"
  (check-time beat)
  (+ (transport-anchor-seconds transport)
     (* (- beat (transport-anchor-beat transport))
        (/ 60 (transport-bpm transport)))))
