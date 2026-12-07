\\ HTTP/1.1 pass-through fault-injection proxy over lib/socket.shen, isolates and channels.
\\ Preserves exact wire bytes on pass (including chunked encoding boundaries and trailers),
\\ supports RFC 9112 s6.3 body framing (HEAD, 1xx, 204, 304, Content-Length, chunked, close),
\\ keep-alive connections, Expect: 100-continue, protocol upgrades (101, then bytes both ways),
\\ stateful per-route rules in the main isolate, synthetic responses, header/status mutations,
\\ trickle/delay/corrupt/close-after/reset-after, raw-TCP fallback, and transcripts of exchanges.

(shen.x.namespace proxy
  (use bytes)
  (use clock)
  (use http)
  (use json)
  (use shen-jit)
  (use socket)
  (import struct defstruct)
  (externals [any c2u client->upstream control down ended idle-ms killed listen log
    max-buffer max-connections max-head normal object quiet ready rules seed
    shutdown-grace skip stdin-stop stdout timeout u2c upstream upstream->client])

\\ ---------------------------------------------------------------------------
\\ Buffered socket reader (interruptible by StopRecv every 50 ms).

\\ Side is the connection whose request body goes to the upstream as this buffer, the upstream's,
\\ waits for its response, or []. Deadline is when a read gives up, or 0 for never.
(defstruct hbuf
  sock
  (mutable data)
  (mutable pos)
  (mutable len)
  (mutable eof)
  (mutable side)
  (mutable deadline))

(define make-hbuf
  Sock -> (:hbuf sock <- Sock data <- (shen-jit.bytes 0) pos <- 0 len <- 0 eof <- false
                 side <- [] deadline <- 0))

(define hbuf-avail
  HB -> (- (hbuf.len HB) (hbuf.pos HB)))

(define hbuf-remaining-bytes
  HB -> (let Avail (hbuf-avail HB)
          (if (= Avail 0)
              (shen-jit.bytes 0)
              (shen-jit.copy-bytes (shen-jit.bytes Avail) 0 (hbuf.data HB) (hbuf.pos HB) Avail))))

(define hbuf-consume
  HB N -> (hbuf.pos-> HB (+ (hbuf.pos HB) N)))

(define hbuf-late?
  HB -> (and (> (hbuf.deadline HB) 0) (>= (clock.monotonic) (hbuf.deadline HB))))

\\ Fill HB with new bytes from HB.sock. Returns ok, eof, stopped, timeout, reset, error, or client
\\ when the request body pumped beside it fails, as hconn.body then says.
(define hbuf-fill
  HB StopRecv ->
    (cond ((hbuf.eof HB) eof)
          ((chan-ready? StopRecv) stopped)
          (true (hbuf-fill-loop HB StopRecv (shen-jit.bytes 16384)))))

(define hbuf-fill-loop
  HB StopRecv Scratch ->
    (let Pumped (pump-side (hbuf.side HB))
      (cases (chan-ready? StopRecv) stopped
             (not (= Pumped ok)) Pumped
             (hbuf-late? HB) timeout
             true
               (let Got (socket.c-recv (hbuf.sock HB) Scratch 16384 0)
                    Code (shen-jit.errno)
                 (cases (> Got 0)
                          (do (hbuf.data-> HB Scratch)
                              (hbuf.pos-> HB 0)
                              (hbuf.len-> HB Got)
                              ok)
                        (= Got 0) (do (hbuf.eof-> HB true) eof)
                        (again?)
                          (do (socket.poll-many [[(hbuf.sock HB) (socket.readable-event)]
                                                 | (side-entries (hbuf.side HB))]
                                                (side-timeout (hbuf.side HB)))
                              (hbuf-fill-loop HB StopRecv Scratch))
                        true (do (hbuf.eof-> HB true) (if (reset-error? Code) reset error)))))))

\\ ---------------------------------------------------------------------------
\\ Incremental HTTP/1.1 head scanner through CRLFCRLF (13 10 13 10).
\\ Returns [ok RawHeadBytes], [eof], [stopped], [error], or [malformed RawBytesSoFar].

(define concat-chunks
  Chunks Total ->
    (let Out (shen-jit.bytes Total)
      (do (copy-chunks-into Out 0 Chunks) Out)))

(define copy-chunks-into
  _ _ [] -> true
  Out At [C | Rest] ->
    (let N (shen-jit.bytes-length C)
      (do (shen-jit.copy-bytes Out At C 0 N)
          (copy-chunks-into Out (+ At N) Rest))))

\\ Scan B[At..End) with CRLF state (0..3), returning [Status Count NextState]
\\ where Status is more, done, limit, or bad.
(define scan-head-bytes
  _ At End State _ Count -> [more Count State] where (= At End)
  _ _ _ _ 0 Count -> [limit Count 0]
  B At End State Left Count ->
    (let Byte (shen-jit.u8 B At)
         N (+ Count 1)
         NeedsLF (or (= State 1) (= State 3))
      (cases (and NeedsLF (not (= Byte 10))) [bad N State]
             (and (= Byte 10) (not NeedsLF)) [bad N State]
             (or (= Byte 127) (and (< Byte 32) (not (element? Byte [9 10 13])))) [bad N State]
             (and (= State 3) (= Byte 10)) [done N 4]
             true
               (let Next (cases (= Byte 13) (if (= State 2) 3 1)
                                (= Byte 10) 2
                                true 0)
                 (scan-head-bytes B (+ At 1) End Next (- Left 1) N)))))

\\ Request is true for a client's request, whose empty lines before it are skipped, and whose first
\\ line must be a request line: what is not HTTP is known at its first line, or its first bytes.
(define read-http-head
  HB MaxHead StopRecv Request ->
    (read-head-loop HB MaxHead StopRecv 0 0 [] (not Request)))

(define read-head-loop
  HB MaxHead StopRecv State Used Acc Checked ->
    (cases (and (= Used 0) (not Checked) (skip-empty-lines HB))
             (read-head-loop HB MaxHead StopRecv State Used Acc Checked)
           (> (hbuf-avail HB) 0)
             (let B (hbuf.data HB)
                  Pos (hbuf.pos HB)
                  End (hbuf.len HB)
                  Res (scan-head-bytes B Pos End State (- MaxHead Used) 0)
                  Status (hd Res)
                  Count (hd (tl Res))
                  NextState (hd (tl (tl Res)))
                  Part (shen-jit.copy-bytes (shen-jit.bytes Count) 0 B Pos Count)
                  _ (hbuf-consume HB Count)
                  NewAcc (if (> Count 0) [Part | Acc] Acc)
                  NewUsed (+ Used Count)
                  LineDone (or Checked (< (bytes.find Part 0 Count 10) Count))
               (cases (= Status done)
                        [ok (concat-chunks (reverse NewAcc) NewUsed)]
                      (and (= Status more) (or Checked (not LineDone)))
                        (read-head-loop HB MaxHead StopRecv NextState NewUsed NewAcc Checked)
                      (= Status more)
                        (let SoFar (concat-chunks (reverse NewAcc) NewUsed)
                          (if (request-line? SoFar)
                              (read-head-loop HB MaxHead StopRecv NextState NewUsed [SoFar] true)
                              [malformed SoFar]))
                      (= Status limit) [limit (concat-chunks (reverse NewAcc) NewUsed)]
                      true
                        [malformed (concat-chunks (reverse NewAcc) NewUsed)]))
           true
             (let Filled (hbuf-fill HB StopRecv)
               (cases (= Filled ok) (read-head-loop HB MaxHead StopRecv State Used Acc Checked)
                      (and (= Filled eof) (> Used 0)) [malformed (concat-chunks (reverse Acc) Used)]
                      true [Filled]))))

\\ Consumes the CR and LF bytes at the front of HB, as a server may skip empty lines before a
\\ request; true when it took any.
(define skip-empty-lines
  HB -> (if (and (> (hbuf-avail HB) 0)
                 (element? (shen-jit.u8 (hbuf.data HB) (hbuf.pos HB)) [10 13]))
            (do (hbuf-consume HB 1) (skip-empty-lines HB) true)
            false))

(define request-line?
  Raw -> (let LineEnd (find-crlf Raw 0 (shen-jit.bytes-length Raw))
           (and (> LineEnd 0) (= (hd (parse-request-line Raw LineEnd)) ok))))

\\ Whether Raw starts as a request does: with a request line, or, before its first line ends, with a
\\ method and a space.
(define request-start?
  Raw -> (let Len (shen-jit.bytes-length Raw)
              Sp (bytes.find Raw 0 Len 32)
           (if (> (find-crlf Raw 0 Len) 0)
               (request-line? Raw)
               (and (> Sp 0) (< Sp Len) (http.token-range? Raw 0 Sp)))))

\\ ---------------------------------------------------------------------------
\\ Start-line and header parsing (preserving raw bytes for verbatim pass-through).

(define find-crlf
  B At End ->
    (if (>= (+ At 1) End)
        -1
        (let Cr (bytes.find B At End 13)
          (if (and (< (+ Cr 1) End) (= (shen-jit.u8 B (+ Cr 1)) 10))
              Cr
              (if (< (+ Cr 1) End) (find-crlf B (+ Cr 1) End) -1)))))

\\ Parse request head: returns [ok Method Target Path Version Headers] or [bad].
(define parse-request-head
  Raw ->
    (let Len (shen-jit.bytes-length Raw)
         LineEnd (find-crlf Raw 0 Len)
         Line (if (<= LineEnd 0) [bad] (parse-request-line Raw LineEnd))
      (if (= (hd Line) bad)
          [bad]
          (let Headers (parse-header-lines Raw (+ LineEnd 2) (- Len 2) [])
            (if (= Headers bad)
                [bad]
                (append Line [Headers]))))))

\\ The request line that ends at LineEnd: [ok Method Target Path Version] or [bad].
(define parse-request-line
  Raw LineEnd ->
    (let Sp1 (bytes.find Raw 0 LineEnd 32)
         Sp2 (if (< (+ Sp1 1) LineEnd) (bytes.find Raw (+ Sp1 1) LineEnd 32) LineEnd)
      (if (or (<= Sp1 0) (>= Sp2 LineEnd) (not (http.token-range? Raw 0 Sp1)))
          [bad]
          (let Method (shen-jit.bytes->string Raw 0 Sp1)
               TargetStart (+ Sp1 1)
               TargetLen (- Sp2 TargetStart)
               VerStart (+ Sp2 1)
               Version (shen-jit.bytes->string Raw VerStart (- LineEnd VerStart))
            (if (or (= TargetLen 0) (not (or (= Version "HTTP/1.1") (= Version "HTTP/1.0"))))
                [bad]
                (let QAt (bytes.find Raw TargetStart Sp2 63)
                     PathEnd (if (< QAt Sp2) QAt Sp2)
                  [ok Method (shen-jit.bytes->string Raw TargetStart TargetLen)
                   (shen-jit.bytes->string Raw TargetStart (- PathEnd TargetStart)) Version]))))))

\\ Parse response head: returns [ok Version Status Reason Headers] or [bad].
(define parse-response-head
  Raw ->
    (let Len (shen-jit.bytes-length Raw)
         LineEnd (find-crlf Raw 0 Len)
      (if (< LineEnd 12)
          [bad]
          (let Version (shen-jit.bytes->string Raw 0 8)
            (if (or (not (or (= Version "HTTP/1.1") (= Version "HTTP/1.0")))
                    (not (= (shen-jit.u8 Raw 8) 32)))
                [bad]
                (let Status (bytes.decimal Raw 9 12 599)
                  (if (or (< Status 100)
                          (and (> LineEnd 12) (not (= (shen-jit.u8 Raw 12) 32))))
                      [bad]
                      (let Reason (if (> LineEnd 13)
                                      (shen-jit.bytes->string Raw 13 (- LineEnd 13))
                                      "")
                           Headers (parse-header-lines Raw (+ LineEnd 2) (- Len 2) [])
                        (if (= Headers bad)
                            [bad]
                            [ok Version Status Reason Headers])))))))))

(define parse-header-lines
  _ At End Acc -> (reverse Acc) where (>= At End)
  Raw At End Acc ->
    (let LineEnd (find-crlf Raw At (+ End 2))
      (if (< LineEnd At)
          bad
          (if (= LineEnd At)
              (reverse Acc)
              (let Colon (http.field-colon Raw At LineEnd)
                (if (< Colon 0)
                    bad
                    (let OrigName (shen-jit.bytes->string Raw At (- Colon At))
                         LowerName (bytes.lower OrigName)
                         Val (http.field-value Raw (+ Colon 1) LineEnd)
                      (parse-header-lines Raw (+ LineEnd 2) End
                        [[LowerName OrigName Val] | Acc]))))))))

(define header-values
  _ [] -> []
  Name [[L _ V] | Rest] -> [V | (header-values Name Rest)] where (= Name L)
  Name [_ | Rest] -> (header-values Name Rest))

(define str-contains-ci?
  Haystack Needle ->
    (let HB (shen-jit.string->bytes (bytes.lower Haystack))
         NB (shen-jit.string->bytes (bytes.lower Needle))
         HL (shen-jit.bytes-length HB)
         NL (shen-jit.bytes-length NB)
      (bytes-contains-at? HB HL NB NL 0)))

(define bytes-contains-at?
  _ HL _ NL At -> false where (> (+ At NL) HL)
  HB HL NB NL At ->
    (if (bytes-match-at? HB At NB 0 NL)
        true
        (bytes-contains-at? HB HL NB NL (+ At 1))))

(define bytes-match-at?
  _ _ _ I NL -> true where (= I NL)
  HB HAt NB I NL ->
    (if (= (shen-jit.u8 HB (+ HAt I)) (shen-jit.u8 NB I))
        (bytes-match-at? HB HAt NB (+ I 1) NL)
        false))

(define headers-chunked?
  Headers -> (any-contains? (header-values "transfer-encoding" Headers) "chunked"))

(define any-contains?
  [] _ -> false
  [V | Rest] Needle -> (if (str-contains-ci? V Needle) true (any-contains? Rest Needle)))

\\ The Content-Length, [] for none, or -1 when it is not one number, as in two fields that differ.
(define headers-content-length
  Headers ->
    (let Vs (header-values "content-length" Headers)
      (if (empty? Vs) [] (same-length (map (fn content-length-value) Vs)))))

(define content-length-value
  V -> (let B (shen-jit.string->bytes V)
            N (bytes.decimal B 0 (shen-jit.bytes-length B) 1000000000000)
         (if (< N 0) -1 N)))

(define same-length
  [N] -> N
  [N N | Rest] -> (same-length [N | Rest])
  _ -> -1)

(define headers-close?
  Headers Version ->
    (let ConnVs (header-values "connection" Headers)
      (cond ((any-contains? ConnVs "close") true)
            ((= Version "HTTP/1.0") (not (any-contains? ConnVs "keep-alive")))
            (true false))))

(define request-body-framing
  Headers ->
    (cond ((headers-chunked? Headers) [chunked])
          (true (let CL (headers-content-length Headers)
                  (cases (empty? CL) [none]
                         (< CL 0) [bad]
                         (= CL 0) [none]
                         true [fixed CL])))))

(define response-body-framing
  ReqMethod Status Headers ->
    (cond ((= Status 101) [upgrade])
          ((and (>= Status 100) (< Status 200)) [interim])
          ((or (= ReqMethod "HEAD") (= Status 204) (= Status 304)) [none])
          ((headers-chunked? Headers) [chunked])
          (true (let CL (headers-content-length Headers)
                  (cases (empty? CL) [close]
                         (< CL 0) [bad]
                         (= CL 0) [none]
                         true [fixed CL])))))

\\ Rewrite head bytes only when mutations are configured; otherwise return Raw verbatim.
(define rewrite-head
  Raw [] [] [] _ _ -> Raw
  Raw StatusEdit SetHeaders RemHeaders OrigStartLine OrigHeaders ->
    (let StartLine (if (empty? StatusEdit)
                       OrigStartLine
                       (make-string "HTTP/1.1 ~A ~A" (hd StatusEdit) (hd (tl StatusEdit))))
         SetLowers (map (/. P (bytes.lower (hd P))) SetHeaders)
         DropSet (append RemHeaders SetLowers)
         Kept (filter-headers OrigHeaders DropSet)
         AllLines (append (map (/. H (make-string "~A: ~A" (hd (tl H)) (hd (tl (tl H))))) Kept)
                          (map (/. P (make-string "~A: ~A" (hd P) (hd (tl P)))) SetHeaders))
         Text (join-crlf [StartLine | AllLines])
      (shen-jit.string->bytes (cn Text "c#13;c#10;c#13;c#10;"))))

(define filter-headers
  [] _ -> []
  [[L O V] | Rest] DropSet ->
    (if (element? L DropSet)
        (filter-headers Rest DropSet)
        [[L O V] | (filter-headers Rest DropSet)]))

(define join-crlf
  [] -> ""
  [X] -> X
  [X | Rest] -> (cn X (cn "c#13;c#10;" (join-crlf Rest))))

(define start-line-string
  Raw -> (let End (find-crlf Raw 0 (shen-jit.bytes-length Raw))
           (shen-jit.bytes->string Raw 0 End)))

\\ ---------------------------------------------------------------------------
\\ Writers with a stream's faults: the response's, which waits, and the request's, which the pump
\\ sends without waiting.

(defstruct fault-writer
  sock
  faults
  (mutable offset)
  (mutable delay-done)
  (mutable ended)
  (mutable ready-at))

(define fw-sleep
  StopRecv Ms ->
    (if (<= Ms 0)
        (not (chan-ready? StopRecv))
        (= (channel.wait-any [StopRecv] Ms) [timeout])))

(define fw-send-raw
  Sock Chunk Start Len ->
    (if (= Len 0)
        true
        (let Slice (if (and (= Start 0) (= Len (shen-jit.bytes-length Chunk)))
                       Chunk
                       (shen-jit.copy-bytes (shen-jit.bytes Len) 0 Chunk Start Len))
          (trap-error (do (socket.send Sock Slice) true) (/. E false)))))

(define fw-write-pieces
  FW Chunk Start End StopRecv ->
    (cases (>= Start End) true
           (chan-ready? StopRecv) (do (fault-writer.ended-> FW stopped) false)
           true
             (let F (fault-writer.faults FW)
                  Now (clock.monotonic)
                  Allow (allowance F Now)
               (if (= Allow 0)
                   (if (fw-sleep StopRecv (- (next-allowed F) Now))
                       (fw-write-pieces FW Chunk Start End StopRecv)
                       (do (fault-writer.ended-> FW stopped) false))
                   (let Rem (- End Start)
                        Step (if (and (> Allow 0) (< Allow Rem)) Allow Rem)
                     (if (fw-send-raw (fault-writer.sock FW) Chunk Start Step)
                         (do (fault-writer.offset-> FW (+ (fault-writer.offset FW) Step))
                             (spent F Step)
                             (fw-write-pieces FW Chunk (+ Start Step) End StopRecv))
                         (do (fault-writer.ended-> FW error) false)))))))

\\ Ends what goes to the writer's socket at its cap, with a reset or a close of its sending side.
\\ A reset after bytes waits for them to reach the other end, unless the proxy stops.
(define fw-end
  FW StopRecv -> (let Reset? (cap-reset? (fault-writer.faults FW))
                      Sock (fault-writer.sock FW)
                   (do (if (and Reset? (> (fault-writer.offset FW) 0))
                           (fw-await-acknowledged Sock (reset-deadline Sock (clock.monotonic)) StopRecv)
                           true)
                       (trap-error (if Reset? (socket.reset Sock) (socket.shutdown Sock)) (/. E skip))
                       (fault-writer.ended-> FW (if Reset? reset closed))
                       false)))

(define fw-await-acknowledged
  Sock Deadline StopRecv -> (let Left (- Deadline (clock.monotonic))
                              (cases (or (<= Left 0) (acknowledged? Sock)) true
                                     (fw-sleep StopRecv (if (< Left 2) Left 2))
                                       (fw-await-acknowledged Sock Deadline StopRecv)
                                     true false)))

\\ The delay before the first byte, and before a cap of none.
(define fw-delay
  FW StopRecv -> (cases (fault-writer.delay-done FW) true
                        (do (fault-writer.delay-done-> FW true)
                            (fw-sleep StopRecv (faults.delay-ms (fault-writer.faults FW))))
                          true
                        true (do (fault-writer.ended-> FW stopped) false)))

\\ Writes Chunk as the faults say, after the delay, up to the cap, where the writer ends.
(define fw-write
  FW Chunk StopRecv ->
    (let F (fault-writer.faults FW)
      (and (= (fault-writer.ended FW) none)
           (fw-delay FW StopRecv)
           (or (not (cap-reached? F 0)) (fw-end FW StopRecv))
           (let Off (fault-writer.offset FW)
                Take (cap-room F Off (shen-jit.bytes-length Chunk))
                Ok (or (= Take 0) (fw-write-pieces FW (corrupted F Chunk Off Take) 0 Take StopRecv))
             (cases (not Ok) false
                    (not (cap-reached? F (+ Off Take))) true
                    true (fw-end FW StopRecv))))))

\\ ---------------------------------------------------------------------------
\\ Pass-through body forwarders (fixed, chunked, close-delimited).
\\ SinkFn takes (Chunk) and returns true to continue, false to stop. A sink that stops at the body's
\\ last bytes gives unsent: the body was read to its end, though not all of it went on.

(define forward-fixed-body
  _ 0 _ _ -> ok
  HB Rem SinkFn StopRecv ->
    (if (> (hbuf-avail HB) 0)
        (let Avail (hbuf-avail HB)
             Take (if (< Rem Avail) Rem Avail)
             Chunk (shen-jit.copy-bytes (shen-jit.bytes Take) 0 (hbuf.data HB) (hbuf.pos HB) Take)
             _ (hbuf-consume HB Take)
          (cases (SinkFn Chunk) (forward-fixed-body HB (- Rem Take) SinkFn StopRecv)
                 (= Take Rem) unsent
                 true stopped))
        (let Filled (hbuf-fill HB StopRecv)
          (if (= Filled ok)
              (forward-fixed-body HB Rem SinkFn StopRecv)
              Filled))))

(define forward-close-body
  HB SinkFn StopRecv ->
    (if (> (hbuf-avail HB) 0)
        (let Avail (hbuf-avail HB)
             Chunk (shen-jit.copy-bytes (shen-jit.bytes Avail) 0 (hbuf.data HB) (hbuf.pos HB) Avail)
             _ (hbuf-consume HB Avail)
          (if (SinkFn Chunk)
              (forward-close-body HB SinkFn StopRecv)
              stopped))
        (let Filled (hbuf-fill HB StopRecv)
          (cond ((= Filled ok) (forward-close-body HB SinkFn StopRecv))
                ((= Filled eof) ok)
                (true Filled)))))

(define hex-val
  B -> (cond ((and (>= B 48) (<= B 57)) (- B 48))
             ((and (>= B 65) (<= B 70)) (- B 55))
             ((and (>= B 97) (<= B 102)) (- B 87))
             (true -1)))

\\ Chunked pass-through state machine over raw wire bytes:
\\ State = [Phase SizeVal GotDigit? DataLeft]
\\ Phases: size, size-ext, size-lf, data, data-cr, data-lf,
\\         trailer-start, trailer-line, trailer-lf, trailer-end-lf, done, bad
(define scan-chunked-span
  B At End [done S D L] Count -> [done Count [done S D L]]
  B At End [bad S D L] Count -> [bad Count [bad S D L]]
  _ At End St Count -> [more Count St] where (= At End)
  B At End [data S D Left] Count ->
    (let Avail (- End At)
         Take (if (< Left Avail) Left Avail)
         NewLeft (- Left Take)
         NextSt (if (= NewLeft 0) [data-cr 0 false 0] [data S D NewLeft])
      (scan-chunked-span B (+ At Take) End NextSt (+ Count Take)))
  B At End [Phase SizeVal GotDigit Left] Count ->
    (let Byte (shen-jit.u8 B At)
         N (+ Count 1)
         Next (chunked-step Phase SizeVal GotDigit Byte)
      (scan-chunked-span B (+ At 1) End Next N)))

(define chunked-step
  size SizeVal GotDigit Byte ->
    (let H (hex-val Byte)
      (cond ((>= H 0)
              (let NextSize (+ (* SizeVal 16) H)
                (if (> NextSize 1000000000000) [bad 0 false 0] [size NextSize true 0])))
            ((and GotDigit (or (= Byte 59) (= Byte 32) (= Byte 9))) [size-ext SizeVal true 0])
            ((and GotDigit (= Byte 13)) [size-lf SizeVal true 0])
            (true [bad 0 false 0])))
  size-ext SizeVal _ 13 -> [size-lf SizeVal true 0]
  size-ext SizeVal _ 10 -> [bad 0 false 0]
  size-ext SizeVal _ _ -> [size-ext SizeVal true 0]
  size-lf SizeVal _ 10 -> (if (= SizeVal 0) [trailer-start 0 false 0] [data 0 false SizeVal])
  size-lf _ _ _ -> [bad 0 false 0]
  data-cr _ _ 13 -> [data-lf 0 false 0]
  data-cr _ _ _ -> [bad 0 false 0]
  data-lf _ _ 10 -> [size 0 false 0]
  data-lf _ _ _ -> [bad 0 false 0]
  trailer-start _ _ 13 -> [trailer-end-lf 0 false 0]
  trailer-start _ _ 10 -> [bad 0 false 0]
  trailer-start _ _ _ -> [trailer-line 0 false 0]
  trailer-line _ _ 13 -> [trailer-lf 0 false 0]
  trailer-line _ _ 10 -> [bad 0 false 0]
  trailer-line _ _ _ -> [trailer-line 0 false 0]
  trailer-lf _ _ 10 -> [trailer-start 0 false 0]
  trailer-lf _ _ _ -> [bad 0 false 0]
  trailer-end-lf _ _ 10 -> [done 0 false 0]
  trailer-end-lf _ _ _ -> [bad 0 false 0])

(define forward-chunked-body
  HB SinkFn StopRecv ->
    (forward-chunked-loop HB [size 0 false 0] SinkFn StopRecv))

(define forward-chunked-loop
  HB St SinkFn StopRecv ->
    (if (> (hbuf-avail HB) 0)
        (let B (hbuf.data HB)
             Pos (hbuf.pos HB)
             End (hbuf.len HB)
             Res (scan-chunked-span B Pos End St 0)
             Status (hd Res)
             Count (hd (tl Res))
             NextSt (hd (tl (tl Res)))
             Chunk (shen-jit.copy-bytes (shen-jit.bytes Count) 0 B Pos Count)
             _ (hbuf-consume HB Count)
          (cond ((= Status bad) malformed)
                ((not (SinkFn Chunk)) (if (= Status done) unsent stopped))
                ((= Status done) ok)
                (true (forward-chunked-loop HB NextSt SinkFn StopRecv))))
        (let Filled (hbuf-fill HB StopRecv)
          (if (= Filled ok)
              (forward-chunked-loop HB St SinkFn StopRecv)
              Filled))))

\\ ---------------------------------------------------------------------------
\\ HTTP rule matching and action planning (runs in the main isolate).

(define http-route-matches?
  [http-any] _ _ _ -> true
  [http-method M] Method _ _ -> (= M (upper-ascii Method))
  [http-path P] _ Path _ -> (= P Path)
  [http-path-prefix P] _ Path _ -> (str-starts? Path P)
  [http-header N V] _ _ Headers -> (element? V (header-values N Headers))
  [http-all []] _ _ _ -> true
  [http-all [M | Rest]] Method Path Headers ->
    (if (http-route-matches? M Method Path Headers)
        (http-route-matches? [http-all Rest] Method Path Headers)
        false)
  Route _ _ _ -> (error "fault-proxy: ~S is not an HTTP route" Route))

\\ Each route the request matches counts it, once, whether or not its rule acts; then the first
\\ matching rule whose condition holds gives the action.
(define eval-http-rules
  Rules Method Path Headers TotalReq RouteCounts Rng ->
    (let Matching (matching-http-rules Rules Method Path Headers)
      (do (bump-routes Matching RouteCounts [])
          (eval-http-loop Matching TotalReq RouteCounts Path Rng))))

(define matching-http-rules
  [] _ _ _ -> []
  [[http-rule Route Cond Action] | Rest] Method Path Headers ->
    (if (http-route-matches? Route Method Path Headers)
        [[Route Cond Action] | (matching-http-rules Rest Method Path Headers)]
        (matching-http-rules Rest Method Path Headers)))

(define bump-routes
  [] _ _ -> true
  [[[http-any] | _] | Rest] RouteCounts Bumped -> (bump-routes Rest RouteCounts Bumped)
  [[Route | _] | Rest] RouteCounts Bumped ->
    (if (element? Route Bumped)
        (bump-routes Rest RouteCounts Bumped)
        (do (shen.dict-> RouteCounts Route (+ 1 (route-count RouteCounts Route)))
            (bump-routes Rest RouteCounts [Route | Bumped]))))

(define route-count
  RouteCounts Route -> (let V (dict-get RouteCounts Route) (if (empty? V) 0 V)))

(define eval-http-loop
  [] _ _ _ _ -> [pass]
  [[Route Cond Action] | Rest] TotalReq RouteCounts Path Rng ->
    (if (matcher-holds? Cond client->upstream (route-seq Route TotalReq RouteCounts) Path
          (shen-jit.bytes 0) Rng)
        Action
        (eval-http-loop Rest TotalReq RouteCounts Path Rng)))

(define route-seq
  [http-any] TotalReq _ -> TotalReq
  Route _ RouteCounts -> (route-count RouteCounts Route))

\\ Plan an HTTP action into pure data crossing to the connection isolate:
\\   [RespondSpec SetStatus SetHdrs RemHdrs SetReqHdrs RemReqHdrs Response Request Label]
\\ Response is the plan of the faults on the response's bytes, and Request [] or the plan of
\\ proxy.request's on the request's, each a TCP stream's; the request's are planned first.
(define plan-http-action
  Action Rng ->
    (let Steps (flatten-actions Action)
         Request (plan-request (request-steps Steps) Rng)
         Response (plan-tcp-action [chain (stream-steps Steps)] Rng)
      (plan-http-steps Steps [] [] [] [] [] [] [] Response Request)))

(define stream-kind?
  Kind -> (element? Kind [pass drop delay jitter trickle close-after truncate reset-after corrupt-byte]))

(define stream-steps
  [] -> []
  [[Kind | Args] | Rest] -> [[Kind | Args] | (stream-steps Rest)] where (stream-kind? Kind)
  [_ | Rest] -> (stream-steps Rest))

(define request-steps
  [] -> []
  [[http-request A] | Rest] -> (append (flatten-actions A) (request-steps Rest))
  [_ | Rest] -> (request-steps Rest))

(define plan-request
  [] _ -> []
  Steps Rng -> (do (map (fn check-request-step) Steps)
                   (plan-tcp-action [chain Steps] Rng)))

(define check-request-step
  [Kind | _] -> skip where (stream-kind? Kind)
  Step -> (error "fault-proxy: proxy.request takes delays, trickles, caps and corrupted bytes, not ~S" Step))

\\ The response's edits, with the faults on bytes planned already as Out and In.
(define plan-http-steps
  [] Resp SetSt SetH RemH SetRH RemRH Names Out In ->
    [Resp SetSt (reverse SetH) (reverse RemH) (reverse SetRH) (reverse RemRH) Out In (http-label Names Out In)]
  [[http-respond S H B] | Rest] _ SetSt SetH RemH SetRH RemRH Names Out In ->
    (plan-http-steps Rest [S H B] SetSt SetH RemH SetRH RemRH ["respond" | Names] Out In)
  [[http-set-status S R] | Rest] Resp _ SetH RemH SetRH RemRH Names Out In ->
    (plan-http-steps Rest Resp [S R] SetH RemH SetRH RemRH ["set-status" | Names] Out In)
  [[http-set-header N V] | Rest] Resp SetSt SetH RemH SetRH RemRH Names Out In ->
    (plan-http-steps Rest Resp SetSt [[N V] | SetH] RemH SetRH RemRH ["set-header" | Names] Out In)
  [[http-remove-header N] | Rest] Resp SetSt SetH RemH SetRH RemRH Names Out In ->
    (plan-http-steps Rest Resp SetSt SetH [N | RemH] SetRH RemRH ["remove-header" | Names] Out In)
  [[http-set-req-header N V] | Rest] Resp SetSt SetH RemH SetRH RemRH Names Out In ->
    (plan-http-steps Rest Resp SetSt SetH RemH [[N V] | SetRH] RemRH ["set-req-header" | Names] Out In)
  [[http-remove-req-header N] | Rest] Resp SetSt SetH RemH SetRH RemRH Names Out In ->
    (plan-http-steps Rest Resp SetSt SetH RemH SetRH [N | RemRH] ["remove-req-header" | Names] Out In)
  [[Kind | _] | Rest] Resp SetSt SetH RemH SetRH RemRH Names Out In ->
    (plan-http-steps Rest Resp SetSt SetH RemH SetRH RemRH Names Out In)
    where (or (= Kind http-request) (stream-kind? Kind))
  [Other | _] _ _ _ _ _ _ _ _ _ ->
    (error "fault-proxy: action ~S is not supported on HTTP" Other))

\\ The edits' names, then the faults' on the response's bytes, then on the request's.
(define http-label
  Names Out In -> (join-names (append (reverse Names)
                                      (if (= (plan-label Out) "pass") [] [(plan-label Out)])
                                      (if (empty? In) [] [(make-string "request(~A)" (plan-label In))]))
                              "pass"))

(define http-reason-for
  200 -> "OK"
  201 -> "Created"
  202 -> "Accepted"
  204 -> "No Content"
  301 -> "Moved Permanently"
  302 -> "Found"
  304 -> "Not Modified"
  400 -> "Bad Request"
  401 -> "Unauthorized"
  403 -> "Forbidden"
  404 -> "Not Found"
  405 -> "Method Not Allowed"
  408 -> "Request Timeout"
  429 -> "Too Many Requests"
  500 -> "Internal Server Error"
  502 -> "Bad Gateway"
  503 -> "Service Unavailable"
  504 -> "Gateway Timeout"
  _ -> "Fault")

\\ ---------------------------------------------------------------------------
\\ Transcripts, for --transcript: each exchange's request as the client sent it, and its response as
\\ the upstream or the proxy made it, before the plan's edits and faults. Bodies are kept as framed,
\\ up to a limit, and the record goes to the supervisor, which writes it, when the exchange ends.

(defstruct tape
  req
  start
  action
  req-head
  req-body
  resp-body
  (mutable resp-head)
  (mutable synthetic)
  (mutable resp-whole))

\\ A body's first Limit bytes, the newest chunk first, and how many it had.
(defstruct body-tape
  limit
  (mutable chunks)
  (mutable kept)
  (mutable total))

(define new-body-tape
  Limit -> (:body-tape limit <- Limit chunks <- [] kept <- 0 total <- 0))

\\ A tape for a request, where the connection keeps them.
(define tape-begin
  C ReqNum Head Action
  -> (let Limit (hconn.tape-limit C)
       (hconn.tape-> C (if (empty? Limit)
                           []
                           (:tape req <- ReqNum start <- (clock.monotonic) action <- Action
                                  req-head <- Head req-body <- (new-body-tape Limit)
                                  resp-body <- (new-body-tape Limit) resp-head <- []
                                  synthetic <- false resp-whole <- false)))))

(define tape-request-body
  C Chunk -> (let T (hconn.tape C)
               (if (empty? T) true (body-add (tape.req-body T) Chunk))))

(define tape-response-head
  C Head -> (let T (hconn.tape C)
              (if (empty? T) true (do (tape.resp-head-> T Head) true))))

(define tape-response-body
  C Chunk -> (let T (hconn.tape C)
               (if (empty? T) true (body-add (tape.resp-body T) Chunk))))

\\ Whether all of the response's body was read, to its end as the upstream framed it.
(define tape-response-ended
  C Whole? -> (let T (hconn.tape C)
                (if (empty? T) true (do (tape.resp-whole-> T Whole?) true))))

\\ The proxy's own response, its head's and its body's bytes.
(define tape-synthetic
  C Head Body -> (let T (hconn.tape C)
                   (if (empty? T)
                       true
                       (do (tape.resp-head-> T Head)
                           (tape.synthetic-> T true)
                           (tape.resp-whole-> T true)
                           (body-add (tape.resp-body T) Body)))))

\\ Keeps what of Chunk the limit leaves room for, and counts all of it.
(define body-add
  BT Chunk -> (let Len (shen-jit.bytes-length Chunk)
                   Kept (body-tape.kept BT)
                   Room (- (body-tape.limit BT) Kept)
                   Take (if (< Len Room) Len Room)
                (do (body-tape.total-> BT (+ (body-tape.total BT) Len))
                    (if (> Take 0)
                        (do (body-tape.chunks-> BT [(if (= Take Len)
                                                        Chunk
                                                        (shen-jit.copy-bytes (shen-jit.bytes Take) 0 Chunk 0 Take))
                                                    | (body-tape.chunks BT)])
                            (body-tape.kept-> BT (+ Kept Take)))
                        skip)
                    true)))

\\ Sends the exchange's record to the supervisor, with how it ended.
(define tape-end
  C Outcome
  -> (let T (hconn.tape C)
       (if (empty? T)
           true
           (do (hconn.tape-> C [])
               (safe-send-chan (hconn.event-out C)
                 [http-transcript ["conn" (hconn.id C)] ["req" (tape.req T)] ["action" (tape.action T)]
                  ["outcome" Outcome] ["elapsed_ms" (- (clock.monotonic) (tape.start T))]
                  ["request" (message-record (tape.req-head T) (tape.req-body T) false false)]
                  | (if (empty? (tape.resp-head T))
                        []
                        [["response" (message-record (tape.resp-head T) (tape.resp-body T)
                                       (tape.synthetic T) (not (tape.resp-whole T)))]])])))))

\\ A message's head and body as JSON, as text where their bytes are UTF-8, or else in base64. A body
\\ cut at the limit leaves out a character the cut split.
(define message-record
  Head BT Synthetic? Incomplete?
  -> (let Kept (body-tape.kept BT)
          Total (body-tape.total BT)
          Cut? (< Kept Total)
          Body (concat-chunks (reverse (body-tape.chunks BT)) Kept)
       [object | (append (text-field "head" Head (shen-jit.bytes-length Head) false)
                         (text-field "body" Body Kept Cut?)
                         [["body_bytes" Total]]
                         (if Cut? [["body_truncated" true]] [])
                         (if Incomplete? [["incomplete" true]] [])
                         (if Synthetic? [["synthetic" true]] []))]))

(define text-field
  Name B Len Cut?
  -> (let Valid (utf8-end B 0 Len)
       (if (or (= Valid Len) (and Cut? (> (+ Valid 4) Len)))
           [[Name (shen-jit.bytes->string B 0 Valid)]]
           [[(cn Name "_base64") (base64 B Len)]])))

\\ Where B's UTF-8 ends before End: End, or the first byte that starts no whole character.
(define utf8-end
  B At End -> (let Stop (bytes.span B At End (bytes.class [[0 127]]))
                (if (>= Stop End)
                    End
                    (let W (utf8-width B Stop End)
                      (if (= W 0) Stop (utf8-end B (+ Stop W) End))))))

\\ The width of the character that starts at At, from its first byte and the range its second
\\ falls in (RFC 3629 4), or 0 for none.
(define utf8-width
  B At End -> (let Lead (shen-jit.u8 B At)
                (cases (< Lead 194) 0
                       (< Lead 224) (utf8-tail B At End 2 128 191)
                       (= Lead 224) (utf8-tail B At End 3 160 191)
                       (= Lead 237) (utf8-tail B At End 3 128 159)
                       (< Lead 240) (utf8-tail B At End 3 128 191)
                       (= Lead 240) (utf8-tail B At End 4 144 191)
                       (< Lead 244) (utf8-tail B At End 4 128 191)
                       (= Lead 244) (utf8-tail B At End 4 128 143)
                       true 0)))

\\ W, when all W bytes are there, the second in Lo..Hi and the rest continuations, or 0.
(define utf8-tail
  B At End W Lo Hi
  -> (let Second (if (< (+ At 1) End) (shen-jit.u8 B (+ At 1)) 0)
       (if (and (<= (+ At W) End) (>= Second Lo) (<= Second Hi) (continuations? B (+ At 2) (+ At W)))
           W
           0)))

(define continuations?
  B At End -> (or (>= At End)
                  (and (= (shen-jit.bit-and (shen-jit.u8 B At) 192) 128) (continuations? B (+ At 1) End))))

\\ B's first Len bytes in base64 (RFC 4648 4).
(define base64
  B Len -> (let Out (shen-jit.bytes (* 4 (shen-jit.quotient (+ Len 2) 3)))
             (shen-jit.bytes->string (base64-groups B 0 Len Out 0) 0 (shen-jit.bytes-length Out))))

(define base64-groups
  _ At Len Out _ -> Out where (>= At Len)
  B At Len Out O
  -> (let N (- Len At)
          W (+ (shen-jit.shift-left (shen-jit.u8 B At) 16)
               (+ (if (> N 1) (shen-jit.shift-left (shen-jit.u8 B (+ At 1)) 8) 0)
                  (if (> N 2) (shen-jit.u8 B (+ At 2)) 0)))
          _ (shen-jit.u8! Out O (base64-digit (shen-jit.shift-right W 18)))
          _ (shen-jit.u8! Out (+ O 1) (base64-digit (shen-jit.bit-and (shen-jit.shift-right W 12) 63)))
          _ (shen-jit.u8! Out (+ O 2)
              (if (> N 1) (base64-digit (shen-jit.bit-and (shen-jit.shift-right W 6) 63)) 61))
          _ (shen-jit.u8! Out (+ O 3) (if (> N 2) (base64-digit (shen-jit.bit-and W 63)) 61))
       (base64-groups B (+ At 3) Len Out (+ O 4))))

(define base64-digit
  N -> (cases (< N 26) (+ N 65)
              (< N 52) (+ N 71)
              (< N 62) (- N 4)
              (= N 62) 43
              true 47))

\\ ---------------------------------------------------------------------------
\\ Per-connection HTTP/1.1 worker isolate (with raw-TCP fallback).

\\ A connection's state in its isolate. The upstream connection is made for the first request that
\\ goes to it, and kept while the upstream keeps it. Body is what is left of the request body that
\\ goes to the upstream: [] when it has gone, [fixed Left], [chunked State], [abandoned] when the
\\ upstream would take no more, or [failed Reason] when the client did not send it; Out holds bytes
\\ of it for the upstream, or []. Linger says to read what the client still sends before closing.
(defstruct hconn
  id
  client
  client-hb
  up-host
  up-port
  max-head
  max-buffer
  idle-ms
  rpc-out
  event-out
  stop
  drain
  (mutable up)
  (mutable up-hb)
  (mutable requests)
  (mutable body)
  (mutable out)
  (mutable req)
  (mutable scratch)
  (mutable linger)
  tape-limit
  (mutable tape)
  match-limit)

\\ [ReqNum Plan] from the main isolate, or [] once it has stopped.
(define ask-http-plan
  C Method Target Path Headers BodyKey ->
    (let ReplyRecv (channel.new 1)
         Sent (safe-send-chan (hconn.rpc-out C)
                [http-decide (hconn.id C) Method Target Path Headers BodyKey (channel.sender ReplyRecv)])
         Reply (if Sent (trap-error (channel.receive ReplyRecv) (/. E [])) [])
         _ (trap-error (channel.close ReplyRecv) (/. E skip))
      Reply))

\\ The proxy's own response, as edited by the plan's set-status, set-header and remove-header, with
\\ no body for HEAD, 204 or 304, or one replayed as it was recorded: [Status Head Body], the head's
\\ and the body's bytes.
(define build-synthetic-response
  _ [recorded Status Head Body _] [] [] [] _ -> [Status Head Body]
  _ [recorded Status Head Body _] SetStatus SetHdrs RemHdrs _ ->
    [(if (empty? SetStatus) Status (hd SetStatus))
     (rewrite-head Head SetStatus SetHdrs RemHdrs (start-line-string Head)
       (hd (tl (tl (tl (tl (parse-response-head Head)))))))
     Body]
  Method [Status Extra Body] SetStatus SetHdrs RemHdrs Close? ->
    (let Out (if (empty? SetStatus) Status (hd SetStatus))
         Reason (if (empty? SetStatus) (http-reason-for Status) (hd (tl SetStatus)))
         NoBody? (or (= Out 204) (= Out 304))
         BodyBytes (shen-jit.string->bytes Body)
         Base (append Extra
                      (if Close? [["Connection" "close"]] [])
                      (if NoBody? [] [["Content-Length" (str (shen-jit.bytes-length BodyBytes))]]))
         Drop (map (fn bytes.lower) (append RemHdrs (map (fn hd) SetHdrs)))
         Pairs (append (remove-pairs Base Drop) SetHdrs)
         Lines (map (/. P (make-string "~A: ~A" (hd P) (hd (tl P)))) Pairs)
         Head (cn (join-crlf [(make-string "HTTP/1.1 ~A ~A" Out Reason) | Lines]) "c#13;c#10;c#13;c#10;")
      [Out (shen-jit.string->bytes Head)
       (if (or NoBody? (= Method "HEAD")) (shen-jit.bytes 0) BodyBytes)]))

(define remove-pairs
  [] _ -> []
  [P | Rest] Drop -> (if (element? (bytes.lower (hd P)) Drop)
                         (remove-pairs Rest Drop)
                         [P | (remove-pairs Rest Drop)]))

\\ Ends with [conn-done ConnId Reason Reset? Fields] to the supervisor, Fields the JSON log's.
(define http-connection-worker
  [ConnId ClientSock UpHost UpPort MaxHead MaxBuf IdleMs RpcOut EventOut StopRecv DrainRecv TapeLimit
   MatchLimit] ->
    (let C (:hconn
             id <- ConnId
             client <- ClientSock
             client-hb <- (make-hbuf ClientSock)
             up-host <- UpHost
             up-port <- UpPort
             max-head <- MaxHead
             max-buffer <- MaxBuf
             idle-ms <- IdleMs
             rpc-out <- RpcOut
             event-out <- EventOut
             stop <- StopRecv
             drain <- DrainRecv
             up <- []
             up-hb <- []
             requests <- 0
             body <- []
             out <- []
             req <- []
             scratch <- (shen-jit.bytes 16384)
             linger <- false
             tape-limit <- TapeLimit
             tape <- []
             match-limit <- MatchLimit)
         Done (trap-error
                (let Outcome (http-run-connection C)
                  [conn-done ConnId (hd Outcome) (hd (tl Outcome)) [["requests" (hconn.requests C)]]])
                (/. E (do (trap-error (socket.close ClientSock) (/. X skip))
                          (close-upstream C)
                          (trap-error (tape-end C "error") (/. X skip))
                          [conn-done ConnId "error" false
                           [["requests" (hconn.requests C)] ["error" (error-to-string E)]]])))
      (do (trap-error (channel.close StopRecv) (/. E skip))
          (trap-error (channel.close DrainRecv) (/. E skip))
          (safe-send-chan EventOut Done)
          true)))

\\ [Reason Reset?], with both sockets closed: a reset has closed the client's already. A client
\\ whose request body was not all read is read a while before the close, so that the response is
\\ not lost to the reset its unread bytes would bring.
(define http-run-connection
  C -> (do (trap-error (socket.no-delay (hconn.client C)) (/. E skip))
           (let Outcome (http-exchange-loop C)
             (do (close-upstream C)
                 (cases (hd (tl Outcome)) true
                        (hconn.linger C) (linger-close C)
                        true (trap-error (socket.close (hconn.client C)) (/. E skip)))
                 Outcome))))

(define close-upstream
  C -> (let Up (hconn.up C)
         (do (hconn.up-> C [])
             (hconn.up-hb-> C [])
             (hconn.out-> C [])
             (if (empty? Up) true (trap-error (socket.close Up) (/. E skip))))))

\\ Ends what the proxy sends, then reads and drops what the client sends, for a second at most.
(define linger-close
  C -> (let S (hconn.client C)
         (do (trap-error (socket.shutdown S) (/. E skip))
             (trap-error (linger-read C (+ (clock.monotonic) 1000)) (/. E skip))
             (trap-error (socket.close S) (/. E skip)))))

(define linger-read
  C Deadline -> (let Left (- Deadline (clock.monotonic))
                     S (hconn.client C)
                     Got (if (> Left 0) (socket.c-recv S (hconn.scratch C) 16384 0) 0)
                  (cases (> Got 0) (linger-read C Deadline)
                         (= Got 0) true
                         (and (again?) (not (chan-ready? (hconn.stop C))))
                           (do (socket.poll-many [[S (socket.readable-event)]] (if (> Left 50) 50 Left))
                               (linger-read C Deadline))
                         true true)))

\\ The next request, from a connection that has served RequestsSoFar. Waiting for it ends at the
\\ idle limit, when the proxy drains as it stops, or when the client goes.
(define http-exchange-loop
  C -> (let HB (hconn.client-hb C)
            _ (hbuf.deadline-> HB (if (> (hconn.idle-ms C) 0) (+ (clock.monotonic) (hconn.idle-ms C)) 0))
            Wait (await-request C)
            HeadRes (if (= Wait ok) (read-http-head HB (hconn.max-head C) (hconn.stop C) true) [Wait])
            _ (hbuf.deadline-> HB 0)
            Tag (hd HeadRes)
         (cases (= Tag ok)
                  (let Raw (hd (tl HeadRes))
                       Parsed (parse-request-head Raw)
                    (cases (= (hd Parsed) bad) (http-malformed C Raw)
                           (= (request-body-framing (hd (tl (tl (tl (tl (tl Parsed))))))) [bad])
                             (http-refuse C "400 Bad Request" "malformed")
                           true (do (hconn.requests-> C (+ 1 (hconn.requests C)))
                                    (http-handle-request C Raw Parsed))))
                (= Tag malformed) (http-malformed C (hd (tl HeadRes)))
                (= Tag limit) (if (request-start? (hd (tl HeadRes)))
                                  (http-refuse C "431 Request Header Fields Too Large" "head_too_large")
                                  (http-malformed C (hd (tl HeadRes))))
                true [(client-reason Tag) false])))

\\ ok once the client has sent something, or why it will not.
(define await-request
  C -> (let HB (hconn.client-hb C)
         (cases (> (hbuf-avail HB) 0) ok
                (hbuf.eof HB) eof
                (chan-ready? (hconn.stop C)) stopped
                (chan-ready? (hconn.drain C)) drained
                (hbuf-late? HB) timeout
                (empty? (socket.poll-many [[(hbuf.sock HB) (socket.readable-event)]] 50))
                  (await-request C)
                true ok)))

(define client-reason
  eof -> "closed"
  stopped -> "stopped"
  drained -> "drained"
  timeout -> "idle_timeout"
  reset -> "client_reset"
  _ -> "client_error")

\\ Why a request's body did not come.
(define client-body-reason
  eof -> "client_closed"
  malformed -> "client_malformed"
  stopped -> "stopped"
  timeout -> "idle_timeout"
  reset -> "client_reset"
  _ -> "client_error")

\\ Why the upstream's response did not come, from what hbuf-fill gave.
(define upstream-reason
  _ stopped -> "stopped"
  _ reset -> "upstream_reset"
  _ malformed -> "upstream_malformed"
  _ limit -> "upstream_malformed"
  C client -> (hd (tl (hconn.body C)))
  _ _ -> "upstream_error")

\\ What a fresh connection sends that is not HTTP goes to the upstream as it is, where there is one.
(define http-malformed
  C Bytes -> (if (and (= (hconn.requests C) 0) (not (empty? (hconn.up-host C))))
                 (http-raw-fallback C Bytes)
                 ["malformed" false]))

\\ The proxy's answer to a request it cannot pass on, after which the connection ends: one whose
\\ body cannot be framed, as by a Content-Length that is not one number, as no one can tell where
\\ the next request starts, or one whose head is over --max-head.
(define http-refuse
  C Status Reason
  -> (do (sent? (hconn.client C)
           (shen-jit.string->bytes
             (make-string "HTTP/1.1 ~Ac#13;c#10;Content-Length: 0c#13;c#10;Connection: closec#13;c#10;c#13;c#10;"
                          Status)))
         (hconn.linger-> C true)
         [Reason false]))

(define http-raw-fallback
  C InitialBytes ->
    (do (safe-send-chan (hconn.event-out C)
          [http-fallback (hconn.id C) (shen-jit.bytes-length InitialBytes)])
        (send-some (upstream-for-request C) InitialBytes)
        (http-tunnel C "fallback")))

\\ Bytes both ways as they come, after a 101 or for a client that does not speak HTTP, from what
\\ each side's buffer holds already. A side that breaks resets both, as in TCP.
(define http-tunnel
  C Label -> (let Client (hconn.client C)
                  Up (hconn.up C)
                  _ (send-some Up (hbuf-remaining-bytes (hconn.client-hb C)))
                  _ (send-some Client (hbuf-remaining-bytes (hconn.up-hb C)))
                  Outcome (tcp-conn-loop Client Up (make-tcp-dir Client Up (pass-plan) (hconn.max-buffer C))
                            (make-tcp-dir Up Client (pass-plan) (hconn.max-buffer C)) (shen-jit.bytes 16384)
                            (hconn.stop C))
               (if (hd (tl (tl (tl Outcome))))
                   (do (hconn.up-> C [])
                       (hconn.up-hb-> C [])
                       (trap-error (socket.reset Up) (/. E skip))
                       (trap-error (socket.reset Client) (/. E skip))
                       [(hd Outcome) true])
                   [Label false])))

(define send-some
  S B -> (if (> (shen-jit.bytes-length B) 0) (socket.send S B) 0))

(define sent?
  S B -> (trap-error (do (socket.send S B) true) (/. E false)))

\\ The upstream connection for a request: the kept one while it can take another, as an upstream
\\ closes one it has kept idle, or ends it with what it sends unasked, a 408 say. One closed as the
\\ request leaves is not seen, and that request fails.
(define upstream-for-request
  C -> (let Up (hconn.up C)
         (if (and (not (empty? Up)) (upstream-usable? Up (hconn.up-hb C)))
             Up
             (do (close-upstream C)
                 (let New (socket.connect (hconn.up-host C) (hconn.up-port C))
                      HB (make-hbuf New)
                      _ (trap-error (socket.no-delay New) (/. E skip))
                      _ (hbuf.side-> HB C)
                      _ (hconn.up-> C New)
                      _ (hconn.up-hb-> C HB)
                   New)))))

(define upstream-usable?
  Up HB -> (and (= (hbuf-avail HB) 0)
                (not (hbuf.eof HB))
                (empty? (socket.poll-many [[Up (socket.readable-event)]] 0))))

\\ ---------------------------------------------------------------------------
\\ The request goes to the upstream while its response is awaited, as an upstream may answer before
\\ the body ends, or answer as it goes. Sends do not wait: what the upstream does not take, or the
\\ request's faults do not let go yet, waits in Out.

(define body-state
  [none] -> []
  [fixed N] -> [fixed N]
  [chunked] -> [chunked [size 0 false 0]])

\\ Whether the body is still to go, as a response ends: the connection cannot take another request.
(define body-unfinished?
  C -> (let Body (hconn.body C)
         (or (not (empty? (hconn.out C)))
             (and (cons? Body) (not (= (hd Body) failed))))))

(define pump-side
  [] -> ok
  C -> (pump-body C))

\\ ok, or client when the client failed to send the body.
(define pump-body
  C -> (let Body (hconn.body C)
         (cases (and (cons? Body) (= (hd Body) failed)) client
                (and (cons? Body) (= (hd Body) abandoned)) ok
                (not (empty? (hconn.out C))) (if (pump-send C) (pump-body C) ok)
                (empty? Body) ok
                (> (hbuf-avail (hconn.client-hb C)) 0) (do (pump-take C) (pump-body C))
                (hbuf.eof (hconn.client-hb C)) (do (hconn.body-> C [failed "client_closed"]) client)
                true (pump-recv C))))

\\ Sends what of Out the request's faults let go; true when all of it went, or a cap ended it, for
\\ pump-body to see. An upstream that takes no more has the rest abandoned.
(define pump-send
  C -> (let RW (hconn.req C)
            F (fault-writer.faults RW)
            Out (hconn.out C)
            Len (shen-jit.bytes-length Out)
            Take (req-take RW Len (clock.monotonic))
            Off (fault-writer.offset RW)
         (cases (= Take 0) false
                (< Take 0) (do (req-cap C RW) true)
                true
                  (let Sent (socket.c-send (hconn.up C) (corrupted F Out Off Take) Take (socket.send-flags))
                    (cases (> Sent 0)
                             (do (fault-writer.offset-> RW (+ Off Sent))
                                 (spent F Sent)
                                 (hconn.out-> C (if (= Sent Len)
                                                    []
                                                    (shen-jit.copy-bytes (shen-jit.bytes (- Len Sent)) 0 Out
                                                      Sent (- Len Sent))))
                                 (if (cap-reached? F (+ Off Sent))
                                     (do (req-cap C RW) true)
                                     (= Sent Len)))
                           (again?) false
                           true (do (hconn.out-> C []) (hconn.body-> C [abandoned]) false))))))

\\ How many of Len bytes the request's faults let go now: 0 while they wait, or -1 at a cap, which
\\ comes after the delay.
(define req-take
  RW Len Now -> (let F (fault-writer.faults RW)
                     Off (fault-writer.offset RW)
                     Upto (cap-room F Off Len)
                     Allow (allowance F Now)
                  (cases (< Now (fault-writer.ready-at RW)) 0
                         (cap-reached? F Off) -1
                         (and (>= Allow 0) (< Allow Upto)) Allow
                         true Upto)))

\\ How long the request's faults hold Out back, or 0.
(define req-wait
  C -> (let RW (hconn.req C)
            F (fault-writer.faults RW)
            Now (clock.monotonic)
         (cases (< Now (fault-writer.ready-at RW)) (- (fault-writer.ready-at RW) Now)
                (= (allowance F Now) 0) (- (next-allowed F) Now)
                true 0)))

\\ A cap the request has reached. A close ends what goes to the upstream, which may still answer,
\\ and the rest of the body is left; a reset ends the upstream connection, and the request fails.
(define req-cap
  C RW -> (do (hconn.out-> C [])
              (fw-end RW (hconn.stop C))
              (if (= (fault-writer.ended RW) reset)
                  (do (hconn.up-> C [])
                      (hconn.body-> C [failed "reset"]))
                  (if (cons? (hconn.body C)) (hconn.body-> C [abandoned]) skip))))

\\ Moves the body's bytes that the client's buffer holds to Out.
(define pump-take
  C -> (let HB (hconn.client-hb C)
            Body (hconn.body C)
            B (hbuf.data HB)
            Pos (hbuf.pos HB)
            Avail (hbuf-avail HB)
         (if (= (hd Body) fixed)
             (let Left (hd (tl Body))
                  Take (if (< Left Avail) Left Avail)
                  Chunk (shen-jit.copy-bytes (shen-jit.bytes Take) 0 B Pos Take)
               (do (tape-request-body C Chunk)
                   (hconn.out-> C Chunk)
                   (hbuf-consume HB Take)
                   (hconn.body-> C (if (= Take Left) [] [fixed (- Left Take)]))))
             (let Res (scan-chunked-span B Pos (hbuf.len HB) (hd (tl Body)) 0)
                  Count (hd (tl Res))
               (if (= (hd Res) bad)
                   (hconn.body-> C [failed "client_malformed"])
                   (let Chunk (shen-jit.copy-bytes (shen-jit.bytes Count) 0 B Pos Count)
                     (do (tape-request-body C Chunk)
                         (hconn.out-> C Chunk)
                         (hbuf-consume HB Count)
                         (hconn.body-> C (if (= (hd Res) done) [] [chunked (hd (tl (tl Res)))])))))))))

\\ Reads what the client has sent, without waiting.
(define pump-recv
  C -> (let HB (hconn.client-hb C)
            Scratch (hconn.scratch C)
            Got (socket.c-recv (hbuf.sock HB) Scratch 16384 0)
            Code (shen-jit.errno)
         (cases (> Got 0)
                  (do (hconn.scratch-> C (shen-jit.bytes 16384))
                      (hbuf.data-> HB Scratch)
                      (hbuf.pos-> HB 0)
                      (hbuf.len-> HB Got)
                      (pump-body C))
                (= Got 0) (do (hbuf.eof-> HB true) (hconn.body-> C [failed "client_closed"]) client)
                (again?) ok
                true (do (hbuf.eof-> HB true)
                         (hconn.body-> C [failed (if (reset-error? Code) "client_reset" "client_error")])
                         client))))

\\ What the poll beside an upstream read waits on for the request: the upstream taking Out, unless
\\ the request's faults hold it back, or the client sending more of the body.
(define side-entries
  [] -> []
  C -> (let Body (hconn.body C)
            HB (hconn.client-hb C)
         (cases (not (empty? (hconn.out C)))
                  (if (= (req-wait C) 0) [[(hconn.up C) (socket.writable-event)]] [])
                (and (cons? Body) (element? (hd Body) [fixed chunked])
                     (= (hbuf-avail HB) 0) (not (hbuf.eof HB)))
                  [[(hconn.client C) (socket.readable-event)]]
                true [])))

\\ How long that poll waits: 50 ms, or less when the request's faults let Out go sooner.
(define side-timeout
  [] -> 50
  C -> (let Wait (if (empty? (hconn.out C)) 0 (req-wait C))
         (if (and (> Wait 0) (< Wait 50)) Wait 50)))

\\ ---------------------------------------------------------------------------
\\ A request.

(define http-handle-request
  C RawReqHead [ok Method Target Path Version Headers] ->
    (let ReqFraming (request-body-framing Headers)
         Ahead (body-ahead C ReqFraming (expects-continue? Headers ReqFraming (hconn.client-hb C)))
      (if (= (hd Ahead) ok)
          (http-planned C RawReqHead Method Target Path Headers (headers-close? Headers Version) Ahead)
          [(client-body-reason (hd Ahead)) false])))

\\ The request, with what of its body was read before its plan, Pre, and what is left of it, Rest.
(define http-planned
  C RawReqHead Method Target Path Headers ReqClose? [_ Pre Rest BodyKey Expect?] ->
    (let Reply (ask-http-plan C Method Target Path Headers BodyKey)
      (if (empty? Reply)
          ["stopped" false]
          (let ReqNum (hd Reply)
               Plan (hd (tl Reply))
               _ (tape-begin C ReqNum RawReqHead (http-plan-label Plan))
               _ (map (/. B (tape-request-body C B)) Pre)
               FW (stream-writer (hconn.client C) (response-plan Plan))
            (if (empty? (hd Plan))
                (http-forward-request C ReqNum Method RawReqHead Headers Pre Rest ReqClose? Plan FW)
                (http-synthetic C ReqNum Method Rest Expect? ReqClose? Plan FW))))))

\\ [ok Pre Rest Key Expect?]: where a replay matches bodies, the request's body read before its plan,
\\ Pre, as far as a byte past the longest recorded, as no longer one can match, and for a chunked one,
\\ as many bytes again as a head may have for its framing, Rest what is left of it as body-state
\\ gives it, Key its data in base64, or [] for one not read to its end, and whether the client still
\\ waits for a 100, which it has had; elsewhere, nothing read. [Why] when the client failed.
(define body-ahead
  C Framing Expect? -> [ok [] (body-state Framing) [] Expect?] where (empty? (hconn.match-limit C))
  _ [none] _ -> [ok [] [] "" false]
  C Framing Expect?
  -> (let _ (if Expect?
                (sent? (hconn.client C) (shen-jit.string->bytes "HTTP/1.1 100 Continuec#13;c#10;c#13;c#10;"))
                skip)
          Limit (+ (hconn.match-limit C) 1)
          Read (read-ahead C (body-state Framing)
                 (if (= (hd Framing) chunked) (+ Limit (hconn.max-head C)) Limit) [])
       (if (= (hd Read) ok)
           (let Pre (hd (tl Read))
                Rest (hd (tl (tl Read)))
             [ok Pre Rest (if (empty? Rest) (body-key Framing Pre) []) false])
           Read)))

\\ The key of a body read whole: its data in base64.
(define body-key
  Framing Pre -> (let Total (chunks-length Pre 0)
                      Bytes (concat-chunks Pre Total)
                      Data (if (= (hd Framing) chunked) (dechunk Bytes 0 []) Bytes)
                   (base64 Data (shen-jit.bytes-length Data))))

\\ [ok Chunks Rest] once the body has ended or Room bytes of it have come, or [Why].
(define read-ahead
  _ [] _ Acc -> [ok (reverse Acc) []]
  _ Rest Room Acc -> [ok (reverse Acc) Rest] where (<= Room 0)
  C Rest Room Acc
  -> (let HB (hconn.client-hb C)
       (if (> (hbuf-avail HB) 0)
           (let Step (ahead-step HB Rest Room)
             (if (= (hd Step) bad)
                 [malformed]
                 (let Chunk (hd (tl Step))
                   (read-ahead C (hd (tl (tl Step))) (- Room (shen-jit.bytes-length Chunk)) [Chunk | Acc]))))
           (let Filled (hbuf-fill HB (hconn.stop C))
             (if (= Filled ok) (read-ahead C Rest Room Acc) [Filled])))))

\\ [ok Chunk Rest] for what of the body HB holds, at most Room bytes, or [bad].
(define ahead-step
  HB [fixed Left] Room
  -> (let Avail (hbuf-avail HB)
          Take (cases (and (<= Left Avail) (<= Left Room)) Left (<= Avail Room) Avail true Room)
          Chunk (shen-jit.copy-bytes (shen-jit.bytes Take) 0 (hbuf.data HB) (hbuf.pos HB) Take)
          _ (hbuf-consume HB Take)
       [ok Chunk (if (= Take Left) [] [fixed (- Left Take)])])
  HB [chunked St] Room
  -> (let Pos (hbuf.pos HB)
          End (if (< (+ Pos Room) (hbuf.len HB)) (+ Pos Room) (hbuf.len HB))
          Res (scan-chunked-span (hbuf.data HB) Pos End St 0)
          Count (hd (tl Res))
       (if (= (hd Res) bad)
           [bad]
           (let Chunk (shen-jit.copy-bytes (shen-jit.bytes Count) 0 (hbuf.data HB) Pos Count)
                _ (hbuf-consume HB Count)
             [ok Chunk (if (= (hd Res) done) [] [chunked (hd (tl (tl Res)))])]))))

(define chunks-length
  [] N -> N
  [B | Bs] N -> (chunks-length Bs (+ N (shen-jit.bytes-length B))))

(define response-plan
  [_ _ _ _ _ _ Response _ _] -> Response)

\\ A writer of what goes to Sock with a stream plan's faults, or none for [], its delay counted from
\\ now where the request's pump reads it.
(define stream-writer
  Sock [] -> (stream-writer Sock (pass-plan))
  Sock Plan -> (:fault-writer
                 sock <- Sock
                 faults <- (make-faults Plan)
                 offset <- 0
                 delay-done <- false
                 ended <- none
                 ready-at <- (+ (clock.monotonic) (hd Plan))))

\\ Whether the client may wait for a 100 before its body: it asked with Expect: 100-continue, and
\\ none of the body has come.
(define expects-continue?
  Headers Framing ClientHB -> (and (not (= Framing [none]))
                                   (= (hbuf-avail ClientHB) 0)
                                   (any-contains? (header-values "expect" Headers) "100-continue")))

\\ The proxy answers itself, and reads and drops the rest of the request's body; but from a client
\\ that waits for a 100 before its body, the body is not read, and the connection ends after the
\\ answer.
(define http-synthetic
  C ReqNum Method Rest Expect? ReqClose? [Respond SetStatus SetHdrs RemHdrs | _] FW ->
    (let Drained (if Expect?
                     ok
                     (drain-body (hconn.client-hb C) Rest (/. B (tape-request-body C B)) (hconn.stop C)))
      (if (not (= Drained ok))
          (let Reason (client-body-reason Drained)
            (do (tape-end C Reason) [Reason false]))
          (let Close? (or ReqClose? Expect? (recorded-close? Respond))
               _ (if Expect? (hconn.linger-> C true) skip)
               Resp (build-synthetic-response Method Respond SetStatus SetHdrs RemHdrs Close?)
               Head (hd (tl Resp))
               Body (hd (tl (tl Resp)))
               _ (tape-synthetic C Head Body)
               Ok (fw-write FW (concat-chunks [Head Body]
                                 (+ (shen-jit.bytes-length Head) (shen-jit.bytes-length Body)))
                    (hconn.stop C))
               Reason (cases (not Ok) (writer-reason FW) Close? "closed" true "ok")
               _ (log-response C ReqNum (hd Resp) FW Reason)
            (http-next C (not Close?) Reason FW)))))

\\ The request goes to the upstream, rewritten as the plan says, and the response back through the
\\ fault writer, while the request goes on: an upstream that answers first, or as the body comes, is
\\ heard. A response that ends before the request does ends the connection, as does a cap on the
\\ request. Where a replay read the body ahead, the client has had its 100, and the upstream is not
\\ asked for another: Expect: 100-continue is left out of the head.
(define http-forward-request
  C ReqNum Method RawReqHead Headers Pre Rest ReqClose?
  [_ SetStatus SetHdrs RemHdrs SetReqHdrs RemReqHdrs _ Request _] FW ->
    (let Up (upstream-for-request C)
         _ (hconn.req-> C (stream-writer Up Request))
         Rem (if (and (not (empty? (hconn.match-limit C)))
                      (any-contains? (header-values "expect" Headers) "100-continue"))
                 ["expect" | RemReqHdrs]
                 RemReqHdrs)
         Head (rewrite-head RawReqHead [] SetReqHdrs Rem (start-line-string RawReqHead) Headers)
         _ (hconn.out-> C (if (empty? Pre) Head (concat-chunks [Head | Pre] (chunks-length [Head | Pre] 0))))
         _ (hconn.body-> C Rest)
         Res (http-forward-responses C Method FW [SetStatus SetHdrs RemHdrs])
         Unfinished (body-unfinished? C)
         _ (if Unfinished (hconn.linger-> C true) skip)
         Capped (not (= (fault-writer.ended (hconn.req C)) none))
      (http-after C ReqNum FW (or ReqClose? Unfinished Capped) Res)))

\\ Logs the response, [Kind Reason Status], and goes on. An upstream's reset is passed on.
(define http-after
  C ReqNum FW Close? [Kind Reason Status] ->
    (do (log-response C ReqNum Status FW Reason)
        (cases (= Kind upgrade) (http-tunnel C "upgraded")
               (and (element? Reason ["upstream_reset" "reset"]) (= (fault-writer.ended FW) none))
                 (do (trap-error (socket.reset (hconn.client C)) (/. E skip))
                     [Reason true])
               true (http-next C (and (= Kind keep) (not Close?)) Reason FW))))

\\ The next request on the connection, or how it ends.
(define http-next
  C KeepAlive? Reason FW ->
    (let Ended (fault-writer.ended FW)
      (cases (= Ended reset) ["reset" true]
             (not (= Ended none)) [(writer-reason FW) false]
             KeepAlive? (http-exchange-loop C)
             true [Reason false])))

(define writer-reason
  FW -> (cases (= (fault-writer.ended FW) reset) "reset"
               (= (fault-writer.ended FW) stopped) "stopped"
               (= (fault-writer.ended FW) error) "client_error"
               true "closed"))

(define log-response
  C ReqNum Status FW Outcome
  -> (do (safe-send-chan (hconn.event-out C)
           [http-response ["conn" (hconn.id C)] ["req" ReqNum]
            | (append (if (number? Status) [["status" Status]] [])
                      [["bytes" (fault-writer.offset FW)] ["outcome" Outcome]])])
         (tape-end C Outcome)))

\\ What is left of a request's body, as body-state gives it, read and given to SinkFn.
(define drain-body
  _ [] _ _ -> ok
  HB [fixed N] SinkFn StopRecv -> (forward-fixed-body HB N SinkFn StopRecv)
  HB [chunked St] SinkFn StopRecv -> (forward-chunked-loop HB St SinkFn StopRecv))

\\ One response, past any 1xx before it: [Kind Reason Status], Kind keep when the connection can
\\ take another request, close when it ends, and upgrade after a 101, when bytes go both ways as
\\ they come. Status is the one the client sees, or [] for none.
(define http-forward-responses
  C Method FW Edits ->
    (let HeadRes (read-http-head (hconn.up-hb C) (hconn.max-head C) (hconn.stop C) false)
      (if (= (hd HeadRes) ok)
          (http-forward-response C Method FW Edits (hd (tl HeadRes)))
          [close (upstream-reason C (hd HeadRes)) []])))

(define http-forward-response
  C Method FW Edits RawRespHead ->
    (let Parsed (parse-response-head RawRespHead)
      (if (= (hd Parsed) bad)
          [close "upstream_malformed" []]
          (let Status (hd (tl (tl Parsed)))
               Framing (response-body-framing Method Status (hd (tl (tl (tl (tl Parsed))))))
            (cases (= (hd Framing) bad) [close "upstream_malformed" []]
                   (= (hd Framing) interim)
                     (if (fw-write FW RawRespHead (hconn.stop C))
                         (http-forward-responses C Method FW Edits)
                         [close (writer-reason FW) Status])
                   true (http-forward-final C FW Edits RawRespHead Parsed Framing))))))

(define http-forward-final
  C FW [SetStatus SetHdrs RemHdrs] RawRespHead [ok Ver Status _ Hdrs] Framing ->
    (let Stop (hconn.stop C)
         _ (tape-response-head C RawRespHead)
         OutStatus (if (empty? SetStatus) Status (hd SetStatus))
         OutHead (rewrite-head RawRespHead SetStatus SetHdrs RemHdrs (start-line-string RawRespHead) Hdrs)
      (cases (not (fw-write FW OutHead Stop))
               (do (tape-response-ended C (= (hd Framing) none)) [close (writer-reason FW) OutStatus])
             (= (hd Framing) upgrade) (do (tape-response-ended C true) [upgrade "upgraded" OutStatus])
             true (let BodyOk (forward-resp-body (hconn.up-hb C) Framing
                                (/. B (and (tape-response-body C B) (fw-write FW B Stop))) Stop)
                       _ (tape-response-ended C (element? BodyOk [ok unsent]))
                    (cases (not (= (fault-writer.ended FW) none)) [close (writer-reason FW) OutStatus]
                           (not (= BodyOk ok)) [close (upstream-reason C BodyOk) OutStatus]
                           (or (= (hd Framing) close) (headers-close? Hdrs Ver)) [close "closed" OutStatus]
                           true [keep "ok" OutStatus])))))

(define forward-resp-body
  _ [none] _ _ -> ok
  HB [fixed N] SinkFn StopRecv -> (forward-fixed-body HB N SinkFn StopRecv)
  HB [chunked] SinkFn StopRecv -> (forward-chunked-body HB SinkFn StopRecv)
  HB [close] SinkFn StopRecv -> (forward-close-body HB SinkFn StopRecv))

\\ ---------------------------------------------------------------------------
\\ The main isolate's part: a connection's worker, and each request's plan from the rules.

(define spawn-http-worker
  St ConnId ClientSock StopRecv DrainRecv ->
    (isolate.spawn http-connection-worker
      [ConnId ClientSock (sup.upstream-host St) (sup.upstream-port St) (sup.max-head St)
       (sup.max-buffer St) (sup.idle-ms St) (sup.rpc-sender St) (sup.event-sender St)
       (channel.give StopRecv) (channel.give DrainRecv) (sup.tape-limit St)
       (replay-match-limit (sup.replay St))]))

\\ The plan from the rules, with the response a replay gives in place of the upstream's.
(define decide-http
  St ConnId Method Target Path Headers BodyKey ReplySender ->
    (let ReqNum (+ 1 (sup.requests St))
         _ (sup.requests-> St ReqNum)
         Action (rule-action (sup.logger St) (sup.start-ms St)
                  (freeze (eval-http-rules (sup.rules St) Method Path Headers ReqNum
                            (sup.route-counts St) (sup.rng St))))
         Plan (plan-http-action Action (sup.rng St))
         Answer (replay-answer (sup.replay St) (not (empty? (sup.upstream-host St))) Method Target BodyKey Plan)
      (do (sup-log St [["event" "http_request"] ["conn" ConnId] ["req" ReqNum] ["method" Method]
                       ["target" Target] ["action" (http-plan-label Plan)] | (hd Answer)])
          (safe-send-chan ReplySender [ReqNum (hd (tl Answer))]))))

(define http-plan-label
  [_ _ _ _ _ _ _ _ Label] -> Label)

\\ ---------------------------------------------------------------------------
\\ Public entry point: (proxy.http Listen Upstream Options)

(define http
  ListenSpec UpstreamSpec Options -> (serve-stream "http" ListenSpec UpstreamSpec Options))

)
