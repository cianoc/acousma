(in-package #:nami-play)

;;; Offline rendering of a pattern to a WAV file, through the engine's offline
;;; path: the pattern is queried and its notes sent, with their times in
;;; seconds, to an engine started by the client's RENDER-OFFLINE, which then
;;; renders them faster than real time.

(defun render-pattern (pattern path &key beats (bpm 120) (tail 1) (seed 0)
                                         (sample-rate 48000) (format :f32))
  "Renders PATTERN from beat 0 to beat BEATS to the WAV file PATH through the
engine's offline path (a :null engine that renders faster than real time), and
returns PATH. The file lasts BEATS at BPM beats a minute, plus TAIL seconds for
the notes' ends and any ringing. BEATS, BPM and TAIL are exact rationals (a
float signals TIME-NOT-RATIONAL, before the engine starts); BEATS and BPM are
positive and TAIL not negative. SEED is the integer seed of the pattern's random
choices, SAMPLE-RATE the file's rate in Hz and FORMAT the engine's sample
format, :F32 or :F64. The duration is computed exactly, and becomes frames only
as the engine rounds it.

The pattern is played as PLAY-PATTERN plays it (see EVENT-NOTES): each event's
value is a fields map with an :INSTRUMENT, the synthdef's symbol, which must be
defined (DEFSYNTH); it is built as needed. An error in an event is signalled,
with two restarts: SKIP-EVENT drops that note and goes on, and ABORT abandons
the rest of the pattern, so the file holds the notes sent before the error.
Either way the file is written whole. Leaving by a non-local exit writes no
file at all.

Rendering needs the engine (run `make engine client`), so the examples below
show what is checked before it starts.

Examples:
  (handler-case (render-pattern (pure (fields :instrument 'sine)) \"out.wav\"
                                :beats 4 :bpm 120.0)
    (time-not-rational () :not-rational))
  => :NOT-RATIONAL
  (handler-case (render-pattern (pure (fields :instrument 'sine)) \"out.wav\"
                                :beats 3.5)
    (time-not-rational () :not-rational))
  => :NOT-RATIONAL"
  (check-time (or beats (error 'play-error :detail "render-pattern needs :beats")))
  (check-bpm bpm)
  (check-time tail)
  (unless (plusp beats)
    (error 'play-error :value beats
                       :detail (format nil "beats must be positive, got ~S" beats)))
  (when (minusp tail)
    (error 'play-error :value tail
                       :detail (format nil "tail must not be negative, got ~S" tail)))
  (let ((duration (+ (* beats (/ 60 bpm)) tail))
        (transport (make-transport :bpm bpm))
        (context (make-context :seed seed))
        (players (make-player-table)))
    (publish-player players 'render pattern 0 context)
    (engine:render-offline
     (lambda ()
       (render-window players 0 beats transport (make-engine-backend engine:*server*) *log*))
     path :duration duration :sample-rate sample-rate :format format)
    path))
