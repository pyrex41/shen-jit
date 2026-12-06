/* Shen/JIT bytecode (.sbc) to ISO C11 ahead-of-time compiler.
   Links against the existing reader, loader, and runtime (no SLJIT).
   Usage:
     aot-emit [--sealed FILE.sbc]... [--open FILE.sbc]... [--entry NAME] [--deep-calls] -o OUT.c
*/
#include "../runtime/ops.h"
#include "../runtime/reader.h"
#include "../runtime/vm.h"

#include <ctype.h>
#include <inttypes.h>
#include <math.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

/* ---- Simple V -> int open-addressing hash map ---- */

typedef struct {
    V *keys;
    int *vals;
    size_t cap, count;
} VMap;

static uint64_t v_hash(V k)
{
    uint64_t x = k;
    x ^= x >> 33;
    x *= UINT64_C(0xff51afd7ed558ccd);
    x ^= x >> 33;
    x *= UINT64_C(0xc4ceb9fe1a85ec53);
    x ^= x >> 33;
    return x;
}

static void vmap_init(VMap *m, size_t cap)
{
    m->cap = cap < 64 ? 64 : cap;
    m->count = 0;
    m->keys = calloc(m->cap, sizeof(V));
    m->vals = malloc(m->cap * sizeof(int));
    if (!m->keys || !m->vals) {
        fprintf(stderr, "aot-emit: out of memory\n");
        exit(1);
    }
    for (size_t i = 0; i < m->cap; i++)
        m->vals[i] = -1;
}

static void vmap_free(VMap *m)
{
    free(m->keys);
    free(m->vals);
}

static void vmap_grow(VMap *m)
{
    VMap n;
    vmap_init(&n, m->cap * 2);
    for (size_t i = 0; i < m->cap; i++) {
        if (m->vals[i] >= 0) {
            size_t j = (size_t)v_hash(m->keys[i]) & (n.cap - 1);
            while (n.vals[j] >= 0)
                j = (j + 1) & (n.cap - 1);
            n.keys[j] = m->keys[i];
            n.vals[j] = m->vals[i];
            n.count++;
        }
    }
    vmap_free(m);
    *m = n;
}

static int vmap_get(const VMap *m, V key)
{
    size_t i = (size_t)v_hash(key) & (m->cap - 1);
    while (m->vals[i] >= 0) {
        if (m->keys[i] == key)
            return m->vals[i];
        i = (i + 1) & (m->cap - 1);
    }
    return -1;
}

static void vmap_put(VMap *m, V key, int val)
{
    if ((m->count + 1) * 2 >= m->cap)
        vmap_grow(m);
    size_t i = (size_t)v_hash(key) & (m->cap - 1);
    while (m->vals[i] >= 0) {
        if (m->keys[i] == key) {
            m->vals[i] = val;
            return;
        }
        i = (i + 1) & (m->cap - 1);
    }
    m->keys[i] = key;
    m->vals[i] = val;
    m->count++;
}

/* ---- Emitter state ---- */

typedef struct {
    int sym_id;
    int code_id;
    bool sealed;
} DefEntry;

typedef struct {
    VM *vm;
    FILE *out;

    VMap sym_map;
    V *syms;
    size_t nsyms, syms_cap;

    VMap code_map;
    V *codes;
    bool *code_needs_proc;
    size_t ncodes, codes_cap;

    VMap const_map;
    V *consts;
    size_t nconsts, consts_cap;

    VMap global_map;
    int *global_syms; /* sym_id for each pre-allocated global */
    size_t nglobals, globals_cap;

    DefEntry *defs;
    size_t ndefs, defs_cap;

    int entry_sym_id;
    int entry_code_id;
} Emit;

static int intern_sym_id(Emit *e, V sym)
{
    int id = vmap_get(&e->sym_map, sym);
    if (id >= 0)
        return id;
    if (e->nsyms == e->syms_cap) {
        e->syms = grow_array(e->syms, &e->syms_cap, e->nsyms, sizeof(V), 256);
        if (!e->syms) {
            fprintf(stderr, "aot-emit: out of memory\n");
            exit(1);
        }
    }
    id = (int)e->nsyms++;
    e->syms[id] = sym;
    vmap_put(&e->sym_map, sym, id);
    return id;
}

static int intern_global_id(Emit *e, V sym)
{
    int id = vmap_get(&e->global_map, sym);
    if (id >= 0)
        return id;
    int sid = intern_sym_id(e, sym);
    if (e->nglobals == e->globals_cap) {
        e->global_syms = grow_array(e->global_syms, &e->globals_cap, e->nglobals, sizeof(int), 64);
        if (!e->global_syms) {
            fprintf(stderr, "aot-emit: out of memory\n");
            exit(1);
        }
    }
    id = (int)e->nglobals++;
    e->global_syms[id] = sid;
    vmap_put(&e->global_map, sym, id);
    return id;
}

static int visit_code(Emit *e, V code, bool needs_proc);

static void visit_value(Emit *e, V v)
{
    if (v == V_NIL || v == V_TRUE || v == V_FALSE || is_fix(v) || is_pvar(v))
        return;
    if (is_symbol(v)) {
        intern_sym_id(e, v);
        return;
    }
    if (is_proc(v)) {
        if (hdr_type(ptr(v)[0]) == T_CLOSURE) {
            visit_code(e, ptr(v)[CLO_CODE], true);
            size_t nc = (size_t)hdr_size(ptr(v)[0]);
            for (size_t i = 0; i < nc; i++)
                visit_value(e, ptr(v)[CLO_CAPS + i]);
        }
        return;
    }
    if (is_type(v, T_CODE)) {
        visit_code(e, v, false);
        return;
    }
    if (vmap_get(&e->const_map, v) >= 0)
        return;
    if (is_pair(v)) {
        /* Reserve placeholder first to break any hypothetical cycle, then post-order children. */
        vmap_put(&e->const_map, v, INT32_MAX);
        visit_value(e, ptr(v)[0]);
        visit_value(e, ptr(v)[1]);
    } else if (is_type(v, T_VECTOR)) {
        vmap_put(&e->const_map, v, INT32_MAX);
        size_t n = (size_t)hdr_size(ptr(v)[0]);
        for (size_t i = 0; i < n; i++)
            visit_value(e, ptr(v)[1 + i]);
    } else if (!is_type(v, T_STRING) && !is_type(v, T_BYTES) && !is_type(v, T_FLOAT)) {
        fprintf(stderr, "aot-emit: unsupported constant object type %u\n", is_object(v) ? obj_type(v) : 0u);
        exit(1);
    }
    if (e->nconsts == e->consts_cap) {
        e->consts = grow_array(e->consts, &e->consts_cap, e->nconsts, sizeof(V), 256);
        if (!e->consts) {
            fprintf(stderr, "aot-emit: out of memory\n");
            exit(1);
        }
    }
    int id = (int)e->nconsts++;
    e->consts[id] = v;
    vmap_put(&e->const_map, v, id);
}

static int visit_code(Emit *e, V code, bool needs_proc)
{
    int id = vmap_get(&e->code_map, code);
    if (id >= 0) {
        if (needs_proc)
            e->code_needs_proc[id] = true;
        return id;
    }
    if (e->ncodes == e->codes_cap) {
        e->codes = grow_array(e->codes, &e->codes_cap, e->ncodes, sizeof(V), 256);
        e->code_needs_proc = realloc(e->code_needs_proc, e->codes_cap * sizeof(bool));
        if (!e->codes || !e->code_needs_proc) {
            fprintf(stderr, "aot-emit: out of memory\n");
            exit(1);
        }
    }
    id = (int)e->ncodes++;
    e->codes[id] = code;
    e->code_needs_proc[id] = needs_proc;
    vmap_put(&e->code_map, code, id);

    uint64_t *cp = ptr(code);
    visit_value(e, cp[CODE_NAME]);

    size_t cbase = (size_t)cp[CODE_CBASE];
    size_t nconst = (size_t)cp[CODE_NCONST];
    size_t ncode = (size_t)cp[CODE_NCODE];
    for (size_t i = 0; i < nconst; i++)
        visit_value(e, *ra_at(&e->vm->program->consts, cbase + i));
    for (size_t i = 0; i < ncode; i++) {
        V child = *ra_at(&e->vm->program->consts, cbase + nconst + i);
        if (is_proc(child) && hdr_type(ptr(child)[0]) == T_CLOSURE)
            visit_code(e, ptr(child)[CLO_CODE], true);
        else if (is_type(child, T_CODE))
            visit_code(e, child, false);
    }

    /* Scan bytecode for symbols, sealed targets, and constant globals. */
    V bc = cp[CODE_BYTECODE];
    size_t packed_len = string_length(bc);
    uint32_t *words = malloc((packed_len + 1) * sizeof(uint32_t));
    if (!words) {
        fprintf(stderr, "aot-emit: out of memory\n");
        exit(1);
    }
    size_t nwords = bytecode_unpack((const uint8_t *)string_bytes(bc), packed_len, words);
    for (size_t i = 0; i < nwords; i += insn_length(words + i)) {
        const uint32_t *p = words + i;
        switch (p[0]) {
        case OP_CALL:
            intern_sym_id(e, cell_symbol(e->vm, p[3]));
            break;
        case OP_TAIL_CALL:
            intern_sym_id(e, cell_symbol(e->vm, p[2]));
            break;
        case OP_CALL_SEALED:
        case OP_TAIL_CALL_SEALED: {
            size_t slot = p[0] == OP_CALL_SEALED ? p[3] : p[2];
            V target = *ra_at(&e->vm->program->consts, slot);
            if (is_proc(target) && hdr_type(ptr(target)[0]) == T_CLOSURE)
                visit_code(e, ptr(target)[CLO_CODE], true);
            else if (is_symbol(target))
                intern_sym_id(e, target);
            break;
        }
        case OP_FLOAT_CALL1:
        case OP_FLOAT_CALL2:
        case OP_FLOAT_CALL3:
            intern_sym_id(e, cell_symbol(e->vm, p[2]));
            break;
        case OP_PRIM: {
            unsigned prim = p[2];
            uint32_t argc = p[3];
            if ((prim == P_VALUE || prim == P_SET) && argc >= 1 && (p[4] & OPERAND_CONST)) {
                V k = *ra_at(&e->vm->program->consts, cbase + (p[4] & ~OPERAND_CONST));
                if (is_symbol(k))
                    intern_global_id(e, k);
            } else if (prim == P_FUNCTION && argc == 1 && (p[4] & OPERAND_CONST)) {
                V k = *ra_at(&e->vm->program->consts, cbase + (p[4] & ~OPERAND_CONST));
                if (is_symbol(k))
                    intern_sym_id(e, k);
            }
            break;
        }
        default:
            break;
        }
    }
    free(words);
    return id;
}

