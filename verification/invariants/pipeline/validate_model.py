"""Executable model of validate/validate.mbt, validate/revisit.mbt, validate/mode.mbt.

Covers:
  V1  ValidationReport aggregation (error_count / warning_count / is_valid)
  V2  duplicate WARC-Record-ID summarized once per duplicated ID
  V3  resolve_revisits target invariants (payload-bearing, no self-target, cycle-free)
  V4  strict vs compat diagnostic correspondence (documented downgrades; code-changing request-line case)
  V5  ISO 28500 §9 segment-chain validation (accepted chains + error completeness)
  V6  revisit digest verification leniency (inconclusive target treated as match)
  V7  lenient parse completeness / prefix invariants
  V8  CLI compat append_truncated_warning invariants
  V9  diagnostic code inventory vs docs (40 codes, docs aligned)
"""

from __future__ import annotations

import itertools
from pathlib import Path

from checklib import Checker, run_model

ROOT = Path(__file__).resolve().parents[3]

PAYLOAD_BEARING = {"response", "resource", "conversion"}
KNOWN_ALGOS = {"md5", "sha1", "sha256", "sha384", "sha512"}

DIAGNOSTIC_CODES = {
    "BLOCK_DIGEST_MISMATCH",
    "CONTENT_LENGTH_MISMATCH",
    "DUPLICATE_HEADER",
    "DUPLICATE_RECORD_ID",
    "HTTP_REQUEST_LINE_WITHOUT_VERSION",
    "INCOMPLETE_SEGMENTED_RECORD",
    "INVALID_BLOCK_DIGEST",
    "INVALID_CONCURRENT_TO",
    "INVALID_CONTENT_LENGTH",
    "INVALID_HTTP_CHUNKED_BODY",
    "INVALID_HTTP_PAYLOAD",
    "INVALID_PAYLOAD_DIGEST",
    "INVALID_RECORD_ID",
    "INVALID_REFERS_TO",
    "INVALID_SEGMENT_NUMBER",
    "INVALID_SEGMENT_ORIGIN_ID",
    "INVALID_SEGMENT_TOTAL_LENGTH",
    "INVALID_SEGMENT_TRUNCATION",
    "INVALID_WARC_DATE",
    "INVALID_WARC_TYPE",
    "MISSING_RECORD_ID",
    "MISSING_SEGMENT_ORIGIN_ID",
    "MISSING_TARGET_URI",
    "MISSING_WARC_DATE",
    "MISSING_WARC_PROFILE",
    "MISSING_WARC_TYPE",
    "OUT_OF_ORDER_SEGMENT",
    "PARSE_ERROR",
    "PAYLOAD_DIGEST_MATCHES_RAW_BODY",
    "PAYLOAD_DIGEST_MATCHES_RAW_CHUNKED",
    "PAYLOAD_DIGEST_MISMATCH",
    "SEGMENT_TARGET_URI_MISMATCH",
    "SEGMENT_TOTAL_LENGTH_MISMATCH",
    "TRUNCATED_ARCHIVE",
    "UNRESOLVED_CONCURRENT_TO",
    "UNRESOLVED_REFERS_TO",
    "UNRESOLVED_REVISIT",
    "UNRESOLVED_SEGMENT_ORIGIN_ID",
    "UNSUPPORTED_DIGEST_ALGORITHM",
    "WARC10_FRACTIONAL_DATE",
}


# ---------------------------------------------------------------------------
# V1: report aggregation
# ---------------------------------------------------------------------------

def model_report(record_count: int, diags: list[dict]) -> dict:
    errors = sum(1 for d in diags if d["severity"] == "Error")
    warnings = sum(1 for d in diags if d["severity"] == "Warning")
    return {
        "record_count": record_count,
        "error_count": errors,
        "warning_count": warnings,
        "diagnostics": diags,
        "valid": errors == 0,
    }


def check_report_aggregation(c: Checker) -> None:
    for n in range(6):
        for mask in range(1 << n):
            diags = [
                {"severity": "Error" if (mask >> i) & 1 else "Warning", "code": "X"}
                for i in range(n)
            ]
            c.case()
            rep = model_report(n, diags)
            c.eq(rep["error_count"], sum(1 for d in diags if d["severity"] == "Error"), "error_count")
            c.eq(rep["warning_count"], sum(1 for d in diags if d["severity"] == "Warning"), "warning_count")
            c.eq(rep["error_count"] + rep["warning_count"], len(diags), "counts sum to diagnostics")
            c.eq(rep["valid"], rep["error_count"] == 0, "is_valid == (error_count == 0)")
            c.eq(rep["record_count"], n, "record_count")


# ---------------------------------------------------------------------------
# V2: duplicate record ID summarized once per duplicated ID
# ---------------------------------------------------------------------------

def model_duplicate_id_diags(ids: list[str | None]) -> list[tuple[int, str, int]]:
    counts: dict[str, int] = {}
    indices: dict[str, list[int]] = {}
    for idx, rid in enumerate(ids):
        if rid is not None:
            counts[rid] = counts.get(rid, 0) + 1
            indices.setdefault(rid, []).append(idx)
    out = []
    for idx, rid in enumerate(ids):
        if rid is not None and len(indices[rid]) > 1 and indices[rid][0] == idx:
            out.append((idx, rid, len(indices[rid])))
    return out


def check_duplicate_id_summary(c: Checker) -> None:
    alphabet = [None, "A", "B", "C"]
    for n in range(6):
        for ids in itertools.product(alphabet, repeat=n):
            c.case()
            diags = model_duplicate_id_diags(list(ids))
            counts: dict[str, int] = {}
            for rid in ids:
                if rid is not None:
                    counts[rid] = counts.get(rid, 0) + 1
            expected = {rid for rid, cnt in counts.items() if cnt > 1}
            c.eq({rid for _, rid, _ in diags}, expected, "one diagnostic per duplicated ID")
            c.eq(len(diags), len(expected), "no duplicate diagnostics")
            for idx, rid, cnt in diags:
                c.eq(idx, ids.index(rid), "diagnostic at first occurrence")
                c.eq(cnt, counts[rid], "occurrence count")
                c.check(idx >= 0 and idx < n, "diagnostic index in range")


