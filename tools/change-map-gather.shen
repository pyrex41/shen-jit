\\ What a change did to Shen/JIT, gathered for tools/change-map.shen, which it then runs: a module,
\\ tools/change-map-gather.shenmod, run as a script, which make change-map does.
\\   shen-jit script tools/change-map-gather.shenmod SHEN [BASE]          from BASE (main) to the working tree
\\   shen-jit script tools/change-map-gather.shenmod SHEN BASE HEAD       from BASE to the commit HEAD, written out
\\                                              for it in a temporary directory, with .deps linked
\\   shen-jit script tools/change-map-gather.shenmod SHEN --modules NAME...   as if those modules changed:
\\                                              names in lib/, or paths
\\   shen-jit script tools/change-map-gather.shenmod SHEN --html FILE [BASE [HEAD]]   the same as a page, FILE,
\\                                              which tools/change-map.html draws from the report as JSON
\\ SHEN is the shen-jit that runs the analysis, the copies of the tests and the C reader.
\\
\\ A change is taken from where HEAD, or the working tree, leaves BASE's history: their merge base, which is
\\ BASE itself when BASE is an ancestor, so a branch is read without what BASE has gained since. Into a
\\ directory, DIR, it writes what tools/change-map.shen reads (its header says what each file holds): the
\\ descriptors, the Shen outside modules, the changed files with the base's copies under DIR/old, the commit
\\ message or the subjects of several; where a change touches C, or Shen that binds C with define-foreign, the
\\ facts tools/check-roots.shen reads with Tree-sitter, if make deps-tree-sitter has run, into DIR/c-head and
\\ DIR/c-base; where it touches the primitives' table, the instructions, the object types or the VM's fields,
\\ those at each side, in DIR/inventory; for a page, what the cases it adds to the tests compute at each side,
\\ in DIR/outcome; where it touches the lowerer, the port or a program lowered as a test, what make generated
\\ makes of those at each side, in DIR/lower-base and DIR/lower-head, and the typed code that each side's own
\\ build lowers, of lib/'s modules, of the typed programs among the head's tests and of the tests the change
\\ touches, as they run, which tools/change-map-typed.shen writes into DIR/lower-SIDE/build/typed, or why it
\\ could not, into DIR/typed-failed; and with SUITES=1, or for modules, the test targets with what each
\\ loads and names, from what make -n prints for it and what that reaches.
\\ CHANGE_MAP_DIR=DIR keeps what it gathered there. CHANGE_MAP_SECONDS=N gives it N seconds in all: what it
\\ runs, the builds and the tests, waits no longer than what is left of them, and what has none left is not
\\ run, which the page says. CHANGE_MAP_PROGRESS=1 says each step on standard error as it begins.
\\
\\ Git is read through lib/git, files through lib/fs, and make, the C compiler, sh for tools/tree-sitter-c.sh,
\\ and shen-jit for the analysis, the C reader and the tests run as programs of their own, through
\\ lib/process, with lists of arguments, never through a shell.