/* ---- C string literal printer ---- */

static void emit_c_bytes(FILE *out, const char *s, size_t len)
{
    fputc('"', out);
    for (size_t i = 0; i < len; i++) {
        unsigned char c = (unsigned char)s[i];
        switch (c) {
        case '\\': fputs("\\\\", out); break;
        case '"': fputs("\\\"", out); break;
        case '\n': fputs("\\n", out); break;
        case '\r': fputs("\\r", out); break;
        case '\t': fputs("\\t", out); break;
        default:
            if (c >= 32 && c < 127)
                fputc(c, out);
            else
                fprintf(out, "\\%03o", c);
            break;
        }
    }
    fputc('"', out);
}

static void emit_comment_name(FILE *out, V name)
{
    if (!is_symbol(name))
        return;
    V s = ptr(name)[SYM_NAME];
    const char *b = string_bytes(s);
    size_t len = string_length(s);
    fputs(" /* ", out);
    for (size_t i = 0; i < len; i++) {
        unsigned char c = (unsigned char)b[i];
        if (c == '*' && i + 1 < len && b[i + 1] == '/') {
            fputs("* /", out);
            i++;
        } else if (c >= 32 && c < 127) {
            fputc(c, out);
        } else {
            fputc('?', out);
        }
    }
    fputs(" */", out);
}

static void emit_value_expr(Emit *e, V v)
{
    FILE *out = e->out;
    if (v == V_NIL) {
        fputs("V_NIL", out);
    } else if (v == V_TRUE) {
        fputs("V_TRUE", out);
    } else if (v == V_FALSE) {
        fputs("V_FALSE", out);
    } else if (is_fix(v)) {
        fprintf(out, "fix(%" PRId64 "LL)", fixval(v));
    } else if (is_pvar(v)) {
        fprintf(out, "((V)UINT64_C(0x%" PRIx64 "))", (uint64_t)v);
    } else if (is_symbol(v)) {
        fprintf(out, "aot_syms[%d]", vmap_get(&e->sym_map, v));
    } else if (is_proc(v) && hdr_type(ptr(v)[0]) == T_CLOSURE) {
        fprintf(out, "aot_procs[%d]", vmap_get(&e->code_map, ptr(v)[CLO_CODE]));
    } else if (is_type(v, T_CODE)) {
        fprintf(out, "aot_codes[%d]", vmap_get(&e->code_map, v));
    } else {
        int cid = vmap_get(&e->const_map, v);
        if (cid < 0) {
            fprintf(stderr, "aot-emit: unindexed constant\n");
            exit(1);
        }
        fprintf(out, "aot_consts[%d]", cid);
    }
}

static void emit_operand(Emit *e, size_t cbase, uint32_t opnd)
{
    if (opnd & OPERAND_CONST)
        emit_value_expr(e, *ra_at(&e->vm->program->consts, cbase + (opnd & ~OPERAND_CONST)));
    else
        fprintf(e->out, "fp[%u]", opnd);
}

static void emit_word_operand(Emit *e, size_t cbase, uint32_t opnd)
{
    if (opnd & OPERAND_CONST) {
        V k = *ra_at(&e->vm->program->consts, cbase + (opnd & ~OPERAND_CONST));
        fprintf(e->out, "UINT64_C(0x%" PRIx64 ")", (uint64_t)fixval(k));
    } else {
        fprintf(e->out, "wr[%u]", opnd);
    }
}

static void emit_exc_action(FILE *out, bool has_handlers)
{
    fputs(has_handlers ? "goto aot_exc;" : "return V_CLEARED;", out);
}

/* With --deep-calls, a Shen call that is not in tail position returns to
   aot_drive instead of calling the callee in C (rt.h): calls then nest on the
   guest stack alone. */
static bool deep_calls;

/* What a function holds in C across a call, which --deep-calls saves on aot_raw:
   its float, word and vector registers, and its handlers' catch points. */
typedef struct {
    int nfr, nwr, nvr, nh; /* nh: catch points, plus one for h_sp; 0 without handlers */
    int next;              /* the next resume point */
} Spill;

static int spill_words(const Spill *sp) { return sp->nfr + sp->nwr + 2 * sp->nvr + sp->nh; }

/* The rest of a call whose callee's frame is ready at fp + a, with n arguments:
   CALLEE names the C function to call, or is NULL for the procedure in that
   frame's slot 1. The result goes in fp[d]. Opens no block, and closes the one
   the caller opened. */
static void emit_invoke(FILE *out, bool has_handlers, const char *callee, uint32_t a, uint32_t n, uint32_t d,
                        Spill *sp)
{
    char call[96];
    if (callee)
        snprintf(call, sizeof call, "%s(vm, fp + %u, %uu)", callee, a, n);
    else
        snprintf(call, sizeof call, "((AotFn)(uintptr_t)ptr(fp[%u])[PROC_ENTRY])(vm, fp + %u, %uu)", a + 1, a, n);
    if (!deep_calls) {
        fprintf(out, "V r = %s; if (AOT_TAILED(r)) r = aot_trampoline(vm, fp_off + %u); "
                     "fp = vm->stack + fp_off; if (AOT_UNLIKELY(r == V_CLEARED)) ", call, a);
        emit_exc_action(out, has_handlers);
        fprintf(out, " fp[%u] = r; }\n", d);
        return;
    }
    /* In C while there is room; else, or when the callee unwound, save and
       return V_CALL (rt.h). */
    int k = sp->next++, w = spill_words(sp), o = 0;
    fprintf(out, "V r; if (AOT_LIKELY(AOT_CAN_NEST(fp_off + %u))) { r = %s; "
                 "if (AOT_TAILED(r)) r = aot_trampoline(vm, fp_off + %u); "
                 "if (AOT_UNLIKELY(r == V_CALL)) goto S_%d; } "
                 "else { aot_call_off = fp_off + %u; vm->count = %uu; goto S_%d; } goto D_%d;\n",
            a, call, a, k, a, n, k, k);
    fprintf(out, "S_%d: { uint64_t *rs = aot_raw_push(vm, %d);", k, w + 1);
    if (sp->nfr) {
        fprintf(out, " __builtin_memcpy(rs + %d, fr, %d * 8);", o, sp->nfr);
        o += sp->nfr;
    }
    if (sp->nwr) {
        fprintf(out, " __builtin_memcpy(rs + %d, wr, %d * 8);", o, sp->nwr);
        o += sp->nwr;
    }
    if (sp->nvr) {
        fprintf(out, " __builtin_memcpy(rs + %d, vr, %d * 16);", o, sp->nvr);
        o += 2 * sp->nvr;
    }
    if (sp->nh) {
        fprintf(out, " rs[%d] = (uint64_t)h_sp; for (int i = 0; i < h_sp; i++) rs[%d + i] = (uint64_t)h_lbl[i];", o,
                o + 1);
        o += sp->nh;
    }
    fprintf(out, " rs[%d] = ((uint64_t)%d << 32) | %du; return V_CALL; }\n", w, w, k);
    fprintf(out, "R_%d: { uint64_t *rs = aot_raw + (aot_raw_used -= %d);", k, w);
    o = 0;
    if (sp->nfr) {
        fprintf(out, " __builtin_memcpy(fr, rs + %d, %d * 8);", o, sp->nfr);
        o += sp->nfr;
    }
    if (sp->nwr) {
        fprintf(out, " __builtin_memcpy(wr, rs + %d, %d * 8);", o, sp->nwr);
        o += sp->nwr;
    }
    if (sp->nvr) {
        fprintf(out, " __builtin_memcpy(vr, rs + %d, %d * 16);", o, sp->nvr);
        o += 2 * sp->nvr;
    }
    if (sp->nh)
        fprintf(out, " h_sp = (int)rs[%d]; for (int i = 0; i < h_sp; i++) h_lbl[i] = (int)rs[%d + i];", o, o + 1);
    fputs(" (void)rs; r = aot_ret; }\n", out);
    fprintf(out, "D_%d: fp = vm->stack + fp_off; if (AOT_UNLIKELY(r == V_CLEARED)) ", k);
    emit_exc_action(out, has_handlers);
    fprintf(out, " fp[%u] = r; }\n", d);
}

/* ---- Per-function C code generator ---- */