# ---------------------------------------------------------------------------
# V3/V6: revisit resolution and digest verification
# ---------------------------------------------------------------------------

def parse_digest(raw: str | None):
    if raw is None:
        return None
    if ":" not in raw:
        return None
    algo, val = raw.split(":", 1)
    if not algo or not val:
        return None
    if algo in KNOWN_ALGOS:
        return (algo, val)
    if algo.startswith("sha") and algo[3:].isdigit():
        return ("other:" + algo, val)
    return None


def canonical_digest_key(raw: str | None) -> str | None:
    parsed = parse_digest(raw)
    if parsed is None:
        return None
    algo, val = parsed
    if algo.startswith("other:"):
        return "other:" + algo[6:] + ":" + val
    return algo + ":" + val


def canonical_uri(uri: str) -> str:
    """Small RFC 3986-ish normalization model (host case + default port)."""
    if "://" not in uri:
        return uri
    scheme, rest = uri.split("://", 1)
    if "/" in rest:
        host, path = rest.split("/", 1)
        path = "/" + path
    else:
        host, path = rest, ""
    host = host.lower()
    if host.endswith(":80") and scheme.lower() == "http":
        host = host[:-3]
    if host.endswith(":443") and scheme.lower() == "https":
        host = host[:-4]
    return scheme.lower() + "://" + host + path


def make_rec(
    idx: int,
    wtype: str,
    rid: str,
    uri: str = "",
    pd: str | None = None,
    refers_to: str | None = None,
    ref_uri: str | None = None,
    ref_date: str | None = None,
    segmented: bool = False,
    truncated: bool = False,
    entity_digest: str | None = None,
    http_parse_ok: bool = True,
) -> dict:
    return {
        "idx": idx,
        "wtype": wtype,
        "rid": rid,
        "uri": uri,
        "pd": pd,
        "refers_to": refers_to,
        "ref_uri": ref_uri,
        "ref_date": ref_date,
        "segmented": segmented,
        "truncated": truncated,
        "entity_digest": entity_digest,
        "http_parse_ok": http_parse_ok,
    }


def has_revisit_original_capture_hint(hdr: dict) -> bool:
    return bool((hdr.get("ref_uri") or "").strip()) or bool((hdr.get("ref_date") or "").strip())


def verify_digest_against_target_payload(rev_pd: str, target: dict) -> bool | None:
    if target["segmented"] or target["truncated"]:
        return None
    if parse_digest(rev_pd) is None:
        return None
    if target["wtype"] == "response" and target["http_parse_ok"]:
        if target["entity_digest"] is None:
            return None
        return canonical_digest_key(rev_pd) == canonical_digest_key(target["entity_digest"])
    if target["wtype"] in PAYLOAD_BEARING:
        if target["entity_digest"] is None:
            return None
        return canonical_digest_key(rev_pd) == canonical_digest_key(target["entity_digest"])
    return None


def compare_revisit_digests(rev_pd: str, target_pd: str, target: dict) -> bool | None:
    rp = parse_digest(rev_pd)
    tp = parse_digest(target_pd)
    if rp is None or tp is None:
        return None
    ra, rv = rp
    ta, tv = tp
    if ra == ta:
        return rv == tv
    if ra.startswith("other:") and ta.startswith("other:"):
        return True
    res = verify_digest_against_target_payload(rev_pd, target)
    return True if res is None else res


def vrh(rev_pd: str, target: dict) -> bool | None:
    if parse_digest(rev_pd) is None:
        return None
    res = verify_digest_against_target_payload(rev_pd, target)
    return True if res is None else res


def resolve_revisit_by_id(records, all_id_to_index, idx, hdr, rev_id):
    ref_id = hdr.get("refers_to")
    if not ref_id:
        return ("NoIdMatch", None)
    if rev_id and ref_id == rev_id:
        return ("InvalidExplicitTarget", None)
    if ref_id not in all_id_to_index:
        return ("NoIdMatch", None)
    visited = {idx}
    result = ("NoIdMatch", None)
    cur_ref = ref_id
    while True:
        t_idx = all_id_to_index.get(cur_ref)
        if t_idx is None:
            break
        if t_idx in visited:
            result = ("InvalidExplicitTarget", None)
            break
        visited.add(t_idx)
        target = records[t_idx]
        twt = target["wtype"]
        if twt in PAYLOAD_BEARING:
            if hdr.get("pd") is not None and target["pd"] is not None:
                if compare_revisit_digests(hdr["pd"], target["pd"], target) is not True:
                    result = ("InvalidExplicitTarget", None)
                    break
            elif hdr.get("pd") is not None and target["pd"] is None:
                if vrh(hdr["pd"], target) is not True:
                    result = ("InvalidExplicitTarget", None)
                    break
            result = ("ResolvedId", (t_idx, target["rid"]))
            break
        elif twt == "revisit":
            if hdr.get("pd") is not None and target["pd"] is not None:
                if compare_revisit_digests(hdr["pd"], target["pd"], target) is not True:
                    result = ("InvalidExplicitTarget", None)
                    break
            next_ref = target.get("refers_to")
            if next_ref:
                if target["rid"] == next_ref:
                    result = ("InvalidExplicitTarget", None)
                    break
                cur_ref = next_ref
            else:
                break
        elif twt == "request" and has_revisit_original_capture_hint(hdr):
            result = ("NoIdMatch", None)
            break
        else:
            result = ("InvalidExplicitTarget", None)
            break
    return result


