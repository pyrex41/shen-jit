\\ UDP fault-injection proxy engine over lib/socket.shen (single poll-many loop).

(shen.x.namespace proxy
  (use buffer)
  (use bytes)
  (use clock)
  (use json)
  (use shen-jit)
  (use socket)
  (import struct defstruct)
  (externals [c2u client->upstream control idle-ms listen log max-queue max-sessions
    object quiet reorder-hold-ms rules seed skip stdout u2c upstream upstream->client])

(defstruct udp-session
  key
  client-addr
  up-sock
  up-addr
  (mutable last-ms))

(defstruct udp-state
  listen-str
  upstream-str
  upstream-host
  upstream-port
  up-bind-host
  front-sock
  control-sock
  control-str
  rules
  rng
  logger
  start-ms
  max-sessions
  idle-ms
  max-queue
  reorder-hold-ms
  scratch
  by-key
  by-up
  (mutable sessions)
  (mutable queue)
  (mutable queue-len)
  (mutable holds)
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
\\ Probe upstream address family once at startup so we fail fast on bad hostnames.

(define probe-upstream-bind
  Host Port ->
    (let B (shen-jit.string->bytes Host)
         Len (shen-jit.bytes-length B)
         HasColon (< (bytes.find B 0 Len 58) Len)
      (if HasColon
          (probe-family "::" Host Port)
          (trap-error (probe-family "0.0.0.0" Host Port)
            (/. E (probe-family "::" Host Port))))))

(define probe-family
  BindHost Host Port ->
    (let S (socket.udp-bind BindHost 0)
      (socket.closing-on-error S
        (freeze (do (socket.udp-resolve S Host Port)
                    (socket.close S)
                    BindHost)))))

\\ ---------------------------------------------------------------------------
\\ Session management (one dedicated ephemeral upstream UDP socket per client).

(define dict-get
  D K -> (trap-error (shen.<-dict D K) (/. E [])))

(define get-or-open-session
  St Peer Now ->
    (let Key (format-host-port (socket.address-host Peer) (socket.address-port Peer))
         Existing (dict-get (udp-state.by-key St) Key)
      (if (not (empty? Existing))
          (do (udp-session.last-ms-> Existing Now) Existing)
          (open-session St Key Peer Now))))

(define open-session
  St Key Peer Now ->
    (do (if (>= (length (udp-state.sessions St)) (udp-state.max-sessions St))
            (evict-oldest-session St)
            true)
        (let UpSock (socket.udp-bind (udp-state.up-bind-host St) 0)
             UpAddr (socket.closing-on-error UpSock
                      (freeze (socket.udp-resolve UpSock
                                (udp-state.upstream-host St)
                                (udp-state.upstream-port St))))
             Sess (:udp-session
                    key <- Key
                    client-addr <- Peer
                    up-sock <- UpSock
                    up-addr <- UpAddr
                    last-ms <- Now)
          (do (shen.dict-> (udp-state.by-key St) Key Sess)
              (shen.dict-> (udp-state.by-up St) UpSock Sess)
              (udp-state.sessions-> St [Sess | (udp-state.sessions St)])
              Sess))))

(define close-session
  St Sess ->
    (let Key (udp-session.key Sess)
         UpSock (udp-session.up-sock Sess)
      (do (trap-error (shen.dict-rm (udp-state.by-key St) Key) (/. E skip))
          (trap-error (shen.dict-rm (udp-state.by-up St) UpSock) (/. E skip))
          (udp-state.sessions-> St (remove-session Key (udp-state.sessions St)))
          (drop-queued-for-sock St UpSock)
          (udp-state.holds-> St (remove-holds-for-key Key (udp-state.holds St)))
          (trap-error (socket.close UpSock) (/. E skip))
          true)))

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
  St -> (let Ss (udp-state.sessions St)
          (if (empty? Ss) true (close-session St (oldest-session Ss)))))

(define evict-idle-sessions
  St Now ->
    (let Cutoff (- Now (udp-state.idle-ms St))
      (evict-idle-list St (udp-state.sessions St) Cutoff)))

(define evict-idle-list
  _ [] _ -> true
  St [S | Rest] Cutoff ->
    (do (if (< (udp-session.last-ms S) Cutoff) (close-session St S) true)
        (evict-idle-list St Rest Cutoff)))

\\ ---------------------------------------------------------------------------
\\ Scheduled send queue (sorted by ascending DueMs, stable on ties) and reorder holds.

(define queue-insert
  Item [] -> [Item]
  Item [H | Rest] ->
    (if (< (hd Item) (hd H))
        [Item H | Rest]
        [H | (queue-insert Item Rest)]))

(define enqueue-send
  St DueMs Sock Addr Payload ->
    (if (>= (udp-state.queue-len St) (udp-state.max-queue St))
        (do (udp-state.queue-dropped-> St (+ 1 (udp-state.queue-dropped St)))
            (log-event (udp-state.logger St)
              [object ["event" "queue_full"] ["t_ms" (- (clock.monotonic) (udp-state.start-ms St))]])
            false)
        (do (udp-state.queue-> St (queue-insert [DueMs Sock Addr Payload] (udp-state.queue St)))
            (udp-state.queue-len-> St (+ 1 (udp-state.queue-len St)))
            true)))

(define drop-queued-for-sock
  St Sock ->
    (let Kept (filter-queue-sock Sock (udp-state.queue St))
      (do (udp-state.queue-> St Kept)
          (udp-state.queue-len-> St (length Kept))
          true)))

(define filter-queue-sock
  _ [] -> []
  Sock [[DueMs S Addr Data] | Rest] ->
    (if (= S Sock)
        (filter-queue-sock Sock Rest)
        [[DueMs S Addr Data] | (filter-queue-sock Sock Rest)]))

(define safe-send-to
  St Sock Addr Payload ->
    (trap-error (socket.send-to Sock Addr Payload)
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
                (udp-state.queue-len-> St (- (udp-state.queue-len St) 1))
                (safe-send-to St Sock Addr Data)
                (flush-due-queue St Now)))
          true)))

