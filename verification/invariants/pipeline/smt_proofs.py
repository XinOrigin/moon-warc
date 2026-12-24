"""SMT proofs (z3 CLI) for the arithmetic/combinatorial invariants of the pipeline models.

Each proof is `pre => goal` checked by asserting the negation and expecting unsat.
Proofs are skipped cleanly when the z3 CLI is not installed.
"""

from __future__ import annotations

from checklib import expect_sat, prove_smt_logic, run_smt_suite


def proof_segment_next_end() -> bool:
    decls = [
        "(declare-const pos Int)",
        "(declare-const max_seg Int)",
        "(declare-const total Int)",
    ]
    pre = ["(>= pos 0)", "(< pos total)", "(> max_seg 0)"]
    goal = (
        "(let ((end (ite (< max_seg (- total pos)) (+ pos max_seg) total))) "
        "(and (> end pos) (<= end total) (<= (- end pos) max_seg)))"
    )
    return prove_smt_logic("P1 segment next_segment_end progress/bounds", "QF_LIA", decls, pre, goal)


def proof_segment_slices() -> bool:
    ok = True
    for n in range(2, 7):
        decls = [
            "(declare-const total Int)",
            "(declare-const m Int)",
            "(define-fun l1 () Int m)",
            "(define-fun p1 () Int m)",
        ]
        for i in range(2, n + 1):
            decls.append(
                f"(define-fun l{i} () Int (ite (< m (- total p{i - 1})) m (- total p{i - 1})))"
            )
            decls.append(f"(define-fun p{i} () Int (+ p{i - 1} l{i}))")
        pre = [
            "(> m 0)",
            f"(> total (* {n - 1} m))",
            f"(<= total (* {n} m))",
        ]
        lengths = [f"l{i}" for i in range(1, n + 1)]
        sum_expr = "(+ " + " ".join(lengths) + ")"
        bounds = "(and " + " ".join(
            f"(and (> {l} 0) (<= {l} m))" for l in lengths
        ) + ")"
        goal = f"(and (= p{n} total) (= {sum_expr} total) {bounds})"
        ok &= prove_smt_logic(
            f"P2 segment slice sum/bounds (n={n})", "QF_LIA", decls, pre, goal
        )
    return ok


def proof_reassemble_overflow() -> bool:
    decls = ["(declare-const total Int)", "(declare-const len Int)"]
    pre = ["(>= total 0)", "(> len 0)"]
    goal = "(= (> total (- 2147483647 len)) (> (+ total len) 2147483647))"
    return prove_smt_logic(
        "P3 reassemble 2GiB overflow check equivalence", "QF_LIA", decls, pre, goal
    )


def proof_simhash_pigeonhole() -> bool:
    decls = [f"(declare-const b{i} Int)" for i in range(64)]
    pre = [f"(and (<= 0 b{i}) (<= b{i} 1))" for i in range(64)]
    pre.append("(<= (+ " + " ".join(f"b{i}" for i in range(64)) + ") 3)")
    band_zero = []
    for band in range(4):
        bits = " ".join(f"b{band * 16 + j}" for j in range(16))
        band_zero.append(f"(= (+ {bits}) 0)")
    goal = "(or " + " ".join(band_zero) + ")"
    ok = prove_smt_logic(
        "P4 SimHash 4x16-bit pigeonhole (hamming <= 3 leaves an equal band)",
        "QF_LIA", decls, pre, goal,
    )
    ok &= expect_sat(
        "P4b SimHash bound tightness (4 bits, one per band)",
        "QF_LIA",
        ["(declare-const c0 Int)", "(declare-const c1 Int)",
         "(declare-const c2 Int)", "(declare-const c3 Int)"],
        ["(>= c0 1)", "(>= c1 1)", "(>= c2 1)", "(>= c3 1)",
         "(= (+ c0 c1 c2 c3) 4)"],
    )
    return ok


def proof_wacz_limits() -> bool:
    ok = True
    ok &= prove_smt_logic(
        "P5a WACZ cumulative index limit preservation",
        "QF_LIA",
        ["(declare-const cumulative Int)", "(declare-const length Int)", "(declare-const max Int)"],
        ["(<= cumulative max)", "(<= length (- max cumulative))", "(>= length 0)"],
        "(<= (+ cumulative length) max)",
    )
    ok &= prove_smt_logic(
        "P5b CDXJ range bounds equivalence",
        "QF_LIA",
        ["(declare-const off Int)", "(declare-const length Int)", "(declare-const size Int)"],
        ["(>= off 0)", "(> length 0)", "(>= size 0)"],
        "(= (or (> off size) (> length (- size off))) (> (+ off length) size))",
    )
    ok &= prove_smt_logic(
        "P5c remote manifest wire guard preservation",
        "QF_LIA",
        ["(declare-const planned Int)", "(declare-const wire Int)", "(declare-const max Int)"],
        ["(<= planned max)", "(<= wire (- max planned))"],
        "(<= (+ planned wire) max)",
    )
    ok &= prove_smt_logic(
        "P5d max_total_manifest overflow guard",
        "QF_LIA",
        ["(declare-const max_manifest Int)"],
        ["(>= max_manifest 0)", "(<= max_manifest 9223372036854775807)"],
        "(let ((mt (ite (> max_manifest (div 9223372036854775807 4)) 9223372036854775807 (* 4 max_manifest)))) "
        "(and (>= mt max_manifest) (<= mt 9223372036854775807)))",
    )
    return ok


