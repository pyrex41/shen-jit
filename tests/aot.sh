#!/usr/bin/env bash
# End-to-end test for Shen/JIT AOT Yggdrasil slice builder (tools/aot-build.sh).
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/shen-jit-aot-test.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

# 1. Minimal slice: toplevel boot order, fib, *argv*, stdin/stdout, and --portable-mem.
mkdir -p "$WORK/slice1"
cat > "$WORK/slice1/yggdrasil.manifest.txt" <<'EOF'
kernel-version=43.7
needs-eval=false
user=main.kl
EOF
cat > "$WORK/slice1/kernel.kl" <<'EOF'
(defun shen.initialise () (set *kboot* 40))
(set *ktop* 2)
EOF
cat > "$WORK/slice1/main.kl" <<'EOF'
(defun fib (N) (if (< N 2) N (+ (fib (- N 1)) (fib (- N 2)))))
(defun write-str (S)
  (if (= S "")
      ()
      (do (write-byte (string->n S) (value *stoutput*))
          (write-str (tlstr S)))))
(write-str (cn (str (+ (value *kboot*) (value *ktop*)))
           (cn " "
           (cn (str (fib 20))
           (cn " "
           (cn (hd (tl (value *argv*))) (n->string 10)))))))
EOF

bash "$ROOT/tools/aot-build.sh" "$WORK/slice1" "$WORK/app1"
OUT1="$("$WORK/app1" hello-arg)"
[ "$OUT1" = "42 6765 hello-arg" ] || { echo "FAIL slice1 native: got '$OUT1'" >&2; exit 1; }

# Same slice with --portable-mem (Wasm memory backend) + GC stress.
bash "$ROOT/tools/aot-build.sh" "$WORK/slice1" "$WORK/app1-portable" --portable-mem --opt -Os
OUT1P="$(SHEN_JIT_GC_STRESS=1 SHEN_JIT_MAX_HEAP=256M "$WORK/app1-portable" wasm-ready)"
[ "$OUT1P" = "42 6765 wasm-ready" ] || { echo "FAIL slice1 portable: got '$OUT1P'" >&2; exit 1; }

# wasm32-wasi, where a WASI compiler and a runtime are found: wasmtime, or Node 24
# or newer (Node 22.23 crashed on modules that wasmtime and Node 24 run).
WASM_RUN=""
if command -v wasmtime >/dev/null 2>&1; then
    WASM_RUN=wasmtime
elif command -v node >/dev/null 2>&1 && [ "$(node -p 'process.versions.node.split(".")[0]')" -ge 24 ]; then
    WASM_RUN=node
fi
# wasm_run STACK_BYTES FILE ARGS...: runs FILE with an engine stack of STACK_BYTES (0: the default).
wasm_run() {
    local stack="$1"; shift
    if [ "$WASM_RUN" = wasmtime ]; then
        local flags=()
        [ "$stack" = 0 ] || flags=(-W "max-wasm-stack=$stack")
        wasmtime run ${flags[@]+"${flags[@]}"} \
            --env SHEN_JIT_GC_STRESS="${SHEN_JIT_GC_STRESS:-}" --env SHEN_JIT_MAX_HEAP="${SHEN_JIT_MAX_HEAP:-}" "$@"
    else
        SHEN_JIT_WASM_STACK_MB=$(( stack / 1048576 )) node --no-warnings "$ROOT/tools/run-wasi.mjs" "$@"
    fi
}
if [ -z "${WASI_CC:-}" ] && [ ! -x "$ROOT/.deps/wasi-sdk/bin/clang" ]; then
    echo "skip wasm32-wasi: no WASI compiler (set WASI_CC, or put a WASI SDK in .deps/wasi-sdk)"
elif [ -z "$WASM_RUN" ]; then
    echo "skip wasm32-wasi: no wasmtime, and no Node 24 or newer"
else
    bash "$ROOT/tools/aot-build.sh" "$WORK/slice1" "$WORK/app1.wasm" --target wasm32-wasi --opt -Os
    OUT1W="$(SHEN_JIT_GC_STRESS=1 SHEN_JIT_MAX_HEAP=256M wasm_run 0 "$WORK/app1.wasm" from-wasm)"
    [ "$OUT1W" = "42 6765 from-wasm" ] || { echo "FAIL slice1 wasm32-wasi: got '$OUT1W'" >&2; exit 1; }
    WASM_TESTED=1
