#!/bin/sh
# The change map (tools/change-map-gather.shen) over a small repository made here, against
# tests/change-map.expected. The Shen: a module whose clauses, arity, calls and data change, with part of a
# definition moved into new ones beside a call dropped, a struct's printer with a byte that is not
# UTF-8, a struct added, a definition removed that nothing calls, an arity changed with its caller, a
# datatype changed, two types changed, one whose caller changes with it and one whose caller does not, and two
# definitions that come to call error and to write output, which a module the change leaves alone calls; a module it comes to call, with a declare and a datatype of a type its own define names, the
# datatype's side condition calling; a module that stops requiring another and calling it, and calling
# one the change deletes; a file of lib/ without a descriptor that a test's check calls; a definition
# removed that a test's check still calls; a test's global set at top level; a new test file
# that defines a name twice; and the port's KLambda, unchanged and changed. The C: runtime C with a field
# of the VM, also reached through a struct's field, a header's static function, a callback, a primitive's
# arm and the second of two a function has for one primitive, one that only the lowerer names, as data,
# and one removed that Shen still calls; a global and a callback declared in a file the change leaves
# alone, one of which comes to collect, and to call error through C that makes the exception itself,
# through a function the change does touch; and an adapter whose
# bindings go wrong. The lowerer's output, from a stand-in for make generated: functions lowered
# otherwise from the same KLambda, by more or fewer of an instruction and frame slots, in another order,
# or with other constants, and one whose KLambda changed, one added and one gone, the page carrying some
# of each group's functions to draw, their code at each side, a string with a quote among its constants,
# and their KLambda; and the typed code that a stand-in for each side's build, this Shen/JIT, lowers: a
# typed module the change alters, and a typed program among the tests that calls it, lowered otherwise as
# the module's KLambda changed, and a module that does not load at the head; and a typed test file the
# change touches, which a test a Makefile line runs under (optimise +) loads under (tc +). The inventories: a primitive gone from the table, and exports added, gone and with
# another arity. The cases a test adds, run at each side over a library the change fixes, with a stand-in
# for the build and a target that runs the test with an environment and an -e: a list's elements, a case
# in a let, a definition the change adds, an error now raised, as a value and thawed by a check that
# expects [error M], [raised M] or part of M, a value as printed, a value expected as computed, a case
# with no value it expects, one of data alone, left out, a test run from build/ that loads ../lib, and a
# test that nothing runs, run alone, which stops at an earlier check. It maps the working tree, then the same change as a
# commit, and writes the page, whose parts say what changed in sentences: a value a cond gives, a
# caller giving a new argument, a call moved into a new definition, a literal in C, a new definition's
# comment, and the commit message's paragraph that names a part's definitions. Skipped, saying why, without git, on a static build, which cannot load the
# Tree-sitter adapter, or on Windows.
#   sh tests/change-map.sh SHEN
# UPDATE_CHANGE_MAP=1 writes the working tree's report as the expected one, to read before committing.
set -eu
trap 'exit 130' INT
trap 'exit 143' TERM
SHEN=$(cd "$(dirname "$1")" && pwd)/$(basename "$1")
here=$(pwd)
if ! command -v git > /dev/null; then echo 'change-map: skipped (no git)'; exit 0; fi
if [ "${OS:-}" = Windows_NT ]; then echo 'change-map: skipped on Windows'; exit 0; fi
# A line of its own, as eval prints the value of the last expression after it.
if "$SHEN" eval -m ffi \
    -e '(shen-jit.library cm-probe ["libc.so.6" "libSystem.dylib"])' \
    -e '(define-foreign cm-probe.abs cm-probe "abs" (int32) --> int32)' \
    -e '(output "change-map shared: ~A~%" (trap-error (cm-probe.abs -1)
          (/. E (if (= (error-to-string E) "foreign: this static build cannot load libraries")
                    static (simple-error (error-to-string E))))))' 2>&1 | grep -q '^change-map shared: static'; then
    echo 'change-map: skipped (a static build cannot load libraries)'
    exit 0
fi
if [ ! -f "${TREE_SITTER_SOURCE:-.deps/tree-sitter}/lib/src/lib.c" ] ||
   [ ! -f "${TREE_SITTER_C_SOURCE:-.deps/tree-sitter-c}/src/parser.c" ]; then
    echo 'Run make deps-tree-sitter first, or set TREE_SITTER_SOURCE and TREE_SITTER_C_SOURCE' >&2
    exit 1
fi
# The adapters of the libraries the change map reads the repository with, beside SHEN, where it finds them.
bin=$(dirname "$SHEN")
for adapter in shen-fs:lib/build-fs.sh shen-git-native:lib/git/build-native.sh shen-process:lib/build-process.sh; do
    if [ ! -f "$bin/${adapter%%:*}.so" ]; then sh "${adapter#*:}" "$bin/${adapter%%:*}.so"; fi
