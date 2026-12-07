\\ HTTP/1.1 pass-through fault-injection proxy over lib/socket.shen, isolates and channels.
\\ Preserves exact wire bytes on pass (including chunked encoding boundaries and trailers),
\\ supports RFC 9112 s6.3 body framing (HEAD, 1xx, 204, 304, Content-Length, chunked, close),
\\ keep-alive connections, Expect: 100-continue, protocol upgrades (101, then bytes both ways),
\\ stateful per-route rules in the main isolate, synthetic responses, header/status mutations,
\\ trickle/delay/corrupt/close-after/reset-after, and raw-TCP fallback.

(shen.x.namespace proxy
  (use bytes)
  (use clock)
  (use http)
  (use json)
  (use shen-jit)
  (use socket)
  (import struct defstruct)
  (externals [any c2u client->upstream control down ended killed listen log
    max-buffer max-connections max-head normal object quiet ready rules seed
    shutdown-grace skip stdout timeout u2c upstream upstream->client])

\\ ---------------------------------------------------------------------------
\\ Buffered socket reader (interruptible by StopRecv every 50 ms).

(defstruct hbuf
  sock
  (mutable data)
  (mutable pos)
  (mutable len)
  (mutable eof))

(define make-hbuf
  Sock -> (:hbuf sock <- Sock data <- (shen-jit.bytes 0) pos <- 0 len <- 0 eof <- false))

(define hbuf-avail
  HB -> (- (hbuf.len HB) (hbuf.pos HB)))

(define hbuf-remaining-bytes
  HB -> (let Avail (hbuf-avail HB)
          (if (= Avail 0)
              (shen-jit.bytes 0)
              (shen-jit.copy-bytes (shen-jit.bytes Avail) 0 (hbuf.data HB) (hbuf.pos HB) Avail))))

(define hbuf-consume
  HB N -> (hbuf.pos-> HB (+ (hbuf.pos HB) N)))

\\ Fill HB with new bytes from HB.sock. Returns ok, eof, stopped, or error.
(define hbuf-fill
  HB StopRecv ->
    (cond ((hbuf.eof HB) eof)
          ((chan-ready? StopRecv) stopped)
          (true (hbuf-fill-loop HB StopRecv (shen-jit.bytes 16384)))))

(define hbuf-fill-loop
  HB StopRecv Scratch ->
    (if (chan-ready? StopRecv)
        stopped
        (let Got (socket.c-recv (hbuf.sock HB) Scratch 16384 0)
          (cond ((> Got 0)
                  (do (hbuf.data-> HB Scratch)
                      (hbuf.pos-> HB 0)
                      (hbuf.len-> HB Got)
                      ok))
                ((= Got 0)
                  (do (hbuf.eof-> HB true) eof))
                ((again?)
                  (let Ready (socket.poll-many [[(hbuf.sock HB) (socket.readable-event)]] 50)
                    (hbuf-fill-loop HB StopRecv Scratch)))
                (true
                  (do (hbuf.eof-> HB true) error))))))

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

(define read-http-head
  HB MaxHead StopRecv ->
    (read-head-loop HB MaxHead StopRecv 0 0 []))

(define read-head-loop
  HB MaxHead StopRecv State Used Acc ->
    (if (> (hbuf-avail HB) 0)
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
          (cond ((= Status done)
                  [ok (concat-chunks (reverse NewAcc) NewUsed)])
                ((= Status more)
                  (read-head-loop HB MaxHead StopRecv NextState NewUsed NewAcc))
                (true
                  [malformed (concat-chunks (reverse NewAcc) NewUsed)])))
        (let Filled (hbuf-fill HB StopRecv)
          (cond ((= Filled ok) (read-head-loop HB MaxHead StopRecv State Used Acc))
                ((= Filled stopped) [stopped])
                ((and (= Filled eof) (= Used 0)) [eof])
                (true [malformed (concat-chunks (reverse Acc) Used)])))))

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
      (if (<= LineEnd 0)
          [bad]
          (let Sp1 (bytes.find Raw 0 LineEnd 32)
               Sp2 (if (< (+ Sp1 1) LineEnd) (bytes.find Raw (+ Sp1 1) LineEnd 32) LineEnd)
            (if (or (<= Sp1 0) (>= Sp2 LineEnd) (not (http.token-range? Raw 0 Sp1)))
                [bad]
                (let Method (shen-jit.bytes->string Raw 0 Sp1)
                     TargetStart (+ Sp1 1)
                     TargetLen (- Sp2 TargetStart)
                     VerStart (+ Sp2 1)
                     VerLen (- LineEnd VerStart)
                     Version (shen-jit.bytes->string Raw VerStart VerLen)
                  (if (or (= TargetLen 0) (not (or (= Version "HTTP/1.1") (= Version "HTTP/1.0"))))
                      [bad]
                      (let Target (shen-jit.bytes->string Raw TargetStart TargetLen)
                           QAt (bytes.find Raw TargetStart Sp2 63)
                           PathEnd (if (< QAt Sp2) QAt Sp2)
                           Path (shen-jit.bytes->string Raw TargetStart (- PathEnd TargetStart))
                           Headers (parse-header-lines Raw (+ LineEnd 2) (- Len 2) [])
                        (if (= Headers bad)
                            [bad]
                            [ok Method Target Path Version Headers])))))))))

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

