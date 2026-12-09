\\ Sockets (lib/socket.shen), on loopback. Run by make test-ffi, after loading lib/ffi.shen and
\\ that file. Each test has a client and a server: in the main program, taking turns, or with the
\\ client in an isolate of its own, where one end must wait while the other works.

(set socket-test.*passed* 0)
(set socket-test.*failed* 0)

(define socket-test.result
  F -> (trap-error (thaw F) (/. E [error (error-to-string E)])))

(define socket-test.check
  Name Expected F -> (socket-test.compare Name Expected (socket-test.result F)))

(define socket-test.compare
  _ X X -> (set socket-test.*passed* (+ 1 (value socket-test.*passed*)))
  Name Expected Got -> (do (output "FAIL ~A: expected ~S, got ~S~%" Name Expected Got)
                           (set socket-test.*failed* (+ 1 (value socket-test.*failed*)))))

(define socket-test.prefix
  0 _ -> ""
  N S -> (cn (pos S 0) (socket-test.prefix (- N 1) (tlstr S))))

\\ Only how its message starts, since the rest depends on the system.
(define socket-test.raises
  Name Text F -> (socket-test.check Name Text
                   (freeze (socket-test.prefix (socket-test.length Text) (hd (tl (socket-test.result F)))))))

(define socket-test.length
  "" -> 0
  S -> (+ 1 (socket-test.length (tlstr S))))

(if (= (socket-test.result (freeze (socket.listen "127.0.0.1" 0)))
       [error "foreign: this static build cannot load libraries"])
    (do (output "1 passed, 0 failed (a static build)~%") (shen-jit.exit 0))
    skip)

(define socket-test.listener
  -> (socket.listen "127.0.0.1" 0))

\\ ---------------------------------------------------------------------------
\\ A client and a server.

(set l (socket-test.listener))
(socket-test.check "a port" true (freeze (> (socket.port (value l)) 0)))

\\ The server's turn: it echoes N bytes, whatever pieces they come in. On loopback a connect
\\ completes before the accept, and these small writes fit the system's buffers, so the two ends
\\ take turns in one isolate.
(define socket-test.echo
  _ 0 -> done
  S N -> (let B (socket.recv S N)
           (if (= (shen-jit.bytes-length B) 0)
               ended
               (do (socket.send S B) (socket-test.echo S (- N (shen-jit.bytes-length B)))))))

(set c (socket.connect "127.0.0.1" (socket.port (value l))))
(set s (socket.accept (value l)))
(socket-test.check "a string out" 5 (freeze (socket.send (value c) "hello")))
(socket-test.check "and back" "hello"
  (freeze (do (socket-test.echo (value s) 5) (socket.recv-string (value c) 100))))
(socket-test.check "a buffer" 3 (freeze (socket.send (value c) (shen-jit.string->bytes "abc"))))
(socket-test.check "and back" "abc" (freeze (do (socket-test.echo (value s) 3) (socket.recv-string (value c) 3))))
(socket-test.check "into a buffer" [2 "xy"]
  (freeze (let Buffer (shen-jit.bytes 10)
               Sent (socket.send (value c) "xy")
               Echoed (socket-test.echo (value s) 2)
               Got (socket.recv-into (value c) Buffer)
            [Got (shen-jit.bytes->string Buffer 0 Got)])))
(socket-test.check "no delay" true (freeze (socket.no-delay (value c))))
(socket-test.check "finished" true (freeze (socket.shutdown (value c))))
(socket-test.check "and the server sees it" true
  (freeze (let B (socket.recv (value s) 100)
            (if (= (shen-jit.bytes-length B) 0) (socket.close (value s)) B))))
(socket-test.check "and so does the client" 0 (freeze (shen-jit.bytes-length (socket.recv (value c) 100))))
(socket-test.check "closed" true (freeze (socket.close (value c))))

\\ A name with more than one address, of which one has nothing listening, on most systems.
(socket-test.check "by name, whichever address worked" true
  (freeze (let C (socket.connect "localhost" (socket.port (value l)))
               S (socket.accept (value l))
               Closed (socket.close S)
            (socket.close C))))

\\ ---------------------------------------------------------------------------
\\ More than the system will take at once: send has to wait, while the other end reads. So the
\\ client is an isolate, with a socket of its own, which answers with what send returned.

