\\ TCP byte-stream fault-injection proxy over lib/socket.shen, isolates and channels.
\\ Architecture: dedicated acceptor isolate(s) feed accepted sockets to the main isolate,
\\ which owns cross-connection rule state and answers instantly via channel.wait-any;
\\ each TCP connection runs in its own isolate with a 2-socket socket.poll-many loop.

(shen.x.namespace proxy
  (use clock)
  (use grammar)
  (use json)
  (use shen-jit)
  (use socket)
  (import struct defstruct)
  (externals [any c2u client->upstream control down ended idle-ms killed listen log
    max-buffer max-connections normal object quiet ready rules seed shutdown-grace
    skip stdout timeout u2c upstream upstream->client])

(define tcp-again?
  -> (let Code (shen-jit.errno)
       (or (= Code (socket.by-os 11 35 10035)) (= Code (socket.by-os 4 4 10004)))))

(define chan-ready?
  R -> (not (= (channel.wait-any [R] 0) [timeout])))

(define safe-send-chan
  Sender Msg ->
    (trap-error (do (channel.send Sender Msg) true) (/. E false)))

\\ ---------------------------------------------------------------------------
\\ Dedicated acceptor isolates (front listener and optional control listener).

(define tcp-accept-worker
  [Listener Tag Out] ->
    (trap-error (tcp-accept-loop Listener Tag Out)
      (/. E (if (= (error-to-string E) "killed")
                true
                (safe-send-chan Out [accept-error Tag (error-to-string E)])))))

(define tcp-accept-loop
  Listener Tag Out ->
    (let Peer (socket.accept Listener)
      (do (socket.closing-on-error Peer (freeze (channel.send Out [Tag Peer])))
          (tcp-accept-loop Listener Tag Out))))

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
                ((tcp-again?) true)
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
                      ((tcp-again?)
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

\\ Main 2-socket loop inside the connection isolate.
\\ Returns [Reason C2UBytes U2CBytes Reset?].
(define tcp-conn-loop
  ClientSock UpSock C2U U2C Scratch StopRecv ->
    (if (chan-ready? StopRecv)
        ["stopped" (tcp-dir.bytes-out C2U) (tcp-dir.bytes-out U2C) false]
        (let Now (clock.monotonic)
          (cond ((and (tcp-dir.reset-pending C2U) (>= Now (tcp-dir.reset-due-ms C2U)))
                  ["reset" (tcp-dir.bytes-out C2U) (tcp-dir.bytes-out U2C) true])
                ((and (tcp-dir.reset-pending U2C) (>= Now (tcp-dir.reset-due-ms U2C)))
                  ["reset" (tcp-dir.bytes-out C2U) (tcp-dir.bytes-out U2C) true])
                (true
                  (let Ok1 (dir-flush C2U Now)
                       Ok2 (dir-flush U2C Now)
                    (cond ((or (and (tcp-dir.reset-pending C2U) (>= Now (tcp-dir.reset-due-ms C2U)))
                               (and (tcp-dir.reset-pending U2C) (>= Now (tcp-dir.reset-due-ms U2C))))
                            ["reset" (tcp-dir.bytes-out C2U) (tcp-dir.bytes-out U2C) true])
                          ((and (tcp-dir.eof-sent C2U) (tcp-dir.eof-sent U2C))
                            ["closed" (tcp-dir.bytes-out C2U) (tcp-dir.bytes-out U2C) false])
                          ((not (and Ok1 Ok2))
                            ["error" (tcp-dir.bytes-out C2U) (tcp-dir.bytes-out U2C) false])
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
                                            ["closed" (tcp-dir.bytes-out C2U) (tcp-dir.bytes-out U2C) false])))))))))))))

