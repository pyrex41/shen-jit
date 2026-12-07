\\ CLI entry point for fault-proxy: quick UDP flags or plain Shen scenario files.

(shen.x.namespace proxy
  (use bytes)
  (use shen-jit)
  (externals [*argv* *sterror* any both c2u client->upstream control idle-ms listen log
    max-buffer max-connections max-head max-queue max-queue-bytes max-sessions quiet
    reorder-hold-ms rules seed shutdown-grace stdin-stop transcript transcript-body u2c upstream
    upstream->client match-body])

(define usage-text
  -> (make-string
       "usage:~%  fault-proxy udp LISTEN UPSTREAM [OPTIONS]~%  fault-proxy tcp LISTEN UPSTREAM [OPTIONS]~%  fault-proxy http LISTEN UPSTREAM [OPTIONS]~%  fault-proxy replay LISTEN TRANSCRIPT [OPTIONS]~%  fault-proxy run SCENARIO.shen [OPTIONS]~%~%options (udp):~%  --dir c2u|u2c|both       direction faults apply to (default: both)~%  --drop P                 drop probability in 0..1~%  --delay MS               fixed delay in milliseconds~%  --jitter MIN-MAX         uniform random delay in MIN..MAX ms~%  --duplicate N            send N copies of each packet~%  --duplicate-gap MS       gap between duplicate copies (default: 0)~%  --reorder                swap adjacent packets in a direction~%  --reorder-hold MS        max hold time for reorder (default: 200)~%  --corrupt AT:BYTE        overwrite byte at offset AT with BYTE (0..255)~%  --truncate N             truncate payloads to at most N bytes~%  --seed N                 PRNG seed (default: 1)~%  --max-sessions N         max active client sessions (default: 256)~%  --idle-ms N              evict idle client sessions after N ms (default: 30000)~%  --max-queue N            max pending delayed packets (default: 4096)~%  --max-queue-bytes N      max bytes of pending delayed packets (default: 8388608)~%~%options (tcp):~%  --dir c2u|u2c|both       direction faults apply to (default: both)~%  --delay MS               hold each byte MS milliseconds~%  --jitter MIN-MAX         the same, for a time in MIN..MAX ms per connection~%  --trickle BYTES:MS       send at most BYTES every MS milliseconds~%  --close-after N          half-close (FIN) after forwarding N bytes~%  --reset-after N          abort with TCP RST after forwarding N bytes~%  --corrupt AT:BYTE        overwrite stream byte at offset AT with BYTE (0..255)~%  --seed N                 PRNG seed (default: 1)~%  --max-connections N      max concurrent connections (default: 64)~%  --max-buffer N           max buffered bytes per direction (default: 262144)~%  --shutdown-grace MS      time open connections get to end on stop (default: 1000)~%~%options (http):~%  --method METHOD          match HTTP method (e.g. GET, POST)~%  --path PATH              match exact request path (without query)~%  --path-prefix PREFIX     match request path prefix~%  --respond CODE:BODY      reply directly with status CODE (200..599) and BODY~%  --set-status CODE        rewrite the response status code (200..599)~%  --set-header NAME:VAL    add or replace a response header~%  --remove-header NAME     remove a response header~%  --dir c2u|u2c|both       request, response (default) or both, for the six below~%  --delay MS               delay forwarding in milliseconds~%  --jitter MIN-MAX         uniform random delay in MIN..MAX ms~%  --trickle BYTES:MS       send at most BYTES every MS milliseconds~%  --close-after N          half-close (FIN) after N bytes~%  --reset-after N          abort with TCP RST after N bytes~%  --corrupt AT:BYTE        overwrite byte at offset AT, from the head's start, with BYTE~%  --seed N                 PRNG seed (default: 1)~%  --max-connections N      max concurrent connections (default: 64)~%  --max-head N             max HTTP header block size (default: 65536)~%  --idle-ms N              close a connection that sends no request for N ms, 0 for never (default: 60000)~%  --shutdown-grace MS      time open requests get to end on stop (default: 1000)~%  --transcript FILE        write each request and response to FILE as NDJSON~%  --transcript-body N      bytes of each body the transcript keeps (default: 65536)~%~%options (replay; each request gets the next response TRANSCRIPT recorded for its method~%and target, the last again once they are used, or a 404):~%  those of http, acting on the response it sends~%  --upstream HOST:PORT     where requests with no recording go, in place of a 404~%  --match-body             match a request's body too, its data once chunks are joined~%~%common options:~%  --control HOST:PORT      TCP control port for status/stop, and rewind for a replay (port 0 for ephemeral)~%  --log FILE               write NDJSON events to FILE~%  --quiet                  suppress per-event NDJSON output~%  --stdin-stop             stop when stdin ends or reads a line stop~%"))

(define main
  -> (trap-error (dispatch-cli (tl (value *argv*)))
                 (/. E (do (pr (make-string "~A~%" (with-prefix (error-to-string E))) (value *sterror*))
                           (c-fflush [])
                           (shen-jit.exit 2)))))

\\ Errors raised by the proxy's own checks name it already.
(define with-prefix
  Msg -> (if (str-starts? Msg "fault-proxy: ") Msg (cn "fault-proxy: " Msg)))

(define dispatch-cli
  [] -> (do (output "~A" (usage-text)) (c-fflush []) (shen-jit.exit 2))
  ["help"] -> (do (output "~A" (usage-text)) (c-fflush []) ok)
  ["--help"] -> (do (output "~A" (usage-text)) (c-fflush []) ok)
  ["-h"] -> (do (output "~A" (usage-text)) (c-fflush []) ok)
  ["udp" Listen Upstream | Rest] -> (run-cli udp Listen Upstream Rest)
  ["tcp" Listen Upstream | Rest] -> (run-cli tcp Listen Upstream Rest)
  ["http" Listen Upstream | Rest] -> (run-cli http Listen Upstream Rest)
  ["replay" Listen Transcript | Rest] -> (run-cli replay Listen Transcript Rest)
  ["run" File | Rest] -> (run-scenario-cli File Rest)
  [Cmd | _] -> (error "~A needs LISTEN and UPSTREAM; run 'fault-proxy --help'" Cmd)
                 where (element? Cmd ["udp" "tcp" "http"])
  ["replay" | _] -> (error "replay needs LISTEN and TRANSCRIPT; run 'fault-proxy --help'")
  ["run"] -> (error "run needs SCENARIO.shen; run 'fault-proxy --help'")
  [Cmd | _] -> (error "unknown subcommand ~S; run 'fault-proxy --help'" Cmd))

\\ ---------------------------------------------------------------------------
\\ Flags' values.

(define parse-dir-flag
  "c2u" -> client->upstream
  "client->upstream" -> client->upstream
  "u2c" -> upstream->client
  "upstream->client" -> upstream->client
  "both" -> any
  "any" -> any
  Other -> (error "unknown --dir ~S (expected c2u, u2c, or both)" Other))

(define split-once
  Text Byte What ->
    (let B (shen-jit.string->bytes Text)
         Len (shen-jit.bytes-length B)
         At (bytes.find B 0 Len Byte)
      (if (or (<= At 0) (>= (+ At 1) Len))
          (error "invalid ~A: ~S" What Text)
          [(shen-jit.bytes->string B 0 At)
           (shen-jit.bytes->string B (+ At 1) (- Len (+ At 1)))])))

(define parse-jitter-flag
  Text ->
    (let Parts (split-once Text 45 "--jitter MIN-MAX")
         Lo (parse-uint (hd Parts) 600000 "jitter min")
         Hi (parse-uint (hd (tl Parts)) 600000 "jitter max")
      (if (> Lo Hi)
          (error "--jitter min (~A) must be <= max (~A)" Lo Hi)
          [Lo Hi])))

\\ An offset in a datagram is below 65536; one in a stream may be anywhere in it.
(define parse-corrupt-flag
  Text MaxAt ->
    (let Parts (split-once Text 58 "--corrupt AT:BYTE")
         At (parse-uint (hd Parts) MaxAt "corrupt offset")
         Val (parse-uint (hd (tl Parts)) 255 "corrupt byte")
      [At Val]))

\\ ---------------------------------------------------------------------------
\\ Flags: one table for every command.

\\ A flag's key, the value it takes, and the commands that take it. A key that is also an option of
\\ udp, tcp, http or a scenario is passed on as one.
(define flag-info
  "--dir" -> [dir dir [udp tcp http replay]]
  "--drop" -> [drop drop [udp]]
  "--delay" -> [delay [uint 600000 0] [udp tcp http replay]]
  "--jitter" -> [jitter jitter [udp tcp http replay]]
  "--duplicate" -> [duplicate [uint 100 1] [udp]]
  "--duplicate-gap" -> [duplicate-gap [uint 600000 0] [udp]]
  "--reorder" -> [reorder none [udp]]
  "--reorder-hold" -> [reorder-hold-ms [uint 600000 0] [udp]]
  "--corrupt" -> [corrupt corrupt [udp tcp http replay]]
  "--truncate" -> [truncate [uint 65535 0] [udp]]
  "--trickle" -> [trickle trickle [tcp http replay]]
  "--close-after" -> [close-after [uint 1000000000 0] [tcp http replay]]
  "--reset-after" -> [reset-after [uint 1000000000 0] [tcp http replay]]
  "--method" -> [method text [http replay]]
  "--path" -> [path text [http replay]]
  "--path-prefix" -> [path-prefix text [http replay]]
  "--respond" -> [respond respond [http replay]]
  "--set-status" -> [set-status status [http replay]]
  "--set-header" -> [set-header header [http replay]]
  "--remove-header" -> [remove-header text [http replay]]
  "--seed" -> [seed [uint 4294967295 0] [udp tcp http replay run]]
  "--max-sessions" -> [max-sessions [uint 100000 1] [udp]]
  "--idle-ms" -> [idle-ms [uint 86400000 0] [udp http replay]]
  "--max-queue" -> [max-queue [uint 1000000 1] [udp]]
  "--max-queue-bytes" -> [max-queue-bytes [uint 1073741824 65536] [udp]]
  "--max-connections" -> [max-connections [uint 1024 1] [tcp http replay]]
  "--max-buffer" -> [max-buffer [uint 67108864 1024] [tcp]]
  "--max-head" -> [max-head [uint 1048576 64] [http replay]]
  "--shutdown-grace" -> [shutdown-grace [uint 600000 0] [tcp http replay]]
  "--transcript" -> [transcript text [http replay run]]
  "--transcript-body" -> [transcript-body [uint 16777216 0] [http replay run]]
  "--control" -> [control text [udp tcp http replay run]]
  "--log" -> [log text [udp tcp http replay run]]
  "--quiet" -> [quiet none [udp tcp http replay run]]
  "--stdin-stop" -> [stdin-stop none [udp tcp http replay run]]
  "--listen" -> [listen text [run]]
  "--upstream" -> [upstream text [replay run]]
  "--match-body" -> [match-body none [replay run]]
  _ -> [])

\\ The flags as [Key Value], the last given first, so that opt-get finds the last of each.
(define parse-flags
  _ [] Acc -> Acc
  Cmd [Flag | Rest] Acc -> (parse-flag Cmd Flag (flag-info Flag) Rest Acc))

(define parse-flag
  Cmd _ [Key none Cmds] Rest Acc -> (parse-flags Cmd Rest [[Key true] | Acc])
    where (element? Cmd Cmds)
  Cmd Flag [Key Kind Cmds] [V | Rest] Acc -> (parse-flags Cmd Rest [[Key (flag-value Cmd Flag Kind V)] | Acc])
    where (element? Cmd Cmds)
  run Flag _ _ _ -> (error "unknown or incomplete option for run: ~S" Flag)
  _ Flag _ _ _ -> (error "unknown or incomplete option ~S" Flag))

\\ The value Flag gives, as its Kind says.
(define flag-value
  _ _ text V -> V
  _ Flag [uint Max Min] V -> (let N (parse-uint V Max Flag)
                               (if (< N Min) (error "~A must be >= ~A" Flag Min) N))
  _ _ dir V -> (parse-dir-flag V)
  _ _ drop V -> (let P (parse-float V "--drop")
                     _ (prob P)
                  P)
  _ _ jitter V -> (parse-jitter-flag V)
  _ _ trickle V -> (parse-trickle-flag V)
  udp _ corrupt V -> (parse-corrupt-flag V 65535)
  _ _ corrupt V -> (parse-corrupt-flag V 4294967295)
  _ _ respond V -> (parse-respond-flag V)
  _ _ status V -> (let Code (parse-uint V 599 "--set-status")
                    (if (< Code 200) (error "--set-status must be 200..599") Code))
  _ _ header V -> (parse-header-flag V))

(define opt-all
  _ [] -> []
  Key [[K V] | Rest] -> [V | (opt-all Key Rest)] where (= K Key)
  Key [_ | Rest] -> (opt-all Key Rest))

\\ What Make gives for the last value of Key, or [] without one.
(define flag-actions
  Key Flags Make -> (let V (opt-get Key Flags [])
                      (if (empty? V) [] (Make V))))

(define parse-trickle-flag
  Text ->
    (let Parts (split-once Text 58 "--trickle BYTES:MS")
         Bytes (parse-uint (hd Parts) 1048576 "trickle bytes")
         Ms (parse-uint (hd (tl Parts)) 600000 "trickle interval")
      (if (< Bytes 1)
          (error "--trickle bytes must be >= 1")
          [Bytes Ms])))

(define parse-respond-flag
  Text ->
    (let B (shen-jit.string->bytes Text)
         Len (shen-jit.bytes-length B)
         Colon (bytes.find B 0 Len 58)
      (if (= Colon Len)
          (let Code (parse-uint Text 599 "--respond status")
            (if (< Code 200) (error "--respond status must be 200..599") [Code ""]))
          (let CodeStr (shen-jit.bytes->string B 0 Colon)
               Code (parse-uint CodeStr 599 "--respond status")
               Body (shen-jit.bytes->string B (+ Colon 1) (- Len (+ Colon 1)))
            (if (< Code 200) (error "--respond status must be 200..599") [Code Body])))))

(define parse-header-flag
  Text -> (split-once Text 58 "--set-header NAME:VAL"))

\\ ---------------------------------------------------------------------------
\\ Rules from the flags.

(define run-cli
  Cmd Listen Upstream Args ->
    (let Flags (parse-flags Cmd Args [])
         Options [[rules (cli-rules Cmd Flags)] | (options-of Flags)]
      (do (set *cli-overrides* [])
          (cases (= Cmd udp) (udp Listen Upstream Options)
                 (= Cmd tcp) (tcp Listen Upstream Options)
                 (= Cmd replay) (replay Listen Upstream Options)
                 true (http Listen Upstream Options))
          ok)))

(define cli-rules
  udp Flags -> (let Dir (opt-get dir Flags any)
                    Drop (flag-actions drop Flags (/. P [(on Dir (prob P) (drop))]))
                    Faults (cli-faults Flags)
                 (append Drop (if (empty? Faults) [] [(on Dir (always) (chain Faults))])))
  tcp Flags -> (let Faults (cli-faults Flags)
                 (if (empty? Faults) [] [(on (opt-get dir Flags any) (always) (chain Faults))]))
  http Flags -> (let Actions (http-cli-actions Flags)
                  (if (empty? Actions) [] [(on-http (cli-route Flags) (always) (chain Actions))]))
  replay Flags -> (cli-rules http Flags))

\\ The faults on bytes the flags ask for, in this order whatever the flags' order; a command's own
\\ flags are those its table entries allow.
(define cli-faults
  Flags -> (append (map (/. P (corrupt-byte (hd P) (hd (tl P)))) (reverse (opt-all corrupt Flags)))
                   (flag-actions truncate Flags (/. N [(truncate N)]))
                   (flag-actions delay Flags (/. Ms (if (> Ms 0) [(delay Ms)] [])))
                   (flag-actions jitter Flags (/. P [(jitter (hd P) (hd (tl P)))]))
                   (flag-actions trickle Flags (/. P [(trickle (hd P) (hd (tl P)))]))
                   (flag-actions close-after Flags (/. N [(close-after N)]))
                   (flag-actions reset-after Flags (/. N [(reset-after N)]))
                   (flag-actions duplicate Flags
                     (/. N (if (> N 1) [(duplicate N (opt-get duplicate-gap Flags 0))] [])))
                   (if (opt-get reorder Flags false) [(reorder)] [])))

\\ The response's edits, then the faults on bytes: on the response, u2c, by default, on the request,
\\ c2u, or on both.
(define http-cli-actions
  Flags -> (let Faults (cli-faults Flags)
                Request (if (empty? Faults) [] [(request (chain Faults))])
             (append (flag-actions respond Flags (/. P [(respond (hd P) (hd (tl P)))]))
                     (flag-actions set-status Flags (/. Code [(set-status Code (http-reason-for Code))]))
                     (map (/. P (set-header (hd P) (hd (tl P)))) (reverse (opt-all set-header Flags)))
                     (map (/. N (remove-header N)) (reverse (opt-all remove-header Flags)))
                     (cases (= (opt-get dir Flags upstream->client) upstream->client) Faults
                            (= (opt-get dir Flags upstream->client) client->upstream) Request
                            true (append Faults Request)))))

(define cli-route
  Flags -> (let Routes (append (flag-actions method Flags (/. M [(method M)]))
                               (flag-actions path Flags (/. P [(path P)]))
                               (flag-actions path-prefix Flags (/. P [(path-prefix P)])))
             (cases (empty? Routes) (any-http)
                    (empty? (tl Routes)) (hd Routes)
                    true (http-all Routes))))

\\ ---------------------------------------------------------------------------
\\ 'fault-proxy run SCENARIO.shen'.

(define run-scenario-cli
  File Args ->
    (let Overrides (parse-flags run Args [])
      (do (set *cli-overrides* Overrides)
          (eval-forms (read-file File))
          (set *cli-overrides* [])
          ok)))

\\ Each form of a scenario, as load would, but printing nothing: stdout carries the JSON log.
(define eval-forms
  [] -> ok
  [Form | Forms] -> (do (eval-kl (shen.shen->kl Form)) (eval-forms Forms)))

)