(define socket-test.count
  S Total -> (let N (shen-jit.bytes-length (socket.recv S 65536))
               (if (= N 0) Total (socket-test.count S (+ Total N)))))

(define socket-test.size -> 8000000)
(define socket-test.big
  -> (shen-jit.u8! (shen-jit.u8! (shen-jit.bytes (socket-test.size)) 0 7) (- (socket-test.size) 1) 9))

(define socket-test.client
  [Port Out] -> (channel.send Out (socket-test.result
                                     (freeze (let S (socket.connect "127.0.0.1" Port)
                                                  Sent (socket.send S (socket-test.big))
                                               (do (socket.close S) Sent))))))

(define socket-test.spawn-client
  -> (let R (channel.new 1)
          P (isolate.spawn socket-test.client [(socket.port (value l)) (channel.sender R)])
       R))

(set client (socket-test.spawn-client))
(socket-test.check "a lot received" 8000000
  (freeze (let S (socket.accept (value l))
               Got (socket-test.count S 0)
            (do (socket.close S) Got))))
(socket-test.check "and sent" 8000000 (freeze (channel.receive (value client))))

\\ Its last byte arrives last, which a copy of the wrong place would change.
(define socket-test.fill
  _ Buffer At -> Buffer where (= At (shen-jit.bytes-length Buffer))
  S Buffer At -> (let Part (socket.recv S (- (shen-jit.bytes-length Buffer) At))
                      Copied (shen-jit.copy-bytes Buffer At Part 0 (shen-jit.bytes-length Part))
                   (socket-test.fill S Buffer (+ At (shen-jit.bytes-length Part)))))

(set client (socket-test.spawn-client))
(socket-test.check "and it arrives in order" [7 0 9]
  (freeze (let S (socket.accept (value l))
               B (socket-test.fill S (shen-jit.bytes (socket-test.size)) 0)
            (do (socket.close S)
                [(shen-jit.u8 B 0) (shen-jit.u8 B 65536) (shen-jit.u8 B (- (socket-test.size) 1))]))))
(socket-test.check "and that finished" 8000000 (freeze (channel.receive (value client))))

\\ ---------------------------------------------------------------------------
\\ Waiting with a limit.

(set c (socket.connect "127.0.0.1" (socket.port (value l))))
(set a (socket.accept (value l)))
(socket-test.check "nothing to read yet" false (freeze (socket.readable? (value a) 50)))
(socket-test.check "nothing, at once" false (freeze (socket.readable? (value a) 0)))
(socket.send (value c) "x")
(socket-test.check "something to read" true (freeze (socket.readable? (value a) 5000)))
(socket-test.check "and it is there" "x" (freeze (socket.recv-string (value a) 10)))
(socket.close (value c))
(socket-test.check "a close is something to read" true (freeze (socket.readable? (value a) 5000)))

\\ ---------------------------------------------------------------------------
\\ What goes wrong.

\\ Writing to a closed connection ends a process by default, with SIGPIPE. It raises here, at
\\ the latest once the other end has answered.
(define socket-test.send-until-it-fails
  S 0 -> no-failure
  S N -> (do (socket.send S "x")
             (socket.readable? S 5)
             (socket-test.send-until-it-fails S (- N 1))))
(socket-test.raises "a send to a closed connection" "socket: send"
  (freeze (socket-test.send-until-it-fails (value a) 1000)))
(socket.close (value a))

(socket-test.raises "a port already in use" "socket: bind"
  (freeze (socket.listen "127.0.0.1" (socket.port (value l)))))
(socket-test.raises "a closed socket" "socket: send" (freeze (socket.send (value a) "x")))
(socket-test.raises "closed twice" "socket: close" (freeze (socket.close (value a))))
(socket-test.raises "a name that does not exist" "socket: cannot find"
  (freeze (socket.connect "no-such-host.invalid" 80)))

(set closed-port (socket.port (value l)))
(socket.close (value l))
(socket-test.raises "nothing listening" "socket: connect"
  (freeze (socket.connect "127.0.0.1" (value closed-port))))

