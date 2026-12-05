\\ A local server for change maps: it lists main's history and the local branches not merged into it, and
\\ makes the change map of what is picked, a commit, a run of commits, a branch from where it leaves main,
\\ or the work not yet committed, as tools/change-map-gather.shen --html makes it. A module,
\\ tools/change-history.shenmod, run as a script from the repository, which make change-history does:
\\   shen-jit script tools/change-history.shenmod SHEN [PORT]
\\ SHEN being the shen-jit that makes the maps. It serves on 127.0.0.1 alone, at PORT, or at a free port,
\\ and says where on standard error.
\\
\\ GET / lists the work not yet committed, the local branches main does not reach, each from where it
\\ leaves main, and main's first-parent history, newest first, 200 commits a page (?skip=N for older
\\ ones), each with its date, subject, the files it changes and whether its map is made, and the tags
\\ between them. A commit's subject maps it alone, a merge with the branch it brought in; ticking two
\\ maps the run of commits from the older to the newer.
\\
\\ GET /map?from=A&to=B gives the map of the commits B reaches and A does not, where A is an ancestor of
\\ B; otherwise the answer is 400. B may be worktree, for the work not yet committed, from A, which HEAD
\\ must reach. A map of commits is kept in build/change-history/A-B-T.html, T a hash of the tools that
\\ make it and the libraries they load, so that a change to them makes it again, and is served from
\\ there; that of the work not yet committed is made again each time the list asks for it, with new=1. A
\\ map not made yet is queued, and the answer is a page that reloads every 2 s, with its place in the
\\ queue, or while it is made the steps it has begun, from its log, or if that failed, the end of the
\\ log, with new=1 to try again.
\\
\\ One isolate, the worker, owns the queue, and makes one map at a time, each a program of its own,
\\ tools/change-map-gather.shen, in a process group, with a heap limit and 15 minutes, which it keeps to,
\\ and stopped a minute after if it has not. The worker also reads the repository and writes each page,
\\ so that a handler, in its connection's isolate, only passes a request on and sends back what the
\\ worker answers, and a closed page stops nothing.

