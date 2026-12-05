\\ Run with shen-jit eval -m tools/udp-echo.shenmod -e '(udp-echo.run "hello")'.

(define udp-echo.run
  {string --> string}
  Text ->
    (let Link (net-udp.make-link 2 1500 0 (freeze 0))
         Address (net-udp.ipv4 192 0 2 2)
         Client (net-udp.bind (net-udp.left Link) (net-udp.ipv4 192 0 2 1) 12345)
         Server (net-udp.bind (net-udp.right Link) Address 7)
         Payload (buffer.from-string Text)
         N (buffer.length Payload)
         Out (buffer.new N)
         Info (net-udp.make-recv-info)
      (cases (not (= (net-udp.send Client Address 7 Payload N) net-udp.sent)) (error "UDP echo send failed")
             (not (= (net-udp.echo-step Server 1) 1)) (error "UDP echo server made no progress")
             (not (= (net-udp.recv-into Client Out Info 1) net-udp.received)) (error "UDP echo reply missing")
             true (buffer.string Out))))
