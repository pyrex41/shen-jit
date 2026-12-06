/* Standalone entry point for Shen/JIT AOT executables. */
#include "rt.h"

#include <limits.h>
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
#if SIZE_MAX < ULLONG_MAX
    if (n > SIZE_MAX)
        return SIZE_MAX;
#endif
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

static int run(int argc, char **argv)
{
    size_t semi = parse_size(getenv("SHEN_JIT_SEMISPACE")) / sizeof(uint64_t);
#if defined(__wasm__) && !defined(SJ_AOT_DEEP_CALLS)
    /* Frames past the cap must reach the growth check, which refuses them: the
       stack starts at the cap halved until it is at most 16384 words, and may
       double back up to that, which is at most the cap. */
    size_t stack_words = aot_guest_stack_words(), doublings = 0;
    while (stack_words > 16384) {
        stack_words /= 2;
        doublings++;
    }
    VM *vm = vm_create(semi ? semi : 65536, stack_words);
    if (vm)
        vm->stack_max_words = stack_words << doublings;
#else
    VM *vm = vm_create(semi ? semi : 65536, 16384);
#endif
    if (!vm) {
        fprintf(stderr, "shen-jit-aot: cannot initialize runtime\n");
        return 1;
    }
    aot_note_c_stack(vm);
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

/* With SJ_AOT_STACK_BYTES, the program runs on a thread with that much stack, so
   that it may nest calls deeper than the main thread's stack allows. Wasm links
   its one stack with that size instead (aot-build.sh). */
#if defined(SJ_AOT_STACK_BYTES) && !defined(__wasm__) && !defined(_WIN32)
#include <pthread.h>

typedef struct {
    int argc;
    char **argv;
    int status;
} Run;

static void *run_thread(void *p)
{
    Run *r = p;
    r->status = run(r->argc, r->argv);
    return NULL;
}

int main(int argc, char **argv)
{
    Run r = {argc, argv, 1};
    pthread_attr_t attr;
    pthread_t thread;
    if (pthread_attr_init(&attr) != 0 || pthread_attr_setstacksize(&attr, SJ_AOT_STACK_BYTES) != 0 ||
        pthread_create(&thread, &attr, run_thread, &r) != 0) {
        fprintf(stderr, "shen-jit-aot: cannot start a thread with a stack of %zu bytes\n",
                (size_t)SJ_AOT_STACK_BYTES);
        return 1;
    }
    pthread_join(thread, NULL);
    return r.status;
}
#else
int main(int argc, char **argv) { return run(argc, argv); }
#endif
