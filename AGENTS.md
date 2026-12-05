# Working on Shen/JIT

Notes for contributors and agents. [The guide](docs/guide.md) covers how to install, use and build Shen/JIT, and
[docs/design.md](docs/design.md) how it works. If `AGENTS.local.md` exists, read it too: it holds a
checkout's own workflow, and git ignores it.

## Names

- This project is Shen/JIT: `shen-jit` in code, commands and file names.
- Bare "JIT" means this project's compiler, `src/runtime/jit.c`.

## Layout

| Path | Contents |
| --- | --- |
| `src/runtime/` | The C runtime: values and objects, collector, image, primitives, reader, loader, closed programs, JIT, profiler, and the executable (`main.c`) |
| `src/aot/` | The ahead-of-time compiler, `emit.c`, which writes C from bytecode, and the runtime that C links against in place of the JIT ([docs/aot.md](docs/aot.md)) |
| `src/lowerer/` | The lowerer, `lower.shen` and the files its header lists, and the stage 0 tools; see [src/lowerer/README.md](src/lowerer/README.md) |
| `src/port/` | Port code: overrides, the `shen-jit.*` functions, the `defstruct` source extension and the module loader |
| `docs/` | The guide's source, and how it works |
| `site/` | What renders the guide: pandoc's template and a filter |
| `include/` | `shen.h`, for C written for Shen |
| `lib/` | Libraries that are not in the default image, loaded on request as modules, each described by a `.shenmod` file beside it ([docs/modules.md](docs/modules.md)): `native.shen`, native code written by hand and the rules bytecode is checked against, `ffi.shen`, calling C, and `memory.shen`, `mmap.shen`, `sqlite.shen` and `socket.shen` over it, `handle.shen`, which releases memory once nothing reaches it, `datalog.shen`, relations and recursive rules, and `bytes.shen`, scans and conversions of byte ranges, over `native.shen`, `buffer.shen`, with `buffer-view.shen`, its struct, `buffer-typed.shen`, its typed checks, and `buffer/contracts.shen`, conditions on it for `refine`, and `cursor.shen`, views over bytes, `layout.shen`, binary layouts over those, `codec/`, binary records over those, which `refine` checks where buffer's contracts are asked for, `grammar.shen`, parsers over those, I/O over those (`io/`, `frame.shen`, `deadline.shen` and `clock.shen`), with its results from `result.shen` and optional values from `option.shen`, networking over `layout.shen` and `grammar.shen` (`net/`), HTTP/1.1 over I/O (`http/`), `json.shen`, `parallel.shen`, a map over isolates, `numbers.shen`, fixnum and float types for typed code, `floats.shen`, arrays of doubles over it, `word.shen`, 64-bit words for it, `words.shen`, arrays of them, `bignum.shen`, bignums over GMP, `smt.shen`, formulas over the integers, with `smt-proof.shen`, the check of its proofs, `refine.shen`, conditions on what typed code is given, with `refine-walk.shen`, its walk of the code, and `refine-prove.shen`, what it asks of `smt`, `prop.shen`, property tests that shrink by their choices, with `prop/smt.shen`, inputs drawn from formulas, `egraph.shen`, e-graphs and equality saturation, with `egraph/smt.shen`, rules checked over `smt`, `regex/`, linear-time regular expressions (SRE, RE2-style strings, typed constructors, immutable bounded DFA + PikeVM), `hyperloglog/`, distinct counts over those, and `git/`, local Git repositories over `fs.shen` and `layout.shen` |
| `tools/` | Scripts: `stlib.shen` writes the executable of `make stlib`, `ci-deps.sh` fetches the kernel, the earlier release that builds this one, Shen/Scheme and CI's pandoc, `package.sh` makes a release archive, `release-notes.sh` prints a version's section of the changelog, `tree-sitter-deps.sh` fetches the pinned Tree-sitter runtime and C grammar, `tree-sitter-c.sh` builds them once into `build/tree-sitter-c` for `check-roots` and `change-map`, `hyperloglog-calibrate.c` generates the HyperLogLog++ bias table, `check-docs.py` checks documentation links, anchors and page registration, `guide-index.py` builds the guide's search index, `scan-bytecode.shen` scans bytecode CFG loop cycles and calls over Datalog, `check-opt.shen` checks raise- and overflow-aware rewrites and bounds over `smt`, `check-roots.shen`, with `check-roots.sh` and `check-roots-known.txt`, flags values from the heap held across a call that may collect in `src/runtime`'s C and in the C over `include/shen.h`, `change-map.shen`, with `change-map-gather.shen`, which gathers what it reads, `change-map-typed.shen`, which lowers a side's typed code for it, and the page `change-map.html`, shows what a change did to the Shen code and the C, and how it connects: each definition it adds, removes or changes, what that calls, the data it touches and what calls it, and the links between areas it makes or breaks, `change-history.shen` serves the repository's history with the change map of what is picked, `aot-build.sh` builds an executable or Wasm module ahead of time from a slice Yggdrasil shook, over `aot-slice.shen`, which lowers the slice, and `run-wasi.mjs` runs such a module under Node, and `buffer-parsers.shen`, `frame-echo.shen`, `http-echo.shen`, `http-head-capture.shen`, `fs-copy.shen`, `process-filter.shen`, `curl-fetch.shen`, `udp-echo.shen` and `tcp-echo.shen` are small examples over the libraries |
| `example-apps/` | Runnable applications built over the public libraries, each with its own README and independent test: `sqlite-http` over HTTP and SQLite, `depends` over Datalog, `source-facts`, C source facts from Tree-sitter, `source-deps`, those facts in Datalog, and `shen-git`, a Git client over `git` |
| `assets/` | The logos and icons |
| `tests/` | Unit tests, `eval-kl` cases, CLI tests and benchmark drivers |
| `contract/` | The contract examples, and Shen/Scheme's results for them |
| `vendor/` | SLJIT and xxHash, each with its license and an `UPSTREAM.md` naming the imported revision |

