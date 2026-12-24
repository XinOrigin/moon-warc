"""Models for codec/reader.mbt, codec/writer.mbt, and gzip member limit formulas."""

from __future__ import annotations

import gzip as _gzip
import hashlib

from checklib import Harness, eq, main_exit, require, rng, z3_prove_unsat
from digest_model import base32_encode
from header_model import parse_content_length, parse_header, serialize_header

I64_MAX = 9223372036854775807
I32_MAX = 2147483647


def build_resource(record_id: str, date: str, target_uri: str, content_type: str, payload: bytes) -> dict:
    fields = [
        ("WARC-Type", "resource"),
        ("WARC-Record-ID", record_id),
        ("WARC-Date", date),
        ("WARC-Target-URI", target_uri),
        ("Content-Type", content_type),
        ("Content-Length", str(len(payload))),
        ("WARC-Block-Digest", "sha256:" + base32_encode(hashlib.sha256(payload).digest())),
    ]
    return {"version": "WARC/1.1", "fields": fields, "payload": payload}


def encode_record(rec: dict) -> bytes:
    hdr_bytes = serialize_header(rec["version"], rec["fields"])
    return hdr_bytes + rec["payload"] + b"\r\n\r\n"


def encode_all(records: list[dict]) -> bytes:
    return b"".join(encode_record(r) for r in records)


def trailing_prefix(raw: bytes, start: int, end: int) -> int:
    rem = end - start
    if rem >= 3 and raw[end - 3 : end] == b"\r\n\r":
        return 3
    if rem >= 2 and raw[end - 2 : end] == b"\r\n":
        return 2
    if rem >= 1 and raw[end - 1 : end] == b"\r":
        return 1
    return 0


def find_crlfcrlf_view(raw: bytes, start: int, total_len: int, max_header: int):
    limit = total_len - 3
    i = start
    while i < limit:
        if max_header >= 0 and i - start > max_header:
            return ("Err", ("LimitExceeded", "WARC header exceeds max_header_bytes"))
        if raw[i : i + 4] == b"\r\n\r\n":
            return ("Ok", i)
        i += 1
    return ("Ok", None)


def scan_all(raw: bytes, limits: dict | None = None):
    limits = limits or {"max_header_bytes": 65536, "max_payload_bytes": 67108864}
    max_header = limits["max_header_bytes"]
    max_payload = limits["max_payload_bytes"]
    total_len = len(raw)
    pos = 0
    consumed = 0
    records = []
    while pos < total_len:
        res, end_idx = find_crlfcrlf_view(raw, pos, total_len, max_header)
        if res == "Err":
            return ("Err", end_idx)
        if end_idx is None:
            rem = total_len - pos
            committed = rem - trailing_prefix(raw, pos, total_len)
            if max_header >= 0 and committed > max_header:
                return ("Err", ("LimitExceeded", "WARC header exceeds max_header_bytes"))
            return ("Err", ("UnexpectedEof", "trailing bytes of incomplete WARC header at EOF"))
        hdr_body_len = end_idx - pos
        if max_header >= 0 and hdr_body_len > max_header:
            return ("Err", ("LimitExceeded", "WARC header exceeds max_header_bytes"))
        hdr_len = hdr_body_len + 4
        rec_offset = consumed
        parsed = parse_header(raw[pos:end_idx])
        if isinstance(parsed, str):
            return ("Err", ("HeaderError", parsed))
        version, fields = parsed
        cl_res, content_len = parse_content_length(fields)
        if cl_res != "Ok":
            return ("Err", ("HeaderError", cl_res))
        if max_payload >= 0 and content_len > max_payload:
            return ("Err", ("LimitExceeded", "WARC Content-Length exceeds max_payload_bytes"))
        if content_len > I32_MAX:
            return ("Err", ("LimitExceeded", "WARC payload exceeds single-record buffer capacity"))
        payload_start = end_idx + 4
        avail_after_hdr = total_len - payload_start
        if avail_after_hdr < content_len:
            return ("Err", ("UnexpectedEof", "truncated WARC payload at EOF"))
        sep_start = payload_start + content_len
        avail_after_payload = total_len - sep_start
        if avail_after_payload < 4:
            return ("Err", ("UnexpectedEof", "missing trailing CRLFCRLF record separator at EOF"))
        if raw[sep_start : sep_start + 4] != b"\r\n\r\n":
            return ("Err", ("InvalidTrailingSeparator", "expected CRLFCRLF after WARC payload"))
        total_rec_len = hdr_len + content_len + 4
        next_consumed = consumed + total_rec_len
        payload = raw[payload_start:sep_start]
        records.append(
            {
                "version": version,
                "fields": fields,
                "payload": payload,
                "offset": rec_offset,
                "record_length": total_rec_len,
            }
        )
        pos = sep_start + 4
        consumed = next_consumed
    return ("Ok", records)


