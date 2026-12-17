# How Shen/JIT works

Shen/JIT implements Shen in C, with its own runtime. KLambda is lowered to a register bytecode by a
lowerer written in Shen, every function is compiled to native code by a whole-function baseline JIT built on
SLJIT, memory is managed by a copying collector, and the system starts from a heap image.

Small and simple come first, and it must still perform well. A mechanism that makes it noticeably
larger or harder to follow needs clear evidence that it is worth the cost.

| Area | Decision |
| --- | --- |
| Execution format | Register bytecode, with resolved lexical slots and explicit control flow |
| Execution engine | A baseline JIT that compiles each function at its first call. There is no interpreter |
| Frontend | A lowerer written in Shen, run by another Shen at stage 0 and as guest code afterwards |
| Boot artifact | A heap image written at build time, holding no native code |
| Collector | A Cheney copying collector with inline bump allocation into one reused area, and no write barriers |
| Native emitters | Handwritten C. Only what dominates execution is inline; the rest calls C helpers |
| Runtime organisation | One contiguous guest stack per isolate, and a handler stack |

[bytecode.md](bytecode.md) defines the instructions and the lowering rules, and [semantics.md](semantics.md)
the behaviour the system implements.

## Build stages and startup

Loading Shen source does more than install definitions: it sets globals, registers packages, installs macros
and types, and records arities and lambda forms. Shen/JIT avoids recording those effects by running them in
itself and saving the result.

