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
    max-buffer max-connections max-head normal object quiet ready rules seed shutdown-grace
    skip stdin-stop stdout timeout transcript transcript-body u2c upstream upstream->client match-body])

(define chan-ready?
  R -> (not (= (channel.wait-any [R] 0) [timeout])))

\\ Waits Ms milliseconds, unless R is ready before, and gives whether it waited them all. A trickle
\\ or a delay waits here. macOS stretches a timed wait on a condition, as channel.wait-any does, or
\\ nanosleep, where it throttles the process, as CI's runner does: 50 ms took 140 under taskpolicy -b.
\\ A poll's timeout it keeps, so POSIX polls no descriptors, in slices that look at R, while Windows,
\\ whose WSAPoll refuses no descriptors, keeps the wait.
(define wait-unless
  R Ms -> (wait-unless-until R (+ (clock.monotonic) Ms)))

(define wait-unless-until
  R Until -> (let Left (- Until (clock.monotonic))
               (cases (<= Left 0) (not (chan-ready? R))
                      (socket.windows?) (= (channel.wait-any [R] Left) [timeout])
                      (chan-ready? R) false
                      true (do (socket.c-poll (shen-jit.bytes 0) 0 (if (< Left 50) Left 50))
                               (wait-unless-until R Until)))))

(define safe-send-chan
  Sender Msg ->
    (trap-error (do (channel.send Sender Msg) true) (/. E false)))

\\ ---------------------------------------------------------------------------
\\ Dedicated acceptor isolates (front listener and optional control listener).

(define accept-worker
  [Listener Tag Out] -> (accept-loop Listener Tag Out (channel.new 1) ""))

\\ What a control connection asks is read here, so that one that sends nothing holds up neither
\\ the supervisor nor the traffic. An error ends no acceptor: a peer that reset before it was
\\ accepted or set up, or no descriptor left. It is reported once until an accept succeeds. A peer
\\ that went away is passed over at once; when accept fails otherwise, as out of descriptors or
\\ memory, which takes a while to change, the next try waits 100 ms.
(define accept-loop
  Listener Tag Out Pause Last ->
    (let Got (trap-error (accept-next Listener) (/. E [failed -2 (error-to-string E)]))
      (cases (= (hd Got) accepted)
               (let Peer (hd (tl Got))
                    Msg (if (= Tag ctrl) [ctrl Peer (control-request Peer)] [front Peer])
                 (do (socket.closing-on-error Peer (freeze (channel.send Out Msg)))
                     (accept-loop Listener Tag Out Pause "")))
             true
               (let Code (hd (tl Got))
                    Text (hd (tl (tl Got)))
                 (if (= Text "killed")
                     true
                     (do (if (= Text Last) true (channel.send Out [accept-error Tag Text]))
                         (if (or (= Code -1) (socket.peer-gone? Code)) true (channel.wait-any [Pause] 100))
                         (accept-loop Listener Tag Out Pause Text)))))))

\\ [accepted S], or [failed Code Text] with accept's errno, -1 for a socket that it gave but that
\\ could not be set up, as macOS gives one whose peer has reset, and which the next accept does not
\\ see either.
(define accept-next
  Listener -> (let S (socket.c-accept Listener [] [])
                (cases (>= S 0) (trap-error [accepted (socket.set-up S)] (/. E [failed -1 (error-to-string E)]))
                       (again?) (do (socket.readable? Listener 100) (accept-next Listener))
                       true (let Code (shen-jit.errno)
                              [failed Code (socket-error-text "accept" Code)]))))

\\ ---------------------------------------------------------------------------
\\ Per-direction stream state inside a connection isolate. Buf holds [Due Chunk] for each chunk read
\\ and not yet sent, Due when the delay lets it go: the delay holds each byte for as long, so that it
\\ is the link's latency, and the end of the stream after them.

