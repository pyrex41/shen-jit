\\ SMT verification of linear-integer e-graph rewrite rules: module egraph/smt.
\\
\\ Translates an egraph.rule over linear integer terms (+, -, *, fixnum constants, ?vars) into an
\\ smt.formula and checks validity via lib/smt.shen. Rejects unsound rules with a concrete model.

(shen.x.namespace egraph
  (use shen-jit)
  (use smt)
  (import struct defstruct)
  (export verify-result valid? counterexample? unknown? counterexample-model unknown-reason
          verify-rule verify-rule-under verify-rules)

(defstruct proved name)
(defstruct refuted name model)
(defstruct inconclusive name reason)

(define valid? R -> (proved? R))
(define counterexample? R -> (refuted? R))
(define unknown? R -> (inconclusive? R))

(define counterexample-model
  R -> (refuted.model R) where (refuted? R)
  R -> (error "egraph: ~S has no counterexample model" R))

(define unknown-reason
  R -> (inconclusive.reason R) where (inconclusive? R)
  R -> (error "egraph: ~S has no unknown reason" R))

\\ Strip leading '?' from a pattern variable symbol for SMT variable naming.
(define pat->term
  X -> (let S (str X)
         (if (and (> (shen-jit.bytes-length S) 1) (= (shen-jit.u8 S 0) 63))
             (intern (shen-jit.bytes->string S 1 (- (shen-jit.bytes-length S) 1)))
             X))
      where (symbol? X)
  N -> N where (shen-jit.fixnum? N)
  [+ A B] -> [+ (pat->term A) (pat->term B)]
  [- A B] -> [- (pat->term A) (pat->term B)]
  [- A] -> [- (pat->term A)]
  [* A B] -> [* (pat->term A) (pat->term B)]
  Other -> (error "egraph: ~R is not a linear integer pattern" Other))

(define verify-rule
  Rule -> (verify-rule-under [] Rule))

(define verify-rule-under
  Hyps Rule ->
    (let Name (rule-name Rule)
         L (pat->term (rule-lhs Rule))
         R (pat->term (rule-rhs Rule))
         Check (smt.check (append Hyps [[not [= L R]]]))
      (cases (smt.unsat? Check) (:proved name <- Name)
             (smt.sat? Check) (:refuted name <- Name model <- (smt.model Check))
             true (:inconclusive name <- Name reason <- (smt.reason Check)))))

\\ Returns verification results for all rules that did NOT verify as valid.
(define verify-rules
  [] -> []
  [Rule | Rest] -> (let R (verify-rule Rule)
                     (if (valid? R) (verify-rules Rest) [R | (verify-rules Rest)])))

(datatype egraph.smt.t
  X : proved;
  _______________________
  X : (- verify-result);

  X : refuted;
  _______________________
  X : (- verify-result);

  X : inconclusive;
  _______________________
  X : (- verify-result);)

(declare valid? [verify-result --> boolean])
(declare counterexample? [verify-result --> boolean])
(declare unknown? [verify-result --> boolean])
(declare counterexample-model [verify-result --> smt.model])
(declare unknown-reason [verify-result --> string])
(declare verify-rule [rule-t --> verify-result])
(declare verify-rule-under [[list smt.formula] --> [rule-t --> verify-result]])
(declare verify-rules [[list rule-t] --> [list verify-result]])

(preclude [proved.%match refuted.%match inconclusive.%match])

)
