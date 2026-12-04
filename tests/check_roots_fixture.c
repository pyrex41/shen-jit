/* Cases for tools/check-roots.shen: it must flag exactly the functions named bad_*, and skip exactly those
   named skip_*. Parsed, not compiled. */

#define SPECIAL(n) ((V)(n))
#define V_NIL SPECIAL(0)

bool vm_collect(VM *vm, size_t words) { return true; }
uint64_t *vm_alloc(VM *vm, size_t words) { vm_collect(vm, words); return 0; }
V make_pair(VM *vm, V head, V tail)
{
    vm_root(vm, &head);
    vm_root(vm, &tail);
    uint64_t *p = vm_alloc(vm, 2);
    vm_unroot(vm, 2);
    p[0] = head;
    p[1] = tail;
    return 0;
}

V bad_held(VM *vm) { V s = make_thing(vm); V t = make_pair(vm, 1, 2); use(s); return t; }
V bad_parameter(VM *vm, V x) { V t = make_pair(vm, 1, 2); use(x); return t; }
V bad_symbol(VM *vm) { V s = intern_cstr(vm, "x"); make_pair(vm, 1, 2); use(s); return 0; }
V bad_branch(VM *vm, V x) { if (c) { make_pair(vm, 1, 2); } use(x); return x; }
V bad_pointer(VM *vm, V v) { uint64_t *q = ptr(v); vm_root(vm, &v); make_pair(vm, 1, 2); vm_unroot(vm, 1); return q[0]; }
V bad_switch(VM *vm, V x) { switch (k) { case 1: make_pair(vm, 1, 2); break; default: break; } use(x); return x; }
V bad_operand(VM *vm, V x) { return make_pair(vm, make_pair(vm, 1, 2), x); }
V bad_assignment(VM *vm, V x) { *slot(make_pair(vm, 1, 2)) = x; return 0; }
V bad_loop(VM *vm, V x) { for (int i = 0; i < n; i++) { use(x); make_pair(vm, 1, 2); } return 0; }
V bad_continue(VM *vm, V x) { while (c) { use(x); if (k) { make_pair(vm, 1, 2); continue; } return x; } return 0; }
V bad_do(VM *vm, V x) { do { use(x); make_pair(vm, 1, 2); } while (c); return 0; }

V good_rooted(VM *vm) { V s = make_thing(vm); vm_root(vm, &s); V t = make_pair(vm, 1, 2); vm_unroot(vm, 1); use(s); return t; }
V good_read_again(VM *vm) { V s = vm->args[0]; V t = make_pair(vm, 1, 2); s = vm->args[0]; use(s); return t; }
V good_return(VM *vm, V x) { if (!ok) { return make_pair(vm, 1, 2); } use(x); return x; }
V good_arguments(VM *vm, V x) { return make_pair(vm, x, x); }
V good_switch(VM *vm, V x) { switch (k) { case 1: return make_pair(vm, 1, 2); default: break; } use(x); return x; }
V good_conditional(VM *vm, V x) { return x == 0 ? make_pair(vm, 1, 2) : x; }
V good_constant(VM *vm) { V v = V_NIL; make_pair(vm, 1, 2); return v; }
V good_fixnum(VM *vm) { V n = fix(3); make_pair(vm, 1, 2); return n; }
V good_function_cell(VM *vm) { V f = *cell_function(vm, 3); make_pair(vm, 1, 2); return f; }
V good_ifdef(VM *vm, V x)
{
#ifdef W
    return make_pair(vm, 1, 2);
#else
    if (x)
        return x;
#endif
    return 0;
}
V good_loop_redefined(VM *vm) { for (int i = 0; i < n; i++) { V y = make_pair(vm, 1, 2); use(y); make_pair(vm, 1, 2); } return 0; }
V good_break(VM *vm, V x) { for (;;) { use(x); make_pair(vm, 1, 2); break; } return 0; }
V good_rooted_loop(VM *vm, V x) { vm_root(vm, &x); while (c) { use(x); make_pair(vm, 1, 2); } vm_unroot(vm, 1); return 0; }

