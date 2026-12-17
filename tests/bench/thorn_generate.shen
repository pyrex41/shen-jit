\\ Random THORN problems, shrunk with prop. Each problem is checked by thorn_generate.py, which runs it
\\ under stock THORN and the optional prover with caching off, automatic and aggressive.
\\ Every draw shrinks toward 0, so choice 0 is always the simplest option.

(define thorn-gen.pick
  S Xs -> (nth (+ 1 (prop.draw-nat S (- (length Xs) 1))) Xs))

\\ Classes: one unary predicate with Horn rules (the Horn cache), several predicates with Horn
\\ rules, and full first-order formulas (the non-Horn cache).
(define thorn-gen.preds
  horn1 -> [[p 1]]
  _ -> [[p 1] [q 1] [r 2]])

(define thorn-gen.funs
  horn1 -> [[e 2] [n 1]]
  _ -> [[g 1] [h 2]])

(define thorn-gen.consts -> [a b d])

(define thorn-gen.vars -> [x y z])

(define thorn-gen.term
  Class S Vars 0 -> (thorn-gen.pick S (append (thorn-gen.consts) Vars))
  Class S Vars D -> (if (< (prop.draw-nat S 2) 2)
                        (thorn-gen.term Class S Vars 0)
                        (let F (thorn-gen.pick S (thorn-gen.funs Class))
                          [(hd F) | (thorn-gen.terms Class S Vars (- D 1) (hd (tl F)))])))

(define thorn-gen.terms
  _ _ _ _ 0 -> []
  Class S Vars D N -> (let T (thorn-gen.term Class S Vars D)
                        [T | (thorn-gen.terms Class S Vars D (- N 1))]))

(define thorn-gen.atom
  Class S Vars -> (let P (thorn-gen.pick S (thorn-gen.preds Class))
                    [(hd P) | (thorn-gen.terms Class S Vars 2 (hd (tl P)))]))

\\ Quantify every variable in order of first use.
(define thorn-gen.used
  [] Acc -> Acc
  [X | Y] Acc -> (thorn-gen.used Y (thorn-gen.used X Acc))
  X Acc -> (if (and (element? X (thorn-gen.vars)) (not (element? X Acc))) (append Acc [X]) Acc))

(define thorn-gen.wrap
  [] F -> F
  [V | Vs] F -> [all V (thorn-gen.wrap Vs F)])

(define thorn-gen.close
  F -> (thorn-gen.wrap (thorn-gen.used F []) F))

(define thorn-gen.conj
  [A] -> A
  [A | As] -> [A & (thorn-gen.conj As)])

(define thorn-gen.atoms
  _ _ 0 -> []
  Class S N -> (let A (thorn-gen.atom Class S (thorn-gen.vars))
                 [A | (thorn-gen.atoms Class S (- N 1))]))

\\ A Horn clause: a fact, or a body of one to three atoms implying a head.
(define thorn-gen.clause
  Class S -> (let Body (prop.draw-nat S 3)
                  Atoms (thorn-gen.atoms Class S (+ Body 1))
               (thorn-gen.close (if (= Body 0) (hd Atoms) [(thorn-gen.conj (tl Atoms)) => (hd Atoms)]))))

\\ A first-order formula over the variables already bound.
(define thorn-gen.formula
  Class S Vars 0 -> (thorn-gen.atom Class S Vars)
  Class S Vars D ->
    (let K (prop.draw-nat S 8)
         Free (difference (thorn-gen.vars) Vars)
         D1 (- D 1)
      (cases (< K 2) (thorn-gen.atom Class S Vars)
             (= K 2) [~ (thorn-gen.formula Class S Vars D1)]
             (= K 3) [(thorn-gen.formula Class S Vars D1) & (thorn-gen.formula Class S Vars D1)]
             (= K 4) [(thorn-gen.formula Class S Vars D1) v (thorn-gen.formula Class S Vars D1)]
             (= K 5) [(thorn-gen.formula Class S Vars D1) => (thorn-gen.formula Class S Vars D1)]
             (= K 6) [(thorn-gen.formula Class S Vars D1) <=> (thorn-gen.formula Class S Vars D1)]
             (empty? Free) (thorn-gen.atom Class S Vars)
             true [(if (= K 7) all exists) (hd Free)
                   (thorn-gen.formula Class S [(hd Free) | Vars] D1)])))

(define thorn-gen.take
  0 _ -> []
  N [X | Xs] -> [X | (thorn-gen.take (- N 1) Xs)])

\\ Start with some universal variables so that rules have something to range over.
(define thorn-gen.sentence
  Class S -> (let Vars (thorn-gen.take (prop.draw-nat S 2) (thorn-gen.vars))
               (thorn-gen.wrap Vars (thorn-gen.formula Class S Vars 3))))

(define thorn-gen.axiom
  fol S -> (thorn-gen.sentence fol S)
  Class S -> (thorn-gen.clause Class S))

\\ Queries: a ground atom or a closed formula of the class's shape.
(define thorn-gen.query
  fol S -> (thorn-gen.sentence fol S)
  Class S -> (if (= 0 (prop.draw-nat S 3))
                 (thorn-gen.close [(thorn-gen.atom Class S [x]) => (thorn-gen.atom Class S [x])])
                 (thorn-gen.atom Class S [])))

(define thorn-gen.repeat
  _ 0 -> []
  G N -> (let X (thaw G) [X | (thorn-gen.repeat G (- N 1))]))