(defstruct tcp-dir
  src
  dst
  faults
  max-buffer
  (mutable eof-read)
  (mutable eof-sent)
  (mutable cap-reset)
  (mutable reset-pending)
  (mutable reset-due-ms)
  (mutable end-due-ms)
  (mutable error)
  (mutable bytes-in)
  (mutable bytes-out)
  (mutable buf)
  (mutable buf-bytes)
  (mutable want-write)
  (mutable next-write-ms))

(define make-tcp-dir
  Src Dst Plan MaxBuf ->
    (:tcp-dir
      src <- Src
      dst <- Dst
      faults <- (make-faults Plan)
      max-buffer <- MaxBuf
      eof-read <- false
      eof-sent <- false
      cap-reset <- false
      reset-pending <- false
      reset-due-ms <- 0
      end-due-ms <- 0
      error <- []
      bytes-in <- 0
      bytes-out <- 0
      buf <- []
      buf-bytes <- 0
      want-write <- false
      next-write-ms <- 0))

(define append-chunk
  [] Chunk -> [Chunk]
  [H | Rest] Chunk -> [H | (append-chunk Rest Chunk)])

\\ Read non-blocking from D.src into Scratch, apply corruptions and close/reset caps.
\\ Returns true on normal progress/EOF/EAGAIN, false on hard peer error, which D keeps as
\\ [src Code].
(define dir-read-once
  D Scratch Now ->
    (if (or (tcp-dir.eof-read D) (>= (tcp-dir.buf-bytes D) (tcp-dir.max-buffer D)))
        true
        (let Got (socket.c-recv (tcp-dir.src D) Scratch 16384 0)
          (cond ((> Got 0) (dir-ingest D Scratch Got Now))
                ((= Got 0) (do (tcp-dir.eof-read-> D true)
                               (tcp-dir.end-due-ms-> D (+ Now (faults.delay-ms (tcp-dir.faults D))))
                               true))
                ((again?) true)
                (true (do (tcp-dir.error-> D [src (shen-jit.errno)])
                          (tcp-dir.eof-read-> D true)
                          false))))))

(define dir-ingest
  D Scratch Got Now ->
    (let F (tcp-dir.faults D)
         InBefore (tcp-dir.bytes-in D)
         Take (cap-room F InBefore Got)
      (do (if (> Take 0)
              (let Chunk (shen-jit.copy-bytes (shen-jit.bytes Take) 0 Scratch 0 Take)
                   _ (apply-stream-corrupts Chunk InBefore Take (faults.corrupts F))
                (do (tcp-dir.bytes-in-> D (+ InBefore Take))
                    (tcp-dir.buf-> D (append-chunk (tcp-dir.buf D) [(+ Now (faults.delay-ms F)) Chunk]))
                    (tcp-dir.buf-bytes-> D (+ (tcp-dir.buf-bytes D) Take))))
              true)
          (if (cap-reached? F (+ InBefore Take))
              (do (tcp-dir.eof-read-> D true)
                  (if (cap-reset? F) (tcp-dir.cap-reset-> D true) true))
              true)
          true)))

\\ Flush pending bytes from D.buf to D.dst as each chunk's due time and the trickle let them.
\\ Returns true normally, false on hard write error.
(define dir-flush
  D Now ->
    (do (tcp-dir.want-write-> D false)
        (let Ok (dir-flush-loop D Now)
          \\ A source that broke sends no FIN: the connection ends with a reset.
          (do (if (and Ok
                       (empty? (tcp-dir.buf D))
                       (tcp-dir.eof-read D)
                       (empty? (tcp-dir.error D))
                       (not (tcp-dir.eof-sent D))
                       (not (tcp-dir.reset-pending D))
                       (>= Now (tcp-dir.end-due-ms D)))
                  (if (tcp-dir.cap-reset D)
                      (do (tcp-dir.reset-pending-> D true)
                          (tcp-dir.reset-due-ms-> D (if (= (tcp-dir.bytes-out D) 0)
                                                        Now
                                                        (reset-deadline (tcp-dir.dst D) Now))))
                      (do (trap-error (socket.shutdown (tcp-dir.dst D)) (/. E skip))
                          (tcp-dir.eof-sent-> D true)))
                  true)
              Ok))))

