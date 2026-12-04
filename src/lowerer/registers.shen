\\ Unboxed floats and fixnums. A definition with type annotations whose parameters
\\ include a float or a fixnum, as typed code declares them, or which makes floats of its
\\ own, keeps them, and what it computes from them, in float and word registers
\\ (docs/bytecode.md), and boxes a value only where it leaves them: returned, passed,
\\ stored or kept in a slot. Fixnum arithmetic there raises on overflow as + does (fix+
\\ and the rest). Its own tail calls go back to a loop after the parameters are read,
\\ carrying their values there. Reading a value from a slot checks it, as a primitive
\\ would, so a parameter that is not what its type says raises, or, for a float, is
\\ converted if it is an integer. Registers keep nothing across a call of a function or
\\ into a handler, so a definition whose code has either is made again as usual.
\\
\\ The builder counts registers as a stack: those of the parameters first, then those of
\\ the variables in scope, then temporaries, which go back once their expression is done.

(shen.x.namespace shen-jit.lower
  (use shen-jit)
  (externals [again apply below floor headed index indexed past stepping call-sealed call-value capture closure code const effect exit fix* fix+ fix-
    fixnum float frozen jump jump-if-false jump-unless-entry label loop move new none prim push-handler return
    tail-call tail-call-sealed tail-call-value
    float float* float+ float- float-box float-call1 float-call2 float-call3 float-divide float-from-word
    float-load float-load-at float-load-index float-move float-number float-sqrt float-store float-store-at
    float-store-index fix-store8 fix-store16 fix-store32 fix-store-s32 fix-from-float fix-shl fix-sar fix-clz
    fix-ctz fix-popcount fix-bswap32 word-load-index word-store-index word-store64 float-unless<
    float-unless<= float-unless= float-unless> float-unless>= skip slot contained typed calling var word word+ word- word-and
    word-box word-load-s32 word-load16 word-load32 word-load8 word-move word-number word-or word-sar
    word-shl word-unless< word-unless<= word-unless= word-unless> word-unless>= word-xor
    word.t word* word-shr word-rotl word-rotr word-load64 word-unless-u< word-unless-u<= word-unless-u>=
    wof wfixnum wfloat wget w+ w- w* wand wor wxor wshl wshr wsar wrotl wrotr w< w<= wu< wu<=])

\\ Whether an annotated definition tries registers: one with float, fixnum or word.t anywhere among
\\ its annotations, as on a parameter, which param-kinds reads, or that reads a typed struct's fixnum or
\\ float field, as a check over a struct's offsets does.
(define registers-for?
  Annotated Typed -> (and Annotated (or (shen-jit.lower.occurs? float Typed) (shen-jit.lower.occurs? fixnum Typed)
                                        (shen-jit.lower.occurs? word.t Typed)
                                        (register-field-read? Typed))))

(define register-field-read?
  [F | Args] -> (or (and (shen-jit.symbol? F) (not (= 0 (definition-property F shen-jit.struct.field-kind 0))))
                    (register-field-read? F)
                    (some-register-field-read? Args))
  _ -> false)

(define some-register-field-read?
  [X | Xs] -> (or (register-field-read? X) (some-register-field-read? Xs))
  _ -> false)

\\ Where each parameter goes: float for (type P float), word for (type P fixnum), bits for (type P
\\ word.t), a 64-bit word (lib/word.shen), as the annotator gives them, or slot; [] for code with no
\\ annotations, which is not tried.
(define param-kinds
  Params Typed Annotated -> (if (or (not Annotated) (element? type Params))
                                []
                                (map (/. P (param-kind P Typed)) Params)))

(define param-kind
  P Typed -> (cond ((typed-as? P float Typed) float)
                   ((typed-as? P fixnum Typed) word)
                   ((typed-as? P word.t Typed) bits)
                   (true slot)))

(define typed-as?
  P T [type P T] -> true
  P T [let X V Body] -> (or (typed-as? P T V)
                            (and (not (element? X [P type])) (typed-as? P T Body)))
  P T [lambda X Body] -> (and (not (element? X [P type])) (typed-as? P T Body))
  P T [X | Xs] -> (or (typed-as? P T X) (typed-as-each? P T Xs))
  _ _ _ -> false)

(define typed-as-each?
  P T [X | Xs] -> (or (typed-as? P T X) (typed-as-each? P T Xs))
  _ _ _ -> false)

\\ Norm, frozen, normalises the body. Code that keeps no values in registers normalises it again
\\ without the typed bodies and loops it inlined for registers, which would only box their values.
(define defun-code
  F Params Norm Sealed Kinds
  -> (let Body (thaw Norm)
          Unboxed (if (or (value *registers*) (and (cons? Kinds) (float-source? Body)))
                      (trap-error (unboxed F Params Body Sealed Kinds) (/. E (out-of-registers E)))
                      [])
       (cond ((cons? Unboxed) Unboxed)
             ((value *registers*)
              (do (set *registers* false)
                  (shen-jit.lower.code F Params (thaw Norm) Sealed)))
             (true (shen-jit.lower.code F Params Body Sealed)))))

\\ The code with values in registers, or [] if it calls a function or has a handler, or
\\ computes nothing in a register, which would only box what it read again. What a loop computes
\\ before it (Invariants, hoisted-branch) keeps registers for the whole loop: a loop left without
\\ enough for its body is made again computing nothing before it, rather than boxed.
(define unboxed
  F Params Body Sealed Kinds -> (unboxed-ahead F Params Body Sealed Kinds true))

(define unboxed-ahead
  F Params Body Sealed Kinds Invariants
  -> (let B (builder F (length Params) Sealed)
          Floats (address-> B 12 0)
          Layout (layout B Kinds 2)
          Calls (self-calls F (length Params) Body)
          Kept (kept F Params Body)
          Env (append (stepped Params Layout Kept [] Calls (binders Body) 1)
                      (layout-env Params Layout))
          Looping (and (cons? Calls) (or (element? F Sealed) (shen-jit.sealed? F) (sealing?)))
          Hoisted (if Looping (hoisted-check Env F Params Kept Body Invariants) [])
       (if (computes-ahead? Hoisted)
           (trap-error (unboxed-loop B Env F Params Layout Looping Hoisted Body)
                       (/. E (do (out-of-registers E) (unboxed-ahead F Params Body Sealed Kinds false))))
           (unboxed-loop B Env F Params Layout Looping Hoisted Body))))

(define computes-ahead?
  [[_ _ _ _ _ Invs Narrow] _] -> (or (cons? Invs) (cons? Narrow))
  _ -> false)

(define unboxed-loop
  B Env F Params Layout Looping Hoisted Body
  -> (let Ahead (if (cons? Hoisted)
                    (ahead B Env (hd Hoisted) (+ 2 (length Params)))
                    [Env (+ 2 (length Params))])
          Within (hd Ahead)
          Inner (if (cons? Hoisted) (second Hoisted) Body)
          Loop (if Looping
                   (let L (new-label B)
                     (do (emit B [loop L]) (address-> B 13 [[L Layout Params F (head-tested Within Inner Layout)]])))
                   skip)
          Done (expr B Within (if (cons? Hoisted) (narrowed (hd Hoisted) Inner) Inner) tail (second Ahead))
       (if (and (keeps-nothing-across? (<-address B 3)) (computes? (<-address B 3)))
           (code-form B)
           [])))

\\ A check hoisted out of F's own loop (docs/bytecode.md): where the test at the head of Body cannot
\\ raise, one branch of it goes round and the other does not, and the branch that goes round meets a
\\ check (shen-jit.guard) of a parameter that each round passes on as it is, before anything that may
\\ raise or write, the check runs once before the loop, when the test would go round, and is its
\\ argument in that branch from then on. A loop that calls nothing, kills no pointer and writes into no
\\ object changes nothing that the check found, nor any field of the parameter: those that branch reads
\\ before any call, and outside loops inlined in it and closures, are read before the loop too, after
\\ the check, unless the branch tests the parameter's type again, as a match of one of several structs
\\ does, where a field of one may be past the end of another. [[P C Truth Check Fields Invs] Body],
\\ or [] where there is none: P is the parameter, C the test and Truth what it is where it goes round,
\\ Fields each [X Op I], X the variable the branch reads field I as, by Op, shen-jit.field or
\\ shen-jit.field-word, and Invs each [Z Op A B], what the branch computes of those and the
\\ parameters that each round passes on as they are, when Invariants (hoisted-branch).
(define hoisted-check
  Env F Params Kept Body Invariants
  -> (hoisted-in Env F (length Params) (kept-names Params Kept) Invariants Body)
      where (not (writes-objects? Body))
  _ _ _ _ _ _ -> [])

\\ Whether X kills a pointer or writes into an object, in place, as a setter, a vector's store, a
\\ dictionary or Prolog's bindings do: what a check found could change between rounds.
(define writes-objects?
  X -> (some-occurs? [shen-jit.pointer-kill address-> shen-jit.dict-put shen-jit.dict-remove shen-jit.newpv
                      shen-jit.reserve-pvars shen-jit.gc shen-jit.gc-pvars] X))

(define some-occurs?
  [] _ -> false
  [Op | Ops] X -> (or (shen-jit.lower.occurs? Op X) (some-occurs? Ops X)))

(define kept-names
  [P | Ps] [true | Ks] -> [P | (kept-names Ps Ks)]
  [_ | Ps] [_ | Ks] -> (kept-names Ps Ks)
  _ _ -> [])

(define hoisted-in
  Env F N Kept Invariants [let inlining G Body]
  -> (let Hoisted (hoisted-in Env F N Kept Invariants Body)
       (if (cons? Hoisted) [(hd Hoisted) [let inlining G (second Hoisted)]] []))
  Env F N Kept Invariants [if C X Y]
  -> (let Round [(cons? (self-calls F N X)) (cons? (self-calls F N Y))]
       (cond ((not (test-only? Env [] C)) [])
             ((= Round [true false]) (hoisted-branch F Env Kept Invariants C true X (/. X2 [if C X2 Y])))
             ((= Round [false true]) (hoisted-branch F Env Kept Invariants C false Y (/. Y2 [if C X Y2])))
             (true [])))
  _ _ _ _ _ _ -> [])

(define hoisted-branch
  F Env Kept Invariants C Truth Branch Rebuild
  -> (let W (shen-jit.lower.below Env C Truth)
          Low (floored Env C Truth)
          Found (nth 3 (pure-prefix check F Low W [] [[] []] Branch))
          Check (second Found)
       (if (and (cons? Check) (element? (hd Check) Kept))
           (let P (hd Check)
                Unchecked (tl (before-call check P [] (check-of (second Check)) Branch))
                Hoisted (if (tests-type? P [] Unchecked)
                            [[] | Unchecked]
                            (before-call field P [] [] Unchecked))
                Fields (hd Hoisted)
                Body1 (tl Hoisted)
                Limit (- 12 (+ (word-regs Env) (length (field-words Fields))))
                Ahead (append (map (/. S [[replayed S] | true]) (hd Found)) Low)
                Invs (if (and Invariants (> Limit 0))
                         (reverse (second (nth 3 (pure-prefix inv F Ahead W [] [(inv-words Env Kept Fields) [] Limit] Body1))))
                         [])
                Body2 (if (cons? Invs) (tl (before-call inv P [] Invs Body1)) Body1)
                Narrow (if Invariants
                           (narrowing Env C Truth (append (inv-words Env Kept Fields) (map (fn hd) Invs)) Body2)
                           [])
             [[P C Truth (stepped-first (hd Found) (second Check)) Fields Invs Narrow] (Rebuild Body2)])
           [])))

\\ Check after Steps, the steps of parameters that the branch meets before it and that may leave the
\\ fixnums, run for their effect, in the order met: before the loop, each raises where the first
\\ round's would have, before the check.
(define stepped-first
  [] Check -> Check
  [Step | Steps] Check -> (stepped-first Steps [do Step Check]))

\\ Where the test at the head finds I below N, and the branch that goes round tests that I is below
\\ some L, as unsigned words, as an access to bytes does, raising where it is not, with N and each L
\\ the same each round: [Lim I N Ls 0], else []. Lim, computed before the loop, is the least of N
\\ and each L, unsigned, where N is above 0, else 0: where I is below it, none of those tests can
\\ fail, and the round runs without them (narrowed). Where the test goes round wherever I is at or
\\ above C, 0 or a constant above it (head-floor), and the branch tests I less C below some L:
\\ [Lim I G Ls C], G the greatest fixnum, which keeps Lim natural, so that the round runs without
\\ those tests where I less C is below Lim, as unsigned words.
(define narrowing
  Env C Truth Inv Branch
  -> (let Pair (head-pair [] C Truth)
          Head (if (cons? Pair) [(hd Pair) 0 (second Pair)] (head-floor [] C Truth))
          Ls (if (and (cons? Head) (cons? (word-of Env (hd Head))) (inv-operand? Inv (nth 3 Head)))
                 (at-offset (second Head) (index-checks (hd Head) Inv [] Branch []))
                 [])
       (if (cons? Ls) [(shen-jit.lower.fresh limit) (hd Head) (nth 3 Head) Ls (second Head)] [])))

\\ [I E] where C, through the lets of inlining, holds as Truth says where variable I is below E.
(define head-pair
  As [let inlining _ C] Truth -> (head-pair As C Truth)
  As [let X [var Y] C] Truth -> (head-pair [[X | (alias-root Y As)] | As] C Truth)
  As [prim Op [[var I] E]] Truth -> [(alias-root I As) (inv-operand As E)]
      where (or (and Truth (= Op <)) (and (not Truth) (= Op >=)))
  As [prim Op [E [var I]]] Truth -> [(alias-root I As) (inv-operand As E)]
      where (or (and Truth (= Op >)) (and (not Truth) (= Op <=)))
  _ _ _ -> [])

\\ [I K G] where C, through the lets of inlining, holds as Truth says wherever variable I is at or
\\ above K, not negative, the least such: where I is at or above the constant E, or above it or not
\\ equal to it, E + 1, or 0 where that is negative; none where I is above the greatest fixnum, G.
(define head-floor
  As [let inlining _ C] Truth -> (head-floor As C Truth)
  As [let X [var Y] C] Truth -> (head-floor [[X | (alias-root Y As)] | As] C Truth)
  As [prim Op [[var I] [const E]]] Truth -> (floor-at As I E (floor-past Op Truth))
  As [prim Op [[const E] [var I]]] Truth -> (floor-at As I E (floor-past (mirrored Op) Truth))
  _ _ _ -> [])

\\ What I being Op of E as Truth says gives past E: 0 where it gives I at or above E, 1 where above or
\\ not equal, else none.
(define floor-past
  Op Truth -> 0 where (or (and Truth (= Op >=)) (and (not Truth) (= Op <)))
  Op Truth -> 1 where (or (and Truth (= Op >)) (and (not Truth) (= Op <=)) (and (not Truth) (= Op =)))
  _ _ -> none)

(define mirrored
  < -> >
  > -> <
  <= -> >=
  >= -> <=
  Op -> Op)

(define floor-at
  As I E D -> [(alias-root I As) (if (> (+ E D) 0) (+ E D) 0) [const 2305843009213693951]]
      where (and (number? D) (integer? E) (shen-jit.fixnum? E) (or (= D 0) (< E 2305843009213693951)))
  _ _ _ _ -> [])

\\ The Ls of Found, each [C L], whose C is Off.
(define at-offset
  _ [] -> []
  Off [[Off L] | Found] -> [[Off L] | (at-offset Off Found)]
  Off [_ | Found] -> (at-offset Off Found))

\\ Ls with each [C L] that a test in X finds I less C below, for L among Inv or less a constant than
\\ one, where its else branch raises: outside loops inlined in X and closures, whose variables change.
(define index-checks
  I Inv As [if T X Y] Ls
  -> (let L (index-check I As T)
          Found (if (and (cons? L) (limit-in? Inv (second L)) (not (element? L Ls)) (raises? Y)) [L | Ls] Ls)
       (index-checks I Inv As Y (index-checks I Inv As X Found)))
  _ _ _ [const _] Ls -> Ls
  _ _ _ [let shen-jit.lower.loop _ _] Ls -> Ls
  _ _ _ [lambda _ _] Ls -> Ls
  I Inv As [let X V Body] Ls -> (index-checks I Inv [[X | (index-bound As X V)] | As] Body (index-checks I Inv As V Ls))
  I Inv As [X | Xs] Ls -> (index-checks I Inv As Xs (index-checks I Inv As X Ls))
  _ _ _ _ Ls -> Ls)

\\ [C L] where T, through the lets of inlining, tests that I less C, 0 or a constant above it, is
\\ below L as unsigned words, as buffer.below? does, else []. L may be [less X K], X less a constant
\\ K above 0, as in field-offset's test of a field of K + 1 bytes, which first tests that X is at
\\ least K + 1 (guards?): a round where I less C is below Lim passes that too, as Lim is 0 where X
\\ less K is negative (least).
(define index-check
  I As [and G T] -> (let Found (index-check I As T)
                      (if (and (cons? Found) (guards? As G (second Found))) Found []))
  I As T -> (index-check-in I As [] T))

\\ As index-check, past lets of I less a constant, and Ls, those of what L is.
(define index-check-in
  I As Ls [let inlining _ T] -> (index-check-in I As Ls T)
  I As Ls [let X [var Y] T] -> (index-check-in I [[X | (alias-root Y As)] | As] Ls T)
  I As Ls [let X V T] -> (let Less (less-of As V)
                           (cond ((empty? Less) [])
                                 ((= (second Less) I) (index-check-in I [[X | Less] | As] Ls T))
                                 (true (index-check-in I [[X | Less] | As] [Less | Ls] T))))
  I As Ls [prim shen-jit.word-op [[const wu<] [prim shen-jit.word-op [[const wof] [var A] [const _]]]
                                              [prim shen-jit.word-op [[const wof] [var L] [const _]]]]]
  -> (let Root (alias-root L As)
       (if (all-are? Root Ls) (indexed-at I (alias-root A As) Root) []))
  _ _ _ _ -> [])

(define all-are?
  _ [] -> true
  X [X | Xs] -> (all-are? X Xs)
  _ _ -> false)

\\ Whether G, through the lets of inlining, tests that X is at least a constant, K + 1 or less, where
\\ L is [less X K]: W at most K, or W less 1 is K, as K + 1 is past the fixnums for the greatest.
(define guards?
  As [let inlining _ G] L -> (guards? As G L)
  As [let Z [var Y] G] L -> (guards? [[Z | (alias-root Y As)] | As] G L)
  As [prim <= [[const W] [var Z]]] [less X K] -> (and (integer? W) (or (<= W K) (= (- W 1) K)) (= (alias-root Z As) X))
  As [prim >= [[var Z] [const W]]] [less X K] -> (and (integer? W) (or (<= W K) (= (- W 1) K)) (= (alias-root Z As) X))
  _ _ _ -> false)

(define limit-in?
  Inv [less X _] -> (element? X Inv)
  Inv X -> (element? X Inv))

(define indexed-at
  I I L -> [0 L]
  I [less I C] L -> [C L]
  _ _ _ -> [])

\\ What a let binds X to in As, as bound-as says, or [less Y C] where V is variable Y less a constant
\\ C above 0, through the lets of inlining, as an index of I - 1 is.
(define index-bound
  As X V -> (let Less (less-of As V) (if (cons? Less) Less (bound-as As X V))))

(define less-of
  As [let inlining _ V] -> (less-of As V)
  As [let X [var Y] V] -> (less-of [[X | (alias-root Y As)] | As] V)
  As [prim - [[var Y] [const C]]] -> [less (alias-root Y As) C]
      where (and (integer? C) (> C 0) (shen-jit.fixnum? C))
  _ _ -> [])

\\ A loop's body, narrowed where its record says so (narrowing): where I less C is below Lim, the
\\ branch that goes round without its tests that I less C is below one of Ls; else the body as it was.
(define narrowed
  [_ _ _ _ _ _ []] Body -> Body
  Hoisted [let inlining G Body] -> [let inlining G (narrowed Hoisted Body)]
  [_ _ Truth _ _ _ [Lim I _ Ls C]] [if Test X Y]
  -> [if [prim shen-jit.word-op [[const wu<] (offset-word I C)
                                             [prim shen-jit.word-op [[const wof] [var Lim] [const 0]]]]]
         (unchecked I Ls [] (if Truth X Y))
         [if Test X Y]])

\\ I less C, as a word.
(define offset-word
  I 0 -> [prim shen-jit.word-op [[const wof] [var I] [const 0]]]
  I C -> [prim shen-jit.word-op [[const w-] [prim shen-jit.word-op [[const wof] [var I] [const 0]]]
                                            [prim shen-jit.word-op [[const wof] [const C] [const 0]]]]])

\\ X with each test that I less C is below L, [C L] one of Ls, taken to hold.
(define unchecked
  I Ls As [if T X Y] -> (unchecked I Ls As X) where (element? (index-check I As T) Ls)
  _ _ _ [const K] -> [const K]
  _ _ _ [let shen-jit.lower.loop Info Body] -> [let shen-jit.lower.loop Info Body]
  _ _ _ [lambda X Body] -> [lambda X Body]
  I Ls As [let X V Body] -> [let X (unchecked I Ls As V) (unchecked I Ls [[X | (index-bound As X V)] | As] Body)]
  I Ls As [X | Xs] -> [(unchecked I Ls As X) | (unchecked I Ls As Xs)]
  _ _ _ X -> X)

\\ Whether X tests whether P is a struct of some kind, as a struct's predicate does.
(define tests-type?
  _ _ [const _] -> false
  P As [prim shen-jit.tagged? [[var Y] _]] -> true where (= (alias-root Y As) P)
  P As [let X [var Y] Body] -> (tests-type? P [[X | (alias-root Y As)] | As] Body)
  P As [let X V Body] -> (or (tests-type? P As V) (tests-type? P [[X | (bound-as As X V)] | As] Body))
  P As [X | Xs] -> (or (tests-type? P As X) (tests-type? P As Xs))
  _ _ _ -> false)

\\ Walk X before any call (stopping at loops, closures, and anything after a call), tracking
\\ alias roots of P in As and threading State through hoist-step:
\\   check: replaces each check of P by G (the one hoisted before the loop) with its argument.
\\   field: collects each [X Op I] field read of P once in State and replaces it with [var X].
\\   inv: replaces each hoisted invariant word op in State with its variable.
(define before-call
  _ _ _ State [const K] -> [State | [const K]]
  _ _ _ State [let shen-jit.lower.loop Info Body] -> [State | [let shen-jit.lower.loop Info Body]]
  _ _ _ State [lambda X Body] -> [State | [lambda X Body]]
  Mode P As State X
  -> (let Hit (hoist-step Mode P As State X)
       (if (cons? Hit) Hit (before-call-step Mode P As State X))))

(define hoist-step
  check P As G [let _ [var Y] [let inlining [const G] _]] -> [G | [var Y]]
      where (= (alias-root Y As) P)
  field P As Fields [prim Op [[var Y] [const I]]]
  -> (let Found (field-variable Op I Fields)
       (if (cons? Found)
           [Fields | Found]
           (let X (shen-jit.lower.fresh field)
             [[[X Op I] | Fields] | [var X]])))
      where (and (element? Op [shen-jit.field shen-jit.field-word]) (= (alias-root Y As) P))
  inv _ As Invs [prim Op [A B]]
  -> (let A1 (inv-operand As A)
          B1 (inv-operand As B)
          Found (if (and (cons? A1) (cons? B1)) (inv-variable Op A1 B1 Invs) [])
       (if (cons? Found) [Invs | Found] []))
      where (inv-op? Op)
  _ _ _ _ _ -> [])

(define before-call-step
  Mode P As State [let X [var Y] Body]
  -> (let R (before-call Mode P [[X | (alias-root Y As)] | As] State Body)
       [(hd R) | [let X [var Y] (tl R)]])
  Mode P As State [let X V Body]
  -> (let RV (before-call Mode P As State V)
          V2 (tl RV)
          Named (= (root-of As false V2) P)
          V3 (if Named [var P] V2)
       (if (calls? V)
           [(hd RV) | [let X V3 Body]]
           (let RB (before-call Mode P [[X | (if Named P (bound-as As X V3))] | As] (hd RV) Body)
             [(hd RB) | [let X V3 (tl RB)]])))
  Mode P As State [if C X Y]
  -> (let RC (before-call Mode P As State C)
       (if (calls? C)
           [(hd RC) | [if (tl RC) X Y]]
           (let RX (before-call Mode P As (hd RC) X)
                RY (before-call Mode P As (hd RX) Y)
             [(hd RY) | [if (tl RC) (tl RX) (tl RY)]])))
  Mode P As State [Op | Parts]
  -> (let RP (before-call-in Mode P As State Parts)
       [(hd RP) | [Op | (tl RP)]])
      where (element? Op [do and or])
  Mode P As State [Op F Args]
  -> (let RA (before-call-in Mode P As State Args)
       [(hd RA) | [Op F (tl RA)]])
      where (element? Op [prim call])
  _ _ _ State X -> [State | X])

(define before-call-in
  _ _ _ State [] -> [State | []]
  Mode P As State [X | Xs]
  -> (let RX (before-call Mode P As State X)
       (if (calls? X)
           [(hd RX) | [(tl RX) | Xs]]
           (let RMore (before-call-in Mode P As (hd RX) Xs)
             [(hd RMore) | [(tl RX) | (tl RMore)]]))))

(define field-variable
  _ _ [] -> []
  Op I [[X Op I] | _] -> [var X]
  Op I [_ | Fields] -> (field-variable Op I Fields))

\\ Before the loop: the test, the check where the test goes round, and there the fields, each fixnum read
\\ into a word register of its own and anything else into a slot of its own, from Top up, which the
\\ loop then keeps and nothing else writes, so that the JIT may keep the memory it holds as it keeps a
\\ parameter's: the test and the check work above them. The loop's environment and its first free slot.
(define ahead
  B Env [P C Truth Check Fields Invs Narrow] Top
  -> (let Free (+ Top (length (slot-fields Fields)))
          Reserved (if (> Free Top) (reserve B (- Free 1)) B)
          Lim (limit-register B Narrow)
          Skip (new-label B)
          Tested (if Truth
                     (test B Env C Skip Free)
                     (let Go (new-label B)
                       (do (test B Env C Go Free) (emit B [jump Skip]) (emit B [label Go]))))
          Checked (shen-jit.lower.effect B Env Check Free)
          Placed (place-fields B Env P Fields Top Free [])
          Computed (place-invs B Placed Invs Free)
          Limited (place-limit B Computed Narrow Lim Free)
          Joined (emit B [label Skip])
       [Limited Free]))

\\ A narrowed loop's limit (narrowing) in a word register of its own, 0 where the loop goes round no
\\ time, so that it runs as before.
(define limit-register
  _ [] -> none
  B _ -> (let R (word-register B)
           (do (emit B [word-move R [const (constant B 0)]]) R)))

\\ Into R, where the test went round: N where N is above 0, then each L below it, as unsigned words,
\\ so that I below R is below N and each L, and R is not negative; 0 where an L that is X less K is
\\ negative, as X less K, computed unchecked, is where X is below K or the least fixnum.
(define place-limit
  _ Env [] _ _ -> Env
  B Env [Lim _ [const N] Ls _] R Top
  -> (do (if (> N 0)
             (do (emit B [word-move R [const (constant B N)]]) (least B Env Ls R Top))
             skip)
         [[[natural R] | true] [Lim word R] | Env])
  B Env [Lim _ N Ls _] R Top
  -> (let Done (new-label B)
          ON (shen-jit.lower.word B Env N Top)
       (do (emit B [word-unless< [const (constant B 0)] ON Done])
           (emit B [word-move R ON])
           (least B Env Ls R Top)
           (emit B [label Done])
           [[[natural R] | true] [Lim word R] | Env])))

(define least
  _ _ [] _ _ -> skip
  B Env [[_ [less L K]] | Ls] R Top
  -> (do (released B (freeze (let Pos (new-label B)
                                  OL (word-instruction-to B Env word- [var L] [const K] Top new)
                               (do (emit B [word-unless< OL [const (constant B 0)] Pos])
                                   (emit B [word-move R [const (constant B 0)]])
                                   (emit B [label Pos])
                                   (lower-to B OL R)))))
         (least B Env Ls R Top))
  B Env [[_ L] | Ls] R Top -> (do (lower-to B (shen-jit.lower.word B Env [var L] Top) R) (least B Env Ls R Top)))

\\ R, made OL where OL is below it, as unsigned words.
(define lower-to
  B OL R -> (let Next (new-label B)
              (do (emit B [word-unless-u< OL R Next])
                  (emit B [word-move R OL])
                  (emit B [label Next]))))

(define place-invs
  _ Env [] _ -> Env
  B Env [[X Op A B2] | Invs] Free
  -> (let W (word-arithmetic-to B Env Op A B2 Free new)
       (place-invs B [[X word W] | Env] Invs Free)))

(define slot-fields
  [] -> []
  [[X shen-jit.field I] | Fields] -> [[X shen-jit.field I] | (slot-fields Fields)]
  [_ | Fields] -> (slot-fields Fields))

(define place-fields
  _ Env _ [] _ _ Bound -> (append Bound Env)
  B Env P [[X shen-jit.field I] | Fields] At Free Bound
  -> (do (shen-jit.lower.value B Env [prim shen-jit.field [[var P] [const I]]] At (+ At 1))
         (place-fields B Env P Fields (+ At 1) Free [[X | At] | Bound]))
  B Env P [[X shen-jit.field-word I] | Fields] At Free Bound
  -> (let W (load-register B word (read-slot B Env shen-jit.field-word [[var P] [const I]] Free))
       (place-fields B Env P Fields At Free [[X word W] | Bound])))

(define check-of
  [let _ _ [let inlining [const G] _]] -> G)

\\ Whether test C can neither raise nor write: a comparison of fixnums in word registers or constants,
\\ through the lets of inlining. As holds what each let's variable is another name of.
(define test-only?
  Env As [let inlining _ C] -> (test-only? Env As C)
  Env As [let X [var Y] C] -> (test-only? Env [[X | (alias-root Y As)] | As] C)
  Env As [prim Op [X Y]] -> (and (element? Op [< > <= >= =]) (word-operand? Env As X) (word-operand? Env As Y))
  _ _ _ -> false)

(define word-operand?
  Env As [var X] -> (cons? (word-of Env (alias-root X As)))
  _ _ [const N] -> (shen-jit.fixnum? N)
  _ _ _ -> false)

\\ What X names in As: a variable outside, as itself, or what a let made X another name of, or for a
\\ let of anything else [local X], which names no variable outside.
(define alias-root
  X As -> (let Binding (assoc X As) (if (cons? Binding) (tl Binding) X)))

\\ What a let binds X to in As: the variable that V's value is, through lets that rename and checks,
\\ which give their argument, as inlining leaves them, or else [local X].
(define bound-as
  As X V -> (let Root (root-of As true V) (if (empty? Root) [local X] Root)))

\\ The variable V's value names through renaming lets (and checks, when Guards is true), or [].
(define root-of
  As _ [var Y] -> (alias-root Y As)
  As true [let _ [var Y] [let inlining [const G] _]] -> (alias-root Y As) where (guard? G)
  As Guards [let inlining _ V] -> (root-of As Guards V)
  As Guards [let X [var Y] V] -> (root-of [[X | (alias-root Y As)] | As] Guards V)
  _ _ _ -> [])

\\ Walk the must-execute pure prefix of X (past variables, constants, steps of 0 or 1 of word register W
\\ bounded by the loop's head test, steps down that a floor the test finds allows (floor-step?, with
\\ Env floored), and steps-headed? arguments of F's own call), returning
\\ [Status Val State]:
\\   check: State is [Steps Found]: passes a parameter's step by a constant, which may leave the
\\          fixnums, adding it to Steps for the loop to run first (stepped-first), and stops at the
\\          first guard check, setting Found to [P Check] (P the checked parameter).
\\   inv:   collects loop-invariant fixnum word ops in State = [Inv Invs Limit], up to Limit; own is
\\          inv among the arguments of F's own call.
\\ An op collected is computed once before the loop, checked as + checks a sum, so it must be one
\\ the loop checks too where it first meets it, raising there and nowhere later: not the sum or
\\ difference an index of bytes ends with, which the access computes unchecked (index-of) and its
\\ own test raises for, after the value a store stores, nor a sum among the own call's arguments,
\\ which word-op-of may leave unchecked there (indexed, stepping) until the head's test. The walk
\\ stops at them, and at an access after its index.
(define pure-prefix
  _ _ _ _ _ State [var _] -> [pure none State]
  _ _ _ _ _ State [const _] -> [pure none State]
  check _ _ _ As [Steps _] [let X [var Y] [let inlining [const G] Body]]
  -> (let P (alias-root Y As)
       [stop none [Steps [P [let X [var P] [let inlining [const G] Body]]]]])
      where (guard? G)
  _ _ _ _ _ State [let shen-jit.lower.loop _ _] -> [stop none State]
  Mode F Env W As State [let inlining _ Body] -> (pure-prefix Mode F Env W As State Body)
  Mode F Env W As State [let X V Body]
  -> (let RV (pure-prefix Mode F Env W As State V)
       (if (= (hd RV) pure)
           (let Val (second RV)
                Root (if (= Val none) (bound-as As X V) Val)
             (pure-prefix Mode F Env W [[X | Root] | As] (nth 3 RV) Body))
           RV))
  Mode F Env W As [Inv Invs Limit] [prim Op [A B]]
  -> (let A1 (inv-operand As A)
          B1 (inv-operand As B)
       (if (inv-operands? Inv A1 B1)
           (let Found (inv-variable Op A1 B1 Invs)
             (cond ((cons? Found) [pure (second Found) [Inv Invs Limit]])
                   ((< (length Invs) Limit)
                    (let Z (shen-jit.lower.fresh inv)
                      [pure Z [[Z | Inv] [[Z Op A1 B1] | Invs] Limit]]))
                   (true [stop none [Inv Invs Limit]])))
           (pure-prefix-prim Mode F Env W As [Inv Invs Limit] Op [A B])))
      where (and (element? Mode [inv own]) (inv-op? Op) (not (and (= Mode own) (= Op +))))
  Mode F Env W As State [prim Op Args] -> (pure-prefix-prim Mode F Env W As State Op Args)
  Mode F Env W As State [do X Y]
  -> (let RX (pure-prefix Mode F Env W As State X)
       (if (= (hd RX) pure) (pure-prefix Mode F Env W As (nth 3 RX) Y) RX))
  Mode F Env W As State [call G Args]
  -> (pure-prefix-in (if (and (= Mode inv) (= G F)) own Mode) F Env W As State Args (= G F))
  Mode F Env W As State [if C _ _]
  -> (let RC (pure-prefix Mode F Env W As State C)
       [stop none (nth 3 RC)])
  _ _ _ _ _ State _ -> [stop none State])

(define pure-prefix-prim
  _ _ Env W As State + [[var X] [const K]] -> [pure none State]
      where (and (element? K [0 1]) (= (word-of Env (alias-root X As)) [W]))
  _ _ Env _ As State - [[var X] [const K]] -> [pure none State]
      where (floor-step? Env [var (alias-root X As)] K)
  check _ Env _ As [Steps Found] Op [[var X] [const K]]
  -> (let Step [prim Op [[var (alias-root X As)] [const K]]]
       [pure none [(if (element? Step Steps) Steps [Step | Steps]) Found]])
      where (and (element? Op [+ -]) (shen-jit.fixnum? K) (cons? (word-of Env (alias-root X As))))
  \\ A step that the check's walk found, run before the loop (replayed): it has raised there if it would.
  _ _ Env _ As State Op [[var X] [const K]] -> [pure none State]
      where (cons? (assoc [replayed [prim Op [[var (alias-root X As)] [const K]]]] Env))
  Mode F Env W As State Op [M I | _] -> (pure-prefix-in Mode F Env W As State [M (index-tail I)] false)
      where (and (element? Mode [inv own]) (or (byte-access? Op) (= Op shen-jit.copy-bytes)))
  Mode F Env W As State shen-jit.word-op [[const wget] M I]
  -> (pure-prefix-in Mode F Env W As State [M (index-tail I)] false)
      where (element? Mode [inv own])
  Mode F Env W As State _ Args -> (pure-prefix-in Mode F Env W As State Args false))

\\ An index of bytes with the sum, difference or product it ends with, past the lets that bind what it
\\ reads, as no op to collect: the access computes it unchecked (index-of).
(define index-tail
  [let X V I] -> [let X V (index-tail I)]
  [prim Op Args] -> [prim index Args] where (element? Op [+ - *])
  I -> I)

\\ What arguments meet first, left to right, and then what takes them, which may raise or write. An
\\ argument of the loop's own call (Own) that steps the word register the head test bounds by a
\\ constant that is not negative raises nothing here: register code leaves such a step unchecked until
\\ that test (stepping).
(define pure-prefix-in
  _ _ _ _ _ State [] _ -> [stop none State]
  Mode F Env W As State [A | Args] Own
  -> (let RA (if (and Own (steps-headed? Env W As A))
                 [pure none State]
                 (pure-prefix Mode F Env W As State A))
       (if (= (hd RA) pure)
           (pure-prefix-in Mode F Env W As (nth 3 RA) Args Own)
           RA)))

(define steps-headed?
  Env W As [let inlining _ A] -> (steps-headed? Env W As A)
  Env W As [let X [var Y] A] -> (steps-headed? Env W [[X | (alias-root Y As)] | As] A)
  Env W As [prim + [[var X] [const K]]] -> (and (shen-jit.fixnum? K) (>= K 0) (= (word-of Env (alias-root X As)) [W]))
  Env W As [prim + [[const K] [var X]]] -> (and (shen-jit.fixnum? K) (>= K 0) (= (word-of Env (alias-root X As)) [W]))
  _ _ _ _ -> false)

(define word-regs
  [] -> 0
  [[X K _] | Env] -> (+ 1 (word-regs Env)) where (and (shen-jit.symbol? X) (element? K [word bits]))
  [_ | Env] -> (word-regs Env))

(define inv-words
  Env Kept Fields -> (append (field-words Fields) (kept-words Env Kept)))

(define field-words
  [] -> []
  [[X shen-jit.field-word _] | Fields] -> [X | (field-words Fields)]
  [_ | Fields] -> (field-words Fields))

(define kept-words
  _ [] -> []
  Env [K | Kept] -> (if (cons? (word-of Env K)) [K | (kept-words Env Kept)] (kept-words Env Kept)))

(define inv-op?
  Op -> (element? Op [+ - * shen-jit.bit-and shen-jit.bit-or shen-jit.bit-xor]))

(define inv-operand
  As [var X] -> [var (alias-root X As)]
  _ [const K] -> [const K] where (and (integer? K) (shen-jit.fixnum? K))
  _ _ -> [])

(define inv-operand?
  Inv [var X] -> (element? X Inv)
  _ [const _] -> true
  _ _ -> false)

(define inv-operands?
  Inv A B -> (and (inv-operand? Inv A) (inv-operand? Inv B)
                  (or (and (cons? A) (= (hd A) var))
                      (and (cons? B) (= (hd B) var)))))

(define inv-variable
  _ _ _ [] -> []
  Op A B [[X Op A B] | _] -> [var X]
  Op A B [_ | Invs] -> (inv-variable Op A B Invs))

\\ Whether X calls a function or applies a closure anywhere, but in an error's message, which then raises:
\\ nothing runs after that.
(define calls?
  [const _] -> false
  [prim simple-error _] -> false
  [Op | _] -> true where (element? Op [call apply])
  [X | Xs] -> (or (calls? X) (calls? Xs))
  _ -> false)

\\ Whether F, as defined now, was declared a check (shen-jit.guard).
(define guard?
  G -> (and (shen-jit.symbol? G) (definition-property G shen-jit.guard false)))

\\ Whether what is defined now is sealed as it is installed: while sealing is on, a name with no
\\ definition counts as sealed, and this one never has one. F's own calls then reach the code made
\\ now, even where F was defined before unsealed, as a stub that the definition replaces is.
(define sealing?
  -> (shen-jit.sealed? shen-jit.lower.sealing))

\\ Where each parameter is: [float R], [word W] or [bits W], read from its slot, or the slot.
(define layout
  _ [] _ -> []
  B [K | Kinds] S -> [[K (load-register B K S)] | (layout B Kinds (+ S 1))]
      where (element? K [float word bits])
  B [_ | Kinds] S -> [S | (layout B Kinds (+ S 1))])

(define layout-env
  [] _ -> []
  [P | Ps] [L | Ls] -> [[P | L] | (layout-env Ps Ls)])

\\ Whether X makes a float of its own: a literal, a read from bytes, a conversion or a square root.
(define float-source?
  [const X] -> (and (number? X) (not (shen-jit.fixnum? X)))
  [prim Op _] -> true where (element? Op [shen-jit.f64 shen-jit.float shen-jit.sqrt])
  [call F Args] -> true where (foreign-float? F Args)
  [X | Xs] -> (or (float-source? X) (float-source-in? Xs))
  _ -> false)

(define float-source-in?
  [X | Xs] -> (or (float-source? X) (float-source-in? Xs))
  _ -> false)

\\ Whether code calls nothing, not even in tail position, but on its way to a raise, as an
\\ error's message is made: inlined, it calls nothing either but there, and a message inlines no
\\ calling body.
(define calls-only-to-raise?
  Is -> (and (not (tail-calls? Is)) (calls-safe-back? (reverse Is) [] false [])))

(define tail-calls?
  [] -> false
  [[Op | _] | _] -> true where (element? Op [tail-call tail-call-sealed tail-call-value])
  [_ | Is] -> (tail-calls? Is))

\\ Whether code calls nothing but, in tail position, sealed functions made already, or a value. One made
\\ later can call back what this code is of: each would then inline the other, and code would be made for
\\ each way through functions that call each other.
(define calls-only-made?
  [] -> true
  [[Op | _] | _] -> false where (element? Op [call call-sealed call-value tail-call push-handler])
  [[tail-call-sealed _ F _] | _] -> false where (not (made? F))
  [_ | Is] -> (calls-only-made? Is))

(define made?
  F -> (trap-error (do (shen-jit.function F) true) (/. E false)))

\\ Whether no call has registers to keep: after each, every way on leaves the definition, by a
\\ return, a tail call or a raise, before it reads or writes a register or goes back to a loop, as
\\ an error's message, made by calls, does. A handler keeps nothing of them, so none is allowed.
\\ The builder holds its instructions last first.
(define keeps-nothing-across?
  Backwards -> (calls-safe-back? Backwards [return tail-call tail-call-sealed tail-call-value] false []))

\\ Single backward pass over reversed instructions: every call is followed on every path by a
\\ raise or one of Exits before any register instruction, handler, or loop.
(define calls-safe-back?
  [] _ _ _ -> true
  [[push-handler | _] | _] _ _ _ -> false
  [[Op | _] | Is] Exits _ SafeLabels -> (calls-safe-back? Is Exits true SafeLabels)
      where (element? Op Exits)
  [[prim _ simple-error | _] | Is] Exits _ SafeLabels -> (calls-safe-back? Is Exits true SafeLabels)
  [[jump L] | Is] Exits _ SafeLabels -> (calls-safe-back? Is Exits (element? L SafeLabels) SafeLabels)
  [[jump-if-false _ L] | Is] Exits Safe SafeLabels
  -> (calls-safe-back? Is Exits (and Safe (element? L SafeLabels)) SafeLabels)
  [[jump-unless-entry _ _ L] | Is] Exits Safe SafeLabels
  -> (calls-safe-back? Is Exits (and Safe (element? L SafeLabels)) SafeLabels)
  [[label L] | Is] Exits Safe SafeLabels
  -> (calls-safe-back? Is Exits Safe (if Safe [L | SafeLabels] SafeLabels))
  [[Op | _] | Is] Exits Safe SafeLabels
  -> (if Safe (calls-safe-back? Is Exits true SafeLabels) false)
      where (element? Op [call call-sealed call-value])
  [[Op | _] | Is] Exits Safe SafeLabels -> (calls-safe-back? Is Exits Safe SafeLabels)
      where (element? Op [const move prim closure capture inline])
  [_ | Is] Exits _ SafeLabels -> (calls-safe-back? Is Exits false SafeLabels))

(define computes?
  [] -> false
  [[Op | _] | _] -> true where (element? Op [word* word-shr word-rotl word-rotr word-load64 word-unless-u<
                                             word-unless-u<= float+ float- float* float-divide float-sqrt float-load float-store
                                             float-load-at float-store-at float-load-index float-store-index
                                             fix-store8 fix-store16 fix-store32 fix-store-s32 word-store64
                                             fix-from-float word-load-index word-store-index float-call1 float-call2 float-call3
                                             float-unless< float-unless> float-unless<=
                                             float-unless>= float-unless= fix+ fix- fix* word+ word- word-and word-or word-xor
                                             word-shl word-sar fix-shl fix-sar fix-clz fix-ctz fix-popcount fix-bswap32
                                             word-load8 word-load16 word-load32 word-load-s32
                                             word-unless< word-unless> word-unless<= word-unless>= word-unless=])
  [_ | Is] -> (computes? Is))

\\ Registers. Field 12 of the builder is the next float register, field 14 the next word register.
(define register
  B Field Count -> (let R (<-address B Field)
                     (if (< R Count)
                         (do (address-> B Field (+ R 1)) R)
                         (no-register))))

\\ Code with registers that runs out of them, or has a value no register can take, is made again
\\ boxed: that is the one error that does it. Any other is the lowerer's own, and raises.
(define no-register
  -> (simple-error "shen-jit lowerer: no register left"))

(define out-of-registers
  E -> (if (= (error-to-string E) "shen-jit lowerer: no register left") [] (simple-error (error-to-string E))))

(define float-register
  B -> (register B 12 64))

(define word-register
  B -> (register B 14 16))

\\ A new register of Kind holding From (a slot, constant, or register place), checked/converted.
(define load-register
  B Kind From -> (let R (new-register B Kind)
                   (do (emit-to-register B Kind R From) R)))

\\ Reads whose value register code takes into a register of its kind from the slot the read leaves
\\ it in, checked as any read from a slot is: a typed struct's fixnum or float field, which
\\ shen-jit.field reads, and the length of bytes.
(define read-into-register?
  Op -> (element? Op [shen-jit.field-word shen-jit.field-float shen-jit.bytes-length]))

(define emitted-prim
  shen-jit.field-word -> shen-jit.field
  shen-jit.field-float -> shen-jit.field
  Op -> Op)

\\ Such a read into slot Top, for a register to take it from.
(define read-slot
  B Env Op Args Top -> (do (shen-jit.lower.value B Env [prim Op Args] Top (+ Top 1)) Top))

(define in-kind?
  Kind X Env -> (let Binding (assoc X Env)
                  (and (cons? Binding) (cons? (tl Binding)) (= Kind (hd (tl Binding))))))

\\ Whether B is making code with registers: its field 12, the next float register, is a number.
(define registers?
  B -> (number? (<-address B 12)))

(define float?
  B Env X -> (and (registers? B) (float-kind? Env X)))

\\ A value to keep in a register: a float or a fixnum, but not a constant, which an
\\ instruction takes as it is.
(define unboxed?
  B Env X -> (and (registers? B) (not (constant? X))
                  (not (= slot (kind Env X)))))

\\ Whether a double's index of bytes is a fixnum, read as a word with no tag to test: in a
\\ register, or a constant, as a field's offset in a record of floats is.
(define word-index?
  B Env I -> (and (registers? B) (word-kind? Env I)))

\\ What a variable bound to X is bound to: [float R] or [word W].
(define unbox
  B Env X Top -> [float (shen-jit.lower.float B Env X Top)] where (float-kind? Env X)
  B Env X Top -> [bits (shen-jit.lower.word B Env X Top)] where (= bits (kind Env X))
  B Env X Top -> [word (shen-jit.lower.word B Env X Top)])

(define box
  B Env X D Top -> (released B (freeze (emit-to-slot B D (unbox B Env X Top)))))

\\ A 64-bit word in W boxed into slot D: new bytes, its 8 there.
(define box-bits
  B D W -> (do (emit B [prim D shen-jit.bytes [const (constant B 8)]])
               (emit B [word-store64 D [const (constant B 0)] W])))

\\ Lower, then give back every register it took: what it computes leaves no value in one.
(define released
  B Lower -> (let RMark (<-address B 12)
                  WMark (<-address B 14)
                  Done (thaw Lower)
                  Back (address-> B 12 RMark)
                  Back2 (address-> B 14 WMark)
               Done))

\\ A let's value X, of Kind, computed into the first register free, M, whose own registers go back
\\ after: only M outlives X, so the lets of an inlined body, in a value, do not use up registers.
\\ X's first let may take M too, as into reads what it writes into M first.
(define down
  B Kind Env X Top -> (let Field (if (= Kind float) 12 14)
                           Count (if (= Kind float) 64 16)
                           M (<-address B Field)
                           Full (if (< M Count) skip (no-register))
                           Done (released B (freeze (into B Env Kind X M Top)))
                        (register B Field Count)))

\\ What a let binds in the kinds below: [float 0], [word 0], or a slot.
(define kind-of
  Env V -> (let K (kind Env V) (if (= K slot) 0 [K 0])))

(define float-kind?
  Env X -> (= float (kind Env X)))

(define word-kind?
  Env X -> (= word (kind Env X)))

\\ What X gives, float, word or slot, in one walk over X. A float: a float literal or variable,
\\ arithmetic of two floats, a float read from bytes, shen-jit.float, shen-jit.sqrt, a C function of
\\ doubles or a typed struct's float field. A word, a fixnum known to be one: a fixnum literal or
\\ variable, +, -, * and the bit operations over two of them, an integer read from bytes, a shift by a
\\ constant, a float truncated, a typed struct's fixnum field, or the length of bytes. Arithmetic
\\ mixing a float with an integer is a slot: it is done as + does it, boxed, so that an integer
\\ operand that is itself a sum keeps its exact value and its overflow check, and only the result
\\ becomes a float.
(define kind
  _ [const X] -> (cond ((and (integer? X) (shen-jit.fixnum? X)) word)
                       ((number? X) float)
                       (true slot))
  Env [var X] -> (let Binding (assoc X Env)
                   (if (and (cons? Binding) (cons? (tl Binding))
                            (element? (hd (tl Binding)) [float word bits]))
                       (hd (tl Binding))
                       slot))
  Env [prim shen-jit.word-op [[const Op] X Y]] -> (word-op-kind Env Op X Y)
  Env [prim Op [X Y]] -> (let KX (kind Env X)
                           (cond ((and (= KX float) (= float (kind Env Y))) float)
                                 ((and (= KX word) (not (= Op /)) (= word (kind Env Y))) word)
                                 (true slot)))
      where (element? Op [+ - * /])
  Env [prim Op [X Y]] -> (if (and (= word (kind Env X)) (= word (kind Env Y))) word slot)
      where (element? Op [shen-jit.bit-and shen-jit.bit-or shen-jit.bit-xor])
  _ [prim Op [_ _]] -> word where (element? Op [shen-jit.u8 shen-jit.u16 shen-jit.u32 shen-jit.s32])
  _ [prim Op _] -> word where (element? Op [shen-jit.field-word shen-jit.bytes-length])
  _ [prim shen-jit.field-float _] -> float
  Env [prim Op [X [const K]]] -> (if (= word (kind Env X)) word slot) where (shift? Op K)
  Env [prim Op [X Y]] -> (if (and (= word (kind Env X)) (= word (kind Env Y))) word slot)
      where (element? Op [shen-jit.shift-left shen-jit.shift-right])
  Env [prim Op [X]] -> (if (= word (kind Env X)) word slot) where (bit-count? Op)
  _ [prim shen-jit.f64 _] -> float
  Env [prim shen-jit.truncate [X]] -> (if (= float (kind Env X)) word slot)
  _ [prim shen-jit.float _] -> float
  _ [prim shen-jit.sqrt _] -> float
  _ [call F Args] -> (if (foreign-float? F Args) float slot)
  Env [let inlining _ Body] -> (kind Env Body)
  _ [let shen-jit.lower.loop [const Info] _] -> (loop-result Info)
  Env [let G [freeze E] Body] -> (kind [[G frozen (kind Env E)] | Env] Body)
  Env [apply [var G]] -> (frozen-kind (assoc G Env)) where (in-kind? frozen G Env)
  Env [let X V Body] -> (kind [[X | (kind-of Env V)] | Env] Body)
  Env [do _ Y] -> (kind Env Y)
  Env [if _ X Y] -> (kind Env Y) where (raises? X)
  Env [if _ X Y] -> (kind Env X) where (raises? Y)
  Env [if _ X Y] -> (let KX (kind Env X)
                      (if (and (not (= KX slot)) (= KX (kind Env Y))) KX slot))
  _ _ -> slot)

\\ What thawing a frozen value gives: what it gives.
(define frozen-kind
  [_ frozen K | _] -> K
  _ -> slot)

\\ Whether X raises, on every way through it, as a check's error does: it gives no value, so an if
\\ with such a branch gives what its other branch does.
(define raises?
  [prim simple-error _] -> true
  [let _ _ Body] -> (raises? Body)
  [do _ Y] -> (raises? Y)
  [if _ X Y] -> (and (raises? X) (raises? Y))
  _ -> false)

\\ Whether a branch of an if in a register of Kind gives that kind, or raises.
(define branch-of?
  Env Kind X -> (or (raises? X) (= Kind (kind Env X))))

\\ A branch computed into R, or, one that raises, only run.
(define branch-into
  B Kind Env X R Top -> (shen-jit.lower.effect B Env X Top) where (raises? X)
  B Kind Env X R Top -> (let T (register-of B Kind Env X Top)
                          (if (= T R) skip (emit B [(move-op Kind) R T]))))

\\ What a word operation (lib/word.shen) gives: a 64-bit word, bits, from words, a fixnum or bytes
\\ as each takes them; a fixnum or a float from a word; or, for a comparison or anything else, slot.
(define word-op-kind
  Env wof X _ -> (if (= word (kind Env X)) bits slot)
  Env wfixnum X _ -> (if (= bits (kind Env X)) word slot)
  Env wfloat X _ -> (if (= bits (kind Env X)) float slot)
  Env wget _ I -> (if (= word (kind Env I)) bits slot)
  Env Op X Y -> (if (and (= bits (kind Env X)) (= word (kind Env Y))) bits slot)
      where (element? Op [wshl wshr wsar wrotl wrotr])
  Env Op X Y -> (if (and (= bits (kind Env X)) (= bits (kind Env Y))) bits slot)
      where (element? Op [w+ w- w* wand wor wxor])
  _ _ _ _ -> slot)

\\ A comparison in registers needs both operands of the same kind. Converting a fixnum to a
\\ float can round it, so mixed comparisons keep the primitive's exact ordering.
(define unboxed-test?
  B Env Op [X Y] -> (and (registers? B)
                         (element? Op [< > <= >= =])
                         (let KX (kind Env X)
                           (and (not (= KX slot)) (= KX (kind Env Y)))))
  B Env shen-jit.word-op [[const Op] X Y] -> (and (registers? B) (element? Op [w< w<= wu< wu<=])
                                                  (= bits (kind Env X)) (= bits (kind Env Y)))
  _ _ _ _ -> false)

(define unboxed-test
  B Env Op X Y Else Top
  -> (released B (freeze (let Float (or (float-kind? Env X) (float-kind? Env Y))
                              OX (if Float (shen-jit.lower.float B Env X Top) (shen-jit.lower.word B Env X Top))
                              OY (if Float (shen-jit.lower.float B Env Y Top) (shen-jit.lower.word B Env Y Top))
                           (emit B [(unless Float Op) OX OY Else])))))

(define unless
  true < -> float-unless<
  true > -> float-unless>
  true <= -> float-unless<=
  true >= -> float-unless>=
  true = -> float-unless=
  false < -> word-unless<
  false > -> word-unless>
  false <= -> word-unless<=
  false >= -> word-unless>=
  false = -> word-unless=
  false w< -> word-unless<
  false w<= -> word-unless<=
  false wu< -> word-unless-u<
  false wu<= -> word-unless-u<=
  false u>= -> word-unless-u>=)

\\ The register that holds X, a float, computing it if need be.
(define shen-jit.lower.float
  B Env [prim Op [X Y]] Top -> (float-arithmetic-to B Env Op X Y Top new)
      where (and (element? Op [+ - * /]) (float-kind? Env [prim Op [X Y]]))
  B Env [prim shen-jit.float [X]] Top -> (shen-jit.lower.float B Env X Top)
  B Env [call F Args] Top
  -> (let Rs (released B (freeze (floats B Env Args Top)))
          R (float-register B)
       (do (emit B [(float-call (length Args)) R F | Rs]) R))
      where (foreign-float? F Args)
  B Env [prim shen-jit.sqrt [X]] Top
  -> (let RX (released B (freeze (shen-jit.lower.float B Env X Top)))
          R (float-register B)
       (do (emit B [float-sqrt R RX]) R))
  B Env [prim shen-jit.f64 [M I]] Top
  -> (indexed-load B Env M I true float-load-index float-load-at float Top)
      where (word-index? B Env I)
  B Env [prim shen-jit.f64 Args] Top
  -> (let Operands (operands B Env Args Top)
          R (float-register B)
       (do (emit B [float-load R | Operands]) R))
  B Env [prim shen-jit.word-op [[const wfloat] X _]] Top
  -> (let W (released B (freeze (shen-jit.lower.word B Env X Top)))
       (load-register B float [word W]))
      where (= bits (kind Env X))
  B Env [prim shen-jit.field-float Args] Top
  -> (load-register B float (read-slot B Env shen-jit.field-float Args Top))
  B Env X Top -> (in-register B float Env X Top))

\\ A sealed C function of doubles giving a double, which lib/ffi.shen marks, called with as many:
\\ its arguments and result stay in registers, and the call is to C, which keeps nothing of them.
(define foreign-float?
  F Args -> (and (shen-jit.symbol? F) (shen-jit.sealed? F)
                 (= (length Args) (definition-property F shen-jit.foreign-floats -1))))

(define float-call
  1 -> float-call1
  2 -> float-call2
  3 -> float-call3)

\\ The registers of Xs, each a float, computed in order.
(define floats
  _ _ [] _ -> []
  B Env [X | Xs] Top -> (let R (shen-jit.lower.float B Env X Top)
                          [R | (floats B Env Xs Top)]))

\\ Both operands are evaluated before either is checked, as the primitive does. A
\\ float divided by zero raises, as / does: float-divide tests the divisor, where float/ would give an
\\ infinity. The result goes into register To, or into a new one when To is new.
(define float-arithmetic-to
  B Env Op X Y Top To
  -> (let Pair (released B (freeze (let OX (float-operand B Env X Top)
                                        Top1 (if (= OX Top) (+ Top 1) Top)
                                        OY (float-operand B Env Y Top1)
                                     [(float-of B OX) | (float-of B OY)])))
          R (if (= To new) (float-register B) To)
       (do (emit B [(float-op Op) R (hd Pair) (tl Pair)]) R)))

\\ A float operand is [float R], already in register R, as is a fixnum, converted; any other
\\ is a slot or a constant.
(define float-operand
  B Env X Top -> [float (shen-jit.lower.float B Env X Top)]
      where (or (float? B Env X) (unboxed? B Env X))
  B Env X Top -> (operand B Env X Top))

(define float-of
  _ [float R] -> R
  B O -> (load-register B float O))

(define float-op
  + -> float+
  - -> float-
  * -> float*
  / -> float-divide)

\\ The word operand that holds X, a fixnum: a register, computing it if need be, or a constant.
(define shen-jit.lower.word
  B _ [const N] _ -> [const (constant B N)] where (and (integer? N) (shen-jit.fixnum? N))
  B Env [prim Op [X Y]] Top -> (word-arithmetic-to B Env Op X Y Top new)
      where (and (element? Op [+ - * shen-jit.bit-and shen-jit.bit-or shen-jit.bit-xor])
                 (word-kind? Env X) (word-kind? Env Y))
  B Env [prim Op [M I]] Top
  -> (indexed-load B Env M I false none (word-load Op) new Top)
      where (element? Op [shen-jit.u8 shen-jit.u16 shen-jit.u32 shen-jit.s32])
  \\ A shift right keeps the sign, as word-sar does. What a shift left moves past the 62 bits of a
  \\ fixnum is gone, so its result shifts 2 further, then back with the sign.
  B Env [prim Op [X [const K]]] Top
  -> (let OX (released B (freeze (shen-jit.lower.word B Env X Top)))
          W (word-register B)
       (do (if (= Op shen-jit.shift-right)
               (emit B [word-sar W OX [const (constant B K)]])
               (do (emit B [word-shl W OX [const (constant B (+ K 2))]])
                   (emit B [word-sar W W [const (constant B 2)]])))
           W))
      where (and (shift? Op K) (word-kind? Env X))
  \\ Any other count is tested, as the primitive tests it, and so is a constant past what one may be.
  B Env [prim Op [X Y]] Top
  -> (word-instruction-to B Env (if (= Op shen-jit.shift-left) fix-shl fix-sar) X Y Top new)
      where (and (element? Op [shen-jit.shift-left shen-jit.shift-right]) (word-kind? Env X) (word-kind? Env Y))
  B Env [prim Op [X]] Top
  -> (let OX (released B (freeze (shen-jit.lower.word B Env X Top)))
          W (word-register B)
       (do (emit B [(bit-count Op) W OX]) W))
      where (and (bit-count? Op) (word-kind? Env X))
  B Env [prim shen-jit.word-op [[const Op] X Y]] Top -> (word-op-to B Env Op X Y Top new)
      where (element? (word-op-kind Env Op X Y) [word bits])
  \\ A float truncated, raising out of line for one outside the fixnums.
  B Env [prim shen-jit.truncate [X]] Top
  -> (let F (released B (freeze (shen-jit.lower.float B Env X Top)))
          W (word-register B)
       (do (emit B [fix-from-float W F]) W))
      where (= float (kind Env X))
  B Env [prim Op Args] Top -> (load-register B word (read-slot B Env Op Args Top))
      where (element? Op [shen-jit.field-word shen-jit.bytes-length])
  B Env X Top -> (in-register B (if (= bits (kind Env X)) bits word) Env X Top))

\\ A word operation in word registers, its result into register To, or a new one when To is new:
\\ a fixnum as a word is the same 64 bits, and a word as a fixnum is checked as fix+ checks a sum.
(define word-op-to
  B Env wof X _ Top To -> (word-into B (shen-jit.lower.word B Env X Top) To)
  B Env wfixnum X _ Top To
  -> (let OX (released B (freeze (shen-jit.lower.word B Env X Top)))
          W (word-to B To)
       (do (emit B [fix+ W OX [const (constant B 0)]]) W))
  B Env wget M I Top To
  -> (indexed-load B Env M I true word-load-index word-load64 To Top)
  B Env Op X Y Top To -> (word-instruction-to B Env (word-instruction Op) X Y Top To))

\\ The operations of one fixnum that a word register's fixnum takes into another: the counts of bits,
\\ and the reversal of 32 bits, which raises out of line for a fixnum past them, as the primitive does.
(define bit-count?
  Op -> (element? Op [shen-jit.clz shen-jit.ctz shen-jit.popcount shen-jit.bswap32]))

(define bit-count
  shen-jit.clz -> fix-clz
  shen-jit.ctz -> fix-ctz
  shen-jit.popcount -> fix-popcount
  shen-jit.bswap32 -> fix-bswap32)

(define word-into
  _ O new -> O
  B O R -> (do (if (= O R) skip (emit B [word-move R O])) R))

(define word-instruction
  w+ -> word+
  w- -> word-
  w* -> word*
  wand -> word-and
  wor -> word-or
  wxor -> word-xor
  wshl -> word-shl
  wshr -> word-shr
  wsar -> word-sar
  wrotl -> word-rotl
  wrotr -> word-rotr)

\\ The register of Kind, float or word, that holds X, for what both compute alike: a variable's own,
\\ an inlined body's, a loop's inlined there, which gives this kind, the lets, do, and an if whose
\\ branches both give it. Anything else is converted (converted).
(define in-register
  _ Kind Env [var X] _ -> (hd (tl (tl (assoc X Env)))) where (in-kind? Kind X Env)
  B Kind Env [let inlining [const F] Body] Top -> (mark B F (freeze (register-of B Kind Env Body Top)))
  B Kind Env [let shen-jit.lower.loop [const Info] Body] Top
  -> (let R (new-register B Kind)
          End (new-label B)
          Done (released B (freeze (alone B (freeze (inlined-loop B Env Info Body [exit Kind R End] Top)))))
       (do (emit B [label End]) R))
      where (= (loop-result Info) Kind)
  B Kind Env [let shen-jit.lower.loop C Body] Top -> (converted B Kind Env [let shen-jit.lower.loop C Body] Top)
  B Kind Env [let G [freeze E] Body] Top -> (register-of B Kind Env (thaw-in G E Body) Top)
      where (inline-thaw? G E Body)
  B Kind Env [let G [freeze E] Body] Top
  -> (let R (new-register B Kind)
          Done (frozen-value B Env G E Body Kind R Top)
       R)
      where (> (thaws G Body true) 0)
  B Kind Env [let X [var Y] Body] Top -> (register-of B Kind (bound-to B Env X [var Y] Top) Body Top)
      where (unboxed? B Env [var Y])
  B Kind Env [let X V Body] Top -> (down B Kind Env [let X V Body] Top)
      where (unboxed? B Env V)
  B Kind Env [let X V Body] Top
  -> (let Bound (let-bound B Env X V Top) (register-of B Kind (hd Bound) Body (tl Bound)))
  B Kind Env [do X Y] Top -> (do (shen-jit.lower.effect B Env X Top) (register-of B Kind Env Y Top))
  B Kind Env [if C X Y] Top
  -> (let R (new-register B Kind)
       (do (into-if B Env Kind C X Y R Top none) R))
      where (and (branch-of? Env Kind X) (branch-of? Env Kind Y))
  B Kind Env X Top -> (converted B Kind Env X Top))

\\ X in a register of Kind: a float or a fixnum one gives, converted, or what it gives boxed, checked.
(define converted
  B float Env X Top -> (let W (released B (freeze (shen-jit.lower.word B Env X Top)))
                         (load-register B float [word W]))
      where (unboxed? B Env X)
  B Kind Env X Top -> (load-register B Kind (operand B Env X Top)))

(define register-of
  B float Env X Top -> (shen-jit.lower.float B Env X Top)
  B _ Env X Top -> (shen-jit.lower.word B Env X Top))

(define new-register
  B float -> (float-register B)
  B _ -> (word-register B))

(define move-op
  float -> float-move
  _ -> word-move)

\\ An index of an access to bytes or elements: for Scaled=true (where scaled-index? found X * 8),
\\ the unscaled word operand X; for Scaled=false, a byte index whose last sum or difference of two
\\ fixnums needs no overflow check of its own because any non-fixnum is past the end of any bytes.
(define index-of
  B Env true [prim * [X [const 8]]] Top -> (shen-jit.lower.word B Env X Top)
  B Env true [prim * [[const 8] X]] Top -> (shen-jit.lower.word B Env X Top)
  B Env false [prim Op [X Y]] Top -> (word-instruction-to B Env (if (= Op +) word+ word-) X Y Top new)
      where (and (element? Op [+ -]) (word-kind? Env X) (word-kind? Env Y))
  B Env Scaled [let inlining [const F] I] Top -> (mark B F (freeze (index-of B Env Scaled I Top)))
  B Env Scaled [let X V I] Top -> (index-of B (bound-to B Env X V Top) Scaled I Top)
      where (unboxed? B Env V)
  B Env Scaled [let X [var Y] I] Top -> (index-of B [[X | (shen-jit.lower.slot Y Env)] | Env] Scaled I Top)
      where (number? (shen-jit.lower.slot Y Env))
  B Env false I Top -> (shen-jit.lower.word B Env I Top))

\\ Whether the index of bytes I of a double or a word is a fixnum X times 8, as (fx* X 8),
\\ floats.get and words.get give it, through the lets that inlining leaves: the access then takes X
\\ as an index of elements (float-load-index, word-load-index and their stores), which it scales,
\\ with no product to check. An X past the elements raises as an index past the end, as an index
\\ of bytes that overflows does in typed code.
\\ Not a shift left, which keeps 62 bits where the access would not.
(define scaled-index?
  B Env [prim * [X [const 8]]] -> (word-kind? Env X)
  B Env [prim * [[const 8] X]] -> (word-kind? Env X)
  B Env [let inlining _ I] -> (scaled-index? B Env I)
  B Env [let X V I] -> (let Kind (kind-of Env V)
                         (scaled-index? B [[X | (if (cons? Kind) [(hd Kind) none] none)] | Env] I))
      where (unboxed? B Env V)
  B Env [let X [var Y] I] -> (scaled-index? B [[X | (shen-jit.lower.slot Y Env)] | Env] I)
      where (number? (shen-jit.lower.slot Y Env))
  _ _ _ -> false)

\\ [Scaled | OI] for a memory index I: scaled element index when AllowScaled and I is X * 8,
\\ otherwise a byte index.
(define memory-index
  B Env AllowScaled I Top -> (let Scaled (and AllowScaled (scaled-index? B Env I))
                               [Scaled | (index-of B Env Scaled I Top)]))

(define indexed-load
  B Env M I AllowScaled ScaledOp ByteOp Dest Top
  -> (let OM (operand B Env M Top)
          Top1 (if (= OM Top) (+ Top 1) Top)
          Idx (released B (freeze (memory-index B Env AllowScaled I Top1)))
          R (cases (= Dest float) (float-register B) (= Dest new) (word-register B) true Dest)
       (do (emit B [(if (hd Idx) ScaledOp ByteOp) R OM (tl Idx)]) R)))

(define word-arithmetic-to
  B Env Op X Y Top To -> (word-instruction-to B Env (word-op-of Env Op X Y) X Y Top To))

\\ Instruction Op of the words X and Y, into register To, or a new one when To is new, which may be
\\ one that computing them took and gave back.
(define word-instruction-to
  B Env Op X Y Top To
  -> (let Pair (released B (freeze (let OX (shen-jit.lower.word B Env X Top)
                                        OY (shen-jit.lower.word B Env Y Top)
                                     [OX | OY])))
          W (word-to B To)
       (do (emit B [Op W (hd Pair) (tl Pair)]) W)))

(define word-to
  B new -> (word-register B)
  _ To -> To)

\\ One more than a fixnum below another is a fixnum, so that sum needs no check.
\\ A fixnum that a test has just found below another, plus a larger constant that is not negative,
\\ is word+, unchecked, only as a loop's own call passes it, alone, to a parameter that the test at
\\ the loop's head finds below a fixnum (stepping, step-env): it is below the greatest fixnum, so the
\\ sum passes it by less than the step, exactly, in 64 bits, and that test, which comes before
\\ anything else reads the parameter, compares its exact value and checks it where it does not find
\\ it below (past-checked), so that a step past the greatest fixnum raises "integer overflow" there.
\\ Anywhere else such a sum could reach what checks only its own result, or nothing, as fix- and
\\ float-from-word do, and is checked. The other fixnum, and what an indexed one is added to, must be
\\ exact (exact?), not such a sum, or sums of sums could pass 64 bits. A fixnum less a constant that
\\ its floor allows (floored) is a fixnum, so word-.
(define word-op-of
  Env + X [const K] -> word+ where (and (>= K 0) (known? below Env X) (or (<= K 1) (stepping? Env)))
  Env + [const K] Y -> word+ where (and (>= K 0) (known? below Env Y) (or (<= K 1) (stepping? Env)))
  Env + X Y -> word+ where (or (and (known? indexed Env X) (exact? Env Y))
                               (and (known? indexed Env Y) (exact? Env X)))
  Env - X [const K] -> word- where (floor-step? Env X K)
  _ Op _ _ -> (word-op Op))

\\ Whether X is a variable in a word register of which Env has the fact [Key W]: indexed, that the
\\ arguments of a loop's own call read or write bytes at it, as again finds, so that it is a fixnum
\\ from 0 to the length, and it plus a fixnum is exact in 64 bits, the read raising the next time
\\ round if that went past the greatest one; or below, that a test found it below a fixnum (bounded).
(define known?
  Key Env [var X] -> (let Ws (word-of Env X) (and (cons? Ws) (cons? (assoc [Key (hd Ws)] Env))))
  _ _ _ -> false)

\\ [W] for a variable X bound to word register W, else [].
(define word-of
  Env X -> (let Binding (assoc X Env)
             (if (and (cons? Binding) (cons? (tl Binding)) (= word (hd (tl Binding))))
                 [(second (tl Binding))]
                 [])))

\\ A shift of a fixnum by a constant count, left by at most 61, right by at most 63.
(define shift?
  shen-jit.shift-left K -> (and (integer? K) (>= K 0) (<= K 61))
  shen-jit.shift-right K -> (and (integer? K) (>= K 0) (<= K 63))
  _ _ -> false)

(define word-load
  shen-jit.u8 -> word-load8
  shen-jit.u16 -> word-load16
  shen-jit.u32 -> word-load32
  shen-jit.s32 -> word-load-s32)

(define word-op
  + -> fix+
  - -> fix-
  * -> fix*
  shen-jit.bit-and -> word-and
  shen-jit.bit-or -> word-or
  shen-jit.bit-xor -> word-xor)

\\ X for its effect: a float stored into bytes stays unboxed, as does a fixnum index, also
\\ inside the lets an inlined body binds its parameters with. In code with no registers, X's
\\ value goes to a slot, as for any value.
(define shen-jit.lower.effect
  B Env X Top -> (shen-jit.lower.value B Env X Top (+ Top 1)) where (not (registers? B))
  B Env X Top -> (released B (freeze (effect-h B Env X Top))))

(define effect-h
  B Env [let inlining [const F] Body] Top
  -> (mark B F (freeze (effect-h B Env Body Top)))
  B Env [let shen-jit.lower.loop [const Info] Body] Top
  -> (let End (new-label B)
       (do (alone B (freeze (inlined-loop B Env Info Body [exit effect none End] Top)))
           (emit B [label End])))
  B Env [let X V Body] Top -> (let Bound (let-bound B Env X V Top) (effect-h B (hd Bound) Body (tl Bound)))
  B Env [do X Y] Top -> (do (shen-jit.lower.effect B Env X Top) (effect-h B Env Y Top))
  \\ Each branch for its effect too, as an inlined store's gives its value back: its value went to a
  \\ slot that nothing read, each round in a loop. A branch that raises jumps nowhere after.
  B Env [if C X Y] Top
  -> (let Else (new-label B)
          End (new-label B)
       (do (released B (freeze (do (test B Env C Else Top)
                                   (effect-branch B Env C true X Top))))
           (if (raises? X) skip (emit B [jump End]))
           (emit B [label Else])
           (released B (freeze (effect-branch B Env C false Y Top)))
           (emit B [label End])))
  _ _ [const _] _ -> skip
  _ _ [var _] _ -> skip
  B Env [prim Op [M I V]] Top -> (stored B Env Op (operand B Env M Top) I V Top)
      where (register-store? B Env Op I V)
  B Env [prim shen-jit.copy-bytes [M I W [const 0] [const 8]]] Top
  -> (stored B Env shen-jit.s64! (operand B Env M Top) I W Top)
      where (word-stored? B Env I W)
  B Env X Top -> (shen-jit.lower.value B Env X Top (+ Top 1)))

(define effect-branch
  B Env C Truth X Top -> (do (past-checked B Env C Truth)
                             (shen-jit.lower.effect B (bounded B Env C Truth) X Top)))

\\ Whether a store into bytes keeps its value in a register: a float, at any index, or a fixnum, at a
\\ fixnum index, either of them a constant or not.
(define register-store?
  B Env shen-jit.f64! _ V -> (and (registers? B) (float? B Env V))
  B Env Op I V -> (and (registers? B) (word-kind? Env I) (word-kind? Env V))
      where (element? Op [shen-jit.u8! shen-jit.u16! shen-jit.u32! shen-jit.s32! shen-jit.s64!])
  _ _ _ _ _ -> false)

\\ The store into the bytes in OM, M's operand: a float from its register, at an index of doubles
\\ where scaled-index? finds one; a fixnum from its word register, checked to fit as the primitive
\\ checks it (fix-store8 and the others), or as it is for shen-jit.s64!, which takes any fixnum.
(define stored
  B Env shen-jit.f64! OM I V Top
  -> (let Top1 (if (= OM Top) (+ Top 1) Top)
          Word (word-index? B Env I)
          Idx (if Word (memory-index B Env true I Top1) [false | (operand B Env I Top1)])
          Top2 (if (= (tl Idx) Top1) (+ Top1 1) Top1)
          R (shen-jit.lower.float B Env V Top2)
       (emit B [(cases (hd Idx) float-store-index Word float-store-at true float-store) OM (tl Idx) R]))
  B Env Op OM I V Top
  -> (let Top1 (if (= OM Top) (+ Top 1) Top)
          Idx (memory-index B Env (= Op shen-jit.s64!) I Top1)
          Top2 (if (= (tl Idx) Top1) (+ Top1 1) Top1)
          W (shen-jit.lower.word B Env V Top2)
       (emit B [(if (hd Idx) word-store-index (fixnum-store Op)) OM (tl Idx) W])))

\\ Whether a copy of 8 bytes from 0 is a 64-bit word's into bytes at a fixnum index, as word.set
\\ makes it: the word's register stored there, as word-store64.
(define word-stored?
  B Env I W -> (and (registers? B) (word-kind? Env I) (= bits (kind Env W))))

(define fixnum-store
  shen-jit.u8! -> fix-store8
  shen-jit.u16! -> fix-store16
  shen-jit.u32! -> fix-store32
  shen-jit.s32! -> fix-store-s32
  shen-jit.s64! -> word-store64)

\\ An inlined loop (inline-loop), its parameters bound in Env. Each goes where the loop keeps it,
\\ a register of its kind or a slot, of its own unless the loop passes it on as it is and it is
\\ already there; then comes the loop's head, and the body, whose calls of the loop's function
\\ in tail position go back to it (again), and whose other tail positions go to Target.
(define inlined-loop
  B Env [F Kinds _ Params Kept] Body Target Top
  -> (mark B F
       (freeze (let Placed (place B Env Params Kinds Kept (goes-round-in? F (length Params) Body) Body Top [])
                    Layout (hd Placed)
                    L (new-label B)
                    Head (emit B [loop L])
                    Starts (map (/. P (not (exact? Env [var P]))) Params)
                    Stepped (stepped Params Layout Kept Starts (self-calls F (length Params) Body)
                                     (binders Body) 1)
                    Within (append Stepped (layout-env Params Layout) Env)
                    Loops (<-address B 13)
                    In (address-> B 13 [[L Layout Params F (head-tested Within Body Layout)] | Loops])
                    Done (expr B Within Body Target (hd (tl Placed)))
                 (address-> B 13 Loops)))))

\\ Lower, with no loop around to go back to: a loop that makes its own exit is in no tail position of
\\ the loops around it, so a call of their functions in its body is a call, not again.
(define alone
  B Lower -> (let Loops (<-address B 13)
                  Off (address-> B 13 [])
                  Done (thaw Lower)
                  On (address-> B 13 Loops)
               Done))

\\ Where an inlined loop keeps each parameter, moved there if need be, and the first slot above. One
\\ that a loop going round passes on as it is and reads or writes bytes in goes to a slot that
\\ nothing has written, unless it is a parameter of the code: then the move is its only write before
\\ the loop, and the JIT may keep the memory it holds as it keeps a parameter's. Where its value was
\\ computed, the code before may have kept temporaries, as a view's check does.
(define place
  _ _ [] _ _ _ _ Top Layout -> [(reverse Layout) Top]
  B Env [P | Ps] [K | Ks] [Kept | More] Round Body Top Layout
  -> (let Now (tl (assoc P Env))
          Kind (if (and (registers? B) (element? K [float word bits])) K slot)
       (cond ((and Kept Round (= Kind slot) (number? Now) (>= Now (+ (<-address B 1) 2)) (registers? B)
                   (bytes-of? P Body))
              (let S (if (> Top (<-address B 7)) Top (<-address B 7))
                (do (reserve B S)
                    (emit B [move S Now])
                    (place B Env Ps Ks More Round Body (+ S 1) [S | Layout]))))
             ((and Kept (if (= Kind slot) (number? Now) (and (cons? Now) (= (hd Now) Kind))))
              (place B Env Ps Ks More Round Body Top [Now | Layout]))
             ((= Kind slot)
              (do (reserve B Top)
                  (emit-to-slot B Top Now)
                  (place B Env Ps Ks More Round Body (+ Top 1) [Top | Layout])))
             (true (let R (new-register B Kind)
                     (do (emit-to-register B Kind R Now)
                         (place B Env Ps Ks More Round Body Top [[Kind R] | Layout])))))))

\\ Whether X, the body of an inlined loop of F with N parameters, calls F in tail position, so that
\\ it goes round. A call under and or or is tested, not gone round with.
(define goes-round-in?
  F N [if _ X Y] -> (or (goes-round-in? F N X) (goes-round-in? F N Y))
  _ _ [let shen-jit.lower.loop _ _] -> false
  F N [let _ [freeze E] Body] -> (or (goes-round-in? F N E) (goes-round-in? F N Body))
  F N [let _ _ Body] -> (goes-round-in? F N Body)
  F N [do _ Y] -> (goes-round-in? F N Y)
  F N [call F Args] -> (= (length Args) N)
  _ _ _ -> false)

\\ Whether X reads or writes bytes in P, or in a variable bound to it, anywhere in it.
(define bytes-of?
  P [prim Op [[var P] | _]] -> true where (byte-access? Op)
  _ [const _] -> false
  P [let X [var P] Body] -> (or (bytes-of? X Body) (bytes-of? P Body))
  P [let P V _] -> (bytes-of? P V)
  P [X | Xs] -> (or (bytes-of? P X) (bytes-of? P Xs))
  _ _ -> false)

\\ A raise's message is computed by calls, after which no register holds what it held: each register
\\ the message reads is boxed into a slot first, from Top up, and the message, made as boxed code,
\\ reads that. The new environment and the next free slot.
(define spill
  B Env [] Top -> [Env Top]
  B Env [V | Vs] Top
  -> (let Binding (assoc V Env)
       (if (and (cons? Binding) (cons? (tl Binding)) (element? (hd (tl Binding)) [float word bits]))
           (do (reserve B Top)
               (emit-to-slot B Top (tl Binding))
               (spill B [[V | Top] | Env] Vs (+ Top 1)))
           (spill B Env Vs Top))))

(define emit-to-slot
  B S [float R] -> (emit B [float-box S R])
  B S [word W] -> (emit B [word-box S W])
  B S [bits W] -> (box-bits B S W)
  B S From -> (emit B [move S From]))

(define emit-to-register
  B float R [float From] -> (emit B [float-move R From])
  B float R [word From] -> (emit B [float-from-word R From])
  B float R From -> (emit B [float-number R From]) where (or (number? From) (constant? From))
  B word W [word From] -> (emit B [word-move W From])
  B word W From -> (emit B [word-number W From]) where (or (number? From) (constant? From))
  B bits W [bits From] -> (emit B [word-move W From])
  B bits W From -> (emit B [word-load64 W From [const (constant B 0)]]) where (or (number? From) (constant? From))
  _ _ _ _ -> (no-register))

\\ A tail call of a loop's own function, the definition's or an inlined one's, the innermost
\\ first: its arguments go to the parameters, the floats and fixnums among them to their
\\ registers, and the code goes back to the loop's head. Field 13 of the builder holds the
\\ loops, each [L Layout Params F Headed], innermost first, Headed the word registers of the
\\ parameters that the test at its head finds below a fixnum (head-tested).
(define loops?
  B F Args -> (cons? (loop-of F (length Args) (<-address B 13))))

(define loop-of
  _ _ [] -> []
  F N [[L Layout Params F Headed] | _] -> [L Layout Params F Headed] where (= (length Params) N)
  F N [_ | Loops] -> (loop-of F N Loops))

(define shen-jit.lower.again
  B Env F Args Top
  -> (let Loop (loop-of F (length Args) (<-address B 13))
          Layout (hd (tl Loop))
          Indexed (append (map (/. W [[indexed W] | true]) (byte-indexed-each Env Args))
                          (append (map (/. W [[headed W] | true]) (nth 5 Loop)) Env))
          Ordered (in-order Indexed (paired Args Layout))
       (do (loop-args B Indexed (map (/. A (hd A)) Ordered) (map (/. A (second A)) Ordered) Layout
                                     (if (> Top (+ (length Args) 2)) Top (+ (length Args) 2)) [] [])
           (emit B [again (hd Loop)]))))

(define paired
  [X | Xs] [Y | Ys] -> [[X Y] | (paired Xs Ys)]
  _ _ -> [])

\\ A loop's own arguments, each [X Place], in the order they are computed. One that cannot raise
\\ or write (effect-free?) can wait until no other argument reads its place, and is then computed
\\ into it, not into a new register moved there after: a step read by the sum after it, as a dot
\\ product's indices are. The others keep their order, left to right, which only they could show.
(define in-order
  _ [] -> []
  Env Args -> (let Next (next-arg Env Args (first-effect Env Args) Args)
                [Next | (in-order Env (remove Next Args))]))

\\ The first that may go now, one that is effect-free or the first that is not, whose place no
\\ other reads; else the first.
(define next-arg
  _ All _ [] -> (hd All)
  Env All First [A | As] -> A where (and (or (= A First) (effect-free? Env A))
                                         (not (place-read? Env (remove A All) (second A))))
  Env All First [_ | As] -> (next-arg Env All First As))

(define first-effect
  _ [] -> none
  Env [A | As] -> (if (effect-free? Env A) (first-effect Env As) A))

(define place-read?
  Env Args [Kind R] -> (reads-register? Env (map (/. A (hd A)) Args) [Kind R])
  Env Args S -> (reads? Env (map (/. A (hd A)) Args) S))

\\ Whether computing X into Place cannot raise or write: X is a variable already in that slot, or,
\\ for a register, a variable in a register of its kind, a constant, or a sum, difference or
\\ product of floats, or a sum of fixnums that is unchecked (word-op-of, step-env), over those, as
\\ inlining leaves them, in lets that rename.
(define effect-free?
  Env [[var V] S] -> true where (= (shen-jit.lower.slot V Env) S)
  Env [X [Kind R]] -> (computes-purely? (step-env Env Kind X R) Kind X)
  _ _ -> false)

(define computes-purely?
  Env Kind [var V] -> (in-kind? Kind V Env)
  _ _ [const _] -> true
  Env Kind [let inlining [const _] Body] -> (computes-purely? Env Kind Body)
  Env Kind [let X [var Y] Body] -> (computes-purely? [[X | (tl (assoc Y Env))] | Env] Kind Body)
      where (or (in-kind? float Y Env) (in-kind? word Y Env))
  Env float [prim Op [X Y]] -> (and (computes-purely? Env float X) (computes-purely? Env float Y))
      where (and (element? Op [+ - *]) (float-kind? Env [prim Op [X Y]]))
  Env word [prim + [X Y]] -> (and (computes-purely? Env word X) (computes-purely? Env word Y))
      where (and (word-kind? Env [prim + [X Y]]) (= (word-op-of Env + X Y) word+))
  _ _ _ -> false)

\\ Each argument computed into its parameter's place in Layout, a slot or a register, for a loop's
\\ own call or a named tail call (window 0). An argument already in its slot costs nothing, even
\\ when a later one reads it, since nothing else writes that slot; one whose slot a later argument
\\ still reads goes to a temporary at Top, and Moves puts it in place after the last argument. One
\\ for a register is computed into it at once when no later argument reads that register, as a
\\ loop's counters and sums are; otherwise into a new register, moved to its parameter's last,
\\ after every argument has read the parameters. A parameter's own register is then copied, as
\\ another parameter's move could overwrite it. What reads a register is any variable bound to it,
\\ as a let of a parameter is. Top starts above every parameter slot.
(define loop-args
  B _ [] _ _ _ Moves RMoves
  -> (do (map (/. M (emit B [move | M])) Moves)
         (map (/. M (emit B M)) RMoves))
  B Env [X | Xs] [[Kind R] | Ls] Layout Top Moves RMoves
  -> (do (into B (step-env Env Kind X R) Kind X R Top)
         (loop-args B Env Xs Ls Layout Top Moves RMoves))
      where (not (reads-register? Env Xs [Kind R]))
  B Env [X | Xs] [[Kind R] | Ls] Layout Top Moves RMoves
  -> (let T (register-of B Kind (step-env Env Kind X R) X Top)
          Move (move-op Kind)
          Kept (if (and (element? [Kind T] Layout) (not (= T R)))
                   (let C (new-register B Kind)
                     (do (emit B [Move C T]) C))
                   T)
       (loop-args B Env Xs Ls Layout Top Moves
                                 (if (= Kept R) RMoves [[Move R Kept] | RMoves])))
  B Env [[var X] | Xs] [S | Ls] Layout Top Moves RMoves
  -> (loop-args B Env Xs Ls Layout Top Moves RMoves)
      where (= (shen-jit.lower.slot X Env) S)
  B Env [X | Xs] [S | Ls] Layout Top Moves RMoves
  -> (do (shen-jit.lower.value B Env X Top (+ Top 1))
         (loop-args B Env Xs Ls Layout (+ Top 1) [[S Top] | Moves] RMoves))
      where (reads? Env Xs S)
  B Env [X | Xs] [S | Ls] Layout Top Moves RMoves
  -> (do (shen-jit.lower.value B Env X S Top)
         (loop-args B Env Xs Ls Layout Top Moves RMoves)))

\\ The word registers of the variables that Xs read or write bytes at as the index itself, wherever
\\ they run whatever the tests decide: not in a branch of an if, and or or, nor in a closure.
(define byte-indexed-each
  Env Xs -> (mapcan (/. X (byte-indexed Env X)) Xs))

\\ Whether Op reads or writes bytes, its arguments the bytes, the index and for a store the value.
(define byte-access?
  Op -> (element? Op [shen-jit.u8 shen-jit.u16 shen-jit.u32 shen-jit.s32 shen-jit.s64 shen-jit.f64
                      shen-jit.u8! shen-jit.u16! shen-jit.u32! shen-jit.s32! shen-jit.s64! shen-jit.f64!]))

(define byte-indexed
  Env [prim Op [M [var P] | Rest]] -> (append (word-of Env P) (byte-indexed-each Env [M | Rest]))
      where (byte-access? Op)
  Env [prim _ Args] -> (byte-indexed-each Env Args)
  Env [call _ Args] -> (byte-indexed-each Env Args)
  Env [let X V Body] -> (append (byte-indexed Env V) (byte-indexed [[X | none] | Env] Body))
  Env [do X Y] -> (append (byte-indexed Env X) (byte-indexed Env Y))
  Env [if C _ _] -> (byte-indexed Env C)
  Env [and X _] -> (byte-indexed Env X)
  Env [or X _] -> (byte-indexed Env X)
  _ _ -> [])

\\ Env for computing X, an argument of a loop's own call, into its parameter's word register W:
\\ with the fact stepping when X is a variable plus a constant, through the lets of inlining, and the
\\ test at the loop's head finds W below a fixnum (headed), so that word-op-of leaves that sum
\\ unchecked. X has no other sum for the fact to reach.
(define step-env
  Env word X W -> [[[stepping] | true] | Env] where (and (cons? (assoc [headed W] Env)) (step-shape? X))
  Env _ _ _ -> Env)

(define step-shape?
  [let inlining _ X] -> (step-shape? X)
  [let _ [var _] X] -> (step-shape? X)
  [prim + [[var _] [const _]]] -> true
  [prim + [[const _] [var _]]] -> true
  _ -> false)

(define stepping?
  Env -> (cons? (assoc [stepping] Env)))

\\ The word registers in Layout, a loop's, of the parameters that the test at the head of its Body,
\\ which runs before anything else of it, finds below a fixnum, either way.
(define head-tested
  Env [let inlining _ Body] Layout -> (head-tested Env Body Layout)
  Env [if C _ _] Layout -> (mapcan (/. Truth (let W (shen-jit.lower.below Env C Truth)
                                               (if (element? [word W] Layout) [W] [])))
                                   [true false])
  _ _ _ -> [])

\\ Whether X has some [var V] with V bound to register Kind R, among the variables vars-of
\\ finds, bound ones included, stopping at the first.
(define reads-register?
  Env [var V] KR -> (let Binding (assoc V Env)
                      (and (cons? Binding) (= (tl Binding) KR)))
  _ [const _] _ -> false
  Env [X | Xs] KR -> (or (reads-register? Env X KR) (reads-register-each? Env Xs KR))
  _ _ _ -> false)

(define reads-register-each?
  Env [X | Xs] KR -> (or (reads-register? Env X KR) (reads-register-each? Env Xs KR))
  _ _ _ -> false)

\\ X computed into register R: its last instruction writes R, when it is arithmetic, or it is
\\ moved there. Its operands are read before R is written.
(define into
  B Env float [prim Op [X Y]] R Top
  -> (released B (freeze (float-arithmetic-to B Env Op X Y Top R)))
      where (and (element? Op [+ - * /]) (float-kind? Env [prim Op [X Y]]))
  B Env word [prim Op [X Y]] R Top
  -> (released B (freeze (word-arithmetic-to B Env Op X Y Top R)))
      where (and (element? Op [+ - * shen-jit.bit-and shen-jit.bit-or shen-jit.bit-xor])
                 (word-kind? Env X) (word-kind? Env Y))
  B Env Kind [let inlining [const F] Body] R Top
  -> (mark B F (freeze (into B Env Kind Body R Top)))
  B Env Kind [let G [freeze E] Body] R Top -> (into B Env Kind (thaw-in G E Body) R Top)
      where (inline-thaw? G E Body)
  B Env Kind [let G [freeze E] Body] R Top -> (frozen-value B Env G E Body Kind R Top)
      where (> (thaws G Body true) 0)
  \\ A let whose body is an if whose else does not read X: X is dead there (into-if), when the let
  \\ took X's register. A register X shares, as a let of a variable or of an inlined call that gives
  \\ its argument binds it, still holds what that variable holds.
  B Env Kind [let X V [if C Then Else]] R Top
  -> (released B (freeze (let Counts [(<-address B 12) (<-address B 14)]
                              Within (bound-to B Env X V Top)
                           (into-if B Within Kind C Then Else R Top (if (took? Counts Within X) X none)))))
      where (and (unboxed? B Env V) (not (var-occurs? X Else))
                 (branch-of? Env Kind Then) (branch-of? Env Kind Else))
  B Env Kind [let X V Body] R Top
  -> (released B (freeze (into B (bound-to B Env X V Top)
                                                             Kind Body R Top)))
      where (unboxed? B Env V)
  B Env Kind [if C X Y] R Top -> (into-if B Env Kind C X Y R Top none)
      where (and (branch-of? Env Kind X) (branch-of? Env Kind Y))
  B Env Kind [let X [var Y] Body] R Top
  -> (into B [[X | (shen-jit.lower.slot Y Env)] | Env] Kind Body R Top)
      where (number? (shen-jit.lower.slot Y Env))
  B Env bits [prim shen-jit.word-op [[const Op] X Y]] R Top
  -> (released B (freeze (word-op-to B Env Op X Y Top R)))
      where (= bits (word-op-kind Env Op X Y))
  B Env Kind X R Top
  -> (released B (freeze (let T (register-of B Kind Env X Top)
                           (if (= T R) skip (emit B [(move-op Kind) R T]))))))

\\ An if into R: each branch's value to R, with the registers the test took and each branch takes
\\ given back after it, so that the if holds none of its own. Dead, a let's variable that the if is the
\\ body of and that the else does not read: when it has the last register of its kind taken, the
\\ else takes that back too, knowing nothing of what it held, so that a chain of alternatives, each
\\ tried when the one before gave nothing, holds one register and not one each.
(define into-if
  B Env Kind C X Y R Top Dead
  -> (let Else (new-label B)
          End (new-label B)
          Tested (released B (freeze (test B Env C Else Top)))
          Then (released B (freeze (branch-into B Kind Env X R Top)))
          Jump (emit B [jump End])
          Label (emit B [label Else])
          Freed (if (= Dead none) [] (last-register B Env Dead))
          EnvY (if (and (cons? Freed) (= (hd Freed) 14)) (forget Env (hd (tl Freed))) Env)
          Other (released B (freeze (do (if (cons? Freed) (address-> B (hd Freed) (hd (tl Freed))) skip)
                                        (branch-into B Kind EnvY Y R Top))))
       (emit B [label End])))

\\ [Field R] when X is in register R, the last of its kind taken: field 14 counts the word registers,
\\ which hold bits too, and field 12 the float registers. Else [].
(define last-register
  B Env X -> (let Binding (assoc X Env)
               (if (and (cons? Binding) (cons? (tl Binding)) (cons? (tl (tl Binding))))
                   (let Kind (hd (tl Binding))
                        R (hd (tl (tl Binding)))
                        Field (cases (element? Kind [word bits]) 14 (= Kind float) 12 true none)
                     (if (and (number? Field) (= R (- (<-address B Field) 1))) [Field R] []))
                   [])))

\\ Whether X's register was taken after Counts, the counts of float and word registers then.
(define took?
  [Floats Words] Env X
  -> (let Binding (assoc X Env)
       (and (cons? Binding) (cons? (tl Binding)) (cons? (tl (tl Binding)))
            (>= (hd (tl (tl Binding))) (if (= float (hd (tl Binding))) Floats Words)))))

\\ Env without what tests found of word register R.
(define forget
  [] _ -> []
  [[[below R] | _] | Env] R -> (forget Env R)
  [[[past R] | _] | Env] R -> (forget Env R)
  [[[floor R] | _] | Env] R -> (forget Env R)
  [E | Env] R -> [E | (forget Env R)])

\\ ---------------------------------------------------------------------------
\\ Inline forms of code in registers. A typed function that keeps its values in registers is
\\ inlined into a caller that does too, though larger than inlining otherwise allows, and one that
\\ is a loop becomes a loop of the caller's: inline-form and call (inline.shen) come here for them.

\\ The inline form of F, whose Code is made: a small body, marked contained when that code calls
\\ nothing but on its way to a raise; else, when Code keeps values in registers, which it does only
\\ when it calls nothing but on its way out, a body of up to 800 nodes, marked typed when it calls
\\ nothing but, in tail position, what was made before it (calls-only-made?), or calling when it
\\ calls anything else (inline-at), which only a definition that keeps values in registers too
\\ inlines: a loop over such a function, as over the force between two bodies, then keeps its own
\\ values in registers round it. A body that calls F, which such code does only in tail position, as
\\ its loop, is marked loop, with where each parameter goes (param-kinds), and such a definition
\\ inlines it as a loop of its own.
(define inline-of
  F Params Body Sealed Code Kinds
  -> (let Inline (inline-form F Params Body (cons? Sealed))
       (cond ((cons? Inline)
              (if (calls-only-to-raise? (instructions Code)) (append Inline [contained]) Inline))
             ((or (not (value *typed*)) (not (computes? (instructions Code)))
                  (> (size Body) 800))
              Inline)
             ((inlinable? F Body false)
              [Params Body (if (or (calls-only-made? (instructions Code)) (calls-only-to-raise? (instructions Code))) typed calling)])
             \\ inlinable? with a name no body has, as Body calls F
             ((and (inlinable? shen-jit.lower.loop Body false)
                   (loops-in? (instructions Code))
                   (not (or (element? let Params) (element? lambda Params))))
              [Params Body loop Kinds])
             (true []))))

(define instructions
  [code _ _ _ _ Is | _] -> Is)

(define loops-in?
  [] -> false
  [[loop | _] | _] -> true
  [_ | Is] -> (loops-in? Is))

(define loop-form?
  [_ _ loop _] -> true
  _ -> false)

\\ A loop inlined: the arguments go to fresh variables and the parameters to those, as for any
\\ body, and the body, normalised in its own scope with its calls of F left as calls, goes under
\\ [let shen-jit.lower.loop [const Info] Body], which the emitter makes a loop of the caller's
\\ (inlined-loop). Info is [F Kinds Result Params Kept]: where each parameter goes, as in F's own
\\ code; what the loop gives, float, word or slot; and, for each parameter, whether F's calls of
\\ itself pass it on as it is. A number argument stays an argument, as the loop changes it. A
\\ parameter that the loop passes on as it is, given true or false here, is that constant in the
\\ body before it is normalised, so that a test of it goes, in this loop and in loops inlined into
\\ it, rather than reading it each round.
(define inline-loop
  F [Params Body loop Kinds] Args
  -> (let N (length Params)
          Normal (inlined-norm F Params (fix-kl F N (fixed-flags F N Params Args 1 Body) Body))
          Fresh (map (/. P (shen-jit.lower.fresh arg)) Params)
          Result (result-kind (exits F (kinds-env Params Kinds) Normal))
          Info [F Kinds Result Params (kept F Params Normal)]
       (lets Fresh Args
                            (lets Params (map (/. X [var X]) Fresh)
                                                 [let shen-jit.lower.loop [const Info] Normal]))))

\\ Each parameter that every call of F with N arguments in Body passes on as it is, given true or
\\ false in Args, as [I P C]: its position, its name and the constant.
(define fixed-flags
  _ _ [] _ _ _ -> []
  F N [P | Ps] [[const C] | As] I Body -> [[I P C] | (fixed-flags F N Ps As (+ I 1) Body)]
      where (and (boolean? C) (kl-passed? F N I P Body))
  F N [_ | Ps] [_ | As] I Body -> (fixed-flags F N Ps As (+ I 1) Body)
  _ _ _ _ _ _ -> [])

\\ Whether nothing in the KLambda X binds P and every call of F with N arguments passes P as its
\\ I-th.
(define kl-passed?
  _ _ _ P [let P _ _] -> false
  _ _ _ P [lambda P _] -> false
  F N I P [F | Args] -> (and (= (nth I Args) P) (kl-passed-each? F N I P Args)) where (= (length Args) N)
  F N I P [X | Xs] -> (kl-passed-each? F N I P [X | Xs])
  _ _ _ _ _ -> true)

(define kl-passed-each?
  F N I P [X | Xs] -> (and (kl-passed? F N I P X) (kl-passed-each? F N I P Xs))
  _ _ _ _ _ -> true)

\\ The KLambda X with each parameter of Fixed its constant, but where F's calls of itself pass
\\ it on.
(define fix-kl
  _ _ [] X -> X
  F N Fixed [F | Args] -> [F | (fix-args F N Fixed Args 1)] where (= (length Args) N)
  _ _ Fixed P -> (hd (tl (tl (flag-entry P Fixed)))) where (and (symbol? P) (cons? (flag-entry P Fixed)))
  F N Fixed [X | Xs] -> (map (/. Y (fix-kl F N Fixed Y)) [X | Xs])
  _ _ _ X -> X)

(define fix-args
  _ _ _ [] _ -> []
  F N Fixed [A | As] I -> (let E (flag-entry A Fixed)
                            [(if (and (cons? E) (= (hd E) I)) A (fix-kl F N Fixed A))
                             | (fix-args F N Fixed As (+ I 1))]))

(define flag-entry
  _ [] -> []
  P [[I P C] | _] -> [I P C]
  P [_ | Fixed] -> (flag-entry P Fixed))

(define kinds-env
  [] _ -> []
  [P | Ps] [K | Ks] -> [[P K 0] | (kinds-env Ps Ks)] where (element? K [float word bits])
  [P | Ps] [_ | Ks] -> [[P | 0] | (kinds-env Ps Ks)])

\\ The kinds X gives in tail position; a call of F, which goes back to the loop's head, gives none,
\\ and nor does shen.f-error, which raises.
(define exits
  F Env [if _ X Y] -> (union (exits F Env X) (exits F Env Y))
  F Env [let inlining _ X] -> (exits F Env X)
  _ _ [let shen-jit.lower.loop [const Info] _] -> [(loop-result Info)]
  F Env [let G [freeze E] X] -> (union (exits F Env E)
                                       (exits F [[G frozen] | Env] X))
  _ Env [apply [var G]] -> [] where (in-kind? frozen G Env)
  F Env [let X V Body] -> (exits F [[X | (kind-of Env V)] | Env] Body)
  F Env [do _ Y] -> (exits F Env Y)
  F _ [call F _] -> []
  _ _ [call shen.f-error _] -> []
  _ Env X -> [(let K (kind Env X) (if (element? K [float word bits]) K slot))])

(define result-kind
  [K] -> K where (element? K [float word bits])
  _ -> slot)

(define loop-result
  [_ _ Result | _] -> Result)

\\ For each parameter, whether every call of F in X passes it on as it is: [var P] in its place,
\\ with P bound nowhere in X.
(define kept
  F Params X -> (kept-each Params 1 (self-calls F (length Params) X)
                                          (binders X)))

(define kept-each
  [] _ _ _ -> []
  [P | Ps] N Calls Bound -> [(and (not (element? P Bound)) (passed? [var P] N Calls))
                             | (kept-each Ps (+ N 1) Calls Bound)])

(define passed?
  _ _ [] -> true
  X N [Args | Calls] -> (and (= (nth N Args) X) (passed? X N Calls)))

\\ The arguments of each call of F with N of them in X.
(define self-calls
  F N [call F Args] -> [Args | (self-calls-each F N Args)] where (= (length Args) N)
  _ _ [const _] -> []
  F N [X | Xs] -> (self-calls-each F N [X | Xs])
  _ _ _ -> [])

(define self-calls-each
  F N [X | Xs] -> (append (self-calls F N X) (self-calls-each F N Xs))
  _ _ _ -> [])

\\ ---------------------------------------------------------------------------
\\ Exits of inlined loops, and what a test tells of a fixnum in a register, which emission's if
\\ (emit.shen) passes down each branch.

\\ X at an exit of an inlined loop: its value goes where the loop gives it, then on past the loop.
\\ shen.f-error, which the kernel calls where a partial function's clauses end, raises: it stays
\\ the tail call it is in the loop's own code, so that a loop with such an end keeps its registers.
(define shen-jit.lower.exit
  B Env [call shen.f-error Args] _ _ _ Top -> (expr B Env [call shen.f-error Args] tail Top)
  B Env X slot D End Top -> (do (shen-jit.lower.value B Env X D Top) (emit B [jump End]))
  B Env X effect _ End Top -> (do (if (simple? [X]) skip (shen-jit.lower.effect B Env X Top))
                                  (emit B [jump End]))
  B Env X Kind R End Top -> (do (into B Env Kind X R Top) (emit B [jump End])))

\\ Env with what C being Truth tells of a fixnum in a register W, [[below W] | true] when it is
\\ less than another fixnum, so that one more is a fixnum too: P in (< P E) and (> E P) when true,
\\ and in (>= P E) and (<= E P) when false; and its floor. C is seen through the lets of inlined
\\ calls, whose variables share their registers when bound to variables. Only code with registers
\\ asks.
(define bounded
  B Env C Truth -> (let W (if (registers? B) (shen-jit.lower.below Env C Truth) none)
                        Below (if (number? W) [[[below W] | true] | Env] Env)
                     (if (registers? B) (floored Below C Truth) Below)))

\\ Env with [[floor W] | Low] where C being Truth finds the fixnum in word register W at or above
\\ some fixnum, so that W less a constant K that is not negative is a fixnum too where Low less K
\\ is one: at or above a constant E, in (>= P E) and (<= E P) when true and (< P E) and (> E P)
\\ when false, Low is E, and above it, in (> P E) and (< E P) when true and (<= P E) and (>= E P)
\\ when false, E + 1; above another fixnum, exact (exact?), Low is above, for K of 0 or 1.
(define floored
  Env C Truth -> (let Found (lowest Env C Truth)
                   (if (cons? Found) [[[floor (hd Found)] | (second Found)] | Env] Env)))

(define lowest
  Env C Truth -> (let T (tested Env C) (lowest-in (hd T) (tl T) Truth)))

(define lowest-in
  Env [prim Op [P E]] Truth -> (lowest-of Env P E 1)
      where (or (and Truth (= Op >)) (and (not Truth) (= Op <=)))
  Env [prim Op [E P]] Truth -> (lowest-of Env P E 1)
      where (or (and Truth (= Op <)) (and (not Truth) (= Op >=)))
  Env [prim Op [P E]] Truth -> (lowest-of Env P E 0)
      where (or (and Truth (= Op >=)) (and (not Truth) (= Op <)))
  Env [prim Op [E P]] Truth -> (lowest-of Env P E 0)
      where (or (and Truth (= Op <=)) (and (not Truth) (= Op >)))
  \\ P less C below a natural E as unsigned words, as in a narrowed round, finds P at or above C.
  Env [prim shen-jit.word-op [[const wu<] [prim shen-jit.word-op [[const wof] P [const _]]]
                                          [prim shen-jit.word-op [[const wof] E [const _]]]]] true
  -> (lowest-of Env P [const 0] 0) where (known? natural Env E)
  Env [prim shen-jit.word-op [[const wu<] [prim shen-jit.word-op [[const w-] [prim shen-jit.word-op [[const wof] P [const _]]]
                                                                             [prim shen-jit.word-op [[const wof] [const C] [const _]]]]]
                                          [prim shen-jit.word-op [[const wof] E [const _]]]]] true
  -> (lowest-of Env P [const C] 0) where (known? natural Env E)
  _ _ _ -> [])

(define lowest-of
  Env [var P] [const E] D -> (let Ws (word-of Env P)
                               (if (and (cons? Ws) (integer? E) (shen-jit.fixnum? E) (or (= D 0) (< E 2305843009213693951)))
                                   [(hd Ws) (+ E D)]
                                   []))
  Env [var P] E 1 -> (let Ws (word-of Env P)
                       (if (and (cons? Ws) (word-kind? Env E) (exact? Env E)) [(hd Ws) above] []))
  _ _ _ _ -> [])

\\ Whether X, a variable in a word register, less K is a fixnum, by its floor (floored).
(define floor-step?
  Env [var X] K -> (let Ws (word-of Env X)
                        Floor (if (cons? Ws) (assoc [floor (hd Ws)] Env) [])
                     (and (cons? Floor) (integer? K) (>= K 0) (floor-allows? (tl Floor) K)))
  _ _ _ -> false)

\\ Low less K is a fixnum where Low is at least the least fixnum plus K, which is one for K not negative.
\\ The least fixnum is written as a difference: as a literal, a host other than Shen/Scheme reads a float.
(define floor-allows?
  above K -> (<= K 1)
  Low K -> (and (shen-jit.fixnum? K) (>= Low (+ (- -2305843009213693951 1) K))))

\\ The word register that C being Truth leaves unknown and C being the other finds below a fixnum,
\\ when it may be past the greatest one, as a parameter stepped unchecked may be (word-op-of); else
\\ none. Where C is Truth it is checked (past-checked), as fix+ checks a sum, and raises "integer
\\ overflow" if it is past.
(define past-unbounded
  B Env C Truth -> (let W (if (registers? B) (shen-jit.lower.below Env C (not Truth)) none)
                     (if (and (number? W) (cons? (assoc [past W] Env))) W none)))

(define past-checked
  B Env C Truth -> (let W (past-unbounded B Env C Truth)
                     (if (number? W) (emit B [fix+ W W [const (constant B 0)]]) skip)))

(define shen-jit.lower.below
  Env C Truth -> (let T (tested Env C) (below-in (hd T) (tl T) Truth)))

\\ C past the lets of inlined calls, [Env | C], Env with what each let's variable is: the register
\\ of the variable it is bound to, or a kind of its own where it is exact (exact?).
(define tested
  Env [let inlining _ C] -> (tested Env C)
  Env [let X [var Y] C] -> (let Binding (assoc Y Env)
                             (tested [[X | (if (cons? Binding) (tl Binding) none)] | Env] C))
  Env [let X V C] -> (let Kind (kind-of Env V)
                       (tested [[X | (if (and (cons? Kind) (exact? Env V)) [(hd Kind) none] none)] | Env] C))
  Env C -> [Env | C])

(define below-in
  Env [prim Op [P E]] Truth -> (below-of Env P E)
      where (or (and Truth (= Op <)) (and (not Truth) (= Op >=)))
  Env [prim Op [E P]] Truth -> (below-of Env P E)
      where (or (and Truth (= Op >)) (and (not Truth) (= Op <=)))
  \\ Below as unsigned words, where E is not negative (natural), as a narrowed loop's limit is not.
  Env [prim shen-jit.word-op [[const wu<] [prim shen-jit.word-op [[const wof] P [const _]]]
                                          [prim shen-jit.word-op [[const wof] E [const _]]]]] true
  -> (below-of Env P E) where (known? natural Env E)
  _ _ _ -> none)

(define below-of
  Env [var P] E -> (let Ws (word-of Env P)
                     (if (and (cons? Ws) (word-kind? Env E) (exact? Env E)) (hd Ws) none))
  _ _ _ -> none)

(define second
  [_ X | _] -> X
  _ -> none)

\\ Facts that each parameter in a word register of its own may hold a sum past the greatest fixnum:
\\ one not kept, which starts with such a sum (Starts, for an inlined loop), which the body binds
\\ again (Bound), so that an own call's P may be another, or which some own call, given by its
\\ arguments, passes a value that may be one (step-exact?).
(define stepped
  [P | Ps] [Place | Layout] [Keep | Kept] Starts Calls Bound I
  -> (let Rest (stepped Ps Layout Kept (if (cons? Starts) (tl Starts) []) Calls Bound (+ I 1))
       (if (and (cons? Place) (= word (hd Place)) (not Keep)
                (or (and (cons? Starts) (hd Starts)) (element? P Bound) (not (steps-exact? P I Calls))))
           [[[past (hd (tl Place))] | true] | Rest]
           Rest))
  _ _ _ _ _ _ _ -> [])

(define steps-exact?
  _ _ [] -> true
  P I [Args | Calls] -> (and (step-exact? P (nth I Args)) (steps-exact? P I Calls)))

\\ Whether an own call's argument for P is no sum left unchecked: P as it is, a constant, a call's
\\ result or a checked primitive's (exact?), through the lets of inlined calls.
(define step-exact?
  P [var P] -> true
  _ [const _] -> true
  _ [call _ _] -> true
  _ [prim Op _] -> (not (element? Op [+ shen-jit.bit-and shen-jit.bit-or shen-jit.bit-xor shen-jit.shift-left
                                      shen-jit.shift-right]))
  _ [let shen-jit.lower.loop _ _] -> false
  P [let P _ Body] -> (step-exact? [] Body)
  P [let _ _ Body] -> (step-exact? P Body)
  P [do _ Y] -> (step-exact? P Y)
  P [if _ X Y] -> (and (step-exact? P X) (step-exact? P Y))
  _ _ -> false)

\\ A let's X bound to V, as [Env | Top] for its body: in a register (bound-to), in the slot of the
\\ variable V is, or in a new slot, Top, whose value V is.
(define let-bound
  B Env X V Top -> [(bound-to B Env X V Top) | Top] where (unboxed? B Env V)
  B Env X [var Y] Top -> [[[X | (shen-jit.lower.slot Y Env)] | Env] | Top]
      where (number? (shen-jit.lower.slot Y Env))
  B Env X V Top -> (do (shen-jit.lower.value B Env V Top (+ Top 1)) [[[X | Top] | Env] | (+ Top 1)]))

\\ Env with X bound to V's value in a register, and, for a fixnum that may be past the greatest,
\\ as an unchecked sum may be, that fact.
(define bound-to
  B Env X V Top -> (let Unboxed (unbox B Env V Top)
                     (if (or (not (= word (hd Unboxed))) (exact? Env V))
                         [[X | Unboxed] | Env]
                         [[[past (second Unboxed)] | true] [X | Unboxed] | Env])))

\\ Whether X's value is a fixnum when it is one, not a sum left unchecked: a constant, a call's
\\ result, a variable in a slot or in a word register with no fact that it may be past the
\\ greatest fixnum, or a primitive's. A checked one's value is a fixnum whatever it read, as such a
\\ sum is below 2^62, so that nothing computed from it passes 64 bits unseen; + is checked unless
\\ word-op-of finds it a step, and a bit operation or a shift passes on what it reads. Under an if
\\ within X, whose test may find a variable below another and make a + a step, no + is checked.
(define exact?
  Env X -> (exact-in? Env X false))

(define exact-in?
  _ [const _] _ -> true
  Env [var X] _ -> (exact-binding? Env (assoc X Env))
  _ [call _ _] _ -> true
  Env [prim + [X Y]] Branch -> (and (not Branch) (= fix+ (word-op-of Env + X Y)))
  Env [prim Op Args] Branch -> (exact-each? Env Args Branch)
      where (element? Op [shen-jit.bit-and shen-jit.bit-or shen-jit.bit-xor shen-jit.shift-left
                          shen-jit.shift-right])
  _ [prim _ _] _ -> true
  Env [do _ Y] Branch -> (exact-in? Env Y Branch)
  Env [if _ X Y] _ -> (and (exact-in? Env X true) (exact-in? Env Y true))
  _ [let shen-jit.lower.loop _ _] _ -> false
  Env [let G [freeze E] Body] Branch -> (and (exact-in? Env E Branch) (exact-in? [[G frozen] | Env] Body Branch))
  Env [apply [var G]] _ -> true where (in-kind? frozen G Env)
  Env [let X V Body] Branch
  -> (let Binding (assoc (alias-of V) Env)
       (exact-in? [[X | (if (cons? Binding)
                            (tl Binding)
                            (if (exact-in? Env V Branch) [word none] none))]
                   | Env]
                  Body Branch))
  _ _ _ -> false)

\\ The variable a let's value is, through the lets inlining leaves, which the let's variable then
\\ shares, as let-bound binds it; else [].
(define alias-of
  [var Y] -> Y
  [let inlining _ E] -> (alias-of E)
  [do _ E] -> (alias-of E)
  _ -> [])

(define exact-binding?
  Env [_ word W] -> (not (cons? (assoc [past W] Env)))
  _ [_ | none] -> false
  _ [_ | _] -> true
  _ _ -> false)

(define exact-each?
  _ [] _ -> true
  Env [X | Xs] Branch -> (and (exact-in? Env X Branch) (exact-each? Env Xs Branch))))
