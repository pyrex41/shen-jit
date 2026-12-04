\\ SMT helpers for checking normal-return domains, equivalences and bounds over lib/smt.shen.
\\ A module, tools/check-opt.shenmod: -m tools/check-opt.shenmod loads it and smt.

(shen.x.namespace opt
  (use smt)
  (use egraph)
  (externals [counterexample no-lost-raise no-new-raise none ok proved rejected same-when-ok unknown vacuous])
  (export equiv explore fixnum-safe guards-ok implies implies-within in-range max-valid min-valid preserves
    rewrite-safe same same-raise)

(define verdict
  R -> proved where (smt.unsat? R)
  R -> [counterexample (smt.model R)] where (smt.sat? R)
  R -> [unknown (smt.reason R)])

\\ Check whether Assumptions are satisfiable: ok, vacuous, or [unknown Reason].
(define check-assumptions
  [] -> ok
  Assumptions -> (let R (smt.check Assumptions)
                   (cases (smt.sat? R) ok
                          (smt.unsat? R) vacuous
                          true [unknown (smt.reason R)])))

(define check-assumptions-within
  _ [] -> ok
  Budget Assumptions -> (let R (smt.check-within Budget Assumptions)
                          (cases (smt.sat? R) ok
                                 (smt.unsat? R) vacuous
                                 true [unknown (smt.reason R)])))

\\ If feasibility of Assumptions is unknown, a concrete counterexample still refutes the goal
\\ (since its model witnesses feasibility of Assumptions), whereas an unsat verdict cannot be
\\ distinguished from vacuous and must preserve [unknown Reason].
(define with-feasibility
  ok Res -> Res
  vacuous _ -> vacuous
  Unknown [counterexample Model] -> [counterexample Model]
  Unknown vacuous -> vacuous
  Unknown _ -> Unknown)

(define implies-raw
  Assumptions Goal -> (verdict (smt.check (append Assumptions [[not Goal]]))))

\\ Whether Assumptions imply Goal; returns vacuous if Assumptions are contradictory,
\\ or [unknown Reason] if feasibility is unresolved and would distinguish proved from vacuous.
(define implies
  Assumptions Goal
  -> (let Feas (check-assumptions Assumptions)
       (if (= Feas vacuous) vacuous (with-feasibility Feas (implies-raw Assumptions Goal)))))

\\ The same with an explicit smt budget.
(define implies-within
  Budget Assumptions Goal
  -> (let Feas (check-assumptions-within Budget Assumptions)
       (if (= Feas vacuous)
           vacuous
           (with-feasibility Feas (verdict (smt.check-within Budget (append Assumptions [[not Goal]])))))))

\\ Boolean equivalence: Assumptions => (CondA <=> CondB).
(define equiv
  Assumptions CondA CondB
  -> (let Feas (check-assumptions Assumptions)
       (if (= Feas vacuous)
           vacuous
           (with-feasibility Feas
             (verdict (smt.check (append Assumptions
                                         [[or [and CondA [not CondB]]
                                              [and [not CondA] CondB]]])))))))

\\ Integer term equality: Assumptions => (= TermA TermB).
(define same
  Assumptions TermA TermB -> (implies Assumptions [= TermA TermB]))

\\ Inductive invariant preservation: Assumptions & Inv & StepEqs => NextInv.
(define preserves
  Assumptions Inv StepEqs NextInv
  -> (implies (append Assumptions [Inv | StepEqs]) NextInv))

\\ Range check: Assumptions => (Lo <= Term <= Hi).
\\ Note: lib/smt.shen uses 62-bit fixnums internally, so constants near 2^61 can overflow smt itself;
\\ use a symbolic bound m ([-m, m - 1]) when modeling fixnum overflow equivalence.
(define in-range
  Assumptions Term Lo Hi -> (implies Assumptions [and [<= Lo Term] [<= Term Hi]]))

\\ Check -M <= Term <= M - 1 (scaled or symbolic signed fixnum range with positive M).
(define fixnum-safe
  Assumptions Term M -> (implies Assumptions [and [<= [- M] Term] [< Term M]]))

\\ Check a rewrite replacing OldCond (returns normally under OldOk) with NewCond (returns normally
\\ under NewOk). Returns vacuous if Assumptions are contradictory; otherwise each subcheck checks
\\ feasibility under its own strengthened assumptions so proofs under stronger guards are preserved.
\\ Its three verdicts establish when each expression returns normally and whether their Boolean
\\ results agree:
\\   1. no-new-raise:  Assumptions & OldOk => NewOk  (never raises where OldCond returned normally)
\\   2. no-lost-raise: Assumptions & NewOk => OldOk  (never returns normally where OldCond raised)
\\   3. same-when-ok:  Assumptions & OldOk & NewOk => (OldCond <=> NewCond)
\\ When both can raise (e.g. two guards swapped), same-raise checks which error each raises.
(define rewrite-safe
  Assumptions OldOk NewOk OldCond NewCond
  -> (if (= (check-assumptions Assumptions) vacuous)
         vacuous
         [no-new-raise (implies (append Assumptions [OldOk]) NewOk)
          no-lost-raise (implies (append Assumptions [NewOk]) OldOk)
          same-when-ok (equiv (append Assumptions [OldOk NewOk]) OldCond NewCond)]))

\\ Guards are [Cond Error] pairs that code checks in order: it raises the Error of the first whose
\\ Cond is false, and returns normally where all hold, which is (guards-ok Guards), the OldOk or
\\ NewOk of rewrite-safe. A Cond does not raise itself: give its overflow as a guard before it.
(define guards-ok
  Guards -> [and | (map (function hd) Guards)])

\\ Whether two lists of guards raise the same error wherever both raise: proved, vacuous, or a
\\ counterexample where their first failing guards give errors that differ by =, as two guards
\\ swapped do where both fail. With rewrite-safe's no-new-raise and no-lost-raise, a rewrite then
\\ raises the same error in the same states.
(define same-raise
  Assumptions OldGuards NewGuards
  -> (let Feas (check-assumptions Assumptions)
          Both [or | (differing (raises OldGuards []) (raises NewGuards []))]
       (if (= Feas vacuous)
           vacuous
           (with-feasibility Feas (verdict (smt.check (append Assumptions [Both])))))))

\\ Each guard with the formula under which it is the first to fail.
(define raises
  [] _ -> []
  [[Cond Error] | Rest] Held
  -> [[[and | (append Held [[not Cond]])] Error] | (raises Rest (append Held [Cond]))])

(define differing
  Old New -> (mapcan (/. O (mapcan (/. N (differing-pair O N)) New)) Old))

(define differing-pair
  [_ Error] [_ Error] -> []
  [OldRaise _] [NewRaise _] -> [[and OldRaise NewRaise]])

\\ Overflow-free midpoint in [Lo, Hi] for any two 62-bit fixnums Lo <= Hi.
(define midpoint
  Lo Hi -> (+ (+ (fxquotient Lo 2) (fxquotient Hi 2))
              (fxquotient (+ (fxremainder Lo 2) (fxremainder Hi 2)) 2)))

\\ Binary search for the largest integer K in [Lo, Hi] where Assumptions => (MakeGoal K) is proved.
\\ Assumes downward monotonicity: if K holds, every J < K in [Lo, Hi] holds.
\\ Returns vacuous if Assumptions are contradictory, and propagates [unknown Reason] if feasibility
\\ or any probe is unresolved instead of discarding half the range.
(define max-valid
  Assumptions MakeGoal Lo Hi
  -> (let Feas (check-assumptions Assumptions)
       (cases (= Feas vacuous) vacuous
              (not (= Feas ok)) Feas
              (> Lo Hi) none
              true (max-valid-h Assumptions MakeGoal Lo Hi none))))

(define max-valid-h
  _ _ Lo Hi Best -> Best where (> Lo Hi)
  Assumptions MakeGoal Lo Hi Best
  -> (let Mid (midpoint Lo Hi)
          Res (implies-raw Assumptions (MakeGoal Mid))
       (cases (= Res proved) (if (= Mid Hi) Mid (max-valid-h Assumptions MakeGoal (+ Mid 1) Hi Mid))
              (= (hd Res) unknown) Res
              true (if (= Mid Lo) Best (max-valid-h Assumptions MakeGoal Lo (- Mid 1) Best)))))

\\ Binary search for the smallest integer K in [Lo, Hi] where Assumptions => (MakeGoal K) is proved.
\\ Assumes upward monotonicity: if K holds, every J > K in [Lo, Hi] holds.
\\ Returns vacuous if Assumptions are contradictory, and propagates [unknown Reason] if feasibility
\\ or any probe is unresolved instead of discarding half the range.
(define min-valid
  Assumptions MakeGoal Lo Hi
  -> (let Feas (check-assumptions Assumptions)
       (cases (= Feas vacuous) vacuous
              (not (= Feas ok)) Feas
              (> Lo Hi) none
              true (min-valid-h Assumptions MakeGoal Lo Hi none))))

(define min-valid-h
  _ _ Lo Hi Best -> Best where (> Lo Hi)
  Assumptions MakeGoal Lo Hi Best
  -> (let Mid (midpoint Lo Hi)
          Res (implies-raw Assumptions (MakeGoal Mid))
       (cases (= Res proved) (if (= Mid Lo) Mid (min-valid-h Assumptions MakeGoal Lo (- Mid 1) Mid))
              (= (hd Res) unknown) Res
              true (if (= Mid Hi) Best (min-valid-h Assumptions MakeGoal (+ Mid 1) Hi Best)))))

\\ Explore equivalent forms of Term under Assumptions using lib/egraph.shen.
\\ Every rule in Rules (created with egraph.rule) is first proved equivalent under Assumptions
\\ via smt before saturation: contradictory assumptions return vacuous, unresolved feasibility
\\ returns [unknown Reason], and any unproved rule causes [rejected [[Name Verdict] ...]] with
\\ no rewrite applied. When every rule is proved, saturates an e-graph and returns [ok Best Sat].
(define explore
  Assumptions Term Rules MaxIters MaxNodes CostFn
  -> (let Feas (check-assumptions Assumptions)
       (cases (= Feas vacuous) vacuous
              (not (= Feas ok)) Feas
              true (let Bad (check-rules Assumptions Rules)
                     (if (cons? Bad)
                         [rejected Bad]
                         (let G (egraph.new)
                              Root (egraph.add G Term)
                              Sat (egraph.saturate! G Rules MaxIters MaxNodes)
                              Best (egraph.extract G Root CostFn)
                           [ok Best Sat]))))))

(define check-rules
  _ [] -> []
  Assumptions [Rule | Rest]
  -> (let V (implies-raw Assumptions [= (egraph.rule-lhs Rule) (egraph.rule-rhs Rule)])
          Tail (check-rules Assumptions Rest)
       (if (= V proved) Tail [[(egraph.rule-name Rule) V] | Tail])))

)