(define tcp-connection-worker
  [ConnId ClientSock UpHost UpPort C2UPlan U2CPlan MaxBuf StartMs EventOut StopRecv] ->
    (let Res (trap-error
               (tcp-run-connection ConnId ClientSock UpHost UpPort C2UPlan U2CPlan MaxBuf StartMs EventOut StopRecv)
               (/. E (do (trap-error (socket.close ClientSock) (/. X skip))
                         ["error" 0 0 false (error-to-string E)])))
      (do (trap-error (channel.close StopRecv) (/. E skip))
          (safe-send-chan EventOut [conn-done ConnId Res])
          true)))

(define tcp-run-connection
  ConnId ClientSock UpHost UpPort C2UPlan U2CPlan MaxBuf StartMs EventOut StopRecv ->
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
                   DoReset (hd (tl (tl (tl Outcome))))
                (do (if DoReset
                        (trap-error (socket.reset ClientSock) (/. E skip))
                        (trap-error (socket.close ClientSock) (/. E skip)))
                    (trap-error (socket.close UpSock) (/. E skip))
                    Outcome))))
        (freeze
          (do (trap-error (socket.close UpSock) (/. E skip))
              (trap-error (socket.close ClientSock) (/. E skip)))))))

\\ ---------------------------------------------------------------------------
\\ Main isolate supervisor (channel.wait-any over acceptors, events, monitors).

(defstruct tcp-state
  listen-str
  upstream-str
  upstream-host
  upstream-port
  front-sock
  control-sock
  control-str
  accept-ch
  accept-iso
  accept-mon
  ctrl-ch
  ctrl-iso
  ctrl-mon
  event-ch
  event-sender
  rules
  rng
  logger
  start-ms
  max-connections
  max-buffer
  shutdown-grace
  (mutable connections)
  (mutable stopping)
  (mutable accepted)
  (mutable completed)
  (mutable failed)
  (mutable rejected)
  (mutable resets)
  (mutable bytes-c2u)
  (mutable bytes-u2c)
  (mutable peak))

(define tcp-status-json
  St ->
    [object
      ["protocol" "tcp"]
      ["listen" (tcp-state.listen-str St)]
      ["upstream" (tcp-state.upstream-str St)]
      ["active" (length (tcp-state.connections St))]
      ["accepted" (tcp-state.accepted St)]
      ["completed" (tcp-state.completed St)]
      ["failed" (tcp-state.failed St)]
      ["rejected" (tcp-state.rejected St)]
      ["resets" (tcp-state.resets St)]
      ["bytes_c2u" (tcp-state.bytes-c2u St)]
      ["bytes_u2c" (tcp-state.bytes-u2c St)]
      ["peak" (tcp-state.peak St)]])

(define handle-tcp-control-peer
  St Peer ->
    (trap-error
      (socket.closing-on-error Peer
        (freeze (do (if (socket.readable? Peer 200)
                        (let Line (socket.recv-string Peer 256)
                          (respond-tcp-control St Peer Line))
                        true)
                    (socket.close Peer))))
      (/. E true)))

(define respond-tcp-control
  St Peer Line ->
    (let Http? (or (str-starts? Line "GET ") (str-starts? Line "POST "))
      (cond ((or (str-starts? Line "stop") (str-starts? Line "POST /stop"))
              (do (send-control-reply Peer Http? "200 OK" (encode-json-line [object ["stopping" true]]))
                  (tcp-state.stopping-> St true)))
            ((or (str-starts? Line "status") (str-starts? Line "GET /status"))
              (send-control-reply Peer Http? "200 OK" (encode-json-line (tcp-status-json St))))
            (true
              (send-control-reply Peer Http? "400 Bad Request"
                (encode-json-line [object ["error" "unknown command"]]))))))

(define plan-label
  Plan -> (hd (tl (tl (tl (tl (tl (tl Plan))))))))

