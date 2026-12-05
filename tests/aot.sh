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

# If WASI SDK + Node are available, compile and run real wasm32-wasip1 binary.
if { [ -n "${WASI_CC:-}" ] || [ -x "$ROOT/.deps/wasi-sdk/bin/clang" ]; } && command -v node >/dev/null 2>&1; then
    bash "$ROOT/tools/aot-build.sh" "$WORK/slice1" "$WORK/app1.wasm" --target wasm32-wasi --opt -Os
    OUT1W="$(SHEN_JIT_GC_STRESS=1 SHEN_JIT_MAX_HEAP=256M node --no-warnings "$ROOT/tools/run-wasi.mjs" "$WORK/app1.wasm" from-wasm)"
    [ "$OUT1W" = "42 6765 from-wasm" ] || { echo "FAIL slice1 wasm32-wasi: got '$OUT1W'" >&2; exit 1; }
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

echo "AOT slice pipeline tests passed"