static void emit_code_function(Emit *e, int code_id)
{
    FILE *out = e->out;
    VM *vm = e->vm;
    V code = e->codes[code_id];
    uint64_t *cp = ptr(code);
    uint64_t arity_word = cp[CODE_ARITY];
    uint32_t arity = (uint32_t)(arity_word & UINT32_MAX);
    uint32_t entry_arity = (uint32_t)(arity_word >> 32);
    size_t frame = (size_t)cp[CODE_FRAME];
    size_t cbase = (size_t)cp[CODE_CBASE];
    size_t nconst = (size_t)cp[CODE_NCONST];

    V bc = cp[CODE_BYTECODE];
    size_t packed_len = string_length(bc);
    uint32_t *words = malloc((packed_len + 1) * sizeof(uint32_t));
    if (!words) {
        fprintf(stderr, "aot-emit: out of memory\n");
        exit(1);
    }
    size_t nwords = bytecode_unpack((const uint8_t *)string_bytes(bc), packed_len, words);

    /* Pre-scan labels, raw registers, handlers, and self tail calls. */
    uint32_t max_label = 0;
    for (size_t i = 0; i < nwords; i += insn_length(words + i)) {
        if ((words[i] == OP_LABEL || words[i] == OP_LOOP) && words[i + 1] + 1 > max_label)
            max_label = words[i + 1] + 1;
    }
    size_t *label_pos = calloc(max_label + 1, sizeof(size_t));
    int *catch_id_for_label = malloc((max_label + 1) * sizeof(int));
    uint32_t *catch_labels = malloc((max_label + 1) * sizeof(uint32_t));
    if (!label_pos || !catch_id_for_label || !catch_labels) {
        fprintf(stderr, "aot-emit: out of memory\n");
        exit(1);
    }
    for (uint32_t l = 0; l <= max_label; l++)
        catch_id_for_label[l] = -1;

    for (size_t i = 0; i < nwords; i += insn_length(words + i)) {
        if (words[i] == OP_LABEL || words[i] == OP_LOOP)
            label_pos[words[i + 1]] = i;
    }

    int max_fr = -1, max_wr = -1, max_vr = -1;
    int n_catch = 0, n_calls = 0, n_push = 0;
    bool has_handlers = false;
    bool has_self_tail = false;
    bool uses_entry = nwords > 0 && words[0] == OP_ENTRY;
    uint32_t entry_label = uses_entry ? words[2] : 0;

    for (size_t i = 0; i < nwords; i += insn_length(words + i)) {
        const uint32_t *p = words + i;
        unsigned op = p[0];
        if (op == OP_CALL || op == OP_CALL_SEALED || op == OP_CALL_VALUE)
            n_calls++;
        if (op == OP_PUSH_HANDLER) {
            n_push++;
            has_handlers = true;
            uint32_t lbl = p[1];
            if (catch_id_for_label[lbl] < 0) {
                catch_id_for_label[lbl] = n_catch;
                catch_labels[n_catch++] = lbl;
            }
        } else if (op == OP_TAIL_CALL_SEALED) {
            V target = *ra_at(&vm->program->consts, p[2]);
            if (is_proc(target) && hdr_type(ptr(target)[0]) == T_CLOSURE && ptr(target)[CLO_CODE] == code) {
                if (p[3] == arity)
                    has_self_tail = true;
            }
        } else if (op == OP_TAIL_CALL) {
            if (p[3] == arity)
                has_self_tail = true;
        }
        if (op == OP_FLOAT_LOAD || op == OP_FLOAT_STORE) {
            if ((int)p[1] > max_fr)
                max_fr = (int)p[1];
        } else {
            const char *rk = raw_kinds(op);
            if (rk) {
                for (size_t k = 0; rk[k]; k++) {
                    uint32_t x = p[1 + k];
                    if (rk[k] == 'r' && (int)x > max_fr)
                        max_fr = (int)x;
                    else if ((rk[k] == 'w' || (rk[k] == 'W' && !(x & OPERAND_CONST))) && (int)x > max_wr)
                        max_wr = (int)x;
                    else if ((rk[k] == 'v' || rk[k] == 'V') && (int)x > max_vr)
                        max_vr = (int)x;
                }
            }
        }
    }

    fprintf(out, "static AOT_CC V aot_fn_%d(VM *vm, V *fp, size_t count)", code_id);
    emit_comment_name(out, cp[CODE_NAME]);
    fputs("\n{\n", out);
    fprintf(out, "    size_t fp_off = (size_t)(fp - vm->stack);\n");
    if (max_fr >= 0)
        fprintf(out, "    double fr[%d];\n", max_fr + 1);
    if (max_wr >= 0)
        fprintf(out, "    uint64_t wr[%d];\n", max_wr + 1);
    if (max_vr >= 0)
        fprintf(out, "    uint8_t vr[%d][16];\n", max_vr + 1);
    if (has_handlers)
        fprintf(out, "    int h_sp = 0, h_lbl[%d];\n", n_push > 0 ? n_push : 1);
    Spill spill = {max_fr + 1, max_wr + 1, max_vr + 1, has_handlers ? 1 + n_push : 0, 0};
    if (deep_calls && n_calls > 0) {
        /* Again after a call: aot_raw says where. */
        fputs("    if (AOT_UNLIKELY(count == AOT_RESUME)) {\n", out);
        fputs("        switch ((uint32_t)aot_raw[--aot_raw_used]) {\n", out);
        for (int k = 0; k < n_calls; k++)
            fprintf(out, "        case %d: goto R_%d;\n", k, k);
        fputs("        default: return V_CLEARED;\n        }\n    }\n", out);
    }
    /* With deep calls, call sites keep the C stack's use bounded (AOT_CAN_NEST),
       and jit_call checks it for calls from C. On Wasm the arrays of a function
       live on the C stack in linear memory, apart from the engine's, which the
       budget measures: a function with any checks that too. */
    if (deep_calls && (max_fr >= 0 || max_wr >= 0 || max_vr >= 0 || has_handlers))
        fprintf(out, "    if (AOT_UNLIKELY(fp + %zu > vm->stack_limit || AOT_SHADOW_LOW(vm))) {\n", frame);
    else if (deep_calls)
        fprintf(out, "    if (AOT_UNLIKELY(fp + %zu > vm->stack_limit)) {\n", frame);
    else
        fprintf(out, "    if (AOT_UNLIKELY(fp + %zu > vm->stack_limit || aot_c_stack_low(vm))) {\n", frame);
    fprintf(out, "        if (!aot_reserve_stack(vm, fp, count, %zu)) return V_CLEARED;\n", frame);
    fprintf(out, "        fp = vm->stack + fp_off;\n");
    fputs("    }\n", out);

    if (uses_entry) {
        fprintf(out, "    if (AOT_UNLIKELY(count != %uu)) {\n", arity);
        fprintf(out, "        if (count == %uu) goto L_%u;\n", entry_arity, entry_label);
        fputs("        return aot_arity_error(vm, fp, count);\n", out);
        fputs("    }\n", out);
    } else {
        fprintf(out, "    if (AOT_UNLIKELY(count != %uu))\n", arity);
        fputs("        return aot_arity_error(vm, fp, count);\n", out);
    }
    if (has_self_tail)
        fputs("aot_body:\n", out);

    for (size_t i = 0; i < nwords; i += insn_length(words + i)) {
        const uint32_t *p = words + i;
        unsigned op = p[0];
        switch (op) {
        case OP_ENTRY:
        case OP_INLINE:
            break;
        case OP_LABEL:
        case OP_LOOP:
            fprintf(out, "L_%u:;\n", p[1]);
            break;
        case OP_JUMP:
        case OP_AGAIN:
            fprintf(out, "    goto L_%u;\n", p[1]);
            break;
        case OP_MOVE:
            fprintf(out, "    fp[%u] = fp[%u];\n", p[1], p[2]);
            break;
        case OP_CONST:
            fprintf(out, "    fp[%u] = ", p[1]);
            emit_value_expr(e, *ra_at(&vm->program->consts, cbase + p[2]));
            fputs(";\n", out);
            break;
        case OP_CAPTURE:
            fprintf(out, "    fp[%u] = ptr(fp[1])[%u];\n", p[1], CLO_CAPS + p[2]);
            break;
        case OP_CLOSURE: {
            uint32_t d = p[1], c = p[2], nc = p[3];
            V slot_v = *ra_at(&vm->program->consts, cbase + nconst + c);
            if (nc == 0) {
                int cid = is_proc(slot_v) ? vmap_get(&e->code_map, ptr(slot_v)[CLO_CODE])
                                          : vmap_get(&e->code_map, slot_v);
                fprintf(out, "    fp[%u] = aot_procs[%d];\n", d, cid);
            } else {
                int cid = is_proc(slot_v) ? vmap_get(&e->code_map, ptr(slot_v)[CLO_CODE])
                                          : vmap_get(&e->code_map, slot_v);
                fprintf(out, "    { static const uint32_t caps[] = {");
                for (uint32_t k = 0; k < nc; k++)
                    fprintf(out, "%s%u", k ? "," : "", p[4 + k]);
                fprintf(out, "}; V r = aot_closure_alloc(vm, fp, %zu, aot_codes[%d], %u, caps); "
                             "if (AOT_UNLIKELY(r == V_CLEARED)) ",
                        frame, cid, nc);
                emit_exc_action(out, has_handlers);
                fprintf(out, " fp[%u] = r; }\n", d);
            }
            break;
        }
        case OP_JUMP_IF_FALSE:
            fputs("    { V cond = ", out);
            emit_operand(e, cbase, p[1]);
            fprintf(out, "; if (cond == V_FALSE) goto L_%u; "
                         "if (AOT_UNLIKELY(cond != V_TRUE)) { aot_not_bool(vm, fp, %zu, cond); ",
                    p[2], frame);
            emit_exc_action(out, has_handlers);
            fputs(" } }\n", out);
            break;
        case OP_JUMP_UNLESS_ENTRY:
            fprintf(out, "    if (!aot_has_entry(fp[%u], %uu)) goto L_%u;\n", p[1], p[2], p[3]);
            break;
        case OP_RETURN:
            fputs("    return ", out);
            emit_operand(e, cbase, p[1]);
            fputs(";\n", out);
            break;
        case OP_PUSH_HANDLER: {
            size_t lp = label_pos[p[1]];
            size_t after = lp + insn_length(words + lp);
            size_t quiet = (after >= nwords || words[after] != OP_EXCEPTION) ? 1u : 0u;
            fprintf(out, "    if (AOT_UNLIKELY(!aot_push_handler(vm, fp, %zu, fp_off, %zu))) ", frame, quiet);
            emit_exc_action(out, has_handlers);
            fprintf(out, "\n    h_lbl[h_sp++] = %d;\n", catch_id_for_label[p[1]]);
            break;
        }
        case OP_POP_HANDLER:
            fputs("    vm->nhandlers--; h_sp--;\n", out);
            break;
        case OP_EXCEPTION:
            fprintf(out, "    fp[%u] = vm->exception;\n", p[1]);
            break;
        case OP_CALL: {
            uint32_t d = p[1], a = p[2], cell = p[3], n = p[4];
            int sid = vmap_get(&e->sym_map, cell_symbol(vm, cell));
            fprintf(out, "    { V callee = *cell_function(vm, aot_cells[%d]); "
                         "if (AOT_UNLIKELY(!is_proc(callee))) { aot_undef_cell(vm, fp, %zu, aot_cells[%d]); ",
                    sid, frame, sid);
            emit_exc_action(out, has_handlers);
            fprintf(out, " } fp[%u] = fix(%u); fp[%u] = callee; ", a, a, a + 1);
            emit_invoke(out, has_handlers, NULL, a, n, d, &spill);
            break;
        }
        case OP_CALL_SEALED: {
            uint32_t d = p[1], a = p[2], slot = p[3], n = p[4];
            V target = *ra_at(&vm->program->consts, slot);
            if (is_proc(target) && hdr_type(ptr(target)[0]) == T_CLOSURE) {
                int tcid = vmap_get(&e->code_map, ptr(target)[CLO_CODE]);
                char fn[32];
                snprintf(fn, sizeof fn, "aot_fn_%d", tcid);
                fprintf(out, "    { fp[%u] = fix(%u); fp[%u] = aot_procs[%d]; ", a, a, a + 1, tcid);
                emit_invoke(out, has_handlers, fn, a, n, d, &spill);
            } else {
                int sid = vmap_get(&e->sym_map, target);
                fprintf(out, "    { V callee = *cell_function(vm, aot_cells[%d]); "
                             "if (AOT_UNLIKELY(!is_proc(callee))) { aot_undef_cell(vm, fp, %zu, aot_cells[%d]); ",
                        sid, frame, sid);
                emit_exc_action(out, has_handlers);
                fprintf(out, " } fp[%u] = fix(%u); fp[%u] = callee; ", a, a, a + 1);
                emit_invoke(out, has_handlers, NULL, a, n, d, &spill);
            }
            break;
        }
        case OP_CALL_VALUE: {
            uint32_t d = p[1], a = p[2], n = p[3];
            fprintf(out, "    { V callee = fp[%u]; "
                         "if (AOT_UNLIKELY(!is_proc(callee))) { aot_not_proc(vm, fp, %zu, callee); ",
                    a + 1, frame);
            emit_exc_action(out, has_handlers);
            fprintf(out, " } fp[%u] = fix(%u); ", a, a);
            emit_invoke(out, has_handlers, NULL, a, n, d, &spill);
            break;
        }
        case OP_TAIL_CALL_SEALED: {
            uint32_t a = p[1], slot = p[2], n = p[3];
            V target = *ra_at(&vm->program->consts, slot);
            if (is_proc(target) && hdr_type(ptr(target)[0]) == T_CLOSURE) {
                int tcid = vmap_get(&e->code_map, ptr(target)[CLO_CODE]);
                if (tcid == code_id && (n == arity || (uses_entry && n == entry_arity))) {
                    fputs("    { ", out);
                    if (a > 0) {
                        for (uint32_t k = 0; k < n; k++)
                            fprintf(out, "fp[%u] = fp[%u]; ", 2 + k, a + 2 + k);
                    }
                    if (n == arity)
                        fputs("goto aot_body; }\n", out);
                    else
                        fprintf(out, "goto L_%u; }\n", entry_label);
                } else {
                    fputs("    { ", out);
                    if (a > 0) {
                        for (uint32_t k = 0; k < n; k++)
                            fprintf(out, "fp[%u] = fp[%u]; ", 2 + k, a + 2 + k);
                    }
                    fprintf(out, "fp[1] = aot_procs[%d]; AOT_TAIL_CALL(aot_fn_%d, %uu); }\n", tcid, tcid, n);
                }
            } else {
                int sid = vmap_get(&e->sym_map, target);
                fprintf(out, "    { V callee = *cell_function(vm, aot_cells[%d]); "
                             "if (AOT_UNLIKELY(!is_proc(callee))) { aot_undef_cell(vm, fp, %zu, aot_cells[%d]); ",
                        sid, frame, sid);
                emit_exc_action(out, has_handlers);
                fputs(" } ", out);
                if (a > 0) {
                    for (uint32_t k = 0; k < n; k++)
                        fprintf(out, "fp[%u] = fp[%u]; ", 2 + k, a + 2 + k);
                }
                fprintf(out, "fp[1] = callee; AOT_TAIL_CALL((AotFn)(uintptr_t)ptr(callee)[PROC_ENTRY], %uu); }\n", n);
            }
            break;
        }
        case OP_TAIL_CALL: {
            uint32_t a = p[1], cell = p[2], n = p[3];
            int sid = vmap_get(&e->sym_map, cell_symbol(vm, cell));
            fprintf(out, "    { V callee = *cell_function(vm, aot_cells[%d]); "
                         "if (AOT_UNLIKELY(!is_proc(callee))) { aot_undef_cell(vm, fp, %zu, aot_cells[%d]); ",
                    sid, frame, sid);
            emit_exc_action(out, has_handlers);
            fputs(" } ", out);
            if (a > 0) {
                for (uint32_t k = 0; k < n; k++)
                    fprintf(out, "fp[%u] = fp[%u]; ", 2 + k, a + 2 + k);
            }
            if (n == arity)
                fputs("if (AOT_LIKELY(callee == fp[1])) goto aot_body; ", out);
            else if (uses_entry && n == entry_arity)
                fprintf(out, "if (AOT_LIKELY(callee == fp[1])) goto L_%u; ", entry_label);
            fprintf(out, "fp[1] = callee; AOT_TAIL_CALL((AotFn)(uintptr_t)ptr(callee)[PROC_ENTRY], %uu); }\n", n);
            break;
        }
        case OP_TAIL_CALL_VALUE: {
            uint32_t a = p[1], n = p[2];
            fprintf(out, "    { V callee = fp[%u]; "
                         "if (AOT_UNLIKELY(!is_proc(callee))) { aot_not_proc(vm, fp, %zu, callee); ",
                    a + 1, frame);
            emit_exc_action(out, has_handlers);
            fputs(" } ", out);
            if (a > 0) {
                for (uint32_t k = 0; k < n; k++)
                    fprintf(out, "fp[%u] = fp[%u]; ", 2 + k, a + 2 + k);
            }
            fprintf(out, "fp[1] = callee; AOT_TAIL_CALL((AotFn)(uintptr_t)ptr(callee)[PROC_ENTRY], %uu); }\n", n);
            break;
        }
        case OP_PRIM: {
            uint32_t d = p[1], prim = p[2], argc = p[3];
            bool check_exc = true;
            bool reload_fp = false;
            if (prim == P_HD || prim == P_TL) {
                /* Only the slow path can fail. */
                fputs("    { V x = ", out);
                emit_operand(e, cbase, p[4]);
                fprintf(out, "; V r; if (AOT_LIKELY(is_pair(x))) r = ptr(x)[%d]; "
                             "else if ((r = aot_prim1(vm, fp, %zu, %s, x)) == V_CLEARED) ",
                        prim == P_TL, frame, prim == P_HD ? "P_HD" : "P_TL");
                emit_exc_action(out, has_handlers);
                fprintf(out, " fp[%u] = r; }\n", d);
                break;
            }
            fputs("    { V r = ", out);
            switch (prim) {
            case P_ADD:
                fprintf(out, "aot_add(vm, fp, %zu, ", frame);
                emit_operand(e, cbase, p[4]); fputs(", ", out);
                emit_operand(e, cbase, p[5]); fputs(")", out);
                break;
            case P_SUB:
                fprintf(out, "aot_sub(vm, fp, %zu, ", frame);
                emit_operand(e, cbase, p[4]); fputs(", ", out);
                emit_operand(e, cbase, p[5]); fputs(")", out);
                break;
            case P_MUL:
                fprintf(out, "aot_mul(vm, fp, %zu, ", frame);
                emit_operand(e, cbase, p[4]); fputs(", ", out);
                emit_operand(e, cbase, p[5]); fputs(")", out);
                break;
            case P_LT:
                fprintf(out, "aot_lt(vm, fp, %zu, ", frame);
                emit_operand(e, cbase, p[4]); fputs(", ", out);
                emit_operand(e, cbase, p[5]); fputs(")", out);
                break;
            case P_GT:
                fprintf(out, "aot_gt(vm, fp, %zu, ", frame);
                emit_operand(e, cbase, p[4]); fputs(", ", out);
                emit_operand(e, cbase, p[5]); fputs(")", out);
                break;
            case P_LE:
                fprintf(out, "aot_le(vm, fp, %zu, ", frame);
                emit_operand(e, cbase, p[4]); fputs(", ", out);
                emit_operand(e, cbase, p[5]); fputs(")", out);
                break;
            case P_GE:
                fprintf(out, "aot_ge(vm, fp, %zu, ", frame);
                emit_operand(e, cbase, p[4]); fputs(", ", out);
                emit_operand(e, cbase, p[5]); fputs(")", out);
                break;
            case P_EQ:
                fputs("aot_eq(", out);
                emit_operand(e, cbase, p[4]); fputs(", ", out);
                emit_operand(e, cbase, p[5]); fputs(")", out);
                check_exc = false;
                break;
            case P_CONS:
                fprintf(out, "aot_cons(vm, fp, %zu, ", frame);
                emit_operand(e, cbase, p[4]); fputs(", ", out);
                emit_operand(e, cbase, p[5]); fputs(")", out);
                break;
            case P_HD:
                fprintf(out, "aot_hd(vm, fp, %zu, ", frame);
                emit_operand(e, cbase, p[4]); fputs(")", out);
                break;
            case P_TL:
                fprintf(out, "aot_tl(vm, fp, %zu, ", frame);
                emit_operand(e, cbase, p[4]); fputs(")", out);
                break;
            case P_CONSP:
                fputs("is_pair(", out); emit_operand(e, cbase, p[4]); fputs(") ? V_TRUE : V_FALSE", out);
                check_exc = false;
                break;
            case P_NUMBERP:
                fputs("(is_fix(", out); emit_operand(e, cbase, p[4]);
                fputs(") || is_type(", out); emit_operand(e, cbase, p[4]);
                fputs(", T_FLOAT)) ? V_TRUE : V_FALSE", out);
                check_exc = false;
                break;
            case P_STRINGP:
                fputs("is_type(", out); emit_operand(e, cbase, p[4]); fputs(", T_STRING) ? V_TRUE : V_FALSE", out);
                check_exc = false;
                break;
            case P_ABSVECTORP:
                fputs("is_type(", out); emit_operand(e, cbase, p[4]); fputs(", T_VECTOR) ? V_TRUE : V_FALSE", out);
                check_exc = false;
                break;
            case P_FIXNUMP:
                fputs("is_fix(", out); emit_operand(e, cbase, p[4]); fputs(") ? V_TRUE : V_FALSE", out);
                check_exc = false;
                break;
            case P_SYMBOLP:
                fputs("is_symbol(", out); emit_operand(e, cbase, p[4]); fputs(") ? V_TRUE : V_FALSE", out);
                check_exc = false;
                break;
            case P_BYTESP:
                fputs("is_type(", out); emit_operand(e, cbase, p[4]); fputs(", T_BYTES) ? V_TRUE : V_FALSE", out);
                check_exc = false;
                break;
            case P_PVARP:
                fputs("is_pvar(", out); emit_operand(e, cbase, p[4]); fputs(") ? V_TRUE : V_FALSE", out);
                check_exc = false;
                break;
            case P_SAMEP:
                fputs("(", out); emit_operand(e, cbase, p[4]); fputs(" == ", out);
                emit_operand(e, cbase, p[5]); fputs(") ? V_TRUE : V_FALSE", out);
                check_exc = false;
                break;
            case P_TAGGEDP:
                fputs("(is_type(", out); emit_operand(e, cbase, p[4]);
                fputs(", T_VECTOR) && hdr_size(ptr(", out); emit_operand(e, cbase, p[4]);
                fputs(")[0]) > 0 && ptr(", out); emit_operand(e, cbase, p[4]);
                fputs(")[1] == ", out); emit_operand(e, cbase, p[5]);
                fputs(") ? V_TRUE : V_FALSE", out);
                check_exc = false;
                break;
            case P_ABSVECTOR3:
                fprintf(out, "aot_absvector3(vm, fp, %zu, ", frame);
                emit_operand(e, cbase, p[4]); fputs(", ", out);
                emit_operand(e, cbase, p[5]); fputs(", ", out);
                emit_operand(e, cbase, p[6]); fputs(")", out);
                break;
            case P_GET_ADDRESS:
                fprintf(out, "aot_get_address(vm, fp, %zu, ", frame);
                emit_operand(e, cbase, p[4]); fputs(", ", out);
                emit_operand(e, cbase, p[5]); fputs(")", out);
                break;
            case P_SET_ADDRESS:
                fprintf(out, "aot_set_address(vm, fp, %zu, ", frame);
                emit_operand(e, cbase, p[4]); fputs(", ", out);
                emit_operand(e, cbase, p[5]); fputs(", ", out);
                emit_operand(e, cbase, p[6]); fputs(")", out);
                break;
            case P_STRUCT_REF:
                fprintf(out, "aot_struct_ref(vm, fp, %zu, ", frame);
                emit_operand(e, cbase, p[4]); fputs(", ", out);
                emit_operand(e, cbase, p[5]); fputs(", ", out);
                emit_operand(e, cbase, p[6]); fputs(")", out);
                break;
            case PRIM_FIELD:
                if (p[5] & OPERAND_CONST) {
                    V kv = *ra_at(&vm->program->consts, cbase + (p[5] & ~OPERAND_CONST));
                    if (is_fix(kv) && fixval(kv) >= 0) {
                        fputs("ptr(", out);
                        emit_operand(e, cbase, p[4]);
                        fprintf(out, ")[%" PRId64 "]", 1 + fixval(kv));
                        check_exc = false;
                        break;
                    }
                }
                fprintf(out, "aot_get_address(vm, fp, %zu, ", frame);
                emit_operand(e, cbase, p[4]); fputs(", ", out);
                emit_operand(e, cbase, p[5]); fputs(")", out);
                break;
            case P_VALUE:
                if (p[4] & OPERAND_CONST) {
                    V kv = *ra_at(&vm->program->consts, cbase + (p[4] & ~OPERAND_CONST));
                    if (is_symbol(kv)) {
                        int gid = vmap_get(&e->global_map, kv);
                        int sid = vmap_get(&e->sym_map, kv);
                        fprintf(out, "aot_value_gidx(vm, fp, %zu, aot_gidx[%d], aot_syms[%d])", frame, gid, sid);
                        break;
                    }
                }
                fprintf(out, "aot_prim1(vm, fp, %zu, P_VALUE, ", frame);
                emit_operand(e, cbase, p[4]); fputs(")", out);
                break;
            case P_SET:
                if (p[4] & OPERAND_CONST) {
                    V kv = *ra_at(&vm->program->consts, cbase + (p[4] & ~OPERAND_CONST));
                    if (is_symbol(kv)) {
                        int gid = vmap_get(&e->global_map, kv);
                        fprintf(out, "aot_set_gidx(vm, aot_gidx[%d], ", gid);
                        emit_operand(e, cbase, p[5]); fputs(")", out);
                        check_exc = false;
                        break;
                    }
                }
                fprintf(out, "aot_prim2(vm, fp, %zu, P_SET, ", frame);
                emit_operand(e, cbase, p[4]); fputs(", ", out);
                emit_operand(e, cbase, p[5]); fputs(")", out);
                break;
            case P_FUNCTION:
                if (p[4] & OPERAND_CONST) {
                    V kv = *ra_at(&vm->program->consts, cbase + (p[4] & ~OPERAND_CONST));
                    if (is_symbol(kv)) {
                        int sid = vmap_get(&e->sym_map, kv);
                        fprintf(out, "aot_function_cell(vm, fp, %zu, aot_cells[%d], aot_syms[%d])", frame, sid, sid);
                        break;
                    }
                }
                fprintf(out, "aot_prim1(vm, fp, %zu, P_FUNCTION, ", frame);
                emit_operand(e, cbase, p[4]); fputs(")", out);
                break;
            case P_DEREF:
                fprintf(out, "aot_deref(vm, fp, %zu, ", frame);
                emit_operand(e, cbase, p[4]); fputs(", ", out);
                emit_operand(e, cbase, p[5]); fputs(", ", out);
                emit_operand(e, cbase, p[6]); fputs(")", out);
                break;
            case P_NEWPV:
                fprintf(out, "aot_newpv(vm, fp, %zu, ", frame);
                emit_operand(e, cbase, p[4]); fputs(", ", out);
                emit_operand(e, cbase, p[5]); fputs(")", out);
                break;
            case P_GC:
                fprintf(out, "aot_gc_pvar(vm, fp, %zu, ", frame);
                emit_operand(e, cbase, p[4]); fputs(", ", out);
                emit_operand(e, cbase, p[5]); fputs(")", out);
                break;
            default:
                if (prim == P_APPLY)
                    reload_fp = true;
                fprintf(out, "aot_prim%u(vm, fp, %zu, %uu", argc, frame, prim);
                for (uint32_t k = 0; k < argc; k++) {
                    fputs(", ", out);
                    emit_operand(e, cbase, p[4 + k]);
                }
                fputs(")", out);
                break;
            }
            fputs("; ", out);
            if (reload_fp)
                fputs("fp = vm->stack + fp_off; ", out);
            if (check_exc) {
                fputs("if (AOT_UNLIKELY(r == V_CLEARED)) ", out);
                emit_exc_action(out, has_handlers);
                fputc(' ', out);
            }
            fprintf(out, "fp[%u] = r; }\n", d);
            break;
        }
        /* ---- Raw float, word, fixnum and vector instructions ---- */
        case OP_FLOAT_NUMBER:
            fprintf(out, "    if (AOT_UNLIKELY(!aot_to_double(vm, fp, %zu, ", frame);
            emit_operand(e, cbase, p[2]);
            fprintf(out, ", &fr[%u]))) ", p[1]);
            emit_exc_action(out, has_handlers);
            fputc('\n', out);
            break;
        case OP_FLOAT_BOX:
            fprintf(out, "    { V r = aot_float_box(vm, fp, %zu, fr[%u]); if (AOT_UNLIKELY(r == V_CLEARED)) ",
                    frame, p[2]);
            emit_exc_action(out, has_handlers);
            fprintf(out, " fp[%u] = r; }\n", p[1]);
            break;
        case OP_FLOAT_MOVE: fprintf(out, "    fr[%u] = fr[%u];\n", p[1], p[2]); break;
        case OP_FLOAT_NEG:  fprintf(out, "    fr[%u] = -fr[%u];\n", p[1], p[2]); break;
        case OP_FLOAT_ABS:  fprintf(out, "    fr[%u] = fabs(fr[%u]);\n", p[1], p[2]); break;
        case OP_FLOAT_SQRT: fprintf(out, "    fr[%u] = sqrt(fr[%u]);\n", p[1], p[2]); break;
        case OP_FLOAT_ADD:  fprintf(out, "    fr[%u] = fr[%u] + fr[%u];\n", p[1], p[2], p[3]); break;
        case OP_FLOAT_SUB:  fprintf(out, "    fr[%u] = fr[%u] - fr[%u];\n", p[1], p[2], p[3]); break;
        case OP_FLOAT_MUL:  fprintf(out, "    fr[%u] = fr[%u] * fr[%u];\n", p[1], p[2], p[3]); break;
        case OP_FLOAT_DIV:  fprintf(out, "    fr[%u] = fr[%u] / fr[%u];\n", p[1], p[2], p[3]); break;
        case OP_FLOAT_DIVIDE:
            fprintf(out, "    if (AOT_UNLIKELY(fr[%u] == 0.0)) { aot_divide_zero(vm, fp, %zu); ", p[3], frame);
            emit_exc_action(out, has_handlers);
            fprintf(out, " } fr[%u] = fr[%u] / fr[%u];\n", p[1], p[2], p[3]);
            break;
        case OP_FLOAT_UNLESS_LT: fprintf(out, "    if (!(fr[%u] < fr[%u])) goto L_%u;\n", p[1], p[2], p[3]); break;
        case OP_FLOAT_UNLESS_GT: fprintf(out, "    if (!(fr[%u] > fr[%u])) goto L_%u;\n", p[1], p[2], p[3]); break;
        case OP_FLOAT_UNLESS_LE: fprintf(out, "    if (!(fr[%u] <= fr[%u])) goto L_%u;\n", p[1], p[2], p[3]); break;
        case OP_FLOAT_UNLESS_GE: fprintf(out, "    if (!(fr[%u] >= fr[%u])) goto L_%u;\n", p[1], p[2], p[3]); break;
        case OP_FLOAT_UNLESS_EQ: fprintf(out, "    if (!(fr[%u] == fr[%u])) goto L_%u;\n", p[1], p[2], p[3]); break;
        case OP_FLOAT_LOAD:
        case OP_FLOAT_STORE: {
            bool store = op == OP_FLOAT_STORE;
            fputs("    { V mem = ", out); emit_operand(e, cbase, p[4]);
            fputs(", idx = ", out); emit_operand(e, cbase, p[5]);
            fprintf(out, "; if (AOT_UNLIKELY(!is_fix(idx))) { aot_prim2(vm, fp, %zu, %u, mem, idx); ",
                    frame, store ? P_SET_F64 : P_F64);
            emit_exc_action(out, has_handlers);
            fprintf(out, " } char *at = aot_mem_addr(vm, fp, %zu, mem, fixval(idx), 8, 0, %s); "
                         "if (AOT_UNLIKELY(!at)) ",
                    frame, store ? "true" : "false");
            emit_exc_action(out, has_handlers);
            if (store)
                fprintf(out, " memcpy(at, &fr[%u], 8); }\n", p[1]);
            else
                fprintf(out, " memcpy(&fr[%u], at, 8); }\n", p[1]);
            break;
        }
        case OP_FLOAT_LOAD_AT:
        case OP_FLOAT_LOAD_INDEX: {
            unsigned shift = op == OP_FLOAT_LOAD_INDEX ? 3u : 0u;
            fprintf(out, "    { char *at = aot_mem_addr(vm, fp, %zu, ", frame);
            emit_operand(e, cbase, p[2]);
            fputs(", (int64_t)", out);
            emit_word_operand(e, cbase, p[3]);
            fprintf(out, ", 8, %u, false); if (AOT_UNLIKELY(!at)) ", shift);
            emit_exc_action(out, has_handlers);
            fprintf(out, " memcpy(&fr[%u], at, 8); }\n", p[1]);
            break;
        }
        case OP_FLOAT_STORE_AT:
        case OP_FLOAT_STORE_INDEX: {
            unsigned shift = op == OP_FLOAT_STORE_INDEX ? 3u : 0u;
            fprintf(out, "    { char *at = aot_mem_addr(vm, fp, %zu, ", frame);
            emit_operand(e, cbase, p[1]);
            fputs(", (int64_t)", out);
            emit_word_operand(e, cbase, p[2]);
            fprintf(out, ", 8, %u, true); if (AOT_UNLIKELY(!at)) ", shift);
            emit_exc_action(out, has_handlers);
            fprintf(out, " memcpy(at, &fr[%u], 8); }\n", p[3]);
            break;
        }
        case OP_FLOAT_FROM_WORD:
            fprintf(out, "    fr[%u] = (double)(int64_t)", p[1]);
            emit_word_operand(e, cbase, p[2]);
            fputs(";\n", out);
            break;
        case OP_WORD_FROM_FLOAT:
            fprintf(out, "    wr[%u] = (uint64_t)(int64_t)fr[%u];\n", p[1], p[2]);
            break;
        case OP_FIX_FROM_FLOAT:
            fprintf(out, "    if (AOT_UNLIKELY(!(fr[%u] >= -0x1p61 && fr[%u] < 0x1p61))) { aot_overflow(vm, fp, %zu); ",
                    p[2], p[2], frame);
            emit_exc_action(out, has_handlers);
            fprintf(out, " } wr[%u] = (uint64_t)(int64_t)fr[%u];\n", p[1], p[2]);
            break;
        case OP_WORD_NUMBER:
            fprintf(out, "    if (AOT_UNLIKELY(!aot_to_word(vm, fp, %zu, ", frame);
            emit_operand(e, cbase, p[2]);
            fprintf(out, ", &wr[%u]))) ", p[1]);
            emit_exc_action(out, has_handlers);
            fputc('\n', out);
            break;
        case OP_WORD_BOX:
            fputs("    { int64_t w = (int64_t)", out);
            emit_word_operand(e, cbase, p[2]);
            fprintf(out, "; if (AOT_UNLIKELY(!fix_fits(w))) { aot_too_big(vm, fp, %zu, w); ", frame);
            emit_exc_action(out, has_handlers);
            fprintf(out, " } fp[%u] = fix(w); }\n", p[1]);
            break;
        case OP_WORD_MOVE:
            fprintf(out, "    wr[%u] = ", p[1]);
            emit_word_operand(e, cbase, p[2]);
            fputs(";\n", out);
            break;
        case OP_WORD_ADD: case OP_WORD_SUB: case OP_WORD_MUL:
        case OP_WORD_AND: case OP_WORD_OR: case OP_WORD_XOR: {
            static const char *const ops[] = {"+", "-", "*", "&", "|", "^"};
            fprintf(out, "    wr[%u] = ", p[1]);
            emit_word_operand(e, cbase, p[2]);
            fprintf(out, " %s ", ops[op - OP_WORD_ADD]);
            emit_word_operand(e, cbase, p[3]);
            fputs(";\n", out);
            break;
        }
        case OP_WORD_SHL:
            fprintf(out, "    wr[%u] = ", p[1]);
            emit_word_operand(e, cbase, p[2]);
            fputs(" << (", out);
            emit_word_operand(e, cbase, p[3]);
            fputs(" & 63u);\n", out);
            break;
        case OP_WORD_SHR:
            fprintf(out, "    wr[%u] = ", p[1]);
            emit_word_operand(e, cbase, p[2]);
            fputs(" >> (", out);
            emit_word_operand(e, cbase, p[3]);
            fputs(" & 63u);\n", out);
            break;
        case OP_WORD_SAR:
            fprintf(out, "    wr[%u] = (uint64_t)((int64_t)", p[1]);
            emit_word_operand(e, cbase, p[2]);
            fputs(" >> (", out);
            emit_word_operand(e, cbase, p[3]);
            fputs(" & 63u));\n", out);
            break;
        case OP_WORD_ROTL:
            fprintf(out, "    wr[%u] = aot_rotl64(", p[1]);
            emit_word_operand(e, cbase, p[2]); fputs(", ", out);
            emit_word_operand(e, cbase, p[3]); fputs(");\n", out);
            break;
        case OP_WORD_ROTR:
            fprintf(out, "    wr[%u] = aot_rotr64(", p[1]);
            emit_word_operand(e, cbase, p[2]); fputs(", ", out);
            emit_word_operand(e, cbase, p[3]); fputs(");\n", out);
            break;
        case OP_WORD_CTZ:
            fprintf(out, "    wr[%u] = aot_ctz64(", p[1]);
            emit_word_operand(e, cbase, p[2]); fputs(");\n", out);
            break;
        case OP_WORD_CLZ:
            fprintf(out, "    wr[%u] = aot_clz64(", p[1]);
            emit_word_operand(e, cbase, p[2]); fputs(");\n", out);
            break;
        case OP_WORD_UNLESS_LT: case OP_WORD_UNLESS_GT: case OP_WORD_UNLESS_LE:
        case OP_WORD_UNLESS_GE: case OP_WORD_UNLESS_EQ:
        case OP_WORD_UNLESS_ULT: case OP_WORD_UNLESS_UGT: case OP_WORD_UNLESS_ULE:
        case OP_WORD_UNLESS_UGE: {
            bool uns = op >= OP_WORD_UNLESS_ULT;
            static const char *const cmps[] = {"<", ">", "<=", ">=", "==", "<", ">", "<=", ">="};
            fprintf(out, "    if (!((%s)", uns ? "uint64_t" : "int64_t");
            emit_word_operand(e, cbase, p[1]);
            fprintf(out, " %s (%s)", cmps[op - OP_WORD_UNLESS_LT], uns ? "uint64_t" : "int64_t");
            emit_word_operand(e, cbase, p[2]);
            fprintf(out, ")) goto L_%u;\n", p[3]);
            break;
        }
        case OP_WORD_LOAD8: case OP_WORD_LOAD16: case OP_WORD_LOAD32:
        case OP_WORD_LOAD_S32: case OP_WORD_LOAD64: case OP_WORD_LOAD_INDEX: {
            size_t width = op == OP_WORD_LOAD8 ? 1 : op == OP_WORD_LOAD16 ? 2 :
                           (op == OP_WORD_LOAD32 || op == OP_WORD_LOAD_S32) ? 4 : 8;
            unsigned shift = op == OP_WORD_LOAD_INDEX ? 3u : 0u;
            fprintf(out, "    { char *at = aot_mem_addr(vm, fp, %zu, ", frame);
            emit_operand(e, cbase, p[2]);
            fputs(", (int64_t)", out);
            emit_word_operand(e, cbase, p[3]);
            fprintf(out, ", %zu, %u, false); if (AOT_UNLIKELY(!at)) ", width, shift);
            emit_exc_action(out, has_handlers);
            if (op == OP_WORD_LOAD8)
                fprintf(out, " uint8_t v; memcpy(&v, at, 1); wr[%u] = v; }\n", p[1]);
            else if (op == OP_WORD_LOAD16)
                fprintf(out, " uint16_t v; memcpy(&v, at, 2); wr[%u] = v; }\n", p[1]);
            else if (op == OP_WORD_LOAD32)
                fprintf(out, " uint32_t v; memcpy(&v, at, 4); wr[%u] = v; }\n", p[1]);
            else if (op == OP_WORD_LOAD_S32)
                fprintf(out, " int32_t v; memcpy(&v, at, 4); wr[%u] = (uint64_t)(int64_t)v; }\n", p[1]);
            else
                fprintf(out, " uint64_t v; memcpy(&v, at, 8); wr[%u] = v; }\n", p[1]);
            break;
        }
        case OP_WORD_STORE8: case OP_WORD_STORE16: case OP_WORD_STORE32:
        case OP_WORD_STORE64: case OP_WORD_STORE_INDEX: {
            size_t width = op == OP_WORD_STORE8 ? 1 : op == OP_WORD_STORE16 ? 2 :
                           op == OP_WORD_STORE32 ? 4 : 8;
            unsigned shift = op == OP_WORD_STORE_INDEX ? 3u : 0u;
            fprintf(out, "    { char *at = aot_mem_addr(vm, fp, %zu, ", frame);
            emit_operand(e, cbase, p[1]);
            fputs(", (int64_t)", out);
            emit_word_operand(e, cbase, p[2]);
            fprintf(out, ", %zu, %u, true); if (AOT_UNLIKELY(!at)) ", width, shift);
            emit_exc_action(out, has_handlers);
            fputs(" uint64_t v = ", out);
            emit_word_operand(e, cbase, p[3]);
            fprintf(out, "; memcpy(at, &v, %zu); }\n", width);
            break;
        }
        case OP_FIX_STORE8: case OP_FIX_STORE16: case OP_FIX_STORE32: case OP_FIX_STORE_S32: {
            size_t width = op == OP_FIX_STORE8 ? 1 : op == OP_FIX_STORE16 ? 2 : 4;
            fprintf(out, "    { char *at = aot_mem_addr(vm, fp, %zu, ", frame);
            emit_operand(e, cbase, p[1]);
            fputs(", (int64_t)", out);
            emit_word_operand(e, cbase, p[2]);
            fprintf(out, ", %zu, 0, true); if (AOT_UNLIKELY(!at)) ", width);
            emit_exc_action(out, has_handlers);
            fputs(" uint64_t v = ", out);
            emit_word_operand(e, cbase, p[3]);
            if (op == OP_FIX_STORE_S32)
                fprintf(out, "; if (AOT_UNLIKELY((uint64_t)((int64_t)v + (INT64_C(1) << 31)) > UINT32_MAX)) { aot_not_fit(vm, fp, %zu, (int64_t)v); ", frame);
            else
                fprintf(out, "; if (AOT_UNLIKELY(v > UINT64_C(0x%" PRIx64 "))) { aot_not_fit(vm, fp, %zu, (int64_t)v); ",
                        ((uint64_t)1 << (8 * width)) - 1, frame);
            emit_exc_action(out, has_handlers);
            fprintf(out, " } memcpy(at, &v, %zu); }\n", width);
            break;
        }
        case OP_FIX_ADD: case OP_FIX_SUB: case OP_FIX_MUL: {
            const char *fn = op == OP_FIX_ADD ? "__builtin_add_overflow"
                           : op == OP_FIX_SUB ? "__builtin_sub_overflow" : "__builtin_mul_overflow";
            fprintf(out, "    { int64_t r; if (AOT_UNLIKELY(%s((int64_t)", fn);
            emit_word_operand(e, cbase, p[2]);
            fputs(", (int64_t)", out);
            emit_word_operand(e, cbase, p[3]);
            fprintf(out, ", &r) || !fix_fits(r))) { aot_overflow(vm, fp, %zu); ", frame);
            emit_exc_action(out, has_handlers);
            fprintf(out, " } wr[%u] = (uint64_t)r; }\n", p[1]);
            break;
        }
        case OP_FIX_SHL:
        case OP_FIX_SAR:
            fputs("    { uint64_t cnt = ", out);
            emit_word_operand(e, cbase, p[3]);
            fprintf(out, "; if (AOT_UNLIKELY(cnt > 63u)) { aot_bad_shift(vm, fp, %zu, (int64_t)cnt); ", frame);
            emit_exc_action(out, has_handlers);
            if (op == OP_FIX_SHL) {
                fprintf(out, " } uint64_t t = (");
                emit_word_operand(e, cbase, p[2]);
                fprintf(out, " << cnt) << 2; wr[%u] = (uint64_t)((int64_t)t >> 2); }\n", p[1]);
            } else {
                fprintf(out, " } wr[%u] = (uint64_t)((int64_t)", p[1]);
                emit_word_operand(e, cbase, p[2]);
                fputs(" >> cnt); }\n", out);
            }
            break;
        case OP_FIX_CLZ:
            fprintf(out, "    wr[%u] = aot_fix_clz(", p[1]);
            emit_word_operand(e, cbase, p[2]); fputs(");\n", out);
            break;
        case OP_FIX_CTZ:
            fprintf(out, "    wr[%u] = aot_fix_ctz(", p[1]);
            emit_word_operand(e, cbase, p[2]); fputs(");\n", out);
            break;
        case OP_FIX_POPCOUNT:
            fprintf(out, "    wr[%u] = aot_fix_popcount(", p[1]);
            emit_word_operand(e, cbase, p[2]); fputs(");\n", out);
            break;
        case OP_FIX_BSWAP32:
            fputs("    { uint64_t v = ", out);
            emit_word_operand(e, cbase, p[2]);
            fprintf(out, "; if (AOT_UNLIKELY(v > UINT32_MAX)) { aot_bswap_fit(vm, fp, %zu, (int64_t)v); ", frame);
            emit_exc_action(out, has_handlers);
            fprintf(out, " } wr[%u] = aot_bswap32((uint32_t)v); }\n", p[1]);
            break;
        case OP_VEC_LOAD:
            fprintf(out, "    { char *at = aot_mem_addr(vm, fp, %zu, ", frame);
            emit_operand(e, cbase, p[2]);
            fputs(", (int64_t)", out);
            emit_word_operand(e, cbase, p[3]);
            fputs(", 16, 0, false); if (AOT_UNLIKELY(!at)) ", out);
            emit_exc_action(out, has_handlers);
            fprintf(out, " memcpy(vr[%u], at, 16); }\n", p[1]);
            break;
        case OP_VEC_STORE:
            fprintf(out, "    { char *at = aot_mem_addr(vm, fp, %zu, ", frame);
            emit_operand(e, cbase, p[1]);
            fputs(", (int64_t)", out);
            emit_word_operand(e, cbase, p[2]);
            fputs(", 16, 0, true); if (AOT_UNLIKELY(!at)) ", out);
            emit_exc_action(out, has_handlers);
            fprintf(out, " memcpy(at, vr[%u], 16); }\n", p[3]);
            break;
        case OP_VEC_SPLAT:
            fputs("    { uint8_t b = (uint8_t)", out);
            emit_word_operand(e, cbase, p[2]);
            fprintf(out, "; memset(vr[%u], b, 16); }\n", p[1]);
            break;
        case OP_VEC_MOVE:
            fprintf(out, "    memcpy(vr[%u], vr[%u], 16);\n", p[1], p[2]);
            break;
        case OP_VEC_EQ:
            fprintf(out, "    for (int k = 0; k < 16; k++) vr[%u][k] = vr[%u][k] == vr[%u][k] ? 0xFF : 0;\n",
                    p[1], p[2], p[3]);
            break;
        case OP_VEC_AND:
            fprintf(out, "    for (int k = 0; k < 16; k++) vr[%u][k] = vr[%u][k] & vr[%u][k];\n", p[1], p[2], p[3]);
            break;
        case OP_VEC_OR:
            fprintf(out, "    for (int k = 0; k < 16; k++) vr[%u][k] = vr[%u][k] | vr[%u][k];\n", p[1], p[2], p[3]);
            break;
        case OP_VEC_XOR:
            fprintf(out, "    for (int k = 0; k < 16; k++) vr[%u][k] = vr[%u][k] ^ vr[%u][k];\n", p[1], p[2], p[3]);
            break;
        case OP_VEC_ANDNOT:
            fprintf(out, "    for (int k = 0; k < 16; k++) vr[%u][k] = vr[%u][k] & (uint8_t)~vr[%u][k];\n",
                    p[1], p[2], p[3]);
            break;
        case OP_VEC_ADD:
            fprintf(out, "    for (int k = 0; k < 16; k++) vr[%u][k] = (uint8_t)(vr[%u][k] + vr[%u][k]);\n",
                    p[1], p[2], p[3]);
            break;
        case OP_VEC_SUB:
            fprintf(out, "    for (int k = 0; k < 16; k++) vr[%u][k] = (uint8_t)(vr[%u][k] - vr[%u][k]);\n",
                    p[1], p[2], p[3]);
            break;
        case OP_VEC_MAX:
            fprintf(out, "    for (int k = 0; k < 16; k++) vr[%u][k] = vr[%u][k] > vr[%u][k] ? vr[%u][k] : vr[%u][k];\n",
                    p[1], p[2], p[3], p[2], p[3]);
            break;
        case OP_VEC_MIN:
            fprintf(out, "    for (int k = 0; k < 16; k++) vr[%u][k] = vr[%u][k] < vr[%u][k] ? vr[%u][k] : vr[%u][k];\n",
                    p[1], p[2], p[3], p[2], p[3]);
            break;
        case OP_VEC_SHR:
            fputs("    { unsigned sh = (unsigned)(", out);
            emit_word_operand(e, cbase, p[3]);
            fprintf(out, " & 7u); for (int k = 0; k < 16; k++) vr[%u][k] = vr[%u][k] >> sh; }\n", p[1], p[2]);
            break;
        case OP_VEC_LOOKUP:
            fprintf(out, "    { uint8_t tmp[16]; for (int k = 0; k < 16; k++) tmp[k] = vr[%u][k] < 16 ? vr[%u][vr[%u][k]] : 0; memcpy(vr[%u], tmp, 16); }\n",
                    p[3], p[2], p[3], p[1]);
            break;
        case OP_VEC_MASK:
            fprintf(out, "    { uint64_t m = 0; for (int k = 0; k < 16; k++) m |= (uint64_t)(vr[%u][k] >> 7) << k; wr[%u] = m; }\n",
                    p[2], p[1]);
            break;
        case OP_FLOAT_CALL1:
        case OP_FLOAT_CALL2:
        case OP_FLOAT_CALL3: {
            int sid = vmap_get(&e->sym_map, cell_symbol(vm, p[2]));
            fprintf(out, "    { aot_float_call_err(vm, fp, %zu, *cell_function(vm, aot_cells[%d])); ", frame, sid);
            emit_exc_action(out, has_handlers);
            fputs(" }\n", out);
            break;
        }
        default:
            fprintf(stderr, "aot-emit: unhandled opcode %u\n", op);
            exit(1);
        }
    }

    if (has_handlers) {
        fputs("aot_exc:\n", out);
        fputs("    if (h_sp == 0) return V_CLEARED;\n", out);
        fputs("    vm->nhandlers--;\n", out);
        fputs("    fp = vm->stack + fp_off;\n", out);
        fputs("    switch (h_lbl[--h_sp]) {\n", out);
        for (int c = 0; c < n_catch; c++)
            fprintf(out, "    case %d: goto L_%u;\n", c, catch_labels[c]);
        fputs("    default: return V_CLEARED;\n", out);
        fputs("    }\n", out);
    }

    fputs("}\n\n", out);

    free(label_pos);
    free(catch_id_for_label);
    free(catch_labels);
    free(words);
}

