\\ Tests for tools/scan-bytecode.shenmod (CFG-aware bytecode Datalog scanner).
\\ Self-contained: tests hand-built .sbc code objects and a small local Shen function,
\\ independent of lowerer optimization choices in other modules.
\\   build/shen-jit eval -m tools/scan-bytecode.shenmod -l tests/scan_bytecode.shen

(set scan-test.*passed* 0)
(set scan-test.*failed* 0)

(define scan-test.check
  Name Expected Got -> (if (= Got Expected)
                           (set scan-test.*passed* (+ 1 (value scan-test.*passed*)))
                           (do (output "FAIL ~A: expected ~S, got ~S~%" Name Expected Got)
                               (set scan-test.*failed* (+ 1 (value scan-test.*failed*))))))

(define scan-test.has-op?
  Op Ops -> (not (empty? (mapcan (/. Row (if (= (hd (tl Row)) Op) [true] [])) Ops))))

(define scan-test.has-item?
  X Rows -> (not (empty? (mapcan (/. Row (if (= (hd (tl Row)) X) [true] [])) Rows))))

\\ 1. Synthetic .sbc: loop/again with unhandled error path, caught error path, nested loops
\\    (including multiple agains in the inner loop), self tail-call loop, inlined marker,
\\    computed calls vs a real function named `dynamic`, primitives separate from calls,
\\    and open call / open tail-call counting.
(set scan-test.*sbc*
  (let Q (n->string 34)
       Bs (n->string 92)
    (@s "(defun f-unhandled (code f-unhandled 2 6 (0 " Q "err" Bs "x21" Q ") "
        "((loop 10) (word-unless>= 0 1 11) (return 2) (label 11) (inline helper 2) "
        "(word-unless< 0 (const 0) 12) (jump 13) "
        "(label 12) (call-sealed 3 3 shen.app 1) (prim 3 simple-error (const 1)) "
        "(label 13) (word+ 0 0 (const 0)) (again 10)) ())) "

        "(defun f-caught (code f-caught 2 6 (-5 " Q "boom" Q ") "
        "((loop 20) (push-handler 21) (prim 3 simple-error (const 1)) (pop-handler) (jump 22) "
        "(label 21) (exception 3) (label 22) (again 20)) ())) "

        "(defun f-nested (code f-nested 2 8 (1) "
        "((loop 10) (word-unless>= 0 1 11) (return 2) (label 11) "
        "(loop 12) (word-unless>= 3 1 13) (jump 15) (label 13) "
        "(call 4 4 expensive 1) (word-unless= 3 (const 0) 14) (word+ 3 3 (const 0)) (again 12) "
        "(label 14) (word+ 3 3 (const 0)) (again 12) "
        "(label 15) (word+ 0 0 (const 0)) (again 10)) ())) "

        "(defun f-self-sealed (code f-self-sealed 2 6 (0 1 " Q "neg" Q ") "
        "((prim 4 < 2 (const 0)) (jump-if-false 4 1) (prim 5 simple-error (const 2)) "
        "(label 1) (prim 4 = 2 (const 0)) (jump-if-false 4 2) (return 3) "
        "(label 2) (prim 2 - 2 (const 1)) (tail-call-sealed 0 f-self-sealed 2)) ())) "

        "(defun f-self (code f-self 2 6 (0 1 " Q "neg" Q ") "
        "((prim 4 < 2 (const 0)) (jump-if-false 4 1) (prim 5 simple-error (const 2)) "
        "(label 1) (prim 4 = 2 (const 0)) (jump-if-false 4 2) (return 3) "
        "(label 2) (prim 2 - 2 (const 1)) (tail-call 0 f-self 2)) ())) "

        "(defun dynamic (code dynamic 1 4 () ((prim 3 tl 2) (return 3)) ())) "
        "(defun f-computed (code f-computed 2 6 () ((loop 1) (call-value 4 3 1) (again 1)) ())) "
        "(defun f-open-tail (code f-open-tail 1 4 () ((tail-call 0 foo 1)) ()))")))

(let Codes (scan.sbc-read-string (value scan-test.*sbc*))
     Db (scan.analyze-codes Codes)
     ClosedDb (scan.analyze-closed-codes Codes)
     UOps (scan.cycle-ops f-unhandled 10 Db)
     UCalls (scan.cycle-calls f-unhandled 10 Db)
     UPrims (scan.cycle-prims f-unhandled 10 Db)
     CPrims (scan.cycle-prims f-caught 20 Db)
     OuterCalls (scan.cycle-calls f-nested 10 Db)
     OuterPcs (scan.cycle-pcs f-nested 10 Db)
     InnerPcs (scan.cycle-pcs f-nested 12 Db)
     SelfOps (scan.cycle-ops f-self-sealed -1 ClosedDb)
     SelfPrims (scan.cycle-prims f-self-sealed -1 ClosedDb)
     Consts1 (nth 5 (nth 1 Codes))
     Consts2 (nth 5 (nth 2 Codes))
  (do
    (scan-test.check "sbc parsed 8 functions" 8 (length Codes))
    (scan-test.check "sbc parsed integer 0" 0 (hd Consts1))
    (scan-test.check "sbc parsed hex escape" "err!" (hd (tl Consts1)))
    (scan-test.check "sbc parsed negative int" -5 (hd Consts2))

    (scan-test.check "unhandled error call off cycle" false (scan-test.has-item? shen.app UCalls))
    (scan-test.check "unhandled simple-error off cycle" false (scan-test.has-item? simple-error UPrims))
    (scan-test.check "loop head on cycle" true (scan-test.has-op? word-unless>= UOps))
    (scan-test.check "inlined helper recorded" true (element? helper (scan.fn-inlined f-unhandled Db)))
    (scan-test.check "caught simple-error stays on cycle" true (scan-test.has-item? simple-error CPrims))

    \\ Nested loops: outer loop includes inner loop's calls and both inner back-edge paths; inner excludes outer.
    (scan-test.check "nested outer records inner loop" [12] (scan.inner-loops f-nested 10 Db))
    (scan-test.check "nested inner has no inner loop" [] (scan.inner-loops f-nested 12 Db))
    (scan-test.check "outer cycle sees inner call expensive" true (scan-test.has-item? expensive OuterCalls))
    (scan-test.check "outer cycle includes all inner PCs" []
      (mapcan (/. Pc (if (element? Pc OuterPcs) [] [Pc])) InnerPcs))
    (scan-test.check "inner cycle excludes outer head PC 0" false (element? 0 InnerPcs))

    \\ Confirmed closed self tail-call loop vs open possible self-recursion.
    (scan-test.check "closed sealed self tail-call loop confirmed" [[0 -1]] (scan.loop-heads f-self-sealed ClosedDb))
    (scan-test.check "closed self loop excludes unhandled simple-error" false (scan-test.has-item? simple-error SelfPrims))
    (scan-test.check "closed self loop includes subtraction prim" true (scan-test.has-item? - SelfPrims))
    (scan-test.check "closed self loop has tail-call-sealed on cycle" true (scan-test.has-op? tail-call-sealed SelfOps))
    (scan-test.check "open self tail-call is not a confirmed loop" [] (scan.loop-heads f-self Db))
    (scan-test.check "open self tail-call is reported as possible recursion with site and kind"
      [[0 -1 9 tail-call]] (scan.possible-loops f-self Db))
    (scan-test.check "open self tail-call has one possible loop head"
      [[0 -1]] (scan.possible-loop-heads f-self Db))
    (scan-test.check "fn-calls excludes primitives" [f-self] (scan.fn-calls f-self Db))
    (scan-test.check "fn-prims lists primitives" true (element? - (scan.fn-prims f-self Db)))

    \\ Computed calls stay visible in cycle-computed and never join with a real function named `dynamic`.
    (scan-test.check "computed does not reach dynamic" false (element? dynamic (scan.fn-reaches f-computed Db)))
    (scan-test.check "computed does not reach tl prim" false (element? tl (scan.fn-reaches-prims f-computed Db)))
    (scan-test.check "computed call-value visible on cycle" [[1 call-value]] (scan.cycle-computed f-computed 1 Db))

    \\ Open calls include both open call (expensive) and open tail-call (f-self, foo) with kind.
    (let Open (scan.open-calls Db)
      (do
        (scan-test.check "open-calls counts call and tail-call" 3 (length Open))
        (scan-test.check "open-calls preserves call row" true (element? [f-nested 8 expensive call] Open))
        (scan-test.check "open-calls preserves self tail-call row" true (element? [f-self 9 f-self tail-call] Open))
        (scan-test.check "open-calls preserves open tail-call row" true (element? [f-open-tail 0 foo tail-call] Open))))))

\\ 2. .sbc reader edge cases: unexpected ), MIN_FIXNUM, floats (positive, negative, scientific).
(scan-test.check "unexpected ) raises" "sbc: unexpected )"
  (trap-error (do (scan.sbc-read-string ")") ok) (/. E (error-to-string E))))

