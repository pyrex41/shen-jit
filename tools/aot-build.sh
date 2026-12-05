#!/usr/bin/env bash
# Shen/JIT AOT builder for Yggdrasil shaken slices.
#
#   tools/aot-build.sh <shaken-dir> <out-exe> [options]
#
# Options:
#   --emit-c FILE         copy generated C source to FILE
#   --c-only              stop after emitting C (requires --emit-c or writes <out-exe>)
#   --target TARGET       native (default) or wasm32-wasi
#   --portable-mem        use portable malloc-based heap/program space (no mmap)
#   --opt FLAG            C optimization flag (default: -O2; use -Os for smaller size)
#   --kernel-dir DIR      directory holding KLambda/*.kl universe
#   --keep-build          keep <out-exe>.build scratch directory
#
# Environment overrides:
#   SHEN_JIT              Shen/JIT checkout root (default: parent of tools/)
#   SHEN_JIT_BIN          Shen/JIT executable (default: $SHEN_JIT/build/shen-jit)
#   AOT_EMIT              aot-emit executable (default: $SHEN_JIT/build/aot-emit)
#   YGGDRASIL_ROOT        Yggdrasil checkout root (for KLambda/<version> lookup)
#   CC                    C compiler (default: cc; WASI_CC for wasm32-wasi)
set -euo pipefail

if [ $# -lt 2 ]; then
    echo "usage: $0 <shaken-dir> <out-exe> [--emit-c FILE] [--c-only] [--target native|wasm32-wasi] [--portable-mem] [--opt -O2|-Os] [--kernel-dir DIR] [--keep-build]" >&2
    exit 2
fi

DIR="$1"
OUT="$2"
shift 2

EMIT_C=""
C_ONLY=0
TARGET="native"
PORTABLE_MEM=0
OPT="-O2"
KERNEL_DIR=""
KEEP_BUILD=0

while [ $# -gt 0 ]; do
    case "$1" in
        --emit-c) EMIT_C="$2"; shift 2 ;;
        --c-only) C_ONLY=1; shift ;;
        --target) TARGET="$2"; shift 2 ;;
        --portable-mem) PORTABLE_MEM=1; shift ;;
        --opt) OPT="$2"; shift 2 ;;
        --kernel-dir) KERNEL_DIR="$2"; shift 2 ;;
        --keep-build) KEEP_BUILD=1; shift ;;
        *) echo "aot-build: unknown option: $1" >&2; exit 2 ;;
    esac
done

