\\ What a change did to Shen/JIT's Shen code and C, and how it connects: each definition it adds, removes or
\\ changes, what that definition calls and the data it touches before and after, what calls it, a
\\ changed arity or type with the callers that give it another number of arguments, which of its
\\ clauses changed and how, and the links between areas the change makes or breaks; then, in a line,
\\ where they were gathered, the test targets that load what changed or name its other files.
\\ A module, tools/change-map.shenmod; tools/change-map-gather.shen gathers what it reads, and runs it.
\\
\\ (change-map.main Dir Mode Names) reads, in Dir:
\\ - descriptors: every .shenmod file, a path a line; extra: Shen files outside modules to read, as src/'s,
\\   and src/port's KLambda;
\\ - changed: "STATUS<TAB>PATH" for each file that differs from the base (A, M or D), with the base's
\\   version of each file under Dir/old/;
\\ - loads: "TARGET<TAB>WHAT" for each test target, WHAT a module's name or descriptor's path, @FILE for
\\   a file it names, or $ where it names a module through a variable;
\\ - targets: the test targets, a name a line, none where they were not gathered;
\\ - names: "TARGET<TAB>PATH" for each file or directory of the repository a test target names;
\\ - aggregates: "TARGET<TAB>MEMBER" for each target that only runs others;
\\ - inventory/KIND.base and KIND.head: the runtime's inventories (primitives, instructions, types, vm)
\\   where the change touches their files, "NAME<TAB>DETAIL" a line;
\\ - outcome/: for the page, what the copies of the tests with new cases printed, N.base and N.head for
\\   the file on line N of outcome/files, and why a side was not built.
\\ Mode "revisions" maps the changed files; mode "modules" takes Names, module names, as changed, and
\\ gives only the test targets; mode "cases" writes those copies, for change-map-gather.shen to run.
\\
\\ Each file is read whole by read-from-string-unprocessed, which loads nothing and expands no macros,
\\ past top-level strings, which are KLambda's comments. A top-level form whose head is datatype or
\\ declare or starts with def defines its second element (the head of it, if a list), as a KLambda defun
\\ does, with the arity of its parameters and the calls of its body; another form gathers with those of
\\ its head, as (export ...). A definition's type in braces after its name is no call, nor are a
\\ defstruct's fields, though the function its (printer F) names is, nor what a declare names, nor a
\\ datatype's types and the forms its rules type, though what its side conditions call is. Shen is read where it changes under lib/,
\\ example-apps/, tools/, src/ and tests/, and always in src/ and modules, with the port's KLambda; a
\\ test's file outside modules may call any Shen, a module's or not. Names are qualified as
\\ shen.x.namespace qualifies them, from the namespace's header: externals, variables, system functions
\\ and shen. or NAMESPACE. names stay, imports and use prefixes give their owner's.
\\ A definition calls the heads of its forms, what fn and function name, and a define's name it passes
\\ along; a call of T.make, T? or T.FIELD is one of the defstruct T. It writes a property with put and
\\ unput and a global with set, and reads them with get and value, which it calls too, as set and value
\\ are primitives; and it reads a property by naming it, where some definition writes it and its name is
\\ qualified. The top-level forms of a file outside definitions with one head, as a test's checks or a
\\ set, are one group, shown as "(HEAD ...) in FILE", which calls, writes and reads as a definition does,
\\ its head included, but defines nothing. A call resolves to its own area's definition where it has one.
\\ A call a changed definition no longer makes, but still reaches through definitions the change adds,
\\ shows under the one it now calls, as when part of it moves into a new one. What a definition may do,
\\ through what it calls, are its effects: a changed one shows those it gains and loses, an added one
\\ those it has, and a definition the change leaves alone whose effects change shows under the changed
\\ one that causes it.
\\ Two versions of a definition differ if their forms do, so comments and layout are no change. Modules:
\\ a module loads what it requires, found in its descriptor's directory first, then in lib/; a file
\\ outside modules counts as its directory's.

\\ C comes from the facts tools/check-roots.shen writes, where a change touches it: c-head, every
\\ function of the C the runtime links or that calls it, and c-base, the changed files' at the base,
\\ which know the names every other file declares, as the primitives' enum and table. Each C file is an area; a call resolves as
\\ the facts write it, a static callee as Path#Name; a function changes where its tokens, past comments,
\\ do, and shows its lines before and after. In a switch on primitives, each run of case labels P_... is
\\ an arm, named by the primitive_table entry in enum Prim's place, the head's or, for one removed, the
\\ base's; a changed arm names its primitive, the Shen that calls it and the Shen that names it only as
\\ data, as the lowerer's templates do, and a removed one that Shen still calls or names is looked at
\\ first; a changed helper names the primitives whose arms call it. A define-foreign or define-foreign-procedure calls the C
\\ function it names, where the C read defines it, in any area; define-foreign gives it one argument for
\\ each of its types. A C function shows the bindings that reach it, naming it or a function of its
\\ file that calls it, and the Shen that calls those; a binding, the C it names where that takes
\\ another number of arguments, or where it named C read here before and now names none.

\\ The page draws, after an overview, what the cases the change adds to the tests compute at each side,
\\ beside what each expects; what the lowerer makes otherwise; each inventory the change touches, the
\\ runtime's or a file's exports, as cells new, gone or changed. Then the parts: the definitions that
\\ change together, where one calls another in a new way, each said in sentences of what it now does
\\ otherwise: when each call happens, under the tests,
\\ guards and handlers it is under; the clauses it gains, loses or matches otherwise; the values, data
\\ and effects it gains or loses. Apart from those, the reshaping that does the same as before: code
\\ moved into new definitions, an argument only passed on, variables renamed, a test left to a callee.
\\ Beside them, the paragraphs of the commit message (Dir/message) that name their definitions, and
\\ the sentences their comments gain.

