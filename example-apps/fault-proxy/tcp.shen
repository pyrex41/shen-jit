\\ TCP byte-stream fault-injection proxy over lib/socket.shen, isolates and channels.
\\ Architecture: dedicated acceptor isolate(s) feed accepted sockets to the main isolate,
\\ which owns cross-connection rule state and answers instantly via channel.wait-any;
\\ each TCP connection runs in its own isolate with a 2-socket socket.poll-many loop.
\\ The supervisor here serves http.shen's connections too.

(shen.x.namespace proxy
  (use clock)
  (use json)
  (use shen-jit)
  (use socket)
  (import struct defstruct)
  (externals [any c2u client->upstream control down ended idle-ms killed listen log
    max-buffer max-connections normal object quiet ready rules seed shutdown-grace
    skip stdout timeout u2c upstream upstream->client])

(define chan-ready?
  R -> (not (= (channel.wait-any [R] 0) [timeout])))

(define safe-send-chan
  Sender Msg ->
    (trap-error (do (channel.send Sender Msg) true) (/. E false)))

\\ ---------------------------------------------------------------------------
\\ Dedicated acceptor isolates (front listener and optional control listener).

(define accept-worker
  [Listener Tag Out] ->
    (trap-error (accept-loop Listener Tag Out)
      (/. E (if (= (error-to-string E) "killed")
                true
                (safe-send-chan Out [accept-error Tag (error-to-string E)])))))

\\ What a control connection asks is read here, so that one that sends nothing holds up neither
\\ the supervisor nor the traffic.
(define accept-loop
  Listener Tag Out ->
    (let Peer (socket.accept Listener)
         Msg (if (= Tag ctrl) [ctrl Peer (control-request Peer)] [front Peer])
      (do (socket.closing-on-error Peer (freeze (channel.send Out Msg)))
          (accept-loop Listener Tag Out))))

\\ ---------------------------------------------------------------------------
\\ Per-direction stream state inside a connection isolate.

(defstruct tcp-dir
  src
  dst
  delay-ms
  trickle-bytes
  trickle-ms
  close-after
  reset-after
  corrupts
  max-buffer
  (mutable eof-read)
  (mutable eof-sent)
  (mutable cap-reset)
  (mutable reset-pending)
  (mutable reset-due-ms)
  (mutable bytes-in)
  (mutable bytes-out)
  (mutable buf)
  (mutable buf-bytes)
  (mutable want-write)
  (mutable next-write-ms)
  (mutable delay-armed))

(define make-tcp-dir
  Src Dst [DelayMs TBytes TMs CloseN ResetN Corrupts _ _] MaxBuf ->
    (:tcp-dir
      src <- Src
      dst <- Dst
      delay-ms <- DelayMs
      trickle-bytes <- TBytes
      trickle-ms <- TMs
      close-after <- CloseN
      reset-after <- ResetN
      corrupts <- Corrupts
      max-buffer <- MaxBuf
      eof-read <- false
      eof-sent <- false
      cap-reset <- false
      reset-pending <- false
      reset-due-ms <- 0
      bytes-in <- 0
      bytes-out <- 0
      buf <- []
      buf-bytes <- 0
      want-write <- false
      next-write-ms <- 0
      delay-armed <- false))

\\ Apply stream-offset byte corruptions to a newly read chunk covering [StartOff, StartOff + Len).
(define apply-stream-corrupts
  Chunk _ _ [] -> Chunk
  Chunk StartOff Len [[At Val] | Rest] ->
    (do (if (and (>= At StartOff) (< At (+ StartOff Len)))
            (shen-jit.u8! Chunk (- At StartOff) Val)
            Chunk)
        (apply-stream-corrupts Chunk StartOff Len Rest)))

(define append-chunk
  [] Chunk -> [Chunk]
  [H | Rest] Chunk -> [H | (append-chunk Rest Chunk)])

\\ Compute effective byte cap for this direction: [Kind Limit] where Kind is reset, close, or none.
(define dir-byte-cap
  D -> (let RN (tcp-dir.reset-after D)
            CN (tcp-dir.close-after D)
         (cond ((and (not (empty? RN)) (not (empty? CN)))
                 (if (<= RN CN) [reset RN] [close CN]))
               ((not (empty? RN)) [reset RN])
               ((not (empty? CN)) [close CN])
               (true [none 0]))))

\\ Read non-blocking from D.src into Scratch, apply corruptions and close/reset caps.
\\ Returns true on normal progress/EOF/EAGAIN, false on hard peer error.
(define dir-read-once
  D Scratch Now ->
    (if (or (tcp-dir.eof-read D) (>= (tcp-dir.buf-bytes D) (tcp-dir.max-buffer D)))
        true
        (let Got (socket.c-recv (tcp-dir.src D) Scratch 16384 0)
          (cond ((> Got 0) (dir-ingest D Scratch Got Now))
                ((= Got 0) (do (tcp-dir.eof-read-> D true) true))
                ((again?) true)
                (true (do (tcp-dir.eof-read-> D true) false))))))

(define dir-ingest
  D Scratch Got Now ->
    (let Cap (dir-byte-cap D)
         Kind (hd Cap)
         Limit (hd (tl Cap))
         InBefore (tcp-dir.bytes-in D)
         Take (if (= Kind none)
                  Got
                  (let Rem (- Limit InBefore)
                    (if (<= Rem 0) 0 (if (< Got Rem) Got Rem))))
         HitCap (and (not (= Kind none)) (>= (+ InBefore Take) Limit))
      (do (if (> Take 0)
              (let Chunk (shen-jit.copy-bytes (shen-jit.bytes Take) 0 Scratch 0 Take)
                   _ (apply-stream-corrupts Chunk InBefore Take (tcp-dir.corrupts D))
                (do (tcp-dir.bytes-in-> D (+ InBefore Take))
                    (tcp-dir.buf-> D (append-chunk (tcp-dir.buf D) Chunk))
                    (tcp-dir.buf-bytes-> D (+ (tcp-dir.buf-bytes D) Take))
                    (if (and (not (tcp-dir.delay-armed D)) (> (tcp-dir.delay-ms D) 0))
                        (do (tcp-dir.delay-armed-> D true)
                            (tcp-dir.next-write-ms-> D (+ Now (tcp-dir.delay-ms D))))
                        true)))
              true)
          (if HitCap
              (do (tcp-dir.eof-read-> D true)
                  (if (= Kind reset) (tcp-dir.cap-reset-> D true) true))
              true)
          true)))

\\ Flush pending bytes from D.buf to D.dst honoring delay-ms and trickle timing.
\\ Returns true normally, false on hard write error.
(define dir-flush
  D Now ->
    (do (tcp-dir.want-write-> D false)
        (let Ok (dir-flush-loop D Now)
          (do (if (and Ok
                       (empty? (tcp-dir.buf D))
                       (tcp-dir.eof-read D)
                       (not (tcp-dir.eof-sent D))
                       (not (tcp-dir.reset-pending D)))
                  (if (tcp-dir.cap-reset D)
                      (do (tcp-dir.reset-pending-> D true)
                          \\ Allow loopback kernel delivery of already-written bytes before RST.
                          (tcp-dir.reset-due-ms-> D (if (= (tcp-dir.bytes-out D) 0) Now (+ Now 15))))
                      (do (trap-error (socket.shutdown (tcp-dir.dst D)) (/. E skip))
                          (tcp-dir.eof-sent-> D true)))
                  true)
              Ok))))

(define dir-flush-loop
  D Now ->
    (let Buf (tcp-dir.buf D)
      (cond ((empty? Buf) true)
            ((< Now (tcp-dir.next-write-ms D)) true)
            (true
              (let Head (hd Buf)
                   HLen (shen-jit.bytes-length Head)
                   TBytes (tcp-dir.trickle-bytes D)
                   Want (if (and (> TBytes 0) (< TBytes HLen)) TBytes HLen)
                   Sent (socket.c-send (tcp-dir.dst D) Head Want (socket.send-flags))
                (cond ((> Sent 0)
                        (let RestBuf (if (= Sent HLen)
                                         (tl Buf)
                                         [(shen-jit.copy-bytes (shen-jit.bytes (- HLen Sent)) 0 Head Sent (- HLen Sent))
                                          | (tl Buf)])
                          (do (tcp-dir.buf-> D RestBuf)
                              (tcp-dir.buf-bytes-> D (- (tcp-dir.buf-bytes D) Sent))
                              (tcp-dir.bytes-out-> D (+ (tcp-dir.bytes-out D) Sent))
                              (if (> TBytes 0)
                                  (do (tcp-dir.next-write-ms-> D (+ Now (tcp-dir.trickle-ms D)))
                                      (if (= (tcp-dir.trickle-ms D) 0)
                                          (dir-flush-loop D Now)
                                          true))
                                  (dir-flush-loop D Now)))))
                      ((= Sent 0)
                        (do (tcp-dir.want-write-> D true) true))
                      ((again?)
                        (do (tcp-dir.want-write-> D true) true))
                      (true
                        (do (tcp-dir.buf-> D [])
                            (tcp-dir.buf-bytes-> D 0)
                            (tcp-dir.eof-read-> D true)
                            (tcp-dir.eof-sent-> D true)
                            false))))))))

\\ Check zero-byte immediate close-after / reset-after at connection start.
(define dir-init-zero-cap
  D Now ->
    (let Cap (dir-byte-cap D)
         Kind (hd Cap)
         Limit (hd (tl Cap))
      (if (and (not (= Kind none)) (= Limit 0))
          (do (tcp-dir.eof-read-> D true)
              (if (= Kind reset)
                  (do (tcp-dir.cap-reset-> D true)
                      (tcp-dir.reset-pending-> D true)
                      (tcp-dir.reset-due-ms-> D Now))
                  (do (trap-error (socket.shutdown (tcp-dir.dst D)) (/. E skip))
                      (tcp-dir.eof-sent-> D true))))
          true)))

(define dir-next-timer
  D Best ->
    (let B1 (if (tcp-dir.reset-pending D)
                (if (or (empty? Best) (< (tcp-dir.reset-due-ms D) Best))
                    (tcp-dir.reset-due-ms D)
                    Best)
                Best)
      (if (and (cons? (tcp-dir.buf D)) (> (tcp-dir.next-write-ms D) 0))
          (if (or (empty? B1) (< (tcp-dir.next-write-ms D) B1))
              (tcp-dir.next-write-ms D)
              B1)
          B1)))

(define tcp-poll-entries
  ClientSock UpSock C2U U2C ->
    (let R (socket.readable-event)
         W (socket.writable-event)
         CEv (+ (if (and (not (tcp-dir.eof-read C2U))
                         (< (tcp-dir.buf-bytes C2U) (tcp-dir.max-buffer C2U))) R 0)
                (if (tcp-dir.want-write U2C) W 0))
         UEv (+ (if (and (not (tcp-dir.eof-read U2C))
                         (< (tcp-dir.buf-bytes U2C) (tcp-dir.max-buffer U2C))) R 0)
                (if (tcp-dir.want-write C2U) W 0))
         E1 (if (> UEv 0) [[UpSock UEv]] [])
      (if (> CEv 0) [[ClientSock CEv] | E1] E1)))

(define tcp-worker-timeout
  C2U U2C Now ->
    (let Due (dir-next-timer U2C (dir-next-timer C2U []))
      (if (empty? Due)
          50
          (let Diff (- Due Now)
            (cases (<= Diff 0) 0
                   (> Diff 50) 50
                   true Diff)))))

(define tcp-dispatch-poll
  _ _ _ _ _ [] _ -> true
  ClientSock UpSock C2U U2C Scratch [[S Revents] | Rest] Now ->
    (let R (socket.readable-event)
         Err (socket.error-event)
         Hup (socket.hangup-event)
         Readable (> (shen-jit.bit-and Revents (+ R (+ Err Hup))) 0)
         Ok (cond ((and (= S ClientSock) Readable)
                    (dir-read-once C2U Scratch Now))
                  ((and (= S UpSock) Readable)
                    (dir-read-once U2C Scratch Now))
                  (true true))
      (if Ok
          (tcp-dispatch-poll ClientSock UpSock C2U U2C Scratch Rest Now)
          false)))

\\ The socket a direction's reset-after resets, when it is due: the one its stream goes to, as that
\\ is the side that reads a stream cut short. [] for none.
(define due-reset
  C2U U2C Now -> (cases (reset-due? C2U Now) (tcp-dir.dst C2U)
                        (reset-due? U2C Now) (tcp-dir.dst U2C)
                        true []))

(define reset-due?
  D Now -> (and (tcp-dir.reset-pending D) (>= Now (tcp-dir.reset-due-ms D))))

(define conn-outcome
  Reason C2U U2C ResetSock -> [Reason (tcp-dir.bytes-out C2U) (tcp-dir.bytes-out U2C) ResetSock])

\\ Main 2-socket loop inside the connection isolate.
\\ Returns [Reason C2UBytes U2CBytes ResetSock], ResetSock the socket to reset or [].
(define tcp-conn-loop
  ClientSock UpSock C2U U2C Scratch StopRecv ->
    (if (chan-ready? StopRecv)
        (conn-outcome "stopped" C2U U2C [])
        (let Now (clock.monotonic)
             Due (due-reset C2U U2C Now)
          (cond ((not (empty? Due)) (conn-outcome "reset" C2U U2C Due))
                (true
                  (let Ok1 (dir-flush C2U Now)
                       Ok2 (dir-flush U2C Now)
                       Due2 (due-reset C2U U2C Now)
                    (cond ((not (empty? Due2)) (conn-outcome "reset" C2U U2C Due2))
                          ((and (tcp-dir.eof-sent C2U) (tcp-dir.eof-sent U2C))
                            (conn-outcome "closed" C2U U2C []))
                          ((not (and Ok1 Ok2))
                            (conn-outcome "error" C2U U2C []))
                          (true
                            (let Entries (tcp-poll-entries ClientSock UpSock C2U U2C)
                                 Timeout (tcp-worker-timeout C2U U2C Now)
                              (if (empty? Entries)
                                  (do (if (> Timeout 0) (channel.wait-any [StopRecv] Timeout) true)
                                      (tcp-conn-loop ClientSock UpSock C2U U2C Scratch StopRecv))
                                  (let Ready (socket.poll-many Entries Timeout)
                                       After (clock.monotonic)
                                       ROk (tcp-dispatch-poll ClientSock UpSock C2U U2C Scratch Ready After)
                                    (if ROk
                                        (tcp-conn-loop ClientSock UpSock C2U U2C Scratch StopRecv)
                                        (do (dir-flush C2U After)
                                            (dir-flush U2C After)
                                            (conn-outcome "closed" C2U U2C []))))))))))))))

\\ Ends with [conn-done ConnId Reason Reset? Fields] to the supervisor, Fields the JSON log's.
(define tcp-connection-worker
  [ConnId ClientSock UpHost UpPort C2UPlan U2CPlan MaxBuf EventOut StopRecv] ->
    (let Done (trap-error
                (let Outcome (tcp-run-connection ClientSock UpHost UpPort C2UPlan U2CPlan MaxBuf StopRecv)
                  [conn-done ConnId (hd Outcome) (not (empty? (hd (tl (tl (tl Outcome))))))
                   [["bytes_c2u" (hd (tl Outcome))] ["bytes_u2c" (hd (tl (tl Outcome)))]]])
                (/. E (do (trap-error (socket.close ClientSock) (/. X skip))
                          [conn-done ConnId "error" false
                           [["bytes_c2u" 0] ["bytes_u2c" 0] ["error" (error-to-string E)]]])))
      (do (trap-error (channel.close StopRecv) (/. E skip))
          (safe-send-chan EventOut Done)
          true)))

(define tcp-run-connection
  ClientSock UpHost UpPort C2UPlan U2CPlan MaxBuf StopRecv ->
    (let UpSock (socket.closing-on-error ClientSock
                  (freeze (socket.connect UpHost UpPort)))
      (shen-jit.on-error
        (freeze
          (do (trap-error (socket.no-delay ClientSock) (/. E skip))
              (trap-error (socket.no-delay UpSock) (/. E skip))
              (let C2U (make-tcp-dir ClientSock UpSock C2UPlan MaxBuf)
                   U2C (make-tcp-dir UpSock ClientSock U2CPlan MaxBuf)
                   Scratch (shen-jit.bytes 16384)
                   Now (clock.monotonic)
                   _ (dir-init-zero-cap C2U Now)
                   _ (dir-init-zero-cap U2C Now)
                   Outcome (tcp-conn-loop ClientSock UpSock C2U U2C Scratch StopRecv)
                   ResetSock (hd (tl (tl (tl Outcome))))
                (do (end-socket ClientSock ResetSock)
                    (end-socket UpSock ResetSock)
                    Outcome))))
        (freeze
          (do (trap-error (socket.close UpSock) (/. E skip))
              (trap-error (socket.close ClientSock) (/. E skip)))))))

\\ Closes S, with a reset when it is the one reset-after resets.
(define end-socket
  S ResetSock -> (trap-error (if (= S ResetSock) (socket.reset S) (socket.close S)) (/. E skip)))

\\ The plans of a new connection's directions, from the rules, in the main isolate.
(define spawn-tcp-worker
  St ConnId ClientSock StopRecv ->
    (let Rng (sup.rng St)
         Empty (shen-jit.bytes 0)
         C2UAct (rule-action (sup.logger St) (sup.start-ms St)
                  (freeze (eval-rules (sup.rules St) client->upstream ConnId ConnId "" Empty Rng)))
         U2CAct (rule-action (sup.logger St) (sup.start-ms St)
                  (freeze (eval-rules (sup.rules St) upstream->client ConnId ConnId "" Empty Rng)))
         C2UPlan (plan-tcp-action C2UAct Rng)
         U2CPlan (plan-tcp-action U2CAct Rng)
         _ (sup-log St [["event" "connection"] ["protocol" "tcp"] ["conn" ConnId]
                        ["c2u_action" (plan-label C2UPlan)] ["u2c_action" (plan-label U2CPlan)]])
      (isolate.spawn tcp-connection-worker
        [ConnId ClientSock (sup.upstream-host St) (sup.upstream-port St) C2UPlan U2CPlan
         (sup.max-buffer St) (sup.event-sender St) (channel.give StopRecv)])))

(define plan-label
  Plan -> (hd (tl (tl (tl (tl (tl (tl Plan))))))))

\\ ---------------------------------------------------------------------------
\\ Main isolate supervisor of TCP and HTTP connections, over channel.wait-any on the acceptors,
\\ the connections' events and requests for plans, and their monitors.

(defstruct sup
  protocol
  listen-str
  upstream-str
  upstream-host
  upstream-port
  front-sock
  control-sock
  accept-ch
  accept-iso
  accept-mon
  ctrl-ch
  ctrl-iso
  ctrl-mon
  rpc-ch
  rpc-sender
  event-ch
  event-sender
  rules
  rng
  route-counts
  logger
  start-ms
  max-connections
  max-head
  max-buffer
  shutdown-grace
  (mutable connections)
  (mutable stopping)
  (mutable accepted)
  (mutable completed)
  (mutable failed)
  (mutable rejected)
  (mutable requests)
  (mutable resets)
  (mutable fallbacks)
  (mutable bytes-c2u)
  (mutable bytes-u2c)
  (mutable peak))

(define sup-status
  St -> [object
          ["protocol" (sup.protocol St)]
          ["listen" (sup.listen-str St)]
          ["upstream" (sup.upstream-str St)]
          ["active" (length (sup.connections St))]
          ["accepted" (sup.accepted St)]
          ["completed" (sup.completed St)]
          | (if (= (sup.protocol St) "tcp")
                [["failed" (sup.failed St)]
                 ["rejected" (sup.rejected St)]
                 ["resets" (sup.resets St)]
                 ["bytes_c2u" (sup.bytes-c2u St)]
                 ["bytes_u2c" (sup.bytes-u2c St)]
                 ["peak" (sup.peak St)]]
                [["rejected" (sup.rejected St)]
                 ["requests" (sup.requests St)]
                 ["resets" (sup.resets St)]
                 ["fallbacks" (sup.fallbacks St)]
                 ["peak" (sup.peak St)]])])

\\ An event in the log: Fields with the time put after the event's name.
(define sup-log
  St [Event | Fields]
  -> (log-event (sup.logger St)
       [object Event ["t_ms" (- (clock.monotonic) (sup.start-ms St))] | Fields]))

(define admit
  St ClientSock ->
    (if (>= (length (sup.connections St)) (sup.max-connections St))
        (do (trap-error (socket.close ClientSock) (/. E skip))
            (sup.rejected-> St (+ 1 (sup.rejected St)))
            (sup-log St [["event" "rejected"] ["protocol" (sup.protocol St)]
                         ["reason" "max_connections"]]))
        (let ConnId (+ 1 (sup.accepted St))
             _ (sup.accepted-> St ConnId)
             StopRecv (socket.closing-on-error ClientSock (freeze (channel.new 1)))
             StopSender (channel.sender StopRecv)
             Iso (shen-jit.on-error
                   (freeze (socket.closing-on-error ClientSock
                             (freeze (if (= (sup.protocol St) "tcp")
                                         (spawn-tcp-worker St ConnId ClientSock StopRecv)
                                         (spawn-http-worker St ConnId ClientSock StopRecv)))))
                   (freeze (trap-error (channel.close StopRecv) (/. E skip))))
             Mon (isolate.monitor Iso)
             Cs [[Iso Mon StopSender ConnId] | (sup.connections St)]
          (do (sup.connections-> St Cs)
              (if (> (length Cs) (sup.peak St)) (sup.peak-> St (length Cs)) true)))))

\\ Each message waiting on Ch, to F, or none when Ch is [].
(define drain
  Ch F -> (if (and (not (empty? Ch)) (chan-ready? Ch))
              (do (F (channel.next Ch)) (drain Ch F))
              true))

(define drain-running
  St Ch F -> (if (sup.stopping St) true (drain Ch (/. M (if (sup.stopping St) (close-orphan-msg M) (F M))))))

(define handle-accept
  St (with-externals [ok] [ok [front Peer]]) -> (admit St Peer)
  St (with-externals [ok] [ok [accept-error _ Err]]) ->
    (sup-log St [["event" "accept_error"] ["protocol" (sup.protocol St)] ["error" Err]])
  _ _ -> true)

(define handle-ctrl
  St (with-externals [ok] [ok [ctrl Peer Line]]) ->
    (if (answer-control Peer Line (sup-status St)) (sup.stopping-> St true) true)
  _ _ -> true)

(define handle-event
  St (with-externals [ok] [ok [conn-done ConnId Reason Reset? Fields]]) ->
    (do (sup.bytes-c2u-> St (+ (sup.bytes-c2u St) (json-field "bytes_c2u" Fields 0)))
        (sup.bytes-u2c-> St (+ (sup.bytes-u2c St) (json-field "bytes_u2c" Fields 0)))
        (if Reset? (sup.resets-> St (+ 1 (sup.resets St))) true)
        (if (= Reason "error") (sup.failed-> St (+ 1 (sup.failed St))) true)
        (sup-log St [["event" "connection_closed"] ["protocol" (sup.protocol St)] ["conn" ConnId]
                     ["reason" Reason] ["reset" Reset?] | Fields]))
  St (with-externals [ok] [ok [http-fallback ConnId NBytes]]) ->
    (do (sup.fallbacks-> St (+ 1 (sup.fallbacks St)))
        (sup-log St [["event" "http_fallback"] ["conn" ConnId] ["bytes" NBytes]]))
  St (with-externals [ok] [ok [http-response | Fields]]) ->
    (sup-log St [["event" "http_response"] | Fields])
  _ _ -> true)

(define json-field
  _ [] Default -> Default
  Key [[K V] | _] _ -> V where (= K Key)
  Key [_ | Rest] Default -> (json-field Key Rest Default))

(define handle-rpc
  St (with-externals [ok] [ok [http-decide ConnId Method Target Path Headers ReplySender]]) ->
    (decide-http St ConnId Method Target Path Headers ReplySender)
  _ _ -> true)

(define drain-connections-mail
  St -> (do (drain (sup.event-ch St) (/. M (handle-event St M)))
            (drain (sup.rpc-ch St) (/. M (handle-rpc St M)))))

(define reap-conns
  St -> (sup.connections-> St (reap-conn-list St (sup.connections St) [])))

(define reap-conn-list
  _ [] Live -> (reverse Live)
  St [[Iso Mon StopSender ConnId] | Rest] Live ->
    (if (chan-ready? Mon)
        (do (trap-error (channel.receive Mon) (/. E skip))
            (trap-error (channel.close Mon) (/. E skip))
            (trap-error (channel.close StopSender) (/. E skip))
            (sup.completed-> St (+ 1 (sup.completed St)))
            (reap-conn-list St Rest Live))
        (reap-conn-list St Rest [[Iso Mon StopSender ConnId] | Live])))

(define monitors
  St -> (map (/. C (hd (tl C))) (sup.connections St)))

(define channels
  [] -> []
  [[] | Rest] -> (channels Rest)
  [Ch | Rest] -> [Ch | (channels Rest)])

(define supervise
  St -> (do (reap-conns St)
            (drain-connections-mail St)
            (drain-running St (sup.ctrl-ch St) (/. M (handle-ctrl St M)))
            (drain-running St (sup.accept-ch St) (/. M (handle-accept St M)))
            (if (sup.stopping St)
                (sup-shutdown St)
                (do (channel.wait-any (channels [(sup.ctrl-ch St) (sup.rpc-ch St) (sup.accept-ch St)
                                                 (sup.event-ch St) | (monitors St)])
                                      100)
                    (supervise St)))))

(define stop-acceptor
  Iso Mon Ch Sock ->
    (do (if (empty? Iso) true (trap-error (isolate.kill Iso) (/. E skip)))
        (if (empty? Mon) true
            (do (trap-error (channel.wait-any [Mon] 1000) (/. E skip))
                (trap-error (channel.close Mon) (/. E skip))))
        (if (empty? Ch) true (drain Ch (fn close-orphan-msg)))
        (if (empty? Ch) true (trap-error (channel.close Ch) (/. E skip)))
        (if (empty? Sock) true (trap-error (socket.close Sock) (/. E skip)))))

(define close-orphan-msg
  (with-externals [ok] [ok [_ Peer | _]]) -> (trap-error (socket.close Peer) (/. E skip))
  _ -> true)

(define sup-shutdown
  St ->
    (do (stop-acceptor (sup.accept-iso St) (sup.accept-mon St) (sup.accept-ch St) (sup.front-sock St))
        (stop-acceptor (sup.ctrl-iso St) (sup.ctrl-mon St) (sup.ctrl-ch St) (sup.control-sock St))
        (map (/. C (trap-error (channel.close (hd (tl (tl C)))) (/. E skip))) (sup.connections St))
        (drain-conns St (+ (clock.monotonic) (sup.shutdown-grace St)))
        (drain (sup.event-ch St) (/. M (handle-event St M)))
        (if (empty? (sup.rpc-ch St)) true (trap-error (channel.close (sup.rpc-ch St)) (/. E skip)))
        (trap-error (channel.close (sup.event-ch St)) (/. E skip))
        (trap-error (logger-close (sup.logger St)) (/. E skip))
        (sup-status St)))

\\ Waits for the connections to end, answering what they ask meanwhile, and kills those left at
\\ Deadline.
(define drain-conns
  St Deadline ->
    (do (reap-conns St)
        (drain-connections-mail St)
        (if (empty? (sup.connections St))
            true
            (let Now (clock.monotonic)
              (if (>= Now Deadline)
                  (do (map (/. C (trap-error (isolate.kill (hd C)) (/. E skip))) (sup.connections St))
                      (wait-killed St (+ Now 2000)))
                  (let Left (- Deadline Now)
                    (do (channel.wait-any (channels [(sup.rpc-ch St) (sup.event-ch St) | (monitors St)])
                                          (if (> Left 50) 50 Left))
                        (drain-conns St Deadline))))))))

(define wait-killed
  St Deadline ->
    (do (reap-conns St)
        (drain (sup.event-ch St) (/. M (handle-event St M)))
        (if (or (empty? (sup.connections St)) (>= (clock.monotonic) Deadline))
            true
            (do (channel.wait-any (monitors St) 50)
                (wait-killed St Deadline)))))

\\ ---------------------------------------------------------------------------
\\ Public entry points: (proxy.tcp Listen Upstream Options), and proxy.http in http.shen.

(define tcp
  ListenSpec UpstreamSpec Options -> (serve-stream "tcp" ListenSpec UpstreamSpec Options))

(define serve-stream
  Proto ListenSpec UpstreamSpec Options ->
    (let Opts (proxy-options Options)
         LP (endpoint listen Opts ListenSpec)
         UP (endpoint upstream Opts UpstreamSpec)
         Rules (check-rules Proto (opt-get rules Opts []))
         MaxConns (opt-get max-connections Opts 64)
         FrontSock (socket.listen (hd LP) (hd (tl LP)))
         ListenStr (format-host-port (hd LP) (socket.port FrontSock))
         UpStr (format-host-port (hd UP) (hd (tl UP)))
         Ctrl (open-control Opts FrontSock)
         CtrlSock (hd Ctrl)
         Logger (open-log Opts [FrontSock CtrlSock])
         AcceptCh (channel.new 64)
         EventCh (channel.new (+ 16 (* 2 MaxConns)))
         RpcCh (if (= Proto "http") (channel.new (+ 16 (* 2 MaxConns))) [])
         CtrlCh (if (empty? CtrlSock) [] (channel.new 16))
         AcceptIso (isolate.spawn accept-worker [FrontSock front (channel.sender AcceptCh)])
         CtrlIso (if (empty? CtrlSock) [] (isolate.spawn accept-worker [CtrlSock ctrl (channel.sender CtrlCh)]))
         St (:sup
              protocol <- Proto
              listen-str <- ListenStr
              upstream-str <- UpStr
              upstream-host <- (hd UP)
              upstream-port <- (hd (tl UP))
              front-sock <- FrontSock
              control-sock <- CtrlSock
              accept-ch <- AcceptCh
              accept-iso <- AcceptIso
              accept-mon <- (isolate.monitor AcceptIso)
              ctrl-ch <- CtrlCh
              ctrl-iso <- CtrlIso
              ctrl-mon <- (if (empty? CtrlIso) [] (isolate.monitor CtrlIso))
              rpc-ch <- RpcCh
              rpc-sender <- (if (empty? RpcCh) [] (channel.sender RpcCh))
              event-ch <- EventCh
              event-sender <- (channel.sender EventCh)
              rules <- Rules
              rng <- (rng-make (opt-get seed Opts 1))
              route-counts <- (shen.dict 64)
              logger <- Logger
              start-ms <- (clock.monotonic)
              max-connections <- MaxConns
              max-head <- (opt-get max-head Opts 65536)
              max-buffer <- (opt-get max-buffer Opts 262144)
              shutdown-grace <- (opt-get shutdown-grace Opts 1000)
              connections <- []
              stopping <- false
              accepted <- 0
              completed <- 0
              failed <- 0
              rejected <- 0
              requests <- 0
              resets <- 0
              fallbacks <- 0
              bytes-c2u <- 0
              bytes-u2c <- 0
              peak <- 0)
      (do (emit-ready Proto ListenStr UpStr (hd (tl Ctrl)))
          (shen-jit.on-error (freeze (supervise St)) (freeze (sup-shutdown St))))))

)
