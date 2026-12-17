"""Check and time THORN on stock Shen/JIT, with and without preparation."""
import argparse
from pathlib import Path
import re
import shutil
import statistics
import subprocess
import tempfile
import time

from independent import REPO, thorn_expected, thorn_ok


def cpu():
    import resource
    usage = resource.getrusage(resource.RUSAGE_CHILDREN)
    return usage.ru_utime + usage.ru_stime


def same_proof(original, other, source=None):
    """Only the bundled fixtures without ambiguous constants allow offsets."""
    if original == other:
        return True
    # A spelling such as c1 can be a user constant. Fail closed for unknown
    # inputs and fixtures that mention such names or construct symbols.
    if source is None or re.search(rb"[cfx][0-9]|\b(?:intern|concat|gensym)\b", source):
        return False
    names = rb"\b([cfx])([0-9]+)\b"
    left, right = re.split(names, original), re.split(names, other)
    prefixes = left[1::3]
    if left[::3] != right[::3] or prefixes != right[1::3]:
        return False
    offsets = {}
    for prefix, old, new in zip(prefixes, left[2::3], right[2::3]):
        shift = int(new) - int(old)
        if offsets.setdefault(prefix, shift) != shift:
            return False
    return True


def check_proof_offsets():
    reference = b"proof c10 f20 c11 x30 f20"
    for proof, expected in [
        (b"proof c1745 f1754 c1746 x31 f1754", True),
        (b"proof c1745 f1754 c1747 x31 f1754", False),
        (b"proof c1745 f1754 c1746 x31 f1755", False),
        (b"proof c1745 x1754 c1746 x31 x1754", False),
        (b"goal c1745 f1754 c1746 x31 f1754", False),
    ]:
        if same_proof(reference, proof, b"(kb-> [[p a]])") != expected:
            raise SystemExit(f"wrong generated-name comparison for {proof!r}")

    for prefix in (b"c", b"f", b"x"):
        left, right = prefix + b"1", prefix + b"2"
        for source in (None, b"(kb-> [[p " + left + b"]])", b"(<-kb [p " + right + b"])",
                       b'(intern (cn "c" "1"))'):
            if same_proof(b"(p " + left + b")", b"(p " + right + b")", source):
                raise SystemExit("accepted a changed proof constant")


def check_scan_fallback(prover, root):
    # Mixed clause shapes must fall back without asking to track a partial function.
    for mode in ("", "auto auto auto", "0 true auto"):
        config = ["-e", f"(thorn.memo.configure {mode})"] if mode else []
        out = subprocess.check_output(
            [prover, "eval", *config, "-e", "(thorn.defaults)", "-e", "(set thorn.*depth* 2)",
             "-e", "(kb-> [[all x [[[r x a] => [p a]] => [r a x]]]])", "-e", "(<-kb [p a])"],
            cwd=root, stdin=subprocess.DEVNULL, stderr=subprocess.STDOUT, text=True, timeout=30)
        if ("partial function" in out or "track " in out or "49 inferences," not in out
                or "[p a] is unproved" not in out):
            raise SystemExit(f"wrong scan fallback {mode or 'default'}: {out}")


def check_prolog_memory(prover, baseline, root, stock):
    # At 12 slots the timeout clause runs out of room, at 16 the child
    # cut does, and at 30 a hit used to hide a deeper allocation failure.
    source = (REPO / "tests/bench/thorn-horn-stress.shen").read_text()
    database, query = source.split("(<-kb")
    args = ["-e", database, "-e", "(set thorn.*depth* 5)"]
    for slots in (12, 16, 30):
        args.extend(["-e", f"(set shen.*prolog-memory* {slots})", "-e", "(<-kb" + query])

    rewrite = ["-e", "(set thorn.*depth* 8)", "-e", "(kb-> [[[p a] v [q b]] [a = b]])"]
    for slots in (13, 17):
        rewrite.extend(["-e", f"(set shen.*prolog-memory* {slots})", "-e", "(<-kb [p [f d]])"])

    # Install with the ordinary vector size, then shrink it. Ignoring
    # the offset unconditionally gives 5087 inferences instead of 3358.
    search = (REPO / "tests/bench/thorn-search-stress.shen").read_text()
    nonhorn = ["-e", search.split("(<-kb", 1)[0], "-e", "(set thorn.*depth* 8)",
               "-e", "(set shen.*prolog-memory* 37)", "-e", "(<-kb [~ [exists x [exists y [p d]]]])"]

    # Install with room for budget zero only, then grow the vector. Both
    # searches have enough free slots for that estimate. Observe the key
    # before storage, since a wrong key need not produce a hit.
    probe = """(define thorn.scan.miss Slot [Offset Budget | _] B L C Go ->
                 (do (output "KEY ~A ~A ~A~%" Budget Offset (<-address B 1)) (Go C)))"""
    out = subprocess.check_output(
        [prover, "eval", "-e", "(thorn.memo.configure 0 true auto)",
         "-e", "(set shen.*prolog-memory* 300)", *nonhorn[:2],
         "-e", "(set thorn.*depth* 1)", "-e", "(set shen.*prolog-memory* 1000)",
         "-e", probe, *nonhorn[-2:]], cwd=root, text=True, timeout=30)
    keys = re.findall(r"KEY (\d+) (\d+) (\d+)", out)
    if not (any(d == "0" and k == "0" and o != "0" for d, k, o in keys)
            and any(d == "1" and k == o != "0" for d, k, o in keys)):
        raise SystemExit(f"wrong offsets across the scan depth bound: {keys}")

    def trace(cmd, cwd):
        out = "".join(subprocess.check_output([*cmd, *case], cwd=cwd, text=True, timeout=30)
                      for case in (args, rewrite, nonhorn))
        return re.findall(r"no room for a variable at (\d+)\s+run time: .*? secs\s+"
                          r"(\d+) inferences,", out)

    reference = trace([baseline, "eval", "-l", REPO / "tools/thorn-setup.shen"], stock)
    if reference != [("12", "10"), ("16", "19"), ("30", "297"), ("13", "49"), ("17", "53"),
                     ("37", "3358")]:
        raise SystemExit(f"unexpected stock Prolog exhaustion trace {reference}")
    for mode in ("", "auto auto auto", "0 true auto"):
        config = ["-e", f"(thorn.memo.configure {mode})"] if mode else []
        actual = trace([prover, "eval", *config], root)
        if actual != reference:
            raise SystemExit(f"wrong Prolog exhaustion trace {mode or 'default'} {actual}")


