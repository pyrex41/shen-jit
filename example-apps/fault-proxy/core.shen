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
  (import struct defstruct)
  (externals [*argv* any blocking both bytes c2u client->upstream control define-foreign idle-ms
    int32 int64 listen log max-buffer max-connections max-head max-queue max-sessions
    max-queue-bytes object pointer quiet reorder-hold-ms rules seed shutdown-grace skip
    stdin-stop stdout transcript transcript-body u2c upstream upstream->client write match-body])
  (shadow delete get nth put)
  (export after all always any-http chain close-after corrupt-byte delay delete
    drop duplicate every get header http http-all jitter main max-bytes method
    min-bytes nth nth-in on on-http pass path path-prefix post pred prefix prob
    put remove-header remove-req-header reorder request reset-after respond respond-with
    replay set-header set-req-header set-status tcp trickle truncate udp)

(define-foreign c-fflush io.file-lib "fflush" (pointer) --> int32)

\\ For --stdin-stop. Windows polls no stdin: a pipe there is peeked at instead.
(define-foreign c-read io.file-lib (if (io.file-windows?) "_read" "read") (int32 bytes int64) --> int64
  blocking)
(define-foreign c-get-std-handle io.file-win "GetStdHandle" (int32) --> int64)
(define-foreign c-get-file-type io.file-win "GetFileType" (int64) --> int32)
(define-foreign c-peek-named-pipe io.file-win "PeekNamedPipe" (int64 pointer int32 pointer bytes pointer)
  --> int32)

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
    (if (and (non-neg-int? Status) (>= Status 200) (<= Status 599) (string? Body))
        [http-respond Status Headers Body]
        (error "fault-proxy: respond requires status 200..599 and string body")))

(define set-status
  Status Reason ->
    (if (and (non-neg-int? Status) (>= Status 200) (<= Status 599) (string? Reason))
        [http-set-status Status Reason]
        (error "fault-proxy: set-status requires status 200..599 and reason string")))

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

\\ Action's delays, trickles, caps and corrupted bytes for the request's bytes, head and body, on
\\ their way to the upstream, where an HTTP action's go to the response.
(define request
  Action -> [http-request (norm-action Action)])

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
  [http-request A] -> (request A)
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
  [] Payload false DelayMs Copies GapMs true Names _ _ ->
    [reorder (build-copies Payload DelayMs Copies GapMs) (join-names (reverse Names) "reorder")
     (plan-extra DelayMs Copies GapMs)]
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

\\ Plan an action for a stream of bytes, one direction of a TCP connection or an HTTP request's or
\\ response's (pure data, crosses isolates):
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

(define plan-label
  [_ _ _ _ _ _ Label _] -> Label)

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
\\ A stream's faults as its bytes go, from a stream plan: its cap, [Kind Limit] with Kind reset,
\\ close or none, and its trickle's interval, which began at win-start with win-bytes gone. TCP's
\\ directions and HTTP's requests and responses each have one.

(defstruct faults
  delay-ms
  trickle-bytes
  trickle-ms
  cap
  corrupts
  (mutable win-start)
  (mutable win-bytes))

(define make-faults
  [DelayMs TBytes TMs CloseN ResetN Corrupts _ _] ->
    (:faults
      delay-ms <- DelayMs
      trickle-bytes <- TBytes
      trickle-ms <- TMs
      cap <- (byte-cap CloseN ResetN)
      corrupts <- Corrupts
      win-start <- 0
      win-bytes <- 0))

(define pass-plan
  -> [0 0 0 [] [] [] "pass" []])

\\ The cap of the sooner of close-after and reset-after, a reset at a tie.
(define byte-cap
  [] [] -> [none 0]
  CloseN [] -> [close CloseN]
  [] ResetN -> [reset ResetN]
  CloseN ResetN -> (if (<= ResetN CloseN) [reset ResetN] [close CloseN]))

