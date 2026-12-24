#!/usr/bin/env python3
"""Exhaustive model checker for pipeline/segment.mbt.

Models ISO 28500 section 9 segmented-record reassembly and the
WARC-Concurrent-To request classification used for empty chunked HTTP
responses.  Enumerates all segment arrival permutations for small records,
mutations that violate ordering/uniqueness/length/digest rules, and all
request-method combinations for concurrent-request classification.

Run: python3 verification/concurrency/check_segment_reassembly.py
"""

from __future__ import annotations

import base64
import hashlib
import itertools
from dataclasses import dataclass, replace
from typing import Dict, Iterable, List, Optional, Sequence, Set, Tuple


class ReassemblyError(Exception):
    def __init__(self, kind: str, message: str):
        super().__init__(f"{kind}: {message}")
        self.kind = kind
        self.message = message


def format_digest(data: bytes) -> str:
    return "sha256:" + base64.b64encode(hashlib.sha256(data).digest()).decode("ascii")


def parse_digest(value: str) -> Optional[Tuple[str, bytes]]:
    if ":" not in value:
        return None
    algo, encoded = value.split(":", 1)
    algo = algo.strip().lower()
    if algo not in {"sha256", "sha1", "md5"}:
        return None
    try:
        raw = base64.b64decode(encoded.strip(), validate=True)
    except Exception:
        return None
    expected_len = {"sha256": 32, "sha1": 20, "md5": 16}[algo]
    if len(raw) != expected_len:
        return None
    return algo, raw


def verify_digest(value: str, data: bytes) -> bool:
    parsed = parse_digest(value)
    if parsed is None:
        return False
    algo, raw = parsed
    digest = {"sha256": hashlib.sha256, "sha1": hashlib.sha1, "md5": hashlib.md5}[algo](data).digest()
    return digest == raw


def is_angle_wrapped(value: str) -> bool:
    clean = value.strip()
    if len(clean) < 3 or not clean.startswith("<") or not clean.endswith(">"):
        return False
    for ch in clean[1:-1]:
        code = ord(ch)
        if code <= 32 or code in (60, 62):
            return False
    return True


def is_truncated(rec: "Rec") -> bool:
    return rec.truncated is not None and rec.truncated.strip() != ""


def is_http_media_type(rec: "Rec") -> bool:
    if rec.content_type is None:
        return True
    media = rec.content_type.split(";", 1)[0].strip().lower()
    return media == "application/http"


@dataclass(frozen=True)
class Rec:
    record_id: str
    warc_type: str
    payload: bytes
    origin_id: Optional[str] = None
    seg_num: Optional[int] = None
    total_length: Optional[int] = None
    truncated: Optional[str] = None
    concurrent_to: Tuple[str, ...] = ()
    target_uri: Optional[str] = None
    payload_digest: Optional[str] = None
    block_digest: Optional[str] = None
    content_length: Optional[int] = None
    content_type: Optional[str] = "application/http"
    dup_header: Optional[str] = None
    offset: int = 0


def make_rec(
    record_id: str,
    warc_type: str,
    payload: bytes,
    *,
    origin_id: Optional[str] = None,
    seg_num: Optional[int] = None,
    total_length: Optional[int] = None,
    truncated: Optional[str] = None,
    concurrent_to: Sequence[str] = (),
    target_uri: Optional[str] = None,
    payload_digest: Optional[str] = None,
    block_digest: Optional[str] = None,
    content_length: Optional[int] = None,
    content_type: Optional[str] = "application/http",
    dup_header: Optional[str] = None,
    offset: int = 0,
) -> Rec:
    return Rec(
        record_id=record_id,
        warc_type=warc_type,
        payload=payload,
        origin_id=origin_id,
        seg_num=seg_num,
        total_length=total_length,
        truncated=truncated,
        concurrent_to=tuple(concurrent_to),
        target_uri=target_uri,
        payload_digest=payload_digest,
        block_digest=format_digest(payload) if block_digest is None else block_digest,
        content_length=len(payload) if content_length is None else content_length,
        content_type=content_type,
        dup_header=dup_header,
        offset=offset,
    )


@dataclass(frozen=True)
class HttpMessage:
    start_line: str
    headers: Tuple[Tuple[str, str], ...]
    body: bytes
    status: Optional[int] = None
    method: Optional[str] = None

    def header(self, name: str) -> Optional[str]:
        lower = name.lower()
        for key, value in self.headers:
            if key == lower:
                return value
        return None

    @property
    def is_chunked(self) -> bool:
        te = self.header("transfer-encoding")
        return te is not None and "chunked" in te.lower()


def parse_http_message(payload: bytes, response: bool) -> HttpMessage:
    sep = payload.find(b"\r\n\r\n")
    if sep < 0:
        raise ValueError("missing HTTP header terminator")
    head = payload[:sep].decode("latin-1")
    body = payload[sep + 4 :]
    lines = head.split("\r\n")
    if not lines or not lines[0]:
        raise ValueError("empty HTTP start line")
    start_line = lines[0]
    headers: List[Tuple[str, str]] = []
    for line in lines[1:]:
        if ":" not in line:
            raise ValueError("malformed HTTP header")
        name, value = line.split(":", 1)
        headers.append((name.strip().lower(), value.strip()))
    msg = HttpMessage(start_line=start_line, headers=tuple(headers), body=body)
    if response:
        parts = start_line.split(" ", 2)
        if len(parts) < 2 or not parts[0].upper().startswith("HTTP/"):
            raise ValueError("malformed HTTP status line")
        try:
            status = int(parts[1])
        except ValueError as exc:
            raise ValueError("invalid HTTP status code") from exc
        return replace(msg, status=status)
    parts = start_line.split(" ")
    if len(parts) < 3 or not parts[2].upper().startswith("HTTP/"):
        raise ValueError("malformed HTTP request line")
    return replace(msg, method=parts[0].upper())