def check_literal_heads(prover, baseline, root, stock):
    # Three clauses agree on a literal. Check a match, a mismatch, a free
    # argument and a subsequent proof. Count actual depth cuts in the group.
    source = """(set thorn.*depth* 5)
                (kb-> [[[q b] => [p a]] [[q c] => [p a]] [[q d] => [p a]]
                       [p z] [[q f] v [r g]]])
                (<-kb [p a]) (<-kb [p b]) (<-kb [exists x [p x]]) (<-kb [p z])"""
    watch = """(set bench.calls 0)
               (set bench.batch (shen-jit.function thorn.scan.batch?))
               (define thorn.scan.batch?
                 S B L K R P X N Y ->
                   (let F (value bench.batch) Result (F S B L K R P X N Y)
                     (do (if (and Result (= P 12)) (set bench.calls (+ (value bench.calls) 1)) skip)
                         Result)))"""

    def run(cmd, cwd, *after):
        out = subprocess.check_output([*cmd, "-e", "begin-queries", "-e", source, *after],
                                      cwd=cwd, text=True, timeout=30)
        output = out.split("begin-queries", 1)[1].splitlines()
        lines = [x for x in output if "inferences," in x or x.endswith(" is unproved") or x in ("true", "false")]
        if sum("inferences," in x for x in lines) != 4:
            raise SystemExit(f"missing literal head query result {lines}")
        proofs = []
        for i in range(1, 5):
            path = cwd / f"proof-{i}"
            proofs.append(path.read_bytes())
            path.unlink()
        return lines, proofs

    ref, proofs = run([baseline, "eval", "-l", REPO / "tools/thorn-setup.shen", *AUDIT], stock)
    for mode in ("", "auto auto auto", "0 true auto"):
        config = ["-e", f"(thorn.memo.configure {mode})"] if mode else []
        check = '(if (> (value bench.calls) 0) ok (error "missing literal depth cut"))'
        lines, got = run([prover, "eval", *AUDIT, *config, "-e", watch], root, "-e", check)
        if lines != ref or not all(same_proof(a, b, source.encode()) for a, b in zip(proofs, got)):
            raise SystemExit(f"literal head search changed in {mode or 'default'}")


def check_lock_guard(prover, root):
    # Simulate a predicate that closes the already-open lock without calling
    # the continuation. An exhausted search with an open lock is the control.
    probe = """(define bench.lock-probe Closes ->
                   (let _ (set thorn.memo.capacity 4)
                        Table (set thorn.memo.cache (shen.dict 4))
                        _ (set thorn.memo.orig (/. S T H D M R B L K C
                                                  (if Closes (shen.lock K L) false)))
                        L (address-> (absvector 3) 1 true)
                        Result (thorn.memo.miss 0 0 0 0 0 0 0 L 1
                                 (freeze (error "unexpected continuation")) [test])
                     [Result (shen.unlocked? L) (shen.dict-count Table)]))
                 (let Open (bench.lock-probe false) Closed (bench.lock-probe true)
                   (if (and (= Open [false true 1]) (= Closed [false false 0]))
                       ok (error "wrong cache behavior after lock transition")))"""
    subprocess.run([prover, "eval", "-e", probe], cwd=root, check=True,
                   stdout=subprocess.DEVNULL, timeout=60)


def check_hypotheses(prover, baseline, root, stock):
    # Exercise failed bindings, success, backtracking and both lock owners.
    # A loop must wait for all same-sign hypotheses, even if it occurs first.
    probe = """(kb-> [[[p z z] v [q z]]])
    (set thorn.*show?* false)
    (set thorn.*timeout* (+ (get-time unix) 1000000))
    (set thorn.scan.active true)
    (define bench.walk
      H Accept ->
        (let B (shen.prolog-vector)
             X (shen.newpv B)
             R (shen.newpv B)
             L (address-> (address-> (absvector 3) 1 true) 2 77)
             _ (set shen.*infs* 0)
             _ (set bench.trace [])
             Result (p true X b (subst X slot H) 0 0 R B L 1
                      (freeze (do (set bench.trace [[(shen.deref X B) (shen.deref R B) (inferences)]
                                                    | (value bench.trace)])
                                  (if (number? Accept) (shen.lock Accept L) Accept))))
          [Result (value bench.trace) (inferences) (shen.deref X B) (shen.deref R B)
           (shen.unlocked? L) (<-address L 2)]))
    (bench.walk [[p true a c] [p true d b]] true)
    (bench.walk [[p true a b] [p true d b]] false)
    (bench.walk [[p false slot b] [p true d b]] true)
    (bench.walk [[p true d b] [p false slot b]] false)
    (bench.walk [[p true a c] [p true d b]] 3)
    (bench.walk [[p true a b] [p true d b]] 2)
    (bench.walk [] false)
    (set thorn.*complexity* 15)
    (bench.walk [[p true a c] [p true d b]] true)
    (bench.walk [[p true a c] [p true d b]] false)"""
    loop = "(set thorn.*depth* 2) (kb-> [[[p a] v [q a]] [[~ [q a]] v [~ [p a]]]]) (<-kb [p a])"
    # An unrecorded name resolves against hypotheses. It is never a
    # computed call, even next to a compiled predicate in the same goal.
    mixed = "[[absent a] => [[p a] & [absent a]]]"
    guard = f"""(if (and (thorn.scan.eligible? {mixed})
                         (not (thorn.scan.eligible? [p a b]))
                         (not (thorn.scan.eligible? [call a]))
                         (not (thorn.scan.eligible? [a = b]))
                         (not (thorn.scan.axiom? [absent a] [p q])))
                     ok (error "wrong predicate eligibility"))"""
    traces = []
    path = root / "hypotheses.shen"
    path.write_text(probe)
    for cmd, cwd in [([baseline, "eval", "-l", REPO / "tools/thorn-setup.shen"], stock),
                     ([prover, "eval"], root)]:
        out = subprocess.check_output([*cmd, "-l", path], cwd=cwd, text=True, timeout=30)
        traces.append([line for line in out.splitlines() if line.startswith(("[true ", "[false "))])
        out = subprocess.check_output([*cmd, *AUDIT, "-e", loop], cwd=cwd, text=True, timeout=30)
        if not thorn_ok(["98 inferences", "[p a] is unproved"])(out) or (cwd / "proof-1").read_bytes():
            raise SystemExit("opposite-sign loop changed")
        (cwd / "proof-1").unlink()
        extra = [] if cwd == stock else ["-e", guard]
        out = subprocess.check_output([*cmd, *AUDIT, "-e", "(kb-> [[p a] [q b]])",
                                       *extra, "-e", f"(<-kb {mixed})"], cwd=cwd, text=True, timeout=30)
        proof = (cwd / "proof-1").read_bytes()
        (cwd / "proof-1").unlink()
        if cwd == stock:
            reference = proof
        if not thorn_ok(["137 inferences"])(out) or not proof or proof != reference:
            raise SystemExit("hypothesis-only predicate changed the proof")
    if len(traces[0]) != 9 or traces[0] != traces[1]:
        raise SystemExit(f"hypothesis continuation changed: {traces}")


