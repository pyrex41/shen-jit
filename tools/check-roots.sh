#!/bin/sh
# Values held across a collection, checked over C syntax (tools/check-roots.py).
#   sh tools/check-roots.sh SHEN runtime   src/runtime against tools/check-roots-known.txt (make check-roots)
#   sh tools/check-roots.sh SHEN fixture [ADAPTER GRAMMAR]   tests/check_roots_fixture.c (test-tree-sitter)
# It builds the Tree-sitter adapter and C grammar from make deps-tree-sitter's sources, unless given them.
set -eu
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
    runtime) files=$(ls src/runtime/*.c src/runtime/*.h) ;;
    fixture) files=tests/check_roots_fixture.c ;;
    *) echo "usage: sh tools/check-roots.sh SHEN runtime|fixture [ADAPTER GRAMMAR]" >&2; exit 2 ;;
esac
list=$(for f in $files; do printf ' "%s"' "$f"; done)
if ! "$SHEN" eval -e "(set treesitter.*adapter-files* [\"$adapter\"])" -m tools/c-nodes.shenmod \
        -e "(c-nodes.dump \"$grammar\" \"$dir/nodes.tsv\" [$list])" > "$dir/dump.out" 2>&1; then
    cat "$dir/dump.out" >&2
    exit 1
fi
python=python3
if ! command -v "$python" > /dev/null; then python=python; fi
if [ "$mode" = fixture ]; then
    "$python" tools/check-roots.py "$dir/nodes.tsv" --fixture | grep -a '^FAIL\|^[0-9]* passed' |
        awk '{ print } END { exit !/ 0 failed/ }'
else
    "$python" tools/check-roots.py "$dir/nodes.tsv" --known tools/check-roots-known.txt
fi