def parse_all(raw: bytes, limits: dict | None = None):
    return scan_all(raw, limits)


class WarcReader:
    def __init__(self, limits: dict | None = None):
        self.limits = limits or {"max_header_bytes": 65536, "max_payload_bytes": 67108864}
        self.buf = bytearray()
        self.cursor = 0
        self.total_consumed = 0
        self.state = ("SeekHeader",)
        self.sticky_err = None

    def available(self) -> int:
        return len(self.buf) - self.cursor

    def feed(self, chunk: bytes) -> None:
        if self.sticky_err is not None:
            return
        if not chunk:
            return
        self.buf.extend(chunk)

    def _latch(self, err):
        self.sticky_err = err
        return ("Err", err)

    def _find(self):
        max_header = self.limits["max_header_bytes"]
        limit = len(self.buf) - 3
        i = self.cursor
        while i < limit:
            if max_header >= 0 and i - self.cursor > max_header:
                return None
            if self.buf[i : i + 4] == b"\r\n\r\n":
                return i
            i += 1
        return None

    def next_record(self):
        if self.sticky_err is not None:
            return ("Err", self.sticky_err)
        while True:
            state = self.state
            if state[0] == "SeekHeader":
                if self.available() == 0:
                    return ("Ok", None)
                end_idx = self._find()
                max_header = self.limits["max_header_bytes"]
                if end_idx is None:
                    committed = self.available() - trailing_prefix(self.buf, self.cursor, len(self.buf))
                    if max_header >= 0 and committed > max_header:
                        return self._latch(("LimitExceeded", "WARC header exceeds max_header_bytes"))
                    return ("Ok", None)
                hdr_body_len = end_idx - self.cursor
                if max_header >= 0 and hdr_body_len > max_header:
                    return self._latch(("LimitExceeded", "WARC header exceeds max_header_bytes"))
                hdr_bytes = bytes(self.buf[self.cursor:end_idx])
                hdr_len = hdr_body_len + 4
                rec_offset = self.total_consumed
                parsed = parse_header(hdr_bytes)
                if isinstance(parsed, str):
                    return self._latch(("HeaderError", parsed))
                version, fields = parsed
                cl_res, content_len = parse_content_length(fields)
                if cl_res != "Ok":
                    return self._latch(("HeaderError", cl_res))
                if self.limits["max_payload_bytes"] >= 0 and content_len > self.limits["max_payload_bytes"]:
                    return self._latch(("LimitExceeded", "WARC Content-Length exceeds max_payload_bytes"))
                if content_len > I32_MAX:
                    return self._latch(("LimitExceeded", "WARC payload exceeds single-record buffer capacity"))
                self.cursor = end_idx + 4
                self.total_consumed = self.total_consumed + hdr_len
                self.state = ("ReadPayload", version, fields, content_len, rec_offset, hdr_len)
            elif state[0] == "ReadPayload":
                _, version, fields, content_len, rec_offset, hdr_len = state
                if self.available() < content_len:
                    return ("Ok", None)
                body_plus_hdr = hdr_len + content_len
                self.total_consumed = self.total_consumed + content_len
                payload = bytes(self.buf[self.cursor : self.cursor + content_len])
                self.cursor += content_len
                self.state = ("ReadTrailingCrlf", version, fields, payload, rec_offset, body_plus_hdr)
            else:
                _, version, fields, payload, rec_offset, body_plus_hdr = state
                if self.available() < 4:
                    return ("Ok", None)
                if bytes(self.buf[self.cursor : self.cursor + 4]) != b"\r\n\r\n":
                    return self._latch(("InvalidTrailingSeparator", "expected CRLFCRLF after WARC payload"))
                total_rec_len = body_plus_hdr + 4
                self.total_consumed = self.total_consumed + 4
                self.cursor += 4
                self.state = ("SeekHeader",)
                return (
                    "Ok",
                    {
                        "version": version,
                        "fields": fields,
                        "payload": payload,
                        "offset": rec_offset,
                        "record_length": total_rec_len,
                    },
                )

    def finish(self):
        if self.sticky_err is not None:
            return ("Err", self.sticky_err)
        state = self.state
        if state[0] == "SeekHeader":
            if self.available() == 0:
                return ("Ok", None)
            end_idx = self._find()
            max_header = self.limits["max_header_bytes"]
            if end_idx is not None:
                hdr_body_len = end_idx - self.cursor
                if max_header >= 0 and hdr_body_len > max_header:
                    return self._latch(("LimitExceeded", "WARC header exceeds max_header_bytes"))
                parsed = parse_header(bytes(self.buf[self.cursor:end_idx]))
                if isinstance(parsed, str):
                    return self._latch(("HeaderError", parsed))
                cl_res, content_len = parse_content_length(parsed[1])
                if cl_res != "Ok":
                    return self._latch(("HeaderError", cl_res))
                if self.limits["max_payload_bytes"] >= 0 and content_len > self.limits["max_payload_bytes"]:
                    return self._latch(("LimitExceeded", "WARC Content-Length exceeds max_payload_bytes"))
                if content_len > I32_MAX:
                    return self._latch(("LimitExceeded", "WARC payload exceeds single-record buffer capacity"))
                return ("Err", ("UnexpectedEof", "unconsumed or incomplete WARC record remaining at EOF"))
            committed = self.available() - trailing_prefix(self.buf, self.cursor, len(self.buf))
            if max_header >= 0 and committed > max_header:
                return self._latch(("LimitExceeded", "WARC header exceeds max_header_bytes"))
            return ("Err", ("UnexpectedEof", "trailing bytes of incomplete WARC header at EOF"))
        if state[0] == "ReadPayload":
            _, version, fields, expected, rec_offset, hdr_len = state
            avail = self.available()
            if avail < expected:
                return ("Err", ("UnexpectedEof", "truncated WARC payload at EOF"))
            if avail - expected < 4:
                return ("Err", ("UnexpectedEof", "missing trailing CRLFCRLF record separator at EOF"))
            sep = self.cursor + expected
            if bytes(self.buf[sep : sep + 4]) != b"\r\n\r\n":
                return self._latch(("InvalidTrailingSeparator", "expected CRLFCRLF after WARC payload"))
            return ("Err", ("UnexpectedEof", "unconsumed or incomplete WARC record remaining at EOF"))
        _, version, fields, payload, rec_offset, body_plus_hdr = state
        avail = self.available()
        if avail < 4:
            return ("Err", ("UnexpectedEof", "missing trailing CRLFCRLF record separator at EOF"))
        if bytes(self.buf[self.cursor : self.cursor + 4]) != b"\r\n\r\n":
            return self._latch(("InvalidTrailingSeparator", "expected CRLFCRLF after WARC payload"))
        return ("Err", ("UnexpectedEof", "unconsumed or incomplete WARC record remaining at EOF"))


