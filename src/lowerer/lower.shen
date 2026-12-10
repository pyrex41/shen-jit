\\ shen-jit KLambda lowerer.
\\
\\ Turns KLambda into the symbolic code objects defined in docs/bytecode.md:
\\
\\   (code Name Arity FrameSize Constants Instructions Codes [Inline])
\\
\\ Two passes. Normalization validates the form, resolves each symbol to a
\\ lexical variable or a constant, and removes sugar (cond, type, thaw, the
\\ trap-error handler shapes, curried dynamic calls). Emission tracks tail
\\ positions, converts closures, assigns slots and call windows, and emits
\\ instructions.
\\
\\ The lowerer is these files, which the Makefile lists as LOWERER and src/lowerer/tokl.shen
\\ compiles together:
\\
\\   lower.shen       entry points, and what comes before normalization
\\   inline.shen      inlining
\\   normalise.shen   the fixed names, and normalization
\\   builders.shen    builders, each accumulating a code object
\\   emit.shen        emission
\\   registers.shen   floats and fixnums in registers in typed code, and loops inlined into loops
\\
\\ Each is the namespace shen-jit.lower; src/lowerer/README.md says what that asks of its code.
\\
\\ Entry points; Sealed is the list of names defined in the stage 0 input:
\\
\\   (shen-jit.lower.defun [defun F Params Body] Sealed) -> [defun F Code]
\\   (shen-jit.lower.expression X Sealed) -> Code, of arity 0
\\   (shen-jit.lower.toplevel X Sealed) -> whichever of the two X needs
\\
\\ Errors in the input raise "shen-jit lowerer: ..." with the culprit.

