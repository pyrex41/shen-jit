/* Slim AOT runtime header for compiled Shen/JIT programs: C11 with GCC's and
   Clang's builtins, and no SLJIT, for native targets and wasm32-wasip1. */
#ifndef SJ_AOT_RT_H
#define SJ_AOT_RT_H

#include "../runtime/jit.h"
#include "../runtime/ops.h"
#include "../runtime/vm.h"

#include <limits.h>
#include <math.h>

/* Internal sentinel returned by a function that performed a non-self tail call;
   the caller's trampoline dispatches the callee in fp[1] with vm->count args.
   Never visible to Shen code. */
#define V_TAIL SPECIAL(6)

/* Code built with aot-emit --deep-calls calls a Shen function in C, as other
   code does, while the C stack has room (AOT_CAN_NEST), and past that makes no
   C call: it leaves the callee's frame ready, at aot_call_off words up the
   stack with vm->count arguments, saves what it holds in C on aot_raw with the
   point to resume at, and returns V_CALL. A caller that a callee answers with
   V_CALL saves itself the same way and returns V_CALL in turn, so the C stack
   unwinds to aot_drive, which runs the callee, and then each caller again in
   turn with count AOT_RESUME and its callee's result in aot_ret, the result
   being V_CLEARED for an error. So calls nest on the guest stack as deep as
   the JIT's, and the C stack, or a Wasm engine's, holds a bounded part. */
#define V_CALL SPECIAL(7)

/* A Shen call in tail position is a C tail call where the compiler can be made
   to make one, natively with Clang or GCC 15, and on Wasm with the tail call
   proposal (-mtail-call). Elsewhere it returns V_TAIL, and the caller's
   aot_trampoline makes the call. */
#ifndef __has_attribute
#define __has_attribute(x) 0
#endif
#if defined(__wasm__)
#if defined(__wasm_tail_call__)
#define AOT_HAS_MUSTTAIL 1
#endif
#elif __has_attribute(musttail)
#define AOT_HAS_MUSTTAIL 1
#endif
#ifndef AOT_HAS_MUSTTAIL
#define AOT_HAS_MUSTTAIL 0
#endif
#if AOT_HAS_MUSTTAIL
#define AOT_TAIL_CALL(fn, n) __attribute__((musttail)) return (fn)(vm, fp, (n))
#define AOT_TAILED(r) 0
#else
#define AOT_TAIL_CALL(fn, n) do { vm->count = (n); return V_TAIL; } while (0)
#define AOT_TAILED(r) AOT_UNLIKELY((r) == V_TAIL)
#endif
#define AOT_RESUME SIZE_MAX

#ifndef __has_feature
#define __has_feature(x) 0
#endif
/* Not under ASan, whose stack for locals that escape loses registers across
   these calls (clang 21). */
#if !defined(__wasm__) && defined(__clang__) && __has_attribute(preserve_none) && !__has_feature(address_sanitizer)
#define AOT_CC __attribute__((preserve_none))
#else
#define AOT_CC
#endif
typedef AOT_CC V (*AotFn)(VM *vm, V *fp, size_t count);

extern size_t aot_call_off;
extern V aot_ret;
/* What suspended functions hold in C, raw: their float, word and vector
   registers and their handlers' catch points, under a word that says how many
   words that is, in its high half, and where to resume, in its low half. The
   innermost suspended frame's are on top. */
extern uint64_t *aot_raw;
extern size_t aot_raw_used, aot_raw_cap;
bool aot_raw_grow(VM *vm, size_t words);
V aot_drive(VM *vm, size_t base_off, size_t count);
#ifdef __wasm__
/* Calls nest in C while their frames are below this offset in the guest stack:
   aot_drive sets it as it starts a chain of them, at what the engine's stack
   holds. The module cannot see that stack, so it counts guest words. */
extern size_t aot_unwind_off;
#define AOT_CAN_NEST(callee_off) ((callee_off) < aot_unwind_off)
#else
/* Calls nest in C while the C stack is above this address. */
extern uintptr_t aot_unwind_c;
#define AOT_CAN_NEST(callee_off) ((uintptr_t)__builtin_frame_address(0) > aot_unwind_c)
#endif


