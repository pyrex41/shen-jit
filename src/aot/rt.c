/* Slim AOT runtime implementation for compiled Shen/JIT programs.
   Replaces jit.c, isolate.c, ffi.c, image.c, closed.c, and profile.c in AOT builds. */
#include "rt.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#if !defined(SJ_AOT_STACK_BYTES) && !defined(_WIN32) && !defined(__wasm__)
#include <sys/resource.h>
#endif

/* ---- Stack management & trampoline ---- */

/* What runs past the check: the C a raise runs, and frames of functions that do
   not check, such as primitives. */
enum { AOT_C_STACK_MARGIN = 256 * 1024 };

void aot_note_c_stack(VM *vm)
{
#if defined(__wasm__)
    size_t bytes = SJ_AOT_SHADOW_STACK_BYTES;
#elif defined(SJ_AOT_STACK_BYTES)
    size_t bytes = SJ_AOT_STACK_BYTES;
#else
    size_t bytes = C_STACK_BYTES;
#endif
#if !defined(SJ_AOT_STACK_BYTES) && !defined(_WIN32) && !defined(__wasm__)
    struct rlimit limit;
    if (getrlimit(RLIMIT_STACK, &limit) == 0 && limit.rlim_cur != RLIM_INFINITY)
        bytes = (size_t)limit.rlim_cur;
#endif
    uintptr_t here = (uintptr_t)__builtin_frame_address(0);
    vm->c_stack_limit = bytes > AOT_C_STACK_MARGIN && here > bytes ? here - bytes + AOT_C_STACK_MARGIN : 0;
#ifndef __wasm__
    /* Deep calls unwind with half the stack still free, for the runtime's own
       recursion and for calls that primitives make. */
    aot_unwind_c = here > bytes / 2 ? here - bytes / 2 : 0;
#endif
}

#ifdef __wasm__
/* A Wasm engine runs Shen calls on its own stack, which the module cannot see:
   wasmtime's is 512 KiB unless raised, V8's about 1 MB. A word of guest stack
   stands for at most AOT_ENGINE_BYTES_PER_WORD bytes of the engine's: on
   wasmtime 50 and Node 24 (2026-12-05), 23 for a narrow frame, 24 for a float
   one, 38 for a call through a function value and 45 through freeze and thaw,
   which take two engine frames for each guest one. So the guest stack is
   capped at what the engine's stack holds, keeping AOT_ENGINE_RESERVE for
   raising the error, and a call past the cap raises "stack overflow". That is
   for --c-calls. With deep calls, a chain of calls in C spans as many guest
   words, and then unwinds (aot_drive). */
enum { AOT_ENGINE_BYTES_PER_WORD = 64, AOT_ENGINE_RESERVE = 64 * 1024 };

static size_t aot_unwind_words(void)
{
    size_t engine = SJ_AOT_STACK_BYTES;
    return engine > 2 * AOT_ENGINE_RESERVE ? (engine - AOT_ENGINE_RESERVE) / AOT_ENGINE_BYTES_PER_WORD
                                           : AOT_ENGINE_RESERVE / AOT_ENGINE_BYTES_PER_WORD;
}

#ifdef SJ_AOT_DEEP_CALLS
/* With deep calls only shen-jit.apply's calls take the engine's stack: about 560
   bytes each on wasmtime 50 (2026-12-05), through the primitive, jit_call and
   aot_drive. Its 2 KB of arguments in linear memory usually meet the C stack's
   check first, at about 360 on the default 1 MB. */
enum { AOT_ENGINE_BYTES_PER_DRIVE = 1024 };

size_t aot_nested_drives_max(void)
{
    size_t engine = SJ_AOT_STACK_BYTES;
    return engine > 2 * AOT_ENGINE_RESERVE ? (engine - AOT_ENGINE_RESERVE) / AOT_ENGINE_BYTES_PER_DRIVE : 16;
}
#else
size_t aot_guest_stack_words(void)
{
    return aot_unwind_words();
}
#endif
#endif

