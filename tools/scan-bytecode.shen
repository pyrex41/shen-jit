\\ CFG-aware bytecode scanner over lib/datalog.shen for optimization and correctness reviews.
\\ A module, tools/scan-bytecode.shenmod: -m tools/scan-bytecode.shenmod loads it and datalog.
\\
\\ Static analysis contract (sound over-approximation, not an exact VM interpreter):
\\   - One uniform binding rule across CFG successors, loops, fallthrough, and call reachability:
\\       * Confirmed / resolved: intra-procedural bytecode (loop/again, local prims, attempted
\\         calls) plus sealed calls whose binding is established by a complete load set
\\         (analyze-closed-codes, analyze-sbc-files, analyze-stage0, keyed by outer defun name).
\\       * Uncertain / candidate: mutable open calls (call / tail-call), sealed calls outside a
\\         closed load set, direct foreign calls (float-call1/2/3), and computed calls
\\         (call-value / tail-call-value / shen-jit.apply). They never confirm loops, prune
\\         fallthrough, or enter callees in fn-reaches / fn-reaches-prims. Instead,
\\         fn-reaches-unresolved exposes every site where confirmed traversal stopped (even across
\\         confirmed callees), and fn-complete? reports whether an analyzed function's confirmed
\\         reachability is complete.
\\       * Possible / candidate-body queries (possible-loops, possible-loop-heads,
\\         fn-possible-reaches, fn-possible-reaches-prims, fn-possible-unresolved) also traverse
\\         uncertain Shen calls whose arity matches a supplied candidate body (never entering Shen
\\         bodies for direct foreign float-calls), while keeping every reachable uncertain or
\\         missing site visible in fn-possible-unresolved.
\\   - Confirmed loops (scan.loop-heads, scan.cycle-*, scan.inner-loops, scan.entry-inner-loops):
\\     explicit register loops (loop/again) and closed-load-set tail-call-sealed back-edges.
\\     Whole-cycle classification: any cycle requiring at least one uncertain edge leaves all of
\\     its non-confirmed heads in possible-loop-heads (counted once per distinct head in summaries)
\\     and retains all supporting sites and call kinds in possible-loops.
\\     Self-loop labels are -1 (PC 0) and -2 (secondary entry).
\\   - Control flow uses per-entry forward dataflow over a 3-bit Boolean guard lattice
\\     {true, false, non-bool}; other dynamic predicates remain conservatively over-approximated.
\\   - Installed vs. re-lowered code: scan.analyze-fns and scan.report-fns call (shen-jit.code F),
\\     which re-lowers saved KLambda against current definitions rather than reading installed
\\     machine code. For exact reviews of installed bytecode after later redefinitions, capture
\\     (nth 3 (shen-jit.code F)) at definition time for scan.analyze-codes.
\\
\\ Usage:
\\   SHEN_JIT_SEAL=1 build/shen-jit eval -e '(optimise +)' -m buffer -m tools/scan-bytecode.shenmod \
\\     -e '(tc +)' -l tests/buffer_loop.shen -e '(tc -)' \
\\     -e '(scan.report-fns [buffer-loop.sum buffer-loop.with-ends])'
\\   SHEN_JIT_PATH=lib build/shen-jit eval -m buffer -m tools/scan-bytecode.shenmod \
\\     -e '(scan.report-fns [buffer.u8 buffer.check])'
\\   build/shen-jit eval -m tools/scan-bytecode.shenmod \
\\     -e '(scan.report-stage0 "build/stage0")'
\\   build/shen-jit eval -m tools/scan-bytecode.shenmod \
\\     -e '(scan.report-sbc "build/stage0/shen-jit.sbc")'