#if defined(__GNUC__) || defined(__clang__)
#define AOT_LIKELY(x) __builtin_expect(!!(x), 1)
#define AOT_UNLIKELY(x) __builtin_expect(!!(x), 0)
#define AOT_NOINLINE __attribute__((noinline))
#else
#define AOT_LIKELY(x) (x)
#define AOT_UNLIKELY(x) (x)
#define AOT_NOINLINE
#endif

static inline uint64_t *aot_raw_push(VM *vm, size_t words)
{
    if (AOT_UNLIKELY(aot_raw_used + words > aot_raw_cap))
        aot_raw_grow(vm, words); /* or aborts */
    uint64_t *p = aot_raw + aot_raw_used;
    aot_raw_used += words;
    return p;
}

/* Shen calls are C calls here, so the C stack bounds how deep they nest, where
   the JIT's guest stack grows. Below vm->c_stack_limit a call raises "stack
   overflow", as a call past the guest stack's limit does, instead of overrunning
   the C stack. 0: no limit. Compiled with SJ_AOT_NO_STACK_CHECK there is no
   check, and recursion too deep for the C stack crashes the process. */
static inline bool aot_c_stack_low(VM *vm)
{
#ifdef SJ_AOT_NO_STACK_CHECK
    (void)vm;
    return false;
#else
    return (uintptr_t)__builtin_frame_address(0) < vm->c_stack_limit;
#endif
}

/* The C stack in linear memory, on Wasm, where a function's arrays live. */
#ifdef __wasm__
#define AOT_SHADOW_LOW(vm) aot_c_stack_low(vm)
#else
#define AOT_SHADOW_LOW(vm) false
#endif

/* Sets vm->c_stack_limit for the C stack that the caller runs on: call it near
   that stack's base, as main does. Its size is SJ_AOT_STACK_BYTES where that is
   defined, as main.c makes it, else what the system says. */
void aot_note_c_stack(VM *vm);

#ifdef __wasm__
/* The Wasm engine's stack that the module is built for, SJ_AOT_STACK_BYTES, and
   the C stack in its linear memory, SJ_AOT_SHADOW_STACK_BYTES (aot-build.sh). */
#ifndef SJ_AOT_STACK_BYTES
#define SJ_AOT_STACK_BYTES (512 * 1024)
#endif
#ifndef SJ_AOT_SHADOW_STACK_BYTES
#define SJ_AOT_SHADOW_STACK_BYTES (1024 * 1024)
#endif
#ifdef SJ_AOT_DEEP_CALLS
/* With deep calls, Shen calls take none of the engine's stack, but a primitive
   that calls a function, shen-jit.apply, starts aot_drive again under it: this
   many such calls may be under way at once before one raises "stack overflow". */
size_t aot_nested_drives_max(void);
#else
/* The most guest stack words that the engine's stack holds the frames of. */
size_t aot_guest_stack_words(void);
#endif
#endif

/* Provided by the generated program C file. */
bool aot_init(VM *vm);
V aot_entry(VM *vm);

