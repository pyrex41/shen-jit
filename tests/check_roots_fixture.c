/* Cases for tools/check-roots.shen: it must flag exactly the functions named bad_*. Parsed, not compiled. */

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