\\ Optionally a small Prolog memory, so that searches run near exhaustion, where cache keys
\\ depend on the free variable offset. A draw of 0 keeps the default.
(define thorn-gen.problem
  S -> (let Class (thorn-gen.pick S [horn1 fol horn])
            Depth (+ 2 (prop.draw-nat S 12))
            Memory (if (and (value thorn-gen.memory?) (> (prop.draw-nat S 2) 0))
                       (+ 12 (prop.draw-nat S 120)) 0)
            MP (if (and (= Class horn1) (= 1 (prop.draw-nat S 1)))
                   [[all x [all y [[[p [e x y]] & [p x]] => [p y]]]]] [])
            KB (thorn-gen.repeat (freeze (thorn-gen.axiom Class S)) (+ 1 (prop.draw-nat S 5)))
            Qs (thorn-gen.repeat (freeze (thorn-gen.query Class S)) (+ 1 (prop.draw-nat S 3)))
         [Depth Memory (append MP KB) Qs]))

\\ Encode a four-vertex graph as Horn rules. Three steps suffice for
\\ every simple path. Compute the closure independently by forward
\\ propagation, then ask THORN about each vertex and repeat the first.
(define thorn-gen.graph
  S -> (let Nodes [a b c d]
            Start (thorn-gen.pick S Nodes)
            Edges (thorn-gen.repeat (freeze [(thorn-gen.pick S Nodes) (thorn-gen.pick S Nodes)])
                                    (prop.draw-nat S 8))
         [graph Start Edges]))

(define thorn-gen.reachable
  [] Seen -> Seen
  [[A B] | Rest] Seen ->
    (thorn-gen.reachable Rest (if (element? A Seen) (adjoin B Seen) Seen)))

(define thorn-gen.rule
  [A B] -> [[p A] => [p B]])

(define thorn-gen.assertions
  [] _ -> ""
  [V | Vs] Seen ->
    (cn (make-string "(if (= (<-kb [p ~A]) ~A) ok (simple-error ~Awrong reachability for ~A~A))~%"
                     V (element? V Seen) (n->string 34) V (n->string 34))
        (thorn-gen.assertions Vs Seen)))

(define thorn-gen.render
  [graph Start Edges] ->
    (let Pass (thorn-gen.reachable Edges [Start])
         Seen (thorn-gen.reachable Edges (thorn-gen.reachable Edges Pass))
         KB [[p Start] | (map (fn thorn-gen.rule) Edges)]
      (cn (make-string "(thorn.defaults)~%(set thorn.*depth* 4)~%(kb-> ~A)~%" KB)
          (thorn-gen.assertions [a b c d a] Seen)))
  [Depth Memory KB Qs] ->
    (cn (make-string "(thorn.defaults)~%(set thorn.*depth* ~A)~%~A(kb-> ~A)~%" Depth
                     (if (= Memory 0) "" (make-string "(prolog-memory ~A)~%" Memory)) KB)
        (thorn-gen.queries Qs)))

(define thorn-gen.queries
  [] -> ""
  [Q | Qs] -> (cn (make-string "(<-kb ~A)~%" Q) (thorn-gen.queries Qs)))

(set thorn-gen.n 0)

\\ Exit 0 agrees, 1 differs, 3 stock was too slow: discard.
(define thorn-gen.agree?
  Problem ->
    (let N (set thorn-gen.n (+ 1 (value thorn-gen.n)))
         Dir (value thorn-gen.dir)
         File (make-string "~A/p~A.shen" Dir N)
         _ (write-to-file File (thorn-gen.render Problem))
         R (process.run "python3" ["-B" (value thorn-gen.check) "check" File (cn Dir "/stats.txt")]
             (buffer.from-string "") [[timeout 900000]])
      (thorn-gen.verdict File R)))

(define thorn-gen.verdict
  File (:result.ok Report) ->
    (let Code (thorn-gen.code (process.status Report))
         Out (buffer.string (process.output-bytes Report))
      (cases (= Code 0) true
             (= Code 3) (simple-error "prop:discard")
             (= Code 1) (do (output "~%DIFF ~A~%~A" File Out) false)
             true (error "check exited ~A: ~A~A" Code Out (buffer.string (process.error-bytes Report)))))
  _ (:result.err (@p E _)) -> (error "check failed to run: ~A" (io.error-message E)))

(define thorn-gen.code
  (:process.exited N) -> N
  _ -> 99)

(define thorn-gen.main
  Dir Check Seed Trials Memory Graph ->
    (let _ (set thorn-gen.dir Dir)
         _ (set thorn-gen.check Check)
         _ (set thorn-gen.memory? Memory)
         Gen (if Graph (fn thorn-gen.graph) (fn thorn-gen.problem))
         Name (if Graph "THORN graph reachability" "THORN prover agrees with stock")
         R (prop.check-seed Name Seed Trials Gen (fn thorn-gen.agree?))
      (do (output "~%~A~%" (prop.format R))
          (if (prop.failed? R)
              (do (output "~%Shrunk:~%")
                  (thorn-gen.agree? (prop.shrunk R))
                  (write-to-file (cn Dir "/shrunk.shen") (thorn-gen.render (prop.shrunk R)))
                  (output "~A/shrunk.shen~%" Dir))
              skip)
          (prop.passed? R))))
