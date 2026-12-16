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
