CC ?= cc
# Functions start on 32 bytes, so that a hot one's loops keep their alignment
# whatever else in the C code changes: on a Ryzen 5 5600X, an unrelated edit made
# 32-item vector equality take 1.32 times as long.
CFLAGS ?= -std=c11 -O2 -g -Wall -Wextra -Wno-unused-parameter -falign-functions=32
# The maths library, for floor and the like, libdl, for dladdr in the profiler,
# and libpthread, for threads: glibc keeps them apart from libc (libdl and
# libpthread until 2.34).
ifeq ($(OS),Windows_NT)
# Static, so that the executable needs nothing but Windows, with the C stack of Linux's default.
LDLIBS ?= -static -lm -lpthread -Wl,--stack,8388608
MAIN_FLAGS := -municode
# Windows runs only what is named .exe, so executables are written under both names.
AS_EXE = cp $(1) $(1).exe
EXE := .exe
else
LDLIBS ?= -lm -ldl -lpthread
AS_EXE = :
EXE :=
endif
# SLJIT without its debug checks and verbose output, which made the runtime a
# quarter larger at the same speed. Its compiler struct changes with them, so
# everything that includes its header gets the same flags. test-san and
# test-x86 compile everything with SLJIT's defaults, so its assertions still
# run there.
SLJIT_FLAGS := -DSLJIT_DEBUG=0 -DSLJIT_VERBOSE=0
# MAP_ANON, which glibc hides under -std=c11: without it SLJIT maps /dev/zero
# for its code, which fails where /dev is mounted noexec, as on Ubuntu. Empty,
# as the runtime sources define it, so test-x86, which compiles them
# in one command, sees no redefinition.
SLJIT_SRC_FLAGS := -D_DEFAULT_SOURCE=
BUILD := build
# The library that C written for Shen is tested with, for test-ffi and test-kernel.
FFI_TEST_LIB := $(BUILD)/ffi_test$(if $(EXE),.dll,.so)
CURL_ADAPTER := $(BUILD)/shen-curl$(if $(EXE),.dll,.so)
FS_ADAPTER := $(BUILD)/shen-fs$(if $(EXE),.dll,.so)
PROCESS_ADAPTER := $(BUILD)/shen-process$(if $(EXE),.dll,.so)
SHEN_GRAMMAR := $(BUILD)/tree-sitter-shen$(if $(EXE),.dll,.so)
TREE_SITTER_ADAPTER := $(BUILD)/shen-tree-sitter$(if $(EXE),.dll,.so)
# Your own paths and targets, which git ignores: see the variables below.
-include local.mk
.DEFAULT_GOAL := all
# STATIC=1 links statically, for a Linux executable that runs anywhere. It gives up loading
# libraries (docs/ffi.md): glibc's static dlopen loads a second libc.
ifdef STATIC
LDLIBS := -static -lm -ldl -lpthread
$(BUILD)/ffi.o: CFLAGS += -DSHEN_JIT_STATIC
endif
# The release number: *release* and *port* in the image, and the tarball's
# name.
VERSION := $(shell cat VERSION)

RUNTIME_SRC := src/runtime/heap.c src/runtime/objects.c src/runtime/image.c src/runtime/closed.c src/runtime/prims.c \
               src/runtime/reader.c src/runtime/loader.c src/runtime/jit.c src/runtime/dict.c \
               src/runtime/profile.c src/runtime/ffi.c src/runtime/win32.c \
               src/runtime/program.c src/runtime/isolate.c
RUNTIME_HDR := src/runtime/track.h src/runtime/delta.h src/runtime/value.h src/runtime/vm.h src/runtime/ops.h src/runtime/reader.h src/runtime/jit.h src/runtime/win32.h src/runtime/file.h src/runtime/stage0.h include/shen.h
SLJIT_OBJ := $(BUILD)/sljitLir.o
RUNTIME_OBJ := $(patsubst src/runtime/%.c,$(BUILD)/%.o,$(RUNTIME_SRC))

# shasum comes with perl, which a system with only a C compiler may not have.
SHA256 := $(shell command -v sha256sum 2>/dev/null || echo shasum -a 256)
# An image loads only into the build that wrote it.
BUILD_ID := $(shell cat $(RUNTIME_SRC) $(RUNTIME_HDR) | $(SHA256) | cut -c1-16)

.PHONY: test-layout all release install stlib test-stlib test-thorn test-native test-buffer test-json test-io test-net-udp test-net-tcp test-http test-datalog test-datalog-swipl bench-datalog bench-datalog-closed bench-datalog-souffle test-ffi test-differential test-overrides differential-scheme fuzz-native generated update-generated check-generated deps host guide dist test test-san test-x86 test-jit test-ops test-kl test-kl-stress test-kernel test-kernel-stress test-stage1-stress test-lib-stress test-core test-libs test-ctrlc-windows test-linux bench bench-independent bench-numeric stage0 check-lowerer measure load-kernel clean

all: $(BUILD)/shen-jit

# Optional: the runtime itself has no libcurl dependency.
.PHONY: curl test-curl
curl: $(CURL_ADAPTER)

$(CURL_ADAPTER): lib/curl.c lib/build-curl.sh include/shen.h | $(BUILD)
	CC="$(CC)" CFLAGS="$(CFLAGS)" sh lib/build-curl.sh $@

test-curl: $(BUILD)/shen-jit
	CC="$(CC)" sh tests/curl.sh $(SHEN_JIT)

.PHONY: fs test-fs
fs: $(FS_ADAPTER)

$(FS_ADAPTER): lib/fs.c lib/adapter.h lib/build-fs.sh include/shen.h | $(BUILD)
	CC="$(CC)" CFLAGS="$(CFLAGS)" sh lib/build-fs.sh $@

test-fs: $(BUILD)/shen-jit
	CC="$(CC)" sh tests/fs.sh $(SHEN_JIT)

# Optional: the git library's adapter, for POSIX systems with zlib, and its example client.
.PHONY: git shen-git test-shen-git
SHEN_GIT_APP := example-apps/shen-git
SHEN_GIT_NATIVE := $(BUILD)/shen-git-native.so
git: $(FS_ADAPTER) $(SHEN_GIT_NATIVE)
shen-git: $(BUILD)/shen-git

$(SHEN_GIT_NATIVE): lib/git/native.c lib/git/build-native.sh include/shen.h | $(BUILD)
	CC="$(CC)" CFLAGS="$(CFLAGS)" sh lib/git/build-native.sh $@