def max_member_output_i64_for_limits(limits: dict) -> int:
    if limits["max_header_bytes"] >= 0 and limits["max_payload_bytes"] >= 0:
        return limits["max_header_bytes"] + limits["max_payload_bytes"] + 1024
    return -1


def max_member_output_for_limits(limits: dict) -> int:
    cap = max_member_output_i64_for_limits(limits)
    if cap < 0:
        return -1
    if cap > I32_MAX:
        return I32_MAX
    return cap


def max_compressed_member_for_limits(limits: dict) -> int:
    if limits["max_header_bytes"] >= 0 and limits["max_payload_bytes"] >= 0:
        max_out = max_member_output_i64_for_limits(limits)
        hdr_slack = limits["max_header_bytes"] if limits["max_header_bytes"] > 4096 else 4096
        return max_out + max_out // 1024 + hdr_slack
    return -1


def model_parse_all_gz(gz_member: bytes, limits: dict):
    """Model scan_all_gz's member-output/compressed caps around a valid gzip member."""
    max_out = max_member_output_for_limits(limits)
    max_comp = max_compressed_member_for_limits(limits)
    if max_comp >= 0 and len(gz_member) > max_comp:
        return ("Err", ("LimitExceeded", "compressed member limit"))
    plain = _gzip.decompress(gz_member)
    if max_out >= 0 and len(plain) > max_out:
        return ("Err", ("LimitExceeded", "decompressed stream exceeds max_output_bytes limit"))
    return scan_all(plain, limits)