(define admit-tcp-client
  St ClientSock ->
    (if (>= (length (tcp-state.connections St)) (tcp-state.max-connections St))
        (do (trap-error (socket.close ClientSock) (/. E skip))
            (tcp-state.rejected-> St (+ 1 (tcp-state.rejected St)))
            (log-event (tcp-state.logger St)
              [object ["event" "rejected"]
                      ["protocol" "tcp"]
                      ["t_ms" (- (clock.monotonic) (tcp-state.start-ms St))]
                      ["reason" "max_connections"]]))
        (let ConnId (+ 1 (tcp-state.accepted St))
             _ (tcp-state.accepted-> St ConnId)
             Empty (shen-jit.bytes 0)
             C2UAct (eval-rules (tcp-state.rules St) client->upstream ConnId ConnId "" Empty (tcp-state.rng St))
             U2CAct (eval-rules (tcp-state.rules St) upstream->client ConnId ConnId "" Empty (tcp-state.rng St))
             C2UPlan (plan-tcp-action C2UAct (tcp-state.rng St))
             U2CPlan (plan-tcp-action U2CAct (tcp-state.rng St))
             _ (log-event (tcp-state.logger St)
                 [object ["event" "connection"]
                         ["protocol" "tcp"]
                         ["t_ms" (- (clock.monotonic) (tcp-state.start-ms St))]
                         ["conn" ConnId]
                         ["c2u_action" (plan-label C2UPlan)]
                         ["u2c_action" (plan-label U2CPlan)]])
             StopRecv (socket.closing-on-error ClientSock (freeze (channel.new 1)))
             StopSender (channel.sender StopRecv)
             Iso (shen-jit.on-error
                   (freeze (socket.closing-on-error ClientSock
                             (freeze (isolate.spawn tcp-connection-worker
                                       [ConnId ClientSock
                                        (tcp-state.upstream-host St) (tcp-state.upstream-port St)
                                        C2UPlan U2CPlan
                                        (tcp-state.max-buffer St) (tcp-state.start-ms St)
                                        (tcp-state.event-sender St) (channel.give StopRecv)]))))
                   (freeze (trap-error (channel.close StopRecv) (/. E skip))))
             Mon (isolate.monitor Iso)
             Cs [[Iso Mon StopSender ConnId] | (tcp-state.connections St)]
          (do (tcp-state.connections-> St Cs)
              (if (> (length Cs) (tcp-state.peak St)) (tcp-state.peak-> St (length Cs)) true)))))

(define drain-accept
  St ->
    (if (and (not (tcp-state.stopping St)) (chan-ready? (tcp-state.accept-ch St)))
        (let Msg (channel.next (tcp-state.accept-ch St))
          (do (handle-accept-msg St Msg)
              (drain-accept St)))
        true))

(define handle-accept-msg
  St (with-externals [ok] [ok [front Peer]]) -> (admit-tcp-client St Peer)
  St (with-externals [ok] [ok [accept-error _ Err]]) ->
    (log-event (tcp-state.logger St)
      [object ["event" "accept_error"] ["protocol" "tcp"] ["error" Err]])
  _ _ -> true)

(define drain-control
  St ->
    (if (and (not (empty? (tcp-state.ctrl-ch St)))
             (not (tcp-state.stopping St))
             (chan-ready? (tcp-state.ctrl-ch St)))
        (let Msg (channel.next (tcp-state.ctrl-ch St))
          (do (handle-ctrl-msg St Msg)
              (drain-control St)))
        true))

(define handle-ctrl-msg
  St (with-externals [ok] [ok [ctrl Peer]]) -> (handle-tcp-control-peer St Peer)
  _ _ -> true)

(define drain-events
  St ->
    (if (chan-ready? (tcp-state.event-ch St))
        (let Msg (channel.next (tcp-state.event-ch St))
          (do (handle-event-msg St Msg)
              (drain-events St)))
        true))

