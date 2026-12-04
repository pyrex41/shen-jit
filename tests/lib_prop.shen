\\ Library oracle and round-trip property tests over lib/prop.shen and lib/prop/smt.shen.
\\ Covers lib/json.shen, lib/buffer.shen, lib/word.shen (+ shen-jit.bswap32), and lib/git/diff.shen.
\\   build/shen-jit eval -m prop -m prop/smt -m json -m buffer -m option -m word \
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

\\ Duplicate keys in objects with 2..16 keys (covering both list <= 8 and dict > 8 paths).
(define libp.dup-object-json
  N DupIdx -> (let Keys (libp.distinct-keys N "k")
                   DupKey (nth DupIdx Keys)
                   AllKeys (append Keys [DupKey])
                (cn "{" (cn (libp.join-kv AllKeys) "}"))))

(define libp.join-kv
  [] -> ""
  [K] -> (cn "c#34;" (cn K "c#34;:1"))
  [K | Ks] -> (cn "c#34;" (cn K (cn "c#34;:1," (libp.join-kv Ks)))))

(libp.check-prop "json rejects duplicate keys across list and dict object sizes"
  (prop.check-seed "json duplicate keys" 1103 80
    (prop.bind (prop.fixnum-range 1 16)
      (/. N (prop.pair (prop.constant N) (prop.fixnum-range 1 N))))
    (/. P (let Text (libp.dup-object-json (fst P) (snd P))
            (trap-error (do (json.parse Text []) false) (/. E true))))))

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
           OkA (<= (length A) Limit)
           ResA (trap-error (do (buffer.append! Bld (libp.view-from-list A)) ok) (/. E err))
        (if (not OkA)
            (and (= ResA err) (= (buffer.builder-length Bld) 0))
            (let OkB (<= (+ (length A) (length B)) Limit)
                 ResB (trap-error (do (buffer.append! Bld (libp.view-from-list B)) ok) (/. E err))
              (if OkB
                  (and (= ResA ok) (= ResB ok) (= (libp.view-to-list (buffer.finish Bld)) (append A B)))
                  (and (= ResA ok) (= ResB err) (= (libp.view-to-list (buffer.finish Bld)) A)))))))))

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

(output "~A passed, ~A failed~%" (value libp.*passed*) (value libp.*failed*))