AOT_NOINLINE bool aot_reserve_stack(VM *vm, V *fp, size_t count, size_t frame)
{
    vm->fp = fp;
    vm->top = fp + 2 + count;
    if (aot_c_stack_low(vm)) {
        sj_raise(vm, "stack overflow");
        return false;
    }
    size_t need = (size_t)(fp - vm->stack) + frame;
    if (!vm_stack_reserve(vm, need)) {
        sj_raise(vm, "stack overflow");
        return false;
    }
    return true;
}

size_t aot_call_off;
V aot_ret;
uint64_t *aot_raw;
size_t aot_raw_used, aot_raw_cap;
#ifdef __wasm__
size_t aot_unwind_off;
#else
uintptr_t aot_unwind_c;
#endif

bool aot_raw_grow(VM *vm, size_t words)
{
    size_t cap = aot_raw_cap ? aot_raw_cap : 1024;
    while (cap < aot_raw_used + words)
        cap *= 2;
    uint64_t *p = realloc(aot_raw, cap * sizeof *p);
    if (!p) {
        /* Frames that saved themselves already would never be resumed. */
        fputs("aot: out of memory saving a suspended call\n", stderr);
        abort();
    }
    aot_raw = p;
    aot_raw_cap = cap;
    (void)vm;
    return true;
}

/* A chain of frames that unwound from C saved themselves innermost first, so
   their records above mark are outermost on top: put them the other way up. */
static void aot_raw_reverse(size_t mark)
{
    size_t n = aot_raw_used - mark;
    if (n == 0 || n == (aot_raw[aot_raw_used - 1] >> 32) + 1)
        return;
    static uint64_t *tmp;
    static size_t tmp_cap;
    if (tmp_cap < n) {
        uint64_t *t = realloc(tmp, n * sizeof *t);
        if (!t) {
            fputs("aot: out of memory resuming calls\n", stderr);
            abort();
        }
        tmp = t;
        tmp_cap = n;
    }
    size_t top = aot_raw_used, out = 0;
    while (top > mark) {
        size_t len = (size_t)(aot_raw[top - 1] >> 32) + 1;
        memcpy(tmp + out, aot_raw + top - len, len * sizeof *tmp);
        out += len;
        top -= len;
    }
    memcpy(aot_raw + mark, tmp, n * sizeof *tmp);
}

/* Runs the frame at base_off, whose procedure is in its slot 1, with count
   arguments, until it returns, and gives what it returns. A callee's frame
   says in its slot 0 how far up its caller's it is. */
V aot_drive(VM *vm, size_t base_off, size_t count)
{
    size_t off = base_off;
#ifdef __wasm__
    /* Under a primitive's call, the engine's stack may hold a chain already:
       only the outermost drive makes them. */
    static unsigned drives;
    size_t outer = aot_unwind_off, words = drives++ ? 0 : aot_unwind_words();
#endif
    for (;;) {
        V *fp = vm->stack + off;
        /* A frame resumed pops its own record first: a chain it saves then
           starts where that record did. */
        size_t mark = aot_raw_used;
        if (count == AOT_RESUME)
            mark -= (size_t)(aot_raw[mark - 1] >> 32) + 1;
#ifdef __wasm__
        aot_unwind_off = words ? off + words : 0;
#endif
        V r = ((AotFn)(uintptr_t)ptr(fp[1])[PROC_ENTRY])(vm, fp, count);
        if (r == V_CALL) {
            aot_raw_reverse(mark);
            off = aot_call_off;
            count = vm->count;
        } else if (r == V_TAIL) {
            count = vm->count;
        } else if (off == base_off) {
#ifdef __wasm__
            aot_unwind_off = outer;
            drives--;
#endif
            return r;
        } else {
            off -= (size_t)fixval(vm->stack[off]);
            aot_ret = r;
            count = AOT_RESUME;
        }
    }
}

