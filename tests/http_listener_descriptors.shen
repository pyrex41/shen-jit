\\ Run by tests/http_listener.sh under ulimit -n 64. With every descriptor taken, accept fails, which
\\ stops nothing: once a client frees them, it is served. A connection waits in the backlog, so that
\\ accept is tried meanwhile: macOS drops it when accept fails, and Linux keeps it.

(set descriptors-test.passed 0)
(set descriptors-test.failed 0)

(define descriptors-test.check
  Name Expected Actual ->
    (if (= Actual Expected)
        (set descriptors-test.passed (+ 1 (value descriptors-test.passed)))
        (do (set descriptors-test.failed (+ 1 (value descriptors-test.failed)))
            (output "FAIL ~A: wanted ~S, got ~S~%" Name Expected Actual))))

(define descriptors-test.handler
  Q -> (do (if (= (http.target Q) "/stop") (http.stop (http.current-server)) true)
           (http.response 200 [] (buffer.from-string "ok"))))

(define descriptors-test.request
  Target -> (make-string "GET ~A HTTP/1.1c#13;c#10;Host: localhostc#13;c#10;Connection: closec#13;c#10;c#13;c#10;" Target))

\\ Listening sockets until no descriptor is left, at most N: [Exhausted Sockets].
(define descriptors-test.fill
  Sockets 0 -> [false Sockets]
  Sockets N -> (let S (trap-error (socket.listen "127.0.0.1" 0) (/. E -1))
                 (if (< S 0) [true Sockets] (descriptors-test.fill [S | Sockets] (- N 1)))))

\\ In an isolate, while the server runs: frees the descriptors after 300 ms, then asks it to stop,
\\ and sends back the status it gets, or what failed.
(define descriptors-test.client
  [Sockets Port Out] ->
    (channel.send Out
      (trap-error
        (let _ (channel.wait-any [(channel.new 1)] 300)
             _ (map (/. S (socket.close S)) Sockets)
             C (socket.connect "127.0.0.1" Port)
             _ (socket.send C (descriptors-test.request "/stop"))
             Reply (socket.recv C 4096)
             _ (socket.close C)
          (if (>= (shen-jit.bytes-length Reply) 12) (shen-jit.bytes->string Reply 9 3) Reply))
        (/. E (error-to-string E)))))

(let S (http.listen "127.0.0.1" 0 descriptors-test.handler [])
     Pending (socket.connect "127.0.0.1" (http.port S))
     _ (socket.send Pending (descriptors-test.request "/"))
     Filled (descriptors-test.fill [] 1024)
  (if (not (hd Filled))
      (do (map (/. X (socket.close X)) (hd (tl Filled)))
          (socket.close Pending)
          (http.stop S)
          (http.run S)
          (output "0 passed, 0 failed (no descriptor limit)~%"))
      (let R (channel.new 1)
           _ (isolate.spawn descriptors-test.client [(hd (tl Filled)) (http.port S) (channel.sender R)])
           Result (http.run S)
           Status (channel.receive R)
           _ (socket.close Pending)
        (do (descriptors-test.check "out of descriptors stops nothing" (:result.ok []) Result)
            (descriptors-test.check "a client is served once they are freed" "200" Status)
            (descriptors-test.check "the failed accepts are counted" true (> (nth 7 (http.stats S)) 0))
            (output "~A passed, ~A failed~%" (value descriptors-test.passed)
              (value descriptors-test.failed))))))