(define headers-content-length
  Headers ->
    (let Vs (header-values "content-length" Headers)
      (if (empty? Vs)
          []
          (let B (shen-jit.string->bytes (hd Vs))
               N (bytes.decimal B 0 (shen-jit.bytes-length B) 1000000000000)
            (if (< N 0) -1 N)))))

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
                  (if (or (empty? CL) (= CL 0) (< CL 0)) [none] [fixed CL])))))

(define response-body-framing
  ReqMethod Status Headers ->
    (cond ((= Status 101) [upgrade])
          ((and (>= Status 100) (< Status 200)) [interim])
          ((or (= ReqMethod "HEAD") (= Status 204) (= Status 304)) [none])
          ((headers-chunked? Headers) [chunked])
          (true (let CL (headers-content-length Headers)
                  (cond ((empty? CL) [close])
                        ((<= CL 0) [none])
                        (true [fixed CL]))))))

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
\\ Fault-injecting response writer (delay, trickle, corrupt-byte, close-after, reset-after).

(defstruct fault-writer
  sock
  delay-ms
  trickle-bytes
  trickle-ms
  close-after
  reset-after
  corrupts
  (mutable offset)
  (mutable delay-done)
  (mutable ended))

(define make-fault-writer
  Sock DelayMs TBytes TMs CloseN ResetN Corrupts ->
    (:fault-writer
      sock <- Sock
      delay-ms <- DelayMs
      trickle-bytes <- TBytes
      trickle-ms <- TMs
      close-after <- CloseN
      reset-after <- ResetN
      corrupts <- Corrupts
      offset <- 0
      delay-done <- false
      ended <- none))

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
    (if (>= Start End)
        true
        (if (chan-ready? StopRecv)
            (do (fault-writer.ended-> FW stopped) false)
            (let TBytes (fault-writer.trickle-bytes FW)
                 Rem (- End Start)
                 Step (if (and (> TBytes 0) (< TBytes Rem)) TBytes Rem)
                 Ok (fw-send-raw (fault-writer.sock FW) Chunk Start Step)
              (if (not Ok)
                  (do (fault-writer.ended-> FW error) false)
                  (do (fault-writer.offset-> FW (+ (fault-writer.offset FW) Step))
                      (let Next (+ Start Step)
                        (if (and (> TBytes 0) (> (fault-writer.trickle-ms FW) 0) (< Next End))
                            (if (fw-sleep StopRecv (fault-writer.trickle-ms FW))
                                (fw-write-pieces FW Chunk Next End StopRecv)
                                (do (fault-writer.ended-> FW stopped) false))
                            (fw-write-pieces FW Chunk Next End StopRecv)))))))))

(define fw-cap
  FW -> (let RN (fault-writer.reset-after FW)
             CN (fault-writer.close-after FW)
          (cond ((and (not (empty? RN)) (not (empty? CN)))
                  (if (<= RN CN) [reset RN] [close CN]))
                ((not (empty? RN)) [reset RN])
                ((not (empty? CN)) [close CN])
                (true [none 0]))))

(define fw-check-zero-cap
  FW ->
    (let Cap (fw-cap FW)
         Kind (hd Cap)
         Limit (hd (tl Cap))
      (if (and (not (= Kind none)) (= Limit 0))
          (if (= Kind reset)
              (do (trap-error (socket.reset (fault-writer.sock FW)) (/. E skip))
                  (fault-writer.ended-> FW reset)
                  false)
              (do (trap-error (socket.shutdown (fault-writer.sock FW)) (/. E skip))
                  (fault-writer.ended-> FW closed)
                  false))
          true)))

