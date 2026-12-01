"""Values held across a collection in the runtime's C: a value from the heap read after a call that may
collect, without a root. The collector moves heap objects and frees symbols nothing keeps, so such a
read sees an old copy or a freed slot; GC stress finds one only if a collection falls there.

Reads the dump tools/c-nodes.shen writes for every .c/.h file of a tree, and the files themselves.
Run it through tools/check-roots.sh, or `make check-roots`.

    check-roots.py DUMP                  print every flag
    check-roots.py DUMP --known FILE     fail on a flag or a skipped function FILE does not list, or
                                         on an entry of FILE that no longer shows
    check-roots.py DUMP --fixture        fail unless exactly the functions named bad_* are flagged

The rules, over each function's syntax:
- Tracked: parameters and locals of type V, and pointers given ptr(...), vm_alloc, vm_alloc_object or
  string_bytes(...). Not tracked, as nothing moves or frees them: literals, macros whose value is
  SPECIAL(...) or another such macro, fix(...), procedures read from a function cell, and what a
  function returns when every return gives one of those. Symbols are tracked.
- A call may collect if it has a path of calls to vm_collect; a call resolves to a definition in the
  caller's file first, as static functions do, then by name in any file.
- Order: statements in sequence, a call after its arguments, an assignment's target after its right
  side. Each arm of if, switch, ?: and #if/#ifdef/#else starts from the state before it; an arm that
  returns, goes to, or calls fatal/abort/exit/longjmp ends there. A loop's body is taken twice, the
  second time from where the first ends, for the edge back.
- vm_root(vm, &x) roots x until vm_unroot pops it.
- A flag: the value given to x last, read after a call that may collect while x was not rooted; or
  read in one operand of a call or of an assignment while another operand may collect, as C leaves
  their order open.
A function whose syntax does not parse without the preprocessor is skipped and reported.
"""
import bisect
import collections
import sys

GENERIC_POINTER_SOURCES = {"ptr", "vm_alloc", "vm_alloc_object", "string_bytes"}
NORETURN = {"fatal", "abort", "exit", "longjmp", "_exit"}
EXITS = {"return_statement", "goto_statement"}
# Symbols are not among the values that cannot go: they never move, but a collection frees an
# unpublished one that nothing reaches and that has no value, function or arity (sweep_symbols in
# heap.c), and the next new symbol takes its slot.
PREPROC_BRANCHES = {"preproc_if", "preproc_ifdef", "preproc_elif", "preproc_else"}


def checksum(data):
    """c-nodes.shen's: H * 31 + byte, kept to 32 bits."""
    h = 0
    for b in data:
        h = (h * 31 + b) & 0xFFFFFFFF
    return h


class Tree:
    def __init__(self, path, size, sum):
        self.path, self.src = path, open(path, "rb").read()
        if len(self.src) != size or checksum(self.src) != sum:
            sys.exit(f"check-roots: {path} has changed since it was dumped; dump it again")
        self.parent, self.kind, self.field, self.start, self.end = {}, {}, {}, {}, {}
        self.is_named = {}
        self.children = collections.defaultdict(list)
        self.lines = [i for i, b in enumerate(self.src) if b == 10]

    def add(self, i, p, kind, field, start, end, named):
        self.parent[i], self.kind[i], self.field[i], self.is_named[i] = p, kind, field, named
        self.start[i], self.end[i] = start, end
        if p:
            self.children[p].append(i)

    def text(self, i):
        return self.src[self.start[i]:self.end[i]].decode("utf-8", "replace")

    def line(self, i):
        return bisect.bisect_right(self.lines, self.start[i] - 1) + 1

    def child(self, i, field):
        for c in self.children[i]:
            if self.field[c] == field:
                return c
        return None

    def named(self, i):
        return [c for c in self.children[i] if self.is_named[c] and self.kind[c] != "comment"]

    def has_error(self, i):
        todo = [i]
        while todo:
            n = todo.pop()
            if self.kind[n] == "ERROR":
                return True
            todo.extend(self.children[n])
        return False


