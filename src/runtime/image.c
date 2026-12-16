/* Heap images (docs/semantics.md, section 15). An image is the program space's
   symbols and objects, then the live heap after a collection, with pointers
   stored relative to the start of the space or the heap and raw native fields
   stored as 0, followed by the root arrays and a trailer. Loading adds the new
   bases to every pointer and then rebuilds what is specific to the process. */
#include "delta.h"
#include "file.h"
#include "vm.h"

#include <limits.h>
#include <stdlib.h>
#include <string.h>

#ifndef SJ_BUILD_ID
#define SJ_BUILD_ID "development"
#endif

enum { IMAGE_VERSION = 7, RUN_VERSION = 8, MAX_REPEAT = 16384 };

/* A closed program may keep a large idle Prolog vector. Omit copies of
   one word in the serialized heap, keeping every object at its old offset
   after expansion. Bound the extra allocation even for a corrupt header. */
typedef struct {
    uint64_t prefix; /* through the word to repeat */
    uint64_t repeat; /* additional copies */
} HeapRun;

static HeapRun longest_run(const V *heap, size_t words)
{
    HeapRun best = {0};
    for (size_t i = 0; i < words;) {
        size_t start = i++;
        while (i < words && heap[i] == heap[start])
            i++;
        size_t copies = i - start - 1;
        if (copies > best.repeat && copies > sizeof best / sizeof(V)) {
            best = (HeapRun){start + 1, copies};
            if (copies >= MAX_REPEAT) {
                best.repeat = MAX_REPEAT;
                break;
            }
        }
    }
    return best;
}

typedef struct {
    char magic[4];
    uint32_t version;
    char build[32];
    uint64_t word_size;
    uint64_t symbol_words;  /* the program space's symbol slots, used or free */
    uint64_t program_words; /* and its objects */
    uint64_t heap_words;
    uint64_t cell_entries;
    uint64_t const_entries;
    uint64_t global_entries; /* global slots, number 0 included */
    uint64_t free_symbol;
    uint64_t primitive_count;
    uint64_t primitive_checksum;
} ImageHeader;

/* The trailer ends every image, so that an image appended to a file, such as
   the executable, is found from the end of that file. */
typedef struct {
    uint64_t length; /* of the whole image, header to trailer */
    char magic[8];
} ImageTrailer;

static const char plain_end[] = "SJHI-END", program_end[] = "SJHP-END";

/* Root ranges start with two 32-bit fields. The top two bits of a packed value choose
   an immediate, the heap, program objects or symbols. A large immediate
   or offset follows an escape as a full image word. */
enum { OFFSET_BITS = 30, ESCAPE = (1u << OFFSET_BITS) - 1, RANGE_UNITS = 2 };
typedef struct { uint32_t start, count; } SlotRange;

static unsigned image_base(V v)
{
    return v & IMAGE_IN_SYMBOLS ? 3 : v & IMAGE_IN_OBJECTS ? 2 : 1;
}

static uint32_t packed(V v)
{
    if (!is_ptr(v))
        return v < ESCAPE ? (uint32_t)v : ESCAPE;
    V offset = v & ~(IMAGE_IN_SYMBOLS | IMAGE_IN_OBJECTS);
    return offset > ESCAPE ? ESCAPE : (image_base(v) << OFFSET_BITS) | (uint32_t)offset;
}

size_t image_root_bytes(V v)
{
    return sizeof(uint32_t) + (packed(v) == ESCAPE ? sizeof(V) : 0);
}

/* A fixed stride lets the loader expand symbols in place. Use full names
   throughout if either space can contain an offset too large to pack. */
size_t image_symbol_bytes(size_t program, size_t heap)
{
    size_t limit = (1u << OFFSET_BITS) / sizeof(V);
    return 2 * sizeof(V) + (program > limit || heap > limit ? sizeof(V) : sizeof(uint32_t));
}

static bool read_trailer(FILE *f, long end, ImageTrailer *t)
{
    return end >= (long)sizeof *t && fseek(f, end - (long)sizeof *t, SEEK_SET) == 0 &&
           fread(t, sizeof *t, 1, f) == 1 && t->length > 0 && t->length <= (uint64_t)end &&
           (memcmp(t->magic, plain_end, sizeof t->magic) == 0 ||
            memcmp(t->magic, program_end, sizeof t->magic) == 0);
}