(define fw-write
  FW Chunk StopRecv ->
    (if (not (= (fault-writer.ended FW) none))
        false
        (if (not (fw-check-zero-cap FW))
            false
            (let _ (if (and (not (fault-writer.delay-done FW)) (> (fault-writer.delay-ms FW) 0))
                       (do (fault-writer.delay-done-> FW true)
                           (if (fw-sleep StopRecv (fault-writer.delay-ms FW))
                               true
                               (fault-writer.ended-> FW stopped)))
                       (fault-writer.delay-done-> FW true))
              (if (not (= (fault-writer.ended FW) none))
                  false
                  (let Len (shen-jit.bytes-length Chunk)
                       Off (fault-writer.offset FW)
                       Cap (fw-cap FW)
                       Kind (hd Cap)
                       Limit (hd (tl Cap))
                       Take (if (= Kind none)
                                Len
                                (let Rem (- Limit Off)
                                  (if (<= Rem 0) 0 (if (< Len Rem) Len Rem))))
                       HitCap (and (not (= Kind none)) (>= (+ Off Take) Limit))
                       OutChunk (if (empty? (fault-writer.corrupts FW))
                                    Chunk
                                    (let Copy (shen-jit.copy-bytes (shen-jit.bytes Take) 0 Chunk 0 Take)
                                      (apply-stream-corrupts Copy Off Take (fault-writer.corrupts FW))))
                       Ok (if (> Take 0) (fw-write-pieces FW OutChunk 0 Take StopRecv) true)
                    (if (not Ok)
                        false
                        (if HitCap
                            (if (= Kind reset)
                                (do (if (> (fault-writer.offset FW) 0) (fw-sleep StopRecv 15) true)
                                    (trap-error (socket.reset (fault-writer.sock FW)) (/. E skip))
                                    (fault-writer.ended-> FW reset)
                                    false)
                                (do (trap-error (socket.shutdown (fault-writer.sock FW)) (/. E skip))
                                    (fault-writer.ended-> FW closed)
                                    false))
                            true))))))))

\\ ---------------------------------------------------------------------------
\\ Pass-through body forwarders (fixed, chunked, close-delimited).
\\ SinkFn takes (Chunk) and returns true to continue, false to stop.