fi

# 2. Uncaught error exits with status 1.
mkdir -p "$WORK/slice-err"
cat > "$WORK/slice-err/yggdrasil.manifest.txt" <<'EOF'
kernel-version=43.7
needs-eval=false
user=err.kl
EOF
cat > "$WORK/slice-err/kernel.kl" <<'EOF'
(defun shen.initialise () true)
EOF
cat > "$WORK/slice-err/err.kl" <<'EOF'
(simple-error "boom")
EOF

bash "$ROOT/tools/aot-build.sh" "$WORK/slice-err" "$WORK/app-err"
set +e
"$WORK/app-err" >/dev/null 2>"$WORK/err.stderr"
RC=$?
set -e
[ "$RC" -eq 1 ] || { echo "FAIL slice-err: expected exit 1, got $RC" >&2; exit 1; }
grep -q "boom" "$WORK/err.stderr" || { echo "FAIL slice-err: missing 'boom' in stderr" >&2; exit 1; }

# 3. Duplicate user defun refused with exit 3 (Yggdrasil contract).
mkdir -p "$WORK/slice-dup"
cat > "$WORK/slice-dup/yggdrasil.manifest.txt" <<'EOF'
kernel-version=43.7
needs-eval=false
user=dup.kl
EOF
cat > "$WORK/slice-dup/kernel.kl" <<'EOF'
(defun shen.initialise () true)
EOF
cat > "$WORK/slice-dup/dup.kl" <<'EOF'
(defun f (X) X)
(defun f (X) (+ X 1))
(f 1)
EOF

set +e
bash "$ROOT/tools/aot-build.sh" "$WORK/slice-dup" "$WORK/app-dup" 2>"$WORK/dup.stderr"
RC=$?
set -e
[ "$RC" -eq 3 ] || { echo "FAIL slice-dup: expected exit 3, got $RC" >&2; exit 1; }

# 4. needs-eval=true refused with exit 3 (Yggdrasil capability SKIP).
mkdir -p "$WORK/slice-eval"
cat > "$WORK/slice-eval/yggdrasil.manifest.txt" <<'EOF'
kernel-version=43.7
needs-eval=true
user=e.kl
EOF
cat > "$WORK/slice-eval/kernel.kl" <<'EOF'
(defun shen.initialise () true)
EOF
cat > "$WORK/slice-eval/e.kl" <<'EOF'
(eval-kl (cons + (cons 1 (cons 2 ()))))
EOF

set +e
bash "$ROOT/tools/aot-build.sh" "$WORK/slice-eval" "$WORK/app-eval" 2>"$WORK/eval.stderr"
RC=$?
set -e
[ "$RC" -eq 3 ] || { echo "FAIL slice-eval: expected exit 3, got $RC" >&2; exit 1; }

# 5. With --c-calls, recursion deeper than the C stack holds raises "stack overflow", which
# trap-error catches. wide's frames first leave the guest stack's high-water
# mark far up, so deep's calls meet no growth check below it: only the check
# on the C stack stops them.
mkdir -p "$WORK/slice-deep"
cat > "$WORK/slice-deep/yggdrasil.manifest.txt" <<'EOF'
kernel-version=43.7
needs-eval=false
user=deep.kl
EOF
cat > "$WORK/slice-deep/kernel.kl" <<'EOF'
(defun shen.initialise () true)
EOF
{
    # (wide N): 30 values live across the recursive call, so a frame of 30 slots and more.
    LETS="" SUM="(+ 1 (wide (- N 1)))" CLOSE=""
    for i in $(seq 0 29); do
        LETS="$LETS(let A$i (+ N $i) "
        SUM="(+ A$i $SUM)"
        CLOSE="$CLOSE)"
    done
    echo "(defun wide (N) (if (= N 0) 0 $LETS$SUM$CLOSE))"
    cat <<'EOF'
(defun deep (N) (if (= N 0) 0 (+ 1 (deep (- N 1)))))
(defun write-str (S)
  (if (= S "")
      ()
      (do (write-byte (string->n S) (value *stoutput*))
          (write-str (tlstr S)))))
(write-str (cn (str (wide 50000)) " "))
(write-str (trap-error (str (deep 100000000)) (lambda E (error-to-string E))))
(write-str (cn " " (str (deep 1000))))
EOF
} > "$WORK/slice-deep/deep.kl"