/* A label is reached from the statement before it and from each goto to it, past a return. */
V bad_goto(VM *vm, V x) { if (c) { make_pair(vm, 1, 2); goto out; } use(x); return x; out: use(x); return 0; }
V bad_goto_merge(VM *vm, V x) { if (c) { make_pair(vm, 1, 2); goto out; } use(x); out: use(x); return x; }
V good_goto(VM *vm, V x) { if (c) goto out; make_pair(vm, 1, 2); return 0; out: use(x); return x; }
V skip_goto_back(VM *vm, V x) { again: use(x); make_pair(vm, 1, 2); if (c) goto again; return 0; }
V skip_goto_unreached(VM *vm, V x) { if (c) goto out; return x; { out: use(x); } return 0; }

/* Windows' calling conventions are read as spaces; a function that parses only once its #if arms are
   chosen is read under each choice of their conditions. */
static V WINAPI bad_winapi(VM *vm, V x) { make_pair(vm, 1, 2); return x; }
V bad_ifdef_chain(VM *vm, V x)
{
    if (a)
        use(x);
#ifdef W
    else if (b)
        make_pair(vm, 1, 2);
#endif
    else
        x = 0;
    return x;
}
V bad_ifdef_initializer(VM *vm, V x)
{
    struct pair p = {
#ifdef W
        1,
#else
        2,
#endif
        0};
    make_pair(vm, 1, 2);
    return x;
}
#ifdef W
static V WINAPI bad_ifdef_header(LPVOID x)
#else
static V bad_ifdef_header(V x)
#endif
{
    make_pair(0, 1, 2);
    return x;
}

/* The C API: include/shen.h's functions call through the runtime's table. */
#define SHEN_NIL ((shen_value)0x2)
#define EXPORT __attribute__((visibility("default")))
V api_cons(shen_vm *sv, shen_value head, shen_value tail) { V p = make_pair(0, head, tail); return p; }
int api_is_pair(shen_vm *sv, shen_value v) { return 0; }
static const struct shen_api api_table = {.cons = api_cons, .is_pair = api_is_pair};
static inline shen_value shen_cons(shen_vm *vm, shen_value head, shen_value tail) { return (*vm)->cons(vm, head, tail); }
static inline int shen_is_pair(shen_vm *vm, shen_value v) { return (*vm)->is_pair(vm, v); }

shen_value bad_api_held(shen_vm *vm, shen_value x) { shen_value p = shen_cons(vm, x, SHEN_NIL); shen_cons(vm, SHEN_NIL, SHEN_NIL); return p; }
int bad_api_bytes(shen_vm *vm, shen_value s) { size_t n; const char *b = shen_string_bytes(vm, s, &n); shen_cons(vm, SHEN_NIL, SHEN_NIL); return b[0]; }
shen_value bad_api_operand(shen_vm *vm, shen_value x) { return shen_cons(vm, shen_cons(vm, SHEN_NIL, SHEN_NIL), x); }
EXPORT shen_value bad_api_exported(shen_vm *vm, shen_value *args) { shen_value p = shen_cons(vm, args[0], SHEN_NIL); shen_cons(vm, SHEN_NIL, SHEN_NIL); return p; }

shen_value good_api_rooted(shen_vm *vm, shen_value x) { shen_value p = shen_cons(vm, x, SHEN_NIL); shen_root(vm, &p); shen_cons(vm, SHEN_NIL, SHEN_NIL); shen_unroot(vm, 1); return p; }
shen_value good_api_reading(shen_vm *vm, shen_value x) { shen_value p = shen_cons(vm, x, SHEN_NIL); shen_is_pair(vm, p); return p; }
shen_value good_api_constant(shen_vm *vm) { shen_value v = SHEN_NIL, n = shen_make_fixnum(3); shen_cons(vm, SHEN_NIL, SHEN_NIL); return shen_cons(vm, v, n); }