bool image_is_program(const char *path)
{
    FILE *f = sj_fopen(path, "rb");
    if (!f)
        return false;
    ImageTrailer t;
    bool program = fseek(f, 0, SEEK_END) == 0 && read_trailer(f, ftell(f), &t) &&
                   memcmp(t.magic, program_end, sizeof t.magic) == 0;
    fclose(f);
    return program;
}

static uint64_t primitive_checksum(void)
{
    uint64_t h = 0;
    for (size_t i = 0; i < primitive_count; i++)
        h = h * 31 + hash_bytes(primitive_table[i].name, strlen(primitive_table[i].name));
    return h;
}

/* In an image a pointer is an offset from the start of the heap, or with one of these bits set,
   from the start of the program space's symbols or of its objects. Where the objects start
   depends on how much address space the process could reserve, so an offset from one start
   would not do for both. */
static inline V to_image(const VM *vm, V v)
{
    if (!is_ptr(v))
        return v;
    const Space *p = &vm->program->space;
    if (in_program(vm, ptr(v)))
        return ptr(v) < p->objects ? (v - (V)(uintptr_t)p->base) | IMAGE_IN_SYMBOLS
                                   : (v - (V)(uintptr_t)p->objects) | IMAGE_IN_OBJECTS;
    return v - (V)(uintptr_t)vm->space;
}

static inline V from_image(const VM *vm, V v)
{
    if (!is_ptr(v))
        return v;
    const Space *p = &vm->program->space;
    if (v & IMAGE_IN_SYMBOLS)
        return (v & ~IMAGE_IN_SYMBOLS) + (V)(uintptr_t)p->base;
    if (v & IMAGE_IN_OBJECTS)
        return (v & ~IMAGE_IN_OBJECTS) + (V)(uintptr_t)p->objects;
    return v + (V)(uintptr_t)vm->space;
}

void image_clear_raw(uint64_t *o)
{
    switch (hdr_type(o[0])) {
    case T_CLOSURE: o[PROC_ENTRY] = 0; break;
    case T_FOREIGN:
        o[PROC_ENTRY] = 0;
        o[FOREIGN_ADDRESS] = 0;
        break;
    case T_POINTER:
        o[POINTER_OWNER] = V_NIL;
        o[POINTER_ADDRESS] = 0;
        o[POINTER_LENGTH] = 0;
        break;
    case T_CODE: o[CODE_NATIVE] = 0; break;
    case T_STREAM:
        /* File streams always load closed, so write them closed. */
        o[STREAM_HANDLE] = 0;
        if ((o[STREAM_FLAGS] & STREAM_KIND_MASK) == STREAM_FILE)
            o[STREAM_FLAGS] &= ~(uint64_t)STREAM_OPEN;
        break;
    default: break;
    }
}

/* The reconstruction rules of docs/design.md, "Build stages and startup". */
static void restore_raw(VM *vm, uint64_t *o, bool in_prog)
{
    switch (hdr_type(o[0])) {
    case T_CLOSURE: o[PROC_ENTRY] = (uint64_t)(uintptr_t)vm->program->compile_stub; break;
    case T_FOREIGN: o[PROC_ENTRY] = (uint64_t)(uintptr_t)vm->program->foreign_stub; break;
    case T_CODE:
        o[CODE_NATIVE] = 0;
        if (o[CODE_FRAME] > vm->program->max_frame)
            vm->program->max_frame = o[CODE_FRAME];
        /* Code objects take their constant slots again (heap.c), those of the program for good. */
        if (vm_track_code(vm, tagged(o, TAG_OBJECT)) && in_prog && o[CODE_NCONST] + o[CODE_NCODE])
            memset(vm->program->owned + o[CODE_CBASE], PROGRAM, o[CODE_NCONST] + o[CODE_NCODE]);
        break;
    case T_STREAM: {
        uint64_t kind = o[STREAM_FLAGS] & STREAM_KIND_MASK;
        FILE *handle = kind == STREAM_STDIN ? stdin
                     : kind == STREAM_STDOUT ? stdout
                     : kind == STREAM_STDERR ? stderr : NULL;
        o[STREAM_HANDLE] = (uint64_t)(uintptr_t)handle;
        if (!handle)
            o[STREAM_FLAGS] &= ~(uint64_t)STREAM_OPEN;
        break;
    }
    default: break;
    }
}