/* ---- Whole-program C output ---- */

static void emit_program(Emit *e)
{
    FILE *out = e->out;
    fputs("/* Generated by Shen/JIT AOT compiler (aot-emit). */\n", out);
    fputs("#include \"aot/rt.h\"\n\n", out);

    fprintf(out, "static V aot_syms[%zu];\n", e->nsyms ? e->nsyms : 1);
    fprintf(out, "static size_t aot_cells[%zu];\n", e->nsyms ? e->nsyms : 1);
    if (e->nconsts)
        fprintf(out, "static V aot_consts[%zu];\n", e->nconsts);
    fprintf(out, "static V aot_codes[%zu];\n", e->ncodes ? e->ncodes : 1);
    fprintf(out, "static V aot_procs[%zu];\n", e->ncodes ? e->ncodes : 1);
    if (e->nglobals)
        fprintf(out, "static size_t aot_gidx[%zu];\n", e->nglobals);
    fputc('\n', out);

    for (size_t i = 0; i < e->ncodes; i++)
        fprintf(out, "static AOT_CC V aot_fn_%zu(VM *vm, V *fp, size_t count);\n", i);
    fputc('\n', out);

    for (size_t i = 0; i < e->ncodes; i++)
        emit_code_function(e, (int)i);

    /* aot_init */
    fputs("bool aot_init(VM *vm)\n{\n", out);

    /* 1. Intern & publish all symbols first. */
    for (size_t i = 0; i < e->nsyms; i++) {
        V name = ptr(e->syms[i])[SYM_NAME];
        fprintf(out, "    if ((aot_syms[%zu] = aot_prog_symbol(vm, ", i);
        emit_c_bytes(out, string_bytes(name), string_length(name));
        fprintf(out, ", %zu)) == V_CLEARED) return false;\n", string_length(name));
        fprintf(out, "    aot_cells[%zu] = symbol_cell(aot_syms[%zu]);\n", i, i);
    }

    /* 2. Pre-allocate global slots for constant-name value/set sites. */
    for (size_t i = 0; i < e->nglobals; i++) {
        fprintf(out, "    if ((aot_gidx[%zu] = aot_prog_global(vm, aot_syms[%d])) == 0) return false;\n",
                i, e->global_syms[i]);
    }

    /* 3. Build T_CODE and 0-capture T_CLOSURE objects in program space. */
    for (size_t i = 0; i < e->ncodes; i++) {
        uint64_t *cp = ptr(e->codes[i]);
        fprintf(out, "    if ((aot_codes[%zu] = aot_prog_code(vm, aot_fn_%zu, ", i, i);
        emit_value_expr(e, cp[CODE_NAME]);
        fprintf(out, ", UINT64_C(0x%" PRIx64 "), %zu)) == V_CLEARED) return false;\n",
                (uint64_t)cp[CODE_ARITY], (size_t)cp[CODE_FRAME]);
        if (e->code_needs_proc[i]) {
            fprintf(out, "    if ((aot_procs[%zu] = aot_prog_closure0(vm, aot_fn_%zu, aot_codes[%zu])) == V_CLEARED) return false;\n",
                    i, i, i);
        }
    }

    /* 4. Build non-immediate constants in program space (topological order). */
    for (size_t i = 0; i < e->nconsts; i++) {
        V v = e->consts[i];
        if (is_type(v, T_STRING)) {
            fprintf(out, "    if ((aot_consts[%zu] = aot_prog_string(vm, ", i);
            emit_c_bytes(out, string_bytes(v), string_length(v));
            fprintf(out, ", %zu)) == V_CLEARED) return false;\n", string_length(v));
        } else if (is_type(v, T_BYTES)) {
            fprintf(out, "    if ((aot_consts[%zu] = aot_prog_bytes(vm, ", i);
            emit_c_bytes(out, string_bytes(v), string_length(v));
            fprintf(out, ", %zu)) == V_CLEARED) return false;\n", string_length(v));
        } else if (is_type(v, T_FLOAT)) {
            double d = float_value(v);
            uint64_t bits;
            memcpy(&bits, &d, sizeof bits);
            fprintf(out, "    { double d; uint64_t b = UINT64_C(0x%" PRIx64 "); memcpy(&d, &b, 8); "
                         "if ((aot_consts[%zu] = aot_prog_float(vm, d)) == V_CLEARED) return false; }\n",
                    bits, i);
        } else if (is_pair(v)) {
            fprintf(out, "    if ((aot_consts[%zu] = aot_prog_pair(vm, ", i);
            emit_value_expr(e, ptr(v)[0]);
            fputs(", ", out);
            emit_value_expr(e, ptr(v)[1]);
            fputs(")) == V_CLEARED) return false;\n", out);
        } else if (is_type(v, T_VECTOR)) {
            size_t n = (size_t)hdr_size(ptr(v)[0]);
            fprintf(out, "    if ((aot_consts[%zu] = aot_prog_vector(vm, %zu)) == V_CLEARED) return false;\n", i, n);
            for (size_t k = 0; k < n; k++) {
                V elem = ptr(v)[1 + k];
                if (elem != V_NIL) {
                    fprintf(out, "    ptr(aot_consts[%zu])[%zu] = ", i, 1 + k);
                    emit_value_expr(e, elem);
                    fputs(";\n", out);
                }
            }
        }
    }

    /* 5. Install top-level definitions and seal sealed names. */
    for (size_t i = 0; i < e->ndefs; i++) {
        fprintf(out, "    aot_define(vm, aot_syms[%d], aot_procs[%d], %s);\n",
                e->defs[i].sym_id, e->defs[i].code_id, e->defs[i].sealed ? "true" : "false");
    }

    fputs("    return true;\n}\n\n", out);

    /* aot_entry */
    fputs("V aot_entry(VM *vm)\n{\n", out);
    if (e->entry_code_id >= 0)
        fprintf(out, "    (void)vm;\n    return aot_procs[%d];\n", e->entry_code_id);
    else if (e->entry_sym_id >= 0)
        fprintf(out, "    return *cell_function(vm, aot_cells[%d]);\n", e->entry_sym_id);
    else
        fputs("    (void)vm;\n    return V_NIL;\n", out);
    fputs("}\n", out);
}