def load(dump):
    """A node whose kind is a token holding a newline (from preprocessor lines) spans two lines."""
    trees, current, partial = [], None, ""
    for line in open(dump, encoding="utf-8"):
        if not partial and line.startswith("# "):
            header = line.rstrip("\n").split(" ", 4)
            if len(header) < 5 or not header[2].isdigit() or not header[3].isdigit():
                sys.exit(f"check-roots: {dump} has no sizes and checksums; dump it again with c-nodes")
            current = Tree(header[4], int(header[2]), int(header[3]))
            trees.append(current)
            continue
        partial += line
        fields = partial.rstrip("\n").split("\t")
        if len(fields) < 8:
            continue
        partial = ""
        f, i, p, kind, field, start, end, named = fields
        current.add(int(i), int(p), kind, field, int(start), int(end), named == "1")
    return trees


def declarator_name(t, d):
    """(name, pointer?, function_declarator or None) for a declarator."""
    pointer = False
    while d is not None:
        k = t.kind[d]
        if k == "identifier":
            return t.text(d), pointer, None
        if k == "function_declarator":
            inner = t.child(d, "declarator")
            name, _, _ = declarator_name(t, inner)
            return name, pointer, d
        if k == "pointer_declarator":
            pointer = True
        nxt = t.child(d, "declarator")
        if nxt is None:
            named = t.named(d)
            nxt = named[0] if named else None
        d = nxt
    return None, pointer, None


def functions(t):
    for i, k in t.kind.items():
        if k == "function_definition":
            name, _, fd = declarator_name(t, t.child(i, "declarator"))
            if name and fd:
                yield name, i, fd


def descendants(t, i):
    todo = [i]
    while todo:
        n = todo.pop()
        yield n
        todo.extend(t.children[n])


def calls_in(t, i):
    """Callee names of every call below node i."""
    out, todo = [], [i]
    while todo:
        n = todo.pop()
        if t.kind[n] == "call_expression":
            f = t.child(n, "function")
            if f is not None and t.kind[f] == "identifier":
                out.append(t.text(f))
        todo.extend(t.children[n])
    return out


class Collect:
    """Functions, as (file, name), with a path of calls to vm_collect. A call resolves to a definition
    in the caller's own file if there is one, as a static function is local to its file, and
    otherwise to every definition of that name in the tree."""

    def __init__(self, trees):
        self.defined = collections.defaultdict(set)  # name -> files
        bodies = []
        for t in trees:
            for name, i, _ in functions(t):
                self.defined[name].add(t.path)
                bodies.append((t.path, name, calls_in(t, t.child(i, "body") or i)))
        callers = collections.defaultdict(set)
        for path, name, callees in bodies:
            for callee in callees:
                for target in self.resolve(path, callee):
                    callers[target].add((path, name))
        seen = set(f for f in self.resolve(None, "vm_collect"))
        todo = list(seen)
        while todo:
            for caller in callers.get(todo.pop(), ()):
                if caller not in seen:
                    seen.add(caller)
                    todo.append(caller)
        self.seen = seen

    def resolve(self, path, name):
        files = self.defined.get(name, ())
        if path in files:
            return [(path, name)]
        return [(f, name) for f in files]

    def __call__(self, path, name):
        return name == "vm_collect" or any(r in self.seen for r in self.resolve(path, name))

    def __len__(self):
        return len(self.seen)


def may_collect(trees):
    return Collect(trees)


class Immovable:
    """Values a collection neither moves nor frees: immediates (SPECIAL(...) constants, macros naming
    them, fix(...), literals), procedures read from a function cell (installed definitions are copied
    to the program space, and their names have a function, so they stay), and what a function returns
    when every return gives one of those. Not symbols: see above."""

    def __init__(self, trees):
        defs = {}
        for t in trees:
            for i, k in t.kind.items():
                if k == "preproc_def":
                    n, v = t.child(i, "name"), t.child(i, "value")
                    if n is not None and v is not None:
                        defs[t.text(n)] = t.text(v).strip()
        self.names, changed = set(), True
        while changed:
            changed = False
            for n, v in defs.items():
                if n not in self.names and (v.startswith("SPECIAL(") or v in self.names):
                    self.names.add(n)
                    changed = True
        self.functions = {"fix", "SPECIAL"}
        bodies = [(t, name, i) for t in trees for name, i, _ in functions(t)]
        changed = True
        while changed:
            changed = False
            for t, name, i in bodies:
                if name in self.functions:
                    continue
                returns = [t.named(r) for r in descendants(t, i) if t.kind[r] == "return_statement"]
                if returns and all(r and self(t, r[0]) for r in returns):
                    self.functions.add(name)
                    changed = True

    def __call__(self, t, n):
        k = t.kind[n]
        if k in ("number_literal", "char_literal", "true", "false", "null"):
            return True
        if k == "identifier":
            return t.text(n) in self.names
        if k == "parenthesized_expression":
            inner = t.named(n)
            return bool(inner) and self(t, inner[-1])
        if k == "cast_expression":
            v = t.child(n, "value")
            return v is not None and self(t, v)
        if k == "conditional_expression":
            arms = [t.child(n, "consequence"), t.child(n, "alternative")]
            return all(a is not None and self(t, a) for a in arms)
        if k == "call_expression":
            f = t.child(n, "function")
            return f is not None and t.kind[f] == "identifier" and t.text(f) in self.functions
        if k == "pointer_expression" and t.text(n).startswith("*"):
            a = t.child(n, "argument")
            if a is not None and t.kind[a] == "call_expression":
                f = t.child(a, "function")
                return f is not None and t.text(f) == "cell_function"
        return False