static void rebase_save_objects(const VM *vm, uint64_t *at, size_t words)
{
    uint64_t *s = at;
    while (s < at + words) {
        uint64_t w = *s;
        if (is_header(w)) {
            size_t first, count;
            obj_values(w, &first, &count);
            for (size_t i = 0; i < count; i++)
                s[first + i] = to_image(vm, s[first + i]);
            image_clear_raw(s);
            s += obj_words(w);
        } else {
            s[0] = to_image(vm, s[0]);
            s[1] = to_image(vm, s[1]);
            s += 2;
        }
    }
}

static void restore_objects(VM *vm, uint64_t *at, size_t words, bool in_prog)
{
    uint64_t *s = at;
    while (s < at + words) {
        uint64_t w = *s;
        if (is_header(w)) {
            size_t first, count;
            obj_values(w, &first, &count);
            for (size_t i = 0; i < count; i++)
                s[first + i] = from_image(vm, s[first + i]);
            restore_raw(vm, s, in_prog);
            s += obj_words(w);
        } else {
            s[0] = from_image(vm, s[0]);
            s[1] = from_image(vm, s[1]);
            s += 2;
        }
    }
}

/* Symbol slots: a free one holds 0 first. */
static void rebase_save_symbols(const VM *vm, uint64_t *at, size_t words)
{
    for (uint64_t *s = at; s < at + words; s += SYM_WORDS)
        if (s[0]) {
            s[SYM_NAME] = to_image(vm, s[SYM_NAME]);
            s[SYM_CELL] &= ~(UINT64_C(1) << MARK_BIT);
        }
}

/* The next range of slots to store, from at on. One that is not in use but is among those that are
   goes with them, where a range of its own would take as much. */
static SlotRange next_range(const V *slots, size_t count, size_t at)
{
    while (at < count && slots[at] == V_CLEARED)
        at++;
    size_t end = at;
    for (size_t i = at; i < count && i - end <= RANGE_UNITS; i++)
        if (slots[i] != V_CLEARED)
            end = i + 1;
    return (SlotRange){end > at ? at : 0, end - at};
}

static bool write_slots(FILE *f, const V *slots, size_t count, uint64_t *bytes)
{
    if (count > UINT32_MAX)
        return false;
    enum { UNITS = 1024 };
    uint32_t buf[UNITS];
    size_t at = 0, used = 0;
    SlotRange range;
    do {
        range = next_range(slots, count, at);
        buf[used++] = range.start;
        buf[used++] = range.count;
        at = (size_t)range.start + range.count;
        for (size_t i = range.start; i < at; i++) {
            uint32_t x = packed(slots[i]);
            buf[used++] = x;
            if (x == ESCAPE) {
                memcpy(buf + used, slots + i, sizeof(V));
                used += 2;
            }
            /* Leave room for another range header and a full-width value. */
            if (used > UNITS - RANGE_UNITS - 3) {
                if (fwrite(buf, sizeof *buf, used, f) != used)
                    return false;
                *bytes += used * sizeof *buf;
                used = 0;
            }
        }
    } while (range.count);
    *bytes += used * sizeof *buf;
    return fwrite(buf, sizeof *buf, used, f) == used;
}

/* Omit the constant header. A zero name denotes a free slot, whose
   free-list link takes the hash's place. Fields can be unaligned. */
static bool write_symbols(FILE *f, const V *p, size_t words, size_t stride)
{
    unsigned char buf[24 * 128];
    size_t width = stride - 2 * sizeof(V), used = 0;
    for (size_t i = 0; i < words; i += SYM_WORDS) {
        const V *s = p + i;
        V name = s[0] ? s[SYM_NAME] : 0;
        if (width == sizeof(V))
            memcpy(buf + used, &name, width);
        else {
            uint32_t x = packed(name);
            memcpy(buf + used, &x, width);
        }
        V hash = s[0] ? s[SYM_HASH] : s[SYM_NAME];
        memcpy(buf + used + width, &hash, sizeof hash);
        memcpy(buf + used + width + sizeof(V), &s[SYM_CELL], sizeof(V));
        used += stride;
        if (used + stride > sizeof buf) {
            if (fwrite(buf, 1, used, f) != used)
                return false;
            used = 0;
        }
    }
    return fwrite(buf, 1, used, f) == used;
}