(let Codes (scan.sbc-read-string
             "(defun num-test (code num-test 0 2 (-2305843009213693952 1.5 -0.25 1e-5 -1.25e+10 .5 -.5 +.5 +.5tag 1e-5x 1e .) ((return (const 0))) ()))")
     Cs (nth 5 (hd Codes))
  (do
    (scan-test.check "sbc MIN_FIXNUM exact fixnum" true
      (and (shen-jit.fixnum? (nth 1 Cs)) (= (nth 1 Cs) (- -2305843009213693951 1))))
    (scan-test.check "sbc float 1.5" true (and (number? (nth 2 Cs)) (= (nth 2 Cs) 1.5)))
    (scan-test.check "sbc float -0.25" true (and (number? (nth 3 Cs)) (= (nth 3 Cs) -0.25)))
    (scan-test.check "sbc float 1e-5" true (and (number? (nth 4 Cs)) (> (nth 4 Cs) 0) (< (nth 4 Cs) 1)))
    (scan-test.check "sbc float -1.25e+10" true (and (number? (nth 5 Cs)) (< (nth 5 Cs) -1000000000)))
    (scan-test.check "sbc float .5" true (and (number? (nth 6 Cs)) (= (nth 6 Cs) 0.5)))
    (scan-test.check "sbc float -.5" true (and (number? (nth 7 Cs)) (= (nth 7 Cs) -0.5)))
    (scan-test.check "sbc symbol +.5 kept as symbol" true (and (shen-jit.symbol? (nth 8 Cs)) (= (nth 8 Cs) (intern "+.5"))))
    (scan-test.check "sbc symbol +.5tag kept as symbol" true (and (shen-jit.symbol? (nth 9 Cs)) (= (nth 9 Cs) (intern "+.5tag"))))
    (scan-test.check "sbc symbol 1e-5x kept as symbol" true (and (shen-jit.symbol? (nth 10 Cs)) (= (nth 10 Cs) (intern "1e-5x"))))
    (scan-test.check "sbc symbol 1e kept as symbol" true (and (shen-jit.symbol? (nth 11 Cs)) (= (nth 11 Cs) (intern "1e"))))
    (scan-test.check "sbc symbol . kept as symbol" true (and (shen-jit.symbol? (nth 12 Cs)) (= (nth 12 Cs) (intern "."))))))

\\ 3. Review regressions: control-flow loop nesting (shared PC 0, inner again after outer tail-call,
\\    first entry through inner back-edge), unreachable explicit loops, arity-mismatched and
\\    unreachable self tail-calls, and handler paths (jump-if-false vs total primitives).
(let Q (n->string 34)
     Codes (scan.sbc-read-string
             (@s "(defun f-shared-pc0 (code f-shared-pc0 2 8 (0 1) "
                 "((loop 12) (word-unless>= 0 1 13) (tail-call-sealed 0 f-shared-pc0 2) "
                 "(label 13) (prim 4 address-> 2 (const 0) (const 1)) (again 12)) ())) "
                 "(defun f-after-back (code f-after-back 2 8 (0 1) "
                 "((move 4 2) (loop 12) (word-unless>= 0 1 13) (tail-call-sealed 0 f-after-back 2) "
                 "(label 13) (prim 5 address-> 2 (const 0) (const 1)) (again 12)) ())) "
                 "(defun f-enter-again (code f-enter-again 1 6 (0 1) "
                 "((jump 11) (loop 10) (word-unless>= 0 1 12) (tail-call-sealed 0 f-enter-again 1) "
                 "(label 12) (label 11) (again 10)) ())) "
                 "(defun f-dead-loop (code f-dead-loop 1 4 (" Q "stop" Q ") "
                 "((prim 3 simple-error (const 0)) (loop 7) (again 7)) ())) "
                 "(defun f-bad-arity (code f-bad-arity 1 4 () ((tail-call 0 f-bad-arity 0)) ())) "
                 "(defun f-dead-self (code f-dead-self 1 4 (" Q "stop" Q ") "
                 "((prim 3 simple-error (const 0)) (tail-call 0 f-dead-self 1)) ())) "
                 "(defun f-dup (code f-dup 1 4 (" Q "stop" Q ") "
                 "((prim 3 simple-error (const 0)) (tail-call 0 f-dup 1)) ())) "
                 "(defun f-dup (code f-dup 1 4 (42) "
                 "((move 3 2) (return (const 0))) ())) "
                 "(defun f-cap-oom (code f-cap-oom 1 6 () "
                 "((push-handler 1) (closure 3 0 2) (pop-handler) (return 3) (label 1) (exception 4) (tail-call 0 f-cap-oom 1)) "
                 "((code lambda 1 4 () ((capture 3 0) (return 3)) ())))) "
                 "(defun f-nocap (code f-nocap 1 6 () "
                 "((push-handler 1) (closure 3 0) (pop-handler) (return 3) (label 1) (exception 4) (tail-call 0 f-nocap 1)) "
                 "((code lambda 1 3 () ((return 2)) ()))))"))
     ClosedDb (scan.analyze-closed-codes Codes)
     Db (scan.analyze-codes Codes)
  (do
    (scan-test.check "shared PC 0: outer self-loop sees inner loop 12" [12] (scan.inner-loops f-shared-pc0 -1 ClosedDb))
    (scan-test.check "shared PC 0: outer cycle includes address->" true
      (scan-test.has-item? address-> (scan.cycle-prims f-shared-pc0 -1 ClosedDb)))
    (scan-test.check "shared PC 0: inner loop 12 excludes tail-call-sealed" false
      (scan-test.has-op? tail-call-sealed (scan.cycle-ops f-shared-pc0 12 ClosedDb)))
    (scan-test.check "inner again after outer tail: outer sees inner 12" [12] (scan.inner-loops f-after-back -1 ClosedDb))
    (scan-test.check "inner again after outer tail: outer cycle includes address->" true
      (scan-test.has-item? address-> (scan.cycle-prims f-after-back -1 ClosedDb)))
    (scan-test.check "enter via inner again: self-loop and loop 10 both active" [[0 -1] [1 10]]
      (scan.loop-heads f-enter-again ClosedDb))
    (scan-test.check "enter via inner again: self-loop sees inner loop 10" [10]
      (scan.inner-loops f-enter-again -1 ClosedDb))
    (scan-test.check "enter via inner again: self-loop cycle includes tail-call-sealed" true
      (scan-test.has-op? tail-call-sealed (scan.cycle-ops f-enter-again -1 ClosedDb)))
    (scan-test.check "unreachable explicit loop is not reported" [] (scan.loop-heads f-dead-loop Db))
    (scan-test.check "unreachable explicit loop has no cycle ops" [] (scan.cycle-ops f-dead-loop 7 Db))
    (scan-test.check "arity-mismatched self tail-call is not a loop" [] (scan.possible-loops f-bad-arity Db))
    (scan-test.check "unreachable self tail-call is not a loop" [] (scan.possible-loops f-dead-self Db))
    (scan-test.check "repeated defun keeps last definition only (no spurious loop)" [] (scan.possible-loops f-dup Db))
    (scan-test.check "repeated defun ignores first definition prims" [] (scan.fn-prims f-dup Db))
    (scan-test.check "closure with captures in trap-error keeps handler edge" [[0 -1 6 tail-call]] (scan.possible-loops f-cap-oom Db))
    (scan-test.check "zero-capture closure in trap-error has no handler edge" [] (scan.possible-loops f-nocap Db))))