\\ How many of Len bytes from offset Off the cap lets through.
(define cap-room
  F Off Len -> (let Cap (faults.cap F)
                    Left (- (hd (tl Cap)) Off)
                 (cases (= (hd Cap) none) Len
                        (<= Left 0) 0
                        (< Len Left) Len
                        true Left)))

\\ Whether the cap ends the stream at offset Off.
(define cap-reached?
  F Off -> (let Cap (faults.cap F)
             (and (not (= (hd Cap) none)) (>= Off (hd (tl Cap))))))

(define cap-reset?
  F -> (= (hd (faults.cap F)) reset))

\\ How many bytes the trickle lets go at Now, or -1 with no trickle: trickle-bytes in each
\\ trickle-ms, however the stream was cut into chunks.
(define allowance
  F Now ->
    (let TBytes (faults.trickle-bytes F)
         Ms (faults.trickle-ms F)
         Start (faults.win-start F)
      (if (= TBytes 0)
          -1
          (do (if (>= Now (+ Start Ms))
                  (do (faults.win-start-> F (next-window Start Ms (faults.win-bytes F) TBytes Now))
                      (faults.win-bytes-> F 0))
                  skip)
              (- TBytes (faults.win-bytes F))))))

\\ Where the interval after the one that began at Start, with Used of its TBytes gone, begins. The
\\ next of a stream held back by the trickle begins where that one ended, so that a wake-up that
\\ came late is made up and the rate holds; after a pause, the first write begins one.
(define next-window
  Start Ms Used TBytes Now -> (if (and (>= Used TBytes) (< Now (+ Start (* 2 Ms))))
                                  (+ Start Ms)
                                  Now))

\\ When the trickle lets more go, once its allowance is spent.
(define next-allowed
  F -> (+ (faults.win-start F) (faults.trickle-ms F)))

(define spent
  F N -> (faults.win-bytes-> F (+ (faults.win-bytes F) N)))

\\ Apply stream-offset byte corruptions to a newly read chunk covering [StartOff, StartOff + Len).
(define apply-stream-corrupts
  Chunk _ _ [] -> Chunk
  Chunk StartOff Len [[At Val] | Rest] ->
    (do (if (and (>= At StartOff) (< At (+ StartOff Len)))
            (shen-jit.u8! Chunk (- At StartOff) Val)
            Chunk)
        (apply-stream-corrupts Chunk StartOff Len Rest)))

\\ Len bytes of Chunk at offset Off of the stream, as the faults corrupt them: a copy where any do.
(define corrupted
  F Chunk Off Len -> (if (empty? (faults.corrupts F))
                         Chunk
                         (apply-stream-corrupts (shen-jit.copy-bytes (shen-jit.bytes Len) 0 Chunk 0 Len)
                           Off Len (faults.corrupts F))))

\\ A reset drops what its socket has yet to send, so one after bytes waits until the other end has
\\ acknowledged them, for a second at most, as a reader slow to take them would lose them. Where the
\\ system does not say, as on Windows, it waits 15 ms, which loopback takes.
(define reset-deadline
  Sock Now -> (if (empty? (unacknowledged Sock)) (+ Now 15) (+ Now 1000)))

(define acknowledged?
  Sock -> (= (unacknowledged Sock) 0))

\\ A socket that has failed has nothing more to wait for.
(define unacknowledged
  Sock -> (trap-error (socket.unacknowledged Sock) (/. E 0)))

\\ ---------------------------------------------------------------------------
\\ Checking rules when a proxy starts, and running them.

\\ The options a protocol takes, beside those every proxy takes. Each is checked as the proxy starts,
\\ as its rules are, for a value of the kind its flag gives.
(define option-keys
  "udp" -> [max-sessions idle-ms max-queue max-queue-bytes reorder-hold-ms]
  "tcp" -> [max-connections max-buffer shutdown-grace]
  "http" -> [max-connections max-head idle-ms shutdown-grace transcript transcript-body]
  "replay" -> [max-connections max-head idle-ms shutdown-grace transcript transcript-body match-body])

