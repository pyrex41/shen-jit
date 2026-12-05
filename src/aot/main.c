/* Standalone entry point for Shen/JIT AOT executables. */
#include "rt.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static size_t parse_size(const char *s)
{
    if (!s || !*s)
        return 0;
    char *end;
    unsigned long long n = strtoull(s, &end, 10);
    if (end == s)
        return 0;
    if (*end == 'k' || *end == 'K')
        n <<= 10;
    else if (*end == 'm' || *end == 'M')
        n <<= 20;
    else if (*end == 'g' || *end == 'G')
        n <<= 30;
    return (size_t)n;
}

static bool set_argv(VM *vm, int argc, char **argv)
{
    V list = V_NIL;
    vm_root(vm, &list);
    for (int i = argc - 1; i >= 0; i--) {
        V s = make_string(vm, argv[i], strlen(argv[i]));
        if (s == V_CLEARED) {
            vm_unroot(vm, 1);
            return false;
        }
        V pair = make_pair(vm, s, list);
        if (pair == V_CLEARED) {
            vm_unroot(vm, 1);
            return false;
        }
        list = pair;
    }
    V sym = intern_cstr(vm, "*argv*");
    vm_unroot(vm, 1);
    if (sym == V_CLEARED)
        return false;
    V *slot = global_slot_new(vm, sym);
    if (!slot)
        return false;
    *slot = list;
    return true;
}

int main(int argc, char **argv)
{
    VM *vm = vm_create(65536, 16384);
    if (!vm) {
        fprintf(stderr, "shen-jit-aot: cannot initialize runtime\n");
        return 1;
    }
    size_t max_bytes = parse_size(getenv("SHEN_JIT_MAX_HEAP"));
    if (max_bytes)
        vm->max_words = max_bytes / sizeof(uint64_t);
    const char *stress = getenv("SHEN_JIT_GC_STRESS");
    if (stress && *stress)
        vm->stress = (size_t)strtoull(stress, NULL, 10);

    if (!aot_init(vm) || !sj_init_host(vm) || !set_argv(vm, argc, argv)) {
        fprintf(stderr, "shen-jit-aot: initialization failed\n");
        vm_destroy(vm);
        return 1;
    }
    if (vm->stress)
        vm_collect(vm, 0);

    V entry = aot_entry(vm);
    int status = 0;
    if (is_proc(entry)) {
        V r = jit_call(vm, entry, 0, NULL);
        if (r == V_CLEARED) {
            sj_report(vm, "error");
            status = 1;
        }
    }
    fflush(stdout);
    vm_destroy(vm);
    return status;
}