done
if [ -n "${TREE_SITTER_SOURCE:-}" ]; then TREE_SITTER_SOURCE=$(cd "$TREE_SITTER_SOURCE" && pwd); export TREE_SITTER_SOURCE; fi
if [ -n "${TREE_SITTER_C_SOURCE:-}" ]; then TREE_SITTER_C_SOURCE=$(cd "$TREE_SITTER_C_SOURCE" && pwd); export TREE_SITTER_C_SOURCE; fi
dir=$(mktemp -d)
trap 'rm -rf "$dir"' EXIT
repo="$dir/repo"
mkdir -p "$repo/lib" "$repo/src/lowerer" "$repo/src/port" "$repo/src/runtime" "$repo/tests"
cd "$repo"
git init -q
git() { command git -c user.name=fixture -c user.email=fixture@example.invalid -c commit.gpgsign=false \
    -c core.hooksPath=/dev/null "$@"; }
put() { mkdir -p "$(dirname "$1")"; cat > "$1"; }

# The base.
put lib/shapes.shenmod << 'EOF'
(shen.module (version 1) (name shapes) (sources tc- "shapes.shen"))
EOF
put lib/shapes.shen << 'EOF'
(shen.x.namespace shapes
  (export area perimeter scale remember old-helper)

(define area
  [square S] -> (* S S)
  [rect W H] -> (* W H))

(define perimeter
  [square S] -> (* 4 S))

(define scale
  F S -> (* F S))

(define remember
  K V -> (put K shapes.seen V))

(define guard
  X -> X)

(define say
  X -> X)

(define gauge
  {number --> number}
  X -> X)

(define trim
  X -> (gauge X))

(define measure
  {number --> number}
  X -> X)

(define old-helper
  X -> X)

(define describe
  S -> (do (remember S 1) (cn (str (area S)) (str (perimeter S)))))

(define show-box
  B -> "box")

(define spare
  X -> X)

(define nudge
  X -> X)

(define push
  X -> (nudge X))

(datatype tag
  X : number;
  ___________
  X : tag;)

(defstruct box
  (printer show-box)
  w))
EOF
put lib/back.shenmod << 'EOF'
(shen.module (version 1) (name back) (sources tc- "back.shen"))
EOF
put lib/back.shen << 'EOF'
(shen.x.namespace back
  (export relay)

(define relay
  X -> X))
EOF
put lib/legacy.shenmod << 'EOF'
(shen.module (version 1) (name legacy) (sources tc- "legacy.shen"))
EOF
put lib/legacy.shen << 'EOF'
(shen.x.namespace legacy
  (export keep)

(define keep
  X -> X))
EOF
put lib/front.shenmod << 'EOF'
(shen.module (version 1) (name front) (requires back legacy) (sources tc- "front.shen"))
EOF
put lib/front.shen << 'EOF'
(shen.x.namespace front
  (use back)
  (use legacy)
  (export go stay)

(define go
  X -> (back.relay X))

(define stay
  X -> (legacy.keep X)))
EOF
put lib/user.shenmod << 'EOF'
(shen.module (version 1) (name user) (requires shapes) (sources tc- "user.shen"))
EOF
put lib/user.shen << 'EOF'
(shen.x.namespace user
  (use shapes)
  (use shen-jit)

(define double-area
  X -> (* 2 (shapes.area X)))

(define scaled
  X -> (shapes.scale 2 X))

(define wobbled
  X -> (shen-jit.wobble X))

(define ticked
  X -> (shen-jit.tock X 1))

(define measured
  X -> (shapes.measure X))

(define guarded
  X -> (shapes.guard X))

(define said
  X -> (shapes.say X))

(define aged
  X -> (shen-jit.old-prim X)))
EOF
put lib/thing.shenmod << 'EOF'
(shen.module (version 1) (name thing) (sources tc- "thing.shen"))
EOF
put lib/thing.shen << 'EOF'
(shen.x.namespace thing
  (use shen-jit)
  (externals [define-foreign int32 string])

(shen-jit.library lib ["build/shen-thing.so"])
(define-foreign c-open lib "shen_thing_open" (string) --> int32)
(define-foreign c-count lib "shen_thing_count" (int32 int32) --> int32)

(define count
  A B -> (c-count A B)))
EOF
put lib/thing.c << 'EOF'
#include "shen.h"

static int helper(int x)
{
    return x + 1;
}

int shen_thing_open(const char *name)
{
    return name[0];
}

int shen_thing_count(int a, int b)
{
    return helper(a) + b;
}
EOF
put src/port/shen-jit.kl << 'EOF'
"The port, as KLambda."

(defun shen-jit.tick (X) (cond ((= X 0) 0) (true (shen-jit.tick (- X 1)))))

(defun shen-jit.tock (X Y) (+ X Y))
EOF
put src/port/base.kl << 'EOF'
(defun shen-jit.tack (X) X)
EOF
put src/runtime/vm.h << 'EOF'
typedef struct VM {
    int limit;
    int count;
} VM;

