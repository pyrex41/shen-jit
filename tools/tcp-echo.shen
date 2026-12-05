\\ Run with shen-jit eval -m tools/tcp-echo.shenmod -e '(tcp-echo.run "hello")'.

(define tcp-echo.open
  {net-tcp.peer --> net-tcp.peer --> boolean}
  Client Server ->
    (do (net-tcp.listen Server 100)
        (net-tcp.connect Client 1)
        (net-tcp.poll Client 2)
        (net-tcp.poll Server 2)
        (net-tcp.poll Client 2)
        (net-tcp.poll Server 2)
        (and (= (net-tcp.state Client) net-tcp.established) (= (net-tcp.state Server) net-tcp.established))))

(define tcp-echo.close
  {net-tcp.peer --> net-tcp.peer --> boolean}
  Client Server ->
    (do (net-tcp.shutdown-write Client)
        (net-tcp.poll Client 2)
        (net-tcp.poll Server 2)
        (net-tcp.poll Client 2)
        (net-tcp.shutdown-write Server)
        (net-tcp.poll Server 2)
        (net-tcp.poll Client 2)
        (net-tcp.poll Server 2)
        (and (= (net-tcp.state Client) net-tcp.time-wait) (= (net-tcp.state Server) net-tcp.closed))))

(define tcp-echo.run
  {string --> string}
  Text ->
    (let Input (buffer.from-string Text)
         N (buffer.length Input)
         _ (if (fx<= N 536) true (error "TCP echo example takes up to 536 bytes"))
         Link (net-link.make 2 1500 0 (freeze 0))
         A (net-ipv4.address 192 0 2 1)
         B (net-ipv4.address 192 0 2 2)
         Client (net-tcp.make-peer (net-link.left Link) A 12345 B 7)
         Server (net-tcp.make-peer (net-link.right Link) B 7 A 12345)
         Scratch (buffer.new N)
         Output (buffer.new N)
      (if (and (tcp-echo.open Client Server)
               (= (net-tcp.send Client Input N) N)
               (do (net-tcp.poll Client 2) (net-tcp.poll Server 2) (= (net-tcp.recv-into Server Scratch N) N))
               (= (net-tcp.send Server Scratch N) N)
               (do (net-tcp.poll Server 2) (net-tcp.poll Client 2) (= (net-tcp.recv-into Client Output N) N))
               (do (net-tcp.poll Server 2) (tcp-echo.close Client Server)))
          (buffer.string Output)
          (error "TCP echo did not complete"))))
