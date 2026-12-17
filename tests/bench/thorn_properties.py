"""Bounded THORN property runs for shared Unix builds."""
from pathlib import Path
import subprocess
import sys
import tempfile

from independent import REPO


def run(*args, expected=0):
    cmd = [sys.executable, "-B", REPO / "tests/bench/thorn_generate.py", *sys.argv[1:], *args]
    result = subprocess.run(cmd, cwd=REPO, text=True, stdout=subprocess.PIPE,
                            stderr=subprocess.STDOUT, timeout=180)
    if result.returncode != expected:
        raise SystemExit(f"{cmd} exited {result.returncode}\n{result.stdout}")
    return result.stdout


def main():
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        # Even an unrelated prior run can have these filenames.
        (root / "work").mkdir()
        sentinels = [root / "p1.shen", root / "work/proof-original"]
        for path in sentinels:
            path.write_text("keep")
        error = run("--keep", root, "--trials", "1", expected=2)
        if "--keep requires" not in error or any(p.read_text() != "keep" for p in sentinels):
            raise SystemExit("generator reused an existing output directory")

        for name, flags in [("default", []), ("memory", ["--memory"]), ("graph", ["--graph"])]:
            out = root / name
            report = run("--keep", out, "--seed", "1", "--trials", "24", *flags)
            print(report.split("; problems in ")[0], flush=True)
            stats = (out / "stats.txt").read_text()
            if "hits=yes" not in stats:
                raise SystemExit(f"{name} missed the cache")
            if name == "memory" and "exhausted=1" not in stats:
                raise SystemExit("no Prolog exhaustion in the memory run")

        # Replay a passing example, then make every prover agree on a wrong
        # expectation. Agreement alone must not satisfy the graph property.
        example = root / "graph/p1.shen"
        run("--replay", example, "--keep", root / "replay")
        wrong = root / "wrong.shen"
        wrong.write_text(example.read_text().replace(" true)", " false)", 1))
        error = run("--replay", wrong, "--keep", root / "negative", expected=1)
        if "wrong reachability" not in error:
            raise SystemExit(f"wrong verdict was not diagnosed: {error}")


if __name__ == "__main__":
    main()