AOT_NOINLINE V aot_trampoline(VM *vm, size_t base_off)
{
    for (;;) {
        V *fp = vm->stack + base_off;
        V callee = fp[1];
        size_t n = vm->count;
        AotFn fn = (AotFn)(uintptr_t)ptr(callee)[PROC_ENTRY];
        V r = fn(vm, fp, n);
        if (r != V_TAIL)
            return r;
    }
}

V jit_call(VM *vm, V proc, size_t n, const V *args)
{
    if (!is_proc(proc))
        return sj_raise_value(vm, "~S is not a function", proc);
    size_t offset = (size_t)(vm->top - vm->stack);
    size_t fp_offset = (size_t)(vm->fp - vm->stack);
    if (aot_c_stack_low(vm) || !vm_stack_reserve(vm, offset + n + 2 + 16))
        return sj_raise(vm, "stack overflow");
    V *base = vm->stack + offset;
    base[0] = fix(0);
    base[1] = proc;
    for (size_t i = 0; i < n; i++)
        base[2 + i] = args[i];
    vm->fp = base;
    vm->count = n;
    vm->top = base + n + 2;
    size_t handlers = vm->nhandlers;
#if defined(__wasm__) && defined(SJ_AOT_DEEP_CALLS)
    static size_t drives;
    if (drives >= aot_nested_drives_max()) {
        vm->fp = vm->stack + fp_offset;
        vm->top = vm->stack + offset;
        return sj_raise(vm, "stack overflow");
    }
    drives++;
    V r = aot_drive(vm, offset, n);
    drives--;
#else
    V r = aot_drive(vm, offset, n);
#endif
    vm->nhandlers = handlers;
    vm->top = vm->stack + offset;
    vm->fp = vm->stack + fp_offset;
    return r;
}

V jit_call_nested(VM *vm, V proc, size_t n, const V *args)
{
    size_t handlers = vm->nhandlers;
    if (vm->nhandlers == vm->handlers_cap) {
        Handler *h = grow_array(vm->handlers, &vm->handlers_cap, vm->nhandlers, sizeof *h, 64);
        if (!h)
            return sj_raise(vm, "out of memory");
        vm->handlers = h;
    }
    /* Non-quiet barrier so nested raises construct full error objects. */
    vm->handlers[vm->nhandlers++] = (Handler){(size_t)(vm->fp - vm->stack) << 1, NULL};
    V r = jit_call(vm, proc, n, args);
    vm->nhandlers = handlers;
    return r;
}

size_t jit_backtrace(VM *vm, V *names, size_t max, bool *evaluated)
{
    *evaluated = false;
    size_t n = 0;
    V *fp = vm->fp;
    while (fp >= vm->stack && fp < vm->top) {
        if (vm->trace_floor != SIZE_MAX && (size_t)(fp - vm->stack) <= vm->trace_floor)
            break;
        V proc = fp[1];
        if (!is_proc(proc))
            break;
        V name;
        if (hdr_type(ptr(proc)[0]) == T_CLOSURE)
            name = ptr(ptr(proc)[CLO_CODE])[CODE_NAME];
        else
            break;
        if (n < max)
            names[n] = name;
        n++;
        if (!is_fix(fp[0]))
            break;
        size_t window = (size_t)fixval(fp[0]);
        if (window == 0 || window > (size_t)(fp - vm->stack))
            break;
        fp -= window;
    }
    return n;
}

void jit_catch_interrupts(VM *vm) { (void)vm; }

/* ---- Error & slow-path helpers ---- */

V sj_raise_arity(VM *vm, V symbol, size_t arity, size_t given)
{
    V name = ptr(symbol)[SYM_NAME];
    char text[160];
    snprintf(text, sizeof text, "%.*s: expected %zu argument%s, got %zu",
             (int)(string_length(name) > 64 ? 64 : string_length(name)), string_bytes(name),
             arity, arity == 1 ? "" : "s", given);
    return sj_raise_text(vm, text);
}