\\ 3b. Control-flow loop nesting (outer head after inner head), entry-point arity routing,
\\     loop Boolean-clobbering soundness, and arity-checked callee effect attribution.
(let Codes (scan.sbc-read-string
             (@s "(defun f-rev-nested (code f-rev-nested 2 8 (1) "
                 "((jump 9) (loop 3) (word-unless>= 0 1 5) (jump 12) (label 5) (word+ 0 0 (const 0)) (again 3) "
                 "(label 9) (loop 10) (word-unless>= 2 3 11) (return 2) (label 11) (again 3) "
                 "(label 12) (word- 2 2 (const 0)) (again 10)) ())) "
                 "(defun f-rev-dual (code f-rev-dual 2 8 (1) "
                 "((jump-if-false 2 9) (loop 3) (word-unless>= 0 1 5) (jump 12) (label 5) (word+ 0 0 (const 0)) (again 3) "
                 "(label 9) (loop 10) (word-unless>= 2 3 11) (return 2) (label 11) (again 3) "
                 "(label 12) (word- 2 2 (const 0)) (again 10)) ())) "
                 "(defun f-entry-loop (code f-entry-loop 1 6 (0 1 42) "
                 "((entry 2 10) (return (const 0)) (label 10) (prim 4 = 2 (const 0)) (jump-if-false 4 11) "
                 "(return 3) (label 11) (prim 2 - 2 (const 1)) (tail-call-sealed 0 f-entry-loop 2)) ())) "
                 "(defun f-entry-once (code f-entry-once 1 6 () "
                 "((entry 2 10) (return 2) (label 10) (tail-call 0 f-entry-once 1)) ())) "
                 "(defun f-entry-ping (code f-entry-ping 1 6 (0 1) "
                 "((entry 2 10) (move 3 2) (tail-call 0 f-entry-ping 2) (label 10) "
                 "(prim 4 = 2 (const 0)) (jump-if-false 4 11) (return 3) (label 11) "
                 "(prim 2 - 2 (const 1)) (tail-call 0 f-entry-ping 1)) ())) "
                 "(defun f-loop-clobber-bool (code f-loop-clobber-bool 1 6 () "
                 "((push-handler 9) (prim 3 number? 2) (loop 1) (jump-if-false 3 2) (move 3 2) (again 1) "
                 "(label 2) (pop-handler) (return 3) (label 9) (exception 4) (tail-call 0 f-loop-clobber-bool 1)) ())) "
                 "(defun g-leaf (code g-leaf 1 4 () ((prim 3 tl 2) (return 3)) ())) "
                 "(defun g-two-entry (code g-two-entry 1 6 (42) "
                 "((entry 2 10) (prim 3 hd 2) (tail-call 0 g-leaf 1) (label 10) (return (const 0))) ())) "
                 "(defun c-call-1 (code c-call-1 1 6 () ((tail-call 0 g-two-entry 1)) ())) "
                 "(defun c-call-2 (code c-call-2 2 6 () ((tail-call 0 g-two-entry 2)) ())) "
                 "(defun c-call-3 (code c-call-3 3 8 () ((tail-call 0 g-two-entry 3)) ())) "
                 "(defun g-rebound-2 (code g-rebound-2 2 5 () ((prim 4 hd 2) (return 4)) ())) "
                 "(defun g-rebound-1 (code g-rebound-1 1 4 () ((prim 3 hd 2) (return 3)) ())) "
                 "(defun c-saved-sealed (code c-saved-sealed 1 6 () ((call-sealed 3 3 g-rebound-1 1) (return 3)) ())) "
                 "(defun c-rebound-sealed (code c-rebound-sealed 1 7 (1) "
                 "((call-sealed 3 3 g-rebound-2 1) (prim 2 - 2 (const 0)) (tail-call 0 c-rebound-sealed 1)) ())) "
                 "(defun c-rebound-open (code c-rebound-open 1 7 (1) "
                 "((call 3 3 g-rebound-2 1) (prim 2 - 2 (const 0)) (tail-call 0 c-rebound-open 1)) ())) "
                 "(defun f-mutual-entries (code f-mutual-entries 1 6 (0 1) "
                 "((entry 2 10) (prim 4 = 2 (const 0)) (jump-if-false 4 1) (tail-call-sealed 0 f-mutual-entries 1) "
                 "(label 1) (move 3 2) (tail-call-sealed 0 f-mutual-entries 2) (label 10) "
                 "(prim 4 = 2 (const 0)) (jump-if-false 4 11) (tail-call-sealed 0 f-mutual-entries 2) "
                 "(label 11) (prim 2 - 2 (const 1)) (tail-call-sealed 0 f-mutual-entries 1)) ())) "
                 "(defun g-shared-branch (code g-shared-branch 1 6 (1 2) "
                 "((entry 2 10) (prim 3 number? 2) (jump 20) (label 10) (move 3 2) (label 20) "
                 "(push-handler 30) (jump-if-false 3 21) (pop-handler) (return (const 0)) "
                 "(label 21) (pop-handler) (return (const 1)) (label 30) (exception 4) (prim 4 hd 2) (return 4)) ())) "
                 "(defun c-shared-1 (code c-shared-1 1 4 () ((tail-call 0 g-shared-branch 1)) ())) "
                 "(defun c-shared-2 (code c-shared-2 2 5 () ((tail-call 0 g-shared-branch 2)) ())) "
                 "(defun c-shared-1-sealed (code c-shared-1-sealed 1 4 () ((tail-call-sealed 0 g-shared-branch 1)) ())) "
                 "(defun c-shared-2-sealed (code c-shared-2-sealed 2 5 () ((tail-call-sealed 0 g-shared-branch 2)) ())) "
                 "(defun g-shared-once (code g-shared-once 1 6 (1 2) "
                 "((entry 2 10) (prim 3 number? 2) (jump 20) (label 10) (move 3 2) (label 20) "
                 "(push-handler 30) (jump-if-false 3 21) (pop-handler) (return (const 0)) "
                 "(label 21) (pop-handler) (return (const 1)) (label 30) (exception 4) (tail-call 0 g-shared-once 1)) ()))"))
     Db (scan.analyze-codes Codes)
     ClosedDb (scan.analyze-closed-codes Codes)
  (do
    (scan-test.check "reversed layout: both inner 3 and outer 10 active" [[1 3] [8 10]]
      (scan.loop-heads f-rev-nested Db))
    (scan-test.check "reversed layout: outer 10 sees inner 3" [3]
      (scan.inner-loops f-rev-nested 10 Db))
    (scan-test.check "reversed layout: inner 3 has no inner loops" []
      (scan.inner-loops f-rev-nested 3 Db))
    (scan-test.check "reversed layout: outer 10 includes inner word+" true
      (scan-test.has-op? word+ (scan.cycle-ops f-rev-nested 10 Db)))
    (scan-test.check "reversed layout: inner 3 excludes outer word-" false
      (scan-test.has-op? word- (scan.cycle-ops f-rev-nested 3 Db)))
    (scan-test.check "reversed dual-entry layout: both inner 3 and outer 10 active" [[1 3] [8 10]]
      (scan.loop-heads f-rev-dual Db))
    (scan-test.check "entry 2 closed sealed self-tail-call confirmed as secondary loop" [[2 -2]]
      (scan.loop-heads f-entry-loop ClosedDb))
    (scan-test.check "entry 2 loop cycle includes tail-call-sealed" true
      (scan-test.has-op? tail-call-sealed (scan.cycle-ops f-entry-loop -2 ClosedDb)))
    (scan-test.check "entry 2 calling entry 1 once is not a loop or possible loop" true
      (and (empty? (scan.loop-heads f-entry-once Db))
           (empty? (scan.possible-loops f-entry-once Db))))
    (scan-test.check "mutual open entry 1 <-> entry 2 reports both as possible loops with sites"
      [[0 -1 9 tail-call] [3 -2 2 tail-call]]
      (scan.possible-loops f-entry-ping Db))
    (scan-test.check "mutual open entry 1 <-> entry 2 reports two distinct possible heads"
      [[0 -1] [3 -2]]
      (scan.possible-loop-heads f-entry-ping Db))
    (scan-test.check "loop clobbering Boolean slot keeps confirmed inner loop and handler possible loop" true
      (and (= (scan.loop-heads f-loop-clobber-bool Db) [[2 1]])
           (= (scan.possible-loops f-loop-clobber-bool Db) [[0 -1 11 tail-call]])))
    (scan-test.check "open 1-arg call does not confirm callee body, but possible-reaches enters 1-arg body" true
      (and (empty? (scan.fn-reaches-prims c-call-1 Db))
           (element? hd (scan.fn-possible-reaches-prims c-call-1 Db))
           (element? tl (scan.fn-possible-reaches-prims c-call-1 Db))
           (element? g-leaf (scan.fn-possible-reaches c-call-1 Db))))
    (scan-test.check "open 2-arg call possible-reaches enters 2-arg body only (no hd or g-leaf)" true
      (and (element? g-two-entry (scan.fn-calls c-call-2 Db))
           (empty? (scan.fn-possible-reaches-prims c-call-2 Db))
           (not (element? g-leaf (scan.fn-possible-reaches c-call-2 Db)))))
    (scan-test.check "open 3-arg call keeps attempted call visible without entering body" true
      (and (element? g-two-entry (scan.fn-calls c-call-3 Db))
           (element? g-two-entry (scan.fn-reaches c-call-3 Db))
           (empty? (scan.fn-possible-reaches-prims c-call-3 Db))
           (not (element? g-leaf (scan.fn-possible-reaches c-call-3 Db)))))
    (scan-test.check "rebound sealed call keeps fallthrough possible loop without entering new binary body" true
      (and (= (scan.possible-loops c-rebound-sealed Db) [[0 -1 2 tail-call]])
           (element? g-rebound-2 (scan.fn-calls c-rebound-sealed Db))
           (element? - (scan.fn-reaches-prims c-rebound-sealed Db))
           (not (element? hd (scan.fn-reaches-prims c-rebound-sealed Db)))))
    (scan-test.check "same-arity rebound sealed call stays unresolved in confirmed and flags uncertainty in possible" true
      (and (= (scan.fn-calls c-saved-sealed Db) [g-rebound-1])
           (empty? (scan.fn-reaches-prims c-saved-sealed Db))
           (= (scan.fn-reaches-unresolved c-saved-sealed Db) [[c-saved-sealed 0 g-rebound-1 call-sealed]])
           (not (scan.fn-complete? c-saved-sealed Db))
           (= (scan.fn-possible-reaches-prims c-saved-sealed Db) [hd])
           (= (scan.fn-possible-unresolved c-saved-sealed Db) [[c-saved-sealed 0 g-rebound-1 call-sealed]])
           (= (scan.fn-unresolved-sealed c-saved-sealed Db) [[0 g-rebound-1 call-sealed]])
           (element? [c-saved-sealed 0 g-rebound-1 call-sealed] (scan.unresolved-sealed Db))))
    (scan-test.check "rebound open call keeps fallthrough possible loop without entering new binary body" true
      (and (= (scan.possible-loops c-rebound-open Db) [[0 -1 2 tail-call]])
           (element? g-rebound-2 (scan.fn-calls c-rebound-open Db))
           (element? - (scan.fn-reaches-prims c-rebound-open Db))
           (not (element? hd (scan.fn-reaches-prims c-rebound-open Db)))))
    (scan-test.check "mutual two-entry closed loops: both heads confirmed" [[0 -1] [7 -2]]
      (scan.loop-heads f-mutual-entries ClosedDb))
    (scan-test.check "mutual two-entry loops: function-wide inner-loops is acyclic (-1)" []
      (scan.inner-loops f-mutual-entries -1 ClosedDb))
    (scan-test.check "mutual two-entry loops: function-wide inner-loops is acyclic (-2)" []
      (scan.inner-loops f-mutual-entries -2 ClosedDb))
    (scan-test.check "mutual two-entry loops: per-entry nesting from entry 1 sees -2 inside -1" [-2]
      (scan.entry-inner-loops f-mutual-entries 1 -1 ClosedDb))
    (scan-test.check "mutual two-entry loops: per-entry nesting from entry 2 sees -1 inside -2" [-1]
      (scan.entry-inner-loops f-mutual-entries 2 -2 ClosedDb))
    (scan-test.check "entry-specific Booleans (closed sealed): 1-arg excludes handler hd and keeps number?" true
      (and (not (element? hd (scan.fn-reaches-prims c-shared-1-sealed ClosedDb)))
           (element? number? (scan.fn-reaches-prims c-shared-1-sealed ClosedDb))))
    (scan-test.check "entry-specific Booleans (closed sealed): 2-arg confirms handler hd" true
      (element? hd (scan.fn-reaches-prims c-shared-2-sealed ClosedDb)))
    (scan-test.check "entry-specific Booleans (open possible): 1-arg excludes hd, 2-arg includes hd" true
      (and (not (element? hd (scan.fn-possible-reaches-prims c-shared-1 Db)))
           (element? number? (scan.fn-possible-reaches-prims c-shared-1 Db))
           (element? hd (scan.fn-possible-reaches-prims c-shared-2 Db))))
    (scan-test.check "entry-specific Booleans: entry 2 raising once into entry 1 is not a loop" true
      (and (empty? (scan.loop-heads g-shared-once Db))
           (empty? (scan.possible-loops g-shared-once Db))))))

