\\ Library oracle and round-trip property tests over lib/prop.shen and lib/prop/smt.shen.
\\ Covers lib/json.shen, lib/buffer.shen, lib/word.shen (+ shen-jit.bswap32), lib/git/diff.shen,
\\ lib/bytes.shen (native SIMD/word bytecode), and lib/hyperloglog/.
\\   build/shen-jit eval -m prop -m prop/smt -m json -m buffer -m option -m word -m bytes -m hyperloglog \
\\     -l lib/git/diff.shen -l tests/lib_prop.shen

(set libp.*passed* 0)
(set libp.*failed* 0)

(define libp.check
  Name Expected Got -> (if (= Expected Got)
                           (set libp.*passed* (+ 1 (value libp.*passed*)))
                           (do (output "FAIL ~A: expected ~S, got ~S~%" Name Expected Got)
                               (set libp.*failed* (+ 1 (value libp.*failed*))))))

(define libp.check-prop
  Name Res -> (if (prop.passed? Res)
                  (set libp.*passed* (+ 1 (value libp.*passed*)))
                  (do (output "FAIL ~A~%~A~%" Name (prop.format Res))
                      (set libp.*failed* (+ 1 (value libp.*failed*))))))

(define libp.elements
  Xs -> (prop.one-of (map (fn prop.constant) Xs)))

(define libp.ends-with?
  Text Suffix -> (let N (shen-jit.bytes-length Text)
                      M (shen-jit.bytes-length Suffix)
                   (if (< N M)
                       false
                       (libp.bytes-match? Text (- N M) Suffix 0 M))))

(define libp.bytes-match?
  _ _ _ I M -> true where (>= I M)
  A Off B I M -> (if (= (shen-jit.u8 A (+ Off I)) (shen-jit.u8 B I))
                     (libp.bytes-match? A Off B (+ I 1) M)
                     false))

\\ ---------------------------------------------------------------------------
\\ 1. lib/json.shen: round-trip encoding/decoding, fixnum exactness, duplicate-key rejection.

(define libp.json-char-gen
  -> (libp.elements
       ["a" "z" "0" " " "c#34;" "c#92;" "c#10;" "c#13;" "c#9;" "c#8;" "c#12;" "c#0;"
        "c#1;" "c#31;" "/" "é" "λ" "😀"]))

(define libp.join-strings
  [] -> ""
  [S | Rest] -> (cn S (libp.join-strings Rest)))

(define libp.json-string-gen
  -> (prop.map (fn libp.join-strings) (prop.list 10 (libp.json-char-gen))))

(define libp.distinct-keys
  0 _ -> []
  N Prefix -> [(cn Prefix (str N)) | (libp.distinct-keys (- N 1) Prefix)])

(define libp.zip-entries
  [] _ -> []
  _ [] -> []
  [K | Ks] [V | Vs] -> [[K V] | (libp.zip-entries Ks Vs)])

(define libp.json-value-gen
  0 -> (prop.frequency
         [(@p 2 (prop.constant null))
          (@p 2 (prop.bool))
          (@p 3 (prop.map (/. N [number (str N)]) (prop.fixnum)))
          (@p 4 (libp.json-string-gen))])
  D -> (let Sub (libp.json-value-gen (- D 1))
         (prop.frequency
           [(@p 2 (prop.constant null))
            (@p 2 (prop.bool))
            (@p 3 (prop.map (/. N [number (str N)]) (prop.fixnum)))
            (@p 3 (libp.json-string-gen))
            (@p 3 (prop.list 6 Sub))
            (@p 4 (prop.bind (prop.fixnum-range 0 16)
                    (/. N (prop.map (/. Vals [object | (libp.zip-entries (libp.distinct-keys N "k") Vals)])
                            (prop.list-of-length N Sub)))))])))

(libp.check-prop "json encode/decode and stringify/parse round-trip"
  (prop.check-seed "json round-trip" 1101 120
    (libp.json-value-gen 2)
    (/. V (and (= (json.decode (json.encode V []) []) V)
               (= (json.parse (json.stringify V []) []) V)))))