/* Out-of-line slow paths (keep guest C stack frames tiny). */
AOT_NOINLINE bool aot_reserve_stack(VM *vm, V *fp, size_t count, size_t frame);
AOT_NOINLINE V aot_trampoline(VM *vm, size_t base_off);
AOT_NOINLINE V aot_arity_error(VM *vm, V *fp, size_t count);
AOT_NOINLINE V aot_not_bool(VM *vm, V *fp, size_t frame, V v);
AOT_NOINLINE V aot_undef_cell(VM *vm, V *fp, size_t frame, size_t cell);
AOT_NOINLINE V aot_not_proc(VM *vm, V *fp, size_t frame, V v);
AOT_NOINLINE V aot_push_handler_slow(VM *vm, V *fp, size_t frame, size_t quiet);
AOT_NOINLINE V aot_prim0(VM *vm, V *fp, size_t frame, unsigned prim);
AOT_NOINLINE V aot_prim1(VM *vm, V *fp, size_t frame, unsigned prim, V a);
AOT_NOINLINE V aot_prim2(VM *vm, V *fp, size_t frame, unsigned prim, V a, V b);
AOT_NOINLINE V aot_prim3(VM *vm, V *fp, size_t frame, unsigned prim, V a, V b, V c);
AOT_NOINLINE V aot_prim4(VM *vm, V *fp, size_t frame, unsigned prim, V a, V b, V c, V d);
AOT_NOINLINE V aot_prim5(VM *vm, V *fp, size_t frame, unsigned prim, V a, V b, V c, V d, V e);
AOT_NOINLINE V aot_cons_slow(VM *vm, V *fp, size_t frame, V a, V b);
AOT_NOINLINE V aot_absvector3_slow(VM *vm, V *fp, size_t frame, V a, V b, V c);
AOT_NOINLINE V aot_float_box_slow(VM *vm, V *fp, size_t frame, double d);
AOT_NOINLINE V aot_closure_alloc(VM *vm, V *fp, size_t frame, V code, size_t ncaps, const uint32_t *slots);
AOT_NOINLINE V aot_value_undef(VM *vm, V *fp, size_t frame, V sym);
AOT_NOINLINE V aot_set_slow(VM *vm, V *fp, size_t frame, V sym, V val);
AOT_NOINLINE V aot_function_undef(VM *vm, V *fp, size_t frame, V sym);
AOT_NOINLINE V aot_not_number(VM *vm, V *fp, size_t frame, V v);
AOT_NOINLINE V aot_not_integer(VM *vm, V *fp, size_t frame, V v);
AOT_NOINLINE V aot_overflow(VM *vm, V *fp, size_t frame);
AOT_NOINLINE V aot_divide_zero(VM *vm, V *fp, size_t frame);
AOT_NOINLINE V aot_too_big(VM *vm, V *fp, size_t frame, int64_t w);
AOT_NOINLINE V aot_not_fit(VM *vm, V *fp, size_t frame, int64_t w);
AOT_NOINLINE V aot_bswap_fit(VM *vm, V *fp, size_t frame, int64_t w);
AOT_NOINLINE V aot_bad_shift(VM *vm, V *fp, size_t frame, int64_t w);
AOT_NOINLINE V aot_mem_err(VM *vm, V *fp, size_t frame, V mem, int64_t idx, int how);
AOT_NOINLINE V aot_float_call_err(VM *vm, V *fp, size_t frame, V cell_val);

/* Program-space constant & definition builders for aot_init. */
V aot_prog_symbol(VM *vm, const char *s, size_t len);
V aot_prog_string(VM *vm, const char *s, size_t len);
V aot_prog_bytes(VM *vm, const void *b, size_t len);
V aot_prog_float(VM *vm, double d);
V aot_prog_pair(VM *vm, V h, V t);
V aot_prog_vector(VM *vm, size_t n);
V aot_prog_code(VM *vm, AotFn fn, V name, uint64_t arity_word, size_t frame);
V aot_prog_closure0(VM *vm, AotFn fn, V code);
size_t aot_prog_global(VM *vm, V sym);
void aot_define(VM *vm, V sym, V closure, bool sealed);

/* Inline handler push. */
static inline bool aot_push_handler(VM *vm, V *fp, size_t frame, size_t fp_off, size_t quiet)
{
    if (AOT_LIKELY(vm->nhandlers < vm->handlers_cap)) {
        vm->handlers[vm->nhandlers++] = (Handler){(fp_off << 1) | quiet, NULL};
        return true;
    }
    return aot_push_handler_slow(vm, fp, frame, quiet) != V_CLEARED;
}

/* Inline fast paths for hot primitives. */
static inline V aot_add(VM *vm, V *fp, size_t frame, V a, V b)
{
    if (AOT_LIKELY(is_fix(a) && is_fix(b))) {
        int64_t r;
        if (AOT_LIKELY(!__builtin_add_overflow((int64_t)a, (int64_t)b, &r)))
            return (V)r;
    }
    return aot_prim2(vm, fp, frame, P_ADD, a, b);
}