def resolve_revisits(records: list[dict]) -> list[dict]:
    all_id_to_index: dict[str, int] = {}
    uri_digest_to_index: dict[str, int] = {}
    norm_uri_digest_to_index: dict[str, int] = {}
    for idx, rec in enumerate(records):
        rid = rec["rid"]
        if rid is not None and rid not in all_id_to_index:
            all_id_to_index[rid] = idx
        if rec["wtype"] in PAYLOAD_BEARING and rec["uri"] and rec["pd"] is not None:
            ck = canonical_digest_key(rec["pd"])
            if ck is not None:
                key = rec["uri"] + "\x00" + ck
                uri_digest_to_index.setdefault(key, idx)
                nkey = canonical_uri(rec["uri"]) + "\x00" + ck
                norm_uri_digest_to_index.setdefault(nkey, idx)
    out = []
    for idx, hdr in enumerate(records):
        if hdr["wtype"] != "revisit":
            continue
        rev_id = hdr["rid"] or ""
        uri = hdr["uri"] or ""
        date = hdr.get("ref_date") or ""
        kind, target = resolve_revisit_by_id(records, all_id_to_index, idx, hdr, rev_id)
        if kind == "ResolvedId":
            t_idx, t_rid = target
            out.append({
                "revisit_index": idx,
                "revisit_id": rev_id,
                "match_kind": "ByRecordId",
                "target_index": t_idx,
                "target_record_id": t_rid,
            })
        elif kind == "InvalidExplicitTarget":
            out.append({
                "revisit_index": idx,
                "revisit_id": rev_id,
                "match_kind": "Unresolved",
                "target_index": None,
                "target_record_id": None,
            })
        else:
            matched = None
            pd = hdr.get("pd")
            if pd is not None:
                ck = canonical_digest_key(pd)
                if ck is not None:
                    ref_uri = hdr.get("ref_uri") or None
                    if ref_uri:
                        matched = uri_digest_to_index.get(ref_uri + "\x00" + ck)
                        if matched is None:
                            matched = norm_uri_digest_to_index.get(
                                canonical_uri(ref_uri) + "\x00" + ck
                            )
                    if matched is None and uri:
                        matched = uri_digest_to_index.get(uri + "\x00" + ck)
                        if matched is None:
                            matched = norm_uri_digest_to_index.get(
                                canonical_uri(uri) + "\x00" + ck
                            )
            if matched is not None:
                out.append({
                    "revisit_index": idx,
                    "revisit_id": rev_id,
                    "match_kind": "ByUriAndDigest",
                    "target_index": matched,
                    "target_record_id": records[matched]["rid"],
                })
            else:
                out.append({
                    "revisit_index": idx,
                    "revisit_id": rev_id,
                    "match_kind": "Unresolved",
                    "target_index": None,
                    "target_record_id": None,
                })
    return out


def check_revisit_resolution(c: Checker) -> None:
    target_types = ["response", "resource", "conversion", "revisit", "request", "warcinfo"]
    target_pds = [None, "sha256:match", "sha256:other", "md5:match", "bad"]
    entity_digests = [None, "sha256:match", "sha256:other"]
    seg_flags = [(False, False), (True, False), (False, True)]
    revisit_pds = [None, "sha256:match", "sha256:other", "bad", "sha999:match"]
    refers_modes = ["target", "self", "missing", None]
    http_modes = [True, False]

    found_seg_lenient = None
    found_http_lenient = None
    for ttype, tpd, ent, (seg, trunc), rpd, refmode, http_ok in itertools.product(
        target_types, target_pds, entity_digests, seg_flags, revisit_pds, refers_modes, http_modes
    ):
        c.case()
        target = make_rec(
            1, ttype, "<t>", uri="https://example.org/x", pd=tpd,
            segmented=seg, truncated=trunc, entity_digest=ent, http_parse_ok=http_ok,
        )
        refers_to = {"target": "<t>", "self": "<r>", "missing": "<missing>", None: None}[refmode]
        revisit = make_rec(
            0, "revisit", "<r>", uri="https://example.org/x", pd=rpd,
            refers_to=refers_to, ref_uri="https://example.org/x",
            ref_date="2026-12-07T10:00:00Z",
        )
        records = [revisit, target]
        out = resolve_revisits(records)
        expected_n = 1 + (1 if ttype == "revisit" else 0)
        c.eq(len(out), expected_n, "one result per revisit")
        r = out[0]
        c.eq(r["match_kind"] == "Unresolved", r["target_index"] is None, "Unresolved iff target_index None")
        if r["target_index"] is not None:
            c.check(0 <= r["target_index"] < len(records), "target index in range")
            c.check(r["target_index"] != r["revisit_index"], "no self-target")
            c.check(records[r["target_index"]]["wtype"] in PAYLOAD_BEARING, "target is payload-bearing")
        # Proven conflict with same-algorithm digests must never resolve ByRecordId.
        if (
            r["match_kind"] == "ByRecordId"
            and tpd is not None
            and rpd is not None
            and parse_digest(tpd) is not None
            and parse_digest(rpd) is not None
            and parse_digest(tpd)[0] == parse_digest(rpd)[0]
            and parse_digest(tpd)[0] in KNOWN_ALGOS
        ):
            c.eq(parse_digest(tpd)[1] == parse_digest(rpd)[1], True, "ByRecordId requires matching same-algo digest")
        # Inconclusive target (segmented/truncated or unparseable HTTP) without target pd
        # is treated as compatible by vrh.
        if (
            r["match_kind"] == "ByRecordId"
            and refmode == "target"
            and ttype in PAYLOAD_BEARING
            and tpd is None
            and rpd is not None
            and parse_digest(rpd) is not None
            and (seg or trunc or (ttype == "response" and not http_ok))
            and (seg or trunc)
        ):
            if found_seg_lenient is None:
                found_seg_lenient = {
                    "target_type": ttype, "target_pd": tpd, "segmented": seg,
                    "truncated": trunc, "revisit_pd": rpd, "refers_to": refers_to,
                }
        if (
            r["match_kind"] == "ByRecordId"
            and refmode == "target"
            and ttype == "response"
            and tpd is None
            and rpd is not None
            and parse_digest(rpd) is not None
            and not http_ok
            and not seg and not trunc
        ):
            if found_http_lenient is None:
                found_http_lenient = {
                    "target_type": ttype, "target_pd": tpd, "http_parse_ok": http_ok,
                    "revisit_pd": rpd, "refers_to": refers_to,
                }
    c.check(found_seg_lenient is not None, "expected segmented/truncated leniency witness")
    c.counterexample(
        "V3-CE1",
        "resolve_revisits resolves ByRecordId a revisit with a bogus digest when the "
        "referenced payload-bearing target is segmented/truncated and omits WARC-Payload-Digest "
        "(vrh maps inconclusive vdp None to Some(true))",
        found_seg_lenient,
    )
    c.check(found_http_lenient is not None, "expected unparseable HTTP leniency witness")
    c.counterexample(
        "V3-CE2",
        "resolve_revisits resolves ByRecordId a revisit with a bogus digest when the "
        "referenced HTTP response target has an unparseable payload and omits WARC-Payload-Digest",
        found_http_lenient,
    )

    # URI + digest fallback priority: exact ref URI > normalized ref URI > exact target URI > normalized target URI.
    uris = ["https://example.org/x", "https://EXAMPLE.org/x", "https://example.org/y"]
    digests = ["sha256:d1", "sha256:d2"]
    for target_uri, target_digest, ref_uri, revisit_uri, revisit_digest in itertools.product(
        uris, digests, [None, uris[0], uris[1], uris[2]], uris, digests
    ):
        c.case()
        target = make_rec(1, "response", "<t>", uri=target_uri, pd=target_digest, entity_digest=target_digest)
        revisit = make_rec(
            0, "revisit", "<r>", uri=revisit_uri, pd=revisit_digest,
            refers_to=None, ref_uri=ref_uri,
        )
        out = resolve_revisits([revisit, target])[0]
        expected_match = False
        if ref_uri is not None:
            if ref_uri == target_uri and revisit_digest == target_digest:
                expected_match = True
            elif canonical_uri(ref_uri) == canonical_uri(target_uri) and revisit_digest == target_digest:
                expected_match = True
        if not expected_match:
            if revisit_uri == target_uri and revisit_digest == target_digest:
                expected_match = True
            elif canonical_uri(revisit_uri) == canonical_uri(target_uri) and revisit_digest == target_digest:
                expected_match = True
        c.eq(out["match_kind"] == "ByUriAndDigest", expected_match, "URI+digest fallback match")
        if expected_match:
            c.eq(out["target_index"], 1, "fallback target index")
            c.check(out["target_index"] != out["revisit_index"], "fallback no self-target")