static uint64_t write_contents(const char *path, const char *mode, const ImageContents *c, bool program,
                               HeapRun run)
{
    ImageHeader h = {{'S', 'J', 'H', 'I'}, IMAGE_VERSION, {0}, sizeof(V), c->words[IMAGE_SYMBOLS],
                     c->words[IMAGE_PROGRAM], c->words[IMAGE_HEAP], c->words[IMAGE_CELLS],
                     c->words[IMAGE_CONSTS], c->words[IMAGE_GLOBALS], c->free_symbol,
                     primitive_count, primitive_checksum()};
    if (run.repeat)
        h.version = RUN_VERSION;
    strncpy(h.build, SJ_BUILD_ID, sizeof h.build - 1);
    FILE *f = sj_fopen(path, mode);
    bool ok = f && h.symbol_words % SYM_WORDS == 0 && fwrite(&h, sizeof h, 1, f) == 1;
    size_t stride = image_symbol_bytes(h.program_words, h.heap_words);
    uint64_t bytes = h.symbol_words / SYM_WORDS * stride;
    if (run.repeat) {
        ok = ok && fwrite(&run, sizeof run, 1, f) == 1;
        bytes += sizeof run;
    }
    ok = ok && write_symbols(f, c->parts[IMAGE_SYMBOLS], h.symbol_words, stride);
    for (size_t part = IMAGE_PROGRAM; ok && part < IMAGE_PARTS; part++)
        if (part >= IMAGE_CELLS) {
            ok = write_slots(f, c->parts[part], c->words[part], &bytes);
        } else if (part == IMAGE_HEAP && run.repeat) {
            const V *heap = c->parts[part];
            size_t end = run.prefix + run.repeat, tail = h.heap_words - end;
            ok = fwrite(heap, sizeof(V), run.prefix, f) == run.prefix &&
                 fwrite(heap + end, sizeof(V), tail, f) == tail;
            bytes += (run.prefix + tail) * sizeof(V);
        } else {
            ok = !c->words[part] || fwrite(c->parts[part], sizeof(V), c->words[part], f) == c->words[part];
            bytes += c->words[part] * sizeof(V);
        }
    ImageTrailer t = {sizeof h + bytes + sizeof t, {0}};
    memcpy(t.magic, program ? program_end : plain_end, sizeof t.magic);
    ok = ok && fwrite(&t, sizeof t, 1, f) == 1;
    if (f && fclose(f) != 0)
        ok = false;
    return ok ? t.length : 0;
}

uint64_t image_append_contents(const char *path, const ImageContents *image, bool program)
{
    HeapRun run = {0};
    const char *compress = getenv("SHEN_JIT_CLOSED_COMPRESS");
    if (compress && !strcmp(compress, "1"))
        run = longest_run(image->parts[IMAGE_HEAP], image->words[IMAGE_HEAP]);
    return write_contents(path, "ab", image, program, run);
}

/* The root array, or the globals without one, rebased. */
static void copy_slots(const VM *vm, RootArray *ra, V *out, size_t count)
{
    for (size_t i = 0; i < count; i++)
        out[i] = to_image(vm, ra ? *ra_at(ra, i) : vm->globals[i]);
}

static bool write_copy(VM *vm, const char *path, const char *mode, bool program);

/* An image holds what the cells, constants and symbol table reach. Drop
   the transient roots, which it does not save, so that a reloaded image
   dumps unchanged. Guards, the values of dead pointers, pointers' owners
   and roots held by C stay: what only they reach is written but cannot be
   reached in the image, so the next image leaves it out. */
