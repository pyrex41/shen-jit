\\ TCP and UDP sockets, over the FFI and with no C of their own. It stays out of the image until
\\ asked for; load its module before the code using it:
\\
\\   shen-jit eval -m socket -l program.shen
\\
\\ (let S (socket.connect "example.com" 80)
\\   (do (socket.send S "GET / HTTP/1.0c#13;c#10;c#13;c#10;")
\\       (output "~A~%" (socket.recv-string S 4096))
\\       (socket.close S)))
\\
\\ socket.connect         (socket.connect Host Port), trying each address the name has
\\ socket.listen          (socket.listen Host Port), with port 0 for any free one
\\ socket.port            the port a socket is bound to
\\ socket.accept          (socket.accept Listener) waits for a client, and gives its socket
\\ socket.peer-gone?      (socket.peer-gone? Errno), whether an accept failed for a client that went
\\                        away first, which a loop of its own over socket.c-accept goes past at once
\\ socket.send            (socket.send S Data) sends all of a string or byte buffer
\\ socket.recv            (socket.recv S N) waits for data, and gives a buffer of at most N bytes;
\\                        an empty one means the other end has finished (on TCP)
\\ socket.recv-into       (socket.recv-into S Buffer) fills what it can, and gives how much
\\ socket.recv-string     (socket.recv-string S N), as a string
\\ socket.udp-bind        (socket.udp-bind Host Port), a UDP socket, with port 0 for any free one
\\ socket.udp-connect     (socket.udp-connect Host Port), a UDP socket that sends to and receives
\\                        only from that address
\\ socket.udp-resolve     (socket.udp-resolve S Host Port), an address of S's family to send to
\\ socket.address?        whether a value is such an address
\\ socket.address-host    (socket.address-host Address), as text, empty for a peer with none
\\ socket.address-port    (socket.address-port Address)
\\ socket.send-to         (socket.send-to S Address Data) sends a string or byte buffer as one
\\                        datagram, which may be empty
\\ socket.recv-from       (socket.recv-from S N) waits for a datagram, and gives (@p Buffer Peer),
\\                        the first N bytes of it, at least 1; the rest of a longer one is lost
\\ socket.recv-from-into  (socket.recv-from-into S Buffer) gives (@p Count Peer)
\\ socket.recv-from-string (socket.recv-from-string S N) gives (@p String Peer)
\\ socket.readable?       (socket.readable? S Milliseconds), waiting that long at most
\\ socket.poll-many       (socket.poll-many [[S Events] ...] Milliseconds) waits on several, and
\\                        gives [[S Events] ...] for those ready, in the same order
\\ socket.shutdown        tells the other end that nothing more will be sent
\\ socket.no-delay        sends small writes at once
\\ socket.receive-buffer  (socket.receive-buffer S Bytes) lets the system hold that many bytes for S
\\                        unread, and gives the size it then reports
\\ socket.unacknowledged  (socket.unacknowledged S), how many bytes sent on S the other end has not
\\                        acknowledged, or [] where the system does not say, as on Windows
\\ socket.reset           closes a connection at once with a reset, dropping what is unsent
\\ socket.close           (socket.close S)
\\
\\ A socket is an integer. Errors raise, with the system's message or, on Windows, its number.
\\
\\ Sockets never block in C: a call that would have to wait waits in Shen, in poll slices of
\\ 100 ms, between which a kill reaches the isolate and a Ctrl-C at the REPL ends the wait. A send
\\ to a closed connection raises instead of ending the process.
\\
\\ C differs by system in numbers and in a few names, which socket.by-os and the definitions
\\ below hold, for Linux, macOS and Windows. Functions are found at their first call, so a system
\\ declares what it never calls without harm. Results are int32 even for a byte count: Windows
\\ returns an int, and more than a chunk at a time is never asked for.