AOT_NOINLINE V aot_arity_error(VM *vm, V *fp, size_t count)
{
    vm->fp = fp;
    vm->top = fp + 2 + count;
    vm->count = count;
    V f = fp[1];
    if (!is_proc(f) || hdr_type(ptr(f)[0]) != T_CLOSURE || !is_symbol(ptr(ptr(f)[CLO_CODE])[CODE_NAME]))
        return sj_raise(vm, "wrong number of arguments");
    uint64_t *code = ptr(ptr(f)[CLO_CODE]);
    return sj_raise_arity(vm, code[CODE_NAME], code[CODE_ARITY] & UINT32_MAX, count);
}

AOT_NOINLINE V aot_not_bool(VM *vm, V *fp, size_t frame, V v)
{
    vm->fp = fp;
    vm->top = fp + frame;
    return sj_raise_value(vm, "~S is not a boolean", v);
}

AOT_NOINLINE V aot_undef_cell(VM *vm, V *fp, size_t frame, size_t cell)
{
    vm->fp = fp;
    vm->top = fp + frame;
    return sj_raise_value(vm, "undefined function ~S", cell_symbol(vm, cell));
}

AOT_NOINLINE V aot_not_proc(VM *vm, V *fp, size_t frame, V v)
{
    vm->fp = fp;
    vm->top = fp + frame;
    return sj_raise_value(vm, "~S is not a function", v);
}

AOT_NOINLINE V aot_resolve_sealed(VM *vm, V *fp, size_t frame, size_t slot)
{
    vm->fp = fp;
    vm->top = fp + frame;
    V *s = ra_at(&vm->program->consts, slot);
    V target = is_symbol(*s) ? *cell_function(vm, symbol_cell(*s)) : *s;
    if (!is_proc(target))
        return sj_raise_value(vm, "undefined function ~S", *s);
    return *s = target;
}

AOT_NOINLINE V aot_push_handler_slow(VM *vm, V *fp, size_t frame, size_t quiet)
{
    vm->fp = fp;
    vm->top = fp + frame;
    if (vm->nhandlers == vm->handlers_cap) {
        Handler *h = grow_array(vm->handlers, &vm->handlers_cap, vm->nhandlers, sizeof *h, 64);
        if (!h)
            return sj_raise(vm, "out of memory");
        vm->handlers = h;
    }
    vm->handlers[vm->nhandlers++] = (Handler){((size_t)(fp - vm->stack) << 1) | quiet, NULL};
    return V_NIL;
}

AOT_NOINLINE V aot_prim0(VM *vm, V *fp, size_t frame, unsigned prim)
{
    vm->fp = fp;
    vm->top = fp + frame;
    return sj_primitive(vm, prim);
}

AOT_NOINLINE V aot_prim1(VM *vm, V *fp, size_t frame, unsigned prim, V a)
{
    vm->fp = fp;
    vm->top = fp + frame;
    vm->args[0] = a;
    return sj_primitive(vm, prim);
}

AOT_NOINLINE V aot_prim2(VM *vm, V *fp, size_t frame, unsigned prim, V a, V b)
{
    vm->fp = fp;
    vm->top = fp + frame;
    vm->args[0] = a;
    vm->args[1] = b;
    return sj_primitive(vm, prim);
}

AOT_NOINLINE V aot_prim3(VM *vm, V *fp, size_t frame, unsigned prim, V a, V b, V c)
{
    vm->fp = fp;
    vm->top = fp + frame;
    vm->args[0] = a;
    vm->args[1] = b;
    vm->args[2] = c;
    return sj_primitive(vm, prim);
}

AOT_NOINLINE V aot_prim4(VM *vm, V *fp, size_t frame, unsigned prim, V a, V b, V c, V d)
{
    vm->fp = fp;
    vm->top = fp + frame;
    vm->args[0] = a;
    vm->args[1] = b;
    vm->args[2] = c;
    vm->args[3] = d;
    return sj_primitive(vm, prim);
}