(let L (socket.listen "127.0.0.1" 0)
     C (socket.connect "127.0.0.1" (socket.port L))
     S (socket.accept L)
     _ (socket.send C "x")
  (do
    (socket-test.check "negative wait refused" true
      (freeze
        (trap-error
          (do (socket.readable? S -1) false)
          (/. E true))))
    (socket-test.check "fractional wait refused" true
      (freeze
        (trap-error
          (do (socket.readable? S 100.5) false)
          (/. E true))))
    (socket.close S)
    (socket.close C)
    (socket.close L)))

\\ A kill reaches an isolate waiting in accept, between its poll slices.
(define socket-test.accept-forever
  [L Out] -> (do (channel.send Out ready) (socket.accept L)))

(let L (socket-test.listener)
     R (channel.new 1)
     I (isolate.spawn socket-test.accept-forever [L (channel.sender R)])
     M (isolate.monitor I)
     _ (channel.receive R)
     _ (isolate.kill I)
     Ready (channel.wait-any [M] 5000)
  (do (socket-test.check "a kill reaches an isolate waiting on a socket" [down killed]
        (freeze (if (= Ready [timeout]) Ready (let Down (channel.receive M) [(hd Down) (hd (tl (tl Down)))]))))
      (socket.close L)))

\\ And one finishing a connection. A listening socket never becomes writable, nor has an error, so it
\\ stands in for a connection that stays pending.
(define socket-test.connect-forever
  [L Out] -> (do (channel.send Out ready) (socket.finish-connecting L)))

(let L (socket-test.listener)
     R (channel.new 1)
     I (isolate.spawn socket-test.connect-forever [L (channel.sender R)])
     M (isolate.monitor I)
     _ (channel.receive R)
     _ (isolate.kill I)
     Ready (channel.wait-any [M] 5000)
  (do (socket-test.check "a kill reaches an isolate finishing a connection" [down killed]
        (freeze (if (= Ready [timeout]) Ready (let Down (channel.receive M) [(hd Down) (hd (tl (tl Down)))]))))
      (socket.close L)))

\\ A kill, raised once, ends a connect at the address it reached, rather than trying the next.
(let Tried (address-> (absvector 1) 0 [])
     Got (trap-error (socket.first-working (/. A (do (address-> Tried 0 [A | (<-address Tried 0)]) (simple-error "killed")))
                                           [a b] "none")
                     (/. E (error-to-string E)))
  (socket-test.check "a kill is not taken for an address that failed" ["killed" [a]]
    (freeze [Got (<-address Tried 0)])))

\\ ---------------------------------------------------------------------------
\\ A reset, after which the peer's read fails.

(let L (socket.listen "127.0.0.1" 0)
     C (socket.connect "127.0.0.1" (socket.port L))
     S (socket.accept L)
  (do (socket-test.check "reset returns true" true (freeze (socket.reset S)))
      (socket-test.check "peer sees reset as readable" true (freeze (socket.readable? C 5000)))
      (socket-test.raises "peer recv fails after reset" "socket: recv" (freeze (socket.recv C 100)))
      (socket-test.raises "reset on closed socket raises" "socket: setsockopt"
        (freeze (socket.reset S)))
      (socket.close C)
      (socket.close L)))

\\ What the other end has not acknowledged: what a peer that does not read leaves unsent, and none
\\ once it has read it all. Windows does not say.
(define socket-test.fill
  S Chunk N -> (let Sent (socket.c-send S Chunk (shen-jit.bytes-length Chunk) (socket.send-flags))
                 (if (> Sent 0) (socket-test.fill S Chunk (+ N Sent)) N)))

\\ Fills S, then gives [Sent Held]. macOS grows the peer's receive buffer as time passes, so that
\\ under GC stress it took all a fill had left: S fills again while none is held, up to Tries times.
(define socket-test.held
  S Chunk Sent Tries -> (let More (socket-test.fill S Chunk Sent)
                             Held (socket.unacknowledged S)
                          (if (or (socket.windows?) (> Held 0) (= Tries 0))
                              [More Held]
                              (socket-test.held S Chunk More (- Tries 1)))))

(define socket-test.drain
  _ _ 0 -> true
  C B N -> (socket-test.drain C B (- N (socket.recv-into C B))))

(define socket-test.acknowledged?
  S Tries -> (cases (= (socket.unacknowledged S) 0) true
                    (= Tries 0) false
                    true (do (socket.readable? S 10) (socket-test.acknowledged? S (- Tries 1)))))