static inline V aot_sub(VM *vm, V *fp, size_t frame, V a, V b)
{
    if (AOT_LIKELY(is_fix(a) && is_fix(b))) {
        int64_t r;
        if (AOT_LIKELY(!__builtin_sub_overflow((int64_t)a, (int64_t)b, &r)))
            return (V)r;
    }
    return aot_prim2(vm, fp, frame, P_SUB, a, b);
}

static inline V aot_mul(VM *vm, V *fp, size_t frame, V a, V b)
{
    if (AOT_LIKELY(is_fix(a) && is_fix(b))) {
        int64_t r;
        if (AOT_LIKELY(!__builtin_mul_overflow((int64_t)a, fixval(b), &r)))
            return (V)r;
    }
    return aot_prim2(vm, fp, frame, P_MUL, a, b);
}

static inline V aot_lt(VM *vm, V *fp, size_t frame, V a, V b)
{
    if (AOT_LIKELY(is_fix(a) && is_fix(b)))
        return (int64_t)a < (int64_t)b ? V_TRUE : V_FALSE;
    return aot_prim2(vm, fp, frame, P_LT, a, b);
}

static inline V aot_gt(VM *vm, V *fp, size_t frame, V a, V b)
{
    if (AOT_LIKELY(is_fix(a) && is_fix(b)))
        return (int64_t)a > (int64_t)b ? V_TRUE : V_FALSE;
    return aot_prim2(vm, fp, frame, P_GT, a, b);
}

static inline V aot_le(VM *vm, V *fp, size_t frame, V a, V b)
{
    if (AOT_LIKELY(is_fix(a) && is_fix(b)))
        return (int64_t)a <= (int64_t)b ? V_TRUE : V_FALSE;
    return aot_prim2(vm, fp, frame, P_LE, a, b);
}

static inline V aot_ge(VM *vm, V *fp, size_t frame, V a, V b)
{
    if (AOT_LIKELY(is_fix(a) && is_fix(b)))
        return (int64_t)a >= (int64_t)b ? V_TRUE : V_FALSE;
    return aot_prim2(vm, fp, frame, P_GE, a, b);
}

static inline V aot_eq(V a, V b)
{
    if (a == b)
        return V_TRUE;
    if ((is_fix(a) && is_fix(b)) || is_symbol(a) || is_symbol(b) ||
        tag3(a) == TAG_SPECIAL || tag3(b) == TAG_SPECIAL || is_proc(a) || is_proc(b))
        return V_FALSE;
    return sj_equal(a, b) ? V_TRUE : V_FALSE;
}

static inline V aot_cons(VM *vm, V *fp, size_t frame, V a, V b)
{
    uint64_t *p = vm->hp;
    if (AOT_LIKELY(p + 2 <= vm->hlimit)) {
        vm->hp = p + 2;
        p[0] = a;
        p[1] = b;
        return tagged(p, TAG_PAIR);
    }
    return aot_cons_slow(vm, fp, frame, a, b);
}

static inline V aot_hd(VM *vm, V *fp, size_t frame, V a)
{
    return AOT_LIKELY(is_pair(a)) ? ptr(a)[0] : aot_prim1(vm, fp, frame, P_HD, a);
}

static inline V aot_tl(VM *vm, V *fp, size_t frame, V a)
{
    return AOT_LIKELY(is_pair(a)) ? ptr(a)[1] : aot_prim1(vm, fp, frame, P_TL, a);
}

static inline V aot_absvector3(VM *vm, V *fp, size_t frame, V a, V b, V c)
{
    uint64_t *p = vm->hp;
    if (AOT_LIKELY(p + 4 <= vm->hlimit)) {
        vm->hp = p + 4;
        p[0] = HEADER(T_VECTOR, 3);
        p[1] = a;
        p[2] = b;
        p[3] = c;
        return tagged(p, TAG_OBJECT);
    }
    return aot_absvector3_slow(vm, fp, frame, a, b, c);
}

