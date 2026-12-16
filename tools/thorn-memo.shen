\\ Experimental only. In a fresh THORN test process after setup.shen, load
\\ this file and run (thorn.memo.enable) before loading the problem unchanged.
\\ Configure a positive or auto capacity before loading to enable caching.
\\ Or use (thorn.memo.enable-with auto true auto) to allow late probes.
\\ Assumes standard THORN helpers, no reentrant queries and the test timeout.
\\ Pure non-Horn searches also cache failures with ordered hypotheses.
\\ A second kb-> disables reuse.
\\ Failure-only variant cache for a bounded unary search with a fixed Horn
\\ database, no rewriting and the test timeout. Reset before each query.
\\ Renumber free variables in first-use order across the entire key. This
\\ distinguishes [X X] from [X Y] without depending on allocation order.
\\ The newest variable is first. Count down from its number to recover
\\ first-use order without copying the prefix on each insertion.
(define thorn.memo.index
  V [V | _] N -> (shen.make-prolog-variable N)
  V [_ | Xs] N -> (thorn.memo.index V Xs (- N 1))
  V [] _ -> (let N (+ 1 (value thorn.memo.last))
                 _ (set thorn.memo.last N)
                 _ (set thorn.memo.vars [V | (value thorn.memo.vars)])
              (shen.make-prolog-variable N)))
\\ Keep a pair when both children already have their canonical identity.
(define thorn.memo.rename
  Term B -> (let X (shen.lazyderef Term B)
              (cond ((cons? X) (thorn.memo.pair X B))
                    ((shen.pvar? X) (thorn.memo.index X (value thorn.memo.vars) (value thorn.memo.last)))
                    (true X))))

\\ Walk list spines directly. Visit the head before the tail to assign
\\ variable numbers in first-use order. A variable can hide a list tail.
(define thorn.memo.pair
  X B -> (let A (shen.lazyderef (hd X) B)
              H (cond ((cons? A) (thorn.memo.pair A B))
                      ((shen.pvar? A) (thorn.memo.index A (value thorn.memo.vars) (value thorn.memo.last)))
                      (true A))
              D (tl X)
              T (cond ((cons? D) (thorn.memo.pair D B))
                      ((shen.pvar? D) (thorn.memo.rename D B))
                      (true D))
            (if (and (shen-jit.same? H (hd X)) (shen-jit.same? T D)) X (cons H T))))

(set thorn.memo.depth-option auto)
(set thorn.memo.late-option auto)
(set thorn.memo.capacity 0)

(define thorn.memo.depth-limit
  Default -> (let N (value thorn.memo.depth-option) (if (= N auto) Default N)))

\\ Each automatic non-Horn wrapper has its own slot. Zero is reserved
\\ for explicit selections and rewriting, which always keep probing.
(set thorn.scan.slots 0)

(define thorn.memo.reset
  -> (do (set thorn.scan.sample (if (and (= auto (value thorn.memo.late-option))
                                     (not (value thorn.*rewrite?*))) 64 0))
         (set thorn.scan.late true)
         (if (> (value thorn.scan.slots) 0)
             (set thorn.scan.budgets (shen-jit.filled-vector (+ 1 (value thorn.scan.slots)) 16)) skip)
         (set thorn.scan.next [])
         (set thorn.memo.reuse false) (set thorn.memo.minimum (value thorn.memo.limit))
         (set thorn.memo.cache (shen.dict 1024)) (set thorn.memo.calls 0) (set thorn.memo.hits 0) (set thorn.memo.saved 0)))
(define thorn.memo.call
  S T H D M R B L K C -> (let F (value thorn.memo.orig) (F S T H D M R B L K C)))

\\ A false return after calling C may be C's failure. Only remember a
\\ failure that never reached C, with the lock open on return.
(define thorn.memo.miss
  S T H D M R B L K C Key ->
    (let Start (inferences)
         Hit (address-> (absvector 1) 0 false)
         A (thorn.memo.call S T H D M R B L K
             (freeze (do (address-> Hit 0 true) (thaw C))))
         _ (if (and (= A false) (not (<-address Hit 0)) (shen.unlocked? L)
                     (< (shen.dict-count (value thorn.memo.cache)) (value thorn.memo.capacity)))
               (shen.dict-> (value thorn.memo.cache) Key (- (inferences) Start)) 0)
      A))
(define thorn.memo.hit
  N -> (do (set thorn.memo.hits (+ 1 (value thorn.memo.hits)))
           (set thorn.memo.saved (+ N (value thorn.memo.saved)))
           (set shen.*infs* (+ N (inferences))) false))
\\ Root hits across equivalent depth limits say nothing about reuse
\\ inside a search. After a cold start, skip the cheapest depth band.
(define thorn.memo.check
  S T H D M R B L K C -> (thorn.memo.call S T H D M R B L K C)
    where (< (- M D) (value thorn.memo.minimum))
  S T H D M R B L K C ->
    (let Calls (set thorn.memo.calls (+ 1 (value thorn.memo.calls)))
         _ (if (and (= Calls 65) (not (value thorn.memo.reuse)))
               (set thorn.memo.minimum (+ (value thorn.memo.limit) (value thorn.memo.step))) skip)
         _ (set thorn.memo.vars [])
         _ (set thorn.memo.last 1)
         Step (value thorn.memo.step)
         Budget (if (= Step 1) (- M D) (shen-jit.quotient (- M D) Step))
         Key [(<-address B 1) Budget (thorn.memo.rename S B) (thorn.memo.rename T B) (thorn.memo.rename H B)]
         Found (shen-jit.dict-find (value thorn.memo.cache) Key)
      (if (element? (shen.lazyderef R B) (value thorn.memo.vars))
          (thorn.memo.call S T H D M R B L K C)
          (if (cons? Found)
              (do (if (> D 0) (set thorn.memo.reuse true) skip) (thorn.memo.hit (tl Found)))
              (thorn.memo.miss S T H D M R B L K C Key)))))

\\ Reuse the old machine code for small calls. For larger budgets only consider a fresh
\\ proof slot independent of the inputs. Replay always takes the old path.
(define thorn.memo.wrap
  [defun F [S T H D M R B L K C] _] ->
    (let Limit (value thorn.memo.limit)
         Args [S T H D M R B L K C]
      (eval-kl [defun F Args
                [if [and [>= [- M D] Limit]
                         [and [shen.unlocked? L]
                              [and [not [value thorn.*show?*]]
                                   [and [not [value thorn.*rewrite?*]]
                                        [and [not [= [value thorn.memo.cache] []]]
                                             [shen.pvar? [shen.lazyderef R B]]]]]]]
                    [thorn.memo.check | Args] [thorn.memo.call | Args]]])))

\\ The direct benchmark supplies pure Horn rules with one unary relation.
\\ Check the database shape before patching any definition.
(define thorn.memo.prepare
  [F] Limit ->
    (if (and (value thorn.*Horn?*) (not (value thorn.*rewrite?*))
             (= -1 (value thorn.*complexity*)) (= (arity F) 10))
        (do (set thorn.memo.orig (shen-jit.function F))
            (set thorn.memo.limit Limit)
            (set thorn.memo.target F))
        (error "unsupported Horn search"))
  _ _ -> (error "expected a single predicate"))

\\ prep-body adds the clause body length to the depth of every child.
\\ With one predicate, every path therefore costs a multiple of the
\\ gcd of the nonempty body lengths. Facts never descend.
(define thorn.memo.gcd
  A 0 -> A
  A B -> (thorn.memo.gcd B (shen-jit.remainder A B)))

(define thorn.memo.stride
  _ 1 _ -> 1
  _ N [] -> (if (= N 0) 1 N)
  F N [[[F | _] <-- | Goals] | Rest] ->
    (thorn.memo.stride F (thorn.memo.gcd N (length Goals)) Rest)
  _ _ _ -> 1)

\\ Direct installation after compilation has no clause evidence.
(set thorn.memo.step 1)

