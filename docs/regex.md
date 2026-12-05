# Regular expressions (`regex`)

`lib/regex.shenmod` provides a linear-time, byte-oriented regular expression engine over
`buffer.view` and `string`, with no C dependency and no backtracking blowup.

Load it with `-m regex` or list `regex` under `(requires ...)` in a module descriptor.

```shen
(let R (regex.compile "^[a-z_][a-z0-9_]*=([0-9]+)$")
  (regex.captures-string R "count_1=42"))
--> [ [ (@p 0 10) ] [ (@p 8 10) ] ]  \\ option.some of group spans
```

## Frontends

Three frontends compile to the same internal representation, with distinct entry points so SRE
string literals (`"a+b"`) and regex strings (`"a+b"`) are never confused:

1. **Regex strings** — `(regex.compile Str)` compiles RE2-style syntax; `(regex.parse Str)` returns
   the parsed SRE form. Shen string literals treat `\` literally, so `"\d+"` works without doubling
   backslashes.
   - Alternation `|`, grouping `(...)` (capturing) and `(?:...)` (non-capturing), flags `(?i)`,
     `(?s)`, `(?m)` and scoped `(?i:...)` / `(?-i:...)`.
   - Greedy quantifiers `*`, `+`, `?`, `{m}`, `{m,}`, `{m,n}` and non-greedy `*?`, `+?`, `??`,
     `{m,n}?`. Repeat bounds are capped at 1,000 and total NFA size at 4,096 states.
   - Classes `[a-z]`, `[^...]`, `\d`/`\D`, `\w`/`\W`, `\s`/`\S` (also inside brackets, as in
     `[\W_]`), and inside brackets `[:name:]` and `[:^name:]` for the ASCII classes `alnum`,
     `alpha`, `ascii`, `blank`, `cntrl`, `digit`, `graph`, `lower`, `print`, `punct`, `space`,
     `upper`, `word` and `xdigit`. `\s` is `[\t\n\v\f\r ]`, which holds `\v`, unlike RE2's.
   - Escapes `\n`, `\r`, `\t`, `\f`, `\v`, `\a`, `\0`, `\xHH`, and a backslash before any byte
     that is not a letter or digit, which stands for that byte. Any other escaped letter or digit
     (such as `\Z` or `\p`) is an error.
   - `(?i)` matches ASCII letters in either case. A negated class takes both cases before it is
     inverted, so `(?i)[^a-z]` matches no letter.
   - Anchors `^`, `$` (start/end of text by default, or line boundaries under `(?m)`), `\A`, `\z`,
     word boundaries `\b`, `\B`.
   - Backreferences (`\1`–`\9`) are rejected at compile time.
2. **SRE S-expressions** — `(regex.sre Expr)` compiles composable Shen lists directly:
   ```shen
   (let Ident [seq [or lower "_"] [* [or lower digit "_"]]]
     (regex.sre [seq bos Ident "=" [cap [+ digit]] eos]))
   ```
   - Literals: strings (`"foo"`), single bytes (`0..255`), `empty`, `fail`.
   - Combinators: `[seq P ...]`, `[or P ...]`, `[* P]`, `[+ P]`, `[? P]`, `[*? P]`, `[+? P]`,
     `[?? P]`, `[= N P]`, `[>= N P]`, `[repeat M N P]`, `[repeat? M N P]`, `[cap P]`, `[nocase P]`.
   - Byte classes: `any` (any byte except `\n`), `any-byte` (all 256 bytes), `utf8-char` (valid 1–4
     byte UTF-8 scalar value), `[set ...]`, `[range Lo Hi]`, `[not Class]`, and ASCII classes
     `digit`, `alpha`, `alnum`, `lower`, `upper`, `space`, `blank`, `xdigit`, `word`, `ascii`,
     `print`, `punct`, `cntrl`, `nonl`. A `[set ...]` is the union of its items: the bytes of
     strings, byte numbers, and the classes above other than `utf8-char`, as in
     `[set "_" [not digit]]`. Under `[nocase P]` a class takes both cases before `not` inverts it.
   - Assertions: `bos`, `eos`, `bol`, `eol`, `wb`, `nwb`.
3. **Typed constructors (`regex.pattern`)** — for `(tc +)` code: `regex.lit`, `regex.byte`,
   `regex.empty-pat`, `regex.any`, `regex.any-byte`, `regex.utf8-char`, `regex.bos`, `regex.eos`,
   `regex.bol`, `regex.eol`, `regex.wb`, `regex.nwb`, named class constructors (`regex.digit`,
   `regex.lower`, ...), `regex.seq`, `regex.alt`, `regex.star`, `regex.plus`, `regex.opt`,
   `regex.lazy-star`, `regex.lazy-plus`, `regex.lazy-opt`, `regex.repeat-pat`,
   `regex.lazy-repeat-pat`, `regex.cap`, `regex.nocase`, `regex.range-pat`, `regex.byte-set`,
   `regex.not-byte-set`, and `regex.compile-pattern`.

## Semantics & engine

- **Byte-oriented, leftmost-first:** offsets are 0-based byte offsets relative to the `buffer.view`
  or `string`. Leftmost match start wins; at equal start, earlier alternation branches win, greedy
  quantifiers prefer longer matches, and non-greedy quantifiers prefer shorter matches.
- **Immutable bounded DFA + SIMD prefilter + PikeVM:**
  - Patterns without internal assertions compile to an immutable eager DFA (capped at 512 states)
    over equivalence-classed bytes, stored in flat `shen-jit.bytes` tables and run by typed unboxed
    register loops.
  - Required leading bytes or byte classes prefilter with `bytes.find` / `bytes.span` (16-byte SIMD
    scans) before stepping the DFA, and before each attempt in PikeVM.
  - Patterns exceeding the 512-state DFA cap or containing internal assertions (`bol`/`eol`/`wb`/`nwb`)
    fall back automatically to linear-time Thompson NFA simulation (PikeVM).
  - `captures` locates the winning span with the DFA first and runs PikeVM only over that span.
  - Compiled `regex.t` values are immutable and safe across saved images and isolates.
- **Successive matches:** `find-all`, `split` and `replace-all` search again from the end of each
  match, or one byte past an empty match, so an empty match may follow a non-empty one (`a*` over
  `baaa` gives 0–0, 1–4 and 4–4). A search may read past the end of its match, as `a.*z|a` reads to
  the end looking for `z`. Where the next reads on over the same bytes, these keep the states the
  searches had there, and one that comes to a byte in a state kept there stops, as no match follows:
  together they take time linear in the input, times the number of states that can follow a match.
  A DFA with more than 64 of those keeps none, and a loop over `find-from` shares nothing: either can
  take time quadratic in the input.

## API

| Function | Description |
| --- | --- |
| `(regex.compile Str)` | Parse RE2-style string syntax and compile to `regex.t` |
| `(regex.parse Str)` | Parse string syntax into an SRE `regex.pattern` |
| `(regex.sre Expr)` | Compile an SRE S-expression to `regex.t` |
| `(regex.compile-pattern Pat)` | Compile a typed `regex.pattern` to `regex.t` |
| `(regex.regex? X)` | Predicate for compiled regexes |
| `(regex.dfa? R)` | Whether `R` compiled to a bounded DFA |
| `(regex.capture-count R)` | Number of capture groups (including group 0) |
| `(regex.match? R View)` / `match-string?` | Whole-input match (consistent with `grammar.match?`) |
| `(regex.contains? R View)` / `contains-string?` | Whether `R` matches anywhere in the input |
| `(regex.find R View)` / `find-string` | First leftmost-first match as `option.t (@p Start End)` |
| `(regex.find-from R View Offset)` | The same from `Offset`, 0 through the view's length, with positions still from the view's start |
| `(regex.find-all R View Limit)` / `find-all-string` | Up to `Limit` non-overlapping `(@p Start End)` matches |
| `(regex.captures R View)` / `captures-string` | `option.t` of capture group spans `[Group0 Group1 ...]` |
| `(regex.split R View Limit)` / `split-string` | Split on up to `Limit` matches |
| `(regex.replace-all R View Repl Limit)` / `replace-all-string` | Replace up to `Limit` matches with literal `Repl` |

## Testing

`make test-regex` runs unit, edge-case, ReDoS, and isolate checks (`tests/regex.shen`), typed client
checks under `(tc +)` and `(optimise +)` (`tests/regex_typed.shen`), and differential property tests
against an independent backtracking oracle, forced PikeVM, and string/SRE round-trips
(`tests/regex_prop.shen`).