(let L (socket-test.listener)
     C (socket.connect "127.0.0.1" (socket.port L))
     S (socket.accept L)
     Filled (socket-test.held S (shen-jit.bytes 65536) 0 20)
     Sent (hd Filled)
     Held (hd (tl Filled))
     _ (socket-test.drain C (shen-jit.bytes 65536) Sent)
  (do (socket-test.check "bytes unacknowledged while the peer does not read" true
        (freeze (if (socket.windows?) (= Held []) (> Held 0))))
      (socket-test.check "none unacknowledged once the peer has read them" true
        (freeze (if (socket.windows?)
                    (= (socket.unacknowledged S) [])
                    (socket-test.acknowledged? S 200))))
      (socket.close C)
      (socket.close S)
      (socket.close L)))

(tc +)

(define socket-test.typed-reset
  {--> boolean}
  -> (let L (socket.listen "127.0.0.1" 0)
          C (socket.connect "127.0.0.1" (socket.port L))
          S (socket.accept L)
          Ok (socket.reset S)
          _ (socket.close C)
          _ (socket.close L)
       Ok))

(tc -)

(socket-test.check "typed reset" true (freeze (socket-test.typed-reset)))

\\ ---------------------------------------------------------------------------
\\ UDP over IPv4: empty datagrams, long ones, connected sockets, and errors.