bool image_collect(VM *vm)
{
#if !SJ_RUNNER
    if (!jit_end_tracking(vm))
        return false;
#endif
    for (size_t i = 0; i < sizeof vm->args / sizeof vm->args[0]; i++)
        vm->args[i] = V_NIL;
    vm->exception = V_NIL;
    vm->fail = V_NIL; /* found again when needed */
    vm->chars = V_NIL;
    vm->messages = V_NIL;
    vm->trace = V_NIL;
    /* Large objects go into the heap, so that the image holds them as it
       does any other object: one collection makes room, the next copies
       them. The room is in to-space, so what the first says of the area,
       where it counts them twice, does not matter. */
    if (vm->large_words) {
        vm_collect(vm, vm->large_words);
        if ((size_t)(vm->live_end - vm->space) + vm->large_words > vm->space_words)
            return false;
    }
#ifdef _WIN32
    if (!vm_commit_heap(vm, (size_t)(vm->live_end - vm->space) + vm->large_words))
        return false;
#endif
    vm->copy_large = true;
    vm_collect(vm, 0);
    vm->copy_large = false;
    return true;
}

static bool write_image(VM *vm, const char *path, const char *mode, bool program)
{
    if (!image_collect(vm))
        return false;
    /* Isolates still running, as they may be when --save writes the builder's image, add symbols,
       cells and shared data to the program space under this lock: held while it is copied and
       written, the image is whole. */
    bool shared = vm->program->isolates != NULL;
    if (shared)
        program_shared_lock();
    bool ok = write_copy(vm, path, mode, program);
    if (shared)
        program_shared_unlock();
    return ok;
}

/* The program space and the collected heap, rebased, with the root arrays. */
static bool write_copy(VM *vm, const char *path, const char *mode, bool program)
{
    Space *p = &vm->program->space;
    ImageContents c = {.words = {[IMAGE_SYMBOLS] = (size_t)(p->symbols_next - p->base),
                                 [IMAGE_PROGRAM] = (size_t)(p->objects_next - p->objects),
                                 [IMAGE_HEAP] = (size_t)(vm->live_end - vm->space),
                                 [IMAGE_CELLS] = vm->program->cells.count,
                                 [IMAGE_CONSTS] = vm->program->consts.count,
                                 [IMAGE_GLOBALS] = vm->program->nglobals},
                       .free_symbol = p->free_symbol};
    size_t all = 0;
    for (size_t part = 0; part < IMAGE_PARTS; part++)
        all += c.words[part];
    V *copy = malloc((all ? all : 1) * sizeof *copy);
    if (!copy)
        return false;
    V *next = copy;
    for (size_t part = 0; part < IMAGE_PARTS; next += c.words[part++])
        c.parts[part] = next;
    memcpy(c.parts[IMAGE_SYMBOLS], p->base, c.words[IMAGE_SYMBOLS] * sizeof(V));
    memcpy(c.parts[IMAGE_PROGRAM], p->objects, c.words[IMAGE_PROGRAM] * sizeof(V));
    memcpy(c.parts[IMAGE_HEAP], vm->space, c.words[IMAGE_HEAP] * sizeof(V));
    rebase_save_symbols(vm, c.parts[IMAGE_SYMBOLS], c.words[IMAGE_SYMBOLS]);
    rebase_save_objects(vm, c.parts[IMAGE_PROGRAM], c.words[IMAGE_PROGRAM]);
    rebase_save_objects(vm, c.parts[IMAGE_HEAP], c.words[IMAGE_HEAP]);
    copy_slots(vm, &vm->program->cells, c.parts[IMAGE_CELLS], c.words[IMAGE_CELLS]);
    copy_slots(vm, &vm->program->consts, c.parts[IMAGE_CONSTS], c.words[IMAGE_CONSTS]);
    copy_slots(vm, NULL, c.parts[IMAGE_GLOBALS], c.words[IMAGE_GLOBALS]);
    bool ok = write_contents(path, mode, &c, program, (HeapRun){0});
    free(copy);
    return ok;
}

bool image_dump(VM *vm, const char *path)
{
    return write_image(vm, path, "wb", false);
}

bool image_append(VM *vm, const char *path, bool program)
{
    return write_image(vm, path, "ab", program);
}

static bool write_runner(FILE *f, FILE *out, const DeltaFooter *h)
{
    size_t bytes = (size_t)h->base + h->delta;
    unsigned char *input = malloc(bytes), *runner = malloc(h->size);
    bool ok = input && runner && !fseek(f, 0, SEEK_SET) && fread(input, 1, bytes, f) == bytes &&
              apply_delta(h, input, input + h->base, runner) && fwrite(runner, 1, h->size, out) == h->size;
    free(runner);
    free(input);
    return ok;
}

