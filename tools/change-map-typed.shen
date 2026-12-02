\\ The typed code a side's lowerer makes, for tools/change-map-gather.shen, which runs this with that side's
\\ own shen-jit, built for it, from the root of that side's tree and with SHEN_JIT_PATH its lib/, so that what
\\ the libraries define keeps its KLambda (docs/modules.md):
\\   shen-jit eval -l tools/change-map-typed.shen -e '(change-map-typed.main Modules Programs Out)'
\\ Modules are the names of lib/'s modules, and Programs the descriptors of the tests' modules with typechecked
\\ sources. All load as a typed program's modules do, sealed and under (optimise +), the modules first; one
\\ that fails to load is said on standard output and passed over, as is a program that defines a name
\\ another already sealed, and each load is a line of Out/loads (change-map-typed.load). Then each
\\ definition the typechecker annotated is lowered again, as shen-jit.code lowers it, with all of them
\\ loaded, and written as stage 0 writes its own files: its code a line of Out/libraries.sbc, or of
\\ Out/programs.sbc for the programs' own, and the KLambda the lowerer is given, annotated, a line of the
\\ .forms beside it. Plain Shen, as the base may have an older port.

(define change-map-typed.main
  Modules Programs Out
  -> (let _ (shen-jit.seal +)
          _ (optimise +)
          Loads (open (cn Out "/loads") out)
          _ (map (/. M (change-map-typed.load (freeze (module.use [M])) M Out Loads)) Modules)
          Libraries (change-map-typed.typed (value shen.*userdefs*) [])
          _ (map (/. P (change-map-typed.load (freeze (module.load P)) (change-map-typed.from-tests P P) Out Loads))
                 Programs)
          _ (close Loads)
          Own (change-map-typed.not-in (change-map-typed.typed (value shen.*userdefs*) []) Libraries)
       (do (change-map-typed.write Out "libraries" Libraries)
           (change-map-typed.write Out "programs" Own))))

\\ The typed code a test defines as it runs, for a change that touches it, run after the arguments the
\\ Makefile or a test script gives it (tools/change-map-gather.shen):
\\   shen-jit eval -l tools/change-map-typed.shen ARGS... -e '(change-map-typed.test File Out Name)'
\\ File loads as -l would load it, and each definition the typechecker annotated while it did is written
\\ as main writes them, to Out/Name.sbc and .forms, and the load a line of Out/Name.loads.
(define change-map-typed.test
  File Out Name -> (let Loads (open (cn Out (cn "/" (cn Name ".loads"))) out)
                        Before (length (value shen.*userdefs*))
                        _ (change-map-typed.load (freeze (load File)) (change-map-typed.from-tests File File) Out Loads)
                        _ (close Loads)
                        New (change-map-typed.first (- (length (value shen.*userdefs*)) Before) (value shen.*userdefs*))
                     (change-map-typed.write Out Name (change-map-typed.typed New []))))

\\ Loads what F loads, with what it prints kept in Out/printed, and writes a line of Loads: What, why it did
\\ not load or nothing, and the names it defined, apart by tabs, so that the map can leave out at both
\\ sides what did not load at one, as where the base's lowerer fails on a module that the change mends.
\\ Why is the partial function it met where there is one, as the kernel then asks on standard input
\\ whether to track it, and the error is that there is nothing to read.
(define change-map-typed.load
  F What Out Loads ->
    (let Before (length (value shen.*userdefs*))
         Was (value *stoutput*)
         Printed (cn Out "/printed")
         S (open Printed out)
         _ (set *stoutput* S)
         Why (trap-error (do (thaw F) "") (/. E (error-to-string E)))
         _ (set *stoutput* Was)
         _ (close S)
         Reason (if (= Why "") "" (change-map-typed.partial (read-file-as-string Printed) Why))
         New (change-map-typed.first (- (length (value shen.*userdefs*)) Before) (value shen.*userdefs*))
      (do (pr (make-string "~A~A~A~A" What (n->string 9) (change-map-typed.trimmed (change-map-typed.spaced Reason)) (n->string 9)) Loads)
          (map (/. N (pr (make-string "~A " (change-map-typed.shown N)) Loads)) New)
          (pr (n->string 10) Loads)
          (if (= Reason "") skip (pr (make-string "change-map-typed: ~A did not load: ~A~%" What Reason) Was)))))