(shen.x.namespace socket
  (use shen-jit)
  (externals [addrinfo blocking bool bytes define-foreign int32 int64 pointer skip sockaddr
    uint32 varargs void])
  (shadow close fail min port type)
  (export accept address address-host address-port address? by-os c-accept c-close c-poll c-recv
    c-send c-shutdown c-strerror close closing-on-error connect error-event hangup-event
    invalid-event lib listen no-delay peer-gone? poll-many pollfd port readable-event readable?
    receive-buffer recv
    recv-from recv-from-into recv-from-string recv-into recv-string reset send send-flags send-to
    set-up shutdown type udp-bind udp-connect udp-resolve unacknowledged windows? writable-event)

(shen-jit.library lib ["libc.so.6" "libSystem.dylib" "ws2_32.dll"])

(define windows?
  -> (= (value *os*) "Windows"))

(define by-os
  Linux MacOS Windows -> (let Os (value *os*)
                           (cases (= Os "Linux") Linux
                                  (= Os "macOS") MacOS
                                  (= Os "Windows") Windows
                                  true (error "socket: not written for ~A" Os))))

\\ A socket is a descriptor, or on Windows a SOCKET, whose invalid value is all ones.
(define type
  -> (if (windows?) int64 int32))

(define-foreign c-startup lib "WSAStartup" (int32 bytes) --> int32)
(define-foreign c-getaddrinfo lib "getaddrinfo" (string string bytes bytes) --> int32 blocking)
(define-foreign c-freeaddrinfo lib "freeaddrinfo" (pointer) --> void)
(define-foreign c-socket-plain lib "socket" (int32 int32 int32) --> (type))
(define-foreign c-wsocket lib "WSASocketW"
  (int32 int32 int32 pointer uint32 uint32) --> int64)
(define-foreign c-close lib (if (windows?) "closesocket" "close") ((type)) --> int32)
(define-foreign c-connect lib "connect" ((type) bytes int32) --> int32)
(define-foreign c-bind lib "bind" ((type) bytes int32) --> int32)
(define-foreign c-listen lib "listen" ((type) int32) --> int32)
(define-foreign c-accept-plain lib "accept" ((type) pointer pointer) --> (type))
(define-foreign c-accept4 lib "accept4" (int32 pointer pointer int32) --> int32)
(define-foreign c-send lib "send" ((type) bytes int64 int32) --> int32)
(define-foreign c-recv lib "recv" ((type) bytes int64 int32) --> int32)
(define-foreign c-sendto lib "sendto" ((type) bytes int64 int32 bytes int32) --> int32)
(define-foreign c-recvfrom lib "recvfrom" ((type) bytes int64 int32 bytes bytes) --> int32)
(define-foreign c-shutdown lib "shutdown" ((type) int32) --> int32)
(define-foreign c-getsockname lib "getsockname" ((type) bytes bytes) --> int32)
(define-foreign c-getpeername lib "getpeername" ((type) bytes bytes) --> int32)
(define-foreign c-getsockopt lib "getsockopt" ((type) int32 int32 bytes bytes) --> int32)
(define-foreign c-setsockopt lib "setsockopt" ((type) int32 int32 bytes int32) --> int32)
(define-foreign c-fcntl lib "fcntl" (int32 int32 int32) --> int32 (varargs 2))
(define-foreign c-ioctlsocket lib "ioctlsocket" (int64 int32 bytes) --> int32)
(define-foreign c-ioctl lib "ioctl" (int32 int64 bytes) --> int32 (varargs 2))
(define-foreign c-poll lib (if (windows?) "WSAPoll" "poll") (bytes int64 int32) --> int32 blocking)
(define-foreign c-strerror lib "strerror" (int32) --> string)

(shen-jit.library handles ["kernel32.dll"])
(define-foreign c-inheritance handles "SetHandleInformation" (int64 uint32 uint32) --> bool)

\\ Linux creates sockets close-on-exec atomically. Windows uses WSA_FLAG_NO_HANDLE_INHERIT.
(define c-socket
  Family Type Protocol ->
    (if (windows?)
        (c-wsocket Family Type Protocol [] 0 128)
        (c-socket-plain Family (+ Type (if (= (value *os*) "Linux") 524288 0)) Protocol)))

(define c-accept
  S Address Length ->
    (if (= (value *os*) "Linux")
        (c-accept4 S Address Length 524288)
        (c-accept-plain S Address Length)))

(define no-inherit
  S ->
    (if (windows?)
        (if (c-inheritance S 1 0) S (fail "SetHandleInformation"))
        (if (< (c-fcntl S 2 1) 0) (fail "fcntl close-on-exec") S)))

\\ ---------------------------------------------------------------------------
\\ Errors.

(define fail
  What -> (raise What (shen-jit.errno)))

\\ Windows has no strerror for its socket errors.
(define raise
  What Code -> (if (windows?)
                   (error "socket: ~A: error ~A" What Code)
                   (error "socket: ~A: ~A" What (c-strerror Code))))

\\ EAGAIN, and EINTR, which only means to try again.
(define again?
  -> (let Code (shen-jit.errno)
       (or (= Code (by-os 11 35 10035)) (= Code (by-os 4 4 10004)))))

\\ EINPROGRESS: Windows says it as it says EAGAIN.
(define in-progress?
  -> (= (shen-jit.errno) (by-os 115 36 10035)))

\\ Runs a frozen expression, closing S if it raises.
(define closing-on-error
  S F -> (shen-jit.on-error F (freeze (c-close S))))

\\ ---------------------------------------------------------------------------
\\ Waiting.

(define readable-event
  -> (by-os 1 1 256))

(define writable-event
  -> (by-os 4 4 16))

(define error-event
  -> (by-os 8 8 1))

(define hangup-event
  -> (by-os 16 16 2))

(define invalid-event
  -> (by-os 32 32 4))

\\ struct pollfd, of 8 bytes, or on Windows WSAPOLLFD, of 16, whose descriptor is 8 bytes.
(define pollfd-stride
  -> (if (windows?) 16 8))

(define pollfd-put
  B At S Event -> (if (windows?)
                      (do (shen-jit.u32! B At (shen-jit.bit-and S 4294967295))
                          (shen-jit.u32! B (+ At 4) (shen-jit.shift-right S 32))
                          (shen-jit.u16! B (+ At 8) Event)
                          (shen-jit.u16! B (+ At 10) 0))
                      (do (shen-jit.u32! B At S)
                          (shen-jit.u16! B (+ At 4) Event)
                          (shen-jit.u16! B (+ At 6) 0))))

(define pollfd-revents
  B At -> (shen-jit.u16 B (+ At (if (windows?) 10 6))))

(define pollfd
  S Event -> (let B (shen-jit.bytes 16)
               (do (pollfd-put B 0 S Event) B)))

\\ Whether S is ready within Milliseconds. An error on it counts as ready, for the next call to
\\ report. A signal ends the wait early, which is how a Ctrl-C gets through.
(define poll
  S Event Milliseconds -> (let Ready (c-poll (pollfd S Event) 1 Milliseconds)
                            (cases (> Ready 0) true
                                   (= Ready 0) false
                                   (again?) false
                                   true (fail "poll"))))

\\ Code runs between the slices, which is where an interrupt is noticed, and a kill raised.
(define wait
  S Event -> (do (isolate.check-kill) (if (poll S Event 100) true (wait S Event))))

(define wait-for
  S Event Left -> (let Slice (min 100 Left)
                       _ (isolate.check-kill)
                    (cases (poll S Event Slice) true
                           (<= Left Slice) false
                           true (wait-for S Event (- Left Slice)))))

\\ A wait that poll would take as forever, or one it cannot take, is refused before polling.
(define readable?
  S Milliseconds -> (if (whole? Milliseconds)
                        (wait-for S (readable-event) Milliseconds)
                        (error "socket: a wait must be a whole number of milliseconds, 0 or more")))

\\ Each [S Events] in Entries polled together, at most Milliseconds, and [S Events] for those that
\\ are ready, in the same order. A list with none gives [] at once, as WSAPoll refuses one. A
\\ number that no descriptor has is ready with invalid-event, but WSAPoll refuses a list in which
\\ no socket is open.
(define poll-many
  Entries Milliseconds ->
    (cases (not (whole? Milliseconds))
             (error "socket: a wait must be a whole number of milliseconds, 0 or more")
           (empty? Entries) []
           true (let N (length Entries)
                     B (shen-jit.bytes (* N (pollfd-stride)))
                     _ (pollfd-fill B 0 Entries)
                  (poll-many-loop B N Entries Milliseconds))))

\\ Events are a short in pollfd.
(define pollfd-fill
  _ _ [] -> true
  B At [[S Events] | Rest] ->
    (if (and (whole? S) (whole? Events) (< Events 65536))
        (do (pollfd-put B At S Events)
            (pollfd-fill B (+ At (pollfd-stride)) Rest))
        (error "socket: poll entries must be [Socket Events] pairs"))
  _ _ _ -> (error "socket: poll entries must be [Socket Events] pairs"))

(define pollfd-ready
  _ _ [] -> []
  B At [[S _] | Rest] ->
    (let Revents (pollfd-revents B At)
         Tail (pollfd-ready B (+ At (pollfd-stride)) Rest)
      (if (= Revents 0) Tail [[S Revents] | Tail])))

(define poll-many-loop
  B N Entries Left ->
    (let Slice (min 100 Left)
         _ (isolate.check-kill)
         Ready (c-poll B N Slice)
      (cases (> Ready 0) (pollfd-ready B 0 Entries)
             (= Ready 0) (if (<= Left Slice) [] (poll-many-loop B N Entries (- Left Slice)))
             (again?) (if (<= Left Slice) [] (poll-many-loop B N Entries (- Left Slice)))
             true (fail "poll"))))

\\ A whole number, 0 or more.
(define whole?
  X -> (and (number? X) (>= X 0) (trap-error (= X (shen-jit.bit-or X 0)) (/. E false))))

(define min
  X Y -> (if (< X Y) X Y))

\\ ---------------------------------------------------------------------------
\\ Making a socket.

(define set-option
  S Level Name Value
  -> (if (< (c-setsockopt S Level Name (shen-jit.u32! (shen-jit.bytes 4) 0 Value) 4) 0)
         (fail "setsockopt")
         S))

(define non-blocking
  S -> (if (windows?)
           \\ FIONBIO, as a C long
           (if (< (c-ioctlsocket S -2147195266 (shen-jit.u32! (shen-jit.bytes 4) 0 1)) 0)
               (fail "ioctlsocket")
               S)
           \\ F_SETFL and O_NONBLOCK
           (if (< (c-fcntl S 4 (by-os 2048 4 0)) 0)
               (fail "fcntl")
               S)))

\\ Linux says this for each send instead. Windows has no SIGPIPE.
(define no-sigpipe
  S -> (if (= (value *os*) "macOS") (set-option S 65535 4130 1) S))

\\ What every socket needs, and an accepted one does not always inherit.
(define set-up
  S -> (closing-on-error S
         (freeze (no-inherit (no-sigpipe (non-blocking S))))))

(define make
  Family Type Protocol -> (let S (c-socket Family Type Protocol)
                            (if (< S 0) (fail "socket") (set-up S))))

\\ MSG_NOSIGNAL
(define send-flags
  -> (by-os 16384 0 0))

\\ ---------------------------------------------------------------------------
\\ Addresses.

\\ Winsock counts its users, so saying this again does no harm, and a saved program needs no
\\ memory of having said it in another process.
(define start
  -> (if (windows?)
         (let Rc (c-startup 514 (shen-jit.bytes 512))
           (if (= Rc 0) true (raise "WSAStartup" Rc)))
         true))

\\ Each TCP address as [Family Type Protocol Address], the last a buffer holding its sockaddr.
\\ Flags is 1 for an address to listen on.
(define addresses
  Host Port Flags -> (addresses-of Host Port Flags 0 1))

\\ The same, of a family, or any for 0, and a type, 1 for TCP and 2 for UDP. Hints and results are
\\ struct addrinfo, which Linux lays out with the address before the name, and the others after it.
(define addresses-of
  Host Port Flags Family Type
  -> (let Started (start)
          Out (shen-jit.bytes 8)
          Hints (shen-jit.u32! (shen-jit.u32! (shen-jit.u32! (shen-jit.bytes 48) 0 Flags) 4 Family)
                               8 Type)
          Rc (c-getaddrinfo Host (str Port) Hints Out)
       (if (= Rc 0)
           (let List (shen-jit.bytes->pointer Out 0 addrinfo)
                Addresses (read-addresses List)
             (do (c-freeaddrinfo List) Addresses))
           (error "socket: cannot find ~A" Host))))

(define read-addresses
  [] -> []
  P -> (let Info (shen-jit.pointer->bytes P 0 48)
            Address (shen-jit.bytes->pointer Info (by-os 24 32 32) sockaddr)
         [[(shen-jit.u32 Info 4) (shen-jit.u32 Info 8) (shen-jit.u32 Info 12)
           (shen-jit.pointer->bytes Address 0 (shen-jit.u32 Info 16))]
          | (read-addresses (shen-jit.bytes->pointer Info 40 addrinfo))]))

\\ The first address on which F works, or the last error; a kill, raised once, is passed on.
(define first-working
  F [] Last -> (simple-error Last)
  F [Address | Addresses] _
  -> (trap-error (F Address) (/. E (next-working F Addresses (error-to-string E)))))

(define next-working
  _ _ "killed" -> (simple-error "killed")
  F Addresses Message -> (first-working F Addresses Message))

\\ The sockaddr S is bound to.
(define local-address
  S -> (let Address (shen-jit.bytes 128)
            Length (shen-jit.u32! (shen-jit.bytes 4) 0 128)
         (if (< (c-getsockname S Address Length) 0)
             (fail "getsockname")
             Address)))

(define port
  S -> (sockaddr-port (local-address S)))

\\ A sockaddr's port, and its family, which macOS puts after a byte of length.
(define sockaddr-port
  B -> (+ (* 256 (shen-jit.u8 B 2)) (shen-jit.u8 B 3)))

(define sockaddr-family
  B -> (if (= (value *os*) "macOS")
           (shen-jit.u8 B 1)
           (shen-jit.u16 B 0)))

(define af-inet6
  -> (by-os 10 30 23))

\\ ---------------------------------------------------------------------------
\\ Clients.

(define connect
  Host Port -> (first-working (/. A (connect-to A)) (addresses Host Port 0)
                                     (make-string "socket: no address for ~A" Host)))

(define connect-to
  [Family Type Protocol Address]
  -> (let S (make Family Type Protocol)
       (closing-on-error S (freeze (connect-socket S Address)))))

(define connect-socket
  S Address -> (cases (= (c-connect S Address (shen-jit.bytes-length Address)) 0) S
                      (in-progress?) (finish-connecting S)
                      true (fail "connect")))

\\ The socket's own error each time round, since on old versions of Windows a failure to connect
\\ never shows in WSAPoll, and a kill, as for any wait.
(define finish-connecting
  S -> (let _ (isolate.check-kill)
            Ready (poll S (writable-event) 100)
            Error (pending-error S)
         (cases (not (= Error 0)) (raise "connect" Error)
                Ready S
                true (finish-connecting S))))

\\ SOL_SOCKET and SO_ERROR
(define pending-error
  S -> (get-option S (by-os 1 65535 65535) (by-os 4 4103 4103)))

(define get-option
  S Level Name -> (let Value (shen-jit.bytes 4)
                       Length (shen-jit.u32! (shen-jit.bytes 4) 0 4)
                    (if (< (c-getsockopt S Level Name Value Length) 0)
                        (fail "getsockopt")
                        (shen-jit.u32 Value 0))))

\\ ---------------------------------------------------------------------------
\\ Servers.

(define listen
  Host Port -> (first-working (/. A (listen-on A)) (addresses Host Port 1)
                                     (make-string "socket: no address for ~A" Host)))

(define listen-on
  [Family Type Protocol Address]
  -> (let S (make Family Type Protocol)
       (closing-on-error S (freeze (bind-and-listen S Address)))))

\\ SO_REUSEADDR lets a server restart at once. On Windows it would let another take its port.
(define bind-and-listen
  S Address -> (do (if (windows?) skip (set-option S (by-os 1 65535 0) (by-os 2 4 0) 1))
                   (cases (< (c-bind S Address (shen-jit.bytes-length Address)) 0) (fail "bind")
                          (< (c-listen S 128) 0) (fail "listen")
                          true S)))

(define accept
  Listener -> (let S (c-accept Listener [] [])
                (cases (>= S 0) (set-up S)
                       (again?) (do (wait Listener (readable-event))
                                           (accept Listener))
                       true (fail "accept"))))

\\ ECONNABORTED and ECONNRESET, with which Windows and the BSDs fail an accept for a client that
\\ went away before it was accepted. The next accept does not see it again.
(define peer-gone?
  Errno -> (element? Errno (by-os [103 104] [53 54] [10053 10054])))

\\ ---------------------------------------------------------------------------
\\ Data.

(define send
  S Data -> (send-bytes S (if (string? Data) (shen-jit.string->bytes Data) Data)))

(define send-bytes
  S B -> (let Length (shen-jit.bytes-length B)
              Chunk (shen-jit.bytes (min Length 65536))
           (do (send-from S B 0 Length Chunk) Length)))

\\ A call takes a buffer's start and not a place in it, so what is sent goes through Chunk, and
\\ what a short send leaves is copied again.
(define send-from
  _ _ Length Length _ -> true
  S B At Length Chunk -> (let N (min (- Length At) (shen-jit.bytes-length Chunk))
                              Copied (shen-jit.copy-bytes Chunk 0 B At N)
                            (send-from S B (+ At (send-some S Chunk N)) Length Chunk)))

(define send-some
  S Chunk N -> (let Sent (c-send S Chunk N (send-flags))
                 (cases (>= Sent 0) Sent
                        (again?) (do (wait S (writable-event))
                                            (send-some S Chunk N))
                        true (fail "send"))))

(define recv-into
  S Buffer -> (let Got (c-recv S Buffer (min (shen-jit.bytes-length Buffer) 1073741824) 0)
                (cases (>= Got 0) Got
                       (again?) (do (wait S (readable-event))
                                           (recv-into S Buffer))
                       true (fail "recv"))))

(define recv
  S N -> (let Buffer (shen-jit.bytes N)
              Got (recv-into S Buffer)
           (if (= Got N)
               Buffer
               (shen-jit.copy-bytes (shen-jit.bytes Got) 0 Buffer 0 Got))))

(define recv-string
  S N -> (let B (recv S N)
           (shen-jit.bytes->string B 0 (shen-jit.bytes-length B))))

\\ ---------------------------------------------------------------------------
\\ UDP.

(define udp-bind
  Host Port -> (first-working (/. A (udp-bind-on A)) (addresses-of Host Port 1 0 2)
                                     (make-string "socket: no address for ~A" Host)))

(define udp-bind-on
  [Family Type Protocol Address]
  -> (let S (make Family Type Protocol)
       (closing-on-error S (freeze (bind-only S Address)))))

(define bind-only
  S Address -> (if (< (c-bind S Address (shen-jit.bytes-length Address)) 0)
                   (fail "bind")
                   S))

(define udp-connect
  Host Port -> (first-working (/. A (connect-to A)) (addresses-of Host Port 0 0 2)
                                     (make-string "socket: no address for ~A" Host)))

\\ An address is [address Host Port Raw], Raw the sockaddr that sendto takes. One for S has S's
\\ family, as a socket of one family cannot send to the other: a name with both, as localhost often
\\ has, gives an IPv6 address first.
(define udp-resolve
  S Host Port -> (let Family (sockaddr-family (local-address S))
                      List (addresses-of Host Port 0 Family 2)
                   (decode-address (hd (tl (tl (tl (hd List))))))))

(define address?
  [address Host Port Raw] -> (and (string? Host) (number? Port) (shen-jit.bytes? Raw))
  _ -> false)

(define address-host
  [address Host _ _] -> Host
  _ -> (error "socket: expected an address"))

(define address-port
  [address _ Port _] -> Port
  _ -> (error "socket: expected an address"))

(define address-raw
  [address _ _ Raw] -> Raw
  _ -> (error "socket: expected an address"))

\\ A peer of another family, or none, as recvfrom gives for a stream, has host "" and port 0, so
\\ that what was read is not lost.
(define decode-address
  Raw -> (let Length (shen-jit.bytes-length Raw)
              Family (if (>= Length 4) (sockaddr-family Raw) -1)
           (cases (and (= Family 2) (>= Length 8))
                    [address (ipv4-string Raw 4) (sockaddr-port Raw) Raw]
                  (and (= Family (af-inet6)) (>= Length 24))
                    [address (ipv6-host Raw Length) (sockaddr-port Raw) Raw]
                  true [address "" 0 Raw])))

(define ipv4-string
  B At -> (make-string "~A.~A.~A.~A" (shen-jit.u8 B At) (shen-jit.u8 B (+ At 1))
            (shen-jit.u8 B (+ At 2)) (shen-jit.u8 B (+ At 3))))

\\ With its zone, the interface's number, which getaddrinfo reads back.
(define ipv6-host
  Raw Length -> (let Text (ipv6-string (ipv6-groups Raw 8 0))
                     Zone (if (>= Length 28) (shen-jit.u32 Raw 24) 0)
                  (if (= Zone 0) Text (make-string "~A%~A" Text Zone))))

(define ipv6-groups
  _ _ 8 -> []
  B At I -> [(+ (* 256 (shen-jit.u8 B At)) (shen-jit.u8 B (+ At 1)))
             | (ipv6-groups B (+ At 2) (+ I 1))])

\\ RFC 5952's text: the first of the longest runs of two or more zero groups as ::, and an
\\ IPv4-mapped address with its last 32 bits as IPv4 writes them.
(define ipv6-string
  [0 0 0 0 0 65535 High Low]
  -> (make-string "::ffff:~A.~A.~A.~A" (shen-jit.shift-right High 8) (shen-jit.bit-and High 255)
       (shen-jit.shift-right Low 8) (shen-jit.bit-and Low 255))
  Groups -> (let Run (best-zero-run Groups 0 0 0 0 0)
                 Start (hd Run)
                 Length (hd (tl Run))
              (cases (< Length 2) (join-colon Groups)
                     (= Length 8) "::"
                     (= Start 0) (cn "::" (join-colon (drop-n Length Groups)))
                     (= (+ Start Length) 8) (cn (join-colon (take-n Start Groups)) "::")
                     true (cn (join-colon (take-n Start Groups))
                              (cn "::" (join-colon (drop-n (+ Start Length) Groups)))))))

(define best-zero-run
  [] _ _ _ BestStart BestLength -> [BestStart BestLength]
  [0 | Rest] I RunStart RunLength BestStart BestLength
  -> (let Start (if (= RunLength 0) I RunStart)
          Length (+ RunLength 1)
       (if (> Length BestLength)
           (best-zero-run Rest (+ I 1) Start Length Start Length)
           (best-zero-run Rest (+ I 1) Start Length BestStart BestLength)))
  [_ | Rest] I _ _ BestStart BestLength -> (best-zero-run Rest (+ I 1) 0 0 BestStart BestLength))

(define join-colon
  [] -> ""
  [X] -> (hex16 X)
  [X | Rest] -> (cn (hex16 X) (cn ":" (join-colon Rest))))

(define hex16
  N -> (if (< N 16)
           (hex-digit N)
           (cn (hex16 (shen-jit.shift-right N 4)) (hex-digit (shen-jit.bit-and N 15)))))

(define hex-digit
  N -> (pos "0123456789abcdef" N))

(define take-n
  0 _ -> []
  N [X | Rest] -> [X | (take-n (- N 1) Rest)])

(define drop-n
  0 Xs -> Xs
  N [_ | Rest] -> (drop-n (- N 1) Rest))

\\ One sendto, of an empty datagram too.
(define send-to
  S Address Data
  -> (let Raw (address-raw Address)
          B (if (string? Data) (shen-jit.string->bytes Data) Data)
       (send-datagram S B (shen-jit.bytes-length B) Raw (shen-jit.bytes-length Raw))))

(define send-datagram
  S B Length Raw RawLength
  -> (let Sent (c-sendto S B Length (send-flags) Raw RawLength)
       (cases (>= Sent 0) Sent
              (again?) (do (wait S (writable-event))
                           (send-datagram S B Length Raw RawLength))
              true (fail "sendto"))))

\\ An empty datagram is one, and not an end. The buffer has a byte at least, since macOS gives 0
\\ for none without taking a datagram. A datagram longer than it is cut to fit, and the rest is
\\ lost: POSIX says nothing of it, and Windows says WSAEMSGSIZE, taken here as a full buffer.
(define recv-from-into
  S Buffer -> (let Max (min (shen-jit.bytes-length Buffer) 1073741824)
                (if (= Max 0)
                    (error "socket: receive buffer must not be empty")
                    (recv-datagram S Buffer Max (shen-jit.bytes 128) (shen-jit.bytes 4)))))

(define recv-datagram
  S Buffer Max Address Length
  -> (let _ (shen-jit.u32! Length 0 128)
          Got (c-recvfrom S Buffer Max 0 Address Length)
       (cases (>= Got 0) (received Got Address Length)
              (again?) (do (wait S (readable-event))
                           (recv-datagram S Buffer Max Address Length))
              true (recv-failed S Buffer Max Address Length (shen-jit.errno)))))

\\ Windows says WSAECONNRESET for an ICMP port unreachable that an earlier send brought back. A
\\ socket with no peer passes over it, as POSIX tells such a socket nothing, and a connected one
\\ raises, as POSIX does.
(define recv-failed
  S Buffer Max Address Length Code
  -> (cases (not (windows?)) (raise "recvfrom" Code)
            (= Code 10040) (received Max Address Length)
            (and (= Code 10054) (not (connected? S)))
              (do (isolate.check-kill)
                  (recv-datagram S Buffer Max Address Length))
            true (raise "recvfrom" Code)))

(define received
  Got Address Length -> (let N (min (shen-jit.u32 Length 0) 128)
                          (@p Got (decode-address
                                    (shen-jit.copy-bytes (shen-jit.bytes N) 0 Address 0 N)))))

(define connected?
  S -> (>= (c-getpeername S (shen-jit.bytes 128) (shen-jit.u32! (shen-jit.bytes 4) 0 128)) 0))

(define recv-from
  S N -> (if (and (whole? N) (> N 0))
             (let Buffer (shen-jit.bytes N)
                  Result (recv-from-into S Buffer)
                  Got (fst Result)
               (if (= Got N)
                   (@p Buffer (snd Result))
                   (@p (shen-jit.copy-bytes (shen-jit.bytes Got) 0 Buffer 0 Got) (snd Result))))
             (error "socket: size must be a whole number, 1 or more")))

(define recv-from-string
  S N -> (let Result (recv-from S N)
              B (fst Result)
           (@p (shen-jit.bytes->string B 0 (shen-jit.bytes-length B)) (snd Result))))

\\ ---------------------------------------------------------------------------

\\ SHUT_WR, which Windows calls SD_SEND
(define shutdown
  S -> (if (< (c-shutdown S 1) 0) (fail "shutdown") true))

\\ IPPROTO_TCP and TCP_NODELAY
(define no-delay
  S -> (do (set-option S 6 1 1) true))

\\ SOL_SOCKET and SO_RCVBUF: how many bytes the system may hold for S unread, past which UDP drops
\\ what comes and TCP holds the sender back. It gives the size the system then reports: Linux caps
\\ what it takes at net.core.rmem_max and reports twice that, for its own bookkeeping, and macOS
\\ refuses more than kern.ipc.maxsockbuf allows.
(define receive-buffer
  S Bytes -> (if (and (whole? Bytes) (< Bytes 2147483648))
                 (do (set-option S (by-os 1 65535 65535) (by-os 8 4098 4098) Bytes)
                     (get-option S (by-os 1 65535 65535) (by-os 8 4098 4098)))
                 (error "socket: a buffer size must be a whole number below 2^31")))

\\ How many bytes written to S the other end has not acknowledged, those the system has yet to send
\\ among them: from the ioctl SIOCOUTQ on Linux, write_seq less snd_una, and on macOS what the send
\\ buffer holds, SOL_SOCKET and SO_NWRITE, from which bytes go as they are acknowledged. Windows
\\ does not say.
(define unacknowledged
  S -> (let Os (value *os*)
         (cases (= Os "Linux") (let Count (shen-jit.bytes 4)
                                 (if (< (c-ioctl S 21521 Count) 0)
                                     (fail "ioctl")
                                     (shen-jit.u32 Count 0)))
                (= Os "macOS") (get-option S 65535 4132)
                true [])))

\\ SOL_SOCKET and SO_LINGER, on and with a time of 0, so that closing resets the connection and
\\ drops what is unsent. struct linger is two ints, and on Windows two u_shorts. A socket is
\\ closed even when that fails.
(define reset
  S -> (let Linger (if (windows?)
                       (shen-jit.u16! (shen-jit.bytes 4) 0 1)
                       (shen-jit.u32! (shen-jit.bytes 8) 0 1))
            Rc (c-setsockopt S (by-os 1 65535 65535) (by-os 13 128 128)
                             Linger (shen-jit.bytes-length Linger))
         (if (< Rc 0)
             (let Code (shen-jit.errno)
               (do (c-close S) (raise "setsockopt" Code)))
             (close S))))

(define close
  S -> (if (< (c-close S) 0) (fail "close") true))

\\ Types for the calls whose arguments and results have plain ones. A byte buffer has none, so
\\ typed code sends strings here, and bytes through io.socket over TCP.
(declare connect [string --> [number --> number]])
(declare listen [string --> [number --> number]])
(declare accept [number --> number])
(declare port [number --> number])
(declare close [number --> boolean])
(declare reset [number --> boolean])
(declare shutdown [number --> boolean])
(declare no-delay [number --> boolean])
(declare receive-buffer [number --> [number --> number]])
(declare readable? [number --> [number --> boolean]])
(declare peer-gone? [number --> boolean])
(declare readable-event [--> number])
(declare writable-event [--> number])
(declare error-event [--> number])
(declare hangup-event [--> number])
(declare invalid-event [--> number])
(declare poll-many [[list [list number]] --> [number --> [list [list number]]]])
(declare recv-string [number --> [fixnum --> string]])
(declare send [number --> [string --> fixnum]])
(declare udp-bind [string --> [number --> number]])
(declare udp-connect [string --> [number --> number]])
(declare udp-resolve [number --> [string --> [number --> address]]])
(declare address? [(protect A) --> boolean])
(declare address-host [address --> string])
(declare address-port [address --> number])
(declare send-to [number --> [address --> [string --> fixnum]]])
(declare recv-from-string [number --> [fixnum --> [string * address]]])

)
