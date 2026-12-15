# Changelog

All notable changes to this project are documented in this file. The format is based on
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

## [Unreleased]

### Added

- An optional experimental THORN prover can compile a problem to a standalone executable. Binary releases include `shen-jit-thorn`. From source, build it once with `make thorn-image`. It specializes eligible Horn and non-Horn searches by default, including Horn databases with multiple predicates. Failure caching is opt-in.

## [0.20] - 2026-12-15

### Changed

- Updated the Shen kernel from 43.8 to 43.9. `read` and `lineread` handle long lines faster
  by collecting input without copying the entire prefix for every byte.
- Builds from a Git checkout use shen-compose 0.3.0 to generate port overrides from kernel sources.
  Run `make deps` once to fetch it. Release tarballs still build with a C compiler alone.

## [0.19] - 2026-12-15

### Added

- Type errors in a checked file show where they are: the line, the column and an explanation where one is
  plain, under the checker's message, from `load`, `eval -l`, `script` and a module's typed sources. At the
  REPL, a type error in what you typed quotes the culprit, with the list around it, and the explanation. The
  message itself is unchanged, so code that catches it sees no difference, and code that typechecks costs
  nothing more. The image bundles the kernel's source positions extension, which reads source with where
  each list and atom was.
- The guide's Performance history page charts releases' executable sizes. For releases measured together on one machine, it compares any two in time, memory or the runtime's counts, and shows every run of a workload. `make perf-history` and `make perf-history-sizes` record them.
- `SHEN_JIT_TRACE_SOURCES=1` adds filenames to backtraces for loaded Shen definitions. The offline trace filter and optional external source maps add definition lines and excerpts.

### Fixed

- An error raised while a checked file loads, or inside `shen-jit.finally` or `shen-jit.on-error`, prints the
  backtrace of where it was raised. It printed the frames of the cleanup that raised it again. A type error
  that shows where it is prints no backtrace, as the checker raised it and not running code.
- An uncaught error in an executable built from a module, open or closed, prints its backtrace. It printed only the error.
- `prop` no longer shrinks a failure to a value on which the property raises `prop:discard`, reporting the discard as the error: shrinking passes over discarded candidates, as trials do.

### Changed

- Moved to the Shen kernel 43.8, from 43.7. Its `shen.*type-failure-hook*` receives the goals the type checker tried when a definition or an expression fails to typecheck.
- `track` and `untrack` preserve the original procedure and bytecode. Redefining a tracked function clears its trace. Caught errors and step aborts restore the previous tracing depth.

## [0.18] - 2026-12-14

### Added

- `(shen-jit.trim-heap)` collects and releases unused heap and guest stack pages before an idle period.
- `SHEN_JIT_STATS=1` reports peak occupied heap, large blocks held for reuse, guest stack capacity and total native code generated.
- `SHEN_JIT_CLOSED_REPORT=1` shows which entries occupy a closed image and why the builder kept them. Use `all` for every entry.
- `datalog.prepare-program` prepares rules and kernels for closed executables. Both `source-deps` and `depends` now build with `--closed`. Closed `depends` resolves namespaces and expands a subset of macros with literal externals.
- `markdown`, an experimental library, parses a Markdown subset into blocks with inline nodes (`markdown.parse`, `markdown.plain`).
- `define-foreign-procedure` accepts `no-lookup` for C procedures that need no Shen names at run time. Closed builds can follow these bindings without `--keep`.

### Changed

- Reloading unchanged functions can reuse their native code, bytecode and constants when they make no guest calls or only tail calls to themselves. Each installation still creates a fresh procedure.
- The reader uses less time and memory for decimal integers of up to 18 digits, including signed values.
- Change maps use less memory when collecting facts and resolving calls. Area names containing `|` no longer collide in the reachability index.
- `read-file`, `read-from-string` and `read-from-string-unprocessed` now read ordinary input directly from strings, avoiding a temporary list of every byte. This also reduces memory use when loading modules and running scripts.
- `make-string` scans format strings by byte offset to avoid copying each suffix. The collector links consecutive list pairs as it copies them.
- `map` and `remove` build short results with fewer temporary pairs. `map` processes two elements per iteration on longer lists.
- The reader allocates fewer temporary lists when reading symbols and nested forms. Macro expansion and variable substitution avoid creating a callback for each short list. The compiler checks tail calls to frozen expressions without building temporary lists. Change maps scan stage 0 bytecode directly in the source strings.
- The reader and change-map tool now build quoted strings and joined text in buffers, avoiding repeated copies of each suffix.
- The heap grows more slowly when large strings and byte buffers exceed eight times the rest of the live data and pending allocation.
- Release builds produce smaller `--closed` executables by omitting the bootstrap and builder from their native runtime. Installation still needs only one executable.
- Saved images and executables pack symbols and root arrays to reduce file size. Format 7 requires a matching runtime. Rebuild standalone images when upgrading.
- Datalog prefers interior joins in simple chains when preparing plans without row counts. Closed executables can omit bookkeeping for kernel installation and unused lookup functions.
- Closed Datalog programs omit unused rules and generated source forms. `datalog.explainer` can keep the rules for just the program whose proofs are needed.
- Closed builds discard the reader’s namespace lookup caches. The reader rebuilds them on first use.
- `make shen-git` builds a smaller closed executable. It uses the same filesystem and Git adapters.
- Closed builds using `process` or `curl` no longer need `--keep` for their native procedures.
- The JIT generates less native code by sharing the calls that handle allocation retries and primitive fallbacks.
- The JIT frees backtrace data with temporary code and looks up patches by function when a name is redefined.
- On Windows the heap commits memory as allocations need it rather than at startup, so a refused commitment shows at that allocation.
- Spawning an isolate costs less: a new worker clears only the global slots it needs, on macOS reuses a cleared heap reservation left by a short-lived worker, and on Windows commits its stack as it grows.
- Collections skip runs of permanent constants, so collecting after many temporary evaluations takes about half the time.

### Fixed

- Datalog: in a recursion through a `min`, `max` or lattice relation, a tuple replaced in the round it came in is no longer read, so what follows no longer depends on the order of facts, rules or atoms. It does depend on which rules form the recursion, as rounds are a recursion's own. Such a recursion also derives less: shortest and widest paths over 20,000 nodes run about a fifth faster. `datalog.add` reevaluates affected recursions to account for changes in earlier rounds. It reuses prior results for the guide’s widest-path rules and for shortest paths with bounded nonnegative weights and zero starting costs when neither receives explicit result facts.
- `datalog.run-naive` closes equivalences after each round and evaluates each recursion in its own rounds, in the order `datalog.run` does, so they agree where a `min` or `max` relation reads an equivalence or a relation from a recursion of its own.
- `datalog.add` of a fact to a `min`, `max` or lattice relation in a recursion evaluates the recursion again even when the relation's key already holds a better tuple, as a run of all the facts reads that fact for a round.
- Under `SHEN_JIT_MAX_HEAP`, large strings and byte buffers holding much of the limit no longer make the collector run several times more often than the limit requires.
- `make change-map` cuts long texts at a character boundary, so a report no longer carries part of a UTF-8 character.
- When type checking hits its limit in a check that a checked file's form runs as it is evaluated, such as `shen.work-through` on a definition read from a string, the error no longer names that file.
- The `depends` example no longer counts `protect` as a call.

## [0.17] - 2026-12-12

### Changed

- The compiler simplifies `(thaw (freeze E))` to `E` and skips redundant calls to `shen.lazyderef` on known atoms and cons cells.
- The JIT collects information about calls and loops in a single pass over the bytecode.
- The collector grows the heap more slowly when large byte buffers and strings dominate live data. They still count in full against `SHEN_JIT_MAX_HEAP`.
- When type checking exceeds the inference limit, the diagnostic includes the definition, source file when available and active limit.
- The guide now groups topics by task and has a collapsible sidebar on every page. Existing guide bookmarks follow the moved sections, including in offline copies.
- Datalog reads fact files without copying the whole input and exports CSV and TSV without a temporary byte buffer for every row.
- HTTP scans header strings directly and encodes a complete response into one output buffer.
- `pr` writes a string directly to a byte stream and `read-from-string` builds its byte list without an intermediate buffer.
- `make change-history` reuses the changed-file counts of up to 400 commits when refreshing the list.
- `source-deps --batch` skips unvisited spans when sorting answers and keeps function IDs packed until it writes the report.
- `depends --why F G` follows only calls leading to `G`, avoiding the cost of computing the full report.
- `make change-map` uses less memory on large reports by collecting areas once per file and comparing generated code before indexing the sources.
- `make change-map` reads the source and tokens of C functions in short pieces and still accepts saved facts from earlier versions.
- `make change-map` indexes the generated code and KLambda of each side once and parses instructions only for functions lowered differently from the same KLambda.

### Fixed

- Long commands and type signatures wrap in guide tables. On narrow screens, descriptions appear below their entries and wider tables repeat column headings beside each value.
- The guide includes searchable copies of all six example READMEs. In binary archives the READMEs link back to the bundled guide and the dependency example runs from the archive root.
- Guide search links to the correct “Semantics & engine” section of the regular expressions page.
- `make change-history` can show the end of a long log or a long line without exhausting the heap on temporary strings.
- `make change-map` can include large C functions that previously exhausted the heap while writing their source and left the C analysis out of the report.

## [0.16] - 2026-12-09

### Added

- `regex`, linear-time regular expressions over byte views and strings, written as RE2-style strings, SRE lists or typed constructors: a bounded DFA where it fits, and a Thompson NFA simulation for word and line assertions, captures and larger patterns.
- `codec`, binary records whose fields follow one another, declared with `defcodec`: integers of either order, doubles and 64-bit words, constants, byte ranges, nested records, repeats and alternatives, with lengths, counts and tags that earlier fields give. Each gets a struct, a `validate` that allocates nothing, `parse`, `write!` and `encode`; where the module requires `buffer/contracts`, these are `define-checked`, so that their reads and writes, and a caller's loop over them, are proved inside their views (experimental).
- `buffer.u16-le`, `buffer.u32-le`, `buffer.s32-be`, `buffer.s32-le` and `buffer.f64-le`, with their stores, read and write little-endian and signed fields and doubles; `buffer/contracts` has their contracts.
- `git.each-commit-between`, the commits one reaches and another does not, in log order, as `git log BASE..REVISION` gives them, and `git.ancestor?`. `shen-git log` takes a range `BASE..REVISION`.
- `SHEN_ADAPTER` and `SHEN_EXPORT` in `include/shen.h`. A library written for Shen that writes `SHEN_ADAPTER` is refused at its first call, with an error that says to build it again, by a runtime whose C API differs from the one it was built against; `SHEN_EXPORT` marks the functions it gives, as Windows needs. The adapters of `fs`, `process`, `tree-sitter`, `curl` and `git` write it: build them again.
- `smt.prove`, the result of a goal's negation beside the assumptions: unsat with a proof where the goal holds, sat with a counterexample where it fails.
- `net/interface` reports an IPv4 datagram whose fragments did not all arrive within 30 seconds to its source with an ICMP time exceeded, where its first fragment came and it was sent to the host, as RFC 1122 requires and IPv6 already did, and `net-interface.next-deadline` includes the reassembly slots' deadlines.
- `word.of-halves`, the word whose high and low 32 bits are those of two fixnums, for 64-bit constants that every Shen reads; and `fs.absent?`, whether an `io.error` means a missing path, as `fs.exists?` tells it.
- `socket.reset`, which closes a TCP connection at once with a reset, dropping what is unsent.
- UDP in `socket`, over IPv4 and IPv6: `socket.udp-bind`, `socket.udp-connect`, `socket.send-to`, `socket.recv-from`, `socket.recv-from-into` and `socket.recv-from-string`, with peers as addresses that `socket.udp-resolve` also gives, of a socket's family, and `socket.address-host` and `socket.address-port` read.
- `socket.poll-many`, a wait on several sockets at once, which gives those ready with their events, `socket.error-event`, `socket.hangup-event` and `socket.invalid-event` among them.
- `socket.receive-buffer`, which sets how many bytes the system may hold for a socket unread, `SO_RCVBUF`, and gives the size it then reports.
- `socket.unacknowledged`, how many bytes sent on a socket the other end has not acknowledged, as before a reset, which drops them: `SIOCOUTQ` on Linux and `SO_NWRITE` on macOS. Windows does not say, and gives `[]`.
- `socket.peer-gone?`, whether a failed accept's error number means a client that went away before it was accepted, `ECONNABORTED` or `ECONNRESET`, which a loop of its own over `socket.c-accept` goes past at once, as the HTTP listener does.
- `example-apps/fault-proxy`, a proxy that injects faults into UDP datagrams, TCP streams and HTTP/1.1 exchanges, as command-line flags or a Shen scenario's rules say: drops, delays, duplicates, reordering, trickles, resets and corrupted bytes, on an HTTP request as on its response, and synthetic or edited HTTP responses. It logs what it does as JSON lines, can write each HTTP request and response to a transcript and serve those responses again without their upstream, under the same rules, matching request bodies when asked, sending what has no recording to an upstream and starting again on the control port's `rewind` (`fault-proxy replay`), and answers status and stop on a control port (`make fault-proxy`, `make test-fault-proxy`).