\\ Reorder hold: [Key Dir DueMs Sock Addr Payload].
(define take-hold
  _ _ [] Acc -> [[] (reverse Acc)]
  Key Dir [[K D Due S A P] | Rest] Acc ->
    (if (and (= K Key) (= D Dir))
        [[K D Due S A P] (append (reverse Acc) Rest)]
        (take-hold Key Dir Rest [[K D Due S A P] | Acc])))

(define remove-holds-for-key
  _ [] -> []
  Key [[K D Due S A P] | Rest] ->
    (if (= K Key)
        (remove-holds-for-key Key Rest)
        [[K D Due S A P] | (remove-holds-for-key Key Rest)]))

(define flush-due-holds
  St Now ->
    (let Split (partition-due-holds (udp-state.holds St) Now [] [])
         Due (hd Split)
         Keep (hd (tl Split))
      (do (udp-state.holds-> St Keep)
          (send-due-holds St Due))))

(define partition-due-holds
  [] _ Due Keep -> [(reverse Due) (reverse Keep)]
  [[K D T S A P] | Rest] Now Due Keep ->
    (if (<= T Now)
        (partition-due-holds Rest Now [[K D T S A P] | Due] Keep)
        (partition-due-holds Rest Now Due [[K D T S A P] | Keep])))

(define send-due-holds
  _ [] -> true
  St [[_ _ _ S A P] | Rest] ->
    (do (safe-send-to St S A P) (send-due-holds St Rest)))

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
         Action (eval-rules (udp-state.rules St) Dir DirSeq Total Key Payload (udp-state.rng St))
         Plan (plan-action Action Payload Now (udp-state.rng St))
      (apply-udp-plan St Dir DirSeq Key DestSock DestAddr Payload Plan Now)))