(define common-option-keys
  -> [rules listen upstream seed control log quiet stdin-stop])

(define check-options
  _ [] -> true
  Proto [[Key Value] | Rest] -> (do (check-option Proto Key Value) (check-options Proto Rest))
  _ [Opt | _] -> (error "fault-proxy: an option is [Key Value], not ~S" Opt)
  _ Opts -> (error "fault-proxy: options are a list of [Key Value], not ~S" Opts))

\\ The rules and the addresses are checked where they are read.
(define check-option
  _ Key _ -> true where (element? Key [rules listen upstream])
  Proto Key Value -> (check-option-value Key (option-kind Key) Value)
    where (or (element? Key (common-option-keys)) (element? Key (option-keys Proto)))
  Proto Key _ -> (error "fault-proxy: ~A takes no option ~S" Proto Key))

(define option-kind
  reorder-hold-ms -> (hd (tl (flag-info "--reorder-hold")))
  Key -> (hd (tl (flag-info (cn "--" (str Key))))))

(define check-option-value
  _ [uint Max Min] V -> true where (and (integer? V) (>= V Min) (<= V Max))
  Key [uint Max Min] V -> (error "fault-proxy: option ~A must be an integer in ~A..~A, not ~S" Key Min Max V)
  _ text V -> true where (string? V)
  Key text V -> (error "fault-proxy: option ~A must be a string, not ~S" Key V)
  _ none V -> true where (boolean? V)
  Key none V -> (error "fault-proxy: option ~A must be true or false, not ~S" Key V))

\\ The flags that are options of some protocol, as the rules take the rest.
(define options-of
  [] -> []
  [[Key Value] | Flags] -> [[Key Value] | (options-of Flags)]
    where (or (element? Key (common-option-keys)) (element? Key (option-keys "udp"))
              (element? Key (option-keys "tcp")) (element? Key (option-keys "http"))
              (element? Key (option-keys "replay")))
  [_ | Flags] -> (options-of Flags))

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
  Proto M -> (let N (norm-matcher M)
               (do (check-preds N) (payload-free Proto N))))

\\ A predicate named by a symbol is a function of Dir, Seq, Client and Payload. A lambda's arity is
\\ not known until it is called.
(define check-preds
  [all Ms] -> (do (map (fn check-preds) Ms) true)
  [pred F] -> (cases (not (symbol? F)) true
                     (= (arity F) 4) true
                     (= (arity F) -1) (error "fault-proxy: proxy.pred: ~A is not a function" F)
                     true (error "fault-proxy: proxy.pred: ~A must take Dir Seq Client Payload" F))
  _ -> true)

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

\\ Fields says where the responses come from, as status does.
(define emit-ready
  Proto Listen Fields Control
  -> (emit-stdout-json [object ["event" "listening"] ["protocol" Proto] ["listen" Listen]
                               | (append Fields (if (= Control "") [] [["control" Control]]))]))

\\ ---------------------------------------------------------------------------
\\ The control endpoint: plain status, stop or rewind, or HTTP GET /status, POST /stop or
\\ POST /rewind.

\\ What a control connection asks, read for at most 200 ms, or "" for nothing. All of it is read,
\\ to the end of an HTTP head, as a close with bytes unread resets the connection, and the answer
\\ with it.
(define control-request
  Peer -> (trap-error (control-read Peer (+ (clock.monotonic) 200) "" 0) (/. E "")))

(define control-read
  Peer Deadline Text N -> (let Left (- Deadline (clock.monotonic))
                            (if (and (> Left 0) (socket.readable? Peer Left))
                                (let More (control-more Peer Text N)
                                  (if (control-done? More)
                                      (hd More)
                                      (control-read Peer Deadline (hd More) (hd (tl More)))))
                                Text)))