`lib/curl.shen` is another optional library, with `lib/curl.c` as its callback adapter over the public
C API. `make curl` builds it; `lib/build-curl.sh` also builds it from a binary release's sources.
`lib/fs.shen` adds paths, metadata, bounded traversal, temporary files and replacement over the I/O
library. `make fs` builds its platform-layout adapter, `lib/fs.c`, with only the system C library.

`lib/process/` adds child processes, bounded pipe I/O and pipelines.
`make process` builds their adapter; `make test-process` needs a C compiler and Python 3. Static Linux
runs the pure checks and skips native work before compiling adapters or starting child fixtures.

`lib/tree-sitter.shen` adds complete-input syntax snapshots and bounded structural query captures.
`make tree-sitter` builds its adapter against Tree-sitter >= 0.25. `make deps-tree-sitter` fetches
the pinned runtime/C grammar for tests; loading or testing never downloads them implicitly.

`make git` builds the POSIX adapter for the `git` library in `lib/git/`: SHA-1, SHA-256, zlib, CRC32
and index stat data, with zlib from `pkg-config` or `-lz`. `make shen-git` builds the example client
in `example-apps/shen-git/`. `make test-shen-git` checks a typed client of the library and the
client's repositories against Git; it needs a C compiler, zlib's headers, Git 2.29 or newer and
Python 3.8 or newer, and skips, saying why, without one of them, on a static build or on Windows.

## Priorities

- Shen/JIT must perform well, but stay small and simple. A speed-up that needs a lot of new machinery for
  little gain is not worth it: say so, and record it in the development log instead.
- A speed-up of the code people actually run weighs far more than one that moves a synthetic benchmark. A gain
  seen only in a benchmark is rarely worth any code.
- Niklaus Wirth's rule applies: "Generate good code for the frequent case; don't optimize the exceptional case."
  A pathological case must work correctly, but it doesn't need to be fast, and it doesn't get complexity or size.
- Libraries outside the default image go in `lib/`, and scripts in `tools/`.
- Keep handwritten datatype rules with the module that provides their API. Use a distinct name
  when modules share a namespace, such as `io.file.t` or `http.request.t`, since a second
  definition under the same name replaces the first. Each library outcome family has its own datatype. Typed structs and
  members declared with `struct.union` have separate generated datatypes.
