# JIT compilation, calls, registers and code layout

[Development log](../development-log.md) · [Terms and machines](../development-log.md#terms-used-throughout)

Lowering rules, the collector and the kernel port have their own sections.

## Engine decisions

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

## Calls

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

## Sealing and inlining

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

## Registers and caching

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

## Branch shapes and code placement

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

## Constants and arithmetic

- **Constant operands** (2026-11-01, M3 Max, campaign). A literal is no longer copied to a slot and read back.
  Timed rows 12% faster on average, control loops 30-50%; 1.14 to 1.00 times Shen/Scheme.
- **Fixnum immediates** (2026-11-02, M3 Max, A/B). In `+`, `-`, `*`, comparisons, and constant indices below 4096
  in `<-address` and `address->`. About 50 lines. Canonical 0.977.
- **Mixed arithmetic before the dispatcher** (2026-11-02, M3 Max). Native code allocates the real and calls a
  helper that only computes. 4.9-5.3 to 2.8-3.1 ns (earlier prototype 1.96). **Not done:** inline floats, which
  would need floating-point registers in every prologue.

## Equality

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

## Allocation, lists, vectors and strings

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

## Errors and handlers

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

## Compile time and code memory

- **Reuse successful liveness walks** (2026-12-14, busy Apple M5,
  macOS arm64, against bd593ee). Cache one group of 32 slot bits
  per bytecode offset for the duration of a compilation. This costs
  seven more bytes per bytecode word. Record new marks at the other
  end of the work stack to undo them on failure. The native tests
  exercise rollback and slots 3 and 35 at a shared return, switching
  back to slot 3, a loop, a handler read and a 256-instruction tail.
  A temporary build compared every decision with a fresh walk from
  bd593ee while building the standard library and running all 35 THORN
  queries. The decisions agreed. Repeating the comparison during the
  expanded native suite gave 325 passes and no disagreement.

  Eight alternating pairs with stlib from the kernel THORN directory,
  loading tests/thorn-setup.shen and printing get-time run. Median
  CPU to that point went from 37.50 to 34.88 ms, process instructions
  from 478.71 to 460.93 million and peak RSS from 40.35 to 40.19 MB.
  Including Problems/schubert.shen gave 185.81 to 184.73 ms, 2860.96
  to 2838.27 million instructions and 50.68 to 50.46 MB. The small
  whole-proof timing difference is within noise.

  Four alternating rounds of the independent workloads with
  /usr/bin/time -l, median process instructions in millions. Kernel
  tests went from 2452 to 2407, extensions 321 to 309 and contracts
  190 to 184. THORN Set, L, Schubert and EC went from 3160, 2960,
  2861 and 3502 to 3126, 2953, 2837 and 3462. The largest median
  peak RSS increase was 0.13 MB at startup.

**Identical definitions and native code reuse** (2026-12-14).
Tried three changes in disposable builds on an M3 Max running macOS
and a Ryzen 5 5600X running Linux in Hyper-V, against the runtime with
constant-slot skipping and the fixed-address guest stack. Five shuffled
runs per case, comparing median process CPU and peak RSS.

- Reusing the previous code object under a fresh closure cut installed
  constants from 132,394 to 12,402 after 30,000 identical installations
  of a caller with an inline guard. But retaining the previous inline
  body changes the result of comparing it by identity with the new
  one. Excluding inline bodies removed the gain for that caller.
- Reusing just the native entry after promotion kept the new inline
  body and the old slot count. Compared name, arity, frame, packed
  instructions and each constant by identity, excluding nested code.
  The same workload compiled 259 bodies instead of 30,258. CPU went
  from 196 to 82 ms on arm64 and 278 to 119 on the Ryzen. Peak RSS
  went from 70 to 44 MiB and 73 to 44 MiB. Changing the constant
  each time left the number of bodies unchanged.
- Reinstalling an identical tail-recursive definition three times and
  calling it each time exposed the cost of the old self-call patch.
  Redefinition sends that jump through the function cell. Reusing
  the patched body took 40 instead of 25 ms on arm64 and 66 instead
  of 21 on the Ryzen for 30 million steps. Excluding all code with
  call or tail-call instructions brought the loop back to 25 and 21 ms.
  Reloading a file of 100 simple additions and calling them all 100
  times took 63 → 46 and 74.6 → 57.8 ms with this restriction.

Leave reuse experimental. Even the restricted trial retained the same
3,199 KiB of program objects and 22,370 constant slots in the file test.
It warrants checking on real reloads, including callers with inline
guards, source locations and saved images, before adding a second
definition comparison to the loader. None of these trials reclaims a
changed definition still reachable from an old closure or a running frame.

**Sharing constants and bytecode on identical reloads** (2026-12-14).
Compared the fixed-address stack runtime with three disposable builds on
an M3 Max running macOS and a Ryzen 5 5600X running Linux in Hyper-V.
The loader compared the incoming definition with the current binding
after checking and packing the instructions. It required the same name,
arity, frame, packed bytes and constant values by identity. It excluded
nested code, guest calls, inline marks and inline guard tests. No cache
or search through older definitions.

The first build reused only the native entry. The second also gave back
the temporary constant range and used the previous definition's permanent
slots and packed bytecode. Each install still made a fresh closure and
went through normal redefinition. A distinct inline body got its own code
header. With the same inline value, including two absent bodies, the new
closure could point to the previous code object. The third build allowed
matching callers to share data while compiling fresh native code for them.

Median process CPU in milliseconds over seven shuffled runs. The triples
give baseline, native entry alone and entry with shared data.

| Workload | M3 Max | Ryzen |
| --- | ---: | ---: |
| 100 reloads of 100 additions, calling all after each load | 61.8 / 46.1 / 43.8 | 74.9 / 57.8 / 55.8 |
| Same, alternating a change to 10 additions | 61.0 / 48.1 / 46.7 | 76.2 / 61.2 / 59.5 |
| 30,000 installs and calls of `(+ (* (+ (* X 9) 4) 6) 2)` via eval-kl | 185 / 67 / 65 | 244 / 90 / 86 |
| 30,000 direct installs of addition without an inline body | 64.8 / 16.5 / 13.6 | 75.1 / 19.8 / 16.2 |
| 30,000 additions changing the constant every time | 89.6 / 90.5 / 90.9 | 114 / 115 / 115 |
| 30 million tail steps after three identical installs | 24.3 / 24.2 / 24.2 | 20.8 / 20.4 / 20.5 |

Retained counts after explicit trim agreed across machines. Native reuse
alone left the baseline counts. Sharing data gave the following totals,
including startup.

| Workload | Constant slots | Program objects (KiB) |
| --- | ---: | ---: |
| Identical file | 22,370 → 12,505 | 3,199 → 3,044 |
| Ten changes per load | 22,372 → 13,462 | 3,199 → 3,060 |
| Arithmetic via eval-kl | 132,356 → 12,404 | 6,084 → 4,912 |
| Direct installs | 42,270 → 12,403 | 4,444 → 1,631 |

For the identical file, compiled bodies fell from 10,258 to 358 and
the saved image from 3,972,216 to 3,774,332 bytes. For the arithmetic
case peak RSS fell from 72.7 to 41.7 MiB on arm64 and 74.5 to 41.6 MiB
on the Ryzen. Old closures and distinct inline lists still accumulate.

Reloading the first 22 definitions of `tests/bench/numeric.shen` through
`spectral` 100 times and calling `mat.at` and `mand.iter` saved only
5 KiB of program objects and 198 slots. Sharing data for callers too
saved 88 KiB and 3,038 slots against baseline, with little change in CPU
or peak RSS. Changing every constant saved nothing. The macOS kernel,
typed, Datalog load and closed depends build medians were within 2% of
baseline after warmup. Small differences under load are inconclusive.

Both data-sharing trials passed all 1,402 KLambda cases under GC stress
on both machines. Checked distinct closures, inline bodies and strings,
old closures across a changed definition, nested functions, a caller
after its callee changed, error backtraces, image reload and a closed
executable built from a saved image. The narrower version looks useful
for repeated installation of unchanged definitions. It leaves general
reclamation of obsolete definitions open.

**Adopt restricted reuse on reinstall** (2026-12-14). Took the second
variant above, with an explicit exclusion for `shen-jit.apply`, which
also calls guest code. The loader keeps the previous definition as a
candidate only while loading a single top-level definition. A match
shares its permanent constant range and bytecode. When the inline body
differs, promotion copies that body and the new code header before the
loader attaches the existing native entry. Ordinary installation still
creates a closure and invalidates callers.

Compared with the same baseline on the M3 Max and Ryzen 5 5600X above,
using the same seven shuffled runs per workload. Median CPU milliseconds:

| Workload | M3 Max | Ryzen |
| --- | ---: | ---: |
| Identical file | 61.3 → 44.6 | 74.7 → 55.9 |
| Ten changes per load | 61.4 → 46.0 | 75.0 → 57.7 |
| Arithmetic via eval-kl | 183.5 → 64.7 | 246.3 → 86.0 |
| Direct installs | 63.5 → 13.7 | 75.5 → 16.0 |
| Changing every constant | 88.7 → 88.9 | 115.1 → 115.3 |
| Tail recursion | 24.1 → 24.1 | 22.0 → 21.4 |

The retained slot counts and program object sizes matched the trial.
The arithmetic case used 41.7 MiB peak RSS on each machine, down from
72.7 and 74.4 MiB. The numeric source reload stayed close to baseline
at 53.9 → 54.7 and 70.0 → 69.7 ms. Both machines passed the new JIT
checks under GC stress and all 1,402 KLambda cases with a collection
before every allocation.

**Backtrace data and patches owned by each body** (2026-12-14).
Compared with the global call-site table and patch array on an M3 Max running macOS and a Ryzen 5 5600X
running Linux in Hyper-V. Temporary expressions and installed definitions
have different lifetimes. An `eval-kl` of `(+ (inc N) 1)` with an open
`inc` makes a temporary caller with an inline guard. After 30,000 such
expressions and an exit collection, the old arm64 runtime had freed
30,001 native bodies but still held 32,348 return addresses and 60,000
words of inlining chains. Dropping patches searched 113 million entries.
Repeatedly replacing an installed function calling the same `inc` instead
kept every version in program space. Redefining the caller 20,000 times
searched 200 million patch entries, almost all for the callee.

Keep the sites, patches and chain cells in one allocation per native body.
A site links into a bucket by return address and a patch by function cell.
Links point back to the pointer that refers to them, so freeing a body
unlinks only its own records. Redefinition unlinks a patch once it fires.
The collector walks only movable code. The compiler reuses a scratch array
for the current body's chains. Counters in separate builds on both machines
found 740 sites, one patch and room for 256 scratch words after either
50 or 30,000 temporary expressions.

Median CPU milliseconds from seven shuffled runs after warmup. Each
workload checked its result. The closed build also ran the reach query
with both executables and compared the reports.

| Workload | arm64 | Ryzen |
| --- | ---: | ---: |
| 30,000 temporary expressions with an inline guard | 206 → 174 | 318 → 252 |
| 30,000 with an ordinary call | 99 → 97 | 143 → 140 |
| 20,000 replacements of a caller with an inline guard | 203 → 128 | 298 → 189 |
| 20,000 replacements of a self-recursive function | 90 → 90 | 129 → 130 |
| Kernel suite | 162 → 162 | 221 → 221 |
| Load Datalog | 65 → 65 | 82 → 81 |
| Typed suite | 65 → 64 | 85 → 85 |
| Build closed `depends` | 126 → 125 | 160 → 161 |

In two runs per binary in opposite orders, 300,000 temporary expressions
with an inline guard took 2.10 → 1.65 s CPU on arm64 and 3.17 → 2.40 s
on the Ryzen. Peak RSS averaged 52.0 → 49.5 MiB and 51.6 → 45.5 MiB.
There is a cost to keeping the links with the body. In the self-recursive
case each replacement fires the old patch but keeps the installed body
and its record. Peak RSS rose 1.6 MiB and 1.3 MiB. The typed suite also
rose 1.8 MiB on the Ryzen. The advantage is in repeated evaluation and
in avoiding scans of unrelated patches.

**Sharing conditional primitive calls and allocation retries** (2026-12-14).
A closed build of `depends` emitted 12,374 primitive slow paths outside inlined
bodies and 2,174 allocation retries. Many repeated the same call into C, heap
pointer reload and error check. Two stubs now do this work. The cache register
holds the continuation across C. The caller already restores the register from
the frame when it is live, since a collection may have moved the value.

Against 93128e26, using the same image on an M3 Max running macOS. The x86-64
build ran under Rosetta, so its timings include translation. Medians of nine
shuffled runs after warmup. Timers around the phases of `compile_code` measure
elapsed time in the JIT. Code size sums all functions generated during the run,
including any later freed. Address placement affects arm64 instruction sizes.

| Workload | arm64 JIT (ms) | arm64 code (KiB) | x86-64 JIT (ms) | x86-64 code (KiB) |
| --- | ---: | ---: | ---: | ---: |
| Load Datalog | 11.15 → 10.83 | 1578 → 1429 | 38.87 → 38.13 | 1750 → 1623 |
| Typed suite | 21.95 → 21.23 | 3664 → 3168 | 86.61 → 85.18 | 3770 → 3504 |
| Build closed `depends` | 23.03 → 22.59 | 3294 → 2921 | 82.65 → 80.57 | 3440 → 3246 |

Without timers the closed build took 130 → 129 ms CPU on arm64 and 492 → 482 ms
under Rosetta. Across three rounds of independent arm64 workloads the kernel
suite took 166 → 170 ms, the standard library install stayed at 52 ms and
the four THORN problems ranged from 3% faster to 1% slower.

Sharing unconditional calls as well made loading Datalog with
`SHEN_JIT_SLOW_PRIMS=1` take 376 → 494 ms CPU on arm64 and 839 → 1152 ms under
Rosetta. Keeping those calls local brought it back to 384 and 816 ms.
Inlined bodies keep their call sites for backtraces. Other trials deferred
restart labels until needed, bypassed the cache for immediate returns or sent
general structural equality to C. None consistently improved both builds
enough to justify more compiler state or losing the string and pair loops.


**Native x86-64 and the kernel suite** (2026-12-14). Compared the shared stubs
with 93128e26 on Linux on a Ryzen 5 5600X in a Hyper-V VM. Each runtime
loaded the same image. Medians after warmup, ten runs per binary for each
column, twenty for the kernel JIT and code columns and 48 for kernel wall
time. The wall clock runs used binaries without JIT timers.

| Workload | JIT (ms) | Generated code (KiB) | Wall time (ms) |
| --- | ---: | ---: | ---: |
| Load Datalog | 15.16 → 14.60 | 1951 → 1747 | 82.12 → 82.15 |
| Typed suite | 31.17 → 30.00 | 4214 → 3789 | 85.92 → 85.32 |
| Build closed `depends` | 30.08 → 29.29 | 3798 → 3488 | 161.60 → 161.04 |
| Kernel suite | 41.24 → 40.42 | 5414 → 5079 | 222.97 → 221.90 |

The earlier 2% kernel slowdown on the M3 Max did not repeat. With two
binaries, reversing every other rotation in `tests/bench/independent.py`
always put the baseline first. The driver now rotates once per round.
Ten rounds took 168 → 166 ms on macOS. A separate test ran 24 blocks
of four fresh processes per machine, randomly choosing ABBA or BAAB
for each block. Every kernel run passed all 154 checks. Median wall
time on the M3 Max was 172.15 → 172.34 ms. Comparing total times within
each block, the median change was −0.08% on arm64 and −0.46% on the
Ryzen. Approximate 95% bootstrap intervals from 5,000 resamples of
whole blocks were −0.79% to +1.03% and −0.77% to −0.23% respectively.
Of the 2,024 ways to pick three baseline-first arm64 pairs, 23% gave
a slowdown of at least 2% when comparing the two medians.

With `SHEN_JIT_SLOW_PRIMS=1` the Ryzen took 2.8% longer to load Datalog
in two trials. In the second, 18 pairs at the default 32-byte C function
alignment took 549 → 564 ms. With 64-byte alignment the same test took
550 → 551 ms, with a median block change of +0.64% (−0.33% to +2.02%).
This suggests sensitivity to layout. The normal load showed no such
slowdown. Keep the default alignment.

- **Where compilation time goes** (2026-12-13, M3 Max on macOS and Ryzen 5 5600X on Linux).
  In one instrumented closed build of `depends`, analysis and instruction emission took
  13.5 and 21.6 ms. SLJIT generated code in 3.5 and 4.5 ms, including 0.84 and 1.01 ms
  for 2,613 executable allocations. The default 64 KiB allocator needed only 53 and 55 chunks.
  Separate uninstrumented trials held the image fixed across runtime variants based on
  ee56fb41. Median process CPU over nine shuffled runs went from 125.8 to 126.8 ms
  and 158.7 to 155.7 ms with 1 MiB chunks. Neither 256 KiB chunks nor skipping zeroing
  of five scratch arrays gave a consistent improvement. Combining the arrays in one
  allocation helped 20,000 redefinitions through `eval-kl` (57.3 to 53.8 ms and
  80.2 to 77.5 ms), but saved barely 1 ms on each build. Combining register and call
  scans and counting labels alongside instructions saved under 1 ms on each build
  and on loading Datalog (eleven runs). Keep the simpler separate passes and allocations.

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
- **One walk for calls and loops** (2026-12-11, macOS arm64, against c25f5948). The entry check,
  loop alignment, register homes and cached memory now use the same scan of the instructions.
  An explicit `loop` and a self tail call still differ. In particular, copying the arguments of a
  self tail call can replace a buffer even when no store names its slot.
  Over eight alternating loads, time inside `compile_code` fell from 22.9 to 21.9 ms for `http/server`,
  11.7 to 10.9 for `datalog`, 23.7 to 22.4 for `git` and 30.1 to 28.5 for `http/server`, `datalog`,
  `regex`, `fs` and `json` together. Without instrumentation all 98 benchmark results agreed.
  The 66 timed rows gave geometric mean ratios of 1.00 and 0.99 in two rounds. The independent
  kernel suite took 174 ms either way and THORN ratios were 0.99 to 1.02. Kept for the simpler
  compiler, 39 lines shorter.

## Prolog and byte-buffer primitives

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

## Not tried yet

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

**Reuse identical self loops** (2026-12-14). The earlier trial reused a
jump that redefinition had redirected through the function cell.
When both closures have the same code object, keep its jumps direct
and its patches linked until the code actually changes. Exclude loops
that read the running procedure, change inline body or call any other
guest code. The tests call old closures after a real change and check a
handwritten loop that returns the procedure in slot 1.

The first version cost 88.3 → 91.9 ms on the Ryzen for 300,000 direct
installs of an unchanged leaf, median of 31 shuffled pairs. Checking
slot use only after matching a loop and checking code identity only
when patching did not recover that time. Dropped both trials. Instead
retain the lengths already checked in the loader, skip both closure
scans without nested code and pack after the words in the instruction
buffer, saving a separate allocation. The final control took
88.2 → 85.8 ms on the Ryzen and 74.9 → 61.3 ms on the Mac.

Compared with leaf reuse alone. Median process CPU in milliseconds,
eleven shuffled pairs on each machine, including startup and exit.

| Workload | M3 Max, macOS | Ryzen 5 5600X, Linux VM |
| --- | ---: | ---: |
| Install and call an identical countdown 30,000 times | 143.4 → 57.7 | 186.7 → 74.1 |
| Three installs then 30 million tail calls | 25.1 → 25.1 | 20.6 → 20.2 |
| Change the constant every time | 91.9 → 91.5 | 115.5 → 114.1 |
| Reload numeric source 100 times | 58.1 → 56.2 | 69.7 → 66.2 |

The countdown compiled 249 bodies including startup, down from 30,248.
It kept 12,410 constant slots instead of 72,316. Peak RSS fell from
58.9 to 38.2 MiB on arm64 and 59.4 to 38.8 MiB on x86-64. Numeric
reloads compiled 301 bodies instead of 400. An apparent slowdown on
the short deep-stack control disappeared over 51 further pairs on the
Mac (8.73 → 8.71 ms).
