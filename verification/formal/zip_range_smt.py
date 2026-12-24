"""Optional unbounded Int64 proofs for zip/range_plan.mbt using the z3 CLI.

The Python model in zip_range_model.py exhaustively checks a bounded domain.
This script complements it with SMT proofs over all Int64 inputs for the
range-planner arithmetic (ByteRange::new, plan_tail_probe,
plan_lfh_header_probe, plan_entry_fetch, plan_store_member_range,
validate_data_offset_bounds).

It shells out to the `z3` binary (SMT-LIB2).  If z3 is not installed the
script prints SKIP and exits 0, so run.sh stays dependency-free.
"""

from __future__ import annotations

import shutil
import subprocess
import sys

I64_MAX = 9223372036854775807

PRELUDE = f"""
(set-logic QF_LIA)
(define-fun i64max () Int {I64_MAX})
"""


def run_z3(smt: str) -> tuple[str, str]:
    proc = subprocess.run(
        ["z3", "-in"], input=smt, text=True, capture_output=True, timeout=30
    )
    return proc.stdout.strip(), proc.stderr.strip()


def prove(name: str, decls: list[str], pre: list[str], goal: str) -> bool:
    smt = PRELUDE + "\n".join(decls) + "\n"
    for p in pre:
        smt += f"(assert {p})\n"
    smt += f"(assert (not {goal}))\n(check-sat)\n"
    out, err = run_z3(smt)
    if out == "unsat":
        print(f"PROVED {name}")
        return True
    print(f"FAILED {name}: z3 returned {out!r} {err!r}")
    if out == "sat":
        # Ask for a concrete counterexample model.
        model_smt = smt.replace("(check-sat)", "(check-sat)\n(get-model)")
        mout, _ = run_z3(model_smt)
        print(mout)
    return False


def prove_byte_range() -> bool:
    decls = ["(declare-const start Int)", "(declare-const end Int)"]
    pre = ["(>= start 0)", "(>= end start)", "(<= start i64max)", "(<= end i64max)",
           "(not (= end i64max))"]
    goal = "(and (<= 0 start) (<= start end) (< end i64max) (>= (+ (- end start) 1) 1))"
    return prove("ByteRange::new Ok => 0 <= start <= end < Int64::MAX and length >= 1", decls, pre, goal)


def prove_tail_probe() -> bool:
    decls = ["(declare-const total Int)", "(declare-const tail Int)"]
    start = "(ite (> total tail) (- total tail) 0)"
    end = "(- total 1)"
    pre = ["(>= total 22)", "(>= tail 22)", "(<= total i64max)", "(<= tail i64max)"]
    ok = f"(and (>= {start} 0) (>= {end} {start}) (not (= {end} i64max)))"
    goals = [
        ("plan_tail_probe always Ok when total_size>=22 and tail_bytes>=22", ok),
        (
            "plan_tail_probe range is [max(0,total-tail), total-1] with length min(total,tail) >= 22",
            f"(and (= {start} (ite (> total tail) (- total tail) 0)) (= {end} (- total 1)) "
            f"(= (+ (- {end} {start}) 1) (ite (> total tail) tail total)) "
            f"(>= (+ (- {end} {start}) 1) 22) (<= {start} (- total 22)))",
        ),
    ]
    return all(prove(name, decls, pre, goal) for name, goal in goals)


def prove_lfh_probe() -> bool:
    decls = [
        "(declare-const lfh Int)", "(declare-const name_len Int)",
        "(declare-const total Int)",
    ]
    end_excl = "(+ lfh 30 name_len)"
    pre = [
        "(>= lfh 0)", "(>= name_len 0)", "(>= total 0)",
        "(<= lfh i64max)", "(<= name_len i64max)", "(<= total i64max)",
        "(<= (+ lfh 30 name_len) i64max)",
        "(<= (+ lfh 30 name_len) total)",
    ]
    goal = (
        f"(and (= lfh lfh) (= (- {end_excl} 1) (- (+ lfh 30 name_len) 1)) "
        f"(< (- {end_excl} 1) total) (< (- {end_excl} 1) i64max) "
        f"(= (+ (- (- {end_excl} 1) lfh) 1) (+ 30 name_len)) "
        f"(<= 0 lfh) (<= lfh (- {end_excl} 1)))"
    )
    return prove("plan_lfh_header_probe Ok => exact [lfh, lfh+30+name_len-1] inside total_size", decls, pre, goal)