AOT_NOINLINE V aot_prim5(VM *vm, V *fp, size_t frame, unsigned prim, V a, V b, V c, V d, V e)
{
    vm->fp = fp;
    vm->top = fp + frame;
    vm->args[0] = a;
    vm->args[1] = b;
    vm->args[2] = c;
    vm->args[3] = d;
    vm->args[4] = e;
    return sj_primitive(vm, prim);
}

AOT_NOINLINE V aot_cons_slow(VM *vm, V *fp, size_t frame, V a, V b)
{
    vm->fp = fp;
    vm->top = fp + frame;
    vm->args[0] = a;
    vm->args[1] = b;
    V r = make_pair(vm, vm->args[0], vm->args[1]);
    return made(vm, r);
}

AOT_NOINLINE V aot_absvector3_slow(VM *vm, V *fp, size_t frame, V a, V b, V c)
{
    vm->fp = fp;
    vm->top = fp + frame;
    vm->args[0] = a;
    vm->args[1] = b;
    vm->args[2] = c;
    return sj_primitive(vm, P_ABSVECTOR3);
}

AOT_NOINLINE V aot_float_box_slow(VM *vm, V *fp, size_t frame, double d)
{
    vm->fp = fp;
    vm->top = fp + frame;
    V r = make_float(vm, d);
    return made(vm, r);
}

AOT_NOINLINE V aot_closure_alloc(VM *vm, V *fp, size_t frame, V code, size_t ncaps, const uint32_t *slots)
{
    size_t fp_off = (size_t)(fp - vm->stack);
    vm->fp = fp;
    vm->top = fp + frame;
    vm->args[0] = code;
    size_t words = CLO_CAPS + ncaps;
    uint64_t *p = vm_alloc(vm, words);
    if (!p)
        return sj_raise(vm, "out of memory");
    /* Re-read frame & code after possible GC (stack cannot move on vm_alloc,
       but objects in fp[] and vm->args[0] may have moved). */
    fp = vm->stack + fp_off;
    code = vm->args[0];
    p[0] = HEADER(T_CLOSURE, ncaps);
    p[PROC_ENTRY] = ptr(code)[CODE_NATIVE];
    p[CLO_CODE] = code;
    for (size_t i = 0; i < ncaps; i++)
        p[CLO_CAPS + i] = fp[slots[i]];
    return tagged(p, TAG_PROC);
}

AOT_NOINLINE V aot_value_undef(VM *vm, V *fp, size_t frame, V sym)
{
    vm->fp = fp;
    vm->top = fp + frame;
    return sj_raise_value(vm, "~S has no value", sym);
}

AOT_NOINLINE V aot_set_slow(VM *vm, V *fp, size_t frame, V sym, V val)
{
    vm->fp = fp;
    vm->top = fp + frame;
    vm->args[0] = sym;
    vm->args[1] = val;
    return sj_primitive(vm, P_SET);
}

AOT_NOINLINE V aot_function_undef(VM *vm, V *fp, size_t frame, V sym)
{
    vm->fp = fp;
    vm->top = fp + frame;
    return sj_raise_value(vm, "undefined function ~S", sym);
}

AOT_NOINLINE V aot_not_number(VM *vm, V *fp, size_t frame, V v)
{
    vm->fp = fp;
    vm->top = fp + frame;
    return sj_raise_value(vm, "~S is not a number", v);
}

AOT_NOINLINE V aot_not_integer(VM *vm, V *fp, size_t frame, V v)
{
    vm->fp = fp;
    vm->top = fp + frame;
    return sj_raise_value(vm, "~S is not an integer", v);
}

AOT_NOINLINE V aot_overflow(VM *vm, V *fp, size_t frame)
{
    vm->fp = fp;
    vm->top = fp + frame;
    return sj_raise(vm, "integer overflow");
}

AOT_NOINLINE V aot_divide_zero(VM *vm, V *fp, size_t frame)
{
    vm->fp = fp;
    vm->top = fp + frame;
    return sj_raise(vm, "division by zero");
}