(define dir-flush-loop
  D Now ->
    (let Buf (tcp-dir.buf D)
      (cond ((empty? Buf) true)
            ((< Now (hd (hd Buf))) (do (tcp-dir.next-write-ms-> D (hd (hd Buf))) true))
            (true
              (let Allow (allowance (tcp-dir.faults D) Now)
                (if (= Allow 0)
                    (do (tcp-dir.next-write-ms-> D (next-allowed (tcp-dir.faults D)))
                        true)
                    (dir-send-head D Buf Allow Now)))))))

\\ Sends what Allow lets go of Buf's first chunk, then goes on with the rest.
(define dir-send-head
  D Buf Allow Now ->
    (let Due (hd (hd Buf))
         Head (hd (tl (hd Buf)))
         HLen (shen-jit.bytes-length Head)
         Want (if (and (> Allow 0) (< Allow HLen)) Allow HLen)
         Sent (socket.c-send (tcp-dir.dst D) Head Want (socket.send-flags))
      (cond ((> Sent 0)
              (let RestBuf (if (= Sent HLen)
                               (tl Buf)
                               [[Due (shen-jit.copy-bytes (shen-jit.bytes (- HLen Sent)) 0 Head Sent (- HLen Sent))]
                                | (tl Buf)])
                (do (tcp-dir.buf-> D RestBuf)
                    (tcp-dir.buf-bytes-> D (- (tcp-dir.buf-bytes D) Sent))
                    (tcp-dir.bytes-out-> D (+ (tcp-dir.bytes-out D) Sent))
                    (spent (tcp-dir.faults D) Sent)
                    (dir-flush-loop D Now))))
            ((= Sent 0)
              (do (tcp-dir.want-write-> D true) true))
            ((again?)
              (do (tcp-dir.want-write-> D true) true))
            (true
              (do (tcp-dir.error-> D [dst (shen-jit.errno)])
                  (tcp-dir.buf-> D [])
                  (tcp-dir.buf-bytes-> D 0)
                  (tcp-dir.eof-read-> D true)
                  (tcp-dir.eof-sent-> D true)
                  false)))))

\\ A zero-byte close-after or reset-after ends the direction at once, or after its delay.
(define dir-init-zero-cap
  D Now ->
    (let F (tcp-dir.faults D)
      (if (cap-reached? F 0)
          (do (tcp-dir.eof-read-> D true)
              (tcp-dir.cap-reset-> D (cap-reset? F))
              (tcp-dir.end-due-ms-> D (+ Now (faults.delay-ms F))))
          true)))

(define dir-next-timer
  D Best ->
    (let B1 (if (tcp-dir.reset-pending D)
                (if (or (empty? Best) (< (tcp-dir.reset-due-ms D) Best))
                    (tcp-dir.reset-due-ms D)
                    Best)
                Best)
         \\ A direction waiting for its socket to take more waits for poll, not for a time.
         B2 (if (and (cons? (tcp-dir.buf D)) (not (tcp-dir.want-write D)) (> (tcp-dir.next-write-ms D) 0))
                (if (or (empty? B1) (< (tcp-dir.next-write-ms D) B1))
                    (tcp-dir.next-write-ms D)
                    B1)
                B1)
      \\ The end follows the bytes, so it is a time only once none are left to send.
      (if (and (empty? (tcp-dir.buf D)) (tcp-dir.eof-read D) (not (tcp-dir.eof-sent D))
               (not (tcp-dir.reset-pending D)) (> (tcp-dir.end-due-ms D) 0))
          (if (or (empty? B2) (< (tcp-dir.end-due-ms D) B2)) (tcp-dir.end-due-ms D) B2)
          B2)))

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