(libp.check-prop "json integer preserves every fixnum exactly"
  (prop.check-seed "json fixnum exact" 1102 200
    (prop.fixnum)
    (/. N (let Back (json.integer (json.parse (json.stringify N []) []))
            (and (= Back N) (shen-jit.fixnum? Back))))))

\\ Duplicate keys in objects with 1..16 keys (covering both list <= 8 and dict > 8 paths).
(define libp.object-json
  Keys -> (cn "{" (cn (libp.join-kv Keys) "}")))

(define libp.join-kv
  [] -> ""
  [K] -> (cn "c#34;" (cn K "c#34;:1"))
  [K | Ks] -> (cn "c#34;" (cn K (cn "c#34;:1," (libp.join-kv Ks)))))

(libp.check-prop "json rejects duplicate keys across list and dict object sizes"
  (prop.check-seed "json duplicate keys" 1103 80
    (prop.bind (prop.fixnum-range 1 16)
      (/. N (prop.pair (prop.constant N) (prop.fixnum-range 1 N))))
    (/. P (let Keys (libp.distinct-keys (fst P) "k")
               CleanText (libp.object-json Keys)
               DupText (libp.object-json (append Keys [(nth (snd P) Keys)]))
               CleanOk (= (hd (json.parse CleanText [])) object)
               DupMsg (trap-error (do (json.parse DupText []) "no-error")
                        (/. E (error-to-string E)))
            (and CleanOk (libp.ends-with? DupMsg "duplicate object key"))))))

\\ ---------------------------------------------------------------------------
\\ 2. lib/buffer.shen + lib/prop/smt.shen: SMT-seeded slice/equal/copy-into! and builder oracle.

(define libp.take
  0 _ -> []
  _ [] -> []
  N [X | Xs] -> [X | (libp.take (- N 1) Xs)])

(define libp.drop
  0 Xs -> Xs
  _ [] -> []
  N [_ | Xs] -> (libp.drop (- N 1) Xs))

(define libp.list-slice
  Xs Start Count -> (libp.take Count (libp.drop Start Xs)))

(define libp.list-splice
  Dst DstOff Src SrcOff Count
  -> (let Sub (libp.list-slice Src SrcOff Count)
       (append (libp.take DstOff Dst) Sub (libp.drop (+ DstOff Count) Dst))))

(define libp.view-from-list
  Xs -> (let V (buffer.new (length Xs))
          (do (libp.fill-view V 0 Xs) V)))

(define libp.fill-view
  _ _ [] -> ok
  V I [B | Bs] -> (do (buffer.u8-> V I B) (libp.fill-view V (+ I 1) Bs)))

(define libp.view-to-list
  V -> (libp.view-to-list-h V 0 (buffer.length V)))

(define libp.view-to-list-h
  V I N -> (if (>= I N) [] [(buffer.u8 V I) | (libp.view-to-list-h V (+ I 1) N)]))

(define libp.string-bytes
  S -> (libp.view-to-list (buffer.from-string S)))

(let RangeGen (prop.smt-gen
                [[<= 0 start] [<= start end] [<= end len] [<= len 48]]
                [start end len]
                30)
  (libp.check-prop "buffer slice, equal?, copy-into! match byte-list oracle on SMT-seeded ranges"
    (prop.check-seed "buffer smt ranges" 2101 100
      (prop.bind RangeGen
        (/. M (let Start (prop.smt-value start M)
                   End (prop.smt-value end M)
                   Len (prop.smt-value len M)
                (prop.tuple [(prop.constant Start)
                             (prop.constant End)
                             (prop.list-of-length Len (prop.byte))
                             (prop.list-of-length (+ Len 4) (prop.byte))
                             (prop.fixnum-range 0 4)]))))
      (/. Case
        (let Start (nth 1 Case)
             End (nth 2 Case)
             SrcBytes (nth 3 Case)
             DstBytes (nth 4 Case)
             DstOff (nth 5 Case)
             Count (- End Start)
             SrcV (libp.view-from-list SrcBytes)
             SliceV (buffer.slice SrcV Start Count)
             ExpectedSlice (libp.list-slice SrcBytes Start Count)
             SameV (libp.view-from-list ExpectedSlice)
             DstV (libp.view-from-list DstBytes)
             _ (buffer.copy-into! DstV DstOff SrcV Start Count)
             ExpectedDst (libp.list-splice DstBytes DstOff SrcBytes Start Count)
             MutOk (if (= Count 0)
                       true
                       (let DiffV (libp.view-from-list ExpectedSlice)
                            Old (buffer.u8 DiffV 0)
                            _ (buffer.u8-> DiffV 0 (shen-jit.bit-xor Old 1))
                         (not (buffer.equal? SliceV DiffV))))
          (and (= (buffer.length SliceV) Count)
               (= (libp.view-to-list SliceV) ExpectedSlice)
               (buffer.equal? SliceV SameV)
               MutOk
               (= (libp.view-to-list DstV) ExpectedDst)))))))