def check_scan_all_and_limits() -> None:
    records = [
        build_resource("<urn:uuid:a>", "2026-12-24T00:00:00Z", "https://example.org/a", "text/plain", b"hello"),
        build_resource("<urn:uuid:b>", "2026-12-24T00:00:01Z", "https://example.org/b", "application/octet-stream", b""),
        build_resource("<urn:uuid:c>", "2026-12-24T00:00:02Z", "https://example.org/c", "text/plain", bytes(range(256))),
    ]
    wire = encode_all(records)
    res, parsed = scan_all(wire)
    require(res == "Ok", f"scan_all failed: {parsed}")
    eq(len(parsed), 3, "record count")
    offset = 0
    for orig, got in zip(records, parsed):
        eq(got["payload"], orig["payload"], "payload")
        eq(got["offset"], offset, "offset")
        hdr_body_len = len(serialize_header(orig["version"], orig["fields"])) - 4
        eq(got["record_length"], hdr_body_len + len(orig["payload"]) + 8, "record_length")
        offset += got["record_length"]
    eq(offset, len(wire), "total length")
    eq(scan_all(b""), ("Ok", []), "empty archive")
    eq(parse_all(wire), scan_all(wire), "parse_all parity")
    # limits exact boundaries
    hdr_body_len = len(serialize_header(records[0]["version"], records[0]["fields"])) - 4
    payload_len = len(records[0]["payload"])
    one = encode_record(records[0])
    eq(scan_all(one, {"max_header_bytes": hdr_body_len, "max_payload_bytes": payload_len})[0], "Ok", "exact limits")
    require(scan_all(one, {"max_header_bytes": hdr_body_len - 1, "max_payload_bytes": payload_len})[1][0] == "LimitExceeded", "header limit-1")
    require(scan_all(one, {"max_header_bytes": hdr_body_len, "max_payload_bytes": payload_len - 1})[1][0] == "LimitExceeded", "payload limit-1")
    eq(scan_all(one, {"max_header_bytes": -1, "max_payload_bytes": -1})[0], "Ok", "negative unlimited")
    eq(scan_all(b"\r\n\r\n", {"max_header_bytes": 0, "max_payload_bytes": 0})[1][0], "HeaderError", "zero header limit empty header")
    zero_payload = build_resource("<urn:uuid:z>", "2026-12-24T00:00:00Z", "https://example.org/z", "text/plain", b"")
    zero_wire = encode_record(zero_payload)
    zero_hdr = len(serialize_header(zero_payload["version"], zero_payload["fields"])) - 4
    eq(scan_all(zero_wire, {"max_header_bytes": -1, "max_payload_bytes": 0})[0], "Ok", "zero payload limit")
    # malformed / truncated
    require(scan_all(b"WARC/1.1\r\nContent-Length: 0\r\n\r\n")[1][0] == "UnexpectedEof", "missing trailing separator")
    require(scan_all(b"WARC/1.1\r\nContent-Length: 5\r\n\r\nhello")[1][0] == "UnexpectedEof", "missing trailing separator after payload")
    require(scan_all(b"WARC/1.1\r\nContent-Length: 5\r\n\r\nhel")[1][0] == "UnexpectedEof", "truncated payload")
    require(scan_all(b"WARC/1.1\r\nContent-Length: 5\r\n\r\nhelloXXXX")[1][0] == "InvalidTrailingSeparator", "bad separator")
    require(scan_all(b"WARC/1.1\r\nContent-Length: 5\r\n\r\nhello\r\n\r\nX")[1][0] == "UnexpectedEof", "trailing incomplete header")
    require(scan_all(b"WARC/1.1\r\nContent-Length: 5\r\n\r\nhello\r\n\r\nWARC/1.1\r\nContent-Length: 0\r\n\r\n")[1][0] == "UnexpectedEof", "trailing complete record missing sep")
    require(scan_all(b"WARC/1.1\r\nContent-Length: 5\r\nContent-Length: 5\r\n\r\nhello\r\n\r\n")[1][0] == "HeaderError", "duplicate CL")
    require(scan_all(b"WARC/1.1\r\n\r\n")[1][0] == "HeaderError", "missing CL")
    require(scan_all(b"WARC/1.1\r\nContent-Length: -1\r\n\r\n")[1][0] == "HeaderError", "negative CL")
    require(scan_all(b"WARC/1.1\r\nContent-Length: 2147483648\r\n\r\n")[1][0] == "LimitExceeded", "2GiB CL limit")
    require(scan_all(b"WARC/1.1\r\nContent-Length: 0\r\n\r\n\r\n\r\n")[0] == "Ok", "zero payload record")
    # trailing CRLF prefix handling at EOF
    require(scan_all(b"WARC/1.1\r\nContent-Length: 0\r\n\r\n\r\n\r")[1][0] == "UnexpectedEof", "trailing CR prefix")
    require(scan_all(b"WARC/1.1\r\nContent-Length: 0\r\n\r\n\r\n")[1][0] == "UnexpectedEof", "trailing CRLF prefix")