\\ A reset waiting for what went before it to reach the other end asks again every 2 ms.
(define tcp-worker-timeout
  C2U U2C Now ->
    (let Due (dir-next-timer U2C (dir-next-timer C2U []))
         Most (if (or (tcp-dir.reset-pending C2U) (tcp-dir.reset-pending U2C)) 2 50)
      (if (empty? Due)
          Most
          (let Diff (- Due Now)
            (cases (<= Diff 0) 0
                   (> Diff Most) Most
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

\\ Whether a reset-after is due in either direction. It resets both sides, as an abort does: the
\\ side a stream goes to reads it cut short, and the other cannot go on.
(define due-reset?
  C2U U2C Now -> (or (reset-due? C2U Now) (reset-due? U2C Now)))

\\ A reset is due once what went before it has reached the other end, or at its deadline.
(define reset-due?
  D Now -> (and (tcp-dir.reset-pending D)
                (or (>= Now (tcp-dir.reset-due-ms D))
                    (acknowledged? (tcp-dir.dst D)))))

(define conn-outcome
  Reason C2U U2C Reset? -> [Reason (tcp-dir.bytes-out C2U) (tcp-dir.bytes-out U2C) Reset?])

\\ A side that breaks, as by a reset, is passed on as a reset to the other: client_reset when the
\\ client's side broke, upstream_reset for the upstream's, or error for another error.
(define broken-outcome
  C2U U2C -> (let Side (broken-side C2U U2C)
                  Code (hd (tl Side))
               (conn-outcome (cases (not (reset-error? Code)) "error"
                                    (= (hd Side) client) "client_reset"
                                    true "upstream_reset")
                             C2U U2C true)))

\\ [Side Code] of the error that ended the connection: the side whose socket failed, and its errno.
(define broken-side
  C2U U2C -> (broken-side-of (tcp-dir.error C2U) (tcp-dir.error U2C)))

(define broken-side-of
  [src Code] _ -> [client Code]
  [dst Code] _ -> [upstream Code]
  _ [src Code] -> [upstream Code]
  _ [dst Code] -> [client Code]
  _ _ -> [client 0])

\\ Main 2-socket loop inside the connection isolate.
\\ Returns [Reason C2UBytes U2CBytes Reset?], Reset? whether both sockets end with a reset.
(define tcp-conn-loop
  ClientSock UpSock C2U U2C Scratch StopRecv ->
    (if (chan-ready? StopRecv)
        (conn-outcome "stopped" C2U U2C false)
        (let Now (clock.monotonic)
          (cond ((due-reset? C2U U2C Now) (conn-outcome "reset" C2U U2C true))
                (true
                  (let Ok1 (dir-flush C2U Now)
                       Ok2 (dir-flush U2C Now)
                    (cond ((due-reset? C2U U2C Now) (conn-outcome "reset" C2U U2C true))
                          ((and (tcp-dir.eof-sent C2U) (tcp-dir.eof-sent U2C))
                            (conn-outcome "closed" C2U U2C false))
                          ((not (and Ok1 Ok2)) (broken-outcome C2U U2C))
                          (true
                            (let Entries (tcp-poll-entries ClientSock UpSock C2U U2C)
                                 Timeout (tcp-worker-timeout C2U U2C Now)
                              (if (empty? Entries)
                                  (do (if (> Timeout 0) (wait-unless StopRecv Timeout) true)
                                      (tcp-conn-loop ClientSock UpSock C2U U2C Scratch StopRecv))
                                  (let Ready (socket.poll-many Entries Timeout)
                                       After (clock.monotonic)
                                       ROk (tcp-dispatch-poll ClientSock UpSock C2U U2C Scratch Ready After)
                                    (if ROk
                                        (tcp-conn-loop ClientSock UpSock C2U U2C Scratch StopRecv)
                                        (do (dir-flush C2U After)
                                            (dir-flush U2C After)
                                            (broken-outcome C2U U2C))))))))))))))

\\ Ends with [conn-done ConnId Reason Reset? Fields] to the supervisor, Fields the JSON log's.
(define tcp-connection-worker
  [ConnId ClientSock UpHost UpPort C2UPlan U2CPlan MaxBuf EventOut StopRecv] ->
    (let Done (trap-error
                (let Outcome (tcp-run-connection ClientSock UpHost UpPort C2UPlan U2CPlan MaxBuf StopRecv)
                  [conn-done ConnId (hd Outcome) (hd (tl (tl (tl Outcome))))
                   [["bytes_c2u" (hd (tl Outcome))] ["bytes_u2c" (hd (tl (tl Outcome)))]]])
                \\ tcp-run-connection has closed both sockets: closing the client's again could
                \\ close a connection another isolate has accepted since, under the same number.
                (/. E [conn-done ConnId "error" false
                       [["bytes_c2u" 0] ["bytes_u2c" 0] ["error" (error-to-string E)]]]))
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
                   Reset? (hd (tl (tl (tl Outcome))))
                (do (end-socket ClientSock Reset?)
                    (end-socket UpSock Reset?)
                    Outcome))))
        (freeze
          (do (trap-error (socket.close UpSock) (/. E skip))
              (trap-error (socket.close ClientSock) (/. E skip)))))))

(define end-socket
  S Reset? -> (trap-error (if Reset? (socket.reset S) (socket.close S)) (/. E skip)))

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
  transcript
  tape-limit
  replay
  start-ms
  max-connections
  max-head
  max-buffer
  shutdown-grace
  idle-ms
  stdin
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
          | (append (upstream-fields St)
                    [["active" (length (sup.connections St))]
                     ["accepted" (sup.accepted St)]
                     ["completed" (sup.completed St)]]
                    (if (= (sup.protocol St) "tcp")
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
                         ["peak" (sup.peak St)]]))])