(define forward-fixed-body
  _ 0 _ _ -> ok
  HB Rem SinkFn StopRecv ->
    (if (> (hbuf-avail HB) 0)
        (let Avail (hbuf-avail HB)
             Take (if (< Rem Avail) Rem Avail)
             Chunk (shen-jit.copy-bytes (shen-jit.bytes Take) 0 (hbuf.data HB) (hbuf.pos HB) Take)
             _ (hbuf-consume HB Take)
          (if (SinkFn Chunk)
              (forward-fixed-body HB (- Rem Take) SinkFn StopRecv)
              stopped))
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
          (cond ((= Status bad) error)
                ((not (SinkFn Chunk)) stopped)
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

(define eval-http-rules
  Rules Method Path Headers TotalReq RouteCounts Rng ->
    (eval-http-loop Rules Method Path Headers TotalReq RouteCounts [] Rng))

(define eval-http-loop
  [] _ _ _ _ _ _ _ -> [pass]
  [[http-rule Route Cond Action] | Rest] Method Path Headers TotalReq RouteCounts Bumped Rng ->
    (if (http-route-matches? Route Method Path Headers)
        (let Info (route-seq Route TotalReq RouteCounts Bumped)
             Seq (hd Info)
             NewBumped (hd (tl Info))
          (if (matcher-holds? Cond client->upstream Seq Path (shen-jit.bytes 0) Rng)
              Action
              (eval-http-loop Rest Method Path Headers TotalReq RouteCounts NewBumped Rng)))
        (eval-http-loop Rest Method Path Headers TotalReq RouteCounts Bumped Rng)))

(define route-seq
  [http-any] TotalReq _ Bumped -> [TotalReq Bumped]
  Route _ RouteCounts Bumped ->
    (if (element? Route Bumped)
        [(dict-get RouteCounts Route) Bumped]
        (let Prev (let V (dict-get RouteCounts Route) (if (empty? V) 0 V))
             Next (+ Prev 1)
          (do (shen.dict-> RouteCounts Route Next)
              [Next [Route | Bumped]]))))

\\ Plan an HTTP action into pure data crossing to the connection isolate:
\\   [RespondSpec SetStatus SetHdrs RemHdrs SetReqHdrs RemReqHdrs
\\    DelayMs TBytes TMs CloseN ResetN Corrupts Label]
(define plan-http-action
  Action Rng ->
    (plan-http-steps (flatten-actions Action) [] [] [] [] [] [] 0 0 0 [] [] [] [] Rng))

(define plan-http-steps
  [] Resp SetSt SetH RemH SetRH RemRH Dl TB TM Cl Rs Cor Names _ ->
    [Resp SetSt (reverse SetH) (reverse RemH) (reverse SetRH) (reverse RemRH)
     Dl TB TM Cl Rs (reverse Cor) (join-names (reverse Names) "pass")]
  [[pass] | Rest] Resp SetSt SetH RemH SetRH RemRH Dl TB TM Cl Rs Cor Names Rng ->
    (plan-http-steps Rest Resp SetSt SetH RemH SetRH RemRH Dl TB TM Cl Rs Cor Names Rng)
  [[drop] | Rest] Resp SetSt SetH RemH SetRH RemRH Dl TB TM Cl _ Cor Names Rng ->
    (plan-http-steps Rest Resp SetSt SetH RemH SetRH RemRH Dl TB TM Cl 0 Cor ["drop" | Names] Rng)
  [[http-respond S H B] | Rest] _ SetSt SetH RemH SetRH RemRH Dl TB TM Cl Rs Cor Names Rng ->
    (plan-http-steps Rest [S H B] SetSt SetH RemH SetRH RemRH Dl TB TM Cl Rs Cor ["respond" | Names] Rng)
  [[http-set-status S R] | Rest] Resp _ SetH RemH SetRH RemRH Dl TB TM Cl Rs Cor Names Rng ->
    (plan-http-steps Rest Resp [S R] SetH RemH SetRH RemRH Dl TB TM Cl Rs Cor ["set-status" | Names] Rng)
  [[http-set-header N V] | Rest] Resp SetSt SetH RemH SetRH RemRH Dl TB TM Cl Rs Cor Names Rng ->
    (plan-http-steps Rest Resp SetSt [[N V] | SetH] RemH SetRH RemRH Dl TB TM Cl Rs Cor ["set-header" | Names] Rng)
  [[http-remove-header N] | Rest] Resp SetSt SetH RemH SetRH RemRH Dl TB TM Cl Rs Cor Names Rng ->
    (plan-http-steps Rest Resp SetSt SetH [N | RemH] SetRH RemRH Dl TB TM Cl Rs Cor ["remove-header" | Names] Rng)
  [[http-set-req-header N V] | Rest] Resp SetSt SetH RemH SetRH RemRH Dl TB TM Cl Rs Cor Names Rng ->
    (plan-http-steps Rest Resp SetSt SetH RemH [[N V] | SetRH] RemRH Dl TB TM Cl Rs Cor ["set-req-header" | Names] Rng)
  [[http-remove-req-header N] | Rest] Resp SetSt SetH RemH SetRH RemRH Dl TB TM Cl Rs Cor Names Rng ->
    (plan-http-steps Rest Resp SetSt SetH RemH SetRH [N | RemRH] Dl TB TM Cl Rs Cor ["remove-req-header" | Names] Rng)
  [[delay Ms] | Rest] Resp SetSt SetH RemH SetRH RemRH Dl TB TM Cl Rs Cor Names Rng ->
    (plan-http-steps Rest Resp SetSt SetH RemH SetRH RemRH (+ Dl Ms) TB TM Cl Rs Cor ["delay" | Names] Rng)
  [[jitter Min Max] | Rest] Resp SetSt SetH RemH SetRH RemRH Dl TB TM Cl Rs Cor Names Rng ->
    (plan-http-steps Rest Resp SetSt SetH RemH SetRH RemRH (+ Dl (rng-range Rng Min Max)) TB TM Cl Rs Cor ["jitter" | Names] Rng)
  [[trickle B Ms] | Rest] Resp SetSt SetH RemH SetRH RemRH Dl _ _ Cl Rs Cor Names Rng ->
    (plan-http-steps Rest Resp SetSt SetH RemH SetRH RemRH Dl B Ms Cl Rs Cor ["trickle" | Names] Rng)
  [[close-after N] | Rest] Resp SetSt SetH RemH SetRH RemRH Dl TB TM _ Rs Cor Names Rng ->
    (plan-http-steps Rest Resp SetSt SetH RemH SetRH RemRH Dl TB TM N Rs Cor ["close-after" | Names] Rng)
  [[truncate N] | Rest] Resp SetSt SetH RemH SetRH RemRH Dl TB TM _ Rs Cor Names Rng ->
    (plan-http-steps Rest Resp SetSt SetH RemH SetRH RemRH Dl TB TM N Rs Cor ["truncate" | Names] Rng)
  [[reset-after N] | Rest] Resp SetSt SetH RemH SetRH RemRH Dl TB TM Cl _ Cor Names Rng ->
    (plan-http-steps Rest Resp SetSt SetH RemH SetRH RemRH Dl TB TM Cl N Cor ["reset-after" | Names] Rng)
  [[corrupt-byte At Val] | Rest] Resp SetSt SetH RemH SetRH RemRH Dl TB TM Cl Rs Cor Names Rng ->
    (plan-http-steps Rest Resp SetSt SetH RemH SetRH RemRH Dl TB TM Cl Rs [[At Val] | Cor] ["corrupt" | Names] Rng)
  [Other | _] _ _ _ _ _ _ _ _ _ _ _ _ _ _ ->
    (error "fault-proxy: action ~S is not supported on HTTP" Other))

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
\\ Per-connection HTTP/1.1 worker isolate (with raw-TCP fallback).

\\ A connection's state in its isolate. The upstream connection is made for the first request that
\\ goes to it, and kept while the upstream keeps it.
(defstruct hconn
  id
  client
  client-hb
  up-host
  up-port
  max-head
  max-buffer
  rpc-out
  event-out
  stop
  (mutable up)
  (mutable up-hb)
  (mutable requests))

\\ [ReqNum Plan] from the main isolate, or [] once it has stopped.
(define ask-http-plan
  C Method Target Path Headers ->
    (let ReplyRecv (channel.new 1)
         Sent (safe-send-chan (hconn.rpc-out C)
                [http-decide (hconn.id C) Method Target Path Headers (channel.sender ReplyRecv)])
         Reply (if Sent (trap-error (channel.receive ReplyRecv) (/. E [])) [])
         _ (trap-error (channel.close ReplyRecv) (/. E skip))
      Reply))

(define build-synthetic-response
  [Status ExtraHeaders Body] Close? ->
    (let BodyBytes (shen-jit.string->bytes Body)
         BodyLen (shen-jit.bytes-length BodyBytes)
         Start (make-string "HTTP/1.1 ~A ~A" Status (http-reason-for Status))
         BaseHdrs (append (if Close? [["Connection" "close"]] [])
                          [["Content-Length" (str BodyLen)]])
         AllHdrs (append ExtraHeaders BaseHdrs)
         HdrLines (map (/. P (make-string "~A: ~A" (hd P) (hd (tl P)))) AllHdrs)
         HeadStr (cn (join-crlf [Start | HdrLines]) "c#13;c#10;c#13;c#10;")
      (shen-jit.string->bytes (cn HeadStr Body))))

\\ Ends with [conn-done ConnId Reason Reset? Fields] to the supervisor, Fields the JSON log's.
(define http-connection-worker
  [ConnId ClientSock UpHost UpPort MaxHead MaxBuf RpcOut EventOut StopRecv] ->
    (let C (:hconn
             id <- ConnId
             client <- ClientSock
             client-hb <- (make-hbuf ClientSock)
             up-host <- UpHost
             up-port <- UpPort
             max-head <- MaxHead
             max-buffer <- MaxBuf
             rpc-out <- RpcOut
             event-out <- EventOut
             stop <- StopRecv
             up <- []
             up-hb <- []
             requests <- 0)
         Done (trap-error
                (let Outcome (http-run-connection C)
                  [conn-done ConnId (hd Outcome) (hd (tl Outcome)) [["requests" (hconn.requests C)]]])
                (/. E (do (trap-error (socket.close ClientSock) (/. X skip))
                          (close-upstream C)
                          [conn-done ConnId "error" false
                           [["requests" (hconn.requests C)] ["error" (error-to-string E)]]])))
      (do (trap-error (channel.close StopRecv) (/. E skip))
          (safe-send-chan EventOut Done)
          true)))

\\ [Reason Reset?], with both sockets closed: a reset has closed the client's already.
(define http-run-connection
  C -> (do (trap-error (socket.no-delay (hconn.client C)) (/. E skip))
           (let Outcome (http-exchange-loop C)
             (do (if (hd (tl Outcome)) true (trap-error (socket.close (hconn.client C)) (/. E skip)))
                 (close-upstream C)
                 Outcome))))

(define close-upstream
  C -> (let Up (hconn.up C)
         (do (hconn.up-> C [])
             (hconn.up-hb-> C [])
             (if (empty? Up) true (trap-error (socket.close Up) (/. E skip))))))

(define http-exchange-loop
  C -> (let HeadRes (read-http-head (hconn.client-hb C) (hconn.max-head C) (hconn.stop C))
            Tag (hd HeadRes)
         (cases (= Tag eof) ["closed" false]
                (= Tag stopped) ["stopped" false]
                (= Tag malformed) (http-malformed C (hd (tl HeadRes)))
                true (let Raw (hd (tl HeadRes))
                          Parsed (parse-request-head Raw)
                       (if (= (hd Parsed) bad)
                           (http-malformed C Raw)
                           (do (hconn.requests-> C (+ 1 (hconn.requests C)))
                               (http-handle-request C Raw Parsed)))))))

\\ What a fresh connection sends that is not HTTP goes to the upstream as it is.
(define http-malformed
  C Bytes -> (if (= (hconn.requests C) 0) (http-raw-fallback C Bytes) ["malformed" false]))

(define http-raw-fallback
  C InitialBytes ->
    (do (safe-send-chan (hconn.event-out C)
          [http-fallback (hconn.id C) (shen-jit.bytes-length InitialBytes)])
        (send-some (upstream-for-request C) InitialBytes)
        (http-tunnel C)
        ["fallback" false]))

\\ Bytes both ways as they come, after a 101 or for a client that does not speak HTTP, from what
\\ each side's buffer holds already.
(define http-tunnel
  C -> (let Client (hconn.client C)
            Up (hconn.up C)
            Pass [0 0 0 [] [] [] "pass" []]
            _ (send-some Up (hbuf-remaining-bytes (hconn.client-hb C)))
            _ (send-some Client (hbuf-remaining-bytes (hconn.up-hb C)))
         (tcp-conn-loop Client Up (make-tcp-dir Client Up Pass (hconn.max-buffer C))
           (make-tcp-dir Up Client Pass (hconn.max-buffer C)) (shen-jit.bytes 16384) (hconn.stop C))))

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
                      _ (trap-error (socket.no-delay New) (/. E skip))
                      _ (hconn.up-> C New)
                      _ (hconn.up-hb-> C (make-hbuf New))
                   New)))))

