\\ Example stateful TCP fault-injection scenario.
\\ Run with:
\\   build/fault-proxy run example-apps/fault-proxy/example-tcp.shen \
\\     --listen 127.0.0.1:8080 --upstream 127.0.0.1:9000 --control 127.0.0.1:0

(proxy.tcp "127.0.0.1:8080" "127.0.0.1:9000"
  [[seed 7]
   [max-connections 32]
   [rules
     [(proxy.on upstream->client (proxy.nth 1) (proxy.reset-after 4))
      (proxy.on upstream->client (proxy.nth 2)
        (proxy.chain [(proxy.delay 50) (proxy.corrupt-byte 2 33)]))
      (proxy.on upstream->client (proxy.nth 3) (proxy.trickle 2 10))
      (proxy.on any (proxy.always) (proxy.pass))]]])