### Changed

- `curl` loads `http`, whose field syntax it now shares, and `http` loads `bytes`.
- `mmap`, `sqlite` and curl's `ca-file` take a path as `io/file` does, which they now load: an empty path or one with a NUL raises `io`'s error, a relative one is joined to the directory `cd` set with a separator where that has none, and on Windows a drive with no separator after it, as in `C:name`, is refused, where they took it as a root.
- `prop.smt-models` and `prop.smt-gen` give models as `smt` does, `[[Var Value] ...]`, typed `smt.model` and read with `smt.integer`. `prop.smt-value` and `prop.smt-model` are gone.
- `SHEN_JIT_GC_STRESS` that is not a count, such as `abc` or `1M`, is refused, as the size settings refuse what is not a size, where it meant none or 1. A C function's result, or `shen-jit.s64`'s, that does not fit a fixnum says so as native code does, `... does not fit in an integer`, with the word.
- `net/udp` and `net/tcp` name their functions, types and outcomes `net-udp.` and `net-tcp.`, as the other `net` modules do, where they were `udp.` and `tcp.`: `udp.send` is `net-udp.send`, `udp.sent` is `net-udp.sent` and `tcp.peer` is `net-tcp.peer`. A namespace can keep the short names with `(use net-udp => udp)`.
- `net-interface.udp-send`, `udp-recv-into` and `udp-dropped` take the local port after the interface, as `udp-send6` does. They acted on the first port a host binds, so a host bound to several could not reach the others through them.
- `net-dns.start` and `net-dns.poll` read the time from the clock of the link the resolver's inbox is on, as `net-dhcp.poll` does, where each took it as an argument, and `poll` takes the most replies to read, as DHCP's does, where it read up to 4. They are `start Resolver Server Id Name` and `poll Resolver Budget`.
- `deadline` and `clock` no longer load `io`, which they do not use. Each library's descriptor names every module whose functions or types it uses, where some named only a module that loads it.
- `datalog` loads `parallel`, whose `parallel.map` runs a program's parts in isolates: a part that raises raises its own error after `parallel.map: `, where it was `datalog: a part ended without its database: ` and the isolate wrote the error too.
- Reading code in a namespace or package takes less time, as `shen.sysfunc?` and `shen.internal?` look for each symbol in a dictionary of the shen package's external symbols and of the namespace's exports, where they searched the lists: loading `datalog` takes about a fifth less time, and loading other libraries 4 to 16% less.
- `http.stats` gives seven counts, the last the accepts that gave no connection.

### Removed

- `io.eof?` and `io.tag?`, which nothing used and no page described.

### Fixed

- `clock.monotonic` and the Tree-sitter adapter's timeout on Windows read the performance counter, as `get-time` does. `GetTickCount64`, which they read, ran up to 31 ms behind and then jumped, so a deadline, a timeout or a scheduled send could come 20 ms early: `fault-proxy` sent a datagram's third copy, due 40 ms after the first, with the second, 20 ms after it.
- A `SHEN_JIT_MAX_HEAP` below 32 MB is one limit: small objects stopped at the 32 MB the heap started at, while large ones stopped at the limit. The heap now starts no larger than the limit, unless the image or `SHEN_JIT_SEMISPACE` needs more, which raises the limit to that.
- `sqlite.open` and curl's `ca-file` take a relative path from the directory `cd` set, as `io/file`, `mmap` and `open` do, not from the process's own.
- Datalog reads an integer field or a `to-number` string of more than 32 bits with its own error, which names the file and line, where a long one raised a bare "integer overflow".
- `egraph` keeps a fixnum and a float apart, as leaves and in patterns: 2 and 2.0 were one e-class, so a simplified `[fl* x 2.0]` could come back as `[fl* x 2]`.
- `egraph.union!` copies the smaller class's nodes and parents onto the other's, where it copied those of the class with the larger id, so that unions each merging a large class into a smaller id took time quadratic in its size: 0.21 s for a chain of 16,000, now under a millisecond.
- `net/tcp` ignores the reserved bits of a segment it receives, as RFC 9293 asks, where it dropped the segment.
- `net-ethernet.adapter.dropped` counts each packet that waited for a neighbor that never answered: an IPv4 neighbor that expired counted one for its whole queue, and a reused or flushed one none, while IPv6's neighbor discovery counted none. A host's own count is `net-ndp.host.dropped`.
- `make change-map HTML=FILE` writes a page whose JSON is UTF-8 however the code it shows is written: a byte that would begin a surrogate, an overlong form or a code point past U+10FFFF is written U+FFFD, as other bytes that begin no sequence were, and a control byte such as a carriage return as `\u00XX`, where it was dropped.
- `make change-history` makes a map again when a library that the tools making it load changes, such as `git`, where it kept serving the map made before.
- `git.each-commit`, and so `shen-git log`, gives commits of the same time in Git's order, each after the commits found before it, as after a rebase, where it could give a parent before its children. A subject is the message's first paragraph, its lines joined by a space, as Git's, where it was the first line; `git.commit-subject` gives it from a commit's text, and `make change-history` shows it for branches too.
- `git.write-patch` writes a path that changes between a file, a link and a submodule as a deletion then a creation, as Git does, so `git apply` takes it: one patch with an old and a new mode was refused.
- `git.set-config!`, and so `shen-git config KEY VALUE`, replaces the key's setting where it is, puts a new key in its section and refuses a key with more than one value, as Git does. It added a section each time, so after setting a key twice Git refused to set it, with "cannot overwrite multiple values".
- The `git` library takes `core.excludesFile` from the user's own config too, as Git does, where status and staging read it only from the repository's. The user's config can be any file that reads, such as `GIT_CONFIG_GLOBAL=/dev/null`, which a commit refused when it looked there for a name.
- `git.relative-path`, and so `shen-git add` and `restore`, takes an absolute path that reaches the worktree through a link, as Git does, such as one under `/tmp` on macOS, where `/tmp` is `/private/tmp`: it was refused as outside the worktree.
- `git.resolve-revision` looks a name up under `refs/` and as a remote's `HEAD`, as Git does, so `heads/main`, `tags/v1` and `origin` name what they name in Git, where they were unknown.
- `git.write-patch`, and so `shen-git diff`, names each hunk as Git does by default, after its `@@ ... @@`, by the last line before it that starts with a letter, `_` or `$`, where it named none.
- `git.commit!`, and so `shen-git commit`, records the local time zone's offset after the time, as Git does, where it always wrote `+0000`. The `git` adapter has a new function for it: build it again with `make git`.
- A repository whose `objects/info/alternates` names a directory that is gone opens, as in Git, with a warning on standard error; `git.open-repo` refused it.
- A layout's field of 24, 40, 48 or 56 bits that is given a value too large or negative says so with the value and the field, as a field of bits does, where it showed what was left after a shift, such as 65536 for 16777216; `buffer.u32-be->` says what the other stores do, where its error was `shen-jit.bswap32`'s.
- The guide says that a namespace names a library's types and functions by their qualified names, such as `buffer.view` and `buffer.length`, only after `(use buffer)`: without it they are the namespace's own. It said those names worked directly.
- An HTTP server goes on serving when an accept fails, where it stopped with an error and closed its listener. On macOS a peer that resets before its socket is set up made it fail, and so, anywhere, did running out of descriptors. Such a peer is now closed and skipped, and an accept that fails for want of descriptors or memory is tried again 100 ms later, or as soon as a connection ends.

## [0.15] - 2026-12-04

### Added

- `prop`, property tests over generated values that shrink by the choices that made them, with `prop/smt` drawing inputs that satisfy formulas, and `egraph`, e-graphs with bounded equality saturation and extraction, with `egraph/smt` checking rewrite rules over linear integers.

### Fixed

- A sum or difference of constants where one is the smallest fixnum, which code built by a macro or for `eval` can hold, no longer fails to compile with "integer overflow".
- A definition calling `shen-jit.copy-bytes` a dozen times or more no longer crashes the JIT as it compiles it.
- `shen-jit.copy-bytes` of no bytes raises where its destination is not a byte buffer, or its source neither one nor a string, inside a loop that reads a buffer too, where it gave the destination back.
- Typed code loaded sealed under `(optimise +)` no longer fails to load with "integer overflow" where a test or a step reaches the edge of the fixnums, as `(fx> I 2305843009213693951)` does, which 0.13 loaded.
- A child process started in a group of its own, as `process.run` and pipelines start each child by default, no longer keeps running when its program is stopped by Ctrl-C, a hang-up or SIGTERM: on POSIX the library passes those signals on to each group it made, then they end the program as before. `make change-history`'s map, a process of its own with up to 15 minutes and a 4 GB heap, kept running after Ctrl-C stopped the server.
- The `source-deps` example decodes each query of a batch where it lies in the file, rather than copying it into a string and back, so a query that is not JSON is reported at its byte in the file, where it was at its byte in a line it did not name.
- The downloader, `tools/curl-fetch.shen`, writes into a temporary file that replaces its destination only once the whole transfer has succeeded, through `fs.with-replacement`, so a transfer cut short leaves the last download where it left part of a file. It needs the `fs` adapter too: `make curl fs`.

## [0.14] - 2026-12-03

### Added

- `buffer.append-string!` appends the bytes of a string between two byte offsets to a builder, without copying the string first.
- `shen-jit.guard` declares a function a check of its argument, which a typed loop that passes that argument on each round runs once, before the loop.
- `git.merge-bases` gives the best common ancestors of two commits, and `git.export-tree!` writes a tree's or commit's files into a directory, as an archive of it unpacks, never through a link.
- `word.hex` gives a word's 16 hexadecimal digits, most significant first: a word prints as the bytes it is, `#<bytes>`.
- `fs.entries` lists a directory as `fs.list` does, with each name's kind, taken from the listing rather than an `lstat` of each name.
- `shen_memory` in the C API gives what the byte primitives read, for C to read: a buffer's bytes, a string's, or the memory of a pointer given a length, as a mapped file is. `SHEN_API_VERSION` is 2, so an adapter that checks it needs building again. The `git` library's adapter checks it, as curl's does, so a runtime of another version raises rather than crashing.

### Changed