bash "$ROOT/tools/aot-build.sh" "$WORK/slice-deep" "$WORK/app-deep" --c-calls
OUTD="$("$WORK/app-deep")"
[ "$OUTD" = "37522550000 stack overflow 1000" ] || { echo "FAIL slice-deep: got '$OUTD'" >&2; exit 1; }

# 6. --stack-size gives the program a bigger C stack: 10^6 frames fit, as under
# the JIT, and the check still stops deeper recursion.
mkdir -p "$WORK/slice-big"
cp "$WORK/slice-deep/yggdrasil.manifest.txt" "$WORK/slice-deep/kernel.kl" "$WORK/slice-big/"
grep -v '^(write-str' "$WORK/slice-deep/deep.kl" > "$WORK/slice-big/deep.kl"
cat >> "$WORK/slice-big/deep.kl" <<'EOF'
(write-str (str (deep 1000000)))
(write-str (cn " " (trap-error (str (deep 100000000)) (lambda E (error-to-string E)))))
EOF
bash "$ROOT/tools/aot-build.sh" "$WORK/slice-big" "$WORK/app-big" --c-calls --stack-size 256M
OUTB="$("$WORK/app-big")"
[ "$OUTB" = "1000000 stack overflow" ] || { echo "FAIL slice-big: got '$OUTB'" >&2; exit 1; }

# 7. --no-stack-check builds and runs a program that stays within the stack.
bash "$ROOT/tools/aot-build.sh" "$WORK/slice1" "$WORK/app1-nocheck" --c-calls --no-stack-check
OUT1N="$("$WORK/app1-nocheck" unchecked)"
[ "$OUT1N" = "42 6765 unchecked" ] || { echo "FAIL slice1 --no-stack-check: got '$OUT1N'" >&2; exit 1; }

# 8. --deep-calls, the default, unwinds the C stack to a loop past a bounded
# depth, so calls nest on the guest stack: 10^6 frames, plain and through
# freeze and thaw, a handler in every frame across the unwinds, and a raise
# from 10^6 deep caught at the top; the guest stack's limit still stops deeper
# recursion.
mkdir -p "$WORK/slice-wdeep"
cp "$WORK/slice-deep/yggdrasil.manifest.txt" "$WORK/slice-deep/kernel.kl" "$WORK/slice-wdeep/"
grep -v '^(write-str\|^(defun wide' "$WORK/slice-deep/deep.kl" > "$WORK/slice-wdeep/deep.kl"
cat >> "$WORK/slice-wdeep/deep.kl" <<'EOF'
(defun frz (N) (if (= N 0) 0 (+ 1 (thaw (freeze (frz (- N 1)))))))
(defun five (A B C D N) (if (= N 0) A (+ 1 (five A B C D (- N 1)))))
(defun depth () (hd (tl (value *argv*))))
(defun n () (if (= (depth) "c") 1000 1000000))
(defun catchy (N) (if (= N 0) (simple-error "bottom") (+ 1 (trap-error (catchy (- N 1)) (lambda E 0)))))
(defun raiser (N) (if (= N 0) (simple-error "bottom") (+ 1 (raiser (- N 1)))))
(write-str (trap-error (str (+ (deep (n)) (frz (n)))) (lambda E (error-to-string E))))
(write-str (cn " " (str (catchy (n)))))
(write-str (cn " " (trap-error (str (raiser (n))) (lambda E (error-to-string E)))))
(write-str (cn " " (trap-error (str (deep 100000000)) (lambda E (error-to-string E)))))
(write-str (cn " " (trap-error (str (frz 100000000)) (lambda E (error-to-string E)))))
(write-str (cn " " (trap-error (str ((fn five) 0 0 0 0 10)) (lambda E (error-to-string E)))))
EOF
bash "$ROOT/tools/aot-build.sh" "$WORK/slice-wdeep" "$WORK/app-wdeep"
OUTW="$("$WORK/app-wdeep" deep)"
[ "$OUTW" = "2000000 1000000 bottom stack overflow stack overflow 10" ] || { echo "FAIL slice-wdeep --deep-calls: got '$OUTW'" >&2; exit 1; }

