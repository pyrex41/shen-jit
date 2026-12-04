\\ Compiler-equivalence property tests over lib/prop.shen.
\\ Generates small typed functions (expressions, div/shift/bit ops, float registers, word registers,
\\ counting loops, narrowed view loops, floats/words array loops, and cached-memory copy-bytes loops),
\\ compiles each both sealed + annotated under (tc +) + (optimise +) and unoptimized/boxed, and
\\ asserts the same value or the same error on edge-biased inputs.
\\   build/shen-jit eval -m prop -m numbers -m buffer -m word -m floats -m words -l tests/lower_prop.shen

(set lp.*passed* 0)
(set lp.*failed* 0)
(set lp.*compared* 0)
(set lp.*returned* 0)
(set lp.*seq* 0)

(set lp.*max-fixnum* 2305843009213693951)
(set lp.*min-fixnum* (- -2305843009213693951 1))
(set lp.*vx* (intern "X"))
(set lp.*vy* (intern "Y"))
(set lp.*va* (intern "A"))
(set lp.*vb* (intern "B"))
(set lp.*vi* (intern "I"))
(set lp.*vn* (intern "N"))
(set lp.*vacc* (intern "Acc"))
(set lp.*vv* (intern "V"))
(set lp.*vend* (intern "End"))
(set lp.*vdst* (intern "Dst"))
(set lp.*vs* (intern "S"))
(set lp.*vk* (intern "K"))
(set lp.*vw* (intern "W"))
(set lp.*vf* (intern "F"))

(define lp.next-id
  -> (let N (+ 1 (value lp.*seq*))
       (do (set lp.*seq* N) N)))

(define lp.fresh-sym
  Prefix -> (intern (cn Prefix (str (lp.next-id)))))

(define lp.check
  Name Expected Got -> (if (= Expected Got)
                           (set lp.*passed* (+ 1 (value lp.*passed*)))
                           (do (output "FAIL ~A: expected ~S, got ~S~%" Name Expected Got)
                               (set lp.*failed* (+ 1 (value lp.*failed*))))))

\\ A property passes only if at least a quarter of the runs it compared returned a value on both
\\ sides, so that a harness whose every run raises, as a call that cannot reach the function does,
\\ fails instead of comparing errors alone.
(define lp.check-prop
  Name Res -> (let Compared (value lp.*compared*)
                   Returned (value lp.*returned*)
                   _ (set lp.*compared* 0)
                   _ (set lp.*returned* 0)
                (cases (not (prop.passed? Res))
                         (do (output "FAIL ~A~%~A~%" Name (prop.format Res))
                             (set lp.*failed* (+ 1 (value lp.*failed*))))
                       (< (* 4 Returned) Compared)
                         (do (output "FAIL ~A: only ~A of ~A runs returned a value~%" Name Returned Compared)
                             (set lp.*failed* (+ 1 (value lp.*failed*))))
                       true (set lp.*passed* (+ 1 (value lp.*passed*))))))

\\ Exact value comparison: distinguishes fixnums from floats, handles NaN and -0.0. A NaN is the
\\ number neither below nor at or above 0: = cannot tell, as it is true for a NaN and itself.
(define lp.nan?
  X -> (and (number? X) (not (or (< X 0) (>= X 0)))))

(define lp.same-val?
  A B -> (cases (and (lp.nan? A) (lp.nan? B)) true
                (or (lp.nan? A) (lp.nan? B)) false
                (and (number? A) (number? B))
                  (and (= A B)
                       (= (shen-jit.fixnum? A) (shen-jit.fixnum? B))
                       (if (and (not (shen-jit.fixnum? A)) (= A 0))
                           (= (str A) (str B))
                           true))
                true (= A B)))

\\ Both sides run in the same runtime, so where both raise they raise the same error.
(define lp.same-outcome?
  [ok A] [ok B] -> (do (set lp.*compared* (+ 1 (value lp.*compared*)))
                       (set lp.*returned* (+ 1 (value lp.*returned*)))
                       (lp.same-val? A B))
  [err E] [err E] -> (do (set lp.*compared* (+ 1 (value lp.*compared*))) true)
  _ _ -> false)

\\ F is a function's name: a symbol is no function, so each call goes through function.
(define lp.run1
  F X -> (trap-error [ok ((function F) X)] (/. E [err (error-to-string E)])))

(define lp.run2
  F X Y -> (trap-error [ok ((function F) X Y)] (/. E [err (error-to-string E)])))

(define lp.run3
  F X Y Z -> (trap-error [ok ((function F) X Y Z)] (/. E [err (error-to-string E)])))

(define lp.run4
  F A B C D -> (trap-error [ok ((function F) A B C D)] (/. E [err (error-to-string E)])))

\\ Compile a typed function (sealed + optimise + tc+) and an unannotated/unsealed reference.
\\ TypeSig is the list inside { ... }, e.g. [fixnum --> fixnum --> fixnum].
\\ MakeClauses takes the function name symbol and returns the clause list [P1 P2 -> Body ...].
(define lp.compile-typed-pair
  TypeSig MakeClauses -> (lp.compile-typed-pair-with TypeSig MakeClauses MakeClauses))

