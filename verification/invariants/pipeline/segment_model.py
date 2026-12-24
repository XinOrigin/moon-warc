"""Executable model of pipeline/segment.mbt (segment_record + reassemble_segments).

Covers:
  S1  segment_record structural invariants (slicing, numbering, headers, truncation)
  S2  reassemble_segments structural acceptance and error completeness
  S3  segment -> reassemble roundtrip for raw and well-formed HTTP payloads
  S4  producer-quirk digest drift (raw chunked / stale Content-Length raw body)
  S5  validate vs reassemble drift for explicit-bodiless HTTP responses
  S6  validate vs reassemble drift for standalone empty chunked bodies
  S7  validate vs reassemble drift for bodiless status codes (204/304/1xx)
"""

from __future__ import annotations

import itertools
from pathlib import Path

from checklib import Checker, run_model

ROOT = Path(__file__).resolve().parents[3]


# ---------------------------------------------------------------------------
# S1: segment_record structural model
# ---------------------------------------------------------------------------

def derive_continuation_id(origin_id: str, seg_num: int) -> str:
    clean = origin_id.strip()
    if len(clean) >= 3 and clean.startswith("<") and clean.endswith(">"):
        return clean[:-1] + "-seg-" + str(seg_num) + ">"
    return "<urn:segment:" + str(seg_num) + ">"


def model_segment_record(
    total: int,
    max_segment_bytes: int,
    wtype: str = "response",
    rid: str | None = "<urn:uuid:origin>",
    has_segment_header: bool = False,
    trunc_reason: str | None = None,
    logical_pd: str | None = None,
):
    if max_segment_bytes <= 0:
        return ("Err", "InvalidSegmentSize", "max_segment_bytes must be > 0")
    if wtype == "continuation":
        return ("Err", "OutOfOrderSegment", "cannot segment a continuation record")
    if has_segment_header:
        return ("Err", "OutOfOrderSegment", "cannot re-segment an already segmented record")
    if total <= max_segment_bytes:
        return ("Ok", [{
            "wtype": wtype, "rid": rid, "seg_num": None, "origin_id": None,
            "total_len": None, "total_len_present": False, "truncated": bool(trunc_reason),
            "payload_len": total, "content_length": total, "payload_digest": logical_pd,
            "block_digest_ok": True, "pd_ok": True, "dup_singleton": False,
            "uri": "https://example.org/x",
        }])
    if rid is None or not (len(rid.strip()) >= 3 and rid.strip().startswith("<") and rid.strip().endswith(">")):
        return ("Err", "MissingOriginRecord", "cannot segment record without valid <...> WARC-Record-ID")
    origin_id = rid.strip()
    out = []
    first_len = max_segment_bytes
    out.append({
        "wtype": wtype, "rid": origin_id, "seg_num": 1, "origin_id": None,
        "total_len": None, "total_len_present": False, "truncated": False,
        "payload_len": first_len, "content_length": first_len,
        "payload_digest": logical_pd, "block_digest_ok": True, "pd_ok": True,
        "dup_singleton": False, "uri": "https://example.org/x",
    })
    pos = max_segment_bytes
    seg_num = 2
    while pos < total:
        end = min(pos + max_segment_bytes, total)
        is_last = end == total
        out.append({
            "wtype": "continuation",
            "rid": derive_continuation_id(origin_id, seg_num),
            "seg_num": seg_num,
            "origin_id": origin_id,
            "total_len": total if is_last else None,
            "total_len_present": is_last,
            "truncated": bool(trunc_reason) if is_last else False,
            "payload_len": end - pos,
            "content_length": end - pos,
            "payload_digest": None,
            "block_digest_ok": True, "pd_ok": True, "dup_singleton": False,
            "uri": "https://example.org/x",
        })
        pos = end
        seg_num += 1
    return ("Ok", out)