(let S (socket.udp-bind "127.0.0.1" 0)
     C (socket.udp-bind "127.0.0.1" 0)
     SPort (socket.port S)
     CPort (socket.port C)
     SAddr (socket.udp-resolve C "127.0.0.1" SPort)
  (do
    (socket-test.check "udp ephemeral port" true (freeze (and (> SPort 0) (> CPort 0))))
    (socket-test.check "resolved address predicate" [true false false]
      (freeze [(socket.address? SAddr) (socket.address? 42) (socket.address? [1 2 3])]))
    (socket-test.check "resolved host and port" ["127.0.0.1" SPort]
      (freeze [(socket.address-host SAddr) (socket.address-port SAddr)]))
    (socket-test.check "udp send-to string" 9 (freeze (socket.send-to C SAddr "hello udp")))
    (socket-test.check "udp recv-from-string and echo back"
      ["hello udp" "127.0.0.1" CPort "hello udp" "127.0.0.1" SPort]
      (freeze (let Got (socket.recv-from-string S 1024)
                   Msg (fst Got)
                   Peer (snd Got)
                   _ (socket.send-to S Peer Msg)
                   Back (socket.recv-from C 1024)
                   BackBytes (fst Back)
                   BackPeer (snd Back)
                [Msg (socket.address-host Peer) (socket.address-port Peer)
                 (shen-jit.bytes->string BackBytes 0 (shen-jit.bytes-length BackBytes))
                 (socket.address-host BackPeer) (socket.address-port BackPeer)])))
    (socket-test.check "udp send-to bytes and recv-from-into" [4 "ping" "127.0.0.1" CPort]
      (freeze (let Buf (shen-jit.bytes 16)
                   _ (socket.send-to C SAddr (shen-jit.string->bytes "ping"))
                   Got (socket.recv-from-into S Buf)
                   N (fst Got)
                   Peer (snd Got)
                [N (shen-jit.bytes->string Buf 0 N)
                 (socket.address-host Peer) (socket.address-port Peer)])))
    (socket-test.check "udp zero-length datagram string" [0 true "" CPort]
      (freeze (let Sent (socket.send-to C SAddr "")
                   Ready (socket.readable? S 2000)
                   Got (socket.recv-from-string S 64)
                [Sent Ready (fst Got) (socket.address-port (snd Got))])))
    (socket-test.check "udp zero-length datagram bytes" [0 0 CPort]
      (freeze (let Sent (socket.send-to C SAddr (shen-jit.bytes 0))
                   Got (socket.recv-from S 16)
                [Sent (shen-jit.bytes-length (fst Got)) (socket.address-port (snd Got))])))
    (socket-test.check "udp datagram longer than the buffer is cut, and the rest lost"
      ["0123" "next"]
      (freeze (do (socket.send-to C SAddr "0123456789")
                  (let Cut (fst (socket.recv-from-string S 4))
                       _ (socket.send-to C SAddr "next")
                    [Cut (fst (socket.recv-from-string S 64))]))))
    (socket-test.check "udp resolve gives an address of the socket's family" ["127.0.0.1" "local"]
      (freeze (let Local (socket.udp-resolve C "localhost" SPort)
                   _ (socket.send-to C Local "local")
                [(socket.address-host Local) (fst (socket.recv-from-string S 64))])))
    (socket-test.raises "recv-from zero size refused" "socket: size must be a whole number, 1 or more"
      (freeze (socket.recv-from S 0)))
    (socket-test.raises "recv-from-into empty buffer refused" "socket: receive buffer must not be empty"
      (freeze (socket.recv-from-into S (shen-jit.bytes 0))))
    (socket-test.check "udp reuse resolved address" ["a" "b" "c"]
      (freeze (do (socket.send-to C SAddr "a")
                  (socket.send-to C SAddr "b")
                  (socket.send-to C SAddr "c")
                  [(fst (socket.recv-from-string S 16))
                   (fst (socket.recv-from-string S 16))
                   (fst (socket.recv-from-string S 16))])))
    (socket-test.check "udp connected socket" ["connected" "pong"]
      (freeze (let U (socket.udp-connect "127.0.0.1" SPort)
                   _ (socket.send U "connected")
                   Got (socket.recv-from-string S 64)
                   _ (socket.send-to S (snd Got) "pong")
                   Reply (socket.recv-string U 64)
                   _ (socket.close U)
                [(fst Got) Reply])))
    \\ The port unreachable that the send brings back is the next read's error.
    (socket-test.check "connected udp raises for a peer that is gone" [true "socket: recvfrom"]
      (freeze (let Gone (socket.udp-bind "127.0.0.1" 0)
                   Port (socket.port Gone)
                   _ (socket.close Gone)
                   U (socket.udp-connect "127.0.0.1" Port)
                   _ (socket.send U "anyone?")
                   Ready (socket.readable? U 2000)
                   Got (if Ready
                           (socket-test.prefix 16
                             (hd (tl (socket-test.result (freeze (socket.recv-from U 64))))))
                           none)
                   _ (socket.close U)
                [Ready Got])))
    (socket-test.raises "udp bind port in use" "socket: bind"
      (freeze (socket.udp-bind "127.0.0.1" SPort)))
    (socket-test.raises "udp resolve unknown host" "socket: cannot find"
      (freeze (socket.udp-resolve C "no-such-host.invalid" 9000)))
    (socket-test.raises "udp send-to bad address" "socket: expected an address"
      (freeze (socket.send-to C "127.0.0.1" "x")))
    (socket-test.raises "address-host on non-address" "socket: expected an address"
      (freeze (socket.address-host 123)))
    (socket-test.raises "address-port on non-address" "socket: expected an address"
      (freeze (socket.address-port 123)))
    (socket-test.raises "recv-from negative size" "socket: size must be a whole number"
      (freeze (socket.recv-from S -1)))
    (socket-test.raises "recv-from fractional size" "socket: size must be a whole number"
      (freeze (socket.recv-from S 1.5)))
    (socket.close C)
    (socket.close S)
    (socket-test.raises "send-to closed socket" "socket: sendto"
      (freeze (socket.send-to C SAddr "x")))
    (socket-test.raises "recv-from closed socket" "socket: recvfrom"
      (freeze (socket.recv-from S 16)))))

\\ A stream's peer has no address in recvfrom: what was read comes back, with host "".
(let L (socket.listen "127.0.0.1" 0)
     C (socket.connect "127.0.0.1" (socket.port L))
     S (socket.accept L)
  (do (socket-test.check "recv-from on a stream keeps what it read" ["tcp data" "" 0]
        (freeze (do (socket.send C "tcp data")
                    (let Got (socket.recv-from-string S 64)
                      [(fst Got) (socket.address-host (snd Got)) (socket.address-port (snd Got))]))))
      (socket.close S)
      (socket.close C)
      (socket.close L)))

\\ ---------------------------------------------------------------------------
\\ IPv6 addresses as RFC 5952 writes them, and UDP over IPv6 where loopback has it.