\\ The partial function that what was printed names, else Why.
(define change-map-typed.partial
  "" Why -> Why
  (@s "partial function " Rest) _ -> (cn "partial function " (change-map-typed.upto ";" Rest))
  (@s _ Rest) Why -> (change-map-typed.partial Rest Why))

(define change-map-typed.upto
  _ "" -> ""
  C (@s C _) -> ""
  C (@s D Rest) -> (cn D (change-map-typed.upto C Rest)))

\\ A reason on one line, its tabs and newlines spaces.
(define change-map-typed.spaced
  "" -> ""
  (@s C Rest) -> (cn (if (or (= C (n->string 9)) (= C (n->string 10))) " " C) (change-map-typed.spaced Rest)))

\\ S without the blanks at its end, as an error's message may end in a newline.
(define change-map-typed.trimmed
  S -> (change-map-typed.joined (reverse (change-map-typed.past-blanks (reverse (explode S)))) ""))

(define change-map-typed.past-blanks
  [" " | Cs] -> (change-map-typed.past-blanks Cs)
  Cs -> Cs)

(define change-map-typed.first
  0 _ -> []
  _ [] -> []
  N [X | Xs] -> [X | (change-map-typed.first (- N 1) Xs)])

\\ A test's descriptor as the tree has it, tests/typed/app.shenmod, from its path P.
(define change-map-typed.from-tests
  (@s "/tests/" Rest) _ -> (cn "tests/" Rest)
  (@s _ Rest) P -> (change-map-typed.from-tests Rest P)
  "" P -> P)

\\ The names the typechecker annotated, in the order they were defined, as shen.*userdefs* has the last
\\ first.
(define change-map-typed.typed
  [] Typed -> Typed
  [F | Fs] Typed -> (change-map-typed.typed Fs (if (change-map-typed.annotated? F) [F | Typed] Typed)))

(define change-map-typed.annotated?
  F -> (let P (trap-error (get F shen-jit.annotated) (/. E []))
         (and (cons? P) (= (tl P) true))))

(define change-map-typed.not-in
  [] _ -> []
  [F | Fs] Old -> (if (element? F Old) (change-map-typed.not-in Fs Old) [F | (change-map-typed.not-in Fs Old)]))

(define change-map-typed.write
  Out Name Fs -> (let Code (open (cn Out (cn "/" (cn Name ".sbc"))) out)
                      Forms (open (cn Out (cn "/" (cn Name ".forms"))) out)
                   (do (map (/. F (change-map-typed.entry Code Forms F)) Fs)
                       (close Code)
                       (close Forms))))

\\ F's code and its KLambda, as the port compiles it, annotated: shen-jit.code's own steps, the second
\\ through eval-kl, as port functions have no arity for Shen to call them by. A definition shen-jit.code
\\ refuses is passed over.
(define change-map-typed.entry
  Code Forms F -> (let C (trap-error (shen-jit.code F) (/. E []))
                       K (trap-error (eval-kl [shen-jit.compiled-kl [ps F]
                                                (trap-error (get F shen-jit.factorised) (/. E false)) true])
                                     (/. E (ps F)))
                       Form (change-map-typed.rename K [])
                       Lowered (change-map-typed.rename C (snd Form))
                    (if (cons? C)
                        (do (change-map-typed.print (fst Lowered) Code) (pr (n->string 10) Code)
                            (change-map-typed.print (fst Form) Forms) (pr (n->string 10) Forms))
                        skip)))

\\ The variables, which the reader and the compilers of patterns number as they go, so that one more
\\ definition read at a side would number every later one otherwise: each symbol that starts with a capital
\\ and ends with a digit, as V124, W57 or GoTo1443, renamed V1, V2 and on, in the order they first come,
\\ through the KLambda and then the code. Gives (@p X Names).
(define change-map-typed.rename
  [X | Xs] Names -> (let A (change-map-typed.rename X Names)
                         B (change-map-typed.rename Xs (snd A))
                      (@p [(fst A) | (fst B)] (snd B)))
  X Names -> (change-map-typed.variable X (assoc X Names) Names) where (change-map-typed.variable? X)
  X Names -> (@p X Names))