/* A builder keeps the delta when saved. A program with an entry point
   needs just the full runtime or, for a closed build, the smaller one.
   Without a release footer all three copy the original native prefix. */
static bool copy_prefix(FILE *f, FILE *out, long end, RuntimeCopy mode)
{
    DeltaFooter h;
    if (mode != COPY_BUILDER && end >= (long)sizeof h) {
        if (fseek(f, end - (long)sizeof h, SEEK_SET) || fread(&h, sizeof h, 1, f) != 1)
            return false;
        if (!memcmp(h.magic, DELTA_MAGIC, sizeof h.magic)) {
            if (!h.delta || h.delta >= h.size || h.size >= h.base ||
                (uint64_t)h.base + h.delta + sizeof h != (uint64_t)end)
                return false;
            if (mode == COPY_CLOSED)
                return write_runner(f, out, &h);
            end = (long)h.base;
        }
    }
    if (fseek(f, 0, SEEK_SET))
        return false;
    char buffer[65536];
    while (end > 0) {
        size_t n = end < (long)sizeof buffer ? (size_t)end : sizeof buffer;
        if (fread(buffer, 1, n, f) != n || fwrite(buffer, 1, n, out) != n)
            return false;
        end -= (long)n;
    }
    return true;
}

bool image_copy_runtime(const char *from, const char *to, RuntimeCopy mode)
{
    FILE *f = sj_fopen(from, "rb");
    if (!f)
        return false;
    ImageTrailer t;
    long end = fseek(f, 0, SEEK_END) == 0 ? ftell(f) : -1;
    while (end >= 0 && read_trailer(f, end, &t))
        end -= (long)t.length;
    FILE *out = end >= 0 ? sj_fopen(to, "wb") : NULL;
    bool ok = out && copy_prefix(f, out, end, mode);
    if (out && fclose(out) != 0)
        ok = false;
    fclose(f);
    if (!ok)
        sj_remove(to);
    return ok;
}

typedef struct {
    const uint32_t *next, *end;
    V bases[4], limits[4];
} Roots;

/* Index zero adds no base to an immediate. A pointer must land within
   the named space, even if it used the full-width escape. */
static bool unpack(const Roots *r, unsigned base, V offset, V *out)
{
    if (offset >= r->limits[base] || is_ptr(offset) != (base != 0))
        return false;
    *out = r->bases[base] + offset;
    return true;
}

static bool unpack_wide(const Roots *r, V v, V *out)
{
    if (!is_ptr(v)) {
        *out = v;
        return true;
    }
    return unpack(r, image_base(v), v & ~(IMAGE_IN_SYMBOLS | IMAGE_IN_OBJECTS), out);
}

/* A range can cross chunks. Check for the escape's extra words at the
   value itself, since they are not included in the range's slot count. */
static bool read_slots(Roots *r, VM *vm, RootArray *ra, size_t count)
{
    const uint32_t *p = r->next;
    for (size_t at = 0;;) {
        if (r->end - p < RANGE_UNITS)
            return false;
        size_t start = *p++, n = *p++;
        if (!n) {
            r->next = p;
            return start == 0;
        }
        if (start < at || start > count || n > count - start)
            return false;
        at = start;
        while (n) {
            size_t chunk = RA_CHUNK - (at & (RA_CHUNK - 1));
            size_t take = ra && chunk < n ? chunk : n;
            V *out = ra ? ra_at(ra, at) : vm->globals + at;
            for (size_t i = 0; i < take; i++) {
                if (p == r->end)
                    return false;
                uint32_t x = *p++;
                if (x == ESCAPE) {
                    if (r->end - p < 2)
                        return false;
                    V v;
                    memcpy(&v, p, sizeof v);
                    p += 2;
                    if (!unpack_wide(r, v, &out[i]))
                        return false;
                } else if (!unpack(r, x >> OFFSET_BITS, x & ESCAPE, &out[i]))
                    return false;
            }
            n -= take;
            at += take;
        }
    }
}

