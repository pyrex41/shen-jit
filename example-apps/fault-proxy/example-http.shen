\\ Example stateful HTTP/1.1 fault-injection scenario:
\\   - 1st & 2nd POST /pay: mid-response TCP RST after 24 bytes
\\   - 3rd POST /pay: 60 ms delay + response header X-Fault: delayed
\\   - 4th+ POST /pay: pass through cleanly
\\   - GET /flaky: 1st request returns synthetic 503, 2nd passes with status rewritten to 202
\\   - everything else: pass through verbatim

(proxy.http "127.0.0.1:8080" "127.0.0.1:9000"
  [[seed 1]
   [max-connections 32]
   [rules
     [(proxy.on-http (proxy.post "/pay") (proxy.nth-in [1 2]) (proxy.reset-after 24))
      (proxy.on-http (proxy.post "/pay") (proxy.nth 3)
        (proxy.chain [(proxy.delay 60) (proxy.set-header "X-Fault" "delayed")]))
      (proxy.on-http (proxy.get "/flaky") (proxy.nth 1) (proxy.respond 503 "overloaded"))
      (proxy.on-http (proxy.get "/flaky") (proxy.nth 2)
        (proxy.chain [(proxy.set-status 202 "Accepted") (proxy.remove-header "X-Upstream")]))
      (proxy.on-http (proxy.any-http) (proxy.always) (proxy.pass))]]])
