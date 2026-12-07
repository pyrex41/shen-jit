\\ UDP fault-injection proxy engine over lib/socket.shen (single poll-many loop).

(shen.x.namespace proxy
  (use buffer)
  (use bytes)
  (use clock)
  (use json)
  (use shen-jit)
  (use socket)
  (import struct defstruct)
  (externals [c2u client->upstream control idle-ms listen log max-queue max-queue-bytes
    max-sessions object quiet reorder-hold-ms rules seed skip stdout u2c upstream
    upstream->client])

(defstruct udp-session
  key
  client-addr
  up-sock
  (mutable last-ms))

(defstruct udp-state
  listen-str
  upstream-str
  upstream-host
  upstream-port
  front-sock
  control-sock
  rules
  rng
  logger
  start-ms
  max-sessions
  idle-ms
  max-queue
  max-queue-bytes
  reorder-hold-ms
  scratch
  by-key
  by-up
  stdin
  (mutable sessions)
  (mutable queue)
  (mutable queue-back)
  (mutable queue-front-max)
  (mutable queue-len)
  (mutable queue-bytes)
  (mutable holds)
  (mutable control-peers)
  (mutable stopping)
  (mutable c2u-count)
  (mutable u2c-count)
  (mutable total-count)
  (mutable dropped)
  (mutable delayed)
  (mutable duplicated)
  (mutable reordered)
  (mutable mutated)
  (mutable queue-dropped))

\\ ---------------------------------------------------------------------------
\\ Session management (one dedicated ephemeral upstream UDP socket per client).

(define dict-get
  D K -> (trap-error (shen.<-dict D K) (/. E [])))

(define get-or-open-session
  St Peer Now ->
    (let Key (format-host-port (socket.address-host Peer) (socket.address-port Peer))
         Existing (dict-get (udp-state.by-key St) Key)
      (if (not (empty? Existing))
          (do (touch-session Existing Now) Existing)
          (open-session St Key Peer Now))))

\\ What the system may hold unread for each UDP socket: a burst waits there for the loop, where the
\\ default, as small as 64 KB on Windows, drops much of it before the rules see it. Linux takes at
\\ most net.core.rmem_max.
(define udp-buffer-bytes
  -> 4194304)

\\ The most of Bytes, halved while the system refuses it, down to 256 KB, the default kept after.
(define grow-receive-buffer
  S Bytes -> (if (< Bytes 262144)
                 skip
                 (trap-error (socket.receive-buffer S Bytes)
                             (/. E (grow-receive-buffer S (/ Bytes 2))))))

\\ A session is busy until its last scheduled datagram has gone, so that one waiting on a delay is
\\ not idle.
(define touch-session
  Sess Ms -> (if (> Ms (udp-session.last-ms Sess)) (udp-session.last-ms-> Sess Ms) true))

(define open-session
  St Key Peer Now ->
    (do (if (>= (length (udp-state.sessions St)) (udp-state.max-sessions St))
            (evict-oldest-session St Now)
            true)
        \\ Connected, the socket takes datagrams from the upstream alone, on the address that
        \\ reaches it.
        (let UpSock (socket.udp-connect (udp-state.upstream-host St) (udp-state.upstream-port St))
             _ (grow-receive-buffer UpSock (udp-buffer-bytes))
             Sess (:udp-session
                    key <- Key
                    client-addr <- Peer
                    up-sock <- UpSock
                    last-ms <- Now)
          (do (shen.dict-> (udp-state.by-key St) Key Sess)
              (shen.dict-> (udp-state.by-up St) UpSock Sess)
              (udp-state.sessions-> St [Sess | (udp-state.sessions St)])
              Sess))))

\\ Closes a session, with what it still had to send to the upstream, logged with Reason. What the
\\ upstream has sent it already goes on to the client first, as a round would have taken it.
(define close-session
  St Sess Reason Now ->
    (let _ (if (socket.readable? (udp-session.up-sock Sess) 0)
               (drain-upstream St (udp-session.up-sock Sess) Now 1)
               true)
         Key (udp-session.key Sess)
         UpSock (udp-session.up-sock Sess)
         Dropped (+ (drop-queued-for-sock St UpSock) (holds-for-key Key (udp-state.holds St)))
      (do (trap-error (shen.dict-rm (udp-state.by-key St) Key) (/. E skip))
          (trap-error (shen.dict-rm (udp-state.by-up St) UpSock) (/. E skip))
          (udp-state.sessions-> St (remove-session Key (udp-state.sessions St)))
          (udp-state.holds-> St (remove-holds-for-key Key (udp-state.holds St)))
          (udp-state.queue-dropped-> St (+ (udp-state.queue-dropped St) Dropped))
          (trap-error (socket.close UpSock) (/. E skip))
          (log-event (udp-state.logger St)
            [object ["event" "session_closed"] ["t_ms" (- Now (udp-state.start-ms St))]
                    ["client" Key] ["reason" Reason] ["dropped" Dropped]]))))

(define remove-session
  _ [] -> []
  Key [S | Rest] -> (if (= (udp-session.key S) Key)
                        Rest
                        [S | (remove-session Key Rest)]))

(define oldest-session
  [S] -> S
  [S | Rest] -> (let Best (oldest-session Rest)
                  (if (< (udp-session.last-ms S) (udp-session.last-ms Best)) S Best)))

(define evict-oldest-session
  St Now -> (let Ss (udp-state.sessions St)
              (if (empty? Ss) true (close-session St (oldest-session Ss) "max_sessions" Now))))

(define evict-idle-sessions
  St Now ->
    (let Cutoff (- Now (udp-state.idle-ms St))
      (evict-idle-list St (udp-state.sessions St) Cutoff Now)))

(define evict-idle-list
  _ [] _ _ -> true
  St [S | Rest] Cutoff Now ->
    (do (if (< (udp-session.last-ms S) Cutoff) (close-session St S "idle" Now) true)
        (evict-idle-list St Rest Cutoff Now)))

\\ ---------------------------------------------------------------------------
\\ Scheduled send queue and reorder holds. The queue is two lists of [DueMs Sock Addr Payload]: the
\\ front, ascending, from which datagrams leave, and the back, descending, which takes those due no
\\ sooner than the front's last, at its head when they come in order, as under a fixed delay. Ties
\\ keep their order, and the back is empty while the front is.

\\ Item before the first of the front due after it.
(define front-insert
  Item [] -> [Item]
  Item [H | Rest] -> (if (< (hd Item) (hd H)) [Item H | Rest] [H | (front-insert Item Rest)]))

\\ Item before the first of the back due no later than it.
(define back-insert
  Item [] -> [Item]
  Item [H | Rest] -> (if (>= (hd Item) (hd H)) [Item H | Rest] [H | (back-insert Item Rest)]))

(define queue-add
  St Item -> (cases (empty? (udp-state.queue St))
                      (do (udp-state.queue-> St [Item])
                          (udp-state.queue-front-max-> St (hd Item)))
                    (>= (hd Item) (udp-state.queue-front-max St))
                      (udp-state.queue-back-> St (back-insert Item (udp-state.queue-back St)))
                    true (udp-state.queue-> St (front-insert Item (udp-state.queue St)))))

\\ When the front runs out, the back, reversed, takes its place.
(define queue-refill
  St -> (let Back (udp-state.queue-back St)
          (if (and (empty? (udp-state.queue St)) (cons? Back))
              (do (udp-state.queue-front-max-> St (hd (hd Back)))
                  (udp-state.queue-> St (reverse Back))
                  (udp-state.queue-back-> St []))
              true)))

\\ The queue is bounded in datagrams and in bytes, so that long delays cannot take the heap.
(define enqueue-send
  St DueMs Sock Addr Payload ->
    (let Len (shen-jit.bytes-length Payload)
      (if (or (>= (udp-state.queue-len St) (udp-state.max-queue St))
              (> (+ (udp-state.queue-bytes St) Len) (udp-state.max-queue-bytes St)))
          (do (udp-state.queue-dropped-> St (+ 1 (udp-state.queue-dropped St)))
              (log-event (udp-state.logger St)
                [object ["event" "queue_full"] ["t_ms" (- (clock.monotonic) (udp-state.start-ms St))]])
              false)
          (do (queue-add St [DueMs Sock Addr Payload])
              (udp-state.queue-len-> St (+ 1 (udp-state.queue-len St)))
              (udp-state.queue-bytes-> St (+ Len (udp-state.queue-bytes St)))
              true))))

\\ How many datagrams for Sock the queue held, which it now does not.
(define drop-queued-for-sock
  St Sock ->
    (let Front (filter-queue-sock Sock (udp-state.queue St))
         Back (filter-queue-sock Sock (udp-state.queue-back St))
         Len (+ (length Front) (length Back))
         Dropped (- (udp-state.queue-len St) Len)
      (do (udp-state.queue-> St Front)
          (udp-state.queue-back-> St Back)
          (queue-refill St)
          (udp-state.queue-len-> St Len)
          (udp-state.queue-bytes-> St (queue-bytes Back (queue-bytes Front 0)))
          Dropped)))

(define queue-bytes
  [] N -> N
  [[_ _ _ Data] | Rest] N -> (queue-bytes Rest (+ N (shen-jit.bytes-length Data))))

(define filter-queue-sock
  _ [] -> []
  Sock [[DueMs S Addr Data] | Rest] ->
    (if (= S Sock)
        (filter-queue-sock Sock Rest)
        [[DueMs S Addr Data] | (filter-queue-sock Sock Rest)]))

\\ Addr is [] for a session's connected socket.
(define safe-send-to
  St Sock Addr Payload ->
    (trap-error (if (empty? Addr) (send-connected Sock Payload) (socket.send-to Sock Addr Payload))
      (/. E (do (log-event (udp-state.logger St)
                  [object ["event" "send_error"]
                          ["t_ms" (- (clock.monotonic) (udp-state.start-ms St))]
                          ["error" (error-to-string E)]])
                0))))

(define flush-due-queue
  St Now ->
    (let Q (udp-state.queue St)
      (if (and (cons? Q) (<= (hd (hd Q)) Now))
          (let Item (hd Q)
               Sock (hd (tl Item))
               Addr (hd (tl (tl Item)))
               Data (hd (tl (tl (tl Item))))
            (do (udp-state.queue-> St (tl Q))
                (queue-refill St)
                (udp-state.queue-len-> St (- (udp-state.queue-len St) 1))
                (udp-state.queue-bytes-> St (- (udp-state.queue-bytes St) (shen-jit.bytes-length Data)))
                (safe-send-to St Sock Addr Data)
                (flush-due-queue St Now)))
          true)))

\\ A reorder hold, [Key Dir DueMs Sock Addr Copies ArrivedMs], keeps a datagram's copies, each
\\ [Ms Payload] after its arrival, until the next datagram in its direction overtakes it, or DueMs.
(define take-hold
  _ _ [] Acc -> [[] (reverse Acc)]
  Key Dir [[K D Due S A Cs T] | Rest] Acc ->
    (if (and (= K Key) (= D Dir))
        [[K D Due S A Cs T] (append (reverse Acc) Rest)]
        (take-hold Key Dir Rest [[K D Due S A Cs T] | Acc])))

(define remove-holds-for-key
  _ [] -> []
  Key [[K D Due S A Cs T] | Rest] ->
    (if (= K Key)
        (remove-holds-for-key Key Rest)
        [[K D Due S A Cs T] | (remove-holds-for-key Key Rest)]))

(define holds-for-key
  _ [] -> 0
  Key [[K _ _ _ _ Cs _] | Rest] -> (+ (if (= K Key) (length Cs) 0) (holds-for-key Key Rest)))

\\ A held datagram's copies, as they were planned, but none before NotBefore: after the datagram
\\ that overtook it, or when its hold ends. Gives when the last goes.
(define release-hold
  St [_ _ _ S A Cs T] NotBefore ->
    (let Rel (hd (hd Cs))
         First (if (> (+ T Rel) NotBefore) (+ T Rel) NotBefore)
         Sends (map (/. C [(+ First (- (hd C) Rel)) (hd (tl C))]) Cs)
      (do (enqueue-all St S A Sends) (last-offset Sends))))

(define flush-due-holds
  St Now ->
    (let Split (partition-due-holds (udp-state.holds St) Now [] [])
         Due (hd Split)
         Keep (hd (tl Split))
      (do (udp-state.holds-> St Keep)
          (map (/. H (release-hold St H (hd (tl (tl H))))) Due)
          true)))

(define partition-due-holds
  [] _ Due Keep -> [(reverse Due) (reverse Keep)]
  [[K D T S A Cs At] | Rest] Now Due Keep ->
    (if (<= T Now)
        (partition-due-holds Rest Now [[K D T S A Cs At] | Due] Keep)
        (partition-due-holds Rest Now Due [[K D T S A Cs At] | Keep])))

\\ ---------------------------------------------------------------------------
\\ Handling one datagram through the rule engine.

(define handle-datagram
  St Dir Sess DestSock DestAddr Payload Now ->
    (let Total (+ 1 (udp-state.total-count St))
         _ (udp-state.total-count-> St Total)
         DirSeq (if (= Dir client->upstream)
                    (let N (+ 1 (udp-state.c2u-count St)) (do (udp-state.c2u-count-> St N) N))
                    (let N (+ 1 (udp-state.u2c-count St)) (do (udp-state.u2c-count-> St N) N)))
         Key (udp-session.key Sess)
         Action (rule-action (udp-state.logger St) (udp-state.start-ms St)
                  (freeze (eval-rules (udp-state.rules St) Dir DirSeq Total Key Payload (udp-state.rng St))))
         Plan (plan-action Action Payload Now (udp-state.rng St))
      (do (apply-udp-plan St Sess Dir DestSock DestAddr Payload Plan Now)
          (log-packet St Dir DirSeq Key (shen-jit.bytes-length Payload) (plan-label-of Plan)
            (plan-extra-of Plan) Now))))

(define plan-label-of
  [_ _ Label _] -> Label
  [_ Label _] -> Label)

(define plan-extra-of
  [_ _ _ Extra] -> Extra
  [_ _ Extra] -> Extra)

(define apply-udp-plan
  St _ _ _ _ _ [drop _ _] _ -> (udp-state.dropped-> St (+ 1 (udp-state.dropped St)))
  St Sess Dir DestSock DestAddr Payload [reorder Copies _ _] Now ->
    (let _ (udp-state.reordered-> St (+ 1 (udp-state.reordered St)))
         _ (count-sends St Payload Copies 0)
         Key (udp-session.key Sess)
         Found (take-hold Key Dir (udp-state.holds St) [])
         Held (hd Found)
      (do (udp-state.holds-> St (hd (tl Found)))
          (if (empty? Held)
              (let Due (+ Now (udp-state.reorder-hold-ms St))
                (do (udp-state.holds-> St [[Key Dir Due DestSock DestAddr Copies Now] | (udp-state.holds St)])
                    (touch-session Sess (+ Due (last-offset Copies)))))
              (let Sends (map (/. C [(+ Now (hd C)) (hd (tl C))]) Copies)
                (do (enqueue-all St DestSock DestAddr Sends)
                    (touch-session Sess (release-hold St Held (hd (hd Sends)))))))))
  St Sess Dir DestSock DestAddr Payload [deliver Sends _ _] Now ->
    (let _ (count-sends St Payload Sends Now)
         Found (take-hold (udp-session.key Sess) Dir (udp-state.holds St) [])
         Held (hd Found)
      (do (enqueue-all St DestSock DestAddr Sends)
          (touch-session Sess (last-offset Sends))
          (if (empty? Held)
              true
              (do (udp-state.holds-> St (hd (tl Found)))
                  (touch-session Sess (release-hold St Held (hd (hd Sends)))))))))

\\ The time of the last of copies [Ms Payload].
(define last-offset
  [[Ms _]] -> Ms
  [_ | Rest] -> (last-offset Rest))

\\ Counts a datagram's sends, [Ms Payload] after Base, as delayed, duplicated and changed.
(define count-sends
  St Payload [[Ms Out] | More] Base ->
    (do (if (> Ms Base) (udp-state.delayed-> St (+ 1 (udp-state.delayed St))) true)
        (if (cons? More) (udp-state.duplicated-> St (+ 1 (udp-state.duplicated St))) true)
        (if (= Payload Out) true (udp-state.mutated-> St (+ 1 (udp-state.mutated St))))))

(define enqueue-all
  _ _ _ [] -> true
  St Sock Addr [[DueMs Data] | Rest] ->
    (do (enqueue-send St DueMs Sock Addr Data)
        (enqueue-all St Sock Addr Rest)))

(define log-packet
  St Dir Seq Key Len Label Extra Now ->
    (log-event (udp-state.logger St)
      [object ["event" "packet"]
              ["t_ms" (- Now (udp-state.start-ms St))]
              ["dir" (dir-label Dir)]
              ["seq" Seq]
              ["client" Key]
              ["bytes" Len]
              ["action" Label]
              | Extra]))

\\ ---------------------------------------------------------------------------
\\ Control socket (plain "status"/"stop" or HTTP GET /status, POST /stop).

(define status-json
  St ->
    [object
      ["protocol" "udp"]
      ["listen" (udp-state.listen-str St)]
      ["upstream" (udp-state.upstream-str St)]
      ["sessions" (length (udp-state.sessions St))]
      ["c2u" (udp-state.c2u-count St)]
      ["u2c" (udp-state.u2c-count St)]
      ["dropped" (udp-state.dropped St)]
      ["delayed" (udp-state.delayed St)]
      ["duplicated" (udp-state.duplicated St)]
      ["reordered" (udp-state.reordered St)]
      ["mutated" (udp-state.mutated St)]
      ["pending" (+ (udp-state.queue-len St) (length (udp-state.holds St)))]
      ["queue_dropped" (udp-state.queue-dropped St)]])

\\ A control connection waits in the poll with the rest, for at most 200 ms, so that one that
\\ sends nothing holds no traffic: [Peer Deadline Text N], with the N bytes of Text it has sent.
(define accept-control
  St Now -> (trap-error
              (let Peer (socket.accept (udp-state.control-sock St))
                (udp-state.control-peers-> St [[Peer (+ Now 200) "" 0] | (udp-state.control-peers St)]))
              (/. E true)))

(define answer-control-peer
  St Peer -> (let Entry (assoc Peer (udp-state.control-peers St))
                  More (trap-error (control-more Peer (hd (tl (tl Entry))) (hd (tl (tl (tl Entry)))))
                                   (/. E ["" 0 true]))
                  Rest (remove-peer Peer (udp-state.control-peers St))
               (if (control-done? More)
                   (do (udp-state.control-peers-> St Rest)
                       (if (answer-control Peer (hd More) (status-json St) (freeze []))
                           (udp-state.stopping-> St true)
                           true))
                   (udp-state.control-peers-> St
                     [[Peer (hd (tl Entry)) (hd More) (hd (tl More))] | Rest]))))

(define remove-peer
  _ [] -> []
  Peer [[P | Entry] | Rest] -> (if (= P Peer) Rest [[P | Entry] | (remove-peer Peer Rest)]))

(define expire-control-peers
  St Now -> (udp-state.control-peers-> St (expire-peers (udp-state.control-peers St) Now)))

(define expire-peers
  [] _ -> []
  [[P Due | Text] | Rest] Now -> (if (<= Due Now)
                                     (do (trap-error (socket.close P) (/. E skip)) (expire-peers Rest Now))
                                     [[P Due | Text] | (expire-peers Rest Now)]))

\\ ---------------------------------------------------------------------------
\\ Main poll-many event loop.

(define next-due-ms
  St ->
    (let Q (udp-state.queue St)
         QDue (if (cons? Q) (hd (hd Q)) [])
      (min-peer-due (udp-state.control-peers St) (min-hold-due (udp-state.holds St) QDue))))

(define min-peer-due
  [] Best -> Best
  [[_ Due | _] | Rest] Best -> (min-peer-due Rest (if (or (empty? Best) (< Due Best)) Due Best)))

(define min-hold-due
  [] Best -> Best
  [[_ _ Due _ _ _ _] | Rest] [] -> (min-hold-due Rest Due)
  [[_ _ Due _ _ _ _] | Rest] Best -> (min-hold-due Rest (if (< Due Best) Due Best)))

(define loop-timeout-ms
  St Now ->
    (let Due (next-due-ms St)
      (if (empty? Due)
          250
          (let Diff (- Due Now)
            (cases (<= Diff 0) 0
                   (> Diff 250) 250
                   true Diff)))))

\\ The client-facing socket comes last, as poll-many keeps the order. A new client can close the
\\ oldest session's socket, and the new session's socket then often has its number: an entry for the
\\ old one after it in the same round would read the new one, which has nothing yet, and wait.
(define build-poll-list
  St ->
    (let R (socket.readable-event)
         Ctrl (udp-state.control-sock St)
      (append (if (empty? Ctrl) [] [[Ctrl R]])
              (map (/. P [(hd P) R]) (udp-state.control-peers St))
              (map (/. S [(udp-session.up-sock S) R]) (udp-state.sessions St))
              [[(udp-state.front-sock St) R]])))

(define copy-scratch
  Scratch N -> (shen-jit.copy-bytes (shen-jit.bytes N) 0 Scratch 0 N))

(define handle-front-readable
  St Now ->
    (trap-error
      (let Got (socket.recv-from-into (udp-state.front-sock St) (udp-state.scratch St))
           N (fst Got)
           Peer (snd Got)
           Payload (copy-scratch (udp-state.scratch St) N)
           Sess (get-or-open-session St Peer Now)
        (handle-datagram St client->upstream Sess (udp-session.up-sock Sess) [] Payload Now))
      (/. E (log-event (udp-state.logger St)
              [object ["event" "recv_error"]
                      ["t_ms" (- Now (udp-state.start-ms St))]
                      ["error" (error-to-string E)]]))))

(define handle-upstream-readable
  St UpSock Now ->
    (let Sess (dict-get (udp-state.by-up St) UpSock)
      (if (empty? Sess)
          true
          (trap-error
            (let Got (socket.recv-from-into UpSock (udp-state.scratch St))
                 N (fst Got)
                 Payload (copy-scratch (udp-state.scratch St) N)
              (do (touch-session Sess Now)
                  (handle-datagram St upstream->client Sess
                    (udp-state.front-sock St) (udp-session.client-addr Sess) Payload Now)))
            (/. E (log-event (udp-state.logger St)
                    [object ["event" "upstream_error"]
                            ["t_ms" (- Now (udp-state.start-ms St))]
                            ["client" (udp-session.key Sess)]
                            ["error" (error-to-string E)]]))))))

(define dispatch-ready
  _ [] _ -> true
  St [[S _] | Rest] Now ->
    (do (cases (= S (udp-state.control-sock St)) (accept-control St Now)
               (= S (udp-state.front-sock St)) (drain-front St Now 1)
               (cons? (assoc S (udp-state.control-peers St))) (answer-control-peer St S)
               true (drain-upstream St S Now 1))
        (if (udp-state.stopping St) true (dispatch-ready St Rest Now))))

\\ A round polls the socket of every session, which costs far more than a datagram does: a socket
\\ found ready gives up to (drain-limit) datagrams in the round, each after a poll of it alone, so
\\ that the round's cost is shared under load, and a socket that is always busy lets the rest in.
(define drain-limit
  -> 64)

(define drain-front
  St Now N -> (do (handle-front-readable St Now)
                  (if (and (< N (drain-limit)) (socket.readable? (udp-state.front-sock St) 0))
                      (drain-front St (clock.monotonic) (+ N 1))
                      true)))

(define drain-upstream
  St S Now N -> (do (handle-upstream-readable St S Now)
                    (if (and (< N (drain-limit))
                             (not (empty? (dict-get (udp-state.by-up St) S)))
                             (socket.readable? S 0))
                        (drain-upstream St S (clock.monotonic) (+ N 1))
                        true)))

(define udp-loop
  St ->
    (let Now (clock.monotonic)
         _ (flush-due-holds St Now)
         _ (flush-due-queue St Now)
         _ (evict-idle-sessions St Now)
         _ (expire-control-peers St Now)
         _ (if (or (stdin-ended? (udp-state.stdin St)) (log-broken? (udp-state.logger St)))
               (udp-state.stopping-> St true)
               true)
      (if (udp-state.stopping St)
          (status-json St)
          (let Timeout (loop-timeout-ms St Now)
               Ready (socket.poll-many (build-poll-list St) Timeout)
               After (clock.monotonic)
            (do (dispatch-ready St Ready After)
                (flush-due-holds St After)
                (flush-due-queue St After)
                (udp-loop St))))))

(define cleanup-udp
  St ->
    (do (map (/. S (trap-error (socket.close (udp-session.up-sock S)) (/. E skip)))
             (udp-state.sessions St))
        (map (/. P (trap-error (socket.close (hd P)) (/. E skip))) (udp-state.control-peers St))
        (trap-error (socket.close (udp-state.front-sock St)) (/. E skip))
        (if (empty? (udp-state.control-sock St))
            true
            (trap-error (socket.close (udp-state.control-sock St)) (/. E skip)))
        (end-stdin-watch (udp-state.stdin St))
        (trap-error (logger-close (udp-state.logger St)) (/. E skip))
        true))

\\ ---------------------------------------------------------------------------
\\ Public entry point: (proxy.udp Listen Upstream Options)

(define udp
  ListenSpec UpstreamSpec Options ->
    (let Opts (proxy-options Options)
         _ (check-options "udp" Opts)
         LP (endpoint listen Opts ListenSpec)
         UP (endpoint upstream Opts UpstreamSpec)
         Rules (check-rules "udp" (opt-get rules Opts []))
         UpHost (upstream-numeric (hd UP) (hd (tl UP)))
         FrontSock (socket.udp-bind (hd LP) (hd (tl LP)))
         _ (grow-receive-buffer FrontSock (udp-buffer-bytes))
         ListenStr (format-host-port (hd LP) (socket.port FrontSock))
         UpStr (format-host-port (hd UP) (hd (tl UP)))
         Ctrl (open-control Opts FrontSock)
         CtrlSock (hd Ctrl)
         Logger (open-log Opts [FrontSock CtrlSock])
         Stdin (closing-all-on-error [FrontSock CtrlSock] (freeze (watch-stdin Opts)))
         St (:udp-state
              listen-str <- ListenStr
              upstream-str <- UpStr
              upstream-host <- UpHost
              upstream-port <- (hd (tl UP))
              front-sock <- FrontSock
              control-sock <- CtrlSock
              rules <- Rules
              rng <- (rng-make (opt-get seed Opts 1))
              logger <- Logger
              start-ms <- (clock.monotonic)
              max-sessions <- (opt-get max-sessions Opts 256)
              idle-ms <- (opt-get idle-ms Opts 30000)
              max-queue <- (opt-get max-queue Opts 4096)
              max-queue-bytes <- (opt-get max-queue-bytes Opts 8388608)
              reorder-hold-ms <- (opt-get reorder-hold-ms Opts 200)
              scratch <- (shen-jit.bytes 65535)
              by-key <- (shen.dict 64)
              by-up <- (shen.dict 64)
              stdin <- Stdin
              sessions <- []
              queue <- []
              queue-back <- []
              queue-front-max <- 0
              queue-len <- 0
              queue-bytes <- 0
              holds <- []
              control-peers <- []
              stopping <- false
              c2u-count <- 0
              u2c-count <- 0
              total-count <- 0
              dropped <- 0
              delayed <- 0
              duplicated <- 0
              reordered <- 0
              mutated <- 0
              queue-dropped <- 0)
      (do (emit-ready "udp" ListenStr [["upstream" UpStr]] (hd (tl Ctrl)))
          (let Result (shen-jit.on-error (freeze (udp-loop St)) (freeze (cleanup-udp St)))
            (do (cleanup-udp St) Result)))))

)
