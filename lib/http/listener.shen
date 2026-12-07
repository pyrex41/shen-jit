\\ An HTTP listener that serves each connection in an isolate of its own, at most max-connections at
\\ once, supervised in the caller of http.run until it is stopped. Module http/listener.

(shen.x.namespace http
  (use result)
  (import result ok err)
  (use buffer)
  (use clock)
  (use deadline)
  (use grammar)
  (use io)
  (use shen-jit)
  (use socket)
  (import struct defstruct)
  (externals [accept cancelling draining listening max-connections pending serve shutdown-grace
    stopped timeout])
  (shadow port run stop)
  (export current-server handler listen listener-option option port request response run server
    state stats stop wait-result)

(define listener-options
  Options -> (listener-config Options 16 1000 [] []))

(define listener-config
  [] Cap Grace Request _ ->
    (do (server-options Request) [Cap Grace Request])
  [[Name Value] | Rest] Cap Grace Request Seen ->
    (let _ (if (element? Name Seen) (error "http: duplicate listener option") true)
         N (buffer.index Value)
      (cases (= Name max-connections)
               (if (and (> N 0) (<= N 1024))
                   (listener-config Rest N Grace Request [Name | Seen])
                   (error "http: max-connections must be 1..1024"))
             (= Name shutdown-grace)
               (if (<= N 600000)
                   (listener-config Rest Cap N Request [Name | Seen])
                   (error "http: shutdown-grace must be 0..600000 ms"))
             true (listener-config Rest Cap Grace [[Name N] | Request] [Name | Seen])))
  _ _ _ _ _ -> (error "http: listener options must be [Name Number] pairs"))

\\ A handler runs in its connection's isolate, which inherits no globals, so it goes by name: F,
\\ called with the request, or [F | Args], called with Args and then the request, which are copied
\\ to each connection.
(define handler-check
  F -> (handler-arity F 0) where (symbol? F)
  [F | Args] -> (handler-arity F (length Args)) where (symbol? F)
  _ -> (error "http: a handler is a function's name, or a list of one and the arguments it takes before the request"))

(define handler-arity
  F N -> (let A (arity F)
           (if (or (= A -1) (= A (+ N 1)))
               true
               (error "http: ~A takes ~A arguments, not ~A and the request" F A N))))

\\ The server: its image guard, port, listening socket, handler and options, the channel its
\\ connections tell it on, and what running it has done so far, which only http.run changes. A
\\ handler's copy (http.current-server) has the port and that channel's send endpoint alone.
(define show-server
  S -> (make-string "#<http server port ~A ~A>" (server.port S) (server.phase S)))

(defstruct server
  (printer show-server)
  guard
  port
  token
  handler
  options
  (mutable events)
  (mutable control)
  (mutable stopping)
  (mutable phase)
  (mutable connections)
  (mutable accepted)
  (mutable completed)
  (mutable failed)
  (mutable cancelled)
  (mutable peak)
  (mutable accept-errors)
  (mutable error)
  (mutable grace)
  (mutable result))

(define listen
  Host Port Handler Options ->
    (let Config (listener-options Options)
         _ (handler-check Handler)
         _ (clock.monotonic)
         _ (grammar.finish)
         L (socket.listen Host Port)
      (socket.closing-on-error L (freeze (listener-start L Handler Config)))))

(define listener-start
  L Handler Config -> (new-server (shen-jit.bytes->pointer (shen-jit.u32! (shen-jit.bytes 8) 0 1) 0 server)
                                  (socket.port L) (io.socket-token L) (shen-jit.target Handler) Config []))

\\ What a handler gets as its server, in its connection's isolate: its port, and a way to stop it.
(define handler-copy
  Port Control -> (new-server [] Port [] [] [] Control))

(define new-server
  Guard Port Token Handler Options Control ->
    (:server
      guard <- Guard
      port <- Port
      token <- Token
      handler <- Handler
      options <- Options
      events <- []
      control <- Control
      stopping <- false
      phase <- listening
      connections <- []
      accepted <- 0
      completed <- 0
      failed <- 0
      cancelled <- 0
      peak <- 0
      accept-errors <- 0
      error <- []
      grace <- []
      result <- []))

(define listener-check
  S ->
    (let _ (if (server? S) true (error "http: not a server"))
         Guard (server.guard S)
         _ (if (and (not (empty? Guard)) (= (shen-jit.pointer-address Guard) 0))
               (error "http: saved servers must be recreated") true)
      S))

(define owner-check
  S -> (if (empty? (server.guard (listener-check S)))
           (error "http: a handler's server gives only its port, and stops")
           S))

(define cap
  S -> (hd (server.options S)))

(define grace-ms
  S -> (hd (tl (server.options S))))

(define request-options
  S -> (hd (tl (tl (server.options S)))))

(define port
  S -> (server.port (listener-check S)))

\\ In the caller of http.run, stop marks the server, which run sees; a handler's copy tells it once,
\\ unless it has finished.
(define stop
  S -> (let _ (listener-check S)
         (if (server.stopping S)
             true
             (do (server.stopping-> S true)
                 (if (empty? (server.guard S)) (tell (server.control S) halt) true)
                 true))))

(define tell
  Control Message ->
    (trap-error (channel.send Control Message)
      (/. X (if (= (error-to-string X) "channel closed") true (simple-error (error-to-string X))))))

(define current-server
  -> (trap-error (value *serving*) (/. X (error "http: no handler runs here"))))

(define state
  S -> (server.phase (owner-check S)))

(define stats
  S ->
    (let _ (owner-check S)
      [(length (server.connections S)) (server.accepted S) (server.completed S) (server.failed S)
       (server.cancelled S) (server.peak S) (server.accept-errors S)]))

\\ Serves until stopped, by http.stop before it or from a handler, or until the listener fails,
\\ then closes the listener, waits for the connections, at most shutdown-grace, kills those left
\\ and gives the result. Each turn waits at most 50 ms, on the listener while there is room for a
\\ connection, and otherwise for one to end or to tell, so that Ctrl-C reaches a REPL that runs it,
\\ which kills the connections it started and leaves the server listening: running it again serves.
\\ After accept fails for want of descriptors or memory, the turn waits 100 ms for the same.
(define run
  S -> (let _ (owner-check S)
            Result (server.result S)
         (cases (not (empty? Result)) Result
                (and (server.stopping S) (empty? (server.events S))) (finish S)
                true (do (if (empty? (server.events S)) (open-events S) true)
                         (supervisor S)))))

\\ Each connection tells at most once that it failed and once that a handler stopped the server,
\\ and the supervisor takes all that is waiting at every turn.
(define open-events
  S -> (let R (channel.new (+ 2 (* 2 (cap S))))
         (do (server.events-> S R) (server.control-> S (channel.sender R)))))

(define supervisor
  S -> (trap-error (supervise S)
         (/. X (do (note-error S (io.error serve "HTTP listener" (error-to-string X)))
                   (close-listener S)
                   (kill-all S)
                   (supervise S)))))

(define supervise
  S -> (do (reap S)
           (if (and (= (server.phase S) listening)
                    (or (server.stopping S) (not (empty? (server.error S)))))
               (begin-stop S)
               true)
           (cond ((= (server.phase S) listening)
                   (do (if (< (length (server.connections S)) (cap S))
                           (if (socket.readable? (io.socket-id (server.token S)) 50) (admit S) true)
                           (await S 50))
                       (supervise S)))
                 ((empty? (server.connections S)) (finish S))
                 ((and (= (server.phase S) draining) (deadline.expired? (server.grace S)))
                   (do (kill-all S) (supervise S)))
                 (true (do (await S 50) (supervise S))))))

(define await
  S Ms -> (channel.wait-any [(server.events S) | (map (/. C (hd (tl C))) (server.connections S))] Ms))

(define ready?
  R -> (not (= (channel.wait-any [R] 0) [timeout])))

\\ A connection is [Isolate Monitor Stop]: closing Stop, a send endpoint, tells it to stop.
(define reap
  S -> (do (server.connections-> S (reap-ended S (server.connections S) []))
           (take-events S)))

(define reap-ended
  _ [] Live -> (reverse Live)
  S [[P M Stop] | Rest] Live ->
    (if (ready? M)
        (do (channel.close M)
            (server.completed-> S (+ 1 (server.completed S)))
            (reap-ended S Rest Live))
        (reap-ended S Rest [[P M Stop] | Live])))

\\ After the ends: a connection tells before it ends.
(define take-events
  S -> (if (ready? (server.events S))
           (do (take-event S (channel.receive (server.events S))) (take-events S))
           true))

(define take-event
  S halt -> (server.stopping-> S true)
  S failed -> (server.failed-> S (+ 1 (server.failed S))))

\\ A failed accept stops the server only when the listener itself is broken. A peer that went away
\\ before it was accepted, or before it was set up, as macOS says with EINVAL from SO_NOSIGPIPE,
\\ fails alone, and the next is taken at once: set-up has closed it. When accept fails otherwise,
\\ out of descriptors or memory, which takes a while to change, the next try waits 100 ms, or until
\\ a connection ends and frees what it held. Each failure is counted.
(define admit
  S ->
    (let Peer (socket.c-accept (io.socket-id (server.token S)) [] [])
         Code (if (< Peer 0) (io.socket-code) 0)
      (cond ((>= Peer 0) (admit-peer S (trap-error (socket.set-up Peer) (/. E -1))))
            ((io.socket-again? Code) true)
            ((listener-broken? Code) (note-error S (io.socket-error accept "HTTP listener" Code)))
            (true (do (accept-failed S) (if (socket.peer-gone? Code) true (await S 100)))))))

(define admit-peer
  S Peer -> (if (< Peer 0) (accept-failed S) (launch S Peer)))

(define accept-failed
  S -> (server.accept-errors-> S (+ 1 (server.accept-errors S))))

\\ EBADF, EFAULT, EINVAL and ENOTSOCK: the descriptor is not a listening socket, which no wait mends.
(define listener-broken?
  Code -> (element? Code (socket.by-os [9 14 22 88] [9 14 22 38] [10009 10014 10022 10038])))

\\ The connection's isolate owns the socket and its stop channel from its start, and the supervisor
\\ never touches the socket. Until then a failure closes both; after, it kills the isolate, which
\\ closes them as it ends, as a connection that is not listed could not be stopped.
(define launch
  S Peer ->
    (let Stop (socket.closing-on-error Peer (freeze (channel.new 1)))
         P (shen-jit.on-error
             (freeze (socket.closing-on-error Peer
                       (freeze (isolate.spawn connection-isolate
                                 [Peer (server.handler S) (request-options S) (server.port S) (server.control S)
                                  (channel.give Stop)]))))
             (freeze (trap-error (channel.close Stop) (/. E skip))))
      (shen-jit.on-error (freeze (listed S P Stop)) (freeze (isolate.kill P)))))

(define listed
  S P Stop -> (let Sender (channel.sender Stop)
                   M (isolate.monitor P)
                   Cs (shen-jit.on-error (freeze [[P M Sender] | (server.connections S)])
                                         (freeze (trap-error (channel.close M) (/. E skip))))
                   _ (server.connections-> S Cs)
                   _ (server.accepted-> S (+ 1 (server.accepted S)))
                (if (> (length Cs) (server.peak S)) (server.peak-> S (length Cs)) true)))

\\ A connection's requests, under its limits and deadlines, until it ends; once the server stops,
\\ it closes after its active response is written. A failure ends it and is counted, not raised.
\\ The connection is set up inside the endpoint, which closes the socket however it ends; io.socket
\\ closes it if the endpoint cannot be made.
(define connection-isolate
  [Peer Handler Options Port Control Stop] ->
    (let Result (trap-error
                  (io.with-endpoint (io.socket Peer "HTTP peer")
                    (/. E (do (set *serving* (handler-copy Port Control))
                              (serve-controlled E (/. Q (shen-jit.call-target Handler Q)) Options
                                (freeze (ready? Stop))))))
                  (/. X (:err (io.error serve "HTTP connection" (error-to-string X)))))
      (if (result.err? Result) (tell Control failed) true)))

(define begin-stop
  S -> (do (close-listener S)
           (server.grace-> S (clock.deadline (grace-ms S)))
           (server.phase-> S draining)
           (map (/. C (channel.close (hd (tl (tl C))))) (server.connections S))))

(define kill-all
  S -> (let Cs (server.connections S)
         (do (map (/. C (isolate.kill (hd C))) Cs)
             (server.cancelled-> S (+ (server.cancelled S) (length Cs)))
             (server.phase-> S cancelling))))

(define note-error
  S Error ->
    (let Previous (server.error S)
      (server.error-> S (if (empty? Previous) Error (io.secondary Previous Error)))))

(define close-listener
  S ->
    (let Token (server.token S)
      (if (= (shen-jit.pointer-address Token) 0)
          true
          (listener-closed S (io.socket-close Token "HTTP listener")))))

(define listener-closed
  _ (:ok []) -> true
  S (:err Error) -> (do (note-error S Error) true))

\\ A server stopped before it ever ran has no connections or events, and closes its listener before
\\ allocating anything, so that a rollback that runs it under memory pressure still closes it.
(define finish
  S ->
    (let _ (close-listener S)
         _ (if (empty? (server.events S)) true (do (take-events S) (channel.close (server.events S))))
         _ (server.phase-> S stopped)
         Error (server.error S)
         Result (if (empty? Error) (:ok []) (:err Error))
         _ (server.result-> S Result)
      Result))

(datatype http.listener.t
  N : number;
  _________________________________
  [max-connections N] : listener-option;

  N : number;
  _________________________________
  [shutdown-grace N] : listener-option;

  Option : option;
  _________________________________
  Option : (- listener-option);

  if (and (symbol? F) (= (arity F) 1))
  (fn F) : (request --> response);
  _________________________________________________
  F : (- handler);

  if (and (symbol? F) (= (arity F) 2))
  (fn F) : (A --> request --> response); State : A;
  _________________________________________________
  [F State] : (- handler);)

(declare listen
  [string --> [number --> [handler --> [[list listener-option] --> server]]]])
(declare port [server --> number])
(declare stop [server --> boolean])
(declare current-server [--> server])
(declare state [server --> symbol])
(declare stats [server --> [list number]])
(declare run [server --> [result.t [io.error * result.empty]]])

)