\\ The same with the reference's clauses made apart, to plant a difference.
(define lp.compile-typed-pair-with
  TypeSig MakeOpt MakeRef
  -> (let Opt (lp.fresh-sym "lp.opt.")
          Ref (lp.fresh-sym "lp.ref.")
          OptDef [define Opt | (append [{ | (append TypeSig [}])] (MakeOpt Opt))]
          RefDef [define Ref | (MakeRef Ref)]
          _ (shen-jit.finally
              (freeze (do (tc +)
                          (optimise +)
                          (shen-jit.seal +)
                          (let Table (shen.typetable OptDef)
                            (do (trap-error (shen.assumetypes Table)
                                  (/. E (shen.unwind-types E Table)))
                                (trap-error (shen-jit.work-through [OptDef] (address-> (absvector 2) 0 [OptDef]) false)
                                  (/. E (shen.unwind-types E Table)))))))
              (freeze (do (shen-jit.seal -)
                          (optimise -)
                          (tc -))))
          _ (shen-jit.finally
              (freeze (do (tc -)
                          (optimise -)
                          (shen-jit.seal -)
                          (eval RefDef)))
              (freeze (do (shen-jit.seal -) (optimise -) (tc -))))
          Ann (tl (get Opt shen-jit.annotated))
       (if Ann
           (@p Opt Ref)
           (error "lp.compile-typed-pair: ~A was not compiled annotated" Opt))))

\\ Compile an untyped sealed function vs an unsealed reference (e.g. for cached-memory loops
\\ that accept polymorphic or invalid arguments to test error paths).
(define lp.compile-sealed-pair
  MakeClauses
  -> (let Opt (lp.fresh-sym "lp.sopt.")
          Ref (lp.fresh-sym "lp.sref.")
          OptDef [define Opt | (MakeClauses Opt)]
          RefDef [define Ref | (MakeClauses Ref)]
          _ (shen-jit.finally
              (freeze (do (tc -) (optimise -) (shen-jit.seal +) (eval OptDef)))
              (freeze (shen-jit.seal -)))
          _ (shen-jit.finally
              (freeze (do (tc -) (optimise -) (shen-jit.seal -) (eval RefDef)))
              (freeze (shen-jit.seal -)))
       (@p Opt Ref)))

(define lp.all-pairs?
  _ [] -> true
  Pred [X | Xs] -> (if (Pred X) (lp.all-pairs? Pred Xs) false))

(define lp.elements
  Xs -> (prop.one-of (map (fn prop.constant) Xs)))

(define lp.max0
  N -> (if (> N 0) N 0))

(define lp.bin
  Op L R -> (prop.map (/. P [Op (hd P) (hd (tl P))]) (prop.tuple [L R])))

\\ ---------------------------------------------------------------------------
\\ 1. Guarded fixnum arithmetic, comparisons, not / and-not expressions.

(define lp.fx-const-gen
  -> (lp.elements [0 1 -1 2 -2 7 63 (value lp.*max-fixnum*) (value lp.*min-fixnum*)]))

(define lp.fx-cmp-gen
  Depth -> (prop.bind (prop.fixnum-range 0 6) (/. Tag (lp.fx-cmp-by-tag Tag Depth))))

(define lp.fx-cmp-by-tag
  0 D -> (lp.bin fx<  (lp.fx-expr-gen D) (lp.fx-expr-gen D))
  1 D -> (lp.bin fx<= (lp.fx-expr-gen D) (lp.fx-expr-gen D))
  2 D -> (lp.bin fx>  (lp.fx-expr-gen D) (lp.fx-expr-gen D))
  3 D -> (lp.bin fx>= (lp.fx-expr-gen D) (lp.fx-expr-gen D))
  4 D -> (lp.bin fx=  (lp.fx-expr-gen D) (lp.fx-expr-gen D))
  5 D -> (prop.map (/. C [not C]) (lp.fx-cmp-gen (if (> D 0) (- D 1) 0)))
  _ _ -> (prop.map (/. P [and (hd P) [not (hd (tl P))]])
           (prop.tuple [(lp.fx-cmp-gen 0) (lp.fx-cmp-gen 0)])))

(define lp.fx-expr-gen
  0 -> (prop.frequency [(@p 3 (prop.constant (value lp.*vx*)))
                        (@p 3 (prop.constant (value lp.*vy*)))
                        (@p 2 (lp.fx-const-gen))])
  D -> (let Sub (lp.fx-expr-gen (- D 1))
         (prop.bind (prop.fixnum-range 0 8) (/. Tag (lp.fx-expr-by-tag Tag (- D 1) Sub)))))

(define lp.fx-expr-by-tag
  0 _ _   -> (prop.constant (value lp.*vx*))
  1 _ _   -> (prop.constant (value lp.*vy*))
  2 _ _   -> (lp.fx-const-gen)
  3 _ Sub -> (lp.bin fx+ Sub Sub)
  4 _ Sub -> (lp.bin fx- Sub Sub)
  5 _ Sub -> (lp.bin fx* Sub Sub)
  6 _ Sub -> (lp.bin shen-jit.bit-and Sub Sub)
  7 _ Sub -> (lp.bin shen-jit.bit-xor Sub Sub)
  _ D Sub -> (prop.map (/. T [if (hd T) (nth 2 T) (nth 3 T)])
               (prop.tuple [(lp.fx-cmp-gen D) Sub Sub])))