- The libraries that come with Shen/JIT load sealed wherever they load, as the kernel's functions are, so none of their functions can be redefined, and typed code over them runs as fast whichever module loaded them first: `net/ipv4`'s checksum took 3.6 times as long where `io`, `json` or `buffer` was loaded before it.
- A call of a function defined in a file loaded later, as a library's files call each other, is a named call once the function is there, where it went through the function's lambda form each time and, in a saved executable, compiled the lowerer the first time: every `shen-git` command starts 2 ms sooner.
- `buffer.make` refuses a start below 0 or past the end.
- A typed loop over a buffer view checks the view, reads its fields and works out its length once, before the loop, and tests its index once a round against the least of its end and the view's length, whether it counts up, down to what its head tests or down to 0 by `=`, and whether it reads or writes bytes or `buffer.u16-be` and `buffer.u32-be` fields. It keeps its values and the memory it reads in registers where an error's message is made by calls and where it is inlined into its caller, and reverses 32 bits in a register with `shen-jit.bswap32`, so that `buffer.u32-be`, `buffer.u32-be->` and the big-endian fields of layouts, which `frame`, `git` and `net` read and write, box less. Against 0.13, on arm64, summing or filling a view's bytes takes about an eighth of the time, 0.4 ns a byte where it took 3.4, and so does summing them counting down; summing its 16- or 32-bit fields takes a tenth, and the IPv4, UDP and TCP checksum about half.
- A typed loop that leaves when a comparison of two fixnums or words holds jumps only to leave, where each round jumped twice, and typed code computes no value for an `if` run only for its effect.
- `(if (not P) X Y)` and a `cond` clause `((not P) X)` test P and swap the branches, where they made a Boolean of P's test and tested that again: a loop that leaves when `(not (< I N))` holds takes a quarter less time, as little as one written without `not`. So does an `and` whose last test is negated, as a `where` guard after a pattern often is: a loop guarded by `(and (> N 0) (not (< I N)))` takes an eighth less time.
- A buffer builder writes into its own storage without checking it again for each byte or view appended, and tests whether it has room without a call. `shen-jit.copy-bytes` checks its operands in compiled code and calls `memmove` itself: a short copy takes about half as long.
- `json.encode` writes a string from its own bytes, stepping over ASCII without testing how wide each character is, and a member's punctuation at once, and `json.encode` and `json.decode` refuse a key seen twice by comparing an object's keys with one another while it has 8 or fewer, rather than making a dictionary for each object. Against 0.13, encoding 6,000 objects of 4 members takes about a third of the time, 4.3 ms where it took 11.9, and decoding them a sixth less.
- The `git` library maps packs and their indexes, so that only the pages it reads are read, searches an index from its fanout table, and no longer checks each index's own checksum as it opens it, as Git does not. While `status` or a diff of the worktree reads it, it looks at each directory once, takes the kinds of untracked files from the listings, and remembers what an ignore pattern matched only where it has two or more runs of stars. Against 0.13, on this repository: `shen-git status` takes half the time, `ls-tree -r` under half, `log` of 547 commits 43% less and `log -n 50` a seventh less.
- `git.write-patch` sets aside the lines that both sides share at the start and end of each part before searching it, as Git does, with no search at all for a file added or deleted whole, and searches only the lines that both sides have. Against 0.13, `shen-git diff` of this repository's last 300 commits takes a tenth of the time, 0.11 s where it took 1.1, and the diff of one commit a quarter less. A patch may now pick another of the diffs of the same length.
- An HTTP server works out its `Date` header with fixnum division, where it asked the kernel's `shen.mod` for each year since 1970: a small response takes a tenth less of the server's time.
- `buffer.equal?` compares bytes in a loop, where it nested a call for each byte: comparing two views takes a ninth of the time it took in typed programs, and about half elsewhere.
- `smt` skips choices that already hold and propagates unit choices before eliminating, and reuses what it eliminated across branches that add no rows: checking the conditions of `refine`'s generated programs takes up to a sixth less time, and the 4-hole pigeonhole problem, out of its default budget before, is found unsatisfiable within it.

### Fixed

- A global that a program never set could read as `[]` instead of raising that it has no value, where a collection fell while the runtime started, as it can in a closed executable: the runtime numbered a global of its own there and set it only after a step that may collect, which could free the number and hand it to the program's next global.
- The `git` library no longer compares the device in an index entry's stat data, as Git does not by default: where macOS had numbered the volume anew since the index was written, `status` and a diff of the worktree read and hashed every file. There, `status` now takes half the time, and a diff of the worktree two fifths.
- On Windows, the runtime opens, loads, saves and replaces files whose names are outside ASCII, runs from a directory so named, and reads `SHEN_JIT_PATH` and `SHEN_JIT_IMAGE` as UTF-8. It gave Windows those names in the ANSI code page, which mangled them.
- `mmap.read`, `mmap.read-write` and `mmap.create` take a relative path from the directory `cd` sets, as `open` does; they took it from the process's own.
- `eval -e` and `eval -s` evaluate every form that their text reads as, and take the last value. A `defstruct` given to `-e` defined only its printer, as the kernel's launcher evaluates the first form alone.
- Typed code that keeps fixnums in registers could give a wrong value for `(let X Y (if Test Then Else))` where `Else` does not use `X` but `Y` is used after the `if`: `Else` could overwrite `Y`.
- A function called through `shen-jit.apply` can grow the stack: an HTTP handler given as `[F State]`, an isolate's target with arguments, or a partial application of a function of more than four arguments. Its caller went on with a frame where the stack had been, so a handler that recursed about 800 deep ended the whole process with a segmentation fault or a bus error.

## [0.13] - 2026-11-25

### Added

- `smt` tells whether formulas over the integers can hold together, with a model or a proof that has been checked.
- Experimental `refine` proves conditions as typed code is checked: `define-checked` gives a function conditions and
  promises, and `refine.type` a name to a condition on arguments, results and the fields of structs. Conditions are about
  fixnums and their products, the order of numbers, symbols and strings, lists, structs, and whatever pure predicates tell.
  `refine.contract` gives conditions to functions that are there already, as `buffer/contracts` does to those of
  buffers, for the modules that require it. Conditions are tested as a program runs, though they were proved, until
  `(refine.test -)`, after which they cost nothing.

### Changed

- `net/tcp` opens a connection from its table in about 1.1 µs, where it took 2.5: its hash keeps its state in plain bytes.

### Fixed

- Functions that call each other, in a typed program or in sealed code, could run the compiler out of memory or stack.

## [0.12] - 2026-11-23

### Added

- `shen-jit build --closed` writes an executable of only what the program can reach, compiler left out: a runtime of
  about 400 KB and an image of a few KB to a few hundred. A program that can evaluate or define anything is refused,
  with the calls that lead there. `--dispatch CALLER FUNCTION` declares what a computed name can be, and
  `--keep FUNCTION` keeps more.
- `(shen-jit.before-save F)` has a function of no arguments called before `shen-jit build` saves a program, as the
  grammar library does: a built program holds its grammars compiled, where each compiled at its first use.
- `(shen-jit.target F)` and `(shen-jit.call-target F X)`, for a function's name sent to an isolate, and
  `(shen-jit.unprepared Message)`, for what a library should have made in the builder, let a library's code be in a
  closed program.
- The module `bignum`: bignums, integers of any size, over GMP, whose library it needs, with arithmetic, powers, number
  theory, bits and conversions, for typed code and untyped code. They are plain data, equal with `=`, printed as their
  digits, saved in images and sent to isolates, and one that fits a fixnum is a fixnum.

### Changed

- A built or saved program loads its own image whatever `SHEN_JIT_IMAGE` says, and an argument `--stage1` is its own.
- Prolog unification allocates fewer pairs, and a clause reserves its variables together. A test
  such as `(when (cons? X))`, or a comparison with an atom such as `(when (= X a))`, reads only the
  outer value of X, where it copied the whole term first. It takes the same time for any term, and
  ends on one that holds itself, where it overflowed the stack.

## [0.11] - 2026-11-22

### Added

- Isolate scopes: `(isolate.scope F)` calls `F` with a scope, in which `(isolate.spawn-in Scope G X)` spawns, and
  returns once every isolate spawned in it has ended. The first that fails, or is killed, has the others killed and
  its error raised; if `F` raises, the scope kills its isolates and waits for them before raising the same error. The
  guide now leads with scopes, and keeps `isolate.spawn` for supervisors that keep track of their isolates themselves.
- The module `bytes` finds a byte, skips the bytes of a class from either end, lowercases, and converts hexadecimal
  and decimal digits over a range of bytes, each in one call to native code. HTTP, curl, Git, JSON and the filesystem
  library use it in place of their own loops: parsing an HTTP head took 2.3 µs where it took 3.8.
- A grammar's repetition of a byte class alone, such as `(+ <tchar>)`, runs as one native `bytes.span`, also when
  reading from a reader: about twice as fast on long runs, and JSON parses 11 to 13% faster.
- Native code has vector registers of 16 bytes: `(vector X V)`, `v128` and `v128!`, `splat`, `v=`, `vand`, `vor`,
  `vxor`, `vandnot`, `vmax`, `vmin`, `v+`, `v-`, `vmask`, `vshr` and `vlookup`, with `ctz` and `clz` on words.
  `bytes.find` and `bytes.span` read 16 bytes at a time with them, about ten times as fast on long ranges, and so do
  grammars' loops over a byte class; `hyperloglog` merges dense sketches 16 registers at a time.
- The module `hyperloglog` estimates how many distinct keys a stream holds, with HyperLogLog++ sketches that start
  as a small sparse table, become one byte a register as the count grows, and merge. Strings, views, packed
  fixed-width keys and prehashed 64-bit words go in from typed code without allocating.
- `(shen-jit.xxh64 To From J N K)` stores the XXH64 hashes of K keys of N bytes, one after another from J in From, as
  64-bit words in To.
- The optional `git` library reads and writes local Git repositories in Shen, with a native adapter
  that needs only zlib. It handles loose and packed objects, indexes with Git's stat data, refs,
  diffs, and worktree operations, with Git's file modes and config syntax. Its API is typed, and a
  switch, merge, commit or ref update gives an outcome to match instead of raising. The `shen-git`
  example, a typed program, uses the library to stage and commit changes, inspect history, switch
  branches, merge, clone and repack.
- `fs.write-new` writes a new file whole, with the permissions it is given, and refuses an existing
  name, which makes it a lock too; `fs.real-path`, `fs.read-link`, `fs.symlink` and `fs.getenv` give a
  path with its links resolved, a link's target, a new link and an environment variable.
- The module `layout`: `(deflayout Name (Field Bits) ...)` declares a fixed binary format as its specification draws
  it and defines typed readers, writers and offsets of each field and the layout's size, which inline where called;
  `write-layout` writes a whole layout in packed stores, with its constants folded, checks the view once before it
  stores, and refuses a field given twice or a value too wide for its field; `defflags` and `flag-bits` name a field's
  bits as constants made as the code is read. The frame library's header is a layout.
- Typed grammar rules have `<rule>.parse-at`, which parses a range of a view, and `<rule>.end-at`, which gives where a
  match of a prefix ends, both with a `(grammar.state)` the caller keeps, so that a parse allocates nothing but its
  values.
- `(shen-jit.represent T fixnum)` declares that a type is a fixnum underneath: typed code keeps its values in
  registers as it does a fixnum's, while the typechecker keeps it a type of its own, so that a sequence number, say,
  is not compared as a plain fixnum.
- `(skip N)` in a grammar passes N bytes of anything, N an expression such as a length read before them, in one step,
  and waits for them in a read from a reader.
- `http.encode-response-with-close` encodes a whole response for a connection kept open, adding `Connection: close`
  only when asked, when the request carries a close token, or when the response was marked with `http.close-after`;
  `http.connection-close?` says whether a request asked to close. Code that drives its own connections can answer
  persistent and pipelined requests with replies encoded once.
- `net/udp` exchanges IPv4/UDP datagrams over an in-memory link with bounded packet queues and an injectable clock.
  The typed packet path reuses storage allocated at setup, and `tools/udp-echo.shenmod` demonstrates a round trip.
- `net/tcp` adds TCP over that link with bounded sliding windows, out-of-order receive buffering,
  pipelined SACK recovery, fast retransmit, adaptive retransmission timeouts, congestion control, shutdown, and a
  preallocated listener table. `tools/tcp-echo.shenmod` demonstrates a round trip.
- `net/tun` connects the packet link to a Linux TUN interface. `make test-net-tun` checks concurrent echoes
  against Linux kernel sockets and measures Shen heap allocations through the last shutdown.
- `net/interface` serves TCP, UDP, and ICMP echo on one IPv4 link. When the bounded UDP receive queue fills,
  TCP and ICMP continue to make progress.
- The IPv4 interface shares a bounded TCP table across listeners and outbound connections, with separate UDP queues
  per port. It handles IPv4 fragment reassembly, ICMP errors, limited in rate, TCP path MTU updates, scaled windows,
  and closed-port resets. A host is set up from one record that names its ports, slots, buffer sizes and keys. Polling
  it passes over vacant slots a run at a time, so a table sized for many connections costs little while few are open.
- `net/ethernet` adds IPv4 routing and ARP over Linux TAP. `net/dhcp`, `net/dns`, and `net/stream` support address
  acquisition and renewal, DNS A lookups, and application streams. The Linux tests exercise outbound HTTP and
  verify zero Shen heap allocations after setup on both transports.