# 8b. Handlers nested past 64 in one function; a stack too small to check is refused,
# and the smallest allowed still raises "stack overflow".
mkdir -p "$WORK/slice-nest"
cp "$WORK/slice-deep/yggdrasil.manifest.txt" "$WORK/slice-deep/kernel.kl" "$WORK/slice-nest/"
{
    grep -v '^(write-str\|^(defun wide' "$WORK/slice-deep/deep.kl"
    NEST="X"
    for i in $(seq 1 80); do NEST="(trap-error (+ $i $NEST) (lambda E 0))"; done
    echo "(defun nest (X) $NEST)"
    echo '(write-str (str (nest 0)))'
    echo '(write-str (cn " " (trap-error (str (deep 10000000)) (lambda E (error-to-string E)))))'
} > "$WORK/slice-nest/deep.kl"
bash "$ROOT/tools/aot-build.sh" "$WORK/slice-nest" "$WORK/app-nest"
OUTN="$("$WORK/app-nest")"
[ "$OUTN" = "3240 10000000" ] || { echo "FAIL slice-nest: got '$OUTN'" >&2; exit 1; }
if bash "$ROOT/tools/aot-build.sh" "$WORK/slice-nest" "$WORK/app-nest-256k" --c-calls --stack-size 256K 2>/dev/null; then
    echo "FAIL --stack-size 256K was accepted" >&2; exit 1
fi
bash "$ROOT/tools/aot-build.sh" "$WORK/slice-nest" "$WORK/app-nest-512k" --c-calls --stack-size 512K
OUTN="$("$WORK/app-nest-512k")"
[ "$OUTN" = "3240 stack overflow" ] || { echo "FAIL slice-nest --stack-size 512K: got '$OUTN'" >&2; exit 1; }

# 9. On Wasm, deep calls nest as deep on the engine's default stack. Built with --c-calls, calls nest on the engine's stack, and the
# guest stack's cap stops them before it runs out.
if [ -n "${WASM_TESTED:-}" ]; then
    bash "$ROOT/tools/aot-build.sh" "$WORK/slice-wdeep" "$WORK/app-wdeep.wasm" --target wasm32-wasi
    OUTW="$(wasm_run 0 "$WORK/app-wdeep.wasm" deep)"
    [ "$OUTW" = "2000000 1000000 bottom stack overflow stack overflow 10" ] || { echo "FAIL slice-wdeep wasm: got '$OUTW'" >&2; exit 1; }
    bash "$ROOT/tools/aot-build.sh" "$WORK/slice-wdeep" "$WORK/app-wdeep-c.wasm" --target wasm32-wasi --c-calls
    OUTW="$(wasm_run 0 "$WORK/app-wdeep-c.wasm" c)"
    [ "$OUTW" = "2000 1000 bottom stack overflow stack overflow 10" ] || { echo "FAIL slice-wdeep wasm --c-calls: got '$OUTW'" >&2; exit 1; }
    # Without the tail call proposal, tail calls go through a loop.
    bash "$ROOT/tools/aot-build.sh" "$WORK/slice-wdeep" "$WORK/app-wdeep-nt.wasm" --target wasm32-wasi --no-tail-calls
    OUTW="$(wasm_run 0 "$WORK/app-wdeep-nt.wasm" deep)"
    [ "$OUTW" = "2000000 1000000 bottom stack overflow stack overflow 10" ] || { echo "FAIL slice-wdeep wasm --no-tail-calls: got '$OUTW'" >&2; exit 1; }
    # A larger engine stack with deep calls, and handlers nested past 64.
    bash "$ROOT/tools/aot-build.sh" "$WORK/slice-wdeep" "$WORK/app-wdeep-big.wasm" --target wasm32-wasi --stack-size 64M
    OUTW="$(wasm_run 67108864 "$WORK/app-wdeep-big.wasm" deep)"
    [ "$OUTW" = "2000000 1000000 bottom stack overflow stack overflow 10" ] || { echo "FAIL slice-wdeep wasm --stack-size 64M: got '$OUTW'" >&2; exit 1; }
    bash "$ROOT/tools/aot-build.sh" "$WORK/slice-nest" "$WORK/app-nest.wasm" --target wasm32-wasi
    OUTN="$(wasm_run 0 "$WORK/app-nest.wasm")"
    [ "$OUTN" = "3240 10000000" ] || { echo "FAIL slice-nest wasm: got '$OUTN'" >&2; exit 1; }
fi

echo "AOT slice pipeline tests passed"