(define apply-udp-plan
  St Dir Seq Key _ _ Payload [drop Label Extra] Now ->
    (do (udp-state.dropped-> St (+ 1 (udp-state.dropped St)))
        (log-packet St Dir Seq Key (shen-jit.bytes-length Payload) Label Extra Now))
  St Dir Seq Key DestSock DestAddr Payload [reorder OutPayload Label Extra] Now ->
    (let _ (udp-state.reordered-> St (+ 1 (udp-state.reordered St)))
         _ (maybe-count-mutated St Payload OutPayload)
         Found (take-hold Key Dir (udp-state.holds St) [])
         Held (hd Found)
         RestHolds (hd (tl Found))
      (do (udp-state.holds-> St RestHolds)
          (if (empty? Held)
              (udp-state.holds-> St
                [[Key Dir (+ Now (udp-state.reorder-hold-ms St)) DestSock DestAddr OutPayload] | RestHolds])
              (let HS (hd (tl (tl (tl Held))))
                   HA (hd (tl (tl (tl (tl Held)))))
                   HP (hd (tl (tl (tl (tl (tl Held))))))
                (do (enqueue-send St Now DestSock DestAddr OutPayload)
                    (enqueue-send St Now HS HA HP))))
          (log-packet St Dir Seq Key (shen-jit.bytes-length Payload) Label Extra Now)))
  St Dir Seq Key DestSock DestAddr Payload [deliver Sends Label Extra] Now ->
    (let FirstDue (hd (hd Sends))
         FirstOut (hd (tl (hd Sends)))
         _ (if (> FirstDue Now) (udp-state.delayed-> St (+ 1 (udp-state.delayed St))) true)
         _ (if (> (length Sends) 1) (udp-state.duplicated-> St (+ 1 (udp-state.duplicated St))) true)
         _ (maybe-count-mutated St Payload FirstOut)
         Found (take-hold Key Dir (udp-state.holds St) [])
         Held (hd Found)
         RestHolds (hd (tl Found))
      (do (enqueue-all St DestSock DestAddr Sends)
          (if (not (empty? Held))
              (let HS (hd (tl (tl (tl Held))))
                   HA (hd (tl (tl (tl (tl Held)))))
                   HP (hd (tl (tl (tl (tl (tl Held))))))
                (do (udp-state.holds-> St RestHolds)
                    (enqueue-send St FirstDue HS HA HP)))
              true)
          (log-packet St Dir Seq Key (shen-jit.bytes-length Payload) Label Extra Now))))

(define maybe-count-mutated
  St Before After ->
    (if (= Before After)
        true
        (do (udp-state.mutated-> St (+ 1 (udp-state.mutated St))) true)))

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

(define str-starts?
  S Prefix ->
    (let B (shen-jit.string->bytes S)
         P (shen-jit.string->bytes Prefix)
      (bytes-prefix? B P)))

(define handle-control
  St ->
    (trap-error
      (let Peer (socket.accept (udp-state.control-sock St))
        (socket.closing-on-error Peer
          (freeze (do (if (socket.readable? Peer 200)
                          (let Line (socket.recv-string Peer 256)
                            (respond-control St Peer Line))
                          true)
                      (socket.close Peer)))))
      (/. E true)))

(define send-control-reply
  Peer Http? StatusLine Body ->
    (if Http?
        (let Resp (make-string "HTTP/1.1 ~Ac#13;c#10;Content-Type: application/jsonc#13;c#10;Content-Length: ~Ac#13;c#10;Connection: closec#13;c#10;c#13;c#10;~A"
                    StatusLine
                    (shen-jit.bytes-length (shen-jit.string->bytes Body))
                    Body)
          (socket.send Peer Resp))
        (socket.send Peer Body)))

(define respond-control
  St Peer Line ->
    (let Http? (or (str-starts? Line "GET ") (str-starts? Line "POST "))
      (cond ((or (str-starts? Line "stop") (str-starts? Line "POST /stop"))
              (do (send-control-reply Peer Http? "200 OK" (encode-json-line [object ["stopping" true]]))
                  (udp-state.stopping-> St true)))
            ((or (str-starts? Line "status") (str-starts? Line "GET /status"))
              (send-control-reply Peer Http? "200 OK" (encode-json-line (status-json St))))
            (true
              (send-control-reply Peer Http? "400 Bad Request"
                (encode-json-line [object ["error" "unknown command"]]))))))

\\ ---------------------------------------------------------------------------
\\ Main poll-many event loop.

(define next-due-ms
  St ->
    (let Q (udp-state.queue St)
         QDue (if (cons? Q) (hd (hd Q)) [])
      (min-hold-due (udp-state.holds St) QDue)))

(define min-hold-due
  [] Best -> Best
  [[_ _ Due _ _ _] | Rest] [] -> (min-hold-due Rest Due)
  [[_ _ Due _ _ _] | Rest] Best -> (min-hold-due Rest (if (< Due Best) Due Best)))

(define loop-timeout-ms
  St Now ->
    (let Due (next-due-ms St)
      (if (empty? Due)
          250
          (let Diff (- Due Now)
            (cases (<= Diff 0) 0
                   (> Diff 250) 250
                   true Diff)))))

(define build-poll-list
  St ->
    (let R (socket.readable-event)
         UpEntries (map (/. S [(udp-session.up-sock S) R]) (udp-state.sessions St))
         WithFront [[(udp-state.front-sock St) R] | UpEntries]
         Ctrl (udp-state.control-sock St)
      (if (empty? Ctrl) WithFront [[Ctrl R] | WithFront])))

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
        (handle-datagram St client->upstream Sess
          (udp-session.up-sock Sess) (udp-session.up-addr Sess) Payload Now))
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
              (do (udp-session.last-ms-> Sess Now)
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
    (do (cond ((= S (udp-state.control-sock St)) (handle-control St))
              ((= S (udp-state.front-sock St)) (handle-front-readable St Now))
              (true (handle-upstream-readable St S Now)))
        (if (udp-state.stopping St) true (dispatch-ready St Rest Now))))