def check_segment_record(c: Checker) -> None:
    for total in range(0, 13):
        for m in range(1, 7):
            for wtype in ("response", "continuation"):
                for rid in ("<urn:uuid:origin>", "urn:uuid:bare", None):
                    for has_seg in (False, True):
                        for trunc in (None, "length"):
                            for pd in (None, "sha256:abc"):
                                c.case()
                                res = model_segment_record(
                                    total, m, wtype=wtype, rid=rid,
                                    has_segment_header=has_seg, trunc_reason=trunc,
                                    logical_pd=pd,
                                )
                                if m <= 0:
                                    c.eq(res[0], "Err", "non-positive max rejected")
                                    continue
                                if wtype == "continuation":
                                    c.eq(res[0], "Err", "continuation rejected")
                                    continue
                                if has_seg:
                                    c.eq(res[0], "Err", "already segmented rejected")
                                    continue
                                if total <= m:
                                    c.eq(res[0], "Ok", "small record accepted")
                                    c.eq(len(res[1]), 1, "small record identity")
                                    c.eq(res[1][0]["seg_num"], None, "small record unsegmented")
                                    continue
                                if rid is None or not (rid.startswith("<") and rid.endswith(">")):
                                    c.eq(res[0], "Err", "invalid origin id rejected")
                                    c.eq(res[1], "MissingOriginRecord", "missing origin error")
                                    continue
                                c.eq(res[0], "Ok", "oversized record segmented")
                                segs = res[1]
                                n = (total + m - 1) // m
                                c.eq(len(segs), n, "segment count ceil(total/m)")
                                c.check(n >= 2, "oversized yields >= 2 segments")
                                c.eq([s["seg_num"] for s in segs], list(range(1, n + 1)), "segment numbers 1..N")
                                c.eq(sum(s["payload_len"] for s in segs), total, "payload lengths sum to total")
                                for s in segs:
                                    c.check(s["payload_len"] <= m, "segment payload <= max")
                                    c.eq(s["content_length"], s["payload_len"], "content length matches slice")
                                    c.check(s["block_digest_ok"], "block digest recomputed")
                                origin = segs[0]
                                c.eq(origin["wtype"], wtype, "origin preserves type")
                                c.eq(origin["rid"], rid.strip(), "origin preserves id")
                                c.eq(origin["seg_num"], 1, "origin seg num 1")
                                c.eq(origin["origin_id"], None, "origin has no origin id")
                                c.eq(origin["total_len_present"], False, "origin has no total length")
                                c.eq(origin["truncated"], False, "origin not truncated")
                                c.eq(origin["payload_digest"], pd, "origin preserves logical payload digest")
                                for i, s in enumerate(segs[1:]):
                                    is_last = i == len(segs) - 2
                                    c.eq(s["wtype"], "continuation", "continuation type")
                                    c.eq(s["origin_id"], origin["rid"], "continuation origin id")
                                    c.eq(s["total_len_present"], is_last, "total length only on final")
                                    if is_last:
                                        c.eq(s["total_len"], total, "final total length == total")
                                    c.eq(s["truncated"], bool(trunc) if is_last else False, "truncation only on final")
                                    c.eq(s["payload_digest"], None, "continuation has no payload digest")
                                ids = [s["rid"] for s in segs]
                                c.eq(len(set(ids)), len(ids), "segment record IDs unique")
                                c.eq(segs[1]["rid"], derive_continuation_id(origin["rid"], 2), "derived continuation id")


# ---------------------------------------------------------------------------
# S2: reassemble_segments structural model
# ---------------------------------------------------------------------------

def is_angle_wrapped(s: str | None) -> bool:
    if s is None:
        return False
    t = s.strip()
    if len(t) < 3 or not t.startswith("<") or not t.endswith(">"):
        return False
    return all(ord(ch) > 32 and ch not in "<>" for ch in t[1:-1])


def uris_equivalent(a: str, b: str) -> bool:
    return a == b