def check_lowering(prover, root):
    # A single Horn predicate can already have the shared prefix even
    # at zero capacity. A second split on that prefix enters the debugger.
    out = subprocess.check_output(
        [prover, "eval", "-e", "(kb-> [[p a] [all x [[p x] => [p b]]]])"],
        cwd=root, stdin=subprocess.DEVNULL, stderr=subprocess.STDOUT, text=True, timeout=30)
    if out.strip() != "compiled":
        raise SystemExit(f"unexpected single-predicate compiler output: {out}")
    # Compare the complete definition and the *next* generated name. The
    # latter can become a Skolem constant in a later query.
    probe = """(set bench.lower (shen-jit.function thorn.scan.lower))
    (set bench.renamer (shen-jit.function thorn.scan.rename))
    (set bench.renamed false)
    (define thorn.scan.rename
      X Env -> (do (set bench.renamed true) ((value bench.renamer) X Env)))
    (set bench.checked 0)
    (define thorn.scan.lower
      X -> (let Start (value shen.*gensym*)
                Actual ((value bench.lower) X)
                End (value shen.*gensym*)
                _ (set shen.*gensym* Start)
                Expected (shen.shen->kl-h X)
             (if (and (= Actual Expected) (= End (value shen.*gensym*)))
                 (do (set bench.checked (+ 1 (value bench.checked))) Actual)
                 (error "different THORN lowering"))))
    (kb-> [[edge a b] [all x [all y [[edge x y] => [path x y]]]]
           [all x [all y [all z [[[edge x z] & [path z y]] => [path x y]]]]]])
    (if (and (value bench.renamed) (>= (value bench.checked) 2))
        ok (error "missed generated rules"))
    (thorn.scan.lower (protect [define bench.shadow X B L K C ->
        [let K [+ K 1] [let X [lambda Y [C X Y]] [lambda K [X K]]]]]))
    (set bench.renamed false)
    (thorn.scan.lower (protect [define bench.literal B L K C ->
        [let K [+ K 1] [protect Y]]]))
    (if (value bench.renamed) (error "renamed protected variable") ok)"""
    subprocess.run([prover, "eval", "-e", probe], cwd=root, check=True,
                   stdout=subprocess.DEVNULL, timeout=30)


