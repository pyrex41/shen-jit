#!/bin/sh
# Values held across a collection, checked over C syntax (tools/check-roots.shen).
#   sh tools/check-roots.sh SHEN sources   src/runtime, include/shen.h and the C over it (each file that
#       names shen_vm) against tools/check-roots-known.txt (make check-roots)
#   sh tools/check-roots.sh SHEN fixture [ADAPTER GRAMMAR]   tests/check_roots_fixture.c (test-tree-sitter)
# It builds the Tree-sitter adapter and C grammar from make deps-tree-sitter's sources, unless given them.
set -eu
status=0
SHEN=$1
mode=$2
dir=$(mktemp -d)
trap 'rm -rf "$dir"' EXIT
if command -v cygpath > /dev/null; then dir=$(cygpath -m "$dir"); fi
if [ $# -ge 4 ]; then
    adapter=$3
    grammar=$4
else
    TREE_SITTER_SOURCE=${TREE_SITTER_SOURCE:-.deps/tree-sitter}
    TREE_SITTER_C_SOURCE=${TREE_SITTER_C_SOURCE:-.deps/tree-sitter-c}
    export TREE_SITTER_SOURCE
    if [ ! -f "$TREE_SITTER_SOURCE/lib/src/lib.c" ] || [ ! -f "$TREE_SITTER_C_SOURCE/src/parser.c" ]; then
        echo 'Run make deps-tree-sitter first, or set TREE_SITTER_SOURCE and TREE_SITTER_C_SOURCE' >&2
        exit 1
    fi
    extension=so
    if [ "${OS:-}" = Windows_NT ]; then extension=dll; fi
    adapter="$dir/shen-tree-sitter.$extension"
    grammar="$dir/tree-sitter-c.$extension"
    sh lib/build-tree-sitter.sh "$adapter"
    ${CC:-cc} -std=c11 ${CFLAGS:--O2 -g} -shared -fPIC -I"$TREE_SITTER_C_SOURCE/src" \
        "$TREE_SITTER_C_SOURCE/src/parser.c" -o "$grammar"
fi
case $mode in
    sources) files="$(ls src/runtime/*.c src/runtime/*.h) $(find include lib tests -name '*.[ch]' \
        ! -name check_roots_fixture.c | xargs grep -l shen_vm | sort)" ;;
    fixture) files=tests/check_roots_fixture.c ;;
    *) echo "usage: sh tools/check-roots.sh SHEN sources|fixture [ADAPTER GRAMMAR]" >&2; exit 2 ;;
esac
list=$(for f in $files; do printf ' "%s"' "$f"; done)
"$SHEN" eval -e "(set treesitter.*adapter-files* [\"$adapter\"])" -m tools/check-roots.shenmod \
    -e "(check-roots.main \"$grammar\" \"$mode\" [$list] \"tools/check-roots-known.txt\")" > "$dir/out" 2>&1 ||
    status=$?
if [ "$mode" = fixture ]; then
    grep -a '^FAIL\|^[0-9]* passed' "$dir/out" | awk '{ print } END { exit !/ 0 failed/ }'
else
    cat "$dir/out"
    exit ${status:-0}
fi