def make_rec(
    wtype, rid, seg_num=None, origin_id=None, total_len=None,
    total_len_present=False, truncated=False, uri="https://example.org/x",
    payload_len=5, content_length=None, block_digest_ok=True,
    payload_digest=None, pd_ok=True, dup_singleton=False,
):
    return {
        "wtype": wtype, "rid": rid, "seg_num": seg_num, "origin_id": origin_id,
        "total_len": total_len, "total_len_present": total_len_present,
        "truncated": truncated, "uri": uri, "payload_len": payload_len,
        "content_length": payload_len if content_length is None else content_length,
        "block_digest_ok": block_digest_ok, "payload_digest": payload_digest,
        "pd_ok": pd_ok, "dup_singleton": dup_singleton,
    }


def model_reassemble(records: list[dict]):
    origin_ids: set[str] = set()
    seen_record_ids: set[str] = set()
    record_by_id: dict[str, dict] = {}
    cont_by_origin: dict[str, list[tuple[int, dict]]] = {}
    before_origin: list[str] = []

    for rec in records:
        if rec["dup_singleton"]:
            return ("Err", "OutOfOrderSegment", "duplicate non-repeatable WARC header")
        rid = rec["rid"]
        if rid is not None and rid.strip() and rid not in record_by_id:
            record_by_id[rid] = rec
        if rec["wtype"] == "continuation":
            oid = rec["origin_id"]
            if oid is None:
                return ("Err", "MissingOriginRecord", "continuation record missing WARC-Segment-Origin-ID")
            if not oid.strip():
                return ("Err", "MissingOriginRecord", "continuation record has empty WARC-Segment-Origin-ID")
            sn = rec["seg_num"]
            if sn is None:
                return ("Err", "MissingSegmentNumber", "continuation record missing/invalid WARC-Segment-Number")
            if sn < 2:
                return ("Err", "OutOfOrderSegment", "continuation segment number must be >= 2")
            if not is_angle_wrapped(rid):
                return ("Err", "MissingOriginRecord", "continuation record missing valid <...> WARC-Record-ID")
            cont_id = rid.strip()
            if cont_id in seen_record_ids:
                return ("Err", "OutOfOrderSegment", "duplicate WARC-Record-ID across segments")
            seen_record_ids.add(cont_id)
            if oid not in origin_ids:
                before_origin.append(oid)
            cont_by_origin.setdefault(oid, []).append((sn, rec))
        else:
            if rec["origin_id"] is not None:
                return ("Err", "OutOfOrderSegment", "WARC-Segment-Origin-ID only permitted on continuation")
            if rec["total_len_present"]:
                return ("Err", "TotalLengthMismatch", "WARC-Segment-Total-Length only permitted on final continuation")
            sn = rec["seg_num"]
            if sn is None:
                if rid is not None and rid != "":
                    if rid in seen_record_ids:
                        return ("Err", "OutOfOrderSegment", "duplicate WARC-Record-ID across segments")
                    seen_record_ids.add(rid)
            elif sn == 1:
                if not is_angle_wrapped(rid):
                    return ("Err", "MissingOriginRecord", "segmented origin missing valid <...> WARC-Record-ID")
                oid = rid.strip()
                if oid in origin_ids or oid in seen_record_ids:
                    return ("Err", "OutOfOrderSegment", "duplicate segmented origin WARC-Record-ID")
                origin_ids.add(oid)
                seen_record_ids.add(oid)
            else:
                return ("Err", "OutOfOrderSegment", "non-continuation record must have WARC-Segment-Number: 1")

    for oid in cont_by_origin:
        if oid not in origin_ids:
            return ("Err", "MissingOriginRecord", "orphan continuation record refers to missing origin")
    if before_origin:
        return ("Err", "OutOfOrderSegment", "continuation record appeared before origin")

    out = []
    for rec in records:
        if rec["wtype"] == "continuation":
            continue
        sn = rec["seg_num"]
        if sn is None:
            out.append(rec)
            continue
        if sn != 1:
            return ("Err", "OutOfOrderSegment", "non-continuation record must have WARC-Segment-Number: 1")
        if rec["truncated"]:
            return ("Err", "OutOfOrderSegment", "WARC-Truncated is only permitted on final continuation")
        if rec["content_length"] != rec["payload_len"]:
            return ("Err", "TotalLengthMismatch", "segment Content-Length != payload length")
        oid = rec["rid"] or ""
        segs = cont_by_origin.get(oid)
        if not segs:
            return ("Err", "OutOfOrderSegment", "segmented origin has no continuation segments")
        if not rec["block_digest_ok"]:
            return ("Err", "PayloadDigestMismatch", "segment WARC-Block-Digest mismatch")
        total = rec["payload_len"]
        origin_uri = rec["uri"]
        for i, (seg_num, cont) in enumerate(segs):
            expected = i + 2
            if seg_num != expected:
                return ("Err", "OutOfOrderSegment", "expected segment number")
            if cont["content_length"] != cont["payload_len"]:
                return ("Err", "TotalLengthMismatch", "continuation Content-Length != payload length")
            cu = cont["uri"]
            if origin_uri is not None and cu is not None and not uris_equivalent(origin_uri, cu):
                return ("Err", "OutOfOrderSegment", "continuation WARC-Target-URI mismatch")
            if origin_uri is not None and cu is None and origin_uri != "":
                return ("Err", "OutOfOrderSegment", "continuation missing WARC-Target-URI")
            if origin_uri is None and cu is not None and cu != "":
                return ("Err", "OutOfOrderSegment", "continuation carries WARC-Target-URI absent from origin")
            if not cont["block_digest_ok"]:
                return ("Err", "PayloadDigestMismatch", "continuation WARC-Block-Digest mismatch")
            total += cont["payload_len"]
            if total > 2147483647:
                return ("Err", "InvalidSegmentSize", "reassembled payload exceeds 2 GiB")
        for j in range(len(segs) - 1):
            cont = segs[j][1]
            if cont["total_len_present"]:
                return ("Err", "TotalLengthMismatch", "WARC-Segment-Total-Length only permitted on final continuation")
            if cont["truncated"]:
                return ("Err", "OutOfOrderSegment", "WARC-Truncated only permitted on final continuation")
        last = segs[-1][1]
        if not last["total_len_present"]:
            return ("Err", "TotalLengthMismatch", "missing final continuation with mandatory total length")
        if last["total_len"] is None:
            return ("Err", "TotalLengthMismatch", "invalid WARC-Segment-Total-Length")
        if last["total_len"] != total:
            return ("Err", "TotalLengthMismatch", "WARC-Segment-Total-Length != reassembled total")
        if rec["payload_digest"] is not None and not rec["pd_ok"]:
            return ("Err", "PayloadDigestMismatch", "reassembled payload digest mismatch")
        for _, cont in segs:
            if cont["payload_digest"] is not None and not cont["pd_ok"]:
                return ("Err", "PayloadDigestMismatch", "continuation payload digest mismatch")
        out.append({
            "wtype": rec["wtype"], "rid": rec["rid"], "seg_num": None,
            "origin_id": None, "total_len": None, "total_len_present": False,
            "truncated": last["truncated"], "payload_len": total,
            "content_length": total, "block_digest_ok": True,
            "payload_digest": rec["payload_digest"], "pd_ok": rec["pd_ok"],
            "uri": rec["uri"],
        })
    return ("Ok", out)