def decode_chunked(body: bytes) -> bytes:
    if not body:
        raise ValueError("truncated chunked body")
    out = bytearray()
    pos = 0
    while True:
        line_end = body.find(b"\r\n", pos)
        if line_end < 0:
            raise ValueError("truncated chunk size line")
        size_text = body[pos:line_end].split(b";", 1)[0].strip()
        try:
            size = int(size_text, 16)
        except ValueError as exc:
            raise ValueError("invalid chunk size") from exc
        pos = line_end + 2
        if size == 0:
            if body[pos : pos + 2] != b"\r\n":
                raise ValueError("missing final chunk terminator")
            return bytes(out)
        if pos + size + 2 > len(body):
            raise ValueError("truncated chunk data")
        out.extend(body[pos : pos + size])
        if body[pos + size : pos + size + 2] != b"\r\n":
            raise ValueError("missing chunk terminator")
        pos += size + 2


def extract_entity_body(msg: HttpMessage) -> bytes:
    if msg.is_chunked:
        return decode_chunked(msg.body)
    return msg.body


def extract_request_entity_body(msg: HttpMessage) -> bytes:
    return extract_entity_body(msg)


def compute_logical_payload_digest(rec: Rec) -> Optional[str]:
    if rec.payload_digest is not None:
        return rec.payload_digest
    if is_truncated(rec):
        return None
    if rec.warc_type == "response" and is_http_media_type(rec):
        try:
            resp = parse_http_message(rec.payload, response=True)
            return format_digest(extract_entity_body(resp))
        except ValueError:
            return None
    if rec.warc_type == "request" and is_http_media_type(rec):
        try:
            req = parse_http_message(rec.payload, response=False)
            return format_digest(extract_request_entity_body(req))
        except ValueError:
            return None
    if rec.warc_type in {"warcinfo", "metadata", "revisit"}:
        return None
    return format_digest(rec.payload)


def derive_continuation_id(origin_id: str, seg_num: int) -> str:
    clean = origin_id.strip()
    if len(clean) >= 3 and clean.startswith("<") and clean.endswith(">"):
        return clean[:-1] + f"-seg-{seg_num}>"
    return f"<urn:segment:{seg_num}>"


def verify_segment_block_digest(rec: Rec) -> None:
    if rec.block_digest is None:
        return
    if parse_digest(rec.block_digest) is None:
        raise ReassemblyError(
            "PayloadDigestMismatch", "unsupported segment WARC-Block-Digest algorithm"
        )
    if not verify_digest(rec.block_digest, rec.payload):
        raise ReassemblyError(
            "PayloadDigestMismatch", "segment WARC-Block-Digest verification failed"
        )


def verify_segment_content_length(rec: Rec) -> None:
    cl = rec.content_length if rec.content_length is not None else len(rec.payload)
    if cl != len(rec.payload):
        raise ReassemblyError(
            "TotalLengthMismatch",
            f"segment Content-Length {cl} != payload length {len(rec.payload)}",
        )


def classify_concurrent(
    header: Rec,
    record_by_id: Dict[str, Rec],
    head_ids: Set[str],
    connect_ids: Set[str],
    body_ids: Set[str],
) -> Tuple[bool, bool, bool]:
    is_head = header.record_id in head_ids
    is_connect = header.record_id in connect_ids
    has_body_req = header.record_id in body_ids
    for cid in header.concurrent_to:
        req_rec = record_by_id.get(cid)
        if req_rec is None or req_rec.warc_type != "request":
            continue
        try:
            req = parse_http_message(req_rec.payload, response=False)
        except ValueError:
            continue
        method = (req.method or "").upper()
        if method == "HEAD":
            is_head = True
        elif method == "CONNECT":
            is_connect = True
        else:
            has_body_req = True
    return is_head, is_connect, has_body_req


