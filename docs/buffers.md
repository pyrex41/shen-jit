# Buffers and cursors

[lib/buffer.shen](../lib/buffer.shen) adds logical ranges over byte buffers and sized pointers. [lib/cursor.shen](../lib/cursor.shen), loaded
after it, adds a mutable position. Both are optional, outside the default image, and need no I/O library:

```sh
shen-jit eval -m cursor \
  -e '(let C (cursor.new (buffer.from-string "tag=42")) Name (cursor.string C 3) Equals (cursor.read C) Val (cursor.string C 2) [Name Equals Val (cursor.peek C)])'
```

This returns the strings `"tag"` and `"42"`, byte 61 and the local end marker -1. A cursor's end is not a
transport EOF declaration. Failed captures and movement leave its position unchanged.

## Operations

| Operations | Meaning |
| --- | --- |
| `buffer.new N`, `buffer.from-string S` | A view over fresh managed bytes, zeroed or copied from S |
| `buffer.wrap Storage` | Borrow an existing managed buffer or sized pointer |
| `buffer.make Storage Start End` | A view of Storage from owner-relative Start to End, refused unless 0 <= Start <= End; that Storage reaches End is checked at each access |
| `buffer.slice V Start Count` | A subview relative to V, bounded by V rather than the whole owner |
| `buffer.length V`, `buffer.owner V`, `buffer.offset V`, `buffer.end V` | Logical length, original owner and owner-relative start/exclusive end |
| `buffer.index N`, `buffer.range Length Start Count` | The tests the operations make of their arguments, for code that takes its own: N if it is a fixnum of at least 0, and Start if Start and Count are such and Start + Count is at most Length, else the operations' errors |
| `buffer.offset-at V I N` | Owner-relative offset of the N bytes at relative offset I, checked, for code that then stores into the owner itself, as `write-layout` does |
| `buffer.u8 V I`, `buffer.u8-> V I Byte` | Checked relative byte access. A store returns V. |
| `buffer.u16-be V I`, `buffer.u32-be V I` | Read an unsigned 16- or 32-bit fixnum in big-endian order at relative byte offset I |
| `buffer.u16-be-> V I X`, `buffer.u32-be-> V I X` | Store an unsigned fixnum in big-endian order at relative byte offset I and return V |
| `buffer.u16-le V I`, `buffer.u32-le V I`, `buffer.u16-le-> V I X`, `buffer.u32-le-> V I X` | The same in little-endian order |
| `buffer.s32-be V I`, `buffer.s32-le V I`, `buffer.s32-be-> V I X`, `buffer.s32-le-> V I X` | A signed 32-bit fixnum, in either order |
| `buffer.f64-le V I`, `buffer.f64-le-> V I X` | A little-endian double, read as a float, and stored from one |
| `buffer.bytes V`, `buffer.string V` | Independent copies of the logical bytes; no UTF-8 validation |
| `buffer.copy-into! To I From J Count` | Checked overlapping copy, returning To |
| `buffer.equal? A B` | Compare logical bytes, without comparing owner margins |
| `cursor.new V`, `cursor.fork C` | New cursor or independent position sharing C's view |
| `cursor.buffer C`, `cursor.position C`, `cursor.offset C`, `cursor.remaining C` | View, relative position, owner-relative position and remaining count |
| `cursor.peek C`, `cursor.read C` | Next byte without/with movement; -1 at the view boundary |
| `cursor.skip C Count`, `cursor.seek C Position` | Checked forward or absolute relative movement, returning C |
| `cursor.view C Count`, `cursor.bytes C Count`, `cursor.string C Count` | Borrow or copy Count bytes, then advance |

Indices/counts must be nonnegative fixnums; an integral boxed float is refused. Empty views are valid.
Multi-byte accesses allow any alignment. The entire field must fit inside the view. A store also checks that
its value fits the width, unsigned or signed, and that the view's storage is writable before changing any bytes.
Views share mutations; captures copy. Generic `=` on view records is not logical byte equality, and mutable
views should not be dictionary keys. Hot scanners can unpack owner/start/end once instead of using a cursor
for each byte.

