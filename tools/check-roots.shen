\\ Values held across a collection in the runtime's C, and in C written over the C API (include/shen.h):
\\ a value from the heap read after a call that may collect, without a root. The collector moves heap
\\ objects and frees symbols nothing keeps, so such a read sees an old copy or a freed slot; GC stress
\\ finds one only if a collection falls there.
\\ A module, tools/check-roots.shenmod; tools/check-roots.sh runs it, as does make check-roots.
\\
\\ (check-roots.main Grammar Mode Paths Known) parses each C file in Paths with Tree-sitter and prints
\\ every flag. Mode "sources" fails on a flag or a skipped function that the file Known does not list, or
\\ on an entry of Known that no longer shows; mode "fixture" fails unless exactly the functions named
\\ bad_* are flagged. It ends the process with status 0 or 1.
\\
\\ The rules, over each function's syntax:
\\ - Tracked: parameters and locals of type V or shen_value, and pointers given ptr(...), vm_alloc,
\\   vm_alloc_object, string_bytes(...), shen_string_bytes(...) or shen_bytes_data(...). Not tracked, as
\\   nothing moves or frees them: literals, macros whose value is SPECIAL(...), ((shen_value)0x...) or
\\   another such macro, fix(...) and shen_make_fixnum(...), procedures read from a function cell, and
\\   what a function returns when every return gives one of those. Symbols are tracked: they never move,
\\   but a collection frees an unpublished one that nothing reaches and that has no value, function or
\\   arity. An array of values is one value, which any use of its name reads.
\\ - A call may collect if it has a path of calls to vm_collect. A call resolves to a definition in the
\\   caller's file first, as static functions do, then by name among the files linked with it: the
\\   runtime's files link together, and any other file links alone, with include/shen.h's inline
\\   functions. A call through a field of struct shen_api, as include/shen.h's functions make, resolves
\\   to what the runtime's table gives that field, in its designated initializer.
\\ - Order: statements in sequence, a call after its arguments, an assignment's target after its right
\\   side. Each arm of if, switch, ?: and #if/#ifdef/#else starts from the state before it; an arm that
\\   returns, goes to, or calls fatal/abort/exit/longjmp ends there. A loop's body is taken twice, the
\\   second time from where the first ends, for the edge back. A label is reached only from the statement
\\   before it, not from a goto: what follows a label that a goto reaches is read by hand.
\\ - vm_root(vm, &x) and shen_root(vm, &x) root x until vm_unroot or shen_unroot pops it.
\\ - A flag: the value given to x last, read after a call that may collect while x was not rooted; or
\\   read in one operand of a call or of an assignment while another operand may collect, as C leaves
\\   their order open.
\\ A macro defined as an attribute alone, such as EXPORT, is read as spaces. A function whose syntax still
\\ does not parse without the preprocessor is skipped and reported.
\\
\\ A state is [Vars Roots]: Vars holds [Name Kind DefinedAt Pending], Pending [] or [Callee Line];
\\ Roots is a stack of names. A statement gives [State Breaks], State none where control leaves.