**Stage 0,** under a host, lowers the kernel's KLambda, leaving out what the port overrides, then the port
(`build/port/shen-jit.kl`) and the lowerer itself. `tokl.shen` compiles the lowerer, its files
joined into one, and the port's Shen sources to KLambda first. The build appends the compiled
`struct.shen`, `module.shen` and the [composed overrides](building.md#updating-composed-overrides)
to `src/port/shen-jit.kl` to form the port. The output is
files of definitions as text, in `build/stage0`, so no state of the host reaches the target. Release tarballs carry this
output, so they build with a C compiler alone, and `generated.sha256` holds its hashes.

`tools/ci-deps.sh` pins a kernel release and checks its archive's hash. Stage 0 uses the release's
precompiled KLambda directly. The same archive supplies sources and tests for every CI platform.

The host is the earlier release of Shen/JIT that `tools/ci-deps.sh` names, or Shen/Scheme, which makes the same files byte for byte. A host that is
Shen/JIT has its own lowerer sealed in its image, so the tools load the one being built under other names: `build/tools/lower.shen`, which the Makefile makes
from those joined files with the namespace `shen-jit.lower` changed to `stage0.lower`. `tokl.shen` starts the compiler's variable numbering from zero in each definition, so that it does not depend on the host.

The lowerer checker reads `lib/native.shen` through a copy of the pinned namespace extension under
`stage0.namespaces`, so an older host's namespace implementation does not constrain that library's source.
`tokl.shen` and stage 0 load the same copy before reading, as the lowerer and parts of the port use namespaces.

**Stage 1,** under the runtime alone:

1. Install every definition from stage 0. No guest code runs in this step.
2. Set the host's globals: `*os*`, `*language*`, `*release*` and so on.
3. Call `shen.initialise`, which sets the kernel's globals, then the selected extensions' initialisers, then the port's `shen-jit.initialise`.
4. Write the image, in which file streams are recorded as closed.

The build appends the image to the runtime to make `build/shen-jit`, a single file. The standard library
stays out: `make stlib` loads the kernel's precompiled `stlib.kl` into a running image and writes a binary with
`shen-jit.save-executable`.

For `make release`, the linker also produces a smaller runtime for closed programs. It keeps
the primitive numbering and omits the bootstrap, image writer and closed builder. After stripping
both runtimes, `tools/pack-runtime.c` encodes the smaller one as literal bytes and ranges copied
from the builder, then checks that decoding reproduces every byte. The delta and its footer go
between the native builder and its image. The footer holds the two native sizes, delta length,
checksum of the smaller runtime and `SJRT-END`.

Only saving a closed program reconstructs the smaller runtime. The writer skips all appended
images, checks the footer and copy ranges, then verifies the checksum before writing the result.
A saved builder such as `shen-jit-stlib` keeps the delta. A regular application copies only the
full native runtime. Without a footer the writer uses the full runtime for all three cases.

**Startup** reads the image from the end of the executable's file: the program space's symbols and objects, then the heap
(see "Collection"). It relocates their pointers and applies these rules:

- **Procedures:** a closure's native entry is a cache, set on load to the compile-on-first-call stub. A foreign
  function's is set to its stub, and its address is cleared, so it is found again at its first call.
- **Code objects** load with no native code: no emitted code is saved.
- **Root cells and global slots** are referred to from the heap by index or number, so nothing in the heap needs
  rebinding. Only emitted code holds their addresses or offsets.
- **Streams:** the standard stream objects are kept and rebound to the process's handles, so every reference stays
  good. File streams load closed.
- **Pointers from C** load with address 0, which is dead.

An image is tied to the exact build that wrote it, by an identifier and a checksum of the primitive names.

A root array is stored as the ranges of its slots that are in use, and the loader clears the others. An image
of a program, one with an entry point, is marked in its trailer, so that the executable that ends with it starts
from it and no other.

**A closed program's image** (`closed.c`, [Closed builds](modules.md#closed-builds)) holds what its entry point can
reach, found after the collection that any image starts with:

- **Nodes** are function cells, arities, constant slots, global slots and objects. Marking goes from the entry point
  and `--keep`'s functions through what each holds, and, for a code object, what its bytecode names: the cells it
  calls, and what its primitives look up.
- **Reading a code object** is a forward analysis of its slots, joined at labels and repeated until nothing changes:
  each holds a value that the code names, a parameter, a procedure, the property table, or anything. So a name is
  known where a primitive that looks it up is given it, also through branches, handlers and what a closure captures.
- **Parameters** are followed through calls. What a function does with each, as a name it calls or reads, or as a list
  whose head is one, is recorded, and done at each call to what the caller passes, which may be the caller's own
  parameter. That holds for
  a function that is only called by its name: one that is ever a value, or called from C, may be given anything. As
  callers and callees are read in any order, all code is read again until nothing more is found, each time knowing
  no less of what is kept and no more of what a slot holds.
- **A computed name** refuses the program, unless `--dispatch` declares what it can be, for the function the code is
  in, one it is nested in or one inlined there, which the bytecode marks. A name that came in a message is computed:
  `shen-jit.call-target` calls it, and is taken to be given only what `shen-jit.target` was, where it was sent.
- **The property table** can go only to `get`, `put` and `unput`, and the image's has the properties that those name.
- **Compiling** is the builder's, as it is among isolates, and nothing in a closed program is the builder:
  `shen-jit.*isolate*`, which `(shen-jit.builder?)` reads, is true, also as its code is read, so that what it does
  only there is not followed.
- **Replacements:** the kernel's printing of vectors and its error for a partial function need an evaluator, and have
  others in their place (`shen-jit.*closed*`), by identity, so that a program's own definitions of those names are
  left alone.

The image packs symbols, objects, function cells and constants. Each symbol keeps a distinct cell, even
when unbound. Each code object's constants stay together, so only their base moves. The writer renumbers
call targets and inline marks in the packed bytecode. Calls in unreachable branches still need valid slots
when the JIT compiles them. They can share cleared slots. Global numbers stay unchanged. Inline bodies are
left out because only the lowerer and guards of open calls read them, and a guard can fall back to a call.

## The lowerer and code objects

The lowerer does normalisation, tail positions, closure conversion, slot and call-window assignment, and
emission, and works on plain Shen lists. At runtime `eval-kl` is ordinary guest code: it runs the lowerer, calls the
`install` primitive, which publishes the definition only once it is built, and then runs the result. So the
executable has no KLambda reader or lowerer in C, and the installer and the JIT translate instructions
mechanically.

A code object describes a frame and refers to bytecode, constants and compiled code. Closures and active
frames hold their code independently of named bindings, so replacing a binding leaves old closures and
running frames intact.

When reinstalling a definition, the loader compares it with the current binding after checking and
packing the instructions. It packs into the unused tail of the instruction buffer. Reuse requires
the same name, arity, frame size, packed bytes and constants by identity. It excludes nested code,
captures, inline marks and inline guards. The only guest call allowed is a named tail call to the
same function at its own arity. Such a loop also requires the same inline body and no explicit use
of slot 1, since an old closure could otherwise observe the change of procedure on the next iteration.

On a match the loader returns the temporary constant slots to the free list and shares the installed
range, bytecode and any compiled entry. A leaf with a different inline body gets a new code object
so identity tests still see the new body. The loader always makes a fresh closure. When both closures
point to the same code object, self jumps and inline guards stay valid. The next change of code still
patches those sites, including the jumps in old closures.

### Prolog clauses

The unifier keeps the first variable it binds as the tail of its trail, so a single binding needs
no pair. The lowerer reserves consecutive clause variables together and releases them together if
the body returns `false`. Shape tests and equality with a literal atom read only the outer value of
a dereferenced term, and leave what is below it as it is.

### Optional THORN prover

The separate prover saves a copy of THORN's database compiler with hooks
at rule expansion and when Shen lowers a predicate to KLambda. The default specializes depth cuts, hypothesis scans
and groups of rules with matching heads. A query-local flag enables the
shortcuts that depend on validated predicate bindings, rule shapes and
search settings. Only a positive cache capacity installs failure lookup
wrappers. Explicit zero capacity selects the original compiler. The hooks preserve rule order and
charge the original logical inferences for work they skip. Unrecognised
forms retain their ordinary expansion. A second database uses the original
compiler and disables reuse.

The search compiler in `tools/thorn-memo.shen` examines the signed
clauses as the kernel groups them. If every body is empty and rewriting
is off, the general predicate compiler shares the prefix and leaves the
clause tail alone. There are no child calls to prune. The standalone
builder in `tools/thorn-program.shen` handles query extraction, dispatch
in closed programs and saving the executable. Both are loaded once when
building the optional prover.

The Prolog expansion normally gives a single rule whose arguments are
distinct variables. When it has the generated lock binding, no protected
forms and no free variables, the private compiler renames parameters
and nested binders in one traversal. It generates names in kernel order.
A lambda extends the environment for its body. A let evaluates its value
in the outer environment before the new binding takes effect. Other
definitions go through the kernel's ordinary lowering.

The general compiler shares the initial timeout, depth, complexity,
hypothesis and loop clauses across predicates. It builds their fallback
from the kernel's clause constructors. It also shares proof matching
for Horn facts with the same generated binding sequence. Sharing after
lowering preserves the order in which Shen allocates generated names.

With at most 16 validated predicates the top-level goal can call one
directly at each depth. Larger databases keep the computed call so the
JIT need not compile a long chain of tests on first use. The query checks
each predicate's definition, arity and curried form. A change to any of
them sends the goal through the original computed call. Closed executables
discard cached lambda forms. When computed dispatch first asks `fn` to
recreate a missing form, it records that form for subsequent checks.
A form supplied by a theorem constructor never becomes the reference.

A query can also name a predicate absent from the database. THORN
tries that name only against hypotheses. It never becomes a dispatch
target. A name recorded before a tautology was discarded still counts
as a database predicate and needs a validated definition.

For eligible queries one pass tries same-sign hypotheses in
order and remembers the first opposite-sign loop. Only after exhausting
the hypotheses can that loop cut the search. The pass charges pending
hypothesis inferences before calling a continuation and defers loop
inferences until the loop test would run. A continuation that locks
the quiet display clause falls back to the ordinary loop test after
that clause unlocks. Horn rules share the depth test that precedes
construction of a continuation for an already exhausted branch.

When a rule head matches a literal, both a direct match and binding a
free argument lead to the same frozen continuation. A structured head
instead passes its matched parts to a lambda. Inside either continuation
the compiler checks the proof allocation and the first child’s depth
before skipping the branch. Consecutive rules with the same literal
can share the check. An argument mismatch, an aliased proof variable
or too little space for the skipped allocations keeps the ordinary path.

Each predicate checks the rewrite depth before building the list of
subterms. A shared function checks the index and passes the same list
to THORN when the index cannot rule out a match.

The rewrite shortcut needs a complete index of the outer constructors
on both sides of every equation. Each top-level equation fact contributes
two entries. If the database contains any further equality occurrences,
rules can derive equations the index cannot predict. Those searches still
use the depth and hypothesis checks, but ordinary THORN handles rewriting
within the depth limit. The shortcut also needs room for four proof
variables, the other side of the equation and the equality timeout
variable. When fewer than six slots remain it runs the original clauses.

With failure caching enabled explicitly, the prover can store a failure
for an eligible pure predicate in a query-local dictionary. The search
must exhaust its alternatives with the lock open and without calling the
continuation. Both the initial Horn checks and the child depth cut
need a temporary variable. When no slot remains, the original clauses
report exhaustion at the correct inference count. A cached failure
can also hide exhaustion if a later call has less room. The key therefore
includes the next free variable offset as well as remaining depth,
the signed goal and, for non-Horn searches, ordered hypotheses. It
numbers free variables by first occurrence across the key.

For non-Horn predicates without rewriting, offset zero denotes enough
space for the entire failed call. Real offsets start at two. Both the
store and lookup use this key only if the remaining depth and current
free space meet the same bound. Other calls keep their exact offset.
Only a free proof variable distinct from every variable in the signed
goal and hypotheses can take a hit. A failure that reached its caller’s
continuation cannot enter the table.

A probe is late when the search has used more than half its depth.
For non-Horn searches without rewriting, automatic late probing needs
a hit worth at least 256 inferences in the first 64 late probes to
continue. With late probes explicitly enabled, automatic capacity and
automatic predicate selection, any usable hit in that sample suffices.
The sample starts over for each query. This bounds repeated work on
long keys when late probes keep missing, while leaving earlier calls
eligible for reuse.

Count all `shen.newpv` sites in the largest generated predicate before
installing wrappers. Each site in a clause can hold at most one ticket
in that activation. A failed alternative unwinds its tickets through
`shen.gc` before the next one runs. A successful subgoal may retain
its tickets while later siblings run, so count every sibling subtree.
Allow two more tickets per activation, one for the shared timeout
clause and one for a child just beyond the limit. The shortcut for
a single clause reserves only the matched sites plus that child ticket.
Multi-clause batches require Horn rules or rewriting. The hypothesis
list and its signed entries have known list spines, so the hypothesis
and loop scans never need to construct them from free variables.
The complexity limit is off and quiet display takes the cut before
the printing clause. Proof replay bypasses the cache.

At remaining depth *d*, let *N(d)* bound simultaneous predicate
activations within the limit. At zero only the current activation fits.
The kernel adds the body length *n* to the depth of every child. If
*n* exceeds *d*, the first child cuts. Otherwise the count is at most
*1 + n N(d − n)*. By induction *N(d) + 1 ≤ 2 (3/2)^d*. For one child
the extra unit fits since *d ≥ 1*. For two or more use *2 − n ≤ 0*
and *n ≤ (3/2)^n*. The compiler starts at twice the ticket allowance
and rounds each multiplication by 3/2 up to the next integer. It keeps
one depth and size pair for the database. Shrinking the vector later
can only disable sharing.

At query
entry the prover checks the predicate bindings and search settings. A
discarded tautology can leave a predicate without a compiled definition.
A database with such a predicate skips cache installation.
It releases the dictionary on return or error. Successful answers
always run the original continuation.

The standalone compiler freezes the arguments of trailing queries before
saving. A closed build declares only database predicates with a function
binding as dispatch targets for the prover. This omits names left over
from discarded tautologies. This declaration does not cover arbitrary calls
inside a user-defined theorem constructor.

## Managed struct source extension

`src/port/struct.shen` registers `defstruct` with the kernel's source reader before ordinary macro
expansion and arity discovery. `(:T f <- V ...)`, or `struct.make`, is a macro that rewrites itself,
in an expression or a pattern alike, to a positional call of the internal constructor `T.%make`; a
handler of the kernel's pattern-matching extension compiles that call, as a pattern, to `T?` and a reader
per named field, and a generated datatype rule types it for typed structs. With field types, under `(tc +)` it emits typed definitions over five
private helpers, each one primitive with a type only generated code relies on, which the lowerer inlines
as the primitive; under `(tc -)` it emits the plain definitions and `declare`s their types. It emits ordinary definitions over one tagged `absvector`: a positional
`.make`, a predicate, field readers and `->` setters for mutable fields. The constructor allocates only
the record; accessors contain direct constant-index address operations and the predicate calls the
existing `shen-jit.tagged?` primitive. No C or JIT change is involved.

A typed struct records the signature entry for `T.%make` after its declaration. Construction uses
that signature, with a membership rule for each union. If built-in type theory is disabled or the
entry is missing or replaced, the datatype can prove the constructor type from the field premises.
The rule for matching fields against a struct or union remains available in either case.

Declarations use the kernel's prior-type query, including any active user-defined rules
that can type the function reference. The kernel warns when the prior type changes.

An anonymous field's schema label is its one-based slot number. The expander emits a
private reader for that position and records its type and slot for the lowerer. For
an anonymous layout it checks arity and passes the arguments directly to the internal constructor.

Schemas live in the property vector; syntax registrations are global state. Both persist in images.
Each schema gets a fresh tag, reused on an identical declaration. The kernel's writer calls a function
bound to a vector's first slot to print it, so the tag is defined as the record's printer, the default
one or the declaration's `(printer F)`; a public constructor is never called as a printer. Incompatible declarations
are rejected before replacing generated functions. The shared `struct.make` macro expands labelled
construction into ordered local bindings and a positional call; no field-name lookup occurs at runtime.

The kernel's namespace extension dispatches form annotators by resolved head, before qualifying
arguments. The struct annotator adds `protect` to field descriptors and constructor labels, leaving
the type and initializer expressions to normal resolution. A separate name enumerator lets namespaces
check generated definitions against imports. Neither callback receives namespace context or installs
schemas. The source expander registers schemas in source order and consumes protection only in literal
field positions.
The extension is in the startup image, and the libraries' fixed records use it. See [structs.md](structs.md).

## Modules

`src/port/module.shen`, in the startup image, loads modules described by `.shenmod` files
([modules.md](modules.md)). It reads a descriptor with `read-from-string-unprocessed`, so nothing in it is
evaluated, checks its fields, loads what it requires depth first, keeping the chain to refuse a cycle, then
loads each source: a `tc-` one form by form, as `load` does but without printing each result, and a `tc+` one
with `load`, typechecked, silenced when the module was only required. It records the module as loaded only
after its last source. The list of modules loaded is a global, so an image keeps it. While a module's sources load, the kernel's
`shen.*datatypes*` is set, at each source, to the entries of `shen.*alldatatypes*` the module may see: those the
image started with, recorded by `main.c` at each start, but for any a module defined, the public rules of its transitive
dependencies, and its own active rules from earlier sources.
The port's `shen.rules->prolog` records each successfully compiled datatype under the module currently loading,
including redefinitions on retry or after a plain `load`; `include` changes scope without transferring ownership.
A filter over `shen.*alldatatypes*` keeps the kernel's order of rules. The caller's list comes back afterwards,
with public rules from the successfully loaded modules added. The executable sets
the default path at each start (`main.c`), as it may have moved since the image was saved: `SHEN_JIT_PATH`'s
directories, then `lib/` beside it and `../lib`. The image's features include `shen-jit/ffi` when its runtime
loads C libraries (`ffi_loads_libraries`), which a static build does not. `eval`'s `-m` is a clause the port
adds to the kernel launcher's `eval-command-h`, and `build` one it adds to `launch-shen`: it loads the module with
sealing on and `*hush*` set, puts both back, and calls `shen-jit.save-executable` with the descriptor's `main`.
The build refuses a module in its dependency graph that was already loaded in the starting image, since a
cached load cannot change its compilation mode. Dependencies first loaded during the build can still be shared.
In `build`, a descriptor's `(typed)` loads the program under `(optimise +)` too, and refuses `--open`. Wherever a
typed module loads, what it requires loads sealed, then its sources sealed and under `(optimise +)`, and the
caller's modes come back after (`load-module`, `load-sources`). A library that comes with Shen/JIT (`library?`)
loads its sources sealed wherever it loads, so that typed code over it inlines its calls whichever module loaded
it first. A load that fails unseals what it defined, which
`shen.record-and-evaluate` reports to the loader (`note-definition`, `unsealed-unless-loaded`), so that the next
try can define it again.

### Typed definitions

The port's `shen.work-through` is the kernel's step that typechecks each form `load` and the REPL read under `(tc +)`
and then evaluates it, and its `shen.input-h+` does the same of what `input+` reads. A library may stand around each
check, by the list of a function in `shen-jit.*around-typecheck*`, which is given the form, all that is read with it
and what checks a form, and gives the type, the form to evaluate and what to do once it was. So `refine` has a form
checked as it was written, and then walks
it as it would run, to prove what its calls need; it gives it to be evaluated as it is, or, in a module that asks for no
tests, with the calls that were proved made those of functions that do not test it. The step names in
`shen-jit.*checked*` the definition it evaluates, for as long as it does. Under `(optimise +)`,
`shen.record-and-evaluate` gives that definition, and only that one, to the kernel's
`shen.x.type-annotations.annotate-kl`, after factorising it, marks its body `(shen-jit.annotated Body)` for the
lowerer, which trusts the type forms of such a body only, and marks the name with the property
`shen-jit.annotated`, which `shen-jit.code` follows to make the same code again. Before it is marked, each
`(type X T)` whose T a program declared represented by fixnums, with `shen-jit.represent`, becomes
`(type X fixnum)`, which is all the lowerer then sees. A `(type X T)` written in untyped
code is only taken out. This property, struct readers'
field positions and foreign functions' raw-call signatures pair their claims with the installed procedure;
the lowerer checks its identity before using them. Publication follows successful installation, so a failed
redefinition cannot change the old definition's claims. A definition evaluated
unchecked, as a datatype's Prolog or a macro's output under `(tc +)`, is not marked, since its types are not known
to hold, but for a typed grammar rule's definitions, which `lib/grammar.shen` evaluates so once the function that
checks the rule's alternatives has passed, and only if all the code they hold did ([grammar.md](grammar.md#types)).
The lowerer takes the annotations out before anything else ([bytecode.md](bytecode.md)), after reading
from them which parameters are `float`, `fixnum` or `word.t`. A definition with such a parameter, with one of those
anywhere among its annotations, that reads a typed struct's `fixnum` or `float` field, or with a float it makes
itself, is lowered first with its floats, fixnums and 64-bit
words in the float and word registers that hand-written native code uses, and its own sealed tail calls as a `loop` and `again`
(`src/lowerer/registers.shen`); if that code reads a register after a call, across which nothing keeps those
registers, rather than leaving by a return, a tail call or a raise as an error's message does, has a handler,
computes nothing in them or runs out of them, it is lowered again as usual. A call of a C function of
doubles is no call there. Such a definition's inline form, for callers that keep registers too, may be larger
than usual, and inlines at any depth where it is sealed and calls only, in tail position, sealed functions made
before it; one that calls more is inlined two levels deep, and so is one that is a loop, as a loop of the
caller's. The builder records the next free float
and word registers and the loops' heads with each parameter's place, and the environment binds a variable to
`[float R]`, `[word W]` or `[bits W]`, a fixnum or a 64-bit word, as well as to a slot or a label. A word leaves
the registers as 8 new bytes, which is what `lib/word.shen` makes of one. Every read of a float from a slot is checked, so what the types say decides only what is kept in
registers, never what memory is read. Struct fields are where they decide that too: `defstruct` records each
reader's field's place, and while the lowerer normalises an annotated definition, or the inlined body of another,
`shen-jit.lower.*typed*` is set, and a call of a sealed reader becomes the lowered-only primitive
`shen-jit.field`, a load with no check. `defstruct` records too whether a field is a `fixnum` or a `float`; the read
of such a field is then `shen-jit.field-word` or `shen-jit.field-float` while the lowerer works, which register code
takes into a register, checked as any read from a slot is, and which emits as `shen-jit.field`. An `if` one of
whose branches raises gives what the other gives, and an error's message, which calls make, is made as boxed
code from slots the registers it reads were boxed into, so that no register is read after one of those calls.

### Type error locations

As `shen.work-through` checks a form that `load` or the REPL read, `shen-jit.module.watched` sets the kernel's
`shen.*type-failure-hook*` to `record-failure` around the kernel's `shen.typecheck` alone, unless something else
set it, and puts it back after. A library around the check (`shen-jit.*around-typecheck*`, as `refine`'s), the
form's evaluation and `input+` check without it, so what they check is not checked twice. `load-forms` keeps
the file's name, and the REPL's `shen.read-evaluate-print` the text of each input, which the kernel's reader
leaves in `shen.*it*`; `evaluating` hides both while the form evaluates. The kernel calls the hook only as it
checks a failed definition or expression a second time: with each goal it tries, then the failure. The port keeps
the last failure, with `shen.*sigf*`, `shen.*datatypes*` and the file, else `[input Text]`, as they were then. The REPL's
`shen.toplevel-display-exception`, and `main.c` after it reports an uncaught error from the launcher, give the
error's message to `report-failure`. If it is the kept failure's message, that loads `lib/type-errors.shen`, which
checks each goal again on its own under what the checker had, places those that fail in the source, read again
with the kernel's source-positions extension that the image bundles, and prints the smallest place: a line and a
column in a file, the culprit's text in what the REPL read ([type-errors.md](type-errors.md)). The message is the
kernel's either way.

## Guest frames and calling convention

### Frames and call windows

A frame's physical header is one raw word, its return address, at `[FP]`. Slot 1 holds the callee's procedure,
which is also its closure environment, and the arguments follow in slots 2 to n+1. Everything else is static or
derivable: the slot span is fixed per function, the caller's frame is recovered by subtracting the window
offset known at the return label, and no frame stores a pointer into the stack.

Calls use overlapping windows, as in Lua. For each call, the lowerer chooses a window offset `A` above every
slot live across the call, and evaluates the arguments directly into the window, so an ordinary call copies no
arguments. A function's frame covers its largest outgoing window, so a caller only ever writes inside its own
frame. Two invariants follow:

- At a call, every caller slot at or above `A` is dead, except the window itself, which becomes the callee's.
- Every slot live across a call lies below `A`.

A tail call puts the new procedure and arguments in slots 1 to n+1, the arguments of a named one computed there in
place where they can be, keeps the frame pointer and return address, and transfers with no host frames accumulating. The protected expression of `trap-error` is compiled
out of tail position, so a tail call never replaces a frame whose handler is active.

Language arity is apart from the physical entry. A named call with the wrong argument count raises an error, and
applying a closure to extra arguments is nested application, except that when they are all variables or constants, a
closure whose code has `(entry N L)` takes all N in one call, as such code accepts two counts. There is no
partial-application object.

### Native calling convention

One SLJIT context is shared by every compiled function and the C entry adapter. Compiled functions have no host
frames: a return is an indirect jump through the frame's return address, and C is called only through
`sljit_emit_icall`. SLJIT's own guest calls would put every non-tail call on the C stack, which rules out
unwinding many frames without `longjmp`.

S0 holds the frame pointer, S1 the VM, S2 CACHE and S3 the heap pointer, which is written back around any call to C
that may allocate. S4 and up hold what the refinements below keep, and the argument count travels in R2.

The callee checks the argument count, passed in a register. So uncompiled functions and foreign functions are just
other entry addresses, and call sites need no checks of that kind.

```text
call f (arguments already in slots A+2..A+n+1):
  load P from f's function cell
  check that P is a procedure, else jump to the not-a-procedure path
  store P at [FP+A+1] and the return label at [FP+A]
  FP += A; COUNT = n
  jump to P's entry
return label:  FP -= A; store the result in its destination slot
entry:         if COUNT != n, jump to the arity stub
               if FP + frame size > limit, jump to the stack-growth path
return:        result to the return register; jump through [FP]
tail call:     load and check P; move P and the arguments into
               slots 1..n+1; COUNT = n; jump to P's entry
```

A sealed call loads P from a constant slot instead, with no test: it was bound at install, in a slot the program keeps
for that definition and every load shares, or, for a definition not there yet, in a slot of its load's own, bound once
at its first call. A stage 0 definition is sealed, and with `--seal` a user's too.

The JIT scans the instructions once for calls, handlers, alternate entries and the first explicit
`loop`. The stack check, loop alignment and choice of slots and memory addresses to keep in
registers share that information. A self tail call also makes the body a loop head. If it copies
arguments from a call window, a parameter can change even when no instruction writes its slot,
so the loop cannot cache memory addresses.

- **The first argument also travels in a register,** CACHE, which holds the last result. A callee that reads slot 2 before
  its first branch starts with it cached. The slot, not the register, is the root, so whatever may collect
  reloads CACHE from the slot.
- **A result read only from CACHE is not stored,** when nothing between it and its one reader could collect.
  Liveness walks share a work stack and an array of visited marks for one compilation, clearing the marks
  before each walk. If either buffer could not be allocated, the store is kept.
- **Tests branch directly.** A Boolean primitive followed by a jump on its result branches on the comparison and stores
  nothing, and after a `cons?` that falls through, `hd` and `tl` of that slot need no test, until a call, a jump, a
  loop's head or a write to the slot, register code between them included. So, after a struct's reader has found
  a slot's value a vector at least as long as the struct, do the struct's other reads of it. A run of conses, as a chain
  with constant heads lowers to, checks room once and passes each pair on in CACHE.
- **Leaves skip the stack check:** code that makes no call, with a frame of at most 64 words. Every check
  reserves 64 words beyond its own frame, and `jit_call` reserves as much, so a leaf's frame is always in checked space.
  Tail calls do not count against a leaf, except in code compiled once something needs interrupts seen, since
  functions that call each other in tail position loop, and only their entry checks see an interrupt.
- **Loops keep their slots in registers.** Code that loops through a self tail call, makes no call but named tail calls and has no
  handlers, or has a `loop` and calls only on its way out, as an error's message is made, keeps slots 2 and up in registers when they fit: six on arm64 and four on x86-64. Those are saved registers, except for two
  of the four on x86-64 outside Windows, which are scratch registers, unless code written by hand uses them, and wait in the frame around any call to C. Code written by hand
  with more raw values than scratch registers gives them the saved ones instead ([bytecode.md](bytecode.md), "Float and word registers"). It stores them back before any call
  into C that may collect or raise, or call of a function, and loads them again after a collection or the call, so the frame's words
  are always valid and the collector never sees a stale pointer.
- **Two more registers hold results read again soon.** Code with no slots in registers and no raw values keeps up to two
  slots besides CACHE's when an instruction a little further on reads them: a result that CACHE need not hold, or what CACHE held when it is about to change. Each is still
  written to its slot, so the collector and the slow paths see nothing new. A label keeps what all the ways into it agree on,
  a call drops them, and a slow path that may have collected loads them again before going back.
- **Loops exit out of line.** A test that ends a loop, an `=` with a constant symbol, number or special whose true branch only returns, jumps
  to a return placed with the slow paths, so a turn of the loop takes one jump, back, instead of two.
- **Small functions are inlined,** by the lowerer, sealed or open, two levels deep, or at any depth when the body
  is primitives alone over parameters and constants, up to 48 nodes, as a struct's reader or constructor is, a
  sealed small body whose own code calls nothing but on its way to a raise, which is no level either,
  or a sealed typed body inlined into code that keeps registers, each not inside itself. An error's message
  inlines only bodies of primitives. An open one sits behind a test that the name's
  definition still has that body, which on arm64 and x86-64 is a nop that a redefinition patches into a branch to the ordinary
  call, and elsewhere a test each time. Bodies inlined after stage 0 are marked in the bytecode, so a backtrace names them as if
  they were not inlined. A lambda passed to a sealed one that only applies it makes no closure: it runs where it is applied.
- **Open self tail calls are patched too:** they jump straight back to the body, and a `defun` of the name rewrites
  that branch, so the next turn reaches the new definition.

### Tracking open functions

The first `track` temporarily redirects the shared compilation stub.
A tracked procedure points at this stub even if it has already compiled.
The builder enters a temporary wrapper that prints the call and invokes
the original code through a private closure. Workers enter the original
body. The wrapper and closure occupy two ordinary constant slots.
The existing inline guards and self jumps exchange their live bytes with
their fallback branches. The temporary compiler does the same for new
sites. Untracking reverses the exchanges, and the last untrack restores
the compile stub. The closed runner omits the tracking compiler.

The wrapper restores the previous nesting depth on failure. On entry
it checks whether the surrounding handlers would allow backtrace capture.
If so, it extends the prefix of transparent handlers to include its own cleanup until it returns or
propagates the error. A user trap inside the call still suppresses
capture. The frame walker skips the wrapper using a marker on its
return sites. Ordinary calls and exception handlers never test whether
a function is tracked.

### Stubs

Shared stubs and one slow path run before a callee's frame exists: compile-on-first-call, arity mismatch, each function's own stack growth and
foreign functions' entry. Any of them may collect. At each one, the frame pointer is already the callee's, and the
published scanned extent ends after the window, so the procedure and arguments are rooted in the window, and nothing
managed is held only in a register.

Two more stubs run with a published frame. One asks for space and the other calls the primitive dispatcher
when an inline check fails. Each calls C, reloads the heap pointer and jumps to the unwinder on error.
The caller puts its return address in the callee-saved cache register. On success the stub jumps back
through that register, and the caller reloads any live cached value from the frame. A primitive that always
goes to C keeps its own call to avoid the extra jumps. Calls inside inlined bodies also keep their own
sites so a backtrace can identify the body.

### Exceptions

There is a handler stack with direct resumption. A handler record holds a frame offset and a catch address, and no
managed values: the handler is code at a label of the same function, and H is evaluated only once something has raised. Raising goes through one shared stub: C
makes the exception, pops the record, sets the frame pointer and returns the catch address, and the stub
jumps there. Helpers that may raise return `V_CLEARED`, checked only at their call sites. Guest calls are never followed
by a status check, and `setjmp` and `longjmp` are not used.

The kernel raises in ordinary control flow, so this stays cheap. A handler that never reads its exception is quiet, and
an error raised while it is innermost builds no exception at all. Under a quiet handler of the same code, a primitive that would
raise jumps to it directly, popping the record.

An uncaught error keeps a backtrace when no handler that might catch it is active. The launcher also needs the walk to
reach `eval-kl`, so that an error of the reader or the checker prints none; a saved program's entry, which `main` calls
directly, and an isolate need no such frame. The handler that `shen-jit.apply`'s nested call pushes always passes the
error on, so it does not count as one that might catch it. Nor does `shen-jit.finally`'s or `shen-jit.on-error`'s,
which `shen-jit.trace-through` marks as it is pushed: once it has cleaned up it raises the error again, which keeps the
trace from where it was raised, as only the first one an evaluation records is kept. The port's
`shen.check-eval-and-print` cleans up after a checked load through `shen-jit.on-error` for this. A type error that the
port recorded ([type-errors.md](type-errors.md)) is shown without its trace: it is the checker's, not running code's.
The walk stops at C.

With `SHEN_JIT_TRACE_SOURCES=1`, the loader marks the name and file around
evaluation of each top-level `define`. Installation copies the path into a
shared program table keyed by the permanent closure address. Two definitions
can share code and still have distinct closures. The frame walk looks up
paths into a per-VM buffer before compressing repeated names. In tracking mode, inline chains
also record the installed procedure for each cell at native compilation.
An older frame therefore keeps its original path after a redefinition.
Earlier compilation stages can precede that snapshot. Neither the table
nor captured paths enter saved images. The printer skips paths with ASCII
control characters, paths over 512 bytes and paths that would overflow its
output buffer.

### Re-entry and stack growth

Of the helpers, only `shen-jit.apply` calls guest code, for `fn`'s templates past four arguments and for
`shen-jit.call-target` with arguments: `eval-kl` is guest code, and dictionary folds iterate in guest code over snapshots
that C produces. C written for Shen does call in, through `jit_call_nested`, which pushes a handler with no catch address, so an
error stops at the boundary and comes back to C by value, and which checks a bound on the native stack.

Each VM reserves 1 GiB of address space for its guest stack after the global slots.
The stack grows in place, so a nested call leaves the caller's frame address valid.
The limit frames check is the mark of how far the stack has been dirtied (see Collection).
Passing it raises the mark with a margin. When a frame needs more space, the runtime
doubles the writable capacity until it fits or reaches the 1 GiB limit.

## Values

Values are 64-bit words, with the low bits as tags ([semantics.md](semantics.md), section 2): 62-bit fixnums with a zero
tag, header-free pairs, and tags for symbols, procedures and other objects.

Pairs stay at two words, so the collector's linear scan and the image's relocation need another way to tell a pair
from an object: every other object starts with a header word whose low bits no value has. A word at the start of an object is then
either a header, which gives its size and which fields hold values, or the head of a pair.

Symbols live in the program space (see "Collection"), in slots that never move, so a symbol is its address. Each stores
a hash computed from its name. A symbol refers to its function cell by index, and to its global's slot by a number
that it gets once code names it as a global or it is set. The slots lie after the VM in its own block of address space,
so emitted code reads one at a fixed offset from the VM's register ([semantics.md](semantics.md), section 2). Function cells and constant slots
live outside the heap, in root arrays that grow by adding chunks, so none ever moves, and emitted code embeds their addresses and never a
heap address.

Each native body owns a block of backtrace sites, patches and inlining chains.
Return addresses index the sites and function cells index the patches. Redefining
a name rewrites and unlinks its patches. When a weak code object dies, the JIT
unlinks the remaining records in its block and frees both the block and the
SLJIT executable memory. Installed bodies stay in the program. The profiler
and perf map can also keep code addresses alive. Enabling interrupt checks
keeps the old bodies because active frames can still be running them.

`=` walks pair tails in a loop of its own and enters it directly for a head that is a pair; other heads and
vector elements go through the general comparator. The recursion depth is an argument, so no state is shared
between calls or threads. A fixnum equals a float when the float, in range, truncates to it and converts back to
itself. Strings and buffers compare whole words, as padding is always 0.

## Collection

Allocation bumps a cursor that emitted code checks against a limit, and the slow path collects, after which the
instruction runs again. There are no write barriers or remembered sets.

New objects always go in one area, from its start after every collection, and what a collection keeps goes back and forth
between two spaces. So the memory written to is the same each time and stays in the cache, where two semispaces taking turns
would be twice as much. Each collection copies all live objects in these regions. The area's room is what the
kept data leaves of a semispace's size, so collections come as often as with two semispaces, and at worst as much memory is
touched. The three lie in one reserved block of address space, with the area between the spaces, so that one range holds what a
collection may move and not where it copies to. The three regions grow in place.

After a collection, the target size of each region is normally five times the live data plus
any pending allocation, counting both at the same rate. Large strings and byte buffers
in separate blocks cost little to mark. The portion above twice the rest counts twice,
and the portion above eight times the rest counts at 1.25 times instead. For example,
with 48 MiB of such buffers, 4 MiB of other data and no pending allocation, the first
12 MiB count five times, the next 24 MiB twice and the last 16 MiB at 1.25 times,
giving a target of 128 MiB. The logical capacity never shrinks.
The [heap limit](cli.md#environment-variables) still counts every live word in full.

- **Lists stay contiguous.** Cheney's breadth-first order scatters a list's pairs among everything else live, so when a pair is
  copied, the pairs of its tail are copied right after it.
- **Large objects** of 32K words or more live in separate blocks and are copied only into an image.
  Collections mark them and scan vectors in place. Strings and byte buffers contain no pointers.
  The sweep counts live blocks by kind as it sets dead blocks aside for reuse. It frees unused spares on the next collection.
- **Weak things:** symbols that are not published are held weakly, and those nothing needs are dropped, their slots, cells and
  global numbers reused, and those above the last one kept taken out of the ranges that collections walk; streams nothing reaches are closed; the
  constant slots of dead code are reused, with a free tail excluded from scans and images; and a guarded pointer nothing reaches has its value put on a list for Shen. That value is a root until then, so nothing has to come back
  from the dead, and what one value uses outlasts it. The list's pair takes less to-space than the pointer, which is not copied, leaves free.
- **Repeated pointers** are skipped while scanning, which matters for the Prolog engine's big vectors.

On Windows the collection threshold can grow without backing the full heap.
As allocations need space, the runtime extends a common writable prefix in
all three regions. Either copying space can then hold all the survivors and
new objects even if Windows refuses the next extension.

`shen-jit.trim-heap` collects, frees spare large blocks and releases unused pages.
Linux uses `MADV_DONTNEED`. Windows lowers the allocation limit before decommitting
the tails so it can grow again even if only some requests succeed. On macOS the
collector prepares a fresh reservation, releases the inactive copying space when
page alignment allows, then copies survivors and releases the rest of the old heap.
If it cannot prepare the new regions, it collects in the existing heap and returns
`false`. Stress runs keep all three heap regions intact to preserve poison from
earlier collections.

**The program space** is a range of reserved address space, committed as it fills, that collections neither copy nor scan:
a pointer into it is recognised by one range test and left as it is. Every symbol has a slot at its start. A definition,
once installed, is copied there with all it reaches: its code objects, bytecode, constants and inline body: pairs,
strings, floats, symbols, code and closures that capture nothing: the definition's, and that of each lambda or freeze in it
that captures nothing, which the loader makes as it builds the code and puts in the constant slot that held it, so that
evaluating one allocates nothing and gives the same closure each time. Code holds only what the reader
makes, symbols, numbers, strings, booleans and lists of them, so every definition goes there: one whose code holds
anything else, such as a vector put into a form given to `eval`, is refused when it is installed, and a check before
copying makes sure it leaves nothing behind. A foreign function goes there too, with its description: a vector, but
one only the FFI library makes and only the runtime reads. Grammar loops keep their byte tables as strings for the same
reason. So nothing in the space points into the heap, function cells point only into it, and neither they nor the
constant slots of its code are scanned or freed. What it holds stays, a redefined function's old version included. A
symbol that it refers to is published: its name moves there too, and it is never dropped. A collection marks the other
symbols it reaches, which are the only things in the space it writes to, and frees the slots of those nothing needs,
until isolates exist (below).

Floats are boxed, each a 16-byte object, and native code does their arithmetic and comparisons on its slow path, after the
test for fixnums fails, loading each operand into a float register and allocating the result in line. Code written by hand can keep them unboxed
in float registers, and 64-bit integers in word registers, which the collector never sees ([bytecode.md](bytecode.md), "Float and word registers").

The roots are the scanned extent of the guest stack, the global slots, function cells and constants, what C holds, and a few VM
fields. C holds values in explicitly registered locals, and in the roots that outlive a call (`shen_root_new`), which any OS
thread may delete, so a collection first drains its VM's list of those deleted.

The stack is scanned linearly, from its base to the published top, which three rules make sound:

- **Clear above the top.** Each collection clears the slots above the published top, up to a mark of how far the stack has been
  dirtied. Those slots are dead by the call-window invariants, and would hold stale pointers when a larger caller resumes. Slots at or above
  the mark hold fixnum zero or `V_CLEARED`, so functions need not initialise their slots.
- **Fresh stack pages scan as fixnum zero.** Only `shen-jit.trim-heap` shrinks the stack.
  It keeps the mark covering suspended frames plus room for leaf calls that skip the limit check.
- **Return addresses scan as fixnums.** Return labels are aligned to 4 bytes, so their low bits match the zero tag.

Under `SHEN_JIT_GC_STRESS` the collector also overwrites where objects were, and new objects go past those words for as long as they
fit, so that a stale pointer fails at once. `SHEN_JIT_SLOW_PRIMS` compiles every primitive as a call to C, so that `make test-differential` can compare what the JIT inlines with the C versions.

## The builder and isolates

A program runs as isolates over one program: each runs the program's definitions on an OS thread
of its own, with its own heap, globals and property list, inherits nothing, and talks to others
only through channels. Only the builder, the isolate a program starts as, defines: it alone
installs code and records arities, and in any other VM `eval`, `eval-kl`, installing, foreign
definitions and recording an arity raise an error. Any isolate may give a global its number, as
below.

The runtime is split the same way. What every isolate will share is a `Program`: the program space,
the published symbols, function cells with arities, constant slots, global numbering, and the JIT
with its native code. A `VM` is one context, pointing at its program: heap, stack, handlers, global
slots, its own symbols and C roots. Emitted code reads only the context through the
VM register, and reaches cells and constants at addresses that never move. The program's roots may
point into one heap, its owner's, the builder's, whose collections alone scan and sweep them.

What a running program needs without the builder's state is program, outside the heap: code and
symbols in the program space, arities beside function cells, and global numbers. `fn` makes a
name's lambda form when first asked, from the arity, and keeps it in the property vector: the
builder compiles it, as before, and an isolate, which cannot evaluate, makes it from a template
whose last call reads the name's function cell inline. A primitive's cell holds a definition
made from a code object at startup, so a template can call primitives too.

An isolate starts as a program does: its globals are unbound, the program's constants are
put back, the standard streams made, and the port's `shen-jit.start-isolate` sets the run
state with the kernel's starting values: a new property vector, Prolog's memory and
counters, the printer's settings, and `gensym` counting from a base of its own, so that
names made in two isolates never meet.

**The interface.** The port defines the `isolate` and `channel` namespaces over one primitive,
`shen-jit.isolate`, which takes an operation's number. Their functions are system functions, as
the kernel's are, so a namespace leaves them unqualified, and the namespaces publish their
exports for clients that use a prefix. Their types, declarations and datatypes are Shen source
that `shen-jit.initialise` evaluates as the image is built, since the tool that compiles the
port's Shen source takes definitions only; what the datatypes define is left off
`shen.*userdefs*`.

**Spawning** (`isolate.c`). `isolate.spawn` takes the name of a function of one argument
whose procedure is in the program space, and a value, which it copies into a fragment: 32 words
of its own, then blocks outside every heap. The new thread makes a context
(`vm_create_context`), with a heap that
reserves 8 GiB for each region rather than the builder's 64, as reserving and releasing that
much took most of a spawn, a small stack that grows, and a slot for each global number. It
starts as above and copies the fragment into its heap.

On Windows the worker inherits the executable's 8 MiB C stack reservation.
Windows commits pages as the stack grows. Asking winpthreads for the same
size explicitly would commit the whole stack at thread creation.

On macOS, a program can keep one empty isolate heap reservation. Only a
worker that never collected and got the full reservation can leave it.
It clears the entire 128 KiB allocation area first. Neither copying space
has been used. An atomic exchange gives the reservation to one new worker,
which still starts with a fresh VM, stack and globals on a new thread.
Trimming the builder's heap or destroying the program releases any spare.

**Copying.** Arguments and messages go through one copier, breadth first as a collection
copies, out of the sender's heap into a fragment with a table from old addresses to copies
instead of forwarding pointers, so the sender's objects are untouched and nothing allocates in
its heap meanwhile; sharing and cycles are kept. Into the receiver's heap, the fragment, which
is freed next, is forwarded in as a collection forwards, which took a third of the time the
table did. What lies in the program space crosses by pointer: symbols, constants, the
program's functions and the closures its code makes once. The receiver makes room for all of it first, so nothing moves while it is
copied. A byte buffer or string of 256 KB or more, which a fragment keeps in a block of its own,
is not copied in: the block becomes one of the receiver's large objects as it is, so a big
message costs one copy, in the sender, and the receiver's collections never copy it. Closures in a heap, streams, pointers, code and the end of a stream are refused. A receive endpoint moves only in a spawn's argument, marked by
`channel.give`, which hands its channel to the child.

**Channels.** A table outside every heap, under the isolates' lock, holds each channel's
queue of fragments, copied into the receiver's heap as it receives, its receiver, and the
senders waiting while it is full. An endpoint is an absvector `[Tag Index Generation]`, whose
tag is a port function that prints it; freeing a channel raises its slot's generation, so a
stale endpoint raises "channel closed". Generations start from a seed taken from the clock as
the first isolate starts, so an endpoint or isolate saved in an image matches nothing in the
next run. At the end of a stream the primitive gives a marker,
`shen-jit.end-of-stream`, which nothing can send; the port's `channel.receive` turns it into
"channel closed" and `channel.next` into `[closed]`, and `channel.wait-any`'s `[]` becomes
`[timeout]`. Each isolate waits on a condition of its own, with a
time limit for `channel.wait-any`, which looks at several receive endpoints without receiving,
so that a supervisor can wake for whichever of its connections ends and still look at a socket
or a clock now and then. A monitor is a channel of capacity 1 that gets `[down I Reason]` when I
ends, and is closed then, so that what reads it again does not wait for ever; one made while I is
ending waits for it to have ended, as the isolate counts as running until then. `kill` marks the isolate, which raises "killed", once, at its next channel operation or
`isolate.check-kill`, even if the kill came before it started, so that its handlers clean up
what its argument holds, and wakes it if it waits on a channel: an isolate needs no safe points,
and code compiled for one is what any program runs. What waits on
something else, as the I/O library's socket waits do in slices of 100 ms, calls
`isolate.check-kill` between them; in the builder, or before isolates exist, it does nothing. An
isolate that cannot start, for want of memory for its context, tells its monitors too. A down
message is laid out by hand outside every heap, from the record, so that it is made under the lock
that tells the monitors; if it cannot be made, the monitor is closed all the same, so that nothing
waits on it for ever. An isolate that ends first runs, once, what it registered with
`shen-jit.at-end`; then what it registered with `shen-jit.at-guards-dead`, as the handle library's
sweep, in rounds: a collection finds dead the guarded pointers nothing reaches, and a release may
use another handle, which outlives it until that release has run and so dies in a later round. Only
what dies is released, so always in that order and with the globals a release may read still there;
what the argument slots of calls to C and the error last caught hold is dead by then, and cleared
before each round, and rounds go on while a collection finds a guard dead. A collection inside a
release may find more dead; they stay queued for the next round. What its globals still hold is left
to the system, as a program's is when it ends. Then it closes its files, keeps why it ended in its
record, and in one hold of the lock tells its monitors, frees the channels it receives on and counts
as ended; then its context goes. The record keeps why it ended, as a symbol or an error's text, so
that a monitor that comes after, as one made just after a spawn can, is told at once with the same
reason, until the record is used again with a new generation. Then, or for one that could not start,
the reason is `ended`.

**Scopes** are the port's, over spawning, monitors and kills, with nothing in the runtime: a scope
is an absvector of its owner, the isolate that made it, and `[I | Monitor]` for each isolate spawned
in it and not yet seen to end. `isolate.spawn-in` adds one through `spawn-each`, which stops it if
adding fails. Once the scope's function returns, it reads the monitors with `channel.receive-any`,
killing the rest at the first failure; if the function or that wait raises, it kills them all and
reads each monitor in turn. A kill that comes then is caught and the read tried again, and
"killed" raised once all have ended, so that a scope inside a killed isolate still waits for its
own; any other error, a Ctrl-C's in the builder, ends the wait, as the REPL then kills what the input
spawned. The owner is checked at each spawn, as a scope sent to another isolate arrives as a copy,
or is refused once it holds monitors, which are receive endpoints. When the entries reach a limit,
16 at first and then twice what is left, a spawn first reads the monitors that `channel.wait-any`
finds ready, so that a scope a server keeps open does not grow with each isolate it ever had.
Kills still land at channel operations only: one at any call would let it fall between a library's
acquiring a socket or file and its handler for it.

**The program is fixed while isolates run.** Defining, foreign definitions and arities are
refused while an isolate other than the builder has not ended, so nothing patches the code
isolates run, and the builder never has to stop them. Once they have all ended, the builder
defines again. The compile lock guards compiling at a first call, the JIT's tables, which
backtraces read, and the list of native code, which isolates add to; it is recursive, as the
builder collects while it holds it.

**Symbols.** At the first spawn, the builder's own symbols are published, and from then on every
symbol is: an isolate interning a name new to the program makes the symbol in the program space,
with its name, under a lock, so that a name has one symbol in every isolate and symbols cross
by pointer. The table of published symbols is read without the lock: a lookup reads the
capacity before the array, which growing stores in the other order, keeps the arrays it
replaces, and returns the symbol its probe read, so a miss is found again under the lock. No
symbol is freed once isolates exist, so names that come from outside belong in strings. Any
isolate may number a global, under the same lock: every VM's slots are committed before the
symbol shows its number.

**Grammars** compile their loops once the functions their guards call exist, which is after
the form defining the rule has run: the kernel expands a whole file before it evaluates any of
it, so a loop compiles at its first call. An isolate cannot compile, so a program that parses
in isolates calls `grammar.finish` in the builder before it spawns them, as `http.listen` does,
which compiles the loops still pending and prepares the streaming variants of the rules that
reads name; an image saved after it carries them made. In an isolate, a loop or variant never
made is refused, saying to call it. The stub that stands for a loop until then is defined with
sealing off, as the loop replaces it, so code compiled against it reaches the loop by name; the
loop is sealed if sealing is on when it is made. A typed rule and a read variant have stubs of the
same kind. A typed rule's is defined before `<rule>.parse` and the other functions typed code
calls it through: compiled first, while sealing is on, they would bind the stub at their first
call and keep calling it, as a sealed call to a function not defined yet does.

A function goes to an isolate by its name, a published symbol, and the isolate gets it with
`fn`; what `fn` makes is a closure in a heap, which does not cross. A foreign function found at
its first call in one isolate is found for all: they store the same address.

**The HTTP listener** (`lib/http/listener.shen`) is a supervisor in the program that calls
`http.run`, and an isolate for each connection, given the accepted descriptor, the handler's name
and its arguments, the request options, a sender to the supervisor's channel, and the receive
endpoint of a channel of its own, which the supervisor closes to ask it to stop. While there is
room it polls the listener in slices of 50 ms; otherwise it waits on its channel and the
connections' monitors. A connection tells it once that it failed, before it ends, and a handler
once that it asked to stop. Once the grace has passed it kills the connections left, which a
kill reaches in their next socket wait.

**Shared storage.** `isolate.share` copies a value into a fragment as a send does, refusing
what a send refuses, then lays the fragment out in one run of the program space, taken and filled
under the lock that guards making symbols there, which an image's save and the REPL's walk of the
space hold too, and marks each vector and byte buffer in it shared,
by bit 7 of its header. Nothing in it points into a heap, so collections neither scan nor move
it, any isolate reads it by pointer, and an image saves it with the program. Nothing changes
it: code that stores into a vector or buffer tests the header's whole low byte, which a shared
one fails, and C refuses it, `shen_vector_set` too, as it refuses changing a dictionary whose
buckets or entries are shared, even through an unshared copy of its wrapper, while code that reads
masks the bit out, so neither pays for it. That replaced testing on every store whether the
address lies in the program space, which would have added the space's bounds, a subtraction and
a comparison to every store. It is never freed. C given a shared buffer must not write into it.

**Signals.** A Ctrl-C is the builder's: isolates start with SIGINT blocked. Whether loops test for
an interrupt is the program's, as its code is shared: only code compiled once the REPL catches
Ctrl-C does, by any isolate, and everything is compiled again then, under the compile lock and the
lock under which isolates add to the program space, which the walk reads. The builder waits on a
channel in slices of 50 ms, as a signal handler cannot wake it, and raises "interrupted" between
them. Isolates read standard input one at a time, through one buffer: the one whose turn it is waits
for input in slices of 100 ms, between which a kill reaches it, and one waiting for its turn tries
every 10 ms, so that a Ctrl-C or a kill reaches it too, which waiting on a mutex would not let it.
On Windows the read itself waits, which a kill cannot end: one reaches an isolate waiting for input
once input comes. Each REPL input notes how many isolates had been spawned, the count that numbers
their gensyms, and a Ctrl-C that stops it kills those numbered after. `SIGPIPE` has a handler that
does nothing, set at startup, so that a write to a closed pipe fails and raises; being a handler and
not `SIG_IGN`, exec resets it, and a child finds the default.

**Not yet.** A channel whose receive endpoint is dropped stays until its receiver ends.

## Calling C

Foreign functions are procedures entered through one shared stub, so a call needs no new instruction and no code per signature. See
[ffi.md](ffi.md).

Memory outside the heap is a pointer with a length, and the byte primitives take one as they take a buffer. Their compiled code tests for a buffer, as it always has, so a buffer's path
is unchanged. A loop that calls nothing and reads through a parameter it never changes, or through a slot written once before it, works these out once on the way in ([bytecode.md](bytecode.md), "Byte buffers and bit operations"). Otherwise, what is not a buffer leaves through an out-of-line block that tests for a pointer, loads its length and address into the registers the buffer's length and base would be in, and comes back for the
same bounds check and access. A pointer that is dead or has no length has length 0, so nothing else needs to test for that.

## Datalog

`lib/datalog.shen` is Shen, loaded on request, and the JIT knows nothing of it. A program is checked into relations and rules, and planned: relations
by strongly connected components in dependency order, and each rule as an order of joins, the atom with the most columns known going next. In a
recursive component a rule has one variant for each of its atoms in that component, which reads that relation's new tuples and goes first, as a new
derivation must use a new tuple somewhere. So that a derivation from several new tuples is made once, by the variant of the first atom to read one,
the component's atoms before that one read only the old tuples, from before the round's new ones, and those after it read all: a scan stops where
the new tuples begin, a walk along an index's chain, which runs from the newest, skips those, and a probe of the table ignores them. Join order is chosen as a run goes, from the sizes of the relations, and again when one has doubled: the next atom is the one expected to give the fewest tuples for what is known, from
an index's tuples per key if it has one, and otherwise as if the columns were alike and independent. Each order becomes code, described below, kept with the program, as a rule has only so many orders.

An isolate cannot compile, so `datalog.share` prepares a program in the builder: a run on no facts with no sizes to go by
compiles every rule's and variant's plan in that order, every rule's whole plan in it too, and the closures that facts,
queries and keyed relations call, each a function installed once and taken with `fn`; the program goes out as a shared
value with every plan made so far, which `datalog.use` puts in an isolate's property list. There a run takes the plan
the sizes choose if it was made, then the same plan with no sizes, and otherwise the whole rule's, which reads all
tuples where a variant reads the new ones: all give the same tuples. Queries on columns with no prepared index scan, and
a query by demand whose program the builder never made runs the whole program. A run in parts gives the keys of a program
whose rules keep their first column's key to isolates in turn, each running a copy whose rules hold only for its
keys, and keeps the databases they send back, with their hash tables, which are bytes, and without their indexes,
which hold closures and are made again by the first query that wants one.

A recursive program that does not run in parts runs its joins in isolates instead: each holds the whole database and
runs every component, and in each round of a recursive one takes only the new tuples whose next lookup's key columns
hash to it, by a test on the outer loop of each variant's plan, which the builder makes again for that (`owned`
sources). Each then sends every other the tuples it derived, as bytes on a channel for each pair, and adds theirs with a
native loop, so all start the next round with the same tuples, choose the same plans and stop together; the first
sends its database back. Interned values agree only if no rule makes a string, so such programs run whole. Every
isolate adds every new tuple, so `run-parallel` uses as many isolates as the program's last run says pay: none
unless its recursive rounds derived four times the tuples they kept, and only as many as get 50,000 derivations a
round.

A negated atom counts as a dependency too, so its relation's component comes first, and the checker refuses a program where a relation depends
on the negation of one in its own component. A negated atom is then a condition, like a comparison, placed as soon as its variables are bound:
it probes the relation's own table for a whole tuple, an index for some columns, and asks only whether the relation is empty for none.
The reference evaluator does not use the components: it numbers strata from the rules and runs each to a fixed point in turn.

`(= V E)` whose `V` nothing has bound yet, once everything in `E` is, becomes a step that binds `V`, which may make other conditions ready and lets the
atoms after it look `V` up. In a kernel, each operation of an expression goes to a word register and is checked to be 32 bits, the second operand
of each in the register after the first's, so that a few registers serve any depth; a bound variable keeps its register. A result outside 32 bits
returns a code above any place to start again from, and the KL around the kernel raises. Kernels have no division and cannot intern, so a plan that divides, takes a mean, works on strings or shifts by other than a constant from 0 to 31 is KL from the start. There a function with no value, division by zero or `to-number` of what is not a number, gives `[]`, which no value is, and a binding or comparison that meets it does not hold; the reference does the same.

The checker turns an aggregate into a condition that records its keys: the variables of its atom that appear elsewhere in the body. Its relation
is a dependency that must be complete, as a negated one is. Once its keys are bound it is a fold step, which binds its variable, or compares when
that is bound already. A kernel keeps its value in a register: a loop over the relation for no keys, a probe of its table for a whole tuple, and a
probe of an index and a walk along its chain for some columns. `min` and `max` start just outside 32 bits, where they stay over no tuples, and
a sum is checked once at the end, so that the order of the tuples cannot change whether it raises. KL folds in a loop function that returns the
value.

An equivalence keeps its classes, not their pairs. Rules add pairs to its own storage as to any relation's, an inbox that each merge empties into a union-find: each value's entry is its class's cell, holding the root, the size, the members and whether it changed, so that a join looks each value up once and re-points only the smaller class's values. The classes that changed are then laid out again at the end of a buffer of five words a position: a value, its class's range of positions, and the range of the part of it that was one class when last laid out, a value new since being a part of its own, whose range is empty. A class's pairs are its range, the old ones a value's part and the new ones the rest, and the new pairs are those of the positions from where the changed classes start, so semi-naive evaluation reads old and new pairs that are never stored. A class's earlier positions become holes, with empty ranges, and a table by value, an index of the buffer's first column, finds a value's latest position, and so the class it was in when last laid out; when the holes would outnumber the values, or the buffer or the table is full, every class is laid out again into new ones. Kernels scan an equivalence by position and class, look one value up by the table and walk its class, and check a pair by two probes and a comparison of the classes' starts, or for an old pair whether the second position is in the first's part; a negation leaves its block when a value has a position or two have one class, and an aggregate walks a class, or every position and its class. A lookup is estimated at the size of a pair's class, averaged over the pairs, which a skewed equivalence's largest class dominates, as a join's keys do. The reference adds the three rules of an equivalence instead, and runs them to a fixed point after each round, as a merge closes the classes. Demand computes an equivalence in full, as it does what is negated.

A relation of one tuple a key has a second table, by the columns before its last, whose entry for each key points at the best tuple so far. An insert that is not better is refused there. One that is better replaces in place a tuple that came in the same round, past the position the last merge left in the relation's meta, which no round has read; otherwise it is added, and the key's entry moves to it, leaving the other where it is, dead: storage still never deletes, and kernels read such a relation as any other. As the key table decides whether a tuple is new, the relation's own table, by whole tuples, takes them at the merge, by a kernel over the new range. Within its own recursion a dead tuple is still read, so a round reads each tuple that was the best of its key when a round ended, as the reference does until the component ends, and what holds does not depend on the order in which a round derives; it does depend on where rounds end, which is per component. When its component is done, the relation is made again from the tuples its keys point to, so later components read only those; an add evaluates again what reads one that changed, as a better tuple may have replaced one it read, and a recursion through one that grew or was given a fact, even one its key refused, as which tuples were the best when rounds ended depends on all the facts. The one exception is a bounded shortest path: a `min` relation alone in its recursion, seeded at zero by one rule and extended by another that adds an edge's weight, with no facts of its own and weights small enough that no sum tried can leave 32 bits. A shorter distance only improves what extends it, so such a recursion grows from its best distances. A lattice is such a relation whose better tuple holds the least upper bound of the old value and the new: for `bor` and `band` a kernel joins them in a register and adds the tuple only if that changed the value, and for a Shen function KL calls it inline, so those rules are KL. A rule that reads one of these from outside its recursion is in a later component, which reads only the best.

`datalog.add` notes each relation's size, its mark, adds the facts, and goes through the components in order. One that reads only relations that
grew, positively, goes on semi-naively: each relation that grew reads what is past its mark as new, every rule runs once with one variant for each
atom of such a relation, and the component's own rounds follow. One that negates or aggregates a relation that changed, or reads one that was
evaluated again, could lose tuples, so its relations are emptied, given their facts again, kept with the database for this, and the component runs
as in `datalog.run`. Plans and kernels are the same ones, kept with the program.

`datalog.remove` never deletes a tuple from storage, whose buffers, tables and index chains only grow. It takes the facts out of those the
database keeps, and goes through the components in order: one that holds a relation that lost a fact, or reads one evaluated again, is emptied to
its facts and evaluated again, and the rest stay. Deleting and rederiving would be faster for a small removal from a large recursive relation, but
would need storage that can delete, and so a check of each tuple in every kernel, or compacting after each removal.

Symbols and strings are interned, the program's own constants first, so that generated code can hold their numbers, and an integer is its own 32 bits, so that arithmetic and comparisons need no table. A record is interned too, in a table of its type's, after the relations in a run's state: a tuple of u32 columns, its constructor's number and its fields, as many as the type's widest constructor has, so that a column of that type holds the record's position there, and equal records are equal words. A body atom takes a record apart by reading its fields at that position, its tag checked first, as a field of another constructor may not be a record at all; a head, `=` or a lookup's key makes one as a head adds a tuple, found or added, and a kernel with no room in that table starts again as it does for the head. A relation's tuples are u32 columns one after another in a byte buffer, which the collector does not scan, with the
new tuples and those for the next round as ranges of it. A round reads only what was there when it began, so a loop can keep the buffer it started with while growing replaces the relation's. A table of 64-bit entries, open addressed, deduplicates: each holds the top half of its hash, which
also says where it goes when the table grows, and the tuple's position plus one. An index is such a table by key, for the first tuple with that key, and a chain of u32s for the rest, made for each set of columns this run's plans look up, when first needed. Keys that are a whole tuple use
the relation's own table. Inserting, finding, indexing and growing are kernels of word registers from `lib/native.shen`'s assembler, one for each shape of tuple or key.

Each join order is a kernel too, written with that library's structured control: a `for` over a scanned range, a probe and a `while` along an index's chain for a lookup, and the head's insert inline, so that it calls nothing. A variable costs no register,
as it is read from its tuple's column where it is used. When the relation it adds to has no room, the kernel returns where its outermost scan stood, plus one, and a KL function around it grows the relation and calls it again from there, which is sound as deriving a
tuple twice does no harm; below a first step that is not a scan, it starts again from the beginning. A plan that needs more registers than the assembler has, or that it refuses for any other reason, is compiled as KL through `eval-kl` instead, with a function for each atom's loop.
`datalog.query` rewrites a program by magic sets for the query's adornment, its columns bound by a constant or free, and keeps the result with the program, one for each adornment. Each relation the query reaches through positive atoms gets a copy for each adornment it is reached with, whose rules begin with a magic relation of the values asked for in its bound columns, and a rule that takes the relation's own facts. A magic relation's rules pass bindings from a rule's head through the atoms that bind more, in the order the planner would choose with no sizes, with the conditions that are ready, to the next atom of a copy. A relation read under a negation or an aggregate must be complete, so it keeps its own rules, with all it depends on, and no copy reads it, which also keeps the rewritten program stratified. The query's constants are the one fact of its magic relation. A database by demand keeps its facts and, for each adornment asked, a database of the rewritten program: a later query adds its constants as one more fact of the magic relation, so that only what it reaches anew is derived, and reads its answers by an index on the bound columns of the answering copy, as the copy holds the answers to every query before it. Adds and removals go to each of these databases. Asking any database reads so: a pattern's constants pick an index on their columns, started by the first such question, and its table and chain give the tuples to match.
Each merge has a number, larger than any before it, and a relation keeps the numbers of the merges its tuples came in. A round derives only from tuples merged before it: scans and chains read merged tuples, and so does a probe of a relation's table, which could otherwise see a tuple added earlier in the same round. So `datalog.explain` needs nothing recorded per tuple: for a tuple that is not a fact, it finds a rule instance whose atoms' tuples were all merged before it, which the derivation that made it is, and explains those in turn, which ends, as the numbers fall.
`datalog.run-naive` works from the definition, over lists, and shares only the checker and the components, which it evaluates in the same order, each a round of the rules that read nothing of it and then rounds of all its rules, as the rounds decide what a relation of one tuple a key reads.

## Left out on purpose

- **An interpreter.** A target without an SLJIT backend could add one: the slot layout and instructions do not depend on the JIT. It would be
  selected for the whole VM, never mixed with native code.
- **A generational collector.** The C API is written so that one stays possible: see [ffi.md](ffi.md).
- **Bignums.** An integer result outside the 62-bit range raises an error.