class Var:
    __slots__ = ("kind", "def_line", "pending")

    def __init__(self, kind, def_line, pending=None):
        self.kind, self.def_line, self.pending = kind, def_line, pending


class State:
    def __init__(self, vars=None, roots=None):
        self.vars = dict(vars or {})
        self.roots = list(roots or [])

    def copy(self):
        return State({k: Var(v.kind, v.def_line, v.pending) for k, v in self.vars.items()}, self.roots)


def merge(states):
    states = [s for s in states if s is not None]
    if not states:
        return None
    out = states[0].copy()
    for s in states[1:]:
        for name, v in s.vars.items():
            mine = out.vars.get(name)
            if mine is None or (mine.pending is None and v.pending is not None):
                out.vars[name] = Var(v.kind, v.def_line, v.pending)
    return out


class Checker:
    def __init__(self, t, collect, immovable):
        self.t, self.collect, self.immovable = t, collect, immovable
        self.continues, self.back_edge = [], 0  # states that continue a loop; inside a second pass
        self.types = {}  # name -> (type text, pointer?)
        self.flags = []
        self.function = None

    # Declarations and values

    def value_kind(self, name, rhs):
        typ, pointer = self.types.get(name, (None, False))
        if typ is None:
            return None
        if typ == "V" and not pointer:
            if rhs is not None and self.immovable(self.t, rhs):
                return None
            return "V"
        sources = set(calls_in(self.t, rhs)) if rhs is not None else set()
        if pointer and sources & GENERIC_POINTER_SOURCES:
            return "heap pointer"
        return None

    def define(self, st, name, rhs, node, keep=False):
        if keep and name in st.vars:
            v = st.vars[name]
            st.vars[name] = Var(v.kind, self.t.line(node))
            return
        kind = self.value_kind(name, rhs)
        if kind is None:
            st.vars.pop(name, None)
        else:
            st.vars[name] = Var(kind, self.t.line(node))

    def use(self, st, name, node):
        v = st.vars.get(name)
        if v is not None and v.pending is not None:
            call, call_line = v.pending
            self.flags.append((self.t.path, self.function, name, v.kind, v.def_line, call, call_line,
                               self.t.line(node), "next pass" if self.back_edge else "after"))
            v.pending = None  # one flag for each value given

    def operand_effects(self, n, st):
        """Tracked values n reads that are not rooted, and the first call in n that may collect."""
        t, reads, collects = self.t, {}, None
        for d in sorted(descendants(t, n)):
            k = t.kind[d]
            if k == "identifier" and t.field[d] != "function":
                name = t.text(d)
                v = st.vars.get(name)
                if v is not None and v.pending is None and name not in st.roots:
                    reads.setdefault(name, d)
            elif k == "call_expression" and collects is None:
                f = t.child(d, "function")
                if f is not None and t.kind[f] == "identifier" and self.collect(t.path, t.text(f)):
                    collects = (t.text(f), t.line(d))
        return reads, collects

    def unsequenced(self, operands, st):
        """C leaves unsequenced the operands of a call, and the two sides of an assignment: a value
        read in one of them may be read before or after another collects, and is stale either way."""
        effects = [self.operand_effects(o, st) for o in operands]
        for i, (reads, _) in enumerate(effects):
            for j, (_, collects) in enumerate(effects):
                if i == j or collects is None:
                    continue
                for name, node in reads.items():
                    v = st.vars[name]
                    self.flags.append((self.t.path, self.function, name, v.kind, v.def_line,
                                       collects[0], collects[1], self.t.line(node), "operand"))

    def collecting_call(self, st, callee, node):
        for name, v in st.vars.items():
            if v.pending is None and name not in st.roots:
                v.pending = (callee, self.t.line(node))

    # Expressions, in evaluation order

    def expr(self, n, st):
        t, k = self.t, self.t.kind[n]
        if k == "identifier":
            self.use(st, t.text(n), n)
        elif k in ("sizeof_expression", "field_identifier", "string_literal", "number_literal"):
            return
        elif k == "call_expression":
            f = t.child(n, "function")
            args = t.child(n, "arguments")
            callee = t.text(f) if f is not None and t.kind[f] == "identifier" else None
            if f is not None and callee is None:
                self.expr(f, st)
            arg_nodes = t.named(args) if args is not None else []
            if callee == "vm_root":
                for a in arg_nodes[1:]:
                    if t.kind[a] == "pointer_expression" and t.text(a).startswith("&"):
                        inner = t.child(a, "argument")
                        if inner is not None and t.kind[inner] == "identifier":
                            st.roots.append(t.text(inner))
                            continue
                    self.expr(a, st)
                return
            self.unsequenced(arg_nodes, st)
            for a in arg_nodes:
                self.expr(a, st)
            if callee == "vm_unroot":
                count = arg_nodes[1] if len(arg_nodes) > 1 else None
                if count is not None and t.kind[count] == "number_literal" and t.text(count).isdigit():
                    for _ in range(int(t.text(count))):
                        if st.roots:
                            st.roots.pop()
                else:
                    st.roots.clear()
            elif callee is not None and self.collect(t.path, callee):
                self.collecting_call(st, callee, n)
        elif k == "assignment_expression":
            left, right = t.child(n, "left"), t.child(n, "right")
            op = t.child(n, "operator")
            compound = op is not None and t.text(op) != "="
            if t.kind[left] == "identifier":
                name = t.text(left)
                if compound:
                    self.use(st, name, left)
                self.expr(right, st)
                self.define(st, name, right, n, keep=compound)
            else:
                self.unsequenced([left, right], st)
                self.expr(right, st)
                self.expr(left, st)
        elif k == "conditional_expression":
            self.expr(t.child(n, "condition"), st)
            arms = []
            for field in ("consequence", "alternative"):
                arm, c = st.copy(), t.child(n, field)
                if c is not None:
                    self.expr(c, arm)
                arms.append(arm)
            merged = merge(arms)
            st.vars, st.roots = merged.vars, merged.roots
        elif k == "update_expression":
            arg = t.child(n, "argument")
            if arg is not None and t.kind[arg] == "identifier":
                self.use(st, t.text(arg), arg)
                self.define(st, t.text(arg), None, n, keep=True)
            elif arg is not None:
                self.expr(arg, st)
        else:
            for c in t.children[n]:
                if t.is_named[c] and t.kind[c] != "comment":
                    self.expr(c, st)

    # Declarations

    def declaration(self, n, st):
        t = self.t
        typ = t.child(n, "type")
        type_text = t.text(typ) if typ is not None else ""
        for d in t.children[n]:
            if t.field[d] != "declarator":
                continue
            if t.kind[d] == "init_declarator":
                name, pointer, _ = declarator_name(t, t.child(d, "declarator"))
                value = t.child(d, "value")
                self.types[name] = (type_text, pointer)
                if value is not None:
                    self.expr(value, st)
                self.define(st, name, value, d)
            else:
                name, pointer, fd = declarator_name(t, d)
                if name and fd is None:
                    self.types[name] = (type_text, pointer)
                    st.vars.pop(name, None)

    # Statements: (state falling through or None, states leaving by break)

    def stmt(self, n, st):
        t, k = self.t, self.t.kind[n]
        if k == "compound_statement":
            breaks = []
            for c in t.named(n):
                st, b = self.stmt(c, st)
                breaks += b
                if st is None:
                    return None, breaks
            return st, breaks
        if k in PREPROC_BRANCHES:
            # One arm of #if/#ifdef/#elif/#else is compiled; each starts from the state before.
            arm, breaks = st.copy(), []
            for c in t.named(n):
                if t.field[c] in ("name", "condition", "alternative"):
                    continue
                arm, b = self.stmt(c, arm)
                breaks += b
                if arm is None:
                    break
            if k == "preproc_else":
                return arm, breaks
            alt = t.child(n, "alternative")
            other, bb = self.stmt(alt, st.copy()) if alt is not None else (st, [])
            return merge([arm, other]), breaks + bb
        if k == "declaration":
            self.declaration(n, st)
            return st, []
        if k in EXITS:
            for c in t.named(n):
                self.expr(c, st)
            return None, []
        if k == "break_statement":
            return None, [st]
        if k == "continue_statement":
            if self.continues:
                self.continues[-1].append(st)
            return None, []
        if k == "expression_statement":
            for c in t.named(n):
                self.expr(c, st)
                if t.kind[c] == "call_expression":
                    f = t.child(c, "function")
                    if f is not None and t.text(f) in NORETURN:
                        return None, []
            return st, []
        if k == "if_statement":
            self.expr(t.child(n, "condition"), st)
            a, ba = self.stmt(t.child(n, "consequence"), st.copy())
            alt = t.child(n, "alternative")
            if alt is not None:
                body = t.named(alt)
                b, bb = self.stmt(body[-1], st.copy()) if body else (st, [])
            else:
                b, bb = st, []
            return merge([a, b]), ba + bb
        if k in ("while_statement", "for_statement", "do_statement"):
            return self.loop(n, k, st)
        if k == "switch_statement":
            self.expr(t.child(n, "condition"), st)
            body = t.child(n, "body")
            outs, has_default = [], False
            for case in t.named(body) if body is not None else []:
                if t.kind[case] != "case_statement":
                    continue
                if t.text(case).startswith("default"):
                    has_default = True
                cs, value = st.copy(), t.child(case, "value")
                out, breaks = cs, []
                for c in t.named(case):
                    if c == value:
                        continue
                    out, b = self.stmt(c, out)
                    breaks += b
                    if out is None:
                        break
                outs += [out] + breaks
            return merge(([] if has_default else [st]) + outs), []
        if k == "labeled_statement":
            inner = [c for c in t.named(n) if t.kind[c] != "statement_identifier"]
            return self.stmt(inner[-1], st) if inner else (st, [])
        for c in t.named(n):
            if t.kind[c] not in ("comment",):
                self.expr(c, st)
        return st, []

    def loop(self, n, k, st):
        """A loop in evaluation order, with its edge back: the body twice, the second time from the
        state the first pass ends in (falling through or by continue), so that a value held across a
        call late in the body and read early in it is found. Exits: the condition failing, and break."""
        t = self.t
        init = t.child(n, "initializer")
        if init is not None:
            if t.kind[init] == "declaration":
                self.declaration(init, st)
            else:
                self.expr(init, st)
        cond, update, body = t.child(n, "condition"), t.child(n, "update"), t.child(n, "body")
        head, ends = st, []
        for again in (False, True):
            self.back_edge += again
            cur = head.copy()
            if k != "do_statement" and cond is not None:
                self.expr(cond, cur)
            if k != "do_statement":
                ends.append(cur.copy())
            self.continues.append([])
            out, breaks = self.stmt(body, cur) if body is not None else (cur, [])
            tail = merge([out] + self.continues.pop())
            ends += breaks
            if tail is not None:
                if update is not None:
                    self.expr(update, tail)
                if k == "do_statement" and cond is not None:
                    self.expr(cond, tail)
                    ends.append(tail.copy())
            self.back_edge -= again
            if tail is None:
                break
            head = tail
        return merge(ends), []

    def run(self, name, fdef, fdecl):
        t = self.t
        self.function, self.types = name, {}
        st = State()
        params = t.child(fdecl, "parameters")
        for p in t.named(params) if params is not None else []:
            if t.kind[p] != "parameter_declaration":
                continue
            typ = t.child(p, "type")
            pname, pointer, _ = declarator_name(t, t.child(p, "declarator"))
            if pname:
                self.types[pname] = (t.text(typ) if typ is not None else "", pointer)
                if self.types[pname] == ("V", False):
                    st.vars[pname] = Var("V", t.line(p))
        self.stmt(t.child(fdef, "body"), st)