def check_revisit_digest_by_uri(c: Checker) -> None:
    # Model check_revisit_digest_by_uri candidate decision logic.
    def model(candidates: list[dict], ref_date_match: bool):
        matched = any(cand["cmp"] is True for cand in candidates)
        if matched:
            return None
        conflict = False
        conflict_date_match = False
        for cand in candidates:
            if cand["cmp"] is False and not cand["segmented"] and not conflict:
                conflict = True
                conflict_date_match = ref_date_match
        if conflict and conflict_date_match:
            return ("Error", "PAYLOAD_DIGEST_MISMATCH")
        if conflict:
            return ("Warning", "UNRESOLVED_REVISIT")
        if candidates:
            return ("Warning", "UNRESOLVED_REVISIT")
        return ("Warning", "UNRESOLVED_REVISIT")

    cand_attrs = [
        {"segmented": seg, "cmp": cmp}
        for seg in (False, True)
        for cmp in (True, False, None)
    ]
    lenient_witness = None
    for n in range(3):
        for cands in itertools.product(cand_attrs, repeat=n):
            for ref_date_match in (False, True):
                c.case()
                diag = model(list(cands), ref_date_match)
                matched = any(cand["cmp"] is True for cand in cands)
                conflict = any(cand["cmp"] is False and not cand["segmented"] for cand in cands)
                if matched:
                    c.eq(diag, None, "matched candidate suppresses diagnostics")
                if n == 0:
                    c.eq(diag, ("Warning", "UNRESOLVED_REVISIT"), "no candidate warns")
                if not matched and conflict:
                    if ref_date_match:
                        c.eq(diag, ("Error", "PAYLOAD_DIGEST_MISMATCH"), "conflict + date match errors")
                    else:
                        c.eq(diag, ("Warning", "UNRESOLVED_REVISIT"), "conflict without date match warns")
                if (
                    lenient_witness is None
                    and n == 1
                    and cands[0]["segmented"]
                    and cands[0]["cmp"] is True
                ):
                    lenient_witness = {"candidate": cands[0], "ref_date_match": ref_date_match}
    c.check(lenient_witness is not None, "expected segmented candidate leniency witness")
    c.counterexample(
        "V6-CE1",
        "validate_archive emits no diagnostic for a revisit whose bogus WARC-Payload-Digest "
        "is compared against a same-URI segmented/truncated record that omits WARC-Payload-Digest "
        "(cmp returns Some(true) for inconclusive targets); a non-segmented target warns UNRESOLVED_REVISIT",
        lenient_witness,
    )


# ---------------------------------------------------------------------------
# V4: strict vs compat diagnostic correspondence
# ---------------------------------------------------------------------------

SCENARIOS = [
    ("raw_chunked", "Error", "PAYLOAD_DIGEST_MATCHES_RAW_CHUNKED", "Warning", "PAYLOAD_DIGEST_MATCHES_RAW_CHUNKED"),
    ("raw_body", "Error", "PAYLOAD_DIGEST_MATCHES_RAW_BODY", "Warning", "PAYLOAD_DIGEST_MATCHES_RAW_BODY"),
    ("dup_wget", "Error", "DUPLICATE_RECORD_ID", "Warning", "DUPLICATE_RECORD_ID"),
    ("dup_warcinfo", "Error", "DUPLICATE_RECORD_ID", "Warning", "DUPLICATE_RECORD_ID"),
    ("req_no_version", "Error", "INVALID_HTTP_PAYLOAD", "Warning", "HTTP_REQUEST_LINE_WITHOUT_VERSION"),
    ("normal_error", "Error", "BLOCK_DIGEST_MISMATCH", "Error", "BLOCK_DIGEST_MISMATCH"),
    ("normal_warning", "Warning", "UNRESOLVED_REVISIT", "Warning", "UNRESOLVED_REVISIT"),
]