(shen.x.namespace check-roots
  (import result ok err)
  (use buffer)
  (use io)
  (use treesitter)
  (use shen-jit)
  (externals [input-limit node-limit timeout])
  (export main)

\\ Strings

(define starts-with?
  "" _ -> true
  _ "" -> false
  P S -> (starts-with? (tlstr P) (tlstr S)) where (= (pos P 0) (pos S 0))
  _ _ -> false)

(define split-on
  Sep S -> (split-from Sep S "" []))

(define split-from
  _ "" Piece Pieces -> (reverse [Piece | Pieces])
  Sep S Piece Pieces -> (split-from Sep (tlstr S) "" [Piece | Pieces]) where (= (pos S 0) Sep)
  Sep S Piece Pieces -> (split-from Sep (tlstr S) (cn Piece (pos S 0)) Pieces))

(define trim-both
  S -> (trim-left (reverse-string (trim-left (reverse-string S)))))

(define trim-left
  "" -> ""
  S -> (trim-left (tlstr S)) where (element? (pos S 0) [" " "c#9;" "c#13;" "c#10;"])
  S -> S)

(define reverse-string
  S -> (fold-cn (reverse (explode S))))

(define fold-cn
  [] -> ""
  [C | Cs] -> (cn C (fold-cn Cs)))

(define words-of
  S -> (remove "" (split-on " " S)))

(define basename
  Path -> (last-of (split-on "/" Path)))

(define last-of
  [X] -> X
  [_ | Xs] -> (last-of Xs))

(define any?
  _ [] -> false
  F [X | Xs] -> (or (F X) (any? F Xs)))

(define dict-get
  Dict Key Default -> (trap-error (shen.<-dict Dict Key) (/. E Default)))

\\ Syntax

(define current-tree
  -> (value *tree*))

(define node-kind
  0 -> ""
  N -> (treesitter.kind (current-tree) N))

(define node-text
  N -> (treesitter.text (current-tree) N))

(define node-line
  N -> (+ 1 (hd (treesitter.start-point (current-tree) N))))

(define node-field
  N Field -> (treesitter.child-by-field (current-tree) N Field))

(define named-children
  0 -> []
  N -> (named-only (treesitter.children (current-tree) N)))

(define named-only
  [] -> []
  [C | Cs] -> [C | (named-only Cs)] where (and (treesitter.named? (current-tree) C) (not (= (node-kind C) "comment")))
  [_ | Cs] -> (named-only Cs))

\\ Every node below N, N first, in preorder.
(define descendants
  N -> [N | (mapcan (fn descendants) (treesitter.children (current-tree) N))])

(define callee
  Call -> (let F (node-field Call "function")
            (cases (= (node-kind F) "identifier") (node-text F)
                   (= (node-kind F) "field_expression")
                     (dict-get (value *api*) (node-text (node-field F "field")) none)
                   true none)))

(define calls-in
  N -> (mapcan (/. D (if (= (node-kind D) "call_expression")
                         (let C (callee D) (if (= C none) [] [C]))
                         []))
               (descendants N)))

\\ [Name Pointer? FunctionDeclarator], the last 0 for anything else.
(define declarator-name
  D -> (declarator-loop D false))

(define declarator-loop
  0 Pointer -> [none Pointer 0]
  D Pointer -> [(node-text D) Pointer 0] where (= (node-kind D) "identifier")
  D Pointer -> [(hd (declarator-name (node-field D "declarator"))) Pointer D]
    where (= (node-kind D) "function_declarator")
  D Pointer -> (declarator-loop (next-declarator D) (or Pointer (= (node-kind D) "pointer_declarator"))))

(define next-declarator
  D -> (let C (node-field D "declarator")
         (if (= C 0) (first-or-zero (named-children D)) C)))

(define first-or-zero
  [] -> 0
  [X | _] -> X)

\\ [Name Definition FunctionDeclarator] for each function defined in the current tree.
(define functions-of
  -> (functions-from 1 (treesitter.node-count (current-tree)) []))

(define functions-from
  I N Found -> (reverse Found) where (> I N)
  I N Found -> (functions-from (+ I 1) N (add-function I Found)))

(define add-function
  I Found -> Found where (not (= (node-kind I) "function_definition"))
  I Found -> (let D (declarator-name (node-field I "declarator"))
               (if (or (= (hd D) none) (= (nth 3 D) 0)) Found [[(hd D) I (nth 3 D)] | Found])))

(define nodes-of-kind
  Kind -> (nodes-of-kind-from Kind 1 (treesitter.node-count (current-tree)) []))

(define nodes-of-kind-from
  _ I N Found -> (reverse Found) where (> I N)
  Kind I N Found -> (nodes-of-kind-from Kind (+ I 1) N (if (= (node-kind I) Kind) [I | Found] Found)))

\\ A tree is [Path Snapshot Functions]; this makes it the current one.
(define in-tree
  [Path T _] -> (do (set *tree* T) (set *path* Path)))

\\ Calls that may collect

(define dict-key
  Path Name -> (cn Path (cn "|" Name)))

(define resolve
  Path Name -> (let Files (dict-get (value *defined*) Name [])
                 (if (element? Path Files) [[Path Name]]
                     (mapcan (/. F (if (linked? Path Name F) [[F Name]] [])) Files))))

\\ The runtime's files link together, any other file alone with include/shen.h, and the functions the
\\ C API's table gives are reached from any file. Path none, for any file.
(define linked?
  none _ _ -> true
  Path Name File -> (or (= (linked-with Path) (linked-with File)) (= File "include/shen.h")
                        (element? Name (value *api-functions*))))

(define linked-with
  Path -> "src/runtime/" where (starts-with? "src/runtime/" Path)
  Path -> Path)

\\ The C API's table: for each field of struct shen_api, the function its designated initializer gives.
(define find-api
  Trees -> (let Api (shen.dict 64)
                Pairs (mapcan (fn api-pairs) Trees)
             (do (map (/. P (shen.dict-> Api (hd P) (hd (tl P)))) Pairs)
                 (set *api* Api)
                 (set *api-functions* (map (/. P (hd (tl P))) Pairs)))))

(define api-pairs
  Tree -> (do (in-tree Tree)
              (mapcan (/. D (if (= (node-text (node-field D "type")) "struct shen_api")
                                (mapcan (fn api-pair)
                                        (mapcan (fn initializer-pairs)
                                                (filter-field "declarator" (treesitter.children (current-tree) D))))
                                []))
                      (nodes-of-kind "declaration"))))

(define initializer-pairs
  D -> (let V (node-field D "value")
         (if (= (node-kind V) "initializer_list") (filter-kind "initializer_pair" (named-children V)) [])))

(define api-pair
  P -> (let Designator (node-field P "designator")
            Value (node-field P "value")
            Field (filter-kind "field_identifier" (named-children Designator))
         (if (and (cons? Field) (= (node-kind Value) "identifier"))
             [[(node-text (hd Field)) (node-text Value)]]
             [])))

(define may-collect?
  _ "vm_collect" -> true
  Path Name -> (any? (/. R (dict-get (value *collects*) (dict-key (hd R) (hd (tl R))) false)) (resolve Path Name)))

(define find-collecting
  Trees -> (let Defined (shen.dict 4096)
                _ (set *defined* Defined)
                Bodies (mapcan (/. Tree (bodies Tree Defined)) Trees)
                Callers (shen.dict 4096)
                _ (map (/. B (add-callers Callers B)) Bodies)
                Seen (shen.dict 4096)
                Start (resolve none "vm_collect")
                _ (map (/. R (shen.dict-> Seen (dict-key (hd R) (hd (tl R))) true)) Start)
             (do (set *collect-count* (length Start)) (spread Callers Seen Start) (set *collects* Seen))))

(define bodies
  [Path T Fns] Defined ->
    (do (in-tree [Path T Fns])
        (map (/. F (do (shen.dict-> Defined (hd F) (adjoin Path (dict-get Defined (hd F) [])))
                       [Path (hd F) (calls-in (body-of (hd (tl F))))]))
             Fns)))

(define body-of
  Definition -> (let B (node-field Definition "body") (if (= B 0) Definition B)))

(define add-callers
  Callers [Path Name Callees] ->
    (map (/. C (map (/. R (let K (dict-key (hd R) (hd (tl R)))
                            (shen.dict-> Callers K [[Path Name] | (dict-get Callers K [])])))
                    (resolve Path C)))
         Callees))

(define spread
  _ _ [] -> true
  Callers Seen [[Path Name] | Todo] ->
    (spread Callers Seen (append (unseen Seen (dict-get Callers (dict-key Path Name) [])) Todo)))

(define unseen
  _ [] -> []
  Seen [R | Rs] -> (unseen Seen Rs) where (dict-get Seen (dict-key (hd R) (hd (tl R))) false)
  Seen [R | Rs] -> (do (shen.dict-> Seen (dict-key (hd R) (hd (tl R))) true)
                       (set *collect-count* (+ 1 (value *collect-count*)))
                       [R | (unseen Seen Rs)]))

\\ Values that cannot go

(define find-immovable
  Trees -> (do (set *immovable-names* (immovable-names (mapcan (fn preproc-defs) Trees) []))
               (set *immovable-functions* ["fix" "SPECIAL" "shen_make_fixnum"])
               (immovable-functions (mapcan (fn returns-of) Trees))))

(define preproc-defs
  Tree -> (do (in-tree Tree)
              (mapcan (/. D (let N (node-field D "name") V (node-field D "value")
                              (if (or (= N 0) (= V 0)) [] [[(node-text N) (trim-both (node-text V))]])))
                      (nodes-of-kind "preproc_def"))))

(define immovable-names
  Defs Names -> (let New (mapcan (/. D (if (and (not (element? (hd D) Names))
                                                (or (starts-with? "SPECIAL(" (hd (tl D)))
                                                    (starts-with? "((shen_value)0x" (hd (tl D)))
                                                    (element? (hd (tl D)) Names)))
                                           [(hd D)] []))
                                 Defs)
                  (if (empty? New) Names (immovable-names Defs (append New Names)))))

\\ [Tree Name Returned] for each function: the first value each of its returns gives, or none.
(define returns-of
  [Path T Fns] -> (do (in-tree [Path T Fns])
                      (map (/. F [[Path T Fns] (hd F)
                                  (mapcan (/. D (if (= (node-kind D) "return_statement")
                                                    [(first-or-none (named-children D))] []))
                                          (descendants (hd (tl F))))])
                           Fns)))

(define first-or-none
  [] -> none
  [X | _] -> X)

(define immovable-functions
  Returns -> (let New (mapcan (/. R (if (and (not (element? (hd (tl R)) (value *immovable-functions*)))
                                             (all-immovable? (hd R) (hd (tl (tl R)))))
                                        [(hd (tl R))] []))
                              Returns)
               (if (empty? New) true
                   (do (set *immovable-functions* (append New (value *immovable-functions*)))
                       (immovable-functions Returns)))))

(define all-immovable?
  _ [] -> false
  Tree Values -> (do (in-tree Tree) (every-immovable? Values)))

(define every-immovable?
  [] -> true
  [none | _] -> false
  [V | Vs] -> (and (immovable? V) (every-immovable? Vs)))

(define immovable?
  0 -> false
  N -> (immovable-kind? N (node-kind N)))

(define immovable-kind?
  N K -> true where (element? K ["number_literal" "char_literal" "true" "false" "null"])
  N "identifier" -> (element? (node-text N) (value *immovable-names*))
  N "parenthesized_expression" -> (let Inner (named-children N) (and (cons? Inner) (immovable? (last-of Inner))))
  N "cast_expression" -> (immovable? (node-field N "value"))
  N "conditional_expression" -> (and (immovable? (node-field N "consequence"))
                                     (immovable? (node-field N "alternative")))
  N "call_expression" -> (element? (callee N) (value *immovable-functions*))
  N "pointer_expression" -> (let A (node-field N "argument")
                              (and (starts-with? "*" (node-text N)) (= (node-kind A) "call_expression")
                                   (= (callee A) "cell_function")))
  _ _ -> false)

\\ States

(define var-entry
  _ [] -> []
  Name [[Name | R] | _] -> [Name | R]
  Name [_ | Vs] -> (var-entry Name Vs))

(define put-var
  E [] -> [E]
  [Name | R] [[Name | _] | Vs] -> [[Name | R] | Vs]
  E [V | Vs] -> [V | (put-var E Vs)])

(define del-var
  _ [] -> []
  Name [[Name | _] | Vs] -> Vs
  Name [V | Vs] -> [V | (del-var Name Vs)])

(define merge-states
  States -> (merge-all (remove none States)))

(define merge-all
  [] -> none
  [S] -> S
  [[V1 R1] [V2 _] | Ss] -> (merge-all [[(merge-vars V1 V2) R1] | Ss]))

(define merge-vars
  Vars [] -> Vars
  Vars [E | Es] -> (let Mine (var-entry (hd E) Vars)
                     (merge-vars (if (or (empty? Mine) (and (empty? (nth 4 Mine)) (cons? (nth 4 E))))
                                     (put-var E Vars) Vars)
                                 Es)))

(define add-flag
  Name Kind Defined Callee CallLine UseLine How ->
    (set *flags* [[(value *path*) (value *function*) Name Kind Defined Callee CallLine UseLine How]
                  | (value *flags*)]))

(define read-var
  [Vars Roots] Name N ->
    (let E (var-entry Name Vars)
      (if (or (empty? E) (empty? (nth 4 E))) [Vars Roots]
          (let Pending (nth 4 E)
            (do (add-flag Name (nth 2 E) (nth 3 E) (hd Pending) (hd (tl Pending)) (node-line N)
                      (if (> (value *back-edge*) 0) next-pass after))
                [(put-var [Name (nth 2 E) (nth 3 E) []] Vars) Roots])))))

(define collecting-call
  [Vars Roots] Callee N ->
    [(map (/. E (if (and (empty? (nth 4 E)) (not (element? (hd E) Roots)))
                    [(hd E) (nth 2 E) (nth 3 E) [Callee (node-line N)]] E))
          Vars)
     Roots])

\\ Values and declarations

(define value-kind
  Name Rhs -> (let Type (assoc Name (value *types*))
                (cases (empty? Type) none
                       (and (value-type? (nth 2 Type)) (not (nth 3 Type)))
                         (if (and (not (= Rhs 0)) (immovable? Rhs)) none (nth 2 Type))
                       (and (nth 3 Type) (not (= Rhs 0))
                            (any? (/. C (element? C ["ptr" "vm_alloc" "vm_alloc_object" "string_bytes"
                                                     "shen_string_bytes" "shen_bytes_data"]))
                                  (calls-in Rhs)))
                         "heap pointer"
                       true none)))

(define value-type?
  Type -> (element? Type ["V" "shen_value"]))

(define define-var
  [Vars Roots] Name Rhs N true -> (let E (var-entry Name Vars)
                                    (if (empty? E) (define-var [Vars Roots] Name Rhs N false)
                                        [(put-var [Name (nth 2 E) (node-line N) []] Vars) Roots]))
  [Vars Roots] Name Rhs N false -> (let K (value-kind Name Rhs)
                                     (if (= K none) [(del-var Name Vars) Roots]
                                         [(put-var [Name K (node-line N) []] Vars) Roots])))

(define set-type
  Name Type Pointer -> (set *types* [[Name Type Pointer] | (value *types*)]))

(define declaration
  St N -> (let Type (node-field N "type")
                TypeText (if (= Type 0) "" (node-text Type))
            (declarators St TypeText (filter-field "declarator" (treesitter.children (current-tree) N)))))

(define filter-field
  _ [] -> []
  Field [C | Cs] -> [C | (filter-field Field Cs)] where (= (treesitter.field (current-tree) C) Field)
  Field [_ | Cs] -> (filter-field Field Cs))

(define declarators
  St _ [] -> St
  St Type [D | Ds] -> (declarators (declarator St Type D) Type Ds))

(define declarator
  St Type D -> (let Name (declarator-name (node-field D "declarator"))
                    Value (node-field D "value")
                    _ (set-type (hd Name) Type (hd (tl Name)))
                 (define-var (if (= Value 0) St (expr St Value)) (hd Name) Value D false))
    where (= (node-kind D) "init_declarator")
  [Vars Roots] Type D -> (let Name (declarator-name D)
                           (if (and (not (= (hd Name) none)) (= (nth 3 Name) 0))
                               (do (set-type (hd Name) Type (hd (tl Name))) [(del-var (hd Name) Vars) Roots])
                               [Vars Roots])))

\\ Expressions, in evaluation order

(define expr
  St 0 -> St
  St N -> (expr-kind St N (node-kind N)))

(define exprs
  St [] -> St
  St [N | Ns] -> (exprs (expr St N) Ns))

(define expr-kind
  St N "identifier" -> (read-var St (node-text N) N)
  St N K -> St where (element? K ["sizeof_expression" "field_identifier" "string_literal" "number_literal"])
  St N "call_expression" -> (call-expr St N)
  St N "assignment_expression" -> (assignment St N)
  St N "conditional_expression" -> (let C (expr St (node-field N "condition"))
                                     (merge-states [(expr C (node-field N "consequence"))
                                             (expr C (node-field N "alternative"))]))
  St N "update_expression" -> (let A (node-field N "argument")
                                (if (= (node-kind A) "identifier")
                                    (define-var (read-var St (node-text A) A) (node-text A) 0 N true)
                                    (expr St A)))
  St N _ -> (exprs St (named-children N)))

(define call-expr
  St N -> (let F (node-field N "function")
               Callee (callee N)
               Args (named-children (node-field N "arguments"))
               St1 (if (and (not (= F 0)) (= Callee none)) (expr St F) St)
            (if (element? Callee ["vm_root" "shen_root"]) (root-arguments St1 (if (empty? Args) [] (tl Args)))
                (after-call (exprs (unsequenced St1 Args) Args) Callee Args N))))

(define after-call
  [Vars Roots] Callee Args _ -> [Vars (unroot Roots (count-of Args))] where (element? Callee ["vm_unroot" "shen_unroot"])
  St Callee _ N -> (collecting-call St Callee N) where (and (not (= Callee none)) (may-collect? (value *path*) Callee))
  St _ _ _ -> St)

(define count-of
  [_ C | _] -> (hd (read-from-string (node-text C))) where (= (node-kind C) "number_literal")
  _ -> all)

(define unroot
  _ all -> []
  [] _ -> []
  Roots 0 -> Roots
  [_ | Roots] N -> (unroot Roots (- N 1)))

(define root-arguments
  St [] -> St
  [Vars Roots] [A | As] -> (root-arguments [Vars [(node-text (node-field A "argument")) | Roots]] As)
    where (and (= (node-kind A) "pointer_expression") (starts-with? "&" (node-text A))
               (= (node-kind (node-field A "argument")) "identifier"))
  St [A | As] -> (root-arguments (expr St A) As))

(define assignment
  St N -> (let Left (node-field N "left")
               Right (node-field N "right")
               Op (node-field N "operator")
               Compound (and (not (= Op 0)) (not (= (node-text Op) "=")))
            (if (= (node-kind Left) "identifier")
                (let Name (node-text Left)
                  (define-var (expr (if Compound (read-var St Name Left) St) Right) Name Right N Compound))
                (expr (expr (unsequenced St [Left Right]) Right) Left))))

\\ C leaves unsequenced the operands of a call, and the two sides of an assignment: a value read in
\\ one of them may be read before or after another collects, and is stale either way.
(define unsequenced
  St Operands -> (let All (map (/. O (effects St O)) Operands)
                   (do (unsequenced-each St All All 0) St)))

\\ [Reads Collects]: the tracked, unrooted values the operand reads, as [Name Node], and the first call
\\ in it that may collect, as [Callee Line], or [].
(define effects
  [Vars Roots] N -> (effects-from Vars Roots (descendants N) [] []))

(define effects-from
  _ _ [] Reads Collects -> [(reverse Reads) Collects]
  Vars Roots [D | Ds] Reads Collects ->
    (let K (node-kind D)
      (cases (and (= K "identifier") (not (= (treesitter.field (current-tree) D) "function")))
               (let Name (node-text D) E (var-entry Name Vars)
                 (effects-from Vars Roots Ds
                   (if (and (cons? E) (empty? (nth 4 E)) (not (element? Name Roots)) (empty? (assoc Name Reads)))
                       [[Name D] | Reads] Reads)
                   Collects))
             (and (= K "call_expression") (empty? Collects) (not (= (callee D) none))
                  (may-collect? (value *path*) (callee D)))
               (effects-from Vars Roots Ds Reads [(callee D) (node-line D)])
             true (effects-from Vars Roots Ds Reads Collects))))

(define unsequenced-each
  _ _ [] _ -> true
  St All [[Reads _] | Rest] I -> (do (unsequenced-with St Reads All 0 I)
                                     (unsequenced-each St All Rest (+ I 1))))

(define unsequenced-with
  _ _ [] _ _ -> true
  St Reads [[_ Collects] | Rest] J I ->
    (do (if (and (not (= I J)) (cons? Collects)) (flag-reads St Reads Collects) true)
        (unsequenced-with St Reads Rest (+ J 1) I)))

(define flag-reads
  _ [] _ -> true
  [Vars Roots] [[Name Node] | Rs] [Callee Line] ->
    (let E (var-entry Name Vars)
      (do (add-flag Name (nth 2 E) (nth 3 E) Callee Line (node-line Node) operand)
          (flag-reads [Vars Roots] Rs [Callee Line]))))

\\ Statements

(define stmt
  St N -> (stmt-kind St N (node-kind N)))

(define stmts
  St [] Breaks -> [St Breaks]
  St [N | Ns] Breaks -> (let R (stmt St N)
                          (if (= (hd R) none) [none (append Breaks (hd (tl R)))]
                              (stmts (hd R) Ns (append Breaks (hd (tl R)))))))

(define noreturn-call?
  N -> (and (= (node-kind N) "call_expression") (element? (callee N) ["fatal" "abort" "exit" "longjmp" "_exit"])))

(define stmt-kind
  St N "compound_statement" -> (stmts St (named-children N) [])
  St N K -> (preproc St N K) where (element? K ["preproc_if" "preproc_ifdef" "preproc_elif" "preproc_else"])
  St N "declaration" -> [(declaration St N) []]
  St N K -> (do (exprs St (named-children N)) [none []]) where (element? K ["return_statement" "goto_statement"])
  St N "break_statement" -> [none [St]]
  St N "continue_statement" -> (do (if (cons? (value *continues*))
                                       (set *continues* [[St | (hd (value *continues*))] | (tl (value *continues*))])
                                       true)
                                   [none []])
  St N "expression_statement" -> (let Named (named-children N)
                                   (if (any? (fn noreturn-call?) Named)
                                       (do (exprs St Named) [none []])
                                       [(exprs St Named) []]))
  St N "if_statement" -> (let C (expr St (node-field N "condition"))
                              A (stmt C (node-field N "consequence"))
                              Alt (node-field N "alternative")
                              B (if (= Alt 0) [C []]
                                    (let Body (named-children Alt)
                                      (if (empty? Body) [C []] (stmt C (last-of Body)))))
                           [(merge-states [(hd A) (hd B)]) (append (hd (tl A)) (hd (tl B)))])
  St N K -> (loop-stmt St N K) where (element? K ["while_statement" "for_statement" "do_statement"])
  St N "switch_statement" -> (switch-stmt St N)
  St N "labeled_statement" -> (let Inner (remove-kind "statement_identifier" (named-children N))
                                (if (empty? Inner) [St []] (stmt St (last-of Inner))))
  St N _ -> [(exprs St (named-children N)) []])

(define remove-kind
  _ [] -> []
  K [N | Ns] -> (remove-kind K Ns) where (= (node-kind N) K)
  K [N | Ns] -> [N | (remove-kind K Ns)])

\\ One arm of #if/#ifdef/#elif/#else is compiled; each starts from the state before.
(define preproc
  St N K -> (let Body (remove-fields ["name" "condition" "alternative"] (named-children N))
                 Arm (stmts St Body [])
                 Alt (node-field N "alternative")
                 Other (if (= Alt 0) [St []] (stmt St Alt))
              (if (= K "preproc_else") Arm
                  [(merge-states [(hd Arm) (hd Other)]) (append (hd (tl Arm)) (hd (tl Other)))])))

(define remove-fields
  _ [] -> []
  Fields [N | Ns] -> (remove-fields Fields Ns) where (element? (treesitter.field (current-tree) N) Fields)
  Fields [N | Ns] -> [N | (remove-fields Fields Ns)])

(define switch-stmt
  St N -> (let C (expr St (node-field N "condition"))
               Cases (filter-kind "case_statement" (named-children (node-field N "body")))
               Default (any? (/. Case (starts-with? "default" (node-text Case))) Cases)
               Outs (mapcan (/. Case (case-arm C Case)) Cases)
            [(merge-states (if Default Outs [C | Outs])) []]))

(define filter-kind
  _ [] -> []
  K [N | Ns] -> [N | (filter-kind K Ns)] where (= (node-kind N) K)
  K [_ | Ns] -> (filter-kind K Ns))

(define case-arm
  St Case -> (let Value (node-field Case "value")
                  R (stmts St (remove Value (named-children Case)) [])
               [(hd R) | (hd (tl R))]))

\\ A loop in evaluation order, with its edge back: the body twice, the second time from the state the
\\ first pass ends in, falling through or by continue. It ends where its condition fails, or by break.
(define loop-stmt
  St N K -> (let Init (node-field N "initializer")
                 St1 (cases (= Init 0) St
                            (= (node-kind Init) "declaration") (declaration St Init)
                            true (expr St Init))
              [(merge-states (loop-passes [false true] St1 N K [])) []]))

(define loop-passes
  [] _ _ _ Ends -> Ends
  [Again | Passes] Head N K Ends ->
    (let Cond (node-field N "condition")
         _ (if Again (set *back-edge* (+ (value *back-edge*) 1)) true)
         Cur (if (and (not (= K "do_statement")) (not (= Cond 0))) (expr Head Cond) Head)
         Ends1 (if (= K "do_statement") Ends [Cur | Ends])
         _ (set *continues* [[] | (value *continues*)])
         Body (node-field N "body")
         R (if (= Body 0) [Cur []] (stmt Cur Body))
         Continues (hd (value *continues*))
         _ (set *continues* (tl (value *continues*)))
         Tail (merge-states [(hd R) | Continues])
         Ends2 (append (hd (tl R)) Ends1)
         Tail1 (if (or (= Tail none) (= (node-field N "update") 0)) Tail (expr Tail (node-field N "update")))
         Tail2 (if (or (= Tail1 none) (not (= K "do_statement")) (= Cond 0)) Tail1 (expr Tail1 Cond))
         Ends3 (if (and (= K "do_statement") (not (= Tail2 none))) [Tail2 | Ends2] Ends2)
         _ (if Again (set *back-edge* (- (value *back-edge*) 1)) true)
      (if (= Tail2 none) Ends3 (loop-passes Passes Tail2 N K Ends3))))

\\ A function

(define check-function
  Definition Declarator ->
    (do (set *types* [])
        (set *continues* [])
        (set *back-edge* 0)
        (stmt [(parameters (named-children (node-field Declarator "parameters"))) []]
              (node-field Definition "body"))))

(define parameters
  [] -> []
  [P | Ps] -> (parameters Ps) where (not (= (node-kind P) "parameter_declaration"))
  [P | Ps] -> (let Type (node-field P "type")
                   TypeText (if (= Type 0) "" (node-text Type))
                   Name (declarator-name (node-field P "declarator"))
                (if (= (hd Name) none) (parameters Ps)
                    (do (set-type (hd Name) TypeText (hd (tl Name)))
                        (if (and (value-type? TypeText) (not (hd (tl Name))))
                            [[(hd Name) TypeText (node-line P) []] | (parameters Ps)]
                            (parameters Ps))))))

\\ Running it

(define read-tree
  Language Path -> (read-input Language Path (io.read-file Path 16777216)))

(define read-input
  Language Path (:ok Input) -> (parsed Path (without-attributes Language Path Input (tree-of Path (parse Language Input))))
  _ Path _ -> (error "check-roots: cannot read ~A" Path))

(define parse
  Language Input -> (treesitter.parse Language Input [[input-limit 16777216] [node-limit 4194304] [timeout 60000]]))

(define tree-of
  _ (:ok T) -> T
  Path (:err E) -> (error "check-roots: ~A: ~A" Path (treesitter.error-message E)))

\\ A macro defined as an attribute alone, as EXPORT is, as __attribute__((visibility("default"))) or as
\\ __declspec(dllexport), does not parse before a function without the preprocessor: its uses are read
\\ as spaces, which keeps every other byte and line where it was.
(define without-attributes
  Language Path Input T -> (do (set *tree* T)
                               (let Uses (attribute-uses (attribute-macros))
                                 (if (empty? Uses) T
                                     (do (map (/. U (blank Input (treesitter.start-byte T U) (treesitter.end-byte T U))) Uses)
                                         (tree-of Path (parse Language Input)))))))

(define attribute-macros
  -> (mapcan (/. D (let N (node-field D "name") V (node-field D "value")
                     (if (and (not (= N 0)) (not (= V 0))
                              (any? (/. P (starts-with? P (trim-both (node-text V)))) ["__attribute__" "__declspec"]))
                         [(node-text N)] [])))
             (nodes-of-kind "preproc_def")))

(define attribute-uses
  [] -> []
  Names -> (filter-nodes (/. N (and (element? (node-kind N) ["identifier" "type_identifier"])
                                    (element? (node-text N) Names)
                                    (not (= (node-kind (treesitter.parent (current-tree) N)) "preproc_def"))))))

(define filter-nodes
  F -> (filter-nodes-from F 1 (treesitter.node-count (current-tree)) []))

(define filter-nodes-from
  _ I N Found -> (reverse Found) where (> I N)
  F I N Found -> (filter-nodes-from F (+ I 1) N (if (F I) [I | Found] Found)))

(define blank
  _ I End -> true where (>= I End)
  Input I End -> (do (buffer.u8-> Input I 32) (blank Input (+ I 1) End)))

(define language-of
  _ (:ok Language) -> Language
  Grammar _ -> (error "check-roots: cannot load the C grammar ~A" Grammar))

(define parsed
  Path T -> (do (set *tree* T) [Path T (functions-of)]))

(define check-tree
  [Path T Fns] -> (do (in-tree [Path T Fns])
                      (map (/. F (do (set *function* (hd F))
                                     (if (treesitter.has-error? T (hd (tl F)))
                                         (set *skipped* (adjoin [(basename Path) (hd F)] (value *skipped*)))
                                         (do (check-function (hd (tl F)) (hd (tl (tl F))))
                                             (set *checked* (+ 1 (value *checked*)))))))
                           Fns)))

\\ One flag for each value given, at its earliest read.
(define one-each
  [] Kept -> Kept
  [F | Fs] Kept -> (one-each Fs (keep-earliest F Kept)))

(define keep-earliest
  F [] -> [F]
  F [G | Gs] -> (if (< (nth 8 F) (nth 8 G)) [F | Gs] [G | Gs]) where (same-value? F G)
  F [G | Gs] -> [G | (keep-earliest F Gs)])

(define same-value?
  [P Fn V K D | _] [P Fn V K D | _] -> true
  _ _ -> false)

(define describe
  [Path Function Var Kind Defined Callee CallLine UseLine How] ->
    (make-string "~A:~A: ~A (~A, given at ~A) ~A" (basename Path) Function Var Kind Defined
      (cases (= How after) (make-string "held across ~A at ~A, read at ~A" Callee CallLine UseLine)
             (= How next-pass) (make-string "held across ~A at ~A, read at ~A on the loop's next pass"
                                            Callee CallLine UseLine)
             true (make-string "read at ~A in an operand unsequenced with ~A at ~A" UseLine Callee CallLine))))

(define flag-key
  [Path Function Var | _] -> [(basename Path) Function Var])

\\ Lines "flag FILE FUNCTION VARIABLE: reason" and "skip FILE FUNCTION: reason"; # starts a comment.
(define read-known
  Path -> (mapcan (/. Line (known-line Path (trim-both (hd (split-on "#" Line))))) (split-on "c#10;" (read-file-as-string Path))))

(define known-line
  _ "" -> []
  Path Line -> (let Parts (split-on ":" Line)
                    Words (words-of (hd Parts))
                    Reason (trim-both (fold-cn (tl Parts)))
                 (if (and (not (= Reason ""))
                          (or (and (= (hd Words) "flag") (= (length Words) 4))
                              (and (= (hd Words) "skip") (= (length Words) 3))))
                     [Words]
                     (error "check-roots: ~A: expected 'flag FILE FUNCTION VARIABLE: reason' or 'skip FILE FUNCTION: reason', not ~S"
                            Path Line))))

(define main
  Grammar Mode Paths Known ->
    (let Language (language-of Grammar (treesitter.load-language "C" [Grammar] "tree_sitter_c"))
         _ (distinct-basenames Paths [])
         Trees (map (/. P (read-tree Language P)) Paths)
         _ (find-api Trees)
         _ (find-collecting Trees)
         _ (find-immovable Trees)
         _ (set *flags* [])
         _ (set *skipped* [])
         _ (set *checked* 0)
         _ (map (fn check-tree) Trees)
         Flags (one-each (reverse (value *flags*)) [])
         _ (map (/. F (output "~A~%" (describe F))) Flags)
         _ (output "-- ~A flags; ~A functions checked, ~A skipped for syntax errors; ~A functions may collect~%"
                   (length Flags) (value *checked*) (length (value *skipped*))
                   (- (value *collect-count*) 1))
      (shen-jit.exit (if (= Mode "fixture") (fixture-result Trees Flags) (known-result Flags Known)))))

\\ Flags and Known name a file by its basename.
(define distinct-basenames
  [] _ -> true
  [P | Ps] Seen -> (error "check-roots: two files named ~A" (basename P)) where (element? (basename P) Seen)
  [P | Ps] Seen -> (distinct-basenames Ps [(basename P) | Seen]))

(define fixture-result
  Trees Flags ->
    (let Flagged (map (/. F (nth 2 F)) Flags)
         Names (mapcan (/. T (map (fn hd) (nth 3 T))) Trees)
         Missed (remove-if-flagged Flagged (filter-bad Names))
         Extra (remove-bad Flagged)
         Wrong (append (map (/. N [N "not flagged"]) Missed) (map (/. N [N "flagged"]) Extra))
         _ (map (/. W (output "FAIL ~A: ~A~%" (hd W) (hd (tl W)))) Wrong)
         _ (output "~A passed, ~A failed (check-roots fixture)~%" (- (length Names) (length Wrong)) (length Wrong))
      (if (empty? Wrong) 0 1)))

(define filter-bad
  [] -> []
  [N | Ns] -> [N | (filter-bad Ns)] where (starts-with? "bad_" N)
  [_ | Ns] -> (filter-bad Ns))

(define remove-bad
  [] -> []
  [N | Ns] -> (remove-bad Ns) where (starts-with? "bad_" N)
  [N | Ns] -> (adjoin N (remove-bad Ns)))

(define remove-if-flagged
  _ [] -> []
  Flagged [N | Ns] -> (remove-if-flagged Flagged Ns) where (element? N Flagged)
  Flagged [N | Ns] -> [N | (remove-if-flagged Flagged Ns)])

(define known-result
  Flags Known ->
    (let Entries (read-known Known)
         KnownFlags (mapcan (/. E (if (= (hd E) "flag") [(tl E)] [])) Entries)
         KnownSkips (mapcan (/. E (if (= (hd E) "skip") [(tl E)] [])) Entries)
         Keys (map (fn flag-key) Flags)
         New (append (mapcan (/. F (if (element? (flag-key F) KnownFlags) [] [(describe F)])) Flags)
                     (mapcan (/. S (if (element? S KnownSkips) []
                                       [(make-string "~A:~A: skipped for a syntax error" (hd S) (hd (tl S)))]))
                             (value *skipped*)))
         Gone (append (mapcan (/. K (if (element? K Keys) [] [(cn "flag " (join-words K))])) KnownFlags)
                      (mapcan (/. S (if (element? S (value *skipped*)) [] [(cn "skip " (join-words S))])) KnownSkips))
         _ (map (/. L (output "NEW ~A~%" L)) New)
         _ (map (/. L (output "GONE ~A: listed in ~A but no longer found; remove it~%" L Known)) Gone)
         _ (if (empty? New) true
               (output "A new flag is a value from the heap read after a call that may collect, without a root, as the rules above see it: root it, or list it with the reason it is safe. A new skip is a function the check cannot parse: read it by hand.~%"))
      (if (and (empty? New) (empty? Gone)) 0 1)))

(define join-words
  [W] -> W
  [W | Ws] -> (cn W (cn " " (join-words Ws))))

)