def check_warc_reader_chunk_invariance() -> None:
    records = [
        build_resource("<urn:uuid:a>", "2026-12-24T00:00:00Z", "https://example.org/a", "text/plain", b"hello"),
        build_resource("<urn:uuid:b>", "2026-12-24T00:00:01Z", "https://example.org/b", "application/octet-stream", b""),
        build_resource("<urn:uuid:c>", "2026-12-24T00:00:02Z", "https://example.org/c", "text/plain", bytes(range(256))),
    ]
    wire = encode_all(records)
    expected = scan_all(wire)[1]
    chunkings = [[len(wire)], [1] * len(wire)]
    r = rng(0x5EED)
    for _ in range(20):
        sizes = []
        left = len(wire)
        while left > 0:
            n = min(left, r.randint(1, 17))
            sizes.append(n)
            left -= n
        chunkings.append(sizes)
    for sizes in chunkings:
        reader = WarcReader()
        got = []
        pos = 0
        for n in sizes:
            reader.feed(wire[pos : pos + n])
            pos += n
            while True:
                res, rec = reader.next_record()
                require(res == "Ok", f"reader error: {rec}")
                if rec is None:
                    break
                got.append(rec)
        eq(got, expected, f"chunk invariance {sizes[:5]}...")
        eq(reader.total_consumed, len(wire), "bytes consumed")
        eq(reader.finish(), ("Ok", None), "finish clean")
    # limits parity
    hdr_body_len = len(serialize_header(records[0]["version"], records[0]["fields"])) - 4
    payload_len = len(records[0]["payload"])
    one = encode_record(records[0])
    for limits, expected_kind in [
        ({"max_header_bytes": hdr_body_len, "max_payload_bytes": payload_len}, "Ok"),
        ({"max_header_bytes": hdr_body_len - 1, "max_payload_bytes": payload_len}, "LimitExceeded"),
        ({"max_header_bytes": hdr_body_len, "max_payload_bytes": payload_len - 1}, "LimitExceeded"),
        ({"max_header_bytes": -1, "max_payload_bytes": -1}, "Ok"),
    ]:
        reader = WarcReader(limits)
        reader.feed(one)
        res, rec = reader.next_record()
        if expected_kind == "Ok":
            require(res == "Ok" and rec is not None, f"reader limits {limits}: {rec}")
            eq(reader.finish(), ("Ok", None), "reader finish after record")
        else:
            require(res == "Err" and rec[0] == expected_kind, f"reader limits {limits}: {rec}")
    # sticky error ignores later feeds
    bad = WarcReader()
    bad.feed(b"WARC/1.1\r\nContent-Length: 5\r\n\r\nhelloXXXX")
    res, err = bad.next_record()
    require(res == "Err" and err[0] == "InvalidTrailingSeparator", "bad separator error")
    before = bytes(bad.buf)
    bad.feed(b"more")
    eq(bytes(bad.buf), before, "feed after sticky error ignored")
    # finish detects unconsumed complete record and truncated/invalid tails
    reader = WarcReader()
    reader.feed(one)
    eq(reader.finish()[0], "Err", "finish unconsumed complete record")
    reader = WarcReader()
    reader.feed(one[:-1])
    eq(reader.finish()[0], "Err", "finish truncated record")
    reader = WarcReader()
    reader.feed(b"WARC/1.1\r\nContent-Length: 0\r\n\r\nXXXX")
    eq(reader.finish()[0], "Err", "finish invalid separator")
    # 2GiB content-length limit
    reader = WarcReader()
    reader.feed(b"WARC/1.1\r\nContent-Length: 2147483648\r\n\r\n")
    res, err = reader.next_record()
    require(res == "Err" and err[0] == "LimitExceeded", "reader 2GiB limit")


