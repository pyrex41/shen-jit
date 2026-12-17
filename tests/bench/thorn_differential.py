"""Exercise bounded THORN searches in fresh processes outside the fast suite."""
import argparse
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import random
import shutil
import subprocess
import tempfile

from thorn_compile import AUDIT, REPO, same_proof


def problem(seed):
    """Mix the original unary distribution with bounded relational searches."""
    rng = random.Random(seed)
    depth = rng.randrange(3, 7)
    a, b, c = rng.sample(list("abcde"), 3)
    family = seed % 8
    if seed % 16 == 1:
        left = rng.choice([a, b, c, "[g x]", "x"])
        right = rng.choice(["x", b, c, "[g x]"])
        eq = f"[{left} = {right}]"
        rule = rng.choice([f"[[q x] => {eq}]", f"[{eq} => [q x]]", f"[[p x {a}] v {eq}]", f"[~ {eq}]"])
        goal = rng.choice([f"[p {b} {a}]", f"[q [g {a}]]", f"[exists x [p x {c}]]", f"[[q {a}] => [q {c}]]"])
        return (f"(set thorn.*complexity* {rng.choice([8, 15, -1])}) (set thorn.*depth* {depth}) "
                f"(kb-> [[all x {rule}] [all x [[q x] v [p x x]]] [q {a}] [p {a} {b}] [[g {c}] = {b}]]) "
                f"(<-kb {goal})")
    if family < 2:
        return unary(seed)
    facts = [f"[p {a} {b}]", f"[p {b} {c}]", f"[q {c}]"]
    rules = ["[all x [all y [[p x y] => [q x]]]]",
             "[all x [all y [[p x y] => [p y x]]]]",
             "[all x [all y [all z [[[p x y] & [p y z]] => [p x z]]]]]",
             "[all x [[q x] => [p x x]]]",
             "[all x [[p x x] => [q [g x]]]]"]
    goal = rng.choice([f"[p {c} {a}]", "[exists x [p x x]]",
                       "[all x [exists y [p x y]]]", f"[q [g {a}]]"])
    if family == 2:
        facts.append("[all x [[p x x] v [q x]]]")
        goal = "[exists x [[p x x] & [q x]]]"
    elif family == 3:
        facts.extend([f"[[g {a}] = {b}]", "[all x [[q x] v [p x x]]]"])
        goal = f"[p {a} [g {rng.choice([a, c])}]]"
    elif family == 4:
        facts.extend(["[all x [[q x] <=> [~ [p x x]]]]", "[[gone a] => [gone a]]"])
        goal = f"[[q {a}] => [~ [p {a} {a}]]]"
    elif family == 5:
        facts = [f"[p {a}]", "[all x [[[p x] & [p x]] => [p [g x]]]]",
                 f"[all x [[[p x] & [p {c}]] => [p {b}]]]"]
        rules = ["[all x [[p [g x]] => [p x]]]", f"[[p {b}] => [p {c}]]"]
        goal = f"[p {c}]"
    elif family == 6:
        facts.append("[all x [[p [g x] x] v [q x]]]")
        goal = "[all x [exists y [[q x] => [p [g y] x]]]]"
    facts.extend(rng.sample(rules, rng.randint(1, min(3, len(rules)))))
    rng.shuffle(facts)
    source = f'(set thorn.*depth* {depth}) (kb-> [{" ".join(facts)}]) (<-kb {goal})'
    if family == 7:
        source += f" (<-kb {goal}) (kb-> [[p {a} {a}]]) (<-kb [p {a} {b}])"
    return source