def check_reassemble_structural(c: Checker) -> None:
    for k in range(3):
        for seg_nums in itertools.product([2, 3, 4], repeat=k):
            for total_mode in ["none", "sum", "sum+1", "sum-1", "invalid"]:
                for trunc_origin in (False, True):
                    for trunc_flags in itertools.product((False, True), repeat=k):
                        for uri_mismatch in (False, True):
                            for order_mode in ("origin_first", "cont_first"):
                                for orphan in (False, True):
                                    for dup_origin in (False, True):
                                        c.case()
                                        payload_lens = [5] + [3] * k
                                        total_sum = sum(payload_lens)
                                        origin_uri = "https://example.org/x"
                                        origin = make_rec(
                                            "response", "<orig>", seg_num=1,
                                            truncated=trunc_origin, uri=origin_uri,
                                            payload_len=payload_lens[0],
                                        )
                                        conts = []
                                        for j in range(k):
                                            sn = seg_nums[j]
                                            cont_uri = (
                                                "https://example.org/y" if uri_mismatch and j == k - 1
                                                else origin_uri
                                            )
                                            is_last = j == k - 1
                                            tl_present = is_last and total_mode != "none"
                                            tl = None
                                            if total_mode == "sum":
                                                tl = total_sum
                                            elif total_mode == "sum+1":
                                                tl = total_sum + 1
                                            elif total_mode == "sum-1":
                                                tl = total_sum - 1
                                            conts.append(make_rec(
                                                "continuation", f"<orig-seg-{sn}>",
                                                seg_num=sn, origin_id="<orig>",
                                                total_len=tl, total_len_present=tl_present,
                                                truncated=trunc_flags[j], uri=cont_uri,
                                                payload_len=payload_lens[1 + j],
                                            ))
                                        records = []
                                        if not orphan:
                                            records.append(origin)
                                        if order_mode == "origin_first":
                                            records.extend(conts)
                                        else:
                                            records.extend(conts)
                                            if not orphan:
                                                records.append(origin)
                                        if dup_origin and not orphan:
                                            records.append(make_rec(
                                                "response", "<orig>", seg_num=1,
                                                uri=origin_uri, payload_len=5,
                                            ))
                                        res = model_reassemble(records)
                                        if k == 0 and orphan:
                                            c.eq(res[0], "Ok", "empty record list accepted")
                                            c.eq(len(res[1]), 0, "empty record list yields empty output")
                                            continue
                                        structural_violation = (
                                            (orphan and k > 0) or dup_origin or k == 0 or trunc_origin
                                            or uri_mismatch or (order_mode == "cont_first" and k > 0)
                                            or list(seg_nums) != list(range(2, k + 2))
                                            or any(trunc_flags[:-1])
                                            or total_mode != "sum"
                                        )
                                        if res[0] == "Ok":
                                            c.eq(structural_violation, False, "Ok implies no structural violation")
                                            out = res[1]
                                            c.eq(len(out), 1, "one reassembled record")
                                            c.eq(out[0]["payload_len"], total_sum, "reassembled payload length == sum")
                                            c.eq(out[0]["content_length"], total_sum, "rebuilt Content-Length == sum")
                                            c.eq(out[0]["seg_num"], None, "segment number stripped")
                                            c.eq(out[0]["origin_id"], None, "origin id stripped")
                                            c.eq(out[0]["total_len_present"], False, "total length stripped")
                                            c.eq(out[0]["truncated"], bool(trunc_flags[-1]) if k else False, "truncation from final continuation")
                                        else:
                                            if structural_violation:
                                                c.check(res[0] == "Err", "structural violation must error")
                                        if orphan and k > 0 and len(set(seg_nums)) == k:
                                            c.eq(res[1], "MissingOriginRecord", "orphan error")
                                        if dup_origin and not orphan:
                                            c.eq(res[1], "OutOfOrderSegment", "duplicate origin error")
                                        if order_mode == "cont_first" and not orphan and not dup_origin and k > 0:
                                            c.eq(res[1], "OutOfOrderSegment", "continuation before origin error")

    # Targeted content-length / block-digest / payload-digest checks.
    base_origin = make_rec("response", "<orig>", seg_num=1, payload_len=5)
    base_cont = make_rec(
        "continuation", "<orig-seg-2>", seg_num=2, origin_id="<orig>",
        total_len=8, total_len_present=True, payload_len=3,
    )
    c.case()
    c.eq(model_reassemble([base_origin, base_cont])[0], "Ok", "base chain accepted")
    for field, value, expected in [
        ("content_length", 4, "TotalLengthMismatch"),
        ("block_digest_ok", False, "PayloadDigestMismatch"),
        ("pd_ok", False, "PayloadDigestMismatch"),
    ]:
        c.case()
        origin = dict(base_origin)
        origin["payload_digest"] = "sha256:abc"
        origin[field] = value
        res = model_reassemble([origin, base_cont])
        c.eq(res[0], "Err", f"origin {field} mutation rejected")
        c.eq(res[1], expected, f"origin {field} error kind")
    for field, value, expected in [
        ("content_length", 2, "TotalLengthMismatch"),
        ("block_digest_ok", False, "PayloadDigestMismatch"),
        ("pd_ok", False, "PayloadDigestMismatch"),
    ]:
        c.case()
        cont = dict(base_cont)
        cont["payload_digest"] = "sha256:abc"
        cont[field] = value
        res = model_reassemble([base_origin, cont])
        c.eq(res[0], "Err", f"continuation {field} mutation rejected")
        c.eq(res[1], expected, f"continuation {field} error kind")
    c.case()
    dup = dict(base_cont)
    dup["dup_singleton"] = True
    res = model_reassemble([base_origin, dup])
    c.eq(res[0], "Err", "duplicate singleton rejected")
    c.eq(res[1], "OutOfOrderSegment", "duplicate singleton error kind")