(define udp-loop
  St ->
    (let Now (clock.monotonic)
         _ (flush-due-holds St Now)
         _ (flush-due-queue St Now)
         _ (evict-idle-sessions St Now)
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
        (trap-error (socket.close (udp-state.front-sock St)) (/. E skip))
        (if (empty? (udp-state.control-sock St))
            true
            (trap-error (socket.close (udp-state.control-sock St)) (/. E skip)))
        (trap-error (logger-close (udp-state.logger St)) (/. E skip))
        true))

\\ ---------------------------------------------------------------------------
\\ Public entry point: (proxy.udp Listen Upstream Options)

(define opt-get
  _ [] Default -> Default
  Key [[K V] | _] _ -> V where (= Key K)
  Key [_ | Rest] Default -> (opt-get Key Rest Default))

(define merge-cli-overrides
  Opts ->
    (let Over (trap-error (value *cli-overrides*) (/. E []))
      (append Over Opts)))

(define udp
  ListenSpec UpstreamSpec Options ->
    (let Opts (merge-cli-overrides Options)
         ListenUse (opt-get listen Opts ListenSpec)
         UpstreamUse (opt-get upstream Opts UpstreamSpec)
         LP (parse-host-port ListenUse)
         UP (parse-host-port UpstreamUse)
         LHost (hd LP) LPort (hd (tl LP))
         UHost (hd UP) UPort (hd (tl UP))
         Seed (opt-get seed Opts 1)
         Rules (opt-get rules Opts [])
         MaxSess (opt-get max-sessions Opts 256)
         IdleMs (opt-get idle-ms Opts 30000)
         MaxQueue (opt-get max-queue Opts 4096)
         ReorderHold (opt-get reorder-hold-ms Opts 200)
         CtrlSpec (opt-get control Opts [])
         LogTarget (if (opt-get quiet Opts false) quiet (opt-get log Opts stdout))
         UpBindHost (probe-upstream-bind UHost UPort)
         FrontSock (socket.udp-bind LHost LPort)
         ActualPort (socket.port FrontSock)
         ListenStr (format-host-port LHost ActualPort)
         UpStr (format-host-port UHost UPort)
         CtrlSock (if (empty? CtrlSpec)
                      []
                      (socket.closing-on-error FrontSock
                        (freeze (let CP (parse-host-port CtrlSpec)
                                  (socket.listen (hd CP) (hd (tl CP)))))))
         CtrlStr (if (empty? CtrlSock)
                     ""
                     (let CP (parse-host-port CtrlSpec)
                       (format-host-port (hd CP) (socket.port CtrlSock))))
         Logger (socket.closing-on-error FrontSock
                  (freeze (if (empty? CtrlSock)
                              (logger-open LogTarget)
                              (socket.closing-on-error CtrlSock (freeze (logger-open LogTarget))))))
         St (:udp-state
              listen-str <- ListenStr
              upstream-str <- UpStr
              upstream-host <- UHost
              upstream-port <- UPort
              up-bind-host <- UpBindHost
              front-sock <- FrontSock
              control-sock <- CtrlSock
              control-str <- CtrlStr
              rules <- Rules
              rng <- (rng-make Seed)
              logger <- Logger
              start-ms <- (clock.monotonic)
              max-sessions <- MaxSess
              idle-ms <- IdleMs
              max-queue <- MaxQueue
              reorder-hold-ms <- ReorderHold
              scratch <- (shen-jit.bytes 65535)
              by-key <- (shen.dict 64)
              by-up <- (shen.dict 64)
              sessions <- []
              queue <- []
              queue-len <- 0
              holds <- []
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
         BaseReady [["event" "listening"] ["protocol" "udp"] ["listen" ListenStr] ["upstream" UpStr]]
         ReadyObj [object | (if (= CtrlStr "") BaseReady (append BaseReady [["control" CtrlStr]]))]
      (do (emit-stdout-json ReadyObj)
          (let Result (shen-jit.on-error (freeze (udp-loop St)) (freeze (cleanup-udp St)))
            (do (cleanup-udp St) Result)))))

)
