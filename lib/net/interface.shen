\\ One IP ingress owner for TCP, UDP, and ICMP.
(shen.x.namespace net-interface
  (use buffer)
  (use net-ipv4)
  (use net-ipv6)
  (use net-ipv6-headers)
  (use net-fragments6)
  (use net-ndp)
  (use net-multicast)
  (use shen-jit)
  (use net-fragments)
  (use net-link)
  (use net-tcp)
  (use net-udp)
  (use net-wire => wire)
  (import struct defstruct)
  (import layout write-layout)
  (export interface interface.listener setup setup.make make make-host connect poll next-deadline
          enable-multicast enable-multicast-sized join4 join6 leave4 leave6 joined4? joined6?
          join-source4 join-source6 leave-source4 leave-source6
          enable-ipv6 enable-ipv6-sized connect6 udp-send6 no-address udp-binding udp-send udp-recv-into udp-dropped
          send-result)

\\ RFC 4443 3: the errors this host sends over IPv6, port unreachable, reassembly timed out, and the
\\ header walk's parameter problems; and RFC 792's over IPv4.
(datatype icmp-errors
  if (element? Error [port-unreachable reassembly-timeout])
  _________________________________________________________
  Error : icmp6-error;

  Error : net-ipv6-headers.parameter-problem;
  ___________________________________________
  Error : icmp6-error;

  if (element? Error [protocol-unreachable port-unreachable])
  ___________________________________________________________
  Error : icmp-error;)

\\ RFC 792, RFC 1191 and RFC 4443: the ICMP and ICMPv6 messages this host acts on, and the rest.
(datatype icmp-kinds
  if (element? Kind [echo-request fragmentation-needed packet-too-big ignored])
  ____________________________________________________________________________
  Kind : icmp-kind;)

\\ A packet for one of the host's addresses, for a group it listens to, or for an address it is still
\\ checking for duplicates.
(datatype scopes
  if (element? Scope [unicast multicast tentative])
  _________________________________________________
  Scope : scope;)

\\ Sending to IPv6 gives what UDP's sending does, or no-address when the host has no source address
\\ for the destination yet.
(datatype send-results
  _______________________
  no-address : send-result;

  Result : net-udp.send-result;
  _________________________
  Result : send-result;)

\\ The IPv6 packet being received: its N bytes from Start, the address of this host that answers for
\\ it, how it was addressed, when it came, and whether it came in fragments.
(defstruct arrival
  (mutable data : buffer.view)
  (mutable start : fixnum)
  (mutable length : fixnum)
  (mutable local : net-ipv6.address)
  (mutable scope : scope)
  (mutable now : fixnum)
  (mutable fragmented : boolean))

\\ RFC 1812 4.3.2.8 and RFC 4443 2.4 (f): the ICMP errors a family sends, apart from echo replies and
\\ discovery, are limited to 8 at once, and then one each 100 ms.
(defstruct error-budget
  (mutable at : fixnum)
  (mutable tokens : fixnum))

(defstruct ipv6-state
  (ndp : net-ndp.host)
  (arrival : arrival)
  (remote : net-ipv6.address)
  (headers : net-ipv6-headers.cursor)
  (fragments : net-fragments6.table)
  (errors : error-budget))

(defstruct interface
  (device : net-link.device)
  (ip : fixnum)
  (mutable ipv6 : (list ipv6-state))
  (mutable groups : (list net-multicast.membership))
  (fragments : net-fragments.table)
  (errors : error-budget)
  (listener : net-tcp.listener)
  (tcp-ports : (list fixnum))
  (udp-bindings : (list net-udp.inbox)))

\\ What a host reserves at setup: its TCP ports, the connection slots they share, the bytes of each
\\ connection's send buffer and of its receive buffer, 0 for eight full segments, and the records that
\\ keep TIME-WAIT apart from the slots; its UDP ports and the packets each queues; and two secret random
\\ words that key TCP's initial sequence numbers and first ephemeral port.
(defstruct setup
  (tcp-ports : (list fixnum))
  (tcp-slots : fixnum)
  (tcp-buffer : fixnum)
  (time-waits : fixnum)
  (udp-ports : (list fixnum))
  (udp-slots : fixnum)
  (key0 : fixnum)
  (key1 : fixnum))

(define full-budget
  {--> error-budget}
  -> (:error-budget at <- 0 tokens <- 8))

\\ How many errors E may send at Now, after one more for each 100 ms since it last had one more.
(define refill-errors
  {error-budget --> fixnum --> fixnum}
  E Now ->
    (let At (error-budget.at E)
         Units (fxquotient (fx- Now At) 100)
         Sum (fx+ (error-budget.tokens E) Units)
         Tokens (if (fx< Sum 8) Sum (fixnum 8))
      (do (error-budget.at-> E (fx+ At (fx* Units 100)))
          (error-budget.tokens-> E Tokens)
          Tokens)))

(define spend-error
  {error-budget --> boolean}
  E -> (do (error-budget.tokens-> E (fx- (error-budget.tokens E) 1)) true))

(define make
  {net-link.device --> fixnum --> fixnum --> fixnum --> fixnum --> fixnum --> fixnum --> interface}
  D IP TcpPort TcpSlots InitialSequence UdpPort UdpSlots ->
    (:interface
      device <- D
      ip <- IP
      ipv6 <- []
      groups <- []
      fragments <- (net-fragments.make 2 (net-link.mtu D))
      errors <- (full-budget)
      listener <- (net-tcp.make-listener D IP TcpPort TcpSlots InitialSequence)
      tcp-ports <- [TcpPort]
      udp-bindings <- [(net-udp.make-inbox D IP UdpPort UdpSlots)]))

(define check-ports
  {(list fixnum) --> boolean}
  [] -> true
  [P | Rest] -> (if (and (fx>= P 1) (fx<= P 65535) (not (element? P Rest)))
                   (check-ports Rest)
                   (error "net/interface: ports must be distinct within each transport and in 1..65535")))

(define bind-udp
  {net-link.device --> fixnum --> (list fixnum) --> fixnum --> (list net-udp.inbox)}
  _ _ [] _ -> []
  D IP [P | Rest] Slots -> [(net-udp.make-inbox D IP P Slots) | (bind-udp D IP Rest Slots)])

(define make-host
  {net-link.device --> fixnum --> setup --> interface}
  D IP S ->
    (let TcpPorts (setup.tcp-ports S)
         UdpPorts (setup.udp-ports S)
      (do (check-ports TcpPorts)
          (check-ports UdpPorts)
          (:interface
            device <- D
            ip <- IP
            ipv6 <- []
            groups <- []
            fragments <- (net-fragments.make 2 (net-link.mtu D))
            errors <- (full-budget)
            listener <- (net-tcp.make-table D IP (setup.tcp-slots S) (setup.key0 S) (setup.key1 S)
                                        (setup.tcp-buffer S) (setup.time-waits S))
            tcp-ports <- TcpPorts
            udp-bindings <- (bind-udp D IP UdpPorts (setup.udp-slots S))))))

(define enable-multicast
  {interface --> fixnum --> fixnum --> boolean}
  F Slots Seed ->
    (if (= (interface.groups F) [])
        (do (interface.groups-> F [(net-multicast.make (interface.device F) (interface.ip F) Slots Seed)])
            true)
        (error "net/interface: enable multicast once during setup")))

(define enable-multicast-sized
  {interface --> fixnum --> fixnum --> fixnum --> boolean}
  F Slots Sources Seed ->
    (if (= (interface.groups F) [])
        (do (interface.groups-> F
              [(net-multicast.make-sized (interface.device F) (interface.ip F) Slots Sources Seed)])
            true)
        (error "net/interface: enable multicast once during setup")))

(define membership-of
  {(list net-multicast.membership) --> net-multicast.membership}
  [M] -> M
  _ -> (error "net/interface: multicast is disabled"))

(define join4
  {interface --> fixnum --> boolean}
  F IP ->
    (let Groups (interface.groups F)
      (and (not (= Groups []))
           (net-multicast.join4 (membership-of Groups) IP (net-link.now (interface.device F))))))

(define join6
  {interface --> net-ipv6.address --> boolean}
  F IP ->
    (let Groups (interface.groups F)
      (and (not (= Groups [])) (not (= (interface.ipv6 F) []))
           (net-multicast.join6 (membership-of Groups) IP (net-link.now (interface.device F))))))

(define leave4
  {interface --> fixnum --> boolean}
  F IP ->
    (let Groups (interface.groups F)
      (and (not (= Groups []))
           (net-multicast.leave4 (membership-of Groups) IP (net-link.now (interface.device F))))))

(define leave6
  {interface --> net-ipv6.address --> boolean}
  F IP ->
    (let Groups (interface.groups F)
      (and (not (= Groups []))
           (net-multicast.leave6 (membership-of Groups) IP (net-link.now (interface.device F))))))

(define join-source4
  {interface --> fixnum --> fixnum --> boolean}
  F IP Source ->
    (let Groups (interface.groups F)
      (and (not (= Groups []))
           (net-multicast.join-source4 (membership-of Groups) IP Source (net-link.now (interface.device F))))))

(define join-source6
  {interface --> net-ipv6.address --> net-ipv6.address --> boolean}
  F IP Source ->
    (let Groups (interface.groups F)
      (and (not (= Groups [])) (not (= (interface.ipv6 F) []))
           (net-multicast.join-source6 (membership-of Groups) IP Source (net-link.now (interface.device F))))))

(define leave-source4
  {interface --> fixnum --> fixnum --> boolean}
  F IP Source ->
    (let Groups (interface.groups F)
      (and (not (= Groups []))
           (net-multicast.leave-source4 (membership-of Groups) IP Source (net-link.now (interface.device F))))))

(define leave-source6
  {interface --> net-ipv6.address --> net-ipv6.address --> boolean}
  F IP Source ->
    (let Groups (interface.groups F)
      (and (not (= Groups []))
           (net-multicast.leave-source6 (membership-of Groups) IP Source (net-link.now (interface.device F))))))

(define joined4?
  {interface --> fixnum --> boolean}
  F IP ->
    (let Groups (interface.groups F)
      (and (not (= Groups [])) (net-multicast.joined4? (membership-of Groups) IP))))

(define joined6?
  {interface --> net-ipv6.address --> boolean}
  F IP ->
    (let Groups (interface.groups F)
      (and (not (= Groups [])) (net-multicast.joined6? (membership-of Groups) IP))))

(define joined6-at?
  {interface --> buffer.view --> fixnum --> boolean}
  F B I ->
    (let Groups (interface.groups F)
      (and (not (= Groups [])) (net-multicast.joined6-at? (membership-of Groups) B I))))

(define multicast-from4?
  {interface --> fixnum --> fixnum --> boolean}
  F Group Source ->
    (let Groups (interface.groups F)
      (and (not (= Groups [])) (net-multicast.accepts4? (membership-of Groups) Group Source))))

(define multicast-from6?
  {interface --> buffer.view --> fixnum --> boolean}
  F B I ->
    (let Groups (interface.groups F)
      (and (not (= Groups []))
           (net-multicast.accepts6-at? (membership-of Groups) B (wire.ipv6.destination-at I) (wire.ipv6.source-at I)))))

(define connect
  {interface --> fixnum --> fixnum --> fixnum}
  F IP Port -> (net-tcp.table-connect (interface.listener F) (interface.tcp-ports F) IP Port))

(define inboxes-empty?
  {(list net-udp.inbox) --> boolean}
  [] -> true
  [Q | Rest] -> (and (not (net-udp.inbox-ready? Q)) (inboxes-empty? Rest)))

(define reserve-inboxes
  {(list net-udp.inbox) --> fixnum --> boolean}
  [] _ -> true
  [Q | Rest] Bytes ->
    (do (net-udp.reserve-inbox Q Bytes)
        (reserve-inboxes Rest Bytes)))

(define enable-ipv6-sized
  {interface --> net-ndp.host --> fixnum --> fixnum --> boolean}
  F H Slots Bytes ->
    (if (and (= (interface.ipv6 F) []) (= (interface.device F) (net-ndp.host.device H))
             (inboxes-empty? (interface.udp-bindings F)))
        (let State (:ipv6-state
                      ndp <- H
                      arrival <- (:arrival data <- (buffer.new 0) start <- 0 length <- 0
                                           local <- (net-ipv6.make-address 0 0 0 0) scope <- unicast
                                           now <- 0 fragmented <- false)
                      remote <- (net-ipv6.make-address 0 0 0 0)
                      headers <- (net-ipv6-headers.make)
                      fragments <- (net-fragments6.make Slots Bytes)
                      errors <- (full-budget))
          (do (reserve-inboxes (interface.udp-bindings F) Bytes)
              (interface.ipv6-> F [State])
              true))
        (error "net/interface: enable IPv6 once on the interface device before receiving UDP")))

(define enable-ipv6
  {interface --> net-ndp.host --> boolean}
  F H -> (enable-ipv6-sized F H 2 4096))

(define open-ipv6
  {interface --> (list ipv6-state) --> net-ipv6.address --> fixnum --> fixnum}
  _ [] _ _ -> 0
  F [S] Destination Port ->
    (let Source (net-ndp.source-address (ipv6-state.ndp S) Destination
                                        (net-link.now (interface.device F)))
      (if (net-ipv6.unicast? Source)
          (net-tcp.table-connect6 (interface.listener F) (interface.tcp-ports F) Source Destination Port)
          0)))

(define connect6
  {interface --> net-ipv6.address --> fixnum --> fixnum}
  F Destination Port -> (open-ipv6 F (interface.ipv6 F) Destination Port))

(define find-binding
  {(list net-udp.inbox) --> fixnum --> net-udp.inbox}
  [] _ -> (error "net/interface: unbound UDP port")
  [Q | Rest] Port -> (if (= (net-udp.peer.port (net-udp.inbox.peer Q)) Port) Q (find-binding Rest Port)))

(define udp-binding
  {interface --> fixnum --> net-udp.inbox}
  F Port -> (find-binding (interface.udp-bindings F) Port))

(define udp-send
  {interface --> fixnum --> fixnum --> fixnum --> buffer.view --> fixnum --> net-udp.send-result}
  F LocalPort IP Port Payload Count ->
    (net-udp.send (net-udp.inbox.peer (udp-binding F LocalPort)) IP Port Payload Count))

(define send-ipv6
  {(list ipv6-state) --> interface --> fixnum --> net-ipv6.address --> fixnum --> buffer.view -->
   fixnum --> send-result}
  [] _ _ _ _ _ _ -> no-address
  [S] F LocalPort Destination Port Payload Count ->
    (let Source (net-ndp.source-address (ipv6-state.ndp S) Destination
                                        (net-link.now (interface.device F)))
      (if (net-ipv6.unicast? Source)
          (net-udp.send6 (net-udp.inbox.peer (udp-binding F LocalPort)) Source Destination Port Payload Count)
          no-address)))

(define udp-send6
  {interface --> fixnum --> net-ipv6.address --> fixnum --> buffer.view --> fixnum --> send-result}
  F LocalPort Destination Port Payload Count ->
    (send-ipv6 (interface.ipv6 F) F LocalPort Destination Port Payload Count))

(define udp-recv-into
  {interface --> fixnum --> buffer.view --> net-udp.recv-info --> net-udp.receive-result}
  F LocalPort Out Info -> (net-udp.inbox-recv-into (udp-binding F LocalPort) Out Info))

(define udp-dropped
  {interface --> fixnum --> fixnum}
  F LocalPort -> (net-udp.inbox.dropped (udp-binding F LocalPort)))

\\ Write the reply straight into an available packet slot.
\\ An ICMP message by its type and code.
(define icmp-message
  {fixnum --> fixnum --> icmp-kind}
  8 0 -> echo-request
  3 4 -> fragmentation-needed
  _ _ -> ignored)

\\ An ICMPv6 message by its type and code.
(define icmp6-message
  {fixnum --> fixnum --> icmp-kind}
  128 0 -> echo-request
  2 0 -> packet-too-big
  _ _ -> ignored)

\\ An ICMP message to Remote, of Type and Code, with Rest after them, then Bytes of B from Start.
(define emit-icmp
  {interface --> fixnum --> buffer.view --> fixnum --> fixnum --> fixnum --> fixnum --> fixnum --> fixnum -->
   boolean}
  F Remote B Start Bytes Type Code Rest Now ->
    (let D (interface.device F)
         Tx (net-link.device.tx D)
         Count (fx+ Bytes (fx+ (wire.ipv4.size) (wire.icmp.size)))
      (if (and (not (net-link.full? Tx)) (fx<= Count (net-link.mtu D)))
          (let Out (net-link.ring.data Tx)
               At (net-link.tail-offset Tx)
               ICMP (fx+ At (wire.ipv4.size))
            (do (net-ipv4.write-header Out At Count (wire.icmp-protocol) (interface.ip F) Remote)
                (write-layout wire.icmp Out ICMP (type Type) (code Code) (rest Rest))
                (buffer.copy-into! Out (fx+ ICMP (wire.icmp.size)) B Start Bytes)
                (wire.icmp.checksum-> Out ICMP (net-ipv4.packet-checksum Out ICMP (fx+ Bytes (wire.icmp.size))))
                (net-link.publish Tx Count (net-link.delivery D Now))))
          false)))

\\ The reply has the request's rest and data.
(define echo-request
  {interface --> buffer.view --> fixnum --> fixnum --> fixnum --> boolean}
  F B I N Now ->
    (let Start (fx+ I (wire.ipv4.size))
         Count (fx- N (wire.ipv4.size))
      (and (fx>= Count (wire.icmp.size))
           (net-ipv4.valid? B I N (wire.icmp-protocol))
           (= (wire.ipv4.destination B I) (interface.ip F))
           (net-ipv4.unicast? (wire.ipv4.source B I))
           (= (net-ipv4.packet-checksum B Start Count) 0)
           (emit-icmp F (wire.ipv4.source B I) B (fx+ Start (wire.icmp.size)) (fx- Count (wire.icmp.size))
                      0 0 (wire.icmp.rest B Start) Now))))

\\ The code of an ICMP destination unreachable.
(define unreachable-code
  {icmp-error --> fixnum}
  protocol-unreachable -> 2
  port-unreachable -> 3)

\\ An ICMP error to the source of the packet at I, quoting Bytes of it, within the error budget.
(define error4
  {interface --> buffer.view --> fixnum --> fixnum --> fixnum --> fixnum --> fixnum --> boolean}
  F B I Bytes Type Code Now ->
    (and (fx> (refill-errors (interface.errors F) Now) 0)
         (emit-icmp F (wire.ipv4.source B I) B I Bytes Type Code 0 Now)
         (spend-error (interface.errors F))))

\\ A destination unreachable quotes the IP header and 8 bytes after it.
(define unreachable
  {interface --> buffer.view --> fixnum --> fixnum --> icmp-error --> fixnum --> boolean}
  F B I N Error Now ->
    (let Headers (fx+ (wire.ipv4.size) (wire.icmp.size))
      (error4 F B I (if (fx< N Headers) N Headers) 3 (unreachable-code Error) Now)))

(define udp-ingress
  {interface --> (list net-udp.inbox) --> fixnum --> buffer.view --> fixnum --> fixnum --> fixnum -->
   boolean --> boolean}
  F [] _ B I N Now Multicast ->
    (and (not Multicast) (net-udp.valid-udp? B I N) (unreachable F B I N port-unreachable Now))
  F [Q | Rest] Port B I N Now Multicast ->
    (if (= (net-udp.peer.port (net-udp.inbox.peer Q)) Port)
        (if Multicast (net-udp.inbox-ingress-multicast Q B I N) (net-udp.inbox-ingress-checked Q B I N))
        (udp-ingress F Rest Port B I N Now Multicast)))

\\ An echo request is answered; fragmentation needed, quoting our header, may lower a connection's
\\ segment size.
(define icmp-received
  {interface --> icmp-kind --> buffer.view --> fixnum --> fixnum --> fixnum --> boolean}
  F echo-request B I N Now -> (echo-request F B I N Now)
  F fragmentation-needed B I N Now ->
    (let T (fx+ I (wire.ipv4.size))
         Headers (fx+ (wire.ipv4.size) (wire.icmp.size))
      (and (fx>= N (fx+ Headers Headers))
           (= (net-ipv4.packet-checksum B T (fx- N (wire.ipv4.size))) 0)
           (net-tcp.path-mtu (interface.listener F) B (fx+ I Headers) (fx- N Headers)
                         (wire.icmp-too-big.next-hop-mtu B T) Now)))
  _ _ _ _ _ _ -> false)

(define icmp-ingress
  {interface --> buffer.view --> fixnum --> fixnum --> fixnum --> boolean}
  F B I N Now ->
    (let T (fx+ I (wire.ipv4.size))
      (and (fx>= N (fx+ (wire.ipv4.size) (wire.icmp.size)))
           (icmp-received F (icmp-message (wire.icmp.type B T) (wire.icmp.code B T)) B I N Now))))

(define dispatch
  {interface --> buffer.view --> fixnum --> fixnum --> fixnum --> boolean --> boolean}
  F B I N Now Multicast ->
    (let Proto (wire.ipv4.protocol B I)
         T (fx+ I (wire.ipv4.size))
      (cases (and (= Proto (wire.udp-protocol)) (fx>= N (fx+ (wire.ipv4.size) (wire.udp.size))))
               (udp-ingress F (interface.udp-bindings F) (wire.udp.destination-port B T) B I N Now Multicast)
             Multicast false                                     \\ A group's datagrams are UDP.
             (and (= Proto (wire.tcp-protocol)) (fx>= N (fx+ (wire.ipv4.size) (wire.tcp.size))))
               (net-tcp.table-ingress-checked (interface.listener F) B I N Now
                                  (element? (wire.tcp.destination-port B T) (interface.tcp-ports F)))
             (= Proto (wire.icmp-protocol)) (icmp-ingress F B I N Now)
             (or (= Proto (wire.tcp-protocol)) (= Proto (wire.udp-protocol))) false
             true (unreachable F B I N protocol-unreachable Now))))

(define dhcp-broadcast
  {(list net-udp.inbox) --> buffer.view --> fixnum --> fixnum --> boolean}
  [] _ _ _ -> false
  [Q | Rest] B I N ->
    (if (= (net-udp.peer.port (net-udp.inbox.peer Q)) 68)
        (net-udp.inbox-ingress-broadcast Q B I N)
        (dhcp-broadcast Rest B I N)))

(define ipv4-deliver
  {interface --> buffer.view --> fixnum --> fixnum --> fixnum --> boolean --> boolean}
  F B I N Now Multicast ->
    (if (net-ipv4.fragmented? B I)
        (let T (interface.fragments F)
             Count (net-fragments.receive T B I N Now)
          (and (fx> Count 0) (dispatch F (net-fragments.packet T) 0 Count Now Multicast)))
        (dispatch F B I N Now Multicast)))

(define ipv4-data
  {interface --> buffer.view --> fixnum --> fixnum --> fixnum --> boolean}
  F B I N Now ->
    (and (net-ipv4.valid-header? B I N)
         (net-ipv4.unicast? (wire.ipv4.source B I))
         (let Dst (wire.ipv4.destination B I)
              T (fx+ I (wire.ipv4.size))
           (cases (and (= Dst (net-ipv4.broadcast)) (fx>= N (fx+ (wire.ipv4.size) (wire.udp.size)))
                       (= (wire.ipv4.protocol B I) (wire.udp-protocol))
                       (= (wire.udp.source-port B T) 67) (= (wire.udp.destination-port B T) 68))   \\ A DHCP server's broadcast.
                    (dhcp-broadcast (interface.udp-bindings F) B I N)
                  (= Dst (interface.ip F))
                    (ipv4-deliver F B I N Now false)
                  (and (= (wire.ipv4.protocol B I) (wire.udp-protocol))
                       (multicast-from4? F Dst (wire.ipv4.source B I)))
                    (ipv4-deliver F B I N Now true)
                  true false))))

(define ingress4
  {interface --> buffer.view --> fixnum --> fixnum --> fixnum --> boolean}
  F B I N Now ->
    (and (fx>= N (wire.ipv4.size))
         (if (= (wire.ipv4.protocol B I) (wire.igmp-protocol))                              \\ IGMP.
             (let Groups (interface.groups F)
               (and (not (= Groups [])) (net-multicast.ingress4 (membership-of Groups) B I N Now)))
             (ipv4-data F B I N Now))))

(define emit-icmp6
  {interface --> net-ipv6.address --> net-ipv6.address --> buffer.view --> fixnum -->
   fixnum --> fixnum --> fixnum --> fixnum --> fixnum --> boolean}
  F Source Remote B Start Bytes Type Code Detail Now ->
    (let D (interface.device F)
         Tx (net-link.device.tx D)
         Count (fx+ Bytes (fx+ (wire.ipv6.size) (wire.icmp.size)))
      (if (and (not (net-link.full? Tx)) (fx<= Count (net-link.mtu D)))
          (let Out (net-link.ring.data Tx)
               At (net-link.tail-offset Tx)
               ICMP (fx+ At (wire.ipv6.size))
            (do (net-ipv6.write-header Out At Count (wire.icmp6-protocol) 64 Source Remote)
                (write-layout wire.icmp Out ICMP (type Type) (code Code) (rest Detail))
                (buffer.copy-into! Out (fx+ ICMP (wire.icmp.size)) B Start Bytes)
                (wire.icmp.checksum-> Out ICMP (net-ipv6.transport-checksum Out At (wire.icmp6-protocol) (fx+ Bytes (wire.icmp.size))))
                (net-link.publish Tx Count (net-link.delivery D Now))))
          false)))

\\ An ICMPv6 error's type and code.
(define error-type
  {icmp6-error --> fixnum}
  port-unreachable -> 1                                                  \\ Destination unreachable.
  reassembly-timeout -> 3                                                \\ Time exceeded.
  _ -> 4)                                                                \\ Parameter problem.

(define error-code
  {icmp6-error --> fixnum}
  port-unreachable -> 4
  reassembly-timeout -> 1
  net-ipv6-headers.erroneous-field -> 0
  net-ipv6-headers.unrecognized-next-header -> 1
  net-ipv6-headers.unrecognized-option -> 2
  net-ipv6-headers.incomplete-chain -> 3)

(define error6
  {interface --> ipv6-state --> net-ipv6.address --> buffer.view --> fixnum -->
   fixnum --> icmp6-error --> fixnum --> fixnum --> boolean}
  F S Local B I N Error Pointer Now ->
    (let Remote (net-ipv6.read-address (ipv6-state.remote S) B (wire.ipv6.source-at I))
      (and (net-ipv6.unicast? Remote) (net-ipv6-headers.can-report? B I N)
           (fx> (refill-errors (ipv6-state.errors S) Now) 0)
           (emit-icmp6 F Local Remote B I (net-link.smaller N (net-ipv6.error-quote)) (error-type Error) (error-code Error) Pointer Now)
           (spend-error (ipv6-state.errors S)))))

\\ An error about the packet being received, sent from Local.
(define report6
  {interface --> ipv6-state --> net-ipv6.address --> icmp6-error --> fixnum --> boolean}
  F S Local Error Pointer ->
    (let A (ipv6-state.arrival S)
      (error6 F S Local (arrival.data A) (arrival.start A) (arrival.length A) Error Pointer (arrival.now A))))

(define icmp6
  {interface --> ipv6-state --> net-ipv6.address --> fixnum --> boolean}
  F S Remote At ->
    (let A (ipv6-state.arrival S)
         B (arrival.data A)
         Local (arrival.local A)
         Now (arrival.now A)
         Count (fx- (fx+ (arrival.start A) (arrival.length A)) At)
         Body (fx+ At (wire.icmp.size))
      (and (fx>= Count (wire.icmp.size))
           (= (net-ipv6.transport-checksum-at B (arrival.start A) At (wire.icmp6-protocol) Count) 0)
           (let Kind (icmp6-message (wire.icmp.type B At) (wire.icmp.code B At))
             (cases (= Kind echo-request)                        \\ Answered with its rest, in an echo reply.
                      (emit-icmp6 F Local Remote B Body (fx- Count (wire.icmp.size))
                                   129 0 (wire.icmp.rest B At) Now)
                    (= Kind packet-too-big)
                      (net-tcp.path-mtu6 (interface.listener F) B Body (fx- Count (wire.icmp.size))
                                     (wire.icmp6-too-big.mtu B At) Now Local)
                    true false)))))

\\ A datagram at At for Port: to the inbox bound to it, or, sent to this host, a port unreachable.
(define udp-ingress6
  {interface --> ipv6-state --> (list net-udp.inbox) --> fixnum --> fixnum --> boolean}
  F S [] _ At ->
    (let A (ipv6-state.arrival S)
      (and (= (arrival.scope A) unicast)
           (net-udp.valid-datagram6-at? (arrival.data A) (arrival.start A) (arrival.length A) At)
           (report6 F S (arrival.local A) port-unreachable 0)))
  F S [Q | Rest] Port At ->
    (if (= (net-udp.peer.port (net-udp.inbox.peer Q)) Port)
        (let A (ipv6-state.arrival S)
          (net-udp.inbox-ingress6-at Q (arrival.data A) (arrival.start A) (arrival.length A) At))
        (udp-ingress6 F S Rest Port At)))

(define mld-ingress
  {(list net-multicast.membership) --> ipv6-state --> fixnum --> boolean}
  [] _ _ -> false
  [M] S At -> (let A (ipv6-state.arrival S)
                (net-multicast.ingress6 M (net-ndp.host.link-local (ipv6-state.ndp S))
                                        (arrival.data A) (arrival.start A) (arrival.length A) At
                                        (net-ipv6-headers.cursor.router-alert (ipv6-state.headers S))
                                        (arrival.now A))))

\\ A packet whose header walk reached its upper-layer header.
(define dispatch6
  {interface --> ipv6-state --> boolean}
  F S ->
    (let A (ipv6-state.arrival S)
         B (arrival.data A)
         I (arrival.start A)
         N (arrival.length A)
         Scope (arrival.scope A)
         Cursor (ipv6-state.headers S)
         Proto (net-ipv6-headers.cursor.protocol Cursor)
         At (net-ipv6-headers.cursor.at Cursor)
         Count (fx- (fx+ I N) At)
      (or (and (= Proto (wire.icmp6-protocol)) (not (arrival.fragmented A))
               (or (net-ndp.ingress-at (ipv6-state.ndp S) B I N At (arrival.now A))
                   (and (= Scope multicast) (mld-ingress (interface.groups F) S At))))
          (and (or (= Scope unicast) (= Scope multicast))
               (let Remote (net-ipv6.read-address (ipv6-state.remote S) B (wire.ipv6.source-at I))
                 (and (net-ipv6.unicast? Remote)
                      (cases (and (= Proto (wire.udp-protocol)) (fx>= Count (wire.udp.size))
                                  (or (= Scope unicast) (multicast-from6? F B I)))
                               (udp-ingress6 F S (interface.udp-bindings F) (wire.udp.destination-port B At) At)
                             (not (= Scope unicast)) false
                             (and (= Proto (wire.tcp-protocol)) (fx>= Count (wire.tcp.size)))
                               (net-tcp.table-ingress6-at (interface.listener F) B I N At (arrival.now A)
                                 (element? (wire.tcp.destination-port B At) (interface.tcp-ports F))
                                 (arrival.local A))
                             (= Proto (wire.icmp6-protocol)) (icmp6 F S Remote At)
                             true false)))))))

\\ A packet whose header walk found a problem: reported if it came to this host, or, to a group, if
\\ the option asked for it, from an address this host can use.
(define complain6
  {interface --> ipv6-state --> boolean}
  F S ->
    (let A (ipv6-state.arrival S)
         H (ipv6-state.ndp S)
         Cursor (ipv6-state.headers S)
         Pointer (fx- (net-ipv6-headers.cursor.at Cursor) (arrival.start A))
         Problem (net-ipv6-headers.cursor.problem Cursor)
      (cases (= (arrival.scope A) unicast) (report6 F S (arrival.local A) Problem Pointer)
             (and (= (arrival.scope A) multicast) (net-ipv6-headers.cursor.multicast-error Cursor))
               (cases (net-ndp.local-ready? H) (report6 F S (net-ndp.host.link-local H) Problem Pointer)
                      (net-ndp.global-ready? H (arrival.now A)) (report6 F S (net-ndp.host.global H) Problem Pointer)
                      true false)
             true false)))

(define upper-fits?
  {net-ipv6-headers.cursor --> buffer.view --> fixnum --> boolean}
  Cursor B End ->
    (let At (net-ipv6-headers.cursor.at Cursor)
         Left (fx- End At)
      (if (= (net-ipv6-headers.cursor.protocol Cursor) (wire.tcp-protocol))
          (net-tcp.header-fits? B At Left)
          (fx>= Left (wire.udp.size)))))                                    \\ UDP's and ICMPv6's are 8 bytes.

(define fragmented-discovery?
  {net-ipv6-headers.cursor --> buffer.view --> boolean}
  Cursor B ->
    (and (= (net-ipv6-headers.cursor.protocol Cursor) (wire.icmp6-protocol))
         (let Kind (wire.icmp.type B (net-ipv6-headers.cursor.at Cursor))
           (and (fx>= Kind 133) (fx<= Kind 137)))))                         \\ Neighbor discovery's.

\\ A fragment at Frag, which the next-header field at Prev named, into the table; a datagram it
\\ completes is walked and dispatched in place of the packet.
(define reassemble6
  {interface --> ipv6-state --> fixnum --> fixnum --> boolean}
  F S Frag Prev ->
    (let A (ipv6-state.arrival S)
         Table (ipv6-state.fragments S)
         Length (net-fragments6.receive Table (arrival.data A) (arrival.start A) (arrival.length A) Frag Prev
                                        (arrival.now A))
      (and (fx> Length 0)
           (let Packet (net-fragments6.packet Table)
             (and (= (net-ipv6-headers.parse (ipv6-state.headers S) Packet 0 Length) net-ipv6-headers.upper)
                  (do (arrival.data-> A Packet)
                      (arrival.start-> A 0)
                      (arrival.length-> A Length)
                      (arrival.fragmented-> A true)
                      (dispatch6 F S)))))))

\\ RFC 8200 4.5: the first fragment holds the whole header chain, and no neighbor discovery message.
(define first-fragment
  {interface --> ipv6-state --> fixnum --> fixnum --> boolean}
  F S Frag Prev ->
    (let A (ipv6-state.arrival S)
         B (arrival.data A)
         Unicast (= (arrival.scope A) unicast)
         Cursor (ipv6-state.headers S)
         Next (net-ipv6-headers.after-fragment Cursor B (arrival.start A) (arrival.length A))
      (cases (= Next net-ipv6-headers.problem) (complain6 F S)
             (or (= Next net-ipv6-headers.incomplete)
                 (and (= Next net-ipv6-headers.upper)
                      (not (upper-fits? Cursor B (fx+ (arrival.start A) (arrival.length A))))))
               (and Unicast (report6 F S (arrival.local A) net-ipv6-headers.incomplete-chain 0))
             (and (= Next net-ipv6-headers.upper) (not (fragmented-discovery? Cursor B))
                  (or Unicast (= (net-ipv6-headers.cursor.protocol Cursor) (wire.udp-protocol))))
               (reassemble6 F S Frag Prev)
             true false)))

\\ A packet with a fragment header: alone in its datagram, or one of several.
(define fragment6
  {interface --> ipv6-state --> boolean}
  F S ->
    (let A (ipv6-state.arrival S)
         B (arrival.data A)
         I (arrival.start A)
         N (arrival.length A)
         Unicast (= (arrival.scope A) unicast)
         Cursor (ipv6-state.headers S)
         Frag (net-ipv6-headers.cursor.at Cursor)
         Prev (net-ipv6-headers.cursor.next-field Cursor)
         Offset (fx* 8 (wire.ipv6-fragment.offset B Frag))                   \\ In bytes.
         More (= (wire.ipv6-fragment.more B Frag) 1)
         Bytes (fx- (fx+ I N) (fx+ Frag (wire.ipv6-fragment.size)))
         Remote (net-ipv6.read-address (ipv6-state.remote S) B (wire.ipv6.source-at I))
      (and (net-ipv6.unicast? Remote)
           (or Unicast (and (= (arrival.scope A) multicast) (multicast-from6? F B I)))
           (cases (and (= Offset 0) (not More))
                    (let Next (net-ipv6-headers.after-fragment Cursor B I N)
                      (cases (or (= Next net-ipv6-headers.problem) (= Next net-ipv6-headers.incomplete))
                               (complain6 F S)
                             (= Next net-ipv6-headers.upper) (do (arrival.fragmented-> A true) (dispatch6 F S))
                             true false))
                  (= Bytes 0) false
                  (and More (not (= (fxremainder Bytes 8) 0)))
                    (and Unicast (report6 F S (arrival.local A) net-ipv6-headers.erroneous-field
                                          (wire.ipv6.payload-length-at 0)))
                  (fx> (fx+ Offset Bytes) 65535)
                    (and Unicast (report6 F S (arrival.local A) net-ipv6-headers.erroneous-field
                                          (fx- (wire.ipv6-fragment.offset-at Frag) I)))
                  (= Offset 0) (first-fragment F S Frag Prev)
                  true (reassemble6 F S Frag Prev)))))

\\ A packet taken in, by where its header walk ended.
(define packet6
  {interface --> ipv6-state --> boolean}
  F S -> (let A (ipv6-state.arrival S)
           (walked (net-ipv6-headers.parse (ipv6-state.headers S) (arrival.data A) (arrival.start A)
                                           (arrival.length A))
                   F S)))

(define walked
  {net-ipv6-headers.outcome --> interface --> ipv6-state --> boolean}
  net-ipv6-headers.upper F S -> (dispatch6 F S)
  net-ipv6-headers.fragment F S -> (fragment6 F S)
  net-ipv6-headers.problem F S -> (complain6 F S)
  net-ipv6-headers.incomplete F S -> (complain6 F S)
  _ _ _ -> false)

\\ Takes in a packet of N bytes at I of B, to the address Local answers for, as it was addressed.
(define arrive
  {ipv6-state --> buffer.view --> fixnum --> fixnum --> fixnum --> net-ipv6.address --> scope --> ipv6-state}
  S B I N Now Local Scope ->
    (let A (ipv6-state.arrival S)
      (do (arrival.data-> A B)
          (arrival.start-> A I)
          (arrival.length-> A N)
          (arrival.now-> A Now)
          (arrival.local-> A Local)
          (arrival.scope-> A Scope)
          (arrival.fragmented-> A false)
          S)))

(define ingress6
  {interface --> (list ipv6-state) --> buffer.view --> fixnum --> fixnum --> fixnum --> boolean}
  _ [] _ _ _ _ -> false
  F [S] B I N Now ->
    (and (net-ipv6.valid-header? B I N)
         (let H (ipv6-state.ndp S)
              Local (net-ndp.host.link-local H)
              Global (net-ndp.host.global H)
              At (wire.ipv6.destination-at I)
           (cases (and (net-ndp.local-ready? H) (net-ipv6.address-at? Local B At))
                    (packet6 F (arrive S B I N Now Local unicast))
                  (and (net-ndp.global-ready? H Now) (net-ipv6.address-at? Global B At))
                    (packet6 F (arrive S B I N Now Global unicast))
                  (or (net-ndp.multicast-at? H B At Now) (joined6-at? F B At))
                    (packet6 F (arrive S B I N Now Local multicast))
                  (or (and (= (net-ndp.host.local-state H) net-ndp.tentative)
                           (net-ipv6.address-at? Local B At))
                      (and (= (net-ndp.host.global-state H) net-ndp.tentative)
                           (net-ipv6.address-at? Global B At)))
                    (packet6 F (arrive S B I N Now Local tentative))
                  true false))))

(define expire-slots6
  {interface --> ipv6-state --> net-fragments6.table --> fixnum --> fixnum --> boolean}
  _ _ _ 0 _ -> true
  F S Table Index Now ->
    (let Bytes (net-fragments6.expire Table Index Now)
      (do (if (fx> Bytes 0)
              (let Packet (net-fragments6.table.quote Table)
                   H (ipv6-state.ndp S)
                   Local (net-ndp.host.link-local H)
                   Global (net-ndp.host.global H)
                (cases (and (net-ndp.local-ready? H) (net-ipv6.address-at? Local Packet (wire.ipv6.destination-at 0)))
                         (error6 F S Local Packet 0 Bytes reassembly-timeout 0 Now)
                       (and (net-ndp.global-ready? H Now) (net-ipv6.address-at? Global Packet (wire.ipv6.destination-at 0)))
                         (error6 F S Global Packet 0 Bytes reassembly-timeout 0 Now)
                       true false))
              false)
          (expire-slots6 F S Table (fx- Index 1) Now))))

\\ RFC 792 and RFC 1122 3.3.2: a datagram whose fragments did not all come in time is reported to its
\\ source with a time exceeded, code 1, where it was sent to this host rather than to a group.
(define expire-slots4
  {interface --> net-fragments.table --> fixnum --> fixnum --> boolean}
  _ _ 0 _ -> true
  F T Index Now ->
    (let Bytes (net-fragments.expire T Index Now)
         B (net-fragments.slot T Index)
      (do (and (fx> Bytes 0) (= (wire.ipv4.destination B 0) (interface.ip F)) (error4 F B 0 Bytes 11 1 Now))
          (expire-slots4 F T (fx- Index 1) Now))))

(define expire-ipv6
  {interface --> (list ipv6-state) --> fixnum --> boolean}
  _ [] _ -> true
  F [S] Now ->
    (let Table (ipv6-state.fragments S)
      (expire-slots6 F S Table (net-fragments6.table.slots Table) Now)))

(define ingress
  {interface --> buffer.view --> fixnum --> fixnum --> fixnum --> boolean}
  F B I N Now ->
    (and (fx> N 0)
         (if (= (wire.ipv6.version B I) 6)
             (ingress6 F (interface.ipv6 F) B I N Now)
             (ingress4 F B I N Now))))

(define ipv6-poll
  {(list ipv6-state) --> net-tcp.listener --> fixnum --> boolean}
  [] _ _ -> false
  [S] L Now ->
    (let H (ipv6-state.ndp S)
      (do (net-ndp.poll H Now)
          (net-tcp.expire-addresses6 L (net-ndp.host.link-local H) (net-ndp.local-ready? H)
                                  (net-ndp.host.global H) (net-ndp.global-ready? H Now)))))

(define ipv6-deadline
  {(list ipv6-state) --> fixnum --> fixnum}
  [] _ -> -1
  [S] Now -> (net-link.earlier (net-ndp.next-deadline (ipv6-state.ndp S) Now)
                     (net-fragments6.next-deadline (ipv6-state.fragments S))))

(define multicast-source
  {(list ipv6-state) --> net-multicast.membership --> net-ipv6.address}
  [] M -> (net-multicast.membership.blank6 M)
  [S] M ->
    (let H (ipv6-state.ndp S)
      (if (net-ndp.local-ready? H) (net-ndp.host.link-local H) (net-multicast.membership.blank6 M))))

(define multicast-poll
  {(list net-multicast.membership) --> (list ipv6-state) --> fixnum --> boolean}
  [] _ _ -> false
  [M] V6 Now -> (net-multicast.poll M (multicast-source V6 M) Now))

(define multicast-deadline
  {(list net-multicast.membership) --> (list ipv6-state) --> fixnum}
  [] _ -> -1
  [M] V6 -> (net-multicast.next-deadline M (net-ipv6.link-local? (multicast-source V6 M))))

(define receive-ready
  {interface --> net-link.ring --> fixnum --> fixnum --> fixnum --> fixnum}
  _ _ _ 0 Done -> Done
  F R Now Budget Done ->
    (if (net-link.ready? R Now)
        (do (ingress F (net-link.ring.data R) (net-link.head-offset R) (net-link.head-length R) Now)
            (net-link.consume R)
            (receive-ready F R Now (fx- Budget 1) (fx+ Done 1)))
        Done))

(define poll
  {interface --> fixnum --> fixnum}
  F Budget ->
    (let D (interface.device F)
         Now (net-link.now D)
         Fragments (interface.fragments F)
         _ (expire-slots4 F Fragments (net-fragments.table.slots Fragments) Now)
         _ (expire-ipv6 F (interface.ipv6 F) Now)
         Count (receive-ready F (net-link.device.rx D) Now (buffer.index Budget) 0)
      (do (ipv6-poll (interface.ipv6 F) (interface.listener F) Now)
          (multicast-poll (interface.groups F) (interface.ipv6 F) Now)
          (net-tcp.listener-transmit (interface.listener F) Now)
          Count)))

\\ Absolute milliseconds, or -1 when only external I/O can make progress.
(define next-deadline
  {interface --> fixnum}
  F -> (let D (interface.device F)
            Now (net-link.now D)
            Rx (net-link.head-deadline (net-link.device.rx D))
            Tcp (net-tcp.listener-deadline (interface.listener F) Now)
         (net-link.earlier (net-fragments.next-deadline (interface.fragments F))
           (net-link.earlier (multicast-deadline (interface.groups F) (interface.ipv6 F))
                  (net-link.earlier (ipv6-deadline (interface.ipv6 F) Now) (net-link.earlier Rx Tcp))))))

(preclude [interface.%match ipv6-state.%match arrival.%match])
)
