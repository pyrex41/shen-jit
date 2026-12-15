# Getting started

## Install

Each platform’s [release archive](https://github.com/tizoc/shen-jit/releases) includes three executables.

- `shen-jit` starts the language and compiler.
- `shen-jit-stlib` also loads the [standard library](programs.md#the-standard-library).
- `shen-jit-thorn` has the standard library and the [THORN prover](programs.md#compiling-a-thorn-problem) ready to use.

The archive also includes `lib/`, `include/`, `guide/index.html`, `tools/`, `example-apps/` and `tests/`.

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
[call C](ffi.md). The executable is the whole installation, so copy it anywhere, such as a directory on your
`PATH`, unless you use the libraries in `lib/`: keep that directory beside the executable, or name it in
`SHEN_JIT_PATH` ([Modules](modules.md)).

```sh
tar xzf shen-jit-VERSION-linux-x86_64.tar.gz
cd shen-jit-VERSION-linux-x86_64
./shen-jit --version
```

If macOS refuses to run a downloaded executable, clear its quarantine: `xattr -dr com.apple.quarantine .` in the
directory you unpacked.

### From source

A release's source tarball needs only a C11 compiler (clang or gcc), `make` and a POSIX system with the maths
library: on Debian or Ubuntu, `apt install gcc make`. It carries, in `generated/`, the files that take an earlier
Shen to make.

```sh
tar xzf shen-jit-VERSION.tar.gz
cd shen-jit-VERSION
make                              # build/shen-jit
make stlib                        # build/shen-jit-stlib
make thorn-image                  # build/shen-jit-thorn (also builds shen-jit-stlib)
make install PREFIX=/usr/local    # copies build/shen-jit to PREFIX/bin
```

`make install` copies only `shen-jit`, under `DESTDIR` if that is set. It leaves out `shen-jit-stlib`, `shen-jit-thorn` and the libraries in `lib/`,
which an installed executable finds through `SHEN_JIT_PATH`.

`make release` strips debug information and symbols. The resulting single file also carries
the differences needed to produce a smaller native runtime for [closed builds](modules.md#closed-builds).
`make STATIC=1`
links statically, for an executable that runs anywhere and cannot load libraries.

The JIT maps memory that is writable and executable, so a system that forbids that will not run it.

For a checkout, [`make deps`](building.md) fetches the Shen kernel, an earlier release of
Shen/JIT and shen-compose.

### On Windows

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

## First steps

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

Next, [write a Shen program](language.md) or [run a file from the command line](cli.md).