(define lp.fx-inputs-gen
  -> (prop.list-of-length 6 (prop.tuple [(prop.fixnum) (prop.fixnum)])))

(lp.check-prop "typed fixnum/cmp/not expressions match boxed reference"
  (prop.check-seed "typed fixnum expressions" 101 50
    (prop.tuple [(lp.fx-expr-gen 2) (lp.fx-inputs-gen)])
    (/. Case
      (let Body (hd Case)
           Inputs (append [[0 0] [0 -1] [-1 1]
                           [(value lp.*max-fixnum*) 1]
                           [(value lp.*min-fixnum*) -1]
                           [(value lp.*min-fixnum*) (value lp.*max-fixnum*)]]
                          (hd (tl Case)))
           Pair (lp.compile-typed-pair [fixnum --> fixnum --> fixnum]
                  (/. Name [(value lp.*vx*) (value lp.*vy*) -> Body]))
           Opt (fst Pair)
           Ref (snd Pair)
        (lp.all-pairs?
          (/. XY (lp.same-outcome? (lp.run2 Opt (hd XY) (hd (tl XY)))
                                   (lp.run2 Ref (hd XY) (hd (tl XY)))))
          Inputs)))))

\\ ---------------------------------------------------------------------------
\\ 2. Float register arithmetic, comparisons (including NaN and -0.0), and fx->fl.

(define lp.fl-const-gen
  -> (lp.elements [[float 0] [float 1] [float -1] [float 0.5] [float -2.5]]))

(define lp.fl-cmp-gen
  D -> (let Sub (lp.fl-expr-gen D)
         (prop.bind (prop.fixnum-range 0 5) (/. Tag (lp.fl-cmp-by-tag Tag Sub)))))

(define lp.fl-cmp-by-tag
  0 Sub -> (lp.bin fl<  Sub Sub)
  1 Sub -> (lp.bin fl<= Sub Sub)
  2 Sub -> (lp.bin fl>  Sub Sub)
  3 Sub -> (lp.bin fl>= Sub Sub)
  4 Sub -> (lp.bin =    Sub Sub)
  _ _   -> (prop.map (/. C [not C]) (lp.fl-cmp-gen 0)))

(define lp.fl-expr-gen
  0 -> (prop.frequency [(@p 3 (prop.constant (value lp.*va*)))
                        (@p 3 (prop.constant (value lp.*vb*)))
                        (@p 2 (lp.fl-const-gen))
                        (@p 1 (prop.constant [fx->fl 3]))])
  D -> (let Sub (lp.fl-expr-gen (- D 1))
         (prop.bind (prop.fixnum-range 0 7) (/. Tag (lp.fl-expr-by-tag Tag (- D 1) Sub)))))

(define lp.fl-expr-by-tag
  0 _ _   -> (prop.constant (value lp.*va*))
  1 _ _   -> (prop.constant (value lp.*vb*))
  2 _ _   -> (lp.fl-const-gen)
  3 _ Sub -> (lp.bin fl+ Sub Sub)
  4 _ Sub -> (lp.bin fl- Sub Sub)
  5 _ Sub -> (lp.bin fl* Sub Sub)
  6 _ Sub -> (lp.bin fl/ Sub Sub)
  _ D Sub -> (prop.map (/. T [if (hd T) (nth 2 T) (nth 3 T)])
               (prop.tuple [(lp.fl-cmp-gen D) Sub Sub])))

(lp.check-prop "typed float register expressions match boxed reference"
  (prop.check-seed "typed float expressions" 202 40
    (prop.tuple [(lp.fl-expr-gen 2) (prop.list-of-length 6 (prop.tuple [(prop.float) (prop.float)]))])
    (/. Case
      (let Body (hd Case)
           Inputs (append [[(shen-jit.float 0) (shen-jit.float 0)]
                           [(shen-jit.float 1) (shen-jit.float -1)]
                           [0.5 2.5]]
                          (hd (tl Case)))
           Pair (lp.compile-typed-pair [float --> float --> float]
                  (/. Name [(value lp.*va*) (value lp.*vb*) -> Body]))
           Opt (fst Pair)
           Ref (snd Pair)
        (lp.all-pairs?
          (/. AB (lp.same-outcome? (lp.run2 Opt (hd AB) (hd (tl AB)))
                                   (lp.run2 Ref (hd AB) (hd (tl AB)))))
          Inputs)))))

\\ ---------------------------------------------------------------------------
\\ 3. Counting-up and counting-down typed tail-recursive loops.
\\    Each generated loop has a clean induction variable so registers.shen unboxes it
\\    and runs edge bounds (including around 0, MIN_FIXNUM, and MAX_FIXNUM) with <= 24 steps.

(define lp.loop-spec-gen
  -> (prop.tuple
       [(lp.elements [up-ge up-gt up-eq down-lt down-le down-eq])
        (prop.fixnum-range 1 4)
        (lp.elements [add sub xor cond-add])
        (prop.fixnum-range 0 20)
        (lp.elements [zero small neg near-max near-min])]))