extern int heap_floor;
void limits_reset(void);

static inline int count_of(VM *vm)
{
    return vm->count;
}
EOF
put src/runtime/limits.c << 'EOF'
#include "vm.h"

int heap_floor = 4;

void limits_reset(void)
{
    heap_floor = 4;
}

void limits_tighten(VM *vm)
{
    heap_grow(vm);
}
EOF
put src/runtime/raise.c << 'EOF'
#include "vm.h"

int sj_raise_text_value(VM *vm, const char *text, int value)
{
    return value;
}

int sj_raise_text(VM *vm, const char *text)
{
    return sj_raise_text_value(vm, text, 0);
}
EOF
put src/runtime/heap.c << 'EOF'
#include "vm.h"

void at_exit(void (*f)(void));

void heap_grow(VM *vm)
{
    vm->limit = heap_floor;
    at_exit(limits_reset);
}

int heap_size(VM *vm)
{
    return vm->limit;
}

int vm_collect(VM *vm, int need)
{
    return need > vm->limit;
}

typedef struct { VM *vm; } Collector;

void collect(Collector *c)
{
    c->vm->count = 1;
}
EOF
put src/runtime/ops.h << 'EOF'
enum Prim {
    P_ADD, P_WOBBLE, P_EMIT, P_OLD
};
EOF
put src/lowerer/rules.shen << 'EOF'
(define emits
  X -> [prim shen-jit.emit [X]])
EOF
put src/runtime/prims.c << 'EOF'
#include "vm.h"
#include "ops.h"

typedef struct { const char *name; int arity; void *code; } Primitive;

const Primitive primitive_table[] = {
    {"+", 2, NULL}, {"shen-jit.wobble", 1, NULL}, {"shen-jit.emit", 1, NULL}, {"shen-jit.old-prim", 1, NULL},
};

int arith(int index, int x)
{
    switch (index) {
    case P_ADD:
        return x + 1;
    }
    switch (index) {
    case P_ADD:
        return x + 2;
    }
    return 0;
}

int sj_primitive(VM *vm, int index)
{
    switch (index) {
    case P_ADD:
        return 1;
    case P_WOBBLE:
        return heap_size(vm);
    case P_EMIT:
        return 2;
    case P_OLD:
        return 4;
    }
    return 0;
}
EOF
put lib/plain.shen << 'EOF'
(define plain.double
  X -> (* 2 X))
EOF
put tests/shapes-checks.shen << 'EOF'
(define shapes-check
  X Y -> (= X Y))

(set *checked* 0)

(shapes-check (shapes.area [square 2]) 4)
(shapes-check (plain.double 2) 4)
EOF
# The lowerer's output: a stand-in for make generated, which copies what src/lowerer/made holds, and for
# the host and the kernel it is given.
mkdir -p .deps/shen-jit .deps/kernel/klambda
printf '#!/bin/sh\n' > .deps/shen-jit/shen-jit
chmod +x .deps/shen-jit/shen-jit
echo .deps >> .git/info/exclude
printf 'generated:\n\tmkdir -p build/stage0\n\tcp src/lowerer/made/* build/stage0/\n' > Makefile
# The cases a test adds, run at each side: a build that is this Shen/JIT, and a target that runs the test.
printf '#!/bin/sh\nexec "%s" "$@"\n' "$SHEN" > run-shen
printf 'build/shen-jit:\n\tmkdir -p build\n\tcp run-shen build/shen-jit\n\tchmod +x build/shen-jit\n' >> Makefile
printf 'test-counter: build/shen-jit\n\tSHEN_JIT_GC_STRESS=1 COUNTER=1 build/shen-jit eval -e "(set *counted* 0)" -l tests/counter-checks.shen\n' >> Makefile
printf 'test-up: build/shen-jit\n\tcd build && ../build/shen-jit eval -l ../tests/up-checks.shen\n' >> Makefile
printf 'test-sums: build/shen-jit\n\tbuild/shen-jit eval -e "(optimise +)" -m sums -l tests/sums-checks.shen\n' >> Makefile
put lib/counter.shen << 'EOF'
(define counter.next
  X -> (+ X 2))
EOF
put tests/counter-checks.shen << 'EOF'
(load "lib/counter.shen")

(define counter-check
  Name Expected Got -> (if (= Expected Got) ok (output "FAIL ~A~%" Name)))

(define counter-raises
  Name Expected F -> (counter-compare Name Expected (trap-error (thaw F) (/. E (error-to-string E)))))

(define counter-compare
  _ X X -> ok
  _ [_ X] X -> ok
  Name _ _ -> (output "FAIL ~A~%" Name))

(define counter-shows
  Name Expected F -> (counter-compare Name Expected (make-string "~A" (thaw F))))

