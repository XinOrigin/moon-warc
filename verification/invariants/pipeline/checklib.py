"""Tiny deterministic checker harness for the pipeline/validate/corpus/cmd invariant models.

No third-party Python packages are required.  The optional z3 proofs shell out to the
`z3` CLI (SMT-LIB2) and are skipped when z3 is not installed.
"""

from __future__ import annotations

import shutil
import subprocess
import time


class InvariantViolation(AssertionError):
    def __init__(self, message: str, witness=None):
        if witness is not None:
            message = f"{message} | witness={witness!r}"
        super().__init__(message)
        self.witness = witness


class Checker:
    def __init__(self, name: str):
        self.name = name
        self.assertions = 0
        self.cases = 0
        self.counterexamples: list[tuple[str, str, object]] = []

    def case(self, n: int = 1) -> None:
        self.cases += n

    def check(self, cond: bool, msg: str, witness=None) -> None:
        self.assertions += 1
        if not cond:
            raise InvariantViolation(msg, witness)

    def eq(self, got, want, msg: str, witness=None) -> None:
        self.assertions += 1
        if got != want:
            raise InvariantViolation(f"{msg}: got {got!r}, want {want!r}", witness)

    def fail(self, msg: str, witness=None):
        self.assertions += 1
        raise InvariantViolation(msg, witness)

    def counterexample(self, cid: str, description: str, witness) -> None:
        """Record an expected counterexample (asserted to be reproducible)."""
        self.assertions += 1
        self.counterexamples.append((cid, description, witness))

    def report(self, elapsed: float) -> None:
        print(
            f"PASS {self.name}: {self.assertions} assertions, "
            f"{self.cases} cases, {len(self.counterexamples)} counterexample(s), "
            f"{elapsed:.2f}s"
        )
        for cid, description, witness in self.counterexamples:
            print(f"  COUNTEREXAMPLE {cid}: {description}")
            print(f"    witness: {witness!r}")


def run_model(name: str, fn) -> bool:
    t0 = time.perf_counter()
    checker = Checker(name)
    try:
        fn(checker)
    except InvariantViolation as exc:
        print(f"FAIL {name}: {exc}")
        return False
    checker.report(time.perf_counter() - t0)
    return True


def z3_available() -> bool:
    return shutil.which("z3") is not None


def run_z3(smt: str, timeout: int = 30) -> tuple[str, str]:
    proc = subprocess.run(
        ["z3", "-in"], input=smt, text=True, capture_output=True, timeout=timeout
    )
    return proc.stdout.strip(), proc.stderr.strip()


def prove_smt(name: str, decls: list[str], pre: list[str], goal: str) -> bool:
    """Prove `pre => goal` over the declared domain with z3; print PROVED/FAILED."""
    if not z3_available():
        print(f"SKIP {name}: z3 CLI not found")
        return True
    smt = "(set-logic QF_LIA)\n" + "\n".join(decls) + "\n"
    for p in pre:
        smt += f"(assert {p})\n"
    smt += f"(assert (not {goal}))\n(check-sat)\n"
    out, err = run_z3(smt)
    if out == "unsat":
        print(f"PROVED {name}")
        return True
    print(f"FAILED {name}: z3 returned {out!r} {err!r}")
    if out == "sat":
        model_smt = smt.replace("(check-sat)", "(check-sat)\n(get-model)")
        mout, _ = run_z3(model_smt)
        print(mout)
    return False


def prove_smt_logic(
    name: str, logic: str, decls: list[str], pre: list[str], goal: str
) -> bool:
    """Prove `pre => goal` in an arbitrary SMT logic with z3; print PROVED/FAILED."""
    if not z3_available():
        print(f"SKIP {name}: z3 CLI not found")
        return True
    smt = f"(set-logic {logic})\n" + "\n".join(decls) + "\n"
    for p in pre:
        smt += f"(assert {p})\n"
    smt += f"(assert (not {goal}))\n(check-sat)\n"
    out, err = run_z3(smt)
    if out == "unsat":
        print(f"PROVED {name}")
        return True
    print(f"FAILED {name}: z3 returned {out!r} {err!r}")
    if out == "sat":
        model_smt = smt.replace("(check-sat)", "(check-sat)\n(get-model)")
        mout, _ = run_z3(model_smt)
        print(mout)
    return False


def prove_smt_bv(name: str, decls: list[str], pre: list[str], goal: str) -> bool:
    """Prove a QF_BV goal with z3; print PROVED/FAILED."""
    return prove_smt_logic(name, "QF_BV", decls, pre, goal)


def expect_sat(name: str, logic: str, decls: list[str], constraints: list[str]) -> bool:
    """Check a satisfiability witness (tightness / non-vacuity) with z3."""
    if not z3_available():
        print(f"SKIP {name}: z3 CLI not found")
        return True
    smt = f"(set-logic {logic})\n" + "\n".join(decls) + "\n"
    for p in constraints:
        smt += f"(assert {p})\n"
    smt += "(check-sat)\n"
    out, err = run_z3(smt)
    if out == "sat":
        print(f"SAT {name}")
        return True
    print(f"FAILED {name}: expected sat, z3 returned {out!r} {err!r}")
    return False


def run_smt_suite(name: str, proofs) -> bool:
    t0 = time.perf_counter()
    ok = True
    count = 0
    for proof in proofs:
        count += 1
        if not proof():
            ok = False
    if ok:
        print(f"PASS {name}: {count} SMT proof(s), {time.perf_counter() - t0:.2f}s")
    return ok
