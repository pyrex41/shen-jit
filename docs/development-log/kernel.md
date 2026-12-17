# Kernel overrides, Prolog, structs and bootstrapping

[Development log](../development-log.md) · [Terms and machines](../development-log.md#terms-used-throughout)

## Composing port overrides

On 2026-12-15, moved all 87 kernel replacements into two Shen layers. The launcher
layer changes six functions and adds one helper. Two rule insertions and one expression
replacement keep the surrounding command dispatch and argument handling. The kernel
layer groups edits by purpose, with one package export list per target. It replaces
one expression each in `load`, `rules->prolog` and `shendef->kldef-h` to track source
files, record datatype ownership and mark definitions for factorisation.

Explicit arities keep both bootstrap hosts compiling direct calls. The bootstrap
hosts disagree on which of the reader's helpers are external, so the layer qualifies
`shen.alpha?`, `shen.digit?`, `shen.whitespace?` and `shen.expt`. Both hosts reproduce
the same hashes. The source archive includes the compiled overrides so the test can
check the assembled port for replacements outside the layers.

On an Apple M3 Max, compared four builds of the migrated port, varying just `map`
and `shen.lazyderef` between Shen and their handwritten KLambda. Each Shen wrapper
compiles to the same primitive or helper call with different parameter names. The
lowerer emits one more instruction in each of two callers of `map` and one fewer in
each unifier. In 12 interleaved rounds with a warm-up per process, median CPU times
in milliseconds grouped by the function under test were as follows.

| Workload | Shen | KLambda |
| --- | ---: | ---: |
| Map increment over 128 integers 600,000 times | 213.4 | 205.9 |
| Dereference a bound variable 120 million times | 195.1 | 194.9 |
| Unify lists of eight bound variables and values 3 million times | 105.6 | 104.2 |

The earlier trial with direct translations of the other overrides gave 208.4 and
211.9 ms for map, in the opposite order. Neither wrapper showed a consistent reason
to keep a separate KLambda implementation. All 98 benchmark results matched
the intermediate build with only the launcher and three expression replacements
composed. The macOS arm64 executable grew from 1,844,804 bytes at `e8968210` to
1,845,016 bytes.

## Kernel overrides

Each override needs its own measurement; none is applied because another port has it. Reviewed on 2026-11-02 against
all that Shen/Scheme and the earlier prototype replace.

- **Left as the kernel's** (2026-11-02, Apple M3 Max, against Shen/Scheme 0.52). `not`, `boolean?` and
  `shen.byte->digit` inline as they are. `pr`: 2 MB of output in 40 ms against 41; writing a string at once waits for
  an output-heavy program (done later: `pr` at once, below). `element?`: 1.1 ns per element against 2.4.
- **`symbol?`** (2026-11-01). The kernel's relies on `str` raising on non-atoms, which `str` here never does, as in
  Shen/Scheme, so closures and Prolog variables read as symbols: all 12 first failures of the kernel suite.
- **Numbers** (2026-11-01). Integers are fixnums and overflow raises, where Shen/Scheme has bignums. Literals beyond
  that range become reals, and `8.0` reads as 8, as in Shen/Scheme, so KLambda source cannot write the real `0.0`.
- **Small functions split or replaced** (2026-11-02, Apple M3 Max). The kernel's `integer?` took 21 ns for 7 and 1 µs
  for 1.0e15, now 0.86-2.6 ns (Shen/Scheme about 1). `<-vector`, at 18 nodes, missed the limit of 15, so its failure
  could not reach a caller's quiet handler by a jump: under one 6.7 → 2.1 ns. `shen.+vector?` split and
  `shen.+string?` testing the type first: failing patterns 0.57-0.62.
- **Reader rules** (2026-11-02, Apple M3 Max). Loops over runs of bytes where the kernel's rules build a parse result
  per byte. Reading 1,000 definitions 10.6 → 5.8 ms; 13 packaged kernel sources 26 → 22 ms (Shen/Scheme 86).
  Removing them was tried again on 2026-11-14 (Apple M3 Max, four alternating rounds, the best of 7 in each), as
  the kernel suite, the stlib build and THORN, which read little source, had moved within 3% without them in a
  triage, and rejected: without them, reading 1,000 generated definitions took 13.3 ms against 11.0, the 16 kernel
  sources 26.3 against 24.8 and 26 of the libraries 140 against 133, while loading the HTTP stack took 119 ms
  against 118.
- **Strings to byte lists** (2026-11-07, Apple M3 Max, against the build before, three interleaved rounds).
  Reported by @pyrex41 in #16. The kernel's `shen.str->bytes` takes `tlstr` at every byte, copying the rest
  of the string each time. The port now reads one byte buffer backwards into a list. Five passes of
  `read-from-string` over eight existing sources (core, macros, reader, sys, prolog, types, writer and the
  lowerer; 150410 bytes together) retired 21.04 to 1.54 G instructions, with the same number of forms.
  The kernel suite and reading those files from disk were within 0.2%. Empty strings, UTF-8, embedded NUL
  and the non-string error are checked in the eval cases.
- **`pr` at once** (2026-11-08, Apple M3 Max, against the build before, two alternating rounds of five). The kernel's
  writes a byte at a time, each a `write-byte` and a `pos` under a handler, and finds the end by the error the last
  `pos` raises. The port's copies the string to a byte buffer and writes it by one `shen-jit.write-bytes`. 2 MB in
  40,000 calls to a file 40 → 4.0 ms; 40,000 lines of `output`, formatting included, to a pipe 41.5 → 5.6 ms. The same
  bytes are written. `make test-overrides` runs both into files of their own over every one-byte string and some
  others, non-strings, a closed stream and non-streams, each with and without `*hush*`; planted, `*hush*` ignored fails
  5,140 checks, the empty string written to what is not a stream 4, the last byte dropped and the count returned
  1,028 each. Not tried: a primitive that writes a string with no copy.
- **`append` in C, `reverse` not** (Apple M3 Max, against the kernel's). `append` copies in one pass into the free
  space (2026-11-02): 32 elements 61 → 32 ns (Shen/Scheme 43), one element 0.5 ns slower. The same for `reverse`
  (2026-11-03) was rejected: 37 → 32 ns at 32 elements, but 2.4 → 3.3 ns at one and 233 → 320 ns at 256.
- **Loading** (2026-11-02, Apple M3 Max). `shen.record-kl`'s `adjoin` made loading quadratic: a name with no
  `shen.source` property now goes straight on the list. Files read in C were first judged not worth it, at most 8% of
  `load`, then done, as the kernel's `read-file-as-string` is quadratic too. Both: 9,000 definitions 636 → 245 ms.
- **Lazy lambda forms** (2026-11-02, Apple M3 Max). Reading a definition compiled a curried lambda that `fn` rarely
  needs. A placeholder holding the arity now waits for `fn`, and `shen.*gensym*` still moves by the arity, so later
  gensyms are unchanged. Reading the property directly shows the placeholder. With `eval-kl` returning a non-list
  uncompiled, 3,000 definitions compile 208 code objects, not 6,217.
- **Its parameters named after the function** (2026-11-10, found by a review of the port). The form named them
  `shen-jit.lambda-form1` and so on, without gensym so that the counter moved as the kernel's does, and a function of
  one of those names was captured: `(fn F)` of `shen-jit.lambda-form1` applied the argument to itself. They are
  `F/1` and so on now, never F. `tests/overrides.shen` compares such names with the kernel's.
- **Lookups without raising** (2026-11-22, Apple M3 Max, load 2.5 to 4.3). From an outside agent's branch, reviewed
  and measured that day. `shen-jit.builder?` trapped an unbound `shen-jit.*isolate*` on every `eval`, and struct and
  representation lookups raised and caught an error on a miss; the runtime now sets the variable as it starts, and
  `shen-jit.property` gives a default. 100,000 `eval`s of `[+ N 1]`: 0.153 s before and after.
  `shen-jit.register-primitives` loops over the fixed names, which gives 20 internal primitives an arity, so `fn` and
  partial application work on them. **Rejected:** a fixed symbol in place of the fresh gensym that `sealing` asks
  `shen-jit.sealed?` about, said to leak: an unreachable gensym is collected like any symbol, and a definition of the
  fixed name turned the answer.
- **External symbols and exports by dictionary** (2026-12-05, Apple M3 Max, against the build before, seven
  alternating rounds). Reading code in a namespace asks `shen.internal?` of each atom, which looks for it in the
  namespace's exports and, through `shen.sysfunc?`, in the shen package's 309 external symbols, each with `element?`:
  over the 30,111 symbols of `lib/datalog.shen`, 10.4 ms a pass. Both now ask `shen-jit.element?`, which keeps a
  dictionary of the last list of more than eight that each was asked about, with the list: another list object, as
  `systemf` and `put` make, gets a new one, or adds to it where the old list is its tail, as `adjoin` leaves it. That
  was what the "not tried yet" entry of 2026-11-02 lacked, a way to tell that the list changed. The same pass 1.11
  ms. `shen.internal?` then tests in another order. Over all 33,862 atoms of datalog, where 3,751 are not symbols and
  so walk the whole export list, which holds only symbols in its dictionary, and 11,866 are variables, the kernel's
  order over the dictionaries took 2.15 ms a pass; `variable?` first 1.47; `symbol?` and `variable?` first 1.29; then
  the external symbols, 13,445 of the 18,245 symbols left, before the exports, 764, 0.92. A single
  `shen-jit.symbol-kind` for both tests, 0.92 against 0.93, and `shen.sng?` and `shen.dbl?` last, 0.90, were not
  worth a change. It answers false where the kernel's raises, on an export list that does not end in `()`, and with
  no external symbols, as in an isolate, raises for an export where the kernel's raises for any other symbol: taken,
  as only a symbol that is not a variable can be internal, and reading code in a namespace fails there either way.
  Module loads, medians with what each requires: datalog 88.4 to 68.1 ms (72.4 in the kernel's order), git 155.6 to
  138.8, json 93.0 to 82.6, grammar 77.5 to 67.5, regex 65.3 to 55.1, codec 38.1 to 36.7, http 68.7 to 61.1; the
  kernel suite, which reads no namespace, 187-192 to 186-188 ms. `tests/overrides.shen` runs both beside the kernel's
  over system lists that extend the last, drop from it, are short, do not end in `()`, hold other values or are an
  equal copy, and with none; a planted bug in each of five places fails it.
  - **Rejected: a flag in the symbol,** 0.91 ms a pass in a replay, against 1.11: symbols are shared by every isolate
    and property vectors are not, so a `systemf` in one would show in all. A property on each system symbol, 0.97,
    would need every writer of the list hooked. A change to the kernel was left out by its owner, as other ports
    share it.
  - **Not done: `shen.undefined-f?`,** which looks in the same list but only for a call to a name with no arity, and
    does not show in a profile of loading datalog.
- **Rejected: `shen.factor-selectors-h` with cheaper walks** (2026-12-05, Apple M3 Max, against the build before,
  seven alternating rounds). A reload of datalog's source, after what it requires, takes 44 ms: the reader 7.4,
  namespace expansion 3.6, macro expansion 5.9, arities, types and applications 2.2, compiling rules to KLambda about
  6, factorising 4.6, lowering 11.6, installing 2.6. For each pattern test the kernel's factoriser counts each
  selector over all the code under the test with `occurrences`, then puts a variable in its place with `subst`,
  comparing every node with `=`: 70% of its time, and the longest tenth of datalog's 669 definitions took 76% of it.
  An override that compared a node whole only where its head is the selector's, and counted no further than two, made
  the same code with the same gensyms, over 5,838 definitions of the libraries and 288 of the kernel's sources, and
  took a pass over datalog's definitions from 4.5 to 1.87 ms; the head test alone gave 2.65, and `subst` keeping what
  did not change added nothing (1.82). Module loads, medians with what each requires: datalog 66.8 to 64.1 ms, git
  137.8 to 137.3, json 81.8 to 80.7, grammar 66.3 to 65.1, regex 54.4 to 53.7, codec 36.4 to 35.7, http 60.7 to 59.8;
  the kernel suite 183-188 ms on both. Too little for overriding the kernel's factoriser.
  - **Rejected: a macro walk that keeps unchanged forms.** The kernel's `macroexpand` walks every form once per
    macro, six with datalog loaded, rebuilding it, and compares the result whole with `=`, so expanding code already
    expanded costs the same 5.9 ms. Handing back the form itself where nothing changed makes that comparison
    immediate, but a pass took 5.5 to 5.1 ms: the cost is the macros called at each node.
  - **Not done: the lowerer's repeated walks.** Lowering costs 0.07 to 0.3 µs a cons, nearly linear in a definition's
    size, and its profile is flat: the collector 16%, `norm` 8%, `occurs?` 8%, the freeze analysis 12%, `map` 7%.
    Each let-bound freeze has its body walked by `frozen-uses` and `frozen-binds?`, and again by `thaws`, and `share`
    walks a pattern chain's then-branch once for each variable the chain binds. Merging them might save 1 to 2 ms of
    datalog's 44, not measured.

- **Strings as the source of byte reads and writes** (2026-12-11, macOS arm64, against c25f5948).
  `pr` passes the string directly to `shen-jit.write-bytes` and `shen.str->bytes` reads it backwards
  with `shen-jit.u8`. As hosts running the same stage 0 sources, the original and changed executables
  wrote the same 48 files in 114.7 and 100.4 ms respectively. The whole command took 265.4 and
  250.9 ms (medians of eight alternating runs). The build still uses the pinned host. Converting a
  line to a byte list 100,000 times took 8.9 to 8.1 ms. Parsing 25,000 expressions hardly changed
  at 76.9 and 76.4 ms.

### Building short list results directly (2026-12-13)

The kernel's `map` and `remove` accumulate a list backwards and then
`reverse` copies it. Build up to 64 pairs directly, two per pending call.
Limiting this to 32 calls bounds stack use on long lists. The mapping
function runs before descending, so calls and errors stay in input order.
The tail loop also maps two at a time. Leaving that loop alone cost 10%
on a 4,096-element map on x86-64. With `remove`, hand the suffix to the
original helper at the first match. Continuing the prefix loop through
matches cost 14% on arm64 with 128 matches followed by one kept element.
Unrolling `reverse` itself saved no pairs and slowed several short cases.

Medians of nine shuffled runs in fresh processes on an M3 Max running
macOS and a Ryzen Linux VM. Each timed process incremented numbers with
`map` or removed zero and summed the first elements of the results.
The input was built once. Calls per run were the smaller of four million
and 24 million divided by the listed length, rounded down. For the
matching case a single nonzero value followed the zeroes.

| Workload | arm64 CPU (ms) | x86-64 CPU (ms) |
| --- | ---: | ---: |
| Map 1 | 32.0 → 27.6 | 44.4 → 33.6 |
| Map 8 | 91.0 → 75.7 | 105.8 → 98.0 |
| Map 32 | 117.9 → 74.6 | 96.5 → 92.1 |
| Map 4,096 | 101.2 → 73.7 | 94.1 → 89.5 |
| Remove, 32 with no match | 58.9 → 59.3 | 82.3 → 66.4 |
| Remove, 4,096 with no match | 60.5 → 61.2 | 81.4 → 81.2 |
| Remove, 8 matches | 45.9 → 47.4 | 52.8 → 56.0 |
| Remove, 128 matches | 39.2 → 39.6 | 36.7 → 37.0 |

With a separate allocation probe, the JIT-only change map allocated
670 MiB of small objects, down from 713 MiB. The full map went from 841
to 794 MiB. The savings came from pairs. Both reports matched byte for
byte. Five timed runs per build gave little change in CPU time or peak
RSS overall. The macOS development image grew by 960 bytes.

### Macro, compiler and list traversal trials (2026-12-13)

Tried walking the children of a source form directly, with the same
left-to-right calls and bounded recursion as `map`. A second version
reused a pair when both its head and its tail were unchanged. On a
file containing 40,000 copies of `(f x y)`, sharing reduced peak RSS
from 41 to 31 MiB on arm64 macOS and from 38 to 28 MiB on x86-64
Linux. But a macro using `shen-jit.same?` to compare its argument with
the original list returned true where the kernel returns false.

Keeping fresh lists saved about 2 MiB reading the Datalog source on
arm64. There was little benefit when loading the whole module. Also
tried folding counts and unions directly over the children of compiler
nodes, avoiding the list of intermediate results. In seven shuffled
runs building `depends` closed, CPU went from 130 to 129 ms on arm64
and 163 to 162 ms on x86-64 with the compiler change. Neither fresh-list
walker changed that build time by as much as 2% on either machine.

Two C primitives tried writing the result of `remove` or `reverse`
directly into free space. They left the heap pointer alone and retried
in Shen if space ran out. Medians of five shuffled runs, about four
million input elements per process, including startup.

| Workload | arm64 CPU (ms) | x86-64 CPU (ms) |
| --- | ---: | ---: |
| Remove, 4 with no match | 18.4 → 24.8 | 21.8 → 26.9 |
| Remove, 4,096 with no match | 17.1 → 17.7 | 22.3 → 19.9 |
| Reverse, 4 | 14.5 → 15.2 | 17.0 → 19.9 |
| Reverse, 4,096 | 12.4 → 14.0 | 14.9 → 16.7 |

Neither primitive helped both change maps. The full map used about
10–13 MiB more peak RSS with the new `remove`. Kept the existing
walkers and list operations. The [change map](change-map.md) could
avoid repeated calls to `remove` in the first place.

### Source macro traversal (2026-12-14)

Revisited the fresh-list walker after sampling allocation during source reading.
Of 136 samples in `map-prefix` across three collection intervals, 108 came through
`shen.source-macro-walk`. The kernel creates a callback capturing the macro and
handler list for every list it visits. With handlers registered the port now calls
the macro directly on atoms, visits up to 32 children in order and leaves any
remaining tail to `map`. Each ordinary list is still fresh. Registered forms
remain opaque and keep their identity. An empty registry still selects `shen.walk`.

Compared with the kernel walker after the lowerer's direct use counts. Medians of
25 pairs in random order, including startup, on an M3 Max running macOS and a
Ryzen 5 5600X running Linux in a VM. The first row reads the file and counts
its forms. The others load the module and evaluate `(+ 1 2)`. A separate arm64
build estimated small-object allocation as in “Counting uses during lowering”.

| Workload | Allocated (MiB) | arm64 CPU (ms) | x86-64 CPU (ms) |
| --- | ---: | ---: | ---: |
| Read Datalog | 13.25 → 11.13 | 21.5 → 20.9 | 24.6 → 24.2 |
| Datalog | 58.35 → 54.17 | 68.1 → 67.4 | 81.8 → 80.8 |
| HTTP | 64.22 → 60.61 | 61.9 → 60.7 | 79.7 → 78.0 |
| Git | 158.80 → 143.71 | 131.6 → 126.7 | 169.0 → 164.0 |

Reading Datalog reduced median peak RSS from 18.8 to 16.7 MiB on arm64 and
20.4 to 18.1 MiB on x86-64. Peak RSS for whole modules varied between runs,
particularly for Git. The main gain is less temporary allocation. The macOS
image grew by 360 bytes. The override tests compare the kernel and port on
both sides of the cutoff, improper tails, errors and a 100,000-element list.
A separate callback records visit order and checks list identity.

### Substitution and tail calls to frozen expressions (2026-12-14)

After the source macro change, `shen.beta` still accounted for 94 of 863 allocation
samples while loading Datalog on the M3 Max. It now substitutes directly through
32 children before handing the rest to `map`. Matching a whole form still takes
precedence over shadowing. A matching lambda stays intact, and a matching let
keeps its body while substituting in the value. The override tests cover those
identities, malformed forms, improper tails and a list of 100,000 elements.

The emitter used to build a list of children paired with tail-position flags,
then walk it to count tail calls to a frozen expression. It now checks the children
directly and stops at the first invalid use. A non-tail child can only invalidate
the count or contribute zero. Only the lowerer's own generated files changed in
this step. Both bootstrap hosts agreed.

Estimated MiB allocated in the small-object area, summing use at collection
boundaries every 8,191 words on macOS arm64. Each load includes startup and
evaluating `(+ 1 2)`. The last column includes both changes.

| Module | After source macro change | With direct substitution | With direct tail checks |
| --- | ---: | ---: | ---: |
| Datalog | 54.22 | 48.21 | 46.30 |
| HTTP | 60.65 | 55.38 | 54.74 |
| Git | 143.74 | 132.14 | 131.32 |

Substitution alone saved about 1–2% of CPU time on these loads in 25 shuffled
pairs. The tail checks made little difference to CPU time in 13 pairs. Together
they added 268 bytes to the development image.

Two other trials stopped here. Passing a count and a flag together to combine
`frozen-uses` and `frozen-binds?` saved no allocation. Looking up each symbol
in the pattern bindings instead of walking the branch once per binding also
saved none. In 13 shuffled rounds, median CPU time for a closed build of
`depends` went from 124.4 ms with direct substitution to 125.6 and 126.2 ms
respectively. Kept the existing walks.

## Prolog

- **THORN property tests and benchmark continuity** (2026-12-17,
  Apple M5 macOS arm64, against `dd1ca99`). Moving the test setup and
  changing its caller invalidated both recorded performance histories.
  Restoring the original inputs restored the harness hash beginning
  `9cf7283f` with the recorded kernel. Kernel changes still require a
  new series. The generator now creates an exclusive output directory
  and gives each invocation its own proof directory. Previously a
  one-trial run could overwrite `p1.shen` and remove `work/proof-original`.

  Added a four-vertex reachability oracle to the choice-stream tests.
  Three passes over the edges cover every simple path. Disabling edge
  propagation in a local copy failed on seed 1, trial 2, with a single
  edge from d to a. Replaying the saved example reproduced the failure.
  The three 24-trial samples exercised cache hits on 8, 5 and 4 inputs
  respectively, including one exhaustion in the small-memory sample.

- **Aggressive non-Horn probes** (2026-12-17, Apple M5 macOS arm64,
  against `a286360`). With `(thorn.memo.configure 0 true auto)`, draw
  5,499 of `thorn_generate.py` (seed 1, counting discarded inputs) made
  8,190 probes without a hit on its last query. The arguments grow as
  the rule recurses. Reuse the automatic 64-probe sample, accepting even
  a cheap late hit in aggressive mode. This left 316 probes and the same
  434,369 inferences. A trial with 1,024 probes still built all 458 keys
  on draw 9,325. The shorter sample built 177.

  Median fresh process CPU in ms over five alternating rounds, including
  problem loading, with stock THORN saved after setup. The review did
  not identify its input. These are separately reproduced slow cases.

  | Seed 1 draw | Previous | Short sample | Prepared stock |
  | --- | ---: | ---: | ---: |
  | 5,499 | 364 | 27 | 31 |
  | 5,499 at depth 13 | 1,720 | 37 | 46 |
  | 3,258 | 67 | 38 | 47 |
  | 9,325 | 128 | 41 | 36 |

  Draw 122 kept all 4,767 hits on its last query (96 to 93 ms for
  the problem). The non-Horn stress workload took 63 and 60 ms.
  The Horn stress workload went from 1.87 to 1.90 s over eight
  alternating rounds on a busy host (individual runs 1.56 to 2.07 s).
  The Horn lookup path is unchanged.

- **THORN scan fallback and cache depth** (2026-12-17, Apple M5 macOS
  arm64, against `89245d7`). Mixed clause shapes could ask to track
  `thorn.scan.shape` before the compiler caught the error. An explicit
  error takes the same fallback silently. The depth-two example still
  leaves `[p a]` unproved after 49 inferences.

  The non-Horn stress database installed with 300 slots gets an estimate
  of 252 slots for budget zero. Grow the vector to 1,000 before searching
  and both budgets zero and one pass the space check. At offset 12 the
  keys start with 0 and 12 respectively. Removing the depth check gives
  0 twice. Check the keys on misses because an unsafe key can go unused.
  Removing the space check separately changed the 37-slot trace from
  3,358 to 5,087 inferences. Dropping the Horn offset hid the 30-slot
  exhaustion.

- **Skip the depth pass over facts** (2026-12-15, Apple M5 macOS
  arm64, kernel 43.9). On Groups, a database-only run without pruning
  took 204 million instructions against 213 million with it. Walking
  just the arguments of each call still left roughly 4% more instructions
  than a prepared stock prover. Instead, track whether any clause has
  a body while compiling the groups. Without bodies or rewriting, the
  general predicate compiler can keep the original tail.

  In 61 shuffled rounds against a prepared stock image on the same
  runtime, with zero and nine unrelated definitions, median paired
  process CPU changed from 2.5% and 4.7% more (`a452c8b`) to 1.9% and
  1.7% less. The host was busy. The 23rd and 39th ratios out of 61
  spanned 0.950–1.012 and 0.939–1.016. Instruction counts went from
  4.0% and 4.3% more to 4.3% and 3.9% less. Final proof files and
  inference counts agreed at the end of each run.

  Separate the standalone builder from search specialization, guard
  against nested queries and database replacement during optimized
  searches, and run both proof audits and 100 generated comparisons
  on every release platform in CI.

- **Share cached non-Horn failures when there is room** (2026-12-15,
  Apple M5 macOS arm64, kernel 43.9). Requiring the same free variable
  offset everywhere protects the exhaustion trace but splits equivalent
  searches. In 21 shuffled runs of the cached non-Horn stress case,
  median search CPU was 38.1 ms with exact offsets (`f9b3bdd`), 28.1 ms
  accepting a stored failure with less free space than the caller,
  19.2 ms ignoring offsets (`e2e8557`) and 14.5 ms sharing only when a
  bound on live variables fits. Process CPU fell from 64.9 to 41.3 ms
  against exact offsets. Ignoring offsets at depth eight with 37 slots
  changed 3358 inferences to 5087. Keep exact offsets near exhaustion
  and for rewriting. The default uncached search skips the analysis.

- **Allow hypothesis-only names in THORN queries** (2026-12-15,
  Apple M5 macOS arm64, kernel 43.9, compared with `dd30b8e`).
  A predicate absent from the database goes through the hypothesis
  clause of iterative deepening. Keep the other predicates eligible
  for specialization. Still require validated definitions and arities
  for all recorded names, including those in discarded tautologies.
  Keep axiom validation separate.

  On SYN548+1 two names occur only in the query. In 21 randomized
  rounds at depth four the prototype took 9.91 ms inside search
  against 13.97 ms previously and 12.26 ms stock, all at 953,880
  inferences. Only two of the 25 external problems changed eligibility.
  Across 22 complete cases search saved 2.1% against the previous
  revision. The prototype called the kernel's undefined predicate
  check. The final guard reads the same predicate list directly.

  Of 100 additional inputs screened for query-only symbols, 52 became
  eligible. Take the first three per domain where available. At depth
  three and two seconds per process, four of the six timed out on
  all three engines in seven rounds. SYN550+1 at 48,604,949 inferences
  saved 30.4% in search against the previous revision and 26.3%
  against stock. KRS168+1 proved in 1,276 inferences with no clear
  gain against the previous revision. Do not generalize those timings
  to the incomplete cases.

- **Share the rewrite fallback across THORN predicates** (2026-12-15,
  Apple M5 macOS arm64, kernel 43.9, against `e34afb6`). Leave the
  depth cut before argument construction. Pass the list of subterms
  once to the index and reuse it when THORN must try an equation.
  Proving `[p b]` from `[p a]` and `[a = b]` now calls `subterms`
  twice including replay, down from three calls, at 143 inferences.
  The prepared executable on the same host shrank by 2,812 bytes.
  Binding the list locally still duplicated the fallback in each
  predicate. In 17 randomized rounds this cost 3.3% over stock in
  Groups search. Removing forwarding lambdas instead cost 5.6%.

  Even predicates with rewriting turned off compile the guarded
  fallback on first use. In 15 randomized rounds each with zero and
  nine unrelated definitions, sharing it saved 4.6% and 4.3% inside
  Groups against stock. Lists cost 0.8% and 2.5% more, with both
  intervals extending above 3%. Across nine short files the geometric
  mean search savings against `e34afb6` were 2.6% and 1.4%.

  In seven rounds the eight bundled files saved 46.2% process CPU
  and 32.3% search CPU against stock. Against `e34afb6` they saved
  0.4% and 0.8%. Tarski dreammachine saved 5.1% process CPU against
  that revision with virtually unchanged instruction counts. Horn and
  non-Horn stress cost 1.4% and 2.0% more, with wide ranges in both
  directions. Against stock the paired medians were 2.037× and 1.997×.
  On 22 complete files of the 25-domain panel, search saved 0.14%
  over `e34afb6`. Three had timeouts. These results support sharing
  the code for the short files, with no clear gain on long searches.

- **Measure larger THORN databases and keep direct dispatch**
  (2026-12-15, Apple M5 macOS arm64, kernel 43.9, `c55aaf5` against
  stock 0.20). Seven randomized rounds through the Shen-TPTP driver
  at depth 7, with caching off and the executable already built, gave
  median paired process speedups of 1.63× and 2.39× on AGT005+1 and
  +2 and 1.47× on CSR060+1. On AGT005+2 peak memory fell from 2044
  to 237 MiB. The 365-inference query itself took 5.96 ms against
  5.49 ms. In a separate seven pairs the first query cost 2% more
  and the next twenty together cost 11.7% less. Collecting before
  the first query did not remove the difference. Disabling direct
  dispatch cut native code for `thorn.running-F` from 22,644 to
  2,376 bytes but gave no clear first-query gain in seven noisy
  triples. In one build-only trial CSR060+3 (8,005 axioms) fit
  in 1,867 MiB while stock crossed the 4 GiB watchdog limit.

- **Rename THORN rule variables in one traversal** (2026-12-15,
  Apple M5 macOS arm64, kernel 43.9). The Shen-TPTP compilation study
  suggested looking at repeated substitutions in the generated Prolog
  rules. Skipping renaming entirely can change the names in proofs.
  Instead use one environment and allocate names in kernel order.
  Compare the entire lowered definition and the final name counter
  with the kernel. An instrumented build agreed on the eight bundled
  files and nine additional files. Keep the existing check for an
  already shared prefix. Removing it at zero capacity made a unary
  Horn fact and rule enter the debugger on a second split.

  Ran stock, `11a04c2` and this change in randomized order for seven
  rounds at depth four, with a two-second process budget. Took one
  problem per domain from Shen-TPTP's small standalone FOF inputs
  with one conjecture and 1–32 premises. Of 25 problems, ALG030+1
  and LCL657+1.010 always timed out and ITP004+1 timed out once on
  stock. On the 22 complete problems the geometric mean of paired
  median CPU ratios gave 12.30% less database build time, 7.98%
  less process CPU and 0.27% less search time than `11a04c2`.
  Against stock the build still cost 5.45% more, search saved 1.06%
  and the whole process saved 31.54%. The prepared executable grew
  by 12,192 bytes to 4,070,156. The parser and driver were the same
  for each run. A bounded failure to prove counts as a completed
  search, with its status and inference count checked.

- **Keep the general THORN proof replay path** (2026-12-15, Apple M5
  macOS arm64, kernel 43.9, against `11a04c2`). A string-labelled proof
  cannot unify with the hypothesis label. With no hypotheses the
  timeout, depth and loop clauses together cost three inferences.
  Bypassing the other work saved 7.2% inside Lists in 13 pairs,
  but on a separate seven-round run of the above panel, 23 complete
  problems saved only 0.09% process CPU and cost 0.02% more in search.
  The extra branch was not worth keeping. A single fallback in the
  dispatcher saved 0.6% inside Lists in 13 pairs. Extending the unary
  first-child depth check to all arities cost 1.2% there. Neither
  change showed a consistent gain across the short workloads.

- **Keep closed THORN queries eligible after dispatch through fn**
  (2026-12-15, busy Apple M5 macOS arm64, kernel 43.8). Closed images
  discard lambda forms. Above 16 predicates the first search uses
  `fn` and creates a new form, which the next query mistook for a user
  replacement. Eager restoration (841c785) changed a goal inspecting
  the property from proved in 36 inferences to unproved in 301. Rejected
  it. Record a new form only when computed dispatch needs it, and check
  arity as well as definition and form. The same goal again takes 36
  inferences. On non-Horn stress plus 17 facts, repeating the second goal
  four times at depth 10 with `--closed --cache`, 15 alternating pairs
  against packaged `b0ac637` gave 10.03 vs 2.68 ms median CPU for queries
  two through four together (4.28× median paired speedup). All 120
  queries charged 155,703 inferences each. On 17 closed default fact
  queries over 17 predicates, the earlier version won 8 of 11 pairs
  for both a repeated goal (2.36 vs 2.63 ms total inner time) and
  distinct goals (3.55 vs 3.89 ms). The guard scans all entries on
  each eligible query and refreshes the list once per newly used name.
  The old guard could quit early after the first query.

- **Keep the THORN hypothesis scan and sign checks** (2026-12-15,
  Apple M5 macOS arm64, kernel 43.8, packaged `b0ac637`). In two
  exploratory pairs on non-Horn stress, skipping a clause early when
  its sign differed saved 1.25% of instructions. Two other sign tests
  cost 0.39% and 2.74% more. In seven randomized pairs the early skip
  cost 4.0% more whole-process CPU on Dreadbury, losing every pair.
  It saved 1.0% on Meaning.

  Splitting the hypothesis walk into separate tail calls for matching
  and nonmatching rows saved 1.71% of instructions on non-Horn stress.
  Paired CPU savings against the package ranged from −13.5% to +30.1%
  with a median of 3.9%. Median CPU savings on Meaning were 0.38%
  and Dreadbury cost 2.0% more. Neither change justified another
  generated check or splitting the recursion.

  Two seven-pair runs of the unchanged package against source THORN
  on the same host gave median speedups of 1.944× and 2.044× on
  non-Horn stress. The combined median was 1.982×. Seven of 14 CPU
  ratios reached 2×, though all 14 instruction ratios exceeded 2×.
  The eight bundled files saved 41.8% of CPU by geometric mean and
  31.5% inside search. With 31 pairs, first searches on Lineage and
  Lists cost 3.2% and 5.0% more by paired median while whole-process
  CPU fell 51.2% and 51.4%. The intervals for both inner medians
  straddled the 3% regression threshold.

- **Package the prepared THORN prover** (2026-12-15, Apple M5 macOS
  arm64, with the prover from `fa2b07d`, against the archive script at `81e4c98`). Stage the kernel’s
  two THORN sources and license in the source tarball. With no kernel
  checkout or bootstrap host, build the separate prover after stripping
  the base executable. A second make reused it. Touching THORN20.shen
  rebuilt it. The packaged source loader, full program and closed program
  each proved a fact in 36 inferences. With identical binaries and guide
  for the 836 common files, the archive grew from 3,333,655 to 4,383,102
  bytes. The additions were the 3,883,942-byte prover and its license.
  Leave the base executable, plain make and make install unchanged.

- **Share THORN predicate entry and fact proof code** (2026-12-15, Apple
  M5 macOS arm64, development builds from `fa2b07d` against stock with
  the same kernel). Generate the fallback from the kernel's clauses.
  Keep proof replay on that path. Share after lowering, since sharing
  earlier changed the number of fresh names allocated between compiling
  Schubert's database and its query. Match curried continuations when
  checking the proof slots. Without this step all 17 batch checks in
  the non-Horn stress problem disappeared.

  In 21 randomized pairs per input, a version with shared entry code
  saved 4.5% inside Groups, 5.3% on Paths7 and 7.7% on Paths9. Lineage
  cost 1.6% more. Inlining the entry code instead cost 8.0% on Lineage.
  In seven pairs the shared version saved 50.4% of whole-process CPU on
  non-Horn stress and 50.7% on Horn stress. These trials preceded the
  limit on dispatcher size and the narrower hook on the compiler's map.

  Reject a suspended continuation for the remaining clauses. It added
  5.5% to retired instructions on non-Horn stress in a single comparison
  against the inline version. Bypassing an impossible hypothesis clause
  also proved fragile. Treating a bound proof variable as free gave 37
  inferences instead of 36 for one successful fact. Keep iterative
  deepening unchanged.

  Compiling a direct call per predicate on first use scales poorly.
  With one binary fact per predicate and queries at the beginning,
  middle and end, seven paired runs cost 15% more first-batch CPU at
  64 predicates and 66% more at 192. Limiting direct calls to at most
  16 predicates saved 8% and 16% respectively in the same runs.

- **Prune after literal and structured matches** (2026-12-15, Apple M5
  macOS arm64, seven randomized rounds against `81e4c98` and stock).
  Check the proof slot inside frozen matches as well as lambdas and
  group agreeing literal heads. Both reuse the existing depth, lock and
  ticket checks. Looking only inside continuations saved 7.8% on Horn
  stress and 2.8% on non-Horn in three exploratory pairs. Grouping
  literals alone saved 4.5% on non-Horn and cost 0.2% on Horn.

  Together they saved 8.4% and 5.7% CPU and 5.0% and 5.6% retired
  instructions on the two stresses against `81e4c98`. Paired median
  savings against stock were 51.45% (50.68–53.44%) and 50.55%
  (49.16–51.81%). EC saved 1.7% against the previous prover. L,
  Schubert, Meaning, Groups, Units and Aliases were within 1.1% by
  paired median. All 79 memory limits from 2 to 80 matched the stock
  exhaustion trace at depth five on both stresses in three modes.

- **Preserve Prolog exhaustion in THORN** (2026-12-15, Apple M5 macOS
  arm64, against `895a297` and stock). At depth five on Horn stress,
  9 of 79 vector sizes from 2 to 80 changed the inference count by
  default, 14 with automatic or aggressive caching. Leave the timeout
  and child cuts to the original code without a free slot. A 30-slot
  search still took 663 inferences instead of 297 with caching. Include
  the next free slot in both keys so an earlier failure cannot hide
  exhaustion. Rewriting also needs six free slots. On `[p [f d]]`
  with 13 slots it charged 648 instead of 49.

  Three automatic-cache trials before the rewrite guard compared this
  key with recording the slot alongside the cost and accepting a hit
  with at least as much room. Horn stress took 1.46 and 1.44 seconds
  of median user CPU respectively, against 1.44 before either change.
  Non-Horn stress took 61 and 52 ms against 37. Meaning took 308 and
  301 ms against 258. Keep the simpler key. The depth-six conditional
  equation still took 8,456 inferences but lost its hit. Depth eight
  retains a hit at 37,961. Earlier timings and hit counts predate this fix.

- **Load the THORN optimizer afresh for one problem** (2026-12-15,
  busy Apple M5 macOS arm64, `ffe2fe0` against stock at `387743b`).
  Load setup, optimizer and source in one process without saving an
  image. Seven randomized pairs per file saved 9.3% CPU at the median
  of the eight-file geometric means. Groups cost 35% more and Dreadbury
  40% more. Each retired over 40% more instructions. The last Meaning
  runs overlapped another experiment. Keep the reusable image.

  In a separate seven-pair Groups diagnostic, the first 500 batches
  cost 23% more with the saved prover and 25% more with saved stock.
  Reusing a proof stream still left a 21% penalty in another run.
  Timing 30,000 pairs of unproved queries together without file or
  output operations gave changes from −12.3% to +2.9%. The cause of
  the original slowdown remains uncertain. Extending the general
  scanner to Horn databases still left a 14% median penalty on Groups
  with nine unrelated definitions compiled first.

  Two three-pair stress trials against the prepared prover kept all
  clock reads. Inlining the deadline comparison saved 1.1% and 0.6%
  of instructions on Horn and non-Horn. Horn CPU changes ranged from
  −14% to +22%. Calling the port primitives for temporary variables
  directly instead of through the Prolog helpers gave no consistent
  instruction saving on Horn. Neither trial justified a change.

- **Measure the prepared THORN prover** (2026-12-15, busy Apple M5
  macOS arm64, `ffe2fe0` against `387743b`). Seven alternating rounds
  included one image build and a separate process per bundled file.
  Splitting the build equally saved 37.5% CPU by geometric mean at the
  median round. Charging every file a whole build instead would add
  3.8%. Seven randomized rounds with a prepared image saved 44.4%
  end to end and 31.9% inside the search timers by geometric mean of
  paired median ratios. Horn and non-Horn stress saved 46.4% and 48.1%.
  With automatic caching on both revisions they saved 11.9% and 10.1%
  against `e2e8557`. The default saved 46.7% on Tarski dreammachine.

  A local integration with `4219458` and its kernel saved 35.6% with
  shared preparation, 30.6% in search and 47.4% and 46.8% on the two
  stresses. Each host agreed with its own stock reference on 11,000
  generated inputs in four modes. The two runs used different seeds.
  Neither host reached twice stock speed on either stress by default.

  Keep the short-query costs visible. In seven pairs of 500 warm Groups
  query batches on the original host, the internal timer rose from
  12.4 to 14.9 microseconds per batch at the median. Preloading stock
  alone took 15.2. Shifting the code by nine definitions left a similar
  loss. Running the source in a fresh process still saved 55.4%.

  Reject three experiments. Binding a fresh hypothesis variable directly
  saved 2.3% on Horn stress but cost 4.3% on EC and 5.7% on L in three
  paired rounds. Using the general scan for every Horn predicate cut
  a link and alias problem from 3.59 to 2.20 seconds, but raised Horn
  stress from 4.97 to 5.36 seconds. Disabling the timeout check saved
  18.4% and 9.7% on the stresses in seven pairs but changed the semantics
  of a finite deadline.

- **Separate search eligibility from the equation index** (2026-12-15,
  busy Apple M5 macOS arm64). Tarski dreammachine exposed a difference
  in heap growth during database compilation. Before any query, stock
  reached 44,416 KiB, preloaded stock 33,730 and `b35bd3b` 32,768.
  Leave the runtime alone. Conditional equations exclude the shortcut
  based on a complete list of equation facts, but the depth and
  hypothesis checks remain applicable. Count equality occurrences when
  installing the index and decline that shortcut if any are unaccounted
  for. Without this guard a single disjunction at depth two charged 86
  inferences instead of 90.

  In seven randomized rounds against stock `387743b` on the same
  standard library host, the prototype saved 46.9% median paired CPU
  (37.2–51.1%) and 42.5% retired instructions on this file. Automatic
  failure caching saved 99.3% CPU. Median CPU was 19.60 s stock,
  10.18 s default and 0.140 s cached. Tarski informed this change and
  is no longer independent evidence. The exploratory equation generator
  matched stock on 600 problems including 153 with aggressive hits.

- **Share depth pruning and walk hypotheses once** (2026-12-15, busy
  Apple M5 macOS arm64). In seven randomized comparisons against
  `f9d3e2f`, median paired child CPU fell 8.6% on Horn stress and
  11.3% on Meaning but rose 9.6% on Schubert. Relative to stock
  (`387743b`), savings were 47.5%, 70.6% and 31.3% respectively.
  Reusing the depth test for Horn rules and replacing separate
  hypothesis scans removed 37 lines from the prover.

  An earlier attempt to resume the prefix after checking depth moved
  generated names. Its corrected version reduced non-Horn stress from
  5.61 to 5.08 s in exploratory runs. A single walk with deferred
  accounting did better (5.77 to 4.57 s in a separate comparison).
  Charging a recursive clause after the first loop gave 99 inferences
  instead of 98. A continuation locking the quiet display clause left
  the lock closed with 9 instead of 13 inferences. Keep both regressions
  and compare bindings and lock state directly with stock.

- **Qualify the THORN query guard** (2026-12-15, busy Apple M5 macOS
  arm64, `91cd911` against stock at `387743b`, same standard library
  host). In seven alternating rounds build one optional image and run
  the eight source files in separate processes. Median total child CPU
  fell 55.9%. Splitting preparation equally between those files, the
  median round used 35.4% less CPU by geometric mean. Charging each file
  the entire preparation instead would cost 10.1% more by this measure.

  In a separate seven-round randomized rotation with the image already
  built, the geometric mean of median paired search-time ratios was
  0.677 across all eight problems. Child CPU for Horn and non-Horn
  stress fell 40.7% and 35.1% respectively with caching off. This did
  not settle all regressions. Tarski dreammachine cost 4.5% more CPU
  in a rotation, 2.1% more in a second alternating run. In a profile,
  stock grew its semispace to 44,119 KiB and collected 2,163 times,
  the prepared prover stayed at 32,768 KiB and collected 2,988 times.

  The expanded differential driver ran 8,000 seeds from 230000, 2,000
  from 789321 and 500 from 990000. All 13,124 queries agreed with stock
  in default, explicit zero, automatic and aggressive modes. The last
  two reported hits on 1,538 and 1,833 inputs. These runs included
  10,458 distinct source texts. Both proof audits passed.

- **Guard THORN scans before building arguments** (2026-12-15, busy
  Apple M5 macOS arm64, compared with 847484d). With an ineligible
  database the non-Horn prefix could still construct the argument list,
  read the clock and attempt a scan. Move the query check into generated
  code ahead of the call. On the Tarski dreammachine file this reduced
  instructions from 355.4 to 347.6 G and 355.0 to 350.5 G in two
  alternating pairs. CPU seconds were 28.08 to 26.42 and 27.23 to
  27.54, inconclusive. A throwing scan now goes unused on the discarded
  predicate example. Previously the audit exposed the exception.

  **Not taken** in the same comparison, moving a Horn child cut before
  construction of the frozen continuation. Three alternating runs
  reduced median instructions on EC by 1.1%, L by 2.5% and Horn stress
  by 4.2%. Median CPU ms went from 151 to 181 on EC, 152 to 140 on L
  and 6342 to 5758 on stress. No consistent time gain on the kernel
  problems under that load.

- **Separate THORN specialization from failure reuse** (2026-12-15,
  Apple M5 macOS arm64 under load, against the stock standard library
  host on the same build). The old zero-capacity guard removed dormant
  checks but also kept validated queries from skipping work. Instead
  let the query guard enable rule shortcuts without installing lookup
  wrappers or allocating a table. Explicit zero capacity uses the
  original database compiler, so the unspecialized path remains testable.

  In a single exploratory run, removing the wrappers from automatic
  mode while keeping its rule expansion and empty dictionary took
  4.53 CPU seconds on the Horn stress case against 8.08 stock and
  8.76 at 792f8ab. On the non-Horn case it took 6.44 against 10.18
  and 8.66. Automatic caching took 1.92 and 0.073 respectively.
  These runs include source loading with a prepared prover and exclude
  building that prover. They motivated the change, not a speed guarantee.
  The differential check now covers binary relations, aliasing, equality,
  quantifiers and replacement databases as well as unary searches.

- **Check THORN compilation and proof comparisons** (2026-12-15, Apple M5,
  macOS arm64, compared with `e2e8557`). Closed builds used to declare
  dispatch targets for names left over from discarded tautologies. Skip
  names without a function binding. The discarded-`q` example now leaves
  `[p a]` unproved with an empty proof and 565 inferences in full and
  closed executables, with caching off and on. Reject nested queries in
  the deferred suffix and check again for a readable output after setup
  so the executable cannot overwrite a file the problem just wrote.

  The proof checker used to accept a shift from a literal `c1` to `c2`.
  Require exact bytes for fixtures with ambiguous names. Verified this
  with six proofs using the constants `c1`, `c2`, `f1`, `f2`, `x1` and
  `x2`. Both audits passed the 38 bundled queries in applicable modes.

  A separate generator compared seeds 0–9,999 at depths 3–7 against a
  saved stock prover. All 10,000 matched the verdict, inference count,
  unproved goal and exact proof bytes in default, automatic and aggressive
  modes. Automatic caching hit in 1,122 cases and aggressive caching in
  1,394. The driver at `792f8ab` in `tests/bench/thorn_differential.py`
  reproduces the same 10,000 inputs. This sample covers small unary predicates and
  ground queries, without equality rewriting.


- **Omit Horn cache checks at zero capacity** (2026-12-15, Apple M5,
  macOS arm64). On the single-predicate Horn case from PR 28, the
  default expansion at `e2e8557` emitted one call to `thorn.memo.skip?`
  and 13 references to the cache in `p`. Gate `thorn.memo.share` on
  positive capacity so the default emits none. Automatic caching retains
  both counts. In three rotating runs, median child CPU was 7.451 s
  stock, 7.865 s before and 7.593 s after. All left `[p b]` unproved
  after 429,736,103 inferences with an empty proof. The case now runs
  alongside the non-Horn database under `--search-stress`.

- **Keep speculative THORN scans with the opt-in cache** (2026-12-14,
  Apple M5 macOS arm64, stock and PR head `6e03943`). A generated
  non-Horn database from the PR review exposed an uncached search
  slowdown. The old image took about 8.0 s of child CPU against 7.2–7.4 s
  for stock. Instrumented separately, the prefix scan ran 23,131,922
  times and fell back on 23,118,138 calls (99.94%). It checked hypotheses
  before returning to the ordinary hypothesis and loop clauses.
  Removing dormant cache guards and unused argument lists alone took
  7.76 s in one run. Keep the inlined depth cut in the default expansion
  and emit the speculative scan and rule guards only after cache opt-in.
  In three alternating CPU runs, medians were 7.286 s stock and 7.142 s
  with the new default. All four verdicts and counts matched, including
  544,553,995 and 138,178,613 inferences for the two long queries.
  The workload runs under `thorn_compile.py --search-stress --cpu`.
  An exploratory source run of Steamroller took 124 ms stock, 89 ms with
  the old default and 107 ms with depth-only expansion.

  Non-Horn cache installation now checks for predicates that THORN
  recorded before discarding tautologies. If one has no compiled
  definition, the database loads and runs without a cache. The review
  fixture gives 565 inferences and an empty proof in stock, automatic
  cache mode and aggressive cache mode.

- **Make THORN failure caching opt-in** (2026-12-14, Apple M5 macOS
  arm64, following PR #28 review). Keep rule specialization and prepared
  executables available by default. Tizoc's five alternating rounds on
  macOS arm64 measured median closed-launch CPU ms of 46.7 without caching
  and 13.9 with it for Steamroller, against 162.6 with stock THORN. For
  Meaning the medians were 658.4, 231.1 and 2541.2 respectively. The
  earlier specialized measurements below used caching. Add `--cache`
  to the benchmark command to select that mode with the new image.

  The audit compares each mode with stock and allows an independent offset
  per generated name prefix. On the seventh Tarski dreammachine proof,
  the original specialized source prover shifted `c` by 1735 and `f`
  by 1734. It agreed on all seven inference counts. A synthetic Horn
  predicate closes the lock before returning false without invoking its
  continuation. The miss leaves the table empty. Deleting the return-time
  guard stores one entry.

- **Recheck the corrected prover** (2026-12-14, busy Apple M5 macOS
  arm64, 7634a6b against the standard library host on bd593ee).
  All 38 queries matched in the audit. Four rotating rounds with
  `python3 -B tests/bench/thorn_compile.py --cpu --rounds 4` gave
  the following median fresh process CPU ms, excluding preparation.
  The specialized source column includes automatic failure caching.

  | Problem | Stock | Specialized source | Full | Closed |
  | --- | ---: | ---: | ---: | ---: |
  | pelletier | 42.6 | 16.51 | 15.94 | — |
  | set | 176.99 | 145.5 | 26.33 | 21.57 |
  | L | 134.03 | 42.66 | 13.85 | 11.93 |
  | schubert | 140.29 | 60.65 | 16.63 | 14.71 |
  | ec | 225.16 | 52.13 | 40.05 | 29.44 |
  | groups | 43.85 | 19.01 | 7.56 | 5.23 |
  | dreadbury | 48.53 | 27.63 | 7.46 | 4.39 |
  | meaning | 2242.05 | 295.39 | 215.27 | 213.88 |

- **Preserve the child depth cut in the Horn shortcut** (2026-12-14,
  busy Apple M5 macOS arm64, against 8b59aee). THORN's depth clause
  cuts in both paths. Share the timeout ticket and child lock update.
  With failure caching on and off EC took 4,144,451 logical inferences
  with stride two and Schubert took 5,088,693 on the non-Horn path.
  Check both paths activate and compare fresh proofs. Also check
  diagnostics, aliases of the input and a deferred cases macro.
  The 38-query audit matched. Earlier measurements below predate this
  correction. The specialized source column includes failure caching.

- **Measure the standalone THORN branch against 46a4083** (2026-12-14,
  busy Apple M5 macOS arm64, 2b27280 on bd593ee). Built stlib from a
  git archive of 46a4083 using the same kernel and bootstrap. Its
  check-generated passed. Run tests/bench/thorn_compile.py with
  `--baseline PATH` to that stlib, first with `--audit` and then with
  `--cpu --rounds 4`. All 38 query results matched in supported modes.
  Median child CPU ms per fresh process, excluding preparation. The
  last two columns are single measurements for the closed build.

  | Problem | 46a4083 | Specialized reading source | Full | Closed | Build ms | Bytes |
  | --- | ---: | ---: | ---: | ---: | ---: | ---: |
  | pelletier | 53.52 | 18.85 | 16.35 | — | — | — |
  | set | 268.17 | 170.96 | 36.06 | 27.1 | 201.8 | 1083736 |
  | L | 171.5 | 56.25 | 18.44 | 17.12 | 63.67 | 714096 |
  | schubert | 168.5 | 65.2 | 17.02 | 13.46 | 101.84 | 862432 |
  | ec | 179.07 | 39.27 | 27.21 | 24.43 | 31.19 | 643620 |
  | groups | 44.88 | 15.55 | 6.69 | 4.91 | 18.4 | 629796 |
  | dreadbury | 44.14 | 21.79 | 6.58 | 4.04 | 30.2 | 715308 |
  | meaning | 2315.91 | 304.02 | 223.26 | 211.62 | 115.86 | 1024660 |

  Equal-weight geometric mean speedups were 3.03× reading source
  and 7.16× full across eight files. Closed reached 9.99× across
  seven, excluding Pelletier which has no database. These compare
  complete configurations, including the runtime revision change.
  Separate single launches with /usr/bin/time -l gave 2.978 to 0.182
  billion retired instructions and 49.2 to 21.2 MiB maximum RSS for
  Schubert, 41.336 to 3.748 billion and 56.0 to 43.1 MiB for Meaning
  (46a4083 to closed). Set had the largest RSS reduction, 202.5 to
  26.9 MiB. Each run checked counts, unproved goals and final proof.

  Keep the automatic minimum remaining depth. Sweep 0 through 10
  with `(thorn.memo.configure N auto auto)` before loading Meaning,
  ec, L, Set and Schubert. On Meaning, depth 0 saved 62.8 million
  logical inferences on the final query against 56.9 million at 4,
  but raised probes from 8,288 to 218,467. Whole-file instructions
  rose from 5.74 to 11.11 billion. Depth 3 took 5.77 billion and 5
  took 6.99. For ec the automatic 6 took 0.61 billion against 0.95
  at 0. None of the five justified changing the default.

- **Expose exceptions in the THORN proof audit** (2026-12-14, busy Apple
  M5 macOS arm64, against b41538d). The extra problem meaning2.shen
  exposed an ambiguity. The ordinary and specialized provers could both
  catch an error and report an unproved goal. In temporary audit images
  only, replace the single outer trap in `<-kb` with an eager function.
  Both processes then exited with an error on meaning2.shen. All 38
  queries in the comparison suite still matched, including the three
  in the separate meaning.shen file. Timed runs are unchanged.

- **Compare every THORN proof and separate preloading from specialization**
  (2026-12-14, busy Apple M5 macOS arm64, 06ccecb on bd593ee).
  The ordinary file holds only the last query's output. In a separate
  --audit run, substitute numbered output paths into the installed
  <-kb definition before loading the database. Compare all 38 query
  files in the stock, specialized and full modes and 22 in closed mode
  (Pelletier has no database). Preserve empty files for unproved goals.
  Appending one line to the first of Pelletier's 16 files in the stock
  run failed the comparison while the last file remained unchanged.

  A separate four-round rotation on the same runtime measured median
  process instructions in billions with /usr/bin/time -l. All modes
  read the problem from source. Save plain THORN immediately after
  tests/thorn-setup.shen for the second column of measurements.
  For the third, run shen-jit-thorn with (thorn.memo.configure auto
  auto 0) before loading the file. This keeps rule specialization but
  disables failure caching. The last column uses default options.

  | Problem | Stock | Plain preloaded | Specialized, cache off | Specialized, cache on |
  | --- | ---: | ---: | ---: | ---: |
  | Schubert | 2.855 | 2.489 | 1.809 | 1.169 |
  | Meaning | 41.945 | 41.610 | 13.659 | 5.741 |

  Each run checked inference counts, unproved goals and the final
  proof against stock. Peak RSS medians stayed within 1.3 MB across
  the four modes on each problem. Preloading alone removed less than
  one percent of Meaning's instructions.

- **Prepare THORN in Shen on the ordinary runtime** (2026-12-14,
  busy Apple M5 macOS arm64, bd593ee). Save the standard library,
  test setup and an optional database compiler. Use ordinary macro
  expansion and evaluation. Compare with the same stlib loading
  the prover and problem each time. No JIT or kernel changes.

  After make thorn-image, run python3 -B tests/bench/thorn_compile.py
  --cpu --rounds 4. Median process CPU ms across four rotating rounds.
  Full and closed programs run the searches at each launch. The last
  two columns are separate single measurements for the closed build.

  | Problem | Stock | Specialized source | Full | Closed | Build | First launch |
  | --- | ---: | ---: | ---: | ---: | ---: | ---: |
  | Schubert | 158.16 | 69.29 | 17.02 | 13.83 | 79.91 | 15.36 |
  | Meaning | 2326.12 | 322.19 | 219.31 | 202.12 | 121.71 | 204.76 |
  | Set | 191.11 | 143.70 | 25.42 | 23.73 | 146.03 | 20.10 |
  | Groups | 39.32 | 16.81 | 7.33 | 4.37 | 19.81 | 4.74 |

  Across all eight files, including Pelletier, L, EC and Dreadbury,
  the equal-weight geometric mean speedup was 2.78 for specialized source
  and 6.74 for full programs. Pelletier lacks a predicate database.
  The closed builder rejects it. Preparing the shared prover is extra.
  Schubert's closed executable was 862,432 bytes and Meaning's was
  1,024,660. Both retain the test timeout of 1,000,000 seconds.

  The driver checks counts and unproved goals, then the final proof
  allowing a uniform shift of generated names relative to stock.
  Requiring a nonempty final proof unconditionally failed on System L,
  where the last goal is unproved and THORN truncates the file.
  Separate development checks compared both signs, depth cutoffs,
  backtracking, cache settings and equality rewrites at five bounds.

- **`shen-jit.deref` follows a chain inline** (2026-11-07, A/B against the build before). Past one step it called C, which THORN `ec` did 1.08 million times a run. Three lines more. Ryzen 5 5600X cycles, median of 9: `ec` 0.970, L 0.989, schubert 1.004, set 1.003, kernel suite 1.000, where each run's spread is 1% to 3%. Apple M3 Max, 11 rounds: `ec` 0.98, L 0.993 to 0.997, schubert and set about 1.00.

Prolog `tak` is not evidence for runtime changes: it needlessly allocates big vectors, and a kernel hook could fix
that. Its readings decided nothing below.

- **Head patterns as `let`s** (2026-11-02, Apple M3 Max). The Prolog compiler binds a curried lambda per head pattern.
  Each use becomes `let`s, copies adding 1,500 nodes at most: `subset` 0.74, `nreverse` 0.75, Einstein 0.75. A split
  `shen.deref` was rejected then: `queens-8` level, Einstein 6% faster, `subset` 12% slower.
- **Immediate variables** (2026-11-04, Apple M3 Max, interleaved, best of 15, and then Ryzen 5 5600X VM). The kernel's
  absvector per variable was 12.4% of the kernel suite's bytes. Einstein 0.77 and 0.86, `nreverse` 0.91 and 0.84,
  kernel suite 0.97 and 0.96. The one reader of an offset outside the kernel's Prolog was fixed in kernel 43.2.
- **Rejected: lazy Prolog state** (2026-11-04, Apple M3 Max, trial runs). Queries use a mean of 53 of 10,000 slots in
  the kernel suite, but `prolog-memory` at 1000 reads 1.00 on it and on the stlib install: a dead vector is never
  copied, and only its fill costs. It would add a load to every binding access.
- **Closures, in three steps** (2026-11-04, Apple M3 Max and then Ryzen 5 5600X VM, against the build before them).
  Einstein's closures were 92% of its allocation, 69% of those from unifying lists. A unifier with no closure per
  element; `shen.bind!` with its continuation in place; a let-bound freeze reaching only `thaw` and `shen.bind!`, and
  an inlined body thawing a literal freeze once. Einstein 0.66 and 0.64, `subset` 0.84 and 0.83, kernel suite 1.00 and
  0.99, stlib install 1.03 and 1.02. Tried: copying from the outside in was exponential, `subset` taking 10 s to load;
  a limit of 1,500 nodes read 1.05 on the kernel suite and 1.06 on the stlib install, so freezes copy within 100.
  Later that day, against the build before it, a closure too large to copy waited for an atom pattern's tests:
  `hamilton` 0.85, stlib install 1.02.
- **Trail with `is` in place** (2026-11-04, Apple M3 Max). The unifier returns the variables it bound, or undoes them
  and returns false, so nested lists make no closure either. `nreverse` 0.91, Einstein 0.98, stlib install 1.02. The
  trail without the lowering rule read 1.02-1.07, so they go together, and the continuation is then never a tail call.
  With the occurs check off the unifier kept the kernel's `=` on two lists for terms that hold themselves, which made
  Einstein slower off than on (1141 against 825 µs); an identity test ends those terms too.
- **`shen.lazyderef` as an inline primitive** (2026-11-04, Apple M3 Max). Nearly every variable is one step from its
  value (mean 1.00 to 1.04 on seven programs), so the cost was the call, about 2.7 ns. Binding the younger variable to
  the older, as a WAM does, would not help for the same reason. `hamilton` 0.63, Einstein 0.76, kernel suite 0.96.
  `shen.deref` followed, inline for all but pairs: `queens-8` 0.87.
- **Rejected: a unifier shaped for loop registers** (2026-11-04, Apple M3 Max). Its frame has 10 slots where 8 fit, so
  it never got them, and its helper cost the kernel suite 1.01 and the stlib install 1.03, for the same Einstein 0.92
  as the change kept: heads that are not pairs unified with no recursive call.
- **Rejected: fewer checks in `shen-jit.deref`** (2026-11-04, Apple M3 Max, best of 15). Slots known to hold
  absvectors, about 30 lines: Einstein 0.99, `hamilton` 0.97, but the kernel suite 1.01 and stlib install 1.02.
- **Rejected: first-argument clause indexing** (2026-11-04, Apple M3 Max, estimated from counts and a hand-split
  `edge`). Sound, and left out. At about 2 ns per failed clause `subset` would gain about 6%, the kernel suite under
  1%; `hamilton` by hand 0.66. Only large fact tables fall behind: a lookup in 1000 clauses takes 2.784 µs against
  0.043 for SWI-Prolog -O, and a real index needs a hash or jump table.
- **Standing** (2026-11-04, Apple M3 Max, CPU time per iteration, seven programs, geometric means). 0.85 of SWI-Prolog
  10.0.2 -O and 0.50 of Shen/Scheme 0.52 when first compared, 0.65 and 0.38 after the changes above.
- **SWI-Prolog's build, and x86-64** (2026-11-09, Apple M3 Max and Ryzen VM, the same build on both, best of 5). The standing above
  was against Homebrew's SWI-Prolog, built with clang. SWI 10.0.2 built with gcc runs 1.6-1.8 times as fast on either
  machine (geometric means 0.59 on the M3, 0.62 on the Ryzen), and profile-guided optimisation adds little. Against
  gcc with profile-guided optimisation, Shen/JIT takes 1.11 times SWI's time on the M3 and 1.22 on the Ryzen, against
  the official Docker image there. Shen/JIT does the same work on both, by callgrind: `nreverse` 307,400 instructions
  an iteration on x86-64 and 319,200 on arm64, with 109,000 data accesses on each, and `hamilton` alike, so x86-64's
  fewer registers cost Prolog code no extra memory traffic. The M3 runs Shen/JIT 1.39 times as fast as the Ryzen and
  SWI 1.27: the wider core, and the kernel's Prolog vector, 10,000 words filled at every query, at 0.37 ns a word on
  the Ryzen and 0.16 on the M3, 19% and 12% of `nreverse`. Nothing changed.
- **`shen.newpv` in one function** (2026-11-09, Apple M3 Max and Ryzen VM, best of 5, alternating with the build
  before). A clause makes each of its variables through `shen.newpv`, which called `shen.ticket-number`,
  `shen.make-prolog-variable` and `shen.nextticket`: with `nextticket`, 27% of `nreverse`'s instructions and 12% of
  `hamilton`'s on x86-64. An override does the same stores in one function of inline primitives. `nreverse` 307,400
  to 288,500 instructions an iteration. M3: `nreverse` 0.93, `subset` 0.94, `hamilton` 0.96, `queens-8` 0.97, `tak`
  0.97, Einstein 0.99, `coloring` 1.00; Ryzen: 0.89, 0.97, 0.91, 0.94, 0.98, 1.01, 0.99. Workloads never used for
  tuning 0.97 to 1.01 on both, THORN 0.98 to 1.01. What is left of it, about 70 instructions on x86-64, is mostly
  checking three times that the bindings are a vector; a primitive for the whole of it would take those. The same
  for `shen.gc`, which takes a variable's ticket back when a clause fails: no change, so left out.
- **`shen-jit.newpv`, a primitive** (2026-11-09, Apple M3 Max and Ryzen VM, best of 5, alternating with the build
  before). The rest of `shen.newpv`'s cost, inline: one test that the bindings are a vector with room for the next
  offset, two stores and the variable, where three primitives tested the vector three times. About 45 lines with
  its C path. `nreverse` 288,500 to 243,600 instructions an iteration on x86-64. M3: `subset` 0.87, `nreverse` 0.88,
  `tak` 0.94, `hamilton` 0.95, `queens-8` 0.95, Einstein and `coloring` 1.00; Ryzen: 0.86, 0.90, 0.97, 0.95, 0.99,
  0.99, 1.00. Workloads never used for tuning: the kernel suite 1.00 on the M3 and 0.95 on the Ryzen, as the
  typechecker makes its variables through it too, the rest 0.94 to 1.00 and THORN 0.98 to 1.03, 0.99 to 1.02 over 9
  rounds on the Ryzen. With the override before it, `nreverse` 0.81 on both, `subset` 0.82 and 0.83, `hamilton` 0.92
  and 0.86. `tests/differential.shen` leaves it out of the ways that call twice on one object, as it moves the
  offset on.
- **`shen.gc` as a primitive** (2026-11-09, Apple M3 Max and Ryzen VM, best of 5, alternating with the build before).
  Compiled Prolog code wraps what follows each new variable in `shen.gc`, which takes the variable's number back
  when that fails. A call each time: 5.5% of the JIT-compiled instructions of the kernel's test suite on x86-64,
  more than any other Prolog function there. `shen-jit.gc`, inline, compares with `false` and on failure moves the
  number back. M3: `subset` 0.89, `hamilton` 0.94, `tak` 0.95, `nreverse` 0.95, `queens-8` 0.96, `coloring` 0.99;
  Ryzen 0.92, 0.94, 0.95, 0.89, 0.95, 1.00. Kernel suite 0.98 and 0.96, THORN 0.97 to 1.02. Einstein read 1.02 and
  1.05, but run alone with 0 to 8 definitions compiled first, the build before takes 954 to 1,035 µs by where its
  code lies and this one 957 to 960; it runs 2.4% fewer instructions.
  - **Rejected first: the same override inlined** (same day). Its body is over the inliner's 15 nodes, and split so
    that the failure path calls a helper, it inlines, but `subset` took 1.28 times as long: inlined code counts at
    its size where the lowerer decides whether to copy a clause's head continuation into its uses (1,500 nodes),
    and two continuations of `subset-sum` became closures again. A primitive counts as one call.
- **Reusing Prolog vectors** (2026-11-09, Apple M3 Max and Ryzen VM, best of 5, alternating with the build before).
  Every query made and filled an absvector of `(prolog-memory N)` words, 10,000 by default, which cost 0.37 ns a word
  on the Ryzen and 0.16 on the M3. A lowering rule gives a query's vector back to a free list when the query ends,
  and the port's `shen.prolog-vector` takes one of the right size from it, with its next offset set back to 2:
  making a variable stores its binding, so nothing above the offset is read. A query that makes a `lambda` other
  than a goal for `findall` or `call` keeps its vector, as the closure may read it later. Taking and giving back
  read and set the list with no call between, so another thread cannot take the same vector. About 30 lines. M3:
  `nreverse` 0.81, `subset` 0.87, `hamilton` 0.97, `queens-8` 0.97, `coloring`, `tak` and Einstein 0.98; Ryzen
  0.75, 0.83, 0.96, 0.92, 0.96, 0.80, 1.00. `tak` sets `(prolog-memory 1000000)` and made 8 MB per query.
  Installing the standard library, which typechecks it, 0.86 and 0.84; the kernel suite 1.02 and 0.99, THORN
  0.99 to 1.02. A vector given back keeps what its bindings point to alive until another query overwrites them.
- **Rejected: unifying two terms that are not pairs inline** (2026-11-09, Apple M3 Max). `is` and `is!` call the
  unifier even for a variable and an atom. Done in the lowered code, with the unifier only for pairs: `nreverse`
  9.2 to 9.1 µs, so the call was not the cost, while the larger code again turned two of `subset-sum`'s
  continuations into closures (14.0 to 18.7 µs). As a primitive it would stay small, but there is little to gain.
- **Rejected: making a clause's variables where they are first needed** (2026-11-09, kernel 43.4, counted in its
  KLambda). The Prolog compiler makes a clause's body variables after its head matches and before its first goal,
  so a goal that fails first leaves variables made for later goals unused. Moving each `newpv` and `gc` into the
  continuation of the first goal that does not use it could apply to 12 variables in the whole kernel, 11 in
  `t-star.kl` and 1 in `types.kl`, of 65, and saves two inline primitives each time that goal fails. It would also
  number variables in another order, which shows where an unbound one prints as `VarN`.
- **Not pursued: fewer continuation closures** (2026-11-09). The closures left in compiled Prolog are the
  continuations passed to the next predicate, which only inlining that predicate or a compiler without
  continuations would avoid; head continuations are already copied into their uses within the size limits, whose
  cost in compile time was measured when they were set. In `hamilton`, `freeze` is 6% of the instructions, but that
  is the continuations' own code running, not their making.
- **First-argument indexing, checked again** (2026-11-09, Ryzen VM, callgrind over the kernel suite). The rejection
  above stands: the Prolog that real code runs, the typechecker, spends its time in `shen.search-user-datatypes-h`
  (3.3% of JIT-compiled instructions), `shen.bind!` (2.6%), `shen.deref` (1.9%) and list searches, not in scanning
  many clauses of one predicate.
- **`get-time` without interning** (2026-11-05, Apple M5, load about 25, against the build before). THORN asks for the
  time at every predicate call, and each call interned `run` and `unix`, about 2% of samples on RCC problems. Comparing
  the name instead: 10^7 calls 0.28 to 0.155 s, THORN's thm13 28.05 to 26.42 G instructions and rcc10 20.48 to 19.40 G.
- **Cut then `(when false)` folded** (2026-11-07, Apple M5 under load 15-40, instructions retired, three alternating
  rounds against 3a474bf). THORN's generated depth, complexity and loop clauses end in `! (when false)`, and the
  closure, `shen.cut` and its thaw ran about 3.5 million times in rcc10's 47 million inferences, 6% to 15% of
  inferences on set, L, schubert and `ec`; `shen.cut`, `shen.unlocked?` and `shen.lock` were 3.7% of rcc11's samples.
  A lowering rule of seven lines makes it the lock test alone. rcc10 18.88-19.07 to 18.46-18.54 G (-3.0%),
  rcc-dreammachine at depth 8 without its time limit 55.6-56.0 to 54.4-54.8 G (-2.2%), L -1.8%, `ec` -1.5%, schubert
  -1.4%, set 0.0%, each including loading THORN; kernel suite and stlib install within noise (eight rounds of the
  install: 0.917-0.940 against 0.919-0.948 G). Same inference counts; no kernel definition has the shape.
- **THORN's inference counts as a test** (2026-11-05, Apple M5). Nothing checked what a prover computes, and a wrong
  answer from a prover looks like any other. THORN's search is deterministic once its wall-clock limit is gone: seven of
  its problem files gave the same 35 counts and unproved goals on Shen/JIT and Shen/Scheme 0.52, in about a second each.
  Under that limit the counts change with load, so they say nothing. `tests/prolog-unify.shen` also compared the reader's
  1.0, which is the integer 1, so a unifier comparing numbers by identity passed 1495 of 1495; with a computed real it fails 6.
- **`(when (= X Y))` compares without copying** (2026-11-07, Apple M5, load 15-40, instructions retired, 3 alternating
  rounds against 3a474bf). The Prolog compiler makes it `(= (shen.deref X B) (shen.deref Y B))`, which copies both terms
  first; THORN's `loop?` runs it at every predicate call whose hypotheses hold the negated literal, 705,000 times copying
  9.8 million pairs on thm13. A lowering rule calls `shen-jit.deref=`, which dereferences as it compares, 8 lines in the
  port: thm13 25.85-25.96 to 24.92-25.02 G, rcc10 18.86-18.97 to 18.30-18.44 G, THORN `meaning` (rewriting on) 55.04-55.33
  to 52.05-52.20 G, steam 0.5-1% fewer, and the kernel suite, stlib build, yql, L and `ec` level (yql, L and `ec` never reach
  it). The kernel's own Prolog compares a dereferenced term only with a constant, which the rule leaves alone.
- **Unification and compiled Prolog clauses** (2026-11-23, Apple M3 Max, load about 4, up to 40 on `meaning`, retired
  instructions against 0.11 with loading and compilation included). The first variable a unification binds is the tail of its
  trail, which saves one pair per nonempty trail: first bindings were 94.9% of the trail pushes on THORN `ec` and 96.8% on
  `meaning`. A clause reserves its consecutive variables together and releases them together. Shape tests and `=` with a
  literal atom read the outer value of a dereferenced term and copy nothing: the kernel's typechecker compares with `:` that
  way, and its tableau prover's clauses ask `(when (symbol? P))`. The changes added 57 net lines to the lowerer.

  Medians of 8 alternating runs, 4 or 5 on `meaning`. The last three columns leave out one change each.

  | Workload | All three | No trail change | No joint reservation | No shape tests |
  | --- | ---: | ---: | ---: | ---: |
  | Kernel suite | −1.4% | −1.5% | +0.3% | −1.6% |
  | Standard library install | +0.4% | +0.5% | +0.1% | +0.3% |
  | Loading THORN | −0.8% | −0.7% | +0.4% | −1.0% |
  | THORN `set` | −3.6% | −3.6% | +0.2% | −3.5% |
  | THORN `L` | −1.8% | −1.5% | −0.6% | −2.3% |
  | THORN `schubert` | −3.5% | −3.3% | +0.4% | −3.5% |
  | THORN `ec` | −1.7% | −1.3% | −0.5% | −2.0% |
  | THORN `meaning` | −1.8% | −1.6% | −0.4% | −1.8% |
  | Pelletier query 13 | +0.5% | +0.5% | +0.3% | +0.5% |
  | Both kernel tableau queries, 3,000 repetitions | −11.2% | −11.6% | −11.9% | −0.2% |
  | 10 walks of a 2,000-element list, `(when (cons? X))` at each step | −97.4% | −97.4% | −97.4% | 0.0% |

  Differences under about 0.5% are noise. The reservation gives nearly all of the gain on THORN, the shape tests all of it on
  the last two rows, and the trail 0.2-0.4% on `L`, `schubert` and `ec`. Reserving 16 variables took 26 ns and takes 10, and
  2 variables took 4.0 and take 3.1. In the independent suite, median wall time over 12 alternating rounds fell from 186 to
  180 ms on the kernel suite, 241 to 237 on `set`, 190 to 187 on `L`, 191 to 181 on `schubert` and 231 to 227 on `ec`, with
  the standard library install at 60 on both. All 35 THORN outcomes and inference counts matched their recorded values.

  **Rejected: sharing Boolean head tests.** Three or more consecutive clauses whose heads test the same argument against the
  same Boolean shared one lock check and one dereference when the first did not match, 84 lines in the lowerer. THORN's
  generated predicates have the shape and nothing in the kernel does: it skipped 210,235 runs of clauses on `schubert` and
  556,856 on `meaning`. It saved 0.8% on `meaning` (44.0 to 43.7 G), nothing clear on the other THORN problems, and cost 0.3%
  on the kernel suite, 0.7% on the standard library install, 1.3% on Pelletier query 13, 1.6% on loading THORN and 4.1% on
  compiling a table of 160 facts. Only a long search gets that back, and every program pays it when it compiles. Testing for
  `let` once and leaving the rules on it to a function of their own recovered part of the cost. 100,000 queries of the
  opposite sign over those 160 facts gained 12.2%, which no program here resembles.

  **Rejected: visiting the subterms in the shape tests,** to raise for a variable outside its bindings, which the Prolog
  compiler never makes. Each test stayed linear in its term: the tableau queries gained 2.9% and the list walks 40.6%. On a
  term whose tail holds itself, 0.11 overflowed the stack, which a program could catch, and this walk never ended.

  **Other rejected alternatives.** Carrying a head-match flag through each body cost 5.6% more instructions
  on `set`, and sharing the next clause through a frozen continuation cost 6.7%. Inlining the literal
  cut-and-fail clause of THORN's `over-complex?` took 109 lowerer lines. It saved about 1.8% of search
  instructions on `ec` and RCC goal 10 at depth 8, and added 25–26 million instructions to prepare
  each problem. Inlining helpers such as `show` cost 4% on a full `set` run and 5% on RCC goal 10.
  A five-line early exit in the inliner's size check saved 0.6% on the kernel suite and cost 0.3%
  on `meaning`.

## Native code written by hand

- **Level** (plan, 2026-11-02). Of KLambda through `eval-kl`, bytecode, and SLJIT operations, we chose bytecode:
  portable, checked, and the result is an ordinary procedure. SLJIT stays an option at about 400-700 lines.
- **`define-native`** (2026-11-03, Apple M3 Max, against a `define` that also tests for `[]`). A macro over forms,
  since brackets in Shen mean lists; `shen-jit.assemble` and `shen-jit.install-code` take lists, for generated code.
  The checker's rules moved to `lib/native.shen`, so one set holds the lowerer's output and hand-written code. Two
  rules are new, as the JIT relied on them unchecked: handlers nest in code order, and a handler reads no slot written
  since its push. Summing a list takes 0.83 of the `define`'s time. Fuzzing: 3,500 mutated code objects, about 390
  accepted and run, no crash.
- **Byte buffers in place of raw slots** (2026-11-03, Apple M3 Max). Lifetime, images and bounds do not arise for a
  heap object with its length in its header. No unchecked mode until a real program shows it matters: the checks are
  0.52 ns of a 1.36 ns `u8`, in a loop that sums bytes (no checks 0.84, C not vectorised 0.32).
- **Rejected: buffers and bit operations in Shen** (2026-11-03, Apple M3 Max, against the C primitives). Only three
  could move, freeing about 21 of 230 lines of C. `copy-bytes` is 34 times slower at 64 B.
- **Structured control** (2026-11-07, Apple M3 Max, against the same code written with labels). `if`, `when`, `unless`,
  `while`, `for`, `block`, `exit` and `next`, made into labels, loops and jumps before anything else, so that nothing
  in the checker or the JIT changed. About 190 lines with their comments. The path tracer, rewritten with them, lost all 48 of its labels,
  jumps, loops and agains and 43 of its 261 lines, gave the same check as C's, and took 0.330 to 0.334 s against 0.332
  to 0.333 s, in alternation. A loop written both ways assembles to the same code object. Whether a comparison is of
  reals or words is told from its operands, as a real register or something only reals give; writing it would have
  doubled the forms. A join nothing reaches has to be left out, as the checker refuses unreachable code: an `if` whose
  arms both return showed it. Done ahead of Datalog's native joins, whose generator would otherwise have been written
  against labels. Not done: typed parameters, which would repeat checks every access already makes; a definer of its own;
  source mapping, until errors in an expansion are hard to read.
- **Seven found by a review of the checker and builder (2026-11-10),** each with a check in `tests/native.shen` that
  failed before. Code with an `(entry N L)` and a self tail call read loop arguments from registers the entry never
  loaded: such code keeps them in its frame now, and only code written by hand has both. An index computed for `f64!`,
  and for an `f64` inside an expression, started its temporaries at 0 over values still in use. A register written by
  hand could take a temporary's name, `Word.0`, and now cannot. A word constant that was not an integer passed and
  became 0. `(if false A B)`, and `when`, `unless` and `while` on a constant, left a branch the checker refused as
  unreachable. Extra operands of a raw instruction were dropped, and a misplaced `exception` was reported as the
  instruction before it.

## Declaration lookup and proof search

2026-11-17 and 18, Apple M3 Max. Inferences start at zero after module loading. Each comparison uses one executable.

- **Outcome rules that widen only where expected.** Unrestricted struct union rules drove the grammar client from
  28,996 inferences with list outcomes to 769,287. I/O, frames, JSON and result clients went from 4,977, 3,445,
  11,428 and 2,612 to 60,713, 69,456, 39,949 and 50,706. Over 750,000 of grammar's inferences came before checking
  the first body. Each open declaration lookup of `(fn F)` tried every union's widening rule. Precluding 18
  I/O union predicates took grammar to 152,388, and precluding the two result predicates took it to 58,890.
  Sharing an empty-result alias alone still cost 677,151. Expected-type widening cut that to 48,722 and the HTTP
  request client from 137,636 to 19,710. Guarding channel and isolate rules cut grammar further to 18,299.
  Sharing outcomes, hiding private match rules and guarding numeric literals brought grammar to 12,663.

  For 300 fresh typed definitions, unrestricted rules took 3,361,200 inferences after `grammar` and 4,389,000
  after `http`. The following comparison adds shared results and private rule scope after expected-type widening.

  | Modules loaded | Before | After |
  | --- | ---: | ---: |
  | `grammar` | 59,100 | 35,700 |
  | `json` | 221,400 | 38,700 |
  | `http/server` | 184,500 | 39,900 |
  | `http/listener` | 426,900 | 41,100 |
  | `process/io` | 74,700 | 48,300 |
  | All 35 libraries | 894,000 | 62,700 |

  After `http/listener`, 1,000 definitions cost 137,000 inferences and fit the default limit.

- **Rejected: declaration lookup cut in the port.** With unrestricted widening, a Shen loop for the
  empty-hypothesis scan preserved rule order and reduced the counted grammar inferences to 246,885. Loading the
  client from a saved grammar image took 48 to 39 ms (32 alternating trials). Skipping left rules in declaration
  queries cut the client to 62,435 and let 300 definitions fit at 271,200, but took 57.4 versus 56.2 ms
  (eight pairs). Inspecting compiled rules to skip the entire lookup cut 300 definitions to 8,400 inferences
  and 8.18 ms from 57.32 (15 pairs). A rule targeting one definition took 9,281 and 8.92 ms. Wildcard facts
  forced the full lookup at 274,500 inferences and 61.17 ms against 58.63. Chains of option rules in HTTP also
  forced fallback. The analysis, guards and port copy of the warning check were dropped once ordinary lookup
  over guarded library rules took 35,700 for 300 definitions after grammar while preserving the kernel warnings.

- **Rejected: guided proof search.** Ordinary search took about 5.86 million inferences for six result patterns
  and 1.71 million for two eleven-field tuples. Filtering closed rule bodies and proving tuple columns together
  brought those to 6,127 and 4,765. Even variable-free facts can observe bindings through nested modes, as a
  `(list (- number))` rule demonstrated. Filtering excluded those and retried the original query when needed.
  When a binding-sensitive rule supplied the proof, the failed filtered pass added about 250,000 inferences.
  Hints that intersected candidate unions across rows kept those guards intact. At four, eight and eleven fields,
  they took 6,252, 11,284 and 15,058 where only the second union worked, against 36,093, 3,008,079 and 81,291,492.
  With both unions accepted they took 4,658, 8,166 and 10,797 against 42,256, 3,560,444 and 96,243,545.
  Annotated hints and filters also worked through nested constructors, but required port hooks and added 7 to
  8 ms to `result`, `io/file` and `grammar` startup (12 pairs). Ordinary search with a union-returning
  `result.ok` checks the six-pattern case in 5,297. Building rows with `map` over the two inputs takes 719,
  or 1,097 with a guarded conversion. Those rewrites made the extra proof machinery unnecessary.

## Managed structs

- **Typed unions** (2026-11-09). Records of several structs can be matched by one function, but a typed
  `{shape --> number}` over `shape` rules written as usual, `X : circle; ______ X : shape;`, did not
  typecheck: a pattern is typed through the hypothesis that it is a `shape`, and those rules only build a
  `shape`, so the body never learned a field's type. Double-line rules typechecked but were unsound, as
  they also let `(circle.radius S)` read any `shape`; rules on the pattern itself, `R : number; =====
  (circle.%make R) : shape;`, were sound but made users write the internal constructor. `(struct.union
  shape circle rect)` generates both, per member, from its field types. The union stays open: a later
  declaration adds to it. Rejected cases: a circle's reader on a `shape`, a pattern of a struct outside
  the union, a member without field types.

- **Libraries construct and match with `:`** (2026-11-09). The 38 positional constructor calls with four
  or more arguments, up to the thirteen of a subprocess configuration, are labelled, and so are the four
  `struct.make` uses; an HTTP response's readers match `(:stream-description status <- S ...)` and
  `(:buffered-response status <- S ...)` instead of testing one predicate and reading the other struct
  unchecked, and raise "http: not a response" for anything else. A report's declaration moved before its
  first use, so its constructor is known there. The labelled constructions compile to what the positional
  calls did: `io.reader` to `(let V (buffer.new Cap) (io.reader.%make E V 0 0 [] 0))`. Library suites
  pass unchanged.

- **Construction and pattern matching with `:`** (2026-11-09, Apple M3 Max). `(:point x <- X ...)`
  constructs and matches: the reader splits `:` into its own token, so it is `(: point x <- X ...)`.
  Fields follow one another with no separator, as each value is one form. A macro rewrites the form, in
  both positions, to `(point.%make X Missing-y41)`, a positional call of an internal constructor; a
  handler of the kernel's pattern-matching extension compiles that as a pattern, to `(point? V)` and one
  reader per named field, and a generated datatype rule, `X : number; Y : T; ===== (point.%make X Y) :
  point;`, types it. A final `...` fills the other fields with fresh variables, marked by a property:
  wildcards in a pattern, and free variables, an error at define time, in an expression; a missing field
  without it raises when read. A construction binds only the values that may have effects, in source
  order, so it compiles to what the positional call does. A pattern costs what the test and reads
  written by hand do: 30M calls, 83.8 against 83.3 ms (7 runs, load 7). The generator was rewritten as
  one table, each function described once as name, type, arguments and a body over the typed helpers,
  from which come the typed definitions, the plain ones (each helper replaced by its primitive) and the
  `declare`s; for untyped, typed, mutable, empty and custom-printer structs it makes the same code and
  types as before, in 459 lines instead of 531. Rejected on the way: positional `(point.make X Y)`
  patterns, as reordering two fields of a type would silently swap them; a pattern-only head handled
  raw, without a macro, which works untyped but leaves the typechecker no fixed shape for a datatype
  rule, and so needed a kernel hook to rewrite patterns before handlers; missing fields as a marker
  raising at run time, which neither failed typechecking nor survived the reader's currying of undefined
  calls; and a `;` after each field, from the first `struct.make`, after `defcc` and datatype rules, where
  a rule spans a variable number of tokens. A review of the first version found that two fields with
  the same impure expression got one value, as each field's variable was found by comparing expressions;
  that left-out fields known by a `Missing-` prefix left a user's variable of that name unbound; and that
  a bad label was reported as a `defstruct` error. Kernel 43.6 fixed list sub-patterns inside custom
  patterns for this.

- **Field types** (2026-11-09, Apple M3 Max). `(x : number)` and `(mutable y : number)`, all fields or none,
  closed types only. Under `(tc +)` a declaration emits typed definitions; their bodies cannot use
  `<-address` or `absvector`, which have no types, so they call five private helpers declared with types
  only generated code may rely on (`slot` is `A --> number --> B`). Under `(tc -)` the plain definitions
  are followed by `declare`s, so typed clients can use a struct untyped code declared, as the libraries'
  own `declare` lines allow. The lowerer counts a call to a sealed function whose body is primitives alone
  as such a body, so the typed definitions inline as the plain ones do: 20M reads 38.1 against 38.2 ms
  typed and untyped, 20M setter calls 19.3 against 19.3, 10M four-field constructions 50.0 against 49.0
  (7 runs, load 2–3). The kernel's stage 0 output does not change. Rejected: generated `declare`s under
  `(tc +)`, as `declare` has no type and cannot be typechecked; and turning the typechecker off around the
  definitions, as `load` decides it once for the file.

- **HTTP records as structs** (2026-11-09, Apple M3 Max, measured while other builds ran). Head readers,
  requests, body readers, chunk and output limits, buffered and streamed responses, a response's source,
  plan and output, the server's configuration and connection, and the listener's server, snapshot, registry
  and workers are structs. A response's readers dispatch on the two predicates instead of picking slot 4 or 5
  by tag. The server builds its body and output limits once, not for each request. Medians of 7 alternated
  runs: parsing a request and reading its fields, 239 against 234 ms for 100000; reading 100000 requests with
  bodies, 202 against 193; encoding 100000 responses, 100 against 101. `server-options` takes about 50 ns
  more, once per connection, for the three records it builds; each request saves about 110 ns of limits.

- **curl, filesystem, Tree-sitter and grammar records as structs** (2026-11-09, Apple M3 Max, measured while
  other builds ran). curl's clients, responses and stream state, the filesystem's metadata, split paths,
  limits and traversal state, Tree-sitter's languages and snapshots, and a grammar's capture cells, used only
  while compiling, are structs. What an adapter reads by position and checks the length of stays a vector:
  curl's and Tree-sitter's configurations and request inputs. A grammar's parse state and stream record stay
  vectors too, as generated code reads them with primitives in its inner loop. Medians of 7 alternated runs:
  `fs.parent` and `fs.name` 485 against 452 ms, Tree-sitter's node readers 435 against 400, JSON decoding
  384 against 384.

- **Datalog's fixed records as structs** (2026-11-09, Apple M3 Max). An equivalence's classes, a relation's
  hash index and a database by demand's store are structs; the KL the planner generates, a native kernel's
  parameters included, reads them with the accessors. `make bench-datalog`'s main rows, old and new library
  alternated, 5 rounds at load 2–3: every row within noise, closure sparse 79.8 against 79.4 ms, nonlinear 133.2
  against 132.3, skewed join 90.0 against 84.3, demand (path X 7) 72.8 against 71.9. The first timings, taken
  while other builds ran at load 3–4.5, showed +3–8% on the same rows. Rejected: a class's cell as a struct.
  It had no tag, so a struct adds a word to each value's cell and a constructor call, which is not inlined:
  an equivalence run with twenty adds took 30.66 against 29.17 ms (+5.1%, 12 alternated rounds, with the
  distributions barely overlapping). A call compiled before its struct's declaration is not inlined, so the
  declarations come first. stlib defines `index`, so the namespace shadows it, or the struct would be global.

- **Subprocess records as structs** (2026-11-09, Apple M3 Max, measured while other builds ran, load 3–4).
  Options, children, pipe contexts, output collectors, the input feed, an exchange's state, reports and a
  pipeline's registry are structs; numbered reads fall from 64 to 19 in `process.shen` and from 136 to 7 in
  `process-io.shen`. What `lib/process.c` reads stays a vector: the spawn request, the streams and their
  `[Kind Path]` pairs; so do the vector it returns and the pipes, indexed by stream number. Medians of 11
  alternated runs: 2M `process.options` with four options 306 against 253 ms, 15M rounds of the report's
  readers 345 against 319, 8 runs of `cat` over 8 MiB in 1 KiB chunks 354 against 356.

- **Views, cursors and I/O records as structs** (2026-11-09, Apple M3 Max, against the same library sources before).
  Byte views, cursors, I/O endpoints, readers and writers, framers, deadlines and a socket's policy are structs,
  and grammars, JSON, subprocesses and the filesystem library read them through exported readers such as
  `buffer.view.start` and `io.endpoint.state`. Field order follows the old slots, and with every struct's fields
  moved two slots later the library suites still pass, so nothing they run reads these by number. Printing an
  endpoint, reader, writer, framer, HTTP head or body reader, response or child used to call the library function
  named by its tag, which the writer takes for a printer. Old and new sources under one executable, alternated,
  medians of 9 runs at load 2.8: a cursor over 64 KB, 442 against 415 ms; `buffer.u8`, 387 against 398 (+2.8%);
  `buffer.slice`, 361 against 351; a reader's `read-into`, 405 against 391; `peek-up-to` and `consume`, 389
  against 380; a writer, 412 against 400; framing, 399 against 401; a deadline, 231 against 225. The predicate
  needs no handler, which is most of the gain. `buffer.u8` is slower because `check`, inlined into it, now holds
  calls to the accessors, which the lowerer's inline depth of two leaves as calls: with `check`'s two reads
  written as `<-address`, it took 385 against 383. Not done: inlining a body that is one primitive at any depth,
  which would cover every struct accessor; a change to the lowerer for 3% on one function.

- **Printers** (2026-11-09, Apple M3 Max). The kernel's writer prints a vector by calling the function bound
  to its first slot, so each struct's private tag is now defined as its printer: by default the type and
  fields, `#<entry key: "answer" value: 42>`, or the declaration's `(printer F)`. Before, the tag was left
  unbound, and a record printed as `<<entry.%struct-tag7 "answer" 42>>`, a gensym that varies from one process to the next.
  The tag was also marked a system function, which forbids defining it; nothing relied on that, so it no
  longer is. Records whose first slot is a public function name print by calling it: an `io.endpoint`
  raised `cn: #<procedure> is not a string` when printed, as the constructor received the record. A
  private tag cannot meet a public name. The printer is not part of the layout, so a reload may change it.
  Construction, readers, setters and the predicate are unchanged.

- **`defstruct` source extension and buffer builder pilot** (2026-11-09, Apple M3 Max, macOS, against
  the namespace-migrated handwritten buffer builder). A declaration generates ordinary `.make`, predicate,
  reader and mutable `->` setter functions over one tagged `absvector`. Fields are read-only by default.
  The shared `struct.make` macro takes a literal type and labelled fields, evaluates each expression once
  in source order, then calls the positional constructor. Under namespaces, the kernel resolves the head
  and calls a registered annotator, which protects field descriptors and labels, before qualifying the
  initializer expressions; a separate name enumerator checks generated definitions against imports. Neither
  callback installs schemas or needs namespace context: the source expander registers them in source order.
  Generated bodies do not capture shadowed primitives. Rejected during development: a port override of the
  kernel's namespace qualifier with per-constructor syntax metadata, which the kernel's annotation hooks
  made unnecessary. Schemas survive images; identical declarations reuse their fresh private tag, and
  incompatible layouts fail before replacing functions. Tags have no function binding, so the kernel
  writer cannot call a public type name or constructor as a printer. The source keyword leaves the
  ordinary function binding available to the kernel's tutorial programs. This adds no C or JIT machinery;
  the already existing tagged-vector primitive is registered for the generated predicates. The compiler's
  own records have not been migrated.
  An exact-size predicate used extra bounds probes and made the byte-at-a-time loop about 10% slower;
  rejected, since manually forged vectors are outside the record API. The predicate tests the nominal tag
  directly. Seven interleaved runs under the same executable, changing only buffer source, appended 1,048,576
  bytes in median 30.9 ms handwritten versus 31.3 ms with structs, and encoded 16,384 JSON objects (1,720,320
  bytes) in 50.3 versus 50.9 ms. The checks agreed. Construction allocates five slots; readers/setters
  contain only constant-index address operations, and labelled calls build no runtime field list.
  Two rounds of the independent workloads against an image of the same pinned kernel without this extension
  gave 193 versus 191 ms for the kernel suite and 30 versus 27 ms for extension tests; the other row ratios
  were 0.94–1.05, too short to claim a speed change. `make test-core test-libs` passes, including 45 struct
  checks in each of base, stlib and their restored images. Both bootstrap hosts reproduce the manifest and
  pass the lowerer checker. A fresh source tarball builds with `BOOTSTRAP=false` and passes the struct and
  namespace clients in both executables and their restored images. The guide examples run. Source-file
  declarations only; typed declarations and pattern integration remain outside this pilot.
- **Six found by a review** (2026-11-10), each with a check in `tests/structs.shen` that failed before:
  - Declarations read together are all expanded before any is defined, so arity could not show that
    `(defstruct a b?)` generates `a.b?`, the predicate of an earlier `(defstruct a.b x)`, which it then
    replaced, and `a.b` patterns matched `a` records. A struct now reserves its operations when it
    registers.
  - `(protect E)` counted as having no effects, so a labelled value after it could run first.
  - Binding values with effects to keep their order also bound a pattern a registered handler reads, which
    the kernel then refused inside a struct pattern. Values are bound only when those with effects are not
    already in declaration order.
  - A declaration refused under `(tc +)` stayed registered, so the corrected one was an incompatible
    redefinition. The rule is checked before registering.
  - `key <- ...` counted its `...` both as the value and as the marker leaving the other fields out.
  - In a namespace, a dotted label lost its prefix: `describe` took the annotator's protection off plain
    fields, and the name enumerator saw them unprotected. Outside a namespace, a label still loses what
    precedes its last dot, as the package form prefixes the labels in it.
- **Type parameters** (2026-11-16 and 18, Apple M3 Max). A field may use the struct's declared parameters, and
  the typechecker keeps a mutable value's binding monomorphic. Two parameters take a product, as in
  `(pair (A * B))`. Separate parameters produced a three-element type that could unify with an arrow. Tests
  refuse lambdas at both struct and union consumers and check a pair as a union member. Both bootstrap hosts
  agreed on the generated files.
- **Anonymous fields** (2026-11-17). A positional field has a private constant-index reader and uses the
  existing pattern handler. Unknown constructors or patterns fail while reading. Labels and `...` on anonymous
  layouts are diagnosed before the field count.

- **Library outcomes as structs, and the shape of `result.t`** (2026-11-17 and 18, Apple M3 Max). Results,
  frames, transfers and process statuses moved from tagged lists to structs. I/O errors use named fields,
  including the byte count and any secondary close error. `(result.t (E * A))` uses the same product encoding as
  paired structs. Shared result and option types reduced 25 handwritten datatype blocks to 15. A sealed
  one-step `let-ok` inlines the bind, tag, field read and constructor.
  - **One proof for each constructor in a union.** Typing a construction through the constructor signature and
    again through a union rule multiplied retries. Keeping construction with signatures and field assumptions
    with patterns cut an eight-red/one-blue case from 3,492,875 to 6,792 inferences (23,496 at 32 reds). Eight
    `ok`s and an `err` fell from 185,704 to 7,376, and nullary constructors from 1,309,865 to 2,912.
    Construction can still use the generated rule if its signature is missing or replaced. A general rule
    index was rejected because macro expansion could alter the compiled rule's conclusion.
  - **Constructors that give the union.** Inline signatures for `result.ok` and `result.err` cost 2,090
    inferences to check and reduced the six-pattern client from 5,857,666 to 5,297. See "Rejected: guided proof
    search" above.
  - **One proof for each result and status.** Removing duplicate introductions took rejected 4-, 6- and
    8-integer chains from 23,767, 135,031 and 699,895 to 3,597, 6,505 and 10,229. Ten bindings had hit the
    default limit. Afterwards they took 14,769 for integers, 28,827 for nullary process statuses and 23,070
    for empty HTTP payloads. Guarding numeric literal types was also needed when the HTTP stack was loaded.
    Both process environment options use introduction rules to avoid inferring that an unset value is a string.
    Tree-sitter's public error match rule added 93 inferences to its typed client (2,040 to 2,133).

- **Options stay lists** (2026-11-17 and 18, Apple M3 Max). Configuration uses introduction rules. Framing,
  process and filesystem rules that typed clients use to recover payload types keep their pattern support.
  `option.t` uses `[]` for absence and `[X]` for presence. Streaming readers share
  `(io.result (option.t A))`, including the distinction between a parsed `[]` and EOF. The same client checks
  took grammar from 18,360 to 17,145 inferences, JSON from 15,320 to 14,687 and HTTP request from 14,692 to
  14,083. Grammar's six rules became two.
  - **Chunk options and process streams introduced where expected.** Bare settings previously had several
    possible types. Twenty bindings from typed producers take 12,516 inferences for I/O and 12,256 for process
    streams. With bare literals and a wrong result type they reach the type error in 1,623 and 94,545
    inferences. Both had exceeded the default limit.


## Kernel pins and reproducible stage 0

- **Namespace migration** (2026-11-09, Apple M3 Max, against the library sources after release 0.6). All 28 optional Shen libraries now use
  namespace blocks, replacing manually repeated prefixes while preserving the symbols of their 1,685 function and
  macro definitions. HTTP, I/O and subprocess files contribute to shared namespaces. Exports cover the documented
  operations and types and the helpers used across libraries; the runtime's `shen-jit` namespace stays open for
  native authoring and FFI. Protocol tags, grammar vocabulary and generated instructions remain external, and local
  names that collide with kernel or stlib names are shadowed. Reading each library before and after gives the same
  expanded forms, allowing for generated variable names; this checks symbols in data as well as in calls.
  An audit removed each of the 618 entries in the 26 external lists in turn and compared namespace expansion
  and exports in base and stlib images. Every remaining entry affects the base image; eleven are already global
  with stlib but still need preserving in the base image. The kernel preserves datatype rule separators without
  external declarations, so none is listed.
  The kernel pin is the released 43.5, including namespace interfaces and syntax annotation hooks.
  Dependency setup checks the release archive's hash and uses its 23 precompiled KLambda files directly.
  CI platform jobs fetch that release; source-tarball builds continue to need a C compiler alone.
  The lowerer checker loads a renamed copy of the namespace extension for hosts whose bundled version is older.
  Namespace clients cover imports, aliases, re-exports, shadowing, typed calls and scoped grammar, Datalog and native
  forms in both executables, then again after saving and reloading each image: 14 checks in each of the four modes.
  `make test-core test-libs` passes. Both stage 0 hosts pass the checker and the same manifest; the source tarball
  builds and passes its namespace clients with `BOOTSTRAP=false`. The guide examples run. No runtime or JIT changes.
- **Namespaces for the examples** (2026-11-14, Apple M3 Max, against main after release 0.8). The four example
  applications and the seven examples in `tools/`, 19 files, which wrote their prefixes by hand, now use namespace
  blocks as the libraries do: one per file, `source-deps` over five files and `source-facts` over two. Each file reads
  as the same forms as before, allowing for the variables the reader names afresh, so nothing a program sees changes.
  A script made each conversion, and the comparison gave what each header needs: the other prefixes it uses, and the
  bare symbols it shares with libraries and tests, such as options, result tags, Datalog relations and `*argv*`, as
  externals. An own name whose bare spelling the file also uses, as a system function or as a tag, stays qualified
  through a `use` of its own namespace, as `counter-app.do` beside the kernel's `do`, or `counter-app.delete` beside
  the `delete` tag; the others that are system names are shadowed, as `open` and `run` are. 711 hand-written prefixes
  go. The gain is uneven: `read.shen` loses 139 and the SQLite example 109, while `model.shen`, whose Datalog program
  names 57 relations and tags, loses 10 for a ten-line header, and each tool 3 to 10 for three to seven lines; they
  were converted for consistency.
- **The port's sources as namespaces** (2026-11-14). `src/port/struct.shen` and `src/port/module.shen` were
  packages, as `tokl.shen` compiles them under the bootstrap host, whose namespace extension, kernel 43.2's in
  Shen/JIT 0.1 and 43.4's in Shen/Scheme 0.54, knows neither `export` nor `shadow`. `tokl.shen` now loads the
  kernel's current extension first, renamed to `stage0.namespaces` as the lowerer checker already loads it, and
  both files became namespaces whose headers `use` the prefixes they name, with fewer externals. Every generated
  file is byte-identical under both hosts, so the image did not change. `tests/structs-client.shen` keeps its
  `package`, which checks that `defstruct` works inside one.
- **One datatype for each library, `<namespace>.t`** (2026-11-14). The libraries had 25 datatypes in 14 files, named
  by hand (`json-values`, `process-options`, `http-handler`) and kept global through `externals`, and the image had
  `isolate.types` and `channel.types`. Each namespace now has one `(datatype t ...)`, which it qualifies, so a library's
  rules are found by its name alone: `io.t`, `json.t`, `isolate.t`. A later datatype of the same name replaces an
  earlier one, so in a namespace spread over files the rules go in the file the others load first: `http-head.shen`
  takes those of the four other HTTP files and `process.shen` that of `process-io.shen`. The 21 option tags of the
  moved HTTP rules first went into `http-head.shen`'s externals, 9 entries becoming 29, though none of its code uses
  them; a `with-externals` around the datatype keeps them bare there instead, and the header lists what the file's own
  code shares. Rules were moved whole, in their order; `make test-core test-libs` passes, typed clients included.
- **Library names in a namespace need its `use`; resolving them without one rejected** (2026-12-05). A typed test
  in a namespace named `buffer.view` and `buffer.length` without `(use buffer)` and failed to typecheck, though the
  guide said the libraries' qualified names work directly. Both became the namespace's own `buffer.view` and
  `buffer.length`: the kernel's extension keeps a dotted prefix the namespace does not declare local, as its
  documentation says, and the port's sources `use` `shen` and `module` for that reason. Resolving an undeclared
  prefix that names a loaded namespace to that namespace would override the kernel's qualifier in the port, read
  the same source otherwise than Shen/Scheme does, and make a name's meaning depend on what was loaded first,
  where a namespace's own dotted names and a library's can share a prefix. The guide's sentence meant code outside
  a namespace, and now says that a client declares each library it names, in types as in calls.

- **Self-hosting check** (2026-11-01, Apple M3 Max). The lowerer inside Shen/JIT must give stage 0's output exactly:
  1,162 defuns in 0.29 s, against 0.36 s under Shen/Scheme. It found: `read-file` macroexpands, so stage 0 reads
  KLambda unprocessed; `symbol?` differs between hosts, so the lowerer has an exact primitive, also making it 13 times
  faster inside Shen/JIT; `strtod` and Shen's reader can differ in a real's last bit, so stage 0 writes what it read.
- **Manifest and host independence** (2026-11-03). `generated.sha256` holds the hashes of the 51 generated files, and
  a tarball builds from them with a C compiler alone. Stage 0 on Linux x86-64 with Shen/Scheme's v0.52 release binary
  gives them byte for byte as on macOS arm64 with the pinned checkout.
- **Released kernels only** (2026-11-03). A pin check does not cover `klambda/`, git-ignored in the kernel, and the
  copy in use predated commits the pin included. We keep the latest release and do not rebuild from main; an
  unreleased type-checker optimisation stayed out, though it read 0.91 on the kernel suite (271 → 247 ms, Apple M3
  Max). Since 2026-11-04 CI takes the kernel's and Shen/Scheme's release archives, checked by hash.
- **Kernel 43.2** (2026-11-04, against 43.1). The type checker dereferences a term once per call: kernel suite 0.89 on
  Apple M3 Max (215 → 191 ms) and 0.93 on Ryzen 5 5600X VM (301 → 279 ms), stlib install 1.00 on both.

- **A previous `shen-jit` as the stage 0 host** (2026-11-05, Apple M3 Max, tried and not yet the default). Stage 0 ran in about 1 s against about 6
  under Shen/Scheme, 48 of the 52 generated files came out byte for byte, and the system built from that output passed the eval cases, the self-hosting
  check with 0 differences, the kernel's tests, the CLI tests and the FFI suites. It needs no hook in the host's runtime, only in the build tools: the lowerer's own names are sealed in the host's image, so a new lowerer loads
  under other names; the host's `define` must know the arity of `shen-jit.inline-body`; and `filter` is Shen/Scheme's, so the tools define it. Of the four files that differ, `port/lower.kl` and the two made from it differ as the host compiles
  and numbers things its own way, and `kl/ops.sbc` as `-2305843009213693952`, the smallest fixnum, reads as a real under `shen-jit`, its digits overflowing before the sign applies. So the manifest would have to follow one host, or those be normalised.
- **The smallest fixnum as a literal: a reader fix rejected** (2026-11-05). `-2305843009213693952` reads as a real, because `shen.compute-integer` gets only the digits, which are past the range, and the kernel's `shen.<number>` applies the sign
  afterwards. A fix would override `shen.<number>`, 1.4 KB of generated code to keep in step with the kernel, for one value in 2^62. `docs/semantics.md` records the limit, and `tests/kl/ops.kl` computes the value instead, which takes
  `kl/ops.sbc` out of the files that differ by host: lowered under `shen-jit` and under Shen/Scheme it is now the same byte for byte, where one line differed before.
- **Literals past the fixnum range are the nearest real** (2026-11-05). `shen.compute-integer` and `shen.compute-E` fell back to arithmetic on doubles, whose errors build up: `1e100` read as `1.0000000000000006e100`, and `1e308` as `9.999999999999998e307`. They now hand a decimal string and an exponent to `strtod`, through
  `shen-jit.decimal`. Against Python's reading of the same text, integers of 20 to 300 digits went from 26% on the nearest double, the worst 17 units in the last place off, to all of them, and an integer with a large exponent from 11%, the worst 5 off, to all of them, on macOS, with the same results checked on Windows. The digits before an exponent may
  already be rounded, as in `0.3e300`, or `123456789012345678901234567890e5`, whose exact digits `shen.<number>` has lost by then, so those can land next to it. As a real, `-2305843009213693952` now equals the smallest fixnum by value, where before it was 512 off.
- **A previous release is the default host** (2026-11-05, Apple M3 Max). `v0.1` makes the generated files, in 1.4 s against 5.5 under Shen/Scheme 0.53, which stays as the way in that does not start from Shen/JIT. All 52 files are now the same byte for byte under both, so one manifest
  serves them and CI's `shen-scheme-host` job checks it: `port/lower.kl`, and the two files made from it, differed only in how the compiler numbered variables, from a gensym count that depends on the host, and `tokl.shen` now starts it from zero in each definition. That also stops a change to one
  function renaming the rest. The rename the experiment above needed is a build step, so both hosts take one path: `build/tools/lower.shen` has the lowerer under `stage0.lower.`, as its real names are sealed in a host that is Shen/JIT.

- **Kernel 43.4** (2026-11-06, against 43.2 at the same runtime). Only 7 of its functions differ beyond generated names, and the port overrides none: `declare`, `shen.factor-recognisors`, and five initialisers. Its factoriser takes a `cond` with no true clause, so `define`, which factorises everything here, no longer fails on one. On a Ryzen 5 5600X VM, idle, best of 5: kernel rows 1.001, port rows 0.999, the realistic programs 0.993 and 0.994, THORN and the standard library install the same, startup 3 ms on both. An Apple M3 Max at load 2 to 4, best of 3: kernel rows 1.006, port rows 1.001. **Not taken:** the hook its expansion offers ports, `shen.precompiled-function?`, as the image holds the kernel already initialised. One of its new extension tests writes where it runs and calls `delete-file`, which only stlib defines, so `make test-kernel` runs those tests from a copy through `tests/kernel-extensions.shen`. `gensym` now starts at 7, not 32, so `lazy-gensym` counts from where it starts.

- **Shen/Scheme 0.54** (2026-11-06, Apple M3 Max, against 0.53). It compares with numeric literals soundly and raises when a `cond` has no true clause, so `eq-int-real-literal` and `ctl-cond-no-match` are no longer deviations, and its `hash` still gives 8 and 8.0 different values. All 157 contract examples pass, it makes the same generated files as a host, and it gives THORN's 35 counts. Its timings are under "x86-64 Linux" below.

- **Kernel 43.6** (2026-11-09, Apple M3 Max). The programmable pattern-matching extension rewrote a custom
  pattern's list arguments into surface syntax, which pattern compilation refuses, so `(box [A | _])` failed
  with "not a legitimate constructor" under a head of no known arity, as a labelled struct pattern would be.
  Arguments now keep `(cons A _)`. A first fix compiled bound arguments from a second walk over the original
  pattern, guarded by a length check; rejected for this one, two lines and a four-line function. The
  published archive's contents equal a local build of the release workflow's steps; its KLambda differs
  from 43.5 in the version, the extension's two functions and variable numbers in the extensions compiled
  after it. Stage 0 output changes in those files. `make test-core test-libs` passes, with 154 kernel and
  239 extension checks.

- **A port helper named like a standard library function** (2026-11-10, Apple M3 Max). `src/port/struct.shen`
  defined a helper `every?`. Shen/Scheme 0.54 loads the standard library, where `every?` is a system function,
  so the kernel's `package` left the name unqualified there, and `port/struct.kl` defined and called a global
  `every?`; under the default host, which has no standard library, it was `shen-jit.struct.every?`. CI's
  `shen-scheme-host` job failed `check-generated` from the commit that added it. The helper is now `all?`, which
  neither host knows, and both make the same 54 files again. A function in a `package` of the port or the
  lowerer must not share its name with a system function of either host.

- **The arities of the port primitives the lowerer calls** (2026-11-14, Apple M3 Max). A host without a newer
  primitive's arity emits a curried `fn` call. Building that function value at runtime re-enters the lowerer
  and resets its state mid-definition. `tokl.shen` supplies the arities, including those of the module build
  helpers.
- **The lowerer split into files** (2026-11-16, Apple M3 Max). Entry points, builders, normalization, inlining,
  emission and register lowering became separate files. Compiling them separately broke cross-file arities
  on the bootstrap host and prevented image construction. The Makefile instead joins them before compilation.
  The sorted 247 lowered definitions agreed. Only the lowerer's three generated files changed order, and
  both hosts produced the same hashes. The checker still calls normalization outside the main entry points,
  so the inline tests of the lowerer's globals keep their fallbacks.
- **The lowerer in the shen-jit.lower namespace** (2026-11-16, Apple M3 Max). Opcode names and kinds used as
  data stay external, and names that collide with them or with a host system symbol stay qualified. For
  example, Shen/Scheme treats `index`, `insert`, `abs` and `product` as system symbols and the earlier release
  does not. Stage 0 loads the pinned namespace extension and uses `stage0.lower` for its copy. The namespace
  conversion left generated KLambda identical under both hosts.
- **Stage 0 reads KLambda as bytes** (2026-11-16, Apple M3 Max and Linux x86-64 CI). The lowerer's KLambda grew
  from 82 to 148 KB. Reading it as a string and then recursing over its bytes exhausted memory in
  `shen.str->bytes` on the earlier release at both 256 MB and 2 GB. Reading the byte list directly gave the
  same forms in milliseconds. Stage 0 and the checker now pass with a 256 MB heap and agree under both hosts.
- **Index stage 0 definitions once** (2026-12-11, macOS arm64, against c25f5948). The host used to
  search one list for a sealed name and another for its inline body. A dictionary holds both, with
  an empty body for a sealed function that cannot be inlined. The driver and checker share the input
  list and index builder. Over eight alternating runs on the pinned Shen/JIT host, median lowering time
  fell from 40.0 to 28.6 ms and the whole stage 0 command from 311.1 to 298.3 ms. Writing still took
  148 ms. Both Shen/JIT and Shen/Scheme produced the same files as before.

### Counting uses during lowering (2026-12-14)

On macOS arm64 (M3 Max), about 30% of the small-object allocation samples while loading
Datalog fell in `map-prefix`. Two callers mapped a counter over a node's children just to sum
the results. `frozen-uses` and `thaw-count` now count one child at a time and stop on the
first negative result. Each loop walks siblings separately so a list tail cannot be mistaken
for a node. A shared loop taking a function argument lost the allocation savings.

| Module | Small objects allocated (MiB) | CPU time (ms) |
| --- | ---: | ---: |
| Datalog | 62.1 → 58.4 | 67.7 → 66.7 |
| HTTP | 65.5 → 64.2 | 62.8 → 62.4 |
| Git | 160.8 → 158.8 | 133.0 → 130.8 |

A temporary build summed allocation area use at collections, excluding the final partial
area. The table gives the median estimate across intervals of 8,191, 12,289 and 16,381
words. CPU times include startup and evaluating `(+ 1 2)` after loading the module, over
24 pairs in random order without instrumentation. The timing differences were small.
Shen/JIT and Shen/Scheme reproduced the same manifest. Only the lowerer's own KLambda,
forms and bytecode changed.

## Not tried yet

- **Correctly rounded fractions and negative exponents.** They do not overflow, so they read as the kernel reads them, as under Shen/Scheme: `0.3` as `0.30000000000000004`, and `1e-300` as `1.0000000000000022e-300`. Measured on 2026-11-05, 59% of random fractions land on the nearest double, the worst 1 unit
  in the last place off. `shen-jit.decimal` could read them too, at the cost of differing from the kernel and Shen/Scheme.
- The lowerer lowering itself as a gate on every change, after Wirth and Gutknecht's rule that an optimisation must
  speed up the compiler compiling itself; and an audit of special cases against workloads outside the benchmarks.
- Raw slots for 64-bit integers and unboxed doubles, SIMD, and SLJIT operations written from Shen. Declared
  signatures, so typed code can call installed procedures.
  Typed code now keeps fixnums, words and floats in registers ("Floats in registers in typed definitions",
  "Fixnums in word registers in typed definitions" and "64-bit words, and typed bodies inlined at any depth", under
  "Modules and typed programs"), but not across calls: "Registers across calls of functions: not built", there too.