- The shared interface supports IPv4 and IPv6 TCP and UDP on the same ports and bounded queues. IPv6 adds
  ICMPv6 echo, UDP port errors, TCP path MTU updates, neighbor discovery, and SLAAC. Linux TUN and TAP tests
  cover both families and measure the Shen heap across address discovery and transport.
- IPv6 receive supports extension headers and bounded fragment reassembly. Each interface can configure
  its slot count and datagram size. The Linux tests check reordering, overlap rejection, and zero Shen
  heap allocations after setup on TUN and TAP.
- Bounded IPv4 and IPv6 multicast UDP memberships, with IGMPv3 and MLDv2 listener reports.
  Linux TUN and TAP tests cover joins, leaves, query responses, and zero Shen heap allocations after setup.
- Multicast UDP supports source-specific subscriptions in both families, with setup-sized INCLUDE filters
  and IGMPv3 and MLDv2 reports for source changes and source-specific queries.
- Releasing TCP streams can retain TIME-WAIT in a separate preallocated table,
  so later connections can reuse the stream slots during the two-minute wait.
- The checksum loop shared by IPv4 and IPv6 validates the buffer range once per
  span, reducing per-packet processing time.

### Changed

- The rendered guide now searches across pages and sections (including offline from release archives), shows sibling
  pages in each document's contents rail, and summarises all libraries, static-build support and C adapters in one table.
- The libraries that come with Shen/JIT keep no KLambda of their definitions, which only `ps` and `shen-jit.code`
  read, as the kernel's functions keep none. A program using HTTP or JSON keeps about 1 MB less live data, which
  each collection copies: reading an HTTP head took 5.1 µs where it took 8.1, and a built `shen-git` is 3.9 MB
  where it was 6.1. Found on `SHEN_JIT_PATH` instead, a library keeps them.
- `(fixnum N)` of an integer literal is read as `(type N fixnum)`, so binding a literal as a fixnum, as in
  `(let Step (if Up (fixnum 1) (fixnum -1)) ...)`, costs nothing; of anything else it still checks at run time.
- `shen-jit.bswap32`, `shen-jit.clz` and `shen-jit.ctz` compile inline, so a buffer's big-endian 32-bit reads and
  stores no longer call C.
- In typed code, `shen-jit.shift-left` and `shen-jit.shift-right` by a count computed rather than written, and
  `shen-jit.clz`, `shen-jit.ctz` and `shen-jit.popcount`, keep their fixnums in registers.
- Typed code with a chain of alternatives, each tried when the one before gave nothing, holds one register for the
  chain rather than two for each, so a typed grammar's rule takes in its loops and the rules they match.
- In typed code, the branches of an `if` and a frozen alternative thawed only in tail position give back the
  registers they took, so a chain of alternatives that each fail to the next keeps its values in registers rather
  than running out of them, as continuation-passing code did.
- A grammar rule's alternatives fail straight to the next, and a rule compiled in place hands its end and value to
  what follows it rather than through the parse's state; rules of up to 16 items, from 12, are compiled in place.
  Typed and untyped grammars both parse faster.
- A grammar rule that ends in a match of itself, giving its value, followed only by alternatives that match the end
  or nothing, runs as a loop, in constant stack.
- `(let G (freeze E) Body)` whose value is used, where Body only thaws G as its value, compiles to a label rather
  than a closure, so typed code with such a chain inlined where its value goes on keeps its values in registers.
- A small sealed function whose code calls nothing but to make an error's message inlines at any depth, so a typed
  loop that reads a buffer through such helpers keeps its values in registers. An error's message inlines only
  primitives, which makes code smaller and raising an error with a formatted message a little slower.
- In a typed program, a typed grammar rule whose alternatives typechecked compiles with its types, as the program's
  own definitions do: its positions and bytes stay in registers, and its repetitions, with the typed rules they
  match, are loops there once `(grammar.finish)` compiles them as the typed source loads. A rule that holds code
  that did not typecheck, such as an untyped rule's guard, compiles as before.
- A definition made while sealing is on over one made unsealed, as a grammar's rule replaces its stub, loops in
  registers and inlines as a loop, as it does where its name was new.
