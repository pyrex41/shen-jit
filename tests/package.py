"""Smoke-test a binary archive in isolation, including the offline examples."""

import os
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path


def check_links(root):
    guide = root / "guide"
    pages = {p: p.read_text(encoding="utf-8") for p in guide.glob("*.html")}
    anchors = {p: set(re.findall(r' id="([^"]+)"', text)) for p, text in pages.items()}

    def check(source, link):
        if link.startswith(("https:", "http:", "mailto:")):
            return
        name, _, fragment = link.partition("#")
        target = Path(os.path.normpath(source.parent / name)) if name else source
        # A link out of the archive finds nothing once it is unpacked elsewhere. Paths are
        # compared as written: compared resolved, every link failed on Windows.
        if os.path.relpath(target, root).split(os.sep)[0] == os.pardir or not target.exists() or (fragment and target in pages and fragment not in anchors[target]):
            raise SystemExit(f"{source.name}: broken link {link}")

    for page, text in pages.items():
        for link in re.findall(r' (?:href|src)="([^"]+)"', text):
            check(page, link)
    for example in Path("example-apps").glob("*/README.md"):
        readme = root / example
        if f'href="app-{example.parent.name}.html"' not in pages[guide / "examples.html"]:
            raise SystemExit(f"missing offline example: {example}")
        for link in re.findall(r'\]\(([^)]+)\)', readme.read_text(encoding="utf-8")):
            check(readme, link)


def binary(root, name):
    return root / (name + ".exe" if sys.platform == "win32" else name)


def run(root, name, *args):
    return subprocess.check_output([str(binary(root, name)), *args], cwd=root, text=True, timeout=60)


def check_runners(root, build):
    full = binary(build, "runtime-stripped").read_bytes()
    runner = binary(build, "runner-stripped").read_bytes()
    delta = (build / "runner.delta").read_bytes()
    if not binary(root, "depends").read_bytes().startswith(full + b"SJHI"):
        raise SystemExit("ordinary program did not get just the full runtime")
    run(root, "shen-jit-stlib", "build", "example-apps/depends/depends.shenmod", "--closed")
    if not binary(root, "depends").read_bytes().startswith(runner + b"SJHI"):
        raise SystemExit("standard library builder did not reproduce the linked runner")
    # A copied builder, a saved builder, and one with another image appended.
    work = root / "standalone"
    work.mkdir()
    exe = binary(work, "solo")
    shutil.copy2(binary(root, "shen-jit"), exe)
    (work / "tiny.shen").write_text('(define tiny.main -> (output "ready~%"))')
    (work / "tiny.shenmod").write_text(
        '(shen.module (version 1) (name tiny) (main tiny.main) (sources tc- "tiny.shen"))')
    run(work, "solo", "eval", "-q", "-e", f'(shen-jit.save-executable "{binary(work, "saved").name}" [])')
    run(work, "solo", "--save", "extra.img", "eval", "-e", "1")
    stacked = binary(work, "stacked")
    stacked.write_bytes(exe.read_bytes() + (work / "extra.img").read_bytes())
    stacked.chmod(0o755)
    for name in ("solo", "saved", "stacked"):
        run(work, name, "build", "tiny.shenmod", "--closed")
        if not binary(work, "tiny").read_bytes().startswith(runner + b"SJHI"):
            raise SystemExit(f"{name} failed to reproduce the linked runner")
        if run(work, "tiny").strip() != "ready":
            raise SystemExit(f"{name} produced a broken executable")

    # A damaged record, checksum or size must leave the last good output intact.
    original = binary(work, "tiny").read_bytes()
    for i in (0, len(delta) - 12, len(delta) - 24):
        data = bytearray(exe.read_bytes())
        data[len(full) + i] ^= 1
        broken = binary(work, f"broken{i}")
        broken.write_bytes(data)
        broken.chmod(0o755)
        result = subprocess.run([str(broken), "build", "tiny.shenmod", "--closed"],
                                cwd=work, capture_output=True, timeout=60)
        if result.returncode != 1 or binary(work, "tiny").read_bytes() != original:
            raise SystemExit(f"damaged delta at {i} did not fail safely: {result}")


with tempfile.TemporaryDirectory() as directory:
    shutil.unpack_archive(sys.argv[1], directory)
    root, = (p for p in Path(directory).resolve().iterdir() if p.is_dir())
    check_links(root)
    for exe in ("shen-jit", "shen-jit-stlib"):
        if run(root, exe, "eval", "-e", "(+ 20 22)").strip() != "42":
            raise SystemExit(f"{exe} failed evaluation")
    if not (root / "LICENSE-thorn.txt").read_bytes():
        raise SystemExit("missing THORN notice")
    (root / "fact.shen").write_text("(kb-> [[p a]])\n(<-kb [p a])\n")
    run(root, "shen-jit-thorn", "script", "tools/thorn-compile.shen", "--closed",
        "fact.shen", binary(root, "fact").name)
    if "36 inferences," not in run(root, "fact") or not (root / "prf.txt").read_bytes():
        raise SystemExit("packaged THORN program did not prove its fact")
    run(root, "shen-jit", "build", "example-apps/depends/depends.shenmod")
    fixture = "example-apps/depends/fixture/"
    output = run(root, "depends", "--why", "main", "b.stop",
                 fixture + "a.shen", fixture + "b.shen", fixture + "c.kl")
    if "main calls run" not in output or "run calls b.stop" not in output:
        raise SystemExit(output)
    if len(sys.argv) > 2:
        check_runners(root, Path(sys.argv[2]))
    print("Packaged executables, guide links and dependency example passed")
