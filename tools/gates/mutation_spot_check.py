#!/usr/bin/env python3
"""Lightweight mutation spot-check: deterministic operator mutants on core packages."""

from __future__ import annotations

import argparse
import io
import os
import re
import shutil
import subprocess
import sys
import tarfile
import tempfile
import time
from pathlib import Path

DEFAULT_PACKAGES = [
    "digest",
    "validate",
    "zip",
    "gzip",
    "surt",
    "pipeline",
    "codec",
    "http_payload",
    "header",
    "cdxj",
    "corpus",
]

OP_RE = re.compile(r"(?<![<>=!&|\-])(<=|>=|==|!=|&&|\|\||<|>)(?![<>=&|])")
FLIP = {
    "<=": "<",
    ">=": ">",
    "==": "!=",
    "!=": "==",
    "&&": "||",
    "||": "&&",
    "<": "<=",
    ">": ">=",
}
COMPILE_ERROR_RE = re.compile(
    r"(?m)^Error: \[|Parse error|Type Mismatch|failed to compile|unexpected token|Unbound|Undefined|Cannot find"
)
COPY_IGNORE = shutil.ignore_patterns(
    ".git", "target", "_build", "_interop_probe_tmp", "__pycache__", "_bench*", "_interop*"
)


def find_moon() -> str | None:
    found = shutil.which("moon")
    if found:
        return found
    candidates = []
    if os.environ.get("MOON_HOME"):
        candidates.append(Path(os.environ["MOON_HOME"]) / "bin" / "moon")
    candidates.append(Path.home() / ".moon" / "bin" / "moon")
    for cand in candidates:
        if cand.is_file() and os.access(cand, os.X_OK):
            return str(cand)
    return None


def inside_literal(line: str, pos: int) -> bool:
    in_str = False
    in_char = False
    escaped = False
    for ch in line[:pos]:
        if escaped:
            escaped = False
            continue
        if ch == "\\" and (in_str or in_char):
            escaped = True
            continue
        if ch == '"' and not in_char:
            in_str = not in_str
        elif ch == "'" and not in_str:
            in_char = not in_char
    return in_str or in_char


def find_candidates(root: Path, pkg: str) -> list[dict]:
    pkg_dir = root / pkg
    if not pkg_dir.is_dir():
        return []
    preferred: list[dict] = []
    fallback: list[dict] = []
    for path in sorted(pkg_dir.glob("*.mbt")):
        if "test" in path.name:
            continue
        rel = path.relative_to(root).as_posix()
        for line_no, line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
            stripped = line.strip()
            if not stripped or stripped.startswith("//"):
                continue
            for m in OP_RE.finditer(line):
                if inside_literal(line, m.start()):
                    continue
                op = m.group(1)
                cand = {
                    "pkg": pkg,
                    "file": rel,
                    "line": line_no,
                    "col": m.start(),
                    "op": op,
                    "replacement": FLIP[op],
                    "text": stripped[:120],
                }
                if "if " in line or "while " in line or " else if " in line:
                    preferred.append(cand)
                else:
                    fallback.append(cand)
    return preferred if preferred else fallback