(define upstream-usable?
  Up HB -> (and (= (hbuf-avail HB) 0)
                (not (hbuf.eof HB))
                (empty? (socket.poll-many [[Up (socket.readable-event)]] 0))))

(define http-handle-request
  C RawReqHead [ok Method Target Path Version Headers] ->
    (let Reply (ask-http-plan C Method Target Path Headers)
      (if (empty? Reply)
          ["stopped" false]
          (let ReqNum (hd Reply)
               Plan (hd (tl Reply))
               FW (plan-writer (hconn.client C) Plan)
               ReqFraming (request-body-framing Headers)
               ReqClose? (headers-close? Headers Version)
               Expect? (expects-continue? Headers ReqFraming (hconn.client-hb C))
            (if (empty? (hd Plan))
                (http-forward-request C ReqNum Method RawReqHead Headers ReqFraming ReqClose? Expect?
                  Plan FW)
                (http-synthetic C ReqNum (hd Plan) ReqFraming ReqClose? Expect? FW))))))

(define plan-writer
  Sock [_ _ _ _ _ _ Dl TB TM Cl Rs Cor _] -> (make-fault-writer Sock Dl TB TM Cl Rs Cor))

\\ Whether the client may wait for a 100 before its body: it asked with Expect: 100-continue, and
\\ none of the body has come.
(define expects-continue?
  Headers Framing ClientHB -> (and (not (= Framing [none]))
                                   (= (hbuf-avail ClientHB) 0)
                                   (any-contains? (header-values "expect" Headers) "100-continue")))