\\ Buffer builder state-machine oracle: append-byte!, append!, append-string!, builder-length, finish.
(define libp.builder-op-gen
  -> (prop.bind (prop.fixnum-range 0 2) (fn libp.builder-op-by-tag)))

(define libp.builder-op-by-tag
  0 -> (prop.map (/. B [byte B]) (prop.byte))
  1 -> (prop.map (/. Bs [view Bs]) (prop.list 12 (prop.byte)))
  _ -> (prop.bind (prop.ascii 12)
         (/. S (let N (shen-jit.bytes-length S)
                 (prop.bind (prop.fixnum-range 0 N)
                   (/. Start (prop.map (/. End [str S Start End])
                               (prop.fixnum-range Start N))))))))

(define libp.run-builder-ops
  B [] Oracle -> (= (libp.view-to-list (buffer.finish B)) Oracle)
  B [[byte Byte] | Rest] Oracle
  -> (let _ (buffer.append-byte! B Byte)
          Next (append Oracle [Byte])
       (if (= (buffer.builder-length B) (length Next))
           (libp.run-builder-ops B Rest Next)
           false))
  B [[view Bs] | Rest] Oracle
  -> (let V (libp.view-from-list Bs)
          _ (buffer.append! B V)
          Next (append Oracle Bs)
       (if (= (buffer.builder-length B) (length Next))
           (libp.run-builder-ops B Rest Next)
           false))
  B [[str S Start End] | Rest] Oracle
  -> (let _ (buffer.append-string! B S Start End)
          Next (append Oracle (libp.list-slice (libp.string-bytes S) Start (- End Start)))
       (if (= (buffer.builder-length B) (length Next))
           (libp.run-builder-ops B Rest Next)
           false)))

(libp.check-prop "buffer builder operations match byte-list oracle"
  (prop.check-seed "buffer builder oracle" 2102 100
    (prop.list 16 (libp.builder-op-gen))
    (/. Ops (libp.run-builder-ops (buffer.builder 512) Ops []))))

(libp.check-prop "buffer builder enforces byte limit without corrupting state"
  (prop.check-seed "buffer builder limit" 2103 80
    (prop.tuple [(prop.fixnum-range 0 24) (prop.list 16 (prop.byte)) (prop.list 16 (prop.byte))])
    (/. Case
      (let Limit (nth 1 Case)
           A (nth 2 Case)
           B (nth 3 Case)
           Bld (buffer.builder Limit)
           LimitErr [err "buffer: builder exceeds byte limit"]
           OkA (<= (length A) Limit)
           ResA (trap-error (do (buffer.append! Bld (libp.view-from-list A)) ok)
                  (/. E [err (error-to-string E)]))
        (if (not OkA)
            (and (= ResA LimitErr) (= (buffer.builder-length Bld) 0))
            (let OkB (<= (+ (length A) (length B)) Limit)
                 ResB (trap-error (do (buffer.append! Bld (libp.view-from-list B)) ok)
                        (/. E [err (error-to-string E)]))
              (if OkB
                  (and (= ResA ok) (= ResB ok) (= (libp.view-to-list (buffer.finish Bld)) (append A B)))
                  (and (= ResA ok) (= ResB LimitErr) (= (libp.view-to-list (buffer.finish Bld)) A)))))))))