static bool read_root_array(Roots *r, VM *vm, RootArray *ra, size_t count)
{
    size_t nchunks = (count + RA_CHUNK - 1) / RA_CHUNK;
    size_t cap = 8;
    while (cap < nchunks)
        cap *= 2;
    V **chunks = count ? malloc(cap * sizeof *chunks) : NULL;
    if (count && !chunks)
        return false;
    ra->chunks = chunks;
    ra->chunks_cap = count ? cap : 0;
    for (size_t c = 0; c < nchunks; c++) {
        V *chunk = malloc(RA_CHUNK * sizeof *chunk);
        if (!chunk)
            return false;
        for (size_t i = 0; i < RA_CHUNK; i++)
            chunk[i] = V_CLEARED;
        ra->chunks[ra->nchunks++] = chunk;
    }
    ra->count = count;
    return read_slots(r, vm, ra, count);
}

static bool symbol_table_reserve(SymbolTable *t, size_t count)
{
    if (!count)
        return true;
    size_t cap = 1024;
    while (2 * count > cap)
        cap *= 2;
    V *slots = calloc(cap, sizeof *slots);
    if (!slots)
        return false;
    t->slots = slots;
    t->cap = cap;
    return true;
}

static bool restore_symbols(VM *vm, const ImageHeader *h, const Roots *r, size_t stride)
{
    Space *p = &vm->program->space;
    /* Unpack backwards, reading all fields before overwriting the record. */
    size_t npub = 0, nown = 0, width = stride - 2 * sizeof(V);
    for (size_t i = h->symbol_words / SYM_WORDS; i--;) {
        const unsigned char *src = (const unsigned char *)p->base + i * stride;
        V *s = p->base + i * SYM_WORDS;
        V name, hash, cell;
        /* A name is a string in the heap or the program space, never a
           symbol record, which this loop may not have unpacked yet. */
        if (width == sizeof(V)) {
            memcpy(&name, src, width);
            if ((is_ptr(name) && image_base(name) == 3) || !unpack_wide(r, name, &name))
                return false;
        } else {
            uint32_t x;
            memcpy(&x, src, width);
            if (x >> OFFSET_BITS == 3 || !unpack(r, x >> OFFSET_BITS, x & ESCAPE, &name))
                return false;
        }
        memcpy(&hash, src + width, sizeof hash);
        memcpy(&cell, src + width + sizeof hash, sizeof cell);
        if (name ? !is_type(name, T_STRING) : hash > h->symbol_words / SYM_WORDS)
            return false;
        s[0] = name ? HEADER(T_SYMBOL, 0) : 0;
        s[SYM_NAME] = name ? name : hash;
        s[SYM_HASH] = name ? hash : 0;
        s[SYM_CELL] = cell & ~(UINT64_C(1) << MARK_BIT);
        if (name) {
            if (symbol_published(tagged(s, TAG_SYMBOL)))
                npub++;
            else
                nown++;
        }
    }
    if (!symbol_table_reserve(&vm->program->published, npub) ||
        !symbol_table_reserve(&vm->own, nown))
        return false;
    for (uint64_t *s = p->base; s < p->symbols_next; s += SYM_WORDS) {
        if (!s[0])
            continue;
        V sym = tagged(s, TAG_SYMBOL);
        bool pub = symbol_published(sym);
        if (!symbol_table_put(pub ? &vm->program->published : &vm->own, sym))
            return false;
        if (pub && symbol_cell(sym) >= vm->program->published_top)
            vm->program->published_top = symbol_cell(sym) + 1;
        if (pub && symbol_global(sym) >= vm->program->published_global_top)
            vm->program->published_global_top = symbol_global(sym) + 1;
    }
    return true;
}