def check(dump):
    """(flags, functions checked, (file, function) pairs skipped, how many may collect)."""
    trees = load(dump)
    collect, immovable = may_collect(trees), Immovable(trees)
    found, checked, skipped = [], 0, set()
    for t in trees:
        for name, i, fd in functions(t):
            if t.has_error(i):
                skipped.add((t.path.rsplit("/", 1)[-1], name))
                continue
            c = Checker(t, collect, immovable)
            c.run(name, i, fd)
            found += c.flags
            checked += 1
    flags, seen = [], set()  # one flag for each value given, at its earliest read
    for f in sorted(found, key=lambda f: (f[0], f[1], f[2], f[4], f[7])):
        if f[:5] not in seen:
            seen.add(f[:5])
            flags.append(f)
    return flags, checked, skipped, len(collect) - 1


def describe(flag):
    path, function, var, kind, def_line, call, call_line, use_line, how = flag
    where = (f"held across {call} at {call_line}, read at {use_line}" if how == "after" else
             f"held across {call} at {call_line}, read at {use_line} on the loop's next pass"
             if how == "next pass" else
             f"read at {use_line} in an operand unsequenced with {call} at {call_line}")
    return f"{path.rsplit('/', 1)[-1]}:{function}: {var} ({kind}, given at {def_line}) {where}"