\\ 3c. Single-file .sbc vs. full load set: cross-file redefinition, same-name tail-call-sealed
\\     uncertainty, and fallthrough pruning after resolved sealed arity mismatches.
(let CoreSbc (@s "(defun h-stage (code h-stage 1 4 () ((prim 3 hd 2) (return 3)) ())) "
                 "(defun c-stage (code c-stage 1 6 () ((call-sealed 3 3 h-stage 1) (return 3)) ())) "
                 "(defun f-sealed-self (code f-sealed-self 1 5 (0 1) "
                 "((prim 3 = 2 (const 0)) (jump-if-false 3 1) (return (const 0)) "
                 "(label 1) (prim 2 - 2 (const 1)) (tail-call-sealed 0 f-sealed-self 1)) ())) "
                 "(defun g-closed-2 (code g-closed-2 2 5 () ((prim 4 hd 2) (return 4)) ())) "
                 "(defun c-closed-bad (code c-closed-bad 1 7 (1) "
                 "((call-sealed 3 3 g-closed-2 1) (prim 2 - 2 (const 0)) (tail-call-sealed 0 c-closed-bad 1)) ())) "
                 "(defun c-closed-bad-caught (code c-closed-bad-caught 1 7 (1) "
                 "((push-handler 1) (call-sealed 3 3 g-closed-2 1) (pop-handler) (prim 2 - 2 (const 0)) "
                 "(return 2) (label 1) (exception 4) (tail-call-sealed 0 c-closed-bad-caught 1)) ())) "
                 "(defun c-ext-sealed (code c-ext-sealed 1 6 () ((call-sealed 3 3 ext-missing 1) (return 3)) ())) "
                 "(defun h-bind (code unrelated-label 1 4 () ((return 2)) ())) "
                 "(defun other-bind (code h-bind 2 5 () ((return 2)) ())) "
                 "(defun c-bind (code c-bind 1 7 (3) ((call-sealed 3 3 h-bind 1) (prim 3 * 3 (const 0)) (return 3)) ()))")
     SysSbc "(defun h-stage (code h-stage 1 4 (1) ((prim 3 + 2 (const 0)) (return 3)) ()))"
     SingleDb (scan.analyze-sbc-string CoreSbc)
     FullDb (scan.analyze-closed-codes (append (scan.sbc-read-string CoreSbc) (scan.sbc-read-string SysSbc)))
  (do
    (scan-test.check "single-file .sbc keeps sealed target unresolved" [[0 h-stage call-sealed]]
      (scan.fn-unresolved-sealed c-stage SingleDb))
    (scan-test.check "single-file .sbc does not prematurely attribute core hd" []
      (scan.fn-reaches-prims c-stage SingleDb))
    (scan-test.check "full load set resolves cross-file redefinition to sys +" [+]
      (scan.fn-reaches-prims c-stage FullDb))
    (scan-test.check "full load set clears unresolved sealed call for h-stage" []
      (scan.fn-unresolved-sealed c-stage FullDb))
    (scan-test.check "full load set keeps missing external sealed target unresolved" [[0 ext-missing call-sealed]]
      (scan.fn-unresolved-sealed c-ext-sealed FullDb))
    (scan-test.check "non-closed same-name tail-call-sealed is not reported as confirmed loop" []
      (scan.loop-heads f-sealed-self SingleDb))
    (scan-test.check "non-closed same-name tail-call-sealed is reported as possible self-recursion" [[0 -1 5 tail-call-sealed]]
      (scan.possible-loops f-sealed-self SingleDb))
    (scan-test.check "non-closed same-name tail-call-sealed stays in unresolved-sealed" [[5 f-sealed-self tail-call-sealed]]
      (scan.fn-unresolved-sealed f-sealed-self SingleDb))
    (scan-test.check "non-closed same-name tail-call-sealed stays visible in fn-calls" [f-sealed-self]
      (scan.fn-calls f-sealed-self SingleDb))
    (scan-test.check "closed load set confirms same-name tail-call-sealed as self-loop" [[0 -1]]
      (scan.loop-heads f-sealed-self FullDb))
    (scan-test.check "closed load set clears possible-loops on confirmed self-loop" []
      (scan.possible-loops f-sealed-self FullDb))
    (scan-test.check "closed load set clears unresolved-sealed on confirmed self-loop" []
      (scan.fn-unresolved-sealed f-sealed-self FullDb))
    (scan-test.check "non-closed sealed arity mismatch preserves fallthrough possible loop" [[0 -1 2 tail-call-sealed]]
      (scan.possible-loops c-closed-bad SingleDb))
    (scan-test.check "closed resolved arity mismatch keeps attempted call visible" [g-closed-2]
      (scan.fn-calls c-closed-bad FullDb))
    (scan-test.check "closed resolved arity mismatch stops normal fallthrough and omits loop" []
      (scan.loop-heads c-closed-bad FullDb))
    (scan-test.check "closed resolved arity mismatch omits post-call subtraction and callee body" []
      (scan.fn-reaches-prims c-closed-bad FullDb))
    (scan-test.check "closed resolved arity mismatch keeps handler loop" [[0 -1]]
      (scan.loop-heads c-closed-bad-caught FullDb))
    (scan-test.check "closed resolved arity mismatch omits post-call subtraction when caught" []
      (scan.fn-prims c-closed-bad-caught FullDb))
    (scan-test.check "outer defun name resolves binding instead of inner code label (keeps *)" true
      (and (element? * (scan.fn-prims c-bind FullDb))
           (empty? (scan.fn-unresolved-sealed c-bind FullDb))))))

\\ 4. Integration smoke tests via (shen-jit.code F): local countdown, trap-error on jump-if-false
\\    retry, allocating prims in trap-error, known-Boolean joins in trap-error, dead call reachability,
\\    and redefined helper arity mismatch.
(define scan-test.countdown
  0 Acc -> Acc
  N Acc -> (if (< N 0) (simple-error "neg") (scan-test.countdown (- N 1) (+ Acc N))))

(define scan-test.retry-bool
  X -> (trap-error (if X 11 0) (/. E (scan-test.retry-bool true))))

(define scan-test.total-handler
  X -> (trap-error (number? X) (/. E (scan-test.total-handler 0))))

(define scan-test.bool-branch-handler
  X -> (trap-error (if (number? X) 1 2) (/. E (scan-test.bool-branch-handler 0))))

(define scan-test.bool-join-handler
  X -> (trap-error (let P (if (cons? X) (number? X) (string? X)) (if P 1 2))
                   (/. E (scan-test.bool-join-handler 0))))

(define scan-test.bool-not-handler
  X -> (trap-error (if (not (number? X)) 1 2) (/. E (scan-test.bool-not-handler 0))))

(define scan-test.bool-half-join
  X -> (trap-error (let P (if (number? X) true X) (if P 1 2))
                   (/. E (scan-test.bool-half-join 0))))

(define scan-test.const-false-branch
  X -> (let B false (if B (scan-test.const-false-branch X) X)))

(define scan-test.const-true-branch
  X -> (let B true (if B X (scan-test.const-true-branch X))))

(define scan-test.const-joined-branch
  X -> (let B (if (number? X) true false)
         (if B (scan-test.const-joined-branch "done") X)))

(define scan-test.non-bool-guard
  X -> (if 7 (scan-test.non-bool-guard X) X))

(define scan-test.non-bool-caught
  X -> (trap-error (if 7 1 2) (/. E (scan-test.non-bool-caught 0))))

(define scan-test.non-bool-join
  X -> (trap-error (let B (if (number? X) 7 "hi")
                     (if B (scan-test.non-bool-join 1) (scan-test.non-bool-join 2)))
                   (/. E 0)))

(define scan-test.non-bool-mixed
  X -> (trap-error (let B (if (number? X) 7 true) (if B 1 2))
                   (/. E (scan-test.non-bool-mixed 0))))

(define scan-test.true-or-raise
  X -> (let B (if (number? X) 7 true)
         (if B 1 (scan-test.true-or-raise X))))

(define scan-test.false-or-raise
  X -> (let B (if (number? X) 7 false)
         (if B (scan-test.false-or-raise X) 1)))

(define scan-test.guard-narrow-handler
  X -> (trap-error (if X 1 2)
                   (/. E (if X (scan-test.guard-narrow-handler X) 3))))

(define scan-test.guard-narrow-double
  X -> (trap-error (if X 1 2)
                   (/. E (trap-error (if X 3 4)
                                     (/. E2 (scan-test.guard-narrow-double true))))))

(define scan-test.snap-helper
  X -> (+ X 1))

(define scan-test.snap-caller
  X -> (scan-test.snap-helper X))

(set scan-test.*snap* (nth 3 (shen-jit.code scan-test.snap-caller)))

(eval [define scan-test.snap-helper X -> [hd X]])

(define scan-test.cons-oom-handler
  X -> (trap-error (cons X X) (/. E (scan-test.cons-oom-handler 0))))

(define scan-test.vec3-oom-handler
  X -> (trap-error (shen-jit.absvector3 X X X) (/. E (scan-test.vec3-oom-handler 0))))

(define scan-test.dead-helper
  Y -> (hd Y))

(define scan-test.dead-caller
  X -> (do (simple-error "stop") (scan-test.dead-helper X)))