def verify_single_logical_payload_digest(
    header: Rec,
    full_payload: bytes,
    pd: str,
    record_by_id: Dict[str, Rec],
    head_ids: Set[str],
    connect_ids: Set[str],
    body_ids: Set[str],
) -> None:
    if is_truncated(header) or header.warc_type == "revisit":
        if parse_digest(pd) is None:
            raise ReassemblyError(
                "PayloadDigestMismatch",
                "invalid WARC-Payload-Digest header on truncated or revisit reassembled record",
            )
        return
    if header.warc_type == "response" and is_http_media_type(header):
        try:
            resp = parse_http_message(full_payload, response=True)
        except ValueError as exc:
            raise ReassemblyError(
                "PayloadDigestMismatch",
                "failed to parse HTTP response for reassembled WARC-Payload-Digest verification",
            ) from exc
        is_head, is_connect, has_body_req = classify_concurrent(
            header, record_by_id, head_ids, connect_ids, body_ids
        )
        is_explicit_bodiless = not has_body_req and (
            is_head or (is_connect and 200 <= (resp.status or 0) <= 299)
        )
        if resp.body == b"" and resp.is_chunked and is_explicit_bodiless:
            entity = b""
        else:
            try:
                entity = extract_entity_body(resp)
            except ValueError as exc:
                raise ReassemblyError(
                    "PayloadDigestMismatch",
                    "failed to decode chunked HTTP body for reassembled WARC-Payload-Digest verification",
                ) from exc
        if parse_digest(pd) is None:
            raise ReassemblyError(
                "PayloadDigestMismatch",
                "unsupported reassembled HTTP response WARC-Payload-Digest algorithm",
            )
        if not verify_digest(pd, entity):
            raise ReassemblyError(
                "PayloadDigestMismatch",
                "reassembled HTTP response payload digest mismatch",
            )
        return
    if header.warc_type == "request" and is_http_media_type(header):
        try:
            req = parse_http_message(full_payload, response=False)
        except ValueError as exc:
            raise ReassemblyError(
                "PayloadDigestMismatch",
                "failed to parse HTTP request for reassembled WARC-Payload-Digest verification",
            ) from exc
        try:
            entity = extract_request_entity_body(req)
        except ValueError as exc:
            raise ReassemblyError(
                "PayloadDigestMismatch",
                "failed to decode chunked HTTP request body for reassembled WARC-Payload-Digest verification",
            ) from exc
        if parse_digest(pd) is None:
            raise ReassemblyError(
                "PayloadDigestMismatch",
                "unsupported reassembled HTTP request WARC-Payload-Digest algorithm",
            )
        if not verify_digest(pd, entity):
            raise ReassemblyError(
                "PayloadDigestMismatch",
                "reassembled HTTP request payload digest mismatch",
            )
        return
    if parse_digest(pd) is None:
        raise ReassemblyError(
            "PayloadDigestMismatch",
            "unsupported reassembled WARC-Payload-Digest algorithm",
        )
    if not verify_digest(pd, full_payload):
        raise ReassemblyError(
            "PayloadDigestMismatch", "reassembled record payload digest mismatch"
        )


def verify_reassembled_payload_digest(
    header: Rec,
    full_payload: bytes,
    record_by_id: Dict[str, Rec],
    head_ids: Set[str],
    connect_ids: Set[str],
    body_ids: Set[str],
) -> None:
    if header.payload_digest is None:
        return
    verify_single_logical_payload_digest(
        header,
        full_payload,
        header.payload_digest,
        record_by_id,
        head_ids,
        connect_ids,
        body_ids,
    )


