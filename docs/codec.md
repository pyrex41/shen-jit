# Binary codecs

[lib/codec](../lib/codec.shenmod) declares binary records whose fields follow one another, each read from where
the one before it ended: lengths, counts and tags that earlier fields give, byte ranges, nested records, repeats and
alternatives. For each it defines a [struct](structs.md) of the record, a `validate` that finds where a record ends
and allocates nothing, a `parse` that gives the struct, and `write!` and `encode`, over [byte views](buffers.md).
Where the module that declares it asks for buffer's contracts, [`refine`](refine.md) checks these as it checks the code,
so that every read, slice and write is proved inside its view, and so is a caller's loop over them (experimental).
Its module is `codec`. For fixed headers with fields narrower than a byte, use [layouts](layout.md).

```shen
(defcodec png-chunk
  (length : u32-be (max 16777216))
  (kind : bytes 4)
  (data : bytes length)
  (crc : u32-be))
```

```sh
shen-jit eval -m codec -l png.shen \
  -e '(let C (png-chunk.make (buffer.from-string "IDAT") (buffer.from-string "hello") 0) (result.let-ok V (png-chunk.encode C) [(buffer.length V) (png-chunk.validate V 0) (png-chunk.length C) (png-chunk.validate (buffer.slice V 0 16) 0)]))'
```

This gives `[17 17 5 -1]`: the chunk takes 17 bytes, validate finds its end, its length is that of its data, and
cut short by a byte it is not whole.

## Fields

`(defcodec Name (Field : Kind Argument ... Option ...) ...)` has one or more fields, in the order they lie.

| Kind | What it is | In the struct |
| --- | --- | --- |
| `u8`, `u16-be`, `u16-le`, `u32-be`, `u32-le`, `s32-be`, `s32-le` | An integer of that width, unsigned or signed, big- or little-endian | `fixnum` |
| `f64-le` | A little-endian double | `float` |
| `u64-le`, `u64-be` | A 64-bit word | `word.t` |
| `const "Text"` | Those bytes, such as a magic number | Not there |
| `const Kind Value` | An integer kind that holds Value | Not there |
| `bytes Length` | Length bytes, as a view of what was read | `buffer.view` |
| `Codec` | A record of another codec | That codec |
| `repeat Count Codec` | Count records of a codec | `(list Codec)` |
| `repeat-bytes Length Codec` | Records of a codec that take Length bytes in all | `(list Codec)` |
| `switch Tag (Value Codec) ...` | The record of the codec whose Value Tag is | A union of those codecs |

A length or count is an integer, an integer field before it, `fx+` or `fx-` of those, or `fx*` by a constant, a
mask (`shen-jit.bit-and` by 2^k - 1, up to 32 bits) or `shen-jit.shift-right` by a constant of those, which keeps it
within what [smt](smt.md) decides. Over what the kinds of the fields it names hold, it and each step on the way to it
must fit a fixnum, and it cannot always be below 0: `(fx* n 1000000000000)` of a `u32-be` is refused, while one that
is below 0 for some bytes is tested as they are read. A tag is an integer field before the switch. A codec a field
names is one declared before it. A switch's values are integers that its tag's kind holds, and its codecs distinct,
as its value is told by the codec of the record.

Options follow the arguments, each at most once:

| Option | Of | What it tests |
| --- | --- | --- |
| `(min N)`, `(max N)` | An integer, `bytes`, a repeat | The integer, or the length or count, against N |
| `(where Test)` | A scalar | An expression over the field and the scalars before it, such as `(fx= (shen-jit.shift-right version-ihl 4) 4)` |

A record of IPv4's header keeps its length in a nibble, and its options are what is beyond 5 words:

```shen
(defcodec ipv4
  (version-ihl : u8 (where (fx= (shen-jit.shift-right version-ihl 4) 4)))
  (service : u8)
  (total-length : u16-be (where (fx>= total-length 20)))
  (identification : u16-be)
  (fragment : u16-be)
  (time-to-live : u8)
  (protocol : u8)
  (checksum : u16-be)
  (source : bytes 4)
  (destination : bytes 4)
  (options : bytes (fx* (fx- (shen-jit.bit-and version-ihl 15) 5) 4) (max 40)))
```

### What is stored

An integer field that one other field names, alone, as its length, count or tag, and nothing else names, is said by
that field: it is not in the struct, and its reader gives what that field says. `png-chunk.length` above is
`(buffer.length (png-chunk.data C))`; a count is the list's length, a `repeat-bytes` length what its records take, and
a tag the value of the alternative's codec. Every other field is stored, as `version-ihl` above, which a formula
names: `write!` then tests that what it says holds of the fields it says it of, and fails if not.