(define lp.loop-exit
  up-ge   -> [fx>= (value lp.*vi*) (value lp.*vn*)]
  up-gt   -> [fx> (value lp.*vi*) (value lp.*vn*)]
  up-eq   -> [fx= (value lp.*vi*) (value lp.*vn*)]
  down-lt -> [fx< (value lp.*vi*) (value lp.*vn*)]
  down-le -> [fx<= (value lp.*vi*) (value lp.*vn*)]
  down-eq -> [fx= (value lp.*vi*) (value lp.*vn*)])

(define lp.loop-step
  Dir RawStep -> (let Step (if (or (= Dir up-eq) (= Dir down-eq)) 1 RawStep)
                   (if (or (= Dir up-ge) (= Dir up-gt) (= Dir up-eq))
                       [fx+ (value lp.*vi*) Step]
                       [fx- (value lp.*vi*) Step])))

(define lp.loop-acc
  add      -> [fx+ (value lp.*vacc*) (value lp.*vi*)]
  sub      -> [fx- (value lp.*vacc*) (value lp.*vi*)]
  xor      -> [shen-jit.bit-xor (value lp.*vacc*) (value lp.*vi*)]
  cond-add -> [if [fx< (value lp.*vi*) (value lp.*vn*)] [fx+ (value lp.*vacc*) 1] [fx- (value lp.*vacc*) 1]])

(define lp.loop-bounds
  Dir Span Anchor
  -> (let Up (or (= Dir up-ge) (= Dir up-gt) (= Dir up-eq))
       (lp.loop-anchor-bounds Anchor Up Span)))

(define lp.loop-anchor-bounds
  zero     Up Span -> (if Up [0 Span] [Span 0])
  small    Up Span -> (if Up [-5 (- Span 5)] [(- Span 5) -5])
  neg      Up Span -> (if Up [(- 0 (+ Span 3)) -3] [-3 (- 0 (+ Span 3))])
  near-max Up Span -> (let Hi (- (value lp.*max-fixnum*) 2)
                           Lo (- Hi Span)
                        (if Up [Lo Hi] [Hi Lo]))
  _        Up Span -> (let Lo (+ (value lp.*min-fixnum*) 2)
                           Hi (+ Lo Span)
                        (if Up [Lo Hi] [Hi Lo])))

(lp.check-prop "counting-up and counting-down typed loops match boxed reference"
  (prop.check-seed "typed counting loops" 303 50
    (prop.tuple [(lp.loop-spec-gen) (prop.fixnum)])
    (/. Case
      (let Spec (hd Case)
           Acc0 (hd (tl Case))
           Dir (nth 1 Spec)
           RawStep (nth 2 Spec)
           AccKind (nth 3 Spec)
           Span (nth 4 Spec)
           Anchor (nth 5 Spec)
           Bounds (lp.loop-bounds Dir Span Anchor)
           I0 (hd Bounds)
           N0 (hd (tl Bounds))
           Exit (lp.loop-exit Dir)
           NextI (lp.loop-step Dir RawStep)
           NextAcc (lp.loop-acc AccKind)
           VI (value lp.*vi*)
           VN (value lp.*vn*)
           VAcc (value lp.*vacc*)
           Pair (lp.compile-typed-pair [fixnum --> fixnum --> fixnum --> fixnum]
                  (/. Name [VI VN VAcc -> [if Exit VAcc [Name NextI VN NextAcc]]]))
           Opt (fst Pair)
           Ref (snd Pair)
        (and (lp.same-outcome? (lp.run3 Opt I0 N0 Acc0) (lp.run3 Ref I0 N0 Acc0))
             \\ Also test empty/already-exited loop (N0, N0) and immediate overflow edge near MAX/MIN.
             (lp.same-outcome? (lp.run3 Opt N0 N0 Acc0) (lp.run3 Ref N0 N0 Acc0)))))))

\\ ---------------------------------------------------------------------------
\\ 4. Narrowed buffer view loops (u8, u16-be, u32-be, and mutating u8->).

(define lp.clone-view
  V -> (let N (buffer.length V)
            Copy (buffer.new N)
            _ (buffer.copy-into! Copy 0 V 0 N)
         Copy))

(define lp.view-bytes-list
  V I N -> (if (>= I N) [] [(buffer.u8 V I) | (lp.view-bytes-list V (+ I 1) N)]))

(define lp.view-read-spec-gen
  -> (prop.tuple
       [(lp.elements [u8 u16 u32])
        (prop.fixnum-range 1 4)
        (prop.fixnum-range -2 4)]))

(define lp.view-read-expr
  u8  V I -> [buffer.u8 V I]
  u16 V I -> [buffer.u16-be V I]
  _   V I -> [buffer.u32-be V I])