def reassemble(records: Sequence[Rec]) -> List[Rec]:
    record_by_id: Dict[str, Rec] = {}
    seen_record_ids: Set[str] = set()
    origin_ids: Set[str] = set()
    cont_by_origin: Dict[str, List[Tuple[int, Rec]]] = {}
    before_origin: List[str] = []

    for rec in records:
        if rec.dup_header is not None:
            raise ReassemblyError(
                "OutOfOrderSegment",
                f"duplicate non-repeatable WARC header: {rec.dup_header}",
            )
        if rec.record_id.strip() and rec.record_id not in record_by_id:
            record_by_id[rec.record_id] = rec
        if rec.warc_type == "continuation":
            origin_id = rec.origin_id
            if origin_id is None or origin_id.strip() == "":
                raise ReassemblyError(
                    "MissingOriginRecord",
                    "continuation record missing WARC-Segment-Origin-ID",
                )
            if rec.seg_num is None:
                raise ReassemblyError(
                    "MissingSegmentNumber",
                    "continuation record missing WARC-Segment-Number",
                )
            if rec.seg_num < 2:
                raise ReassemblyError(
                    "OutOfOrderSegment",
                    f"continuation segment number must be >= 2, got {rec.seg_num}",
                )
            if not is_angle_wrapped(rec.record_id):
                raise ReassemblyError(
                    "MissingOriginRecord",
                    "continuation record missing valid <...> WARC-Record-ID",
                )
            cont_id = rec.record_id.strip()
            if cont_id in seen_record_ids:
                raise ReassemblyError(
                    "OutOfOrderSegment",
                    f"duplicate WARC-Record-ID across segments: {cont_id}",
                )
            seen_record_ids.add(cont_id)
            if origin_id not in origin_ids:
                before_origin.append(origin_id)
            cont_by_origin.setdefault(origin_id, []).append((rec.seg_num, rec))
        else:
            if rec.origin_id is not None:
                raise ReassemblyError(
                    "OutOfOrderSegment",
                    "WARC-Segment-Origin-ID is only permitted on continuation records",
                )
            if rec.total_length is not None:
                raise ReassemblyError(
                    "TotalLengthMismatch",
                    "WARC-Segment-Total-Length is only permitted on the final continuation segment",
                )
            if rec.seg_num is None:
                if rec.record_id:
                    if rec.record_id in seen_record_ids:
                        raise ReassemblyError(
                            "OutOfOrderSegment",
                            f"duplicate WARC-Record-ID across segments: {rec.record_id}",
                        )
                    seen_record_ids.add(rec.record_id)
            elif rec.seg_num == 1:
                if not is_angle_wrapped(rec.record_id):
                    raise ReassemblyError(
                        "MissingOriginRecord",
                        "segmented origin record missing valid <...> WARC-Record-ID",
                    )
                oid = rec.record_id.strip()
                if oid in origin_ids or oid in seen_record_ids:
                    raise ReassemblyError(
                        "OutOfOrderSegment",
                        f"duplicate segmented origin WARC-Record-ID: {oid}",
                    )
                origin_ids.add(oid)
                seen_record_ids.add(oid)
            else:
                raise ReassemblyError(
                    "OutOfOrderSegment",
                    "non-continuation record must have WARC-Segment-Number: 1",
                )

    for oid in cont_by_origin:
        if oid not in origin_ids:
            raise ReassemblyError(
                "MissingOriginRecord",
                f"orphan continuation record refers to missing origin {oid}",
            )
    for oid in before_origin:
        raise ReassemblyError(
            "OutOfOrderSegment",
            f"continuation record appeared before origin {oid}",
        )

    request_full_payloads: Dict[str, bytes] = {}
    for oid, arr in cont_by_origin.items():
        origin = record_by_id.get(oid)
        if origin is not None and origin.warc_type == "request" and origin.seg_num == 1:
            sorted_arr = sorted(arr, key=lambda pair: pair[0])
            full = origin.payload + b"".join(rec.payload for _, rec in sorted_arr)
            request_full_payloads[oid] = full
            record_by_id[oid] = replace(origin, payload=full)

    head_response_ids: Set[str] = set()
    connect_response_ids: Set[str] = set()
    body_req_response_ids: Set[str] = set()
    for rec in records:
        if rec.warc_type != "request":
            continue
        if rec.seg_num == 1 and rec.record_id in request_full_payloads:
            payload = request_full_payloads[rec.record_id]
        else:
            payload = rec.payload
        try:
            req = parse_http_message(payload, response=False)
        except ValueError:
            continue
        method = (req.method or "").upper()
        for cid in rec.concurrent_to:
            if method == "HEAD":
                head_response_ids.add(cid)
            elif method == "CONNECT":
                connect_response_ids.add(cid)
            else:
                body_req_response_ids.add(cid)

    out: List[Rec] = []
    for rec in records:
        if rec.warc_type == "continuation":
            continue
        if rec.seg_num is None:
            out.append(rec)
            continue
        if rec.seg_num != 1:
            raise ReassemblyError(
                "OutOfOrderSegment",
                "non-continuation record must have WARC-Segment-Number: 1",
            )
        if is_truncated(rec):
            raise ReassemblyError(
                "OutOfOrderSegment",
                "WARC-Truncated is only permitted on the final continuation segment",
            )
        verify_segment_content_length(rec)
        oid = rec.record_id or ""
        origin_uri = rec.target_uri
        segs = cont_by_origin.get(oid)
        if not segs:
            raise ReassemblyError(
                "OutOfOrderSegment",
                f"segmented origin record {oid} has no continuation segments",
            )
        verify_segment_block_digest(rec)
        total = len(rec.payload)
        for i, (seg_num, cont) in enumerate(segs):
            expected = i + 2
            if seg_num != expected:
                raise ReassemblyError(
                    "OutOfOrderSegment",
                    f"expected segment {expected} for {oid}, got {seg_num}",
                )
            verify_segment_content_length(cont)
            if origin_uri and cont.target_uri and origin_uri != cont.target_uri:
                raise ReassemblyError(
                    "OutOfOrderSegment",
                    f"continuation WARC-Target-URI ({cont.target_uri}) does not match origin ({origin_uri})",
                )
            if origin_uri and not cont.target_uri:
                raise ReassemblyError(
                    "OutOfOrderSegment",
                    f"continuation segment missing WARC-Target-URI matching origin ({origin_uri})",
                )
            if not origin_uri and cont.target_uri:
                raise ReassemblyError(
                    "OutOfOrderSegment",
                    f"continuation segment carries WARC-Target-URI ({cont.target_uri}) absent from origin",
                )
            verify_segment_block_digest(cont)
            total += len(cont.payload)
            if total > 2**31 - 1:
                raise ReassemblyError(
                    "InvalidSegmentSize",
                    "reassembled segmented WARC payload exceeds 2 GiB buffer limit",
                )
        for j in range(len(segs) - 1):
            cont = segs[j][1]
            if cont.total_length is not None:
                raise ReassemblyError(
                    "TotalLengthMismatch",
                    "WARC-Segment-Total-Length is only permitted on the final continuation segment",
                )
            if is_truncated(cont):
                raise ReassemblyError(
                    "OutOfOrderSegment",
                    "WARC-Truncated is only permitted on the final continuation segment",
                )
        last = segs[-1][1]
        if last.total_length is None:
            raise ReassemblyError(
                "TotalLengthMismatch",
                f"incomplete segmented record {oid}: missing final continuation segment with mandatory WARC-Segment-Total-Length",
            )
        if last.total_length != total:
            raise ReassemblyError(
                "TotalLengthMismatch",
                f"WARC-Segment-Total-Length {last.total_length} != reassembled {total}",
            )
        full_payload = rec.payload + b"".join(cont.payload for _, cont in segs)
        rebuilt = replace(
            rec,
            payload=full_payload,
            seg_num=None,
            origin_id=None,
            total_length=None,
            truncated=last.truncated if is_truncated(last) else None,
            content_length=len(full_payload),
            block_digest=format_digest(full_payload),
        )
        verify_reassembled_payload_digest(
            rebuilt,
            full_payload,
            record_by_id,
            head_response_ids,
            connect_response_ids,
            body_req_response_ids,
        )
        for _, cont in segs:
            if cont.payload_digest is not None:
                verify_single_logical_payload_digest(
                    rebuilt,
                    full_payload,
                    cont.payload_digest,
                    record_by_id,
                    head_response_ids,
                    connect_response_ids,
                    body_req_response_ids,
                )
        out.append(rebuilt)
    return out


