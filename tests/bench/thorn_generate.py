"""Generate random THORN problems with prop and check that the optional prover agrees with stock.

Each problem runs under stock THORN and the optional prover with caching off, automatic and
aggressive ((thorn.memo.configure 0 true auto)). Output, inference counts, unproved goals and every
proof must match. A failing problem is shrunk to a small one. Needs `make process` for prop's
driver to start the provers. Use --graph for a separate finite reachability oracle,
or --replay FILE to check an individual generated problem.

  python3 -B tests/bench/thorn_generate.py --trials 2500 --seed 1 [--memory]

`--memory` also draws small Prolog memories (12 to 131 slots), so searches run near exhaustion.
"""
import argparse
import os
from pathlib import Path
import re
import shutil
import signal
import subprocess
import sys
import tempfile

from thorn_compile import AUDIT, REPO, same_proof

TIMEOUT = int(os.environ.get("THORN_GENERATE_TIMEOUT", "10"))
ENV = dict(os.environ, SHEN_JIT_MAX_HEAP=os.environ.get("SHEN_JIT_MAX_HEAP") or "1G")

# Count cache hits, to report how many problems exercised the cache.
HIT = """(define thorn.memo.hit
  N -> (do (set bench.hits (+ 1 (value bench.hits)))
           (set thorn.memo.hits (+ 1 (value thorn.memo.hits)))
           (set thorn.memo.saved (+ N (value thorn.memo.saved)))
           (set shen.*infs* (+ N (inferences))) false))"""
REPORT = """(output "BENCH ~A~%" (value bench.hits))"""


def modes(bin):
    prover = [bin / "prover", "eval"]
    return {
        "stock": ([bin / "stock", "eval"], []),
        "default": (prover, ["-e", REPORT]),
        "auto": ([*prover, "-e", "(thorn.memo.configure auto auto auto)"], ["-e", REPORT]),
        "aggressive": ([*prover, "-e", "(thorn.memo.configure 0 true auto)"], ["-e", REPORT]),
    }


def run(cmd, skip=0):
    # A prover writes numbered proofs in its working directory.
    with tempfile.TemporaryDirectory() as tmp:
        return capture(cmd, Path(tmp), skip)


def capture(cmd, cwd, skip):
    p = subprocess.Popen(cmd, cwd=cwd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                         stdin=subprocess.DEVNULL, env=ENV, start_new_session=True)
    try:
        out, _ = p.communicate(timeout=TIMEOUT)
    except subprocess.TimeoutExpired:
        os.killpg(p.pid, signal.SIGKILL)
        p.communicate()
        return None
    lines = out.decode(errors="replace").splitlines()[skip:]
    hits = [l.split()[1] for l in lines if l.startswith("BENCH ")]
    # Backtraces name the prover's wrapper of <-kb; the error itself is compared.
    lines = [l for l in lines if not l.startswith(("run time:", "  ")) and "BENCH " not in l]
    while lines and not lines[-1].strip():
        lines.pop()
    return {"exit": p.returncode, "lines": lines, "hits": hits[0] if hits else "0",
            "proofs": {f.name: f.read_bytes() for f in cwd.glob("proof-*")}}


def check(problem, stats, bin):
    """Exit 0 if every mode agrees with stock, 1 if one differs, 3 if stock is too slow."""
    problem = Path(problem).resolve()
    source = problem.read_bytes()
    results, problems = {}, []
    for mode, (before, after) in modes(bin).items():
        prefix = run(before)
        if prefix is None or prefix["exit"]:
            raise SystemExit(f"could not start {mode}")
        results[mode] = run([*before, "-l", problem, *after], len(prefix["lines"]))
        if results[mode] is None:
            if mode == "stock":
                with open(stats, "a") as s:
                    s.write("slow\n")
                return 3
            problems.append(f"{mode}: timeout after {TIMEOUT}s, stock finished")
    stock = results["stock"]
    # The strict audit lets Prolog exhaustion escape. Other shared failures
    # (including a wrong graph verdict in every mode) are not agreement.
    exhausted = any("no room for a variable at " in line for line in stock["lines"])
    if stock["exit"]:
        if stock["exit"] != 1 or not exhausted:
            problems.append(f"stock failed ({stock['exit']}): {stock['lines'][-4:]}")
    else:
        queries = source.count(b"(<-kb ")
        proofs = {f"proof-{i + 1}" for i in range(queries)}
        if (not queries or set(stock["proofs"]) != proofs
                or sum(" inferences," in line for line in stock["lines"]) != queries):
            problems.append(f"stock did not report every query: {stock['lines'][-4:]}")
    for mode in ("default", "auto", "aggressive"):
        r = results[mode]
        if r is None:
            continue
        if r["exit"] != stock["exit"]:
            problems.append(f"{mode}: exit {r['exit']}, stock {stock['exit']}")
        if r["lines"] != stock["lines"]:
            i = next((i for i, (a, b) in enumerate(zip(stock["lines"], r["lines"])) if a != b),
                     min(len(stock["lines"]), len(r["lines"])))
            a = stock["lines"][i] if i < len(stock["lines"]) else "<end>"
            b = r["lines"][i] if i < len(r["lines"]) else "<end>"
            problems.append(f"{mode}: output line {i + 1}: stock {a!r}, {mode} {b!r}")
        if sorted(r["proofs"]) != sorted(stock["proofs"]):
            problems.append(f"{mode}: proof files {sorted(r['proofs'])}, stock {sorted(stock['proofs'])}")
        for f in sorted(set(r["proofs"]) & set(stock["proofs"])):
            if not same_proof(stock["proofs"][f], r["proofs"][f], source):
                problems.append(f"{mode}: {f} differs from stock")
    hits = [(results[m] or {"hits": "0"})["hits"] for m in ("auto", "aggressive")]
    with open(stats, "a") as s:
        s.write(f"ran exhausted={int(exhausted)} hits={'yes' if hits != ['0', '0'] else 'no'} {'DIFF' if problems else 'same'}\n")
    if problems:
        print("\n".join(problems))
        return 1
    return 0