(shen.x.namespace change-map-gather
  (use shen-jit)
  (use buffer)
  (use io)
  (use fs)
  (use git)
  (use process)
  (import result ok err)
  (import process exited signalled)
  (externals [*argv* *sterror* cwd environment stdin stdout stderr group null file append entry-limit
              name-byte-limit depth-limit continue directory symlink names])
  (export main gather)

\\ Errors and messages

(define die
  Text -> (simple-error (cn "change-map: " Text)))

(define say
  Text -> (pr (cn Text "c#10;") (value *sterror*)))

\\ With CHANGE_MAP_PROGRESS set, each step said on standard error as it begins, with the seconds since the
\\ map began, which the waiting page of tools/change-history.shen shows.
(define say-step
  Text -> (if (value *progress*)
              (say (make-string "change-map: ~A s, ~A" (shen-jit.truncate (- (get-time unix) (value *started*))) Text))
              skip))

(define ok!
  _ (:ok X) -> X
  What (:err E) -> (die (make-string "~A: ~A" What (io.error-message E))))

\\ Strings, as bytes

(define size
  S -> (shen-jit.bytes-length S))

(define byte
  S I -> (shen-jit.u8 S I))

(define part
  S From To -> (shen-jit.bytes->string S From (- To From)))

\\ What follows From in S, empty from its end on.
(define after
  S From -> (if (>= From (size S)) "" (part S From (size S))))

\\ Where Sub is in S, at From or after, or -1.
(define index-of
  Sub S From -> (index-from Sub (size Sub) S From (- (size S) (size Sub))))

(define index-from
  _ _ _ I Last -> -1 where (> I Last)
  Sub N S I _ -> I where (same-at? Sub N S I 0)
  Sub N S I Last -> (index-from Sub N S (+ I 1) Last))

(define same-at?
  _ N _ _ N -> true
  Sub N S I K -> (same-at? Sub N S I (+ K 1)) where (= (byte Sub K) (byte S (+ I K)))
  _ _ _ _ _ -> false)

(define has?
  Sub S -> (>= (index-of Sub S 0) 0))

(define prefix?
  P S -> (and (<= (size P) (size S)) (same-at? P (size P) S 0 0)))

(define suffix?
  P S -> (and (<= (size P) (size S)) (same-at? P (size P) S (- (size S) (size P)) 0)))

\\ S cut at each byte B.
(define pieces
  B S -> (pieces-from B S 0 0 (size S) []))

(define pieces-from
  _ S Start N N Acc -> (reverse [(part S Start N) | Acc])
  B S Start I N Acc -> (pieces-from B S (+ I 1) (+ I 1) N [(part S Start I) | Acc]) where (= (byte S I) B)
  B S Start I N Acc -> (pieces-from B S Start (+ I 1) N Acc))

\\ A text's lines, without the empty one after its last newline.
(define lines
  "" -> []
  S -> (let Ps (reverse (pieces 10 S))
         (reverse (if (= (hd Ps) "") (tl Ps) Ps))))

(define unlines
  [] -> ""
  [L | Ls] -> (cn L (cn "c#10;" (unlines Ls))))

(define join-with
  _ [] -> ""
  _ [S] -> S
  Sep [S | Ss] -> (cn S (cn Sep (join-with Sep Ss))))

(define joined
  [] -> ""
  [S | Ss] -> (cn S (joined Ss)))

(define final
  [X] -> X
  [_ | Xs] -> (final Xs))

(define final-ones
  N L -> (let Count (length L)
           (if (> Count N) (drop-first (- Count N) L) L)))

(define drop-first
  0 L -> L
  N [_ | L] -> (drop-first (- N 1) L))

(define blank?
  B -> (or (= B 32) (= B 9)))

(define skip-blank
  S I -> (if (and (< I (size S)) (blank? (byte S I))) (skip-blank S (+ I 1)) I))

(define back-blank
  S End Start -> (if (and (> End Start) (blank? (byte S (- End 1)))) (back-blank S (- End 1) Start) End))

(define trim
  S -> (let Start (skip-blank S 0)
         (part S Start (back-blank S (size S) Start))))

(define trim-end
  S -> (part S 0 (back-blank S (size S) 0)))

\\ Each run of blanks as one space.
(define squeeze
  S -> (joined (squeeze-from S 0 0 (size S) [])))

(define squeeze-from
  S Start N N Acc -> (reverse [(part S Start N) | Acc])
  S Start I N Acc -> (let E (skip-blank S I)
                       (squeeze-from S E E N [" " (part S Start I) | Acc])) where (blank? (byte S I))
  S Start I N Acc -> (squeeze-from S Start (+ I 1) N Acc))

\\ The bytes of S from I that satisfy Ok, and where they end.
(define run-end
  S I Ok -> (if (and (< I (size S)) (Ok (byte S I))) (run-end S (+ I 1) Ok) I))

(define digit?
  B -> (and (>= B 48) (<= B 57)))

(define upper?
  B -> (and (>= B 65) (<= B 90)))

(define letter?
  B -> (or (upper? B) (and (>= B 97) (<= B 122))))

(define word-byte?
  B -> (or (letter? B) (digit? B) (= B 95)))

(define bytes<
  A B -> (bytes-below A B 0 (size A) (size B)))

(define bytes-below
  _ _ I I NB -> (< I NB)
  _ _ I _ I -> false
  A B I NA NB -> (let X (byte A I)
                      Y (byte B I)
                   (cases (< X Y) true
                          (> X Y) false
                          true (bytes-below A B (+ I 1) NA NB))))

\\ Lists

(define sort-by
  _ [] -> []
  _ [X] -> [X]
  Less L -> (let Halves (halves L [] [])
              (merge-by Less (sort-by Less (hd Halves)) (sort-by Less (hd (tl Halves))))))

(define halves
  [] A B -> [A B]
  [X | Xs] A B -> (halves Xs B [X | A]))

(define merge-by
  _ [] Ys -> Ys
  _ Xs [] -> Xs
  Less [X | Xs] [Y | Ys] -> [Y | (merge-by Less [X | Xs] Ys)] where (Less Y X)
  Less [X | Xs] Ys -> [X | (merge-by Less Xs Ys)])

(define dedupe
  [X X | Rest] -> (dedupe [X | Rest])
  [X | Rest] -> [X | (dedupe Rest)]
  [] -> [])

(define sorted-unique
  L -> (dedupe (sort-by (fn bytes<) L)))

(define filter
  _ [] -> []
  Ok [X | Xs] -> [X | (filter Ok Xs)] where (Ok X)
  Ok [_ | Xs] -> (filter Ok Xs))

\\ L without later copies of what it holds.
(define firsts
  L -> (firsts-of L (shen.dict 256)))

(define firsts-of
  [] _ -> []
  [X | Xs] Seen -> (firsts-of Xs Seen) where (in? Seen X)
  [X | Xs] Seen -> (do (shen.dict-> Seen X true) [X | (firsts-of Xs Seen)]))

(define in?
  Dict Key -> (trap-error (shen.<-dict Dict Key) (/. E false)))

\\ Files

(define read-text
  Path -> (buffer.string (ok! Path (io.read-file Path 1073741824))))

(define write-text
  Path Text -> (do (ok! Path (io.write-file Path (buffer.from-string Text))) Path))

(define append-text
  Path Text -> (write-text Path (cn (read-text Path) Text)))

(define text-or-empty
  Path -> (if (= (kind-of Path) file) (read-text Path) ""))

(define kind-of
  Path -> (kind-result (fs.lstat Path)))

\\ What Path is once its links are followed, as test -f and -d see it.
(define stat-kind
  Path -> (kind-result (fs.stat Path)))

(define kind-result
  (:ok Info) -> (fs.kind Info)
  (:err _) -> none)

(define mkdirs
  Path -> (ok! Path (fs.mkdirs Path)))

(define absolute-path
  Path -> (ok! Path (fs.resolve Path)))

(define real-path
  Path -> (ok! Path (fs.real-path Path)))

(define getenv
  Name -> (let V (fs.getenv Name) (if (empty? V) "" (hd V))))

(define temp-directory
  Prefix -> (let Parent (getenv "TMPDIR")
              (ok! "a temporary directory" (fs.temp-directory (if (= Parent "") "/tmp" Parent) Prefix))))

\\ Every entry from Root down, as [Path Kind], one below another first, links not followed.
(define walked
  Root -> (let Found (vector 1)
               _ (vector-> Found 1 [])
               _ (ok! Root (fs.walk Root [[entry-limit 1000000] [name-byte-limit 67108864] [depth-limit 256]]
                             (/. Info Depth
                               (do (vector-> Found 1 [[(fs.path Info) (fs.kind Info)] | (<-vector Found 1)])
                                   continue))))
            (<-vector Found 1)))

\\ Path and all below it; nothing where it is absent.
(define remove-tree
  Path -> (if (= (kind-of Path) none)
              skip
              (do (map (fn remove-entry) (walked Path)) skip)))

(define remove-entry
  [Path directory] -> (ok! Path (fs.remove-directory Path))
  [Path _] -> (ok! Path (fs.remove-file Path)))

\\ The files and links below Root/Dir, as paths from Root, in byte order.
(define files-below
  Root Dir -> (let Top (fs.join Root Dir)
                (if (= (stat-kind Top) directory)
                    (let Entries (reverse (walked Top))
                         Prefix (cn (hd (hd Entries)) "/")
                      (sorted-unique (mapcan (/. E (if (element? (hd (tl E)) [file symlink])
                                                       [(fs.join Dir (after (hd E) (size Prefix)))]
                                                       []))
                                             (tl Entries))))
                    [])))

\\ The names in Root/Dir, or none where it cannot be listed.
(define listed
  Root Dir -> (let Got (fs.list (fs.join Root Dir) [[entry-limit 1000000] [name-byte-limit 67108864]])
                (if (= (kind-of (fs.join Root Dir)) directory) (ok! Dir Got) [])))

\\ From under Root to the same path under To, and its directories, files only.
(define copy-into
  Root Path To -> (cases (= (stat-kind (fs.join Root Path)) directory)
                           (do (map (/. F (copy-into Root F To)) (files-below Root Path)) skip)
                         (= (stat-kind (fs.join Root Path)) file)
                           (let Target (fs.join To Path)
                                _ (mkdirs (fs.parent Target))
                             (do (ok! Target (fs.write-replace Target (ok! Path (io.read-file (fs.join Root Path) 1073741824))))
                                 skip))
                         true skip))

\\ Processes: each in a group of its own, so that stopping it stops what it started.

\\ How long the map may still take, in ms: what CHANGE_MAP_SECONDS gives it from its start, else a day.
\\ Every wait here keeps to it, so that a map given a time leaves nothing running once it is over.
(define left
  -> (ms-until (value *deadline*)))

(define ms-until
  Time -> (let Ms (shen-jit.truncate (* 1000 (- Time (get-time unix))))
            (if (> Ms 0) Ms 0)))

\\ When two runs started at once must end: two minutes on, or the map's end where that comes first, as
\\ waiting two minutes for each in turn would give the second four.
(define two-minutes
  -> (min (+ (get-time unix) 120) (value *deadline*)))

\\ Each child is in *running* until it is waited for, so that where a step fails with two started, or a
\\ wait fails, cleanup stops what still runs before it removes the directory those write into.
(define start
  Program Args Options -> (let Child (ok! Program (process.spawn Program Args Options))
                               _ (set *running* [Child | (value *running*)])
                            Child))

\\ The exit code of Child, once it ends, or stopped where it runs past Ms and its group is killed.
(define finish
  Child Ms -> (let Status (ok! "wait" (process.wait Child Ms))
                   Code (if (empty? Status) (stop Child) (code-of (hd Status)))
                   _ (process.close Child)
                   _ (set *running* (remove Child (value *running*)))
                Code))

\\ A child a failed step left running, stopped, as far as it can be.
(define stop-left
  Child -> (trap-error (do (stop Child) (process.close Child)) (/. E skip)))

(define stop
  Child -> (do (process.kill Child) (ok! "wait" (process.wait Child 60000)) stopped))

(define code-of
  (:exited Code) -> Code
  (:signalled Signal) -> (+ 128 Signal))

\\ Program run in Cwd, with Env's settings, its output and errors in the file Out.
(define start-to
  Program Args Cwd Env Out -> (do (write-text Out "")
                                  (start Program Args [[cwd Cwd] [environment Env] [stdin null]
                                                       [stdout [append Out]] [stderr [append Out]] [group true]])))

(define run-to
  Program Args Cwd Env Out Ms -> (finish (start-to Program Args Cwd Env Out) Ms))

\\ make, as a program of its own, not as part of the make that may have started this, and with no heap
\\ limit, as a build has none: an older lowerer's stage 0 needs more than one a map may run under.
(define own-make
  -> [["MAKEFLAGS" ""] ["MFLAGS" ""] ["MAKELEVEL" ""] ["SHEN_JIT_MAX_HEAP" ""]])

(define last-line
  Path -> (let Ls (lines (text-or-empty Path)) (if (empty? Ls) "" (final Ls))))

\\ Git

\\ The commit Spec names.
(define revision
  Repo Spec -> (let Id (trap-error (git.resolve-revision Repo Spec) (/. E (die (cn "no commit " Spec))))
                    Commit (peeled Repo Id)
                 (if (= Commit none) (die (cn "no commit " Spec)) Commit)))

(define peeled
  Repo Id -> (let O (git.read-object Repo Id)
               (cases (= (fst O) "commit") Id
                      (= (fst O) "tag") (peeled Repo (header-value (buffer.string (snd O)) "object"))
                      true none)))

(define short
  Id -> (part Id 0 8))

(define header-value
  Text Key -> (header-in (lines Text) (cn Key " ")))

(define header-in
  [] _ -> ""
  ["" | _] _ -> ""
  [L | _] P -> (after L (size P)) where (prefix? P L)
  [_ | Ls] P -> (header-in Ls P))

(define commit-text
  Repo Id -> (buffer.string (snd (git.read-object Repo Id))))

\\ A commit's message: what follows its headers.
(define commit-body
  Text -> (let I (index-of "c#10;c#10;" Text 0)
            (if (< I 0) "" (after Text (+ I 2)))))

\\ The first paragraph of a message, its lines joined, as git log's %s gives it.
(define subject
  Body -> (join-with " " (first-paragraph (lines Body))))

(define first-paragraph
  [] -> []
  ["" | _] -> []
  [L | Ls] -> [L | (first-paragraph Ls)])

(define commit-time
  Text -> (let Fields (reverse (pieces 32 (header-value Text "committer")))
            (if (empty? (tl Fields)) 0 (hd (read-from-string (hd (tl Fields)))))))

\\ Every commit Ids reach, themselves included, marked in Seen.
(define mark-reached
  _ [] Seen -> Seen
  Repo [Id | Ids] Seen -> (mark-reached Repo Ids Seen) where (in? Seen Id)
  Repo [Id | Ids] Seen -> (do (shen.dict-> Seen Id true)
                              (mark-reached Repo (append (git.commit-parents Repo Id) Ids) Seen)))

\\ The commits Head reaches and Base does not, oldest first, as git log --reverse Base..Head gives them: it
\\ takes the newest by committer date of those reached, the first reached among equals, so that a line of
\\ commits keeps its order whatever their dates.
(define range-commits
  Repo Base Head -> (let Out (mark-reached Repo [Base] (shen.dict 4096))
                      (if (in? Out Head)
                          []
                          (do (shen.dict-> Out Head true)
                              (date-walk Repo [(queued Repo Head 0)] 1 Out [])))))

\\ A commit waiting in the walk: [Time Order Id].
(define queued
  Repo Id Order -> [(commit-time (commit-text Repo Id)) Order Id])

(define date-walk
  _ [] _ _ Acc -> Acc
  Repo Queue Order Out Acc ->
    (let Next (newest Queue (hd Queue))
         Id (hd (tl (tl Next)))
         Parents (filter (/. P (not (in? Out P))) (git.commit-parents Repo Id))
         _ (map (/. P (shen.dict-> Out P true)) Parents)
         Added (map (/. N (queued Repo (hd (tl N)) (hd N))) (numbered Parents Order))
      (date-walk Repo (append (remove Next Queue) Added) (+ Order (length Parents)) Out [Id | Acc])))

(define newest
  [] Best -> Best
  [[T O Id] | Q] [BT BO BId] -> (newest Q [T O Id]) where (or (> T BT) (and (= T BT) (< O BO)))
  [_ | Q] Best -> (newest Q Best))

(define numbered
  [] _ -> []
  [X | Xs] N -> [[N X] | (numbered Xs (+ N 1))])

\\ What the change says of itself: a commit's message, or the subjects of several.
(define message
  Repo Base Head -> (let Ids (range-commits Repo Base Head)
                      (cases (empty? Ids) ""
                             (empty? (tl Ids)) (cn (commit-body (commit-text Repo (hd Ids))) "c#10;")
                             true (unlines (map (/. Id (make-string "~A ~A" (short Id)
                                                         (subject (commit-body (commit-text Repo Id)))))
                                                Ids)))))

(define status-code
  "T" -> "M"
  C -> C)

\\ Each changed file as [Status Path Change], in path order, untracked files among the others; Change is
\\ none for those, which are new.
(define changed-files
  Repo Base worktree -> (by-path (append (map (fn change-row) (git.worktree-changes Repo [Base]))
                                         (map (/. P ["A" P none]) (untracked Repo))))
  Repo Base Head -> (by-path (map (fn change-row) (git.revision-changes Repo Base Head))))

(define change-row
  C -> [(status-code (git.change-code C)) (git.change.path C) C])

(define by-path
  Rows -> (sort-by (/. A B (bytes< (hd (tl A)) (hd (tl B)))) Rows))

(define untracked
  Repo -> (mapcan (/. R (if (and (= (fst R) "??") (not (= (snd R) ".deps"))) [(snd R)] []))
                  (git.status-records Repo git.all)))

\\ The base's copy of a changed file, under Dir/old.
(define write-old
  _ _ ["A" _ _] -> skip
  Repo Dir [_ Path C] -> (let E (hd (git.change.before C))
                           (write-blob Repo (git.entry.id E) (git.entry.mode E) (fs.join Dir (fs.join "old" Path)))))

(define write-blob
  Repo Id Mode Path -> (let Body (snd (git.read-object Repo Id))
                            _ (mkdirs (fs.parent Path))
                         (if (= Mode 40960)
                             (ok! Path (fs.symlink (buffer.string Body) Path))
                             (do (ok! Path (fs.write-replace Path Body)) skip))))

\\ C, where a change touches it or Shen that binds it by name, and make deps-tree-sitter has run: the facts
\\ of each function, from check-roots.shen over Tree-sitter, with this tree's tools and libraries: all C
\\ that the runtime links or that calls it, at the head, with the changed files whole; and the changed files
\\ at the base, with each other file read only for the names it declares, the same there.

(define c-path?
  P -> (or (suffix? ".c" P) (suffix? ".h" P)))

(define binds
  Here Dir Changed -> (mapcan (/. Row (let P (hd (tl Row))
                                        (if (and (suffix? ".shen" P)
                                                 (or (binds-c? (fs.join Here P)) (binds-c? (fs.join Dir (fs.join "old" P)))))
                                            [P] [])))
                              Changed))

(define binds-c?
  Path -> (and (= (stat-kind Path) file) (has? "define-foreign" (read-text Path))))

(define read-c
  G Changed -> (let Tool (slot G 1)
                    Root (fs.parent Tool)
                    Dir (slot G 2)
                    Out (fs.join Dir "c-adapter")
                    Code (finish (start "sh" [(fs.join Tool "tree-sitter-c.sh") (fs.join Root "build/tree-sitter-c")]
                                        [[cwd (slot G 3)] [environment (tree-sitter-sources)] [stdin null]
                                         [stdout [file Out]]])
                                 (left))
                    Built (lines (text-or-empty Out))
                 (if (and (= Code 0) (cons? Built) (cons? (tl Built)))
                     (c-sides G Changed (hd Built) (hd (tl Built)))
                     (say "change-map: C not read"))))

\\ Tree-sitter's sources, where given, as absolute paths, since the tree may be read in another directory.
(define tree-sitter-sources
  -> (mapcan (/. Name (let V (getenv Name)
                        (if (and (not (= V "")) (= (stat-kind V) directory)) [[Name (absolute-path V)]] [])))
             ["TREE_SITTER_SOURCE" "TREE_SITTER_C_SOURCE"]))

(define all-c
  Here -> (append (sorted-unique (append (map (/. N (fs.join "src/runtime" N))
                                              (filter (fn c-path?) (listed Here "src/runtime")))
                                         (if (= (stat-kind (fs.join Here "include/shen.h")) file) ["include/shen.h"] [])))
                  (filter (fn c-path?) (files-below Here "lib"))))

(define c-sides
  G Changed Adapter Grammar ->
    (let Here (slot G 3)
         Dir (slot G 2)
         Touched (mapcan (/. Row (if (c-path? (hd (tl Row))) [(hd (tl Row))] [])) Changed)
         ChangedC (mapcan (/. Row (if (and (c-path? (hd (tl Row))) (not (= (hd Row) "D"))) [(hd (tl Row))] [])) Changed)
         All (all-c Here)
         Head (map (/. F (c-entry F F (element? F Touched))) (firsts (append All ChangedC)))
         Base (append (mapcan (/. Row (if (and (c-path? (hd (tl Row))) (not (= (hd Row) "A")))
                                          [(c-entry (fs.join Dir (fs.join "old" (hd (tl Row)))) (hd (tl Row)) true)] []))
                              Changed)
                      (mapcan (/. F (if (element? F Touched) [] [(c-entry F F names)])) All))
         _ (c-facts G Adapter Grammar Head (fs.join Dir "c-head"))
      (c-facts G Adapter Grammar Base (fs.join Dir "c-base"))))

(define c-entry
  File Name Full -> (make-string "[~S ~S ~A]" File Name Full))

(define c-facts
  G Adapter Grammar Entries Out ->
    (let Tool (slot G 1)
         Log (fs.join (slot G 2) "c-log")
         Code (run-to (slot G 0)
                      ["eval" "-e" (make-string "(set treesitter.*adapter-files* [~S])" Adapter)
                              "-m" (fs.join Tool "check-roots.shenmod")
                              "-e" (make-string "(check-roots.facts ~S [~A] ~S)" Grammar (join-with " " Entries) Out)]
                      (slot G 3) [["SHEN_JIT_PATH" (fs.join (fs.parent Tool) "lib")]] Log (left))
      (if (= Code 0)
          skip
          (do (say "change-map: reading C failed:")
              (map (fn say) (final-ones 3 (lines (text-or-empty Log))))
              (if (= (kind-of Out) none) skip (ok! Out (fs.remove-file Out)))))))

\\ The runtime's inventories, where the change touches the file that holds one: the primitives with their
\\ arities (prims.c's table), the instructions with their operand counts (ops.h), the object types with
\\ their layouts (value.h) and the VM's fields with their types (vm.h), a line NAME<TAB>DETAIL each, in
\\ DIR/inventory/KIND.base and KIND.head, empty at a side without the file.

(define inventories
  G Changed -> (let Dir (slot G 2)
                    _ (mkdirs (fs.join Dir "inventory"))
                 (map (/. Spec (inventory-side G Changed (hd Spec) (hd (tl Spec))))
                      [["primitives" "src/runtime/prims.c"] ["instructions" "src/runtime/ops.h"]
                       ["types" "src/runtime/value.h"] ["vm" "src/runtime/vm.h"]])))

(define inventory-side
  G Changed Kind File ->
    (let Status (mapcan (/. Row (if (= (hd (tl Row)) File) [(hd Row)] [])) Changed)
         Dir (slot G 2)
         Out (fs.join Dir (cn "inventory/" Kind))
      (if (empty? Status)
          skip
          (do (write-text (cn Out ".head")
                          (if (= (hd Status) "D") "" (unlines (inventory Kind (read-text (fs.join (slot G 3) File))))))
              (write-text (cn Out ".base")
                          (if (= (hd Status) "A") ""
                              (unlines (inventory Kind (read-text (fs.join Dir (fs.join "old" File)))))))))))

(define inventory
  "primitives" Text -> (primitive-lines (lines Text) false [])
  "instructions" Text -> (mapcan (fn instruction-line) (lines Text))
  "types" Text -> (type-lines (lines Text) false false "" "" [])
  "vm" Text -> (vm-lines (lines Text) false false "" []))

\\ The primitive_table entries {"NAME", ARITY, ...}.
(define primitive-lines
  [] _ Acc -> (reverse Acc)
  [L | Ls] _ Acc -> (primitive-lines Ls true Acc) where (table-start? L)
  [L | Ls] true Acc -> (primitive-lines Ls false Acc) where (prefix? "};" L)
  [L | Ls] true Acc -> (primitive-lines Ls true (primitive-entries L Acc))
  [_ | Ls] T Acc -> (primitive-lines Ls T Acc))

(define table-start?
  L -> (let I (index-of "primitive_table[]" L 0)
            J (if (< I 0) -1 (run-end L (+ I 17) (= 32)))
         (and (>= J 0) (< J (size L)) (= (byte L J) 61)
              (let K (run-end L (+ J 1) (= 32))
                (and (< K (size L)) (= (byte L K) 123))))))

(define primitive-entries
  S Acc -> (let I (index-of "{c#34;" S 0)
                Rest (if (< I 0) "" (after S (+ I 2)))
                J (if (< I 0) -1 (index-of "c#34;," Rest 0))
             (if (< J 0)
                 Acc
                 (let Name (part Rest 0 J)
                      More (after Rest (+ J 2))
                      Arity (part More (skip-blank More 0) (run-end More (skip-blank More 0) (fn arity-byte?)))
                   (primitive-entries More [(make-string "~A	~A" Name Arity) | Acc])))))

(define arity-byte?
  B -> (or (digit? B) (= B 45)))

\\ An X(OP_NAME, "name", OPERANDS ...) line, from the last such on it.
(define instruction-line
  L -> (let At (last-op L 0 -1)
         (if (< At 0)
             []
             (let S (after L At)
                  Q (index-of "c#34;" S 0)
                  Name (if (< Q 0) S (part S 0 Q))
                  N (if (and (>= Q 0) (< (+ Q 1) (size S)) (= (byte S (+ Q 1)) 44))
                        (let R (after S (+ Q 2)) (after R (run-end R 0 (= 32))))
                        S)
               [(make-string "~A	~A" Name (part N 0 (run-end N 0 (fn digit?))))]))))

\\ Where the name begins after the last X(OP_NAME, " on L, or -1.
(define last-op
  L From Found -> (let I (index-of "X(OP_" L From)
                    (if (< I 0)
                        Found
                        (let E (run-end L (+ I 5) (/. B (or (upper? B) (digit? B) (= B 95))))
                             Q (run-end L (+ E 1) (= 32))
                          (last-op L (+ I 1)
                                   (if (and (> E (+ I 5)) (< Q (size L)) (= (byte L E) 44) (= (byte L Q) 34))
                                       (+ Q 1)
                                       Found))))))

\\ The T_ constants of the enum from T_STRING = 1 to its end, with the comments that describe them.
(define type-lines
  [] _ _ _ _ Acc -> (reverse Acc)
  [L | Ls] T C Name Com Acc -> (type-line L Ls (or T (type-start? L)) C Name Com Acc))

(define type-line
  L Ls T C Name Com Acc ->
    (let T2 (and T (not (prefix? "};" L)))
      (cases (and T2 C)
               (let E (index-of "*/" L 0)
                 (if (< E 0)
                     (type-lines Ls T2 true Name (cn Com (cn " " L)) Acc)
                     (type-lines Ls T2 false Name "" [(type-out Name (cn Com (cn " " (part L 0 E)))) | Acc])))
             (and T2 (type-name? L))
               (let At (skip-blank L 0)
                    New (part L At (run-end L (+ At 2) (/. B (or (upper? B) (digit? B) (= B 95)))))
                    B (index-of "/*" L 0)
                    Rest (if (< B 0) "" (after L (+ B 2)))
                    E (index-of "*/" Rest 0)
                 (cases (< B 0) (type-lines Ls T2 false New "" [(type-out New "") | Acc])
                        (>= E 0) (type-lines Ls T2 false New "" [(type-out New (part Rest 0 E)) | Acc])
                        true (type-lines Ls T2 true New Rest Acc)))
             true (type-lines Ls T2 C Name Com Acc))))

(define type-start?
  L -> (let I (index-of "T_STRING" L 0)
            J (if (< I 0) -1 (run-end L (+ I 8) (= 32)))
         (and (>= J 0) (< J (size L)) (= (byte L J) 61)
              (let K (run-end L (+ J 1) (= 32))
                (and (< K (size L)) (= (byte L K) 49))))))

(define type-name?
  L -> (let At (skip-blank L 0)
         (and (< (+ At 2) (size L)) (= (byte L At) 84) (= (byte L (+ At 1)) 95)
              (let B (byte L (+ At 2)) (or (upper? B) (digit? B) (= B 95))))))

(define type-out
  Name Com -> (make-string "~A	~A" Name (strip-space (squeeze Com))))

(define strip-space
  S -> (let A (if (prefix? " " S) (after S 1) S)
         (if (suffix? " " A) (part A 0 (- (size A) 1)) A)))

\\ The fields of typedef struct VM, as NAME<TAB>TYPE, a declaration of several giving each the type of
\\ the first, past its stars.
(define vm-lines
  [] _ _ _ Acc -> (reverse Acc)
  [L | Ls] _ Inc Base Acc -> (vm-lines Ls true Inc Base Acc) where (prefix? "typedef struct VM {" L)
  [L | Ls] true Inc Base Acc -> (vm-lines Ls false Inc Base Acc) where (prefix? "} VM;" L)
  [L | Ls] true Inc Base Acc -> (vm-lines Ls true Inc Base Acc) where (= (part L (skip-blank L 0) (min (+ (skip-blank L 0) 1) (size L))) "#")
  [L | Ls] true Inc Base Acc -> (let Stripped (uncommented L Inc "")
                                     Code (hd Stripped)
                                     Semi (index-of ";" Code 0)
                                  (if (< Semi 0)
                                      (vm-lines Ls true (hd (tl Stripped)) Base Acc)
                                      (let Out (vm-fields (pieces 44 (part Code 0 Semi)) 1 Base [])
                                        (vm-lines Ls true (hd (tl Stripped)) (hd Out) (append (reverse (hd (tl Out))) Acc)))))
  [_ | Ls] T Inc Base Acc -> (vm-lines Ls T Inc Base Acc))

(define min
  A B -> (if (< A B) A B))

\\ L without its comments, and whether one is still open after it, as [Code Inc].
(define uncommented
  "" Inc Code -> [Code Inc]
  L true Code -> (let E (index-of "*/" L 0)
                   (if (< E 0) [Code true] (uncommented (after L (+ E 2)) false Code)))
  L false Code -> (let B (index-of "/*" L 0)
                    (if (< B 0) [(cn Code L) false] (uncommented (after L (+ B 2)) true (cn Code (part L 0 B))))))

\\ Each part of a declaration before its ;, as [Base Rows].
(define vm-fields
  [] _ Base Rows -> [Base (reverse Rows)]
  [P | Ps] I Base Rows ->
    (let Arr (array-suffix P)
         Q (trim-end (part P 0 (- (size P) (size (hd Arr)))))
         Arr2 (trim-end (hd Arr))
         Start (name-start Q)
      (if (< Start 0)
          (vm-fields Ps (+ I 1) Base Rows)
          (let Name (after Q Start)
               Type (trim (part Q 0 Start))
               Base2 (if (= I 1) (strip-stars Type) Base)
               Full (if (= I 1) Type (cn Base2 (cn " " Type)))
               Shown (squeeze Full)
               Shown2 (if (suffix? " " Shown) (part Shown 0 (- (size Shown) 1)) Shown)
            (vm-fields Ps (+ I 1) Base2 [(make-string "~A	~A~A" Name Shown2 Arr2) | Rows])))))

\\ A trailing [ ... ] with blanks after it, as [Text], or [""].
(define array-suffix
  P -> (let End (back-blank P (size P) 0)
         (if (and (> End 0) (= (byte P (- End 1)) 93))
             (let Open (last-byte-before P 91 (- End 1))
               (if (< Open 0) [""] [(after P Open)]))
             [""])))

(define last-byte-before
  _ _ 0 -> -1
  S B I -> (- I 1) where (= (byte S (- I 1)) B)
  S B I -> (last-byte-before S B (- I 1)))

\\ Where the identifier that ends Q begins, or -1.
(define name-start
  Q -> (let Run (run-start Q (size Q))
         (first-letter Q Run (size Q))))

(define run-start
  Q I -> (if (and (> I 0) (word-byte? (byte Q (- I 1)))) (run-start Q (- I 1)) I))

(define first-letter
  _ N N -> -1
  Q I N -> I where (or (letter? (byte Q I)) (= (byte Q I) 95))
  Q I N -> (first-letter Q (+ I 1) N))

(define strip-stars
  T -> (let E (strip-stars-end T (size T)) (part T 0 E)))

(define strip-stars-end
  T I -> (if (and (> I 0) (element? (byte T (- I 1)) [32 42])) (strip-stars-end T (- I 1)) I))

\\ The cases a change adds to the tests, for a page, where it adds or changes a test file of Shen:
\\ tools/change-map.shen writes into DIR/outcome a copy of each that holds such cases, which prints what
\\ each case computes, and runs as the Makefile or a test script runs that file, from the root of this
\\ checkout, with the head's build, and of a checkout of the base made for it, with the head's tests and
\\ the base's build, the two built at once; each with a heap limit, in a process group of its own, killed
\\ after 120 s at the head and at the base after four times what the head took, from 30 s to 120 s, as a
\\ base that takes longer is most often caught in what the change fixes. What each printed is in
\\ DIR/outcome/N.base and N.head.

(define new-test?
  [S P | _] -> (and (element? S ["M" "A"]) (prefix? "tests/" P) (suffix? ".shen" P)))

(define outcomes
  G Changed Base Commit ->
    (let Shen (slot G 0)
         Tool (slot G 1)
         Dir (slot G 2)
         Here (slot G 3)
         Repo (slot G 4)
         Out (fs.join Dir "outcome")
         _ (mkdirs Out)
         _ (say-step "finding the cases the tests add")
         Code (run-to Shen ["eval" "-m" (fs.join Tool "change-map.shenmod")
                                   "-e" (make-string "(change-map.main ~S c#34;casesc#34; [])" Dir)]
                      Here [] (fs.join Out "log") (left))
         _ (if (= Code 0) skip (say (cn "change-map: finding the tests' cases failed: " (last-line (fs.join Out "log")))))
         Files (map (/. L (pieces 9 L)) (lines (text-or-empty (fs.join Out "files"))))
      (if (empty? Files)
          skip
          (let RunBase (fs.join Dir "run-base")
               _ (git.export-tree! Repo Base RunBase)
               _ (map (/. Row (if (and (element? (hd Row) ["M" "A"]) (prefix? "tests/" (hd (tl Row))))
                                  (copy-into Here (hd (tl Row)) RunBase)
                                  skip))
                      Changed)
               _ (link-deps Here RunBase)
               _ (say-step (if Commit "building the base and the head" "building the base"))
               BaseBuild (start-to "make" ["-C" RunBase "-j4" "build/shen-jit"] RunBase (own-make)
                                   (fs.join Out "base-build.log"))
               HeadBuild (if Commit (start-to "make" ["-C" Here "-j4" "build/shen-jit"] Here (own-make)
                                              (fs.join Out "head-build.log"))
                             none)
               _ (built (finish BaseBuild (left)) Out "base")
               _ (if Commit (built (finish HeadBuild (left)) Out "head") skip)
               HeadBin (if Commit (fs.join Here "build/shen-jit") Shen)
            (do (map (/. Row (outcome-file G (hd Row) (hd (tl Row)) RunBase HeadBin)) Files) skip)))))

(define link-deps
  From To -> (if (= (kind-of (fs.join From ".deps")) none)
                 skip
                 (ok! ".deps" (fs.symlink (real-path (fs.join From ".deps")) (fs.join To ".deps")))))

(define built
  0 _ _ -> skip
  _ Out Side -> (write-text (fs.join Out (cn Side "-failed"))
                            (make-string "building it failed: ~A~%" (last-line (fs.join Out (cn Side "-build.log"))))))

(define outcome-file
  G N F RunBase HeadBin ->
    (let Dir (slot G 2)
         Out (fs.join Dir "outcome")
         Run (runner (slot G 3) F)
         _ (write-text (fs.join Out (cn N ".run")) (unlines Run))
         Started (get-time unix)
         _ (say-step (make-string "running the cases ~A adds, at the head" F))
         _ (outcome-side G "head" (slot G 3) HeadBin N Run 120)
         Took (shen-jit.truncate (- (get-time unix) Started))
         Limit (min 120 (if (< (* Took 4) 30) 30 (* Took 4)))
         _ (say-step (make-string "running them at the base, for up to ~A s" Limit))
      (outcome-side G "base" RunBase (fs.join RunBase "build/shen-jit") N Run Limit)))

(define outcome-side
  G Side Tree Bin N Run Limit ->
    (let Out (fs.join (slot G 2) (make-string "outcome/~A.~A" N Side))
         Failed (fs.join (slot G 2) (make-string "outcome/~A-failed" Side))
         Time (min Limit (shen-jit.truncate (/ (left) 1000)))
      (cases (= (kind-of Failed) file) (write-text Out (make-string "@@CM - - exit ~A @@MC~%" (last-line Failed)))
             (< Time 1) (write-text Out (make-string "@@CM - - exit not run, as the map's time ran out @@MC~%"))
             true (outcome-run G Tree Bin N Run Out Time))))

(define outcome-run
  G Tree Bin N Run Out Time ->
    (let Dir (slot G 2)
         Env (env-settings [["SHEN_JIT_MAX_HEAP" "1G"] | (run-env Run)])
         Args (append ["eval" "-l" (fs.join Dir "outcome/helper.shen")] (run-args Run)
                      ["-l" (fs.join Dir (make-string "outcome/~A.shen" N))])
         Cwd (if (element? "UP" Run) (do (mkdirs (fs.join Tree "build")) (fs.join Tree "build")) Tree)
         Code (run-to Bin Args Cwd Env Out (* Time 1000))
      (cases (= Code stopped) (append-text Out (make-string "@@CM - - exit stopped after ~A s @@MC~%" Time))
             (= Code 0) skip
             true (append-text Out (make-string "@@CM - - exit ~A @@MC~%" (exit-why Out Run))))))

(define run-env
  Run -> (mapcan (/. L (if (prefix? "ENV " L) [(setting (after L 4))] [])) Run))

(define run-args
  Run -> (mapcan (/. L (if (prefix? "ARG " L) [(after L 4)] [])) Run))

(define setting
  S -> (let I (index-of "=" S 0) [(part S 0 I) (after S (+ I 1))]))

\\ Settings, the last of each name kept, as env takes them.
(define env-settings
  Settings -> (reverse (env-last (reverse Settings) [])))

(define env-last
  [] _ -> []
  [[Name V] | More] Seen -> (env-last More Seen) where (element? Name Seen)
  [[Name V] | More] Seen -> [[Name V] | (env-last More [Name | Seen])])

\\ Why a run ended otherwise: the last uncaught error it reports, or its last line that is not blank.
(define exit-why
  Out Run -> (let Ls (filter (/. L (not (has? "@@" L))) (lines (text-or-empty Out)))
                  Errors (filter (/. L (has? "uncaught error" L)) Ls)
                  Filled (filter (/. L (< (skip-blank L 0) (size L))) Ls)
                  Why (cases (cons? Errors) (final Errors) (cons? Filled) (final Filled) true "")
                  Said (if (element? "FOUND" Run) Why
                           (cn "run alone, as no line of the Makefile or a test script loads it after eval: " Why))
               (cut-bytes Said 300)))

\\ At most N bytes of S, not cutting a character.
(define cut-bytes
  S N -> (if (<= (size S) N) S (part S 0 (char-start S N))))

(define char-start
  S I -> (if (and (> I 0) (= (shen-jit.bit-and (byte S I) 192) 128)) (char-start S (- I 1)) I))

\\ How the Makefile or a test script runs File: the first line, continued lines joined, that loads it with
\\ -l after an eval, the command of the nearest eval before it, as a line may hold several. FOUND, UP where
\\ it loads ../File, as from build/, then ENV NAME=VALUE for the settings before eval, those without $, but
\\ SHEN_JIT_GC_STRESS, and ARG TEXT for what comes between eval and File; none where an argument holds $.
(define runner
  Here F -> (runner-in (map (/. P (fs.join Here P))
                            (append ["Makefile"]
                                    (map (/. N (fs.join "tests" N))
                                         (sorted-unique (filter (/. N (suffix? ".sh" N)) (listed Here "tests"))))))
                       F))

(define runner-in
  [] _ -> []
  [Path | Paths] F -> (let Found (runner-lines (lines (text-or-empty Path)) "" F)
                        (if (empty? Found) (runner-in Paths F) Found)))

(define runner-lines
  [] _ _ -> []
  [L | Ls] Acc F -> (runner-lines Ls (part (cn Acc L) 0 (- (size (cn Acc L)) 1)) F) where (suffix? "\" L)
  [L | Ls] Acc F -> (let Line (cn Acc L)
                         Found (if (has? F Line) (command (tokens Line) F) [])
                      (if (empty? Found) (runner-lines Ls "" F) Found)))

\\ A line's words, split at blanks, quotes taken out.
(define tokens
  S -> (tokens-from S 0 (size S) 0 "" false []))

(define tokens-from
  _ N N _ T Any Acc -> (reverse (if (or Any (not (= T ""))) [T | Acc] Acc))
  S I N 0 T Any Acc -> (let B (byte S I)
                         (cases (or (= B 39) (= B 34)) (tokens-from S (+ I 1) N B T true Acc)
                                (blank? B) (tokens-from S (+ I 1) N 0 "" false (if (or Any (not (= T ""))) [T | Acc] Acc))
                                true (tokens-from S (+ I 1) N 0 (cn T (part S I (+ I 1))) Any Acc)))
  S I N Q T Any Acc -> (if (= (byte S I) Q)
                           (tokens-from S (+ I 1) N 0 T Any Acc)
                           (tokens-from S (+ I 1) N Q (cn T (part S I (+ I 1))) Any Acc)))

(define command
  Tokens F -> (let V (list->vector Tokens)
                   K (load-at V 1 (length Tokens) F)
                (if (< K 0)
                    []
                    (let E (back-to V (- K 1) (/. T (= T "eval")))
                      (if (= E 0)
                          []
                          (let B (back-to V (- E 1) (/. T (element? T ["&&" "||" "|" ";"])))
                               Up (if (= (<-vector V (+ K 1)) F) [] ["UP"])
                               Env (mapcan (/. I (let T (<-vector V I) (if (env-word? T) [(cn "ENV " T)] [])))
                                           (range (+ B 1) (- E 1)))
                               Args (map (/. I (<-vector V I)) (range (+ E 1) (- K 1)))
                            (if (some? (/. A (has? "$" A)) Args)
                                []
                                (append ["FOUND"] Up Env (map (/. A (cn "ARG " A)) Args)))))))))

(define list->vector
  L -> (fill-vector (vector (length L)) 1 L))

(define fill-vector
  V _ [] -> V
  V I [X | Xs] -> (do (vector-> V I X) (fill-vector V (+ I 1) Xs)))

\\ The first K below N where V holds -l, then F or ../F; -1 for none.
(define load-at
  V K N F -> -1 where (>= K N)
  V K N F -> K where (and (= (<-vector V K) "-l") (element? (<-vector V (+ K 1)) [F (cn "../" F)]))
  V K N F -> (load-at V (+ K 1) N F))

(define back-to
  _ 0 _ -> 0
  V I Ok -> (if (Ok (<-vector V I)) I (back-to V (- I 1) Ok)))

(define range
  From To -> [] where (> From To)
  From To -> [From | (range (+ From 1) To)])

(define some?
  _ [] -> false
  Ok [X | Xs] -> (or (Ok X) (some? Ok Xs)))

(define env-word?
  T -> (let E (run-end T 0 (/. B (or (upper? B) (digit? B) (= B 95))))
         (and (> E 0) (not (digit? (byte T 0))) (< E (size T)) (= (byte T E) 61)
              (not (has? "$" T)) (not (prefix? "SHEN_JIT_GC_STRESS=" T)))))

\\ What the lowerer makes, where a change touches it, the port or a program lowered as a test: make
\\ generated at each side, at once, in DIR/lower-base and DIR/lower-head, with this checkout's host and
\\ kernel at both, so that only what the change touches differs, then the typed code (typed-sides), and
\\ the files both wrote, in DIR/lowered, for tools/change-map.shen to compare function by function; why it
\\ could not, in DIR/lowered-failed. The head's sources are the working tree's, or the commit's in its
\\ checkout; the outer make's flags are not passed on, as HEAD=REV would be.

(define lowerer-touched?
  Changed -> (some? (/. Row (let P (hd (tl Row))
                              (or (prefix? "src/lowerer/" P) (prefix? "src/port/" P)
                                  (= P "tests/bench/programs.kl") (= P "tests/kl/ops.kl"))))
                    Changed))

(define lowered
  G Base Commit Changed -> (let Here (slot G 3)
                 Dir (slot G 2)
                 Deps (if (= (kind-of (fs.join Here ".deps")) none) "" (real-path (fs.join Here ".deps")))
              (if (or (= Deps "") (not (= (stat-kind (fs.join Deps "shen-jit/shen-jit")) file))
                      (not (= (stat-kind (fs.join Deps "kernel/klambda")) directory)))
                  (write-text (fs.join Dir "lowered-failed") "no host and kernel in .deps: run make deps
")
                  (lower-sides G Base Deps Commit Changed))))

(define lower-sides
  G Base Deps Commit Changed ->
    (let Here (slot G 3)
         Dir (slot G 2)
         _ (git.export-tree! (slot G 4) Base (fs.join Dir "lower-base"))
         _ (mkdirs (fs.join Dir "lower-head"))
         _ (map (/. P (copy-into Here P (fs.join Dir "lower-head")))
                ["Makefile" "VERSION" "src" "tests/bench/programs.kl" "tests/kl/ops.kl"])
         Args ["generated" (cn "BOOTSTRAP=" (fs.join Deps "shen-jit/shen-jit")) (cn "KERNEL_KL=" (fs.join Deps "kernel/klambda"))]
         Children (map (/. Side (start-to "make" ["-C" (fs.join Dir (cn "lower-" Side)) | Args] (fs.join Dir (cn "lower-" Side))
                                          (own-make) (fs.join Dir (make-string "lower-~A.log" Side))))
                       ["base" "head"])
         Failed (mapcan (/. Pair (if (= (finish (hd Pair) (left)) 0) []
                                     [(make-string "making it at the ~A failed: ~A" (hd (tl Pair))
                                                   (last-line (fs.join Dir (make-string "lower-~A.log" (hd (tl Pair))))))]))
                        [[(hd Children) "base"] [(hd (tl Children)) "head"]])
      (if (cons? Failed)
          (write-text (fs.join Dir "lowered-failed") (unlines Failed))
          (let Subs (if (typed-sides G (tl Args) Commit Changed) ["stage0" "bench" "kl" "typed"] ["stage0" "bench" "kl"])
            (write-text (fs.join Dir "lowered")
                        (unlines (sorted-unique (mapcan (/. Side (lowered-names (fs.join Dir (make-string "lower-~A/build" Side)) Subs))
                                                        ["base" "head"]))))))))

(define lowered-names
  Build Subs -> (mapcan (/. Sub (mapcan (/. N (if (suffix? ".sbc" N) [(fs.join Sub (part N 0 (- (size N) 4)))] []))
                                        (listed Build Sub)))
                        Subs))

\\ The typed code the lowerer makes at each side: the definitions the typechecker annotates where the
\\ libraries, and the typed programs among the tests, load as a typed program's modules do. Each side's
\\ own shen-jit runs tools/change-map-typed.shen over that side's libraries and the head's typed programs,
\\ as what a change to the lowerer does shows best on the tests it adds, which the base then lowers too: the
\\ base's shen-jit built for it in DIR/lower-base, with the host and kernel the generated files had, and the
\\ head's the map's own for the working tree, or built in its checkout for a commit, the two built at once
\\ and then run at once, each with a 1 GB heap limit, where it needs some 170 MB, and killed after two
\\ minutes, as an older lowerer may loop or grow: before 8e45c300 one took 13 GB. What each wrote is in DIR/lower-SIDE/build/typed, beside
\\ the generated files; why a side could not, in DIR/typed-failed, and then neither is compared. Then the
\\ tests the change touches whose code is typed (typed-tests). Gives whether both were written.
(define typed-sides
  G Make Commit Changed ->
    (let Dir (slot G 2)
         Here (slot G 3)
         BaseTree (fs.join Dir "lower-base")
         _ (say-step (if Commit "building the base and the head, for their typed code" "building the base, for its typed code"))
         BaseBuild (start-to "make" ["-C" BaseTree "-j4" "build/shen-jit" | Make] BaseTree (own-make)
                             (fs.join Dir "typed-base-build.log"))
         HeadBuild (if Commit (start-to "make" ["-C" Here "-j4" "build/shen-jit"] Here (own-make)
                                        (fs.join Dir "typed-head-build.log"))
                       none)
         Built [(typed-built (finish BaseBuild (left)) Dir "base")
                (if Commit (typed-built (finish HeadBuild (left)) Dir "head") [])]
         Failed (mapcan (/. F F) Built)
      (if (cons? Failed)
          (do (write-text (fs.join Dir "typed-failed") (unlines Failed)) false)
          (let _ (say-step "lowering the typed code at both sides")
               Programs (typed-programs Here)
               Runs [(typed-run G "base" BaseTree (fs.join BaseTree "build/shen-jit") Programs)
                     (typed-run G "head" Here (if Commit (fs.join Here "build/shen-jit") (slot G 0)) Programs)]
               Until (two-minutes)
               Ran (mapcan (/. R (typed-ran (finish (hd R) (ms-until Until)) Dir (hd (tl R)))) Runs)
            (if (cons? Ran)
                (do (write-text (fs.join Dir "typed-failed") (unlines Ran)) false)
                (do (typed-tests G BaseTree Commit Changed) true))))))

(define typed-built
  0 _ _ -> []
  _ Dir Side -> [(make-string "building it at the ~A failed: ~A" Side (last-line (fs.join Dir (make-string "typed-~A-build.log" Side))))])

(define typed-ran
  0 _ _ -> []
  stopped _ Side -> [(make-string "lowering it at the ~A ran out of time" Side)]
  _ Dir Side -> [(make-string "lowering it at the ~A failed: ~A" Side (last-line (fs.join Dir (make-string "typed-~A.log" Side))))])

\\ The typed programs among the head's tests: the descriptors under tests/typed/ and tests/bench/ with
\\ typechecked sources, which exist to show what the compiler does with types, where the tests' other
\\ modules run their suites as they load.
(define typed-programs
  Here -> (map (/. P (fs.join Here P))
               (filter (/. P (and (suffix? ".shenmod" P) (has? "tc+" (text-or-empty (fs.join Here P)))))
                       (append (files-below Here "tests/typed") (files-below Here "tests/bench")))))

\\ The typed code of the tests the change touches, as they run: for each test file it adds or changes, the
\\ command of the Makefile or a test script that loads it, or else of the test that loads it with load,
\\ where the file run or that command has (tc +); each run once at each side, at once, as the command runs
\\ it, the base's in BaseTree with the head's copies of what the change touches under tests/, with
\\ tools/change-map-typed.shen writing the typed definitions made while the file loads into
\\ DIR/lower-SIDE/build/typed/test-N, and whether it loaded into test-N.loads, which a run that ends first
\\ is said in, so that its code is left out at both sides. Each has a 1 GB heap limit and two minutes.
(define typed-tests
  G BaseTree Commit Changed ->
    (let Here (slot G 3)
         Touched (mapcan (/. Row (let P (hd (tl Row)) (if (and (element? (hd Row) ["M" "A"]) (prefix? "tests/" P)) [P] [])))
                         Changed)
         Tests (firsts (mapcan (/. F (if (suffix? ".shen" F) (typed-test Here F) [])) Touched))
      (if (empty? Tests)
          skip
          (let _ (map (/. F (copy-into Here F BaseTree)) Touched)
               _ (say-step (make-string "running ~A at both sides, for typed code" (join-with ", " (map (fn hd) Tests))))
            (do (typed-test-runs G BaseTree (if Commit (fs.join Here "build/shen-jit") (slot G 0)) Tests 1) skip)))))

\\ [[File Run]] for the test file F: F and its runner where it has one, else the test that loads F and its
\\ runner; [] where neither has (tc +).
(define typed-test
  Here F -> (let Run (runner Here F)
              (if (cons? Run)
                  (if (typed-test? Here F Run) [[F Run]] [])
                  (let L (loader Here F (sorted-unique (filter (/. N (suffix? ".shen" N)) (listed Here "tests"))))
                       R (if (= L "") [] (runner Here L))
                    (if (and (cons? R) (typed-test? Here L R)) [[L R]] [])))))

(define typed-test?
  Here F Run -> (or (has? "(tc +)" (text-or-empty (fs.join Here F))) (some? (/. A (has? "(tc +)" A)) (run-args Run))))

\\ The first test of Names that loads F, "" for none.
(define loader
  _ _ [] -> ""
  Here F [N | Ns] -> (let L (fs.join "tests" N)
                       (if (and (not (= L F)) (has? (make-string "(load ~S)" F) (text-or-empty (fs.join Here L))))
                           L
                           (loader Here F Ns))))

(define typed-test-runs
  _ _ _ [] _ -> skip
  G BaseTree HeadBin [[F Run] | Tests] N ->
    (let Name (make-string "test-~A" N)
         Runs [(typed-test-run G "base" BaseTree (fs.join BaseTree "build/shen-jit") F Run Name)
               (typed-test-run G "head" (slot G 3) HeadBin F Run Name)]
         Until (two-minutes)
         _ (map (/. R (typed-test-ended G (finish (hd R) (ms-until Until)) (hd (tl R)) F Name)) Runs)
      (typed-test-runs G BaseTree HeadBin Tests (+ N 1))))

\\ F run as Run runs it, from Tree, or from Tree/build where it loads ../F. Gives [Child Side].
(define typed-test-run
  G Side Tree Bin F Run Name ->
    (let Dir (slot G 2)
         Out (fs.join Dir (make-string "lower-~A/build/typed" Side))
         Up (element? "UP" Run)
         Cwd (if Up (do (mkdirs (fs.join Tree "build")) (fs.join Tree "build")) Tree)
         Main (make-string "(change-map-typed.test ~S ~S ~S)" (if Up (cn "../" F) F) Out Name)
      [(start-to Bin (append ["eval" "-l" (fs.join (slot G 1) "change-map-typed.shen")] (run-args Run) ["-e" Main]) Cwd
                 (env-settings (append (run-env Run) [["SHEN_JIT_PATH" (fs.join Tree "lib")] ["SHEN_JIT_MAX_HEAP" "1G"]]))
                 (fs.join Dir (make-string "typed-~A-~A.log" Name Side)))
       Side]))

\\ A run that did not say whether F loaded, as it was stopped or ended first, said in its loads.
(define typed-test-ended
  G Code Side F Name ->
    (let Dir (slot G 2)
         Loads (fs.join Dir (make-string "lower-~A/build/typed/~A.loads" Side Name))
      (if (= (text-or-empty Loads) "")
          (write-text Loads (make-string "~Ac#9;~Ac#9;~%" F
                                         (if (= Code stopped)
                                             "stopped after two minutes"
                                             (make-string "the run ended first: ~A"
                                                          (last-line (fs.join Dir (make-string "typed-~A-~A.log" Name Side)))))))
          skip)))

\\ The tools/change-map-typed.shen of this map's tools, run with Bin over the modules of Tree's lib/ and the
\\ typed programs. Gives [Child Side].
(define typed-run
  G Side Tree Bin Programs ->
    (let Dir (slot G 2)
         Out (fs.join Dir (make-string "lower-~A/build/typed" Side))
         _ (mkdirs Out)
         Modules (map (/. P (part P 4 (- (size P) 8))) (filter (/. P (suffix? ".shenmod" P)) (files-below Tree "lib")))
         Main (make-string "(change-map-typed.main [~A] [~A] ~S)" (join-with " " Modules)
                           (join-with " " (map (/. P (make-string "~S" P)) Programs)) Out)
      [(start-to Bin ["eval" "-l" (fs.join (slot G 1) "change-map-typed.shen") "-e" Main] Tree
                 [["SHEN_JIT_PATH" (fs.join Tree "lib")] ["SHEN_JIT_MAX_HEAP" "1G"]]
                 (fs.join Dir (make-string "typed-~A.log" Side)))
       Side]))

\\ Test targets, with --modules or SUITES=1: every name before the : of a rule line that starts with
\\ test-, and those that only run others, with their members; for each, what it loads and the files it
\\ names, from what make -n prints for it and what that reaches. Where make -n fails, as without make
\\ deps, what it printed before is all there is.

\\ What may follow test- in a rule's targets.
(define target-byte?
  B -> (or (and (>= B 97) (<= B 122)) (digit? B) (= B 32) (= B 45)))

(define targets
  Makefile -> (sorted-unique (mapcan (fn rule-targets) (lines Makefile))))

(define rule-targets
  L -> (if (prefix? "test-" L)
           (let E (run-end L 0 (fn target-byte?))
             (if (and (< E (size L)) (= (byte L E) 58))
                 (filter (/. W (prefix? "test-" W)) (pieces 32 (part L 0 E)))
                 []))
           []))

(define aggregates
  Makefile -> (aggregate-lines (lines Makefile) [] false [] [] []))

\\ Rules whose targets have no recipe, with their prerequisites.
(define aggregate-lines
  [] _ _ Members Seen Recipes -> (mapcan (/. T (if (element? T Recipes) []
                                                  (map (/. W (make-string "~A	~A" T W)) (members-of T Members))))
                                         (firsts (reverse Seen)))
  [L | Ls] Ts More Members Seen Recipes ->
    (cases (rule-line? L)
             (let Colon (index-of ":" L 0)
                  New (words (part L 0 Colon))
                  Added (add-members New (after L (+ Colon 1)) Members)
               (aggregate-lines Ls New (hd Added) (hd (tl Added)) (append (reverse New) Seen) Recipes))
           (and (cons? Ts) More)
             (let Added (add-members Ts L Members)
               (aggregate-lines Ls Ts (hd Added) (hd (tl Added)) Seen Recipes))
           (and (cons? Ts) (prefix? "	" L))
             (aggregate-lines Ls Ts More Members Seen (append Ts Recipes))
           true (aggregate-lines Ls [] More Members Seen Recipes)))

(define rule-line?
  L -> (and (prefix? "test-" L)
            (let E (run-end L 0 (fn target-byte?))
              (and (> E 5) (< E (size L)) (= (byte L E) 58)))))

(define add-members
  Ts S Members -> (let More (suffix? "\" S)
                       Text (if More (part S 0 (- (size S) 1)) S)
                    [More (append Members (mapcan (/. T (map (/. W [T W]) (words Text))) Ts))]))

(define members-of
  T Members -> (mapcan (/. M (if (= (hd M) T) [(hd (tl M))] [])) Members))

(define words
  S -> (filter (/. W (not (= W ""))) (blank-pieces S 0 0 (size S) [])))

(define blank-pieces
  S Start N N Acc -> (reverse [(part S Start N) | Acc])
  S Start I N Acc -> (blank-pieces S (+ I 1) (+ I 1) N [(part S Start I) | Acc]) where (blank? (byte S I))
  S Start I N Acc -> (blank-pieces S Start (+ I 1) N Acc))

\\ The text of Files, with a script's own directory written out where a variable set from dirname of $0
\\ names it, as here=$(dirname "$0") does.
(define text-of
  Here Files -> (joined (map (/. F (file-text Here F)) Files)))

(define file-text
  Here F -> (let T (text-or-empty (fs.join Here F))
              (if (suffix? ".sh" F)
                  (substituted T (dirname-vars (lines T)) (fs.parent F))
                  T)))

(define dirname-vars
  Ls -> (sorted-unique (mapcan (/. L (let E (run-end L 0 (fn word-byte?))
                                          Rest (after L (+ E 1))
                                          Hash (index-of "#" Rest 0)
                                          Upto (if (< Hash 0) Rest (part Rest 0 Hash))
                                          D (index-of "dirname" Upto 0)
                                       (if (and (> E 0) (not (digit? (byte L 0))) (< E (size L)) (= (byte L E) 61)
                                                (>= D 0) (>= (index-of "$0" Upto D) 0))
                                           [(part L 0 E)] [])))
                               Ls)))

(define substituted
  T [] _ -> T
  T [V | Vs] D -> (substituted (replaced (replaced T (make-string "${~A}" V) D) (cn "$" V) D) Vs D))

(define replaced
  T Old New -> (let I (index-of Old T 0)
                 (if (< I 0) T (cn (part T 0 I) (cn New (replaced (after T (+ I (size Old))) Old New))))))

\\ The paths of a text's matches of [A-Za-z0-9_./-]+\.(sh|py), or of another ending, as grep -o finds
\\ them: in each run of path bytes, the longest from its start that ends so, then again after it.
(define path-byte?
  B -> (or (word-byte? B) (= B 46) (= B 47) (= B 45)))

(define ending-matches
  T Ends -> (ending-from T 0 (size T) Ends []))

(define ending-from
  _ N N _ Acc -> (reverse Acc)
  T I N Ends Acc -> (if (path-byte? (byte T I))
                        (let E (run-end T I (fn path-byte?))
                          (ending-from T E N Ends (in-run T I E Ends Acc)))
                        (ending-from T (+ I 1) N Ends Acc)))

(define in-run
  T I E Ends Acc -> (let End (longest-ending T I E Ends)
                      (if (< End 0) Acc (in-run T End E Ends [(part T I End) | Acc]))))

(define longest-ending
  T I E Ends -> (cases (<= E I) -1
                       (some? (/. S (and (> (- E I) (size S)) (= (part T (- E (size S)) E) S))) Ends) E
                       true (longest-ending T I (- E 1) Ends)))

\\ For OPTION (-l or -m): each OPTION, blanks, then a run of bytes not blank nor |;); given Ending, the
\\ longest part of that run that ends with it.
(define option-matches
  T Option Ending -> (option-from T Option Ending 0 []))

(define option-from
  T Option Ending From Acc ->
    (let I (index-of Option T From)
      (if (< I 0)
          (reverse Acc)
          (let S (run-end T (+ I 2) (fn space?))
               E (run-end T S (/. B (not (or (space? B) (element? B [124 59 41])))))
               End (if (= Ending "") E (longest-ending T S E [Ending]))
            (if (and (> S (+ I 2)) (> End S))
                (option-from T Option Ending End [(part T S End) | Acc])
                (option-from T Option Ending (+ I 1) Acc))))))

(define space?
  B -> (or (blank? B) (and (>= B 10) (<= B 13))))

\\ "-l", "path.shen" and '-l', 'path.shen' in Python: the path.
(define quoted-option-matches
  T Option -> (quoted-option-from T Option 0 []))

(define quoted-option-from
  T Option From Acc ->
    (let I (index-of Option T From)
      (if (< I 0)
          (reverse Acc)
          (let Q (if (> I 0) (byte T (- I 1)) 0)
               After (+ I (size Option))
               S (run-end T (+ After 2) (fn space?))
               Found (and (element? Q [34 39]) (< (+ After 1) (size T)) (element? (byte T After) [34 39])
                          (= (byte T (+ After 1)) 44))
            (if (not Found)
                (quoted-option-from T Option (+ I 1) Acc)
                (quoted-value T Option I S Acc))))))

(define quoted-value
  T "-l" I S Acc -> (let E (run-end T (+ S 1) (/. B (not (element? B [34 39]))))
                      (if (and (< S (size T)) (element? (byte T S) [34 39]) (> E (+ S 1)) (< E (size T))
                               (suffix? ".shen" (part T (+ S 1) E)))
                          (quoted-option-from T "-l" (+ E 1) [(part T (+ S 1) E) | Acc])
                          (quoted-option-from T "-l" (+ I 1) Acc)))
  T "-m" I S Acc -> (let E (run-end T S (/. B (not (or (space? B) (element? B [93 44 41])))))
                      (if (> E S)
                          (quoted-option-from T "-m" E
                                              [(if (element? (byte T S) [34 39]) (unquoted (part T S E)) "$") | Acc])
                          (quoted-option-from T "-m" (+ I 1) Acc))))

(define unquoted
  S -> (joined (map (/. C (if (element? C ["c#34;" "'"]) "" C)) (explode S))))

\\ The inside of each (HEAD ...) up to Close, split at spaces where Split.
(define form-matches
  T Head Close -> (form-from T Head Close 0 []))

(define form-from
  T Head Close From Acc ->
    (let I (index-of Head T From)
      (if (< I 0)
          (reverse Acc)
          (let S (+ I (size Head))
               E (run-end T S (/. B (not (= B Close))))
            (if (< E (size T))
                (form-from T Head Close (+ E 1) [(part T S E) | Acc])
                (reverse Acc))))))

\\ (load "path.shen"): the path.
(define load-matches
  T -> (mapcan (/. S (if (and (suffix? ".shen" S) (> (size S) 5) (not (has? "c#34;" S))) [S] []))
               (form-matches T "(load c#34;" 34)))

\\ Paths as the repository's, past this directory or ../ (a recipe that runs in build/), that exist.
(define existing
  Here Paths -> (filter (/. P (= (stat-kind (fs.join Here P)) file))
                        (sorted-unique (map (/. P (relative Here P)) Paths))))

(define relative
  Here P -> (up-stripped (if (prefix? (cn Here "/") P) (after P (+ (size Here) 1)) P)))

(define up-stripped
  P -> (if (prefix? "../" P) (up-stripped (after P 3)) P))

\\ What Files run or load: scripts they name, and Shen files given to -l or (load ...). Python's arguments
\\ may be in either quotes.
(define reached
  Here Files -> (let T (text-of Here Files)
                  (existing Here (map (fn unquoted)
                                      (append (ending-matches T [".sh" ".py"])
                                              (option-matches T "-l" ".shen")
                                              (quoted-option-matches T "-l")
                                              (load-matches T))))))

\\ The modules Files load: -m arguments, "-m", "NAME" in Python, (module.use [...]), any descriptor named
\\ by its path, as some scripts take one to load, and what a descriptor written out in a script requires;
\\ $ for a name given through a variable.
(define loads
  Here Files -> (let T (text-of Here Files)
                  (map (/. W (load-name Here W))
                       (append (option-matches T "-m" "")
                               (quoted-option-matches T "-m")
                               (mapcan (/. S (pieces 32 S)) (form-matches T "(module.use [" 93))
                               (ending-matches T [".shenmod"])
                               (mapcan (/. S (pieces 32 S)) (form-matches T "(requires " 41))))))

(define load-name
  Here W -> (let U (up-stripped (relative-to Here (unquoted W)))
                 C (if (suffix? "," U) (part U 0 (- (size U) 1)) U)
              (if (has? "$" C) "$" C)))

(define relative-to
  Here P -> (if (prefix? (cn Here "/") P) (after P (+ (size Here) 1)) P))

\\ The files and directories of the repository that Files name by a path with a /, with ./ and DIR/..
\\ taken out: files, and directories below the top one, past build/, src/ and vendor/, which make -n names
\\ only while the build is out of date.
(define mentioned
  Here Files -> (filter (/. P (let K (stat-kind (fs.join Here P))
                                (or (= K file) (and (= K directory) (has? "/" P)))))
                        (sorted-unique (filter (fn kept-path?) (map (/. P (normal-path Here P))
                                                                    (slash-matches (text-of Here Files)))))))

(define kept-path?
  P -> (not (or (prefix? "/" P) (prefix? ".." P) (prefix? "build/" P) (prefix? "src/" P)
                (prefix? "vendor/" P) (prefix? ".deps/" P))))

(define normal-path
  Here P -> (let A (up-stripped (relative-to Here P))
                 B (dot-slashes A)
                 C (if (prefix? "./" B) (after B 2) B)
                 D (parents-out C)
                 E (if (suffix? "/." D) (part D 0 (- (size D) 2)) D)
              (if (suffix? "/" E) (part E 0 (- (size E) 1)) E)))

\\ Each /./ as /, left to right, as sed's g does.
(define dot-slashes
  P -> (let I (index-of "/./" P 0)
         (if (< I 0) P (cn (part P 0 (+ I 1)) (dot-slashes-from (after P (+ I 3)))))))

(define dot-slashes-from
  P -> (dot-slashes P))

\\ DIR/../ out, the first each time, while there is one: DIR not starting with / or .
(define parents-out
  P -> (let I (parent-at P 0)
         (if (= I -1) P (parents-out (cn (part P 0 (hd I)) (after P (hd (tl I))))))))

(define parent-at
  P From -> (let J (index-of "/../" P From)
              (if (< J 0)
                  -1
                  (let S (segment-start P J)
                    (if (and (< S J) (not (element? (byte P S) [47 46])))
                        [S (+ J 4)]
                        (parent-at P (+ J 1)))))))

(define segment-start
  P J -> (if (and (> J 0) (not (= (byte P (- J 1)) 47))) (segment-start P (- J 1)) J))

\\ /?([A-Za-z0-9_.-]+/)+[A-Za-z0-9_.-]+, as grep -o finds it.
(define slash-matches
  T -> (slash-from T 0 (size T) []))

(define segment-byte?
  B -> (or (word-byte? B) (= B 46) (= B 45)))

(define slash-from
  _ N N Acc -> (reverse Acc)
  T I N Acc -> (let E (slash-match T I N)
                 (if (> E I) (slash-from T E N [(part T I E) | Acc]) (slash-from T (+ I 1) N Acc))))

\\ Where a match from I ends, or I for none.
(define slash-match
  T I N -> (let S (if (and (< I N) (= (byte T I) 47)) (+ I 1) I)
                E (segments T S N 0)
             (if (>= (hd (tl E)) 2) (hd E) I)))

\\ From S, segments joined by single slashes: [End Count].
(define segments
  T S N Count -> (let E (run-end T S (fn segment-byte?))
                   (cases (= E S) [S Count]
                          (and (< (+ E 1) N) (= (byte T E) 47) (segment-byte? (byte T (+ E 1))))
                            (let More (segments T (+ E 1) N (+ Count 1))
                              (if (>= (hd (tl More)) (+ Count 2)) More [E (+ Count 1)]))
                          true [E (+ Count 1)])))

(define target-loads
  G Target Failed ->
    (let Here (slot G 3)
         Dir (slot G 2)
         Out (fs.join Dir (cn "make-" Target))
         Code (finish (start "make" ["-n" Target] [[cwd Here] [stdin null] [stdout [file Out]]
                                                     [stderr [file (fs.join Dir "make-error")]]])
                      (left))
         Failed2 (if (= Code 0) Failed
                     [(make-string "~A: ~A" Target (last-line (fs.join Dir "make-error"))) | Failed])
         Seen (closure Here [Out] [Out])
         Loaded (sorted-unique (filter (/. W (not (= (trim W) "")))
                                       (append (loads Here Seen)
                                               (map (/. P (cn "@" P)) (filter (/. P (suffix? ".shen" P)) Seen)))))
      [Failed2 (map (/. W (make-string "~A	~A" Target W)) Loaded)
               (map (/. P (make-string "~A	~A" Target P)) (mentioned Here Seen))]))

(define closure
  _ [] Seen -> Seen
  Here Frontier Seen -> (let New (filter (/. P (not (element? P Seen))) (reached Here Frontier))
                          (closure Here New (append Seen New))))

(define test-targets
  G Modules ->
    (let Here (slot G 3)
         Dir (slot G 2)
         Makefile (text-or-empty (fs.join Here "Makefile"))
         Targets (if (or Modules (not (= (getenv "SUITES") "")))
                     (do (say-step "finding the test targets that load it, from make -n") (targets Makefile))
                     [])
         _ (write-text (fs.join Dir "targets") (unlines Targets))
         _ (write-text (fs.join Dir "aggregates") (if (empty? Targets) "" (unlines (aggregates Makefile))))
         Each (map (/. T (target-loads G T [])) Targets)
         Failed (mapcan (fn hd) Each)
         _ (write-text (fs.join Dir "loads") (unlines (mapcan (/. E (hd (tl E))) Each)))
         _ (write-text (fs.join Dir "names") (unlines (mapcan (/. E (hd (tl (tl E)))) Each)))
         _ (write-text (fs.join Dir "failed") (unlines Failed))
      (if (empty? Failed)
          skip
          (do (say (make-string "change-map: make -n failed for ~A targets, whose loads are then missing:"
                                (length Failed)))
              (map (fn say) (take-first 3 Failed))
              skip))))

(define take-first
  0 _ -> []
  _ [] -> []
  N [X | Xs] -> [X | (take-first (- N 1) Xs)])

\\ The whole of it

\\ What a run works with, G: the shen-jit that runs the rest, this directory of tools, the directory DIR
\\ it gathers into, the tree of the head (the working tree, or the commit's written out), and the
\\ repository.
(define main
  [_ Shen | Args] -> (shen-jit.exit (gather Shen Args))
  _ -> (error "usage: shen-jit script tools/change-map-gather.shenmod SHEN [--html FILE] [BASE [HEAD]] | SHEN --modules NAME..."))

(define gather
  Shen ["--html" Html | Args] -> (gather-into (absolute-path Shen) (absolute-path Html) Args)
  Shen Args -> (gather-into (absolute-path Shen) "" Args))

(define gather-into
  Shen Html Args ->
    (let Tool (fs.parent (absolute-path (hd (value *argv*))))
         Kept (getenv "CHANGE_MAP_DIR")
         Seconds (getenv "CHANGE_MAP_SECONDS")
         _ (set *started* (get-time unix))
         _ (set *deadline* (+ (value *started*) (if (= Seconds "") 86400 (hd (read-from-string Seconds)))))
         _ (set *progress* (not (= (getenv "CHANGE_MAP_PROGRESS") "")))
         _ (set *running* [])
         Dir (if (= Kept "") (temp-directory "change-map") (do (remove-tree Kept) (mkdirs Kept) (absolute-path Kept)))
         G (vector 5)
         _ (vector-> G 1 Shen)
         _ (vector-> G 2 Tool)
         _ (vector-> G 3 Dir)
         Tree (vector 1)
         _ (vector-> Tree 1 "")
         Code (trap-error (gather-mode G Tree Html Args)
                          (/. E (do (cleanup Tree Dir Kept) (simple-error (error-to-string E)))))
         _ (cleanup Tree Dir Kept)
      Code))

(define slot
  G I -> (<-vector G (+ I 1)))

(define cleanup
  Tree Dir Kept -> (do (map (fn stop-left) (value *running*))
                       (if (= (<-vector Tree 1) "") skip (remove-tree (<-vector Tree 1)))
                       (if (= Kept "") (remove-tree Dir) skip)))

(define gather-mode
  G _ _ ["--modules" | Names] -> (do (vector-> G 4 (real-path "."))
                                     (shared G)
                                     (test-targets G true)
                                     (analysis G "modules" (make-string "[~A]" (join-with " " (map (/. N (make-string "~S" N)) Names))) ""))
  G Tree Html [From To] ->
    (let Repo (git.open-repo ".")
         Base (revision Repo From)
         Head (revision Repo To)
         Top (temp-directory "change-map-tree")
         _ (vector-> Tree 1 Top)
         Here (fs.join Top "tree")
         _ (say-step "writing out the head")
         _ (git.export-tree! Repo Head Here)
         _ (link-deps (real-path ".") Here)
         _ (vector-> G 4 (real-path Here))
         _ (vector-> G 5 Repo)
      (revisions G Html Base Head From To))
  G _ Html Args ->
    (let Repo (git.open-repo ".")
         Given (if (empty? Args) "main" (hd Args))
         _ (vector-> G 4 (real-path "."))
         _ (vector-> G 5 Repo)
      (revisions G Html (revision Repo Given) worktree Given "the working tree")))

\\ What every mode gathers: the descriptors, and the Shen outside modules, src's and the port's KLambda.
(define shared
  G -> (let Here (slot G 3)
            Dir (slot G 2)
            _ (write-text (fs.join Dir "descriptors")
                          (unlines (sorted-unique (filter (/. P (suffix? ".shenmod" P))
                                                          (mapcan (/. D (files-below Here D)) ["lib" "example-apps" "tools" "tests"])))))
         (write-text (fs.join Dir "extra")
                     (unlines (filter (/. P (or (suffix? ".shen" P) (and (prefix? "src/port/" P) (suffix? ".kl" P))))
                                      (files-below Here "src"))))))

(define revisions
  G Html Given Head From To ->
    (let Repo (slot G 4)
         Here (slot G 3)
         Dir (slot G 2)
         _ (say-step "reading the change from Git")
         HeadId (if (= Head worktree) (revision Repo "HEAD") Head)
         Bases (git.merge-bases Repo Given HeadId)
         _ (if (empty? Bases) (die (make-string "no merge base of ~A and HEAD" From)) skip)
         Base (hd Bases)
         Label (make-string "From ~A to ~A" (if (= Base Given) From (make-string "where it leaves ~A (~A)" From (short Base))) To)
         _ (write-text (fs.join Dir "label") (cn Label "c#10;"))
         _ (if (= Html "") (pr (make-string "~A~%~%" Label)) skip)
         _ (write-text (fs.join Dir "message") (message Repo Base HeadId))
         _ (shared G)
         Changed (changed-files Repo Base Head)
         _ (write-text (fs.join Dir "changed") (unlines (map (/. Row (make-string "~A	~A" (hd Row) (hd (tl Row)))) Changed)))
         _ (mkdirs (fs.join Dir "old"))
         _ (map (/. Row (write-old Repo Dir Row)) Changed)
         _ (if (or (some? (/. Row (c-path? (hd (tl Row)))) Changed) (cons? (binds Here Dir Changed)))
               (do (say-step "reading the C with Tree-sitter") (read-c G Changed))
               skip)
         _ (inventories G Changed)
         _ (if (and (not (= Html "")) (some? (fn new-test?) Changed))
               (outcomes G Changed Base (not (= Head worktree)))
               skip)
         _ (if (lowerer-touched? Changed)
               (do (say-step "making the generated files at both sides") (lowered G Base (not (= Head worktree)) Changed))
               skip)
         _ (test-targets G false)
      (analysis G "revisions" "[]" Html)))

\\ The analysis, tools/change-map.shen, as a program of its own in the head's tree: a report as text, or
\\ for a page, as JSON put where tools/change-map.html says /*REPORT*/.
(define analysis
  G Mode Names Html ->
    (let _ (say-step "the analysis, tools/change-map.shen")
         Dir (slot G 2)
         Out (fs.join Dir (if (= Html "") "report.txt" "report.json"))
         Code (finish (start (slot G 0) ["eval" "-m" (fs.join (slot G 1) "change-map.shenmod")
                                                     "-e" (make-string "(change-map.main ~S ~S ~A)" Dir
                                                                       (if (= Html "") Mode "json") Names)]
                             [[cwd (slot G 3)] [stdin null] [stdout [file Out]]])
                      (left))
      (cond ((not (= Code 0)) (do (pr (text-or-empty Out)) Code))
            ((= Html "") (do (pr (text-or-empty Out)) 0))
            (true (do (write-text Html (page (read-text (fs.join (slot G 1) "change-map.html")) (read-text Out)))
                      (pr (make-string "change-map: wrote ~A~%" Html))
                      0)))))

\\ The page: the drawing, with the report in place of its line /*REPORT*/.
(define page
  Template Report -> (let I (index-of "c#10;/*REPORT*/c#10;" Template 0)
                       (if (< I 0)
                           (die "tools/change-map.html has no line /*REPORT*/")
                           (cn (part Template 0 (+ I 1))
                               (cn (if (suffix? "c#10;" Report) Report (cn Report "c#10;"))
                                   (after Template (+ I 12)))))))

(main (value *argv*))
)