(lp.check-prop "narrowed typed view read loops match boxed reference"
  (prop.check-seed "typed view read loops" 404 40
    (prop.tuple [(lp.view-read-spec-gen) (prop.view 24) (prop.fixnum-range -2 3)])
    (/. Case
      (let Spec (hd Case)
           V (nth 2 Case)
           StartOff (nth 3 Case)
           Kind (nth 1 Spec)
           Step (nth 2 Spec)
           EndBias (nth 3 Spec)
           VV (value lp.*vv*)
           VI (value lp.*vi*)
           VEnd (value lp.*vend*)
           VAcc (value lp.*vacc*)
           ReadExpr (lp.view-read-expr Kind VV VI)
           Lim (lp.max0 (+ (buffer.length V) EndBias))
           \\ Keep loop trip count bounded by clamping StartOff to [-2, Lim + 2].
           Start (if (< StartOff -2) -2 StartOff)
           Pair (lp.compile-typed-pair [buffer.view --> fixnum --> fixnum --> fixnum --> fixnum]
                  (/. Name [VV VI VEnd VAcc -> [if [fx>= VI VEnd]
                                                   VAcc
                                                   [Name VV [fx+ VI Step] VEnd [fx+ VAcc ReadExpr]]]]))
           Opt (fst Pair)
           Ref (snd Pair)
        (and (lp.same-outcome? (lp.run4 Opt V 0 (buffer.length V) 0)
                               (lp.run4 Ref V 0 (buffer.length V) 0))
             (lp.same-outcome? (lp.run4 Opt V Start Lim 0)
                               (lp.run4 Ref V Start Lim 0)))))))

(lp.check-prop "narrowed typed view write loops match boxed reference"
  (prop.check-seed "typed view write loops" 505 30
    (prop.tuple [(prop.view 20) (prop.fixnum-range 1 3) (prop.fixnum-range -1 3) (prop.byte)])
    (/. Case
      (let V (nth 1 Case)
           Step (nth 2 Case)
           EndBias (nth 3 Case)
           SeedByte (nth 4 Case)
           V1 (lp.clone-view V)
           V2 (lp.clone-view V)
           Lim (lp.max0 (+ (buffer.length V) EndBias))
           VV (value lp.*vv*)
           VI (value lp.*vi*)
           VEnd (value lp.*vend*)
           VB (value lp.*vb*)
           Pair (lp.compile-typed-pair [buffer.view --> fixnum --> fixnum --> fixnum --> fixnum]
                  (/. Name [VV VI VEnd VB -> [if [fx>= VI VEnd]
                                                 VI
                                                 [do [buffer.u8-> VV VI [shen-jit.bit-and [fx+ VB VI] 255]]
                                                     [Name VV [fx+ VI Step] VEnd VB]]]]))
           Opt (fst Pair)
           Ref (snd Pair)
           R1 (lp.run4 Opt V1 0 Lim SeedByte)
           R2 (lp.run4 Ref V2 0 Lim SeedByte)
        (and (lp.same-outcome? R1 R2)
             (= (lp.view-bytes-list V1 0 (buffer.length V1))
                (lp.view-bytes-list V2 0 (buffer.length V2))))))))

\\ ---------------------------------------------------------------------------
\\ 5. shen-jit.copy-bytes inside sealed loops with cached memory.
\\    Exercises zero-length copies, non-buffer sources, strings, and OOB counts.

(define lp.clone-bytes
  Src -> (let N (shen-jit.bytes-length Src)
              Out (shen-jit.bytes N)
           (do (shen-jit.copy-bytes Out 0 Src 0 N) Out)))

(define lp.bytes-to-list
  B I N -> (if (>= I N) [] [(shen-jit.u8 B I) | (lp.bytes-to-list B (+ I 1) N)]))

(define lp.copy-src-gen
  -> (prop.bind (prop.fixnum-range 0 3) (fn lp.copy-src-by-tag)))

(define lp.copy-src-by-tag
  0 -> (prop.bytes 16)
  1 -> (prop.string 16)
  2 -> (prop.constant (shen-jit.bytes 0))
  _ -> (lp.elements [42 [] true]))

(lp.check-prop "cached-memory copy-bytes loops match unsealed reference"
  (prop.check-seed "cached-memory copy-bytes" 606 50
    (prop.tuple [(prop.bytes 16)
                 (lp.copy-src-gen)
                 (lp.elements [-1 0 1 2 4 8])
                 (lp.elements [-1 0 1 2 4 8])
                 (lp.elements [-1 0 1 2 4 8 20])
                 (prop.fixnum-range 0 4)])
    (/. Case
      (let DstInit (nth 1 Case)
           Src (nth 2 Case)
           DstOff (nth 3 Case)
           SrcOff (nth 4 Case)
           Count (nth 5 Case)
           Iters (nth 6 Case)
           Dst1 (lp.clone-bytes DstInit)
           Dst2 (lp.clone-bytes DstInit)
           VDst (value lp.*vdst*)
           VS (value lp.*vs*)
           VI (value lp.*vi*)
           VN (value lp.*vn*)
           Pair (lp.compile-sealed-pair
                  (/. Name [VDst VS VI VN ->
                             [if [>= VI VN]
                                 VI
                                 [do [shen-jit.copy-bytes VDst DstOff VS SrcOff Count]
                                     [Name VDst VS [+ VI 1] VN]]]]))
           Opt (fst Pair)
           Ref (snd Pair)
           R1 (lp.run4 Opt Dst1 Src 0 Iters)
           R2 (lp.run4 Ref Dst2 Src 0 Iters)
        (and (lp.same-outcome? R1 R2)
             (= (lp.bytes-to-list Dst1 0 (shen-jit.bytes-length Dst1))
                (lp.bytes-to-list Dst2 0 (shen-jit.bytes-length Dst2))))))))