(shen.x.namespace change-history
  (use shen-jit)
  (use buffer)
  (use io)
  (use fs)
  (use git)
  (use process)
  (use http)
  (use grammar)
  (import result ok err)
  (import process exited signalled)
  (externals [*argv* *sterror* cwd environment stdin stdout stderr group null append file closed ready
              timeout down max-connections response-body-limit requires sources])
  (export main)

\\ Text

(define die
  Text -> (simple-error (cn "change-history: " Text)))

(define ok!
  _ (:ok X) -> X
  What (:err E) -> (die (make-string "~A: ~A" What (io.error-message E))))

(define size
  S -> (shen-jit.bytes-length S))

(define part
  S From To -> (shen-jit.bytes->string S From (- To From)))

(define index-of
  B S From -> (cases (>= From (size S)) -1
                     (= (shen-jit.u8 S From) B) From
                     true (index-of B S (+ From 1))))

\\ S cut at each byte B.
(define pieces
  B S -> (let I (index-of B S 0)
           (if (< I 0) [S] [(part S 0 I) | (pieces B (part S (+ I 1) (size S)))])))

(define final-ones
  N L -> (let Count (length L)
           (if (> Count N) (final-ones N (tl L)) L)))

(define join-with
  _ [] -> ""
  _ [S] -> S
  Sep [S | Ss] -> (cn S (cn Sep (join-with Sep Ss))))

(define all?
  _ [] -> true
  Ok [X | Xs] -> (and (Ok X) (all? Ok Xs)))

(define bytes-of
  S -> (map (/. I (shen-jit.u8 S I)) (range 0 (- (size S) 1))))

(define hex?
  S -> (and (> (size S) 0) (all? (/. B (or (digit? B) (and (>= B 97) (<= B 102)))) (bytes-of S))))

(define digit?
  B -> (and (>= B 48) (<= B 57)))

\\ The number S writes in decimal digits, or 0 where it is not one.
(define whole-number
  S -> (if (and (> (size S) 0) (all? (fn digit?) (bytes-of S))) (digits-value S 0 0) 0))

(define digits-value
  S I N -> (if (>= I (size S)) N (digits-value S (+ I 1) (+ (* N 10) (- (shen-jit.u8 S I) 48)))))

(define range
  From To -> [] where (> From To)
  From To -> [From | (range (+ From 1) To)])

\\ Text as HTML writes it.
(define escape
  S -> (cn-all (map (fn escape-char) (explode S))))

(define escape-char
  "&" -> "&amp;"
  "<" -> "&lt;"
  ">" -> "&gt;"
  "c#34;" -> "&quot;"
  C -> C)

(define cn-all
  [] -> ""
  [S | Ss] -> (cn S (cn-all Ss)))

\\ A day from Unix seconds, as YYYY-MM-DD, in UTC.
(define date
  Seconds -> (let Z (+ (quotient Seconds 86400) 719468)
                  Era (quotient Z 146097)
                  Doe (- Z (* Era 146097))
                  Yoe (quotient (+ (- Doe (quotient Doe 1460)) (- (quotient Doe 36524) (quotient Doe 146096)))
                                365)
                  Doy (- Doe (- (+ (* 365 Yoe) (quotient Yoe 4)) (quotient Yoe 100)))
                  Mp (quotient (+ (* 5 Doy) 2) 153)
                  Day (+ (- Doy (quotient (+ (* 153 Mp) 2) 5)) 1)
                  Month (if (< Mp 10) (+ Mp 3) (- Mp 9))
                  Year (+ (+ Yoe (* Era 400)) (if (<= Month 2) 1 0))
               (make-string "~A-~A-~A" Year (two Month) (two Day))))

(define quotient
  A B -> (shen-jit.truncate (/ A B)))

(define two
  N -> (if (< N 10) (cn "0" (str N)) (str N)))

\\ Files

(define read-text
  Path -> (buffer.string (ok! Path (io.read-file Path 67108864))))

(define write-text
  Path Text -> (ok! Path (io.write-file Path (buffer.from-string Text))))

(define file?
  Path -> (file-result (fs.stat Path)))

(define file-result
  (:ok Info) -> (= (fs.kind Info) file)
  (:err _) -> false)

\\ The last lines of a log, or none.
(define log-tail
  Path -> (if (file? Path) (join-with "c#10;" (final-ones 20 (pieces 10 (read-text Path)))) ""))

\\ Git

(define short
  Id -> (part Id 0 8))

\\ The commit Text names, where it is a commit ID or abbreviation; [] otherwise.
(define commit-named
  Repo Text -> (if (hex? Text)
                   (trap-error (let Id (git.resolve-revision Repo Text)
                                 (if (= (fst (git.read-object Repo Id)) "commit") [Id] []))
                               (/. E []))
                   []))

(define ancestor?
  Repo A B -> (= (git.merge-bases Repo A B) [A]))

\\ The commit a ref names, past the tags that name tags.
(define peeled
  Repo Id -> (let O (git.read-object Repo Id)
               (cases (= (fst O) "commit") [Id]
                      (= (fst O) "tag") (peeled Repo (tag-object (buffer.string (snd O))))
                      true [])))

(define tag-object
  Text -> (part Text 7 (index-of 10 Text 0)))

\\ How the gatherer is to name a commit: its short ID, where that names nothing else, for the page's
\\ title.
(define label
  Repo Id -> (if (= (trap-error (git.resolve-revision Repo (short Id)) (/. E "")) Id) (short Id) Id))

\\ What a run of the server works with, Setup: [Shen Tool Root Cache Tag], the shen-jit that makes the
\\ maps, this directory of tools, the repository's root, the directory of the maps made, and the hash of
\\ the tools that make them. The handlers' Config is [Requests Worker], the worker's send endpoint and
\\ the worker.

\\ The tools a map is made with, hashed as one blob, for the names of the maps they make: the files
\\ the gatherer runs or reads, and the descriptor and sources of each module it, change-map and
\\ check-roots load, so that a fix to lib/git, say, makes the maps again.
(define tools-tag
  Repo Tool -> (let In (/. F (fs.join Tool F))
                 (short (git.object-id Repo "blob"
                          (buffer.from-string
                            (cn-all (map (fn read-text)
                                         (append (map In ["change-map.html" "change-map-typed.shen" "tree-sitter-c.sh"])
                                                 (module-files (map In ["change-map-gather.shenmod" "change-map.shenmod"
                                                                        "check-roots.shenmod"])
                                                               [])))))))))

\\ The descriptors at Paths with their sources, and those of the modules they require, each once.
(define module-files
  [] _ -> []
  [Path | Paths] Seen -> (module-files Paths Seen) where (element? Path Seen)
  [Path | Paths] Seen ->
    (let Fields (tl (hd (read-from-string-unprocessed (read-text Path))))
      (append [Path | (source-paths (fs.parent Path) (field-of sources Fields))]
              (module-files (append Paths (map (fn descriptor) (field-of requires Fields))) [Path | Seen]))))

\\ The sources in Dir, past the tc+ and tc- among them.
(define source-paths
  _ [] -> []
  Dir [F | Fs] -> [(fs.join Dir F) | (source-paths Dir Fs)] where (string? F)
  Dir [_ | Fs] -> (source-paths Dir Fs))

(define field-of
  Key Fields -> (let Field (assoc Key Fields) (if (cons? Field) (tl Field) [])))

\\ Where a module's descriptor is, as the loader finds it on the path.
(define descriptor
  Name -> (descriptor-in (cn (str Name) ".shenmod") (module.path)))

(define descriptor-in
  File [] -> (die (make-string "no ~A on the module path" File))
  File [Root | Roots] -> (let Path (fs.join Root File) (if (file? Path) Path (descriptor-in File Roots))))

(define shen-of
  [Shen _ _ _ _] -> Shen)

(define tool-of
  [_ Tool _ _ _] -> Tool)

(define root-of
  [_ _ Root _ _] -> Root)

(define cache-of
  [_ _ _ Cache _] -> Cache)

(define cache-key
  [_ _ _ _ Tag] From To -> (make-string "~A-~A-~A" From To Tag))

(define page-path
  Setup Key -> (fs.join (cache-of Setup) (cn Key ".html")))

(define part-path
  Setup Key -> (cn (page-path Setup Key) ".part"))

(define log-path
  Setup Key -> (fs.join (cache-of Setup) (cn Key ".log")))

\\ The worker. Its State is [Queue Job Failed]: Queue [[Key From To] ...], the maps waiting; Job [] or
\\ [Key Child Started], the map being made; Failed [[Key Tail] ...], those whose making failed since the
\\ server started. It answers each request with what the handler is to send: [page Status Html],
\\ [redirect Url] or [file Path].

(define worker
  [Setup R] -> (work Setup R [[] [] []]))

(define work
  Setup R State ->
    (let Got (channel.wait-any [R] (if (empty? (job-of State)) 3600000 250))
      (if (= Got [timeout])
          (work Setup R (advance Setup State))
          (message Setup R State (channel.next R)))))

(define job-of
  [_ Job _] -> Job)

(define message
  _ _ State (with-externals [closed] [closed]) -> (stop-job (job-of State))
  Setup R State (with-externals [ok] [ok [history Skip Reply]]) ->
    (do (tell Reply (trap-error (history Setup Skip) (/. E (error-page E))))
        (work Setup R (advance Setup State)))
  Setup R State (with-externals [ok] [ok [a-map From To New Reply]]) ->
    (let Asked (map-asked Setup (trap-error (map-run Setup From To) (/. E (error-page E))) New State)
         _ (tell Reply (hd Asked))
      (work Setup R (hd (tl Asked)))))

(define tell
  Reply Answer -> (trap-error (channel.send Reply Answer) (/. E skip)))

\\ The state once the map being made is checked, and the next started if none is.
(define advance
  _ [[] [] Failed] -> [[] [] Failed]
  Setup [[Next | Queue] [] Failed] ->
    (let Started (trap-error [(start-job Setup Next)] (/. E (error-to-string E)))
      (if (cons? Started)
          [Queue (hd Started) Failed]
          (advance Setup [Queue [] [[(hd Next) Started] | Failed]])))
  Setup [Queue Job Failed] ->
    (let Ended (trap-error (ended Setup Job) (/. E (do (trap-error (stop-job Job) (/. F skip))
                                                       (error-to-string E))))
      (cases (= Ended running) [Queue Job Failed]
             (= Ended made) (advance Setup [Queue [] Failed])
             true (advance Setup [Queue [] [[(hd Job) Ended] | Failed]]))))

\\ The state once a map is asked for: one asked anew leaves its failure behind, and is queued unless it
\\ is waiting or being made; another is queued unless it is, failed, or made.
(define asked
  Setup [Key From To] New [Queue Job Failed] ->
    (let Rest (if New (drop-key Key Failed) Failed)
      (if (or (waiting? Key Queue) (= (job-key Job) Key) (cons? (assoc Key Rest))
              (and (not New) (file? (page-path Setup Key))))
          [Queue Job Rest]
          [(append Queue [[Key From To]]) Job Rest])))

(define drop-key
  _ [] -> []
  Key [[Key | _] | More] -> (drop-key Key More)
  Key [X | More] -> [X | (drop-key Key More)])

(define waiting?
  Key Queue -> (cons? (assoc Key Queue)))

(define job-key
  [] -> ""
  [Key | _] -> Key)

(define start-job
  Setup [Key From To] ->
    (let Shen (shen-of Setup)
         Log (log-path Setup Key)
         _ (write-text Log "")
         Gatherer (fs.join (tool-of Setup) "change-map-gather.shenmod")
         Args (append ["script" Gatherer Shen "--html" (part-path Setup Key) From]
                      (if (= To "worktree") [] [To]))
         Options [[cwd (root-of Setup)] [stdin null] [stdout [append Log]] [stderr [append Log]] [group true]
                  [environment [["SHEN_JIT_MAX_HEAP" "4G"] ["CHANGE_MAP_SECONDS" "900"]
                                ["CHANGE_MAP_PROGRESS" "1"]]]]
      [Key (ok! "starting a map" (process.spawn Shen Args Options)) (get-time unix)]))

\\ What became of the map being made: running, made, once its page is in place, or why it failed.
(define ended
  Setup [Key Child Started] ->
    (let Status (ok! "wait" (process.wait Child 0))
      (cond ((and (empty? Status) (< (- (get-time unix) Started) 960)) running)
            ((empty? Status) (do (stop-job [Key Child Started])
                                 (cn "stopped after 16 minutes, as it went on past the 15 it was given:c#10;"
                                     (log-tail (log-path Setup Key)))))
            ((and (= (hd Status) (:exited 0)) (file? (part-path Setup Key)))
              (do (process.close Child)
                  (ok! "keeping the map" (fs.replace (part-path Setup Key) (page-path Setup Key)))
                  made))
            (true (do (process.close Child)
                      (make-string "~A:~%~A" (exit-text (hd Status)) (log-tail (log-path Setup Key))))))))

(define exit-text
  (:exited Code) -> (make-string "it exited with ~A" Code)
  (:signalled Signal) -> (make-string "it ended on signal ~A" Signal))

(define stop-job
  [] -> done
  [_ Child _] -> (do (process.kill Child) (ok! "wait" (process.wait Child 60000)) (process.close Child) done))

\\ A map's state: [made], [queued Ahead], Ahead the maps to make before it, [running Seconds Tail] or
\\ [failed Tail].
(define status-of
  Setup Key [Queue Job Failed] ->
    (cases (= (job-key Job) Key) [running (shen-jit.truncate (- (get-time unix) (hd (tl (tl Job)))))
                                          (log-tail (log-path Setup Key))]
           (waiting? Key Queue) [queued (+ (place Key Queue 0) (if (empty? Job) 0 1))]
           (cons? (assoc Key Failed)) [failed (hd (tl (assoc Key Failed)))]
           true [made]))

(define place
  Key [[Key | _] | _] N -> N
  Key [_ | More] N -> (place Key More (+ N 1)))

\\ Pages

(define document
  Title Head Body ->
    (make-string "<!doctype html>
<html lang=c#34;enc#34;>
<head>
<meta charset=c#34;utf-8c#34;>
<meta name=c#34;viewportc#34; content=c#34;width=device-width, initial-scale=1c#34;>
<title>~A</title>
~A<style>~A</style>
</head>
<body>
~A
</body>
</html>
" (escape Title) Head (style) Body))

(define style
  -> ":root { color-scheme: light dark; --fg: #1d1d1f; --bg: #fff; --dim: #6e6e73; --line: #e5e5ea; --pick: #fff4d6; --link: #0b57d0; }
@media (prefers-color-scheme: dark) { :root { --fg: #e8e8ed; --bg: #161618; --dim: #98989f; --line: #2c2c30; --pick: #3a3220; --link: #8ab4f8; } }
body { margin: 0 auto; max-width: 72rem; padding: 1rem; font: 14px/1.45 system-ui, sans-serif; color: var(--fg); background: var(--bg); }
h1 { font-size: 1.3rem; margin: 0.5rem 0 1rem; } h2 { font-size: 1rem; margin: 1.5rem 0 0.4rem; }
a { color: var(--link); text-decoration: none; } a:hover { text-decoration: underline; }
table { border-collapse: collapse; width: 100%; } td { padding: 0.3rem 0.5rem; border-top: 1px solid var(--line); vertical-align: top; }
td.id, td.date, td.n { font-family: ui-monospace, monospace; color: var(--dim); white-space: nowrap; } td.n { text-align: right; }
td.made { color: var(--dim); white-space: nowrap; } tr.tag td { border-top: 2px solid var(--fg); font-weight: 600; padding-top: 0.8rem; }
tr.picked td { background: var(--pick); } .dim { color: var(--dim); }
#range { position: sticky; top: 0; padding: 0.5rem 0; background: var(--bg); min-height: 1.5rem; }
pre { white-space: pre-wrap; background: var(--line); padding: 0.75rem; border-radius: 6px; font-size: 12px; }
summary { cursor: pointer; margin: 1rem 0 0.4rem; font-weight: 600; }
@media (max-width: 40rem) { td.date, td.made { display: none; } }")

(define error-page
  E -> [page 500 (document "Error" "" (make-string "<h1>Error</h1><pre>~A</pre>" (escape (error-to-string E))))])

\\ The list

(define history
  Setup Skip ->
    (let Repo (git.open-repo (root-of Setup))
         Main (main-commit Repo)
         From (whole-number Skip)
         Rows (commits Repo Main (+ From 200))
         Tags (tags Repo)
         Head (git.resolve-revision Repo "HEAD")
      [page 200
       (document "Change history" ""
                 (cn-all ["<h1>Change history</h1>"
                          (make-string "<p><a href=c#34;/map?from=~A&to=worktree&new=1c#34;>The work not yet committed</a>, from HEAD, <span class=c#34;dimc#34;>~A</span>, made anew each time</p>"
                                       Head (short Head))
                          (this-branch Setup Repo Main Head)
                          (branches Setup Repo Main)
                          "<h2>main</h2><div id=c#34;rangec#34; class=c#34;dimc#34;>Tick two commits to map the run of them.</div><table>"
                          (cn-all (map (/. E (row Setup Repo Tags E)) (drop From Rows)))
                          "</table>"
                          (if (= (length Rows) (+ From 200))
                              (make-string "<p><a href=c#34;/?skip=~Ac#34;>Older</a></p>" (+ From 200))
                              "")
                          (script)]))]))

(define drop
  0 L -> L
  _ [] -> []
  N [_ | L] -> (drop (- N 1) L))

(define main-commit
  Repo -> (trap-error (git.resolve-revision Repo "refs/heads/main") (/. E (git.resolve-revision Repo "HEAD"))))

\\ Main's first-parent history, newest first, at most Count commits.
(define commits
  Repo Main Count -> (let Found (vector 1)
                          _ (vector-> Found 1 [])
                          _ (git.each-commit Repo Main Count true (/. E (vector-> Found 1 [E | (<-vector Found 1)])))
                       (reverse (<-vector Found 1))))

\\ The tags' names by the commits they name, as [[Id Name ...] ...]. A tag whose object is gone or does
\\ not read names none, rather than stopping the list.
(define tags
  Repo -> (mapcan (/. R (let Name (fst R)
                          (if (git.prefix? "refs/tags/" Name)
                              (map (/. Id [Id (git.after "refs/tags/" Name)])
                                   (trap-error (peeled Repo (snd R)) (/. E [])))
                              [])))
                  (git.refs Repo)))

(define row
  Setup Repo Tags E ->
    (let Id (git.log-entry.id E)
         Parents (git.log-entry.parents E)
         Tagged (mapcan (/. T (if (= (hd T) Id) [(hd (tl T))] [])) Tags)
         Day (date (git.log-entry.time E))
         Subject (escape (git.log-entry.subject E))
         Line (if (empty? Parents)
                  (make-string "<tr><td></td><td class=c#34;idc#34;>~A</td><td class=c#34;datec#34;>~A</td><td>~A <span class=c#34;dimc#34;>(the first commit)</span></td><td></td><td></td></tr>"
                               (short Id) Day Subject)
                  (let From (hd Parents)
                    (make-string "<tr data-from=c#34;~Ac#34; data-to=c#34;~Ac#34;><td><input type=c#34;checkboxc#34; class=c#34;pickc#34; aria-label=c#34;Tick for a runc#34;></td><td class=c#34;idc#34;>~A</td><td class=c#34;datec#34;>~A</td><td><a href=c#34;/map?from=~A&to=~Ac#34;>~A</a>~A</td><td class=c#34;nc#34;>~A</td><td class=c#34;madec#34;>~A</td></tr>"
                                 From Id (short Id) Day From Id Subject
                                 (if (empty? (tl Parents)) "" " <span class=c#34;dimc#34;>(merge)</span>")
                                 (files-changed Repo From Id)
                                 (made-mark Setup From Id))))
      (cn (cn-all (map (/. Name (make-string "<tr class=c#34;tagc#34;><td colspan=c#34;6c#34;>~A</td></tr>"
                                             (escape Name)))
                       Tagged))
          Line)))

(define made-mark
  Setup From To -> (if (file? (page-path Setup (cache-key Setup From To))) "made" ""))

(define files-changed
  Repo From Id -> (let N (length (git.revision-changes Repo From Id))
                    (if (= N 1) "1 file" (make-string "~A files" N))))

\\ The branch HEAD is on, where main does not reach it, mapped from where it leaves main.
(define this-branch
  Setup Repo Main Head ->
    (let Ref (git.head-ref Repo)
         Bases (if (and (git.prefix? "refs/heads/" Ref) (not (ancestor? Repo Head Main)))
                   (git.merge-bases Repo Main Head)
                   [])
      (if (empty? Bases)
          ""
          (make-string "<p><a href=c#34;/map?from=~A&to=~Ac#34;>This branch, ~A</a>, from where it leaves main, <span class=c#34;dimc#34;>~A ~A</span></p>"
                       (hd Bases) Head (escape (git.after "refs/heads/" Ref)) (short (hd Bases))
                       (made-mark Setup (hd Bases) Head)))))

\\ The local branches main does not reach, each mapped from where it leaves main, folded.
(define branches
  Setup Repo Main ->
    (let Rows (mapcan (/. R (branch-row Setup Repo Main (fst R) (snd R))) (git.refs Repo))
      (if (empty? Rows)
          ""
          (cn-all [(make-string "<details><summary>~A not merged into main</summary><table>"
                                (if (= (length Rows) 1) "1 branch" (make-string "~A branches" (length Rows))))
                   (cn-all Rows) "</table></details>"]))))

(define branch-row
  Setup Repo Main Name Tip ->
    (if (and (git.prefix? "refs/heads/" Name) (not (= Tip Main)) (not (ancestor? Repo Tip Main)))
        (let Bases (git.merge-bases Repo Main Tip)
          (if (empty? Bases)
              []
              [(make-string "<tr><td class=c#34;idc#34;>~A</td><td><a href=c#34;/map?from=~A&to=~Ac#34;>~A</a> <span class=c#34;dimc#34;>~A</span></td><td class=c#34;madec#34;>~A</td></tr>"
                            (short Tip) (hd Bases) Tip (escape (git.after "refs/heads/" Name))
                            (escape (subject (commit-text Repo Tip))) (made-mark Setup (hd Bases) Tip))]))
        []))

(define commit-text
  Repo Id -> (buffer.string (snd (git.read-object Repo Id))))

\\ A commit's subject: its message's first line.
(define subject
  Text -> (after-blank (pieces 10 Text)))

(define after-blank
  [] -> ""
  ["" L | _] -> L
  [_ | More] -> (after-blank More))

(define script
  -> "<script>
const bar = document.getElementById('range');
const said = bar.textContent;
let order = [];
document.querySelectorAll('input.pick').forEach(box => box.addEventListener('change', () => {
  const row = box.closest('tr');
  order = order.filter(r => r !== row);
  if (box.checked) { order.push(row); if (order.length > 2) { const old = order.shift(); old.querySelector('input').checked = false; } }
  document.querySelectorAll('tr.picked').forEach(r => r.classList.remove('picked'));
  order.forEach(r => r.classList.add('picked'));
  if (order.length === 2) {
    const rows = [...document.querySelectorAll('tr[data-to]')];
    const [newer, older] = order.slice().sort((a, b) => rows.indexOf(a) - rows.indexOf(b));
    const n = rows.indexOf(older) - rows.indexOf(newer) + 1;
    bar.innerHTML = '';
    const a = document.createElement('a');
    a.href = '/map?from=' + older.dataset.from + '&to=' + newer.dataset.to;
    a.textContent = 'Map the ' + n + ' commits from ' + older.dataset.to.slice(0, 8) + ' to ' + newer.dataset.to.slice(0, 8);
    bar.appendChild(a);
  } else bar.textContent = said;
}));
</script>")

\\ A map

\\ The map from FromText to ToText, as [run From To FromLabel ToLabel], the commits and how the gatherer
\\ is to name them, or the page that says why there is none.
(define map-run
  Setup FromText ToText ->
    (let Repo (git.open-repo (root-of Setup))
         From (commit-named Repo FromText)
         Tree (= ToText "worktree")
         To (if Tree [(git.resolve-revision Repo "HEAD")] (commit-named Repo ToText))
      (cases (or (empty? From) (empty? To))
               [page 400 (document "Not a commit" ""
                                   "<h1>Not a commit</h1><p>from and to name commits by their IDs; to may be worktree.</p>")]
             (not (ancestor? Repo (hd From) (hd To)))
               [page 400 (document "Not a range" ""
                                   (make-string "<h1>Not a range</h1><p>~A is not an ancestor of ~A, so the commits between them are not a run of commits.</p>"
                                                (short (hd From)) (if Tree "HEAD" (short (hd To)))))]
             Tree [run (hd From) "worktree" (label Repo (hd From)) "worktree"]
             true [run (hd From) (hd To) (label Repo (hd From)) (label Repo (hd To))])))

\\ A map asked for: [Answer State], what the handler is to send and the worker's state after.
(define map-asked
  Setup [run From To FromLabel ToLabel] New State ->
    (let Key (cache-key Setup From To)
         Next (advance Setup (asked Setup [Key FromLabel ToLabel] New State))
         Here (make-string "/map?from=~A&to=~A" From To)
         Status (status-of Setup Key Next)
      [(cases New [redirect Here]
              (= Status [made]) [file (page-path Setup Key)]
              true (waiting Here From To Status))
       Next])
  _ Answer _ State -> [Answer State])

(define waiting
  _ From To [queued Ahead] ->
    (refreshing From To (make-string "<p>Queued, after ~A.</p>"
                                     (if (= Ahead 1) "1 other map" (make-string "~A other maps" Ahead))))
  _ From To [running Seconds Tail] ->
    (refreshing From To (make-string "<p>Being made, for ~A s. The steps it has begun:</p><pre>~A</pre>"
                                     Seconds (escape (join-with "c#10;" (map (fn unprefixed) (pieces 10 Tail))))))
  Here From To [failed Tail] ->
    [page 200 (document "Change map failed" ""
                        (make-string "<h1>Change map from ~A to ~A</h1><p>Making it failed. <a href=c#34;~A&new=1c#34;>Try again</a></p><pre>~A</pre><p><a href=c#34;/c#34;>The history</a></p>"
                                     (short From) (shown To) Here (escape Tail)))])

\\ A line of the log as the waiting page shows it, without the name of the program that said it.
(define unprefixed
  Line -> (if (and (>= (size Line) 12) (= (part Line 0 12) "change-map: ")) (part Line 12 (size Line)) Line))

(define shown
  "worktree" -> "the work not yet committed"
  Id -> (short Id))

(define refreshing
  From To Text -> [page 200 (document "Change map" "<meta http-equiv=c#34;refreshc#34; content=c#34;2c#34;>c#10;"
                                      (make-string "<h1>Change map from ~A to ~A</h1>~A<p><a href=c#34;/c#34;>The history</a></p>"
                                                   (short From) (shown To) Text))])

\\ Handlers: each passes its request on to the worker, and sends back what it answers.

(define handle
  Config Request -> (let Target (http.target Request)
                      (trap-error (route Config (http.method Request) (target-path Target) (query Target))
                                  (/. E (http.response 500 [["Content-Type" "text/plain; charset=utf-8"]]
                                                       (buffer.from-string (error-to-string E)))))))

(define route
  Config "GET" "/" Query -> (answered (ask Config [history (value-of "skip" Query)]))
  Config "GET" "/map" Query -> (answered (ask Config [a-map (value-of "from" Query) (value-of "to" Query)
                                                            (= (value-of "new" Query) "1")]))
  _ "GET" _ _ -> (http.response 404 [["Content-Type" "text/plain; charset=utf-8"]] (buffer.from-string "Not found"))
  _ _ _ _ -> (http.response 405 [["Allow" "GET"]] (buffer.new 0)))

(define target-path
  Target -> (let I (index-of 63 Target 0) (if (< I 0) Target (part Target 0 I))))

\\ A target's query as [Name Value] pairs, taken as they are written: what this server links to needs no
\\ decoding.
(define query
  Target -> (let I (index-of 63 Target 0)
              (if (< I 0)
                  []
                  (map (/. P (let J (index-of 61 P 0) (if (< J 0) [P ""] [(part P 0 J) (part P (+ J 1) (size P))])))
                       (pieces 38 (part Target (+ I 1) (size Target)))))))

(define value-of
  Name Query -> (let Found (assoc Name Query) (if (empty? Found) "" (hd (tl Found)))))

\\ Asking the worker: it waits for the answer or the worker's end, so that a handler does not wait for
\\ ever on a worker that has gone.
(define ask
  [Requests Worker] Message ->
    (let R (channel.new 1)
         M (shen-jit.on-error (freeze (isolate.monitor Worker)) (freeze (channel.close R)))
         Got (shen-jit.finally (freeze (do (channel.send Requests (append Message [(channel.sender R)]))
                                           (channel.receive-any [R M])))
                               (freeze (do (trap-error (channel.close R) (/. E skip))
                                           (trap-error (channel.close M) (/. E skip)))))
      (answer R Got)))

(define answer
  R [R Answer] -> Answer
  _ _ -> (die "the worker has ended"))

(define answered
  [page Status Html] -> (http.response Status (html-headers) (buffer.from-string Html))
  [redirect Url] -> (http.response 303 [["Location" Url]] (buffer.new 0))
  [file Path] -> (http.response 200 (html-headers) (ok! "the map" (io.read-file Path 67108864))))

(define html-headers
  -> [["Content-Type" "text/html; charset=utf-8"] ["Cache-Control" "no-store"]])

\\ The whole of it

(define main
  [_ Shen] -> (serve Shen 0)
  [_ Shen Port] -> (serve Shen (hd (read-from-string Port)))
  _ -> (error "usage: shen-jit script tools/change-history.shenmod SHEN [PORT]"))

(define serve
  Shen Port ->
    (let Repo (git.open-repo ".")
         Root (hd (git.repo.root Repo))
         Tool (fs.parent (ok! "this script" (fs.resolve (hd (value *argv*)))))
         Cache (fs.join Root "build/change-history")
         _ (ok! Cache (fs.mkdirs Cache))
         Setup [(ok! Shen (fs.resolve Shen)) Tool Root Cache (tools-tag Repo Tool)]
         _ (grammar.finish)
      (isolate.scope
        (/. Scope
          (let R (channel.new 64)
               Requests (channel.sender R)
               Worker (shen-jit.on-error (freeze (isolate.spawn-in Scope worker [Setup (channel.give R)]))
                                         (freeze (channel.close R)))
               S (http.listen "127.0.0.1" Port [handle [Requests Worker]]
                              [[max-connections 8] [response-body-limit 67108864]])
               _ (pr (make-string "change-history: serving http://127.0.0.1:~A/~%" (http.port S)) (value *sterror*))
               Result (shen-jit.finally (freeze (http.run S)) (freeze (channel.close Requests)))
            (if (= Result (:ok [])) true (die "the server failed")))))))

)

(change-history.main (value *argv*))