def check_strict_compat(c: Checker) -> None:
    downgraded = set()
    code_changed = set()
    for n in range(5):
        for seq in itertools.product(SCENARIOS, repeat=n):
            c.case()
            strict_diags = [{"severity": s[1], "code": s[2], "scenario": s[0]} for s in seq]
            compat_diags = [{"severity": s[3], "code": s[4], "scenario": s[0]} for s in seq]
            strict = model_report(n, strict_diags)
            compat = model_report(n, compat_diags)
            c.eq(len(compat_diags), len(strict_diags), "same diagnostic count")
            c.check(compat["error_count"] <= strict["error_count"], "compat never increases errors")
            c.check(compat["warning_count"] >= strict["warning_count"], "compat never decreases warnings")
            c.check(not strict["valid"] or compat["valid"], "strict valid => compat valid")
            for s, cd in zip(seq, compat_diags):
                if s[1] == "Error" and s[3] == "Warning":
                    downgraded.add(s[0])
                if s[2] != s[4]:
                    code_changed.add(s[0])
    c.check("raw_chunked" in downgraded, "raw_chunked downgraded")
    c.eq(
        downgraded,
        {"raw_chunked", "raw_body", "dup_wget", "dup_warcinfo", "req_no_version"},
        "all five documented compat downgrade scenarios downgrade",
    )
    arch = (ROOT / "docs/ARCHITECTURE.md").read_text(encoding="utf-8")
    evidence = (ROOT / "docs/EVIDENCE.md").read_text(encoding="utf-8")
    for code in (
        "PAYLOAD_DIGEST_MATCHES_RAW_CHUNKED",
        "PAYLOAD_DIGEST_MATCHES_RAW_BODY",
        "HTTP_REQUEST_LINE_WITHOUT_VERSION",
    ):
        c.check(code in arch, f"docs/ARCHITECTURE.md documents compat downgrade {code}")
        c.check(code in evidence, f"docs/EVIDENCE.md documents compat downgrade {code}")
    c.check("identical repeated `warcinfo`" in arch, "docs/ARCHITECTURE.md documents warcinfo duplicate downgrade")
    c.check("wget `<1.14.1`" in arch, "docs/ARCHITECTURE.md documents wget duplicate downgrade")
    c.check("req_no_version" in code_changed, "request-line compat changes diagnostic code")
    c.counterexample(
        "V4-CE2",
        "compat diagnostics are not a same-code subset of strict diagnostics (documented code change): "
        "strict INVALID_HTTP_PAYLOAD becomes compat HTTP_REQUEST_LINE_WITHOUT_VERSION",
        {"strict": "INVALID_HTTP_PAYLOAD", "compat": "HTTP_REQUEST_LINE_WITHOUT_VERSION"},
    )


# ---------------------------------------------------------------------------
# V5: ISO 28500 §9 segment-chain validation
# ---------------------------------------------------------------------------

def is_angle_wrapped(s: str | None) -> bool:
    if s is None:
        return False
    t = s.strip()
    if len(t) < 3 or not t.startswith("<") or not t.endswith(">"):
        return False
    return all(ord(ch) > 32 and ch not in "<>" for ch in t[1:-1])


def uris_equivalent(a: str, b: str) -> bool:
    return a == b or canonical_uri(a) == canonical_uri(b)


