\\ CLI entry point for fault-proxy: quick UDP flags or plain Shen scenario files.

(shen.x.namespace proxy
  (use bytes)
  (use shen-jit)
  (externals [*argv* any both c2u client->upstream control idle-ms listen log
    max-buffer max-connections max-head max-queue max-sessions quiet
    reorder-hold-ms rules seed shutdown-grace u2c upstream upstream->client])

(define usage-text
  -> (make-string
       "usage:~%  fault-proxy udp LISTEN UPSTREAM [OPTIONS]~%  fault-proxy tcp LISTEN UPSTREAM [OPTIONS]~%  fault-proxy http LISTEN UPSTREAM [OPTIONS]~%  fault-proxy run SCENARIO.shen [OPTIONS]~%~%options (udp):~%  --dir c2u|u2c|both       direction faults apply to (default: both)~%  --drop P                 drop probability in 0..1~%  --delay MS               fixed delay in milliseconds~%  --jitter MIN-MAX         uniform random delay in MIN..MAX ms~%  --duplicate N            send N copies of each packet~%  --duplicate-gap MS       gap between duplicate copies (default: 0)~%  --reorder                swap adjacent packets in a direction~%  --reorder-hold MS        max hold time for reorder (default: 200)~%  --corrupt AT:BYTE        overwrite byte at offset AT with BYTE (0..255)~%  --truncate N             truncate payloads to at most N bytes~%  --seed N                 PRNG seed (default: 1)~%  --max-sessions N         max active client sessions (default: 256)~%  --idle-ms N              evict idle client sessions after N ms (default: 30000)~%  --max-queue N            max pending delayed packets (default: 4096)~%~%options (tcp):~%  --dir c2u|u2c|both       direction faults apply to (default: both)~%  --delay MS               initial delay before forwarding in milliseconds~%  --jitter MIN-MAX         uniform random initial delay in MIN..MAX ms~%  --trickle BYTES:MS       send at most BYTES every MS milliseconds~%  --close-after N          half-close (FIN) after forwarding N bytes~%  --reset-after N          abort with TCP RST after forwarding N bytes~%  --corrupt AT:BYTE        overwrite stream byte at offset AT with BYTE (0..255)~%  --seed N                 PRNG seed (default: 1)~%  --max-connections N      max concurrent connections (default: 64)~%  --max-buffer N           max buffered bytes per direction (default: 262144)~%  --shutdown-grace MS      graceful drain wait on stop (default: 1000)~%~%options (http):~%  --method METHOD          match HTTP method (e.g. GET, POST)~%  --path PATH              match exact request path (without query)~%  --path-prefix PREFIX     match request path prefix~%  --respond CODE:BODY      reply directly with synthetic HTTP status and body~%  --set-status CODE        rewrite upstream response status code~%  --set-header NAME:VAL    add or replace a response header~%  --remove-header NAME     remove a response header~%  --delay MS               delay response forwarding in milliseconds~%  --jitter MIN-MAX         uniform random response delay in MIN..MAX ms~%  --trickle BYTES:MS       trickle response BYTES every MS milliseconds~%  --close-after N          half-close (FIN) after N response bytes~%  --reset-after N          abort with TCP RST after N response bytes~%  --corrupt AT:BYTE        overwrite response byte at offset AT with BYTE~%  --seed N                 PRNG seed (default: 1)~%  --max-connections N      max concurrent connections (default: 64)~%  --max-head N             max HTTP header block size (default: 65536)~%  --shutdown-grace MS      graceful drain wait on stop (default: 1000)~%~%common options:~%  --control HOST:PORT      TCP control port for status/stop (port 0 for ephemeral)~%  --log FILE               write NDJSON events to FILE~%  --quiet                  suppress per-event NDJSON output~%"))

(define main
  -> (trap-error (dispatch-cli (tl (value *argv*)))
                 (/. E (do (output "~A~%" (with-prefix (error-to-string E)))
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
  ["udp" Listen Upstream | Rest] -> (run-udp-cli Listen Upstream Rest)
  ["tcp" Listen Upstream | Rest] -> (run-tcp-cli Listen Upstream Rest)
  ["http" Listen Upstream | Rest] -> (run-http-cli Listen Upstream Rest)
  ["run" File | Rest] -> (run-scenario-cli File Rest)
  [Cmd | _] -> (error "unknown subcommand ~S; run 'fault-proxy --help'" Cmd))

\\ ---------------------------------------------------------------------------
\\ Parse CLI flags for 'fault-proxy udp'.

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

\\ State tuple for CLI flag parsing:
\\   [Dir DropP DelayMs JitterPair DupCount DupGap Reorder? Corrupts TruncateN Opts]
(define run-udp-cli
  Listen Upstream Args ->
    (let Parsed (parse-udp-flags Args [any [] 0 [] 1 0 false [] [] []])
         Dir (hd Parsed)
         DropP (hd (tl Parsed))
         DelayMs (hd (tl (tl Parsed)))
         Jitter (hd (tl (tl (tl Parsed))))
         DupCount (hd (tl (tl (tl (tl Parsed)))))
         DupGap (hd (tl (tl (tl (tl (tl Parsed))))))
         Reorder? (hd (tl (tl (tl (tl (tl (tl Parsed)))))))
         Corrupts (reverse (hd (tl (tl (tl (tl (tl (tl (tl Parsed)))))))))
         TruncateN (hd (tl (tl (tl (tl (tl (tl (tl (tl Parsed)))))))))
         Opts (reverse (hd (tl (tl (tl (tl (tl (tl (tl (tl (tl Parsed)))))))))))
         Rules (build-cli-rules Dir DropP DelayMs Jitter DupCount DupGap Reorder? Corrupts TruncateN)
      (do (set *cli-overrides* [])
          (udp Listen Upstream [[rules Rules] | Opts])
          ok)))

(define parse-udp-flags
  [] Acc -> Acc
  ["--dir" V | Rest] [_ D Dl J Dc Dg R C T O] ->
    (parse-udp-flags Rest [(parse-dir-flag V) D Dl J Dc Dg R C T O])
  ["--drop" V | Rest] [Dir _ Dl J Dc Dg R C T O] ->
    (let P (parse-float V "--drop")
         _ (prob P)
      (parse-udp-flags Rest [Dir P Dl J Dc Dg R C T O]))
  ["--delay" V | Rest] [Dir D _ J Dc Dg R C T O] ->
    (parse-udp-flags Rest [Dir D (parse-uint V 600000 "--delay") J Dc Dg R C T O])
  ["--jitter" V | Rest] [Dir D Dl _ Dc Dg R C T O] ->
    (parse-udp-flags Rest [Dir D Dl (parse-jitter-flag V) Dc Dg R C T O])
  ["--duplicate" V | Rest] [Dir D Dl J _ Dg R C T O] ->
    (let N (parse-uint V 100 "--duplicate")
         _ (if (< N 1) (error "--duplicate must be >= 1") true)
      (parse-udp-flags Rest [Dir D Dl J N Dg R C T O]))
  ["--duplicate-gap" V | Rest] [Dir D Dl J Dc _ R C T O] ->
    (parse-udp-flags Rest [Dir D Dl J Dc (parse-uint V 600000 "--duplicate-gap") R C T O])
  ["--reorder" | Rest] [Dir D Dl J Dc Dg _ C T O] ->
    (parse-udp-flags Rest [Dir D Dl J Dc Dg true C T O])
  ["--reorder-hold" V | Rest] [Dir D Dl J Dc Dg R C T O] ->
    (parse-udp-flags Rest [Dir D Dl J Dc Dg R C T [[reorder-hold-ms (parse-uint V 600000 "--reorder-hold")] | O]])
  ["--corrupt" V | Rest] [Dir D Dl J Dc Dg R C T O] ->
    (parse-udp-flags Rest [Dir D Dl J Dc Dg R [(parse-corrupt-flag V 65535) | C] T O])
  ["--truncate" V | Rest] [Dir D Dl J Dc Dg R C _ O] ->
    (parse-udp-flags Rest [Dir D Dl J Dc Dg R C (parse-uint V 65535 "--truncate") O])
  ["--seed" V | Rest] [Dir D Dl J Dc Dg R C T O] ->
    (parse-udp-flags Rest [Dir D Dl J Dc Dg R C T [[seed (parse-uint V 4294967295 "--seed")] | O]])
  ["--max-sessions" V | Rest] [Dir D Dl J Dc Dg R C T O] ->
    (let N (parse-uint V 100000 "--max-sessions")
         _ (if (< N 1) (error "--max-sessions must be >= 1") true)
      (parse-udp-flags Rest [Dir D Dl J Dc Dg R C T [[max-sessions N] | O]]))
  ["--idle-ms" V | Rest] [Dir D Dl J Dc Dg R C T O] ->
    (parse-udp-flags Rest [Dir D Dl J Dc Dg R C T [[idle-ms (parse-uint V 86400000 "--idle-ms")] | O]])
  ["--max-queue" V | Rest] [Dir D Dl J Dc Dg R C T O] ->
    (let N (parse-uint V 1000000 "--max-queue")
         _ (if (< N 1) (error "--max-queue must be >= 1") true)
      (parse-udp-flags Rest [Dir D Dl J Dc Dg R C T [[max-queue N] | O]]))
  ["--control" V | Rest] [Dir D Dl J Dc Dg R C T O] ->
    (parse-udp-flags Rest [Dir D Dl J Dc Dg R C T [[control V] | O]])
  ["--log" V | Rest] [Dir D Dl J Dc Dg R C T O] ->
    (parse-udp-flags Rest [Dir D Dl J Dc Dg R C T [[log V] | O]])
  ["--quiet" | Rest] [Dir D Dl J Dc Dg R C T O] ->
    (parse-udp-flags Rest [Dir D Dl J Dc Dg R C T [[quiet true] | O]])
  [Flag | _] _ -> (error "unknown or incomplete option ~S" Flag))

(define build-cli-rules
  Dir DropP DelayMs Jitter DupCount DupGap Reorder? Corrupts TruncateN ->
    (let DropRules (if (empty? DropP) [] [(on Dir (prob DropP) (drop))])
         A1 (map (/. Pair (corrupt-byte (hd Pair) (hd (tl Pair)))) Corrupts)
         A2 (if (empty? TruncateN) A1 (append A1 [(truncate TruncateN)]))
         A3 (if (> DelayMs 0) (append A2 [(delay DelayMs)]) A2)
         A4 (if (empty? Jitter) A3 (append A3 [(jitter (hd Jitter) (hd (tl Jitter)))]))
         A5 (if (> DupCount 1) (append A4 [(duplicate DupCount DupGap)]) A4)
         A6 (if Reorder? (append A5 [(reorder)]) A5)
         DeliveryRules (if (empty? A6) [] [(on Dir (always) (chain A6))])
      (append DropRules DeliveryRules)))

\\ ---------------------------------------------------------------------------
\\ Parse CLI flags for 'fault-proxy tcp'.

(define parse-trickle-flag
  Text ->
    (let Parts (split-once Text 58 "--trickle BYTES:MS")
         Bytes (parse-uint (hd Parts) 1048576 "trickle bytes")
         Ms (parse-uint (hd (tl Parts)) 600000 "trickle interval")
      (if (< Bytes 1)
          (error "--trickle bytes must be >= 1")
          [Bytes Ms])))

\\ State tuple for TCP CLI flags:
\\   [Dir DelayMs JitterPair TricklePair CloseN ResetN Corrupts Opts]
(define run-tcp-cli
  Listen Upstream Args ->
    (let Parsed (parse-tcp-flags Args [any 0 [] [] [] [] [] []])
         Dir (hd Parsed)
         DelayMs (hd (tl Parsed))
         Jitter (hd (tl (tl Parsed)))
         Trickle (hd (tl (tl (tl Parsed))))
         CloseN (hd (tl (tl (tl (tl Parsed)))))
         ResetN (hd (tl (tl (tl (tl (tl Parsed))))))
         Corrupts (reverse (hd (tl (tl (tl (tl (tl (tl Parsed))))))))
         Opts (reverse (hd (tl (tl (tl (tl (tl (tl (tl Parsed)))))))))
         Rules (build-tcp-cli-rules Dir DelayMs Jitter Trickle CloseN ResetN Corrupts)
      (do (set *cli-overrides* [])
          (tcp Listen Upstream [[rules Rules] | Opts])
          ok)))

(define parse-tcp-flags
  [] Acc -> Acc
  ["--dir" V | Rest] [_ Dl J T Cl Rs C O] ->
    (parse-tcp-flags Rest [(parse-dir-flag V) Dl J T Cl Rs C O])
  ["--delay" V | Rest] [Dir _ J T Cl Rs C O] ->
    (parse-tcp-flags Rest [Dir (parse-uint V 600000 "--delay") J T Cl Rs C O])
  ["--jitter" V | Rest] [Dir Dl _ T Cl Rs C O] ->
    (parse-tcp-flags Rest [Dir Dl (parse-jitter-flag V) T Cl Rs C O])
  ["--trickle" V | Rest] [Dir Dl J _ Cl Rs C O] ->
    (parse-tcp-flags Rest [Dir Dl J (parse-trickle-flag V) Cl Rs C O])
  ["--close-after" V | Rest] [Dir Dl J T _ Rs C O] ->
    (parse-tcp-flags Rest [Dir Dl J T (parse-uint V 1000000000 "--close-after") Rs C O])
  ["--reset-after" V | Rest] [Dir Dl J T Cl _ C O] ->
    (parse-tcp-flags Rest [Dir Dl J T Cl (parse-uint V 1000000000 "--reset-after") C O])
  ["--corrupt" V | Rest] [Dir Dl J T Cl Rs C O] ->
    (parse-tcp-flags Rest [Dir Dl J T Cl Rs [(parse-corrupt-flag V 4294967295) | C] O])
  ["--seed" V | Rest] [Dir Dl J T Cl Rs C O] ->
    (parse-tcp-flags Rest [Dir Dl J T Cl Rs C [[seed (parse-uint V 4294967295 "--seed")] | O]])
  ["--max-connections" V | Rest] [Dir Dl J T Cl Rs C O] ->
    (let N (parse-uint V 1024 "--max-connections")
         _ (if (< N 1) (error "--max-connections must be >= 1") true)
      (parse-tcp-flags Rest [Dir Dl J T Cl Rs C [[max-connections N] | O]]))
  ["--max-buffer" V | Rest] [Dir Dl J T Cl Rs C O] ->
    (let N (parse-uint V 67108864 "--max-buffer")
         _ (if (< N 1024) (error "--max-buffer must be >= 1024") true)
      (parse-tcp-flags Rest [Dir Dl J T Cl Rs C [[max-buffer N] | O]]))
  ["--shutdown-grace" V | Rest] [Dir Dl J T Cl Rs C O] ->
    (parse-tcp-flags Rest [Dir Dl J T Cl Rs C [[shutdown-grace (parse-uint V 600000 "--shutdown-grace")] | O]])
  ["--control" V | Rest] [Dir Dl J T Cl Rs C O] ->
    (parse-tcp-flags Rest [Dir Dl J T Cl Rs C [[control V] | O]])
  ["--log" V | Rest] [Dir Dl J T Cl Rs C O] ->
    (parse-tcp-flags Rest [Dir Dl J T Cl Rs C [[log V] | O]])
  ["--quiet" | Rest] [Dir Dl J T Cl Rs C O] ->
    (parse-tcp-flags Rest [Dir Dl J T Cl Rs C [[quiet true] | O]])
  [Flag | _] _ -> (error "unknown or incomplete option ~S" Flag))

(define build-tcp-cli-rules
  Dir DelayMs Jitter Trickle CloseN ResetN Corrupts ->
    (let A1 (map (/. Pair (corrupt-byte (hd Pair) (hd (tl Pair)))) Corrupts)
         A2 (if (> DelayMs 0) (append A1 [(delay DelayMs)]) A1)
         A3 (if (empty? Jitter) A2 (append A2 [(jitter (hd Jitter) (hd (tl Jitter)))]))
         A4 (if (empty? Trickle) A3 (append A3 [(trickle (hd Trickle) (hd (tl Trickle)))]))
         A5 (if (empty? CloseN) A4 (append A4 [(close-after CloseN)]))
         A6 (if (empty? ResetN) A5 (append A5 [(reset-after ResetN)]))
      (if (empty? A6) [] [(on Dir (always) (chain A6))])))

\\ ---------------------------------------------------------------------------
\\ Parse CLI flags for 'fault-proxy http'.

(define parse-respond-flag
  Text ->
    (let B (shen-jit.string->bytes Text)
         Len (shen-jit.bytes-length B)
         Colon (bytes.find B 0 Len 58)
      (if (= Colon Len)
          (let Code (parse-uint Text 599 "--respond status")
            (if (< Code 100) (error "--respond status must be 100..599") [Code ""]))
          (let CodeStr (shen-jit.bytes->string B 0 Colon)
               Code (parse-uint CodeStr 599 "--respond status")
               Body (shen-jit.bytes->string B (+ Colon 1) (- Len (+ Colon 1)))
            (if (< Code 100) (error "--respond status must be 100..599") [Code Body])))))

(define parse-header-flag
  Text -> (split-once Text 58 "--set-header NAME:VAL"))

\\ State tuple for HTTP CLI flags:
\\   [RouteMatchers Actions Opts]
(define run-http-cli
  Listen Upstream Args ->
    (let Parsed (parse-http-flags Args [[] [] []])
         Routes (reverse (hd Parsed))
         Actions (reverse (hd (tl Parsed)))
         Opts (reverse (hd (tl (tl Parsed))))
         Route (cond ((empty? Routes) (any-http))
                     ((= (length Routes) 1) (hd Routes))
                     (true (http-all Routes)))
         Rules (if (empty? Actions) [] [(on-http Route (always) (chain Actions))])
      (do (set *cli-overrides* [])
          (http Listen Upstream [[rules Rules] | Opts])
          ok)))

(define parse-http-flags
  [] Acc -> Acc
  ["--method" V | Rest] [R A O] ->
    (parse-http-flags Rest [[(method V) | R] A O])
  ["--path" V | Rest] [R A O] ->
    (parse-http-flags Rest [[(path V) | R] A O])
  ["--path-prefix" V | Rest] [R A O] ->
    (parse-http-flags Rest [[(path-prefix V) | R] A O])
  ["--respond" V | Rest] [R A O] ->
    (let Pair (parse-respond-flag V)
      (parse-http-flags Rest [R [(respond (hd Pair) (hd (tl Pair))) | A] O]))
  ["--set-status" V | Rest] [R A O] ->
    (let Code (parse-uint V 599 "--set-status")
         _ (if (< Code 100) (error "--set-status must be 100..599") true)
      (parse-http-flags Rest [R [(set-status Code (http-reason-for Code)) | A] O]))
  ["--set-header" V | Rest] [R A O] ->
    (let Pair (parse-header-flag V)
      (parse-http-flags Rest [R [(set-header (hd Pair) (hd (tl Pair))) | A] O]))
  ["--remove-header" V | Rest] [R A O] ->
    (parse-http-flags Rest [R [(remove-header V) | A] O])
  ["--delay" V | Rest] [R A O] ->
    (parse-http-flags Rest [R [(delay (parse-uint V 600000 "--delay")) | A] O])
  ["--jitter" V | Rest] [R A O] ->
    (let Pair (parse-jitter-flag V)
      (parse-http-flags Rest [R [(jitter (hd Pair) (hd (tl Pair))) | A] O]))
  ["--trickle" V | Rest] [R A O] ->
    (let Pair (parse-trickle-flag V)
      (parse-http-flags Rest [R [(trickle (hd Pair) (hd (tl Pair))) | A] O]))
  ["--close-after" V | Rest] [R A O] ->
    (parse-http-flags Rest [R [(close-after (parse-uint V 1000000000 "--close-after")) | A] O])
  ["--reset-after" V | Rest] [R A O] ->
    (parse-http-flags Rest [R [(reset-after (parse-uint V 1000000000 "--reset-after")) | A] O])
  ["--corrupt" V | Rest] [R A O] ->
    (let Pair (parse-corrupt-flag V 4294967295)
      (parse-http-flags Rest [R [(corrupt-byte (hd Pair) (hd (tl Pair))) | A] O]))
  ["--seed" V | Rest] [R A O] ->
    (parse-http-flags Rest [R A [[seed (parse-uint V 4294967295 "--seed")] | O]])
  ["--max-connections" V | Rest] [R A O] ->
    (let N (parse-uint V 1024 "--max-connections")
         _ (if (< N 1) (error "--max-connections must be >= 1") true)
      (parse-http-flags Rest [R A [[max-connections N] | O]]))
  ["--max-head" V | Rest] [R A O] ->
    (let N (parse-uint V 1048576 "--max-head")
         _ (if (< N 64) (error "--max-head must be >= 64") true)
      (parse-http-flags Rest [R A [[max-head N] | O]]))
  ["--shutdown-grace" V | Rest] [R A O] ->
    (parse-http-flags Rest [R A [[shutdown-grace (parse-uint V 600000 "--shutdown-grace")] | O]])
  ["--control" V | Rest] [R A O] ->
    (parse-http-flags Rest [R A [[control V] | O]])
  ["--log" V | Rest] [R A O] ->
    (parse-http-flags Rest [R A [[log V] | O]])
  ["--quiet" | Rest] [R A O] ->
    (parse-http-flags Rest [R A [[quiet true] | O]])
  [Flag | _] _ -> (error "unknown or incomplete option ~S" Flag))

\\ ---------------------------------------------------------------------------
\\ Parse CLI flags for 'fault-proxy run SCENARIO.shen'.

(define run-scenario-cli
  File Args ->
    (let Overrides (parse-run-flags Args [])
      (do (set *cli-overrides* Overrides)
          (eval-forms (read-file File))
          (set *cli-overrides* [])
          ok)))

\\ Each form of a scenario, as load would, but printing nothing: stdout carries the JSON log.
(define eval-forms
  [] -> ok
  [Form | Forms] -> (do (eval-kl (shen.shen->kl Form)) (eval-forms Forms)))

(define parse-run-flags
  [] Acc -> (reverse Acc)
  ["--listen" V | Rest] Acc -> (parse-run-flags Rest [[listen V] | Acc])
  ["--upstream" V | Rest] Acc -> (parse-run-flags Rest [[upstream V] | Acc])
  ["--control" V | Rest] Acc -> (parse-run-flags Rest [[control V] | Acc])
  ["--log" V | Rest] Acc -> (parse-run-flags Rest [[log V] | Acc])
  ["--quiet" | Rest] Acc -> (parse-run-flags Rest [[quiet true] | Acc])
  ["--seed" V | Rest] Acc -> (parse-run-flags Rest [[seed (parse-uint V 4294967295 "--seed")] | Acc])
  [Flag | _] _ -> (error "unknown or incomplete option for run: ~S" Flag))

)