- The `sqlite-http` example starts its database's owner in a scope: `(counter-app.start Scope Path Host Port F
  Options)` gives `[Db S]`, and the scope waits for the owning isolate once `counter-app.await` ends its stream.
- Loading and compiling code takes up to 4% less, as the loader finds instructions and primitives by hash.
- Starting takes about 12% less, of about 4 ms, as an image is read in chunks and restored in one pass.
- A small message between isolates no longer allocates a 32 KB block: a million two-element lists sent from an isolate
  to the builder took 0.21 s where they took 0.67.
- Constructing a struct stores its fields without checks: 100 million three-field structs took 0.27 s where they took
  0.36.
- A Datalog relation that keeps one tuple a key (`min`, `max`, `choice` or a lattice) settles faster when it took many
  rounds: shortest paths over a 300 by 300 grid, 599 rounds, run in 3.7 s where they took 12.2.
- `datalog.add`, and each query of a `datalog.demand-db` after its first of a pattern, cost what they add, not the
  facts the database holds: 200 queries of a demand database over 810,000 facts took 0.26 s, and take 0.013.
- Datalog writes fact files, sorts strings, and runs `strlen` and `substr` in time linear in a string's length:
  writing 200,000 tuples of two paths as tsv or csv takes a third of the time it did, and `datalog.sorted` of them
  0.68 s where it took 2.44.

### Fixed

- In a typed program, a fixnum found below another and stepped by a large constant raises `integer overflow` as
  `+` does: past the greatest fixnum, `(fx- (fx+ I K) K)` under `(fx< I N)` gave `I` back, and `fx->fl` of the
  sum a float. A loop's counter stepped past the greatest fixnum raises `integer overflow` at the loop's next
  test, also when the loop then ends without using it, where it gave the loop's result.
- A streaming grammar can finish a match before later alternatives need more input. A later alternative also sees
  input changes made by a guard that failed.
- In a typed program, a sealed call of a function of no arguments that is not inlined, such as one written before
  the function's definition, or of a C function of no arguments, compiles: it failed with "partial function
  shen-jit.lower.float-call", and asked on standard input whether to track it.
- In a program built with `shen-jit build`, a typed grammar rule compiles once, at its first call. It compiled again
  at every parse, and ran hundreds of times slower, unless `(grammar.finish)` had made it before the program was saved.
- `(grammar.finish)` has a type, `(--> boolean)`, so a typed source can call it as it loads. Called while sealing is
  on, as a sealed build loads, it no longer makes the first `grammar.read` of a rule fail with "`<rule>/stream` is
  sealed and cannot be redefined".
- With the kernel sealed, as it always is, each `eval` that called a sealed function kept a constant slot for good,
  which every collection scans: 20,000 such `eval`s ended with about 44,500 slots, and end with about 24,300 now.
- On Windows, a child process gets its environment sorted by name, as Windows requires: sorted on `NAME=VALUE`, an
  inherited `ProgramFiles(x86)` came before `ProgramFiles`.
- On a Linux filesystem without `RENAME_NOREPLACE`, such as NFS, `fs.rename` that cannot remove the old name removes
  the new one and reports the error, where it succeeded with both names left.
- Isolates can make their first curl calls at once with libcurl older than 7.84, without a call to `curl.version` or
  `curl.open` in the builder first.
- `fs.parent` of a path with repeated separators drops them: `(fs.parent "/a//b")` is `"/a"`, where it was `"/a/"`.
- On Windows, `mmap.read`, `mmap.read-write` and `mmap.create` open a path outside ASCII by its name, where they took
  it in the ANSI code page.
- `define-foreign-procedure` with an arity that is not a whole number from 0 to 8, such as -1 or 2.5, raises "foreign:
  Name: -1 is not an arity from 0 to 8", where -1 overflowed the stack.
- `parallel.map` given a whole float as its count, such as `(+ 1.5 0.5)`, raises "parallel.map: 2.0 is not a number of
  isolates", where it raised from `channel.new` about a capacity, or ran with a single element.
- A grammar read from a reader compares a literal's bytes as they arrive, so input that differs early fails at once:
  the HTTP server answered a short malformed request, such as `GET` and a line end, with 408 when the client's
  deadline expired, and a grammar refused valid input with "input exceeds the limit" when a longer literal tried first
  did not fit. A byte past the limit is no longer waited for.
- `json.read` refuses a string that ends in the lead byte of a UTF-8 sequence, such as `"\xE0"`, as soon as the
  closing quote arrives; it waited for more input, and reported the reader's timeout if none came.
- The HTTP server answers a response source that outlasts `write-timeout` with 500 Internal Server Error; it answered
  408 Request Timeout, which blames the client and invites it to retry.
- An HTTP request of another version gets 505 whatever its fields, and one with an unsupported transfer coding before
  `chunked` gets 501 whatever its `Trailer`: without Host, the first got 400, and with a `Trailer`, the second got 400
  "Trailer requires chunked framing".
- Native code with a label or loop below 0 or from 2^20 up is refused as a bad instruction: a negative one failed with
  "<-address: -1 is not a valid index", and a large one made the checker allocate a table up to it (about 15 GB for
  2^33) before it was refused.
- `datalog.query` and a `datalog.demand-db`'s `datalog.ask` of a relation that keeps one tuple a key (`min`, `max`,
  `choice` or a lattice) give the tuple it keeps: they gave every candidate its rules derived, `((c 2) (c 5))` where a
  run gives `((c 2))`.
- A Datalog aggregate over a record whose field is bound before it, such as `(= M (mean W (b [p X W])))`, gives what
  it reads: `mean` gave no tuples, and `count`, `sum`, `min` and `max` gave 0 or nothing when the rule ran as KL, as
  with division, strings or a lattice of a Shen function.
- In an isolate, `datalog.holds?` of a Datalog relation of no columns, and asking a `datalog.demand-db` a second time
  a pattern with no constants, answer: they raised "datalog.k.find.0 was not prepared".
- A Datalog `(bshl A B)` whose result is not 32 bits raises however the rule runs: by 31 places or more, or by a
  column, it could give 0 or -2147483648 for an `A` at the edge of 32 bits, as `(bshl -2147483648 31)` gave 0.
- A Datalog CSV file or bytes with text after a quoted field, as in `"a"bc`, raise, naming the line: the byte after
  the quote was taken for the end of the line, and the rest read as another fact.

## [0.10] - 2026-11-19

### Added

- The guide's page "Writing fast programs": measuring time and allocation, what allocates, loops that run without
  allocating, and typed programs, with timings of typed numeric programs beside C.

### Changed

- A `lambda` or `freeze` that captures nothing, `(fn add)` included, is made once, as its definition is loaded:
  evaluating it allocates nothing and gives the same closure each time, as in Shen/Scheme, and it can be sent to an
  isolate.

## [0.9] - 2026-11-19

### Added

- `buffer.u16-be`, `buffer.u32-be`, `buffer.u16-be->`, and `buffer.u32-be->` read and store checked
  big-endian unsigned fields.
- The module `option` types an absent value, `[]`, and a present one, `[X]`, as `(option.t A)`; `(option.none)` and
  `(option.some X)` give one where no type is expected yet, as in a `let`.
- A C library none of whose file names opens as written is looked for again from the executable's directory, so a
  program built with `shen-jit build` finds an adapter or library shipped beside it, or in its `lib/`, wherever it
  runs.
- Modules: a file `NAME.shenmod` describes a part of a program, the modules it requires and its sources, each
  loaded with type checking on or off. `(module.use Names)` and `eval -m NAME` load modules, those they require
  first and each once, looked for in the directories of `SHEN_JIT_PATH` and then in the installation's `lib/`;
  `-m FILE.shenmod` loads one by its path, as does `(module.load File)`, and `script FILE.shenmod` runs one as a
  script. `(module.loaded)` lists the modules loaded, `(module.path)` gives the directories looked in, and
  `(module.set-path Directories)` replaces them. A build that loads C libraries has the feature
  `shen-jit/ffi`, which a module can require.
- `shen-jit build FILE.shenmod [-o OUTPUT] [--open]` writes an executable from a module whose descriptor names its
  entry point, `(main FUNCTION)`: the module and what it requires, sealed unless `--open` is given. It refuses a
  module that the starting image has already loaded, whose code would escape the build's compilation mode.
- Typed programs. A descriptor's `(typed)` makes `shen-jit build` load the program under `(optimise +)`, where each
  definition that typechecks is compiled with the kernel's type annotations, and always sealed, refusing `--open`;
  a library's `(typed)` compiles its own sources so, sealed, wherever it loads, and loads what it requires sealed;
  `(optimise +)` at the REPL or in `load` compiles definitions that typecheck there the same way. In them:
  - a definition that calls no other function, once small ones are inlined, but on its way out, as an error's
    message is made, keeps its floats and fixnums in registers and its own tail calls as a loop, and typed
    functions that keep their values in registers, loops among them, are inlined into the loops that call them,
    loops two levels deep and the others at any depth;
  - an `if` whose other branch raises keeps its value in a register;
  - a typechecked call of a struct's reader reads the field with no check, a `fixnum` or `float` field into a
    register;
  - a loop over a buffer view keeps the view's offsets and the bytes it reads in registers, as `buffer`'s checks
    and accessors are typed;
  - a C function of one to three doubles giving a double, as most of libm is, is called with its arguments and
    result in registers, and does not save `errno`.

  The program is trusted to be what its types say, so untyped code passing something else can read the wrong
  memory instead of raising; the guide's page on modules lists what differs.
- The module `numbers` gives typed code the types `fixnum` and `float`, neither of them a `number`, with their own
  operators, `fl+ fl- fl* fl/ fl< fl> fl<= fl>= flsqrt`, `fx+ fx- fx* fx= fx< fx> fx<= fx>=` and `fxquotient` and
  `fxremainder`, truncating, and conversions: `float` and `fixnum` from a number, `fx->fl`, `fl->fx`, truncating,
  and `fl->number` and `fx->number`, which change nothing at run time. A float with no fraction is `(float 2)`, as
  the reader turns a literal `2.0` into the integer 2. A literal is a `fixnum` or a `float` where one is expected,
  and a `number` otherwise, so a `let` that binds one before its use says which with `(fixnum 1)` or `(float 1.5)`.
  It adds `fx<-vector`, `fxvector->` and `fxlimit`, vectors at fixnum indices, and types the byte primitives,
  `shen-jit.u8` to `shen-jit.f64!`, over `buffer.storage` with fixnum offsets; `memory.alloc` gives
  `buffer.storage`. A typed program over memory needs no declarations.
- The module `floats` gives arrays of doubles, unboxed and indexed by element, in a namespace of its own:
  `floats.new`, `floats.get`, `floats.set`, `floats.length` and conversions to lists and to bytes. Typed code reads
  and writes them in registers, with one check of the index against the length in doubles, and so is a read of
  `(shen-jit.f64 B (fx* I 8))`.
- The module `word` gives 64-bit words, whose arithmetic wraps, in a namespace of its own: `word.+`, `word.*`, the
  bit operations, shifts and rotations, signed and unsigned comparisons, conversions from and to fixnums, and
  `word.get` and `word.set` of 8 bytes. Typed code keeps them in registers, each operation an instruction, and
  boxes one, as 8 bytes, only where it leaves them.
- The module `words` gives arrays of 64-bit words, unboxed and indexed by element, in a namespace of its own:
  `words.new`, `words.get`, `words.set`, `words.length` and conversions to lists and to bytes. Typed code reads and
  writes them in registers, with one check of the index against the length in words.
- `shen-jit.float`, a primitive giving a number as a float, `shen-jit.sqrt`, its square root,
  `shen-jit.truncate`, a number truncated towards zero to a fixnum, `shen-jit.quotient` and
  `shen-jit.remainder`, of fixnums, `shen-jit.word-op`, an operation on 64-bit words, which the module `word`
  is written over, and `shen-jit.struct-ref`, a struct's field, which a struct's reader is.
- A module's sources typecheck against the image's rules, those of the modules it requires, directly or not, and
  their own, not those of other modules or of code outside modules, which sees every rule the modules loaded
  publish. A module publishes its own datatypes that are active after its last source, so one that a source
  `preclude`s stays private, and a module that fails publishes none. The 12 typed programs of the kernel's tests,
  loaded as modules in one process, take a third of the inferences they take loaded as files.
- Each source of a module typechecks within an inference limit of its own, the default unless the descriptor sets
  another with `(extension shen-jit (maxinferences N))`, and the count and limit of the code that loaded it come
  back after. A module's typed sources load without printing the types, times and inference counts that a checked
  `load` prints; warnings, and what the sources print, still show.
- A typed struct may take type variables as parameters, `(defstruct (cell A) (mutable value : A))`, whose type is
  then `(cell A)`, and so may a union of structs. Two parameters are written as one product,
  `(defstruct (pair (A * B)) ...)` and `(struct.union (either (A * B)) (left A) (right B))`, as a type of three
  elements, such as `(either A B)`, can match a function's, `(A --> B)`.
- `defstruct` accepts immutable anonymous fields, `_` or `(_ : Type)`, constructed and matched by position,
  `(:point X Y)`; a positional construction or pattern of an unknown struct is refused as the definition is read.
  An incompatible redeclaration's error shows the fields declared.
- The module `result` gives results as structs of one field, `(:result.ok V)` and `(:result.err E)`, of the type
  `(result.t (E * A))`, written `[result.t [E * A]]` in a `declare`. `(result.ok V)` and `(result.err E)` make them
  with the union as their type, and a function giving either declares the union; in typed code a member, such as
  `(result.ok number)`, is also a `(result.t (string * number))` where one is expected. `result.bind` and
  `result.let-ok`, which chains them as `let` binds values, pass an error on as it is, and `result.bind` raises
  given anything but a result; a namespace imports `let-ok` to write it as it is. In typed code, a chain gives a
  value of another type than the results it reads.
- `(json.from-null)` and `(json.empty-object)` give a `json.value` to typed code that binds these values
  before their consumer supplies a type. Use them for early bindings of `null` and `[object]`. The
  literals still work where `json.value` is expected.

### Changed

- Moved to the Shen kernel 43.7, from 43.6.
- `buffer.u8!` and `buffer.copy!` are now `buffer.u8->` and `buffer.copy-into!`, and the old names are gone.
- A closure can capture up to 4096 values, up from 256, with the same bytecode and native instructions for existing closures.
- Each library in `lib/` is a module, with a `.shenmod` descriptor beside it, so `-m http/server` loads the HTTP
  server and everything it needs. Libraries of several files moved into directories: `lib/io/` (`io`, `io/file`,
  `io/socket`), `lib/http/` (`http`, the head parser, `http/request`, `http/response`, `http/server`,
  `http/listener`) and `lib/process/` (`process`, `process/io`), so their old paths, such as `lib/io-file.shen`,
  are gone. The tools that use libraries have descriptors too, and run as `shen-jit script tools/fs-copy.shenmod`;
  they no longer load libraries themselves. The example applications load their libraries as modules.
- Libraries load as modules, with `-m NAME` or `module.use`, not with `-l lib/X.shen` as in 0.8: `lib/buffer.shen`
  alone no longer loads `buffer`, which is several files now and requires `numbers` and `option`, and `grammar` and
  `json` require `io`.
- Each library's rules for typed clients are datatypes named for the module that loads them: `io.t`, `json.t`,
  `http.request.t`, `process.t`, `process.io.t` and so on, and `isolate.t` and `channel.t` in the image, while
  `result.t` and `option.t` type the outcomes the libraries share. The old names, such as `json-values`,
  `process-options` and `isolate.types`, are gone, so `preclude` and `include` take the new ones.
- A library's options, such as `[timeout N]`, are typed by introduction rules alone: typed code builds them as
  before, but a pattern over one no longer gives the type of its value.
- The example applications and the examples in `tools/` use namespaces, as the libraries do; their names are
  unchanged.
- A non-integer number is a float everywhere, as the type `float` and the reader call it, where some names said
  real: in the C API, `shen_is_float` and `shen_make_float` replace `shen_is_real` and `shen_make_real`; in native
  code, `(float X E)`, `float-box` and `return-float` replace `real`, `real-box` and `return-real`, and the
  instructions `real-number` and the rest are `float-number` and the rest; and the out-of-memory message names
  `floats`. The old names are gone.
- Native code has 64 float registers, where it had 48, so a typed loop that inlines a large one keeps them too.
- For typed clients, byte quantities such as indices, offsets, lengths and limits use `fixnum` across
  `buffer`, `cursor`, `memory`, `frame`, `socket`, `io`, `fs`, `process`, `curl`, `http`, `json`, `tree-sitter`
  and typed grammars. The maximum passed to an `http.source` callback uses `number`, as do the
  wire-byte counts returned by `http.send-response`, `http.serve-one` and `http.serve-connection`. Durations,
  ports, status codes, descriptors and counts of other things stay `number`. `buffer`, `memory` and
  `socket` require `numbers`. Use `fx+`, `fx>` and the other fixnum operators for fixnum values, or convert
  with `fixnum` and `fx->number`. A literal is a fixnum where one is expected. Untyped code is unaffected.
- `parallel.map` sends each isolate a run at a time, up to four runs for each, the next as it finishes one, rather
  than one run each, so that slow elements hold up only the isolate that has them. No run starts after one has
  failed.
- A small predicate the program defines, a struct's among them, tested by `if` or `cond` branches on its own tests
  rather than making a Boolean to test again: one of two tests, in a loop, takes 20-30% less time.
- A small definition with a float literal can be inlined where it is called sealed, as one without could.
- A function whose body is primitives alone over its parameters and constants, as a struct's reader or
  constructor is, is inlined up to 48 nodes, where the limit was 32, so a constructor of about ten fields is too.
- A lambda passed to a small function called sealed, which only applies it, runs where it is applied, with no
  closure: a chain of three such calls takes about 40% less time.
- `shen-jit.pointer?` is inline, a test of the object's type, as `string?` is.
- Reading or writing a struct's field, or a vector's element at a constant index, tests that it is a vector and long
  enough at once: reading a struct's fields in a loop takes about 9% less time, and `buffer.u8` about 3.5%.
- A struct's reader tests that its value is a vector at least as long as its struct, so one shorter raises at any
  field, `struct: X is shorter than its struct` where it holds the field read, and a sealed function's later reads
  of the same struct are one load each: reading four fields of each struct in a loop takes about 20% less time, and
  building a buffer about 7%.
- A struct's constructor is typed once, by its signature, and widened to its union, so a list of constructors of
  different members of a union typechecks within the default inference limit, where backtracking over it repeated
  the same proofs.
- In typed code, `isolate.spawn` and `isolate.spawn-each` take a worker's name, of the type `(isolate.worker A)`,
  whose function is checked against the payload, where their arrow types refused a name; a lambda or `(fn F)` is
  refused, as the runtime refuses them.
- In typed code, a receiver or a sender is a `channel.endpoint`, and a string an `isolate.reason`, only where one is
  expected, so a list of both takes `(list (channel.endpoint A))` from its context; `channel.close` takes either.
- Libraries give results as `result`'s structs where 0.8 gave lists: `(:result.ok V)` for `[ok V]`,
  `(:result.ok [])` for `[ok]` and `(:result.err E)` for `[error E]`, which code makes with `(result.ok V)` and
  `(result.err E)`. A failure after `N` bytes, `[error E N]`, is `(:result.err (io.progress E N))`, whose count
  `io.error-progress` reads. Code that matched the lists matches the structs, on both ends of a callback, and saved
  executables and images are made again.
- An endpoint's read callback gives `(:result.ok [N])`, or `(:result.ok [])` at the end, where it gave `[read N]` and
  `[eof]`, and a write callback `(:result.ok N)` for `[written N]`. An exact read gives
  `(:result.ok (:io.transfer Complete Count))`, with the count read when the input ends first. A framed value and a
  reader's reads come as `(:result.ok [X])` too.
- `grammar.read` and the other streaming reads of `grammar`, `json` and `http/request` give `(:result.ok [V])` for a
  value, `(:result.ok [])` at a clean end and `(:result.err E)`, of the type `(io.result (option.t A))`, where they
  gave `[ok V]`, `[eof]` and `[error E]` of the type `(grammar.read-result A)`; a parsed empty list is
  `(:result.ok [[]])`. A typed grammar read's failure function gives that type too, or raises.
- An HTTP response's source gives `(:result.ok [View])` for a chunk and `(:result.ok [])` at its end, where it gave
  `[chunk View]` and `[eof]`, and `http.read-head` gives a head and a clean end the same way, of the type
  `(io.result (option.t buffer.view))`, where it gave `[head View]` and `[eof]` of the type `http.head-result`.
  Typed code names a listener's handler as `F` or `[F State]`, with what it takes in one state value.
- A process's status is one of three structs, `(:running)`, `(:exited Code)` and `(:signalled Signal)`, where it was
  a list, and a namespace imports `running`, `exited` and `signalled` from `process` to match them. `process.wait`
  gives `(:result.ok [Status])`, or `(:result.ok [])` at its deadline, where it gave `[ok Status]` or `[pending]` of
  the type `process.wait-result`.
- `treesitter.error?` tests whether a value is a Tree-sitter error, a struct typed code matches as
  `(:treesitter.error operation <- Op ...)`; whether a node is an error, which it told in 0.8, is
  `(treesitter.node-error? Snapshot ID)`.
- `io.let-ok` is now `result.let-ok`, and the old name is gone. `(io.result A)` is `(result.t (io.error * A))` and
  `(treesitter.result A)` `(result.t (treesitter.error * A))`, which types print; clients may still write the short
  forms.
- A failure of `process.run`, `process.communicate`, a pipeline or their `-to` forms is
  `(:result.err (@p Error Reports))`, where it was `[error Error]` before anything started and `[error Error Partial]`
  after: `Reports` lists the reports of what had started, one for `process.run`, and `[]` if nothing had;
  `process.spawn` gives `(:result.err Error)`. `(process.result A)` is
  `(result.t ((io.error * (list process.report)) * A))`, so `result.let-ok` chains it in typed code too.

### Fixed

- A callback of an I/O, file, filesystem or curl scope that fails after a transfer,
  `(:result.err (io.progress Error N))`, keeps its error and count, where 0.8 made `[error Error N]` a callback error
  with no count; a failure to close after it is kept as secondary.
- A struct's predicate defined with type checking on, and so a pattern of a union of such structs, called
  `shen-jit.tagged?` through `fn`, one argument at a time; it is the test inline, and matching a list of a union's
  structs takes about a tenth of the time.
- A grammar loaded while sealing is on, as in a program that `shen-jit build` makes, matches: each of its loops
  was defined first as a stub that replaces itself at its first call, which sealing refused.
- `example-apps/sqlite-http`'s `run.shen` serves again: it started its database's isolate before the HTTP grammars
  were compiled, and the program cannot change once isolates run.

## [0.8] - 2026-11-14

### Added

- Isolates: `(isolate.spawn F X)` runs a function the program defined on an OS thread of its own, with its own heap,
  globals and property list, so isolates run on several cores at once. They talk through channels (`channel.new`,
  `channel.sender`, `channel.send`, `channel.receive`, `channel.receive-any`, `channel.next`, `channel.wait-any`,
  `channel.close`, and `channel.give` for a receive endpoint a spawn hands over), which copy what is sent, a large
  byte buffer or string once, in the sender; `isolate.self` is the one running, `isolate.monitor` watches them, and
  `isolate.kill` stops one at its next channel operation or `isolate.check-kill`, which socket waits, connecting and
  reading standard input call every 100 ms; on Windows, a kill reaches an isolate reading standard input only once
  input comes. Only the first isolate, the builder, defines, and the program is fixed while other isolates run:
  defining raises until they have ended. Symbols are the same in every isolate. `(isolate.spawn-each F Args G)` starts
  an isolate for each part of a call and gives `G`'s value over them, stopping them, as `isolate.stop-each` does, if
  anything raises. Ctrl-C at the REPL ends a wait on a channel, or for standard input another isolate is reading, and
  kills the isolates the interrupted input spawned. `isolate` and `channel` are namespaces of the image, with types
  for typed programs: `isolate`, `(receiver A)` and `(sender A)`, and datatypes for results.
- `(isolate.share X)` copies `X` once into storage outside every heap, which isolates read by pointer rather than
  as copies; nothing changes it, as stores into its vectors and byte buffers raise, and it is never freed.
- `(parallel.map N F Xs)` in `lib/parallel.shen`, over isolates: a function named `F` mapped over `Xs` with at most
  `N` isolates, the results in order. It replaces the library's worker scopes and `lib/parallel-map.shen`.
- Tree-sitter languages loaded in the builder parse in any isolate.
- Datalog programs run in isolates: `(datalog.share Name)` prepares a program and gives it as a shared value, which an
  isolate takes up with `(datalog.use Shared)`. An isolate joins in the orders the builder's runs chose, and otherwise in
  the order with no sizes to go by.
- `(datalog.run-parallel N Name Facts)` runs a program whose rules keep the key of their first column in at most `N`
  isolates, each for some of the keys, and gives a database of the parts, which counts, membership and queries read;
  `datalog.partition` says whether a program runs so. A recursive program that cannot run so runs its joins in the
  isolates instead: each holds the whole database and takes part of each round's new tuples, and the result is a
  database as `datalog.run` gives; `datalog.partition` gives `[joins Reason]` for it. It does so in as many isolates as
  the program's last run says pay, or runs it whole. Others run as `datalog.run` does.
- The `source-deps` example's batch queries, with `--workers N`, run in isolates over the graph shared once; no
  worker image is needed.
- Grammars work in isolates: `(grammar.finish)`, in the builder, compiles the loops of the rules defined so far and
  prepares the streaming reads that code names, which `http.listen` calls; otherwise loops compile at their first
  use. `shen-jit.at-end` registers a function to run once as the registering isolate ends, and
  `shen-jit.at-guards-dead` one to run then as its guarded pointers die, in rounds.
- The handle library releases what an isolate's handles hold as the isolate ends, but for handles its globals still
  hold, which are left to the system, as a program's are when it ends.

### Changed

- The HTTP listener serves each connection in an isolate of its own, in parallel, supervised by the program that calls
  the new `http.run` until the server is stopped, and gives its result; `http.listen` binds and returns the server
  without serving, and `http.wait`, with nothing left to wait for, is removed. A handler goes by name, as `f` or
  `[f Arg ...]`, which is called with the arguments and then the request, rather than as a closure, and stops its
  server with `(http.stop (http.current-server))`. Connections left once `shutdown-grace` has passed are killed. The
  `sqlite-http` example keeps a write-ahead log, and its database belongs to one isolate, which holds it open while it
  serves and does each request's work in turn, reached through a handler argument: writers no longer wait in SQLite's
  busy handler.
- A `blocking` foreign call passes byte buffers where they are, rather than copies, and the flag changes nothing now,
  nor do `shen_release` and `shen_acquire` in the C API.
- A definition whose code holds a value with no syntax, such as a vector put into a form given to `eval`, or a
  native `(const E)` whose value is one, is refused when it is defined.
- Installed definitions, with what their code reaches, and every symbol now live in a program space that
  collections neither copy nor scan, so collections no longer copy the program. A redefined function's old
  versions stay there. `SHEN_JIT_STATS` reports the program space.
- A global's value is kept in a slot of the runtime's own, which a symbol gets once code names it as a global or it
  is set; `SHEN_JIT_STATS` reports function cells and global slots.
- Arities are kept beside function cells, not in the property vector: `(get F arity)` finds none. `arity` and `fn`
  are unchanged. A primitive's function cell now holds a definition, so it is a procedure as any function is.
- Calling a definition's procedure, as `shen-jit.function` gives it, with all its arguments at once now works, where
  it applied them one at a time and failed.
- The byte primitives read strings as they read byte buffers, and refuse to store into one. `shen-jit.bytes?` is
  still false for a string, `buffer.wrap` still refuses one as storage, and the FFI's `bytes` arguments take byte
  buffers alone.

### Removed

- `thread`, and the threads under a global lock it started: isolates run in parallel instead.
- The worker scopes, `lib/parallel.shen`'s scopes and byte API, `lib/parallel-map.shen` with
  `tools/parallel-map.shen`, and `lib/datalog-parallel.shen`, with their primitives and the shared read-only view, and
  the `source-deps` example's batch queries over them, which run over isolates now, with a parallel map and runs of
  Datalog in parts. `--worker-image` is gone from `source-deps`.

## [0.7] - 2026-11-10

### Added

- `defstruct`, available at startup: fixed managed records with read-only fields by default, optional mutable
  fields and `->` setters, positional constructors, labelled construction and pattern matching with
  `(:entry key <- K ...)`, open unions of typed structs with `(struct.union shape circle rect)`, namespace
  support and stable image/reload metadata. Records print with their type and fields, or through a declaration's
  `(printer F)`. Fields may have types, `(x : number)`: the operations are then typed, under `(tc +)` and
  for typed clients of a struct declared under `(tc -)`.
- Experimental worker scopes, `lib/parallel.shen`, whose API is expected to change: a named function of a saved
  image runs on 1 to 64 OS threads at once, each with a runtime of its own, over copied byte messages and one
  read-only buffer they share. A scope always joins its workers. `thread` is unchanged.
- Experimental `lib/parallel-map.shen`: `parallel.map` over workers, for copied numbers, booleans, symbols,
  strings and proper lists, with results in order, checked accessors for typed code, and the example
  `tools/parallel-map.shen`.
- Experimental `lib/datalog-parallel.shen`: opt-in Datalog evaluation with an explicit worker budget, automatic
  detection of key-preserving programs and sequential fallback. Results are ordinary parent-owned databases
  supporting queries, explanations and subsequent sequential updates.
  `datalog.parallel.with-db` keeps a read-only database in a reusable scope for counts and queries,
  with explicit materialization when a normal local database is needed. `datalog.parallel.match-many`
  answers several queries in one worker dispatch; bound-key queries skip non-owning shards.
- The source-deps example answers batches of reach and impact queries, `--batch QUERIES`, sequentially or with
  1 to 64 workers over one shared graph, and offers the same through `parallel.map`.
- `(shen-jit.finally Body Cleanup)` and `(shen-jit.on-error Body Cleanup)`, which clean up after a frozen body,
  however it ends or only if it raised. The body's error is the one raised, with any error of the cleanup added
  to its message.
- `(sqlite.with-database Path F)`, which closes the database however F ends.
- `json.string` and `json.array`, which take a string or an array's values out of a JSON value in typed code.
- Types for the socket functions whose arguments and results have plain ones, such as `socket.connect`.

### Changed

- All optional Shen libraries use namespaces, with explicit dependency prefixes and exported operations, types and
  shared support functions. Their qualified API names and data formats stay the same. The kernel pin moves to
  43.6 for namespace interfaces and syntax annotation hooks, using the release's precompiled KLambda. With it,
  a list pattern inside a custom pattern of the pattern-matching extension compiles.
- The libraries' fixed records are structs: views, cursors, I/O endpoints, readers and writers, subprocess, HTTP,
  curl, filesystem and Tree-sitter records, and Datalog's classes and indexes. They print briefly, as
  `#<endpoint "stdin" open>`, and libraries read each other's through exported readers such as
  `io.endpoint.state`. Public APIs and errors stay the same.