def model_validate_segments(records: list[dict]) -> list[dict]:
    diags: list[dict] = []

    def push(sev, code, idx, msg):
        diags.append({"severity": sev, "code": code, "record_index": idx, "message": msg})

    id_counts: dict[str, int] = {}
    id_indices: dict[str, list[int]] = {}
    record_by_id: dict[str, dict] = {}
    origin_index_by_id: dict[str, int] = {}
    cont_by_origin: dict[str, list[tuple[int, int, dict]]] = {}
    orphan_origin_order: list[str] = []

    for idx, rec in enumerate(records):
        rid = rec.get("rid")
        if rid is not None:
            id_counts[rid] = id_counts.get(rid, 0) + 1
            id_indices.setdefault(rid, []).append(idx)
            if rid not in record_by_id:
                record_by_id[rid] = rec
                origin_index_by_id[rid] = idx

    for idx, rec in enumerate(records):
        wt = rec["wtype"]
        if wt == "continuation":
            valid_oid = None
            oid = rec.get("origin_id")
            if oid is None:
                push("Error", "MISSING_SEGMENT_ORIGIN_ID", idx, "missing")
            elif not oid.strip():
                push("Error", "MISSING_SEGMENT_ORIGIN_ID", idx, "empty")
            elif not is_angle_wrapped(oid):
                push("Error", "INVALID_SEGMENT_ORIGIN_ID", idx, "not angle wrapped")
            else:
                origin = record_by_id.get(oid)
                if origin is None:
                    push("Warning", "UNRESOLVED_SEGMENT_ORIGIN_ID", idx, "not found")
                    valid_oid = oid
                elif origin["wtype"] == "continuation" or origin.get("seg_num") != 1:
                    push("Error", "INVALID_SEGMENT_ORIGIN_ID", idx, "target not origin")
                else:
                    valid_oid = oid
            valid_seg_num = None
            sn = rec.get("seg_num")
            if sn is None:
                push("Error", "INVALID_SEGMENT_NUMBER", idx, "missing")
            elif sn < 2:
                push("Error", "INVALID_SEGMENT_NUMBER", idx, "must be >= 2")
            else:
                valid_seg_num = sn
            if rec.get("total_len_present"):
                if rec.get("total_len_dup") or rec.get("total_len") is None:
                    push("Error", "INVALID_SEGMENT_TOTAL_LENGTH", idx, "invalid or duplicate")
            if valid_oid is not None and valid_seg_num is not None:
                cont_by_origin.setdefault(valid_oid, []).append((idx, valid_seg_num, rec))
                if valid_oid not in record_by_id:
                    if valid_oid not in orphan_origin_order:
                        orphan_origin_order.append(valid_oid)
        else:
            if rec.get("origin_id") is not None:
                push("Error", "INVALID_SEGMENT_ORIGIN_ID", idx, "only on continuation")
            if rec.get("seg_num") is not None and rec.get("seg_num") != 1:
                push("Error", "INVALID_SEGMENT_NUMBER", idx, "non-continuation must be 1")
            if rec.get("seg_num") == 1 and rec.get("truncated"):
                push("Error", "INVALID_SEGMENT_TRUNCATION", idx, "origin truncated")
            if rec.get("total_len_present"):
                push("Error", "INVALID_SEGMENT_TOTAL_LENGTH", idx, "only on final continuation")

    for idx, rec in enumerate(records):
        if rec["wtype"] == "continuation" or rec.get("seg_num") != 1:
            continue
        oid = rec.get("rid")
        if not is_angle_wrapped(oid):
            continue
        if id_counts.get(oid) != 1 or origin_index_by_id.get(oid) != idx:
            continue
        segs = cont_by_origin.get(oid, [])
        if not segs:
            push("Error", "INCOMPLETE_SEGMENTED_RECORD", idx, "no continuation segments")
            continue
        chain_ok = not rec.get("truncated")
        total = rec.get("payload_len", 0)
        size_overflow = False
        origin_uri = rec.get("uri")
        for j, (c_idx, seg_num, cont) in enumerate(segs):
            if c_idx < idx:
                push("Error", "OUT_OF_ORDER_SEGMENT", c_idx, "before origin")
                chain_ok = False
            if seg_num != j + 2:
                push("Error", "OUT_OF_ORDER_SEGMENT", c_idx, "expected seg num")
                chain_ok = False
            cu = cont.get("uri")
            if origin_uri is not None and cu is not None and not uris_equivalent(origin_uri, cu):
                push("Error", "SEGMENT_TARGET_URI_MISMATCH", c_idx, "uri mismatch")
                chain_ok = False
            elif origin_uri is not None and cu is None and origin_uri:
                push("Error", "SEGMENT_TARGET_URI_MISMATCH", c_idx, "missing uri")
                chain_ok = False
            elif origin_uri is None and cu is not None and cu:
                push("Error", "SEGMENT_TARGET_URI_MISMATCH", c_idx, "extra uri")
                chain_ok = False
            if j < len(segs) - 1:
                if cont.get("total_len_present"):
                    push("Error", "INVALID_SEGMENT_TOTAL_LENGTH", c_idx, "non-final total length")
                    chain_ok = False
                if cont.get("truncated"):
                    push("Error", "INVALID_SEGMENT_TRUNCATION", c_idx, "non-final truncated")
                    chain_ok = False
            total += cont.get("payload_len", 0)
            if total > 2147483647:
                size_overflow = True
        last_idx, _, last = segs[-1]
        if not last.get("total_len_present"):
            push("Error", "INCOMPLETE_SEGMENTED_RECORD", idx, "missing final total length")
            chain_ok = False
        elif last.get("total_len_dup"):
            chain_ok = False
        elif last.get("total_len") is None:
            chain_ok = False
        elif last["total_len"] != total:
            push("Error", "SEGMENT_TOTAL_LENGTH_MISMATCH", last_idx, "total mismatch")
            chain_ok = False
        _ = (chain_ok, size_overflow)

    for oid in orphan_origin_order:
        segs = cont_by_origin.get(oid, [])
        if not segs:
            continue
        first_idx, _, first = segs[0]
        last_idx, _, last = segs[-1]
        if not last.get("total_len_present"):
            push("Error", "INCOMPLETE_SEGMENTED_RECORD", first_idx, "orphan missing origin and total length")
        else:
            push("Error", "INCOMPLETE_SEGMENTED_RECORD", first_idx, "orphan missing origin")
        seen = set()
        prev = 0
        observed = 0
        first_uri = first.get("uri")
        for j, (c_idx, seg_num, cont) in enumerate(segs):
            if seg_num in seen:
                push("Error", "OUT_OF_ORDER_SEGMENT", c_idx, "duplicate seg num")
            else:
                seen.add(seg_num)
                if j > 0 and seg_num != prev + 1:
                    push("Error", "OUT_OF_ORDER_SEGMENT", c_idx, "gap")
            prev = seg_num
            if j > 0:
                cu = cont.get("uri")
                if first_uri is not None and cu is not None and not uris_equivalent(first_uri, cu):
                    push("Error", "SEGMENT_TARGET_URI_MISMATCH", c_idx, "uri mismatch")
                elif first_uri is not None and cu is None and first_uri.strip():
                    push("Error", "SEGMENT_TARGET_URI_MISMATCH", c_idx, "missing uri")
                elif first_uri is None and cu is not None and cu.strip():
                    push("Error", "SEGMENT_TARGET_URI_MISMATCH", c_idx, "extra uri")
            if j < len(segs) - 1:
                if cont.get("total_len_present"):
                    push("Error", "INVALID_SEGMENT_TOTAL_LENGTH", c_idx, "non-final total length")
                if cont.get("truncated"):
                    push("Error", "INVALID_SEGMENT_TRUNCATION", c_idx, "non-final truncated")
            observed += cont.get("payload_len", 0)
        if last.get("total_len_present") and not last.get("total_len_dup") and last.get("total_len") is not None:
            if last["total_len"] < observed:
                push("Error", "SEGMENT_TOTAL_LENGTH_MISMATCH", last_idx, "orphan total < observed")
    return diags


def make_seg_rec(
    idx, wtype, rid, seg_num=None, origin_id=None, total_len=None,
    total_len_present=False, total_len_dup=False, truncated=False,
    uri="https://example.org/x", payload_len=5,
):
    return {
        "idx": idx, "wtype": wtype, "rid": rid, "seg_num": seg_num,
        "origin_id": origin_id, "total_len": total_len,
        "total_len_present": total_len_present, "total_len_dup": total_len_dup,
        "truncated": truncated, "uri": uri, "payload_len": payload_len,
    }