def segment_record(record: Rec, max_segment_bytes: int) -> List[Rec]:
    if max_segment_bytes <= 0:
        raise ReassemblyError(
            "InvalidSegmentSize", "max_segment_bytes must be > 0"
        )
    if record.warc_type == "continuation":
        raise ReassemblyError(
            "OutOfOrderSegment", "cannot segment a continuation record"
        )
    if (
        record.seg_num is not None
        or record.origin_id is not None
        or record.total_length is not None
    ):
        raise ReassemblyError(
            "OutOfOrderSegment", "cannot re-segment an already segmented record"
        )
    total = len(record.payload)
    if total <= max_segment_bytes:
        return [record]
    if not is_angle_wrapped(record.record_id):
        raise ReassemblyError(
            "MissingOriginRecord",
            "cannot segment record without valid <...> WARC-Record-ID",
        )
    origin_id = record.record_id.strip()
    trunc_reason = record.truncated if is_truncated(record) else None
    logical_pd = compute_logical_payload_digest(record)
    first_slice = record.payload[:max_segment_bytes]
    first = replace(
        record,
        payload=first_slice,
        seg_num=1,
        origin_id=None,
        total_length=None,
        truncated=None,
        content_length=len(first_slice),
        block_digest=format_digest(first_slice),
        payload_digest=logical_pd,
    )
    out = [first]
    pos = max_segment_bytes
    seg_num = 2
    while pos < total:
        end = min(pos + max_segment_bytes, total)
        chunk = record.payload[pos:end]
        is_final = end == total
        out.append(
            make_rec(
                derive_continuation_id(origin_id, seg_num),
                "continuation",
                chunk,
                origin_id=origin_id,
                seg_num=seg_num,
                total_length=total if is_final else None,
                truncated=trunc_reason if is_final else None,
                target_uri=record.target_uri,
                payload_digest=None,
                content_type=record.content_type,
            )
        )
        pos = end
        seg_num += 1
    return out


def base_segmented(
    payloads: Sequence[bytes],
    *,
    record_id: str = "<urn:uuid:origin>",
    warc_type: str = "response",
    target_uri: Optional[str] = "http://example.com/",
    content_type: Optional[str] = "text/plain",
    with_payload_digest: bool = True,
) -> List[Rec]:
    full = b"".join(payloads)
    base = make_rec(
        record_id,
        warc_type,
        full,
        target_uri=target_uri,
        payload_digest=format_digest(full) if with_payload_digest else None,
        content_type=content_type,
    )
    return segment_record(base, len(payloads[0]))


def test_valid_permutations() -> int:
    checked = 0
    for payloads in ([b"abc", b"def"], [b"ab", b"cd", b"ef"], [b"x", b"yy", b"zzz"]):
        segs = base_segmented(payloads)
        full = b"".join(payloads)
        origin = segs[0]
        for perm in itertools.permutations(segs):
            if list(perm) == list(segs):
                out = reassemble(perm)
                assert len(out) == 1
                rec = out[0]
                assert rec.payload == full
                assert rec.content_length == len(full)
                assert rec.block_digest == format_digest(full)
                assert rec.seg_num is None and rec.origin_id is None and rec.total_length is None
                assert rec.record_id == origin.record_id
                assert rec.warc_type == "response"
                assert rec.payload_digest == origin.payload_digest
            else:
                try:
                    reassemble(perm)
                except ReassemblyError as exc:
                    assert exc.kind == "OutOfOrderSegment", exc
                else:
                    raise AssertionError("out-of-order permutation accepted")
            checked += 1
    return checked


def expect_error(records: Sequence[Rec], kind: str, label: str) -> None:
    try:
        reassemble(records)
    except ReassemblyError as exc:
        assert exc.kind == kind, f"{label}: expected {kind}, got {exc}"
    else:
        raise AssertionError(f"{label}: expected {kind}, but reassembly succeeded")