(define thorn.memo.group
  Clauses -> (let Code (thorn.compile-contrapositives Clauses)
                  F (hd (tl Code))
                  _ (if (= [F] (remove thorn.eq (value thorn.*predicates*)))
                        (set thorn.memo.step (thorn.memo.stride F 0 Clauses)) skip)
               Code))

(define thorn.memo.select
  -> (let _ (if (trap-error (do (value thorn.memo.search) true) (/. E false))
                 (error "already installed") skip)
          Limit (thorn.memo.depth-limit (shen-jit.quotient (value thorn.*depth*) 2))
          _ (thorn.memo.prepare (remove thorn.eq (value thorn.*predicates*)) Limit)
          _ (set thorn.memo.search (shen-jit.function <-kb))
          _ (set thorn.memo.cache [])
       (eval-kl (protect [defun <-kb [P] [thorn.memo.query P]]))))

\\ Scope the table to one top-level search, even when a caller loads a
\\ series of queries against the same compiled definitions.
(define thorn.memo.release
  -> (do (set thorn.scan.active false) (set thorn.scan.next []) (set thorn.memo.vars []) (set thorn.memo.cache [])))

\\ Restrict automatic use to finite symbolic terms and closed pure rule syntax.
\\ In particular, procedure calls, equality and typed quantifiers are excluded.
(define thorn.memo.term?
  [] -> true
  [X | Y] -> (and (thorn.memo.term? X) (thorn.memo.term? Y))
  X -> (and (symbol? X) (not (element? X [call = :]))))

(define thorn.memo.form?
  [all X P] F -> (and (symbol? X) (thorn.memo.form? P F))
  [P Op Q] F -> (and (element? Op [& => <=>]) (thorn.memo.form? P F) (thorn.memo.form? Q F))
  [F X] F -> (thorn.memo.term? X)
  _ _ -> false)

(define thorn.memo.rules?
  [] _ -> true
  [P | Ps] F -> (and (thorn.memo.form? P F) (thorn.memo.rules? Ps F))
  _ _ -> false)

(define thorn.memo.mode?
  -> (and (value thorn.*Horn?*) (not (value thorn.*rewrite?*))
          (= -1 (value thorn.*complexity*)) (= 1000000 (value thorn.*time-allowed*))))

(define thorn.memo.candidate?
  [F] Ps -> (and (not (element? F [call return is when all exists ~]))
                 (thorn.memo.mode?) (= (arity F) 10) (thorn.memo.rules? Ps F))
  _ _ -> false)

\\ The child probes its timeout with one temporary variable. Its
\\ depth cut releases the lock but leaves the child key in slot two.
(define thorn.scan.cut?
  D N M B L K ->
    (if (and (value thorn.scan.active) (> (+ D N) M)
             (< (<-address B 1) (value shen.*prolog-memory*))
             (not (value thorn.*show?*)) (not (thorn.timeout?)))
        (do (shen.newpv B) (shen.gc B false)
            (address-> L 2 (+ K 1))
            (set shen.*infs* (+ 3 (inferences))) true) false))

\\ In a Horn clause New is fresh. Binding it to H cannot fail. If
\\ the first child would immediately hit its depth cut, charge show
\\ and the child's timeout and depth clauses without building the child
\\ arguments. Keep the original allocations for proof numbering.
(define thorn.memo.cutoff
  [cons F _] H [is New H B L K [freeze [F _ _ New [+ N [shen.deref D B]] M _ B L K _]]] Body ->
    [if [thorn.scan.cut? D N M B L K] false Body]
    where (and (number? N) (> N 0))
  _ _ _ Body -> Body)

\\ Separate the standard timeout, depth, complexity, hypothesis and loop
\\ clauses. Preserve their result on the slow path, including a proof.
(define thorn.memo.split
  [Tag] [let X Call [if [= X false] Rest X]] -> [Call Rest] where (> (occurrences Tag Call) 0)
  [Tag | Tags] [let X Call [if [= X false] Rest X]] ->
    (let Parts (thorn.memo.split Tags Rest)
      [[let X Call [if [= X false] (hd Parts) X]] (hd (tl Parts))])
    where (> (occurrences Tag Call) 0))

(define thorn.memo.skip?
  H D M R B L ->
    (and (value thorn.scan.active) (shen.unlocked? L)
         (not (value thorn.*show?*)) (= (value thorn.*complexity*) -1)
         (= (shen.lazyderef H B) []) (shen.pvar? (shen.lazyderef R B))
         (number? D) (number? M) (<= D M)
         (< (<-address B 1) (value shen.*prolog-memory*)) (not (thorn.timeout?))))

\\ Five failed clauses plus one call each to over-complex? and show.
\\ With no hypotheses neither ishyp nor loop? matches a clause head.
(define thorn.memo.share
  [define F S T H D M R B L K C Arrow [let K Inc Body]] ->
    (let Parts (thorn.memo.split [thorn.timeout? > thorn.over-complex? thorn.ishyp thorn.loop?] Body)
         X (gensym (protect V))
         Test [thorn.memo.skip? H D M R B L]
         Fast [do [set shen.*infs* [+ 7 [inferences]]] false]
         Tail (thorn.scan.batch (thorn.scan.prune (hd (tl Parts)) D M)
                                S B L R D M [] [0 0 0] [0 0 0])
      [define F S T H D M R B L K C Arrow
        [let K Inc [let X [if Test Fast (hd Parts)] [if [= X false] Tail X]]]]))

(define thorn.memo.source?
  [F] [defprolog F | _] Ps -> (thorn.memo.rules? Ps F)
  _ _ _ -> false)

\\ Visit signed hypotheses in order. I counts pending ishyp inferences.
\\ Charge them before entering a continuation, since it can inspect or
\\ reset the counter. is! and bind! unwind together on failure.
\\ N counts the later loop? clause and its scan. An opposite match
\\ stops that count, but a later hypothesis can still prove the goal.
\\ Apply the cut only after exhausting the hypothesis alternatives.
(define thorn.scan.walk
  F S Args H R B L K C I N Cut ->
    (let Xs (shen.lazyderef H B)
      (if (= Xs [])
          (do (thorn.rw.done (+ I N)) (if Cut (shen.lock K L) (do (address-> L 2 (+ K 1)) false)))
          (let Row (hd Xs)
               Same (= S (hd (tl Row)))
               Match (and Same (= F (hd Row)))
               Result (if Match
                          (do (thorn.rw.done (+ I 1))
                              (shen.bind! R [thorn.hyp] B (freeze (is! Args (tl (tl Row)) B L K C))))
                          false)
            (if (or (not Match) (and (= Result false) (shen.unlocked? L)))
                (let Loop (or Cut (and (not Same) (= F (hd Row)) (shen-jit.deref= Args (tl (tl Row)) B)))
                  (thorn.scan.walk F S Args (tl Xs) R B L K C
                    (if Match 1 (+ I 2))
                    (if Cut N (+ N (if (or Same Loop) 1 2))) Loop))
                Result)))))

(define thorn.scan.count
  V B N -> (let H (shen.lazyderef (hd V) B)
                M (if (cons? H) (thorn.scan.count H B N) (+ N 1))
                T (shen.lazyderef (tl V) B)
             (if (cons? T) (thorn.scan.count T B M) (+ M 1))))

(define thorn.scan.check
  S D M R B L ->
    (and (shen.unlocked? L) (not (value thorn.*show?*))
         (shen.pvar? (shen.lazyderef R B)) (boolean? S)
         (number? D) (number? M) (<= D M)
         (= (value thorn.*time-allowed*) 1000000)
         (< (<-address B 1) (value shen.*prolog-memory*)) (not (thorn.timeout?))))

