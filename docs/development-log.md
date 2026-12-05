# Development log

What was done or rejected, why, and the numbers, by topic, with dates inside. The question it must answer quickly is "did anyone try X?", so rejected ideas are here on purpose:
search for "Rejected" before proposing something again without new evidence. How things work now is in the other documents in this directory.

Every figure belongs to its date and machine, and later changes moved many of them, so none is a current claim. Some compare against an earlier prototype, or come from harnesses and data that are not published.
That is history, and those figures are not meant to be reproduced: `make bench` and `make bench-independent` are what a reader can run.

Terms used throughout:

- **M3 Max:** an Apple M3 Max MacBook Pro, macOS, arm64. **Ryzen VM:** a Hyper-V virtual machine with 4 cores of an AMD Ryzen 5 5600X, Ubuntu 20.04, gcc 9.4 and glibc 2.31, x86-64.
- **Campaign:** an earlier prototype's benchmark set, 156 timed rows recorded on 2026-10-27 on the M3 Max with Shen/Scheme 0.50 and that prototype: 122 canonical rows in one process, and 34 "other drivers" for calls, Prolog and applications, among them a compile pipeline and a bytecode VM ("realistic" rows).
- **A/B:** interleaved runs of a change against the build just before it. A bare ratio is new time over old time, so below 1 is faster.
- **Open** is the default, with only kernel functions sealed. **Sealed** is `--seal`, with user definitions sealed too.
- **Kernel suite:** the Shen kernel's own test suite, which mostly loads and typechecks code.
- **CACHE** is the saved register holding the last result. **Stage 0** and **stage 1** are the build's stages.

Topics: [the JIT](#the-jit-and-native-code-generation), [the collector](#the-collector-memory-the-guest-stack-and-images), [the lowerer and the port](#the-lowerer-the-bytecode-the-kernel-port-and-prolog),
[the runtime and platforms](#runtime-threads-platforms-and-usability), [modules and typed programs](#modules-and-typed-programs), [the C FFI](#c-ffi), [Datalog](#datalog),
[byte helpers in native code](#byte-helpers-in-native-code), [HyperLogLog++](#hyperloglog), [local Git repositories](#local-git-repositories), [benchmark results](#benchmark-results).

## The JIT and native code generation

Lowering rules, the collector and the kernel port have their own sections.

### Engine decisions

- **Whole-function baseline JIT on SLJIT, no interpreter** (2026-11-01, design). Every function compiles at first
  entry and `eval-kl` takes the same path. No mixed execution, since mixed calls are what limited the baseline
  tier of an earlier bytecode VM.
- **Left out of the design** (2026-11-01): tracing, LLVM or Cranelift, a C compiler at run time, on-stack
  replacement, speculative inlining, general deoptimisation, cross-block SSA, global register allocation. Lazy
  basic block versioning only if a workload shows repeated checks dominating. Copy-and-patch and an operation
  generator stay open only if a complete implementation proves simpler than SLJIT with handwritten emitters.
- **Canonical frame slots** (2026-11-01, design). They let the collector scan the stack with no root maps, so
  registers below only cache slots or are written back before anything that may collect.
- **Rejected: a register allocator** (2026-11-01, estimate). Matching the earlier prototype on every row was
  estimated to need one, outside the size goal. That prototype's registers rest on thousands of lines of CFG,
  liveness and root maps; its own trials rejected registers across calls (code grew 18.9%) and promoting every
  local (one loop 0.016 to 0.014 s, another 0.025 to 0.033 s). On 2026-11-04 the campaign read 0.70 of its time
  open (M3 Max).

### Calls

- **Convention gates** (2026-11-01, M3 Max, generated `fib`). Sealed call site 12 instructions, open 15, entry 6,
  return 3, within the design's limit of about 15 for a caller. Before any optimisation, against Shen/Scheme 0.52:
  `fib` 30 6 against 4.4 ms, `nrev` 166 against 72 ms.
- **Where the time was** (2026-11-01, M3 Max). A call cost 1.1-1.4 ns against 0.8-1.0 in Chez, while four chained
  additions cost 1.3 ns each against 0.44, each value going to its slot and back.
- **Tail-call arguments computed in place** (2026-11-01, M3 Max, campaign). An unchanged one costs nothing. Open
  0.93 to 0.85 times Shen/Scheme, sealed 0.89 to 0.77.
- **First argument in CACHE as well as its slot** (2026-11-02, M3 Max, A/B). The callee read back what the caller
  had just stored. List rebuild 11.3 to 5.9 ms (Shen/Scheme 5.3), `append` 11.1 to 6.2 ms (4.3), realistic
  pipelines and VMs 11-13% faster, canonical 0.984.
- **Dynamic calls with all their arguments at once** (2026-11-02, M3 Max). A lambda returning lambdas, lowered at
  run time, got a second entry taking all parameters: `lambda with many arguments` 14.9 to 2.5 ms (Shen/Scheme 6.5,
  earlier prototype 7.8). Image +6.8 KB; entries in stage 0 code would have cost 35 KB more.
- **Calls through `fn`** (M3 Max). Sealed F is a direct call (2026-11-01, campaign: 3.1 ms against 23.8 open). A
  cache per call site for open F was deferred, as `put` would have to invalidate it. An inline arity test replaced
  it (2026-11-03): `cross-unit-global-unary-ordinary` 18.1 to 2.7 ms (earlier prototype 1.7).
- **Leaf code skips the stack check** (2026-11-03, M3 Max, A/B). A frame of at most 64 words runs inside what its
  caller reserved; code calling only in tail position skips it too, unless compiled once the REPL catches Ctrl-C.
  With results only the next instruction reads left unstored: returning calls 0.80-0.92 of their time, canonical
  0.998 open, 0.962 sealed.
- **Rejected: calls and returns through `blr`/`ret`** (2026-11-03, M3 Max). A callee reached from one of two random
  sites cost the same as from one: 69 and 70 ns at 16 random branches, 188 and 188 at 64, as C with `bl` and `ret`
  (67 and 69, 168 and 168). Other CPUs may differ.
- **Rejected: entering past the arity check; open calls patched to jump straight to the callee** (2026-11-03, M3
  Max). A build with no arity check timed `fib` and call-heavy loops the same, and a call too large to inline costs
  1.5 ns open against 1.6 sealed. What sealing gains is inlining.
- **Rejected: a second argument in a register** (2026-11-03, M3 Max). An accumulator passed second took 1.89-2.03
  ns per call open against 1.80 as the first argument, and sealed 1.70 against 1.88. Entry loads of later arguments
  hold 2 of 3,262 samples of the realistic VM.

### Sealing and inlining

- **Sealing** (2026-11-01, decision). Kernel functions are always sealed for user code; user code only with
  `--seal`. Redefining a sealed name raises. A sealed call to an undefined name binds on first call, so no file
  grouping is needed. Programs that redefine their own functions cannot run sealed.
- **Inlining small sealed callees** (2026-11-01, M3 Max, campaign, with sealing). At most 15 nodes, depth 2. Open
  1.00 to 0.93 times Shen/Scheme, sealed 0.89; `realistic-call-heavy` 0.119 s open against 0.073 s sealed
  (Shen/Scheme 0.068). Preparation up to 1.7 times slower sealed.
- **Rejected: an inline limit of 40 nodes** (2026-11-01, M3 Max). Image 1.24 to 1.72 MB, kernel suite 0.40 to 0.47
  s. `<-vector`, at 18 nodes, was split to fit instead (2026-11-02: 6.7 to 2.1 ns under a quiet handler).
- **Slot sharing for `let` of a variable** (2026-11-01, M3 Max). Each inlined level added two dependent moves per
  argument: sealed `realistic-call-heavy` 0.29 s against 0.12 open, then 0.073 s with sharing.
- **Open self tail calls, three steps.**
  - 2026-11-02, M3 Max, A/B: compare the cell with the running closure before testing its tag. Control loops 0.80
    to 0.67 ns, canonical 0.966. **Rejected:** taking the compare's own branch back, which saved 0.1 ns in
    allocating loops (canonical 0.948) but made a loop whose `=` called C take 5.4-6.6 ns instead of 3.9 at most of
    24 code addresses.
  - 2026-11-03, M3 Max: no check on arm64. The loop jumps straight back, and a redefinition rewrites that branch to
    the call through the name. Control loop 0.63 to 0.52 ns. **Rejected:** SLJIT's rewritable jump, four moves and
    an indirect branch, slower than the check.
  - 2026-11-03, Ryzen VM, A/B: the same on x86-64, with open inlining's guards. Open 0.931, sealed 0.999,
    `realistic-call-heavy` 0.45.
- **Open code inlines small callees** (2026-11-03, M3 Max, A/B). Behind a nop that a redefinition patches into a
  branch to the call. A small call 1.4 to 0.76 ns, a mutual tail call 1.05 to 0.54 ns, as sealed;
  `realistic-call-heavy` 0.48, other drivers 0.845. Bodies that make closures inline too: `closure allocation` 3.1
  to 2.1 ns (Shen/Scheme 2.39, earlier prototype 2.49).

### Registers and caching

- **Last result in a register** (2026-11-01, M3 Max, campaign). Results are still stored. Open 0.79 to 0.77 times
  Shen/Scheme; the realistic VM 1.63 to 1.27 open and 1.25 to 1.03 sealed; four chained additions 2.8 times faster.
- **Heap pointer in a register** (2026-11-01, M3 Max). Each `cons` waited on the one before through memory.
  `reverse` 7.0 to 4.6 ms (2.70 to 1.79 times Shen/Scheme).
- **Known pairs** (2026-11-01, M3 Max). A bit per slot, set where `cons?` falls through, so `hd` and `tl` skip the
  tag check. List patterns 7-20% faster. Kept across labels from 2026-11-02.
- **Known pairs through register code** (2026-11-17, Apple M3 Max at load 2 to 4, against the commit before). They
  were dropped after every instruction that was not one of those that keep CACHE, so in typed register code a `tl`
  after a `fix-` and a `word-box` tested the pair again. Now only a call, tail call, return, handler push, jump or
  loop head ends them, and a `float-box` or `word-box` into a slot drops that slot's; nothing else in register code
  writes a slot. Typed `take` over 5,000 fixnums 26.1 -> 24.9 ms, merge sort of 20,000 61.6 -> 59.4, twelve
  alternating rounds, minimums 2% lower; the rest within noise. `tests/native.shen` boxes a word over a slot known
  to hold a pair and reads it with `hd`, which crashes if the slot's bit stays.
- **Known struct lengths** (2026-11-17, Apple M3 Max at load 3 to 4.7, against the commit before). A struct's reader
  is `shen-jit.struct-ref`, element K of a struct of N elements: `<-address`, but testing that the value is a vector
  at least N long, so the JIT keeps, per slot, the least length found, as it keeps known pairs, and the struct's
  other reads of the slot are one load. Not the tag, which a prototype tested and which cost open code, where each
  call of a reader runs its body, 6 to 20% ("Struct reads checked once per value", under "Modules and typed
  programs"). A vector shorter than its struct now raises at any field, `struct: X is shorter than its struct`. Ten
  alternating rounds: untyped and sealed, four fields of each of 1,000 structs 10,000 times 36.7 -> 29.1 ms, building
  a buffer 48.8 -> 45.4, views 118.7 -> 114.6, a view's length 12.7 -> 11.2, copies 76.4 -> 73.9; open code, JSON,
  HTTP and typed code within 2%. Typed code keeps `shen-jit.field`. **Found on the way:** `src/lowerer/tokl.shen`
  gave the host no arity for `shen-jit.tagged?`, so the typed predicate, a struct's helper, was compiled to a call
  through `fn`, one argument at a time, in every typed test of a struct's kind and pattern of a union; with the
  arity, a typed match over 1,000 shapes of a union of two structs, 2,000 times, 58 -> 5.7 ms.
- **Loop registers, modelled first** (2026-11-02, M3 Max). Hand-written arm64, slots against registers: control
  loop 0.554 to 0.50 ns, `absvector-read` 1.07 to 1.05 ns, `reverse` 1.17 to 0.79 ns only with no frame stores in
  the loop. Counting loops gain 2-10%, not worth the 200-300 lines first estimated.
- **Loop registers, narrow version** (2026-11-02, M3 Max, A/B). Code looping through a self tail call, with no
  handlers and no calls but tail calls, keeps slots from 2 up in registers (frames up to 8 slots on arm64, 4 on
  x86-64), written back before C may collect or raise. About 70 lines. Canonical 0.981 open and 0.978 sealed, other
  drivers 0.991 and 0.973. Slower: `shen.sysfunc?` 11-15%.
- **What the model missed** (2026-11-02, M3 Max). `reverse` of 1,000 elements got slower run directly (1.6 to 1.8
  ns), though the same machine code ran at 0.82 ns in the model. A list surviving a copy was scattered: a scattered
  model list took 1.64 ns in registers and 1.63 in slots. The fix went in the collector.
- **Store-to-load layout** (2026-11-02, M3 Max). With values in slots, the control loop takes 0.55, 0.67 or 1.48 ns
  depending only on where a parameter's load sits after its store. Loops in registers do not vary.
- **Rejected: fewer instructions in `reverse`** (2026-11-02, M3 Max). Operands straight from CACHE (4 fewer) and
  `cons` moving the heap pointer first (2 fewer) read 1.001 and 1.013 overall. Keeping the next call's value in
  CACHE instead of the last result made `reverse` 12% slower.
- **Rejected: `(tl X)` computed after `(cons (hd X) Acc)`** (2026-11-08, M3 Max). In a self tail call
  `(rev (tl X) (cons (hd X) Acc))`, `tl X` goes to a temporary and is moved into X's slot after the `cons`, which
  still reads X. Computed last, it could go straight there, legal where X is known to be a pair. Modelled first
  with `lib/native.shen`, the lowerer's own code for a 1,000-element reverse against the same code with `tl` last and
  no move, 200,000 runs, three alternating rounds: 4.13-4.14 to 3.93-3.94 G instructions, but 0.97-0.99 to
  1.04-1.07 G cycles, 0.23 to 0.25 s. Taken early, the load of the next cell overlaps the `cons`; taken last, it
  delays the next round's tests. The JIT's order is the better one, so the lowerer was not changed. Other CPUs may
  differ, and a loop whose arguments make a call between them was not measured.
- **Dead stores in pattern tests** (2026-11-02, M3 Max). A general "dead after one read" was deferred on
  2026-11-01: slow paths would have to store first, and the collector would not see the value. The narrow form
  skips a store only before a fused test with no slow path after which the slot dies. A/B: list pattern rows 38-46%
  faster, canonical 0.99 open and 0.984 sealed.
- **List walking** (2026-11-03, M3 Max, A/B). In register loops, moves, constants, `hd` and `tl` write straight to
  the slot's register, and `cons` tags into its destination. `reverse` of 32 items 33.0 to 25.2 ns (Shen/Scheme
  25.9, earlier prototype 29.3); canonical 0.97 open, 0.973 sealed.
- **Rejected: registers for all tail-calling code** (2026-11-03, M3 Max). Five eval cases failed, and the 12-clause
  list pattern took 1.25 times as long, as such code keeps nothing in CACHE.
- **Rejected: spare registers as copies of slots read** (2026-11-03, M3 Max, A/B). About 70 lines of state. A
  nested pattern's late mismatch 0.92-0.99, 12-clause pattern 1.00, canonical 1.007 open and 0.996 sealed.
- **Rejected: new closures and `symbol-kind` results in CACHE** (2026-11-03, M3 Max). Closure creation 3.0 against
  3.0 ns, `variable?` 1.04 against 1.05 ns.
- **Loop registers past fused tests' slots** (2026-11-03, Ryzen VM, A/B). A top slot holding only a fused test's
  unstored result no longer counts. x86-64 has two loop registers and the control loops were one over: 0.67 of
  their time (0.065 to 0.043 s), canonical 0.984.
- **Type tests leave the value in CACHE** (2026-11-03, A/B). Five lines. Ryzen VM 0.98, `nested list pattern
  (matching)` 0.56 (12.6 to 7.1 ms, Shen/Scheme 0.52 there 8.0); M3 Max 0.993, the same row 0.93.
- **Rejected: `hd` and `tl` loading straight into CACHE** (2026-11-04). No gain on the Ryzen VM, and on the M3 Max
  patterns of 16 and 24 elements took 1.2 and 1.5 times as long.
- **List walks are not bound by dependent loads** (2026-11-04). Corrects an earlier conclusion: walking a pattern
  takes 0.20 ns per element on the Ryzen VM and 0.14 on the M3 Max up to 12 elements, about one cycle.
- **Four loop registers on x86-64 outside Windows** (2026-11-05, Ryzen VM, in alternation with the build before, best of 3 to 5). `r11` and `r10`, which only
  code written by hand used, hold slots too, as Windows already had four, and wait in the frame around a call to C that keeps them live. About 15 lines net. Kernel rows 0.940, from 0.402 to 0.377
  of Shen/Scheme 0.53, others 0.930. `reverse (32 items)` 0.77, level with Shen/Scheme, `list traversal` 0.74, `list membership` 0.67 to 0.71, many literal and type tests 0.75, `compile pipeline` 0.978,
  `bytecode VM` 1.00, as `exec` makes real calls. Workloads never used for tuning 0.94 to 1.00. The slower rows checked were placement. Alone, with the code shifted by 0 to 8 definitions: `match list (single
  clause, not matching)` 1.00 (1.33 in the suite), `allocating recursive call` 0.93 to 0.96 (1.06), `recursive list rebuild` 0.92 to 1.13 (1.10), and `reverse` 0.74 to 0.76. `literal float equality (false)`, 1.24, was not timed alone.
- **Rejected: registers for only some of a loop's slots** (2026-11-05, Ryzen VM, one binary switching policy, in alternation, against all or nothing, best of 3 to 5). Of the kernel suite's 30 loops that call nothing, 18 miss the four registers,
  13 of them by one slot; of the benchmarks' 55, 18 miss. Any slot could take a register, about 50 lines. Slots used most, by count of instructions: kernel rows 1.000, others 1.002, `match list (single clause, matching)` 1.55, as such code keeps nothing in CACHE. The first
  slots: 1.011 and 1.010, `match list (multiple clauses, matching)` 2.02. Those used most, only in frames of up to 6 slots, to leave big patterns alone: 0.995 and 0.996, `bytecode VM` 0.95, its `env-lookup`, but `compile pipeline` 1.04. Up to 5 slots: 0.999 and 0.999, `bytecode VM` 1.00, `compile pipeline` 1.04. Workloads
  never used for tuning 0.97 to 1.00. No net gain for the code.
- **Slots are not slow on Zen 3** (2026-11-05, Ryzen VM, hand-written chains). A store and a reload of the same slot add nothing to
  a chain of additions at any base register, 0.216 ns a link with or without them, and about one cycle when the frame pointer
  moves between them, as across a call, 0.432 ns. So `rbx` as the frame pointer costs nothing against `rbp`.

- **Two more registers for results read again soon** (2026-11-06, Apple M3 Max and Ryzen 5 5600X VM, A/B against the build before, alternating). S4 and S5 hold slots read within 8 instructions, or what CACHE held when it changes, in code with no homes and no raw values; every slot is still written. Found chasing `--seal` on `bytecode VM`, where `exec` stores a part of a pattern and reloads it a few instructions on.
  - **Alone, 10^6 runs at depth 9, best of 7.** M3 open 0.551 to 0.535 s, sealed 0.587 to 0.535, so sealing no longer costs anything there; Ryzen open 0.863 to 0.777, sealed 0.838 to 0.755. A 10% gain on the Ryzen was not expected, as a slot's store and reload alone cost it nothing at any base register, and what gives it there is not known without counters.
  - **Suite.** M3, 3 rounds at 10 times the run counts: open 0.99 over 85 rows, VM 0.96, pipeline 1.00, no group slower; sealed 1.00, VM 0.91. Ryzen, 2 rounds: 1.00 over 87 rows, VM 0.90, pipeline 0.98, control flow 1.02, patterns 1.03. Results match on every row.
  - **Independent.** M3 0.95 to 1.01, the kernel suite 1.00 and THORN 0.98 to 1.00; Ryzen 0.97 to 1.00. No compile-time cost shows.
  - **Slower rows, on the Ryzen.** `match list (single clause, not matching)` 1.33 is placement: its hot path is the same instructions, and with the code moved by nops that run only on entry it reads 64.8 or 86.4 ms by offset, 64.8 before. `shen.<-dict` with a missing key 12.5 to about 13.4 ms, 12.7 to 13.9 by offset, may be a small real cost on a path that raises.
  - **Two bugs on the way, which the eval cases caught at once.** A result loaded through a kept register that CACHE was about to move into, and a call's result moving CACHE, which by then is the callee's. Passed after: fast tier, `make test-differential` also under `SHEN_JIT_GC_STRESS=1000`, the stress suites, `make test-x86`.

- **Kept registers across labels** (2026-11-06, Apple M3 Max and Ryzen 5 5600X VM, A/B against the commit before, alternating). A label keeps what all the ways into it agree on, as CACHE does, instead of dropping them.
  - **Alone.** `bytecode VM` depth 9: M3 open 0.536 to 0.516 s, sealed 0.532 to 0.494, so sealed now leads open as it should; Ryzen open 0.777 to 0.739, sealed 0.766 to 0.722. `compile pipeline` depth 7, M3: open 0.1307 to 0.1293, sealed 0.1288 to 0.1256.
  - **Suite.** M3, 3 rounds: 1.00 open and sealed, VM 0.98 and 0.95, pipeline 1.00, results the same. Ryzen, 2 rounds: 0.99, VM 0.96, pipeline 0.96. Independent: M3 0.93 to 1.02, the kernel suite 1.00; Ryzen 0.96 to 1.02, the kernel suite 1.00, THORN 1.01 to 1.02.
  - **Rejected: reading past labels and jumps too, when deciding what to keep.** More to choose from, but no better alone (VM sealed 0.500 against 0.494, pipeline sealed 0.1273 against 0.1256), and in the suite on the M3 `compile pipeline` read 1.04 open and 1.06 sealed, which alone it did not.
  - **Against Shen/Scheme 0.54, normal mode, after this.** Ryzen: `bytecode VM` 0.91, from 1.05 before these two changes, and `compile pipeline` 1.05. M3, before this one: `bytecode VM` 0.88 and `compile pipeline` 1.06.
- **Rejected: memory caches without the limits they do not use, and small code generation changes** (2026-11-22, Apple
  M3 Max, load 2.5 to 4.3, against the commit before). From an outside agent's branch, reviewed and measured that day.
  Each cached memory recorded whether code reads or stores through it, to skip computing, saving and reloading the
  limit it does not use and the read-only test of one only read; calls that refill the caches stopped saving them; a
  constant byte index, constant shift counts and `fixnum?` got shorter code; only self loops aligned their body.
  Correct on review, 86 lines more, and nothing moved: the numeric programs boxed and with registers within 1% (matmul
  0.321 to 0.320 s, heat 0.518 to 0.515 s), JSON from a reader 2.5 ms before and after, framed 2.9 to 2.8 ms, the
  bench suite 1.00.

### Branch shapes and code placement

- **Comparisons fused with branches** (2026-11-01, M3 Max). With other changes, `fib` 30 6.0 to 5.2 ms. Fused only
  where the slot is written before read on both paths, as 2 of the kernel's 2,643 pairs reuse the result.
- **Aligned loop heads** (2026-11-02, M3 Max). One instruction added on a cold path made `match list (single
  clause, not matching)` 24% slower. 16 bytes fixed that row, but a 32-item list walk still took 12 or 17 ms by
  what compiled before it, and canonical rows moved up to 40% between builds. Now loop heads take 32 bytes, and a
  body only when it loops, so calls run no padding, with one local patch to SLJIT. A/B: canonical 0.988.
- **Rejected: aligning the fill's paired stores** (2026-11-02, M3 Max). `vector create (big)` takes 22 or 30 ms by
  the heap pointer's parity, flipped by a file name five characters longer. The fix made other sizes up to 17%
  slower.
- **Rows that move with layout** (2026-11-02, M3 Max; 2026-11-03, Ryzen VM). `list traversal (32 items)`, `match
  vector` and `symbol? (true)` moved 15-40% between canonical runs of builds that do not touch them, and not at all
  alone. On the Ryzen VM, `literal integer equality (false)` and its identical float twin take 0.098 or 0.151 s.
- **Rejected: testing a shared clause test once before the chain** (2026-11-03, M3 Max). The 12-element pattern
  went from 22 compares to 12, and `match list (multiple clauses, matching)` stayed at 5.1 ns: the compares are
  predicted.
- **Exit tests out of line in loops** (2026-11-03, A/B). `=` with a constant whose true branch is only a return
  jumps to it from a stub, so a turn takes one jump instead of two. Ryzen VM 0.982 open and 0.975 sealed; M3 Max
  0.954 and 0.972. Slower: realistic pipelines 2-5%, whose short-list loops exit on their first test. **Rejected:**
  the same in all code, which also turned pattern clauses into jumps (pipelines 1.03-1.07).
- **A loop's way out jumped to, by the lowerer** (2026-12-02, Apple M3 Max and the Ryzen VM pinned to a core, against
  the commit before, alternated runs). An `if` puts its then branch inline and its else after a label, so a typed
  loop written exit first, `(if (fx>= I N) Acc (Loop ...))`, jumped twice a round: over the exit, and back. In a
  loop, a test of two fixnums or words in registers whose else goes round and whose then leaves is now turned
  round, so a round falls through and only the way out jumps. The kernel's, the port's and the benchmark programs'
  code is byte-identical, as only typed code has such tests. Nanoseconds a byte over 1 MiB, M3 then Ryzen: a sum
  over a view 0.75 → 0.50 and 1.08 → 0.87, over its storage 0.50 → 0.37 and 0.65 → 0.51; a fill over a view
  0.75 → 0.52 and 1.16 → 1.16, over its storage 0.50 → 0.40 and 0.65 → 0.44; a 16-bit sum 0.51 → 0.51 and
  0.98 → 0.87. The typed numeric programs, M3 then Ryzen: matmul with rows of 25 to 100 9-17% and 9-12% faster,
  with rows of 400 and 1000 1-2% slower and 4.5% faster; spectral 1-4% slower at every size from 50 to 1600, and
  within 1%; heat from 3% faster to 2% slower by width, and within 1%; mandelbrot, nbody and the path tracer
  0-3% faster. Spectral's inner loop is the same instructions at the same alignment, only turned round, and
  matmul's turned by hand in the old build lost the same 2% on the M3, as it did with the code shifted by up to
  six unrelated definitions: the M3 runs a long float round with its test falling through a little slower, for
  no reason found. The independent workloads were within noise: kernel suite 1.00 on both, THORN 0.99-1.02.
- **Rejected: a loop's raising branches after the code** (2026-12-02, Apple M3 Max and the Ryzen VM pinned to a core,
  against the commit before, with the code shifted by 0 to 6 unrelated definitions, three rounds each, alternated). An
  `if` puts its else after its then, so in a loop a round that passes an access's index test, whose else only
  raises, jumps over the raising code, or, where it goes round, jumps back from past it. Kept apart while the
  function was lowered, with the float and word registers it found and the backtrace's marks of the inlined calls
  around it, and emitted after the function's last instruction, the raising code left the round to fall through to
  its `again`: 46 lines more of the lowerer, 15 functions lowered otherwise, and the kernel's and the port's code the
  same. On the M3 no byte loop moved. On the Ryzen, a fill of a view 0.48 → 0.47 ns a byte, but a 16-bit sum over
  one 0.87 → 0.97 at every shift, and the sums over storage, alone and inlined, traded 0.51 and 0.65 at five shifts of
  six. The JIT weighs a slot's uses between a loop's head and its last `again` eight times those after it, so the
  raising code no longer counted for the loop: in the 16-bit sum the view's length went to a slot, read twice a
  round, and the sum to a register, where before the sum was stored and read each round, and the round took longer
  though it jumped once where it had jumped twice.
- **What an error's message costs a loop** (2026-12-02, Apple M3 Max, one build, three runs, and the Ryzen VM). A loop over storage
  whose round tests its index with `buffer.index` and raises with a message made by calls, `(error "... ~A ..." ...)`,
  took 0.65 ns a byte, against 0.52 for one that tests `(fx< I Length)` alone and raises with a fixed message. With
  the messages swapped, the first's tests with fixed messages took 0.65 and the second's with a message made by calls
  0.52. The message costs nothing, as the calls that make it run only where the loop raises, after the round's path;
  the 0.13 ns is the first's second test, `buffer.index`'s that the index is not negative, and its branch. One
  unsigned comparison, as `buffer.below?` makes, tests both ends. On the Ryzen VM pinned to a core, at every shift of
  0 to 6 unrelated definitions: 0.866 and 0.649, and swapped 0.866 and 0.651.
- **`-falign-functions=32`** (2026-11-04, A/B, six rounds). An unrelated C edit moved `sj_equal` off a 32-byte
  boundary, and 32-item vector equality read 1.32 on the Ryzen VM. Ryzen VM 0.993 open and 0.990 sealed; M3 Max
  1.000 and 1.007. Not a general gain; kept for stability.
- **Rejected: a fact that a slot holds no object** (2026-11-04), to spare chains of fixnum compares the tag test.
  An unsound timing build: 0.40 to 0.24 ns per compare at 16 on the Ryzen VM, 0.25 to 0.22 on the M3 Max, and
  `match list` did not move. A correct version needs a lane for objects, and only 30 of 2,207 `=` tests have this
  shape.
- **Rejected: long NOPs in loop padding** (2026-11-05, Ryzen VM, best of 5, against the build before). A loop head's padding runs on
  entry, up to 31 one-byte NOPs. Filled with few long ones: kernel rows 0.998, others 0.998, `list membership (first item)` 0.74,
  `string get tail (short)` 0.87, the realistic programs within noise. A second patch to SLJIT for no gain on real programs.
- **Rejected: cells and constants below 2 GB on x86-64** (2026-11-05, Ryzen VM, best of 5, against the build before). With
  `MAP_32BIT`, SLJIT writes `cmp rax,[abs32]` where a 10-byte move and a load were, with no change in the JIT. Kernel rows 0.997,
  others 0.994, the realistic programs 1.00, workloads never used for tuning 0.94 to 1.03. `literal symbol equality` 0.88, but `literal
  float equality (false)` 1.50 and `match list (multiple clauses, not matching)` 1.33: such rows move by whole cycles either way.

### Constants and arithmetic

- **Constant operands** (2026-11-01, M3 Max, campaign). A literal is no longer copied to a slot and read back.
  Timed rows 12% faster on average, control loops 30-50%; 1.14 to 1.00 times Shen/Scheme.
- **Fixnum immediates** (2026-11-02, M3 Max, A/B). In `+`, `-`, `*`, comparisons, and constant indices below 4096
  in `<-address` and `address->`. About 50 lines. Canonical 0.977.
- **Mixed arithmetic before the dispatcher** (2026-11-02, M3 Max). Native code allocates the real and calls a
  helper that only computes. 4.9-5.3 to 2.8-3.1 ns (earlier prototype 1.96). **Not done:** inline floats, which
  would need floating-point registers in every prologue.

### Equality

- **Inline `=` by tag pair** (2026-11-01, M3 Max). `=` calling C was 54% of samples in the realistic benchmarks. A
  64-bit mask indexed by the two tags leaves only two pairs, two objects, or a fixnum and an object for C.
- **Structural `=`** (2026-11-01, M3 Max, campaign). Identical heads and same-header strings settle inline by
  words. `list equality (true)` 1.10 to 0.39 s, literal string equality 0.87 to 0.32 s, both 0.35 times
  Shen/Scheme.
- **`=` with a fixnum constant** (2026-11-02, 2026-11-03, M3 Max). Tests only the other value's tag, 4 instructions
  instead of 11. Objects other than reals are unequal before C, and a value result comes from the flags: failing
  1.61 to 1.34 to 1.08 ns (earlier prototype 1.08). **Rejected:** testing the header inline, which took the fixnum
  cases 0.75 to 1.00 and 0.88 to 1.25 ns.
- **`=` with a short constant string** (2026-11-03, M3 Max, A/B). Up to 32 bytes, against immediates. True 3.2 to
  1.05 ns (earlier prototype 1.64), canonical 0.971. **Rejected:** the same for constant reals, which helps only
  non-integral literals, as integral reals from 2^53 on equal more than one fixnum.
- **`=` on two variables** (2026-11-03, M3 Max). A fused test settles two values with tag bit 0 clear (fixnums,
  specials, symbols) with one test. **Rejected:** that test in every `=`, where differing took an extra jump
  (membership 1.06-1.10 times as slow).
- **Integers against reals, exactly** (2026-11-05, Apple M5, load about 25, against the build before). `=` and the
  comparisons turned the fixnum into a double, so from 2^53 up `=` was not transitive: `(= 2^53+1 r)` held for the real
  2^53, unification of `[X X X]` with `[2^53 r 2^53+1]` depended on the order, and keys that were `=` hashed apart. Now
  the real is truncated and the integers compared, in C, and the inline comparison of a real with a fixnum leaves for
  that when the fixnum is past 2^53. `(< fixnum real)` in a loop 0.18 s to about 0.20 s per 10^8 in the runs it moved, in
  noise; only a real with a fixnum takes the new test. THORN's steamroller, thm13 and rcc10: 3.69, 27.9 and 20.4 G
  instructions before and after, and the same inferences.
- **A fixnum constant loaded as a double** (2026-11-06, Apple M3 Max, load 3 to 5, best of 7, 2x10^8 iterations, against
  the build before the entry above and the one after it). That test was not noise with a fixnum in a variable: 0.337 to
  0.386 s, 1.16 times the cycles. With a constant it cost 1.12 times the instructions and no cycles. Reals meet constants
  often, as `4.0` reads as 4, so a constant a double holds exactly is now loaded as one, with no tests: `(> X 4.0)` 0.369 to 0.312 s,
  a boxed Mandelbrot of 1000 by 200 0.506 to 0.498 s and 14.57 to 13.85 G instructions, and `bench-numeric`'s boxed programs 4.34 to
  4.28 G cycles, where they took 4.23 before the entry above. The variable case keeps its cost. Independent workloads:
  the same. **Rejected:** only leaving out the range test for such a constant, which saved the instructions and no cycles.
  On x86-64 (a Ryzen 5 5600X VM, gcc 9.4, idle, best of 11, wall time): `(> X 4.0)` 0.475 to 0.346 s, the Mandelbrot 0.642 to
  0.617 s, the variable case 0.362 to 0.421 s from that test, and `bench-numeric`'s boxed programs and independent workloads
  the same. The variable case also read 0.421 to 0.448 s with this change, which leaves its code alone: with up to 5 more constant
  additions ahead of it in the function, which move its slow path, this change's ratio ran from 0.87 to 1.06, so that is where the code lies.
- **`=` on deep terms** (2026-11-05, Apple M5, load about 20, against the build before). `=` recursed on heads and
  elements, so a 300000-deep term overflowed the C stack past `trap-error`. It cannot raise, so past 256 levels of
  recursion it continues in `equal_deep`, with a list of its own on the heap. **Rejected:** deferring through one such list
  from the first level, 0.19 to 0.30 s on 20-element lists of 3-element lists, and a depth passed as an argument, 0.24 s.
  The depth in a static, as threads take turns: 3.87 to 4.55 G instructions on those lists, about 6 per recursion;
  kernel suite 3.17 G within 0.3%, THORN's thm13, rcc10 and yql within 0.5%, the same inferences. A cycle overflowed the C stack
  before, and still ends the process, now by a message once the list would pass 2 GiB, which its doubling reaches at about 1.1 GB, or past 2^31 steps (a self-containing absvector of 2 elements about 1 s and 1.1 GB, of 1 about
  12 s). Shen/Scheme runs on and grows. Testing values before queuing them, as `sj_equal` does (2026-11-06, Apple M3 Max): a term nested
  5M levels through its heads left a tail waiting at each level, 238 to 302 MB of maximum resident memory, and now takes 157 MB, about the terms alone.
- **`=` against the stack limit** (2026-11-06, 10^7 compares of 20-element lists of 3-element lists, best of 9 to 11: Apple M3 Max,
  clang, load 3 to 5; a Ryzen 5 5600X VM, idle, gcc 9.4 and clang). **Rejected:** comparing the frame address with `c_stack_limit` in
  place of the depth, through a static pointer as `=` has no vm. It is no simpler, and its time against the depth's has no direction: 1.01 on the M3, and on the Ryzen 0.99 with gcc,
  0.83 with gcc aligning functions to 64 and 1.11 with clang. A first reading promised 0.83 with gcc too, on a build of the same comparison code that read 1.009 s where this
  one reads 1.201 s, so on x86-64 this row says little below 20%. What the depth itself costs is as unclear, from before `equal_deep` to after it: 1.19 to 0.86 s
  on the M3, with 1.12 times the instructions, and on the Ryzen 1.05 to 1.22 s with gcc, 1.13 to 1.20 s at 64 and 0.91 to 0.95 s with clang. Independent workloads did not move on either.

- **`=` with its depth as an argument, and pairs in a loop of their own** (2026-11-10, Apple M3 Max, load about 13,
  median of 3 interleaved runs of `tests/bench/equality-structure.shen`, against the build before). The pair walk
  became a function apart, entered directly for a head that is a pair; strings and buffers take their size from
  their layout instead of the general size switch; a fixnum against a real tests equality instead of an ordering.
  The depth became an argument, which a worker runtime per OS thread needs, and here costs nothing: small trees
  53.7 to 41.8 ms, a fixnum against a real 37.1 to 20.5, mixed pairs and vectors 37.4 to 30.6, buffers 0.88 to
  0.92, lists and strings the same. It came from the worker experiment ("Structured workers"), where adding a case to the size
  switch had made trees 1.25 to 1.35 times as slow. **Rejected** there: moving byte comparison out of the
  comparator (33-byte buffers 1.5 to 2 times as slow), outlining every case but pairs (numbers 1.13), and
  calling the comparator from the JIT without its Boolean wrapper (1.72 at another placement).

### Allocation, lists, vectors and strings

- **Inline fast paths** (2026-11-01, M3 Max, against Shen/Scheme 0.52). Type tests, `<-address`, `*`, `absvector`,
  closures and handlers, with the `=` work and label lowering: overall 2.38 to 1.35 times Shen/Scheme.
- **Allocation primitives** (M3 Max). `@p` as one allocation (2026-11-01): `tuple create` 51 to 20 ms. `absvector`
  filling two words at a time (2026-11-02): 10^7 objects of 100 elements 0.32 to 0.19 s. A run of `cons` checking
  the heap once (2026-11-03): `[a b c d e f | X]` 5.6 to 5.1 ns, with the leaf change.
- **Constant-length `absvector`** (2026-11-02, M3 Max, A/B). Up to 15 elements, no loop, no length tests.
  `absvector create (small)` 2.25 to 1.5 ns open (earlier prototype 0.91), canonical 0.981. **Rejected:** dropping
  its fill value's test (2026-11-03), 1.41 against 1.43 ns.
- **Strings** (M3 Max). `tlstr` inline (2026-11-01): `string get tail` 0.75 to 0.23 s. `cn` inline (2026-11-02):
  prepending a character 10.2 to 4.3 ns; its copy in whole words (2026-11-03): 4.8 to 2.9 ns (earlier prototype
  4.1). **Rejected:** unaligned stores for the second string, 1.43 times as slow when the first's length is not a
  multiple of 8.
- **Rejected: `reverse` in C** (2026-11-03, M3 Max). 32 against 37 ns for 32 elements, but 3.3 against 2.4 for one
  and 320 against 233 for 256. `append` in C did pay (2026-11-02): 32 elements 61 to 32 ns.
- **Not done: touching the heap at startup** (2026-11-03, M3 Max). `absvector create (small)` takes 1.35 ns in the
  campaign and 0.92 alone, as the first row to fault in the semispaces, about 4 ms. Every process would pay that
  and 32 MB resident.
- **x86-64 allocation is bound by memory** (2026-11-03, Ryzen VM). `tuple create` 2.2 ns for 32 bytes and a `cons`
  1.1 for 16, about 14 GB/s against about 28 on the M3 Max. The cause, and what lifted it, are under "One allocation area".
- **Rejected: prefetching ahead of the heap pointer** (2026-11-05, Ryzen VM, a model in C of bump allocation over 32 MB twice). `prefetcht0`
  or `prefetchw` at +2048 bytes: 32 bytes 1.79 to 1.50 ns, 16 bytes 1.04 to 0.93, at nearer distances less, for one more instruction at each
  allocation. One area does better with none.
- **Rejected: clearing chunks ahead of the heap pointer** (2026-11-05, the same model). `memset` or `rep stosq` over 4 KB to 1 MB: 32 bytes
  1.79 to 2.24 ns at best, as the lines are still read. `clzero`, which would not read them, is hidden in the VM.
- **Inline `tlstr` made large strings in the semispace** (2026-11-10). Inline `cn` sends a result of 32K words or more to
  C, which makes it a large object; inline `tlstr` did not, so such a string was copied by every collection, and at
  `SHEN_JIT_MAX_HEAP`, in the reserve a caught "out of memory" opens, it could take what C refuses. One comparison.
  The test of it in `tests/cli.sh` failed only about one run in 15 before, as whether the reserve is open when `tlstr`
  runs varied from run to run.
- **One test for a vector and its length** (2026-11-14, Apple M3 Max, against the build before, three alternating
  rounds, best of 5). At a constant index i, `<-address` and `address->` tested the header's type and then its length.
  The header less that of a vector of length i + 1 has its low bits clear only for a vector and its top bit clear only
  for a length above i, as lengths are below 2^56, so `sub`, `tst` and one branch replace `and`, `cmp`, `lsr`, `cmp` and
  two branches: a struct's reader is 9 instructions on arm64, not 12, and every check stays. `shen-jit.tagged?`,
  `shen-jit.vector?` and Prolog's `gc` test a length of at least 1 or 2 the same way. 10,000 passes over 1,000 structs:
  reading two fields 19.6 → 17.8 ms, reading one and writing it 16.7 → 15.0, a struct predicate as a test 24.2 → 23.7
  (24.1 → 19.9 with the code shifted by four unrelated definitions); `buffer.u8` over 64 KB 100 times, 96.1 → 92.6.
  The independent workloads were 0.98 to 1.00, and the benchmark suite, four rounds alternating which ran first,
  0.98: vector, absvector and tuple reads and writes 0.84 to 0.89, tuple patterns 0.75 to 0.79; the rows at 1.03 to
  1.04 include `symbol?`, `variable?` and `shen.sysfunc?`, which move with placement.
- **Closures that capture nothing, made once** (2026-11-19, Apple M3 Max, against 0.9). The kernel turns
  `(fn inc)` into `(lambda Z (inc Z))`, and every lambda or `freeze` that captured nothing still allocated a closure of
  three words each time it ran. Code holds only what the reader makes, so the closure cannot be a constant of lowered
  code; instead the loader, as it builds a code object, makes the closure of each nested code that a `closure` with no
  slots names and puts it in the slot that held the code, and the instruction loads it as a constant is loaded.
  Promotion takes it into the program space with the definition, as it does the definition's own closure, so isolates,
  images and the collector need nothing new; the loader runs only in the builder, which alone adds to that space, where
  the JIT, which any isolate runs, could not make it. A nested code that code written by hand also closes over captures
  keeps its slot, and both are made each time. Under `SHEN_JIT_GC_STRESS`, a call of `(define w N -> (fn inc))`,
  `(/. X X)`, `(/. A B (+ A B))` or `(freeze (inc 41))` allocated once and now does not; 10^7 such calls through a
  loop, median of five alternating rounds, 25.6 → 11.5 ms for the first two alike. 517 of the 1,527 `closure`
  instructions of stage 0 capture nothing: the program space grows by 12 KB (786 → 798 KB) and the heap at startup
  holds 359 fewer closures (live 279 → 270 KB). Beyond the target nothing moved: the independent workloads, run twice
  with seven rounds each while the machine's load was 5 to 10, were 0.97 to 1.03 and then 0.98 to 1.01, the first
  run's 1.02 and 1.03 not repeating, and startup, 40 alternating runs, 5.11 → 5.03 ms. Each evaluation of such a lambda now gives the same closure, as in
  Shen/Scheme, where before each gave a new one; a small definition inlined into its callers still gives each its own,
  which semantics records as a deviation. Such a closure also crosses to an isolate by pointer, where it was refused.
- **`str` of a fixnum without `snprintf`** (2026-11-22, Apple M3 Max, load 2.5 to 4.3, best of 3 interleaved, against
  main). From an outside agent's branch, reviewed and measured that day. `to_string` formats a fixnum with
  `format_int`, which `put_int` already used: 2,000,000 `(intern (cn "sym" (str N)))` 0.297 to 0.223 s. The same
  commit shares `is_type`, `made` and `grow_array` among the files that had copies, and `sj_dict_put` checks for fixed
  entries in the walk it already makes: the bench suite's `dict create` read 0.90, its other rows 1.00.
- **Stores into a fresh vector without checks** (2026-11-22, Apple M3 Max, load 2.5 to 4.3, best of 3, against the
  commit before). From an outside agent's branch, reviewed and measured that day. After `absvector` of a constant
  length, `absvector3`, a filled vector, or a checked access at a constant index, the JIT knows the vector's least
  length and, for one it allocated, that it is not shared, so a later access at a constant index below that length
  skips the tag, length and shared tests. The facts merge at labels and end at calls, jumps and loop heads, and hold
  across collections, as an object's length and sharing never change. 100,000,000 constructions of a three-field
  struct, each dropped: 0.356 to 0.269 s. Kept alive in a chain, copying dominates and the gain hides in the noise.
  The bench suite read 1.00. Not measured on their own: the length fact after a fused `tagged?` and the pair fact
  after `cons`.

### Errors and handlers

- **Lazy messages, quiet handlers** (2026-11-01, M3 Max). C errors build their message on request: from `value` 67
  to 11 ms. A handler ignoring its error gets no exception: `<-address` 10.4 to 5.5 ms.
- **`value` and `set` inline; errors as jumps** (2026-11-02, M3 Max, A/B). Under a quiet handler in the same code,
  failing `hd`, `tl`, `<-address`, `address->`, `value` and `set` jump to it. `value` under `trap-error` 6.1 to 1.8
  ns, failing `<-address` 5.5 to 1.85 ns, canonical 0.95 open and 0.946 sealed.
- **No handler stack at all** (2026-11-02, M3 Max, A/B). When only those jumps can reach the handler. `<-address`
  1.87 to 1.37 ns (earlier prototype 1.21), canonical 0.993. Undone on 2026-11-14, below.
- **A record for every handler again** (2026-11-14, Apple M3 Max and Linux x86-64 on a Ryzen 5, against the build
  with virtual handlers, two interleaved rounds each). Every `trap-error` pushes its record once more: the walk that
  found handlers only jumps could reach, their flag and their own push, pop and catch are gone, 54 lines of `jit.c`.
  Quiet handlers, the jumps to them and lazy C errors stay. Open and sealed suites, kernel, stlib and THORN gave
  1.016, 1.005, 1.013, 0.976 and 0.997 on arm64, and 0.996, 1.002, 1.001, 0.982 and 0.997 on x86-64. A million
  `(trap-error (hd X) (/. E false))` cost more, about 1.3 to 1.5 times on x86-64 whether `hd` succeeds or fails,
  and unsteadily on arm64, but in samples of 1 to 3 ms: a loop that does little but catch pays for the record.
- **Handler growth out of line** (2026-11-22, Apple M3 Max, load 2.5 to 4.3). From an outside agent's branch, reviewed
  and measured that day. Growing the handler array moved from `OP_PUSH_HANDLER`'s inline code to a slow path that
  publishes the stack top and saves raw registers around the call, so a failed `realloc` raises with a consistent
  stack; boolean results, raises and two slow paths share their emitters. Smaller code, no change in time: the bench
  suite read 1.00.

### Compile time and code memory

- **SLJIT without debug checks** (2026-11-02, M3 Max). Runtime 307 to 225 KB, JIT compilation about 13% faster
  (9,000 lambda forms 34 to 30 ms).
- **Freeing dead native code** (2026-11-02, M3 Max). A weak list frees the code of uncopied objects after a
  collection: 20,000 definitions through `eval` free 40,003 of 40,206 code objects, peak 122 to 114 MB, time
  unchanged. The profiler's 23% for SLJIT's allocator was its bias toward returns from the kernel: all compilation
  took 23 ms of 645. **Rejected:** bigger allocator chunks (1 MB), no change.
- **Compile-time cost of open inlining** (2026-11-03, M3 Max). Re-evaluating eight realistic definitions: 253 to
  310 µs a round, 269 without open inlining, 308 at depth 1, so most of it is the inlined code. Workloads outside
  the benchmarks lost 3 to 5%: open inlining 1%, the rest most likely backtrace bookkeeping.
- **A long literal list's constants** (2026-11-06, Apple M5, load 5 to 10, instructions retired, one run each, against the build before). A list past the 64 nodes that make one constant takes a slot per element, and adding each took a search that called `str` on both numbers of every pair, a `length` and an `append`. The search now tests `=` before `str`, and the pool is kept reversed with a count. `(length [0 1 2 ...])` by script, numbers: 1000 elements 0.93 to 0.14 G, 2000 3.75 to 0.39 G, 4000 15.35 to 1.34 G, 8000 62.72 to 5.11 G. Symbols, which never called `str`: 8000 7.97 to 6.72 G. Lowering the standard library, 3 runs each: 1.15-1.17 to 1.12-1.15 G. Only the lowerer's own generated files changed, so its output for the rest of the kernel, the bench programs and the ops tests is the same. Two NaN objects no longer share a slot, as `=` is false for them. **Rejected: `=` before everything,** in the search: 8000 numbers 5.11 to 4.03 G and symbols 6.72 to 4.02 G, but it would compare a closure or an absvector passed to `eval-kl` by structure, where nothing compares them now. **Still quadratic, not fixed here:** with `consumed_next` not calling `dead_after`, which allocates and clears a byte per bytecode word and scans for each cons of a run, 8000 numbers read 2.35 G and 16000 8.97 G, against 5.11 and 19.98. An index over the pool is not tried.
- **A cons chain with constant heads in one slot** (2026-11-06, Apple M5, load about 27, instructions retired, against the build before). Each cons of a run took a new slot, and `consumed_next` then walked the rest of the code for each, to prove the slot before it dead. The walk is the cost, not the byte per bytecode word it clears: reusing that array made no difference. A cons whose head is a constant, computed into a slot that is not a parameter's, now computes its tail in the same slot, which the next cons overwrites, so nothing needs proving. Long literals by script, one run each: 4000 numbers 1.34 to 0.67 G, 8000 5.07 to 2.38 G, 16000 19.96 to 9.09 G, 8000 symbols 6.64 to 3.98 G. What is left grows about 3.8 times per doubling, not profiled. A run with variable heads still walks: 4000 elements 0.83 G before and after. Kernel frames: 21,545 to 20,996 slots in all, and `shen.initialise-environment` 355 to 19; the largest is now 57. 3 rounds each: a 1000-element literal rebuilt 200,000 times 1.60 to 1.56 G, kernel suite 3.113-3.117 to 3.096-3.115 G, standard library lowering 1.12-1.15 to 1.11-1.14 G. proof-bench, same inference counts, steam 3.52-3.56 to 3.54-3.56 G, yql 4.48-4.49 to 4.45-4.46, thm13 25.70-25.91 to 25.75-25.94, rcc10 19.10-19.16 to 18.98-19.15. `make bench`'s suite read 1.03 overall and the independent workloads 0.74 to 1.22, but the suite's own control loops moved 1.01 to 1.23 under that load, so these say little. **Rejected: guarding on the top slot,** `D = Top - 1`, from a first version. It passed the kernel's check, but a chain in the last parameter wrote that slot and read it again, against what `docs/bytecode.md` guarantees, and the kernel has no such case. Leaving parameters out makes the top-slot test unnecessary. **Rejected: not walking in code past 4096 words,** sound and about as fast on these literals, as it cost every cons run in large functions a store, about one instruction a cons, including a kernel function of 4737 words.
- **An index over a code object's constants** (2026-11-06, Apple M5, load about 40, instructions retired, one run each, against the build before). Adding a constant still searched every constant before it, and the loader took each from the list by `nth`. Each builder now keeps a dictionary from a key to the constant's slot: a symbol, string or Boolean is its own key, a number `[n S]` with S what it prints, so 8 and 8.0 and 0.0 and -0.0 differ, and a list `[l ...]` of its elements' keys. A NaN and a value with no literal syntax get no key, so are never shared, as before. The loader walks the list once. It is `shen.dict`, portable to Shen/Scheme as a host; native `shen-jit.dict-find` is not. Against main with `dead_after`'s scan gone (#11), `(length [0 1 2 ...])` by script, numbers: 8000 elements 2.39 to 0.25 G, 16000 8.98 to 0.47 G, 32000 35.17 to 1.02 G; 8000 symbols 3.92 to 0.23 G; 8000 mixed 2.55 to 1.62 G; lowering the standard library, 3 runs each, 1.14 to 1.04 G. Against the build before #11, where that scan still dominated, 32000 numbers went 79.09 to 44.46 G. Only the lowerer's own generated files changed. The standard library's executable came out 64 KB bigger, but the same with the same semispace size: the symbols' cell array keeps the holes of symbols freed below the last one in use, and which those are depends on when collections fall.

- **Liveness buffers per compilation** (2026-11-07, Apple M3 Max, against the build before,
  five interleaved rounds). Reported by @pyrex41 in #17. Each `dead_after` walk allocated a visited-byte
  array and a work stack for the whole code object. They now belong to the compilation, with the visited
  bytes cleared before each walk, and are freed together at the end. Allocation failure keeps the store.
  Instructions retired: startup 31.94 to 30.93 M, kernel suite 3.121 to 3.094 G, stlib build 1.005 to 1.000 G.
  Two interleaved rounds of the benchmark suite gave the same 98 results and a time ratio of 0.977 over
  its 66 timed rows. The independent kernel, extension, contract and THORN workloads read 0.94 to 1.01
  of the earlier times; startup, about 4 ms, read 0.82.
  **Rejected: last-read pruning and generation marks.** On the same real workloads, the full #17 analysis
  added no benefit over buffer reuse, and generation marks matched clearing the bytes. A separate trial
  with a 4096-step work limit and no visited array made the kernel suite about 7.5% worse.
- **Long definitions in linear time** (2026-11-07, Apple M5, load 25 to 45, instructions retired, the table against the build before the constants' index; for the lowerer alone, main's lowerer and this one loaded into the same host). Five costs grew with the square of a definition's size. Fixing them: `mark` took the `length` of all instructions before and after each inlined call, and the builder now counts them. `add-code` appended each closure's code to the list, and now pushes it and keeps a count. In a named tail call, the test of whether a later argument reads a parameter's slot built a `union` of the variables of all later arguments at every argument. It now walks them once and stops at the first, and only when some variable of the code is in that slot, which in a frozen continuation none is. That nesting is what a Prolog clause body makes. `prim-arity` and `fixed?` scanned the 132 fixed names on every named call, and now look in a `shen.dict`, made on first use. The loader's `build_code` took each nested code with `nth` from the start. Each script below evaluates each definition, reading and installing included, and the figure after "read" is reading alone:

  | Definition | Main | This build | Read |
  | --- | --- | --- | --- |
  | A list of 6,400 inlined calls | 11.01 G | 5.01 G | 0.43 G |
  | 4,000 nested inlined calls | 2.28 | 0.36 | 0.27 |
  | A 400-clause `defprolog` | 2.37 | 1.62 | 1.40 |
  | A Prolog clause with 400 goals | 1.15 | 0.25 | 0.25 |
  | 3,200 lambdas | 0.76 | 0.49 | 0.44 |
  | 6,400 lambdas | 1.95 | 0.80 | 0.65 |
  | 12,800 lambdas | 5.95 | 1.39 | 1.16 |

  What the 6,400 calls still cost there was the search of the constant pool, which the index above now removes. The loader alone, this build with main's `loader.c`: 12,800 lambdas 1.73 to 1.39 G, 6,400 0.87 to 0.80. With the index and the reused liveness buffers, and the fixed names in a `shen.dict`, three alternating runs each: kernel suite 3.106-3.174 to 2.951-2.961 G, building the standard library's executable 0.823-0.839 to 0.760-0.765 G. Before those two, three runs each: lowering the standard library 1.147-1.150 to 1.046-1.051 G, kernel suite 3.153-3.174 to 2.975-2.988 G. proof-bench, 3 runs, same inference counts: steam 3.57-3.59 to 3.47-3.62 G, yql 4.49-4.61 to 4.44-4.61, thm13 25.83-26.33 to 26.14-26.35, rcc10 19.18-19.27 to 18.87-19.12, which is noise either way. The lowered output is the same: the generated files changed only for the lowerer itself, and with `Sealed` empty, where inlined code is marked, 15 shapes and the standard library's 326 definitions lower the same under both lowerers. **Rejected: walking the later arguments without the slot test first.** The Prolog clause stayed at 0.69 G, as each level walks all the goals after it. **Rejected: arities in the property list,** as `get` raises on a miss and formats a message. A table of 64 buckets by `hash`, from a first version, was about 0.3% faster on the kernel suite than the `shen.dict`, but the dictionary is code the kernel already has. **Not fixed:** `capture-index` appends each captured variable and takes a `length`, quadratic in a closure's captures, which are few.

  **Taken back, the same day, as they move no real work** (Apple M3 Max, instructions retired, median of 7, load about 3, against the merge). `add-code`'s count, the loader's cursor, and the test of whether `Env` has a variable in the slot before walking. The kernel suite reads 1.002, the stlib build 1.001, THORN set 1.003 and L 1.001, a list of 2,000 goals in one Prolog clause and 4,000 inlined calls 1.000. 4,000 lambdas in one definition read 1.91, and stay quadratic: that case works, and a pathological one gets no code.
- **Instructions and primitives found by hash, and sealed slots shared** (2026-11-22, Apple M3 Max, load 2.5 to 4.3, 5
  interleaved rounds, against main). From an outside agent's branch, reviewed and measured that day. The loader found
  an opcode or a primitive by scanning their names for every instruction; it looks them up by the symbol's hash in
  tables of 512 slots. Independent workloads, as fractions of main before and after this: standard library install
  0.99 to 0.95, extension tests 1.00 to 0.97, contract examples 0.99 to 0.96, kernel suite 0.98 both. A load also took
  a constant slot for each sealed function it called, owned by no code object, so each `eval` that called one kept a
  slot for good: 20,000 `eval`s of `(append [1] (reverse [2]))` ended with 44,546 slots on main and 24,333 now, where
  the program keeps one slot per target, shared once bound. The first version shared unbound slots too, so a later
  load bound an earlier forward call to a definition that was then unsealed and replaced, as after a failed module
  load, where its first call would have found the new one. A slot still unbound when its load ends now stays that
  load's; `tests/cli.sh` has the case.
- **Slow paths not counted ahead** (2026-12-04). From an outside agent's review. A compilation took room for two slow
  paths an instruction, and `copy-bytes` makes four, one for each operand's type and one for each that may be a
  pointer with a length, so a definition of a dozen copies wrote past the array: it aborted, or failed later with an
  error that had nothing to do with it. Slow paths go in blocks of 64 now, which never move, as slow paths point at
  each other, and an instruction makes as many as it needs; the return addresses of raises in inlined bodies, which
  nothing points at, are an array that grows. `tests/kl/eval-cases.kl` defines one of twelve copies. The jumps to
  labels, 6 an instruction, still fit: a string equality branch makes the most, 6.

### Prolog and byte-buffer primitives

- **Inline `shen.lazyderef`** (2026-11-04, M3 Max). Variables are 1.00-1.04 steps from their value, so the cost was
  the call. `hamilton` 0.63, Einstein 0.76, kernel suite 0.96, executable 14 KB smaller. **Rejected:** fewer checks
  in it, through facts for slots known to hold absvectors (best of 15): `hamilton` 0.97, kernel suite 1.01, stlib
  install 1.02, for about 30 lines.
- **Byte buffers stay checked and in C** (2026-11-03, M3 Max). Checks cost 0.52 ns of a read: 1.36 ns against 0.84
  with none. No unchecked mode, or check per loop, until a real program shows the need. Written in Shen, only
  `bit-not`, `rotate32` and `bswap32` could move, freeing about 21 of 230 lines of C.
- **A bound missing in the inline `newpv`** (2026-11-10). It read element 1 of the bindings before checking that there
  were two elements, so on an absvector of one it read and wrote the word after it, there the head of the next pair. The
  C path and the inline `gc` checked. One comparison.
- **`bswap32`, `clz` and `ctz` inline** (2026-11-19, Apple M3 Max, load near 3, executables alternated against the
  commit before). Every big-endian 32-bit read and store on a buffer swaps its bytes with `bswap32`, which called C,
  as `clz` and `ctz` did at the end of each run of a presence map in the TCP stack on the `net-dsl` branch: with
  `popcount`, 16% of its lossy run's samples went to `sj_primitive`. Each is now an SLJIT instruction behind a test
  of the tag, and of the range for `bswap32`, with C taking what fails, so the results and messages are C's, zero
  and the extremes included; the differential test agrees on arm64 and on x86-64 under Rosetta. A typed loop of
  3.3 million `buffer.u32-be` reads, 25.4 against 18.4 ms; the TCP lossy run 187.0–187.7 against 172.6–173.2 ms,
  its UDP echo 24.8 against 23.0. `make bench` and `make bench-independent` were not run, as nothing they time
  uses these primitives. `popcount` stays in C, as SLJIT has no instruction for it.
- **`copy-bytes` finds both bases itself** (2026-12-04, Apple M3 Max at load 7, against the commit before). From an
  outside agent's review. A loop that reads a buffer keeps its base and lengths in registers, the lengths 0 for
  anything but bytes, which sends every index to the slow path, as none is below 0. `copy-bytes` took that base too,
  but its test is that the start and the count reach no further than the length, which a count of 0 at 0 passes, so
  a copy of nothing into 42 or a string gave the destination back where C raises "bytes: 42 is not a byte buffer".
  A kept length may also be cut to the loop's widest access, which only sent more to C. It now finds each base as
  outside such a loop. JSON's 6,000 objects, five rounds alternated: encoding level, 4.24 to 4.41 ms against 4.26 to
  4.38.

### Not tried yet

- **A bump-allocated code region, and a flag per cell for `redefine`'s scan** (2026-11-03, M3 Max). SLJIT's
  first-fit allocator held 28-36% of samples when re-evaluating definitions and the scan 8%, in a loop that
  redefines the same names. Either adds code without simplifying anything.
- **Rotating loops, with the exit test repeated at the back edge** (2026-11-03). Its backward jump must meet the
  body label's state, and in open loops it would pass by the patched jump. No estimate.
  For typed loops, the exit put after the body was tried and rejected: "A loop's exit after its body, rejected"
  (2026-11-17), under "Modules and typed programs".
- **Stores of pattern parts used further on** (2026-11-03, M3 Max). What remains of the pattern rows (a nested late
  mismatch 5.5 ns, Shen/Scheme 4.0) was judged to need a register allocator.
- **First-argument clause indexing** (2026-11-04, M3 Max). Sound. `hamilton` 0.66 with `edge` split by hand;
  estimated 6% on `subset`, 4% on `queens-8`, under 1% on the kernel suite. A lookup in 1,000 clauses takes 2.784
  µs against 0.043 for SWI-Prolog with -O.

## The collector, memory, the guest stack and images

Cheney semispace copying with inline bump allocation and no write barrier; a guest stack scanned linearly with no root
maps; an image is the live heap after a collection, with relative pointers. Ratios are new time over old. "Kernel suite"
is the Shen kernel's own test suite, which mostly loads and typechecks code, and "`tak`" is Prolog `tak`.

### Design choices (2026-11-01)

- **Semispace copying.** The earlier prototype's generational collector had a `heap.c` of about 2,900 lines, with
  non-moving old spaces, remembered sets and root maps. The first collector and image code here took 439 lines.
- **Rejected: precise root maps and values in registers across calls.** They need root analysis in the compiler, the
  largest source of complexity in the earlier prototype, whose own trials rejected those registers (18.9% more code).
- **Rejected: a non-moving mark-sweep old space** (page types, free lists, an estimated 400–600 lines). Reconsider only
  if long-running programs with large live heaps become a real workload, or C needs stable addresses.
- **Pairs stay two words with no header.** Rejected: a header on every pair (half as much memory again per pair) and
  separate pair storage with its own scan cursor.

### What collections copy (2026-11-01, Apple M3 Max)

Gate: stop if collection stays under about 10%. Share of time and longest pause: kernel suite 13.4%, 2.2 ms; the suite
four times in one process 23.3%, 10.3 ms; `tak` 46.5%, 12.8 ms; realistic applications 2%, 0.4 ms. The image, assumed to
be the main cost, is 141K words (1.2 MB), while a suite run copies 77K–700K words per collection besides it. Over four
runs global cells grow from 4.4K to 145K, with about 72K interned symbols, mostly `gensym` names, and constant slots from
7.9K to 45K.

**`tak` is not evidence** (decided 2026-11-04). It needlessly allocates big vectors, which a kernel hook could improve,
and its time moves with where collections land: allocating 4% less took it from 0.130 to 0.165 s (2026-11-01, M3 Max).
Nothing in the runtime changes for it alone.

### Non-moving image region: built twice, dropped twice

- **2026-11-01, with a write barrier** (M3 Max, against the plain collector), about 100 lines. Every suite passed, under
  stress too. Kernel suite: 25% less copied, collection 46 to 44–45 ms, longest pause slightly up. Applications:
  collection about three times less, on 2% of their run. `tak`: no better. The tightest vector-write loop got 5–12%
  slower. Reverted.
- **2026-11-04, without a barrier,** scanning the whole image at each collection, about 80 changed lines, to see whether
  it made smaller semispaces pay. Ryzen 5 5600X virtual machine, against the code before at 32 MB, at 16 MB with and
  without it: kernel suite 1.06, 1.07; short lists 0.96, 1.01; deep recursion 0.95, 0.99; `tuple create` 0.74, 0.80. A
  collection on short lists at 4 MB took about 217 µs instead of 330, where a fifth was hoped for: reading 700 KB through
  cold caches is bound by memory as well. Reverted.

### The program space (2026-11-12, Apple M3 Max, against 0.7)

Step 1 of the parallelism redesign, on the `new-parallelism` branch, to evaluate it. Every symbol has a slot of a
reserved range per VM that never moves, in one of two tables, published or not, and an installed definition is copied
there with all it reaches. A pointer into the range is one test in the copier and is not followed, and the constant
slots of code there are neither scanned nor freed. `program.c` is 450 lines with its comments, and about 490 lines
changed elsewhere, images included.

- **How it differs from the image region tried twice** (above): no barrier and no scan. Only what cannot change is
  copied, so nothing there points into the heap; a definition that reaches anything else, such as a grammar loop's
  byte table, stays in the heap, and a check before copying makes sure it leaves nothing behind.
- **Live heap at startup** 824 to 149 KB; 595 KB of objects and 1,713 published symbols in the space.
- **Collection time,** median of 7, alternating: kernel suite 17.0 to 13.0 ms (wall 181.4 to 180.7 ms); loading
  `lib/datalog.shen` 6.0 to 3.0 ms (79.1 to 77.6); startup 4.4 to 4.0 ms.
- **Workloads never used for tuning,** 7 rounds: startup 0.87, kernel suite 0.98, extension tests 0.95, stlib install
  1.01, contract examples 0.97, THORN set 1.03, L 0.90, schubert 0.94, ec 0.92. A symbol reached is marked in place
  instead of copied, which the provers' terms are full of.
- **Benchmark suite,** best of 12 samples each: 0.98 overall, median 0.99; `vector create (big)` 0.81 and `absvector
  create (big)` 0.80, the rows whose collections copied the program most often; nothing above 1.02 but the equality
  group's control loop, 1.08, which runs nothing.
- **Given up, as decided:** code replaced there is never freed. `tests/cli.sh`'s check that native code goes back to the
  JIT now evaluates expressions instead of redefining a function. A small definition's inline body names its
  parameters, so those symbols are published with it, bounded by the code kept.
- **A bug on the way.** A promotion that failed halfway left copies of nested code in the space, naming the slots of the
  heap code they came from. An image then marked those slots as the program's, so collections stopped scanning a live
  heap definition's constants, and a grammar loop's byte table moved under it. `make test-lib-stress` caught it, in the
  JSON image test. The check before copying keeps it from happening, and a copy that still fails, out of memory, names
  no slots and puts back those it changed.
- **Found in passing:** `tests/cli.sh`'s constant-reuse check fails to run on `main` too: its script stops on a free
  variable, `X`, so the check passes without testing anything.

### Global slots in the VM (2026-11-12, Apple M3 Max, against the program space above)

Step 2 of the parallelism redesign, on the same branch. A global's value leaves the root array for a slot inline after
the VM, in its own block of address space, committed as numbers grow. A symbol gets a number when code names it as a
global or it is set, and a dropped symbol's number is reused, with those above the last one kept trimmed as cells are.
Function cells stay in the root array, one per symbol instead of two entries. So a constant global is one load at a
fixed offset from the VM's register, and each VM has its own values, which isolates will need.

- **Roots:** 60 global slots at startup, where every one of 1,719 symbols had a value cell.
- **Reading and writing a global,** 50M iterations, 5 runs alternating: a constant global read 47 ms either way, a set
  26.9 against 27.7 ms, under 0.02 ns an iteration. A read through a symbol known only at run time was 54 to 60 ms with a
  test for a symbol with no number; slot 0 is always unbound, so a read needs no such test and goes to C as an unbound
  one does, and without it 54 either way. Only a store tests.
- **Workloads never used for tuning,** 7 rounds: 0.97 to 1.02 (THORN 1.01 to 1.02, kernel suite 1.00). Benchmark suite,
  best of 12 samples: 1.00. Neutral, as the design expected.
- **Left for the step that adds isolates,** as they do nothing without them: a dictionary for an isolate's own symbols,
  which have no number, the port's isolate start, empty property lists with the arity table moved into the program
  space, and the proposed `fn` templates, guards on installing and `gensym` ranges. The owner asked for them at once,
  below.

### What an isolate needs without the builder (2026-11-12, Apple M3 Max, against the global slots above)

The rest of step 2, built before isolates exist, so `test_kl --isolate` starts one in a VM
that was the builder: its globals cleared, the program's constants put back, `sj_start_isolate` and the port's
`shen-jit.start-isolate` setting the run state. Twenty checks run a program there: printing, Prolog, `gensym` counting
from the isolate's base, `fn` at one, two and five arguments and on a primitive, arities, a property list and globals
of its own (one through the dictionary), and `eval`, `eval-kl` and installing refused. They pass, under a collection
at every allocation too.

- **The builder flag and guards:** a VM is the builder until an isolate starts in it. Installing, foreign definitions and
  recording an arity refuse elsewhere, in C; `eval` and `eval-kl` refuse first, in the port, on `shen-jit.*isolate*`,
  which only an isolate sets, so the builder needs nothing set before its startup evaluates.
- **The dictionary:** where only the builder numbers globals, an isolate keeps the value of a global with no number by
  symbol, in an open-addressing table that collections walk, needing no rehash as a symbol's hash comes from its name.
- **Arities beside function cells:** two entries per symbol again, function and arity, with `shen-jit.arity` and
  `shen-jit.set-arity`; six kernel functions read or wrote the property.
- **`fn`.** Templates over the arity, whose last call reads the name's function cell inline (`shen-jit.function`),
  were tried first, in place of lambda forms. 20M calls through a one-argument closure took 46 ms against 27, as a
  compiled form inlines a small callee, and through a two-argument one 117 against 49, as stage 0 code has no
  `entry`. Lowering the templates of two to four at startup brought that to 84. A template made per `fn` call also
  allocated, and the kernel suite read 1.04 alone, with a collection more. So `fn` makes the form when first asked
  and keeps it, as the port did before: compiled in the builder, from a template in an isolate. The builder is back to
  27 and 49; making 2M closures through `fn` takes 36 ms against 31, a lookup more.
- **Two things a template needed.** Calling a symbol's value does not call its function, so `shen-jit.function` reads
  the cell; a primitive's cell was empty, as compiled code calls it in line, so each gets a definition made from a code
  object at startup. And a value call with several arguments went one at a time unless the closure had an `entry`, which
  a definition's never has, so it failed: `jump-unless-entry` now also lets through a closure whose code takes exactly
  that many, and a foreign function of that arity. Past four arguments a template uses `shen-jit.apply`, a nested call.
- **Workloads never used for tuning,** 7 rounds against the global slots above: 0.96 to 1.01. Benchmark suite, best
  of 12 samples: 1.00, median 1.00; `symbol equality (true)`, `shen.sysfunc? (false)` and a control loop at 1.05
  to 1.06, rows that move with placement. The machine had a load of 4 to 5 from other work; the runs alternated.

### The program apart from the VM (2026-11-12, Apple M3 Max, against the build above)

The first piece of step 3: what isolates will share moves out of `VM` into `Program`, which a VM points at: the
program space, published symbols, function cells and arities, constant slots, global numbering, the native-code list
and the JIT. A VM is now a context: heap, stack, handlers, global slots, the dictionary, its own symbols and the
rest. Emitted code reads only the context through the VM register, except `shen-jit.function`, which loads the
program pointer first. The program's roots may point into one heap, its owner's, the builder's, and only that
context's collections scan and sweep them. About 300 references changed, mechanically.

- **Cost,** alternating against the build above: workloads never used for tuning 0.97 to 1.02; benchmark suite,
  best of 12 samples, 1.00, median 1.00, no row above 1.04. Nothing.

- **What would not be shared,** listed with a program that walks every function cell: at startup, none of 1,225
  definitions stays in the heap. With the I/O, socket, JSON and Datalog libraries loaded, 34 of 2,611 do, all foreign
  functions, whose descriptor is a vector, which promotion refuses as mutable. A JSON parse then compiles grammar
  loops, and four stay, each for its byte table. Both need a way to be shared before isolates can call them.

### Foreign functions and byte tables in the program space (2026-11-12, Apple M3 Max, against the split above)

So that isolates can call them, the two kinds of definition that stayed in the heap go into the program space.

- **Foreign functions:** `shen-jit.foreign` copies the procedure and its description there. The description is a
  vector, which promotion refuses in general, but the FFI library makes it fresh, fills it once and keeps nothing
  (`ffi.define`), and only the runtime reads it. The address found at the first call is a raw field.
- **Byte tables:** the byte primitives read strings, and refuse to store into one, and the grammar library makes each
  table a string. A string is laid out as a byte buffer, so the inline read tests the type through a mask that lets
  both through, with no more instructions; stores keep the exact test. Considered: an immutable vector type, which
  would duplicate shared storage, step 5's way to make any value immutable; and read-only byte buffers, which would add
  a test to every store.
- **Result:** with the I/O, socket, JSON and Datalog libraries loaded and a JSON parse run, none of 2,611 definitions
  stays in the heap.
- **A bug on the way:** the read compared the masked header with the unmasked constant, so every inline read went to
  C. Strings and buffers still read right, slowly; `tests/native.shen` caught it, where a slow path assumed a failure.
- **Parsing:** 30 parses of 270 KB of JSON, five runs alternating, 3.93 to 3.96 s with tables as strings against 3.95
  to 4.14 s with byte buffers, a first run of 5.5 s left out.
- **Elsewhere,** alternating against the split: workloads never used for tuning 0.97 to 1.02 over 11 rounds, where a
  first run of 7, with the machine at a load of 3, read 1.04 to 1.06 on three rows; the kernel suite alone 0.99;
  benchmark suite 1.00.

### Copying (2026-11-02, M3 Max, against the build before)

- **No `memcpy` per object,** about 10 lines. `memmove` was 61% of a run that spent 63.5% collecting. Kernel suite
  collection 0.052 to 0.039 s, longest pause 2.65 to 2.1 ms; `tak` 0.136 to 0.107 s.
- **List spines copied at once,** about 15 lines. Breadth-first copying scattered a surviving list's pairs among the live
  heap. `reverse` of such a list 1.67 to 0.90–1.11 ns per element at 1,000 elements, 1.85 to 1.15 at 10,000; the benchmark
  campaign 1.006 open and 0.997 sealed; `shen.sysfunc?` 14–22% faster.
- **Repeated pointers in a scan,** about 5 lines. `absvector` fills every slot with `shen.fail!`, and a Prolog query's
  vector holds a million. `tak`'s 26 collections 0.193 to 0.147 s.
- **Large objects apart,** about 170 lines. Vectors and strings of 32K words (256 KB) or more get their own block, marked
  and scanned in place. A dead block is kept until the next collection for an object of the same size, so a query does not
  touch 8 MB of new pages each time. `tak` collection 0.120 to 0.046 s and the run 0.247 to 0.179 s; short-lived pairs
  beside a live 2M-element vector 0.075 to 0.040 s. First try: leaving them out of the semispace sizing kept 32 MB, doubled
  the collections and lost the gain.

### Symbols and dead code (2026-11-02, M3 Max)

- **Weak intern table,** about 60 lines, after a 14-line lowerer fix that stopped a `gensym` per inlined argument. After four
  kernel-suite runs in one process, before, with the fix and with the table: symbols 86.4K, 61.1K, 16.5K; live heap 12.1, 9.3,
  6.7 MB; time collecting 22.8%, 19.2%, 15.7%; longest pause 10.2, 4.5, 3.2 ms. It keeps symbols with a value or function, or
  called by name from compiled code, which holds only a cell index.
- **Free cells leave the array that collections walk** (2026-11-05, M3 Max, load 2 to 3, against the build before). After 10M `gensym`s, 1,544 symbols were alive and the array had 511,952 cells, walked by every
  collection for the rest of the process: 150 to 1,400 us each, about 2.4 ns a cell, up to what one 32 MB cycle can make. Every cell in use has a symbol in the table, so those above the last one kept now leave it. 12 lines. Back to 150 us, and `gensym` itself no slower.
  A name made during a burst, before its collection, keeps the array that long while it lives: at 101,550 cells 430 to 510 us, against 1,400 to 1,500. Real workloads do not reach this: cells are 1.1 to 1.3 times live symbols on the kernel suite, extension tests, stlib install and
  realistic programs, and workloads never used for tuning read 0.92 to 1.01. So it removes a trap and gains nothing on them.
  - **A bug on the way:** `intern_name` took a cell and then allocated, and a collection there trimmed the array below a cell whose symbol was not yet in the table, so the next new symbol got the same one. `save-exe-stress` caught it. The cell is now taken after the allocation.
  - **Rejected: the lowest free cell first,** a bitmap in place of the list, about 30 lines. The same on every row tried, as a trim leaves few holes, and a name made during a burst keeps the array either way.
- **A bug this allows** (2026-11-04). `save-executable` interned a symbol and kept only its cell across more allocation. A
  collection freed both, and the saved binary ran as the launcher. It showed at stress 1 and 10, and at 1000 on a release
  build.
- **Two more values held across an intern** (2026-11-10). `sj_init_host` kept each standard stream, and the empty home
  directory, in a C local across an `intern_cstr` that may collect. It runs only while building the image, where no
  collection had fallen there. Both are rooted now.
- **And one more in the features list** (2026-11-30, Apple M3 Max). `stage1` held the pair `[shen-jit/ffi]` in a C local
  across `intern_cstr` of `shen/shen-jit`, a name no stage 0 code holds, so interning it makes a string and may collect.
  Like `sj_init_host`, it runs only while building the image, outside GC stress, and no collection had fallen there. The
  pair is now rooted while it interns, and each new symbol goes straight to `make_pair`, which roots what it is given.
  `set_string` held its string across the intern the same way, safe only as all six names occur in stage 0; it roots the
  string now, as `sj_init_host` does. Found by a check of each runtime function's syntax for a value from the heap read
  after a call that may collect, without a root: 44 places flagged, this one real. Most of the rest were the two arms of
  one `?:`, or values that cannot go: fixnums, procedures in the program space, and symbols that something keeps.
  `run` looked up `shen.x.launcher.main` while the list of arguments was held only in a local, safe as the name exists;
  it looks it up first now.
  - **Rejected: interning both names first and holding the symbols in locals.** A symbol never moves, but one with no
    value that nothing reaches is freed by a collection, and the next new symbol takes its slot: the list could have
    come out `[shen/shen-jit shen/shen-jit]`. A review of the first version of this fix found it.
- **A check for values held across a collection** (2026-11-30, Apple M3 Max). `make check-roots` (`tools/check-roots.shen`,
  over Tree-sitter syntax) flags, in each function of `src/runtime`, a `V` or a pointer
  into the heap read after a call that may collect without a root, or read in one operand of a call or an assignment
  while another may collect. It found the features list above. It checks 758 functions and flags 9, each safe for a
  reason syntax cannot see and listed with it in `tools/check-roots-known.txt`; the 6 that raw parsing cannot read were
  read by hand. What cut its false flags from 44: the two arms of `?:` and of `#if` as branches (23 of them), and
  constants, fixnums and procedures from function cells as values that never move or go. Taking a loop's body twice,
  for its edge back, added none. It cannot see indirect calls, macros that hide an allocating call, or the code the JIT
  generates, which the GC stress suites guard.
  - **Rejected: symbols as values that cannot go.** They never move, but a collection frees one that nothing keeps;
    the rule hid both hazards of the first features fix.
  - **Rejected: comparing call graphs between revisions.** On the commits that brought the logged bugs of this kind in
    `intern_name`, `save-executable`, `sj_init_host` and `table_grow`, it flagged none of those functions: two were new
    and came with their bug, and the others became unsafe when the collector changed under them.
- **The same check over the C API's clients** (2026-12-01, Apple M3 Max). `include/shen.h` states the runtime's rule
  for `shen_value`, so `make check-roots` now also reads `include/shen.h` and each other C file that names `shen_vm`:
  `lib/`'s five adapters, `tests/ffi_lib.c` and `tests/net_tun_probe.c`. A call through `(*vm)->F` resolves to what
  `ffi.c`'s table gives `F` in its designated initializer, so the runtime's own call graph says which API functions
  collect; the runtime's files link together, and each other file alone with `shen.h`. A macro defined as an attribute
  alone, as `EXPORT` and `CASTS` are, is read as spaces: without that, 44 functions of the adapters did not parse.
  It found no hazard there. 993 functions checked, 11 flags: the runtime's 9, `ffi_lib.c`'s `allocated_past`, stale on
  purpose for the tests of the runtime's own check, and `curl.c`'s `stream_event`, an array whose two elements are
  rooted. 13 functions do not parse, 8 of them in the adapters, for a conditional inside an initializer or an `else if`
  chain, or a Windows calling convention: read by hand, none holds a value unrooted. Removing each of the 14 roots the
  adapters take, one at a time, gave a flag for 8; of the others, 3 are in functions it skips and 3 roots guard a value
  no call that may collect separates from its last read. On the archive trees and today's runtime the flags are the same
  as before; `call_procedure` and two other functions of `ffi.c` now parse. Not covered: a label reached by `goto` is
  checked only from the statement before it; the 6 such labels, read by hand, read no value held across a collection.
  - **Rejected: a list of the API's functions that collect, written by hand.** The table names each implementation,
    and the call graph already knows which of those collect, so the list cannot drift from `ffi.c`.
  - **Rejected: a root of one element rooting a whole array.** It would remove `stream_event`'s flag, and hide an array
    rooted in part; one listed flag is cheaper.
- **Labels, #if arms and calling conventions** (2026-12-04, Apple M3 Max). The check stopped a function's walk at its
  first `return` or `goto`, so the 4 labels that follow a `return` (`image.c`'s and `isolate.c`'s `fail:`, `curl.c`'s
  `failed:`, `process.c`'s `memory:`) were never read, and the others only from the statement before them. A label now
  starts from that statement and from each `goto` to it, and the walk goes on past a `return` or `goto` to the next
  label. A `goto` back, or one to a label the walk does not reach, skips its function, as no other pass follows it;
  none does today. `WINAPI`, `CALLBACK` and the other calling conventions are read as spaces, as attribute macros
  are. A function that still does not parse and holds a conditional is read once for each choice of its conditions,
  true or false, with the directives and the arms not taken read as spaces: from its first line, or from the `#if`
  whose arm it starts in, to the next line that starts with `}` with every conditional closed. Its functions there
  are checked under each choice, at most six conditions, each set of lines once. Of the 13 skipped functions, 9 now
  parse, among them `fs.c`'s `if`, which error recovery had made of `shen_fs_rename`'s arms; the other 4 stay listed,
  read by hand. No new flag over the tree; 997 functions checked, each counted once. With a root taken out of `fs.c`'s
  `reply` and of `process.c`'s `error_result`, and a collecting call put after `curl.c`'s `failed:`, it flags all
  three, which the old check missed, and the old check fails the 6 new fixture cases. `test-tree-sitter` now runs the
  check over the tree as well as its fixture, so a new flag fails CI. `make check-roots` takes 0.30 s, from 0.24 s:
  the variants, 13 parses of copies of three files, take 0.04 s, and loading the larger module the rest.
  - **Rejected: choosing a whole file's conditions at once.** It needs no lines for each function, but `fs.c` tests
    four conditions, so up to 16 parses of it, each checking all its functions again, against 7 here.
- **The adapter and grammar built once** (2026-12-01, Apple M3 Max). `tools/check-roots.sh` compiled the Tree-sitter
  adapter and the C grammar into a temporary directory on each run, which took most of its time. `tools/tree-sitter-c.sh`
  now builds them once into `build/tree-sitter-c`, and again only where the sources, the compiler or its flags change,
  as a checksum of them kept beside says. `make check-roots` takes 0.28 s, from 2.7 to 3.5 s, with the same flags.
- **Startup under GC stress** (2026-12-01, Apple M3 Max). `SHEN_JIT_GC_STRESS` was read only in `run`, after
  `image_load`, `set_module_roots` and the startup datatypes, and stage 1 never read it, so the features hazard above sat
  where no stress run could reach. Both now set it as soon as the VM exists. `make test-stage1-stress`, which
  `test-kernel-stress` runs, writes stage 1's image with a collection before every allocation, in 112 s against 0.04 s
  without; the executable made from it must print what stage 1 sets as the build's does, and pass the kernel's tests.
  Stage 1 as it was at `79204115`, before that fix, aborts there ("collector found a pointer outside the heap"). The
  images differ in layout from the build's (1,400,520 bytes against 1,417,088), so they are compared by those values and
  not byte for byte; without the variable the build's image is the same as before. `test-core` and `test-kernel` with
  `GC_STRESS=1000`, now stressed from startup, pass.
  - **Rejected: a collection every 100 or 1000 words for stage 1** (3 s and 0.3 s). Neither found the features hazard.
- **And a global's slot while the runtime starts** (2026-12-03, Apple M3 Max). With stress from startup, `test-closed`
  under `TEST_GC_STRESS=1` failed on every platform in CI from that day: in a closed executable, `(value c.*none*)` gave
  `[]` where it raises that `c.*none*` has no value. `run` numbered `shen-jit.*startup-datatypes*`, a name a closed
  program does not hold, and interned `shen.*datatypes*` before it set the slot. That intern collected; the new symbol
  had no value and nothing reached it, so it went with its number, and the `[]` written through the slot became the
  value of the next global numbered, `c.*none*`, as its code compiled. Only a collection at every allocation showed it,
  not one every 10 words. The slot now gets `[]` at once, as `set_module_roots` gives its own. The other slots the
  runtime takes are safe: `save-executable` sets each before anything can collect, and `*hush*` and `*argv*` have
  values in every image, as a closed build keeps them. `check-roots` cannot see this kind: the slot is in the VM, not
  the heap, and the symbol is what goes, as under "Rejected: symbols as values that cannot go" above.
- **And `*argv*`'s** (2026-12-04). From an outside agent's review. The entry above was wrong about `*argv*`: no image
  gives it a value before a script runs, so a closed program that never reads it keeps the symbol without one, and a
  collection while `run` makes the list of arguments could drop it with its number, the list then written into a
  free slot. Nothing showed it, as a closed build numbers every global its program reads or sets, so none takes a
  number at run time; still, `run` now gives a program's `*argv*` `[]` first, which the list replaces.
- **Two crashes in the table's growth,** found by reading the collector (2026-11-10). `table_grow` read the table's size,
  allocated the new one, and copied that many slots. A collection in the allocation shrinks the table when fewer than a
  quarter of its slots hold live symbols, so after most of its symbols died the copy read past it. Stress hid this: when every
  allocation collects, the count stays near the live one, and the table never grows while it could shrink. Symbols dropped by
  stores, which allocate nothing, show it at once. And a table of 32768 slots was a large object, while every collection builds
  the next one in to-space, in room counted on the old one being there: with the heap full of live data, the first collection
  after that growth wrote 16K words past to-space. The size is now read after the allocation, and the table always goes in the
  semispace. A test of each in `tests/cli.sh` crashed every run before. `intern_name` also grew the table before looking the
  name up, so a name that existed doubled it at the threshold; it looks first now.
- **Constants of dead code,** about 110 lines. After four runs, 26.9K of 45.3K constant slots (59%) were dead code's, and kept
  5,027 code objects alive. A code object now owns its slots, and one pass after collection frees the unreached. Live heap
  6.67 to 5.62 MB, code objects 13.5K to 8.4K. Rejected: a weak list of code objects for that pass, as reading each header
  added 20–30 µs per collection.
- **Native code of dead code,** about 60 lines, through a weak list, at 7 µs per collection in the kernel suite. Defining
  20,000 functions through `eval` frees 40,003 of 40,206 code objects, peak memory 122 to 114 MB, time unchanged. The 23% a
  profiler gave the allocator was its bias toward returns from the kernel, and 1 MB chunks for SLJIT's allocator changed
  nothing.
- **What else grows, left as it is.** After four runs, `*property-vector*` reaches 4,043 KB from 70 KB, 75% of the live heap,
  almost all `shen.source`. Each `(datatype ...)` defines new `gensym`-named helpers, about 0.5 MB of source per run here. It
  is the kernel's behaviour in every port.
- **Rejected: a cheaper symbol sweep and probes without atomics** (2026-11-22, Apple M3 Max, load 2.5 to 4.3, against
  the commit before). From an outside agent's branch, reviewed and measured that day. `scan_values` skipped writing
  back a value that had not moved; `sweep_symbols` swept the builder's own table in place when no symbol died or was
  published, rather than rebuilding it at each collection; `table_find` and `symbol_table_put` had a second probe loop
  without acquire loads for unshared tables; `intern` passed bytes straight to `intern_shared` and skipped its second
  lookup. Correct on review, 71 lines more, and nothing moved: 300,000 lists of 1,000 made and dropped, 0.553 s before
  and after; 2,000,000 `(intern (cn "sym" (str N)))` 0.223 to 0.227 s; the independent workloads 0.97 to 1.01 of the
  commit before. Most symbols are the program's, so the builder's table that the sweep rebuilt is small.

### Semispace size and growth

- **2026-11-01.** 32 MB each at the start, doubling when live data passes 40%, never shrinking. At `SHEN_JIT_MAX_HEAP`
  (2026-11-02) the last tenth is a reserve, so that raising a catchable "out of memory" has room.
- **The limit counts what the heap holds (2026-11-07, Apple M3 Max).** A large object was refused when twice the semispace, plus
  large objects, passed the limit. Semispaces never shrink, so once one had grown past half the limit every `(absvector 65539)`
  raised "out of memory", with the heap nearly empty. The override test met it at 256M, and a dropped list of 3 million
  does it. Large objects now compare what a collection kept, what was allocated since and the large objects with the limit less its
  reserve, and small allocations at the limit count live large objects too, which they did not, so together they
  stop at one limit. At 64M a program can now hold 113 vectors of 512 KB, where it held none after a large list. The cost is that memory is no
  longer capped by the old sum: that run peaked at 212 MB against 103 MB. Shrinking the semispaces was not tried, as a limit is a safety valve,
  and programs that do not set one take neither path.
- **A smaller default: rejected** (2026-11-04). Ryzen virtual machine, best of 3 to 7, at 32, 16, 8 and 4 MB: `tuple create`
  2.05, 1.63, 2.11, 3.64 ns; short lists 1.00, 1.01, 1.20, 1.72; kernel suite 1.00, 1.07, 1.14, 1.15. Each collection copies
  the kernel's data, about 330 µs. `SHEN_JIT_SEMISPACE` makes it a choice: on the M3 Max, `hamilton` at the same sizes takes
  62.8, 63.7, 66.3, 73.6 µs and peaks at 72, 37, 21, 12 MB, against SWI-Prolog's 8 MB.
- **Starting at 64 MB: rejected** (2026-11-04). Ryzen, then M3 Max: stlib install 0.83, 0.84; kernel suite 0.99, 0.97; short
  lists 1.02, 1.12; a long list kept 1.43, 1.52. Not measured since growth got cheaper.
- **Growing in place** (2026-11-04). Growing copied live data a second time into a new block. Both semispaces now lie in one
  reserved block, and growing commits more. Best of 15, against the code before, Ryzen then M3 Max: stlib install 0.86, 0.91,
  longest pause 25.7 to 12.3 and 18.4 to 10.2 ms; a long list kept 0.75, 0.78; non-tail recursion over it 0.80, 0.92; short
  lists 1.00, 1.00; kernel suite 1.03, 1.00. The 1.03 is unexplained, as that run never grows. Ruled out: code placement, the
  reservation's size, the heap's start alignment, the field's place in the VM struct, `PROT_NONE` against a writable mapping.
  Rejected on paper: swapping in a larger block at the next collection, no help when the space is full after the first copy.
- **Reservation size** (2026-11-04, macOS, M3 Max). Startup 2.74 ms before; 4.51 at 1 TiB each, 3.18 at 256 GiB, 2.85 at 64
  GiB, 2.78 at 16 GiB. Linux shows none. Kept 64 GiB.
- **Staggered spaces** (2026-11-04, Ryzen). A reservation apart, low address bits match and collections take longer: 0.033 s
  against 0.028 on short lists, 0.126 against 0.085 on recursion. Probably the L1 way predictor, not measured. 33 MiB and 64
  KiB more cures it. A shift of 4 KiB works there and is less than a whole page on the Mac.
- **Huge pages on Linux** (2026-11-04, Ryzen, against in-place growth), one `madvise`: a long list kept 0.76, stlib install
  0.93, kernel suite 0.98, short lists 0.99. A bare start takes 5 MB instead of 4.
- **First writes: not done.** The first row to touch the semispaces pays about 4 ms of page faults (2026-11-03, M3 Max), and
  Windows 10 about 13 ms against Linux's 3 on the same Ryzen (2026-11-04). Touching the heap at startup would put 32 MB
  resident in every process. A smaller start means more collections. Large pages on Windows need a privilege.
- **One allocation area** (2026-11-05, Ryzen VM at load about 0, in alternation with the build before, best of 2 to 4 rounds; M3 Max at load
  about 3, best of 3). Two semispaces taking turns write to 64 MB, past that machine's 32 MB L3. Modelled in C, 32 bytes took 1.79 ns at 32 MB
  each and 0.95 at 16 MB each, and 16 bytes 1.04 and 0.89, and each smaller semispace also means more collections. So new objects now always
  go in one area, and what a collection keeps goes back and forth between two spaces: the same collections, and half the memory written to. No
  barrier and no generations, and the copier does not change, as the area lies between the spaces and one range still holds what may move.
  About 35 lines net.
  - **Ryzen VM:** `vector create (big)` 0.62, `tuple create` 0.69, `dict create` 0.82, `absvector create (small)` 0.89, `reverse (32 items)` 0.94,
    `closure allocation` 0.97. All kernel rows 0.980, their data rows 0.942. `compile pipeline` 0.999, `bytecode VM` 1.004. Workloads never used
    for tuning: startup 0.99, kernel suite 1.00, extensions 0.98, stlib install 1.00, contract 0.96.
  - **Peak memory, Ryzen VM:** kernel suite 74 to 49 MB, 1.6 GB of short lists 69 to 37 MB. A bare start 3.7 to 5.4 MB, as the area takes a huge page.
  - **M3 Max:** kernel rows 1.000, others 0.999, `vector create (big)` 0.94.
  - **`list equality (late mismatch)` read 1.32 and later 0.84, which is placement.** Timed alone at shifted heap positions, both builds take 31 or
    43 ns by where the two lists land.
- **The heap's size follows what is live** (2026-11-05, Ryzen VM at load about 0, against the build before and Shen/Scheme 0.53, mean of 30 rounds of 640 MB; M3 Max at load 2 to 2.5). Doubling when live data
  passed 40% of a semispace made its cost a sawtooth, in ns per `cons` with pairs alive: 5.25 at 1.5M, 3.18 at 1.8M, 5.12 at 3M, 2.98 at 3.4M, 5.52 at 6.4M, 2.98 at 6.8M. With its own area the heap needs no steps, so a
  semispace is now five times what is live, and a collection copies at most a word per four allocated. About 10 lines net.
  - **Ryzen VM:** about 2.9 ns at every size from 1M to 20M. Peak memory is that of a tooth's top, and 1.4 to 1.7 times at its bad points: 3.4M 314 to 321 MB, 3M 196 to 284, 6.4M 360 to 597, 20M 1335 to 1841.
  - **M3 Max:** 1M 2.21 to 1.84 ns, 83 to 99 MB; 3M 3.26 to 1.84, 193 to 282 MB; 6.4M 3.52 to 1.93, 357 to 593 MB.
  - **Below the threshold nothing changes.** Workloads never used for tuning 0.95 to 1.01 on the VM and 0.90 to 1.00 on the M3, and peak memory on the kernel suite and stlib install within 3%.
  - **Rejected: doubling at 20%,** the one-constant change. 2.0 to 2.83 ns, as the teeth stay, at 1.7 to 1.8 times the memory at every size: 14M 1246 to 2268 MB.
  - **Rejected: following live data at 30%.** About today's memory for 3.1 to 4.7 ns (best of 12 rounds, with less room than a round where it matters).
  - **Not taken: more room.** Seven times what is live, 2.4 ns at about 1.3 times this memory, and ten times, 2.0 ns at about 1.8. It is the one number.
  - **A bigger heap has a floor.** At 3M alive, `SHEN_JIT_SEMISPACE` of 256M, 512M, 1G, 2G and 4G: 2.73, 1.90, 1.56, 1.45 and 1.46 ns, as past the L3 every write misses however rarely collections come.
  - **Chez stays ahead on live data.** Sealed 0.86 to 1.17 ns at 62 to 667 MB up to 20M, against 2.0 at best here at five times its memory. No growth policy closes that.
  - **A best of a few rounds misled here.** Once the room passes what a round allocates, it picks a round with no collection: rows read 1.34 to 1.5 ns, and a first reading had Shen/JIT passing Chez from 14M, where the mean is 3.09 against 1.12. Hence the means.

### The guest stack

- **2026-11-01, dirty mark.** Slots above the top are kept cleared for the linear scan, and clearing to the end of the stack
  meant 64 MB per collection after a 10⁶-deep recursion. Entry checks now compare against a mark above which all is clear, and
  collections clear only to it.
- **Rejected 2026-11-02: scanning only frames pushed since the last collection.** Every collection moves every object, so
  every slot needs updating. It needs a nursery whose older objects stay put.
- **2026-11-04, a missing reservation.** A nested call from C near the end of the stack wrote past its block, as leaves skip
  the stack check: one bus error in about 6,000 runs. Guard Malloc named the writer, and the CLI tests now sweep those
  alignments under it on macOS.
- **2026-12-02, a frame pointer kept across `shen-jit.apply` (M3 Max, against main at 360d19c2).** An `http/listener`
  handler given as `[F State]` that recursed 800 deep ended the process with a segmentation fault or a bus error, and 600
  deep answered. `shen-jit.call-target` calls such a target through `shen-jit.apply`, the one primitive that runs guest
  code, from C through `jit_call_nested`. A connection's isolate starts with a stack of 4,096 words, and growing it frees
  the old block, while compiled code went on with its frame pointer in S0, as it reloads it only after the growth stub, the
  unwind stub and the stub for C functions. In lldb, the last call was `h_prim` for `apply`, and the code after it had
  jumped to address 0, a return address read from the freed block. Asked first for 800, the server died 5 runs of 5; asked for 600 first, it served 800, 100,000 and
  1,000,000, as what the stale frame read was still there. The slow path of `shen-jit.apply` now loads the frame pointer
  again from `vm->fp`, where `jit_call` rebased it: 800 to 1,000,000 answer in 3 runs of 3. New cases ask a `[F State]`
  handler for 100,000 frames (`tests/http_listener.shen`) and an isolate's target with arguments for 100,000 and 200,000
  (`tests/isolates.shen`). Both passed 3 runs of 3 without the fix, as the stale frame lay in the first block, which
  nothing reused, so growth now overwrites the frames it leaves with `0xDEADDEADDEADDEAD`, as stress does to old space,
  at the cost of the copy it already makes, once per doubling. Without the fix, both cases then end with a bus error in 3
  runs of 3, and with it they pass.

### GC stress and poisoning

- **2026-11-01.** Stress collects after every N words. At N=1 the kernel suite would take hours, so suites use 1,000. Loops
  under N=1 must stay short: two cases of 3,000,000 iterations took about 15 minutes, and 20,000 test the same path in 12 s
  (2026-11-03).
- **2026-11-03.** gcc on x86-64 evaluates arguments in another order than clang, which exposed two test programs reading a
  value before another argument's allocation moved it.
- **2026-11-04, old space poisoned under stress.** Before, a stale pointer read what was still there. The suites found no
  stale read beyond the one its first test was written to show: C roots shared by threads, which crashed 3 runs of 3 and pass
  3 of 3 per thread. Its limit: the semispaces take turns, so after an even number of collections a stale pointer is back
  inside the heap.
- **2026-11-05, one allocation area hid stale pointers, and passed.** Its first build passed all of GC stress, while the next allocation landed on the
  words just overwritten, so a stale pointer found a new object instead of failing. Noticed reading what this section promises, and a unit test now
  shows it. Under stress, new objects go past those words for as long as they fit, and those words no longer count as the heap. So a stale pointer to a
  young object now stays caught at any number of collections, until the area wraps. One to what a collection had kept still comes back every second one.
- **2026-11-05, scratch registers scrambled under stress.** With a loop's slots in scratch registers, a missing reload after C passed the suites, as `h_equal` need not touch `r10` or `r11`. So under stress they
  are overwritten after such a call. With the reload removed, an `=` case now fails under stress every time, and a `cn` case fails in a plain run here. The first cases proved nothing: large frames did not get those registers, and two equal literal lists are one
  constant, so `=` never reached C.

### Images and executables

- **2026-11-01.** An image loads only into the build that wrote it, and holds no native code: code compiles at first entry.
  First kernel image, Apple silicon: 1.26 MB, startup 3.4 ms against Shen/Scheme 0.52's 188 ms, resident memory 3.6 MB
  against 57.
- **Byte-identical round trip.** An image written from a loaded image must match it. This found 28 words from transient roots
  (2026-11-01), and made the weak table rebuild the same way from any layout of the same symbols (2026-11-02). Large objects
  are copied into the heap first, so the format stayed.
  - **Not for the FFI's roots** (2026-11-10, found by a review). What only guards, the values of dead pointers, pointers'
    owners or roots held by C reach is written, but nothing in the image reaches it, so a second image leaves it out: 34
    words for a 257-byte buffer kept by a guard. **Rejected:** clearing the guards, the dead values and every owner before
    writing, about 8 lines, safe only because every save ends the process, and C's roots would stay, as exit handlers may
    still use them. The claim was narrowed instead; the kernel image holds none of these.
- **Size.** Dictionaries ignore the requested size, so the property vector has 256 buckets instead of 20,000: image 1.27 to
  1.12 MB (2026-11-01). Bytecode as variable-length integers: 699 to 181 KB, image 1.22 to 0.70 MB, live heap at startup 1.1
  to 0.6 MB, with startup and collections unchanged (2026-11-02, M3 Max). 16-bit operands, considered first, would have
  roughly halved it.
- **Executables.** A trailer gives an image's length, so one appended to the runtime is found from the end of the file
  (2026-11-02). `save-executable` (2026-11-03) is about 90 lines of C and gives 1.0 MB on macOS. It ends the process, as an
  image holds no frames, and writes beside the path and renames, so a binary can replace itself.
- **A save refused at the heap limit** (2026-11-10). To copy large objects into the heap, `write_image` asked `vm_collect`
  for their size as room in the area, where it had already counted them live. So at `SHEN_JIT_MAX_HEAP` a heap that fitted
  was refused: a 500,000-word vector and the kernel in a semispace of a million words. The room is needed in to-space, which
  the check after the collection measures, so the collection's answer is ignored there now.
- **Images read and written in chunks** (2026-11-22, Apple M3 Max, load 2.5 to 4.3, 5 interleaved rounds, against
  main). From an outside agent's branch, reviewed and measured that day. Heap words and relocation bitmaps moved a
  word at a time; they move in chunks, root arrays are read straight into their chunks, and code objects take their
  constant slots as they are restored rather than in a second walk. Startup, about 4 ms, read 0.94 of main before this
  and 0.82 with it. The first version restored the program's objects before the heap's, so a heap original would have
  marked the constant slots it shares with its promoted copy as its own, and a collection that dropped it would have
  cleared the copy's; no image holds both today, as a save collects first, but the order is the old one again.

- **Closed programs** (2026-11-23, Apple M3 Max, against the sealed executables). `build --closed` writes an
  executable of what the entry point can reach: 432 KB for the typed test program, not 2,013, 543 for
  `tests/bench/tcp-window`, not 5,296, 678 for an HTTP server, not 3,671, and 817 for `shen-git`, not 3,847, 424 of each
  being the runtime. A program that prints a line has an image of 1.4 KB, and starts in 1.7 ms, not 2.1. They print what
  the sealed ones do, also with a collection at every allocation and under the sanitizers, and `shen-git` closed passes
  its own suite, with Git as the oracle. Closing adds about 10 ms to a build, or 0.1 s with a list of a million elements.
  - **Marking in C, not in Shen.** The first version had a worklist in Shen, in a VM of its own, that took facts from
    C, and C then checked every edge of its answer again, so that C could have marked. In C alone there are about 450
    lines fewer in `src/` and `tools/`, though they do more, and images were of the same size where nothing else
    changed. A Datalog report over the edges that the worklist followed agreed with it, and could not have
    disagreed: the worklist wrote an edge for each node as it kept it, and only once C had accepted the answer.
  - **Reading straight through code, forgetting every slot at a label, a capture or a handler,** was not enough: a
    literal worker's name was lost in a lambda that captured anything, or where an argument had an `if`. Now it is a
    forward analysis with joins. Folding `shen-jit.arity?` of a known name, to drop the branch that calls `fn`, found
    nothing more, as sealed code has no such test: there a call of a function that a later source defines goes
    through `fn`. Folding `shen-jit.builder?` (below) is what folds.
  - **Names given to functions that call them** were refused in the library's function, as `isolate.spawn-in`'s was in
    `shen-jit.spawn-each-h`, whose name a program then gave `--dispatch`. Parameters are followed through calls, with a
    bit for each that a function uses as a name, and another for a list whose head it uses so, as handlers and
    `parallel.map`'s functions may be named with arguments. `fn` needs nothing more: before, it was refused for any
    name, as it also read the whole property table.
  - **Names in messages** were the rest of it: `parallel.map` and `http.listen` send their isolates the name to call,
    which where it arrives could be any, and each of their own three or four places needed a `--dispatch`. They sent the
    function instead, as a definition's crosses by pointer, which the build could check, but messages are to hold data and
    names alone, so that no closure has a way across, and a server had to keep the name outside closed programs, as its
    handler may be defined again before it next runs. So the name is followed where it is sent, through
    `shen-jit.target`, and `shen-jit.call-target` is trusted to be given only those. Not built: names only at spawn, as
    `[F | Names]`, which could be checked, but changes spawning, its types and what is read here; a library declaring
    which parameters are names, which trusts every name it computes; and a worker made for each name by a macro.
  - **What only the builder does.** `json`, `grammar` and `http` were refused, as a rule's loops are stubs that compile
    when first called, and `http.listen` finishes grammars as it starts. They ask `shen-jit.builder?` first, since an
    isolate cannot compile, and a closed program cannot either: it is false there, when read and when run, so what only
    the builder does is not followed. That replaced a substitute for `fn`'s making of forms, which asks too. And a build
    compiles what a library leaves for later before it saves (`shen-jit.before-save`): a sealed program that decodes one
    JSON text runs in 3.5 ms, not 6.9, for 229 KB more, and closed, at 463 KB and not 3,239, in 2.6. What is
    still a stub then is refused, with `shen-jit.unprepared`, not left to raise as it runs.
  - **Properties by name.** Keeping the subjects that `get` names, and the whole table for any other use, refused
    every `put` and every `get` of a computed subject, since the table always reaches the macros, and `eval`. The
    properties named are kept instead, whatever the subject, or of it alone if it is named too: without that a
    program that read one property of its own kept what the port records of every definition under that name.
  - **Printers.** There were the registered structs' printers, the kernel's own in a list, and others by `--keep`. A
    vector whose first element named any other function was printed otherwise, though the function might be there.
    The names that code or data put first in a vector are kept instead, which covers all of those.
  - **`--dispatch`** was for the code object that a name is computed in: never a lambda, and, where its function had
    been inlined, its callers' names. It is for the functions inlined at that point and those the code is in as well.
  - **C functions** were refused. Plain ones cannot reach Shen, and C written for Shen is asked for with `--keep`. With
    that and names, all 55 functions that `io` exports can be in a closed program, where 38 could, all 28 of `socket`
    where 7 could, and all 17 of `io/file` where 7 could.
  - **Inline bodies** were 9 to 38% of an image. Besides the lowerer only guards of open calls read them, which then
    call.
  - **Left out:** `datalog`, which finds the functions it makes by names it computes, in isolates too, so a program
    shared as it loads (`datalog.share`) gets past compiling and no further.
- **One format for root arrays** (2026-11-23, Apple M3 Max, load 4, 60 runs each, three rounds). Every image stores the
  ranges of slots in use, where closed ones had a format of their own: the default image is 19 KB smaller than main's,
  and starts in the 3.0 ms that did. A gap no longer than a range's own two words is stored, so there are fewer ranges
  to read.

### What a future collector should know

- **Costs** (2026-11-04, M3 Max). A root pass is about 0.7 ns per word, 7 µs with the kernel loaded and 25 µs during the
  kernel suite. A copied word is 2–4 ns. Live kernel data is about 660 KB. x86-64 allocation is bound by memory: about 14 GB/s
  on the Ryzen virtual machine against about 28 on the M3 (2026-11-03).
- **The C API leaves room for a collector like OCaml's** (2026-11-05). C stores values only through `shen_vector_set` and
  `shen_root_set`, where `caml_modify` would go, and holds nothing across an allocation outside roots. The header names no
  layout beyond the fixnum encoding and a few constants. One assumption is left: the heap does not move while a thread holds
  the lock and makes no API call, which `bytes_data` and `string_bytes` need.
- **Each step lands alone,** with stress tests, the image round trip, the benchmark comparison and a line count, and deletes
  what it replaces. The set of barrier sites stays closed and documented.

### Not tried yet

**A generational nursery:** sized and deliberately left out for now (2026-11-04), with a collector revision wanted someday.
Real programs would gain 6–15% and allocation loops on x86-64 15–27%, against about twice the time where data lives and a
barrier every C store must honour for good. About 200 lines by estimate: today's semispaces as the old space, survivors
promoted at once, remembered slots in a fixed buffer, no barrier on cells and constants. Nothing below ran with a real one.
One allocation area (2026-11-05) has since given part of this, staying in the cache, with no barrier, so these figures overstate what is left.

- **Survivors at 4 and 16 MB** (M3 Max, throwaway build): kernel suite 2.9%, 1.5%; stlib install 23%, 24%; short lists 1.0%,
  0.3%; a long list kept 100%; an old vector filled with new pairs 38%, 10%.
- **1 MB does not work** (M3 Max). Short lists fill it every 77 µs, root passes take 9% of their time, and projected collection
  is three times today's (0.05 s against 0.017).
- **The gate,** set before measuring: x86-64 time outside collection down 15% or more on the kernel suite and short lists. Ryzen
  virtual machine, best of 9, collecting every 16, 4 and 1 MB: kernel suite 0.99, 0.98, 0.98; short lists 0.92, 0.85, 0.84;
  tuples 0.86, 0.77, 0.76. Short lists reach it and the kernel suite does not.
- **Projected whole time at 4 and 16 MB.** Ryzen: kernel suite 0.94, 0.94; stlib install 0.85, 0.89; short lists 0.84, 0.85;
  tuples 0.73, 0.78. M3 Max, where data lives: a long list kept 1.9, 1.9; non-tail recursion over it 2.3, 2.0; an old vector
  filled with new pairs 1.9–2.3, 1.5–1.9. Every survivor is copied once more.
- **Risks.** C may store into an object it allocated before a later allocation, as `grow` in `dict.c` does, and with promotion
  that object can be old by then. Stress finds a missed barrier only if a minor collection falls in that window. A failed
  `address->` check under a quiet handler jumps straight to the handler, so a barrier leaving by that path loses stores under
  `trap-error`, as a forced store did in the throwaway build. So keep the barrier inline.

**Smaller ideas:**

- A port override of `shen.record-kl` that skips the source of the kernel's `shen.consume*` helpers: about 5 lines, about 0.5 MB
  per run in the workload above.
- A kernel hook for Prolog's big vector. Lazy Prolog state was measured and left out (2026-11-04, M3 Max): queries use a mean of
  53 of 10,000 slots in the kernel suite, yet lowering `prolog-memory` to 1000 reads 1.00, as a dead vector is never copied.
- Shrinking the semispaces or the guest stack, and walking frames instead of scanning the stack linearly.

## The lowerer, the bytecode, the kernel port and Prolog

Terms used below. Before → after numbers and bare ratios compare a change with the build just before it, unless the
entry says otherwise, and a ratio is new time over old, so 0.76 is faster. The campaign is an earlier prototype's
benchmark set of 156 timed rows: canonical micro-benchmarks, and "other drivers" for calls, applications and Prolog.
"× Shen/Scheme" is a multiple of the campaign's recorded Shen/Scheme time. Open code can be redefined; sealed code
cannot. The kernel suite is the kernel's `tests/runme.shen`; the stlib install loads the standard library.

### Bytecode and lowering rules

- **Wide closure captures** (2026-11-19, macOS arm64). The loader accepts up to 4096 captures using the existing
  bytecode representation and encodes the operands of `closure` and `prim` in one pass. With the raised cap
  in both builds, the median of five alternating runs of 40 installs of a 4096-capture code object went from
  93.02 to 0.57 ms. **Rejected:** switching the lowerer's capture list to a dictionary after 24 entries. The
  median of three alternating runs of capture bookkeeping for 400 builders with 257 entries went from
  89.31 to 6.32 ms. Loading, calling and collecting a generated Shen closure with 4096 distinct captures took
  about 2.20 s in both builds, so the lowerer keeps the ordered list.

- **Register bytecode, lowerer in Shen** (design, 2026-11-01). An earlier bytecode VM's profiles had constant, stack and global traffic
  dominating retired instructions, so the JIT's only input is register bytecode with resolved slots and literal
  operands, with no interpreter. The lowerer emits symbolic Shen lists that C encodes by name, so no encoder is
  generated. Semantic decisions stay in Shen: that VM had removed a C pass that found match plans in bytecode.
- **Constant operands** (2026-11-01, Apple M3 Max, campaign). A literal used to be copied to a slot and read back.
  Overall 1.14 → 1.00 × Shen/Scheme.
- **Tail-call arguments in place** (2026-11-01, Apple M3 Max, campaign). A named tail call uses window 0, so each
  argument goes straight to its parameter slot. 0.93 → 0.85 × Shen/Scheme open, 0.89 → 0.77 sealed.
- **Closures removed by rule** (2026-11-01, Apple M3 Max, campaign). `((lambda X Body) A)` is a `let`: a call to
  another package's function 23 → 2.2 ns. A freeze thawed once becomes its body: `lexical-known thunk` 8.5 → 2.7 ms
  (Shen/Scheme 1.1). The factoriser's `GoTo` freezes become labels when every thaw is in tail position.
- **Calls with all arguments at once.** Rejected on 2026-11-01: closures linking to parents, or multi-argument calls,
  looked like a large change for one row at 2.6 × Shen/Scheme. Done on 2026-11-02 in a smaller way (Apple M3 Max): a
  lambda returning lambdas, lowered at runtime, gets a second copy of its innermost body, at most 400 nodes. `lambda
  with many arguments` 14.9 → 2.5 ms (Shen/Scheme 6.5, earlier prototype 7.8), image +6.8 KB. Stage 0 code gets none:
  the kernel does not apply its own chains that way, and it would have added 35 KB.
- **List literals as constants** (2026-11-02, Apple M3 Max). `list equality (true)` 0.326 → 0.107 s (earlier prototype
  0.108). Lists of 64 nodes or more stay code, or the kernel's start-up tables would be kept alive by their code.
- **Packed bytecode** (2026-11-02, Apple M3 Max). Variable-length integers, where 16-bit operands had been the earlier
  idea. Kernel bytecode 3.9 times smaller, image 1.22 → 0.70 MB, startup and benchmarks unchanged.
- **Calls through `fn`.** Sealed F became a direct call (2026-11-01, Apple M3 Max, campaign: 3.1 ms sealed against
  23.8 open). For open F a cache per call site was rejected, as it needs a hook in `put`. An inline arity test did it
  instead (2026-11-03, Apple M3 Max): `cross-unit-global-unary-ordinary` 18.1 → 2.7 ms (earlier prototype 1.7).
- **Checking normalization's output** (2026-11-07, Apple M3 Max). `check-lowerer` checked only the code objects, so a
  bug in normalization showed only if it made bad bytecode. It now also checks, for every definition it lowers and every
  unit case, that `norm` gives the emitter's language: only its nodes, of their shapes, `apply` with at most one argument,
  each variable bound where used, a bound name never a constant, primitive arities. 35 lines in `check.shen`, on 954
  definitions; the run's 0.9 s of user time did not move. Planted bugs, with the stage 0 output made again by the same
  mutant so that only the checks judge: a binder left out of `bound-now`'s scope, which turns its uses into symbol
  constants, passed every old check and failed 6 definitions here; a two-argument `apply` and a `trap` handler outside
  its variable's scope passed the structural and dataflow checks and failed only a unit's expected output, and here; an
  unbound variable and a wrong primitive arity were already failing as a stray `capture` and a bad `prim`. A misshapen
  node makes the emitter loop, so the check cannot report it before stage 0 hangs.
- **Seven rewrites that lost scope or order, found by a review** (2026-11-10). Each turned valid KLambda into code
  that ran and gave another value, in shapes the kernel never makes, so neither the structure checks nor the suites
  could see them: the combined entry of `(lambda X (lambda X X))` bound the outer X last; sharing the factoriser's
  selectors moved a then branch inside a condition's `let` of a name it used; `deref=` dereferenced the first term
  after evaluating the second; a query's Lock, Key and Cont moved inside its B, L and K; a frozen argument went in
  through a parameter the body bound again; thaw substitution went inside literal lists; and integer arguments were
  substituted as if a parameter named `lambda` were the binder. Each now falls back to the plain lowering, with an
  eval-kl case that failed before. The kernel's lowered code is byte-identical: only `lower.shen`'s own output moved.
  - **Walkers that took a node's tail for a node** (2026-11-10, a review of emission). Twelve functions over
    normalised code recursed into a list's tail as if it were a node, and a tail can look like one: that of
    `[lambda apply Body]` is an `apply`, that of `[lambda var X]` a variable, and that of `[call var Args]` too.
    So with a parameter or a function named like a node tag, a thaw was substituted into a lambda's parameter, a
    capture was missed and a closure read a slot already overwritten. They visit a node's parts one by one now, and
    `vars-of` and `reads?` stop at constants. The kernel's lowered code is byte-identical.
  - **Then two more** (2026-11-10). A query's vector went back to the pool while a `freeze` in it could outlive the
    query and read it. Refusing every `freeze` would have ended pooling for nearly every query, so one is allowed only
    where the Prolog compiler puts a continuation: the last argument of a call after the query's own B, L and K. Every
    kernel query still pools (its lowered code is byte-identical), and so does a `defprolog` query compiled at run time.
  - **Documented, not changed:** `((fn F) A1 ... An)` for an open F that takes fewer than n arguments evaluates every
    argument before applying F to A1. Shen/Scheme applies it first: 1 against 0 for a `defun` whose call reads, as
    its second argument, what applying F to the first set. Code compiled from Shen gave 1 on both, a call to a
    function defined later included. Applying in order would mean lowering each argument twice, once for the named
    call and once for the curried one, on every open `fn` call; `docs/semantics.md` lists it as a deviation instead.
    And a variable named like the lowerer's own, `shen-jit.lower.arg1`, can be captured: those names are the lowerer's.
- **An `if` in a test** (2026-11-14, Apple M3 Max, against the build before, three alternating rounds, best of 5). An
  inlined call's guard is an `if`, which `test` did not take, so a predicate inlined as a test made a Boolean that was
  tested again: 9 of the 26 instructions of `(if (view? V) ...)`. Its branches are now tests themselves, as those of
  `and` and `or` are. 10,000 passes over 1,000 values: a predicate of two tests, `(and (integer? X) (< X 10))`,
  33.5 → 23.4 ms, and 29.3 → 23.4 with the code shifted by four unrelated definitions; a struct predicate
  19.1 → 18.7 (19.4 → 18.5 shifted); a struct pattern 21.3 → 21.0. The independent workloads were within 1%, THORN
  schubert 0.96, and the benchmark suite 1.00 to 1.01 over four rounds; its equality rows that moved by 3 to 5% compile
  to the same bytecode as before, so they moved with placement.
  - **Constant branches stay values.** At first a constant branch was a test too, a jump for `false` and nothing for
    `true`, which made `not` two jumps. `(not (number? X))` then went 14.2 → 15.4 ms: the JIT already follows the
    Boolean `not` makes to the one jump it takes, where a test, with no jump-if-true, needs a jump over a jump.
- **Linear call and thaw checks, and registers given back** (2026-11-22, Apple M3 Max, load 2.5 to 4.3). From an
  outside agent's branch, reviewed and measured that day. Whether code keeps nothing across a call was a forward
  search from each call with a limit of 4,000 instructions, past which code was made boxed; one backward pass gives
  the same answers within the limit, on 85,000 generated sequences, and the exact one past it. `thaws` no longer
  counts the thaws of a frozen binding's own variable when its code does not mention the one asked about, which was
  exponential on `share`'s chains of `[let G [freeze Else] ...]`. The helpers that compute a register give back what
  their operands took in the other bank, and an `if` to a register goes through `into-if`: four functions in `net/tcp`
  use fewer word registers, and the kernel's lowered code is the same.
- **An `if` for its effect** (2026-12-02, Apple M3 Max and the Ryzen VM pinned to a core, against the commit before,
  with the code shifted by 0 to 6 unrelated definitions, three rounds each). In typed code an `if` run only for its
  effect, as the first of a `do`, was computed into a slot that nothing read. `buffer.u8->`, inlined, gives back its
  view, so a loop filling a view moved it each round: a load and a store into the frame, which cost the Ryzen more
  than a cycle a byte and the M3 little. Each branch now runs for its effect, one that raises jumps nowhere after,
  and a variable or a constant for its effect is nothing. Filling a view, ns a byte: Ryzen 1.16 → 0.66 at every
  shift, M3 0.55 → 0.50. The other byte loops did not move, but at one shift of six, where the Ryzen's sum over the
  storage, whose bytecode is the same, took 0.65 and not 0.51. The typed libraries have 412 functions lowered
  otherwise, with 535 fewer jumps, mostly after a raise, 74 fewer moves and 18 fewer constants; the kernel's, the
  port's and the typed programs' code is the same, and the independent workloads were within noise. The same shifts
  confirmed the commit before, which turned typed loops' exit tests round, at every shift on both machines.
  **Rejected first:** going through the exit target that an inlined loop's effect uses, which ends every branch
  with a jump to the end: 568 jumps more over 400 functions, and a guard's `skip` arm jumping to the next
  instruction on its common path. **Measuring:** while another user's build ran on the Ryzen's four cores, the same
  build's byte loops took 0.53 to 1.11 ns a byte from run to run; quiet, within 2%. Look at its load before timing.
- **Memory kept for an inlined loop** (2026-12-02, Apple M3 Max, against the commit before, with the code shifted by 0
  to 6 unrelated definitions, three rounds each). Checking a view once, then looping over its storage, ran slower
  than `buffer.u8` each round: 0.73 ns a byte against 0.50. The loop was inlined, and its storage stayed in the slot
  its argument was computed into, which the inlined check had used for temporaries; the JIT keeps a slot's memory
  in registers only where one move or primitive writes it before the loop, so each round loaded the storage and
  tested its type. A parameter that an inlined loop going round passes on as it is and reads or writes bytes in now
  moves to a slot nothing has written: 0.73 → 0.38, as fast as the loop over the storage, at every shift; the other
  byte loops did not move. The typed libraries have 29 functions lowered otherwise, a move and a slot more each, as
  `hyperloglog.promote` and `fs.join`: building a HyperLogLog sketch through its promotion 34.8 → 34.1 ns an item,
  merging a sparse one into a dense one 7.35 → 7.45 ns a cell, within noise. The kernel's code is the same and the
  independent workloads were within noise. Not for a loop that does not go round: `buffer.equal?` inlines
  `equal-range?`, whose call of itself under `and` is tested, not gone round with, so it runs one round and calls.
  - **Found on the way:** `buffer.equal?` takes 5.7 ns a byte, as `equal-range?` is no loop: `(and (= ...)
    (equal-range? ...))` checks that its second argument gives a Boolean, so the call is not a tail call, and
    comparing 1 MiB nests a million calls.
- **A view loop's index tested once a round** (2026-12-02, Apple M3 Max and the Ryzen VM pinned to a core, against
  the commit before, with the code shifted by 0 to 6 unrelated definitions, three rounds each). With the view's
  check and fields out of the loop, a round still tested its index against the view's length, after the head's test
  of its end, and jumped over the code that raises where it fails. Where the head finds I below N and the round tests I below some L, as unsigned words,
  raising where it is not, with N and each L the same each round, the lowerer now computes before the loop the least
  of N and each L, as unsigned words, 0 where N is not above 0, and tests I below that at the head: where it is, the
  round runs without those tests, and else the body as it was. Summing a view 0.50 → 0.39 ns a byte and filling one
  0.50 → 0.41, against 0.37 and 0.40 over the storage, at every shift; the other loops did not move. 84 lines of the
  lowerer. Only six typed test loops are lowered otherwise: no library loop has this shape, as the libraries check
  a view once and loop over its storage, as `grammar` does, or run native code, so it serves loops users write with
  `buffer.u8`. The round's ordinary path is in the code twice, without the tests and with them. On the Ryzen, a sum
  over a view 0.87 → 0.65 and a fill 0.65 → 0.48, against 0.51 and 0.43 over the storage, at every shift.
  - **Not taken:** leaving the loop where the narrowed test fails and raising the index's error there, without the
    body again. An index below 0 passes an unsigned test against an L below 0, so that error is right only where
    each L is known not to be negative, which the lowerer does not know of a value computed before the loop. A test
    of a constant index, as `buffer-loop.pairs` reads byte 0 each round, stays; and a loop whose step may raise
    before the read, as `(fx- I 1)` may, keeps the view's check in the loop, so it is not narrowed either.
- **`buffer.equal?` as a loop** (2026-12-02, Apple M3 Max, against the commit before, two equal views of 1 MiB, 100
  comparisons, three runs). Its `equal-range?` called itself under `and`, which tests that its second argument gives
  a Boolean, so the call was no tail call: a call for each byte. It is an `if` now, and counts up to the end
  rather than down to 0, so the head's test bounds the index and the round falls through: 6.0 → 0.62 ns a byte
  sealed under `(optimise +)`, as a typed program has it, now a loop in registers; 4.0 → 1.49 sealed without it and
  4.4 → 2.4 open, as tail calls. The `if` alone, still counting down, gave 0.91, 1.75 and 2.7: the test of 0 jumps
  each round and the steps are checked. On the Ryzen VM pinned to a core, against the build before the narrowing
  above, sealed: 11.4 → 0.87 under `(optimise +)` and 8.7 → 1.62 without it. Its callers in `lib/` compare 20- or 32-byte digests in `git`.
  `make test-buffer` runs `tests/buffer_registers.shen` with `SHEN_JIT_PATH=lib`, so that it can read the
  library's code, which an installed library does not keep.
- **A floor for steps down** (2026-12-02, Apple M3 Max at load about 3 and the Ryzen VM pinned to a core, against
  the commit before, with the code shifted by 0 to 6 unrelated definitions, three rounds each). A loop that counts down over a view, `(if (fx< I 0)
  Acc (Loop V (fx- I 1) (fx+ Acc (buffer.u8 V I))))`, checked the view, its storage and its length each round:
  3.48 ns a byte, against 0.41 counting up. Its step comes before the read, and the walk that moves a check before
  the loop passed only steps up of a parameter that the head's test bounds above. A test now also gives a floor,
  as `(fx< I 0)` false finds I at or above 0, so that I less a constant that leaves it a fixnum is `word-`,
  unchecked, and the walk passes it: 3.48 → 0.52; reading at I - 1 down to 0, 3.71 → 0.58, and down to a
  variable, 3.69 → 0.56; a fill counting down, whose store already came before its step, 0.66 → 0.50, its step
  unchecked. Loops counting up and the 16- and 32-bit sums did not move. 56 lines more of the lowerer, which
  shares `shen-jit.lower.below`'s walk of a test through the lets of inlining. The kernel's and the port's code
  is the same, and 15 functions of the typed libraries are lowered otherwise, a checked `fix-` now `word-`, as
  `net-ipv4.sum-storage`, the checksum of IPv4, UDP and TCP, whose `(fx- Count 4)` follows `(fx>= Count 4)`:
  checksumming 1 MiB 0.166 → 0.133 ns a byte, at every shift. A test that finds I at or above a variable gives
  no floor, as the variable may be the least fixnum, which one less leaves: such a step stays checked, and raises
  before the read, as it did. On the Ryzen, at every shift: 4.97 → 0.87, 5.19 → 1.08 and 5.19 → 1.08, the fill
  0.87 → 0.65 and the checksum 0.216 → 0.162; counting up did not move, and a 32-bit sum, whose code is the same
  byte for byte, 0.569 → 0.596, as where it lies moved.
- **Steps that may raise run before the loop, and `=` of 0 turned round** (2026-12-02, Apple M3 Max, against the
  commit before, with the code shifted by 0 to 6 unrelated definitions, three rounds each). A loop counting down to 0
  by `=`, as `_ 0 Acc -> Acc` does, still checked its view each round: `(= I 0)` false gives no floor, so its step
  `(fx- I 1)`, which comes before the read, may leave the fixnums, and the walk stopped there. 3.64 ns a byte, against
  0.58 counting down with `(fx<= I 0)`. Such a step of a parameter by a constant now runs once before the loop, after
  the head's test and before the check, in the order the branch meets them, so that it raises there as the first
  round's would; the walk goes past it in the loop, where it stays checked, as the check holds from the first round
  on. That alone gave 1.03, as `(= I 0)` jumped each round and the view's length was read in it. `=` of a fixnum and 0
  is now turned round too, as an unsigned test of it at or above 1, so that a round falls through: 3.64 → 0.87 with a
  pattern of 0, 3.63 → 0.86 with `(if (= I 0) ...)`, and 0.75 → 0.58 over the storage, where there is no view to
  check. Counting down with `(fx<= I 0)` stayed 0.58 and counting up 0.41. 16 lines more of the lowerer. The kernel's
  and the port's code is the same; 42 functions of the typed libraries and 25 of the typed test programs have an `=`
  of 0 turned round, and the numeric typed programs took 0.97 to 1.00 of their time. What is left in such a loop is
  its step and its index, both checked each round. On the Ryzen VM pinned to a core, at every shift: 5.19 → 1.30 by
  `=` and by a pattern of 0; the 32-bit sum, its code the same, 0.569 → 0.596 again, as where it lies moved.
- **A loop counting down tests its index once a round** (2026-12-02, Apple M3 Max at load about 3, against the commit
  before, with the code shifted by 0 to 6 unrelated definitions, five rounds each). The narrowing above took only a
  loop whose head finds I below some N. One counting down has none, but its head goes round wherever I is at or above
  some constant C that is not negative: 0 for `(fx< I 0)`, 1 for `(fx<= I 0)` and `(= I 0)`. Where its round tests I
  less C below some L, as a read at `(fx- I 1)` does where C is 1, the lowerer now computes before the loop the least
  of the greatest fixnum and each L, as unsigned words, and tests I less C, a word, below that: where it is, I is at
  or above C, so the head goes round, and steps down by up to C are unchecked. Summing a view counting down to
  `(fx< I 0)` 0.513 → 0.439 ns a byte, to `(fx<= I 0)` 0.582 → 0.526, to 0 by `=` 0.857 → 0.521 and by a pattern of
  0 0.855 → 0.529; a fill counting down 0.501 → 0.407. Counting up, down to a variable, the 16- and 32-bit sums and
  the loops over storage did not move. 55 lines more of the lowerer. No function of the kernel, the port or the typed
  libraries is lowered otherwise, as none counts down over a view: it serves loops users write. A round at I less 1
  computes I − 1 three times, for the test, the step and the index, as the lowerer shares no computation between
  them: that is most of what separates those loops from one that reads at I. On the Ryzen VM pinned to a core, at
  every shift: 0.866 → 0.650 to `(fx< I 0)`, 1.082 → 0.866 to `(fx<= I 0)`, 1.30 → 0.866 by `=` and by a pattern of
  0, and the fill 0.652 → 0.485.
- **A 16- or 32-bit field's index tested once a round** (2026-12-02, Apple M3 Max at load about 4, against the commit
  before, with the code shifted by 0 to 6 unrelated definitions, five rounds each). The narrowing above did not take
  a loop over `buffer.u16-be` or `buffer.u32-be`, whose `field-offset` tests `(and (fx<= Width Length) (below? I
  (fx- Length (fx- Width 1))))`: its L is the view's length less a constant, computed in the round, under an `and`.
  An L may now be a value the narrowing takes less a constant K above 0, under an `and` whose first test finds the
  value at least K + 1 or less: before the loop that difference is computed unchecked, and the limit is 0 where it
  is negative, so that where I is below the limit the `and` holds. Summing a view's 16-bit fields 0.534 → 0.282 ns a
  byte and its 32-bit fields 0.627 → 0.570; the other loops did not move. 28 lines more of the lowerer. No function
  of the kernel, the port or the typed libraries is lowered otherwise. What is left of the 32-bit sum is
  `shen-jit.bswap32`, which has no word form: its value is boxed and the sum is a boxed `+`. On the Ryzen VM pinned
  to a core, at every shift: 0.869 → 0.550 and 0.596 → 0.408.
- **A word form for `shen-jit.bswap32`** (2026-12-03, Apple M3 Max at load about 3, against the commit before, with the
  code shifted by 0 to 6 unrelated definitions, five rounds each). `shen-jit.clz`, `ctz` and `popcount` of a fixnum in a
  word register had instructions of their own, `bswap32` none, so typed code boxed its argument, called the primitive
  and unboxed what it gave, or kept it boxed and added it with a boxed `+`, as a loop over `buffer.u32-be` did. It is
  `fix-bswap32` now, SLJIT's `REV_U32` after an unsigned test that raises the primitive's error out of line. Summing a
  view's 32-bit fields 0.547 → 0.134 ns a byte; the other loops did not move. 20 lines more: the instruction, its case
  in the JIT and the lowerer's lists. 147 functions of the typed libraries are lowered otherwise, 32,478 → 31,592
  instructions and 4,130 → 3,998 frame slots in them: `buffer.u32-be` and `u32-be->`, now with `fix-store32`, the
  big-endian 16- and 32-bit fields of `layout`'s structs, which `frame`, `git`'s index and `net`'s headers read and
  write, and `net`'s IPv6 addresses. Untyped code calling `buffer.u32-be` stays at 9.4 ns a call, the call's own
  cost. On the Ryzen VM pinned to a core, at every shift of 0 to 6 unrelated definitions, three rounds: the 32-bit
  sum 0.408 → 0.204, the other loops the same, but for the raw sum's 0.649 and 0.508, which went to the other build
  as the shift moved, its code the same; the typed tests pass there.
  - **Rejected:** `buffer.u16-be`'s byte swap as `bswap32` and a shift right by 16, for its five word operations: a
    16-bit sum 0.276 → 0.291, as the test of 32 bits and a move cost more than they save.

- **Negated tests** (2026-12-03, Apple M3 Max at load 2.5 to 4.5, against the commit before, three alternating
  rounds). `(if (not P) X Y)`, with the kernel's `not` inlined, made a Boolean of P's test, two constant stores and
  two jumps, and tested it again. The normaliser now swaps the branches, `(if P Y X)`, in a `cond`'s clauses too,
  and the JIT joins P's comparison or type test to the branch. Where P may give something other than a Boolean, a
  call or a variable, the test of its value stays in `not`'s inlined body, so that "X is not a boolean" still names
  `not` in the backtrace. A loop of 50,000,000 rounds that leaves when `(not (< I N))` holds 51.5–52.4 → 38.1–40.5 ms,
  and one that goes on while `(not (= I N))` holds 51.5–51.7 → 38.5–39.1, as fast as the same loops written without
  `not`, which did not move. 16 lines more of the lowerer. 24 functions of the kernel, the port and the lowerer are
  lowered otherwise, 4,268 → 4,148 instructions: grammar rules of the reader, `define`, `defcc` and `datatype`,
  `defstruct`'s, and the lowerer's own `norm`, `call` and `effect`. The independent workloads were 0.98 to 1.01 over
  7 and 9 rounds, but for startup, 4 ms, at 0.88 and 0.90, and THORN set at 1.02 and 1.03: 224.7 → 227.5 ms median
  alone over 25 runs, and 0.99 to 1.00 with the code shifted by 1, 3 or 6 unrelated definitions, as THORN runs none
  of the functions lowered otherwise. The benchmark suite was 1.00 over five rounds each, but for `match tuple
  (single clause, matching)` at 1.07, 15.4 ms on both alone and 1.00 to 1.01 in the suite shifted, and `vector create
  (big)` at 1.09 once, which moves with the heap pointer's parity. Counting an `and` or an `or` as a Boolean, as each
  tests its last operand itself, took 4 instructions more out of the same functions; rechecked at load 17, the loops
  were 51.5–55.7 → 40.8–42.2 ms, the plain ones 40 to 42 on both.
  - **Left as it was:** `(and A (not B))` in a test, which tests A, then follows `not`'s Boolean to the one jump the
    JIT takes. Making `not` a test there is a jump over a jump, which "An `if` in a test" above found slower. The
    next entry places the else so that it needs neither.
- **A negated test at the end of an `and`** (2026-12-03, Apple M3 Max at load 2.3 to 4, against the commit before,
  three alternating rounds). `(if (and A (not P)) X Y)`, the shape of a `where` guard after a pattern, still made
  `not`'s Boolean, as the swap above takes only an `if` whose whole test is `not`. Turning P's test round inside the
  `and` would copy Y or jump over a jump. Emit now places Y right after P's test instead: the tests before it jump to
  Y, and P's jumps to X where P is false and falls through to Y where it is true. A loop of 50,000,000 rounds guarded
  by `(and (> N 0) (not (< I N)))` 57.5–60.4 → 50.6–51.5 ms, level with the same guard written with `(>= I N)`, 50.5
  to 52.9 on both. 24 lines more of the lowerer, with the recognition of `not`'s body moved out of `norm-if` to be
  shared. 46 functions of the kernel, the port and the lowerer lose 4 instructions each, among them
  `shen.x.namespaces.qualify`, `shen.internal?` and `shen.free-variable?`, which reading code in a namespace runs:
  loading `datalog`, `json`, `git`, `grammar`, `http` or `smt` ran up to 0.4% fewer instructions, their times 0.97
  to 1.01. The independent workloads were 0.95 to 1.01 over 9 rounds, but for startup, 4 ms, at 0.86; the benchmark
  suite 1.00 over three rounds each, its one row above 1.04 `number equality (true)` at 1.07, whose loop is
  `symbol equality`'s, at 0.94 and 0.95.
  - **Left as it was:** an `and` whose else is a jump to a label, as the factoriser's shared failures are, which
    the first clause of `if` tests with jumps to that label: `not` there would need the jump over a jump. And a
    `not` before the last test, as jumps go only forward.
  - **A trap on the way:** each file of the lowerer lists its own externals, and `none` was one of `emit.shen`'s
    but not `normalise.shen`'s, so the `none` that `negated-test` gave was not the one `negated-last` compared it
    with. Every `and` then took the new clause, and stage 0 looped with `value-h` and `expr` handing
    `shen-jit.lower.none` to each other. `normalise.shen` lists `none` now.
- **Bounds at the edges of the fixnums, as the lowerer compiles** (2026-12-04). From an outside agent's review. The
  floors that let typed code step a register unchecked, the narrowing's floor from a loop's head test, and its guard
  of a field test, worked out E + 1, K + 1 and Low − K with the lowerer's own arithmetic, which raises past the
  fixnums. A typed definition loaded sealed that tested `(fx> I 2305843009213693951)`, stepped 2305843009213693950
  below a floor of −100, went round above the greatest fixnum, or tested a field as `field-offset` does with a
  constant of the greatest fixnum failed with "integer overflow", where 0.13 loaded the first three. Each now tests
  before it adds: above the greatest fixnum there is no floor, a guard compares W less 1 with K where W is above K,
  and Low is compared with the least fixnum plus K. Only the lowerer's own functions are lowered otherwise.
  `tests/typed/loops.shen` and `tests/buffer_loop.shen` have the four.
  - **A trap on the way:** the least fixnum written as a literal, `-2305843009213693952`, is a float to a host that
    is not Shen/Scheme, as its digits are past the fixnums before the sign applies (`docs/semantics.md`): the
    lowerer compiled by the earlier release compared Low with `-2.3058430092136934e18`, 512 above it, and Shen/Scheme
    with the integer, so the two hosts made different files, which CI's `shen-scheme-host` job checks. A second
    review found it. It is `(- -2305843009213693951 1)` now.

### Sealing and inlining

- **What is sealed** (2026-11-01). First decided as in Shen/Scheme: a later `defun` of a kernel name changes open
  calls only. Revised the same day: redefining a kernel, port or lowerer name raises, also through `eval-kl`, so that
  user code can inline them. Extensions stay open, as their tests reload them. Sealing user code is an option, off by
  default; a sealed call to an undefined name binds at its first call, so no file grouping is needed. With inlining
  and slot sharing (Apple M3 Max, campaign): open 1.00 → 0.93 × Shen/Scheme, sealed 0.89.
- **Limit of 15 nodes, two levels deep** (2026-11-01, Apple M3 Max, against 15). A limit of 40 grew the image 1.24 →
  1.72 MB and slowed the kernel suite 0.40 → 0.47 s. Bodies with real literals are refused, since stage 0's host and
  Shen/JIT may read their last bits differently.
- **Slot sharing** (2026-11-01, Apple M3 Max, campaign). A `let` of one variable to another shares its slot. Without
  it, sealed `realistic-call-heavy` took 0.29 s against 0.12 s open; with it, 0.073 s.
- **Open callees inlined too** (2026-11-03, Apple M3 Max). Measured first: a build with no arity check timed the same,
  and a call too large to inline costs the same open or sealed (1.5 against 1.6 ns), so entering past the arity check
  and patching open call entries were rejected. Open calls inline behind a guard that a redefinition patches: a small
  callee 1.4 → 0.76 ns, `realistic-call-heavy` 0.48, other drivers 0.845.
- **Compile time, accepted** (2026-11-03, Apple M3 Max, re-evaluating eight definitions, against a build from earlier
  that day). 253 → 310 µs a round, 269 without open inlining and 308 with one level of it, so taking it back means
  inlining less. Compile-heavy workloads lost 3-5%; switching open inlining off takes 1% back.

- **One-primitive bodies inlined at any depth** (2026-11-09, Apple M3 Max, load 3–5 with other work running,
  old and new executables alternated). The lowerer inlines small bodies two levels deep; a body that is one
  primitive over parameters and constants, such as a struct's reader, setter or predicate, now inlines at any
  depth, as it calls nothing. A buffer view's `check`, inlined into `buffer.u8`, had left its readers as calls.
  Library rows, medians of 9: `buffer.u8` 396 against 386 ms, `buffer.slice` 351 against 338, framing 402
  against 386, the others 0.4–1.3% faster. `make bench`, three rounds: geomean 1.00, no result differences;
  two pattern-matching rows at 1.15–1.18 timed 1.00 alone, a matter of placement. `make bench-independent`,
  7 rounds: every row within 1% but startup (5 against 4 ms). Stage 0 output changes in `t-star` and `types`.

- **Bodies of primitives alone inlined up to twice the size** (2026-11-09, Apple M3 Max, load 3–5 with other
  work running, executables alternated against the commit before). A struct's constructor is now one nested
  expression, `(address-> (address-> (address-> (absvector 3) 0 Tag) 1 A) 2 B)`, with no `let`, and a body made only of
  primitives over parameters and constants inlines up to 32 atoms instead of 15, and at any depth: a
  constructor of up to nine fields. 5M constructions: two fields 22.6 against 19.3 ms, four fields 94.3
  against 91.9 (the loop keeps every record, so copying dominates). An equivalence run with Datalog's
  union-find cell as a struct, 16 rounds: 30.62 ms with the constructor called, 30.35 inlined, against
  29.89–29.91 with the plain vector, which stays: the word the tag adds remains. `make bench`, three rounds:
  geomean 1.00; two equality rows at 1.06–1.07 timed 0.98–0.99 alone. `make bench-independent`, 7 rounds:
  0.93–1.01. Stage 0 output changes in `yacc`, which now inlines a few more of its small functions.
- **Up to 48 nodes** (2026-11-14, Apple M3 Max, load near 3, against the commit before). The spectral norm's
  element function, typed with `fl` and `fx` operators, is 33 nodes, so its row loop called it and stayed boxed,
  allocating a float per element. At 48 it inlines and the row loop keeps its floats in registers: 94.0 against
  40.0 ms. `make bench`, three rounds: geomean 1.00, no result differences. `make bench-independent`, 7 rounds:
  every row within 2% but startup, 5 against 4 ms in whole milliseconds. The executable is 2 KB larger, from the
  kernel's own bodies of 33 to 48 nodes now inlined at stage 0.
- **A lambda argument applied where an inlined body applies it** (2026-11-16, Apple M3 Max, load near 4, against the
  commit before). A call to a small sealed function was inlined, but a lambda passed to it stayed a closure, made
  before the body and called dynamically there: an inlined call binds its arguments after normalising the body, so
  `let-lambda`, which drops such a closure for a `let` written in the source, never saw them, and only `(freeze E)`
  arguments had a case of their own. `inline-frozen` now substitutes a lambda whose parameter the body only applies,
  under `let-lambda`'s conditions. Found while trying a `let-ok` that expands to `(bind R (/. X Rest))`, as
  `result.let-ok` does, with `bind` 11 nodes over two leaf helpers: 5,000,000 chains of three steps, four alternated
  rounds, sealed, 87.8–90.9 ms, and 62.8–64.6 with a non-ok result, now 52.9–54.3 and 42.6–43.3, as the macro's own
  code takes. Open, it is no faster: `open-call` binds each argument before the test that the definition is
  unchanged, as the call after a redefinition needs the closure, and putting the lambda in both branches instead
  would double the code at each level of a chain. Stage 0 output changes in the lowerer and in `tests/kl/ops.kl`, not
  in the kernel or the benchmark programs. `make bench`, three alternated rounds, load near 3: geomean 1.01, no
  result differences, rows from 0.95 to 1.08, the slower ones the `match` rows that do not match, `dict` and the
  realistic pipeline. All 57 of the suite's definitions lower to the same code in both builds, and timed alone the
  slowest row, `match tuple (single clause, not matching)`, took 66.2–69.5 ms against 66.0–68.1, and the pipeline at
  depth 7 130.8–135.6 against 130.2–132.0, with one run at 142: where code lies, not what it runs.
  `make bench-independent`, 7 rounds: every row within 1%, but those of a few milliseconds, startup 4 against 4 and
  the contract examples 15 against 14.
- **Contained bodies inlined at any depth, and errors' messages left cold** (2026-11-19, Apple M3 Max, load 3 to 4
  with other work running, executables alternated against the commit before). The TCP stack being written on the
  `net-dsl` branch spent 37% of its lossy run's samples in `buffer.u8`, called from typed loops that walk a byte map
  bit by bit, such as `measure-sack-pipe`, through `sacked?` and `marked?`: at the third level the read stayed a call,
  and so the loop stayed boxed. Every buffer accessor calls `shen.app` to make its error's message, which made its form
  `calling`, two levels deep. Now a small sealed body whose code calls nothing, not even in tail position, but where an
  error's message is made is marked `contained`, and inlines at any depth and is no level, as its own code inlined all
  it calls. An error's message, the argument of `simple-error`, inlines only bodies of primitives, which keeps code no
  correct run reaches small and keeps that argument true: with tail calls allowed, or with messages inlining contained
  bodies, two small functions that call each other that way made the lowerer recurse without end, and the CLI test
  has both. Stage 0 knows bodies only from their source, so lowering for it, and the self-hosting check, take a
  contained body as any small one, and the kernel's own code is unchanged but for its messages. The TCP lossy run
  (`tests/net_tcp.shen` there, mode 1) 262.4–264.0 against 248.9–250.0 ms, UDP's 25.8–25.9 against 25.7, the
  first runs (mode `wire`) 12.0–12.7 against 12.5–13.1, the 301 networking functions 13,327 against 18,314
  instructions, the executable 3.8 KB larger. The typed numeric programs of `make bench-numeric`, best of three:
  matmul 40.1 against 40.2 ms, trace 411.8 against 408.7, the others within 2% but nbody, 1.69 against 1.60. `make
  bench`, two alternated rounds: geomean 1.005, no result differences; `trap-error with get and handler that uses error
  (error raised)` 4.7–4.9 against 5.1–5.4 ms, and alone, a million raises, 48.6–50.2 against 50.6–52.3, as `get`'s
  message now calls `shen.app`. `make bench-independent`, 7 rounds: 0.97–1.01, startup 5 against 4. Stage 0 output
  changes in most kernel files, for their messages.
  **Rejected: three levels for every body** (against the commit before, load near 4). TCP 265.1 against 257.2 and
  278.4 against 266.2 ms, UDP 26.3 against 25.8: most reads stayed calls, as a boxed caller inlines a `calling` body at
  no depth. **Rejected: contained bodies of any size,** every accessor among them. TCP the same 6%, UDP 26.3 against
  25.1, but the networking code 13,327 against 23,907 instructions, `tcp.hash-round` 1,010 for seven reads and
  writes, its build 0.33 against 0.40 s and its first runs, startup aside, 4.6 against 7.0 ms. **Rejected: messages that inline as
  before but for contained bodies,** enough for the argument above: `get`'s raise as before, but the networking code
  18,773 instructions and the executable 1.5 KB larger, for a rule harder to state.
  **Fixed on the way:** `registers.shen` did not declare `return`, the tail calls, `jump-if-false`,
  `jump-unless-entry`, `closure` and `capture` external, so `exits-first?` compared instructions with names the
  namespace had prefixed: code that kept values in registers and called before a return, a tail call or a branch was
  made boxed, against what design.md says. Alone: the networking code 13,327 against 13,371 instructions, its timings
  and the numeric programs the same.
- **Functions that call each other, inlined a bounded number of times** (2026-11-24, Apple M3 Max, load 3 to 5 with
  other work running, against the commit before). A typed module of `up`, whose tail call was of `up2`, and `up2`, whose
  tail call was of `up`, with a caller of `(up 0 1)`, ran out of 512 MB in 5.8 s as it loaded, with nothing but
  `numbers`. `up` was made first, so `up2` was not there to inline: its code kept the tail call and was `typed`, inlined
  at any depth. `up2` inlined `up`, so that its own tail call was a loop's jump, its code called nothing and it was
  `contained`, at any depth too. Nothing then stopped the caller. Both claims rested on "its own code inlined all it
  calls", which a call of what is made later breaks. Written in place, with no `let`, `up` was 14 nodes rather than 18, so
  small and no `typed` body, and two levels deep. Found with it, all older: two `typed` bodies, with the same end; two
  untyped sealed functions, each `contained` as each calls the other outside a message but only on its way to a raise
  (out of memory in 2.4 s); and two sealed bodies of primitives and each other, over which `leaf?` recursed (stack
  overflow in 0.6 s). Now no contained or typed body or loop is inlined inside itself, which loops alone were
  kept from; `leaf?` takes no body twice on one path; and a body whose tail call is of a function not made yet is
  `calling`, two levels deep. The four load in 0.02 s and give what the same code gives open. Of 600 generated sets of
  two to six functions that call each other, in tail position, under arithmetic, before a raise and in messages, each
  loaded typed, sealed and open, all agree and load in 0.02 s, where 21 of them ran the build before out of memory.
  Nothing else changes: of the 358,856 definitions that 31 suites, the typed numeric programs and every library loaded
  sealed lower, none has other code, and one another mark, `tcp.connected`, whose tail call is of what is made after it.
  Stage 0 output changes in the lowerer alone. Loading the networking and `git` libraries sealed and building
  the numeric programs, instructions retired, median of 7: 0.999 to 1.002. The executable is 792 bytes larger.
  **Rejected: the first two alone.** Functions that call each other were then inlined along every path that takes none
  twice. Typed states over an index that each go on to four others, with a caller: eight of them loaded and ran in 0.15
  s, ten in 2.8, twelve not in 60, and ten that go on to five in 36. With the third, twelve that go on to six take 0.05.
  **Rejected: `calling` for any tail call,** a line shorter. 27 functions of `hyperloglog` and the networking change mark,
  all but one with tail calls of what was made before them, which cannot come back. One has other code:
  `hyperloglog.add!` takes `buffer.check` in and keeps registers, 127 instructions against 11, which was not timed.
  **Rejected: "made already" for contained bodies too,** in place of "not inside itself". It would do for calls of sealed
  functions, but an open function may be replaced by a sealed one that calls back, as a grammar rule's stub is, and
  counting open calls changes `sqlite.fail`.
- **Calls into a later file, and the kernel's calls one argument at a time** (2026-12-03, Apple M3 Max, load 3 to 11
  while the runs went on, against main 233f8d2d). A library's file that calls into a file its module loads later, as
  `fs.shen` calls `sized` and `io/io.shen` calls `finish`, gets `(((fn F) A) B)` from the kernel, which did not know
  F's arity then. Two things kept that from a named call. Sealing takes in a name before its definition, so a sealed F
  with no arity yet fitted neither `fn` rule and was `(fn F)` applied. And the open rule tested whether F takes one
  argument, that of the innermost application, so a function of two never passed. Each such call went through `fn`,
  a property lookup and the lambda form's closures, and the first in a process made the lambda form by `eval-kl`, which
  in a saved executable JIT-compiled the lowerer: about 300 KB of native code and 2 ms. `shen-git` paid it in every
  command, in `io.with-endpoint`'s call of `finish`. The nested form is now taken as `((fn F) A B)`, and a sealed F with
  no arity yet is tested as an open one is; about 118 calls in `lib/` reach a later file of their module, by a count of
  the sources. A sealed call into a later file, two million rounds: 20 → 1.7 ns, one argument or two. `shen-git`, 20
  rounds alternated, medians: no command 5.9 → 3.8 ms, `status` 21.8 → 19.1, `log --oneline -n 50` 12.4 → 10.0,
  `diff --name-status` over 30 commits 16.1 → 13.8, `show` 9.1 → 6.8. Stage 0 output changes in the lowerer alone.
  Where F takes fewer arguments than the call gives, every argument is now evaluated before F is applied to the first,
  as `((fn F) A1 ... An)` already was (`docs/semantics.md`), with a CLI case.

### Factorisation

- **No factoriser in the lowerer** (design, 2026-11-01). That VM's bytecode compiler took about 3.4k lines with
  factorisation and pattern work. The lowerer uses the kernel's `shen.factor`, as Shen/Scheme does.
- **`define`'s output factorised** (2026-11-02, Apple M3 Max, without `(factorise +)`). Only that output, since
  `shen.factor` raises on a `cond` with no final `true` clause; `ps` still shows it as written. A 12-element list
  pattern 17.4 → 3.6 ns, twelve clauses 263 → 5.9 ns.
- **Bodies reuse what tests bound** (2026-11-03, Apple M3 Max). The factoriser binds parts of the argument inside the
  `and` chain, out of the body's reach, so the lowerer makes the chain nested ifs failing to a label: `nested list
  pattern (matching)` 9.2 → 6.4 ns. This first made the kernel's failure continuation a closure on every call:
  `realistic-pipeline` 1.15-1.22 times as slow, caught by a campaign rerun and fixed that day.
- **That rule made clause chains cubic** (2026-11-04, Apple M3 Max). One `defprolog` of 400 facts loaded in 23.3 s,
  now 0.23 s (Shen/Scheme 0.30). 5000 facts take 43 s against 24; the rest is the kernel's compiler, left alone.
- **Documented, not fixed: what the factoriser changes** (2026-11-10, found by a review of the port). Factorising
  every definition is `(factorise +)` always on, and Shen/Scheme 0.53 with it gives the same answers as here in
  three cases where the kernel as written, and Shen/Scheme by default, do not. A guard that consecutive clauses
  share runs once, as `define` puts a guard's tests in the same `and` chain as the patterns'; a guard that changes
  the vector matched leaves later clauses a read made before it; and `factor-selectors` reads `(hdv V)` before a
  clause that ignores the first element, so a vector whose first element was never set raises. The first two are
  effects in guards, which should have none. The third is a bug in the kernel's factoriser, the same in
  S43/Sources/core.shen. Rejected: marking each guard so that none is shared, and here, a port override
  of `factor-selectors` that moves `tlv` but not `hdv`, costing a read of the first element for each clause tried
  that uses it. Upstream, `factor-selectors` would give `factor-selectors-h` `[[tlv X]]` for `@v`. `semantics.md`
  had said this factorises as Shen/Scheme's compiler does, which these cases disprove.
- **Rejected: testing shared clause tests once before the chain** (2026-11-03, Apple M3 Max, trial build). A
  12-element pattern went from 22 compares to 12, and `match list (multiple clauses, matching)` stayed at 5.1 ns
  (earlier prototype 4), as the compares are predicted.

### Kernel overrides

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

### Prolog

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

### Native code written by hand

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

### Declaration lookup and proof search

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

### Managed structs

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


### Kernel pins and reproducible stage 0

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

### Not tried yet

- **Correctly rounded fractions and negative exponents.** They do not overflow, so they read as the kernel reads them, as under Shen/Scheme: `0.3` as `0.30000000000000004`, and `1e-300` as `1.0000000000000022e-300`. Measured on 2026-11-05, 59% of random fractions land on the nearest double, the worst 1 unit
  in the last place off. `shen-jit.decimal` could read them too, at the cost of differing from the kernel and Shen/Scheme.
- A dictionary behind `shen.sysfunc?`, 60% of reading code in a package (2026-11-02). It needs a way to tell that the
  278-symbol list changed.
- The lowerer lowering itself as a gate on every change, after Wirth and Gutknecht's rule that an optimisation must
  speed up the compiler compiling itself; and an audit of special cases against workloads outside the benchmarks.
- Raw slots for 64-bit integers and unboxed doubles, SIMD, and SLJIT operations written from Shen. Declared
  signatures, so typed code can call installed procedures.
  Typed code now keeps fixnums, words and floats in registers ("Floats in registers in typed definitions",
  "Fixnums in word registers in typed definitions" and "64-bit words, and typed bodies inlined at any depth", under
  "Modules and typed programs"), but not across calls: "Registers across calls of functions: not built", there too.

## Runtime, threads, platforms and usability

Times are from an Apple M3 Max under macOS unless an entry names another machine. "The Ryzen VM" is a Hyper-V virtual
machine on a Ryzen 5 5600X with Ubuntu 20.04, gcc 9.4 and glibc 2.31. A bare ratio is new time over old time.

### Threads

- **Real threads under one global lock (2026-11-04).** Programs written for Shen/Scheme call `thread`, which is Chez's
  `fork-thread`, as in `(thread (freeze (tk.event-loop)))`, and failed here with an undefined function. We started with
  the simple case: one thread runs at a time, which gives concurrency for work that waits and no speed-up from more
  cores. Join, mutexes and channels are left out, as in Shen/Scheme. `thread` is defined after sealing ends, so that
  programs may define their own.
- **No measurable cost until the first thread.** Each thread's guest stack and handlers are swapped into the VM's fields
  at a switch, so emitted code and hot paths do not change. Against the build before: benchmark campaign 0.997, workloads
  outside the benchmarks 1.00. About 355 lines in all, against an estimate of 120 to 200.
- **Loop checks are needed once threads exist.** A 10 ms ticker asks the way Ctrl-C does, and a thread gives way at a
  frame or loop check, or while it waits on stdin. Without loop checks a spin-wait on a global would hold the lock for
  ever, so the first thread has all code compile again with them. On the Ryzen VM an empty loop then takes 0.54 ns
  against 0.43, and building short lists 1.08 times as long.
- **`exit` could hang:** it flushes every stream, and waits on one that another thread is blocked reading. With threads
  the process flushes what was written and calls `_exit`, so `SHEN_JIT_STATS` prints nothing then.
- **A release woke the whole queue (2026-11-07, Apple M3 Max, against the build before).** Waiters sleep on one of 16
  condition variables, by ticket, in place of one that every release broadcast to. Threads waiting on a socket take the
  lock 10 times a second, so this grew much faster than their number. CPU seconds during a 6 s wait, old then new:
  100 threads 0.56, 0.29; 300 threads 2.25, 1.60; 1000 threads 595, killed at 40 s without finishing, then 21, finishing
  in 6.2 s. Handoffs did not change: 4 threads polling 50000 times each 0.57 to 0.60 s, 0.58 to 0.59 s; 4 busy threads
  under the ticker 0.51 s, 0.52 to 0.53 s. 1024 variables did no better than 16 (1024 then 16: 300 threads 1.25, 1.39;
  1000 threads 23.4, 21.5), so collisions are not what is left at 1000. What is left there is 10000 lock round trips a
  second, which we did not take further, as 1000 idle threads is not the frequent case. Longer poll slices would cut it,
  and would slow the response to Ctrl-C.
- **A closed pipe ended the process (2026-11-07).** SIGPIPE was at its default, so `write-byte` to a pipe nobody read
  died with status 141, and only sockets avoided it, with their own flags. A review of an I/O library found this, as its
  contract promises an error. It now has a handler that does nothing, set at startup, and the write fails and raises.
  `SIG_IGN` was rejected: an ignored signal stays ignored across exec, so a child such as `yes | head` would see EPIPE, and
  every spawn would have to reset it. A handler is reset by exec, as a test checks. Dying quietly when the uncaught error
  is a broken stdout was left out: `| head` now prints one error and exits with status 1, as Python does, and that
  would take a special case at the top level. The flags in `lib/socket.shen` are now redundant, and stay until someone
  changes that file.
- **Not changed: a loop already running when the first thread starts (2026-11-10).** It keeps the code compiled
  without loop checks, so a call that starts the first thread and then spins on it never gives way, and hangs, where
  Shen/Scheme finishes. Compiling the checks in from the start would cost every program without threads what they
  cost with them, as above; patching the jumps of running code would mean recording every loop's back edge. The
  guide says to start a thread before such a loop, or to spin in a function called after.
- **A backtrace shared by every thread (2026-11-10).** A thread kept its handlers, roots and, since that morning, its
  exception, but `vm->trace` was one for all, and a trace is not captured over another: once one thread's error had
  one, every later thread's error showed it. A thread keeps its own now, as it keeps its exception.

- **Removed (2026-11-12),** with isolates in its place, which run in parallel (design D). Nothing in the runtime
  swaps a thread's stack, handlers and roots any more, collections scan one stack, and the ticker and `PREEMPT` are
  gone, with `thread.c`'s 355 lines; what stayed of it, the C stack bounds and leaving with `_exit` while other
  threads may be blocked on a stream, moved to `isolate.c`. A `blocking` foreign call no longer copies its byte
  buffers, as nothing else moves the heap during it. Until isolates serve HTTP connections, the listener serves
  them one at a time, in the program that calls `http.run`, until a handler stops it. Tests that ran a peer in a
  thread take turns instead, a loopback connection waiting in the listen backlog and a short message in the socket,
  or run the peer in an isolate where waiting is the point, as for an 8 MB send; those that had another thread collect
  while C waited were dropped, as no other thread collects an isolate's heap.
  Against the build with isolates, alternating, the benchmark suite's geometric means were 0.99 and 1.00 over two
  rounds; `make test-libs` took 39 s against 92 s, the worker suites gone.

### Structured workers (2026-11-08 to 2026-11-10, Apple M3 Max)

Parallel Datalog queries, as fork/join over a relation split in shards, with the whole lookup relation in each.
8000 facts give 2,208,520 pairs; warm medians of three shuffled rounds.

- **Rejected: processes supervised from Python** (2026-11-08). 393 ms sequentially, 397, 338 and 321 ms with 1, 2
  and 4 workers: evaluation scaled, but turning the results into Python values took most of the time.
- **Processes under a Shen parent, over nonblocking pipes** (2026-11-08). 94 ms sequentially, 97, 49 and 28 ms with
  1, 2 and 4 workers; a cold scope of 4 workers 44 ms against 104 locally. Kept as the baseline, not as code.
- **A runtime per OS thread** (2026-11-09). 4 workers 28.15 ms, against 93.81 sequentially and 27.44 with 4
  processes; starting a scope 4.34 ms against 6.01. No clear warm advantage over processes. Making it possible
  moved the equality depth, the JIT's slow-primitive flag and the list of deleted C roots out of process globals.
- **One read-only index shared by all workers** (2026-11-09). An 18 MiB graph index and 65536 queries: 4 workers
  sharing it 3.42 times serial throughput warm and 1.74 times over a whole scope, at a peak of 102 MiB against 174
  MiB with a private copy each. Small jobs are faster serially. This is what threads give over processes. The view
  has a type of its own, as a pointer type would let it become writable; a byte read tests for it only after the
  test for a pointer has missed, so ordinary reads keep their path. Adding the type to `obj_words`'s switch made
  `=` on trees 1.25 to 1.35 times as slow, by where the compiled comparator's code fell, which the equality change
  under "Equality" fixed and more.
- **Single-threaded cost** (2026-11-10, against main's lowered-node walker fix). Three interleaved rounds give
  a 1.004 geometric mean worker/main time over 98 rows. Numeric and nested-tree equality span 0.961-1.040 and
  0.980-1.043 across 32/64-byte C function alignment and 0/5/32 unrelated Shen definitions compiled first;
  independent workloads span 0.974-1.052, excluding startup. Results remain workload and placement dependent.
- **Supported range:** 1-64 workers. Core/library and normal/stress worker checks pass on macOS arm64,
  Linux x86-64 and Windows x86-64, with static Linux worker checks, both bootstrap hosts and a full 64-worker
  scope. Worker, map and codec suites pass ThreadSanitizer and Rosetta; 20,882,371 differential checks find
  no primitive failures.
- **Not kept from the experiment:** a barrier, primitives for timing, thread CPU time and counts, which only the
  benchmarks used, and reading the shared input by index, which the view replaced; 6 primitives remain.
- **Source-deps batches** (2026-11-09). The call graph of the runtime's own C, exported once as integer indexes in
  the shared buffer, 4096 reach and impact queries: 4.211 ms sequentially and 1.967 ms with 4 workers warm, but
  8.133 and 7.253 ms per batch with the export and a scope of four batches. Writing the report outweighs both, so
  the CLI stays sequential by default. The indexes beat the recursive Datalog walk on their own, apart from threads.
  Byte and value reports agree with sequential execution at 32 and 64 workers. Each child's heap cap is at least
  64 MiB so the application image fits; the 64-worker maximum therefore has 4 GiB of configured child capacity.
  Contiguous shards are this workload's limit: interleaving the same uneven queries took 4 workers from 2.592 to
  1.072 ms. **Rejected for now:** scheduling smaller jobs, which this balanced workload does not need.
- **`parallel.map` over copied values** (2026-11-09, 2026-11-10). 16 coarse jobs 16.053 ms sequentially and 4.528
  ms with 4 workers, 16.098 and 5.791 ms per batch over a scope of four. The first codec wrote each number through
  a temporary buffer view, 78,475 of them per result: writing into one buffer the encoder owns took encoding a
  real result from 10.001 to 1.225 ms, and 4 workers on the source-deps queries from 8.527 to 3.912 ms warm, still
  above packed bytes, which that example's CLI keeps.

- **Removed (2026-11-12),** with `parallel.map`, parallel Datalog and the `source-deps` example's batches over them,
  to come back over isolates: `worker.c`'s 447 lines, six primitives, the shared view's object type and its two
  branches in the JIT's byte paths, three libraries and their tests and page.

### Isolates (2026-11-12, Apple M3 Max with 16 cores, against foreign functions in the program space)

Step 3 of design D: isolates on OS threads over the builder's program, spawned by name, with one copier for
arguments and messages, channels, `receive-any`, monitors, `kill`, the compile lock, installs by rendezvous, and
publication hooks, which the grammar library uses. About 1,310 lines in `isolate.c`, comments included, and 350
elsewhere, against an estimate of 850 in all.

- **Parallel work:** `fib 32` eight times took 105 to 122 ms in sequence, 13 to 15 ms in one isolate, and 15 to 18 ms
  in eight at once, with the machine at a load of 3.
- **Messages:** a small message there and back 3.4 to 4.1 µs; a list of 40,000 elements, numbers, strings and reals,
  there and back 3.1 to 3.4 ms.
- **Spawning:** a spawn with a reply and the isolate's end first took 285 to 311 µs, nearly all in reserving and
  releasing three 64 GiB heap regions: alone, reserving, touching and releasing 192 GiB took 202 µs, and 24 GiB 32 µs.
  An isolate reserves 8 GiB a region, and the whole took 42 to 48 µs. What is left is mostly address space, clearing a
  new stack and global slots, and starting a thread. **Not tried:** keeping ended contexts for new isolates.
- **Channels:** a profile of 200,000 spawns, each leaving its reply channel open, showed the search for a free slot,
  linear then. A free list replaced it. Such channels stay until their receiver ends, as the spec says; freeing a
  channel once its receive endpoint is dropped would need the collector to track endpoints, as it tracks files.
- **Defining beside isolates:** 200 definitions took 4.8 ms beside four busy isolates and 0.7 ms alone, about 20 µs a
  rendezvous.
- **Without isolates,** nothing in emitted code changes: the growth stub compares one more value, and compiling at a
  first call takes a lock only once isolates exist. Benchmark suite, alternating with the build before, geometric
  means 1.01 and 1.00 over two rounds, a 1.20 on one compile-pipeline row in the first round reading 1.01 in the second.
- **Deadlocks found before running:** an isolate waiting for the compile lock, which the builder holds for a whole
  rendezvous, counted as running, so the builder would wait for it for ever; it now waits inside a blocking region,
  and the lock is recursive, as the builder collects while it holds it. An isolate starting during a rendezvous counted
  as running too; it is counted from its first turn. An isolate clearing its interrupt just as the builder set it could
  keep the limit the builder cleared, and frame checks would miss it, so the builder asks again every millisecond.
- **The fix-up:** a name published while an isolate holds its own symbol for it must not give that isolate two symbols.
  The isolate collects once with the fix-up on before anything published can reach it: at its next safe point, and as
  it receives or interns, which may collect anyway.
- **Handles print themselves:** an endpoint or isolate is an absvector whose first element is a tag. With the
  primitive's name as a tag, printing one failed, as the printer calls an absvector's first element when it names a
  function; the tags are now port functions that print them.
- **A bug on the way:** a collection raised the count of function cells to cover cell 0, the reserved one, even in a VM
  that had made none, and its next collection read a chunk that did not exist; `test_runtime` caught it.
- **Checks:** 34 cases, 20 runs in a row, under a collection at every allocation (10 s), and under ThreadSanitizer,
  which reports only the builder's writes of an isolate's interrupt and limit, the protocol Ctrl-C and the thread
  ticker use.
- **Rejected: letting `(fn F)` cross.** Made in the builder, it is a closure compiled into the builder's heap, which
  the spec had crossing by pointer; that would need the builder's lambda forms in the program space. Passing the name
  is enough, as the isolate gets the function with `fn` itself, so a function crosses by its name.
- **Open:** a definition whose promotion failed stays in the builder's heap, where an isolate must not call it, though
  none of 2,611 does with the libraries loaded.
- **The name:** isolates, as what sets them apart is a heap, globals and a property list of their own, with values
  crossing only as copies or shared immutable data, and the name does not tie them to OS threads. Rejected: process,
  which `lib/process.shen` uses for the operating-system processes it starts, with its own `process.kill` and `make
  test-process`; thread, the name of the global-lock feature they replace, which also suggests a shared heap; worker,
  after the worker scopes they replace; actor, since messages go to channels, not to the isolate; fiber or task, which
  suggest many cheap cooperative ones on one thread, a name kept for that if it ever comes.

### Isolates made simpler (2026-11-12, Apple M3 Max, against the build without threads)

The owner's decisions after step 3 (design D's spec, "Simplifications"), each taking machinery out:

- **The program is fixed while isolates run.** Defining, foreign definitions and arities raise in the builder until
  every other isolate has ended. Gone: the rendezvous, the blocking regions around foreign calls, C's release, stdin
  and the compile lock, the re-asking every millisecond, and the publication counter. Few programs need to define
  beside running isolates; one that does defines first, or waits for its isolates' ends.
- **One table of symbols for every isolate.** At the first spawn the builder's own symbols are published, and from
  then on a new name's symbol is made in the program space under a lock, by whichever isolate interns it; any
  isolate numbers globals under the same lock. Gone: isolates' heap symbols, the fix-up collection, the per-isolate
  dictionary of unnumbered globals with its sweep, and symbols crossing by name. **Cost:** no symbol is freed once
  isolates exist. Two races ThreadSanitizer found in the lock-free lookup, on a test of eight isolates interning
  and numbering 3,000 shared names each: a lookup re-read the empty entry where its probe stopped, which another
  isolate could have filled with a different name, and without ordering; it now returns what the probe read. The
  count of global numbers is read atomically by collections. With those, it reports nothing.
- **`kill` at channel operations only.** A safe-point `kill` would need a loop check compiled into every loop once an
  isolate exists, which cost 0.54 ns against 0.43 an empty loop turn on the Ryzen VM when threads needed it (under
  "Threads"). A killed isolate now raises at its next send or receive, or before it starts, and is woken if it
  waits; `ATTEND` and the recompiling at the first spawn are gone. A bug on the way: `send` checked only while the
  channel was full, so a killed isolate sending into room went on; GC stress showed it.
- **A definition's code holds only what the reader makes.** One holding a vector, closure or other value with no
  syntax is refused rather than left in the builder's heap, where an isolate calling it would have crashed. So
  function cells point only into the program space, and collections no longer scan them. Rejected: copying such
  constants as read-only values, which would have needed the store check on every vector store. Native code's
  `(const E)` follows the same rule.
- **Grammars compile after the form that defines them.** Compiling at the end of the outermost load, decided first,
  fails for a script, which is one load: an isolate it spawns would find loops not compiled, and the builder cannot
  compile beside it. Compiling at definition, during macro expansion, comes before any of the file's functions exist,
  as the kernel expands a whole file before evaluating it, so every guard calling one would lose its table. So a load
  runs functions registered with `shen-jit.after-form` after each form, and the grammar library compiles there the
  loops of rules whose forms have run. No guard in the libraries loses its table; two test grammars whose guards are
  defined after them are now tested in place. Laziness had saved about 10 ms of an 80 ms load of the HTTP and JSON
  libraries, 92 loops.
- **Size and speed:** the runtime lost about 220 lines net, `isolate.c` going from 1,377 to 1,182. Benchmark suite,
  alternating: geometric means 0.99 and 1.00 over two rounds. A spawn with its reply and end 47 to 48 µs against 49
  to 52, a small message's round trip 4.1 µs against 4.2 to 4.3, a 40,000-element list's 3.17 to 3.20 ms against 3.37
  to 3.45.

### The HTTP listener on isolates (2026-11-12, Apple M3 Max with 16 cores, against the listener serving in turn)

Step 4 of design D. `http.run` supervises, in its caller, an isolate for each connection, at most `max-connections`,
given the accepted descriptor, which it alone then uses. A handler goes by name, `f` or `[f Arg ...]`, as closures do
not cross, and stops its server with `(http.stop (http.current-server))`, a copy that holds the supervisor's channel.
The supervisor asks a connection to stop by closing a channel the connection looks at, and kills those left once the
grace has passed. The runtime gained `shen-jit.wait-any`, a wait on several receive endpoints with a time limit that
receives nothing, and `shen-jit.check-kill`, which the I/O library's socket waits call between their slices of
100 ms, so that a kill reaches a connection waiting on its socket. The listener has 387 lines, against 327 over
threads in 0.7 and 233 in turn; `isolate.c` 77 more.

- **Requests:** 64 from 8 Python clients, each on a connection of its own, in milliseconds, three runs each:

  | Handler | In turn | One connection at a time | 8 at once |
  | --- | --- | --- | --- |
  | `GET /health` of the `sqlite-http` example | 9 to 13 | 10 to 15 | 12 to 13 |
  | A handler computing `fib 25`, about 0.5 ms | 35 to 37 | 39 to 41 | 12 to 13 |
  | `POST /counters/x`, a SQLite write | 26 to 29 | 32 to 35 | 75 to 150 |

  A connection costs about 30 µs more, its isolate's spawn. Concurrent writes to one SQLite database wait for each
  other in SQLite's busy handler, which sleeps between its attempts; that is the application's to arrange, with WAL or
  one writer (below). Serving in turn, a client that stalls holds every other back until its own timeout.
- **Found on the way: a supervisor that sleeps when full.** Waiting 50 ms between looks once `max-connections` were
  open, as the listener over threads did, made each request at one connection at a time cost 52 ms, 3.3 s for the 64,
  as the next connection waited for the sleep to end. So the supervisor waits on its channel and the connections'
  monitors with `wait-any`, which returns as soon as one ends or tells, and polls the listener only while there is
  room.
- **Rejected: an acceptor isolate** feeding the supervisor accepted descriptors through a channel, which would let the
  supervisor wait on channels alone and never poll: one more isolate, and the descriptor would cross twice, for no
  gain in latency, as the poll returns as soon as a connection arrives.
- **Rejected: the supervisor in an isolate of its own**, so that `http.listen` returns with the server running, as in
  0.7. `http.state`, `http.stats` and `http.wait` would become requests and replies, and the program beside it could
  not define anyway, as the program is fixed while isolates run.
- **Rejected: counting failures from the monitors' reasons.** A connection that fails would have to end with an error,
  which an isolate prints on stderr; it tells the supervisor's channel once instead, before it ends, so the
  supervisor takes the messages after the ends it has seen.
- **Foreign functions:** their address, found at the first call, is stored and read atomically, as connections in
  several isolates may find it at once; they store the same value.
- **`lib/handle.shen`** counts what its handles hold in globals, unbound in an isolate: it now starts each isolate's
  count from nothing.
- **Known:** a connection killed before its function has started leaves its descriptor open; only a grace of 0 can
  kill one that young.
- **Checks:** 43 listener cases, 15 runs in a row and 24 at once on a loaded machine, and under ThreadSanitizer with
  the 42 isolate cases, which reports nothing. The listener's saved image passes under a collection at every
  allocation. The `sqlite-http` example's test has its stalled connections back.

### A write-ahead log for the `sqlite-http` example (2026-11-12, Apple M3 Max, against the listener on isolates above)

Writes from connections in several isolates had become slower than serving in turn, so the example's database keeps
a write-ahead log. 64 `POST /counters/x` from 8 Python clients, in milliseconds:

| | In turn, rollback journal | Isolates, rollback journal | Isolates, write-ahead log |
| --- | --- | --- | --- |
| One connection at a time | 27 to 30 | 32 to 35 | 18 to 21 |
| 8 at once, ten runs | 26 to 30 | 75 to 150 | 26 to 101, median 46 |

Reads and `GET /health` are unchanged. The example's 32 concurrent increments took 8 ms, against 383.

- **The log must stay open.** Each request opens a connection of its own, and the last connection to close
  checkpoints the log and removes it: alone, a write took 2 ms with the log against 0.32 ms without, and 76 µs once
  another connection held the database. `sqlite3_open` reads nothing, so the connection that the server holds while
  it runs (`counter-app.await`) reads the database once.
- **Rejected: `synchronous=NORMAL`.** It gained nothing measurable, 26 to 101 ms for the 64 at once, for a commit that
  can be lost on a power loss.
- **Left: concurrent writers.** SQLite takes one writer at a time and makes the others retry in its busy handler, which
  sleeps 1 ms or more for a write of 76 µs, hence the spread at 8 at once. The fix is one isolate owning the database,
  to which the others send their writes, which also holds it open; left for later.

### Shared storage (2026-11-13, Apple M3 Max, against the write-ahead log above)

Step 5 of design D: `(shen-jit.share X)` copies `X` into the program space through the copier sends use, where any
isolate reads it by pointer and nothing changes it. A fragment is laid out in one run of the program space, taken
under the lock that guards making symbols there, so any isolate can share; the spec's rule that only the builder may
share data holding its own symbols went with the one table of symbols. 77 lines more in the runtime, and the copier into a
heap and into the program space are one function now.

- **Immutable by a header bit, not a range test.** The spec had every store test whether its address lay in the
  program space: the space's bounds, a subtraction and a comparison on every `address->` and byte store. Bit 7 of a
  header, above the type's four bits (twelve types), marks a shared vector or byte buffer instead. Stores already
  test the header's whole low byte, so a shared one fails that and goes to C, which refuses it; reads test it through
  a mask, now without bit 7, with no more instructions. `absvector?`, which loads one byte, and `=` on two objects,
  which compares headers before calling C, take one instruction more each, and a loop keeping a buffer's base and
  length in registers compares once more on entry. C refuses stores through `is_read_only`, `address->`, Prolog's
  binding vectors and dictionaries, whose entries are pairs that only they change.
- **Cost:** benchmark suite, alternating with the build before, geometric means 1.00 and 0.99, no group outside 0.91
  to 1.04. `absvector read` read 1.07 in one round; alone, alternating four times, 30 million reads of three
  elements took 76 to 77 ms on both, `=` on two equal lists of a vector 29 to 30 against 30 to 32 ms, and 50
  million `absvector?` 49.9 ms on both.
- **Sharing:** a list of 40,000 numbers, strings and reals took 3.2 to 3.4 ms to share. A spawn with it there and back
  took 49 to 56 µs shared, against 6.2 to 6.4 ms copied each way.
- **Found on the way:** `tests/source_reference.py` counts calls outside functions in three of the runtime's files,
  which include `value.h`, so a `_Static_assert` there that the type field stays below the bit counted three times; a
  comment holds the rule instead. Two of the new isolate cases waited for ever on an isolate that had failed, the
  suite's documented way of hanging.
- **Checks:** 54 isolate cases, under a collection at every allocation too, an image that keeps shared data shared,
  and ThreadSanitizer on the cases and on eight isolates sharing 2,000 values each while making new symbols, which
  reports nothing.
- **C may still write into a shared byte buffer it is given:** the FFI's `bytes` has no read-only form, and refusing
  shared buffers there would refuse sending a shared response body to a socket; the documentation says C must not.

### A parallel map, and Tree-sitter in isolates (2026-11-13, Apple M3 Max with 16 cores, against `map`)

First part of step 6 of design D. `lib/parallel.shen` is back with one function, `(parallel.map N F Xs)`: at most `N`
isolates, each mapping `F`, a name or `[F | Args]` as the HTTP listener's handlers are, over a run of `Xs`, with a
channel for its reply and a monitor for its end, so that an isolate ending without a reply raises rather than waits.
105 lines with comments, against 0.7's worker scopes, saved images and value codec. The number of isolates is explicit, as
0.7's worker count was: the runtime has no count of cores, and the right number depends on the work.

- **Speed:** `fib 30` eight times took 35 to 47 ms with `map`, 5.6 to 6.4 ms with 8 isolates and 9.5 to 11.3 ms
  with 4. Incrementing 10,000 numbers took 35 µs with `map` and 0.7 to 1 ms in parallel, copying the runs there and
  back and starting the isolates.
- **Tree-sitter:** a language holds its foreign entry's name, and the library called it through `eval-kl`, which an
  isolate refuses; it calls it with `shen-jit.apply` now, so a language loaded in the builder parses in any isolate,
  each parse making its own parser.
- **Left for later in step 6:** Datalog in isolates, which compiles plans and kernels as it runs and keeps state in
  globals and property lists, and with it parallel Datalog and the `source-deps` batches.

### Fixed or adaptive join orders, for Datalog in isolates (2026-11-13, Apple M3 Max, `make bench-datalog`)

An isolate cannot compile, and Datalog chooses join orders as relations grow, compiling a plan for each, so the plans a
run needs depend on its data. Measured before deciding how isolates get theirs: the same build, `*adaptive*` on and
off, two rounds of the main workloads and one of the ordering cases.

- **The main workloads do not care:** closures, same generation, mutual recursion, triangles, the skewed join, the
  kernel's call graph and analysis, and the demand queries are within run-to-run noise both ways, the sparse closure
  74 to 79 ms adaptive and 76 to 88 fixed, with 2 plans fixed against 11 adaptive. Their rules have little to
  reorder.
- **Rules with many atoms do, in their bad written order:**

  | ms | Fixed | Adaptive |
  | --- | --- | --- |
  | Chain, order a / b | 4.8 / 6.8 | 4.9 / 4.9 |
  | Points-to small, order a / b | 277 / 112 | 85 / 112 |
  | Points-to large, order a / b | 5,189 / 506 | 372 / 424 |

  Fixed orders cost up to 14 times as much, as on 2026-11-07, when the order a rule was written in is the bad one;
  adaptive runs compiled 46 and 61 plans for points-to.
- **So:** fixed orders alone would cost isolates up to that on such programs. Any order of a rule's atoms gives the
  same tuples, so an isolate can choose among the plans compiled for it and fall back to one of them, at worst the
  fixed order, when the one it would choose is missing: correct always, adaptive when the builder has met the plans,
  and fixed at worst.

### Datalog in isolates (2026-11-13, Apple M3 Max, against the builder's adaptive runs)

The rest of step 6's design, on the hybrid chosen after measuring fixed against adaptive orders (above). An isolate
cannot compile, so `(datalog.share Name)` prepares a program in the builder and gives it as a shared value, its plans
included, and `(datalog.use Shared)` puts it in an isolate's own property list.

- **Preparing:** a run on no facts with no sizes to go by compiles the plan of every rule and of every variant the
  schedule has; the whole rule's plan with no sizes is compiled for every rule too, with the kernels and closures of the
  indexes the plans look up, and those that loading facts, `holds?`, records, keyed relations, lattices and
  equivalences call, for each arity.
- **Choosing:** an isolate takes the plan the sizes choose if it was compiled, then the same with no sizes to go by, and
  otherwise the whole rule's: `datalog.add` runs variants for whichever relations grew, which no run on no facts plans,
  and the whole rule over all tuples gives what a variant does, with more derivations. A query on columns no prepared
  index has reads every tuple, and a query by demand the builder never asked runs the whole program.
- **Closures made with `eval-kl`:** six places made a closure of a kernel by evaluating a lambda, which an isolate
  cannot. Each now installs a named function once, with its arity, and takes it with `fn`, in the builder as in an
  isolate; plan functions are taken with `fn` too.
- **Points-to, order a,** whose fixed order cost 3.3 and 14 times the adaptive one:

  | ms | Builder, adaptive | Isolate, fixed plans only | Isolate, the builder's plans |
  | --- | --- | --- | --- |
  | Small | 86 | 299 | 85 |
  | Large | 388 | 6,367 | 408; 379 with plans met on the small facts |

  Plans the builder met on the small facts served the large ones.
- **The builder pays nothing measurable:** the Datalog workloads with the library before and after, alternating, two
  rounds, are within noise; `nonlinear, dense` read 3 to 4% slower in both, and alone, four times each, 130 to 133 ms
  against 129 to 138.
- **Found on the way:** an add's variants and the classes of an equivalence, laid out with an index kernel of their
  own, needed what a run on no facts does not make; 60 generated programs, run, added to, removed from and queried
  in isolates against the plain definition, showed both, and pass now, as 300 did once, also with a collection every
  1,000 words.

### Datalog runs in parts, and source-deps batches, over isolates (2026-11-13, Apple M3 Max with 16 cores, against `datalog.run` and batches in turn)

The last of step 6. `(datalog.run-parallel N Name Facts)` takes 0.7's partition, a program whose derived relations
share a first-column key that every rule keeps, with no negation, aggregate, record, equivalence or keyed relation,
and runs it in at most `N` isolates: the builder defines and shares once a copy whose rules hold only for a part's
keys, each isolate runs it on every input fact and its keys' derived facts, and sends back its database.

- **Kept apart, not rebuilt:** 0.7 rebuilt one database in the parent, remapping each worker's interned values and
  building every hash table again, which held its whole-call gain to 1.45 and 1.2 times on the closure and the skewed
  join. Here a part's database is bytes but for its indexes, which hold closures and which it clears, so it crosses as
  a copy of buffers, hash tables included, and the parent keeps the parts: counts add up, membership and queries read
  them all, or the first for an input relation, which each part has whole. `add`, `remove`, `explain` and `stats`
  raise on it, as merging or proving across parts would bring the rebuilding back. About 230 lines, with comments.
- **Whole calls,** facts in memory, best of three after a warm-up, two rounds, in ms:

  | | `datalog.run` | 4 parts | 8 parts | 12 parts |
  | --- | --- | --- | --- | --- |
  | Sparse closure, 1,388,324 paths | 72 to 76 | 28 to 30 | 21 to 22 | 15 to 16 |
  | Dense closure, 88,803 paths | 4.9 to 5.1 | 3.3 to 3.9 | 3.5 to 3.7 | 4.9 to 5.6 |
  | Skewed join, 2,222,705 pairs | 84 to 87 | 35 to 37 | 35 | 25 |

  4.8 and 3.4 times at 12, against 1.45 and 1.2 in 0.7's whole call. The dense closure is too small to gain.
- **source-deps batches:** the graph's adjacency is shared once (0.1 ms for 40,000 nodes), and `parallel.map` runs a
  batch's BFS queries over it; 0.7's byte protocol, worker image and value transport are gone: 245 lines, against
  370. 256 queries over 40,000 nodes and 60,000 edges: 133 ms in turn, 42, 22 and 16 ms in 4, 8 and 12
  isolates.
- **A bug on the way:** the partition's reasons are strings, and a test with `cons?` for one let every program through;
  the tests that expected nonlinear and negated programs to run whole caught it.
- **And one the namespace suite found:** the standard library, which `make stlib` loads, has a `partition` of its own,
  with which `datalog.partition` clashed there; the library shadows it, and `lib/parallel.shen` joins that suite.
- **Checks:** 17 runs in parts against `datalog.run`, with integer, symbol and string keys, constants, derived facts
  given and programs that run whole; the batch's 108 checks against an independent BFS, with 0 to 5, 32 and 64
  isolates giving the same ordered output.

### Large messages taken over, and what was left before pushing (2026-11-13, Apple M3 Max, against the commit before)

- **A received large buffer is taken, not copied.** A fragment gives an object of 256 KB or more a block of exactly
  its size, the same shape as a heap's large object, so the receiver takes the blocks of byte buffers and strings into
  its list of large objects as they are, and copies the rest; room for both is made first, so that nothing collects
  once a block is taken. Before, a big message was copied into the young heap and copied again by each collection,
  and the builder gathering a run in parts collected to make room for each part's database, copying the earlier ones
  again. About 60 lines. Runs in parts, best of three, three rounds alternating: the sparse closure in 12 parts 14.7
  to 14.8 → 11.9 to 12.0 ms, the skewed join in 12 parts 25.6 to 27.6 → 20.1 to 21.0, and in 4 parts 28 to 29 → 26
  to 29 and 35 to 37 → 32 to 33.
- **Ideas weighed with Fable**, which ranked the same first: taking the blocks of an isolate that is ending too, so
  that not even the sender copies, would cut peak memory more than time, as the senders copy in parallel, and needs a
  new operation; left until a measurement asks. Rejected: reference-counted buffers shared by the isolates, as an
  Erlang binary is, which would freeze the sender's buffer at a send, need atomics and help only buffers; keeping the
  parts' databases in their isolates, which makes every query N round trips and ties isolates' lives to
  collections; and shared storage that can be freed, which needs every collector to report what it reaches, and still
  copies once.
- **Rejected: trimming a part's tuples to those it has before sending.** Relations grow by doubling, but the hash
  tables, which cannot be trimmed, are most of what crosses: the builder kept 39.0 → 37.4 MB for the sparse closure
  and 77.9 → 70.4 for the skewed join, at the same times within noise.
- **An isolate that cannot start tells its monitors.** Without memory for its context it set its monitors to none, so
  whatever waited on it waited for ever; it now queues `[down P ended]`, laid out by hand as no heap is there to make
  it in. Checked once with the context's creation made to fail by hand after 50 ms, so that the monitor came first.
- **A kill before an isolate started** raised before its function ran, so what its argument held was never cleaned
  up: the HTTP listener, at a grace of 0, could leave a connection's socket open. Now it raises at the first channel
  operation or `check-kill`, as any kill does, and the special case is gone.
- **Ctrl-C at a REPL running an HTTP server**, which the listener's page said stopped it as a failure does, was not
  tested; tested, it returned to the prompt with the server still listening: an interrupt is raised again until the
  REPL's handler is the innermost, so the supervisor's cleanup cannot finish. The page now says what happens, that
  running the server again goes on, and that a stop then a run closes it, which a CLI case checks.
- **Found by ThreadSanitizer:** a new isolate took the GC-stress setting from the builder's record while the builder
  set it to 0 for a moment, receiving; runs in parts start isolates as the builder receives. Isolates now read the
  builder's settings from the isolates' own record, written as they start.
- **`docs/semantics.md`** still listed the removed workers' shared view; it describes shared values now.

### The isolates branch against main (2026-11-13, Apple M3 Max, against 0.7)

The whole of design D's six steps, timed once against `main` at 0.7, which each step had only been timed against the
commit before it, so that small losses would not add up unseen.

- **Benchmark suite,** two rounds alternating: geometric means 0.99 and 0.98, medians 1.00. No row was more than 3%
  slower in both rounds. Faster in both: `vector create (big)` and `absvector create (big)` 0.80 to 0.81, `match
  string (multiple clauses, matching)` 0.83 to 0.90, `string (long) prepend long` 0.92.
- **Independent workloads,** seven rounds, medians in ms, 0.7 then the branch: the kernel's test suite 179 → 175,
  its extension tests 31 → 30, installing the standard library 56 → 56, the contract examples 14 → 13, startup 4 →
  4, and THORN 237 → 233 (set), 200 → 184 (L), 202 → 186 (schubert) and 242 → 221 (ec). Loading and compiling did not
  get slower for promoting definitions into the program space, and THORN, which mostly runs, is 2 to 8% faster.

### Images under a limit on address space (2026-11-13, CI's Linux jobs and Linux arm64 in Docker)

The branch's first CI run failed one CLI case on every Linux job: `limited-address-space`, which starts the
executable under `ulimit -v 2000000` and expects it to run, crashed. The program space reserves 8 GB, halving until
the reservation fits, and its objects start an eighth of the way in; an image stored every pointer into it as an
offset from its start, so with the 1 GB that fit there, every pointer into the objects, symbols' names among them,
landed past where they were. macOS does not enforce `ulimit -v`, so it never showed there. An image now stores a
pointer into the symbols with bit 62 set and one into the objects with bit 61, each from its own start, and its
version is 5. It starts at 2 GB, 1 GB and 600 MB of address space, and `test-kernel` passes in the container.

### A monitor after an end, GC stress and a leak in CI (2026-11-13, CI's Linux jobs, Linux arm64 in Docker and x86-64)

The branch's second CI run failed in three places, none of them the program space.

- **A monitor made after an isolate ended was told `ended`,** not why it ended, as its record kept no reason.
  Every caller spawns, then monitors, so an isolate that ends in between loses its reason: on arm64 a joined Datalog
  run of a small generated program finished in every isolate before the builder monitored the last, and the
  builder took `ended` for a failure; under GC stress on static arm64, the isolates test of an uncaught error got
  `ended` for "failing with 5", the builder being slow to monitor; `parallel.map` could have reported an error so.
  An isolate's record now keeps why it ended, the symbol or the error's text, until it is used again, and a monitor
  that comes after is told that at once; `ended` is left for one that could not start, or whose record is used
  again. The isolates tests monitor an ended isolate again for each reason, which no timing decides; on Linux
  arm64 in Docker they pass plain and under GC stress, and the parallel Datalog suite passed 30 runs of 30.
- **The CLI's Ctrl-C server case under GC stress** took 40 s to load the HTTP libraries, past its waits of 10 s,
  so its interrupt came before the server ran. It runs without GC stress now, as the other slow cases do.
- **And in the third run, a leak,** which only the static x86-64 job looks for, as macOS's AddressSanitizer does not:
  the KL eval cases start isolates, and destroying the builder's VM freed the program but not the isolates'
  record, their table and channels, 6,640 bytes. They are freed with it now, if no other isolate runs, as none does
  when a program ends; one that ran would still use them. Reproduced and checked with LeakSanitizer on Linux arm64
  in Docker, then CI's whole static x86-64 sequence ran on an Ubuntu 24.04 container on a Ryzen 5 5600X.

### What a review of the branch found (2026-11-13, Apple M3 Max, against the branch before)

A review of the whole branch, by a second model reading it cold, found no flaw in the symbol table, channels,
monitors, kill, global numbering, adoption or the Datalog joins' partition and termination, and these at the edges.

- **Loop checks were per VM, but code is shared.** An isolate's context compiled every loop with an interrupt test
  and without tail-call leaves, even in a script, where nothing sets the flag it tests. Whether loops test is now
  the program's, set once the REPL catches Ctrl-C, when everything is compiled again: under the compile lock and the
  lock under which isolates add to the program space, which the walk reads and which a REPL started beside running
  isolates left unlocked. Code first called in an isolate, in a script, three rounds alternating: a counting loop
  89 to 94 → 75 to 78 ms, a list walk 95 to 103 → 93 to 96.
- **Ctrl-C did not reach a builder waiting on a channel,** as a signal handler cannot wake a condition variable: a
  parallel map or a Datalog run in isolates left the REPL dead. The builder now waits in slices of 50 ms and
  raises "interrupted" between them; a CLI case checks receive, wait-any and a parallel map.
- **Isolates left behind.** `shen-jit.spawn-each` and `shen-jit.stop-each` start a call's isolates and stop them,
  waiting for each to end, if one cannot start or the call's wait raises; the parallel map, runs in parts and joins
  use them. Not for Ctrl-C, though: the interrupt is raised again at every function entry until the REPL's handler
  has it, so no cleanup runs. The REPL's handler kills them instead: each input notes how many isolates had been
  spawned (a counter that numbers them already, for gensyms), and an interrupt kills those numbered after it, which
  a dozen lines of C and four in the port do; earlier inputs' isolates go on. A CLI case defines after an
  interrupted parallel map, which raised while its isolates were left waiting. Running cleanups with the
  interrupt held back would also close what they hold, but needs the interrupt kept apart from the checks that
  raise it; not tried.
- **Smaller holes:** a given endpoint is recorded with its generation, so one of a channel closed since cannot move
  the channel that took its place; the builder's collection writes a constant slot of shared code back only if what
  it holds moved, as an isolate may bind it meanwhile; `--save` beside running isolates writes under the lock under
  which they add to the program space, so the image is whole.
- **Joins judged by what they share.** The count of isolates went by every derivation of the last run, but only
  recursive rounds are shared out: a non-recursive rule of 4 million derivations beside a small nonlinear closure
  chose 8 isolates and four times the time. It now goes by the derivations and new tuples of recursive rounds,
  which `fixpoint` counts: that program runs whole, 66.7 ms against 68.8 for the call that now runs it so.
- **Simpler:** the test-only start of an isolate in the builder's VM went, with `vm->builder`, whose four tests are
  the program's owner, and its 20 checks run in a real isolate; one map from address to copy for the copier and
  promotion; wait-any's scan of endpoints is the helper for its waits; `alloc_large` makes room through
  `vm_large_room`; an isolate's state is whether it ended; the symbol count for `SHEN_JIT_STATS` is computed, as
  isolates made it stale. Left as it is: a shared check of "a function's name, or a list of one and its first
  arguments" for the parallel map and the HTTP listener, which would add to the port's API for a dozen lines each.
- **And ThreadSanitizer,** run on the isolates, parallel map and Datalog suites after these, found two reads of
  how many globals are numbered, by an isolate starting, unlocked against an isolate numbering one: harmless, as the
  start commits again under the isolates' lock, but now atomic. Then 12 runs of the Datalog suite and the others
  reported nothing.
- **Left from the review,** low: allocation failures that raise nothing or tell no monitor, a walk of the symbol
  table on an error path outside its reading protocol, and copying a message in without the map, estimated at 20 to
  35% of large structured messages and not measured.

### The isolate and channel interface (2026-11-13, Apple M3 Max, against the branch before)

The functions were `shen-jit.spawn`, `shen-jit.channel` and so on, named after the runtime rather than what they do.
They are two namespaces of the image now, `isolate` (`spawn`, `self`, `kill`, `monitor`, `check-kill`, `share`,
`spawn-each`, `stop-each`) and `channel` (`new`, `sender`, `give`, `send`, `receive`, `next`, `receive-any`,
`wait-any`, `close`), over the same primitive. Two namespaces, as messages go to channels and not to isolates.

- **Typed.** An isolate is of type `isolate`, endpoints `(receiver A)` and `(sender A)`, and results have datatypes.
  A typed function crosses by its name, which typechecks as the function. The types are Shen source that
  `shen-jit.initialise` evaluates as the image is built, as the tool that compiles the port's Shen source takes
  definitions only; what the datatypes define is left off `shen.*userdefs*`, where the kernel had put it.
- **System functions.** Published exports alone left them qualified inside a library's namespace, `channel.new`
  becoming `http.channel.new`, as `shen-jit.*` needed `(use shen-jit)`. As system functions, as the kernel's are,
  every namespace names them as they are. The plain types and the tags stay ordinary words, kept with `externals`:
  as system symbols, no program could define a function named `receiver`, `sender` or `isolate`.
- **The end of a stream.** A receive gave a marker that `shen-jit.end?` recognised, which a typed receive could not
  give, a `(receiver string)` handing back a symbol. `channel.receive` and `receive-any` now raise "channel closed"
  there, as they did on the next receive, which suits replies, whose count is known; `channel.next` gives `[ok X]`
  or `[closed]` for streams. `channel.wait-any` gives `[ready R]` or `[timeout]` for an endpoint or `()`. The
  primitive is unchanged; the port tests for the marker. A million sends and receives in one isolate took 47.5 to
  50.4 ms before and 47.5 to 50.2 after, five rounds alternating, under a load of 2 to 7.
- **Found by reading the documents against the code:** `lib/socket.shen` said a kill reached an isolate between its
  100 ms poll slices, but only `lib/io-socket.shen`'s waits checked; an isolate killed while waiting in
  `socket.accept` never ended. Its waits call `isolate.check-kill` now, and a case kills one there. The rest were
  documents: the HTTP listener said Ctrl-C left its connections served, where the REPL kills them, and two
  libraries said their cleanup ran on Ctrl-C, where the REPL's kill does it.
- **Rejected:** `lib/isolate.shen`, keeping the image's names to the kernel's and `shen-jit.*`: every program that
  spawns, and four libraries, would load it, and the REPL's Ctrl-C and monitors are the runtime's anyway. One
  `receive` giving `[ok X]` or `[closed]` always: a pair for every message, and every reply taken apart.

### The review's leftovers (2026-11-13, Apple M3 Max, against the interface above)

What the review of the branch had left as low, and what reading the documents against the code found after it.

- **Copying in by forwarding.** A message was copied into the receiver's heap through a table from fragment
  addresses to copies, for sharing and cycles. The fragment is the receiver's and is freed next, so its objects
  are forwarded now, as a collection forwards; a large buffer the heap took over is recognised by its block, marked
  taken. Receiving 200,000 lists of a number and a string took 17.4 to 18.7 ms and now 5.0 to 5.7, best of 10, three
  rounds alternating; 100,000 tuples the same; `parallel.map` over 8 isolates each giving 40,000 rows, whole call,
  65 to 68 ms and now 46 to 50. The review had guessed 20 to 35%. It also takes away the table's own failure.
- **Out of memory.** A spawn, `channel.new`, `channel.sender`, `channel.give` and `isolate.self` could give the
  unraised failure of a constructor; they raise "out of memory" now, and `channel.new` frees its channel then. An
  isolate whose down message cannot be made tells its monitors `[down I ended]`, laid out by hand, and if even that
  cannot be made, closes them, where they waited for ever. A global gets no number unless its slot is committed in
  every isolate, where a failed commit faulted later. The first spawn says "out of memory" for that, not that
  isolates start in the builder.
- **Smaller:** `cell_symbol`, for "undefined function" errors and backtraces in isolates, reads the shared symbol
  table as `table_find` does; an isolate that ends the program with `SHEN_JIT_STATS` no longer counts the builder's
  heap, which a census would collect while the builder may run; the builder's `vm_destroy` leaves the program to the
  system while isolates run it, as it left their records; and generations start from a seed per run, so an endpoint
  saved in an image matched the next run's first channel, and now raises "channel closed". A case each for the last
  two.
- **Not done:** a cheaper check of ended connections in the HTTP supervisor, which the review gave as mattering only
  near 1,024 connections at once, the exceptional case.

### One owner for the `sqlite-http` example's database (2026-11-13, Apple M3 Max, against the leftovers above)

- **One owning isolate.** Each request opened a connection of its own, in its connection's isolate, and concurrent
  writers waited in SQLite's busy handler, which sleeps a millisecond or more for a write of tens of microseconds
  (above, "A write-ahead log"). The database now belongs to one isolate, which holds it open while the server runs and
  does each request's work in turn: a handler sends it `[Job Reply]` and waits for `[ok Result]` or `[error Message]`.
  A path alone still works, each job opening the database, as the in-builder tests use it; an export keeps a
  connection of its own, which the write-ahead log lets it hold while the owning isolate writes. 64 `POST /counters/x`
  from 8 Python clients, the same binary, two rounds alternating with the version before: one at a time 15 to 26 ms
  before and 11 to 17 after; 8 at once, ten runs, 9 to 31 ms with a median of 13 to 15 before, and 6 to 7 with a
  median of 6 after.
- **A request waits on the owning isolate's end too,** through a monitor of it, so that one queued to an owner that
  then ended raises rather than waits for ever; 64 writes from 8 clients took a median of 6 ms with the monitor and
  without. The owner drops only "channel closed" from a reply's send, so a kill still ends it.
- **Starting and stopping it.** `counter-app.open` and `counter-app.start` keep what they make, the stream, the owning
  isolate, its monitor and the server, in a vector made first, by stores, which do not allocate, under one cleanup
  that covers making the result too: before the owning isolate starts it closes the channel; after, it closes the
  stream, which ends that isolate, and waits for its end once it is monitored; a server made is stopped and run, which
  closes its listener before allocating anything, and the owning isolate is ended however that ends. Cases: a start
  that cannot listen ends the owning isolate, and the cleanup given a live one and a server that never ran ends it and
  gives back the port.

### What reviews of the isolates found (2026-11-13 and 14, Apple M3 Max, each against the commit before)

After the review of the branch and its leftovers, above, twelve more rounds: mostly another model, which traced each
finding through the code, and a Fable review cut short, which reproduced two. Each finding was checked against the
code and fixed, with a case that fails before where one could be made; none found a speed-up worth its code. By topic,
with what was tried and rejected:

- **Handles as an isolate ends.** What an isolate registers with `shen-jit.at-end` runs once as it ends; then what it
  registers with `shen-jit.at-guards-dead`, the handle library's sweep, runs in rounds: a collection finds dead the
  guarded pointers nothing reaches, and a release that uses another handle keeps it alive until it has run, so only
  what dies is released, in that order, with the globals a release may read still there. The argument slots of calls
  to C and the last error caught are cleared before each collection, the rounds go on while one finds a guard dead,
  and what a release's own collection finds stays queued for the next round. What the globals still hold is left to
  the system, as a program's is when it ends. Before it, all counted dead at once, oldest first, ran a release after
  the one it used (`[inner outer]`); the hooks ran only inside the rounds, so never for an isolate with no guards; and
  dropping the isolate's globals, so that the collector would order what they held, did too little and too much: the
  argument slots of its last call to C kept a handle reached, which the forced last step then released out of order,
  and releases run after the globals went lost what they read, as `mmap.close` lost `*os*` and never unmapped.
  Rejected: ordering what is left by tracing which handles each release reaches, apart from the isolate's other roots,
  a reachability pass of 60 to 100 lines for an isolate that ends holding handles in globals. Cases, each `[outer]` or
  out of order before and `[outer inner]` after: a release that uses the inner handle, passes it to C, catches an
  error naming it, or lets go of it and collects; and a hook with no guards runs, and handles a global holds are left.
- **Monitors.** One is closed once told, so a second receive raises "channel closed": `isolate.stop-each` waited for
  ever on one already read, which the cut-short review reproduced. One made while its isolate ends waits for the end,
  and all are told in one hold of the isolates' lock, so a first one is never read while the isolate still counts as
  running. One that cannot be listed raises "out of memory" rather than being told at once; one whose endpoint cannot
  be made frees its channel; and closed ones leave their isolate's list, where the `sqlite-http` owner, watched once
  by each request, kept one per request for its life.
- **Races in the runtime.** `isolate.share` fills its room in the program space under the lock a save and the REPL's
  walk hold; `h_compile` reads the native entry it returns under the compile lock, which the REPL's recompiling could
  clear; a spawn reads the child's generation under the isolates' lock, as a child that ended at once could have its
  record reused; the start and end functions, and the C API's names, are looked up once at the first spawn, as a
  lookup could miss while another isolate grew the symbol table. A shared exception, whose message slot kept the text
  `error-to-string` made, a pointer from the program space into a heap, is formatted each time. Isolates calling
  `shen-jit.exit` at once each ran the end-of-program reports, so `SHEN_JIT_STATS` printed twice or not at all in 19
  of 200 runs of eight; the first exit takes a lock it keeps until the process ends, and 200 printed once, which a
  case runs 50 times. The profiler's report sorted the names of compiled code while an isolate compiling added to
  them, and read samples a handler still running after the timer stopped could write: the names have a lock of their
  own, as the report has no VM to take the compile lock with, and samples take their slots and store into them
  atomically, the report sorting a copy of those stored; no crash was seen in 40 runs before or after. The curl
  adapter's initialized flag, which two isolates' first calls could read and write at once, is atomic.
- **Starting, and failures to allocate.** An isolate whose slots could not catch up with globals numbered meanwhile
  ran on without them; it ends as one that could not start, as does one whose context cannot be made, its context
  going before it is told ended, and both free the channels given to them. A spawn made the handle it returns after
  the child ran, so a failure there left a child no one could stop; the handle is made first. Growing a root array or
  a shared symbol table keeps the moved list of retired tables at once; promotion and interning give back the program
  space, and the symbol slot, they took before failing, which a save and the REPL's walk read as pairs, and an image
  would bring back as a second symbol; a message's large blocks and small objects are checked against
  `SHEN_JIT_MAX_HEAP` together. Destroying the builder while isolates ran left its record pointing at the freed
  context, which the next global's commit wrote to; the record lets go of it.
- **Writes into shared storage.** `shen_vector_set` stored into a shared vector, which no collection scans, and a
  dictionary checked only its own wrapper, so an unshared copy of a shared one's wrapper, made with `absvector`, could
  change its buckets; both refuse now, on paths that already test their argument, and stores from compiled code are
  unchanged.
- **What a call starts, kept where its cleanup finds it.** `isolate.spawn-each` kept what it had started in its
  arguments, and `parallel.map` and Datalog's parts and joins built on its result before their cleanup took hold, so a
  failure to allocate in between lost isolates that would wait on each other for ever, and keep the program fixed.
  Each keeps what it started in a vector made before the first spawn, by stores, under one cleanup that covers making
  the result. Spawns that failed left the channels made for replies, and for joins the grid, until the builder ended;
  they are closed. A join isolate that replied and ended before its monitor was made, its record then taken by another
  spawn, is told `ended`, which the joins took for a failure though its reply was in; the monitor's isolate is matched
  with the replies, and one that replied did its part. Tried: a test that lands an allocation failure in a gap, by
  filling the heap under `SHEN_JIT_MAX_HEAP` and freeing a pair at a time, which failed four times, none after a
  spawn, as the reserve kept for the error and the collection after it move the failure further than a pair; a hook to
  fail the Nth allocation would do it, and is not worth its code for this.
- **The HTTP listener.** A connection's stop channel was made before its socket was guarded, and neither closed on
  every failure, and a running connection could go unlisted; a failure before the spawn closes both, and after it
  kills the connection, and a monitor whose listing fails is closed. A connection's isolate set up its handler's state
  before its socket became an endpoint, so a failure there left the peer open; it does so inside the endpoint now,
  which closes the socket however it ends; another closer around `io.socket` would close the socket twice when making
  the endpoint fails, as `io.socket` closes it then, and the number could by then be another isolate's. `http.run` of
  a server stopped before it ran closes the listener and finishes before allocating anything, which a case checks by
  the events channel it no longer makes.
- **Ctrl-C and kills that waited.** Isolates take turns reading standard input under a mutex, which the one whose turn
  it is held while it waited for input, so the builder, waiting on the mutex, saw no Ctrl-C until input came. One that
  cannot have the mutex tries it every 10 ms, raising "interrupted", or "killed" in an isolate, between tries, and the
  one waiting for input waits in slices of 100 ms while isolates exist, so a kill reaches it; output is flushed before
  either wait. Keeping the mutex only around the buffer would need a second state, whose reader fills it, and a way to
  wait on it. `socket.connect`'s wait for a pending connection checks for a kill each slice, and a kill at one address
  is passed on rather than taken for that address failing. Cases: the REPL interrupted while waiting for its turn, a
  kill reaching a reader without input, one reaching a pending connection, for which a listening socket stands in, and
  one at the first of two addresses.
- **Printing in isolates.** `shen.tuple`, `shen.pvar` and `shen.dictionary` had lambda forms but no arity, so an
  isolate, whose `fn` makes forms from templates, could not print a tuple, a Prolog variable or a dictionary; their
  arities are recorded.
- **Left as they are.** On Windows a kill reaches an isolate waiting for standard input only once input comes, as the
  read waits in `ReadFile`; ending it needs `CancelSynchronousIo` from the killing thread, with a retry around the
  read and a race at its start to close, about 30 to 60 lines testable only on Windows, and the guide and the design
  say so instead. In an isolate, `read-from-string` fails with "shen.*source-form-handlers* has no value" rather than
  saying it is the builder's; that reader expands, which only the builder does. Freeing a channel whose receive
  endpoint is dropped would need each heap to track its endpoints weakly, as guards are, and to free a channel once
  none survives in its receiver's heap; but a channel can have two endpoints there, the receive endpoint and one
  marked by `channel.give`, and must stay until a spawn takes the marked one, after which the child's copy must be
  tracked: tracking in the collector, the copier and the channel table, for a leak that closing the endpoint, or the
  receiver ending, avoids. It stays a documented limit.

### Less code for isolates (2026-11-14, Apple M3 Max, against the commit before)

Two reviews read the branch for size, not bugs, and found it proportionate to going from a global lock to parallel
isolates, with about 250 lines to spare; what went is below, and the suites pass as before.

- **Down messages, one way.** They were made in the ending isolate's heap and copied out, between two holds of the
  lock, with an `ending` flag for monitors made in between, and laid out by hand only for an isolate that could not
  start. They are all laid out by hand now, from the record that keeps why it ended, as a symbol or text, in one hold
  of the lock that tells the monitors, frees the channels and marks it ended; an isolate that could not start ends the
  same way, and so does a monitor of one that has ended. Monitoring what is not an isolate raises, where it gave
  `[down X ended]`.
- **Smaller pieces.** One `grow_array` for the doubling arrays, nine of them; a message's blocks keep their use alone,
  as one larger than a block is alone in it, so a large string or byte buffer is found without a search; one scan of
  endpoints serves receive, receive-any and wait-any; one `stopped` for a kill or an interrupt; promotion derives its
  slot ranges from the code it copied, keeps one undo array, and ends through one function, which gives the foreign
  path the undo it lacked; loading an image no longer rebuilds the list of free global numbers, which cells never had
  either, at the cost of numbers dead at the save staying unused. With the down messages, the runtime is 152 lines
  shorter, `isolate.c` 1,614 lines to 1,496.
- **`isolate.spawn-each` takes the function to run over what it started**, inside its own cleanup, so that the vector
  `parallel.map`, Datalog's parts and joins and the SQLite example kept for their cleanups goes, and no caller has a
  gap between the spawns and its cleanup. `http.wait`, which since `http.run` supervises only gave `[pending]` before
  it or the result it returned, is removed, and the listener's two 19-field server constructors became one.
- **Grammar loops compile at their first call, or when `grammar.finish` is called.** A load ran hooks after each form,
  through overrides of `shen.load-help`, `shen.eval-and-print` and `shen.work-through`, so that loops compiled as soon
  as their guards' functions existed, for isolates, which cannot compile. They compile at their first call in the
  builder now, and `(grammar.finish)` compiles what is still pending and prepares the reads that code names: a program
  that parses in isolates calls it before it spawns them, and `http.listen` does. The three overrides,
  `shen-jit.after-form` and `shen-jit.loading?` go. Loading the HTTP stack with JSON and grammars took 124 to 135 ms,
  against 138 to 147 for the build of the sixth review's commit, alternating, six runs each. Tried first: a hook the
  builder ran before each spawn, `shen-jit.before-spawn`. A saved image then carried its loops uncompiled, to compile
  at each start, and the listener's image test, which loads one under GC stress, compiled them with a collection at
  every allocation, taking 22 minutes instead of 50 seconds. Running the hook before a save as well would have needed
  calls in `--save` and in `shen-jit.save-executable`, the first primitive to call Shen code; the explicit call needs
  neither, and leaves it to the program. With `spawn-each` and `http.wait`, the port, the libraries and the example
  are 102 lines shorter.
- **Rejected:** always waking a channel's receiver, dropping `receiver_waiting` (15 lines, but an isolate blocked in a
  send would wake for every message to any of its channels); receive-any in the port over wait-any and receive (one
  more lock round trip a message); running Datalog's parts through `parallel.map` (a library dependency); dropping
  parts mode (about 170 lines, but measured 3.4 and 4.8 times faster on the skewed join and the sparse closure); and
  dropping the check that a definition can be promoted before any of it is (about 50 lines, leaving published symbols
  and partial copies behind a refused one).

### A balanced parallel map (2026-11-14, Apple M3 Max, against the map with one run for each isolate)

`parallel.map` gave each isolate one run of `Xs`, so the map waited for the slowest run, however idle the others.
It now cuts `Xs` into up to four runs for each isolate and sends an isolate the next as it replies, on a channel of
its own that the spawn gives it; replies come back on one channel, with the monitors behind it, as before. Once a
run fails no further run starts, and an isolate whose run failed ends; the first error in the order of `Xs` is still
the one raised, as every run before a failed one was sent before it. 86 lines of code became 134, without comments
and blank lines.

- **Checked:** with 2 isolates, 16 elements and the first taking 100 ms, the isolate with the slow element ran 2,
  its own run, where one run each gave it 8; the map took 0.101 s. A case in `tests/parallel.shen` checks it.
- **A kill caught as `F` runs:** the first version went back to wait for a run after replying with the error, so an
  interrupted map, which kills its isolates, left them waiting and the REPL could not define again; `tests/cli.sh`
  caught it. Ending an isolate after a failed run fixed it.
- **Timed** (the best of 5 in a process, three processes for each library in alternation): 64 elements, each
  counting down from 100,000 times its value, took 33.9 ms with 4 isolates for rising values where one run each
  took 47.9, 30.2 against 48.0 for falling ones, and 17.7 against 26.4 with 8 isolates; a plain `map` over the
  rising values took 105 to 113 ms. 64 equal elements took 45.9 against 45.1, within the noise. Incrementing
  1,000,000 numbers took 29.5 against 35.4 with 4 isolates and 29.4 against 30.3 with 8, probably because copying
  smaller runs overlaps the isolates' work.

### Typed isolates and channels (2026-11-18, Apple M3 Max, against the port before)

- **Endpoints and reasons widened where expected.** The port's three widening rules, a receiver or a sender to a
  `channel.endpoint` and a string to an `isolate.reason`, conclude in input mode, so they apply only where the
  caller expects that type, as the libraries' outcome rules do ("Outcome rules that widen only where expected",
  under the lowerer's "Declaration lookup and proof search"). A mixed list `[R S]` takes its element type from its
  context, and `channel.close` still takes either endpoint. 300 fresh typed identity
  functions after `grammar` took 59,400 inferences against 211,500, and the grammar client 18,299 against 48,722,
  each counted from just before the typed source.
- **Workers by name.** The spawn declarations gave the worker an arrow type, which accepted procedures the runtime
  refuses and refused bare worker names; loading the typed isolate clients with checking on showed it.
  `isolate.spawn` and `isolate.spawn-each` take an `(isolate.worker A)`, a name whose unary function's signature is
  checked against the payload, and the rule leaves its conclusion open, so that a `let` can bind the worker before
  the payload's type is known. It costs one inference more for each fresh definition, measured on 300 after `http`
  or `grammar`, and the grammar client took 18,360 against 18,299. Fixtures refuse wrong payloads, closures,
  function values and binary workers, and pass names through namespaces and local bindings.

### Scopes over isolates (2026-11-21, Apple M3 Max, load about 3, against `spawn-each`)

- **Why:** a bare spawn's isolate can outlive the call and the isolate that spawned it, and `spawn-each` stops its
  isolates only when something raises: if `G` returns, they go on. `parallel.map` and the Datalog runs waited for
  theirs by hand; other code had nothing to keep a call's isolates within it.
- **Built:** `isolate.scope` and `isolate.spawn-in`, about 80 lines of the port's KLambda and nothing in the runtime.
  The scope waits for its isolates once its function returns, kills the rest at the first failure, and on an error
  kills, waits and raises the same. An isolate's end unwinds through its scopes, however it ends, so isolates
  spawned only in scopes never outlive the isolate that spawned them, with no parent recorded anywhere. A server's
  long-lived scope reads ended monitors when its entries double, keeping 100 sequential spawns under 32 entries. 2000
  rounds of four isolates that return at once: 0.357 to 0.379 s through scopes, 0.370 to 0.389 s through `spawn-each`
  with each monitor read, three rounds alternating, so the scope costs nothing next to a spawn.
- **The `sqlite-http` example** lost its `Cell`, `kept` and `undo-start`: its owner is spawned in the caller's
  scope, which ends it if the start fails, so only stopping a server already made is left to do by hand.
- **Rejected: kills at any call, through the check Ctrl-C uses.** Clearing an isolate's `check_limit` would raise
  "killed" at its next frame entry with no change to emitted code, so no cost on hot paths, and loops that only
  tail-call would still run on. But a kill could then fall between a library's opening a socket, file or child
  process and its handler for it, which `lib/` was written not to expect: kills land at channel operations and
  `isolate.check-kill` only, as `lib/socket.shen` relies on. Making that safe needs a mask around acquiring, which
  is more machinery than a faster stop after a failure is worth. Loop checks were rejected earlier ("`kill` at
  channel operations only", above).
- **Rejected: a second kill doing nothing,** to keep it from cutting a scope's wait short. An isolate that caught
  the first kill could then never be stopped. The scope's wait catches a kill instead, tries the read again, and
  raises "killed" once all have ended; a test kills twice while an inner scope waits for a counting isolate, and
  fails when the wait gives up on the kill as `stop-each` does.
- **Left alone:** `parallel.map` and the Datalog runs read their own monitors, to tell an isolate that ended without
  replying, so a scope would add a second monitor to each isolate and remove no code. `spawn-each` keeps not waiting
  when `G` returns, as code may hand its isolates out. Raising a failure in the scope's owner while its function
  still runs would need the runtime to raise into the builder, which a kill does not reach; the owners here already
  wait on monitors, so they see a failure as it happens. A parent recorded in the runtime would only police bare
  spawns.

### Small messages without a block (2026-11-22, Apple M3 Max, load 2.5 to 4.3, against main)

From an outside agent's branch, reviewed and measured that day. Every fragment, the copy of a message between
isolates, allocated a block of 4,096 words, 32 KB, even for a list of two numbers. A fragment now has 32 words of its
own, used before any block, and an address map 16 entries before it allocates; copying a fragment in lays a list's
spine out contiguously, in a loop rather than a recursion per pair. 1,000,000 sends of `[N N]` from an isolate to the
builder through a channel of 64, best of 3: 0.674 to 0.211 s.

- **Rejected: waking one sender per dequeue,** in place of all. It passed over a sender marked killed, and an isolate
  stays marked once killed: one that catches "killed" and sends again, as handlers may, waited for good on a full
  channel. A sender that took a slot without being woken also stays listed, so the one signal could go to it while
  another waits. Waking all costs a spurious wakeup at worst, and the time above is the same either way.
- **Rejected: reading `kill_pending` without the lock,** with atomic stores, in `sj_isolate_killed`, which input waits
  call every 100 ms.

### x86-64 and Linux (2026-11-03)

Every suite ran in Docker (arm64 with gcc 15, x86-64 through Rosetta with gcc 14, from the release tarball), then natively on
the Ryzen VM, in 214 s. macOS had hidden everything below. Timing is in the JIT and benchmark sections.

- **Found in Docker:**
  - glibc hides `clock_gettime` under `-std=c11`; x86-64 needs `-lm` for `floor`, which arm64 inlines.
  - Two test programs read a value as an argument before another argument's allocation moved it, an order gcc on x86-64
    evaluates in and clang does not. The runtime itself had no such order.
  - `jit_destroy` left the call-site table and perf map allocated, which Linux's AddressSanitizer reports.
- **Found only on the real machine:**
  - The JIT could not start. glibc also hides `MAP_ANON` under `-std=c11`, so SLJIT mapped `/dev/zero` for its code, which
    fails where `/dev` is mounted noexec, as on Ubuntu. Docker's `/dev` is not, so every container had passed. SLJIT is
    now compiled with `_DEFAULT_SOURCE`.
  - The profiler's `dladdr` needs `-ldl` before glibc 2.34.
  - The kernel checks used `tee /dev/stderr`, which on Linux reopens a redirected log and truncates it.
  - `check-generated` depended on a glob's order, which follows the locale where `/bin/sh` is bash, and reported drift
    in unchanged files. It now uses C order.

### Native Windows (2026-11-04)

- **Toolchain:** gcc in MSYS2's UCRT64, which keeps one Makefile and the GNU tools, linked statically to need nothing installed.
- **Rejected: MSVC.** The JIT's code does not depend on the C compiler, so users would see nothing, at the cost of a second
  build system, replacements for GCC builtins and a second compiler to test. Worth reconsidering only to embed Shen/JIT in
  a Visual Studio project.
- **Rejected: WSL as the answer for users.** It means enabling a Windows feature and installing a distribution.
- **No JIT change was needed:** the Win64 convention worked at the first run, and its eight saved registers give loops four
  registers against Linux's two. Threads stay on pthreads through winpthreads.
- **A failed save lost the executable** (2026-11-10). As `rename` does not replace a file there, `save-executable`
  removed the old one before writing the new one, so a write that failed, on a full disk say, left neither. The new
  file is now written whole and then moved over the old one with `MoveFileExA`. Untested: it needs Windows and a
  full disk.
- **A pipe read only at the end stops a child there** (2026-11-10, Windows 10, MSYS2 UCRT64, Ryzen 5 5600X). The
  curl fixture's back-pressure check started its client with `stdout=PIPE` and read it only after the sink was
  reached. A Windows pipe holds 4 KB, and a child printing more without a reader blocks: loading ffi, buffer, io
  and curl printed 5,531 bytes before the libraries became namespaces and structs and 8,425 after, and only the
  second stopped before its first request, so `make test-curl` failed on Windows from that push on. Linux and macOS
  pipes hold 64 KB. The fixture now gives that child files. A test that waits on a child must read its pipes as it
  goes, or not use them.
- **What it found:**
  - `select` works only on sockets, so the read of stdin waits by itself, without the lock.
  - Ctrl-C runs on a thread of its own and ends the main thread's read with `CancelSynchronousIo`, only during a read:
    cancelling a write would lose what was being written.
  - `clock()` and `gettimeofday` tick once a millisecond, too coarse for rows of a few ms. `get-time` uses
    `QueryPerformanceCounter` and `GetSystemTimePreciseAsFileTime`, 0.1 us between two reads. `get-time run` is elapsed
    time there, as `clock()` is: the processor-time counter ticks only every 15.6 ms.
  - `*os*` said "Unix" there until 2026-11-05.
- **Tests:** every suite passes on Windows 10 from the tarball, GC stress included, but MSYS2's `kill` ends a native program, so CLI
  tests that send a signal do not run. A driver through a real console (2026-11-05) saw Ctrl-C end `accept` and `recv` in 92 ms. It became `tests/ctrlc_windows.py`, 8 checks in 3.3 s on the Windows 10 machine, which CI runs too.
- **Timing:** Windows 10 Pro with gcc 16 on a Ryzen 5 5600X, against the Linux VM it hosts: all rows 0.961 open and 0.939 sealed,
  applications 1.10; the kernel test suite 309 ms against 277, startup 7 against 2.
- **Its slower rows are a fixed cost per process.** Long application rows read 0.86 to 1.00; short ones at 1.2 to 1.7 lose 6 to
  10 ms each. Allocating 39 MB per pass takes 10.2, 7.2, then 2.4 ms there and 4.3, 3.8, then 2.4 on Linux: first writes to the
  semispaces, 16,000 small page faults where Linux has huge pages. A process that does nothing takes 2.3 ms against 0.26.
- **Rejected for that cost:** a smaller starting semispace on Windows, which trades one payment for more collections; large
  pages, which need a privilege a user must be granted.

### Release builds, static linking, CI and the standard library

- **Generated files ship only in tarballs (2026-11-03).** The repository stays free of 1.6 MB that changes with every lowerer
  edit. `make dist` writes a 0.95 MB tarball that builds with a C compiler and `make`; `SHEN_SCHEME=false` shows nothing runs
  Shen/Scheme. A manifest of the 51 generated files' hashes makes any other difference drift.
- **SLJIT without its debug checks (2026-11-02):** runtime 307 to 225 KB, executable 1,030 to 948 KB, JIT compilation about 13%
  faster (9,000 lambda forms, 34 to 30 ms). A first try compiled only `sljitLir.c` without them, so `jit.c` read the code size
  at the wrong offset, as the compiler struct changes with those options. The profiler's test caught it.
- **`make release` (2026-11-03)** strips the runtime before appending the image, which `strip` would drop: 0.96 MB against 1.0
  on macOS and 2.07 on Linux, where gcc's debug information takes 1.1 MB. The code is the same.
- **Static Linux, then both kinds (2026-11-04, 2026-11-05).** Linux release jobs were static at first. Static glibc `dlopen` works
  but loads a second libc (`/proc/self/maps` shows it), and a library calling into a static executable gets `undefined symbol`.
  So a static build refuses to load libraries, and says so. Release jobs became dynamic, built on an old glibc to run on newer
  ones, with static ones beside them until they cost more than they give.
- **Curl checks on static Linux (2026-11-08).** Both static CI jobs passed the 29 pure checks, then failed the library probe:
  the shell searched for "a static build", while the runtime says "this static build". The probe now catches only the
  static-build error in Shen and prints an explicit marker; other loading errors still fail. On Linux arm64 with gcc 10
  in Docker on an M3 Max, the old harness fails and the new one skips native checks after all 29 pure checks pass, with
  adapter compilation disabled and neither Python nor pkg-config installed. The 191 dynamic curl checks and fast tier pass
  on macOS arm64; an intentionally missing native symbol still fails the probe.
- **CI (2026-11-04).** One job makes the tarball, the only one to run Shen/Scheme, and each platform builds it with a C compiler
  alone and runs every suite and GC stress. CI runners are not used for timing.
- **CI was rehearsed** with actionlint, in containers and on the Mac, before any run on GitHub. That found the
  `save-executable` bug below, and stray `\r` in five extensions' strings in the KLambda in use, unlike the 43.2 release and a
  fresh build of its tag.
- **Found later (2026-11-05):** release archives left out `lib/` and `include/`, so a binary could not have loaded `lib/ffi.shen`.
- **A flaky test, not a lost Ctrl-C (2026-11-05).** `thread-survives-interrupt` failed under GC stress on two runners of one CI run, with one `interrupted` in `spin` and another in the expression after it, which could have been the runtime delivering one signal twice. It
  was not: on Linux arm64 in a container of 1 to 3 CPUs, with up to 32 copies at once, all 287 rounds that sent more than one signal failed, and 472 of the 481 that sent one passed. The test's loop sent a second signal when the first had not shown in the output yet, and it reached the next expression. The
  failures with one signal whose output was kept had it land early, once, as the wait for the REPL ran out under that load. The next expression now waits in a FIFO until the interrupt has been seen.
- **Release notes come from the changelog, and releases start as drafts (2026-11-05).** `v0.1` went out at once, with GitHub's generated
  notes, which with one commit are only a link to the tag. A release is now a draft that someone makes public by hand, and carries its
  section of `CHANGELOG.md`, as Shen/Scheme's and the kernel's do. A tag with an empty section makes no release: those two fall back to
  a line pointing at the file.
- **A release job that checks `main`: rejected (2026-11-05).** One version failed at once if `main`'s run on the commit had not passed yet, which `v0.2` met when `main` and the tag were pushed together, and another waited for that run. Neither is needed: a tag only makes a draft, and whoever
  makes it public can see `main`'s run.
- **Tag runs leave out the heavy suites (2026-11-05).** In a run on `main`, GC stress took 176 to 312 s per job, the sanitizers 43 to
  59 s and the mutated code objects 69 s, and a tag repeated them on the same commit. A tag's run now builds and runs the fast suites,
  10 to 19 s, on what it publishes. `v0.2`'s tag took 2.2 minutes against about 8.
- **bullseye moved to Debian's archive (2026-11-05).** The first run on GitHub failed both dynamic Linux jobs at `apt-get install`:
  `deb.debian.org` still lists bullseye's security updates but answers 404 for their files, which `archive.debian.org` has. The jobs
  use the archive rather than a newer Debian, to keep the executables needing only glibc 2.17, on both architectures.
- **Two faults behind that, found by replaying the job in Docker (2026-11-05).** Without perl there is no `shasum`, so the build id
  compiled in empty and the check that an image matches its build compared nothing: it now uses `sha256sum` where there is one. And
  the test of `[]` looked up `cos`, but Debian's gcc drops an unused `libm`, and the runtime uses nothing from it on either
  architecture: it looks up `strlen` now. The pinned images of `make test-linux` hid both, having perl and keeping `libm`.
- **The guide became Markdown (2026-11-05).** A hand-written page beside a 550-line README said most things twice, each with details
  the other lacked. `docs/guide.md` now holds them, pandoc renders it, and the README only points to it. It is read as GitHub's
  Markdown, so that it reads the same in the repository and its anchors match. The tarball carries the page, so that every release
  archive has it without each platform needing pandoc.
- **pandoc from its own release (2026-11-19).** Publishing the guide took 35 to 598 s a run, of which `make guide` took
  2: the rest was installing Ubuntu's pandoc, `apt-get update` 20 to 33 s and the 26.9 MB package 11 s at best and
  8 min 47 s at 51 kB/s at worst, from Ubuntu's mirror. The tarball job did the same on every push. Both now fetch
  pandoc's own Linux release from GitHub, pinned with its hash in `tools/ci-deps.sh`, and pass it as `PANDOC`:
  in Ubuntu 24.04 containers on an M3 Max, fetching took 2.8 s and rendering 1.5 s on arm64, 3.0 s and 6.8 s on
  x86-64 under emulation. CI renders with 3.12.1, as here, where Ubuntu's was 3.1.3.
- **The standard library is left out of the default image (2026-11-01), optional since 2026-11-03.** The names it exports become
  system functions, so a program on it cannot define its own `take`. It also defines `min` twice, so it cannot be loaded sealed.
- **`make stlib`** loads the kernel's precompiled `stlib.kl` and saves a binary: a 1.7 MB image, starting in 3.4 ms against 2.8.
- **Found in its tests:** the first "typed code" test checked nothing. `load` decides whether to type check when it starts, so
  `(tc +)` inside a file does not apply to the rest of it.

### Differential testing of the primitives (2026-11-06, Apple M3 Max)

Nobody had tried it, and an outside report had just found bugs past 1,062 eval cases. `tests/differential.shen` runs 81
primitives over 114 values, with up to 18 ways to compile a call: constants, captures, a function value, a loop, handlers, as a
branch's test, after a type test. `SHEN_JIT_SLOW_PRIMS` sends every primitive to `sj_primitive`, a few lines in the JIT,
and the results must match; under it the 1,062 eval cases, the 154 of the kernel and the 157 contract examples pass.
Then properties: `=` an equivalence that `hash` respects, the comparisons agreeing, and so on. 20.6 million checks, about a minute. `copy-bytes` has its own arguments, as five positions of every value would be too many, and copies within and between buffers are checked byte by byte against a model; a forward loop in place of `memmove` and an unchecked source range, both planted, failed.

- **Found, in the first full run:** `absvector` at the heap limit gave handlers `[]`, as the C case returned without
  raising, which `cons` also did there. A length from 2^56 lost its top bits in the header, a crash, in `absvector` and
  `filled-vector`. `pvar` and `pvar-offset` count as allowed under a handler that is never pushed, and their errors went past it.
  All three in paths the eval cases never took. Compiled code and C otherwise agreed on every check, on arm64 and
  on x86-64 under Rosetta, whose results differ only in NaN's sign, and under `SHEN_JIT_GC_STRESS=1000`.
- **Does it notice?** Planted: inline `<=` as `<`, `hd` without its jump to a quiet handler, and the 2^53 bug in `=`
  (compared as doubles). All three failed, the last as "`=` is not transitive" and a differing hash, with nobody having
  chosen those values.
- **Against Shen/Scheme 0.54** (`make differential-scheme`, a report, as either may be wrong). The comparisons, `pos`, `<-address`,
  `address->`, `cn` and the type tests match. Left: bignums against `integer overflow`, how numbers and opaque values print, `hash`.
  Also `(/ 1 r)` with a real zero, an infinity there and an error here, which the semantics wrongly gave as the same,
  now a contract deviation; `(* 0 r)` is an exact 0 there, as in Chez, even for an infinity or NaN, and a real here; and `(+ 0 -0.0)` is
  -0.0 there. Its reader makes `1e200` an exact integer, so a value meant to be NaN or an infinity must be built from a real, or the differences are in the test: `(= 0 nan)` looked true there at first for that reason.
- **Left as it is: integer division past 2^53.** Both operands round to doubles first, so `(/ 9007199254740992 9007199254740993)` gives
  1.0, where Shen/Scheme gives the nearest double, 0.9999999999999999. Comparisons are exact because `=` broke without it; a
  quotient 1 unit in the last place off breaks nothing that was found, and exact division needs 128-bit arithmetic.
- **Pointers.** From `lib/memory.shen`, two blocks filled again for each value, so a call sees what the last one saw; a static build, which cannot load libraries, leaves them out. Each width at each offset of each length is checked against a model of the whole block, stores through read-only and killed pointers raise and change nothing, and copies go within and between blocks. `pointer->string` and `pointer->bytes` are unchecked by nature and `pointer-guard` holds what it is given, so those get a few checks in range and not the sweep. No bugs. An inline bound off by one, a dropped read-only check and `pointer-kill` leaving the address, all planted, failed.
- **Not covered:** what needs a whole program around a call, as generated calls don't reach register allocation across a long function.

### Differential testing of the overrides (2026-11-07, Apple M3 Max)

The port replaces 50 kernel functions, and nothing compared them with what they replace, beyond what the kernel's suite happens to run and `tests/prolog-unify.shen` for the unifiers. `tests/overrides.shen` reads each definition from the kernel's KLambda, loads it renamed beside the override, and runs both over generated values: the 100 of the primitives' test, every byte in a name, 2,000 lists of bytes for the reader's rules, digits and exponents, files, random Prolog terms, random operations on dictionaries. 70,304 checks in 0.16 s, and 0.72 s for all of `make test-overrides`, which runs them again with `SHEN_JIT_SLOW_PRIMS`. Under `SHEN_JIT_GC_STRESS=1000` they pass in 81 s, which the target leaves out.

A renamed definition calls the port's everything else, so a difference belongs to that function. Prolog variables and dictionaries are represented differently, so those functions are loaded whole with their helpers, each side builds its own terms from one description, and results print alike. A difference on purpose is a clause of `o.known`, with its reason, narrow enough to check the value where it can: a literal past the fixnum range must be within rounding of the real it should read as.

- **Found and fixed:** `shen.record-and-evaluate`, copied into the port, lost the newline that ends the kernel's message "hd is not a legitimate function name". It is the one place the text differs, on a look at every pair of messages; the test itself does not compare them.
- **Listed, as they cannot be reached or are as meant.** `integer?` raises "integer overflow" at 2^60 or more and on an infinity or NaN in the kernel's, which doubles a fixnum up to the number. `symbol?` is true in the kernel's of anything that `str` describes, as `#<procedure>` reads as a name, and `variable?` of a Prolog variable, as `Var3` does. `shen.misc?` is true of 35.5, between two codes, and takes bytes. `read-file` skips `#!`. `hash` refuses a real bound, as Shen/Scheme does, where the kernel's gives a real; and it takes a one-element absvector tagged as a tuple, which the kernel's cannot print to hash. `shen.dict` takes sizes and reals that the kernel's cannot allocate. `shen.compute-integer` and `shen.compute-E` give a real past the fixnum range, and 0.0 for what is not a number, which the reader never passes. `shen.compute-fraction-h` gives an exact number for a zero digit. `shen.make-prolog-variable` refuses what is no offset. `shen.bindv` and `shen.unwind` refuse a tuple, whose element 1 the kernel's takes for an offset. `shen.record-kl` lists a name twice if `shen.source` was removed by hand.
- **In the kernel's own code:** a dictionary of size 1 has one bucket at index 3 and `hash` never gives 0, so the first access looks at index 4: `(shen.dict-> (shen.dict 1) a 1)` raises `<-address: 4 is not a valid index`. The port's has no such size, so the test starts at 2.
- **The same in both, not an override's doing:** `(let F zero (fn F))` for a function of no arguments raises "zero is not a function", since `(F)` applies a symbol, as on Shen/Scheme. `(fn zero)` works, as the lowerer calls it by name.
- **Does it notice?** Sixteen bugs planted in the port, one at a time, each failed: no undo in the unifier, no occurs check, a binding order swapped, `shen.deref` stopping at a pair, the gensym count, `shen.record-kl` always adding, a wrong exponent past the fixnum range in `shen.compute-integer` and in `shen.compute-E`, a zero digit's place lost in `shen.compute-fraction-h`, a missed code in `shen.misc?`, a missed `+` in `shen.<atom>`, the dictionary's count, `read-file-as-string` giving bytes, `fn`'s error as a value, what `shen.record-and-evaluate` returns, a dropped free-variable check. Three more broke the reader the test itself is read with: that fails too. A new override that the test does not name fails, as does a listed difference that no longer shows.
- **Left out:** `shen.read-evaluate-print`, `shen.toplevel-display-exception` and `shen.x.launcher.main`, which read the REPL's input, display what reaches the top and end the process, as `tests/cli.sh` checks. `hash` at a bound below 1, where the kernel's never ends. Values of `hash`, which differ by design, so only its range. Running the rules together: `shen.<atom>` runs on the port's number functions, each checked alone.

### A limit on every test's heap (2026-11-23, Apple M3 Max, 64 GB, macOS arm64)

Bugs planted in two libraries as they were written, `smt` and `refine`, were run with a timeout that killed `sh` and left `shen-jit` under it allocating,
and four at once ended in a kernel panic, twice: the compressor's segments ran out, with 62 swap files. Nothing had limited them:
without `SHEN_JIT_MAX_HEAP` a heap grows to what it reserves, 64 GiB, and its area is five times what is live, so 12.8 GiB live is enough.

- **Not a regression.** A program with 91 MB live peaks at 464 MB in 0.1 and 433 MB in 0.12. Physical memory was never considered.
- **The limit is in the Makefile,** 1 GB for `test-%`, `check-lowerer`, `fuzz-native` and `differential-scheme`, and not for benchmarks.
  A variable set for a pattern of targets reaches what they run, their prerequisites and a `make` within: a shell in place of make's
  saw it in every line of 18 test targets and in none of 6 that time something (GNU make 3.81). `native_fuzz.py` sets 256 MB, as
  what it runs is mutated, and `curl.py` kills what it stops waiting for.
- **Room to spare.** `test-core` and `test-libs` pass at 256 MB too. At 1 GB the stress suites and the fuzzer pass as well.
- **Does it stop one?** A program that keeps everything it makes ended in 0.9 s, at 2.2 GB, with "out of memory". A process peaked at
  2.2 to 2.8 times the limit, from 64 MB to 1 GB.
- **A limit does not end a loop.** One planted bug, whose tests trap errors, ran past 25 s at 256 MB. Only killing its process group ends it.
- **CI stays without one,** to run what people run. With any limit, however far off, a large object takes its words from the area's
  room (`vm_alloc_object`), so collections come at other times: not only near the limit.
- **Left for later:** a default from physical memory, which every isolate would have for itself, and an area that grows by less
  than five times for a large heap. Neither was measured.

### Change maps (2026-12-01, Apple M3 Max)

`make change-map` (`tools/change-map.shen`, with `tools/change-map.sh`) prints, for the working tree against `main`
or `BASE`, the definitions changed in each module, the modules, example apps and tools that load those modules, and
the test targets that load any of them, with how many of those `test-libs` and `test-core` run. Definitions come from
`read-from-string-unprocessed`, which expands no macros, so nothing is loaded: a top-level form whose head is
`datatype` or starts with `def`, qualified by its namespace, compared as a form, so comments and layout are no change.
The module graph is the descriptors' `requires`. What a target loads is read from what `make -n` prints for it and,
in turn, from the scripts it names and the Shen files given to `-l` or `load`: `-m` arguments, Python's `"-m"`
lists, `module.use` calls, descriptors named by their path, what a descriptor a script writes out requires, and a
script's `$here`. All 152 sources of `lib/`,
`example-apps/` and `tools/` read; it takes about 5 s, nearly all in `make -n` over 54 targets.

Checked against AGENTS.md's table of what to run, module by module: of 60 rows (each library and example app it
names), the map names every target the table does in 58. The other two are `net/udp` and `net/tcp`, for which the
table says to run both suites; each suite loads only its own, through `tests/net_udp.shenmod` and
`tests/net_tcp.shenmod`, and code they share maps to both. For a library others load, the table says `test-libs`:
the map finds 22 of its 23 targets for `buffer`, and 2 for `socket`. It also names suites the table leaves out,
the stress and sanitizer targets among them, which load the same modules.

- **Not seen:** a module named through a variable (`-m "$dir"`, a Python variable), which it counts without
  following: 26 of the 54 targets have one, most in shared scripts whose callers name the descriptor; calls a macro builds; Prolog and Datalog rule bodies; and what
  a datatype rule changes without a call. Files in `lib/` that no module lists, such as the C adapters, and files
  outside `lib/`, `example-apps/` and `tools/`, are listed as not mapped.
- **Rejected: following every file a target's scripts name.** Shen test files name fixtures and other tests, so
  `test-kernel` reached `tests/typed.shen` and `test-overrides` reached `buffer`. Only scripts, `-l` and `load` are
  followed.

The same day: a changed file that no module lists maps to the test targets whose texts name it, or a directory
above it, by a path with a `/`. A script's own directory is written out where a variable set from `dirname` of `$0`
names it, which is how `lib/build-curl.sh` names `curl.c`. Paths under `build/`, `src/` and `vendor/` are left out:
`make -n` prints the build's commands only while it is out of date, so they would come and go. A path's `./` and
`DIR/..` are taken out, and a directory just below the top, such as `tests`, which `test-fs` named, maps nothing.
Over the last 100 commits on `main` without merges, read against today's tree: 130 of the 133 changes to `tests/`
map (16 as sources of test descriptors, 114 named), and 56 of the 59 commits that touched `tests/` map whole, where
before none did; the three left are `native_fuzz.py`, which only `fuzz-native` runs, a Shen file a Python script
names as `here / 'bignum_oracle.shen'`, and `test_runtime.c`, which only its build rule names. Of `lib/`, 80 of 81,
`process-win.h`, which `process.c` includes by its bare name, being the one left; `src/` maps nothing (87), as
planned, and what else is left is `generated.sha256` (18), the `Makefile` (12), CI's workflows, `site/` and
`VERSION`. 35 of the 209 changes to documentation map too, to the suites that read the pages, such as `test-curl`,
which runs `docs/curl.md`'s examples. The table's check is unchanged. Run on `f859583e`, which changes `layout` and
`refine` and five tests, it names `test-smt` for the tests and 14 targets in all, 10 of them in `test-libs`.

A `declare` counts as a definition of the name it types, and another top-level form gathers with those of its head,
shown as `(export ...)`. A target whose `make -n` fails, as without `make deps`, is named in a warning, as its loads
are then missing.

A commit or a branch maps too, with `HEAD=REV`: the script checks `REV` out in a temporary directory with `git
worktree`, links `.deps`, runs there with itself from the current tree, and removes the checkout, also when it stops on
an error. Either way the change runs from where `HEAD`, or the working tree, leaves `BASE`'s history, their merge
base, so a branch is read without what `main` gained since, and the output says so when that is not `BASE` itself.
`BASE=f859583e~1 HEAD=f859583e` gives what a checkout made by hand gave; a run takes about 7 s.

Then turned round, at the owner's word that the map is for seeing what a change did and how it connects, not which
suites to run: it reports each definition a change adds, removes or changes, with what it calls and the data it
touches before and after (a property written with `put` and read with `get` or by its qualified name, a global with
`set` and `value`), what calls it, and the links between areas the change makes or breaks; the suites take its last
line. Names are qualified as `shen.x.namespace` qualifies them (externals, imports, `use` prefixes, system
functions, through `shen.sysfunc?`), and shown without the definition's own namespace. A call resolves only into an
area its own can reach: its module, what that loads, and `src/`. On `f859583e` it says that `layout.size` now calls
a new `layout.sized`, which writes the property `layout.size` that the new `refine.layout-size` reads: a link from
`refine` to `layout` that no call shows, as `refine` does not require `layout`. On `b04cf73e` it shows the lowerer's
`float-from`, `word-from` and four more removed and their callers calling `load-register` and `root-of` instead.
Removing `json.scan-fail` in a scratch edit gave `STILL CALLED BY` and its seven callers. A file added or removed
whole gives its definitions by kind and, if new, its entry points, which nothing in the sources calls: the commit
that brought `bignum`, 441 lines at one a definition, became 16. Ten recent commits mapped without an error; about
7 s each, nearly all `make -n`.

- **Rejected: a link for each pair of areas.** `refine` already reached `layout` at the base, through the property
  `layout.made`, so the new property did not show; a link through data is kept for each property or global.
- **Rejected: resolving a call by name in every file.** The lowerer's `took?` came out calling `lib/`'s `float`,
  which it never loads.
- **Rejected: callers through resolved calls alone.** A removed definition's callers no longer resolve, so none
  showed; the index also keeps each qualified head as written.

A page, the same day: `make change-map HTML=FILE` writes the report as JSON into `tools/change-map.html`, which draws
it in three columns: callers on the left, the definitions the change adds, changes or removes in the middle,
grouped by area, and what they call and the properties and globals they touch on the right, with edges for calls
the change adds (green), removes (dashed red) or keeps (grey), and new links between areas at the top. Pointing at
a definition leaves only what it connects to. A definition with more than 8 callers gets one node that counts them
by area; a file added whole is one node, whose edges are its new links. The text report now comes from the same
data, and is the same, line for line, on five commits. Looked at in the app's browser pane: on `f859583e` the
property `layout.size` sits between `layout.sized`, which writes it, and `refine.layout-size`, which reads it; on
`b04cf73e`, pointing at `load-register` shows the six definitions that now call it. Pages of 21 to 33 KB, no
script errors.

- **Rejected: an edge from each side of a call between two changed definitions.** Both definitions' entries report
  it, one as a new call and one as a caller, which drew it twice; the page keeps the one that says what changed.

How a definition is called, the same day: a define's arity, the patterns its first clause has before `->` or `<-`,
and its type, the `{ ... }` after its name or its `declare`, are compared across the change, and each call's number
of arguments is kept, so a changed arity comes with the callers that give another number. Partial application
allows those, so they are shown, not judged; the page draws them in red. Giving `json.scan-fail` a third parameter
in a scratch edit named its six callers that pass two; `read`, which passes it along, is not one of them. Over the
71 of the last 100 commits on `main` that change Shen code: 24 arities changed in 12 commits, every caller updated
with them, so none was named; 5 types in 1, `d126a04a`'s TCP listener hashing over `buffer.storage` where it had
`buffer.view`; a link between areas made or broken in 13; no errors. Running the map on its own source showed three
definitions it no longer called, which went.

Two fixes from looking at pages: a new module's links were drawn from its first new file, so `140ce315` showed
`refine -> smt` coming from `refine.shen` where `refine-prove.shen` makes it; each link now names the file of the
definition that makes it. And a file of rules alone, as `refine-facts.shen` is, read "no definitions": a file added
or removed whole now also counts its other forms by head, `39 (refine.trust ...)`, past a namespace's header.

What changed inside a definition, the same day: a define's or defmacro's clauses, each its patterns up to `->` or `<-`,
its body and its guard after `where`, are compared in order, a clause pairing first with one of the same patterns,
then with the one in its place; forms that gather under one head are compared the same way. The report says
`clauses 2 -> 4: 2 added` or `clause 7's patterns, body and guard changed`, and the page shows the clauses before
and after on a click. Over the 71 of the last 100 commits on `main` that change Shen code, 66 of the 256 defines
that changed said nothing but who calls them; now none does, with 257 lines on clauses and 17 on groups of forms,
and no errors.

- **Rejected: pairing clauses by position alone.** A clause added before a changed one paired the new clause with
  the old one and called the changed one added; pairing by patterns first gives "1 added; clause 3's body changed".

C, the same day, where a change touches it and `make deps-tree-sitter` has run: `check-roots.shen` gains `facts`,
which writes each function's name, whether it is static, its parameters' count, its signature, its calls with
their arguments' count and, for a changed file, its tokens past comments and its text, from the same Tree-sitter
reading and the same resolution, a static callee written with its file and a call through the C API's table as the
function in `ffi.c` behind it. The change map reads those as records: each C file an area, linking as `check-roots`
says, a function changed where its tokens do, shown by lines. Over the 24 of the last 100 commits on `main` that
change C, which it read before as nothing: all read, no errors, 197 functions added, removed or changed, 9 arities
and 12 signatures changed, among them `restore_raw` gaining `bool in_prog` and `clear_raw` losing its `VM *`, and 12
links between files, as `closed.c` came calling into `objects.c`, `program.c`, `heap.c` and `ffi.c`. On
`68d357f9`, `set_string`'s lines show the root fix as committed. A run that reads C takes about 11 s on an M3 Max,
4 of them building the adapter and grammar.

- **Rejected: building the facts as strings.** Prepending a piece at a time is quadratic in a function's source, and
  two files ran past five minutes; written to the stream a piece at a time, they take a tenth of a second.

Primitives, the same day: `sj_primitive` and `emit_prim` hold every primitive as an arm of a `switch`, so a change to
one read as `line 200 changed` in a function of 350 or 800 lines. The facts now give each function's arms, each run
of case labels `P_...` sharing statements, with its tokens and calls, and pair `enum Prim`'s labels with
`primitive_table`'s names, whose order `prims.c` says matches. A changed arm names its primitive and the Shen that
calls it; a changed helper names the primitives whose arms call it. Over the 6 of the last 24 commits changing C that
touch those switches: 41 primitives named and 9 helpers, no errors. `7ee44d66`, the fresh vector's known length,
reads as `absvector`, `<-address`, `address->`, `shen-jit.struct-ref` and `shen-jit.filled-vector` changed in
`emit_prim`, `<-address` called by 154 definitions in 16 areas; `153a49fc`'s one line in `sj_primitive` as
`shen-jit.sealing`, called by `shen-jit.module.unsealed-unless-loaded`. A primitive only generated code calls, as
the Prolog ones the lowerer emits, shows no Shen caller: the map reads source, not what the lowerer makes.

A summary, read first, the same day, in the text and at the head of the page: each area's definitions changed, added
and removed, past declares, with other forms and whole files; then what to look at first: every definition removed
but still called, every changed arity, and at most 8 changed types, 8 links made or broken and the 5 most called
primitives whose C changed, each kind with a count of the rest. On the page each item goes to its definition. A
change with none of those says so: `68d357f9`, the root fix, does. Over 8 commits of each kind, no errors; the
busiest, `2a035269`, now opens with `emit_memory_base`'s new parameter and `=`, called by 1,198 Shen definitions,
where it had listed 25 items before the counts were capped.

Speed, the same day: a map took 7.7 s on `f859583e`, a change to Shen, and 11.0 s on `68d357f9`, a change to C,
three runs each on an M3 Max. About 7 s of each went to the test suites, `make -n` for each of 54 targets and what
that reaches, and 2.3 s of the second to building the Tree-sitter adapter and C grammar. The suites, a check on the
testing table rather than what a change did, are now gathered only with `SUITES=1`, and `tools/tree-sitter-c.sh`
builds the adapter and grammar into `build/tree-sitter-c`, again only when their sources, compiler or flags change,
for `check-roots` too. The same two maps now take 0.63 s and 1.1 s, the same reports but for the suites' line, and
7.5 s and 8.1 s with `SUITES=1`, line for line what they gave before. `make check-roots` takes 0.3 s once built.

Bindings, the same day: the libraries' Shen reaches their adapters' C by name, as `(define-foreign-procedure c-stat
adapter "shen_fs_stat" 2)`, and the map read both sides without joining them, so a changed adapter function showed no
caller. A binding now calls the C function it names where the C read defines it, which leaves out libc's and the
like; a C function shows the bindings that reach it, naming it or a function of its file that calls it, with the
Shen that calls those; and `define-foreign`'s types give its C a number of arguments, which the arity check uses.
A binding that gives another number, or that named C here and now names none, comes first in the summary, and C is
read where a change touches Shen with `define-foreign` too. The 11 `define-foreign` bindings to this repository's C
agree with it. Over the last 100 commits on `main` and the 14 that change adapter C, 111 in all: no errors, 11
reports changed, and only by what the bindings add: 19 lines on the Shen behind a C function, as `curl.c`'s
`initialize` reached by `curl.version` and `curl.open`, 7 links from a library to its C, and in the commits that add
a library, its exported functions gone from the entry points nothing calls. Planted in a copy, a binding given one
argument too many, a binding renamed and a C function renamed each come first. What still shows no caller is C
reached only through a pointer, as `qsort`'s comparators, curl's callbacks, `pthread_once`'s function and the
runtime's handler tables, and a static function in a header, as `file.h`'s `sj_fopen`, whose callers in other files
name it without its path.

C callers, the same day: over those 111 commits, 27 lines said a C function had no caller, for 24 functions, and
every one was wrong. Ten were static functions in a header, as `file.h`'s `sj_fopen` and `value.h`'s `obj_words`,
named with the header's path while the files that include it call them by name; thirteen were named as a value
inside a function, a handler given to `call_c`, a callback to `qsort`, `pthread_once` or `atexit`, a signal
handler stored in `sa_sigaction`; and one, `win_library_open`, was called through `#define library_open
win_library_open`. `check-roots.facts` now writes a function's references, each function it names other than as a
call's function, past its parameters, locals and itself; gives a call through a macro defined as a function's name
to that function too; and names the files each file includes with quotes. The map counts a reference as a call,
names a header's static functions as any other's, and lets a file outside the runtime reach what it includes and
what includes it, as `lib/process.c` its two platform headers. Over the same commits, no errors and no line says
no caller found; 24 reports changed, by calls gained, 17 new links, most into `include/shen.h`'s inline functions,
and 3 gone with the files `6df35002` removed. A map that reads C takes 1.2 s, from 1.1 s.

C data, the same day: 40 of the last 100 commits that change C add or remove a `vm->` field in their changed lines,
and the map showed none of it. `check-roots.facts` now writes, for each function, the fields of the VM it reaches
as `vm->FIELD` and the variables declared outside functions it names, past its own declarations, each a write
(an assignment to it or to a field or element of it, `++`, `--`, or taking its address) or a read; a variable a
`.c` file declares static is written with its path. The map takes them as data, as Shen's properties and globals
are: on `68d357f9`, the root fix, `set_string` now "no longer writes field vm->args", the slot it kept its string in
while interning, and calls `vm_root` and `vm_unroot` instead. Links through data from one area are now one line,
and of the rest, those to one area: a field most functions use made a link from every file to every other, and
`6df35002` had 121 of them; `68d357f9`'s four files reading `vm->args` from `main.c` are one line. Only `vm` is read
as the VM, the runtime's name for it, so `ticking->check_limit` and `c->vm->x` are not seen, and a removed function
shows only who still calls it. Over the 111 commits: no errors, 12 reports changed, by reads and writes added, as
`jit_call_nested` reading `vm->c_stack_limit`, which `vm_note_thread_stack` writes, in `6df35002`; 113 s for all,
from 110 s. Deduplicating a function's accesses with `adjoin` made the facts take minutes, as the JIT's emitters
name thousands; a dict keeps them at 0.3 s for the runtime.

A call of `put`, `unput`, `get`, `set` or `value` was read only as the property or global it touches, never as a
call, so the primitives `set` and `value` showed no Shen caller: `5e6f3ca5` said so of both. They are calls too
now, which resolve to no definition, so a report names only the data, as before, and the primitives name their
callers: 12 and 10 there, 11 and 9 in `e0fca523` and `bceff917`, all in the lowerer, as the libraries had no
descriptors yet. Over the 111 commits, no report changed.

The port's KLambda and the tests' Shen, the same day: of the last 100 commits on `main`, 7 change
`src/port/shen-jit.kl` and 48 change a test's Shen file outside a test module, and the map read neither, nor named
them: `13257742` changes 11 lines of the port and adds three test files, and showed only `registers.shen`. The
port's 188 defuns are now definitions, always read, as `src/`'s Shen is: a defun has its parameters' arity and its
body's calls, past top-level strings, KLambda's comments, and a changed one shows its cond's clauses, or that its
body changed. A changed test file outside modules is read as its directory's area, which may call any module, as
the script that runs it chooses. A type in braces after a definition's name was read as mentions, so a define named
as a type, as numbers' `fixnum`, counted as called by every typed definition, and so did a defstruct's field
types: 18 lines over the 111 commits said a definition called `fixnum`, and now 2 do: `float-poly-of`, which does,
and the link from `refine.expand-type`, which passes the symbol as a type, as the map cannot tell data from a
function passed. Over the 111 commits: no errors, 113 s as before; 60 reports changed, 54 now
with a tests area, from 9, and 9 with `src/port`; primitive changes with no Shen caller went from 23 to 12, as the
port's defuns call them.

Top-level forms, the same day: a form outside definitions, as a test's check, a `(set ...)` or a `(load ...)`,
was read only for whether it changed. 105 of the 267 test files are mostly such checks, and 64 top-level `set`s in
10 files of `lib`, `src` and `tools` write globals. The forms of a file with one head are now one group, shown as
`(struct-test.check ...) in tests/structs.shen`, with the calls and data of all of them, which defines nothing but
calls, writes and reads as a definition does: a changed group shows what it now calls, a definition shows the
checks that call it, where the commit reads their file, and a global the top level that sets it. A test file
outside modules may reach any module, test modules too, as `tests/typed.shen`'s checks call `tests/typed/mutual`;
so a call now resolves to its own area's definition where it has one, which took out three links to another test
module's `check`, `dot` and `now`. Over the 111 commits: no errors, 114 s; 46 reports changed, 197 lines name a
group, 30 say a global is written by a top-level `set`; names listed as entry points nothing calls went from 235 to
144, and "no caller found" from 21 to 17, as checks call them. `13257742`'s `loops?` is now "called by (let ...) in
tests/buffer_registers.shen".

A test, the same day: `tests/change-map.sh` builds a small repository in a temporary directory, with one of each
thing the map reads, maps its change from the working tree and again as a commit, checks the page's JSON for the
fields it draws, and compares the report with `tests/change-map.expected`, in about a second; `make
test-change-map`, and in `test-tree-sitter`. It skips without git, on a static build and on Windows. Writing it
found three faults outside real checkouts, which have every file it looked for: C files were listed with `$(ls
...; find lib ...)`, and with no `include/shen.h` the shell's `set -e` ended the substitution before `find`, so
adapter C read as removed; the Makefile was read for aggregate targets with suites off; and `find` over missing
directories wrote to standard error. A header's static functions were named without their path twice, in the facts
and in the map, so breaking either changed nothing; the map's copy is gone. Of eleven faults planted in a copy of
the tools, ten fail the test: header statics, signatures as calls, the port's KLambda unread, bindings, a binding's
arity, references, the VM's fields, top-level forms, the C listing and `get` as a call. A `defun`'s parameters read
as calls changes no report, as they are variables.

Primitives, the same day: the 17 lines over the 111 commits that still said "no Shen caller found" were all on
primitives. 10 were removed ones, named by their label, as `P_THREAD` in `6df35002`, since only the head's table
was read and a removed primitive is not in it. The other 7 were primitives that Shen names only as data, as
`shen-jit.reserve-pvars` and `gc-pvars` in `56718fe6`, which the lowerer emits from `[prim Op ...]` templates,
and `shen-jit.s32` in `2a035269`, which the lowerer lists, the port registers and `numbers.shen` lists among its
ops. A removed primitive now takes its name from the base's table. One that the head's table no longer names and
no Shen defines is gone, and goes first under what to look at where Shen still calls it or names it; none of the
10 is. The base's facts read `ops.h` and `prims.c` every time, as enum and table pair only together, which costs
about 30 ms. Shen that mentions a primitive's name without calling it is "named as data by", apart from its
callers: `s32` is named by five of the lowerer's definitions, the port's `register-primitives` and `numbers`. Over
the 111 commits, "no Shen caller found" with nothing after it went from 17 lines to none, and 55 lines in 7
reports name Shen that names a primitive.

Three faults came out of this. A changed file with no definitions on either side, as a header of types alone,
read as new: `win32.h`, changed in `1b275a4a`, and `worker.h`, deleted in `6df35002`, showed as "(new):
nothing". A file's status is now git's. The facts were parsed once for the functions, again for the primitives
and again for the includes, and reading the base's primitives made that costly: 3.77 s against 3.53 s on
`0c5258d3`, which changes `jit.c` alone. Each file is now read once, and that commit takes 2.44 s; the 111
commits take 104 s, from 114 s, and `f859583e` and `68d357f9` are as before, 0.68 s and 1.22 s. Reading the
table's files also keeps the globals they declare known at the base, so `image_load` and `write_copy` in
`4cc33ce0` no longer "now read" `primitive_count`, which they read before too. A global declared in another
unchanged file still reads as new to a changed function that already read it, as the base reads only the
changed files.

Names at the base, the same day: the facts know a global, and a function named other than in a call, only where a
file they read declares it, and the base read only the changed files. A changed function that read a global of a
file the change leaves alone, or passed one of its functions, before and after, so "now read" or "now called" it,
and the map drew a new link between the two files. A fixture case shows all of it: `heap_grow` reads `heap_floor`
and passes `limits_reset`, both of `limits.c`, on both sides. A file in the facts' list may now be read only for
the names it declares, writing nothing, and the base reads every file the head does that way, but the changed
ones; that replaces reading `ffi.c`, `ops.h` and `prims.c`. Over the 111 commits no report changed: `primitive_count`
was the only such global, and reading `prims.c` already gave it. It costs about 0.06 s where a commit changes
several files, as `68d357f9`, 1.25 s to 1.31 s, and nothing measured on `0c5258d3` or `4cc33ce0`; the 111 commits
take 104 s, as before.

What a test may call, the same day: the last 17 lines over the 111 commits that said "no caller found" were on
library definitions that a test calls, as `curl.get-to`, called in `bfe26c93` by `tests/curl_stream.shen`, which
that commit adds. A test outside modules could reach every module, but those libraries had no descriptor yet, so
`lib/curl.shen` was the area `lib`, which no test reached. A test outside modules now reaches every area of Shen.
Over the 111 commits: 2 lines left, `show-server` in `6df35002` and `check-roots.main` in `b8f6831d`, which a
shell script calls; 7 reports changed, by `tests -> lib` links made, and in `6df35002` two gone, as removing
threads took `tests/bench`'s `datalog.parallel.collect-db` and `source_deps_batch.shen`'s `batch-execute`; 104 s.
- **Rejected: reading every test file, changed or not.** It added test callers to 28 reports, fixed none of the 17
  beyond the reach, and cost 0.05 to 0.18 s a commit, a quarter of a small one's 0.7 s.

Calls moved, the same day: a definition whose part moved into a new one listed every call that went with it as
one it no longer makes: in `2e31ce29`, `unboxed` "no longer calls" 19 functions that the new `unboxed-loop` calls,
under the new `unboxed-ahead` it calls. Such calls are now apart, as "now through unboxed-ahead: code-form, ...":
those a changed definition no longer makes but reaches through definitions it now calls that the change adds, and
the added ones those call, each under the first. Only those added count: through an existing definition, a call
dropped could hide behind one made far down. Over the 111 commits: 28 reports changed, 61 lines show 152 calls
moved, and of the 204 "no longer calls" lines 35 are gone; in `4cc33ce0`, `image_load` now reaches `is_header`,
`obj_words` and `restore_raw` through `restore_objects`, and still no longer calls `rebase_symbols` and three
more; 105 s.

What to look at first, the same day, at the owner's word: every changed arity went first, though over the 111
commits none of the 52 had a caller giving another number of arguments, and none was exported: each changed with
its callers, as the lowerer's `hoisted-branch` in `2e31ce29`. In 11 reports they were all there was to look at. An
arity change goes first now only where a caller gives another number; otherwise it stays in its definition's
details, and the page marks it plainly, not in red. Types stay first: the map cannot check a caller against a
type. Over the 111 commits: no arity item first, 62 reports with nothing to look at first, from 51; 111 s.

Four small gaps, the same day. A defstruct had no facts, so the function its `(printer F)` names had no caller:
`show-server` in `6df35002`, one of the last two "no caller found", and now "called by server". The C facts took
only `vm` as the VM, so `e->vm->F`, `l->vm->F` and `c->vm->F`, 15 of about 1,015 field accesses in
`src/runtime`, were no data; a field named `vm` is the VM too now, which gives reads and writes of `vm->program`,
`vm->stress` and `vm->args` and moves two data links. A file that defines one name many times, as the refine
tests do, listed it as often among its entry points ("refused" 14 times); each is listed once. And bytes that
begin no UTF-8 sequence, as `c#255;` in a test's string, went into the page's JSON raw, which a strict reader
refuses; they are U+FFFD there now, as a browser showed them, in 4 of the 111 pages, and the text keeps them.
Over the 111 commits: 10 reports changed, every page is UTF-8, "no caller found" is down to `check-roots.main`,
which a shell script calls; 107 s, and 68d357f9 1.26 s as before.

The first version of the JSON fix wrote a character of several bytes with `drop`, which here takes a string,
and so failed on the first one; the fixture's page did not get written, and the test ended without a word, as a
failing command under `set -e` ends it: a failed page now says so, with the error. The fixture also showed a new
untracked file of a changed area listed after the others in the working tree and in path order in a commit, as
git's diff gives them: the changed files are sorted by path now, as git sorts them.

A review by another agent, the same day, found faults that none of the 111 commits happens to show. The first
three and the page's areas have fixture cases that the tools before failed; a failed read was checked by planting
an error in the facts, the relative paths by running the test with them, and the escapes and includes by hand:
- **The base's reach came from the head's descriptors.** A module that stops requiring another and calling it
  showed neither "no longer calls" nor the link gone, as the base's call no longer resolved. Each side now has
  its own reach, kept in its index, the base's from its own descriptors: those the change leaves alone, and the
  base's copies of those it changes or deletes.
- **A primitive's label was compared in its first arm only.** `arithmetic` in `prims.c` has two switches with
  `P_ADD`, for fixnums and then floats, so an edit to the second went unseen; every arm counts now.
- **A declare's and a datatype's types were calls**, where a type shares a define's name, as `hue` in the
  fixture. A declare calls nothing now, and a datatype only what its side conditions call, which the
  typechecker runs: ignoring datatypes whole lost `numbers.t`'s `if (shen-jit.fixnum? X)` in `2a035269`.
- **C that failed to read read as C with nothing in it**, "jit.c: no definition changed", as the script left an
  empty file of facts; it removes the file now, and the report says which C it does not read.
- **The page took the area of a callee from its name**, so a static C function, `src/runtime/heap.c#helper`,
  went under `src/runtime/heap`; a call carries its definition's area now.
- **Relative TREE_SITTER_SOURCE and TREE_SITTER_C_SOURCE** broke both scripts, which read in another
  directory; they are made absolute first.
- Smaller: INT and TERM now end the scripts by exit, so that dash, CI's `sh`, runs their EXIT traps, which
  remove a revision's temporary worktree (macOS's `sh` already did); the test's probe for a static build now
  skips only on that build's own error, as `tests/tree_sitter.sh` does; the facts write the `#` of a `c#`
  in C text as `c#35;`, so that `c#10;` in a comment is not read back as a newline; and an include's `../` is
  resolved. Paths with spaces are left: no tracked path has one, and the script splits its lists on blanks
  throughout.
Over the 111 commits no report changed, every page is UTF-8; 110 s.

The reviewer's second pass found the base's records still took their area from the head's descriptors, so a
module the change deletes was its directory at the base, which the base's reach did not connect: `19ea7869`
deletes `tools/c-nodes`, and showed one link gone, `tools -> src/port`, where five went, to `tree-sitter`,
`src/port`, `buffer`, `result` and `io/file`. A base record takes the base's area now, a file read again where
its module changed, and a deleted file shows under it. A callee on the page takes the area of the definition its
call resolves to, where two areas define the name. A fixture case deletes a module that another calls; over the
111 commits only `19ea7869` changed; 110 s.

Types first, the same day, at the owner's word, as arity went: every changed type went under what to look at
first, 25 over the 111 commits in 10 reports, and in 21 every caller changed with it. One goes first now only
where a caller is one the change leaves alone, which the map cannot check against the new type, naming those
callers; a caller in a file the change adds counts as changed. 4 are left, all in `d126a04a`, the `hash-*`
definitions that `tuple-hash` and `seed-port` call; 64 reports have nothing to look at first, from 62; 109 s.

The page, looked at, the same day: checks through a stand-in DOM had read its data, not how it reads. In a
browser, `2a035269`, which changes the arms of 25 primitives in `emit_prim`, showed "40 callers of =", where
the summary says 1260: a primitive keeps 40 callers for the page, and the node counted those, as written when
the namers were added; it takes the counts now. Its left column held a group for each primitive, and a lowerer
definition naming several showed only the last, each note writing over the one before. A function with one
such primitive keeps a node with its count and areas, with several one for its callers and one for its namers,
the most used first ("Shen calling 22 of its primitives: = (1260), cons? (222), ..."), and up to 8 definitions
show one by one with every primitive each calls or names. A changed node lists 6 primitives and counts the rest,
`emit_prim` 25 before, and shows the calls moved into a new definition, which only the details had: `unboxed`
in `2e31ce29` gave no reason for its gone calls. `68d357f9` and `d126a04a` read as they should. All 111 pages
run their script without error.

The fixture's page, looked at the same day, holds what no commit of the 111 does, and read as it should but for
three things: a caller that a changed type leaves alone was marked only in the summary, where one giving a changed
arity another number is red on the graph too; the summary's type item was black among the red ones it now
belongs with; and a primitive had "1 Shen callers". The report carries the names of what is changing, which the
summary and the page share; such a caller is red now, on its node and edge, and the definition says who.

What code may do, the same day: a diff of lines and calls says what a definition does differently, not what it can
now do. The map now spreads five effects over each side's calls: collect, from `vm_collect`, as `check-roots` finds
it, over the same 206 functions of `src/runtime`, `include` and `lib` (counting a C function's real calls only, not
the callbacks it names, which made 9 more); call error, from Shen's `error` and `simple-error` and C's
`sj_raise_value`, though not what a primitive raises in C, which near every definition may; do I/O, through the
kernel's streams and files; write state, a global or a property; and call C, through a binding. A changed
definition shows what it now may do, with its way there, and no longer may; an added one, what it may; and a
definition the change leaves alone whose effects change shows under the changed one first on its way, as "shapes.say
now may do I/O, and so may 1 definition this change leaves alone: user.said", on the page after what to look at
first, and on the node of such a caller. A definition the change removes or adds is not one whose effects change,
which at first blamed `6df35002`'s `sj_primitive` for the functions removed with threads. Over the 111 commits: 53
reports changed; changed definitions gained 19 effects and lost 19, and 28 definitions the change leaves alone
changed through 11 causes, as `git.bytes<` no longer calling error, and with it six of `git`'s, where `buffer.u8`
gave way to a primitive, and `layout.writer-def` now writing state through `layout.made`, and with it five; 248
added definitions say what they may do; 0.05 s more a commit, 113 s for all.
- **Rejected: effects to catch the moving-GC bugs.** Probe 1 tested "newly reaches `vm_collect`" on the archive
  commits that brought them, and it found none: two came in new functions, and in the others the collector
  changed, not what the victim reached. Over the 111 commits one changed function newly may collect, and none
  left alone does. The effects stay for what they say about a change, not as a check.

What kind of change, 2026-12-02: the summary counted what changed in each area, which says how much, not what
sort. Each area now has a line for each kind of change it has, from what the map already finds, naming the
definitions: interface, what code the change leaves alone sees (an arity or a type changed where a caller is
left alone or none is found, a binding, exports, a datatype or a declare, a definition removed but still called);
new (entry points, which nothing but tests calls or the change exports, helpers, and new files); gone; effects;
behaviour (definitions that call or touch something else, apart from calls moved, then those that keep their
calls, data and effects, then other forms); and refactor (calls moved into new definitions, and an arity or a
type changed along with all its callers). `2e31ce29` reads "refactor: unboxed's calls moved into
unboxed-ahead; arity of hoisted-branch 7 -> 8, hoisted-in 5 -> 6 and hoisted-check 5 -> 6, with their callers
changed too", beside the three definitions that call something else and the one that only changed inside. Over
the 111 commits, 100 reports have such lines: behaviour 219 lines in 90 reports, new 163 in 71, refactor 49 in
35, gone 42 in 21, effects 18 in 16 and interface 12 in 11; the rest of each report is unchanged, and so is the
time, 110 s. The fixture gained a definition removed that nothing calls, an arity changed with its caller, a
datatype changed and a struct added, so that each kind's phrases show.

What the lowerer makes, the same day: a change to the lowerer showed as Shen definitions changed, which says
how the lowerer reads, not what code it makes. Where a change touches `src/lowerer`, `src/port` or a program
lowered as a test, the map now runs `make generated` at each side, the base from `git archive` and the head
from the working tree or the commit's checkout, both with this checkout's host and kernel, so that only the
change differs, and compares the stage 0 files function by function: those lowered otherwise from the same
KLambda (each side's `.forms`), grouped by the instructions they have more or fewer of and their frame slots,
with the sums, and those whose KLambda changed, came or went. Making both sides takes 1.1 s, 0.55 s each and
0.1 s for the archive: proposed as the largest option, to be asked for as `SUITES=1` is, it is cheap enough to
run whenever the change touches those files. Over the 111 commits, 21 touch them, and all 21 compared: 14 make
the same code for every function whose KLambda stayed, as `b04cf73e` ("unify register-loading helpers") and
`bba8e374` do, so that, as far as this corpus goes, they read as refactors; `56718fe6` (Prolog) lowers 10 kernel
functions otherwise, with 38 fewer `capture`s and 38 more `prim`s; `f219b198` 7 of the port's, with 8 more
labels among them; and four others from one function to four. The rest of each report is unchanged, and the run
took 147 s, from 110 s, 1.8 s more on each of the 21. The corpus has no typed code, whose lowering
(`registers.shen`) 12 of the 18 commits that change the lowerer change, so a typed change reads as the same
code for the corpus, as `2e31ce29`'s three fixes do, with one function of the lowerer lowered otherwise as it inlines one
they change; lowering typed programs at each side would need each side's built image, and is left out. A
fixture case stands a `generated` target in that copies what the fixture holds, for each kind of group.

Parts, the same day: the page led with the call graph, which says where a change reaches, not what it does. It
now leads with parts: the definitions a change adds, removes or changes, joined where one calls another in a new
way, titled by the one whose calls reach most of the others, each with its code at both sides. The owner found
that too heavy on diffs, for a page meant to replace them, so each part says in sentences what it now does
otherwise: when each call happens, under which tests, guards and handlers, matched across the sides by what they
test; the clauses, values, data and effects it gains or loses; a binding or a caller giving another number of
arguments. Reshaping that does the same as before is said apart: code moved into new definitions, an argument
only passed on, variables renamed, a test left to a callee. Beside them, the paragraphs of the commit message
that name a part's definitions, and the sentences their comments gain; the code is folded below. Over the 111
commits: 138 parts; 1,396 sentences of what changed, in 99 reports, 8 of them no more than that a body or a
clause changes; 81 of reshaping, in 33; 101 paragraphs of a commit message beside the parts they name, in 67;
and 284 sentences that comments gain, in 65.
- **Rejected as the page's body: sentences.** The owner, on these pages, the same day: the worst version yet,
  no help in understanding the diff at all, and it must be visual. Each step had put text where a picture was,
  and the graph had ended up folded at the foot of the page. The sentences stay in the parts, below what is
  drawn; what a page shows first must be a picture of what the change does, and one particular to this project.

The lowerer's output drawn, the same day. Asked what a picture of a change to Shen/JIT should show, an agent read
the last 300 commits: a change alters a lowering rule, a value's shape in memory, a native path the JIT emits, the
runtime's parts, or a surface (primitives, instructions, exports), and each shows best on a specimen, not as
definitions. Of the three drawings proposed from that, the owner chose the lowering rule first. Each group of
functions lowered otherwise now carries a few of them, smallest first, up to four and 100 KB of code, the first
whatever its size: their code at both sides and their KLambda. The page draws one, its instructions in two lanes,
before and after, matched by what they do (the instruction, a primitive's or callee's name, and constants by
value), registers left out, since adding one renumbers the rest; nested code objects are compared in order and
drawn where they differ, a run that stayed is a line that opens on a click, and a strip above marks where in the
function the changes fall. In `56718fe6`, `shen.variancy` reads as two `newpv` becoming one `reserve-pvars` of 2
and a `pvar` each, and two `gc` one `gc-pvars` of 2: 4 instructions gone and 5 new, where a diff of them as
written, registers and all, removes 18 of the 21 and adds 19; in `f219b198`, a call of `shen-jit.builder?` gives
way to its body, which reads `shen-jit.*isolate*`. The JSON writer took a string a character at a time with `cn`,
quadratic in its length: 0.26 s for 47 KB, and `initialise-signedfuncs` is 150 KB. It writes bytes into a buffer
now, 0.4 ms for the same string, and so does the text of a stage 0 line. Over the 111 commits, 7 reports draw the
lowerer's output, 16 groups and 25 functions; the most code carried is 220 KB, in `56718fe6`, whose page is 609 KB.
Every page's script runs, through a stand-in DOM, and four of them were looked at in a browser, with the fixture's;
150 s for all, from 147 s.

The inventories and the tests' outcomes, the same day: the other two drawings proposed, at the owner's word. Where
a change touches `prims.c`, `ops.h`, `value.h` or `vm.h`, the page draws the primitives with their arities, the
instructions with their operand counts, the object types and the VM's fields at each side, and for each changed
Shen file outside the tests the names it exports with their types, as a strip of cells, grey as before, green new,
red gone, amber changed, with what changed named below it. `6df35002` reads as 7 of 135 primitives gone, a type,
4 fields of the VM, and four files' exports, three gone whole and `http-listener` gaining `run`; `fa330d71` as
`bignum.shen`'s 45 exports and `bignum-typed.shen`'s 6. Over the 111 commits, 15 reports have grids, 47 in all.

Where a change adds cases to a test file of Shen, the page shows what each computes at each side. A case is a
top-level call, new to the file, of one of its own definitions with two arguments or more, or a let whose body is
one; a copy of the file prints, in its place, the value of each argument, and of each element of one written as a
list, thawing what it is given where that is a function of none, as a check would. The copy runs as the command that
loads the file after `eval` on a line of the Makefile or a test script runs it, its environment but
`SHEN_JIT_GC_STRESS` and its arguments before the file kept, from `build/` where it loads `../FILE`, the head's
tests over the head's build and over a build of the base made from `git archive` (1.6 s), the two built at once,
each with a 1 GB heap, in a process group of its own, and killed after 120 s at the head and at the base after four
times what the head took, from 30 s to 120 s. A value is paired with the data argument beside it, element by element
where both are lists of as many, and meets it where it is the same, or prints as the string expected, or where a
check that thaws expects `[error "M"]` of the error raised, or a string its message holds. In `2e31ce29`,
`(loop-read-after 3 1)` gave 218 at the base and gives 110, and `(loop-renamed 0 1 0 0)` 0 for 1, as its message
says; its store cases gave "integer overflow" before the index error. In `1b9ca3e0`, `mmap.read` of a relative path
failed at the base and reads the test file from `cd`'s directory. Rejected: leaving the file's earlier checks out,
as `tests/typed.shen` loads its module inside one; and following `(tc +)` within the file, which reaches only later
loads, as `load` reads a file with the typechecking it began with: a type declared for the helper the copy calls
lets it run under `-e '(tc +)'`. Over the 111 commits, 43 pages have outcomes, 308 cases in 57 files: of their 378
values, 70 are right at the head where the base got them wrong, in 24 commits, 84 right at both, 175 new, 9 the same
with nothing expected, and 40 not reached, none wrong at the head. A file the head cannot run says why: 9, in 7
commits, need the FFI's test library or are run by a harness or a script, not after `eval` (`fs`, `process`, `curl`,
`sqlite_http`, `layout_checks`). Where the base lacks the library a file loads, its cases read as new. 386 s for
all, from 150 s. With 120 s at each side and the builds one after the other it was 531 s: over the 44 commits with
cases, the builds took 61 s at each side, the head's runs 41 s, none above 4.6 s, and the base's 201 s, 120 of them
a base that `tests/isolates.shen` left waiting, and 25 and 11 s two that finished, with values the change fixed.

The script in Shen, and a server of the history, 2026-12-02, at the owner's word, from a plan of the same day.
`tools/change-map.sh` became `tools/change-map-gather.shen`, a module over `lib/git`, `lib/fs` and `lib/process`: Git
is read through the library, files through `fs`, and make, the C compiler, `sh tools/tree-sitter-c.sh` and shen-jit
run as programs of their own, with lists of arguments, never through a shell. Two things joined `lib/git` for it:
`git.merge-bases`, for where a head leaves its base, and `git.export-tree!`, which writes out the base, and a head
that is a commit, where the script ran `git archive | tar -x`: the 844 files of 2e31ce29~1 in 0.14 s, from 0.10 s,
the same files. The fixture's report did not change. Over the 111 commits, 105 pages are the script's, 4 differ in
the temporary paths in error messages, and 2 in the order of the C files, read sorted now where `find` gave its own; `SUITES=1` keeps the Makefile's order where awk's hash gave
another. The builds the outcomes run had inherited the map's own heap limit, under which an older lowerer's stage 0
fails, as 4 of the 111 did: they run without one now, as a build does. A map takes 2 to 4 s, from 2 to 9 s, and 3 to
4 s with `SUITES=1`, from 8 to 9; the 111, 390 s, from 386 s, as the builds and the tests' runs take most of it.

`tools/change-history.shen`, which `make change-history` runs, serves the history at 127.0.0.1: main's first-parent
history, 200 commits a page, with its tags, the branch HEAD is on, the other local branches main does not reach,
folded, as there were 34, and the work not yet committed. A commit's subject opens its map, and ticking two maps the
run between them. One isolate, the worker, owns the queue and makes one map at a time, each a child shen-jit in a
process group, with a 4 GB heap limit and 15 minutes, `CHANGE_MAP_SECONDS`, which the gatherer keeps to. A map in an
isolate was rejected: an isolate's globals start unbound, so the kernel's reader fails there, and a map that crashed
would end the server. A page waits,
reloading every 2 s, with its place in the queue or the end of the log, and the map is kept in `build/change-history`
under the commits and a hash of the tools, and made again only when they change. The list takes 0.6 s, a commit's map
1 to 2 s, and the run of 2e31ce29 to 360d19c2, its base built and its outcomes run, 14 s. Rejected: a test of its own
over another fixture: `tests/change-map.sh` asks the server, at its end, for its repository's commit, whose outcomes
the plan wanted to see, and a reversed range, 5 s from 3.7 s.

The same day, at the owner's word, the waiting page shows the steps a map has begun, as its log held only the
gatherer's last line: the 3 commits from b8f6831d waited 14 s with nothing to read. The server runs the gatherer with
`CHANGE_MAP_PROGRESS=1`, and it says each step on standard error as it begins, with the seconds since its start:
writing out the head, reading Git, the C, finding the tests' cases, the builds, each test file at the head and then
at the base, the generated files and the analysis. Made again, that range read the C in 3 s, then built both sides,
ran the cases and made the generated files in about 1 s each.
Without the variable it says nothing, as the fixture requires, which now checks three steps in the server's log.

Found on the way, and left to a change of its own: a handler of `lib/http/listener.shen` that recurses some 800
frames deep ends the whole process, on SIGSEGV or SIGBUS, in JIT code that loads through a stale value, where 600 do
not, and where the same recursion runs 1,000,000 deep in an isolate spawned directly, or under `shen-jit.finally`,
`shen-jit.on-error`, `shen-jit.call-target` or a global set there, two at once included. The history page, built in
the handler, did that. The worker builds every page now, and a handler only passes the request on and the answer back.

Typed code in the lowerer's view, the same day, at the owner's word. The view compared what `make generated` makes,
none of it typed, so commits that change how typed code is lowered (`registers.shen`) read as the same code. Where a
change touches the lowerer, the port or a program lowered as a test, each side's own shen-jit now lowers its typed
code too: `tools/change-map-typed.shen` loads every module of that side's `lib/` and the typed programs among the
head's tests (the descriptors under `tests/typed` and `tests/bench` with `tc+`, as the tests' other modules run
their suites as they load) as a typed program's modules load, sealed and under `(optimise +)`, and writes each
definition the typechecker annotated as `shen-jit.code` lowers it, with its annotated KLambda, as stage 0 writes
its files. The base lowers the head's programs too, as a change to the lowerer shows best on the tests it adds:
in `2e31ce29` they were all there was, `loop-read-after` with one `word-move` fewer and `loop-renamed` with other
operands. The base's shen-jit is built in its archive (1.6 s), and the head's, for a commit, in its checkout, at
once; the two runs take 2 s each, at once: 2,736 typed definitions of the libraries and 230 of the programs at
main, 170 MB at most, under a 1 GB heap limit and killed after two minutes. The reader and the compilers of
patterns number variables as they go, and `defstruct` its tags, so one more definition at a side renamed every
later one, and two runs of one side differed in 1,026 lines; variables are renamed V1, V2 and on in the order
they come, tags lose their number, and none differ now. Where only registers differ, as in `loop-renamed`, where
matching with registers left out showed nothing, the page draws the instructions as written; `word-*`, `float-*`
and `fix*` are drawn as a kind of their own.

A module or program that does not load at one side is left out at both, and named with what stopped it, from
what its load printed: before `63bd4c0c`, which mends it, the base's lowerer met a partial function,
`float-call`, in six modules (`clock`, `fs`, `http/listener`, `http/server`, `process`, `process/io`) and in the two
typed programs that commit changes, whose functions read as changed or added at the head, as the kernel's
question whether to track it found nothing on standard input. Before `8e45c300` the base runs out of memory on
`tests/typed/mutual.shenmod`, which that commit adds: in 56 s and with 13 GB under a 4 GB limit, hence 1 GB, under
which it takes 16 s. A typed change gave up to 79 kinds of more and fewer instructions, in `521ea420`, a line
each: the report lists the eight with the most functions and the rest as one, which the page draws too, and a
group's changes come the largest first, six in the text and eight on the page, where they came by name, as the
first six of 40 did.

Over the 22 commits from `18f3283a` to `2e31ce29` that touch the lowerer, 10 now show typed code lowered
otherwise, 8 of which read before as the same code: `79204115` 131 functions with 329 fewer `word-move`s,
`521ea420` 413, `66f33e97` 67, `b0be87ad` 34 in another order, `d865a324` 28, `6158be40` 26 with 32 fewer
`word-move`s, `b710e40d` and `8af54d1c` one each. Of the 9 still the same, `b04cf73e` and `bba8e374` are
refactors, `18f3283a` comes before modules, and `e54e0cf5`, `13257742`, `887ca3b6` and `ff0f2187` change typed
code that only tests load, from a test that runs its checks as it loads (`tests/buffer_registers.shen`) or a
script (`tests/grammar_typed.sh`), which the map does not run. A map of one of them takes 3 to 11 s, from 2 to 4
s, and the fixture 6.4 s, from 5.1 s; it gained a typed module the change alters, a typed program that calls
it, lowered otherwise, and a module that does not load at the head. Found on the way: `rec-iface` failed on a
definition the change adds or removes that is called at both sides, as in `d28ea4b6`; it gives no interface
there now, which its callers take as no change of arity.

The typed code of the tests a change touches, the same day, at the owner's word. Four of those commits still read
as the same code, as their typed cases are in test files the typed view did not load: `tests/buffer_loop.shen`
and `buffer_guarded.shen`, which `tests/buffer_registers.shen` loads under `(tc +)` and then checks, and
`tests/typed.shen`'s replaced definition. For each test file a change adds or changes, the map now takes the
command of the Makefile or a test script that loads it, as the outcomes do, or else that of the test that loads
it with `load`, and where that file or command has `(tc +)`, runs it at each side, at once, the base with the
head's copies of what the change touches under `tests/`, and writes the typed definitions made while the file
loaded as it writes the libraries'. A test runs in under 0.1 s. Such code is annotated only under `(optimise +)`,
as `buffer_registers` runs. A definition another file already has is left out, as `tests/typed.shen` loads the
typed programs again: `66f33e97` showed 28 of them twice. A run that fails at one side is left out at both, as a
module is; the names it records lose their struct tags' numbers, as the code's do, else `spot.%struct-tag` read
as added in `63bd4c0c`. Over the 22 commits, 17 now show code lowered otherwise, from 13: `e54e0cf5` 9 test
functions, five with five fewer constants and `fix+`s; `13257742` 7, with 6 fewer moves; `887ca3b6` 3, each with
the view's check before the loop; `ff0f2187`'s `typed-replaced-caller`, 6 instructions to 21, now a loop; and
`2e31ce29` and `79204115` gain 3 and 8. The other five: two refactors, `18f3283a` before modules, and `8e45c300`
and `63bd4c0c`, which name what their base could not load. A map takes 4 to 13 s, and `8e45c300`'s 30 s, as both
its base's runs run out of memory. The fixture gains a typed test file that a test a Makefile line runs loads.

What an outside review of the tools found, 2026-12-02, against `bdb70d07`. A step that failed with two children
started, two builds or two runs, left the other running: with an error planted after the base's and the head's
builds start, `make` and four `clang`s ran on after the map ended, and its cleanup stopped on "Directory not
empty", leaving the temporary directories and losing the error. Each child is now kept until it is waited for,
and cleanup stops what is left before it removes them. Two runs started at once were waited for in turn, each
up to two minutes, so the second could run four; they now share one end. A test that several of the files a
change touches lead to ran once for each unless they came together, as `dedupe` expects a sorted list; `firsts`
now. Calling error started at `sj_raise_value` alone, but `sj_raise_text_value`, through which `jit.c`, `ffi.c`
and `loader.c` raise, makes its exception itself, so what raised only through it did not show; it starts there
too. The history's list peeled every tag, and one whose object is gone or is not a tag stopped it with a 500; such
a tag now names nothing. Not taken: keeping the list, which takes 0.63 s for 200 commits; building the base once
for the outcomes and the typed code, as a build takes 1.6 s, beside the head's; and renaming only the variables
the reader made rather than each capitalised symbol that ends in a digit, as in Shen such a symbol is a variable,
and a constant would be renamed alike at both sides.

### The REPL and small decisions

- **End of input ends the process, status 0 (2026-11-01).** The kernel's REPL, and so Shen/Scheme, prints "empty stream" at every
  prompt for ever, so piped input never finished. A read in user code still raises the error.
- **Line editing (2026-11-01):** documented `rlwrap`. `isocline` and `replxx` were rejected as more than this needs.
- **`(shen-jit.exit N)`, no plain `exit` (2026-11-02):** a sealed `exit` would refuse programs that define their own.
- **`track`, `spy` and `step` checked (2026-11-02), nothing to change.** `track` is refused on sealed definitions.
- **Found by a review of the rest of the runtime (2026-11-10),** each with a check in `tests/cli.sh` that failed before:
  - A size setting took what `strtoull` gave: `1` to `7` bytes and `garbage` meant no limit, `-1` a huge one,
    `8MBogus` 8 MB, and a large G value wrapped to 0. Sizes are now digits and at most one K, M or G, rounded up to a
    word; anything else ends the process with a message, and an empty value is unset.
  - Looking up the executable on PATH took a directory named `shen-jit` before the binary, which the shell had passed
    over, and failed to load an image from it. It takes regular files only.
  - A failed `shen-jit.install` kept the constant slots it had filled as roots: 100 failures with a 400 KB constant
    ran out of an 8 MB heap. They are cleared and freed.
  - **Left as they are:** the C reader, which reads only the stage 0 files the build makes, has no nesting limit, reads
    number tokens of 64 bytes or more as symbols, rounds `2305843009213693951.0` through a double, keeps `8e0` a real
    and reads `+1.5` as a symbol. None of these occurs in what it reads; Shen source goes through the kernel's reader.

### Ctrl-C and standard input

- **Design (2026-11-02).** The handler only sets a flag and clears `check_limit`, the limit compiled code checks at function entry.
  Lowering `stack_limit` itself was rejected: it is also the dirty mark above which slots are clear.
- **Loops pay only under the REPL.** Self tail calls jump past the entry check, so loops test the flag at the back edge. That cost
  6 to 16% on the tightest loops and 2.6% over the canonical benchmarks, so only code compiled once the REPL catches Ctrl-C has it.
  Under `script` and `eval` SIGINT keeps its default and ends the process.
- **A program's `trap-error` cannot swallow it:** "interrupted" is raised again at every check until the REPL's handler is innermost.
- **Three bugs, each found by a real Ctrl-C through a pty (2026-11-04),** which earlier tests had missed:
  - At the prompt, or in a program reading stdin, it was dropped, so a half-typed expression could not be abandoned.
  - A loop compiled before the REPL started, as `eval -l FILE -r` allows, had no check, and with SIGINT caught nothing could stop
    it. The REPL now has all code compile again: 2.35 to 2.68 ms to start it, nothing for `script` or `eval`.
  - One landing while the REPL printed its prompt or an error, outside its handler, ended the REPL with "uncaught error:
    interrupted". It is now dropped: about 680,000 signals in 2 s, three runs, where before it died within 966.
- **stdin has its own buffer and read (2026-11-04),** which fixes the first bug. stdio's read would restart after a signal under
  `SA_RESTART`, which writes need, and does not say when it is about to wait. The wait is in `select`, which a signal always ends,
  and only the wait is without the lock. Threads block SIGINT, so that it reaches the main thread.

### Backtraces (2026-11-02)

Built from a table of call sites the JIT records when it compiles, so nothing is paid until an error asks.

- **When to capture took two tries.** "No handler is active" cannot work, as the kernel's REPL wraps every evaluation in `trap-error`.
  "The REPL's handler is innermost" is not enough either: with typechecking on, the kernel raises again from its own frames. A trace
  is kept when the innermost handler, if any, belongs to a frame at or below the REPL's, only if the walk reached the expression being
  evaluated, and only the first in each evaluation.
- **Rejected: breakpoints, stepping and inspecting locals.** They need an interpreter or deoptimisation back to bytecode, the machinery
  that made the earlier prototype large.
- **Inlined bodies (2026-11-03)** stay in backtraces, at a cost in the first version: `h_prim` noted its own return address, so it kept
  a frame, about 1 ns on every primitive called through C (`append` 1.21, `trap-error` raising 1.22 to 1.33). Slow paths in inlined
  bodies now store the site themselves.

### Profiler and heap statistics

- **`SHEN_JIT_PROFILE=1` (2026-11-02)** prints a flat profile from a SIGPROF timer, in about 180 lines of C. Not on Windows.
- **Its bias misled us once.** Samples land where system calls return, so it over-counts C. Loading 9,000 definitions it gave 23% to
  SLJIT's executable allocator; timed directly, all JIT compilation took 23 ms of 645. Time a profile's claim before acting on it.
- **`SHEN_JIT_STATS`** prints collections and pauses (2026-11-01), then the live heap by type after a final collection (2026-11-02).
  That showed two thirds of the live heap at startup was kernel bytecode (707 of 1,113 KB); packed bytecode followed the same day,
  699 to 181 KB, and the image 1.22 to 0.70 MB.
- **Neither report came once a thread had started (2026-11-10),** as the process then ends with `_exit`, which skips
  `atexit`. They register through `thread_at_exit`, which `thread_exit` runs first.

### Saving programs

- **`--save IMAGE` and the single-file executable (2026-11-02).** An image saved with `-q` kept its `*hush*` and printed nothing. On
  macOS `codesign --verify` rejects an appended image, which matters only for notarized distribution.
- **`(shen-jit.save-executable Path Entry)` (2026-11-03)** writes a binary from inside Shen with no build directory, about 1.0 MB and 90
  lines of C. It never returns, as an image holds no frames, so it works from any depth.
- **Bug (2026-11-04):** it interned its entry-point symbol and kept only the cell. Nothing else reached that symbol, so a collection
  could free it, and the saved binary ran as the launcher. It reproduced at GC stress 1 and 10, and at 1000 on a release build.
- **Shebang scripts (2026-11-02):** the port's `read-file` drops a first line starting with `#!`; `read-file-as-bytelist` does not.

### Errors and messages (2026-11-02)

- **Errors name their values:** `"A" is not a number` where the message began with nothing, `undefined function foo`, `foo: expected 2
  arguments, got 3`. The printer stops after 60 bytes, which also ends a circular value.
- **Cost:** raising is unchanged, and quiet handlers build nothing. A handler reading the text of a failed `<-address` took 44 ns per
  raise, where the old message without a value took 17. The printer avoids `snprintf`, at 145 ns at first.
- **`SHEN_JIT_MAX_HEAP`** raises a catchable "out of memory". At the limit the last tenth of the heap is a reserve: without one, a heap
  full of live data left no room for the error, and the handler received `[]`.
  - **Two holes in it,** found by reading the primitives (2026-11-10). Primitives that make a real or a string returned the
    constructor's failure without raising, so at the limit `(* 1.5 X)`, `str`, `get-time`, the wide reads and `bytes->string` of
    a pointer gave the handler `[]` again, and the process ended. The 15 places now go through one `made`, as `ffi.c` does. And a
    large object made after a collection left the area the room the limit had left it then, so small objects beside it could
    take the heap past the limit until the next collection: 3.5 million pairs beside a 4-million-word vector, under 64 MB. It
    now takes its words from that room.

### String escape CLI check (2026-11-07)

- Windows x86-64 CI failed only `escape-source`: its non-ASCII grep check rejected output that displayed
  the expected lambda and emoji. The same run passed all 1,088 eval-kl cases, including the UTF-8 byte
  values. The fixture also printed a standalone byte 233, which is deliberately preserved by `n->string`
  and is not valid UTF-8 by itself. A text search over that output is not a portable byte assertion.
- The fixture now prints byte lists as ASCII and checks exact lines for both source escapes and
  `read-from-string`, including preservation of byte 233. No runtime behavior changes. The fast tier
  passes on macOS arm64, including all 198 CLI checks; shell syntax and whitespace checks pass too.

### File read errors (2026-11-07, macOS arm64)

- Reading a directory returned an empty string or byte list, or -1 through `read-byte`, although stdio set
  its error indicator. `read_file` now checks that indicator after each `fread`, saves the error before
  closing, and frees its buffer before raising rather than returning partial data. The ordinary file
  path of `read-byte` checks it when `fgetc` returns EOF too. Actual EOF and empty files keep their results.
- Against the previous binary, four CLI regressions failed and the runtime test reported two failed checks.
  The CLI reads a directory through both whole-file helpers and twice through a stream on POSIX; a
  write-only stdio file exercises a failed read in the C runtime test without relying on directory opening.
  Empty-file tests check both whole-file results and repeated EOF. The fixed runtime passes its tests and all
  196 CLI checks. This changes error handling, with no performance claim.

### Grammars over byte views (2026-11-08, M3 Max, macOS arm64, against the scanner written by hand)

The parsers in `lib/` are loops over a buffer, a position and an end: fast, but long. `defcc` reads like the
grammar it implements, but it reads lists with `hd` and `tl`, and each step allocates the pair of the remaining
input and a value. **Rejected before building:** turning a span into a list of bytes and running `defcc`, and kernel
hooks for other kinds of input, which would change every port and still allocate at each step.

- **Built:** `lib/grammar.shen`, a macro, `defgrammar`, with `defcc`'s notation where the meaning is the same. Each
  rule becomes a `define` over the buffer, a position, the end and a parse state, returning a position or -1. 253 lines
  of code, no change to the runtime or the kernel.
- **Values** go through the state, not the return: a rule with `:=` stores its value, and its caller reads it only
  if it names the rule. Returning a pair, as `defcc` does, would allocate at every step of a scan.
- **Errors** are `(require Items... Message)`, a cut with a reason: -2 and a message in the state, which alternatives
  and loops pass up. A clean match pays nothing for it, and no handler is installed. A furthest-failure report, as
  PEG tools give, was left out: it would store on every failed alternative, the most frequent path.
- **Input ended and invalid are not told apart:** every client frames a complete unit first.
- **Repetitions take one item:** the kernel's macros rewrite `(* A B C)` into `(* A (* B C))` before a later macro
  sees it, so `(*` and `(+` with several items would change meaning silently. They are refused instead.
- **Arity at read time.** A file is read whole before any of it runs, so a loop's helper, compiled while the
  grammar is read, called the rules it names, and itself, curried. The macro now stores arity 4 for every rule it
  names, as `define-native` does for its own names, and the calls are direct.
- **Speed.** A loop over a byte class, `(+ <tchar>)`, against `http.token-range?`, five alternating rounds in
  one process, load average 2.7 to 2.9 from other work: 210 bytes take 1,080 to 1,100 ns either way, and
  21 bytes 114 to 116 ns against 106 to 111. The difference is the state record each parse allocates. A first entry
  point read the view with `buffer.owner`, `buffer.offset` and `buffer.end`, a check each, and cost 24 ns more per
  parse; it now checks the view once, as `cursor.shen` does.

### Grammars in the libraries (2026-11-08, M3 Max, macOS arm64, against the scanners written by hand)

Each use was kept only if it was clearly shorter and clearer, its speed within noise of the code it replaced, and the
suites of that library passed unchanged. Times are old and new library files loaded by the same executable, in
alternating processes, each a loop over the case in one process, under a load average of 2.3 to 4 from other work.
`make bench-independent` runs workloads that load none of these libraries, so it cannot move with them: run once on
the branch, under a load of 1.8 to 2.7, it gave startup 4 ms, kernel tests 187, extensions 25, the standard library
67, the contract examples 14 and THORN 231, 198, 192 and 250, as the row of 2026-11-06 below.

- **HTTP request line, kept.** `http.<request-line>` reads as RFC 9112 does, method, target and version, with
  CONNECT's authority and OPTIONS' `*` as alternatives, and 20 lines of code replace 33. Ten alternating rounds of
  `http.parse-request`: a three-field head 904 ns (893 to 943) by hand against 916 (909 to 929), and a browser's
  eleven-field head 3,648 (3,600 to 3,716) against 3,642 (3,584 to 3,687). It needs `lib/grammar.shen` loaded first.
  `grammar.parse-range` was added for it, to parse a range the library has already checked without making a view.
- **HTTP fields, rejected.** `http.<field>`, a token, a colon, and a value without its outer whitespace, was 14
  lines against 9, and slower: with the request line, 880 ns against 1,060 for the small head and 3,560 against 5,400
  for the browser's, five rounds. A grammar walks every byte of a value to find where it ends, at about 5 ns a byte,
  while `http.field` reads only the whitespace at either end, since `http.line-end` has checked the bytes between.
  Tried again with byte tables and rules compiled in place, below: 924 ns (908 to 943) against 904 (873 to 919) for the
  small head, and 4,033 (3,967 to 4,075) against 3,682 (3,602 to 3,809) for the browser's, six rounds. A byte of a value
  now costs about a nanosecond, but the hand-written code reads none of them. Still rejected.
- **Byte classes in place, kept.** A rule that is only `B where Guard` is now tested where a rule read after it
  names it, instead of called: `(+ <tchar>)` is one loop with no call per byte. The token loop above went from
  equal to faster than `http.token-range?`: 21 bytes 107 to 110 ns against 113 to 115, and 210 bytes 1,068 to 1,080
  against 1,153 to 1,164, five rounds. The request line stayed where it was, 920 ns (905 to 961) against 905 (889 to
  917) and 3,661 against 3,666, eight rounds: its parts are short.
- **Chunk extensions, kept on the frequent case.** `http.<chunk-extensions>`, `;` and a name, perhaps `=` and a token
  or a quoted string, with optional whitespace, in 13 lines, replaces `http.chunk-extensions`, `http.chunk-quoted` and
  `http.token-end`, 37. The chunk size stays by hand, as its overflow check needs the body limit. A size line with no
  extension, nearly every one, never reaches the grammar: 60 to 64 ns either way, and a body of 50 such chunks 56 to
  59 µs either way, six rounds. **A line with an extension is slower:** `1fa0;name="value"` takes 210 to 214 ns
  against 130 to 136, and a body with one on each of its 50 chunks 66 to 68 µs against 62 to 63. About 25 rule calls
  per extension against 8 calls by hand, which neither defining the classes first nor scanning quoted text by runs
  changed. Kept by Wirth's rule, as extensions are the exceptional case and the frequent one costs nothing, though
  this is the one use outside "within noise" for some inputs: dropping it is reverting one commit.
- **Helpers before the file's own functions.** A loop's helper was compiled as its grammar is read, before the
  file's own definitions exist, so a guard calling one of them went through `fn`; the rule itself, compiled later,
  calls directly. Returning `(package null [] ...)` from the macro would splice the
  helpers into the file as ordinary definitions, compiled in order, and works for files, but `-e` and the REPL
  evaluate only the first form a splice gives, which would drop the rule itself. Rejected.
- **Loops compiled at their first call, kept.** `eval` curries a call to a function not defined yet, and a file's
  definitions get their arities only once the whole file is read, after the macro has run, so a loop called a guard
  written in its own file through `fn`, which also kept it from being inlined. A loop is now a stub that compiles the loop at its first call. JSON numbers below went from 70 to 65 µs,
  a chunk extension from 210 to 200 ns, and the request line to 928 ns against 925 by hand, and 3,725 against
  3,738, eight rounds. A loop saved in an image before its first call compiles in the loaded image.
- **Fail evaluated only on failure, kept.** The parse forms tested the result in a function and so evaluated their
  Fail argument on every call: a lambda, as the HTTP request line passes, was made each time. The test is now in
  the expansion.
- **JSON scalars, rejected.** Numbers as `json.<number>`, optional minus, a required integer, an optional fraction
  and exponent with required digits, in 8 lines against 23, and literals as `"null" := null; "true" := true; "false"
  := false;`, under the arrays, objects and strings written by hand, which carry the depth limit, which a rule cannot
  take as an argument. 200 objects of six members took 141 to 150 µs against 137 to 139, 1,000 numbers 65 to 67
  against 56 to 57, and 900 literals 35 to 37 against 41 to 42, four rounds, with the loops above. Each number pays for
  a parse state and four or five rule calls where the scanner makes two or three. Literals gain from comparing bytes
  where `json.scan-literal` takes the text apart with `pos` and `tlstr`, which the scanner could do by hand; three
  lines saved would not pay for making every JSON user load `lib/grammar.shen`.
- **Binary frame headers, rejected.** `(u16-be Tag) (u32-be N) := [Tag N]` read the header 4.4 times as fast as
  `frame.uint`, 22.5 ns against 100, five rounds of a million. But it saves one line, and the gain comes from reading
  the bytes after one check of the view, where `frame.uint` makes six checked `buffer.u8` calls, which it could avoid
  by hand. Not worth making every framing user load `lib/grammar.shen`. `tools/buffer-parsers.shen` was left as it is:
  it shows the cursor API, and its payload's length is counted by its header, which a rule cannot take as an argument.
- **What those two rejections showed, done by hand, kept.** `json.scan-literal` compares bytes with a list of the
  literal's bytes, where it took the text apart with `pos`, `tlstr` and `string->n` at each byte: 900 literals 31.5
  to 32.0 µs against 39.4 to 40.0, and 200 objects 130 to 134 against 133 to 135, five rounds. `frame.next` keeps the
  raw bytes of the header it makes, and `frame.uint` reads them without a view to check at each byte: reading 100
  frames of 18 bytes from memory, 499 to 509 ns a frame against 595 to 600, five rounds.
- **A parse state passed in, rejected.** A caller that parses often could make one state and pass it to each
  parse, and a new state need not fill its first slot. Neither shows: a 21-byte token took 98 to 99 ns with a new
  state or one passed in, and 99 to 102 with the fill, four rounds. The state is a bump allocation of four words.
- **Small rules compiled in place, kept.** A rule of at most 12 items that does not name itself is compiled into the
  rules read after it, up to three deep, instead of called, and a loop over a byte class tests its first byte in
  place and is called only when it matches, as optional whitespace usually does not. 31 lines. Five rounds each: a
  chunk extension 182 to 187 ns, from 196 to 203, against 131 to 138 by hand; the token loop 102 to 107 ns against 116
  to 117 for 21 bytes, and 993 to 1,011 against 1,168 to 1,192 for 210; the request line level, 913 ns against 911,
  and 3,678 against 3,680. The rejected JSON numbers, remeasured: 58.2 to 58.9 µs against 57.0 to 58.0, where they
  were 17% slower, and 200 objects 139 to 140 against 136 to 139. Still left by hand, as a grammar would make every JSON
  user load `lib/grammar.shen` and need an entry point for a match of a prefix. What remains of the chunk extension's
  cost is its shape: nested optional parts and a recursive rule for quoted text.
- **Byte tables for classes in loops, kept.** By a loop's first call, the functions its classes' guards call exist,
  so it evaluates each guard for all 256 bytes and tests a table of them, embedded in its code. A guard that raises
  stays a test. 15 lines. The token loop, whose guard searches a list for punctuation: 21 bytes 54 to 56 ns against
  113 to 116 by hand, and 210 bytes 429 to 433 against 1,152 to 1,181, five rounds. A chunk extension 139 to 142 ns
  against 130 to 131, and a body with one on each of 50 chunks 62.4 to 63.1 µs against 62.0 to 63.3, four rounds:
  level, where it was 7% slower. Counter names, long, 106 to 108 ns against 116 to 118 before tables. A table cached
  per class would go stale when the class is defined again; each loop makes its own, 256 bytes, once.
- **Rules with parameters, kept.** `(defgrammar (<rule> P...) ...)`, called as the item `(<rule> Arguments...)` or
  from an entry point, as `(grammar.parse (<list> 0) View Fail)`: what a JSON grammar needs for its depth limit, or a
  quoted string for the quote it began with. A rule compiled in place has its parameters renamed and bound to the
  arguments, which are evaluated first, and a loop's helper now takes the bound variables its body uses, which also
  lets a loop's item use a value matched before it. A rule with parameters is not a byte class. 65 lines, which bring
  the macro to 389. Nothing that does not use them changed: the grammar and HTTP suites pass as they were.
- **JSON as a grammar, with parameters, kept.** `json.<value>` takes the depth and its limit, `json.<members>` the
  dictionary of keys seen; arrays and objects are recursive rules, which ten million frames deep showed safe for any
  input under the byte limit. A string without escapes is its own text, `(text json.<raw>)`; one with escapes is
  checked by the grammar and decoded by the scanner's decoder, which now copies the runs between escapes. The escape
  decoder and the UTF-8 width the encoder uses stay by hand. The part the grammar replaced, 97 lines of code, is 68;
  the decoder as a whole 177 to 163. Four alternating rounds, against the scanner of the commit before, in µs:

  | Document | By hand | Grammar |
  | --- | ---: | ---: |
  | 1,000 numbers | 58 to 59 | 49 to 51 |
  | 200 objects of six members | 139 to 143 | 83 to 85 |
  | 900 literals | 34.6 to 35.1 | 20.4 to 21.7 |
  | 500 ASCII strings | 193 to 195 | 46 to 48 |
  | 500 UTF-8 strings | 186 to 190 | 81 to 82 |
  | 500 strings with escapes | 174 to 177 | 163 to 168 |

  Part of this is the shape the grammar made easy, which the scanner could take by hand: strings without escapes
  copied whole, and runs copied between escapes; before the second, strings with escapes took 228 to 230. Byte tables
  and rules compiled in place do the rest. The JSON suites and both 256-case oracles pass unchanged, and 6,000 mutated
  inputs from two seeds, decoded both ways, were accepted alike with equal values. Of the 3,591 rejections, 3.9% name
  a different problem, as the grammar checks escapes before the decoder pairs surrogates, and 9.5% another offset,
  as a require reports where it began: after a bracket for the nesting limit, after a key for a duplicate. Every JSON
  user now loads `lib/grammar.shen` first, which earlier tipped the scalars alone towards rejection.
- **Counter names in the SQLite example, kept.** `counter-app.<counter>`, `/counters/` and a name of letters,
  digits, `-` and `_`, in 4 lines with its caller, replaces 17. Five rounds of a million calls: `/counters/hits` 49
  to 52 ns against 51 to 53, a 25-byte name 98 to 99 against 148 to 150, `/counters/a/b` 44 to 46 against 34 to 36,
  and `/health` 22 against 14 to 15, as each parse makes a state. A first version made a view of the target and took
  78 ns for `/counters/hits` and 50 for `/health`; it parses the string's bytes as a range now. The difference on
  other targets is under 1% of a request, which every request pays once.

### Streaming input: framing against restarting (2026-11-08, M3 Max, macOS arm64)

Before building a parser that can stop at the end of its input and resume, three ways to parse a value that arrives
in pieces were to be compared: frame it, then parse it complete; parse all that has arrived after each piece, until
it parses; or suspend and resume. The first two were timed with `tests/bench/json-streaming.shen`, the JSON grammar
and the scanner it replaced, under a load average of 2.5 to 3.8. The third does not exist, and nothing here asks for it.

| `["a…"]` of 64 KiB, chunks of | Restart: attempts | Bytes decoded | Scanner | Grammar | Frame, then decode |
| --- | ---: | ---: | ---: | ---: | ---: |
| 4,096 bytes | 17 | 0.6 M | 3.1 ms | 3.1 ms | 0.9 ms |
| 256 | 257 | 8.5 M | 33 ms | 33 ms | 0.9 ms |
| 16 | 4,097 | 134 M | 502 ms | 510 ms | 1.0 ms |
| 1 | 65,540 | 2,148 M | 8,040 ms | 8,104 ms | 3.3 ms |

- **Restarting is quadratic,** as expected: a 64 KiB value sent a byte at a time costs 8 s and 2 G bytes of scanning,
  which a client can choose to cause. Framing, a newline here, scans each byte once and decodes once. A 2.9 KB
  document of objects in 16-byte chunks took 4 ms by restarting against 1.2 by framing.
- **Restarting needs "input ended" told from "invalid".** The scanner reports "unexpected end" whenever it reads past
  the end. The grammar reports a require where it began, so a literal cut after `t`, or a `\u` escape cut after two
  digits, reads as invalid, and the restart gave up on the 2.9 KB document fed a byte at a time. A grammar would need
  the furthest position it read to tell them apart, a store on every read.
- **A capture is built where it matches,** before what follows it is checked: each failed attempt built the text of
  the unfinished string, 69 collections against 1 for the scanner, about 2 GB.
- **Kept: framing, then a complete parse,** which every client here already does: HTTP heads and chunk lines, binary
  frames and NDJSON. Suspension is left for a long unframed value, which no client has.
- **Captures built at the end, kept,** as that third finding suggested. A `text` or `span` capture that no later item
  names is bound at the rule's end, after its guard unless the guard names it, so an alternative that fails after it
  does not build it. 24 lines, bringing the macro to 413. The restart above made 2 collections instead of 69, and in an
  ordinary parse a JSON string with escapes no longer builds the text before its first escape, as the first
  alternative did: 500 such strings 158 to 160 µs against 162 to 164, four rounds; the other documents did not move.

### Reading as input arrives (2026-11-08, M3 Max, macOS arm64, against framing and restarting)

`(grammar.read <rule> Reader Fail)` parses a value from a reader as its bytes arrive, without a frame and without
parsing again from the start, and `json.read` reads JSON values that way.

- **Suspension is the reader's wait.** A bounds check that finds the end of what has arrived fills the reader, which
  waits under its deadline, and the parse goes on where it was; its state is its own call stack. A server gives each
  connection a task already, so blocking that task is the suspension. One task driving many parses would need
  continuations captured, which this does not do.
- **In place, in the reader's buffer.** `io.window` moves the queue to the start of the buffer once; fills only append,
  as nothing is consumed until the value is complete, so positions stay valid, nothing is copied, a value is bounded by
  the reader's capacity, and bytes read ahead stay in the queue for the next read.
- **A second variant of each rule, rewritten from the first** at its first streaming call: each `(< P End)` compares
  with the end of what has arrived, in a record the rule gets as its end, and fills on the path where it fails; calls go
  to streaming variants, and spans copy. Complete parsing is unchanged, and a program that never streams compiles
  nothing more. 75 lines, bringing the macro to 488, with `<end>`, an item that matches at the end of the input.
- **"Input ended" is exact here:** a parse that read into the end, with the reader at EOF, could have matched with
  more, whichever rule failed. A first version used the grammar's message unless the failing require began at the end,
  and so called `tru` an invalid literal.
- **Speed,** `tests/bench/json-streaming.shen`, every strategy through the same reader, warmed, three runs each,
  under a load of 1.8 to 2.2; restarting from the comparison above:

  | Input, chunk size | Restart | Frame, then decode | Read in place |
  | --- | ---: | ---: | ---: |
  | 64 KiB string, 4,096 bytes | 3.5 ms | 0.3 ms | 0.1 ms |
  | 64 KiB string, 256 | 35 ms | 1.6 to 1.9 ms | 1.4 to 1.5 ms |
  | 64 KiB string, 16 | 525 ms | 11.9 ms | 6.8 to 7.0 ms |
  | 64 KiB string, 1 | 8.0 s | 173 to 184 ms | 85 ms |
  | 28.8 KB of objects, 16 | | 2.9 to 3.0 ms | 1.0 ms |
  | 28.8 KB of objects, 1 | | 45 to 46 ms | 23 ms |

  Reading in place scans each byte once and copies nothing; framing scans for the newline, copies into a builder and
  decodes. The first streaming read of a grammar compiles its variants, about 2 ms for JSON, which an unwarmed first run
  showed.
- **Found on the way: each read allocates a scratch as large as the reader's free space,** up to the endpoint's bound,
  which a backend fills and the reader copies in. With small deliveries this dominates: a byte at a time made 72
  collections in 85 ms, and 2,014 in 2.25 s with an endpoint bound of 1 MiB. Framing pays it too. Not changed here,
  but in "Read chunks kept by the endpoint" below.
- **Checked:** every chunk size from 1 to the whole of a 250-byte stream of thirteen documents gives the complete
  decoder's values; the remainder after a value, eof, errors at their stream offsets, capacity, a reader's error with
  nothing consumed, arguments to the entry rule, a rule defined again, and spans that outlive the reader's buffer.
- **The HTTP head, read in place, kept.** `http.<head>`, the request line, the fields as a grammar and the blank line,
  each line within 8,192 bytes through a new item, `(at P)`, that binds a position, and at most 100 fields through a
  count parameter, is read by `http.read-request` within the head limit (`grammar.read-within`). The framer scanned
  every byte for CRLFCRLF and copied the head twice, and the parser scanned it again; this reads each byte once. The
  server uses it when the head limit fits its read buffer, 16 KiB both by default, and frames as before otherwise, as a
  socket bounds a reader at 64 KiB. Three runs, through the same reader, load 3.4, framing then parsing against reading
  in place: a three-field head 4.4 to 4.7 µs against 2.7 to 2.9, and a browser's eleven fields 10.0 to 10.7 against 5.5
  to 5.8, whole; in 16-byte chunks 7.7 to 8.3 against 5.4 to 5.8, and 44 to 46 against 32 to 35; a byte at a time 75 to
  80 against 60 to 67, and 553 to 586 against 439 to 474. The field grammar, rejected for a framed head, wins here, as
  the framer had already read every byte of a value.
- **Compiled before the deadline.** The listener's saved image, under GC stress, failed at its first request: the head
  grammar's streaming variants compiled at that request, inside its 5 s head deadline, and compiling with a collection
  at every allocation took longer. `grammar.prepare` compiles a rule's variant and every one it calls ahead; the server
  calls it as a connection starts, before its deadline, and `grammar.read` before it reads. A real server's first
  request no longer pays the compiling either. That still compiled them in the test, at its first connection, under
  GC stress: 5.5 minutes for a test that took seconds. `http.listen` now prepares them too, so a saved image holds
  them: `make test-http` took 1 minute 37 s under a load of 4.3, from over 7 minutes.
- **Same answers:** 44 heads from the request tests, at chunks of 1, 3 and 1,000 bytes, give `http.parse-request`'s
  status and request and leave the same bytes unread; with eof, a cut head, the head limit, a 414 and a 431, 137 checks
  in `tests/http_read.shen`. Messages for malformed line endings may differ, all 400. The macro is 509 lines.
- **2026-11-10, seven found by a review of the grammar and JSON libraries,** each with a check that failed before:
  - A read that met the limit or a reader's failure where a repetition or an option would have gone on returned the
    shorter match, as the result looked at the parse before at why the fill stopped: `123` within a limit of 2 gave
    `12`. The reason now comes first. So the limit counts the bytes a parse looks at: a number of exactly the limit
    needs one more, and `tests/grammar_typed.shen` had expected `[1 22]` from `1 22 333` within 4.
  - JSON's `<utf8>` read a sequence's bytes before checking its first, so the closing quote of a string asked for a
    byte after it, and a read of `"x"` from an open connection waited. The first byte is now checked in a `(where)`
    item, and the rest in a rule of its own, so both stay small enough to compile in place. Decoding 2,000 strings,
    three alternating runs each against the commit before under a load of 2.5, M3 Max: ASCII 236 µs to 214, with
    escapes 271 to 245, two-letter strings 92 to 72, mixed UTF-8 331 to 300 and CJK 432 to 384, as the closing quote
    fails one guard where it went through the three alternatives.
  - A capture left for the end of an alternative was bound around it, so it hid a later plain match of the same rule;
    such a match now drops it. `(+ X)` became `X (* X)`, whose first `X` bound a value named before it; it now
    binds nothing, as the loop does.
  - `grammar.prepare` stops at a variant compiled for its rule's current definition, so a callee defined again kept
    its old variant, which the caller's calls by name. `defgrammar` now turns a rule's variant back into a stub.
  - A `require` checks its literal bytes one at a time, and a bounds check in it that fails reports the end, as the
    guide says; JSON's `tr` now says "unexpected end" rather than "invalid literal".
  - In a read, a span is a copy, so the decoder reported a bad surrogate at its offset in the copy. `(at P)` now
    gives the position in the stream when reading, which costs plain parsing nothing, as a macro takes the stream
    part away, and the JSON string passes it to the decoder.

### Read chunks kept by the endpoint (2026-11-08, M3 Max, macOS arm64, against a fresh chunk per read)

Each read gave the backend a fresh chunk as large as the reader's free space, up to the endpoint's bound, and copied
what it returned into the reader: a 92-byte packet into a 16 KiB reader allocated and zeroed 16 KiB, and into a
64 KiB one 64 KiB.

- **The endpoint keeps its chunks.** A reader asks for its whole free space: the same size read after read while it
  keeps up, which now gets the largest chunk asked for, kept by the endpoint. While it waits for more of a value, its
  free space shrinks with each read, and a chunk of that exact size would be new every time, so those reads get the
  largest power of two below it, kept apart: two chunks at most, at most one and a half times the reader's size, and
  each read at least half as large as it was. The backend contract said the chunk was fresh; now it is lent again,
  which every backend here allowed, as none keeps it. 14 lines in `lib/io.shen`.
- **Not done: reading straight into the reader's buffer,** which would save the copy too. A backend takes raw bytes
  from offset zero, so it would need an offset in every backend's signature, or the reader's own storage lent while
  its queue is empty, which a backend that kept it could write into later. The copy is the small part.
- **Speed,** three runs each, under a load of 2.0 to 2.5. Packets of one size, one per read, 100,000 of them, over an
  endpoint bounded at 64 KiB, and the JSON cases of `tests/bench/json-streaming.shen`:

  | Case | Fresh chunk | Kept chunk |
  | --- | ---: | ---: |
  | 92-byte packets into 16 KiB, `io.read-chunk` | 0.89 to 0.93 µs | 0.29 µs |
  | 486-byte packets into 16 KiB | 0.90 to 0.97 µs | 0.30 µs |
  | 92-byte packets into 64 KiB | 2.29 to 2.38 µs | 0.27 to 0.28 µs |
  | A three-field head, `http.read-request` | 2.07 to 2.14 µs | 1.42 to 1.43 µs |
  | A browser's head, 486 bytes | 4.45 to 4.54 µs | 3.83 to 3.85 µs |
  | 64 KiB JSON string a byte at a time, read in place | 88 to 89 ms | 13.0 to 13.6 ms |
  | The same, framed | 172 to 174 ms | 29.5 ms |
  | 64 KiB JSON string in 16-byte chunks, read in place | 7.1 to 7.3 ms | 0.9 ms |
  | The same, framed | 12.3 to 12.6 ms | 2.0 ms |
  | 28.8 KB of objects in 16-byte chunks, read in place / framed | 0.6 / 1.1 ms | 0.3 to 0.4 / 0.7 to 0.8 ms |

  The packet runs made 466 collections, 33% of the CPU, and now 23, 3.4%. Kept chunks alone left reading in place at
  89 ms a byte at a time, slower than framing's 29: the powers of two brought it to 13. Reading in place stays ahead
  of framing at every chunk size.

### Library implementations checked with their types (2026-11-18, Apple M3 Max, macOS arm64)

Across the migration, inline signatures and typed records replaced trusted declarations above the native and
dynamic boundaries. Private match rules stayed out of client search. Standalone declarations fell from 337 after
the first batch to 187. Of those, 39 cover primitives, generated endpoint accessors and foreign bindings. The
remaining bodies could not be checked against the existing signatures without more changes. That includes 55
numeric wrappers and `json.integer`, which reached the default inference limit.

- **State and cleanup.** HTTP metadata distinguishes unknown lengths and unread bodies from empty ones. Buffered
  readers keep a timeout until queued bytes have been consumed, then permit a retry. Buffered writers preserve
  the progress on a failed flush through close. A file scope dispatches on the open result directly, avoiding
  a continuation allocation between opening the file and entering the scope. Process children keep their
  streams, handle, status and cached close result in named fields.
- **Typechecking.** Each batch held its client inference counts. Representative counts at the time were 12,793
  for grammar, 7,166 for HTTP requests, 3,652 for HTTP streams and 11,879 for process. Checking implementations
  costs inferences at load time, including 19,563 for the buffered reader, 6,886 for the writer, 18,693 for the
  head reader, 45,400 for response metadata before the shared response struct, and 49,720 for filesystem
  operations with directories. Later batches held whole-process grammar and HTTP loads near 63.5 and 59.8 ms.
  Loading `process/io` rose from 86.73 to 92.63 ms (15 alternating runs).
- **Kept faster paths.** Medians of seven alternating runs on one executable and native adapter where used.
  The head scanner's 8,000 captures took 29.1 to 23.4 ms at 1,024 bytes per chunk and 66.3 to 61.9 at 32 bytes.
  A per-byte transition helper was slower at 38.3 and 76.3 ms. A writer's 80,000 small writes were about even
  at 221 to 225 ms. Compacting took 231. Tree-sitter's typed tables cached row counts and reduced node/capture
  scans from 9.35/2.94 ms to 7.02/2.16. Recomputing counts took 11.13/3.56. curl's 300,000 header lookups
  dropped from 28.86 to 27.14 ms by writing only bytes that need folding. Filesystem, deadline, array and
  process timings were close to their preceding batches.
- **Set aside.** A typed JSON grammar met circular value dependencies. A token-only version passed the JSON
  suite but added signatures and increased 200,000 token validations from 15.13 to 16.18 ms. Checking array
  element access through byte conversions lost indexed word operations and took the float dot product from
  7.4 to 13.4 ms. The checked HTTP encoder and token scanner were slower on the short response workload.
  Typing the source lifecycle passed streaming checks but increased 160,000 one-chunk sends from 271.5 to
  279.8 ms and 40,000 eight-chunk sends from 184.2 to 192.3. A list of a child's three endpoints increased
  lookup time from 15.73 to 21.22 ms.


### Typed grammars (2026-11-08, M3 Max, macOS arm64, against the same grammar untyped)

A rule takes a signature after its name, as a `defcc` rule does: `{==> Value}`, or `{T1 --> T2 ==> Value}` with
parameters. Under `(tc +)` each alternative is checked: its value has the value's type, guards are booleans, messages
strings, and arguments to a typed rule's parameters have their types; bytes, `(at P)` and binary fields are numbers,
`(text <r>)` a string, `(span <r>)` a `buffer.view`, and a typed rule's value has its type.

- **Checked as the clauses of a function, not as the rule.** `defcc` types its generated function, whose input and
  value are a pair. A grammar rule's value goes through one state record for every rule, so its function cannot be
  typed. Each typed rule instead gives the loader `<rule>.types`, a function of everything its alternatives name,
  with one clause per alternative, whose body checks the guards, messages and arguments and gives the value. A
  first version annotated a lambda per alternative with `(type ...)`, and its errors said only `type error`; as
  clauses they say `type error in rule 2 of <rule>.types`, as `defcc`'s do.
- **Every rule is a stub under `(tc +)`.** The loader refuses a `define` without a signature, so under `(tc +)` a
  rule is defined as a stub when it is read and compiled at its first call, as loops already were. This also lets
  untyped grammars load under `(tc +)` at all. Under `(tc -)` a signature changes nothing in how a rule runs.
- **Typed clients.** The signature declares `<rule>.parse` and `<rule>.match?`, defined from the same code that
  `grammar.parse` and `grammar.match?` expand to, and under `(tc +)` those two expand to them for a typed rule.
  `grammar.read` stays untyped: its results mix values with `[eof]` and errors.
- **Speed unchanged:** 3,000 parses of a list of 1,000 numbers took 114 to 118 ms, three runs of three under a load of
  2.3, untyped, typed under `(tc -)` through `grammar.parse` and through `<rule>.parse`, and typed under `(tc +)`,
  where each rule was compiled at its first call.
- **Size:** 98 lines, bringing the macro to 607, with untyped grammars under `(tc +)`. A first version, with messages
  that repeated the signature and split it by groups of tokens, took 124.
- **Checked:** `tests/grammar_typed.shen`, 13 checks of typed rules from typed code, and `tests/grammar_typed.sh`,
  14 grammars and clients refused with the message expected, and a typed file's rules read from a reader under
  `(tc -)`.
- **Reads typed too,** the same day: `(grammar.read-result A)`, `[ok A]`, `[eof]` or `[error io.error]`, as `io.shen`
  types its results, and a third client, `<rule>.read`, which `grammar.read` and `grammar.read-within` of a typed rule
  expand to under `(tc +)`. `json.read` is declared with it, and so is `http.read-request`, whose outcomes are the same. On the way, `grammar.read`'s expansion evaluated its
  reader twice, once for the window's size; it binds it first now. 17 lines, 18 typed checks, and a read used at the
  wrong type refused.
- **2026-11-10, eight found by a review of the libraries' types,** each a typed program that loaded and went wrong,
  or a correct one refused:
  - Six rules went both ways with a variable as their conclusion, `S : string` with `S : value` in JSON, and an
    option of one kind with one of another in HTTP, so any `json.value` passed for a string and a listener option
    for a response one. They go one way now; no typed code here used the other. Typed code takes a JSON string or
    array apart with `json.string` and `json.array` instead, which check it. The listener's `[error E]` went one way
    and had premises, so a client could not take `E` out; it goes both ways, which is sound for a constructor.
  - A foreign function defined again kept the type of its definition before, when the new one gave none: `destroy`,
    which removes only the type, now runs then, and for `define-foreign-procedure`.
  - The socket calls had no types, so typed code could not make the integer `io.socket` takes. Ten are declared;
    `recv` and `recv-into` stay out, as a buffer has no Shen type.
  - Grammars: a byte with a parameter's name hid the argument, and the check gave it the parameter's type; an item
    that binds a parameter's name is refused, typed or not. The arguments a typed rule gave a rule defined after it
    went unchecked, as its signature was not known yet; as a file is read whole before it is checked, the check is
    made all the same, against the `.match?` that rule's signature declares, so that rule must be typed. A typed
    rule is compiled at its first call, so a variable only another alternative bound loaded and failed there; its
    definition and every loop's are now compiled to KL, not run, when made, which the kernel checks as it checks a
    definition. Loading JSON and the HTTP libraries took 104 ms against 104, ten runs in three alternating rounds.
  - Refusals are tested by `tests/refused.sh`, which loads each case under `(tc +)` and passes only on a type error,
    so that an error at run time cannot pass for one.

### Shen features in the SQLite example (2026-11-08, M3 Max, macOS arm64)

A read of the libraries and the example found code that reads like Scheme or ML: index loops, records reached by slot
number, and `[ok ...]`/`[error ...]` unpacked by hand. A feature was used only where it made the code shorter, safer
or faster, starting with the example.

- **Routes as pattern matching, kept.** `counter-app.<resource>` decodes a target into `[health]`, `[counters]`,
  `[export]`, `[counter Name]` or `[]`, and `counter-app.serve` has one clause for each method on each resource, with
  HEAD as GET. Routing was spread over `counter-app.route`, `counter-app.counter`, `counter-app.handle` and
  `counter-app.name`; the API is now one table. 234 lines of code to 231, and a counter's target is decoded once per
  request where it was decoded twice. Its test now asks `counter-app.resource` for the invalid names.
- **A result binding, `let-ok`, not applied to the example:** it has no chain of results to bind; its `[ok]` and
  `[error]` dispatch on what a wait or a cleanup gave, once each. The chains are in the HTTP and I/O libraries.
- **`io.let-ok` in the libraries, kept** (later the same day). `(io.let-ok X Result ... Body)` binds each X to the value
  of an `[ok X]` result and returns the first other result as it is. In the socket and file endpoints, the head reader,
  response output, the connection driver and request bodies, 17 functions existed only to pass `[error Error]` on to
  the step after; they fold into their callers. 2,233 lines of code to 2,171 across the seven files, with the macro 8 of
  them. Steps that add progress to an error, or tell `[eof]` apart, keep their functions. Five alternating rounds: a 1
  KiB response sent to memory 1,436 to 1,456 ns either way, and a chunked body of 50 chunks 56.0 to 57.7 µs against 56.3
  to 57.0. The I/O and HTTP suites and their wire tests pass unchanged.
- **A resource scope, `with`, not applied:** `counter-app.with-db` already is one, as a function that takes a lambda,
  and a macro would add the same cleanup and more code. The export's database lives until its stream closes, which a
  scope cannot express.
- **Named record fields, not applied:** the example has one record, the export's four slots, which a comment names.
  A macro would add more than it removed.
- **Types for protocol state, not applied:** the order was to add them where a mistake they prevent had been made or
  nearly made, and neither the log nor the history has one; the libraries refuse a body read twice, a read in
  flight and a closed connection at run time.
- **Datalog as a query layer and code from specifications, not applied:** the example has no recursive query, and
  there is no schema to generate from.

### Bounded NDJSON batches and HTTP reader sizes (2026-11-07, M3 Max, macOS arm64)

Compared the existing one-row NDJSON source with a bounded batch producer, using the same executable,
100 SQLite counters, own-I/O connection path and 64 KiB reader for both arms. Three three-second rounds,
reversing case order in alternate rounds, after application warm-up; clients checked every completed
export. Production now retains one encoded row plus at most 16 KiB of output, additionally capped by
the sender's Maximum. It fills across row/newline boundaries, checks the deadline during construction,
remembers query exhaustion and never steps the statement again after EOF. HEAD and all cleanup paths
keep their existing rules. Invalid later rows or expiry can fail the first batch before output.

| Persistent export clients | One-row requests/s | Batched requests/s | p95 before / after, ms |
| --- | ---: | ---: | ---: |
| 1 | 1547 | 2168 | 0.672 / 0.487 |
| 8 | 900 | 1636 | 9.972 / 5.918 |

That is 40% and 82% more completed exports. The ordinary 100 short rows now fit in one data chunk,
instead of 100. Long rows still cross batch boundaries without losing UTF-8 bytes or newlines. No whole
query result list is collected. The prepared statement and database stay owned by the response source.

Separately compared 4/8/16/64 KiB readers through the new numeric `read-buffer-size` option, again three
alternating rounds. Eight clients measured 1 KiB GETs and 128 KiB binary POST/echo bodies with a 6 KiB
header, verifying every byte. Payload throughput below counts the body once per echo transaction.

| Reader, KiB | Fixed GET requests/s | Binary echo, MiB/s | Idle live input per connection, KiB |
| --- | ---: | ---: | ---: |
| 4 | 39502 | 702.6 | 9.2 |
| 8 | 39329 | 763.7 | 17.2 |
| 16 | 38528 | 792.5 | 33.2 |
| 64 | 35660 | 794.1 | 129.2 |

Selected 16 KiB: about 74% less idle input memory and 8% more fixed GET throughput, with binary echo
within 0.2% of 64 KiB here. The smaller capacities save more memory but cost bulk throughput. General
I/O reader defaults and HTTP head/body limits are unchanged. Larger messages span refills; one reader
still preserves pipelined input. Valid capacities are 1..65536, checked before socket adoption/bind.

Each size's 64-idle-peer hold returned exactly to its own live-heap baseline after drain/GC; every export
and body-throughput trial did too. The same runtime binary served all arms. Earlier attempts refused
host load above the guard; this recording began at one-minute load 2.99 and ended at 4.75, including its
own client/server work. No test suite ran during timing. These short macOS loopback comparisons do not
establish cross-platform or deployment capacity. Baseline source snapshots and hashes pin the comparison.

The required fast tier passes, including 634 HTTP checks. New cases cover one-byte and larger input
readers, coalesced chunked/persistent requests, invalid options, typed clients, export bounds down to one
byte, empty/limited queries, HEAD, invalid rows, deadlines, cleanup and every-allocation GC. Independent
HTTP/SQLite clients also check full 16 KiB batches split through long UTF-8 names, persistent reuse,
concurrent updates and shutdown. An intentional close with unread pipelined native input can reset the
peer and lose a queued response; small-reader fixtures separate that documented best-effort rejection
case from complete-input pipeline delivery. No runtime change or native adapter was needed.

### Persistent HTTP throughput and slow-client retention (2026-11-07, M3 Max, macOS arm64)

Measured the existing HTTP libraries without changing their implementation. Same-host Python asyncio
clients, three rounds of three-second intervals after warm-up, reversing case order in alternate rounds.
Every completed response was checked. The fixed route serves 1 KiB; the SQLite example has 100 seeded
counters and retains its per-request database/statement work. Medians below; p95 is the median of each
round's p95, including connection setup when closing each request. No request pipelining in these timings.

| Response / connection policy | Clients | Requests/s | p95, ms |
| --- | ---: | ---: | ---: |
| 1 KiB fixed, persistent | 1 | 15721 | 0.069 |
| 1 KiB fixed, close each | 1 | 4923 | 0.172 |
| 1 KiB fixed, persistent | 8 | 35626 | 0.224 |
| 1 KiB fixed, close each | 8 | 11912 | 0.734 |
| SQLite one counter, persistent | 1 / 8 | 7526 / 9210 | 0.148 / 1.009 |
| SQLite 100-row JSON list, persistent | 1 / 8 | 3324 / 2022 | 0.326 / 4.924 |
| SQLite 100-row NDJSON, persistent | 1 / 8 | 1548 / 894 | 0.665 / 10.118 |

Reuse gives 3.19 and 2.99 times the fixed-response throughput. The eight-client persistent trials range
35163..35669 requests/s, using about 1.12 server CPU cores and 0.67 client cores. List/export throughput
falls at eight clients; NDJSON performs one JSON/source/framing/write path per row. These measurements
do not isolate a single cause. Bounded row batching is a better next experiment than replacing readiness
or the scheduler. The unchanged executable was used throughout. Load began at 2.44 and ended at 3.89 on
this 16-core host, including the benchmark's own work. These short loopback results are not network or
production capacity claims; longer runs and Linux/Windows remain unmeasured.

A separate listener provided measurement control. A benchmark-only C procedure invoked the runtime's
post-collection census; RSS and CPU came from macOS libproc, with Mach CPU ticks converted through the
host timebase. Census/control work stayed outside throughput timing. All limits were explicit: 64 admitted
connections, 1000000 requests each, 30 s idle/write budgets, 300 s connection lifetime, 16 KiB producer
chunks and 128 MiB output-body bound. This raised the ordinary budgets for measurement, rather than
measuring accidental idle expiry. Slow readers used 8 KiB receive buffers and consumed 256 wire bytes per
50 ms, pausing client transport read-ahead. Each hold lasted three seconds before disconnect and drain.

| Held workload | Connections | Post-GC live heap, MiB | After drain, MiB |
| --- | ---: | ---: | ---: |
| No peers | 0 | 2.915 | 2.915 |
| Idle persistent | 16 / 64 | 4.934 / 10.989 | 2.915 |
| Slow streaming, 8 MiB source each | 16 / 64 | 4.759 / 10.239 | 2.915 |
| Slow streaming, 64 MiB source each | 64 | 10.158 | 2.915 |
| Slow fixed, 8 MiB body each | 16 | 132.939 | 2.915 |

All throughput and held workloads returned exactly to their own live-heap baseline after drain and GC.
Five repeated 64-peer idle/stream holds accumulated no reachable request/source state. Streaming memory
stayed near 10.2 MiB for 64 clients when configured total payload rose from 8 to 64 MiB each. Production
stopped at roughly 0.5..0.6 MiB per client in these socket/window conditions, so the full source was not
prefetched. Kernel socket queues are outside these heap/RSS figures. Idle input costs about 129.2 KiB per
connection: a 64 KiB reader and its pending 64 KiB scratch, plus state. The 64 idle peers consumed median
0.178 s CPU per three-second hold, against 0.009 s with none, about 6% of one core.

RSS did not return to startup size. A further 20 idle and 20 streamed waves returned to the same heap
baseline every time, with five file descriptors after drain and all 1280 stream sources closed once.
Native malloc in-use stayed around 2.3..2.5 MiB; RSS settled around 81 MiB idle and 102..103 MiB streamed.
The heap keeps its grown capacity, and native allocation/thread caches also contribute to resident size.
Three fixed-body waves left 313 MiB RSS with only 2.917 MiB live heap; after an explicit allocator-pressure
probe and another census, RSS was 56.6 MiB. The pressure API reported zero released bytes, so the evidence
is the observed RSS change, not its byte return. No runtime trimming change follows from this experiment.
The tests found no accumulating reachable HTTP state; they do not exclude every native leak or workload.

Healthy one-client fixed traffic measured 15710 requests/s alone, 15668 with 16 slow streams and 15779
with 48, all with p95 about 0.068 ms while admission slots remained available. At the full 64-peer cap,
a healthy connection stayed queued: releasing one slot after 0.5 s allowed completion at 0.516 s. With a
separate two-second write budget, all 16 slow sources closed after 2.000..2.001 s from source creation;
live heap returned to baseline while clients were still open. This is an observed cleanup bound under the
measured scheduling conditions, not a real-time guarantee.

Next experiments: batch NDJSON rows within the existing chunk bound; compare smaller HTTP reader
capacities before changing defaults; repeat on other platforms and with a separate load generator.
The current required fast tier, raw-record invariants and publication scan pass.

### Shared HTTP response metadata (2026-11-18, Apple M3 Max, macOS arm64, against the preceding commit)

A response has one struct for status, ordered fields, its body and the close flag. The body holds a
buffer view directly or a stream body that pairs framing with its source. Adding a Date field and
forcing connection close both preserve the body as-is. The encoder and sender handle the body kind.
Both public constructors keep their signatures, and the representation's typing rules stay private.

Seven alternating runs of 160,000 responses each took a median of 106.5 to 105.2 ms for buffered
construction, close-after and encoding, and 271.0 to 271.7 ms for streamed construction, close-after
and writing a single chunk to a buffer. Typed request and stream clients still cost 7,146 and
3,640 inferences, respectively.

### Streaming responses and persistent HTTP connections (2026-11-07, M3 Max, macOS arm64)

Compared with the preceding complete-body, one-response connection path, responses can now pull bounded
chunks from a single-use Shen source. Explicit lengths require exact completion; unknown lengths use
chunked framing and emit the terminal chunk only on successful EOF. Header validation and one primed
chunk precede output. Short writes drain before another producer call, and one write deadline covers
production and output. Sources close exactly once on every path; cleanup failures retain prior errors.
HEAD/bodyless responses close without pulling, and saved sources never replay captured resources.

The listener retains one input reader per connection and dispatches complete requests sequentially,
including pipelined bytes. Request count, idle time and total lifetime are bounded. `deadline.within`
caps phase budgets without renewing the connection budget. The one-request helper remains available.
Any malformed body or failed output ends reuse; idle expiry sends no speculative response. Shutdown
observes idle workers in bounded waits, lets active responses finish during grace and cancels remaining
socket work. Statistics still count connections. All code stays in optional Shen libraries, over our
own I/O and existing threads/FFI; no runtime or native parser adapter was added.

The counter application streams up to 100 SQLite rows as NDJSON, retaining one encoded row and closing
its statement/database on HEAD, completion and failure. Slow exports can hold a read lock until their
write budget is observed; this example does not introduce WAL or pagination. An independent HTTP/SQLite
run verified streamed exports, repeated fixed/HEAD/chunked replies on one socket, 32 atomic increments,
persistence and shutdown with stalled request bodies. A separate wire client checked pipeline boundaries,
request/idle caps, application close policy, producer failure, timeout truncation and exactly-once cleanup.
These are correctness checks, not throughput or allocation comparisons.

The required fast tier passes, including 596 HTTP checks and injected-clock phase-cap cases. Coverage
includes managed short writes, early/late length errors, byte/chunk limits, cleanup errors, typed clients,
stale images, every-allocation GC, native pipelines and controlled shutdown. The guide, dedicated
streaming reference, server references and runnable examples were rendered and checked. Cross-platform
execution remains CI's responsibility; no new platform ABI or instruction was introduced.

### JSON literal inference (2026-11-19, Apple M3 Max, macOS arm64)

Bare Booleans, null and empty objects gained a second type while their bindings were open, multiplying the
combinations a later JSON object had to check. Booleans widen where `json.value` is expected. Bare null and
`[object]` use the same expected type, with `json.from-null` and `json.empty-object` for early bindings.
Nonempty object construction and member-list patterns retain their inference rules.

With the same executable, resetting the count after loading `json`:

| Workload | Before | After |
| --- | ---: | ---: |
| 4 Boolean fields | 46,980 | 3,361 |
| 6 Boolean fields | 265,592 | 5,661 |
| 8 Boolean fields | Limit | 8,561 |
| 12 Boolean fields | Limit | 16,161 |
| 2 null fields | 7,488 | 1,163 |
| 4 null fields | 54,214 | 1,941 |
| 8 null fields | Limit | 4,025 |
| 16 null fields | Limit | 10,305 |
| Rejected chain with 12 bare nulls | Limit | 33,019 |
| 4 empty object fields | 59,382 | 1,941 |
| 6 empty object fields | 337,029 | 2,895 |
| 8 empty object fields | Limit | 4,025 |
| 16 empty object fields | Limit | 10,305 |
| Rejected chain with 12 bare empty objects | Limit | 38,497 |

The successful null and empty-object counts use the typed constructors. The JSON tests round-trip eight-field
objects and cover direct literals and object and null patterns. The growth test checks both rejected chains.
Eight nonempty object fields still took 13,049 inferences after guarding the empty literal.

### JSON values and chunked HTTP bodies (2026-11-07, M3 Max, macOS arm64)

- Promoted the complete-input JSON decoder to `lib/json.shen` and made the earlier example delegate to
  it. Added encoding, typed values, strict UTF-8/escape checks, ordered objects, duplicate-key rejection,
  explicit byte/depth bounds and exact integer conversion. Numbers retain their original tokens, including
  large values, negative zero and exponents, with no Shen-reader or implicit real conversion. The encoder
  also validates native-number output and refuses non-finite values and malformed value structures.
- Added a managed buffer builder with geometric capacity growth under a byte limit. Append copies its
  source; finish transfers storage and seals the builder. It serves JSON output and chunked bodies without
  repeated prefix concatenation. An image test exposed a Shen-specific tag mistake: a vector whose first
  field names a bound function uses it as a printer. The builder now uses a separate unbound record tag.
- HTTP accepts a single chunked coding, rejects CL/TE ambiguity, duplicate/reordered chunked coding and
  unsupported combinations, checks hex sizes before multiplication/allocation, validates token/quoted
  extensions and stores trailers separately. Protected or hop-by-hop nominated trailers are rejected.
  Decoded bytes, size lines, metadata and trailers have independent limits; one body deadline spans them.
  Failure remains terminal, preserves decoded progress/native details and releases accumulated payload.
- `io.peek-up-to` waits for availability and bounds the owned span it copies. Short chunk-size lines can
  inspect 64 bytes instead of copying the whole queued body or waiting for a full lookahead buffer.
  Bounded request bodies still finish in memory; streaming request/response APIs remain separate work.
- The SQLite example now uses the public JSON encoder throughout and accepts bounded JSON PUT bodies
  over fixed or chunked framing. It validates the media type, one integer field and its application range,
  uses parameterized transactional writes, and keeps malformed input from changing stored values.
- All 88 JSON checks and 497 HTTP checks pass, including typed builders/options, foreign storage, partial
  native failures, every small transport split, metadata limits, native loopback, images and GC before
  every allocation. The full fast tier passes. Independent checks cover 256 JSON decode/encode cases with
  number/string distinctions, the earlier 256-case example oracle, 32 HTTP wire cases including a chunk
  larger than the reader buffer, and JSON updates, persistence and concurrent SQLite operations.
- JSON has its own rendered reference linked from the guide; the HTTP, buffer and I/O references and
  application instructions describe the new contracts. Twelve documentation examples, the example launch
  and seven curl commands, rendered links and publication checks pass. This adds no runtime or C code
  and makes no comparative performance claim.

### Bounded HTTP admission, shutdown and a SQLite application (2026-11-07, M3 Max, macOS arm64)

- Added `lib/http-listener.shen` above the one-request handler: one supervisor owns the listener and
  registry, a configurable cap bounds workers, and each worker publishes one completion after cleanup.
  Admission waits in the existing OS backlog when full. Immutable snapshots retain aggregate counts,
  without keeping a growing history of completed connections. No runtime primitive or C adapter was added.
- Shutdown closes the listener, drains within one absolute grace budget, then flags remaining socket
  operations for cancellation. The endpoint owner closes its descriptor after returning from poll, so
  another task cannot close and reuse it during a native wait. Partial progress survives cancellation;
  replacing a deadline does not clear the cancellation flag. Supervisor waits use native sleep/poll
  intervals, with no spinning, channel, general task framework or new synchronization ABI.
- `http.wait` has its own bounded budget and reports pending work honestly. A handler or foreign call
  can outlive grace; it finishes cooperatively before worker completion. The runtime's catchable interrupt
  belongs to the REPL, while scripts terminate on SIGINT, so the runnable application uses an explicit
  local shutdown command. Signal-driven graceful shutdown remains separate work.
- `example-apps/sqlite-http/` is a persistent JSON counter API using public libraries, parameterized SQL,
  one SQLite connection per request worker and transactions for atomic increments. It has a quiet source
  loader, bounded lists/bodies, HEAD/method rules, database cleanup and a local POST shutdown endpoint.
  Application routing/schema/lifecycle stay in the example, with reusable admission in the library.
- All 64 new checks pass: 41 listener/cancellation/failure cases, a typed client, 20 application/rollback
  checks and 2 image/GC checks. The expanded test-http has 311 checks and the full fast tier passes.
  The independent Python HTTP/SQLite test verifies routes, 32 concurrent increments without lost updates,
  persistence across restart, a stalled body during stop and the real CLI's shutdown command. This is
  correctness evidence, without a comparative throughput claim. CI inherits these cases through test-http.
- The bounded-server API has its own rendered page linked from the guide; the application has launch,
  route and test instructions beside its source. Documentation examples, links and publication checks pass.

### Complete HTTP requests, bounded bodies and responses (2026-11-07, M3 Max, macOS arm64)

- Added `lib/http-request.shen` for a strict HTTP/1.1 origin-form/OPTIONS-star subset: owned metadata,
  ordered repeated fields, exactly one valid Host, bounded decimal Content-Length and explicit rejection
  of duplicate lengths, transfer coding, expectations, upgrades and ambiguous framing. Header limits
  include line lengths/counts. Body readers fill one bounded allocation and return a new complete request,
  preserving unread suffixes and remembering failure rather than restarting a partial protocol body.
- The largest fixnum exposed overflow in the kernel mod helper used to derive decimal bounds: it doubles
  a divisor past that range. The parser splits the rare large-bound calculation at 2^60, then checks each
  digit before multiplying. Max-length metadata and the immediately larger value now succeed/reject
  predictably without overflow. No arithmetic primitive or runtime change was needed.
- `lib/http-response.shen` validates all application fields before producing owned wire bytes. It supplies
  Content-Length and Connection: close, suppresses HEAD payloads, omits length for 204/304 and uses zero
  for 205. Framing fields and CRLF/control injection are rejected. Descriptions borrow body views until
  encoding; encoded output owns its bytes, including when the original source was read-only foreign memory.
- `lib/http-server.shen` handles one request on an owned socket with fresh absolute head/body/write
  budgets. It reads the bounded body before dispatch, sends an empty rejection or pre-output 500 on
  application failure, and never appends a second response after partial output. Original failure remains
  primary if sending a rejection or closing also fails. A native seconds clock and a Shen UTC formatter
  add Date when absent, with no locale or C tm-layout dependency. `tools/http-echo.shen` is the runnable
  echo/health example. There is no accept loop, task pool, chunked coding or connection reuse yet.
- `make test-http` passes 247 checks: 197 parser/body/response cases including every small transport
  split, 46 native connection/ownership/Date checks, a typed client and 3 image/GC/type checks. Cases
  include malformed/smuggling heads, binary bodies, truncation, HEAD/bodyless statuses, handler failure,
  partial output, foreign ownership and every-allocation GC. The independent standard-library HTTP client
  passes 19 wire cases, including slow input and rejection before a promised body is sent.
- The full fast tier, examples, rendered guide links and publication scan pass. CI and the Linux source
  tarball suites run test-http, with native cases explicitly skipped on static builds. The public API
  reference lives on docs/http.md, linked from the guide; pure parsing and encoding stay FFI-independent.

### HTTP head framing and operation deadlines (2026-11-07, M3 Max, macOS arm64)

- Added `lib/http-head.shen`: capture one CRLFCRLF-terminated block over our I/O reader, with an
  explicit 4..1048576 byte limit, one fixed accumulator and delimiter state carried across chunks.
  It scans incoming bytes once and leaves body/next bytes in the reader's one queue. New
  `io.peek-some` exposes the available span after waiting only for some input, avoiding a wait for
  a full buffer. Captures own their bytes and the accumulator is dropped on completion/failure.
- This is framing, not request syntax or HTTP body-length validation. Bare LF, CR without LF and
  inappropriate controls are rejected, but request lines, field names, Host and CL/TE semantics
  remain a complete parser's job. EOF inside a partial head is an error; failure is terminal for
  the capture. `tools/http-head-capture.shen` owns a connection for one timed capture and closes it;
  it sends no response and is not an HTTP server.
- `lib/deadline.shen` keeps one absolute millisecond endpoint with an injectable frozen clock.
  `lib/clock.shen` uses existing FFI for CLOCK_MONOTONIC (Linux/macOS) or GetTickCount64 (Windows),
  with integer millisecond conversion and no runtime change. Saved budgets reload stale. One task
  owns the budget and clock state. Clock resolution and scheduling do not provide a real-time bound.
- Socket policy checks that same budget before native attempts, on every poll slice and before FIN.
  Partial progress does not renew it. Timeouts keep the existing structured I/O result shapes with
  domain timeout and acknowledged totals. Reader timeouts are transient; a fresh budget permits
  retry. Writers retain their suffix for explicit retry, and full close performs cleanup despite
  expiry. A private backend-context slot holds the policy cell; ordinary endpoints default empty.
  Files, DNS/connect/accept, arbitrary blocking calls and cancellation are outside this deadline API.
- The new suites pass 17 fake-clock checks, 131 HTTP framing checks, 23 native timeout/progress
  checks, a typed client and 3 image/GC/type checks. Four core regressions also verify that a pending
  timeout behind queued input is reported before a later retry; consuming the prefix cannot discard it. HTTP checks cover every small-header split and
  truncation, limit boundaries, body preservation, invalid controls, transport errors and the total
  budget at completion. Native tests cover retries, timeout progress, flush retention and cleanup.
  An independent Python TCP probe passes normal, oversized and continuously slow input cases.
- The full fast tier, guide examples/rendered links and publication scan pass. Existing `test-io`
  includes these suites on every CI platform; managed cases run on static builds and unavailable
  native cases explicitly skip. HTTP framing and deadlines have separate pages linked from the guide.

- **Four found by a review of the HTTP libraries (2026-11-10),** each with a check that failed before. A second
  request that arrived in the same read as the first got past `HeadLimit`: `grammar.read-from` let a parse see all
  the reader already held, and bounded only later fills, so the bound now caps what is already buffered too, for
  every caller of `grammar.read-within`. A head already queued was parsed after its head budget expired, as only
  the socket's deadline was set, and no read needed the socket; the budget is checked first, giving 408. A body
  read stopped by an exception remembered progress 0, and keeps what it had read. And a deadline that expired
  during a producer's callback took the place of the producer's error, which stays beside it now.

### Binary framing and socket endpoints (2026-11-07, M3 Max, macOS arm64)

- Added `lib/frame.shen`: a two-byte tag and four-byte payload length, both big-endian, over the
  existing I/O reader. Decode the header once, reject the length before allocating a payload, then
  fill it across short reads. The reader's one bounded queue preserves following frames. Returned
  payloads own their bytes. Clean EOF is allowed only between frames; errors and EOF are terminal,
  and transport errors keep their native details with progress measured within the current frame.
- Added `lib/io-socket.shen` above the existing integer socket API. Adoption transfers ownership of
  an already connected, configured socket; it does not add a new connection/listener framework or
  alter that API. Native send/recv stay nonblocking with the VM lock held, and existing poll FFI
  calls wait in 100 ms slices with the lock released. Native error codes are captured before cleanup,
  through WSAGetLastError on Windows. Existing pointer invalidation protects saved socket identities.
- Write shutdown first drains the writer. Failure retains the pending suffix and leaves the write
  direction open; success detaches the drained writer and still permits reading a response. Explicit
  close remembers its result. Raw integer aliases remain outside this ownership protocol. There is
  no deadline/cancellation option, descriptor-inheritance change or concurrent-close protocol yet.
- `tools/frame-echo.shen` is the first complete connection handler over these pieces: echo each bounded
  frame, flush before accepting another, return a message count at EOF, and close on malformed input.
  Loopback tests send a 1 MiB frame and an empty message without waiting for EOF. This is a concrete
  framing workload, not a general parser compiler or a throughput improvement claim.
- The new checks pass: 51 framing cases, 33 loopback/ownership cases, a typed client, 3 managed
  image/GC/type checks and 2 socket image/GC checks. Framing covers every split and truncation point;
  native tests cover large transfers, half-close, failed flush, native errors and stale identities.
  The independent Python TCP oracle passes 3 binary wire cases using its own struct encoder/decoder.
- The full fast tier, guide rendering, examples, page links and publication scan pass. CI's existing
  `test-io` target includes the new suites, with native socket cases explicitly skipped on static
  builds. API references live on their own framing and socket pages linked from the guide.

### Child processes and bounded pipelines (2026-11-08, M3 Max, macOS and Linux arm64)

- Added optional process libraries over our own I/O, with explicit executable/arguments, child
  environment and cwd, owned handles, status, bounded capture, streaming and pipelines. There was
  no earlier subprocess library to compare against; these checks establish behavior and storage
  bounds, rather than a throughput improvement. No shell is inserted. Shen owns orchestration,
  quotas, deadlines, cancellation and cleanup; a public-C-API adapter owns platform structures.
- One Shen pump feeds stdin and drains all outputs, using nonblocking parent pipe ends and finite
  waits that release the VM lock. Windows uses named byte pipes in nonblocking wait mode, with
  blocking child ends. This needs neither per-stream threads/channels nor a new scheduler. Short
  sink writes retain the current suffix and apply backpressure without another output queue.
- Spawn allocates the managed child, endpoint wrappers, success result and pipeline registry node
  before starting the OS child. POSIX reserves the leader PID with `waitid(WNOWAIT)` until close,
  so group cleanup cannot target a reused identifier. Cleanup escalates even when its budget expires
  before the requested grace period. macOS reports EPERM when signaling a group containing only
  zombies; a bounded native process snapshot distinguishes that case from a live permission failure.
- POSIX uses spawn file actions and explicit signal defaults/masks. Linux runtime files and library
  sockets now acquire close-on-exec atomically. Older glibc closes a descriptor snapshot where its
  newer close-from spawn action is unavailable; arbitrary foreign-library descriptors must honor
  close-on-exec too. Windows uses strict Unicode paths, CRT argument quoting, explicit inherited
  handles and atomic job assignment. Its adapter needs a published job-list constant missing from
  older MinGW headers. Cross-compilation also caught a DWORD conditional turning pipe retry -1
  into 4294967295; both conditional arms now have the intended signed type.
- The subprocess suite passes 140 checks on macOS and Linux arm64 with gcc 10, including independent
  argument/binary oracles, simultaneous full stdout/stderr, cancellation, inherited descriptors,
  descendants holding pipes open, partial pipeline startup, types, saved images and concurrent GC.
  Streaming 8 MiB and 64 MiB under a 16 MiB heap cap retains about 2455 KiB on macOS. Holding the
  first sink write lets the child produce only 69632 bytes of an 8 MiB output before it blocks.
  These are bounded-storage checks under the available host load, not timing benchmarks.
- `tools/process-filter.shen` runs a real file filter and publishes output through filesystem
  replacement only after successful I/O and exit status. A 2 MiB binary filter passes under the
  same heap cap; a child that writes output then exits 17 preserves the original destination.
- The fast tier and ASan/UBSan pass on macOS. Linux static builds pass 40 pure checks and explicitly
  skip native work before compiling fixtures. The Windows adapter and Unicode child cross-compile
  with MinGW gcc 10.2; Windows execution awaits CI. The reference has its own guide page, executable
  examples and release-package coverage.
- Cleanup read its budget twice a round: once to decide whether to force, and again to give up. A
  budget that expired between the two readings gave up after SIGTERM alone, and a child ignoring it
  kept running; `make test-process` failed so once in seven runs. With 40 to 64 busy processes
  beside it, 2 of 1500 cancellations with a 1 ms budget left the child running a second later. Now
  one reading decides both, so it forces before it gives up: none of 900 failed, under the same
  load. A test with a clock that advances at each reading puts the expiry between each pair in turn;
  without the fix it fails for two of its six budgets.
- **2026-11-10, found by a review of the process and filesystem libraries:** run and pipeline first
  called the cancel option in the pump, after the child had started, so a value that was not a frozen
  boolean, such as `1`, started a child, which cleanup then terminated, and returned `[error Error
  Partial]`. Now they ask it once before starting anything: such a value raises, as other bad
  arguments do, and a cancellation already requested returns `[error Error]` without a child.
  Three checks in `tests/process.shen` failed before.

### Windows command-line encoding (2026-11-08, macOS checks and Windows CI)

- The native source-dependency CLI exposes a runtime boundary bug: Windows' narrow CRT argument
  list turns the fixture's Unicode data filename into `facts ?.ndjson` before our UTF-8 I/O sees it.
  Parser/profile/reference checks already pass on Windows; the saved program cannot open that
  corrupted name. The input fixture stays Unicode rather than weakening the test to ASCII.
- The Windows executable now uses the wide CRT entry point and converts each UTF-16 argument to
  UTF-8 with checked allocations and cleanup on failure/normal return. The Makefile selects the
  wide startup only for the runtime executable; test binaries retain their own entry points.
  Scripts and saved programs share the same conversion. POSIX keeps its existing byte arguments.
- Added direct script/saved-program regressions for a Greek character, a supplementary Unicode
  scalar and an empty argument. The source-dependency driver also exercises Unicode data paths in
  both launch forms. Core/library checks pass on macOS; the CI matrix checks native Windows behavior.

### Source-analysis stabilization (2026-11-08, M3 Max, macOS and Linux arm64)

- Rebased the three source-analysis commits onto the current runtime/CI changes, including process
  timeout cleanup and the core/library test split. Kept the batch application scope fixed: existing
  raw/configured exports, graph/reach/impact queries and explicit partial coverage. The new code
  remains Shen over the existing libraries; there are no new runtime primitives or native adapters.
- The C grammar rejects SDK nullability qualifiers, some GNU attributes and block-pointer types.
  Added the explicit `c-facts-v1` parser profile for configured units: a bounded byte scanner blanks
  attribute groups and three nullability qualifiers and substitutes pointer syntax for block-pointer
  declarators. It preserves byte positions, line breaks, literals, comments, directives, XOR and
  block expressions. Only a private parser input changes; compiler arguments/output stay original.
  Exports/reports count each normalization category. Annotation semantics remain outside the model.
- File records carry total parser errors/missing tokens, at most eight located samples with bounded
  ASCII-escaped excerpts, and counts of annotation/preprocessor captures omitted from executable-call
  facts. Reports preserve this metadata across machines and distinguish outside-function captures
  from missing/ambiguous legacy owners. Older exports without metadata remain accepted. Strict
  shape/range/count validation and existing publication/output bounds apply to the new fields.
- The complete twelve-unit macOS runtime audit improves from eleven exclusions/no usable functions
  to zero exclusions, 3689 functions and 2404 edges; all 98 compiler-emitted global function symbols
  are represented. Only one outside-function capture remains. Linux/GCC 12 reports 674 functions,
  1073 edges and four excluded units, with all 51 compiled global function symbols in usable units
  represented. Its exclusions now expose GNU `__const` vector parameters, `__signed__` aliases and
  unnamed bitfields with locations/excerpts. Broader grammar/semantic coverage remains separate work.
- A checked-in reference driver derives actual Make compilation commands, checks the graph against
  an independent oracle, compiles each usable unit and compares global symbols. The ordinary suite
  requires heap/reader/dictionary units to parse without exclusions; `--all` additionally audits the
  remaining units with explicit diagnostics. This avoids making future SDK coverage implicit.
- 224 application checks and 152 Tree-sitter/application checks pass on macOS and Linux, including
  27 configured compiler-byte/behavior/profile/diagnostic checks and the three reference checks.
  Static Linux passes 158 managed application checks and 26 binding checks with the compiler disabled,
  skipping native work before adapter compilation. The 1000-function chain still fits a 32 MiB heap
  cap, leaving 5290 KiB live. Saved-model collection at every allocation also passes; it now follows
  the test split's `TEST_GC_STRESS=1` contract and is included in `test-lib-stress`. Core/library tiers,
  source/binary package checks, guide and the publication scan pass. The CI matrix includes Windows.
- The first Windows CI attempt reaches the source graph assertions successfully, then Python's
  CP1252 stdout rejects a Unicode arrow in the status label. The label now uses ASCII; facts and
  filesystem paths retain UTF-8 handling. This is a test-console fix rather than a data-format change.
- Windows passes the functional suites but the saved-model reload reaches its 120-second limit
  with a collection at every allocation. It saved the entire regression suite and reran the full
  matching model under stress. A dedicated three-function cycle now saves the parsed facts, matching
  database and recursive walker, with update plans warmed before saving. Normal reload updates both
  models; every-allocation reload checks both saved states and updates the small native walker.
  The focused image check takes about 16 seconds on the M3 Max, with the same 120-second guard.

### Configured C translation units (2026-11-08, M3 Max, macOS and Linux arm64)

- Added an optional compilation-database mode to the source-fact application. Shen validates argv
  arrays, preserves preprocessing flags/order, cwd and source spelling, strips compilation and
  dependency outputs, and runs GCC/Clang preprocessing through the bounded subprocess library.
  Shell command strings, response files, wrappers and unsupported driver escapes fail explicitly.
  The compiler inherits the environment; a caller's configuration label is not a build fingerprint.
  Raw scans load no subprocess libraries. There are no new C adapters or runtime changes.
- Schema version 3 records effective commands, a configuration label and preprocessed coordinates.
  Each translation unit owns included definitions and file-scope function declarations. Datalog
  requires a preceding external declaration before a cross-unit name match; late, internal or absent
  declarations cannot authorize a guess. Unresolved records explain missing targets, unknown scope
  or missing external declarations. Mixed raw/configured inputs and different labels are rejected.
  These remain syntactic checks: types, variable/block scope, inline/linker rules and source mapping
  are outside this implementation. Byte offsets never claim to index the original source file.
- Input has at most 1000 commands in 8 MiB, 256 original arguments, 4096 bytes per argument and
  32 KiB encoded effective argv per command. Sequential compiler capture has 8 MiB stdout, 64 KiB
  stderr, 30 seconds per child and a five-minute batch compiler-phase budget. Expanded units needed
  an explicit 1048576-node/128 MiB serialized-result budget: the original 262144-node raw-file cap
  rejected the runtime's expanded hash implementation. Fact/output limits remain unchanged.
- A database from the runtime's 12 object-compilation commands on Debian Bookworm/GCC 12 produces
  20279 records: 5490 definitions, 4188 declarations and 10589 syntactic calls. Four erroneous units
  are excluded, leaving 673 functions and 1070 edges. All 51 global function symbols emitted by the
  compiler in usable units have exported definitions. This is partial coverage, not proof of every
  edge or declaration: 513 unscoped captures include header syntax that is not an executable call.
  The macOS database produces 22560 records but SDK extensions, including nullability annotations,
  make 11 units erroneous and leave no usable functions. Automatic annotation stripping was not
  added; explicit exclusion exposes this grammar limit instead of silently changing the build.
- The application passes 199 checks on macOS (133 managed plus 66 native/GC checks); Linux passes
  the native application checks and all 133 managed checks, also with the static compiler disabled
  to verify the native skip. Twenty-two configured-project checks pass with Clang and GCC: both
  configurations agree with independent preprocessed bytes and compiled behavior, prototype/pointer
  classification, declaration guards, argument fidelity, output preservation, late failure and
  output quotas. The Tree-sitter suite totals 143 checks. The full fast tier, guide rendering,
  publication scan and source/binary package checks pass. Windows execution remains for CI.

### Caller identity and linkage hints (2026-11-08, M3 Max, macOS)

- Extended the C source export to schema version 2: exact enclosing-definition name offsets and
  conservative internal/external/unknown linkage hints. Static prototypes, including multiple and
  pointer/parenthesized declarators, can mark a later unqualified or extern definition internal.
  The scan honors static hints across preprocessor branches and declaration order, which can exclude
  valid cross-file matches in mutually exclusive configurations. Nested definitions remain unknown;
  this is deliberately smaller than a C preprocessor, scope resolver or compiler frontend.
- Datalog uses exact caller identity, excludes private/unknown cross-file targets and leaves unknown
  local targets unresolved. Invalid caller references abort before output replacement, including
  references in syntax-error files. Legacy exports retain name-based ownership and eligibility,
  exposed by the summary's legacy-file count and each function's linkage. An optional definition byte
  selects duplicate file/name roots for reachability or impact.
- Compared the same 20-file runtime export and 5361 records with the previous name-only policy:
  749 edges become 455. All 294 removed edges pointed to private definitions in other files.
  Unowned calls fall from 14 to zero, matched calls from 1379 to 740, and unresolved calls rise
  from 404 to 1057; the same five syntax-error files remain excluded. This is a correction to the
  syntactic policy, not evidence of complete semantic coverage. The 1000-function/999-edge version 2
  chain still fits a 32 MiB heap cap and leaves 5201 KiB live after collection, versus 5070 KiB for
  the earlier format. The real runtime report also fits that cap. No throughput claim is made.
- The application passes 169 checks: 103 managed reader/model checks, independent Python graph/BFS
  oracles, mixed/legacy formats, exact callers, visibility, invalid-reference rollback, byte selectors,
  executables, the bounded chain and images/GC. The Tree-sitter suite adds six checks with real C
  prototypes, private duplicate names, nested functions and preprocessor-branch callers. All 121
  Tree-sitter checks pass. The fast tier, guide, publication scan and release-package checks pass;
  Windows execution remains for CI.

### Source facts in Datalog (2026-11-08, M3 Max, macOS and Linux arm64)

- Added `example-apps/source-deps/`, a complete Shen application reading the Tree-sitter export through
  our I/O/JSON libraries. It validates bounded NDJSON one record at a time, shares canonical paths/names,
  deduplicates identical sites and rejects inconsistent ranges/flags, duplicate file headers and
  conflicting site records. Input closes before analysis; output uses bounded buffering and filesystem
  replacement only after successful encoding, writes and close. No runtime or C changes were needed.
- Function identity keeps file, name and definition byte. Datalog counts candidates, matches a unique
  same-file target before a unique name across the input, and retains unresolved, ambiguous and
  unowned calls explicitly. Syntax-error files are excluded as a whole. These are syntactic matches,
  without C linkage/preprocessing or symbol resolution. Reports expose that policy rather than
  classifying every missing target as an external function.
- Reachability and reverse impact use a separate Datalog program with one root/direction. The default
  graph report never materializes all-pairs transitive closure. It emits function/call/file edges and
  diagnostics as bounded NDJSON; databases and validated facts still grow with graph size. A 1000-function,
  999-edge chain, including its 999 reachability answers, passes under a 32 MiB heap cap and leaves
  5070 KiB live after collection on macOS. This is storage evidence, not a throughput improvement claim.
  A real export of 20 runtime files supplies 5361 records: the analyser keeps 252 usable functions and
  749 matched edges, excludes five syntax-error files and reports 404 unresolved, two ambiguous and
  14 unowned calls. Those counts describe the chosen partial/syntactic policy, not compiler coverage.
- The new application passes 97 checks on macOS and Linux arm64, including all model relations against
  the naive evaluator, an independent Python name-matching/BFS oracle, cycles, same-named functions,
  exact chunk boundaries, quotas, malformed input, Unicode paths, saved executables and images/GC.
  Static Linux passes 69 managed checks and skips native work before compilers/Python. The Tree-sitter
  suite adds four complete C-to-facts-to-Datalog checks for graph edges, exclusions, reach and impact.
- The full fast tier, guide rendering/examples, publication scan and release-package checks pass.
  Windows execution is left to CI. The application has its own README, linked from the library pages
  and guide, and can run as a script or saved executable without Tree-sitter at analysis time.

### Tree-sitter batch snapshots (2026-11-08, M3 Max, macOS and Linux arm64)

- Added optional `lib/tree-sitter.shen` and a public-C-API adapter over Tree-sitter 0.25 or later.
  Complete byte views produce managed source/tree snapshots; structural queries add captures referring
  to those nodes. Parsers, trees, queries and cursors are destroyed before returning. This takes the
  batch route without introducing live node aliases, close dependencies or edit versions. Incremental
  parsing, predicate evaluation and a comparison with live wrappers remain separate work.
- Each preorder node has 48 record bytes: parent, first child, next sibling, kind/field IDs, flags,
  byte range and byte row/column coordinates. Captures have 16 bytes plus shared names. Query mapping
  uses an operation-local native hash table of node identities; Shen traversal reads records directly,
  without a foreign call per node. Source and name tables count toward the result payload budget.
  This does not count managed overhead or impose a hard limit on Tree-sitter's parser allocations.
- Managed input ranges are copied before releasing the VM; foreign views first become checked managed
  ranges. Native result conversion roots vectors across allocation and frees buffers on every return,
  including managed allocation failure. Language handles retain reloadable FFI entries, rather than
  pointers in images. Syntax errors/missing nodes stay in the tree, and an explicit ERROR kind handles
  Tree-sitter's out-of-table error symbol. Every query predicate/directive is rejected explicitly,
  since the C matcher does not evaluate them.
- The adapter checks input/query/result/node/capture/match budgets and native monotonic deadlines,
  including upstream progress callbacks. It detects the query engine's active-state overflow rather
  than publishing incomplete matches. Query compilation/destruction are not preemptible; upstream
  allocation failure retains Tree-sitter's abort policy. Pinned optional sources are runtime 0.26.13
  and C grammar 0.24.2, fetched explicitly with archive hashes and their licenses. Ordinary builds
  need neither. The source and installed-runtime build routes use the same adapter.
- The suite passes 111 checks on macOS and Linux arm64 with gcc 10. An independent C client walks
  with child accessors and checks all node fields/captures; Python independently checks coordinates
  and reconstructed links for Unicode/CRLF, malformed and NUL input. Other checks cover exact limits,
  duplicate captures, rejected grammars/predicates, types, foreign storage, timeout during a large
  parse, images and concurrent collection while parsing a 256 KiB comment.
- `example-apps/source-facts/` walks C headers/sources through our filesystem/I/O libraries and writes
  bounded NDJSON with file/error records, definitions, direct calls, containers and ranges. It keeps
  one file snapshot at a time and replaces output only after success. Processing 103 fixture files
  under a 16 MiB heap cap leaves 3032 KiB live on macOS and about 3035 KiB on Linux. A real run over
  19 runtime files produces 5355 records: 504 definitions and 4832 direct calls, with every name range
  independently checked. Five files retain syntax-error flags, so these are syntactic facts rather
  than a complete semantic C dependency graph. No throughput improvement is claimed.
- The fast tier, ASan/UBSan, executable reference examples, guide rendering and release-package checks
  pass on macOS. Static Linux runs 26 pure checks and skips before compilers/dependencies/Python.
  Windows x86-64 cross-compiles with warnings treated as errors; explicitly selecting the Windows API
  version before headers fixes an undeclared `GetTickCount64` return type in old MinGW headers.
  Windows execution awaits CI. The API reference is its own page linked from the guide.

### Filesystem operations (2026-11-08, M3 Max, macOS and Linux arm64)

- Added optional `lib/fs.shen` over our I/O endpoints, with paths, owned metadata, sorted bounded
  listings, a bounded walker, directory creation/removal, temporary files, rename, replacement and
  copying. Shen owns traversal, budgets, temporary-file policy and cleanup. A small adapter uses
  native headers for metadata/directory layouts, Unicode paths and rename operations; it depends
  only on the public C API and the system libraries. No runtime or kernel I/O changes were needed.
- Resolution shares the file module's home-prefix helper, snapshots the home setting once, and
  prepares absolute paths without changing the native cwd. POSIX keeps dot components; Windows
  uses its native full-path API. Metadata keeps exact sizes and seconds/nanoseconds, including
  negative seconds. The adapter copies inputs before releasing the VM lock, closes native directory
  resources before allocating results, and roots values across collection while building lists.
- Listing budgets fail without returning truncated success. Walk budgets count scheduled siblings
  across all directories; traversal skips links/reparse points and supports pruning and early stop.
  This is a changing-tree traversal, without a confinement guarantee against concurrent replacement.
  No-overwrite rename uses native exclusion rather than an existence check; replacement does not
  fall back to a cross-filesystem copy. Linux's optional adapter needs glibc 2.28 for `renameat2`.
- Temporary names use 128 random bits, exclusive creation, 64 collision attempts and the existing
  binary, non-inheritable file backend. Scoped output closes before replacement and preserves primary
  errors, secondary cleanup errors and acknowledged byte counts. Copying uses 64 KiB chunks and a
  total quota. Replacement provides native name semantics, without metadata preservation or crash
  durability. A 20 MiB copy passes byte-for-byte comparison under a 16 MiB heap cap on both platforms;
  this checks bounded storage, rather than claiming a throughput improvement over an earlier version.
- The filesystem suite passes 117 checks on macOS and 118 on Linux arm64 with gcc 10 in Docker,
  including typing, independent metadata/byte oracles, sparse sizes above 32 bits, Unicode paths,
  symlink loops, permission errors, failed cleanup, images and concurrent collection. Linux also
  exercises raw non-UTF-8 names, which the macOS filesystem rejects. The pure checks pass on static
  Linux and explicitly skip native cases before adapter compilation. The Windows x86-64 adapter
  cross-compiles with MinGW gcc 10.2; declaring the Windows version before any headers exposes its
  strict Unicode conversion flags. Windows execution awaits CI.
- The fast tier and ASan/UBSan pass on macOS, with the new adapter instrumented. The copy application
  and adapter build work from an extracted release package. API documentation has its own page,
  linked from the guide and included in source and binary archives.
- **2026-11-10, found by the same review:** `fs.walk` passed its root to `lstat` as given, and POSIX
  follows a link to resolve a trailing slash, so `tree/loop/` walked the linked directory, 6 entries,
  where `tree/loop` visits the link alone. The walk now drops the root's trailing separators, as
  `fs.name` does; a root such as `/` keeps its own. A check in `tests/fs.shen` failed before.
  `fs.lstat` of `link/` still reports the directory, which is what POSIX means by the slash.

### Binary layouts, grammar ranges and types over fixnums (2026-11-19, Apple M3 Max)

- `lib/layout.shen` and the grammar entry points `<rule>.parse-at` and `<rule>.end-at` come from an experiment that
  declared a networking stack's packet formats as its RFCs draw them, on branch `net-dsl`. There, reading fields
  through layouts measured as reading raw offsets, 37.7 against 37.6 ms for 10,000 UDP echo cycles and 361.6 against
  361.4 for its TCP connections, and a typed caller's code showed the reads inline with no call. **Rejected: writing a
  layout field by field**, which cost 12% and 6% there, a read, mask and store for each field narrower than a byte;
  `write-layout` packs them. `.parse-at` and `.end-at` take a kept state and a range of a view because `.parse` made a
  state per parse and needed a view of the range, two allocations per packet. The frame library's header is the first
  layout here. `make test-layout` checks the generated code against raw bytes, ranges, namespaces and inlining.
- `shen-jit.represent`, from the same experiment, where an opaque type for TCP's sequence numbers, converted to and
  from fixnums by the identity, made `fx<` across the wrap a type error, but left its values in slots: a loop of
  sequence arithmetic took 0.061 to 0.070 s against 0.021 with fixnums. Declared represented by fixnums, the
  annotations of the type read as fixnum's to the lowerer, and the loop takes 0.024 s, in word registers, while the
  typechecker still refuses `fx<` on it. The rewrite runs only once a type has been declared.
- `(skip N)`, from the same experiment, where a length-prefixed field's bytes were a rule calling itself once a byte:
  10,000 parses of a 255-byte field took 8.6 ms that way and 0.13 to 0.17 with the item, in a sealed typed build. Its
  bounds check is the form the streaming variant rewrites, so a read from a reader waits for the bytes.

### Buffer fields and mutation names (2026-11-19, Apple M3 Max)

- Added typed unsigned 16- and 32-bit big-endian reads and stores on buffer views. A store checks
  the whole field before writing. Binary framing uses these accessors for its header.
- Buffer stores follow Shen's `vector->` convention. `copy-into!`, `append!`, and `append-byte!`
  mark operations that modify a destination view or builder. Tests cover typed calls, unaligned
  fields, subview bounds, invalid values and read-only foreign storage.
- **A field's bounds tested in one step** (load near 2, executables alternated against the commit
  before). The 16- and 32-bit accessors found a field's offset through `range`, which took `index` of
  both its arguments: three levels under the accessor, one past what the lowerer inlines into code
  that calls, so each accessor's own code called `check` and `field-offset` and kept nothing in
  registers. `field-offset` now makes the test itself, as `u8` does, with the same message. In the
  TCP stack on the `net-dsl` branch, the two were 21.5% of a lossy run's samples and are gone from
  it; the run took 248.7–249.2 against 243.1–244.1 ms, its UDP echo 25.7–25.8 against 24.5–24.6, and
  the TCP executable is 12 KB smaller.
- **`write-layout` checks its bytes once** (2026-11-19, Apple M3 Max, load near 3, executables alternated against
  the commit before). Each store of a layout written whole went through `buffer.u32-be->`, `u16-be->` or `u8->`,
  each checking the view and the range again, and in a caller that calls, such as TCP's `write-segment` and IPv4's
  `write-header`, each was a call: 16% of the TCP stack's lossy run, with `bswap32` already inline. Now the bytes
  from the first store's to the end of the last's are checked against the view once, with a new
  `buffer.offset-at`, and the stores go to its storage with the primitives, a constant's bytes swapped as the code
  is read. Every value given is checked against its field's width as it is bound, where one stored alone was left
  to its store's check, so that a 16-bit value stored swapped cannot lose bits; nothing is stored before every
  check has passed. On the `net-dsl` branch, TCP's lossy run 170.8–171.2 against 162.0–162.8 ms, its UDP echo
  22.4–22.5 against 21.6–21.7.

### Validate checksum spans once (2026-11-19, Linux x86-64 in Docker Desktop)

- The one's-complement sum shared by IPv4 and IPv6 validates the packet span
  once and then reads 16-bit words from its storage. A UDP regression covers
  unaligned subviews, odd-length spans, seeded sums, and the subview boundary.
- Compared with the build before it, with HTTP's example connections kept alive, in three alternating runs per
  build and device.
  Each run timed 240,000 requests across four keep-alive connections, two per
  address family. The mix was 90% `/health` and 10% 8 KiB `/payload`.
  TUN rose from 29,473 to 40,430 requests/s and p99 fell from 475 to 268 µs.
  TAP rose from 24,560 to 36,334 requests/s and p99 fell from 562 to 297 µs.
- All six optimized benchmark runs measured zero heap words allocated in
  transport after setup, with a five-word positive control. The portable
  networking suites and the Linux TUN and TAP integration suites passed.

### Bounded TCP TIME-WAIT records (2026-11-19, Linux x86-64 in Docker Desktop)

- With the original four-slot HTTP example on TUN and TAP, the fifth
  connection attempt timed out after four successful server-first closes.
  Moving TIME-WAIT into 128 smaller records let each device complete all
  100 requests, alternating IPv4 and IPv6. The full workload delivered 115
  responses with zero Shen heap words allocated in the transport loop and
  a five-word positive control on each device.
- The records added 26,680 bytes of setup allocation and retained Shen
  heap on each device. TUN allocated 375,168 bytes and retained 143,080 bytes.
  TAP allocated 425,616 bytes and retained 193,528 bytes.
- An injected-clock fixture filled a one-record table, kept the next
  connection in its stream slot, and retried release when the record expired.
  It also checked IPv4 and IPv6 duplicate FINs, sequence wraparound, and
  deferred ACKs under transmit backpressure.

### Declared packet formats (2026-11-19, Apple M3 Max, and Linux arm64 in Docker Desktop)

- An experiment, on branch `net-dsl`: the networking code rewritten to say what its RFCs say, after
  VPRI's STEPS, which drew TCP/IP's headers from the RFCs' diagrams. `deflayout` declares a header as
  its rows are drawn and defines typed accessors that inline, `write-layout` writes a whole header in
  packed stores with its constants folded, and `defflags` names a field's bits as constants made when
  the code is read. `lib/net/wire.shen` declares 21 formats. [Networking](networking.md) describes
  the code as it is written now.
- Offsets written by hand in `lib/net` went from 192 to 11, and numeric flag tests in TCP from 36 to
  0; lines of code from 4,475 to 4,602, 96 of them declarations. TCP's handshake became rules on state
  and segment.
- Medians of 15 interleaved runs, 10,000 UDP echo cycles and the TCP connections: reading by name cost
  nothing measurable (37.7 to 37.6 ms, 361.6 to 361.4 with packed writes). **Rejected: writing a
  header field by field**, 37.6 to 42.0 ms and 361.7 to 385.0, a read, mask and store for each field
  narrower than a byte; `write-layout` replaced it. The converted UDP and TCP measured 36.9 and
  356.2 ms against 37.6 and 363.1 before them, and rules for the handshake 364.7 against 364.1.
  Nothing allocates, and the TUN and TAP suites, against Linux's own TCP, ARP, DHCP and DNS, used no
  heap words.
- Found on the way: a sealed call of no arguments that was not inlined crashed the lowerer, now fixed
  on `main` (see "Calls of no arguments taken for C calls").
- TCP's options became a grammar, `<options>`, by kind as RFC 9293 lists them, parsed with a new
  `<rule>.parse-at` over the options' range and a state the peer keeps, as `.parse` made a state and
  needed a view of the range: two allocations per segment. It cost 1.4% of the TCP connections (351.8
  to 356.9 ms), which parse options on every segment, and passes against Linux's TCP options, timestamps
  included. **Found: a typed grammar rule in a program saved sealed compiled again at every call**
  unless `grammar.finish` had made its loops (1,206 code objects for 1,000 parses, against 9; the TCP
  workload 265 s against 0.36), on `main` too; `grammar.finish` now has a type, so a typed library calls
  it as it loads.
- A guard at the end of an alternative ran after the rest of an option list, so a failing rest was parsed
  again by the next alternative, each level doubling the work: 1,000 parses of ten size options and a
  malformed one took 31.4 ms, 0.25 with `(where Guard)` items first. DHCP's options commit with `require`
  once an option is known. DNS names find their end with a new `<rule>.end-at`.
- TCP's segment became a record read once, `read-segment`, and all of its dispatch rules on state and
  flags taking the peer, the record and the time, where functions took ten and eleven positional
  fixnums: 362.9 to 367.1 and 368.4 to 370.9 ms, with the UDP echo, which runs none of it, moving as
  much. Linux's TUN and TAP suites pass with no heap words.
- **Rejected: an opaque `seq` type for sequence numbers.** Identity conversions to and from fixnums made
  `fx<` across the wrap a type error, but a value of a type the typed compiler does not know stays in a
  slot, its arithmetic generic: a loop of sequence arithmetic took 0.061 to 0.070 s against 0.021 with
  fixnums. It would need a way to say that a type is a fixnum underneath, for registers alone.
- With `shen-jit.represent` on `main`, TCP's sequence numbers became a type, `seq`, in `lib/net/seq.shen`,
  represented by a fixnum. The peer's and the segment's sequence fields are `seq`s; two fields that hold a
  sequence number or -1 stay fixnums, converted where used, since a type with a case for none would allocate.
  The listener's hash had added its words with sequence addition, which the types refused; it uses `add32`.
  The TCP connections took 365.3 to 366.3 ms and 365.0 to 366.1 in two runs, UDP 38.0 to 38.3, and the TUN and
  TAP suites used no heap words. The options' and names' bytes are passed with `main`'s `(skip N)`, so
  `lib/net/wire.shen` declares formats only.
- TCP's options grammar checked a segment's options and found the size, and a walk written by hand read
  them again, three times for a SYN and once for every ACK with SACK on. The grammar now stores what each
  option offers in the segment it passes to the rest of the list, and the walk is gone; neighbor
  discovery's grammar stores the link-layer addresses its walk had found. TCP connections 366.9 to 368.3
  and 367.1 to 366.6 ms, at a load of 4. No test reached the default size a SYN gets when it offers none,
  536 bytes, which only a sized table can show, as an ordinary peer's own is 536 too: the interface suite
  checks it now, and its target counts its eight reports, as a failure in any but the last was hidden.
- TCP's options and SACK blocks are written from layouts with `write-layout`, where they were numbers
  such as 50528256 and 1282 packing kinds, lengths and no-ops: the same bytes, 365.3 to 365.5 ms. TCP reads
  and writes no packet bytes by hand now; DHCP's request options are the last in `lib/net`. A field named
  `size` collided with the layout's length, which `deflayout` now refuses, on `main`.
- **Rejected: a grammar item for effects, to write a list of options as a repetition.** TCP's, DHCP's and
  neighbor discovery's option grammars all pass a record to the rest of the list, `(<options> (update R
  V))`, which costs nothing. A repetition computes no values, so it would need an item that runs an
  expression, and a typed rule still needs a value for each alternative: `(do (update R V)) := true` is as
  long as what it replaces. DHCP's `require` on each option comes from its policy of passing over a known
  option of the wrong length, which makes its catch-all overlap the known ones.
- Brought IPv6's extension headers and reassembly from the other branch as written,
  adapted where they met converted code: the transports' `-at` functions read through layouts, and ICMPv6
  errors give their type and code apart. TCP connections 413.4 to 415.0 ms at a load of 3; the TUN and
  TAP suites reassembled 2,189 bytes from three reordered fragments with no heap words. `test-net-ipv6`
  runs two suites in one process now, and counts both reports.
- Then rewrote the walker: layouts for the extension, routing and fragment headers, the options as a
  grammar of RFC 8200's actions, and a table of next headers written as a function of literal patterns,
  with the walk and the check for whether an error may be sent as rules on its answer. Raw byte reads and
  writes there and in the fragment table and interface went from 20 to 1. Timed alone, 1,000,000 parses,
  medians of 15: a plain IPv6 and UDP packet 10.14 to 9.16 ns, as one with no extension headers now
  returns before any walk; one with hop-by-hop and destination options 69.07 to 108.34 ns. **Found: a
  grammar costs more than a loop written by hand**, about 18 ns for an options header of two options,
  as its rules compile to untyped definitions; compiling them as typed code would help every grammar.
  The walker's `router-alert?`, which nothing called, was left out, for the multicast code to bring back
  through the options grammar.
- Brought the other branch's IGMP and MLD memberships and source-specific subscriptions, adapted where they met
  converted code. The first cost UDP echo 38.1 to 39.1 ms and 38.4 to 39.0, as every IPv4 packet received went
  through the check that accepts options, which only IGMP needs, and every send passed its TTL as a value. Linux's
  TUN and TAP suites passed both, IGMP and MLD group and source changes included, with no heap words.
- Then rewrote them: layouts for IGMP's and MLD's queries, reports, records and both router alerts,
  37 raw byte reads and writes to 0, and MLD's router alert read from what the header walk's grammar
  kept, where it walked the options again. A header without options has its own check again, and a
  unicast send its constant TTL: four runs against the build before multicast, +0.8, +0.2, +0.8 and
  -0.2 ms of UDP echo, TCP within noise. **Found: a case's generality on the frequent path**, IGMP's
  options in every packet's check, cost 2% until the frequent case had its own. Linux's TUN and TAP
  suites pass the rewrite, IGMP and MLD against Linux's own, with no heap words.
- Brought the other branch's TIME-WAIT records, which free a released connection's stream
  slot for the two-minute wait. Its TCP changes did not merge, as they read segments by offsets and walked
  options by hand: written again, a record's segment is read through the options grammar, with a segment
  and state the listener keeps, and answered by rules, its sequences `seq`s and its ACK written with
  `write-layout`. Its one-record fixture passed as written, and inside the TUN and TAP echo tests' allocation
  probe used no heap words. TCP connections 363.8 to 365.2 ms and 420.3 to 422.4, at loads of 3.6 and 4.
- Read the networking code again and changed what read poorly, each step its own commit: the symbol
  families got datatypes admitting only their members, so a misspelt state is a type error (checked in a
  store and a pattern); protocol numbers, ether types, ICMP errors, well-known addresses and the RFCs'
  times got names, the numbers as zero-argument definitions that compile to the constant; the
  interface's IPv6 path carries the packet as a record, definitions of eight arguments or more in
  `lib/net` 30 to 22; TCP's tables and multicast's groups keep IPv4 addresses mapped into IPv6 ones, so
  one find-peer, new-segment, reject-segment and next-sequence serve both families (TCP 2,042 to 1,986
  lines); and tcp.shen split into four files of one namespace. Each against the one before: UDP echo
  and TCP connections within 0.3 ms throughout. lib/net grew from 6,433 to 6,608 lines, mostly
  datatypes and names. Linux's TUN and TAP suites pass with no heap words.
- Brought the other branch's checksum change, "Validate checksum spans once": the sum checks
  its span once and reads the view's storage directly. On this branch's workloads UDP echo went from 38.8
  to 27.8 ms and TCP connections from 370.3 to 277.0: a checked read per word had been a quarter of each.
  Then summed in the machine's byte order, 32 bits at a time, and swapped once (RFC 1071 2(B)): TCP 274.2 to
  265.0 ms, UDP 27.0 to 26.2, with the same checksums.
- **Not adopted from the other branch:** shared packet storage across Ethernet and IP queues,
  about 300 lines for under 1% in its own HTTP benchmark (TUN 40,102 to 40,384 requests/s),
  which is the kind of machinery for little gain this project declines; and a cache of Ethernet egress
  routes, which it reverted itself when native runs showed no gain.
- TCP's presence maps, a bit for each byte of its windows received, sacked and repaired, were walked a bit
  at a time: the SACK scans and their `buffer.u8` were about a third of the lossy run's samples. A module of
  their own now, `lib/net/marks.shen`, walks a ring's map a run at a time, 32 positions to a read in the
  machine's order, with `ctz`, `clz` and `popcount` at a run's end, after checking the map once; it marks
  and clears runs the same way. Every SACK loop is a few runs now: the pipe is runs of sacked and unsacked
  bytes and a count of repairs, a hole's end the nearer of two runs, and a received segment is copied and
  marked a run of missing bytes at a time. The maps have three bytes more, so that a word read at any
  position's byte stays in them. Its test drives three rings, of 203, 64 and 9 positions, by random runs
  across their ends, against a byte for each position, and fails at its first step when the backward
  run is off by one. The lossy run (mode 1) took 244.1–246.5 against 186.9–188.8 ms, UDP echo 24.5–25.3
  against 24.5–25.5, at a load near 2; the scans are gone from the profile, and the calls to C for
  `ctz`, `clz` and `popcount`, which the JIT does not inline, are part of the 16% `sj_primitive` now is.
  Linux's TUN and TAP suites pass with no heap words.

### Scan one network option at a time (2026-11-20, Apple M3 Max)

IPv6 and TCP consume one option per repetition, then handle the end or the option that stops the
scan. Their earlier rules called themselves and could retry an alternative after a later no-match.
TCP shares the kind and length across its payload alternatives. Its first two alternatives still
handle an empty option list and an immediate end marker before entering the repetition.

Five interleaved runs on the networking branch, load 2.25 to 2.39, against the original grammars
with the same compiler. The table gives median ns in the IPv6 header walker or TCP's `read-segment`.

| Input | Before | After |
| --- | ---: | ---: |
| IPv6 Router Alert and PadN | 66.9 | 56.1 |
| IPv6 header with 19 short options | 266.9 | 134.3 |
| TCP SYN with MSS, SACK-permitted and window scale | 92.7 | 86.3 |
| TCP SACK | 75.9 | 70.7 |
| TCP timestamp option | 72.3 | 64.7 |
| TCP without options | 40.9 | 40.4 |
| TCP end marker with 39 bytes of padding | 64.6 | 64.6 |

Entering the repetition before testing the TCP end made empty and padded lists 4 to 6 ns slower.
Using the end rule in both places was tested too. Testing the two end alternatives directly at
entry was faster on this compiler. Both parsers gave the same outcomes, retained fields and error
offsets for 8,678 generated cases, including sliced views and truncated options.

### The networking code's last numbers named (2026-11-20, Apple M3 Max, against 60e58e1)

A review of the networking code after it had been rewritten found what still read as numbers.

- **TCP's state diagram as functions.** Where a connection goes when this end closes, when a FIN
  arrives and when what this end sent last is acknowledged were `cases` chains in three places; they
  are `on-close`, `on-fin` and `on-acknowledged`, each a function from state to state as RFC 9293
  3.3.2 draws them, and `enter` does what entering TIME-WAIT or CLOSED takes. `can-send?` names the
  test of ESTABLISHED or CLOSE-WAIT made four times, the dispatch of a segment by state is rules, and
  the flag words 16, 24, 20 and 2, the retry limit, the first retransmission timeout and the SYN's
  option sizes have names. ICMP's and ICMPv6's messages, neighbor discovery's, and IGMP's and MLD's
  on receipt are each a table from type to a typed symbol, with rules on the answer, as IPv6's next
  headers were; IGMPv3's and MLDv2's record kinds are symbols, with a table to their numbers, where
  1, 5 and 6 went through four functions; and IP's protocol numbers are named where five checks and
  writes still had them. TCP's lossy run 159.3 against 159.1 ms, its lossless run 10.9 and 10.9, UDP
  echo 22.5 and 22.5, nine rounds alternated at load 2.6; the suites pass, and Linux's TUN and TAP
  suites with no heap words.
- **The last bytes by hand.** DHCP wrote its request's options as packed numbers, 13569, 923140355,
  104020539, 12804 and 13828; two layouts, the request's message type and parameter list and an address
  option, write them now, with RFC 2132's codes as their values, and the DISCOVER and REQUEST a client
  sends are the same 328 bytes. DNS reads a compression pointer through a layout, and Ethernet IPv4's
  and IPv6's destinations and their version through theirs, where they read offsets 16 and 24 and a
  shifted byte. DHCP's magic cookie, ports, message types and size, and DNS's record types, class, codes
  and port are named. TCP's lossy run 157.0 against 157.4 ms, lossless 10.9 and 10.7, UDP echo 21.8 and
  21.9, nine rounds at load 3.1; Linux's TAP suites, DHCP and DNS among them, pass with no heap words.
- **One copy of each helper.** The earlier of two deadlines was defined five times, the smaller and the
  larger of two fixnums three times, a test that a MAC address names one station four times, and a
  search of a list of ports twice. `net-link` has `earlier`, `smaller` and `larger`, `net-wire` has
  `mac` and `station-mac?`, and the ports are `element?`; `net-marks` and `net-fragments6`, which do
  not require the link, keep theirs. A namespace's `use` only keeps a prefix from being qualified again,
  so the calls are written `net-link.earlier`. TCP's lossy run 155.8 against 156.7 ms, lossless 10.6 and
  10.7, UDP echo 21.5 and 21.5, nine rounds at load 1.4; a poll and deadline query with 256 connections
  open 7,736 against 7,852 ns, ranges overlapping.

### Limited ICMPv4 errors, and a page on the networking code (2026-11-20)

- A review found that the interface sent an ICMPv4 port or protocol unreachable for every datagram to a
  closed port, where ICMPv6's errors were limited, so a flood of datagrams drew as many replies. Both
  families now keep a budget of the same shape, 8 at once and then one each 100 ms (RFC 1812 4.3.2.8, RFC
  4443 2.4 (f)), a record of two fixnums each; a test sends ten datagrams at once, then two before and two
  after 100 ms, and gets 8, none and one replies.
- `tcp.make-listener` and `net-interface.make` give initial sequence numbers that step by 65,537 from the
  one given, which a peer can predict; `make-host` and `make-table` hash each tuple with two secret keys, as
  RFC 6528 asks. With no source of random numbers in the stack, the unkeyed constructors stay as they are,
  for tests and links one trusts, and their pages say so, and what the keys are for.
- `udp.valid-datagram6?`, `udp.inbox-ingress6` and `tcp.headers6` were called nowhere and are gone; the raw
  calls into the TUN adapter are no longer exported, so `(use net-tun)` gives only its checked API.
- [Networking](networking.md), a guide page, documents the modules and how their code is written.

### The TCP listener's hash over plain bytes (2026-11-24, Apple M3 Max, against main)

The 16 bytes of HalfSipHash's state, from which initial sequence numbers and first ephemeral ports come,
were a view, so each of a round's eight reads and writes tested the view and then the storage. They are
bytes now, which nothing else reads, in the machine's order, by the raw operations, which test their own
bounds. Over 24 tuples and keys the hash is what it was. An active open from a table, in a typed program,
five rounds alternated: 1.07 to 1.19 µs against 2.41 to 2.52. A connection alone and one with 128 KB, which
hash nothing, take what they did.

- Rejected: `shen-jit.rotate32` for its rotations, 1.98 to 2.06 µs: the JIT has no inline form of it, and
  has of the shifts and masks.

### Vacant TCP slots passed over (2026-11-20, Apple M3 Max, against the branch before it)

A review measured an idle `net-interface.poll` and `next-deadline` at 63 ns with 4 TCP slots and 1.6 µs
with 256, none of them open: both walked every slot, about 6 ns each. The listener now keeps a map of
its occupied slots, a bit each in the `net/marks` form, and one of its TIME-WAIT records in use, set
where a lease is taken and cleared where it is given back, with a count of each. Every scan of slots
and records, the per-poll output and deadline, IPv6's address expiry, matching a segment to its
connection, port claims and accept, tests the slot it reaches and, at a vacant one, the next, then
reads the map from there a run at a time; none reads anything while nothing is open. `net-marks`
checks a map's view once a call, by `buffer.offset-at`, rather than three times, and sizes it by a
shift rather than a quotient.

Seven rounds alternated, load 2.6 to 2.8, ns per poll and deadline query on an interface whose
connections are established and idle. "Spread" opened twice as many and closed every other one.

| Slots, connections | Before | After |
| --- | ---: | ---: |
| 4, none | 61.8 | 51.3 |
| 32, none | 246.0 | 51.9 |
| 256, none | 1606.4 | 51.9 |
| 4, 4 | 164.7 | 168.4 |
| 32, 4 | 371.6 | 237.4 |
| 256, 4 | 1761.1 | 294.5 |
| 256, 4 spread | 1760.6 | 351.6 |
| 256, 64 | 3157.9 | 1902.9 |
| 256, 64 spread | 3053.3 | 2774.6 |
| 256, 256 | 7610.2 | 7722.7 |

(4, 4 is from nine later rounds at load 2.3, with the record scan left out while no record is used.)
TCP's lossy run took 161.2 against 163.9 ms, its lossless run 11.2 against 11.2.

- **Rejected: reading the map at every step.** Finding each next occupied slot from the map alone took
  93 ns with 4 vacant slots, against 60, and 9.6 against 7.5 µs with 256 open: each read of the map
  costs about 11 ns. Register code shifts only by constants and has no `ctz`, `clz` or `popcount`, so
  `net-marks` boxes its words around each of them and calls the primitive. A test of the slot first,
  and of the next one at a vacancy, leaves the map to runs of two or more.
- **Inlining.** A helper of 17 nodes testing the bound and the slot was not compiled in place: a body's
  size counts the end of each list, against a limit of 15. Written as two of at most 15, they are.
  Reading the slot again in the scan's body, after the test had read it, cost 3 ns a slot a scan with
  all 256 open; each scan reads it once.
- **Left:** each open connection still costs about 30 ns a poll and deadline query, in
  `output-ready?`, `drive-output` and `peer-deadline`, idle or not. Hundreds open would want a list of
  the slots with work and a structure of deadlines; nothing here asks for that yet.

The portable networking suites pass, 9,000 connections adding no collections under allocation stress,
and Linux's TUN and TAP suites pass with no heap words.

### One setup record, and one fragment rule (2026-11-21, Apple M3 Max, and Linux arm64 in Docker Desktop)

- **One fragment rule for both families.** IPv4's and IPv6's reassemblies each wrote out when a fragment
  conflicts with what is stored: it ends past the datagram's end, or at it with more to follow; it is a
  second last fragment; it is the last but stored bytes reach past it; or it overlaps them. IPv4 tested the
  third with `>` and IPv6 with `>=`, but both refuse an empty fragment first, and a nonempty one that ends
  where stored bytes reach overlaps them, so the two agreed. `net-fragments.conflict?` is the rule, and both
  call it. The interface's and IPv6's suites pass.
- **A host's setup is one record.** `make-host`, `make-host-sized` and `make-host-limits` took 8, 9 and 10
  positional arguments, six of them fixnums in two runs of three, the TCP slots and the two keys, and the
  UDP slots, the buffer bytes and the TIME-WAIT records, where a swap passes the type checker. `make-host`
  takes the device, the address and a `net-interface.setup` of eight named fields, each of which the
  struct's reader requires once, and `tcp.make-table` takes the bytes, 0 for eight segments, and the
  records, in place of three constructors. The library has 9 lines of code fewer, and a call grows from one
  line to three. The portable suites pass, and Linux's TUN and TAP suites with no heap words.
- **Kept: neighbor discovery reads a router advertisement's options twice.** Its grammar checks every
  option's length and takes the first link-layer addresses, and a second pass applies the prefixes. RFC
  4861 6.1.2 discards an advertisement with an option of length 0 anywhere in it, so applying each prefix
  as the grammar met it would act on a message found invalid later. Advertisements come minutes apart.
- **Not tried: deadlines that cost nothing while idle.** Each poll visits every open connection twice, for
  its output and its deadline, at about 30 ns a connection: 7.7 µs with 256 open and idle. A timer wheel or
  a heap of deadlines would make a poll cost what is due, but must be kept current wherever a connection's
  timer moves, which is in most of TCP's paths.

### Source-specific multicast (2026-11-19, macOS arm64 and Linux x86-64 in Docker Desktop)

- Extended the group table with preallocated INCLUDE filters. Sources stop
  receiving UDP immediately on leave. Their slots retain the addresses through
  two BLOCK reports, then return to the free pool. Portable tests with two
  sources per group cover exhaustion, reuse, intersecting and combining queries,
  and keeping IGMPv3 reports under an older querier.
- Linux TUN and TAP each verified IGMPv3 and MLDv2 ALLOW and BLOCK records,
  including both records in one report during replacement, and the subscribed
  subset of a two-source query. On both devices, two selected datagrams per
  family reached the application across the replacement, with zero Shen heap
  words allocated after setup and a five-word positive control.

### IPv4 and IPv6 multicast (2026-11-19, macOS arm64 and Linux x86-64 in Docker Desktop)

- Added a shared, setup-sized multicast table and any-source UDP delivery. Both
  families send state changes and answer general and group-specific queries.
  Portable fixtures cover capacity, retries under backpressure, and IGMPv1,
  IGMPv2, and MLDv1 compatibility.
- Linux TUN and TAP each observed two join and two leave reports per family,
  general and group-specific query responses, bidirectional multicast UDP, and
  filtering after leave. The probe measured zero Shen heap words after setup
  with a five-word positive control on each device.
- Made TUN HTTP fault injection inspect the queue before each poll and pump.
  The fixture passed its full-suite run and three immediate repeats with zero
  Shen heap words.

### IPv6 extension headers and reassembly (2026-11-19, macOS arm64 and Linux x86-64 in Docker Desktop)

- Added a bounded receive-side header walker and a fragment table sized during
  setup. TCP, UDP, ICMPv6 and Neighbor Discovery use the transport offset.
  UDP inboxes can hold reassembled datagrams larger than the wire MTU.
- Portable fixtures cover option actions and pointers, both chain limits, atomic
  fragment isolation, overlap discard, one-slot exhaustion, expiry with an ICMPv6
  quote, and Neighbor Discovery's fragment rejection.
- Over both Linux device types, TCP with Destination Options and ICMPv6 with
  extension headers completed, and a 2,189-byte UDP payload was delivered intact
  from three reordered fragments. Both workloads rejected an overlap and
  measured zero Shen heap words after setup, with a five-word positive control.

### Dual-stack networking and SLAAC (2026-11-19, macOS arm64 and Linux x86-64 in Docker Desktop)

- Shared the TCP table and UDP bindings across IPv4 and IPv6. IPv6 adds mandatory
  UDP checksums, ICMPv6 echo and port errors, and validated TCP Packet Too Big
  feedback. Packet buffers and addresses are allocated at setup.
- Added bounded NDP, link-local and global duplicate address detection, router
  solicitation, a SLAAC /64 and lifetime tracking. The portable suite exercises
  a conflicting advertisement, an invalid router hop limit, IPv6 path MTU
  reduction to 1,280 bytes, deprecation and expiry.
- TUN and TAP each echoed 39,019 TCP bytes and four UDP datagrams, answered ping
  for both families, and opened an outbound IPv6 stream. TAP additionally resolved
  neighbors in both directions and sent an off-link IPv6 datagram through its
  advertised router. The direct probe read zero Shen heap words after setup on
  both devices, with a five-word positive control. IPv4's 128 KiB benchmark
  stayed at 63, 630 and 3,150 ms at simulated RTTs of 2, 20 and 100 ms.

### IPv4 kernel test coverage (2026-11-19, Linux x86-64 in Docker Desktop)

- Added the portable DHCP and DNS suite to the release matrix and a Linux TUN
  and TAP job in a private network namespace. Both kernel workloads and the
  portable networking targets passed from generated release inputs.
- Kept the existing TUN opener's native signature when adding the TAP opener.
  Derived the ephemeral port start from the tuple hash output so it exposes no
  bits of the sequence secret directly. The 128 KiB windows in the TAP test reserve 311,296 bytes per TCP slot,
  including bitmaps, before metadata.

### DHCP, DNS, and outbound streams (2026-11-19, macOS arm64 and Linux x86-64 in Docker Desktop)

- Added a DHCP client with allocation-free acquisition, renewal, rebind and expiry,
  a bounded DNS A resolver that follows compressed CNAMEs, and a TCP stream handle
  that reads and writes buffer ranges through partial transfers.
- TAP acquired a lease and resolved a compressed DNS result through its configured
  gateway, made an outbound HTTP request, and renewed the lease. On TUN the HTTP
  fixture dropped the request's first data segment and reordered the response. Each
  measured phase used zero Shen heap words, with a five-word positive control.
- Portable tests check DHCP rebind and expiry, transaction validation, and malformed
  DNS compression. The prior 128 KiB throughput benchmark held at 63, 630 and 3,150 ms
  with simulated RTTs of 2, 20 and 100 ms.

### Ethernet and Linux TAP (2026-11-19, Linux x86-64 in Docker Desktop)

- Reused the Linux descriptor adapter for TAP and added typed Ethernet and ARP.
  Each neighbor has a preallocated pending packet queue, with bounded retries and
  expiry. The Ethernet layer chooses the next hop with the IPv4 route table.
- Each Linux device carried 131,124 TCP bytes on eight connections, three UDP
  echoes with one overflow drop, and ping during overflow. The direct Shen heap
  probe read zero words for each device and five words for its positive control.

### IPv4 wire interoperability (2026-11-19, macOS arm64)

- Added bounded fragment reassembly, ICMP unreachable replies, TCP closed-port resets
  and an application abort operation. ICMP fragmentation-needed messages reduce a
  matching TCP flow's segment size after validating the quoted sequence.
- Configurable TCP windows negotiate scaling. A 100,000-byte transfer filled a receive
  buffer without application reads. The path MTU fixture reduced a 1,500-byte packet
  to 600 bytes and observed the repair before the timeout. Fragment fixtures cover
  reordering and overlap rejection. UDP, TCP and interface suites passed.

### Shared IPv4 endpoint table (2026-11-19, macOS arm64)

- Multiple listener ports and outbound connects share the same bounded TCP slots. Bindings
  are configured at setup and UDP ports keep independent receive queues. A caller-supplied
  secret keys the TCP sequence offset, and deadlines expose queued packets and TCP timers.
- The interface fixtures exercised two simultaneous active opens, accept by port, endpoint
  exhaustion, UDP overflow isolation, and a 5 ms simulated link. The existing 9,000 TCP
  and 10,000 UDP cycle workloads added zero collections under allocation stress.

### Pipelined TCP SACK repair (2026-11-19, Apple M3 Max and Linux in Docker Desktop)

- A preallocated repair bitmap tracks retransmitted bytes during SACK recovery. The
  sender estimates the original and retransmitted bytes still in flight and paces
  additional repairs against the reduced congestion window.
- The wire test held the first repair and captured the second before either was
  acknowledged. Delivering the second first merged two SACK blocks without advancing
  the cumulative ACK. A five-loss test sent four repairs and waited for an ACK before
  sending the fifth.
- The Linux heap probe measured zero Shen heap words through 16 runs of both cases and
  the mixed TUN workload. The allocating control used five words. The 9,000-connection
  stress run added zero collections.

### TCP selective acknowledgments (2026-11-19, Apple M3 Max and Linux in Docker Desktop)

- SYN and SYN-ACK negotiate SACK-Permitted. The receiver reports up to four ranges from
  the receive bitmap, most recent first. A transmit bitmap keeps advisory SACK state
  through cumulative ACKs and is cleared on timeout.
- The wire test dropped 36- and 12-byte segments in one flight near sequence wrap. Both
  gaps were recovered at 25 ms of simulated time, before the one-second timeout. The
  second retry stopped at the next selectively acknowledged byte. The test also covered
  a legacy SYN and ignored a SACK range beyond the outstanding flight.
- The Linux heap probe included 16 runs of the two-loss test and the mixed TUN workload.
  It measured zero Shen heap words after setup, with five words for the allocating
  control. The 8,000-connection stress run added zero collections.

### TCP congestion control (2026-11-19, Apple M3 Max and Linux in Docker Desktop)

- The congestion window bounds new data and timeout replay. It starts at four MSS and
  grows by up to one MSS per advancing ACK during slow start. Congestion avoidance counts
  acknowledged bytes and grows by one MSS per window. Loss sets the threshold from the
  outstanding flight. Timeout restarts at one MSS, and fast retransmit caps the window at
  the threshold while the affected flight is acknowledged.
- Wire tests grew the flight from four to five and then six segments. Timeout reduced a
  six-segment flight to one retransmission, then ACKs permitted two and three segments.
  Three separate ACKs at that threshold allowed one additional segment in total.
  Fast retransmit halved a four-segment outstanding flight.
- Starting at four MSS added one RTT to the 128 KiB lossless benchmark. The transfer took
  63, 630 and 3,150 ms at 2, 20 and 100 ms RTT, up from 61, 610 and 3,050 ms.
- The direct Linux probe recorded zero Shen heap words through 16 congestion-control runs,
  the other simulated recovery cases, and the mixed TUN workload. The allocating control
  used five words. The 7,000-connection stress run added zero collections.

### Adaptive TCP retransmission timeout (2026-11-19, Apple M3 Max and Linux in Docker Desktop)

- TCP tracks a single pending RTT sample per connection. The smoothed RTT and its variation
  are fixed-point values in eighths of a millisecond. Retransmission cancels the pending sample,
  and a fresh sample can replace the backed-off timer. The timer retains the one-second minimum
  and 60-second cap.
- A 400 ms handshake and a 900 ms data RTT led to a 1,563 ms timeout. Loss doubled it to 3,126
  and then 6,252 ms. Ambiguous ACKs left that backoff in place. Fresh 100 ms samples brought the
  timeout down to 1,442 ms and eventually to 1,000 ms. A separate test checked the three-second
  data timeout after a retried SYN.
- The Linux heap probe included 16 runs of the adaptive RTT and loss test alongside the other
  simulated recovery cases and the mixed TUN workload. It measured zero Shen heap words after
  setup. The allocating control used five words. The 6,000-connection stress run added zero
  collections.

### TCP fast retransmit (2026-11-19, Apple M3 Max and Linux in Docker Desktop)

- Three duplicate pure ACKs with the same advertised window schedule one retry at the
  oldest unacknowledged byte. The receiver retains up to three gap ACKs across polls,
  and the sender keeps the original timeout armed after sending the retry.
- A simulated middle-segment loss recovered at 25 ms with a retransmission timeout of
  1,000 ms. The test held the transmit ring full at the third ACK, verified that window
  updates did not count, and recovered a second gap on the same connection when the fast
  retry itself was lost.
- The direct probe recorded zero Shen heap words across 16 runs of the fast-retransmit
  test and the other simulated recovery cases, followed by the shared Linux TUN workload.
  The allocating control used five words. The 5,000-connection stress run added zero collections.

### Bounded out-of-order TCP receive (2026-11-19, Apple M3 Max and Linux in Docker Desktop)

- A preallocated bitmap marks out-of-order bytes in the existing receive ring, one bit per byte.
  The ACK holds at the missing byte and the receive window preserves its right edge. Filling a gap
  makes the contiguous suffix readable and advances the cumulative ACK over it. An early FIN
  takes effect once the preceding bytes are contiguous.
- In-memory tests reordered across sequence and ring wrap, clipped to the window edge, and
  checked overlapping retransmissions and listener reuse after a reset. In the middle-segment
  loss test the cumulative ACK canceled retransmission of the retained suffix.
- The direct probe measured zero Shen heap words across 16 reordered connections, 16 middle-segment
  losses, and 131,124 TCP bytes on eight Linux connections through the shared TUN interface.
  The allocating control used five words. The 4,000-connection stress run added zero collections.

### Bounded TCP sliding window (2026-11-19, Apple M3 Max and Linux in Docker Desktop)

- Each peer now reserves eight MSS worth of bytes in each circular buffer. Cumulative ACKs
  release the acknowledged prefix. A timeout replays the unacknowledged flight, and the
  receiver trims duplicate prefixes. Tests drop a middle segment with later segments
  already in flight, lose an ACK, and exercise byte-ring wrap and 32-bit sequence wrap.
- With the same typed benchmark and 128 KiB payload, the lossless simulated link improved
  from 489 to 61 ms at 2 ms RTT, 4,890 to 610 ms at 20 ms, and 24,450 to 3,050 ms at 100 ms.
  The baseline kept one segment in flight. Two runs of each version produced the same result.
- The Linux probe reported zero Shen heap words after setup across 16 simulated middle-segment
  losses and 131,124 TCP bytes over eight Linux connections on the shared TUN interface.
  A fresh buffer view used five words in the positive control. The 3,000-connection typed
  stress run also added zero collections over its warmup-only baseline.

### Shared IPv4 interface (2026-11-19, Linux in Docker Desktop)

- One typed interface dispatches IPv4 to a TCP listener, a UDP port, and an ICMP echo responder.
  UDP egress still uses the link's transmit queue. Valid UDP packets go into a preallocated
  receive queue and overflow drops the new datagram without holding the link's ingress slot.
- The TUN test filled a two-slot UDP queue and checked Linux ping while all four TCP streams
  were open. The complete first wave echoed and closed before UDP was drained. The two retained
  datagrams and a new datagram echoed, and the second TCP wave reused the listener slots.
  The eight streams echoed 131,124 bytes in total. The heap probe measured zero Shen heap words
  for the full workload and five words for the positive control.

### Bounded TCP listeners (2026-11-19, Linux 7.0.14 in Docker Desktop)

- The listener preallocates connection state and two stream buffers per slot. It routes incoming
  segments by endpoint, rotates output after a successful send, and reclaims expired half-open
  handshakes. Accepted connections keep a generation-specific fixnum token until release.
- The Linux TUN test echoed 131,124 bytes on eight kernel TCP connections in two waves of four. A
  fifth connection attempt timed out while all slots were occupied. The direct Shen heap measurement
  recorded zero words across both waves, including slot reuse, and five words for the positive control.

### Linux TUN interoperation (2026-11-19, Linux 7.0.14 in Docker Desktop)

- Added a Linux TUN adapter over the bounded packet rings. It keeps one ingress scratch buffer and
  writes from the queued packet in place. TCP validates incoming option lengths and honors MSS on SYN.
- A Linux kernel TCP socket sent 16,387 binary bytes through TUN, half-closed, and received the exact
  echo and EOF. The Shen heap probe measured zero words from before the handshake through shutdown.
  The positive control detected five words for one new buffer view. The test ran in an isolated network
  namespace. The in-memory TCP and UDP suites also passed on Linux and macOS.

### Single TCP connection over the in-memory link (2026-11-19, Apple M3 Max, macOS arm64)

- Moved the bounded link and IPv4 header and checksum code into shared typed modules, with the UDP
  API using the same rings. The TCP peers reserve their send and receive buffers at setup and retain
  one segment for retransmission. Fixed clocks let the test drop data, standalone acknowledgments,
  and the final acknowledgment, then exercise retry and shutdown deterministically.
- The VM heap probe measured zero words in 2,000 TCP connections starting immediately after setup
  and in a separate warmed run. Those connections opened, retransmitted, echoed, and shut down.
  The positive control used 80 words for 16 freshly allocated views. Under allocation stress both
  the warmup-only and full runs counted 42 collections, and the control counted 58. The shared-link
  UDP check still counted 29 collections for both its baseline and 10,000-cycle run.

### In-memory IPv4 and UDP (2026-11-19, Apple M3 Max, macOS arm64)

- Added a typed UDP peer and a two-direction in-memory link. Fixed packet arenas and ring metadata
  are allocated at setup. The injected clock sets packet delivery times, and an echo request stays
  queued while its reply has nowhere to go.
- A VM heap probe measured zero words allocated across 10,000 warmed echo cycles, including empty
  polls and full queues. A separate run starting immediately after setup also measured zero words.
  Allocating one buffer view per cycle as a positive control used 80 words across 16 cycles. The portable `test-net-udp` check measures 29 collections with warmup alone,
  29 after the same warmup and all echo cycles, and 45 with the positive control under allocation stress.
  Independent wire fixtures check both directions and the zero-checksum cases.

### Independent bounded chunk I/O (2026-11-07, M3 Max, macOS arm64)

- Added optional `lib/io.shen` and `lib/io-file.shen`, over existing buffers and FFI only: no runtime
  changes and no kernel stream/file helpers. Memory sources snapshot input; fixed memory sinks borrow
  writable ranges. Native files use POSIX descriptors or Windows binary CRT descriptors with UTF-16
  paths. Opens prevent descriptor inheritance. Static builds keep the managed core and explicitly
  report that the file backend is unavailable.
- Per-endpoint capacities bound scratch copies, including the blocking FFI's copies when other threads
  run. Readers retain unread bytes and defer terminal errors until queued input is consumed. Returned
  chunks own their data. Writers distinguish accepted input from delivered output; failed flushes retain
  an offset into the pending suffix, so retries never replay acknowledged bytes. This is a correctness
  baseline with bounded copies, not a measured throughput improvement or zero-copy claim.
- A reader/writer leases its direction, preventing accidental bypass of queued data. Close flushes,
  invalidates the endpoint, closes once and remembers its result. Scopes preserve callback failure as
  primary and cleanup errors as secondary. File identities use existing non-memory pointers solely as
  descriptor guards: image loading zeros them before any old descriptor can be used. There is no GC
  descriptor cleanup, seek, socket adapter, pipe creation, cancellation or deadline promise yet.
- `make test-io` passes 153 checks: 97 scripted/memory, 1 typed client, 49 native/foreign, 2 independent
  byte comparisons and 4 image/GC/type checks. Native workloads cross multiple 64 KiB chunks and run
  while another thread repeatedly collects. A targeted image-loaded workload collects at every
  allocation. Tests cover partial transfers, no-progress writes, logical margins, read-only and dead
  owners, limits without losing the next byte, close/flush failures, native error capture and stale
  images. Windows uses path-conversion tests instead of bad-fd injection, which can abort in the CRT.
- The full fast tier passes, including 209 CLI checks and 70,304 override comparisons per mode.
  The API has its own `docs/io.md` page linked from the guide. Guide rendering and its examples pass;
  CI and Linux source-tarball suites run `test-io`, including explicit FFI skips on static builds.

- **Four found by a review of the I/O library (2026-11-10),** each with a check in `tests/io.shen` or
  `tests/frame.shen` that failed before. A backend that raised during `io.flush` left no failure behind, so the
  next `io.write` was taken; it fails the flush now, with what was taken as progress. `io.close` then reported 0 for
  such a flush, and uses that progress. A framer stopped by an exception remembered 0 for the frame it was reading,
  and keeps what that `next` had read. `io.window-fill` took a negative or real count, and a closed reader with
  input still buffered; it checks both, as the other reader operations do.

### Buffer views and cursors (2026-11-07, macOS arm64)

- The API reference lives on its own `docs/buffers.md` page, linked from the guide and rendered with it.
- Added optional Shen-only buffer/cursor libraries over existing bytes and sized pointers, with logical
  bounds, shared original owners, copies, overlapping moves, content comparison and typed declarations.
  Cursor capture allocates before advancing; scans can use flat owner/start/end instead of per-byte records.
  Closing the original foreign owner raises through a retained view, including at an empty boundary.
- Complete JSON and big-endian packet examples exercise text/binary data without stream dependencies.
  JSON preserves number tokens, validates UTF-8/surrogates and rejects duplicate keys; framing checks the
  payload limit before capture. These are examples, not a general parser compiler or a throughput claim.
- `handle.close` kills its shared pointer before calling Release: a callback that freed storage and then
  raised previously skipped invalidation. The regression checks metadata before attempting another read,
  so it can fail against the old code without dereferencing freed memory.
- `make test-buffer` passes 72 managed checks, 73 format checks, 2 typed checks, 17 foreign/handle checks and
  4 image/type checks, including a targeted run collecting at every allocation after loading an image.
  Managed view/cursor state survives an image; foreign owners reload closed. CI runs this target on every
  platform, with foreign allocation cases skipped explicitly on static builds.
- The optional Python JSON oracle passes 256 generated cases (seed 193), independently decoding expected
  values and preserving numeric tokens. It includes UTF-8 boundary scalars, nested containers and escapes.

### Byte buffers and bit operations (2026-11-03)

- **Decision:** checked primitives on tagged values, with buffers as objects in the Shen heap, which the collector frees and saved
  executables keep. Raw slots in the bytecode, the first design, wait for a concrete need.
- **Numbers, per item:** `u8` in a Shen loop 1.36 ns, the same as `<-address`, against 2.02 for `pos` with `string->n`; FNV-1a 2.26; C,
  not vectorised, 0.32. The executable grew 24 KB, to 1.02 MB.
- **Memory outside the heap is a pointer with a length** (2026-11-05, M3 Max, not a quiet machine, on the same run). A new object type would have needed new cases in the collector, images, printing and the FFI, and pointers already load dead in images, have
  `pointer-kill` and go to C without a copy. A dead pointer has length 0, so the ordinary bounds check refuses it, with no branch of its own. **Inlined from the start:** a `u32` read in a native loop takes 1.47 ns against a buffer's 1.33, `u8` 1.46 against 1.29, `s32` 1.45 against 1.30 and a `u32` store 1.31 against 1.17, in about 20 lines of JIT, and a buffer's path keeps
  the instructions it had. Going through C was a shortcut considered for the first version, and not measured. `f64` calls C for both: 7.1 ns on a pointer and 7.3 on a buffer, in a loop that adds, against C's 0.68 for the same work. **Rejected:** unchecked access, as before, and raw addresses in slots. **Rejected:** freeing by the collector for now, as a weak list and collection pressure belong in a
  library of their own over this, later; `shen-jit.pointer-sized` will then need to keep the pointer it came from alive. **Raw frame slots, the first design, cannot work:** the collector scans the guest stack linearly, reading every word as a value, so a slot it should skip needs frame maps. If raw values come, they live only in code that neither calls nor allocates.
- **`f64` reads inline** (2026-11-05, M3 Max, load 2 to 4, not a quiet machine, against the binary before, in alternation, three rounds each). A read alone went from 5.1 ns to 1.56 on a pointer and from 5.25 to 1.43 on a buffer; in a loop that adds, from 7.0 to 3.4 and from 7.25 to 3.2, against C's 0.68. A real holds the word as it is in memory, so it takes about 10 lines of JIT and no floating point. What is left of the gap is the boxed add, through its C helper. `f32` needs a conversion, `s64` a range check, and `f64!` two cases for what it stores: they stay in C until something measures them.
- **`lib/mmap.shen`** (2026-11-05), in Shen alone, on macOS, Linux and Windows. **Rejected: `CreateFileA`.** It takes 7 arguments, one past what the FFI passes, and the C library's `_open`, `_lseeki64`, `_chsize_s` and `_close` make the flow the same on each system, with its messages too, so that only the mapping differs. They need `_O_BINARY`, or `_open` takes a Ctrl-Z off the end of a file opened to write, which a test now holds. **Rejected: a private writable mapping for `mmap.read`,** so that a store could not crash: its documentation charges all of the file to commit on Windows, and Linux's overcommit counts it too, which would refuse a file larger than memory, the main use. Not measured. What `mmap.read` gives is read only, below. Reading past the end of a file something has made shorter still ends the process, as no check could catch that.
- **Memory that releases itself: guarded pointers, and `lib/handle.shen` over them** (2026-11-05, M3 Max, load 2, not a quiet machine). `(shen-jit.pointer-guard P V)` copies P and holds V strongly; once nothing reaches the copy, a collection puts V on a list that Shen takes. About 60 lines of C, and the library is about 50 of Shen, with no change to any other collection: an empty list costs one loop over nothing, and a pointer is a word larger, for what keeps alive the pointer it was sized from. Made and let go, with 64 bytes behind it, a handle costs 134 ns against 50 for `memory.alloc` and `memory.free` alone, and 84 ns when closed by hand, over a million of them. **Rejected: running C's `free` in the sweep,** the smallest: it fixes one signature, while `munmap` needs the length, and nothing but C could release. **Rejected: bringing the pointer back from the dead, as Chez's guardians do,** which takes another drain, and puts in question a pointer already queued that another's value reaches. V as a root needs neither, as Go's finalizers do it: what one value uses outlasts it, at the price of V not being able to refer to its own pointer. **Rejected: finding V by searching the guards, for `handle.close`:** that same word of the pointer holds it, with no search. **Not built: releasing at a safe point on any allocation.** Only `handle.wrap` and `handle.sweep` release, as running Shen from an allocation would need a hook in every path that can collect. The 64 MB limit that brings a collection is a guess, not tuned. A frame can hold what an earlier frame left in a slot it has not written, which the tests had to work around by making what dies deep in the stack, and which holds for file streams already.
- **Read-only pointers** (2026-11-05). A size of 1 in the pointer's header marks one. A store's path back from `SLOW_POINTER` compares the whole header where a read compares its low byte, so it costs no instruction, on either path. **Rejected: a second length for stores,** which took a word per pointer for the same effect. **Rejected: a private writable mapping,** above. The header does make `=` see the difference, as compiled code compares headers first, so C now does too: a read-only pointer does not equal a writable one to the same address.
- **Reals inline** (2026-11-05, M3 Max, load 2 to 4, not a quiet machine, in alternation). `+`, `-`, `*`, `/` and the comparisons load each operand into a float register on the slow path, after the fixnum test fails, and allocate in line, which replaced three C helpers for arithmetic and the whole dispatcher for `/` and comparisons. A loop adding `f64` reads went from 3.4 ns to 2.65. `f64!` stores inline too. fib, list walks, string building and loading four libraries, timed old against new five rounds each, did not move, and the executable is 18 KB larger with everything in this section.
- **Raw loops, as real registers** (2026-11-05, same conditions). Five programs written for this, in `tests/bench/numeric*`, whose results match C's to the last digit (at first but for relaxation, whose C grouped its sum differently, since corrected), in seconds (`make bench-numeric`, C by clang -O2 -ffp-contract=off):

  | Program | C | Boxed, reals through C | Boxed, reals inline | Real registers | Registers against C |
  | --- | ---: | ---: | ---: | ---: | ---: |
  | Matrix multiplication, 400 | 0.038 | 0.92 | 0.387 | 0.141 | 3.7 |
  | Mandelbrot, 400, 200 iterations | 0.0145 | 0.124 | 0.082 | 0.0166 | 1.1 |
  | Spectral norm, 500 | 0.0072 | 0.243 | 0.127 | 0.0306 | 4.2 |
  | N bodies, 64, 200 steps | 0.0011 | 0.075 | 0.0355 | 0.0087 | 7.9 |
  | Red-black relaxation, 512, 200 sweeps | 0.0225 | 1.70 | 0.62 | 0.262 | 11.6 |

  On the Windows machine (x86-64, gcc -O2): 0.156, 0.0196, 0.0392, 0.0104 and 0.370 against C's 0.0204, 0.0130, 0.0151, 0.0016 and 0.0236. Collections were about 6% of the boxed runs, so boxing costs its load, allocation and store, each read straight back, more than collecting. Mandelbrot, with no memory, comes close to C: what is left elsewhere is the checks on each access, a tag, a header, an index tag and a bound. **Float registers, not slots,** since the collector reads every slot as a value: raw slots would need frame maps. That confines them to code that calls nothing, which keeps the checker's rules short, and a C call that returns saves them to the native frame, so an allocation or a primitive in the loop is fine. About 200 lines of C and 250 of Shen, with no cost to code not using them. **Rejected: unboxing in the JIT, transparently.** A real known from `f64` or a constant could stay unboxed through a block, but `(* X X)` on a parameter is not known to be real, so Mandelbrot would gain nothing without two versions of each loop, and every function would pay for the analysis. **Not built: an instruction for a square root in Shen outside these loops.**
- **Word registers, and memory worked out once in a loop** (2026-11-05, M3 Max, load 2 to 13, not a quiet machine). 64-bit integers that wrap, for what a hash or a random number generator needs, turned out to matter most as indices: a word index has no tag to test and no overflow to check. And a loop's memory checked once, its base and lengths kept, drops the tag and header tests and two taken branches from every access. In seconds, the raw programs against C:

  | Program | C | Slot indices | Word indices | Words, memory kept | Against C |
  | --- | ---: | ---: | ---: | ---: | ---: |
  | Matrix multiplication | 0.039 | 0.141 | 0.104 | 0.052 | 1.3 |
  | Mandelbrot | 0.0157 | 0.0166 | 0.0183 | 0.0185 | 1.2 |
  | Spectral norm | 0.0078 | 0.0306 | 0.0160 | 0.0154 | 2.0 |
  | N bodies | 0.0011 | 0.0087 | 0.0064 | 0.0030 | 2.6 |
  | Red-black relaxation | 0.0239 | 0.262 | 0.199 | 0.098 | 4.1 |

  On the Windows machine (x86-64, gcc -O2), whose word registers are all in the native frame: 0.0905, 0.0198, 0.0362, 0.0054 and 0.158 against 0.0203, 0.0130, 0.0151, 0.0016 and 0.0237. **The registers were there after all:** the earlier worry was that x86-64 has no saved registers to spare, but these need not be saved, as they are saved around C anyway. x86-64 has 2 scratch registers beyond the 5 the JIT uses, arm64 has 11, and Windows has none, since it counts more as saved. Past those a register is a place in the native frame, which SLJIT's operands make no different to write. **Kept: working out memory on the way in, for any loop,** which also takes a plain Shen loop over bytes in a pointer from 1.46 ns to 1.06 with no change to it. About 90 lines of C. It reloads wherever C has run, in `fill`, as a collection moves a buffer and anything may kill a pointer: each return from C that can do either goes through it, audited, and tests hold a buffer moving under a loop and a pointer killed during one. **Rejected: an instruction naming the memory,** which would raise on entry where a loop that never touches it now does not. What is not memory gets length 0 instead, and its first access raises as it did. Up to 4 per function, the first found. **Rejected: 32-bit operations of their own,** as a mask does it. **Real registers went from 12 to 48,** with those past the first 12 in the native frame, since a real program names more than that and the alternative was memory with its checks.
- **A real program: a path tracer** (2026-11-05, same conditions), `tests/bench/trace.shen`, written to use all of this and to find what is missing: a room of spheres, a xorshift64* generator in word registers, an image developed and hashed with FNV-1a, written through `lib/mmap.shen`, with buffers from `lib/handle.shen`. It produced the same image as `trace.c`, to the last bit, on its first run, in 0.585 s against 0.240, and 0.737 against 0.351 on Windows. Keeping memory saved 17% there, as a path is short: without it, 0.642 against 0.535 in the same binary. **What it showed is missing: a nested loop.** There is one `(loop)` per function, so testing spheres, bouncing and drawing a direction share one loop with a word saying which it is doing. That works, and it reads worse than three loops. Sound enough to add if another program asks: a slot's state at a loop head is already handled, and only the checker's rule and the JIT's jump target would change.
- **Loops within loops** (2026-11-05, M3 Max, load 3, not a quiet machine), as the tracer asked. `(loop L)` marks a head and `(again L)` jumps back to it, as many as a function wants, in place of the one `(loop)` that a self tail call came back to, which no release had. **Two forms would have been more to explain and check than one,** and a loop no longer repeats its parameters at each back jump. The JIT needed little: `dead_after` follows the jump back, and nothing else it does looks past a loop's head. So the rule that a slot written after the head counted as unset there went away, and a slot can now go round a loop. **Checked in one pass:** going back must bring everything set at the head, which is what makes one pass enough, and a head is reached only by falling into it or by `again`, so no state arrives there that the pass has not seen. It is what a Mandelbrot row needs, and what lets a whole program be one piece of native code, with no boxing between its loops. In seconds, the same programs, all their loops now in one function, against C: matrix multiplication 0.048 (0.038), Mandelbrot 0.0165 (0.0150), spectral norm 0.0139 (0.0075), N bodies 0.0028 (0.0012), relaxation 0.091 (0.0227), and the tracer 0.515 (0.227), where it was 0.585 with a boxed call per path. Each still matches C to the last digit.
- **A crash in memory kept for a loop** (2026-11-05), in no release, found by reading the code. A call to C that does not collect, which `=` makes on lists and vectors and `cn` on strings, saved and restored word registers and not the base and lengths kept after them, which C is free to overwrite. One buffer was spared, as its registers happened to be ones that C left alone. With four, `=` on two long lists read through a garbage base and segfaulted. They are saved with the rest now.
- **One comparison, and registers by how deep** (2026-11-05, M3 Max, load 3 to 4, not a quiet machine, and the Windows machine, x86-64, gcc -O2; medians of 5). The machine code of the relaxation's inner loop showed about 9 instructions for each access against C's 1 or 2: the base, the length and the index each moved to a work register, and two comparisons. So **memory reached at one width, and only at word indices, keeps limits in place of its lengths**, the first index without room for that width, which makes an access one comparison, with base and index used where they are. **The JIT gives out machine registers**, by use with each loop counting 8 times what is around it, across real registers, word registers and the base and limits of kept memory. That replaced the builder's count of uses, which knew nothing of depth and left kept memory what remained. **Code with loops and more raw integers than fit takes the saved registers its slots would have had,** which is what x86-64 needed: with nothing in a register to use, the first two gave it nothing, and the relaxation got slower. **On arm64 real registers get all 27 float registers,** not 12, as only the one entry from C saves the extra ones, which took the tracer from 0.43 to 0.35. An integer as an index now counts as a word index, or one constant field would keep its block from the single comparison.

  | Program | C | Before | Now | C, Windows | Before | Now |
  | --- | ---: | ---: | ---: | ---: | ---: | ---: |
  | Matrix multiplication | 0.0386 | 0.0508 | 0.0438 | 0.0207 | 0.0900 | 0.0430 |
  | Mandelbrot | 0.0147 | 0.0161 | 0.0160 | 0.0130 | 0.0182 | 0.0181 |
  | Spectral norm | 0.0074 | 0.0141 | 0.0138 | 0.0148 | 0.0340 | 0.0323 |
  | N bodies | 0.0012 | 0.0029 | 0.0016 | 0.0016 | 0.0054 | 0.0029 |
  | Red-black relaxation | 0.0236 | 0.0929 | 0.0457 | 0.0237 | 0.1574 | 0.0581 |
  | Path tracer | 0.2247 | 0.5367 | 0.3685 | 0.3515 | 0.6649 | 0.5629 |

  Every result still matches C's. Mandelbrot is timed alone, as it moved up to 8% with what else ran before it, in both directions. Beyond its target: the benchmark suite's geometric mean was 1.00 over 66 rows with no result differing, its worst row, vector equality at 1.11, showed nothing timed alone, and the workloads never used for tuning stayed within 4%, the longest within 1%. **What is left against C is now mostly not the JIT's:** spectral norm with its conversions and literals named by hand takes 0.0079 against C's 0.0074 and 0.0138 as written, and clang merges the relaxation's 5 checks into 2 and vectorises most of its loop. Linux x86-64 was not timed; it has the same four registers as Windows.
- **Rejected: testing a loop's condition at its bottom** (same conditions), by repeating a head's word test at each `again`, as C does. On arm64 3% on the relaxation and nothing elsewhere. On Windows, a build with it took 0.053 on the relaxation against 0.058, and no other program differed. About 30 lines for one row.
- **Rejected: a shift for multiplying by a power of two.** It changed no program's time.
- **Rejected: sorting names by depth in the builder alone.** 7% on the tracer and nothing elsewhere, as kept memory still got no registers.
- **Later, words before kept memory at the last registers, on arm64 only** (2026-11-08): under "Kept memory for eight parameters on arm64", in the Datalog section.
- **Rejected: removing checks that can be proved unnecessary.** With no check at all on these accesses, measured only as a bound, the relaxation took 0.0297 against 0.0442, N bodies 0.0013 against 0.0016, matrix multiplication 0.0357 against 0.0416 and the tracer 0.420 against 0.436, and the others did not move. An analysis would get part of that, for more machinery than all of the above. **C with a check per access is no measure of a check:** it took 0.0259 on the relaxation against 0.0224 without, which looked as if checks cost nothing, but clang had merged them.
- **Not tried: SIMD.** Without clang's vectorisation, C takes the relaxation from 0.0224 to 0.0265 and N bodies from 0.0011 to 0.0014, and matrix multiplication does not move. SLJIT has no float SIMD arithmetic, so it would mean encodings per architecture and a new kind of register.
- **macOS sanitizers** (2026-11-05): `(memory.alloc -1)`, which tests that an impossible size raises, reached AddressSanitizer's `calloc` on macOS, which aborts rather than returning NULL. `make test-san` now sets `allocator_may_return_null=1` for those suites.
- **Rejected for now: an unchecked mode.** The checks are 0.52 ns of a read in the tightest loop. No real program has shown it matters.
- **Rejected: writing them in Shen.** Only `bit-not`, `rotate32` and `bswap32` could move, freeing about 21 of 230 lines of C. `popcount`,
  `clz` and `ctz` take 9 to 11 ns against 2, and `bytes->string` built with `cn` is quadratic, about 64,000 times slower at 64 KB.

### What a review of the libraries found (2026-11-22, Apple M3 Max, against main f219b198)

An outside review of `lib/` listed about 60 findings, each with a fix. Each was checked against the code, and
reproduced where it could be: about a third held as written, a third in part, and the rest were wrong, unreachable, or
not worth their code. The commits after f219b198 fix what held, each with a test that failed before it, where one can
run on macOS. What they measured:

- **One IPv4 header writer.** `net-ipv4.write-header` is a tail call to `write-header-ttl` with 64, and UDP's send
  makes one call with 1 or 64. 20 M header writes took 1.124 s against 1.114 s, 0.5 ns more each for the call and the
  TTL's range check; 5 M UDP sends and receives took 1.20 to 1.23 s either way. Kept for the code it removes.

- **Ref conflicts.** `set-ref!` checked a ref against every other under its lock, through `git.refs`, which reads,
  sorts and walks them all; the lock's directories were made first, so a refused `refs/heads/a/b` left `refs/heads/a/`
  empty, and that blocked `a` for good. It now checks only the ref's proper prefixes, loose or packed, and the refs
  below it, once before the lock and again under it, and removes empty directories where the ref goes, as Git does.
  With 10,000, 20,000 and 40,000 packed refs, `set-ref!` of a loose branch took 0.034, 0.066 and 0.137 s, medians of
  nine in three processes alternated with the old code, where it took 0.061, 0.127 and 0.266. What is left is parsing
  `packed-refs` for each check, 0.07 s at 40,000, which reading a packed ref's value costs too.

- **Strings read in place.** The library's byte order, `bytes<`, which sorts every index, tree and ref list, copied
  both strings with `shen-jit.string->bytes` and read them through checked views, and `prefix?`, `suffix?`, `after`,
  `before`, `size` and `nth-byte` copied theirs too. They now read the strings with `shen-jit.u8`,
  `shen-jit.bytes-length` and `shen-jit.bytes->string`, which take strings as read-only memory, in fewer lines.
  Medians of nine runs, three processes each alternated with the old code: sorting 200,000 paths of the form
  `src/moduleN/subN/file-N.c` with `order-by` took 0.170 s where it took 1.358; on a repository of 50,000 files in 500
  directories, `committed-index` of HEAD took 0.106 s where it took 0.357, `status-records` with `git.no` 0.622 s
  where it took 0.898, and with `git.normal` 1.340 s where it took 1.613. The machine was not quiet, so the numbers
  are noisy.

- **Joining text.** `join-text` was right-recursive with `cn`, so each piece copied all that followed it, and deleting
  a packed ref, which joins the lines of `packed-refs` that remain, was quadratic. It now appends the pieces to a
  `buffer.builder`. With 10,000, 20,000 and 40,000 packed refs, `delete-ref!` of a packed tag took 0.017, 0.034 and
  0.068 s, medians of nine in three processes alternated with the old code, where it took 0.46, 1.81 and 7.11.

- **One split per commit in a log.** `log-record` split a commit's body into lines for its subject and parents, and
  `one-header` split it again to find the committer. `one-header` now hands its lines to `one-header-line`, which
  `log-record` calls with the lines it has. A warm `each-commit` over a linear history of 50,000 commits, in one pack,
  took 0.067 s, medians of fifteen in three processes alternated: 0.110 on main, and 0.094 with the strings read in
  place and the one-pass join but without this.

- **One walk of HEAD's history in a merge.** `merge!` first looks for HEAD among the other commit's ancestors and for
  that commit among HEAD's, each walk stopping at its goal, so a fast-forward and a merge already made stay cheap;
  then `merge-bases` walked all of HEAD's ancestors again. The second search, when it fails, has marked exactly those,
  so `merge-bases` now takes its dictionary, and `mark-ancestors` is gone. Marking HEAD's ancestors first and finding
  the bases from them alone, with no searches, was not done: a fast-forward would then walk all of HEAD's history,
  where its search usually stops after the new commits. A merge of two branches over a linear history of 50,000
  commits, cold, in one process each, took 0.466 s, medians of five alternated: 0.569 on main, and 0.531 with the
  day's earlier changes but not this.

- **Streamed literals byte by byte.** A literal of several bytes has one bounds check, on its last byte; read from a
  reader, that check waited for all of them before comparing the first, so a short malformed HTTP request waited out
  its deadline. The stream's rewrite now checks and compares each byte in turn, and a complete parse's code is
  unchanged. A first version nested each byte's test inside the last: `http.read-request` of a ten-field head from an
  in-memory reader took 2.740 µs against main's 2.694. The chain kept, one test after another, takes 2.703 against
  2.715, and `http.parse-request` 1.943 against 1.955 (medians of 9, alternated).

- **A UTF-8 sequence checked byte by byte.** JSON's `<sequence>` read a lead byte's continuation bytes before testing
  the lead byte, so a stream ending in one waited for input. The tests now come first. `json.decode` of 728 KB of
  multi-byte strings took 3.86 ms against main's 3.93, and `json.read` of it 4.39 against 4.31, with the code shifted
  by three unrelated definitions 3.92 against 4.01 and 4.43 against 4.37: within where the code lies.

- **A cursor over a keyed relation's merges.** When its component is done, a relation of one tuple a key is made again
  from its live tuples, each with the merge it came in (`compact-h`), and that merge was found by reading the list of
  merges from its start for every tuple: compaction cost the tuples times the rounds, most of a shortest-path run. The
  list is now a cursor that moves on with the position, as is `datalog.explain`'s reading of it (`with-merges`). The
  docs' `shortest` program on an N by N grid, weights 1 to 5, medians in alternation with main: 150 by 150 (89,400
  edges, 299 rounds) took 0.32 s where it took 0.90, and 300 by 300 (358,800 edges, 599 rounds) 3.73 s where it took
  12.23. `make bench-datalog` is unchanged: none of its workloads keeps one tuple a key.

- **An add's facts in front.** `datalog.add` appended its facts to all those a database keeps, copying the list, and a
  demand database's later query of a pattern is an add of one seed fact, so each query copied every fact. The new
  facts go in front, which can change only which tuple a `choice` fed by facts keeps after its component is evaluated
  again, which the guide leaves open. Over 810,000 facts, 200 queries of distinct keys on a demand database took
  0.0127 s where they took 0.260, and 50 adds of one fact to a run 0.066 s where they took 0.111 (medians of 5,
  alternated).

- **Strings by byte index.** `tlstr` copies the rest of a string, so checking that a field needs no quotes or holds no
  tab, doubling quotes, comparing strings for `datalog.sorted`, `strlen` and `substr` were quadratic in a string's
  length. They read bytes in place now, in about as many lines. On 200,000 tuples of two paths of 25 to 37 bytes,
  `relation->bytes` took 0.085 s as tsv and 0.092 as csv, where it took 0.272 and 0.291, `datalog.sorted` 0.684 s
  where it took 2.440, and a run of `strlen` and `substr` rules 0.073 s where it took 0.164 (medians, alternated).

Left out, and why:

- A child's and its pipes' pointers left live after a failed spawn: nothing reaches them, so there is no use after
  free. Busy flags left set when a process cleanup raises: only running out of memory raises there.
- `strerror` across isolates: known error numbers give constant strings, so at worst a message is garbled. Pointer
  kinds in the Tree-sitter adapter and bounds in the TUN adapter: only the libraries' own code calls them.
- EOPNOTSUPP in the Linux rename fallback: the kernel reports an unsupported rename flag as EINVAL.
- On Windows, a dotted program name tried as it is, which would run the `npm` script beside `npm.cmd`; `path_at`
  reading past its base, which is always a full path; `\\?\Volume` prefixes from `fs.real-path`, not what Windows
  gives for a DOS name as far as can be told here; and `fs.getenv`'s ANSI, which the guide states.
- In `mmap`, one `open(O_RDWR|O_CREAT|O_TRUNC)`, whose flags differ by platform and which is variadic; `O_CLOEXEC`,
  as the process library closes inherited descriptors itself; and a mapping lost when its pointer cannot be made,
  which only running out of memory does. The same for `getaddrinfo`'s list in `socket`.
- A socket wait charged a whole slice for EINTR: only Ctrl-C and the profiler's signal interrupt one. Handle
  accounting across an image: at most one collection more.
- One copy less in `feed-write`: about 3% on a 32 MB `cat`, for a change to the adapter's interface.
- Reads out of bounds through `buffer.make` and in HyperLogLog: every access is checked and raises. A native handler
  label reached by falling through: it reads a valid exception, so it is meaningless, not unsafe.
- A stream's end reported before an earlier `require` failure: the documented design. Closing a source that another
  response holds active: that needs a callback to come back in, and the fix proposed would stop closing fresh
  sources.
- `udp.store-inbox`'s MTU check: reassembly is already capped at the link MTU. `ssm6?` as FF3x::/96: RFC 4607
  reserves FF3x::/32. One segment after a repeated SYN: RFC 5681 requires it. A reset for a bad ACK in SYN-RECEIVED:
  a peer made alone has no listener to send it. DHCP options of the wrong length: each reads as absent, which is
  safe. Bitmaps in the fragment tables: a few hundred bytes, on no per-packet path.
- Datalog: aggregates sharing a variable's name, a documented rule with a clear error; `*fresh*`, which is bounded;
  word registers in nested scans and one native insert loop for four, whose registers were fitted to the 16 there
  are; and one fixpoint for `ready-h` and `close-h`, which would need a function argument and read worse.
- Git: whitespace after empty quotes, which Git keeps too; no prune after a concurrent change, which would leave
  directories; `refs/remotes/origin/<branch>` in a clone, as documented; `merge-by`'s recursion, as 1M entries sort
  in 0.29 s and the stack grows to 1 GiB; re-sorting the log's frontier, about one commit; and a lazy ignore memo,
  `diff-split`'s append and one skip-worktree test, which gain nothing.

### Where the libraries' work goes (2026-12-03, Apple M3 Max at load 2 to 3.7, against main 37c37fdb)

Workloads people run, sampled with `sample` every millisecond under `SHEN_JIT_PERF_MAP`, self time by function from
`tests/bench/profile.py`, summed over the runs:

- **The kernel's test suite,** ten runs: flat. Copying 8%, then the typechecker, the kernel's compiler and the lowerer,
  none above 6%. Nothing to aim at.
- **`make bench-datalog`'s first program:** 87% in `element?` and `=` under `datalog.run-naive`, the plain evaluator
  the benchmark runs beside the others, which is meant to stay simple. The joins themselves are native and small.
- **A change map** (`tools/change-map-gather.shenmod`, 3775df53 to 7ae02b9a): the gatherer waits on its children 90%
  of the time; they load and lower libraries, the work the kernel's suite measures.
- **JSON,** 430 KB of objects decoded and encoded 300 times: encoding took 2.8 times as long as decoding, 8.3 against
  2.9 ms, `buffer.check` 13.7% of it and the builder's appends a quarter. Below.
- **`shen-git diff HEAD~200 HEAD`:** 83% in Myers' snake loops: under "Local Git repositories", with a file added or deleted whole searched no more and only the lines both sides have searched, the diff of 300 commits takes an eighth of the time.
- **The `sqlite-http` example** under one client keeping its connection, a read, an increment and the list of 100
  counters in turn: the list's JSON is most of the server's work, and the `Date` header's `shen.mod` 2%, a tenth of
  a small response's. Below.
- **`tests/bench/profile.py` read the report's totals as part of the tree.** Where a function is five calls deep in
  itself, `sample` adds "Total number in stack" before "Sort by top of stack", with each such function's count over
  every level, and the script took those lines for nodes: the kernel's suite read 41% in `equal_pairs`, one run 408%,
  where it had 3 samples of 63. The tree now ends at whichever comes first.
- **A builder writes its own storage unchecked.** `append-byte!` wrote with `u8->`, `append!` with `copy-into!`,
  and `builder-reserve` took its view's `length`, each checking a view the builder made with `new` and keeps to
  itself until `finish`, three to four checks for each byte or view appended. They use `unchecked-length`,
  `unchecked-u8->` and `unchecked-copy-into!` now, beside the accessors in the buffer module; the byte and the
  appended view are still checked. Encoding the 430 KB, three rounds alternated against main's `lib/`: 8.23 to
  8.53 → 5.54 to 5.65 ms, decoding 2.9 both. The `sqlite-http` example's list of 100 counters, 20,000 requests over
  one kept connection, three rounds alternated: 2.96 to 3.06 → 2.50 to 2.54 s of the server's CPU, 16% less, and
  3.76 to 3.88 → 3.29 to 3.38 s for the client. Every builder gains: JSON, HTTP's heads and bodies,
  Git's quoting.
  - **Primitives in the builder,** `shen-jit.u8!` and `shen-jit.copy-bytes` on the view's fields: 5.32 to 5.46 ms,
    4% less, but the module keeps primitives in its accessors, and the builder calls those.
  - **Rejected: `u8->`, `length` and `copy-into!` written over the unchecked three,** one definition of each
    primitive's use. Called from untyped code, each took longer, as it read the view's start twice and passed two
    more inlining guards: `u8->` 7.2 to 7.5 → 7.8 to 8.0 ns, `length` 4.5 to 4.7 → 4.8 to 4.9, a 64-byte
    `copy-into!` 28.9 to 29.4 → 31.2 to 31.6, and a typed loop calling `u8->` 7.4 to 7.6 → 8.2 to 8.3.
- **JSON reads a string's bytes where they are** (2026-12-03, Apple M3 Max at load 3.7 to 4.1, against main
  81bf6e8d with its `lib/`). `emit-string` copied each string with `shen-jit.string->bytes` to scan it as a view,
  and `put-text` each literal with `buffer.from-string`: the copy, its allocation and zeroing took about a sixth of
  encoding, and `scan-utf8-width`, called for every byte though nearly all are ASCII, 6%. A new
  `buffer.append-string!` appends a string's bytes from one byte offset to another, by `shen-jit.copy-bytes`,
  which reads a string as it reads bytes; `emit-string` scans the string itself, an ASCII byte stepped over in the
  loop, and appends its runs so. 24,000 members encoded, five rounds alternated: 19.5 to 19.9 → 14.5 to 14.6 ms.
- **The builder tests for room where it appends** (2026-12-03, Apple M3 Max at load 3.7 to 4.4, against main
  4a681e13 with its `lib/`). Each append called `builder-reserve` to make room, though there nearly always is some.
  The test is now a body small enough to inline, and the growth a definition of its own, `builder-grow`. Two million
  appends, two rounds alternated: `append-byte!` 7.8 to 8.1 → 7.1 to 7.2 ns, a two-byte `append-string!` 14.3 to
  15.1 → 13.2 to 13.9; JSON's 24,000 members encoded, three rounds: 14.3 to 14.4 → 13.5 to 13.7 ms.
  - **Rejected: fewer appends in JSON,** a member's punctuation appended as one string where it is next to more:
    `,"` before a key, `":` after it, `":"` where a string value follows. 14.4 to 14.5 → 14.6 to 14.7 ms: an
    `append-string!` of two bytes takes as long as two `append-byte!`, 14 ns, as its copy is a call to C.
- **An object's keys compared while it has few** (2026-12-03, Apple M3 Max at load 4.1 to 4.4, against main
  00899884 with its `lib/`). Decoding and encoding made a dictionary of 8 for each object to refuse a key seen twice,
  and hashed each key into it. A key set is now a list of up to 8 keys, each new one compared with those, and a
  dictionary past that. Three rounds alternated, 6,000 objects of 4 members: encoding 13.7 to 14.0 → 11.8 to 11.9
  ms, decoding 3.00 to 3.07 → 2.44 to 2.48; 600 objects of 40 members, where the 8 go into a dictionary: encoding
  4.04 to 4.18 both, decoding 3.51 to 3.58 → 3.55 to 3.62.
- **`copy-bytes` without the dispatcher** (2026-12-03, Apple M3 Max at load 2.4 to 2.9, against main 65052635). The
  JIT sent every `shen-jit.copy-bytes` to `sj_primitive`: the dispatch, both operands' memory found again in C, and
  `memmove`, 6 to 9 ns for a few bytes, so that a two-byte `append-string!` took as long as two `append-byte!`. It
  now tests both operands as a byte store and a byte read do, a string or a pointer with a length among them, and the
  starts and the count as fixnums that fit, and calls `memmove` as a leaf, as `cn` calls its copy; anything else
  takes the slow path, which raises as before. Two million copies: 2 and 16 bytes 6.1 to 9.5 → 2.9 to 4.7 ns, 1,024
  bytes 18.2 → 14.4; a two-byte `append-string!` 12.7 to 13.0 → 9.6 to 9.9 ns; JSON's 6,000 objects, three rounds
  alternated: encoding 11.2 to 11.5 → 10.4 to 10.6 ms, decoding level at 2.28 to 2.32.
- **A member's punctuation in one append, after all** (2026-12-03, Apple M3 Max at load 3.5, against main c6dfee00).
  Rejected earlier the same day, when a two-byte `append-string!` took as long as two `append-byte!`; with
  `copy-bytes` a leaf call it takes 9.8 ns against 13.4. `,"` goes out before a key, `":` after it, or `":"` where a
  string value follows, which then ends with its own closing quote: `emit-string-run` takes the text that closes the
  run. The output is the same. 6,000 objects of four members, five rounds alternated: encoding 10.61 to 10.82 → 10.16
  to 10.31 ms.
- **Rejected: a view whole from when it is made, and a `check` of only what can change.** `check` tests that it has
  a view, that its storage is not a string, that a pointer is not closed and that the storage reaches the view's end.
  None of it guards memory: the byte primitives test the storage's type and bounds at each access, and a closed
  pointer's length is 0. Typed code's types prove the first. `make`, `wrap` and `slice` could test the storage once,
  as neither a view nor the length of bytes or a pointer changes but on closing, and `check` test only the view and a
  closed pointer. From untyped code, `u8->` 7.2 to 8.0 → 6.0 to 6.3 ns, `length` 4.6 to 4.8 → 3.3 to 3.7,
  `cursor.read` 11.2 to 12.2 → 10.1 to 10.5, a 64-byte `copy-into!` 29 to 31 → 27.5 to 28.3; JSON, the `sqlite-http`
  list (2.46 to 2.52 s of the server's CPU both) and `shen-git log`, `status` and `ls-tree -r` did not move. And typed
  loops over views lost their registers: the lowerer gives a typed definition an inline body only where its code
  computes in registers (`inline-of`), which `check` did through its test of the length alone, so the loop called
  `buffer.u8` again. Dropping only the string test kept them, and gained nothing. Taking it would need such a body
  for every typed definition that only tests and raises, for a gain no workload shows.
- **The `Date` header by fixnum division.** `http.date-value` found a date's parts with the kernel's `shen.mod`, which
  makes a list of doubled divisors and subtracts them, and `leap?` asked it for each year from 1970. With
  `fxquotient` and `fxremainder`: 3.45 to 3.57 → 0.60 to 0.61 µs a date, the same dates from 1970 to 9999. The
  `sqlite-http` example's 20,000 reads of one counter over kept connections, after the same seeding and 500 lists,
  three rounds alternated: 0.80 to 0.83 → 0.74 s of the server's CPU, a tenth less.

### Not tried yet

- **True parallelism.** `thread` is real threads, one at a time; parallelism is the more advanced case, for later. It needs allocation
  per thread, a stop-the-world handshake and locks around symbols, the JIT and dictionaries.
- **Waiting without the lock on files other than stdin.** A blocking read of a FIFO holds the lock, and Ctrl-C does not end it.
- **Built-in line editing:** vendoring `linenoise` (about 1,200 lines, POSIX only), used only when stdin is a terminal.
- **Backtraces:** a setting that captures at every raise, arguments in the output, and source positions, which means threading locations
  from the reader through the kernel's compiler.
- **A sampling profiler on Windows,** which could attribute about 6% of the kernel test suite that remains unexplained there.
- **Other platforms:** Windows on arm64 (SLJIT supports it; no machine yet), other architectures, and a static musl build.
- **Windows tests:** CLI cases for `\` paths and `PATH`, and non-ASCII text at the console.

## Modules and typed programs

Built from 2026-11-14 to 2026-11-19. Times are from an Apple M3 Max under macOS unless an entry names another machine;
"the Ryzen VM" is the one described under "Terms used throughout", at the top. `make bench-numeric` runs a matrix
product (matmul), the Mandelbrot set, the spectral norm, n-body and a grid relaxation (heat) in C, as boxed Shen, with
registers written by hand and as a typed program, and a path tracer (the tracer) in C, with registers written by hand
and as a typed program.

### Modules (2026-11-14 to 19, Apple M3 Max)

The loader accepts the batteries' descriptor shape and reads it without evaluation. It loads dependencies depth
first, refuses cycles and marks a module loaded after its last source. Repository libraries and examples moved to
descriptors so dependencies load before code that uses their namespaces or macros. Static builds can load the Shen
parts and advertise the absence of FFI. Module sources suppress evaluation reports while preserving warnings and
explicit output. Loading `io` went from 86 report lines to zero.

- **Paths.** Explicit descriptors put their directory first for dependency lookup. The executable sets its default
  roots each run since a saved image may have moved. A source's `cd` once redirected the next file open. The loader
  now reads with an empty Shen home directory, restores the source's setting for evaluation and restores the
  caller's at the end. Tests cover later sources and sibling dependencies after `cd` (2026-11-19).
  The requested name is an option so a real module name cannot collide with the path-load case.
- **Rules scoped by the module graph.** A module checks against the image, its declared dependencies' public rules
  and its own rules. Filtering preserves the kernel's registry order. Loading the kernel's 12 typed programs as
  separate modules took 610,924 inferences and 87.0 ms against 1,830,950 and 122.6 as files in one process. The JSON
  client took 10,488 and 9.0 ms in a module requiring JSON, against 84,916 and 11.6 at the top level with all
  libraries loaded (best of four alternating runs).
- **The rule index, on code built as modules.** After scoping, indexing reduced 612,101 to 474,054 inferences for
  the 12 programs run separately, and 150 to 136 ms, close to the dispatcher's warm-up cost. The two programs
  with many datatypes, `c-minus` and `interpreter`, improved by 2 to 3% (2026-11-16, best of three, load near 5).
  Module scoping captured most of the benefit without the index.

### Executables from a descriptor (2026-11-14 to 17)

`build` uses the descriptor's `main` and defaults to sealing the dependency graph. Sealing is the closed-program
default even where the measured gain was small. A build refuses modules already loaded in the starting image
because they would skip compilation in the requested mode. Dependencies loaded during the same build can be shared.
The loader restores the module path, hush and sealing before saving, so the program starts with its runtime paths
and output. Stage 0 declares the arities of the port functions it calls to keep both bootstrap hosts in agreement.

### Libraries looked for beside the executable (2026-11-16, Apple M3 Max)

For relative adapter names that fail as written, the runtime tries again beside the executable. This replaces the
proposed `build` option for setting globals before loading. A `source-deps` executable built from its descriptor
finds its filesystem adapter when run from another directory. The preceding runtime raised `cannot find shen_fs_abi`.

### Grammars in sealed programs (2026-11-16 and 17, Apple M3 Max)

Grammar stubs must stay open until they install their loops. Sealing a stub caused both the first match and
`grammar.finish` to fail on redefinition in a sealed build. The stub now installs with sealing temporarily off
and the loop takes the sealing mode at compilation. A stale-stub fallback was unnecessary because the open stub
is called by name. `sqlite-http` finishes grammars before starting its database isolate, which otherwise blocks
program changes. Grammar tests and the sealed example builds exercise both paths.

### Typed rules compiled once in sealed programs (2026-11-19, Apple M3 Max, against main)

Not every caller called the open stub by name. A typed rule's `<rule>.parse`, `.match?` and `.read` were defined
before the rule's stub, and while sealing is on, a call to a function not defined yet is sealed and binds at its
first call to what is there: the stub. They kept calling it after it had installed the rule, so a typed rule in a
program that `shen-jit build` made compiled again at every parse, unless `(grammar.finish)` had made it before the
program was saved. Nothing failed. The stub is defined before them now.

- **Numbers:** a built program parsing `"123"` with `(<number> 0)`, from grammar.md's Types section, compiled 1,206
  code objects for 1,000 parses, 999 of them the rule again, and 20,000 parses took 1.74 to 1.94 s, about 90 µs
  each, three runs. Now it compiles 207, the stub, the rule and the compiler's own functions, once, and 2,000,000
  parses take 0.05 to 0.06 s, about 30 ns each, as with `(grammar.finish)` as it loads, which leaves 9 to compile.
  A program parsing TCP options with a typed grammar compiled one rule 4,156 times, and took 265 s against 0.36 s.
- **Read variants:** `(grammar.finish)` called while sealing is on, as a sealed source loads, defined each read
  variant's stub sealed, so the variant could not replace it, and the first `grammar.read` failed with "`<rule>/stream`
  is sealed and cannot be redefined". That stub is defined with sealing off, as a loop's is. `grammar.finish` is
  declared `(--> boolean)`, so a typed source can call it.
- **Not added:** a stub that compiles only while its rule is pending, and otherwise calls what replaced it, which
  would cap the cost of any caller still bound to a stub at a call through `fn`. The one left is untyped code, loaded
  sealed before a rule's source, that calls the rule by name, and a `(grammar.finish)` before its first call binds it
  to the rule. The fallback would turn the next such bug from a count that a test checks into a slower call.
- **Checked:** `tests/grammar_typed.sh` builds a sealed typed program and requires as many code objects compiled for 10
  parses as for 1,000, 250 for both, against 259 and 1,249 before, and one that calls `(grammar.finish)` from its
  typed source and reads.

### Typed rules compiled with their types (2026-11-19, Apple M3 Max at load 1.3 to 3.5, against main)

A typed grammar in a typed program kept its positions, ends and bytes boxed, and its rules called each other as
generic code. The port marks a definition as typechecked, so that `shen.record-and-evaluate` annotates it under
`(optimise +)`, only while `shen.work-through` evaluates a form it has just checked. A typed rule's checked form is
`<rule>.types`; the rule itself, and each repetition's loop, is a stub that `eval` defines as the file is read, and
`eval` compiles at its first call or in `grammar.finish`, outside the loader and with no signature, as its values
pass through the state and so cannot be typechecked.

- **Compiled as checked.** A typed rule whose `<rule>.types` passed under `(optimise +)`, and was made since the rule
  was, is evaluated with `shen-jit.*checked*` naming it, and so are its loops, each with its type declared for the
  kernel's annotator while it compiles and taken away after: `buffer.storage --> fixnum --> fixnum --> grammar.state
  --> T1 ... --> fixnum`, the parameters' types from the signature, and a variable's type for what else a loop takes.
  A failed check, or a definition under `(tc -)`, leaves `<rule>.types` as it was, which a property recorded as the
  rule is read tells apart. Untyped grammars, such as JSON's and HTTP's, compile as before.
- **Only code that typechecked.** Each expression an alternative writes, guards, values, messages, counts and
  arguments, is marked `[by R X]` with the rule R it is written in, which the macro takes off; an argument given to
  an untyped rule is marked with that rule, and a class's guard with the class, which is untyped, so a guard left a
  test rather than a table keeps the rule boxed. A variable or a constant needs no mark, so an untyped rule compiled
  in place without expressions, as `(* 32)` or `_ Len (skip Len)` are, does not stop it. A value taken from another
  rule is trusted by that rule's signature, as typed code calling `<rule>.parse` already trusts it.
- **Definition order.** `grammar.finish` compiled the newest first, callers before the rules they call. It compiles
  in the order rules were defined now, so a typed loop finds the typed rule it matches made, and takes it in.
- **Loops over stubs.** The lowerer counted a definition made while sealing is on as sealed for its own tail calls
  only where its name was new, so a loop replacing its unsealed stub made a tail call by name at each step, and had
  no loop's inline form. It counts as sealed now, as it is once installed (`sealing?` in
  `src/lowerer/registers.shen`); stage 0's output changes only in the lowerer's own files.
- **Numbers**, a sealed typed program parsing an IPv6-style options header, next header, length, then `(* <option>)`
  of Pad1, PadN, Router Alert as `5 2 (u16-be V)` and a catch-all `_ Len (skip Len)`, all typed, through
  `<header>.parse`, against a typed loop written by hand over the view; the second of two rounds in each run, five
  runs of each build in turn:

  | Case | Before | Grammar | Grammar and lowerer | By hand |
  | --- | --- | --- | --- | --- |
  | Two options, rules compiled at their first call | 29.0 to 30.6 ns | 25.5 to 26.1 | 25.5 to 26.1 | 6.9 |
  | Two options, `(grammar.finish)` as the source loads | 28.9 to 29.3 ns | 21.3 to 21.7 | 20.3 to 21.3 | 6.9 |
  | 200 PadN options, at their first call | 1,413 to 1,492 ns | | 1,086 to 1,155 | 313 to 369 |
  | 200 PadN options, with `(grammar.finish)` | 1,438 to 1,488 ns | 883 to 1,022 | 565 to 579, one 713 | 309 to 324 |
  | Router Alert values summed by a recursive rule, with `(grammar.finish)` | 34.5 to 36.3 ns | 29.0 to 29.2 | 29.0 to 29.2 | |

  Each option took about 7.3 ns before and 2.9 after, against 1.55 by hand. A rule compiled at its first call in a
  running program is not sealed, so its loops call themselves by name. `grammar.finish` of the five typed rules and
  their loops took 2.3 ms against 0.9: declaring a type and taking it away cost 0.026 ms, and the rest is the
  annotator and the lowering for registers, as for any typed definition.
- **Left, measured:** the rule does not take its loop in, as the 16 word registers run out: each of the option's four
  alternatives is `(let R Alt (if (= R -1) Next R))`, which holds R and each `if`'s result across the alternatives
  after it. With two alternatives it fits, and the parse took 16.7 to 17.4 ns, for less work. Alternatives in tail
  position as labels, a frozen next alternative that each failure thaws, as pattern matching's chains are, would hold
  fewer; `rule`, `done` and `seq` would pass the failure as code rather than -1. `<rule>.parse` is defined against the
  rule's stub as the rule is read, so it calls the rule; made after the rule and typed, it still called it, at 17.0
  ns against 17.0, and was not looked into further.
- **Checked:** `tests/grammar_typed.sh` runs `tests/grammar_typed.shen` under `(optimise +)`, and checks which of
  nine rules and loops compile typed: a rule whose untyped rule's guard is in place, one giving an untyped rule an
  expression, one whose class's guard stays a test, one whose check failed and one defined again under `(tc -)` do
  not. `tests/typed.shen` checks that a typed loop defined sealed over an unsealed definition is inlined as a loop.
  Without the marks, the first three of those compiled typed.
- **Alternatives in one register** (later the same day, load near 3, against the commit before). What ran out
  of registers was the header taking in its loop, which had taken in the option, not the loop: the lowerer said so
  once it was asked, as `shen-jit.code`, lowering a rule's KLambda again without its types, shows boxed code that
  never runs. In register code an `if` whose value goes to a register took one of its own for its result, each
  branch's moved there, and each alternative's variable held its register through the alternatives after it: two
  registers a level. Now an `if` computed into a register gives each branch's value to it, with none of its own,
  giving back what its test and each branch took, and in `(let X V (if C Then Else))` where Else does not read X,
  Else takes X's register back when X has the last one taken, forgetting what tests found of it (`into-if` in
  `src/lowerer/registers.shen`). The header now takes in the loop and the option, and has a typed inline form. Three
  rounds of 3,000,000 parses in turn: the parse with `(grammar.finish)`, 21.0 to 21.3 against 19.6 ns, by hand 6.6
  to 6.9; the summed rule, 28.8 to 29.0 against 29.3 to 29.7. The typed numeric programs of `make bench-numeric`,
  best of three: the same within 1%, with the same checks. Each branch computed straight into the register, rather
  than moved there, made four instructions fewer and no difference, 19.6 to 19.8, and the summed rule 29.6 to 30.2.
  **Rejected: a branch's registers given back in the emitter's `if`, and a let's register freed for an else there,**
  which compiles ifs in tail position: neither made the header fit, as the alternatives are a value computed into a
  register. **Rejected: the first byte of the alternatives read once,** where two or more begin with a byte, each
  testing it: the option read its kind once, but the parse stayed at 18.5 to 18.8 ns, the summed rule went 29.9 to
  30.4 against 27.7 to 27.8, and JSON, whose grammar is untyped, decoded 1 MB of objects in 4.0 to 4.2 ms either way:
  45 lines for one case. The same written by hand, a kind read then a rule taking it, took 16.8 against 18.7.
  **Measured, left:** a typed entry written after `(grammar.finish)`, calling the rule, which it now takes in, 17.5
  against 18.9 for `<rule>.parse-at`. What remains of the gap is the protocol: an alternative tried after another
  checks its bytes again, each value goes through the state, and the entry checks the view, makes a state and calls.

### Typed rules in continuation-passing form (2026-11-20, Apple M3 Max at load 1.8 to 3.9, against main)

- **By hand first.** The options header above, written as the grammar would emit it in continuation-passing form:
  each alternative applies a let-bound continuation K to its position and value, and fails by thawing the next
  alternative, a let-bound freeze; the repetition is a function whose K goes on with it when the option took bytes,
  and `.parse` takes the header in, with K its own end. Under the lowerer as it was, K was copied into its four uses
  and each freeze was a label, so no closure was made, but the loop ran out of word registers and was boxed, called
  out of line: 18.1 to 18.5 ns, against 18.4 to 19.2 for `<rule>.parse` and 7.1 for the hand loop called as `.parse`
  is, with a Fail function from a boxed driver (6.8 to 7.0 inlined into a typed one). In tail position an `if`'s
  branches, and the body of a frozen thunk's label, kept every register they took, so each alternative held those of
  all before it.
- **Registers given back in tail position.** The emitter's `if` now gives back what its test and then branch took
  before the else, and what the else took after it, and a frozen thunk's label gives back what the body before it
  took: neither falls through to what follows, and the else and the label's code see only the variables bound before.
  This is the change rejected above, when the alternatives were a value computed into a register and it made nothing
  fit. The CPS header then compiles to one register function with the loop and the option in it, 12.7 to 13.2 ns, and
  1,000 and 2,000 parses both make 86 collections under `SHEN_JIT_GC_STRESS=1`, so a parse allocates nothing. Boxed
  code is unchanged: stage 0's output differs only in the lowerer's own files, as it is boxed, and the kernel,
  `make bench` and `make bench-independent` run boxed code. The typed programs of `make bench-numeric`, three rounds
  in turn, give the same checks, best of three old against new: matmul 39.6 against 39.7 ms, mandelbrot 16.8 and
  16.9, spectral 10.6 and 10.7, nbody 1.6 and 1.6, heat 42.1 and 42.7, the path tracer 382 and 387, within the runs'
  spread. The grammar as it emits now, a value per alternative, compiles as before: 19.2 to 21.5 ns against 18.4 to 19.8,
  while the hand loop, whose code is the same, went 7.2 to 7.6 against 6.8 to 7.0.
  What is left against the hand loop is the alternatives testing their bytes again: about twice its work per option.
- **The grammar in that form** (later the same day, load 1.2 to 6.7, against main with the change above). A rule's
  function still returns its end, -1 or -2, with its value in the state, but inside it the alternatives are a chain of
  frozen alternatives, each but the last failing to the next with `(thaw F)`, and the last as the rule fails; a guard
  that fails fails the same way, where it gave -1 before. A rule compiled in place gives its end and value to K, the
  rest of the caller's sequence made once, `(let K (lambda P (lambda V Rest)) Alternatives)`, which the lowerer copies
  into each alternative that matches, so no value goes through the state and no -1 is tested there; its item
  variables are renamed, as its parameters were, so that a copy captures none. A repetition's round goes on to the
  next from inside K, and the last alternative's failure ends the loop. Where copying K would pass about 500 nodes of
  the grammar's, measured with the copies of the continuations inside it (the lowerer makes a closure past 1500 of
  its own), the rule in place gives its end as a value and its value in the state, as before, with its alternatives
  still a chain. A rule called keeps the protocol, and so do `.parse` and the other entry points. 104 lines of code
  for 43.
- **Frozen alternatives in a value.** The lowerer compiled `(let G (freeze E) Body)` as a label only in a tail
  position or at an inlined loop's exit, and a closure elsewhere. A typed rule with such a chain, inlined by the
  lowerer where its value goes on, as the header's loop takes in the option, was then boxed: 23 ns. Now in a value
  going to a slot or a register, Body and E give it there as at an exit, `alone` as a loop is, and go on past both,
  and `kind` and `exact?` see through the thaws to E. Stage 0's output differs only in the lowerer's own files: the
  kernel has no such value. 25 lines.
- **Rules compiled in place up to 16 items, from 12.** The option, four alternatives of 13, was called and taken in
  by the lowerer, its value joined through the state: 17.6 to 18.0 ns. Compiled in place, K goes into it: 14.9.
  JSON and HTTP time the same at either limit. `tests/grammar_stream.shen`'s callee, which must not be compiled in
  place, has 17 items.
- **Numbers**, three rounds in turn, the second of two in each run:

  | Case | Before | After | By hand |
  | --- | --- | --- | --- |
  | Options header, `.parse` | 19.6 to 21.0 ns | 14.9 to 15.0 | 6.9 to 7.2 |
  | `.parse-at` | 19.7 to 20.3 ns | 15.2 | |
  | Router Alert values summed by a recursive rule | 29.0 to 29.6 ns | 26.3 to 26.4 | |
  | JSON, 1 MB of 11,000 objects, `json.decode` | 6.11 to 6.35 ms | 5.34 to 5.46 | |
  | HTTP, a four-field request head, `http.parse-request` | 1.60 to 1.61 µs | 1.56 to 1.59 | |

  1,000 and 2,000 `.parse-at` calls both make 2,088 collections under `SHEN_JIT_GC_STRESS=1`. The results of 27
  parses over rules made to take each way, in place with K, in place as a value past the limit, nested three deep,
  options, spans, requires around a rule in place and parameters, are those of main. What is left of `.parse` against
  the hand loop, about 2 ns over the CPS header written by hand, is its entry, untyped: it checks the view out of
  line, makes a state and calls the rule.
- **Checked:** `tests/typed.shen` has a fixnum loop adding a frozen chain's value, which is a loop with no closure
  now (main made a closure and no loop), and `tests/kl/eval-cases.kl` such values going to slots, with a variable
  bound between the freeze and its thaws.
- **Rejected: typed entry points** (later the same day, load 1.2 to 5, against the grammar above). Under `(tc +)`,
  `<rule>.parse`, `.match?`, `.parse-at` and `.end-at` were stubs like a rule's loops, compiled after the rule in
  `grammar.finish`, as checked against their declared types, so that each took in the rule, its loop and
  `buffer.check`. They were register code, and slower: `.parse` 16.4 to 16.5 ns against 14.5 to 15.1, `.parse-at`
  15.3 to 16.2 against 14.7 to 15.0. The JIT works out a loop's memory, its base and lengths, once on the way in,
  only for a parameter of a function that makes no calls (`choose_cached_memory` in `src/runtime/jit.c`). In the
  rule's own function the storage is a parameter, and each byte is one compare and one load; taken into the entry,
  the storage is a let's, and the inlined `buffer.check` calls to make its errors' messages, so each byte read
  loads the slot, then the header, then its length. The alternatives read their bytes again, so this costs more than
  the call saves. The same entry given the storage as a parameter, which the JIT then caches, took 10.9 to 11.1 ns
  against 15.9 to 16.0. The hand loop's driver, which takes `buffer.check` and its loop in, reads uncached the same
  way. Caching memory a function reads from a view, at an inlined loop's head, would serve only these: a report of
  every compiled loop over memory in the library suites, this benchmark and the typed numeric programs found 151
  already cached, 23 that make calls whose results they use, 29 streaming variants calling `refill`, 20,055 plans
  Datalog generated, none with calls that only raise, and only the hand loop, its driver and `buffer-loop.sum`
  (whose loop reads the view's storage at each step, which would need hoisting) with calls that only raise. Not worth
  JIT work for one entry.
- **Rejected: the memory cache rebuilt after every call,** so that functions that call, without handlers, cache
  memory too: two lines, choosing memory despite calls and working it out again after each one returns. test-core and
  test-libs passed. Only 14 functions gained a cache in these workloads: JSON's value and member loops and their
  streaming variants, `http.trim-start`, `http.trim-end`, `http.lower-bytes` and a loop of the request line; no
  Datalog plan, as theirs write their parameters or loop with copied arguments. Load 4.3 to 5.6, three rounds in turn
  against the JIT as it is: JSON decoding 1 MB 5.50 to 5.59 ms against 5.41 to 5.49, an HTTP head 1.61 to 1.62 µs
  against 1.61 to 1.66, JSON read from a reader 5.7 to 5.8 ms against 5.6 to 5.8 in 1 MB chunks and 5.7 to 5.9
  against 5.9 in 4 KiB chunks, and each of Datalog's workloads level. Those loops spend their time in their calls,
  not in bounds checks.
- **Rejected: labels with parameters** (load 3.6 to 6.6, three rounds in turn, against the grammar above). The
  lowerer compiled `(let K (lambda P1 ... (lambda Pn Inner)) E)`, where E applies K only to n arguments in tail
  position and K is in none of them, as a label after E: Inner reads its parameters from places of their own, in
  typed code a register of the kind every application gives, float, word or bits, and a slot otherwise, which E
  leaves alone; each application puts its arguments there in order and jumps, and Inner sees only the variables bound
  before the let, so a lambda whose free variable E binds again needs no copy either. In a value going to a slot or a
  register it went through an exit, as frozen alternatives do. `thaws` counted a label's body as tail position,
  `kind` and `exits` saw through labels to Inner, and a fixnum parameter carried the fact that it may be past the
  greatest fixnum, as a let bound to an unchecked sum does. A continuation small enough to copy was still copied. The
  grammar then made every rule in place a continuation, without its estimate of the copies' size and the value join
  past it. 134 lines of code in the lowerer, 70 in `emit.shen` and 64 in `registers.shen`, for 28 fewer in the
  grammar. A typed record whose kind, one of six alternatives compiled in place, is followed by a rest too long to
  copy parsed in 18.6 to 18.7 ns against 19.5 to 20.2; the options header, whose continuations are copied, in 15.0
  to 15.4 against 15.0 to 15.1; JSON decoded 1 MB in 5.39 to 5.48 ms against 5.40 to 5.65, and an HTTP head in
  1.57 to 1.60 µs against 1.59 to 1.60. No label was made in the kernel, the programs of `make bench` or the kernel's
  tests, Prolog included, where a let-bound lambda is copied or used otherwise; only grammars made them. About 5% on
  a grammar shaped for it, where the value join already worked, is not worth the code. A thaw is an application of
  no arguments: one mechanism for both kinds of label might cost less, and was not tried.
- **The first byte read once, kept** (load 2.9 to 3.7, three rounds in turn, against the grammar above). Where two
  or more of a rule's alternatives begin with a byte, a number or a string, the rule reads the byte at its position
  once, or -1 at the end of the input, and each of those alternatives compares that with its byte and goes on from
  the byte after; the others are tried as before, each in its turn. The chain of alternatives stays as it was, so
  their order holds and no code is copied, and a streaming read waits for the byte once, as the first alternative's
  test did. Rejected above under the old protocol, where each alternative was a value tested for -1 by the next, it
  now saves what each alternative skipped would test: the options header 14.6 to 15.0 ns against 15.0 to 15.1, the
  Router Alert values summed by a recursive rule 24.0 to 24.5 against 26.3 to 27.0, the typed record of six kinds
  18.3 against 19.3 to 19.6, JSON decoding 1 MB 5.20 to 5.33 ms against 5.37 to 5.69, and an HTTP head level, 1.57
  to 1.61 µs against 1.58 to 1.61. 32 lines of code for 10. The header's own function is now about 8.5 of its 14.7
  ns; its untyped entry, `buffer.check` out of line and the driver's call take the rest.
- **Tail-recursive rules as loops, kept** (load 1.5 to 2.4, three rounds in turn, against the commit before). A
  rule's alternative whose last item matches the rule itself, giving that match's value as its own or none, with no
  guard, where every alternative after it is `<end>`, `<e>` or nothing, guard-free, ends in a tail call: the call's
  result is the rule's, its value in the state already, and the lowerer makes the rule a loop. Backtracking past such
  a call could give nothing else: only the end matches `<end>`, so where the items before the call matched short of
  it those after fail there too, and where they matched at it the call's own reaches one of them, which matches; an
  alternative of `<e>` or nothing means the call cannot fail. The Router Alert values summed by `(<alerts> Acc)
  <alert> (<alerts> (fx+ Acc <alert>)) := <alerts>; <end> := Acc;` took 15.1 to 15.4 ns against 23.9 to 24.1, its
  accumulator in a register; the other rows, JSON and HTTP level. 14 lines of code for 1. `tests/grammar.shen`
  checks the shapes that become tail calls, and that one backtracking to another alternative, or with a guard after
  the call or on the end, does not, each with main's results, and `tests/grammar_stream.shen` such a rule read a byte
  at a time.
- **Rejected: a cheaper entry, two ways** (load 4.5 to 11, against the commit before). The header's untyped
  `.parse` took about 6 of its 15 ns: itself about 3, `buffer.check` called out of line about 2, the driver's call
  about 1. First, the JIT cached memory in a slot as well as a parameter, where an inlined loop reads through the
  slot and does not write it, working it out again after each write of the slot and after each call; typed entry
  points, compiled after their rule as above, took the rule in. The loop's reads were then one compare and one load,
  but the hand loop's driver, which takes `buffer.check` and its loop in, holds the same storage in three slots, so
  each parse worked out three caches, and their registers pushed words to the native frame: `.parse` took 16.5 to
  17.2 ns against 14.7 to 15.1, and the hand loop 8.7 to 9.0 against 6.9 to 7.3. 42 lines of C for 11. Second, in the
  grammar alone: an untyped `.parse` that checks the view and makes the state, then calls in tail position a typed
  function that takes the rule in, with the storage a parameter, which the JIT caches as it is. The same driver
  timed it 15.7 to 17.2 ns against 14.9 to 15.7: the untyped part, calling `buffer.check`, reading the view's fields
  and passing boxed arguments, costs what the typed part saves. What would remain is the JIT's: one cache for a
  storage held in several slots, worked out on entering the loop rather than at each write, without taking registers
  from the loop's words; by the report of compiled loops above, nothing else would use it.

### Checked ranges, option loops and lookahead (2026-11-20, Apple M3 Max)

- **Typed entry over a checked range.** Giving the rule storage, absolute bounds and reusable state
  kept the whole-range check and failure callback. With two options, five interleaved rounds at load
  2.2 gave 10.9 to 11.4 ns over storage and 14.9 to 15.4 through `.parse-at`. In five rounds near load
  3, checking an IPv6 packet once and using the typed entry took 63.4 against 63.0 ns for one extension
  header and 295.3 against 322.5 for eight. Checking once and still using `.parse-at` took 67.7 and
  325.4 ns. The gain depended on sharing the bounds check across parses.
- **Repetition and recursion.** With `main`'s compiler, the original annotated networking option
  rules ran boxed because recursive alternatives could retry after a later no-match. Matching one
  option per iteration produced register loops with cached storage. In seven interleaved rounds
  at load 2.6 to 2.7, the IPv6 Router Alert case took 50.8 against 66.0 ns (42.7 by hand), 19 options
  took 111.5 against 211.4 (91.4 by hand), and TCP SYN took 54.2 against 80.1 (54.7 by hand). Sharing
  the kind and length also helped TCP. Forcing tail calls in the original rules gave TCP a register
  loop and about the same SYN time. The forced-tail IPv6 rule ran boxed and took 57 ns for Router
  Alert and 179 ns for 19 options.
- **Smaller trials.** Sending `(* _)` directly to the end of a complete view cut TCP's 39-byte padding
  case from 52 to 42 ns and did little with three bytes. Proving progress took a 200-PadN scan from
  362 to 338 ns and made little difference on ordinary packets. A simpler skip comparison took
  329 ns and changed the failure for an untyped fractional count. A native load and byte swap per
  binary field slowed a loop over 60 pairs of fields from 171 to 205 ns. JSON and HTTP controls
  varied by a few percent. A TCP shortcut for an empty options range saved 9 ns in `read-segment`
  and 0.5 to 0.9% of wall time in simulated 128 KiB transfers.
- **Shared first-byte regressions.** An earlier empty alternative could complete a streaming match.
  Peeking for later literal alternatives first made that match fail on a read error or window limit.
  Deferring the peek until the first literal alternative was tried fixed that case. A guard that
  changed the byte and then failed still left the old byte for the next alternative. Disabling
  sharing passed both reproducers and the grammar and streaming suites. In three interleaved pairs
  at load 2.4, extending the deferred peek to fallback variables and wildcards gave no clear IPv6
  speedup. One extension header took about 60 to 63 ns and eight took 310 to 318 ns in the two
  steadier pairs.
- **Removed the shared read** (later the same day, load 2.76 to 2.91). Each alternative has its own
  input tests again and keeps its failure label. The mutation and streaming cases fail on the old
  compiler and pass with separate reads. `make test-libs` passes.
  A narrower trial shared a byte across adjacent one-byte literals whose only remaining test, if
  any, was a `require` over literals. The streaming version used separate reads. The trial found
  one such group in these libraries, JSON's `null`, `true` and `false` alternatives.
  Times are medians from seven interleaved rounds in sealed programs, in microseconds per decode or parse.

  | Workload | Old sharing | Separate reads | Narrow sharing |
  | --- | ---: | ---: | ---: |
  | JSON with 64 objects | 19.63 | 20.24 | 20.05 |
  | JSON with 192 literals | 3.62 | 4.09 | 3.91 |
  | HTTP request head | 1.59 | 1.57 | 1.61 |

  The narrow version recovered about 1% on the objects and 4.5% on the literal array. That gain
  was too small for the extra compiler code and separate complete and streaming paths.

### Rejected: a module's arities recorded before its sources load (2026-11-16, Apple M3 Max)

Scanning every source first would cost a second read and could miss macro-expanded definitions or names that
depend on a namespace introduced by an earlier source. There were no calls through `fn` into later sources in the
`source-deps` and `source-facts` examples. Ordering buffer's sources already reduced three million `copy!` calls
from 0.236 to 0.088 s (2026-11-17), so the loader keeps its single read.

### Typed modules (2026-11-17 and 19, Apple M3 Max)

Sealing only the module gave optimized field reads, while sealing `numbers` gave register arithmetic.
`(typed)` loads dependencies sealed and compiles the module under `(optimise +)`. Already-loaded dependencies
keep their mode and the caller's settings come back. A failed typed load unseals its own definitions to permit
retry. Tracking in the higher-level wrappers missed direct `shen-jit.install` calls. The shared runtime
installation path records names before publishing, and the retry tests cover all six definition forms while
keeping successfully loaded dependencies sealed.

**The libraries sealed wherever they load** (2026-12-03, Apple M3 Max at load 3 to 3.5, against main b3a4803d). A
typed module's calls into a module already loaded unsealed are not inlined, and `buffer` and `numbers` loaded
unsealed wherever an untyped library, `io` or `json`, loaded them first: `net/ipv4`'s checksum of a 1,500-byte
packet took 220 to 236 ns under `-m net/ipv4` and 801 to 821 where `-m buffer`, `-m io` or `-m json` came before
it, and a typed Myers search, under "Local Git repositories", 50% more. The loader now seals a library that comes
with Shen/JIT (`library?`) wherever it loads: 221 to 228 ns under each. Loading costs
the same, medians of nine alternated: `-m buffer` 25.2 → 25.2 ms, `-m io` 48.6 → 47.7, `-m json` 97.2 → 95.9,
`-m http/server` 130.7 → 127.8, `-m net/udp` 93.2 → 94.2, `-m git` 153.9 → 148.8. Untyped code over the libraries
gains from direct calls: 430 KB of JSON decoded and encoded 300 times, 2.69 to 2.88 → 2.45 to 2.67 s, five runs
alternated. A library's functions can no longer be redefined, as the kernel's cannot, which three tests did:
`tests/http_listener.shen` replaced `socket.readable?` with one that fails, and now spoils the server's count of
connections accepted before a waiting client is admitted, so the listener still closes its own socket; `tests/smt.sh`
and `tests/refine_contracts_refused.shen` replaced `buffer.length` to check that `refine` forgets what it knew of
it, which `tests/smt.sh` now checks is refused, and `tests/cli.sh` that `option` loads sealed.

### Module budgets and published rules (2026-11-17 to 19, Apple M3 Max)

- Each source starts its own inference count. Adding independent sources together had put `http/listener` and
  `process/io` above two million inferences with early struct outcomes. A descriptor can set the source limit,
  and caller counters and limits come back on success or failure.
- The innermost loading module owns each datatype registered through `shen.rules->prolog`. The existing load stack
  suffices after a nested load returns. A module publishes only its own rules that are still active at the end.
  `include` changes a source's scope and failed loads publish no rules. The tests cover private rules,
  nested loads and retries.
- Move the 27 handwritten HTTP clauses and eight communication and pipeline clauses to their owning modules.
  The rule-scope tests cover the resulting dependency boundaries.

### Shared library defaults and declarations (2026-11-19, Apple M3 Max)

Reuse `io.finish` for process and file cleanup, preserving the progress count on close failure after a successful
transfer. Share HTTP limit builders while keeping validation at each entry point. Group equal numeric signatures
in declaration order. Typed HTTP request, request metadata, streaming response and grammar clients each kept
their earlier counts at 7,146, 3,400, 3,640 and 12,663 inferences on one executable.

### Numbers by operator, not by subtype (2026-11-14 and 16, Apple M3 Max)

`numbers` provides separate `fixnum` and `float` types with `fx` and `fl` operators. Distinct operators give
arithmetic a single type. Loading the module added about 1% inferences to ten kernel typed programs in one
process (1,838,779 to 1,860,901), with best-of-five times of 124.4 and 121.1 ms. Its prefixed operators and the
type names the lowerer recognizes stay global after loading.

- **Rejected: subtypes of `number`.** The ten programs took 2,430,349 inferences and 138.4 ms, against 1,838,779
  and 124.4. In the n-body force function a chain of float bindings took 2,036,363 against 4,869 as `number`.
  Ascriptions cut it to 13,505, while distinct operators took 5,885 without them.
- **Rejected: rules typing ordinary sums.** A curried `(+ X Y)` or subtraction in a rule conclusion was mistaken
  for a Prolog mode. The `shen.cons-form-respect-modes` override fixed that case but was unnecessary with
  separate operators, whose bodies inline to the arithmetic the lowerer recognizes. See "Bytes counted in
  fixnums" below for the later attempt to widen results and overload sums.

### Floats, not reals (2026-11-16)

- **Why.** The docs called a non-integer number a real, and so did the instructions, the native DSL and the C API
  of release 0.8, while the type typed code writes is `float`, with `fl+`, `fx->fl`, `floats` and `shen-jit.float`,
  and the kernel's reader parses one as `shen.<float>`. Two words for one thing confused a reader, and a double is
  no real number anyway: it rounds, and has NaN and infinities.
- **What.** "float" everywhere but this log's earlier entries and released sections of the changelog: the docs; the
  instructions `real-number` to `word-from-real`, now `float-number` to `word-from-float`; the native DSL's `real`,
  `real-box` and `return-real`, now `float`, `float-box` and `return-float`; the C API's `shen_is_real` and
  `shen_make_real`, now `shen_is_float` and `shen_make_float`, in the same slots of the function table; the
  runtime's own names, such as `T_FLOAT` and `float_place`; the heap type's name in the out-of-memory message; test
  names, and the contract examples' and Shen/Scheme's results for them with them. Old names are not kept as
  aliases: the libraries' moves into directories kept none either. Left as they were: other senses, `realloc`,
  "real-time", `realpath`, a real server or clock, SQLite's REAL storage class, `(get-time real)`, which
  Shen/Scheme accepts, and stlib's `real`, a complex number's real part.
- **Checked.** Names only: the kernel's lowered code is the same. `make test-core`, `test-libs` and
  `test-differential` pass; generated files match under the earlier release and Shen/Scheme.

### Typed definitions compiled with their types (2026-11-14 and 16, Apple M3 Max)

Under `optimise +`, the port runs the kernel's annotator on checked definitions after factorising and marks the
body before lowering. Unmarked `type` syntax cannot authorize unchecked struct reads. Using the presence of
`type` as the signal made an untyped reader crash when given an integer and changed the result of arithmetic
on a hand-written ascription. The mark also excludes definitions emitted by macros or datatypes that did not
themselves typecheck.

- Strip annotation wrappers before the ordinary lowering recognizers. They had obscured a final `true` and
  pushed small functions past the inlining limit. All 152 tested kernel definitions lowered identically with
  and without annotations. Annotating the ten typed programs took 125.0 versus 120.5 ms without it (best of
  five alternating runs).
- Keep typed analyses off the untyped path. Applying them to 548 kernel definitions added about 27% to
  lowering time (115–124 to 148–152 ms) and about 3% when loading Datalog.
- Scope the marker only around definitions. Wrapping ordinary expressions in the restoring error handler
  loses their backtrace. Annotations on shadowed variables cannot be trusted without checking their binding.
- **Rejected: one pass for a typed definition's kinds, registers and body** (2026-11-22, Apple M3 Max, load 2.5 to
  4.3). From an outside agent's branch, reviewed and measured that day. Fusing `param-kinds`, `registers-for?` and
  `untyped` gave the same kinds and body on 100,000 generated trees, but set the registers flag only from a `type`
  form or a typed field's read, where `registers-for?` takes `float`, `fixnum` or `word.t` anywhere: a definition that
  only calls the numbers library's `fixnum` or `float` stopped trying registers, and a typed callee was no longer
  inlined into it in float registers. `tests/typed.shen` has the case. Kept from the same commit: walks that stop at
  the first match (`reads?`, `reads-register?`, `frozen-binds?`, `var-occurs?`), and `mark` without its
  non-tail-recursive insert.

### Floats in registers in typed definitions (2026-11-14, 15 and 16, Apple M3 Max, against the commit before)

The third step towards typed programs: the lowerer keeps floats unboxed where the types say a parameter is one.

- **What is unboxed.** A definition with annotations whose parameters include a `float`, or that has a float
  literal, `shen-jit.f64` or `shen-jit.float`, is lowered first with its floats in the float registers hand-written
  native code has: `float` parameters read with `float-number` on entry, arithmetic and comparisons of two floats,
  reads and stores of floats in bytes, and `let`, `do` and `if` whose value is a float, each boxed only where it
  goes into a slot. Its own sealed tail calls go back to a `loop` with `again`, the float arguments moved to their
  parameters' registers after all are computed. About 230 lines of code in the lowerer, with no change to the JIT,
  which already compiled those instructions for code written by hand.
- **When it is kept.** Registers keep nothing across a function call or into a handler, so code with a `call`,
  `call-sealed`, `call-value` or `push-handler` is lowered again as usual, but for calls on the way out ("Calls on
  the way out of register code", below). So is code that computes nothing with a float in a register: a typed
  `(map (/. X (* K X)) Xs)` only read `K` to box it again for the closure. Deciding from the code made rather than
  from the source needs no second account of what inlining and the factoriser's jumps make of a definition; an
  ineligible one is lowered twice. Running out of registers, and a loop value no register can take, raise
  `no-register`, and only that makes the code again boxed; any other error raises, so that a bug in the lowerer
  does not give boxed code quietly, only slower.
- **Reads stay checked.** Every float read from a slot is `float-number`, which checks and converts, so the types
  choose what goes to registers and never what memory is read. An untyped caller passing an integer for a `float`
  gets it converted at entry, and a string raises there, as arithmetic on it would; a typed caller cannot. The
  proposal had a `float` parameter read unchecked; a check per call costs nothing in a loop, which reads its
  parameters once.
- **Two floats or two fixnums.** Arithmetic and comparisons in registers take two floats or two fixnums
  (`float-kind?`, the `float` walker and `into`). A mix is boxed, as `+` does it, and its result, if a float is
  needed, read with `float-number`; a sum of fixnums stays fixnum arithmetic, checked. Typed code mixes kinds only
  through `number`, as `float` and `fixnum` are no `number`, and the typed programs never do. Converting the other
  operand to a double, or sending an integer operand of float arithmetic back through the float walker, would give
  other results than untyped code: the float 9007199254740992 below the fixnum 9007199254740993 false for `<`; in
  `(+ (fl->number X) (+ (fx->number A) (fx->number B)))`, the inner sum of two fixnums added as doubles, so 0.5 plus
  2^53 + 1 plus 1 9007199254740992.0, where untyped code gives …994.0, and at the fixnum limit 2.3e18 where untyped
  code raises integer overflow; and the same for a C function of doubles given `(+ P Q)` or `(* P Q)` of numbers
  (2026-11-15 and 16). Tests cover all four relations in both orders, positive and negative precision boundaries,
  fixnum limits, an operand known only as `number`, and the mixed sums and C calls, through `shen-jit.apply` rather
  than inlined.
- **A value's kind in one walk** (2026-11-16, load near 4). One `kind` gives float, word or slot in one walk, and
  `float-kind?`, `word-kind?` and `kind-of` ask it; the tests for unboxing and for comparisons in registers ask it
  once for each operand. **Rejected: the two predicates walking a `let` by asking `kind-of`** the bound value's
  kind, which asks both of them again, so each level of `let`s nested in a value doubles the work, and inlined
  calls' arguments are such `let`s: a float definition with d nested value `let`s took 0.25 ms to lower at d = 8,
  3.1 at 12, 12 at 14, and 73% of lowering the tracer's `trace.samples` was in these functions. The typed code of
  the 83 benchmark and test definitions is the same either way, but for variable names.
- **float is a primitive.** `float` had a branch raising its error, a call, and a float literal, which kept it from
  inlining, so every function converting an integer called it. `shen-jit.float` does the conversion in C, and in a
  register `float-number` does it. The module defines `float` as it, which inlines where it is sealed.
- **`flsqrt`** is a primitive, `shen-jit.sqrt`, `float-sqrt` in a register, so the n-body force function, which
  called C's `sqrt` through the FFI, keeps its floats there.
- **`shen-jit.float` inline.** The float operators pass each operand through `shen-jit.float`. A definition that
  stays boxed, such as the spectral norm's row loop, which calls the element function, then called C for every
  operand: 147 ms against 84.1 with the subtypes' `+` and `*`. Compiled code passes a float on with a type test
  and leaves integers and errors to C: 94.0. The rest is that test per operand. Dropping `shen-jit.float` where the
  operand is known to be a float would need the kinds of the variables inlining binds, in boxed code too; not
  tried.
- **Float literals inline outside stage 0.** A body with a float literal was never inlined, for stage 0's sake,
  whose host may print the literal's last bits differently. Code compiled at run time has no such problem, and typed
  helpers such as the spectral norm's matrix element have floats. The boxed numeric programs did not move (below).
- **Measured** with `make bench-numeric`'s programs written as typed Shen, built with `shen-jit build`
  (`tests/bench/numeric-typed.shenmod`), with the `fl` operators, `flsqrt` and `shen-jit.float` inline: best of
  three alternating rounds, load near 3, in ms, every check equal to the last digit.

  | Program | C | Boxed | Typed | Registers by hand |
  | --- | --- | --- | --- | --- |
  | matmul | 35.9 | 324.2 | 94.9 | 41.4 |
  | mandelbrot | 14.0 | 76.9 | 23.1 | 15.4 |
  | spectral | 7.0 | 122.3 | 94.0 | 13.1 |
  | nbody | 1.0 | 35.4 | 15.7 | 1.5 |
  | heat | 22.1 | 525.3 | 154.3 | 44.1 |

  The matrix product's dot product, the Mandelbrot iteration and the grid's cells are register loops. What is left
  against the hand-written versions is integer index arithmetic in tagged slots, with overflow checks, and the
  loops around the inner one, which call it. The spectral norm's element function, 33 nodes with `fl` and `fx`
  operators, is past the inlining limit, so the row loop calls it, and only the element is in registers; at a limit
  of 48 for bodies of primitives it inlines, and its row loop takes 40.0 ms ("Up to 48 nodes", under the lowerer's
  "Sealing and inlining"). With the subtypes' `+` and `*` (rejected, above) and C's `sqrt` through the FFI, best of
  three alternating rounds at load near 4, with the boxed programs before and after this step:

  | Program | C | Boxed, before | Boxed | Typed | Registers by hand |
  | --- | --- | --- | --- | --- | --- |
  | matmul | 36.5 | 321.4 | 327.2 | 95.4 | 43.0 |
  | mandelbrot | 14.2 | 77.5 | 77.1 | 22.8 | 15.7 |
  | spectral | 6.9 | 124.5 | 123.2 | 84.1 | 13.1 |
  | nbody | 1.0 | 35.4 | 35.4 | 35.0 | 1.6 |
  | heat | 22.4 | 524.8 | 528.2 | 157.1 | 44.0 |

  Spectral took less there, as `+` and `*` passed no operand through `shen-jit.float`, and n-body far more, as its
  force function called C and stayed boxed.
- **Elsewhere** (`make bench` and `make bench-independent`, against the commit before, load average 2 to 4). The
  suite's 67 benchmarks: geometric mean 1.00, each from 0.93 to 1.05, no result different. Startup 3.79 against
  3.82 ms, medians of 40; the kernel's tests 182 ms on both; extension tests, the standard library and THORN within
  1%. The contract examples, which mostly compile, took 14.24 against 14.17 ms (medians of 40) with each definition
  walked once for type forms, and 14.71 against 14.42 walked twice, once to take them out and once for float
  parameters. The executable is 18 KB larger.

### Fixnums in word registers in typed definitions (2026-11-14, Apple M3 Max, against the commit before)

Typed numeric loops were 2 to 10 times the hand-written register versions, with only their floats in registers:
every index was a tagged fixnum in a slot.

- **First, what words would gain.** The grid relaxation's cell loop written by hand, under the typed program's
  outer loops: indices in slots as tagged fixnums 170 to 180 ms, in word registers 53, typed 165.
- **Overflow.** Word arithmetic wraps where fixnums raise, so the JIT has three instructions, `fix+`, `fix-` and
  `fix*`, that raise "integer overflow" for a result that is no fixnum: a range check, and for a product the 64-bit
  overflow flag too. The lowerer keeps `fixnum` parameters, and `+`, `-`, `*` and the bit operations over two
  fixnums, in word registers, beside the floats.
- **What the checks cost.** The typed loop, copied and edited: 132 ms as lowered, 117 with its constant 0.25 read as
  a constant rather than from a slot, 53 with no overflow checks at all, and 67 to 72 with only the loop counter's
  checked. The last sum or difference of an index into bytes has no check: of two fixnums it cannot leave 64
  bits, and one past the fixnum range is past the end of any bytes, which the access raises for; the message is
  the access's rather than `integer overflow`. A product keeps its check, as it can wrap into range. `fix+` and
  `fix-` test only the range, as fixnum operands cannot overflow 64 bits.
- **Registers as a stack.** The n-body force function ran out of float registers once each store kept the registers
  its inlined `nb.put` bound: registers taken by an expression's temporaries, by a statement, or by a value boxed
  into a slot go back once it is done, and statements see through the `let`s an inlined body binds its
  parameters with, so a stored float stays unboxed.
- **Loop arguments straight into their registers** when no later argument reads that parameter: the matrix
  product's accumulator had gone through a new register and a move each time round, 94 against 69 ms.
- **Constants.** A number argument replaces its parameter in an inlined body, as an integer did, so the
  constant of `(fl* 0.25 X)` is the code's and not a variable; `(shen-jit.float K)` of a literal folds; an inlined
  body that is then a constant, with no parameter left, is that constant. The last of these also shortens the
  kernel's own code at stage 0, where an inlined `(fail)` was loaded into a slot before being compared.
- **Measured** with `make bench-numeric`, best of three alternating rounds, load near 4, in ms, every check equal
  to the last digit; boxed programs unchanged.

  | Program | C | Typed before | Typed | Registers by hand |
  | --- | --- | --- | --- | --- |
  | matmul | 37.5 | 96.6 | 55.8 | 44.3 |
  | mandelbrot | 15.2 | 23.1 | 18.5 | 15.6 |
  | spectral | 6.9 | 39.4 | 20.4 | 13.5 |
  | nbody | 1.2 | 16.1 | 12.3 | 1.7 |
  | heat | 22.8 | 154.9 | 51.7 | 44.5 |

  `make bench`, three rounds: geomean 0.99, no result differences. `make bench-independent`, 7 rounds: every row
  within 2%. The n-body force function is in registers but called once per pair, and its loop is not, which is
  what stands between it and the hand-written version.
- **Shifts by a computed count, and counts of bits** (2026-11-20, Apple M3 Max, against 43f4ae5). Register code
  shifted only by a constant and had no `clz`, `ctz` or `popcount`, so each of those boxed its words, called
  the primitive and read its result back. A presence map's walk on the networking branch, `net/marks`, does all
  of them at every read of the map, which then cost about 11 ns. The JIT has five more instructions: `fix-shl`
  and `fix-sar`, which test the count as unsigned against 63 and raise the primitive's error out of line, as
  `fix+` raises for overflow, and `fix-clz`, `fix-ctz` and `fix-popcount`, which count as the primitives do in a
  fixnum's word, the last by adding counts side by side, as SLJIT has no instruction for it. A constant count in
  range keeps `word-shl` and `word-sar`; one past it is tested as any other. A typed loop of a computed shift
  right and left and a `ctz` each round, 20 million rounds sealed: 55 to 60 ms against 25. On the networking
  branch's own code, built by each compiler, seven rounds alternated at load 10 to 15 (another job ran), ns per
  idle poll and deadline query: 256 slots with 4 open 294 against 270, 4 of 8 open 346 against 327, all 256 open
  7507 against 7452, TCP's lossy run 160.4 against 159.9 ms: the maps are read seldom there, as each scan tests
  the next slot before reading one. On the Ryzen 5 5600X (Hyper-V guest, Ubuntu 20.04, gcc 9.4), pinned to one
  core at load 0.5, seven rounds alternated: the loop 77.8 against 43.3 ms, and the same networking rows level
  within 5% either way (396.5 against 380.2 ns, 459.5 against 481.3, TCP's lossy run 304.2 against 305.7 ms).
  So the gain is in typed loops that do such bit work themselves; the code that showed the gap no longer leans
  on it. `test-core` passes there and under Rosetta, with cases that compare each instruction with the
  primitive, a count of 64 and of -1 among them. Boxed code and the generated files but the lowerer's own are
  unchanged.

### C functions of doubles called in registers, and registers across calls (2026-11-14 and 15, Apple M3 Max, against the commit before)

- **Through the stub,** a foreign call in a typed loop cost about 15 ns: the loop stayed boxed, as it called a
  function, and the stub converted each argument and boxed the result. 10 million calls of `sin` took 243 ms
  against 44 in C; of C's `sqrt` 150 ms, against 6.4 for `flsqrt` in a register.
- **Directly.** `lib/ffi.shen` marks a function of one to three doubles giving a double, neither blocking nor
  variadic, with the property `shen-jit.foreign-floats`, and in typed code a sealed call of one is
  `(float-call1 R F A)`, `float-call2` or `float-call3`: the JIT loads the address from the function in the cell,
  found at the first call as the stub does (`ffi_address`), saves the registers C does not keep, and calls it with
  the arguments in float registers. As it is a call to C, which keeps nothing of the program's, the definition
  keeps its registers. `sin` 52 ms, `sqrt` 13.3. A direct call does not save `errno`; libm sets it seldom, and
  saving it would cost another call.
- **The claim is the procedure's** (2026-11-15). The property pairs it with the installed procedure, as a struct
  reader's field does ("Struct fields read with no check in typed definitions", below): a property of the name
  alone would have an ordinary function that replaced a foreign one, and was sealed, called as a native one.
- **Calls of no arguments taken for C calls** (2026-11-19). The lowerer compared a sealed call's argument count
  with the property, taking 0 where there was none, and `lib/ffi.shen` recorded 0 for a C function not of
  doubles. A sealed call of no arguments that was not inlined, as one written before its definition is not, or
  of a C function of none, was then taken for a call of doubles, and `float-call`, which knows one to three,
  failed as a partial function, whose question, whether to track it, waited on standard input: a test run from
  a terminal hung. Both now take -1, which no call matches, and `tests/typed.shen` calls one of each.
- **Registers across calls of functions: not built.** All guest code runs in one native frame, guest calls being
  jumps with the guest frame pointer, so the words where the JIT saves raw registers around C are shared by
  every function, and a callee would overwrite its caller's. Keeping them would mean saving them in the guest
  frame, where the collector reads every slot as a value, a float as two fixnums, and working the memory caches
  out again after each call. What it was to help went otherwise: the spectral norm's element now inlines, and
  the n-body force function calls `flsqrt`. What is left of the n-body gap, about 30 ns a pair against 4 by
  hand, is the call of the force function itself and its entry, which saving registers would not remove.

### Struct fields read with no check in typed definitions (2026-11-14 and 15, Apple M3 Max, against the commit before)

The fourth step towards typed programs: a call of a struct's reader that typechecked reads the field with no check.

- **First, what it could gain.** A measurement-only build whose JIT left out the check of every `<-address` at a
  constant index: 10,000 passes over 1,000 structs, reading four fields of each, 33.6 ms against 23.9 (best of
  five, three alternating rounds). The check is the combined type and length test ("One test for a vector and its
  length", under "Allocation, lists, vectors and strings"), a header load, a subtraction, a test and a branch for
  each read.
- **How.** `defstruct` records each reader's field's place as the property `shen-jit.struct.field`. While the
  lowerer normalises an annotated definition, `shen-jit.lower.*typed*` is set, and it stays set in the inlined
  body of a definition that was annotated too; a call of a sealed reader there becomes `(prim D shen-jit.field O
  (const K))`. `shen-jit.field` follows `raise-cond` past the primitive table, as a primitive only the lowerer
  makes: every analysis of `prim` in the JIT already covers it, where an instruction of its own would have needed
  six places. The JIT makes it one load; the checker of hand-written code refuses it, having no arity for it.
- **The claim is the procedure's** (2026-11-15). The property pairs the field's place with the installed procedure,
  whose identity the lowerer checks, and struct expansion records the places after installing the readers, so even
  a raw KL replacement invalidates the claim: one of the name alone would outlive a replaced and then sealed open
  reader, and a reader returning 42 would still read field 7 in a typed caller. The annotations
  follow the same rule and are published once the definition is installed, so a rejected redefinition does not mark
  the old untyped body as checked or replace its recorded source. Saved-image tests compile fresh clients after a
  reload and still read fields unchecked and call C directly.
- **Not checked.** The proposal also refused datatype rules that conclude a struct type and checked the results
  of untyped functions declared to return one. The owner decided against both: a program's rules and
  declarations are its own claims. Untyped code passing a non-struct to a typed definition then reads the wrong
  memory; `docs/modules.md` says so.
- **Writes keep their check,** which is also what refuses a store into a vector shared between isolates; storing a
  heap pointer there would leave other isolates holding one into a heap they cannot see.
- **Measured** on the same loop written as typed Shen, its structs typed `fixnum`: 30.1 ms against 40.9 untyped,
  best of five in three alternating rounds, about a quarter less. The vector of structs is read with
  `<-vector`, whose index is a `number`, so the typed loop writes `(fx->number (fx+ I 1))`, the conversion
  costing nothing.

### Struct reads checked once per value, rejected for typed code (2026-11-16 and 17, Apple M3 Max at load 3.5 to 5.8, against the build without it)

- **Why.** A typed definition reads a struct's field with no check, so untyped code that passes it something else
  can crash it. Checking each read costs 0.25 ns a read, 40% on a loop that only reads fields. The question was
  whether checking each value once, as `cons?` makes `hd` and `tl` free, would come close enough to drop the
  unchecked read, and with it any trust in what untyped callers pass.
- **The prototype.** A primitive, `shen-jit.struct-ref`, reads field K of a struct with tag T, testing that the
  value is a vector longer than K whose element 0 is T; readers used it, typed and untyped. The JIT kept, per slot,
  the tag that a read or a `shen-jit.tagged?` test had found, as it keeps known pairs, and through register code,
  so that later reads from the slot were one load. Every case that crashed raised instead, a struct of another
  kind too, and the suites passed but for the tests of the old code.
- **Measured,** eight alternating rounds against the build without it. Typed: four fields of each of 1,000 structs,
  10,000 times, +13% with fixnum fields and +15% with numbers; the typed loop over a buffer view +20%, and +25% with
  its length read once; the typed list workloads, the numeric programs and the tracer unchanged. Untyped and sealed:
  the four fields -16%, buffer building -5%, a view's length -15%, JSON and HTTP parsing -1 to -3%. Untyped and
  open: buffer building +10 to +16%, a view's length +20%, JSON encoding +6%: a reader that is not inlined runs
  its own body at every call, which now compared the tag as well, with nothing known across calls.
- **Rejected:** typed code paid one check for each value where it paid none, all of the cost where it uses structs
  most. Facts that end at a loop's head made the view loop check its view each round; a check before the loop
  would recover that, but only the lowerer could place it, as it raises earlier, and a loop over many structs
  still checks each. Typed code keeps the unchecked read; untyped callers check what they pass, in wrappers that
  `docs/modules.md` describes.
- **Also considered** (2026-11-16): checking a struct parameter's tag at a typed definition's entry. It would cost
  once a call, but covers only structs passed directly, not those reached through a list or a field.
- **Done for untyped code instead:** "Known struct lengths", under "Registers and caching", tests that the value is
  a vector at least as long as its struct, without the tag, so that open code loses nothing.

### Unboxing in typed code without its test, rejected (2026-11-17, Apple M3 Max at load near 3, against the build with it)

- **Why.** A typed program is trusted to be what its types say, and the only tests of a type left in its
  register code are where it takes a value from a slot: `float-number`, that it is a float, and `word-number`, that
  it is a fixnum. The other tests there are what the types do not give: overflow, division by zero, a word too big
  for a fixnum.
- **Measured** with a build whose JIT left both tests out, `make bench-numeric`'s typed programs and the tracer,
  twenty alternating rounds, medians, every check equal: matmul 42.30 -> 42.10 ms, mandelbrot 17.34 -> 16.84 with
  minimums of 16.60 and 16.55, spectral 11.23 -> 11.09, n-body and heat unchanged, the tracer 411.1 -> 411.5. The
  tests run where a value enters a definition or comes back from a call, not in its loops, so they stay.
- **Found on the way:** without the tests the tracer crashed. Its untyped driver passes `(* 1.0 N)` to a float
  parameter, which the reader makes an integer, and the test converts it, as `docs/modules.md` says.
- **Checked at the same time:** one program built with and without `(typed)`. Typed, its typechecked definitions
  and a library's (`buffer.index`) are compiled with their types, its struct read has no check and its loop is in
  registers; untyped, none of them. `tests/cli.sh` builds both.

### Tests that types prove, in typed code that calls functions (2026-11-17, Apple M3 Max at load near 3, against the build with them)

- **Why.** A typed definition that calls a function keeps no registers, and the lowerer erases its types, so it
  compiles as untyped code: its fixnum arithmetic tests both operands' tags, a list match tests `cons?` after
  `= []` has failed, and a Boolean from a call is compared with `false`, then with `true`. The types prove all three.
- **Workloads,** typed, built with `(typed)`, every list pattern testing `[]` first: `fib` 34; `tak` 24 16 8 ten
  times; naive reverse of 300 numbers 600 times; a non-tail sum of 20,000, 1,500 times; merge sort of 20,000, 20
  times; counting 24 symbols in 20,000, in a list of structs, 60 times; membership of 20,000 symbols, 300 times.
- **Measured** with a JIT that left those tests out of these definitions alone, twenty alternating rounds, every
  check equal, in two layouts and once with only the arithmetic's tests left out: `fib` 31.5 -> 29.0 ms, `tak`
  48.5 -> 43.5, from the arithmetic alone; naive reverse, merge sort, counting and membership within 2%, and the
  sum 2 to 6% slower in every run, also with only the arithmetic's tests left out, not looked into.
- **Rejected:** leaving out the `cons?` and Boolean tests, which gain nothing. The arithmetic's tests gain 8 to 11%
  on recursion over fixnums that calls functions, and nothing on lists; a fixnum operator in typed code compiled
  without them would take a primitive of its own in the lowerer and the JIT. Not built.
- **Fixnums in registers across calls** would remove little more for such code: a fixnum in a slot is the machine
  word shifted by two, so its addition, subtraction and comparison need no untagging, and what registers would
  save beyond the tag tests is reloading a slot. Floats are another matter, boxed at every call; not measured.

### Calls on the way out of register code (2026-11-16, Apple M3 Max, against the commit before)

- **Why.** A typed loop that checked its input with `(error "negative index ~A" I)` was boxed: the message is made
  by calls, `shen.arg->str` among them, and code with any call went back to boxed code, as registers keep
  nothing across one. Validation inside loops is ordinary code, and a typed program calling the untyped libraries
  meets it too: `buffer.u8` raises so.
- **What.** After a call, nothing needs the registers if every way on leaves the definition, by a return, a tail
  call or `simple-error`, before it reads or writes one or goes back to a loop. The lowerer walks the code from each
  call, following jumps, up to 4000 instructions, past which it takes the call to need them. The JIT needed nothing:
  it keeps its own state across calls from the code it sees, and nothing reads a raw value after such a call. A
  typed body whose code calls so is marked `calling` rather than `typed`, and inlines two levels deep, not at any
  depth as a typed body that calls nothing does ("64-bit words, and typed bodies inlined at any depth", below): its
  calls could reach it again, where a typed body that calls nothing cannot.
- **Measured,** a typed loop of 50 million rounds with such a check, built as a typed program, three runs each: 0.35
  -> 0.031 s. Of 126 typed definitions in the benchmarks and the tests, only the three new ones differ.
- **Also looked at.** Of the numeric programs only `sn.power` is boxed, calling its row loop 40 times a run, which
  costs nothing measurable.
- Tests in `tests/typed.shen`: such a loop, its result and its message, and a helper raising so, inlined into a
  loop that keeps its registers.

### Typed access to memory and vectors, fixnum division, and inlining into typed loops (2026-11-14 and 16, Apple M3 Max, against the commit before)

- **Typed access.** Every typed numeric program had declared the byte primitives itself, over a type of its own, and
  wrapped vector indices in `fx->number`. `numbers` types `shen-jit.u8` to `shen-jit.f64!` over
  `buffer.storage`, `lib/buffer.shen`'s name for a byte buffer or a pointer to memory, with fixnum offsets, and adds
  `fx<-vector`, `fxvector->` and `fxlimit`; `memory` types `memory.alloc` as giving `buffer.storage`. Both namespaces
  list `buffer.storage` as external: unlisted, it became `numbers.buffer.storage` and `memory.buffer.storage`, and
  the benchmark failed to typecheck. Reads of integers at a fixnum index go to word registers as `word-load8` and
  the others.
- **`fxquotient` and `fxremainder`,** truncating as C does, over the primitives `shen-jit.quotient` and
  `shen-jit.remainder`. In code with registers the primitives are boxed, as any other, with the same results and
  errors, which `tests/typed.shen` checks. **Rejected** (2026-11-16): instructions of their own in word registers,
  `fix-quotient` and `fix-remainder`, with SLJIT's signed divide and a slow path for a zero divisor and the overflow
  of the least fixnum by -1: two opcodes, about 35 lines in the JIT and the lowerer, which no program or log entry
  measured, as none of the typed programs divides fixnums in a loop.
- **Inlining into typed loops.** The n-body force function is in registers but has `let`s, so it is no body of
  primitives alone, and at 200 nodes past any limit: its loop called it once per pair and stayed boxed. A typed
  definition whose code keeps values in registers, and so calls nothing, carries an inline body of up to 400
  nodes, marked typed, which only a definition with `float` or `fixnum` parameters inlines. Each statement of an
  inlined `do` gives its registers back once done, as that loop runs out of them if they are kept until the
  outermost is done. Constant products fold, as sums do, so `(fx* 3 8)` in an inlined offset is 24.
- **Measured** with `make bench-numeric`, typed, best of three alternating rounds, load near 3: nbody 12.5 -> 4.3 ms
  (by hand 1.7, C 1.2), the others and every boxed program unchanged, every check equal. `make bench`: geomean
  1.00, no result differences; `make bench-independent`: every row within 2%.

### Three faults of hoisting invariant word ops, fixed after review (2026-12-01, Apple M3 Max, against `simplifications` `b8f6831d`)

- **A register a let shares, given back.** In `into`, `(let X V (if C Then Else))` where Else does not read X let Else take back X's register when it was the last taken. `bound-to` binds X to V's register, and for V a variable that is the variable's own register: Else then wrote over a variable still read after the `if`. With `(let X Y (if (fx> X 3) 7 (fx+ (fx* A A) 100)))` before a read of `Y`, `main` `063db586` gave 200 for 101 as an operand and 0 for 1 as a loop's argument, and the clause is the same in 0.13. The `[let X [var Y] Body]` clause added to `in-register` below mended the operand but made an inlined call that gives its argument such a share too: `(let X (same Y) ...)` gave 218 for 110. Now Else takes the register back only when binding X took it (`took?`, against the registers' counts before `bound-to`).
- **Too few registers left, boxed.** The cap of 12 word registers counted the parameters and fields but not what the body needs: three values computed before a loop over six byte reads made the whole definition boxed, where without them it ran in registers. `unboxed` now makes such a loop again without values computed before it when it runs out of registers (`unboxed-ahead`), which costs a second lowering only then.
- **Checked before the loop, unchecked in it.** A value computed before the loop is checked (`fix-`, `fix+`, `fix*`), but the loop computed some of them unchecked: the difference an index of bytes ends with (`index-of`, `word-`), which the access's own test raises for after a store's value is computed, and a `+` among the loop call's arguments over a variable they read bytes at (`indexed`) or into a stepped parameter (`stepping`). A store `(u8! B (fx- Hi Lo) V)` whose `V` writes, with `Hi - Lo` past the fixnums, raised "integer overflow" before `V`'s write instead of the index error after it. The walk (`pure-prefix`) now takes no op that an index ends with (`index-tail`), stops at an access after its index, and takes no `+` among the own call's arguments (mode `own`).
- **Checked.** Each fault has a case that fails on `79204115` and passes now (`tests/typed/loops.shen`, `tests/buffer_guarded.shen`); the code of 57 typed definitions (`tests/bench/numeric-typed.shen`, `trace-typed.shen`, `tests/buffer_loop.shen`) is the same as at `79204115`, `buffer-loop.sum16` included, so the bytecode and timings of the entry below stand.
- **Against 0.13**, for the changelog: ns a byte over 1 MiB, 200 passes, sealed under `(optimise +)`, 5 interleaved runs, medians, at load 2.5. A sum with `buffer.u8` 3.44 to 0.76, a fill with `buffer.u8->` 3.48 to 0.78: about a fifth of the time, where the view's check, then its fields and then its length came out of the loop.
- **Against 0.13 again, at the release** (2026-12-03, Apple M3 Max, load 2.2 to 2.5), for 0.14's changelog, which
  had restated each step against the one before. v0.13 built from its tag, against `902c6acf`.
  - Typed view loops as above, `tests/buffer_loop.shen`'s shapes, 5 interleaved runs, medians, ns a byte: a sum
    3.43 to 0.40, a fill 3.47 to 0.42, a sum counting down to `(fx< I 0)` 3.60 to 0.42, down to 0 by `=` 3.81 to
    0.50, 16-bit fields 2.73 to 0.28, 32-bit fields 1.39 to 0.14, `net-ipv4.sum16` 0.249 to 0.131.
  - JSON, 6,000 objects of 4 members (559 KB), 40 rounds a run, 5 interleaved runs, medians: `json.encode` 11.94
    to 4.31 ms, `json.decode` 4.23 to 3.52.
  - `shen-git` of each version, its own adapters beside it, in a clone of this repository (547 commits, one
    pack), hyperfine, 10 runs, 3 rounds alternated, the rounds' medians: `log` 30.6-35.2 to 17.3-20.9 ms, `log
    -n 50` 10.0-12.3 to 8.2-9.9, `status` 33.3-41.7 to 17.0-20.2, the diff of one commit (`691c99f9`) 38.1-52.1
    to 29.1-41.2, `diff HEAD~300 HEAD` 1119-1122 to 106-117, `ls-tree -r` 20.4-29.2 to 9.2-11.6. The diffs
    differ in text and not in size, +91,722 -13,934 lines for the 300 commits at both (Git's own: +89,190 -11,402).
    Run from this checkout, 0.13's client took the head's `fs` adapter from `./build` and refused it.

### Hoisting must-execute loop-invariant fixnum word ops out of guarded loops (2026-11-29, Apple M3 Max, against `simplifications` `421342c7`)

- **Why.** Scanning `tests/buffer_loop.shen` with `tools/scan-bytecode.shen` showed that although `ahead` already hoisted `buffer.check` and `view.start`/`view.end`/`view.owner`, every typed buffer loop still recomputed `Length = (fx- (view.end Checked) Start)` via `fix-` on every iteration (`buffer-loop.pairs` computed it twice per iteration). Checking the arithmetic with `tools/check-opt.shen` confirmed that `end - start` is fixnum-safe under the buffer invariant `0 <= start <= end < m`, but arbitrary fixnum subtraction `a - b` can overflow (`m = 2, a = -2, b = 1`), so hoisting for arbitrary guarded structs must not speculate past the loop test, a branch, a write, or an earlier raise.
- **What.** Extended `hoisted-branch` and `ahead` in `src/lowerer/registers.shen` (+92 net lines, sharing one mode-parameterized `pure-prefix` walker between `check` and `inv`, and adding `inv` mode to `before-call`):
  - After hoisting `P`'s guard check and fields, walks the branch's must-execute pure prefix (the same rules as guard hoisting: variables, constants, headed `0`/`1` steps and `steps-headed?` self-call args, stopping at the first `if`, write, call, or other non-invariant op) to collect loop-invariant binary fixnum ops (`+`, `-`, `*`, `bit-and`, `bit-or`, `bit-xor`) over hoisted `field-word`s, kept fixnum parameters, and fixnum constants (capped to leave headroom below the 16-word-register limit).
  - Computes them once in `ahead` right after `place-fields` (preserving overflow checks and 0-iteration non-speculation) and substitutes every pre-call occurrence in the branch via `before-call inv`.
  - Also avoided redundant `word-move` copies when aliasing an unboxed variable (`[let X [var Y] Body]` in `in-register`) and elided self-moves in `branch-into`.
- **Bytecode (`tools/scan-bytecode.shen`).** Loop back-edge cycles shrank across every `buffer-loop` kernel (`fix-` removed from every byte loop): `buffer-loop.sum` 8 -> 6 instructions, `buffer-loop.fill` 7 -> 6, `buffer-loop.pairs` 14 -> 10 (both `fix-` ops gone), `buffer-loop.sum16` 15 -> 14, `buffer-loop.with-ends` 22 -> 20.
- **Measured (7 alternated A/B runs, 200x 1 MiB, sealed `(optimise +)`, normal / shifted by 3 extra definitions).**
  - `buffer-loop.fill`: `215.6 -> 161.2 ms` (**-25.2%**, 1.34x) / shifted `222.9 -> 166.4 ms` (**-25.4%**)
  - `buffer-loop.pairs`: `267.8 -> 217.9 ms` (**-18.6%**, 1.23x) / shifted `268.0 -> 223.9 ms` (**-16.4%**)
  - `buffer-loop.sum16`: `127.7 -> 112.1 ms` (**-12.3%**, 1.14x) / shifted `127.7 -> 112.1 ms` (**-12.2%**)
  - `buffer-loop.sum`: `167.1 -> 157.7 ms` (**-5.6%**) / shifted `167.8 -> 162.8 ms` (**-3.0%**)
  - `bench.sum32` (C-call bound on `bswap32`): `284.8 -> 286.4 ms` (-0.5%) / shifted `284.8 -> 285.4 ms` (-0.2%).
- **Checked.** Added regression tests in `tests/buffer_registers.shen`, `tests/buffer_loop.shen`, and `tests/buffer_guarded.shen` (verifying `fix-` is hoisted out of `sum`/`pairs`/`span-sum`, 0-iteration non-speculative overflow, conditional-branch non-hoisting, and post-write raise ordering); ran `make test-core`, `make test-buffer`, `make test-hyperloglog`, `make test-datalog`, `make test-smt`, `make bench-numeric`, and `make check-docs`.

### Simplifying `registers.shen` walkers and dispatch (2026-11-29, Apple M3 Max, against `main` `063db586`)

- **What.** Collapsed duplicated machinery in `src/lowerer/registers.shen` (-67 source lines; stage 0 shrinks from 69,615 to 68,408 instructions, -1,207 and -6 functions, with all 23 other stage-0 `.sbc` files and test programs bit-for-bit unchanged):
  - Unified `without-check`, `field-reads`, and `with-fields` into one pre-call alias-tracking walker (`before-call` / `hoist-step`), also collecting and replacing hoisted field reads in one pass instead of two, and merged `value-root` and `renamed` into `root-of`.
  - Unified `byte-index` and `element-index` into `index-of`, and collapsed the four duplicated scaled/byte-index load and store paths (`f64`, `wget`, `u8`/`u16`/`u32`/`s32`, `stored`) through `memory-index` and `indexed-load`.
  - Replaced `box-h`, `to-slot`, `to-register`, `float-from`, `word-from`, `bits-from`, and `float-from-word` with `emit-to-slot`, `emit-to-register`, and `load-register` (removing duplicated `bits` branches in `place` and `spill` and collapsing `layout`, `converted`, `kinds-env`, and `result-kind`), reused `new-register`, `move-op`, `register-of`, and `unbox` in `box`, `place`, `loop-args`, and `into`, and removed repeated `assoc` lookups in `kind` and `exact-in?`.
- **Checked.** Verified with `tools/scan-bytecode.shen` that all 16 scanned functions in `tests/buffer_loop.shen`, `lib/buffer.shen`, and `lib/hyperloglog/` emit identical instruction counts, loop cycle sizes, and cycle primitives; `make check-lowerer`, `make check-generated` (only `port/lower.kl`, `stage0/lower.forms`, and `stage0/lower.sbc` changed), `make test-core`, `make test-buffer`, `make test-hyperloglog`, `make test-datalog`, `make test-smt`, and `make check-docs`.

### A checked view's fields read before the loop, again (2026-11-27, Apple M3 Max at load 3.3, against the commit before)

- **What.** The field hoist taken back after the review (below), redone so that each of its wrong answers is ruled
  out. Reads of the checked parameter's fields are collected and replaced exactly where `without-check` rewrites:
  before any call but an error's message, not in a loop inlined in the body nor in a closure. Nothing writes into an
  object in such a body, as the hoist is refused there, so no field changes between rounds. A branch that tests the
  parameter's type again (`shen-jit.tagged?`), as a match among several structs does, hoists no field, as one
  struct's field may be past the end of another. Fixnums go into word registers, the rest into slots of their own,
  and the JIT again keeps memory in a slot that one `move` or `prim` writes before the first `loop`, worked out
  just after the write (sound by the review's reading). Also: in the loop's own call, a step of the counter the
  head test bounds by any constant that is not negative now passes before a check, as register code leaves it
  unchecked until that test; a loop over `buffer.u16-be`, stepping by 2, had kept its check.
- **Measured.** ns a byte over 1 MiB: a sum with `buffer.u8` 1.54 to 0.80, a fill with `buffer.u8->` 1.62 to
  1.05, a loop over `buffer.u16-be` 1.94 to 0.62 and over `buffer.u32-be` 1.14 to 0.63. The sum over the storage
  itself is 0.51.
- **Checked.** `tests/buffer_registers.shen`, 24, also under `SHEN_JIT_GC_STRESS=1`: no field read is left in the
  loop; a 16-bit loop stepping by 2 is checked before it; a branch that tests the view's type again keeps its field
  reads; a field read after a call on a way out sees what the call changed (the review's second wrong answer); a
  loop inlined in the body whose view changes reads its own (the first).

### Typed bodies whose calls only raise, inlined at any depth (2026-11-27, Apple M3 Max at load 5, against the commit before)

- **What.** A typed body was inlined at any depth only if its code called nothing but, in tail position, what was
  made before it; one whose error's message was made by calls was `calling`, inlined two levels deep. So a loop over
  `buffer.u16-be` inlined it, but not `buffer.field-offset` under it, which stayed a call whose value the loop used,
  and the loop was boxed. Code that calls only on its way to a raise is now `typed` too: nothing comes back from such
  a call, so it cannot call back into what inlines it. The review's idea.
- **Measured.** ns a byte over 1 MiB, alternated: a loop over `buffer.u16-be` 2.83 to 2.03, and now in registers;
  over `buffer.u32-be` 1.44 to 1.18. Loading `buffer`, `json`, `grammar` and `http/server` (5 runs, medians): 34.4,
  108.7, 93.2 and 143.6 ms before, 34.3, 107.4, 92.4 and 144.4 after. `bench-numeric`'s typed programs and tracer,
  built by each and alternated 7 times, and mandelbrot and matmul 15 times more: unchanged, the checks equal.

### A byte's index tested by one unsigned comparison (2026-11-27, Apple M3 Max at load 2.7 to 4.6, against the commit before)

- **What.** `buffer.u8` and `buffer.u8->` tested the index with `buffer.index`, a `bit-or` with 0 and `>= 0`, then
  `< length`: three instructions and two branches each byte. A view's length is now never negative, as
  `buffer.make` refuses a start below 0 or past the end (`wrap` and `slice` already made only such views), so
  `0 <= I < length` is `I < length` as unsigned words, one `word-unless-u<` (`buffer.below?`), and only where it
  fails is it told which error. The review's idea.
- **Measured.** Interleaved, 5 runs each, medians, ns a byte over 1 MiB: a typed loop with the check hoisted 1.66
  to 1.54; one whose head test keeps the check in the loop 3.56 to 3.47; untyped code calling `buffer.u8` each byte
  4.79 to 4.68.
- **Rejected first: testing `0 <= start <= end` in `buffer.check`.** The same comparison, but the check read the
  view's start and end twice more and built a Boolean for `not`: the hoisted loop gained as much, the loop that
  checks each round lost 28% (3.58 to 4.60) and untyped calls 35% (4.84 to 6.53). Every view is made once and read
  many times, so the test went to `buffer.make`.
- **Left:** the length's overflow test each round. Without it, `end - start` would need word arithmetic whose way back
  to a fixnum is checked too, which saves nothing.
- **Then `buffer.field-offset`,** which the wider accessors use: `Width <= Length` and `I <= Length - Width` as one
  unsigned comparison, in place of `buffer.index` and a subtraction. Loops over `buffer.u16-be` 2.01 to 1.98 ns a byte
  and over `u32-be` 1.19 to 1.17, alternated 5 times at load 3.6.
- **Then code outside registers,** where `buffer.below?` made both words, 8 new bytes each, at every call: untyped
  code calling `buffer.u8` where the library's typed code is not in registers (not sealed, or without `optimise`)
  took 60.4 ns a byte, where `buffer.index` had taken 8.5. Two fixnum comparisons in `below?` brought it to 7.6, but
  cost the hoisted typed loop 0.81 to 1.02 and `u16-be`'s 0.62 to 0.65. The lowerer instead makes `wu<` and `wu<=`
  of two `wof`s outside word registers `<` or `<=` of the fixnums with their sign bits flipped by `bit-xor`, in the
  same order: 7.6 ns a byte there, and the rest unchanged (hoisted 0.80, checked each round 3.48, `u16-be` 0.61,
  sealed untyped 4.75), alternated 5 times at load 2.9 to 4.0 against the commit before.

### A review of the hoisted check (2026-11-27, Apple M3 Max at load 3.7, against the commit before)

- **What it found in the check's hoist,** besides the fields (below): a check after a call on a way out was taken out
  too, though the call may change what it finds; a check of a struct that the loop writes into, by `address->` or the
  primitives of dictionaries and Prolog's bindings, was hoisted; `shen-jit.guard` took a function of any arity, and
  an inlined call of one with a number argument has the shape of a check of one; and a let of anything but another
  name kept its own name as what it named, so that it could stand for a parameter of that name outside.
- **Fixed.** Nothing that runs after a call is rewritten, but after the calls that make an error's message, which
  then raises; a body that kills a pointer or writes into an object keeps its checks; `shen-jit.guard` refuses a
  function that does not take one argument; a let of anything else names `[local X]`. Only the hoisted check, by the
  same function, is taken out of the loop, where before any declared check of the parameter was. A let of a check's
  result names the parameter too, so a second check of it goes, and a let that only renames the parameter binds it
  itself, which drops a move each round.
- **Checked.** `tests/buffer_registers.shen`, 21: a check after a call on a way out stays and raises (it fails with
  the barrier taken away), two reads of one view a round both lose their checks, a loop that sets a struct's field
  keeps its check, a function of three arguments is refused, and a loop inlined in the body whose view starts as the
  checked one and changes each round reads its own. A view's sum, 1.68 ns a byte, and fill, 1.67, as before.

### Calls that only raise keep registers in typed loops (2026-11-27, Apple M3 Max at load 2.5 to 3.5, against the commit before)

- **What.** The JIT kept no slot in registers and no memory for a definition with any call, though in register code
  every call leads out, to a raise or a return, as an error's message is made. Code with a `loop` instruction now
  keeps both across such calls: a call stores the slots first, and loads them and works the memory out again after
  it. Raw registers are not kept across it: a call is a jump that shares the native frame, so nothing saved there
  survives, and register code reads none after a call, as the lowerer makes it, while code written by hand that has
  them cannot call (`lib/native.shen`). About 25 lines of the JIT.
- **Measured.** A loop over the storage with the view's start and length as parameters, its range error's message made
  by calls: 1.03 to 0.82 ns a byte, the same as with constant messages, so calls on the way out now cost nothing. A
  typed view loop gains nothing yet: it reads the storage from the view each round, which is no parameter.
  `bench-numeric`'s typed programs and tracer, alternated against the commit before: unchanged, the checks equal.
- **Tried and taken back: the checked view's fields read before the loop**, fixnums into word registers and the
  storage into a slot the JIT kept memory in, which it worked out again after that slot's one write. A view sum went
  from 1.75 to 1.05 ns a byte, a fill from 1.70 to 1.05. A review found, and reproduced here, two wrong answers: a
  loop inlined in the body whose view parameter starts as the checked one and changes each round read the hoisted
  fields (404 for 416), and a call on a way out that renames a struct's field was followed by the hoisted, stale value
  (0 for 100); a fixnum field there instead sent the whole loop back to boxed code. Reads in branches that might not
  run were hoisted too, which for a check over several struct types reads past a smaller one. Doing it soundly needs
  reads only where the first round makes them, fields known immutable from `defstruct`, and barriers at calls and at
  inlined loops: left for later, after the accessors' own work each round, which comes first.

### A view's check hoisted out of typed loops (2026-11-27, Apple M3 Max at load 2 to 3, against the commit before)

- **What.** A typed loop that reads a view with `buffer.u8` each round ran `buffer.check` each round: the view's tag,
  its storage's type tests, the closed-pointer test and the length compare, about 96 of the loop's 118 arm64
  instructions a byte, against 12 for the same loop over the storage. `(shen-jit.guard F)` now declares F a check: it
  gives its one argument back or raises, and what it finds holds while a loop runs that calls nothing and kills no
  pointer. Where a definition's own loop passes a parameter on as it is, the test at its head cannot raise, and the
  branch that goes round meets a check of that parameter before anything that may raise or write, the lowerer runs
  the check once before the loop, when the test would go round, and makes it its argument in that branch.
  `buffer.check` is declared one. About 110 lines of the lowerer, and a port function.
- **Measured.** 100 passes over a 1 MiB view, sealed, under `(optimise +)`, at load 4.6, interleaved, each loop
  against the same loop with a head test the hoist does not take: summing with `buffer.u8` 3.63-3.67 to 1.75 ns a
  byte, filling with `buffer.u8->` 3.56 to 1.70-1.71. The sum over the storage itself: 0.54.
- **Left.** What each round still does, measured on loops hoisted by hand: the view's three fields, read into slots
  and then registers, and the byte read without the JIT's kept memory, which the range error's message, made by
  calls, turns off for the whole definition. The fields and storage as loop parameters, the message still made by
  calls: 1.03 ns; with a constant message, so no calls: 0.51; the view checked at entry and a loop over the storage,
  as `lib/grammar.shen` does: 0.79. Hoisting the fields needs registers kept round the loop that no parameter holds;
  keeping memory needs the JIT to accept calls that only raise, and a slot written only before the loop. Testing the
  storage when a view is made, so that each access tests the view and the index only, gave 2.05: not taken.
- **Checked.** `tests/buffer_registers.shen`: the check is before the loop and not in it, for a read and for a
  write, a view that is not whole raises the first round's error, a loop that goes round no time raises nothing, and
  a check that a write comes before stays in the loop, after the write. `buffer.u16-be` and the wider accessors are
  not inlined into such a loop, so they keep their calls and their checks.

### Loops inlined into typed loops (2026-11-14 and 16, Apple M3 Max)

- **What.** Each numeric program's inner loop is a definition of its own, called once for each pass of the outer
  loop, which then boxed what it passed and was given, and kept nothing in registers across the call. A typed
  definition whose code is a loop, calling nothing else, carries `(Params Body loop Kinds)`, and a definition that
  keeps registers inlines it, where it is sealed and two levels deep at most, as a loop of its own: the parameters
  it changes get registers or slots of their own, its calls of itself go back to its head, and its other tail
  positions give its value to a register, a slot, or nothing, and jump past it, or return when it is in tail
  position. What it gives, a float, a fixnum or neither, comes from its exits. `shen.f-error`, where a partial
  function's clauses end, stays a tail call at an exit, or a loop over a list would call. A definition that keeps
  no registers in the end is normalised again without typed bodies or loops, which it would box. About 200 lines,
  and the exit target in the emitter.
- **A parameter's alias.** An argument waits when a later one reads its parameter's register through any variable,
  as the loops of floats and fixnums in registers, above, do: a `let` of the parameter shares its register, so
  were it to wait only for a later argument naming the parameter, `(let M N (f (fx- N 1) (fx+ Acc M)))` would add
  N - 1, and summing 4 down to 1 would give 6.
- **What they are worth** (2026-11-16, load near 4, against the build without them): built with `inline-of` giving
  no loop form, five alternating rounds, medians, every check equal.

  | Program | Loops inlined | Not inlined |
  | --- | ---: | ---: |
  | trace | 815 ms | 1260 |
  | mandelbrot | 16.9 | 19.0 |
  | spectral | 16.3 | 18.5 |
  | matmul | 52.5 | 54.1 |
  | heat | 51.0 | 51.7 |
  | nbody | 2.0 | 2.0 |

  The tracer, which nests its loops three deep, takes 55% longer without them, as its bounce and sample loops would
  make calls and box what they pass, and spectral 13% longer. Kept.
- **On x86-64,** see "Typed numeric programs on x86-64" below.
- **A loop with an exit of its own** (`[exit ...]`), inlined where its result goes on to code after it, is lowered
  with the loops around it hidden (`alone`, in `src/lowerer/registers.shen`), as a tail call in its body of an
  enclosing loop's function, the definition itself included, would otherwise become `again` to that loop's head,
  and the code after the inner loop be lost. `tests/typed/loops.shen` has the case (`loop-outer`, `loop-inner`).

### Loop steps unchecked where they cannot go wrong (2026-11-14, 16, 17 and 22, Apple M3 Max at load near 2 and the idle Ryzen VM, against the commit before)

- **What.** Two sums of a fixnum variable P, as loops step their counters, are `word+`, with no overflow check:
  - in the branch where a test found P below a fixnum E, P plus a constant that is not negative;
  - in the arguments of a loop's own call that read or write bytes at P itself wherever they run, P plus a
    fixnum, as such an access succeeds only for P from 0 to the length.

  E, and what such a P is added to, must be exact (`exact?`), not possibly such a sum: a constant, a call's
  result, a checked primitive's, a variable in a slot, or one in a register that no such sum, nor a bit operation
  or shift of one, may have reached. A register that may hold one, a loop's parameter that an own call passes
  such a value or a variable bound to one, carries the fact `[past W]` in the lowering's environment. A checked
  primitive's value is a fixnum whatever it read, as such a sum stays below 2^62, so nothing computed from it
  passes 64 bits unseen.
- **Why it cannot go wrong.** P is a fixnum when either holds, so the sum is exact in 64 bits, and it cannot be
  stepped so again until a test or an access finds it a fixnum once more, so nothing accumulates towards 2^63.
  Without the exactness it would: a loop whose bound is its other parameter, stepped by such a sum, would have sums
  of sums wrap 64 bits and come back as a fixnum, a wrong result where untyped code raises "integer overflow". For
  the same reason `exact-in?` follows a let of a variable, which inlining `fx+` leaves in chains, as emission does
  (`alias-of`): such a let shares the variable's register and its facts, so binding it afresh would take a sum over
  it for an exact bound while its code is an unchecked `word+`; `tests/typed/loops.shen` has `loop-aliased`.
  Past the greatest fixnum the value raises where it leaves the registers, as `word-box` checks ("the word ...
  does not fit in an integer"), or at the access; comparisons see its exact value. A counter stepped past the
  greatest fixnum thus raises later than untyped code would, or not at all if its loop then ends, and flows on as
  its true value through arithmetic in registers, `fx->fl` and `shen-jit.s64!`, which stores it as the 64-bit
  integer it is: `(fx- I N)` of one gave 90, and `fx->fl` its value, where untyped code raises at the step. The
  "Typed programs" section of `docs/modules.md` lists both.
- **P plus 1 alone** (2026-11-14, load 3 to 5, best of four alternating rounds, against a build without either
  rule): spectral 20.4 -> 16.4 ms (by hand 14.0, C 7.3), its inner sum having no other check in its loop;
  mandelbrot 17.4 in both, matmul 53.0 -> 52.8, heat 51.1 -> 51.4, n-body 4.3. Every check equal.
- **Measured** with `make bench-numeric`'s typed programs on 2026-11-16, both rules against P plus 1 alone,
  alternating rounds, medians, every check equal:

  | Program | arm64 before | arm64 after | x86-64 before | x86-64 after |
  | --- | ---: | ---: | ---: | ---: |
  | matmul | 52.3 | 41.8 | 86.7 | 59.2 |
  | heat | 51.1 | 44.0 | 71.0 | 59.7 |
  | spectral | 16.4 | 16.4 | 40.6 | 40.1 |
  | mandelbrot | 17.1 | 17.0 | 17.9 | 17.9 |
  | nbody | 1.95 | 1.98 | 3.5 | 3.5 |

  arm64 six rounds, x86-64 five. Both now match the hand-written versions on arm64 (matmul 42, heat 44), and on
  x86-64 heat is faster than the hand-written one (70.8). The first rule alone gave heat its gain (50.8 -> 43.4)
  but matmul 1%: its second index steps by a variable stride and is never tested, which the second rule covers.
  The tracer is unchanged on arm64 (813 ms both) and too noisy on the VM to call.
- Tests in `tests/typed.shen` pin down both rules, a counter stepped past the greatest fixnum that then ends its
  loop, one returned, and an index stepped past it.
- **The first rule let a large step escape** (2026-11-22, load 2 to 4). Its sum was `word+` wherever it stood in
  the branch, so a value past the greatest fixnum could reach what checks only its own result, or nothing. Under
  `(fx< I N)`, `(fx- (fx+ I K) K)` with K the greatest fixnum gave I back, and `(fx->fl (fx+ I K))` 2.3e18,
  where untyped code raises "integer overflow"; a counter so stepped ended its loop unseen when the exit did not
  read it (`word-count-up` gave `done`, as a test then expected). Found in review.
  - **Now** P plus 0 or 1, a fixnum, is `word+` anywhere in the branch, and P plus a larger constant only as a
    loop's own call passes it, alone but for inlining's lets, to a parameter that the test at the loop's head
    finds below a fixnum (`head-tested` and `step-env` in `src/lowerer/registers.shen`); anywhere else it is
    `fix+`. Each branch of an `if` first checks, with `fix+` of 0, a register that may hold such a sum and that the
    test finds below a fixnum only in the other branch (`past-checked`). The head's test runs before anything
    else of the loop reads the parameter, so a counter stepped past the greatest fixnum raises "integer overflow"
    there, once per exit and not per step, after the call's other arguments rather than at the step. The second
    rule is unchanged. `word-count-up`, `word-count-to` and `word-count-outer`, which inlines such a loop, now
    raise; `word-past-difference`, `word-past-float`, `word-past-other` and `word-past-nested` in
    `tests/typed/float-registers.shen` are the sums that go elsewhere.
  - **Rejected: the first rule for 0 and 1 alone.** Correct and the smallest, but heat steps by 16, n-body by 56,
    matmul's row by 8 and the tracer's spheres by 88, and their gains above came from those steps.
  - **Rejected: checking the operands of `fix+`, `fix-`, `fix*` and `float-from-word` that may be past.** It
    leaves comparisons, bit operations, shifts and stores, which see the value as it is, and a counter that the
    loop's end drops, which nothing reads, so each of those would need a check too.
  - **Measured** with `make bench-numeric`'s typed programs built by each lowerer, ten alternating rounds,
    medians, every check equal: matmul 39.5 -> 39.6 ms, mandelbrot 16.7 -> 16.7, spectral 10.9 -> 10.9, n-body
    1.64 -> 1.60, heat 43.5 -> 43.6, the tracer 387 -> 390; a second run of ten agreed within 1.2%. The code of
    their loops differs only by a check at each exit, and n-body's inner loop starting at `(fx+ I 56)`, checked
    once per outer step. A loop of four steps by 8, inlined into one run 20 million times, where an exit's
    check weighs most: 70.2 -> 70.7 ms, eight alternating rounds, medians; one of 100 million steps 49.9 in both.
- **Rejected: a test's bounds in the branches of an `if` to a register** (2026-11-22, Apple M3 Max, load 2.5 to 4.3).
  From an outside agent's branch, reviewed and measured that day, before the rule above changed. `into-if` passed its
  branches what the test proves, as `if` to a slot does, and `in-register` sent its `if` there, so under the first
  rule, in `(fx- (if (fx< I N) (fx+ I 2305843009213693951) 0) 2305843009213693951)`, the sum became an unchecked
  `word+` and its value past the greatest fixnum reached `fix-`, `fx->fl` and `fx<`, which do not check their
  operands: 1, 2.3e18 and false where `+` raises. The rule as it is now checks such a sum anyway, but the bounds
  changed no library's code, so `into-if` still passes none. `tests/typed.shen` has the three cases.

### A shorter overflow test for a constant step: rejected (2026-11-16, Apple M3 Max, load near 5, against the commit before)

- **Why it was tried.** A review of the work removed the overflow check from the steps of matmul's and
  heat's inner loops by editing the lowered code: matmul 52.5 -> 42.7 ms and heat 51.6 -> 44.4, level with the
  hand-written versions. `fix+` adds, shifts left and right by 2, compares and branches.
- **What was tried.** For a constant step only one end of the range can be passed, so the sum shifted right by
  61 is 1 above the greatest fixnum and -2 below the least: add, shift, compare, branch, one instruction fewer.
- **Measured** with the same source under both JITs, six alternating rounds, medians: heat 50.6 -> 50.1 ms,
  matmul 52.2 -> 52.4, spectral 16.25 -> 16.23, mandelbrot and n-body unchanged; every check equal. The check's
  cost is not its instruction count, so the gain the review saw needs the check gone from the loop, which would
  change when a program raises. Not adopted.
- **Kept:** tests of a fixnum stepped by a constant up to and past both ends of the range, each way round, which
  nothing tested before.

### Products reused, rejected (2026-11-15 and 16, Apple M3 Max and the idle Ryzen VM, against the commit before)

The n-body force between two bodies read and wrote their fields through `nb.get` and `nb.put`, each of which
multiplied the body's index by 56, with an overflow check: 20 checked products for every pair, where the
hand-written version computes each offset once.

- **What was tried** (2026-11-15, load near 3). In code with registers, a product, quotient or remainder of fixnums
  that a stretch of code computed more than once from the same values was computed once, into a word register of
  its own, where it first ran; the later ones read that register. Values were the same when they were in the same
  register, or bound to variables that were, as an inlined body's parameters are. The first one had to run before
  any test in the stretch, so it ran before every other one, and nothing was moved: an overflow raised where it
  did, after whatever ran before it. The stretches were the body, an inlined loop's body and each branch of an `if`
  that never falls through. Four word registers were kept for the rest. Sums were left alone: an index's last sum
  is one unchecked add, as cheap as reading a register.
- **Measured** with `make bench-numeric`, typed, best of three alternating rounds: nbody 4.18 -> 2.03 ms (by hand
  1.6, C 1.0), its 20 products down to 2; matmul, mandelbrot, spectral, heat and the tracer within 1%. Every check
  equal. On x86-64 (best of three): nbody 5.8 -> 3.6 ms (by hand 3.1, C 1.8), the others and the tracer unchanged.
- **Rejected with it: a branch giving its registers back when done,** for the other branch. It cost the typed
  tracer 10% on x86-64 (1.42 -> 1.55 s, best of three, idle machine), and nothing on arm64: registers numbered anew
  are placed worse among x86-64's few. **Not tried: computing a product where the stretch starts,** as a `let`
  would. It would raise an overflow before a store or another error that comes first; moving it only past code that
  cannot raise would leave the second body's products, as each read of its fields comes after a read of the
  first's, which can raise.
- **Rejected** (2026-11-16, load near 4). `src/lowerer/products.shen`, about 185 lines with its hooks (keys,
  aliases, stretches and the `first` node), gained only on n-body, a gain seen only in a benchmark, and its compile
  time grew with the square of nested tail `if`s. The typed n-body computes each body's offset once instead, in
  `nb.pair` and `nb.move`, as its hand-written and C versions do: four alternating runs, 1.98 ms against 2.03 with
  the products reused, and 4.2 ms for the old source without them; every check equal.
- **Offsets stepped in the source** (2026-11-16, load near 3). At 1.27 times the hand-written version on arm64, all
  of the rest was the offsets: `nb.pair` computed `I * 56` and `J * 56` for each pair, two checked products, about
  20 of its 123 instructions, where the hand-written loops step byte offsets by 56 and C's compiler does the same
  with its indices. The typed source steps them as the hand-written one does: `nb.forces`, `nb.with` and `nb.move`
  count byte offsets by 56 up to the count times 56, and `nb.pair` takes the offsets. Alternating rounds, medians,
  the check equal: arm64, ten rounds, 1.871 -> 1.590 ms, against 1.55 by hand; x86-64, seven, 3.257 -> 2.734.
- **Hoisting and strength reduction, left** (2026-11-16). Doing that in the lowerer means hoisting `(fx* I 56)` out
  of the inner loop and turning `(fx* J 56)` into a step. Both are checked products: hoisted, one would raise in a
  loop that runs no rounds or a branch that never computes it, and a step raises at another round than the product
  would. Doing it right needs bounds proved from the loop's tests or a computation that defers its raise, and
  induction variables: machinery out of proportion, where the source can step offsets, as the benchmarks do. Float
  arithmetic, which never raises but by `fl/`, could be hoisted safely, but no numeric program here has a
  loop-invariant float expression its source does not already compute outside.

### A typed path tracer, and what it needed (2026-11-14 and 16, Apple M3 Max, load 3 to 5, against the commit before)

`tests/bench/trace-typed.shen` is the path tracer of `trace.shen` as typed Shen, giving the same image to the last
bit, written as typed Shen is: loops as definitions calling themselves, a definition giving one value, so the
nearest hit's distance and the drawn direction go through memory. Its random numbers' 64-bit state and its hash are
words ("64-bit words", below), and a byte of the image comes from `fl->fx` ("Floats truncated to fixnums", below);
the measurements before those entries are of 32-bit halves, as fixnums have 62 bits, and of a byte found by
halving. `make bench-numeric` builds and runs it after the others.

- **What it found.** Without what follows, it took 3.5 s, where the hand-written one takes 0.33 and C 0.22:
  - A definition over memory with no `float` or `fixnum` parameter, as the random step is, never tried registers,
    so it had no inline body, and its callers called it. Registers are tried for a typed definition with
    `float` or `fixnum` anywhere among its annotations.
  - The random step's 13 fixnum `let`s, inlined three times into one value, used up the 16 word registers, as an
    expression's `let` kept its register until the statement around it was done; the bounce loop then compiled
    boxed. A value that is a `let`, as an inlined body is, is computed into the first register free, and what
    its variables took goes back. Moving the value down at each `let` instead added a move to every inlined
    operator; reserving its register first used one more register for each level of nesting, and the bounce loop
    ran out of floats.
  - `shen-jit.shift-left` and `shift-right` were boxed primitive calls: by a constant count they are `word-sar`,
    and for a shift left `word-shl` by the count and 2 more first, which drops what leaves the 62 bits.
  - A definition calling one defined after it calls it, and two definitions calling each other are no loop, so the
    tracer's bounce calls itself and defines its helpers first.
- **Measured:** typed 0.80 s, by hand 0.33, C 0.22. The random numbers alone, 24.4 million of them, take 0.36 s as
  32-bit halves, where a 64-bit word does each in a few instructions; without them the typed tracer would be near
  0.45 s. The numeric programs: unchanged, every check equal. On x86-64, the same day: typed 1414 ms, by hand 568,
  C 366 ("Typed numeric programs on x86-64", below).
- **Calls to a later definition, and mutual recursion, left** (2026-11-16). A typed definition's callees typecheck
  only once they are defined or declared, so in a typed program they come first; a declared forward call, or mutual
  recursion, compiles as a sealed call bound at its first run, and is not inlined. Inlining it needs the program
  compiled again once loaded. No typed program here has one.
  Looked at again on 2026-12-03: the typed sources of 26 modules now call a later definition, and those of `io`,
  `http`, `http/request`, `http/response`, `fs`, `smt`, `curl`, `net/ipv6-headers` and `net/ndp` have mutual
  recursion. Those of `io`, `fs` and `http` go round once a read or a write, a system call each; those of `smt` and
  `net` walk a formula's or a packet's parts, a few each. The loops that go round once a byte, as `http`'s
  `head-scan`, call only themselves and are loops already. Still left.

### Typed stores of integers from registers (2026-11-16, Apple M3 Max at load near 3 and the idle Ryzen VM, against the commit before)

- **Why.** Before a type of 64-bit words, the tracer was to be measured with typed integer stores in registers,
  which words would need anyway for their stores into bytes. Typed code kept doubles there, but a
  `shen-jit.u32!` boxed its index and its value, each with a fixnum check, and took the primitive's boxed path,
  which checked them again: the tracer's random numbers, kept as two 32-bit halves in bytes, make six a number.
- **What.** Four instructions for the lowerer, `fix-store8`, `fix-store16`, `fix-store32` and `fix-store-s32`: as
  the word stores, but a value the width does not hold raises "bytes: V does not fit" from a slow path, after the
  buffer and index are checked, as the primitives check them in that order. `shen-jit.s64!` is `word-store64`, as
  any fixnum fits. The lowerer stores a fixnum at a fixnum index, either a constant or not, so (`stored`, shared
  with the doubles' stores), and a store for its value, the bytes, is the store and then them, so the tracer's
  store of a store stays in registers. Doubles' stores in that position gain too.
- **Measured,** alternating rounds, medians, checks equal: the tracer, arm64, eight rounds, 793 -> 729 ms; x86-64,
  ten, 1481 -> 1316, minimums 1463 -> 1300. The numeric programs, which store doubles only, are unchanged. The
  tracer by hand takes 339 to 351 ms on arm64, so its random numbers in halves still cost a good part of the rest.
- Tests in `tests/typed.shen`: each width, for its effect and nested for its value, the instructions chosen, a
  negative 32-bit value and the greatest fixnum in 64 bits, and the errors of a value that does not fit and of an
  index past the end, compared with what the primitives say. `make test-core` passes on both machines.

### The tracer's sample loop in registers, and constants folded, rejected (2026-11-16, Apple M3 Max at load near 2 and the idle Ryzen VM, against the commit before)

- **Why.** `trace.samples` was boxed code calling `trace.path` for each sample, boxing its twelve floats. A probe in
  the lowerer, recording why each typed definition fell back, found two causes in turn: `trace.path`, 480 nodes,
  was over the 400 a typed body may have to get an inline form, and with a larger limit `trace.samples` then ran
  out of the 48 float registers: its own floats, `trace.path`'s twelve parameters and two dozen `let`s, and
  `trace.draw`'s, all live at once.
- **What.** 64 float registers and typed bodies up to 800 nodes, two constants. A float register beyond the
  machine's is a place in the one native frame each entry into native code makes, so the frame grows by 128
  bytes, once, and code that uses fewer is unchanged. Of every typed definition in the benchmarks and the tests,
  only `trace.samples` changes, 80 to 677 instructions.
- **Measured,** alternating rounds, medians, the image's check equal: the tracer on arm64, seven rounds, 0.430 ->
  0.414 s; on x86-64, seven, 0.703 -> 0.698, where its float registers mostly live in the frame. The numeric
  programs are unchanged on x86-64, three rounds.
- **Constant folding of words and floats, rejected.** The tracer computes its multiplier, `(word.+ (word.shl (word.of
  625341585) 32) (word.of 1332534557))`, at each random number, two instructions, and its FNV prime at each pixel.
  A word wider than a fixnum cannot be a constant of the code as the lowerer keeps them, so folding them needs a
  constant of a new kind, and no typed program here has an operation on two float constants. Not worth the code.
  Measured on 2026-12-03 (Apple M3 Max, load about 3, four alternating rounds) in a copy of the source: the FNV
  prime written as the one constant it is, 1099511628211, a fixnum, ran the tracer in 0.379 to 0.400 s against
  0.380 to 0.389, the image's check equal; the multiplier replaced by a fixnum, no shift or add, was no faster
  either, 0.384 to 0.406 against 0.379 to 0.402.

### The typed tracer's remaining gap (2026-11-16, Apple M3 Max at load near 2.5 and the idle Ryzen VM, against the commit before)

- **Where it goes.** Profiled with `SHEN_JIT_PERF_MAP` and `sample`, at 128 samples a pixel: typed 3.15 s, by hand
  2.75. The sphere loop takes about 1.9 s in both, and the draw loop 0.79 against 0.72; the code outside the inner
  loops, run once a bounce or a sample, takes 0.44 s typed against 0.14 by hand. There, typed code has about twice
  as many float registers as hand code has names, as each `let` and each loop's next value is a register of its
  own where hand code writes a name again: the JIT, which places registers by how much they are used, not by
  when they are live, keeps the per-bounce ones in the frame. A loop inlined with constant arguments, as the
  nearest sphere's 0, 1e30 and -1 are, gets them through guest slots, read back with tag checks, as a `let` of a
  constant is a slot in register code. The random state and a second result go through memory, `Tmp`, where
  hand code keeps them in registers. Closing that needs places given by liveness, or a `let` and the loop
  parameter it becomes sharing a register; not done.
- **Constant offsets as word indices.** A read or store of a double at a constant offset, as `Tmp`'s, took the
  tagged path, testing and untagging the constant at run time: the lowerer took only an index already in a
  register as a word. Now any fixnum is. Of every typed definition in the benchmarks and the tests, only the
  tracer's had such accesses. Its time is the same: 0.414 -> 0.412 s on arm64, six rounds, and 0.698 -> 0.700 on
  x86-64, seven.
- **The sphere test written as C writes it, rejected.** The typed source made a distance of 0 for a miss and then
  tested it, eight instructions more on the commonest path; branching on the discriminant, as C and the hand
  version do, makes the sphere loop the hand version's, instruction for instruction. 0.412 -> 0.402 s on arm64,
  but 0.698 -> 0.706 on x86-64, seven rounds: a matter of where code lies more than of what it runs. The source
  stays as it was.

### Typed numeric programs on x86-64 (2026-11-14, the idle Ryzen VM, Linux, gcc 9.4)

x86-64 has few integer registers to spare, so word registers there mostly live in the native frame. Two runs the same
day, in ms, every check equal to the last digit. The first, best of two `make bench-numeric` runs, came after word
registers and direct C calls; `make test-core`, `test-ffi` and `test-libs` passed there, and `make test-x86` under
Rosetta. The second, best of three, came after typed access to memory, inlining into typed loops and loops inlined
into loops, with "Typed before" the commit before the typed access to memory, timed with it; `make test-typed`
passed there. C, boxed and hand-written times are the second run's.

| Program | C | Boxed | Registers by hand | Typed, first run | Typed before | Typed |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| matmul | 41.1 | 420.8 | 44.9 | 88.3 | 88.0 | 86.6 |
| mandelbrot | 13.3 | 98.9 | 18.3 | 21.5 | 21.4 | 17.8 |
| spectral | 15.1 | 150.2 | 32.6 | 36.4 | 36.2 | 39.6 |
| nbody | 1.8 | 59.2 | 3.0 | 19.8 | 9.2 | 5.8 |
| heat | 32.6 | 668.0 | 70.8 | 83.2 | 82.6 | 71.0 |
| trace | 366 | | 568 | | | 1414 |

In the first run, whose boxed times were 411.1, 100.5, 150.9, 56.7 and 668.2 ms, typed took 2.9 to 8 times less time
than boxed, as on arm64, and the matrix product stayed furthest from the hand-written version, twice its time, where
on arm64 it was 1.3 times. In the second, mandelbrot is below the hand-written version and heat level with it; the
spectral norm lost 9%, where on arm64 it gained a fifth, not looked into then: x86-64 has few registers for the inner
loop that now sits inside the outer one. The tracer is 2.5 times the hand-written one, as against 2.4 on arm64. The
entries below take the typed programs on x86-64 the rest of the way.

### Loop arguments that cannot raise computed last (2026-11-16 and 17, the idle Ryzen VM and Apple M3 Max, against the commit before)

- **Why.** On x86-64, typed matmul took 59 ms against 45 for the version written with registers by hand. Their
  inner loops made the same loads, bounds tests, multiply and add, but the typed one computed the next indices
  first, into two new word registers, as the sum after them still read the old ones, and moved them into place at
  the end. That made six words in the loop, and x86-64 has four registers for them, so the end and the stride
  stayed in the native frame: two more loads and three more moves in each iteration.
- **What.** `again` orders a loop's arguments before `loop-args` computes them. One that cannot raise or write, a
  variable, a constant, a sum, difference or product of floats, or a sum of fixnums that `word-op-of` leaves
  unchecked, through the lets that inlining leaves, waits until no other argument reads its register, and is then
  computed into it. The others keep their order, left to right, so nothing a program can see changes. matmul's
  indices now step in place after the sum, as the hand-written loop's do, and its four words all have registers.
- **Measured** on x86-64 with `make bench-numeric`'s typed programs, seven alternating rounds, medians, every
  check equal: matmul 59.2 -> 46.8 ms, against 44.8 by hand; heat 59.6 -> 59.6, spectral 40.4 -> 40.5,
  mandelbrot 17.9 -> 17.9, n-body 3.52 -> 3.47. The tracer's code is the same byte for byte. Every function of the
  numeric programs whose code changed got smaller, `mat.rows` from 2,679 bytes to 2,620.
- **On arm64,** with registers to spare, the moves are all it saves. Timed on 2026-11-17 on Apple M3 Max at load
  near 2, against the build without it, thirty alternating rounds and twenty more with the code shifted by five
  and by ten unrelated definitions compiled first, every check equal: spectral 11.66 -> 11.36 ms in all three,
  matmul unchanged unshifted and 42.7 -> 43.2 shifted, the rest and the tracer unchanged. It stays.
- **Left:** the typed loop's exit test still jumps over the exit to the body, so each iteration takes two jumps
  where the hand-written one takes one; turning it round was tried and rejected, in the next entry.
- Tests in `tests/typed.shen`: a strided dot product's loop has no `word-move` (two before), arguments that read
  each other's registers in a cycle, fixnums and floats, and an effect in an argument that sees the counter as it
  was.

### A loop's exit after its body, rejected (2026-11-16 and 17, the idle Ryzen VM and Apple M3 Max at load near 2, against the build without it)

- **Why.** A definition's clauses put a loop's exit first, `Acc where (fx>= AI End)`, and an `if` falls through
  into its first branch, so the test jumped over the exit to the body and the body jumped back to the test: two
  taken jumps each round, where the hand-written loop's test falls through into the body and jumps out only at
  the end.
- **What was tried.** In `shen-jit.lower.if`, an `if` in tail position whose first branch never went back to a
  loop's head and whose second did, with a test that compared two fixnums, through the lets that inlining
  leaves, was lowered as the `if` of the opposite comparison with its branches swapped. Its facts stayed the
  same: the opposite comparison holding is the original failing, so the body still found the counter below the
  end. Floats were left alone: the opposite of `<` is not its negation when one side is a NaN. matmul's inner
  loop became the hand-written one's, instruction for instruction. About 30 lines.
- **Measured** on x86-64 with `make bench-numeric`'s typed programs, seven alternating rounds, medians, every
  check equal: matmul 46.9 -> 45.5 ms, against 44.8 by hand; heat 59.4 -> 54.2, against 70.8 by hand; spectral
  40.2 -> 40.1, mandelbrot 17.9 -> 17.8, n-body 3.44 -> 3.47. The tracer, whose `trace.develop` and `trace.path`
  changed, gave 1,522 -> 1,447 ms as medians and 1,417 -> 1,408 as minimums, within the VM's noise.
- **On arm64 it lost.** On 2026-11-17, thirty alternating rounds against the build without it, and twenty more
  with the code shifted by five and by ten unrelated definitions compiled first, every check equal, the same in
  all three layouts: heat 43.7 -> 44.7 ms with it, spectral 11.08 -> 11.36, matmul 42.0 -> 42.6, n-body 1.71 ->
  1.68, mandelbrot and the tracer unchanged. One taken jump fewer a round does not show on the M3, and the
  turned-round code was slower on three of the five.
- **Rejected:** 3% on one program on x86-64 against a loss on three on arm64 does not pay for its lines. The test
  of a loop whose exit compares floats, with a NaN, which turned round would leave at once, stays.

### Float division tested out of line (2026-11-16, the idle Ryzen VM and Apple M3 Max at load near 2.4, against the commit before)

- **Why.** On x86-64, typed spectral took 39.5 ms against 33.1 written with registers by hand. Without the test
  for a divisor of zero, which the lowerer put before each `float/`, it took 32.7. The test was `float-unless=`
  against zero, which SLJIT makes on x86-64 as `cmpeqsd` and then `ucomisd` of the mask, with the raise inline
  after it, so every division jumped over the raise. The hand-written version divides with no test.
- **What.** A new instruction, `float-divide`, as `float/` but raising "division by zero" for a divisor of zero, out
  of line, as `fix+` raises "integer overflow". Its test is for zero alone where that is one machine test, as on
  arm64, and for zero or a NaN where SLJIT says it is not (`sljit_cmp_info`), as on x86-64, which is `ucomisd`
  and `je`; the slow path sends a NaN back to divide. Only the lowerer uses the instruction: the checker of code
  written by hand has no form for it, as for `fix+`.
- **Measured** with `make bench-numeric`'s typed programs, alternating rounds, medians, every check equal. On
  x86-64, seven rounds: spectral 40.4 -> 32.3 ms, now faster than by hand; n-body 3.46 -> 3.34; matmul, mandelbrot
  and the tracer unchanged. On arm64, ten rounds: spectral 15.64 -> 15.54, n-body 1.89 -> 1.86, the rest unchanged.
- **Heat moved with where things lie, not with this.** On x86-64 heat went 54.4 -> 59.7, though it divides
  nowhere and its code is the same instruction for instruction. In this build alone it takes 54.4 or 59.8 by what
  ran before it: 54.4 after matmul, 59.8 when only mandelbrot, spectral or n-body did, whatever its code's
  alignment, so it is where its data lies. arm64's heat did not move.
- Tests in `tests/typed.shen`: a quotient uses `float-divide` and no `float-unless=`, and a divisor of zero, of
  either sign, raises as `/` does while a NaN divides, which also runs the slow path's way back on x86-64; those
  pass there and here.

### x86-64 float registers written whole (2026-11-16, the idle Ryzen VM, against the commit before)

- **Why.** Making a constant flag of an inlined loop a constant (the next entry) took typed spectral on x86-64 from
  32.4 to 59.9 ms, with shorter code. Two SSE instructions write only the low half of a register and so wait for
  whatever last wrote it: `cvtsi2sd`, and `movsd` between registers, which SLJIT uses for every copy, such as a
  division's dividend into its destination. With the flag's test gone, the round's first `cvtsi2sd` wrote the
  register that held the last round's quotient, and every round waited for the division before.
- **What.** SLJIT copies one float register to another with `movaps` (a patch in `vendor/sljit`, recorded in its
  `UPSTREAM.md`), and the JIT clears a register with `pxor` before `cvtsi2sd` (`convert_word`), in register code and
  in the boxed path's conversions. arm64's instructions write the whole register, so nothing changes there.
- **Measured** on x86-64, seven alternating rounds, every check equal. Typed: mandelbrot 17.86 -> 13.87 ms, against
  13.3 in C; spectral 32.49 -> 25.12; n-body 3.34 -> 3.26; matmul and heat unchanged. The tracer, twelve rounds:
  medians 1530 and 1501 ms, minimums 1430 and 1458, within its spread. Untyped boxed code within 2%, but n-body
  59.9 -> 56.6.
- `make test-core` passes on the VM and here.

### A constant flag of an inlined loop made a constant (2026-11-16, Apple M3 Max at load near 3 and the idle Ryzen VM, against the commit before)

- **Why.** On arm64, typed spectral took 15.4 ms against 12.9 to 13.7 written with registers by hand. `sn.at-a-t`
  calls `sn.times` with `false`, then `true`, and the loops inlined from it still loaded that flag from a slot and
  tested it against both Booleans each round. Written as two row loops, as the hand-written version is, it took
  13.8.
- **What.** In `inline-loop`, a parameter that every call of the loop's function passes on as it is, never
  rebound, and that the call gives `true` or `false`, is that constant in the loop's KLambda before it is
  normalised, but for the loop's calls of itself, which go on passing the parameter. `norm` makes an `if` of a
  literal Boolean its branch. A loop inlined into this one then gets the constant as its own argument, and so on.
  Only the Booleans, so that no constant can be taken for a variable.
- **Measured,** alternating rounds, medians, every check equal. arm64, ten rounds: spectral 15.39 -> 13.96 ms, the
  rest unchanged. x86-64, seven rounds, with the float registers written whole (previous entry): spectral 25.12 ->
  21.91; heat 59.8 -> 54.7, its swing with where things lie; the rest unchanged.
- Tests in `tests/typed.shen`: a loop inlined twice with constant flags has no `jump-if-false` left, and one that
  flips its flag each round keeps it.

### Numeric compilation as a library, tried twice and not adopted (2026-11-15, Apple M3 Max and the Ryzen VM, against the typed path of the same day)

Two attempts moved the typed numeric optimizations out of the lowerer into `lib/numeric-compiler.shen`.

- **The whole optimizer as a library.**
  - A module opted in with `(compiler numeric-compiler.compile)`. Executables left the compiler out through a
    new `(build-requires ...)` and about 260 lines of C in `image.c` that copy only what the program still reaches.
  - It made the same code for the 113 definitions compared. Runtimes were equal within noise on the M3 and the
    Ryzen VM; the tracer was 2.6% slower there, with overlapping ranges.
  - The lowerer fell from 2,459 to 1,388 lines, but the library had 1,466, so about 400 lines more in all. The
    library kept its own copy of the emitter's walk over expressions, as merging it back would have needed an
    extension point in the emitter for each kind of expression. It also called about 50 of the lowerer's
    internal functions.
  - The default executable shrank from 1,684,552 to 1,616,848 bytes, but the numeric programs grew from
    1,944,128 to 2,030,160, and building them took twice as long: 26 to 56 ms for the numeric programs on the M3.
- **A small explicit library.**
  - `define-numeric`, a definition form of its own, was typechecked with `float` and `fixnum` erased to `number`.
    Entry guards sent other arguments to an ordinary fallback, and a two-process build wrote the compiled code
    to a file, so that executables never loaded the compiler. It had 594 lines.
  - It had no loop inlining, product reuse or C calls in registers. Only 14 of the 26 numeric definitions and 7
    of the 16 tracer definitions qualified, and the programs ran 1.48 to 4.60 times as long, medians of seven
    rounds in milliseconds:

    | Program | Typed path | Explicit library |
    | --- | ---: | ---: |
    | matmul | 48.356 | 110.398 |
    | mandelbrot | 16.601 | 27.615 |
    | spectral | 15.606 | 23.101 |
    | nbody | 1.920 | 8.825 |
    | heat | 49.939 | 128.957 |
    | trace | 772.542 | 3370.692 |

- **Why neither was adopted.** The trouble with the lowerer was how it was organized, not where it lived. A
  library needs a way to select the compiler, image machinery to keep it out of executables, and the lowerer's
  internals as its interface, and its emitter cannot call back into the core's. The lowerer's split into files
  gives the separation without any of that ("The lowerer split into files", under "Kernel pins and reproducible
  stage 0").
- The small library's edge cases found one difference in the typed path: `(= X X)` is false in typed code
  when X is a NaN, and true in ordinary code, where a NaN equals itself when both sides are the same object.
  A float in a register has no identity, so the typed path cannot match that cheaply.

### Arrays of doubles, and doubles read at an index of doubles (2026-11-16, Apple M3 Max at load near 2.5 and the idle Ryzen VM, against the commit before)

- **Why.** Typed code over doubles indexes bytes with `(fx* I 8)`, a checked product, ten instructions on arm64, for
  each access; that was what kept typed spectral behind the hand-written version on arm64. Arrays of doubles
  and of 64-bit words were to be ergonomic, each in a namespace of its own; this is the first.
- **What.**
  - Two instructions, `float-load-index` and `float-store-index`, read and write the double at an index of
    doubles: the check compares the index with the length in doubles, and the access scales it. A buffer that a
    loop reaches only so keeps that length, `length >> 3`, worked out on the way in, as kept memory keeps a
    limit for a width; one reached both ways takes the general path. The slow path tells the index of bytes, as
    an access at that index would have, or the element's when that is past 64 bits.
  - The lowerer reads and writes a double at X times 8, X a fixnum, so (`scaled-index?`), through the lets of
    inlining. Not at X shifted left by 3, which keeps 62 bits where the access would not. An X whose product
    would overflow raises as an index past the end, as typed code already does for an index of bytes.
  - `lib/floats.shen`, module `floats`, in namespace `floats`: `floats.t`, a byte buffer as doubles, with `new`,
    `get`, `set`, `length`, `of-list`, `to-list`, `bytes` and `of-bytes`, each small enough to inline. It shadows
    `get`, `set` and `length`, so a namespace that imports them reads `(get V I)`; nothing is global.
- **Measured** with `make bench-numeric`'s typed programs, which already read `(shen-jit.f64 V (fx* J 8))`,
  alternating rounds, medians, every check equal. arm64, ten rounds: spectral 14.04 -> 11.05 ms, now faster than by
  hand (12.9 to 13.7); the rest unchanged. x86-64, seven: spectral 21.83 -> 20.70; heat 54.7 -> 59.8, its swing
  with where things lie; the tracer, whose rendering is the same code, within its spread.
- Tests in `tests/typed.shen`: scaled reads in a loop and out of one, stores, an index past either end, which
  says what untyped code says, one past 64 bits, and a typed module over `floats` with its names imported.
  `make test-core` passes on both machines.

### 64-bit words, and typed bodies inlined at any depth (2026-11-16, Apple M3 Max at load near 2 and the idle Ryzen VM, against the commit before)

- **Why.** Typed code had fixnums of 62 bits, overflow checked, so the tracer computed its xorshift64* random numbers
  and its FNV-1a hash as 32-bit halves in bytes, much of its time. Words were to be ergonomic, in a
  namespace of their own, and to stay in registers: they exist to compute, and leave as bytes or a fixnum.
- **A word boxed as 8 bytes.** A boxed word is a byte buffer of 8, little-endian, so equality, hashing, printing
  and images take it as they take bytes, and `word.get` and `word.set` are a load and a store. A heap type
  of its own was weighed and left: all it would save is the box, which typed code makes only where a word leaves
  its registers, and that is rare. Untyped code allocates for each operation.
- **What.**
  - One primitive, `shen-jit.word-op`, its operation named by a symbol, `wof`, `w+`, `wshr` and so on, so the port
    adds one name, not twenty. `lib/word.shen`, module `word`, defines each function as one call of it, small
    enough to inline anywhere; `word.set` is a copy of 8 bytes, `(shen-jit.copy-bytes B I W 0 8)`. Its namespace
    shadows `+`, `-`, `*`, the comparisons, `get` and `set`, so a namespace that imports them reads `(+ A B)`.
  - In the lowerer, a third kind, `bits`, a 64-bit word in a word register, beside `word`, a fixnum there: a
    `word.t` parameter is read with `word-load64`, each operation is the word instruction that hand-written code
    has, a comparison a `word-unless` jump, `word.to-fixnum` is `fix+` of the word and 0, which checks it, and a
    word leaves as 8 new bytes, `shen-jit.bytes` and `word-store64`. No instruction is new.
  - **Typed bodies at any depth.** The tracer rewritten with words was slower, 0.896 s against 0.725 on arm64:
    `trace.path` had gone back to boxed code. Its `rnd.next`, a typed body with `let`s, now lay three levels below
    it, past the inline depth of two, so it stayed a call, and code with a call keeps nothing in registers. A
    typed body exists only where its own code calls nothing, and inlines only into code that keeps registers;
    where it is sealed it cannot be redefined and was made after all it calls, so inlining it at any depth copies
    no more than its own code held, and no cycle can form. Sealed typed bodies inline at any depth; loops stay
    two levels deep. Of the typed benchmarks, only `trace.path` and n-body's `nb.steps` change (19 -> 228
    instructions, 1.666 -> 1.672 ms over fifteen alternating rounds, the same); untyped code, the kernel's
    lowered code among it, does not.
  - The tracer keeps its random state and its hash as words.
- **Measured,** alternating rounds, medians, the image's check equal: the tracer, arm64, five rounds, 0.73 -> 0.42 s,
  against 0.34 to 0.35 by hand and 0.22 in C; x86-64, seven, 1.40 -> 0.71, against 0.55 by hand and 0.37 in C. The
  numeric programs are unchanged on arm64, five rounds.
- Tests: `tests/typed/words.shen`, a typed module over `word`, checked in `tests/typed.shen` against values worked
  out apart: xorshift64* and its float, FNV-1a of "hello", a word stored and an unsigned comparison, the
  instructions chosen and no `shen-jit.word-op` left in the loops, the same results untyped, and a helper of a
  helper three levels into a loop, which keeps registers only with the depth rule. `make test-differential`
  runs the primitive with the others: 21954798 checks.

### Arrays of words, read by element (2026-11-16, Apple M3 Max, on one build)

- **Why.** Arrays of 64-bit words were asked for with arrays of doubles: hash tables, bit sets and random states
  keep words in arrays, and reading one at `(fx* I 8)` costs a checked product each time.
- **What.** `lib/words.shen`, module `words`, in namespace `words`, as `floats` is: `words.t`, a byte buffer as
  words, with `new`, `get`, `set`, `length`, `of-list`, `to-list`, `bytes` and `of-bytes`. Two lowered-only
  instructions, `word-load-index` and `word-store-index`, read and write the word at an index of words, as
  `float-load-index` does doubles, with the same check against the length in elements and the same kept length
  in a loop. The lowerer takes `wget`, `shen-jit.s64!` and the 8-byte copy of `word.set` at X times 8 so.
  `words.get` and `words.set` call the primitives themselves: written over `word.get`, the product was bound to
  a variable by inlining before the access, which then read at it.
- **Measured.** A typed loop xoring a million words, 200 times, on one build: 56 ms by element against 109 at the
  product, `(word.get V (fx* I 8))`.
- Tests in `tests/typed.shen`: a fold and a stepping loop over an array, their instructions, no product and no
  primitive left, the same results untyped, and an index past the end, typed and untyped.

### Floats truncated to fixnums (2026-11-16, Apple M3 Max, against the commit before)

- **Why.** `numbers` had no conversion from a float to a fixnum, so the typed tracer found each byte of its image
  by halving, eight compares, where C truncates; numeric code that bins, indexes a grid or makes a pixel needs one.
- **What.** A primitive, `shen-jit.truncate`: a number truncated towards zero, a fixnum as it is, and a float
  outside the fixnums, a NaN or an infinity among them, raising "integer overflow". `numbers` defines `fl->fx` as
  it, beside `fx->fl`. In registers it is a lowered-only instruction, `fix-from-float`: two float compares with
  the least fixnum and 2^61, which a NaN fails, a branch not taken to an out-of-line raise, then the conversion.
  One compare of the magnitude would have refused the least fixnum, which then needed its own slow path. Not
  folded when constant, as that would raise while compiling.
- **Measured.** The tracer's bytes are made once a pixel, so its time is the same, 0.42 s on arm64, and its image's
  check too; the source is shorter.
- Tests in `tests/typed.shen`, in registers and through the primitive: truncation of positive and negative floats,
  the least fixnum, a pixel's byte, and the raises for 1e300, 2^61, a NaN and a symbol; and in
  `tests/kl/eval-cases.kl`.

### Bytes counted in fixnums, and typed loops over buffer views in registers (2026-11-16 and 17, Apple M3 Max)

Byte indices, lengths and limits use `fixnum` across the library boundaries that process them. They had used
`number`, so a fractional byte index could typecheck and fail at runtime. Typed callers also boxed their
loop counters and converted them at every access.

- **Rejected: implicit subtyping and ordinary sums.** Widening `fixnum` to `number` increased the kernel's
  12-program inference total from 1,853,050 to 2,136,098 and the time from 120 to 131 ms. Library clients
  rose 7 to 26%. Widening floats too took 2,419,146 and 143 ms. Adding rules for sums, differences and products
  gave each open binding two proofs. Four sums took 62,792 inferences and eight took over two minutes.
  Guarding widening and excluding literals and sums kept the search manageable at 2,120,930 inferences,
  but early sums still inferred as `number`. Distinct operators require no change to rule priority in the kernel.
- **Kept: the typed buffer view.** Typed checks and accessors load before their consumers. Three million
  `copy!` calls took 0.088 s against 0.104 on main and 0.236 with accessors loaded late. Encoding 360 KB of JSON
  took 0.153 s against 0.20 on main and 0.29 with late accessors. Register lowering picks up typed numeric
  fields and `bytes-length`, infers the kind of a branch whose sibling raises, and boxes error arguments
  before formatting. Inlining the pointer tag test also avoids a C call on every access.
- **Measured against the preceding build.** Over 100 scans of a 1 MiB view, three alternating rounds went
  from 1.32–1.33 to 0.37 s with length saved, and 1.97–2.02 to 0.62 s with length read each round. Direct
  storage access stayed at 0.042 s. Typechecking the accessors increased buffer load time from 16.8 to 20.0 ms
  and client inferences by 3 to 8%. Numeric results and timings held, independent workloads stayed within
  2%, and all 21,956,280 differential checks passed.
- **Boundaries left in place.** A call to the shared storage check kept readers boxed; their hot path tests
  storage directly. Raising through a helper also prevented loop lowering, so the accessors raise inline.
  A typed `cond` failed on both hosts, so the storage check uses nested `if`s. Hoisting repeated view checks
  remains an option because the fields are immutable and the loop does not call out.

### Literals by expected kind, and `fx=` (2026-11-18, Apple M3 Max, on one executable)

- **What.** The `fixnum` and `float` rules for a literal ("Numbers by operator, not by subtype", above) apply only
  where that kind is expected, and an open literal follows the kernel's `number` rule, so a `let` that binds a
  literal before its use writes `(fixnum 1)` or `(float 1.5)`. **Rejected: the rules applying where no type is
  expected too,** which make an integer a `fixnum` as well as a `number`, so that a type error after open integer
  payloads is searched for once for each choice. The filesystem copy counters take their type from a constructor
  typed to give a vector of fixnums (the typed filesystem client 6,738 inferences), the HTTP head scanner's state
  from a local type ascription, and the I/O guide writes `(type [] io.buffer-options)` for an empty options binding.
  `fx=` gives both its operands an expected `fixnum`, where `=` and `element?` infer their arguments from left to
  right.
- **Measured.** With `result` and `numbers` loaded, six and eight rejected literal bindings took 6,725 and 10,517
  inferences against 133,150 and 686,302; twenty report their error after 50,405 with `numbers` and 74,563 with
  HTTP's server stack, where both reached the default limit. The grammar client took 12,663 against 12,793 and the
  HTTP request client 7,146 against 7,166.
- **The head scanner's state.** 8,000 HTTP head captures in 1,024- and 32-byte chunks: the state expression passed as
  an argument took 24.21 and 62.65 ms against 22.96 and 61.39, and typing the existing local binding 23.04 and
  61.06 against 23.05 and 61.40 (seven alternated runs). With `fx=` (11 alternated runs), a typed helper for the next
  state took 27.15 and 65.92, the state as the recursive call's first argument 23.99 and 63.04, and the local
  ascription 23.27 and 62.12, which stays.

### A result library, and `let-ok` over `bind` (2026-11-16 to 18, Apple M3 Max)

`result.let-ok` expands to `bind` with a typed continuation. Library-specific result types are synonyms for
`result.t` with their own error types. Standalone `declare` must spell the expanded type because it runs
before synonym expansion. The constructor and search decisions are recorded under "Managed structs".

- **Rejected: results as lists.** The list proposal preserved untyped matches and took I/O clients within
  5% of their old inference counts. It retained two-way rules, allocated two cons cells for one payload and
  exposed the three-element type's unification with an arrow.
- **Measured with list outcomes.** Over four alternating rounds a 1 KiB response sent to memory cost
  1,108–1,135 ns before and 1,118–1,133 with `bind`. Sealed, it cost 1,054–1,078 and 1,067–1,093.
  A 50-chunk response took 23.7–24.0 to 24.1–24.8 µs open, and 21.4–22.2 to 21.7–21.8 sealed.
  Sealing lets the continuation inline where it is applied.

### Left rules guarded by an occurs test, tried and left for later (2026-11-16, Apple M3 Max)

Two-way result rules multiplied retries on malformed typed clients. An occurs guard cut the HTTP and two JSON
cases from 13.7 million, 21.0 million and over 200 million inferences to 10,408, 13,462 and 51,647.
Equality rejected nested patterns and a cut did not stop earlier structural alternatives. Generic rules
reduced 35 clauses to seven and the `interpreter` client, after loading I/O libraries, from 787,654 to 455,535
inferences (359,479 with no left rules). A kernel `lr-rule` guard reduced the 12-program total from
1,853,050 to 1,533,113. Set aside because guards removed valid proofs involving expression premises,
open subjects or a user rule reading the hypotheses with `ctxt`.

### A subprocess's failure as one error (2026-11-16 and 18, Apple M3 Max)

`process` uses `(:result.err (@p Error Reports))`. An early failure has an empty list and a single-child
operation has one report, so typed clients can use `result.let-ok` throughout. Keeping the partial result
alone would require a value for launch failures. Putting the reports in `io.error` would make a general I/O
type carry process-specific data. The process and Tree-sitter application tests cover the new shape.

### Signals passed on to a child's group (2026-12-04, Apple M3 Max)

- **The problem.** A child started with `[group true]` is in a process group of its own, so the Ctrl-C and hang-up
  that a terminal sends to its program's group never reach it, and neither does a SIGTERM sent to the program. The
  program ended at once, as scripts take those signals, and the child kept running. `process.run` and pipelines group
  each child by default, so this was any script waiting on a child; `make change-history` left its map's process, with
  up to 15 minutes and a 4 GB heap, running after Ctrl-C stopped the server.
- **Done.** The POSIX adapter keeps the groups it made and has not reaped in a table of 1,024 slots, and installs,
  before its first group, a handler for SIGHUP, SIGINT and SIGTERM that sends the signal to each of them, then calls
  the handler it replaced, or restores the default and raises the signal again, so the program still ends by it. A
  signal ignored when the first group is made stays ignored and is not passed on. A child that runs Shen/JIT passes it
  on to its own groups in turn. About 65 lines of C. A group leaves the table before its leader is reaped, so a signal
  cannot reach a reused group ID. At the REPL, whose handler is there first, Ctrl-C reaches the groups and then
  interrupts the input, as for a child in the terminal's group.
- **Checked.** `tests/process.py` starts a grouped child, sends each signal to the program alone, and expects the
  program to end by it and the child to be gone; a SIGHUP the program ignores leaves both running. Against main's
  adapter the first check fails: "a grouped child outlived its parent's SIGHUP". `make test-process` takes 5 s.
- **Rejected: scripts catching Ctrl-C and SIGTERM as the REPL catches Ctrl-C,** so that scopes would clean up. Every
  loop of every script would then test for an interrupt, as compiled code does once the REPL catches Ctrl-C, for the
  few programs that hold a grouped child. **Rejected: Linux's `PR_SET_PDEATHSIG`,** which needs code
  between `fork` and `exec`, where the adapter uses `posix_spawn`, and which macOS does not have. **Left as it is:
  Windows,** where a new process group does not receive the console's Ctrl-C. A console control handler could end the
  jobs, untested here and without a client there.

### Formulas over the integers (2026-11-23, Apple M3 Max at load 2 to 4, Z3 5.3.1)

- **Built:** `lib/smt.shen`, which tells whether formulas over the integers can hold together: 550 lines of code with the check of its
  proofs, Shen alone. It is for conditions on typed code, the entry after this one.
- **No SAT core, and no Z3.** Conditions ask about small conjunctions, so a search that splits one `or` at a time is
  enough: a query of five facts takes 14 µs. Z3 was tried first, behind a type rule, through four C functions, and
  worked. It would have to be installed to typecheck a program, and its releases could change what typechecks.
- **Difference logic alone, rejected.** It has no `Start + Count <= Length`, the check that buffers make most. Fourier
  and Motzkin's elimination, with bounds rounded down, takes it, and gives proofs that are sums of rows. Simplex, not
  tried, would make fewer sums and take more code. No bignums: an overflow raises, and the answer is then unknown.
- **The order of elimination.** The unknown that adds fewest rows was eliminated first, also where that loses integers: of `i = 4q`, `e = 4r`
  and `i < e`, the rows for `q` and `r` went, and with them that `i + 4 <= e`. An unknown with no multiple in its bounds on one side, or in
  an equation, goes first. Of 60,000 formulas, 539 were unknown and 225 are, of which 29 and not 103 have no model. No slower: 100 unknowns
  in a chain 5.3 ms against 6.2, 100 bounded pairs 45 against 56.
- **The search is not trusted.** `check` tries every model, and checks every proof, before it gives it. What an answer
  rests on is reading formulas into rows and the check of a proof, the second typed and 139 lines with its types. The
  check stopped three bugs of the search as it was written: what a proof used left out the propositions; steps were
  kept up to the last one made, and not to the one that refuted; and rows kept their numbers when a proof was moved out
  of a case. A fourth, a coefficient of 0 that was kept, did not end, which generated formulas showed.
- **Its struct rules are precluded.** Once loaded, each was tried wherever a type was open: a function that binds a call by
  `let` took 12,534 inferences with them in scope and 2,167 without.
- **Not faster, though it could be.** The 112 queries of three typed test files have 6 facts at most, and take 1.0 to 1.4 of the 5 to 13 ms
  that a file loads in, mostly the first. The greatest of ten numbers, or six pigeons in five holes, end the budget, in 0.2 s at most. Leaving out
  facts that share no unknown with the question, learning from cases, and choosing an unknown again when the first integer tried does not do were not tried.
- **Checked:** 580 generated formulas against every value of a box; 213 tries of a proof where a formula it needs is gone and the rest
  can hold, which must fail. Apart from the suite, 60,000 formulas against Z3 (`make test-smt-z3`), with no answer that differs and under 1% unknown.
- **Left out:** products of unknowns, and any fact that an overflow elsewhere makes unknown: a bound near 2^61 beside two others ends the query.
- **Unit propagation, satisfied choices and cached elimination** (2026-11-27, Apple M3 Max, A/B against `main`). `open-choice` now walks `facts.choices` directly, skips choices that already hold under `facts.props` or `facts.rows`, and counts open disjuncts so 0-open conflicts and 1-open unit choices run before calling `refute`. Branches that add no rows reuse the parent's `refute` result; branches that add a row directly contradicting another close in one step (`quick-refute`), as does `add-lines` via `opposite-contradiction` and non-allocating `negated-terms?`. `lib/smt-proof.shen` is unchanged (+113 lines in `lib/smt.shen`). Interleaved 5-round medians: `refine-generate.run-wide` 1,078.5 to 891.8 ms (0.827), `refine_bytes` 97.3 to 81.7 ms (0.840), `tests/refine.shen` 1,243.4 to 1,156.0 ms (0.930), `refine-generate.run-patterns` 1,304.8 to 1,231.7 ms (0.944), `tests/smt.shen` 116.2 to 113.2 ms (0.974), `smt-z3` (3,000 queries) 132.9 to 130.6 ms (0.982). On direct `smt.check` cases: 3-hole pigeonhole (20 runs) 28.9 to 3.6 ms, 4-hole pigeonhole previously out of budget now proved `unsat` in 11 ms, 18 subsumed choices (50 runs) 2.9 to 0.79 ms, 20-step propositional chain (50 runs) 5.1 to 2.1 ms. Checked with `make test-smt` and 40,000 generated queries against Z3 5.3.1 (0 differences).
- **Choices that hold, split where no integers are found** (2026-11-27, Apple M3 Max, against the commit above, in budget spent, which counts sums and cases). Passing over an `or` that already holds lost models: where the rows left had rational solutions and no integers were found, `main` had reached a model through the row of another part. Over 12,000 generated queries of 8 to 18 formulas (seeds 7, 11, 12 and 13), 3 `sat` answers became `unknown`, and 3 of `make test-smt-z3`'s 3,000 at seed 23. Now, once no choice is left and the rows are stuck, each such `or` is split, one at a time, and its cases split no other: all 6 answers are back, for 6.6% more budget over the 12,000 (175,770 to 187,338), 1.1% on `smt-z3` at seed 7, 8 more on `tests/refine.shen`'s 121,357 and none on `refine-generate.run-wide`. Splitting them as `main` did, each under the last, brought the answers back too but cost 13.6% (199,662), and one query found `sat` in 1,057 ran out of budget again; one at a time it takes 9,160. Tried and left: ties between choices with as few open cases go to the newest, as `open-choice` walks them newest first, where `main` took the oldest. Taking the oldest cut `tests/refine.shen` from 121,357 to 73,350, the 4-hole pigeonhole from 7,356 to 3,133 and a generated query from 77,264 to 1,675, but raised `refine-generate.run-wide` from 83,583 to 131,291. `tests/smt.shen` now proves the 4-hole pigeonhole within the default budget, in 10,429, where `main` runs out even of 200,000.
- **Analysis tools over `datalog` and `smt`** (2026-11-29, Apple M3 Max, `main` `b710e40d`). Built `tools/scan-bytecode.shen` (`tools/scan-bytecode.shenmod`) and `tools/check-opt.shen` (`tools/check-opt.shenmod`) to replace manual bytecode dumps and ad-hoc edge-case checks during optimization and review work (motivated by the typed buffer-loop hoisting review), with no runtime or lowerer changes. `scan-bytecode` uses one shared instruction-successor function (`insn-succs`) for forward flow and CFG extraction—tracking entry arities, a 3-bit Boolean guard lattice (`{true, false, non-bool}`), active handler stacks, and closed-load-set sealed targets—and derives loop nesting by CFG dominance over `(Entry, PC)` states. Confirmed loops and call reachability follow intra-procedural bytecode and closed-load-set sealed Shen bindings only; open calls, unresolved sealed calls, direct foreign `float-call1/2/3`, and computed calls (`call-value`, `tail-call-value`, `shen-jit.apply`) stay visible and propagate upstream via `fn-reaches-unresolved`, `fn-possible-unresolved`, and `fn-complete?`. Possible loops use the same dominance and enclosing-loop nesting rules on the candidate-resolved graph (`possible-loop-heads` for deduplicated summaries, `possible-loops` retaining supporting sites and call kinds). Reads loaded functions, `-m` modules under `SHEN_JIT_PATH=lib`, and single-file or full 24-file stage 0 `.sbc` load sets (keyed by outer `defun` name, handling `MIN_FIXNUM` and floats; full stage 0: 1,467 functions, 69,615 instructions, 213 confirmed loops, 0 possible loops, 3 open calls, 0 unresolved sealed). `check-opt` wraps `smt` with vacuous-assumption detection, `rewrite-safe` (establishing normal-return equivalence and Boolean agreement over symbolic bounds `[-m, m - 1]`; error identity and ordering still need a separate check), `preserves`, `implies`, `equiv`, `same`, `in-range`, `fixnum-safe`, and unknown-preserving `max-valid`/`min-valid`. On `buffer.u8`, `check-opt` catches `start + at` overflowing where `at < end - start` raises a range error; on `buffer-loop.with-ends`, `scan-bytecode` includes inner loop 17 in outer loop 10's 22-op cycle while dropping error-formatting paths. Self-contained suites: `tests/scan_bytecode.shen` (197 checks in `test-datalog`) and `tests/check_opt.shen` (37 checks in `test-smt`).
- **Which error a rewrite raises, in `tools/check-opt.shen`** (2026-12-04, Apple M3 Max). `rewrite-safe` proved that
  two expressions raise in the same states, and left which error each raises to a separate check, as its comment said.
  `same-raise` is that check: each side is its guards, `[Cond Error]` pairs checked in order, and one formula asks
  whether a state has the first failing guards of the two sides give errors that differ, so it is proved, vacuous or a
  counterexample, as the other checks are. `guards-ok` gives a side's `[and ...]` for `rewrite-safe`. Two guards with
  different errors swapped give a counterexample, and are proved where both cannot fail: `0 <= at` and `at < len`
  once `len >= 0`. 9 checks in `tests/check_opt.shen`, 46 in all.
- **One loop-nesting rule set for both modes in `tools/scan-bytecode.shen`** (2026-11-29, Apple M3 Max, against the commit before, `simplifications` `421342c7`). The separate confirmed and candidate loop-dominance and nesting rules became one set parameterized by `Mode` (`confirmed` / `candidate`), the candidate mode gated on `maybe-back-edge`, so that a function with no uncertain back edge pays nothing more: -56 lines. Checked with `make test-datalog` (197 scanner checks), `scan.report-stage0` (1,461 functions, 68,408 instructions, 209 confirmed loops, no possible ones) and `scan.report-sbc` on `shen-jit.sbc` (no confirmed loops, 51 possible ones).

### Conditions proved as typed code is checked (2026-11-25, Apple M3 Max at load 2 to 4)

- **Built:** `lib/refine.shen`, which gives functions conditions and promises, and conditions names, and has typed
  code prove them: 1,635 lines of code, with `refine-walk.shen`, which walks that code, and `refine-prove.shen`,
  what it makes of it for `smt`. The only change outside `lib/` is in the port, a call around each check, which gives
  the form to evaluate besides, and the same around what `input+` reads.
- **`define-checked`** is `define` with `{requires P ...}` and `{ensures Q ...}`, of names that the signature has, `{X
  : fixnum --> R : fixnum}`. It was `refine.define`, with `(X Y) where P --> R where Q`, which gave `where` and `-->`
  a second meaning each and took names apart from their types. The reader gives `{`, `}` and `:` as symbols already,
  so only the names are taken out. In a namespace the two words would be its own, so a syntax handler protects them,
  as `deflayout`'s fields are. Not `define` itself: it would put a source form before a core one, and change how code
  that has nothing to do with conditions is read. Not `define-proved`, as under `(tc -)` nothing is.
- **The kernel checks what was written, and then that is walked as it would run.** Each expression is a term, and what
  is known is a list of formulas: the condition, what the clause's patterns are and that those before it did not
  match, the test of an `if` in its branches, what a call promised after it. What a call needs is asked where it is.
  What is learned in a part that may not run is known after it as an implication, and arguments know only what was
  before them all, as they run in any order.
- **Rejected, after it was built: facts through the type checker.** A `where` guard is a hypothesis there already,
  which a rule reads with `ctxt`. The test of an `if`, what a `let` binds and the clauses before are not. So what was
  checked of a form had markers for those, `(let V (type (type 0 never) (known P)) E)`, where a datatype's rules added
  P to the hypotheses, and one for what each call needs; what was evaluated had none, and the calls that were proved
  were found in it again. A refined type was a type, with rules for what is of it. With contracts from elsewhere and
  products, below, that was 1,916 lines, where this is 1,635 with both. 60 functions took 92,537 inferences and
  14.8 ms, where this takes 42,664 and 10.0. As each marker costs, a plain `define` of each had none, and knew its
  guards alone, for 42,294 and 5.8; it knows as much as any now, for 42,534 and 7.3.
- **What three reviews found of it,** by agents told to break it, after the suite, planted bugs and 100,000 generated
  functions had not: programs that proved what was not so, of 23 kinds, then 15, then 13, and an outside one six more.
  Most came of asking a type checker. The variables of a pattern are not its own, what a `let` binds has a name that
  another may have, a pattern written again is what it matched, a rule such as `X : any` looks at nothing in a term,
  and a check that goes back leaves what it marked. Each fix was a transformation of what is checked, and what is
  checked and what is evaluated had to be walked alike. Their programs are in `tests/refine_sound.shen`. **First the
  markers were in the source,** which what is read and never checked believed, as did a program that wrote one.
- **What it could do that this cannot:** a refined type inside another, as `(list natural)` or `(natural --> fixnum)`,
  a pattern's variable that a datatype's rule types, and a lambda's argument by the type wanted of it. A list's
  condition is said of the list now, by a predicate, and a refined type in a type is an error.
- **A refined type is a name** for its base, as a synonym, and for a condition on a whole argument, result or field of
  a struct, and so joins what a contract requires and ensures, in a plain `define` too, which tests it. A struct's
  constructor and setters test nothing, as `defstruct` made them, so they are for direct calls alone, and `(fn
  lamp.make)` is refused: a generated function that was given one found that nothing tested it.
- **A term's type is found again,** from signatures and from what calls are given, as the kernel says that code is
  typed and not how. It is a type that the value is of, whatever the kernel took it for, as a program may have a rule
  that a fixnum is a number. So what a variable in a function's type stands for is of all that the call is given,
  unknown if the type of one argument is, and in no function or vector that the call gives, which may be given more.
  What holds of a value's type only is asked of it: which of two readings `=` has, and whether what it compares may
  change. Four of the holes below were here.
- **Not proved is an error at once,** which names the function and its rule, the condition alone, and values for which
  it fails, or says which call may be another each time. A condition that calls a function with one must be proved
  where it is, as the test that F makes of it would otherwise raise.
- **Where nothing is read, nothing is assumed.** A Boolean that cannot be read is true where it is known and false
  where it is needed, the other way round under `not`. A call that is not declared pure is another unknown each time.
- **Conditions are tested where they are not proved,** by the function under its own name: in calls from untyped code,
  through `fn`, and checked before F had the condition. Typed calls that were proved are tested there too, or go to
  F's body.
- **A contract is in force as the type of its function is.** It is its function's once the definition was evaluated,
  until another is, as told by its source, which tracking it keeps, or by its procedure where there is none. An
  expression, which is evaluated at once, is checked by those. So is a definition, but by the contracts of what is
  defined after it in its file, as by the types of that: the port gives each form with all that is read with it. First
  it was from when it was read, so that a file that did not read left its contracts on the functions that were there,
  and a plain `define` left that of the `define-checked` it replaced; 6 of 14 sequences of files written to try it
  went wrong. Then it was once the types were declared, which another file does too: a definition that was refused was
  believed by the next file that defined the function. A `refine.type` of a struct's field is as the struct was made.
- **Each contract that a function has had has a body,** so that what was proved of one does not run what needs
  another, made once a definition that may call it is checked. Its name is a `gensym`. It was `F.%body`, and a program
  that named it was refused, as the outside review found not everywhere. What is checked is told from a plain `define`
  of the name by a stamp in its first clause, which says what was read with it: two definitions of one function in a
  file are each checked by their own.
- **A contract under `(tc -)`** is taken by a form that is evaluated after the definition. It was taken as it was
  read, and a macro took that of a function away as a `define` of it was read.
- **A term is read in four ways,** each with a name of its own: as an integer, by its place among numbers, as which
  thing it is, and as true or false.
- **Numbers by order, as integers.** What is true of an order of finitely many numbers is true of integers if those
  that are written are far enough apart for every other to fit between two. So the solver needed no strict bounds
  between fractions. Shen/JIT compares integers with floats exactly, without which there would be no order. Arithmetic
  is not read, as floats round. A float that is no number has a proposition that says so, under which every comparison
  is false, and two of them may be equal, as `=` is true of one object.
- **Symbols and strings are integers too,** each constant its own. `=` of lists and pairs of these and of numbers is a
  proposition, and by parts where both are written. Of anything else it is another each time, as the elements of a
  vector change.
- **A pattern matches what is equal to it.** 1 matches 1.0, which is `=` to it and no fixnum, and 9007199254740992 a
  float that is no less when 1 is added. So a number in a pattern says of what it matched that it is equal, as a
  variable that is there again does. The kernel takes a pattern that is written again in the action for what it
  matched, unless a `let` or a lambda has one of its names, so that is what it is read as, and of one with a variable
  twice only its type is. A float that is written is not the fixnum that it is equal to: 25 and 2.5e1 were one term,
  and one key.
- **What a pattern's variable is may change.** The kernel puts `(account.balance A)` wherever the variable of
  `(:account balance <- B)` is written, in a closure too, so a guard of B says nothing of B in the action. Where a
  pattern is in a vector, a mutable field or a pattern of one's own, an occurrence is another value each time, of
  which what the field's reader promises is known. **Rejected: to bind it once in what is evaluated,** which would
  change what a program does as it is loaded with `refine`.
- **Terms that double are named.** Each `let` that is used twice, a definition in an argument of itself and an `if` in
  the test of another doubled what was read: ten nested clamps did not end. What has over 100 parts is a name, equal
  to what it is.
- **Nothing is kept that only what was asked names.** The terms of what a call needs were kept once it was proved,
  with what is so of them, and so were those of a `freeze` or a lambda: five reads of masked indices ran out of
  budget. They go, and what is known of a value does not say of what it was made.
- **A promise `(= R P)` is a definition,** read in place of the call, in conditions too, at most 100 times for one
  call, for what they cost. What `refine.trust` says holds whatever the arguments, so that a length that may be
  negative is said to be nothing.
- **A shift and a mask by a constant are division:** `(shift-right A 3)` is `R` with `8R <= A < 8R + 8`, and `(bit-and
  A 7)` is what is left over. `fxremainder` is tied to `fxquotient` the same way. These are terms of the prover's and
  not `refine.trust`s, as a trust cannot raise 2 to a power. A left shift is a product for what fits in 24 bits:
  between the bounds at which it loses none, sums of two rows leave the fixnums, and 47 of 10,000 generated functions
  that had loaded were refused. `lib` has about 50 constant shifts to the right and 40 masks.
- **`element?` of a list that is written** is the `or` of its equations; of any other it is a value of its own.
- **Unsound on the way, of no checker,** each accepted by a suite that passed, and what found it. Promises that define
  each other in a circle, by functions that only raise, made one call two things, and three different pairs were
  impossible, as `(bit * fixnum)` was read as `bit` (about 90 definitions written by hand). `(fail)`, and what `(where
  G E)` gives as an action, were taken for what the function gives; `fail-if` is a retry only at the head of a `<-`
  clause's action (a review, and what the kernel makes of `<-`). `((fst P) X)` was read as a call of a pure function,
  `=` of what changes, and 1 and 1.0, as the same each time, and a field as of its type in what is no such struct (a
  review). What is taken by name was known of a program's own, as `span.make`, or `buffer.length` where a program has
  a `buffer` (a review). What a function with some of its arguments is given was known to have been evaluated, which
  the lambda that the reader makes of it does not do (the outside review). `refine.type any X : A where true` made a
  fixnum an octet (a review).
- **And in this, as it was written:** a call's result was of the type of its first argument (`(pick 1 2.5)`), an
  argument whose type is not known said nothing of what the others are, and what `(twice (later-of 0))` gives was a
  fixnum as 0 is. A pattern written again was what it matched where a `let` had taken its variable, if only to be what
  it was, where it has a wildcard, and where it is there twice. A member of a union that nothing is of made the rest
  of a function impossible. A `let` of `5` was the constant, and one of `if` the form. A plain `define` tested
  nothing, as one that is given to a function must. An expression called a body that its file defines after it.
  Reading the code found seven, random typed programs, in which each expression's type and term are compared with its
  value, two, and earlier programs, the generators and the sessions one each. 48,000 of those programs, with 534,000
  values and 514,000 terms, break nothing now; with any of seven faults planted in the types they break 18 to 170
  times in 1,600. As that check was first written it compared no term that has an argument in it. **Why no generator
  had shown them:** they called no polymorphic function with what differs, wrote no pattern again, and bound no name
  that a `let` should not.
- **What a fourth review found,** by an agent told to break this design, who read its code and its guide: 13 programs
  that proved what was not so, and seven that failed or ran something else. The kernel compiles a definition without
  `protect`, so `(protect X)` is the value of X, and what is in one runs; a `let` or a lambda may bind a constant, or
  a form, which the kernel then puts wherever that is written, in a pattern too; a pattern is written again as `=` has
  it, as 2.5e1 is 25. A lambda that the reader makes of a function with some of its arguments works them out at each
  call, so `(fx+ (cell.m C))` is not the same each time, nor is `(= V)` of a vector, nor a lambda or an argument that
  a pure function is given. A field was known by its type as it is now, where its constructor tests it as it was; it
  is known by its reader's promise. A refined type over a triple was its first element; `input+` was checked by the
  kernel alone, so that what it read made a struct with a field that is not so; a `cond` that a rule types was a call;
  a file that a side condition loads cleared what was known of the one being checked; a program's own `refine.valued`
  was a term. And: a condition with a function given some of its arguments raised as it was tested, as no reader had
  made a lambda of it; a result written as a function in brackets, or as a synonym, made one of a single argument; a
  definition under `(tc -)` left its old body to what was proved after it, which now calls it; a struct declared after
  what makes one gave a body that was never made; a refined type without its parameter failed in `refine`. Loading
  20,000 numbers in a list took 2.1 s, as the type of each tail was found again, and takes 0.1, and products, below,
  could take a minute where a condition did not follow. Left as they are, and said in the guide: a guard is believed
  in a rule of one's own of a variable that is read again, a datatype may give `boolean` to other values, and what
  untyped code makes of a struct is believed. Of all this, 56 lines. After it, the reviewer's generator loaded 22,488
  functions of 80,000, called 25 times each, mine 3,162 of 8,496, and 1,200 sessions and 38,400 typed programs ran,
  with nothing broken. Of 96 faults planted in what the fixes touched, the suite catches all but three, which change
  how long it takes, or what nothing reaches: three cases were added for those it missed at first.
- **A check that did not run.** The generators compared what a function gave with its promise by a pattern on its
  definition, one token too short, which never matched: no promise had been checked in any run. It is evaluated from
  the contract now, and the suite fails if no function that loads has one.
- **Tried on the project's code:** of 13 functions of `lib/net` and `lib/hyperloglog`, with conditions, 12 were proved
  as this was first built. The other shifts an index of no known size to the left.
- **What was proved is tested all the same,** for as long as proofs may be wrong, until `(refine.test -)`. Of the
  third review's programs, 24 show a condition, a promise or a type that is not so in the code before its fixes. With
  every condition tested 20 of them raise. It had to be asked for at first, by `(refine.test +)`. What it costs: a sum
  of 10 million bytes five times takes 280 ms against 82, and 90 in a plain `define`, and 300,000 binary searches of
  60,000 pairs of bytes 70 against 50. A condition is tested whole, and which part of it failed is looked for then: a
  clause for each part took 322. A condition that walks a list walks it at each call. Asking for none is for one
  module, as a library would otherwise take them from the program that uses it. Left out: testing promises, which
  would cost a function that has no condition its tail calls.
- **What it costs to load.** A plain definition takes some 25 µs more once `refine` is loaded, and no more inferences
  to speak of: the typed client of JSON takes 12.8 ms against 11.5 without `refine`, and that of grammars 16.4 against
  15.3 where a plain `define` knew its guards alone. The types of functions are asked for once in a clause: asked for
  each time, they were most of it.
- **Checked:** `make test-smt`. 72,000 generated functions, 25,291 of them loaded, called with each of a box, testing
  each condition as it runs, and 4,000 random sessions of files, half of them with nothing that was proved tested,
  with nothing broken. 646 cases that load or must not, what the reviews wrote among them. Of 950 programs of the
  reviews and of earlier trials, those that load and did not, or the other way, were looked at: what is refused has a
  refined type inside another, or is a use of what was defined again. Each clause of `refine`'s was taken out in turn,
  and each guard: the suite caught 492 of 624. Cases were added for what the others showed, and some 30 lines that did
  nothing were taken out. It catches 539 of 581 now, and the others take longer, prove less, say less in an error, or
  guard against what nothing yet makes, as a `define-checked` in a library. The suite tests nothing that was proved,
  as a test hides that the proof was wrong.
- **Not run:** Linux, Windows and x86-64, where CI runs the suite. Nothing but the port's own files changes in
  `generated.sha256`.
- **Left out:** what a vector holds, conditions over all of a list, which would take induction, linking an integer's
  place among numbers to its value, and float arithmetic. Names that the reader makes are shown, as Y123, and a call
  of what was defined by a file loaded within the file is not seen as one, and tested.

### Contracts of functions made elsewhere (2026-11-24, Apple M3 Max, against the commit before)

- **`refine.contract`** says what a function that is there already requires, and what of its result is trusted, and `buffer/contracts` says it of ten of
  `buffer`'s. Before, each needed a wrapper. Calls keep calling the function, which keeps its own tests, so there is no `F.%body`, and no
  function is made.
- **A call that is proved still calls F,** as a contract from elsewhere has no body.
- **Whom it binds.** As a property of F it would bind every typed source loaded later, libraries among them, whose authors asked for nothing. It is for the sources
  of modules that require the one it is in, directly, as the loader knows. Not through others: a module that proves its own calls would bind all that use it. Type
  rules are seen through others, as they let code be typed, where this refuses it.
- **Conditions are typechecked** where the function has a type, as nothing else would: a misspelt one would prove nothing and promise nothing.
- **What is asked is what is needed:** over small arguments, each of nine functions gives something where its contract holds and raises where it does not. `offset-at`
  takes a count below 0, and its contract does not.
- **Tried on the project's code,** in a copy, each module requiring `buffer/contracts`: of 104 calls in nine modules, 18 are proved as they are, the rest being in
  functions that do not say what they are given. With contracts on seven loops of `net/dns`, `net/fragments` and `net/ethernet`, all the reads and writes in
  them are, and what is left is asked of their callers, whose numbers come from packets. Not proved there: that `(wire.dns.size)` is 12, which nothing says, and that the `xor` of
  two numbers of 32 bits has 32 bits, as only their sum bounds it.
- **Each module's contract is its own.** A function had one, so that a module that only trusted something of it removed another's condition, as the third review found. Those that are for a module hold there together.
- **Not for what a layout makes,** whose functions test what they are given: a module that required both could not have a layout, as nothing it wrote could prove what those need. The definition that `deflayout` made is let off,
  and not its name, as a program's own of that name was too, until the outside review.
- **and, or and sums of more than two** were not read in what a contract keeps, which no macro expands: promises, types and trusts. What a call needs was, being in code.
- **Rejected: proved reads that skip a view's tests.** A contract would name a second function, to be called where its condition is proved: over the storage, whose own test would still keep it in memory. In a typed
  program a byte read through a view takes 3.8 ns, 1.2 without the view's tests, and the hash of the TCP listener, HalfSipHash over a view of 16 bytes, 1,525 ns and 735. Programs gain little. With every test of `buffer`'s reads
  and writes taken out of `lib`, proved or not, a TCP connection and 128 KB takes 5 to 10% less (380 to 416 µs against 421 to 432), a connection alone as long (about 11), and five commands of `shen-git` no less. 18 of 104 calls in those modules are proved
  as they are. An active open from a table gains the most, 1.75 µs against 2.6 to 3.1, and by its hash alone: over plain bytes, every test kept, it takes 455 ns and the open 1.48 µs, which needs no proof.
- **Checked:** 27 definitions that must not load, for that alone; that the code of a function is the same with a contract and without; modules that are bound and that are not. 20,000
  generated functions, a quarter of which may call one with a contract from elsewhere, with nothing broken in 1,907,226 calls, and 24 bugs
  planted before the review, of which the suite caught 23, as this was first built.

### The size of a layout and the width of xor (2026-11-24, Apple M3 Max, against the commit before)

The two facts that conditions on the network code lacked.

- **A layout's size is a number.** `deflayout` leaves the length as a property of `NAME.size`, which `refine` reads the call as, also where a `let` binds it. A
  trust for each layout would have said as much, in every program that uses one.
- **`bit-xor` and `bit-or` of numbers of 8, 16 or 32 bits have as many,** as three more alternatives for each. Only their sum bounded them before. Any other width is not known.
- **The TCP listener's hash is proved,** as it was over a view, but for its types: the rounds of HalfSipHash, 16 reads and writes, each stored word of 32 bits, which failed at
  the first stored `xor`. A file of it alone loads in 7.6 ms.
- **What it costs.** Of 20,000 generated functions, none was refused that had not been, and as many ended for want of budget, 9, as this was first built.
- **Checked:** each two of 35 numbers, beside what 8, 16 and 32 bits hold among them, for `or`, `xor` and `and`. 104 definitions must not load, and one past a
  layout. The sizes of two layouts, one in a namespace, against what their functions give. As this was first built, 10,000 generated functions, with nothing broken in 954,747 calls, and 16 bugs planted, all
  caught.

### Products of unknowns in conditions (2026-11-24, Apple M3 Max at load 2 to 4)

- **Why:** of eleven programs written as examples would be, those that index by row and column, or have pages of any size, were refused: `smt` is linear, and a product of two unknowns was an
  unknown of its own.
- **Built:** 142 lines of code in `lib/refine-prove.shen`, and `smt.check-within`, a check with a budget of its own. `smt` stays linear, and proves what it is given as before. A product is multiplied out into
  products of names, each an unknown that is the same however it is written. A square is from 0.
- **Facts are added as a model breaks them.** `smt` is asked without any. If it finds a model in which a product is not as its factors' order makes it, those facts that the model breaks are added and it is asked again,
  up to 12 times. They are implications, such as that `F*R + R <= G*R` where F is below G and R from 0, for G another product's factor, 0, or a number that F is compared with, in both
  directions and for R from 0 and to 0. If none is broken and the model still does not multiply, what a product is where a factor has the model's value. So a function that has no products, or whose proof needs
  nothing of them, costs what it did, and the example in an error is one: where the model in the end is not, the error says that little is known.
- **Cases that cannot be are dropped first.** Each guard is asked about by itself, with a budget of 300 sums, and what is left is mostly one case, which the search need not try. Those of one case are added before the others, of which two at a time.
  With every case kept, eight products from 0 and a fourth dimension ran out of budget. If none can be, that ends the rounds, as the outside review said: 129 over the test file, against 150. `smt.check-within` took any budget, one below 0 as without end. After 200 cases in one answer, each is kept, as
  each is asked with all that is known: ten comparisons of products where a condition does not follow took 9.2 s, and thirty
  over a minute, which the fourth review found; ten take 0.3 s now, and sixty 0.8.
- **Rejected: all the facts from the start.** A three-dimensional index has 51 formulas then, and runs out of budget at once. **Equal arguments for products:** a pure function gives the same for the same, and each two products had a clause for
  it, which the order of their factors says already: 16 hard functions took 6.9 s with them and 1.4 without, most of which is starting. **Every fact at once:** 11.5 s against 2.2 for nine with products of many names.
- **What it proves:** an index by row and column in 2 rounds, by three dimensions in 3, and by four in 5; a stride, four bytes a pixel, a loop over rows; a grid that knows its size; pages, how many there are, and the column of an index, by a quotient and a
  remainder by a variable, whose facts were there already and had a product in them; areas, volumes and squared distances. Each typechecks in under 10 ms but for four dimensions, 40. The example of an area that does not fit is 4096 by 4096.
- **Not proved:** that A² + B² is at least 2AB, and what else takes the sign of a sum of products. An index whose products are of degree 4 has a fact only where its parts are written.
- **Cost:** thirty products in one condition that fails take 1.3 s, and of 600 generated functions with products in quotients and remainders the slowest took 1.2.
- **Checked:** each fact against 11 numbers for each of three, and 10,000 conditions made up over three unknowns, 2,584 of them proved, each so for every value from -4 to 4. As this was first built, 2,042 generated functions with products, called 602,397 times, and nothing broken, and
  49 bugs planted, of which the suite caught 45, the others changing only how long it takes. Where a product would leave the fixnums, the operation raises, and nothing after it runs: the proof is of what is left.
- **Not run:** Linux, Windows and x86-64, where CI runs the suite.

### Property tests and e-graphs (2026-12-04, Apple M3 Max)

- **Built:** `lib/prop.shen`, properties over generated values that shrink by their choices: a generator draws
  bounded integers, which are recorded, and shrinking deletes, zeroes and halves them and runs the generator again, so
  `map`, `bind`, `such-that` and lists shrink with no shrinker of their own. `lib/prop/smt.shen` draws inputs from
  formulas over `smt`. `lib/egraph.shen` holds e-graphs, with bounded equality saturation and extraction, and
  `lib/egraph/smt.shen` checks a rule over linear integer terms with `smt`. All Shen alone.
- **What a review found, fixed the same day.**
  - The shrinker took a choice on which the generator raised for one that showed the failure: with a generator that
    raises for 2 to 40 and the property "below 50", a failure at 44222 came out as the generator's error on no value.
    It shrinks to 50 now.
  - `prop.float` gave fixnums for 19 of 400 values, its edges written `0.0` and `2.0`, which the reader reads as
    integers, and never -0.0. Each edge is made a float now.
  - A value had at most 2048 draws, and a trial past that was dropped as a discard: `(prop.bytes 4000)` gave none
    longer than 1019 bytes in 300 samples, and a property "shorter than 1100" passed. Now 65,536, and past that the
    run raises; the same samples reach 3956.
  - Typed declarations: a result's shrunk value had any type, `prop/smt`'s models were declared as tuples but built
    as pairs, and `egraph`'s `extract`, `simplify`, `ematch` and guarded rules had none. A result is now
    `(prop.result A)`, and models and substitutions are read through `prop.smt-value` and `egraph.binding`. An
    analysis's data stays untyped, as `egraph.t` has no place for its type.
  - `egraph/smt` dropped the `?` of a pattern variable, so `?x` and an atom `x` were one variable, and `[- ?x x] -> 0`
    checked as valid. Pattern variables keep it now, in hypotheses and models too.
  - Neither suite ran in CI, whose matrix lists its suites itself.
- **Checked:** `egraph.simplify`, with 11 sound rules among them distributing and factoring, kept the value of 300
  terms that `prop` generated, at two points each.
- **Left as it is: the root of a union.** `union!` keeps the smaller id and puts the other class's nodes and parents
  in front, so merging a large class into a smaller id is quadratic: a chain of 8000 unions takes 0.051 s that way
  and 0.0016 s the other. Saturation mostly merges a new, small class into an old one, the cheap way.
- **Used in the project's own tests.** `tests/lower_prop.shen` compiles generated typed functions (fixnum and float
  expressions, counting loops, loops that read and write views, `shen-jit.copy-bytes` in sealed loops) and compares
  each with its untyped compilation; `tests/lib_prop.shen` checks `json`, `buffer`, `word` and git's diff against
  oracles; `tests/egraph_prop.shen` checks `simplify` and rule checking against an evaluator.
  - It found that the lowerer's fold of constant sums, differences and products bounded them by an absolute value,
    `(- 0 X)`, which overflows for the smallest fixnum: `(+ -2305843009213693952 0)` failed to compile with "integer
    overflow". The range is now tested without negating; eval-kl cases hold it.
  - Reviewed: `lower_prop` called each function by the symbol a variable held, which raised "not a function" on both
    sides, and took any two errors to agree, so none of its 1,220 comparisons compared a value. It calls through
    `function` now and compares the errors' text, a property fails where fewer than a quarter of its runs return a
    value, and a planted difference, each expression against itself plus 1, must fail and shrink to a leaf. Its NaN
    test, `(not (= X X))`, never held, as `=` is true for a NaN and itself: with real calls, `(fl+ A A)` failed on a
    NaN that both sides returned. Fixed, the ten checks pass, and still do at twenty times the trials. It runs in
    `test-typed`, which `test-core` holds, where the lowerer's changes are tested.
- **Rejected: exploring rewrites with an e-graph in `tools/check-opt.shen`.** `opt.explore` proved each rule an
  equality over unbounded integers, then saturated and extracted. A rewrite of the lowerer's must also raise where the
  code it replaces raises: it accepted `(- (+ x 4) 4)` to `x`, which `opt.rewrite-safe` refutes with fixnums in
  [-m, m-1], m = 1 and x = 0. Nothing called it, so it was removed.
  - Made sound, it would keep little. Rules that raise in exactly the states the terms they replace raise in, agree
    where both return and keep every variable keep each class's terms alike, so no analysis of classes is needed;
    but what passes is commutativity, `x + 0` and `x * 2` to `x + x`, which a person sees at once. Associativity,
    cancellation, `x * 0` to 0 and distribution, the rules that make saturation pay, all change where fixnum code
    raises.
  - What would make it useful: those rules guarded by a proof from `smt` that what they rewrite stays in range under
    the program's invariants, such as `0 <= start <= end < m`, and a cost drawn from the code the JIT makes, not a
    count of nodes. It would propose forms of typed loop arithmetic (offsets, `end - start`, an index times a width)
    that hoist or drop a check, the one kind of question `check-opt` has had, each so far a single rewrite a person
    found and `rewrite-safe` checked. Its cost is a query per match, which associativity and commutativity make by
    the thousand. Worth building when the typed optimiser rewrites loop arithmetic under invariants.

### Regular expressions (2026-12-05, Apple M3 Max)

- **Built:** `lib/regex/`, regular expressions over bytes in Shen alone. RE2-style strings, SRE lists and typed
  constructors compile to one IR, then a Thompson NFA; patterns with no assertion inside become a DFA of at most 512
  states over byte classes, run by typed loops over `shen-jit.bytes` tables, with `bytes.find` or `bytes.span` for
  a required first byte. Assertions, captures and patterns the DFA cannot hold run in a PikeVM. Measured when it was
  written, over 1 MB: a prefiltered `find` of `z[0-9]+` in 0.24 ms, `match?` of `[a-z0-9]+` in 1.39 ms (a loop
  written with `define-native` took 0.77 ms, left out so the library needs no native code) and `(a+)+b` in 2.09 ms.
- **What a review found, fixed the same day.**
  - `(?i)` added the other case to a class after `[^...]` inverted it, so `(?i)[^a]` matched "a" and `(?i)[^a-z]`
    matched every byte. The property tests' backtracking oracle folded the same way and agreed. Each part of a
    class takes both cases before `not` now, in the library and the oracle.
  - `[\D]`, `[\W_]`, `[^\S\n]` and the SRE `[set [not digit] "_"]` raised "invalid range bound not": a set read
    any two-element list as a range. The parser writes `[range Lo Hi]`, and a set's items are classes.
  - An escaped letter with no meaning was the letter: `a\Z` matched "aZ", and `\a`, RE2's bell, matched "a". It is
    an error now, and `\a` is byte 7.
  - `[[:digit:]]+` read as a set of the bytes of `[:digt` followed by `]+`, matching "d]]" and not "12". POSIX
    classes are read now, `[:^name:]` too.
  - A sequence that could never match was dropped with its groups: `(a)[^\x00-\xff]|(b)` gave "b" as group 1 of 2.
    It keeps its groups, and "b" is group 2 of 3, as in RE2 and Python.
  - The PikeVM used the prefilter only until a first thread started, then started one at every byte. `foo\b` over
    "f" and 1 MB of "a" took 41 ms, and 0.16 now. `find-all` over 1 MB of "foo bar baz qux " repeated, three runs
    each, the old library and the new in turn: `bar\B` 49 to 26 ms, `qux\b\d` 46 to 17.5, neither matching; `qux\b`,
    which matches at each candidate, 21 ms both, and `(?m)^foo`, where the assertion ends each attempt and the old
    code already jumped, 1.9 to 2.0 ms both.
- **Checked against Python's `re` over bytes:** random patterns nested up to 8 deep, over inputs up to 30 bytes,
  comparing `find-all` spans and every group of `captures`, some behind a prefix that overflows the DFA so that the
  PikeVM runs them. About 5,600 patterns before the fixes, leaving out the syntax they fix, and 2,600 after them,
  with that syntax, differed nowhere but in loops whose body can match empty, where a backtracking engine and Thompson's construction
  give different spans and groups; the oracle in `tests/regex_prop.shen` leaves those out too. A fourth property
  compares the PikeVM with its prefilter and without, and a planted jump one byte too far fails it and a unit case.
- **Left as it is.**
  - Successive matches can take time quadratic in the input: `find-all` of `(?:a.*z|a)` over 2 KB of "a" took 4 ms
    and over 8 KB 62 ms, as each search reads to the end for a `z`. RE2 and Rust's `regex` do the same; the page
    says so.
  - The parser refuses `(?:^)*` and `(?i:$)?` ("cannot repeat anchor") and `a{` ("expected repeat count"), which
    RE2 accepts, reading a `{` that starts no count as itself. Errors, not wrong matches.
  - `\s` holds `\v`, as POSIX `space` does; RE2's does not. The page says so.

### What modules and typed programs cost outside typed code (2026-11-17, Apple M3 Max, against main)

- **Image and startup.** The image is 1,339,584 bytes against 1,179,472 (+14%), most of it the lowerer, whose
  code is 458 KB against 200. A script of one expression starts in 4.57 ms against 4.43 (40 runs, three sets,
  medians).
- **Loading `buffer`** takes 18.8 ms against 10.8 (15 runs, three sets, medians), 8.4 of them for `numbers`, its
  declarations and datatype, which `buffer` requires for its typed checks; the HTTP stack 99 against 88 (from the
  review). Untyped callers gain nothing from the types: `buffer.u8` loaded `tc-` runs as fast, and its gain over
  main comes from the checks written out in it. Not done: a typed buffer as a module of its own, or a cheaper
  `declare`, more machinery than the 8 ms.
- **Left as small.** A typed definition that calls a function other than on its way out is lowered with
  registers, refused, and lowered again boxed: 150 of them load in 18.0 ms against 16.2 typed `number` (from the
  review), about 12 µs each. `let-ok` when not sealed makes a closure at each step and calls `bind` behind its
  inlining test: a chain of three, 10 million times, 166 ms against 92 for the old inline `io.let-ok`, and 105
  sealed, a few ns a step beside the system calls such chains wait on. Applying the lambda in place there would
  copy it into both the inlined body and the call behind the test, at each step of a chain, so a chain would
  grow exponentially without a limit on size.
- **Libraries keep no KLambda** (2026-11-21, Apple M3 Max, against main before it). The kernel's
  `shen.record-kl` puts every definition's KLambda on its name's `shen.source`, for `ps`, which the port's
  `shen-jit.code` also reads, and nothing else does. For the libraries it was most of what they kept live: loading
  `native` added 300 KB to the 273 KB of the image, `json` 1.5 MB and `http/request` 1.6 MB, all copied at each
  collection. A library found in the installation's `lib/`, the last two of the loader's roots, now records none,
  as the kernel's definitions have none; a program's own modules, and a library found on `SHEN_JIT_PATH`, keep
  theirs, and `tests/buffer.shen`, which reads `buffer`'s code, loads it so. The live heap after loading `native`
  is 303 KB, `json` 903 and `http/request` 913. Median of five alternating runs: `http.read-request` 8.09 and 5.08
  µs a head, its collections 0.231 and 0.074 s; `json.parse` of a 400 KB document 1.63 and 1.57 ms. Built
  `shen-git` is 3.9 MB against 6.1, its live heap 1,222 KB against 3,099, and `log` on this repository takes 24.8
  ms against 27.1, `status` 32.7 against 34.9, `ls-tree -r` 17.8 against 19.0 (seven runs each).
- **Rejected for it: native code assembled ahead, and unloading `native`** (2026-11-21, Apple M3 Max). Before the
  KLambda was found to be the weight, `bytes`' native code was written to a generated file of `shen-jit.install`
  forms, by a tool that captured what `install-code` checked, with a test that the file was current, so that
  `bytes` did not load `native`: the live heap after `bytes` went from 610 KB to 293, `http.read-request` from 7.91
  to 7.34 µs, and a script loading `bytes` started in 12.1 ms against 29.1. With no KLambda kept, `native` costs
  some 30 KB, and only the startup of scripts that are not built would gain, for generated code to keep current.
  Unloading `native` once the modules needing it have loaded would need the runtime to undefine functions, which
  it cannot, the loader to know what each module defined, and Datalog, which assembles at run time, to load it
  again.

## C FFI

Shen calls plain C functions, and C written for Shen takes and returns Shen values and calls back. Built on 2026-11-04 and
2026-11-05. Lines of code: 75 of C for nesting; 460 in `ffi.c`, about 110 elsewhere and 82 of Shen to call C; 333 in `ffi.c`,
about 30 elsewhere and a 140-line header for C written for Shen. Timings are from an Apple M3 Max.

### Who writes the glue (2026-11-04)

- **Both, kept apart.** `define-foreign` declares a plain C function with its conversions, as in Chez, with no C compiler.
  `define-foreign-procedure` declares C written against `shen.h`, as in OCaml, the only form that reaches Shen's values.
  One form joined by a raw `shen` type (Chez's `scheme-object`) was the most to specify.
- **Rejected: parsing C declarations (LuaJIT).** A C parser in Shen, and layouts per platform are still needed.

### The call

- **Chosen, 2026-11-04: one shared SLJIT stub, one C helper, casts.** A foreign function is a procedure type, taking
  the dead `T_PRIM`'s slot, entered through a stub like the arity and compile stubs. It calls `h_foreign`, which
  converts the arguments and calls through a cast that fills every argument register: 6 integers and 8 doubles. No
  code per signature, no new instruction, no dependency. POSIX needs 2 casts, by result type. Win64 fills registers
  by position, so it needs 32: 16 masks of which of the first four arguments are doubles, by 2 result types.
- **Rejected:**
  - An SLJIT stub per signature: `sljit_emit_icall` stops at 4 arguments, and `sqlite3_prepare_v2` takes 5, `mmap` 6.
  - libffi: a dependency to vendor and link statically, and expected to be slower per call. Not measured.
  - Assembly trampolines per platform: three calling conventions to maintain.
  - Only functions shaped `shen_value f(shen_value...)`, as in OCaml: `cos` would need a C wrapper.
  - Building on `prim` instructions: `vm->args` has five slots, so it would stop at four arguments.
- **Casting is not standard C.** GCC turns a call through an incompatible cast into a trap when it can see the
  target, which pointers from `dlsym` and `GetProcAddress` do not show it.
- **Tried before building, 2026-11-04.** 19 checks up to 6 integers and 8 doubles interleaved, plus `cos`, `pow`,
  `strlen`, `htons` and `socket`, on macOS arm64. An earlier form on Linux x86-64 and arm64. The mask table on
  Windows 10 with `ucrtbase` and `ws2_32`. All passed.
- **Variadics need their own casts.** Through the ordinary cast a variadic function returned garbage on Apple arm64.
  `(varargs N)`, integers only, exists for `fcntl`. Doubles and `printf` stay out.
- **No fast paths, by measurement.** A C helper behind `publish` costs about 2 ns a call (2026-11-04), so a foreign call's
  cost is its conversions and the C function: roughly 7 ns with nothing to convert, 10 ns for two integers and an integer
  or a double and a new double, 13 ns with a 16-byte string, at a load of about 3 (2026-11-05). A Shen call costs under 1 ns.

### Types (2026-11-04)

- **Named by width,** with no `int` or `long`. `long` is 32 bits on Windows, and a C `int` result leaves the upper half
  of the register undefined, so it must be declared `int32`. A `bool` result tests the low byte, all C defines.
- **An `int64` result past 62 bits raises.** A real would lose low bits silently, which is worse for handles.
- **NULL is `[]` both ways.** A pointer object with address 0 keeps `pointer?` true, but needs a `null?` of its own.
- **Strings are copied for the call.** A Shen string whose length is a multiple of 8 has no NUL terminator.
- **`T_POINTER` holds a kind and an address.** Rejected: a pointer as a fixnum, unchecked and saved silently in images.

### How C sees values

- **Raw `shen_value`, as in OCaml and Chez,** 2026-11-04. Rejected: JNI's handles (an indirection per access and a
  table), Lua's stack (index juggling in every function), Erlang's environments (Shen has mutable vectors).
- **A function table, tested against exports, 2026-11-04.** Exported symbols work on only one release configuration: static
  glibc gives `undefined symbol` with or without `-rdynamic`, and a stripped macOS executable exports nothing. Rejected:
  extensions linked statically (OCaml's `-custom`), a toolchain and a build per extension.
- **Written for a later collector,** perhaps like OCaml's. The header promises neither that objects move nor that they stay,
  stores go only through `shen_vector_set` and `shen_root_set`, where a barrier would go, and it names no layout beyond the
  fixnum encoding and a few constants. Its one assumption: the heap does not move while a thread holds the lock and makes no API call.
- **Reads never allocate or raise,** 2026-11-04. Raising allocates, so a read that raised could collect and invalidate
  every value in scope. A read of the wrong type gives `SHEN_NONE` or NULL.
- **Misuse ends the process by `_Exit(70)`,** 2026-11-05: `abort` means a crash report on macOS and perhaps a dialog on Windows.
- **Not stable until 1.0,** 2026-11-05. `SHEN_API_VERSION` says when `shen.h` has changed; from 1.0 the table only grows.
- **`shen_memory`,** 2026-12-03: what the byte primitives read, a buffer, a string or a pointer given a length, for C
  to read, so that Git's adapter inflates a mapped pack where it lies. `shen_bytes_data` gives only a buffer, which C may
  write, and `shen_pointer` no length to check against. Appended to the table, so `SHEN_API_VERSION` is 2. Git's
  adapter checks it at each entry, as curl's does at open: built against 2 and loaded by a runtime of 1, it called
  past the table's end, and the process died of SIGBUS; now that raises `git: incompatible Shen C API`.

### Errors (2026-11-04)

- **By value: `SHEN_ERROR` and `shen_raise`,** as every helper works already. Rejected: `longjmp` (skips C cleanup, hard for
  C++ and Rust) and JNI's pending exception (the same checks, and a call made while one is pending must be defined).
- **A boundary handler, in place of a floor in `h_unwind`.** `shen_call` pushes a handler with no address; `h_unwind` pops
  it and returns NULL unchanged, so an error never jumps across C frames. `jit_call` itself stays without it, as a
  top-level call with no handlers must still count as uncaught.
- **A native stack bound per thread, in place of a depth count.** Nesting without end raises `stack overflow`.

### Roots

- **Locals: `shen_root` over the existing root stack, as `CAMLlocal`.** A procedure's arguments arrive rooted, and
  returning resets the count, so an early `return` is safe. Rejected: Chez's rule alone (nothing checks it) and API
  calls taking rooted references (more verbose).
- **So a rule covers evaluation order:** never nest two allocating calls. `shen_cons(vm, shen_cons(vm, a, b), c)` may
  read `c` before the inner call moves it. The runtime had this bug on 2026-11-04.
- **Long-lived: allocator-owned slots with create, get, set and delete, as in `ocaml-boxroot`,** 2026-11-04. One pointer
  that fits `void *`, in constant time. Rejected: registering a C variable's address (removal searches), generational
  global roots (no gain with this collector, and `shen_root_set` keeps them open), integer references (a lookup per
  access), pinning (a copying collector cannot pin small objects).
- **A root is three words: its table, its value and a link,** 2026-11-05, where a `RootArray` slot was planned.
  `shen_root_delete` takes no `vm`, so its wrapper needs the table from the root. The link cannot share the value's slot,
  as a thread deleting a root may run during another thread's collection, which writes the slot.
- **Why deleting needs no lock.** Delete pushes the root on one process-wide lock-free list by compare-and-swap, through
  its link, and touches nothing else. Whoever holds the lock swaps out the whole list at the next `shen_root_new` or
  collection. Until then the value is scanned as usual and just lives a little longer. So a root can go with no `vm` at
  hand, while the lock is released, from a thread of C's own, and later from a finalizer or a Rust `Drop`.

### Threads and callbacks

- **A foreign call holds the lock by default** (2026-11-04), so buffers stay put; `blocking` and `shen_release`/`shen_acquire`
  give it up. `blocking` copies `bytes` arguments out and back, as another thread's collection may move the buffer. Without
  the copies the test fails under stress on macOS arm64.
- **Callbacks: C trampolines with the closure in a root reached through `userdata`.** Rejected for now: a fixed pool of
  stubs, which LuaJIT limits to 500 to 1000. Generated stubs are under "Not tried yet".

### Images and static builds

- **Resolve lazily by name, at the first call,** 2026-11-04. A saved program finds its functions again, a pointer loads
  dead and raises when passed to C, and `save-executable` refuses nothing new. Rejected: refusing to save.
- **Static glibc `dlopen` works, but loads a second libc** (tried in Docker, 2026-11-04). So nothing `malloc`'d by one
  side is freed by the other, and no `FILE *` crosses, on Linux as on Windows.
- **Linux releases are dynamic on an old glibc; static ones stay beside them without the FFI** while they pay for their
  two archives, 2026-11-05. A call there raises `foreign: this static build cannot load libraries`.

### Streamed libcurl downloads (2026-11-08, Apple M3 Max, macOS arm64)

- Added `curl.request-to`, `curl.get-to` and `curl.request-with-sink` over our own I/O endpoints.
  The first two borrow a sink; the third opens one from the final response head and closes it on
  success or failure. Short writes retry before the next delivery, and a later error or exception
  keeps their exact cumulative progress. Close failures remain secondary to a transfer/write error.
  Streamed responses retain fields/trailers and a written count, with no collected body.
- Used synchronous same-thread callbacks, supported by the existing C API: acquire the VM lock,
  create a bounded owned chunk, write it completely, unroot callback values, and release before
  libcurl continues. This needs no multi loop, pause queue or worker. The request remains busy
  across reentrant Shen calls, preventing request/close on the active client. A raw callback error
  keeps the lock until returning to Shen so its pending exception survives native cleanup. The
  result builder now unroots its local before returning, since callbacks allocate again afterward.
- Payload storage no longer scales with response length: there is no native response-body buffer
  in this path. Delivery defaults to 16 KiB, independently of the total body quota. Stream quotas
  may exceed the buffered API's 256 MiB cap. Network timeouts cannot interrupt arbitrary sink code;
  blocking endpoints need their own write deadlines. The adapter ABI is now 2 and must be rebuilt.
- Independent loopback fixtures passed 8 and 64 MiB streams with 4 KiB delivery chunks, a 4 MiB
  initial semispace and a 16 MiB heap cap. Both retained 1761 KiB after collection. In four fresh
  processes alternating 8/64/8/64 MiB, sampled peak RSS was 30.17/32.02/31.88/30.70 MiB, using `ps`
  with 20 ms sleeps between samples. These include loading/compiling the libraries and allocator retention; they
  are memory observations, not throughput measurements or a universal process-memory cap.
- With the first sink write blocked for 200 ms and the server's send buffer set to 8 KiB, the
  64 MiB source produced about 192–320 KiB before backpressure stopped it. The remainder completed
  after release. The queued network prefix is outside the application chunk bound. Tests also
  create the first Shen worker from a sink, collect during callbacks, catch a raw callback exception,
  reject reentrant request/close, retain partial timeout/write progress, and check verified TLS.
- `tools/curl-fetch.shen` now streams up to 1 GiB in 16 KiB chunks. Its opener requires 2xx before
  touching the destination; failures after writing starts can leave a partial file and report the
  accepted count. A 20 MiB file passes under the 16 MiB heap cap; rejected statuses preserve the
  existing file and truncated responses leave the expected partial bytes. The reference examples
  execute against the fixture. All 191 libcurl checks, the fast tier and ASan/UBSan pass on macOS,
  with both adapter and runtime instrumented. Linux/Windows evidence remains for CI.

### Bounded libcurl client (2026-11-08, Apple M3 Max, macOS arm64)

- Added optional `lib/curl.shen` and a small adapter, `lib/curl.c`, over the public C API.
  libcurl's write/header callbacks collect bounded native buffers while the VM lock is released;
  the adapter copies request inputs before release and creates rooted managed results after
  reacquisition. A plain FFI call to the default FILE writer would not give portable buffered
  results: Windows libcurl DLLs require a write callback with application-provided WRITEDATA.
- Reusable easy handles retain connections while every request resets its options and pointers.
  The independent Python fixture observed the same peer port across requests, then checked that
  POST data, custom fields and CA-file policy did not leak into subsequent requests. Final headers
  exclude interim/redirect blocks, trailers remain separate, and header budgets span all blocks.
  Binary uploads use explicit lengths; response bytes stay owned across request, close and images.
- A busy guard rejects overlapping request/close without invalidating an active transfer. Close
  invalidates the shared pointer while holding the VM lock, before native cleanup releases it.
  A fixture-controlled blocked response exercises this without depending on a timing race. A
  separate worker collects during a blocked binary POST, with collection on every allocation
  during result conversion. Saved clients are stale; saved responses remain usable.
- System libcurl 8.7.1 passed 109 checks, including pure validation, independent HTTP and HTTPS,
  certificate rejection and explicit trust, hostname checks, forbidden HTTPS downgrade, timeout,
  partial-body progress, collection limits, typing, executed reference examples, concurrent use,
  images/GC and the downloader. The downloader uses the independent file I/O library and does not
  touch an existing destination for transport errors or a non-2xx status. It buffers at most 16 MiB.
- The fast tier and `make test-san` pass. Both the adapter and runtime were instrumented for the
  native fixtures with AddressSanitizer and UBSan. This is macOS evidence; CI now builds and tests
  the adapter on dynamic Linux and Windows too, and explicitly skips it on static builds. The
  source/build script are shipped; a freshly extracted binary archive built the adapter and passed
  its native fixture/downloader checks. There is no automatic compilation when loading Shen code.
  `docs/curl.md` is its own rendered reference page. No throughput or retained-memory comparison
  was made. Streaming sinks, multi transfers and cancellation remain separate work.

### Bignums over GMP (2026-11-23, Apple M3 Max, GMP 6.3, at a load of 3 to 10)

- **Built:** `lib/bignum.shen`, in Shen alone over the FFI, named for what it gives and not for GMP. A bignum is a
  fixnum where it fits one, and otherwise a struct of its signed number of limbs and their bytes, with no limb to
  spare, so that `=`, `hash`, images, messages and the collector need nothing. Sums, products, comparisons and
  divisions by a fixnum call GMP's `mpn` functions on the byte buffers. The rest copy operands into `mpz_t` registers
  outside the heap, one set for each isolate, and results out of them. The struct's layout is relied on, as every
  program compiled against `gmp.h` does: reading its size and limb pointer takes no call.
- **The first version used the registers throughout,** and `mpn` functions were rejected as more code: signs, carries
  and trimming are Shen's with them, and the registers stay for what they lack, as `mpn_tdiv_qr` takes seven arguments
  and the FFI six, and there is no modular power. That was wrong: 123 lines more, and half or more of a small
  operation was copying. Best of three runs, as sealed executables:

  | Operation | Registers | Limbs in place |
  | --- | ---: | ---: |
  | `bignum.+` on fixnums (the kernel's `+`, 0.8) | 2.0 ns | 2.0 ns |
  | `bignum.+`, 160 bits | 75 ns | 36 ns |
  | `bignum.*`, 160 bits | 88 ns | 44 ns |
  | `bignum.<`, 160 bits | 52 ns | 19 ns |
  | `bignum.+`, 160 bits and 5 | 73 ns | 28 ns |
  | `bignum.*`, 160 bits by 10 | 80 ns | 30 ns |
  | `bignum.quotient`, 160 bits by 10 | 85 ns | 38 ns |
  | `bignum.remainder`, 160 bits by 10 | 92 ns | 27 ns |
  | `bignum.quotient` of two of 160 bits | 62 ns | 62 ns |
  | `bignum.*` of fixnums that overflows | 76 ns | 66 ns |
  | `bignum.+`, 30,000 bits | 385 ns | 232 ns |
  | `bignum.*`, 30,000 bits | 19.5 µs | 19.8 µs |
  | The 100,000th Fibonacci number, by sums | 42 ms | 26 ms |
  | 5000! | 1.4 ms | 1.3 ms |

  A new buffer and the call to `mpn_add` take 25 ns of the 36. Python took 33 ns for a sum and 77 for a product of 160
  bits, 0.91 µs and 408 µs at 30,000, 102 ms for the Fibonacci number and 5.8 ms for 5000!.
- **Rejected: an adapter in C,** with `include/shen.h`. An `mpn_add_n` into a new buffer took 22 ns in one, and an
  `mpz_add` with its result in a buffer 49. It needs a compiler and GMP's headers, and a closed program needs `--keep`
  for each procedure, where C functions need nothing.
- **Rejected: values that are pointers to GMP's integers,** released by `lib/handle.shen`. They would be dead in a saved
  image, could not go to an isolate, would not be `=` by value, and their limbs would bring no collection.
- **GMP ends the process** for a division by zero, a root of a negative integer or a conversion of an infinity, and when
  it runs out of memory. The first are checked before each call, and a result is limited to 2^31 bits, estimated first.
- **Checked** against Python's integers, 6,010 cases in `make test-bignum` and 80,100 more over ten seeds, 4,010 with a
  collection every 1000 words and as many with every primitive in C; the 109 checks also with a collection at every
  allocation, and with the standard library, whose `negative?` had stopped the module loading.
- **Left out:** rationals and GMP's floats, in-place operations, random integers, and a call that can be interrupted.
  Division of one large integer by another still copies, at 62 ns for 160 bits.

### SQLite and sockets (2026-11-05)

First libraries, to test whether declarations cover real use: 128 and 206 lines of Shen with no C.

- **`shen-jit.pointer-kill` was the one addition.** Closing a database twice would have crashed in C.
- **Sockets are always non-blocking,** in place of a blocking `recv`. The wait is in `poll`, in 100 ms slices with the lock
  given up, so no buffer is copied and Ctrl-C ends it: within 100 ms on macOS and Linux, 92 ms through a Windows console.
- **`bytes` passes a buffer's start, so `socket.send` copies through a 64 KB chunk.** 100 MB on loopback ran at about
  3 GB/s, so the copy is not the limit. An offset type waits for a profile.
- **A SQLite connection belongs to one thread.** Apple's build is in multi-thread mode and `sqlite.step` gives up the lock.
- **2026-11-10, five found by a review of the libraries over C,** each with a check that failed before. SQLite's
  `transaction` ran COMMIT outside its handler, so a deferred foreign key left the transaction open, and rolled back
  unconditionally, so after `INSERT OR ROLLBACK` "cannot rollback - no transaction is active" took the place of the
  constraint's error: COMMIT is inside now, and a rollback only while `sqlite3_get_autocommit` says one is open.
  TEXT came back through a NUL-terminated string, cut at a NUL: it is read with its length now, as a blob is, and
  bound with it. `socket.readable?` passed its wait to `poll`, where -1 waits for ever, and a real one reached its
  `int32`. curl parsed the response fields inside the handler that wraps the whole transfer, so a malformed one
  reported progress 0; it keeps the accepted count now.
- **2026-11-10, a cleanup helper, kept.** Thirteen places in `lib/` cleaned up by hand: `trap-error`, the cleanup,
  `(simple-error (error-to-string E))`, and often the cleanup again after success, which is where the rollback above
  replaced its error. The libraries that return errors as values already had scopes, `io.with-endpoint` and
  `curl.with-client`, with `io.finish` keeping the first error; the SQLite example had written its own. So the port
  has `shen-jit.finally` and `shen-jit.on-error`, about 10 lines, typed: the body's error is raised after the
  cleanup, with a cleanup's own error added to its message, as dropping it hides a leak and raising it hides the
  cause. In the port, as user code needs it as much as the libraries, which load no common library. The pure
  resource sites use it: a statement and a transaction in SQLite, `mmap.map`, the socket, file and temporary-file
  openers, and `io-socket`'s; `sqlite.with-database` is built on it, and the example's `with-db` is gone. Left:
  `io`'s busy flag, on every endpoint call, whose closure the helper would add to a hot path, and the readers that
  record different state on each path (frames, HTTP heads and bodies, `io.flush`). Of this review's bugs it would
  have prevented the rollback one; most were checks made after acquiring, or progress counts.

### Bugs found while building it

- **2026-11-04, a leaf's frame not reserved.** Leaves skip the stack check, so a nested call near the end of the stack
  wrote past its block: one bus error in about 6,000 runs. Guard Malloc then named the writer at most alignments.
- **2026-11-04, C roots shared by threads.** The new test crashed in 3 runs of 3 under stress, and passes 3 of 3 per thread.
- **2026-11-05, Apple clang merged a `switch` over three variadic casts** into one call with the last's type:
  `var_one(3, 1, 2, 3)` read 3, 0, 0. Each is now a function of its own, not inlined.
- **2026-11-05, a string result pointing into a byte argument** (`fgets`) could move while the string was made.
- **2026-11-05, stale values show only sometimes:** after an even number of collections an old pointer is back inside the heap.
- **2026-11-05, release archives left out `lib/` and `include/`,** so a binary could not have loaded `lib/ffi.shen`.
- **Whether the tests can fail, 2026-11-05.** Not resetting roots on return, not scanning `shen_root_new`'s roots and not
  rooting arguments each end the run under stress.
- **2026-11-10, three found by a review of `ffi.c`,** each with a test that failed before:
  - `shen_intern`, `shen_make_pointer`, `shen_raise` and `shen_raise_value` read their text after allocating, so text
    in a byte buffer in the heap read stale; under stress, the poison. They copy it first, as `shen_make_string` did.
  - `vm->exception` was not a thread's own, so C that raised and then gave up the lock could return another thread's
    error, or `[]`, which made the handler's `error-to-string` raise. A thread keeps it now, as it keeps its roots.
  - A `blocking` call gave each `bytes` argument its own copy, so one buffer given twice lost what C wrote through the
    first, and only once a thread had started. A buffer given twice is one copy now.
- **2026-11-10, two in `lib/mmap.shen`, found by a review of the libraries over bytes:** `mmap.create` checked its size
  with `integer?`, which holds for `1.0` too, so `creat` emptied the file before the call refused the real and left
  the descriptor open; it wants a fixnum first now. `mmap.close` ignored what `munmap` or `UnmapViewOfFile` gave, so
  a failed unmap killed the pointer and returned `true` with the mapping still there; it raises now, and the pointer
  stays.
- **2026-11-10, found by a review of the JIT:** `jit_call_nested` checked the C stack before pushing its boundary, so
  "stack overflow" was raised to the guest's handler: under one that ignores its error, quietly, with no exception for
  C to read, and C's `shen_exception` gave `SHEN_NONE`, which ends the process. The boundary goes first now.

### Not tried yet

| Left out | Estimated lines of C | What would bring it back |
| --- | ---: | --- |
| Callback stubs from SLJIT, like `foreign-callable` | 120 to 150 | A wanted library without `userdata`, such as `qsort` or some GUI toolkits |
| Finalizers on pointers, over a weak list | 40 | Leaks in a real program, or Rust's `Drop` |
| Structs by value, `float`, variadics with doubles | 100 each | raylib, for instance; a C wrapper costs ten lines meanwhile |
| `peek`/`poke` beyond `pointer->bytes` | 30 | A library that needs writing through pointers |
| Inlined or `noalloc` calls | 150 | A profile with the 2 ns helper call on top |
| Embedding, a `shen_startup` | 100 | Someone asking for it |
| C threads calling in, like `caml_c_thread_register` | 80 | A library calling back from its own threads |
| Interrupt polling from C | 15 | A long C loop that matters |
| Rust bindings: a crate on the table, as in `ocaml-interop` | - | Wanted eventually; reads and root deletion were kept ready for it |
| Shen streams over sockets, buffered line reading | - | Real use; `T_STREAM` holds a `FILE *`, and Winsock has no `fdopen` |

Not run as of 2026-11-05: static musl, upstream clang's function sanitizer on the casts (Apple clang 17 does not check),
the old-glibc container on GitHub's runners, and sockets beyond loopback.

## Datalog

### The first version (2026-11-07, Apple M3 Max, against SWI-Prolog 10.0.2)

`lib/datalog.shen`, about 900 lines of code with its plain evaluator, needing no other library. Chosen as the first application library because it depends on nothing else and has
independent oracles.

- **Shen forms, no textual syntax.** Variables are already Shen's, and a program stays data. Soufflé's notation would have
  needed a parser for no gain yet.
- **Generated KL only, no plan interpreter.** Two execution paths would be more code, and compiling is cheap: for the program behind the kernel call
  graph, 20 functions, 0.008 ms to check and plan and 0.11 ms to generate and install, each over 500 rounds, and its first run takes 0.36 ms more than the next, which is the JIT.
  So a one-shot query pays nothing to speak of, and no interpreter was built to compare.
- **Functions, not closures, for loops.** Each atom's loop is a named function, a self tail call taking what it passes on as parameters. They are named per
  program and layout, so they are bounded and show in a backtrace. Closures were not measured.
- **Packed tuples, kept.** Against vectors, in ms, packed then vector: closure over 3000 random edges (1,388,324 tuples) 287 to 348, 386 to 642;
  dense closure 14, 21.5; nonlinear closure 785, 1465; same generation 26, 40; a skewed join (2,222,705 tuples) 329, 560; the call graph 18, 24. A vector must
  stay for wide relations, so both exist; the cost is a form for each of tuples, columns and keys. Rounding the bits to 12, 20 or 30 lets shifts and masks be immediates
  and bounds the layouts a program meets to four.
- **Retained tuples did not call for a byte-buffer engine.** 177 MB resident at 1,388,324 tuples, with one index. Not needed for anything measured.
- **Not tried:** telling new from old tuples in the atoms around the one read as new. Nonlinear closure makes 41,142,395 derivations for 88,803 tuples, which is where it would help,
  and is the slowest row even so.
- **The bug tests found:** a relation could appear several times in its component, and merging it again wiped its new tuples, losing results. All layouts agreed and the fixtures
  by hand passed; only generated programs against the reference showed it, in about 3% of them.
- **Does it notice?** 13 planted bugs, one at a time, each failed `make test-datalog`, from a missing second round to a dropped filter. It takes 0.23 s, and 62 s under `SHEN_JIT_GC_STRESS=1000`, which passes.
- **Against an engine sharing nothing:** SWI-Prolog's tabling agrees on 300 generated programs (3,787 tuples), and on the larger workloads. Soufflé was not available.
- **Its speed, as a reference.** Evaluation alone, with the same programs and facts, in ms, ours then SWI-Prolog's: skewed join (2,230,489 tuples) 357, 517; mutual recursion (3,032) 0.8, 1.8; sparse closure (1,391,323) 280, 1,002;
  dense closure (90,292) 16, 84; nonlinear closure (90,292) 806, 7,695; same generation (52,332) 28, 262; triangles (1,506) 0.4, 13.6; the call graph (132,214) 20, 701. Ours is `datalog.run` and reading every tuple back, best of 3, by wall clock, with interning the facts included.
  Theirs is every table and every answer enumerated with printing removed, the middle of 3 fresh processes, by CPU time, leaving out 14 to 44 ms of startup and loading. Not like for like: tabling is a general mechanism working top-down inside a full Prolog, the rules ran as written
  there while ours reorders joins, and hand-ordered Prolog was not tried. The call graph's gap may come from one table for each bound first argument, which was not measured. The rows closest together spend their time hashing and allocating tuples.
- **The call graph:** 731 functions and 4,730 calls from the kernel's KL give 125,617 pairs reached in 48 rounds, in 18 ms.

### Choosing join order while running (2026-11-07, Apple M3 Max, against the fixed plans before)

The idea is Carac's (Adaptive Recursive Query Optimization, ICDE 2024): sizes change round by round in a recursive query, so no fixed order stays right, and regenerating code during a run costs little here, at 0.11 ms a program. It needs rules with many atoms, as a transitive closure has nothing to reorder. Tried on Andersen's points-to analysis over generated statements, with the rules' atoms in two orders.

| ms, order a / order b | Small: 75,267 `vpt` | Large: 177,585 `vpt`, 681,172 `hpt` |
| --- | --- | --- |
| Fixed, most columns known next | 853 / 334 | 12,448 / 1,438 |
| Sizes, planned once at the start | 849 / 1,070 | 12,278 / 14,776 |
| Sizes, planned again when one doubles | 281 / 340 | 1,218 / 1,606 |

- **Kept.** Re-planning takes a written order that costs 2.6 to 8.7 times as much down to about what the better one costs: on the large row 15% faster than the better fixed order on one row and 12% slower on the other. Planning once from the sizes at the start does not help, since most tuples do not exist yet: it is what happens as the relations grow that matters.
- **The written orders were a surprise:** the one first written as the good order, by hand, was the bad one, 2.6 and 8.7 times worse. That is the case for not asking.
- **Nothing lost elsewhere.** Closures, same generation, the call graph and the skewed join are within about 5% of before. Mutual recursion makes 15 plans, one each round, in under a millisecond.
- **Rejected:** counting an index not yet built as dearer, which favours indexes already there, took the large row from 136 ms to 275 and 1,460 ms at factors 2 and 4 on an earlier form of this workload. Re-planning only on a factor of 4 or 8 instead of 2 did no better, from 135 to 158 and 179 ms.
- **What is left:** indexes stay once started, so a plan change can leave one maintained and unused. The tuple counts show what storage work remains: 13,391,521 derivations for 177,585 `vpt` tuples.
- **Checked** against a separate evaluator in Python, written from the analysis's definition, on the large row in both orders, and against the reference on 300 generated programs under both kinds of plan. SWI-Prolog's tabling ran out of its default table space on this analysis after 75 s, in order b; a larger space was not tried.

### Flat storage (2026-11-07, Apple M3 Max, against the dictionaries and lists before)

A profile of the first version put 60 to 64% of the time in `sj_dict_put`, 13 to 17% in the insert path around it, 10 to 13% in the collector copying tuples, and 1 to 3% in the generated joins, so that a better code generator could have gained almost nothing. A prototype first: deduplicating in a flat table written as a native kernel cost 10 to 32 ns per derivation, the loop aside, against 17 to 159 ns for the dictionary, with the table sized in advance.

Now a tuple is u32 columns in a byte buffer, new tuples are a range of it, and tables are open addressed with their hash's top half in each entry. Packing tuples into one integer, kept above, is gone with its layouts: every arity is the same code, and a column is read straight from the buffer. Generated kernels need `lib/native.shen`, which adds about 31 ms to a program's load.

| ms | Before | Flat |
| --- | --- | --- |
| Closure, sparse (1,388,324 tuples) | 277 to 333 | 154 to 177 |
| Closure, dense (88,803) | 15.5 | 9.4 |
| Nonlinear closure (88,803) | 820 to 858 | 483 to 491 |
| Same generation (46,678) | 27 | 20.5 |
| Skewed join (2,222,705) | 331 to 566 | 131 to 134 |
| The kernel's call graph (125,617) | 20 | 10 |
| Points-to, small, orders a and b | 281, 340 | 192, 219 |
| Points-to, large, orders a and b | 1,218, 1,606 | 742, 807 |
| Mutual recursion (15), triangles (17) | 0.7, 0.4 | 0.8, 0.4 |

- **The collector has nothing left to do:** 0.3% of CPU on the closure against 7 to 13%. 140 MB resident at 1,388,324 tuples against 177 MB. This reverses the note above that retained tuples did not call for a byte-buffer engine: true if fast enough is the goal.
- **Where the time goes now:** on the closure and the join, the insert kernel 50 to 55% and rehashing 13 to 25%, with allocating and zeroing buffers about 10%. On points-to, insert 50%, find 14%, the generated loops about 20%.
- **Fingerprints hide bugs from small tests.** Values in a run are small and dense, and a multiplicative hash spreads them without collisions, so a kernel that trusted its fingerprint passed everything. It takes 300,000 random tuples, over the kernels directly, and an index on a column of full 32-bit values. Three planted bugs of that kind are what showed this; with those tests, each is caught, as are 8 others planted in growth, chains, merging and starting indexes. A ninth other, a scan reading what its round adds, changes no result, as derivations are monotonic.
- **Not tried:** sorted arrays merged each round, in place of the tables; Free Join; keeping the two columns of a small tuple in the table entry, which would avoid reading the buffer on a repeat; native join loops; growing tables by more than double, which would trade memory for rehashing.
- **Checked** against SWI-Prolog on 300 generated programs and on three larger workloads (51,834 to 132,214 tuples), against the Python evaluator on points-to, and under `SHEN_JIT_GC_STRESS=1000` in 57 s without the kernel test, whose allocation is too much there.

### Kernels with structured control (2026-11-07, Apple M3 Max, against the same kernels with labels)

Insert, find, index and rehash are written with `while`, `for`, `when`, `unless`, `exit` and `and`, from `lib/native.shen`, in place of labels and jumps: 65 lines where there were 99, and no label left. Five runs each, in alternation: closure 115 to 124 ms against 123 to 131, the skewed join 121 to 126 against 120 to 128, small points-to 160 to 163 against 158 to 164, within noise. Fingerprint bugs planted in the structured kernels are caught as before.

### Native joins (2026-11-07, Apple M3 Max, against the same joins as KL)

The first real use of `lib/native.shen`'s structured control from a generator rather than by hand. Each join order is one kernel: a `for` for a scan, a probe and a `while` along the chain for a lookup, the head's insert inline, and a KL function around it that grows the head relation when the kernel says it is full and calls it again. 206 lines of code, beside the KL generator, which stays for what does not fit.

| ms, two runs each, later runs | KL joins | Native |
| --- | --- | --- |
| Closure, sparse (1,388,324 tuples) | 117 to 122 | 82 to 101 |
| Closure, dense | 9.0 to 9.3 | 5.9 to 6.8 |
| Nonlinear closure | 464 to 467 | 207 to 230 |
| Same generation | 19.2 to 19.7 | 11.8 to 12.6 |
| Skewed join (2,222,705) | 121 to 124 | 88 to 100 |
| The kernel's call graph | 9.7 to 10 | 7.3 to 8.1 |
| Mutual recursion, triangles | 0.7, 0.3 | 0.7 to 1.1, 0.3 |
| Points-to small, orders a / b | 177 / 264 | 115 / 171 |
| Points-to large, orders a / b / c | 780 / 1,027 / 1,032 | 506 to 536 / 717 to 720 / 670 to 728 |
| Chain of four joins, orders a / b | 17.4 / 17.4 | 16.7 to 18.4 / 16.9 to 18.4 |

- **Kept.** 1.2 to 2.2 times as fast where joins do the work, and the same where loading facts does. Nonlinear closure gains most, as it is 41 million derivations of which almost all are repeats, each now a probe without a call.
- **Compiling costs more:** a four-rule program run over three facts, compiling every plan each time, took 0.90 ms against 0.25 with KL joins, 200 runs each. A run that makes 46 to 66 plans, points-to, shows no difference in its first run.
- **A variable costs no register,** being read from its column at each use, and nothing showed a cost in that: a column read is one load from a buffer the kernel holds.
- **Restarting.** A kernel cannot call to grow a relation, so it returns where its outermost scan stood, plus one. A first version resumed an inner scan's position when the plan began with a lookup, and so skipped tuples: 1 generated program in 300 found it. Only a scan at the first level resumes now; anything else starts again from the beginning, which repeats derivations and nothing else.
- **Register limits.** Every name is a register, live for the whole kernel, and 16 word registers is the most: a four-atom chain needed 17 and fell back to KL, until the insert's offset temporary went, recomputed instead. Temporaries used only within one step share names across steps, which the generator must know is safe. With that, no plan in the tests or workloads falls back; a wider one would, correctly, and `datalog.*fallbacks*` counts them.
- **What the structured forms did well:** a step's statements nest inside the previous step's loop, so the generator is a fold over the plan with no label bookkeeping; named loops let a probe or an insert exit itself inside any depth; the expander drops joins that cannot be reached, so the checker's refusal of unreachable code never came up.
- **What they lacked:** reuse of registers by liveness, the one limit hit. An empty `and` is true, which let a scan with no checks generate a needless `when` until the generator left it out. Neither called for a change to `lib/native.shen` yet.
- **Checked** against the reference and against the same programs with KL joins on 300 generated programs, against SWI-Prolog on 300, and on a plan that begins with a lookup and grows its head partway through an inner scan. Results on every workload match the KL joins' tuple counts.

### Stratified negation (2026-11-07, Apple M3 Max)

`(not (edge X _))`, with every variable in it bound by a positive atom. A relation cannot depend on the negation of one that depends on it, which the checker refuses, naming the rule; so what is negated is in an earlier component and complete when read.

- **No new machinery for order:** a negated relation is a dependency like any other, so the components already put it first. A negated atom is a condition like a comparison, placed as soon as its variables are bound, and a probe of the relation's table, of an index for some columns, or of its size for none. The probe loop that lookups had became one function that member, chain and negation share.
- **The reference stays apart:** it numbers strata from the rules, by a fixed point of its own, and runs each in turn, where the engine uses its components.
- **Generated programs** sometimes add a negated atom of bound variables, constants and `_`, and drop negations from the last rules until the program is stratified: 59 of 300 keep one, all with two strata or more. They agree with the reference, with KL joins and with SWI-Prolog, which reads it as `\+` since the relation is complete.
- **Planted bugs:** a negation that ignores a match fails 13 checks, and an empty test inverted fails 4. Dropping one key's equality from the probe passes everything, as no fingerprints collide among small interned ids: the blind spot noted for the table kernels, which a test with full 32-bit values would close.
- **Nothing lost:** the workloads, which have no negation, are within noise of before.

### Arithmetic, and integers as themselves (2026-11-07, Apple M3 Max, against the negation commit)

`(+ A B)`, `(- A B)` and `(* A B)` on either side of a comparison, and `(= D (+ D0 W))` binding `D` when nothing else has. A binding is a condition that becomes ready once what it reads is bound, and may make others ready, so the planner looks again until nothing more is; atoms after it can look the variable up. Division was left out, as a kernel would have to check for zero, and nothing asked for it.

- **Integers stopped being interned.** Arithmetic makes values no table holds, and a kernel cannot intern. An integer column now holds its own 32 bits, as Soufflé's does, and only symbols and strings are interned. This removed the table of integers that native comparisons read, and limits integers to 32 bits, signed, which the checker enforces on facts and constants.
- **Overflow raises everywhere alike.** Each operation is checked to be 32 bits, by the reference too, so that a 64-bit intermediate can never wrap unseen. In a kernel each result goes to a word register, the second operand of each in the register after the first's, so a few registers serve any depth; outside 32 bits, it returns a code above any place to start again from, and the KL around it raises. Which of a rule's conditions runs first is the planner's choice, so a rule whose filter would have failed may still raise.
- **Fingerprints, again.** With full 32-bit values, a test of 150,000 random tuples, most keys absent, compares native joins with KL joins on lookups, members and negations. Dropping the key check is now caught in each probe: 11, 14 and 6 wrong tuples. It needs keys of two columns: for one, the fingerprint of a 32-bit value almost determines it, so no collision showed and the check matters little there.
- **Generated programs** sometimes bind `K` to arithmetic on what the body binds, kept between -4 and 4 so that recursion ends, and sometimes compare an expression: of 300, 131 bind and 64 compare. They agree with the reference, KL joins and SWI-Prolog, which reads a binding as `is`.
- **Speed:** facts load faster, with no integers to intern: the four-join chain 12.3 ms against 17, mutual recursion 0.4 against 0.7. Points-to, three alternating pairs on a loaded machine, 546, 544, 579 ms before against 533, 620, 614 after on the large row, which is within the noise there. The other workloads are within noise.
- **The suite** takes 1.5 s with the larger test.

### Aggregates (2026-11-07, Apple M3 Max, against the arithmetic commit)

`(= N (count (edge X _)))`, `(sum W Atom)`, `(min W Atom)` and `(max W Atom)`. The keys are the atom's variables that appear elsewhere in the body, decided by the checker from the rule as written, so that no plan can change what is grouped. Over no tuples, count and sum give 0, and min and max give nothing, so the rule does not hold: Soufflé's choice, and SWI-Prolog's `aggregate_all`.

- **The same shape as negation:** the relation aggregated must be complete, so it is a dependency in an earlier stratum, refused in a cycle. An aggregate is then `=` with a fold for its right side: it binds its variable once its keys are bound, or compares when that is bound already.
- **Native, no fallback:** a kernel folds into a register of its own, over a loop for no keys, a probe of the relation's table for a whole tuple, and an index's probe and chain for some columns; the probe loop is the one lookups and negation share. min and max start just outside 32 bits, where nothing leaves them. A sum is checked once, at the end, as a check of each partial sum would raise or not by the order of the tuples. Six aggregate rules of the tests compile to six kernels.
- **Grouping by free variables was left out:** Soufflé's and SWI-Prolog's `aggregate_all` count every match of the atom, which a relation of sets makes each tuple once; grouping is by what the rest of the body binds.
- **Generated programs** sometimes add an aggregate with keys, constants, `_` and variables of its own, which may repeat; a rule with one is dropped whole when the program would not be stratified. Of 300, 44 keep one, 5 of them comparing. They agree with the reference, KL joins and SWI-Prolog. Planted, a min that keeps the larger fails 5 checks and a chain that skips its update 19.
- **Nothing lost:** the workloads, with no aggregates, are within noise of before.

### An analysis of the kernel's call graph (2026-11-07, Apple M3 Max)

A workload that uses what the last three entries added, on the same 731 functions and 4,730 calls as the call graph: what is dead (negation), what calls nothing and what is called but never defined (negation with `_`), fan-in and fan-out (count), the hubs with 20 callers or more, each function's call depth from a root bounded at 12 (arithmetic), and the shallowest (min). Eleven rules, 27 rounds, 25 plans.

- **Agreed** with the reference on the whole graph, in 1.3 s, with KL joins, and with a version written by hand for SWI-Prolog, on all 4,332 tuples of its nine relations.
- **Its time is loading:** 1.9 ms a run, of which 1.3 ms is interning and storing the facts, which a program with no rules takes alone; the rules take about 0.6 ms. KL joins take 1.9 to 2.0 ms, so native kernels gain little here, where the relations are small. Its first run takes 4.3 ms against 2.9 with KL, which is compiling 25 kernels.
- **So what would help such an analysis** is loading, not joins: interning symbols through a dictionary, one fact at a time. Not tried.
- **Under GC stress,** with negation, arithmetic, aggregates and native joins, `make test-datalog` passes all 3,943 checks under `SHEN_JIT_GC_STRESS=1000` in about six minutes, with the fingerprint test cut to 3,000 tuples. At 150,000 it did not finish in 15 minutes: each collection copies the facts it holds.

### Against Soufflé (2026-11-07, Apple M3 Max, Soufflé 2.5 from Homebrew)

The same rules and facts, written out for Soufflé; every result it finished matches ours. Its compiled programs are built from the C++ it generates with the flags of its own compile script, as that script's include paths fail in Homebrew's bottle. That bottle has no OpenMP, so Soufflé ran on one thread, as we do, and it keeps 64-bit values where we keep 32. Times in ms, best of three: ours is `datalog.run` with facts as a list, and Soufflé's its process less the same with no facts, which is its startup, about 15 ms. Building took it 3.0 to 3.7 s a program.

| ms | Ours | Soufflé compiled | Soufflé interpreted |
| --- | --- | --- | --- |
| Closure, sparse (1,388,324 tuples) | 129 | 429 | 551 |
| Closure, dense | 9.6 | 36 | 49 |
| Nonlinear closure | 501 | 673 | 1,373 |
| Same generation | 21 | 53 | 77 |
| Mutual recursion | 0.8 | 0.2 | 1.1 |
| Triangles | 0.3 | 0.1 | 0.3 |
| Skewed join (2,222,705) | 160 | 104 | 192 |
| The kernel's call graph | 11 | 44 | 57 |
| Points-to small, order a / b / c | 191 / 215 / 189 | 1,394 / over 100 s / 211 | 2,945 / over 100 s / 363 |
| Points-to large, order a / b / c | 704 / 804 / 665 | 16,525 / over 100 s / 860 | 35,200 / over 100 s / 1,403 |

- **Soufflé joins in the order written,** and orders a and b, made up for testing our planner, are bad for it. Order c is how points-to analyses are written. Its profile-guided schedule, statistics taken on the small case and applied to the large one, gave about 1,090 ms from order a and from order c, against 860 for order c as written.
- **So on one thread:** ours is ahead on the closures, same generation, the call graph and points-to, 1.3 times Soufflé's best schedule there, and behind on the skewed join, at 1.5 times its time, and on runs under a millisecond.
- **In parallel,** with Soufflé 2.5 built from its release source with OpenMP from Homebrew's libomp and 32-bit values, as ours. Its parallel code is generated only when `-j` is given then, so programs are generated with `-j auto` and run with each count. Compiled, its startup taken away, ms, on a machine whose load was 3 to 4 from other work:

  | ms | Ours | 1 thread | 4 | 8 | 12 |
  | --- | --- | --- | --- | --- | --- |
  | Closure, sparse | 125 | 389 | 170 | 159 | 157 |
  | Closure, dense | 10.6 | 34.5 | 13.6 | 11.2 | 10.6 |
  | Nonlinear closure | 514 | 585 | 163 | 87 | 62 |
  | Same generation | 21.6 | 47.4 | 15.9 | 11.2 | 9.2 |
  | Skewed join | 132 | 102 | 26.7 | 19.7 | 16.6 |
  | The call graph | 11.9 | 42.9 | 23.4 | 29.9 | 29.2 |
  | Points-to small, order c | 193 | 197 | 63.6 | 45.4 | 40.5 |
  | Points-to large, order a | 691 | 15,238 | 4,045 | 2,126 | 1,491 |
  | Points-to large, order c | 685 | 770 | 257 | 193 | 168 |

  On 12 threads it is 2.3 to 8.3 times our time on nonlinear closure, same generation, the skewed join and points-to as written, about even on the dense closure, and behind us on the sparse closure, the call graph, whose recursion goes deep and narrow, and a badly ordered rule. Its build with 32-bit values is also a little faster on one thread than the bottle's with 64. One thread runs Shen at a time here, so this is the gap that stays.
- **Not measured:** its magic sets.

### Loading facts (2026-11-07, Apple M3 Max, against the commit before)

The call-graph analysis spent 1.3 of its 1.9 ms loading 5,463 facts, and timing the parts showed interning was not most of it. Each fact looked its adder up by a name built from its arity and interned, 482 µs in all; its relation's slot by position in a list, 120 µs; and checked itself apart from encoding, 112 µs. Interning and encoding took about 420 µs.

- **Done:** a dictionary per run gives each relation's record, types and adder, and values are checked as they are encoded, with `datalog.check-fact` called only to say what is wrong. Loading takes 736 µs against 1,310.
- **Measured:** the analysis 1.1 to 1.2 ms against 1.8, and the four-join chain, 60,000 facts, 5.9 to 6.0 ms against 12.3. Points-to is joins, and did not move.
- **Left:** interning, about 40 ns a value through `shen.dict`. A table of its own would take more code than this is worth now.

### Adding facts (2026-11-07, Apple M3 Max, against full runs)

`datalog.add` gives what a run of every fact would, going on from the database it is given, which it changes. Each relation's size before the facts is its mark. A component that reads only relations that grew goes on semi-naively, with one variant of each rule for each atom of such a relation, reading what is past its mark; one that negates or aggregates a relation that changed, or reads one that was evaluated again, is emptied to its facts and evaluated again; the rest stay. The database keeps every fact for this.

| ms, best of five | Full run | Adding 10 | Adding 1 |
| --- | --- | --- | --- |
| Closure, sparse (1,388,324 tuples) | 82 to 84 | 5.0 | 4.0 |
| The kernel's call graph | 7.0 | 1.7 | |
| The kernel analysis | 1.06 | 0.30 | 0.17 |

- **The first add can build an index** the full run never needed: the closure's new edges look `path` up by its second column. A second add of 1 to the same database took 2.4 ms and of 10 1.9 ms, with new paths derived over 33 more rounds.
- **Not done:** removing facts, which would need counting or deleting and rederiving; a new run does it. Recomputing only the part of a component that a change reaches.
- **Checked:** every fixture and generated program also runs with its facts in three parts, a run and two adds, against the reference: 4,943 checks. Planted, a delta of only the last round fails 89, a negated change treated as growth 20, facts not given back to a component evaluated again 102, and growth not passed on 4. A sum that passes 32 bits on the way between adds raises then, as the database it would be does.

### Removing facts (2026-11-07, Apple M3 Max, against full runs)

`datalog.remove` takes facts out of those the database keeps and evaluates again, in order, each component that holds a relation that lost one or reads one evaluated again. Storage never deletes. This was chosen over deleting and rederiving, which would be faster for a small removal from a large recursive relation but needs storage that can delete: tombstones, with a check of each tuple in every native scan and probe even for programs that never remove, or compacting each relation after a removal. Neither is built; compacting would keep the kernels as they are.

| ms, best of five | Full run of what is left | Removing 10 | Removing 1 |
| --- | --- | --- | --- |
| Closure, sparse (1,361,567 tuples left) | 88 | 84 | |
| The kernel's call graph | 6.0 | 6.6 | |
| The kernel analysis | 1.09 | 1.49 | 0.66 |

- **About a full run of what it reaches:** a removal from a relation everything reads costs a run, and up to 1.4 times one on the small analysis, where finding the facts that go, about 250 µs with a dictionary keyed by fact, and loading each component's facts again show. A removal that reaches less costs less.
- **Checked:** every fixture and generated program also removes its middle third and adds it back, against the whole result, and every generated program compares the removal alone with the reference over the facts left: 6,839 checks. Planted, readers not evaluated again fail 10, removed facts given back 609, and no relation counted as losing one 609.

### Against Soufflé again, with native joins (2026-11-07, Apple M3 Max, the same builds of Soufflé 2.5)

The same comparison after native joins and arithmetic, the same builds and settings, so that only our side changed; load 2 to 2.4, and 6 by the end of the parallel run. Every result Soufflé finished matches ours. Ms, best of three.

| ms | Ours | Ours before | Soufflé compiled | Soufflé interpreted |
| --- | --- | --- | --- | --- |
| Closure, sparse (1,388,324 tuples) | 99 | 129 | 429 | 562 |
| Closure, dense | 6.2 | 9.6 | 37.5 | 50 |
| Nonlinear closure | 239 | 501 | 673 | 1,376 |
| Same generation | 11.7 | 21 | 54 | 76 |
| Mutual recursion | 0.5 | 0.8 | 0.2 | 0.3 |
| Triangles | 0.2 | 0.3 | 0.0 | below its startup |
| Skewed join (2,222,705) | 110 | 160 | 103 | 189 |
| The kernel's call graph | 8.3 | 11 | 44 | 56 |
| Points-to small, order a / b / c | 131 / 155 / 136 | 191 / 215 / 189 | 1,398 / over 100 s / 224 | 2,956 / over 100 s / 370 |
| Points-to large, order a / b / c | 475 / 545 / 449 | 704 / 804 / 665 | 16,512 / over 100 s / 946 | 35,618 / over 100 s / 1,487 |

- **On one thread** we are now ahead everywhere but the skewed join, at 1.07 times Soufflé's time where it was 1.5, and the runs under a millisecond. Points-to as analyses write it, order c, is 2.1 times as fast as Soufflé's compiled program.

In parallel, the OpenMP build with 32-bit values:

| ms | Ours | 1 thread | 4 | 8 | 12 |
| --- | --- | --- | --- | --- | --- |
| Closure, sparse | 95 | 403 | 179 | 161 | 156 |
| Closure, dense | 6.3 | 36.5 | 13.1 | 11.2 | 10.3 |
| Nonlinear closure | 243 | 601 | 162 | 86 | 64 |
| Same generation | 11.7 | 48.1 | 15.2 | 11.1 | 9.3 |
| Skewed join | 103 | 100 | 26.7 | 16.5 | 15.6 |
| The call graph | 8.4 | 40.7 | 24.6 | 29.9 | 30.8 |
| Points-to small, order c | 132 | 195 | 65.4 | 45.8 | 40.5 |
| Points-to large, order a | 493 | 15,355 | 4,054 | 2,132 | 1,494 |
| Points-to large, order c | 536 | 792 | 260 | 192 | 165 |

- **On 12 threads** Soufflé is now 1.3 times our time on same generation, 3.3 on points-to as written, 3.8 on nonlinear closure and 6.6 on the skewed join, against 2.3 to 8.3 before. We are ahead on both closures now, the dense one included, on the call graph and on the badly ordered rule. Our points-to large, order c, read 536 ms here and 449 on the one-thread run, as the load rose during this one.
- **What is left is threads:** at one thread each, only the skewed join is behind, and the gap on 12 is what Soufflé's parallel joins give it.

### Old tuples in the other atoms of a rule (2026-11-08, Apple M3 Max, against the commit before)

A rule with several atoms of its own component had a variant for each, reading that atom's new tuples and all tuples of the others, so a combination of tuples that were new together was derived once for each of them. Nonlinear closure, `(path X Z) <-- (path X Y) (path Y Z)`, made 41,142,495 derivations for 88,803 tuples and was the slowest row. Now the variant of the first atom to read a new tuple derives such a combination, and the component's atoms before it read only the old tuples, from before the round's new ones: a scan stops where the new tuples begin, a walk along an index's chain skips them, which is cheap as a chain runs from the newest, and a probe of the table ignores them. About 30 lines of code more.

| ms | Before | After | Derivations before, after |
| --- | --- | --- | --- |
| Nonlinear closure (88,803 tuples) | 221 to 228 | 154 to 157 | 41,142,495, 26,376,080 |
| Points-to small, order a / b | 129 to 131 / 152 to 155 | 107 to 111 / 139 to 145 | `vpt` 5,427,412 / 5,381,929, 3,731,744 / 4,499,143 |
| Points-to large, order a / b / c | 519 to 533 / 634 to 636 / 499 to 521 | 468 to 478 / 600 to 613 / 471 to 475 | `vpt` 15,152,158 / 15,073,805, 11,433,013 / 13,072,769 |

Nonlinear closure is `make bench-datalog`'s later runs; points-to is three runs of each, alternating, at a load of 2.8.

- **Kept.** Nonlinear closure now makes exactly its edges plus, for each node, the paths into it times the paths out of it: each combination once. Against Soufflé's compiled program on one thread, the same build as before: 142 ms against 671, where it was 239 against 673, and points-to large in order c 415 against 916. Points-to gains 5 to 17%, least in order b, which keeps more derivations. Workloads with one recursive atom per rule are as before, as nothing changes for them.
- **The first round halves too:** it reads every tuple as new, so every variant but the first used to make the whole join again; the atoms before now read nothing there.
- **Rejected: estimating an old atom by its old tuples alone,** in the planner. The same derivations on every row and times within the noise, alternating three times, and points-to started one more index.
- **Tests had to count derivations.** Reading too much changes no result, only repeats work: of 7 bugs planted that way, none failed a check, and of 3 that read too little, all did (39 and 11 checks, and a crash). Three programs now check derivation counts, a lookup's chain, a scan and a probe each, with KL joins within one per growth of the exact count and native kernels within what starting again after growing repeats; each of the 7 fails one. Checked against the reference, KL joins, adds and removals on 300 generated programs, and SWI-Prolog's tabling on 300.

### Records and types of several constructors (2026-11-08, Apple M3 Max, against the commit before and Soufflé 2.5)

Soufflé has records and algebraic data types. Here a type is `(type shape [circle point integer] [rect point point] [blank])`, a value a list headed by its constructor, `[rect [pt 1 2] [pt 4 6]]`, and in a rule, brackets are a record, taken apart in a body atom and made in a head or by `=`. About 290 lines of code, of 2,270.

- **Decided: a record is interned, in a table of its type's.** The table is a relation like any other, of u32 columns: the constructor's number and the fields, as many as the widest constructor has, the rest 0. A column of the type holds the record's position there. So tuples stay packed u32 of one stride, an index or a probe needs nothing new, equal records are equal words, and code that uses no records is the same as before. Soufflé interns records too.
- **Rejected before building: records inline,** their fields flattened into the tuple's columns. A fixed width per type allows no recursive type, and a variable width breaks the one stride a relation's kernels assume. **Rejected: Shen values as opaque interned values,** through the dictionary that interns symbols: a kernel cannot intern, so a rule could neither make nor take one apart. **Not tried: taking records apart by a join** with the type's table, keyed by position, which would reuse the planner, but probes an index for each record where a load reads its field.
- **Taking apart reads, making interns.** A body atom reads a field from the record's position, one load, after checking its tag when the type has more than one constructor: a field of another constructor may be an integer, and read as a position it would be outside the table. So a kernel's checks are in column order and short-circuit, and KL takes records apart with a `let` only after the `if` of its tag. A head, `=` or a lookup's key whose variables are all bound makes the record as a head adds a tuple, inline, found or added; with no room it returns to grow, now every table the kernel adds to. A lookup of a record never made adds it, as Soufflé's does: wasted room, never a wrong answer. A negated record cannot hold `_`, as a negation probes by its keys and does not match the rest; that limit kept it small.
- **Speed,** routes as lists along a random graph, 3,000 nodes, 12,000 edges and 100 starts, bounded at 7, giving 536,345 records in `route` and 11,787 tuples of `second`, which takes two apart: 54 to 64 ms, 131 to 138 with KL joins, against 290 to 320 ms for Soufflé's compiled program, its whole process, which agrees on both counts. Every record rule in the tests and that workload compiles to a native kernel.
- **Nothing lost:** the workloads, which have no records, are within noise, three alternating runs. Loading facts, which now dispatches records too, took 4 to 9% longer at first, from passing a failure value back through each column and then from a sixth argument; written as before, with the record clause guarded by `cons?`, it is within about 2%, at 4.11 against 4.04 ms for 60,000 integer facts and 7.44 against 7.31 for symbols, best of four at a load near 3.
- **Tests:** fixtures by hand, and generated programs: every one now has a type of two constructors whose fields are not records, so that its values are finitely many, and of 300, 185 have a column of it, 150 records in rules and 123 records made in heads. They agree with the reference, KL joins, adds and removals, and with SWI-Prolog's tabling, which reads records as compound terms, on all 300. Planted, a missing tag check fails 31 checks natively and 8 in KL, a field read one off 30, a found record's position plus one 16, a wrong tag when loading 36, records read from the tag's column 16, a KL position plus one raises, and tables of made records left ungrown hang. Counting an unpack's bindings as what it uses changes nothing, as KL binds them again.

### Queries by demand (2026-11-08, Apple M3 Max, against whole runs and Soufflé 2.5's magic sets)

`(datalog.query Name Facts (depends a X))` gives what `datalog.ask` would of a run, deriving only what bears on its constants, by magic sets. The program is rewritten for the query's adornment, which columns a constant binds, once, and kept with it; a relation reached positively gets a copy per adornment, guarded by a magic relation of the values asked for, and the magic relations pass bindings along each rule in the order the planner would choose with no sizes. About 130 lines of code.

| ms | Query, first | Query, later | Run and ask |
| --- | --- | --- | --- |
| Closure, sparse: `(path 1774 X)`, 1,174 answers | 1.5 to 3.5 | 0.3 | 115 to 117 |
| Closure, sparse: `(path X 7)`, 1,207 answers | 75 to 82 | 74 to 75 | 116 |
| Call graph: `(reaches X =)`, 626 answers | 1.8 to 2.0 | 0.9 | 11.1 |
| Call graph: `(errors shen.yacc-syntax)` | 3.2 | 1.1 | 8.1 |
| Call graph: `(reaches shen.repl X)`, 511 answers | 8.0 | 6.9 | 10.5 |
| Kernel analysis: `(dead X)`, `(depth F D)` | 1.8 to 2.2 | 0.9 to 1.0 | 1.2 to 1.3 |

- **Kept.** A selective query costs a fraction of a run: 400 times less for one node's paths, 12 times for what reaches `=`. The first query of a pattern rewrites and compiles, 1 to 3 ms. A query loads its facts afresh each time, which bounds the gain on the small analysis, whose run is mostly loading.
- **Where it gains little:** `(path X 7)` demands the paths into every node that reaches 7, which in a graph this connected is most of `path`. That is magic sets, not this code: Soufflé's take 431 ms there, against its 664 without them, and ours 75.
- **Against Soufflé,** the same facts, its compiled programs, startup taken away, best of seven: `(path 1774 X)` 1.3 ms with `--magic-transform=*` against 0.3 here, warm, and 422 ms without the transformation. Its transformation did not apply while the answer fed a count, as the query was first written, so that form showed no gain at all; `--show=transformed-datalog` explained it.
- **Complete relations are whole:** a relation read under a negation or an aggregate keeps its own rules, with all it depends on, and no copy reads it. Copies of it would need demand through the negation, which also risks a cycle through negation in the rewritten program; computing it whole is always stratified and correct, and the analysis rows show it costs little where those relations are small.
- **Not done:** demand for a database that `datalog.add` keeps current. A query is a run of its own (done later, under "A database by demand, and asking by index").
- **Checked:** fixtures with recursion, mutual recursion, negation, aggregates, records and constants in heads, and on each of the 300 generated programs a query of a random relation, with constants, repeated variables and `_`, against the reference. Planted, copies never read fail 20 checks, copies without their relation's facts 133, negated relations not made complete 2, a magic rule passing its head's values in place of its atom's raises, and an adornment reversed is refused by the checker. Leaving out what a complete relation depends on passed until a fixture negated a relation whose own dependency is derived; it fails that one now.

### More functions in rules (2026-11-08, Apple M3 Max, against the commit before)

Integer `/` and `%`, truncating toward zero as C and Soufflé do, `band`, `bor`, `bxor`, `bshl` and `bshr`; on strings `cat`, `strlen`, `substr`, `to-number` and `to-string`; and the `mean` aggregate, truncated. About 150 lines of code.

- **Division and strings stay KL.** A kernel has no word division, and cannot intern a string it makes. Division natively would be a new instruction in the JIT, which on x86-64 must also keep a zero divisor and the most negative number divided by -1 from trapping, and the checker of hand-written code would have to enforce that; for the rare rule that divides it was left out, by Wirth's rule. So a plan that divides, takes a mean, works on strings or shifts by other than a constant from 0 to 31 is generated as KL from the start, and is not counted as a fallback. Bit operations by constants stay native. Over 200,000 tuples: `(* X 3)` 14.9 ms natively and 17.1 as KL, `(band X 1023)` 13.5 natively, `(/ X 3)` 30.6, about 75 ns a division by long division in Shen, as there is no truncating division to call; most of the rest is loading the facts. 20,000 `cat`s take 5.9 ms and `strlen`s 4.5, loading included.
- **No value, not an error.** Division by zero and `to-number` of what is not an integer first raised, as overflow does. The reference evaluates a rule's bindings before its comparisons, and the planner promises no order either, so `(!= B 0)` could not guard `(= Q (/ A B))`: the first fixture raised. Now they give `[]`, never a value, and a binding or comparison that meets it does not hold. Overflow still raises: there the value exists and 32 bits cannot hold it.
- **Shifts are total:** `(bshl A B)` is A times 2 to the B, rounded down, a negative B shifting the other way, so that no count is undefined; overflow raises as for `*`. `substr` keeps what of its range the string has.
- **Not done:** real numbers, as columns are 32 bits.
- **Checked:** fixtures against tables computed in Python, every evaluator agreeing, and generated programs whose arithmetic now draws from all ten integer operations, a divisor sometimes 0, and whose aggregates include `mean`: of 300, 17 to 25 use each operation and 1 a mean. They agree with the reference, KL joins, adds and removals, and with SWI-Prolog, which reads `/` as `//` behind a guard that the divisor is not 0, `%` as `rem` and mean as a sum over a count. Planted, a quotient rounded down fails 12 checks, `band` as `bor` 16, an unsigned `bshr` raises, an undefined assignment bound to 0 26, `substr` from 0 6, and strings left out of the values vector raise. Division by zero as 0 and a mean rounded down passed until two fixtures were added: a remainder with no guard and a mean of negative numbers; they fail 6 and 5 now. The workloads, which use none of this, are within noise.

### Equivalences by union-find (2026-11-08, Apple M3 Max, against the same closure as rules and Soufflé 2.5's eqrel)

`(relation same [symbol symbol] equivalence)` holds the reflexive, symmetric and transitive closure of what it is given. Its record holds a union-find, each value's root and each root's members; merging a round's tuples joins their classes, the smaller into the larger, and adds the pairs that makes, which the next round reads as new. About 55 lines of code.

| ms, random graphs of 3,000 nodes | 1,500 links | 2,500 links | 3,000 links |
| --- | --- | --- | --- |
| Pairs in `same` | 45,401 | 3,922,045 | 5,727,183 |
| The closure alone, union-find | 8.7 | 728 | 1,134 |
| The same as three rules | 73.7, 3,560,604 derivations | not run | not run |
| Soufflé's eqrel, alone | 1.1 | 1.2 | 1.4 |
| With a join reading it twice, union-find | 10.7 | 1,244 | 2,016 |
| The same, Soufflé | 8.2 | 787 | 1,335 |

- **Kept: the pairs are stored.** Kernels, indexes and deltas need nothing new, and deltas are exact, the pairs a join made. Against the closure written as rules it is 8.5 times as fast on small classes, which derive each triple, and classes of thousands, at billions of derivations, finish at all.
- **Not done: storing classes and not pairs,** as Soufflé does (done later, under "Equivalences as classes"). Its closure costs nothing to speak of at any size, where ours spends about 190 ns a pair adding both directions from Shen: 1.1 s for a class of 2,400. Joins that read the pairs pay for them either way, 1.6 times Soufflé's time here. Storing classes would need new code for every kind of step a kernel takes, scans, lookups, probes, negation and folds, natively and in KL, and deltas of their own. A cheaper step, if large classes come up in real use: a kernel that adds a class's pairs from its members in bytes, which might take a third of the time.
- **Demand** computes an equivalence whole, as it does what is negated: a copy of it would not be closed.
- **Checked:** fixtures with facts, rules into an equivalence, congruence closure through one, adds and removals and demand queries, and generated programs that sometimes declare a relation of two columns of one type an equivalence, 31 of 300, against the reference, which adds the three rules, and SWI-Prolog, given the same rules. Planted, pairs added one way fail 283 checks, no reflexive pair 311, only the first new tuple joined 257, demand copying an equivalence 1, and members or roots of the smaller class left behind raise.

### The order of the gaps, and fact files (2026-11-08, Apple M3 Max, against Soufflé 2.5)

- **Reordered:** choice and subsumption, which keep one tuple per key, lattices, which keep the least upper bound per key, and deleting and rederiving all need a tuple to be replaced or deleted, where storage only grows. They come later and together, so that one decision about storage serves all three; fact files, provenance and index sharing do not depend on it and come first.

`(datalog.read-facts Name Rel Path)` and `(datalog.write-facts Db Rel Path)`: a line a tuple, fields apart by tabs, or by commas with RFC 4180's quotes for a `.csv` path, each field read as its column's type says, records as Shen reads them. About 120 lines of code.

| ms | Ours | Soufflé compiled |
| --- | --- | --- |
| Reading 1,388,324 lines of two integers, 12 MB | 163, and 171 to load | 309, loading included |
| Writing them | 455 | |
| The kernel's 4,730 calls, two symbols, read and written | 1.2, 4.5 | |

- **Fields are byte ranges until their type is known:** integers are parsed from the bytes and only symbols, strings and records make a string. Making a string for each field and parsing integers from it took 457 ms to read the same file.
- **Writing is bounded by the runtime:** `pr` writes a string a byte at a time, finding its end by an error caught at each character, and `write-byte` costs about 19 ns a byte; joining lines into chunks before writing changed nothing. Building the lines takes about a third of the time. A primitive that writes a buffer at once would remove the rest; the I/O library writes through the FFI, which Datalog does not load.
- **A tab-separated file refuses what it cannot hold:** a tab or a line break in a field raises when written, as reading it back would split the line.
- **Checked:** round trips of symbols, strings with commas, quotes and tabs, integers at both ends of 32 bits and records of two constructors, in both formats; carriage returns and blank lines; and errors naming the line for a wrong field count, a bad integer, a record of the wrong shape and an unknown relation.

### Explanations (2026-11-08, Apple M3 Max, against the commit before)

`(datalog.explain Db Tuple)` gives a proof: a rule as written and a proof of each tuple its atoms read, down to the facts given. About 75 lines of code.

- **Nothing recorded per tuple.** Soufflé's provenance stores a rule and a height with each tuple, which here would be two more stores in every insert of every kernel and 8 more bytes a tuple, paid by every run for an occasional question. Instead each merge has a number, larger than any before it, and a relation keeps the numbers of the merges its tuples came in, a list as long as its rounds. A round derives only from tuples merged before it, so for a tuple that is not a fact, a rule instance whose atoms' tuples were all merged strictly earlier exists, the one that derived it; the search finds one and explains its tuples the same way, which ends, as the numbers fall, and never goes round in a circle. Explaining searches the relations it touches: 86 ms for a path among 1,388,324, and 228 ms for a call depth in the kernel analysis, where each step reads the whole of `calls`. An index by bound column would cut that; for a question asked by hand it was not worth the code.
- **Probes read what scans read.** A probe of a relation's table, for a whole tuple, also saw tuples added earlier in the same round, so a derivation could read a tuple merged with it, and no strictly earlier instance need exist. Probes now stop at the merged tuples, as scans and chains do, and a tuple found only that way is derived in the next round instead. Triangles, all probes, took 10.3 to 11.1 ms against 10.0 to 10.7, within the noise; workloads without probes are unchanged. No test could show it was needed: in the shapes tried, eight namings of a rule that probes a relation an earlier rule of the same round adds to, the component's order merges the probed relation first, and explanations hold without it. It is kept so that the order holds by construction, and not by that.
- **The test suite** had grown from 2.1 to 6.8 s with queries by demand, which ran the reference evaluator over a chain of 60 nodes, cubic, once per query, and compiled kernels for a rewritten program on each generated query. With a chain of 25 and the generated queries on KL joins, which compile faster and test the rewriting as well, it takes 3.0 s, explanations included.
- **Checked:** every tuple of nine fixtures, four of each relation of each of 300 generated programs, and a tuple after an add, explained and the proof checked against the reference: each rule instance holds there, conditions included, down to the facts. Planted, allowing an atom's tuple from the same merge overflows the stack in a circular proof, reading a range's merge one place off and not taking facts first find no derivation, and ignoring conditions fails 13 checks.

### Index sharing, rejected (2026-11-08, Apple M3 Max)

Soufflé chooses a few sorted orders so that one serves several searches: an order on columns (a, b) answers a search on a. Here an index is a hash table on a set of columns, with a chain per key; it cannot answer a search on fewer columns, but an index on fewer columns could answer one on more, with a check of the rest on each tuple of the chain. Separately, indexes stay once started, so one that a re-plan stops using is still kept up as its relation grows.

- **What there is to gain:** building and keeping up every index, timed around each merge's indexing, took 8.0 to 8.7 ms of points-to's 480 to 790 ms in its three orders, 1.0 to 1.8%, with 10 or 11 indexes over five relations, two of them on `hpt`, by its first column and by its first two; 0.03 ms of the sparse closure's 90 and 0.5 of the nonlinear closure's 152.
- **Rejected:** sharing could save at most that, and would make every lookup that used a narrower index walk a longer chain, checking the columns it lacks, which is the inner loop. Dropping indexes a re-plan leaves unused saves part of it, at the price of building one again if a later plan wants it. Neither is worth the code while upkeep is under 2%. Memory is where sharing would show: `hpt`'s second index holds 681,172 chain entries and a table of 2 million slots, about 19 MB, which nothing measured has made a problem.

### One tuple a key: min, max and choice (2026-11-08, Apple M3 Max, against Soufflé 2.5's subsumption)

`(relation dist [symbol integer] min)` keeps, for each key, the columns before the last, the tuple whose last column is least; `max` the greatest; `choice` the first derived. About 160 lines of code.

- **Decided: a second table by key, and dead tuples left in place.** Storage only grows, and every kernel reads a relation as a range of tuples. The key table's entry points at the best tuple so far: an insert that is not better is refused, natively, and one that is better is added and the entry moved, leaving the other dead where it was. Nothing that reads a relation changes. Within its own recursion a dead tuple can be read, which only derives what is no better, refused in turn; when the component is done the relation is made again from the live tuples, so later components never see a dead one. The same decision serves lattices, of which min and max are two, and leaves deletion, for deleting and rederiving, to compaction as here.
- **Rejected before building: deleting or overwriting in place.** A tuple overwritten in place would leave the hash table and every index pointing at a different tuple, and one deleted would need tombstones checked in every scan, probe and chain of every kernel, programs that never delete included. Compacting the whole relation at each round would cost its size every round.
- **A finding while testing:** an add that improves a key rebuilds the relation, so the positions an add goes on from no longer hold, and a reader may hold what followed from the value replaced. A component that reads such a relation once it has changed is now evaluated again, as one that negates a changed relation is. The fixtures found it: two of six evaluators, the two that add, missed tuples.
- **Shortest paths from one node,** random graphs, weights 1 to 100, checked against Dijkstra's algorithm, written apart, by count and sum of distances:

  | ms | Ours | Soufflé compiled, subsumption |
  | --- | --- | --- |
  | 2,000 nodes, 10,000 edges | 1.9 | 10.3 |
  | 20,000 nodes, 100,000 edges | 23.5 | 137.9 |

  The large one makes 74,272 derivations for 19,848 distances, in 21 rounds. Soufflé's subsumption deletes in its B-tree; we refuse at the key table and compact once.
- **Semantics:** a relation in the same recursion as a min or max relation may hold what follows from a value later replaced, as in Soufflé, where a subsumed tuple's consequences also stay; relations after it see only the best. `choice` depends on the order of evaluation, so its tests check what holds of any choice: one tuple a key, each derivable.
- **Checked:** fixtures, 30 random weighted graphs through native and KL joins, adds and removals, against the reference, which keeps the best of each key round by round, signed values at both ends of 32 bits, demand queries, explanations, and errors. Planted, a min that keeps the larger and a key entry left behind hang, as nothing stops paths around cycles, no compaction fails 101 checks, an unsigned comparison 5, once negative values were added, readers grown and not evaluated again 2, and a key table not grown raises.

### Lattices (2026-11-08, Apple M3 Max, against the commit before)

`(relation reached-by [integer integer] (lattice F))` keeps for each key the least upper bound of its values, by `F`, a Shen function of two integers. It is the relation of one tuple a key of the entry before, whose better tuple is the bound of the old value and the new: no new storage. About 40 lines of code.

- **Rules that add to a lattice are KL,** as a kernel cannot call `F`; KL calls it inline. Bit sets for which of 30 starts reach each node of a random graph, 20,000 nodes and 60,000 edges: 148 ms, 527,935 derivations for 18,858 tuples, where the same as pairs, one per start and node, natively, takes 53 ms for 527,918 tuples. The first version went through a Shen function for each insert, finding the kernels it called by name, and took 528 ms.
- **Not done: native joins for `bor` and `band`,** which would make bit-set lattices native: 32 bits make small sets, and the KL path is 2.8 times the pairs, with 28 times fewer tuples.
- **The reference stratifies them:** a rule that reads a relation of one tuple a key from outside its recursion is now a stratum after it, as one that negates is, since the reference evaluated such a reader with the relation while its values were still rising, and kept `known(15)` from a constant that later became the top. The engine evaluates readers in later components already. Within one recursion, results of other relations depend on the order of evaluation in both, and the tests do not compare them.
- **Explanations** give `[Tuple lattice]` for a value joined from others, which no single rule instance derives.
- **Checked:** two lattices, the union of bit sets and a flat lattice for constant propagation, by hand and on 20 random graphs, through native and KL joins, adds and removals, against the reference, and explanations and a demand query. Planted, storing the new value instead of the bound fails 117 checks, readers in the same stratum as the lattice in the reference 2. Generating lattice plans natively first only falls back to KL, which changes no result.

### Deleting and rederiving, rejected (2026-11-08, Apple M3 Max)

`datalog.remove` evaluates again each component a removal reaches, which costs about a run of it: 98 ms to remove one edge from the sparse closure, whose run takes about 90. Deleting and rederiving would delete everything with a derivation through the removed facts, rebuild the relations without it, derive again what still holds, and go on semi-naively from that.

- **What it would delete,** for a removed edge from A to B, every tuple from what reaches A to what B reaches: over 20 edges spread across the sparse closure, half of them 1,385,804 of its 1,388,324 tuples, the giant cycle, and the others 1 to 9,208; over 20 calls of the kernel's call graph, most under 400 of 125,617 and two 116,963.
- **The floor is rebuilding:** storage only grows, so deleting means making a relation again from what is left. Copying the closure's 1,388,324 tuples into a new relation from Shen took 89.5 ms, about a run; a kernel might take a third of that.
- **Rejected:** for the half of removals that delete little, the gain is at most about three times, all of it the rebuilding's floor; for the other half, deleting nearly everything and deriving it again costs about two runs, where evaluating again costs one. Deleting without rebuilding needs tombstones, checked in every scan, probe and chain of every kernel, programs that never remove included, which the relations of one tuple a key were designed to avoid. Counting derivations instead, for relations outside recursion, would need a count kept with every tuple. If removals from large relations that reach little turn out to matter, a removal could choose between the two by the size of what it would delete, which it can count first, as here.

### End to end: a dependency analyser (2026-11-08, Apple M3 Max)

`example-apps/depends`, the plan's whole program: it reads Shen and KL files, and one `defdatalog` of 18 relations and 21 rules gives what calls what, which files depend on which, the files in a cycle as an equivalence, recursion, dead and external functions by negation, the most called by a count, and each function's depth from the roots as a `min` relation, which ends with no bound though calls go round in cycles; a record says where each function is defined. `--reach F` asks by demand, `--why F G` explains, and `--out DIR` writes tab-separated files. It is saved as one executable of 3.0 MB, here from a debug build, with `shen-jit.save-executable`. About 130 lines of code.

- **On the kernel's 23 KL files:** 1,126 functions, 6,653 calls, 155 file dependencies, 13 files in one cycle and 438 recursive functions; 294 functions live from `shen.shen` and `eval`, the deepest 13 calls down. A report takes 0.10 s for the whole process, reading the files included; `--reach shen.typecheck`, 421 functions, 0.09 s.
- **What it found:** nothing in the library needed a change. One thing in its use: `datalog.ask` and `datalog.query` read their pattern as written, so `(datalog.query P Facts (reaches F X))` inside a function treats `F` as a Datalog variable and answers for every function; the analyser builds the pattern for `datalog.solve` instead, and the reference now says so. Read through Shen's reader, a file's macros are applied before the analysis sees it: `(input+ number)` is two calls.
- **Tested** by `example-apps/depends/test.sh`, which `make test-datalog` runs: it builds the executable, checks the report, a demand query, two explanations, the files written and a bad option over a fixture whose answers are written by hand, and that it finds every function, by name, the kernel's KL defines. It adds about 0.9 s.

### Against Soufflé after the gaps (2026-11-08, Apple M3 Max, Homebrew's Soufflé 2.5 on one thread)

`make bench-datalog-souffle` on the branch's last commit, its interpreter left out, at a load of 3 to 5 from other work, so that each time is a little high. Every result Soufflé finished matches ours.

| ms | Ours | Soufflé compiled |
| --- | --- | --- |
| Closure, sparse | 103.5 | 448.4 |
| Closure, dense | 6.5 | 39.4 |
| Nonlinear closure | 164.1 | 690.3 |
| Same generation | 11.6 | 56.1 |
| Mutual recursion | 0.2 | 0.9 |
| Skewed join | 109.5 | 107.5 |
| The kernel's call graph | 7.8 | 46.4 |
| Points-to small, order a / b / c | 109.5 / 141.1 / 111.2 | 1,436.6 / over 40 s / 234.6 |
| Points-to large, order a / b / c | 486.9 / 643.9 / 485.3 | 16,820.3 / over 40 s / 974.2 |

On one thread, ahead everywhere but the skewed join, which is even, and the shortest runs, under Soufflé's startup. With the entries above: records, 536,345 routes in 54 to 64 ms against 290 to 320; shortest paths 23.5 against 137.9; one node's paths by demand 0.3 against 1.3 with its magic sets; reading 1.39 million facts 334 against 309.

### Writing a buffer at once (2026-11-08, Apple M3 Max, against the commit before and Soufflé 2.5)

`shen-jit.write-bytes B I N Stream`, a primitive, writes a range of a byte buffer by one `fwrite`. The kernel's `pr` writes a string a byte at a time and finds its end by an error caught at each character, about 27 ns a byte, and `write-byte` takes a call a byte, about 19 ns; joining lines into chunks for `pr` changed nothing. It is the last primitive, so no other's number moves; Shen/Scheme as the host makes the same generated files.

- **Fact files:** `datalog.write-facts` writes each line through it, 275 ms for the sparse closure's 1,388,324 lines against 455. Soufflé 2.5's compiled program writes the same relation in about 276 ms, its run with the output less its read, as without an output it skips the read too. Building the lines, decoding each tuple and its numbers into text, is most of what is left.
- **Not done:** `pr` itself through it. Every program's output would gain, but `pr` is the kernel's, and an override must agree with it under `make test-overrides`; worth its own change (done later, under "Kernel overrides").

### Native bit-set lattices (2026-11-08, Apple M3 Max, against the commit before)

`(lattice bor)` and `(lattice band)` name the bit operations, not a Shen function, and kernels join them: the new value goes in a register, is joined with the key's old one, and the tuple is added only if that changed it. The probe by key is now one function that `min`, `max`, `choice` and these share, given what to do with the old value. About 25 lines of code.

- **Bit sets for which of 30 starts reach each node,** the workload of the lattices' entry: 97.9 ms natively against 148 through a Shen function, for the same 527,935 derivations into 18,858 tuples; the same as pairs, one per start and node, takes 55 ms but keeps 28 times as many tuples. A derivation probes the key table and, when the bound grows, the relation's own table too, and leaves a dead tuple behind, which is what is left of the difference.
- **Checked:** both lattices by hand, against a Python fixpoint, and on 20 random graphs through every evaluator against the reference, and that each of their plans is a kernel. Planted, `band` computed as `bor` raises in the generated programs and the joined value not kept fails 144 checks. Adding a tuple whose bound did not change is harmless, as the relation's own table already holds it, so leaving out that test changes nothing but a probe.

### Equivalences as classes (2026-11-08, Apple M3 Max, against the commit before and Soufflé 2.5)

An equivalence keeps its classes and not their pairs. Rules still add pairs, to the relation's own storage, which each merge empties into the union-find; the classes that changed are then laid out at the end of a buffer of five words a position: a value, its class's range of positions, and the range of the part of it that was one class when last laid out. A class's pairs are its range, the old ones a value's part and the new ones the rest, so semi-naive evaluation reads old and new pairs without storing any; a table by value finds a value's position. Kernels scan and look up classes natively, a member check being two probes and a comparison of the classes' starts; a negation or an aggregate over an equivalence is KL. A class that changes moves to the end, leaving holes with empty ranges, and every class is laid out again when the holes would outnumber the values or the buffer or the table is full. About 350 lines of code, most of them the layout and the kernels' steps over classes.

Best of two runs each, alternating, at a load of about 4 from other work, so that each time is a little high:

| ms, random graphs of 3,000 nodes | 1,500 links | 2,500 links | 3,000 links |
| --- | --- | --- | --- |
| Pairs in `same` | 45,401 | 3,922,045 | 5,727,183 |
| The closure alone, pairs | 9.4 | 752 | 1,146 |
| The closure alone, classes | 1.1 | 2.8 | 4.1 |
| Soufflé's eqrel, alone | 1.1 | 1.2 | 1.4 |
| With a join reading it twice, pairs | 10.8 | 1,248 | 2,088 |
| The same, classes | 2.4 | 173 | 374 |
| The same, Soufflé | 8.2 | 787 | 1,335 |

- **Kept.** The closure costs what Soufflé's does on small classes and 3 times as much on a class of 2,400, where pairs cost 800 times as much; the join is 4.5 to 7.2 times as fast as with pairs, and 3.4 to 4.5 times Soufflé's speed. A class takes room in proportion to its values, up to 112 bytes each in the buffers and three dictionary entries, where its pairs took 8 bytes each, k squared of them: 46 MB for a class of 2,400.
- **The join order changed with the storage.** At first the small join took 16.6 ms against 11.8: the planner estimated a lookup by the mean class size over values, 24, below its guess for `link`'s index, not yet built, of 32, and read `(same W X)` before `(link Y W)`; but X is in Z's class, so it walked the giant class once more for each of its values. Pairs escaped only because their own guess for an index not yet built was 128. A lookup is now estimated at the class size averaged over pairs, the sum of the cubes of the sizes over that of the squares, exact for classes of one size and near the largest when one dominates, as a join's keys do: 2.4 ms.
- **Laying out every class again was a trap.** The first version did so whenever one changed: one class growing by a value a round for 200 rounds, beside 50,000 that never change, took 2,818 ms against 108 with pairs. Only the classes that changed move now: 92 to 129 ms against 103 to 117; beside 5,000, 17 to 21 against 13 to 15; alone, 10 to 11 against 8, as a growing class is laid out whole each round, k squared in all, as its pairs were. The inbox also goes back to its first size when emptied: kept at the size the facts gave it, it was cleared every round, about 0.1 ms a round here. The room this keeps for growth, twice the values and a table for four times, costs the closure alone a little: 1.0, 2.1 and 2.8 ms when laid out exactly.
- **Checked:** the fixtures, generated programs against the reference under every evaluator, and SWI-Prolog. Three planted under-reads of old pairs passed every check until a fixture was added whose classes change early, one in the round after the other, in a component that keeps growing and reads their old pairs later, by a scan and by a member check. Now old ranges not reset when nothing changed fail 1 check, the classes changed in the round before not made old 10, a native old member check that never holds 4, KL old pairs read as none 2, and holes not made, or the table not told where moved values went, raise. Over-reads, old pairs read as all and new ones scanned from the first position, and a full layout every time give the same answers more slowly, and pass.
- **Not done:** negation and aggregates over an equivalence natively, which are rare and KL (done later, under "Negation and aggregates over classes"); and the layout is Shen over dictionaries, which a kernel could place if a workload shows it costs (rejected later, under "Laying out classes natively").

### Fact files as bytes (2026-11-08, Apple M3 Max, against the commit before)

`datalog.relation->bytes` makes a relation's whole file as one byte buffer, and `datalog.bytes->facts` parses such bytes, so that a program can write and read its files with the I/O library, which reports a failure as a value and uses no kernel stream. `datalog.read-facts` and `datalog.write-facts` stay, over them, as conveniences with Shen's files. The dependency analyser's `--out` writes through `io.write-file`, and its test skips that on a static build, which cannot load the C library the I/O library's files need. About 20 lines of code.

- **Writing the sparse closure's 1,388,324 lines,** two runs each: 235 ms against 252 to 259, a line at a time. The file is written once every line is made, so a field a tab-separated file cannot hold now raises before the file is opened, and leaves it as it was.
- **Reading is the same code,** but timing it showed how much the collector's moments weigh: passing the bytes before the program's checks, in place of after them, took a second read in one process from 155 to 187 ms, the first going from 169 to 165, the same in three rounds. Making the bytes after the checks, as before, gave 158 to 172.

### Negation and aggregates over classes (2026-11-08, Apple M3 Max, against the commit before)

A negated atom of an equivalence and an aggregate over one were KL, which asks for a list of the pairs it reads. Kernels now do both over the classes: a negation leaves its block when a value has a position, or two values' classes start at one place, or for no column known when there is any position; an aggregate walks a value's class, every position and its class, or checks two values' one pair. About 30 lines of code.

- **A program of each over the 3,000-node graph whose largest class has 2,400 values,** 5,727,183 pairs, with 100,000 random pairs to test: the size, by `count`, of each of 2,593 values' class, the pairs that are not in one class, the values in none, and the count of all pairs. 919 ms as KL, 3 of 7 plans kernels, against 18.3 ms, 7 of 7, with the same answers.
- **Checked:** a fixture of each shape, negated with no column known, one and both, and `count`, `sum`, `min` and `max` with each, against answers written by hand and every evaluator, and that every plan is a kernel; and the generated programs and SWI-Prolog. Planted, two values in one class never found fails 9 checks, a value never found 8, an empty equivalence's test inverted 8, a class read as its old part 12, columns swapped 12, and positions read only from where the changed classes start 0, until the fixture's equivalence was made recursive, so that it settles before it is read: 8.
- **An unreachable exit:** in the first version one plan fell back to KL, as the probe of a negated value ended its loop after the found case had left the block already, which the assembler refuses. That version took 1,177 ms, more than KL alone; why was not looked into, as the fix made that plan a kernel too.

### Class sizes kept, and old classes found by position (2026-11-08, Apple M3 Max, against the commit before)

A larger equivalence, 200,000 random links among 300,000 values, whose largest class holds most of them and 18,540,343,824 pairs, took 6.5 s to close. Sampled, 98% of it was `length` on the members lists, as each join measured both classes, the largest at over 100,000 values. Each root's class size is now kept beside its members, so a join costs the smaller class. That left the layout at about a third, most of it remembering each value's root in a dictionary, so that the next layout could tell which part of a class it was in; that is where its position's class starts, which the table by value finds, so the dictionary is gone. A class whose values are all new is one part, not grouped by a dictionary of its own. Three lines fewer.

| ms | Before | After |
| --- | --- | --- |
| The closure of 200,000 links | 6,520 to 6,560 | 195 to 207 |
| The closure alone, 2,500 and 3,000 links of the 3,000-node graphs | 2.6 to 2.8, 3.8 to 3.9 | 1.5, 1.7 (Soufflé 1.2, 1.4) |
| A join reading them twice, best of five, three rounds | 163 to 167, 331 to 344 | 163 to 179, 329 to 337 |

- **Of the 200,000 links' 222 ms,** under timers, joining classes takes 139 and laying them out 52; of a full layout, finding each value's old class 13 ms, writing the positions 8 and the table 2.6, the rest the lists and dictionaries of the classes that changed.
- **A shortcut first counted a class of new values as unchanged,** which put it before the changed ones, where no new pair is read; the timers showed it, as remembering roots fell to nothing, and planted, it fails 32 checks.

### Laying out classes natively, rejected (2026-11-08, Apple M3 Max)

A kernel could write a layout's positions, where Shen writes five words a value. Measured under timers on the largest equivalence above, 200,000 links among 300,000 values, after class sizes were kept: of 222 ms, joining classes takes 139 and laying them out 52, and of a full layout, writing the positions takes 8 ms and the table by value 2.6, already a kernel. The rest is the lists and dictionaries of the classes that changed, and finding each value's old class by the table, which a kernel cannot do from Shen's dictionaries. A kernel for the positions would save at most 8 ms in 222, about 4%, for a new kind of kernel: rejected. What would move this workload is the union-find itself, 63% of it, kept in bytes with a native table from values to roots; not tried.

### A database by demand, and asking by index (2026-11-08, Apple M3 Max, against queries run afresh and the commit before)

`(datalog.demand-db Name Facts)` answers `datalog.ask` and `datalog.match` by demand, keeping, for each adornment asked, a database of the rewritten program. A later query of that adornment adds its constants as a fact of the magic relation, which `datalog.add` takes from what grew, so only what it reaches anew is derived; adds and removals go to every kept database. Asking any database now reads the tuples a pattern may match by an index on the columns of its constants, started by the first such question and kept by later adds, found by the index's table and walked along its chain, where it read the whole relation. About 70 lines of code.

| ms, the sparse closure's 2,000 edges over 3,000 nodes | Afresh, `datalog.query` | Demand database | Run, then `datalog.ask` |
| --- | --- | --- | --- |
| 200 queries `(path K X)` of random K, 97,980 answers | 59 to 63 | 14 | 92 to 98 for the run, then 7.4 to 7.9; before, 3,960 |
| 20 adds of an edge, each followed by `(path K X)` of one K, about 1,150 answers each | 7.1 to 7.3 | 1.3 | 17.6 to 18.1; before, 461 to 465 |

- **Reading every tuple was the cost,** in both columns. The demand database's answering copy holds the answers to every query before, so reading all of it and matching made the 200 queries 177 ms, three times running them afresh: 135 of that was reading tuples, 26 matching and 12 the adds. A full database read all of `path`'s 1,388,324 tuples for each question, 21.6 ms; the 20 adds themselves take 8.9 ms. The index costs 7.2 ms to start on `path`, a third of one whole read.
- **An index a question starts stays,** kept by every later add of that database, which costs memory and a little upkeep; another run of the program starts it only if asked. A pattern with no constant reads the whole relation, one of only constants is a probe of the relation's table, and an equivalence's is read whole.
- **Only asking:** other questions of a demand database, `datalog.count`, `datalog.tuples` or `datalog.explain`, raise; its queries' constants stay as facts, so it grows with the patterns asked.
- **Checked:** a fixture querying, adding, querying another pattern and removing, against the reference on the facts at each step, and that a query computes only what it reaches; and on each of the 300 generated programs, a demand database of a third of the facts, two random queries, the rest added, one asked again, and the middle third removed, against the reference, beside the asks of every other test, now by index. Planted, adds that skip kept databases fail 194 checks, removals that skip them 76, later queries that add no constants 23, and a chain read only to its first tuple 37.

### Classes as cells (2026-11-08, Apple M3 Max, against the commit before, two alternating rounds)

The union-find kept three dictionaries, a value's root, a root's members and a root's size, so a join took about fifteen dictionary operations. Each value's entry is now its class's cell, holding the root, the size, the members and whether it changed since the last layout, shared by the members: a join looks each value up once, re-points only the smaller class's values, and the changed classes need no dictionary of their own to be counted once. About 5 more lines of code.

| ms | Before | After |
| --- | --- | --- |
| The closure of 200,000 links among 300,000 values | 198 to 203 | 102 to 134 |
| The closure alone, 1,500, 2,500 and 3,000 links of the 3,000-node graphs | 1.07 to 1.10, 1.43 to 1.46, 1.67 to 1.70 | 0.50 to 0.53, 0.76 to 0.79, 0.88 to 0.89 |
| A class growing over 200 rounds beside 50,000 that do not change | 76 to 77 | 46 to 47 |
| A join reading the closures twice | 2.3, 165 to 182, 328 to 358 | 1.9, 156 to 171, 320 to 346 |

- **Against Soufflé's eqrel,** 1.1, 1.2 and 1.4 ms on the three closures alone, from the same machine's earlier entry: ours now takes less on all three, where pairs took up to 800 times as long.
- **Checked:** the Datalog tests, with the equivalence fixtures, the generated programs and SWI-Prolog. Planted, the smaller class's values left pointing at their emptied cell and an emptied cell keeping its size raise, the changed flag never cleared fails 87 checks, and a new value joining an old class not counted as a change 27.

### Kernels on x86-64 (2026-11-08, Ryzen 5 5600X in a Hyper-V guest, gcc 9.4, against an Apple M3 Max)

`make bench-datalog`'s rows on both machines, two rounds each, as kernels and with them turned off, so as KL, pinned to one core on the Ryzen. SLJIT gives x86-64 13 integer registers, of which the JIT keeps 5 scratch and 6 saved, which leaves word registers 2 machine registers; the others live in the native frame. On arm64 they have 11.

| KL time over kernel time | M3 | Ryzen |
| --- | --- | --- |
| Closure, sparse | 1.4 | 1.3 |
| Closure, dense | 1.6 | 1.5 |
| Nonlinear closure | 2.5 | 2.0 |
| Same generation | 1.8 | 1.7 |
| Skewed join | 1.4 | 1.3 |
| The kernel's call graph | 1.4 | 1.3 |
| Points-to, small and large, both orders | 1.5 to 1.6 | 1.5 to 1.6 |

- **Kernels gain there too,** 10 to 25% less than on the M3, most on the nonlinear closure. Whether the words in the frame are that difference was not measured: the guest has no hardware counters.
- **The Ryzen takes 1.4 to 2 times the M3's time,** as kernels and as KL alike: sparse closure 153 against 82 ms, points-to large 547 against 394.
- **Not done:** more machine registers for kernels on x86-64. A kernel calls nothing and catches nothing, so the saved registers the JIT keeps for loop slots and calls might go to words; that is a change to how the JIT assigns places, for at most the 10 to 25% above, and only on x86-64 (tried later and rejected, under "More registers and cached memory for kernels").

### More registers and cached memory for kernels, rejected (2026-11-08, Ryzen 5 5600X in a Hyper-V guest, gcc 9.4, and Apple M3 Max)

Two ways to give the Datalog kernels more of the machine, after the x86-64 measurement above. Each was timed on `make bench-datalog`'s rows as kernels, two rounds, alternating, pinned to one core on the Ryzen.

- **Two more registers for words on x86-64.** In the sparse closure's kernel, 59 of the 224 instructions of its inner loop read or write the native frame: the probe's position, the hash, and bases and lengths. A kernel calls nothing and allocates nothing, so the registers of the heap pointer and of the last result, S3 and S2, could hold its words, with the heap pointer waiting in the VM until the kernel returns. A rough version, which gave them to every loop of raw integers with more than fit and passed every Datalog test, made the kernels 3 to 9% faster: the sparse closure 154 to 157 → 137 to 146 ms, the nonlinear closure 258 to 263 → 239 to 245, the call graph 10.8 → 9.8, points-to 0 to 6%. Code written by hand that allocates or calls C broke under it, as `make test-native` showed, so a correct version must tell those apart and keep the heap pointer right through every slow path. Rejected: a special case in the JIT for one architecture's kernels, for at most 9%.
- **Eight cached memory objects in place of four.** Kernels reach more than four byte objects, the tuples, tables, metadata and indexes, and those past the fourth are checked again at each access, a load, a tag, a type and a length, about a dozen instructions. Caching eight made points-to 10 to 16% faster on the M3, large, order a, 414 to 432 → 348 to 350 ms, and the skewed join 4 to 8%; but the nonlinear closure took 155 to 177 ms against 141 to 156, as the cached bases and limits took registers from words. On the Ryzen nothing moved by more than 4%, the nonlinear closure slower. Rejected: a mixed trade on arm64 and none on x86-64. Choosing what to cache by how much loops use it, as registers are chosen, might keep the gain without the loss: tried next, under "Kept memory for eight parameters on arm64".

### Kept memory for eight parameters on arm64 (2026-11-08, Apple M3 Max and Ryzen 5 5600X in a Hyper-V guest, gcc 9.4, against the commit before)

What the entry above left untried, and what it turned up. Each change was timed on `make bench-datalog`'s rows as kernels, three rounds, alternating, pinned to one core on the Ryzen, and on the raw programs of `make bench-numeric`.

- **Choosing the four by use.** The JIT kept the first four parameters a loop reaches, in the order of the code, so the hottest could be left out. Weighted as registers are, each loop counting 8 times what is around it, points-to's busiest kernel kept memory weighing 17,992, 64, 9,344 and 512, and checked three that weighed 24,576, 14,336 and 8,192 at each access. Keeping the four most used made points-to 5 to 9% faster on the M3, and the sparse closure, same generation and the skewed join 4%, but the nonlinear closure 14% slower, 150 to 156 → 171 to 184 ms, and as slow with the code shifted. Its machine code showed why: the insert table's base, kept now, took the last register from the chain walk's position, which the loop writes and reads back at once, so each step of the walk went through a store and a load. The weights count the insert probe as a loop, eight times its chain, though it nearly always runs once.
- **Words before kept memory at the margin.** A base or limit never changes in a loop, so a load of one from the native frame waits on nothing; a word the loop writes, in the frame, puts a store and a load in the way of the next iteration. Counting a word twice what kept memory does fixed the nonlinear closure, and then keeping eight in place of four no longer cost it. Eight, in the order of the code, with words counted twice, against the commit before, both built from the same tree, on the M3: the nonlinear closure 153 to 159 → 132 to 139 ms, points-to large 429 to 448 → 351 to 376 (order a) and 518 to 590 → 448 to 470 (order b), points-to small 105 → 92 to 99 and 134 to 139 → 120 to 127, the sparse closure 90 to 101 → 81 to 93, same generation 11.1 to 11.4 → 10.4 to 11.1; the rest within 5% or a millisecond, and the raw programs within 1%, with the same checks. With eight kept, choosing them by use gained nothing more, so it was left out.
- **x86-64 left as it was.** There a kernel's words and memory share four registers, so any reweighting moved the top of the order, not its margin, and cost some loop. Words counted twice made the nonlinear closure 10% slower, 260 to 268 → 287 to 297 ms, whether four or eight were kept and in whatever order. Counting only limits at half, as `cmp` there takes one from memory, cost it 3% and the relaxation 20%, 53 → 64 ms. Eight kept in place of four moved nothing by more than 4%. So both apply only where eight or more integer registers are left for words (`MANY_GPRS` in `src/runtime/jit.c`), and x86-64 compiles the same code as before: the relaxation 53.0 to 53.2 ms against 53.0 to 53.1, the nonlinear closure 256 to 262 against 259 to 264.

### Carried words first on arm64 (2026-11-08, Apple M3 Max and Ryzen 5 5600X in a Hyper-V guest, gcc 9.4, against the commit before)

A word that a loop reads before it writes it is carried from one iteration to the next, and in the native frame its store and load stand in the way of each iteration. Timed as in the entry above.

- **On x86-64, rejected.** That entry left kernels there as they were, and the chain walk's position in the frame. Counting a carried word as 4 or as 16 more uses in each loop that carries it made nothing faster on the Ryzen, and the nonlinear closure 6% slower, 261 to 265 → 277 to 284 ms, `matmul` 12%, 44.3 to 45.4 → 49.9 to 50.4, and at 16 the relaxation 10%, 53.1 → 58.6. With four registers, the chain walk's position still did not get one: the probe's slot took the register of the tuples' limit, and in the numeric programs a temporary or a base lost its own.
- **On arm64, kept.** There it decides at the margin. Counted as used once more in a loop inside the one that carries it, four rounds alternating on the M3: the dense closure 5.7 to 6.1 → 5.0 to 5.4 ms, same generation 10.6 to 10.9 → 9.5 to 10.1, the call graph 7.2 to 7.6 → 6.7 to 7.1, points-to small 92 to 96 → 85 to 88 (order a) and 121 to 126 → 112 to 116 (order b), points-to large 366 to 372 → 334 to 359 and 464 to 486 → 423 to 452, the sparse closure 4% and the nonlinear closure unchanged; the raw programs within 2%, with the same checks. Bonuses of 4 and 16 uses measured alike. It applies only where `MANY_GPRS` holds, and x86-64 times as before: the nonlinear closure 254 to 259 ms against 254 to 260, `matmul` 44.5 to 44.6 against 44.3, the relaxation 53.0 against 53.0 to 53.2.
- **With the entry above,** against the commit before both, on the M3, three rounds: the sparse closure 94 to 99 → 79 to 87 ms, the dense closure 6.3 to 6.8 → 5.0 to 5.6, the nonlinear closure 147 to 164 → 132 to 138, same generation 11.0 to 11.4 → 9.3 to 9.9, the skewed join 98 to 105 → 86 to 92, the call graph 7.6 to 8.4 → 6.7 to 7.1, points-to small 107 to 109 → 85 to 89 and 136 to 146 → 112 to 116, points-to large 423 to 439 → 345 to 346 and 555 to 572 → 454 to 458.

### Key-preserving fixed points over workers (2026-11-10, Apple M3 Max, against sequential evaluation and compiled Soufflé 2.5 with OpenMP)

`tests/bench/datalog-workers.shen` is a bounded prototype over the existing OS-thread workers. It
checks that every derived body atom has the head's first-column key. Disjoint keys then need no
communication during evaluation: workers replicate input-only relations, partition seeded derived
facts, add a key guard to every rule, and each run the existing evaluator to a fixed point. The union
is the result. Head keys must be input values, propagated keys or literal constants. Unsupported
programs raise; there is no automatic fallback or change to `datalog.run`, its JIT or collector.

The driver, `tests/bench/datalog-workers.py`, compares the existing sparse closure (3,000 facts,
1,388,324 derived paths), dense closure (1,500 facts, 88,208 paths), and skewed join (8,000 facts,
2,208,520 pairs). Soufflé is its release source built with OpenMP and the same 32-bit domain, generated
with `-j auto`, compiled with clang `-O3`, and run at matching thread counts. Both rebuild from
in-memory facts, evaluate and read all relation sizes. No output conversion, file reading, AOT C++
compilation or executable launch is timed. Soufflé's destruction is outside that clock and reported
separately; Shen includes any GC triggered during evaluation. No startup is subtracted.

Warm medians in ms, five shuffled fresh-process runs with three warm rebuilds per count; at 12 and
16, another three paired runs with five rebuilds. Sequential controls were interleaved. This Mac has
12 performance and 4 efficiency cores, so 16 was the upper count. No affinity was set.

| Workload | Engine | 1 | 2 | 4 | 8 | 12 | 16 |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Sparse closure | Workers | 83.42 | 44.28 | 23.05 | 12.27 | 8.07 | 9.62 |
| | Soufflé | 381.62 | 236.65 | 163.79 | 149.70 | 146.56 | 153.76 |
| Dense closure | Workers | 5.22 | 3.00 | 1.74 | 1.12 | 1.00 | 1.21 |
| | Soufflé | 33.86 | 19.52 | 12.31 | 10.01 | 9.20 | 10.07 |
| Skewed join | Workers | 87.98 | 48.16 | 25.52 | 13.62 | 9.49 | 10.45 |
| | Soufflé | 92.02 | 38.01 | 20.02 | 11.59 | 9.01 | 8.64 |

Sequential Shen medians were 76.77, 5.16 and 89.70 ms: 12 workers give 9.5, 5.2 and 9.5 times their
throughput. Sixteen is slower on all three. Twelve-worker warm ranges were 7.81–9.71, 0.92–1.40 and
7.13–11.93 ms; the skewed join's small difference from Soufflé is not a win. Soufflé's later teardown
costs about 4–6 ms for the sparse closure and skewed join, and 0.1–0.3 ms for the dense closure.

The first reply includes snapshot encoding, scope creation, image loading, program specialization
and JIT compilation, before the final scope join. Medians in ms:

| Workload | Sequential first | 4 workers | 12 workers | 16 workers | Soufflé 12 first |
| --- | ---: | ---: | ---: | ---: | ---: |
| Sparse closure | 84.66 | 34.77 | 28.58 | 35.56 | 148.40 |
| Dense closure | 9.29 | 13.29 | 21.86 | 27.48 | 9.58 |
| Skewed join | 100.25 | 38.73 | 31.28 | 38.37 | 9.55 |

The experiment supports parallel Datalog without a shared mutable heap. It beats Soufflé on these
closures, but does not beat it generally: the skewed join keeps a small warm lead, and worker startup
loses for short one-off runs. Warm runs reuse an image, input and compiled kernels, recomputing the
same fixed point, rather than accepting changing datasets. Only positive scalar programs with one
common key type qualify. Nonlinear rules that change keys, negation, aggregates, records, equivalence
and keyed relations are rejected; there is no general parallel join scheduler. Input encoding also
inherits the value codec's 262,144-node/64-MiB bounds. Replicated inputs and private indexes consume
memory per worker. This stays a benchmark prototype pending an application that fits its restrictions.

Checked: every output tuple of all three full workloads agrees with Soufflé at four workers;
43 small checks against the naive evaluator include recursion, seeded derived facts, duplicates,
empty inputs/partitions, signed integers, symbol/string keys, constants, unsupported rules and 16
workers. Every timed evaluation checks all relation cardinalities. Individual timings, generated
C++ and full result files remain ignored under `build/`.

### Release the previous fixed point before rebuilding (2026-11-10, Apple M3 Max, against the worker prototype above)

The worker kept its last database in `dwp.state` throughout the next `datalog.run`. Rebuilding now
tail-calls a helper with only the schema and facts, then clears the stored database before evaluating.
No local state record keeps the old database reachable. The completed replacement stays available
for tuple retrieval. The serial evaluator and worker runtime are unchanged.

Three alternating before/after runs, five warm rebuilds each, using the same rules, facts, worker
counts and heap limits. Warm medians are ms; peak RSS is the whole process, parent and all workers,
in MiB, the median of three process peaks from macOS `time -l`:

| Workload | Workers | Warm before → after | Peak RSS before → after |
| --- | ---: | ---: | ---: |
| Sparse closure | 1 | 81.24 → 78.89 | 430.1 → 252.6 |
| | 12 | 8.21 → 7.99 | 580.1 → 580.4 |
| Dense closure | 1 | 5.05 → 5.10 | 52.8 → 52.4 |
| | 12 | 0.98 → 0.98 | 144.5 → 145.3 |
| Skewed join | 1 | 86.76 → 81.21 | 527.5 → 415.2 |
| | 12 | 9.52 → 9.56 | 906.1 → 901.6 |

The useful change is lower peak memory for the larger single-worker databases; at 12 workers the
effect is small. All 43 Datalog checks pass, including repeated evaluation, and all measured relation
sizes agree with the earlier Soufflé results. The guide now starts with `parallel.with-map` for
ordinary jobs and documents 16 MiB initial / 64 MiB maximum per child as a starting configuration.
The map example uses it and returns the same sequential and parallel results. The guide renders.
Raw measurements remain ignored under `build/`.

### Opt-in parallel evaluation returning a database (2026-11-10, Apple M3 Max, against sequential evaluation and compiled 32-bit OpenMP Soufflé 2.5)

`lib/datalog-parallel.shen` promotes the checked partition into `datalog.parallel.run Name Facts
Image Workers`. Detection selects the key-preserving scalar subset automatically. Unsupported
programs, a one-worker budget, fewer than two candidate keys and inputs outside the value transport
bounds use `datalog.run` before starting workers. `datalog.parallel.plan` explains structural
eligibility. Worker/image failures propagate after dispatch, with no silent serial retry.

The result is an ordinary parent-owned database. Tuples return in packed chunks; vocabulary maps
translate each worker's symbol/string IDs, the existing full-column index kernel rebuilds insertion
tables, and merge histories retain derivation order above the parent's initial facts. Queries,
explanations, subsequent sequential add/remove and saved images work after the scope joins. The
original evaluator and runtime are unchanged. The older resident-worker benchmark uses thin adapters
over the same backend, rather than a second implementation of partitioning.

The public call includes snapshot preparation, worker image loading and compilation, evaluation,
result transfer, parent index reconstruction and joining. Three shuffled fresh-process campaigns,
three warm parent calls each, with fresh workers on every call; facts are already in memory. Warm
medians in ms, on the same workloads and matching counts as above:

| Workload | Sequential | Public 4 | Public 12 | Public 16 | Soufflé 4 | Soufflé 12 | Soufflé 16 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Sparse closure | 70.15 | 49.42 | 48.24 | 58.87 | 158.81 | 147.28 | 150.94 |
| Dense closure | 5.05 | 14.24 | 25.64 | 33.55 | 12.12 | 9.10 | 9.70 |
| Skewed join | 82.90 | 68.35 | 71.84 | 83.48 | 19.70 | 8.64 | 8.57 |

Whole-call gains are much smaller than resident evaluation gains: 1.45 times sequential throughput
for sparse closure at 12 workers and 1.21 for the skewed join at four. The dense closure loses to
startup and collection. Structural eligibility is not a cost model; choosing parallel evaluation is
explicit, and adding workers need not help. The complete call still beats Soufflé on sparse closure,
but the earlier warm dense-closure win does not survive returning an ordinary database.

Checked: the Datalog suite, 298 parallel checks against the naive evaluator and fixtures, and exact
full-output agreement with Soufflé on all three large workloads at four workers, exercising multiple
transfer packets. Coverage includes seeded facts, multiple derived relations and proofs, mixed
columns, generated strings, vocabulary spanning packets, updates with new keys/values, fallback before
opening an image, worker failures without retries, namespaces, collection and saved databases. The
documented self-image example runs and the guide renders. Individual measurements remain ignored
under `build/`.

### Keep query results partitioned inside a reusable scope (2026-11-10, Apple M3 Max, against the API above)

The breakdown identified parent hash-table reconstruction as the largest steady-state cost. At 12
workers, sparse closure took 8.0 ms evaluating and 12.5 collecting, including 9.4 rebuilding tables;
the skewed join took 9.0 evaluating and 28.9 collecting, including 24.7 rebuilding. Tuple transfer
alone was 0.7 and 1.9 ms. A one-shot call also paid VM/image startup, first-call compilation and join.
These are direct stage timers in an instrumented library copy, three processes per case/count.

A smaller union-table builder omitted unused key chains and duplicate comparisons. Rejected:
three alternating runs of the skewed join at 12 workers gave 28.47 → 28.90 ms collection and
37.68 → 38.74 ms total steady work. The extra kernel did not earn its complexity and is not kept.

`datalog.parallel.with-db` instead keeps the evaluated database in workers and returns only requested
answers. A callback can reuse counts, membership, queries and indexes. Explicit materialization
consumes the view and returns the normal database. Scope exit and errors invalidate escaped views;
serial fallback uses the same interface. The existing `run` still materializes normally.

Before/after workflow: evaluate, count and answer eight fixed-root queries, checking complete sorted
answers against serial execution. Before returns a local database first; after uses the scoped view.
Three alternating fresh processes, with three steady work samples each. Facts are already in memory.
End-to-end includes worker startup, first evaluation, answers and join. Work time is measured directly
after warm-up in an existing scope, including a fresh fixed-point rebuild and the same queries; it
excludes image/JIT startup and joining, and is not merely a lookup of cached answers. Wall-clock ms:

| Workload | Workers | End-to-end before → after | Work before → after |
| --- | ---: | ---: | ---: |
| Sparse closure | 4 | 59.25 → 44.52 | 37.22 → 25.55 |
| | 12 | 55.12 → 42.63 | 23.58 → 12.01 |
| | 16 | 66.66 → 54.33 | 25.64 → 13.72 |
| Dense closure | 4 | 17.12 → 16.56 | 3.29 → 2.84 |
| | 12 | 29.12 → 29.72 | 2.94 → 3.21 |
| | 16 | 38.07 → 38.65 | 3.27 → 4.03 |
| Skewed join | 4 | 86.38 → 50.96 | 56.86 → 27.63 |
| | 12 | 87.86 → 51.56 | 45.64 → 14.91 |
| | 16 | 99.28 → 63.46 | 44.49 → 17.15 |

Avoiding collection helps large results when consumers need only selected answers. It does not make
short jobs profitable or accelerate explicit full materialization. Twelve workers give the best
steady work times on the larger cases; four can be as good for a single call. The 330 targeted checks
pass, including repeated queries, no duplicate input-only rows, owned answers after join, view closure,
materialization, fallback and sticky worker errors. Raw profiles and measurements stay under `build/`.

### Batch scoped queries in one dispatch (2026-11-10, Apple M3 Max, against separate scoped queries)

`datalog.parallel.match-many` sends several patterns in one request. Each worker uses the existing
query operation; the parent combines answers in pattern order. Input-only relations still come from
one worker. The single-query API is unchanged. A batch accepts at most 4,096 patterns and shares the
existing 1 MiB request/reply budget per child, without paging or automatic retries.

The same evaluate/count/eight-query workflow as above, now comparing eight dispatches with one.
Three alternating fresh-process campaigns, three warmed fresh evaluations each; all complete sorted
answers checked against sequential execution outside the timer. Facts are already in memory.
End-to-end includes startup, first evaluation, queries and join; work excludes image/JIT startup and
join, but includes rebuilding the fixed point and answering all eight queries. Medians in ms:

| Workload | Workers | End-to-end separate → batch | Work separate → batch | Earlier Soufflé evaluation only |
| --- | ---: | ---: | ---: | ---: |
| Sparse closure | 4 | 45.90 → 45.86 | 26.84 → 26.46 | 158.81 |
| | 12 | 42.96 → 42.12 | 12.05 → 10.57 | 147.28 |
| | 16 | 54.26 → 52.63 | 13.98 → 11.56 | 150.94 |
| Dense closure | 4 | 17.12 → 16.95 | 2.95 → 2.56 | 12.12 |
| | 12 | 30.38 → 29.70 | 3.24 → 1.87 | 9.10 |
| | 16 | 39.94 → 37.60 | 4.13 → 2.14 | 9.70 |
| Skewed join | 4 | 51.67 → 51.33 | 28.03 → 28.06 | 19.70 |
| | 12 | 53.05 → 52.81 | 15.03 → 14.03 | 8.64 |
| | 16 | 65.60 → 61.37 | 17.33 → 14.60 | 8.57 |

The Soufflé column reuses the compiled 32-bit OpenMP 2.5 measurements from the public-API comparison
above, at matching thread counts. It times evaluation and cardinalities, excluding these eight
queries, startup and destruction: it is context, not an identical workflow comparison. Shen's work
including queries is faster on both closures and slower on the skewed join; its cold dense closure
still loses to Soufflé's evaluation alone.

Kept as a small optional operation: at 12 workers, work falls 12% on sparse closure, 42% on dense
closure and 7% on the skewed join. End-to-end gains are smaller, and four-worker large cases barely
change. Twelve workers remain faster than sixteen on this 12-performance/4-efficiency-core Mac.
All 335 focused checks pass, including batch order, empty answers, input-only uniqueness, sequential
fallback and view lifetime. Raw measurements and images remain ignored under `build/`.

### Simplify worker setup and skip non-owning query shards (2026-11-10, Apple M3 Max, against the scoped batching API above)

Public evaluation and resident benchmarks share snapshot preparation and scope construction. Tuple
collection uses the existing chunk fold, and the forwarding-only benchmark adapter is removed.
Workers retain the existing ownership dictionary and reject bound-key queries and membership checks
on non-owning shards. Unbound keys search all shards; input-only relations still return once.

Same evaluate/count/eight-query workflow, three interleaved fresh-process campaigns and three warm
rebuilds each, checking complete answers outside the timer. The timing boundaries are:

- **Shen full scope call:** from immediately before `with-db` until it returns after joining its
  workers. Includes snapshot preparation, OS-thread creation, worker image loading, first JIT
  compilation/evaluation, count, eight queries, answer transfer/sorting and worker teardown. Excludes
  parent executable launch, parent library loading and fact generation, which precede the clock.
- **Shen warm work:** fresh database evaluation, count and the same eight queries, including answer
  transfer/sorting and query-index construction, inside initialized workers with warmed code.
  Excludes worker/image/JIT startup and scope teardown. GC triggered inside either Shen timer counts.
- **Soufflé warm database build/evaluation:** the harness clock starts before constructing a fresh
  program/database, then inserts the in-memory facts, runs the rules and reads all relation counts.
  Includes OpenMP dispatch and synchronization inside that run. Excludes executable launch, input
  file parsing, AOT C++ compilation, the eight queries and database destruction. These are `SAMPLE`
  medians after the first run, so first-run OpenMP initialization is excluded. Destruction is timed
  separately by the harness, outside the numbers below.

All three clocks run inside already-started processes. None is command launch-to-exit time. Medians
in ms; the Soufflé column has a different query and lifetime boundary from both Shen columns:

| Workload | Workers | Shen full scope call before → after | Shen warm work before → after | Soufflé warm DB build + evaluation/counts |
| --- | ---: | ---: | ---: | ---: |
| Sparse closure | 4 | 45.92 → 45.72 | 26.33 → 26.02 | 163.56 |
| | 12 | 42.08 → 41.30 | 10.66 → 10.19 | 147.07 |
| | 16 | 52.90 → 51.46 | 11.96 → 10.75 | 155.78 |
| Dense closure | 4 | 16.89 → 17.15 | 2.59 → 2.56 | 12.22 |
| | 12 | 31.13 → 30.38 | 1.91 → 1.86 | 9.31 |
| | 16 | 39.42 → 39.03 | 2.09 → 2.08 | 10.06 |
| Skewed join | 4 | 51.72 → 50.63 | 27.61 → 28.75 | 20.31 |
| | 12 | 52.49 → 50.83 | 14.08 → 13.14 | 9.05 |
| | 16 | 64.43 → 60.48 | 14.89 → 12.98 | 8.77 |

At 12 workers, large-case work falls 4–7%; dense closure barely changes. The four-worker skewed join
was checked alone in two more alternating processes, five samples each: 26.38 → 26.60 ms, and with
unrelated code compiled first in each worker, 26.21 → 26.92 ms. No four-worker work-time gain is
claimed. The larger gains at 16 workers do not establish a scaling win over 12.

Soufflé values reuse a separate three-campaign diagnostic run of the existing compiled 32-bit
OpenMP 2.5 programs at matching thread counts, five warm samples per campaign. The clock is in
`tests/bench/datalog-workers.cpp`; Shen's workflow clocks are in `tests/bench/datalog-scope.shen`.
No matching Soufflé eight-query workflow or command launch-to-exit measurement was taken.
Separately timed Soufflé database destruction at 12 threads took 5.21 ms for sparse closure, 0.21 ms
for dense closure and 4.64 ms for the skewed join (warm medians); these are not included in the table.
The 340 focused checks and 43 resident checks pass, including unbound, string and absent keys,
repeated evaluation, and multi-chunk tuple collection. Generated measurements remain under `build/`.

### Match evaluation, eight queries and complete cleanup (2026-11-10, Apple M3 Max, Shen workers against compiled 32-bit OpenMP Soufflé 2.5)

Both engines now evaluate the full program, count every original relation, answer the same eight
fixed-root queries, return and sort their two-column tuples, and release the database and answers.
The roots are 0, 1, 2, 7, 31, 127, 255 and 511; the queried relation is `path` for the closures and
`two` for the skewed join. Soufflé compiles eight indexed query rules alongside the original program;
the original output relations remain live, so all original tuples are still derived. Both receive
the same facts, including duplicates. Original counts match previously verified complete outputs;
every query tuple agrees with an independent Python graph calculation.

The clocks have these explicit boundaries:

- **Startup:** fresh executable launch through the readiness timestamp, after facts are in memory
  and all worker threads are initialized. Shen includes parent/image loading, input snapshot and
  worker specialization; Soufflé includes input parsing and OpenMP team initialization. No evaluation
  or query warm-up is counted as startup. Building the saved image or compiling C++ is excluded.
- **Work:** fresh database construction/input insertion, evaluation, original relation counts,
  all eight queries, result transfer/sorting, database/answer cleanup, and final runtime/process
  shutdown. Shen drops the databases and explicitly collects child and parent heaps; Soufflé destroys
  its database and result vectors. Both then terminate. Final shutdown includes Shen's worker join
  and VM destruction, or Soufflé's OpenMP/runtime teardown, observed through process exit.
- **First / warm:** first is a one-job fresh process, including first-use JIT compilation in Shen.
  Warm is a fresh rebuild after one first run and two warmed runs, followed by complete shutdown.
  Startup is reported from the one-job processes. Each entry is a median of three fresh-process
  repetitions. Compute, data cleanup and final shutdown are directly timed and summed; startup is
  never estimated by subtraction. Validation output is outside the compute/data-cleanup clocks.

All values are wall-clock ms. In each work cell, the first number is **first run**, the second
**warmed run**. Both include complete cleanup; neither includes startup:

| Workload | Threads | Shen startup | Soufflé startup | Shen work: first / warm | Soufflé work: first / warm |
| --- | ---: | ---: | ---: | ---: | ---: |
| Sparse closure | 4 | 13.99 | 4.32 | 47.29 / 32.37 | 167.95 / 168.19 |
| | 12 | 17.71 | 4.47 | 36.60 / 23.02 | 150.71 / 153.63 |
| | 16 | 20.38 | 4.41 | 44.10 / 27.32 | 157.51 / 164.58 |
| Dense closure | 4 | 12.97 | 4.04 | 16.43 / 8.31 | 13.25 / 13.09 |
| | 12 | 17.01 | 3.88 | 25.42 / 12.92 | 10.67 / 11.15 |
| | 16 | 20.25 | 3.97 | 32.57 / 17.34 | 12.04 / 12.18 |
| Skewed join | 4 | 18.35 | 4.94 | 51.03 / 35.81 | 26.96 / 25.02 |
| | 12 | 22.57 | 5.13 | 43.34 / 25.77 | 16.42 / 15.56 |
| | 16 | 25.38 | 5.28 | 54.23 / 33.26 | 16.44 / 16.16 |

Shen wins sparse closure including startup and cleanup. On dense closure, Shen wins warmed work at
four threads, but loses the first call and the larger thread counts. Soufflé wins the skewed join
when complete shutdown is included. At 12 threads, before final runtime shutdown, warmed skewed-join
evaluation/queries/data cleanup alone takes 12.82 ms in Shen and 14.30 ms in Soufflé; final shutdown
adds medians of 13.05 and 1.17 ms respectively. The cheap retained-runtime figure is therefore not
the cost of completing a structured scope. Twelve threads is the useful upper count on the larger
Shen cases; sixteen loses. Benchmark-only harnesses, generated programs and raw measurements remain
ignored under `build/`; production code is unchanged.

### Release worker native code without allocator contention (2026-11-10, Apple M3 Max, before/after on rebased main)

Rebased `workers` onto current `main` before building either side. Shutdown was spending time freeing
roughly 500 compiled functions per worker. In one instrumented 12-worker join, native-code release
occupied 1.7–6.7 ms per worker: SLJIT takes its process-wide executable-allocator mutex for each free.
The scope now keeps its existing mutex through native-code release, then unlocks before destroying
that VM's heap. This avoids competing on every function free, while heap cleanup stays parallel.
No lock is added to guest execution, collection or compilation. The runtime change is seven lines.

The same matched evaluation/count/eight-query workflow and complete-cleanup boundaries as above.
Three interleaved fresh-process repetitions per variant/count; every answer agrees with the graph
oracle and all original counts match the verified fixtures. Warm work includes the final warmed
rebuild, all queries, database/answer cleanup and complete runtime/process shutdown. Startup is
excluded from work. Wall-clock medians in ms; Soufflé was rerun in the same campaign:

| Workload | Threads | Shutdown before → after | Warm work before → after | Soufflé warm work |
| --- | ---: | ---: | ---: | ---: |
| Sparse closure | 4 | 7.10 → 6.65 | 34.91 → 34.92 | 181.72 |
|  | 12 | 12.09 → 8.46 | 26.14 → 21.90 | 149.92 |
|  | 16 | 14.94 → 11.01 | 30.23 → 24.90 | 160.43 |
| Dense closure | 4 | 3.70 → 3.01 | 9.55 → 8.73 | 14.07 |
|  | 12 | 8.85 → 5.45 | 13.88 → 10.23 | 11.50 |
|  | 16 | 10.97 → 6.39 | 17.32 → 13.09 | 12.94 |
| Skewed join | 4 | 9.61 → 10.22 | 38.25 → 38.69 | 25.46 |
|  | 12 | 13.36 → 13.56 | 26.72 → 27.66 | 15.90 |
|  | 16 | 19.55 → 15.86 | 38.15 → 32.57 | 16.74 |

Startup and first work are separate below. First work includes initial JIT compilation in Shen,
evaluation/counts/eight queries and complete cleanup in a one-job process. Executable/image builds
and validation printing are excluded in both engines:

| Workload | Threads | Startup before → after | First work before → after | Soufflé startup | Soufflé first work |
| --- | ---: | ---: | ---: | ---: | ---: |
| Sparse closure | 4 | 13.59 → 14.18 | 46.24 → 46.45 | 3.79 | 168.73 |
|  | 12 | 18.35 → 18.85 | 35.57 → 33.59 | 4.45 | 153.18 |
|  | 16 | 21.88 → 22.18 | 44.45 → 40.00 | 4.72 | 160.85 |
| Dense closure | 4 | 13.46 → 12.89 | 17.16 → 16.11 | 4.01 | 13.30 |
|  | 12 | 17.17 → 17.48 | 24.18 → 22.74 | 4.03 | 10.91 |
|  | 16 | 20.90 → 20.03 | 31.98 → 28.83 | 3.99 | 12.00 |
| Skewed join | 4 | 18.67 → 19.45 | 52.70 → 51.71 | 5.35 | 27.33 |
|  | 12 | 23.47 → 23.45 | 43.22 → 40.60 | 5.03 | 16.38 |
|  | 16 | 26.35 → 26.28 | 53.75 → 49.27 | 5.40 | 16.55 |

At 12 workers, closure shutdown falls 30–38% and whole warm work 16–26%. The 12-worker skewed join
has no shutdown gain and warm work is 4% slower in this campaign; at 16 its work improves 15%.
Heap mappings and buffer release remain significant costs, so this is not a general elimination
of scope teardown. Moving all destruction to the joining thread was rejected: 12-worker skewed-join
work regressed 26.72 → 31.07 ms. A smaller virtual reservation saved less than 1 ms in one probe and
would change heap-growth policy; it was not kept.

`make test-core test-libs` passes, including worker failures/lifetimes, 8,777 Datalog checks and 340
parallel Datalog checks. A bounded correctness review found no lock-order or lifetime blocker in
the retained change. Temporary instrumentation and all benchmark artifacts remain under ignored
`build/`; no allocator, heap-policy or API redesign is included.

### Close worker review gaps (2026-11-10, Apple M3 Max)

The copied-value datatype had reversible bare-variable rules: typed code could turn a string into
`number` through `parallel.value`. Introductions are now one-way, with checked scalar/list accessors
and six refused-type cases. The codec uses a normally bootstrapped, JIT-inlined `fixnum?` predicate
rather than depending on arithmetic allocating a fresh real. Byte-scope and value-map libraries use
namespaces and the existing native tagged-record predicate.

Datalog decodes the shared snapshot directly, eliminating the temporary managed copy in every child;
decoded facts and indexes remain private. Planning returns explicit refusals and is performed once.
Bounded encoding preflight distinguishes transport limits from unexpected errors, which propagate.
This preflight adds a size traversal during setup; ordinary encoding remains unchanged. Vocabulary
pages track independent worker cursors and encoded bytes, fixing materialization of 130 distinct
10 KiB strings. Query and metadata replies use each worker's share of the 64 MiB aggregate budget.
A single vocabulary value must fit that share. Materialization takes its hash mask from the completed
index. View cleanup uses `finally`, retaining shared-descriptor revocation for copied views.

Runtime cleanup removes the duplicate isolation flag, shares the C stack-size constant and drops a
result root across allocation-free shutdown. Whole-file reads remain self-contained and allowed;
stream creation is refused. Cancellation polling reads atomic flags rather than taking the scope
mutex for every mapped job; all flag writes are atomic. Small-job measurements keep the surrounding
value library identical on both sides: three alternating fresh processes, 100 warmed batches of
1,024 identity jobs, startup and scope teardown outside the timer. Median ms per complete batch:

| Workers | Mutex polling | Atomic polling |
| --- | ---: | ---: |
| 4 | 0.113 | 0.100 |
| 12 | 0.333 | 0.247 |
| 16 | 0.415 | 0.320 |

Kept: reply budgets, ordinals and count validation, shared-view lifetime checks, stream-alias guards,
and live-worker diagnostics. The strict resident helper still measures one actual worker, while the
public one-worker budget deliberately uses sequential fallback. No new heap-options API was added;
per-worker defaults, total-memory implications and reply limits are documented explicitly.

Validation: core/library suites, focused parallel and Datalog regressions, six refused-type cases,
independent codec fixtures, namespace clients and primitive differential checks. The differential
run completed 20,884,309 checks; its 107 saved compiled/C output pairs were also normalized and
compared under the C locale after the host locale rejected binary text. Generated hashes and the
guide are updated. Benchmark results and temporary reproducers remain ignored under `build/`.

### Simplify bounded worker encoding (2026-11-10, Apple M3 Max)

A second review found no new correctness issue, but the transport preflight duplicated the encoder's
value walk and string conversions. `try-encode` now runs the encoder once and treats only its four
explicit byte/node/depth limit errors as a refusal; other errors still propagate. A refused large
input can now allocate a partial packet, bounded by the codec limit. This keeps the exceptional
path simple. `encoded-size` remains a convenience over that same encoder. Vocabulary paging instead
computes scalar sizes directly, without per-value codec state. The byte-character cache warm-up is
gone, and the one remaining string bounds probe catches only the expected out-of-range error.

The `fixnum?` declaration belongs to the default port image. Its lowerer arity entry remains necessary
for compilation, and bootstrap registration supplies runtime arity and first-class calls; these are
different uses. The registration chain uses the ordinary nesting. `mmap.create` and SQLite use the
primitive in place of their local predicates. Bit operations already refused integral reals, so this
preserves SQLite's INTEGER/REAL binding policy; a storage-class check passes with both predicates.
Comments identify the string probe's dependency on runtime error wording and the full encoding cost
of `encoded-size`. Tuple page sizes and fixed worker heap defaults remain unchanged. No throughput
claim or new benchmark campaign is included.

Validation: the core suite, parallel library and independent codec fixtures, Datalog and its
application checks. This includes 138 map checks, six refused-type cases, 68 codec fixtures, and
349 parallel Datalog checks. Generated hashes are updated; temporary files stay under `build/`.

### Worker lifetime and smaller key chunks (2026-11-10, Apple M3 Max)

Tried the proposed lifetime and scheduling alternatives in bounded, benchmark-only variants.
Fresh-process timings use three shuffled repetitions at 4, 12 and 16 threads; original relation
counts and all eight sorted query answers agree with the independent graph oracle in every run.
No runtime, library, heap-policy or scheduler change was retained.

The matched driver above forced a final GC immediately before destroying the VMs. Ordinary worker
scope exit does not do this. Retaining GC between rebuilds but letting VM destruction and process
exit reclaim the final database/answers avoids that redundant pass. This is a measurement correction,
not a runtime speed-up; no heap, native-code free, join or process shutdown is skipped. In a fresh
matched campaign, warmed ms including complete disposal, excluding startup:

| Workload | Threads | Shen | Souffle |
| --- | ---: | ---: | ---: |
| Sparse closure | 4 / 12 / 16 | 29.53 / 17.01 / 18.81 | 167.27 / 150.46 / 160.87 |
| Dense closure | 4 / 12 / 16 | 4.47 / 6.44 / 8.81 | 13.52 / 11.18 / 12.79 |
| Skewed join | 4 / 12 / 16 | 32.41 / 19.34 / 22.78 | 26.15 / 16.08 / 16.43 |

At 12 threads, skewed-join evaluation/counts/eight queries take 9.61 ms in Shen and 10.10 in Souffle.
Shen's final disposal/shutdown takes 9.69 ms; Souffle's data cleanup takes 4.78 and its final shutdown
1.21 ms. These are independent medians, so components need not sum exactly to total medians. Startup
is measured separately, and saved-image/C++ construction is excluded. At four threads Shen's actual
evaluation is also slower, 24.28 against 20.59 ms; the overall gap is not exclusively teardown there.

- **Reuse works.** Four skewed-join evaluations with the same facts, counts and queries, retaining the
  diagnostic cleanup hooks, take 236.32 / 232.72 / 289.83 ms in four separate scopes at 4 / 12 / 16
  workers, versus 157.32 / 105.09 / 120.70 in one scope. These sum directly timed startup, work,
  cleanup and joins, excluding validation printing. At 12, work excluding startup is 158.84 versus
  80.16 ms for the four jobs. Existing structured callbacks and Datalog views already retain workers
  for repeated queries; no general worker pool or new public rebuild API was added.
- **Keep code release serialized.** In the first campaign, parallel native-code release changed
  skewed-join whole warm work from 24.06 to 25.95 ms at 12 and 28.38 to 33.53 at 16. Heap destruction
  was already parallel. One diagnostic 12-worker run spent mostly 0.11-0.43 ms per worker freeing
  native code, with one 4.24 ms outlier; VM destruction took 0.71-4.87 ms, overlapping other workers.
- **Do not add an exit-only leak mode.** Skipping VM frees until process exit changed those control
  totals to 23.66 / 27.73 ms. In a second campaign, skipping both JIT and VM frees changed controls
  of 23.45 / 28.71 to 22.30 / 25.40 at 12 / 16. Exit still reclaims the memory: shutdown remains
  9.31 / 10.67 ms. This diagnostic cannot implement ordinary scopes, which must release resources
  before returning; the modest gains do not justify another lifetime contract.
- **Smaller chunks do not pay here.** Four chunks per worker use the same key rule and replicated
  input relations. Workers take one initial chunk, then claim another through a benchmark-only atomic
  counter. Static small chunks provide a control. At 16 workers on skewed join, evaluation/queries
  take 9.97 ms currently, 13.50 with static chunks and 11.73 dynamically; complete warm work takes
  28.61, 29.39 and 30.13 ms. Dynamic claiming helps relative to static small chunks, but extra shard
  setup, indexing and query work outweigh it. At 12, dynamic evaluation rises from 9.43 to 11.39 ms.
  No CPU-affinity measurement was made; slower-core placement remains a hypothesis, not a conclusion.

Raw outputs, the small native claim adapter, instrumented runtimes and reports remain ignored under
`build/`. Timings from different campaigns are identified above; no code gain is claimed from merely
removing a diagnostic GC. All normal core/library checks passed before these source-identical trials.

### Joins in isolates, for programs that do not run in parts (2026-11-13, Apple M3 Max with 16 cores, against `datalog.run` and the Soufflé 2.5 timings above)

Runs in parts need every rule to keep its key, so a nonlinear closure, same generation or points-to ran whole,
which left Soufflé's parallel runs ahead on them. `datalog.run-parallel` now runs such a program's joins in its
isolates, when it has a recursive rule and only relations of symbols, strings and integers, with no equivalence,
relation of one tuple a key or rule that makes a string, as interned values must agree; `datalog.partition` gives
`[joins Reason]` for it. About 230 lines of code.

- **How:** each of N isolates holds the whole database and runs every component, as `datalog.run` does. A
  variant's plan, made again in the builder, reads only the new tuples an isolate owns: its outer loop, which reads
  them, tests a hash of some of their columns, inline. After each round an isolate sends the tuples it derived,
  each relation's as bytes, to every other, on a channel for each pair, and adds theirs with a native loop; all then
  have the same tuples, if in another order, so they choose the same plans and stop together. The first sends its
  database back, with every isolate's derivations in rounds added, so the result has the tuples and rounds of
  `datalog.run`, and answers `add`, `remove`, `explain` and `stats` too. Its derivations differ by a few: a plan
  whose relation grows derives its outer tuple's again, and each isolate grows at other times.
- **Own by the next lookup's key, not the whole tuple.** With a hash of every column, derivations divided exactly
  (points-to order a, on other facts than below: 11.4 million in one isolate, 5.7 in each of two, 2.85 in each of four), but each took longer:
  22 ns in one isolate, 29 in two, 38 in four and 48 in eight, as each isolate read every key's tuples. Whole runs
  side by side cost 1.10 times at two and 1.38 at eight, so contention was not most of it. Owning by the columns
  the following lookup reads gives an isolate a key's tuples, and only its keys' part of the other relations: on
  those facts, an isolate's compute at 8 went 110 → 81 ms, and at 12 103 → 56, and the whole call at 8 193 → 160.
- **Adding what others derived, natively.** A KL loop calling the insert kernel took 85 of an isolate's 225 ms on
  points-to at 8; a kernel looping over the bytes, as the insert kernel does one tuple, takes 49. It reads each
  column from the bytes where it is used: read into registers first, as it was at first, a relation of 7 columns
  or more needed more than the 16 word registers a kernel has, and every run of a program with one raised. Points-to
  order c at 8 is the same either way, medians of six alternating runs 146 and 148 ms.
- **Times** on the facts of `make bench-datalog-souffle`, whose `PARALLEL=N` now adds a column, best of three
  after a run, ms; every result the same as `datalog.run`'s. Soufflé's are its 12 threads from "Against Soufflé"
  above, on the same facts, dated and on a machine then loaded 3 to 4:

  | Joins | `datalog.run` | 2 | 4 | 8 | 12 | Soufflé, 12 threads |
  | --- | --- | --- | --- | --- | --- | --- |
  | Nonlinear closure | 130.9 | 74.2 | 44.9 | 30.6 | 26.8 | 62 |
  | Points-to large, order a | 320.3 | 234.5 | 177.4 | 146.9 | 149.3 | 1,491 |
  | Points-to large, order b | 409.3 | 266.6 | 195.8 | 155.3 | 152.0 | over 100 s on one |
  | Points-to large, order c | 316.4 | 235.2 | 177.6 | 146.3 | 144.6 | 168 |
  | Points-to small, order c | 83.7 | 64.0 | 44.5 | 38.5 | 36.0 | 40.5 |
  | Same generation | 9.1 | 7.8 | 7.6 | 8.7 | 11.7 | 9.2 |
  | The call graph | 6.6 | 8.5 | 9.9 | 15.3 | 24.1 | 29.2 |
  | Mutual recursion | 0.2 | 1.0 | 1.7 | 3.7 | 6.9 | |

  The nonlinear closure is 4.9 times faster at 12, and points-to 2.2 to 2.7, so both are ahead of Soufflé's 12
  threads. Same generation gains little, and the call graph, which keeps 126,304 of 282,967 derivations over 49
  rounds, and mutual recursion lose, more with more isolates: each round is a send to and a receive from every
  other. Starting the isolates is not it: the call graph with no facts takes 0.1, 0.4 and 0.7 ms at 2, 4 and 8.

- **Left:** every isolate adds every new tuple, and the isolates' parts overlap, 1.58 times the distinct tuples on
  points-to; at 8 that was about 49 of 160 ms. Sending each derived tuple first to the isolate that owns it, which
  adds it once and sends on the new ones, would add each about once, for a second exchange each round. What is not
  recursive runs in every isolate.
- **Checks:** joins against `datalog.run` in 2, 3, 6 and 8 isolates, with the same rounds and plans, and
  derivations to within 1%; two components with negation between them, of symbols and strings; mutual recursion;
  tuples of 8 columns, with a variant that hashes them all;
  `add`, `remove` and `explain` on the result; an error raised in the isolates, as `datalog.run` raises it; and 100
  generated programs, 35 of which ran their joins in isolates, once a declared record type that no relation uses
  no longer kept a program from them.

### Joins only where they pay, and routing new tuples to owners rejected (2026-11-13, Apple M3 Max, against the joins above)

- **Rejected: adding each new tuple once.** Isolates derive the same tuple in the same round, 1.58 times the
  distinct ones on points-to, and each adds every copy it receives. Tried: each isolate sends each tuple it derived
  only to the isolate that owns it, by a hash of all its columns, after a native pass that lays its new tuples out by
  owner; each owner adds them and sends every other the new ones it owns, so each isolate adds each tuple about once.
  It should have saved about 12 of points-to's 160 ms at 8, but the second exchange each round, another wait for the
  slowest isolate, and the splitting cost more. Best of five, ms at 4 / 8 / 12, before and after, two rounds that
  agreed: the nonlinear closure 44.6 / 28.8 / 25.2 → 49.8 / 34.1 / 30.3, points-to order c 246.5 / 194.1 / 189.3 →
  294.8 / 228.5 / 222.5, the call graph 9.6 / 16.4 / 24.5 → 11.2 / 20.4 / 38.0, same generation even.
- **Done: joins only where the last run says they pay.** Every isolate adds every new tuple, and each round's
  exchange costs more with each isolate, so what decides is derivations per tuple kept and derivations per round.
  `datalog.run` and joined runs record, for a run on facts, its rounds and the derivations and new tuples of its
  recursive rounds, which are all that joins share out (counting every derivation at first made a heavy
  non-recursive rule look like joins would pay, as a review found); `run-parallel` runs joins only if
  derivations were four times the tuples kept, in as many isolates as get 50,000 derivations a round each, at most
  N, and otherwise runs the program whole; with no run to go by, N.
  The recursive rounds' counts, on facts from the benchmarks' generators: the nonlinear closure 26.4 million
  derivations for 87,314 tuples in 4 rounds; points-to order c 24.7 million for 1.14 million in 26; same generation
  1.0 million for 45,440 in 4, which gets 5 isolates; the call graph 279,225 for 121,862 in 49 and mutual recursion
  36 for 31 in 16, which run whole. About 40 lines.
- **On `make bench-datalog-souffle`'s facts,** best of three after a run, ms, `datalog.run` then 8 and 12
  isolates, every result the same: same generation 9.4, 7.6, 7.2 (5 isolates; 8.7 and 11.7 before, in 8 and
  12), the call graph 6.7, 6.9, 6.9 (whole; 15.3 and 24.1 before), mutual recursion 0.2 (whole; 3.7 and 6.9);
  the nonlinear closure 131.7, 30.8, 27.8 and points-to order c 331.6, 146.9, 148.7, as before. So no program
  there is slower in isolates than whole, and same generation is now ahead of Soufflé's 12 threads too (9.2, dated
  above).
- **Checks:** the count against set counts (none where derivations are short of four times the tuples kept, as many
  as take 50,000 a round, at most N, none below 2, N with none to go by), that a run on no facts records nothing, and
  that a right-linear closure over a line runs whole; the joins tests call the joined run directly, as
  `run-parallel` now runs small programs whole.

## Byte helpers in native code

- **One module for the byte loops the libraries each wrote** (2026-11-21, Apple M3 Max, against main before it).
  `lib/bytes.shen` holds what curl, HTTP, Git, JSON and fs had copies of: finding a byte (three copies), skipping
  blanks from either end (three), lowercasing (three), hexadecimal (two) and decimal digits (two), as native code
  that does a whole range in one call and gives a fixnum, a string or its storage, so that nothing is boxed. Tests
  of a byte against a list, such as HTTP's for a token, became `bytes.span` over a class: 32 bytes, a bit for each
  byte. A call costs about 4 ns, as a call of the loop in Shen does, and the native loop scans a byte in about 0.5
  ns against 1.0, so short ranges gain little and long ones about half. In their callers, median of five
  alternating runs: `http.parse-request` of a ten-field head 3.75 and 2.30 µs, `shen-git log` on this repository,
  386 commits, 40.6 and 32.4 ms, `status` 44.8 and 41.3, `ls-tree -r` 27.4 and 26.6, and `json.parse` of 403 KB
  of strings with escapes 2.29 and 2.08 ms.
- **A class first lived in a global**, set when the library loaded, and the HTTP listener's handlers then failed
  without a word: an isolate starts with its globals unbound. A class written with constants is now made as the code
  is read, by a macro, into a string constant of the code, which every isolate has; a test checks it in one.
- **The price of loading `native`.** `http.read-request`, which parses as bytes arrive, gained only in validation and
  lowercasing, and took 8.15 µs a head against 7.70: the module adds about 300 KB of live heap, mostly pairs, which
  each collection copies, here 0.15 ms more of 0.8. Loading `native` into the earlier build alone made it 8.4,
  and loading `json` instead 8.8. Every library costs this, in proportion to what it keeps; native code assembled
  ahead, installed without `native`, would avoid it for this module, at the cost of generated code to keep. It was
  the KLambda the kernel keeps for `ps`, which libraries no longer keep: see "Libraries keep no KLambda" under
  Modules and typed programs.
- **Vector registers, and `bytes.find` 16 bytes at a time** (2026-11-21, Apple M3 Max, against main before it).
  Native code has 16 registers of 16 bytes, loads and stores checked as one access of 16 bytes, `splat`, bytewise
  `v=`, `vand`, `vor` and `vxor`, `vmask`, the word of each byte's top bit, and `ctz` and `clz` on words. They are
  the machine's float registers, shared: code using vectors gives up to half of them to the vectors used most, and
  the rest wait in 16 bytes of the native frame each. SLJIT's portable SIMD calls emit all but byte equality, which
  is CMEQ on arm64 and PCMPEQB on x86-64. `bytes.find` reads 16 bytes a step, and a range's last 16 once more at the
  end, which covers what is left over. A call took 9.5 ns at 8 bytes against 9.3, 5.9 at 32 against 22.1, and 216
  at 4,096 against 2,196, 0.05 ns a byte; on x86-64 under Rosetta, 256 at 4,096. In its callers, median of five
  alternating runs: `shen-git diff` of four large files 54.3 and 52.0 ms, `json.parse` of strings with escapes 1.85
  and 1.71, `http.parse-request` 2.31 and 2.26 µs; `shen-git log` and `status`, plain JSON and `http.read-request`
  moved within their noise, as their ranges are short. The fuzzer of code objects, now with vector code among its
  seeds, found no crash in 2,000 cases, and the native and bytes suites pass on x86-64 under Rosetta, with SLJIT's
  argument checks.
- **`bytes.span` 16 bytes at a time, by nibble tables** (2026-11-21, Apple M3 Max, against main before vectors).
  Two more vector operations, `vshr`, each byte shifted right by a constant, and `vlookup`, 16 lanes picked from
  a table of 16, 0 from index 16 up: USHR and TBL on arm64; on x86-64, PSRLW and a mask, and PSHUFB after adding
  112 with saturation to each index, so that both give 0 at the same indices. A class is now 96 bytes: its bitmap,
  two tables by a byte's low four bits whose bits say which high four go with them, and the bit of each high four.
  A run took 0.065 ns a byte on long input against 0.75, and a grammar's loop over a class the same, as it calls
  `span`. A grammar gives `span` its input's end, which lies far beyond most runs: with the vectors set up for any
  range of 16 or more, JSON of 60,000 strings of 4 bytes took 2.90 ms against 2.47. Testing the first 8 bytes one
  at a time first made that 2.52, and long runs pay about 6 ns for it. Moving the vector part to a function of its
  own, which `span` tail called, cost a long range 3 ns and saved a short one nothing. Median of five alternating
  runs, against main before the first step: `json.parse` of 657 KB of plain strings 2.54 and 2.33 ms, of 3,000
  strings of 200 bytes 0.68 and 0.24, of strings with escapes 1.86 and 1.69; `http.parse-request` 2.33 and 2.04 µs;
  `shen-git diff` 53.6 and 51.7 ms, `log` 33.0 and 32.1. `http.read-request` took 7.85 and 8.06 µs, as after the
  first step: its runs are short, and no cost a call could be found to account for it.
- **Kept memory at two widths** (2026-11-21, Apple M3 Max, against main before vectors). Of `http.read-request`'s
  loss, the new JIT with the old `bytes` showed none, 7.51 µs against 7.46, so it was in the library. `span` and
  `find` read their memory both a byte and 16 bytes at a time, and memory reached at two widths kept lengths, not
  limits, so every byte of their one-at-a-time loops went through the full check. Memory reached at byte indices of
  several widths now keeps the narrowest's limit, and a wider access compares its last byte with it too, which
  cannot wrap, as the first comparison holds the index below the length. A run of `span` from a grammar, with the
  input's end far beyond, took 5.2 ns at 2 bytes against 5.8 before vectors, 9.8 at 12 against 13.0, and 17.6 at
  128 against 104.5. Median of five runs: `json.parse` of 3,000 strings of 200 bytes 0.70 and 0.25 ms, of plain
  strings 2.60 and 2.39, with escapes 1.90 and 1.68; `http.parse-request` 2.38 and 2.02 µs; `shen-git diff` 56.1
  and 54.2 ms. `http.read-request` took 7.98 and 8.17 µs, and 8.04 and 8.06, 8.06 and 8.11, and 8.16 and 8.27 with
  the code shifted by 0, 12 and 30 unrelated definitions first: within what where the code lies moves it.
  JSON of 60,000 strings of 4 bytes took 2.52 and 2.56.
- **Grammar loops over a class as one `bytes.span`** (2026-11-21, Apple M3 Max, against main before it). A
  repetition of a byte class alone, as `(+ <tchar>)` and JSON's `(+ <plain>)` are, already ran as one loop testing a
  table of the 256 bytes, at 1.58 ns a byte. A loop whose code is only that now compiles, at its first call, to one
  `bytes.span` over the class, at 0.75; its streaming variant spans what has arrived, refills, and goes on. The
  class is taken from the loop's own code, so a class defined again later is not seen there, as before. Median of
  five alternating runs: `json.parse` of 657 KB of plain strings 2.92 and 2.55 ms, and of 403 KB with escapes 2.09
  and 1.87; `http.read-request` 8.22 and 7.99 µs; `http.parse-request`, which reads its fields without loops,
  2.35 and 2.34. Grammars now load `bytes`, and so `native`.

## HyperLogLog++

- **HyperLogLog++ over one hashing primitive** (2026-11-21, Apple M3 Max, against an earlier version of the library
  that hashed in Shen). `lib/hyperloglog/` keeps 25-bit sparse cells in an open-addressed table, becomes one byte a
  register when the table would outgrow the dense size, and corrects the dense estimate by a table that
  `tools/hyperloglog-calibrate.c` generates by simulation. Keys are hashed by `shen-jit.xxh64`, the vendored XXH64
  with seed 0, which stores the hashes of K keys of N bytes as words: some 30 lines of C against 367 of the
  library. A call to C costs about 6.5 ns, as one of `shen-jit.copy-bytes` does, and XXH64 of 32 bytes 2 more, so
  `add-fixed!` hashes eight keys a call. A key's hash goes into 8 bytes the sketch keeps, and the function that
  reads it into a register is the one that updates the sketch: passed to a call the lowerer did not inline, the
  word would be boxed. A loop that calls `insert-sparse` keeps nothing in registers either, so a batch's sparse
  cells are made first, by a loop that calls nothing, and inserted after. Warm sketches take every kind of key
  with no collection under allocation stress. Median of seven alternating runs of the test's `bench`, 2,048 keys
  of 32 bytes, in ns a key, earlier version first: prehashed into a dense sketch 1.59 and 1.59, views 12.8 and
  17.0, strings 28.0 and 13.3, packed keys 4.13 and 7.23; from an empty sparse sketch, views 40.9 and 45.7, and
  packed keys 12.2 and 26.8.
- **Rejected: XXH64 written in Shen, fused with the sketch's updates** (2026-11-21, Apple M3 Max). The earlier
  version wrote XXH64 in native code and fused it with sparse and dense updates in loops made for 8-, 32- and
  128-byte keys and for runs of views sharing a buffer: 30 generated native functions over a traversal module,
  four new instructions (a paired 64-bit load, multiply-add, a 64-bit leading-zero count and a checked byte
  maximum store), 32 word registers in place of 16, and a lowerer pass that inlined hand-written native code
  into typed callers so that a hash stayed in a register: 1,003 lines of libraries and 310 of runtime and
  lowerer. Its packed keys were faster, as above, but a string, the key Shen programs count most, was copied
  to a buffer first, and only a benchmark's shapes took the fused loops. Also dropped from it, for having no
  user: `define-layout-fold`, a typed scan of packed records by a layout.
- **A cheaper call to C: measured, and left** (2026-11-21, Apple M3 Max). Views and strings spend much of their
  time in the call to `shen-jit.xxh64`, which costs what every primitive taking its arguments through C does.
  Filling a sparse table from empty, growth included, took about 20 ns a key in typed Shen by the rows above,
  against about 9 in the earlier version's native loop: the next entry brings it to 11.4. A loop of calls of
  `shen-jit.xxh64` took 4.1 ns with no key, 2.8 in a build where the primitive returned at once, and 6.1 with one
  key of 8 bytes. So the call itself is 2.8 ns, publishing the frame, the arguments through the VM and the
  registers saved and loaded around it, and the checks of its arguments 1.3, their loads of the objects' headers:
  computing the range's bound with an overflow-checked product in place of a division changed nothing. A path in
  registers for C functions of a byte range giving a word, as typed programs have for functions of doubles, would
  need a way to declare them, the lowerer to pass a checked range's address, and a leaf call in the JIT, to save
  at most some 3 ns of a string key's 13.4, in the one library with such a function. Left until a second caller
  needs it.
- **Merges and runs of sparse cells in native code** (2026-11-21, Apple M3 Max, against main before it). The
  third step of vector registers, for this caller: `vmax`, `vmin`, `v+`, `v-` and `vandnot`, each byte's unsigned
  maximum and minimum, wrapping sum and difference, and and-not, encoded by hand on both targets, as UMAX, UMIN,
  ADD, SUB and BIC, and PMAXUB, PMINUB, PADDB, PSUBB and PANDN, whose two-operand forms work in a scratch register
  when the result replaces the second operand of one that does not commute; byte equality now goes through the
  same function. `lib/hyperloglog/native.shen` has two functions, and the module now loads `native`:
  `max-bytes!`, a merge of dense registers 16 at a time, and `insert-run`, which puts a run of cells into the
  sparse table, probing as the typed code did, when the table has room for all of them, which the typed code
  checks; it also refills a table that grows. Median of seven alternating runs of the test's `bench`, ns a key:
  from an empty sparse sketch, prehashed 20.3 and 11.4, packed keys 26.8 and 18.4, views, which go in one at a
  time and gain only in growth, 44.1 and 37.3; dense rows unchanged; a merge of dense sketches at precision 14,
  21.8 µs and 0.58. Most of what remains of a sparse insert is probing a table up to three quarters full. On
  x86-64 under Rosetta the suite passes, a merge takes 0.65 µs and a prehashed sparse insert 18.5 ns. The
  fuzzer of code objects, with the five among its seeds, found no crash in 2,000 cases.

## Local Git repositories

- **The library** (2026-11-21, Apple M3 Max). The optional `git` module implements in Shen repository discovery,
  loose and packed objects with offset and reference deltas, the index, versions 2 to 4, refs under `.lock`
  files, Git's config syntax, ignore rules, status, staging, switching with rollback, three-way merges of
  distinct paths, Myers diffs in linear space with Git's hunks, clone and repack. Its adapter is SHA-1 and
  SHA-256 written from FIPS 180-4, zlib, CRC32 and an `lstat` that fills the index's stat fields; it needed
  OpenSSL for the digests before. New files come from `fs.write-new`, a temporary file made with Git's mode
  and renamed without replacement, so they have Git's permissions under any umask. The API is typed, and a
  switch, merge, commit or ref update gives an outcome rather than a raised string. The `shen-git` example is
  a typed program over it. `make test-shen-git` checks a typed client, and the example's repositories,
  patches, packs and modes in both hash formats against Git 2.50.
- **Stat data, packs and delta bases** (2026-11-21, Apple M3 Max, against the first version of the library).
  Status, diff, add and switch read a file again only when its stat data changed or is as recent as the
  index, as Git does; before, they hashed every tracked file, and Git saw every staged file as modified until
  it refreshed its index. Packs stay open on the repository handle, checked by their trailer, where moving
  between two packs read the other one again and hashed it whole, up to 512 MiB. Delta bases are kept by
  offset, up to 16 MiB: reading the 50 versions of a 200 KB file packed with `--depth=50`, chains up to 32
  long, in one process took 32 ms without them and 5 ms with them.
- **Rejected or left out.** Delta compression in repack, which writes full objects: it would make packs
  smaller, but the search for deltas is most of what packing costs, and nothing local needed smaller packs.
  The code points that HFS+ ignores in names, which Git's `core.protectHFS` checks so that a name such as
  `.g` followed by a zero-width joiner and `it` cannot reach `.git` on macOS: the library refuses `.git` in any
  ASCII case and `git~1`, but not those spellings.
- **`export-tree!` through links** (2026-12-02, Apple M3 Max, from an outside review). It made a tree's
  directories with `fs.mkdirs`, which follows a link, so a link the tree itself makes took what goes below it
  out of `Dir`: a link `A` before a directory `a`, which Git's `fsck` accepts, on a disk that ignores case, as
  macOS's does, or a link and a directory of one name, which `fsck` refuses but reading a tree does not; and a
  link already in `Dir` did the same. On macOS such a tree wrote its file into the directory the link named. A
  directory is now made only where nothing is, and anything else there is an error, as a switch refuses a parent
  that is a link; trees are limited to 256 levels and a link's target is checked, as a switch does.
- **Myers' snakes take their box apart once a round** (2026-12-03, Apple M3 Max at load 2.6 to 3.2, against main
  cb1ea42e). `shen-git diff HEAD~200 HEAD` on this repository spent 83% in `snake-forward` and `snake-backward`,
  which matched the box `[L T R Bt Delta VF VB Off]` on each diagonal they tried and built it again to pass on. They
  take it apart once, and `snake-forward-at` and `snake-backward-at` loop over the diagonals with its eight parts as
  arguments: 593 to 610 → 518 to 522 ms, seven runs alternated, the same 67,967 lines of output.
- **The snakes' vectors read without `<-vector`'s tests** (2026-12-03, Apple M3 Max at load 4.5, against main
  19e50e4b). With the box taken apart, the two snake loops were still 80% of `shen-git diff HEAD~300 HEAD`. They read
  and write their vectors with `<-address` and `address->`, without the tests of index 0 and of an element never
  written, which their indices never meet. The search alone over 20,000 lines coded as numbers, one in 37 changed:
  11.4 to 12.5 → 9.5 to 10.0 ms. `shen-git diff HEAD~300 HEAD`, seven runs alternated: 967 to 985 → 846 to 859 ms,
  and 1,110 to 1,119 before the box, the same 126,289 lines of output.
  - **Rejected: the search as a typed module,** `git/myers`, `(typed)` and required by `git`, with the box's eight
    parts as arguments. Its loops ran in registers, but reading the vectors, with `<-vector`'s tests, cost there what
    it costs untyped, and the search alone took 9.4 to 9.6 ms where `numbers` loaded sealed with it, and 14.1 ms, 23%
    more than untyped, where `buffer` had loaded `numbers` unsealed before, as a typed module's calls into a module
    loaded unsealed are not inlined. Its first version tested Delta's parity with `fxremainder` in the loop, which the
    JIT sends to C, and made the whole diff slower, 961 to 983 → 1,026 to 1,043 ms.
- **Each box sheds its shared ends, and one with an empty side needs no search** (2026-12-03, Apple M3 Max at load
  3.5, against main 132910e1). The search tried every diagonal of each round, so a box with no width or no height,
  a file added or deleted whole, took time growing with its square: 1,000 lines 5.9 ms, 2,000 lines 22.5 ms, 4,647
  lines 121 ms. `HEAD~300..HEAD` adds or deletes 524 files, by that rate about 350 ms of the 850. As Git's `xdiff`
  does, `diff-path` now slides over the lines a box's two ends share, and gives a box left with an empty side as a
  run of insertions or deletions: such a file takes no time, and the search over 20,000 lines 9.5 to 10.0 → 9.2 ms.
  `shen-git diff HEAD~300 HEAD`, six runs alternated: 840 to 870 → 420 to 440 ms, the snake loops 80% → 66% of it.
  The output changes in 498 of 126,176 lines, which take another of the diffs of the same length, mostly over blank
  lines and repeated headings: it still changes 106,275 lines, as `git diff --minimal` does, and applied to
  `HEAD~300` it gives `HEAD`'s tree.
- **The search runs over the lines both sides have** (2026-12-03, Apple M3 Max at load 4 to 5, against main
  691c99f9). A line that one side has and the other lacks is changed in every diff of the two, and lengthens the
  search: over the 245 files of `HEAD~300..HEAD` changed on both sides, the sum of D² would fall to 1.3% without
  such lines, and the development log alone, D 6,014 → 561, took 240 of the diff's 430 ms. As Git's `xdiff` does,
  `line-blocks` marks which side has each line's code, searches the kept lines alone, and maps the blocks back,
  every other line changed between the matches: the log's search 239 → 2.7 ms, `src/runtime/jit.c`'s 22 → 1.3.
  `shen-git diff HEAD~300 HEAD`, seven runs alternated: 450 to 460 → 130 ms, the search gone from its profile,
  which reading objects and lines now leads. It is as minimal as before, as no line one side lacks can be in a
  common subsequence: 106,297 lines changed, as `git diff --minimal` changes, and applied to `HEAD~300` it gives
  `HEAD`'s tree. Another of the diffs of the same length shows in 2,212 lines of its 126,000.
- **Packs mapped, not read** (2026-12-03, Apple M3 Max at load 3.4 to 3.5, against main 6de5c002 with its `lib/`
  and runtime). A pack was read whole the first time one of its objects was needed, and every pack index read and
  its SHA-1 checked: of this repository's 32 packs, `status` and the diff of one commit read 12, 23 MB, `log` 17,
  26 MB, and each all 32 indexes, 744 KB. Both are now mapped by `mmap.read`, under a handle that unmaps them once
  nothing reaches them, so that only the pages an object lies in are read, and an index's own checksum is not
  checked, as Git does not when it reads one. The adapter reads mapped bytes through `shen_memory`, new in the C
  API. Ten runs of each command, three rounds alternated: the diff of one commit 36.1 to 36.8 → 27.6 to 28.2 ms,
  `status` 61.0 to 62.2 → 51.3 to 53.4, `log` 28.8 to 30.9 → 20.7 to 22.6, `ls-tree -r` 20.6 to 23.3 → 11.3 to
  13.2, the diff of 300 commits 124 to 127 → 115 to 116, `show` 8 to 10 both. In one process, the diff of one
  commit with a repository opened anew 22.6 → 18.3 ms, and 4.0 with its objects cached: the rest is inflating,
  applying deltas, and the check of each loose object's SHA-1, which a test asks for.
  - **Rejected: packs before loose files.** Each object read looks for a loose file first, by `lstat`: 1,661 of
    them in the diff of 300 commits, which the runtime's profiler put at a third of it; Git looks in its packs
    first. 130 → 126 ms for those 300 commits, and for one commit in one process 22.4 → 23.0: `SHEN_JIT_PROFILE`'s
    samples land where system calls return, and the `lstat`s cost little.
- **The device left out of stat data** (2026-12-03, Apple M3 Max at load 2.0 to 2.6, against main c9205a6a with
  its `lib/`). `unchanged-stat?` compared an entry's device with the file's, which Git does only when built with
  `USE_STDEV`, and it is not by default. This checkout's index recorded device 16777231 and its files gave 16777233,
  as macOS may number a volume anew when it starts, and Git never rewrites an entry whose stat data it finds
  unchanged: each `status` read and hashed 694 of the 855 tracked files, a third of its time in SHA-1. Now 5 are
  opened. Ten runs each, three rounds alternated: `status` 49.6 to 50.9 → 24.2 to 27.1 ms, `diff` of the worktree
  40.4 to 40.7 → 15.1 to 18.3, `diff --cached` 13 to 14 both.
- **Packs searched from their fanout tables** (2026-12-03, Apple M3 Max at load 2.0 to 2.2, against main 95a99e43
  with its `lib/`). Finding an ID in a pack's index searched all its IDs, comparing a byte at a time by `buffer.u8`
  on a slice made for each row tried, and an ID that is in none of this repository's first packs was searched for
  in each. The index's fanout table now bounds the search to the IDs that begin with the same byte, as in Git, and
  IDs compare four bytes at a time where they lie. `log` of 530 commits in one process 10.9 to 11.4 → 8.7 ms; ten
  runs of each command, three rounds alternated: `log` 20.3 to 21.4 → 18.2 to 19.0 ms, the diff of 300 commits 117
  to 120 → 110 to 111, the diff of one commit, `status`, `show` and `ls-tree` level.
  - **Rejected again: packs before loose files,** over the fanout search. `log` in one process 8.45 → 7.6 to 7.8 ms
    and the 300 commits 111 → 107, but `show HEAD~5`, whose objects are loose, 8.3 to 8.5 → 9.7 to 10.1: a read
    that finds its objects loose never opens the 32 indexes. Recent objects are loose until a repack.
- **A resolved path scanned for NUL once** (2026-12-03, Apple M3 Max at load 2.6 to 2.9 with a virtual machine
  taking 140% of a core, against main a016f61c with its `lib/`). `fs.resolve` checked a path with `fs.checked`, again
  in `io.file-path-at` and again once joined, each a copy by `shen-jit.string->bytes` and a scan by
  `io.file-no-nul`, 66 ns for 50 bytes; `io.file-no-nul` was 4.8% of `status` and 3.8% of `log` in one process. It
  now only sizes the path before and after `io.file-path-at`, which scans it and the home directory it joins:
  `fs.resolve` 360 → 200 ns, `fs.join` level; in one process, four rounds alternated, `status` 16.9 to 18.5 → 16.7
  to 17.3 ms and `log` 10.2 to 10.7 → 9.6 to 10.3. Scanning in C instead was the plan, and C already does it:
  `fs.c`'s `read_path` and the FFI's string arguments refuse a NUL. The scan stays in Shen as an absolute path
  resolves without reaching C, the pure checks of a static build have no adapter, and the error is raised, where
  `fs.c` returns it. A scan of the string where it lies, without the copy, would take a declaration typing a string
  as `buffer.storage`, for 15 ns of the 66.
- **`status`: each directory looked at once, kinds from the listing, fewer memos** (2026-12-03, Apple M3 Max at
  load 2.4 to 2.9, against main cf5273eb with its `lib/`). `status` made 3,254 `lstat` calls for 855 tracked files:
  1,288 were `parents-clear?` checking every directory above each file again, and 908 the scan for untracked files
  asking each name's kind. Three changes, each first timed in a copy of `lib/`:
  - A repository's new field `clear` holds a dictionary of the directories looked at while `status` or
    `worktree-changes` reads the worktree, and `[]` otherwise, as a write may change them; the check a patch makes
    of its file again comes after. In one process 14.3 → 12.4 ms.
  - Each ignore match made a dictionary to remember what `**` tried, and this repository's
    `**/.claude/settings.local.json` is tried on every path. A rule now has one only where its pattern has two or
    more runs of stars, as with one each position of the path is tried once from it. 12.4 → 11.5 ms with the first.
  - `fs.entries`, new, gives each name with its kind: `fs.c` keeps a byte of kind for each name from `d_type`, or
    Windows' attributes, 255 where the listing does not say, which Shen looks up by `lstat`. The adapter's ABI is
    2. The scan for untracked files reads kinds so.
  Three rounds alternated, in one process: with the first two 14.2 to 14.7 → 10.7 to 11.0 ms, with all three 13.7
  to 14.9 → 9.6 to 10.0 ms; 3,254 `lstat` calls → about 1,100, where Git makes about one for each tracked file.
  `shen-git` built from each, best of twenty runs, three rounds alternated, with 13 files changed: `status` 28.3 to
  29.3 → 23.7 to 24.0 ms, `diff` of the worktree 33.6 to 34.0 → 32.0 to 32.2, `log` level; Git's `status` 11.4.
  - **Rejected: comparing a pattern with no wildcard as bytes.** Making two strings to compare cost more than the
    match it skips: 14.3 → 14.9 ms.
  - Left: each native call of `fs` first asks the adapter its ABI by a foreign call.

## Benchmark results

Ratios are geometric means of Shen/JIT's time over the other implementation's, so below 1 means Shen/JIT is faster.
Open is the default, with kernel functions sealed and user definitions not; sealed is `shen-jit --seal`. The campaign
and Prolog comparisons used harnesses and recorded data that are not published: `make bench` and
`make bench-independent` are what a reader can run.

### How the comparisons were done

- **The campaign, from 2026-11-01.** We reran the earlier prototype's last complete campaign, recorded 2026-10-27, on its
  own drivers, beside its recorded medians for Shen/Scheme 0.50 on Chez 10.3.0 and for the prototype, both on kernel 42.2.
- **156 timed rows:** 122 canonical kernel cases in one process, compilation outside the timer; 23 warmed `eval`s including
  their compilation; 11 prepared controls, with preparation out of the means. Each Shen/JIT cell is the median of six fresh processes.
- **Sealed covers 155 rows,** as `kernel-yacc` defines `<as>` twice. The recorded Shen/Scheme ran in its normal mode. Results
  are checked: all match the expected values or Shen/Scheme's, apart from six opaque values printed differently.
- **Machine drift is measured,** since the recording cannot be rerun: a saved binary before and after a campaign, then
  Shen/Scheme 0.52 timed each time. A rerun on a busy machine, every row about 1.05 times as long, was not used (2026-11-03).
- **Single rows move with placement.** `vector create (big)` took 0.24 s to 0.43 s with the heap pointer's parity on an Apple
  M3 Max. Identical code took 0.098 s or 0.151 s on a Ryzen 5 5600X. Slower rows are timed alone before anyone acts on them.
- **Before the campaign, 2026-11-01, Apple M3 Max, against Shen/Scheme 0.52.** `make bench`, 79 benchmarks of 2 ms or more, best of
  3: 1.35 (2.38 for the first build with a kernel image, the same day); the realistic compile pipeline 2.0 (4.4) and bytecode VM
  2.2 (6.4). Startup 3.0 ms (3.4) against 188 ms. Kernel test suite 0.46 s (0.83) against 0.78 s.

### Campaign reruns (Apple M3 Max, against the recording)

"Earlier" is the earlier prototype. Each change is described under its own topic.

| Date | Changes since the row before | Open / Scheme | Open / earlier | Sealed / Scheme | Sealed / earlier |
| --- | --- | ---: | ---: | ---: | ---: |
| 2026-11-01 | First full run | 1.24 | 2.33 | - | - |
| 2026-11-01 | Dictionaries, constant operands, sealing, tail-call arguments, registers, quiet handlers | 0.71 | 1.33 | 0.64 | 1.20 |
| 2026-11-02 | First argument and loop slots in registers, collector copies | 0.62 | 1.16 | 0.55 | 1.03 |
| 2026-11-02 | Overrides, Prolog, loading, collector | 0.55 | 1.02 | 0.47 | 0.89 |
| 2026-11-02 | Calls, list literals, patterns, handlers, strings, reals | 0.52 | 0.97 | 0.44 | 0.83 |
| 2026-11-03 | Allocation, open loops, equality, patterns | 0.46 | 0.87 | 0.43 | 0.80 |
| 2026-11-03 | Calls through `fn`, pattern parts, leaves, cons runs | 0.44 | 0.83 | 0.42 | 0.78 |
| 2026-11-03 | Inlining open callees, exact traces, closures, `cn`, `=` | 0.43 | 0.80 | 0.41 | 0.77 |
| 2026-11-03 | List walking; machine about 2% slower | 0.42 | 0.79 | 0.41 | 0.78 |
| 2026-11-03 | Patched branches, loop registers, exit tests; about 3% of it is the machine | 0.39 | 0.74 | 0.38 | 0.72 |
| 2026-11-03 | Type tests leave the value in a register; machine 1.7% slower | 0.40 | 0.75 | 0.39 | 0.73 |
| 2026-11-04 | Prolog variables as immediates, trail unifier, growing in place | 0.38 | 0.70 | 0.37 | 0.69 |
| 2026-11-04 | C function alignment, kernel 43.2, threads, Ctrl-C; machine about 2% faster | 0.37 | 0.70 | 0.37 | 0.69 |

- **Open / Scheme through 2026-11-01, change by change:** 1.24, 1.18, 1.14, 1.00, 0.93, 0.85, 0.79, 0.77, 0.74, 0.72, 0.71.
- **Rows faster than both, open:** 7 on 2026-11-01, 58 and 60 on 2026-11-02, 78, 95, 99 and 105 on 2026-11-03, 127 on 2026-11-04. On
  2026-11-04, 148 against Shen/Scheme and 131 against the earlier prototype open, 147 and 133 sealed.
- **Caught by a rerun, 2026-11-03:** pattern sharing turned a frozen failure continuation into a closure made on every call, so
  the realistic pipelines took 1.15 to 1.22 times as long. Fixed in the lowerer.
- **Threads and Ctrl-C cost nothing the campaign can see, 2026-11-04:** 0.997 open and 1.004 sealed against the rerun before.
- **`kernel-interpreter` is not pinned down, 2026-11-04.** One cold `eval` of about 2 ms read 1.13 and 1.17 on the M3 Max and 1.36
  and 1.38 on a Ryzen 5 5600X VM against the rerun before. Warm, over a million iterations, it reads 1.00 and 1.06.
- **Open / Scheme by group, 2026-11-04:** control flow 0.13, compilation 0.27, Prolog 0.37, equality 0.42, warm calls 0.46, patterns 0.50, data
  0.54, arithmetic 0.61, applications 0.61, prepared applications 0.72.
- **Behind both, open, 2026-11-04:** list patterns with several clauses that match (1.19 and 1.25), a nested list pattern's late mismatch
  (1.21 and 1.08), the recursive list rebuild (1.04 and 1.01), `kernel-interpreter` (1.04 and 1.08).

### Shen/Scheme sealed (2026-11-06, Apple M3 Max, 0.54)

Never run until now: every "Sealed / Scheme" above is against its normal mode. `compile --mode sealed` binds calls within one file, so the 14 files of `tests/bench/suite.shen` were joined into one, with `(factorise +)` set while compiling, and run at 10 times the suite's run counts, 2 rounds of 3 samples, best sample, in alternation, load about 2. Results match on every row. Sealing Shen/Scheme gives 0.92 of its normal time over 95 rows, and it is a compile step with a different program unit, where `--seal` needs neither.

| Group | Rows | Scheme sealed / normal | Shen/JIT open / Scheme sealed | Shen/JIT sealed / Scheme sealed |
| --- | ---: | ---: | ---: | ---: |
| compile pipeline | 3 | 0.93 | 1.16 | 1.08 |
| bytecode VM | 2 | 0.68 | 1.36 | 1.43 |
| data | 22 | 0.92 | 0.47 | 0.47 |
| control flow | 23 | 0.97 | 0.11 | 0.11 |
| Shen compilation | 9 | 0.91 | 0.26 | 0.26 |
| pattern matching | 17 | 0.90 | 0.42 | 0.42 |
| equality | 19 | 0.90 | 0.35 | 0.36 |
| all | 95 | 0.92 | 0.30 | 0.30 |

- **`bytecode VM` is where it gains:** depth 9 610 to 413 ms. It is the only group behind by much once both are sealed.
- **`--seal` made `bytecode VM` slower on the M3, and not on x86-64.** Alone, 10^6 runs at depth 9, best of 7: M3 open 0.552 to 0.566 s and sealed 0.585 to 0.594, at each of 6 shifts by unrelated definitions; Ryzen 5 5600X VM open 0.852 to 0.861 and sealed 0.828 to 0.842. It helps `compile pipeline` on the M3, 68 to 62 ms at depth 5.
  - **What it was not.** The sealed bytecode is the open one less its guards, and in native code the same sequences, with fewer jumps. Self time by function is the same, and sealing `vm.shen` alone gives all of it, so it is in `exec`. 0 to 12 nops before the loop's aligned body, which run only on entry, move neither mode much.
  - **What moved it.** A taken jump added before each `cons` and each `+`, `-` and `*`, the jumps open code has between its inlined bodies, took sealed from about 0.590 to 0.572 and open from about 0.555 to 0.581. That pointed at straight-line code reloading slots it stored a few instructions before, and registers for those removed the gap: see "Two more registers" under Registers and caching.

### Hardware counters on bare metal (2026-11-07, Ryzen 5 5600X, against Shen/Scheme 0.54)

The VM has no counters, so this ran `perf` from a Linux booted from USB, pinned to one core, with Shen/JIT's static build from CI. Per run, median of 3, a nearly empty run subtracted, open:

| | `bytecode VM` depth 9, Shen/JIT | Shen/Scheme | `compile pipeline` depth 7, Shen/JIT | Shen/Scheme |
| --- | ---: | ---: | ---: | ---: |
| Cycles | 3,443 | 4,176 | 67,545 | 66,255 |
| Instructions | 13,034 | 15,263 | 257,341 | 241,063 |
| IPC | 3.79 | 3.66 | 3.81 | 3.64 |
| Loads | 3,611 | 3,812 | 63,426 | 54,027 |
| Stores | 2,144 | 1,086 | 35,962 | 19,542 |
| Branch misses | 6.3 | 8.9 | 150 | 141 |

- **The lower IPC measured in the VM does not hold here:** Shen/JIT's is the higher on both. Mispredicted returns and memory-order flushes, the candidates that reading left, are out: returns almost never mispredict, and store-to-load retries are about 2% of cycles on both. An earlier callgrind count of 334,368 instructions for Shen/Scheme's pipeline run remains unexplained; this count is the one to use.
- **The pipeline's gap, 1.02 where Shen/Scheme's own runs vary by 4.5%, is more work and not stalls:** 7% more instructions, 17% more loads, 84% more stores.
- **Real programs show no such gap.** Cycles over Shen/Scheme's, whole process, median of 5, with test results and inference counts the same: kernel suite 0.25, extension tests 0.14, startup 0.03, THORN set 0.19, L 0.36, schubert 0.30, ec 0.44. These include loading and compiling, so they don't show THORN's search alone.
- **Dead stores: not tried, for that reason.** The stores above are the one lead left on the two rows, but they are synthetic, and removing stores risks the collector. How many are dead was not measured.
- **Where the time goes in those programs,** Shen/JIT with symbols. First-call compilation, by the cycle counter: kernel suite 12.2%, THORN set 7.9%, schubert 6.5%, L 5.4%, ec 3.9%, about 20 microseconds a code object. Installing definitions 0.6% to 3.4%. Loading THORN alone is 24% compilation. The IPC is 2.3 to 2.8, against 3.8 on the two rows, with 1.7 to 4.2 branch misses and 8 to 27 instruction-cache misses per 1,000 instructions and 8% to 17% of cycles in frontend stalls. Samples spread thin: the top function is at most 11% of `ec` (`shen-jit.occurs-in?`) and 19% of L (THORN's `prv`), and samples of cache misses and branch misses follow those of cycles, so they name no hot spot.
- **Not tried: keeping native code in images,** which would remove some of that compilation in short runs. It would make images position-dependent, for at most 4% to 12%.

### x86-64 Linux

A Hyper-V VM with 4 cores of a Ryzen 5 5600X, Ubuntu 20.04, gcc 9.4. Against Shen/Scheme 0.52 run alongside on each machine, six
rounds; on x86-64 both ran in one Debian 13 container, as its Linux binary needs glibc 2.38. Shen/Scheme 0.52 takes 1.05 times
the recorded 0.50's time on the M3 Max. The earlier prototype has no x86-64 numbers.

| Date | M3 Max open, sealed | Ryzen VM open, sealed | Rows ahead on the VM, open, sealed | VM / M3 Max: Shen/Scheme, Shen/JIT |
| --- | ---: | ---: | ---: | ---: |
| 2026-11-03, first | 0.39, - | 0.50, 0.46 | 108, 128 | 1.11, 1.43 |
| 2026-11-03 | 0.38, 0.37 | 0.45, 0.43 | 129, 136 | 1.10, 1.30 |
| 2026-11-03 | 0.38, 0.37 | 0.44, 0.43 | 138, 139 | 1.08, 1.27 |
| 2026-11-04 | 0.36, 0.35 | 0.43, 0.42 | 136, 139 | 1.08, 1.32 |
| 2026-11-04 | 0.36, 0.35 | 0.43, 0.42 | 134, 134 | 1.11, 1.31 |

- **Each change, interleaved on the VM, 2026-11-03, open and sealed:** patched branches 0.931 and 0.999, loop registers 0.988 and
  0.985, exit tests 0.982 and 0.975 (0.954 and 0.972 on the M3 Max, with the realistic pipelines losing 2 to 5%).
- **Behind Shen/Scheme on the VM, open, 2026-11-04:** `tuple create` 1.71, list patterns with several clauses that match 1.48,
  `reverse` 1.41, `closure allocation` 1.31.
- **`trap-error` with an error raised looks 3 to 7 times worse there, from Shen/Scheme's side:** raising takes it 0.65 s on macOS
  against 0.13 s on Linux for the basic row.
- **Those four rows, 2026-11-05, against Shen/Scheme 0.53, the kernel's benchmarks in one process, before and after one allocation area:** `tuple create`
  1.73 to 1.20, `reverse (32 items)` 1.38 to 1.28, `closure allocation` 1.32 to 1.26, `match list (multiple clauses, matching)` 1.47 to 1.47. All rows 0.410 to 0.402.
- **`match list` is measured against an unsound test, 2026-11-05.** Shen/Scheme 0.53 compiles `(= X 5)` to `(eqv? X 5)`, so `(= (* 2.5 2) 5)` through a literal
  is false. Its next commit compiles it to `(kl:= X 5)`. With that emulated by shadowing `eqv?` in user code, `match list` reads 0.26, `literal integer equality (false)` 0.30 and all rows 0.27,
  control loops taking Shen/Scheme about 2.2 ns more a turn; `compile pipeline` 0.85 to 0.89 and `bytecode VM` 0.94 to 0.96. That charges a whole call per test, which an inline sound test would not, so these are bounds.
- **What x86-64 costs, 2026-11-05, Ryzen VM over M3 Max, 103 rows:** Shen/JIT 1.30, Shen/Scheme 1.14. `bytecode VM` 1.48 and 1.12, on Shen/JIT with 78% of its samples in `exec` and 3.1% of its time collecting. Not memory, slots, constant loads
  or padding (each above). `exec` makes real calls, so loop registers would not apply. Counted below.
- **`bytecode VM` counted, 2026-11-05,** per run, by the difference of two run counts: on the M3 Max from `time -l`, and on the Ryzen VM under Valgrind's callgrind in a container, as `perf` is blocked there, with IPC taken at 4.6 GHz.
  | Per run | Instructions, M3 Max | IPC | Instructions, Ryzen VM | Loads, stores | Time | IPC |
  | --- | ---: | ---: | ---: | ---: | ---: | ---: |
  | Shen/JIT | 14,284 | 6.6 | 13,981 | 4,230, 2,018 | 859 ns | 3.5 |
  | Shen/Scheme 0.53 | 20,814 | 7.1 | 17,226 | 4,169, 1,659 | 895 ns | 4.2 |
  - **Instructions explain most of the gap between the machines.** Cycles on the VM over the M3 are 1.83 for Shen/JIT and 1.40 for Shen/Scheme, 1.31 relatively. Shen/Scheme takes 17% fewer instructions on x86-64, and Shen/JIT 2% fewer: about 1.18 of that 1.31. The rest is IPC, with 45% of Shen/JIT's instructions touching memory against 34%.
  - **Shen/JIT is still ahead on the count on both,** 0.69 and 0.81 of Shen/Scheme's instructions.
  - **Not allocation.** Time outside collections stays 816 to 854 ns with a semispace from 512 MB down to the image's floor of about 3 MB, past and within the L3, and the M3 Max reads 554 to 568. A size that fits L2 could not be tried.
  - **Not tried:** registers in loops that make real calls, spilling around them, which `exec` is, and which outnumber loops that call nothing about 2.4 to 1 on the kernel suite. x86-64's memory operands: the next entry.
- **Memory operands, and the moves around CACHE, 2026-11-06,** a Ryzen 5 5600X VM with gcc 9.4, idle, and an Apple M3 Max at load 2 to 3, against the build before. Counted by callgrind, per instruction, on `bytecode VM` and `compile pipeline`, a load and a compare of the same value are only 1% to 3% of what runs, as most values are read again or stored. More goes on moves: a load to R0, a store and a move to CACHE, or CACHE to R0 and back. Now a result goes to CACHE first and is stored from it, `=` with a constant compares where the value is, and a Boolean test reads CACHE. 6 fewer lines.
  - **Counted on the VM:** `bytecode VM` 13,731 to 13,054 instructions and `compile pipeline` 277,984 to 262,089, 0.951 and 0.943, with the same loads and stores, and generated code 1.1% smaller.
  - **Time, alone,** with 0 to 8 definitions compiled first, best of 5 at each. On the VM `compile pipeline` at depths 7 and 5 0.928 and 0.931 (0.91 to 0.97), and `bytecode VM` at depths 9 and 7 1.004 and 1.004. On the M3 1.010 and 1.006, and 0.965 and 0.967. In the suites, best of 5: kernel rows 1.006 and 1.009, port rows 0.993 and 0.993. Workloads never used for tuning, best of 7: 0.93 to 1.00 and 0.89 to 1.00. `numeric equality (integer/fractional)` read 1.26 on the M3 from one low sample, and alone 0.993.
  - **The pipeline moved less with placement.** On the VM at depth 7 it read 156 to 167 ms before, by what compiled first, and now 150 to 153. In the suite it read 1.015, so one placement can hide the gain. NOPs after each loop head are no way to try more placements: they run each turn, and took it to 155 to 235 ms.
  - **That corrects the entry above.** 5% fewer instructions left `bytecode VM` alone on the VM, and 5.7% fewer took 7% from `compile pipeline`, while the M3 reads the other way round. So the count does not predict time here, and how much of the gap between the machines it explains is less sure than the 1.18 there says.
  - **Rejected: a load based on CACHE going straight to it,** `ldr x21, [x21, #5]`. On the VM instructions 0.931 and 0.904 and no better in time, kernel rows 1.004 and port rows 1.001. On the M3 `match list` 1.16 and 1.09 at every placement, flat as NOPs were added where the build before grew with them, against 1.00 for a load to another register and a move. A load from any other base straight to CACHE does not do this. Why is not known.
- **Against Shen/Scheme 0.54, 2026-11-06,** both on kernel 43.4 with user code open, on the Ryzen VM, idle, and an Apple M3 Max at load 2 to 4. Rows are the best of 5 in alternation, and the realistic programs alone are the best of 7.
  | Shen/JIT over Shen/Scheme | Ryzen VM | M3 Max |
  | --- | ---: | ---: |
  | Kernel rows (0.53 before) | 0.348 (0.377) | 0.332 (0.366) |
  | Port rows (0.53 before) | 0.359 (0.413) | 0.367 (0.430) |
  | `compile pipeline` alone, depths 7, 5 and 9 | 1.02, 1.06, 1.01 | 1.02, 1.03, 0.96 |
  | `bytecode VM` alone, depths 9 and 7 | 1.05, 1.04 | 0.88, 0.92 |
  - **The rows gained where Shen/Scheme now pays for a sound `=`.** A test against a numeric literal was `eqv?`, and is now guarded. On the VM its control loops take 1.66 times as long, `literal integer equality (false)` 1.80 and `match list (multiple clauses, matching)` 2.10, which now reads 0.70, where it read 1.47. The M3 reads the same: 1.48, 1.72 and 1.91.
  - **The realistic programs lost their lead.** Its Boolean checks and equality paths gave Shen/Scheme, against the same programs under 0.53 in the same suite, `compile pipeline` 0.83 to 0.87 on the VM and 0.88 and 0.90 on the M3, `bytecode VM` 0.94 and 0.98 on the VM and 0.78 and 0.82 on the M3, `symbol equality (true)` 0.66 to 0.71 and `list membership (last item)` 0.43 to 0.51. On the VM it is now ahead of Shen/JIT on both programs, by 1% to 6%. On the M3 `compile pipeline` is level, and Shen/JIT keeps 8% to 12% on `bytecode VM`. In the suite, the same programs read 1.03 to 1.07 on the VM, and 0.91 to 1.02 on the M3.
  - **Rows still behind, on the VM:** `list equality (early mismatch)` 1.27, `list allocation (three live generations)` 1.19, `allocating recursive call` 1.16, `closure allocation` 1.11. On the M3: `numeric equality (integer/fractional)` 1.12, and four rows at 1.08 to 1.10.
  - **Not measured:** Shen/Scheme with user code sealed, and why these programs differ by machine.
- **`bytecode VM` and `compile pipeline` profiled, 2026-11-06,** to find why Shen/Scheme 0.54 leads them on the VM with more instructions. Valgrind on the VM, by the difference of two run counts and over the last 100 M instructions of a trace, and `sample` on the M3 Max. Valgrind's low addresses save Shen/JIT about 4% of its instructions here, in constant loads.
  | Per run on the VM | `bytecode VM` | Shen/Scheme | `compile pipeline` | Shen/Scheme |
  | --- | ---: | ---: | ---: | ---: |
  | Instructions | 13,056 | 15,223 | 262,096 | 334,368 |
  | Loads, stores | 4,220, 2,012 | 3,660, 1,369 | 67,173, 35,345 | 74,723, 38,056 |
  | Taken branches per 1000 instructions | 74 | 106 | 76 | 111 |
  | Instructions in a straight run | 13.5 | 9.4 | 13.2 | 9.0 |
  | Code touched | 2.9 KB | 24 KB | 17 KB | 35 KB |
  | Stores overwritten unread | 16.6% | 21.9% | 29.8% | 21.5% |
  | IPC, at 4.55 GHz | 3.3 | 4.1 | 3.8 | 5.0 |
  - **Where it goes, instructions on the VM and samples on the M3:** in `bytecode VM`, `exec` 75% and 80%, `env-lookup` 22% and 16%. In `compile pipeline`, `free-vars` 30% and 33%, `union-vars` 15% and 12%, `append` in C 9% and 12%, `normalise` 9% and 8%, `simplify` 9% and 7%, `member?` 6% and 7%, the collector about 2.5%. `append` costs about 211 instructions a call, and its loop is already tight.
  - **Frame traffic is large, and not what costs on Zen 3.** 30% of `exec`'s instructions load or store a slot, and `free-vars` reloads a term's head for each clause, up to five times. Yet a chain through a slot takes 0.22 ns a turn, as through a register, for any base register, and 0.44 ns with the base moved between store and load, a longer loop: the store's value reaches the load with no latency. On the M3 the same chain takes 1.82 ns against 0.27. So the M3 pays for slots and the VM does not, and Shen/JIT still does better on the M3. Fewer slots should not be expected to close the gap on x86-64. **Rejected before:** spare registers as copies of slots, above.
  - **Nor is it the front end, as far as a trace can tell.** Shen/JIT has fewer taken branches and longer runs, and touches less code. Two simple predictors, by address alone, miss about as much on both: 2-bit counters 164 and 156 a run, 4,198 and 4,393, and last targets 0 and 26, 1,908 and 1,735.
  - **Not known:** what holds its IPC down. The VM's guest has no hardware counters, as `/sys/bus/event_source/devices` has no `cpu`, so `perf` would not help whatever `perf_event_paranoid` says. Mispredicted returns and memory-order flushes are candidates that only counters can tell apart.

### Native Windows (2026-11-04)

Windows 10 Pro on the VM's Hyper-V host, all 12 threads of the Ryzen 5 5600X, gcc 16 in MSYS2's UCRT64, against the VM's last rows above:
the same processor, though one is a guest and one the host. No Shen/Scheme beside it.

- **All rows:** 0.961 open (median 0.989), 0.939 sealed (median 0.981). Canonical 0.93, applications 1.10, prepared execution 1.03.
- **Small loops gain:** eight saved registers against six, so four loop registers against two. Many control loops take 0.67 to 0.75 of their time.
- **The loss is a fixed cost per process.** Long rows are level or better (`realistic-vm-9` 1.00, `kernel-n-queens` 0.86). First writes to
  the semispaces cost about 13 ms against 3, without huge pages; a process that does nothing takes 2.3 ms against 0.26.
- **Left as it is:** large pages need a privilege a user must be granted, and a smaller start would trade the one payment for more collections.

### Prolog, against SWI-Prolog and Shen/Scheme (2026-11-04, Apple M3 Max)

Microseconds of CPU time per iteration, best of the rounds, timed inside each process after a warm-up, collection included. SWI-Prolog
10.0.2 with -O, Shen/Scheme 0.52 on kernel 43.1. Each program in Prolog and as `defprolog`; `zebra`'s `.shen` file is Prolog syntax and
`qsort` has no Prolog file, so both are left out. Last recording:

| Program | SWI -O | Shen/Scheme | Shen/JIT | JIT / SWI -O | JIT / Scheme | Peak MB: SWI -O, Scheme, JIT |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| coloring | 216.8 | 151.0 | 104.8 | 0.48 | 0.69 | 9, 64, 71 |
| einstein | 1871.1 | 3302.9 | 805.3 | 0.43 | 0.24 | 8, 63, 71 |
| hamilton | 72.3 | 194.5 | 62.5 | 0.86 | 0.32 | 8, 62, 71 |
| nreverse | 12.3 | 32.3 | 12.2 | 1.00 | 0.38 | 8, 62, 71 |
| queens-8 | 79.9 | 133.8 | 66.1 | 0.83 | 0.49 | 8, 60, 71 |
| subset | 30.2 | 48.3 | 19.5 | 0.65 | 0.40 | 9, 60, 71 |
| tak | 3360.8 | 6063.2 | 1787.2 | 0.53 | 0.29 | 26, 136, 124 |
| Geometric mean | | | | 0.65 | 0.38 | |

- **Geometric means through the day, against SWI -O and Shen/Scheme:** first recording 0.85 and 0.50, inline `lazyderef` 0.72 and 0.42,
  walking two lists in the unifiers 0.71 and 0.42, inline `deref` 0.68 and 0.40, a later closure 0.66 and 0.39, last 0.65 and 0.38.
- **With the occurs check off,** as SWI-Prolog does none: 0.65 of SWI -O and 0.40 of Shen/Scheme with its check off too.
- **A recording at a load average of about 7 read about 10% slower on every row, a control binary included.** It was thrown away, and
  the driver now refuses to record above a load of 3.
- **`tak` is not evidence for runtime changes.** It needs `(prolog-memory 1000000)` on both Shen engines and allocates that per query,
  needlessly, and a kernel hook could fix that.
- **The campaign's Prolog rows, against the recorded Shen/Scheme:** 1.79 on 2026-11-01, 0.73 on 2026-11-02, 0.37 on 2026-11-04.

### Workloads never used for tuning

`make bench-independent`, added 2026-11-03: the kernel's test suite (38 programs), its extension tests, the standard library install (22 files),
the contract examples and startup. They mostly load, compile and typecheck, which the campaign hardly measures. Median wall time of nine
rounds, in ms. Shen/Scheme cannot install the standard library, which defines a name its port already has.

| Machine, date, build | Startup | Kernel tests | Extensions | Stdlib | Contract |
| --- | ---: | ---: | ---: | ---: | ---: |
| M3 Max, build of 2026-11-01, timed 2026-11-03 | 4 | 468 | 32 | 142 | 24 |
| M3 Max, 2026-11-03, with exit tests | 3 | 268 | 20 | 76 | 12 |
| M3 Max, 2026-11-04, Prolog and heap work | 4 | 215 | 21 | 69 | 13 |
| M3 Max, 2026-11-04, kernel 43.2 | 4 | 190 | 20 | 67 | 13 |
| Shen/Scheme, M3 Max, 2026-11-03 | 185 | 969 | 256 | - | - |
| Ryzen VM, 2026-11-04 | 2 | 277 | 23 | 84 | 13 |
| Shen/Scheme 0.52, Ryzen VM, 2026-11-04 | 241 | 1305 | 342 | - | - |
| Windows 10 on the Ryzen, 2026-11-04 | 7 | 309 | 37 | 111 | 21 |
| M3 Max, 2026-11-06, kernel 43.4 | 5 | 193 | 27 | 71 | 14 |
| Shen/Scheme 0.54, M3 Max, 2026-11-06 | 58 | 808 | 156 | - | - |
| Ryzen VM, 2026-11-06, kernel 43.4 | 2 | 274 | 30 | 84 | 14 |
| Shen/Scheme 0.54, Ryzen VM, 2026-11-06 | 70 | 1049 | 200 | - | - |

- **The gains hold outside the benchmarks.** On 2026-11-04 the kernel's test suite takes 0.20 of Shen/Scheme's 964 ms on the M3 Max and 0.21
  on the Ryzen VM, against 0.36 and 0.43 for the campaign.
- **It caught what the campaign could not.** Reserving 1 TiB per semispace on macOS read 1.52 at startup and 1.15 to 1.18 on the short
  workloads, 2026-11-04; the campaign times inside the process. The reservation went to 64 GiB.
- **It shows compile costs.** Open inlining and exact traces (2026-11-03) cost these workloads 3 to 5% of compile time while the benchmarks
  gained: open inlining 1%, the rest most likely the bookkeeping for exact backtraces.
- **THORN rows, added 2026-11-06.** Nothing above runs for long, so these time a prover searching, with its wall-clock limit taken away, on the problems of `tests/thorn.expected` that take it long enough: `set`, `L`, `schubert` and `ec`. The other three take little more than loading it, which is 42 ms on the M3 Max and 48 ms on the Ryzen VM. Median of nine rounds, in ms, at the build of that date: M3 Max 268, 217, 212 and 268, Ryzen VM 334, 293, 273 and 347. Each binary makes its own executable with the standard library, and each run is checked against that file. Not quite never used for tuning: profiling THORN is how `get-time`'s interning was found. Against Shen/Scheme 0.54, the same day, median of nine: on the M3 0.22, 0.38, 0.32 and 0.47, and on the VM 0.20, 0.38, 0.32 and 0.47. Loading THORN takes it 190 and 244 ms; less that on both sides, 0.23, 0.46, 0.37 and 0.61, and 0.20, 0.47, 0.37 and 0.60.