\\ The proxy answers itself, and reads and drops the request's body; but from a client that waits
\\ for a 100 before its body, the body is not read, and the connection ends after the answer.
(define http-synthetic
  C ReqNum [Status Headers Body] ReqFraming ReqClose? Expect? FW ->
    (let Drained (if Expect?
                     ok
                     (forward-req-body (hconn.client-hb C) ReqFraming (/. B true) (hconn.stop C)))
      (if (not (= Drained ok))
          ["error" false]
          (let Close? (or ReqClose? Expect?)
               Ok (fw-write FW (build-synthetic-response [Status Headers Body] Close?) (hconn.stop C))
               Reason (cases (not Ok) (writer-reason FW) Close? "closed" true "ok")
               _ (log-response C ReqNum Status FW Reason)
            (http-next C (not Close?) Reason FW)))))

\\ The request goes to the upstream, rewritten as the plan says, and the response back through the
\\ fault writer.
(define http-forward-request
  C ReqNum Method RawReqHead Headers ReqFraming ReqClose? Expect?
  [_ SetStatus SetHdrs RemHdrs SetReqHdrs RemReqHdrs | _] FW ->
    (let Up (upstream-for-request C)
         Edits [SetStatus SetHdrs RemHdrs]
         OutHead (rewrite-head RawReqHead [] SetReqHdrs RemReqHdrs (start-line-string RawReqHead) Headers)
      (if (not (sent? Up OutHead))
          (http-after C ReqNum FW true [close "upstream_error" []])
          (let Early (if Expect? (await-continue C FW) continue)
            (cases (= Early continue)
                     (if (= (forward-req-body (hconn.client-hb C) ReqFraming (/. B (sent? Up B))
                              (hconn.stop C))
                            ok)
                         (http-after C ReqNum FW ReqClose? (http-forward-responses C Method FW Edits))
                         (http-after C ReqNum FW true [close "upstream_error" []]))
                   \\ The upstream answered before the body, which it will not read: the connection
                   \\ ends after the answer.
                   (= (hd Early) final)
                     (http-after C ReqNum FW true (http-forward-response C Method FW Edits (hd (tl Early))))
                   true (http-after C ReqNum FW true [close (hd (tl Early)) []]))))))