\\ Four calls through the complexity test, two for the hypothesis
\\ clause and quiet show, then one for the loop clause. Both the
\\ unlimited complexity cut and a failed show leave key K+1 behind.
\\ If the continuation locked that key, show would unlock and fall
\\ through to the loop clause. Let the kernel finish that rare case.
(define thorn.scan.prefix
  F S H R B L K T C ->
    (let N (value thorn.*complexity*)
      (cond ((and (not (= N -1)) (> (thorn.scan.count T B 1) N))
             (do (shen.newpv B) (shen.gc B false) (shen.lock K L) (thorn.rw.done 4) false))
            ((= H []) (do (address-> L 2 (+ K 1)) (thorn.rw.done 7) false))
            (true
             (let _ (if (= N -1) (address-> L 2 (+ K 1)) skip)
                  Result (thorn.scan.walk F S T H (shen.lazyderef R B) B L K C 6 1 false)
               (if (and (= Result false) (shen.locked? L) (shen.fits? (+ K 1) L))
                   (do (shen.unlock L (+ K 1)) (shen.incinfs)
                       (thorn.loop? [F S | T] H B L K (freeze (shen.lock K L))))
                   Result))))))

\\ Derive the common fallback once from the kernel's own clauses. The
\\ last clause is a delimiter for split. Replace the synthetic predicate
\\ and the last argument cell by the predicate and argument tail at entry.
(define thorn.scan.make-prefix
 [define _ S T H D M R B L K C _ [let K1 _ Body]] ->
   (let X (hd (thorn.memo.split [thorn.timeout? > thorn.over-complex? thorn.ishyp thorn.loop?] Body))
        Y (subst T [cons T []] X)
     (eval-kl [defun thorn.scan.fallback [(protect F) S T H D M R B L K1 C]
                  (subst (protect F) thorn.scan.marker Y)])))

(define thorn.scan.build-prefix
 -> (let Vs (protect [S T])
         Cs (append (thorn.timeout-clause Vs) (thorn.depth-clause Vs)
                    (thorn.complexity-clause Vs) (thorn.hyp-clause thorn.scan.marker Vs)
                    (thorn.loop-clause thorn.scan.marker Vs) (thorn.depth-clause Vs))
     (thorn.scan.make-prefix (macroexpand [defprolog thorn.scan.rule | Cs]))))

(thorn.scan.build-prefix)

\\ Parameterise the proof label in the kernel expansion of one fact.
\\ scan.after verifies the complete binding sequence before sharing it.
(define thorn.scan.make-fact
 [define _ H P Label R B L K C _ [if [shen.unlocked? L] Body false]] ->
   (eval-kl [defun thorn.scan.fact [R B H L K C P Label] (subst Label "marker" Body)]))

(thorn.scan.make-fact (macroexpand (protect [defprolog thorn.scan.template H P Label [cons "marker" []] <--
                       [thorn.show H P "marker" -1] [is V H] ;])))

\\ Keep the original defun and formal names. After lowering, K is
\\ distinct from the caller's lock key in Args.
(define thorn.scan.share
  [defun F [S | Args] [let K Inc Body]] ->
    [defun F [S | Args] [let K Inc (thorn.scan.args F S [] Args K Body)]])

\\ The first child follows show and a binding of the fresh hypothesis
\\ variable. Check the generated argument suffix in reverse so the
\\ predicate can have any arity. Only an active, validated query can
\\ skip the binding and charge show plus the two depth-cut inferences.
(define thorn.scan.depth
  [_ K L B _ M [+ N [shen.deref D B]] V | _] V F B L K D M -> N
    where (and (number? N) (element? F (value thorn.*predicates*)))
  _ _ _ _ _ _ _ _ -> 0)

\\ Index both directions of each top-level equation fact.
\\ A different outer constructor excludes unification even with free children.
(define thorn.rw.root
  [F | _] -> F
  X -> X)
(define thorn.rw.index
  [] -> []
  [[X = Y] | Ps] -> [(thorn.rw.root X) (thorn.rw.root Y) | (thorn.rw.index Ps)]
  [_ | Ps] -> (thorn.rw.index Ps))
\\ Charge the hypothesis and loop scans for positive equality.
\\ Defer the whole call if a hypothesis could itself provide an equation.
(define thorn.rw.h
  H B N -> (let X (shen.lazyderef H B)
      (cond ((= X []) N)
            ((not (cons? (hd X))) -1)
            ((or (= (hd (hd X)) thorn.eq) (not (symbol? (hd (hd X))))) -1)
            (true (thorn.rw.h (tl X) B (+ N (if (hd (tl (hd X))) 3 4)))))))
(define thorn.rw.done
  N -> (do (set shen.*infs* (+ N (inferences))) true))
\\ A failed cut reopens the lock but leaves its key in the second slot.
\\ Each recursive rewrite advances the key once, and the final attempted
\\ equality or not-var? cuts one level below the last nonempty call.
(define thorn.rw.cut
  N K L -> (do (shen.lock K L) (shen.unlock L K) (thorn.rw.done N)))
\\ Each term tries both directions and recurses. For a variable, both
\\ not-var? tests cut (6 total). Otherwise each direction costs 5 plus
\\ the equality call. An over-complex equation cuts at 4. Otherwise
\\ reflexivity reaches not-is! and fails, costing 12 plus the rows in H.
\\ Charge only once the entire subterm list is known to fail.
(define thorn.rw.terms
  [] C E N K L -> (thorn.rw.cut N K L)
  [X | Xs] C E N K L ->
   (let F (thorn.rw.root X)
        Max (value thorn.*complexity*)
     (cond ((shen.pvar? X) (thorn.rw.terms Xs C E (+ N (+ E 6)) (+ K 1) L))
           ((or (cons? F) (shen.pvar? F) (element? F (value thorn.rw.roots))) false)
           ((and (not (= Max -1)) (> (+ 3 (thorn.complexity X)) Max))
            (thorn.rw.terms Xs C E (+ N (+ E 18)) (+ K 1) L))
           (true (thorn.rw.terms Xs C E (+ N C) (+ K 1) L)))))
\\ A positive binary goal first checks both arguments for variables.
\\ Its two extra attempts recur even at the end of the list. Each equality
\\ call has a fresh variable on one side. A nested rewrite beyond the
\\ depth limit costs one attempt each way. Within the limit the variable
\\ cuts it off in three attempts on the right and two on the left.
\\ A rewrite can reserve four proof variables and the other side of
\\ the equation. Its equality call needs one more for the timeout.
\\ Each failed direction releases its variables before the next term.
(define thorn.rw.check
  _ _ _ _ _ _ B _ _ -> false where (> (+ (<-address B 1) 6) (value shen.*prolog-memory*))
  S Args Ts H D M B K L ->
   (let Two (and S (cons? (tl Args)) (= [] (tl (tl Args))))
        E (if Two 2 0)
      (cond ((and Two (shen.pvar? (shen.lazyderef (hd Args) B))) (thorn.rw.cut 2 (+ K 1) L))
            ((and Two (shen.pvar? (shen.lazyderef (hd (tl Args)) B))) (thorn.rw.cut 3 (+ K 1) L))
            ((= Ts []) (thorn.rw.done (+ E 1)))
            (true (let U (thorn.rw.h H B 0)
                       Cost (if (> (+ D 4) M) 34 37)
                   (and (>= U 0) (thorn.rw.terms Ts (+ (+ E Cost) (* 2 U)) E (+ E 1) (+ K 1) L)))))))

\\ At the depth limit, consecutive rules can fail before their first
\\ child. Match the generated fresh-proof branch and its continuation
\\ together. Each lambda consumes one new proof ticket. After the bind
\\ only further tickets and the clause inference may precede the cut.
\\ Include the child timeout ticket in the simultaneous reservation.
(define thorn.scan.flat
  [[F | Args] X] -> (append (thorn.scan.flat [F | Args]) [X])
  Call -> Call)

(define thorn.scan.tickets
  [lambda _ Body] [let X [shen.newpv B] [shen.gc B Rest]] Fn W B D M N ->
    (thorn.scan.tickets Body Rest (append Fn [X]) W B D M (+ N 1))
  [let _ [shen.newpv B] [shen.gc B Body]] Fresh Fn W B D M N ->
    (thorn.scan.tickets Body Fresh Fn W B D M (+ N 1))
  [do [shen.incinfs] [if [thorn.scan.cut? D Step M B L K] false _]]
  [shen.bind! W [cons _ _] B [freeze Actual]] Fn W B D M N -> [(+ N 1) Step L K]
    where (and (number? Step) (> Step 0) (> N 0) (= Fn (thorn.scan.flat Actual)))
  _ _ _ _ _ _ _ _ -> [0])

