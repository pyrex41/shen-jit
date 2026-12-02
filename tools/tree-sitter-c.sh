#!/bin/sh
# The Tree-sitter adapter, with the runtime from make deps-tree-sitter built in, and the C grammar, for
# tools/check-roots.sh and tools/change-map-gather.shen: built into DIR unless what is there came from the
# same sources, compiler and flags. Prints the adapter's path, then the grammar's. sh tools/tree-sitter-c.sh
# DIR
set -eu
dir=${1:?usage: sh tools/tree-sitter-c.sh DIR}
root=$(cd "$(dirname "$0")/.." && pwd)
TREE_SITTER_SOURCE=${TREE_SITTER_SOURCE:-$root/.deps/tree-sitter}
TREE_SITTER_C_SOURCE=${TREE_SITTER_C_SOURCE:-$root/.deps/tree-sitter-c}
export TREE_SITTER_SOURCE
if [ ! -f "$TREE_SITTER_SOURCE/lib/src/lib.c" ] || [ ! -f "$TREE_SITTER_C_SOURCE/src/parser.c" ]; then
    echo 'Run make deps-tree-sitter first, or set TREE_SITTER_SOURCE and TREE_SITTER_C_SOURCE' >&2
    exit 1
fi
extension=so
if [ "${OS:-}" = Windows_NT ]; then extension=dll; fi
adapter="$dir/shen-tree-sitter.$extension"
grammar="$dir/tree-sitter-c.$extension"
mkdir -p "$dir"
stamp=$({ echo "${CC:-cc} ${CFLAGS:--O2 -g}"
          cat "$root/lib/tree-sitter.c" "$root/lib/build-tree-sitter.sh" "$root/include/shen.h" \
              "$TREE_SITTER_SOURCE"/lib/src/*.[ch] "$TREE_SITTER_C_SOURCE/src/parser.c"; } | cksum)
if [ ! -f "$adapter" ] || [ ! -f "$grammar" ] || [ "$(cat "$dir/stamp" 2> /dev/null)" != "$stamp" ]; then
    # Built beside them and moved in, so that a run beside this one sees old files or new ones.
    new=$(mktemp -d "$dir/new.XXXXXX")
    trap 'rm -rf "$new"' EXIT
    sh "$root/lib/build-tree-sitter.sh" "$new/adapter" > /dev/null
    ${CC:-cc} -std=c11 ${CFLAGS:--O2 -g} -shared -fPIC -I"$TREE_SITTER_C_SOURCE/src" \
        "$TREE_SITTER_C_SOURCE/src/parser.c" -o "$new/grammar"
    mv "$new/adapter" "$adapter"
    mv "$new/grammar" "$grammar"
    echo "$stamp" > "$dir/stamp"
fi
echo "$adapter"
echo "$grammar"