\\ A client that sent Expect: 100-continue may wait for a 100 before its body, so the upstream is
\\ heard while the body is awaited: its 1xx goes to the client, and a final response that comes
\\ first is the answer. continue when the body is to go, [final Head], or [failed Reason].
(define await-continue
  C FW ->
    (let Up (hconn.up C)
         R (socket.readable-event)
      (cases (> (hbuf-avail (hconn.up-hb C)) 0) (continue-from-upstream C FW)
             (chan-ready? (hconn.stop C)) [failed "stopped"]
             true (let Ready (map (fn hd) (socket.poll-many [[(hconn.client C) R] [Up R]] 50))
                    (cases (element? Up Ready) (continue-from-upstream C FW)
                           (cons? Ready) continue
                           true (await-continue C FW))))))

(define continue-from-upstream
  C FW -> (let HeadRes (read-http-head (hconn.up-hb C) (hconn.max-head C) (hconn.stop C))
            (if (not (= (hd HeadRes) ok))
                [failed "upstream_error"]
                (let Raw (hd (tl HeadRes))
                     Parsed (parse-response-head Raw)
                     Status (if (= (hd Parsed) ok) (hd (tl (tl Parsed))) 0)
                  (if (and (>= Status 100) (< Status 200) (not (= Status 101)))
                      (if (fw-write FW Raw (hconn.stop C)) continue [failed (writer-reason FW)])
                      [final Raw])))))

\\ Logs the response, [Kind Reason Status], and goes on.
(define http-after
  C ReqNum FW Close? [Kind Reason Status] ->
    (do (log-response C ReqNum Status FW Reason)
        (if (= Kind upgrade)
            (do (http-tunnel C) ["upgraded" false])
            (http-next C (and (= Kind keep) (not Close?)) Reason FW))))

\\ The next request on the connection, or how it ends.
(define http-next
  C KeepAlive? Reason FW ->
    (let Ended (fault-writer.ended FW)
      (cases (= Ended reset) ["reset" true]
             (not (= Ended none)) [(writer-reason FW) false]
             KeepAlive? (http-exchange-loop C)
             true [Reason false])))

