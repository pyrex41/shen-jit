# Property-based testing

[lib/prop.shen](../lib/prop.shen) runs properties over deterministic generated inputs with edge-value
biasing and integrated choice-stream shrinking. Its module is `prop`, and it is Shen alone.
[lib/prop/smt.shen](../lib/prop/smt.shen) adds module `prop/smt` for seeding generators from linear
integer formulas via [`smt`](smt.md).

```sh
shen-jit eval -m prop -l program.shen
```

```repl
(0-) (prop.check "addition commutes" 200
       (prop.pair (prop.fixnum-range -100 100) (prop.fixnum-range -100 100))
       (/. P (= (+ (fst P) (snd P)) (+ (snd P) (fst P)))))
#<prop.passed name: "addition commutes" trials: 200 seed: 1>

(1-) (prop.format
       (prop.check "below 50" 200 (prop.fixnum-range 0 1000000) (/. X (< X 50))))
"FAIL below 50 (seed 1, trial 2): shrunk 50 (original 689016)"
```

## Generators

Every generator reads bounded non-negative integers from a choice stream (`prop.draw-nat`). During
generation, draws come from SplitMix64 over [`word`](word.md); on failure, the shrinker deletes chunks,
zeroes chunks, and binary-searches individual draws toward `0`, so `prop.map`, `prop.bind`,
`prop.such-that`, `prop.list`, and `prop.pair` shrink without per-type shrinkers.

| Generator | Values |
| --- | --- |
| `(prop.bool)` | `true` or `false` |
| `(prop.byte)` | `0..255`, biased toward `0`, `1`, `127`, `128`, `255`, delimiters |
| `(prop.fixnum)` | 62-bit fixnums, biased toward small values, powers of two, `MIN_FIXNUM`, and `MAX_FIXNUM` |
| `(prop.fixnum-range Lo Hi)` | Fixnums in `Lo..Hi` inclusive (handles full 62-bit spans) |
| `(prop.float)`, `(prop.finite-float)` | IEEE doubles, biased toward `0.0`, `-0.0`, `+/-Inf`, `NaN` (omitted by `finite-float`) |
| `(prop.bytes MaxLen)` | Byte buffers up to `MaxLen`, biased toward `0`, `1`, `7`, `8`, `9`, `16`, `32` |
| `(prop.view MaxLen)` | [`buffer.view`](buffers.md) values, including empty and sliced sub-views |
| `(prop.string MaxLen)`, `(prop.ascii MaxLen)` | Strings up to `MaxLen` bytes (`ascii` uses printable ASCII 32..126) |
| `(prop.symbol)` | Lowercase ASCII symbols |
| `(prop.constant X)` | Always `X` |
| `(prop.one-of Gens)` | Uniform choice among a non-empty list of generators |
| `(prop.frequency Weighted)` | Weighted choice among `[(@p Weight Gen) ...]` |
| `(prop.map F Gen)`, `(prop.bind Gen F)`, `(prop.such-that Pred Gen)` | Functor, monadic bind, and filtered generator |
| `(prop.pair A B)`, `(prop.tuple Gens)` | Pairs (`@p`) and heterogeneous lists |
| `(prop.list MaxLen Gen)`, `(prop.list-of-length N Gen)` | Lists |
| `(prop.vector MaxLen Gen)`, `(prop.option Gen)` | Standard vectors and [`option.t`](option.md) values |

## Running properties

| Function | Purpose |
| --- | --- |
| `(prop.check Name Trials Gen Pred)` | Run `Trials` trials with default seed `1` |
| `(prop.check-seed Name Seed Trials Gen Pred)` | Deterministic run with explicit `Seed` |
| `(prop.sample Seed Count Gen)` | Draw `Count` sample values |
| `(prop.passed? R)`, `(prop.failed? R)` | Outcome predicates (`prop.result`) |
| `(prop.name R)`, `(prop.trials R)`, `(prop.seed R)` | Common accessors |
| `(prop.trial R)`, `(prop.original R)`, `(prop.shrunk R)`, `(prop.error-text R)` | Failure accessors |
| `(prop.format R)` | One-line human-readable summary |

An uncaught error raised by `Pred` counts as a failure, is shrunk, and is recorded in `prop.error-text`. An error
the generator raises stops the run as the generator's; while shrinking, a choice on which the generator raises is
passed over. One value may take up to 65,536 draws, as `(prop.bytes N)` of up to about 32,000 bytes does: a value
that needs more stops the run, saying so, rather than being left out.

In typed code, `(prop.gen A)` is `(prop.choices --> A)`, so a generator of one's own is a function that calls
`(prop.draw-nat S Limit)`, and `prop.check` gives a `(prop.result A)`, whose `prop.original` and `prop.shrunk` are
of type `A`.

## SMT seeding (`prop/smt`)

Load `-m prop/smt` (which requires `prop` and `smt`) to draw inputs satisfying sparse linear integer
preconditions:

```repl
(0-) (prop.smt-models [[<= 0 start] [<= start end] [<= end len] [= [- end start] 12] [<= len 100]]
       [start end len] 1 3)
[[[start | 0] [end | 12] [len | 12]] [[start | 1] [end | 13] [len | 13]] [[start | 0] [end | 12] [len | 24]]]
```

- `(prop.smt-models Formulas Vars Seed Count)` returns up to `Count` distinct models as alists `[[Var | Val] ...]`.
- `(prop.smt-gen Formulas Vars PoolSize)` returns a `prop.gen` drawing from a pool of satisfying models.
- `(prop.smt-value Var Model)` reads `Var`'s integer value from a model alist. In typed code a model is a
  `prop.smt-model`, read only through `prop.smt-value`.