\\ [Text N Ended?]: Text, N bytes long, with what Peer has sent since, and whether it has ended.
(define control-more
  Peer Text N -> (let B (socket.recv Peer 4096)
                      Got (shen-jit.bytes-length B)
                   [(cn Text (shen-jit.bytes->string B 0 Got)) (+ N Got) (= Got 0)]))

\\ Whether a control request has all come, from [Text N Ended?]: an HTTP one at the end of its
\\ head, a plain one at once, and any once it ends or passes 16 KiB.
(define control-done?
  [Text N Ended?] -> (cases (or Ended? (> N 16384)) true
                            (or (str-starts? Text "GET ") (str-starts? Text "POST "))
                              (str-contains-ci? Text "c#13;c#10;c#13;c#10;")
                            (or (str-starts? "GET " Text) (str-starts? "POST " Text)) false
                            true true))

\\ Answers Line on Peer with Status and closes it, giving whether Line asks to stop. Rewind, thawed
\\ when Line asks for it, rewinds a replay and gives its reply, or [] elsewhere. A connection that
\\ asked nothing is closed without an answer.
(define answer-control
  Peer Line Status Rewind
  -> (let Http? (or (str-starts? Line "GET ") (str-starts? Line "POST "))
          Stop? (or (str-starts? Line "stop") (str-starts? Line "POST /stop"))
          Status? (or (str-starts? Line "status") (str-starts? Line "GET /status"))
          Rewind? (or (str-starts? Line "rewind") (str-starts? Line "POST /rewind"))
          _ (trap-error
              (cases (= Line "") skip
                     Stop? (send-control-reply Peer Http? "200 OK"
                             (encode-json-line [object ["stopping" true]]))
                     Status? (send-control-reply Peer Http? "200 OK" (encode-json-line Status))
                     Rewind? (let Reply (thaw Rewind)
                               (if (empty? Reply)
                                   (send-control-reply Peer Http? "400 Bad Request"
                                     (encode-json-line [object ["error" "only a replay rewinds"]]))
                                   (send-control-reply Peer Http? "200 OK" (encode-json-line Reply))))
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

\\ Whether Code says the peer reset the connection, or broke it: ECONNRESET, or EPIPE, which Windows
\\ calls WSAECONNABORTED.
(define reset-error?
  Code -> (or (= Code (socket.by-os 104 54 10054)) (= Code (socket.by-os 32 32 10053))))

\\ The upstream's address in numbers, which each connection or session uses. IPv4 comes first, as
\\ an upstream often listens on IPv4 alone where a name such as localhost gives IPv6 first. It is
\\ resolved once, so that a name with no address fails as the proxy starts.
(define upstream-numeric
  Host Port -> (if (has-colon? Host)
                   (resolve-in "::1" Host Port)
                   (trap-error (resolve-in "127.0.0.1" Host Port)
                               (/. E (resolve-in "::1" Host Port)))))

(define resolve-in
  Loopback Host Port
  -> (let S (socket.udp-bind Loopback 0)
       (socket.closing-on-error S
         (freeze (let Address (socket.udp-resolve S Host Port)
                      _ (socket.close S)
                   (socket.address-host Address))))))

\\ ---------------------------------------------------------------------------
\\ --stdin-stop: a line "stop" on stdin, or its end, stops the proxy, so that one whose test
\\ runner died ends with it.

\\ [Isolate Receiver] of the isolate that watches stdin, or [] without --stdin-stop.
(define watch-stdin
  Opts -> (if (opt-get stdin-stop Opts false)
              (let Ch (channel.new 1)
                [(isolate.spawn stdin-worker [(channel.sender Ch)]) Ch])
              []))

\\ Waits in slices of 100 ms, so that a kill reaches it. macOS polls no device, a terminal or
\\ /dev/null, and reads it instead. Windows peeks at a pipe, FILE_TYPE_PIPE, and reads anything
\\ else, a file, NUL or a console, as macOS does.
(define stdin-worker
  [Out] -> (cases (not (socket.windows?)) (stdin-poll Out)
                  (= (c-get-file-type (c-get-std-handle -10)) 3)
                    (stdin-peek (c-get-std-handle -10) (shen-jit.bytes 4) (channel.new 1) Out)
                  true (stdin-read-all Out)))

(define stdin-poll
  Out -> (if (empty? (socket.poll-many [[0 (socket.readable-event)]] 100))
             (stdin-poll Out)
             (stdin-read Out (freeze (stdin-poll Out)))))

\\ PeekNamedPipe fails once the writer has closed the pipe.
(define stdin-peek
  H Avail Wait Out -> (cases (= (c-peek-named-pipe H [] 0 [] Avail []) 0) (channel.send Out stop)
                             (> (shen-jit.u32 Avail 0) 0)
                               (stdin-read Out (freeze (stdin-peek H Avail Wait Out)))
                             true (do (channel.wait-any [Wait] 100)
                                      (stdin-peek H Avail Wait Out))))

(define stdin-read-all
  Out -> (stdin-read Out (freeze (stdin-read-all Out))))

\\ Its end, a line "stop" or an error stops the proxy; anything else goes on with Next.
(define stdin-read
  Out Next -> (let B (shen-jit.bytes 256)
                   N (c-read 0 B 256)
                (cases (= N 0) (channel.send Out stop)
                       (> N 0) (if (str-starts? (shen-jit.bytes->string B 0 N) "stop")
                                   (channel.send Out stop)
                                   (thaw Next))
                       (again?) (thaw Next)
                       true (channel.send Out stop))))

(define stdin-ended?
  [] -> false
  [_ Ch] -> (chan-ready? Ch))

(define stdin-channel
  [] -> []
  [_ Ch] -> Ch)

(define end-stdin-watch
  [] -> true
  [Iso Ch] -> (do (trap-error (isolate.kill Iso) (/. E skip))
                  (trap-error (channel.close Ch) (/. E skip))
                  true))

\\ An error as socket gives one: Windows has no strerror for its socket errors.
(define socket-error
  What Code -> (error (socket-error-text What Code)))

(define socket-error-text
  What Code -> (if (socket.windows?)
                   (make-string "socket: ~A: error ~A" What Code)
                   (make-string "socket: ~A: ~A" What (socket.c-strerror Code))))

\\ ---------------------------------------------------------------------------
\\ NDJSON logging (immediate flush on stdout, unbuffered syscall writes to files).

(define encode-json-line
  Obj -> (let V (json.encode Obj [])
           (cn (buffer.string V) "c#10;")))

\\ Whether Obj went out: a write fails once whoever read stdout has closed it.
(define emit-stdout-json
  Obj -> (trap-error (do (pr (encode-json-line Obj) (stoutput))
                         (= (c-fflush []) 0))
                     (/. E false)))

\\ The stdout log holds a vector whose one element says whether stdout has failed: the proxy then
\\ stops, as a log that no one reads leaves a proxy that no one controls.
(define logger-open
  stdout -> [stdout (vector-> (vector 1) 1 false)]
  quiet -> [quiet []]
  Path -> (let Res (io.open-file Path write)
            (logger-opened Path Res)))

\\ The bytes of a transcript, for replay.
(define transcript-read
  _ (:ok View) -> View
  Path (:err Err) -> (error "fault-proxy: cannot read ~A: ~A" Path (io.error-message Err)))

(define logger-opened
  _ (:ok Ep) -> [file Ep]
  Path (:err Err) -> (error "fault-proxy: cannot open ~A: ~A" Path (io.error-message Err)))

(define log-event
  [quiet _] _ -> true
  [stdout Broken] _ -> true where (<-vector Broken 1)
  [stdout Broken] Obj -> (if (emit-stdout-json Obj) true (do (vector-> Broken 1 true) true))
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

(define log-broken?
  [stdout Broken] -> (<-vector Broken 1)
  _ -> false)

)