(define lp.same-list?
  [] [] -> true
  [A | As] [B | Bs] -> (and (lp.same-val? A B) (lp.same-list? As Bs))
  _ _ -> false)

\\ ---------------------------------------------------------------------------
\\ 5b. Fixnum division, remainder, bit-or, bit-not, shift-left, and shift-right.

(define lp.fx-div-expr-gen
  0 -> (prop.frequency [(@p 3 (prop.constant (value lp.*vx*)))
                        (@p 3 (prop.constant (value lp.*vy*)))
                        (@p 2 (lp.elements [0 1 -1 2 3 7 63 (value lp.*min-fixnum*) (value lp.*max-fixnum*)]))])
  D -> (let Sub (lp.fx-div-expr-gen (- D 1))
         (prop.bind (prop.fixnum-range 0 8) (/. Tag (lp.fx-div-expr-by-tag Tag Sub)))))

(define lp.fx-div-expr-by-tag
  0 _   -> (prop.constant (value lp.*vx*))
  1 _   -> (prop.constant (value lp.*vy*))
  2 _   -> (lp.elements [0 1 -1 2 7 63 (value lp.*min-fixnum*) (value lp.*max-fixnum*)])
  3 Sub -> (lp.bin fxquotient Sub (lp.elements [1 -1 2 -2 7 0]))
  4 Sub -> (lp.bin fxremainder Sub (lp.elements [1 -1 2 -2 7 0]))
  5 Sub -> (lp.bin shen-jit.bit-or Sub Sub)
  6 Sub -> (prop.map (/. E [shen-jit.bit-not E]) Sub)
  7 Sub -> (lp.bin shen-jit.shift-left Sub (lp.elements [0 1 2 7 61 62]))
  _ Sub -> (lp.bin shen-jit.shift-right Sub (lp.elements [0 1 2 7 61 62])))

(lp.check-prop "typed fixnum div/rem/bit/shift expressions match boxed reference"
  (prop.check-seed "typed fixnum div/shift" 607 50
    (prop.tuple [(lp.fx-div-expr-gen 2) (lp.fx-inputs-gen)])
    (/. Case
      (let Body (hd Case)
           Inputs (append [[0 1] [7 -2] [-7 3]
                           [(value lp.*min-fixnum*) -1]
                           [(value lp.*min-fixnum*) 2]
                           [(value lp.*max-fixnum*) 1]]
                          (hd (tl Case)))
           Pair (lp.compile-typed-pair [fixnum --> fixnum --> fixnum]
                  (/. Name [(value lp.*vx*) (value lp.*vy*) -> Body]))
           Opt (fst Pair)
           Ref (snd Pair)
        (lp.all-pairs?
          (/. XY (lp.same-outcome? (lp.run2 Opt (hd XY) (hd (tl XY)))
                                   (lp.run2 Ref (hd XY) (hd (tl XY)))))
          Inputs)))))

\\ ---------------------------------------------------------------------------
\\ 5c. 64-bit word register arithmetic, shifts, rotations, and signed/unsigned comparisons.

(define lp.word-const-gen
  -> (lp.elements [[word.of 0] [word.of 1] [word.of -1] [word.of 7]
                   [word.shl [word.of 1] 63]
                   [word.of (value lp.*max-fixnum*)]
                   [word.of (value lp.*min-fixnum*)]]))

(define lp.word-cmp-gen
  D -> (let Sub (lp.word-expr-gen D)
         (prop.bind (prop.fixnum-range 0 5) (/. Tag (lp.word-cmp-by-tag Tag Sub)))))

(define lp.word-cmp-by-tag
  0 Sub -> (lp.bin word.<   Sub Sub)
  1 Sub -> (lp.bin word.<=  Sub Sub)
  2 Sub -> (lp.bin word.u<  Sub Sub)
  3 Sub -> (lp.bin word.u<= Sub Sub)
  4 Sub -> (lp.bin =        Sub Sub)
  _ _   -> (prop.map (/. C [not C]) (lp.word-cmp-gen 0)))

(define lp.word-expr-gen
  0 -> (prop.frequency [(@p 3 (prop.constant (value lp.*va*)))
                        (@p 3 (prop.constant (value lp.*vb*)))
                        (@p 2 (lp.word-const-gen))])
  D -> (let Sub (lp.word-expr-gen (- D 1))
         (prop.bind (prop.fixnum-range 0 13) (/. Tag (lp.word-expr-by-tag Tag (- D 1) Sub)))))

(define lp.word-expr-by-tag
  0  _ _   -> (prop.constant (value lp.*va*))
  1  _ _   -> (prop.constant (value lp.*vb*))
  2  _ _   -> (lp.word-const-gen)
  3  _ Sub -> (lp.bin word.+ Sub Sub)
  4  _ Sub -> (lp.bin word.- Sub Sub)
  5  _ Sub -> (lp.bin word.* Sub Sub)
  6  _ Sub -> (lp.bin word.bit-and Sub Sub)
  7  _ Sub -> (lp.bin word.bit-or Sub Sub)
  8  _ Sub -> (lp.bin word.bit-xor Sub Sub)
  9  _ Sub -> (prop.map (/. E [word.bit-not E]) Sub)
  10 _ Sub -> (lp.bin word.shl Sub (prop.constant (value lp.*vk*)))
  11 _ Sub -> (lp.bin word.shr Sub (prop.constant (value lp.*vk*)))
  12 _ Sub -> (lp.bin word.sar Sub (prop.constant (value lp.*vk*)))
  _  D Sub -> (prop.bind (prop.fixnum-range 0 2) (/. K (lp.word-extra-by-tag K D Sub))))