(define scan-test.rebind-self
  X -> (do (eval-kl [defun scan-test.rebind-self [y] [+ y 40]])
           (scan-test.rebind-self X)))

(set scan-test.*rebind-snap* (nth 3 (shen-jit.code scan-test.rebind-self)))

(define scan-test.rebind-callee
  X -> (let A (cons X X)
         (let B (cons A A)
           (let C (cons B B)
             (let D (cons C C)
               (let E (cons D D) (hd X)))))))

(define scan-test.rebind-open-caller
  X -> (do (eval-kl [defun scan-test.rebind-callee [y] [+ y 1]])
           (scan-test.rebind-callee X)))

(set scan-test.*rebind-open-snaps*
     [(nth 3 (shen-jit.code scan-test.rebind-open-caller))
      (nth 3 (shen-jit.code scan-test.rebind-callee))])

(define scan-test.redef-helper
  X -> (hd X))

(define scan-test.redef-caller
  X -> (scan-test.redef-helper X))

\\ Redefine dynamically after scan-test.redef-caller is compiled as a 1-arg call
\\ (file-level load pre-scans arities across the whole file).
(eval [define scan-test.redef-helper X Y -> [hd X]])

(let Db (scan.analyze-fns [scan-test.countdown scan-test.retry-bool scan-test.total-handler
                           scan-test.bool-branch-handler scan-test.bool-join-handler
                           scan-test.bool-not-handler scan-test.bool-half-join
                           scan-test.const-false-branch scan-test.const-true-branch
                           scan-test.const-joined-branch scan-test.non-bool-guard
                           scan-test.non-bool-caught scan-test.non-bool-join
                           scan-test.non-bool-mixed scan-test.true-or-raise
                           scan-test.false-or-raise scan-test.guard-narrow-handler
                           scan-test.guard-narrow-double
                           scan-test.cons-oom-handler scan-test.vec3-oom-handler
                           scan-test.dead-helper scan-test.dead-caller
                           scan-test.redef-helper scan-test.redef-caller])
     RebindDb (scan.analyze-codes [(value scan-test.*rebind-snap*)])
     RebindOpenDb (scan.analyze-codes (value scan-test.*rebind-open-snaps*))
  (do
    (scan-test.check "open local countdown is possible recursion, not a confirmed loop" true
      (and (empty? (scan.loop-heads scan-test.countdown Db))
           (= (scan.possible-loop-heads scan-test.countdown Db) [[0 -1]])))
    (scan-test.check "local countdown reaches simple-error" true (element? simple-error (scan.fn-reaches-prims scan-test.countdown Db)))
    (scan-test.check "self-redefining open tail-call returns 42 in one pass" 42 (scan-test.rebind-self 2))
    (scan-test.check "self-redefining open tail-call is not a confirmed loop" [] (scan.loop-heads scan-test.rebind-self RebindDb))
    (scan-test.check "self-redefining open tail-call is reported as possible recursion" [[0 -1 2 tail-call]]
      (scan.possible-loops scan-test.rebind-self RebindDb))
    (scan-test.check "caller rebinding open callee returns 42 in VM" 42 (scan-test.rebind-open-caller 41))
    (scan-test.check "caller rebinding open callee keeps call visible without confirming supplied hd" true
      (and (element? scan-test.rebind-callee (scan.fn-calls scan-test.rebind-open-caller RebindOpenDb))
           (not (element? hd (scan.fn-reaches-prims scan-test.rebind-open-caller RebindOpenDb)))
           (element? hd (scan.fn-possible-reaches-prims scan-test.rebind-open-caller RebindOpenDb))))
    (scan-test.check "retry-bool runs via handler" 11 (scan-test.retry-bool 7))
    (scan-test.check "retry-bool detected as possible self-recursion" [[0 -1]]
      (scan.possible-loop-heads scan-test.retry-bool Db))
    (scan-test.check "total primitive in trap-error has no loop or possible loop" true
      (and (empty? (scan.loop-heads scan-test.total-handler Db))
           (empty? (scan.possible-loops scan-test.total-handler Db))))
    (scan-test.check "if over total boolean prim in trap-error has no possible loop" []
      (scan.possible-loops scan-test.bool-branch-handler Db))
    (scan-test.check "joined boolean prims in trap-error has no possible loop" []
      (scan.possible-loops scan-test.bool-join-handler Db))
    (scan-test.check "negated boolean prim in trap-error has no possible loop" []
      (scan.possible-loops scan-test.bool-not-handler Db))
    (scan-test.check "half-boolean join runs via handler" 1 (scan-test.bool-half-join "hi"))
    (scan-test.check "half-boolean join keeps handler possible self-recursion" [[0 -1]]
      (scan.possible-loop-heads scan-test.bool-half-join Db))
    (scan-test.check "constant false branch omits dead possible loop" [] (scan.possible-loops scan-test.const-false-branch Db))
    (scan-test.check "constant false branch omits dead call" [] (scan.fn-calls scan-test.const-false-branch Db))
    (scan-test.check "constant true branch omits dead possible loop" [] (scan.possible-loops scan-test.const-true-branch Db))
    (scan-test.check "constant true branch omits dead call" [] (scan.fn-calls scan-test.const-true-branch Db))
    (scan-test.check "joined true/false keeps both branches and possible loop" [[0 -1]]
      (scan.possible-loop-heads scan-test.const-joined-branch Db))
    (scan-test.check "known non-Boolean guard (if 7 ...) omits dead possible loop" []
      (scan.possible-loops scan-test.non-bool-guard Db))
    (scan-test.check "known non-Boolean guard (if 7 ...) omits dead calls" []
      (scan.fn-calls scan-test.non-bool-guard Db))
    (scan-test.check "caught non-Boolean guard takes exception path to possible loop" [[0 -1]]
      (scan.possible-loop-heads scan-test.non-bool-caught Db))
    (scan-test.check "joined non-Booleans (7 / string) omit both normal arms" []
      (scan.possible-loops scan-test.non-bool-join Db))
    (scan-test.check "joined non-Booleans omit dead calls in normal arms" []
      (scan.fn-calls scan-test.non-bool-join Db))
    (scan-test.check "mixed non-Boolean and true keeps exception possible loop" [[0 -1]]
      (scan.possible-loop-heads scan-test.non-bool-mixed Db))
    (scan-test.check "join {true, non-bool} omits unreachable false-arm possible loop" []
      (scan.possible-loops scan-test.true-or-raise Db))
    (scan-test.check "join {true, non-bool} omits unreachable false-arm call" []
      (scan.fn-calls scan-test.true-or-raise Db))
    (scan-test.check "join {false, non-bool} omits unreachable true-arm possible loop" []
      (scan.possible-loops scan-test.false-or-raise Db))
    (scan-test.check "join {false, non-bool} omits unreachable true-arm call" []
      (scan.fn-calls scan-test.false-or-raise Db))
    (scan-test.check "guard narrowed to non-bool on exception edge omits handler possible loop" []
      (scan.possible-loops scan-test.guard-narrow-handler Db))
    (scan-test.check "guard narrowed to non-bool on exception edge omits handler call" []
      (scan.fn-calls scan-test.guard-narrow-handler Db))
    (scan-test.check "guard narrowed to non-bool still takes nested handler edge" [[0 -1]]
      (scan.possible-loop-heads scan-test.guard-narrow-double Db))
    (let SnapDb (scan.analyze-codes [(value scan-test.*snap*)])
      (scan-test.check "snapshot captured at definition time preserves inlined + over redefined hd" true
        (and (element? + (scan.fn-prims scan-test.snap-caller SnapDb))
             (not (element? hd (scan.fn-prims scan-test.snap-caller SnapDb))))))
    (scan-test.check "cons in trap-error keeps OOM handler edge" [[0 -1]]
      (scan.possible-loop-heads scan-test.cons-oom-handler Db))
    (scan-test.check "absvector3 in trap-error keeps OOM handler edge" [[0 -1]]
      (scan.possible-loop-heads scan-test.vec3-oom-handler Db))
    (scan-test.check "dead call excluded from fn-calls" [] (scan.fn-calls scan-test.dead-caller Db))
    (scan-test.check "dead call excluded from open-calls" []
                     (scan.open-calls (scan.analyze-fns [scan-test.dead-caller])))
    (scan-test.check "dead call excluded from fn-reaches" false (element? scan-test.dead-helper (scan.fn-reaches scan-test.dead-caller Db)))
    (scan-test.check "dead callee prim excluded from fn-reaches-prims" false (element? hd (scan.fn-reaches-prims scan-test.dead-caller Db)))
    (scan-test.check "live simple-error still in fn-reaches-prims" true (element? simple-error (scan.fn-reaches-prims scan-test.dead-caller Db)))
    (scan-test.check "redefined helper call stays visible in fn-calls" [scan-test.redef-helper]
                     (scan.fn-calls scan-test.redef-caller Db))
    (scan-test.check "redefined helper arity mismatch excludes hd from confirmed and possible reaches-prims" true
                     (and (not (element? hd (scan.fn-reaches-prims scan-test.redef-caller Db)))
                          (not (element? hd (scan.fn-possible-reaches-prims scan-test.redef-caller Db)))))))