(define counter-alike
  Name X Y Z -> (if (and (= X Y) (= Y Z)) ok (output "FAIL ~A~%" Name)))

(counter-check "past five" true (> (counter.next 5) 5))
EOF
put src/lowerer/made/core.sbc << 'EOF'
(defun f (code f 1 3 () ((move 2 1) (return 2)) () ()))
(defun f2 (code f2 1 4 () ((move 2 1) (move 3 2) (return 3)) () ()))
(defun g (code g 1 2 () ((return 1)) () ()))
(defun h (code h 0 4 ("a\"b c" "x\x7f") ((const 2 0) (return 2)) ((code lambda 1 3 () ((move 2 1) (return 2)) ())) ()))
(defun c (code c 0 3 (1) ((const 2 0) (return 2)) () ()))
(defun old (code old 0 1 () ((return 0)) () ()))
EOF
put src/lowerer/made/core.forms << 'EOF'
(defun f (X) X)
(defun f2 (X) X)
(defun g (X) X)
(defun h () (lambda X X))
(defun c () 1)
(defun old () 0)
EOF
put src/lowerer/made/shen-jit.sbc << 'EOF'
(defun shen-jit.tick (code shen-jit.tick 1 2 () ((return 1)) () ()))
EOF
put src/lowerer/made/shen-jit.forms << 'EOF'
(defun shen-jit.tick (X) X)
EOF
# Typed code, which each side's build, here this Shen/JIT, lowers: a typed module, and a typed program among
# the tests, which the base lowers as the head has it.
put lib/sums.shenmod << 'EOF'
(shen.module (version 1) (name sums) (typed) (sources tc+ "sums.shen"))
EOF
put lib/sums.shen << 'EOF'
(define sums.total
  {number --> number --> number}
  X Y -> (+ X Y))

(define sums.twice
  {number --> number}
  X -> (* 2 X))
EOF
put tests/typed/doubled.shenmod << 'EOF'
(shen.module (version 1) (name typed/doubled) (requires sums) (sources tc+ "doubled.shen"))
EOF
put tests/typed/doubled.shen << 'EOF'
(define doubled
  {number --> number}
  X -> (sums.twice (sums.total X 1)))
EOF
put tests/sums-checks.shen << 'EOF'
(tc +)
(load "tests/sums-typed.shen")
(tc -)
(output "~A~%" (sums-typed.plus-one 1))
EOF
put tests/sums-typed.shen << 'EOF'
(define sums-typed.plus-one
  {number --> number}
  X -> (sums.total X 1))
EOF
git add -A
git commit -q -m base

# The change.
put tests/sums-typed.shen << 'EOF'
(define sums-typed.plus-one
  {number --> number}
  X -> (sums.total X 1))

(define sums-typed.plus-two
  {number --> number}
  X -> (sums.total X 2))
EOF
put lib/sums.shen << 'EOF'
(define sums.total
  {number --> number --> number}
  X Y -> (+ X (+ Y 1)))

(define sums.twice
  {number --> number}
  X -> (* 2 X))
EOF
put lib/shapes.shenmod << 'EOF'
(shen.module (version 1) (name shapes) (requires colors) (sources tc- "shapes.shen"))
EOF
put lib/shapes.shen << 'EOF'
(shen.x.namespace shapes
  (use colors)
  (use shen-jit)
  (export area perimeter scale remember recall)

(define area
  [square S] -> (* S S)
  [rect W H] -> (* W (+ H 0))
  [circle R] -> (* 3 (* R R)))

(define perimeter
  [square S] -> (twice (* 2 S)))

(define twice
  X -> (colors.paint (shen-jit.tack (* 2 X))))

(define scale
  F S Z -> (* F (* S Z)))

(define remember
  K V -> (put K shapes.seen V))

(define recall
  K -> (get K shapes.seen))

(define guard
  X -> (if (number? X) X (error "not a number: ~A" X)))

(define say
  X -> (output "~A~%" X))

(define gauge
  {string --> string}
  X -> X)

(define trim
  X -> (gauge (str X)))

(define measure
  {string --> string}
  X -> X)

(define describe
  S -> (measures S))

\\ What a shape measures: its area, then its perimeter.
(define measures
  S -> (cn (sized S) (str (perimeter S))))

(define sized
  S -> (str (area S)))

(define show-box
  B -> "boxc#255;c#237;c#160;c#128;c#13;é")

(define nudge
  X Y -> (+ X Y))

(define push
  X -> (nudge X 1))

(datatype tag
  X : string;
  ___________
  X : tag;)

(defstruct box
  (printer show-box)
  w)

(defstruct dot
  x))
EOF
put lib/plain.shen << 'EOF'
(define plain.double
  X -> (+ X X))
EOF
put lib/front.shenmod << 'EOF'
(shen.module (version 1) (name front) (sources tc- "front.shen"))
EOF
put lib/front.shen << 'EOF'
(shen.x.namespace front
  (export go stay)

(define go
  X -> X)

(define stay
  X -> X))
