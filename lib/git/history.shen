(shen.x.namespace git
  (use buffer)
  (import struct defstruct)
  (export each-commit each-commit-between commit-subject log-entry log-entry.time log-entry.id log-entry.subject log-entry.parents)

\\ A commit as log shows it: its committer's time, ID, subject and parents.
(defstruct log-entry (time : number) (id : string) (subject : string) (parents : (list string)))

\\ A commit's subject, from its text, as Git's log shows it: the first paragraph of its message, past
\\ blank lines, each line without the spaces that end it, joined by a space.
(define commit-subject
  Text -> (subject-of (split Text 10)))

(define subject-of
  Lines -> (join-text " " (first-paragraph (past-blank (message-lines Lines)))))

(define message-lines
  [] -> []
  ["" | More] -> More
  [_ | More] -> (message-lines More))

(define past-blank
  [L | More] -> (past-blank More) where (= (trim-end L) "")
  Lines -> Lines)

(define first-paragraph
  [] -> []
  [L | More] -> (let Line (trim-end L) (if (= Line "") [] [Line | (first-paragraph More)])))

(define log-record
  Repo Id ->
    (let V (require-type Repo Id "commit")
         Lines (split (buffer.string V) 10)
         Identity (one-header-line Lines "committer")
         Tail (trim (snd (partition-text Identity 62)))
         Date (decimal (fst (partition-text Tail 32)))
      (log-entry.make Date Id (subject-of Lines)
                      (if (element? Id (repo.shallow Repo)) [] (first-lines "parent " Lines)))))

(define log-take
  _ _ 0 _ _ _ -> true
  _ [] _ _ _ _ -> true
  Repo [Entry | Rest] Left Single Seen Visit ->
    (let _ (Visit Entry)
         Parents (log-entry.parents Entry)
         Candidates (if (and Single (cons? Parents)) [(hd Parents)] Parents)
         More (log-load Repo Candidates Seen Rest)
      (log-take Repo More (- Left 1) Single Seen Visit)))

\\ Queue holds the commits to show, the most recent first; each new one goes after those at least as
\\ recent, as Git's walk takes those of a time in the order it found them.
(define log-load
  _ [] _ Queue -> Queue
  R [Id | Ids] Seen Queue ->
    (if (cons? (lookup Seen Id))
        (log-load R Ids Seen Queue)
        (do (remember Seen Id true) (log-load R Ids Seen (log-insert (log-record R Id) Queue)))))

(define log-insert
  Entry [E | Es] -> [E | (log-insert Entry Es)] where (>= (log-entry.time E) (log-entry.time Entry))
  Entry Es -> [Entry | Es])

(define each-commit
  Repo Id Count FirstParent Visit -> (log-walk Repo [] Id Count FirstParent Visit))

\\ The commits Id reaches and Base does not, in log order, as git log Base..Id shows them.
(define each-commit-between
  Repo Base Id Count FirstParent Visit -> (log-walk Repo [(as-commit Repo Base)] Id Count FirstParent Visit))

\\ Seen starts with the commits Hidden reach, which the walk passes over.
(define log-walk
  Repo Hidden Id Count FirstParent Visit ->
    (let _ (ensure (and (integer? Count) (>= Count 0)) "invalid commit count")
         Seen (mark-ancestors Repo Hidden (dictionary))
      (log-take Repo (log-load Repo [(as-commit Repo Id)] Seen []) Count FirstParent Seen Visit)))

(declare each-commit [repo --> [string --> [number --> [boolean --> [[log-entry --> A] --> boolean]]]]])
(declare each-commit-between
  [repo --> [string --> [string --> [number --> [boolean --> [[log-entry --> A] --> boolean]]]]]])
(declare commit-subject [string --> string])
)
