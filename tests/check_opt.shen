\\ Tests for tools/check-opt.shenmod (normal-return domain, equivalence and bound helpers).
\\   build/shen-jit eval -m tools/check-opt.shenmod -l tests/check_opt.shen

(set opt-test.*passed* 0)
(set opt-test.*failed* 0)

(define opt-test.check
  Name Expected Got -> (if (= Got Expected)
                           (set opt-test.*passed* (+ 1 (value opt-test.*passed*)))
                           (do (output "FAIL ~A: expected ~S, got ~S~%" Name Expected Got)
                               (set opt-test.*failed* (+ 1 (value opt-test.*failed*))))))

\\ 1. Buffer view rewrite (at < end - start --> start + at < end): catches overflow on valid views,
\\    proves normal-return equivalence once caller bounds start + at <= m - 1.
(set opt-test.*base* [[>= "m" 4] [<= 0 "start"] [<= "start" "end"] [< "end" "m"] [<= 0 "at"] [< "at" "m"]])
(set opt-test.*old-ok* [and [<= [- "m"] [- "end" "start"]] [< [- "end" "start"] "m"]])
(set opt-test.*new-ok* [and [<= [- "m"] [+ "start" "at"]] [< [+ "start" "at"] "m"]])

(let R (opt.rewrite-safe (value opt-test.*base*) (value opt-test.*old-ok*) (value opt-test.*new-ok*)
                         [< "at" [- "end" "start"]] [< [+ "start" "at"] "end"])
     NewRaise (nth 2 R)
     Model (hd (tl NewRaise))
  (do
    (opt-test.check "catches new overflow raise" counterexample (hd NewRaise))
    (opt-test.check "counterexample satisfies base & old-ok & not new-ok" true
      (smt.check-model (append (value opt-test.*base*) [(value opt-test.*old-ok*) [not (value opt-test.*new-ok*)]]) Model))
    (opt-test.check "no lost raise" proved (nth 4 R))
    (opt-test.check "same when both ok" proved (nth 6 R))))

(opt-test.check "rewrite safe once start + at <= m - 1"
  [no-new-raise proved no-lost-raise proved same-when-ok proved]
  (opt.rewrite-safe (append (value opt-test.*base*) [[<= [+ "start" "at"] [- "m" 1]]])
                    (value opt-test.*old-ok*) (value opt-test.*new-ok*)
                    [< "at" [- "end" "start"]] [< [+ "start" "at"] "end"]))

\\ 2. Contradictory assumptions report vacuous instead of silently proving everything.
(opt-test.check "implies detects vacuous assumptions" vacuous
  (opt.implies [[<= "start" "end"] [< "end" "start"]] [= "x" 99]))
(opt-test.check "equiv detects vacuous assumptions" vacuous
  (opt.equiv [[<= "start" "end"] [< "end" "start"]] [< "x" 0] [> "x" 0]))
(opt-test.check "rewrite-safe detects vacuous assumptions" vacuous
  (opt.rewrite-safe [[<= "start" "end"] [< "end" "start"]] [<= 0 "x"] [<= 0 "x"] [< "x" 1] [> "x" 1]))
(opt-test.check "max-valid detects vacuous assumptions" vacuous
  (opt.max-valid [[<= "start" "end"] [< "end" "start"]] (/. K [= K 0]) 0 8))
(opt-test.check "min-valid detects vacuous assumptions" vacuous
  (opt.min-valid [[<= "start" "end"] [< "end" "start"]] (/. K [= K 0]) 0 8))

\\ 2b. Unresolved feasibility (unknown under tight budget) must not collapse to proved.
(let Tight [[< 0 "x"] [<= "x" "y"] [<= "y" 0]]
     _ (smt.budget 1)
     ImpU (opt.implies Tight true)
     MaxU (opt.max-valid Tight (/. K true) 0 8)
     MinU (opt.min-valid Tight (/. K true) 0 8)
     _ (smt.budget 20000)
  (do
    (opt-test.check "implies preserves unknown feasibility" [unknown "out of budget"] ImpU)
    (opt-test.check "max-valid preserves unknown feasibility" [unknown "out of budget"] MaxU)
    (opt-test.check "min-valid preserves unknown feasibility" [unknown "out of budget"] MinU)
    (opt-test.check "implies-within preserves unknown feasibility" [unknown "out of budget"]
      (opt.implies-within 1 Tight true))
    (opt-test.check "same assumptions vacuous with default budget" vacuous (opt.implies Tight true))))

\\ 2c. Stronger guards establishing feasibility preserve proved in rewrite-safe even when base assumptions are unknown.
(opt-test.check "rewrite-safe preserves proofs when stronger guard establishes feasibility"
  [no-new-raise proved no-lost-raise proved same-when-ok proved]
  (opt.rewrite-safe [[= [+ [* 2 "x"] [* 3 "y"]] 1]] [= "x" -1] [= "x" -1] [< "y" 5] [< "y" 5]))