EOF
rm lib/legacy.shenmod lib/legacy.shen
put lib/colors.shenmod << 'EOF'
(shen.module (version 1) (name colors) (sources tc- "colors.shen"))
EOF
put lib/colors.shen << 'EOF'
(shen.x.namespace colors
  (export paint)

(define hue
  X -> X)

(declare paint [hue --> hue])

(define bright?
  X -> (> X 1))

(datatype shade
  if (bright? X)
  X : hue;
  ____________
  X : shade;)

(define paint
  {hue --> hue}
  X -> X))
EOF
put lib/thing.shen << 'EOF'
(shen.x.namespace thing
  (use shen-jit)
  (externals [define-foreign int32 string])

(shen-jit.library lib ["build/shen-thing.so"])
(define-foreign c-open lib "shen_thing_opened" (string) --> int32)
(define-foreign c-count lib "shen_thing_count" (int32) --> int32)

(define count
  A B -> (c-count A B)))
EOF
put lib/thing.c << 'EOF'
#include "shen.h"

static int helper(int x)
{
    return x + 2;
}

int shen_thing_open(const char *name)
{
    return name[0];
}

int shen_thing_count(int a, int b)
{
    return helper(a) + b;
}
EOF
put src/lowerer/made/core.sbc << 'EOF'
(defun f (code f 1 2 () ((return 1)) () ()))
(defun f2 (code f2 1 3 () ((move 2 1) (return 2)) () ()))
(defun g (code g 1 2 () ((return 1)) () ()))
(defun h (code h 0 4 ("a\"b c" "x\x7f") ((const 2 0) (return 2)) ((code lambda 1 3 () ((return 1) (move 2 1)) ())) ()))
(defun c (code c 0 3 (2) ((const 2 0) (return 2)) () ()))
(defun k (code k 1 3 () ((move 2 1) (return 2)) () ()))
EOF
put src/lowerer/made/core.forms << 'EOF'
(defun f (X) X)
(defun f2 (X) X)
(defun g (X) X)
(defun h () (lambda X X))
(defun c () 1)
(defun k (X) X)
EOF
put src/lowerer/made/shen-jit.sbc << 'EOF'
(defun shen-jit.tick (code shen-jit.tick 1 3 () ((move 2 1) (return 2)) () ()))
EOF
put src/lowerer/made/shen-jit.forms << 'EOF'
(defun shen-jit.tick (X) (+ X 0))
EOF
put src/port/shen-jit.kl << 'EOF'
"The port, as KLambda."

(defun shen-jit.tick (X) (cond ((= X 0) 1) (true (shen-jit.tick (- X 1)))))

(defun shen-jit.tock (X Y Z) (+ X (+ Y Z)))
EOF
put src/runtime/heap.c << 'EOF'
#include "vm.h"

void at_exit(void (*f)(void));

static void on_grow(void)
{
}

void heap_grow(VM *vm)
{
    vm->limit = count_of(vm) * 2 + heap_floor;
    if (vm->limit > 4096)
        sj_raise_text(vm, "heap full");
    vm_collect(vm, 1);
    vm->count = 0;
    at_exit(limits_reset);
    at_exit(on_grow);
}

int heap_size(VM *vm)
{
    return vm->limit;
}

int vm_collect(VM *vm, int need)
{
    return need > vm->limit;
}

typedef struct { VM *vm; } Collector;

void collect(Collector *c)
{
    c->vm->limit = c->vm->count;
}
EOF
put src/runtime/prims.c << 'EOF'
#include "vm.h"
#include "ops.h"

typedef struct { const char *name; int arity; void *code; } Primitive;

const Primitive primitive_table[] = {
    {"+", 2, NULL}, {"shen-jit.wobble", 1, NULL}, {"shen-jit.emit", 1, NULL},
};

int arith(int index, int x)
{
    switch (index) {
    case P_ADD:
        return x + 1;
    }
    switch (index) {
    case P_ADD:
        return x + 3;
    }
    return 0;
}

int sj_primitive(VM *vm, int index)
{
    switch (index) {
    case P_ADD:
        return 1;
    case P_WOBBLE:
        return heap_size(vm) + 1;
    case P_EMIT:
        return 3;
    }
    return 0;
}
EOF
put src/runtime/ops.h << 'EOF'
enum Prim {
    P_ADD, P_WOBBLE, P_EMIT
};
EOF
put tests/shapes-checks.shen << 'EOF'
(define shapes-check
  X Y -> (= X Y))

(define checked
  -> (value *checked*))

(set *checked* 0)

(shapes-check (shapes.area [square 2]) 4)
(shapes-check (plain.double 2) 4)
(shapes-check (shapes.old-helper 1) 1)
(shapes-check (shapes.recall square) [])
EOF
put tests/again.shen << 'EOF'
(define again
  X -> X)

