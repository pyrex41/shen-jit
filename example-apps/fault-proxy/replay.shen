\\ Replay: the responses an upstream sent, as a transcript recorded them, served again as the
\\ upstream would, through the HTTP worker's own responses.

(shen.x.namespace proxy
  (use buffer)
  (use bytes)
  (use io)
  (use json)
  (use shen-jit)
  (import struct defstruct)
  (externals [byte-limit object skip])

\\ The responses to send again, each under its request's key, oldest first, and in left, those still
\\ to come of each key that has sent one, with the transcript's path, how many there are, how many
\\ exchanges were left out, and why, as [Reason Count] for each reason that left one out, and for a
\\ replay that matches bodies, the longest body recorded, or [].
(defstruct recordings
  path
  by-key
  (mutable left)
  responses
  skipped
  skipped-reasons
  match-limit)

(define replay
  ListenSpec Transcript Options -> (serve-stream "replay" ListenSpec Transcript Options))

\\ ---------------------------------------------------------------------------
\\ Reading a transcript.

(define load-recordings
  Path MatchBody?
  -> (let View (transcript-read Path (io.read-file Path 1073741824))
          Lines (transcript-lines (buffer.owner View) (buffer.offset View) (buffer.end View) 1 [])
          Entries (map (/. L (recorded-entry L MatchBody?)) Lines)
          Kept (kept-entries Entries)
          ByKey (shen.dict 256)
          Keys (index-entries ByKey Kept [])
          _ (map (/. K (shen.dict-> ByKey K (reverse (shen.<-dict ByKey K)))) Keys)
       (:recordings path <- Path by-key <- ByKey left <- (shen.dict 256) responses <- (length Kept)
                    skipped <- (- (length Lines) (length Kept))
                    skipped-reasons <- (skip-counts (skip-reasons) Entries)
                    match-limit <- (if MatchBody? (longest-body Kept 0) []))))

(define longest-body
  [] Max -> Max
  [[_ _ _ _ _ _ Len] | Es] Max -> (longest-body Es (if (> Len Max) Len Max)))

\\ The key a request's responses are kept under: its method and target, and for a replay that matches
\\ bodies, its body's data in base64, as the worker sends it.
(define replay-key
  Method Target [] -> (make-string "~A ~A" Method Target)
  Method Target Body -> (make-string "~A ~A ~A" Method Target (base64 Body (shen-jit.bytes-length Body))))

\\ [N Record] for each line that is not empty, N its number. A line may end in CR LF.
(define transcript-lines
  _ At End _ Acc -> (reverse Acc) where (>= At End)
  B At End N Acc -> (let Nl (bytes.find B At End 10)
                      (transcript-lines B (+ Nl 1) End (+ N 1)
                        (if (or (= Nl At) (and (= Nl (+ At 1)) (= (shen-jit.u8 B At) 13)))
                            Acc
                            [[N (transcript-line B At Nl N)] | Acc]))))

(define transcript-line
  B At End N -> (trap-error (json.decode (buffer.make B At End) [[byte-limit (- End At)]])
                  (/. E (line-error B At End N))))

\\ json counts an error's byte from the start of the bytes it reads, the file's here, so a line that
\\ fails is read again from a copy of its own, for the byte within the line.
(define line-error
  B At End N -> (let Len (- End At)
                     Copy (shen-jit.copy-bytes (shen-jit.bytes Len) 0 B At Len)
                  (trap-error (json.decode (buffer.make Copy 0 Len) [[byte-limit Len]])
                    (/. E (error "fault-proxy: transcript line ~A: ~A" N (error-to-string E))))))

(define kept-entries
  [] -> []
  [[skip _] | Es] -> (kept-entries Es)
  [E | Es] -> [E | (kept-entries Es)])

\\ Why an exchange is left out, in the order the listening line gives them.
(define skip-reasons
  -> ["no_response" "synthetic" "incomplete" "body_truncated" "upgrade" "request_body"])

(define skip-counts
  [] _ -> []
  [R | Rs] Entries -> (let N (count-skips R Entries 0)
                        (if (= N 0) (skip-counts Rs Entries) [[R N] | (skip-counts Rs Entries)])))

(define count-skips
  _ [] N -> N
  R [[skip R] | Es] N -> (count-skips R Es (+ N 1))
  R [_ | Es] N -> (count-skips R Es N))

\\ [Req Key Status Head Body Close? BodyLen] for an exchange whose response can go out again as it
\\ came, BodyLen its request body's length where bodies are matched, or [skip Reason]: one without a
\\ response, one the proxy made itself, one a fault or the transcript's limit cut short, and a 101,
\\ whose connection went on as bytes both ways, cannot, and where bodies are matched, one whose
\\ request body the transcript does not hold whole.
(define recorded-entry
  [N [object | Fields]] MatchBody?
  -> (let Response (json-field "response" Fields [])
          Mark (if (record? Response) (response-mark (tl Response)) "no_response")
       (if (not (empty? Mark))
           [skip Mark]
           (let Req (record-integer N "req" Fields)
                Request (record-object N "request" Fields)
                ReqHead (parse-request-head (message-bytes N "head" Request))
                _ (if (= (hd ReqHead) ok) skip (error "fault-proxy: transcript line ~A: its request is not HTTP" N))
                Method (hd (tl ReqHead))
                RespHead (parse-response-head (message-bytes N "head" (tl Response)))
                _ (if (= (hd RespHead) ok) skip (error "fault-proxy: transcript line ~A: its response is not HTTP" N))
                Status (hd (tl (tl RespHead)))
                Hdrs (hd (tl (tl (tl (tl RespHead)))))
                Framing (response-body-framing Method Status Hdrs)
                ReqBody (if MatchBody?
                            (body-data (request-body-framing (hd (tl (tl (tl (tl (tl ReqHead)))))))
                                       (message-bytes N "body" Request))
                            [])
             (cases (= (hd Framing) upgrade) [skip "upgrade"]
                    (and MatchBody? (empty? ReqBody)) [skip "request_body"]
                    true [Req (replay-key Method (hd (tl (tl ReqHead))) ReqBody) Status
                          (message-bytes N "head" (tl Response)) (message-bytes N "body" (tl Response))
                          (or (= (hd Framing) close) (headers-close? Hdrs (hd (tl RespHead))))
                          (if MatchBody? (shen-jit.bytes-length ReqBody) 0)]))))
  [N _] _ -> (error "fault-proxy: transcript line ~A is not an exchange" N))

(define record?
  [object | _] -> true
  _ -> false)

\\ A request body's data, from its bytes as framed, or [] where they are not all of it.
(define body-data
  [none] B -> B where (= (shen-jit.bytes-length B) 0)
  [fixed N] B -> B where (= (shen-jit.bytes-length B) N)
  [chunked] B -> (let Len (shen-jit.bytes-length B)
                      Res (scan-chunked-span B 0 Len [size 0 false 0] 0)
                   (if (and (= (hd Res) done) (= (hd (tl Res)) Len)) (dechunk B 0 []) []))
  _ _ -> [])

\\ The data of chunked bytes that scan-chunked-span found whole, from At, its extensions and trailers
\\ left out.
(define dechunk
  B At Acc -> (let Size (hex-prefix B At 0)
                   Data (+ (bytes.find B At (shen-jit.bytes-length B) 10) 1)
                (if (= Size 0)
                    (concat-chunks (reverse Acc) (chunks-length Acc 0))
                    (dechunk B (+ Data (+ Size 2))
                      [(shen-jit.copy-bytes (shen-jit.bytes Size) 0 B Data Size) | Acc]))))

(define hex-prefix
  B At N -> (let H (hex-val (shen-jit.u8 B At))
              (if (>= H 0) (hex-prefix B (+ At 1) (+ (* N 16) H)) N)))

\\ Why a recorded response cannot go out again as it came, or [].
(define response-mark
  Fields -> (cases (= (json-field "synthetic" Fields false) true) "synthetic"
                   (= (json-field "incomplete" Fields false) true) "incomplete"
                   (= (json-field "body_truncated" Fields false) true) "body_truncated"
                   true []))

(define record-integer
  N Key Fields -> (trap-error (json.integer (json-field Key Fields []))
                    (/. E (error "fault-proxy: transcript line ~A has no ~A" N Key))))

\\ A message's fields.
(define record-object
  N Key Fields -> (let M (json-field Key Fields [])
                    (if (record? M)
                        (tl M)
                        (error "fault-proxy: transcript line ~A has no ~A" N Key))))

\\ The bytes of a message's head or body, written as text or in base64.
(define message-bytes
  N Name Fields -> (let Text (json-field Name Fields [])
                        Base64 (json-field (cn Name "_base64") Fields [])
                     (cases (string? Text) (shen-jit.string->bytes Text)
                            (string? Base64) (base64-decode N Base64)
                            true (error "fault-proxy: transcript line ~A has no ~A" N Name))))

\\ Each entry under its key in ByKey, a key's entries newest first, and the keys, each once.
(define index-entries
  _ [] Keys -> Keys
  ByKey [E | Es] Keys -> (let Key (hd (tl E))
                              Old (dict-get ByKey Key)
                           (do (shen.dict-> ByKey Key (insert-by-req E Old))
                               (index-entries ByKey Es (if (empty? Old) [Key | Keys] Keys)))))

\\ Records come as their exchanges end, which is nearly the order of their requests.
(define insert-by-req
  E [] -> [E]
  E [F | Fs] -> [E F | Fs] where (> (hd E) (hd F))
  E [F | Fs] -> [F | (insert-by-req E Fs)])

\\ ---------------------------------------------------------------------------
\\ Answering, in the main isolate, a request the rules have planned: with the next response recorded
\\ for its key, the last of them again once they are used, or for one with none, the
\\ upstream's, or a 404 without one, under the plan's edits and faults. A rule's own response
\\ answers in its place and leaves the recordings as they are, as the upstream would not have seen
\\ the request.

\\ [Fields Plan], the log's fields that say where the response comes from, and the plan with it.
\\ BodyKey is the request body's key where bodies are matched, or [] for one too long to match.
(define replay-answer
  [] _ _ _ _ Plan -> [[] Plan]
  _ _ _ _ _ [Respond | Plan] -> [[["source" "rule"]] [Respond | Plan]] where (not (empty? Respond))
  R Upstream? Method Target BodyKey [_ | Plan]
  -> (let Match? (not (empty? (recordings.match-limit R)))
          Key (if Match? (make-string "~A ~A ~A" Method Target BodyKey) (make-string "~A ~A" Method Target))
          Next (recordings.left R)
          Pending (dict-get Next Key)
          Left (cases (and Match? (empty? BodyKey)) []
                      (cons? Pending) Pending
                      true (dict-get (recordings.by-key R) Key))
       (cases (cons? Left)
                (do (if (empty? (tl Left)) skip (shen.dict-> Next Key (tl Left)))
                    [[["source" "recording"]] [(recorded-response (hd Left)) | Plan]])
              Upstream? [[["source" "upstream"]] [[] | Plan]]
              true [[["source" "none"]]
                    [[404 [] (make-string "no recording for ~A ~A~A~%" Method Target
                               (if Match? " with that body" ""))]
                     | Plan]])))

\\ Each key's responses from the first again, as the control port's rewind asks: the reply, or []
\\ for a proxy that is not a replay. The rules keep their counts.
(define rewind-replay
  St -> (let R (sup.replay St)
          (if (empty? R)
              []
              (do (recordings.left-> R (shen.dict 256))
                  (sup-log St [["event" "rewind"]])
                  [object ["rewound" true]]))))

\\ The longest body a worker reads to match, or [] where bodies are not matched.
(define replay-match-limit
  [] -> []
  R -> (recordings.match-limit R))

(define recorded-response
  [_ _ Status Head Body Close? _] -> [recorded Status Head Body Close?])

\\ Whether a response the plan gives ends its connection, as a recorded one that ended its own did.
(define recorded-close?
  [recorded _ _ _ Close?] -> Close?
  _ -> false)

\\ ---------------------------------------------------------------------------
\\ Base64 (RFC 4648 4), as the transcript writes bytes that are not UTF-8.

(define base64-decode
  N Text -> (let B (shen-jit.string->bytes Text)
                 Len (shen-jit.bytes-length B)
                 _ (if (= (shen-jit.remainder Len 4) 0) skip
                       (error "fault-proxy: transcript line ~A: bad base64" N))
                 Out (shen-jit.bytes (- (* 3 (shen-jit.quotient Len 4)) (base64-padding B Len)))
              (base64-quads N B 0 Len Out 0)))

(define base64-padding
  B Len -> (cases (= Len 0) 0
                  (not (= (shen-jit.u8 B (- Len 1)) 61)) 0
                  (= (shen-jit.u8 B (- Len 2)) 61) 2
                  true 1))

(define base64-quads
  _ _ At Len Out _ -> Out where (>= At Len)
  N B At Len Out O
  -> (let C2 (shen-jit.u8 B (+ At 2))
          C3 (shen-jit.u8 B (+ At 3))
          W (+ (shen-jit.shift-left (base64-value N (shen-jit.u8 B At)) 18)
               (+ (shen-jit.shift-left (base64-value N (shen-jit.u8 B (+ At 1))) 12)
                  (+ (if (= C2 61) 0 (shen-jit.shift-left (base64-value N C2) 6))
                     (if (= C3 61) 0 (base64-value N C3)))))
          Room (- (shen-jit.bytes-length Out) O)
          _ (shen-jit.u8! Out O (shen-jit.shift-right W 16))
          _ (if (> Room 1) (shen-jit.u8! Out (+ O 1) (shen-jit.bit-and (shen-jit.shift-right W 8) 255)) skip)
          _ (if (> Room 2) (shen-jit.u8! Out (+ O 2) (shen-jit.bit-and W 255)) skip)
       (base64-quads N B (+ At 4) Len Out (+ O 3))))

(define base64-value
  N C -> (cases (and (>= C 65) (<= C 90)) (- C 65)
                (and (>= C 97) (<= C 122)) (- C 71)
                (and (>= C 48) (<= C 57)) (+ C 4)
                (= C 43) 62
                (= C 47) 63
                true (error "fault-proxy: transcript line ~A: bad base64" N)))

)
