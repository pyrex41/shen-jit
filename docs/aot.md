# Executables in C and Wasm

`tools/aot-build.sh` compiles a program ahead of time: its bytecode becomes C, which a C compiler builds with a small
runtime into a native executable or a `wasm32-wasi` module. Nothing in it compiles code as it runs, so it needs no
SLJIT and runs where that cannot, such as in a WebAssembly engine.

The program comes as a slice shaken by [Yggdrasil](https://github.com/pyrex41/yggdrasil): the KLambda its entry point
can reach and nothing else, with a manifest that says which files hold the program and whether it evaluates code.

```sh
yggdrasil shake app.shen out/
tools/aot-build.sh out/ app
tools/aot-build.sh out/ app.wasm --target wasm32-wasi
```

The build lowers the slice with the Shen/JIT in `build/`, building it first if it must, writes the C with `aot-emit`,
and compiles it with `cc`, or `CC`. It finds the kernel's KLambda in Yggdrasil's checkout, with `YGGDRASIL_ROOT`, or
in `KERNEL_DIR`, as `make` does, or in `.deps/kernel`; `--kernel-dir` names it instead.

| Option | Meaning |
| --- | --- |
| `--target native` or `wasm32-wasi` | What to build; native by default |
| `--opt -O2` or `-Os` | The C compiler's optimisation, `-O2` by default |
| `--portable-mem` | A heap that `malloc` gives, as on Wasm, instead of reserved address space |
| `--deep-calls`, `--c-calls` | How deep calls may nest: see [How deep calls nest](#how-deep-calls-nest). Deep by default |
| `--stack-size SIZE` | With `--c-calls`, the stack calls nest on, such as `64M`, and at least `512K` |
| `--no-stack-check` | Natively with `--c-calls`, no check that calls stay within the C stack |
| `--no-tail-calls` | On Wasm, tail calls through a loop, for engines without the tail call proposal |
| `--emit-c FILE`, `--c-only` | Keep the C, or stop there |
| `--keep-build` | Keep the scratch directory beside the output |

## What it leaves out

An executable holds the slice's functions, compiled, and the runtime's collector and primitives. It cannot evaluate
or define code: a slice whose manifest says `needs-eval=true` is refused, and so is one that defines a function
twice. Isolates, the foreign function interface and `save-executable` are not there either, and raise an error that
says so. The settings `SHEN_JIT_MAX_HEAP`, `SHEN_JIT_SEMISPACE` and `SHEN_JIT_GC_STRESS` apply as they do to `shen-jit`; without `SHEN_JIT_SEMISPACE` the heap starts at 512 KB a semispace and grows.

On the benchmark programs (`make bench-aot`, macOS arm64, Apple clang 21), its calls take 1.0 to 1.5 times as long
as the JIT's, tail calls 1.1 to 1.3 times, and code that allocates as it goes, such as `nrev`, or that sets up `trap-error`,
2.1 to 2.7 times. Each Shen call is a C call with a C frame of its own,
values live in stack slots the collector can see, and the heap pointer is read from memory and written back at each
allocation, where the JIT keeps it in a register: passing it in one natively, measured by hand on `nrev`, took a sixth
off, and is not done, as on Wasm a pair of results is returned through memory. `trap-error` pushes and pops a
handler record in memory. What it gives is a small executable that runs where native
code cannot be generated: a program of 170 functions, the kernel's parts it
uses among them, builds to about 270 KB natively and 360 KB as Wasm.

## How deep calls nest

By default, `--deep-calls`, a Shen call is a C call until the C stack, or on Wasm the engine's own, has used a
bounded part. A call past that makes no C call: the caller saves what it holds outside its frame and returns, and so
does each caller below it, back to a loop that runs the callee and then resumes each caller from the guest stack. So
calls nest as deep as under the JIT, which grows the guest stack as it needs: ten million frames of a simple function
on the system's stack, and on wasmtime's and Node's default stacks. The engine's stack holds only a bounded part, so a
browser's should do as well, though none has been tried. Past what the guest stack may grow to, a call raises "stack
overflow", which `trap-error` catches as any other. The check before each call costs about a quarter more on a
program that does little but call, such as `fib`, and nothing measurable on the others.

One kind of call nests on the C stack all the same: one that `shen-jit.apply` makes, from C, as the function that
`fn` gives for a function of more than four arguments does when it is called with all of them. Those may nest about
360 deep on Wasm before one raises "stack overflow", and far deeper natively.

With `--c-calls`, every Shen call is a C call, so calls nest on the C stack alone. Natively, each function compares
the C stack with what is left before it runs: on the system's 8 MB stack that allows about 150,000 frames of a simple
function, past which a call raises "stack overflow". `--stack-size` gives the program more: it then runs on a thread
with that stack, so that `--stack-size 256M` takes a million frames. `--no-stack-check` leaves the comparison out, and
recursion too deep then crashes the process. On Wasm, such calls nest on the engine's stack, which the module can
neither see nor set: `--stack-size` says how much the engine will give, 512 KB by default, which is wasmtime's, and
the guest stack is capped at what that holds, about 1,400 frames of a simple function, fewer through closures or
`thaw`. Give the engine as much when running the module:

```sh
tools/aot-build.sh out/ app.wasm --target wasm32-wasi --c-calls --stack-size 64M
wasmtime run -W max-wasm-stack=67108864 app.wasm
SHEN_JIT_WASM_STACK_MB=64 node tools/run-wasi.mjs app.wasm
```

`tools/run-wasi.mjs` runs a module under Node's WASI, in a worker with that stack when `SHEN_JIT_WASM_STACK_MB` is set.
A browser's stack, about 1 MB, cannot be raised.

## Tail calls and the calling convention

A Shen call in tail position is a C tail call (`musttail`) where the compiler makes one: natively with Clang or GCC 15,
and on Wasm with the tail call proposal, which wasmtime, Node, Chrome 112, Firefox 121 and Safari 18.2 have.
`--no-tail-calls` builds a module for engines without it, and so does a compiler without `musttail`: a tail call then
returns to a loop that makes it. Natively, Clang's machine outliner, which turns the sequences every function repeats
into calls, is turned off, and Clang's `preserve_none` convention saves no registers that the callee does not use:
`fib` took 2.9 times as long with neither.

## Wasm toolchains

`--target wasm32-wasi` uses the WASI SDK in `.deps/wasi-sdk` where there is one, or the compiler that `WASI_CC` names,
with the flags in `WASI_FLAGS`. Nix gives a compiler for that target alone, which needs no flags, and its linker:

```sh
nix build --out-link .deps/wasi-cc nixpkgs#pkgsCross.wasi32.stdenv.cc
nix build --out-link .deps/lld nixpkgs#lld
PATH=$PWD/.deps/lld/bin:$PATH WASI_CC=$PWD/.deps/wasi-cc/bin/wasm32-unknown-wasip1-clang make test-aot
```

`make test-aot` runs the Wasm cases where it finds such a compiler and a runtime: wasmtime, or Node 24 or newer.
Node 22.23 crashed on modules that both of those run.