\\ 3. Inductive preservation, implies, implies-within, equiv, same, in-range, fixnum-safe.
(opt-test.check "preserves I >= 0 with step >= 0" proved
  (opt.preserves [[<= 0 "step"]] [<= 0 "i"] [[= "i2" [+ "i" "step"]]] [<= 0 "i2"]))
(let R (opt.preserves [] [<= 0 "i"] [[= "i2" [+ "i" "step"]]] [<= 0 "i2"])
  (do
    (opt-test.check "preserves catches negative step" counterexample (hd R))
    (opt-test.check "step counterexample checks" true
      (smt.check-model [[<= 0 "i"] [= "i2" [+ "i" "step"]] [not [<= 0 "i2"]]] (hd (tl R))))))

(opt-test.check "implies load bounds" proved
  (opt.implies [[<= 0 "start"] [<= "start" "end"] [<= "end" "len"] [<= 0 "i"] [< [+ "start" "i"] "end"]]
               [and [<= 0 [+ "start" "i"]] [< [+ "start" "i"] "len"]]))
(opt-test.check "implies-within tight budget" [unknown "out of budget"]
  (opt.implies-within 2 [[<= 0 "a"]] [not [and [< [* 3 "x"] [* 2 "y"]] [< [* 3 "y"] [* 2 "z"]] [< [* 3 "z"] [* 2 "x"]] [> "x" 0]]]))
(opt-test.check "equiv" proved (opt.equiv [[<= 0 "x"]] [< "x" 5] [<= "x" 4]))
(opt-test.check "same" proved (opt.same [[= "y" [+ "x" 1]]] [- "y" 1] "x"))
(opt-test.check "in-range" proved (opt.in-range [[<= 0 "a"] [<= "a" 10] [<= 0 "b"] [<= "b" 20]] [+ "a" "b"] 0 30))
(opt-test.check "fixnum-safe" proved (opt.fixnum-safe [[>= "m" 10] [<= 0 "x"] [< "x" "m"]] "x" "m"))

\\ 4. max-valid and min-valid (monotone positive/negative/empty ranges, unknown propagation, extreme fixnum boundaries).
(opt-test.check "max-valid positive" 7 (opt.max-valid [[<= "i" [- "n" 8]]] (/. K [< [+ "i" K] "n"]) 0 64))
(opt-test.check "max-valid negative" -3 (opt.max-valid [[>= "x" -3]] (/. K [<= K "x"]) -10 -1))
(opt-test.check "max-valid none" none (opt.max-valid [[<= "x" 0]] (/. K [> "x" K]) 0 10))
(opt-test.check "min-valid positive" 8 (opt.min-valid [[>= "i" [- "n" 8]]] (/. K [>= [+ "i" K] "n"]) 0 64))
(opt-test.check "min-valid negative" -5 (opt.min-valid [[<= "x" -5]] (/. K [>= K "x"]) -10 -1))
(opt-test.check "min-valid none" none (opt.min-valid [[>= "x" 10]] (/. K [>= K "x"]) 0 5))

(let _ (smt.budget 2)
     MidHard [not [and [< [* 3 "x"] [* 2 "y"]] [< [* 3 "y"] [* 2 "z"]] [< [* 3 "z"] [* 2 "x"]] [> "x" 0]]]
     MaxU (opt.max-valid [] (/. K (if (= K 4) MidHard [<= 0 1])) 0 8)
     MinU (opt.min-valid [] (/. K (if (= K 4) MidHard [<= 0 1])) 0 8)
     _ (smt.budget 20000)
  (do
    (opt-test.check "max-valid propagates unknown" [unknown "out of budget"] MaxU)
    (opt-test.check "min-valid propagates unknown" [unknown "out of budget"] MinU)))

(let MinFx (- -2305843009213693951 1)
     MaxFx 2305843009213693951
  (do
    (opt-test.check "max-valid singleton at MAX_FIXNUM" MaxFx
      (opt.max-valid [] (/. K [= K K]) MaxFx MaxFx))
    (opt-test.check "min-valid singleton at MIN_FIXNUM" MinFx
      (opt.min-valid [] (/. K true) MinFx MinFx))
    (opt-test.check "max-valid singleton fails at MIN_FIXNUM" none
      (opt.max-valid [] (/. K false) MinFx MinFx))
    (opt-test.check "min-valid singleton fails at MAX_FIXNUM" none
      (opt.min-valid [] (/. K [< K K]) MaxFx MaxFx))))

\\ 5. Which error a rewrite raises: guards checked in order, each raising its own error.
(set opt-test.*sign-first* [[[<= 0 "at"] negative] [[< "at" "len"] past-end]])
(set opt-test.*end-first* [[[< "at" "len"] past-end] [[<= 0 "at"] negative]])