def check_segment_chain_validation(c: Checker) -> None:
    seg_codes = {
        "MISSING_SEGMENT_ORIGIN_ID", "INVALID_SEGMENT_ORIGIN_ID",
        "UNRESOLVED_SEGMENT_ORIGIN_ID", "INVALID_SEGMENT_NUMBER",
        "INVALID_SEGMENT_TOTAL_LENGTH", "INVALID_SEGMENT_TRUNCATION",
        "INCOMPLETE_SEGMENTED_RECORD", "OUT_OF_ORDER_SEGMENT",
        "SEGMENT_TARGET_URI_MISMATCH", "SEGMENT_TOTAL_LENGTH_MISMATCH",
    }

    # k = 0..2 exhaustive over chain shape attributes.
    for k in range(3):
        seg_num_seqs = list(itertools.product([2, 3, 4], repeat=k))
        for seg_nums in seg_num_seqs:
            for total_mode in ["none", "sum", "sum+1", "sum-1", "invalid"]:
                for trunc_origin in (False, True):
                    for trunc_flags in itertools.product((False, True), repeat=k):
                        for uri_mismatch in (False, True):
                            for origin_id_mode in ["valid", "missing", "invalid"]:
                                for dup_origin in (False, True):
                                    c.case()
                                    payload_lens = [5] + [3] * k
                                    total_sum = sum(payload_lens)
                                    origin_uri = "https://example.org/x"
                                    records = []
                                    origin_rid = "<orig>"
                                    records.append(make_seg_rec(
                                        0, "response", origin_rid, seg_num=1,
                                        truncated=trunc_origin, uri=origin_uri,
                                        payload_len=payload_lens[0],
                                    ))
                                    for j in range(k):
                                        sn = seg_nums[j]
                                        cont_uri = (
                                            "https://example.org/y" if uri_mismatch and j == k - 1
                                            else origin_uri
                                        )
                                        oid = {
                                            "valid": origin_rid,
                                            "missing": None,
                                            "invalid": "orig",
                                        }[origin_id_mode]
                                        is_last = j == k - 1
                                        tl_present = is_last and total_mode != "none"
                                        tl = None
                                        tl_dup = False
                                        if total_mode == "sum":
                                            tl = total_sum
                                        elif total_mode == "sum+1":
                                            tl = total_sum + 1
                                        elif total_mode == "sum-1":
                                            tl = total_sum - 1
                                        elif total_mode == "invalid":
                                            tl = None
                                        records.append(make_seg_rec(
                                            1 + j, "continuation",
                                            f"<orig-seg-{sn}>", seg_num=sn,
                                            origin_id=oid, total_len=tl,
                                            total_len_present=tl_present,
                                            total_len_dup=tl_dup,
                                            truncated=trunc_flags[j],
                                            uri=cont_uri,
                                            payload_len=payload_lens[1 + j],
                                        ))
                                    if dup_origin:
                                        records.append(make_seg_rec(
                                            len(records), "response", origin_rid,
                                            seg_num=1, uri=origin_uri, payload_len=5,
                                        ))
                                    diags = model_validate_segments(records)
                                    seg_diags = [d for d in diags if d["code"] in seg_codes]
                                    accepted = len(seg_diags) == 0
                                    if dup_origin:
                                        # Duplicate-ID origin is skipped by the cross-record loop.
                                        if k == 0 and origin_id_mode == "valid" and not trunc_origin:
                                            c.eq(len(seg_diags), 0, "duplicate-ID origin skipped by chain loop")
                                        continue
                                    if accepted:
                                        # Accepted chain must satisfy every structural invariant.
                                        c.eq(k >= 1, True, "accepted segmented origin has continuations")
                                        c.eq(trunc_origin, False, "accepted origin not truncated")
                                        c.eq(uri_mismatch, False, "accepted target URIs equivalent")
                                        c.eq(origin_id_mode, "valid", "accepted origin id valid")
                                        c.eq(list(seg_nums), list(range(2, k + 2)), "accepted contiguous 2..N")
                                        c.eq(any(trunc_flags[:-1]), False, "accepted no truncation on non-final continuations")
                                        c.eq(total_mode, "sum", "accepted final total length == sum")
                                    else:
                                        # Every structural violation must be reported.
                                        violation = (
                                            k == 0 or trunc_origin or uri_mismatch
                                            or origin_id_mode != "valid"
                                            or list(seg_nums) != list(range(2, k + 2))
                                            or any(trunc_flags[:-1])
                                            or total_mode != "sum"
                                        )
                                        if violation:
                                            c.check(len(seg_diags) > 0, "violation must emit a segmentation diagnostic")
    c.counterexample(
        "V5-CE1",
        "a segmented origin record (WARC-Segment-Number: 1) with no continuation segments is "
        "skipped by the cross-record chain loop when its WARC-Record-ID is duplicated, so only "
        "DUPLICATE_RECORD_ID is emitted and INCOMPLETE_SEGMENTED_RECORD is missing",
        {"records": [
            {"WARC-Type": "response", "WARC-Record-ID": "<urn:uuid:dup-seg>", "WARC-Segment-Number": "1"},
            {"WARC-Type": "response", "WARC-Record-ID": "<urn:uuid:dup-seg>", "WARC-Segment-Number": "1"},
        ], "observed_codes": ["DUPLICATE_RECORD_ID"], "missing_code": "INCOMPLETE_SEGMENTED_RECORD"},
    )

    # Diagnostic emission order is pass-1 record order then cross-record origin order.
    records = [
        make_seg_rec(0, "continuation", "<orig-seg-2>", seg_num=2, origin_id="<orig>",
                     total_len_present=True, total_len=5, payload_len=0),
        make_seg_rec(1, "response", "<orig>", seg_num=1, truncated=True, payload_len=5),
    ]
    diags = model_validate_segments(records)
    c.case()
    c.check(len(diags) >= 2, "expected pass-1 and cross-record diagnostics")
    c.eq(diags[0]["record_index"], 1, "pass-1 diagnostic at origin idx 1")
    c.check(any(d["record_index"] == 0 for d in diags[1:]), "cross-record diagnostic at continuation idx 0")
    c.counterexample(
        "V5-CE2",
        "validate_archive diagnostics are emitted in pass-1 record order followed by cross-record "
        "origin order, so record_index is not monotonic (origin idx 1 diagnostic precedes continuation idx 0)",
        {"diagnostics": [(d["code"], d["record_index"]) for d in diags]},
    )


# ---------------------------------------------------------------------------
# V7: lenient parse
# ---------------------------------------------------------------------------

def classify_lenient_error(err: str) -> tuple[str, str]:
    if err in ("UnexpectedEof", "InvalidTrailingSeparator", "GzipUnexpectedEof"):
        return ("TRUNCATED_ARCHIVE", "truncated or corrupt WARC stream")
    return ("PARSE_ERROR", "WARC parse error")