(define handle-event-msg
  St (with-externals [ok] [ok [conn-done ConnId Outcome]]) ->
    (let Reason (hd Outcome)
         BC2U (hd (tl Outcome))
         BU2C (hd (tl (tl Outcome)))
         Reset? (hd (tl (tl (tl Outcome))))
      (do (tcp-state.bytes-c2u-> St (+ (tcp-state.bytes-c2u St) BC2U))
          (tcp-state.bytes-u2c-> St (+ (tcp-state.bytes-u2c St) BU2C))
          (if Reset? (tcp-state.resets-> St (+ 1 (tcp-state.resets St))) true)
          (if (= Reason "error") (tcp-state.failed-> St (+ 1 (tcp-state.failed St))) true)
          (log-event (tcp-state.logger St)
            [object ["event" "connection_closed"]
                    ["protocol" "tcp"]
                    ["t_ms" (- (clock.monotonic) (tcp-state.start-ms St))]
                    ["conn" ConnId]
                    ["reason" Reason]
                    ["bytes_c2u" BC2U]
                    ["bytes_u2c" BU2C]
                    ["reset" Reset?]])))
  _ _ -> true)

(define reap-tcp-conns
  St -> (tcp-state.connections-> St (reap-conn-list St (tcp-state.connections St) [])))

(define reap-conn-list
  _ [] Live -> (reverse Live)
  St [[Iso Mon StopSender ConnId] | Rest] Live ->
    (if (chan-ready? Mon)
        (let Down (trap-error (channel.receive Mon) (/. E [down Iso normal]))
          (do (trap-error (channel.close Mon) (/. E skip))
              (trap-error (channel.close StopSender) (/. E skip))
              (tcp-state.completed-> St (+ 1 (tcp-state.completed St)))
              (reap-conn-list St Rest Live)))
        (reap-conn-list St Rest [[Iso Mon StopSender ConnId] | Live])))

(define wait-channels
  St ->
    (let Mons (map (/. C (hd (tl C))) (tcp-state.connections St))
         Base [(tcp-state.accept-ch St) (tcp-state.event-ch St) | Mons]
         Ctrl (tcp-state.ctrl-ch St)
      (if (empty? Ctrl) Base [Ctrl | Base])))

(define tcp-supervise
  St ->
    (do (reap-tcp-conns St)
        (drain-events St)
        (drain-control St)
        (drain-accept St)
        (if (tcp-state.stopping St)
            (tcp-shutdown St)
            (do (channel.wait-any (wait-channels St) 100)
                (tcp-supervise St)))))

(define stop-acceptor
  Iso Mon Ch Sock ->
    (do (if (empty? Iso) true (trap-error (isolate.kill Iso) (/. E skip)))
        (if (empty? Mon) true
            (do (trap-error (channel.wait-any [Mon] 1000) (/. E skip))
                (trap-error (channel.close Mon) (/. E skip))))
        (if (empty? Ch) true (drain-orphan-accepts Ch))
        (if (empty? Ch) true (trap-error (channel.close Ch) (/. E skip)))
        (if (empty? Sock) true (trap-error (socket.close Sock) (/. E skip)))))

(define drain-orphan-accepts
  Ch ->
    (if (chan-ready? Ch)
        (let Msg (channel.next Ch)
          (do (close-orphan-msg Msg) (drain-orphan-accepts Ch)))
        true))

(define close-orphan-msg
  (with-externals [ok] [ok [_ Peer]]) -> (trap-error (socket.close Peer) (/. E skip))
  _ -> true)

(define tcp-shutdown
  St ->
    (do (stop-acceptor (tcp-state.accept-iso St) (tcp-state.accept-mon St)
                       (tcp-state.accept-ch St) (tcp-state.front-sock St))
        (stop-acceptor (tcp-state.ctrl-iso St) (tcp-state.ctrl-mon St)
                       (tcp-state.ctrl-ch St) (tcp-state.control-sock St))
        (map (/. C (trap-error (channel.close (hd (tl (tl C)))) (/. E skip)))
             (tcp-state.connections St))
        (tcp-drain-conns St (+ (clock.monotonic) (tcp-state.shutdown-grace St)))
        (drain-events St)
        (trap-error (channel.close (tcp-state.event-ch St)) (/. E skip))
        (trap-error (logger-close (tcp-state.logger St)) (/. E skip))
        (tcp-status-json St)))