## Bounded builders

The private builder state is a [managed struct](structs.md) of its limit, its length and its storage, which
`buffer.finish` takes from it.

`buffer.builder Limit` creates an empty single-owner builder. `buffer.append! B View` copies input bytes.
`buffer.append-byte! B Byte` appends one exact byte. `buffer.append-string! B Text Start End` appends the bytes of
a string from byte offset Start to End, without copying the string into bytes first. All three return B. `buffer.builder-length B` reports the
current length, and `buffer.finish B` transfers managed storage to an owned logical view and seals B.
Subsequent appends or finishes raise. Empty builders are valid, including a zero byte limit.

```shen
(let B (buffer.builder 32)
     _ (buffer.append! B (buffer.from-string "hello"))
     _ (buffer.append-byte! B 33)
  (buffer.string (buffer.finish B)))
```

This returns `hello!`. Capacity grows geometrically under the explicit limit; finish may retain spare
capacity within that bound. Count/byte/source validation happens before mutation, and exceeding the
limit preserves earlier bytes. Input storage must remain live during append; it can be changed or
released after append because the builder owns a copy. Builders are opaque managed values and can be
saved in images. The [JSON encoder](json.md) and [chunked body decoder](http.md) use this API.

## Ownership and lifetime

A view borrows the exact storage object; it never frees it or creates an independent pointer copy.
`memory.free`, `mmap.close` or `handle.close` on that owner makes subsequent operations raise, including empty
captures. Independent pointer copies are not invalidated together. One task must control native storage's
lifetime; do not close it during an active foreign call. Managed values persist in saved images; foreign
owners reload dead. Managed use also works in static builds, whose FFI allocators are unavailable.

## Typed clients

Load the libraries under `(tc -)`; their declarations expose opaque `buffer.view`, `buffer.cursor` and
`buffer.storage` and `buffer.builder` types to typed clients. Normal clients can use `buffer.new` and `buffer.from-string` without
raw storage declarations. Indices, offsets, lengths, counts and bytes are `fixnum`, from [`numbers`](numbers.md),
which `buffer` requires: `(buffer.u8 V 0)` and `(buffer.slice V 0 (buffer.length V))` typecheck as they are, and
arithmetic on them takes `fx+` and the other fixnum operators. As with other opaque FFI values, a typed foreign allocator needs an explicit
compatible declaration at its boundary.

Typed code of a module that requires `buffer/contracts` must prove that its indices, slices, copies and stored values fit
([Conditions, proved](refine.md#functions-made-elsewhere)). The operations test it all the same.

The byte and big-endian operations and the view checks they use are typed in `lib/buffer-typed.shen`.
In a [typed program](modules.md#typed-programs), the loop below inlines `buffer.u8` and keeps the view's
offsets and the bytes it reads in registers. It checks the view once, before the loop, and the index each round.

```shen
(define sum-bytes {buffer.view --> fixnum --> fixnum --> fixnum --> fixnum}
  V I N Acc -> (if (fx>= I N) Acc (sum-bytes V (fx+ I 1) N (fx+ Acc (buffer.u8 V I)))))
```

Called with `(buffer.length V)` as N, the view is checked before the first round and only then, as
`buffer.check` is declared a check (`shen-jit.guard`, [bytecode.md](bytecode.md#lowering-rules)). Taking the
length each round, as `(fx>= I (buffer.length V))` would, checks the view in each round, at the loop's head.

## Format examples

For two complete-input examples, load the module [tools/buffer-parsers.shenmod](../tools/buffer-parsers.shenmod),
which requires `cursor` and [`json`](json.md): `shen-jit eval -m tools/buffer-parsers.shenmod`.
`buffer-example.json` delegates to the public JSON decoder with a byte bound equal to the input view's size and
nesting bound 128. It retains exact number tokens, strict UTF-8 and duplicate-key rejection.
`buffer-example.packet View Limit` reads a two-byte big-endian tag, four-byte length and owned payload, rejecting
oversized, incomplete or trailing input. Neither example reads a stream.