(socket-test.check "ipv6 formatting"
  ["::1" "::" "2001:db8::1" "fe80::" "2001:db8:0:1::2" "2001:db8::1:0:0:2" "2001:db8:0:1:2:3:4:5"
   "::ffff:127.0.0.1"]
  (freeze [(socket.ipv6-string [0 0 0 0 0 0 0 1])
           (socket.ipv6-string [0 0 0 0 0 0 0 0])
           (socket.ipv6-string [8193 3512 0 0 0 0 0 1])
           (socket.ipv6-string [65152 0 0 0 0 0 0 0])
           (socket.ipv6-string [8193 3512 0 1 0 0 0 2])
           (socket.ipv6-string [8193 3512 0 0 1 0 0 2])
           (socket.ipv6-string [8193 3512 0 1 2 3 4 5])
           (socket.ipv6-string [0 0 0 0 0 65535 32512 1])]))

(trap-error
  (let S6 (socket.udp-bind "::1" 0)
       C6 (socket.udp-bind "::1" 0)
       P6 (socket.port S6)
       A6 (socket.udp-resolve C6 "::1" P6)
    (do
      (socket-test.check "udp ipv6 round-trip" ["::1" P6 "v6" "::1" (socket.port C6)]
        (freeze (do (socket.send-to C6 A6 "v6")
                    (let Got (socket.recv-from-string S6 64)
                      [(socket.address-host A6) (socket.address-port A6)
                       (fst Got) (socket.address-host (snd Got)) (socket.address-port (snd Got))]))))
      (socket-test.check "an ipv6 zone is kept" "fe80::1%1"
        (freeze (socket.address-host (socket.udp-resolve C6 "fe80::1%1" 9))))
      (socket.close C6)
      (socket.close S6)))
  (/. E (output "skipped UDP over IPv6: ~A~%" (error-to-string E))))

(define socket-test.recv-from-forever
  [U Out] -> (do (channel.send Out ready) (socket.recv-from U 64)))

(let U (socket.udp-bind "127.0.0.1" 0)
     R (channel.new 1)
     I (isolate.spawn socket-test.recv-from-forever [U (channel.sender R)])
     M (isolate.monitor I)
     _ (channel.receive R)
     _ (isolate.kill I)
     Ready (channel.wait-any [M] 5000)
  (do (socket-test.check "a kill reaches an isolate waiting in recv-from" [down killed]
        (freeze (if (= Ready [timeout]) Ready (let Down (channel.receive M) [(hd Down) (hd (tl (tl Down)))]))))
      (socket.close U)))

(tc +)

(define socket-test.typed-udp
  {--> string}
  -> (let S (socket.udp-bind "127.0.0.1" 0)
          C (socket.udp-bind "127.0.0.1" 0)
          Address (socket.udp-resolve C "127.0.0.1" (socket.port S))
          _ (socket.send-to C Address "typed")
          Got (socket.recv-from-string S 64)
          Host (socket.address-host (snd Got))
          _ (socket.close C)
          _ (socket.close S)
       (if (and (socket.address? (snd Got)) (= Host "127.0.0.1"))
           (fst Got)
           "bad")))

(tc -)

(socket-test.check "typed udp" "typed" (freeze (socket-test.typed-udp)))

\\ ---------------------------------------------------------------------------
\\ Waits on several sockets.

