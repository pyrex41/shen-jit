\\ Shen/JIT AOT slice lowerer for Yggdrasil shaken slices.
\\
\\ Run under build/shen-jit from tools/aot-build.sh after loading Shen/JIT's
\\ stage 0 tools (src/lowerer/host.shen, renamed lowerer, stage0.shen):
\\
\\   (yggdrasil.aot.build-checked Slice Users Eval PortFiles Universe Out)
\\
\\ Matches Yggdrasil's builders/jit/build.shen contract:
\\   - Port overrides replace slice defuns of the same name, except when the
\\     slice's defun is a "yggdrasil read-data:" refusal.
\\   - Port closure keeps only port defuns transitively called by kept code.
\\   - Port support pulls missing kernel helpers needed by kept port code from
\\     Universe and records them in Out/aot-port-support.txt.
\\   - Duplicate user defuns or needs-eval=true write Out/aot-refused.txt
\\     (causing aot-build.sh to exit 3, Yggdrasil's capability SKIP).
\\   - Entry yggdrasil.aot.main runs: kernel toplevels -> shen.initialise ->
\\     user toplevels in manifest order.
\\   - Eval-free AOT seals all defined functions (kernel, port, and user) so
\\     aot-emit compiles calls to direct static C calls.

(define yggdrasil.aot.read
  File -> (compile (/. X (shen.<s-exprs> X)) (read-file-as-bytelist File)))

(define yggdrasil.aot.defun?
  [defun F Params | _] -> true
  _ -> false)

(define yggdrasil.aot.defuns
  Forms -> (stage0.filter (/. X (yggdrasil.aot.defun? X)) Forms))

(define yggdrasil.aot.tops
  Forms -> (stage0.filter (/. X (and (cons? X) (not (yggdrasil.aot.defun? X)))) Forms))

(define yggdrasil.aot.name
  [defun F | _] -> F)

(define yggdrasil.aot.names
  Defuns -> (map (/. D (yggdrasil.aot.name D)) Defuns))

(define yggdrasil.aot.table
  Defuns -> (let T (shen.dict 4096)
                 W (map (/. D (shen.dict-> T (yggdrasil.aot.name D) D)) Defuns)
              T))

(define yggdrasil.aot.lookup
  T K -> (trap-error (shen.<-dict T K) (/. E [])))

(define yggdrasil.aot.symbols
  [cons X Y] Acc -> (yggdrasil.aot.symbols Y Acc) where (shen-jit.symbol? X)
  [X | Xs] Acc -> (yggdrasil.aot.symbols Xs (yggdrasil.aot.symbols X Acc))
  X Acc -> [X | Acc] where (shen-jit.symbol? X)
  _ Acc -> Acc)

(define yggdrasil.aot.close
  [] _ _ _ Port Support -> [Port | Support]
  [Form | Todo] Kept PortT UniT Port Support
  -> (yggdrasil.aot.close-names
       (yggdrasil.aot.symbols Form [])
       Todo Kept PortT UniT Port Support))

(define yggdrasil.aot.close-names
  [] Todo Kept PortT UniT Port Support -> (yggdrasil.aot.close Todo Kept PortT UniT Port Support)
  [S | Ss] Todo Kept PortT UniT Port Support
  -> (yggdrasil.aot.close-names Ss Todo Kept PortT UniT Port Support)
     where (cons? (yggdrasil.aot.lookup Kept S))
  [S | Ss] Todo Kept PortT UniT Port Support
  -> (let P (yggdrasil.aot.lookup PortT S)
          U (yggdrasil.aot.lookup UniT S)
       (cond
         ((cons? P) (do (shen.dict-> Kept S [S])
                        (yggdrasil.aot.close-names Ss [P | Todo] Kept PortT UniT [P | Port] Support)))
         ((cons? U) (do (shen.dict-> Kept S [S])
                        (yggdrasil.aot.close-names Ss [U | Todo] Kept PortT UniT Port [U | Support])))
         (true (yggdrasil.aot.close-names Ss Todo Kept PortT UniT Port Support)))))

\\ Eval-free port overrides: fn uses templates directly (no eval-kl), and the
\\ templates of arities 2..4 are lowered as curried lambdas with fast entry points.
(define yggdrasil.aot.port-overrides
  -> [[defun shen-jit.make-form [f n]
        [let form [shen-jit.template f n]
          [do [put f shen.lambda-form form [value *property-vector*]] form]]]
      [defun shen-jit.template-2 [f]
        [lambda a [lambda b [[shen-jit.function f] a b]]]]
      [defun shen-jit.template-3 [f]
        [lambda a [lambda b [lambda c [[shen-jit.function f] a b c]]]]]
      [defun shen-jit.template-4 [f]
        [lambda a [lambda b [lambda c [lambda d [[shen-jit.function f] a b c d]]]]]]])

(define yggdrasil.aot.stubs
  -> [[defun shen-jit.eval-kl [x]
        [simple-error "this slice was compiled eval-free AOT and carries no compiler"]]])

(define yggdrasil.aot.index
  [] _ -> []
  [X | Xs] N -> [[N | X] | (yggdrasil.aot.index Xs (+ N 1))])

(define yggdrasil.aot.top-name
  N -> (concat yggdrasil.aot.top- N))

(define yggdrasil.aot.top-defuns
  [] -> []
  [[N | Form] | Rest] -> [[defun (yggdrasil.aot.top-name N) [] Form] | (yggdrasil.aot.top-defuns Rest)])

(define yggdrasil.aot.main-body
  [] -> true
  [[N | _] | Rest] -> [do [(yggdrasil.aot.top-name N)] (yggdrasil.aot.main-body Rest)])

(define yggdrasil.aot.boot-body
  [] UIndex HasInit -> (if HasInit
                           [do [shen.initialise] (yggdrasil.aot.main-body UIndex)]
                           (yggdrasil.aot.main-body UIndex))
  [[N | _] | Rest] UIndex HasInit
  -> [do [(yggdrasil.aot.top-name N)] (yggdrasil.aot.boot-body Rest UIndex HasInit)])

(define yggdrasil.aot.write-lines
  Path Names -> (let S (open Path out)
                     W (map (/. N (pr (make-string "~A~%" N) S)) Names)
                  (close S)))

(define yggdrasil.aot.duplicate
  [] -> []
  [N | Ns] -> N where (element? N Ns)
  [_ | Ns] -> (yggdrasil.aot.duplicate Ns))

(define yggdrasil.aot.refusal?
  (@s "yggdrasil read-data:" _) -> true
  [X | Y] -> (or (yggdrasil.aot.refusal? X) (yggdrasil.aot.refusal? Y))
  _ -> false)

(define yggdrasil.aot.overridden?
  PortT D -> (and (cons? (yggdrasil.aot.lookup PortT (yggdrasil.aot.name D)))
                  (not (yggdrasil.aot.refusal? D))))

(define yggdrasil.aot.write-refusal
  Out Msg -> (let S (open (cn Out "/aot-refused.txt") out)
                  W (pr Msg S)
               (close S)))

(define yggdrasil.aot.build-checked
  Slice Users true _ _ Out
  -> (yggdrasil.aot.write-refusal Out
       "aot: this slice requires eval-kl (needs-eval=true), which eval-free AOT binaries do not carry
")
  Slice Users false PortFiles Universe Out
  -> (let UForms (mapcan (/. U (yggdrasil.aot.read (cn Slice (cn "/" U)))) Users)
          Dup (yggdrasil.aot.duplicate (yggdrasil.aot.names (yggdrasil.aot.defuns UForms)))
       (if (= Dup [])
           (yggdrasil.aot.build Slice Users PortFiles Universe Out)
           (yggdrasil.aot.write-refusal Out
             (make-string "aot: ~A is defined more than once, and this target defines every function before the program starts~%" Dup)))))

(define yggdrasil.aot.build
  Slice Users PortFiles Universe Out
  -> (let KForms (yggdrasil.aot.read (cn Slice "/kernel.kl"))
          UForms (mapcan (/. U (yggdrasil.aot.read (cn Slice (cn "/" U)))) Users)
          PortRaw (yggdrasil.aot.defuns (mapcan (/. F (yggdrasil.aot.read F)) PortFiles))
          Ports0 (stage0.filter (/. D (and (not (= (yggdrasil.aot.name D) shen-jit.initialise))
                                           (not (= (yggdrasil.aot.name D) shen-jit.make-form))))
                                PortRaw)
          Ports  (append (yggdrasil.aot.port-overrides) Ports0)
          UniDs  (yggdrasil.aot.defuns (mapcan (/. F (yggdrasil.aot.read F)) Universe))
          PortT  (yggdrasil.aot.table Ports)
          UniT   (yggdrasil.aot.table UniDs)
          KDs    (yggdrasil.aot.defuns KForms)
          KTops  (yggdrasil.aot.tops KForms)
          UDs    (yggdrasil.aot.defuns UForms)
          UTops  (yggdrasil.aot.tops UForms)
          Stubs  (yggdrasil.aot.stubs)
          Kept   (yggdrasil.aot.table [])
          Slicing (map (/. N (shen.dict-> Kept N [N]))
                       (append (yggdrasil.aot.names KDs) (yggdrasil.aot.names UDs)))
          Stubbed (map (/. N (shen.dict-> Kept N [N])) (yggdrasil.aot.names Stubs))
          Overrides (stage0.filter (/. D (yggdrasil.aot.overridden? PortT D)) KDs)
          Replaced (map (/. D (yggdrasil.aot.lookup PortT (yggdrasil.aot.name D))) Overrides)
          KRest  (stage0.filter (/. D (not (yggdrasil.aot.overridden? PortT D))) KDs)
          HasInit (cons? (yggdrasil.aot.lookup Kept shen.initialise))
          KIndex (yggdrasil.aot.index KTops 0)
          UIndex (yggdrasil.aot.index UTops (length KTops))
          Tops   (append KIndex UIndex)
          Entry  [defun yggdrasil.aot.main []
                   (yggdrasil.aot.boot-body KIndex UIndex HasInit)]
          TopDs  (yggdrasil.aot.top-defuns Tops)
          Closed (yggdrasil.aot.close
                   (append KRest (append Replaced (append UDs (append Stubs [Entry | Tops]))))
                   Kept PortT UniT [] [])
          AllDs  (append KRest
                   (append Replaced
                     (append (hd Closed)
                       (append (tl Closed)
                         (append Stubs
                           (append UDs [Entry | TopDs]))))))
          Names  (yggdrasil.aot.names AllDs)
          Tables (shen-jit.host.set-tables AllDs)
          W1 (shen-jit.stage0.write-file (cn Out "/sealed.sbc")
               (shen-jit.stage0.lower-file AllDs Names))
          W2 (yggdrasil.aot.write-lines (cn Out "/aot-port-support.txt") (yggdrasil.aot.names (tl Closed)))
          W3 (yggdrasil.aot.write-lines (cn Out "/aot-port-kept.txt")
               (yggdrasil.aot.names (append Replaced (hd Closed))))
          P  (output "aot: ~A slice, ~A port, ~A support, ~A user defuns; ~A toplevel forms~%"
               (length KRest) (+ (length Replaced) (length (hd Closed))) (length (tl Closed))
               (length UDs) (length Tops))
       true))