def check_gzip_member_counterexample(h: Harness) -> None:
    recs = [
        build_resource(
            f"<urn:uuid:multi-{i}>",
            "2026-12-04T00:02:01Z",
            f"https://example.org/m{i}.txt",
            "text/plain",
            b"A" * 100,
        )
        for i in range(6)
    ]
    wire = encode_all(recs)
    rec0 = encode_record(recs[0])
    hdr_block_len = len(rec0) - 100 - 4
    hdr_body_len = hdr_block_len - 4
    eq(hdr_block_len, 278, "probe header block length")
    eq(hdr_body_len, 274, "header body length")
    eq(len(wire), 2292, "probe total plain length")
    limits = {"max_header_bytes": hdr_block_len + 10, "max_payload_bytes": 100}
    max_out = max_member_output_i64_for_limits(limits)
    eq(max_out, 1412, "probe max_out")
    res_plain, plain_recs = scan_all(wire, limits)
    require(res_plain == "Ok" and len(plain_recs) == 6, f"plain parse failed: {plain_recs}")
    gz = _gzip.compress(wire, mtime=0, compresslevel=6)
    res_gz, gz_err = model_parse_all_gz(gz, limits)
    require(res_gz == "Err" and gz_err[0] == "LimitExceeded", f"model gz parse: {res_gz} {gz_err}")
    h.counterexample(
        "codec-multi-record-gzip-member-output-cap",
        input_desc="6 resource records (header block 278B, payload 100B, total plain 2292B) in one gzip member; limits max_header_bytes=288, max_payload_bytes=100",
        actual=f"parse_all_gz => Err(LimitExceeded: decompressed stream exceeds max_output_bytes limit); max_member_output={max_out} < 2292; parse_all => Ok(6)",
        expected="parse_all_gz accepts the member because every record satisfies max_header_bytes=288 and max_payload_bytes=100",
        invariant="gzip member output cap must account for multiple records per member, not max_header_bytes + max_payload_bytes + 1024",
        severity="high",
        source="codec/reader.mbt max_member_output_i64_for_limits / scan_all_gz / WarcGzReader",
        evidence="HDR_LEN=278 TOTAL_PLAIN=2292 MAX_OUT=1412 PARSE_GZ_ERR LimitExceeded(\"decompressed stream exceeds max_output_bytes limit\") PARSE_PLAIN_OK count=6",
    )