\\ Where the responses come from: the upstream, or the transcript a replay answers from, with how
\\ many responses it kept and how many exchanges it left out, and the upstream it has for the rest.
(define upstream-fields
  St -> (let R (sup.replay St)
              Up (if (empty? (sup.upstream-str St)) [] [["upstream" (sup.upstream-str St)]])
          (if (empty? R)
              Up
              [["transcript" (recordings.path R)] ["responses" (recordings.responses R)]
               ["skipped" (recordings.skipped R)]
               ["skipped_reasons" [object | (recordings.skipped-reasons R)]] | Up])))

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
             DrainRecv (if (= (sup.protocol St) "tcp")
                           []
                           (socket.closing-on-error ClientSock (freeze (channel.new 1))))
             DrainSender (if (empty? DrainRecv) [] (channel.sender DrainRecv))
             Iso (shen-jit.on-error
                   (freeze (socket.closing-on-error ClientSock
                             (freeze (if (= (sup.protocol St) "tcp")
                                         (spawn-tcp-worker St ConnId ClientSock StopRecv)
                                         (spawn-http-worker St ConnId ClientSock StopRecv DrainRecv)))))
                   (freeze (do (trap-error (channel.close StopRecv) (/. E skip))
                               (if (empty? DrainRecv) true
                                   (trap-error (channel.close DrainRecv) (/. E skip))))))
             Mon (isolate.monitor Iso)
             Cs [[Iso Mon StopSender DrainSender ConnId] | (sup.connections St)]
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
    (if (answer-control Peer Line (sup-status St) (freeze (rewind-replay St))) (sup.stopping-> St true) true)
  St (with-externals [ok] [ok [accept-error _ Err]]) ->
    (sup-log St [["event" "accept_error"] ["protocol" "control"] ["error" Err]])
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
  St (with-externals [ok] [ok [http-transcript | Fields]]) ->
    (log-event (sup.transcript St) [object ["t_ms" (- (clock.monotonic) (sup.start-ms St))] | Fields])
  _ _ -> true)

(define json-field
  _ [] Default -> Default
  Key [[K V] | _] _ -> V where (= K Key)
  Key [_ | Rest] Default -> (json-field Key Rest Default))