def lenient_result(records: list, err: str | None, offset: int) -> dict:
    diags = []
    complete = err is None
    if err is not None:
        code, prefix = classify_lenient_error(err)
        diags.append({
            "severity": "Error", "code": code, "record_index": len(records),
            "offset": offset, "message": prefix,
        })
    return {"records": list(records), "diagnostics": diags, "complete": complete}


def check_lenient_parse(c: Checker) -> None:
    errors = [None, "UnexpectedEof", "InvalidTrailingSeparator", "GzipUnexpectedEof",
              "GzipChecksumMismatch", "InvalidContentLength"]
    for n in range(5):
        for err in errors:
            for offset in range(4):
                c.case()
                records = [{"i": i} for i in range(n)]
                res = lenient_result(records, err, offset)
                strict_ok = err is None
                c.eq(res["complete"], strict_ok, "complete iff strict parse would succeed")
                c.eq(len(res["diagnostics"]), 0 if strict_ok else 1, "diagnostics count")
                if not strict_ok:
                    d = res["diagnostics"][0]
                    c.eq(d["severity"], "Error", "lenient diagnostic severity")
                    c.check(d["code"] in ("TRUNCATED_ARCHIVE", "PARSE_ERROR"), "lenient diagnostic code")
                    c.eq(d["record_index"], n, "diagnostic points past prefix")
                    c.eq(d["offset"], offset, "diagnostic offset")
                c.eq(len(res["records"]), n, "prefix record count")


# ---------------------------------------------------------------------------
# V8: CLI compat append_truncated_warning
# ---------------------------------------------------------------------------

def append_truncated_warning(report: dict, parse_warning: str | None, bytes_read: int) -> dict:
    if parse_warning is None:
        return report
    diags = list(report["diagnostics"]) + [{
        "severity": "Warning", "code": "TRUNCATED_ARCHIVE", "record_index": -1,
        "offset": bytes_read, "message": "archive ended early",
    }]
    return {
        "record_count": report["record_count"],
        "error_count": report["error_count"],
        "warning_count": report["warning_count"] + 1,
        "diagnostics": diags,
    }


def check_append_truncated_warning(c: Checker) -> None:
    for rc in range(4):
        for ec in range(4):
            for wc in range(4):
                for dn in range(4):
                    for pw in (None, "unexpected eof"):
                        for br in range(4):
                            c.case()
                            diags = [
                                {"severity": "Error" if i % 2 == 0 else "Warning", "code": f"D{i}"}
                                for i in range(dn)
                            ]
                            report = {
                                "record_count": rc, "error_count": ec,
                                "warning_count": wc, "diagnostics": diags,
                            }
                            out = append_truncated_warning(report, pw, br)
                            if pw is None:
                                c.eq(out, report, "None leaves report unchanged")
                            else:
                                c.eq(out["record_count"], rc, "record_count unchanged")
                                c.eq(out["error_count"], ec, "error_count unchanged")
                                c.eq(out["warning_count"], wc + 1, "warning_count + 1")
                                c.eq(len(out["diagnostics"]), dn + 1, "diagnostics + 1")
                                c.eq(out["diagnostics"][:dn], diags, "original diagnostics preserved")
                                last = out["diagnostics"][-1]
                                c.eq(last["severity"], "Warning", "appended severity")
                                c.eq(last["code"], "TRUNCATED_ARCHIVE", "appended code")
                                c.eq(last["record_index"], -1, "sentinel record_index -1")
                                c.eq(last["offset"], br, "offset bytes_read")
    c.counterexample(
        "V8-CE1",
        "CLI compat append_truncated_warning appends a diagnostic with record_index = -1, "
        "violating the library invariant that diagnostic record_index is in [0, record_count)",
        {"record_index": -1, "code": "TRUNCATED_ARCHIVE"},
    )


# ---------------------------------------------------------------------------
# V9: diagnostic code inventory vs docs
# ---------------------------------------------------------------------------

def check_diagnostic_inventory(c: Checker) -> None:
    import re
    found = set()
    for rel in ("validate/validate.mbt", "validate/mode.mbt", "validate/revisit.mbt"):
        text = (ROOT / rel).read_text(encoding="utf-8")
        for m in re.findall(r'"([A-Z][A-Z0-9_]+)"', text):
            if m in ("HEAD", "CONNECT", "INVALID_"):
                continue
            found.add(m)
    validate_text = (ROOT / "validate/validate.mbt").read_text(encoding="utf-8")
    if 'rdv(c, "Block"' in validate_text:
        found.add("BLOCK_DIGEST_MISMATCH")
        found.add("INVALID_BLOCK_DIGEST")
    c.case()
    c.eq(found, DIAGNOSTIC_CODES, "diagnostic code inventory matches model")
    c.eq(len(found), 40, "40 unique diagnostic codes")
    evidence = (ROOT / "docs/EVIDENCE.md").read_text(encoding="utf-8")
    arch = (ROOT / "docs/ARCHITECTURE.md").read_text(encoding="utf-8")
    c.check("40 unique codes" in evidence, "docs/EVIDENCE.md claims 40 unique codes")
    c.check("validate (40 Diagnostic Codes" in arch, "docs/ARCHITECTURE.md claims 40 diagnostic codes")
    c.check(
        "38 unique codes" not in evidence and "38 Diagnostic Codes" not in arch,
        "no stale 38-code claim remains in docs",
    )


def main() -> int:
    ok = True
    ok &= run_model("validate-report", check_report_aggregation)
    ok &= run_model("validate-duplicate-id", check_duplicate_id_summary)
    ok &= run_model("validate-revisit-resolution", check_revisit_resolution)
    ok &= run_model("validate-revisit-by-uri", check_revisit_digest_by_uri)
    ok &= run_model("validate-strict-compat", check_strict_compat)
    ok &= run_model("validate-segment-chain", check_segment_chain_validation)
    ok &= run_model("validate-lenient-parse", check_lenient_parse)
    ok &= run_model("validate-append-truncated-warning", check_append_truncated_warning)
    ok &= run_model("validate-diagnostic-inventory", check_diagnostic_inventory)
    return 0 if ok else 1


if __name__ == "__main__":
    raise SystemExit(main())