\\ A literal matches before a frozen continuation, a structured head
\\ before a lambda. Look for the proof slot just inside either match.
\\ Keep the direct sign branches intact for batch recognition.
\\ The sign is already matched. Use the positive batch entry for
\\ this single clause, charging one inference plus three for the cut.
(define thorn.scan.slot
  [N Step L K] W B D M Code ->
    [if [and [> [+ D Step] M] [thorn.scan.batch? true B L K W 4 N 0 0]] false Code]
  _ _ _ _ _ Code -> Code)

(define thorn.scan.after
  [let W [shen.lazyderef R B]
    [let Y [freeze [let V [shen.newpv B] [shen.gc B [do [shen.incinfs]
      [thorn.show H P Label -1 B L K [freeze [is V H B L K C]]]]]]]
      [if [cons? W]
        [let A [shen.lazyderef [hd W] B]
          [let G [freeze [let T [shen.lazyderef [tl W] B]
            [let Z [freeze [thaw Y]]
              [if [= T []] [thaw Z] [if [shen.pvar? T] [shen.bind! T [] B Z] false]]]]]
            [if [= A Label] [thaw G] [if [shen.pvar? A] [shen.bind! A Label B G] false]]]]
        [if [shen.pvar? W] [shen.bind! W [cons Label []] B [freeze [thaw Y]]] false]]]] D M ->
      [thorn.scan.fact R B H L K C P Label]
        where (and (value thorn.*Horn?*) (string? Label))
  [let W [shen.lazyderef R B]
    [let Y Start [if [cons? W] Bound [if [shen.pvar? W] Fresh false]]]] D M ->
    (let A (thorn.scan.prune Start D M)
         Code [let Y A [if [cons? W] Bound [if [shen.pvar? W] Fresh false]]]
         Size (thorn.scan.tickets A Fresh [Y] W B D M 0)
      [let W [shen.lazyderef R B] (thorn.scan.slot Size W B D M Code)])
  Body D M -> (thorn.scan.prune Body D M))

\\ Keep only the depth cut in each predicate. The index can decline
\\ a term, so pass the same subterms to the kernel on that path.
(define thorn.rw.run
  F Fn S Args Ts H D M R B L K C ->
    (if (and (value thorn.scan.active) (not (value thorn.*show?*))
             (not (= false (value thorn.rw.roots))) (thorn.rw.check S Args Ts H D M B K L))
        false (thorn.rewriteA+B F Fn S Args Ts H (+ 2 (shen.deref D B)) M R B L K C)))

(define thorn.scan.prune
  [lambda X Body] D M -> [lambda X (thorn.scan.after Body D M)]
  [freeze Body] D M -> [freeze (thorn.scan.after Body D M)]
  [thorn.show H P Rule I B L K [freeze Next]] D M ->
    (let Q (protect Quiet)
      (thorn.memo.cutoff P H Next
        [let Q [freeze Next]
          [if [if [value thorn.*show?*] true [not [value thorn.scan.active]]]
              [thorn.show H P Rule I B L K Q]
              [do [shen.incinfs] [thaw Q]]]]))
    where (value thorn.*Horn?*)
  \\ The first rewrite clause cuts beyond Max. Charge its one inference
  \\ before constructing the subterm union or the curried predicate.
  [thorn.rewriteA+B F Fn S Args [thorn.subterms Ts] H [+ 2 [shen.deref D B]] M R B L K C] D M ->
    [if [and [value thorn.scan.active] [> [+ D 2] M]]
        [do [thorn.rw.cut 1 [+ K 1] L] false]
        [thorn.rw.run F Fn S Args [thorn.subterms Ts] H D M R B L K C]]
  [thorn.show H P A I B L K [freeze [is V [cons Y H] B L K [freeze [F | Args]]]]] D M ->
    (let N (thorn.scan.depth (reverse Args) V F B L K D M)
         Call [thorn.show H P A I B L K [freeze [is V [cons Y H] B L K [freeze [F | Args]]]]]
      (if (> N 0)
          [if [thorn.scan.cut? D N M B L K] false Call] Call))
  [X | Y] D M -> [(thorn.scan.prune X D M) | (thorn.scan.prune Y D M)]
  X _ _ -> X)

\\ A structured argument can reach the same depth cut. Its free branch
\\ binds a tree made entirely of constructors, literals and fresh
\\ variables. Check linearity and recover the constructor pattern.
(define thorn.scan.pattern
  [cons H T] Xs -> [(thorn.scan.pattern H Xs) | (thorn.scan.pattern T Xs)]
  X Xs -> X where (or (and (variable? X) (element? X Xs))
                      (string? X) (number? X) (= X []) (and (symbol? X) (not (variable? X))))
  _ _ -> (error "nonliteral head"))

(define thorn.scan.first
  [lambda X Body] [let X [shen.newpv B] [shen.gc B Rest]] Call V B D M R L Sign A ->
    (thorn.scan.first Body Rest (append Call [X]) V B D M R L Sign A)
  [let W [shen.lazyderef R B] [if [and [> [+ D Step] M]
    [thorn.scan.batch? true B L K W 4 Room 0 0]] false _]]
  [shen.bind! V [cons H T] B [freeze Call]] Call V B D M R L Sign A ->
    (let Xs (tl Call) Pattern (thorn.scan.pattern [cons H T] Xs)
      (if (thorn.scan.every? (/. X (= 1 (occurrences X Pattern))) Xs)
          [Room Sign K Step A Pattern (length Xs)] []))
  _ _ _ _ _ _ _ _ _ _ _ -> [])

(define thorn.scan.signed
  [N Step _ K] Sign -> [N Sign K Step [] [] 0]
  _ _ -> [])

\\ A literal head either compares equal or binds a free argument.
\\ Both routes must resume the same frozen proof check. The literal
\\ needs no fresh variables of its own.
(define thorn.scan.row
  [if [shen.unlocked? L] [let U [shen.lazyderef S B] [if [= U Sign]
      [let V [shen.lazyderef A B] [let G [freeze [let W [shen.lazyderef R B]
        [if [and [> [+ D Step] M] [thorn.scan.batch? true B L K W 4 Room 0 0]] false _]]]
        [if [= V C] [thaw G] [if [shen.pvar? V] [shen.bind! V C B G] false]]]]
      false]] false] S B L R D M -> [Room Sign K Step A C 0]
    where (and (boolean? Sign) (variable? A) (symbol? C) (not (variable? C)))
  [if [shen.unlocked? L] [let V [shen.lazyderef S B] [if [= V Sign]
      [let W [shen.lazyderef R B] [let Y Start [if [cons? W] _ [if [shen.pvar? W] Fresh false]]]]
      false]] false] S B L R D M ->
    (thorn.scan.signed (thorn.scan.tickets Start Fresh [Y] W B D M 0) Sign)
    where (boolean? Sign)
  [if [shen.unlocked? L] [let U [shen.lazyderef S B] [if [= U Sign]
      [let V [shen.lazyderef A B] [let G Start [if [cons? V] _ [if [shen.pvar? V] Free false]]]]
      false]] false] S B L R D M ->
    (trap-error (thorn.scan.first Start Free [G] V B D M R L Sign A) (/. E []))
    where (and (boolean? Sign) (or (value thorn.*rewrite?*) (value thorn.*Horn?*)) (variable? A))
  _ _ _ _ _ _ _ -> [])

\\ Each failed clause releases its tickets. Keep the maximum for each
\\ sign, with and without fresh variables for the argument pattern.
(define thorn.scan.charge
  [Count Room Free] N Extra ->
    [(+ Count 4) (max Room N) (max Free (+ N Extra))])