VM *image_load(const char *path, size_t min_semispace_words, size_t stack_words,
               void *compile_stub, void *foreign_stub)
{
    FILE *f = sj_fopen(path, "rb");
    if (!f)
        return NULL;
    ImageHeader h;
    uint32_t *buf = NULL;
    ImageTrailer t;
    VM *vm = NULL;
    char build[sizeof h.build] = {0};
    strncpy(build, SJ_BUILD_ID, sizeof build - 1);
    /* The image is the last one in the file. */
    long end = fseek(f, 0, SEEK_END) == 0 ? ftell(f) : -1;
    if (!read_trailer(f, end, &t) || t.length < sizeof h + sizeof t ||
        fseek(f, end - (long)t.length, SEEK_SET) != 0 ||
        fread(&h, sizeof h, 1, f) != 1 || memcmp(h.magic, "SJHI", 4) != 0 ||
        (h.version != IMAGE_VERSION && h.version != RUN_VERSION) || memcmp(h.build, build, sizeof build) != 0 ||
        h.word_size != sizeof(V) || h.primitive_count != primitive_count ||
        h.primitive_checksum != primitive_checksum())
        goto fail;
    size_t stride = image_symbol_bytes(h.program_words, h.heap_words);
    uint64_t left = t.length - sizeof h - sizeof t;
    HeapRun run = {0};
    if (h.version == RUN_VERSION) {
        if (left < sizeof run || fread(&run, sizeof run, 1, f) != 1 ||
            !run.prefix || run.prefix > h.heap_words || !run.repeat ||
            run.repeat > MAX_REPEAT || run.repeat > h.heap_words - run.prefix)
            goto fail;
        left -= sizeof run;
    }
    uint64_t stored = h.heap_words - run.repeat;
    if (h.symbol_words % SYM_WORDS || h.symbol_words / SYM_WORDS > left / stride ||
        h.free_symbol > h.symbol_words / SYM_WORDS || h.cell_entries > 2 * CELL_MASK || h.cell_entries % 2 ||
        h.const_entries > UINT32_MAX || h.global_entries < 1 || h.global_entries > CELL_MASK)
        goto fail;
    left -= h.symbol_words / SYM_WORDS * stride;
    if (h.program_words > left / sizeof(V) || stored > left / sizeof(V) - h.program_words)
        goto fail;
    left -= (h.program_words + stored) * sizeof(V);
    if (left % sizeof(uint32_t) || left < 3 * RANGE_UNITS * sizeof(uint32_t))
        goto fail;

    size_t words = vm_semispace_for(h.heap_words);
    if (words < min_semispace_words)
        words = min_semispace_words;
    if (!(vm = vm_create(words, stack_words)))
        goto fail;
#ifdef _WIN32
    if (!vm_commit_heap(vm, h.heap_words))
        goto fail;
#endif
    vm->program->compile_stub = compile_stub;
    vm->program->foreign_stub = foreign_stub;
    Space *p = &vm->program->space;
    if (!program_reserve(vm, h.symbol_words, h.program_words) ||
        fread(p->base, stride, h.symbol_words / SYM_WORDS, f) != h.symbol_words / SYM_WORDS ||
        fread(p->objects, sizeof(uint64_t), h.program_words, f) != h.program_words ||
        (run.prefix && fread(vm->space, sizeof(V), run.prefix, f) != run.prefix) ||
        fread(vm->space + run.prefix + run.repeat, sizeof(V), stored - run.prefix, f) != stored - run.prefix ||
        !vm_globals_commit(vm, h.global_entries))
        goto fail;
    for (size_t i = 0; i < run.repeat; i++)
        vm->space[run.prefix + i] = vm->space[run.prefix - 1];
    buf = malloc(left);
    if (!buf || fread(buf, 1, left, f) != left)
        goto fail;
    Roots r = {buf, buf + left / sizeof *buf,
               {0, (V)(uintptr_t)vm->space, (V)(uintptr_t)p->objects, (V)(uintptr_t)p->base},
               {ESCAPE, h.heap_words * sizeof(V), h.program_words * sizeof(V), h.symbol_words * sizeof(V)}};
    if (!read_root_array(&r, vm, &vm->program->cells, h.cell_entries) ||
        !read_root_array(&r, vm, &vm->program->consts, h.const_entries) ||
        !read_slots(&r, vm, NULL, h.global_entries) || r.next != r.end ||
        !restore_symbols(vm, &h, &r, stride))
        goto fail;
    free(buf);
    p->free_symbol = h.free_symbol;
    vm->live_end = vm->space + h.heap_words;
    vm_fresh_area(vm);
    vm->program->nglobals = h.global_entries;

    /* The heap first: a promoted copy shares its original's constant slots (program.c), and those
       of the program are its for good. */
    restore_objects(vm, vm->space, h.heap_words, false);
    restore_objects(vm, p->objects, h.program_words, true);
    vm_find_free_consts(vm);
    fclose(f);
    return vm;

fail:
    free(buf);
    fclose(f);
    vm_destroy(vm);
    return NULL;
}
