# E-graphs and equality saturation

[lib/egraph.shen](../lib/egraph.shen) implements e-graphs and bounded equality saturation in pure
Shen: union-find with path compression, hashconsing, congruence closure, e-matching, e-class analyses,
and bottom-up cost-based extraction. Its module is `egraph`. [lib/egraph/smt.shen](../lib/egraph/smt.shen)
adds module `egraph/smt` to verify linear-integer rewrite rules via [`smt`](smt.md).

```sh
shen-jit eval -m egraph -l program.shen
```

```repl
(0-) (let Rules [(egraph.rule "mul2" [* ?x 2] [shl ?x 1])
                 (egraph.rule "div-assoc" [/ [* ?x ?y] ?z] [* ?x [/ ?y ?z]])
                 (egraph.rule "div-self" [/ ?x ?x] 1)
                 (egraph.rule "mul1" [* ?x 1] ?x)]
       (egraph.simplify [/ [* a 2] 2] Rules 20 1000 (fn egraph.ast-size)))
a
```

## Core operations

Pattern variables in rewrite rules are symbols starting with `?` (such as `?x`, `?y`).

| Function | Purpose |
| --- | --- |
| `(egraph.new)` | Create an empty e-graph |
| `(egraph.new-with MakeFn MergeFn)` | Create an e-graph with an e-class analysis lattice (`MakeFn G Enode -> Data`, `MergeFn D1 D2 -> Data`) |
| `(egraph.add G Term)` | Intern a term (atoms and `[Op Arg ...]` lists) and return its e-class ID |
| `(egraph.find G Id)` | Canonical e-class ID |
| `(egraph.union! G A B)` | Merge two e-classes |
| `(egraph.rebuild! G)` | Restore congruence closure and canonicalize the hashcons table |
| `(egraph.equiv? G A B)` | Whether `A` and `B` are in the same e-class |
| `(egraph.class-count G)`, `(egraph.node-count G)` | Counts of live e-classes and canonical e-nodes |
| `(egraph.class-nodes G Id)`, `(egraph.class-data G Id)` | Canonical e-nodes and analysis data of an e-class |

## Rewrite rules, saturation, and extraction

| Function | Purpose |
| --- | --- |
| `(egraph.rule Name Lhs Rhs)` | Unconditional rewrite `Lhs -> Rhs` |
| `(egraph.rule-if Name Lhs Rhs Guard)` | Guarded rewrite (`Guard G Subst -> boolean`) |
| `(egraph.rule-fn Name Lhs RhsFn)` | Dynamic rewrite (`RhsFn G Subst -> Term` or `none`) |
| `(egraph.ematch G Pat Id)` | All substitutions `[[?var | ClassId] ...]` matching `Pat` at `Id` |
| `(egraph.binding Sub ?x)` | The e-class a substitution binds `?x` to, as a guard or a dynamic rule reads it |
| `(egraph.saturate! G Rules MaxIters MaxNodes)` | Run bounded batch saturation; returns a `saturation-t` (`saturated?`, `reason`, `iterations`, `nodes`, `classes`) |
| `(egraph.extract G Id CostFn)` | Extract the lowest-cost finite term (`CostFn Op ChildCosts -> fixnum`) |
| `(egraph.ast-size Op ChildCosts)`, `(egraph.ast-depth Op ChildCosts)` | Built-in cost functions |
| `(egraph.simplify Term Rules MaxIters MaxNodes CostFn)` | Add, saturate, and extract in one call |

## SMT rule verification (`egraph/smt`)

Load `-m egraph/smt` (which requires `egraph` and `smt`) to check rewrite rules over linear integer
expressions (`+`, `-`, `*` with constant factor, fixnums, `?vars`):

```repl
(0-) (egraph.valid? (egraph.verify-rule (egraph.rule "dist" [* 2 [+ ?x ?y]] [+ [* 2 ?x] [* 2 ?y]])))
true

(1-) (egraph.counterexample? (egraph.verify-rule (egraph.rule "bad" [* 2 [+ ?x ?y]] [+ [* 2 ?x] ?y])))
true
```

- `(egraph.verify-rule Rule)` and `(egraph.verify-rule-under Hyps Rule)` return an `egraph.verify-result`
  checked with `egraph.valid?`, `egraph.counterexample?`, `egraph.unknown?`,
  `egraph.counterexample-model`, and `egraph.unknown-reason`.
- `(egraph.verify-rules Rules)` returns all rules in `Rules` that did not verify as valid.
- A pattern variable is the formula's variable of the same name, `?x`, and an atom `x` is a variable apart from it:
  hypotheses name them so, as in `(egraph.verify-rule-under [[= ?y 0]] Rule)`, and so does a counterexample's model.

In typed code a substitution is an `egraph.subst` and an e-node an `egraph.enode`, read through `egraph.binding` and
the `egraph.enode-` functions. An analysis's data has no type: `egraph.new-with`, `egraph.class-data` and
`egraph.rule-rhs`, which gives a dynamic rule's function, are for untyped code.