def check_segment_reassemble_roundtrip(c: Checker) -> None:
    for total in range(0, 13):
        for m in range(1, 7):
            for trunc in (None, "length"):
                for pd in (None, "sha256:abc"):
                    c.case()
                    seg_res = model_segment_record(
                        total, m, wtype="resource", rid="<urn:uuid:origin>",
                        trunc_reason=trunc, logical_pd=pd,
                    )
                    c.eq(seg_res[0], "Ok", "segment ok")
                    re_res = model_reassemble(seg_res[1])
                    c.eq(re_res[0], "Ok", "reassemble ok")
                    c.eq(len(re_res[1]), 1, "roundtrip one record")
                    out = re_res[1][0]
                    c.eq(out["payload_len"], total, "roundtrip payload length")
                    c.eq(out["content_length"], total, "roundtrip content length")
                    c.eq(out["truncated"], bool(trunc), "roundtrip truncation")
                    c.eq(out["payload_digest"], pd, "roundtrip payload digest")
                    c.eq(out["seg_num"], None, "roundtrip strips segment number")
                    c.eq(out["origin_id"], None, "roundtrip strips origin id")
                    c.eq(out["total_len_present"], False, "roundtrip strips total length")


# ---------------------------------------------------------------------------
# S4-S7: validate vs reassemble HTTP payload digest semantics
# ---------------------------------------------------------------------------