(define again
  X -> [X])
EOF
put lib/counter.shen << 'EOF'
(define counter.next
  X -> (error "no step below zero") where (< X 0)
  X -> (+ X 1))

(define counter.reset
  _ -> 0)
EOF
put tests/counter-checks.shen << 'EOF'
(load "lib/counter.shen")

(define counter-check
  Name Expected Got -> (if (= Expected Got) ok (output "FAIL ~A~%" Name)))

(define counter-raises
  Name Expected F -> (counter-compare Name Expected (trap-error (thaw F) (/. E (error-to-string E)))))

(define counter-compare
  _ X X -> ok
  _ [_ X] X -> ok
  Name _ _ -> (output "FAIL ~A~%" Name))

(define counter-shows
  Name Expected F -> (counter-compare Name Expected (make-string "~A" (thaw F))))

(define counter-alike
  Name X Y Z -> (if (and (= X Y) (= Y Z)) ok (output "FAIL ~A~%" Name)))

(counter-check "past five" true (> (counter.next 5) 5))
(counter-check "steps" [1 2 3] [(counter.next 0) (counter.next 1) (counter.next 2)])
(let Start 10
  (counter-check "from ten" 11 (counter.next Start)))
(counter-check "reset" 0 (counter.reset 5))
(counter-check "below zero" "no step below zero" (trap-error (counter.next -1) (/. E (error-to-string E))))
(counter-alike "alike" (counter.next 4) (counter.next 4) (counter.next 4))
(counter-check "as computed" (counter.next 6) (+ 6 1))
(counter-raises "an error" [error "no step below zero"] (freeze (counter.next -1)))
(counter-raises "an error's text" "no step below zero" (freeze (counter.next -2)))
(counter-raises "a wrapped error" [raised "no step below zero"] (freeze (counter.next -3)))
(counter-shows "as printed" "5" (freeze (counter.next 4)))
(counter-check "all data" 1 1)
EOF
put tests/up-checks.shen << 'EOF'
(load "../lib/counter.shen")

(define up-check
  Name Expected Got -> (if (= Expected Got) ok (output "FAIL ~A~%" Name)))

(up-check "from build" 1 (counter.next 0))
EOF

status=0
# The first new case's values, each fixed, as the base gave them and the head does.
counted='"outcomes":[{"file":"tests/counter-checks.shen","base":"","head":"","cases":[{"line":21,"label":"steps","rows":[{"code":"(counter.next 0)","expected":"1","before":{"kind":"value","text":"2","meets":false},"after":{"kind":"value","text":"1","meets":true},"status":"fixed"},'
check() { # WHAT FILE: the report but its first line against the expected one's
    if ! tail -n +2 "$2" | diff -u "$here/tests/change-map.expected" - > "$dir/diff"; then
        echo "change-map: FAIL $1 differs from tests/change-map.expected:"
        cat "$dir/diff"
        status=1
    fi
}
"$SHEN" script "$here/tools/change-map-gather.shenmod" "$SHEN" HEAD > "$dir/tree.out" 2> "$dir/tree.err" || { cat "$dir/tree.err"; exit 1; }
if [ -n "${UPDATE_CHANGE_MAP:-}" ]; then tail -n +2 "$dir/tree.out" > "$here/tests/change-map.expected"; fi
check 'the working tree' "$dir/tree.out"
"$SHEN" script "$here/tools/change-map-gather.shenmod" "$SHEN" --html "$dir/page.html" HEAD > /dev/null 2>> "$dir/tree.err" ||
    { echo 'change-map: FAIL writing the page:'; cat "$dir/tree.err"; exit 1; }
