"""Tiny deterministic check harness shared by the core invariant models.

Only the Python standard library is required.  z3 is optional: when the `z3`
CLI is on PATH the SMT-LIB proofs run, otherwise they are reported as SKIP.
"""

from __future__ import annotations

import random
import shutil
import subprocess
import sys


class Harness:
    def __init__(self, title: str) -> None:
        self.title = title
        self.passed = 0
        self.failed = 0
        self.counterexamples: list[dict] = []

    def check(self, name: str, fn) -> None:
        try:
            fn()
        except Exception as exc:  # noqa: BLE001 - report the failing check
            self.failed += 1
            print(f"FAIL {name}: {exc}")
        else:
            self.passed += 1
            print(f"PASS {name}")

    def counterexample(
        self,
        name: str,
        *,
        input_desc: str,
        actual: str,
        expected: str,
        invariant: str,
        severity: str,
        source: str,
        evidence: str = "",
    ) -> None:
        item = {
            "name": name,
            "input": input_desc,
            "actual": actual,
            "expected": expected,
            "invariant": invariant,
            "severity": severity,
            "source": source,
            "evidence": evidence,
        }
        self.counterexamples.append(item)
        print(f"COUNTEREXAMPLE {name}: actual={actual!r} expected={expected!r}")
        print(f"  input: {input_desc}")
        print(f"  invariant: {invariant}")
        print(f"  source: {source}; severity: {severity}")
        if evidence:
            print(f"  moonbit-evidence: {evidence}")

    def finish(self) -> int:
        print(
            f"== {self.title}: {self.passed} passed, {self.failed} failed, "
            f"{len(self.counterexamples)} counterexamples =="
        )
        return 0 if self.failed == 0 else 1


def require(cond: bool, msg: str) -> None:
    if not cond:
        raise AssertionError(msg)


def eq(actual, expected, msg: str = "") -> None:
    if actual != expected:
        raise AssertionError(f"{msg}: expected {expected!r}, got {actual!r}")


def rng(seed: int) -> random.Random:
    return random.Random(seed)


def z3_check(smt2: str, expect: str = "unsat", timeout_s: int = 10) -> bool | None:
    """Run z3 CLI on SMT-LIB text.  Returns True on expected result, None if z3 missing."""
    exe = shutil.which("z3")
    if exe is None:
        print(f"SKIP z3 check ({expect} expected): z3 CLI not found")
        return None
    proc = subprocess.run(
        [exe, "-in", f"-T:{timeout_s}"],
        input=smt2,
        text=True,
        capture_output=True,
        check=False,
    )
    out = (proc.stdout or "").strip()
    first = out.splitlines()[0].strip() if out else ""
    if proc.returncode != 0 or first != expect:
        raise AssertionError(
            f"z3 expected {expect!r}, rc={proc.returncode}, stdout={out!r}, stderr={proc.stderr!r}"
        )
    return True


def z3_prove_unsat(smt2: str, timeout_s: int = 10) -> bool | None:
    return z3_check(smt2, expect="unsat", timeout_s=timeout_s)


def main_exit(h: Harness) -> None:
    sys.exit(h.finish())