- The guide has a part for the libraries, grouped by what they do, which says once how to load them and build their
  adapters, and lists the example applications. "Close to the machine" keeps the runtime's own: bytes and bits,
  calling C, memory outside the heap, C written for Shen and native code by hand.
- Prolog makes each clause variable inline, with one primitive, instead of three calls, and gives its number back
  inline when a clause fails: short queries take 14-28% less time, and the kernel's test suite, which mostly
  typechecks, 8-11% less.
- A query reuses the vector of bindings an earlier one gave back, instead of making and filling one of
  `(prolog-memory N)` words: short queries take a further 13-25% less time, and installing the standard library,
  which typechecks it, 14-16% less.

### Fixed

- Printing an I/O endpoint, reader or writer, a framer, an HTTP head or body reader or response, or a child
  process called the library function named by the record's tag, which the writer takes for a printer, and
  raised an error or printed something else.
- A program that interns many symbols could crash in a collection: when the symbol table grew while most of its
  symbols had died since the last collection, or at the first collection after it grew to 32768 slots with the heap
  full of live data. Interning a name that already exists no longer grows the table.
- Saving an image or executable at `SHEN_JIT_MAX_HEAP` failed with "cannot write" when a large object made since
  loading took more than about half of what was left, though the heap fitted.
- `shen_make_vector` and `shen_make_bytes` given a length of 2^56 or more wrote past the object they made. They
  raise "out of memory".