\\ ---------------------------------------------------------------------------
\\ 3. lib/word.shen + shen-jit.bswap32 algebraic and representation properties.

(define libp.hex-digit
  N -> (nth (+ N 1) ["0" "1" "2" "3" "4" "5" "6" "7" "8" "9" "a" "b" "c" "d" "e" "f"]))

(define libp.word-hex-oracle
  W Shift -> (if (< Shift 0)
                 ""
                 (let Nib (word.to-fixnum (word.bit-and (word.shr W Shift) (word.of 15)))
                   (cn (libp.hex-digit Nib) (libp.word-hex-oracle W (- Shift 4))))))

(libp.check-prop "word rotl/rotr inverses, to-fixnum round-trip, and hex oracle"
  (prop.check-seed "word laws" 3101 200
    (prop.tuple [(prop.fixnum) (prop.fixnum) (prop.fixnum-range 0 128)])
    (/. T (let X (nth 1 T)
               Y (nth 2 T)
               K (nth 3 T)
               WX (word.of X)
               WY (word.of Y)
               Hex (word.hex WX)
            (and (= (word.to-fixnum WX) X)
                 (= (word.rotr (word.rotl WX K) K) WX)
                 (= (word.rotl (word.rotr WX K) K) WX)
                 (= (word.bit-xor (word.bit-xor WX WY) WY) WX)
                 (= (word.bit-not (word.bit-and WX WY))
                    (word.bit-or (word.bit-not WX) (word.bit-not WY)))
                 (= (length (explode Hex)) 16)
                 (= Hex (libp.word-hex-oracle WX 60)))))))

(define libp.u32-gen
  -> (prop.frequency
       [(@p 1 (libp.elements [0 1 255 256 65535 65536 16777215 2147483647 2147483648 4294967295]))
        (@p 3 (prop.fixnum-range 0 4294967295))]))

(define libp.bswap32-oracle
  N -> (let B0 (shen-jit.bit-and N 255)
            B1 (shen-jit.bit-and (shen-jit.shift-right N 8) 255)
            B2 (shen-jit.bit-and (shen-jit.shift-right N 16) 255)
            B3 (shen-jit.bit-and (shen-jit.shift-right N 24) 255)
         (shen-jit.bit-or
           (shen-jit.shift-left B0 24)
           (shen-jit.bit-or
             (shen-jit.shift-left B1 16)
             (shen-jit.bit-or (shen-jit.shift-left B2 8) B3)))))

(libp.check-prop "shen-jit.bswap32 is an involution matching byte-reversal oracle"
  (prop.check-seed "bswap32 laws" 3102 200
    (libp.u32-gen)
    (/. N (let Swapped (shen-jit.bswap32 N)
            (and (= Swapped (libp.bswap32-oracle N))
                 (= (shen-jit.bswap32 Swapped) N))))))

\\ ---------------------------------------------------------------------------
\\ 4. lib/git/diff.shen: git.line-blocks Myers diff vs patch reconstruction + LCS DP oracle.

\\ Independent O(|A|*|B|) LCS length via 1D rolling DP over vectors.
(define libp.lcs-len
  A B -> (let M (length B)
              Prev (libp.zero-vec (+ M 1))
              BV (git.line-vector B)
           (libp.lcs-rows A BV M Prev)))

(define libp.zero-vec
  N -> (let V (vector N) (do (libp.zero-vec-h V 1 N) V)))

(define libp.zero-vec-h
  V I N -> (if (> I N) ok (do (vector-> V I 0) (libp.zero-vec-h V (+ I 1) N))))

(define libp.lcs-rows
  [] _ M Prev -> (<-vector Prev (+ M 1))
  [X | Xs] BV M Prev
  -> (let Cur (libp.zero-vec (+ M 1))
          _ (libp.lcs-cols X BV 1 M Prev Cur)
       (libp.lcs-rows Xs BV M Cur)))