(define handle-rpc
  St (with-externals [ok] [ok [http-decide ConnId Method Target Path Headers BodyKey ReplySender]]) ->
    (decide-http St ConnId Method Target Path Headers BodyKey ReplySender)
  _ _ -> true)

(define drain-connections-mail
  St -> (do (drain (sup.event-ch St) (/. M (handle-event St M)))
            (drain (sup.rpc-ch St) (/. M (handle-rpc St M)))))

(define reap-conns
  St -> (sup.connections-> St (reap-conn-list St (sup.connections St) [])))

(define reap-conn-list
  _ [] Live -> (reverse Live)
  St [[Iso Mon StopSender DrainSender ConnId] | Rest] Live ->
    (if (chan-ready? Mon)
        (do (trap-error (channel.receive Mon) (/. E skip))
            (trap-error (channel.close Mon) (/. E skip))
            (trap-error (channel.close StopSender) (/. E skip))
            (if (empty? DrainSender) true (trap-error (channel.close DrainSender) (/. E skip)))
            (sup.completed-> St (+ 1 (sup.completed St)))
            (reap-conn-list St Rest Live))
        (reap-conn-list St Rest [[Iso Mon StopSender DrainSender ConnId] | Live])))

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
            (if (or (stdin-ended? (sup.stdin St)) (log-broken? (sup.logger St)))
                (sup.stopping-> St true)
                true)
            (if (sup.stopping St)
                (sup-shutdown St)
                (do (channel.wait-any (channels [(sup.ctrl-ch St) (sup.rpc-ch St) (sup.accept-ch St)
                                                 (sup.event-ch St) (stdin-channel (sup.stdin St))
                                                 | (monitors St)])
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

\\ Stops taking connections, then gives those open the grace to end: an HTTP connection ends at its
\\ next request, or as it waits for one, and a TCP one as either side ends it. Those left are then
\\ stopped, and those that do not stop within a second killed.
(define sup-shutdown
  St ->
    (do (stop-acceptor (sup.accept-iso St) (sup.accept-mon St) (sup.accept-ch St) (sup.front-sock St))
        (stop-acceptor (sup.ctrl-iso St) (sup.ctrl-mon St) (sup.ctrl-ch St) (sup.control-sock St))
        (end-stdin-watch (sup.stdin St))
        (map (/. C (let Drain (hd (tl (tl (tl C))))
                     (if (empty? Drain) true (trap-error (channel.close Drain) (/. E skip)))))
             (sup.connections St))
        (wait-conns St (+ (clock.monotonic) (sup.shutdown-grace St)))
        (map (/. C (trap-error (channel.close (hd (tl (tl C)))) (/. E skip))) (sup.connections St))
        (wait-conns St (+ (clock.monotonic) 1000))
        (map (/. C (trap-error (isolate.kill (hd C)) (/. E skip))) (sup.connections St))
        (wait-killed St (+ (clock.monotonic) 2000))
        (drain (sup.event-ch St) (/. M (handle-event St M)))
        (if (empty? (sup.rpc-ch St)) true (trap-error (channel.close (sup.rpc-ch St)) (/. E skip)))
        (trap-error (channel.close (sup.event-ch St)) (/. E skip))
        (trap-error (logger-close (sup.logger St)) (/. E skip))
        (trap-error (logger-close (sup.transcript St)) (/. E skip))
        (sup-status St)))

\\ Waits for the connections to end, until Deadline, answering what they ask meanwhile.
(define wait-conns
  St Deadline ->
    (do (reap-conns St)
        (drain-connections-mail St)
        (let Left (- Deadline (clock.monotonic))
          (if (or (empty? (sup.connections St)) (<= Left 0))
              true
              (do (channel.wait-any (channels [(sup.rpc-ch St) (sup.event-ch St) | (monitors St)])
                                    (if (> Left 50) 50 Left))
                  (wait-conns St Deadline))))))

(define wait-killed
  St Deadline ->
    (do (reap-conns St)
        (drain (sup.event-ch St) (/. M (handle-event St M)))
        (if (or (empty? (sup.connections St)) (>= (clock.monotonic) Deadline))
            true
            (do (channel.wait-any (monitors St) 50)
                (wait-killed St Deadline)))))

\\ ---------------------------------------------------------------------------
\\ Public entry points: (proxy.tcp Listen Upstream Options), proxy.http in http.shen and proxy.replay
\\ in replay.shen, which has a transcript where the others have an upstream.

(define tcp
  ListenSpec UpstreamSpec Options -> (serve-stream "tcp" ListenSpec UpstreamSpec Options))

(define serve-stream
  Proto ListenSpec UpstreamSpec Options ->
    (let Opts (proxy-options Options)
         _ (check-options Proto Opts)
         Replay? (= Proto "replay")
         LP (endpoint listen Opts ListenSpec)
         UP (cases (not Replay?) (endpoint upstream Opts UpstreamSpec)
                   (empty? (opt-get upstream Opts [])) [[] []]
                   true (endpoint upstream Opts []))
         Rules (check-rules (if Replay? "http" Proto) (opt-get rules Opts []))
         Replay (if Replay? (load-recordings UpstreamSpec (opt-get match-body Opts false)) [])
         TranscriptPath (opt-get transcript Opts [])
         _ (if (and Replay? (= TranscriptPath UpstreamSpec))
               (error "fault-proxy: --transcript would write over the transcript replay reads")
               skip)
         MaxConns (opt-get max-connections Opts 64)
         FrontSock (socket.listen (hd LP) (hd (tl LP)))
         ListenStr (format-host-port (hd LP) (socket.port FrontSock))
         UpStr (if (empty? (hd UP)) [] (format-host-port (hd UP) (hd (tl UP))))
         UpHost (if (empty? (hd UP))
                    []
                    (closing-all-on-error [FrontSock] (freeze (upstream-numeric (hd UP) (hd (tl UP))))))
         Ctrl (open-control Opts FrontSock)
         CtrlSock (hd Ctrl)
         Logger (open-log Opts [FrontSock CtrlSock])
         Transcript (if (empty? TranscriptPath)
                        []
                        (closing-all-on-error [FrontSock CtrlSock] (freeze (logger-open TranscriptPath))))
         Stdin (closing-all-on-error [FrontSock CtrlSock] (freeze (watch-stdin Opts)))
         AcceptCh (channel.new 64)
         EventCh (channel.new (+ 16 (* 2 MaxConns)))
         RpcCh (if (= Proto "tcp") [] (channel.new (+ 16 (* 2 MaxConns))))
         CtrlCh (if (empty? CtrlSock) [] (channel.new 16))
         AcceptIso (isolate.spawn accept-worker [FrontSock front (channel.sender AcceptCh)])
         CtrlIso (if (empty? CtrlSock) [] (isolate.spawn accept-worker [CtrlSock ctrl (channel.sender CtrlCh)]))
         St (:sup
              protocol <- Proto
              listen-str <- ListenStr
              upstream-str <- UpStr
              upstream-host <- UpHost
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
              transcript <- Transcript
              tape-limit <- (if (empty? Transcript) [] (opt-get transcript-body Opts 65536))
              replay <- Replay
              start-ms <- (clock.monotonic)
              max-connections <- MaxConns
              max-head <- (opt-get max-head Opts 65536)
              max-buffer <- (opt-get max-buffer Opts 262144)
              shutdown-grace <- (opt-get shutdown-grace Opts 1000)
              idle-ms <- (opt-get idle-ms Opts 60000)
              stdin <- Stdin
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
      (do (emit-ready Proto ListenStr (upstream-fields St) (hd (tl Ctrl)))
          (shen-jit.on-error (freeze (supervise St)) (freeze (sup-shutdown St))))))

)