## Definitions

For `(defcodec C ...)`, with `V` a view and `Offset` and `End` offsets in it:

| Definition | What it gives |
| --- | --- |
| `(C.make Field ...)`, `C?`, `(C.Field R)` | The struct's constructor, test and readers, of the stored fields; a reader too for each field another says |
| `(C.validate V Offset)` | Where the record at Offset ends, or -1 if it is not one there; it allocates nothing |
| `(C.validate-within V Offset End)` | The same, for a record that must end by End |
| `(C.parse V Offset)`, `(C.parse-within V Offset End)` | `(:result.ok (@p Record End))`, or `(:result.err Reason)`, of type `(result.t (string * (C * fixnum)))` |
| `(C.encoded-size R)` | How many bytes the record takes |
| `(C.write! R V Offset)` | Writes the record at Offset: `(:result.ok End)`, or `(:result.err Reason)` |
| `(C.encode R)` | `(:result.ok View)` of a new view of the record, or `(:result.err Reason)` |

`validate` and `parse` agree: one gives -1 where the other gives an error, and otherwise both the same end. Every
read is after a test that its bytes are there, written as a subtraction that cannot overflow, `(fx<= Width (fx- End
P))`. A view `parse` gives of a `bytes` field is a slice of V, not a copy. A reason names the field and the offset:

```
png-chunk.length: cut short at 0
png-chunk.length: 2054847098 at 0 fails (max 16777216)
packet.body: no alternative for 120 at 1
png-chunk.kind: 3 bytes, not 4
```

`write!` writes the fields in order, so one that fails may leave those before it written; `encode` writes into a view
of its own. The offset, and the end, that they are given must be in the view: where `refine` does not check them, each
raises if they are not, as `png-chunk.validate: -1 to 17 is outside a view of 17 bytes`.

A field cannot be named `_`, or as a definition the codec makes (`make`, `validate`, `parse`, `write!` and the like),
or twice. A repeat of a codec that can take no bytes needs `(max N)`, and a `repeat-bytes` needs records of at least
one byte, which end it. A declaration that breaks these is refused as it expands, naming the codec and field.

A file is expanded whole before it loads, so a codec is known to those declared after it as it expands. One whose load
fails, as a type error does, is known but not all defined, and a declaration that names it fails as it loads:
`defcodec: wrap names item, whose declaration did not load`.

## With refine

Under `(tc +)`, where buffer's contracts bind, against which `refine` proves the reads, the definitions are
`define-checked`: where the module loading the declaration requires `buffer/contracts` itself, or, in the REPL, where
no module is loading, once that is loaded. A module that requires `refine` and not those gets plain definitions, as
it would prove nothing of their reads. `validate` is

```shen
{V : buffer.view --> Offset : fixnum --> R : fixnum}
{requires (fx<= 0 Offset) (fx<= Offset (buffer.length V))}
{ensures (or (fx= R -1) (and (fx<= Offset R) (fx<= R (buffer.length V))))}
```

`validate-within` and `parse-within` require `(fx<= 0 Offset) (fx<= Offset End) (fx<= End (buffer.length V))`, and
`validate-within` promises its end is within End; `parse` and `write!` require what `validate` does. Loading the
codec proves its own reads and writes, and a caller's loop over `validate` is proved with what it promises. A codec
that `refine` checks names only codecs it checked too, as it could prove nothing of what it calls of the others.

```shen
(shen.module
  (version 1)
  (name chunks)
  (requires codec buffer/contracts)
  (sources tc+ "png.shen" "chunks.shen"))
```

```shen
(define-checked chunks
  {V : buffer.view --> I : fixnum --> fixnum --> fixnum}
  {requires (fx<= 0 I) (fx<= I (buffer.length V))}
  V I N -> (if (fx= I (buffer.length V))
               N
               (let R (png-chunk.validate V I)
                 (if (fx= R -1) -1 (chunks V R (fx+ N 1))))))
```

A call that was proved still tests what it needs as it runs, until `(refine.test -)`, after which a loop over
`validate` costs what one written by hand does.

Reading the byte at R without testing for -1 is refused: `buffer.u8 needs (fx<= 0 R), which may not be so, as if R is
-1`. `refine` knows nothing of the end a `parse` gives inside its result, so a loop over `parse-within` tests that
end before it goes on. Elsewhere the definitions are plain typed ones, and the codec needs neither `smt` nor `refine`.

## In namespaces

In a namespace, `(import codec defcodec)`. A codec's name is then the namespace's, as a struct's is, and so are the
codecs it names, even where a field has that name too; its field names and the words of the declaration stay as
written. A codec whose name is already a
global function, as `tl` is, needs `(shadow Name)`, as a struct does.