- The standard library (stlib) stays out of the default image: `make stlib` builds an executable with it,
  from the kernel's `klambda/stlib.kl`.

## Git

A commit message says what changed and what it measured.

## Building

- `make deps` fetches the kernel release and the earlier release of Shen/JIT that builds this one into `.deps/`,
  checked by hash. The kernel archive includes precompiled KLambda. A file `local.mk`, which git ignores, can
  set other paths: the guide lists the variables.
- Shen/Scheme can be the host too, with `BOOTSTRAP`, and must keep making the same generated files, which CI's `shen-scheme-host` job checks. The host need not move with each release: move it in `tools/ci-deps.sh` only when the lowerer needs what a newer one has.
- `make guide` needs pandoc, and so do `make dist` and `make test-linux`, as a source tarball carries the guide rendered.
- `make` misses an edit made in the same second as the last build, since their times tie: any source file, not only
  the lowerer's. After scripted edits, `sleep 1; touch FILE` before rebuilding.

## Testing

Run what the change can break, and nothing more: CI runs everything on every push.

| What changed | What to run |
| --- | --- |
| The runtime, the JIT, the lowerer, the port, `vendor/` or the generated files | `make test-core` (about 20 s) |
| C in `src/runtime` that allocates, or holds a heap value or a new symbol across a call, or C over `include/shen.h` that holds a `shen_value` across one | Also `make check-roots` (seconds; needs `make deps-tree-sitter` once; `test-tree-sitter` runs it too): a new flag is a value read after a call that may collect without a root; root it, or list it with its reason in `tools/check-roots-known.txt` |
| `src/aot/`, `tools/aot-*`, or what an AOT executable links of `src/runtime`: `heap.c`, `objects.c`, `program.c`, `dict.c`, `prims.c` | `make test-aot`; its Wasm cases need a WASI compiler and wasmtime or Node 24 ([docs/aot.md](docs/aot.md#wasm-toolchains)) |
| `src/runtime/closed.c`, or what it reads: the instructions, or a primitive that takes a name | `make test-closed` |
| The C API (`include/shen.h`, `src/runtime/ffi.c`), images or isolates, which libraries and their adapters use too | `make test-core test-libs` |
| `lib/native.shen` | `make test-native test-datalog test-bytes test-hyperloglog test-prop`, whose oracles run `bytes`' native routines |
| `lib/numbers.shen`, which `buffer`, `memory` and `socket` require | `make test-typed test-libs` |
| `lib/floats.shen`, `lib/word.shen`, `lib/words.shen` | `make test-typed`, and `make test-prop` for `word` |
| `lib/bignum.shen`, `lib/bignum-typed.shen` | `make test-bignum` |
| `lib/smt*.shen`, `lib/refine*.shen`, `lib/buffer/contracts.shen` | `make test-smt` |
| `lib/prop.shen`, `lib/prop/smt.shen` | `make test-prop test-typed`, whose compiler test generates with `prop` |
| `lib/egraph.shen`, `lib/egraph/smt.shen` | `make test-egraph` |
| `lib/regex.shenmod`, `lib/regex/*.shen` | `make test-regex` |
| `lib/codec.shenmod`, `lib/codec/*.shen` | `make test-codec` |
| `lib/ffi.shen` | `make test-ffi test-libs` |
| A library others load: `buffer`, `bytes`, `result`, `io`, `io/file`, `grammar`, `json`, `memory`, `socket`, `deadline`, `clock` or `fs` | `make test-libs` (about 80 s) |
| `datalog`, `http`, `http/*`, `process`, `process/io`, `tree-sitter`, `curl`, `parallel`, `hyperloglog` | `make test-datalog`, `test-http`, `test-process`, `test-tree-sitter`, `test-curl`, `test-parallel`, `test-hyperloglog` (and `test-prop` for `hyperloglog`) |
| `frame`; `cursor`; `layout`; `mmap`, `handle`, `sqlite` | `make test-io`; `test-buffer`; `test-layout test-io`; `test-ffi`, and `test-http` for `sqlite` |
| `net/udp`, `net/tcp`, and their shared link or IPv4 code | `make test-net-udp test-net-tcp` |
| `net/interface` | `make test-net-interface` for shared ingress, UDP queue overflow and ICMP echo fixtures |
| `net/dhcp`, `net/dns` | `make test-net-clients` for portable client state and wire checks |
| `net/ipv6`, `net/ipv6-headers`, `net/fragments6`, `net/ndp` | `make test-net-ipv6` for IPv6 transport, reassembly, ICMPv6, and SLAAC checks |
| `net/multicast` | `make test-net-multicast` for group lifecycle, queue backpressure and legacy query compatibility |
| `net/tun`, `net/ethernet` | `make test-net-tun test-net-tap` in an isolated Linux network namespace with `/dev/net/tun`, `iproute2`, `ping`, and Python 3; `make test-net-ipv6` for Ethernet's portable drop counts |
| `git` (`lib/git/`) or `example-apps/shen-git` | `make test-shen-git`, `make test-fs` when `lib/fs.*` changes, and `make test-prop` when `lib/git/diff.shen` does |
| An application in `example-apps/` | `test-http` for `sqlite-http`, `test-datalog` for `depends` and `source-deps`, `test-tree-sitter` for `source-facts` |
| `tools/change-map*`, `tools/change-history.*`, `tools/check-roots.shen` | `make test-change-map` (about 6 s), and `make check-roots` with `sh tools/check-roots.sh build/shen-jit fixture` for `check-roots` |
| A test, `Makefile`, `tools/` or CI | What the edit touches |
| Documentation only | `make check-docs`; `make guide` if a rendered page's layout changed, and the examples you changed |

`make change-map` shows what a change did to the Shen code, the port's KLambda and the tests' Shen, and to the C where `make deps-tree-sitter` has run, which it reads as `check-roots` does, naming a primitive whose C changed, the Shen that calls it and the Shen that names it only as data, as the lowerer's templates do, and a primitive removed that Shen still calls or names, and the bindings (`define-foreign`) that reach a changed C function, with the Shen that calls them, and a binding that gives its C another number of arguments or names C that is gone: each definition it adds, removes or changes, what that calls, apart from the calls it moved into definitions the change adds, what it may now do or no longer may (collect, call error, do I/O, write state, call C) and what that changes for the code it leaves alone, the data it touches and what calls it, a changed arity or type with the callers that give it another number of arguments, which clauses changed and how, a definition removed but still called, and the links between areas the change makes or breaks; where the change touches the lowerer, the port or a program lowered as a test, it makes the generated files at both sides with this checkout's host and kernel (a second or so) and says which functions the lowerer now makes otherwise from the same KLambda, grouped by the instructions they have more or fewer of and their frame slots, and which functions' KLambda changed, came or went: the kernel, the port and those programs, and, with each side built (a few seconds more), the typed code of the libraries, of the typed programs among the head's tests and of the tests the change touches, each run as the Makefile or a test script runs it or the test that loads it, as that side's lowerer makes it, what does not load at one side left out at both and named; with `SUITES=1`, which takes some seconds more, a last line gives the test targets that load what changed, from the Makefile and the scripts it runs, a check on this table. The change runs from `BASE` (else `main`) to the working tree, or to the commit `HEAD=REV`, read in a temporary checkout, so `make change-map HEAD=BRANCH` maps a branch and `BASE=REV~1 HEAD=REV` a commit, and `HTML=FILE` writes it as a page that draws first, where the change adds cases to a test file of Shen, each value they compute beside what they expect, the head's tests run over a build of the base made for it and over the head's, each with a heap limit and killed after two minutes, as the Makefile or a test script runs that file (a few seconds more), so that a fix shows as values wrong before and right now; where the lowerer makes other code from the same KLambda, each kind of change, the eight with the most functions and the rest as one, on one of its functions, smallest first, its instructions before and after side by side, matched by what they do with registers left out, or as written where only registers differ, what stayed cut to a line; each inventory the change touches (the primitives with their arities, the instructions, the object types, the VM's fields, the names a file exports with their types) as a strip of cells, new, gone or changed; then its parts, the definitions that change together where one calls another in a new way, each said in sentences of what it now does otherwise (when each call happens, under which tests, guards and handlers; the clauses, values, data and effects it gains or loses), the reshaping that does the same as before apart (code moved into new definitions, an argument only passed on, variables renamed, a test left to a callee), beside the commit message's paragraphs that name its definitions and what their comments newly say, its code folded below; and folded at the end, callers, changed definitions, and what they call and touch, in three columns. Both open with a summary: what changed in each area, and what kind of change that is, a line for each kind it has (interface, as code the change leaves alone sees it; new; gone; effects; behaviour; refactor), naming the definitions; then what to look at first. `make test-change-map` (about 6 s; also in `test-tree-sitter`) checks it over a small repository made for it, against `tests/change-map.expected`, then the history server over the same repository: after reading a change to the report, write it with `UPDATE_CHANGE_MAP=1`.

`make change-history` serves this repository's history at `http://127.0.0.1:PORT/`, at `PORT` or a free port, which it prints: main's first-parent history, newest first, with its tags, the branch HEAD is on and the other local branches main does not reach, each from where it leaves main, and the work not yet committed. A commit's subject opens its map, a merge's with the branch it brought in, and ticking two commits maps the run between them. A map is made by `change-map-gather.shen` as `HTML=FILE` makes it, one at a time, each a program of its own with a 4 GB heap limit and 15 minutes, while the page waits, reloading, with the steps the map has begun, and kept in `build/change-history` under the commits and a hash of the tools that make it and the libraries they load, so that it is made once until they change; that of the work not yet committed is made again each time the list asks for it.

`make test-core` is `test test-jit test-ops test-kl check-lowerer check-generated test-kernel test-stlib test-thorn
test-native test-ffi test-overrides test-structs test-isolates test-modules test-closed test-typed`, and `make test-libs` is `test-buffer test-bytes test-layout test-hyperloglog test-json test-io test-net-udp test-net-tcp test-net-interface test-net-clients test-net-ipv6 test-net-multicast test-fs test-process
test-tree-sitter test-http test-datalog test-curl test-namespaces test-parallel test-shen-git test-bignum test-smt test-prop test-egraph test-regex test-codec`.

Keep each suite fast. A check that needs a collection at every allocation, a long wait or a large input goes in a
stress target that CI runs, as `test-lib-stress` holds the libraries' saved images reloaded under GC stress: a test
script runs such a part only when `TEST_GC_STRESS=1`.

Under `make`, each test's heap is limited to 1 GB, and the C test programs that run Shen limit theirs.
`SHEN_JIT_MAX_HEAP=SIZE make ...` sets another limit, and an empty one none, as in CI. A test script run directly has no
limit unless it sets one: give it one for planted bugs, and for mutated or generated code, as four processes without
one took a 64 GB machine down. A process can use nearly three times its limit, and a limit does not end a loop: run such
code in a process group of its own and kill the group at a timeout, since killing `sh` or `make` alone leaves `shen-jit` running.

`make test-curl` builds the optional adapter with libcurl's development headers, then runs an independent
loopback HTTP/TLS fixture with Python 3 and the `openssl` command. Static builds run the pure checks and
explicitly skip the native part. `make curl` builds the adapter for applications; ordinary builds do not need it.
`make test-fs` needs a C compiler and Python 3. It exercises native filesystem operations, I/O cleanup,
typed clients, images/GC and a bounded copy application; static builds run only the pure path checks.
`make test-tree-sitter` needs a C compiler, Python 3 and `make deps-tree-sitter` once, or explicit
runtime/grammar source roots. Static builds run pure validation and skip before native dependencies.
`make test-datalog` also checks `example-apps/source-deps/`: managed NDJSON/model checks on every
build, and a saved executable, independent graph/BFS oracles, I/O and image/GC on shared-capable
builds (C compiler and Python 3). The Tree-sitter suite checks the complete extraction/analysis path.

`make test-overrides` (a second) runs each kernel function that the port replaces beside the kernel's own definition, taken from the KLambda, over generated values, as compiled and through C. They must agree exactly: 1 and 1.0 differ, and a value and an error, but not the text of two errors. What differs on purpose is listed in `o.known` in `tests/overrides.shen`, with its reason, as narrowly as it can be. A difference that no longer shows fails, and so does a new override that the test does not name, so a new one joins it there or `o.left-out`.

A change that alters the generated files (the lowerer, the port, or the lowered test programs
`tests/bench/programs.kl` and `tests/kl/ops.kl`) updates `generated.sha256` in the same commit, with `make
update-generated`; `check-generated` fails until it does. Any other difference in them is drift: a different kernel or host.

CI runs the heavier suites on every push, or the same thing natively, so leave them to it, before a release too. Run one here only to debug what it guards, one at a time:

- `make test-kernel-stress test-kl-stress` (GC stress, about 4 minutes): changes to allocation, the collector, the heap pointer or startup.
  Under `test-kl-stress` every allocation collects, so keep allocation loops in eval cases short, and under `test-kernel-stress` every 1000 words. The old space is overwritten after each collection, so a stale pointer fails at once. `test-kernel-stress` also runs `test-stage1-stress` (about 2 minutes): stage 1 with a collection before every allocation, as nothing else runs startup under stress.
- `make test-lib-stress` (about 2 minutes): changes to how a library keeps native state across a saved image or a collection, such as handles, finalizers or adapters. It reloads each library's saved image with a collection at every allocation.
- `make test-san` (sanitizers): changes to C code that handles memory.
- `make test-x86` (x86-64 under Rosetta): new kinds of SLJIT instructions or calls in the JIT, and changes to how `src/runtime/ffi.c` calls C.
- `make fuzz-native` (mutated code objects, a few minutes): changes to what the JIT assumes about bytecode, which the checker in `lib/native.shen` must then enforce for code written by hand.
- `make test-datalog-swipl` (about 6 s, needs `swipl`, not in CI): changes to how `lib/datalog.shen` evaluates. `make test-datalog` compares with its own plain evaluator, and this with an engine that shares nothing with it. `make bench-datalog` times its workloads, and `make bench-datalog-souffle` checks and times them against Soufflé.
- `make test-smt-z3` (about a second, needs `z3`, not in CI): changes to how `lib/smt.shen` reads formulas or searches. `make test-smt` compares with every value of a box and checks every proof, and this with a solver that shares nothing with it.
- `make test-differential` (about a minute): changes to a primitive, inline or in C, to what the JIT does around one, or to handlers. It runs each primitive over generated values, however it is compiled, and again with `SHEN_JIT_SLOW_PRIMS=1`, which sends every primitive to C, and checks properties of `=`, the comparisons, arithmetic, strings, stores and bit operations. A new primitive joins `d.prims` in `tests/differential.shen`. `make differential-scheme` lists what differs from Shen/Scheme, to read and not to pass: either may be wrong.
- `make test-linux` (every suite on Linux arm64 and x86-64, in Docker, built with gcc from a release tarball, without a host): changes that may differ by
  platform or compiler. gcc evaluates a call's arguments in another order than clang, which shows a value read before an allocation that moves it, and Linux's AddressSanitizer also reports leaks.

On macOS, Guard Malloc finds a write past a block or into a freed one at once:
`DYLD_INSERT_LIBRARIES=/usr/lib/libgmalloc.dylib build/shen-jit ...`, under `lldb` to see the writer.

New behaviour gets cases in `tests/kl/eval-cases.kl` (KL) or `tests/cli.sh` (the executable). Note that the readers turn `8.0` into the integer 8, as Shen's reader does.

CI (`.github/workflows/ci.yml`) follows `tests/linux.sh`: one job makes the tarball, with the pandoc, kernel and host releases that `tools/ci-deps.sh` checks by hash, and each platform builds and
tests it with a C compiler alone. Moving the kernel, the host, Shen/Scheme or pandoc updates the hashes there.

`make test-thorn` runs THORN, from the kernel, with its wall-clock limit taken away. `tests/thorn.expected` holds each problem's inference count and what went unproved, which Shen/Scheme also gives. Moving the kernel may change them: compare with Shen/Scheme, then run `tests/thorn.sh` with `UPDATE_THORN=1`.

## Releasing

Move what is under "Unreleased" in [CHANGELOG.md](CHANGELOG.md) to a heading with the version and the date, then push `main` and a tag `vM.N` that matches `VERSION`, together if you like. CI builds Linux x86-64 and arm64 (dynamic, in a container with an old glibc, and static, which cannot load libraries), macOS arm64 and Windows
x86-64, and runs the fast suites on them. GC stress, the sanitizers and the mutated code objects ran on `main`, so a tag leaves them out. It then makes a draft release of those archives (`tools/package.sh`), each with the rendered guide, the source tarball and `SHA256SUMS`, with the tag as the title and the version's section of the changelog as the notes, and refuses if that section is empty (`sh tools/release-notes.sh VERSION` shows them). A tag with a hyphen is a prerelease. Making a draft public is done by hand, on GitHub, and only by the project's owner, once `main`'s run on that commit has passed.

## Measuring performance

- Time the rows a change aims at directly: a small Shen file that loops over the case and reports `get-time unix`, run on the old and new binaries in alternation, several times.
- Run `make bench` when a change can affect code beyond its target, such as branch shapes on common paths.
- Check that a gain holds outside the benchmarks: `make bench-independent` times workloads never used for tuning, which mostly load, compile and typecheck code, and THORN, which mostly runs. A benchmark gain that does not
  show there, or a loss there, is fitting the benchmarks or a cost in compile time.
- For float arithmetic and raw registers, `make bench-numeric` runs five programs in C, in boxed Shen, with registers and built as a typed program, and a path tracer in C, with registers and built as a typed program. Each prints a check, which must agree to the last digit.
- Some rows move with where code and data lie, not with what they run: `vector create (big)` with the heap pointer's parity, and `list traversal`, `match vector`, `symbol? (true)`, `shen.sysfunc?` and
  `captured-unary-ordinary` with what else the process compiled. Before acting on a slower row, time it alone; if a change alters branch shapes, also time it with the code shifted by a few unrelated definitions compiled first.
- To profile on macOS, run with `SHEN_JIT_PERF_MAP=1`, sample the process with `sample PID SECONDS`, and resolve JIT addresses against `/tmp/perf-PID.map`. `SHEN_JIT_PROFILE` uses SIGPROF, whose samples land where system calls
  return, so it over-counts C and under-counts native code.
- Measure on a quiet machine.

## Documentation

Keep these current with each change:

- [docs/development-log.md](docs/development-log.md): every significant change or rejected experiment gets an entry in the same commit, under its topic: what was done or rejected, why, and the numbers,
  with the date, the machine and what it was compared against, so that none reads as a current claim. It must answer "did anyone try X?" quickly. Rejected ideas are the most valuable part.
- [docs/design.md](docs/design.md): how it works now.
- [docs/bytecode.md](docs/bytecode.md): the lowerer's rules and the instructions.
- [docs/semantics.md](docs/semantics.md): the behaviour, with the contract examples.
- [docs/overrides.md](docs/overrides.md): overrides in the port.
- [docs/ffi.md](docs/ffi.md) and `include/shen.h`: calling C.
- [docs/guide.md](docs/guide.md): what a user sees. `make guide` renders it with pandoc, `site/template.html` and `site/guide.lua`, with design, semantics, bytecode and ffi as pages of their own, whose links `site/guide.lua` points at those pages; `.github/workflows/pages.yml` publishes them when any of those change, and release archives carry them. Don't mention the development log or the overrides in a rendered document. Run the guide's examples when you change them.
- Library API references belong on their own pages in `docs/`, linked from a brief guide entry. Register rendered pages in
  `GUIDE_PAGES` in the Makefile, `PAGES` and `GROUPS` in `site/guide.lua`, and the path filter in `.github/workflows/pages.yml` (`make check-docs` verifies all of these).
- The README stays minimal and points to the guide, so that they don't say the same things twice. What a user should know goes in the guide.
- [CHANGELOG.md](CHANGELOG.md), in the [Keep a Changelog](https://keepachangelog.com/en/1.1.0/) format: what a user would notice, under "Unreleased" until a release.

If something tells people what to do now or how things work now, it belongs in those, and not in the log.

Don't say which version of Shen this implements, since that keeps changing: `tools/ci-deps.sh` holds it, and only the log's dated entries and the changelog, when the kernel moves, name one.