(define libp.lcs-cols
  _ _ J M _ _ -> ok where (> J M)
  X BV J M Prev Cur
  -> (let Val (if (= X (<-vector BV J))
                  (+ 1 (<-vector Prev J))
                  (let Up (<-vector Prev (+ J 1))
                       Left (<-vector Cur J)
                    (if (>= Up Left) Up Left)))
       (do (vector-> Cur (+ J 1) Val)
           (libp.lcs-cols X BV (+ J 1) M Prev Cur))))

\\ Verify blocks are well-formed, reconstruct B from A, and have minimal edit distance.
(define libp.check-blocks-h
  A B LA LB PrevX PrevY [] Acc Cost
  -> (let RemA (libp.list-slice A PrevX (- LA PrevX))
          RemB (libp.list-slice B PrevY (- LB PrevY))
       (if (and (= (- LA PrevX) (- LB PrevY)) (= RemA RemB))
           (@p (append Acc RemA) Cost)
           (@p fail -1)))
  A B LA LB PrevX PrevY [[X0 X1 Y0 Y1] | Rest] Acc Cost
  -> (let Valid (and (>= X0 PrevX) (<= X0 X1) (<= X1 LA)
                     (>= Y0 PrevY) (<= Y0 Y1) (<= Y1 LB)
                     (or (< X0 X1) (< Y0 Y1))
                     (= (- X0 PrevX) (- Y0 PrevY)))
          GapA (if Valid (libp.list-slice A PrevX (- X0 PrevX)) [])
          GapB (if Valid (libp.list-slice B PrevY (- Y0 PrevY)) [])
       (if (and Valid (= GapA GapB))
           (let Ins (libp.list-slice B Y0 (- Y1 Y0))
                StepCost (+ (- X1 X0) (- Y1 Y0))
             (libp.check-blocks-h A B LA LB X1 Y1 Rest (append Acc GapA Ins) (+ Cost StepCost)))
           (@p fail -1))))

(define libp.flatten-groups
  [] -> []
  [G | Gs] -> (append G (libp.flatten-groups Gs)))

(libp.check-prop "git.line-blocks reconstructs B and matches minimal LCS edit distance"
  (prop.check-seed "git diff oracle" 4101 150
    (prop.bind (prop.fixnum-range 1 8)
      (/. Alpha
        (prop.tuple [(prop.constant Alpha)
                     (prop.list 24 (prop.fixnum-range 0 (- Alpha 1)))
                     (prop.list 24 (prop.fixnum-range 0 (- Alpha 1)))])))
    (/. Case
      (let Alpha (nth 1 Case)
           A (nth 2 Case)
           B (nth 3 Case)
           Blocks (git.line-blocks (git.line-vector A) (git.line-vector B) Alpha)
           Res (libp.check-blocks-h A B (length A) (length B) 0 0 Blocks [] 0)
           Minimal (- (+ (length A) (length B)) (* 2 (libp.lcs-len A B)))
           Grouped (libp.flatten-groups (git.hunk-groups Blocks))
        (and (= (fst Res) B)
             (= (snd Res) Minimal)
             (= Grouped Blocks))))))

\\ ---------------------------------------------------------------------------
\\ 5. lib/bytes.shen (native SIMD/word bytecode) against pure byte-list oracles.

(define libp.raw-from-list
  Xs -> (let B (shen-jit.bytes (length Xs))
          (do (libp.fill-raw B 0 Xs) B)))

(define libp.fill-raw
  _ _ [] -> ok
  B I [X | Xs] -> (do (shen-jit.u8! B I X) (libp.fill-raw B (+ I 1) Xs)))

(define libp.raw-to-list
  B I N -> (if (>= I N) [] [(shen-jit.u8 B I) | (libp.raw-to-list B (+ I 1) N)]))

(define libp.bytes-range-gen
  -> (prop.bind
       (prop.frequency
         [(@p 2 (libp.elements [0 1 7 8 9 15 16 17 23 24 31 32 33 47 48]))
          (@p 3 (prop.fixnum-range 0 48))])
       (/. Len
         (prop.bind (prop.fixnum-range 0 Len)
           (/. At
             (prop.bind (prop.fixnum-range At Len)
               (/. End
                 (prop.tuple [(prop.list-of-length Len (prop.byte))
                              (prop.constant At)
                              (prop.constant End)]))))))))

