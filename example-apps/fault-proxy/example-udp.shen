\\ Example UDP fault-injection scenario.
\\ Run with:
\\   build/fault-proxy run example-apps/fault-proxy/example-udp.shen \
\\     --listen 127.0.0.1:8080 --upstream 127.0.0.1:9000 --control 127.0.0.1:0

(proxy.udp "127.0.0.1:8080" "127.0.0.1:9000"
  [[seed 42]
   [reorder-hold-ms 150]
   [rules
     [(proxy.on client->upstream (proxy.nth 2) (proxy.drop))
      (proxy.on client->upstream (proxy.nth 3) (proxy.delay 50))
      (proxy.on client->upstream (proxy.prefix "VIP:") (proxy.corrupt-byte 4 33))
      (proxy.on client->upstream (proxy.nth 5) (proxy.reorder))
      (proxy.on upstream->client (proxy.nth 1) (proxy.truncate 3))
      (proxy.on any (proxy.always) (proxy.pass))]]])