static inline V aot_get_address(VM *vm, V *fp, size_t frame, V v, V i)
{
    if (AOT_LIKELY(is_type(v, T_VECTOR) && is_fix(i) && (uint64_t)fixval(i) < hdr_size(ptr(v)[0])))
        return ptr(v)[1 + fixval(i)];
    return aot_prim2(vm, fp, frame, P_GET_ADDRESS, v, i);
}

static inline V aot_set_address(VM *vm, V *fp, size_t frame, V v, V i, V x)
{
    if (AOT_LIKELY(is_type(v, T_VECTOR) && !hdr_shared(ptr(v)[0]) && is_fix(i) &&
                   (uint64_t)fixval(i) < hdr_size(ptr(v)[0]))) {
        ptr(v)[1 + fixval(i)] = x;
        return v;
    }
    return aot_prim3(vm, fp, frame, P_SET_ADDRESS, v, i, x);
}

static inline V aot_struct_ref(VM *vm, V *fp, size_t frame, V v, V i, V n)
{
    if (AOT_LIKELY(is_type(v, T_VECTOR) && is_fix(i) && is_fix(n) &&
                   (uint64_t)fixval(i) < hdr_size(ptr(v)[0]) &&
                   (int64_t)hdr_size(ptr(v)[0]) >= fixval(n)))
        return ptr(v)[1 + fixval(i)];
    return aot_prim3(vm, fp, frame, P_STRUCT_REF, v, i, n);
}

static inline V aot_value_gidx(VM *vm, V *fp, size_t frame, size_t gidx, V sym)
{
    V v = vm->globals[gidx];
    return AOT_LIKELY(v != V_CLEARED) ? v : aot_value_undef(vm, fp, frame, sym);
}

static inline V aot_set_gidx(VM *vm, size_t gidx, V val)
{
    vm->globals[gidx] = val;
    return val;
}

static inline V aot_function_cell(VM *vm, V *fp, size_t frame, size_t cell, V sym)
{
    V f = *cell_function(vm, cell);
    return AOT_LIKELY(is_proc(f)) ? f : aot_function_undef(vm, fp, frame, sym);
}

static inline V aot_deref(VM *vm, V *fp, size_t frame, V x, V b, V unbound)
{
    while (is_pvar(x)) {
        if (AOT_UNLIKELY(!is_type(b, T_VECTOR) || pvar_offset(x) >= hdr_size(ptr(b)[0])))
            return aot_prim3(vm, fp, frame, P_DEREF, x, b, unbound);
        V bound = ptr(b)[1 + pvar_offset(x)];
        if (bound == unbound)
            return x;
        x = bound;
    }
    return x;
}

static inline V aot_newpv(VM *vm, V *fp, size_t frame, V a, V b)
{
    if (AOT_LIKELY(is_type(a, T_VECTOR) && !hdr_shared(ptr(a)[0]) && hdr_size(ptr(a)[0]) >= 2)) {
        V *bindings = ptr(a);
        V first = bindings[2];
        uint64_t size = hdr_size(bindings[0]);
        if (AOT_LIKELY(is_fix(first) && (uint64_t)fixval(first) < size)) {
            uint64_t start = (uint64_t)fixval(first);
            bindings[1 + start] = b;
            bindings[2] = fix((int64_t)(start + 1));
            return (start << 8) | PVAR_TAG;
        }
    }
    return aot_prim2(vm, fp, frame, P_NEWPV, a, b);
}

static inline V aot_gc_pvar(VM *vm, V *fp, size_t frame, V a, V b)
{
    if (AOT_LIKELY(b != V_FALSE))
        return b;
    if (AOT_LIKELY(is_type(a, T_VECTOR) && !hdr_shared(ptr(a)[0]) && hdr_size(ptr(a)[0]) >= 2 &&
                   is_fix(ptr(a)[2]))) {
        ptr(a)[2] = fix(fixval(ptr(a)[2]) - 1);
        return V_FALSE;
    }
    return aot_prim2(vm, fp, frame, P_GC, a, b);
}