(define libp.find-oracle
  _ At End _ -> End where (>= At End)
  [X | Xs] At End Needle -> (if (= X Needle) At (libp.find-oracle Xs (+ At 1) End Needle)))

(libp.check-prop "bytes.find matches linear scan across SIMD and tail boundaries"
  (prop.check-seed "bytes.find oracle" 5101 150
    (prop.tuple [(libp.bytes-range-gen)
                 (prop.frequency [(@p 3 (prop.byte))
                                  (@p 1 (libp.elements [0 255 -1 256]))])])
    (/. Case
      (let R (nth 1 Case)
           Bs (nth 1 R)
           At (nth 2 R)
           End (nth 3 R)
           Needle (nth 2 Case)
           Raw (libp.raw-from-list Bs)
           Sub (libp.list-slice Bs At (- End At))
           Got (bytes.find Raw At End Needle)
           Want (if (or (< Needle 0) (> Needle 255))
                    End
                    (libp.find-oracle Sub At End Needle))
        (= Got Want)))))

(define libp.in-ranges?
  _ [] -> false
  B [[Lo Hi] | Rest] -> (or (and (>= B Lo) (<= B Hi)) (libp.in-ranges? B Rest)))

(define libp.span-oracle
  _ At End _ _ -> End where (>= At End)
  [X | Xs] At End Ranges Neg
  -> (let In (libp.in-ranges? X Ranges)
          Keep (if Neg (not In) In)
       (if Keep (libp.span-oracle Xs (+ At 1) End Ranges Neg) At)))

(define libp.span-back-oracle
  RevAt End _ _ -> End where (empty? RevAt)
  [X | Xs] Pos Ranges Neg
  -> (let In (libp.in-ranges? X Ranges)
          Keep (if Neg (not In) In)
       (if Keep (libp.span-back-oracle Xs (- Pos 1) Ranges Neg) Pos)))

(define libp.class-ranges-gen
  -> (prop.list 4
       (prop.bind (prop.byte)
         (/. A (prop.map (/. B (if (<= A B) [A B] [B A])) (prop.byte))))))

(libp.check-prop "bytes.span, span-back, class, and class-not match byte-list oracles"
  (prop.check-seed "bytes.span oracle" 5102 120
    (prop.tuple [(libp.bytes-range-gen) (libp.class-ranges-gen)])
    (/. Case
      (let R (nth 1 Case)
           Bs (nth 1 R)
           At (nth 2 R)
           End (nth 3 R)
           Ranges (nth 2 Case)
           Cls (bytes.class Ranges)
           NotCls (bytes.class-not Cls)
           Raw (libp.raw-from-list Bs)
           Sub (libp.list-slice Bs At (- End At))
        (and (= (bytes.span Raw At End Cls)
                (libp.span-oracle Sub At End Ranges false))
             (= (bytes.span Raw At End NotCls)
                (libp.span-oracle Sub At End Ranges true))
             (= (bytes.span-back Raw At End Cls)
                (libp.span-back-oracle (reverse Sub) End Ranges false)))))))

(define libp.lower-oracle
  [] _ _ _ -> []
  [B | Bs] I At End
  -> (let Out (if (and (>= I At) (< I End) (>= B 65) (<= B 90)) (+ B 32) B)
       [Out | (libp.lower-oracle Bs (+ I 1) At End)]))

(define libp.hex-bytes-oracle
  [] -> ""
  [B | Bs] -> (cn (libp.hex-digit (shen-jit.shift-right B 4))
                  (cn (libp.hex-digit (shen-jit.bit-and B 15))
                      (libp.hex-bytes-oracle Bs))))

(define libp.upper-ascii
  S -> (let Raw (shen-jit.string->bytes S)
            N (shen-jit.bytes-length Raw)
         (do (libp.upper-raw! Raw 0 N) (shen-jit.bytes->string Raw 0 N))))