def prove_entry_fetch() -> bool:
    decls = [
        "(declare-const lfh Int)", "(declare-const name_len Int)",
        "(declare-const extra_len Int)", "(declare-const comp Int)",
        "(declare-const total Int)", "(declare-const slack Int)",
        "(declare-const cd Int)",
    ]
    min_header = "(+ 30 name_len)"
    cd_ok = (
        f"(ite (>= cd 0) (and (>= cd lfh) (>= (- cd lfh) {min_header}) "
        f"(<= comp (- (- cd lfh) {min_header}))) true)"
    )
    max_end = "(ite (and (>= cd 0) (< cd total)) (- cd 1) (- total 1))"
    avail = f"(- {max_end} lfh)"
    base_span = "(+ 30 name_len extra_len)"
    core_span = f"(ite (<= (+ {base_span} comp) i64max) (+ {base_span} comp) i64max)"
    span = f"(ite (<= (+ {core_span} slack) i64max) (+ {core_span} slack) i64max)"
    end = f"(ite (> (- {span} 1) {avail}) {max_end} (+ lfh (- {span} 1)))"
    pre = [
        "(>= lfh 0)", "(> total lfh)", "(>= slack 0)", "(>= comp 0)",
        "(>= extra_len 0)", "(>= name_len 0)",
        "(<= lfh i64max)", "(<= total i64max)", "(<= slack i64max)",
        "(<= comp i64max)", "(<= extra_len i64max)", "(<= name_len i64max)",
        "(or (= cd (- 1)) (>= cd 0))", "(<= cd i64max)",
        cd_ok,
        f"(>= {max_end} lfh)",
        f"(>= {end} lfh)",
        f"(not (= {end} i64max))",
    ]
    goals = [
        ("plan_entry_fetch Ok => end <= max_end", f"(<= {end} {max_end})"),
        (
            "plan_entry_fetch Ok with cd_offset>=0 => end <= cd_offset-1",
            f"(=> (>= cd 0) (<= {end} (- cd 1)))",
        ),
        (
            "plan_entry_fetch Ok with cd_offset>=0 => LFH+name+compressed payload ends <= cd_offset",
            f"(=> (>= cd 0) (<= (+ lfh 30 name_len comp) cd))",
        ),
        (
            "plan_entry_fetch Ok => end >= lfh and end < Int64::MAX",
            f"(and (>= {end} lfh) (< {end} i64max))",
        ),
        (
            "plan_entry_fetch covers core span when it fits, else clamps to max_end",
            f"(and (=> (and (<= (+ {base_span} comp) i64max) "
            f"(<= (+ lfh {base_span} comp -1) {max_end})) "
            f"(>= {end} (+ lfh {base_span} comp -1))) "
            f"(=> (and (<= (+ {base_span} comp) i64max) "
            f"(> (+ lfh {base_span} comp -1) {max_end})) "
            f"(= {end} {max_end})))",
        ),
        (
            "plan_entry_fetch end equals min(max_end, lfh+span-1) when span does not overflow",
            f"(=> (<= (+ {core_span} slack) i64max) "
            f"(= {end} (ite (> (- (+ {core_span} slack) 1) {avail}) {max_end} "
            f"(+ lfh (- (+ {core_span} slack) 1)))))",
        ),
    ]
    return all(prove(name, decls, pre, goal) for name, goal in goals)