def select_mutants(root: Path, packages: list[str], per_package: int) -> list[dict]:
    selected: list[dict] = []
    for pkg in packages:
        cands = find_candidates(root, pkg)
        if not cands:
            continue
        if per_package <= 1:
            indices = [len(cands) // 2]
        else:
            indices = sorted({(i * len(cands)) // (per_package + 1) for i in range(1, per_package + 1)})
        for idx in indices:
            selected.append(cands[idx])
    return selected


def materialize(root: Path, dest: Path, from_worktree: bool) -> None:
    if from_worktree:
        shutil.copytree(root, dest, ignore=COPY_IGNORE, dirs_exist_ok=True)
        return
    proc = subprocess.run(["git", "archive", "HEAD"], cwd=root, capture_output=True)
    if proc.returncode != 0:
        raise RuntimeError(f"git archive HEAD failed: {proc.stderr.decode(errors='replace').strip()}")
    with tarfile.open(fileobj=io.BytesIO(proc.stdout), mode="r:") as tar:
        try:
            tar.extractall(dest, filter="data")
        except TypeError:
            tar.extractall(dest)


def apply_mutant(path: Path, mutant: dict) -> bytes:
    original = path.read_bytes()
    text = original.decode("utf-8")
    lines = text.splitlines(keepends=True)
    idx = mutant["line"] - 1
    line = lines[idx]
    col = mutant["col"]
    op = mutant["op"]
    if line[col : col + len(op)] != op:
        raise RuntimeError(f"mutation site moved: {mutant['file']}:{mutant['line']}:{col}")
    lines[idx] = line[:col] + mutant["replacement"] + line[col + len(op) :]
    path.write_text("".join(lines), encoding="utf-8")
    return original


def classify(returncode: int, output: str, timed_out: bool) -> str:
    if timed_out:
        return "timeout"
    if returncode == 0:
        return "survived"
    if COMPILE_ERROR_RE.search(output):
        return "compile_error"
    return "killed"


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--root", default=str(Path(__file__).resolve().parents[2]))
    parser.add_argument("--packages", default=",".join(DEFAULT_PACKAGES))
    parser.add_argument("--per-package", type=int, default=1)
    parser.add_argument("--timeout", type=int, default=120)
    parser.add_argument("--strict", action="store_true")
    parser.add_argument("--min-applied", type=int, default=6)
    parser.add_argument("--min-killed", type=int, default=5)
    parser.add_argument("--min-score", type=float, default=0.5)
    parser.add_argument("--from-worktree", action="store_true")
    parser.add_argument("--keep-temp", action="store_true")
    args = parser.parse_args()
    root = Path(args.root).resolve()
    moon = find_moon()
    if not moon:
        print("[error] moon not found in PATH or ~/.moon/bin", file=sys.stderr)
        return 1
    packages = [p.strip() for p in args.packages.split(",") if p.strip()]
    mutants = select_mutants(root, packages, args.per_package)
    if not mutants:
        print("[error] no mutation candidates found", file=sys.stderr)
        return 1
    temp_dir = Path(tempfile.mkdtemp(prefix="moon-warc-mut-"))
    env = os.environ.copy()
    env["PATH"] = str(Path(moon).parent) + os.pathsep + env.get("PATH", "")
    results: list[dict] = []
    try:
        materialize(root, temp_dir, args.from_worktree)
        for i, mutant in enumerate(mutants, 1):
            target = temp_dir / mutant["file"]
            original = apply_mutant(target, mutant)
            started = time.time()
            timed_out = False
            try:
                proc = subprocess.run(
                    [moon, "test", "-p", mutant["pkg"], "--target", "native"],
                    cwd=temp_dir,
                    capture_output=True,
                    text=True,
                    timeout=args.timeout,
                    env=env,
                )
                output = (proc.stdout or "") + (proc.stderr or "")
                returncode = proc.returncode
            except subprocess.TimeoutExpired as exc:
                timed_out = True
                returncode = -1
                output = (exc.stdout or "") + (exc.stderr or "") if isinstance(exc.stdout, str) else ""
            finally:
                target.write_bytes(original)
            elapsed = time.time() - started
            result = classify(returncode, output, timed_out)
            results.append({**mutant, "result": result, "seconds": elapsed})
            print(
                f"[{i}/{len(mutants)}] {mutant['pkg']:<12} {mutant['file']}:{mutant['line']} "
                f"{mutant['op']} -> {mutant['replacement']}  {result} ({elapsed:.1f}s)"
            )
    finally:
        if args.keep_temp:
            print(f"temp tree kept at {temp_dir}")
        else:
            shutil.rmtree(temp_dir, ignore_errors=True)
    killed = sum(1 for r in results if r["result"] == "killed")
    survived = sum(1 for r in results if r["result"] == "survived")
    compile_error = sum(1 for r in results if r["result"] == "compile_error")
    timeout = sum(1 for r in results if r["result"] == "timeout")
    applied = len(results)
    denom = killed + survived
    score = killed / denom if denom else 0.0
    print(
        f"\nmutation spot-check: applied={applied} killed={killed} survived={survived} "
        f"compile_error={compile_error} timeout={timeout} score={score:.2f}"
    )
    for r in results:
        if r["result"] == "survived":
            print(f"[survived] {r['file']}:{r['line']} {r['op']} -> {r['replacement']} | {r['text']}")
    failures: list[str] = []
    if applied < args.min_applied:
        failures.append(f"applied {applied} mutants < required {args.min_applied}")
    if killed < args.min_killed:
        failures.append(f"killed {killed} mutants < required {args.min_killed}")
    if score < args.min_score:
        failures.append(f"kill score {score:.2f} < required {args.min_score:.2f}")
    if failures:
        for failure in failures:
            print(f"[error] {failure}", file=sys.stderr)
        if args.strict:
            return 1
        print("mutation spot-check: non-strict mode, not failing")
        return 0
    print("mutation spot-check passed")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