def proof_remote_accounting() -> bool:
    ok = True
    ok &= prove_smt_logic(
        "P6a fetched manifest wire <= planned wire preservation",
        "QF_LIA",
        ["(declare-const planned Int)", "(declare-const fetched Int)", "(declare-const wire Int)"],
        ["(>= fetched 0)", "(<= fetched planned)", "(>= wire 0)"],
        "(<= (+ fetched wire) (+ planned wire))",
    )
    ok &= prove_smt_logic(
        "P6b fetched manifest bytes <= planned uncompressed preservation",
        "QF_LIA",
        ["(declare-const planned Int)", "(declare-const fetched Int)", "(declare-const plain Int)"],
        ["(>= fetched 0)", "(<= fetched planned)", "(>= plain 0)"],
        "(<= (+ fetched plain) (+ planned plain))",
    )
    ok &= prove_smt_logic(
        "P6c round_trips <= request_count with one unit of slack",
        "QF_LIA",
        ["(declare-const rc Int)", "(declare-const rt Int)", "(declare-const slack Int)"],
        ["(>= rt 0)", "(<= rt rc)", "(= slack (- rc rt))", "(>= slack 1)"],
        "(<= (+ rt 1) rc)",
    )
    ok &= prove_smt_logic(
        "P6d bandwidth_saved_pct in [0,100] for non-negative ratio",
        "QF_LRA",
        ["(declare-const r Real)", "(declare-const pct Real)"],
        ["(>= r 0)",
         "(= pct (ite (< (- 1 r) 0) 0 (* (- 1 r) 100)))"],
        "(and (<= 0 pct) (<= pct 100))",
    )
    return ok


def proof_minhash() -> bool:
    ok = True
    ok &= prove_smt_logic(
        "P7a MinHash LSH rows per band >= 2",
        "QF_NIA",
        ["(declare-const num_perm Int)", "(declare-const b Int)"],
        ["(>= num_perm 2)", "(>= b 1)", "(<= (+ b b) num_perm)"],
        "(>= (div num_perm b) 2)",
    )
    for r, b in [(2, 2), (3, 2), (2, 3), (4, 4)]:
        decls = [
            "(declare-const t Real)", "(declare-const x Real)",
            "(declare-const miss Real)", "(declare-const recall Real)",
        ]
        x_expr = "(* t t)" if r == 2 else ("(* t t t)" if r == 3 else "(* t t t t)")
        miss_expr = "(* " + " ".join([f"(- 1 x)"] * b) + ")"
        pre = [
            "(<= 0 t)", "(<= t 1)",
            f"(= x {x_expr})",
            f"(= miss {miss_expr})",
            "(= recall (- 1 miss))",
        ]
        ok &= prove_smt_logic(
            f"P7b MinHash recall in [0,1] (r={r}, b={b})",
            "QF_NRA", decls, pre, "(and (<= 0 recall) (<= recall 1))",
        )
    return ok


def proof_timestamp_lexical() -> bool:
    decls = [f"(declare-const a{i} Int)" for i in range(14)] + [
        f"(declare-const b{i} Int)" for i in range(14)
    ]
    pre = [f"(and (<= 0 a{i}) (<= a{i} 9))" for i in range(14)]
    pre += [f"(and (<= 0 b{i}) (<= b{i} 9))" for i in range(14)]

    def lex_expr(prefix_a: str, prefix_b: str, n: int) -> str:
        expr = "0"
        for i in range(n - 1, -1, -1):
            expr = (
                f"(ite (< {prefix_a}{i} {prefix_b}{i}) -1 "
                f"(ite (> {prefix_a}{i} {prefix_b}{i}) 1 {expr}))"
            )
        return expr

    lex = lex_expr("a", "b", 14)

    def field(prefix: str, start: int, width: int) -> str:
        terms = []
        for j in range(width):
            power = 10 ** (width - 1 - j)
            terms.append(f"(* {power} {prefix}{start + j})")
        return "(+ " + " ".join(terms) + ")"

    fields = [(0, 4), (4, 2), (6, 2), (8, 2), (10, 2), (12, 2)]
    tuple_expr = "0"
    for start, width in reversed(fields):
        fa = field("a", start, width)
        fb = field("b", start, width)
        tuple_expr = (
            f"(ite (< {fa} {fb}) -1 (ite (> {fa} {fb}) 1 {tuple_expr}))"
        )
    goal = f"(and (= (< {lex} 0) (< {tuple_expr} 0)) (= (= {lex} 0) (= {tuple_expr} 0)))"
    return prove_smt_logic(
        "P8 14-digit timestamp lexical order == chronological order",
        "QF_LIA", decls, pre, goal,
    )


def main() -> int:
    proofs = [
        proof_segment_next_end,
        proof_segment_slices,
        proof_reassemble_overflow,
        proof_simhash_pigeonhole,
        proof_wacz_limits,
        proof_remote_accounting,
        proof_minhash,
        proof_timestamp_lexical,
    ]
    ok = run_smt_suite("smt-proofs", proofs)
    return 0 if ok else 1


if __name__ == "__main__":
    raise SystemExit(main())