for field in '"binds":[' '"unbound":{' '"bindings":[' '"field vm->count"' '"still":[' '"what":"cond clauses"' \
    '"named":[{' '"used":true' '"moved":[{' '"local":"on_grow","area":"src/runtime/heap.c"}' \
    '"changing":["' '"effects":[{"effect":"collect"' '"kinds":[{"kind":"interface","text":"arity of scale 2 -> 3;' \
    '"lowered":{"functions":12,"lowered":7,' '"deltas":[["move",-2],["slots",-2]],"specimens":[{"name":"f","corpus":"kernel",' \
    '"of":"the kernel, the port, the programs lowered as tests, and the typed code of the libraries, of the typed programs among the tests and of the tests this change touches"' \
    '"corpus":"typed tests"' \
    '{"name":"doubled","corpus":"typed programs",' '"source":["shen-jit.tick","sums.total"]' \
    '"unloaded":["did not load at the head, so left out at both sides: colors (undefined function colors.bright?)"]' \
    '"before":"(defun f (code f 1 3 () ((move 2 1) (return 2)) () ()))","after":"(defun f (code f 1 2 () ((return 1)) () ()))","form":"(defun f (X) X)"}' \
    '"before":"(defun h (code h 0 4 (\"a\\\"b c\" \"x\\x7f\")' \
    '"reshaped":["`describe` moves 2 of its calls into `measures` (new).' '`stay` does the same as before, its variables renamed.' \
    '"`push` now gives `nudge` one more argument."' '"When `X` is `0`, `tick` now gives `1` where it gave `0`."' \
    '"When `(number? X)`, `guard` now gives `X`; otherwise it raises an error."' \
    '"`double` now calls `+` where it called `*` and no longer has `2`."' '"`arith` now has `3` where it had `2`."' \
    '"`c-count` now gives `shen_thing_count` 1 argument, not 2, where it takes 2."' \
    '"comments":[{"name":"measures","status":"added","text":"What a shape measures: its area, then its perimeter."}]' \
    '"inventories":[{"kind":"primitives","file":"src/runtime/prims.c","before":4,"after":3,"cells":[{"name":"+","status":"same","detail":"2"},' \
    '{"name":"shen-jit.old-prim","status":"removed","before":"1","after":""}' '{"name":"paint","status":"added","before":"","after":"hue --> hue"}' \
    '{"name":"scale","status":"changed","before":"2 arguments","after":"3 arguments"},{"name":"remember","status":"same","detail":"2 arguments"},{"name":"recall","status":"added","before":"","after":"1 argument"},{"name":"old-helper","status":"removed"' \
    "$counted" '{"code":"(counter.next Start)","expected":"11","before":{"kind":"value","text":"12","meets":false},"after":{"kind":"value","text":"11","meets":true},"status":"fixed"}' \
    '{"code":"(counter.reset 5)","expected":"0","before":{"kind":"raises","text":"fn: counter.reset is undefined","meets":false},"after":{"kind":"value","text":"0","meets":true},"status":"fixed"}' \
    '"expected":"\"no step below zero\"","before":{"kind":"value","text":"1","meets":false},"after":{"kind":"value","text":"\"no step below zero\"","meets":true},"status":"fixed"}' \
    '{"code":"(freeze (counter.next -1))","expected":"[error \"no step below zero\"]","before":{"kind":"value","text":"1","meets":false},"after":{"kind":"raises","text":"no step below zero","meets":true},"status":"fixed"}' \
    '{"code":"(freeze (counter.next -2))","expected":"\"no step below zero\"","before":{"kind":"value","text":"0","meets":false},"after":{"kind":"raises","text":"no step below zero","meets":true},"status":"fixed"}' \
    '{"code":"(freeze (counter.next -3))","expected":"[raised \"no step below zero\"]","before":{"kind":"value","text":"-1","meets":false},"after":{"kind":"raises","text":"no step below zero","meets":true},"status":"fixed"}' \
    '{"code":"(freeze (counter.next 4))","expected":"\"5\"","before":{"kind":"value","text":"6","meets":false},"after":{"kind":"value","text":"5","meets":true},"status":"fixed"}' \
    '{"line":26,"label":"alike","rows":[{"code":"(counter.next 4)","expected":"","before":{"kind":"value","text":"6"},"after":{"kind":"value","text":"5"},"status":"changed"}' \
    '{"line":27,"label":"as computed","rows":[{"code":"(+ 6 1)","expected":"7","before":{"kind":"value","text":"7","meets":true},"after":{"kind":"value","text":"7","meets":true},"status":"holds"}' \
    '{"file":"tests/shapes-checks.shen","base":"run alone, as no line of the Makefile or a test script loads it after eval: shen-jit: uncaught error: fn: shapes.area is undefined",' \
    '{"file":"tests/up-checks.shen","base":"","head":"","cases":[{"line":6,"label":"from build","rows":[{"code":"(counter.next 0)","expected":"1","before":{"kind":"value","text":"2","meets":false},"after":{"kind":"value","text":"1","meets":true},"status":"fixed"}'; do
    if ! grep -qF "$field" "$dir/page.html"; then echo "change-map: FAIL the page has no $field"; status=1; fi
done
if grep -qF '"label":"all data"' "$dir/page.html"; then echo 'change-map: FAIL the page draws a case of data alone'; status=1; fi
# The byte 255, a surrogate's three bytes and a carriage return, then an é.
if LC_ALL=C grep -q "$(printf '\377')" "$dir/page.html" || LC_ALL=C grep -q "$(printf '\355\240')" "$dir/page.html" ||
   ! grep -qF 'box\ufffd\ufffd\ufffd\ufffd\u000dé' "$dir/page.html"; then
    echo "change-map: FAIL the page's JSON is not UTF-8, or lost a byte it cannot hold, the carriage return or the é"; status=1
fi
git add -A
git commit -q -m change -m 'describe now gives what measures gives, which sized and perimeter make.' \
    -m 'The rest is what the map should find.'