(define libp.upper-raw!
  B I N -> ok where (>= I N)
  B I N -> (let C (shen-jit.u8 B I)
                _ (if (and (>= C 97) (<= C 122)) (shen-jit.u8! B I (- C 32)) ok)
             (libp.upper-raw! B (+ I 1) N)))

(define libp.repeat-byte
  0 _ -> []
  N B -> [B | (libp.repeat-byte (- N 1) B)])

(libp.check-prop "bytes.lower!, hex, and unhex! match oracles and preserve outside bytes"
  (prop.check-seed "bytes.lower/hex oracle" 5103 120
    (prop.tuple [(libp.bytes-range-gen) (prop.fixnum-range 0 4)])
    (/. Case
      (let R (nth 1 Case)
           Bs (nth 1 R)
           At (nth 2 R)
           End (nth 3 R)
           DstOff (nth 2 Case)
           Len (length Bs)
           Sub (libp.list-slice Bs At (- End At))
           SubLen (- End At)
           RawLow (libp.raw-from-list Bs)
           _ (bytes.lower! RawLow At End)
           LowOk (= (libp.raw-to-list RawLow 0 Len) (libp.lower-oracle Bs 0 At End))
           RawHex (libp.raw-from-list Bs)
           HexStr (bytes.hex RawHex At End)
           HexOk (= HexStr (libp.hex-bytes-oracle Sub))
           UpHex (libp.upper-ascii HexStr)
           Dst1 (libp.raw-from-list (libp.repeat-byte (+ SubLen DstOff 2) 170))
           Dst2 (libp.raw-from-list (libp.repeat-byte (+ SubLen DstOff 2) 170))
           U1 (bytes.unhex! Dst1 DstOff HexStr 0 (* SubLen 2))
           U2 (bytes.unhex! Dst2 DstOff UpHex 0 (* SubLen 2))
           ExpectedDst (append (libp.repeat-byte DstOff 170) Sub [170 170])
           OddBad (= (bytes.unhex! (shen-jit.bytes (+ SubLen 1)) 0 (cn HexStr "a") 0 (+ (* SubLen 2) 1)) [])
           BadChar (= (bytes.unhex! (shen-jit.bytes (+ SubLen 1)) 0 (cn HexStr "g0") 0 (+ (* SubLen 2) 2)) [])
        (and LowOk HexOk
             (= U1 Dst1) (= U2 Dst2)
             (= (libp.raw-to-list Dst1 0 (+ SubLen DstOff 2)) ExpectedDst)
             (= (libp.raw-to-list Dst2 0 (+ SubLen DstOff 2)) ExpectedDst)
             OddBad BadChar)))))

(define libp.decimal-oracle
  [] _ -> -1
  Digits Limit -> (libp.decimal-oracle-h Digits 0 (fxquotient Limit 10) (fxremainder Limit 10)))

(define libp.decimal-oracle-h
  [] V _ _ -> V
  [C | Cs] V T R -> (let D (- C 48)
                      (cases (or (< D 0) (> D 9)) -1
                             (or (> V T) (and (= V T) (> D R))) -2
                             true (libp.decimal-oracle-h Cs (+ (* V 10) D) T R))))

(define libp.dec-bytes-gen
  -> (prop.list 18
       (prop.frequency [(@p 6 (prop.fixnum-range 48 57))
                        (@p 1 (libp.elements [47 58 45 32 97]))])))

\\ A number written out, after up to two zeros, with a limit one below it, at it or one above it, up to
\\ the greatest fixnum: random digits fall at their limit almost never, none of 150 cases did.
(define libp.dec-at-limit-gen
  -> (prop.bind
       (prop.tuple [(prop.frequency
                      [(@p 1 (libp.elements [0 9 10 99 100 1000000 2305843009213693950 2305843009213693951]))
                       (@p 2 (prop.fixnum-range 0 1000000000))])
                    (prop.fixnum-range 0 2)])
       (/. VZ (let V (hd VZ)
                   Digits (append (libp.repeat-byte (nth 2 VZ) 48) (libp.string-bytes (str V)))
                (prop.map (/. D [Digits (if (and (= D 1) (= V 2305843009213693951)) V (+ V D))])
                          (libp.elements [-1 0 1]))))))