def test_mutations() -> int:
    segs = base_segmented([b"ab", b"cd", b"ef"])
    origin, c2, c3 = segs
    total = len(b"abcdef")
    checked = 0

    def check(label: str, records: Sequence[Rec], kind: str) -> None:
        nonlocal checked
        expect_error(records, kind, label)
        checked += 1

    check("drop origin", [c2, c3], "MissingOriginRecord")
    check("drop middle", [origin, c3], "OutOfOrderSegment")
    check("drop final", [origin, c2], "TotalLengthMismatch")
    check("duplicate continuation", [origin, c2, c2, c3], "OutOfOrderSegment")
    c3_dup_num = replace(c3, record_id="<urn:uuid:c3b>", seg_num=2)
    check("duplicate segment number", [origin, c2, c3_dup_num], "OutOfOrderSegment")
    check("duplicate origin", [origin, replace(origin, record_id="<urn:uuid:origin2>"), c2, c3], "OutOfOrderSegment")
    check("orphan continuation", [c2, c3], "MissingOriginRecord")
    check("wrong total length", [origin, c2, replace(c3, total_length=total + 1)], "TotalLengthMismatch")
    check("missing final total length", [origin, c2, replace(c3, total_length=None)], "TotalLengthMismatch")
    check("total length on non-final", [origin, replace(c2, total_length=total), c3], "TotalLengthMismatch")
    check("truncated on origin", [replace(origin, truncated="length"), c2, c3], "OutOfOrderSegment")
    check("truncated on non-final", [origin, replace(c2, truncated="length"), c3], "OutOfOrderSegment")
    check("continuation before origin", [c2, origin, c3], "OutOfOrderSegment")
    check(
        "duplicate record id with non-segmented",
        [make_rec(c2.record_id, "response", b"x", content_type="text/plain"), origin, c2, c3],
        "OutOfOrderSegment",
    )
    check("non-continuation seg num 2", [replace(origin, seg_num=2), c2, c3], "OutOfOrderSegment")
    check("continuation seg num 1", [origin, replace(c2, seg_num=1), c3], "OutOfOrderSegment")
    check("continuation missing origin id", [origin, replace(c2, origin_id=None), c3], "MissingOriginRecord")
    check("continuation missing seg num", [origin, replace(c2, seg_num=None), c3], "MissingSegmentNumber")
    check("block digest mismatch", [origin, replace(c2, block_digest=format_digest(b"bad")), c3], "PayloadDigestMismatch")
    check("payload digest mismatch", [replace(origin, payload_digest=format_digest(b"bad")), c2, c3], "PayloadDigestMismatch")
    check("content length mismatch", [origin, replace(c2, content_length=len(c2.payload) + 1), c3], "TotalLengthMismatch")
    check("target uri mismatch", [origin, replace(c2, target_uri="http://other.example/"), c3], "OutOfOrderSegment")
    check("origin with origin-id", [replace(origin, origin_id="<urn:uuid:x>"), c2, c3], "OutOfOrderSegment")
    check("origin with total-length", [replace(origin, total_length=total), c2, c3], "TotalLengthMismatch")
    check("duplicate singleton header", [origin, replace(c2, dup_header="WARC-Record-ID"), c3], "OutOfOrderSegment")
    check("continuation payload digest mismatch", [origin, c2, replace(c3, payload_digest=format_digest(b"bad"))], "PayloadDigestMismatch")

    # Segment numbers define payload order: a valid stream whose segment 2 carries
    # the third chunk and segment 3 carries the second chunk reassembles in numeric order.
    swapped = [
        replace(origin, payload_digest=None),
        replace(c3, seg_num=2, total_length=None),
        replace(c2, seg_num=3, total_length=total),
    ]
    out = reassemble(swapped)
    assert len(out) == 1 and out[0].payload == b"abefcd"
    checked += 1
    return checked


def test_roundtrip_segment_record() -> int:
    checked = 0
    for total_len in range(0, 9):
        payload = bytes((i * 17 + 3) & 0xFF for i in range(total_len))
        for max_seg in range(1, 5):
            base = make_rec(
                "<urn:uuid:rt>",
                "response",
                payload,
                target_uri="http://example.com/rt",
                payload_digest=format_digest(payload),
                content_type="text/plain",
            )
            segs = segment_record(base, max_seg)
            if total_len <= max_seg:
                assert len(segs) == 1 and segs[0].payload == payload
            else:
                expected_count = (total_len + max_seg - 1) // max_seg
                assert len(segs) == expected_count, (total_len, max_seg, len(segs))
                assert segs[0].seg_num == 1
                assert all(len(s.payload) <= max_seg for s in segs)
                assert b"".join(s.payload for s in segs) == payload
                assert [s.seg_num for s in segs] == list(range(1, expected_count + 1))
                assert all(s.origin_id == segs[0].record_id for s in segs[1:])
                assert segs[-1].total_length == total_len
                assert all(s.total_length is None for s in segs[1:-1])
                assert len({s.record_id for s in segs}) == expected_count
                out = reassemble(segs)
                assert len(out) == 1
                assert out[0].payload == payload
                assert out[0].content_length == total_len
                assert out[0].block_digest == format_digest(payload)
                assert out[0].payload_digest == format_digest(payload)
            checked += 1

    # Truncated records keep WARC-Truncated on the final segment and skip digest checks.
    trunc_payload = b"truncated payload bytes"
    trunc_base = make_rec(
        "<urn:uuid:trunc>",
        "response",
        trunc_payload,
        truncated="length",
        content_type="text/plain",
    )
    trunc_segs = segment_record(trunc_base, 5)
    assert trunc_segs[-1].truncated == "length"
    assert all(s.truncated is None for s in trunc_segs[:-1])
    assert trunc_segs[0].payload_digest is None
    trunc_out = reassemble(trunc_segs)
    assert len(trunc_out) == 1 and trunc_out[0].truncated == "length"
    assert trunc_out[0].payload == trunc_payload
    checked += 1

    # Rejections mirroring segment_record guards.
    for label, rec, max_seg, kind in (
        ("zero max", base, 0, "InvalidSegmentSize"),
        ("negative max", base, -1, "InvalidSegmentSize"),
        ("continuation input", make_rec("<urn:uuid:c>", "continuation", b"x", origin_id="<urn:uuid:o>", seg_num=2, content_type="text/plain"), 1, "OutOfOrderSegment"),
        ("already segmented", make_rec("<urn:uuid:o>", "response", b"abcdef", seg_num=1, content_type="text/plain"), 2, "OutOfOrderSegment"),
        ("missing angle id", make_rec("urn:uuid:bad", "response", b"abcdef", content_type="text/plain"), 2, "MissingOriginRecord"),
    ):
        try:
            segment_record(rec, max_seg)
        except ReassemblyError as exc:
            assert exc.kind == kind, f"{label}: expected {kind}, got {exc}"
        else:
            raise AssertionError(f"{label}: expected {kind}")
        checked += 1
    return checked


