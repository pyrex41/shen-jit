\\ HTTP/1.1 pass-through fault-injection proxy over lib/socket.shen, isolates and channels.
\\ Preserves exact wire bytes on pass (including chunked encoding boundaries and trailers),
\\ supports RFC 9112 s6.3 body framing (HEAD, 1xx, 204, 304, Content-Length, chunked, close),
\\ keep-alive connections, stateful per-route rules in the main isolate, synthetic responses,
\\ header/status mutations, trickle/delay/corrupt/close-after/reset-after, and raw-TCP fallback.

(shen.x.namespace proxy
  (use bytes)
  (use clock)
  (use grammar)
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
                ((tcp-again?)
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

(define trim-ows-start
  B At End ->
    (if (and (< At End) (let C (shen-jit.u8 B At) (or (= C 32) (= C 9))))
        (trim-ows-start B (+ At 1) End)
        At))

(define trim-ows-end
  B At End ->
    (if (and (> End At) (let C (shen-jit.u8 B (- End 1)) (or (= C 32) (= C 9))))
        (trim-ows-end B At (- End 1))
        End))

(define token-bytes?
  B At End -> false where (>= At End)
  B At End -> (token-bytes-loop B At End))

(define token-bytes-loop
  _ At End -> true where (= At End)
  B At End ->
    (let C (shen-jit.u8 B At)
         Ok (or (and (>= C 48) (<= C 57))
                (and (>= C 65) (<= C 90))
                (and (>= C 97) (<= C 122))
                (element? C [33 35 36 37 38 39 42 43 45 46 94 95 96 124 126]))
      (if Ok (token-bytes-loop B (+ At 1) End) false)))

\\ Parse request head: returns [ok Method Target Path Version Headers] or [bad].
(define parse-request-head
  Raw ->
    (let Len (shen-jit.bytes-length Raw)
         LineEnd (find-crlf Raw 0 Len)
      (if (<= LineEnd 0)
          [bad]
          (let Sp1 (bytes.find Raw 0 LineEnd 32)
               Sp2 (if (< (+ Sp1 1) LineEnd) (bytes.find Raw (+ Sp1 1) LineEnd 32) LineEnd)
            (if (or (<= Sp1 0) (>= Sp2 LineEnd) (not (token-bytes? Raw 0 Sp1)))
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
              (let Colon (bytes.find Raw At LineEnd 58)
                (if (or (<= Colon At) (>= Colon LineEnd) (not (token-bytes? Raw At Colon)))
                    bad
                    (let OrigName (shen-jit.bytes->string Raw At (- Colon At))
                         LowerName (bytes.lower OrigName)
                         VStart (trim-ows-start Raw (+ Colon 1) LineEnd)
                         VEnd (trim-ows-end Raw VStart LineEnd)
                         Val (shen-jit.bytes->string Raw VStart (- VEnd VStart))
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
    (cond ((and (>= Status 100) (< Status 200)) [interim])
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
        false))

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

(define ask-http-plan
  RpcOut ConnId Method Target Path Headers ->
    (let ReplyRecv (channel.new 1)
         Sent (safe-send-chan RpcOut [http-decide ConnId Method Target Path Headers (channel.sender ReplyRecv)])
      (if (not Sent)
          (do (trap-error (channel.close ReplyRecv) (/. E skip)) [])
          (let Plan (trap-error (channel.receive ReplyRecv) (/. E []))
            (do (trap-error (channel.close ReplyRecv) (/. E skip))
                Plan)))))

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

(define http-connection-worker
  [ConnId ClientSock UpHost UpPort MaxHead MaxBuf StartMs RpcOut EventOut StopRecv] ->
    (let Res (trap-error
               (http-run-connection ConnId ClientSock UpHost UpPort MaxHead MaxBuf StartMs RpcOut EventOut StopRecv)
               (/. E (do (trap-error (socket.close ClientSock) (/. X skip))
                         ["error" 0 false (error-to-string E)])))
      (do (trap-error (channel.close StopRecv) (/. E skip))
          (safe-send-chan EventOut [http-conn-done ConnId Res])
          true)))

(define http-run-connection
  ConnId ClientSock UpHost UpPort MaxHead MaxBuf StartMs RpcOut EventOut StopRecv ->
    (do (trap-error (socket.no-delay ClientSock) (/. E skip))
        (let ClientHB (make-hbuf ClientSock)
             Outcome (http-exchange-loop ConnId ClientSock ClientHB [] [] UpHost UpPort MaxHead MaxBuf RpcOut EventOut StopRecv 0)
             UpSock (hd Outcome)
             Reason (hd (tl Outcome))
             Reqs (hd (tl (tl Outcome)))
             Reset? (hd (tl (tl (tl Outcome))))
          (do (if (not Reset?) (trap-error (socket.close ClientSock) (/. E skip)) true)
              (if (not (empty? UpSock)) (trap-error (socket.close UpSock) (/. E skip)) true)
              [Reason Reqs Reset?]))))

(define http-exchange-loop
  ConnId ClientSock ClientHB UpSock UpHB UpHost UpPort MaxHead MaxBuf RpcOut EventOut StopRecv Reqs ->
    (let HeadRes (read-http-head ClientHB MaxHead StopRecv)
         Tag (hd HeadRes)
      (cond ((= Tag eof) [UpSock "closed" Reqs false])
            ((= Tag stopped) [UpSock "stopped" Reqs false])
            ((= Tag malformed)
              (if (= Reqs 0)
                  (http-raw-fallback ConnId ClientSock ClientHB UpSock UpHost UpPort MaxBuf EventOut StopRecv (hd (tl HeadRes)))
                  [UpSock "malformed" Reqs false]))
            (true
              (let RawReqHead (hd (tl HeadRes))
                   Parsed (parse-request-head RawReqHead)
                (if (= (hd Parsed) bad)
                    (if (= Reqs 0)
                        (http-raw-fallback ConnId ClientSock ClientHB UpSock UpHost UpPort MaxBuf EventOut StopRecv RawReqHead)
                        [UpSock "malformed" Reqs false])
                    (http-handle-request ConnId ClientSock ClientHB UpSock UpHB UpHost UpPort MaxHead MaxBuf
                      RpcOut EventOut StopRecv (+ Reqs 1) RawReqHead Parsed)))))))

\\ Seamless fallback to raw TCP byte forwarding when non-HTTP bytes arrive on a fresh connection.
(define http-raw-fallback
  ConnId ClientSock ClientHB UpSock UpHost UpPort MaxBuf EventOut StopRecv InitialBytes ->
    (do (safe-send-chan EventOut [http-fallback ConnId (shen-jit.bytes-length InitialBytes)])
        (let US (if (empty? UpSock)
                    (socket.connect UpHost UpPort)
                    UpSock)
             _ (trap-error (socket.no-delay US) (/. E skip))
             RestBytes (hbuf-remaining-bytes ClientHB)
             _ (if (> (shen-jit.bytes-length InitialBytes) 0) (socket.send US InitialBytes) 0)
             _ (if (> (shen-jit.bytes-length RestBytes) 0) (socket.send US RestBytes) 0)
             PassPlan [0 0 0 [] [] [] "pass" []]
             C2U (make-tcp-dir ClientSock US PassPlan MaxBuf)
             U2C (make-tcp-dir US ClientSock PassPlan MaxBuf)
             Scratch (shen-jit.bytes 16384)
             _ (tcp-conn-loop ClientSock US C2U U2C Scratch StopRecv)
          [US "fallback" 0 false])))

(define http-handle-request
  ConnId ClientSock ClientHB UpSock UpHB UpHost UpPort MaxHead MaxBuf RpcOut EventOut StopRecv Reqs RawReqHead
  [ok Method Target Path Version Headers] ->
    (let Plan (ask-http-plan RpcOut ConnId Method Target Path Headers)
      (if (empty? Plan)
          [UpSock "stopped" Reqs false]
          (let RespSpec (hd Plan)
               SetStatus (hd (tl Plan))
               SetHdrs (hd (tl (tl Plan)))
               RemHdrs (hd (tl (tl (tl Plan))))
               SetReqHdrs (hd (tl (tl (tl (tl Plan)))))
               RemReqHdrs (hd (tl (tl (tl (tl (tl Plan))))))
               DelayMs (hd (tl (tl (tl (tl (tl (tl Plan)))))))
               TBytes (hd (tl (tl (tl (tl (tl (tl (tl Plan))))))))
               TMs (hd (tl (tl (tl (tl (tl (tl (tl (tl Plan)))))))))
               CloseN (hd (tl (tl (tl (tl (tl (tl (tl (tl (tl Plan))))))))))
               ResetN (hd (tl (tl (tl (tl (tl (tl (tl (tl (tl (tl Plan)))))))))))
               Corrupts (hd (tl (tl (tl (tl (tl (tl (tl (tl (tl (tl (tl Plan))))))))))))
               ReqFraming (request-body-framing Headers)
               ReqClose? (headers-close? Headers Version)
               FW (make-fault-writer ClientSock DelayMs TBytes TMs CloseN ResetN Corrupts)
            (if (not (empty? RespSpec))
                \\ Synthetic response: drain request body locally, write synthetic response.
                (let DrainOk (forward-req-body ClientHB ReqFraming (/. C true) StopRecv)
                  (if (not (= DrainOk ok))
                      [UpSock "error" Reqs false]
                      (let SynthBytes (build-synthetic-response RespSpec ReqClose?)
                           WOk (fw-write FW SynthBytes StopRecv)
                           Reset? (= (fault-writer.ended FW) reset)
                        (cond (Reset? [UpSock "reset" Reqs true])
                              ((not WOk) [UpSock "closed" Reqs false])
                              (ReqClose? [UpSock "closed" Reqs false])
                              (true (http-exchange-loop ConnId ClientSock ClientHB UpSock UpHB UpHost UpPort
                                      MaxHead MaxBuf RpcOut EventOut StopRecv Reqs))))))
                \\ Forward to upstream (connect lazily and reuse across keep-alive).
                (let Pair (if (empty? UpSock)
                              (let US (socket.connect UpHost UpPort)
                                (do (trap-error (socket.no-delay US) (/. E skip))
                                    [US (make-hbuf US)]))
                              [UpSock UpHB])
                     US (hd Pair)
                     UHB (hd (tl Pair))
                     OutReqHead (rewrite-head RawReqHead [] SetReqHdrs RemReqHdrs (start-line-string RawReqHead) Headers)
                     HeadSent (trap-error (do (socket.send US OutReqHead) true) (/. E false))
                  (if (not HeadSent)
                      [US "upstream_error" Reqs false]
                      (let BodyRes (forward-req-body ClientHB ReqFraming
                                     (/. C (trap-error (do (socket.send US C) true) (/. E false)))
                                     StopRecv)
                        (if (not (= BodyRes ok))
                            [US "upstream_error" Reqs false]
                            (let RespOutcome (http-forward-responses Method UHB FW SetStatus SetHdrs RemHdrs MaxHead StopRecv)
                                 KeepAlive (hd RespOutcome)
                                 RReason (hd (tl RespOutcome))
                                 Reset? (= (fault-writer.ended FW) reset)
                              (if (and KeepAlive (not ReqClose?) (not Reset?) (= (fault-writer.ended FW) none))
                                  (http-exchange-loop ConnId ClientSock ClientHB US UHB UpHost UpPort
                                    MaxHead MaxBuf RpcOut EventOut StopRecv Reqs)
                                  [US RReason Reqs Reset?])))))))))))

(define forward-req-body
  _ [none] _ _ -> ok
  HB [fixed N] SinkFn StopRecv -> (forward-fixed-body HB N SinkFn StopRecv)
  HB [chunked] SinkFn StopRecv -> (forward-chunked-body HB SinkFn StopRecv))

\\ Read and forward one response (looping past any 1xx interim responses).
\\ Returns [KeepAlive? Reason].
(define http-forward-responses
  ReqMethod UHB FW SetStatus SetHdrs RemHdrs MaxHead StopRecv ->
    (let HeadRes (read-http-head UHB MaxHead StopRecv)
         Tag (hd HeadRes)
      (if (not (= Tag ok))
          [false "upstream_error"]
          (let RawRespHead (hd (tl HeadRes))
               Parsed (parse-response-head RawRespHead)
            (if (= (hd Parsed) bad)
                [false "upstream_malformed"]
                (let Ver (hd (tl Parsed))
                     Status (hd (tl (tl Parsed)))
                     Hdrs (hd (tl (tl (tl (tl Parsed)))))
                     Framing (response-body-framing ReqMethod Status Hdrs)
                  (if (= (hd Framing) interim)
                      \\ 1xx interim: forward verbatim and read the final response.
                      (if (fw-write FW RawRespHead StopRecv)
                          (http-forward-responses ReqMethod UHB FW SetStatus SetHdrs RemHdrs MaxHead StopRecv)
                          [false (if (= (fault-writer.ended FW) reset) "reset" "closed")])
                      (let OutHead (rewrite-head RawRespHead SetStatus SetHdrs RemHdrs (start-line-string RawRespHead) Hdrs)
                           HeadOk (fw-write FW OutHead StopRecv)
                        (if (not HeadOk)
                            [false (if (= (fault-writer.ended FW) reset) "reset" "closed")]
                            (let BodyOk (forward-resp-body UHB Framing (/. C (fw-write FW C StopRecv)) StopRecv)
                                 RespClose? (or (= (hd Framing) close) (headers-close? Hdrs Ver))
                              (cond ((= (fault-writer.ended FW) reset) [false "reset"])
                                    ((not (= (fault-writer.ended FW) none)) [false "closed"])
                                    ((not (= BodyOk ok)) [false "upstream_error"])
                                    (RespClose? [false "closed"])
                                    (true [true "ok"]))))))))))))

(define forward-resp-body
  _ [none] _ _ -> ok
  HB [fixed N] SinkFn StopRecv -> (forward-fixed-body HB N SinkFn StopRecv)
  HB [chunked] SinkFn StopRecv -> (forward-chunked-body HB SinkFn StopRecv)
  HB [close] SinkFn StopRecv -> (forward-close-body HB SinkFn StopRecv))

\\ ---------------------------------------------------------------------------
\\ Main isolate HTTP supervisor (channel.wait-any over acceptors, RPC, events, monitors).

(defstruct http-state
  listen-str
  upstream-str
  upstream-host
  upstream-port
  front-sock
  control-sock
  control-str
  accept-ch
  accept-iso
  accept-mon
  ctrl-ch
  ctrl-iso
  ctrl-mon
  rpc-ch
  rpc-sender
  event-ch
  event-sender
  rules
  rng
  route-counts
  logger
  start-ms
  max-connections
  max-head
  max-buffer
  shutdown-grace
  (mutable connections)
  (mutable stopping)
  (mutable accepted)
  (mutable completed)
  (mutable rejected)
  (mutable requests)
  (mutable resets)
  (mutable fallbacks)
  (mutable peak))

(define http-status-json
  St ->
    [object
      ["protocol" "http"]
      ["listen" (http-state.listen-str St)]
      ["upstream" (http-state.upstream-str St)]
      ["active" (length (http-state.connections St))]
      ["accepted" (http-state.accepted St)]
      ["completed" (http-state.completed St)]
      ["rejected" (http-state.rejected St)]
      ["requests" (http-state.requests St)]
      ["resets" (http-state.resets St)]
      ["fallbacks" (http-state.fallbacks St)]
      ["peak" (http-state.peak St)]])

(define handle-http-control-peer
  St Peer ->
    (trap-error
      (socket.closing-on-error Peer
        (freeze (do (if (socket.readable? Peer 200)
                        (let Line (socket.recv-string Peer 256)
                          (respond-http-control St Peer Line))
                        true)
                    (socket.close Peer))))
      (/. E true)))

(define respond-http-control
  St Peer Line ->
    (let Http? (or (str-starts? Line "GET ") (str-starts? Line "POST "))
      (cond ((or (str-starts? Line "stop") (str-starts? Line "POST /stop"))
              (do (send-control-reply Peer Http? "200 OK" (encode-json-line [object ["stopping" true]]))
                  (http-state.stopping-> St true)))
            ((or (str-starts? Line "status") (str-starts? Line "GET /status"))
              (send-control-reply Peer Http? "200 OK" (encode-json-line (http-status-json St))))
            (true
              (send-control-reply Peer Http? "400 Bad Request"
                (encode-json-line [object ["error" "unknown command"]]))))))

(define admit-http-client
  St ClientSock ->
    (if (>= (length (http-state.connections St)) (http-state.max-connections St))
        (do (trap-error (socket.close ClientSock) (/. E skip))
            (http-state.rejected-> St (+ 1 (http-state.rejected St)))
            (log-event (http-state.logger St)
              [object ["event" "rejected"] ["protocol" "http"] ["reason" "max_connections"]]))
        (let ConnId (+ 1 (http-state.accepted St))
             _ (http-state.accepted-> St ConnId)
             StopRecv (socket.closing-on-error ClientSock (freeze (channel.new 1)))
             StopSender (channel.sender StopRecv)
             Iso (shen-jit.on-error
                   (freeze (socket.closing-on-error ClientSock
                             (freeze (isolate.spawn http-connection-worker
                                       [ConnId ClientSock
                                        (http-state.upstream-host St) (http-state.upstream-port St)
                                        (http-state.max-head St) (http-state.max-buffer St)
                                        (http-state.start-ms St)
                                        (http-state.rpc-sender St) (http-state.event-sender St)
                                        (channel.give StopRecv)]))))
                   (freeze (trap-error (channel.close StopRecv) (/. E skip))))
             Mon (isolate.monitor Iso)
             Cs [[Iso Mon StopSender ConnId] | (http-state.connections St)]
          (do (http-state.connections-> St Cs)
              (if (> (length Cs) (http-state.peak St)) (http-state.peak-> St (length Cs)) true)))))

(define drain-http-rpc
  St ->
    (if (chan-ready? (http-state.rpc-ch St))
        (let Msg (channel.next (http-state.rpc-ch St))
          (do (handle-http-rpc-msg St Msg)
              (drain-http-rpc St)))
        true))

(define http-plan-label
  Plan -> (hd (tl (tl (tl (tl (tl (tl (tl (tl (tl (tl (tl (tl Plan))))))))))))))

(define handle-http-rpc-msg
  St (with-externals [ok] [ok [http-decide ConnId Method Target Path Headers ReplySender]]) ->
    (let ReqNum (+ 1 (http-state.requests St))
         _ (http-state.requests-> St ReqNum)
         Action (eval-http-rules (http-state.rules St) Method Path Headers ReqNum
                  (http-state.route-counts St) (http-state.rng St))
         Plan (plan-http-action Action (http-state.rng St))
      (do (log-event (http-state.logger St)
            [object ["event" "http_request"]
                    ["t_ms" (- (clock.monotonic) (http-state.start-ms St))]
                    ["conn" ConnId]
                    ["req" ReqNum]
                    ["method" Method]
                    ["target" Target]
                    ["action" (http-plan-label Plan)]])
          (safe-send-chan ReplySender Plan)))
  _ _ -> true)

(define drain-http-accept
  St ->
    (if (and (not (http-state.stopping St)) (chan-ready? (http-state.accept-ch St)))
        (let Msg (channel.next (http-state.accept-ch St))
          (do (handle-http-accept-msg St Msg)
              (drain-http-accept St)))
        true))

(define handle-http-accept-msg
  St (with-externals [ok] [ok [front Peer]]) -> (admit-http-client St Peer)
  _ _ -> true)

(define drain-http-control
  St ->
    (if (and (not (empty? (http-state.ctrl-ch St)))
             (not (http-state.stopping St))
             (chan-ready? (http-state.ctrl-ch St)))
        (let Msg (channel.next (http-state.ctrl-ch St))
          (do (handle-http-ctrl-msg St Msg)
              (drain-http-control St)))
        true))

(define handle-http-ctrl-msg
  St (with-externals [ok] [ok [ctrl Peer]]) -> (handle-http-control-peer St Peer)
  _ _ -> true)

(define drain-http-events
  St ->
    (if (chan-ready? (http-state.event-ch St))
        (let Msg (channel.next (http-state.event-ch St))
          (do (handle-http-event-msg St Msg)
              (drain-http-events St)))
        true))

(define handle-http-event-msg
  St (with-externals [ok] [ok [http-fallback ConnId NBytes]]) ->
    (do (http-state.fallbacks-> St (+ 1 (http-state.fallbacks St)))
        (log-event (http-state.logger St)
          [object ["event" "http_fallback"]
                  ["t_ms" (- (clock.monotonic) (http-state.start-ms St))]
                  ["conn" ConnId]
                  ["bytes" NBytes]]))
  St (with-externals [ok] [ok [http-conn-done ConnId [Reason Reqs Reset? | Extra]]]) ->
    (do (if Reset? (http-state.resets-> St (+ 1 (http-state.resets St))) true)
        (log-event (http-state.logger St)
          [object ["event" "connection_closed"]
                  ["protocol" "http"]
                  ["t_ms" (- (clock.monotonic) (http-state.start-ms St))]
                  ["conn" ConnId]
                  ["reason" Reason]
                  ["requests" Reqs]
                  ["reset" Reset?]
                  | (if (cons? Extra) [["error" (hd Extra)]] [])]))
  _ _ -> true)

(define reap-http-conns
  St -> (http-state.connections-> St (reap-http-conn-list St (http-state.connections St) [])))

(define reap-http-conn-list
  _ [] Live -> (reverse Live)
  St [[Iso Mon StopSender ConnId] | Rest] Live ->
    (if (chan-ready? Mon)
        (let _ (trap-error (channel.receive Mon) (/. E [down Iso normal]))
          (do (trap-error (channel.close Mon) (/. E skip))
              (trap-error (channel.close StopSender) (/. E skip))
              (http-state.completed-> St (+ 1 (http-state.completed St)))
              (reap-http-conn-list St Rest Live)))
        (reap-http-conn-list St Rest [[Iso Mon StopSender ConnId] | Live])))

(define http-wait-channels
  St ->
    (let Mons (map (/. C (hd (tl C))) (http-state.connections St))
         Base [(http-state.rpc-ch St) (http-state.accept-ch St) (http-state.event-ch St) | Mons]
         Ctrl (http-state.ctrl-ch St)
      (if (empty? Ctrl) Base [Ctrl | Base])))

(define http-supervise
  St ->
    (do (reap-http-conns St)
        (drain-http-events St)
        (drain-http-rpc St)
        (drain-http-control St)
        (drain-http-accept St)
        (if (http-state.stopping St)
            (http-shutdown St)
            (do (channel.wait-any (http-wait-channels St) 100)
                (http-supervise St)))))

(define http-shutdown
  St ->
    (do (stop-acceptor (http-state.accept-iso St) (http-state.accept-mon St)
                       (http-state.accept-ch St) (http-state.front-sock St))
        (stop-acceptor (http-state.ctrl-iso St) (http-state.ctrl-mon St)
                       (http-state.ctrl-ch St) (http-state.control-sock St))
        (map (/. C (trap-error (channel.close (hd (tl (tl C)))) (/. E skip)))
             (http-state.connections St))
        (http-drain-conns St (+ (clock.monotonic) (http-state.shutdown-grace St)))
        (drain-http-events St)
        (trap-error (channel.close (http-state.rpc-ch St)) (/. E skip))
        (trap-error (channel.close (http-state.event-ch St)) (/. E skip))
        (trap-error (logger-close (http-state.logger St)) (/. E skip))
        (http-status-json St)))

(define http-drain-conns
  St Deadline ->
    (do (reap-http-conns St)
        (drain-http-events St)
        (drain-http-rpc St)
        (if (empty? (http-state.connections St))
            true
            (let Now (clock.monotonic)
              (if (>= Now Deadline)
                  (do (map (/. C (trap-error (isolate.kill (hd C)) (/. E skip)))
                           (http-state.connections St))
                      (http-wait-killed St (+ Now 2000)))
                  (let Left (- Deadline Now)
                       Mons (map (/. C (hd (tl C))) (http-state.connections St))
                    (do (channel.wait-any [(http-state.rpc-ch St) (http-state.event-ch St) | Mons]
                                          (if (> Left 50) 50 Left))
                        (http-drain-conns St Deadline))))))))

(define http-wait-killed
  St Deadline ->
    (do (reap-http-conns St)
        (drain-http-events St)
        (if (or (empty? (http-state.connections St)) (>= (clock.monotonic) Deadline))
            true
            (let Mons (map (/. C (hd (tl C))) (http-state.connections St))
              (do (channel.wait-any Mons 50)
                  (http-wait-killed St Deadline))))))

\\ ---------------------------------------------------------------------------
\\ Public entry point: (proxy.http Listen Upstream Options)

(define http
  ListenSpec UpstreamSpec Options ->
    (let Opts (merge-cli-overrides Options)
         ListenUse (opt-get listen Opts ListenSpec)
         UpstreamUse (opt-get upstream Opts UpstreamSpec)
         LP (parse-host-port ListenUse)
         UP (parse-host-port UpstreamUse)
         LHost (hd LP) LPort (hd (tl LP))
         UHost (hd UP) UPort (hd (tl UP))
         Seed (opt-get seed Opts 1)
         Rules (opt-get rules Opts [])
         MaxConns (opt-get max-connections Opts 64)
         MaxHead (opt-get max-head Opts 65536)
         MaxBuf (opt-get max-buffer Opts 262144)
         GraceMs (opt-get shutdown-grace Opts 1000)
         CtrlSpec (opt-get control Opts [])
         LogTarget (if (opt-get quiet Opts false) quiet (opt-get log Opts stdout))
         _ (grammar.finish)
         FrontSock (socket.listen LHost LPort)
         ActualPort (socket.port FrontSock)
         ListenStr (format-host-port LHost ActualPort)
         UpStr (format-host-port UHost UPort)
         CtrlSock (if (empty? CtrlSpec)
                      []
                      (socket.closing-on-error FrontSock
                        (freeze (let CP (parse-host-port CtrlSpec)
                                  (socket.listen (hd CP) (hd (tl CP)))))))
         CtrlStr (if (empty? CtrlSock)
                     ""
                     (let CP (parse-host-port CtrlSpec)
                       (format-host-port (hd CP) (socket.port CtrlSock))))
         Logger (socket.closing-on-error FrontSock
                  (freeze (if (empty? CtrlSock)
                              (logger-open LogTarget)
                              (socket.closing-on-error CtrlSock (freeze (logger-open LogTarget))))))
         AcceptCh (channel.new 64)
         RpcCh (channel.new (+ 16 (* 2 MaxConns)))
         EventCh (channel.new (+ 16 (* 2 MaxConns)))
         CtrlCh (if (empty? CtrlSock) [] (channel.new 16))
         AcceptIso (isolate.spawn tcp-accept-worker [FrontSock front (channel.sender AcceptCh)])
         AcceptMon (isolate.monitor AcceptIso)
         CtrlIso (if (empty? CtrlSock)
                     []
                     (isolate.spawn tcp-accept-worker [CtrlSock ctrl (channel.sender CtrlCh)]))
         CtrlMon (if (empty? CtrlIso) [] (isolate.monitor CtrlIso))
         St (:http-state
              listen-str <- ListenStr
              upstream-str <- UpStr
              upstream-host <- UHost
              upstream-port <- UPort
              front-sock <- FrontSock
              control-sock <- CtrlSock
              control-str <- CtrlStr
              accept-ch <- AcceptCh
              accept-iso <- AcceptIso
              accept-mon <- AcceptMon
              ctrl-ch <- CtrlCh
              ctrl-iso <- CtrlIso
              ctrl-mon <- CtrlMon
              rpc-ch <- RpcCh
              rpc-sender <- (channel.sender RpcCh)
              event-ch <- EventCh
              event-sender <- (channel.sender EventCh)
              rules <- Rules
              rng <- (rng-make Seed)
              route-counts <- (shen.dict 64)
              logger <- Logger
              start-ms <- (clock.monotonic)
              max-connections <- MaxConns
              max-head <- MaxHead
              max-buffer <- MaxBuf
              shutdown-grace <- GraceMs
              connections <- []
              stopping <- false
              accepted <- 0
              completed <- 0
              rejected <- 0
              requests <- 0
              resets <- 0
              fallbacks <- 0
              peak <- 0)
         BaseReady [["event" "listening"] ["protocol" "http"] ["listen" ListenStr] ["upstream" UpStr]]
         ReadyObj [object | (if (= CtrlStr "") BaseReady (append BaseReady [["control" CtrlStr]]))]
      (do (emit-stdout-json ReadyObj)
          (shen-jit.on-error (freeze (http-supervise St)) (freeze (http-shutdown St))))))

)