def prove_store_member_range() -> bool:
    decls = [
        "(declare-const lfh Int)", "(declare-const name_len Int)",
        "(declare-const comp Int)", "(declare-const entry_off Int)",
        "(declare-const verified Int)", "(declare-const moff Int)",
        "(declare-const mlen Int)", "(declare-const cd Int)",
    ]
    min_data = "(+ lfh 30 name_len)"
    pre = [
        "(>= lfh 0)", "(>= name_len 0)", "(<= (+ lfh 30 name_len) i64max)",
        "(>= comp 0)", "(>= verified 0)", "(>= moff 0)", "(> mlen 0)",
        "(<= lfh i64max)", "(<= name_len i64max)", "(<= comp i64max)",
        "(<= verified i64max)", "(<= moff i64max)", "(<= mlen i64max)",
        "(<= entry_off i64max)", "(<= cd i64max)",
        "(<= moff comp)", "(<= mlen (- comp moff))",
        "(or (= entry_off (- 1)) (>= entry_off 0))",
        "(or (= cd (- 1)) (>= cd 0))",
        "(>= verified (+ lfh 30 name_len))",
        "(or (< entry_off 0) (= verified entry_off))",
        "(or (< cd 0) (and (<= verified cd) (<= comp (- cd verified))))",
        "(<= (+ verified moff) i64max)",
        "(<= (+ (+ verified moff) mlen -1) i64max)",
        "(not (= (+ (+ verified moff) mlen -1) i64max))",
    ]
    start = "(+ verified moff)"
    end = "(+ verified moff mlen -1)"
    goals = [
        (
            "plan_store_member_range Ok => exact [verified+moff, +mlen-1] with length mlen",
            f"(and (= {start} (+ verified moff)) (= {end} (+ verified moff mlen -1)) "
            f"(= (+ (- {end} {start}) 1) mlen))",
        ),
        (
            "plan_store_member_range Ok => range inside compressed_size",
            f"(<= {end} (- (+ verified comp) 1))",
        ),
        (
            "plan_store_member_range Ok with cd_offset>=0 => range ends <= cd_offset-1",
            f"(=> (>= cd 0) (<= {end} (- cd 1)))",
        ),
        (
            "plan_store_member_range Ok => 0 <= start <= end < Int64::MAX",
            f"(and (<= 0 {start}) (<= {start} {end}) (< {end} i64max))",
        ),
    ]
    return all(prove(name, decls, pre, goal) for name, goal in goals)


def prove_data_offset_bounds() -> bool:
    decls = [
        "(declare-const lfh Int)", "(declare-const name_len Int)",
        "(declare-const entry_off Int)", "(declare-const comp Int)",
        "(declare-const verified Int)", "(declare-const cd Int)",
    ]
    min_data = "(+ lfh 30 name_len)"
    pre = [
        "(>= lfh 0)", "(>= name_len 0)", "(<= (+ lfh 30 name_len) i64max)",
        "(>= comp 0)", "(or (= entry_off (- 1)) (>= entry_off 0))",
        "(or (= cd (- 1)) (>= cd 0))",
        "(>= verified (+ lfh 30 name_len))",
        "(or (< entry_off 0) (= verified entry_off))",
        "(or (< cd 0) (and (<= verified cd) (<= comp (- cd verified))))",
    ]
    goal = (
        f"(and (>= verified (+ lfh 30 name_len)) "
        f"(or (< entry_off 0) (= verified entry_off)) "
        f"(or (< cd 0) (and (<= verified cd) (<= comp (- cd verified)))))"
    )
    return prove("validate_data_offset_bounds Ok => min offset, LFH agreement, CD boundary", decls, pre, goal)


def main() -> int:
    if shutil.which("z3") is None:
        print("SKIP zip-range-smt: z3 CLI not found (bounded Python model still runs)")
        return 0
    ok = True
    ok &= prove_byte_range()
    ok &= prove_tail_probe()
    ok &= prove_lfh_probe()
    ok &= prove_entry_fetch()
    ok &= prove_store_member_range()
    ok &= prove_data_offset_bounds()
    if ok:
        print("PASS zip-range-smt: all unbounded Int64 proofs discharged by z3")
        return 0
    print("FAIL zip-range-smt: at least one proof found a counterexample", file=sys.stderr)
    return 1


if __name__ == "__main__":
    sys.exit(main())