(shen.x.namespace change-map
  (externals [datatype declare name requires sources use import shadow export externals with-externals
              protect put get unput set value fn function cons =>])
  (use shen-jit)
  (export main)

\\ Strings

(define starts-with?
  "" _ -> true
  _ "" -> false
  P S -> (starts-with? (tlstr P) (tlstr S)) where (= (pos P 0) (pos S 0))
  _ _ -> false)

(define ends-with?
  P S -> (starts-with? (reverse-string P) (reverse-string S)))

(define reverse-string
  S -> (fold-cn (reverse (explode S))))

(define fold-cn
  [] -> ""
  [C | Cs] -> (cn C (fold-cn Cs)))

(define drop
  0 S -> S
  N S -> (drop (- N 1) (tlstr S)))

(define split-on
  Sep S -> (split-from Sep S "" []))

(define split-from
  _ "" Piece Pieces -> (reverse [Piece | Pieces])
  Sep S Piece Pieces -> (split-from Sep (tlstr S) "" [Piece | Pieces]) where (= (pos S 0) Sep)
  Sep S Piece Pieces -> (split-from Sep (tlstr S) (cn Piece (pos S 0)) Pieces))

(define lines-of
  Path -> (remove "" (split-on "c#10;" (read-file-as-string Path))))

(define fields-of
  Path -> (map (/. L (split-on "c#9;" L)) (lines-of Path)))

\\ The directory of a path, without its last /; "." for none.
(define directory
  Path -> (let Parts (split-on "/" Path)
            (if (= (tl Parts) []) "." (join "/" (reverse (tl (reverse Parts)))))))

(define join
  _ [] -> ""
  _ [S] -> S
  Sep [S | Ss] -> (cn S (cn Sep (join Sep Ss))))

(define path-in
  "." File -> File
  Dir File -> (make-string "~A/~A" Dir File))

\\ Modules: [Path Name Dir Requires Sources], names and paths as strings.

(define read-module
  Path -> (read-module-at Path Path))

\\ A descriptor named Path, read from File, as the base's from the copy of it the script took.
(define read-module-at
  Path File -> (module-of Path (hd (read-from-string-unprocessed (read-file-as-string File)))))

(define module-of
  Path [shen.module | Fields] ->
    (let Dir (directory Path)
      [Path (str (field-of name Fields [Path])) Dir (map (fn str) (all-fields requires Fields))
       (map (/. S (path-in Dir S)) (filter (fn string?) (all-fields sources Fields)))])
  Path _ -> (error "change-map: ~A holds no shen.module form" Path))

(define field-of
  Field [[Field X | _] | _] _ -> X
  Field [_ | Fields] Default -> (field-of Field Fields Default)
  _ [] [Default] -> Default)

(define all-fields
  _ [] -> []
  Field [[Field | Xs] | Fields] -> (append Xs (all-fields Field Fields))
  Field [_ | Fields] -> (all-fields Field Fields))

(define filter
  _ [] -> []
  F [X | Xs] -> [X | (filter F Xs)] where (F X)
  F [_ | Xs] -> (filter F Xs))

(define module-path [P | _] -> P)
(define module-name [_ N | _] -> N)
(define module-dir [_ _ D | _] -> D)
(define module-requires [_ _ _ R | _] -> R)
(define module-sources [_ _ _ _ S] -> S)

(define by-path
  Path [] -> []
  Path [M | Ms] -> M where (= (module-path M) Path)
  Path [_ | Ms] -> (by-path Path Ms))

\\ What a name means from Dir: a descriptor there, else in lib/; [] for none.
(define resolve
  Modules Dir Name -> (let Here (by-path (path-in Dir (cn Name ".shenmod")) Modules)
                        (if (cons? Here) Here (by-path (cn "lib/" (cn Name ".shenmod")) Modules))))

(define requires-of
  Modules M -> (remove [] (map (/. R (resolve Modules (module-dir M) R)) (module-requires M))))

\\ M and every module it loads first.
(define loads-closure
  Modules Todo Seen -> Seen where (empty? Todo)
  Modules [M | Todo] Seen -> (loads-closure Modules Todo Seen) where (element? M Seen)
  Modules [M | Todo] Seen -> (loads-closure Modules (append (requires-of Modules M) Todo) [M | Seen]))

(define any?
  _ [] -> false
  F [X | Xs] -> (or (F X) (any? F Xs)))

(define every?
  _ [] -> true
  F [X | Xs] -> (and (F X) (every? F Xs)))

(define sources-holding
  Modules File -> (filter (/. M (element? File (module-sources M))) Modules))

\\ Scopes: [Namespace Uses Imports Externals], read from a namespace's header: Uses pairs a prefix with
\\ the namespace it names, Imports a local name with the qualified one; Namespace "" outside any.

(define no-scope
  -> ["" [] [] []])

(define header
  [[D | Args] | Forms] Header -> (header Forms [[D | Args] | Header])
    where (element? D [use import shadow export externals])
  Forms Header -> [(reverse Header) Forms])

(define fold-directives
  [] Scope -> Scope
  [D | Ds] Scope -> (fold-directives Ds (directive Scope D)))

(define directive
  [N Uses Imports Ext] [use Owner] -> [N [[(str Owner) | (str Owner)] | Uses] Imports Ext]
  [N Uses Imports Ext] [use Owner => Alias] -> [N [[(str Alias) | (str Owner)] | Uses] Imports Ext]
  [N Uses Imports Ext] [import Owner | Names] -> [N Uses (append (imported (str Owner) Names) Imports) Ext]
  [N Uses Imports Ext] [shadow | Names] -> [N Uses (append (imported N Names) Imports) Ext]
  [N Uses Imports Ext] [externals Expr] -> [N Uses Imports (append (listed Expr) Ext)]
  Scope _ -> Scope)

(define imported
  _ [] -> []
  Owner [From => To | Names] -> [[(str To) | (make-string "~A.~A" Owner From)] | (imported Owner Names)]
  Owner [Name | Names] -> [[(str Name) | (make-string "~A.~A" Owner Name)] | (imported Owner Names)])

\\ The symbols of a list as the reader gives [a b]: (cons a (cons b [])).
(define listed
  [cons X Rest] -> [(str X) | (listed Rest)] where (symbol? X)
  [cons _ Rest] -> (listed Rest)
  _ -> [])

(define widen
  [N Uses Imports Ext] Symbols -> [N Uses Imports (append Symbols Ext)])

(define qualify
  X [N Uses Imports Ext] -> (qualified-as (str X) X N Uses Imports Ext))

(define qualified-as
  S _ "" _ _ _ -> S
  S _ _ _ _ Ext -> S where (element? S Ext)
  S _ _ _ Imports _ -> (tl (assoc S Imports)) where (cons? (assoc S Imports))
  S X N Uses _ _ -> (through-use S N Uses) where (internal? S X N)
  S _ _ _ _ _ -> S)

(define internal?
  S X N -> (not (or (variable? X) (system? S X) (starts-with? "shen." S) (starts-with? (cn N ".") S))))

(define system?
  S X -> (let Known (dict-get (value *system*) S unknown)
           (if (= Known unknown)
               (let Is (shen.sysfunc? X) (do (shen.dict-> (value *system*) S Is) Is))
               Known)))

(define through-use
  S N Uses -> (let Use (longest-use S Uses 0 "")
                (if (= Use "") (make-string "~A.~A" N S) Use)))

(define longest-use
  _ [] _ Best -> Best
  S [[P | Owner] | Uses] Len Best -> (longest-use S Uses (size P) (make-string "~A.~A" Owner (drop (+ 1 (size P)) S)))
    where (and (> (size P) Len) (starts-with? (cn P ".") S))
  S [_ | Uses] Len Best -> (longest-use S Uses Len Best))

(define size
  S -> (length (explode S)))

(define dict-get
  Dict Key Default -> (trap-error (shen.<-dict Dict Key) (/. E Default)))

(define push
  Dict Key X -> (shen.dict-> Dict Key [X | (dict-get Dict Key [])]))

\\ Entries: [Key Kind Name Form Scope] for each top-level form of a file, in order; Kind and Name ""
\\ for a form that defines nothing, as a namespace's header lines are.

(define entries
  Path -> (trap-error (entries-in (no-scope) (read-from-string-unprocessed (read-file-as-string Path)))
                      (/. E unreadable)))

(define entries-in
  _ [] -> []
  Scope [[shen.x.namespace Name | Forms] | More] ->
    (let Split (header Forms [])
         Inner (fold-directives (hd Split) [(str Name) [] [] []])
      (append (map (/. D (form-entry Inner D)) (hd Split))
              (entries-in Inner (hd (tl Split)))
              (entries-in Scope More)))
  Scope [[with-externals Expr Form] | More] ->
    (append (entries-in (widen Scope (listed Expr)) [Form]) (entries-in Scope More))
  Scope [S | More] -> (entries-in Scope More) where (string? S)
  Scope [Form | More] -> [(entry Scope Form) | (entries-in Scope More)])

(define entry
  Scope [Head Name | Body] -> (let N (qualify (named Name) Scope)
                                [(make-string "~A ~A" Head N) (str Head) N [Head Name | Body] Scope])
    where (and (symbol? Head) (or (element? Head [datatype declare]) (starts-with? "def" (str Head))))
  Scope Form -> (form-entry Scope Form))

(define form-entry
  Scope [Head | Body] -> [(make-string "(~A ...)" Head) "" "" [Head | Body] Scope] where (symbol? Head)
  Scope Form -> ["top-level forms" "" "" Form Scope])

(define named
  [Name | _] -> Name
  Name -> Name)

(define entry-key [K | _] -> K)
(define entry-form [_ _ _ F _] -> F)

\\ Facts: [Calls Writes Reads Mentions Arities] of a definition's body: the qualified heads of its forms
\\ and what fn and function name; "property K" and "global G" for what put, unput and set write and get
\\ and value read; every other symbol; and "HEAD/N" for each head given N arguments.

(define facts
  Form Scope -> (let F (body-facts Form Scope) C (bound-name Form) N (bound-arity Form)
                  (cases (= C "") F
                         (= N none) (add 3 (cn "binds " C) (add 0 C F))
                         true (add 4 (make-string "~A/~A" C N) (add 3 (cn "binds " C) (add 0 C F))))))

(define body-facts
  [Head _ _ Body] Scope -> (map (fn dedupe) (walk Body Scope [[] [] [] [] []])) where (defun? Head)
  [Head _ | Rest] Scope -> [(printers Rest Scope) [] [] [] []] where (and (symbol? Head) (= (str Head) "defstruct"))
  [Head _ | Rules] Scope -> (map (fn dedupe) (walk-list (side-conditions Rules) Scope [[] [] [] [] []]))
    where (and (symbol? Head) (= (str Head) "datatype"))
  [Head | _] _ -> [[] [] [] [] []] where (and (symbol? Head) (= (str Head) "declare"))
  [_ _ | Body] Scope -> (map (fn dedupe) (walk-list (past-signature Body) Scope [[] [] [] [] []]))
  _ _ -> [[] [] [] [] []])

(define defun?
  Head -> (and (symbol? Head) (= (str Head) "defun")))

\\ What a datatype calls: its rules' side conditions, what follows if and let's variable, which the
\\ typechecker runs; its types and the forms its rules type are no calls.
(define side-conditions
  [] -> []
  [If E | Rest] -> [E | (side-conditions Rest)] where (and (symbol? If) (= (str If) "if"))
  [Let _ E | Rest] -> [E | (side-conditions Rest)] where (and (symbol? Let) (= (str Let) "let"))
  [_ | Rest] -> (side-conditions Rest))

\\ What a defstruct calls: the function its (printer F) names, which prints its records; its fields and
\\ their types are no calls.
(define printers
  Rest Scope -> (mapcan (/. X (if (and (cons? X) (symbol? (hd X)) (= (str (hd X)) "printer") (cons? (tl X))
                                       (symbol? (hd (tl X))))
                                  [(qualify (hd (tl X)) Scope)]
                                  []))
                        Rest))

\\ A definition's body past the type in braces after its name, which interface reads: its types are no
\\ calls, though a define may share a type's name, as numbers' fixnum does.
(define past-signature
  [Open | Rest] -> (past-close Rest) where (and (symbol? Open) (= (str Open) "{"))
  Body -> Body)

(define past-close
  [] -> []
  [Close | Rest] -> Rest where (and (symbol? Close) (= (str Close) "}"))
  [_ | Rest] -> (past-close Rest))

\\ The C function a form binds by name, as define-foreign and define-foreign-procedure do; "" for none.
(define bound-name
  [Head _ _ CName | _] -> CName where (and (symbol? Head) (binding-kind? (str Head)) (string? CName))
  _ -> "")

\\ How many arguments define-foreign gives the C function it binds, one for each of its types; none for
\\ define-foreign-procedure, whose C takes the VM and an array, or for a variadic function.
(define bound-arity
  [Head _ _ _ Types | Rest] -> (length Types)
    where (and (symbol? Head) (= (str Head) "define-foreign") (or (cons? Types) (empty? Types))
               (not (any? (/. F (and (cons? F) (symbol? (hd F)) (= (str (hd F)) "varargs"))) Rest)))
  _ -> none)

(define binding-kind?
  Kind -> (element? Kind ["define-foreign" "define-foreign-procedure"]))

(define binding?
  R -> (binding-kind? (rec-kind R)))

\\ The C name a binding gives, kept among its mentions as "binds NAME"; [] or [NAME].
(define rec-binds
  R -> (mapcan (/. M (if (starts-with? "binds " M) [(drop 6 M)] [])) (rec-mentions R)))

(define walk
  [protect _] _ Acc -> Acc
  [with-externals Expr Form] Scope Acc -> (walk Form (widen Scope (listed Expr)) Acc)
  [Head | Args] Scope Acc -> (let Q (qualify Head Scope)
                                (walk-list Args Scope (add 4 (make-string "~A/~A" Q (length Args)) (head-facts Q Args Scope Acc))))
    where (symbol? Head)
  [Head | Args] Scope Acc -> (walk-list Args Scope (walk Head Scope Acc))
  X Scope Acc -> (add 3 (qualify X Scope) Acc) where (and (symbol? X) (not (variable? X)))
  _ _ Acc -> Acc)

(define walk-list
  [] _ Acc -> Acc
  [X | Xs] Scope Acc -> (walk-list Xs Scope (walk X Scope Acc))
  X Scope Acc -> (walk X Scope Acc))

(define head-facts
  "put" [_ K | _] Scope Acc -> (add 0 "put" (add 1 (cn "property " (qualify K Scope)) Acc)) where (symbol? K)
  "unput" [_ K | _] Scope Acc -> (add 0 "unput" (add 1 (cn "property " (qualify K Scope)) Acc)) where (symbol? K)
  "get" [_ K | _] Scope Acc -> (add 0 "get" (add 2 (cn "property " (qualify K Scope)) Acc)) where (symbol? K)
  "set" [K | _] Scope Acc -> (add 0 "set" (add 1 (cn "global " (qualify K Scope)) Acc)) where (symbol? K)
  "value" [K | _] Scope Acc -> (add 0 "value" (add 2 (cn "global " (qualify K Scope)) Acc)) where (symbol? K)
  "fn" [F | _] Scope Acc -> (add 0 (qualify F Scope) Acc) where (symbol? F)
  "function" [F | _] Scope Acc -> (add 0 (qualify F Scope) Acc) where (symbol? F)
  Q _ _ Acc -> (add 0 Q Acc))

(define add
  0 X [A B C D E] -> [[X | A] B C D E]
  1 X [A B C D E] -> [A [X | B] C D E]
  2 X [A B C D E] -> [A B [X | C] D E]
  3 X [A B C D E] -> [A B C [X | D] E]
  4 X [A B C D E] -> [A B C D [X | E]])

\\ Records: [Key Kind Name File Area Facts Interface], one a top-level form, Area the module shown, or the
\\ file's directory outside modules.

(define records
  File Area unreadable -> []
  File Area Entries -> (c-records File Area Entries) where (c-file? File)
  File Area Entries -> (merge-top (map (/. E (let Kind (hd (tl E))
                                               (cases (not (= Kind ""))
                                                        [(hd E) Kind (hd (tl (tl E))) File Area (facts (entry-form E) (last-of E))
                                                         (interface Kind (entry-form E))]
                                                      (header-line? (entry-form E))
                                                        [(hd E) Kind "" File Area [[] [] [] (header-names (entry-form E)) []] []]
                                                      true
                                                        [(hd E) Kind (make-string "~A in ~A" (hd E) File) File Area
                                                         (top-facts (entry-form E) (last-of E)) []])))
                                       Entries)
                                  []))

\\ What a top-level form outside definitions does, its head included: (load ...), a test's check, a set.
(define top-facts
  Form Scope -> (map (fn dedupe) (walk Form Scope [[] [] [] [] []])))

\\ The top-level forms of a file with one head as one record, at the first, with all their facts: a
\\ report describes a group by its key.
(define merge-top
  [] _ -> []
  [R | Rs] Seen -> (merge-top Rs Seen) where (and (top? R) (element? (rec-key R) Seen))
  [R | Rs] Seen -> [(merged R (filter (/. X (and (top? X) (= (rec-key X) (rec-key R)))) Rs)) | (merge-top Rs [(rec-key R) | Seen])]
    where (top? R)
  [R | Rs] Seen -> [R | (merge-top Rs Seen)])

(define merged
  R [] -> R
  [K Kind N F A Facts I] Others -> [K Kind N F A (merge-facts Facts (map (fn rec-facts) Others)) I])

(define merge-facts
  Facts [] -> Facts
  [A B C D E] [[A2 B2 C2 D2 E2] | More] -> (merge-facts [(union A A2) (union B B2) (union C C2) (union D D2) (union E E2)] More))

(define rec-facts [_ _ _ _ _ F _] -> F)

\\ A group of top-level forms outside definitions, which has facts but defines nothing.
(define top?
  R -> (and (= (rec-kind R) "") (not (= (rec-name R) ""))))

\\ What does something: a definition, or a group of top-level forms.
(define actor?
  R -> (or (not (= (rec-kind R) "")) (top? R)))

\\ C: functions from the facts tools/check-roots.shen writes, (Path Name Static Arity Signature Calls
\\ Tokens Text Arms Refs Data) each, as entries [Key "function" Name Tokens [c-text Text Fact]] and then
\\ records. A static function's name is Path#Name, as its callers' facts write it, where the facts call
\\ it static, which a header's are not, as every file that includes it calls them by name; its tokens,
\\ past comments, are what is compared, and its text what is shown. A function it names other than in a
\\ call, as a callback, counts as one it calls; a field of the VM it reaches through vm, "field vm->F",
\\ and a variable declared outside functions, "global G", are data it writes or reads, as a Shen global
\\ is.

(define c-file?
  P -> (or (ends-with? ".c" P) (ends-with? ".h" P)))

\\ Shen this reads where it changes: under lib/, example-apps/, tools/, src/ and tests/, and the port's
\\ KLambda in src/port/.
(define shen-file?
  P -> (or (and (ends-with? ".shen" P) (any? (/. A (starts-with? A P)) ["lib/" "example-apps/" "tools/" "src/" "tests/"]))
           (and (ends-with? ".kl" P) (starts-with? "src/port/" P))))

\\ The facts in File, by path: [[Path Fact ...] ...]; none where C was not read.
\\ The lines of a facts file, read once for the facts, the primitives and the includes; none where C was
\\ not read.
(define c-lines
  File -> (trap-error (read-from-string-unprocessed (read-file-as-string File)) (/. E none)))

(define c-facts
  none -> none
  Lines -> (by-path-of Lines []))

(define by-path-of
  [] Groups -> Groups
  [[P | F] | Fs] Groups -> (by-path-of Fs (add-fact P [P | F] Groups)) where (string? P)
  [_ | Fs] Groups -> (by-path-of Fs Groups))

\\ The primitives, [Label Name] pairs from the facts' last line; [] where C was not read.
(define c-primitives
  none -> []
  Lines -> (mapcan (/. L (if (and (cons? L) (symbol? (hd L)) (= (str (hd L)) "primitives") (cons? (tl L))) (hd (tl L)) []))
                   Lines))

\\ A dict from each pair's first to its second, a later pair winning; by-second the other way round.
(define by-first
  Pairs -> (let D (shen.dict 512) _ (map (/. P (shen.dict-> D (hd P) (hd (tl P)))) Pairs) D))

(define by-second
  Pairs -> (by-first (map (/. P [(hd (tl P)) (hd P)]) Pairs)))

\\ The primitives' arms in the head's C, by what they call: a callee to [Label | Function] pairs.
(define arm-callers
  none -> (shen.dict 1)
  Facts -> (let Callers (shen.dict 4096)
                _ (map (/. G (map (/. F (map (/. A (map (/. C (map (/. L (push Callers (hd C) [L | (nth 2 F)])) (hd A)))
                                                        (nth 3 A)))
                                             (nth 9 F)))
                                  (tl G)))
                       Facts)
             Callers))

(define add-fact
  P F [] -> [[P F]]
  P F [[P | Fs] | Groups] -> [[P F | Fs] | Groups]
  P F [G | Groups] -> [G | (add-fact P F Groups)])

(define c-entries
  _ none -> unreadable
  P Facts -> (map (c-entry P) (let G (assoc P Facts) (if (empty? G) [] (reverse (tl G))))))

(define c-entry
  P [Path Name Static Arity Sig Calls Tokens Text Arms Refs Data] ->
    [(make-string "function ~A" Name) "function"
     (if (= Static true) (make-string "~A#~A" P Name) Name)
     Tokens [c-text Text [Path Name Static Arity Sig Calls Tokens Text Arms Refs Data]]])

\\ The files each file read includes, from the facts' lines (includes Path (File ...)): "FROM|TO" in a
\\ dict, both ways, for c-reach.
(define c-includes
  Files -> (let Links (shen.dict 256)
                Lines (mapcan (/. F (if (= F none) [] F)) Files)
                _ (map (/. L (if (and (cons? L) (symbol? (hd L)) (= (str (hd L)) "includes"))
                                 (map (/. I (do (shen.dict-> Links (make-string "~A|~A" (hd (tl L)) I) true)
                                                (shen.dict-> Links (make-string "~A|~A" I (hd (tl L))) true)))
                                      (hd (tl (tl L))))
                                 skip))
                       Lines)
             (set *includes* Links)))

(define c-records
  File Area Entries -> (map (c-record File Area) Entries))

(define c-record
  File Area [Key Kind Name _ [_ _ [_ _ _ Arity Sig Calls _ _ _ Refs Data]]] ->
    [Key Kind Name File Area
     [(dedupe (append (map (fn hd) Calls) Refs)) (accesses "w" Data) (accesses "r" Data) []
      (map (/. C (make-string "~A/~A" (hd C) (hd (tl C)))) Calls)]
     [Arity Sig]])

(define accesses
  A Data -> (mapcan (/. D (if (= (hd D) A) (tl D) [])) Data))

\\ What a function's text is, or a definition's form.
(define entry-body
  [_ "function" _ _ [c-text _ Fact]] -> Fact
  E -> (entry-form E))

\\ A C name without its file.
(define c-local
  Name -> (let Parts (split-on "#" Name) (if (= (tl Parts) []) Name (last-of Parts))))

\\ Interfaces: [Arity Signature] of a define, the number of patterns its first clause has before -> or
\\ <- ("" if none shows) and the type between { and } after its name ("" for none); ["" Type] of a
\\ declare; [] of anything else.
(define interface
  Kind [_ _ | Rest] -> (let Split (signature-split Rest)
                         [(pattern-count (tl Split) 0) (hd Split)])
    where (element? Kind ["define" "define-checked"])
  "declare" [_ _ Type | _] -> ["" (shown-form Type)]
  "defun" [_ _ Params | _] -> [(length Params) ""] where (or (cons? Params) (empty? Params))
  _ _ -> [])

(define signature-split
  [X | Rest] -> (signature-until Rest []) where (= (str X) "{")
  Rest -> ["" | Rest])

(define signature-until
  [] Sig -> ["" | []]
  [X | Rest] Sig -> [(join " " (map (fn shown-form) (reverse Sig))) | Rest] where (= (str X) "}")
  [X | Rest] Sig -> (signature-until Rest [X | Sig]))

(define pattern-count
  [] _ -> ""
  [X | _] N -> N where (element? (str X) ["->" "<-"])
  [_ | Xs] N -> (pattern-count Xs (+ N 1)))

\\ A form as source writes it: [a b | c] for the reader's (cons a (cons b c)).
(define shown-form
  [cons X Tail] -> (make-string "[~A]" (shown-cons [cons X Tail]))
  [] -> "[]"
  [X | Xs] -> (make-string "(~A)" (join " " (map (fn shown-form) [X | Xs])))
  X -> (make-string "~S" X) where (string? X)
  X -> (str X))

(define shown-cons
  [cons X []] -> (shown-form X)
  [cons X [cons Y Tail]] -> (make-string "~A ~A" (shown-form X) (shown-cons [cons Y Tail]))
  [cons X Tail] -> (make-string "~A | ~A" (shown-form X) (shown-form Tail)))

(define rec-key [K | _] -> K)

\\ The symbols a header line of a namespace names, kept in its record's mentions.
(define header-symbols
  [] -> []
  R -> (rec-mentions R))
(define rec-kind [_ K | _] -> K)

(define header-line?
  [D | _] -> (element? D [use import shadow export externals])
  _ -> false)

\\ A header line's names as written: externals' list, and the rest's symbols.
(define header-names
  [externals Expr] -> (listed Expr)
  [_ | Args] -> (map (fn str) (filter (fn symbol?) Args)))
(define rec-name [_ _ N | _] -> N)
(define rec-file [_ _ _ F | _] -> F)
(define rec-area [_ _ _ _ A _ _] -> A)
(define rec-calls [_ _ _ _ _ [C _ _ _ _] _] -> C)
(define rec-writes [_ _ _ _ _ [_ W _ _ _] _] -> W)
(define rec-reads [_ _ _ _ _ [_ _ R _ _] _] -> R)
(define rec-mentions [_ _ _ _ _ [_ _ _ M _] _] -> M)
(define rec-arities [_ _ _ _ _ [_ _ _ _ A] _] -> A)
\\ A record's interface, [] for none, as a definition the change adds or removes has no record at one side
\\ and may yet be called at both, as one moved from a file the map does not read.
(define rec-iface
  [_ _ _ _ _ _ I] -> I
  _ -> [])

\\ An index of a revision's records: [Defined Structs Writers Callers Readers Raw Named Reach], dicts from a name to
\\ the records defining it, a defstruct's name to true, "property K" or "global G" to the records
\\ writing it, a name to the records calling it, "property K" or "global G" to the records reading it,
\\ and a qualified head, defined or not, to the records whose forms it heads.
(define index
  Records Reach -> (let Defined (shen.dict 16384)
                  Structs (shen.dict 1024)
                  Writers (shen.dict 4096)
                  Callers (shen.dict 16384)
                  Readers (shen.dict 4096)
                  Raw (shen.dict 16384)
                  Named (shen.dict 1024)
                  Defs (filter (/. R (not (= (rec-kind R) ""))) Records)
                  Actors (filter (fn actor?) Records)
                  _ (map (/. R (push Defined (rec-name R) R)) Defs)
                  _ (map (/. R (shen.dict-> Structs (rec-name R) true)) (filter (/. R (= (rec-kind R) "defstruct")) Defs))
                  _ (map (/. R (map (/. W (push Writers W R)) (rec-writes R))) Actors)
                  _ (map (/. R (map (/. M (if (has? (value *primitive-names*) M) (push Named M R) skip)) (rec-mentions R)))
                         Actors)
                  Ix [Defined Structs Writers Callers Readers Raw Named Reach]
                  _ (map (/. R (map (/. C (push Callers C R)) (calls-of Ix R))) Actors)
                  _ (map (/. R (map (/. Q (push Raw Q R)) (rec-calls R))) Actors)
                  _ (map (/. R (map (/. D (push Readers D R)) (reads-of Ix R))) Actors)
               Ix))

(define ix-defined [D | _] -> D)
(define ix-writers [_ _ W | _] -> W)
(define ix-callers [_ _ _ C | _] -> C)
(define ix-readers [_ _ _ _ R | _] -> R)
(define ix-raw [_ _ _ _ _ Q | _] -> Q)
(define ix-named [_ _ _ _ _ _ N _] -> N)
(define ix-reach [_ _ _ _ _ _ _ R] -> R)

\\ The definitions a record calls, by name: heads and fn names that a definition has, defstructs' made
\\ names as the defstruct, and the names of defines it passes, but not a property or global it uses.
(define calls-of
  Ix R -> (let From (rec-area R)
            (remove (rec-name R)
                    (dedupe (append (mapcan (/. Q (callee Ix From Q)) (rec-calls R))
                                    (bound-c Ix R)
                                    (filter (/. M (passed? Ix From M)) (rec-mentions R)))))))

\\ What a binding names that the C read defines: a function another file exports, in any area.
(define bound-c
  Ix R -> (filter (/. C (any? (/. D (= (rec-kind D) "function")) (dict-get (ix-defined Ix) C []))) (rec-binds R)))

\\ Whether R's calls may reach D's definition: through the areas, or as a binding to C.
(define calls-into?
  Ix R D -> (or (may-call? Ix (rec-area R) (rec-area D)) (and (binding? R) (= (rec-kind D) "function"))))

\\ The bindings that reach a C function: those naming it, and those naming a function of its file that
\\ calls it, directly or through others there.
(define bindings-of
  Ix Rec -> (let Seen (shen.dict 1024)
                 Up (callers-within Ix (rec-file Rec) [(rec-name Rec)] Seen [])
              (dedupe-by-name (filter (fn binding?) (mapcan (/. N (dict-get (ix-callers Ix) N [])) Up)) [])))

(define callers-within
  _ _ [] _ Acc -> Acc
  Ix File [N | Ns] Seen Acc -> (callers-within Ix File Ns Seen Acc) where (has? Seen N)
  Ix File [N | Ns] Seen Acc ->
    (do (shen.dict-> Seen N true)
        (callers-within Ix File
                        (append (map (fn rec-name) (filter (/. R (and (= (rec-kind R) "function") (= (rec-file R) File)))
                                                           (dict-get (ix-callers Ix) N [])))
                                Ns)
                        Seen [N | Acc])))

(define callee
  Ix From Q -> [Q] where (any? (/. D (may-call? Ix From (rec-area D))) (dict-get (ix-defined Ix) Q []))
  Ix From Q -> (let Base (if (ends-with? "?" Q) (reverse-string (tlstr (reverse-string Q))) Q)
                    Owner (before-last-dot Base)
                 (cases (struct-in? Ix From Base) [Base]
                        (struct-in? Ix From Owner) [Owner]
                        true [])))

(define struct-in?
  Ix From N -> (any? (/. D (and (= (rec-kind D) "defstruct") (may-call? Ix From (rec-area D))))
                     (dict-get (ix-defined Ix) N [])))

\\ Which areas a call may resolve into: a module's, the modules it loads and the image's Shen code in
\\ src/; another area's, itself and that, and a test's outside modules every area of Shen too, as the
\\ script that runs it says what it loads, which may be a file of lib/ before it had a descriptor; a C
\\ file's as c-reach says, by a revision's own descriptors: pairs "FROM|TO" in a dict, which its index
\\ keeps.
(define reach
  Modules Areas -> (let Reach (shen.dict 16384)
                        Src (filter (/. A (and (starts-with? "src/" A) (not (c-file? A)))) Areas)
                        Shown (map (fn shown) Modules)
                        _ (map (/. A (map (/. B (shen.dict-> Reach (make-string "~A|~A" A B) true))
                                          (append [A] (if (c-file? A) [] Src) (reached-areas Modules A) (c-reach A Areas)
                                                  (if (and (starts-with? "tests" A) (not (c-file? A)) (not (element? A Shown)))
                                                      (filter (/. B (not (c-file? B))) Areas)
                                                      []))))
                               Areas)
                     Reach))

\\ The runtime's C files link together, with include/shen.h; other C links alone, with include/shen.h,
\\ the runtime's ffi.c, whose table of the C API its calls go through, and the files it includes or
\\ that include it.
(define c-reach
  A Areas -> (filter (/. B (or (starts-with? "src/runtime/" B) (= B "include/shen.h"))) Areas)
    where (starts-with? "src/runtime/" A)
  A Areas -> (append ["include/shen.h" "src/runtime/ffi.c"]
                     (filter (/. B (has? (value *includes*) (make-string "~A|~A" A B))) Areas))
    where (c-file? A)
  _ _ -> [])

(define reached-areas
  Modules A -> (let Ms (filter (/. M (= (shown M) A)) Modules)
                 (if (empty? Ms) [] (map (fn shown) (loads-closure Modules [(hd Ms)] [])))))

(define may-call?
  Ix From To -> (has? (ix-reach Ix) (make-string "~A|~A" From To)))

(define passed?
  Ix From M -> (and (any? (/. R (and (= (rec-kind R) "define") (may-call? Ix From (rec-area R))))
                          (dict-get (ix-defined Ix) M []))
               (not (has? (ix-writers Ix) (cn "property " M)))
               (not (has? (ix-writers Ix) (cn "global " M)))))

(define has?
  Dict Key -> (not (= (dict-get Dict Key absent) absent)))

(define before-last-dot
  S -> (let Parts (split-on "." S)
         (if (= (tl Parts) []) "" (join "." (reverse (tl (reverse Parts)))))))

\\ What a record reads: what get and value name, and a qualified property's name it mentions, where
\\ some record writes that property; less what it writes itself.
(define reads-of
  Ix R -> (difference (dedupe (append (rec-reads R)
                                      (mapcan (/. M (let K (cn "property " M)
                                                      (if (and (element? "." (explode M)) (has? (ix-writers Ix) K)) [K] [])))
                                              (rec-mentions R))))
                      (rec-writes R)))

\\ Comparing: [Key Form] pairs gathered by key, a key's forms in order.

(define by-key
  [] Keys -> (reverse Keys)
  [[K F] | Ds] Keys -> (by-key Ds (add-form K F Keys)))

(define add-form
  K F [] -> [[K [F]]]
  K F [[K Fs] | Keys] -> [[K (append Fs [F])] | Keys]
  K F [Key | Keys] -> [Key | (add-form K F Keys)])

\\ [Added Removed Changed], each a list of keys, of two files' entries.
(define compare
  OldEntries NewEntries ->
    (let O (by-key (map (/. E [(entry-key E) (entry-form E)]) OldEntries) [])
         N (by-key (map (/. E [(entry-key E) (entry-form E)]) NewEntries) [])
      [(keys-without N O) (keys-without O N)
       (mapcan (/. Entry (let Before (assoc (hd Entry) O)
                           (if (and (cons? Before) (not (= (tl Before) (tl Entry)))) [(hd Entry)] [])))
               N)]))

(define keys-without
  Xs Ys -> (mapcan (/. Entry (if (empty? (assoc (hd Entry) Ys)) [(hd Entry)] [])) Xs))

\\ Test targets: [Target Modules Unknown?], Modules every module the target loads.

(define targets
  Modules Loads -> (map (/. T (target Modules T (filter (/. L (= (hd L) T)) Loads)))
                        (dedupe (map (fn hd) Loads))))

(define dedupe
  [] -> []
  [X | Xs] -> [X | (dedupe (remove X Xs))])

(define target
  Modules T Lines -> (let Whats (map (/. L (hd (tl L))) Lines)
                       [T (loads-closure Modules (mapcan (/. W (named-modules Modules W)) Whats) [])
                        (element? "$" Whats)]))

(define named-modules
  _ "$" -> []
  Modules What -> (sources-holding Modules (drop 1 What)) where (starts-with? "@" What)
  Modules What -> (let M (by-path What Modules) (if (cons? M) [M] [])) where (ends-with? ".shenmod" What)
  Modules What -> (let M (resolve Modules "lib" What) (if (cons? M) [M] [])))

\\ Showing

\\ A module of lib/ by its name; another by its path without .shenmod, or by its directory alone where
\\ the file is named after it.
(define shown
  M -> (module-name M) where (starts-with? "lib/" (module-path M))
  M -> (let Parts (split-on "/" (module-path M))
            Stem (reverse-string (drop 8 (reverse-string (last-of Parts))))
            Dirs (reverse (tl (reverse Parts)))
         (if (and (cons? Dirs) (= Stem (last-of Dirs))) (join "/" Dirs) (join "/" (append Dirs [Stem])))))

(define last-of
  [X] -> X
  [_ | Xs] -> (last-of Xs))

(define words
  [] -> "none"
  Xs -> (join " " Xs))

\\ Reporting a change

(define brief
  [] -> "none"
  Xs -> (join ", " Xs) where (<= (length Xs) 8)
  Xs -> (make-string "~A and ~A more" (join ", " (take 8 Xs)) (- (length Xs) 8)))

(define take
  0 _ -> []
  _ [] -> []
  N [X | Xs] -> [X | (take (- N 1) Xs)])

\\ Who calls a name: the records, or a count and the areas they are in.
\\ Reports are data: [obj [Key Value] ...] for an object, a list for an array, a string, a number or a
\\ boolean. show-report writes one as text, and json as JSON, for the page tools/change-map.html.

(define field
  [obj | Pairs] Key -> (let P (assoc Key Pairs) (if (empty? P) [] (hd (tl P)))))

(define named-obj
  L R -> [obj ["name" (rec-name R)] ["local" (L (rec-name R))] ["area" (rec-area R)] ["group" (group-of R)]])

(define named-objs
  L Records -> (map (named-obj L) (dedupe-by-name Records [])))

(define dedupe-by-name
  [] _ -> []
  [R | Rs] Seen -> (dedupe-by-name Rs Seen) where (element? (rec-name R) Seen)
  [R | Rs] Seen -> [R | (dedupe-by-name Rs [(rec-name R) | Seen])])

\\ Who calls a name: the names, or a count and the areas they are in.
(define callers-text
  Objs -> (brief (dedupe (map (/. O (field O "local")) Objs))) where (<= (length Objs) 8)
  Objs -> (let Groups (map (/. O (field O "group")) Objs)
               Areas (dedupe Groups)
            (if (= (tl Areas) [])
                (make-string "~A definitions, all in ~A" (length Objs) (hd Areas))
                (make-string "~A definitions in ~A areas: ~A" (length Objs) (length Areas)
                             (brief (map (/. A (make-string "~A (~A)" (hd A) (tl A)))
                                         (by-count (map (/. A [A | (length (filter (/. G (= G A)) Groups))]) Areas))))))))

\\ An area, with every test module counted as tests.
(define group-of
  R -> (if (starts-with? "tests" (rec-area R)) "tests" (rec-area R)))

\\ [Area | Count] pairs, the most first, tests last.
(define by-count
  Pairs -> (append (sort-count (filter (/. P (not (= (hd P) "tests"))) Pairs) [])
                   (filter (/. P (= (hd P) "tests")) Pairs)))

(define sort-count
  [] Sorted -> Sorted
  [P | Ps] Sorted -> (sort-count Ps (insert-count P Sorted)))

(define insert-count
  P [] -> [P]
  P [Q | Qs] -> [P Q | Qs] where (> (tl P) (tl Q))
  P [Q | Qs] -> [Q | (insert-count P Qs)])

(define line
  Label [] -> skip
  Label Xs -> (output "        ~A ~A~%" Label (brief Xs)))

\\ A name without the namespace NS, where it is in it.
(define local
  "" -> (/. Name Name)
  NS -> (/. Name (if (starts-with? (cn NS ".") Name) (drop (+ 1 (size NS)) Name) Name)))

(define namespace-of
  Name -> (let Parts (split-on "." Name) (if (= (tl Parts) []) "" (join "." (reverse (tl (reverse Parts)))))))

\\ A definition added, removed or changed: what it calls, writes and reads, gained and lost, and who
\\ calls it; for a removed one, who still does.
(define describe-definition
  Key HeadIx BaseIx New Old NewForms OldForms ->
    (let Status (cases (empty? Old) "added" (empty? New) "removed" true "changed")
         Rec (if (empty? New) Old New)
         Kind (rec-kind Rec)
         Def? (not (element? Kind ["" "declare" "datatype"]))
         NS (if (element? Kind ["" "function"]) "" (namespace-of (rec-name Rec)))
         L (if (= Kind "function") (fn c-local) (local NS))
         Base [["status" Status] ["kind" Kind] ["key" Key] ["name" (rec-name Rec)] ["local" (L (rec-name Rec))]
               ["shown" (if (= Kind "") Key (make-string "~A ~A" Kind (L (rec-name Rec))))]
               ["area" (rec-area Rec)] ["file" (rec-file Rec)]]
         Header (if (and (= Status "changed") (element? Key ["(externals ...)" "(use ...)" "(import ...)" "(shadow ...)" "(export ...)"]))
                    [["gained" (difference (header-symbols New) (header-symbols Old))]
                     ["lost" (difference (header-symbols Old) (header-symbols New))]]
                    [])
         Callers (filter (/. R (not (= (rec-key R) Key))) (dict-get (ix-callers HeadIx) (rec-name Rec) []))
         Interface (interface-pairs New Old Callers L)
         Facts (cases (and (not Def?) (not (top? Rec))) []
                      (= Status "removed")
                        (let Left (filter (/. R (not (= (rec-key R) Key))) (dict-get (ix-raw HeadIx) (rec-name Rec) []))
                          (if (and (cons? Left) (not (has? (ix-defined HeadIx) (rec-name Rec))))
                              [["still" (named-objs L Left)]]
                              []))
                      true (fact-pairs L HeadIx BaseIx New Old Rec Callers))
         Body (if (= Status "changed") (body-pairs Kind NewForms OldForms) [])
         Prims (if (= Kind "function") (primitive-pairs Status HeadIx Rec NewForms OldForms) [])
         Bound (if (= Kind "function") (bound-pairs (if (= Status "removed") BaseIx HeadIx) Rec) [])
         Binds (if (and (binding? Rec) (not (= Status "removed"))) (binds-pairs HeadIx BaseIx New Old) [])
         Effects (if (and Def? (not (= Status "removed"))) (effect-pairs Status (rec-name Rec)) [])
      [obj | (append Base Header Interface Body Prims Bound Binds Effects Facts)]))

\\ Effects: what a definition may do, through what it calls. Each starts at the definitions that do it
\\ themselves and spreads to their callers: a C function's by its calls, not the callbacks it names, and
\\ a Shen definition's by its calls and the functions it passes. They are: collect, where a C function
\\ reaches vm_collect, as check-roots finds it; call error, Shen's error or simple-error, or the C that
\\ raises, sj_raise_value and sj_raise_text_value, which each make the exception, though not what a
\\ primitive raises in C, which near every definition may; do I/O, through the kernel's streams and
\\ files; write state, a global or a property; and call C, through a binding. For each side, [Effect
\\ Dict] for each, the dict from what may do it to the next on its way, "" for what does it itself.
(define effects
  Ix Records -> (map (/. E [(hd E) (spread-effect Ix (hd (tl E)))]) (effect-starts Ix Records)))

(define effect-starts
  Ix Records -> (let Shen (filter (/. R (and (not (= (rec-kind R) "")) (not (c-file? (rec-file R))))) Records)
                     Calling (/. Names (map (fn rec-name) (filter (/. R (any? (/. N (element? N Names)) (rec-calls R))) Shen)))
                  [["collect" (c-named Ix "vm_collect")]
                   ["call error" (append (c-named Ix "sj_raise_value") (c-named Ix "sj_raise_text_value") (Calling ["error" "simple-error"]))]
                   ["do I/O" (Calling ["open" "close" "read-byte" "write-byte" "pr" "print" "output" "nl" "read-file"
                                       "read-file-as-string" "read-file-as-bytelist" "read-file-as-charlist"
                                       "write-to-file" "read" "lineread" "input" "input+" "y-or-n?"
                                       "shen-jit.read-file" "shen-jit.write-bytes"])]
                   ["write state" (map (fn rec-name) (filter (/. R (cons? (rec-writes R))) Shen))]
                   ["call C" (map (fn rec-name) (filter (fn binding?) Shen))]]))

\\ [Effect Head Base] for each effect, its two sides' dicts.
(define zip-effects
  [] [] -> []
  [[E H] | Hs] [[E B] | Bs] -> [[E H B] | (zip-effects Hs Bs)])

(define c-named
  Ix N -> (map (fn rec-name) (filter (/. R (c-file? (rec-file R))) (dict-get (ix-defined Ix) N []))))

(define spread-effect
  Ix Start -> (let Seen (shen.dict 4096) _ (map (/. N (shen.dict-> Seen N "")) Start) (spread Ix Seen Start)))

\\ Breadth first, so that each way is a shortest one.
(define spread
  _ Seen [] -> Seen
  Ix Seen Frontier -> (spread Ix Seen (mapcan (/. N (reached Ix Seen N)) Frontier)))

(define reached
  Ix Seen N -> (mapcan (/. R (let C (rec-name R)
                               (if (or (has? Seen C) (= (rec-kind R) "") (and (c-file? (rec-file R)) (not (calls-directly? R N))))
                                   []
                                   (do (shen.dict-> Seen C N) [C]))))
                       (dict-get (ix-callers Ix) N [])))

\\ Whether a C function calls a name, as its calls with their argument counts say: a function it names
\\ otherwise, as a callback it hands on, it does not call there.
(define calls-directly?
  R N -> (any? (/. A (starts-with? (cn N "/") A)) (rec-arities R)))

\\ The definitions an effect's dict names on one's way to where the effect starts, after it.
(define way
  Dict N -> (let Next (dict-get Dict N "") (if (= Next "") [] [Next | (way Dict Next)])))

\\ What a changed definition now may do, where it did not, and no longer may, each with its way there;
\\ for an added one, what it may do.
(define effect-pairs
  "added" N -> (let Has (mapcan (/. E (if (has? (nth 2 E) N) [(hd E)] [])) (value *effects*))
                 (if (empty? Has) [] [["effects" [obj ["may" Has]]]]))
  _ N -> (let Gained (mapcan (/. E (if (and (has? (nth 2 E) N) (not (has? (nth 3 E) N)))
                                       [[obj ["effect" (hd E)] ["through" (map (fn c-local) (way (nth 2 E) N))]]] []))
                             (value *effects*))
              Lost (mapcan (/. E (if (and (has? (nth 3 E) N) (not (has? (nth 2 E) N)))
                                     [[obj ["effect" (hd E)] ["through" (map (fn c-local) (way (nth 3 E) N))]]] []))
                           (value *effects*))
           (if (and (empty? Gained) (empty? Lost)) [] [["effects" [obj ["gained" Gained] ["lost" Lost]]]])))

\\ The definitions the change leaves alone whose effects change, each through the first definition on its
\\ way that the change does touch, which caused it: for each effect, cause and direction, the cause, its
\\ way and those definitions. A definition the change removes is not one that stops doing anything.
(define effect-groups
  Changing HeadIx BaseIx ->
    (mapcan (/. E (append (effect-group (hd E) "now" (nth 2 E) (nth 3 E) Changing (ix-defined BaseIx))
                          (effect-group (hd E) "no longer" (nth 3 E) (nth 2 E) Changing (ix-defined HeadIx))))
            (value *effects*)))

(define effect-group
  Effect Change Has Hadnt Changing Both ->
    (let Left (filter (/. N (and (not (has? Hadnt N)) (has? Both N) (not (element? N Changing)))) (shen.dict-keys Has))
         Caused (map (/. N [(cause-of Changing (way Has N)) N]) Left)
         Causes (dedupe (mapcan (/. C (if (= (hd C) none) [] [(hd C)])) Caused))
      (map (/. C [obj ["effect" Effect] ["change" Change] ["cause" (c-local C)] ["name" C]
                      ["through" (map (fn c-local) (way Has C))]
                      ["definitions" (map (/. X (c-local (hd (tl X)))) (filter (/. X (= (hd X) C)) Caused))]
                      ["names" (map (/. X (hd (tl X))) (filter (/. X (= (hd X) C)) Caused))]])
           Causes)))

(define cause-of
  _ [] -> none
  Changing [N | Ns] -> N where (element? N Changing)
  Changing [_ | Ns] -> (cause-of Changing Ns))

\\ For a binding, the C function it names where that takes another number of arguments than it gives,
\\ and the name it gives where it bound C read here before and now names none.
(define binds-pairs
  Ix BaseIx R Old -> (let Was (if (empty? Old) [] (bound-c BaseIx Old))
                          Gone (if (and (cons? Was) (empty? (bound-c Ix R)))
                                   [["unbound" [obj ["name" (hd (append (rec-binds R) [""]))] ["was" (hd Was)]]]]
                                   [])
                       (append (wrong-arity Ix R) Gone)))

(define wrong-arity
  Ix R -> (let Wrong (mapcan (/. C (let Given (call-counts C R)
                                         Takes (mapcan (/. D (let A (hd (rec-iface D)) (if (number? A) [A] [])))
                                                       (filter (/. D (= (rec-kind D) "function")) (dict-get (ix-defined Ix) C [])))
                                     (if (or (empty? Given) (empty? Takes) (element? (hd Given) Takes))
                                         []
                                         [[obj ["name" C] ["given" (hd Given)] ["takes" (hd Takes)]]])))
                             (bound-c Ix R))
            (if (empty? Wrong) [] [["binds" Wrong]])))

\\ For a C function, the bindings that reach it and the Shen that calls those.
(define bound-pairs
  Ix Rec -> (let Bound (bindings-of Ix Rec)
                 Callers (filter (/. R (not (or (c-file? (rec-file R)) (binding? R))))
                                 (mapcan (/. B (dict-get (ix-callers Ix) (rec-name B) [])) Bound))
              (if (empty? Bound)
                  []
                  [["bindings" (named-objs (local "") Bound)] ["shen" (named-objs (local "") Callers)]])))

\\ Primitives: for a C function with arms of a switch on primitives, each primitive whose arm the change
\\ adds, removes or changes, with the Shen definitions that call it; for a changed one, the primitives
\\ whose arms call it.
(define primitive-pairs
  Status HeadIx Rec NewForms OldForms ->
    (let New (if (empty? NewForms) [] (nth 9 (hd NewForms)))
         Old (if (empty? OldForms) [] (nth 9 (hd OldForms)))
         Labels (dedupe (append (mapcan (fn hd) New) (mapcan (fn hd) Old)))
         Changes (mapcan (/. L (let A (arm-tokens L New) B (arm-tokens L Old)
                                 (cases (= A B) []
                                        (= B none) [[L "added"]]
                                        (= A none) [[L "removed"]]
                                        true [[L "changed"]])))
                         Labels)
         Through (if (= Status "changed")
                     (dedupe (map (/. P (primitive-name (hd P))) (dict-get (value *arm-callers*) (rec-name Rec) [])))
                     [])
      (append (if (empty? Changes) [] [["primitives" (map (/. C (primitive-obj HeadIx (hd C) (hd (tl C)))) Changes)]])
              (if (empty? Through) [] [["through" Through]]))))

\\ The tokens of every arm a label has in a function, as arithmetic's two switches, for fixnums and
\\ floats, each have P_ADD; none where it has none.
(define arm-tokens
  L Arms -> (let Tokens (mapcan (/. A (if (element? L (hd A)) [(hd (tl A))] [])) Arms)
              (if (empty? Tokens) none Tokens)))

(define primitive-name
  L -> (dict-get (value *primitives*) L L))

\\ A primitive whose arm changed, with the Shen that calls it and the Shen that names it only as data,
\\ as the lowerer's templates of instructions and the port's registrations do. One removed is gone where
\\ the head's table no longer names it and no Shen defines it, and is still used where either is left.
(define primitive-obj
  HeadIx L Change -> (let Name (primitive-name L)
                          Shen (/. Rs (filter (/. R (not (c-file? (rec-file R)))) Rs))
                          Callers (Shen (dict-get (ix-raw HeadIx) Name []))
                          Calling (map (fn rec-name) Callers)
                          Namers (filter (/. R (not (element? (rec-name R) Calling))) (Shen (dict-get (ix-named HeadIx) Name [])))
                          Objs (named-objs (local "") Callers)
                          Named (named-objs (local "") Namers)
                          Gone (and (= Change "removed") (not (has? (value *live-primitives*) Name))
                                    (not (has? (ix-defined HeadIx) Name)))
                       [obj ["name" Name] ["label" L] ["change" Change] ["count" (length Objs)]
                            ["named-count" (length Named)] ["callers-text" (callers-text Objs)]
                            ["named-text" (callers-text Named)]
                            ["gone" Gone] ["used" (and Gone (or (cons? Objs) (cons? Named)))]
                            ["summary" (primitive-summary Gone Objs Named)]
                            ["callers" (take 40 Objs)] ["named" (take 40 Named)]]))

(define primitive-summary
  true [] [] -> "gone from the primitive table; nothing here calls it or names it"
  true Objs Named -> (cn "gone from the primitive table, but still " (join "; still " (uses Objs Named)))
  false [] Named -> (join "; " ["no Shen caller found" | (uses [] Named)])
  false Objs Named -> (join "; " (uses Objs Named)))

(define uses
  Objs Named -> (append (if (empty? Objs) [] [(cn "called by " (callers-text Objs))])
                        (if (empty? Named) [] [(cn "named as data by " (callers-text Named))])))

\\ What changed inside: a define's or defmacro's clauses, or the forms that gather under one head.
(define body-pairs
  Kind [New | _] [Old | _] -> (let NC (clauses-of New) OC (clauses-of Old)
                                (if (or (empty? NC) (empty? OC)) [] (changes "clauses" (diff OC NC) (length OC) (length NC))))
    where (element? Kind ["define" "defmacro"])
  "" New Old -> (let NT (map (fn shown-form) New) OT (map (fn shown-form) Old)
                  (changes "forms" (diff OT NT) (length OT) (length NT)))
  "defun" [[_ _ _ New] | _] [[_ _ _ Old] | _] ->
    (if (and (cond-form? New) (cond-form? Old))
        (let NC (map (fn shown-form) (tl New)) OC (map (fn shown-form) (tl Old))
          (changes "cond clauses" (diff OC NC) (length OC) (length NC)))
        (changes "body" (diff [(shown-form Old)] [(shown-form New)]) 1 1))
  "function" [New | _] [Old | _] -> (let NL (split-on "c#10;" (nth 8 New)) OL (split-on "c#10;" (nth 8 Old))
                                       (changes "lines" (diff OL NL) (length OL) (length NL)))
  _ _ _ -> [])

(define changes
  What Ops Before After -> (if (empty? (filter (/. Op (not (= (hd Op) "same"))) Ops)) []
                               [["clauses" [obj ["what" What]
                                                ["summary" (if (= What "body") "body changed" (change-summary What Ops Before After))]
                                                ["ops" (map (fn op-obj) Ops)]]]]))

\\ A KLambda body that is a cond, whose clauses a change is shown by.
(define cond-form?
  [Head | _] -> (= (str Head) "cond") where (symbol? Head)
  _ -> false)

\\ Clauses: [Patterns Arrow Body Guard], each as source writes it, of a define's or defmacro's form after
\\ its name and type: patterns up to -> or <-, the form after it, and a guard after where.
(define clauses-of
  [_ _ | Rest] -> (clause-list (tl (signature-split Rest)))
  _ -> [])

(define clause-list
  [] -> []
  Tokens -> (let Split (until-arrow Tokens [])
              (if (empty? Split) [[(join " " (map (fn shown-form) Tokens)) "" "" ""]]
                  (clause-rest (hd Split) (hd (tl Split)) (hd (tl (tl Split)))))))

(define clause-rest
  Patterns Arrow [] -> [[Patterns Arrow "" ""]]
  Patterns Arrow [Body W Guard | More] -> [[Patterns Arrow (shown-form Body) (shown-form Guard)] | (clause-list More)]
    where (= (str W) "where")
  Patterns Arrow [Body | More] -> [[Patterns Arrow (shown-form Body) ""] | (clause-list More)])

\\ [Patterns Arrow Rest], Patterns as text; [] where no arrow follows.
(define until-arrow
  [] _ -> []
  [X | Xs] Ps -> [(join " " (map (fn shown-form) (reverse Ps))) (str X) Xs] where (element? (str X) ["->" "<-"])
  [X | Xs] Ps -> (until-arrow Xs [X | Ps]))

(define clause-text
  [P A B G] -> (let Head (if (= P "") A (make-string "~A ~A" P A))
                    Main (if (= B "") Head (make-string "~A ~A" Head B))
                 (if (= G "") Main (make-string "~A where ~A" Main G)))
  S -> S)

\\ Ops: ["same" X], ["added" X], ["removed" X] or ["changed" Old New], from two lists in order: what
\\ matches stays, what only the new list has further on was added, what only the old has was removed,
\\ and a clause pairs with one of the same patterns before it pairs with one in its place.
(define diff
  [] [] -> []
  [] [N | Ns] -> [["added" N] | (diff [] Ns)]
  [O | Os] [] -> [["removed" O] | (diff Os [])]
  [X | Os] [X | Ns] -> [["same" X] | (diff Os Ns)]
  [O | Os] [N | Ns] -> [["added" N] | (diff [O | Os] Ns)] where (and (element? O Ns) (not (element? N Os)))
  [O | Os] [N | Ns] -> [["removed" O] | (diff Os [N | Ns])] where (and (element? N Os) (not (element? O Ns)))
  [O | Os] [N | Ns] -> [["added" N] | (diff [O | Os] Ns)] where (and (not (same-head? O N)) (any? (same-head? O) Ns))
  [O | Os] [N | Ns] -> [["removed" O] | (diff Os [N | Ns])] where (and (not (same-head? O N)) (any? (same-head? N) Os))
  [O | Os] [N | Ns] -> [["changed" O N] | (diff Os Ns)])

\\ Two clauses with the same patterns and arrow, which a change to one of them keeps.
(define same-head?
  [P A | _] [P A | _] -> true
  _ _ -> false)

\\ "clauses 3 -> 4: 1 added; clause 2's body changed", numbering by the new list.
(define change-summary
  What Ops Before After ->
    (let Added (length (filter (/. Op (= (hd Op) "added")) Ops))
         Removed (length (filter (/. Op (= (hd Op) "removed")) Ops))
         Changed (changed-at Ops 1 (cases (element? What ["clauses" "cond clauses"]) "clause" (= What "lines") "line" true "form"))
         Parts (append (if (= Added 0) [] [(make-string "~A added" Added)])
                       (if (= Removed 0) [] [(make-string "~A removed" Removed)])
                       (if (> (length Changed) 3) [(make-string "~A changed" (length Changed))] Changed))
      (make-string "~A~A: ~A" What (if (= Before After) "" (make-string " ~A -> ~A" Before After)) (join "; " Parts))))

(define changed-at
  [] _ _ -> []
  [["removed" _] | Ops] N Word -> (changed-at Ops N Word)
  [["changed" O New] | Ops] N Word -> [(changed-text Word N (what-changed O New)) | (changed-at Ops (+ N 1) Word)]
  [_ | Ops] N Word -> (changed-at Ops (+ N 1) Word))

(define changed-text
  Word N "" -> (make-string "~A ~A changed" Word N)
  Word N What -> (make-string "~A ~A's ~A" Word N What))

\\ "patterns, body and guard changed", "body changed, guard added": what differs between two clauses.
(define what-changed
  [P1 A1 B1 G1] [P2 A2 B2 G2] -> (let Parts (append (if (= P1 P2) [] ["patterns"]) (if (= A1 A2) [] ["arrow"])
                                                     (if (= B1 B2) [] ["body"])
                                                     (if (or (= G1 G2) (= G1 "") (= G2 "")) [] ["guard"]))
                                       Guard (cases (= G1 G2) [] (= G1 "") ["guard added"] (= G2 "") ["guard removed"] true [])
                                       Changed (if (empty? Parts) [] [(make-string "~A changed" (listing Parts))])
                                    (join ", " (append Changed Guard)))
  _ _ -> "")

(define listing
  [X] -> X
  [X Y] -> (make-string "~A and ~A" X Y)
  [X | Xs] -> (make-string "~A, ~A" X (listing Xs)))

(define op-obj
  ["changed" O N] -> [obj ["op" "changed"] ["old" (clip (clause-text O))] ["new" (clip (clause-text N))]]
  [Op X] -> [obj ["op" Op] ["text" (clip (clause-text X))]])

(define clip
  S -> S where (<= (size S) 400)
  S -> (cn (fold-cn (take 400 (explode S))) " ..."))

\\ What changed in how a definition is called: its arity, with the callers that give it another number
\\ of arguments (which partial application allows, so they are shown, not judged), and its type.
(define interface-pairs
  [] _ _ _ -> []
  _ [] _ _ -> []
  New Old Callers L -> (let I (rec-iface New) J (rec-iface Old)
                         (if (or (empty? I) (empty? J)) []
                             (append (arity-pairs (hd J) (hd I) (rec-name New) Callers L)
                                     (if (= (hd (tl I)) (hd (tl J))) []
                                         [["signature" [obj ["before" (hd (tl J))] ["after" (hd (tl I))]]]])))))

(define arity-pairs
  A A _ _ _ -> []
  Before After _ _ _ -> [] where (not (and (number? Before) (number? After)))
  Before After Name Callers L -> [["arity" [obj ["before" Before] ["after" After]]]
                                  ["mismatched" (mismatched Name After Callers L)]])

\\ The callers that call Name with other than N arguments, by how many: [obj ["count" K] ["callers" Objs]].
(define mismatched
  Name N Callers L -> (let Counts (map (/. R [R | (call-counts Name R)]) Callers)
                           Ks (dedupe (mapcan (/. C (remove N (tl C))) Counts))
                        (map (/. K [obj ["count" K]
                                        ["callers" (named-objs L (map (fn hd) (filter (/. C (element? K (tl C))) Counts)))]])
                             Ks)))

(define call-counts
  Name R -> (let P (cn Name "/")
              (mapcan (/. A (if (starts-with? P A) [(hd (read-from-string (drop (size P) A)))] [])) (rec-arities R))))

(define fact-pairs
  L HeadIx BaseIx New Old Rec Callers ->
    (let CallsNew (calls-of HeadIx New)
         CallsOld (if (empty? Old) [] (calls-of BaseIx Old))
         ReadsNew (reads-of HeadIx New)
         ReadsOld (if (empty? Old) [] (reads-of BaseIx Old))
         WritesOld (if (empty? Old) [] (rec-writes Old))
         Gone (difference CallsOld CallsNew)
         Moved (if (empty? Gone) [] (moved HeadIx BaseIx Gone (difference CallsNew CallsOld)))
         Name (/. Ix R N [obj ["name" N] ["local" (L N)] ["area" (defined-area Ix R N)]])
         Fact (/. Other F [obj ["fact" F] ["partners" (named-objs L (dict-get Other F []))]])
      [["calls" (map (Name HeadIx New) (difference CallsNew CallsOld))]
       ["uncalls" (map (Name BaseIx Old) (difference Gone (mapcan (/. M (hd (tl M))) Moved)))]
       ["moved" (map (/. M [obj ["via" (Name HeadIx New (hd M))] ["calls" (map (Name HeadIx New) (hd (tl M)))]]) Moved)]
       ["writes" (map (Fact (ix-readers HeadIx)) (difference (rec-writes New) WritesOld))]
       ["unwrites" (difference WritesOld (rec-writes New))]
       ["reads" (map (Fact (ix-writers HeadIx)) (difference ReadsNew ReadsOld))]
       ["unreads" (difference ReadsOld ReadsNew)]
       ["callers" (named-objs L Callers)]
       ["nocaller" (and (empty? Callers) (element? (rec-kind Rec) ["define" "function"]) (not (starts-with? "tests" (rec-area Rec))))]]))

\\ Calls a definition no longer makes that it still reaches through definitions the change adds, as when
\\ a part of it moves into a new one: [Via Callees] for each such definition it now calls, Callees those of
\\ Gone that Via or the added definitions Via reaches call, each under the first Via that reaches it.
(define moved
  _ _ [] _ -> []
  _ _ _ [] -> []
  HeadIx BaseIx Gone [V | Vs] ->
    (let Reached (if (added? HeadIx BaseIx V) (added-reach HeadIx BaseIx [V] [] []) [])
         Moved (filter (/. G (element? G Reached)) Gone)
      (if (empty? Moved)
          (moved HeadIx BaseIx Gone Vs)
          [[V Moved] | (moved HeadIx BaseIx (difference Gone Moved) Vs)])))

\\ The area of the definition R's call of a name reaches, as links resolve it, for the page's columns;
\\ "" for none.
(define defined-area
  Ix R N -> (let All (dict-get (ix-defined Ix) N [])
                 Ds (resolved Ix R All)
              (cases (cons? Ds) (rec-area (hd Ds))
                     (cons? All) (rec-area (hd All))
                     true "")))

(define added?
  HeadIx BaseIx N -> (and (has? (ix-defined HeadIx) N) (not (has? (ix-defined BaseIx) N))))

\\ What the added definitions Todo call, then what the added ones among those call, and on.
(define added-reach
  _ _ [] _ Reached -> Reached
  HeadIx BaseIx [V | Vs] Seen Reached -> (added-reach HeadIx BaseIx Vs Seen Reached) where (element? V Seen)
  HeadIx BaseIx [V | Vs] Seen Reached ->
    (let Calls (mapcan (/. R (calls-of HeadIx R)) (dict-get (ix-defined HeadIx) V []))
      (added-reach HeadIx BaseIx (append (filter (added? HeadIx BaseIx) Calls) Vs) [V | Seen] (append Calls Reached))))

\\ Links between areas, with an example of each: [Key Reason From To Through File], where From calls To,
\\ or reads a property or global To writes, Through, and File holds the definition that does; one link
\\ for each such fact.
(define links
  Records Ix -> (let Seen (shen.dict 4096)
                     Calls (mapcan (/. R (mapcan (/. T (mapcan (/. D (link-if Seen (rec-area R) (rec-area D) "" (rec-file R)
                                                                               (make-string (if (binding? R) "~A binds ~A" "~A calls ~A")
                                                                                            (c-local (rec-name R)) (c-local T))))
                                                                 (resolved Ix R (dict-get (ix-defined Ix) T []))))
                                                 (calls-of Ix R)))
                                   (filter (fn actor?) Records))
                     Data (mapcan (/. R (mapcan (/. F (mapcan (/. W (link-if Seen (rec-area R) (rec-area W) F (rec-file R)
                                                                             (make-string "~A reads it, and ~A writes it"
                                                                                          (c-local (rec-name R)) (c-local (rec-name W)))))
                                                                (dict-get (ix-writers Ix) F [])))
                                                (reads-of Ix R)))
                                  (filter (fn actor?) Records))
                  (append Calls Data)))

\\ The definitions of a name that R's call may reach: its own area's alone, where it defines the name.
(define resolved
  Ix R Ds -> (let Reached (filter (/. D (calls-into? Ix R D)) Ds)
               Own (filter (/. D (= (rec-area D) (rec-area R))) Reached)
            (if (empty? Own) Reached Own)))

(define link-if
  Seen A A _ _ _ -> []
  Seen A B Through File Reason -> (let K (if (= Through "") (make-string "~A -> ~A" A B)
                                              (make-string "~A -> ~A through ~A" A B Through))
                                     (if (has? Seen K) [] (do (shen.dict-> Seen K true) [[K Reason A B Through File]]))))

(define link-obj
  [K Reason A B Through File] -> [obj ["key" K] ["reason" Reason] ["from" A] ["to" B] ["through" Through] ["file" File]])

\\ Links as objects, those through the same data from one area as one, and of the rest, those through
\\ the same data to one area, as a field of the VM most functions use links every file to every other.
(define grouped
  Links -> (let Data (filter (/. L (not (= (nth 5 L) ""))) Links)
                ByFrom (group-by (/. L (make-string "~A|~A" (nth 3 L) (nth 5 L))) Data)
                ByTo (group-by (/. L (make-string "~A|~A" (nth 4 L) (nth 5 L)))
                               (mapcan (/. G (if (= (tl G) []) G [])) ByFrom))
             (append (map (fn link-obj) (filter (/. L (= (nth 5 L) "")) Links))
                     (map (fn group-obj) (filter (/. G (cons? (tl G))) ByFrom))
                     (map (fn group-obj) ByTo))))

(define group-obj
  [L] -> (link-obj L)
  [[K Reason A B Through File] | More] ->
    (let G [[K Reason A B Through File] | More]
         Froms (dedupe (map (/. X (nth 3 X)) G))
         Tos (dedupe (map (/. X (nth 4 X)) G))
         From (brief Froms)
         To (brief Tos)
      [obj ["key" (make-string "~A -> ~A through ~A" From To Through)] ["reason" Reason] ["from" From] ["to" To]
           ["through" Through] ["file" File]]))

\\ Xs in groups of the same key, in order of each group's first.
(define group-by
  F Xs -> (let Keys (dedupe (map F Xs))
            (map (/. K (filter (/. X (= (F X) K)) Xs)) Keys)))

\\ The parts of a change

\\ A change's parts: the definitions and other forms it adds, removes or changes outside the tests,
\\ joined where one's call of another is new, gone or written otherwise, a compound argument's own
\\ forms aside, and all those of a file it adds; a definition moved from one file to another is one
\\ member, and one moved unchanged is only listed. For each part, its title, the member whose calls
\\ reach most of the others; what it changes and what it only reshapes (What a change means, below), in
\\ the order of a walk of their calls from the title; the paragraphs of the commit message that name
\\ its members and what the change adds to their comments; and the callers the change leaves alone.
\\ Members that join no other are gathered by file, as the tests' are. Each member has its source at
\\ both sides, with the comments above it, for the page to show on request.
(define parts-of
  Dir Status Changed Paths HeadEntries BaseEntries HeadRecords BaseRecords AreaObjs HeadIx BaseIx Changing ->
    (let Defs (/. P (let F (find-file P AreaObjs) (if (empty? F) [] (field F "defs"))))
         Sides (mapcan (/. P (file-sides P (Status P) HeadRecords BaseRecords (Defs P))) Paths)
         HeadSrc (map (/. P [P | (with-sources P (entries-at P HeadEntries))]) (filter (/. P (not (= (Status P) "D"))) Paths))
         BaseSrc (map (/. P [P | (with-sources (path-in Dir (cn "old/" P)) (entries-at P BaseEntries))])
                      (filter (/. P (not (= (Status P) "A"))) Paths))
         All (sort-members (map (member HeadSrc BaseSrc) (pair-sides Sides)) Paths)
         _ (set *ambiguous* (ambiguous All))
         _ (set *added-names* (map (fn m-name) (filter (/. M (= (m-status M) "added")) All)))
         _ (set *head-defs* (defs-dict HeadEntries))
         _ (set *base-defs* (defs-dict BaseEntries))
         Moved (filter (/. M (= (m-status M) "moved")) All)
         Tests (filter (/. M (and (test-member? M) (not (= (m-status M) "moved")))) All)
         Code (filter (/. M (not (or (test-member? M) (= (m-status M) "moved")))) All)
         Numbered (number-members Code 1)
         Groups (part-components (map (fn hd) Numbered) (part-edges Numbered Status))
         Known (append Changing (map (fn m-name) All))
         Pick (/. Is (map (/. I (tl (assoc I Numbered))) (ascending Is [])))
         Ix [HeadIx BaseIx Known]
         CodeFiles (dedupe (map (fn m-file) Code))
         TestFiles (dedupe (map (fn m-file) Tests))
         Joined (map Pick (filter (/. G (cons? (tl G))) Groups))
         Alone (Pick (mapcan (/. G (if (cons? (tl G)) [] G)) Groups))
         AloneFiles (filter (/. P (any? (/. M (= (m-file M) P)) Alone)) Paths)
         Groups2 (append Joined (map (/. P (filter (/. M (= (m-file M) P)) Alone)) AloneFiles))
         Message (message-parts (trap-error (read-file-as-string (path-in Dir "message")) (/. E "")))
         Owners (map (/. P [(owner-of (plain-words P) Groups2) P]) (hd (tl Message)))
         Said (/. I (mapcan (/. O (if (= (hd O) I) (tl O) [])) Owners))
         Objs (numbered-objs Groups2 1 (length Joined) Ix Status Said)
      [obj ["message" [obj ["subject" (hd Message)] ["paragraphs" (Said 0)]]]
           ["parts" (take (length Joined) Objs)]
           ["others" (drop-list (length Joined) Objs)]
           ["tests" (map (/. P (file-obj P (filter (/. M (= (m-file M) P)) Tests) Ix Status [])) TestFiles)]
           ["moved" (map (/. M [obj ["name" (m-local M)] ["from" (rec-file (m-base M))] ["to" (rec-file (m-head M))]]) Moved)]
           ["files" [obj ["code" CodeFiles] ["tests" TestFiles]
                         ["other" (filter (/. P (not (or (element? P CodeFiles) (element? P TestFiles)))) Changed)]]]]))

\\ The objects of the groups, in order: the first K parts, the rest the members of one file each, as
\\ joined by no other.
(define numbered-objs
  [] _ _ _ _ _ -> []
  [G | Gs] I K Ix Status Said ->
    (let Obj (if (<= I K) (part-obj G Ix Status (Said I)) (file-obj (m-file (hd G)) G Ix Status (Said I)))
      [Obj | (numbered-objs Gs (+ I 1) K Ix Status Said)]))

\\ A dict from each definition's name to its [Form Scope], of a side's Shen entries, the first of a name.
(define defs-dict
  Entries -> (let D (shen.dict 4096)
                  _ (map (/. E (let Es (hd (tl E))
                                 (if (cons? Es)
                                     (map (/. X (if (and (shen-kind? (nth 2 X)) (not (has? D (nth 3 X))))
                                                    (shen.dict-> D (nth 3 X) [(entry-form X) (last-of X)])
                                                    skip))
                                          Es)
                                     skip)))
                         Entries)
               D))

(define drop-list
  0 Xs -> Xs
  _ [] -> []
  N [_ | Xs] -> (drop-list (- N 1) Xs))

(define find-file
  _ [] -> []
  P [A | As] -> (let F (filter (/. F (= (field F "path") P)) (field A "files"))
                  (if (empty? F) (find-file P As) (hd F))))

(define entries-at
  P Entries -> (let E (assoc P Entries) (if (empty? E) [] (hd (tl E)))))

\\ [Head Base] for each definition or form the change touches in a file, each its record at that side
\\ or []: all of a file added or removed, but a namespace's header.
(define file-sides
  P "A" HeadRecords _ _ -> (map (/. R [R []]) (part-records P HeadRecords))
  P "D" _ BaseRecords _ -> (map (/. R [[] R]) (part-records P BaseRecords))
  P _ HeadRecords BaseRecords Defs ->
    (mapcan (/. D (let K (field D "key") S (field D "status")
                       H (if (= S "removed") [] (rec-in K P HeadRecords))
                       B (if (= S "added") [] (rec-in K P BaseRecords))
                    (if (and (empty? H) (empty? B)) [] [[H B]])))
            Defs))

(define part-records
  P Records -> (filter (/. R (and (= (rec-file R) P) (not (header-key? (rec-key R))))) Records))

(define header-key?
  K -> (element? K ["(externals ...)" "(use ...)" "(import ...)" "(shadow ...)" "(export ...)"]))

\\ A definition added in one file and removed from another, by kind and name, as one; a form other
\\ than a definition only within its file.
(define pair-sides
  Sides -> (let Removed (filter (/. S (empty? (hd S))) Sides)
                Paired (map (/. S (if (empty? (nth 2 S))
                                      (let Match (filter (/. B (= (side-id (nth 2 B)) (side-id (hd S)))) Removed)
                                        (if (empty? Match) S [(hd S) (nth 2 (hd Match))]))
                                      S))
                            (filter (/. S (cons? (hd S))) Sides))
                Taken (mapcan (/. S (if (empty? (nth 2 S)) [] [(side-id (nth 2 S))])) Paired)
             (append Paired (filter (/. S (not (element? (side-id (nth 2 S)) Taken))) Removed))))

(define side-id
  R -> (make-string "~A ~A" (rec-file R) (rec-key R)) where (= (rec-kind R) "")
  R -> (make-string "~A ~A" (rec-kind R) (rec-name R)))

\\ Members: [Key Status Head Base HeadSource BaseSource], a source [Entry Text Line] for each of its forms
\\ at that side; Status added, removed, changed, or moved where only its file is other.
(define member
  HeadSrc BaseSrc [H B] ->
    (let HS (if (empty? H) [] (sourced H HeadSrc))
         BS (if (empty? B) [] (sourced B BaseSrc))
         Forms (/. S (map (/. X (entry-form (hd X))) S))
      [(side-id (if (empty? H) B H))
       (cases (empty? B) "added" (empty? H) "removed" (= (Forms HS) (Forms BS)) "moved" true "changed")
       H B HS BS]))

(define sourced
  R Src -> (let F (assoc (rec-file R) Src)
             (if (empty? F) [] (filter (/. X (= (entry-key (hd X)) (rec-key R))) (tl F)))))

(define m-key [K | _] -> K)
(define m-status [_ S | _] -> S)
(define m-head [_ _ H | _] -> H)
(define m-base [_ _ _ B | _] -> B)
(define m-hsrc [_ _ _ _ HS _] -> HS)
(define m-bsrc [_ _ _ _ _ BS] -> BS)

(define m-rec
  M -> (if (empty? (m-head M)) (m-base M) (m-head M)))

(define m-name M -> (rec-name (m-rec M)))
(define m-kind M -> (rec-kind (m-rec M)))
(define m-file M -> (rec-file (m-rec M)))

(define m-local
  M -> (let L (rec-local (m-rec M)) (if (element? L (value *ambiguous*)) (m-name M) L)))

\\ The names as a part says them that more than one member has: those members are named in full.
(define ambiguous
  Ms -> (let Pairs (dedupe (map (/. M [(rec-local (m-rec M)) (m-name M)]) (filter (/. M (not (= (m-kind M) ""))) Ms)))
             Locals (map (fn hd) Pairs)
          (dedupe (filter (/. L (> (length (filter (/. X (= X L)) Locals)) 1)) Locals))))

\\ A record's name as a part says it: a definition's without its namespace, a C function's without its
\\ file, another form's head.
(define rec-local
  R -> (rec-key R) where (= (rec-kind R) "")
  R -> (c-local (rec-name R)) where (= (rec-kind R) "function")
  R -> ((local (namespace-of (rec-name R))) (rec-name R)))

(define m-line
  M -> (let S (if (empty? (m-hsrc M)) (m-bsrc M) (m-hsrc M)) (if (empty? S) 0 (nth 3 (hd S)))))

(define m-new M -> (src-text (m-hsrc M)))
(define m-old M -> (src-text (m-bsrc M)))

(define src-text
  Src -> (join "c#10;c#10;" (map (/. X (nth 2 X)) Src)))

(define test-member?
  M -> (starts-with? "tests" (rec-area (m-rec M))))

\\ What a member's calls are matched by: its name, a static C function's with its file, as calls name it.
(define call-name
  M -> (m-name M))

(define calls-name?
  [] _ -> false
  R N -> (element? N (rec-calls R)))

\\ Members in the order of their files, then their lines.
(define sort-members
  Ms Paths -> (map (fn tl) (sort-by-place (map (/. M [[(index-of (m-file M) Paths 0) (m-line M)] | M]) Ms) [])))

(define sort-by-place
  [] Sorted -> Sorted
  [X | Xs] Sorted -> (sort-by-place Xs (insert-place X Sorted)))

(define insert-place
  X [] -> [X]
  X [Y | Ys] -> [X Y | Ys] where (place< (hd X) (hd Y))
  X [Y | Ys] -> [Y | (insert-place X Ys)])

(define place<
  [F1 L1] [F2 L2] -> (or (< F1 F2) (and (= F1 F2) (< L1 L2))))

(define index-of
  _ [] N -> N
  X [X | _] N -> N
  X [_ | Xs] N -> (index-of X Xs (+ N 1)))

(define number-members
  [] _ -> []
  [M | Ms] N -> [[N | M] | (number-members Ms (+ N 1))])

(define ascending
  [] Sorted -> Sorted
  [N | Ns] Sorted -> (ascending Ns (insert-number N Sorted)))

(define insert-number
  N [] -> [N]
  N [K | Ks] -> [N K | Ks] where (< N K)
  N [K | Ks] -> [K | (insert-number N Ks)])

\\ Which members join: both of one file the change adds, or one whose call of the other is new, gone
\\ or written otherwise. A dict from each member's number to those it joins.
(define part-edges
  Numbered Status ->
    (let Adj (shen.dict 256)
         _ (map (/. A (map (/. B (if (and (< (hd A) (hd B))
                                          (or (and (= (m-file (tl A)) (m-file (tl B))) (= (Status (m-file (tl A))) "A"))
                                              (touches? (tl A) (tl B)) (touches? (tl B) (tl A))))
                                     (do (push Adj (hd A) (hd B)) (push Adj (hd B) (hd A)))
                                     skip))
                           Numbered))
                Numbered)
      Adj))

(define touches?
  A B -> (let N (call-name B)
              InH (calls-name? (m-head A) N)
              InB (calls-name? (m-base A) N)
           (or (not (= InH InB))
               (and InH (not (= (member-sites (m-hsrc A) N) (member-sites (m-bsrc A) N)))))))

\\ How a member's forms call N: each call's text with its compound arguments cut to (...), and N named
\\ elsewhere; in C, the lines that call it.
(define member-sites
  Src N -> (mapcan (/. X (entry-sites (hd X) (nth 2 X) N)) Src))

(define entry-sites
  E Text N -> (filter (contains? (cn (c-local N) "(")) (text-lines Text)) where (= (nth 2 E) "function")
  E _ N -> (reverse (form-sites (entry-form E) (last-of E) N [])))

(define form-sites
  [H | Args] Scope N Acc -> (form-sites-in Args Scope N [(cut-call H Args) | Acc])
    where (and (symbol? H) (= (qualify H Scope) N))
  [H | Args] Scope N Acc -> (form-sites-in [H | Args] Scope N Acc)
  X Scope N Acc -> [(str X) | Acc] where (and (symbol? X) (not (variable? X)) (= (qualify X Scope) N))
  _ _ _ Acc -> Acc)

(define form-sites-in
  [] _ _ Acc -> Acc
  [X | Xs] Scope N Acc -> (form-sites-in Xs Scope N (form-sites X Scope N Acc))
  X Scope N Acc -> (form-sites X Scope N Acc))

(define cut-call
  H Args -> (make-string "(~A~A)" H (fold-cn (map (/. A (cn " " (if (cons? A) "(...)" (shown-form A)))) Args))))

\\ The connected members, each as numbers, in the order of their first.
(define part-components
  [] _ -> []
  [I | Is] Adj -> (let C (part-reach [I] Adj [])
                    [C | (part-components (difference Is C) Adj)]))

(define part-reach
  [] _ Seen -> Seen
  [I | Is] Adj Seen -> (part-reach Is Adj Seen) where (element? I Seen)
  [I | Is] Adj Seen -> (part-reach (append Is (dict-get Adj I [])) Adj [I | Seen]))

\\ A part: Ix is [HeadIx BaseIx Known], Known the names of what the change touches; Said the paragraphs
\\ of the commit message that name its members.
(define part-obj
  Ms Ix Status Said ->
    (let Title (part-title Ms)
         Walk (part-walk [Title] Ms [])
         Keys (map (fn m-key) Walk)
         Order (append Walk (filter (/. M (not (element? (m-key M) Keys))) Ms))
         Splits (splits Ms)
         NewCode (every? (/. M (= (m-status M) "added")) Ms)
         Files (dedupe (map (fn m-file) Ms))
         Says (if NewCode [(new-code-sentences Ms Files Status) []] (part-sentences Order Ms Ix Splits Status))
      [obj ["title" (cases (not NewCode) (m-local Title)
                           (empty? (tl Files)) (hd Files)
                           true (make-string "~A and ~A more" (hd Files) (length (tl Files))))]
           ["new-code" NewCode]
           ["counts" (status-counts Ms)]
           ["facts" (hd Says)]
           ["reshaped" (hd (tl Says))]
           ["said" Said]
           ["comments" (comment-quotes (if NewCode (entry-members Ms) Order))]
           ["outside" (outside-text Ms Ix)]
           ["members" (map (member-obj Splits Ix) Order)]]))

\\ Members of one file: what they change and reshape, what the commit message and their comments say.
(define file-obj
  P Ms Ix Status Said ->
    (let Says (part-sentences Ms Ms Ix [] Status)
      [obj ["file" P] ["facts" (hd Says)] ["reshaped" (hd (tl Says))] ["said" Said]
           ["comments" (if (test-member? (hd Ms)) [] (comment-quotes Ms))]
           ["members" (map (member-obj [] Ix) Ms)]]))

\\ The members of new code that nothing else among them calls, which are how it is used.
(define entry-members
  Ms -> (let Called (mapcan (/. M (map (fn m-key) (part-callees M Ms))) Ms)
          (filter (/. M (and (not (= (m-kind M) "")) (not (element? (m-key M) Called)))) Ms)))

\\ The member whose calls reach most of the others, the first of those, of those the change keeps where
\\ there are any; the first of a large part.
(define part-title
  Ms -> (let Staying (filter (/. M (not (= (m-status M) "removed"))) Ms)
             From (if (empty? Staying) Ms Staying)
          (if (> (length Ms) 40) (hd From) (best-reach From Ms (hd From) 0))))

(define best-reach
  [] _ Best _ -> Best
  [M | More] Ms Best N -> (let K (length (part-walk [M] Ms []))
                            (if (> K N) (best-reach More Ms M K) (best-reach More Ms Best N))))

\\ The members a walk of the calls from those given reaches, breadth first, callees in order.
(define part-walk
  [] _ Seen -> (reverse Seen)
  [M | Queue] Ms Seen -> (part-walk Queue Ms Seen) where (any? (/. S (= (m-key S) (m-key M))) Seen)
  [M | Queue] Ms Seen -> (part-walk (append Queue (part-callees M Ms)) Ms [M | Seen]))

(define part-callees
  A Ms -> (filter (/. B (and (not (= (m-key A) (m-key B))) (calls-name? (m-rec A) (call-name B)))) Ms))

(define status-counts
  Ms -> (let Count (/. S (length (filter (/. M (= (m-status M) S)) Ms)))
          (join ", " (append (counted (Count "changed") "changed" "changed") (counted (Count "added") "new" "new")
                             (counted (Count "removed") "gone" "gone")))))

\\ Members added whose lines are mostly a changed member's old lines: [NewKey OldLocal], each under the
\\ first such.
(define splits
  Ms -> (let Added (filter (/. M (= (m-status M) "added")) Ms)
          (mapcan (/. A (if (= (m-status A) "changed")
                            (let Old (line-set (m-old A))
                              (map (/. N [(m-key N) (m-local A)])
                                   (filter (/. N (mostly-in? (significant-lines (m-new N)) Old)) Added)))
                            []))
                  Ms)))

(define line-set
  Text -> (let D (shen.dict 256)
               _ (map (/. L (shen.dict-> D L true)) (significant-lines Text))
            D))

(define significant-lines
  Text -> (filter (/. L (>= (shen-jit.bytes-length L) 6)) (map (fn trimmed) (text-lines Text))))

(define mostly-in?
  Lines Set -> (let K (length (filter (/. L (has? Set L)) Lines))
                 (and (>= K 3) (>= (* 2 K) (length Lines)))))

\\ Sentences

\\ A part's statements, [Facts Reshaped]: the files it removes whole, each said once, then what each
\\ other member changes, and apart from that what it only reshapes, sentences that say the same of
\\ several said once.
(define part-sentences
  Order Ms Ix Splits Status ->
    (let Whole (/. M (and (= (m-status M) "removed") (= (Status (m-file M)) "D")))
         Gone (filter Whole Ms)
         Files (dedupe (map (fn m-file) Gone))
         _ (set *said* [])
         _ (set *owner* "")
         Items (in-order (/. M (member-items M Ms Ix Splits)) (filter (/. M (not (Whole M))) Order))
      [(append (map (/. F (let In (filter (/. M (= (m-file M) F)) Gone)
                               Defs (length (filter (/. M (not (= (m-kind M) ""))) In))
                               Forms (- (length In) Defs)
                            (make-string "`~A` is removed, with ~A." F
                                         (join " and " (append (counted Defs "definition" "definitions")
                                                               (counted Forms "other form" "other forms"))))))
                    Files)
               (dedupe (merge-sentences (mapcan (fn hd) Items))))
       (dedupe (merge-sentences (mapcan (/. I (hd (tl I))) Items)))]))

\\ F of each X, in order.
(define in-order
  _ [] -> []
  F [X | Xs] -> (let Y (F X) [Y | (in-order F Xs)]))

(define members-of
  Keys Ms -> (filter (/. M (element? (m-key M) Keys)) Ms))

(define ticked
  Name -> (make-string "`~A`" Name))

\\ What a change means

\\ Each member says [Facts Reshaped], items of ["say" Subject Phrases] or ["text" Sentence]. Facts are
\\ what it now does otherwise: the clauses it gains, loses or matches otherwise, the conditions it now
\\ tests and those it no longer does, each with what it decides, the definitions it now calls or no
\\ longer calls apart from those, and what it now may do through them. Reshaped is what moves without
\\ that: a definition split into new ones that hold its old code, an argument it only passes on to
\\ another member, the calls it moves into definitions the change adds, and a definition that does the
\\ same as before, its forms the same once the new definitions it calls are put in their place and its
\\ variables named in order. A definition the change adds is said by what calls it, but where nothing
\\ in the part does. Names are said in full where two members share them, and marked (new) the first
\\ time a definition the change adds is named.
(define member-items
  M Ms Ix Splits ->
    (let Me (said-member M)
         Split (filter (/. S (= (hd (tl S)) (m-local M))) Splits)
      (cases (= (m-status M) "removed") [[["say" Me ["is gone"]]] []]
             (= (m-status M) "added") (added-items M Ms Me Splits)
             true (changed-items M Ms Ix (members-of (map (fn hd) Split) Ms) Me))))

(define said-member
  M -> (do (set *said* [(m-name M) | (value *said*)]) (ticked (m-local M))))

(define added-items
  M Ms Me Splits ->
    (let Callers (filter (/. A (and (not (= (m-key A) (m-key M))) (calls-name? (m-rec A) (call-name M)))) Ms)
         Callees (part-callees M Ms)
      (cases (any? (/. S (= (hd S) (m-key M))) Splits) [[] []]
             (cons? Callers) [[] []]
             (empty? Callees) [[["say" Me ["is new"]]] []]
             true [[["say" Me ["is new" (cn "calls " (listing (dedupe (map (/. C (name-said (m-name C))) Callees))))]]] []])))

(define changed-items
  M Ms Ix Parts Me ->
    (let Kind (m-kind M)
         _ (set *self* (map (/. P [(m-name P) | (first-patterns-raw P)]) [M | Parts]))
         _ (set *owner* (m-name M))
      (if (and (shen-kind? Kind) (same-behaviour? M Ms))
          [[] [["text" (same-sentence M Ms Me)]]]
          (let Arity (arity-says M Ms Me)
               Ops (clause-ops M)
               Clauses (clause-sentences Ops (m-scope M) Ix Me)
               Decisions (decision-changes M Parts Ops Ms Ix Me)
               Tests (if (= Kind "function") (c-test-phrases M) [])
               Calls (call-changes M Parts Ms Ix (append (clause-named Ops (m-scope M) Ix) (hd (tl Decisions))))
               Data (append (binding-phrases M Ix) (data-phrases M))
               Effects (effect-phrases M)
               Simple (append Tests (hd Calls) Data
                              (if (empty? Data) Effects (filter (/. E (not (= E "now may write state"))) Effects)))
               Facts (append (hd Arity) (map (as-item Me) (append Clauses (hd Decisions)))
                             (if (empty? Simple) [] [["say" Me Simple]]))
               Reshaped (append (hd (tl Arity)) (map (/. P ["say" Me [P]]) (append (nth 3 Decisions) (hd (tl Calls))))
                                (split-items Parts Me))
            [(if (and (empty? Facts) (empty? Reshaped)) [["say" Me (fallback-phrases M)]] Facts) Reshaped]))))

\\ A sentence as an item: what one about Me says of it, which merges with what others say the same of
\\ theirs, or the sentence itself.
(define as-item
  Me S -> (let Lead (cn Me " ")
            (if (and (starts-with? Lead S) (ends-with? "." S))
                ["say" Me [(shen-jit.bytes->string S (shen-jit.bytes-length Lead) (- (shen-jit.bytes-length S) (+ 1 (shen-jit.bytes-length Lead))))]]
                ["text" S])))

(define shen-kind?
  Kind -> (element? Kind ["define" "defmacro" "define-checked" "defun"]))

(define fallback-phrases
  M -> (let Lit (literal-phrases M)
            S (if (empty? Lit) (shape-phrases M) Lit)
         (if (empty? S) ["changes"] S)))

\\ What a Shen definition's, form's or datatype's code gains and loses, where nothing else is said of
\\ it: what it calls, primitives too, and the names in a list of data, strings and numbers; one for
\\ another, where it now has that in place of this.
(define literal-phrases
  M -> (c-literal-phrases M) where (= (m-kind M) "function")
  M -> [] where (not (or (shen-kind? (m-kind M)) (element? (m-kind M) ["" "datatype"])))
  M -> (let New (map (/. X (entry-form (hd X))) (m-hsrc M))
            Old (map (/. X (entry-form (hd X))) (m-bsrc M))
            Atoms (dedupe (mapcan (fn code-atoms) New))
            Was (dedupe (mapcan (fn code-atoms) Old))
            Heads (dedupe (mapcan (fn code-heads) New))
            Had (dedupe (mapcan (fn code-heads) Old))
         (append (swap-phrases (fn atom-said) ["now calls " "now calls " "no longer calls "] "where it called "
                               (difference Heads Had) (difference Had Heads))
                 (swap-phrases (fn atom-said) ["now has " "now also has " "no longer has "] "where it had "
                               (difference Atoms Was) (difference Was Atoms)))))

\\ Of a C function, the literals it gains and loses, counted, where it gains and loses nothing else.
(define c-literal-phrases
  M -> (let New (mapcan (/. X (c-tokens (entry-form (hd X)))) (m-hsrc M))
            Old (mapcan (/. X (c-tokens (entry-form (hd X)))) (m-bsrc M))
            Gained (bag-difference New Old)
            Lost (bag-difference Old New)
         (if (every? (fn c-literal?) (append Gained Lost))
             (swap-phrases (fn ticked) ["now has " "now also has " "no longer has "] "where it had " (dedupe Gained) (dedupe Lost))
             [])))

(define c-tokens
  T -> (byte-split T [32]) where (string? T)
  _ -> [])

(define bag-difference
  Xs [] -> Xs
  Xs [Y | Ys] -> (bag-difference (remove-first Y Xs) Ys))

(define c-literal?
  T -> (and (not (= T "")) (let C (string->n (pos T 0)) (or (and (>= C 48) (<= C 57)) (= C 34) (= C 39)))))

(define swap-phrases
  _ _ _ [] [] -> []
  Say [Now _ _] Where [G] [L] -> [(make-string "~A~A ~A~A" Now (Say G) Where (Say L))]
  Say [_ Also No] _ Gs Ls -> (append (if (empty? Gs) [] [(cn Also (capped-listing (map Say Gs) 6))])
                                     (if (empty? Ls) [] [(cn No (capped-listing (map Say Ls) 6))])))

(define code-atoms
  Form -> (atoms-in Form) where (cons? Form)
  _ -> [])

(define code-heads
  Form -> (heads-in Form) where (cons? Form)
  _ -> [])

(define heads-in
  [F | Args] -> (mapcan (fn heads-in) Args) where (and (symbol? F) (special-name? (str F)))
  [F | Args] -> [F | (mapcan (fn heads-in) Args)] where (and (symbol? F) (not (variable? F)))
  [X | Xs] -> (mapcan (fn heads-in) [X | Xs])
  _ -> [])

(define atoms-in
  [F | Args] -> (mapcan (fn atoms-in) Args) where (symbol? F)
  [X | Xs] -> (mapcan (fn atoms-in) [X | Xs])
  X -> [] where (or (empty? X) (variable? X) (boolean? X) (and (symbol? X) (element? (str X) ["_" "->" "<-" "where"])))
  X -> [X] where (or (symbol? X) (string? X) (number? X))
  _ -> [])

(define atom-said
  X -> (make-string "`~S`" X) where (string? X)
  X -> (ticked X))

\\ A name as a part says it, (new) the first time where the change adds its definition.
(define name-said
  N -> (let L (ticked (shown-name N))
         (if (and (element? N (value *added-names*)) (not (element? N (value *said*))))
             (do (set *said* [N | (value *said*)]) (cn L " (new)"))
             L)))

(define shown-name
  N -> N where (element? (name-local N) (value *ambiguous*))
  N -> (name-local N))

(define m-scope
  M -> (let S (if (empty? (m-hsrc M)) (m-bsrc M) (m-hsrc M)) (if (empty? S) (no-scope) (last-of (hd (hd S))))))

(define first-patterns-raw
  M -> (let C (raw-clauses (first-form (m-hsrc M))) (if (empty? C) [] (hd (hd C)))))

\\ The members split from a changed one, which hold its old code.
(define split-items
  [] _ -> []
  Parts Me -> [["text" (make-string "~A ~A mostly ~A's old code." (listing (map (/. P (name-said (m-name P))) Parts))
                                    (if (cons? (tl Parts)) "are" "is") Me)]])

\\ Arity: the arguments a member gains that it only passes on to other members are reshaping; another
\\ change to its arity or type is a fact. [Facts Reshaped].
(define arity-says
  M Ms Me -> (let Phrases (arity-phrases M)
                  Gained (added-params M (arity-gain M))
                  Names (map (fn m-name) Ms)
                  Forms (map (/. X [(entry-form (hd X)) (last-of (hd X))]) (m-hsrc M))
                  Unused (and (cons? Gained) (every? (/. P (not (used-in? (intern P) Forms))) Gained))
                  Passed (and (cons? Gained) (not Unused) (every? (/. P (only-passed? (intern P) Names Forms)) Gained))
                  Noted (/. Note (map (/. P (if (starts-with? "takes " P) (cn P Note) P)) Phrases))
               (cases (empty? Phrases) [[] []]
                      Passed [[] [["say" Me (Noted ", only to pass it on")]]]
                      Unused [[["say" Me (Noted ", which it does not use")]] []]
                      true [[["say" Me Phrases]] []])))

\\ Whether P shows in the bodies or guards of Forms.
(define used-in?
  P Forms -> (any? (/. F (any? (/. C (or (holds? P (nth 2 C)) (holds? P (nth 3 C)))) (raw-clauses (hd F)))) Forms))

(define arity-gain
  M -> (let I (rec-iface (m-head M)) J (rec-iface (m-base M))
         (if (and (cons? I) (cons? J) (number? (hd I)) (number? (hd J)) (> (hd I) (hd J))) (- (hd I) (hd J)) 0)))

\\ Whether P shows in the bodies and guards of Forms only as an argument of a call of one of Names.
(define only-passed?
  P Names Forms -> (every? (/. F (every? (/. C (and (passed-in? P Names (hd (tl F)) (nth 2 C))
                                                     (passed-in? P Names (hd (tl F)) (nth 3 C))))
                                         (raw-clauses (hd F))))
                           Forms))

(define passed-in?
  P Names Scope [H | Args] -> (every? (/. A (or (= A P) (passed-in? P Names Scope A))) Args)
    where (and (symbol? H) (not (variable? H)) (element? (qualify H Scope) Names))
  P Names Scope [X | Xs] -> (every? (/. A (passed-in? P Names Scope A)) [X | Xs])
  P _ _ P -> false
  _ _ _ _ -> true)

\\ Clauses

\\ A define's, defmacro's or define-checked's clauses as the reader gives them, [Patterns Body Guard],
\\ Guard [] where it has none; a defun's body as one clause of its parameters; none of other forms.
(define raw-clauses
  [Head _ | Rest] -> (raw-clause-list (tl (signature-split Rest)))
    where (and (symbol? Head) (element? (str Head) ["define" "defmacro" "define-checked"]))
  [defun _ Params Body] -> [[Params Body []]]
  _ -> [])

(define raw-clause-list
  [] -> []
  Tokens -> (let Split (raw-until-arrow Tokens [])
              (if (empty? Split) [] (raw-clause-rest (hd Split) (hd (tl Split))))))

\\ [Patterns Rest], up to -> or <-; [] where no arrow follows.
(define raw-until-arrow
  [] _ -> []
  [X | Xs] Ps -> [(reverse Ps) Xs] where (arrow? X)
  [X | Xs] Ps -> (raw-until-arrow Xs [X | Ps]))

(define arrow?
  X -> (and (symbol? X) (element? (str X) ["->" "<-"])))

(define raw-clause-rest
  Patterns [] -> [[Patterns [] []]]
  Patterns [Body W Guard | More] -> [[Patterns Body Guard] | (raw-clause-list More)]
    where (and (symbol? W) (= (str W) "where"))
  Patterns [Body | More] -> [[Patterns Body []] | (raw-clause-list More)])

\\ How a define's clauses pair, as diff pairs them, each [Patterns Arrow Body Guard Clause], shown but
\\ the clause as read; none where the member is no define at both sides.
(define clause-ops
  M -> (let H (first-form (m-hsrc M)) B (first-form (m-bsrc M))
         (if (and (define-form? H) (define-form? B)) (diff (clause-items B) (clause-items H)) [])))

(define define-form?
  [Head | _] -> (and (symbol? Head) (element? (str Head) ["define" "defmacro" "define-checked"]))
  _ -> false)

(define clause-items
  Form -> (map (/. C [(shown-form (hd C)) "->" (shown-form (nth 2 C)) (shown-form (nth 3 C)) C]) (raw-clauses Form)))

\\ The clauses a define gains, those it loses, and those whose patterns now take any value where they
\\ took one, or only one where they took any.
(define clause-sentences
  [] _ _ _ -> []
  [["added" C] | Ops] Scope Ix Me -> [(new-clause-sentence (nth 5 C) Scope Ix Me) | (clause-sentences Ops Scope Ix Me)]
  [["removed" C] | Ops] Scope Ix Me -> [(make-string "~A no longer has ~A." Me (clause-ref-plain (hd (nth 5 C))))
                                        | (clause-sentences Ops Scope Ix Me)]
  [["changed" O C] | Ops] Scope Ix Me -> (append (pattern-sentences (hd (nth 5 O)) (hd (nth 5 C)) Me)
                                                 (clause-sentences Ops Scope Ix Me))
  [_ | Ops] Scope Ix Me -> (clause-sentences Ops Scope Ix Me))

\\ The definitions the clauses a define gains or loses call, which their sentences name.
(define clause-named
  Ops Scope Ix -> (mapcan (/. Op (if (element? (hd Op) ["added" "removed"])
                                     (map (fn hd) (callees Scope Ix (tl (nth 5 (hd (tl Op))))))
                                     []))
                          Ops))

(define new-clause-sentence
  [Ps Body G] Scope Ix Me ->
    (let Does (branch-text Scope Ix Body)
      (make-string "~A has a new clause~A~A~A." Me (clause-for Ps)
                   (if (empty? G) "" (cn ", when " (cond-words G)))
                   (if (= Does "") "" (cn ", that " Does)))))

\\ " for `P ...`", a clause's patterns past its variables; "" where they are all variables.
(define clause-for
  Ps -> (let Fixed (filter (fn fixed?) Ps)
          (if (empty? Fixed) "" (cn " for " (ticked (join " " (map (fn shown-form) Fixed)))))))

(define clause-ref-plain
  Ps -> (let For (clause-for Ps) (if (= For "") "one of its clauses" (cn "its clause" For))))

(define clause-ref
  Me Ps -> (let For (clause-for Ps) (if (= For "") (cn "One of " (cn Me "'s clauses")) (make-string "~A's clause~A" Me For))))

(define fixed?
  P -> (not (or (variable? P) (and (symbol? P) (= (str P) "_")))))

(define pattern-sentences
  Os Ns Me -> (pattern-pairs Os Ns (clause-ref-plain Ns) Me) where (= (length Os) (length Ns))
  _ _ _ -> [])

(define pattern-pairs
  [] [] _ _ -> []
  [O | Os] [N | Ns] Ref Me -> [(make-string "~A now takes any ~A in ~A, not only ~A." Me (ticked (shown-form N)) Ref (ticked (shown-form O)))
                               | (pattern-pairs Os Ns Ref Me)]
    where (and (fixed? O) (not (cons? O)) (not (fixed? N)))
  [O | Os] [N | Ns] Ref Me -> [(make-string "~A now takes only ~A in ~A, where it took any ~A." Me (ticked (shown-form N)) Ref (ticked (shown-form O)))
                               | (pattern-pairs Os Ns Ref Me)]
    where (and (not (fixed? O)) (fixed? N) (not (cons? N)))
  [_ | Os] [_ | Ns] Ref Me -> (pattern-pairs Os Ns Ref Me))

\\ Decisions

\\ The decisions in a form: [Kind Test Then Else Arg], one for each if, with Arg the name of the call
\\ whose argument it is, ^ where it gives the form's value, as its whole body or a let's or do's last
\\ form there, or ""; one for each clause of a cond or cases but the last that tests true (cond); and
\\ one for each trap-error (handler), Test what it guards and Then its handler.
(define decisions
  Scope Form -> (reverse (decisions-in Scope "^" Form [])))

(define decisions-in
  Scope Arg [if C X Y] Acc -> (decisions-list Scope [C X Y] [["if" C X Y Arg] | Acc])
  Scope Arg [cond | Clauses] Acc -> (cond-decisions Scope Arg Clauses Acc)
  Scope Arg [cases | Pairs] Acc -> (cases-decisions Scope Arg Pairs Acc)
  Scope _ [trap-error X H] Acc -> (decisions-list Scope [X H] [["handler" X H [] ""] | Acc])
  Scope "^" [let | Rest] Acc -> (decisions-in Scope "^" (last-of Rest) (decisions-list Scope (but-last Rest) Acc))
    where (cons? Rest)
  Scope "^" [do | Rest] Acc -> (decisions-in Scope "^" (last-of Rest) (decisions-list Scope (but-last Rest) Acc))
    where (cons? Rest)
  Scope _ [G | Args] Acc -> (decisions-args Scope (qualify G Scope) Args Acc) where (and (symbol? G) (not (variable? G)))
  Scope _ [X | Xs] Acc -> (decisions-list Scope [X | Xs] Acc)
  _ _ _ Acc -> Acc)

(define but-last
  [_] -> []
  [X | Xs] -> [X | (but-last Xs)])

(define decisions-list
  _ [] Acc -> Acc
  Scope [X | Xs] Acc -> (decisions-list Scope Xs (decisions-in Scope "" X Acc))
  _ _ Acc -> Acc)

(define decisions-args
  _ _ [] Acc -> Acc
  Scope G [X | Xs] Acc -> (decisions-args Scope G Xs (decisions-in Scope G X Acc))
  _ _ _ Acc -> Acc)

(define cond-decisions
  _ _ [] Acc -> Acc
  Scope Arg [[C X] | More] Acc -> (cond-decisions Scope Arg More (decisions-list Scope [C X] (if (= C true) Acc [["cond" C X [] Arg] | Acc])))
  Scope Arg [_ | More] Acc -> (cond-decisions Scope Arg More Acc)
  _ _ _ Acc -> Acc)

(define cases-decisions
  Scope Arg [C X | More] Acc -> (cases-decisions Scope Arg More (decisions-list Scope [C X] (if (= C true) Acc [["cond" C X [] Arg] | Acc])))
  _ _ _ Acc -> Acc)

\\ The clauses whose decisions a changed member is read by, at each side: those of
\\ its own define that the diff of its clauses pairs, all of the members split from it, which hold its
\\ old code, and a defun's body, each [Clause Scope Owner], Owner the name of the definition that holds it.
(define decision-clauses
  M Parts Ops -> (let Scope (m-scope M)
                      Name (m-name M)
                      Own (/. Pick (mapcan (/. Op (cases (= (hd Op) "same") [[(nth 5 (hd (tl Op))) Scope Name]]
                                                         (= (hd Op) "changed") [[(nth 5 (Pick Op)) Scope Name]]
                                                         true []))
                                           Ops))
                      Split (mapcan (/. P (map (/. C [C (m-scope P) (m-name P)]) (raw-clauses (first-form (m-hsrc P))))) Parts)
                   (if (define-form? (first-form (m-hsrc M)))
                       [(append (Own (/. Op (nth 3 Op))) Split) (Own (/. Op (nth 2 Op)))]
                       [(append (map (/. C [C Scope Name]) (raw-clauses (first-form (m-hsrc M)))) Split)
                        (map (/. C [C Scope Name]) (raw-clauses (first-form (m-bsrc M))))])))

\\ A clause's decisions, its guard first, each [Kind Test Then Else Arg Scope Key Keys Conjuncts Owner]: a
\\ guard's Then is its clause's body and Else its patterns; Conjuncts what an and tests, or the test
\\ alone, and Keys each as written once the definitions Defs, [Name Params Body], are put in their
\\ place, Key all of them.
(define clause-decisions
  Defs [[Ps Body G] Scope Owner] -> (map (/. D (append (keyed Defs Scope D) [Owner]))
                                         (append (if (empty? G) [] [["guard" G Body Ps "" Scope]])
                                                 (map (/. D (append D [Scope])) (decisions Scope Body)))))

(define keyed
  Defs Scope D -> (let Conj (conjuncts (nth 2 D))
                       Keys (map (/. C (shown-form (put-in Defs Scope C 3))) Conj)
                    (append D [(join " & " Keys) Keys Conj])))

(define conjuncts
  [and | Xs] -> (mapcan (fn conjuncts) Xs)
  X -> [X])

\\ [Phrases Names]: what changed in M's decisions, and the definitions those phrases name. A decision of
\\ the head with the same test as one of the base, or the same once the definitions the change adds or
\\ removes are put in their place, is kept; one that shares what it tests with one of the base is
\\ changed, gaining and losing the rest; the others are new or gone. A handler that a new if holds is
\\ said with it.
(define decision-changes
  M Parts Ops Ms Ix Me ->
    (let Sides (decision-clauses M Parts Ops)
         Hs (mapcan (clause-decisions (inlinable (filter (/. A (= (m-status A) "added")) Ms) (fn m-hsrc))) (hd Sides))
         Bs (mapcan (clause-decisions (inlinable (filter (/. A (= (m-status A) "removed")) Ms) (fn m-bsrc))) (hd (tl Sides)))
         Exact (match-exact Hs Bs [] [])
         Shared0 (match-shared (hd Exact) (hd (tl Exact)) [] [])
         Shared (match-branches (hd (tl Shared0)) (nth 3 Shared0) (hd Shared0) [])
         UnitNames (map (fn m-name) [M | Parts])
         HeadKeys (callee-keys (difference (dedupe (mapcan (/. U (calls-of (hd Ix) (m-head U))) [M | Parts])) UnitNames) (value *head-defs*))
         BaseKeys (callee-keys (difference (calls-of (hd (tl Ix)) (m-base M)) UnitNames) (value *base-defs*))
         To (filter (/. D (cons? (holders-of D HeadKeys))) (nth 3 Shared))
         From (filter (/. D (cons? (holders-of D BaseKeys))) (hd (tl Shared)))
         New (filter (/. D (and (not (element? D From)) (worth-saying? D Ix))) (hd (tl Shared)))
         Ifs (filter (/. D (element? (hd D) ["if" "cond"])) New)
         Shown (filter (/. D (not (and (= (hd D) "handler") (any? (/. I (inside? (nth 2 D) I)) Ifs)))) New)
         GoneShown (filter (/. D (and (not (element? D To)) (worth-saying? D Ix))) (nth 3 Shared))
         Said (in-order (/. D (do (set *owner* (nth 10 D)) (new-decision-sentence D Ix Me))) Shown)
         Changed (in-order (/. P (do (set *owner* (nth 10 (hd P))) (changed-decision-sentence P Ix Me))) (hd Shared))
         Gone (in-order (/. D (do (set *owner* (nth 10 D)) (gone-decision-sentence D Ix Me))) GoneShown)
         Values (mapcan (/. P (value-change-sentences P Me)) (nth 3 Exact))
         Named (mapcan (/. D (append (if (element? (nth 5 D) ["" "^"]) [] [(nth 5 D)])
                                     (map (fn hd) (callees (nth 6 D) Ix [(nth 2 D) (nth 3 D) (nth 4 D)]))))
                       (append Shown (map (fn hd) (hd Shared)) GoneShown))
      [(dedupe (append Said Changed Values Gone)) Named
       (append (moved-tests "leaves" "to" To HeadKeys) (moved-tests "takes" "from" From BaseKeys))]))

\\ An if or cond is worth saying where a branch calls a definition or raises, or as an argument of a
\\ call, or where it gives the form's value; a guard or handler always is.
(define worth-saying?
  [Kind _ Then Else Arg Scope | _] Ix -> (or (not (element? Kind ["if" "cond"])) (= Arg "^")
                                             (and (not (= Arg "")) (notable? Arg Ix))
                                             (cons? (callees Scope Ix Then))
                                             (and (= Kind "if") (cons? (callees Scope Ix Else)))))

\\ The keys of the decisions of each definition Names name that Defs has: [Name Keys] each.
(define callee-keys
  Names Defs -> (mapcan (/. N (let F (dict-get Defs N [])
                                 (if (empty? F) []
                                     (let Cs (raw-clauses (hd F))
                                       [[N (append (map (/. D (nth 7 D)) (mapcan (clause-decisions []) (map (/. C [C (hd (tl F)) N]) Cs)))
                                                   (mapcan (/. C (map (/. P (cn "pattern " (shown-form P)))
                                                                      (filter (/. P (and (fixed? P) (not (cons? P)))) (hd C))))
                                                           Cs))]]))))
                        Names))

(define holders
  K Pairs -> (mapcan (/. P (if (element? K (hd (tl P))) [(hd P)] [])) Pairs))

\\ The callees that test what D tests: by its key, or a test of = against a value by a clause whose
\\ patterns hold that value.
(define holders-of
  D Pairs -> (dedupe (append (holders (nth 7 D) Pairs)
                             (let L (tested-value (nth 2 D)) (if (= L "") [] (holders (cn "pattern " L) Pairs))))))

(define tested-value
  [= A B] -> (shown-form B) where (and (fixed? B) (not (cons? B)) (variable? A))
  [= A B] -> (shown-form A) where (and (fixed? A) (not (cons? A)) (variable? B))
  _ -> "")

\\ "leaves its test whether ... to `x`", "takes 3 of its tests from `x` and `y`": decisions that moved
\\ into a definition it calls, or out of one it called.
(define moved-tests
  _ _ [] _ -> []
  Verb Dir Ds Pairs -> (let Keys (dedupe (map (/. D (nth 7 D)) Ds))
                            Names (dedupe (mapcan (/. D (holders-of D Pairs)) Ds))
                            Whom (listing (in-order (fn name-said) Names))
                         [(if (empty? (tl Keys))
                              (make-string "~A its test whether ~A ~A ~A" Verb (cond-words (nth 2 (hd Ds))) Dir Whom)
                              (make-string "~A ~A of its tests ~A ~A" Verb (length Keys) Dir Whom))]))

(define inside?
  X D -> (or (holds? X (nth 3 D)) (holds? X (nth 4 D))))

(define holds?
  X X -> true
  X [Y | Ys] -> (or (holds? X Y) (holds? X Ys))
  _ _ -> false)

(define kinds-match?
  A A -> true
  A B -> (and (element? A ["if" "cond" "guard"]) (element? B ["if" "cond" "guard"])))

\\ [Unmatched Bs], those of Hs whose key no decision of Bs has, and the Bs left.
(define match-exact
  [] Bs Left Pairs -> [(reverse Left) Bs (reverse Pairs)]
  [H | Hs] Bs Left Pairs ->
    (let B (first-match (/. B (and (kinds-match? (hd H) (hd B)) (= (nth 7 H) (nth 7 B)))) Bs)
      (if (empty? B) (match-exact Hs Bs [H | Left] Pairs) (match-exact Hs (remove-first (hd B) Bs) Left [[H (hd B)] | Pairs]))))

\\ A decision that tests as it did but gives another value, where both are values, not code.
(define value-change-sentences
  [[Kind Test Then Else "^" | _] [_ _ Then0 Else0 | _]] Me ->
    (append (if (value-swap? Then Then0) [(make-string "When ~A, ~A now gives ~A where it gave ~A." (cond-words Test) Me
                                                       (ticked (shown-form Then)) (ticked (shown-form Then0)))] [])
            (if (and (= Kind "if") (value-swap? Else Else0))
                [(make-string "Unless ~A, ~A now gives ~A where it gave ~A." (cond-words Test) Me
                              (ticked (shown-form Else)) (ticked (shown-form Else0)))]
                []))
    where (element? Kind ["if" "cond"])
  _ _ -> [])

(define value-swap?
  X Y -> (and (not (= X Y)) (literal? X) (literal? Y)))

\\ [Changed New Gone]: [H B] pairs that share most of what they test, the Hs left and the Bs left.
(define match-shared
  [] Bs Changed New -> [(reverse Changed) (reverse New) Bs]
  [H | Hs] Bs Changed New ->
    (let B (most-shared H Bs [] 0)
      (if (empty? B) (match-shared Hs Bs Changed [H | New])
          (match-shared Hs (remove-first B Bs) [[H B] | Changed] New))))

\\ [Changed New Gone], pairing those of Hs and Bs of one kind whose branches and Arg are the same.
(define match-branches
  [] Bs Changed New -> [Changed (reverse New) Bs]
  [H | Hs] Bs Changed New ->
    (let B (first-match (/. B (and (= (hd H) (hd B)) (= (nth 3 H) (nth 3 B)) (= (nth 4 H) (nth 4 B)) (= (nth 5 H) (nth 5 B)))) Bs)
      (if (empty? B) (match-branches Hs Bs Changed [H | New])
          (match-branches Hs (remove-first (hd B) Bs) (append Changed [[H (hd B)]]) New))))

(define most-shared
  _ [] Best _ -> Best
  H [B | Bs] Best N -> (let K (length (intersection (nth 8 H) (nth 8 B)))
                         (if (and (> K N) (kinds-match? (hd H) (hd B))) (most-shared H Bs B K) (most-shared H Bs Best N))))

(define first-match
  _ [] -> []
  F [X | _] -> [X] where (F X)
  F [_ | Xs] -> (first-match F Xs))

(define remove-first
  _ [] -> []
  X [X | Ys] -> Ys
  X [Y | Ys] -> [Y | (remove-first X Ys)])

\\ A decision the change adds: an if whose branches are plain values, as the argument of a call, as the
\\ value it gives; another if or cond, with what each branch does; a guard, with its clause; a handler.
(define new-decision-sentence
  [Kind Test Then Else Arg Scope | _] Ix Me ->
    (cases (and (= Kind "if") (not (= Arg "")) (notable? Arg Ix) (simple? Scope Ix Then) (simple? Scope Ix Else))
             (make-string "~A now gives ~A ~A when ~A, else ~A." Me (name-said Arg) (ticked (shown-form Then))
                          (cond-words Test) (ticked (shown-form Else)))
           (= Kind "guard") (make-string "~A now requires ~A." (clause-ref Me Else) (cond-words Test))
           (= Kind "handler") (make-string "~A now ~A." Me (branch-text Scope Ix [trap-error Test Then]))
           true (let T (branch-text Scope Ix Then)
                     E (if (= Kind "if") (branch-text Scope Ix Else) "")
                  (cases (and (= T "") (= E "")) (make-string "~A now checks whether ~A." Me (cond-words Test))
                         (= E "") (make-string "When ~A, ~A now ~A." (cond-words Test) Me T)
                         (= T "") (make-string "Unless ~A, ~A now ~A." (cond-words Test) Me E)
                         true (make-string "When ~A, ~A now ~A; otherwise it ~A." (cond-words Test) Me T E)))))

\\ A decision that gains or loses some of what it tests.
(define changed-decision-sentence
  [H B] Ix Me -> (let Req (requirement (conjuncts-without H B) (conjuncts-without B H))
                      T (branch-text (nth 6 H) Ix (nth 3 H))
                   (cases (= (hd H) "guard") (make-string "~A now ~A." (clause-ref Me (nth 4 H)) Req)
                          (= T "") (make-string "~A now ~A in one of its tests." Me Req)
                          true (make-string "~A now ~A before it ~A." Me Req T))))

(define gone-decision-sentence
  [Kind Test Then Else _ Scope | _] Ix Me ->
    (cases (= Kind "guard") (make-string "~A no longer requires ~A." (clause-ref Me Else) (cond-words Test))
           (= Kind "handler") (let A (calls-text Scope Ix Test)
                                (if (= A "") (make-string "~A no longer handles an error." Me)
                                    (make-string "~A no longer handles an error where it ~A." Me A)))
           true (make-string "~A no longer checks whether ~A." Me (cond-words Test))))

\\ What of D's conjuncts E does not test.
(define conjuncts-without
  D E -> (let Keys (nth 8 E) (conj-without (nth 8 D) (nth 9 D) Keys)))

(define conj-without
  [] [] _ -> []
  [K | Ks] [C | Cs] Keys -> (conj-without Ks Cs Keys) where (element? K Keys)
  [_ | Ks] [C | Cs] Keys -> [C | (conj-without Ks Cs Keys)])

(define requirement
  [[element? X L1]] [[element? X L2]] -> (let A (difference (listed L1) (listed L2)) R (difference (listed L2) (listed L1))
                                           (join " and " (append (if (empty? A) [] [(make-string "also accepts ~A for ~A" (listing (map (fn ticked) A)) (code X))])
                                                                 (if (empty? R) [] [(make-string "no longer accepts ~A for ~A" (listing (map (fn ticked) R)) (code X))]))))
    where (and (cons? (listed L1)) (cons? (listed L2)))
  Gained [] -> (cn "also requires " (conds-words Gained))
  [] Lost -> (cn "no longer requires " (conds-words Lost))
  Gained Lost -> (make-string "requires ~A instead of ~A" (conds-words Gained) (conds-words Lost)))

(define conds-words
  Cs -> (listing (map (fn cond-part) Cs)))

\\ What a branch does: the definitions it calls, an error it raises, what a handler in it does; a plain
\\ value it gives; "" where it calls none.
(define branch-text
  Scope Ix [trap-error X H] -> (let A (calls-text Scope Ix X) B (calls-text Scope Ix H)
                                 (make-string "~A under a handler that ~A" (if (= A "") "runs code" A)
                                              (if (= B "") "gives a value" B)))
  Scope Ix E -> (calls-text Scope Ix E) where (cons? E)
  _ _ E -> (make-string "gives ~A" (ticked (shown-form E))))

(define calls-text
  Scope Ix E -> (let Cs (callees Scope Ix E)
                     Raises (any? (/. C (element? (hd C) ["error" "simple-error"])) Cs)
                     Named (filter (/. C (not (element? (hd C) ["error" "simple-error"]))) Cs)
                  (join " and " (append (if (empty? Named) [] [(cn "calls " (listing (in-order (fn call-said) Named)))])
                                        (if Raises ["raises an error"] [])))))

(define simple?
  Scope Ix E -> (or (not (cons? E)) (and (empty? (callees Scope Ix E)) (<= (length (explode (shown-form E))) 24))))

\\ A call as said: of the definition that makes it, again, with the values it gives as they are for the
\\ parameters of its first clause.
(define call-said
  [N Args] -> (let Self (assoc N (value *self*))
                (if (and (cons? Self) (= N (value *owner*)))
                    (cn (name-said N) (cn " again" (literal-note (tl Self) Args)))
                    (name-said N))))

(define literal-note
  Ps As -> (let Pairs (literal-pairs Ps As)
             (if (empty? Pairs) ""
                 (cn ", with " (listing (map (/. P (make-string "~A for ~A" (ticked (shown-form (hd (tl P)))) (ticked (str (hd P))))) Pairs)))))
    where (= (length Ps) (length As))
  _ _ -> "")

(define literal-pairs
  [] [] -> []
  [P | Ps] [A | As] -> [[P A] | (literal-pairs Ps As)] where (and (variable? P) (literal? A))
  [_ | Ps] [_ | As] -> (literal-pairs Ps As))

(define literal?
  X -> (or (boolean? X) (number? X) (string? X) (and (symbol? X) (not (variable? X)))))

\\ The definitions a form calls, in order, each once: [Name Args] for its first call, Name qualified;
\\ only names some definition has at either side, and error and simple-error.
(define callees
  Scope Ix E -> (reverse (callees-in Scope Ix E [])))

(define callees-in
  Scope Ix [F X] Acc -> (add-callee (qualify X Scope) [] Ix Acc) where (and (element? F [fn function]) (symbol? X))
  Scope Ix [H | Args] Acc -> (callees-list Scope Ix Args (add-callee (qualify H Scope) Args Ix Acc))
    where (and (symbol? H) (not (variable? H)))
  Scope Ix [X | Xs] Acc -> (callees-list Scope Ix [X | Xs] Acc)
  _ _ _ Acc -> Acc)

(define callees-list
  _ _ [] Acc -> Acc
  Scope Ix [X | Xs] Acc -> (callees-list Scope Ix Xs (callees-in Scope Ix X Acc))
  _ _ _ Acc -> Acc)

(define add-callee
  N _ _ Acc -> Acc where (any? (/. C (= (hd C) N)) Acc)
  N Args Ix Acc -> [[N Args] | Acc] where (notable? N Ix)
  _ _ _ Acc -> Acc)

(define notable?
  N _ -> false where (special-name? N)
  N [H B | _] -> (or (element? N ["error" "simple-error"]) (has? (ix-defined H) N) (has? (ix-defined B) N)))

(define special-name?
  N -> (element? N ["if" "let" "cond" "cases" "and" "or" "do" "lambda" "/." "freeze" "trap-error" "where"]))

\\ A condition in words where its form is a common one, else as written.
(define cond-words
  [and | Xs] -> (join " and " (map (fn cond-part) Xs))
  [or | Xs] -> (join " or " (map (fn cond-part) Xs))
  [not [= A B]] -> (make-string "~A is not ~A" (code A) (code B))
  [not [element? A L]] -> (make-string "~A is not ~A" (code A) (alternatives L)) where (short-listed? L)
  [not [empty? A]] -> (make-string "~A is not empty" (code A))
  [not X] -> (cn "not " (cond-part X))
  [= A B] -> (make-string "~A is ~A" (code A) (code B))
  [element? A L] -> (make-string "~A is ~A" (code A) (alternatives L)) where (short-listed? L)
  [empty? A] -> (make-string "~A is empty" (code A))
  [Op A B] -> (make-string "~A ~A ~A" (code A) Op (code B)) where (element? Op [> < >= <=])
  X -> (code X))

(define cond-part
  [and | Xs] -> (make-string "(~A)" (cond-words [and | Xs]))
  [or | Xs] -> (make-string "(~A)" (cond-words [or | Xs]))
  X -> (cond-words X))

(define code
  X -> (ticked (shown-form X)))

(define short-listed?
  L -> (let S (listed L) (and (cons? S) (<= (length S) 4) (= (length S) (cons-count L)))))

(define cons-count
  [cons _ Rest] -> (+ 1 (cons-count Rest))
  _ -> 0)

(define alternatives
  L -> (or-listing (map (fn ticked) (listed L))))

(define or-listing
  [X] -> X
  [X Y] -> (make-string "~A or ~A" X Y)
  [X | Xs] -> (make-string "~A, ~A" X (or-listing Xs)))

\\ Doing the same as before

\\ Whether a changed member's forms are the same as before once the definitions the change adds and
\\ removes that are plain enough are put in their place, and their variables are named in order.
(define same-behaviour?
  M Ms -> (let Added (inlinable (filter (/. A (= (m-status A) "added")) Ms) (fn m-hsrc))
               Removed (inlinable (filter (/. A (= (m-status A) "removed")) Ms) (fn m-bsrc))
            (= (map (/. X (alpha (put-in Added (last-of (hd X)) (entry-form (hd X)) 3))) (m-hsrc M))
               (map (/. X (alpha (put-in Removed (last-of (hd X)) (entry-form (hd X)) 3))) (m-bsrc M)))))

(define same-sentence
  M Ms Me -> (let Added (inlinable (filter (/. A (= (m-status A) "added")) Ms) (fn m-hsrc))
                  Through (filter (/. D (occurs-call? (hd D) (m-scope M) (map (/. X (entry-form (hd X))) (m-hsrc M)))) Added)
               (if (empty? Through)
                   (make-string "~A does the same as before, its variables renamed." Me)
                   (make-string "~A does the same as before, through ~A." Me (listing (map (/. D (name-said (hd D))) Through))))))

(define occurs-call?
  N Scope [H | Args] -> true where (and (symbol? H) (not (variable? H)) (= (qualify H Scope) N))
  N Scope [X | Xs] -> (any? (/. Y (occurs-call? N Scope Y)) [X | Xs])
  _ _ _ -> false)

\\ The definitions among Ms that can be put in a call's place: [Name Params Body] of a define of one
\\ clause, without a guard, whose patterns are variables, that does not call itself.
(define inlinable
  Ms Side -> (mapcan (/. M (inlinable-def (m-name M) (first-form (Side M)))) Ms))

(define inlinable-def
  Name Form -> (let C (raw-clauses Form)
                 (if (and (define-form? Form) (= (length C) 1) (empty? (nth 3 (hd C)))
                          (every? (fn variable?) (hd (hd C))) (not (holds? (hd (tl Form)) (tl (tl Form)))))
                     [[Name (hd (hd C)) (nth 2 (hd C))]]
                     [])))

\\ Form with each call of one of Defs in its place, its parameters given the call's arguments, N deep.
(define put-in
  _ _ Form 0 -> Form
  Defs Scope [H | Args] N -> (let D (inline-def (qualify H Scope) (length Args) Defs)
                                  In (map (/. X (put-in Defs Scope X N)) Args)
                               (if (empty? D) [H | In] (put-in Defs Scope (substitute (hd D) In (hd (tl D))) (- N 1))))
    where (and (symbol? H) (not (variable? H)))
  Defs Scope [X | Xs] N -> (map (/. Y (put-in Defs Scope Y N)) [X | Xs])
  _ _ X _ -> X)

(define inline-def
  _ _ [] -> []
  N K [[N Ps B] | _] -> [Ps B] where (= (length Ps) K)
  N K [_ | Ds] -> (inline-def N K Ds))

(define substitute
  Ps As X -> (let P (place-of X Ps 1) (if (= P 0) X (nth P As))) where (variable? X)
  Ps As [X | Xs] -> (map (/. Y (substitute Ps As Y)) [X | Xs])
  _ _ X -> X)

(define place-of
  _ [] _ -> 0
  X [X | _] N -> N
  X [_ | Ys] N -> (place-of X Ys (+ N 1)))

\\ A form with its variables named V1, V2 ... in the order they first show.
(define alpha
  Form -> (hd (alpha-in Form [])))

(define alpha-in
  X Names -> (let K (place-of X Names 1)
               (if (= K 0)
                   [(alpha-var (+ 1 (length Names))) (append Names [X])]
                   [(alpha-var K) Names]))
    where (variable? X)
  [X | Xs] Names -> (let A (alpha-in X Names)
                         B (alpha-in Xs (hd (tl A)))
                      [[(hd A) | (hd B)] (hd (tl B))])
  X Names -> [X Names])

(define alpha-var
  K -> (intern (cn "V" (str K))))

\\ C: the conditions a function's ifs test, gained and lost, as its tokens write them.
(define c-test-phrases
  M -> (let H (c-tests (first-form (m-hsrc M))) B (c-tests (first-form (m-bsrc M)))
            Gained (dedupe (filter (/. T (not (element? T B))) H))
            Lost (dedupe (filter (/. T (not (element? T H))) B))
         (append (if (empty? Gained) [] [(cn "now tests " (capped-listing (map (fn ticked) Gained) 4))])
                 (if (empty? Lost) [] [(cn "no longer tests " (capped-listing (map (fn ticked) Lost) 4))]))))

(define c-tests
  T -> (c-tests-in (byte-split T [32]) []) where (string? T)
  _ -> [])

(define c-tests-in
  [] Acc -> (reverse Acc)
  ["if" "(" | Ts] Acc -> (let R (c-paren Ts 1 []) (c-tests-in (tl R) [(c-joined (hd R) "") | Acc]))
  [_ | Ts] Acc -> (c-tests-in Ts Acc))

\\ [Tokens | Rest]: the tokens up to the parenthesis that closes one open D deep, and those after it.
(define c-paren
  [] _ Acc -> [(reverse Acc)]
  [")" | Ts] 1 Acc -> [(reverse Acc) | Ts]
  [")" | Ts] D Acc -> (c-paren Ts (- D 1) [")" | Acc])
  ["(" | Ts] D Acc -> (c-paren Ts (+ D 1) ["(" | Acc])
  [T | Ts] D Acc -> (c-paren Ts D [T | Acc]))

\\ Tokens as C is written: no space inside parentheses and brackets, around -> and ., or after !.
(define c-joined
  [] Prev -> ""
  [T | Ts] Prev -> (cn (if (or (= Prev "") (element? Prev ["(" "[" "!" "->" "." "~"])
                               (element? T [")" "]" "," "->" "." "["])
                               (and (= T "(") (c-word? Prev)))
                           T
                           (cn " " T))
                       (c-joined Ts T)))

(define c-word?
  S -> (let B (shen-jit.u8 S 0) (or (= B 95) (and (>= B 65) (<= B 90)) (and (>= B 97) (<= B 122)))))

\\ The pieces of S between bytes of Bs, none empty.
(define byte-split
  S Bs -> (byte-split-from S Bs 0 0 (shen-jit.bytes-length S) []))

(define byte-split-from
  S Bs Start I N Acc -> (reverse (piece-add S Start I Acc)) where (>= I N)
  S Bs Start I N Acc -> (byte-split-from S Bs (+ I 1) (+ I 1) N (piece-add S Start I Acc)) where (element? (shen-jit.u8 S I) Bs)
  S Bs Start I N Acc -> (byte-split-from S Bs Start (+ I 1) N Acc))

(define piece-add
  S Start I Acc -> (if (> I Start) [(shen-jit.bytes->string S Start (- I Start)) | Acc] Acc))

\\ What a member now may do through what it calls, and no longer may.
(define effect-phrases
  M -> (let P (effect-pairs "changed" (m-name M))
         (if (empty? P) []
             (let O (hd (tl (hd P)))
               (append (map (/. E (effect-phrase "now may" E)) (field O "gained"))
                       (map (/. E (effect-phrase "no longer may" E)) (field O "lost")))))))

\\ What a binding now gives the C it names, where that is another number of arguments, and what the C
\\ takes where that differs.
(define binding-phrases
  M Ix -> [] where (not (and (binding-kind? (m-kind M)) (cons? (m-head M)) (cons? (m-base M))))
  M Ix -> (mapcan (/. C (let Given (call-counts C (m-head M))
                              Was (call-counts C (m-base M))
                              Wrong (filter (/. W (= (field W "name") C)) (binding-arity-wrong (hd Ix) (m-head M)))
                           (if (or (empty? Given) (empty? Was) (= (hd Given) (hd Was))) []
                               [(make-string "now gives `~A` ~A ~A, not ~A~A" (name-local C) (hd Given) (plural (hd Given) "argument")
                                             (hd Was)
                                             (if (empty? Wrong) "" (make-string ", where it takes ~A" (field (hd Wrong) "takes"))))])))
                  (bound-c (hd Ix) (m-head M))))

(define binding-arity-wrong
  Ix R -> (let W (wrong-arity Ix R) (if (empty? W) [] (hd (tl (hd W))))))

\\ The globals, properties and fields of the VM a changed definition now writes or reads, or no longer
\\ does where it calls nothing new that may do so in its place, as a helper given the name does.
(define data-phrases
  M -> [] where (or (empty? (m-head M)) (empty? (m-base M)))
  M -> (let W (rec-writes (m-head M)) WO (rec-writes (m-base M))
            R (rec-reads (m-head M)) RO (rec-reads (m-base M))
            Same (empty? (difference (rec-calls (m-head M)) (rec-calls (m-base M))))
         (append (data-phrase "now writes " (difference W WO))
                 (if Same (data-phrase "no longer writes " (difference WO W)) [])
                 (data-phrase "now reads " (difference R RO))
                 (if Same (data-phrase "no longer reads " (difference RO R)) []))))

(define data-phrase
  Verb Fs -> (let Named (filter (fn data-named?) Fs)
               (if (empty? Named) [] [(cn Verb (capped-listing (map (fn data-said) Named) 4))])))

\\ Whether a fact names its data, not a variable that holds the name.
(define data-named?
  F -> (not (variable? (intern (drop 7 F)))) where (starts-with? "global " F)
  F -> (not (variable? (intern (drop 9 F)))) where (starts-with? "property " F)
  _ -> true)

(define data-said
  F -> (ticked (drop 7 F)) where (starts-with? "global " F)
  F -> (cn "the property " (ticked (drop 9 F))) where (starts-with? "property " F)
  F -> (ticked (drop 6 F)) where (starts-with? "field " F)
  F -> (ticked F))

(define effect-phrase
  Lead E -> (let T (field E "through")
              (make-string "~A ~A~A" Lead (field E "effect")
                           (if (empty? T) "" (cn ", through " (capped-listing (map (fn ticked) T) 3))))))

\\ The author's words

\\ The commit message as [Subject Paragraphs]: of one commit, its subject and the paragraphs blank lines
\\ part, each in one line; of several, each line, as change-map-gather.shen writes their subjects.
(define message-parts
  Text -> (let Ls (text-lines Text)
            (cases (empty? (filter (/. L (not (= (trimmed L) ""))) Ls)) ["" []]
                   (or (empty? (tl Ls)) (= (trimmed (hd (tl Ls))) "")) [(trimmed (hd Ls)) (paragraphs (tl Ls) "" [])]
                   true ["" (filter (/. L (not (= L ""))) (map (fn trimmed) Ls))])))

(define paragraphs
  [] P Acc -> (reverse (run-add P Acc))
  [L | Ls] P Acc -> (paragraphs Ls "" (run-add P Acc)) where (= (trimmed L) "")
  [L | Ls] P Acc -> (paragraphs Ls (joined P (trimmed L)) Acc))

(define run-add
  "" Acc -> Acc
  Run Acc -> [Run | Acc])

(define joined
  "" B -> B
  A B -> (cn A (cn " " B)))

\\ The words of a text as names may be written in it: past spaces, parentheses, brackets, quotes and
\\ punctuation but - ? ! and ., and without the full stops that end them.
(define plain-words
  S -> (mapcan (/. W (let T (before-dots W) (if (= T "") [] [T])))
               (byte-split S [32 9 10 13 40 41 44 59 58 34 96 39 91 93])))

(define before-dots
  W -> (let N (shen-jit.bytes-length W) J (dots-end W N) (shen-jit.bytes->string W 0 J)))

(define dots-end
  _ 0 -> 0
  W J -> (dots-end W (- J 1)) where (= (shen-jit.u8 W (- J 1)) 46)
  _ J -> J)

\\ The group a paragraph names most members of, by number from 1; 0 for none.
(define owner-of
  Words Groups -> (best-owner Words Groups 1 0 0))

(define best-owner
  _ [] _ Best _ -> Best
  Words [G | Gs] I Best N -> (let K (length (filter (/. Name (element? Name Words)) (group-names G)))
                               (if (> K N) (best-owner Words Gs (+ I 1) I K) (best-owner Words Gs (+ I 1) Best N))))

(define group-names
  Ms -> (filter (/. N (> (shen-jit.bytes-length N) 2))
                (dedupe (mapcan (/. M (if (= (m-kind M) "") [] [(rec-local (m-rec M)) (m-name M)])) Ms))))

\\ What the change adds to the comments of members: of one it changes, the sentences of its comments
\\ that are new; of one it adds, all of them; [obj ["name" N] ["status" S] ["text" T]] each.
(define comment-quotes
  Ms -> (mapcan (/. M (let T (new-comment M)
                        (if (= T "") [] [[obj ["name" (m-local M)] ["status" (m-status M)] ["text" T]]])))
                Ms))

(define new-comment
  M -> "" where (element? (m-status M) ["removed" "moved"])
  M -> (let Base (if (= (m-status M) "added") [] (comment-sentences (m-old M)))
         (join " " (filter (/. S (not (element? S Base))) (comment-sentences (m-new M))))))

\\ The sentences of a text's comments, each run of comment lines one text: Shen's \\ lines and \* *\
\\ blocks, C's // lines and /* */ blocks.
(define comment-sentences
  Text -> (mapcan (fn sentences-of) (comment-runs (text-lines Text) "" [] false)))

(define comment-runs
  [] Run Acc _ -> (reverse (run-add Run Acc))
  [L | Ls] Run Acc Block -> (let C (comment-text (trimmed L) Block)
                              (cases (empty? C) (comment-runs Ls "" (run-add Run Acc) false)
                                     (wordless? (hd C)) (comment-runs Ls "" (run-add Run Acc) (hd (tl C)))
                                     true (comment-runs Ls (joined Run (hd C)) Acc (hd (tl C))))))

\\ Whether a comment's line has no letter or digit, as a rule of dashes has.
(define wordless?
  S -> (not (any? (/. B (or (and (>= B 48) (<= B 57)) (and (>= B 65) (<= B 90)) (and (>= B 97) (<= B 122)) (> B 127)))
                  (bytes-of S 0 (shen-jit.bytes-length S)))))

(define bytes-of
  _ I N -> [] where (>= I N)
  S I N -> [(shen-jit.u8 S I) | (bytes-of S (+ I 1) N)])

\\ [Text InBlock] for a line of a comment, InBlock whether a block goes on past it; [] for another line.
(define comment-text
  T true -> (let S (if (and (starts2? T 42 32) (not (ends2? T 42 47))) (bytes-from T 1) T) (block-end S))
  T _ -> [(squeezed (bytes-from T 2)) false] where (or (starts2? T 92 92) (starts2? T 47 47))
  T _ -> (block-end (bytes-from T 2)) where (or (starts2? T 47 42) (starts2? T 92 42))
  _ _ -> [])

(define block-end
  S -> [(squeezed (bytes-upto S (- (shen-jit.bytes-length S) 2))) false] where (or (ends2? S 42 47) (ends2? S 42 92))
  S -> [(squeezed S) true])

\\ S with each run of blanks one space, and none at its ends.
(define squeezed
  S -> (join " " (byte-split S [32 9 13])))

(define starts2?
  S A B -> (and (>= (shen-jit.bytes-length S) 2) (= (shen-jit.u8 S 0) A) (= (shen-jit.u8 S 1) B)))

(define ends2?
  S A B -> (let N (shen-jit.bytes-length S) (and (>= N 2) (= (shen-jit.u8 S (- N 2)) A) (= (shen-jit.u8 S (- N 1)) B))))

(define bytes-from
  S K -> (shen-jit.bytes->string S K (- (shen-jit.bytes-length S) K)))

(define bytes-upto
  S K -> (shen-jit.bytes->string S 0 K))

\\ A text's sentences, each ending at a full stop before a space or the end.
(define sentences-of
  S -> (filter (/. X (not (= X ""))) (map (fn trimmed) (sentence-split S 0 0 (shen-jit.bytes-length S) []))))

(define sentence-split
  S Start I N Acc -> (reverse (run-add (shen-jit.bytes->string S Start (- N Start)) Acc)) where (>= I N)
  S Start I N Acc -> (sentence-split S (+ I 1) (+ I 1) N [(shen-jit.bytes->string S Start (- (+ I 1) Start)) | Acc])
    where (and (= (shen-jit.u8 S I) 46) (< (+ I 1) N) (= (shen-jit.u8 S (+ I 1)) 32))
  S Start I N Acc -> (sentence-split S Start (+ I 1) N Acc))

\\ A changed arity, with the parameters a define's first clause gains, and a changed type.
(define arity-phrases
  M -> (let I (rec-iface (m-head M)) J (rec-iface (m-base M))
         (if (or (empty? I) (empty? J)) []
             (append (if (and (number? (hd I)) (number? (hd J)) (not (= (hd I) (hd J))))
                         (let K (- (hd I) (hd J))
                           [(if (> K 0)
                                (make-string "takes ~A more ~A~A" (count-word K) (plural K "argument") (params-text (added-params M K)))
                                (make-string "takes ~A ~A fewer" (count-word (- 0 K)) (plural (- 0 K) "argument")))])
                         [])
                     (if (or (= (hd (tl I)) (hd (tl J))) (= (hd (tl I)) "") (= (hd (tl J)) "")) [] ["has another type"])))))

(define arity-changed?
  M -> (let I (rec-iface (m-head M)) J (rec-iface (m-base M))
         (and (cons? I) (cons? J) (not (= (hd I) (hd J))))))

(define params-text
  [] -> ""
  Names -> (cn ", " (listing (map (fn ticked) Names))))

\\ The patterns a define's first clause gains, where it only gains K.
(define added-params
  M K -> (let Ops (diff (first-patterns (first-form (m-bsrc M))) (first-patterns (first-form (m-hsrc M))))
              Added (mapcan (/. Op (if (= (hd Op) "added") [(hd (tl Op))] [])) Ops)
           (if (and (= (length Added) K) (every? (/. Op (element? (hd Op) ["same" "added"])) Ops)) Added [])))

(define first-form
  [] -> []
  [X | _] -> (entry-form (hd X)))

(define first-patterns
  [Head _ | Rest] -> (map (fn shown-form) (patterns-until (tl (signature-split Rest))))
    where (and (symbol? Head) (element? (str Head) ["define" "defmacro"]))
  _ -> [])

(define patterns-until
  [] -> []
  [X | _] -> [] where (and (symbol? X) (element? (str X) ["->" "<-"]))
  [X | Xs] -> [X | (patterns-until Xs)])

\\ How a changed member's body changes: clauses or forms gained or lost, and which changed, but where
\\ its arity changed, which all its clauses' patterns show.
(define shape-phrases
  M -> (let Kind (m-kind M)
            HF (map (/. X (entry-form (hd X))) (m-hsrc M))
            BF (map (/. X (entry-form (hd X))) (m-bsrc M))
         (shape-of Kind HF BF M)))

(define shape-of
  Kind [H | _] [B | _] M -> (let NC (clauses-of H) (ops-phrases (diff (clauses-of B) NC) (length NC) "clause" (arity-changed? M)))
    where (element? Kind ["define" "defmacro"])
  "defun" [[_ _ _ New] | _] [[_ _ _ Old] | _] _ ->
    (if (and (cond-form? New) (cond-form? Old))
        (ops-phrases (diff (map (fn shown-form) (tl Old)) (map (fn shown-form) (tl New))) (length (tl New)) "cond clause" false)
        ["changes its body"])
  "function" _ _ M -> (let New (text-lines (m-new M))
                           Ops (diff (text-lines (m-old M)) New)
                           Made (length (filter (/. Op (element? (hd Op) ["added" "changed"])) Ops))
                           Lost (length (filter (/. Op (= (hd Op) "removed")) Ops))
                        (cases (> (* 5 Made) (* 4 (length New))) ["is mostly rewritten"]
                               (> Made 0) [(make-string "changes ~A of its ~A lines" Made (length New))]
                               (> Lost 0) [(make-string "loses ~A ~A" (count-word Lost) (plural Lost "line"))]
                               true []))
  "" _ _ M -> (let Gained (difference (header-symbols (m-head M)) (header-symbols (m-base M)))
                  Lost (difference (header-symbols (m-base M)) (header-symbols (m-head M)))
               (append (if (empty? Gained) [] [(cn "gains " (capped-listing (map (fn ticked) Gained) 6))])
                       (if (empty? Lost) [] [(cn "loses " (capped-listing (map (fn ticked) Lost) 6))])))
    where (header-key? (rec-key (m-rec M)))
  "" HF BF _ -> (ops-phrases (diff (map (fn shown-form) BF) (map (fn shown-form) HF)) (length HF) "form" false)
  _ _ _ _ -> [])

(define ops-phrases
  Ops Count Word Quiet ->
    (let Added (length (filter (/. Op (= (hd Op) "added")) Ops))
         Removed (length (filter (/. Op (= (hd Op) "removed")) Ops))
         Changed (changed-places Ops 1)
      (append (size-phrase Added Removed Word)
              (if (or Quiet (empty? Changed)) [] [(places-phrase Changed Count Word)]))))

(define size-phrase
  0 0 _ -> []
  A 0 W -> [(make-string "has ~A more ~A" (count-word A) (plural A W))]
  0 R W -> [(make-string "has ~A ~A fewer" (count-word R) (plural R W))]
  A R W -> [(make-string "gains ~A ~A and loses ~A" (count-word A) (plural A W) (count-word R))])

(define changed-places
  [] _ -> []
  [["removed" _] | Ops] N -> (changed-places Ops N)
  [["changed" O New] | Ops] N -> [[N (what-changed O New)] | (changed-places Ops (+ N 1))]
  [_ | Ops] N -> (changed-places Ops (+ N 1)))

(define places-phrase
  [_] 1 "clause" -> "changes its body"
  [_] 1 _ -> "changes"
  [[N What]] _ Word -> (let Part (single-part What)
                         (if (= Part "") (make-string "changes ~A ~A" Word N) (make-string "changes ~A ~A's ~A" Word N Part)))
  Places _ Word -> (make-string "changes ~A ~A" (plural 2 Word) (listing (map (/. P (str (hd P))) Places)))
    where (<= (length Places) 3)
  Places Count Word -> (make-string "changes ~A of its ~A ~A" (length Places) Count (plural 2 Word)))

(define single-part
  "body changed" -> "body"
  "guard changed" -> "guard"
  "patterns changed" -> "patterns"
  _ -> "")

(define count-word
  1 -> "one"
  2 -> "two"
  3 -> "three"
  N -> (str N))

(define plural
  1 Word -> Word
  _ Word -> (cn Word "s"))

\\ What a changed member's calls do, [Facts Reshaped]: the members and other definitions it, or the
\\ members split from it, now call, those it no longer calls but through a definition the change adds,
\\ and the members it calls with other arguments where their arity stays, but those Named, which its
\\ decisions name; and, as reshaping, how many calls it now makes through definitions the change adds,
\\ where none holds its old code, which says more.
(define call-changes
  A Parts Ms Ix Named ->
    (let HeadIx (hd Ix) BaseIx (hd (tl Ix))
         Unit [A | Parts]
         UnitKeys (map (fn m-key) Unit)
         Others (filter (/. B (not (element? (m-key B) UnitKeys))) Ms)
         In (/. R B (calls-name? R (call-name B)))
         InHead (/. B (any? (/. U (In (m-head U) B)) Unit))
         CallsNew (dedupe (mapcan (/. U (calls-of HeadIx (m-head U))) Unit))
         CallsOld (calls-of BaseIx (m-base A))
         Moved (moved HeadIx BaseIx (difference CallsOld CallsNew) (difference CallsNew CallsOld))
         MovedCalls (mapcan (/. V (hd (tl V))) Moved)
         Vias (if (cons? Parts) [] (map (fn hd) Moved))
         GoneIn (filter (/. B (and (In (m-base A) B) (not (InHead B)) (not (element? (m-name B) MovedCalls)))) Others)
         Otherwise (filter (/. B (and (In (m-head A) B) (In (m-base A) B) (not (arity-changed? B)) (not (element? (m-name B) Named))
                                      (not (= (member-sites (m-hsrc A) (call-name B)) (member-sites (m-bsrc A) (call-name B))))))
                           Others)
         NewIn (filter (/. B (and (InHead B) (not (In (m-base A) B)) (not (element? (m-name B) (append Named Vias))))) Others)
         Regiven (filter (/. B (and (In (m-head A) B) (In (m-base A) B) (arity-changed? B) (not (element? (m-name B) Named))
                                    (not (= (call-counts (call-name B) (m-head A)) (call-counts (call-name B) (m-base A))))))
                         Others)
         Names (map (fn m-name) Ms)
         NewOut (difference (difference (difference (difference CallsNew CallsOld) Names) Named) Vias)
         GoneOut (difference (difference (difference CallsOld CallsNew) Names) MovedCalls)
         Said (/. Ns (in-order (fn name-said) (dedupe Ns)))
      [(append (if (and (empty? NewIn) (empty? NewOut)) []
                   [(cn "now calls " (capped-listing (Said (append (map (fn m-name) NewIn) NewOut)) 5))])
               (if (and (empty? GoneIn) (empty? GoneOut)) []
                   [(cn "no longer calls " (capped-listing (Said (append (map (fn m-name) GoneIn) GoneOut)) 5))])
               (if (empty? Otherwise) []
                   [(make-string "calls ~A with other arguments" (listing (Said (map (fn m-name) Otherwise))))])
               (if (> (arity-gain A) 0) [] (mapcan (/. B (regiven-phrase B A)) Regiven)))
       (if (or (cons? Parts) (empty? Moved)) []
           [(make-string "moves ~A of its calls into ~A" (length MovedCalls) (listing (Said (map (fn hd) Moved))))])]))

\\ A name as a part says it: without its namespace, or a static C function's without its file.
\\ What a caller now gives a member whose arity changes: as many more arguments or fewer; not said of a
\\ caller that takes more itself, as its own arity says where they go.
(define regiven-phrase
  B A -> (let New (call-counts (call-name B) (m-head A))
              Old (call-counts (call-name B) (m-base A))
           (if (or (empty? New) (empty? Old) (= (hd New) (hd Old))) []
               (let D (- (hd New) (hd Old))
                 [(make-string "now gives ~A ~A ~A" (name-said (m-name B))
                               (count-word (if (> D 0) D (- 0 D)))
                               (if (> D 0) (plural D "more argument") (cn (plural (- 0 D) "argument") " fewer")))]))))

(define name-local
  N -> (c-local N) where (element? "#" (explode N))
  N -> ((local (namespace-of N)) N))

(define capped-listing
  Xs N -> (listing Xs) where (<= (length Xs) N)
  Xs N -> (make-string "~A and ~A others" (join ", " (take (- N 1) Xs)) (- (length Xs) (- N 1))))

\\ Sentences that say the same of several said once, every verb plural: "`a`, `b` and `c` each take one
\\ more argument".
(define merge-sentences
  [] -> []
  [["text" S] | Items] -> [S | (merge-sentences Items)]
  [["say" Subject Phrases] | Items] ->
    (let Many (map (fn plural-verb) Phrases)
         Fits (every? (/. P (not (= P ""))) Many)
         Same (if Fits (filter (/. I (and (= (hd I) "say") (= (nth 3 I) Phrases))) Items) [])
         Rest (if (empty? Same) Items (filter (/. I (not (and (= (hd I) "say") (= (nth 3 I) Phrases)))) Items))
         Subjects (dedupe [Subject | (map (/. I (nth 2 I)) Same)])
      [(if (empty? (tl Subjects))
           (make-string "~A ~A." Subject (listing Phrases))
           (make-string "~A ~A~A." (capped-listing Subjects 10)
                        (if (starts-with? "are " (hd Many)) "" "each ") (listing Many)))
       | (merge-sentences Rest)]))

\\ A phrase's first verb plural; "" where it has none of these.
(define plural-verb
  Phrase -> (plural-from Phrase [["takes " "take "] ["has " "have "] ["changes " "change "] ["changes" "change"]
                                 ["is " "are "] ["now calls " "now call "] ["no longer calls " "no longer call "]
                                 ["now gives " "now give "] ["now checks " "now check "] ["no longer checks " "no longer check "]
                                 ["no longer handles " "no longer handle "] ["now also requires " "now also require "]
                                 ["now requires " "now require "] ["now no longer requires " "now no longer require "]
                                 ["no longer has " "no longer have "] ["has a new " "have a new "] ["now takes " "now take "]
                                 ["now also accepts " "now also accept "] ["now also has " "now also have "] ["now has " "now have "] ["now no longer accepts " "now no longer accept "]
                                 ["leaves " "leave "] ["does " "do "]
                                 ["now tests " "now test "] ["now writes " "now write "] ["no longer writes " "no longer write "]
                                 ["now reads " "now read "] ["no longer reads " "no longer read "] ["no longer tests " "no longer test "]
                                 ["now may " "now may "] ["no longer may " "no longer may "]
                                 ["calls " "call "] ["gains " "gain "] ["loses " "lose "] ["moves " "move "]]))

(define plural-from
  _ [] -> ""
  Pred [[S P] | _] -> (cn P (drop (size S) Pred)) where (starts-with? S Pred)
  Pred [_ | More] -> (plural-from Pred More))

\\ A part of new code alone: what each file gains, and what of it nothing else in the part calls,
\\ which is how it is used.
(define new-code-sentences
  Ms Files Status ->
    (let Called (mapcan (/. M (map (fn m-key) (part-callees M Ms))) Ms)
         Entry (filter (/. M (and (not (= (m-kind M) "")) (not (element? (m-key M) Called)))) Ms)
      (append (map (/. F (let In (filter (/. M (= (m-file M) F)) Ms)
                              Defs (length (filter (/. M (not (= (m-kind M) ""))) In))
                              Forms (- (length In) Defs)
                              What (join " and " (append (counted Defs "definition" "definitions") (counted Forms "other form" "other forms")))
                           (if (= (Status F) "A")
                               (make-string "`~A` is new, with ~A." F What)
                               (make-string "`~A` gains ~A." F What))))
                   Files)
              (if (empty? Entry) []
                  [(make-string "What nothing else here calls: ~A." (capped-listing (dedupe (map (/. M (ticked (m-local M))) Entry)) 12))]))))

\\ The callers of the members that the change leaves alone; where there are none, those it changes
\\ elsewhere.
(define outside-text
  Ms Ix -> (let Known (nth 3 Ix)
                Names (map (fn m-name) Ms)
                Callers (dedupe-by-name (mapcan (/. M (if (empty? (m-head M)) [] (dict-get (ix-callers (hd Ix)) (m-name M) []))) Ms) [])
                Alone (filter (/. R (not (element? (rec-name R) Known))) Callers)
                Elsewhere (filter (/. R (and (element? (rec-name R) Known) (not (element? (rec-name R) Names)))) Callers)
                Tests (filter (/. R (starts-with? "tests" (rec-area R))) Alone)
                Code (filter (/. R (not (starts-with? "tests" (rec-area R)))) Alone)
                InTests (make-string "~A in tests" (length Tests))
             (cases (every? (/. M (= (m-status M) "removed")) Ms) ""
                    (and (empty? Code) (empty? Tests) (cons? Elsewhere))
                      (let Ours (filter (/. R (starts-with? "tests" (rec-area R))) Elsewhere)
                           Others (filter (/. R (not (starts-with? "tests" (rec-area R)))) Elsewhere)
                        (if (empty? Others)
                            "Called only by the change's own tests."
                            (make-string "Called only by what the change also changes: ~A~A."
                                         (capped-listing (dedupe (map (/. R (ticked (rec-local R))) Others)) 6)
                                         (if (empty? Ours) "" (make-string ", and ~A in its tests" (length Ours))))))
                    (and (empty? Code) (empty? Tests)) "Nothing the change leaves alone calls it."
                    (empty? Code) (make-string "Callers the change leaves alone: ~A." InTests)
                    true (make-string "Callers the change leaves alone: ~A~A." (capped-listing (dedupe (map (/. R (ticked (rec-local R))) Code)) 6)
                                      (if (empty? Tests) "" (cn ", and " InTests))))))

(define member-obj
  Splits Ix M ->
    (let From (assoc (m-key M) Splits)
      [obj ["name" (m-local M)] ["full" (m-name M)] ["kind" (m-kind M)] ["status" (m-status M)]
           ["file" (m-file M)]
           ["was" (if (and (cons? (m-head M)) (cons? (m-base M)) (not (= (rec-file (m-head M)) (rec-file (m-base M)))))
                      (rec-file (m-base M))
                      "")]
           ["line" (m-line M)] ["old" (m-old M)] ["new" (m-new M)]
           ["from" (if (empty? From) "" (hd (tl From)))]
           ["callers" (outside-text [M] Ix)]]))

\\ Sources

\\ Each entry of a file with its source and line: [Entry Text Line], a C function's text as read, a
\\ Shen form's from the file, with the comments above it; a form as the reader gave it where the file's
\\ forms are not as many as its entries.
(define with-sources
  _ unreadable -> []
  Path Entries -> (map (/. E [E (nth 8 (entry-body E)) 0]) Entries) where (c-file? Path)
  Path Entries -> (let Texts (sources Path Entries)
                    (if (empty? Texts)
                        (map (/. E [E (shown-form (entry-form E)) 0]) Entries)
                        (zip-sources Entries Texts))))

(define zip-sources
  [] _ -> []
  [E | Es] [[T L] | Ts] -> [[E T L] | (zip-sources Es Ts)])

(define sources
  Path Entries -> (let S (trap-error (read-file-as-string Path) (/. E ""))
                       Spans (scan-forms S 0 (shen-jit.bytes-length S) 0 [])
                    (if (= (length Spans) (length Entries)) (span-texts S Spans 0 1) [])))

\\ [From Start End] for each top-level form from I to N, as the reader takes them: comments and strings
\\ left out, a namespace's forms in its place; From where the text after the form before begins.
(define scan-forms
  S I N From Acc -> (reverse Acc) where (>= I N)
  S I N From Acc ->
    (let B (shen-jit.u8 S I)
      (cases (<= B 32) (scan-forms S (+ I 1) N From Acc)
             (comment-at? S I N) (scan-forms S (past-comment S I N) N From Acc)
             (= B 34) (scan-forms S (past-string S (+ I 1) N) N From Acc)
             (or (= B 41) (= B 93)) (scan-forms S (+ I 1) N From Acc)
             (or (= B 40) (= B 91))
               (let E (past-form S (+ I 1) N 1)
                 (if (namespace-at? S I N)
                     (scan-forms S E N E (append (reverse (namespace-forms S I E)) Acc))
                     (scan-forms S E N E [[From I E] | Acc])))
             true (let E (past-token S I N) (scan-forms S E N E [[From I E] | Acc])))))

(define comment-at?
  S I N -> (and (= (shen-jit.u8 S I) 92) (< (+ I 1) N) (element? (shen-jit.u8 S (+ I 1)) [42 92])))

(define past-comment
  S I N -> (past-line S (+ I 2) N) where (= (shen-jit.u8 S (+ I 1)) 92)
  S I N -> (past-block S (+ I 2) N))

(define past-line
  S I N -> N where (>= I N)
  S I N -> (+ I 1) where (= (shen-jit.u8 S I) 10)
  S I N -> (past-line S (+ I 1) N))

(define past-block
  S I N -> N where (>= (+ I 1) N)
  S I N -> (+ I 2) where (and (= (shen-jit.u8 S I) 42) (= (shen-jit.u8 S (+ I 1)) 92))
  S I N -> (past-block S (+ I 1) N))

(define past-string
  S I N -> N where (>= I N)
  S I N -> (+ I 1) where (= (shen-jit.u8 S I) 34)
  S I N -> (past-string S (+ I 1) N))

\\ Past the form open before I, D deep.
(define past-form
  S I N D -> N where (>= I N)
  S I N D -> (let B (shen-jit.u8 S I)
               (cases (comment-at? S I N) (past-form S (past-comment S I N) N D)
                      (= B 34) (past-form S (past-string S (+ I 1) N) N D)
                      (or (= B 40) (= B 91)) (past-form S (+ I 1) N (+ D 1))
                      (and (or (= B 41) (= B 93)) (= D 1)) (+ I 1)
                      (or (= B 41) (= B 93)) (past-form S (+ I 1) N (- D 1))
                      true (past-form S (+ I 1) N D))))

(define past-token
  S I N -> I where (>= I N)
  S I N -> I where (element? (shen-jit.u8 S I) [9 10 13 32 34 40 41 91 93])
  S I N -> (past-token S (+ I 1) N))

(define past-blank
  S I N -> I where (>= I N)
  S I N -> (past-blank S (+ I 1) N) where (<= (shen-jit.u8 S I) 32)
  S I N -> I)

(define namespace-at?
  S I N -> (and (< (+ I 17) N) (= (shen-jit.bytes->string S (+ I 1) 16) "shen.x.namespace") (<= (shen-jit.u8 S (+ I 17)) 32)))

\\ The forms of a namespace from I to E, past its name.
(define namespace-forms
  S I E -> (let After (past-token S (past-blank S (+ I 17) E) E)
             (scan-forms S After (- E 1) After [])))

\\ [Text Line] of each form, Text from the first line after the form before that has more than blanks,
\\ Line the form's own.
(define span-texts
  _ [] _ _ -> []
  S [[From Start End] | Spans] Pos Line ->
    (let L (+ Line (newlines S Pos Start 0))
         T (blank-lines S (if (= From 0) 0 (after-newline S From Start)) (if (= From 0) 0 (after-newline S From Start)) Start)
      [[(shen-jit.bytes->string S T (- End T)) L] | (span-texts S Spans Start L)]))

(define after-newline
  S I Start -> Start where (>= I Start)
  S I Start -> (+ I 1) where (= (shen-jit.u8 S I) 10)
  S I Start -> (after-newline S (+ I 1) Start))

(define blank-lines
  S I L Start -> L where (>= I Start)
  S I L Start -> (blank-lines S (+ I 1) (+ I 1) Start) where (= (shen-jit.u8 S I) 10)
  S I L Start -> (blank-lines S (+ I 1) L Start) where (<= (shen-jit.u8 S I) 32)
  S I L Start -> L)

(define newlines
  S I N K -> K where (>= I N)
  S I N K -> (newlines S (+ I 1) N (if (= (shen-jit.u8 S I) 10) (+ K 1) K)))

(define text-lines
  S -> (text-lines-from S 0 0 (shen-jit.bytes-length S) []))

(define text-lines-from
  S Start I N Acc -> (reverse [(shen-jit.bytes->string S Start (- N Start)) | Acc]) where (>= I N)
  S Start I N Acc -> (text-lines-from S (+ I 1) (+ I 1) N [(shen-jit.bytes->string S Start (- I Start)) | Acc])
    where (= (shen-jit.u8 S I) 10)
  S Start I N Acc -> (text-lines-from S Start (+ I 1) N Acc))

(define trimmed
  S -> (let N (shen-jit.bytes-length S)
            I (past-blank S 0 N)
            J (before-blank S N I)
         (shen-jit.bytes->string S I (- J I))))

(define before-blank
  S J I -> J where (<= J I)
  S J I -> (before-blank S (- J 1) I) where (<= (shen-jit.u8 S (- J 1)) 32)
  S J I -> J)

(define contains?
  Sub S -> (contains-from Sub S 0 (shen-jit.bytes-length Sub) (- (shen-jit.bytes-length S) (shen-jit.bytes-length Sub))))

(define contains-from
  Sub S I K Last -> false where (> I Last)
  Sub S I K Last -> true where (same-bytes? Sub S 0 I K)
  Sub S I K Last -> (contains-from Sub S (+ I 1) K Last))

(define same-bytes?
  _ _ J _ K -> true where (= J K)
  Sub S J I K -> (same-bytes? Sub S (+ J 1) I K) where (= (shen-jit.u8 Sub J) (shen-jit.u8 S (+ I J)))
  _ _ _ _ _ -> false)

\\ What the lowerer makes

\\ The code the lowerer makes at each side, where change-map-gather.shen made it, of the kernel, the port and
\\ the programs lowered as tests, and of the typed code of the libraries and of the typed programs among the
\\ tests, typed/ in DIR/lowered, which each side's own build lowered; compared by function: those whose
\\ KLambda is the same but whose code is not, grouped by which instructions they have more or fewer of, and
\\ frame slots, each group with a few of its functions' code for the page to draw, and those whose KLambda
\\ changed, added or gone; "of" says what was compared, "typed" why the typed code was not, from
\\ DIR/typed-failed, and "unloaded" what of it did not load at one side (unloaded). false where it was not
\\ made; [obj ["failed" Text] ["of" Of]] where making it failed.
(define lowered
  Dir -> (let Failed (trap-error (lines-of (path-in Dir "lowered-failed")) (/. E []))
              Files (trap-error (lines-of (path-in Dir "lowered")) (/. E none))
              Typed (trap-error (lines-of (path-in Dir "typed-failed")) (/. E []))
           (cases (cons? Failed) [obj ["failed" (join " " Failed)] ["of" (lowered-scope false false)]]
                  (= Files none) false
                  true (let Unloaded (unloaded Dir Files)
                            Left (hd Unloaded)
                            L (compare-lowered (filter (/. F (not (and (starts-with? "typed " (hd F))
                                                                       (dict-get Left (nth 2 F) false))))
                                                       (lowered-functions Dir Files)))
                         (append L [["of" (lowered-scope (any? (/. F (starts-with? "typed/" F)) Files)
                                                         (any? (/. F (starts-with? "typed/test-" F)) Files))]
                                    ["typed" (join " " Typed)] ["unloaded" (hd (tl Unloaded))]
                                    ["lines" (lowered-lines L)] ["after" (lowered-after L)]])))))

\\ What did not load at one side of the typed code, from each side's build/typed/loads, a line for each
\\ module or program it loaded, and the test-N.loads of each test run for its typed code: [Left Lines], a dictionary of the names to leave out at both sides, those
\\ of each that did not load at either, and a line for each side and reason, of those that did not load
\\ there alone, as where the base's lowerer fails on a module that the change mends. Those that fail at
\\ both, as tests/typed/unrequired.shenmod does by design, it leaves out unsaid.
(define unloaded
  Dir Files -> (let Names ["typed/loads" | (map (/. F (cn F ".loads")) (filter (/. F (starts-with? "typed/test-" F)) Files))]
              Base (mapcan (loads-of Dir "base") Names)
              Head (mapcan (loads-of Dir "head") Names)
              Failed (dedupe (map (fn hd) (filter (/. L (not (= (nth 2 L) ""))) (append Base Head))))
              Left (shen.dict 1024)
              _ (map (/. L (if (element? (hd L) Failed) (map (/. N (shen.dict-> Left N true)) (nth 3 L)) [])) (append Base Head))
           [Left (append (alone "base" Base Head) (alone "head" Head Base))]))

\\ [What Reason Names] for each line of a side's file of loads, split by index, as split-on takes a second
\\ for a library's thousands of names.
(define loads-of
  Dir Side Name -> (map (/. L (let Fs (tab-fields L) [(hd Fs) (nth 2 Fs) (byte-split (nth 3 Fs) [32])]))
                        (byte-split (trap-error (read-file-as-string (path-in Dir (make-string "lower-~A/build/~A" Side Name)))
                                                (/. E ""))
                                    [10])))

\\ The pieces of S between tabs, the empty ones kept.
(define tab-fields
  S -> (tab-fields-from S 0 0 (shen-jit.bytes-length S) []))

(define tab-fields-from
  S Start I N Acc -> (reverse [(shen-jit.bytes->string S Start (- I Start)) | Acc]) where (>= I N)
  S Start I N Acc -> (tab-fields-from S (+ I 1) (+ I 1) N [(shen-jit.bytes->string S Start (- I Start)) | Acc])
                       where (= (shen-jit.u8 S I) 9)
  S Start I N Acc -> (tab-fields-from S Start (+ I 1) N Acc))

\\ The loads that failed at Side and not at the other, a line for each reason.
(define alone
  Side Mine Other -> (let Failed (/. Ls (filter (/. L (not (= (nth 2 L) ""))) Ls))
                          Theirs (map (fn hd) (Failed Other))
                          Only (filter (/. L (not (element? (hd L) Theirs))) (Failed Mine))
                       (map (/. R (make-string "did not load at the ~A, so left out at both sides: ~A (~A)" Side
                                               (brief (map (fn hd) (filter (/. L (= (nth 2 L) R)) Only))) R))
                            (dedupe (map (/. L (nth 2 L)) Only)))))

\\ What the comparison covers, with typed code or without, and with that of the tests the change touches.
(define lowered-scope
  true true -> "the kernel, the port, the programs lowered as tests, and the typed code of the libraries, of the typed programs among the tests and of the tests this change touches"
  true false -> "the kernel, the port, the programs lowered as tests, and the typed code of the libraries and of the typed programs among the tests"
  false _ -> "the kernel, the port and the programs lowered as tests, none of them typed")

\\ The functions of the files, each once: one of a test run for its typed code is left out where another
\\ file has it, as tests/typed.shen loads the typed programs again, or an earlier run did.
(define lowered-functions
  Dir Files -> (let Fns (mapcan (/. F (lowered-file Dir F)) Files)
                    Seen (shen.dict 8192)
                    _ (map (/. F (if (= (hd F) "typed tests") skip (shen.dict-> Seen (nth 2 F) true))) Fns)
                 (filter (/. F (or (not (= (hd F) "typed tests"))
                                   (and (not (dict-get Seen (nth 2 F) false)) (do (shen.dict-> Seen (nth 2 F) true) true))))
                         Fns)))

\\ For each function of a file, [Corpus Name BaseCode HeadCode BaseForm HeadForm], each the bytes of its
\\ line, [] where a side has none.
(define lowered-file
  Dir F -> (let Corpus (corpus F)
                Side (/. S X (sbc-lines (path-in Dir (make-string "lower-~A/build/~A.~A" S F X))))
                BaseCode (Side "base" "sbc") HeadCode (Side "head" "sbc")
                BaseForm (Side "base" "forms") HeadForm (Side "head" "forms")
                Names (dedupe (append (map (fn hd) HeadCode) (map (fn hd) BaseCode)))
             (map (/. N [Corpus N (line-of N BaseCode) (line-of N HeadCode) (line-of N BaseForm) (line-of N HeadForm)])
                  Names)))

\\ What a file of the generated ones holds.
(define corpus
  "stage0/shen-jit" -> "port"
  "stage0/lower" -> "lowerer"
  "bench/programs" -> "benchmark programs"
  "kl/ops" -> "instruction tests"
  "typed/libraries" -> "typed libraries"
  "typed/programs" -> "typed programs"
  F -> "typed tests" where (starts-with? "typed/test-" F)
  _ -> "kernel")

(define line-of
  _ [] -> []
  N [[N L] | _] -> L
  N [_ | Ls] -> (line-of N Ls))

(define compare-lowered
  Fns -> (let Added (filter (/. F (empty? (nth 3 F))) Fns)
              Gone (filter (/. F (empty? (nth 4 F))) Fns)
              Both (filter (/. F (and (cons? (nth 3 F)) (cons? (nth 4 F)) (not (= (nth 3 F) (nth 4 F))))) Fns)
              Source (filter (/. F (not (= (nth 5 F) (nth 6 F)))) Both)
              Lowered (filter (/. F (= (nth 5 F) (nth 6 F))) Both)
              Shapes (map (/. F [(nth 2 F) (code-shape (nth 3 F)) (code-shape (nth 4 F)) F]) Lowered)
              Groups (shape-groups Shapes)
              Before (sum-of (map (/. S (length (hd (nth 2 S)))) Shapes))
              After (sum-of (map (/. S (length (hd (nth 3 S)))) Shapes))
              SlotsBefore (sum-of (map (/. S (hd (tl (nth 2 S)))) Shapes))
              SlotsAfter (sum-of (map (/. S (hd (tl (nth 3 S)))) Shapes))
              Name (/. F (nth 2 F))
           [obj ["functions" (length (filter (/. F (cons? (nth 4 F))) Fns))]
                ["lowered" (length Lowered)]
                ["corpora" (map (/. C [obj ["corpus" C] ["count" (length (filter (/. F (= (hd F) C)) Lowered))]])
                                (dedupe (map (fn hd) Lowered)))]
                ["source" (map Name Source)] ["added" (map Name Added)] ["gone" (map Name Gone)]
                ["instructions" [obj ["before" Before] ["after" After]
                                     ["ops" (op-deltas (mapcan (/. S (hd (nth 2 S))) Shapes) (mapcan (/. S (hd (nth 3 S))) Shapes))]]]
                ["slots" [obj ["before" SlotsBefore] ["after" SlotsAfter]]]
                ["groups" (map (/. G (append G [["text" (group-text G)]])) Groups)]]))

\\ The comparison as lines, the same for the text and the page: how many functions the lowerer makes
\\ otherwise from the same KLambda, and where, then their instructions and frame slots before and after.
(define lowered-lines
  L -> (let N (field L "functions") K (field L "lowered") I (field L "instructions") S (field L "slots")
            Ops (field I "ops")
            Same (- N (+ K (length (field L "source")) (length (field L "added"))))
         (if (= K 0)
             [(make-string "the same code for each of the ~A functions whose KLambda stayed" Same)]
             [(make-string "~A of ~A functions lowered otherwise from the same KLambda: ~A" K N
                           (join ", " (map (/. C (make-string "~A ~A" (field C "corpus") (field C "count"))) (field L "corpora"))))
              (make-string "in them, instructions ~A -> ~A~A, frame slots ~A -> ~A" (field I "before") (field I "after")
                           (if (empty? Ops) "" (make-string " (~A)" (largest Ops)))
                           (field S "before") (field S "after"))])))

(define group-text
  G -> (make-string "~A: ~A (~A)" (counted-functions (field G "count")) (field G "what") (some (field G "names"))))

(define counted-functions
  1 -> "1 function"
  N -> (make-string "~A functions" N))

\\ The functions whose KLambda changed, those added and those gone, a line for each there are.
(define lowered-after
  L -> (mapcan (/. P (let Ns (field L (hd P))
                       (if (empty? Ns) [] [(make-string "~A ~A: ~A" (length Ns) (hd (tl P)) (some Ns))])))
               [["source" "whose KLambda changed"] ["added" "added"] ["gone" "gone"]]))

(define sum-of
  Ns -> (fold-sum Ns 0))

(define fold-sum
  [] S -> S
  [N | Ns] S -> (fold-sum Ns (+ N S)))

\\ A function's code: [Ops Slots Instructions], the instructions' heads, in the code and the code nested
\\ in it, the frame slots of all of them, and all of their instructions, for comparing.
(define code-shape
  Line -> (let Form (hd (sbc-form Line))
            (code-parts (nth 3 Form))))

(define code-parts
  ["code" _ _ Frame _ Instrs Codes | _] ->
    (let Inner (map (fn code-parts) Codes)
      [(append (map (/. I (if (cons? I) (hd I) "")) Instrs) (mapcan (fn hd) Inner))
       (+ (if (number? Frame) Frame 0) (sum-of (map (/. P (hd (tl P))) Inner)))
       [Instrs | (mapcan (/. P (nth 3 P)) Inner)]])
  _ -> [[] 0 []])

\\ Functions by which instructions, and slots, they have more of and which fewer: for each such shape,
\\ most functions first, the sums of those changes and the functions, eight of them and the rest as one, as
\\ a change to how typed code is lowered may give some eighty; then those with as many of each, other
\\ instructions in their place or other operands; then those with the same instructions.
(define shape-groups
  Shapes -> (let Keyed (map (/. S [(shape-deltas (nth 2 S) (nth 3 S)) S]) Shapes)
                 Moved (filter (/. K (cons? (hd K))) Keyed)
                 Keys (dedupe (map (/. K (map (/. D [(hd D) (sign (hd (tl D)))]) (hd K))) Moved))
                 Groups (map (/. Key (let In (filter (/. K (= (map (/. D [(hd D) (sign (hd (tl D)))]) (hd K)) Key)) Moved)
                                       [(length In) (summed (map (fn hd) In)) (map (/. K (hd (tl K))) In)]))
                             Keys)
                 Sorted (by-size Groups [])
                 Shown (if (> (length Sorted) 9) (take 8 Sorted) Sorted)
                 Rest (if (> (length Sorted) 9) (drop-list 8 Sorted) [])
                 Same (filter (/. K (empty? (hd K))) Keyed)
                 Reordered (filter (/. K (not (= (nth 3 (nth 2 (hd (tl K)))) (nth 3 (nth 3 (hd (tl K))))))) Same)
                 Other (filter (/. K (= (nth 3 (nth 2 (hd (tl K)))) (nth 3 (nth 3 (hd (tl K)))))) Same)
              (append (map (/. G [obj ["what" (deltas-text (hd (tl G)))] ["count" (hd G)]
                                      ["names" (map (/. S (hd S)) (nth 3 G))] ["deltas" (hd (tl G))]
                                      ["specimens" (specimens (nth 3 G))]])
                           Shown)
                      (if (empty? Rest) []
                          (let Ss (mapcan (/. G (nth 3 G)) Rest)
                            [[obj ["what" (make-string "more or fewer instructions in ~A other ways" (length Rest))]
                                  ["count" (length Ss)] ["kinds" (length Rest)] ["names" (map (fn hd) Ss)]
                                  ["specimens" (specimens Ss)]]]))
                      (if (empty? Reordered) []
                          (let Ss (map (/. K (hd (tl K))) Reordered)
                            [[obj ["what" "as many of each instruction, in another order or with other operands"]
                                  ["count" (length Ss)] ["names" (map (fn hd) Ss)] ["specimens" (specimens Ss)]]]))
                      (if (empty? Other) []
                          (let Ss (map (/. K (hd (tl K))) Other)
                            [[obj ["what" "the same instructions, with other constants, nested code or inline body"]
                                  ["count" (length Ss)] ["names" (map (fn hd) Ss)] ["specimens" (specimens Ss)]]])))))

\\ A few of a group's functions for the page to draw, the smallest first, as they show the change with
\\ least else: each its name, its corpus, its code at each side and its KLambda, as text. The first is
\\ there however large; the others while the code drawn stays under some hundred thousand bytes.
(define specimens
  Ss -> (let Sized (sort-sized (map (/. S [(+ (length (nth 3 (nth 4 S))) (length (nth 4 (nth 4 S)))) S]) Ss) [])
          (map (/. S (let F (nth 4 S)
                       [obj ["name" (hd S)] ["corpus" (hd F)] ["before" (bytes->text (nth 3 F))]
                            ["after" (bytes->text (nth 4 F))] ["form" (bytes->text (nth 5 F))]]))
               (within-size (take 4 Sized) 0))))

(define within-size
  [] _ -> []
  [[N S] | Ss] Total -> [S | (within-size Ss (+ N Total))] where (or (= Total 0) (< (+ N Total) 100000))
  _ _ -> [])

(define sort-sized
  [] Sorted -> Sorted
  [P | Ps] Sorted -> (sort-sized Ps (insert-sized P Sorted)))

(define insert-sized
  P [] -> [P]
  P [Q | Qs] -> [P Q | Qs] where (< (hd P) (hd Q))
  P [Q | Qs] -> [Q | (insert-sized P Qs)])

\\ [Op Delta] for each instruction whose count changed, in order of its name, then ["slots" Delta].
(define shape-deltas
  [Ops1 Slots1 | _] [Ops2 Slots2 | _] -> (append (op-deltas Ops1 Ops2) (if (= Slots1 Slots2) [] [["slots" (- Slots2 Slots1)]])))

(define op-deltas
  Before After -> (let Counts (shen.dict 64)
                       _ (map (/. Op (shen.dict-> Counts Op (+ (dict-get Counts Op 0) 1))) After)
                       _ (map (/. Op (shen.dict-> Counts Op (- (dict-get Counts Op 0) 1))) Before)
                    (sort-ops (mapcan (/. Op (let N (dict-get Counts Op 0) (if (= N 0) [] [[Op N]]))) (shen.dict-keys Counts)) [])))

(define sign
  N -> (cases (> N 0) 1 (< N 0) -1 true 0))

\\ The sums of a group's deltas, in the order of the first's.
(define summed
  [D | Ds] -> (map (/. P [(hd P) (sum-of (map (/. E (let Q (assoc (hd P) E) (if (empty? Q) 0 (hd (tl Q))))) [D | Ds]))]) D))

(define deltas-text
  Ds -> (largest Ds))

\\ Changes in counts, [Name Delta], the largest first, as a typed change may move forty instructions: six,
\\ and how many more there are.
(define largest
  Ds -> (let Shown (map (/. D (make-string "~A ~A" (hd D) (signed (hd (tl D))))) (take 6 (by-magnitude Ds [])))
          (if (> (length Ds) 6)
              (make-string "~A and ~A more" (join ", " Shown) (- (length Ds) 6))
              (join ", " Shown))))

(define by-magnitude
  [] Sorted -> Sorted
  [D | Ds] Sorted -> (by-magnitude Ds (insert-magnitude D Sorted)))

(define insert-magnitude
  D [] -> [D]
  D [E | Es] -> [D E | Es] where (> (magnitude D) (magnitude E))
  D [E | Es] -> [E | (insert-magnitude D Es)])

(define magnitude
  [_ N | _] -> (if (< N 0) (- 0 N) N))

(define signed
  N -> (make-string "+~A" N) where (> N 0)
  N -> (str N))

(define by-size
  [] Sorted -> Sorted
  [G | Gs] Sorted -> (by-size Gs (insert-size G Sorted)))

(define insert-size
  G [] -> [G]
  G [H | Hs] -> [G H | Hs] where (> (hd G) (hd H))
  G [H | Hs] -> [H | (insert-size G Hs)])

(define sort-ops
  [] Sorted -> Sorted
  [D | Ds] Sorted -> (sort-ops Ds (insert-op D Sorted)))

(define insert-op
  D [] -> [D]
  D [E | Es] -> [D E | Es] where (string< (hd D) (hd E))
  D [E | Es] -> [E | (insert-op D Es)])

(define string<
  S T -> (bytes< (map (fn string->n) (explode S)) (map (fn string->n) (explode T))))

(define bytes<
  _ [] -> false
  [] _ -> true
  [B | Bs] [C | Cs] -> (or (< B C) (and (= B C) (bytes< Bs Cs))))

\\ Reading the stage 0 files: one (defun Name Code) to a line, or (defun Name Params Body) in a .forms
\\ file, lists in parentheses, strings in double quotes with \ escaping the next byte. [Name Bytes] for
\\ each line; none for a file that is not there.
(define sbc-lines
  Path -> (let Bytes (trap-error (read-file-as-bytelist Path) (/. E []))
            (map (/. L [(defun-name L) L]) (byte-lines Bytes [] []))))

(define byte-lines
  [] [] Lines -> (reverse Lines)
  [] Line Lines -> (reverse [(reverse Line) | Lines])
  [10 | Bs] [] Lines -> (byte-lines Bs [] Lines)
  [10 | Bs] Line Lines -> (byte-lines Bs [] [(reverse Line) | Lines])
  [B | Bs] Line Lines -> (byte-lines Bs [B | Line] Lines))

(define defun-name
  [40 100 101 102 117 110 32 | Bs] -> (hd (sbc-token Bs []))
  _ -> "")

(define sbc-form
  [40 | Bs] -> (sbc-list Bs [])
  [34 | Bs] -> (sbc-string Bs)
  Bs -> (sbc-token Bs []))

(define sbc-list
  [41 | Bs] Acc -> [(reverse Acc) | Bs]
  [32 | Bs] Acc -> (sbc-list Bs Acc)
  [] _ -> (simple-error "change-map: a list not closed in a stage 0 file")
  Bs Acc -> (let R (sbc-form Bs) (sbc-list (tl R) [(hd R) | Acc])))

(define sbc-string
  [34 | Bs] -> ["" | Bs]
  [92 _ | Bs] -> (sbc-string Bs)
  [_ | Bs] -> (sbc-string Bs)
  [] -> (simple-error "change-map: a string not closed in a stage 0 file"))

\\ A token: a number where it is digits alone, as a frame size is, else its text.
(define sbc-token
  [B | Bs] Acc -> (sbc-token Bs [B | Acc]) where (not (element? B [32 40 41]))
  Bs Acc -> [(token-value (reverse Acc)) | Bs])

(define token-value
  Bytes -> (digits-value Bytes 0) where (and (cons? Bytes) (every? (/. B (and (>= B 48) (<= B 57))) Bytes))
  Bytes -> (fold-cn (map (fn n->string) Bytes)))

(define digits-value
  [] N -> N
  [B | Bs] N -> (digits-value Bs (+ (* N 10) (- B 48))))

\\ Inventories

\\ What the change adds to the system's surfaces and parts, and takes from them: the runtime's inventories
\\ that change-map-gather.shen gathered, where the change touches their files, and for each Shen file outside
\\ the tests it touches that exports names, those names with their types. A grid: its kind, its file, how many
\\ cells at each side, and every cell in the head's order, those removed near where they stood, each with its
\\ status (same, added, removed or changed) and its detail at each side: an arity, an operand count, a layout,
\\ a type. Only grids with a cell not the same.
(define inventories
  Dir Changed HeadEntries BaseEntries HeadIx BaseIx ->
    (filter (/. G (any? (/. C (not (= (field C "status") "same"))) (field G "cells")))
            (append (mapcan (/. K (runtime-inventory Dir (hd K) (hd (tl K))))
                            [["primitives" "src/runtime/prims.c"] ["instructions" "src/runtime/ops.h"]
                             ["types" "src/runtime/value.h"] ["vm" "src/runtime/vm.h"]])
                    (mapcan (/. F (export-grid (hd (tl F)) (entries-at (hd (tl F)) HeadEntries)
                                               (entries-at (hd (tl F)) BaseEntries) HeadIx BaseIx))
                            (filter (/. F (and (shen-file? (hd (tl F))) (not (starts-with? "tests/" (hd (tl F)))))) Changed)))))

(define runtime-inventory
  Dir Kind File -> (let Side (/. S (trap-error (map (fn cell-pair) (fields-of (path-in Dir (make-string "inventory/~A.~A" Kind S))))
                                              (/. E none)))
                        Base (Side "base") Head (Side "head")
                     (if (or (= Base none) (= Head none)) []
                         [[obj ["kind" Kind] ["file" File] ["before" (length Base)] ["after" (length Head)]
                               ["cells" (merge-cells Base Head)]]])))

(define cell-pair
  [N D | _] -> [N D]
  [N] -> [N ""])

\\ A file's exports at each side, each [Name Detail], the detail its type, or its arity where it has
\\ none, from the definition its name qualifies to.
(define export-grid
  File Head Base HeadIx BaseIx ->
    (let H (exported Head HeadIx) B (exported Base BaseIx)
      (if (and (empty? H) (empty? B)) []
          [[obj ["kind" "exports"] ["file" File] ["before" (length B)] ["after" (length H)] ["cells" (merge-cells B H)]]])))

(define exported
  unreadable _ -> []
  Entries Ix -> (dedupe-pairs (mapcan (/. E (if (= (hd E) "(export ...)")
                                                (map (/. L [L (export-detail (qualify (intern L) (nth 5 E)) Ix)])
                                                     (header-names (nth 4 E)))
                                                []))
                                      Entries)
                              []))

(define export-detail
  Q Ix -> (let I (mapcan (/. R (let F (rec-iface R) (if (cons? F) [F] []))) (dict-get (ix-defined Ix) Q []))
            (cases (empty? I) ""
                   (cons? (tl (hd I))) (iface-detail (hd I))
                   true "")))

(define iface-detail
  [_ Sig] -> Sig where (and (string? Sig) (not (= Sig "")))
  [1 _] -> "1 argument"
  [N _] -> (make-string "~A arguments" N) where (number? N)
  _ -> "")

(define dedupe-pairs
  [] _ -> []
  [P | Ps] Seen -> (dedupe-pairs Ps Seen) where (element? (hd P) Seen)
  [P | Ps] Seen -> [P | (dedupe-pairs Ps [(hd P) | Seen])])

\\ The cells of two sides' [Name Detail] lists, in the head's order: a name the base has before the next
\\ one the head keeps, and not the head, goes there, removed.
(define merge-cells
  Base Head -> (merge-from Base Base Head (map (fn hd) Head)))

(define merge-from
  _ Bs [] Names -> (gone-cells Bs Names)
  Full Bs [H | Hs] Names ->
    (let Split (split-at-name (hd H) Bs [])
      (if (= Split none)
          [(head-cell H (assoc (hd H) Full)) | (merge-from Full Bs Hs Names)]
          (append (gone-cells (hd Split) Names)
                  [(head-cell H (assoc (hd H) Full)) | (merge-from Full (hd (tl Split)) Hs Names)]))))

(define split-at-name
  _ [] _ -> none
  N [B | Bs] Acc -> [(reverse Acc) Bs] where (= (hd B) N)
  N [B | Bs] Acc -> (split-at-name N Bs [B | Acc]))

(define gone-cells
  Bs Names -> (map (/. B (cell "removed" (hd B) (hd (tl B)) "")) (filter (/. B (not (element? (hd B) Names))) Bs)))

(define head-cell
  H [] -> (cell "added" (hd H) "" (hd (tl H)))
  H B -> (cell "same" (hd H) (hd (tl B)) (hd (tl H))) where (= (hd (tl B)) (hd (tl H)))
  H B -> (cell "changed" (hd H) (hd (tl B)) (hd (tl H))))

(define cell
  "same" N _ D -> [obj ["name" N] ["status" "same"] ["detail" D]]
  S N B A -> [obj ["name" N] ["status" S] ["before" B] ["after" A]])

\\ Outcomes

\\ The cases a change adds to the tests: in each test file of Shen it adds or changes, the top-level
\\ forms new to it that call one of the file's own definitions, its check, with two arguments or more,
\\ or are lets whose body does. change-map-gather.shen runs a copy of each such file at each side, the head's
\\ tests over that side's build, in which each case prints the value of each of its arguments in place
\\ of the check, and of each element of one written as a list; the file's earlier checks stay, as they
\\ may load what the cases need. Each file is [File Text Cases]: Cases [Top Call Args] with Top the
\\ case's top-level form and Call the call of the check, Args [Span Data Elements] with Elements the
\\ spans of what a list written in brackets holds.
(define test-cases
  Dir Changed -> (mapcan (/. F (let P (hd (tl F))
                                 (if (and (element? (hd F) ["M" "A"]) (starts-with? "tests/" P) (shen-file? P))
                                     (file-cases P (if (= (hd F) "A") [] (entries (path-in Dir (cn "old/" P)))))
                                     [])))
                         Changed))

(define file-cases
  P Old -> (let S (trap-error (read-file-as-string P) (/. E ""))
                Es (entries P)
                Spans (if (= Es unreadable) [] (scan-forms S 0 (shen-jit.bytes-length S) 0 []))
             (if (or (= Es unreadable) (not (= (length Spans) (length Es)))) []
                 (let OldForms (if (= Old unreadable) [] (map (fn entry-form) Old))
                      Checks (mapcan (/. E (if (= (hd (tl E)) "define") [(nth 3 E)] [])) Es)
                      Pairs (zip Es Spans)
                      Found (map (/. Pr [(entry-form (hd Pr)) (hd (tl Pr))
                                         (call-case S (entry-form (hd Pr)) (nth 5 (hd Pr)) (hd (tl Pr)) (hd (tl Pr)) Checks)])
                                 Pairs)
                      Cases (mapcan (/. X (if (and (cons? (nth 3 X)) (not (element? (hd X) OldForms))) [(nth 3 X)] [])) Found)
                   (if (empty? Cases) [] [[P S Cases]])))))

(define zip
  [X | Xs] [Y | Ys] -> [[X Y] | (zip Xs Ys)]
  _ _ -> [])

\\ [Top Call Args] where Form calls a check, or is a let whose body is such a case; [] where not.
(define call-case
  S [F | Args] Scope Top Span Checks ->
    (let As (arg-spans S Span)
      (if (= (length As) (length Args))
          [Top Span (map (/. A (arg-case S (hd A) (hd (tl A)))) (zip As Args))]
          []))
    where (and (symbol? F) (cons? Args) (cons? (tl Args)) (element? (qualify F Scope) Checks))
  S [Let | Rest] Scope Top Span Checks ->
    (let As (arg-spans S Span)
      (if (= (length As) (length Rest))
          (call-case S (last-of Rest) Scope Top (last-of As) Checks)
          []))
    where (and (symbol? Let) (= (str Let) "let") (cons? Rest))
  _ _ _ _ _ _ -> [])

\\ The spans of a call's arguments, past its head.
(define arg-spans
  S [_ Start End] -> (form-spans S (past-token S (past-blank S (+ Start 1) End) End) (- End 1) []))

\\ [Start Start End] for each form from I to N, strings included.
(define form-spans
  S I N Acc -> (reverse Acc) where (>= I N)
  S I N Acc -> (let B (shen-jit.u8 S I)
                 (cases (<= B 32) (form-spans S (+ I 1) N Acc)
                        (comment-at? S I N) (form-spans S (past-comment S I N) N Acc)
                        (= B 34) (let E (past-string S (+ I 1) N) (form-spans S E N [[I I E] | Acc]))
                        (or (= B 40) (= B 91)) (let E (past-form S (+ I 1) N 1) (form-spans S E N [[I I E] | Acc]))
                        (or (= B 41) (= B 93)) (form-spans S (+ I 1) N Acc)
                        true (let E (past-token S I N) (form-spans S E N [[I I E] | Acc])))))

(define arg-case
  S Span Form -> [Span (data? Form) (elements S Span Form)])

(define elements
  S [_ Start End] Form -> (let Es (form-spans S (+ Start 1) (- End 1) [])
                            (if (and (= (length Es) (cons-length Form))
                                     (not (element? "|" (map (/. E (span-text S E)) Es))))
                                Es
                                []))
    where (= (shen-jit.u8 S Start) 91)
  _ _ _ -> [])

(define cons-length
  [] -> 0
  [Cons _ B] -> (let N (cons-length B) (if (< N 0) N (+ N 1))) where (= Cons cons)
  _ -> -1)

\\ Whether a form is data written out: a string, a number, a boolean, a symbol that is no variable, the
\\ empty list, or a list of those.
(define data?
  X -> true where (or (string? X) (number? X) (boolean? X) (empty? X))
  X -> (not (variable? X)) where (symbol? X)
  [Cons A B] -> (and (data? A) (data? B)) where (= Cons cons)
  _ -> false)

\\ The copies change-map-gather.shen runs, in DIR/outcome: N.shen for each file with cases, helper.shen, which
\\ they call and is loaded first, and files, a line N<TAB>FILE each.
(define outcome-files
  Dir Changed -> (let Files (test-cases Dir Changed)
                      Out (path-in Dir "outcome")
                      Index (open (path-in Out "files") out)
                      _ (write-helper (path-in Out "helper.shen"))
                      _ (map (/. N (let F (nth N Files)
                                     (do (write-copy (path-in Out (make-string "~A.shen" N)) N F)
                                         (pr (make-string "~A~A~A~%" N (n->string 9) (hd F)) Index))))
                             (range 1 (length Files)))
                   (close Index)))

(define range
  I N -> [] where (> I N)
  I N -> [I | (range (+ I 1) N)])

(define write-copy
  Path N [_ S Cases] ->
    (let Edits (case-edits S N Cases 1)
         Out (open Path out)
         End (copy-edits S 0 Edits Out)
         _ (pr (shen-jit.bytes->string S End (- (shen-jit.bytes-length S) End)) Out)
      (close Out)))

\\ In the order of the text, each case's call replaced by one of the helper for each value it prints,
\\ which typechecks where the case did.
(define case-edits
  _ _ [] _ -> []
  S N [[_ Call Args] | Cases] K ->
    [[(nth 2 Call) (nth 3 Call) (make-string "(do ~Atrue)" (arg-calls S (make-string "~A.~A" N K) Args 0 (case-plan S Args)))]
     | (case-edits S N Cases (+ K 1))])

\\ How a case's values print and pair: [Labelled Shown Pair Split]. Labelled where its first argument, of
\\ three or more, is written as a string, its label. Pair [I J], the positions of the argument it expects
\\ and of the one it computes, where it has one: the only data argument beside the only other one, or of
\\ two that are not data the first, as checks here take the value expected before the one got. Shown,
\\ the positions printed: a pair's, or else each that is not data. Split, those printed element by
\\ element: a pair's where both are lists written in brackets of as many, or else each such list; the
\\ rest print whole.
(define case-plan
  S Args -> (let Labelled (and (>= (length Args) 3) (nth 2 (hd Args)) (= (shen-jit.u8 S (nth 2 (hd (hd Args)))) 34))
                 Indexed (zip (range (if Labelled 1 0) (- (length Args) 1)) (if Labelled (tl Args) Args))
                 Expected (filter (/. A (nth 2 (hd (tl A)))) Indexed)
                 Actual (filter (/. A (not (nth 2 (hd (tl A))))) Indexed)
                 Pair (cases (and (= (length Expected) 1) (= (length Actual) 1)) [(hd Expected) (hd Actual)]
                             (and (empty? Expected) (= (length Actual) 2)) Actual
                             true none)
              [Labelled (map (fn hd) (if (= Pair none) Actual Pair)) (if (= Pair none) none (map (fn hd) Pair))
               (split-of Pair Actual)]))

(define split-of
  none Actual -> (mapcan (/. A (if (cons? (nth 3 (hd (tl A)))) [(hd A)] [])) Actual)
  [[I [_ _ Es]] [J [_ _ As]]] _ -> (if (and (cons? As) (= (length As) (length Es))) [I J] []))

\\ The calls that print what the plan shows, whole or element by element.
(define arg-calls
  _ _ [] _ _ -> ""
  S Key [[Span _ Es] | Args] I Plan ->
    (cn (cases (element? I (nth 4 Plan)) (element-calls S Key I Es 0)
               (element? I (nth 2 Plan)) (arg-call S Key (str I) Span)
               true "")
        (arg-calls S Key Args (+ I 1) Plan)))

(define element-calls
  _ _ _ [] _ -> ""
  S Key I [E | Es] J -> (cn (arg-call S Key (make-string "~A.~A" I J) E) (element-calls S Key I Es (+ J 1))))

(define arg-call
  S Key P Span -> (make-string "(change-map.arg ~S ~S (freeze ~A)) " Key P (span-text S Span)))

(define span-text
  S [_ Start End] -> (shen-jit.bytes->string S Start (- End Start)))

(define copy-edits
  _ Pos [] _ -> Pos
  S Pos [[Start End Text] | Edits] Out -> (do (pr (shen-jit.bytes->string S Pos (- Start Pos)) Out)
                                             (pr Text Out)
                                             (copy-edits S End Edits Out)))

\\ What the copies call: for case K and value P, @@CM K P KIND TEXT @@MC on a line of its own, KIND value
\\ and TEXT the value as Shen writes it, or KIND raises and TEXT the error; a function is thawed, as a
\\ check would, unless it takes arguments. Its type lets a copy run with typechecking on.
(define write-helper
  Path -> (let Out (open Path out)
            (do (pr "(declare change-map.arg [string --> [string --> [[lazy A] --> boolean]]])

(define change-map.arg
  K P F -> (do (trap-error (change-map.say K P (change-map.shown (thaw F)))
                           (/. E (change-map.say K P [raises (error-to-string E)])))
               true))

(define change-map.shown
  V -> (trap-error (change-map.shown (thaw V))
                   (/. E (let M (error-to-string E)
                           (if (change-map.has? M c#34;got 0c#34;) [value c#34;a functionc#34;] [raises M]))))
    where (= (make-string c#34;~Sc#34; V) c#34;#<procedure>c#34;)
  V -> [value (make-string c#34;~Sc#34; V)])

(define change-map.say
  K P [Kind T] -> (do (pr (make-string c#34;~%@@CM ~A ~A ~A c#34; K P Kind) (stoutput))
                      (pr (if (> (shen-jit.bytes-length T) 400) (cn (shen-jit.bytes->string T 0 400) c#34; ...c#34;) T) (stoutput))
                      (pr (make-string c#34; @@MC~%c#34;) (stoutput))))

(define change-map.has?
  c#34;c#34; _ -> false
  S P -> true where (change-map.prefix? P S)
  S P -> (change-map.has? (tlstr S) P))

(define change-map.prefix?
  c#34;c#34; _ -> true
  _ c#34;c#34; -> false
  P S -> (and (= (pos P 0) (pos S 0)) (change-map.prefix? (tlstr P) (tlstr S))))
" Out)
                (close Out))))

\\ What the cases gave at each side, from change-map-gather.shen's runs: for each file, its cases, each with
\\ its line, its label (a first argument written as a string, of three or more) and its rows. A row pairs a
\\ value the case computes with the one it expects, as the head computes it, where it has one: the only data
\\ argument beside the only other one, or of two that are not data the first, as checks here take the value
\\ expected before the one got; their elements in order where both are lists of as many. A row has what it
\\ reads, what was expected, what each side gave and so its status: fixed (the base gave another), holds,
\\ fails, or without an expectation the same or changed. A side that did not run says why in "base" or "head".
(define outcomes
  Dir Changed -> (let Index (trap-error (fields-of (path-in Dir "outcome/files")) (/. E []))
                      Files (if (empty? Index) [] (test-cases Dir Changed))
                   (if (not (= (length Files) (length Index))) []
                       (filter (/. F (cons? (field F "cases")))
                               (map (/. N (file-outcome Dir N (nth N Files))) (range 1 (length Files)))))))

(define file-outcome
  Dir N [File S Cases] ->
    (let Base (run-values (path-in Dir (make-string "outcome/~A.base" N)))
         Head (run-values (path-in Dir (make-string "outcome/~A.head" N)))
      [obj ["file" File] ["base" (run-note Base)] ["head" (run-note Head)]
           ["cases" (filter (/. C (cons? (field C "rows")))
                            (map (/. K (case-outcome S (make-string "~A.~A" N K) (nth K Cases) Base Head))
                                 (range 1 (length Cases))))]]))

\\ [[K P Kind Text] ...] from a run's output, with [- - exit Text] where it ended otherwise.
(define run-values
  Path -> (let S (trap-error (read-file-as-string Path) (/. E "@@CM - - exit not run @@MC"))
            (markers S 0 (shen-jit.bytes-length S))))

(define markers
  S I N -> [] where (>= (+ I 5) N)
  S I N -> (marker S (+ I 5) N) where (and (= (shen-jit.u8 S I) 64) (= (shen-jit.bytes->string S I 5) "@@CM "))
  S I N -> (markers S (+ I 1) N))

(define marker
  S I N -> (let K (word-end S I N)
                P (word-end S (+ K 1) N)
                Kind (word-end S (+ P 1) N)
                T (min (+ Kind 1) N)
                E (marker-end S T N)
             [[(shen-jit.bytes->string S I (- K I)) (between S (+ K 1) P) (between S (+ P 1) Kind) (between S T (blank-end S T E))]
              | (markers S (+ E 5) N)]))

(define between
  S I E -> (if (> E I) (shen-jit.bytes->string S I (- E I)) ""))

\\ Where the text from I to E ends but for blanks, as an error's message ends with a newline.
(define blank-end
  S I E -> E where (<= E I)
  S I E -> (blank-end S I (- E 1)) where (<= (shen-jit.u8 S (- E 1)) 32)
  _ _ E -> E)

(define word-end
  S I N -> N where (>= I N)
  S I N -> I where (= (shen-jit.u8 S I) 32)
  S I N -> (word-end S (+ I 1) N))

(define marker-end
  S I N -> N where (>= (+ I 5) N)
  S I N -> I where (and (= (shen-jit.u8 S I) 32) (= (shen-jit.bytes->string S I 5) " @@MC"))
  S I N -> (marker-end S (+ I 1) N))

(define min
  A B -> (if (< A B) A B))

(define run-note
  Values -> (let Exit (filter (/. V (= (hd V) "-")) Values)
              (if (empty? Exit) "" (nth 4 (hd Exit)))))

(define case-outcome
  S K [_ [_ Start _] Args] Base Head ->
    (let Plan (case-plan S Args)
      [obj ["line" (+ 1 (newlines S 0 Start 0))]
           ["label" (if (hd Plan) (label-text S (hd (hd Args))) "")]
           ["rows" (if (= (nth 3 Plan) none)
                       (mapcan (/. J (arg-rows S K J (nth (+ J 1) Args) Plan none Base Head)) (nth 2 Plan))
                       (arg-rows S K (nth 2 (nth 3 Plan)) (nth (+ (nth 2 (nth 3 Plan)) 1) Args) Plan (hd (nth 3 Plan)) Base Head))]]))

(define label-text
  S [_ Start End] -> (shen-jit.bytes->string S (+ Start 1) (- (- End Start) 2)))

\\ The rows of argument J, whole or by its elements, each with what it expects where the case pairs it
\\ with argument I.
(define arg-rows
  S K J [Span _ Es] Plan I Base Head ->
    (if (element? J (nth 4 Plan))
        (map (/. X (row S K (hd (tl X)) (make-string "~A.~A" J (hd X)) (pair-expects K I (make-string ".~A" (hd X)) Base Head) Base Head))
             (zip (range 0 (- (length Es) 1)) Es))
        [(row S K Span (str J) (pair-expects K I "" Base Head) Base Head)]))

\\ What a case expects, as the head computes it, or the base where the head's run did not reach it.
(define pair-expects
  _ none _ _ _ -> none
  K I Part Base Head -> (let P (cn (str I) Part)
                             H (value-at K P Head)
                          (if (= H none) (value-at K P Base) H)))

(define row
  S K Span P Expected Base Head ->
    (let B (value-at K P Base)
         A (value-at K P Head)
      [obj ["code" (span-text S Span)] ["expected" (if (= Expected none) "" (nth 2 Expected))]
           ["before" (shown-value B Expected)] ["after" (shown-value A Expected)] ["status" (row-status Expected B A)]]))

(define value-at
  K P Values -> (let V (filter (/. V (and (= (hd V) K) (= (hd (tl V)) P))) Values)
                  (if (empty? V) none (tl (tl (hd V))))))

(define shown-value
  none _ -> [obj ["kind" "none"] ["text" ""]]
  [Kind Text] none -> [obj ["kind" Kind] ["text" Text]]
  [Kind Text] E -> [obj ["kind" Kind] ["text" Text] ["meets" (meets? E [Kind Text])]])

(define row-status
  none B A -> (if (= B A) "same" "changed")
  E B A -> "fails" where (not (meets? E A))
  E B A -> "holds" where (meets? E B)
  _ _ _ -> "fixed")

\\ Whether what a side gave is what the case expects, as the checks here compare: the same value, a
\\ string of what a value prints as, or of an error raised where a check thaws what it is given, a list
\\ of a word and the message, as [error "M"], or a string the message holds.
(define meets?
  _ none -> false
  E A -> true where (= E A)
  ["value" T] ["value" V] -> (= T (make-string "~S" V))
  ["value" T] ["raises" M] -> (or (wraps? T (make-string " ~S]" M))
                                  (and (> (shen-jit.bytes-length T) 2) (= (shen-jit.u8 T 0) 34)
                                       (message-holds? M (shen-jit.bytes->string T 1 (- (shen-jit.bytes-length T) 2)) 0)))
  _ _ -> false)

\\ Whether T is [WORD followed by Suffix.
(define wraps?
  T Suffix -> (let N (shen-jit.bytes-length T)
                   L (shen-jit.bytes-length Suffix)
                (and (> N (+ L 1)) (= (shen-jit.u8 T 0) 91) (= (shen-jit.bytes->string T (- N L) L) Suffix)
                     (no-blank? T 1 (- N L)))))

(define no-blank?
  _ I E -> true where (>= I E)
  T I _ -> false where (<= (shen-jit.u8 T I) 32)
  T I E -> (no-blank? T (+ I 1) E))

(define message-holds?
  S P I -> false where (> (+ I (shen-jit.bytes-length P)) (shen-jit.bytes-length S))
  S P I -> true where (= (shen-jit.bytes->string S I (shen-jit.bytes-length P)) P)
  S P I -> (message-holds? S P (+ I 1)))

\\ Running it

(define main
  Dir "modules" Names -> (modules-only Dir Names)
  Dir "cases" _ -> (do (set *system* (shen.dict 4096))
                       (outcome-files Dir (map (/. L [(hd L) (hd (tl L))]) (fields-of (path-in Dir "changed"))))
                       (shen-jit.exit 0))
  Dir Mode _ -> (let Report (report Dir)
                  (do (if (= Mode "json") (pr (json Report) (stoutput)) (show-report Report))
                      (shen-jit.exit 0))))

(define report
  Dir ->
    (let Modules (map (fn read-module) (lines-of (path-in Dir "descriptors")))
         _ (set *system* (shen.dict 4096))
         Changed (map (/. L [(hd L) (hd (tl L))]) (fields-of (path-in Dir "changed")))
         ChangedShen (filter (/. F (shen-file? (hd (tl F)))) Changed)
         HeadLines (c-lines (path-in Dir "c-head"))
         BaseLines (c-lines (path-in Dir "c-base"))
         CHead (c-facts HeadLines)
         CBase (c-facts BaseLines)
         HeadPrims (c-primitives HeadLines)
         BasePrims (c-primitives BaseLines)
         _ (set *primitives* (by-first (append BasePrims HeadPrims)))
         _ (set *live-primitives* (by-second HeadPrims))
         _ (set *primitive-names* (by-second (append BasePrims HeadPrims)))
         _ (c-includes [HeadLines BaseLines])
         _ (set *arm-callers* (arm-callers CHead))
         ChangedC (filter (/. F (c-file? (hd (tl F)))) Changed)
         Files (dedupe (append (mapcan (fn module-sources) Modules) (lines-of (path-in Dir "extra"))
                               (map (/. F (hd (tl F))) ChangedShen)
                               (if (= CHead none) [] (append (map (fn hd) CHead) (map (/. F (hd (tl F))) ChangedC)))))
         Status (/. P (let F (assoc-file P Changed) (if (empty? F) "" (hd F))))
         BaseModules (map (/. P (read-module-at P (if (element? (Status P) ["M" "D"]) (path-in Dir (cn "old/" P)) P)))
                          (append (filter (/. P (not (= (Status P) "A"))) (lines-of (path-in Dir "descriptors")))
                                  (filter (/. P (and (= (Status P) "D") (ends-with? ".shenmod" P))) (map (/. F (hd (tl F))) Changed))))
         Area (/. P (area-of Modules P))
         BaseArea (/. P (area-of BaseModules P))
         Shown (/. P (if (= (Status P) "D") (BaseArea P) (Area P)))
         HeadEntries (map (/. P [P (cases (= (Status P) "D") [] (c-file? P) (c-entries P CHead) true (entries P))]) Files)
         BaseEntries (map (/. E (let P (hd E) S (Status P)
                                  (cases (= S "") E
                                         (= S "A") [P []]
                                         (c-file? P) [P (c-entries P CBase)]
                                         true [P (entries (path-in Dir (cn "old/" P)))])))
                          HeadEntries)
         HeadByFile (map (/. E [(hd E) | (records (hd E) (Area (hd E)) (hd (tl E)))]) HeadEntries)
         BaseByFile (map (/. E (let P (hd E)
                                 (if (and (= (Status P) "") (= (Area P) (BaseArea P)))
                                     (assoc P HeadByFile)
                                     [P | (records P (BaseArea P) (hd (tl E)))])))
                         BaseEntries)
         HeadRecords (mapcan (fn tl) HeadByFile)
         BaseRecords (mapcan (fn tl) BaseByFile)
         AllAreas (dedupe (map (fn rec-area) (append HeadRecords BaseRecords)))
         HeadIx (index HeadRecords (reach Modules AllAreas))
         BaseIx (index BaseRecords (reach BaseModules AllAreas))
         _ (set *effects* (zip-effects (effects HeadIx HeadRecords) (effects BaseIx BaseRecords)))
         Touched (filter (/. E (not (= (Status (hd E)) ""))) HeadEntries)
         Areas (dedupe (map (/. E (Shown (hd E))) Touched))
         AreaObjs (map (/. A [obj ["name" A]
                                  ["files" (map (/. E (describe-file (hd E) (Status (hd E)) (hd (tl E)) (hd (tl (assoc (hd E) BaseEntries)))
                                                                     HeadRecords BaseRecords HeadIx BaseIx))
                                                (filter (/. E (= (Shown (hd E)) A)) Touched))]])
                       Areas)
         CFiles (if (= CHead none) (map (/. F (hd (tl F))) ChangedC) [])
         HeadLinks (links HeadRecords HeadIx)
         BaseLinks (links BaseRecords BaseIx)
         New (filter (/. L (empty? (assoc (hd L) BaseLinks))) HeadLinks)
         Lost (filter (/. L (empty? (assoc (hd L) HeadLinks))) BaseLinks)
         ChangedModules (dedupe (mapcan (/. F (sources-holding Modules (hd (tl F)))) Changed))
         Others (filter (/. F (empty? (sources-holding Modules (hd (tl F))))) Changed)
         Label (trap-error (hd (lines-of (path-in Dir "label"))) (/. E ""))
         NewObjs (grouped New)
         GoneObjs (grouped Lost)
         Changing (append (map (fn rec-name) (filter (/. R (= (Status (rec-file R)) "A")) HeadRecords))
                          (touched (mapcan (/. A (mapcan (/. F (field F "defs")) (field A "files"))) AreaObjs)))
         EffectGroups (map (/. G (append G [["text" (effect-text G)]])) (effect-groups Changing HeadIx BaseIx))
         Lowered (lowered Dir)
         ChangedPaths (map (/. F (hd (tl F))) Changed)
         TouchedPaths (map (fn hd) Touched)
         Parts (parts-of Dir Status ChangedPaths (filter (/. P (element? P TouchedPaths)) ChangedPaths) HeadEntries BaseEntries
                         HeadRecords BaseRecords AreaObjs HeadIx BaseIx Changing)
         Message (trap-error (read-file-as-string (path-in Dir "message")) (/. E ""))
      [obj ["label" Label] ["message" Message] ["parts" Parts]
           ["summary" (summary AreaObjs NewObjs GoneObjs Changing)] ["effects" EffectGroups]
           ["lowered" Lowered] ["inventories" (inventories Dir Changed HeadEntries BaseEntries HeadIx BaseIx)] ["outcomes" (outcomes Dir Changed)]
           ["areas" AreaObjs] ["c" CFiles] ["links" [obj ["new" NewObjs] ["gone" GoneObjs]]] ["changing" Changing]
           ["suites" (if (empty? (lines-of (path-in Dir "targets")))
                         false
                         (suites Dir Modules ChangedModules (map (/. F (hd (tl F))) Others)))]]))

\\ A summary, read first: for each area, how many definitions changed, were added or removed, besides
\\ declares, and other forms and whole files; then what to look at first, most pressing first: every
\\ definition removed but still called, every primitive removed but still called or named, every changed
\\ arity with callers giving another number, and at
\\ most 8 changed types with a caller the change leaves alone, 8 links between areas made or broken and the 5 most called primitives whose C
\\ changed, each with a count of the rest.
(define summary
  Areas New Gone Changing ->
    (let Defs (mapcan (/. A (mapcan (/. F (field F "defs")) (field A "files"))) Areas)
         Whole (mapcan (/. A (filter (/. F (element? (field F "status") ["new" "removed"])) (field A "files"))) Areas)
         Notable (append (mapcan (fn still-items) Defs)
                         (primitive-still-items Defs [])
                         (mapcan (/. F (map (/. S (item "still" (make-string "removed but still called: ~A, by ~A"
                                                                               (c-local (field S "name")) (callers-text (field S "callers")))
                                                         (field S "name")))
                                            (field F "still")))
                                 Whole)
                         (mapcan (fn arity-items) Defs)
                         (mapcan (fn binds-items) Defs)
                         (capped 8 "types changed" (mapcan (type-items Changing) Defs))
                         (capped 8 "links" (append (map (/. L (item "link" (make-string "new link: ~A" (field L "key")) "")) New)
                                                   (map (/. L (item "link" (make-string "link gone: ~A" (field L "key")) "")) Gone)))
                         (capped 5 "primitives changed" (primitive-items Defs [])))
      [obj ["areas" (map (/. A (append (area-count A) [["kinds" (verdict Changing A)]])) Areas)] ["notable" Notable]]))

(define item
  Kind Text Name -> [obj ["kind" Kind] ["text" Text] ["name" Name]])

\\ At most N items, then a count of the rest.
(define capped
  N What Items -> Items where (<= (length Items) N)
  N What Items -> (append (take N Items)
                          [(item (field (hd Items) "kind") (make-string "and ~A more ~A" (- (length Items) N) What) "")]))

(define still-items
  D -> (let S (field D "still")
         (if (empty? S) []
             [(item "still" (make-string "removed but still called: ~A, by ~A" (field D "local") (callers-text S)) (field D "name"))])))

\\ A changed arity, where a caller gives another number of arguments; one its callers changed with stays
\\ in the definition's details.
(define arity-items
  D -> (let A (field D "arity") M (field D "mismatched")
         (if (or (empty? A) (empty? M)) []
             [(item "arity" (make-string "arity ~A -> ~A: ~A; called with another number of arguments by ~A"
                                         (field A "before") (field A "after") (field D "local")
                                         (callers-text (mapcan (/. X (field X "callers")) M)))
                    (field D "name"))])))

(define binds-items
  D -> (append (map (/. B (item "arity" (make-string "~A binds ~A with ~A arguments; it takes ~A" (field D "local")
                                                     (field B "name") (field B "given") (field B "takes"))
                                (field D "name")))
                    (field D "binds"))
               (let U (field D "unbound")
                 (if (empty? U) []
                     [(item "still" (make-string "~A now binds ~A, which no C read here defines; it bound ~A" (field D "local")
                                                 (field U "name") (field U "was"))
                            (field D "name"))]))))

\\ A changed type, where a caller is one this change leaves alone, which the map cannot check against it;
\\ one whose callers all change with it stays in its definition's details.
(define type-items
  Touched D -> (let Left (filter (/. C (not (element? (field C "name") Touched))) (field D "callers"))
                 (if (or (empty? (field D "signature")) (empty? Left)) []
                     [(item "type" (make-string "type changed: ~A; called by ~A, which this change leaves alone"
                                                (field D "local") (callers-text Left))
                            (field D "name"))])))

\\ The names of the definitions a change adds or changes in files it does not add, which report adds to
\\ those of the files it adds, as what is changing: a caller not among them is one it leaves alone.
(define touched
  Defs -> (map (/. D (field D "name")) (filter (/. D (element? (field D "status") ["added" "changed"])) Defs)))

\\ Each primitive removed but still used, once.
(define primitive-still-items
  [] Seen -> (reverse Seen)
  [D | Ds] Seen -> (primitive-still-items Ds (fold-still (field D "primitives") (field D "name") Seen)))

(define fold-still
  [] _ Seen -> Seen
  [P | Ps] Owner Seen -> (fold-still Ps Owner Seen)
    where (or (not (field P "used")) (any? (/. S (= (field S "text") (still-text P))) Seen))
  [P | Ps] Owner Seen -> (fold-still Ps Owner [(item "still" (still-text P) Owner) | Seen]))

(define still-text
  P -> (make-string "primitive ~A removed, ~A" (field P "name") (field P "summary")))

\\ Each primitive once, with the most callers any of its arms' entries counts, but those removed and
\\ still used, which come first.
(define primitive-items
  [] Seen -> (map (fn primitive-item) (most-called (reverse Seen) []))
  [D | Ds] Seen -> (primitive-items Ds (fold-primitives (field D "primitives") (field D "name") Seen)))

(define fold-primitives
  [] _ Seen -> Seen
  [P | Ps] Owner Seen -> (fold-primitives Ps Owner Seen) where (field P "used")
  [P | Ps] Owner Seen -> (fold-primitives Ps Owner Seen) where (any? (/. S (= (hd S) (field P "name"))) Seen)
  [P | Ps] Owner Seen -> (fold-primitives Ps Owner [[(field P "name") (field P "change") (field P "count")
                                                    (field P "summary") Owner] | Seen]))

(define primitive-item
  [Name Change Count Summary Owner] ->
    (item "primitive" (make-string "primitive ~A ~A: ~A" Name Change
                                   (if (<= Count 3) Summary (make-string "~A Shen callers" Count)))
          Owner))

\\ Primitives by their callers' count, the most first.
(define most-called
  [] Sorted -> Sorted
  [P | Ps] Sorted -> (most-called Ps (by-callers P Sorted)))

(define by-callers
  P [] -> [P]
  P [Q | Qs] -> [P Q | Qs] where (> (nth 3 P) (nth 3 Q))
  P [Q | Qs] -> [Q | (by-callers P Qs)])

(define area-count
  A -> (let Files (field A "files")
            Defs (mapcan (/. F (field F "defs")) Files)
            Named (filter (/. D (not (element? (field D "kind") ["" "declare"]))) Defs)
            Forms (filter (/. D (= (field D "kind") "")) Defs)
            Count (/. S (length (filter (/. D (= (field D "status") S)) Named)))
            Parts (append (counted (Count "changed") "changed" "changed") (counted (Count "added") "added" "added")
                          (counted (Count "removed") "removed" "removed")
                          (counted (length Forms) "other form changed" "other forms changed")
                          (counted (length (filter (/. F (= (field F "status") "new")) Files)) "new file" "new files")
                          (counted (length (filter (/. F (= (field F "status") "removed")) Files)) "file removed" "files removed"))
         [obj ["name" (field A "name")] ["text" (if (empty? Parts) "no definition changed" (join ", " Parts))]]))

\\ What kind of change an area has: [obj ["kind" K] ["text" T]] for each kind it has, in this order.
\\ Interface, what the code the change leaves alone sees: an arity or a type changed where a caller is
\\ one the change leaves alone or none is found, a binding, exports, a datatype or a declare, a
\\ definition removed but still called. New: entry points, the definitions added that nothing but tests
\\ calls or that the change exports; other kinds of definition; helpers, those the change calls, but
\\ those it moved calls into; and new files. Gone: definitions and files removed that nothing calls.
\\ Effects: what a changed definition now may or no longer may do. Behaviour: the changed definitions
\\ that call or touch something else, apart from calls moved, then those whose calls, data, effects,
\\ arity and type stay, then other forms. Refactor: calls moved into definitions the change adds, and an
\\ arity or a type changed along with all its callers.
(define verdict
  Changing A ->
    (let Files (field A "files")
         Defs (mapcan (/. F (field F "defs")) Files)
         Plain (/. S (filter (/. D (and (= (field D "status") S) (not (element? (field D "kind") ["" "declare" "datatype"])))) Defs))
         Changed (Plain "changed")
         Added (Plain "added")
         Removed (Plain "removed")
         Types (filter (/. D (element? (field D "kind") ["declare" "datatype"])) Defs)
         Forms (filter (/. D (= (field D "kind") "")) Defs)
         Exports (filter (/. D (= (field D "key") "(export ...)")) Forms)
         NewFiles (filter (/. F (= (field F "status") "new")) Files)
         GoneFiles (filter (/. F (= (field F "status") "removed")) Files)
         Local (/. D (field D "local"))
         Names (/. Ds (dedupe (map Local Ds)))
         Outside? (/. D (let Cs (field D "callers")
                          (or (empty? Cs) (any? (/. C (not (element? (field C "name") Changing))) Cs))))
         Vias (mapcan (fn vias) Changed)
         Arity? (/. D (cons? (field D "arity")))
         Typed? (/. D (cons? (field D "signature")))
         Bound? (/. D (or (cons? (field D "binds")) (cons? (field D "unbound"))))
         Moved? (/. D (cons? (field D "moved")))
         Still? (/. D (cons? (field D "still")))
         Exported (mapcan (/. D (field D "gained")) Exports)
         Called? (/. D (and (any? (/. C (not (= (field C "group") "tests"))) (field D "callers"))
                            (not (element? (field D "local") Exported)) (not (element? (field D "name") Exported))))
         Entry? (/. D (element? (field D "kind") ["define" "defun" "function"]))
         Interface (append (phrase "arity of" (map (fn arity-text) (filter (/. D (and (Arity? D) (Outside? D))) Changed)))
                           (phrase "type of" (Names (filter (/. D (and (Typed? D) (Outside? D))) Changed)))
                           (phrase2 "binding of" "bindings of" (Names (filter Bound? (append Changed Added))))
                           (phrase "exports" Exported)
                           (phrase "no longer exports" (mapcan (/. D (field D "lost")) Exports))
                           (phrase "" (map (/. D (make-string "~A ~A ~A" (field D "kind") (Local D) (field D "status"))) Types))
                           (said (append (Names (filter Still? Removed))
                                         (mapcan (/. F (map (/. S (c-local (field S "name"))) (field F "still"))) GoneFiles))
                                 "removed but still called" "removed but still called"))
         New (append (phrase2 "entry point" "entry points" (Names (filter (/. D (and (Entry? D) (not (Called? D)))) Added)))
                     (phrase "" (map (/. D (field D "shown")) (filter (/. D (not (Entry? D))) Added)))
                     (phrase2 "helper" "helpers" (Names (filter (/. D (and (Entry? D) (Called? D) (not (element? (field D "name") Vias)))) Added)))
                     (map (/. F (let E (field F "entry")
                                  (if (empty? E) (cn "file " (field F "path"))
                                      (make-string "file ~A, ~A" (field F "path") (hd (phrase2 "entry point" "entry points" E))))))
                          NewFiles))
         Gone (append (phrase "" (Names (filter (/. D (not (Still? D))) Removed)))
                      (phrase2 "file" "files" (map (/. F (field F "path")) (filter (/. F (empty? (field F "still"))) GoneFiles))))
         Effects (some-of (mapcan (fn effect-change) Changed))
         Uses (filter (fn uses-else?) Changed)
         Same (filter (/. D (not (or (Arity? D) (Typed? D) (Bound? D) (Moved? D) (uses-else? D) (cons? (effect-change D))))) Changed)
         Behaviour (append (said (Names Uses) "calls or touches something else" "call or touch something else")
                           (said (Names Same) "keeps its calls, data and effects" "keep their calls, data and effects")
                           (phrase "" (map (/. D (make-string "~A ~A" (field D "key") (field D "status")))
                                           (filter (/. D (not (element? D Exports))) Forms))))
         Refactor (append (some-of (map (/. D (make-string "~A's calls moved into ~A" (Local D)
                                                         (join ", " (map (/. M (field (field M "via") "local")) (field D "moved")))))
                                        (filter Moved? Changed)))
                          (ended "arity of" (map (fn arity-text) (filter (/. D (and (Arity? D) (not (Outside? D)))) Changed)))
                          (ended "type of" (Names (filter (/. D (and (Typed? D) (not (Outside? D)))) Changed))))
      (mapcan (/. K (if (empty? (hd (tl K))) [] [[obj ["kind" (hd K)] ["text" (join "; " (hd (tl K)))]]]))
              [["interface" Interface] ["new" New] ["gone" Gone] ["effects" Effects] ["behaviour" Behaviour] ["refactor" Refactor]])))

\\ The names of the definitions a changed definition moved calls into.
(define vias
  D -> (map (/. M (field (field M "via") "name")) (field D "moved")))

(define arity-text
  D -> (let A (field D "arity") (make-string "~A ~A -> ~A" (field D "local") (field A "before") (field A "after"))))

\\ Whether a changed definition calls or touches something it did not, or no longer does, apart from the
\\ definitions it moved calls into.
(define uses-else?
  D -> (let Vias (vias D)
         (or (any? (/. C (not (element? (field C "name") Vias))) (field D "calls"))
             (any? (/. K (cons? (field D K))) ["uncalls" "writes" "unwrites" "reads" "unreads"]))))

\\ "guard now may call error", "describe no longer may write state": a definition's effects gained, then
\\ those lost.
(define effect-change
  D -> [] where (empty? (field D "effects"))
  D -> (let E (field D "effects")
            Gained (map (/. G (field G "effect")) (field E "gained"))
            Lost (map (/. G (field G "effect")) (field E "lost"))
         (append (if (empty? Gained) [] [(make-string "~A now may ~A" (field D "local") (listing Gained))])
                 (if (empty? Lost) [] [(make-string "~A no longer may ~A" (field D "local") (listing Lost))]))))

(define phrase
  _ [] -> []
  "" Xs -> [(some Xs)]
  Label Xs -> [(make-string "~A ~A" Label (some Xs))])

\\ Names and what they do, One for a single name and Many for more.
(define said
  [] _ _ -> []
  [X] One _ -> [(make-string "~A ~A" X One)]
  Xs _ Many -> [(make-string "~A ~A" (some Xs) Many)])

\\ An arity or a type that changed along with all its callers.
(define ended
  _ [] -> []
  What [X] -> [(make-string "~A ~A, with its callers changed too" What X)]
  What Xs -> [(make-string "~A ~A, with their callers changed too" What (some Xs))])

(define phrase2
  _ _ [] -> []
  One _ [X] -> [(make-string "~A ~A" One X)]
  _ Many Xs -> [(make-string "~A ~A" Many (some Xs))])

\\ At most four, else three and a count of the rest.
(define some
  Xs -> (listing Xs) where (<= (length Xs) 4)
  Xs -> (make-string "~A and ~A more" (join ", " (take 3 Xs)) (- (length Xs) 3)))

\\ Phrases as one, as some gives names.
(define some-of
  [] -> []
  Xs -> [(join "; " Xs)] where (<= (length Xs) 4)
  Xs -> [(make-string "~A and ~A more" (join "; " (take 3 Xs)) (- (length Xs) 3))])

(define counted
  0 _ _ -> []
  1 One _ -> [(make-string "1 ~A" One)]
  N _ Many -> [(make-string "~A ~A" N Many)])

(define show-summary
  S -> (let Notable (field S "notable")
         (do (map (/. A (do (output "~A: ~A~%" (field A "name") (field A "text"))
                       (map (/. K (output "  ~A: ~A~%" (field K "kind") (field K "text"))) (field A "kinds"))))
             (field S "areas"))
             (if (empty? Notable)
                 (output "Nothing to look at first: no definition left called after its removal, no caller giving a changed arity another number of arguments, no changed type with a caller this change leaves alone, no link between areas made or broken, no primitive's C changed.~%~%")
                 (do (output "Look at first:~%")
                     (map (/. I (output "  ~A~%" (field I "text"))) Notable)
                     (output "~%"))))))

(define assoc-file
  _ [] -> []
  P [[S P] | _] -> [S]
  P [_ | Fs] -> (assoc-file P Fs))

(define area-of
  Modules P -> P where (c-file? P)
  Modules P -> (let Ms (sources-holding Modules P) (if (empty? Ms) (directory P) (shown (hd Ms)))))

\\ A file as git's status gives it, A added, D deleted, M changed: a changed file may have no
\\ definitions on either side, as a header of types alone.
(define describe-file
  P _ unreadable _ _ _ _ _ -> [obj ["path" P] ["status" "unreadable"]]
  P _ _ unreadable _ _ _ _ -> [obj ["path" P] ["status" "base-unreadable"]]
  P "A" _ _ HeadRecords _ HeadIx _ -> (describe-whole "new" P (file-records P HeadRecords) HeadIx)
  P "D" _ _ _ BaseRecords HeadIx _ -> (describe-whole "removed" P (file-records P BaseRecords) HeadIx)
  P _ New Old HeadRecords BaseRecords HeadIx BaseIx ->
    (let C (compare Old New)
         Keys (append (hd (tl (tl C))) (hd C) (hd (tl C)))
      [obj ["path" P] ["status" ""]
           ["defs" (map (/. K (describe-definition K HeadIx BaseIx (rec-in K P HeadRecords) (rec-in K P BaseRecords)
                                                   (forms-of K New) (forms-of K Old)))
                        Keys)]]))

(define forms-of
  K Entries -> (map (fn entry-body) (filter (/. E (= (entry-key E) K)) Entries)))

(define file-records
  P Records -> (filter (/. R (= (rec-file R) P)) Records))

\\ A file added or removed whole: its definitions by kind, then its other forms by head, past a
\\ namespace's header; for a new one, the defines nothing in these sources calls, which are how it is
\\ used; for a removed one, those something still calls.
(define describe-whole
  Status P All Ix ->
    (let Records (filter (/. R (not (= (rec-kind R) ""))) All)
         Forms (filter (/. R (and (= (rec-kind R) "")
                                  (not (element? (rec-key R) ["(use ...)" "(import ...)" "(shadow ...)" "(export ...)" "(externals ...)"]))))
                       All)
         Kinds (dedupe (map (fn rec-kind) Records))
         Heads (dedupe (map (fn rec-key) Forms))
         Count (join ", " (append (map (/. K (make-string "~A ~A" (length (filter (/. R (= (rec-kind R) K)) Records)) K)) Kinds)
                                  (map (/. K (make-string "~A ~A" (length (filter (/. R (= (rec-key R) K)) Forms)) K)) Heads)))
         Defines (dedupe-by-name (filter (/. R (element? (rec-kind R) ["define" "function"])) Records) [])
         L (if (c-file? P) (fn c-local) (local (if (empty? Defines) "" (namespace-of (rec-name (hd Defines))))))
         Entry (if (= Status "new")
                   (map (/. R (L (rec-name R))) (filter (/. R (empty? (dict-get (ix-callers Ix) (rec-name R) []))) Defines))
                   [])
         Still (if (= Status "removed")
                   (mapcan (/. R (let Left (dict-get (ix-raw Ix) (rec-name R) [])
                                   (if (and (cons? Left) (not (has? (ix-defined Ix) (rec-name R))))
                                       [[obj ["name" (rec-name R)] ["callers" (named-objs (local "") Left)]]]
                                       [])))
                           Defines)
                   [])
      [obj ["path" P] ["status" Status] ["counts" (if (= Count "") "nothing" Count)]
           ["entry" Entry] ["still" Still]]))

(define rec-in
  K P Records -> (let Found (filter (/. R (and (= (rec-key R) K) (= (rec-file R) P))) Records)
                   (if (empty? Found) [] (hd Found))))

\\ The test targets: those that load a changed module or name another changed file, and how many of
\\ them each target that only runs others runs.
(define suites
  Dir Modules ChangedModules OtherFiles ->
    (let Aggregates (aggregates (fields-of (path-in Dir "aggregates")))
         Leaves (map (fn hd) Aggregates)
         Names (filter (/. L (not (element? (hd L) Leaves))) (fields-of (path-in Dir "names")))
         Naming (dedupe (mapcan (/. P (naming P Names)) OtherFiles))
         Targets (targets Modules (fields-of (path-in Dir "loads")))
         Covers (filter (/. T (or (element? T Naming)
                                  (any? (/. Tg (and (= (hd Tg) T) (any? (/. M (element? M ChangedModules)) (hd (tl Tg)))))
                                        Targets)))
                        (difference (dedupe (append (map (fn hd) Targets) Naming)) Leaves))
      [obj ["targets" Covers]
           ["aggregates" (map (/. A [obj ["name" (hd A)] ["runs" (length (intersection Covers (tl A)))]]) Aggregates)]]))

(define modules-only
  Dir Names -> (let Modules (map (fn read-module) (lines-of (path-in Dir "descriptors")))
                    Ms (named-as-changed Modules Names)
                 (do (show-suites (suites Dir Modules Ms [])) (shen-jit.exit 0))))

\\ Writing a report as text

(define show-report
  Report -> (let Areas (field Report "areas")
                 C (field Report "c")
              (do (if (empty? Areas) skip (show-summary (field Report "summary")))
                  (show-effects (field Report "effects"))
                  (show-lowered (field Report "lowered"))
                  (map (fn show-area) Areas)
                  (if (empty? Areas) (output "No Shen definition changed.~%") skip)
                  (if (empty? C) skip (output "~%C, which this does not read: ~A~%" (brief C)))
                  (if (empty? Areas) skip (show-links (field Report "links")))
                  (show-suites (field Report "suites")))))

\\ What the change does to what the code it leaves alone may do, by the definition it touches that
\\ causes it.
(define show-effects
  [] -> skip
  Groups -> (do (output "What it changes in what other code may do:~%")
                (map (/. G (output "  ~A~%" (field G "text"))) Groups)
                (output "~%")))

\\ What the lowerer makes now, where the change touches it.
(define show-lowered
  false -> skip
  L -> (do (output "What the lowerer makes of ~A, with this checkout's host and kernel at both sides:~%" (field L "of"))
           (if (not (empty? (field L "failed")))
               (output "  not compared: ~A~%" (field L "failed"))
               (do (map (/. X (output "  ~A~%" X)) (field L "lines"))
                   (map (/. G (output "    ~A~%" (field G "text"))) (field L "groups"))
                   (map (/. X (output "  ~A~%" X)) (field L "after"))
                   (if (= (field L "typed") "") skip (output "  typed code not compared: ~A~%" (field L "typed")))
                   (map (/. X (output "  typed code ~A~%" X)) (field L "unloaded"))))
           (output "~%")))

(define effect-text
  G -> (let Ds (field G "definitions")
            N (if (= (length Ds) 1) "1 definition" (make-string "~A definitions" (length Ds)))
            Way (field G "through")
         (if (= (field G "change") "now")
             (make-string "~A now may ~A~A, and so may ~A this change leaves alone: ~A" (field G "cause") (field G "effect")
                          (if (empty? Way) "" (cn ", through " (join " -> " Way))) N (brief Ds))
             (make-string "~A no longer may ~A, and neither may ~A this change leaves alone: ~A" (field G "cause")
                          (field G "effect") N (brief Ds)))))

(define show-area
  A -> (do (output "~A~%" (field A "name")) (map (show-file (field A "name")) (field A "files"))))

\\ A file under its area, its path left out where it is the area's name, as a C file's is.
(define show-file
  Area F -> (let P (field F "path") Status (field F "status")
         (cases (= Status "unreadable") (output "  ~A: does not read~%" P)
                (= Status "base-unreadable") (output "  ~A: the base's version does not read~%" P)
                (element? Status ["new" "removed"])
                  (do (output "  ~A (~A): ~A~%" P Status (field F "counts"))
                      (line "entry points, which nothing here calls:" (field F "entry"))
                      (map (/. S (output "        STILL CALLED: ~A, by ~A~%" (field S "name") (callers-text (field S "callers"))))
                           (field F "still")))
                true (do (if (= P Area) skip (output "  ~A~%" P))
                         (if (empty? (field F "defs")) (output "    no definition changed~%") skip)
                         (map (fn show-def) (field F "defs"))))))

(define show-def
  D -> (let Local (/. X (field X "local"))
            Added? (= (field D "status") "added")
            Callers (field D "callers")
            Still (field D "still")
         (do (output "    ~A ~A~%" (field D "status") (field D "shown"))
             (let A (field D "arity")
               (if (empty? A) skip (output "        arity changed: ~A -> ~A~%" (field A "before") (field A "after"))))
             (map (/. M (output "        called with ~A arguments, not ~A, by ~A~%" (field M "count")
                                (field (field D "arity") "after") (callers-text (field M "callers"))))
                  (field D "mismatched"))
             (let G (field D "signature")
               (if (empty? G) skip (output "        type was ~A, now ~A~%" (braced (field G "before")) (braced (field G "after")))))
             (let C (field D "clauses") (if (empty? C) skip (output "        ~A~%" (field C "summary"))))
             (map (/. P (output "        primitive ~A ~A (~A); ~A~%" (field P "name") (field P "change")
                                (field P "label") (field P "summary")))
                  (field D "primitives"))
             (line "used in the arms of primitives" (field D "through"))
             (map (/. B (output "        binds ~A with ~A arguments; it takes ~A~%" (field B "name") (field B "given") (field B "takes")))
                  (field D "binds"))
             (let E (field D "effects")
               (if (empty? E) skip
                   (do (line "may" (field E "may"))
                       (map (/. G (output "        now may ~A~A~%" (field G "effect")
                                          (if (empty? (field G "through")) "" (cn ", through " (join " -> " (field G "through"))))))
                            (field E "gained"))
                       (map (/. G (output "        no longer may ~A~%" (field G "effect"))) (field E "lost")))))
             (let U (field D "unbound")
               (if (empty? U) skip
                   (output "        NOW BINDS ~A, WHICH NO C READ HERE DEFINES; it bound ~A~%" (field U "name") (field U "was"))))
             (line "gained" (field D "gained"))
             (line "lost" (field D "lost"))
             (line (if Added? "calls" "now calls") (map Local (field D "calls")))
             (map (/. M (line (make-string "now through ~A:" (Local (field M "via"))) (map Local (field M "calls"))))
                  (field D "moved"))
             (line "no longer calls" (map Local (field D "uncalls")))
             (line (if Added? "writes" "now writes") (map (/. F (fact-text F "read by")) (field D "writes")))
             (line "no longer writes" (field D "unwrites"))
             (line (if Added? "reads" "now reads") (map (/. F (fact-text F "written by")) (field D "reads")))
             (line "no longer reads" (field D "unreads"))
             (cases (cons? Still) (output "        STILL CALLED BY ~A~%" (callers-text Still))
                    (cons? Callers) (output "        called by ~A~%" (callers-text Callers))
                    (= (field D "nocaller") true) (output "        no caller found~%")
                    true skip)
             (let B (field D "bindings") S (field D "shen")
               (cases (empty? B) skip
                      (empty? S) (output "        from Shen through ~A, which nothing here calls~%" (callers-text B))
                      true (output "        from Shen through ~A, called by ~A~%" (callers-text B) (callers-text S)))))))

\\ A Shen type in braces, as written after a define's name; a C signature, or a declare's type, as it is.
(define braced
  "" -> "none"
  T -> (make-string "{~A}" T) where (and (not (starts-with? "[" T)) (element? "-->" (split-on " " T)))
  T -> T)

\\ A property or global, with who is on the other side of it.
(define fact-text
  F Side -> (let Partners (dedupe (map (/. P (field P "local")) (field F "partners")))
              (if (empty? Partners) (field F "fact") (make-string "~A (~A ~A)" (field F "fact") Side (brief Partners)))))

(define show-links
  Links -> (let New (field Links "new") Gone (field Links "gone")
             (do (output "~%Links between areas~%")
                 (map (/. L (output "  new: ~A: ~A~%" (field L "key") (field L "reason"))) New)
                 (map (/. L (output "  gone: ~A: ~A~%" (field L "key") (field L "reason"))) Gone)
                 (if (and (empty? New) (empty? Gone)) (output "  none new or gone~%") skip))))

(define show-suites
  false -> skip
  S -> (do (output "~%Test targets that load what changed or name its files: ~A~%" (words (field S "targets")))
           (output "  ~A~%" (join "; " (map (/. A (make-string "~A runs ~A of them" (field A "name") (field A "runs")))
                                            (field S "aggregates"))))))

\\ Writing a report as JSON

(define json
  [obj | Pairs] -> (make-string "{~A}" (join "," (map (/. P (make-string "~A:~A" (json-string (hd P)) (json (hd (tl P))))) Pairs)))
  true -> "true"
  false -> "false"
  X -> (json-string X) where (string? X)
  X -> (str X) where (number? X)
  Xs -> (make-string "[~A]" (join "," (map (fn json) Xs))) where (or (cons? Xs) (empty? Xs))
  X -> (json-string (str X)))

\\ A string's bytes, a byte that does not begin a sequence of UTF-8 written U+FFFD, as a browser shows
\\ it, so that the JSON is UTF-8 as JSON must be: a C string or a Shen one, as "c#255;", may hold any.
\\ Made a byte at a time, as the code of a function the page draws may run to a hundred thousand.
(define json-string
  S -> (bytes->text (reverse (json-bytes S 0 (shen-jit.bytes-length S) [34]))))

(define json-bytes
  _ I N Acc -> [34 | Acc] where (>= I N)
  S I N Acc -> (let B (shen-jit.u8 S I)
                 (if (< B 128)
                     (json-bytes S (+ I 1) N (prepend (json-char B) Acc))
                     (let K (continued B)
                       (if (and (number? K) (continuations? S (+ I 1) K N (second-low B) (second-high B)))
                           (json-bytes S (+ I (+ K 1)) N (prepend (bytes-of S I (+ I (+ K 1))) Acc))
                           (json-bytes S (+ I 1) N (prepend [92 117 102 102 102 100] Acc)))))))

(define prepend
  [] Acc -> Acc
  [B | Bs] Acc -> (prepend Bs [B | Acc]))

\\ How many bytes follow a first byte of UTF-8, none for one that cannot begin a sequence.
(define continued
  N -> (cases (and (>= N 194) (<= N 223)) 1
              (and (>= N 224) (<= N 239)) 2
              (and (>= N 240) (<= N 244)) 3
              true none))

\\ K bytes from I, each a continuation, the first from Low to High.
(define continuations?
  _ _ 0 _ _ _ -> true
  _ I _ N _ _ -> false where (>= I N)
  S I K N Low High -> (let B (shen-jit.u8 S I)
                        (and (>= B Low) (<= B High) (continuations? S (+ I 1) (- K 1) N 128 191))))

\\ The range of the byte after a first one, as a sequence may not be overlong, a surrogate or past
\\ U+10FFFF.
(define second-low
  224 -> 160
  240 -> 144
  _ -> 128)

(define second-high
  237 -> 159
  244 -> 143
  _ -> 191)

\\ Quotes and backslashes escaped, and < as \u003c, so that the JSON can sit in a script element, and the
\\ other control bytes as \u00XX, as JSON asks.
(define json-char
  34 -> [92 34]
  92 -> [92 92]
  60 -> [92 117 48 48 51 99]
  10 -> [92 110]
  9 -> [92 116]
  B -> [92 117 48 48 (if (< B 16) 48 49) (hex-digit (if (< B 16) B (- B 16)))] where (< B 32)
  B -> [B])

(define hex-digit
  D -> (if (< D 10) (+ D 48) (+ D 87)))

\\ A string of bytes.
(define bytes->text
  Bs -> (let N (length Bs) B (shen-jit.bytes N)
          (do (fill-bytes B 0 Bs) (shen-jit.bytes->string B 0 N))))

(define fill-bytes
  _ _ [] -> true
  B I [X | Xs] -> (do (shen-jit.u8! B I X) (fill-bytes B (+ I 1) Xs)))

(define named-as-changed
  Modules Names -> (let Ms (map (/. N (let M (named-modules Modules N)
                                        (if (cons? M) (hd M) (error "change-map: no module ~A" N))))
                                Names)
                     (do (output "Modules taken as changed: ~A~%" (words (map (fn shown) Ms))) Ms)))

(define aggregates
  Lines -> (map (/. A [A | (map (/. L (hd (tl L))) (filter (/. L (= (hd L) A)) Lines))])
                (dedupe (map (fn hd) Lines))))

\\ The targets that name Path, or a directory above it.
(define naming
  Path Names -> (dedupe (mapcan (/. L (let P (hd (tl L))
                                        (if (or (= P Path) (starts-with? (cn P "/") Path)) [(hd L)] [])))
                                Names)))

)