(define lp.word-extra-by-tag
  0 _ Sub -> (lp.bin word.rotl Sub (prop.constant (value lp.*vk*)))
  1 _ Sub -> (lp.bin word.rotr Sub (prop.constant (value lp.*vk*)))
  _ D Sub -> (prop.map (/. T [if (hd T) (nth 2 T) (nth 3 T)])
               (prop.tuple [(lp.word-cmp-gen D) Sub Sub])))

(define lp.word-val-gen
  -> (prop.frequency
       [(@p 1 (lp.elements [(word.of 0) (word.of 1) (word.of -1)
                            (word.shl (word.of 1) 63)
                            (word.of (value lp.*max-fixnum*))
                            (word.of (value lp.*min-fixnum*))]))
        (@p 3 (prop.map (fn word.of) (prop.fixnum)))]))

(lp.check-prop "typed 64-bit word register expressions match boxed reference"
  (prop.check-seed "typed word expressions" 608 40
    (prop.tuple [(lp.word-expr-gen 2)
                 (prop.list-of-length 5
                   (prop.tuple [(lp.word-val-gen) (lp.word-val-gen) (lp.elements [0 1 7 63 64 -1])]))])
    (/. Case
      (let Body (hd Case)
           Inputs (append [[(word.of 0) (word.of -1) 1]
                           [(word.shl (word.of 1) 63) (word.of 1) 63]
                           [(word.of (value lp.*max-fixnum*)) (word.of (value lp.*min-fixnum*)) 0]]
                          (hd (tl Case)))
           Pair (lp.compile-typed-pair [word.t --> word.t --> fixnum --> word.t]
                  (/. Name [(value lp.*va*) (value lp.*vb*) (value lp.*vk*) -> Body]))
           Opt (fst Pair)
           Ref (snd Pair)
        (lp.all-pairs?
          (/. T (lp.same-outcome? (lp.run3 Opt (nth 1 T) (nth 2 T) (nth 3 T))
                                  (lp.run3 Ref (nth 1 T) (nth 2 T) (nth 3 T))))
          Inputs)))))

\\ ---------------------------------------------------------------------------
\\ 5d. Typed floats.t array read and write loops.

(define lp.floats-gen
  -> (prop.map (fn floats.of-list) (prop.list 16 (prop.float))))

(define lp.clone-floats
  F -> (floats.of-list (floats.to-list F)))

(lp.check-prop "typed floats.t read/write loops match boxed reference"
  (prop.check-seed "typed floats array loops" 609 40
    (prop.tuple [(lp.floats-gen)
                 (prop.fixnum-range 1 3)
                 (prop.fixnum-range -1 3)
                 (prop.fixnum-range -1 2)
                 (prop.float)])
    (/. Case
      (let Src (nth 1 Case)
           Step (nth 2 Case)
           EndBias (nth 3 Case)
           StartOff (nth 4 Case)
           Scale (nth 5 Case)
           N (floats.length Src)
           Lim (lp.max0 (+ N EndBias))
           F1 (lp.clone-floats Src)
           F2 (lp.clone-floats Src)
           VF (value lp.*vf*)
           VI (value lp.*vi*)
           VEnd (value lp.*vend*)
           VAcc (value lp.*vacc*)
           ReadPair (lp.compile-typed-pair [floats.t --> fixnum --> fixnum --> float --> float]
                      (/. Name [VF VI VEnd VAcc ->
                                 [if [fx>= VI VEnd]
                                     VAcc
                                     [Name VF [fx+ VI Step] VEnd [fl+ VAcc [floats.get VF VI]]]]]))
           WritePair (lp.compile-typed-pair [floats.t --> fixnum --> fixnum --> float --> float]
                       (/. Name [VF VI VEnd VAcc ->
                                  [if [fx>= VI VEnd]
                                      VAcc
                                      [let X [fl+ [floats.get VF VI] VAcc]
                                        [do [floats.set VF VI X]
                                            [Name VF [fx+ VI Step] VEnd X]]]]]))
           R1 (lp.run4 (fst ReadPair) Src 0 N (shen-jit.float 0))
           R2 (lp.run4 (snd ReadPair) Src 0 N (shen-jit.float 0))
           R3 (lp.run4 (fst ReadPair) Src StartOff Lim (shen-jit.float 0))
           R4 (lp.run4 (snd ReadPair) Src StartOff Lim (shen-jit.float 0))
           W1 (lp.run4 (fst WritePair) F1 0 Lim Scale)
           W2 (lp.run4 (snd WritePair) F2 0 Lim Scale)
        (and (lp.same-outcome? R1 R2)
             (lp.same-outcome? R3 R4)
             (lp.same-outcome? W1 W2)
             (lp.same-list? (floats.to-list F1) (floats.to-list F2)))))))