(let U1 (socket.udp-bind "127.0.0.1" 0)
     U2 (socket.udp-bind "127.0.0.1" 0)
     Sender (socket.udp-bind "127.0.0.1" 0)
     A1 (socket.udp-resolve Sender "127.0.0.1" (socket.port U1))
     A2 (socket.udp-resolve Sender "127.0.0.1" (socket.port U2))
     R (socket.readable-event)
     W (socket.writable-event)
  (do
    (socket-test.check "poll-many empty" [[] []]
      (freeze [(socket.poll-many [] 0) (socket.poll-many [] 20)]))
    (socket-test.check "poll-many idle timeout" []
      (freeze (socket.poll-many [[U1 R] [U2 R]] 20)))
    (socket-test.check "poll-many second readable" [U2 true]
      (freeze (do (socket.send-to Sender A2 "two")
                  (let Ready (socket.poll-many [[U1 R] [U2 R]] 2000)
                       First (hd Ready)
                    [(hd First) (> (shen-jit.bit-and (hd (tl First)) R) 0)]))))
    (socket-test.check "poll-many both readable in order" [U1 U2]
      (freeze (do (socket.send-to Sender A1 "one")
                  (socket.readable? U1 2000)
                  (let Ready (socket.poll-many [[U1 R] [U2 R]] 2000)
                    (map (fn hd) Ready)))))
    (socket-test.check "poll-many writable" true
      (freeze (let Ready (socket.poll-many [[U1 W]] 2000)
                (and (= (length Ready) 1)
                     (= (hd (hd Ready)) U1)
                     (> (shen-jit.bit-and (hd (tl (hd Ready))) W) 0)))))
    (socket-test.raises "poll-many negative wait" "socket: a wait must be"
      (freeze (socket.poll-many [[U1 R]] -1)))
    (socket-test.raises "poll-many fractional wait" "socket: a wait must be"
      (freeze (socket.poll-many [[U1 R]] 1.5)))
    (socket-test.raises "poll-many malformed entry" "socket: poll entries must be"
      (freeze (socket.poll-many [[U1]] 0)))
    (socket-test.raises "poll-many events past 16 bits" "socket: poll entries must be"
      (freeze (socket.poll-many [[U1 65536]] 0)))
    (socket.close Sender)
    (socket.close U2)
    \\ No descriptor has U2's number now, as nothing has opened one since.
    (if (socket.windows?)
        (socket-test.raises "WSAPoll refuses a list with no open socket" "socket: poll"
          (freeze (socket.poll-many [[U2 R]] 100)))
        (socket-test.check "poll-many closed socket reports invalid-event" true
          (freeze (let Ready (socket.poll-many [[U2 R]] 100)
                    (and (= (length Ready) 1)
                         (> (shen-jit.bit-and (hd (tl (hd Ready))) (socket.invalid-event)) 0))))))
    (socket.close U1)))

(define socket-test.poll-many-forever
  [U Out] -> (do (channel.send Out ready) (socket.poll-many [[U (socket.readable-event)]] 5000)))

(let U (socket.udp-bind "127.0.0.1" 0)
     R (channel.new 1)
     I (isolate.spawn socket-test.poll-many-forever [U (channel.sender R)])
     M (isolate.monitor I)
     _ (channel.receive R)
     _ (isolate.kill I)
     Ready (channel.wait-any [M] 5000)
  (do (socket-test.check "a kill reaches an isolate waiting in poll-many" [down killed]
        (freeze (if (= Ready [timeout]) Ready (let Down (channel.receive M) [(hd Down) (hd (tl (tl Down)))]))))
      (socket.close U)))

\\ An accept that failed for a client gone before it, and not one out of descriptors or one that
\\ would wait.
(socket-test.check "a client gone before its accept" [true true false false]
  (freeze (map (/. E (socket.peer-gone? E))
               [(socket.by-os 103 53 10053) (socket.by-os 104 54 10054)
                (socket.by-os 24 24 10024) (socket.by-os 11 35 10035)])))

\\ What the system reports is at least what was asked, as Linux reports twice what it takes.
(socket-test.check "a receive buffer" true
  (freeze (let S (socket.udp-bind "127.0.0.1" 0)
               N (socket.receive-buffer S 65536)
            (do (socket.close S) (>= N 65536)))))
(socket-test.raises "a receive buffer of no size" "socket: a buffer size"
  (freeze (socket.receive-buffer 0 -1)))

(tc +)

(define socket-test.typed-poll
  {--> number}
  -> (let S (socket.udp-bind "127.0.0.1" 0)
          Ready (socket.poll-many [[S (socket.writable-event)]] 2000)
          _ (socket.close S)
       (length Ready)))

(define socket-test.typed-gone
  {number --> boolean}
  Errno -> (socket.peer-gone? Errno))

(define socket-test.typed-buffer
  {--> boolean}
  -> (let S (socket.udp-bind "127.0.0.1" 0)
          N (socket.receive-buffer S 65536)
          _ (socket.close S)
       (>= N 65536)))

(tc -)

(socket-test.check "typed poll-many" 1 (freeze (socket-test.typed-poll)))
(socket-test.check "typed peer-gone?" false (freeze (socket-test.typed-gone 0)))
(socket-test.check "typed receive-buffer" true (freeze (socket-test.typed-buffer)))

(output "~A passed, ~A failed~%" (value socket-test.*passed*) (value socket-test.*failed*))
