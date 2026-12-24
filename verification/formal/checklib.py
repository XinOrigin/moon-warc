"""Tiny shared harness for the moon-warc formal models.

Pure Python 3 standard library only: deterministic, offline, no third-party
dependencies.  Every checker prints a stable summary line and exits non-zero
on the first invariant violation or differential mismatch, printing a concrete
counterexample.
"""

from __future__ import annotations

import sys
import time


class CheckFailure(AssertionError):
    """Raised when a model invariant or differential check fails."""


class Checker:
    def __init__(self, name: str) -> None:
        self.name = name
        self.checks = 0
        self.cases = 0
        self._t0 = time.monotonic()

    def check(self, cond: bool, message: str) -> None:
        self.checks += 1
        if not cond:
            raise CheckFailure(f"[{self.name}] {message}")

    def eq(self, got, want, message: str) -> None:
        self.checks += 1
        if got != want:
            raise CheckFailure(f"[{self.name}] {message}: got {got!r}, want {want!r}")

    def case(self, n: int = 1) -> None:
        self.cases += n

    def done(self) -> None:
        dt = time.monotonic() - self._t0
        print(
            f"PASS {self.name}: {self.checks} assertions, "
            f"{self.cases} cases, {dt:.2f}s"
        )


def run_main(fn) -> None:
    try:
        fn()
    except CheckFailure as exc:
        print(f"FAIL {exc}", file=sys.stderr)
        sys.exit(1)
