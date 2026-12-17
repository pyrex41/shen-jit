# Shipping programs

Use a [module descriptor](modules.md#building-a-program) to build an executable from source
files. To keep an interactive session's definitions, save an image instead. Both approaches
can include the standard library.

## The standard library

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

## Compiling a THORN problem

Binary releases include the experimental `shen-jit-thorn` prover with the
standard library and THORN already loaded. From the unpacked archive,
run `./shen-jit-thorn eval -l problem.shen` with your own problem file.
To compile it, run `./shen-jit-thorn script tools/thorn-compile.shen problem.shen solve`,
then `./solve`. Use a fresh process for each trusted problem.

From source, run `make thorn-image` once. It builds a separate executable
and reuses it until its inputs change. The Schubert example below uses
the kernel problem collection from `make deps` in a checkout.
THORN writes the last proof to `prf.txt` in the working directory.
Generated names in the proof can differ from the ordinary prover’s
by a constant offset per prefix because specialization also generates fresh names.

```sh
make thorn-image
root=$PWD
out=$(mktemp -d)
problem="$root/.deps/kernel/lib/thorn/Problems/schubert.shen"
(cd "$out" && "$root/build/shen-jit-thorn" eval -l "$problem")
```

For repeated runs, prepare the database once. The compiler runs the setup
forms and saves the queries as code. Each launch runs the proof searches.
For Schubert’s Steamroller, check for 5,088,693 inferences and a true result.

```sh
build/shen-jit-thorn script tools/thorn-compile.shen --closed "$problem" "$out/steamroller"
(cd "$out" && ./steamroller)
```

Use an untyped file ending in one or more top-level `(<-kb Goal)` forms.
Queries interleaved with setup or inside other forms are unsupported.
Choose a new output path. The builder checks for a readable file before
running setup and again before saving, including aliases of the input.
These checks cannot prevent a concurrent change to the path.
The closed builder needs a fixed database.
Use a full build by omitting `--closed` if the problem has no database
or the query needs runtime evaluation. The closed builder also rejects
theorem constructors that make arbitrary calls by computed name. The [usual saving restrictions](#saving-a-program)
apply. Reuse the prepared prover across problem files. Building the
prover or compiling a standalone executable for each input can cost
more than a single source run.

This tool assumes standard THORN helpers, a single database, no nested
searches and ample Prolog memory. Like the kernel test harness it sets
the timeout to 1,000,000 seconds. Changing it disables specialization
at query entry. An active specialized search rejects a nested search
or database replacement. Use the ordinary prover if deadlines,
resource exhaustion or custom search callbacks affect the result.

By default the prover specializes depth checks, hypothesis scans and
rule groups where the generated clauses match. This includes Horn databases
with several predicates or arguments. It allocates no failure
table. To opt in to reuse of
exhausted failures within a query, configure caching before the database
loads. For a standalone build, pass `--cache` to the compiler.

```sh
(cd "$out" && "$root/build/shen-jit-thorn" eval \
  -e '(thorn.memo.configure auto auto auto)' -l "$problem")
build/shen-jit-thorn script tools/thorn-compile.shen --cache --closed \
  "$problem" "$out/steamroller-cached"
```

The configuration arguments are minimum remaining depth, whether to probe
late in non-Horn searches, and maximum entries. Use nonnegative integers
for depth and size, a Boolean for late probes, or `auto` for the automatic
setting. With `(thorn.memo.configure 0 true auto)` and automatic predicate
selection, a non-Horn search without rewriting stops late probes for the
query if the first 64 miss. Early probes continue. Select a positive
numeric capacity to keep late probes enabled regardless of hits.
Explicitly setting capacity to zero selects the original
database compiler in the prepared image for comparison. To restrict non-Horn caching
to a list of predicate names, configure `(thorn.memo.only [eats])` before
loading the database.

Run `make test-thorn-image` to compare the supplied problems with the standard
library host. A separate audit changes the proof filename in temporary
provers so every query leaves its own file. It also lets errors escape
from `<-kb` so a failed search cannot hide an exception. It compares each file with
the ordinary prover's output. For the bundled problems it allows one offset
per generated name prefix. If a problem mentions a name like `c1`, `f2`
or `x3`, the comparison requires identical bytes.
Use `python3 -B tests/bench/thorn_compile.py --audit` to audit the default
and add `--cache` to audit with failure caching enabled.

For a separate differential check, run
`python3 -B tests/bench/thorn_differential.py --count 100 --jobs 2`.
The generator mixes unary and binary relations, quantified and ground
goals, recursion, equality, repeated queries and database replacement.
It compares each result, inference count, unproved goal and proof with
stock using the same generated-name check as the audit. It runs the
default prover, explicit zero capacity and two cache settings. Replay a failure using
`--start SEED --count 1`. Each worker runs one prover at a time.

On Unix builds that can load shared libraries, `make test-thorn-properties`
runs three sets of 24 problems with [prop](prop.md). Each compares stock
THORN with the default prover and automatic and aggressive caching.
The first generates Horn rules and first-order formulas. The second
also draws Prolog vectors of 12 to 131 slots. The third turns directed
graphs into Horn rules and checks every answer against an independent
reachability calculation. It repeats the first query after the others.

For longer runs, use `make process thorn-image` and then, for example,

```sh
python3 -B tests/bench/thorn_generate.py --trials 2500 --seed 1
python3 -B tests/bench/thorn_generate.py --trials 1500 --seed 1 --memory
python3 -B tests/bench/thorn_generate.py --trials 100 --seed 42 --graph
```

The generator shrinks failing inputs and prints the resulting problem.
Give `--keep` a new directory name to choose where it saves the inputs
and statistics. It refuses an existing directory. Replay a trusted saved
example with `python3 -B tests/bench/thorn_generate.py --replay DIR/shrunk.shen`.
Use `thorn_differential.py` for equality and complexity limits.

For four rotating rounds on Unix, run
`python3 -B tests/bench/thorn_compile.py --cpu --rounds 4`. Add `--cache`
to measure with failure caching enabled. Build time,
first launch and median fresh process CPU times are separate. Timed
runs leave THORN's usual output path alone and compare only the final
proof. Both runs check inference counts and unproved goals for every query.

The search benchmark runs separately from the fast tests.
Run `python3 -B tests/bench/thorn_compile.py --search-stress --cpu --rounds 3`
to compare the default prover with stock. It times a non-Horn database and
a single-predicate Horn database separately, checking all five unproved
goals, their inference counts and their empty proof files.

## Building an executable

Build a module that declares a `main` entry point with `shen-jit build app/app.shenmod -o hello`.
The executable runs the entry point with its arguments in `*argv*`. See
[Building a program](modules.md#building-a-program) for a complete descriptor and the rules
for sealing, [closed builds](modules.md#closed-builds) and [typed programs](modules.md#typed-programs).

See [Optional source maps](cli.md#optional-source-maps) to keep definition locations alongside an executable.

## Saving a program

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