(define thorn.scan.batch?
  S B L K R Pos PSize Neg NSize ->
    (and (boolean? S) (shen.unlocked? L) (value thorn.scan.active)
         (not (value thorn.*show?*)) (shen.pvar? (shen.lazyderef R B))
         (let Room (if S PSize NSize)
           (or (= Room 0)
               (and (<= (+ Room (<-address B 1)) (value shen.*prolog-memory*))
                    (not (thorn.timeout?))
                    (do (shen-jit.reserve-pvars B shen.-null- Room)
                        (shen-jit.gc-pvars B false Room)
                        (address-> L 2 (+ K 1))
                        (set shen.*infs* (+ (inferences) (if S Pos Neg))) true))))))

(define thorn.scan.batch
  [let X Call [if [= X false] Rest X]] S B L R D M Rows P N ->
    (let Row (thorn.scan.row Call S B L R D M)
      (if (= [] Row)
          (thorn.scan.emit Rows P N S B L R D M
            [let X Call [if [= X false] (thorn.scan.batch Rest S B L R D M [] [0 0 0] [0 0 0]) X]])
          (let Size (hd Row) Sign (hd (tl Row)) Extra (hd (reverse Row))
            (thorn.scan.batch Rest S B L R D M [[X Call | (tl (tl Row))] | Rows]
              (if Sign (thorn.scan.charge P Size Extra) P) (if Sign N (thorn.scan.charge N Size Extra))))))
  End S B L R D M Rows P N -> (thorn.scan.emit Rows P N S B L R D M End))

(define thorn.scan.restore
  [] End -> End
  [[X Call | _] | Rest] End -> (thorn.scan.restore Rest [let X Call [if [= X false] End X]]))

\\ One match must imply every head matches. Combine constraints on the
\\ same argument, treating the fresh variables as wildcards. An incompatible
\\ literal or a different argument makes emit keep the original clauses.
(define thorn.scan.merge
  X Y -> Y where (variable? X)
  X Y -> X where (variable? Y)
  [H | T] [A | B] -> [(thorn.scan.merge H A) | (thorn.scan.merge T B)]
  X X -> X
  _ _ -> (error "incompatible heads"))

(define thorn.scan.shape
  [] _ Step A P -> [Step A P]
  [[_ _ K N [] _ _] | Rest] K Step A P -> (thorn.scan.shape Rest K (min N Step) A P)
  [[_ _ K N V Q _] | Rest] K Step [] _ -> (thorn.scan.shape Rest K (min N Step) V Q)
  [[_ _ K N A Q _] | Rest] K Step A P -> (thorn.scan.shape Rest K (min N Step) A (thorn.scan.merge P Q)))

\\ Inspect the raw tree. A binding needed at any constructor or literal
\\ must go through unification. Variable positions accept the original term.
(define thorn.scan.match
  X _ -> true where (variable? X)
  [H | T] X -> [and [cons? X] [and (thorn.scan.match H [hd X]) (thorn.scan.match T [tl X])]]
  K X -> [= X K])

\\ V is the clause result name, unused until after this test. Reusing it
\\ keeps the kernel name counter unchanged between database and query.
(define thorn.scan.test
  [Step A Pattern] V S B L K R D M [P SizeP FreeP] [N SizeN FreeN] ->
    (let Depth (if (= Step 1) [= D M] [> [+ D Step] M])
         Batch [thorn.scan.batch? S B L K R P SizeP N SizeN]
         Check (if (= A []) Batch
            [let V [shen.lazyderef A B]
              [if [shen.pvar? V]
                [and [not [= V [shen.lazyderef R B]]] [thorn.scan.batch? S B L K R P FreeP N FreeN]]
                [and (thorn.scan.match Pattern V) Batch]]])
      [and Depth [and [shen-jit.fixnum? D] Check]]))

(define thorn.scan.emit
  [[X Call K Step A Pattern _] | Rest] P N S B L R D M End ->
    (let Body (thorn.scan.restore Rest Call)
         Test (trap-error (thorn.scan.test (thorn.scan.shape Rest K Step A Pattern) X S B L K R D M P N)
                          (/. E false))
      [let X (if (= Test false) Body [if Test false Body]) [if [= X false] End X]])
    where (>= (+ (hd P) (hd N)) 12)
  Rows _ _ _ _ _ _ _ _ End -> (thorn.scan.restore Rows End))


\\ Check depth before constructing the argument list. Preserve the
\\ original prefix for proof printing and nonstandard calls.
(define thorn.scan.args
  F S Rev [H D M R B L _ C] K Body ->
    (let Parts (thorn.memo.split [thorn.timeout? > thorn.over-complex? thorn.ishyp thorn.loop?] Body)
         X (hd (tl Body))
         Terms (thorn.my-cons-form (reverse Rev))
         Tail (thorn.scan.batch (thorn.scan.prune (hd (tl Parts)) D M)
                                S B L R D M [] [0 0 0] [0 0 0])
         Search [let X [thorn.scan.start F S Terms H D M R B L K C]
                   [if [= X false] Tail X]]
      [if [and [number? D] [and [number? M] [and [> D M]
              [and [shen.unlocked? L] [not [thorn.timeout?]]]]]]
          [thorn.scan.limit B L K] Search])
  F S Rev [V | Rest] K Body -> (thorn.scan.args F S [V | Rev] Rest K Body))

(define thorn.scan.start
  F S T H D M R B L K C ->
    (if (and (value thorn.scan.active) (thorn.scan.check S D M R B L))
        (thorn.scan.prefix F S H R B L K T C)
        (thorn.scan.fallback F S T H D M R B L K C)))

(define thorn.scan.limit
  B L K -> (do (shen.newpv B) (shen.gc B false) (shen.incinfs) (shen.incinfs)
               (shen.lock K L) (shen.unlock L K)))

(define thorn.memo.expand
  Form Ps ->
    (let D (macroexpand Form)
      (cases (and (thorn.memo.mode?)
                  (thorn.memo.source? (remove thorn.eq (value thorn.*predicates*)) Form Ps))
             (trap-error (thorn.memo.share D) (/. E D))
             true D)))

\\ The Prolog compiler emits one variable-only rule with a fresh lock
\\ key. Rename arguments and nested binders in one walk instead of a
\\ substitution per variable. Allocate V, Z and W in kernel order so
\\ later queries see exactly the same generated symbols. A let binds
\\ its name only in its body, even when it shadows the incoming key.
(define thorn.scan.rename
  [lambda X Body] Env -> (let Y (gensym (protect Z))
                           [lambda Y (thorn.scan.rename Body [[X | Y] | Env])])
  [let X Value Body] Env -> (let Y (gensym (protect W))
                             [let Y (thorn.scan.rename Value Env)
                                    (thorn.scan.rename Body [[X | Y] | Env])])
  [X | Xs] Env -> (map (/. A (thorn.scan.rename A Env)) [X | Xs])
  X Env -> (tl (assoc X Env)) where (variable? X)
  X _ -> X)

(define thorn.scan.lower
  [define F | Def] -> (thorn.scan.rule-kl (reverse Def) F [define F | Def])
  Form -> (shen.shen->kl-h Form))

(define thorn.scan.rule-kl
  [[let K [+ K 1] Code] Arrow C K L B | Rev] F Form ->
    (let Args (reverse [C K L B | Rev])
         Body [let K [+ K 1] Code]
      (if (and (= Arrow ->) (every? (fn variable?) Args)
               (= (length Args) (length (remove-duplicates Args)))
               (= 0 (occurrences protect Body))
               (= [] (shen.find-free-vars Args Body)))
          (let Env (map (/. X [X | (gensym (protect V))]) Args)
            [defun F (map (fn tl) Env) (thorn.scan.rename Body Env)])
          (shen.shen->kl-h Form)))
  _ _ Form -> (shen.shen->kl-h Form))