AOT_NOINLINE V aot_too_big(VM *vm, V *fp, size_t frame, int64_t w)
{
    vm->fp = fp;
    vm->top = fp + frame;
    char text[80];
    snprintf(text, sizeof text, "the word %lld does not fit in an integer", (long long)w);
    return sj_raise_text(vm, text);
}

AOT_NOINLINE V aot_not_fit(VM *vm, V *fp, size_t frame, int64_t w)
{
    vm->fp = fp;
    vm->top = fp + frame;
    return sj_raise_value(vm, "bytes: ~S does not fit", fix(w));
}

AOT_NOINLINE V aot_bswap_fit(VM *vm, V *fp, size_t frame, int64_t w)
{
    vm->fp = fp;
    vm->top = fp + frame;
    return sj_raise_value(vm, "shen-jit.bswap32: ~S does not fit in 32 bits", fix(w));
}

AOT_NOINLINE V aot_bad_shift(VM *vm, V *fp, size_t frame, int64_t w)
{
    vm->fp = fp;
    vm->top = fp + frame;
    return sj_raise_value(vm, "bit operation: ~S is not a valid shift", fix(w));
}

AOT_NOINLINE V aot_mem_err(VM *vm, V *fp, size_t frame, V mem, int64_t idx, int how)
{
    vm->fp = fp;
    vm->top = fp + frame;
    char *base, text[80];
    size_t length;
    unsigned shift = (unsigned)(how >> 1);
    if (!memory_of(mem, &base, &length))
        return sj_raise_value(vm, "bytes: ~S is not a byte buffer", mem);
    if ((how & 1) && is_read_only(mem))
        return sj_raise_value(vm, "bytes: ~S is read only", mem);
    if (shift && (idx > (INT64_MAX >> shift) || idx < (INT64_MIN >> shift)))
        snprintf(text, sizeof text, "bytes: element %lld is not a valid index", (long long)idx);
    else
        snprintf(text, sizeof text, "bytes: %lld is not a valid index", (long long)(idx * ((int64_t)1 << shift)));
    return sj_raise_text(vm, text);
}

AOT_NOINLINE V aot_float_call_err(VM *vm, V *fp, size_t frame, V cell_val)
{
    vm->fp = fp;
    vm->top = fp + frame;
    return sj_raise_value(vm, "~S is no longer a C function of doubles", cell_val);
}

/* ---- Program-space builders for aot_init ---- */

V aot_prog_symbol(VM *vm, const char *s, size_t len)
{
    V sym = intern(vm, s, len);
    if (sym == V_CLEARED || !program_publish(vm, sym))
        return V_CLEARED;
    return sym;
}

V aot_prog_string(VM *vm, const char *s, size_t len)
{
    size_t words = byte_object_words(len);
    uint64_t *p = program_alloc(vm, words);
    if (!p)
        return V_CLEARED;
    p[0] = HEADER(T_STRING, len);
    p[words - 1] = 0;
    if (len)
        memcpy(p + 1, s, len);
    return tagged(p, TAG_OBJECT);
}

V aot_prog_bytes(VM *vm, const void *b, size_t len)
{
    size_t words = byte_object_words(len);
    uint64_t *p = program_alloc(vm, words);
    if (!p)
        return V_CLEARED;
    p[0] = HEADER(T_BYTES, len);
    p[words - 1] = 0;
    if (len)
        memcpy(p + 1, b, len);
    return tagged(p, TAG_OBJECT);
}

V aot_prog_float(VM *vm, double d)
{
    uint64_t *p = program_alloc(vm, FLOAT_WORDS);
    if (!p)
        return V_CLEARED;
    p[0] = HEADER(T_FLOAT, 0);
    memcpy(p + FLOAT_VALUE, &d, sizeof d);
    return tagged(p, TAG_OBJECT);
}