(opt-test.check "guards-ok is the conjunction of the guards" [and [<= 0 "at"] [< "at" "len"]]
  (opt.guards-ok (value opt-test.*sign-first*)))
(let R (opt.same-raise [] (value opt-test.*sign-first*) (value opt-test.*end-first*))
  (do
    (opt-test.check "swapped guards raise another error where both fail" counterexample (hd R))
    (opt-test.check "counterexample fails both guards" true
      (smt.check-model [[< "at" 0] [<= "len" "at"]] (hd (tl R))))))
(opt-test.check "swapped guards cannot both fail once len >= 0" proved
  (opt.same-raise [[<= 0 "len"]] (value opt-test.*sign-first*) (value opt-test.*end-first*)))
(opt-test.check "swapped guards with one error raise it" proved
  (opt.same-raise [] [[[<= 0 "at"] range] [[< "at" "len"] range]] [[[< "at" "len"] range] [[<= 0 "at"] range]]))
(opt-test.check "a guard an earlier one implies can go" proved
  (opt.same-raise [] [[[<= 0 "at"] negative] [[<= -5 "at"] below]] [[[<= 0 "at"] negative]]))
(opt-test.check "a guard raising its error first is caught" counterexample
  (hd (opt.same-raise [] [[[< "at" "len"] past-end]] (value opt-test.*sign-first*))))
(opt-test.check "same-raise detects vacuous assumptions" vacuous
  (opt.same-raise [[<= "start" "end"] [< "end" "start"]] (value opt-test.*sign-first*) (value opt-test.*end-first*)))
(opt-test.check "swapped guards: same states and errors once len >= 0"
  [no-new-raise proved no-lost-raise proved same-when-ok proved]
  (opt.rewrite-safe [[<= 0 "len"]] (opt.guards-ok (value opt-test.*sign-first*))
                    (opt.guards-ok (value opt-test.*end-first*)) [= "at" 0] [= "at" 0]))

\\ 6. Verified e-graph exploration (opt.explore): proves every rule under Assumptions before saturating.
(define opt-test.sum-costs
  [] -> 0
  [X | Xs] -> (+ X (opt-test.sum-costs Xs)))

\\ Cost model: multiplication costs 5, addition/subtraction cost 2, leaves cost 1.
(define opt-test.inst-cost
  _ [] -> 1
  Op ChildCosts -> (+ (if (= Op *) 5 2) (opt-test.sum-costs ChildCosts)))

(let Assumps [[<= 0 "start"] [<= "start" "end"] [= "len" [- "end" "start"]]]
     Rules [(egraph.rule "len-fold" [- "end" "start"] "len")
            (egraph.rule "add-zero" [+ ?x 0] ?x)
            (egraph.rule "mul-2-add" [* ?x 2] [+ ?x ?x])
            (egraph.rule "sub-cancel" [- [+ ?x ?y] ?y] ?x)]
     Res (opt.explore Assumps [+ [* [- [+ "end" 4] 4] 2] 0] Rules 10 500 (fn opt-test.inst-cost))
     Res2 (opt.explore Assumps [+ [- "end" "start"] 0] Rules 10 500 (fn opt-test.inst-cost))
  (do
    (opt-test.check "explore succeeds on proved rules" ok (hd Res))
    (opt-test.check "explore strength-reduces (* (- (+ end 4) 4) 2) + 0 to (+ end end)"
      [+ "end" "end"] (nth 2 Res))
    (opt-test.check "explore folds contextual (- end start) + 0 to len"
      [ok "len"] [(hd Res2) (nth 2 Res2)])))

(let Assumps [[<= 0 "x"]]
     BadRules [(egraph.rule "add-zero" [+ ?x 0] ?x)
               (egraph.rule "bogus-sub" [- ?x ?y] [- ?y ?x])]
     Res (opt.explore Assumps [- "x" 1] BadRules 10 500 (fn egraph.ast-size))
     Bad (nth 2 Res)
     First (hd Bad)
     Verdict (nth 2 First)
  (do
    (opt-test.check "explore rejects unproved rules" rejected (hd Res))
    (opt-test.check "explore names only the unproved rule" "bogus-sub" (hd First))
    (opt-test.check "explore returns counterexample verdict" counterexample (hd Verdict))
    (opt-test.check "explore counterexample refutes bogus-sub" true
      (smt.check-model (append Assumps [[not [= [- ?x ?y] [- ?y ?x]]]]) (nth 2 Verdict)))))

(opt-test.check "explore detects vacuous assumptions" vacuous
  (opt.explore [[<= "start" "end"] [< "end" "start"]] "start"
               [(egraph.rule "id" ?x ?x)] 5 100 (fn egraph.ast-size)))

(output "~A checks, ~A failed~%" (value opt-test.*passed*) (value opt-test.*failed*))