def validate_http_response_digest(
    status: int,
    body_kind: str,
    concurrent: tuple[str, ...],
    digest_target: str,
    mode: str = "strict",
) -> list[tuple[str, str]]:
    is_head = "HEAD" in concurrent
    is_connect = "CONNECT" in concurrent
    has_body_req = any(m not in ("HEAD", "CONNECT") for m in concurrent)
    pd_matches_empty = digest_target == "empty"
    pd_matches_entity = digest_target == "entity"
    pd_matches_raw_chunked = digest_target == "raw_chunked" and body_kind == "chunked_ok"
    pd_matches_raw_body = digest_target == "raw_body" and body_kind == "plain_ok"
    if body_kind == "unparseable":
        return [("Error", "INVALID_HTTP_PAYLOAD")]
    is_bodiless_status = status in (204, 304) or 100 <= status < 200
    is_explicit_bodiless = is_bodiless_status or is_head or (is_connect and 200 <= status <= 299)
    if is_bodiless_status:
        entity = "empty"
    elif body_kind == "empty_chunked":
        if is_explicit_bodiless:
            entity = "empty"
        else:
            if not is_explicit_bodiless and not has_body_req and pd_matches_empty:
                return [("Warning", "INVALID_HTTP_CHUNKED_BODY")]
            return [("Error", "INVALID_HTTP_CHUNKED_BODY")]
    elif body_kind in ("chunked_ok", "plain_ok"):
        entity = "entity"
    else:
        raise ValueError(body_kind)
    matched = pd_matches_empty if entity == "empty" else pd_matches_entity
    if matched:
        return []
    if body_kind == "chunked_ok" and pd_matches_raw_chunked:
        return [("Error" if mode == "strict" else "Warning", "PAYLOAD_DIGEST_MATCHES_RAW_CHUNKED")]
    if body_kind == "plain_ok" and pd_matches_raw_body:
        return [("Error" if mode == "strict" else "Warning", "PAYLOAD_DIGEST_MATCHES_RAW_BODY")]
    return [("Error", "PAYLOAD_DIGEST_MISMATCH")]