\\ ---------------------------------------------------------------------------
\\ 5e. Typed words.t array read and write loops.

(define lp.words-gen
  -> (prop.map (fn words.of-list) (prop.list 16 (lp.word-val-gen))))

(define lp.clone-words
  W -> (words.of-list (words.to-list W)))

(lp.check-prop "typed words.t read/write loops match boxed reference"
  (prop.check-seed "typed words array loops" 610 40
    (prop.tuple [(lp.words-gen)
                 (prop.fixnum-range 1 3)
                 (prop.fixnum-range -1 3)
                 (prop.fixnum-range -1 2)
                 (lp.word-val-gen)])
    (/. Case
      (let Src (nth 1 Case)
           Step (nth 2 Case)
           EndBias (nth 3 Case)
           StartOff (nth 4 Case)
           Init (nth 5 Case)
           N (words.length Src)
           Lim (lp.max0 (+ N EndBias))
           W1 (lp.clone-words Src)
           W2 (lp.clone-words Src)
           VW (value lp.*vw*)
           VI (value lp.*vi*)
           VEnd (value lp.*vend*)
           VAcc (value lp.*vacc*)
           ReadPair (lp.compile-typed-pair [words.t --> fixnum --> fixnum --> word.t --> word.t]
                      (/. Name [VW VI VEnd VAcc ->
                                 [if [fx>= VI VEnd]
                                     VAcc
                                     [Name VW [fx+ VI Step] VEnd [word.bit-xor VAcc [words.get VW VI]]]]]))
           WritePair (lp.compile-typed-pair [words.t --> fixnum --> fixnum --> word.t --> word.t]
                       (/. Name [VW VI VEnd VAcc ->
                                  [if [fx>= VI VEnd]
                                      VAcc
                                      [let X [word.+ [words.get VW VI] VAcc]
                                        [do [words.set VW VI [word.rotl X 5]]
                                            [Name VW [fx+ VI Step] VEnd X]]]]]))
           R1 (lp.run4 (fst ReadPair) Src 0 N Init)
           R2 (lp.run4 (snd ReadPair) Src 0 N Init)
           R3 (lp.run4 (fst ReadPair) Src StartOff Lim Init)
           R4 (lp.run4 (snd ReadPair) Src StartOff Lim Init)
           U1 (lp.run4 (fst WritePair) W1 0 Lim Init)
           U2 (lp.run4 (snd WritePair) W2 0 Lim Init)
        (and (lp.same-outcome? R1 R2)
             (lp.same-outcome? R3 R4)
             (lp.same-outcome? U1 U2)
             (= (words.to-list W1) (words.to-list W2)))))))

\\ ---------------------------------------------------------------------------
\\ 6. Direct regression checks: MIN_FIXNUM constant folding in normalise.shen and
\\    confirming that compiled typed functions actually emit register instructions.

(define lp.has-op?
  Op F -> (let Code (hd (tl (tl (shen-jit.code F))))
               Insns (nth 6 Code)
            (lp.has-op-in? Op Insns)))

(define lp.has-op-in?
  _ [] -> false
  Op [[Op | _] | _] -> true
  Op [_ | Is] -> (lp.has-op-in? Op Is))

(let Min (value lp.*min-fixnum*)
     VX (value lp.*vx*)
     Pair (lp.compile-typed-pair [fixnum --> fixnum]
            (/. Name [VX -> [fx+ [fx+ Min 0] [fx- [fx* Min 1] Min]]]))
     Opt (fst Pair)
     Ref (snd Pair)
  (do
    (lp.check "MIN_FIXNUM constant ops compile and match boxed reference" true
      (and (lp.same-outcome? (lp.run1 Opt 0) (lp.run1 Ref 0))
           (lp.same-outcome? (lp.run1 Opt 1) (lp.run1 Ref 1))
           (lp.same-outcome? (lp.run1 Opt -1) (lp.run1 Ref -1))))
    (lp.check "typed fixnum function emits unboxed fix+ instruction" true
      (lp.has-op? fix+ Opt))))

\\ ---------------------------------------------------------------------------
\\ 7. A planted difference: each expression compiled typed against itself plus 1, compared as the
\\    properties above compare, must fail, and shrink to a leaf, where the two first differ.

(let R (prop.check-seed "planted difference" 707 60
         (lp.fx-expr-gen 2)
         (/. Body (let VX (value lp.*vx*)
                       VY (value lp.*vy*)
                       Pair (lp.compile-typed-pair-with [fixnum --> fixnum --> fixnum]
                              (/. Name [VX VY -> Body])
                              (/. Name [VX VY -> [fx+ Body 1]]))
                    (lp.same-outcome? (lp.run2 (fst Pair) 1 2) (lp.run2 (snd Pair) 1 2)))))
     _ (set lp.*compared* 0)
     _ (set lp.*returned* 0)
  (do
    (lp.check "planted difference fails" true (prop.failed? R))
    (lp.check "planted difference shrinks to a leaf" false (cons? (prop.shrunk R)))))

(output "~A passed, ~A failed (typed against untyped)~%" (value lp.*passed*) (value lp.*failed*))
