# Command line and debugging

## Running programs

```sh
shen-jit                               # the REPL
shen-jit script prog.shen a b          # *argv* is ["prog.shen" "a" "b"]
shen-jit eval -l prog.shen -e '(main)' # load a file, evaluate an expression
```

On Windows, the wide command line is converted to UTF-8 before arguments enter Shen, including
programs made with `shen-jit.save-executable`.

The commands come from the kernel's launcher (`shen-jit --help`), with `-m` and `build` from Shen/JIT:

| Command | What it does |
| --- | --- |
| `repl` | The interactive REPL, and the default |
| `script FILE [ARGS]` | Runs FILE, with `*argv*` set to `[FILE \| ARGS]`. FILE can be a module's `.shenmod` |
| `eval ARGS` | Evaluates, from left to right: `-e TEXT`, `-l FILE`, `-m MODULE`, `-s KEY VALUE`. `-e` and `-s` evaluate every form their text reads as and take the last value, so `-e '(defstruct point x y)'` defines all of the struct. `-q` silences output, and `-r` starts the REPL afterwards. `*argv*` has no value here |
| `build FILE.shenmod` `[-o OUTPUT]` `[--open]` | Writes an executable of the module FILE describes, which runs the function its `main` names: see [Modules](modules.md) |
| `build FILE.shenmod` `[-o OUTPUT]` `--closed` `[--keep FUNCTION]` `[--dispatch CALLER FUNCTION]` | The same, with only what `main` can reach: see [Closed builds](modules.md#closed-builds) |

When a definition takes too many inferences to check, the message gives the name, the
file if loaded from one, and the limit in effect during that check.

```text
maximum inferences exceeded while checking client.read in client.shen (limit 1000000)
```

Programs that trap this error can match the prefix `maximum inferences exceeded`.
The checker can exhaust its budget while looking for a way to type an invalid expression.
Check the named definition first. The count covers the whole file in a
[module](modules.md#descriptors), so earlier definitions can also contribute.

An error that nothing catches, or an unknown argument, ends the process with status 1.

Options for Shen/JIT itself go before the command:

| Option | What it does |
| --- | --- |
| `--seal` | Seals user definitions too: see [Sealing](language.md#sealing) |
| `--save IMAGE` | After `eval` or `script` returns, writes the heap to IMAGE, so what they defined loads with the kernel: see [Saving a program](programs.md#saving-a-program). `-q` and the script's `*argv*` are not saved |
| `--version` | Prints the version |

A script whose first line starts with `#!` can run directly, with Shen/JIT on your `PATH`, and `load` skips that
line. This does not work on Windows.

`(shen-jit.at-end F)` registers `F`, a function of no arguments, to run once as the isolate that registers it ends,
after its function returns or raises.

```shen
#!/usr/bin/env -S shen-jit script
(output "~A~%" (tl (value *argv*)))
```

## Debugging

An uncaught error in running code prints a backtrace, including inlined
functions. This also works in open and closed executables.

```text
shen-jit: uncaught error: hd: 1 is not a pair
  in inner
  in outer
```

| Function | What it does |
| --- | --- |
| `(shen-jit.backtrace)` | The names of the active functions, innermost first |
| `(shen-jit.code F)` | The bytecode of F, a function defined after startup, not by a library that comes with Shen/JIT ([Modules](modules.md#loading)) |
| `(shen-jit.collect)` | Collects now |
| `(shen-jit.trim-heap)` | Collects now and asks the OS to reclaim unused heap and guest stack pages in this isolate |
| `(shen-jit.exit N)` | Ends the process with exit status N |

Use `(shen-jit.trim-heap)` after a large job if the process will sit idle.
It frees spare large blocks and returns `true` if the OS accepted all page
requests or there were no pages to release. A `false` result means some
requests failed. The heap keeps its capacity. A stack that grew beyond
512 KiB can shrink and grow again. If a macOS stack remap fails, the stack
stays capped at the prefix known to be writable. Native code stays in place.
On macOS, the builder also releases any empty heap reservation kept for the
next isolate (about 24 GiB of address space, with a 128 KiB allocation area).
On macOS, trimming can temporarily raise peak memory while the collector
copies live objects into fresh pages. Trimming between jobs can slow the
next one down as it touches released pages again.

```repl
(0-) (define twice X -> (+ X X))
(fn twice)

(1-) (shen-jit.code twice)
[defun twice [code twice 1 4 [] [[prim 3 + 2 2] [return 3]] [] [[V8] [+ V8 V8]]]]
```

### Tracing calls

Use `(track F)` to print the arguments and result of each call to an open
Shen definition. Use `(tracked)` to list those functions and `(untrack F)`
to stop. With `(step +)`, each input and output waits for a key. Type
`^` to abort. Use `(step -)` to resume without pauses.

Tracking keeps the original procedure and bytecode.
Tracing a
recursive function can use more stack because each call waits to print
its result. Redefining the function ends its trace.

Only the builder traces calls. Change tracking while no workers are
running. Sealed functions and functions without retained definitions
cannot be tracked. Saved programs and images start with no active traces.

### Profiling

For where the time goes, `SHEN_JIT_PROFILE=1` prints a
flat profile at exit, and `SHEN_JIT_STATS=1` prints the collector's work and the live heap by type.

### Source files in backtraces

A frame prints as `in NAME`, with an optional repetition count. File
tracking adds ` @ FILE`. The offline tools print ` @ FILE:LINE`, where
the line is the start of the definition, counted from one. They can
also annotate a names-only trace. For a shipped program, keep an
[external map](#optional-source-maps) with the executable.

Set `SHEN_JIT_TRACE_SOURCES=1` to include filenames for definitions
loaded during this run. The optional [source trace filter](#annotate-a-backtrace)
adds line numbers and excerpts from a matching index.

```sh
SHEN_JIT_TRACE_SOURCES=1 build/shen-jit eval -m lib/json.shenmod -e '(json.parse "[" [])'
```

```text
shen-jit: uncaught error: json: byte 1: unexpected end
  in json.scan-fail @ lib/json.shen
```

Tracking keeps a file path per installed definition for the life of the
builder. It also records which procedures were installed when the JIT
compiled inlined calls. Leave it off when measuring memory use.
Workers share the installed paths. Saved programs start without them.
Only a top-level `define` from the loader gets a path. Generated
definitions from `defprolog`, `defcc` and `datatype`, and dynamic
definitions from `eval`, have no such marker. `shen-jit.backtrace` still returns names alone.

### Annotate a backtrace

For a saved executable, the [source map tool](#optional-source-maps)
pairs the index with the binary and checks both before annotating a log.

Use the same source revision and modules as the failing program. After
`make source-index`, build the index once and keep it alongside the logs.
The middle command below deliberately passes incomplete JSON.

```sh
build/shen-jit script tools/source-index.shenmod --excerpts lib/json.shenmod > build/sources.jsonl
build/shen-jit eval -m json -e '(json.parse "[" [])' 2> build/error.log
build/shen-jit script tools/source-trace.shenmod build/sources.jsonl < build/error.log
```

```text
shen-jit: uncaught error: json: byte 1: unexpected end
  in json.scan-fail @ lib/json.shen:18
    (define scan-fail
```

The location points to the opening of the definition. The failing
expression can be elsewhere in its body. Omit `--excerpts` for locations
alone. With it, the index includes source text from the first line of
each definition, clipped at a UTF-8 boundary after at most 120 bytes.
Check for sensitive text before sharing it.

The filter reads a definition index of up to 64 MiB and standard input.
It needs neither Tree-sitter nor the source files. It matches printed
`  in NAME` lines by qualified function name, marks multiple definitions
as ambiguous and skips unknown or potentially truncated names. A stale
or incomplete index can give a misleading match after redefinition.
To distinguish two definitions with the same name, use
[`SHEN_JIT_TRACE_SOURCES=1`](#debugging) on the failing command.
Pass the same source or descriptor path to both commands. For instance,
use `-m lib/json.shenmod` with the index above. A frame ending in
`@ lib/json.shen` matches that exact file and becomes
`@ lib/json.shen:18`. Different path spellings stay unmatched.
Multiple definitions in one file can still be ambiguous.

The filter cannot recover missing frames, such as callers removed by
tail calls.

### Optional source maps

To look up a crash after shipping an executable, keep its source map
with the build artifacts. From a checkout with Python 3, build the
[Shen source index](tree-sitter.md#index-shen-definitions) tools once.
This example deliberately calls `hd` on a number.

```sh
make source-index
echo '(define demo.main -> (hd 1))' > build/demo.shen
echo '(shen.module (version 1) (name demo) (main demo.main) (sources tc- "demo.shen"))' > build/demo.shenmod
python3 tools/source-map.py build build/demo.shenmod --closed -o build/demo
build/demo 2>build/demo.log
python3 tools/source-map.py trace build/demo <build/demo.log
```

```text
shen-jit: uncaught error: hd: 1 is not a pair
  in demo.main @ build/demo.shen:1
```

The wrapper runs the ordinary builder and writes `build/demo.shenmap`
separately. It requires `-o` and accepts the usual `--open`, `--closed`,
`--keep` and `--dispatch` options. On Windows give the output a `.exe`
suffix. The executable runs on its own. Ordinary `shen-jit build` skips
the map entirely.

For an existing executable, including one written by
[`shen-jit.save-executable`](programs.md#saving-a-program), supply its matching
descriptor or source files. Add `--excerpts` to either `build` or
`create` to keep the first line of each definition.

```sh
python3 tools/source-map.py create build/demo build/demo.shen --excerpts
```

The compressed map contains qualified names, file paths and definition
lines from the indexed sources and their declared dependencies. Even
a closed build can have entries for unused functions. Keep maps private
if the paths or excerpts are sensitive. The uncompressed index limit is
64 MiB.

`trace` reads the saved executable without running it, verifies the
SHA-256 hashes of the executable and index, then passes the log to the
[trace filter](#annotate-a-backtrace). Use `--map PATH`
to read a separately archived map. Tracing needs the tools and Shen/JIT,
but no grammar or original program sources. If signing changes the
binary, use `create` after signing. Keep the matching source revision
when creating maps. Identical executable bytes can come from sources
with different line breaks. A name can also have several definitions,
in which case the filter reports ambiguity.

## Environment variables

| Variable | What it does |
| --- | --- |
| `SHEN_JIT_IMAGE` | An image to load instead of the executable's own, unless that is a program's, with an entry point |
| `SHEN_JIT_PATH=DIRS` | Directories to look for modules in, before the installation's `lib/`, separated by `:`, or `;` on Windows ([Modules](modules.md)) |
| `SHEN_JIT_TRACE_SOURCES=1` | [Show source files](#debugging) for definitions loaded by the builder |
| `SHEN_JIT_SEAL=1` | The same as `--seal` |
| `SHEN_JIT_SEMISPACE=SIZE` | Starts the heap at SIZE bytes (with K, M or G; anything that is not a size is refused) instead of 32 MB, or at what the image needs if that is more: what a collection keeps and the room for new objects add up to this. It still grows with live data, up to 64 GiB, or stays at SIZE if that is more. Less collects more often and uses less memory |
| `SHEN_JIT_MAX_HEAP=SIZE` | Limits the heap to SIZE bytes (with K, M or G; anything that is not a size is refused). The heap starts no larger than SIZE, unless the image or `SHEN_JIT_SEMISPACE` needs more, which raises SIZE to that. What the heap holds stays below SIZE, and an allocation past that raises `out of memory`. The collector copies, so the process can use two to three times SIZE: vectors and strings of 256 KB or more stay apart, uncopied, and count once |
| `SHEN_JIT_PROFILE=1` | Samples the program and prints a flat profile to stderr at exit, naming both Shen and C functions. Not on Windows |
| `SHEN_JIT_CLOSED_COMPRESS=1` | Opt in when building a closed executable to pack one repeated heap word run. Expansion adds work at startup. Off by default |
| `SHEN_JIT_CLOSED_REPORT=1` | Show the 20 largest entries and their retention paths in a [closed build](modules.md#closed-builds). Use `all` for the full list |
| `SHEN_JIT_STATS=1` | Reports [memory use](performance.md#measuring), collections, roots and native code at exit. An isolate ending the program skips the builder’s heap census |
| `SHEN_JIT_PERF_MAP=1` | Writes `/tmp/perf-PID.map`, so external profilers can name compiled code |
| `SHEN_JIT_GC_STRESS=N` | Collects after every N words allocated and overwrites the old space, for testing |
| `SHEN_JIT_SLOW_PRIMS=1` | Sends every primitive to C, for testing |

`SHEN_JIT_PROFILE`, `SHEN_JIT_STATS`, `SHEN_JIT_PERF_MAP` and `SHEN_JIT_SLOW_PRIMS` are on when set to anything, even 0.