def reassemble_http_response_digest(
    status: int,
    body_kind: str,
    concurrent: tuple[str, ...],
    digest_target: str,
) -> tuple[str, str] | None:
    is_head = "HEAD" in concurrent
    is_connect = "CONNECT" in concurrent
    has_body_req = any(m not in ("HEAD", "CONNECT") for m in concurrent)
    pd_matches_empty = digest_target == "empty"
    pd_matches_entity = digest_target == "entity"
    if body_kind == "unparseable":
        return ("PayloadDigestMismatch", "failed to parse HTTP response for reassembled WARC-Payload-Digest verification")
    is_bodiless_status = status in (204, 304) or 100 <= status < 200
    is_explicit_bodiless = (not has_body_req) and (
        is_head or (is_connect and 200 <= status <= 299)
    )
    if is_bodiless_status:
        entity = "empty"
    elif body_kind == "empty_chunked":
        if is_explicit_bodiless:
            entity = "empty"
        else:
            return ("PayloadDigestMismatch", "failed to decode chunked HTTP body for reassembled WARC-Payload-Digest verification")
    else:
        entity = "entity"
    matched = pd_matches_empty if entity == "empty" else pd_matches_entity
    if matched:
        return None
    return ("PayloadDigestMismatch", "reassembled HTTP response payload digest mismatch")