- At `SHEN_JIT_MAX_HEAP`, a real or a string that a primitive could not make, as in arithmetic on reals, `str` or
  `get-time`, gave the handler `[]` instead of the "out of memory" error, and the process ended. Small objects made
  after a large one could also take the heap past the limit until the next collection, and so could a long string
  from compiled `tlstr` after a caught "out of memory".
- Compiled code calling `shen-jit.newpv` on an absvector of one element wrote past it, over the next object. It
  raises, as the call through C did.
- On Windows, a `save-executable` that failed to write removed the previous executable too.
- `shen_intern`, `shen_make_pointer`, `shen_raise` and `shen_raise_value` given text in a byte buffer could read it
  after a collection moved the buffer. They copy it first, as `shen_make_string` does.
- C that raised an error and then gave up the lock with `shen_release` could return another thread's error, or none.
- A `blocking` foreign call given the same byte buffer twice lost what C wrote through the first, once a thread had
  started.
- Code in shapes the kernel does not produce could compute the wrong value: a lambda nested in one that binds the
  same name, called with both arguments at once; a condition that binds a name the then branch also uses; a
  comparison of two dereferenced Prolog terms whose second changes the bindings; a query whose lock, key or
  continuation names one of its own variables; a query that returns or keeps a `freeze` reading its bindings,
  which went back to the pool; and three cases of inlining a sealed function, through a parameter bound again, a
  literal list, or a parameter named `lambda`.
- `SHEN_JIT_MAX_HEAP` and `SHEN_JIT_SEMISPACE` took any text: `garbage` or a limit under a word meant no limit,
  `8MBogus` meant 8 MB, and a large value wrapped. Anything but digits with one K, M or G is now refused.
- A directory named `shen-jit` on `PATH` before the executable made it fail to start.
- A `shen-jit.install` that failed kept its constants alive for good.
- With threads, a thread's error could show another thread's backtrace, and `SHEN_JIT_STATS` and `SHEN_JIT_PROFILE`
  printed nothing at exit.
- A stack overflow in Shen called from C, under a handler that ignores its error, ended the process once C read the
  error.
- A variable or function named like one of the lowerer's own node tags, such as `apply` or `var`, could make it
  compile code that computed the wrong value or read a variable after it was overwritten.
- Native code written by hand: an `entry` beside a self tail call read arguments it never loaded; an `f64!` or `f64`
  index could overwrite a value still in use; a register named `Word.0` or `Real.0` clashed with a temporary and is
  refused; a word constant that was not an integer became 0; a constant `if`, `when`, `unless` or `while` was refused;
  extra operands of a raw instruction were dropped; and a misplaced `exception` was reported as the instruction before.
- `mmap.create` given a size such as `1.0` emptied the file and left a descriptor open before raising, and
  `mmap.close` returned `true` when the system could not unmap.
- I/O: a backend that raised during a flush let new writes through, and close then reported no progress; a
  framer stopped by an exception forgot what it had read of the current frame; and `io.window-fill` took a
  negative or real count, and a closed reader.
- HTTP: a request head that arrived in the same read as the one before it was not held to `HeadLimit`, as
  `grammar.read-within` did not count input already buffered; a head already buffered was parsed after its head
  deadline; an aborted body read forgot what it had read; and a deadline that expired during a response
  producer's callback dropped the producer's error.
- `process.run`, `process.run-to` and the pipelines started a child before calling the `cancel` option, so a
  value that was not a frozen boolean, or a cancellation already requested, still started one.
- `fs.walk` walked into a linked root named with a trailing slash, such as `tree/loop/`.
- Grammars: `grammar.read` returned a shorter match, such as `12` for `123`, when the reader failed, timed out or
  reached the limit where a repetition or an option would have gone on; a `(text <r>)` that nothing named until the
  end replaced a later match of `<r>`; the first match of `(+ <r>)` replaced a value of `<r>` named before it; a
  rule defined again after a streaming read kept its old definition there; and a `require` whose literal bytes ran
  past the end of the input reported where it began instead of the end.
- JSON: `json.read` waited for more input after a string's closing quote, and reported a surrogate error in a
  string at the string's offset in its copy instead of in the stream.
- SQLite: a transaction whose COMMIT failed, as a deferred foreign key makes it, stayed open; one that SQLite had
  rolled back itself, as `INSERT OR ROLLBACK` does, raised "cannot rollback" in place of its error; and TEXT
  holding a NUL byte came back cut at it, and could not be bound.
- `socket.readable?` took a negative wait, which could wait for ever, and a real one.
- A curl transfer whose response fields did not parse reported no body progress.
- `fn`, given through a variable a function named `shen-jit.lambda-form1` or the like, gave a function that applied
  its argument to itself.
- Types that let typed code go wrong: any JSON value passed for a string, a number or a list, and an HTTP server or
  listener option for a response or chunk option; a foreign function defined again kept its earlier type; and a
  typed grammar took a byte bound with a parameter's name for the parameter, left the arguments it gave a rule
  defined after it unchecked, and accepted a variable that only another alternative bound, which then failed at
  its first call. Typed code could not take the error out of `http.wait`'s result.

## [0.6] - 2026-11-08

### Added

- `lib/grammar.shen`: `defgrammar`, Shen-YACC's notation for parsers over byte views. Each rule compiles to a
  function over a buffer, a position and an end, with parameters, repetition as loops, captures of the bytes matched
  as strings or views, binary fields, and `require`, which stops a parse with a message and a position. See the guide.
- Typed grammars: a signature after a rule's name, `{==> Value}` or `{T1 --> T2 ==> Value}`, as in `defcc`, and
  under `(tc +)` each alternative is checked: its value, its guards, its messages and the arguments it passes. Typed
  code parses with `grammar.parse`, `grammar.match?` and `grammar.read` of a typed rule, `json.read` and
  `http.read-request` are declared, and grammars can be loaded under `(tc +)`.
- `grammar.read` parses a value from an I/O reader as its bytes arrive, in the reader's buffer, without framing
  it first, and `json.read` reads JSON values that way, leaving what follows unread. `http.read-request` reads a
  request head that way, and the server uses it when the head limit fits its read buffer, as by default.
- `io.let-ok` in `lib/io.shen` binds the values of `[ok X]` results in order and returns the first other result, in
  place of a function per step that passes errors on.
- Optional `lib/fs.shen`: paths, metadata, sorted listings and traversal within bounds, exclusive temporary files and
  directories, renaming that never overwrites, replacing a file whole, and copying through the I/O library. `make fs`
  builds its adapter, and [the reference](docs/fs.md) has the API and `tools/fs-copy.shen`.
- Optional `lib/process.shen` and `lib/process-io.shen`: child processes started with explicit arguments, environment
  and working directory, which the program owns and cleans up with their process groups or jobs, bounded waits,
  cancellable pipes, input and output at once, output streamed into sinks or limited. `make process` builds their
  adapter, and [the reference](docs/processes.md) includes `tools/process-filter.shen`, which writes a command's
  output to a file only once the command has exited with 0.
- Optional `lib/tree-sitter.shen`: languages loaded from compiled grammars, syntax trees of whole inputs, byte and
  point ranges, error and missing nodes, traversal, and structural queries with bounded captures. `make tree-sitter`
  builds its adapter against Tree-sitter 0.25 or later. See [the reference](docs/tree-sitter.md).
- Optional `lib/curl.shen`, with a small C adapter over libcurl: bounded HTTP(S) requests, reusable clients,
  binary bodies, headers and trailers, timeouts, TLS verification and explicit redirect limits. Responses can
  stream into I/O sinks, with backpressure, bounded chunks and exact progress when a write is partial.
  `tools/curl-fetch.shen` streams successful bodies to files, and an error once writing has begun can leave a
  partial file. `make curl` builds the adapter. See [the reference](docs/curl.md).
- Datalog records and types of several constructors: `(type shape [circle point integer] [rect point point])`, values such as
  `[rect [pt 1 2] [pt 4 6]]`, taken apart in a rule's body and made in its head or by `=`, recursive types included.
- Datalog functions: integer `/` and `%`, `band`, `bor`, `bxor`, `bshl` and `bshr`, `cat`, `strlen`, `substr`, `to-number` and
  `to-string` on strings, and the `mean` aggregate.
- Datalog equivalences: `(relation same [symbol symbol] equivalence)` keeps the reflexive, symmetric and transitive closure of what
  it is given, by union-find, stored as classes and not as their pairs, so that a class of k values takes room for k, not k squared.
- Datalog lattices: `(relation reached [symbol integer] (lattice F))` keeps for each key the least upper bound, by a Shen
  function, of the values derived; `(lattice bor)` and `(lattice band)`, unions and intersections of bit sets, are native.
- Datalog relations that keep one tuple a key: `(relation dist [symbol integer] min)`, `max` and `choice`, by which shortest
  paths end without a bound.
- `datalog.query`: a Datalog query computed by demand, through magic sets, deriving only what bears on its constants, and
  `datalog.demand-db`, a database that answers queries so, keeping what earlier ones derived through adds and removals.
- `datalog.explain`: why a Datalog tuple holds, as a proof down to the facts given.
- `datalog.read-facts` and `datalog.write-facts`: Datalog relations from and to tab-separated or CSV files, each field read as
  its column's type says; `datalog.bytes->facts` and `datalog.relation->bytes` do the same with the files' bytes, for a
  program that writes its files itself, as with the I/O library.
- `shen-jit.write-bytes`: a range of a byte buffer written to a stream at once, where `write-byte` takes a call a byte.
- `example-apps/depends/`, a dependency analyser over Shen and KL source files, built over `lib/datalog.shen` as one
  executable: what calls what, cycles between files, dead code from roots, call depths, and why one function reaches another.
- `example-apps/source-facts/`, which parses a directory of C with Tree-sitter and writes NDJSON facts: its files,
  function definitions and direct calls, with the definition each call is in, each definition's linkage as far as
  `static` declarations show it, and each file's parse errors, with samples. Given a compilation database from GCC or
  Clang, it preprocesses each file as that build does, through the process library, and records declarations too.
- `example-apps/source-deps/`, which reads those facts into Datalog and matches calls with definitions, keeping
  functions of the same name in different files or places apart. It reports which functions one reaches or which
  depend on it, and the calls it could not match or found ambiguous, and the files it left out for syntax errors.

### Changed

- `lib/http-request.shen` parses the request line with a grammar, and `lib/json.shen` decodes with one, so
  `lib/grammar.shen` must be loaded before either. JSON decoding is 1.2 to 4 times as fast, most for strings without
  escapes. Some invalid inputs are reported with a different message or offset: what was expected where it failed.
- A read lends the backend a chunk that the endpoint keeps, where it allocated a fresh one as large as the reader's
  free space each time. Small reads into a large reader are 3 to 8 times as fast, an HTTP head takes 15 to 32% less time,
  and a JSON value read a byte at a time as it arrives 6.6 times. A custom backend's Read must not keep its chunk.
- `pr`, through which `output` and `print` write, writes a string at once, not a byte at a time.
- On arm64, a loop in code written by hand keeps the memory of eight parameters at hand, where it kept four, and gives its
  last registers to words before the bases and limits of that memory, and first to words it carries from one iteration to
  the next. Datalog's larger evaluations take 9 to 21% less time.
- `datalog.ask` and `datalog.match` find the tuples of a pattern with constants by an index on their columns, which the first
  such question makes and the database keeps, where they read the whole relation.
- Datalog derives each combination of tuples once in a rule with several atoms of its own recursion, such as
  `(path X Z) <-- (path X Y) (path Y Z)`, where it derived those that were new together once for each.
- `make test-core` runs the suites of the runtime, the compiler and the port, and `make test-libs` those of the libraries.
  The libraries' saved images reloaded with a collection at every allocation moved to `make test-lib-stress`, so their
  suites take seconds where `make test-http` took over a minute.