$(BUILD)/shen-git: $(BUILD)/shen-jit $(FS_ADAPTER) $(SHEN_GIT_NATIVE) \
                  $(SHEN_GIT_APP)/shen-git.shenmod $(wildcard $(SHEN_GIT_APP)/*.shen) \
                  $(wildcard lib/*.shen lib/*.shenmod lib/git/*.shen lib/io/*.shen)
	$(BUILD)/shen-jit build $(SHEN_GIT_APP)/shen-git.shenmod --closed -o $@

test-shen-git: $(BUILD)/shen-jit
	CC="$(CC)" sh $(SHEN_GIT_APP)/test.sh $(SHEN_JIT)

.PHONY: fault-proxy test-fault-proxy
FAULT_PROXY_APP := example-apps/fault-proxy
fault-proxy: $(BUILD)/fault-proxy$(EXE)

$(BUILD)/fault-proxy$(EXE): $(BUILD)/shen-jit \
                            $(FAULT_PROXY_APP)/fault-proxy.shenmod $(wildcard $(FAULT_PROXY_APP)/*.shen) \
                            $(wildcard lib/*.shen lib/*.shenmod lib/io/*.shen)
	$(BUILD)/shen-jit build $(FAULT_PROXY_APP)/fault-proxy.shenmod -o $@

test-fault-proxy: $(BUILD)/shen-jit
	sh $(FAULT_PROXY_APP)/test.sh $(SHEN_JIT)

.PHONY: process test-process
process: $(PROCESS_ADAPTER)

$(PROCESS_ADAPTER): lib/process.c lib/adapter.h lib/process-posix.h lib/process-win.h lib/build-process.sh include/shen.h | $(BUILD)
	CC="$(CC)" CFLAGS="$(CFLAGS)" sh lib/build-process.sh $@

test-process: $(BUILD)/shen-jit
	$(BUILD)/shen-jit eval -l tests/process_rule_scope.shen | $(FFI_RESULT)
	sh tests/refused.sh $(SHEN_JIT) tests/process_env_refused.shen -m process
	CC="$(CC)" sh tests/process.sh $(SHEN_JIT)

# Bignums, which need GMP's library.
.PHONY: test-bignum
test-bignum: $(BUILD)/shen-jit $(BUILD)/shen-jit-stlib
	sh tests/bignum.sh $(SHEN_JIT) $(abspath $(BUILD)/shen-jit-stlib)
	sh tests/refused.sh $(SHEN_JIT) tests/bignum_refused.shen -m bignum

# Formulas over the integers, and what refine proves with them as typed code is checked.
.PHONY: test-smt test-smt-z3 test-smt-programs test-smt-types
test-smt: test-smt-programs test-smt-types

test-smt-programs: $(BUILD)/shen-jit $(BUILD)/shen-jit-stlib
	sh tests/smt.sh $(SHEN_JIT) $(abspath $(BUILD)/shen-jit-stlib)

test-smt-types: $(BUILD)/shen-jit
	sh tests/refused.sh $(SHEN_JIT) tests/smt_refused.shen -m smt
	SHEN_JIT_MAX_HEAP=512M sh tests/refused.sh $(SHEN_JIT) tests/refine_refused.shen -m refine -m buffer
	SHEN_JIT_MAX_HEAP=512M sh tests/refused.sh $(SHEN_JIT) tests/refine_contracts_refused.shen -m buffer/contracts
	$(BUILD)/shen-jit eval -m tools/check-opt.shenmod -l tests/check_opt.shen < /dev/null | \
	  grep -a 'FAIL\|uncaught\| checks, ' | awk '{ print } END { exit !/ 0 failed$$/ }'

# The same formulas against Z3, an independent solver, if z3 is there.
test-smt-z3: $(BUILD)/shen-jit
	sh tests/smt-z3.sh $(BUILD)/shen-jit

# Property-based testing with choice-stream shrinking and SMT seeding (lib/prop.shen, lib/prop/smt.shen).
.PHONY: test-prop
test-prop: $(BUILD)/shen-jit
	$(BUILD)/shen-jit eval -m prop -m prop/smt -l tests/prop.shen < /dev/null | \
	  grep -a '^FAIL \|^[0-9]* passed' | awk '{ print } END { exit !/ 0 failed/ }'
	$(BUILD)/shen-jit eval -m prop -m prop/smt -e '(tc +)' -e '(optimise +)' \
	  -e '(load "tests/prop_typed.shen")' \
	  -e '(if (prop-typed.all) (output "prop typed ok~%") (error "prop typed failed"))' < /dev/null | \
	  grep -qx 'prop typed ok'
	$(BUILD)/shen-jit eval -m prop -m prop/smt -m json -m buffer -m option -m word -m bytes -m hyperloglog \
	  -l lib/git/diff.shen -l tests/lib_prop.shen < /dev/null | \
	  grep -a '^FAIL \|^[0-9]* passed' | awk '{ print } END { exit !/ 0 failed/ }'

# E-graphs and equality saturation with SMT rule verification (lib/egraph.shen, lib/egraph/smt.shen).
.PHONY: test-egraph
test-egraph: $(BUILD)/shen-jit
	$(BUILD)/shen-jit eval -m egraph -m egraph/smt -l tests/egraph.shen < /dev/null | \
	  grep -a '^FAIL \|^[0-9]* passed' | awk '{ print } END { exit !/ 0 failed/ }'
	$(BUILD)/shen-jit eval -m egraph -m egraph/smt -e '(tc +)' -e '(optimise +)' \
	  -e '(load "tests/egraph_typed.shen")' \
	  -e '(if (egraph-typed.all) (output "egraph typed ok~%") (error "egraph typed failed"))' < /dev/null | \
	  grep -qx 'egraph typed ok'
	$(BUILD)/shen-jit eval -m egraph -m egraph/smt -m prop -l tests/egraph_prop.shen < /dev/null | \
	  grep -a '^FAIL \|^[0-9]* passed' | awk '{ print } END { exit !/ 0 failed/ }'

# Linear-time regular expressions (lib/regex.shenmod, lib/regex/*.shen).
.PHONY: test-regex
test-regex: $(BUILD)/shen-jit
	$(BUILD)/shen-jit eval -m regex -l tests/regex.shen < /dev/null | \
	  grep -a '^FAIL \|^[0-9]* passed' | awk '{ print } END { exit !/ 0 failed/ }'
	$(BUILD)/shen-jit eval -m regex -e '(tc +)' -e '(optimise +)' \
	  -e '(load "tests/regex_typed.shen")' \
	  -e '(if (regex-typed.all) (output "regex typed ok~%") (error "regex typed failed"))' < /dev/null | \
	  grep -qx 'regex typed ok'
	$(BUILD)/shen-jit eval -m regex -m prop -l tests/regex_prop.shen < /dev/null | \
	  grep -a '^FAIL \|^[0-9]* passed' | awk '{ print } END { exit !/ 0 failed/ }'

# Binary codecs (lib/codec.shenmod, lib/codec/*.shen): what defcodec makes, untyped, typed and proved by
# refine, over the executable's own image too; typed code over it that refine proves or refuses, a module
# that does not ask for refine, and properties over generated records and bytes.
.PHONY: test-codec
test-codec: $(BUILD)/shen-jit
	$(BUILD)/shen-jit eval -m codec -m io/file -l tests/codec_formats.shen \
	  -e '(set codec-test.*binary* "$(BUILD)/shen-jit")' -l tests/codec.shen < /dev/null | $(FFI_RESULT)
	$(BUILD)/shen-jit eval -m codec -m io/file -e '(tc +)' -l tests/codec_formats.shen -e '(tc -)' \
	  -e '(set codec-test.*binary* "$(BUILD)/shen-jit")' -l tests/codec.shen < /dev/null | $(FFI_RESULT)
	$(BUILD)/shen-jit eval -m refine -m buffer/contracts -m codec -m io/file -e '(tc +)' -l tests/codec_formats.shen \
	  -e '(tc -)' -e '(set codec-test.*binary* "$(BUILD)/shen-jit")' -l tests/codec.shen < /dev/null | $(FFI_RESULT)
	$(BUILD)/shen-jit eval -m tests/codec-test.shenmod < /dev/null | $(FFI_RESULT)
	SHEN_JIT_MAX_HEAP=512M sh tests/refused.sh $(SHEN_JIT) tests/codec_refused.shen \
	  -m refine -m buffer/contracts -m codec -e '(tc +)' -l tests/codec_formats.shen
	$(BUILD)/shen-jit eval -m prop -m codec -l tests/codec_formats.shen -l tests/codec_prop.shen < /dev/null | $(FFI_RESULT)

.PHONY: tree-sitter test-tree-sitter deps-tree-sitter check-roots change-map change-history test-change-map
tree-sitter: $(TREE_SITTER_ADAPTER)

$(TREE_SITTER_ADAPTER): lib/tree-sitter.c lib/build-tree-sitter.sh include/shen.h | $(BUILD)
	CC="$(CC)" CFLAGS="$(CFLAGS)" sh lib/build-tree-sitter.sh $@

.PHONY: source-index
source-index: export TREE_SITTER_SOURCE ?= $(if $(wildcard .deps/tree-sitter/lib/src/lib.c),.deps/tree-sitter)
source-index: $(BUILD)/shen-jit $(TREE_SITTER_ADAPTER) $(SHEN_GRAMMAR)

$(SHEN_GRAMMAR): vendor/tree-sitter-shen/src/parser.c vendor/tree-sitter-shen/src/tree_sitter/parser.h | $(BUILD)
	$(CC) $(CFLAGS) -shared -fPIC -o $@ $<

deps-tree-sitter:
	sh tools/tree-sitter-deps.sh .deps

.PHONY: test-tree-sitter-api
test-tree-sitter: test-tree-sitter-api test-change-map

test-tree-sitter-api: $(BUILD)/shen-jit
	sh tests/refused.sh $(SHEN_JIT) tests/tree_sitter_options_refused.shen -m tree-sitter
	CC="$(CC)" sh tests/tree_sitter.sh $(SHEN_JIT)

# Values from the heap held across a call that may collect, in src/runtime's C and in the C over
# include/shen.h: lib/'s adapters and the tests' libraries (tools/check-roots.shen).
# A new flag fails until it is fixed or listed with its reason in tools/check-roots-known.txt. Needs
# make deps-tree-sitter once; test-tree-sitter runs it too, after its fixture.
check-roots: $(BUILD)/shen-jit
	CC="$(CC)" sh tools/check-roots.sh $(SHEN_JIT) sources

# What a change did to the Shen code, from main or BASE to the working tree or the commit HEAD: each
# definition it adds, removes or changes, what that calls, the data it touches and what calls it, and the
# links between areas it makes or breaks (tools/change-map.shen).
# HTML=FILE writes it as a page instead, which tools/change-map.html draws. SUITES=1 adds the test
# targets that load what changed or name its files, which takes some seconds more.
BASE ?= main
HEAD ?=
HTML ?=
SUITES ?=
change-map: $(BUILD)/shen-jit $(FS_ADAPTER) $(SHEN_GIT_NATIVE) $(PROCESS_ADAPTER)
	SUITES="$(SUITES)" CC="$(CC)" $(SHEN_JIT) script tools/change-map-gather.shenmod $(SHEN_JIT) $(if $(HTML),--html $(HTML)) $(BASE) $(HEAD)

# A local server of this repository's history and its change maps, made on request and kept in
# build/change-history (tools/change-history.shen), at 127.0.0.1 and PORT, or a free port.
PORT ?= 0
change-history: $(BUILD)/shen-jit $(FS_ADAPTER) $(SHEN_GIT_NATIVE) $(PROCESS_ADAPTER)
	$(SHEN_JIT) script tools/change-history.shenmod $(SHEN_JIT) $(PORT)

# The change map over a small repository made for it, against tests/change-map.expected, and the history
# server over the same repository; it also runs in test-tree-sitter. UPDATE_CHANGE_MAP=1 writes the
# expected report, to read before committing.
test-change-map: $(BUILD)/shen-jit
	CC="$(CC)" sh tests/change-map.sh $(SHEN_JIT)

# The runtime alone, and the image stage 1 writes with it from the stage 0
# output.
$(BUILD)/runtime: src/runtime/main.c $(RUNTIME_OBJ) $(SLJIT_OBJ) $(RUNTIME_HDR) VERSION
	$(CC) $(CFLAGS) $(SLJIT_FLAGS) $(MAIN_FLAGS) -DSJ_VERSION='"$(VERSION)"' -o $@ src/runtime/main.c $(RUNTIME_OBJ) $(SLJIT_OBJ) $(LDLIBS)

$(BUILD)/shen-jit.img: $(BUILD)/runtime $(BUILD)/stage0/.done
	$(BUILD)/runtime --stage1 $(BUILD)/stage0 $@

# The executable: the runtime with the image appended, which it reads from the
# end of its own file. On macOS the
# linker's ad-hoc signature still runs, though strict verification
# (codesign --verify) rejects the appended data.
# A new file, not the old one rewritten: macOS caches a signature by file, and kills a
# binary whose contents changed under it.
$(BUILD)/shen-jit: $(BUILD)/runtime $(BUILD)/shen-jit.img
	rm -f $@
	cat $^ > $@
	chmod +x $@
	$(call AS_EXE,$@)

# Link the closed runner in the same order, omitting the closed builder.
# Only main, prims, jit and image need recompiling. Section collection drops
# the unused stage loader and image writer. Strip before computing offsets.
ifeq ($(shell uname -s),Darwin)
RUNNER_LDFLAGS := -Wl,-dead_strip
else
RUNNER_LDFLAGS := -Wl,--gc-sections
endif
RUNNER_OBJ := $(filter-out $(BUILD)/closed.o,$(RUNTIME_OBJ))
RUNNER_OBJ := $(subst $(BUILD)/prims.o,$(BUILD)/prims-runner.o,$(RUNNER_OBJ))
RUNNER_OBJ := $(subst $(BUILD)/jit.o,$(BUILD)/jit-runner.o,$(RUNNER_OBJ))
RUNNER_OBJ := $(subst $(BUILD)/image.o,$(BUILD)/image-runner.o,$(RUNNER_OBJ))

$(BUILD)/image-runner.o: CFLAGS += -ffunction-sections -fdata-sections
$(BUILD)/%-runner.o: src/runtime/%.c $(RUNTIME_HDR) Makefile | $(BUILD)
	$(CC) $(CFLAGS) $(SLJIT_FLAGS) -DSJ_RUNNER=1 -DSJ_BUILD_ID='"$(BUILD_ID)"' -c $< -o $@

$(BUILD)/runner: src/runtime/main.c $(RUNNER_OBJ) $(SLJIT_OBJ) VERSION Makefile
	$(CC) $(CFLAGS) $(SLJIT_FLAGS) $(MAIN_FLAGS) -DSJ_VERSION='"$(VERSION)"' -DSJ_RUNNER=1 \
	  $(RUNNER_LDFLAGS) -o $@ src/runtime/main.c $(RUNNER_OBJ) $(SLJIT_OBJ) $(LDLIBS)

$(BUILD)/pack-runtime: tools/pack-runtime.c src/runtime/delta.h | $(BUILD)
	$(CC) $(CFLAGS) -o $@ $<

release: $(BUILD)/runtime $(BUILD)/shen-jit.img $(BUILD)/runner $(BUILD)/pack-runtime
	cp $(BUILD)/runtime$(EXE) $(BUILD)/runtime-stripped$(EXE)
	cp $(BUILD)/runner$(EXE) $(BUILD)/runner-stripped$(EXE)
	strip $(BUILD)/runtime-stripped$(EXE) $(BUILD)/runner-stripped$(EXE)
	$(BUILD)/pack-runtime $(BUILD)/runtime-stripped$(EXE) $(BUILD)/runner-stripped$(EXE) $(BUILD)/runner.delta
	rm -f $(BUILD)/shen-jit
	cat $(BUILD)/runtime-stripped$(EXE) $(BUILD)/runner.delta $(BUILD)/shen-jit.img > $(BUILD)/shen-jit
	chmod +x $(BUILD)/shen-jit
	$(call AS_EXE,$(BUILD)/shen-jit)

# The executable is all there is to install: it carries its image. Not with
# install -s, which would drop the image.
PREFIX ?= /usr/local
install: $(BUILD)/shen-jit
	install -d $(DESTDIR)$(PREFIX)/bin
	install -m 755 $(BUILD)/shen-jit $(DESTDIR)$(PREFIX)/bin/shen-jit

$(BUILD)/%.o: src/runtime/%.c $(RUNTIME_HDR) | $(BUILD)
	$(CC) $(CFLAGS) $(SLJIT_FLAGS) -DSJ_BUILD_ID='"$(BUILD_ID)"' -c $< -o $@

# The build identifier covers every runtime source.
$(BUILD)/image.o $(BUILD)/image-runner.o: $(RUNTIME_SRC)
$(BUILD)/objects.o: vendor/xxhash/xxhash.h

$(SLJIT_OBJ): vendor/sljit/sljit_src/sljitLir.c | $(BUILD)
	$(CC) -std=c11 -O2 -g -w $(SLJIT_FLAGS) $(SLJIT_SRC_FLAGS) -c $< -o $@

$(BUILD)/test_runtime: tests/test_runtime.c $(RUNTIME_OBJ) $(SLJIT_OBJ) $(RUNTIME_HDR)
	$(CC) $(CFLAGS) $(SLJIT_FLAGS) -o $@ tests/test_runtime.c $(RUNTIME_OBJ) $(SLJIT_OBJ) $(LDLIBS)

# Generated inputs: what takes a Shen to make, the stage 0 output, the lowerer as
# KLambda and the lowered test programs. A release tarball carries them in
# generated/ (make dist) and builds from there with a C compiler alone, whatever
# the files' times; a checkout makes them from the kernel under BOOTSTRAP, the
# earlier release of Shen/JIT that tools/ci-deps.sh names. Shen/Scheme can take its
# place, and makes the same files. make deps fetches both and shen-compose
# into .deps, checked by hash, and generated.sha256 holds the hashes of what they
# make, which check-generated compares.
BOOTSTRAP ?= .deps/shen-jit/shen-jit$(EXE)
KERNEL_KL ?= .deps/kernel/klambda
KERNEL_ROOT := $(dir $(patsubst %/,%,$(KERNEL_KL)))
KERNEL_EXTENSIONS := $(KERNEL_ROOT)extensions
KERNEL_NAMESPACES := $(KERNEL_EXTENSIONS)/namespaces.shen
GENERATED := stage0/*.sbc stage0/*.forms port/lower.kl port/struct.kl port/module.kl port/overrides.kl port/shen-jit.kl bench/programs.sbc kl/ops.sbc stlib/stlib.kl

ifneq ($(wildcard generated/stage0),)
THORN_DIR := generated/thorn
$(BUILD)/generated.done:
	mkdir -p $(BUILD)
	cp -R generated/. $(BUILD)/
	touch $(BUILD)/stage0/.done $@

$(BUILD)/stage0/.done $(BUILD)/port/lower.kl $(BUILD)/port/struct.kl $(BUILD)/port/module.kl $(BUILD)/port/overrides.kl $(BUILD)/port/shen-jit.kl $(BUILD)/bench/programs.sbc $(BUILD)/kl/ops.sbc $(BUILD)/stlib/stlib.kl: $(BUILD)/generated.done
	@:
else
THORN_DIR = $(KERNEL_DIR)/lib/thorn
# The kernel's precompiled standard library, for make stlib.
$(BUILD)/stlib/stlib.kl: $(KERNEL_KL)/stlib.kl | host
	mkdir -p $(BUILD)/stlib
	cp $< $@

# The lowerer's files, which src/lowerer/lower.shen describes.
LOWERER := $(addprefix src/lowerer/,lower.shen inline.shen normalise.shen builders.shen emit.shen \
  registers.shen)

# The lowerer as one source, which tokl.shen compiles and the tools load: read as one
# file, a call in one of its files knows the arity of a function that another defines.
$(BUILD)/port/lower.shen: $(LOWERER)
	mkdir -p $(BUILD)/port
	cat $(LOWERER) > $@

# What the tools run under the host, with the lowerer's names and namespace changed, as a
# host that is Shen/JIT has its own lowerer sealed under them (src/lowerer/host.shen).
STAGE0_TOOLS := src/lowerer/host.shen src/lowerer/stage0.shen $(BUILD)/tools/lower.shen \
  $(BUILD)/tools/namespaces.shen
$(BUILD)/tools/lower.shen: $(BUILD)/port/lower.shen
	mkdir -p $(BUILD)/tools
	sed -e 's/shen-jit\.lower\./stage0.lower./g' -e 's/^(shen\.x\.namespace shen-jit\.lower$$/(shen.x.namespace stage0.lower/' \
	  -e 's/^  (use shen-jit)$$/  (use shen-jit) (use stage0)/' \
	  -e 's/(shen-jit\.sealed? /(stage0.sealed? /g' -e 's/(shen-jit\.inline-body /(stage0.inline-body /g' $< > $@
$(BUILD)/tools/%.shen: lib/%.shen
	mkdir -p $(BUILD)/tools
	sed -e 's/shen-jit\.lower\./stage0.lower./g' \
	  -e 's/(use shen-jit.lower)/(use stage0.lower)/' $< > $@

# The benchmark programs and the opcode tests, lowered by the lowerer.
$(BUILD)/bench/programs.sbc: tests/bench/programs.kl $(STAGE0_TOOLS) | host
	mkdir -p $(BUILD)/bench
	$(BOOTSTRAP) script src/lowerer/stage0.shen tests/bench/ $(BUILD)/bench/ programs > /dev/null

$(BUILD)/kl/ops.sbc: tests/kl/ops.kl $(STAGE0_TOOLS) | host
	mkdir -p $(BUILD)/kl
	$(BOOTSTRAP) script src/lowerer/stage0.shen tests/kl/ $(BUILD)/kl/ ops > /dev/null

# Stage 0: the lowerer compiled to KLambda, then the kernel, the port and the
# lowerer lowered under the host.
# Only the checkout needs shen-compose. Combine its package fragments in a
# fixed order so tokl compiles them in one pass, even under parallel make.
SHEN_COMPOSE ?= .deps/shen-compose/shen-compose$(EXE)
KERNEL_OVERRIDES := core declarations dict load macros prolog reader sequent sys toplevel track writer yacc
OVERRIDE_DIR := $(BUILD)/overrides
OVERRIDE_LAYERS := $(wildcard src/port/launcher/*.shen src/port/kernel/*.shen)
$(BUILD)/port/overrides.shen: $(OVERRIDE_LAYERS) $(wildcard $(SHEN_COMPOSE)) $(KERNEL_EXTENSIONS)/launcher.shen \
  $(addprefix $(KERNEL_ROOT)sources/,$(addsuffix .shen,$(KERNEL_OVERRIDES))) Makefile | host
	@command -v "$(SHEN_COMPOSE)" > /dev/null || { echo "run make deps or set SHEN_COMPOSE"; exit 1; }
	mkdir -p $(OVERRIDE_DIR) $(BUILD)/port
	"$(SHEN_COMPOSE)" --source "$(KERNEL_EXTENSIONS)" --file launcher.shen \
	  --layer src/port/launcher --output $(OVERRIDE_DIR) --only-changed --reindent
	"$(SHEN_COMPOSE)" --source "$(KERNEL_ROOT)sources" $(foreach name,$(KERNEL_OVERRIDES),--file $(name).shen) \
	  --layer src/port/kernel --output $(OVERRIDE_DIR) --only-changed --reindent
	cat $(addprefix $(OVERRIDE_DIR)/,$(addsuffix .shen,launcher $(KERNEL_OVERRIDES))) > $@

$(BUILD)/port/lower.kl $(BUILD)/port/overrides.kl: $(BUILD)/port/%.kl: $(BUILD)/port/%.shen src/lowerer/tokl.shen $(BUILD)/tools/namespaces.shen | host
	mkdir -p $(BUILD)/port
	$(BOOTSTRAP) script src/lowerer/tokl.shen $@ $< > /dev/null

$(BUILD)/port/%.kl: src/port/%.shen src/lowerer/tokl.shen $(BUILD)/tools/namespaces.shen | host
	mkdir -p $(BUILD)/port
	$(BOOTSTRAP) script src/lowerer/tokl.shen $@ $< > /dev/null

PORT_SOURCES := struct module overrides
$(BUILD)/port/shen-jit.kl: src/port/shen-jit.kl $(addprefix $(BUILD)/port/,$(addsuffix .kl,$(PORT_SOURCES)))
	cat $^ > $@

$(BUILD)/stage0/.done: $(BUILD)/port/lower.kl $(BUILD)/port/shen-jit.kl $(STAGE0_TOOLS) $(wildcard $(KERNEL_KL)/*.kl) | host
	mkdir -p $(BUILD)/stage0
	$(BOOTSTRAP) script src/lowerer/stage0.shen $(KERNEL_KL)/ $(BUILD)/stage0/ > /dev/null
	touch $@
endif

# What a checkout needs to make the generated files.
deps:
	sh tools/ci-deps.sh kernel .deps/kernel > /dev/null
	sh tools/ci-deps.sh shen-jit .deps/shen-jit > /dev/null
	sh tools/ci-deps.sh shen-compose .deps/shen-compose > /dev/null

# With a clearer message than the first command would give.
host:
	@command -v $(BOOTSTRAP) > /dev/null || { echo "no host at $(BOOTSTRAP): run make deps, or set BOOTSTRAP"; exit 1; }
	@test -d $(KERNEL_KL) || { echo "no kernel at $(KERNEL_KL): run make deps, or set KERNEL_KL"; exit 1; }

generated: $(BUILD)/stage0/.done $(BUILD)/port/lower.kl $(BUILD)/port/shen-jit.kl $(BUILD)/bench/programs.sbc $(BUILD)/kl/ops.sbc $(BUILD)/stlib/stlib.kl

# A change to the lowerer, the port or the test programs updates the manifest
# in the same commit; any other difference is drift.
update-generated: generated
	export LC_ALL=C; cd $(BUILD) && $(SHA256) $(GENERATED) > ../generated.sha256

# In C order: where /bin/sh is bash, a glob's order follows the locale.
check-generated: generated
	@export LC_ALL=C; cd $(BUILD) && $(SHA256) $(GENERATED) | sed 's/ \*/  /' > generated.sha256 && \
	  if diff -u ../generated.sha256 generated.sha256; then echo "generated files match generated.sha256"; \
	  else echo "generated files differ from generated.sha256 (make update-generated with the change that made them)"; exit 1; fi

.PHONY: check-docs
check-docs:
	python3 tools/check-docs.py

# The performance history's data, in perf-history/, which only these change. Measuring runs only
# when asked: make perf-history MACHINE=NAME times those of HISTORY_VERSIONS' archives this
# machine has no run of, beside two it has, or every one with FULL=1;
# make perf-history-sizes records every platform's sizes from the archives. Timings start at 0.9,
# the first release on kernel 43.7 with modules, which the workloads load; sizes start at 0.1.
# make perf-history-page writes what docs/performance-history.md includes from that data into
# build/perf-history/, which make guide and guide-native do first.
HISTORY_VERSIONS ?= 0.9 0.10 0.11 0.12 0.13 0.14 0.15 0.16 0.17 0.18 0.19 0.20
HISTORY_SIZE_VERSIONS ?= 0.1 0.2 0.3 0.4 0.5 0.6 0.7 0.8 $(HISTORY_VERSIONS)
HISTORY_ROUNDS ?= 7
.PHONY: perf-history perf-history-sizes perf-history-page
perf-history:
	@test -n "$(MACHINE)" || { echo "usage: make perf-history MACHINE=NAME (the machine's model, shown in public)" >&2; exit 1; }
	python3 tests/bench/history.py measure --machine "$(MACHINE)" --rounds $(HISTORY_ROUNDS) \
	  --kernel $(KERNEL_DIR) $(if $(FULL),--full) $(HISTORY_VERSIONS)

perf-history-sizes:
	python3 tests/bench/history.py sizes $(HISTORY_SIZE_VERSIONS)

perf-history-page:
	python3 tools/perf_history.py

# docs/guide.md lists the topics. check-docs checks it against the source files.
GUIDE_DOCS = $(filter-out docs/guide.md docs/development-log.md docs/overrides.md,$(wildcard docs/*.md))
GUIDE_APPS = $(wildcard example-apps/*/README.md)
PANDOC ?= pandoc
GUIDE_PANDOC := $(PANDOC) -f gfm -t html --standalone --toc --toc-depth=2 --section-divs --wrap=none \
  --template=site/template.html --lua-filter=site/guide.lua
guide: perf-history-page
	rm -rf $(BUILD)/guide && mkdir -p $(BUILD)/guide/assets
	$(GUIDE_PANDOC) -o $(BUILD)/guide/index.html docs/guide.md
	for src in $(GUIDE_DOCS); do \
	  page=$$(basename "$$src" .md); \
	  $(GUIDE_PANDOC) -M doc -M page=$$page -o $(BUILD)/guide/$$page.html "$$src" || exit 1; \
	done
	for src in $(GUIDE_APPS); do \
	  app=$$(basename "$$(dirname "$$src")"); \
	  $(GUIDE_PANDOC) -M doc -M page=examples -o $(BUILD)/guide/app-$$app.html "$$src" || exit 1; \
	done
	python3 tools/guide-index.py --check $(BUILD)/guide/search-index.js docs/guide.md $(GUIDE_DOCS) $(GUIDE_APPS)
	cp assets/*.png $(BUILD)/guide/assets/

.PHONY: guide-native test-guide-native
# Experimental. Keep the release and Pages builds on the reference pipeline.
GUIDE_TOOL := $(BUILD)/guide-tool$(EXE)
$(GUIDE_TOOL): $(BUILD)/shen-jit tools/guide.shen tools/guide.shenmod \
  $(wildcard lib/*.shen lib/*.shenmod lib/io/*.shen lib/io/*.shenmod)
	$(BUILD)/shen-jit build tools/guide.shenmod --closed -o $@

# Make versions and locales disagree on wildcard order. Give the native
# generator and its test oracle identical input order without changing guide.
guide-native test-guide-native: GUIDE_DOCS := $(sort $(GUIDE_DOCS))
guide-native test-guide-native: GUIDE_APPS := $(sort $(GUIDE_APPS))
guide-native: export SHEN_JIT_MAX_HEAP ?= 1G
guide-native: $(GUIDE_TOOL) $(FS_ADAPTER) perf-history-page
	rm -rf $(BUILD)/guide-native && mkdir -p $(BUILD)/guide-native/assets
	$(GUIDE_TOOL) docs/guide.md $(GUIDE_DOCS) $(GUIDE_APPS) --check docs/development-log.md \
	  docs/overrides.md $(wildcard docs/development-log/*.md) README.md AGENTS.md src/lowerer/README.md
	cp assets/*.png $(BUILD)/guide-native/assets/

.PHONY: test-markdown
test-markdown: $(BUILD)/shen-jit
	$(BUILD)/shen-jit eval -q -m markdown -l tests/markdown.shen

test-guide-native: test-markdown check-docs guide guide-native
	PANDOC="$(PANDOC)" python3 tests/guide-native.py

# A release tarball: the tracked files, generated/, which builds without a host,
# and guide/, the rendered guide, which saves each platform from needing pandoc. The
# generated files must match the manifest first.
DIST := shen-jit-$(VERSION)
dist: check-generated guide
	rm -rf $(BUILD)/$(DIST) && mkdir -p $(BUILD)/$(DIST)/generated
	git ls-files -z | tar --null -T - -cf - | tar -C $(BUILD)/$(DIST) -xf -
	cd $(BUILD) && tar -cf - $(GENERATED) | tar -C $(DIST)/generated -xf -
	mkdir -p $(BUILD)/$(DIST)/generated/thorn
	cp $(addprefix $(THORN_DIR)/,datatypes.shen THORN20.shen License.txt) $(BUILD)/$(DIST)/generated/thorn/
	cp -R $(BUILD)/guide $(BUILD)/$(DIST)/guide
	COPYFILE_DISABLE=1 tar -C $(BUILD) --no-xattrs -czf $(BUILD)/$(DIST).tar.gz $(DIST) # no macOS metadata
	rm -rf $(BUILD)/$(DIST)
	@echo "wrote $(BUILD)/$(DIST).tar.gz"

$(BUILD)/test_jit: tests/test_jit.c $(RUNTIME_OBJ) $(SLJIT_OBJ) $(RUNTIME_HDR)
	$(CC) $(CFLAGS) $(SLJIT_FLAGS) -o $@ tests/test_jit.c $(RUNTIME_OBJ) $(SLJIT_OBJ) $(LDLIBS)

test-jit: $(BUILD)/test_jit $(BUILD)/bench/programs.sbc
	cd $(BUILD) && ./test_jit bench/programs.sbc

$(BUILD)/test_ops: tests/test_ops.c $(RUNTIME_OBJ) $(SLJIT_OBJ) $(RUNTIME_HDR)
	$(CC) $(CFLAGS) $(SLJIT_FLAGS) -o $@ tests/test_ops.c $(RUNTIME_OBJ) $(SLJIT_OBJ) $(LDLIBS)

test-ops: $(BUILD)/test_ops $(BUILD)/kl/ops.sbc
	cd $(BUILD) && ./test_ops kl/ops.sbc

stage0: $(BUILD)/stage0/.done

$(BUILD)/tools/namespaces.shen: $(KERNEL_NAMESPACES)
	mkdir -p $(BUILD)/tools
	sed 's/shen\.x\.namespaces/stage0.namespaces/g' $< > $@

check-lowerer: $(BUILD)/stage0/.done $(BUILD)/tools/native.shen $(BUILD)/tools/namespaces.shen
	$(BOOTSTRAP) script src/lowerer/check.shen $(KERNEL_KL)/ $(BUILD)/stage0/ | tail -1 | awk '{ print } END { exit !/^0 failures/ }'

$(BUILD)/test_kl: tests/test_kl.c $(RUNTIME_OBJ) $(SLJIT_OBJ) $(RUNTIME_HDR)
	$(CC) $(CFLAGS) $(SLJIT_FLAGS) -o $@ tests/test_kl.c $(RUNTIME_OBJ) $(SLJIT_OBJ) $(LDLIBS)

test-kl: $(BUILD)/test_kl $(BUILD)/stage0/.done $(BUILD)/shen-jit.img
	cd $(BUILD) && ./test_kl stage0 ../tests/kl/eval-cases.kl

# The eval-kl cases with a collection before every allocation (slow).
test-kl-stress: $(BUILD)/test_kl $(BUILD)/stage0/.done
	cd $(BUILD) && ./test_kl stage0 ../tests/kl/eval-cases.kl --stress

# The kernel's test suite, the extension tests and the contract
# examples, run by the executable. The kernel harness asks whether to continue
# after a failure, so the answers are scripted; each run ends with its counts,
# which awk shows and checks (tee /dev/stderr would reopen a redirected log on
# Linux, truncating it).
KERNEL_DIR ?= .deps/kernel
SHEN_JIT := $(abspath $(BUILD)/shen-jit)

# A test that a bug makes allocate without end stops here, and not when the machine has no memory left.
# Some tests set less. SHEN_JIT_MAX_HEAP= (empty) is no limit, as in CI: with one, large objects take
# their words from the allocation area's room, so collections come at other times.
test-% check-lowerer fuzz-native differential-scheme: export SHEN_JIT_MAX_HEAP ?= 1G

RESULTS := grep -A1 '^passed \.\.\.' | tail -2 | awk '{ print } END { exit !/failed \.\.\. 0$$/ }'

test-kernel: all $(FFI_TEST_LIB)
	cd $(KERNEL_DIR)/tests && yes y | head -200 | \
	  SHEN_JIT_GC_STRESS=$(GC_STRESS) $(SHEN_JIT) script runme.shen | $(RESULTS)
	rm -rf $(BUILD)/kernel-tests && mkdir -p $(BUILD)/kernel-tests
	cp -R $(KERNEL_DIR)/tests $(KERNEL_DIR)/extensions $(BUILD)/kernel-tests/ && chmod -R u+w $(BUILD)/kernel-tests
	cd $(BUILD)/kernel-tests && SHEN_JIT_GC_STRESS=$(GC_STRESS) \
	  $(SHEN_JIT) script $(abspath tests/kernel-extensions.shen) < /dev/null | $(RESULTS)
	SHEN_JIT_GC_STRESS=$(GC_STRESS) $(SHEN_JIT) script contract/examples.shen | \
	  tail -1 | awk '{ print } END { exit !/ 0 failed/ }'
	SHEN_JIT_GC_STRESS=$(GC_STRESS) sh tests/cli.sh $(SHEN_JIT)

# Stage 1 with a collection before every allocation (about 2 minutes), as nothing else runs startup
# under stress. The executable made from the image it writes must give what stage 1 sets as the
# build's does, and pass the kernel's tests.
STAGE1_VALUES = (print [(shen.x.features.current) (value *language*) (value *implementation*) \
  (value *release*) (value *port*) (value *porters*) (value *os*)])
test-stage1-stress: all
	SHEN_JIT_GC_STRESS=1 $(BUILD)/runtime --stage1 $(BUILD)/stage0 $(BUILD)/stage1-stress.img
	rm -f $(BUILD)/shen-jit-stage1-stress
	cat $(BUILD)/runtime $(BUILD)/stage1-stress.img > $(BUILD)/shen-jit-stage1-stress
	chmod +x $(BUILD)/shen-jit-stage1-stress
	$(call AS_EXE,$(BUILD)/shen-jit-stage1-stress)
	$(SHEN_JIT) eval -e '$(STAGE1_VALUES)' > $(BUILD)/stage1-values
	$(BUILD)/shen-jit-stage1-stress eval -e '$(STAGE1_VALUES)' | diff $(BUILD)/stage1-values -
	cd $(KERNEL_DIR)/tests && yes y | head -200 | \
	  $(abspath $(BUILD)/shen-jit-stage1-stress) script runme.shen | $(RESULTS)

# The same as test-kernel with a collection after every 1000 words allocated, and stage 1 under
# stress (about 4 minutes).
test-kernel-stress: test-isolates-stress test-stage1-stress
	$(MAKE) test-kernel GC_STRESS=1000
	$(MAKE) test-stlib GC_STRESS=1000
	$(MAKE) test-native GC_STRESS=1000
	$(MAKE) test-ffi GC_STRESS=1000
	cd $(BUILD) && SHEN_JIT_GC_STRESS=1 ./shen-jit eval -m ffi -l ../tests/ffi_c.shen | $(FFI_RESULT)
	TEST_GC_STRESS=1 $(MAKE) test-closed

# What a change to the runtime, the JIT, the lowerer or the port must pass (about 20 s).
test-core: test test-jit test-ops test-kl check-lowerer check-generated test-kernel test-stlib test-thorn \
  test-native test-ffi test-overrides test-structs test-isolates test-modules test-type-errors test-closed test-typed

# Modules (src/port/module.shen), over the descriptors in tests/modules/.
test-modules: $(BUILD)/shen-jit
	$(BUILD)/shen-jit eval -l tests/modules.shen | $(FFI_RESULT)

# Where a type error is in its file (src/port/module.shen, lib/type-errors.shen).
test-type-errors: $(BUILD)/shen-jit
	$(BUILD)/shen-jit eval -e '(set te.dir "$(BUILD)")' -l tests/type-errors.shen | $(FFI_RESULT)

# Executables of what a program can reach alone (src/runtime/closed.c).
test-closed: $(BUILD)/shen-jit $(FFI_TEST_LIB)
	sh tests/closed.sh $(SHEN_JIT) $(abspath $(FFI_TEST_LIB))

.PHONY: test-modules test-type-errors test-closed

# Numbers by kind (lib/numbers.shen), a datatype rule concluding a difference, and typed definitions
# compiled with their types (docs/modules.md, Typed programs), also generated ones, which must agree
# with their untyped compilation (tests/lower_prop.shen, over lib/prop.shen).
test-typed: $(BUILD)/shen-jit
	sh tests/declarations.sh $(SHEN_JIT)
	$(BUILD)/shen-jit eval -l tests/typed.shen | $(FFI_RESULT)
	$(BUILD)/shen-jit eval -m prop -m numbers -m buffer -m word -m floats -m words -l tests/lower_prop.shen < /dev/null | $(FFI_RESULT)

.PHONY: test-typed

# Isolates (src/runtime/isolate.c), and the same with a collection at every allocation.
test-isolates: $(BUILD)/shen-jit
	$(BUILD)/shen-jit eval -l tests/isolates.shen | $(FFI_RESULT)
	$(BUILD)/shen-jit eval -l tests/isolate-start.shen -e '(start-test.run)' | $(FFI_RESULT)
	$(BUILD)/shen-jit eval -e '(tc +)' -l tests/isolates_typed.shen -e '(tc -)' -l tests/isolates_typed_checks.shen | $(FFI_RESULT)
	$(BUILD)/shen-jit eval -e '(tc +)' -l tests/isolate_widening.shen | $(FFI_RESULT)
	sh tests/refused.sh $(SHEN_JIT) tests/isolate_widening_refused.shen
	sh tests/refused.sh $(SHEN_JIT) tests/isolate_worker_refused.shen

test-isolates-stress: $(BUILD)/shen-jit
	SHEN_JIT_GC_STRESS=1 $(BUILD)/shen-jit eval -l tests/isolates.shen | $(FFI_RESULT)

# Every library's suite, without the collections test-lib-stress adds (about 30 s).
test-libs: test-buffer test-bytes test-layout test-hyperloglog test-json test-io test-net-udp test-net-tcp test-net-interface test-net-clients test-net-ipv6 test-net-multicast test-fs test-process test-tree-sitter test-http test-datalog test-curl test-namespaces \
  test-parallel test-shen-git test-fault-proxy test-bignum test-smt test-prop test-egraph test-regex test-codec test-markdown

.PHONY: test-isolates test-isolates-stress test-parallel

# lib/parallel.shen: a map over isolates.
test-parallel: $(BUILD)/shen-jit
	$(BUILD)/shen-jit eval -m parallel -l tests/parallel.shen | $(FFI_RESULT)

.PHONY: test-namespaces
test-namespaces: $(BUILD)/shen-jit-stlib
	sh tests/namespaces.sh $(SHEN_JIT) $(abspath $(BUILD)/shen-jit-stlib)

.PHONY: test-structs
test-structs: $(BUILD)/shen-jit-stlib
	sh tests/structs.sh $(SHEN_JIT) $(abspath $(BUILD)/shen-jit-stlib)
	sh tests/refused.sh $(SHEN_JIT) tests/structs_refused.shen

# The libraries' saved images reloaded with a collection at every allocation, which their own suites
# leave out for speed.
LIB_IMAGE_TESTS = buffer_image json_image io_image frame_image io_socket_image http_image \
  http_request_image http_stream_image http_listener
test-lib-stress: $(BUILD)/shen-jit
	for t in $(LIB_IMAGE_TESTS); do TEST_GC_STRESS=1 sh tests/$$t.sh $(SHEN_JIT) || exit 1; done
	TEST_GC_STRESS=1 CC="$(CC)" sh tests/curl.sh $(SHEN_JIT)
	TEST_GC_STRESS=1 sh tests/bignum.sh $(SHEN_JIT)
	TEST_GC_STRESS=1 CC="$(CC)" sh example-apps/source-deps/test.sh $(SHEN_JIT)
	TEST_GC_STRESS=1 CC="$(CC)" sh example-apps/shen-git/test.sh $(SHEN_JIT)

# The optional standard library: an executable of its own, with the kernel's
# precompiled stlib in its image (docs/guide.md, "The standard library").
stlib: $(BUILD)/shen-jit-stlib

$(BUILD)/shen-jit-stlib: $(BUILD)/shen-jit $(BUILD)/stlib/stlib.kl tools/stlib.shen
	$(BUILD)/shen-jit script tools/stlib.shen $(BUILD)/stlib/stlib.kl $@ > /dev/null
	$(call AS_EXE,$@)

test-stlib: $(BUILD)/shen-jit-stlib
	cd $(BUILD) && SHEN_JIT_GC_STRESS=$(GC_STRESS) ./shen-jit-stlib script ../tests/stlib.shen | \
	  tail -1 | awk '{ print } END { exit !/ 0 failed/ }'

# Optional prover for trusted THORN problems, with the test suite timeout.
.PHONY: thorn-image test-thorn-image test-thorn-properties
thorn-image: $(BUILD)/shen-jit-thorn

$(BUILD)/shen-jit-thorn: $(BUILD)/shen-jit-stlib tests/thorn-setup.shen tools/thorn-memo.shen tools/thorn-program.shen \
                         $(THORN_DIR)/datatypes.shen $(THORN_DIR)/THORN20.shen
	cd "$(THORN_DIR)" && "$(abspath $<)" eval -l "$(abspath tests/thorn-setup.shen)" \
	  -l "$(abspath tools/thorn-memo.shen)" -l "$(abspath tools/thorn-program.shen)" -e '(thorn.memo.enable)' \
	  -e '(shen-jit.save-executable "$(if $(EXE),$(shell cygpath -am "$@"),$(abspath $@)).tmp" [])' > /dev/null
	mv "$@.tmp" "$@"
	$(call AS_EXE,$@)

test-thorn-properties: thorn-image process
	python3 -B tests/bench/thorn_properties.py --kernel "$(KERNEL_DIR)"

test-thorn-image: $(BUILD)/shen-jit-thorn
	python3 -B tests/bench/thorn_compile.py --kernel "$(KERNEL_DIR)" --prover "$<$(EXE)" \
	  --baseline "$(BUILD)/shen-jit-stlib$(EXE)" --rounds 1
	python3 -B tests/bench/thorn_compile.py --kernel "$(KERNEL_DIR)" --prover "$<$(EXE)" \
	  --baseline "$(BUILD)/shen-jit-stlib$(EXE)" --audit
	python3 -B tests/bench/thorn_compile.py --kernel "$(KERNEL_DIR)" --prover "$<$(EXE)" \
	  --baseline "$(BUILD)/shen-jit-stlib$(EXE)" --audit --cache
	python3 -B tests/bench/thorn_differential.py --kernel "$(KERNEL_DIR)" --prover "$<$(EXE)" \
	  --baseline "$(BUILD)/shen-jit-stlib$(EXE)" --count 100 --jobs 2

# What a prover computes, against counts that Shen/Scheme gives too (tests/thorn.sh).
test-thorn: $(BUILD)/shen-jit-stlib
	sh tests/thorn.sh $(abspath $(BUILD)/shen-jit-stlib) $(KERNEL_DIR)

# Native code written by hand (docs/bytecode.md, "Native code written by hand"). A macro
# applies only to files read after it, so the tests load as a file of their own.
test-native: $(BUILD)/shen-jit
	SHEN_JIT_GC_STRESS=$(GC_STRESS) $(BUILD)/shen-jit eval -m native -l tests/native.shen | \
	  grep '^[0-9]* passed' | awk '{ print } END { exit !/ 0 failed/ }'

# Byte views and cursors, and grammars over them, independent of native assembly or kernel streams.
# A macro applies only to files read after it, so the grammar tests load as a file of their own.
# tests/buffer.shen reads the library's code, which it keeps only when found on SHEN_JIT_PATH.
test-buffer: $(BUILD)/shen-jit
	sh tests/refused.sh $(SHEN_JIT) tests/option_refused.shen -m option
	SHEN_JIT_PATH=lib $(BUILD)/shen-jit eval -m cursor -l tests/buffer.shen | $(FFI_RESULT)
	SHEN_JIT_PATH=lib SHEN_JIT_SEAL=1 $(BUILD)/shen-jit eval -e '(optimise +)' -m buffer -l tests/buffer_registers.shen | $(FFI_RESULT)
	$(BUILD)/shen-jit eval -m grammar -l tests/grammar.shen | $(FFI_RESULT)
	$(BUILD)/shen-jit eval -m grammar -l tests/grammar_stream.shen | $(FFI_RESULT)
	$(BUILD)/shen-jit eval -m grammar -l tests/grammar_isolates.shen | $(FFI_RESULT)
	$(BUILD)/shen-jit eval -m grammar -e '(tc +)' -l tests/grammar_typed.shen | $(FFI_RESULT)
	sh tests/grammar_typed.sh $(SHEN_JIT)
	$(BUILD)/shen-jit eval -m tools/buffer-parsers.shenmod -l tests/buffer_examples.shen | $(FFI_RESULT)
	$(BUILD)/shen-jit eval -m cursor -e '(tc +)' -l tests/buffer_typed.shen | $(FFI_RESULT)
	$(BUILD)/shen-jit eval -m memory -m handle -m cursor -l tests/buffer_memory.shen | $(FFI_RESULT)
	sh tests/buffer_image.sh $(SHEN_JIT)

# Complete UTF-8 JSON and bounded output, without FFI or kernel streams.
test-json: $(BUILD)/shen-jit
	$(BUILD)/shen-jit eval -m json -l tests/json.shen | $(FFI_RESULT)
	$(BUILD)/shen-jit eval -m json -l tests/json_stream.shen | $(FFI_RESULT)
	$(BUILD)/shen-jit eval -m json -e '(tc +)' -l tests/json_typed.shen | $(FFI_RESULT)
	$(BUILD)/shen-jit eval -m memory -m json \
	  -l tests/json_memory.shen | $(FFI_RESULT)
	sh tests/json_image.sh $(SHEN_JIT)
	sh tests/refused.sh $(SHEN_JIT) tests/json_refused.shen -m json

# Independent chunk I/O, native file descriptors, typed results and image/GC safety.
test-io: $(BUILD)/shen-jit
	$(BUILD)/shen-jit eval -m io -l tests/io.shen | $(FFI_RESULT)
	$(BUILD)/shen-jit eval -m io/file \
	  -e '(tc +)' -l tests/io_typed.shen | $(FFI_RESULT)
	$(BUILD)/shen-jit eval -m result -l tests/result.shen | $(FFI_RESULT)
	$(BUILD)/shen-jit eval -m io/file -e '(tc +)' -l tests/result_typed.shen | $(FFI_RESULT)
	sh tests/refused.sh $(SHEN_JIT) tests/result_refused.shen -m result
	sh tests/io_file.sh $(SHEN_JIT)
	sh tests/io_image.sh $(SHEN_JIT)
	$(BUILD)/shen-jit eval -m frame -l tests/frame.shen | $(FFI_RESULT)
	$(BUILD)/shen-jit eval -m io/socket -m frame -e '(tc +)' -l tests/frame_typed.shen | $(FFI_RESULT)
	$(BUILD)/shen-jit eval -m tools/frame-echo.shenmod -l tests/io_socket.shen | $(FFI_RESULT)
	sh tests/frame_image.sh $(SHEN_JIT)
	sh tests/io_socket_image.sh $(SHEN_JIT)
	$(BUILD)/shen-jit eval -m deadline -m io -l tests/deadline.shen | $(FFI_RESULT)
	$(BUILD)/shen-jit eval -m http -l tests/http_head.shen | $(FFI_RESULT)
	$(BUILD)/shen-jit eval -m clock -m io/socket -l tests/io_deadline.shen | $(FFI_RESULT)
	$(BUILD)/shen-jit eval -m clock -m io/socket -m http \
	  -e '(tc +)' -l tests/http_typed.shen | $(FFI_RESULT)
	sh tests/http_image.sh $(SHEN_JIT)

# Binary layouts: generated accessors against raw bytes, ranges, offsets, namespaces and inlining.
test-layout: $(BUILD)/shen-jit
	$(BUILD)/shen-jit eval -m tests/layout-test.shenmod | $(FFI_RESULT)

.PHONY: test-bytes
test-bytes: $(BUILD)/shen-jit
	$(BUILD)/shen-jit eval -m tests/bytes-test.shenmod | $(FFI_RESULT)

# HyperLogLog++ accuracy, transitions and steady-state allocation of hashed inserts.
.PHONY: test-hyperloglog
test-hyperloglog: $(BUILD)/shen-jit
	sh tests/steady_alloc.sh $(SHEN_JIT) tests/test-hyperloglog.shenmod HyperLogLog++ \
	  "131,072 dense hashed updates, byte, string and packed keys" check

# In-memory IPv4/UDP wire, echo and steady-state allocation regression.
test-net-udp: $(BUILD)/shen-jit
	sh tests/steady_alloc.sh $(SHEN_JIT) tests/net_udp.shenmod UDP "10,000 typed UDP cycles"

# In-memory TCP connection, loss recovery and steady-state allocation regression.
test-net-tcp: $(BUILD)/shen-jit
	sh tests/steady_alloc.sh $(SHEN_JIT) tests/net_tcp.shenmod TCP "9,000 typed TCP connections"

# Shared ingress, UDP overflow and ICMP wire checks.
.PHONY: test-net-interface
test-net-interface: $(BUILD)/shen-jit
	$(BUILD)/shen-jit eval -m tests/net_interface.shenmod -e '(do (net-interface-test.run) (net-interface-test.host) (net-interface-test.multiport) (net-interface-test.fragments) (net-interface-test.errors) (net-interface-test.error-limit) (net-interface-test.window-scale) (net-interface-test.pmtu) (net-interface-test.default-mss))' \
	  | grep -a '^FAIL \|^[0-9]* passed' | awk '{ print } / 0 failed/ { n++ } END { exit n != 9 }' # Each suite reports.

# Portable DHCP and DNS state and wire checks.
.PHONY: test-net-clients
test-net-clients: $(BUILD)/shen-jit
	$(BUILD)/shen-jit eval -m tests/net_clients.shenmod -e '(net-clients-test.run)' | $(FFI_RESULT)

# Portable dual-stack transport, IPv6 address discovery and Ethernet drop count checks.
.PHONY: test-net-ipv6
test-net-ipv6: $(BUILD)/shen-jit
	$(BUILD)/shen-jit eval -m tests/net_ipv6.shenmod -e '(do (net-ipv6-test.run) (net-ipv6-ext-test.run) (net-ethernet-test.run))' \
	  | grep -a '^FAIL \|^[0-9]* passed' | awk '{ print } / 0 failed/ { n++ } END { exit n != 3 }' # Each suite reports.

# IGMP and MLD membership state, timing, and legacy compatibility.
.PHONY: test-net-multicast
test-net-multicast: $(BUILD)/shen-jit
	$(BUILD)/shen-jit eval -m tests/net_membership.shenmod -e '(net-membership-test.run)' | $(FFI_RESULT)

# Optional Linux integration. Run test-net-tun inside a disposable network namespace.
.PHONY: tun test-net-tun test-net-tap
tun: $(BUILD)/shen-tun.so

$(BUILD)/shen-tun.so: lib/net/tun.c | $(BUILD)
	@test "$$(uname -s)" = Linux || { echo "TUN adapter requires Linux"; exit 1; }
	$(CC) $(CFLAGS) -fPIC -shared -o $@ $<

$(BUILD)/shen-test-tun.so: tests/net_tun_probe.c $(RUNTIME_HDR) | $(BUILD)
	$(CC) $(CFLAGS) -fPIC -shared -o $@ $<

test-net-tun test-net-tap: test-net-device-build
	python3 tests/net_tun.py $(abspath $(BUILD)/net-tun-test) $(@:test-net-%=%)
	python3 tests/net_host.py $(abspath $(BUILD)/net-host-test) $(@:test-net-%=%)
	python3 tests/net_dual.py $(abspath $(BUILD)/net-dual-test) $(@:test-net-%=%)
	python3 tests/net_multicast.py $(abspath $(BUILD)/net-multicast-test) $(@:test-net-%=%)

.PHONY: test-net-device-build
test-net-device-build: $(BUILD)/shen-jit $(BUILD)/shen-tun.so $(BUILD)/shen-test-tun.so
	$(SHEN_JIT) build tests/net_tun.shenmod -o $(BUILD)/net-tun-test
	$(SHEN_JIT) build tests/net_host.shenmod -o $(BUILD)/net-host-test
	$(SHEN_JIT) build tests/net_dual.shenmod -o $(BUILD)/net-dual-test
	$(SHEN_JIT) build tests/net_multicast.shenmod -o $(BUILD)/net-multicast-test

# Complete request parsing, bounded bodies, response streams and persistent connections.
test-http: $(BUILD)/shen-jit
	sh tests/typing_growth.sh $(SHEN_JIT)
	$(BUILD)/shen-jit eval -l tests/http_rule_scope.shen | $(FFI_RESULT)
	$(BUILD)/shen-jit eval -m http/response -l tests/http_stream.shen | $(FFI_RESULT)
	$(BUILD)/shen-jit eval -m http/response -l tests/http_chunked.shen | $(FFI_RESULT)
	$(BUILD)/shen-jit eval -m http/response -l tests/http_request.shen | $(FFI_RESULT)
	$(BUILD)/shen-jit eval -m http/request -l tests/http_read.shen | $(FFI_RESULT)
	$(BUILD)/shen-jit eval -m http/server \
	  -e '(tc +)' -l tests/http_request_typed.shen | $(FFI_RESULT)
	$(BUILD)/shen-jit eval -m http/request \
	  -e '(tc +)' -l tests/http_request_metadata_typed.shen | $(FFI_RESULT)
	$(BUILD)/shen-jit eval -m http/server \
	  -e '(tc +)' -l tests/http_stream_typed.shen | $(FFI_RESULT)
	sh tests/refused.sh $(SHEN_JIT) tests/http_refused.shen -m http/server
	$(BUILD)/shen-jit eval -m http/server -m memory -l tests/http_server.shen | $(FFI_RESULT)
	sh tests/http_request_image.sh $(SHEN_JIT)
	sh tests/http_stream_image.sh $(SHEN_JIT)
	sh tests/http_listener.sh $(SHEN_JIT)
	@if command -v python3 > /dev/null && ! command -v cygpath > /dev/null; then python3 tests/http_echo.py $(SHEN_JIT); \
	  else echo 'http-echo: skipped (no python3, or Windows)'; fi

fuzz-native: $(BUILD)/shen-jit
	python3 tests/native_fuzz.py

# Each primitive over generated values, however it is compiled and through C.
test-differential: $(BUILD)/shen-jit
	sh tests/differential.sh $(SHEN_JIT) $(BUILD)/differential

# The port's overrides against the kernel's own definitions, as compiled and through C (a second). The
# limit refuses a huge vector soon, and the kernel's shen.f-error asks a question.
OVERRIDES_TEST = SHEN_JIT_MAX_HEAP=256M $(1) $(BUILD)/shen-jit script tests/overrides.shen $(KERNEL_DIR) $(BUILD)/port/shen-jit.kl \
	  $(BUILD)/override-tests $(BUILD)/port/overrides.kl < /dev/null | \
	  grep -a 'FAIL\|uncaught\| checks, ' | awk '{ print } END { exit !/ 0 failed$$/ }'

test-overrides: $(BUILD)/shen-jit
	mkdir -p $(BUILD)/override-tests
	$(call OVERRIDES_TEST,)
	$(call OVERRIDES_TEST,SHEN_JIT_SLOW_PRIMS=1)

# Datalog (lib/datalog.shen): fixtures by hand, its kernels, and generated programs against its reference. A macro
# applies only to files read after it, so the tests load as a file of their own.
.PHONY: test-datalog-core test-source-deps
test-datalog: test-datalog-core test-source-deps

test-datalog-core: $(BUILD)/shen-jit
	SHEN_JIT_GC_STRESS=$(GC_STRESS) $(BUILD)/shen-jit eval -m datalog -l tests/datalog-generate.shen -l tests/datalog.shen < /dev/null | \
	  grep -a 'FAIL\|uncaught\| checks, ' | awk '{ print } END { exit !/ 0 failed$$/ }'
	$(BUILD)/shen-jit eval -m datalog -l tests/datalog-generate.shen \
	  -l tests/datalog_isolates.shen < /dev/null | grep -a 'FAIL\|uncaught\| checks, ' | awk '{ print } END { exit !/ 0 failed$$/ }'
	$(BUILD)/shen-jit eval -m datalog -l tests/datalog-generate.shen -l tests/datalog_parallel.shen < /dev/null | \
	  grep -a 'FAIL\|uncaught\| checks, ' | awk '{ print } END { exit !/ 0 failed$$/ }'
	$(BUILD)/shen-jit eval -m tools/scan-bytecode.shenmod -l tests/scan_bytecode.shen < /dev/null | \
	  grep -a 'FAIL\|uncaught\| checks, ' | awk '{ print } END { exit !/ 0 failed$$/ }'
	sh example-apps/depends/test.sh $(BUILD)/shen-jit $(KERNEL_DIR)/klambda
	sh example-apps/depends/test.sh $(BUILD)/shen-jit $(KERNEL_DIR)/klambda --closed

test-source-deps: $(BUILD)/shen-jit
	CC="$(CC)" sh example-apps/source-deps/test.sh $(SHEN_JIT)

# The workloads against Soufflé, if souffle and a C++ compiler are there: results, then time.
bench-datalog-souffle: $(BUILD)/shen-jit
	sh tests/bench/datalog-souffle.sh $(BUILD)/shen-jit

# The same programs against SWI-Prolog's tabling, an engine that shares nothing with it, if swipl is there.
test-datalog-swipl: $(BUILD)/shen-jit
	sh tests/datalog-swipl.sh $(BUILD)/shen-jit

# What differs from Shen/Scheme, to read: either may be wrong, so it checks nothing.
differential-scheme: $(BUILD)/shen-jit
	python3 tests/differential_scheme.py $(BUILD)/shen-jit $(SHEN_SCHEME) $(BUILD)/differential-scheme

# C functions called from Shen (lib/ffi.shen), against a library made for it, then from
# typed code, which needs (tc +) before the file is read, and C written for Shen, and the
# libraries over them. A suite's result is its failures and its count: -a, as a failure may
# print raw bytes, which would make grep hide the count.
FFI_RESULT := grep -a '^FAIL \|^[0-9]* passed' | awk '{ print } END { exit !/ 0 failed/ }'
# The tests that any kind of build runs, given how to run the executable.
FFI_SUITES = $(1) eval -m ffi -l ../tests/ffi.shen | $(FFI_RESULT) && \
	  $(1) eval -m ffi -l ../tests/ffi_c.shen | $(FFI_RESULT) && \
	  $(1) eval -m sqlite -l ../tests/sqlite.shen | $(FFI_RESULT) && \
	  $(1) eval -m socket -l ../tests/socket.shen | $(FFI_RESULT) && \
	  $(1) eval -m native -m memory -l ../tests/memory.shen | $(FFI_RESULT) && \
	  $(1) eval -m memory -m handle -l ../tests/handle.shen | $(FFI_RESULT) && \
	  $(1) eval -m mmap -m handle -l ../tests/mmap.shen | $(FFI_RESULT)

$(FFI_TEST_LIB): tests/ffi_lib.c include/shen.h | $(BUILD)
	$(CC) -std=c11 -O1 -g -Wall -Wextra -Wno-unused-parameter -Iinclude -shared -fPIC -pthread -o $@ $<

test-ffi: $(BUILD)/shen-jit $(FFI_TEST_LIB)
	cd $(BUILD) && SHEN_JIT_GC_STRESS=$(GC_STRESS) ./shen-jit eval -m ffi -e '(tc +)' -l ../tests/ffi_typed.shen | $(FFI_RESULT)
	cd $(BUILD) && $(call FFI_SUITES,SHEN_JIT_GC_STRESS=$(GC_STRESS) ./shen-jit)
	sh tests/refused.sh $(SHEN_JIT) tests/ffi_refused.shen -m ffi

# A real Ctrl-C to the REPL on Windows, which tests/cli.sh cannot send there.
test-ctrlc-windows: $(BUILD)/shen-jit
	python3 tests/ctrlc_windows.py $(BUILD)/shen-jit$(EXE)

# The suites on Linux arm64 and x86-64, in Docker (tests/linux.sh).
test-linux:
	sh tests/linux.sh

# The kernel's benchmarks and Shen/Scheme's realistic ones, run by shen-jit
# and Shen/Scheme and compared (best of BENCH_SAMPLES; run counts divided by
# 10^BENCH_OFFSET). Shen/Scheme's results are kept, since they do not change.
# SEAL=1 runs shen-jit with user definitions sealed (shen-jit --seal).
SHEN_SCHEME ?= .deps/shen-scheme/bin/shen-scheme
BENCH_DIR ?= .deps/shen-scheme-src
BENCH_OFFSET ?= 1
BENCH_SAMPLES ?= 3
BENCH_ARGS = eval -e '(set bench-offset $(BENCH_OFFSET))' -e '(set bench-samples $(BENCH_SAMPLES))' \
             -e '(load "$(abspath tests/bench/suite.shen)")'
BENCH_REF := $(BUILD)/bench/shen-scheme-$(BENCH_OFFSET)-$(BENCH_SAMPLES).txt

$(BENCH_REF): tests/bench/suite.shen
	mkdir -p $(BUILD)/bench
	cd $(BENCH_DIR) && $(abspath $(SHEN_SCHEME)) $(BENCH_ARGS) > $(abspath $@)

BENCH_OUT := $(BUILD)/bench/shen-jit$(if $(SEAL),-sealed).txt

bench: all $(BENCH_REF)
	cd $(BENCH_DIR) && $(SHEN_JIT) $(if $(SEAL),--seal) $(BENCH_ARGS) > $(abspath $(BENCH_OUT))
	python3 tests/bench/compare.py $(BENCH_OUT) $(BENCH_REF)

# Workloads never used for tuning (tests/bench/independent.py): the kernel's
# test suite and extension tests, installing the standard library, the
# contract examples and startup, against Shen/Scheme.
STLIB_DIR ?=
INDEPENDENT_ROUNDS ?= 7

bench-independent: all
	python3 tests/bench/independent.py --rounds $(INDEPENDENT_ROUNDS) --kernel $(KERNEL_DIR) \
	  $(if $(STLIB_DIR),--stlib $(STLIB_DIR)) --scheme $(SHEN_SCHEME) $(SHEN_JIT)

# Numeric programs in C, in Shen with boxed floats, and in Shen with float registers.
NUMERIC_RESULT := grep -a '^[a-z]* [0-9.e-]* s check'
# Datalog's workloads: a generated graph of each shape, and the call graph of the kernel's KL, closed and analysed.
bench-datalog: $(BUILD)/shen-jit
	$(BUILD)/shen-jit eval -m datalog -l tests/bench/datalog.shen -e '(db.main "$(KERNEL_DIR)/klambda")' < /dev/null | \
	  grep -a ' | \|^facts\|uncaught'
	for c in chain-a chain-b small-a small-b large-a large-b; do for a in false true; do \
	  $(BUILD)/shen-jit eval -m datalog -l tests/bench/datalog.shen -l tests/bench/datalog-orders.shen -e "(do.run $$c $$a)" < /dev/null | grep -a ' | ' | head -1; \
	done; done

bench-datalog-closed: $(BUILD)/shen-jit
	sh tests/bench/datalog-closed.sh $(SHEN_JIT)

bench-numeric: $(BUILD)/shen-jit
	$(CC) -O2 -ffp-contract=off -o $(BUILD)/numeric-c tests/bench/numeric.c -lm
	$(BUILD)/numeric-c
	$(BUILD)/shen-jit eval -m memory -l tests/bench/numeric.shen | $(NUMERIC_RESULT)
	$(BUILD)/shen-jit eval -m native -m memory -l tests/bench/numeric-raw.shen | $(NUMERIC_RESULT)
	$(BUILD)/shen-jit build tests/bench/numeric-typed.shenmod -o $(BUILD)/numeric-typed > /dev/null
	$(BUILD)/numeric-typed | $(NUMERIC_RESULT)
	$(CC) -O2 -ffp-contract=off -o $(BUILD)/trace-c tests/bench/trace.c -lm
	$(BUILD)/trace-c
	$(BUILD)/shen-jit eval -m native -m memory -m mmap -m handle -l tests/bench/trace.shen | $(NUMERIC_RESULT)
	$(BUILD)/shen-jit build tests/bench/trace-typed.shenmod -o $(BUILD)/trace-typed > /dev/null
	$(BUILD)/trace-typed | $(NUMERIC_RESULT)

measure: $(BUILD)/test_jit $(BUILD)/bench/programs.sbc
	cd $(BUILD) && ./test_jit bench/programs.sbc --measure

$(BUILD):
	mkdir -p $(BUILD)

ifeq ($(OS),Windows_NT)
$(BUILD)/test_win_heap.exe: tests/test_win_heap.c $(BUILD)/win32.o src/runtime/win32.h
	$(CC) $(CFLAGS) -o $@ tests/test_win_heap.c $(BUILD)/win32.o $(LDLIBS)

.PHONY: test-win-heap
test-win-heap: $(BUILD)/test_win_heap.exe
	./$<

test: test-win-heap
endif

test: $(BUILD)/test_runtime
	cd $(BUILD) && ./test_runtime

# The same tests under AddressSanitizer and UndefinedBehaviorSanitizer, and as
# x86-64 code (under Rosetta on Apple silicon).
SAN_FLAGS := -std=c11 -O1 -g -fsanitize=address,undefined -fno-omit-frame-pointer
TESTS := test_runtime test_jit test_ops test_kl
TEST_ARGS_test_runtime :=
TEST_ARGS_test_jit := bench/programs.sbc
TEST_ARGS_test_ops := kl/ops.sbc
TEST_ARGS_test_kl := stage0 ../tests/kl/eval-cases.kl

# Share instrumented objects across the four test drivers and the executable.
# Keep them separate from release objects, including SLJIT with assertions on.
SAN_OBJ := $(RUNTIME_OBJ:.o=-san.o) $(BUILD)/sljitLir-san.o
$(BUILD)/%-san.o: src/runtime/%.c $(RUNTIME_HDR) Makefile | $(BUILD)
	$(CC) $(SAN_FLAGS) $(SLJIT_SRC_FLAGS) -DSJ_BUILD_ID='"$(BUILD_ID)"' -c $< -o $@

$(BUILD)/image-san.o: $(RUNTIME_SRC)
$(BUILD)/objects-san.o: vendor/xxhash/xxhash.h
$(BUILD)/sljitLir-san.o: vendor/sljit/sljit_src/sljitLir.c Makefile | $(BUILD)
	$(CC) $(SAN_FLAGS) $(SLJIT_SRC_FLAGS) -c $< -o $@

test-san: $(SAN_OBJ) $(BUILD)/bench/programs.sbc $(BUILD)/kl/ops.sbc $(BUILD)/stage0/.done $(FFI_TEST_LIB) | $(BUILD)
	for t in $(TESTS); do \
	  $(CC) $(SAN_FLAGS) $(SLJIT_SRC_FLAGS) -DSJ_BUILD_ID='"$(BUILD_ID)"' -o $(BUILD)/$$t-san tests/$$t.c $(SAN_OBJ) $(LDLIBS) || exit 1; done
	cd $(BUILD) && ./test_runtime-san && ./test_jit-san $(TEST_ARGS_test_jit) && ./test_ops-san $(TEST_ARGS_test_ops) && ./test_kl-san $(TEST_ARGS_test_kl)
	$(CC) $(SAN_FLAGS) $(SLJIT_SRC_FLAGS) -DSJ_BUILD_ID='"$(BUILD_ID)"' -DSJ_VERSION='"$(VERSION)"' -o $(BUILD)/shen-jit-san src/runtime/main.c $(SAN_OBJ) $(LDLIBS)
	cd $(BUILD) && ./shen-jit-san --stage1 stage0 shen-jit-san.img && \
	  $(call FFI_SUITES,ASAN_OPTIONS=detect_leaks=0:allocator_may_return_null=1 SHEN_JIT_IMAGE=shen-jit-san.img ./shen-jit-san)
	cd $(BUILD) && ASAN_OPTIONS=detect_leaks=0:allocator_may_return_null=1 SHEN_JIT_IMAGE=shen-jit-san.img \
	  ./shen-jit-san eval -l ../tests/isolates.shen | $(FFI_RESULT)
	ASAN_OPTIONS=detect_leaks=0:allocator_may_return_null=1 SHEN_JIT_IMAGE=$(abspath $(BUILD)/shen-jit-san.img) \
	  $(BUILD)/shen-jit-san eval -l tests/typed.shen | $(FFI_RESULT)
	ASAN_OPTIONS=detect_leaks=0:allocator_may_return_null=1 SHEN_JIT_IMAGE=$(abspath $(BUILD)/shen-jit-san.img) \
	  sh tests/closed.sh $(abspath $(BUILD)/shen-jit-san$(EXE)) $(abspath $(FFI_TEST_LIB))
	ASAN_OPTIONS=detect_leaks=0:allocator_may_return_null=1 SHEN_JIT_IMAGE=$(abspath $(BUILD)/shen-jit-san.img) \
	  CC="$(CC)" CFLAGS="$(SAN_FLAGS)" sh tests/curl.sh $(BUILD)/shen-jit-san$(EXE)
	ASAN_OPTIONS=detect_leaks=0:allocator_may_return_null=1 SHEN_JIT_IMAGE=$(abspath $(BUILD)/shen-jit-san.img) \
	  CC="$(CC)" CFLAGS="$(SAN_FLAGS)" sh tests/fs.sh $(BUILD)/shen-jit-san$(EXE)
	ASAN_OPTIONS=detect_leaks=0:allocator_may_return_null=1 SHEN_JIT_IMAGE=$(abspath $(BUILD)/shen-jit-san.img) \
	  CC="$(CC)" CFLAGS="$(SAN_FLAGS)" sh tests/process.sh $(BUILD)/shen-jit-san$(EXE)
	ASAN_OPTIONS=detect_leaks=0:allocator_may_return_null=1 SHEN_JIT_IMAGE=$(abspath $(BUILD)/shen-jit-san.img) \
	  CC="$(CC)" CFLAGS="$(SAN_FLAGS)" sh tests/tree_sitter.sh $(BUILD)/shen-jit-san$(EXE)

test-x86: $(BUILD)/bench/programs.sbc $(BUILD)/kl/ops.sbc $(BUILD)/stage0/.done | $(BUILD)
	for t in $(TESTS); do \
	  $(CC) -arch x86_64 -std=c11 -O2 -w $(SLJIT_SRC_FLAGS) -DSJ_BUILD_ID='"$(BUILD_ID)"' -o $(BUILD)/$$t-x86 tests/$$t.c $(RUNTIME_SRC) vendor/sljit/sljit_src/sljitLir.c $(LDLIBS) || exit 1; done
	cd $(BUILD) && ./test_runtime-x86 && ./test_jit-x86 $(TEST_ARGS_test_jit) && ./test_ops-x86 $(TEST_ARGS_test_ops) && ./test_kl-x86 $(TEST_ARGS_test_kl)
	$(CC) -arch x86_64 -std=c11 -O2 -w $(SLJIT_SRC_FLAGS) -DSJ_BUILD_ID='"$(BUILD_ID)"' -DSJ_VERSION='"$(VERSION)"' -o $(BUILD)/shen-jit-x86 src/runtime/main.c $(RUNTIME_SRC) vendor/sljit/sljit_src/sljitLir.c $(LDLIBS)
	$(CC) -arch x86_64 -arch arm64 -std=c11 -O1 -w -Iinclude -shared -o $(FFI_TEST_LIB) tests/ffi_lib.c
	cd $(BUILD) && ./shen-jit-x86 --stage1 stage0 shen-jit-x86.img && \
	  $(call FFI_SUITES,SHEN_JIT_IMAGE=shen-jit-x86.img ./shen-jit-x86)
	SHEN_JIT_IMAGE=$(abspath $(BUILD)/shen-jit-x86.img) $(BUILD)/shen-jit-x86 eval -l tests/typed.shen | $(FFI_RESULT)

clean:
	rm -f $(BUILD)/*.o $(BUILD)/test_* $(BUILD)/load_kernel $(BUILD)/*.img $(BUILD)/runtime $(BUILD)/shen-jit

$(BUILD)/load_kernel: tests/load_kernel.c $(RUNTIME_OBJ) $(SLJIT_OBJ) $(RUNTIME_HDR)
	$(CC) $(CFLAGS) $(SLJIT_FLAGS) -o $@ tests/load_kernel.c $(RUNTIME_OBJ) $(SLJIT_OBJ) $(LDLIBS)

# Loads the lowerer's stage 0 output and checks an image round trip.
load-kernel: $(BUILD)/load_kernel $(BUILD)/shen-jit.img
	cd $(BUILD) && ./load_kernel stage0/*.sbc && cmp kernel-code.img kernel-code2.img && echo "image round trip identical"
	cd $(BUILD) && ./load_kernel --image shen-jit.img && cmp shen-jit.img image2.img && echo "kernel-scale image round trip identical"