(define change-map-typed.variable
  _ [_ | New] Names -> (@p New Names)
  X _ Names -> (let New (intern (cn "V" (str (+ (length Names) 1))))
                 (@p New [[X | New] | Names])))

(define change-map-typed.variable?
  X -> (and (symbol? X) (change-map-typed.numbered? (str X))))

(define change-map-typed.numbered?
  (@s C Cs) -> (let N (string->n C)
                 (and (>= N 65) (<= N 90) (not (= Cs "")) (change-map-typed.digits? (change-map-typed.last Cs))))
  _ -> false)

(define change-map-typed.last
  (@s C "") -> C
  (@s _ Cs) -> (change-map-typed.last Cs))

(define change-map-typed.digits?
  "" -> true
  (@s C Cs) -> (let N (string->n C) (and (>= N 48) (<= N 57) (change-map-typed.digits? Cs))))

(define change-map-typed.print
  [] S -> (pr "()" S)
  [X | Xs] S -> (do (pr "(" S) (change-map-typed.print X S) (change-map-typed.rest Xs S))
  X S -> (do (pr (n->string 34) S) (change-map-typed.bytes X S) (pr (n->string 34) S)) where (string? X)
  X S -> (pr (change-map-typed.shown X) S) where (symbol? X)
  X S -> (pr (str X) S) where (or (number? X) (boolean? X))
  X S -> (pr (make-string "~S" X) S))

\\ A symbol as written, but for a struct's tag, which defstruct makes with gensym, as buffer.view.%struct-tag3158,
\\ written without its number, as it may have another at each side.
(define change-map-typed.shown
  X -> (trap-error (get X change-map-typed.shown)
                   (/. E (let T (change-map-typed.untagged (str X))
                           (do (put X change-map-typed.shown T) T)))))

(define change-map-typed.untagged
  S -> (let Back (reverse (explode S))
            Stem (change-map-typed.past-digits Back)
         (if (and (not (= Stem Back)) (change-map-typed.starts? (reverse (explode "%struct-tag")) Stem))
             (change-map-typed.joined (reverse Stem) "")
             S)))

(define change-map-typed.past-digits
  [C | Cs] -> (change-map-typed.past-digits Cs) where (change-map-typed.digits? C)
  Cs -> Cs)

(define change-map-typed.starts?
  [] _ -> true
  [C | Want] [C | Have] -> (change-map-typed.starts? Want Have)
  _ _ -> false)

(define change-map-typed.joined
  [] S -> S
  [C | Cs] S -> (change-map-typed.joined Cs (cn S C)))

(define change-map-typed.rest
  [] S -> (pr ")" S)
  [X | Xs] S -> (do (pr " " S) (change-map-typed.print X S) (change-map-typed.rest Xs S))
  X S -> (do (pr " . " S) (change-map-typed.print X S) (pr ")" S)))

\\ A string's characters as stage 0 writes them: a quote and a backslash after a backslash, what is
\\ printable as it is, and any other byte as \xHH.
(define change-map-typed.bytes
  "" _ -> skip
  (@s C Cs) S -> (do (pr (change-map-typed.escape (string->n C)) S) (change-map-typed.bytes Cs S)))

(define change-map-typed.escape
  N -> (cn (n->string 92) (n->string N)) where (or (= N 34) (= N 92))
  N -> (n->string N) where (and (>= N 32) (<= N 126))
  N -> (cn (n->string 92) (cn "x" (change-map-typed.hex N 0))) where (< N 256)
  N -> (n->string N))

(define change-map-typed.hex
  N High -> (change-map-typed.hex (- N 16) (+ High 1)) where (>= N 16)
  N High -> (cn (pos "0123456789abcdef" High) (pos "0123456789abcdef" N)))
