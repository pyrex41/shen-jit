\\ Shared core for the fault-injection proxy: deterministic PRNG, rule/fault DSL,
\\ payload mutations, action planning, host:port parsing, and NDJSON logging.

(shen.x.namespace proxy
  (use buffer)
  (use bytes)
  (use clock)
  (use io)
  (use json)
  (use shen-jit)
  (use socket)
  (import result ok err)
  (externals [*argv* any both c2u client->upstream control define-foreign idle-ms
    int32 listen log max-buffer max-connections max-head max-queue max-sessions
    object pointer quiet reorder-hold-ms rules seed shutdown-grace skip stdout
    u2c upstream upstream->client write])
  (shadow delete get nth put)
  (export after all always any-http chain close-after corrupt-byte delay delete
    drop duplicate every get header http http-all jitter main max-bytes method
    min-bytes nth nth-in on on-http pass path path-prefix post pred prefix prob
    put remove-header remove-req-header reorder reset-after respond respond-with
    set-header set-req-header set-status tcp trickle truncate udp)

(define-foreign c-fflush io.file-lib "fflush" (pointer) --> int32)

\\ ---------------------------------------------------------------------------
\\ Deterministic xorshift32 PRNG (strictly within 32-bit unsigned fixnums).

(define rng-make
  Seed -> (let Masked (shen-jit.bit-and Seed 4294967295)
               Init (if (= Masked 0) 2463534242 Masked)
            (address-> (absvector 1) 0 Init)))

(define rng-next
  Rng -> (let X (<-address Rng 0)
              X1 (shen-jit.bit-and (shen-jit.bit-xor X (shen-jit.shift-left X 13)) 4294967295)
              X2 (shen-jit.bit-xor X1 (shen-jit.shift-right X1 17))
              X3 (shen-jit.bit-and (shen-jit.bit-xor X2 (shen-jit.shift-left X2 5)) 4294967295)
           (do (address-> Rng 0 X3) X3)))

(define rng-float
  Rng -> (/ (rng-next Rng) 4294967296.0))

(define rng-range
  Rng Min Max -> (if (>= Min Max)
                     Min
                     (+ Min (shen-jit.remainder (rng-next Rng) (+ 1 (- Max Min))))))

\\ ---------------------------------------------------------------------------
\\ Validation and host:port parsing.

(define non-neg-int?
  X -> (and (number? X) (>= X 0) (trap-error (= X (shen-jit.bit-or X 0)) (/. E false))))

(define parse-uint
  Text Max What ->
    (let B (shen-jit.string->bytes Text)
         N (bytes.decimal B 0 (shen-jit.bytes-length B) Max)
      (if (< N 0) (error "fault-proxy: ~A must be an integer in 0..~A, got ~S" What Max Text) N)))

(define digits-only?
  B At End -> true where (= At End)
  B At End -> (let C (shen-jit.u8 B At)
                (if (and (>= C 48) (<= C 57))
                    (digits-only? B (+ At 1) End)
                    false)))

(define parse-float
  Text What ->
    (let B (shen-jit.string->bytes Text)
         Len (shen-jit.bytes-length B)
         Dot (bytes.find B 0 Len 46)
      (cond ((= Len 0) (error "fault-proxy: invalid ~A: ~S" What Text))
            ((= Dot Len)
              (if (digits-only? B 0 Len)
                  (shen-jit.decimal Text 0)
                  (error "fault-proxy: invalid ~A: ~S" What Text)))
            ((or (= Dot 0) (= (+ Dot 1) Len))
              (error "fault-proxy: invalid ~A: ~S" What Text))
            ((and (digits-only? B 0 Dot) (digits-only? B (+ Dot 1) Len))
              (let IntPart (shen-jit.bytes->string B 0 Dot)
                   FracLen (- Len (+ Dot 1))
                   FracPart (shen-jit.bytes->string B (+ Dot 1) FracLen)
                (shen-jit.decimal (cn IntPart FracPart) (- 0 FracLen))))
            (true (error "fault-proxy: invalid ~A: ~S" What Text)))))

\\ Parse HOST:PORT or [IPv6]:PORT.
(define parse-host-port
  Text ->
    (let B (shen-jit.string->bytes Text)
         Len (shen-jit.bytes-length B)
      (if (= Len 0)
          (error "fault-proxy: empty address")
          (if (= (shen-jit.u8 B 0) 91)
              (parse-bracket-host-port B Len Text)
              (parse-plain-host-port B Len Text)))))

(define parse-bracket-host-port
  B Len Text ->
    (let Close (bytes.find B 1 Len 93)
      (if (or (< Close 2) (>= (+ Close 2) Len) (not (= (shen-jit.u8 B (+ Close 1)) 58)))
          (error "fault-proxy: expected [host]:port, got ~S" Text)
          (let Host (shen-jit.bytes->string B 1 (- Close 1))
               PortStr (shen-jit.bytes->string B (+ Close 2) (- Len (+ Close 2)))
            [Host (parse-uint PortStr 65535 "port")]))))

(define find-last-byte
  _ At _ -> -1 where (< At 0)
  B At Target -> (if (= (shen-jit.u8 B At) Target) At (find-last-byte B (- At 1) Target)))

(define parse-plain-host-port
  B Len Text ->
    (let Colon (find-last-byte B (- Len 1) 58)
      (if (or (<= Colon 0) (>= (+ Colon 1) Len))
          (error "fault-proxy: expected host:port, got ~S" Text)
          (let Host (shen-jit.bytes->string B 0 Colon)
               PortStr (shen-jit.bytes->string B (+ Colon 1) (- Len (+ Colon 1)))
            [Host (parse-uint PortStr 65535 "port")]))))

(define has-colon?
  Host -> (let B (shen-jit.string->bytes Host)
               Len (shen-jit.bytes-length B)
            (< (bytes.find B 0 Len 58) Len)))

(define format-host-port
  Host Port -> (if (has-colon? Host)
                   (make-string "[~A]:~A" Host Port)
                   (make-string "~A:~A" Host Port)))

(define str-starts?
  S Prefix -> (bytes-prefix? (shen-jit.string->bytes S) (shen-jit.string->bytes Prefix)))

\\ ---------------------------------------------------------------------------
\\ Rule and fault constructors (public scenario DSL).

(define norm-dir
  client->upstream -> client->upstream
  c2u -> client->upstream
  upstream->client -> upstream->client
  u2c -> upstream->client
  any -> any
  both -> any
  Other -> (error "fault-proxy: unknown direction ~S" Other))

(define dir-label
  client->upstream -> "c2u"
  upstream->client -> "u2c"
  _ -> "any")

(define always -> [always])

(define nth
  N -> (if (and (non-neg-int? N) (> N 0))
           [match-nth N]
           (error "fault-proxy: nth requires a positive integer")))

(define nth-in
  Ns -> (if (and (cons? Ns) (all-pos-ints? Ns))
            [nth-in Ns]
            (error "fault-proxy: nth-in requires a non-empty list of positive integers")))

(define all-pos-ints?
  [] -> true
  [N | Rest] -> (and (non-neg-int? N) (> N 0) (all-pos-ints? Rest))
  _ -> false)

(define every
  N -> (if (and (non-neg-int? N) (> N 0))
           [every N]
           (error "fault-proxy: every requires a positive integer")))

(define after
  N -> (if (non-neg-int? N)
           [after N]
           (error "fault-proxy: after requires a non-negative integer")))

(define prob
  P -> (if (and (number? P) (>= P 0) (<= P 1))
           [prob P]
           (error "fault-proxy: prob requires a number in 0..1")))

(define min-bytes
  N -> (if (non-neg-int? N)
           [min-bytes N]
           (error "fault-proxy: min-bytes requires a non-negative integer")))

(define max-bytes
  N -> (if (non-neg-int? N)
           [max-bytes N]
           (error "fault-proxy: max-bytes requires a non-negative integer")))

(define prefix
  S -> (if (string? S)
           [prefix (shen-jit.string->bytes S)]
           (error "fault-proxy: prefix requires a string")))

(define all
  Ms -> [all Ms])

(define pred
  Fn -> [pred Fn])

(define pass -> [pass])
(define drop -> [drop])

(define delay
  Ms -> (if (non-neg-int? Ms)
            [delay Ms]
            (error "fault-proxy: delay requires milliseconds >= 0")))

(define jitter
  Min Max -> (if (and (non-neg-int? Min) (non-neg-int? Max) (<= Min Max))
                 [jitter Min Max]
                 (error "fault-proxy: jitter requires 0 <= min <= max")))

(define duplicate
  Count GapMs -> (if (and (non-neg-int? Count) (>= Count 1) (non-neg-int? GapMs))
                     [duplicate Count GapMs]
                     (error "fault-proxy: duplicate requires count >= 1 and gap >= 0")))

(define reorder -> [reorder])

(define corrupt-byte
  At Val -> (if (and (non-neg-int? At) (non-neg-int? Val) (<= Val 255))
                [corrupt-byte At Val]
                (error "fault-proxy: corrupt-byte requires offset >= 0 and byte 0..255")))

(define truncate
  N -> (if (non-neg-int? N)
           [truncate N]
           (error "fault-proxy: truncate requires length >= 0")))

(define trickle
  ChunkBytes IntervalMs ->
    (if (and (non-neg-int? ChunkBytes) (> ChunkBytes 0) (non-neg-int? IntervalMs))
        [trickle ChunkBytes IntervalMs]
        (error "fault-proxy: trickle requires chunk bytes >= 1 and interval >= 0")))

(define close-after
  N -> (if (non-neg-int? N)
           [close-after N]
           (error "fault-proxy: close-after requires byte count >= 0")))

(define reset-after
  N -> (if (non-neg-int? N)
           [reset-after N]
           (error "fault-proxy: reset-after requires byte count >= 0")))

\\ HTTP route matchers and actions.
(define any-http -> [http-any])

(define upper-ascii
  S -> (let B (shen-jit.string->bytes S)
            Len (shen-jit.bytes-length B)
            Out (shen-jit.bytes Len)
         (do (upper-ascii-loop B Out 0 Len)
             (shen-jit.bytes->string Out 0 Len))))

(define upper-ascii-loop
  _ _ At End -> true where (= At End)
  B Out At End ->
    (let C (shen-jit.u8 B At)
         U (if (and (>= C 97) (<= C 122)) (- C 32) C)
      (do (shen-jit.u8! Out At U)
          (upper-ascii-loop B Out (+ At 1) End))))

(define lower-ascii
  S -> (bytes.lower S))

(define method
  M -> (if (string? M)
           [http-method (upper-ascii M)]
           (error "fault-proxy: method requires a string")))

(define path
  P -> (if (string? P)
           [http-path P]
           (error "fault-proxy: path requires a string")))

(define path-prefix
  P -> (if (string? P)
           [http-path-prefix P]
           (error "fault-proxy: path-prefix requires a string")))

(define header
  Name Val -> (if (and (string? Name) (string? Val))
                  [http-header (lower-ascii Name) Val]
                  (error "fault-proxy: header requires two strings")))

(define http-all
  Ms -> [http-all (map (fn norm-http-route) Ms)])

(define get P -> (http-all [(method "GET") (path P)]))
(define post P -> (http-all [(method "POST") (path P)]))
(define put P -> (http-all [(method "PUT") (path P)]))
(define delete P -> (http-all [(method "DELETE") (path P)]))

(define respond
  Status Body -> (respond-with Status [] Body))

(define respond-with
  Status Headers Body ->
    (if (and (non-neg-int? Status) (>= Status 100) (<= Status 599) (string? Body))
        [http-respond Status Headers Body]
        (error "fault-proxy: respond requires status 100..599 and string body")))

(define set-status
  Status Reason ->
    (if (and (non-neg-int? Status) (>= Status 100) (<= Status 599) (string? Reason))
        [http-set-status Status Reason]
        (error "fault-proxy: set-status requires status 100..599 and reason string")))

(define set-header
  Name Val -> (if (and (string? Name) (string? Val))
                  [http-set-header Name Val]
                  (error "fault-proxy: set-header requires two strings")))

(define remove-header
  Name -> (if (string? Name)
              [http-remove-header (lower-ascii Name)]
              (error "fault-proxy: remove-header requires a string")))

(define set-req-header
  Name Val -> (if (and (string? Name) (string? Val))
                  [http-set-req-header Name Val]
                  (error "fault-proxy: set-req-header requires two strings")))

(define remove-req-header
  Name -> (if (string? Name)
              [http-remove-req-header (lower-ascii Name)]
              (error "fault-proxy: remove-req-header requires a string")))

(define norm-http-route
  any -> [http-any]
  [http-any] -> [http-any]
  [http-method M] -> (method M)
  [http-path P] -> (path P)
  [http-path-prefix P] -> (path-prefix P)
  [http-header N V] -> [http-header (lower-ascii N) V]
  [http-all Ms] -> [http-all (map (fn norm-http-route) Ms)]
  Other -> (error "fault-proxy: unknown HTTP route matcher ~S" Other))

(define on-http
  Route Cond Action ->
    [http-rule (norm-http-route Route) (norm-matcher Cond) (norm-action Action)])

(define chain
  Actions -> [chain Actions])

(define on
  Dir Cond Action ->
    [rule (norm-dir Dir) (norm-matcher Cond) (norm-action Action)])

(define norm-matcher
  always -> [always]
  any -> [always]
  [always] -> [always]
  [match-nth N] -> (nth N)
  [nth-in Ns] -> (nth-in Ns)
  [every N] -> (every N)
  [after N] -> (after N)
  [prob P] -> (prob P)
  [min-bytes N] -> (min-bytes N)
  [max-bytes N] -> (max-bytes N)
  [prefix B] -> (if (shen-jit.bytes? B) [prefix B] (prefix B))
  [all Ms] -> [all (map (fn norm-matcher) Ms)]
  [pred F] -> [pred F]
  Other -> (error "fault-proxy: unknown matcher ~S" Other))

(define norm-action
  pass -> [pass]
  drop -> [drop]
  reorder -> [reorder]
  [pass] -> [pass]
  [drop] -> [drop]
  [delay Ms] -> (delay Ms)
  [jitter Min Max] -> (jitter Min Max)
  [duplicate C G] -> (duplicate C G)
  [reorder] -> [reorder]
  [corrupt-byte At Val] -> (corrupt-byte At Val)
  [truncate N] -> (truncate N)
  [trickle B Ms] -> (trickle B Ms)
  [close-after N] -> (close-after N)
  [reset-after N] -> (reset-after N)
  [http-respond S H B] -> (respond-with S H B)
  [http-set-status S R] -> (set-status S R)
  [http-set-header N V] -> (set-header N V)
  [http-remove-header N] -> (remove-header N)
  [http-set-req-header N V] -> (set-req-header N V)
  [http-remove-req-header N] -> (remove-req-header N)
  [chain As] -> [chain (map (fn norm-action) As)]
  Other -> (error "fault-proxy: unknown action ~S" Other))

\\ ---------------------------------------------------------------------------
\\ Rule matching.

(define dir-matches?
  any _ -> true
  RuleDir Dir -> (= RuleDir Dir))

(define bytes-prefix?
  Payload Prefix ->
    (let PLen (shen-jit.bytes-length Prefix)
      (if (< (shen-jit.bytes-length Payload) PLen)
          false
          (bytes-prefix-at? Payload Prefix 0 PLen))))

(define bytes-prefix-at?
  _ _ At End -> true where (= At End)
  Payload Prefix At End ->
    (if (= (shen-jit.u8 Payload At) (shen-jit.u8 Prefix At))
        (bytes-prefix-at? Payload Prefix (+ At 1) End)
        false))

(define matcher-holds?
  [always] _ _ _ _ _ -> true
  [match-nth N] _ Seq _ _ _ -> (= Seq N)
  [nth-in Ns] _ Seq _ _ _ -> (element? Seq Ns)
  [every N] _ Seq _ _ _ -> (= (shen-jit.remainder Seq N) 0)
  [after N] _ Seq _ _ _ -> (> Seq N)
  [prob P] _ _ _ _ Rng -> (< (rng-float Rng) P)
  [min-bytes N] _ _ _ Payload _ -> (>= (shen-jit.bytes-length Payload) N)
  [max-bytes N] _ _ _ Payload _ -> (<= (shen-jit.bytes-length Payload) N)
  [prefix Prefix] _ _ _ Payload _ -> (bytes-prefix? Payload Prefix)
  [pred F] Dir Seq Client Payload _ -> (F Dir Seq Client Payload)
  [all []] _ _ _ _ _ -> true
  [all [M | Rest]] Dir Seq Client Payload Rng ->
    (if (matcher-holds? M Dir Seq Client Payload Rng)
        (matcher-holds? [all Rest] Dir Seq Client Payload Rng)
        false)
  M _ _ _ _ _ -> (error "fault-proxy: unknown matcher ~S" M))

(define eval-rules
  [] _ _ _ _ _ _ -> [pass]
  [[rule RDir Cond Action] | Rest] Dir DirSeq TotalSeq Client Payload Rng ->
    (let Seq (if (= RDir any) TotalSeq DirSeq)
      (if (and (dir-matches? RDir Dir)
               (matcher-holds? Cond Dir Seq Client Payload Rng))
          Action
          (eval-rules Rest Dir DirSeq TotalSeq Client Payload Rng)))
  [Rule | _] _ _ _ _ _ _ -> (error "fault-proxy: ~S is not a rule" Rule))

\\ ---------------------------------------------------------------------------
\\ Payload mutations and action planning.

(define copy-bytes-exact
  B -> (let Len (shen-jit.bytes-length B)
         (shen-jit.copy-bytes (shen-jit.bytes Len) 0 B 0 Len)))

(define mutate-corrupt
  B At Val ->
    (let Len (shen-jit.bytes-length B)
      (if (>= At Len)
          B
          (let Out (copy-bytes-exact B)
            (do (shen-jit.u8! Out At Val) Out)))))

(define mutate-truncate
  B N ->
    (let Len (shen-jit.bytes-length B)
      (if (<= Len N)
          B
          (shen-jit.copy-bytes (shen-jit.bytes N) 0 B 0 N))))

(define flatten-actions
  [chain As] -> (flatten-list As)
  A -> [A])

(define flatten-list
  [] -> []
  [A | Rest] -> (append (flatten-actions A) (flatten-list Rest)))

\\ Plan an action into:
\\   [drop ActionLabel ExtraJsonFields]
\\   [reorder OutPayload ActionLabel ExtraJsonFields]
\\   [deliver [[DueMs OutPayload] ...] ActionLabel ExtraJsonFields]
(define plan-action
  Action Payload Now Rng ->
    (plan-steps (flatten-actions Action) Payload false 0 1 0 false [] Now Rng))

(define plan-steps
  [] Payload true _ _ _ _ Names _ _ ->
    [drop (join-names (reverse Names) "drop") []]
  [] Payload false _ _ _ true Names _ _ ->
    [reorder Payload (join-names (reverse Names) "reorder") []]
  [] Payload false DelayMs Copies GapMs false Names Now _ ->
    (let Sends (build-copies Payload (+ Now DelayMs) Copies GapMs)
         Label (join-names (reverse Names) "pass")
         Extra (plan-extra DelayMs Copies GapMs)
      [deliver Sends Label Extra])
  [[pass] | Rest] Payload Drop? DelayMs Copies GapMs Reorder? Names Now Rng ->
    (plan-steps Rest Payload Drop? DelayMs Copies GapMs Reorder? Names Now Rng)
  [[drop] | Rest] Payload _ DelayMs Copies GapMs Reorder? Names Now Rng ->
    (plan-steps Rest Payload true DelayMs Copies GapMs Reorder? ["drop" | Names] Now Rng)
  [[delay Ms] | Rest] Payload Drop? DelayMs Copies GapMs Reorder? Names Now Rng ->
    (plan-steps Rest Payload Drop? (+ DelayMs Ms) Copies GapMs Reorder? ["delay" | Names] Now Rng)
  [[jitter Min Max] | Rest] Payload Drop? DelayMs Copies GapMs Reorder? Names Now Rng ->
    (let Add (rng-range Rng Min Max)
      (plan-steps Rest Payload Drop? (+ DelayMs Add) Copies GapMs Reorder? ["jitter" | Names] Now Rng))
  [[duplicate C G] | Rest] Payload Drop? DelayMs _ _ Reorder? Names Now Rng ->
    (plan-steps Rest Payload Drop? DelayMs C G Reorder? ["duplicate" | Names] Now Rng)
  [[reorder] | Rest] Payload Drop? DelayMs Copies GapMs _ Names Now Rng ->
    (plan-steps Rest Payload Drop? DelayMs Copies GapMs true ["reorder" | Names] Now Rng)
  [[corrupt-byte At Val] | Rest] Payload Drop? DelayMs Copies GapMs Reorder? Names Now Rng ->
    (plan-steps Rest (mutate-corrupt Payload At Val) Drop? DelayMs Copies GapMs Reorder? ["corrupt" | Names] Now Rng)
  [[truncate N] | Rest] Payload Drop? DelayMs Copies GapMs Reorder? Names Now Rng ->
    (plan-steps Rest (mutate-truncate Payload N) Drop? DelayMs Copies GapMs Reorder? ["truncate" | Names] Now Rng)
  [Other | _] _ _ _ _ _ _ _ _ _ ->
    (error "fault-proxy: action ~S is not supported on UDP" Other))

\\ Plan an action for one direction of a TCP connection (pure data, crosses isolates):
\\   [DelayMs TrickleBytes TrickleMs CloseAfter ResetAfter Corrupts Label ExtraJsonFields]
(define plan-tcp-action
  Action Rng ->
    (plan-tcp-steps (flatten-actions Action) 0 0 0 [] [] [] [] Rng))

(define plan-tcp-steps
  [] DelayMs TBytes TMs CloseN ResetN Corrupts Names _ ->
    (let Label (join-names (reverse Names) "pass")
         Extra (plan-tcp-extra DelayMs TBytes TMs CloseN ResetN)
      [DelayMs TBytes TMs CloseN ResetN (reverse Corrupts) Label Extra])
  [[pass] | Rest] DelayMs TBytes TMs CloseN ResetN Corrupts Names Rng ->
    (plan-tcp-steps Rest DelayMs TBytes TMs CloseN ResetN Corrupts Names Rng)
  [[drop] | Rest] DelayMs TBytes TMs CloseN _ Corrupts Names Rng ->
    (plan-tcp-steps Rest DelayMs TBytes TMs CloseN 0 Corrupts ["drop" | Names] Rng)
  [[delay Ms] | Rest] DelayMs TBytes TMs CloseN ResetN Corrupts Names Rng ->
    (plan-tcp-steps Rest (+ DelayMs Ms) TBytes TMs CloseN ResetN Corrupts ["delay" | Names] Rng)
  [[jitter Min Max] | Rest] DelayMs TBytes TMs CloseN ResetN Corrupts Names Rng ->
    (let Add (rng-range Rng Min Max)
      (plan-tcp-steps Rest (+ DelayMs Add) TBytes TMs CloseN ResetN Corrupts ["jitter" | Names] Rng))
  [[trickle B Ms] | Rest] DelayMs _ _ CloseN ResetN Corrupts Names Rng ->
    (plan-tcp-steps Rest DelayMs B Ms CloseN ResetN Corrupts ["trickle" | Names] Rng)
  [[close-after N] | Rest] DelayMs TBytes TMs _ ResetN Corrupts Names Rng ->
    (plan-tcp-steps Rest DelayMs TBytes TMs N ResetN Corrupts ["close-after" | Names] Rng)
  [[reset-after N] | Rest] DelayMs TBytes TMs CloseN _ Corrupts Names Rng ->
    (plan-tcp-steps Rest DelayMs TBytes TMs CloseN N Corrupts ["reset-after" | Names] Rng)
  [[corrupt-byte At Val] | Rest] DelayMs TBytes TMs CloseN ResetN Corrupts Names Rng ->
    (plan-tcp-steps Rest DelayMs TBytes TMs CloseN ResetN [[At Val] | Corrupts] ["corrupt" | Names] Rng)
  [[truncate N] | Rest] DelayMs TBytes TMs _ ResetN Corrupts Names Rng ->
    (plan-tcp-steps Rest DelayMs TBytes TMs N ResetN Corrupts ["truncate" | Names] Rng)
  [Other | _] _ _ _ _ _ _ _ _ ->
    (error "fault-proxy: action ~S is not supported on TCP streams" Other))

(define plan-tcp-extra
  DelayMs TBytes TMs CloseN ResetN ->
    (let E1 (if (empty? ResetN) [] [["reset_after" ResetN]])
         E2 (if (empty? CloseN) E1 [["close_after" CloseN] | E1])
         E3 (if (> TBytes 0) [["trickle_bytes" TBytes] ["trickle_ms" TMs] | E2] E2)
      (if (> DelayMs 0) [["delay_ms" DelayMs] | E3] E3)))

(define build-copies
  _ _ 0 _ -> []
  Payload DueMs Copies GapMs ->
    [[DueMs Payload] | (build-copies Payload (+ DueMs GapMs) (- Copies 1) GapMs)])

(define plan-extra
  DelayMs Copies GapMs ->
    (let E1 (if (> Copies 1) [["copies" Copies] ["gap_ms" GapMs]] [])
      (if (> DelayMs 0) [["delay_ms" DelayMs] | E1] E1)))

(define join-names
  [] Default -> Default
  [X] _ -> X
  [X | Rest] _ -> (cn X (cn "+" (join-names Rest ""))))

\\ ---------------------------------------------------------------------------
\\ Checking rules when a proxy starts, and running them.

\\ Proto's rules, "udp", "tcp" or "http", each checked as its constructors check it and its action
\\ planned once, so that one the protocol cannot do fails as the proxy starts, not at its first
\\ match. A TCP rule matches a connection and an HTTP rule a request, which have no payload.
(define check-rules
  Proto Rules -> (if (or (cons? Rules) (empty? Rules))
                     (do (map (/. Rule (check-rule Proto Rule)) Rules) Rules)
                     (error "fault-proxy: rules must be a list, got ~S" Rules)))

(define check-rule
  "http" [http-rule Route Cond Action]
  -> (do (norm-http-route Route) (check-matcher "http" Cond) (check-action "http" Action))
  "http" Rule -> (error "fault-proxy: ~S is not an HTTP rule: make it with proxy.on-http" Rule)
  Proto [rule Dir Cond Action]
  -> (do (norm-dir Dir) (check-matcher Proto Cond) (check-action Proto Action))
  Proto Rule -> (error "fault-proxy: ~S is not a ~A rule: make it with proxy.on" Rule Proto))

(define check-matcher
  Proto M -> (payload-free Proto (norm-matcher M)))

(define payload-free
  "udp" _ -> true
  Proto [all Ms] -> (do (map (/. M (payload-free Proto M)) Ms) true)
  Proto [Kind | _] -> (error "fault-proxy: ~A looks at a datagram, and ~A rules have none" Kind Proto)
    where (element? Kind [prefix min-bytes max-bytes])
  _ _ -> true)

(define check-action
  "udp" A -> (plan-action (norm-action A) (shen-jit.bytes 0) 0 (rng-make 1))
  "tcp" A -> (plan-tcp-action (norm-action A) (rng-make 1))
  "http" A -> (plan-http-action (norm-action A) (rng-make 1)))

\\ The action of the first rule that holds, from Find. A proxy.pred is the scenario's own code: when
\\ it raises, the error is logged and the traffic passes.
(define rule-action
  Logger StartMs Find
  -> (trap-error (thaw Find)
       (/. E (do (log-event Logger [object ["event" "rule_error"]
                                           ["t_ms" (- (clock.monotonic) StartMs)]
                                           ["error" (error-to-string E)]])
                 [pass]))))

\\ ---------------------------------------------------------------------------
\\ Starting a proxy: its options, control socket and log.

\\ Options, after those the command line gives, which win.
(define proxy-options
  Options -> (append (trap-error (value *cli-overrides*) (/. E [])) Options))

(define opt-get
  _ [] Default -> Default
  Key [[K V] | _] _ -> V where (= Key K)
  Key [_ | Rest] Default -> (opt-get Key Rest Default))

(define endpoint
  Key Opts Spec -> (parse-host-port (opt-get Key Opts Spec)))

\\ [Socket Text] for --control, a listening socket and its address, or [[] ""] without one. Front is
\\ closed when it cannot be opened.
(define open-control
  Opts Front
  -> (let Spec (opt-get control Opts [])
       (if (empty? Spec)
           [[] ""]
           (socket.closing-on-error Front
             (freeze (let CP (parse-host-port Spec)
                          S (socket.listen (hd CP) (hd (tl CP)))
                       [S (format-host-port (hd CP) (socket.port S))]))))))

\\ The log of --log, --quiet or stdout, with Sockets closed when it cannot be opened.
(define open-log
  Opts Sockets -> (closing-all-on-error Sockets
                    (freeze (logger-open (if (opt-get quiet Opts false)
                                             quiet
                                             (opt-get log Opts stdout))))))

(define closing-all-on-error
  [] F -> (thaw F)
  [[] | Rest] F -> (closing-all-on-error Rest F)
  [S | Rest] F -> (socket.closing-on-error S (freeze (closing-all-on-error Rest F))))

(define emit-ready
  Proto Listen Upstream Control
  -> (emit-stdout-json [object ["event" "listening"] ["protocol" Proto] ["listen" Listen]
                               ["upstream" Upstream] | (if (= Control "") [] [["control" Control]])]))

\\ ---------------------------------------------------------------------------
\\ The control endpoint: plain status or stop, or HTTP GET /status or POST /stop.

\\ What a control connection asks, read for at most 200 ms, or "" for nothing.
(define control-request
  Peer -> (trap-error (if (socket.readable? Peer 200) (socket.recv-string Peer 256) "")
                      (/. E "")))

\\ Answers Line on Peer with Status and closes it, giving whether Line asks to stop. A connection
\\ that asked nothing is closed without an answer.
(define answer-control
  Peer Line Status
  -> (let Http? (or (str-starts? Line "GET ") (str-starts? Line "POST "))
          Stop? (or (str-starts? Line "stop") (str-starts? Line "POST /stop"))
          Status? (or (str-starts? Line "status") (str-starts? Line "GET /status"))
          _ (trap-error
              (cases (= Line "") skip
                     Stop? (send-control-reply Peer Http? "200 OK"
                             (encode-json-line [object ["stopping" true]]))
                     Status? (send-control-reply Peer Http? "200 OK" (encode-json-line Status))
                     true (send-control-reply Peer Http? "400 Bad Request"
                            (encode-json-line [object ["error" "unknown command"]])))
              (/. E skip))
          _ (trap-error (socket.close Peer) (/. E skip))
       Stop?))

(define send-control-reply
  Peer Http? StatusLine Body
  -> (if Http?
         (socket.send Peer (make-string "HTTP/1.1 ~Ac#13;c#10;Content-Type: application/jsonc#13;c#10;Content-Length: ~Ac#13;c#10;Connection: closec#13;c#10;c#13;c#10;~A"
                             StatusLine (shen-jit.bytes-length (shen-jit.string->bytes Body)) Body))
         (socket.send Peer Body)))

\\ ---------------------------------------------------------------------------
\\ Sockets.

\\ EAGAIN, and EINTR, which only means to try again.
(define again?
  -> (let Code (shen-jit.errno)
       (or (= Code (socket.by-os 11 35 10035)) (= Code (socket.by-os 4 4 10004)))))

\\ One datagram on a connected socket, an empty one too: socket.send sends nothing for no bytes, and
\\ sendto with an address fails on a connected socket on macOS.
(define send-connected
  S B -> (let Sent (socket.c-send S B (shen-jit.bytes-length B) (socket.send-flags))
           (cases (>= Sent 0) Sent
                  (again?) (do (socket.poll-many [[S (socket.writable-event)]] 100)
                               (send-connected S B))
                  true (socket-error "send" (shen-jit.errno)))))

\\ An error as socket gives one: Windows has no strerror for its socket errors.
(define socket-error
  What Code -> (if (socket.windows?)
                   (error "socket: ~A: error ~A" What Code)
                   (error "socket: ~A: ~A" What (socket.c-strerror Code))))

\\ ---------------------------------------------------------------------------
\\ NDJSON logging (immediate flush on stdout, unbuffered syscall writes to files).

(define encode-json-line
  Obj -> (let V (json.encode Obj [])
           (cn (buffer.string V) "c#10;")))

(define emit-stdout-json
  Obj -> (do (pr (encode-json-line Obj) (stoutput))
             (c-fflush [])
             true))

(define logger-open
  stdout -> [stdout []]
  quiet -> [quiet []]
  Path -> (let Res (io.open-file Path write)
            (logger-opened Path Res)))

(define logger-opened
  _ (:ok Ep) -> [file Ep]
  Path (:err Err) -> (error "fault-proxy: cannot open log ~A: ~A" Path (io.error-message Err)))

(define log-event
  [quiet _] _ -> true
  [stdout _] Obj -> (emit-stdout-json Obj)
  [file Ep] Obj ->
    (let Line (encode-json-line Obj)
         Res (io.write-all Ep (buffer.from-string Line) [])
      (log-written Res)))

(define log-written
  (:ok _) -> true
  (:err Err) -> (error "fault-proxy: log write failed: ~A" (io.error-message Err)))

(define logger-close
  [file Ep] -> (do (io.close Ep) true)
  _ -> true)

)