def build(args, bin):
    """Stock THORN and the prover, each saved with the audit's numbered proof files."""
    stock = bin / "stock-src"
    stock.mkdir(parents=True)
    for file in ("datatypes.shen", "THORN20.shen"):
        shutil.copyfile(args.kernel / "lib/thorn" / file, stock / file)
    subprocess.run([args.baseline, "eval", "-l", REPO / "tests/thorn-setup.shen", *AUDIT,
                    "-e", f'(shen-jit.save-executable "{(bin / "stock").as_posix()}" [])'],
                   cwd=stock, check=True, stdout=subprocess.DEVNULL, env=ENV, timeout=120)
    subprocess.run([args.prover, "eval", *AUDIT, "-e", "(set bench.hits 0)", "-e", HIT,
                    "-e", f'(shen-jit.save-executable "{(bin / "prover").as_posix()}" [])'],
                   cwd=bin, check=True, stdout=subprocess.DEVNULL, env=ENV, timeout=120)
    for name in ("stock", "prover"):
        if (bin / name).exists() and sys.platform == "win32":
            shutil.copyfile(bin / name, bin / f"{name}.exe")


def main():
    if len(sys.argv) == 4 and sys.argv[1] == "check":
        sys.exit(check(*sys.argv[2:], Path(os.environ["THORN_GENERATE_BIN"])))
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--shen", type=Path, default=REPO / "build/shen-jit")
    parser.add_argument("--prover", type=Path, default=REPO / "build/shen-jit-thorn")
    parser.add_argument("--baseline", type=Path, default=REPO / "build/shen-jit-stlib")
    parser.add_argument("--kernel", type=Path, default=REPO / ".deps/kernel")
    parser.add_argument("--seed", type=int, default=1)
    parser.add_argument("--trials", type=int, default=500)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--graph", action="store_true", help="check finite graph reachability independently")
    mode.add_argument("--replay", type=Path, help="check a saved trusted problem in all modes")
    mode.add_argument("--memory", action="store_true", help="also draw small Prolog memories")
    parser.add_argument("--keep", type=Path, help="new directory for the problems, stats and shrunk case")
    args = parser.parse_args()
    if args.trials < 1:
        parser.error("--trials must be positive")
    if args.keep:
        out = args.keep.absolute()
        try:
            out.mkdir(parents=True, mode=0o700)
        except FileExistsError:
            parser.error("--keep requires a new directory")
    else:
        out = Path(tempfile.mkdtemp(prefix="thorn-generate-")).resolve()
    bin = out / "bin"
    args.prover = args.prover.resolve()
    args.baseline = args.baseline.resolve()
    build(args, bin)
    if args.replay:
        sys.exit(check(args.replay, out / "stats.txt", bin))
    env = dict(ENV, THORN_GENERATE_BIN=str(bin))
    memory, graph = str(args.memory).lower(), str(args.graph).lower()
    driver = [args.shen, "eval", "-m", "prop", "-m", "process/io",
              "-l", Path(__file__).with_suffix(".shen"),
              "-e", f'(thorn-gen.main "{out.as_posix()}" "{Path(__file__).as_posix()}" '
                    f'{args.seed} {args.trials} {memory} {graph})']
    p = subprocess.Popen(driver, cwd=REPO, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                         stdin=subprocess.DEVNULL, env=env, start_new_session=True)
    try:
        out_text, _ = p.communicate()
    except BaseException:
        os.killpg(p.pid, signal.SIGKILL)
        raise
    text = out_text.decode(errors="replace")
    report = next((l for l in text.splitlines() if l.startswith(("PASS ", "FAIL "))), "")
    stats = (out / "stats.txt").read_text().splitlines() if (out / "stats.txt").exists() else []
    ran = [l for l in stats if l.startswith("ran ")]
    print(report or text)
    if "\nShrunk:" in text:
        print(text[text.find("\nShrunk:"):].strip())
        if (out / "shrunk.shen").is_file():
            print((out / "shrunk.shen").read_text())
    print(f"{len(ran)} problems ran, {sum('hits=yes' in l for l in ran)} with cache hits, "
          f"{sum('exhausted=1' in l for l in ran)} exhausted, "
          f"{stats.count('slow')} discarded as slow on stock; problems in {out}")
    if (p.returncode or not report.startswith("PASS ") or len(ran) != args.trials
            or any(not line.endswith(" same") for line in ran)):
        sys.exit(1)


main()