"$SHEN" script "$here/tools/change-map-gather.shenmod" "$SHEN" HEAD~1 HEAD > "$dir/commit.out" 2> "$dir/commit.err" || { cat "$dir/commit.err"; exit 1; }
check 'a commit' "$dir/commit.out"
"$SHEN" script "$here/tools/change-map-gather.shenmod" "$SHEN" --html "$dir/commit.html" HEAD~1 HEAD > /dev/null 2>> "$dir/commit.err" ||
    { echo 'change-map: FAIL writing the commit'"'"'s page:'; cat "$dir/commit.err"; exit 1; }
# The commit message's paragraphs: one with the part whose definitions it names, the other with none.
for field in '"said":["describe now gives what measures gives, which sized and perimeter make."]' \
    '"message":{"subject":"change","paragraphs":["The rest is what the map should find."]}' "$counted"; do
    if ! grep -qF "$field" "$dir/commit.html"; then echo "change-map: FAIL the commit's page has no $field"; status=1; fi
done
# The history server (tools/change-history.shen) over the same repository, asked through Python 3: the
# list has both commits and the tag of the first, past a tag that does not read, the commit's map is
# made, with the same outcomes, its log has the steps the waiting page shows, a reversed range is
# refused, and the list then marks the map made.
if command -v python3 > /dev/null; then
    fetch() { # PATH FILE: the body into FILE, and the status printed
        python3 -I -c 'import sys, urllib.error, urllib.request
try:
    r = urllib.request.urlopen(sys.argv[1], timeout=60); code, body = r.status, r.read()
except urllib.error.HTTPError as e:
    code, body = e.code, e.read()
open(sys.argv[2], "wb").write(body)
print(code)' "http://127.0.0.1:$port$1" "$2"
    }
    git tag -a -m first first-tag HEAD~1
    printf 'object\n' | git hash-object -t tag -w --stdin --literally > .git/refs/tags/broken
    "$SHEN" script "$here/tools/change-history.shenmod" "$SHEN" > /dev/null 2> "$dir/server.err" &
    server=$!
    trap 'kill $server 2> /dev/null || true; rm -rf "$dir"' EXIT
    port=
    for i in $(seq 1 100); do
        port=$(sed -n 's|^change-history: serving http://127.0.0.1:\([0-9]*\)/$|\1|p' "$dir/server.err")
        if [ -n "$port" ] || ! kill -0 $server 2> /dev/null; then break; fi
        sleep 0.2
    done
    if [ -z "$port" ]; then echo 'change-map: FAIL the history server did not start:'; cat "$dir/server.err"; exit 1; fi
    first=$(git rev-parse HEAD~1)
    second=$(git rev-parse HEAD)
    code=$(fetch / "$dir/list.html") || code=none
    if [ "$code" != 200 ] || ! grep -qF ">change</a>" "$dir/list.html" ||
       ! grep -qF 'base <span class="dim">(the first commit)</span>' "$dir/list.html" ||
       ! grep -qF '<tr class="tag"><td colspan="6">first-tag</td></tr>' "$dir/list.html"; then
        echo "change-map: FAIL the history server's list ($code) lacks a commit"; status=1
    fi
    for i in $(seq 1 600); do
        code=$(fetch "/map?from=$first&to=$second" "$dir/served.html") || code=none
        if [ "$code" != 200 ] || ! grep -qF 'http-equiv="refresh"' "$dir/served.html"; then break; fi
        sleep 0.2
    done
    if [ "$code" != 200 ] || ! grep -qF "$counted" "$dir/served.html"; then
        echo "change-map: FAIL the history server's map ($code) has no outcomes:"; head -c 2000 "$dir/served.html"; echo; status=1
    fi
    for said in 'building the base and the head' 'running the cases tests/counter-checks.shen adds, at the head' \
        'the analysis, tools/change-map.shen'; do
        if ! cat build/change-history/"$first-$second"-*.log | grep -qE "^change-map: [0-9]+ s, $said\$"; then
            echo "change-map: FAIL the map's log, which the waiting page shows, lacks the step $said"; status=1
        fi
    done
    code=$(fetch "/map?from=$second&to=$first" "$dir/reversed.html") || code=none
    if [ "$code" != 400 ]; then echo "change-map: FAIL the history server gave $code for a reversed range"; status=1; fi
    fetch / "$dir/list.html" > /dev/null || true
    if ! grep -qF '<td class="made">made</td>' "$dir/list.html"; then
        echo "change-map: FAIL the history server's list does not mark the map made"; status=1
    fi
    kill $server 2> /dev/null || true
    wait $server 2> /dev/null || true
else
    echo 'change-map: the history server skipped (no python3)'
fi
if [ -s "$dir/tree.err" ] || [ -s "$dir/commit.err" ]; then
    echo 'change-map: FAIL it wrote to standard error:'
    cat "$dir/tree.err" "$dir/commit.err"
    status=1
fi
if [ $status -eq 0 ]; then echo 'change-map: fixture passed'; fi
exit $status