def check_dispatch(prover, baseline, root, stock):
    # Both the definition and its curried lambda form can change after kb->.
    # A second database must never use the first one's direct calls.
    db = "(kb-> [[r a] [all x [[r x] => [q x]]] [pair a b] [triple a b a]])"
    large = "(kb-> [" + " ".join(f"[rel{i} a]" for i in range(17)) + "])"
    fallback = ["-e", "(set bench.original (shen-jit.function thorn.running-F))", "-e", large,
                "-e", """(if (and (shen-jit.same? (value bench.original) (shen-jit.function thorn.running-F))
                                  (thorn.scan.eligible? [rel16 a]))
                              ok (error "wrong large database dispatch"))"""]
    subprocess.run([prover, "eval", *fallback], cwd=root, check=True, stdout=subprocess.DEVNULL, timeout=30)
    # The kernel dispatches large databases through fn. Closed images
    # recreate its curried form on demand, so exercise a second query.
    source = root / "large.shen"
    exe = root / ("large" + prover.suffix)
    source.write_text(large + """
        (<-kb (if (trap-error (do (get rel16 shen.lambda-form (value *property-vector*)) true)
                              (/. E false))
                  (error "premature lambda form") [rel16 a]))
        (<-kb (if (thorn.scan.eligible? [rel16 a]) [rel16 a]
                  (error "lost closed dispatch after first query")))
        (<-kb (do (put rel16 shen.lambda-form (fn hd) (value *property-vector*))
                  (if (thorn.scan.eligible? [rel16 a])
                      (error "ignored replaced form") [rel15 a])))""")
    subprocess.run([prover, "script", REPO / "tools/thorn-compile.shen", "--closed", source, exe],
                   cwd=root, check=True, stdout=subprocess.DEVNULL, timeout=30)
    subprocess.run([exe], cwd=root, check=True, stdout=subprocess.DEVNULL, timeout=30)
    subprocess.run([prover, "eval", "-e", db, "-e", "(update-lambda-table r 11)",
                    "-e", '(if (thorn.scan.eligible? [q a]) (error "changed arity") ok)'],
                   cwd=root, check=True, stdout=subprocess.DEVNULL, timeout=30)
    changed = "(put q shen.lambda-form (fn hd) (value *property-vector*))"
    replaced = "(kb-> [[r b] [all x [[r x] => [q x]]]])"
    for edit, goal in [("", "[q a]"), ("", "[pair a b]"), ("", "[triple a b a]"),
                       (changed, "[q a]"), ("(define q X -> X)", "[q a]"),
                       (replaced, "[q b]"), ("", "[q a b]")]:
        args = ["-e", db] + (["-e", edit] if edit else [])
        query = ["-e", f"(<-kb {goal})"]
        eligible = "true" if not edit and goal != "[q a b]" else "false"
        guard = f"""(if (and (= (thorn.scan.eligible? {goal}) {eligible})
                             (= 1 (occurrences thorn.scan.check (ps thorn.scan.start))))
                        ok (error "wrong direct call guard"))"""
        direct = ["-e", '(define thorn.apply F X -> (error "missed direct call"))'] if eligible == "true" else []
        for cmd, cwd in [([baseline, "eval", "-l", REPO / "tools/thorn-setup.shen", *args], stock),
                         ([prover, "eval", *args, "-e", guard, *direct], root)]:
            proof = cwd / "prf.txt"
            proof.unlink(missing_ok=True)
            out = subprocess.check_output([*cmd, *query], cwd=cwd, text=True, timeout=30)
            lines = re.findall(r"^.*(?: inferences,| is unproved)", out, re.M)
            result = lines, proof.read_bytes()
            proof.unlink()
            if cwd == stock:
                reference = result
            elif not lines or result != reference:
                raise SystemExit(f"changed THORN call after {edit} on {goal}")


def check_discarded_predicate(prover, baseline, root, stock):
    # q is recorded before THORN discards the tautology that defines it.
    database = ["-e", "(kb-> [[[q a] => [q a]] [[r a] v [p a]]])"]
    query = ["-e", "(<-kb [p a])"]
    stock_host = [baseline, "eval", "-l", REPO / "tools/thorn-setup.shen"]
    reference = subprocess.check_output([*stock_host, *AUDIT, *database, *query],
                                        cwd=stock, text=True, timeout=30)
    check = thorn_ok(["565 inferences", "[p a] is unproved"])
    if not check(reference) or (stock / "proof-1").read_bytes():
        raise SystemExit("unexpected stock result for the discarded predicate")
    unused = """(if (and (element? q (value thorn.*predicates*))
                          (= [] (value thorn.scan.entries))
                          (not (value thorn.memo.ready)))
                     ok (error "installed cache for an undefined predicate"))"""
    # No validated search is possible here. Even constructing the terms
    # for a speculative scan would repeat work before falling back.
    forbid_scan = """(define thorn.scan.check S D M R B L ->
                         (error "scanned an ineligible database"))"""
    for depth, late in (("auto", "auto"), ("0", "true")):
        configure = ["-e", f"(thorn.memo.configure {depth} {late} auto)"]
        out = subprocess.check_output([prover, "eval", *AUDIT, *configure, *database,
                                       "-e", unused, "-e", forbid_scan, *query], cwd=root, text=True, timeout=30)
        if not check(out) or (root / "proof-1").read_bytes():
            raise SystemExit(f"wrong result for the discarded predicate at depth {depth}")
        (root / "proof-1").unlink()
    (stock / "proof-1").unlink()

    # A discarded name must not become a closed dispatch requirement.
    (root / "discarded.shen").write_text(database[1] + "\n" + query[1])
    for closed in (False, True):
        for cache in (False, True):
            exe = root / (f"discarded-{closed}-{cache}" + prover.suffix)
            cmd = [prover, "script", REPO / "tools/thorn-compile.shen"]
            if closed:
                cmd.append("--closed")
            if cache:
                cmd.append("--cache")
            subprocess.run([*cmd, "discarded.shen", exe], cwd=root, check=True,
                           stdout=subprocess.DEVNULL, timeout=30)
            out = subprocess.check_output([exe], cwd=root, text=True, timeout=30)
            if not check(out) or (root / "prf.txt").read_bytes():
                raise SystemExit(f"wrong discarded predicate result for {exe.name}")
            (root / "prf.txt").unlink()