\\ Only the private copy of kb-> uses the modified expansion.
\\ Run the same passes as eval before sharing code. Rewriting the
\\ define earlier changes the number of generated names allocated
\\ between Skolemisation of the database and the query.
(define thorn.scan.eval
  Form -> (let D (thorn.scan.lower (shen.process-applications (macroexpand Form) (shen.find-types Form)))
               KL (trap-error (thorn.scan.share D) (/. E D))
             (eval-kl (shen.record-and-evaluate KL)))
    where (and (or (not (value thorn.*Horn?*)) (= (value thorn.memo.capacity) 0))
               (= (value thorn.*time-allowed*) 1000000)
               (= 0 (occurrences thorn.memo.skip? Form)))
  Form -> (eval Form))

(define thorn.memo.patch
  [map [lambda X [eval X]] Forms] _ -> [map [lambda X [thorn.scan.eval X]] Forms]
  [thorn.compile-contrapositives X] _ -> [thorn.memo.group X]
  [macroexpand X] P -> [thorn.memo.expand X P]
  [X | Y] P -> [(thorn.memo.patch X P) | (thorn.memo.patch Y P)]
  X _ -> X)

(define thorn.memo.special
  [defun kb-> [P] Body] -> (eval-kl [lambda P (thorn.memo.patch Body P)]))

\\ Only late hits predict whether the cost of renaming near the leaves
\\ pays off. One substantial hit keeps probing and lets automatic
\\ searches try one more level for the rest of this query. Otherwise
\\ the generated guard stops late probes when the sample runs out.
(define thorn.scan.observe
  true -> (do (set thorn.scan.sample 0)
              (if (= (value thorn.memo.depth-option) auto) (set thorn.memo.minimum 3) skip))
  false -> (if (= 0 (set thorn.scan.sample (- (value thorn.scan.sample) 1)))
               (set thorn.scan.late false) skip))

\\ A hit can arrive late even when a failure is expensive. Sample
\\ completed failures instead. A costly one keeps the wrapper active
\\ for this query. After sixteen cheap ones skip the key and lookup.
(define thorn.scan.record
  0 Key Cost -> (shen.dict-> (value thorn.memo.cache) Key Cost)
  Slot Key Cost ->
    (let V (value thorn.scan.budgets)
         N (<-address V Slot)
         _ (if (> N 0) (address-> V Slot (if (>= Cost 128) -1 (- N 1))) skip)
      (shen.dict-> (value thorn.memo.cache) Key Cost)))

\\ At automatic capacity, give costly failures one more table lifetime.
\\ The next table shares keys with the current one. Never probe it or
\\ carry a retained entry forward again. Explicit limits keep their previous replacement policy.
(set thorn.scan.next [])

(define thorn.scan.store
  Slot Key Cost ->
    (let Limit (value thorn.memo.capacity)
         Full (>= (shen.dict-count (value thorn.memo.cache)) Limit)
      (if (and Full (<= Limit 1024)) skip
        (do (if Full
                (let Next (value thorn.scan.next)
                  (do (set thorn.memo.cache (if (= Next []) (shen.dict 1024) Next))
                      (set thorn.scan.next []))) skip)
            (if (and (>= Cost 65536) (value thorn.memo.auto-capacity))
                (let D (if (= (value thorn.scan.next) [])
                           (set thorn.scan.next (shen.dict 1024)) (value thorn.scan.next))
                  (if (< (* 8 (shen.dict-count D)) Limit) (shen.dict-> D Key Cost) skip)) skip)
            (thorn.scan.record Slot Key Cost)))))

\\ An identical argument list can close the goal or cut a loop.
\\ Both signs go to the original predicate, which checks hypotheses
\\ in order and handles the proof, lock and inference count itself.
(define thorn.scan.repeated?
  F Args [[F _ | Ys] | More] B ->
    (or (shen-jit.deref= Args Ys B)
        (thorn.scan.repeated? F Args (shen.lazyderef More B) B))
  F Args [_ | More] B -> (thorn.scan.repeated? F Args (shen.lazyderef More B) B)
  _ _ _ _ -> false)

\\ A failed non-Horn subgoal depends on the ordered hypotheses as well
\\ as the signed arguments. Rename both together to preserve sharing.
(define thorn.scan.run
  \\ P holds the predicate followed by the sign and arguments. Above the
  \\ complexity bound, the predicate cuts before consulting hypotheses.
  \\ Let it handle the timeout, ticket and lock without building a key.
  P H D M R B L C Go Slot -> (Go C)
    where (and (not (= (value thorn.*complexity*) -1))
               (> (thorn.scan.count (tl P) B 0) (value thorn.*complexity*)))
  P H D M R B L C Go Slot ->
    (Go C) where (thorn.scan.repeated? (hd P) (tl (tl P)) (shen.lazyderef H B) B)
  P H D M R B L C Go Slot ->
    (let _ (set thorn.memo.calls (+ 1 (value thorn.memo.calls)))
         _ (set thorn.memo.vars [])
         _ (set thorn.memo.last 1)
         Offset (<-address B 1)
         Budget (- M D)
         Room (value thorn.scan.room)
         Key [(if (and (cons? Room) (<= Budget (hd Room))
                       (<= (+ Offset (tl Room)) (value shen.*prolog-memory*)))
                  0 Offset) Budget (thorn.memo.rename P B) | (thorn.memo.rename H B)]
         Found (shen-jit.dict-find (value thorn.memo.cache) Key)
         Alias (element? (shen.lazyderef R B) (value thorn.memo.vars))
         _ (if (and (> (value thorn.scan.sample) 0) (> (+ D D) M))
               (thorn.scan.observe (and (not Alias) (cons? Found) (>= (tl Found) 256))) skip)
      (cond (Alias (Go C))
            ((cons? Found) (thorn.memo.hit (tl Found)))
            (true (thorn.scan.miss Slot Key B L C Go)))))

(define thorn.scan.miss
  Slot Key B L C Go ->
    (let I (inferences)
         Hit (address-> (absvector 1) 0 false)
         A (Go (freeze (do (address-> Hit 0 true) (thaw C))))
         _ (if (and (= A false) (not (<-address Hit 0)) (shen.unlocked? L))
               (thorn.scan.store Slot Key (- (inferences) I)) 0)
      A))

(define thorn.scan.code
  F Args P [H D M R B L K C] ->
    (let Orig (shen-jit.function F)
         Call [Orig | Args]
         Goal (thorn.my-cons-form [F | (reverse P)])
         Slot (if (and (= auto (value thorn.memo.predicates)) (not (value thorn.*rewrite?*)))
                   (set thorn.scan.slots (+ 1 (value thorn.scan.slots))) 0)
         Late (value thorn.memo.late-option)
         Limit (if (and (= Late auto) (= (value thorn.memo.depth-option) auto)
                        (not (value thorn.*rewrite?*)))
                   [value thorn.memo.minimum] (value thorn.memo.limit))
         Early (cond ((or (= Late true) (and (= Late auto) (value thorn.*rewrite?*))) true)
                     ((= Late false) [<= [+ D D] M])
                     (true [or [<= [+ D D] M] [value thorn.scan.late]]))
         Probe (if (= Slot 0) Early [and Early [not [= 0 [<-address [value thorn.scan.budgets] Slot]]]])
      (eval-kl [defun F Args
                [if [and [and [not [= [value thorn.memo.cache] []]]
                              [and [>= [- M D] Limit] Probe]]
                         [and [shen.unlocked? L]
                              [and [not [value thorn.*show?*]]
                                   [shen.pvar? [shen.lazyderef R B]]]]]
                    [thorn.scan.run Goal H D M R B L C [lambda C Call] Slot] Call]]))
  F Args P [X | Xs] -> (thorn.scan.code F Args [X | P] Xs))
(define thorn.scan.wrap
  F -> (let Args (hd (tl (tl (ps F))))
            Names (value thorn.memo.predicates)
            _ (if (and (> (value thorn.memo.capacity) 0) (or (= Names auto) (element? F Names)))
                  (thorn.scan.code F Args [] Args) skip)
         [F (arity F) (fn F) | (shen-jit.function F)]))

(define thorn.scan.term?
  [] -> true
  [X | Y] -> (and (thorn.scan.term? X) (thorn.scan.term? Y))
  X -> (or (and (value thorn.scan.rewrite) (string? X)) (thorn.memo.term? X)))