(define writer-reason
  FW -> (if (= (fault-writer.ended FW) reset) "reset" "closed"))

(define log-response
  C ReqNum Status FW Outcome
  -> (safe-send-chan (hconn.event-out C)
       [http-response ["conn" (hconn.id C)] ["req" ReqNum]
        | (append (if (number? Status) [["status" Status]] [])
                  [["bytes" (fault-writer.offset FW)] ["outcome" Outcome]])]))

(define forward-req-body
  _ [none] _ _ -> ok
  HB [fixed N] SinkFn StopRecv -> (forward-fixed-body HB N SinkFn StopRecv)
  HB [chunked] SinkFn StopRecv -> (forward-chunked-body HB SinkFn StopRecv))

\\ One response, past any 1xx before it: [Kind Reason Status], Kind keep when the connection can
\\ take another request, close when it ends, and upgrade after a 101, when bytes go both ways as
\\ they come. Status is the one the client sees, or [] for none.
(define http-forward-responses
  C Method FW Edits ->
    (let HeadRes (read-http-head (hconn.up-hb C) (hconn.max-head C) (hconn.stop C))
      (if (= (hd HeadRes) ok)
          (http-forward-response C Method FW Edits (hd (tl HeadRes)))
          [close "upstream_error" []])))

(define http-forward-response
  C Method FW Edits RawRespHead ->
    (let Parsed (parse-response-head RawRespHead)
      (if (= (hd Parsed) bad)
          [close "upstream_malformed" []]
          (let Status (hd (tl (tl Parsed)))
               Framing (response-body-framing Method Status (hd (tl (tl (tl (tl Parsed))))))
            (if (= (hd Framing) interim)
                (if (fw-write FW RawRespHead (hconn.stop C))
                    (http-forward-responses C Method FW Edits)
                    [close (writer-reason FW) Status])
                (http-forward-final C FW Edits RawRespHead Parsed Framing))))))

(define http-forward-final
  C FW [SetStatus SetHdrs RemHdrs] RawRespHead [ok Ver Status _ Hdrs] Framing ->
    (let Stop (hconn.stop C)
         OutStatus (if (empty? SetStatus) Status (hd SetStatus))
         OutHead (rewrite-head RawRespHead SetStatus SetHdrs RemHdrs (start-line-string RawRespHead) Hdrs)
      (cases (not (fw-write FW OutHead Stop)) [close (writer-reason FW) OutStatus]
             (= (hd Framing) upgrade) [upgrade "upgraded" OutStatus]
             true (let BodyOk (forward-resp-body (hconn.up-hb C) Framing (/. B (fw-write FW B Stop)) Stop)
                    (cases (not (= (fault-writer.ended FW) none)) [close (writer-reason FW) OutStatus]
                           (not (= BodyOk ok)) [close "upstream_error" OutStatus]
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
  St ConnId ClientSock StopRecv ->
    (isolate.spawn http-connection-worker
      [ConnId ClientSock (sup.upstream-host St) (sup.upstream-port St) (sup.max-head St)
       (sup.max-buffer St) (sup.rpc-sender St) (sup.event-sender St) (channel.give StopRecv)]))

(define decide-http
  St ConnId Method Target Path Headers ReplySender ->
    (let ReqNum (+ 1 (sup.requests St))
         _ (sup.requests-> St ReqNum)
         Action (rule-action (sup.logger St) (sup.start-ms St)
                  (freeze (eval-http-rules (sup.rules St) Method Path Headers ReqNum
                            (sup.route-counts St) (sup.rng St))))
         Plan (plan-http-action Action (sup.rng St))
      (do (sup-log St [["event" "http_request"] ["conn" ConnId] ["req" ReqNum] ["method" Method]
                       ["target" Target] ["action" (http-plan-label Plan)]])
          (safe-send-chan ReplySender [ReqNum Plan]))))

(define http-plan-label
  [_ _ _ _ _ _ _ _ _ _ _ _ Label] -> Label)

\\ ---------------------------------------------------------------------------
\\ Public entry point: (proxy.http Listen Upstream Options)

(define http
  ListenSpec UpstreamSpec Options -> (serve-stream "http" ListenSpec UpstreamSpec Options))

)