def check_equation_rule(prover, baseline, root, stock):
    # The index cannot reject b. Search and proof replay each need
    # the subterms once, even when the kernel must try the equation.
    probe = """(set bench.terms (shen-jit.function thorn.subterms))
    (set bench.count 0)
    (define thorn.subterms
      X -> (do (set bench.count (+ 1 (value bench.count))) ((value bench.terms) X)))
    (set thorn.*depth* 6)
    (kb-> [[p a] [a = b]])
    (if (and (<-kb [p b]) (= 2 (value bench.count))) ok (error "unexpected rewrite traversal"))"""
    subprocess.run([prover, "eval", "-e", probe], cwd=root, check=True,
                   stdout=subprocess.DEVNULL, timeout=30)
    # Treating the index of unconditional equations as complete gives 86.
    cases = [("(set thorn.*depth* 2) (kb-> [[[p a] v [d = e]]])", "(<-kb [p d])",
              ["90 inferences", "[p d] is unproved"], False, False),
             ("(set thorn.*depth* 6) (kb-> [[[p a] v [d = e]] [p b] [c = b]])", "(<-kb [p c])",
              ["127 inferences"], True, False),
             ("(set thorn.*complexity* 15) (set thorn.*depth* 6) "
              "(kb-> [[all x [[q x] => [d = [g x]]]] [all x [[q x] v [p x x]]] [q a] [p a b] [[g d] = b]])",
              "(<-kb [[q a] => [q d]])", ["8456 inferences", "[[q a] => [q d]] is unproved"], False, False)]
    # At depth six the repeated failures have different free offsets.
    # Keep that regression and exercise a same-offset hit at depth eight.
    db, query, expected, proved, _ = cases[-1]
    cases.append((db.replace("*depth* 6", "*depth* 8"), query,
                  ["37961 inferences", expected[1]], proved, True))
    guard = """(if (and (cons? (value thorn.scan.entries)) (= false (value thorn.rw.roots)))
                   true (error "expected search with unindexed equality"))"""
    modes = [([baseline, "eval", "-l", REPO / "tools/thorn-setup.shen"], stock, [], False)]
    for config in ("", "auto auto auto", "0 true auto"):
        args = ["-e", f"(thorn.memo.configure {config})"] if config else []
        modes.append(([prover, "eval", *args], root, ["-e", guard], bool(config)))
    for db, query, expected, proved, reuse in cases:
        for cmd, cwd, check, cached in modes:
            verify = []
            if reuse and cached:
                verify = ["-e", '(if (> (value thorn.memo.hits) 0) true (error "no equation cache hit"))']
            out = subprocess.check_output([*cmd, *AUDIT, "-e", db, *check, "-e", query, *verify],
                                          cwd=cwd, text=True, timeout=30)
            proof = (cwd / "proof-1").read_bytes()
            (cwd / "proof-1").unlink()
            if cwd == stock:
                reference = proof
            if not thorn_ok(expected)(out) or bool(proof) != proved or proof != reference:
                raise SystemExit(f"wrong conditional equation result for {cmd} on {db}")


def check_late_probes(prover, root):
    # Seed 1, draw 5499, last query at reduced depth. The nested terms
    # grow on every step and no two failures share a key.
    problem = """(set thorn.*depth* 9)
        (kb-> [[all x [p d]] [all x [all y [exists z [p z]]]]
               [all x [all y [[[[r a d] => [q y]] v [all z [p b]]] =>
                              [[p x] & [exists z [q [h [h z y] z]]]]]]]])
        (<-kb [all x [[q x] v [~ [q a]]]])"""
    calls = []
    for capacity in ("auto", "8192"):
        out = subprocess.check_output(
            [prover, "eval", "-e", f"(thorn.memo.configure 0 true {capacity})", "-e", problem,
             "-e", "(value thorn.memo.calls)"], cwd=root, text=True, timeout=30)
        if "92321 inferences," not in out or "is unproved" not in out:
            raise SystemExit(f"wrong cold search at capacity {capacity}: {out}")
        calls.append(int(out.strip().splitlines()[-1]))
    if not 0 < calls[0] < calls[1] // 2:
        raise SystemExit(f"expected fewer late probes with automatic capacity: {calls}")

    # The second stress query finds a late hit before the sample expires.
    database = (REPO / "tests/bench/thorn-search-stress.shen").read_text().split("(<-kb", 1)[0]
    out = subprocess.check_output(
        [prover, "eval", "-e", "(thorn.memo.configure 0 true auto)", "-e", database,
         "-e", "(set thorn.*depth* 8)", "-e", "(<-kb [~ [exists x [exists y [p d]]]])",
         "-e", """(if (and (> (value thorn.memo.hits) 0) (value thorn.scan.late)
                           (= 0 (value thorn.scan.sample)))
                      ok (error "lost late reuse"))"""], cwd=root, text=True, timeout=30)
    if "6336 inferences," not in out:
        raise SystemExit(f"wrong late reuse search: {out}")