(shen.x.namespace shen-jit.lower
  (use shen-jit)
  (externals [call const prim var])

(define toplevel
  [defun | Rest] Sealed -> (shen-jit.lower.defun [defun | Rest] Sealed)
  X Sealed -> (expression X Sealed))

\\ A definition the typechecker annotated comes with its body marked (shen-jit.annotated Body),
\\ by the port's shen-jit.compiled-kl: only there do its type forms say anything, and a
\\ (type X T) written in untyped code is only erased. Nothing at stage 0 is annotated.
(define shen-jit.lower.defun
  [defun F Params [shen-jit.annotated Typed]] Sealed -> (defun-of F Params Typed Sealed (empty? Sealed))
  [defun F Params Typed] Sealed -> (defun-of F Params Typed Sealed false)
  X _ -> (shen-jit.lower.fail "malformed defun" X))

(define defun-of
  F Params Typed Sealed Annotated
  -> (do (check-defun F Params Sealed)
         (set *inline-depth* 0)
         (set *cold* false)
         (set *stage0* (cons? Sealed))
         (set *fresh* 0)
         (set *within* [F])
         (let Trusted (set *typed* Annotated)
              Kinds (param-kinds Params Typed Annotated)
              Registers (set *registers* (registers-for? Annotated Typed))
              Body (untyped Params Typed)
              Shared (share Body)
              Code (defun-code F Params (freeze (trmc F Params (norm Params Shared)))
                                              Sealed Kinds)
           [defun F (append Code [(inline-of F Params Body Sealed Code Kinds)])])))

\\ X without its (type E T) forms, which typed code has wherever the kernel's annotator
\\ (shen.x.type-annotations) put them: each is E, so the rest of the lowerer sees the code it
\\ would see without them, and makes the same. Not where type names a variable. Code with
\\ none is not copied.
(define untyped
  Scope X -> (if (shen-jit.lower.occurs? type X) (untyped-h Scope X) X))

(define untyped-h
  Scope [type X _] -> (untyped-h Scope X) where (not (element? type Scope))
  Scope [let X V Body] -> [let X (untyped-h Scope V) (untyped-h [X | Scope] Body)]
  Scope [lambda X Body] -> [lambda X (untyped-h [X | Scope] Body)]
  Scope [X | Xs] -> [(untyped-h Scope X) | (untyped-each Scope Xs)]
  _ X -> X)

\\ The elements of a form, each of them code.
(define untyped-each
  Scope [X | Xs] -> [(untyped-h Scope X) | (untyped-each Scope Xs)]
  _ X -> X)

\\ A body that tests a chain of conditions binding parts of the argument as
\\ it goes, as factorised pattern matching does: the chain becomes nested ifs
\\ whose failures jump to the else branch (a frozen else in tail position is
\\ a label), so that the then branch, inside those bindings, uses them where
\\ it would take the same parts again with hd and tl.
(define share
  [if C X Y] -> (let Spine (spine C [])
                     Then (if (or (empty? Spine) (captures? Spine X))
                              X
                              (reuse X Spine []))
                  (if (= Then X)
                      [if C (share X) (share Y)]
                      (let G (shen-jit.lower.fresh else)
                        [let G [freeze (share Y)]
                             (unchain C (share Then) G)])))
  [let X V Body] -> [let X V (share Body)]
  [do X Y] -> [do X (share Y)]
  X -> X)

\\ The variables bound along the chain, each with what it holds in terms of
\\ the variables outside it; none if a name is bound twice.
(define spine
  [and _ S] Bs -> (spine S Bs)
  [let X E S] Bs -> (if (or (not (symbol? X)) (shen-jit.lower.occurs? X Bs))
                        []
                        (spine S [[X | (canon E Bs)] | Bs]))
  _ Bs -> Bs)

\\ Whether X names a variable the chain binds, which X, once inside those
\\ bindings, would then mean instead of what it meant outside.
(define captures?
  [[V | _] | Bs] X -> (or (shen-jit.lower.occurs? V X) (captures? Bs X))
  _ _ -> false)

(define canon
  [Op A] Bs -> [Op (canon A Bs)] where (element? Op [hd tl])
  X Bs -> (let B (assoc X Bs) (if (cons? B) (tl B) X)) where (symbol? X)
  X _ -> X)

(define shen-jit.lower.occurs?
  X X -> true
  X [Y | Ys] -> (or (shen-jit.lower.occurs? X Y) (shen-jit.lower.occurs? X Ys))
  _ _ -> false)

\\ X with each hd or tl that the chain bound replaced by its variable. Ls are
\\ X's own lets on the way; one that binds a name the chain uses ends it.
(define reuse
  [Op A] Bs Ls -> (let V (bound (canon [Op A] (append Ls Bs)) Bs)
                    (if (symbol? V) V [Op (reuse A Bs Ls)]))
      where (element? Op [hd tl])
  [let X E Body] Bs Ls
  -> (let E2 (reuse E Bs Ls)
       (if (or (shen-jit.lower.occurs? X Bs) (shen-jit.lower.occurs? X Ls))
           [let X E2 Body]
           [let X E2 (reuse Body Bs [[X | (canon E2 (append Ls Bs))] | Ls])]))
  [lambda X Body] Bs Ls -> [lambda X Body] where (or (shen-jit.lower.occurs? X Bs) (shen-jit.lower.occurs? X Ls))
  [X | Xs] Bs Ls -> (map (/. Y (reuse Y Bs Ls)) [X | Xs])
  X _ _ -> X)

(define bound
  C [[X | C] | _] -> X
  C [_ | Bs] -> (bound C Bs)
  _ _ -> [])

(define unchain
  [and T S] Then G -> [if T (unchain S Then G) [thaw G]]
  [let X E S] Then G -> [let X E (unchain S Then G)]
  T Then G -> [if T Then [thaw G]])

(define expression
  X Sealed -> (do (set *inline-depth* 0)
                  (set *cold* false)
                  (set *stage0* (cons? Sealed))
                  (set *fresh* 0)
                  (set *typed* false)
                  (set *registers* false)
                  (set *within* [])
                  (shen-jit.lower.code eval-kl [] (norm [] (untyped [] X)) Sealed)))

\\ A variable of the lowerer's own, fresh within the definition being lowered.
\\ The count restarts with each definition, so the same few names come back:
\\ gensym would intern a new symbol every time.
(define shen-jit.lower.fresh
  Prefix -> (let N (+ (value *fresh*) 1)
                 Count (set *fresh* N)
              (concat Prefix N)))

\\ Tail-recursion modulo cons: a self-recursive function whose tail position
\\ constructs (cons H (F Args...)) peels the first cons cell (so empty/base
\\ cases allocate nothing and total allocations stay exact) and runs the rest
\\ in a local inlined loop that patches each cell's tail with shen-jit.set-tl.
(define trmc
  F Params Body
  -> (if (and (cons? Params)
              (= (trmc-count F (length Params) Body) 1)
              (trmc-leaf? F (length Params) Body))
         (trmc-first F Params (length Params) Body Body)
         Body))

(define trmc-leaf?
  F N [if C X Y] -> (and (trmc-pure? C) (trmc-leaf? F N X) (trmc-leaf? F N Y))
  F N [let _ V Body] -> (and (trmc-pure? V) (trmc-leaf? F N Body))
  F N [do X Y] -> (and (trmc-pure? X) (trmc-leaf? F N Y))
  F N [prim cons [H [call F Args]]] -> (and (= (length Args) N) (trmc-pure? H) (trmc-pure-list? Args))
  F N [call F Args] -> (and (= (length Args) N) (trmc-pure-list? Args))
  _ _ E -> (trmc-pure? E))

(define trmc-pure?
  [const _] -> true
  [var _] -> true
  [prim _ Args] -> (trmc-pure-list? Args)
  [if C X Y] -> (and (trmc-pure? C) (trmc-pure? X) (trmc-pure? Y))
  [and X Y] -> (and (trmc-pure? X) (trmc-pure? Y))
  [or X Y] -> (and (trmc-pure? X) (trmc-pure? Y))
  [let _ V Body] -> (and (trmc-pure? V) (trmc-pure? Body))
  [do X Y] -> (and (trmc-pure? X) (trmc-pure? Y))
  _ -> false)

(define trmc-pure-list?
  [] -> true
  [X | Xs] -> (and (trmc-pure? X) (trmc-pure-list? Xs)))

(define trmc-count
  F N [if _ X Y] -> (+ (trmc-count F N X) (trmc-count F N Y))
  F N [let _ _ Body] -> (trmc-count F N Body)
  F N [do _ Y] -> (trmc-count F N Y)
  F N [prim cons [_ [call F Args]]] -> (if (= (length Args) N) 1 0)
  _ _ _ -> 0)

(define trmc-first
  F Params N Full [if C X Y]
  -> [if C (trmc-first F Params N Full X) (trmc-first F Params N Full Y)]
  F Params N Full [let X V Body]
  -> [let X V (trmc-first F Params N Full Body)]
  F Params N Full [do X Y]
  -> [do X (trmc-first F Params N Full Y)]
  F Params N Full [prim cons [H [call F Args]]]
  -> (let Head (shen-jit.lower.fresh trmc-head)
          Tail (shen-jit.lower.fresh trmc-tail)
          Loop (shen-jit.lower.fresh trmc-loop)
          LoopParams (append Params [Tail])
          Kinds (map (/. P shen-jit.lower.value) LoopParams)
          Kept (map (/. P false) LoopParams)
       [let Head [prim cons [H [const []]]]
            (trmc-bind Params Args
                       [let Tail [var Head]
                            [let shen-jit.lower.loop
                                 [const [Loop Kinds [] LoopParams Kept]]
                                 (trmc-rewrite F N Loop Head Tail Full)]])])
      where (= (length Args) N)
  _ _ _ _ E -> E)

(define trmc-bind
  [] [] Body -> Body
  [P | Ps] [A | As] Body -> (let Tmp (shen-jit.lower.fresh trmc-arg)
                              [let Tmp A (trmc-bind-h Ps As [P | []] [Tmp | []] Body)]))

(define trmc-bind-h
  [] [] Ps Tmps Body -> (trmc-rebind (reverse Ps) (reverse Tmps) Body)
  [P | Ps] [A | As] AccP AccT Body -> (let Tmp (shen-jit.lower.fresh trmc-arg)
                                        [let Tmp A (trmc-bind-h Ps As [P | AccP] [Tmp | AccT] Body)]))

(define trmc-rebind
  [] [] Body -> Body
  [P | Ps] [T | Ts] Body -> [let P [var T] (trmc-rebind Ps Ts Body)])

(define trmc-rewrite
  F N Loop Head Tail [if C X Y]
  -> [if C (trmc-rewrite F N Loop Head Tail X) (trmc-rewrite F N Loop Head Tail Y)]
  F N Loop Head Tail [let X V Body]
  -> [let X V (trmc-rewrite F N Loop Head Tail Body)]
  F N Loop Head Tail [do X Y]
  -> [do X (trmc-rewrite F N Loop Head Tail Y)]
  F N Loop _ Tail [prim cons [H [call F Args]]]
  -> (let Cell (shen-jit.lower.fresh trmc-cell)
       [let Cell [prim cons [H [const []]]]
            [do [prim shen-jit.set-tl [[var Tail] [var Cell]]]
                [call Loop (append Args [[var Cell]])]]])
      where (= (length Args) N)
  F N Loop _ Tail [call F Args]
  -> [call Loop (append Args [[var Tail]])]
      where (= (length Args) N)
  _ _ _ Head Tail E
  -> [do [prim shen-jit.set-tl [[var Tail] E]]
         [var Head]]))