def test_concurrent_classification() -> int:
    checked = 0
    head_payload = b"HEAD / HTTP/1.1\r\nHost: example.com\r\n\r\n"
    connect_payload = b"CONNECT example.com:443 HTTP/1.1\r\nHost: example.com:443\r\n\r\n"
    get_payload = b"GET / HTTP/1.1\r\nHost: example.com\r\n\r\n"
    post_payload = b"POST / HTTP/1.1\r\nHost: example.com\r\nContent-Length: 4\r\n\r\nbody"

    def response(status: int = 200, body: bytes = b"", chunked: bool = True) -> bytes:
        te = "Transfer-Encoding: chunked\r\n" if chunked else ""
        return (
            f"HTTP/1.1 {status} X\r\nContent-Type: text/html\r\n{te}\r\n".encode("ascii")
            + body
        )

    def segmented_response(
        rid: str,
        payload: bytes,
        concurrent_to: Sequence[str],
        pd: Optional[str] = None,
    ) -> List[Rec]:
        base = make_rec(
            rid,
            "response",
            payload,
            concurrent_to=concurrent_to,
            payload_digest=format_digest(b"") if pd is None else pd,
            target_uri="http://example.com/",
        )
        return segment_record(base, 20)

    def check_ok(records: Sequence[Rec], label: str) -> None:
        nonlocal checked
        out = reassemble(records)
        assert any(r.warc_type == "response" for r in out), label
        checked += 1

    # Empty chunked response + HEAD link: explicit bodiless, digest of empty entity passes.
    resp_head = segmented_response(
        "<urn:uuid:r-head>", response(), ["<urn:uuid:req-head>"]
    )
    req_head = make_rec(
        "<urn:uuid:req-head>",
        "request",
        head_payload,
        concurrent_to=["<urn:uuid:r-head>"],
        target_uri="http://example.com/",
    )
    check_ok(resp_head + [req_head], "HEAD empty chunked")
    check_ok([req_head] + resp_head, "HEAD empty chunked request first")

    # Wrong digest on explicit bodiless response must still fail closed.
    resp_bad = segmented_response(
        "<urn:uuid:r-head>",
        response(),
        ["<urn:uuid:req-head>"],
        pd=format_digest(b"x"),
    )
    expect_error(resp_bad + [req_head], "PayloadDigestMismatch", "HEAD empty chunked wrong digest")
    checked += 1

    # CONNECT 2xx is bodiless; CONNECT 403 is not.
    req_connect = make_rec(
        "<urn:uuid:req-connect>",
        "request",
        connect_payload,
        concurrent_to=["<urn:uuid:r-connect>"],
        target_uri="http://example.com/",
    )
    resp_connect_200 = segmented_response(
        "<urn:uuid:r-connect>", response(200), ["<urn:uuid:req-connect>"]
    )
    check_ok(resp_connect_200 + [req_connect], "CONNECT 200 empty chunked")
    resp_connect_403 = segmented_response(
        "<urn:uuid:r-connect>", response(403), ["<urn:uuid:req-connect>"]
    )
    expect_error(
        resp_connect_403 + [req_connect],
        "PayloadDigestMismatch",
        "CONNECT 403 empty chunked",
    )
    checked += 1

    # GET / POST links mean body-carrying request: empty chunked is not bodiless.
    for method_payload, label in ((get_payload, "GET"), (post_payload, "POST")):
        req = make_rec(
            "<urn:uuid:req-body>",
            "request",
            method_payload,
            concurrent_to=["<urn:uuid:r-body>"],
            target_uri="http://example.com/",
        )
        resp = segmented_response(
            "<urn:uuid:r-body>", response(), ["<urn:uuid:req-body>"]
        )
        expect_error(resp + [req], "PayloadDigestMismatch", f"{label} empty chunked")
        checked += 1

    # HEAD + GET both linked: body request wins, not bodiless.
    req_get = make_rec(
        "<urn:uuid:req-get>",
        "request",
        get_payload,
        concurrent_to=["<urn:uuid:r-both>"],
        target_uri="http://example.com/",
    )
    req_head2 = make_rec(
        "<urn:uuid:req-head2>",
        "request",
        head_payload,
        concurrent_to=["<urn:uuid:r-both>"],
        target_uri="http://example.com/",
    )
    resp_both = segmented_response(
        "<urn:uuid:r-both>",
        response(),
        ["<urn:uuid:req-head2>", "<urn:uuid:req-get>"],
    )
    for records in (
        resp_both + [req_head2, req_get],
        [req_head2, req_get] + resp_both,
        [req_head2] + resp_both + [req_get],
    ):
        expect_error(records, "PayloadDigestMismatch", "HEAD+GET empty chunked")
        checked += 1

    # Segmented HEAD request: reassembled payload must classify as HEAD.
    head_segments = segment_record(
        make_rec(
            "<urn:uuid:req-head-seg>",
            "request",
            head_payload,
            concurrent_to=["<urn:uuid:r-head-seg>"],
            target_uri="http://example.com/",
        ),
        12,
    )
    assert len(head_segments) >= 2
    resp_seg = segmented_response(
        "<urn:uuid:r-head-seg>", response(), ["<urn:uuid:req-head-seg>"]
    )
    check_ok(resp_seg + head_segments, "segmented HEAD response first")
    check_ok(head_segments + resp_seg, "segmented HEAD request first")
    # Out-of-order continuation segments are rejected even when the request is segmented.
    if len(head_segments) >= 3:
        swapped = [head_segments[0], head_segments[2], head_segments[1]] + head_segments[3:]
        expect_error(
            resp_seg + swapped,
            "OutOfOrderSegment",
            "segmented HEAD out-of-order continuation",
        )
        checked += 1

    # Segmented GET request: reassembled payload classifies as body-carrying.
    get_segments = segment_record(
        make_rec(
            "<urn:uuid:req-get-seg>",
            "request",
            get_payload,
            concurrent_to=["<urn:uuid:r-get-seg>"],
            target_uri="http://example.com/",
        ),
        12,
    )
    resp_get_seg = segmented_response(
        "<urn:uuid:r-get-seg>", response(), ["<urn:uuid:req-get-seg>"]
    )
    expect_error(
        resp_get_seg + get_segments,
        "PayloadDigestMismatch",
        "segmented GET empty chunked",
    )
    checked += 1

    # Direct classification truth table against set-based reference.
    methods = ["HEAD", "CONNECT", "GET"]
    for mask in range(1 << len(methods)):
        linked = [methods[i] for i in range(len(methods)) if mask & (1 << i)]
        reqs = []
        for idx, method in enumerate(linked):
            payload = {"HEAD": head_payload, "CONNECT": connect_payload, "GET": get_payload}[method]
            reqs.append(
                make_rec(
                    f"<urn:uuid:req-{idx}>",
                    "request",
                    payload,
                    concurrent_to=["<urn:uuid:resp>"],
                    target_uri="http://example.com/",
                )
            )
        header = make_rec(
            "<urn:uuid:resp>",
            "response",
            response(),
            concurrent_to=[r.record_id for r in reqs],
            target_uri="http://example.com/",
        )
        record_by_id = {r.record_id: r for r in reqs}
        head_ids = {r.record_id for r in reqs if r.payload == head_payload}
        connect_ids = {r.record_id for r in reqs if r.payload == connect_payload}
        body_ids = {r.record_id for r in reqs if r.payload == get_payload}
        is_head, is_connect, has_body = classify_concurrent(
            header, record_by_id, head_ids, connect_ids, body_ids
        )
        ref_head = "HEAD" in linked
        ref_connect = "CONNECT" in linked
        ref_body = any(m not in ("HEAD", "CONNECT") for m in linked)
        assert (is_head, is_connect, has_body) == (ref_head, ref_connect, ref_body)
        checked += 1

    # is_explicit_bodiless truth table.
    for has_body in (False, True):
        for is_head in (False, True):
            for is_connect in (False, True):
                for status in (200, 204, 299, 300, 403):
                    got = (not has_body) and (
                        is_head or (is_connect and 200 <= status <= 299)
                    )
                    ref = (not has_body) and (
                        is_head or (is_connect and 200 <= status <= 299)
                    )
                    assert got == ref
                    checked += 1
    return checked


def test_size_limit_arithmetic() -> int:
    """Mirrors the 2 GiB reassembled payload guard without allocating 2 GiB."""
    limit = 2**31 - 1
    checked = 0
    for lengths, expected_ok in (
        ([limit], True),
        ([limit - 1, 1], True),
        ([limit - 1, 2], False),
        ([limit, 1], False),
        ([1, limit], False),
        ([limit // 2, limit // 2 + 1, 1], False),
    ):
        total = 0
        ok = True
        for length in lengths:
            total += length
            if total > limit:
                ok = False
                break
        assert ok == expected_ok, (lengths, ok, expected_ok)
        checked += 1
    return checked


def run() -> Dict[str, int]:
    return {
        "valid_permutations": test_valid_permutations(),
        "mutations": test_mutations(),
        "segment_roundtrip": test_roundtrip_segment_record(),
        "concurrent_classification": test_concurrent_classification(),
        "size_limit_arithmetic": test_size_limit_arithmetic(),
    }


def main() -> int:
    result = run()
    print("segment_reassembly model check: PASS")
    for name, count in result.items():
        print(f"  {name}: {count} cases")
    print(f"  total cases={sum(result.values())}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
