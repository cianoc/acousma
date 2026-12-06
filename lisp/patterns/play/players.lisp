(in-package #:nami-play)

;;; A player is a named pattern being played. PENDING replaces CURRENT at
;;; SWAP-BEAT, a cycle boundary. A player that is new has no CURRENT: it
;;; starts at SWAP-BEAT.

(defstruct (player (:constructor make-player (name current pending swap-beat context))
                   (:copier nil))
  name current pending swap-beat context)

(defun make-player-table ()
  "A new empty table of players, keyed by name."
  (make-hash-table :test 'equal))

(defvar *trial-beats* +cycle+
  "The length in beats of the trial query that REPLACE-PLAYER runs.")

(defun skip-event (&optional condition)
  "Invokes the SKIP-EVENT restart, which an offline render offers when a note
fails: the note is dropped and rendering goes on with the rest. CONDITION, when
given, selects the restarts established for that condition. Signals
CONTROL-ERROR when there is no such restart.

Examples:
  (restart-case (skip-event) (skip-event () :skipped))
  => :SKIPPED
  (handler-case (skip-event) (control-error () :no-restart))
  => :NO-RESTART"
  (let ((restart (find-restart 'skip-event condition)))
    (unless restart
      (error 'control-error))
    (invoke-restart restart)))

(defun player-list (players)
  (if (hash-table-p players)
      (loop for p being the hash-values of players collect p)
      players))

(defun note-error-key (player condition)
  "The log key of CONDITION for PLAYER. A BAD-EVENT's report holds the event,
with times that differ on every occurrence, so its key uses the reason and
field instead and stays the same across occurrences."
  (if (typep condition 'bad-event)
      (list (player-name player) (type-of condition)
            (bad-event-reason condition) (bad-event-field condition))
      (list (player-name player) (type-of condition)
            (handler-case (princ-to-string condition)
              (error () "(unprintable condition)")))))

(defun name-bad-event (player condition)
  "Fills in the player of a BAD-EVENT that does not have one."
  (when (and (typep condition 'bad-event) (null (bad-event-player condition)))
    (setf (slot-value condition 'player) (player-name player))))

(defun render-segments (player from to)
  "The (pattern from to) segments of PLAYER's window [FROM, TO): CURRENT before
the swap beat and PENDING from it on."
  (let ((pending (player-pending player))
        (swap (player-swap-beat player)))
    (cond ((and pending (<= swap from))
           (list (list pending from to)))
          ((and pending (< swap to))
           (if (player-current player)
               (list (list (player-current player) from swap)
                     (list pending swap to))
               (list (list pending swap to))))
          ((player-current player)
           (list (list (player-current player) from to)))
          (t '()))))

(defun player-query (player pattern from to)
  (handler-bind ((play-error (lambda (c) (name-bad-event player c))))
    (query (expand-tuples pattern) from to (player-context player))))

(defun send-event (player event transport backend log live)
  "Sends the notes of EVENT, returning how many were sent."
  (let ((sent 0))
    (flet ((send ()
             (handler-bind ((play-error (lambda (c) (name-bad-event player c))))
               (dolist (n (event-notes event transport))
                 (destructuring-bind (instrument args onset end) n
                   (backend-note backend instrument args onset end)
                   (incf sent))))))
      (if live
          (handler-case (send)
            (error (c)
              (log-error log (note-error-key player c) c :player (player-name player))))
          (restart-case (send)
            (skip-event ()
              :report "Skip this event and go on with the rest."
              nil))))
    sent))

(defun render-window (players from-beat to-beat transport backend log &key live)
  "Queries every player over [FROM-BEAT, TO-BEAT) and sends the onsets to
BACKEND as notes, returning the number of notes sent. PLAYERS is the player
table. A player's current pattern is used before its swap beat and its
pending one from it on (the pending one then becomes current). Only onsets
make notes, so a note whose whole crosses the window edge is sent once, with
the window it starts in. When LIVE, an error in a player's query is logged on
LOG and that player is skipped for the window, and an error in a note is
logged and that note skipped. When not LIVE, a note error is signalled with
the restarts SKIP-EVENT and ABORT (abandon the window, returning the count so
far) and a query error is signalled. A BAD-EVENT then names the player. An
empty window (FROM-BEAT = TO-BEAT) sends nothing and queries nothing; one that
ends before it starts signals BAD-SPAN, live or not."
  (when (> from-beat to-beat)
    (error 'bad-span :start from-beat :end to-beat
                     :detail "the window must not end before it starts"))
  (when (= from-beat to-beat)
    (return-from render-window 0))
  (let ((count 0))
    (flet ((render ()
             (dolist (player (player-list players))
               (dolist (segment (render-segments player from-beat to-beat))
                 (destructuring-bind (pattern from to) segment
                   (let ((events (if live
                                     (handler-case (player-query player pattern from to)
                                       (error (c)
                                         (log-error log (note-error-key player c) c
                                                    :player (player-name player))
                                         nil))
                                     (player-query player pattern from to))))
                     (dolist (event events)
                       (when (event-onset-p event)
                         (incf count (send-event player event transport backend log live)))))))
               (when (and (player-pending player) (< (player-swap-beat player) to-beat))
                 (setf (player-current player) (player-pending player)
                       (player-pending player) nil)))))
      (if live
          (render)
          (restart-case (render)
            (abort ()
              :report "Abandon this window."
              nil))))
    count))

(defun replace-player (table name pattern horizon-beat &key (log *log*))
  "Replaces player NAME in TABLE with PATTERN, at the first cycle boundary
at or after HORIZON-BEAT (the first beat not yet sent). First it runs a trial:
it queries PATTERN over one cycle from that boundary S, with the player's
context. On success the new pattern becomes the player's pending one with swap
beat S (a new player starts at S), and the values are :SCHEDULED and S. On an
error the error is logged on LOG, the old player is kept (a new name is not
added), and the values are :KEPT and the condition."
  (let* ((s (next-boundary horizon-beat))
         (old (gethash name table))
         (context (if old (player-context old) (make-context))))
    (handler-case
        (progn
          (query (expand-tuples pattern) s (+ s *trial-beats*) context)
          (cond (old
                 ;; A swap that is already due lies before S, so before the
                 ;; horizon: it takes effect before the new one is pending.
                 (when (and (player-pending old) (< (player-swap-beat old) s))
                   (setf (player-current old) (player-pending old)))
                 (setf (player-pending old) pattern
                       (player-swap-beat old) s))
                (t (setf (gethash name table)
                         (make-player name nil pattern s context))))
          (values :scheduled s))
      (error (c)
        (log-error log (list name (type-of c) (princ-to-string c)) c :player name)
        (values :kept c)))))
