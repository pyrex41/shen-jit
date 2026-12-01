\\ Every node of each C file's raw syntax tree, for tools/check-roots.py. A module,
\\ tools/c-nodes.shenmod: -m tools/c-nodes.shenmod loads it with io/file and tree-sitter.
\\
\\ (c-nodes.dump Grammar Output Paths) writes, for each file in Paths, a line
\\ "# index size checksum path", then one line a node:
\\ file-index TAB id TAB parent TAB kind TAB field TAB start TAB end TAB named (1 or 0).
\\ The checksum is H * 31 + byte over the file, kept to 32 bits. The dump holds positions only, and
\\ check-roots.py reads the files' text, so it recomputes size and checksum and refuses a file that changed.

(shen.x.namespace c-nodes
  (import result ok err)
  (use buffer)
  (use io)
  (use shen-jit)
  (use treesitter)
  (externals [input-limit node-limit out timeout])
  (export dump)

(define node-line
  F T Id -> (make-string "~A	~A	~A	~A	~A	~A	~A	~A~%" F Id (treesitter.parent T Id) (treesitter.kind T Id)
                         (treesitter.field T Id) (treesitter.start-byte T Id) (treesitter.end-byte T Id)
                         (if (treesitter.named? T Id) 1 0)))

(define nodes
  F T Id N Out -> true where (> Id N)
  F T Id N Out -> (do (pr (node-line F T Id) Out) (nodes F T (+ Id 1) N Out)))

(define checksum
  Input I N H -> H where (= I N)
  Input I N H -> (checksum Input (+ I 1) N (shen-jit.bit-and (+ (* H 31) (buffer.u8 Input I)) 4294967295)))

(define tree
  F Path Size Sum Out (:ok T) ->
    (do (pr (make-string "# ~A ~A ~A ~A~%" F Size Sum Path) Out)
        (nodes F T 1 (treesitter.node-count T) Out))
  _ Path _ _ _ (:err E) -> (error "c-nodes: ~A: ~A" Path (treesitter.error-message E)))

(define source-file
  Language F Path Out (:ok Input) ->
    (let Size (buffer.length Input)
      (tree F Path Size (checksum Input 0 Size 0) Out
        (treesitter.parse Language Input [[input-limit 16777216] [node-limit 4194304] [timeout 60000]])))
  _ _ Path _ _ -> (error "c-nodes: cannot read ~A" Path))

(define source-files
  _ _ [] _ -> true
  Language F [Path | Paths] Out ->
    (do (source-file Language F Path Out (io.read-file Path 16777216))
        (source-files Language (+ F 1) Paths Out)))

(define dump-to
  Output Paths (:ok Language) ->
    (let Out (open Output out)
      (do (source-files Language 0 Paths Out) (close Out)))
  _ _ (:err E) -> (error "c-nodes: grammar: ~A" (treesitter.error-message E)))

(define dump
  Grammar Output Paths -> (dump-to Output Paths (treesitter.load-language "C" [Grammar] "tree_sitter_c")))

)