\\ Mark the axiom list with = so only axioms can contain equations.
(define thorn.scan.axiom?
  [X = Y] _ -> (and (value thorn.scan.rewrite) (thorn.scan.term? [X Y])
                    (not (variable? (thorn.rw.root X))) (not (variable? (thorn.rw.root Y))))
  P Fs -> (thorn.scan.form? P [= | Fs]))

(define thorn.scan.name?
  F -> (and (symbol? F) (not (variable? F)) (not (element? F [call return is when all exists ~ = :]))))

\\ A name absent from the database takes the hypothesis clause in
\\ iterative-deepening. It cannot dispatch to a compiled predicate.
\\ Exclude recorded names even when their clauses were discarded.
(define thorn.scan.form?
  [X = Y] Fs -> (and (element? = Fs) (value thorn.scan.rewrite) (thorn.scan.term? [X Y]))
  [Q V P] Fs -> (and (symbol? V) (thorn.scan.form? P Fs)) where (element? Q [all exists])
  [~ P] Fs -> (thorn.scan.form? P Fs)
  [P Op Q] Fs -> (and (thorn.scan.form? P Fs) (thorn.scan.form? Q Fs)) where (element? Op [& v => <=>])
  [F | Ts] Fs -> (and (cons? Ts)
                       (if (element? F Fs) (= (arity F) (+ 9 (length Ts)))
                           (and (not (element? = Fs)) (thorn.scan.name? F)
                                (not (element? F (value thorn.*predicates*))) (> (length Ts) 0)))
                       (thorn.scan.term? Ts))
  _ _ -> false)

(define thorn.scan.mode?
  -> (and (or (not (value thorn.*Horn?*)) (= (value thorn.memo.capacity) 0))
          (= (value thorn.scan.rewrite) (value thorn.*rewrite?*))
          (if (value thorn.scan.rewrite)
              (and (number? (value thorn.*complexity*))
                   (shen-jit.same? (value thorn.scan.eq) (shen-jit.function thorn.eq)))
              (= -1 (value thorn.*complexity*)))
          (= 1000000 (value thorn.*time-allowed*))))

\\ THORN records predicate names before discarding tautologies. A name
\\ can be in the database's predicate list without a compiled definition.
(define thorn.scan.safe?
  F -> (and (thorn.scan.name? F)
            (> (arity F) 9)
            (= 1 (occurrences thorn.scan.start (trap-error (ps F) (/. E []))))))

(define thorn.scan.every?
  _ [] -> true
  F [X | Xs] -> (and (F X) (thorn.scan.every? F Xs))
  _ _ -> false)

\\ A direct call avoids building and applying a chain of closures for
\\ every depth. The query guard checks both the definition and its
\\ curried form. Keep the kernel body for other calls and databases.
(define thorn.scan.direct
  [] _ Slow -> Slow
  [F | Fs] [H Name S X P D B L K C] Slow ->
    (let N (- (arity F) 9)
         Args (thorn.scan.params N X B)
         Call (append [F [shen.deref S B]] Args
                [[shen.deref H B] 0 [shen.deref D B] [shen.deref P B] B L K C])
      [if [and [= Name F] [and [= [arity F] (+ N 9)] [= [length X] N]]]
          Call (thorn.scan.direct Fs [H Name S X P D B L K C] Slow)]))

(define thorn.scan.params
  0 _ _ -> []
  N X B -> [[shen.deref [hd X] B] | (thorn.scan.params (- N 1) [tl X] B)])

(define thorn.scan.calls
  Fs [defun thorn.running-F Args [if Open [do Charge Body] false]] ->
    (eval-kl [defun thorn.running-F Args
      [if Open [do Charge [if [value thorn.scan.active]
                            (thorn.scan.direct Fs Args Body) Body]] false]]))

\\ The JIT compiles the entire chain on first use. Keep large
\\ databases on the original constant-size dispatch path.
(define thorn.scan.dispatch
  Fs -> (trap-error (thorn.scan.calls Fs (ps thorn.running-F)) (/. E skip))
    where (and (<= (length Fs) 16)
               (shen-jit.same? (value thorn.scan.original) (shen-jit.function thorn.running-F)))
  _ -> skip)

\\ Count even mutually exclusive newpv sites. Allow one timeout
\\ ticket at entry and one in the first child past the depth cut.
\\ No rewriting or Horn fact helpers on this path.
(define thorn.scan.space
  [] N -> (thorn.scan.bound 0 (* 2 (+ N 2)))
  [F | Fs] N -> (thorn.scan.space Fs (max N (occurrences shen.newpv (ps F)))))

\\ An n-goal rule leaves n suspended subtrees of budget D-n at
\\ most. Their total including this call is below 2*(3/2)^D.
\\ Round up at each step and check the actual free space on lookup.
(define thorn.scan.bound
  D N -> (let Next (+ N (shen-jit.quotient (+ N 1) 2))
           (if (> Next (value shen.*prolog-memory*))
               [D | N] (thorn.scan.bound (+ D 1) Next))))

(define thorn.scan.install
  Fs Ps -> (if (and (thorn.scan.mode?) (cons? Fs) (thorn.scan.every? (fn thorn.scan.safe?) Fs)
                    (thorn.scan.every? (/. P (thorn.scan.axiom? P Fs)) Ps))
               (do (if (value thorn.memo.auto-capacity) (set thorn.memo.capacity 8192) skip)
                   \\ A rule can derive equations outside the index. Only use
                   \\ it if every equality contributed two roots.
                   (let Roots (thorn.rw.index Ps)
                     (set thorn.rw.roots (if (= (length Roots) (* 2 (occurrences = Ps))) Roots false)))
                   (set thorn.memo.limit (thorn.memo.depth-limit 4))
                   (set thorn.scan.room
                     (if (and (> (value thorn.memo.capacity) 0) (not (value thorn.*rewrite?*)))
                         (thorn.scan.space Fs 0) []))
                   (set thorn.scan.entries (map (fn thorn.scan.wrap) Fs))
                   (thorn.scan.dispatch Fs)
                   (set thorn.memo.search (shen-jit.function <-kb))
                   (eval-kl (protect [defun <-kb [P] [thorn.memo.query P]]))) skip))

(define thorn.scan.current?
  [F N Form | Entry] ->
    \\ A closed image omits lambda forms. An absent form makes fn
    \\ dispatch to F, just as the direct call does.
    (and (= N (arity F)) (shen-jit.same? Entry (shen-jit.function F))
         (let Current (trap-error (get F shen.lambda-form (value *property-vector*)) (/. E []))
           (or (= [] Current) (shen-jit.same? Form Current)))))

(define thorn.scan.eligible?
  P -> (let Entries (value thorn.scan.entries)
         (and (cons? Entries) (thorn.scan.mode?) (thorn.scan.every? (fn thorn.scan.current?) Entries)
              (thorn.scan.form? P (map (fn hd) Entries)))))

(define thorn.memo.database
  Ps -> (let _ (set thorn.scan.entries [])
             Fresh (not (value thorn.memo.loaded))
             _ (set thorn.memo.loaded true)
             _ (set thorn.memo.ready false)
             _ (set thorn.memo.step 1)
             Specialize (and Fresh (value thorn.scan.enabled))
             Compile (if Specialize (value thorn.memo.specialized) (value thorn.memo.compiler))
             Result (Compile Ps)
             _ (set thorn.scan.rewrite (value thorn.*rewrite?*))
             _ (if (value thorn.scan.rewrite) (set thorn.scan.eq (shen-jit.function thorn.eq)) skip)
             Eligible (and Specialize (trap-error (thorn.memo.candidate? (remove thorn.eq (value thorn.*predicates*)) Ps)
                                             (/. E false)))
             _ (if Eligible
                   (thorn.memo.install)
                   (if Specialize (thorn.scan.install (remove thorn.eq (value thorn.*predicates*)) Ps) skip))
          Result))