def check_cache(prover, root, problems):
    proof = root / "prf.txt"
    source = problems / "Problems/schubert.shen"
    # Reenter through a callback while the outer search owns the table.
    # THORN catches the error and reports it as a failed query.
    for call, message in (("(<-kb [p a])", "nested THORN search"),
                          ("(kb-> [[p b]])", "cannot replace a database")):
        out = subprocess.check_output([
            prover, "eval", "-e", "(thorn.memo.configure auto auto auto)",
            "-e", "(kb-> [[p a]])",
            "-e", f"(define thorn.timeout? -> (do {call} false))",
            "-e", "(<-kb [p a])",
            "-e", """(if (and (not (value thorn.scan.active)) (= [] (value thorn.memo.cache)))
                         ok (error "search state leaked"))""",
            "-e", "(define thorn.timeout? -> false)",
            "-e", "(<-kb [p a])"], cwd=root, text=True, timeout=30)
        if message not in out or out.count("[p a] is unproved") != 1 or not proof.read_bytes():
            raise SystemExit(f"nested call damaged the outer database: {out}")
        proof.unlink()
    # Facts retain the original clause tail and the shared search prefix.
    # A deadline changed after compilation must disable the shortcuts.
    subprocess.run([prover, "eval", "-e", "(kb-> [[p a] [q b]])",
                    "-e", """(if (and (thorn.memo.eligible? [p a])
                                      (= 1 (occurrences thorn.show (ps p)))
                                      (= 0 (occurrences thorn.scan.fact (ps p))))
                                 ok (error "unexpected fact specialization"))""",
                    "-e", "(set thorn.*time-allowed* 1)",
                    "-e", '(if (thorn.memo.eligible? [p a]) (error "ignored deadline") ok)'],
                   cwd=root, check=True, stdout=subprocess.DEVNULL, timeout=30)
    # The default specializes validated searches without a failure table.
    for name, pred, guard in (("schubert", "eats", "thorn.scan.start"), ("ec", "p", "thorn.memo.skip?")):
        check = f"""(if (and (= 0 (value thorn.memo.capacity))
                              (not (value thorn.scan.active))
                              (= [] (value thorn.memo.cache))
                              (> (occurrences {guard} (ps {pred})) 0)
                              (= 0 (occurrences thorn.memo.cache (ps {pred})))
                              (not (trap-error (do (value thorn.memo.calls) true) (/. E false))))
                         ok (error "wrong default specialization"))"""
        subprocess.run([prover, "eval", "-l", problems / f"Problems/{name}.shen", "-e", check],
                       cwd=root, check=True, stdout=subprocess.DEVNULL, timeout=60)
        proof.unlink()
    default = [prover, "eval", "-e", "(thorn.memo.configure auto auto 0)", "-l", source,
               "-e", """(if (and (= 0 (value thorn.memo.capacity))
                                  (= [] (value thorn.memo.cache))
                                  (= [] (value thorn.scan.entries))
                                  (= 0 (occurrences thorn.scan.check (ps eats)))
                                  (= 0 (occurrences thorn.scan.start (ps eats)))
                                  (not (trap-error (do (value thorn.memo.search) true) (/. E false))))
                             ok (error "cache code installed without opt-in"))"""]
    out = subprocess.check_output(default, cwd=root, text=True, timeout=60)
    if not proof.read_bytes() or out.count("5088693 inferences,") != 1:
        raise SystemExit("Schubert default cache check failed")

    reference = None
    for capacity in ("auto", "1"):
        options = ["-e", f"(thorn.memo.configure auto auto {capacity})"]
        cmd = [prover, "eval", *options, "-l", source,
               "-e", """(let Hits (value thorn.memo.hits)
                       _ (if (= [] (value thorn.memo.cache)) ok (error "leaked cache"))
                       _ (if (and (not (value thorn.memo.ready)) (cons? (value thorn.scan.entries)))
                             ok (error "missing non-Horn cache wrappers"))
                       _ (<-kb (steamroller))
                       Late (trap-error (do (thorn.memo.configure auto auto auto) false) (/. E true))
                    (if (and Late (= Hits (value thorn.memo.hits)) (= [] (value thorn.memo.cache)))
                        Hits (error "wrong second search")))"""]
        proof.unlink()
        out = subprocess.check_output(cmd, cwd=root, text=True, timeout=60)
        hits = int(out.strip().splitlines()[-1])
        data = proof.read_bytes()
        if reference is None:
            reference = data
        if not data or data != reference or out.count("5088693 inferences,") != 2 or hits <= 0:
            raise SystemExit(f"Schubert cache check failed at capacity {capacity}")

    # A fact and rules of lengths one and two must keep distinct budgets.
    mixed = """(set thorn.*depth* 7)
               (kb-> [[p a] [all x [[p [g x]] => [p x]]]
                      [all x [[[p [g x]] & [p a]] => [p x]]]])
               (<-kb [p b])"""
    cmd = [prover, "eval", "-e", "(thorn.memo.configure 0 true auto)", "-e", mixed,
           "-e", """(if (and (= 1 (value thorn.memo.step)) (> (value thorn.memo.hits) 0))
                         ok (error "mixed Horn depth bands"))"""]
    proof.unlink()
    out = subprocess.check_output(cmd, cwd=root, text=True, timeout=30)
    if not thorn_ok(["1933 inferences", "[p b] is unproved"])(out) or proof.read_bytes():
        raise SystemExit("mixed Horn search changed")

    # EC is a unary Horn problem whose child depth advances in steps of two.
    source = problems / "Problems/ec.shen"
    proof.unlink()
    # Proofs alone cannot detect dormant cache checks in the default predicate.
    cmd = [prover, "eval", "-e", "(thorn.memo.configure auto auto 0)", "-l", source, "-e",
           """(let Code (ps p)
                (if (and (= 0 (occurrences thorn.memo.skip? Code))
                         (= 0 (occurrences thorn.memo.cache Code)))
                    true (error "cache checks in default Horn search")))"""]
    out = subprocess.check_output(cmd, cwd=root, text=True, timeout=60)
    reference = proof.read_bytes()
    if not reference or out.count("4144451 inferences,") != 1:
        raise SystemExit("EC default cache check failed")
    proof.unlink()
    cmd = [prover, "eval", "-e", "(thorn.memo.configure auto auto auto)", "-l", source,
           "-e", """(if (and (value thorn.memo.ready) (= 2 (value thorn.memo.step))
                         (> (occurrences thorn.memo.skip? (ps p)) 0)
                         (> (occurrences thorn.scan.active (ps p)) 0))
                       (value thorn.memo.hits) (error "missing Horn depth bands"))"""]
    out = subprocess.check_output(cmd, cwd=root, text=True, timeout=60)
    if (not same_proof(reference, proof.read_bytes(), source.read_bytes()) or out.count("4144451 inferences,") != 1
            or int(out.strip().splitlines()[-1]) <= 0):
        raise SystemExit("EC cache check failed")


# THORN prints exceptions and returns false, just like an exhausted search.
# In the audit only, replace its outer trap with an eager call so errors
# propagate to the process. Number files to preserve intermediate proofs.
AUDIT_QUERY = """(let Body (ps <-kb) Trap (intern "trap-error")
                   Path [cn "proof-" [str [set bench.proof [+ 1 [value bench.proof]]]]]
                (if (and (= 1 (occurrences Trap Body)) (= 1 (occurrences "prf.txt" Body)))
                    (eval-kl (subst bench.strict Trap (subst Path "prf.txt" Body)))
                    (error "check THORN audit against this kernel")))"""
AUDIT = ["-e", "(set bench.proof 0)", "-e", "(define bench.strict X _ -> X)", "-e", AUDIT_QUERY]


def problem_cases():
    """Kernel suite expectations plus all three stock meaning.shen queries."""
    cases = thorn_expected()
    cases["meaning"] = [f"{n} inferences" for n in (56646, 58700, 80262400)]
    return cases


