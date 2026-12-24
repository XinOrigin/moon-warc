#!/usr/bin/env python3
"""Run native microbenchmarks and enforce a generous regression threshold."""

from __future__ import annotations

import argparse
import json
import os
import re
import shutil
import subprocess
import sys
from pathlib import Path

HEADER_RE = re.compile(r'bench .*?\("([^"]+)"\)\s+(\w+)')
RESULT_RE = re.compile(r"^\s*([0-9]+(?:\.[0-9]+)?)\s*(ns|µs|us|ms|s)\s*±")
TOTAL_RE = re.compile(r"Total tests:\s*(\d+),\s*passed:\s*(\d+),\s*failed:\s*(\d+)")
UNIT_TO_US = {"ns": 0.001, "µs": 1.0, "us": 1.0, "ms": 1000.0, "s": 1_000_000.0}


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


def parse_output(text: str) -> tuple[dict[str, float], dict[str, str], tuple[int, int, int] | None]:
    times: dict[str, float] = {}
    statuses: dict[str, str] = {}
    current: str | None = None
    total: tuple[int, int, int] | None = None
    for line in text.splitlines():
        hm = HEADER_RE.search(line)
        if hm:
            current = hm.group(1)
            statuses[current] = hm.group(2)
            continue
        rm = RESULT_RE.match(line)
        if rm and current is not None:
            times[current] = float(rm.group(1)) * UNIT_TO_US[rm.group(2)]
            current = None
            continue
        tm = TOTAL_RE.search(line)
        if tm:
            total = (int(tm.group(1)), int(tm.group(2)), int(tm.group(3)))
    return times, statuses, total


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--root", default=str(Path(__file__).resolve().parents[2]))
    parser.add_argument(
        "--baseline",
        default=str(Path(__file__).resolve().parent / "bench_baseline.json"),
    )
    parser.add_argument("--factor", type=float, default=None)
    parser.add_argument("--timeout", type=int, default=300)
    args = parser.parse_args()
    root = Path(args.root).resolve()
    baseline = json.loads(Path(args.baseline).read_text(encoding="utf-8"))
    factor = args.factor if args.factor is not None else float(
        os.environ.get("BENCH_MAX_REGRESSION_FACTOR", baseline["max_regression_factor"])
    )
    expected: dict[str, float] = baseline["benchmarks"]
    moon = find_moon()
    if not moon:
        print("[error] moon not found in PATH or ~/.moon/bin", file=sys.stderr)
        return 1
    try:
        proc = subprocess.run(
            [moon, "bench", "--release", "--target", "native"],
            cwd=root,
            capture_output=True,
            text=True,
            timeout=args.timeout,
        )
    except subprocess.TimeoutExpired:
        print(f"[error] moon bench timed out after {args.timeout}s", file=sys.stderr)
        return 1
    output = (proc.stdout or "") + (proc.stderr or "")
    print(output.rstrip())
    if proc.returncode != 0:
        print(f"[error] moon bench exited with {proc.returncode}", file=sys.stderr)
        return 1
    times, statuses, total = parse_output(output)
    errors: list[str] = []
    if total is None:
        errors.append("missing 'Total tests: N, passed: N, failed: N.' summary")
    else:
        t, p, f = total
        if f != 0 or p != t:
            errors.append(f"bench summary reports failed tests: total={t} passed={p} failed={f}")
        if t != len(expected):
            errors.append(f"bench summary reports {t} tests, baseline expects {len(expected)}")
    print(f"\n{'benchmark':<72} {'actual':>10} {'baseline':>10} {'ratio':>7} {'limit':>10}  status")
    for name, base_us in expected.items():
        status = statuses.get(name)
        actual = times.get(name)
        if status is None:
            errors.append(f"missing benchmark: {name}")
            print(f"{name[:72]:<72} {'-':>10} {base_us:>9.2f}µ {'-':>7} {base_us * factor:>9.2f}µ  MISSING")
            continue
        if status != "ok":
            errors.append(f"benchmark did not pass: {name} ({status})")
        if actual is None:
            errors.append(f"missing timing for benchmark: {name}")
            print(f"{name[:72]:<72} {'-':>10} {base_us:>9.2f}µ {'-':>7} {base_us * factor:>9.2f}µ  NO-TIME")
            continue
        ratio = actual / base_us if base_us else 0.0
        limit = base_us * factor
        ok = actual <= limit
        if not ok:
            errors.append(
                f"benchmark regression: {name}: {actual:.2f}µs > {limit:.2f}µs "
                f"({ratio:.2f}x baseline {base_us:.2f}µs, limit {factor:.2f}x)"
            )
        print(
            f"{name[:72]:<72} {actual:>9.2f}µ {base_us:>9.2f}µ {ratio:>6.2f}x {limit:>9.2f}µ  "
            f"{'ok' if ok else 'REGRESSION'}"
        )
    for extra in sorted(set(statuses) - set(expected)):
        print(f"[warn] benchmark not in baseline: {extra}")
    for err in errors:
        print(f"[error] {err}", file=sys.stderr)
    if errors:
        print(f"bench gate failed: {len(errors)} error(s)", file=sys.stderr)
        return 1
    print(f"bench gate passed: {len(expected)}/{len(expected)} benchmarks within {factor:.2f}x baseline")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