def read_known(path):
    """Lines "flag FILE FUNCTION VARIABLE: reason" and "skip FILE FUNCTION: reason"; # starts a comment."""
    flags, skips = {}, {}
    for n, line in enumerate(open(path, encoding="utf-8"), 1):
        line = line.split("#", 1)[0].strip()
        if not line:
            continue
        head, _, reason = line.partition(":")
        words = head.split()
        if not reason.strip() or not ((words[:1] == ["flag"] and len(words) == 4) or
                                      (words[:1] == ["skip"] and len(words) == 3)):
            sys.exit(f"check-roots: {path}:{n}: expected 'flag FILE FUNCTION VARIABLE: reason' "
                     "or 'skip FILE FUNCTION: reason'")
        (flags if words[0] == "flag" else skips)[tuple(words[1:])] = reason.strip()
    return flags, skips


def main(args):
    if not args or args[1:] not in ([], ["--fixture"]) and (len(args) != 3 or args[1] != "--known"):
        sys.exit("usage: check-roots.py DUMP [--known FILE | --fixture]")
    flags, checked, skipped, collecting = check(args[0])
    for f in flags:
        print(describe(f))
    print(f"-- {len(flags)} flags; {checked} functions checked, {len(skipped)} skipped for syntax errors; "
          f"{collecting} functions may collect")
    if args[1:] == ["--fixture"]:
        named = {f[1] for f in flags}
        functions_seen = {name for t in load(args[0]) for name, _, _ in functions(t)}
        expected = {name for name in functions_seen if name.startswith("bad_")}
        wrong = sorted(expected - named) + sorted(n for n in named if not n.startswith("bad_"))
        for name in wrong:
            print(f"FAIL {name}: {'not flagged' if name in expected else 'flagged'}")
        print(f"{len(functions_seen) - len(wrong)} passed, {len(wrong)} failed (check-roots fixture)")
        return 1 if wrong else 0
    if len(args) == 3:
        known_flags, known_skips = read_known(args[2])
        keys = {(f[0].rsplit("/", 1)[-1], f[1], f[2]): f for f in flags}
        new = [describe(f) for k, f in sorted(keys.items()) if k not in known_flags]
        new += [f"{file}:{function}: skipped for a syntax error" for file, function in sorted(skipped)
                if (file, function) not in known_skips]
        gone = [f"flag {' '.join(k)}" for k in sorted(known_flags) if k not in keys]
        gone += [f"skip {' '.join(k)}" for k in sorted(known_skips) if k not in skipped]
        for line in new:
            print(f"NEW {line}")
        for line in gone:
            print(f"GONE {line}: listed in {args[2]} but no longer found; remove it")
        if new:
            print("A new flag is a value from the heap read after a call that may collect, without a "
                  "root, as the rules above see it: root it, or list it with the reason it is safe. A new "
                  "skip is a function the check cannot parse: read it by hand.")
        return 1 if new or gone else 0
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