def bench_search_stress(prover, baseline, root, stock, clock, rounds, cache):
    options = ["-e", "(thorn.memo.configure auto auto auto)"] if cache else []
    jobs = [
        ("stock", stock, [baseline, "eval", "-l", REPO / "tools/thorn-setup.shen"]),
        ("specialized", root, [prover, "eval", *options]),
    ]
    for file, expected in [
        ("thorn-search-stress.shen", ["203", "544553995", "138178613", "203"]),
        ("thorn-horn-stress.shen", ["429736103"]),
    ]:
        print(file, flush=True)
        time_search(jobs, REPO / "tests/bench" / file, expected, clock, rounds)


def time_search(jobs, source, expected, clock, rounds):
    samples = {name: [] for name, _, _ in jobs}
    unproved = None
    for i in range(rounds):
        for name, cwd, cmd in (jobs if i % 2 == 0 else reversed(jobs)):
            for old in cwd.glob("proof-*"):
                old.unlink()
            start = clock()
            out = subprocess.check_output([*cmd, *AUDIT, "-l", source], cwd=cwd,
                                          text=True, timeout=120)
            samples[name].append(clock() - start)
            goals = [line for line in out.splitlines() if line.endswith(" is unproved")]
            if unproved is None:
                unproved = goals
            proofs = sorted(cwd.glob("proof-*"))
            if (re.findall(r"^(\d+) inferences,", out, re.M) != expected
                    or len(goals) != len(expected) or goals != unproved
                    or len(proofs) != len(expected) or any(proof.read_bytes() for proof in proofs)):
                raise SystemExit(f"{source.name} ({name}): search stress result changed")
    for name, seconds in samples.items():
        print(f"{name}: median {statistics.median(seconds):.3f} s "
              f"({', '.join(f'{sample:.3f}' for sample in seconds)})")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--prover", type=Path, default=REPO / "build/shen-jit-thorn")
    parser.add_argument("--baseline", type=Path, default=REPO / "build/shen-jit-stlib")
    parser.add_argument("--kernel", type=Path, default=REPO / ".deps/kernel")
    parser.add_argument("--rounds", type=int, default=4)
    parser.add_argument("--cpu", action="store_true", help="use child CPU time on Unix")
    parser.add_argument("--cache", action="store_true", help="opt in to failure caching")
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--search-stress", action="store_true",
                      help="time non-Horn and Horn searches with cache off by default")
    mode.add_argument("--audit", action="store_true",
                      help="number proof files and compare every query without timing")
    args = parser.parse_args()
    if args.audit:
        check_proof_offsets()
        args.rounds = 1
    if args.rounds < 1:
        parser.error("need at least one round")
    clock = cpu if args.cpu else time.perf_counter
    prover = args.prover.resolve()
    problems = args.kernel.resolve() / "lib/thorn"
    cases = problem_cases()
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        stock = root / "stock"
        stock.mkdir()
        for file in ("datatypes.shen", "THORN20.shen"):
            shutil.copyfile(problems / file, stock / file)
        if args.search_stress:
            print("Child CPU seconds" if args.cpu else "Wall seconds")
            bench_search_stress(prover, args.baseline.resolve(), root, stock, clock,
                                args.rounds, args.cache)
            return
        if args.audit:
            audited = root / ("audit.exe" if prover.suffix == ".exe" else "audit")
            subprocess.run([prover, "eval", *AUDIT, "-e",
                            f'(shen-jit.save-executable "{audited.name}" [])'],
                           cwd=root, check=True, stdout=subprocess.DEVNULL, timeout=60)
            prover = audited
        compiler = [prover, "script", REPO / "tools/thorn-compile.shen"]
        if args.cache:
            compiler += ["--cache"]
        source_options = ["-e", "(thorn.memo.configure auto auto auto)"] if args.cache else []
        proof = root / ("proof-1" if args.audit else "prf.txt")
        for text, message in [
            ("(thorn.defaults)", "expected a final sequence"),
            ("(<-kb [p]) (thorn.defaults)", "expected only unary <-kb queries"),
            ("(do (<-kb [p]) true)", "expected top-level <-kb queries"),
            ("(<-kb (do (<-kb [p a]) [p a]))", "expected only unary"),
            ("(<-kb [p a]) (<-kb (do (<-kb [p b]) [p a]))", "expected only unary"),
            ("(defmacro inner [nested-goal] -> [do [<-kb [p a]] [p a]]) "
             "(<-kb (nested-goal))", "expected only unary"),
        ]:
            (root / "bad.shen").write_text(text)
            proc = subprocess.run([*compiler, "bad.shen", "bad"], cwd=root,
                                  capture_output=True, timeout=30)
            if (not proc.returncode or message.encode() not in proc.stderr
                    or (root / "bad").exists() or proof.exists()):
                raise SystemExit(f"wrong rejection for {text}: {proc.stderr!r}")
        proc = subprocess.run([*compiler, "bad.shen", "./bad.shen"], cwd=root,
                              capture_output=True, timeout=30)
        if (not proc.returncode or b"a new output file" not in proc.stderr
                or (root / "bad.shen").read_text() != text):
            raise SystemExit("expected rejection of aliased input")
        (root / "create.shen").write_text(
            '(write-to-file "target" "keep") (kb-> [[p a]]) (<-kb [p a])')
        for flags in ([], ["--closed"]):
            proc = subprocess.run([*compiler, *flags, "create.shen", "target"], cwd=root,
                                  capture_output=True, timeout=30)
            target = root / "target"
            if (not proc.returncode or b"setup created" not in proc.stderr
                    or target.read_bytes() != b"keep" or proof.exists()):
                raise SystemExit("failed to preserve output created by setup")
            target.unlink()
        # The database names must not authorize unrelated computed calls.
        (root / "dynamic.shen").write_text(
            "(kb-> [[p a]])\n(define make-query X -> ((fn X) a))\n"
            "(<-kb (make-query (value some-name)))\n")
        proc = subprocess.run([*compiler, "--closed", "dynamic.shen", "dynamic"], cwd=root,
                              text=True, capture_output=True, timeout=30)
        if (not proc.returncode or "--dispatch make-query" not in proc.stderr
                or (root / "dynamic").exists() or proof.exists()):
            raise SystemExit("expected closed build to reject dynamic theorem constructor")
        if not args.audit:
            check_scan_fallback(prover, root)
            check_prolog_memory(prover, args.baseline.resolve(), root, stock)
            check_literal_heads(prover, args.baseline.resolve(), root, stock)
            check_lock_guard(prover, root)
            check_hypotheses(prover, args.baseline.resolve(), root, stock)
            check_lowering(prover, root)
            check_dispatch(prover, args.baseline.resolve(), root, stock)
            check_discarded_predicate(prover, args.baseline.resolve(), root, stock)
            check_equation_rule(prover, args.baseline.resolve(), root, stock)
            check_late_probes(prover, root)
            check_cache(prover, root, problems)
            # A deferred goal must expand macros as in load. The second goal
            # checks whether the first used caching in the saved executable.
            text = (problems / "Problems/schubert.shen").read_text()
            goal = "(<-kb (steamroller))"
            if goal not in text:
                raise SystemExit("missing Steamroller goal")
            for cache in (False, True):
                enabled = "true" if cache else "false"
                macro = text.replace(goal, f"""(<-kb (cases true (steamroller)))
                    (<-kb (let Hits (trap-error (value thorn.memo.hits) (/. E 0))
                            (if (= (> Hits 0) {enabled})
                                (steamroller) (error "wrong standalone cache mode"))))""")
                (root / "macro.shen").write_text(macro)
                exe = root / (f"macro-{enabled}" + prover.suffix)
                proof.unlink()
                cmd = [prover, "script", REPO / "tools/thorn-compile.shen", "--closed"]
                if cache:
                    cmd.append("--cache")
                subprocess.run([*cmd, "macro.shen", exe], cwd=root,
                               check=True, stdout=subprocess.DEVNULL, timeout=60)
                if proof.exists():
                    raise SystemExit("macro query ran during compilation")
                out = subprocess.check_output([exe], cwd=root, text=True, timeout=60)
                if out.count("5088693 inferences,") != 2 or not proof.read_bytes():
                    raise SystemExit("wrong deferred macro result")
            print("Child CPU ms" if args.cpu else "Wall ms")
            print("problem mode build_ms bytes first_ms stock_ms specialized_source_ms standalone_ms")
        for name, lines in cases.items():
            source = problems / "Problems" / f"{name}.shen"
            source_bytes = source.read_bytes()
            jobs = {"stock": [args.baseline.resolve(), "eval", "-l",
                              REPO / "tools/thorn-setup.shen", *(AUDIT if args.audit else []), "-l", source],
                    "specialized_source": [prover, "eval", *source_options, "-l", source]}
            expected = [line for line in lines if line != "finished"]
            check = thorn_ok(expected)
            # THORN truncates prf.txt at each query, even an unproved one.
            proved = [i + 1 == len(expected) or not expected[i + 1].endswith(" is unproved")
                      for i, line in enumerate(expected) if line.endswith(" inferences")]
            files = ({f"proof-{i}": ok for i, ok in enumerate(proved, 1)}
                     if args.audit else {"prf.txt": proved[-1]})
            builds, oracle = {}, {}

            def measure(key):
                cwd = stock if key == "stock" else root
                for file in files:
                    if (cwd / file).exists():
                        (cwd / file).unlink()
                start = clock()
                out = subprocess.check_output(jobs[key], cwd=cwd, text=True, timeout=90)
                elapsed = (clock() - start) * 1000
                if not check(out):
                    raise SystemExit(f"{name} {key}: verdict or inference count changed")
                for file, required in files.items():
                    if not (cwd / file).is_file():
                        raise SystemExit(f"{name} {key}: missing {file}")
                    data = (cwd / file).read_bytes()
                    reference = oracle.setdefault((file, key), data)
                    if bool(data) != required or data != reference:
                        raise SystemExit(f"{name} {key}: wrong proof presence or unstable {file}")
                    if key != "stock" and not same_proof(oracle[file, "stock"], data, source_bytes):
                        raise SystemExit(f"{name} {key}: {file} differs from stock")
                return elapsed

            measure("stock")
            for mode, flags in [("full", []), ("closed", ["--closed"])]:
                executable = root / (name + "-" + mode + prover.suffix)
                if proof.exists():
                    proof.unlink()
                # Remove the compilation input before the executable first runs.
                with tempfile.TemporaryDirectory() as folder:
                    copy = Path(folder) / source.name
                    shutil.copyfile(source, copy)
                    start = clock()
                    proc = subprocess.run([*compiler, *flags, copy, executable], cwd=root,
                                          capture_output=True, text=True, timeout=90)
                    build = (clock() - start) * 1000
                if proof.exists() or " inferences," in proc.stdout:
                    raise SystemExit(f"{name} {mode}: compiler ran a query")
                if flags and name == "pelletier":
                    if not proc.returncode or "require a database" not in proc.stderr or executable.exists():
                        raise SystemExit("expected closed build to reject a missing database")
                    continue
                if proc.returncode:
                    raise SystemExit(proc.stderr)
                jobs[mode] = [executable]
                builds[mode] = [round(build, 2), executable.stat().st_size, round(measure(mode), 2)]
            samples = {key: [] for key in jobs}
            labels = list(jobs)
            for i in range(args.rounds):
                offset = i % len(labels)
                for key in labels[offset:] + labels[:offset]:
                    samples[key].append(measure(key))
            if args.audit:
                print(name, "queries checked per mode", len(files), flush=True)
                continue
            for mode, metrics in builds.items():
                print(name, mode, *metrics, *(round(statistics.median(samples[key]), 2)
                      for key in ("stock", "specialized_source", mode)), flush=True)


if __name__ == "__main__":
    main()