def unary(seed):
    rng = random.Random(seed)
    predicates = "p" if seed % 2 else "pq"

    def atom(terms):
        term = rng.choice(terms)
        if rng.randrange(5) == 0:
            term = f"[g {term}]"
        return f"[{rng.choice(predicates)} {term}]"

    rules = [f'[{p} {rng.choice("abc")}]' for p in predicates]
    for _ in range(rng.randrange(1, 6)):
        a, b, c = [atom("abcxx") for _ in range(3)]
        choices = [f"[{a} => {b}]", f"[[{a} & {b}] => {c}]", f"[{a} => {c}]"]
        if seed % 2 == 0:
            choices.extend([f"[{a} v {b}]", f"[[~ {a}] <=> {b}]"])
        rule = rng.choice(choices)
        rules.append(f"[all x {rule}]" if "x" in rule else rule)
    goal = atom("abc")
    return f'(set thorn.*depth* {rng.randrange(3, 8)}) (kb-> [{" ".join(rules)}]) (<-kb {goal})'


def check(seed, stock, prover):
    source = problem(seed)
    hits = []
    with tempfile.TemporaryDirectory() as tmp:
        proofs = [Path(tmp) / f"proof-{i+1}" for i in range(source.count("(<-kb "))]
        for mode in ("stock", "default", "auto auto 0", "auto auto auto", "0 true auto"):
            cmd = [stock if mode == "stock" else prover, "eval", *AUDIT]
            if mode not in ("stock", "default"):
                cmd += ["-e", f"(thorn.memo.configure {mode})"]
            cmd += ["-e", source, "-e", "(trap-error (value thorn.memo.hits) (/. E 0))"]
            context = f"seed {seed}, {mode}: {source}"
            try:
                out = subprocess.check_output(cmd, cwd=tmp, text=True, timeout=8)
            except subprocess.SubprocessError as error:
                raise RuntimeError(context) from error
            lines = [line for line in out.splitlines() if "inferences," in line
                     or line.endswith(" is unproved") or line in ("true", "false")]
            if sum("inferences," in line for line in lines) != len(proofs) or not all(p.is_file() for p in proofs):
                raise SystemExit(f"missing result for {context}\n{out}")
            result = lines, [p.read_bytes() for p in proofs]
            for p in proofs:
                p.unlink()
            if mode == "stock":
                reference = result
            elif lines != reference[0] or not all(
                    same_proof(a, b, source.encode()) for a, b in zip(reference[1], result[1])):
                raise SystemExit(f"mismatch for {context}\n{reference!r}\n{result!r}")
            hits.append(int(out.splitlines()[-1]) > 0)
    return hits


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--start", type=int, default=0)
    parser.add_argument("--count", type=int, default=100)
    parser.add_argument("--jobs", type=int, default=1)
    parser.add_argument("--kernel", type=Path, default=REPO / ".deps/kernel")
    parser.add_argument("--prover", type=Path, default=REPO / "build/shen-jit-thorn")
    parser.add_argument("--baseline", type=Path, default=REPO / "build/shen-jit-stlib")
    args = parser.parse_args()
    if min(args.count, args.jobs) < 1:
        parser.error("count and jobs must be positive")
    with tempfile.TemporaryDirectory() as tmp:
        stock = Path(tmp) / ("stock" + args.baseline.suffix)
        for file in ("datatypes.shen", "THORN20.shen"):
            shutil.copyfile(args.kernel / "lib/thorn" / file, stock.parent / file)
        subprocess.run([args.baseline.resolve(), "eval", "-l", REPO / "tests/thorn-setup.shen",
                        "-e", f'(shen-jit.save-executable "{stock.name}" [])'], cwd=tmp,
                       check=True, timeout=60, stdout=subprocess.DEVNULL)
        totals = [0] * 5
        end = args.start + args.count
        with ThreadPoolExecutor(args.jobs) as pool:
            for start in range(args.start, end, 100):
                seeds = range(start, min(start + 100, end))
                for hits in pool.map(lambda seed: check(seed, stock, args.prover.resolve()), seeds):
                    totals = [a + b for a, b in zip(totals, hits)]
                print(f"Through seed {seeds[-1]}, cases with hits (stock, default, uncached, auto, aggressive) "
                      f"{totals}", flush=True)


if __name__ == "__main__":
    main()
