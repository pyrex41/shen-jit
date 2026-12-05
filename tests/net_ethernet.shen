\\ The Ethernet adapter's count of dropped packets: each packet that waits for a neighbor that never
\\ answers, over ARP or neighbor discovery, counts once, whether the neighbor expires, is reused or is
\\ flushed.
(shen.x.namespace net-ethernet-test
  (use buffer)
  (use net-link)
  (use net-ipv4)
  (use net-ipv6)
  (use net-routes)
  (use net-ndp)
  (use net-ethernet)
  (use net-udp)
  (shadow run)
  (export run)

(define expect
  {boolean --> string --> boolean}
  true _ -> true
  false Name -> (error "Ethernet test failed at ~A" Name))

(define clock
  {--> (vector fixnum)}
  -> (fxvector-> (vector 1) 1 0))

(define send-all
  {net-link.device --> buffer.view --> fixnum --> fixnum --> boolean}
  _ _ _ 0 -> true
  D P Size N -> (do (net-link.packet-send D P Size) (send-all D P Size (fx- N 1))))

(define udp4
  {fixnum --> fixnum --> buffer.view}
  Src Dst -> (net-udp.write-packet (buffer.new 48) 0 Src 1000 Dst 7 (buffer.new 20) 0 20))

(define ipv4-drops
  {--> boolean}
  -> (let Time (clock)
          Packets (net-link.make 8 1500 0 (freeze (fx<-vector Time 1)))
          Frames (net-link.make 8 1514 0 (freeze (fx<-vector Time 1)))
          A (net-ipv4.address 192 0 2 1)
          Routes [(net-routes.make A 24 0)]
          E (net-ethernet.make (net-link.left Frames) (net-link.right Packets) (net-ethernet.hardware 2 1) A
                               Routes 2)
          _ (send-all (net-link.left Packets) (udp4 A (net-ipv4.address 192 0 2 9)) 48 3)
          _ (net-ethernet.pump E 8)
          Waiting (net-ethernet.adapter.dropped E)
          _ (fxvector-> Time 1 3001)
          _ (net-ethernet.pump E 8)
          Expired (net-ethernet.adapter.dropped E)
          _ (send-all (net-link.left Packets) (udp4 A (net-ipv4.address 192 0 2 10)) 48 2)
          _ (net-ethernet.pump E 8)
          _ (net-ethernet.configure E A Routes)
       (and (expect (= Waiting 0) "IPv4 packets waiting")
            (expect (= Expired 3) "IPv4 neighbor expired")
            (expect (= (net-ethernet.adapter.dropped E) 5) "IPv4 cache flushed"))))

(define ipv6
  {net-ipv6.address --> net-ipv6.address --> buffer.view}
  Src Dst -> (net-ipv6.write-header (buffer.new 48) 0 48 17 64 Src Dst))

\\ 2001:db8::Low.
(define doc-address
  {fixnum --> net-ipv6.address}
  Low -> (net-ipv6.make-address 536939960 0 0 Low))

(define ipv6-drops
  {fixnum --> boolean}
  Slots ->
    (let Time (clock)
         Packets (net-link.make 8 1500 0 (freeze (fx<-vector Time 1)))
         Frames (net-link.make 8 1514 0 (freeze (fx<-vector Time 1)))
         Mac (net-ethernet.hardware 2 1)
         H (net-ndp.make (net-link.left Packets) Mac 0 1 Slots)
         Local (doc-address 1)
         _ (net-ndp.configure-static H Local)
         E (net-ethernet.make (net-link.left Frames) (net-link.right Packets) Mac 0 [] 2)
         _ (net-ethernet.enable-ipv6 E H)
         _ (send-all (net-link.left Packets) (ipv6 Local (doc-address 9)) 48 3)
         _ (net-ethernet.pump E 8)
         Waiting (net-ethernet.adapter.dropped E)
         _ (fxvector-> Time 1 3001)
         _ (if (= Slots 1)
               (send-all (net-link.left Packets) (ipv6 Local (doc-address 10)) 48 1)   \\ Takes the slot.
               (net-ndp.poll H 3001))
         _ (net-ethernet.pump E 8)
      (and (expect (= Waiting 0) "IPv6 packets waiting")
           (expect (= (net-ethernet.adapter.dropped E) 3) "IPv6 neighbor expired or reused"))))

(define run
  {--> boolean}
  -> (do (ipv4-drops)
         (ipv6-drops 4)
         (ipv6-drops 1)
         (output "3 passed, 0 failed~%")
         true))
)