### Fixed

- On Windows, command-line arguments reach a program as UTF-8, in scripts and saved executables alike. They came in the
  system's code page, with a question mark for any character outside it, so a program could not open a file whose name
  it was given with such characters.

## [0.5] - 2026-11-07

### Added

- `lib/datalog.shen`: relations, facts, recursive rules, stratified negation, arithmetic on 32-bit integers and
  aggregates (`count`, `sum`, `min` and `max`), evaluated bottom up to a fixed point, with each rule compiled to
  native code with `lib/native.shen`, facts added to a database incrementally, and facts removed. See the guide.
- `lib/native.shen` writes loops and branches without labels: `if`, `when`, `unless`, `while`, `for`, `block`, `exit`
  and `next`, which become the same instructions. `shen-jit.expand-native` shows what they become.
- Libraries for bytes and I/O that do not use Shen's streams: `lib/buffer.shen` and `lib/cursor.shen`, checked
  views over heap bytes or foreign memory and positions in them; `lib/io.shen`, `lib/io-file.shen` and
  `lib/io-socket.shen`, bounded readers and writers over memory, files and TCP connections, which keep what a short
  transfer moved and flush on close; `lib/frame.shen`, bounded binary messages read across chunks; and
  `lib/deadline.shen` with `lib/clock.shen`, a monotonic time budget for a whole operation, across retries.
- HTTP/1.1, in `lib/http-head.shen`, `http-request.shen`, `http-response.shen`, `http-server.shen` and
  `http-listener.shen`: request bodies bounded by Content-Length or chunked, with trailers kept apart, responses
  whole or streamed with a length or chunked under a write budget, a deadline for each phase, persistent connections
  under request, idle and lifetime limits, and a listener with a connection limit and controlled shutdown. Ambiguous
  framing is rejected.
- `lib/json.shen`: JSON decoded from and encoded to byte views, with strict UTF-8, numbers kept as written until
  converted exactly, and bounded output.
- `example-apps/sqlite-http/`, a counter served over HTTP from SQLite, which takes JSON bodies and streams NDJSON
  exports. `tools/` has smaller examples: `buffer-parsers.shen`, `frame-echo.shen`, `http-echo.shen` and
  `http-head-capture.shen`.
- `make test-overrides` runs each kernel function that the port replaces beside the kernel's own definition, over
  generated values, as compiled and through C.

### Changed

- Release archives carry the example applications and the tests, beside the libraries and the guide.
- Prolog does less work: `(when (= X Y))` compares as it dereferences, without copying both terms first, a cut
  followed by `(when false)` no longer makes a closure, and a chain of Prolog variables is followed without a call to
  C. THORN's problems take a few percent fewer instructions.
  The first two were contributed by @pyrex41 in [#19](https://github.com/tizoc/shen-jit/pull/19) and
  [#20](https://github.com/tizoc/shen-jit/pull/20).
- The JIT reuses scratch buffers across liveness checks while compiling each code object.
  Reported by @pyrex41 in [#17](https://github.com/tizoc/shen-jit/pull/17).
- Converting strings to byte lists for `read-from-string` takes time linear in the string's length.
  Reported by @pyrex41 in [#16](https://github.com/tizoc/shen-jit/pull/16).
- Compiling code with many distinct constants no longer searches all of them for each new one: a list of 32000
  numbers takes about a thirtieth of what it did.
  Contributed by @pyrex41 in [#13](https://github.com/tizoc/shen-jit/pull/13).
- Lowering is faster: looking up a fixed name no longer scans them all, and a long definition with many inlined calls
  no longer takes time that grows with the square of its size.
  Contributed by @pyrex41 in [#15](https://github.com/tizoc/shen-jit/pull/15).
- Many threads waiting on sockets use far less CPU: giving up the runtime lock wakes the next thread, not every
  waiting one, so 1000 such threads no longer take over the machine.

### Fixed

- `handle.close` invalidates the handle even if its release function raises, so nothing can keep using the memory
  that function freed.
- Under `SHEN_JIT_MAX_HEAP`, a vector or string of 256 KB or more no longer raises `out of memory` with the heap nearly
  empty, as it did for good once the heap had grown past half the limit. The process can use more memory at the limit
  as a result, up to about three times it.
- Writing to a closed pipe raises an error that a program can catch, instead of ending the process. So
  `shen-jit script f | head` can now print `write-byte: Broken pipe` to stderr and exit with status 1.
- A `c#N;` escape past 255 in a string, such as `c#955;`, no longer fails to load: `n->string` gives a Unicode scalar
  value's UTF-8 bytes.
- File read errors raise instead of looking like end of file: whole-file reads no longer return empty or
  partial data on failure, and `read-byte` reports failed file reads.
- Loading code with more than 255 parameters or call arguments, or a capture index above 255, reports which limit
  was exceeded. Reported by @pyrex41 in [#18](https://github.com/tizoc/shen-jit/pull/18).
- The error for defining a function with a system function's name ends its line, as the kernel's does.

## [0.4] - 2026-11-06

### Added

- `make test-differential` runs each primitive over generated values, however it is compiled and through C, and
  `make differential-scheme` lists what differs from Shen/Scheme.

### Changed

- Moved to the Shen kernel 43.4, from 43.2.
- Moved to Shen/Scheme 0.54, from 0.53, as the other host that can build a checkout, and what `make bench` compares
  against.
- Compiled code keeps more values in registers between instructions, which speeds up small interpreters and other code
  that works on values it has just taken apart.
- Compiling a long literal list takes far less, and with constant elements the list uses one frame slot instead of one
  per element.
  Contributed by @pyrex41 in [#10](https://github.com/tizoc/shen-jit/pull/10) and
  [#11](https://github.com/tizoc/shen-jit/pull/11).

### Fixed

- `define` no longer fails on a `cond` with no true clause. The definition compiles, and raises an error when no
  clause applies.
- `absvector` too large for `SHEN_JIT_MAX_HEAP` gave a handler `[]`, on which `error-to-string` failed, instead of
  an "out of memory" error.
- `absvector` with a length of 2^56 or more crashed. It now raises an error from 2^48 up, as `shen-jit.bytes` does.
- `shen-jit.pvar` and `shen-jit.pvar-offset` raised past a `trap-error` in the same function whose handler ignores
  the error.
- `write-byte` and `close` raise an error when the write fails, as on a full disk, instead of losing the data silently.

## [0.3] - 2026-11-06

### Added

- Memory outside the heap: `shen-jit.pointer-sized` makes a C pointer readable and writable in place, with
  the same functions as a byte buffer, each access checked against the length stated. `lib/memory.shen`
  allocates and frees such memory.
- `shen-jit.s32`, `s64`, `f32` and `f64` and their stores, on byte buffers too, and `shen-jit.pointer!`.
- `lib/mmap.shen`: all of a file as memory, on each system, with `mmap.read`, `mmap.read-write`, `mmap.create`
  and `mmap.close`.
- `lib/handle.shen`: memory that releases itself once nothing reaches it, with `handle.wrap`, `handle.close` and
  `handle.sweep`, over `shen-jit.pointer-guard`, `shen-jit.pointer-owner` and `shen-jit.pointers-dead`.
- `shen-jit.collect` collects now.
- `shen-jit.pointer-read-only` makes a pointer that raises when stored to, which is what `mmap.read` gives.
- Real registers in native code written by hand: `real`, `f64!`, `jump-unless` and `return-real` keep doubles
  unboxed in loops that call nothing, and `loop` and `again` make those loops, which can nest.
- Word registers there too: `word`, `jump-unless-word`, `return-word`, `word-box`, and `u8!` to `u64!` keep 64-bit
  integers that wrap, for hashes and random numbers, and as indices with no tag to check.
- `make bench-numeric` runs numeric programs and a path tracer in C and in Shen.
- `make test-thorn` runs THORN, from the kernel, with no time limit, and checks its inference counts and what it leaves
  unproved, which Shen/Scheme also gives.
  Contributed by @pyrex41 in [#9](https://github.com/tizoc/shen-jit/pull/9).
- The rendered guide now has how Shen/JIT works, its semantics, its instructions and calling C as pages of
  their own.

### Changed

- Arithmetic and comparisons on reals, and division, compile inline.
- A loop that calls nothing works out the memory it reads and stores through once, on the way in.
- In native code, machine registers go to what the deepest loops use most, whatever the order of the names, and
  an access to memory reached at one width takes one comparison.
- New objects now always go in the same memory, so a program that allocates uses much less of it, and allocates
  faster where two semispaces taking turns outgrew the cache. A process that only starts takes about 2 MB more.
- On x86-64 outside Windows, a loop that calls nothing keeps up to four values in registers, where it was two.
- The heap grows with what is live, not by doubling, so a program holding a lot of data no longer slows down as it
  nears the next doubling. Such a program can use more memory than before, at most about 1.7 times.
- `get-time` takes about half as long, as it no longer looks up the symbols `run` and `unix` at each call. THORN asks
  for the time at every predicate call.
  Contributed by @pyrex41 in [#8](https://github.com/tizoc/shen-jit/pull/8).

### Fixed

- `=`, `<`, `>`, `<=` and `>=` now compare an integer with a real exactly. From 2^53 up the integer was rounded to a
  double first, so `=` was not transitive, unification could depend on the order of its arguments, and two keys that
  were `=` could have different hashes.
  Contributed by @pyrex41 in [#6](https://github.com/tizoc/shen-jit/pull/6).
- `=` no longer crashes on terms nested deeper than the C stack, in the head of a pair or in an absvector. A cyclic
  term still ends the process, now with a message.
  Contributed by @pyrex41 in [#7](https://github.com/tizoc/shen-jit/pull/7).
- An integer literal too big for a fixnum, and one with a large exponent such as `1e300`, now reads as the
  nearest real. They could land slightly off it, as `1e100` read as `1.0000000000000006e100`.
- A burst of new symbols, such as from `gensym` in a loop, no longer slows every later collection for as long as
  the process runs.

## [0.2] - 2026-11-05

### Added

- A checkout now builds on Linux arm64, from `make deps`.

### Changed

- A checkout now builds with the previous release of Shen/JIT, which `make deps` fetches. Shen/Scheme can
  still build it, with `make BOOTSTRAP=...`, and makes the same generated files.
- The guide is centered on wide screens.

## [0.1] - 2026-11-05

### Added

- Initial release

[Unreleased]: https://github.com/tizoc/shen-jit/compare/v0.20...HEAD
[0.20]: https://github.com/tizoc/shen-jit/compare/v0.19...v0.20
[0.19]: https://github.com/tizoc/shen-jit/compare/v0.18...v0.19
[0.18]: https://github.com/tizoc/shen-jit/compare/v0.17...v0.18
[0.17]: https://github.com/tizoc/shen-jit/compare/v0.16...v0.17
[0.16]: https://github.com/tizoc/shen-jit/compare/v0.15...v0.16
[0.15]: https://github.com/tizoc/shen-jit/compare/v0.14...v0.15
[0.14]: https://github.com/tizoc/shen-jit/compare/v0.13...v0.14
[0.13]: https://github.com/tizoc/shen-jit/compare/v0.12...v0.13
[0.12]: https://github.com/tizoc/shen-jit/compare/v0.11...v0.12
[0.11]: https://github.com/tizoc/shen-jit/compare/v0.10...v0.11
[0.10]: https://github.com/tizoc/shen-jit/compare/v0.9...v0.10
[0.9]: https://github.com/tizoc/shen-jit/compare/v0.8...v0.9
[0.8]: https://github.com/tizoc/shen-jit/compare/v0.7...v0.8
[0.7]: https://github.com/tizoc/shen-jit/compare/v0.6...v0.7
[0.6]: https://github.com/tizoc/shen-jit/compare/v0.5...v0.6
[0.5]: https://github.com/tizoc/shen-jit/compare/v0.4...v0.5
[0.4]: https://github.com/tizoc/shen-jit/compare/v0.3...v0.4
[0.3]: https://github.com/tizoc/shen-jit/compare/v0.2...v0.3
[0.2]: https://github.com/tizoc/shen-jit/compare/v0.1...v0.2
[0.1]: https://github.com/tizoc/shen-jit/releases/tag/v0.1