(shen.x.namespace scan
  (use datalog)
  (use shen-jit)
  (import datalog defdatalog)
  (externals [!= <-- again any call call-sealed call-value capture closure code computed const defun
    done entry exception float-box float-call1 float-call2 float-call3 float-move float-unless<
    float-unless<= float-unless= float-unless> float-unless>= inline integer jump jump-if-false
    jump-unless-entry label loop move pop-handler prim push-handler raise-cond relation return
    return-float return-word rule simple-error skip symbol tail-call tail-call-sealed
    tail-call-value var vec-move word-box word-move word-unless-u< word-unless-u<= word-unless-u>
    word-unless-u>= word-unless< word-unless<= word-unless= word-unless> word-unless>=])
  (export analyze-closed-codes analyze-codes analyze-fns analyze-sbc analyze-sbc-files
    analyze-sbc-string analyze-stage0 cycle-calls cycle-computed cycle-ops cycle-pcs cycle-prims
    entry-inner-loops fn-calls fn-complete? fn-inlined fn-possible-reaches
    fn-possible-reaches-prims fn-possible-unresolved fn-prims fn-reaches fn-reaches-prims
    fn-reaches-unresolved fn-unresolved-sealed inner-loops loop-heads open-calls
    possible-loop-heads possible-loops report-fns report-sbc report-stage0 sbc-codes
    sbc-read-string summary-string unresolved-sealed)

\\ ---------------------------------------------------------------------------
\\ Datalog program: exact loop back-edge cycles reachable from function entry
\\ (excluding paths that end at return, non-self tail-call, or unhandled
\\ simple-error / raise-cond, while following inner back-edges even when first
\\ entered via an inner again) and call graph. Named calls, computed calls
\\ (call-value / tail-call-value) and primitives stay in separate relations.

(defdatalog cfg
  (relation inst [symbol integer symbol])
  (relation real-op [symbol integer])
  (relation entry-point [symbol integer integer])
  (relation entry-edge [symbol integer integer integer])
  (relation entry-back-edge [symbol integer integer integer integer integer symbol])
  (relation maybe-back-edge [symbol integer integer integer integer integer symbol])
  (relation has-maybe-back [symbol])
  (relation all-back-edge [symbol integer integer integer integer integer symbol])
  (relation step [symbol integer integer integer integer])
  (relation maybe-step [symbol integer integer integer integer])
  (relation maybe-reach-state [symbol integer integer integer])
  (relation maybe-entry-loop [symbol integer integer integer])
  (relation maybe-state-head [symbol integer integer integer])
  (relation maybe-reach-without [symbol integer integer integer integer integer])
  (relation maybe-strictly-dom [symbol integer integer integer integer integer])
  (relation maybe-outer-head [symbol integer integer integer])
  (relation maybe-can-follow [symbol integer integer integer])
  (relation maybe-from-loop [symbol integer integer integer integer])
  (relation maybe-to-again [symbol integer integer integer integer])
  (relation maybe-entry-on-cycle [symbol integer integer integer integer])
  (relation maybe-active-loop [symbol integer integer])
  (relation possible-loop-site [symbol integer integer integer symbol])
  (relation possible-loop-head [symbol integer integer])
  (relation loop-head [symbol integer integer])
  (relation entry-loop [symbol integer integer integer])
  (relation state-head [symbol integer integer integer])
  (relation reach-state [symbol integer integer integer])
  (relation reach-from-entry [symbol integer integer])
  (relation reachable [symbol integer])
  (relation reach-without [symbol integer integer integer integer integer])
  (relation strictly-dom [symbol integer integer integer integer integer])
  (relation outer-head [symbol integer integer integer])
  (relation can-follow [symbol integer integer integer])
  (relation from-loop [symbol integer integer integer integer])
  (relation to-again [symbol integer integer integer integer])
  (relation entry-on-cycle [symbol integer integer integer integer])
  (relation on-cycle [symbol integer integer])
  (relation entry-active-loop [symbol integer integer integer integer])
  (relation active-loop [symbol integer integer])
  (relation entry-inner-loop [symbol integer integer integer])
  (relation any-inner-loop [symbol integer integer])
  (relation any-inner-reach [symbol integer integer])
  (relation inner-loop [symbol integer integer])
  (relation inlined [symbol integer symbol])
  (relation named-call [symbol integer symbol symbol integer])
  (relation computed-call [symbol integer symbol])
  (relation prim-site [symbol integer symbol])
  (relation cycle-op [symbol integer integer symbol])
  (relation cycle-call [symbol integer integer symbol symbol])
  (relation cycle-computed [symbol integer integer symbol])
  (relation cycle-prim [symbol integer integer symbol])
  (relation calls [symbol symbol])
  (relation live-call [symbol integer symbol symbol integer])
  (relation live-inlined [symbol symbol])
  (relation live-prim [symbol symbol])
  (relation live-prim-site [symbol integer symbol])
  (relation closed-sealed [symbol])
  (relation sealed-site [symbol integer symbol symbol])
  (relation unresolved-sealed [symbol integer symbol symbol])
  (relation entry-call-site [symbol integer integer symbol symbol integer])
  (relation entry-computed-site [symbol integer integer symbol])
  (relation entry-call [symbol integer symbol integer])
  (relation entry-prim [symbol integer symbol])
  (relation confirmed-site-ok [symbol integer integer])
  (relation entry-uncertain-site [symbol integer integer symbol symbol])
  (relation resolvable-call [symbol integer symbol integer])
  (relation enters-entry [symbol symbol integer])
  (relation reaches [symbol symbol])
  (relation reaches-prim [symbol symbol])
  (relation reaches-unresolved [symbol symbol integer symbol symbol])
  (relation possible-call [symbol integer symbol integer])
  (relation possible-enters [symbol symbol integer])
  (relation possible-reaches [symbol symbol])
  (relation possible-reaches-prim [symbol symbol])
  (relation possible-reaches-unresolved [symbol symbol integer symbol symbol])

  (rule (step F N U N V) <-- (entry-edge F N U V))
  (rule (step F N1 U N2 V) <-- (entry-back-edge F N1 L U N2 V Kind))

  (rule (reach-state F N N E) <-- (entry-point F N E) (inst F E Op))
  (rule (reach-state F StartN N2 V) <-- (reach-state F StartN N1 U) (step F N1 U N2 V))
  (rule (reach-from-entry F StartN Pc) <-- (reach-state F StartN CurN Pc))
  (rule (reachable F Pc) <-- (reach-from-entry F StartN Pc))

  (rule (entry-loop F L N H) <-- (entry-back-edge F N1 L Pc N H tail-call-sealed))
  (rule (state-head F L CurN H) <-- (reach-state F StartN CurN H) (loop-head F L H))
  (rule (state-head F L CurN H) <-- (reach-state F StartN CurN H) (entry-loop F L CurN H))

  \\ Control-flow dominance over (Entry, PC) states establishes loop nesting independently of layout.
  (rule (reach-without F StartN Hn H StartN E)
    <-- (entry-point F StartN E) (state-head F L Hn H) (!= StartN Hn))
  (rule (reach-without F StartN Hn H StartN E)
    <-- (entry-point F StartN E) (state-head F L Hn H) (!= E H))
  (rule (reach-without F StartN Hn H N2 V)
    <-- (reach-without F StartN Hn H N1 U) (step F N1 U N2 V) (!= N2 Hn))
  (rule (reach-without F StartN Hn H N2 V)
    <-- (reach-without F StartN Hn H N1 U) (step F N1 U N2 V) (!= V H))
  (rule (strictly-dom F StartN N1 H1 N2 H2)
    <-- (state-head F L1 N1 H1) (state-head F L2 N2 H2)
        (reach-state F StartN N1 H1) (reach-state F StartN N2 H2)
        (!= N1 N2) (not (reach-without F StartN N1 H1 N2 H2)))
  (rule (strictly-dom F StartN N1 H1 N2 H2)
    <-- (state-head F L1 N1 H1) (state-head F L2 N2 H2)
        (reach-state F StartN N1 H1) (reach-state F StartN N2 H2)
        (!= H1 H2) (not (reach-without F StartN N1 H1 N2 H2)))
  (rule (outer-head F StartN L1 L2)
    <-- (state-head F L1 N1 H1) (state-head F L2 N2 H2) (strictly-dom F StartN N1 H1 N2 H2))
  (rule (outer-head F StartN L1 L2)
    <-- (entry-point F StartN E) (state-head F L1 N H) (state-head F L2 N H) (< L1 L2))
  (rule (can-follow F StartN L1 L2)
    <-- (entry-point F StartN E) (state-head F L1 N1 H1) (state-head F L2 N2 H2)
        (!= L1 L2) (not (outer-head F StartN L2 L1)))

  (rule (from-loop F StartN L CurN Pc) <-- (reach-state F StartN CurN Pc) (state-head F L CurN Pc))
  (rule (from-loop F StartN L CurN Next) <-- (from-loop F StartN L CurN Pc) (entry-edge F CurN Pc Next))
  (rule (from-loop F StartN L N2 V)
    <-- (from-loop F StartN L N1 U) (can-follow F StartN L L2) (entry-back-edge F N1 L2 U N2 V Kind))

  (rule (to-again F StartN L CurN Pc)
    <-- (reach-state F StartN CurN Pc) (entry-back-edge F CurN L Pc N2 V Kind))
  (rule (to-again F StartN L CurN Prev) <-- (to-again F StartN L CurN Pc) (entry-edge F CurN Prev Pc))
  (rule (to-again F StartN L N1 U)
    <-- (to-again F StartN L N2 V) (can-follow F StartN L L2) (entry-back-edge F N1 L2 U N2 V Kind))

  (rule (entry-on-cycle F StartN L CurN Pc)
    <-- (from-loop F StartN L CurN Pc) (to-again F StartN L CurN Pc))
  (rule (on-cycle F L Pc) <-- (entry-on-cycle F StartN L CurN Pc))
  (rule (entry-active-loop F StartN L CurN H)
    <-- (state-head F L CurN H) (entry-on-cycle F StartN L CurN H))
  (rule (active-loop F L H) <-- (entry-active-loop F StartN L CurN H))

  \\ Possible-loop classification uses the exact same dominance and enclosing-loop nesting rules
  \\ as confirmed loops on the graph where candidate self/entry tail calls resolve to their
  \\ supplied entries (gated on has-maybe-back so functions with no uncertain back-edges pay zero
  \\ cost). A head is possible iff it would qualify as a confirmed active-loop under those edges
  \\ and is not already confirmed.
  (rule (has-maybe-back F) <-- (maybe-back-edge F N1 L Pc N2 V Kind))
  (rule (all-back-edge F N1 L Pc N2 V Kind) <-- (has-maybe-back F) (entry-back-edge F N1 L Pc N2 V Kind))
  (rule (all-back-edge F N1 L Pc N2 V Kind) <-- (maybe-back-edge F N1 L Pc N2 V Kind))
  (rule (maybe-step F N U N V) <-- (has-maybe-back F) (entry-edge F N U V))
  (rule (maybe-step F N1 U N2 V) <-- (all-back-edge F N1 L U N2 V Kind))
  (rule (maybe-reach-state F N N E) <-- (has-maybe-back F) (entry-point F N E) (inst F E Op))
  (rule (maybe-reach-state F StartN N2 V) <-- (maybe-reach-state F StartN N1 U) (maybe-step F N1 U N2 V))

  (rule (maybe-entry-loop F L N H) <-- (all-back-edge F N1 L Pc N H tail-call))
  (rule (maybe-entry-loop F L N H) <-- (all-back-edge F N1 L Pc N H tail-call-sealed))
  (rule (maybe-state-head F L CurN H) <-- (maybe-reach-state F StartN CurN H) (loop-head F L H))
  (rule (maybe-state-head F L CurN H) <-- (maybe-reach-state F StartN CurN H) (maybe-entry-loop F L CurN H))

  (rule (maybe-reach-without F StartN Hn H StartN E)
    <-- (has-maybe-back F) (entry-point F StartN E) (maybe-state-head F L Hn H) (!= StartN Hn))
  (rule (maybe-reach-without F StartN Hn H StartN E)
    <-- (has-maybe-back F) (entry-point F StartN E) (maybe-state-head F L Hn H) (!= E H))
  (rule (maybe-reach-without F StartN Hn H N2 V)
    <-- (maybe-reach-without F StartN Hn H N1 U) (maybe-step F N1 U N2 V) (!= N2 Hn))
  (rule (maybe-reach-without F StartN Hn H N2 V)
    <-- (maybe-reach-without F StartN Hn H N1 U) (maybe-step F N1 U N2 V) (!= V H))
  (rule (maybe-strictly-dom F StartN N1 H1 N2 H2)
    <-- (maybe-state-head F L1 N1 H1) (maybe-state-head F L2 N2 H2)
        (maybe-reach-state F StartN N1 H1) (maybe-reach-state F StartN N2 H2)
        (!= N1 N2) (not (maybe-reach-without F StartN N1 H1 N2 H2)))
  (rule (maybe-strictly-dom F StartN N1 H1 N2 H2)
    <-- (maybe-state-head F L1 N1 H1) (maybe-state-head F L2 N2 H2)
        (maybe-reach-state F StartN N1 H1) (maybe-reach-state F StartN N2 H2)
        (!= H1 H2) (not (maybe-reach-without F StartN N1 H1 N2 H2)))
  (rule (maybe-outer-head F StartN L1 L2)
    <-- (maybe-state-head F L1 N1 H1) (maybe-state-head F L2 N2 H2) (maybe-strictly-dom F StartN N1 H1 N2 H2))
  (rule (maybe-outer-head F StartN L1 L2)
    <-- (has-maybe-back F) (entry-point F StartN E) (maybe-state-head F L1 N H) (maybe-state-head F L2 N H) (< L1 L2))
  (rule (maybe-can-follow F StartN L1 L2)
    <-- (has-maybe-back F) (entry-point F StartN E) (maybe-state-head F L1 N1 H1) (maybe-state-head F L2 N2 H2)
        (!= L1 L2) (not (maybe-outer-head F StartN L2 L1)))

  (rule (maybe-from-loop F StartN L CurN Pc) <-- (maybe-reach-state F StartN CurN Pc) (maybe-state-head F L CurN Pc))
  (rule (maybe-from-loop F StartN L CurN Next) <-- (maybe-from-loop F StartN L CurN Pc) (entry-edge F CurN Pc Next))
  (rule (maybe-from-loop F StartN L N2 V)
    <-- (maybe-from-loop F StartN L N1 U) (maybe-can-follow F StartN L L2) (all-back-edge F N1 L2 U N2 V Kind))

  (rule (maybe-to-again F StartN L CurN Pc)
    <-- (maybe-reach-state F StartN CurN Pc) (all-back-edge F CurN L Pc N2 V Kind))
  (rule (maybe-to-again F StartN L CurN Prev) <-- (maybe-to-again F StartN L CurN Pc) (entry-edge F CurN Prev Pc))
  (rule (maybe-to-again F StartN L N1 U)
    <-- (maybe-to-again F StartN L N2 V) (maybe-can-follow F StartN L L2) (all-back-edge F N1 L2 U N2 V Kind))

  (rule (maybe-entry-on-cycle F StartN L CurN Pc)
    <-- (maybe-from-loop F StartN L CurN Pc) (maybe-to-again F StartN L CurN Pc))
  (rule (maybe-active-loop F L H)
    <-- (maybe-state-head F L CurN H) (maybe-entry-on-cycle F StartN L CurN H))
  (rule (possible-loop-site F L H Pc Kind)
    <-- (maybe-entry-on-cycle F StartN L CurN Pc) (all-back-edge F CurN L Pc N2 H Kind)
        (maybe-active-loop F L H) (not (active-loop F L H)))
  (rule (possible-loop-head F L H) <-- (possible-loop-site F L H Pc Kind))
  (rule (entry-inner-loop F StartN L1 L2)
    <-- (entry-active-loop F StartN L1 N1 H1) (entry-active-loop F StartN L2 N2 H2)
        (outer-head F StartN L1 L2) (entry-on-cycle F StartN L1 N2 H2))
  (rule (any-inner-loop F L1 L2) <-- (entry-inner-loop F StartN L1 L2))
  (rule (any-inner-reach F L1 L2) <-- (any-inner-loop F L1 L2))
  (rule (any-inner-reach F L1 L3) <-- (any-inner-loop F L1 L2) (any-inner-reach F L2 L3))
  (rule (inner-loop F L1 L2) <-- (any-inner-loop F L1 L2) (not (any-inner-reach F L2 L1)))

  (rule (cycle-op F L Pc Op) <-- (on-cycle F L Pc) (real-op F Pc) (inst F Pc Op))
  (rule (cycle-call F L Pc Callee Kind) <-- (on-cycle F L Pc) (named-call F Pc Callee Kind N))
  (rule (cycle-computed F L Pc Kind) <-- (on-cycle F L Pc) (computed-call F Pc Kind))
  (rule (cycle-prim F L Pc Op) <-- (on-cycle F L Pc) (prim-site F Pc Op))

  (rule (live-call F Pc G Kind N) <-- (reachable F Pc) (named-call F Pc G Kind N))
  (rule (live-inlined F G) <-- (reachable F Pc) (inlined F Pc G))
  (rule (calls F G) <-- (live-call F Pc G Kind N))
  (rule (live-prim-site F Pc P) <-- (reachable F Pc) (prim-site F Pc P))
  (rule (live-prim F P) <-- (live-prim-site F Pc P))

  (rule (sealed-site F Pc G call-sealed) <-- (live-call F Pc G call-sealed M))
  (rule (sealed-site F Pc G tail-call-sealed) <-- (live-call F Pc G tail-call-sealed M))
  (rule (unresolved-sealed F Pc G Kind) <-- (sealed-site F Pc G Kind) (not (closed-sealed G)))

  (rule (entry-call-site F N Pc G Kind M) <-- (reach-from-entry F N Pc) (named-call F Pc G Kind M))
  (rule (entry-computed-site F N Pc Kind) <-- (reach-from-entry F N Pc) (computed-call F Pc Kind))
  (rule (entry-call F N G M) <-- (entry-call-site F N Pc G Kind M))
  (rule (entry-prim F N P) <-- (reach-from-entry F N Pc) (prim-site F Pc P))

  \\ Confirmed inter-procedural resolution: closed-load-set sealed Shen bindings only.
  \\ Direct foreign float-call1/2/3 invoke C functions (never Shen code bodies) and stay opaque.
  (rule (confirmed-site-ok F N Pc) <-- (entry-call-site F N Pc G call-sealed M) (closed-sealed G))
  (rule (confirmed-site-ok F N Pc) <-- (entry-call-site F N Pc G tail-call-sealed M) (closed-sealed G))
  (rule (resolvable-call F N G M) <-- (entry-call-site F N Pc G Kind M) (confirmed-site-ok F N Pc))
  (rule (enters-entry F G M) <-- (resolvable-call F N G M) (entry-point G M E))
  (rule (enters-entry F H K) <-- (enters-entry F G M) (resolvable-call G M H K) (entry-point H K E))
  (rule (reaches F G) <-- (calls F G))
  (rule (reaches F H) <-- (enters-entry F G M) (entry-call G M H K))
  (rule (reaches-prim F P) <-- (live-prim F P))
  (rule (reaches-prim F P) <-- (enters-entry F G M) (entry-prim G M P))

  \\ Uncertain/opaque call sites: open calls, unresolved sealed calls, foreign float-calls,
  \\ and computed calls (call-value, tail-call-value, shen-jit.apply).
  (rule (entry-uncertain-site F N Pc G Kind)
    <-- (entry-call-site F N Pc G Kind M) (not (confirmed-site-ok F N Pc)))
  (rule (entry-uncertain-site F N Pc computed Kind)
    <-- (entry-computed-site F N Pc Kind))

  \\ Propagate confirmed stopping sites upstream so callers can check completeness.
  (rule (reaches-unresolved F F Pc G Kind) <-- (entry-uncertain-site F N Pc G Kind))
  (rule (reaches-unresolved F SiteFn Pc G Kind)
    <-- (enters-entry F SiteFn M) (entry-uncertain-site SiteFn M Pc G Kind))

  \\ Candidate-body reachability: follows arity-matching supplied Shen callees (confirmed sealed,
  \\ unresolved sealed, or open), matching possible-loops, never entering Shen bodies for direct
  \\ foreign float-calls, while keeping every reachable uncertain or missing site discoverable
  \\ upstream in possible-reaches-unresolved.
  (rule (possible-call F N G M) <-- (entry-call-site F N Pc G call M) (entry-point G M E))
  (rule (possible-call F N G M) <-- (entry-call-site F N Pc G tail-call M) (entry-point G M E))
  (rule (possible-call F N G M) <-- (entry-call-site F N Pc G call-sealed M) (entry-point G M E))
  (rule (possible-call F N G M) <-- (entry-call-site F N Pc G tail-call-sealed M) (entry-point G M E))
  (rule (possible-enters F G M) <-- (possible-call F N G M) (entry-point G M E))
  (rule (possible-enters F H K) <-- (possible-enters F G M) (possible-call G M H K) (entry-point H K E))
  (rule (possible-reaches F G) <-- (calls F G))
  (rule (possible-reaches F H) <-- (possible-enters F G M) (entry-call G M H K))
  (rule (possible-reaches-prim F P) <-- (live-prim F P))
  (rule (possible-reaches-prim F P) <-- (possible-enters F G M) (entry-prim G M P))
  (rule (possible-reaches-unresolved F F Pc G Kind) <-- (entry-uncertain-site F N Pc G Kind))
  (rule (possible-reaches-unresolved F SiteFn Pc G Kind)
    <-- (possible-enters F SiteFn M) (entry-uncertain-site SiteFn M Pc G Kind)))

\\ ---------------------------------------------------------------------------
\\ CFG extraction from code objects: [code Name Arity FrameSize Constants Insns Codes ...]
\\ Analyzes each top-level code object (not nested closures).

(define branch-target
  [jump-if-false _ L] -> [L]
  [jump-unless-entry _ _ L] -> [L]
  [Op _ _ L] -> [L] where (element? Op [float-unless< float-unless> float-unless<= float-unless>= float-unless=
                                        word-unless< word-unless> word-unless<= word-unless>= word-unless=
                                        word-unless-u< word-unless-u> word-unless-u<= word-unless-u>=])
  _ -> [])

(define terminator?
  [Op | _] -> (element? Op [return return-float return-word tail-call tail-call-sealed tail-call-value]))

\\ Entries of a code object as [Arity TargetPc LoopId] triples: primary entry at PC 0 (-1),
\\ and an optional secondary entry at [entry N L] (-2).
(define code-entries
  _ [] _ -> []
  Arity [[entry EntryN L] | _] Map
  -> (let Ep (label-pc L Map)
       (if (>= Ep 0) [[Arity 0 -1] [EntryN Ep -2]] [[Arity 0 -1]]))
  Arity _ _ -> [[Arity 0 -1]])

(define lookup-entry
  _ [] -> []
  N [[N TargetPc LoopId] | _] -> [N TargetPc LoopId]
  N [_ | More] -> (lookup-entry N More))

(define closed-lookup
  _ [] -> []
  G ClosedArities -> (shen-jit.dict-find ClosedArities G))

(define closed-known?
  G ClosedArities -> (cons? (closed-lookup G ClosedArities)))

(define closed-arity-mismatch?
  G N ClosedArities -> (let E (closed-lookup G ClosedArities)
                         (and (cons? E) (not (element? N (tl E))))))

\\ Confirmed self-loop back-edges: only same-name tail-call-sealed when F's sealed binding is
\\ established by a closed load set. Open tail-call and unresolved tail-call-sealed are tracked
\\ separately as possible self-recursion (possible-self-target / possible-loop).
(define confirmed-self-target
  F Entries ClosedArities [tail-call-sealed _ F N]
  -> (if (closed-known? F ClosedArities) (lookup-entry N Entries) [])
  _ _ _ _ -> [])

(define possible-self-target
  F Entries _ [tail-call _ F N]
  -> (let T (lookup-entry N Entries) (if (cons? T) [tail-call | T] []))
  F Entries ClosedArities [tail-call-sealed _ F N]
  -> (if (closed-known? F ClosedArities)
         []
         (let T (lookup-entry N Entries) (if (cons? T) [tail-call-sealed | T] [])))
  _ _ _ _ -> [])

\\ Stop normal fallthrough for unconditional raisers and sealed calls whose resolved target in a
\\ closed load set does not accept the supplied argument count. Open calls and unresolved sealed
\\ calls keep their normal fallthrough because their runtime target arity is uncertain.
(define always-raises?
  [prim _ Op | _] _ -> (element? Op [simple-error raise-cond])
  [call-sealed _ _ G N] ClosedArities -> (closed-arity-mismatch? G N ClosedArities)
  _ _ -> false)

(define non-raising-op?
  Op -> (element? Op [label inline loop again jump move const capture word-move float-move
                      vec-move push-handler pop-handler exception entry jump-unless-entry
                      return return-float return-word]))

\\ Primitives that neither allocate heap memory nor raise a Shen error on any input.
(define total-prim?
  Op -> (element? Op [= number? cons? string? absvector? char-stream? shen-jit.same?
                      shen-jit.fixnum? shen-jit.symbol? shen-jit.symbol-kind shen-jit.tagged?
                      shen-jit.vector? shen-jit.integer? shen-jit.bytes? shen-jit.pvar?
                      shen-jit.pointer? shen-jit.quiet? shen-jit.sealed? shen-jit.arity?
                      shen-jit.inlined? shen-jit.errno shen-jit.c-errno]))

\\ Primitives whose normal return value is always a Boolean.
(define boolean-prim?
  Op -> (element? Op [= < > <= >= number? cons? string? absvector? char-stream? shen-jit.same?
                      shen-jit.fixnum? shen-jit.symbol? shen-jit.tagged? shen-jit.vector?
                      shen-jit.integer? shen-jit.bytes? shen-jit.pvar? shen-jit.pointer?
                      shen-jit.quiet? shen-jit.sealed? shen-jit.arity? shen-jit.inlined?]))

\\ Primitives whose normal return value is never a Boolean.
(define non-bool-prim?
  Op -> (element? Op [+ - * / cons cn pos tlstr str n->string string->n absvector
                      shen-jit.absvector3 shen-jit.filled-vector shen-jit.symbol-kind
                      shen-jit.errno shen-jit.c-errno shen-jit.bytes shen-jit.string->bytes
                      shen-jit.bytes-length shen-jit.u8 shen-jit.u16 shen-jit.u32
                      shen-jit.s32 shen-jit.s64 shen-jit.f32 shen-jit.f64]))

\\ 3-bit powerset lattice for possible outcomes at jump-if-false:
\\   1 = true, 2 = false, 4 = non-bool (raises); 7 = any (absent from map).
\\ Joining two paths is bitwise OR, preserving {true, non-bool} = 5 and {false, non-bool} = 6.
(define const-mask
  K Consts -> (if (and (>= K 0) (< K (length Consts)))
                  (let V (nth (+ K 1) Consts)
                    (cases (= V true) 1
                           (= V false) 2
                           true 4))
                  7))

(define lookup-mask
  _ [] -> 7
  S [[S | M] | _] -> M
  S [_ | Bs] -> (lookup-mask S Bs))

(define operand-mask
  [const K] _ Consts -> (const-mask K Consts)
  S Masks _ -> (lookup-mask S Masks))

(define drop-slot
  _ [] -> []
  S [[S | _] | Bs] -> (drop-slot S Bs)
  S [X | Bs] -> [X | (drop-slot S Bs)])

(define drop-from
  _ [] -> []
  A [[S | _] | Bs] -> (drop-from A Bs) where (>= S A)
  A [X | Bs] -> [X | (drop-from A Bs)])

(define set-mask
  S 7 Masks -> (drop-slot S Masks)
  S M Masks -> [[S | M] | (drop-slot S Masks)])

(define join-masks
  [] _ -> []
  [[S | M1] | Ss] M2s
  -> (let J (shen-jit.bit-or M1 (lookup-mask S M2s))
       (if (= J 7)
           (join-masks Ss M2s)
           [[S | J] | (join-masks Ss M2s)])))

(define step-masks
  [const D K] Masks Consts -> (set-mask D (const-mask K Consts) Masks)
  [move D S] Masks _ -> (set-mask D (lookup-mask S Masks) Masks)
  [prim D Op | _] Masks _ -> (cases (boolean-prim? Op) (set-mask D 3 Masks)
                                    (non-bool-prim? Op) (set-mask D 4 Masks)
                                    true (drop-slot D Masks))
  [call D A _ _] Masks _ -> (drop-slot D (drop-from A Masks))
  [call-sealed D A _ _] Masks _ -> (drop-slot D (drop-from A Masks))
  [call-value D A _] Masks _ -> (drop-slot D (drop-from A Masks))
  [Op D | _] Masks _ -> (set-mask D 4 Masks) where (element? Op [closure word-box float-box])
  [Op D | _] Masks _ -> (drop-slot D Masks) where (element? Op [capture exception])
  _ Masks _ -> Masks)

(define raise-masks
  [jump-if-false O _] Masks -> (if (integer? O) (set-mask O 4 Masks) Masks)
  [call _ A _ _] Masks -> (drop-from A Masks)
  [call-sealed _ A _ _] Masks -> (drop-from A Masks)
  [call-value _ A _] Masks -> (drop-from A Masks)
  _ Masks -> Masks)

\\ Zero-capture closures reuse a pre-built closure and never allocate; closures with captures,
\\ cons, and absvector3 allocate and can raise out of memory under a heap limit.
(define may-raise?
  [prim _ Op | _] _ _ -> (not (total-prim? Op))
  [closure _ _] _ _ -> false
  [closure | _] _ _ -> true
  [jump-if-false O _] Masks Consts -> (> (shen-jit.bit-and (operand-mask O Masks Consts) 4) 0)
  [Op | _] _ _ -> (not (non-raising-op? Op)))

(define pseudo-op?
  Op -> (element? Op [label inline loop again jump entry]))

(define label-map
  _ [] -> []
  Pc [[label L] | More] -> [[L | Pc] | (label-map (+ Pc 1) More)]
  Pc [[loop L] | More] -> [[L | Pc] | (label-map (+ Pc 1) More)]
  Pc [_ | More] -> (label-map (+ Pc 1) More))

(define label-pc
  L Map -> (let E (assoc L Map) (if (cons? E) (tl E) -1)))

(define call-facts
  F Pc [call _ _ G N] -> [[named-call F Pc G call N]]
  F Pc [call-sealed _ _ G N] -> [[named-call F Pc G call-sealed N]]
  F Pc [tail-call _ G N] -> [[named-call F Pc G tail-call N]]
  F Pc [tail-call-sealed _ G N] -> [[named-call F Pc G tail-call-sealed N]]
  F Pc [call-value _ _ _] -> [[computed-call F Pc call-value]]
  F Pc [tail-call-value _ _] -> [[computed-call F Pc tail-call-value]]
  F Pc [float-call1 _ G _] -> [[named-call F Pc G float-call1 1]]
  F Pc [float-call2 _ G _ _] -> [[named-call F Pc G float-call2 2]]
  F Pc [float-call3 _ G _ _ _] -> [[named-call F Pc G float-call3 3]]
  F Pc [prim _ shen-jit.apply | _] -> [[prim-site F Pc shen-jit.apply] [computed-call F Pc shen-jit.apply]]
  F Pc [prim _ Op | _] -> [[prim-site F Pc Op]]
  _ _ _ -> [])

(define step-handlers
  [push-handler L] Hs -> [L | Hs]
  [pop-handler] [_ | Hs] -> Hs
  _ Hs -> Hs)

(define fill-insns
  Vec _ [] -> Vec
  Vec Pc [I | More] -> (do (address-> Vec Pc I) (fill-insns Vec (+ Pc 1) More)))

(define fill-const
  Vec I N _ -> Vec where (>= I N)
  Vec I N Val -> (do (address-> Vec I Val) (fill-const Vec (+ I 1) N Val)))

(define propagate-to
  To _ _ _ States Work -> Work where (< To 0)
  To Masks Hs N States Work -> Work where (>= To N)
  To Masks Hs _ States Work
  -> (let Cur (<-address States To)
       (if (= Cur unreached)
           (do (address-> States To [Masks | Hs]) [To | Work])
           (let OldMasks (hd Cur)
                OldHs (tl Cur)
                Merged (join-masks OldMasks Masks)
                MergedHs (if (cons? OldHs) OldHs Hs)
             (if (or (not (= Merged OldMasks))
                     (and (empty? OldHs) (cons? Hs)))
                 (do (address-> States To [Merged | MergedHs]) [To | Work])
                 Work)))))

\\ Single source of truth for instruction successors, shared by run-flow and entry-cfg-facts.
\\ Accounts for entry arities, guard masks, active handlers, and resolved call targets.
(define insn-succs
  F Entries ClosedArities Pc N Map Consts Masks Hs I
  -> (let Op (hd I)
          Next (if (< (+ Pc 1) N) (+ Pc 1) -1)
          NextHs (step-handlers I Hs)
          RaiseS (if (and (cons? Hs) (may-raise? I Masks Consts))
                     (let Hpc (label-pc (hd Hs) Map)
                       (if (>= Hpc 0) [[raise Hpc (raise-masks I Masks) (tl Hs)]] []))
                     [])
          SelfT (confirmed-self-target F Entries ClosedArities I)
          MaybeT (possible-self-target F Entries ClosedArities I)
          NormalS (cases (= Op jump-if-false)
                           (let O (hd (tl I))
                                To (label-pc (hd (tl (tl I))) Map)
                                M (operand-mask O Masks Consts)
                                Fall (if (or (= (shen-jit.bit-and M 1) 0) (< Next 0))
                                         []
                                         [[normal Next (if (integer? O) (set-mask O 1 Masks) Masks) NextHs]])
                                Taken (if (or (= (shen-jit.bit-and M 2) 0) (< To 0))
                                          []
                                          [[normal To (if (integer? O) (set-mask O 2 Masks) Masks) NextHs]])
                             (append Fall Taken))
                         (= Op jump)
                           (let To (label-pc (hd (tl I)) Map)
                             (if (>= To 0) [[normal To (step-masks I Masks Consts) NextHs]] []))
                         (= Op again)
                           (let L (hd (tl I))
                                To (label-pc L Map)
                             (if (>= To 0) [[again-back L To (step-masks I Masks Consts) NextHs]] []))
                         (cons? SelfT)
                           [[tail-back (nth 3 SelfT) (nth 1 SelfT) (nth 2 SelfT) tail-call-sealed]]
                         (cons? MaybeT)
                           [[maybe-back (nth 4 MaybeT) (nth 2 MaybeT) (nth 3 MaybeT) (nth 1 MaybeT)]]
                         (terminator? I) []
                         (always-raises? I ClosedArities) []
                         (cons? (branch-target I))
                           (let NM (step-masks I Masks Consts)
                                To (label-pc (hd (branch-target I)) Map)
                                Fall (if (>= Next 0) [[normal Next NM NextHs]] [])
                                Taken (if (>= To 0) [[normal To NM NextHs]] [])
                             (append Fall Taken))
                         true
                           (if (>= Next 0) [[normal Next (step-masks I Masks Consts) NextHs]] []))
       (append RaiseS NormalS)))

(define propagate-succs
  [] _ _ Work -> Work
  [[normal To M H] | More] N States Work
  -> (propagate-succs More N States (propagate-to To M H N States Work))
  [[raise To M H] | More] N States Work
  -> (propagate-succs More N States (propagate-to To M H N States Work))
  [[again-back _ To M H] | More] N States Work
  -> (propagate-succs More N States (propagate-to To M H N States Work))
  [_ | More] N States Work
  -> (propagate-succs More N States Work))

(define run-flow
  _ _ _ _ _ _ _ States [] -> States
  F Entries ClosedArities Vec N Map Consts States [Pc | Work]
  -> (let St (<-address States Pc)
          I (<-address Vec Pc)
          Succs (insn-succs F Entries ClosedArities Pc N Map Consts (hd St) (tl St) I)
       (run-flow F Entries ClosedArities Vec N Map Consts States
                 (propagate-succs Succs N States Work))))

(define analyze-entry-flow
  F Entries ClosedArities Vec N StartPc Map Consts
  -> (let States (fill-const (absvector N) 0 N unreached)
          Work (propagate-to StartPc [] [] N States [])
       (run-flow F Entries ClosedArities Vec N Map Consts States Work)))

(define static-insn-facts
  _ _ [] -> []
  F Pc [I | More]
  -> (let Op (hd I)
          Base (if (pseudo-op? Op) [[inst F Pc Op]] [[inst F Pc Op] [real-op F Pc]])
          LoopF (cases (= Op loop) [[loop-head F (hd (tl I)) Pc]]
                       (= Op inline) [[inlined F Pc (hd (tl I))]]
                       true [])
          CallF (call-facts F Pc I)
       (append Base LoopF CallF (static-insn-facts F (+ Pc 1) More))))

(define succs->facts
  _ _ _ [] -> []
  F EntryN Pc [[normal To _ _] | More]
  -> [[entry-edge F EntryN Pc To] | (succs->facts F EntryN Pc More)]
  F EntryN Pc [[raise To _ _] | More]
  -> [[entry-edge F EntryN Pc To] | (succs->facts F EntryN Pc More)]
  F EntryN Pc [[again-back L To _ _] | More]
  -> [[entry-back-edge F EntryN L Pc EntryN To again] | (succs->facts F EntryN Pc More)]
  F EntryN Pc [[tail-back L TargetN TargetPc Kind] | More]
  -> [[entry-back-edge F EntryN L Pc TargetN TargetPc Kind] | (succs->facts F EntryN Pc More)]
  F EntryN Pc [[maybe-back L TargetN TargetPc Kind] | More]
  -> [[maybe-back-edge F EntryN L Pc TargetN TargetPc Kind] | (succs->facts F EntryN Pc More)])

(define entry-cfg-facts
  _ _ _ _ _ _ _ _ _ [] -> []
  F EntryN Entries ClosedArities Pc N Map Consts States [I | More]
  -> (let St (<-address States Pc)
       (if (= St unreached)
           (entry-cfg-facts F EntryN Entries ClosedArities (+ Pc 1) N Map Consts States More)
           (let Succs (insn-succs F Entries ClosedArities Pc N Map Consts (hd St) (tl St) I)
             (append (succs->facts F EntryN Pc Succs)
                     (entry-cfg-facts F EntryN Entries ClosedArities (+ Pc 1) N Map Consts States More))))))

(define all-entries-cfg
  _ [] _ _ _ _ _ _ _ -> []
  F [[EntryN StartPc _] | More] Entries ClosedArities Vec N Map Consts Insns
  -> (let States (analyze-entry-flow F Entries ClosedArities Vec N StartPc Map Consts)
       (append (entry-cfg-facts F EntryN Entries ClosedArities 0 N Map Consts States Insns)
               (all-entries-cfg F More Entries ClosedArities Vec N Map Consts Insns))))

(define code-name
  [code Name | _] -> Name)

(define code-arity
  Code -> (nth 3 Code))

(define code-consts
  Code -> (nth 5 Code))

(define code-insns
  Code -> (nth 6 Code))

\\ Keep only the last definition of each name, matching the loader's overwrite rule.
(define dedup-codes
  Codes -> (reverse (dedup-codes-rev (reverse Codes) [])))

(define dedup-codes-rev
  [] _ -> []
  [C | More] Seen -> (let F (code-name C)
                       (if (element? F Seen)
                           (dedup-codes-rev More Seen)
                           [C | (dedup-codes-rev More [F | Seen])])))

(define entry-facts
  _ [] -> []
  F [[N TargetPc _] | More] -> [[entry-point F N TargetPc] | (entry-facts F More)])

(define extract-code
  Code ClosedArities
  -> (let F (code-name Code)
          Arity (code-arity Code)
          Consts (code-consts Code)
          Insns (code-insns Code)
          N (length Insns)
          Map (label-map 0 Insns)
          Entries (code-entries Arity Insns Map)
          Vec (fill-insns (absvector N) 0 Insns)
       (append (entry-facts F Entries)
               (static-insn-facts F 0 Insns)
               (all-entries-cfg F Entries Entries ClosedArities Vec N Map Consts Insns))))

(define fill-closed-arities
  [] D -> D
  [C | More] D -> (let F (code-name C)
                       Arity (code-arity C)
                       Insns (code-insns C)
                       Map (label-map 0 Insns)
                       Arities (map (fn hd) (code-entries Arity Insns Map))
                    (do (shen-jit.dict-put D F Arities)
                        (fill-closed-arities More D))))

(define closed-sealed-facts
  [] -> []
  [C | More] -> [[closed-sealed (code-name C)] | (closed-sealed-facts More)])

(define analyze-codes
  Codes -> (datalog.run cfg (mapcan (/. C (extract-code C [])) (dedup-codes Codes))))

\\ Analyze a complete load-ordered batch (as stage 1 loads all 24 .sbc files together before
\\ binding sealed calls): every sealed call to a name defined in the batch binds to its final
\\ definition in the batch.
(define analyze-closed-codes
  RawCodes -> (let Deduped (dedup-codes RawCodes)
                   ClosedArities (fill-closed-arities Deduped (shen.dict 64))
                (datalog.run cfg (append (closed-sealed-facts Deduped)
                                         (mapcan (/. C (extract-code C ClosedArities)) Deduped)))))

\\ Fresh lowering via (shen-jit.code F) against current definitions (not installed machine code).
\\ For exact reviews of installed bytecode after later redefinitions, snapshot (nth 3 (shen-jit.code F))
\\ at definition time and pass it to analyze-codes, or scan the full stage-0 load set with analyze-stage0.
(define fn-code
  F -> (let Form (shen-jit.code F)
         (bind-code-name (nth 2 Form) (nth 3 Form))))

(define analyze-fns
  Fs -> (analyze-codes (map (fn fn-code) Fs)))

\\ ---------------------------------------------------------------------------
\\ Query helpers (deterministic PC-sorted results).

(define sort-by-hd
  [] -> []
  [X | Xs] -> (insert-by-hd X (sort-by-hd Xs)))

(define insert-by-hd
  X [] -> [X]
  X [Y | Ys] -> (if (< (hd X) (hd Y)) [X Y | Ys] [Y | (insert-by-hd X Ys)]))

(define sort-pcs
  [] -> []
  [X | Xs] -> (insert-pc X (sort-pcs Xs)))

(define insert-pc
  X [] -> [X]
  X [Y | Ys] -> (if (< X Y) [X Y | Ys] [Y | (insert-pc X Ys)]))

(define sort-possible-sites
  [] -> []
  [X | Xs] -> (insert-possible-site X (sort-possible-sites Xs)))

(define insert-possible-site
  X [] -> [X]
  X [Y | Ys] -> (if (or (< (hd X) (hd Y))
                        (and (= (hd X) (hd Y)) (< (nth 3 X) (nth 3 Y))))
                    [X Y | Ys]
                    [Y | (insert-possible-site X Ys)]))

(define sort-heads
  [] -> []
  [X | Xs] -> (insert-head X (sort-heads Xs)))

(define insert-head
  X [] -> [X]
  X [Y | Ys] -> (if (or (< (hd X) (hd Y))
                        (and (= (hd X) (hd Y)) (< (nth 2 X) (nth 2 Y))))
                    [X Y | Ys]
                    [Y | (insert-head X Ys)]))

(define loop-heads
  F Db -> (sort-heads (map (/. Row [(nth 3 Row) (nth 2 Row)])
                           (datalog.match Db [active-loop F [var "L"] [var "Pc"]]))))

(define possible-loop-heads
  F Db -> (sort-heads (map (/. Row [(nth 3 Row) (nth 2 Row)])
                           (datalog.match Db [possible-loop-head F [var "L"] [var "Pc"]]))))

(define possible-loops
  F Db -> (sort-possible-sites
            (map (/. Row [(nth 3 Row) (nth 2 Row) (nth 4 Row) (nth 5 Row)])
                 (datalog.match Db [possible-loop-site F [var "L"] [var "Pc"] [var "Site"] [var "Kind"]]))))

(define inner-loops
  F L Db -> (sort-pcs (map (/. Row (nth 3 Row))
                           (datalog.match Db [inner-loop F L [var "InnerL"]]))))

(define entry-inner-loops
  F EntryN L Db -> (sort-pcs (map (/. Row (nth 4 Row))
                                  (datalog.match Db [entry-inner-loop F EntryN L [var "InnerL"]]))))

(define cycle-pcs
  F L Db -> (sort-pcs (map (/. Row (nth 3 Row))
                           (datalog.match Db [cycle-op F L [var "Pc"] [any]]))))

(define cycle-ops
  F L Db -> (sort-by-hd (map (/. Row [(nth 3 Row) (nth 4 Row)])
                             (datalog.match Db [cycle-op F L [var "Pc"] [var "Op"]]))))

(define cycle-calls
  F L Db -> (sort-by-hd (map (/. Row [(nth 3 Row) (nth 4 Row) (nth 5 Row)])
                             (datalog.match Db [cycle-call F L [var "Pc"] [var "Callee"] [var "Kind"]]))))

(define cycle-computed
  F L Db -> (sort-by-hd (map (/. Row [(nth 3 Row) (nth 4 Row)])
                             (datalog.match Db [cycle-computed F L [var "Pc"] [var "Kind"]]))))

(define cycle-prims
  F L Db -> (sort-by-hd (map (/. Row [(nth 3 Row) (nth 4 Row)])
                             (datalog.match Db [cycle-prim F L [var "Pc"] [var "Op"]]))))

(define open-calls
  Db -> (map (/. Row [(nth 1 Row) (nth 2 Row) (nth 3 Row) (nth 4 Row)])
             (append (datalog.match Db [live-call [var "F"] [var "Pc"] [var "G"] call [any]])
                     (datalog.match Db [live-call [var "F"] [var "Pc"] [var "G"] tail-call [any]]))))

(define unresolved-sealed
  Db -> (datalog.sorted Db unresolved-sealed))

(define fn-unresolved-sealed
  F Db -> (sort-by-hd (map (/. Row [(nth 2 Row) (nth 3 Row) (nth 4 Row)])
                           (datalog.match Db [unresolved-sealed F [var "Pc"] [var "G"] [var "Kind"]]))))

(define fn-calls
  F Db -> (map (/. Row (nth 2 Row)) (datalog.match Db [calls F [var "G"]])))

(define fn-inlined
  F Db -> (map (/. Row (nth 2 Row)) (datalog.match Db [live-inlined F [var "G"]])))

(define fn-prims
  F Db -> (map (/. Row (nth 2 Row)) (datalog.match Db [live-prim F [var "Op"]])))

(define fn-reaches
  F Db -> (map (/. Row (nth 2 Row)) (datalog.match Db [reaches F [var "G"]])))

(define fn-reaches-prims
  F Db -> (map (/. Row (nth 2 Row)) (datalog.match Db [reaches-prim F [var "P"]])))

(define fn-reaches-unresolved
  F Db -> (map (/. Row [(nth 2 Row) (nth 3 Row) (nth 4 Row) (nth 5 Row)])
               (datalog.match Db [reaches-unresolved F [var "SiteFn"] [var "Pc"] [var "G"] [var "Kind"]])))

(define fn-complete?
  F Db -> (and (cons? (datalog.match Db [entry-point F [any] [any]]))
               (empty? (fn-reaches-unresolved F Db))))

(define fn-possible-reaches
  F Db -> (map (/. Row (nth 2 Row)) (datalog.match Db [possible-reaches F [var "G"]])))

(define fn-possible-reaches-prims
  F Db -> (map (/. Row (nth 2 Row)) (datalog.match Db [possible-reaches-prim F [var "P"]])))

(define fn-possible-unresolved
  F Db -> (map (/. Row [(nth 2 Row) (nth 3 Row) (nth 4 Row) (nth 5 Row)])
               (datalog.match Db [possible-reaches-unresolved F [var "SiteFn"] [var "Pc"] [var "G"] [var "Kind"]])))

\\ ---------------------------------------------------------------------------
\\ Formatting cycle instructions with PC, operands and resolved constants.

(define resolve-op
  [const K] Consts -> (if (and (>= K 0) (< K (length Consts)))
                          [const K (nth (+ K 1) Consts)]
                          [const K])
  X _ -> X)

(define format-insn
  [Op | Args] Consts -> [Op | (map (/. A (resolve-op A Consts)) Args)])

(define loop-name
  -1 -> "self-loop"
  -2 -> "self-loop (entry)"
  L -> (make-string "loop ~A" L))

(define print-cycle
  F L Code Db
  -> (let Insns (code-insns Code)
          Consts (code-consts Code)
          Pcs (cycle-pcs F L Db)
          Calls (cycle-calls F L Db)
          Comp (cycle-computed F L Db)
          Prims (cycle-prims F L Db)
          Inner (inner-loops F L Db)
       (do (output "  ~A (~A instructions on back-edge cycle, ~A total in fn~A):~%"
                   (loop-name L) (length Pcs) (length Insns)
                   (if (cons? Inner) (make-string ", includes inner loops ~S" Inner) ""))
           (map (/. Pc (output "    ~A: ~S~%" Pc (format-insn (nth (+ Pc 1) Insns) Consts))) Pcs)
           (if (cons? Calls) (output "  cycle calls: ~S~%" Calls) skip)
           (if (cons? Comp) (output "  cycle computed calls: ~S~%" Comp) skip)
           (if (cons? Prims) (output "  cycle prims: ~S~%" Prims) skip))))

(define report-code
  Code Db
  -> (let F (code-name Code)
          Loops (loop-heads F Db)
          Possible (possible-loops F Db)
       (cases (and (empty? Loops) (empty? Possible))
                (output "~A: no confirmed loop (~A instructions, calls: ~S)~%"
                        F (length (code-insns Code)) (fn-calls F Db))
              (empty? Loops)
                (output "~A: no confirmed loop; possible self-recursion: ~S (~A instructions, calls: ~S)~%"
                        F Possible (length (code-insns Code)) (fn-calls F Db))
              true
                (do (output "~A:~%" F)
                    (map (/. Row (print-cycle F (hd (tl Row)) Code Db)) Loops)
                    (if (cons? Possible)
                        (output "  possible self-recursion: ~S~%" Possible)
                        skip)))))

(define report-fns
  Fs -> (let Codes (dedup-codes (map (fn fn-code) Fs))
             Db (analyze-codes Codes)
          (do (map (/. C (report-code C Db)) Codes)
              done)))

\\ ---------------------------------------------------------------------------
\\ Minimal .sbc reader (stage 0 ASCII s-expressions, without Shen currying).

(define sbc-ws?
  C -> (element? C [32 9 10 13]))

(define sbc-delim?
  C -> (or (sbc-ws? C) (= C 40) (= C 41)))

(define sbc-skip-ws
  Bs I N -> I where (or (>= I N) (not (sbc-ws? (shen-jit.u8 Bs I))))
  Bs I N -> (sbc-skip-ws Bs (+ I 1) N))

(define sbc-read-all
  Bs I N -> (let J (sbc-skip-ws Bs I N)
              (if (>= J N)
                  []
                  (let R (sbc-read Bs J N)
                    [(fst R) | (sbc-read-all Bs (snd R) N)]))))

(define sbc-read
  Bs I N -> (let C (shen-jit.u8 Bs I)
              (cases (= C 40) (sbc-read-list Bs (+ I 1) N [])
                     (= C 41) (simple-error "sbc: unexpected )")
                     (= C 34) (sbc-read-str Bs (+ I 1) N "")
                     true (sbc-read-atom Bs I I N))))

(define sbc-read-list
  Bs I N Acc -> (let J (sbc-skip-ws Bs I N)
                  (if (>= J N)
                      (simple-error "sbc: unterminated list")
                      (if (= (shen-jit.u8 Bs J) 41)
                          (@p (reverse Acc) (+ J 1))
                          (let R (sbc-read Bs J N)
                            (sbc-read-list Bs (snd R) N [(fst R) | Acc]))))))

(define sbc-hex
  C -> (cases (and (>= C 48) (<= C 57)) (- C 48)
              (and (>= C 65) (<= C 70)) (- C 55)
              (and (>= C 97) (<= C 102)) (- C 87)
              true (simple-error "sbc: bad hex")))

(define sbc-read-str
  Bs I N Acc -> (if (>= I N)
                    (simple-error "sbc: unterminated string")
                    (let C (shen-jit.u8 Bs I)
                      (cases (= C 34) (@p Acc (+ I 1))
                             (= C 92) (let E (shen-jit.u8 Bs (+ I 1))
                                        (if (= E 120)
                                            (let V (+ (* 16 (sbc-hex (shen-jit.u8 Bs (+ I 2))))
                                                      (sbc-hex (shen-jit.u8 Bs (+ I 3))))
                                              (sbc-read-str Bs (+ I 4) N (cn Acc (n->string V))))
                                            (sbc-read-str Bs (+ I 2) N (cn Acc (n->string E)))))
                             true (sbc-read-str Bs (+ I 1) N (cn Acc (n->string C)))))))

(define sbc-digit?
  C -> (and (>= C 48) (<= C 57)))

(define sbc-skip-digits
  _ I End -> I where (>= I End)
  Bs I End -> (if (sbc-digit? (shen-jit.u8 Bs I)) (sbc-skip-digits Bs (+ I 1) End) I))

\\ Full-token stage-0 exponent: [eE][+-]?[0-9]+ consuming through End.
(define sbc-exp?
  _ I End -> false where (>= I End)
  Bs I End -> (let J (if (element? (shen-jit.u8 Bs I) [43 45]) (+ I 1) I)
                (and (< J End) (sbc-digits? Bs J End))))

\\ Full-token stage-0 float matching src/runtime/reader.c:136 (optional leading '-', never '+').
(define sbc-float?
  _ Start End -> false where (>= Start End)
  Bs Start End
  -> (let I (if (= (shen-jit.u8 Bs Start) 45) (+ Start 1) Start)
          J (sbc-skip-digits Bs I End)
          HasInt (> J I)
       (if (>= J End)
           false
           (let C (shen-jit.u8 Bs J)
             (cases (= C 46)
                      (let K (sbc-skip-digits Bs (+ J 1) End)
                           HasFrac (> K (+ J 1))
                        (and (or HasInt HasFrac)
                             (or (= K End)
                                 (and (element? (shen-jit.u8 Bs K) [101 69])
                                      (sbc-exp? Bs (+ K 1) End)))))
                    (element? C [101 69])
                      (and HasInt (sbc-exp? Bs (+ J 1) End))
                    true false)))))

(define sbc-int?
  Bs Start End -> (if (>= Start End)
                      false
                      (let C (shen-jit.u8 Bs Start)
                        (if (element? C [43 45])
                            (and (> (- End Start) 1) (sbc-digits? Bs (+ Start 1) End))
                            (sbc-digits? Bs Start End)))))

(define sbc-digits?
  _ I End -> true where (>= I End)
  Bs I End -> (and (sbc-digit? (shen-jit.u8 Bs I)) (sbc-digits? Bs (+ I 1) End)))

(define sbc-parse-uint
  _ I End Acc -> Acc where (>= I End)
  Bs I End Acc -> (sbc-parse-uint Bs (+ I 1) End (+ (* Acc 10) (- (shen-jit.u8 Bs I) 48))))

\\ Accumulate negative integers negatively so MIN_FIXNUM (-2305843009213693952) never overflows.
(define sbc-parse-neg
  _ I End Acc -> Acc where (>= I End)
  Bs I End Acc -> (sbc-parse-neg Bs (+ I 1) End (- (* Acc 10) (- (shen-jit.u8 Bs I) 48))))

(define sbc-parse-int
  Bs Start End -> (let C (shen-jit.u8 Bs Start)
                    (cases (= C 45) (sbc-parse-neg Bs (+ Start 1) End 0)
                           (= C 43) (sbc-parse-uint Bs (+ Start 1) End 0)
                           true (sbc-parse-uint Bs Start End 0))))

(define sbc-read-atom
  Bs Start I N -> (if (or (>= I N) (sbc-delim? (shen-jit.u8 Bs I)))
                      (if (= I Start)
                          (simple-error "sbc: empty token")
                          (let S (shen-jit.bytes->string Bs Start (- I Start))
                            (@p (sbc-parse-atom Bs Start I S) I)))
                      (sbc-read-atom Bs Start (+ I 1) N)))

(define sbc-parse-atom
  _ _ _ "true" -> true
  _ _ _ "false" -> false
  Bs Start End S -> (cases (sbc-int? Bs Start End) (sbc-parse-int Bs Start End)
                           (sbc-float? Bs Start End) (shen-jit.decimal S 0)
                           true (intern S)))

\\ Preserve the outer defun name as the binding key (matching loader.c), rather than the inner code label.
(define bind-code-name
  Name [code _ | Rest] -> [code Name | Rest]
  _ Code -> Code)

(define sbc-read-string
  Text -> (let Bs (shen-jit.string->bytes Text)
               Forms (sbc-read-all Bs 0 (shen-jit.bytes-length Bs))
            (mapcan (/. Form (if (and (cons? Form) (= (hd Form) defun))
                                 [(bind-code-name (nth 2 Form) (nth 3 Form))]
                                 []))
                    Forms)))

(define sbc-codes
  Path -> (sbc-read-string (shen-jit.read-file Path false)))

\\ Single-file .sbc analysis keeps sealed targets unresolved because stage 1 loads all 24
\\ files before binding sealed calls. Use analyze-sbc-files / analyze-stage0 for the full load set.
(define analyze-sbc-string
  Text -> (analyze-codes (sbc-read-string Text)))

(define analyze-sbc
  Path -> (analyze-codes (sbc-codes Path)))

(define sbc-files-codes
  Paths -> (mapcan (fn sbc-codes) Paths))

(define analyze-sbc-files
  Paths -> (analyze-closed-codes (sbc-files-codes Paths)))

(define stage0-paths
  Dir -> (map (/. Name (make-string "~A/~A.sbc" Dir Name))
              ["toplevel" "core" "sys" "dict" "sequent" "yacc" "reader" "prolog" "track" "load"
               "writer" "macros" "declarations" "types" "t-star" "init" "shen-jit" "lower"
               "extension-features" "extension-launcher" "extension-programmable-pattern-matching"
               "extension-namespaces" "extension-expand-dynamic" "extension-type-annotations"]))

(define analyze-stage0
  Dir -> (analyze-sbc-files (stage0-paths Dir)))

(define summary-string
  Label Codes Db
  -> (let LoopFns (datalog.sorted Db active-loop)
          Possible (datalog.sorted Db possible-loop-head)
          OpenNonTail (datalog.match Db [live-call [var "F"] [var "Pc"] [var "G"] call [any]])
          OpenTail (datalog.match Db [live-call [var "F"] [var "Pc"] [var "G"] tail-call [any]])
          OpenTotal (+ (length OpenNonTail) (length OpenTail))
          Unresolved (unresolved-sealed Db)
          Prims (datalog.ask Db (live-prim-site F Pc simple-error))
       (make-string "~A: ~A functions, ~A instructions, ~A confirmed loops, ~A possible loops, ~A open calls (~A tail), ~A unresolved sealed, ~A simple-error sites"
                    Label (length Codes) (datalog.count Db inst) (length LoopFns) (length Possible)
                    OpenTotal (length OpenTail) (length Unresolved) (length Prims))))

(define report-summary
  Label Codes Db -> (do (output "~A~%" (summary-string Label Codes Db)) done))

(define report-sbc
  Path -> (let Codes (dedup-codes (sbc-codes Path))
            (report-summary Path Codes (analyze-codes Codes))))

(define report-stage0
  Dir -> (let RawCodes (sbc-files-codes (stage0-paths Dir))
           (report-summary (make-string "~A (stage 0)" Dir)
                           (dedup-codes RawCodes)
                           (analyze-closed-codes RawCodes))))

)
