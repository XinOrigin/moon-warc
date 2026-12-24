#!/usr/bin/env python3
"""Verify `moon package --list` contains only package files (no repo leakage)."""

from __future__ import annotations

import argparse
import os
import re
import shutil
import subprocess
import sys
from pathlib import Path

FORBIDDEN = re.compile(
    r"^(scripts/|fixtures/|_interop_probe_tmp/|web_demo/|_build/|target/|\.github/|docs/|tools/"
    r"|PROJECT_PROPOSAL\.md|AI_USAGE\.md|SUBMISSION_CHECKLIST\.md|pkg-list\.txt$)"
    r"|(\.DS_Store|\.tmp)$"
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


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--root", default=str(Path(__file__).resolve().parents[2]))
    args = parser.parse_args()
    root = Path(args.root).resolve()
    moon = find_moon()
    if not moon:
        print("[error] moon not found in PATH or ~/.moon/bin", file=sys.stderr)
        return 1
    proc = subprocess.run(
        [moon, "package", "--list"],
        cwd=root,
        capture_output=True,
        text=True,
    )
    if proc.returncode != 0:
        print(f"[error] moon package --list failed: {proc.stderr.strip()}", file=sys.stderr)
        return 1
    files = []
    combined = (proc.stdout or "") + "\n" + (proc.stderr or "")
    for raw in combined.splitlines():
        line = raw.replace("\\", "/").replace("\r", "").strip()
        if line.startswith("./"):
            line = line[2:]
        if not line:
            continue
        if line.startswith(("Running moon check", "Finished.", "Check passed", "Package to ", "moon:")):
            continue
        files.append(line)
    if not files:
        print("[error] moon package --list returned no files", file=sys.stderr)
        return 1
    leaked = [f for f in files if FORBIDDEN.search(f)]
    for line in files:
        print(line)
    if leaked:
        for f in leaked:
            print(f"[error] non-package file leaked into moon package: {f}", file=sys.stderr)
        print(f"package gate failed: {len(leaked)} leaked file(s)", file=sys.stderr)
        return 1
    print(f"package gate passed: {len(files)} files, no non-package leakage")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