(libp.check-prop "bytes.decimal matches overflow-safe decimal oracle"
  (prop.check-seed "bytes.decimal oracle" 5104 150
    (prop.frequency
      [(@p 2 (prop.tuple [(libp.dec-bytes-gen)
                          (prop.frequency [(@p 1 (libp.elements [-1 0 1 9 10 99 100 1000000 2305843009213693951]))
                                           (@p 2 (prop.fixnum-range 0 1000000))])]))
       (@p 1 (libp.dec-at-limit-gen))])
    (/. Case
      (let Bs (nth 1 Case)
           Limit (nth 2 Case)
           Raw (libp.raw-from-list Bs)
           N (length Bs)
           Want (if (< Limit 0)
                    (if (empty? Bs) -1
                        (let C (hd Bs) (if (and (>= C 48) (<= C 57)) -2 -1)))
                    (if (empty? Bs) -1 (libp.decimal-oracle Bs Limit)))
        (= (bytes.decimal Raw 0 N Limit) Want)))))

\\ ---------------------------------------------------------------------------
\\ 6. lib/hyperloglog/: merge algebra (idempotence, commutativity, associativity,
\\    union equivalence, and order independence) across sparse and dense sketches.

(define libp.hll-from-keys
  P Keys -> (libp.hll-add-all (hyperloglog.new P) Keys))

(define libp.hll-add-all
  S [] -> S
  S [K | Ks] -> (libp.hll-add-all (hyperloglog.add-string! S K) Ks))

(define libp.hll-keys-gen
  -> (prop.list 50 (prop.map (/. N (cn "k:" (str N))) (prop.fixnum-range 0 80))))

(libp.check-prop "hyperloglog merge! is idempotent, commutative, associative, and matches union"
  (prop.check-seed "hyperloglog merge laws" 6101 50
    (prop.tuple [(prop.fixnum-range 4 8)
                 (libp.hll-keys-gen)
                 (libp.hll-keys-gen)
                 (libp.hll-keys-gen)])
    (/. Case
      (let P (nth 1 Case)
           A (nth 2 Case)
           B (nth 3 Case)
           C (nth 4 Case)
           SA (libp.hll-from-keys P A)
           SA2 (libp.hll-from-keys P A)
           _ (hyperloglog.merge! SA2 (libp.hll-from-keys P A))
           Idem (and (= (hyperloglog.sparse? SA) (hyperloglog.sparse? SA2))
                     (= (hyperloglog.estimate SA) (hyperloglog.estimate SA2)))
           SAB (libp.hll-from-keys P A)
           _ (hyperloglog.merge! SAB (libp.hll-from-keys P B))
           SBA (libp.hll-from-keys P B)
           _ (hyperloglog.merge! SBA (libp.hll-from-keys P A))
           Union (libp.hll-from-keys P (append A B))
           RevUnion (libp.hll-from-keys P (reverse (append A B)))
           CommUnion (and (= (hyperloglog.sparse? SAB) (hyperloglog.sparse? SBA))
                          (= (hyperloglog.sparse? SAB) (hyperloglog.sparse? Union))
                          (= (hyperloglog.estimate SAB) (hyperloglog.estimate SBA))
                          (= (hyperloglog.estimate SAB) (hyperloglog.estimate Union))
                          (= (hyperloglog.estimate Union) (hyperloglog.estimate RevUnion)))
           Left (libp.hll-from-keys P A)
           _ (hyperloglog.merge! Left (libp.hll-from-keys P B))
           _ (hyperloglog.merge! Left (libp.hll-from-keys P C))
           BC (libp.hll-from-keys P B)
           _ (hyperloglog.merge! BC (libp.hll-from-keys P C))
           Right (libp.hll-from-keys P A)
           _ (hyperloglog.merge! Right BC)
           Assoc (and (= (hyperloglog.sparse? Left) (hyperloglog.sparse? Right))
                      (= (hyperloglog.estimate Left) (hyperloglog.estimate Right)))
        (and Idem CommUnion Assoc)))))

(output "~A passed, ~A failed~%" (value libp.*passed*) (value libp.*failed*))