(define tcp-drain-conns
  St Deadline ->
    (do (reap-tcp-conns St)
        (drain-events St)
        (if (empty? (tcp-state.connections St))
            true
            (let Now (clock.monotonic)
              (if (>= Now Deadline)
                  (do (map (/. C (trap-error (isolate.kill (hd C)) (/. E skip)))
                           (tcp-state.connections St))
                      (tcp-wait-killed St (+ Now 2000)))
                  (let Left (- Deadline Now)
                       Mons (map (/. C (hd (tl C))) (tcp-state.connections St))
                    (do (channel.wait-any [(tcp-state.event-ch St) | Mons] (if (> Left 50) 50 Left))
                        (tcp-drain-conns St Deadline))))))))

(define tcp-wait-killed
  St Deadline ->
    (do (reap-tcp-conns St)
        (drain-events St)
        (if (or (empty? (tcp-state.connections St)) (>= (clock.monotonic) Deadline))
            true
            (let Mons (map (/. C (hd (tl C))) (tcp-state.connections St))
              (do (channel.wait-any Mons 50)
                  (tcp-wait-killed St Deadline))))))

\\ ---------------------------------------------------------------------------
\\ Public entry point: (proxy.tcp Listen Upstream Options)

(define tcp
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
         MaxConns (opt-get max-connections Opts 64)
         MaxBuf (opt-get max-buffer Opts 262144)
         GraceMs (opt-get shutdown-grace Opts 1000)
         CtrlSpec (opt-get control Opts [])
         LogTarget (if (opt-get quiet Opts false) quiet (opt-get log Opts stdout))
         _ (grammar.finish)
         FrontSock (socket.listen LHost LPort)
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
         AcceptCh (channel.new 64)
         EventCh (channel.new (+ 16 (* 2 MaxConns)))
         CtrlCh (if (empty? CtrlSock) [] (channel.new 16))
         AcceptIso (isolate.spawn tcp-accept-worker [FrontSock front (channel.sender AcceptCh)])
         AcceptMon (isolate.monitor AcceptIso)
         CtrlIso (if (empty? CtrlSock)
                     []
                     (isolate.spawn tcp-accept-worker [CtrlSock ctrl (channel.sender CtrlCh)]))
         CtrlMon (if (empty? CtrlIso) [] (isolate.monitor CtrlIso))
         St (:tcp-state
              listen-str <- ListenStr
              upstream-str <- UpStr
              upstream-host <- UHost
              upstream-port <- UPort
              front-sock <- FrontSock
              control-sock <- CtrlSock
              control-str <- CtrlStr
              accept-ch <- AcceptCh
              accept-iso <- AcceptIso
              accept-mon <- AcceptMon
              ctrl-ch <- CtrlCh
              ctrl-iso <- CtrlIso
              ctrl-mon <- CtrlMon
              event-ch <- EventCh
              event-sender <- (channel.sender EventCh)
              rules <- Rules
              rng <- (rng-make Seed)
              logger <- Logger
              start-ms <- (clock.monotonic)
              max-connections <- MaxConns
              max-buffer <- MaxBuf
              shutdown-grace <- GraceMs
              connections <- []
              stopping <- false
              accepted <- 0
              completed <- 0
              failed <- 0
              rejected <- 0
              resets <- 0
              bytes-c2u <- 0
              bytes-u2c <- 0
              peak <- 0)
         BaseReady [["event" "listening"] ["protocol" "tcp"] ["listen" ListenStr] ["upstream" UpStr]]
         ReadyObj [object | (if (= CtrlStr "") BaseReady (append BaseReady [["control" CtrlStr]]))]
      (do (emit-stdout-json ReadyObj)
          (shen-jit.on-error (freeze (tcp-supervise St)) (freeze (tcp-shutdown St))))))

)