/* ---- File reading & CLI ---- */

static char *read_file_all(const char *path, size_t *out_len)
{
    FILE *f = fopen(path, "rb");
    if (!f) {
        fprintf(stderr, "aot-emit: cannot open %s\n", path);
        exit(1);
    }
    if (fseek(f, 0, SEEK_END) != 0) {
        fprintf(stderr, "aot-emit: cannot seek %s\n", path);
        exit(1);
    }
    long sz = ftell(f);
    if (sz < 0) {
        fprintf(stderr, "aot-emit: cannot stat %s\n", path);
        exit(1);
    }
    rewind(f);
    char *buf = malloc((size_t)sz + 1);
    if (!buf) {
        fprintf(stderr, "aot-emit: out of memory\n");
        exit(1);
    }
    size_t got = fread(buf, 1, (size_t)sz, f);
    fclose(f);
    buf[got] = '\0';
    *out_len = got;
    return buf;
}

typedef struct {
    const char *path;
    bool sealed;
} InputFile;

int main(int argc, char **argv)
{
    InputFile inputs[256];
    size_t ninputs = 0;
    const char *out_path = NULL;
    const char *entry_name = NULL;

    for (int i = 1; i < argc; i++) {
        if (strcmp(argv[i], "--sealed") == 0 && i + 1 < argc) {
            if (ninputs == 256) {
                fprintf(stderr, "aot-emit: at most 256 inputs\n");
                return 2;
            }
            inputs[ninputs++] = (InputFile){argv[++i], true};
        } else if (strcmp(argv[i], "--open") == 0 && i + 1 < argc) {
            if (ninputs == 256) {
                fprintf(stderr, "aot-emit: at most 256 inputs\n");
                return 2;
            }
            inputs[ninputs++] = (InputFile){argv[++i], false};
        } else if (strcmp(argv[i], "--entry") == 0 && i + 1 < argc) {
            entry_name = argv[++i];
        } else if (strcmp(argv[i], "--deep-calls") == 0) {
            deep_calls = true;
        } else if (strcmp(argv[i], "-o") == 0 && i + 1 < argc) {
            out_path = argv[++i];
        } else {
            fprintf(stderr, "usage: aot-emit [--sealed FILE.sbc]... [--open FILE.sbc]... [--entry NAME] [--deep-calls] -o OUT.c\n");
            return 2;
        }
    }
    if (ninputs == 0 || !out_path) {
        fprintf(stderr, "usage: aot-emit [--sealed FILE.sbc]... [--open FILE.sbc]... [--entry NAME] [--deep-calls] -o OUT.c\n");
        return 2;
    }

    /* Concatenate sealed files first, then open files, so load_stage0_sealed
       seals exactly the sealed range while resolving cross-file forward calls. */
    size_t sealed_len = 0, total_len = 0;
    char **parts = malloc(ninputs * sizeof(char *));
    size_t *lens = malloc(ninputs * sizeof(size_t));
    if (!parts || !lens)
        return 1;
    for (size_t i = 0; i < ninputs; i++) {
        parts[i] = read_file_all(inputs[i].path, &lens[i]);
        total_len += lens[i] + 1;
        if (inputs[i].sealed)
            sealed_len += lens[i] + 1;
    }
    char *combined = malloc(total_len + 1);
    if (!combined)
        return 1;
    size_t pos = 0;
    for (size_t i = 0; i < ninputs; i++) {
        if (inputs[i].sealed) {
            memcpy(combined + pos, parts[i], lens[i]);
            pos += lens[i];
            combined[pos++] = '\n';
        }
    }
    for (size_t i = 0; i < ninputs; i++) {
        if (!inputs[i].sealed) {
            memcpy(combined + pos, parts[i], lens[i]);
            pos += lens[i];
            combined[pos++] = '\n';
        }
    }
    combined[pos] = '\0';
    for (size_t i = 0; i < ninputs; i++)
        free(parts[i]);
    free(parts);
    free(lens);

    VM *vm = vm_create(1 << 20, 1 << 14);
    if (!vm) {
        fprintf(stderr, "aot-emit: cannot create VM\n");
        return 1;
    }
    LoadStats stats = {0};
    const char *err = NULL;
    if (!load_stage0_sealed(vm, combined, pos, sealed_len, &stats, &err)) {
        fprintf(stderr, "aot-emit: load failed: %s\n", err ? err : "unknown error");
        vm_destroy(vm);
        free(combined);
        return 1;
    }
    free(combined);

    FILE *out = fopen(out_path, "wb");
    if (!out) {
        fprintf(stderr, "aot-emit: cannot write %s\n", out_path);
        vm_destroy(vm);
        return 1;
    }

    Emit e = {0};
    e.vm = vm;
    e.out = out;
    e.entry_sym_id = -1;
    e.entry_code_id = -1;
    vmap_init(&e.sym_map, 1024);
    vmap_init(&e.code_map, 1024);
    vmap_init(&e.const_map, 1024);
    vmap_init(&e.global_map, 256);

    /* Collect all defined top-level functions. */
    size_t ncells = vm->program->cells.count / 2;
    for (size_t c = 0; c < ncells; c++) {
        V fn = *cell_function(vm, c);
        if (!is_proc(fn) || hdr_type(ptr(fn)[0]) != T_CLOSURE)
            continue;
        V sym = cell_symbol(vm, c);
        if (!is_symbol(sym))
            continue;
        int sid = intern_sym_id(&e, sym);
        int cid = visit_code(&e, ptr(fn)[CLO_CODE], true);
        if (e.ndefs == e.defs_cap) {
            e.defs = grow_array(e.defs, &e.defs_cap, e.ndefs, sizeof(DefEntry), 256);
            if (!e.defs) {
                fprintf(stderr, "aot-emit: out of memory\n");
                return 1;
            }
        }
        e.defs[e.ndefs++] = (DefEntry){sid, cid, symbol_sealed(sym)};
    }

    if (entry_name) {
        V esym = symbol_find(vm, entry_name, strlen(entry_name));
        if (esym == V_CLEARED) {
            fprintf(stderr, "aot-emit: entry function '%s' not found\n", entry_name);
            fclose(out);
            vm_destroy(vm);
            return 1;
        }
        e.entry_sym_id = intern_sym_id(&e, esym);
        V fn = *cell_function(vm, symbol_cell(esym));
        if (is_proc(fn) && hdr_type(ptr(fn)[0]) == T_CLOSURE)
            e.entry_code_id = visit_code(&e, ptr(fn)[CLO_CODE], true);
    }

    emit_program(&e);
    fclose(out);

    fprintf(stderr, "aot-emit: %zu defuns, %zu functions, %zu symbols, %zu constants, %zu globals -> %s\n",
            e.ndefs, e.ncodes, e.nsyms, e.nconsts, e.nglobals, out_path);

    vmap_free(&e.sym_map);
    vmap_free(&e.code_map);
    vmap_free(&e.const_map);
    vmap_free(&e.global_map);
    free(e.syms);
    free(e.codes);
    free(e.code_needs_proc);
    free(e.consts);
    free(e.global_syms);
    free(e.defs);
    vm_destroy(vm);
    return 0;
}
