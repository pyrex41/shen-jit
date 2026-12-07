# Shen/JIT guide

A native implementation of [Shen](https://shenlanguage.org): every function compiles to machine code, with no host
language underneath.

Shen is a functional language with pattern matching, optional static types, macros and an embedded Prolog,
built on a small core called KLambda. Shen/JIT lowers KLambda to a register bytecode, and a baseline JIT turns
each function into native code the first time it is called. Its lowerer is written in Shen, and compiles
itself. Programs start in a few milliseconds from a heap image carried inside the executable, which is a single
file of about 1.7 MB.

## Start

### Install

Each [release](https://github.com/tizoc/shen-jit/releases) has an archive for each platform, holding two
executables, the optional libraries, this guide, the example applications and the tests: `shen-jit`,
`shen-jit-stlib`, which has the [standard library](#the-standard-library) loaded, `lib/`, `include/`,
`guide/index.html`, `example-apps/` and `tests/`.

| Platform | Archive | Can load C libraries |
| --- | --- | --- |
| macOS, arm64 | `shen-jit-VERSION-macos-arm64.tar.gz` | Yes |
| Linux, x86-64 | `shen-jit-VERSION-linux-x86_64.tar.gz` | Yes |
| Linux, arm64 | `shen-jit-VERSION-linux-arm64.tar.gz` | Yes |
| Linux, x86-64, static | `shen-jit-VERSION-linux-x86_64-static.tar.gz` | No |
| Linux, arm64, static | `shen-jit-VERSION-linux-arm64-static.tar.gz` | No |
| Windows 10 or later, x86-64 | `shen-jit-VERSION-windows-x86_64.zip` | Yes |

On Linux, take a dynamic build unless your system is too old for it or has a different C library: those are
built against an old glibc so that they run on newer ones. A static build runs anywhere, but cannot
[call C](#calling-c). The executable is the whole installation, so copy it anywhere, such as a directory on your
`PATH`, unless you use the libraries in `lib/`: keep that directory beside the executable, or name it in
`SHEN_JIT_PATH` ([Modules](modules.md)).

```sh
tar xzf shen-jit-VERSION-linux-x86_64.tar.gz
cd shen-jit-VERSION-linux-x86_64
./shen-jit --version
```

If macOS refuses to run a downloaded executable, clear its quarantine: `xattr -dr com.apple.quarantine .` in the
directory you unpacked.

#### From source

A release's source tarball needs only a C11 compiler (clang or gcc), `make` and a POSIX system with the maths
library: on Debian or Ubuntu, `apt install gcc make`. It carries, in `generated/`, the files that take an earlier
Shen to make.

```sh
tar xzf shen-jit-VERSION.tar.gz
cd shen-jit-VERSION
make                              # build/shen-jit
make stlib                        # build/shen-jit-stlib
make install PREFIX=/usr/local    # copies build/shen-jit to PREFIX/bin
```

`make install` copies only `shen-jit`, under `DESTDIR` if that is set. It leaves out `shen-jit-stlib` and the libraries in `lib/`,
which an installed executable finds through `SHEN_JIT_PATH`.

`make release` makes the same executable without the runtime's symbols and debug information, which take about 5% of
it on macOS, and over half on Linux, with gcc's. `make STATIC=1`
links statically, for an executable that runs anywhere and cannot load libraries.

The JIT maps memory that is writable and executable, so a system that forbids that will not run it.

A checkout also needs what makes the generated files, the Shen kernel and an earlier release of Shen/JIT.
[`make deps`](#building-and-testing) fetches both.

#### On Windows

Shen/JIT builds natively on 64-bit Windows 10 or later, with gcc in [MSYS2](https://www.msys2.org)'s UCRT64
environment:

```sh
pacman -S --needed make diffutils mingw-w64-ucrt-x86_64-gcc
make release stlib    # from a source tarball: build/shen-jit.exe, build/shen-jit-stlib.exe
```

The executable is statically linked and runs from PowerShell or cmd with nothing else installed.

- **Ctrl-C** works as elsewhere. To end the REPL from a console, use Ctrl-Z then Enter, or `(shen-jit.exit 0)`:
  Ctrl-D is not the end of input there.
- **Not available:** `SHEN_JIT_PROFILE`, and scripts that run directly through `#!`.
- **`(get-time run)`** is elapsed time, not processor time.
- **File names** are UTF-8, as elsewhere: one outside ASCII, given to `open`, `load`, `-l`, `build`, `SHEN_JIT_PATH` or
  `SHEN_JIT_IMAGE`, or in the directory the executable runs from, reaches Windows as UTF-16.
- **Non-ASCII text** at the console has not been tested.

### First steps

With no arguments, `shen-jit` starts the REPL.

```repl
(0-) (+ 1 2)
3

(1-) (define greet Name -> (cn "hello, " Name))
(fn greet)

(2-) (greet "world")
"hello, world"

(3-) (map (+ 1) [1 2 3])
[2 3 4]
```

Errors name the value they are about, and show where they happened:

```repl
(4-) (define test X Y -> (+ X Y))
(fn test)

(5-) (test 1 "A")
"A" is not a number
  in test
```

- **Ctrl-C** stops a running evaluation, or a program waiting for input or on a channel, and returns to the prompt.
  At the prompt it drops what you have typed of an expression. It is raised again at every check until the prompt's
  own handler has it, so a program's handlers cannot clean up; the prompt then kills the isolates the evaluation
  spawned, which end at their next channel operation or `isolate.check-kill`, and those spawned by earlier inputs
  go on.
- **Ctrl-D** ends the REPL. On Windows, use Ctrl-Z then Enter, or `(shen-jit.exit 0)`.
- **Line editing:** the REPL has none of its own. For history and arrow keys, run it under
  [rlwrap](https://github.com/hanslub42/rlwrap): `rlwrap shen-jit`.

### Running programs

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
| `build FILE.shenmod [-o OUTPUT] [--open]` | Writes an executable of the module FILE describes, which runs the function its `main` names: see [Modules](#modules) |
| `build FILE.shenmod [-o OUTPUT] --closed [--keep FUNCTION] [--dispatch CALLER FUNCTION]` | The same, with only what `main` can reach: see [Closed builds](modules.md#closed-builds) |

An error that nothing catches, or an unknown argument, ends the process with status 1.

Options for Shen/JIT itself go before the command:

| Option | What it does |
| --- | --- |
| `--seal` | Seals user definitions too: see [Sealing](#sealing) |
| `--save IMAGE` | After `eval` or `script` returns, writes the heap to IMAGE, so what they defined loads with the kernel: see [Saving a program](#saving-a-program). `-q` and the script's `*argv*` are not saved |
| `--version` | Prints the version |

A script whose first line starts with `#!` can run directly, with Shen/JIT on your `PATH`, and `load` skips that
line. This does not work on Windows.

`(shen-jit.at-end F)` registers `F`, a function of no arguments, to run once as the isolate that registers it ends,
after its function returns or raises.

```shen
#!/usr/bin/env -S shen-jit script
(output "~A~%" (tl (value *argv*)))
```

## The language

### Shen in brief

Everything in this section is standard Shen, and the [Shen site](https://shenlanguage.org) teaches the language. A
short taste, starting with functions defined by pattern matching:

```shen
(define total
  [] -> 0
  [X | Xs] -> (+ X (total Xs)))

(total [1 2 3])    \\ 6
```

Static typing is optional, and `(tc +)` turns it on:

```repl
(0-) (tc +)
true

(1+) (define inc {number --> number} X -> (+ X 1))
(fn inc) : (number --> number)

(2+) (inc 1)
2 : number

(3+) (inc "a")
type error
```

The module `numbers` adds two kinds of number for typed code, `fixnum` and `float`, each with its own operators,
`fx+` and `fl+` and the rest, and conversions to and from `number` ([Numbers by kind](numbers.md)). The module
`floats` adds arrays of doubles, unboxed, which typed code reads and writes in registers by element
([Arrays of doubles](floats.md)), `word` 64-bit words, whose arithmetic wraps, which typed code keeps in
registers too ([64-bit words](word.md)), and `words` arrays of them, read by element ([Arrays of words](words.md)).
The module `bignum` adds bignums, integers of any size, for typed code and untyped code alike ([Bignums](bignum.md)).
`refine` adds conditions on what functions are given, such as an index being inside its buffer or a list being sorted,
that are proved as typed code is checked; it is experimental ([Conditions, proved](refine.md)).

Prolog and a compiler-compiler are built in:

```shen
(defprolog parent
  ann bob <--;
  bob cid <--;)

(defprolog grandparent
  X Z <-- (parent X Y) (parent Y Z);)

(prolog? (grandparent ann cid))    \\ true

(defcc <digits>
  0 <digits> := [0 | <digits>];
  1 <digits> := [1 | <digits>];
  <e> := [];)

(compile (fn <digits>) [1 0 1])    \\ [1 0 1]
```

### Managed structs

`defstruct` replaces numbered `absvector` slots with named fields and ordinary generated functions.
It is available at startup. In a source file:

```shen
(defstruct entry
  key
  (mutable value))

(define value-of
  (:entry value <- V ...) -> V)

(let E (:entry value <- 42 key <- "answer")
  (do (entry.value-> E 43)
      (value-of E)))    \\ 43
```

`(:entry f <- V ...)` constructs a record with labelled fields in any order, and as a pattern matches
one, with `...` leaving out the fields it does not name. One function can match records of several
structs, a clause each, and `(struct.union shape circle rect)` makes such a set a type for typed code.

Use `_` for an anonymous field. For example, `(defstruct (box A) (_ : A))` declares a struct that
can be constructed as `(:box 42)` and matched as `(:box Value)`. An anonymous struct takes every
field in declaration order, and all its fields are immutable.

Fields are read-only by default; mutable fields get `->` setters that return the record. Fields may have
types, `(x : number)`, which typed code then checks, and a struct may take type variables as parameters,
`(defstruct (cell A) (value : A))`. A record prints
as `#<entry key: "answer" value: 43>`, or through a function of its own, `(printer F)`. Construction
allocates one managed vector and can trigger GC; field reads and writes allocate nothing on success.
The [struct reference](https://github.com/tizoc/shen-jit/blob/main/docs/structs.md) covers positional
constructors, construction and matching, namespace exports, reload rules and the current limitations.

### Cleaning up

`(shen-jit.finally Body Cleanup)` thaws Body, then Cleanup however Body ended, and gives Body's value.
`(shen-jit.on-error Body Cleanup)` thaws Cleanup only if Body raised, for something its caller keeps once Body
returns, as a function that opens one does. Either way the error raised is Body's, after Cleanup, and one that
Cleanup raises too is added to its message, as in `"body; cleanup: close"`, so that it is neither lost nor put in
Body's place.

```shen
(define first-byte
  Path -> (let S (open Path in)
            (shen-jit.finally (freeze (read-byte S)) (freeze (close S)))))
```

Their type is `(lazy A) --> (lazy B) --> A`. The libraries' scopes, such as `sqlite.with-database`, are built on
them.

### Sealing

Kernel and port functions are sealed, and so are the definitions of the [libraries](modules.md) that come with
Shen/JIT, wherever they load: calls to them are direct, and redefining one raises an error:
`F is sealed and cannot be redefined`, or for the names the kernel exports, `F is a system function`. Your definitions are open: you can redefine them at any time, and their
callers see the new definition.

With `--seal`, `SHEN_JIT_SEAL=1` or `(shen-jit.seal +)`, new definitions are sealed too, so calls to them are
direct, and they cannot be redefined. `(shen-jit.seal -)` turns that off. This gains little, as open calls are
inlined too, and patched when a function is redefined.

### Differences from Shen/Scheme

- **Code holds only what the reader makes.** A definition whose code holds a value with no syntax, such as a vector
  put into a form given to `eval`, is refused, where Shen/Scheme keeps the value as a constant.
- **No stlib in the default image.** Only the kernel and its extensions for features, programmable pattern matching, namespaces and the launcher are in use: see
  [The standard library](#the-standard-library).
- **Integers are 62-bit, without bignums.** An integer result outside that range raises `integer overflow`, where
  Shen/Scheme goes on in bignums. Floats are IEEE doubles, as there. The module `bignum` gives
  [bignums](bignum.md), with operations of their own.
- **Sealing.** Internal kernel functions cannot be redefined, where Shen/Scheme accepts such definitions.
- **Numbers hash by value.** A float and an integer that are `=` have the same `hash`, where Shen/Scheme's tells them apart.
- **No `thread`.** Shen/Scheme's `(thread Frozen)` is not provided. [Isolates](#isolates) run in parallel, each
  with a heap of its own.
- **Definitions are factorised,** as with `(factorise +)`: a guard that consecutive clauses share runs once, so
  guards should have no effects, and a vector pattern may read its first element before a clause that does not
  need it, which raises if that element was never set.
- **On Windows,** a few things differ: see [On Windows](#on-windows).

[docs/semantics.md](https://github.com/tizoc/shen-jit/blob/main/docs/semantics.md) defines the behaviour in full, and
marks each difference with *Deviation*.

## Isolates

An isolate runs a function of one argument that the program defined, on an OS thread of its own. Isolates share the
program's code and nothing else: each has its own heap, globals and property list, and they talk through channels.
They run on several cores at once, within one operating-system process;
[subprocesses](https://github.com/tizoc/shen-jit/blob/main/docs/processes.md) are other programs.

### Scopes

A scope keeps the isolates of a call from outliving it, and is the way to spawn them. `(isolate.scope F)` calls `F`
with a scope, in which `(isolate.spawn-in Scope G X)` runs `G` in an isolate of its own, with a copy of `X`, and
returns the isolate. Once `F` returns, the scope waits for each isolate spawned in it to end, and gives what `F` gave.

```shen
(define fib 0 -> 0 1 -> 1 N -> (+ (fib (- N 1)) (fib (- N 2))))
(define fib-of [N Out] -> (channel.send Out [N (fib N)]))

(let Replies (channel.new 4)
     Out (channel.sender Replies)
  (isolate.scope
    (/. Scope (do (map (/. N (isolate.spawn-in Scope fib-of [N Out])) [27 28 29 30])
                  (map (/. I (channel.receive Replies)) [1 2 3 4])))))
\\ [[27 196418] [28 317811] [29 514229] [30 832040]], in the order they finish
```

- **Failures:** if an isolate ends with an error, or is killed, the scope kills the others as soon as it sees it, and
  raises that error once all have ended. `isolate.spawn-in` raises it too, if it sees it first.
- **If `F` raises,** or the scope's wait does, it kills those still running, waits for each to end, and raises the
  same error. A kill of the isolate that waits does not cut the wait short: it raises "killed" once the wait is
  over, so that a scope in a killed isolate waits for its own too. After a Ctrl-C, the REPL kills what the input
  spawned instead.
- **A kill takes effect at a channel operation,** as [Ending and killing](#ending-and-killing) says: an isolate
  busy computing goes on until its next one, so the wait after a failure lasts until then.
- **A scope belongs to the isolate that made it:** spawning in it from another isolate, or once it has returned,
  raises. A scope that a server keeps open reads the monitors of those that have ended as it spawns more, so that it
  does not grow with each isolate it ever had.

[`lib/parallel.shen`](https://github.com/tizoc/shen-jit/blob/main/docs/parallel.md) gives `(parallel.map N F Xs)`,
which maps a function named `F` over `Xs` with at most `N` isolates, and returns once all have ended.

`(isolate.spawn F X)` spawns outside any scope: the isolate is the program's, and nothing waits for it or stops it
unless the program does, through a [monitor and a kill](#ending-and-killing). That suits a supervisor that keeps
track of its isolates itself, as the [HTTP listener](https://github.com/tizoc/shen-jit/blob/main/docs/http-listener.md)
does with its connections, or one isolate handed to other code to keep; elsewhere, use a scope.

### Channels

- **Channels:** `(channel.new N)` makes a channel that holds up to `N` messages, from 1 to 2^24, and returns its
  receive endpoint, which only the isolate that made it reads. `(channel.sender R)` gives a send endpoint, which can go
  anywhere.
  `channel.send` waits while the channel is full and `channel.receive` while it is empty;
  `(channel.receive-any [R1 R2 ...])` gives `[R Message]` from the first that has one, and
  `(channel.wait-any [R1 R2 ...] Ms)` gives `[ready R]` for the first that has a message or is closed, waiting at
  most `Ms` milliseconds, a whole number up to a day, or `[timeout]` if none has by then, and receives nothing.
- **Closing:** a sender's `(channel.close S)` ends the stream: the receiver gets what was queued, and then a receive
  raises "channel closed". `(channel.next R)` reads a stream instead, giving `[ok Message]` for each message and
  `[closed]` at its end. Inside a namespace, write the patterns as `(with-externals [ok] [ok Message])`
  and `(with-externals [closed] [closed])` to keep both tags literal. The receiver's close drops what is queued.
  Sending on a closed channel raises "channel closed". A channel is freed when its receiver closes it,
  reads its end, or ends, and not before.
- **What crosses:** an argument or a message is copied, with its sharing and cycles. Symbols are the same in every
  isolate, so a function goes by its name, and the isolate that gets it calls `(fn F)`. A lambda or `freeze` written in a
  definition and capturing nothing, `(fn add)` included, is made once, with the definition, and crosses by pointer.
  Other closures, `fn`'s of a name in a variable among them, streams and pointers are refused. A receive endpoint
  moves to a new isolate only in its argument, marked with `(channel.give R)`, and its old holder can no longer read it.
- **An isolate starts as a program does:** its globals are unbound and its property list is empty, so it takes what
  it needs from its argument. Only the program's first isolate, the builder, defines: `eval`, `load` and the like
  raise an error in any other. Its heap starts at 128 KB and grows; `SHEN_JIT_MAX_HEAP` and `SHEN_JIT_GC_STRESS`
  apply to each isolate's heap, and `SHEN_JIT_SEMISPACE` to the builder's alone.
- **The program is fixed while isolates run:** defining raises an error in the builder until every other isolate has
  ended, as a monitor tells, or a scope's return. Define everything first, then spawn. Isolates cannot compile either, so a program whose
  isolates parse with grammars calls `(grammar.finish)` before it spawns them, as `http.listen` does.
- **Symbols are shared:** a symbol made in any isolate is the program's, and stays for as long as it runs, so names
  that come from outside, such as a request's, belong in strings.

### Ending and killing

An isolate ends when its function returns, or raises an error that nothing catches, which is printed to stderr.
`(isolate.monitor I)` returns a receive endpoint that gets `[down I Reason]` when `I` ends, or at once if it has, and
is then closed, so that a second receive raises "channel closed", the reason being `normal`, the error's message,
`killed`, or `ended` for one that could not start or ended long enough ago that its record was used again.

`(isolate.kill I)` raises "killed" at `I`'s next channel operation, waking it if it waits on a channel, so that its
handlers can clean up; an isolate busy elsewhere goes on until then, or until it calls `(isolate.check-kill)`, as
socket waits, connecting included, and reading standard input do every 100 ms at most; on Windows, a kill reaches an
isolate waiting for standard input only once input comes. Killing the builder, or an isolate that has ended, does
nothing.

`(isolate.self)` is the isolate running. The program ends when the builder does, or when any isolate calls
`(shen-jit.exit N)`; if several end it at once, the first does, and its status is the program's.

### Starting several outside a scope

`(isolate.spawn-each F Args G)` spawns `F` with each of `Args`, each with a monitor, and gives `(G Started)`,
`Started` being `[[I | Monitor] ...]`. If a spawn fails, or anything after it raises, `G` included, it stops those it
started, as `(isolate.stop-each Started)` does: kills them, waits for each to end and closes the monitors, so that
none is left waiting on one that is gone. Unlike a scope, it does not wait for them once `G` returns: what `G` gives
back may hold isolates that go on, for its caller to end.

### Sharing data

`(isolate.share X)` copies `X` once, with its sharing and cycles, into storage outside every heap, and gives the copy,
which crosses to isolates by pointer rather than being copied again, as a large table many isolates read would. Any
isolate can share. Nothing changes a shared value: a store into one of its vectors or byte buffers raises, and a
shared dictionary cannot change. It is never freed. What cannot be sent cannot be shared.

### Types, namespaces and saving

- **Worker names.** `isolate.spawn-in`, `isolate.spawn` and `isolate.spawn-each` take an `(isolate.worker A)`.
  The name of a one-argument function with signature `A --> B` has this type. For example,
  if `double` takes a number, write `(isolate.spawn-in Scope double 21)` or
  `(isolate.spawn-each double [1 2 3] G)`. Shen checks the payload or each list element
  against `A`. Passing `(fn double)` or a lambda gives a type error. A helper that forwards
  a worker can declare its parameter as `(isolate.worker A)`.
- **Types and namespaces.** An isolate has type `isolate`, a scope `isolate.scope`, and endpoints have types
  `(receiver A)` and `(sender A)`, where `A` is the message type. Results have datatypes including
  `isolate.down` for a monitor's message, whose reason is an `isolate.reason`, `isolate.started` for what
  `spawn-each` gives, and `(channel.next A)`, `(channel.got A)` and `(channel.ready A)` for what `channel.next`,
  `channel.receive-any` and `channel.wait-any` give. `isolate` and `channel` are namespaces: their functions are
  system functions, which any namespace names as they are, and a client can also write `(use channel => c)` and
  `(c.send S X)`. In a namespace, keep the types `isolate`, `receiver` and `sender`, and the tags `ok`, `closed`,
  `ready`, `timeout`, `down`, `normal`, `killed` and `ended`, with `externals`.
- **Endpoint and reason types.** `channel.close` expects a `(channel.endpoint A)`, so it accepts
  either a receiver or a sender carrying `A`. A mixed list `[R S]` typechecks when a function
  expects or returns `(list (channel.endpoint A))`. Given a receiver `R` and a sender `S`,
  `(length [R S])` alone leaves the element type open. Use `(length (endpoints R S))`
  with the helper below. In `[down I Reason]`, the expected `isolate.reason` type accepts a string.

  ```shen
  (define endpoints
    {(receiver A) --> (sender A) --> (list (channel.endpoint A))}
    R S -> [R S])
  ```

- **Saving:** `shen-jit.save-executable` refuses while other isolates run, and in any isolate but the builder.
  `--save` writes the builder's image even so, as the program ends then: what isolates hold is not saved, and what
  they add to the program meanwhile waits until the image is written. An endpoint or isolate saved in an image
  belongs to the run that saved it: once loaded, a receive on it raises "channel closed".

## Shipping programs

### The standard library

`shen-jit` leaves the kernel's standard library out. `shen-jit-stlib` has it already loaded: maths, rationals,
complex numbers, numerals, lists, strings, vector macros, pretty printing, files and tuples. It is about 2 MB, and
starts in about the same time.

```sh
shen-jit-stlib eval -e '(prime? 7)'    # true
```

The names it exports are system functions, so a program running on it cannot `define` its own `take` or `drop`.
That is why it is not in the default image.

It is the kernel's precompiled `klambda/stlib.kl`, which a source tarball carries as `generated/stlib/stlib.kl`. The kernel's build of that file
leaves out Encrypt, Regex, Calendar, Data and Tk, whose sources are in its `lib/`. Any binary can load that file and
save itself, which is all `make stlib` does. To add a library or a program of your own, see
[Saving a program](#saving-a-program).

```sh
shen-jit script tools/stlib.shen stlib.kl shen-jit-stlib
```

### Modules

A program can say how it is put together: a file `NAME.shenmod` names the modules it needs loaded first and its
own sources, and `eval -m` loads it, those first, each once ([Modules](modules.md)):

```shen
(shen.module
  (version 1)
  (name app)
  (requires json)
  (sources tc+ "app.shen"))
```

```sh
shen-jit eval -m app/app.shenmod -e '(app.main)'
```

A name such as `json` or `report/format` is looked for in the directories of `SHEN_JIT_PATH`, then in the
installation's `lib/`.

A descriptor that names an entry point, `(main app.main)`, builds into an executable: `shen-jit build
app/app.shenmod -o hello` writes `hello`, which runs `app.main` with its arguments in `*argv*`, as a [saved
program](#saving-a-program) does. Its definitions are sealed, so calls between them are direct and none can be
redefined, unless `--open` is given, which leaves only the libraries' sealed. `-o` names the file, by default the
last part of the module's name, `app`, or `app.exe` on Windows; here `app` is the module's own directory, so the
file needs another name. A module's typed sources see the rules of the modules it requires, not those of others, so
it typechecks the same way whatever else is loaded. A program whose descriptor says `(typed)` is built with its
types, keeping floats in registers in numeric loops, and always sealed, and a library whose descriptor says it is
compiled so wherever it loads ([Typed programs](modules.md#typed-programs)).

With `--closed` the executable holds only what `app.main` can reach, and is refused if that can evaluate or define
anything ([Closed builds](modules.md#closed-builds)).

Typed clients can construct a result with `(result.ok V)` or `(result.err E)` and match it with
`(:result.ok X)` or `(:result.err E)`. When building similar tuple rows from values of
different member types, `map` can establish their common type once.
See [Common types in typed clients](modules.md#common-types-in-typed-clients).

### Saving a program

A program can write its own binary, with nothing but the `shen-jit` it runs on. The result is about 1.7 MB, and
more with the libraries it loads; on Linux, more again unless the one running comes from `make release`, as gcc's
debug information comes along.

```shen
(define main -> (output "hello ~A~%" (hd (tl (value *argv*)))))
(shen-jit.save-executable "hello" main)
```

```sh
shen-jit eval -q -l hello.shen
./hello world    # hello world
```

- **It runs the entry point,** a function of no arguments, instead of the launcher. All its arguments are its own,
  in `*argv*` after its name, and its exit status is 0 unless it calls `shen-jit.exit` or an error reaches the top.
  With `[]` as the entry point, it keeps the launcher: `repl`, `script`, `eval`.
- **It does not return:** it writes the file and ends the process. The path is relative to `*home-directory*`, as
  `open`'s is.
- **All the heap lasts:** definitions, globals, property lists, macros, datatypes and type signatures, so code
  loaded later type checks against them. The stack and open files do not, and `*home-directory*` starts empty.
- **It runs only on the kind of system it was made on.** It holds bytecode, compiled to native code on first call
  as always.
- **On macOS** it keeps the linker's ad-hoc signature, which runs. `codesign --verify` rejects it, as it does
  `shen-jit`, for the image appended to the runtime, which matters only for notarized distribution.

To save the heap as an image instead, without an executable:

```sh
shen-jit --save app.img eval -q -l app.shen
SHEN_JIT_IMAGE=app.img shen-jit eval -e '(main)'
```

An image starts with your program already loaded, and loads only into the build that wrote it. After a build from
source, one appended to the runtime makes an executable of its own:

```sh
cat build/runtime app.img > app && chmod +x app
./app eval -e '(main)'
```

## Libraries

The libraries in `lib/` are not in the image. Each is a [module](#modules), which loads the ones it builds on
first, and a [saved program](#saving-a-program) keeps them. Each library's page begins with the line that loads it,
such as:

```sh
shen-jit eval -m io/file -l program.shen
```

A library of several parts lives in a directory (`io/`, `http/`, `process/`, `git/`, `hyperloglog/`, `net/`); the
others sit directly in `lib/`, each with a `.shenmod` descriptor and, for typed APIs, its companion source files.

The libraries use namespaces, and code outside a namespace writes their qualified names as they are, such as
`buffer.length`. Inside a namespace, a dotted prefix that the namespace does not declare stays local, in types as
in calls: without its `(use buffer)`, `example.bytes` below would read `buffer.length` as
`example.bytes.buffer.length`, and the type `buffer.view` as `example.bytes.buffer.view`. So a namespace client
declares each library it names with `use`, which keeps its prefix or gives it another, or imports its exported
names. System functions, such as `module.use`, keep their names in any namespace.

```shen
(shen.x.namespace example.bytes
  (use buffer)
  (use cursor => c)
  (export first-byte)

  (define first-byte Text -> (c.read (c.new (buffer.from-string Text)))))

(example.bytes.first-byte "A")    \\ 65
```

Exports include the public operations and types, and the support operations shared by libraries, such as
`buffer.check` and `io.record`. HTTP, I/O and subprocess libraries contribute to their respective namespaces
across several modules. `native` and `ffi` extend the runtime's `shen-jit` namespace, which stays open.
Use `preclude` and `include` with the name of the datatype whose rules you want to control.
Handwritten rules include `io.t`, `option.t`, `json.t` and `http.request.t`, plus `isolate.t` and
`channel.t` in the image. For example, `(preclude [io.t])` removes I/O setting rules while
leaving the shared `result.t` and `option.t` rules active.
What counts bytes is a `fixnum` for typed clients, from [`numbers`](numbers.md), which the byte libraries require:
indices, offsets, positions, lengths, sizes, counts and limits of bytes, and bytes themselves. Durations,
ports, status codes, descriptors and counts of other things stay `number`. A `fixnum` is not a `number`, so
typed code compares and computes these with `fx<`, `fx+` and the rest, or converts with `fx->number` and
`fixnum`. An integer literal can supply an expected `fixnum`. Use `(fixnum N)` when a binding needs that type
before its consumer sees it.

Namespace qualification applies to symbols in data too. Preserve a DSL's keywords with `with-externals`
around its form, while its definition names and references still resolve normally:

```shen
(shen.x.namespace example.numeric
  (export sum-to)

  (with-externals [define-native word for return-word]
    (define-native sum-to (N)
      (word Acc 0)
      (for I 0 N (word Acc (+ Acc I)))
      (return-word Acc))))
```

Load the module `native` before reading that example. Result constructors can be imported from `result`. Symbols such as
`read-write` and `chunk-size` keep their original spelling. A namespace client must preserve such vocabulary with
`externals` or import it when the library exports it. `shadow` makes a system name local to a namespace;
the libraries use it where a local operation would otherwise resolve to a kernel or stlib function.

Libraries that do not require `ffi` work on static Linux builds too; those that call C through [the FFI](#calling-c)
need a dynamic build. Several libraries also have a small C adapter of their own, built once with a C compiler:
filesystem operations (`make fs`), subprocesses (`make process`), Tree-sitter (`make tree-sitter`, needing Tree-sitter
0.25 or later and a compiled grammar), curl (`make curl`, needing libcurl), local Git (`make git`, on POSIX with zlib,
which also builds `fs`), and Linux TUN/TAP (`make tun`, Linux only). In a binary archive,
`sh lib/build-NAME.sh lib/shen-NAME.so` builds `fs`, `process`, `tree-sitter` and `curl` (with `.dll` in place of `.so`
on Windows), and `sh lib/git/build-native.sh lib/shen-git-native.so` builds `git`'s adapter. Loading a library never
compiles its adapter: it looks for it in `build/`, `lib/` and the current directory, then in those from the
executable's directory, or where its `*adapter-files*` says, if that is set before loading. A built program finds an
adapter shipped beside it, or in its `lib/`.

| Modules | What they provide | Static Linux | C adapter | Reference |
| --- | --- | --- | --- | --- |
| `numbers`, `floats`, `word`, `words` | Typed fixnums, floats, 64-bit words and unboxed arrays | Yes | No | [Numbers](numbers.md), [Floats](floats.md), [Word](word.md), [Words](words.md) |
| `bignum` | Bignums, over GMP | No | No | [Bignums](bignum.md) |
| `smt`, `refine`, `buffer/contracts` | Formulas over the integers, and conditions proved as typed code is checked, with those of buffers (experimental) | Yes | No | [Formulas](smt.md), [Conditions](refine.md) |
| `prop`, `prop/smt` | Property-based testing with choice-stream shrinking, edge-value biasing and optional SMT seeding | Yes | No | [Property-based testing](prop.md) |
| `egraph`, `egraph/smt` | E-graphs, bounded equality saturation, extraction and optional SMT rule verification | Yes | No | [E-graphs](egraph.md) |
| `option`, `result` | Optional values and typed error results (`let-ok`) | Yes | No | [Option](option.md), [Result](result.md) |
| `buffer`, `cursor`, `bytes` | Checked byte views, cursors and SIMD byte scans/conversions | Yes | No | [Buffers](buffers.md), [Bytes](bytes.md) |
| `layout`, `codec`, `grammar`, `regex`, `json` | Binary wire layouts, binary record codecs, compiled byte grammars, linear-time regular expressions and JSON | Yes | No | [Layout](layout.md), [Codecs](codec.md), [Grammar](grammar.md), [Regex](regex.md), [JSON](json.md) |
| `io`, `frame`, `deadline` | Bounded chunk I/O over memory, binary framing and deadlines | Yes | No | [Chunk I/O](io.md), [Framing](framing.md), [Deadlines](deadlines.md) |
| `io/file`, `io/socket`, `clock`, `socket` | File/socket I/O endpoints, monotonic clock and TCP sockets | No | No | [Chunk I/O](io.md), [Socket I/O](io-sockets.md), [Sockets](#sockets) |
| `fs`, `process`, `process/io` | Filesystem operations, child processes and pipelines | No | `make fs`, `make process` | [Filesystem](fs.md), [Processes](processes.md) |
| `net/*` (in-memory) | Zero-allocation IPv4/IPv6, UDP, TCP, ICMP, DHCP, DNS, multicast | Yes | No | [Networking](networking.md), [UDP](net-udp.md), [TCP](net-tcp.md) |
| `net/tun` | Linux TUN and TAP packet device bridge | No | `make tun` (Linux) | [Linux TUN/TAP](net-tun.md) |
| `http`, `http/request`, `http/response` | HTTP/1.1 head, request and response framing | Yes | No | [HTTP head](http-head.md), [HTTP](http.md), [Streaming](http-streaming.md) |
| `http/server`, `http/listener` | Concurrent HTTP/1.1 servers over isolates and sockets | No | No | [HTTP servers](http-listener.md) |
| `curl` | HTTP/HTTPS client over libcurl | No | `make curl` | [libcurl](curl.md) |
| `datalog`, `hyperloglog`, `parallel` | Compiled Datalog, HyperLogLog++ sketches and parallel map | Yes | No | [Datalog](datalog.md), [HyperLogLog++](hyperloglog.md), [Parallel](parallel.md) |
| `sqlite`, `tree-sitter`, `git` | SQLite, Tree-sitter syntax/queries and local Git repositories | No | `tree-sitter`, `git` | [SQLite](#sqlite), [Tree-sitter](tree-sitter.md), [Git](git.md) |
| `native`, `ffi`, `memory`, `mmap`, `handle` | Handwritten native code, C FFI, off-heap memory, mmap and handles | `native`, `handle` | No | [Native](#native-code-by-hand), [Calling C](ffi.md), [Off-heap](#memory-outside-the-heap) |

### Bytes and parsing

[Buffers and cursors](https://github.com/tizoc/shen-jit/blob/main/docs/buffers.md): `lib/buffer.shen` gives checked
views over a range of a byte buffer or of [memory outside the heap](#memory-outside-the-heap), which copy and compare,
and `lib/cursor.shen` positions in them that move as they read. The libraries below read and write through such views.

[Byte scans and conversions](https://github.com/tizoc/shen-jit/blob/main/docs/bytes.md): `lib/bytes.shen` finds a byte,
skips the bytes of a class, lowercases, and converts hexadecimal and decimal digits over a range, each as one call to
native code, which the HTTP, curl, Git, JSON and filesystem libraries share.

[Grammars over bytes](https://github.com/tizoc/shen-jit/blob/main/docs/grammar.md): `lib/grammar.shen` adds
`defgrammar`, Shen-YACC's notation for parsers over views, compiled to the loops a scanner written by hand would use.
A grammar can have types, as `defcc` does, and `grammar.read` parses from an I/O reader as the bytes arrive. Its
loops compile at their first use; `(grammar.finish)` compiles them all ahead, in the builder, before spawning isolates
that parse, which cannot compile, as `http.listen` does, or saving an image. `shen-jit build` does that itself.

[Binary layouts](https://github.com/tizoc/shen-jit/blob/main/docs/layout.md): `lib/layout.shen` declares a fixed binary
format as its specification draws it, fields in order with their widths, and defines typed accessors for each field,
which inline where they are called, a way to write a whole layout in packed stores, and named bits.

[Binary codecs](https://github.com/tizoc/shen-jit/blob/main/docs/codec.md): the module `codec` declares records whose
fields follow one another, with lengths, counts and tags that earlier fields give, and defines a struct of each, a
`validate` that allocates nothing, `parse`, `write!` and `encode`. Where a module asks for buffer's contracts, `refine`
proves they stay in their views, and so do loops over them (experimental).

[JSON](https://github.com/tizoc/shen-jit/blob/main/docs/json.md): `lib/json.shen` decodes JSON from views and encodes
it into them, with strict UTF-8, numbers kept as written until converted exactly, and limits on what it reads and
writes.

[Tree-sitter bindings](https://github.com/tizoc/shen-jit/blob/main/docs/tree-sitter.md): `lib/tree-sitter.shen` parses
source code in a language that has a Tree-sitter grammar into a syntax tree, and runs structural queries over it,
within limits on nodes, captures and time.

### Input and output

[Results](https://github.com/tizoc/shen-jit/blob/main/docs/result.md): `lib/result.shen` gives what the libraries
below return. In a namespace, `(import result ok err let-ok)` brings in `(:ok V)`, `(:err E)` and the
`let-ok` macro for chaining values of type `(result.t (E * A))`.

The [option module](https://github.com/tizoc/shen-jit/blob/main/docs/option.md) provides
`(option.t A)`. Streaming grammar, JSON, and HTTP request reads return `(io.result (option.t A))`.
Match `(:result.ok [X])` for a value and `(:result.ok [])` for clean EOF.

[Chunk I/O](https://github.com/tizoc/shen-jit/blob/main/docs/io.md): the module `io` gives readers and writers with
buffers of a size they are given, over memory, and `io/file` over files, apart from Shen's streams. Each
operation gives its result or its error as a value, a short transfer keeps what it moved, and a writer flushes as it
closes.

[Binary framing](https://github.com/tizoc/shen-jit/blob/main/docs/framing.md): `lib/frame.shen` reads binary messages
of a bounded size through those readers, across chunks.

[Operation deadlines](https://github.com/tizoc/shen-jit/blob/main/docs/deadlines.md): `lib/deadline.shen`, with
`lib/clock.shen`, gives a whole operation a time budget on the monotonic clock, which its retries share.

[Filesystem operations](https://github.com/tizoc/shen-jit/blob/main/docs/fs.md): `lib/fs.shen` adds paths, metadata,
sorted directory listings and traversal within limits, exclusive temporary files and directories, renaming that
never overwrites, replacing a file whole, and copying through the I/O library, which `tools/fs-copy.shen` does.

[Subprocesses and pipelines](https://github.com/tizoc/shen-jit/blob/main/docs/processes.md): the modules `process` and
`process/io` start programs with explicit arguments, environment and working directory, talk to them over
pipes through the I/O library, within limits on waits and output, join them into pipelines, and clean up after them,
with their process groups or jobs. `tools/process-filter.shen` writes a command's output to a file only once the
command has exited with 0.

#### Sockets

`lib/socket.shen` is TCP and UDP, over IPv4 and IPv6, written over [the FFI](#calling-c) in Shen alone.

```shen
(let S (socket.connect "example.com" 80)
  (do (socket.send S "GET / HTTP/1.0c#13;c#10;c#13;c#10;")
      (output "~A~%" (socket.recv-string S 4096))
      (socket.close S)))
```

```sh
shen-jit eval -m socket -l program.shen
```

A server and a client, taking turns: on loopback a connection is made before the server accepts it, and a short
message waits in the socket until it is read.

```shen
(let L (socket.listen "127.0.0.1" 0)
     C (socket.connect "127.0.0.1" (socket.port L))
     _ (socket.send C "hello")
     S (socket.accept L)
     _ (socket.send S (socket.recv S 100))
     _ (socket.close S)
     _ (socket.close L)
  (do (output "~A~%" (socket.recv-string C 100))    \\ hello
      (socket.close C)))
```

| Function | What it does |
| --- | --- |
| `(socket.connect Host Port)` | Tries each address the name has |
| `(socket.listen Host Port)`, `(socket.port S)` | Port 0 means any free one, and `socket.port` says which |
| `(socket.accept Listener)` | Waits for a client, and gives its socket |
| `(socket.peer-gone? Errno)` | Whether a failed accept's error number, which `shen-jit.errno` gives after `socket.c-accept`, means a client that went away before it was accepted, `ECONNABORTED` or `ECONNRESET`, which the next accept does not see again |
| `(socket.send S Data)` | Sends all of a string or byte buffer |
| `(socket.recv S N)` | Waits for data, and gives a buffer of at most N bytes. Over TCP, an empty one means the other end has finished |
| `(socket.recv-into S B)`, `(socket.recv-string S N)` | Fills what it can of a buffer and says how much, and the same as `socket.recv` as a string |
| `(socket.udp-bind Host Port)`, `(socket.udp-connect Host Port)` | A UDP socket at that address, with port 0 for any free one, or one that sends to and receives only from that address |
| `(socket.udp-resolve S Host Port)` | An address of S's family, IPv4 or IPv6, to send to, which `socket.address-host` and `socket.address-port` read |
| `(socket.send-to S Address Data)` | Sends a string or byte buffer as one datagram, which may be empty |
| `(socket.recv-from S N)`, `(socket.recv-from-into S B)`, `(socket.recv-from-string S N)` | Waits for a datagram, and gives `(@p Data Peer)`, with Data as `socket.recv`, `socket.recv-into` and `socket.recv-string` give it. One longer than N or B is cut to fit, and the rest is lost |
| `(socket.readable? S Ms)` | Whether there is something to read, waiting that long at most |
| `(socket.poll-many [[S Events] ...] Ms)` | Waits on several sockets, and gives `[[S Events] ...]` for those ready, in the same order |
| `(socket.receive-buffer S Bytes)` | Lets the system hold that many bytes for S unread, past which UDP drops datagrams, and gives the size it then reports: Linux takes at most `net.core.rmem_max` and reports twice what it takes, and macOS refuses more than `kern.ipc.maxsockbuf` |
| `(socket.unacknowledged S)` | How many bytes sent on S the other end has not acknowledged, those the system has yet to send among them, as before a reset, which drops them: `SIOCOUTQ` on Linux and `SO_NWRITE` on macOS. Windows does not say, and gives `[]` |
| `(socket.shutdown S)`, `(socket.no-delay S)`, `(socket.reset S)`, `(socket.close S)` | Tells the other end nothing more will be sent, sends small writes at once, closes a connection at once with a reset, dropping what is unsent, and closes |

A socket is an integer. Ctrl-C at the REPL ends a wait on one, and a kill reaches an isolate waiting on one. A send
to a closed connection raises instead of ending the process. The comments at the top of the file list every function.
Typed code can call those above but `socket.recv`, `socket.recv-into`, `socket.recv-from` and `socket.recv-from-into`,
whose buffers have no Shen type, and `socket.unacknowledged`, which gives a number or `[]`, and sends strings: over
TCP, bytes go through a socket endpoint.

A datagram may be empty, and is still one. Its peer is an address as `socket.udp-resolve` gives, to answer with
`socket.send-to`; IPv6 writes it as RFC 5952 does, with a zone as a number.

Events for `socket.poll-many` are `(socket.readable-event)`, `(socket.writable-event)` or both, with
`shen-jit.bit-or`, and it may give `(socket.error-event)` and `(socket.hangup-event)` too, and `(socket.invalid-event)`
for a number that is no open socket, except on Windows, which raises when no socket in the list is open.

[Socket I/O endpoints](https://github.com/tizoc/shen-jit/blob/main/docs/io-sockets.md), the module `io/socket`, put a
connection behind the I/O library's readers and writers, with deadlines.

[Networking](https://github.com/tizoc/shen-jit/blob/main/docs/networking.md), the `net` modules, is a TCP/IP stack in
typed Shen that allocates nothing once it is set up: TCP, UDP and ICMP over IPv4 and IPv6 on one link, with
multicast, DHCP and DNS, and how its code is written.
[In-memory IPv4 and UDP](https://github.com/tizoc/shen-jit/blob/main/docs/net-udp.md) sends datagrams between
two typed Shen peers over bounded packet queues, with a caller-supplied clock.
[In-memory TCP](https://github.com/tizoc/shen-jit/blob/main/docs/net-tcp.md) uses the same link for
individual connections and bounded listeners with preallocated TCP sliding windows.
[Linux TUN and TAP packet I/O](https://github.com/tizoc/shen-jit/blob/main/docs/net-tun.md) connects the packet queues
to a Linux kernel network interface, and its shared interface serves TCP, UDP and ICMP over IPv4 and IPv6 on
one link.

### HTTP

The `http` modules, in `lib/http/`, are HTTP/1.1 over the I/O library and sockets.
[HTTP head framing](https://github.com/tizoc/shen-jit/blob/main/docs/http-head.md) reads a head within a size limit,
keeping the bytes of the body that came with it.
[HTTP requests and responses](https://github.com/tizoc/shen-jit/blob/main/docs/http.md) parses requests, reads bodies
by Content-Length or chunked, within limits, with trailers kept apart, and encodes responses.
[Streaming HTTP responses](https://github.com/tizoc/shen-jit/blob/main/docs/http-streaming.md) writes a response as it
is made, with a length or chunked.
[HTTP servers](https://github.com/tizoc/shen-jit/blob/main/docs/http-listener.md) serve the connections a listener
accepts, each in an isolate of its own, a bounded number at once, keep each for later requests within limits, and
stop when asked, killing what has not finished within a grace period. Ambiguous
framing is refused.

[HTTP clients with libcurl](https://github.com/tizoc/shen-jit/blob/main/docs/curl.md): `lib/curl.shen` makes HTTP and
HTTPS requests through libcurl, with reusable clients, binary bodies, headers and trailers, timeouts, TLS
verification and a limit on redirects, and can stream a response into an I/O writer. `tools/curl-fetch.shen`
downloads to a file with it.

### Data

[Datalog](https://github.com/tizoc/shen-jit/blob/main/docs/datalog.md): `lib/datalog.shen` evaluates relations, facts
and recursive rules bottom up, to a fixed point, over symbols, strings, integers and records, with each rule compiled
through the JIT and its join order chosen from the sizes of the relations as it runs, and answers a query by deriving
only what bears on it.

[HyperLogLog++](https://github.com/tizoc/shen-jit/blob/main/docs/hyperloglog.md): `lib/hyperloglog/` estimates how
many distinct keys a stream holds, in a sketch of bounded size that starts as a small sparse table and becomes one
byte a register as the count grows, and merges the sketches of separate streams.

#### SQLite

`lib/sqlite.shen` is written over [the FFI](#calling-c), in Shen alone. It needs SQLite's library, which macOS and
Windows 10 have, and most Linux systems do.

```shen
(sqlite.with-database "people.db"
  (/. Db
    (do (sqlite.exec Db "CREATE TABLE IF NOT EXISTS people (name TEXT, age INTEGER)")
        (sqlite.run Db "INSERT INTO people VALUES (?, ?)" ["Ann" 30])
        (output "~S~%" (sqlite.query Db "SELECT name, age FROM people WHERE age > ?" [20])))))
    \\ [["Ann" 30]]
```

```sh
shen-jit eval -m sqlite -l people.shen
```

| Function | What it does |
| --- | --- |
| `(sqlite.with-database Path F)` | Opens a database, gives it to F, and closes it however F ends, with [shen-jit.finally](#cleaning-up) |
| `(sqlite.open Path)`, `(sqlite.close Db)` | `":memory:"` is a database in memory, and a relative path is from the directory `cd` set. Closing raises if a statement is still open |
| `(sqlite.exec Db Sql)` | Runs statements with no parameters or results |
| `(sqlite.run Db Sql Params)` | Runs one, and gives the rows it changed |
| `(sqlite.query Db Sql Params)` | Gives its rows, each a list |
| `(sqlite.each Db Sql Params F)` | Calls F on each row, keeping none |
| `(sqlite.transaction Db (freeze ...))` | Commits, or rolls back on an error |
| `(sqlite.last-insert-id Db)`, `(sqlite.version)` | The last row inserted, and the library's version |

To use a statement many times: `sqlite.prepare`, `sqlite.bind`, `sqlite.step`, which gives `row` or `done`,
`sqlite.row`, `sqlite.reset` and `sqlite.finalize`. The comments at the top of the file list every function.

Values go in and come out as Shen values: a number is an INTEGER or a REAL, a string is TEXT, a byte buffer is a
BLOB, and `[]` is NULL. `true` and `false` go in as 1 and 0. Errors raise, with SQLite's message. A connection belongs
to the isolate that opened it.

#### Git

The [Git library](https://github.com/tizoc/shen-jit/blob/main/docs/git.md) opens local Git
repositories and exposes objects, refs, the index, history, diffs and worktree operations, with types
for typed programs. A switch, merge, commit or ref update gives an outcome to match, such as the
paths a merge conflicts at, rather than raising. Use `make git` to build its optional POSIX adapter,
which needs zlib, and `shen-jit eval -m git` to load the module.

### Example applications

Each is in `example-apps/`, with a README and a test of its own, and in the release archives.

- [`sqlite-http`](https://github.com/tizoc/shen-jit/blob/main/example-apps/sqlite-http/README.md): a counter served
  over HTTP from SQLite, which takes JSON bodies and streams NDJSON exports.
- [`depends`](https://github.com/tizoc/shen-jit/blob/main/example-apps/depends/README.md): a dependency analyser over
  Shen and KL source files, built over Datalog as one executable: what calls what, cycles between files, dead code
  from roots, call depths, and why one function reaches another.
- [`source-facts`](https://github.com/tizoc/shen-jit/blob/main/example-apps/source-facts/README.md): walks a directory
  of C with Tree-sitter and writes NDJSON facts about its files, function definitions and calls. Given a compilation
  database, it preprocesses each file as the build does.
- [`source-deps`](https://github.com/tizoc/shen-jit/blob/main/example-apps/source-deps/README.md): reads those facts
  into Datalog, matches calls with definitions, and answers which functions one reaches and which depend on it.
- [`shen-git`](https://github.com/tizoc/shen-jit/blob/main/example-apps/shen-git/README.md) is a
  local command-line client using the Git library.
- [`fault-proxy`](https://github.com/tizoc/shen-jit/blob/main/example-apps/fault-proxy/README.md): a local proxy that
  injects faults into UDP datagrams, TCP streams and HTTP/1.1 requests and responses, from command-line flags or
  the rules of a Shen scenario, logs what it does as JSON lines, can write each HTTP request and response to a
  transcript and serve those responses again without their upstream, and answers status and stop on a control
  port.

Smaller examples are in `tools/`, each on the page of the libraries it uses.

## Close to the machine

### Writing fast programs

Most code needs nothing special. For the code that runs most, [Writing fast programs](performance.md) shows how
to measure time and allocation, what allocates, how a loop can run without allocating and how typed programs keep
numbers in registers, with timings of typed numeric programs beside C.

### Bytes and bits

Primitives for raw bytes, with every access checked. The collector frees the buffers, and saved executables keep
them.

```shen
(define fnv1a
  _ I I H -> H
  B I N H -> (fnv1a B (+ I 1) N
               (shen-jit.bit-and (* (shen-jit.bit-xor H (shen-jit.u8 B I)) 16777619) 4294967295)))

(let B (shen-jit.string->bytes "a")
  (fnv1a B 0 (shen-jit.bytes-length B) 2166136261))    \\ 3826002220
```

| Function | What it does |
| --- | --- |
| `(shen-jit.bytes N)` | A new buffer of N zero bytes |
| `(shen-jit.bytes? X)`, `(shen-jit.bytes-length B)` | Whether X is a buffer, and B's length |
| `(shen-jit.u8 B I)`, `u16`, `u32` | The unsigned value at byte offset I, little-endian, at any alignment |
| `(shen-jit.s32 B I)`, `s64` | The signed value there. An `s64` that does not fit a fixnum raises |
| `(shen-jit.f32 B I)`, `f64` | The floating-point value there, as a new float |
| `(shen-jit.u8! B I X)`, `u16!`, `u32!`, `s32!`, `s64!` | Stores X at I and returns B. X must fit |
| `(shen-jit.f32! B I X)`, `f64!` | Stores a number at I, rounded to fit, and returns B |
| `(shen-jit.string->bytes S)` | A new buffer with S's bytes |
| `(shen-jit.bytes->string B I N)` | A new string of the N bytes from I |
| `(shen-jit.copy-bytes To I From J N)` | Copies N bytes from J in From to I in To, which may overlap, and returns To |
| `(shen-jit.write-bytes B I N S)` | Writes the N bytes from I to the output stream S at once, and returns N |
| `(shen-jit.xxh64 To From J N K)` | Stores the XXH64 hashes, seed 0, of K keys of N bytes, one after another from J in From, as 64-bit words from the start of To, and returns To |

On a fixnum's 62 bits: `shen-jit.bit-and`, `bit-or`, `bit-xor`, `bit-not`, `shift-left`, `shift-right`, `rotate32`,
`bswap32`, `popcount`, `clz` and `ctz`, which raise for a float. `(shen-jit.fixnum? X)` says whether X is a fixnum: false
for a float, even `(shen-jit.float 1)`, which `integer?` accepts. The literal `1.0` reads as the integer 1.

[docs/bytecode.md](https://github.com/tizoc/shen-jit/blob/main/docs/bytecode.md), "Byte buffers and bit operations",
has the details.

### Calling C

`lib/ffi.shen` lets Shen call plain C functions, with nothing to compile. It is not in the image, and has to be
loaded before the code that uses it, as a macro applies only to files read after it is defined.

```shen
(shen-jit.library libm ["libm.so.6" "libm.dylib" "ucrtbase.dll"])
(define-foreign c-cos libm "cos" (double) --> double)

(output "~A~%" (c-cos 0))    \\ 1.0
```

```sh
shen-jit eval -m ffi -l cos.shen
```

A library is a symbol and the file names to try, in order. `[]` means the executable and what it links, which on
Windows reaches nothing, as the executable is static. A static Linux build cannot load libraries, and says so.

| Type | As an argument | As a result |
| --- | --- | --- |
| `int64` | A fixnum | Raises if it does not fit 62 bits |
| `int32`, `uint32` | A fixnum in range | The low 32 bits, sign- or zero-extended |
| `double` | A float or a fixnum | A new float |
| `string` | Copied for the call, and a NUL inside raises | Copied into a new string, and NULL is `[]` |
| `pointer` | A pointer of any kind, or `[]` for NULL | A pointer of kind `pointer`, and NULL is `[]` |
| `bytes` | The address of a byte buffer, for the call | Not allowed |
| `bool` | `true` or `false` | The low byte alone |
| `void` | Not allowed | `[]` |

> C's `int` is `int32`. A function returning `int` leaves the upper half of the result register undefined, so
> declaring it `int64` reads garbage. There is deliberately no type called `int` or `long`, as `long` is 32 bits on
> Windows and 64 elsewhere.

A function takes at most 6 arguments that are not doubles and 8 that are, and no structs by value. After the result,
two flags:

- **`blocking`** marks a call that may wait, such as a read from a socket. It changes nothing now: nothing else
  uses an isolate's heap while it waits.
- **`(varargs N)`** marks a variadic function with N fixed arguments, from 1 to 3, all integers.

```shen
(define-foreign c-recv sockets "recv" (int32 bytes int64 int32) --> int32 blocking)
(define-foreign c-fcntl sockets "fcntl" (int32 int32 int32) --> int32 (varargs 2))
```

Functions are found at their first call, so a saved program finds them again. One that cannot be found raises
`foreign: cannot find cos in libm`. `(shen-jit.errno)` is what the last call on this thread left in `errno`, or on
Windows in `GetLastError`, where `(shen-jit.c-errno)` is the C library's.

[Calling C in full](https://github.com/tizoc/shen-jit/blob/main/docs/ffi.md) has the rest, and how it works.
[Sockets](#sockets) and [SQLite](#sqlite) are larger examples, written over it in Shen alone.

#### Pointers

A pointer has a kind, a symbol, for reading and for messages. `=` compares kind, address and whether it is read only,
and one prints as
`#<pointer sqlite3 0x...>`. One saved in an image is dead there, and raises when given to C.

| Function | What it does |
| --- | --- |
| `(shen-jit.pointer? X)` | Whether X is a pointer |
| `(shen-jit.pointer-kind P)`, `(shen-jit.pointer-address P)` | Its kind, and its address as a fixnum |
| `(shen-jit.bytes->pointer B I Kind)` | The pointer at offset I in a buffer, for out-parameters, and `[]` if NULL |
| `(shen-jit.pointer->string P)` | Copies the NUL-terminated string it points to |
| `(shen-jit.pointer->bytes P I N)` | Copies N bytes from offset I. It cannot check them |
| `(shen-jit.pointer-kill P)` | For a library, once C has freed what P points to: P then raises when given to C or read |
| `(shen-jit.pointer-sized P N)` | A new pointer to the same address, whose N bytes can be read and written, and which keeps P alive: see [Memory outside the heap](#memory-outside-the-heap) |
| `(shen-jit.pointer-read-only P)` | A new pointer to the same memory, which raises when stored to, as any copy of it does |
| `(shen-jit.pointer! B I P)` | Stores a pointer's address at offset I, or NULL for `[]`, and returns B |

In typed code, a declaration whose types are all plain Shen types, and whose result cannot be NULL, can be called at
once. Others are for the program to `declare`, under `(tc -)`, and a function defined again loses the type of its
earlier definition.

### Memory outside the heap

A byte buffer lives in the Shen heap, where the collector may move it. Memory outside the heap stays where it is, so C
can keep its address, a `blocking` call needs no copy, and the collector never copies or scans it, however large.

It is a pointer with a length. A pointer from C has none, and cannot be read until you state how many bytes it reaches.
Then it works with what works on a byte buffer, in place, each access checked against that length:

```shen
\\ struct point { double x, y; int32_t id; };   /* 24 bytes */
(define-foreign make-points mine "make_points" (int32) --> pointer)
(define-foreign free-points mine "free_points" (pointer) --> void)

(let P (make-points 1000)
     M (shen-jit.pointer-sized P 24000)
  (do (shen-jit.f64! M 72 1.5)                                     \\ x of point 3
      (output "~A ~A~%" (shen-jit.f64 M 72) (shen-jit.s32 M 88))   \\ and its id
      (shen-jit.pointer-kill M)
      (free-points P)))
```

`lib/memory.shen` allocates it, in Shen alone. Give it to C as a `pointer`:

```shen
(define-foreign c-read libc "read" (int32 pointer int64) --> int64 blocking)

(let M (memory.alloc 1073741824)    \\ 1 GB, all zero
  (do (c-read Fd M 1073741824)
      (output "~A~%" (shen-jit.u32 M 0))
      (memory.free M)))
```

```sh
shen-jit eval -m memory -l program.shen
```

- **Nothing frees it for you,** unless you ask for that below. `memory.free` frees and kills it, and forgetting to leaks,
  as in C.
- **The length you state is trusted,** and it is the one thing not checked. A wrong one, or memory C has freed, can
  crash. Kill a pointer once its memory is gone, so that using it raises.
- **Each sized pointer stands alone.** Killing one kills no other, nor the pointer it came from.
- **A saved image holds it dead,** and the memory itself is not saved: a byte buffer is what lasts in an image.
- **The same code works on both.** `u8`, `u16`, `u32`, `s32` and `f64`, and the stores `u8!`, `u16!`, `u32!` and `f64!`,
  compile inline for a buffer and for a pointer. The others call C for both.

#### Files as memory

`lib/mmap.shen` gives all of a file as such a pointer, on each system, in Shen alone. Nothing is read until it is touched:

```shen
(let M (mmap.read "data.bin")
  (do (output "~A bytes, starting ~A~%" (shen-jit.bytes-length M) (shen-jit.u8 M 0))
      (mmap.close M)))
```

```sh
shen-jit eval -m mmap -l program.shen
```

| Function | What it does |
| --- | --- |
| `(mmap.read Path)` | All of a file, read only |
| `(mmap.read-write Path)` | All of a file, where what is written reaches the file |
| `(mmap.create Path N)` | A new file of N zero bytes, replacing any there, as `mmap.read-write` |
| `(mmap.close M)` | Unmaps it and kills M |

A relative path is taken from the directory `cd` sets, as `open` takes it, and an absolute one as it is. An empty file cannot be mapped, and raises, and so does a store into what `mmap.read` gives. One thing no check can catch
ends the process: an access past the end of a file that something has since made shorter.

#### Memory that releases itself

`lib/handle.shen` wraps such memory in a handle, which reads and writes the same bytes, and releases it once nothing
reaches the handle:

```shen
(define buffer
  N -> (handle.wrap (memory.alloc N) (/. M (memory.free M))))

(define mapped
  Path -> (handle.wrap (mmap.read Path) (/. M (mmap.close M))))
```

```sh
shen-jit eval -m memory -m mmap -m handle -l program.shen
```

- **It is released some time later:** in the next `handle.wrap` or `(handle.sweep)` after a collection finds it dead, or
  as the isolate that holds it ends, unless one of the isolate's globals holds it then; and not at all if the program
  ends first, which leaves it to the system. Handles count what they hold, so that memory
  outside the heap brings collections too.
- **`(handle.close H)` releases it now,** for what should not wait: on Windows, a mapped file cannot be deleted. H then
  raises when used, and closing it again does nothing.
- **A copy from `shen-jit.pointer-sized` keeps its handle alive,** until the handle is closed, after which it must not be
  used.
- **The function that releases it must not refer to the handle,** or the handle will never die.

### C written for Shen

C can also take and return Shen values and call Shen, with
[`include/shen.h`](https://github.com/tizoc/shen-jit/blob/main/include/shen.h). It links against nothing, as the
runtime hands it a table of functions.

```c
#include "shen.h"

shen_value sum_list(shen_vm *vm, shen_value *args)
{
    int64_t sum = 0;
    for (shen_value l = args[0]; shen_is_pair(vm, l); l = shen_tail(vm, l)) {
        shen_value x = shen_head(vm, l);
        if (!shen_is_fixnum(x))
            return shen_raise_value(vm, "sum_list: ~S is not an integer", x);
        sum += shen_fixnum(x);
    }
    return shen_make_fixnum(sum);
}
```

```sh
cc -shared -fPIC -I include -o libmine.so mine.c
```

```shen
(shen-jit.library mine ["./libmine.so" "./libmine.dylib" "mine.dll"])
(define-foreign-procedure sum-list mine "sum_list" 1)

(sum-list [1 2 3])    \\ 6
```

- **Values** are valid until the next call that may allocate, unless in a root: `shen_root(vm, &local)` for a call, or
  `shen_root_new` for longer. Reads do not allocate, so the loop above needs no root.
- **Errors** come back by value, as `SHEN_ERROR`. `shen_call` calls Shen, and no `longjmp` crosses C, so a C library
  calling back is safe.
- **Waiting:** `shen_release` and `shen_acquire` mark where C waits, touching no value; they change nothing now.
- **Limits:** up to 8 arguments, and a thread the runtime did not start cannot call in.

> Test with `SHEN_JIT_GC_STRESS=1`, which collects at every allocation and finds most mistakes with values. `shen.h`
> opens with the rules. **This API is not stable until 1.0:** it may change before then. `SHEN_API_VERSION` numbers
> the layout of the table of functions it calls through, which a function renamed in its slot keeps.

### Native code by hand

`lib/native.shen` lets a program write a procedure in Shen/JIT's own instructions, choosing its slots, branches and
calls, and the JIT compiles it like any other. It is not in the image, and has to be loaded before the code that uses
it, under `(tc -)`.

```shen
(define-native sum-list (Xs Acc)
  (prim T cons? Xs)
  (jump-if-false T done)
  (prim H hd Xs)
  (prim Acc + Acc H)
  (prim Xs tl Xs)
  (tail-call sum-list Xs Acc)
  (label done)
  (return Acc))

(sum-list [1 2 3] 0)    \\ 6
```

```sh
shen-jit eval -m native -l sum.shen
```

A variable is a slot, a symbol is itself, and `[1 2]` is a list. The code is checked first, by the rules the lowerer's
own output is held to, so wrong code is refused instead of crashing. A program generating code at run time passes
lists to `shen-jit.assemble` and `shen-jit.install-code`. Slots hold tagged values, as in all Shen code, and
[bytes and bits](#bytes-and-bits) and [memory outside the heap](#memory-outside-the-heap) are primitives here as anywhere.

For numeric work, `float` keeps doubles unboxed in registers, in code that calls nothing. It reads an expression. `word`
does the same for 64-bit integers, which wrap, for hashes and random numbers, and as an index, which then has no tag to
check. `(loop L)` marks the head of a loop and `(again L)` goes back to it, and loops can nest:

```shen
(define-native dot (A B End)
  (float Acc 0)
  (word I 0)
  (loop terms)
  (jump-unless-word (< I End) done)
  (float Acc (+ Acc (* (f64 A I) (f64 B I))))
  (word I (+ I 8))
  (again terms)
  (label done)
  (return-float Acc))
```

Every read and store is still checked against its memory's length, and nothing in these loops allocates until
`return-float` boxes the result. Machine registers go to what the deepest loops use most, whatever the order of the names.
Nothing is moved out of a loop for you, nor is a repeated expression noticed, so a literal or a conversion that a loop
uses each time round is worth a name before it, and a value a statement uses twice is worth a name too. An FNV-1a hash, say, is a loop of wrapping multiplications:

```shen
(define-native fnv (Bytes End)
  (word Prime 1099511628211)
  (word Hash (+ (* 3421674724 4294967296) 2216829733))
  (word I 0)
  (loop bytes)
  (jump-unless-word (< I End) done)
  (word Hash (* (bit-xor Hash (u8 Bytes I)) Prime))
  (word I (+ I 1))
  (again bytes)
  (label done)
  (return-word (shift-right Hash 8)))
```

`if`, `when`, `unless`, `while`, `for`, `block`, `exit` and `next` write the same loops without labels: they become
them, so the code that runs is the same. The hash again:

```shen
(define-native fnv (Bytes End)
  (word Prime 1099511628211)
  (word Hash (+ (* 3421674724 4294967296) 2216829733))
  (for I 0 End
    (word Hash (* (bit-xor Hash (u8 Bytes I)) Prime)))
  (return-word (shift-right Hash 8)))
```

`vector` holds 16 bytes at a time, for scanning and comparing: `bytes.find` reads 16 bytes a step, as here, where `v=`
compares each byte, `vmask` makes a word of their top bits, and `ctz` counts the zeros below the first:

```shen
(define-native find16 (B At End Byte)
  (vector Needle (splat Byte))
  (word I At)
  (while (<= (+ I 16) End)
    (word Hits (vmask (v= (v128 B I) Needle)))
    (when (!= Hits 0) (return-word (+ I (ctz Hits))))
    (word I (+ I 16)))
  (return-word I))
```

[docs/bytecode.md](https://github.com/tizoc/shen-jit/blob/main/docs/bytecode.md), "Native code written by hand", has
the instructions and these forms.

## Reference

### Debugging

An error that nothing catches prints a backtrace, even through inlined functions:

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
| `(shen-jit.exit N)` | Ends the process with exit status N |

```repl
(0-) (define twice X -> (+ X X))
(fn twice)

(1-) (shen-jit.code twice)
[defun twice [code twice 1 4 [] [[prim 3 + 2 2] [return 3]] [] [[V8] [+ V8 V8]]]]
```

The kernel's `track`, `spy` and `step` work as in other ports. For where the time goes, `SHEN_JIT_PROFILE=1` prints a
flat profile at exit, and `SHEN_JIT_STATS=1` prints the collector's work and the live heap by type.

### Environment variables

| Variable | What it does |
| --- | --- |
| `SHEN_JIT_IMAGE` | An image to load instead of the executable's own, unless that is a program's, with an entry point |
| `SHEN_JIT_PATH=DIRS` | Directories to look for modules in, before the installation's `lib/`, separated by `:`, or `;` on Windows ([Modules](modules.md)) |
| `SHEN_JIT_SEAL=1` | The same as `--seal` |
| `SHEN_JIT_SEMISPACE=SIZE` | Starts the heap at SIZE bytes (with K, M or G; anything that is not a size is refused) instead of 32 MB, or at what the image needs if that is more: what a collection keeps and the room for new objects add up to this. It still grows with live data, up to 64 GiB, or stays at SIZE if that is more. Less collects more often and uses less memory |
| `SHEN_JIT_MAX_HEAP=SIZE` | Limits the heap to SIZE bytes (with K, M or G; anything that is not a size is refused). The heap starts no larger than SIZE, unless the image or `SHEN_JIT_SEMISPACE` needs more, which raises SIZE to that. What the heap holds stays below SIZE, and an allocation past that raises `out of memory`. The collector copies, so the process can use two to three times SIZE: vectors and strings of 256 KB or more stay apart, uncopied, and count once |
| `SHEN_JIT_PROFILE=1` | Samples the program and prints a flat profile to stderr at exit, naming both Shen and C functions. Not on Windows |
| `SHEN_JIT_STATS=1` | Prints collection statistics, the live heap and its roots, and the native code compiled and freed, at exit; the builder's, without its live heap when an isolate ends the program |
| `SHEN_JIT_PERF_MAP=1` | Writes `/tmp/perf-PID.map`, so external profilers can name compiled code |
| `SHEN_JIT_GC_STRESS=N` | Collects after every N words allocated and overwrites the old space, for testing |
| `SHEN_JIT_SLOW_PRIMS=1` | Sends every primitive to C, for testing |

`SHEN_JIT_PROFILE`, `SHEN_JIT_STATS`, `SHEN_JIT_PERF_MAP` and `SHEN_JIT_SLOW_PRIMS` are on when set to anything, even 0.

### Building and testing

From a checkout, `make deps` fetches the pinned Shen kernel release and an earlier release of Shen/JIT into `.deps/`,
checked by hash. The kernel archive includes precompiled KLambda, sources and tests. CI downloads the same release
for each platform.

The earlier Shen/JIT release runs only to generate the files a source tarball already carries. It has executables for the platforms in
[Install](#install), and on Windows `make deps` also needs `unzip`. Elsewhere, use a source tarball, or set `BOOTSTRAP`
to a Shen of your own.

```sh
git clone https://github.com/tizoc/shen-jit
cd shen-jit
make deps
make
```

This writes `build/shen-jit`, a single file that carries its own image.
[docs/design.md](https://github.com/tizoc/shen-jit/blob/main/docs/design.md#build-stages-and-startup) explains the
stages.

[Shen/Scheme](https://github.com/tizoc/shen-scheme) can take that release's place, for a way in that does not start
from Shen/JIT. It makes the same generated files, byte for byte, which `check-generated` shows:

```sh
sh tools/ci-deps.sh shen-scheme .deps/shen-scheme
make BOOTSTRAP=.deps/shen-scheme/bin/shen-scheme check-generated all
```

These can be set on the command line, or in a file `local.mk`, which git ignores:

| Variable | Default | What it is |
| --- | --- | --- |
| `BOOTSTRAP` | `.deps/shen-jit/shen-jit` | The Shen that makes the generated files |
| `SHEN_SCHEME` | `.deps/shen-scheme/bin/shen-scheme` | Shen/Scheme, for `make bench` and `make bench-independent` |
| `KERNEL_KL` | `.deps/kernel/klambda` | The kernel's KLambda files |
| `KERNEL_DIR` | `.deps/kernel` | The kernel, for `make test-kernel`, `make test-thorn`, `make test-overrides` and `make bench-independent` |
| `BENCH_DIR` | `.deps/shen-scheme-src` | Shen/Scheme's sources, for `make bench` |
| `STLIB_DIR` | none | The standard library's sources, for `make bench-independent`, which leaves that workload out without them |
| `PANDOC` | `pandoc` | pandoc, for `make guide` and `make dist`. On Linux, `sh tools/ci-deps.sh pandoc DIR` fetches the release CI uses |

`make bench` also needs Shen/Scheme, as above, and `sh tools/ci-deps.sh shen-scheme-src .deps/shen-scheme-src` fetches
its sources.

`make test-core` checks the runtime, the compiler and the port, in about 20 s, and `make test-libs` the libraries,
in about 30 s:

```sh
make test-core test-libs
```

Run `make deps-tree-sitter` once for the optional binding's pinned native test dependencies, or set
`TREE_SITTER_SOURCE` and `TREE_SITTER_C_SOURCE` to existing source roots. Tests do not download them.

| Target | What it does |
| --- | --- |
| `make test-core` | `test`, `test-jit`, `test-ops`, `test-kl`, `check-lowerer`, `check-generated`, `test-kernel`, `test-stlib`, `test-thorn`, `test-native`, `test-ffi`, `test-overrides`, `test-structs`, `test-isolates`, `test-modules`, `test-closed` and `test-typed` |
| `make test-libs` | `test-buffer`, `test-bytes`, `test-layout`, `test-hyperloglog`, `test-json`, `test-io`, `test-net-udp`, `test-net-tcp`, `test-net-interface`, `test-net-clients`, `test-net-ipv6`, `test-net-multicast`, `test-fs`, `test-process`, `test-tree-sitter`, `test-http`, `test-datalog`, `test-curl`, `test-namespaces`, `test-parallel`, `test-shen-git`, `test-fault-proxy`, `test-bignum`, `test-smt`, `test-prop`, `test-egraph`, `test-regex` and `test-codec` |
| `make test` | The runtime's unit tests |
| `make test-jit`, `make test-ops` | The JIT and the instructions, on small programs |
| `make test-kl` | The `eval-kl` cases, and the lowerer running inside Shen/JIT against its stage 0 output |
| `make test-isolates` | Isolates: what one starts with, spawning, channels, monitors, kill, sharing, what crosses, types and namespace clients, and the same with a collection at every allocation in `make test-isolates-stress` |
| `make test-modules` | Modules: names, the path, requirements in order and loaded once, type checking per source, features, sources that raise, refused descriptors and typed modules; `-m` and `build` are in `tests/cli.sh`, which `make test-kernel` runs |
| `make test-closed` | Closed executables: that they run as the sealed ones of the same modules, and with a collection at every allocation in `make test-kernel-stress`, and what is refused |
| `make test-typed` | Typed programs: `numbers`, `floats`, `word` and `words`, and typed definitions compiled with their types, values in registers among them, generated ones compared with their untyped compilation |
| `make test-bignum` | Bignums, also against Python's where there is Python 3, with typing, an image, isolates and a closed program; needs GMP's library, and skips what does without it |
| `make test-smt` | `smt` and `refine`: formulas against every value of a box, proofs tried where they do not hold, generated functions whose conditions are tested as they run, refused programs, and typed and closed programs; `make test-smt-z3` compares formulas with Z3, if it is there |
| `make test-prop` | `prop` and `prop/smt`: generators, edge-value biasing, choice-stream shrinking, SMT seeding, typed clients and library oracles (`json`, `buffer`, `word`, `bytes`, `hyperloglog`, `git/diff`) |
| `make test-egraph` | `egraph` and `egraph/smt`: congruence closure, saturation, analyses, extraction, SMT rule verification, typed clients and property cross-tests |
| `make test-regex` | `regex`: RE2-style strings, SRE S-expressions, typed constructors, bounded immutable DFA with SIMD prefiltering, PikeVM fallback/captures, ReDoS timing, isolates and differential property tests |
| `make test-codec` | `codec`: each kind of field read, refused and written, untyped, typed and under `refine`, the executable's own image header, typed loops that `refine` proves and ones it refuses, and properties over generated records and mangled bytes |
| `make test-parallel` | `parallel.map` over isolates: order, balance, errors, what crosses and shared arguments |
| `make test-kernel` | The kernel's test suite, the extension tests, the contract examples and `tests/cli.sh` |
| `make test-stlib` | The executable with the standard library |
| `make test-thorn` | THORN, from the kernel, with no time limit: its inference counts and what goes unproved, as on Shen/Scheme |
| `make test-native` | Native code written by hand: what runs, and what must be refused |
| `make test-structs` | Managed records, mutation, labelled evaluation order, namespace aliases, declaration validation and saved images in both executables |
| `make test-namespaces` | Library exports, aliases, imports, types and scoped DSL vocabulary in the base and stlib executables, and in their saved images |
| `make test-json` | JSON syntax/encoding, Unicode, exact numbers, builders, typing and images/GC |
| `make test-buffer` | Buffer/cursor bounds, copying, foreign lifetime, typed clients, format examples, grammars, typed grammars, grammars in isolates and images/GC |
| `make test-bytes` | Each byte scan and conversion against a loop in Shen, over random ranges and every byte, from typed code and in another isolate |
| `make test-layout` | Binary layouts: generated accessors against raw bytes, ranges, offsets, namespaces and inlining |
| `make test-hyperloglog` | HyperLogLog++ hashes, sparse and dense estimates, merges, every way keys go in against the others, and allocation stress |
| `make test-io` | Bounded chunk I/O, binary files and framing, socket endpoints/echo, native lifetimes, typed results and images/GC |
| `make test-net-udp` | In-memory IPv4/UDP echo, independent wire fixtures, queue and clock behavior, and allocation stress |
| `make test-net-tcp` | In-memory TCP echo, sliding-window recovery, stream backpressure, shutdown, and allocation stress |
| `make test-net-interface` | Shared IPv4 dispatch, UDP overflow, receive retry, and ICMP wire fixtures |
| `make test-net-clients` | DHCP lease lifecycle and DNS response handling |
| `make test-net-ipv6` | IPv6 extension headers and bounded reassembly, UDP checksums, ICMPv6, TCP path MTU, and SLAAC |
| `make test-net-multicast` | IGMP and MLD membership capacity, report deadlines, legacy querier compatibility, and bounded source filters |
| `make test-net-tun test-net-tap` | Linux IPv4 and IPv6 TCP, UDP, and ping over both devices with direct heap allocation checks. Both exercise multicast UDP with IGMP and MLD. TAP also exercises DHCP, DNS, and SLAAC. |
| `make test-http` | Request/response framing, streaming, persistent connections, shutdown, SQLite example, typing and images/GC |
| `make test-datalog` | Datalog answers/errors/generated programs against its plain evaluator, also in isolates, in parts and with joins shared out; Shen/KL dependency analysis and source-fact matching/reach/impact with independent graph oracles |
| `make test-datalog-swipl` | The same generated programs against SWI-Prolog's tabling, if `swipl` is there |
| `make test-ffi` | C functions called from Shen and C written for Shen, against `tests/ffi_lib.c`, memory outside the heap, and the SQLite and socket libraries |
| `make test-curl` | Optional libcurl adapter, independent loopback HTTP/TLS fixtures, downloader, typing and images/GC; needs libcurl development headers, Python 3 and `openssl` |
| `make test-fs` | Filesystem metadata, paths, bounded traversal, replacement, cleanup, typing, images/GC and the copy application; needs a C compiler and Python 3 |
| `make test-shen-git` | The Git library through a typed client, and the `shen-git` client's repositories, patches, packs, modes and outcomes against Git; needs a C compiler, zlib's headers, Git 2.29 or newer and Python 3.8 or newer |
| `make test-fault-proxy` | The `fault-proxy` example's faults, scenarios, logs, control port and stopping, against independent Python clients and upstreams; needs Python 3, and skips on a static build |
| `make test-process` | Child lifecycle, argv/environment/cwd, bounded communication, pipelines, inheritance, typing, images/GC and streaming memory; needs a C compiler and Python 3 |
| `make test-tree-sitter` | Tree/query snapshots, independent C/coordinate oracles, types, images/GC and bounded source facts; needs a C compiler, Python 3 and `make deps-tree-sitter` on shared-capable builds |
| `make test-overrides` | Each kernel function that Shen/JIT replaces beside the kernel's own definition, over generated values, as compiled and through C |
| `make check-lowerer` | Checks the stage 0 output against the lowerer's invariants |
| `make check-generated` | Compares the generated files with `generated.sha256`. `make update-generated` rewrites it after a change to the lowerer, the port or the lowered test programs |
| `make check-docs` | Checks documentation links, heading anchors, guide page registration and module coverage |
| `make test-kl-stress`, `make test-kernel-stress` | The same with frequent collections |
| `make test-lib-stress` | The libraries' saved images reloaded with a collection at every allocation, which their own suites leave out |
| `make test-san` | `test`, `test-jit`, `test-ops`, `test-kl`, FFI, isolates, typed programs, closed executables, and the libcurl, filesystem, subprocess and Tree-sitter adapters under AddressSanitizer and UBSan |
| `make test-x86` | `test`, `test-jit`, `test-ops`, `test-kl`, FFI and typed programs, built as x86-64 code (under Rosetta on Apple silicon) |
| `make test-differential` | Each primitive over generated values, however it is compiled and through C, and properties they must keep. `make differential-scheme` lists what differs from Shen/Scheme, to read and not to pass |
| `make fuzz-native` | Mutated code objects, run if the checker accepts them |
| `make test-ctrlc-windows` | A real Ctrl-C to the REPL on Windows, through a console |
| `make test-linux` | Every suite on Linux arm64 and x86-64, in Docker, from a source tarball. Needs pandoc, as `make dist` does |
| `make deps` | Fetches the kernel and the earlier release of Shen/JIT that makes the generated files |
| `make bench` | The kernel's benchmarks and Shen/Scheme's realistic ones, under Shen/JIT and Shen/Scheme, compared. `make bench SEAL=1` runs Shen/JIT sealed |
| `make bench-numeric` | Numeric programs and a path tracer, in C and in Shen with raw registers, and the same as typed programs, the numeric ones with boxed floats too |
| `make bench-independent` | Workloads never used for tuning (the kernel's test suite, installing the standard library, a prover), to check that gains are not fitted to the benchmarks |
| `make clean` | Removes what `make` builds in `build/`, but for the generated files and `shen-jit-stlib` |
| `make guide` | Renders this guide and its documents' pages to `build/guide/`, with [pandoc](https://pandoc.org) |
| `make dist` | Writes a source tarball, `build/shen-jit-VERSION.tar.gz`, with this guide rendered, once the generated files match |

To run the test suites from a source tarball, point `KERNEL_DIR` at a directory with the kernel's `tests` and
`extensions`, and its `klambda` for `make test-overrides`:

```sh
make stlib
make deps-tree-sitter
make KERNEL_DIR=/path/to/kernel test-core test-libs
```

Windows CI runs these suites and GC stress. `tests/cli.sh` leaves out the tests that
send a signal, which `make test-ctrlc-windows` covers, or use the profiler. The sanitizers stay on Linux and macOS.

[AGENTS.md](https://github.com/tizoc/shen-jit/blob/main/AGENTS.md) has more on working on it.

### More

- [How Shen/JIT works](https://github.com/tizoc/shen-jit/blob/main/docs/design.md): the build, frames and calls, values
  and the collector.
- [Shen/JIT semantics](https://github.com/tizoc/shen-jit/blob/main/docs/semantics.md): the behaviour it implements, and
  where that differs from Shen/Scheme.
- [Shen/JIT instructions and frames](https://github.com/tizoc/shen-jit/blob/main/docs/bytecode.md): the instruction set
  and the lowering rules.
- [Calling C in full](https://github.com/tizoc/shen-jit/blob/main/docs/ffi.md): plain C, C written for Shen, and how it
  works.