static inline bool aot_has_entry(V v, uint32_t n)
{
    if (!is_proc(v))
        return false;
    unsigned t = hdr_type(ptr(v)[0]);
    if (t == T_CLOSURE) {
        uint64_t a = ptr(ptr(v)[CLO_CODE])[CODE_ARITY];
        return a == n || (a >> 32) == n;
    }
    if (t == T_FOREIGN)
        return ptr(v)[FOREIGN_ARITY] == n;
    return false;
}

/* Raw float/word/vector helpers. */
static inline V aot_float_box(VM *vm, V *fp, size_t frame, double d)
{
    uint64_t *p = vm->hp;
    if (AOT_LIKELY(p + FLOAT_WORDS <= vm->hlimit)) {
        vm->hp = p + FLOAT_WORDS;
        p[0] = HEADER(T_FLOAT, 0);
        __builtin_memcpy(p + FLOAT_VALUE, &d, sizeof d);
        return tagged(p, TAG_OBJECT);
    }
    return aot_float_box_slow(vm, fp, frame, d);
}

static inline bool aot_to_double(VM *vm, V *fp, size_t frame, V v, double *out)
{
    if (is_fix(v)) {
        *out = (double)fixval(v);
        return true;
    }
    if (is_type(v, T_FLOAT)) {
        *out = float_value(v);
        return true;
    }
    aot_not_number(vm, fp, frame, v);
    return false;
}

static inline bool aot_to_word(VM *vm, V *fp, size_t frame, V v, uint64_t *out)
{
    if (AOT_LIKELY(is_fix(v))) {
        *out = (uint64_t)fixval(v);
        return true;
    }
    aot_not_integer(vm, fp, frame, v);
    return false;
}

static inline char *aot_mem_addr(VM *vm, V *fp, size_t frame, V mem, int64_t idx, size_t width, unsigned shift, bool store)
{
    char *base;
    size_t length;
    if (AOT_UNLIKELY(!memory_of(mem, &base, &length) || (store && is_read_only(mem)))) {
        aot_mem_err(vm, fp, frame, mem, idx, (int)((shift << 1) | (store ? 1u : 0u)));
        return NULL;
    }
    if (AOT_UNLIKELY(idx < 0 || (shift && (uint64_t)idx > (UINT64_MAX >> shift)))) {
        aot_mem_err(vm, fp, frame, mem, idx, (int)((shift << 1) | (store ? 1u : 0u)));
        return NULL;
    }
    uint64_t off = (uint64_t)idx << shift;
    if (AOT_UNLIKELY(off > length || width > length - off)) {
        aot_mem_err(vm, fp, frame, mem, idx, (int)((shift << 1) | (store ? 1u : 0u)));
        return NULL;
    }
    return base + off;
}

static inline uint64_t aot_rotl64(uint64_t x, uint64_t k)
{
    unsigned s = (unsigned)(k & 63u);
    return s ? (x << s) | (x >> (64u - s)) : x;
}

static inline uint64_t aot_rotr64(uint64_t x, uint64_t k)
{
    unsigned s = (unsigned)(k & 63u);
    return s ? (x >> s) | (x << (64u - s)) : x;
}

static inline uint64_t aot_ctz64(uint64_t x)
{
    return x ? (uint64_t)__builtin_ctzll(x) : 64u;
}

static inline uint64_t aot_clz64(uint64_t x)
{
    return x ? (uint64_t)__builtin_clzll(x) : 64u;
}

static inline uint64_t aot_fix_clz(uint64_t w)
{
    uint64_t x = (w << 2) | 2u;
    return (uint64_t)__builtin_clzll(x);
}

static inline uint64_t aot_fix_ctz(uint64_t w)
{
    uint64_t x = w << 2;
    return x ? (uint64_t)__builtin_ctzll(x) - 2u : 62u;
}

static inline uint64_t aot_fix_popcount(uint64_t w)
{
    return (uint64_t)__builtin_popcountll(w << 2);
}

static inline uint32_t aot_bswap32(uint32_t x)
{
    return ((x & 0x000000FFu) << 24) | ((x & 0x0000FF00u) << 8) |
           ((x & 0x00FF0000u) >> 8) | ((x & 0xFF000000u) >> 24);
}

#endif