\\ 5. Structural refactor acceptance cases (VM-verified across snapshot and full-load analysis):
\\    (a) top -> mid -> leaf (+ 1) across all 4 open/sealed combinations, plus missing-leaf and computed-call upstream propagation;
\\    (b) unary entry open tail-call -> binary entry sealed tail-call back (whole-cycle classification preserves both heads);
\\    (c) two branches tail-calling the same entry with different call kinds (summary counts 1 head, detailed retains both).
(let AccSbc
     (@s "(defun scan-test.acc-leaf (code scan-test.acc-leaf 1 4 (1) ((prim 3 + 2 (const 0)) (return 3)) ())) "
         "(defun scan-test.acc-mid-ss (code scan-test.acc-mid-ss 1 6 () ((move 5 2) (call-sealed 3 3 scan-test.acc-leaf 1) (return 3)) ())) "
         "(defun scan-test.acc-top-ss (code scan-test.acc-top-ss 1 6 () ((move 5 2) (call-sealed 3 3 scan-test.acc-mid-ss 1) (return 3)) ())) "
         "(defun scan-test.acc-mid-so (code scan-test.acc-mid-so 1 6 () ((move 5 2) (call 3 3 scan-test.acc-leaf 1) (return 3)) ())) "
         "(defun scan-test.acc-top-so (code scan-test.acc-top-so 1 6 () ((move 5 2) (call-sealed 3 3 scan-test.acc-mid-so 1) (return 3)) ())) "
         "(defun scan-test.acc-mid-os (code scan-test.acc-mid-os 1 6 () ((move 5 2) (call-sealed 3 3 scan-test.acc-leaf 1) (return 3)) ())) "
         "(defun scan-test.acc-top-os (code scan-test.acc-top-os 1 6 () ((move 5 2) (call 3 3 scan-test.acc-mid-os 1) (return 3)) ())) "
         "(defun scan-test.acc-mid-oo (code scan-test.acc-mid-oo 1 6 () ((move 5 2) (call 3 3 scan-test.acc-leaf 1) (return 3)) ())) "
         "(defun scan-test.acc-top-oo (code scan-test.acc-top-oo 1 6 () ((move 5 2) (call 3 3 scan-test.acc-mid-oo 1) (return 3)) ())) "
         "(defun scan-test.acc-mid-comp (code scan-test.acc-mid-comp 1 6 () ((call-value 3 3 1) (return 3)) ())) "
         "(defun scan-test.acc-top-comp (code scan-test.acc-top-comp 1 6 () ((move 5 2) (call-sealed 3 3 scan-test.acc-mid-comp 1) (return 3)) ()))")
     AccCodes (scan.sbc-read-string AccSbc)
     _ (map (/. C (shen-jit.install [defun (nth 2 C) C])) AccCodes)
     SnapDb (scan.analyze-codes AccCodes)
     ClosedDb (scan.analyze-closed-codes AccCodes)
     NoLeafCodes (tl AccCodes)
     NoLeafSnapDb (scan.analyze-codes NoLeafCodes)
     NoLeafClosedDb (scan.analyze-closed-codes NoLeafCodes)
     MixedSbc
     (@s "(defun scan-test.acc-mixed-cycle (code scan-test.acc-mixed-cycle 1 6 (0 1 42) "
         "((entry 2 10) (prim 4 = 2 (const 0)) (jump-if-false 4 1) (return (const 2)) "
         "(label 1) (move 3 2) (tail-call 0 scan-test.acc-mixed-cycle 2) "
         "(label 10) (prim 2 - 2 (const 1)) (tail-call-sealed 0 scan-test.acc-mixed-cycle 1)) ()))")
     MixedCodes (scan.sbc-read-string MixedSbc)
     _ (map (/. C (shen-jit.install [defun (nth 2 C) C])) MixedCodes)
     MixedSnapDb (scan.analyze-codes MixedCodes)
     MixedClosedDb (scan.analyze-closed-codes MixedCodes)
     TwoBranchSbc
     (@s "(defun scan-test.acc-two-branch (code scan-test.acc-two-branch 1 6 (0 1 42) "
         "((prim 4 = 2 (const 0)) (jump-if-false 4 1) (return (const 2)) "
         "(label 1) (prim 4 = 2 (const 1)) (jump-if-false 4 2) "
         "(prim 2 - 2 (const 1)) (tail-call 0 scan-test.acc-two-branch 1) "
         "(label 2) (prim 2 - 2 (const 1)) (tail-call-sealed 0 scan-test.acc-two-branch 1)) ()))")
     TwoBranchCodes (scan.sbc-read-string TwoBranchSbc)
     _ (map (/. C (shen-jit.install [defun (nth 2 C) C])) TwoBranchCodes)
     TwoSnapDb (scan.analyze-codes TwoBranchCodes)
     TwoClosedDb (scan.analyze-closed-codes TwoBranchCodes)
  (do
    \\ Case 5a: VM execution of all 4 top -> mid -> leaf variants
    (scan-test.check "acc-top-ss returns 42 in VM" 42 (eval-kl [scan-test.acc-top-ss 41]))
    (scan-test.check "acc-top-so returns 42 in VM" 42 (eval-kl [scan-test.acc-top-so 41]))
    (scan-test.check "acc-top-os returns 42 in VM" 42 (eval-kl [scan-test.acc-top-os 41]))
    (scan-test.check "acc-top-oo returns 42 in VM" 42 (eval-kl [scan-test.acc-top-oo 41]))

    \\ Case 5a closed-load confirmed results
    (scan-test.check "closed SS: confirmed reaches + and is complete" true
      (and (= (scan.fn-reaches-prims scan-test.acc-top-ss ClosedDb) [+])
           (empty? (scan.fn-reaches-unresolved scan-test.acc-top-ss ClosedDb))
           (scan.fn-complete? scan-test.acc-top-ss ClosedDb)))
    (scan-test.check "closed SO: confirmed stops at mid's open call and exposes it upstream from top" true
      (and (empty? (scan.fn-reaches-prims scan-test.acc-top-so ClosedDb))
           (= (scan.fn-reaches-unresolved scan-test.acc-top-so ClosedDb)
              [[scan-test.acc-mid-so 1 scan-test.acc-leaf call]])
           (not (scan.fn-complete? scan-test.acc-top-so ClosedDb))))
    (scan-test.check "closed OS: confirmed stops at top's open call and exposes it" true
      (and (empty? (scan.fn-reaches-prims scan-test.acc-top-os ClosedDb))
           (= (scan.fn-reaches-unresolved scan-test.acc-top-os ClosedDb)
              [[scan-test.acc-top-os 1 scan-test.acc-mid-os call]])
           (not (scan.fn-complete? scan-test.acc-top-os ClosedDb))))
    (scan-test.check "closed OO: confirmed stops at top's open call and exposes it" true
      (and (empty? (scan.fn-reaches-prims scan-test.acc-top-oo ClosedDb))
           (= (scan.fn-reaches-unresolved scan-test.acc-top-oo ClosedDb)
              [[scan-test.acc-top-oo 1 scan-test.acc-mid-oo call]])
           (not (scan.fn-complete? scan-test.acc-top-oo ClosedDb))))
    (scan-test.check "closed computed call: downstream call-value is exposed upstream from top" true
      (and (= (scan.fn-reaches-unresolved scan-test.acc-top-comp ClosedDb)
              [[scan-test.acc-mid-comp 0 computed call-value]])
           (not (scan.fn-complete? scan-test.acc-top-comp ClosedDb))))

    \\ Case 5a closed-load possible results
    (scan-test.check "closed SS: possible reaches + with no unresolved sites" true
      (and (= (scan.fn-possible-reaches-prims scan-test.acc-top-ss ClosedDb) [+])
           (empty? (scan.fn-possible-unresolved scan-test.acc-top-ss ClosedDb))))
    (scan-test.check "closed SO: possible reaches + and exposes mid's open call" true
      (and (= (scan.fn-possible-reaches-prims scan-test.acc-top-so ClosedDb) [+])
           (= (scan.fn-possible-unresolved scan-test.acc-top-so ClosedDb)
              [[scan-test.acc-mid-so 1 scan-test.acc-leaf call]])))
    (scan-test.check "closed OS: possible reaches + and exposes top's open call" true
      (and (= (scan.fn-possible-reaches-prims scan-test.acc-top-os ClosedDb) [+])
           (= (scan.fn-possible-unresolved scan-test.acc-top-os ClosedDb)
              [[scan-test.acc-top-os 1 scan-test.acc-mid-os call]])))
    (scan-test.check "closed OO: possible reaches + and exposes both open calls" true
      (let U (scan.fn-possible-unresolved scan-test.acc-top-oo ClosedDb)
        (and (= (scan.fn-possible-reaches-prims scan-test.acc-top-oo ClosedDb) [+])
             (= (length U) 2)
             (element? [scan-test.acc-top-oo 1 scan-test.acc-mid-oo call] U)
             (element? [scan-test.acc-mid-oo 1 scan-test.acc-leaf call] U))))

    \\ Case 5a snapshot confirmed results (all 4 incomplete, exposing top's call site)
    (scan-test.check "snapshot SS: confirmed stops at top's unresolved sealed call" true
      (and (empty? (scan.fn-reaches-prims scan-test.acc-top-ss SnapDb))
           (= (scan.fn-reaches-unresolved scan-test.acc-top-ss SnapDb)
              [[scan-test.acc-top-ss 1 scan-test.acc-mid-ss call-sealed]])
           (not (scan.fn-complete? scan-test.acc-top-ss SnapDb))))
    (scan-test.check "snapshot SO: confirmed stops at top's unresolved sealed call" true
      (and (empty? (scan.fn-reaches-prims scan-test.acc-top-so SnapDb))
           (= (scan.fn-reaches-unresolved scan-test.acc-top-so SnapDb)
              [[scan-test.acc-top-so 1 scan-test.acc-mid-so call-sealed]])
           (not (scan.fn-complete? scan-test.acc-top-so SnapDb))))
    (scan-test.check "snapshot OS: confirmed stops at top's open call" true
      (and (empty? (scan.fn-reaches-prims scan-test.acc-top-os SnapDb))
           (= (scan.fn-reaches-unresolved scan-test.acc-top-os SnapDb)
              [[scan-test.acc-top-os 1 scan-test.acc-mid-os call]])
           (not (scan.fn-complete? scan-test.acc-top-os SnapDb))))
    (scan-test.check "snapshot OO: confirmed stops at top's open call" true
      (and (empty? (scan.fn-reaches-prims scan-test.acc-top-oo SnapDb))
           (= (scan.fn-reaches-unresolved scan-test.acc-top-oo SnapDb)
              [[scan-test.acc-top-oo 1 scan-test.acc-mid-oo call]])
           (not (scan.fn-complete? scan-test.acc-top-oo SnapDb))))

    \\ Case 5a snapshot possible results (all 4 traverse candidate bodies to + while carrying both uncertain sites)
    (scan-test.check "snapshot SS: possible reaches + and exposes both unresolved sealed sites" true
      (let U (scan.fn-possible-unresolved scan-test.acc-top-ss SnapDb)
        (and (= (scan.fn-possible-reaches-prims scan-test.acc-top-ss SnapDb) [+])
             (= (length U) 2)
             (element? [scan-test.acc-top-ss 1 scan-test.acc-mid-ss call-sealed] U)
             (element? [scan-test.acc-mid-ss 1 scan-test.acc-leaf call-sealed] U))))
    (scan-test.check "snapshot SO: possible reaches + and exposes top sealed + mid open" true
      (let U (scan.fn-possible-unresolved scan-test.acc-top-so SnapDb)
        (and (= (scan.fn-possible-reaches-prims scan-test.acc-top-so SnapDb) [+])
             (= (length U) 2)
             (element? [scan-test.acc-top-so 1 scan-test.acc-mid-so call-sealed] U)
             (element? [scan-test.acc-mid-so 1 scan-test.acc-leaf call] U))))
    (scan-test.check "snapshot OS: possible reaches + and exposes top open + mid sealed" true
      (let U (scan.fn-possible-unresolved scan-test.acc-top-os SnapDb)
        (and (= (scan.fn-possible-reaches-prims scan-test.acc-top-os SnapDb) [+])
             (= (length U) 2)
             (element? [scan-test.acc-top-os 1 scan-test.acc-mid-os call] U)
             (element? [scan-test.acc-mid-os 1 scan-test.acc-leaf call-sealed] U))))
    (scan-test.check "snapshot OO: possible reaches + and exposes both open calls" true
      (let U (scan.fn-possible-unresolved scan-test.acc-top-oo SnapDb)
        (and (= (scan.fn-possible-reaches-prims scan-test.acc-top-oo SnapDb) [+])
             (= (length U) 2)
             (element? [scan-test.acc-top-oo 1 scan-test.acc-mid-oo call] U)
             (element? [scan-test.acc-mid-oo 1 scan-test.acc-leaf call] U))))

    \\ Case 5a missing leaf: traversal stops at mid -> leaf and exposes that site upstream from top in both modes
    (scan-test.check "closed SS without leaf: confirmed and possible expose mid -> leaf upstream from top" true
      (and (empty? (scan.fn-reaches-prims scan-test.acc-top-ss NoLeafClosedDb))
           (= (scan.fn-reaches-unresolved scan-test.acc-top-ss NoLeafClosedDb)
              [[scan-test.acc-mid-ss 1 scan-test.acc-leaf call-sealed]])
           (empty? (scan.fn-possible-reaches-prims scan-test.acc-top-ss NoLeafClosedDb))
           (= (scan.fn-possible-unresolved scan-test.acc-top-ss NoLeafClosedDb)
              [[scan-test.acc-mid-ss 1 scan-test.acc-leaf call-sealed]])
           (not (scan.fn-complete? scan-test.acc-top-ss NoLeafClosedDb))))
    (scan-test.check "snapshot OS without leaf: possible omits + and exposes mid's unresolved sealed call upstream" true
      (let U (scan.fn-possible-unresolved scan-test.acc-top-os NoLeafSnapDb)
        (and (empty? (scan.fn-possible-reaches-prims scan-test.acc-top-os NoLeafSnapDb))
             (element? [scan-test.acc-mid-os 1 scan-test.acc-leaf call-sealed] U)
             (not (scan.fn-complete? scan-test.acc-top-os NoLeafSnapDb)))))

    \\ Case 5b: mixed open/sealed two-entry cycle preserves both heads as possible when sealed edge resolves
    (scan-test.check "mixed open/sealed two-entry cycle returns 42 in VM" 42 (eval-kl [scan-test.acc-mixed-cycle 3]))
    (scan-test.check "mixed cycle (closed): neither head is confirmed" []
      (scan.loop-heads scan-test.acc-mixed-cycle MixedClosedDb))
    (scan-test.check "mixed cycle (closed): both heads preserved in possible-loop-heads" [[0 -1] [7 -2]]
      (scan.possible-loop-heads scan-test.acc-mixed-cycle MixedClosedDb))
    (scan-test.check "mixed cycle (closed): detailed possible-loops retains both sites and kinds"
      [[0 -1 9 tail-call-sealed] [7 -2 6 tail-call]]
      (scan.possible-loops scan-test.acc-mixed-cycle MixedClosedDb))
    (scan-test.check "mixed cycle (snapshot): neither head is confirmed and both heads preserved as possible" true
      (and (empty? (scan.loop-heads scan-test.acc-mixed-cycle MixedSnapDb))
           (= (scan.possible-loop-heads scan-test.acc-mixed-cycle MixedSnapDb) [[0 -1] [7 -2]])
           (= (scan.possible-loops scan-test.acc-mixed-cycle MixedSnapDb)
              [[0 -1 9 tail-call-sealed] [7 -2 6 tail-call]])))

    \\ Case 5c: two branches tail-calling same entry with different kinds count as 1 possible head in summaries
    (scan-test.check "two-branch open+sealed tail-call returns 42 in VM (exercises both branches)" 42
      (eval-kl [scan-test.acc-two-branch 2]))
    (scan-test.check "two-branch (snapshot): no confirmed loops" []
      (scan.loop-heads scan-test.acc-two-branch TwoSnapDb))
    (scan-test.check "two-branch (snapshot): one distinct possible loop head" [[0 -1]]
      (scan.possible-loop-heads scan-test.acc-two-branch TwoSnapDb))
    (scan-test.check "two-branch (snapshot): detailed possible-loops retains both sites and call kinds"
      [[0 -1 7 tail-call] [0 -1 10 tail-call-sealed]]
      (scan.possible-loops scan-test.acc-two-branch TwoSnapDb))
    (scan-test.check "two-branch (snapshot): summary counts 1 possible loop"
      "two-branch: 1 functions, 11 instructions, 0 confirmed loops, 1 possible loops, 1 open calls (1 tail), 1 unresolved sealed, 0 simple-error sites"
      (scan.summary-string "two-branch" TwoBranchCodes TwoSnapDb))
    (scan-test.check "two-branch (closed): sealed branch confirms loop and clears possible loops" true
      (and (= (scan.loop-heads scan-test.acc-two-branch TwoClosedDb) [[0 -1]])
           (empty? (scan.possible-loop-heads scan-test.acc-two-branch TwoClosedDb))
           (empty? (scan.possible-loops scan-test.acc-two-branch TwoClosedDb))
           (= (scan.summary-string "two-branch" TwoBranchCodes TwoClosedDb)
              "two-branch: 1 functions, 11 instructions, 1 confirmed loops, 0 possible loops, 1 open calls (1 tail), 0 unresolved sealed, 0 simple-error sites")))

    \\ Case 5d: omitted/unanalyzed root must never report complete
    (scan-test.check "omitted callee appears in caller fn-reaches but fn-complete? is false (closed)" true
      (and (element? scan-test.acc-leaf (scan.fn-reaches scan-test.acc-top-ss NoLeafClosedDb))
           (not (scan.fn-complete? scan-test.acc-leaf NoLeafClosedDb))
           (not (scan.fn-complete? scan-test.acc-leaf NoLeafSnapDb))
           (not (scan.fn-complete? scan-test.nonexistent-fn ClosedDb))))))

\\ 6. Review follow-ups: shen-jit.apply computed call uncertainty, confirmed-only nested loop
\\    requiring an uncertain edge for possible-loops, and direct foreign float-call isolation.
(define scan-test.apply-inc
  X -> (+ X 1))

(define scan-test.apply-fwd
  F X -> (shen-jit.apply F [X]))

(let ApplyFwdCode (nth 3 (shen-jit.code scan-test.apply-fwd))
     ApplyTopSbc "(defun scan-test.apply-top (code scan-test.apply-top 2 8 () ((move 5 2) (move 6 3) (call-sealed 3 3 scan-test.apply-fwd 2) (return 3)) ()))"
     ApplyCodes [ApplyFwdCode | (scan.sbc-read-string ApplyTopSbc)]
     _ (map (/. C (shen-jit.install [defun (nth 2 C) C])) (tl ApplyCodes))
     ApplySnapDb (scan.analyze-codes ApplyCodes)
     ApplyClosedDb (scan.analyze-closed-codes ApplyCodes)
     NestedSbc
     (@s "(defun scan-test.outer-only-nested (code scan-test.outer-only-nested 1 6 (0 1 42) "
         "((loop 10) (prim 3 <= 2 (const 0)) (jump-if-false 3 1) (return (const 2)) "
         "(label 1) (prim 3 = 2 (const 1)) (jump-if-false 3 2) "
         "(loop 20) (prim 2 - 2 (const 1)) (again 10) "
         "(label 2) (prim 2 - 2 (const 1)) (again 20)) ())) "
         "(defun scan-test.open-self-nested (code scan-test.open-self-nested 1 6 (0 1 2 42) "
         "((loop 10) (prim 3 <= 2 (const 0)) (jump-if-false 3 1) (return (const 3)) "
         "(label 1) (prim 3 = 2 (const 1)) (jump-if-false 3 2) (prim 2 - 2 (const 1)) "
         "(tail-call 0 scan-test.open-self-nested 1) "
         "(label 2) (prim 3 = 2 (const 2)) (jump-if-false 3 3) "
         "(loop 20) (prim 2 - 2 (const 1)) (again 10) "
         "(label 3) (prim 2 - 2 (const 1)) (again 20)) ())) "
         "(defun scan-test.sealed-self-nested (code scan-test.sealed-self-nested 1 6 (0 1 2 42) "
         "((loop 10) (prim 3 <= 2 (const 0)) (jump-if-false 3 1) (return (const 3)) "
         "(label 1) (prim 3 = 2 (const 1)) (jump-if-false 3 2) (prim 2 - 2 (const 1)) "
         "(tail-call-sealed 0 scan-test.sealed-self-nested 1) "
         "(label 2) (prim 3 = 2 (const 2)) (jump-if-false 3 3) "
         "(loop 20) (prim 2 - 2 (const 1)) (again 10) "
         "(label 3) (prim 2 - 2 (const 1)) (again 20)) ()))")
     NestedCodes (scan.sbc-read-string NestedSbc)
     _ (map (/. C (shen-jit.install [defun (nth 2 C) C])) NestedCodes)
     NestedSnapDb (scan.analyze-codes NestedCodes)
     NestedClosedDb (scan.analyze-closed-codes NestedCodes)
     ForeignSbc
     (@s "(defun scan-test.foreign-cos (code scan-test.foreign-cos 1 4 () ((prim 3 string? 2) (return 3)) ())) "
         "(defun scan-test.foreign-cos2 (code scan-test.foreign-cos2 2 5 () ((prim 4 string? 2) (return 4)) ())) "
         "(defun scan-test.foreign-sum (code scan-test.foreign-sum 1 6 () "
         "((float-number 0 2) (float-call1 0 scan-test.foreign-cos 0) (float-box 3 0) (return 3)) ())) "
         "(defun scan-test.foreign-fall (code scan-test.foreign-fall 1 6 (1) "
         "((float-number 0 2) (float-call1 0 scan-test.foreign-cos2 0) (float-box 3 0) (prim 3 + 3 (const 0)) (return 3)) ()))")
     ForeignCodes (scan.sbc-read-string ForeignSbc)
     ForeignSnapDb (scan.analyze-codes ForeignCodes)
     ForeignClosedDb (scan.analyze-closed-codes ForeignCodes)
  (do
    \\ 6a: shen-jit.apply
    (scan-test.check "apply-fwd returns 42 in VM" 42 (scan-test.apply-fwd scan-test.apply-inc 41))
    (scan-test.check "apply-top forwarding through sealed apply-fwd returns 42 in VM" 42
      (eval-kl [scan-test.apply-top scan-test.apply-inc 41]))
    (scan-test.check "apply-fwd records shen-jit.apply as prim and unresolved computed call (snapshot)" true
      (and (element? shen-jit.apply (scan.fn-prims scan-test.apply-fwd ApplySnapDb))
           (not (scan.fn-complete? scan-test.apply-fwd ApplySnapDb))
           (= (length (scan.fn-reaches-unresolved scan-test.apply-fwd ApplySnapDb)) 1)
           (= (nth 3 (hd (scan.fn-reaches-unresolved scan-test.apply-fwd ApplySnapDb))) computed)
           (= (nth 4 (hd (scan.fn-reaches-unresolved scan-test.apply-fwd ApplySnapDb))) shen-jit.apply)))
    (scan-test.check "apply-fwd is incomplete in closed mode too" true
      (and (not (scan.fn-complete? scan-test.apply-fwd ApplyClosedDb))
           (= (length (scan.fn-reaches-unresolved scan-test.apply-fwd ApplyClosedDb)) 1)
           (= (nth 4 (hd (scan.fn-reaches-unresolved scan-test.apply-fwd ApplyClosedDb))) shen-jit.apply)))
    (scan-test.check "upstream caller apply-top inherits shen-jit.apply uncertainty (closed)" true
      (and (not (scan.fn-complete? scan-test.apply-top ApplyClosedDb))
           (= (length (scan.fn-reaches-unresolved scan-test.apply-top ApplyClosedDb)) 1)
           (= (nth 1 (hd (scan.fn-reaches-unresolved scan-test.apply-top ApplyClosedDb))) scan-test.apply-fwd)
           (= (nth 3 (hd (scan.fn-reaches-unresolved scan-test.apply-top ApplyClosedDb))) computed)
           (= (nth 4 (hd (scan.fn-reaches-unresolved scan-test.apply-top ApplyClosedDb))) shen-jit.apply)
           (= (scan.fn-possible-unresolved scan-test.apply-top ApplyClosedDb)
              (scan.fn-reaches-unresolved scan-test.apply-top ApplyClosedDb))))

    \\ 6b: confirmed-only nested loop whose inner again crosses outer back-edge
    (scan-test.check "outer-only-nested returns 42 in VM" 42 (eval-kl [scan-test.outer-only-nested 2]))
    (scan-test.check "outer-only-nested confirms only outer loop 10 (snapshot and closed)" true
      (and (= (scan.loop-heads scan-test.outer-only-nested NestedSnapDb) [[0 10]])
           (= (scan.loop-heads scan-test.outer-only-nested NestedClosedDb) [[0 10]])))
    (scan-test.check "outer-only-nested reports no possible loops when every edge is confirmed" true
      (and (empty? (scan.possible-loops scan-test.outer-only-nested NestedSnapDb))
           (empty? (scan.possible-loop-heads scan-test.outer-only-nested NestedSnapDb))
           (empty? (scan.possible-loops scan-test.outer-only-nested NestedClosedDb))
           (empty? (scan.possible-loop-heads scan-test.outer-only-nested NestedClosedDb))
           (scan.fn-complete? scan-test.outer-only-nested NestedClosedDb)))
    (scan-test.check "open-self-nested and sealed-self-nested both return 42 in VM" true
      (and (= (eval-kl [scan-test.open-self-nested 3]) 42)
           (= (eval-kl [scan-test.sealed-self-nested 3]) 42)))
    (scan-test.check "sealed-self-nested (closed) confirms -1 and 10 only (excludes inner loop 20)" true
      (and (= (scan.loop-heads scan-test.sealed-self-nested NestedClosedDb) [[0 -1] [0 10]])
           (empty? (scan.possible-loops scan-test.sealed-self-nested NestedClosedDb))))
    (scan-test.check "open-self-nested agrees with sealed definition: confirms 10, possible is -1 only (excludes 20)" true
      (and (= (scan.loop-heads scan-test.open-self-nested NestedSnapDb) [[0 10]])
           (= (scan.possible-loop-heads scan-test.open-self-nested NestedSnapDb) [[0 -1]])
           (= (scan.possible-loops scan-test.open-self-nested NestedSnapDb) [[0 -1 8 tail-call]])
           (= (scan.loop-heads scan-test.open-self-nested NestedClosedDb) [[0 10]])
           (= (scan.possible-loop-heads scan-test.open-self-nested NestedClosedDb) [[0 -1]])
           (= (scan.possible-loops scan-test.open-self-nested NestedClosedDb) [[0 -1 8 tail-call]])))

    \\ 6c: direct foreign float-call1 never enters same-name Shen body and preserves foreign call site
    (scan-test.check "float-call1 preserves call site without entering Shen body (snapshot)" true
      (and (= (scan.fn-calls scan-test.foreign-sum ForeignSnapDb) [scan-test.foreign-cos])
           (= (scan.fn-reaches scan-test.foreign-sum ForeignSnapDb) [scan-test.foreign-cos])
           (= (scan.fn-possible-reaches scan-test.foreign-sum ForeignSnapDb) [scan-test.foreign-cos])
           (not (element? string? (scan.fn-reaches-prims scan-test.foreign-sum ForeignSnapDb)))
           (not (element? string? (scan.fn-possible-reaches-prims scan-test.foreign-sum ForeignSnapDb)))
           (= (scan.fn-reaches-unresolved scan-test.foreign-sum ForeignSnapDb)
              [[scan-test.foreign-sum 1 scan-test.foreign-cos float-call1]])
           (= (scan.fn-possible-unresolved scan-test.foreign-sum ForeignSnapDb)
              [[scan-test.foreign-sum 1 scan-test.foreign-cos float-call1]])
           (not (scan.fn-complete? scan-test.foreign-sum ForeignSnapDb))))
    (scan-test.check "float-call1 preserves call site without entering Shen body (closed)" true
      (and (= (scan.fn-calls scan-test.foreign-sum ForeignClosedDb) [scan-test.foreign-cos])
           (not (element? string? (scan.fn-reaches-prims scan-test.foreign-sum ForeignClosedDb)))
           (not (element? string? (scan.fn-possible-reaches-prims scan-test.foreign-sum ForeignClosedDb)))
           (= (scan.fn-reaches-unresolved scan-test.foreign-sum ForeignClosedDb)
              [[scan-test.foreign-sum 1 scan-test.foreign-cos float-call1]])
           (= (scan.fn-possible-unresolved scan-test.foreign-sum ForeignClosedDb)
              [[scan-test.foreign-sum 1 scan-test.foreign-cos float-call1]])
           (not (scan.fn-complete? scan-test.foreign-sum ForeignClosedDb))))
    (scan-test.check "float-call1 does not prune fallthrough against same-name Shen arity in closed mode" true
      (and (element? + (scan.fn-prims scan-test.foreign-fall ForeignClosedDb))
           (not (element? string? (scan.fn-possible-reaches-prims scan-test.foreign-fall ForeignClosedDb)))))))

(output "~A checks, ~A failed~%" (value scan-test.*passed*) (value scan-test.*failed*))
