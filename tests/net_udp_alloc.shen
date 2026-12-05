\\ Warm the typed functions on every branch before the allocation measurement.
(define udp-alloc.cycle
  {net-udp.peer --> net-udp.peer --> (vector fixnum) --> buffer.view --> buffer.view --> net-udp.recv-info --> boolean}
  Client Server Time Payload Out Info ->
    (let Now (fx<-vector Time 1)
         A (net-udp.ipv4 192 0 2 2)
      (and (= (net-udp.recv-into Client Out Info 1) net-udp.empty)
           (= (net-udp.send Client A 7 Payload 3) net-udp.sent)
           (= (net-udp.send Client A 7 Payload 3) net-udp.would-block)
           (= (net-udp.echo-step Server 1) 0)
           (do (fxvector-> Time 1 (fx+ Now 1))
               (= (net-udp.echo-step Server 1) 1))
           (= (net-udp.send Client A 7 Payload 3) net-udp.sent)
           (do (fxvector-> Time 1 (fx+ Now 2))
               (= (net-udp.echo-step Server 1) 0))
           (= (net-udp.recv-into Client Out Info 1) net-udp.received)
           (= (net-udp.recv-info.source Info) A)
           (= (net-udp.recv-info.port Info) 7)
           (= (net-udp.recv-info.length Info) 3)
           (buffer.equal? Out Payload)
           (= (net-udp.echo-step Server 1) 1)
           (do (fxvector-> Time 1 (fx+ Now 3))
               (= (net-udp.recv-into Client Out Info 1) net-udp.received))
           (buffer.equal? Out Payload))))

(define udp-alloc.loop
  {fixnum --> boolean --> net-udp.peer --> net-udp.peer --> (vector fixnum) -->
   buffer.view --> buffer.view --> net-udp.recv-info --> boolean}
  0 _ _ _ _ _ _ _ -> true
  N Allocate Client Server Time Payload Out Info ->
    (let Input (if Allocate (buffer.slice Payload 0 3) Payload)
      (and (udp-alloc.cycle Client Server Time Input Out Info)
           (udp-alloc.loop (fx- N 1) Allocate Client Server Time Payload Out Info))))

(define udp-alloc.run
  {fixnum --> boolean --> boolean}
  Iterations Allocate ->
    (let Time (udp-test.clock 0)
         Link (net-udp.make-link 1 128 1 (freeze (fx<-vector Time 1)))
         Client (net-udp.bind (net-udp.left Link) (net-udp.ipv4 192 0 2 1) 12345)
         Server (net-udp.bind (net-udp.right Link) (net-udp.ipv4 192 0 2 2) 7)
         Payload (buffer.from-string "abc") Out (buffer.new 3) Info (net-udp.make-recv-info)
      (and (udp-alloc.loop 2 false Client Server Time Payload Out Info)
           (udp-alloc.loop 2 true Client Server Time Payload Out Info)
           (udp-alloc.loop Iterations Allocate Client Server Time Payload Out Info))))