def check_http_digest_drift(c: Checker) -> None:
    statuses = [200, 204, 304, 100, 101, 302, 500]
    body_kinds = ["empty_chunked", "chunked_ok", "plain_ok", "unparseable"]
    concurrents = [
        (), ("HEAD",), ("CONNECT",), ("GET",),
        ("HEAD", "GET"), ("CONNECT", "GET"), ("HEAD", "CONNECT"),
    ]
    targets = ["empty", "entity", "raw_chunked", "raw_body", "other"]
    witnesses: dict[str, dict] = {}
    for status, body_kind, concurrent, target in itertools.product(
        statuses, body_kinds, concurrents, targets
    ):
        c.case()
        strict = validate_http_response_digest(status, body_kind, concurrent, target, "strict")
        compat = validate_http_response_digest(status, body_kind, concurrent, target, "compat")
        seg = reassemble_http_response_digest(status, body_kind, concurrent, target)
        strict_valid = not any(sev == "Error" for sev, _ in strict)
        compat_valid = not any(sev == "Error" for sev, _ in compat)
        c.check(not strict_valid or compat_valid, "strict valid => compat valid")
        c.check(
            sum(1 for sev, _ in compat if sev == "Error")
            <= sum(1 for sev, _ in strict if sev == "Error"),
            "compat errors <= strict errors",
        )
        c.check(
            sum(1 for sev, _ in compat if sev == "Warning")
            >= sum(1 for sev, _ in strict if sev == "Warning"),
            "compat warnings >= strict warnings",
        )
        if seg is None:
            c.check(strict_valid, "reassemble accepts => validate strict accepts")
        if strict_valid and seg is not None:
            key = None
            if body_kind == "empty_chunked" and target == "empty":
                if "GET" in concurrent and status == 200:
                    key = "S5"
                elif not concurrent and status == 200:
                    key = "S6"
            if key and key not in witnesses:
                witnesses[key] = {
                    "status": status, "body_kind": body_kind,
                    "concurrent": concurrent, "digest_target": target,
                    "validate_diags": strict, "reassemble_error": seg,
                }
        if not strict_valid and compat_valid and seg is not None:
            key = "S3" if body_kind == "chunked_ok" else ("S4" if body_kind == "plain_ok" else None)
            if key and key not in witnesses:
                witnesses[key] = {
                    "status": status, "body_kind": body_kind,
                    "concurrent": concurrent, "digest_target": target,
                    "validate_strict": strict, "validate_compat": compat,
                    "reassemble_error": seg,
                }
    c.check("S5" in witnesses, "expected HEAD+GET empty chunked witness")
    c.counterexample(
        "S5-CE1",
        "validate_archive accepts a HEAD response with a concurrent body-carrying GET request "
        "and an empty chunked body whose WARC-Payload-Digest is sha256(\"\") (0 errors, 0 warnings), "
        "but reassemble_segments rejects the same segmented chain with PayloadDigestMismatch because "
        "segment.mbt's is_explicit_bodiless includes !has_body_req while validate.mbt's does not",
        witnesses["S5"],
    )
    c.check("S6" in witnesses, "expected standalone empty chunked witness")
    c.counterexample(
        "S6-CE1",
        "validate_archive accepts a standalone 200 OK response with an empty chunked body and "
        "WARC-Payload-Digest sha256(\"\") with only Warning INVALID_HTTP_CHUNKED_BODY, but "
        "reassemble_segments rejects the segmented chain with PayloadDigestMismatch (segment.mbt "
        "has no empty-chunked fallback warning)",
        witnesses["S6"],
    )
    c.check("S3" in witnesses, "expected raw chunked producer quirk witness")
    c.counterexample(
        "S3-CE1",
        "segment_record preserves an existing WARC-Payload-Digest that matches the raw chunked "
        "HTTP body (producer quirk); reassemble_segments then strictly verifies the de-chunked "
        "entity and fails with PayloadDigestMismatch, so a record accepted by validate in compat "
        "mode cannot roundtrip through segment/reassemble",
        witnesses["S3"],
    )
    c.check("S4" in witnesses, "expected stale Content-Length raw body witness")
    c.counterexample(
        "S4-CE1",
        "segment_record preserves an existing WARC-Payload-Digest that matches the raw HTTP body "
        "with a stale Content-Length; reassemble_segments verifies the Content-Length-delimited "
        "entity and fails with PayloadDigestMismatch",
        witnesses["S4"],
    )

    # Positive controls: both accept well-formed cases.
    for status, body_kind, concurrent, target in [
        (200, "chunked_ok", (), "entity"),
        (200, "plain_ok", (), "entity"),
        (200, "empty_chunked", ("HEAD",), "empty"),
        (200, "empty_chunked", ("CONNECT",), "empty"),
        (204, "empty_chunked", (), "empty"),
    ]:
        c.case()
        strict = validate_http_response_digest(status, body_kind, concurrent, target, "strict")
        seg = reassemble_http_response_digest(status, body_kind, concurrent, target)
        c.eq(strict, [], "validate accepts well-formed case")
        c.eq(seg, None, "reassemble accepts well-formed case")


def main() -> int:
    ok = True
    ok &= run_model("segment-record", check_segment_record)
    ok &= run_model("segment-reassemble-structural", check_reassemble_structural)
    ok &= run_model("segment-roundtrip", check_segment_reassemble_roundtrip)
    ok &= run_model("segment-http-digest-drift", check_http_digest_drift)
    return 0 if ok else 1


if __name__ == "__main__":
    raise SystemExit(main())