def check_z3_limits() -> None:
    # checked_add_i64 guard equivalence for non-negative operands
    smt_add = """
(set-logic QF_LIA)
(declare-const a Int)
(declare-const b Int)
(assert (and (>= a 0) (>= b 0)))
(assert (not (= (> a (- 9223372036854775807 b)) (> (+ a b) 9223372036854775807))))
(check-sat)
"""
    z3_prove_unsat(smt_add)
    # Worst-case stored-block DEFLATE expansion + gzip header/trailer fits the
    # max_compressed_member_for_limits formula for all U,H >= 0.
    smt_comp = """
(set-logic QF_LIA)
(declare-const U Int)
(declare-const H Int)
(assert (and (>= U 0) (>= H 0)))
(assert (not (<= (+ (* 5 (+ (div (+ U 65534) 65535) 1)) 18)
                (+ (div U 1024) (ite (> H 4096) H 4096)))))
(check-sat)
"""
    z3_prove_unsat(smt_comp)


def check_mixed_negative_limits_note() -> None:
    limits = {"max_header_bytes": -1, "max_payload_bytes": 64}
    eq(max_member_output_i64_for_limits(limits), -1, "mixed negative max_out")
    eq(max_compressed_member_for_limits(limits), -1, "mixed negative max_comp")
    recs = [
        build_resource(
            f"<urn:uuid:neg-{i}>",
            "2026-12-04T00:02:01Z",
            f"https://example.org/n{i}.txt",
            "text/plain",
            b"A" * 10,
        )
        for i in range(20)
    ]
    wire = encode_all(recs)
    gz = _gzip.compress(wire, mtime=0, compresslevel=6)
    res, parsed = model_parse_all_gz(gz, limits)
    require(res == "Ok" and len(parsed) == 20, f"mixed negative model: {res} {parsed}")
    print(
        "NOTE mixed-negative-limits: max_header_bytes=-1, max_payload_bytes=64 => "
        f"max_member_output=-1, max_compressed=-1; {len(wire)}B plain / {len(gz)}B gz accepted as 20 records"
    )


def main() -> None:
    h = Harness("codec/gzip-member invariants")
    h.check("scan_all/parse_all roundtrip, offsets, limits, malformed matrix", check_scan_all_and_limits)
    h.check("WarcReader chunk invariance + limits + finish/sticky errors", check_warc_reader_chunk_invariance)
    h.check("multi-record gzip member output cap counterexample", lambda: check_gzip_member_counterexample(h))
    h.check("z3 checked_add_i64 + compressed-member formula proofs", check_z3_limits)
    h.check("mixed negative ReaderLimits resource-limit note", check_mixed_negative_limits_note)
    main_exit(h)


if __name__ == "__main__":
    main()
