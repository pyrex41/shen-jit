\\ Typed client checks for lib/egraph.shen and lib/egraph/smt.shen.
\\ Loaded under (tc +) and (optimise +) with -m egraph -m egraph/smt.

(define egraph-typed.run
  {--> boolean}
  -> (let G (egraph.new)
          A (egraph.add G a)
          B (egraph.add G b)
          _ (egraph.union! G A B)
          _ (egraph.rebuild! G)
       (and (egraph.equiv? G A B) (= (egraph.class-count G) 1))))

(define egraph-typed.verify
  {--> boolean}
  -> (let Good (egraph.rule "id" [+ ?x 0] ?x)
          Bad  (egraph.rule "bad" [+ ?x 1] ?x)
       (and (egraph.valid? (egraph.verify-rule Good))
            (egraph.counterexample? (egraph.verify-rule Bad)))))

(define egraph-typed.all
  {--> boolean}
  -> (and (egraph-typed.run) (egraph-typed.verify)))
