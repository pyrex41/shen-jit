/* The stage 0 files, in the order they load: the kernel, then the port and the lowerer, sealed with
   it, then the extensions, which stay open. The executable loads them (main.c), and so does
   tests/test_kl.c. */
#ifndef SJ_STAGE0_H
#define SJ_STAGE0_H

static const char *const stage0_files[] = {
    "toplevel", "core", "sys", "dict", "sequent", "yacc", "reader", "prolog", "track", "load",
    "writer", "macros", "declarations", "types", "t-star", "init", "shen-jit", "lower",
    "extension-features", "extension-launcher", "extension-programmable-pattern-matching",
    "extension-namespaces", "extension-expand-dynamic", "extension-type-annotations"};
enum { STAGE0_FILES = sizeof stage0_files / sizeof stage0_files[0], SEALED_FILES = 18 };

#endif