case "$DIR" in /*) ;; *) DIR="$PWD/$DIR" ;; esac
case "$OUT" in /*) ;; *) OUT="$PWD/$OUT" ;; esac
if [ -n "$EMIT_C" ]; then
    case "$EMIT_C" in /*) ;; *) EMIT_C="$PWD/$EMIT_C" ;; esac
fi

SHEN_JIT="${SHEN_JIT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
SHEN_JIT="$(cd "$SHEN_JIT" && pwd)"
SHEN_JIT_BIN="${SHEN_JIT_BIN:-$SHEN_JIT/build/shen-jit}"
AOT_EMIT="${AOT_EMIT:-$SHEN_JIT/build/aot-emit}"

if [ ! -f "$SHEN_JIT/src/port/shen-jit.kl" ]; then
    echo "aot: no Shen/JIT sources at $SHEN_JIT" >&2
    exit 3
fi

if [ ! -x "$SHEN_JIT_BIN" ] || [ ! -x "$AOT_EMIT" ]; then
    echo "aot: building shen-jit and aot-emit in $SHEN_JIT ..." >&2
    make -C "$SHEN_JIT" build/shen-jit build/aot-emit >&2
fi

MANIFEST="$DIR/yggdrasil.manifest.txt"
[ -f "$MANIFEST" ] || { echo "aot: missing manifest at $MANIFEST" >&2; exit 1; }

USERS="$(sed -n 's/^user=\(.*\)$/"\1"/p' "$MANIFEST" | tr '\n' ' ')"
[ -n "$USERS" ] || { echo "aot: no user= in manifest" >&2; exit 1; }
EVAL=false
if grep -qx 'needs-eval=true' "$MANIFEST"; then EVAL=true; fi

KERNEL="$(sed -n 's/^kernel-version=//p' "$MANIFEST")"
if [ -z "$KERNEL_DIR" ]; then
    if [ -n "${YGGDRASIL_ROOT:-}" ] && [ -d "$YGGDRASIL_ROOT/KLambda/$KERNEL" ]; then
        KERNEL_DIR="$YGGDRASIL_ROOT/KLambda/$KERNEL"
    elif [ -d "$(dirname "$DIR")/../KLambda/$KERNEL" ]; then
        KERNEL_DIR="$(cd "$(dirname "$DIR")/../KLambda/$KERNEL" && pwd)"
    elif [ -d "$SHEN_JIT/.deps/kernel/klambda" ]; then
        KERNEL_DIR="$SHEN_JIT/.deps/kernel/klambda"
    else
        echo "aot: cannot locate KLambda universe for kernel '$KERNEL' (pass --kernel-dir or set YGGDRASIL_ROOT)" >&2
        exit 1
    fi
fi
case "$KERNEL_DIR" in /*) ;; *) KERNEL_DIR="$PWD/$KERNEL_DIR" ;; esac

UNIVERSE=""
for f in toplevel core sys dict sequent yacc reader prolog track load writer macros declarations types t-star init; do
    if [ -f "$KERNEL_DIR/$f.kl" ]; then
        UNIVERSE="$UNIVERSE \"$KERNEL_DIR/$f.kl\""
    fi
done
[ -n "$UNIVERSE" ] || { echo "aot: no .kl files found in $KERNEL_DIR" >&2; exit 1; }

WORK="$OUT.build"
rm -rf "$WORK"
mkdir -p "$WORK/sbc" "$WORK/tools"
cleanup() {
    if [ "$KEEP_BUILD" -eq 0 ]; then
        rm -rf "$WORK"
    fi
}
trap cleanup EXIT

# Stage 0 lowerer tools (same rename convention as Shen/JIT Makefile & Yggdrasil).
if [ -f "$SHEN_JIT/build/tools/namespaces.shen" ] && [ -f "$SHEN_JIT/build/tools/lower.shen" ]; then
    cp "$SHEN_JIT/build/tools/lower.shen" "$WORK/tools/lower.shen"
    cp "$SHEN_JIT/build/tools/namespaces.shen" "$WORK/tools/namespaces.shen"
    NAMESPACE_LOAD=1
else
    cat "$SHEN_JIT"/src/lowerer/{lower,inline,normalise,builders,emit,registers}.shen |
        sed -e 's/shen-jit\.lower\./stage0.lower./g' -e 's/^(shen\.x\.namespace shen-jit\.lower$/(shen.x.namespace stage0.lower/' \
            -e 's/^  (use shen-jit)$/  (use shen-jit) (use stage0)/' \
            -e 's/(shen-jit\.sealed? /(stage0.sealed? /g' -e 's/(shen-jit\.inline-body /(stage0.inline-body /g' > "$WORK/tools/lower.shen"
    NAMESPACE_LOAD=""
fi
sed -e '/^(load "src\/lowerer\/host.shen")$/d' \
    -e '/^(load "build\/tools\/namespaces.shen")$/d' \
    -e '/^(load "build\/tools\/lower.shen")$/d' \
    -e '/^(shen-jit\.stage0\.main (value \*argv\*))$/d' \
    "$SHEN_JIT/src/lowerer/stage0.shen" > "$WORK/tools/stage0.shen"
if [ -z "$NAMESPACE_LOAD" ]; then
    sed -i.bak '/^(stage0.namespaces.initialise)$/d' "$WORK/tools/stage0.shen"
fi

# Step 1: Lower shaken slice + reachable port closure into sealed.sbc.
SHEN_JIT_MAX_HEAP="${SHEN_JIT_MAX_HEAP:-1G}" "$SHEN_JIT_BIN" eval \
    -l "$SHEN_JIT/src/lowerer/host.shen" \
    ${NAMESPACE_LOAD:+-l "$WORK/tools/namespaces.shen"} \
    -l "$WORK/tools/lower.shen" \
    -l "$WORK/tools/stage0.shen" \
    -l "$SHEN_JIT/tools/aot-slice.shen" \
    -e "(yggdrasil.aot.build-checked \"$DIR\" [$USERS] $EVAL [\"$SHEN_JIT/src/port/shen-jit.kl\"] [$UNIVERSE] \"$WORK/sbc\")" \
    > "$WORK/lower.log" 2>&1 || { cat "$WORK/lower.log" >&2; exit 1; }

if [ -f "$WORK/sbc/aot-refused.txt" ]; then
    cat "$WORK/sbc/aot-refused.txt" >&2
    exit 3
fi
[ -s "$WORK/sbc/sealed.sbc" ] || { cat "$WORK/lower.log" >&2; echo "aot: lowerer wrote no code" >&2; exit 1; }

# Step 2: Emit C11 source from sealed.sbc.
"$AOT_EMIT" --sealed "$WORK/sbc/sealed.sbc" --entry yggdrasil.aot.main -o "$WORK/app.c" 2>> "$WORK/lower.log"

if [ -n "$EMIT_C" ]; then
    cp "$WORK/app.c" "$EMIT_C"
fi
if [ "$C_ONLY" -eq 1 ]; then
    if [ -z "$EMIT_C" ]; then
        cp "$WORK/app.c" "$OUT"
    fi
    grep -E '^aot(-emit)?:' "$WORK/lower.log" >&2 || true
    exit 0
fi

# Step 3: Compile generated C + slim AOT runtime into standalone binary.
AOT_DEFINES="-DSJ_AOT -DSJ_NO_THREADS"
if [ "$PORTABLE_MEM" -eq 1 ] || [ "$TARGET" = "wasm32-wasi" ]; then
    AOT_DEFINES="$AOT_DEFINES -DSJ_PORTABLE_MEM"
fi

RT_SRCS=(
    "$WORK/app.c"
    "$SHEN_JIT/src/aot/main.c"
    "$SHEN_JIT/src/aot/rt.c"
    "$SHEN_JIT/src/runtime/heap.c"
    "$SHEN_JIT/src/runtime/objects.c"
    "$SHEN_JIT/src/runtime/program.c"
    "$SHEN_JIT/src/runtime/dict.c"
    "$SHEN_JIT/src/runtime/prims.c"
)

if [ "$TARGET" = "wasm32-wasi" ]; then
    if [ -z "${WASI_CC:-}" ] && [ -x "$SHEN_JIT/.deps/wasi-sdk/bin/clang" ]; then
        COMPILER="$SHEN_JIT/.deps/wasi-sdk/bin/clang"
        DEFAULT_WASI_FLAGS="--sysroot=$SHEN_JIT/.deps/wasi-sdk/share/wasi-sysroot --target=wasm32-wasip1"
    else
        COMPILER="${WASI_CC:-clang}"
        DEFAULT_WASI_FLAGS="--target=wasm32-wasip1"
    fi
    TARGET_FLAGS="${WASI_FLAGS:-$DEFAULT_WASI_FLAGS}"
    $COMPILER $TARGET_FLAGS -std=c11 $OPT -Wall -Wextra -Wno-unused-parameter \
        $AOT_DEFINES -I"$SHEN_JIT/src" \
        -ffunction-sections -fdata-sections -Wl,--gc-sections -Wl,--strip-all \
        "${RT_SRCS[@]}" -lm -o "$OUT.tmp"
    mv "$OUT.tmp" "$OUT"
elif [ "$TARGET" = "native" ]; then
    COMPILER="${CC:-cc}"
    $COMPILER -std=c11 $OPT -Wall -Wextra -Wno-unused-parameter \
        $AOT_DEFINES -I"$SHEN_JIT/src" \
        -ffunction-sections -fdata-sections -Wl,--gc-sections \
        "${RT_SRCS[@]}" -lm -o "$OUT.tmp"
    if command -v strip >/dev/null 2>&1; then
        strip "$OUT.tmp" || true
    fi
    chmod +x "$OUT.tmp"
    mv "$OUT.tmp" "$OUT"
else
    echo "aot: unknown target '$TARGET' (expected native or wasm32-wasi)" >&2
    exit 2
fi

grep -E '^aot(-emit)?:' "$WORK/lower.log" >&2 || true