\\ Specialize without installing lookup wrappers. An explicit capacity
\\ of zero selects the original compiler for comparison.
(define thorn.memo.enable
  -> (do (thorn.memo.enable-with auto auto 0) (set thorn.scan.enabled true)))

\\ A saved prover has already installed the compiler. Options may still
\\ change until the first database fixes the emitted search code.
\\ Filter only the non-Horn wrappers. Keep every predicate in the
\\ identity checks, since a cached failure can depend on any of them.
(define thorn.memo.only
  Names -> (if (or (= Names auto) (thorn.scan.every? (fn symbol?) Names))
               (set thorn.memo.predicates Names)
               (error "expected auto or a list of predicate names"))
    where (not (value thorn.memo.loaded))
  _ -> (error "select predicates before loading a THORN database"))

(define thorn.memo.configure
  Depth Late Capacity ->
    (do (if (and (or (= Depth auto) (and (shen-jit.fixnum? Depth) (>= Depth 0)))
                 (or (= Late auto) (boolean? Late))
                 (or (= Capacity auto) (and (shen-jit.fixnum? Capacity) (>= Capacity 0))))
            skip (error "expected auto or nonnegative depth, Boolean late probes and nonnegative capacity"))
         (set thorn.scan.enabled (not (= Capacity 0)))
         (set thorn.memo.depth-option Depth)
         (set thorn.memo.late-option Late)
         (set thorn.memo.auto-capacity (= Capacity auto))
         (set thorn.memo.capacity (if (= Capacity auto) 32768 Capacity)))
    where (not (value thorn.memo.loaded))
  _ _ _ -> (error "configure before loading a THORN database"))

(define thorn.memo.enable-with
  Depth Late Capacity ->
    (do (if (or (trap-error (do (value thorn.memo.compiler) true) (/. E false))
                 (trap-error (do (value thorn.memo.search) true) (/. E false)))
             (error "already enabled") skip)
         (set thorn.scan.active false)
         (set thorn.scan.original (shen-jit.function thorn.running-F))
         (set thorn.memo.loaded false)
         (set thorn.memo.predicates auto)
         (thorn.memo.configure Depth Late Capacity)
         (set thorn.memo.cache [])
         (set thorn.memo.compiler (shen-jit.function kb->))
         (set thorn.memo.specialized (thorn.memo.special (ps kb->)))
         (eval-kl (protect [defun kb-> [Ps] [thorn.memo.database Ps]]))))

(define thorn.memo.eligible?
  P -> (thorn.scan.eligible? P) where (not (value thorn.memo.ready))
  P -> (and (value thorn.memo.ready) (thorn.memo.mode?)
            (shen-jit.same? (value thorn.memo.entry) (shen-jit.function (value thorn.memo.target)))
            (thorn.memo.form? P (value thorn.memo.target))))

\\ Only validated queries may use the shortcuts. Cache allocation is
\\ independent of this guard and only needed for positive capacity.
(define thorn.memo.query
  P -> (let Active (set thorn.scan.active (trap-error (thorn.memo.eligible? P) (/. E false)))
            _ (if (and Active (> (value thorn.memo.capacity) 0)) (thorn.memo.reset) skip)
            Search (value thorn.memo.search)
            Result (trap-error (Search P)
                      (/. E (do (thorn.memo.release) (simple-error (error-to-string E)))))
            _ (thorn.memo.release)
         Result))

(define thorn.memo.install
  -> (do (thorn.memo.select)
         (if (> (value thorn.memo.capacity) 0) (thorn.memo.wrap (ps (value thorn.memo.target))) skip)
         (set thorn.memo.entry (shen-jit.function (value thorn.memo.target)))
         (set thorn.memo.ready true)))

\\ Read the whole file as load does, so
\\ arities and macro expansion are settled before the database is built.
\\ Only the top-level query suffix is delayed. Its arguments, including
\\ calls to theorem constructors, must also wait until the program runs.
(define thorn.program.queries?
  [] -> true
  [[<-kb Goal] | Rest] -> (and (= 0 (occurrences <-kb Goal)) (thorn.program.queries? Rest))
  _ -> false)

(define thorn.program.split
  [] _ -> (error "expected a final sequence of <-kb queries")
  [[<-kb Goal] | Tail] Prefix ->
    [(reverse Prefix) | [[<-kb Goal] | Tail]]
    where (thorn.program.queries? [[<-kb Goal] | Tail])
  [[<-kb | _] | _] _ -> (error "expected only unary <-kb queries after the first query")
  [Form | Tail] Prefix -> (thorn.program.split Tail [Form | Prefix])
    where (= 0 (occurrences <-kb Form))
  _ _ -> (error "expected top-level <-kb queries"))

\\ Keep the call to <-kb in a named function. Closed builds can then
\\ attribute computed predicate names to the prover, separate from any
\\ dynamic calls in a user-supplied theorem constructor.
(define thorn.program.query
  Form -> (let Code (shen.shen->kl Form)
            (if (and (= <-kb (hd Code)) (= 1 (occurrences <-kb Code)))
                (eval-kl [freeze (hd (tl Code))])
                (error "expected a single top-level <-kb query"))))

(define thorn.program.run
  [] -> done
  [Query | Rest] -> (do (output "~S~%" (<-kb (thaw Query))) (thorn.program.run Rest)))

\\ Closed images discard lambda forms. Record the replacement only
\\ when kernel dispatch itself creates it. A theorem constructor can
\\ inspect the property or install its own form before the first call.
(define thorn.program.remember
  F Form [F N _ | Entry] -> [F N Form | Entry]
  _ _ Other -> Other)

(define thorn.program.lookup
  F -> (fn F) where (<= (arity F) 9)
  F -> (let Current (trap-error (get F shen.lambda-form (value *property-vector*)) (/. E []))
         (if (= Current [])
             (let Form (fn F)
                  _ (set thorn.scan.entries
                       (map (thorn.program.remember F Form) (value thorn.scan.entries)))
               Form)
             Current)))

(define thorn.program.prepare
  -> (if (and (cons? (value thorn.scan.entries))
              (shen-jit.same? (value thorn.scan.original) (shen-jit.function thorn.running-F)))
         (eval-kl (subst thorn.program.lookup fn (ps thorn.running-F))) skip))

(define thorn.program.main
  -> (thorn.program.run (value thorn.program.queries)))

\\ running-F calls a database predicate by name. Identity and arity
\\ checks also use database names. The closed builder tracks computed
\\ names through arguments up to the caller supplying a compound goal.
(define thorn.program.dispatch
  \\ Tautologies can leave names without definitions in *predicates*.
  F -> [] where (trap-error (do (shen-jit.function F) false) (/. E true))
  F -> [[thorn.program.lookup F] [thorn.scan.current? F] [thorn.running-F F] [thorn.memo.eligible? F] [thorn.scan.eligible? F]
        [thorn.scan.form? F] [thorn.memo.query F] [<-kb F] [thorn.program.run F]])

(define thorn.program.readable?
  Path -> (trap-error (do (close (open Path in)) true) (/. E false)))

(define thorn.program.build
  Source Target Closed ->
    (let Parts (thorn.program.split (read-file Source) [])
         _ (shen.load-help false (hd Parts))
         _ (set thorn.program.queries (map (fn thorn.program.query) (tl Parts)))
      (cases (thorn.program.readable? Target) (error "setup created the output file")
             (not Closed) (shen-jit.save-executable Target thorn.program.main)
             (not (value thorn.memo.loaded)) (error "closed THORN programs require a database")
             true (do (thorn.program.prepare)
                      (shen-jit.save-closed Target thorn.program.main
                        [[] (mapcan (fn thorn.program.dispatch) (value thorn.*predicates*))]))))
    where (and (not (= Source Target)) (not (thorn.program.readable? Target))
               (not (value thorn.memo.loaded)) (not (value shen.*tc*)))
  _ _ _ -> (error "expected a fresh untyped prover and a new output file"))

(define thorn.compile
  Source Target -> (thorn.program.build Source Target false))

(define thorn.compile-closed
  Source Target -> (thorn.program.build Source Target true))