V aot_prog_pair(VM *vm, V h, V t)
{
    uint64_t *p = program_alloc(vm, 2);
    if (!p)
        return V_CLEARED;
    p[0] = h;
    p[1] = t;
    return tagged(p, TAG_PAIR);
}

V aot_prog_vector(VM *vm, size_t n)
{
    size_t words = at_least_two(1 + n);
    uint64_t *p = program_alloc(vm, words);
    if (!p)
        return V_CLEARED;
    p[0] = HEADER(T_VECTOR, n);
    for (size_t i = 0; i < n; i++)
        p[1 + i] = V_NIL;
    if (n == 0)
        p[1] = 0;
    return tagged(p, TAG_OBJECT);
}

V aot_prog_code(VM *vm, AotFn fn, V name, uint64_t arity_word, size_t frame)
{
    uint64_t *p = program_alloc(vm, CODE_WORDS);
    if (!p)
        return V_CLEARED;
    p[0] = HEADER(T_CODE, 0);
    p[CODE_NATIVE] = (uint64_t)(uintptr_t)fn;
    p[CODE_ARITY] = arity_word;
    p[CODE_FRAME] = frame;
    p[CODE_CBASE] = 0;
    p[CODE_NCONST] = 0;
    p[CODE_NCODE] = 0;
    p[CODE_NAME] = name;
    p[CODE_BYTECODE] = V_NIL;
    p[CODE_INLINE] = V_NIL;
    if (frame > vm->program->max_frame)
        vm->program->max_frame = frame;
    return tagged(p, TAG_OBJECT);
}

V aot_prog_closure0(VM *vm, AotFn fn, V code)
{
    uint64_t *p = program_alloc(vm, CLO_CAPS);
    if (!p)
        return V_CLEARED;
    p[0] = HEADER(T_CLOSURE, 0);
    p[PROC_ENTRY] = (uint64_t)(uintptr_t)fn;
    p[CLO_CODE] = code;
    return tagged(p, TAG_PROC);
}

size_t aot_prog_global(VM *vm, V sym)
{
    V *slot = global_slot_new(vm, sym);
    if (!slot)
        return 0;
    return symbol_global(sym);
}

void aot_define(VM *vm, V sym, V closure, bool sealed)
{
    program_define(vm, symbol_cell(sym), closure);
    if (sealed)
        symbol_seal(sym);
}

/* ---- Lightweight stubs for excluded subsystems in AOT binaries ---- */
/* Note: aot-emit links loader.c (which defines sj_install), so guard sj_install. */
#ifndef SJ_AOT_HAS_LOADER
V sj_install(VM *vm, V form)
{
    (void)form;
    return sj_raise(vm, "shen-jit.install: not supported in AOT binary");
}
#endif

V sj_isolate(VM *vm) { return sj_raise(vm, "shen-jit.isolate: not supported in AOT binary"); }
bool sj_isolate_killed(VM *vm) { (void)vm; return false; }
bool isolates_commit_globals(Program *program, size_t n) { (void)program; (void)n; return true; }
bool isolates_free(Program *program) { (void)program; return true; }
bool isolates_running(Program *program) { (void)program; return false; }
VM *program_exiting(void) { return NULL; }
void program_exit(VM *vm, int status) { (void)vm; exit(status); }
void program_compile_lock(VM *vm) { (void)vm; }
void program_compile_unlock(VM *vm) { (void)vm; }
void vm_note_main_stack(VM *vm) { (void)vm; }
void vm_note_thread_stack(VM *vm) { (void)vm; }
void at_program_exit(void (*report)(void)) { (void)report; }

const struct shen_api *ffi_api(void) { return NULL; }
void ffi_drain_roots(VM *vm) { (void)vm; }
V ffi_primitive(VM *vm, unsigned prim)
{
    (void)prim;
    return sj_raise(vm, "FFI is not enabled in AOT binary");
}
bool ffi_floats(V f, unsigned n) { (void)f; (void)n; return false; }
V ffi_address(VM *vm, V f) { (void)vm; (void)f; return V_CLEARED; }
