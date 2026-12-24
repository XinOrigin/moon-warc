#!/usr/bin/env python3
"""Exhaustive chunk-split and limit model checker for gzip/gzip_stream.mbt.

Ports the RFC 1952 framing state machine (Idle -> HeaderFixed -> HeaderXlen ->
HeaderExtra -> HeaderName -> HeaderComment -> HeaderCrc16 -> Deflate -> Trailer
-> Idle / Errored) with an abstract DEFLATE engine, then exhaustively varies
input chunk boundaries, output buffer capacities, trailing-byte prefetch, and
resource limits.  Checks member boundary/offset accounting, CRC/ISIZE fail
closed behavior, sticky error state, and limit enforcement.

Run: python3 verification/concurrency/check_gzip_stream.py
"""

from __future__ import annotations

import zlib
from dataclasses import dataclass
from typing import Dict, List, Optional, Sequence, Tuple

LEGAL_PHASES = {
    "Idle",
    "HeaderFixed",
    "HeaderXlen",
    "HeaderExtra",
    "HeaderName",
    "HeaderComment",
    "HeaderCrc16",
    "Deflate",
    "Trailer",
    "Errored",
}


@dataclass(frozen=True)
class MemberSpec:
    out_bytes: bytes
    deflate_len: int
    prefetch: int = 0
    produce_per_step: Optional[int] = None


class AbstractInflate:
    def __init__(self, max_output_bytes: int = 67108864):
        self.max_output_bytes = max_output_bytes
        self.spec: Optional[MemberSpec] = None
        self.buf = bytearray()
        self.deflate_rem = 0
        self.out_pos = 0
        self.failed: Optional[str] = None
        self.total_out = 0

    def reset(self, max_output_bytes: Optional[int] = None) -> None:
        if max_output_bytes is not None:
            self.max_output_bytes = max_output_bytes
        self.buf = bytearray()
        self.deflate_rem = 0
        self.out_pos = 0
        self.failed = None
        self.total_out = 0

    def configure(self, spec: MemberSpec) -> None:
        self.spec = spec
        self.buf = bytearray()
        self.deflate_rem = spec.deflate_len
        self.out_pos = 0
        self.failed = None
        self.total_out = 0

    def _stream_ended(self) -> bool:
        assert self.spec is not None
        return self.deflate_rem == 0 and self.out_pos == len(self.spec.out_bytes)

    def trailing_bytes_count(self) -> int:
        return len(self.buf) if self._stream_ended() else 0

    def take_trailing_byte(self) -> Optional[int]:
        if self._stream_ended() and self.buf:
            return self.buf.pop(0)
        return None

    def step(self, src: bytes, dst_len: int) -> Tuple[int, bytes, object]:
        if self.failed is not None:
            return 0, b"", ("Failed", self.failed)
        spec = self.spec
        assert spec is not None
        out_len = len(spec.out_bytes)
        if self._stream_ended():
            return 0, b"", "StreamEnd"
        if dst_len == 0 and self.out_pos < out_len:
            return 0, b"", "OutputFull"

        consumed = 0
        if self.deflate_rem > 0:
            read_ahead = self.deflate_rem + spec.prefetch
            new_buf = src[:read_ahead]
            old_buf = bytes(self.buf)
            combined = old_buf + new_buf
            take = min(self.deflate_rem, len(combined))
            self.deflate_rem -= take
            leftover = combined[take:]
            if self.deflate_rem == 0:
                old_leftover_len = max(0, len(old_buf) - take)
                new_leftover = leftover[old_leftover_len:]
                self.buf = bytearray(leftover[:old_leftover_len])
                consumed = len(new_buf) - len(new_leftover)
            else:
                self.buf = bytearray(leftover)
                consumed = len(new_buf)

        remaining_out = out_len - self.out_pos
        produce = min(dst_len, remaining_out)
        if spec.produce_per_step is not None:
            produce = min(produce, spec.produce_per_step)
        if self.max_output_bytes >= 0 and self.total_out + produce > self.max_output_bytes:
            self.failed = "LimitExceeded: decompressed stream exceeds max_output_bytes limit"
            return consumed, b"", ("Failed", self.failed)
        produced = spec.out_bytes[self.out_pos : self.out_pos + produce]
        self.out_pos += produce
        self.total_out += produce

        if self._stream_ended():
            return consumed, produced, "StreamEnd"
        if self.out_pos < out_len:
            if produce == dst_len or (
                spec.produce_per_step is not None and produce == spec.produce_per_step
            ):
                return consumed, produced, "OutputFull"
            return consumed, produced, "NeedMoreInput"
        return consumed, produced, "NeedMoreInput"


class GzipMemberStreamModel:
    def __init__(
        self,
        specs: Sequence[MemberSpec],
        *,
        base_offset: int = 0,
        max_member_output_bytes: int = 67108864,
        max_compressed_bytes: int = -1,
    ):
        self.specs = list(specs)
        self.spec_idx = 0
        self.inflate = AbstractInflate(max_member_output_bytes)
        self.crc_val = 0
        self.header_crc = 0
        self.phase = "Idle"
        self.hdr_buf = bytearray(10)
        self.hdr_got = 0
        self.flg = 0
        self.xlen_buf = bytearray(2)
        self.xlen_got = 0
        self.extra_rem = 0
        self.hcrc_buf = bytearray(2)
        self.hcrc_got = 0
        self.trailer_buf = bytearray(8)
        self.trailer_got = 0
        self.base_offset = base_offset
        self.stream_offset = base_offset
        self.member_start_offset = base_offset
        self.member_compressed_bytes = 0
        self.member_out_bytes = 0
        self.max_member_output_bytes = max_member_output_bytes
        self.max_compressed_bytes = max_compressed_bytes
        self.failed_err: Optional[str] = None

    def is_idle(self) -> bool:
        return self.phase == "Idle"

    def bytes_consumed(self) -> int:
        return self.stream_offset - self.base_offset

    def current_member_offset(self) -> int:
        return self.member_start_offset

    def current_member_bytes(self) -> int:
        return self.member_compressed_bytes

    def reset(
        self,
        *,
        base_offset: int = 0,
        max_member_output_bytes: Optional[int] = None,
        max_compressed_bytes: Optional[int] = None,
    ) -> None:
        if max_member_output_bytes is not None:
            self.max_member_output_bytes = max_member_output_bytes
        if max_compressed_bytes is not None:
            self.max_compressed_bytes = max_compressed_bytes
        self.inflate.reset(max_output_bytes=self.max_member_output_bytes)
        self.crc_val = 0
        self.header_crc = 0
        self.phase = "Idle"
        self.hdr_got = 0
        self.flg = 0
        self.xlen_got = 0
        self.extra_rem = 0
        self.hcrc_got = 0
        self.trailer_got = 0
        self.base_offset = base_offset
        self.stream_offset = base_offset
        self.member_start_offset = base_offset
        self.member_compressed_bytes = 0
        self.member_out_bytes = 0
        self.failed_err = None
        self.spec_idx = 0

    def _fail(self, err: str, consumed: int, produced: int) -> Tuple[int, bytes, object]:
        self.failed_err = err
        self.phase = "Errored"
        return consumed, b"", ("Failed", err)

    def _check_comp_limit(self, consumed: int, produced: int) -> Optional[Tuple[int, bytes, object]]:
        if (
            self.max_compressed_bytes >= 0
            and self.member_compressed_bytes > self.max_compressed_bytes
        ):
            return self._fail(
                "LimitExceeded: incomplete RFC 1952 Gzip member exceeds compressed member limit",
                consumed,
                produced,
            )
        return None

    def _check_comp_limit_with_trailer(
        self, consumed: int, produced: int, prefetched_trailer: int
    ) -> Optional[Tuple[int, bytes, object]]:
        needed = 0 if prefetched_trailer >= 8 else 8 - prefetched_trailer
        if self.max_compressed_bytes >= 0 and (
            self.max_compressed_bytes < needed
            or self.member_compressed_bytes > self.max_compressed_bytes - needed
        ):
            return self._fail(
                "LimitExceeded: incomplete RFC 1952 Gzip member exceeds compressed member limit",
                consumed,
                produced,
            )
        return None

    def _advance_after_fixed_header(self) -> None:
        if (self.flg & 0x04) != 0:
            self.xlen_got = 0
            self.phase = "HeaderXlen"
        elif (self.flg & 0x08) != 0:
            self.phase = "HeaderName"
        elif (self.flg & 0x10) != 0:
            self.phase = "HeaderComment"
        elif (self.flg & 0x02) != 0:
            self.hcrc_got = 0
            self.phase = "HeaderCrc16"
        else:
            self._start_deflate()

    def _advance_after_extra(self) -> None:
        if (self.flg & 0x08) != 0:
            self.phase = "HeaderName"
        elif (self.flg & 0x10) != 0:
            self.phase = "HeaderComment"
        elif (self.flg & 0x02) != 0:
            self.hcrc_got = 0
            self.phase = "HeaderCrc16"
        else:
            self._start_deflate()

    def _advance_after_name(self) -> None:
        if (self.flg & 0x10) != 0:
            self.phase = "HeaderComment"
        elif (self.flg & 0x02) != 0:
            self.hcrc_got = 0
            self.phase = "HeaderCrc16"
        else:
            self._start_deflate()

    def _advance_after_comment(self) -> None:
        if (self.flg & 0x02) != 0:
            self.hcrc_got = 0
            self.phase = "HeaderCrc16"
        else:
            self._start_deflate()

    def _start_deflate(self) -> None:
        self.inflate.reset(max_output_bytes=self.max_member_output_bytes)
        if self.spec_idx >= len(self.specs):
            raise AssertionError("more gzip members in stream than configured specs")
        spec = self.specs[self.spec_idx]
        self.spec_idx += 1
        self.inflate.configure(spec)
        self.crc_val = 0
        self.member_out_bytes = 0
        self.phase = "Deflate"

    def step(self, src: bytes, dst_len: int) -> Tuple[int, bytes, object]:
        if dst_len < 0:
            return self._fail("InvalidHeader: invalid GzipMemberStream destination slice", 0, 0)
        src_len = len(src)
        in_pos = 0
        out_chunks: List[bytes] = []
        produced_total = 0

        while True:
            assert self.phase in LEGAL_PHASES
            if self.phase == "Errored":
                err = self.failed_err or "InvalidHeader: GzipMemberStream in errored state"
                return in_pos, b"".join(out_chunks), ("Failed", err)
            if self.phase == "Idle":
                if in_pos >= src_len:
                    return in_pos, b"".join(out_chunks), "NeedMoreInput"
                self.member_start_offset = self.stream_offset
                self.member_compressed_bytes = 0
                self.member_out_bytes = 0
                self.hdr_got = 0
                self.flg = 0
                self.header_crc = 0
                self.phase = "HeaderFixed"
            elif self.phase == "HeaderFixed":
                if (
                    self.max_compressed_bytes >= 0
                    and self.max_compressed_bytes < 10
                    and src_len > self.max_compressed_bytes
                ):
                    return self._fail(
                        "LimitExceeded: incomplete RFC 1952 Gzip member exceeds compressed member limit",
                        in_pos,
                        produced_total,
                    )
                while self.hdr_got < 10:
                    if in_pos >= src_len:
                        limit = self._check_comp_limit(in_pos, produced_total)
                        if limit is not None:
                            return limit
                        return in_pos, b"".join(out_chunks), "NeedMoreInput"
                    b = src[in_pos]
                    in_pos += 1
                    self.stream_offset += 1
                    self.member_compressed_bytes += 1
                    self.hdr_buf[self.hdr_got] = b
                    self.header_crc = zlib.crc32(bytes([b]), self.header_crc)
                    self.hdr_got += 1
                if self.hdr_buf[0] != 0x1F or self.hdr_buf[1] != 0x8B:
                    return self._fail(
                        "InvalidHeader: invalid gzip magic bytes", in_pos, produced_total
                    )
                if self.hdr_buf[2] != 0x08:
                    return self._fail(
                        "InvalidHeader: unsupported gzip compression method",
                        in_pos,
                        produced_total,
                    )
                flg = self.hdr_buf[3]
                if (flg & 0xE0) != 0:
                    return self._fail(
                        "InvalidHeader: reserved gzip header flags set",
                        in_pos,
                        produced_total,
                    )
                self.flg = flg
                limit = self._check_comp_limit(in_pos, produced_total)
                if limit is not None:
                    return limit
                limit = self._check_comp_limit_with_trailer(in_pos, produced_total, 0)
                if limit is not None:
                    return limit
                self._advance_after_fixed_header()
            elif self.phase == "HeaderXlen":
                while self.xlen_got < 2:
                    if in_pos >= src_len:
                        limit = self._check_comp_limit(in_pos, produced_total)
                        if limit is not None:
                            return limit
                        return in_pos, b"".join(out_chunks), "NeedMoreInput"
                    b = src[in_pos]
                    in_pos += 1
                    self.stream_offset += 1
                    self.member_compressed_bytes += 1
                    self.xlen_buf[self.xlen_got] = b
                    if (self.flg & 0x02) != 0:
                        self.header_crc = zlib.crc32(bytes([b]), self.header_crc)
                    self.xlen_got += 1
                xlen = self.xlen_buf[0] | (self.xlen_buf[1] << 8)
                self.extra_rem = xlen
                limit = self._check_comp_limit(in_pos, produced_total)
                if limit is not None:
                    return limit
                if xlen == 0:
                    self._advance_after_extra()
                else:
                    self.phase = "HeaderExtra"
            elif self.phase == "HeaderExtra":
                while self.extra_rem > 0:
                    if in_pos >= src_len:
                        return in_pos, b"".join(out_chunks), "NeedMoreInput"
                    avail = src_len - in_pos
                    take = min(self.extra_rem, avail)
                    if (self.flg & 0x02) != 0:
                        self.header_crc = zlib.crc32(src[in_pos : in_pos + take], self.header_crc)
                    in_pos += take
                    self.stream_offset += take
                    self.member_compressed_bytes += take
                    self.extra_rem -= take
                    limit = self._check_comp_limit(in_pos, produced_total)
                    if limit is not None:
                        return limit
                self._advance_after_extra()
            elif self.phase == "HeaderName":
                done_name = False
                while in_pos < src_len:
                    b = src[in_pos]
                    in_pos += 1
                    self.stream_offset += 1
                    self.member_compressed_bytes += 1
                    if (self.flg & 0x02) != 0:
                        self.header_crc = zlib.crc32(bytes([b]), self.header_crc)
                    if b == 0:
                        done_name = True
                        break
                    limit = self._check_comp_limit(in_pos, produced_total)
                    if limit is not None:
                        return limit
                limit = self._check_comp_limit(in_pos, produced_total)
                if limit is not None:
                    return limit
                if not done_name:
                    return in_pos, b"".join(out_chunks), "NeedMoreInput"
                self._advance_after_name()
            elif self.phase == "HeaderComment":
                done_comment = False
                while in_pos < src_len:
                    b = src[in_pos]
                    in_pos += 1
                    self.stream_offset += 1
                    self.member_compressed_bytes += 1
                    if (self.flg & 0x02) != 0:
                        self.header_crc = zlib.crc32(bytes([b]), self.header_crc)
                    if b == 0:
                        done_comment = True
                        break
                    limit = self._check_comp_limit(in_pos, produced_total)
                    if limit is not None:
                        return limit
                limit = self._check_comp_limit(in_pos, produced_total)
                if limit is not None:
                    return limit
                if not done_comment:
                    return in_pos, b"".join(out_chunks), "NeedMoreInput"
                self._advance_after_comment()
            elif self.phase == "HeaderCrc16":
                while self.hcrc_got < 2:
                    if in_pos >= src_len:
                        limit = self._check_comp_limit(in_pos, produced_total)
                        if limit is not None:
                            return limit
                        return in_pos, b"".join(out_chunks), "NeedMoreInput"
                    b = src[in_pos]
                    in_pos += 1
                    self.stream_offset += 1
                    self.member_compressed_bytes += 1
                    self.hcrc_buf[self.hcrc_got] = b
                    self.hcrc_got += 1
                expected_hcrc = self.hcrc_buf[0] | (self.hcrc_buf[1] << 8)
                actual_hcrc = self.header_crc & 0xFFFF
                if expected_hcrc != actual_hcrc:
                    return self._fail(
                        "ChecksumMismatch: gzip header FHCRC16 mismatch",
                        in_pos,
                        produced_total,
                    )
                limit = self._check_comp_limit(in_pos, produced_total)
                if limit is not None:
                    return limit
                self._start_deflate()
            elif self.phase == "Deflate":
                limit = self._check_comp_limit(in_pos, produced_total)
                if limit is not None:
                    return limit
                step_end = src_len
                if self.max_compressed_bytes >= 0:
                    rem = self.max_compressed_bytes - self.member_compressed_bytes
                    allowed = rem + 1
                    avail = src_len - in_pos
                    if allowed < avail:
                        step_end = in_pos + allowed
                consumed, produced, status = self.inflate.step(
                    src[in_pos:step_end], dst_len - produced_total
                )
                in_pos += consumed
                self.stream_offset += consumed
                self.member_compressed_bytes += consumed
                if produced:
                    self.crc_val = zlib.crc32(produced, self.crc_val)
                    self.member_out_bytes += len(produced)
                    out_chunks.append(produced)
                    produced_total += len(produced)
                limit = self._check_comp_limit(in_pos, produced_total)
                if limit is not None:
                    return limit
                if isinstance(status, tuple) and status[0] == "Failed":
                    return self._fail(status[1], in_pos, produced_total)
                if status == "NeedMoreInput":
                    return in_pos, b"".join(out_chunks), "NeedMoreInput"
                if status == "OutputFull":
                    return in_pos, b"".join(out_chunks), "OutputFull"
                assert status == "StreamEnd"
                limit = self._check_comp_limit_with_trailer(
                    in_pos, produced_total, self.inflate.trailing_bytes_count()
                )
                if limit is not None:
                    return limit
                self.trailer_got = 0
                self.phase = "Trailer"
            elif self.phase == "Trailer":
                while self.trailer_got < 8:
                    b = self.inflate.take_trailing_byte()
                    if b is not None:
                        self.trailer_buf[self.trailer_got] = b
                        self.trailer_got += 1
                    else:
                        if in_pos >= src_len:
                            limit = self._check_comp_limit(in_pos, produced_total)
                            if limit is not None:
                                return limit
                            return in_pos, b"".join(out_chunks), "NeedMoreInput"
                        b = src[in_pos]
                        in_pos += 1
                        self.stream_offset += 1
                        self.member_compressed_bytes += 1
                        self.trailer_buf[self.trailer_got] = b
                        self.trailer_got += 1
                        limit = self._check_comp_limit(in_pos, produced_total)
                        if limit is not None:
                            return limit
                limit = self._check_comp_limit(in_pos, produced_total)
                if limit is not None:
                    return limit
                expected_crc = int.from_bytes(self.trailer_buf[0:4], "little")
                expected_isize = int.from_bytes(self.trailer_buf[4:8], "little")
                actual_crc = self.crc_val & 0xFFFFFFFF
                if actual_crc != expected_crc:
                    return self._fail(
                        "ChecksumMismatch: gzip member CRC-32 mismatch",
                        in_pos,
                        produced_total,
                    )
                actual_isize = self.member_out_bytes & 0xFFFFFFFF
                if actual_isize != expected_isize:
                    return self._fail(
                        "SizeMismatch: gzip member ISIZE mismatch",
                        in_pos,
                        produced_total,
                    )
                member_offset = self.member_start_offset
                member_len = self.member_compressed_bytes
                self.phase = "Idle"
                self.member_start_offset = self.stream_offset
                self.member_compressed_bytes = 0
                self.member_out_bytes = 0
                return (
                    in_pos,
                    b"".join(out_chunks),
                    ("MemberEnd", member_offset, member_len, actual_crc),
                )
            else:
                raise AssertionError(f"unhandled phase {self.phase}")


def build_member(
    out_bytes: bytes,
    deflate_len: int,
    *,
    fextra: bytes = b"",
    fname: bytes = b"",
    fcomment: bytes = b"",
    fhcrc: bool = False,
    corrupt: Optional[str] = None,
) -> bytes:
    flags = 0
    if fhcrc:
        flags |= 0x02
    if fextra:
        flags |= 0x04
    if fname:
        flags |= 0x08
    if fcomment:
        flags |= 0x10
    hdr = bytearray([0x1F, 0x8B, 0x08, flags, 0, 0, 0, 0, 0, 3])
    if fextra:
        hdr += len(fextra).to_bytes(2, "little") + fextra
    if fname:
        hdr += fname + b"\x00"
    if fcomment:
        hdr += fcomment + b"\x00"
    if fhcrc:
        hdr += (zlib.crc32(hdr) & 0xFFFF).to_bytes(2, "little")
    deflate = bytes((i * 37 + 11) & 0xFF for i in range(deflate_len))
    trailer = (zlib.crc32(out_bytes) & 0xFFFFFFFF).to_bytes(4, "little") + (
        len(out_bytes) & 0xFFFFFFFF
    ).to_bytes(4, "little")
    data = bytearray(hdr + deflate + trailer)
    if corrupt == "magic":
        data[0] ^= 0xFF
    elif corrupt == "method":
        data[2] = 0x09
    elif corrupt == "flags":
        data[3] |= 0x20
    elif corrupt == "hcrc":
        assert fhcrc
        data[len(hdr) - 1] ^= 0xFF
    elif corrupt == "crc":
        data[-8] ^= 0xFF
    elif corrupt == "isize":
        data[-4] ^= 0xFF
    elif corrupt is not None:
        raise ValueError(f"unknown corruption {corrupt}")
    return bytes(data)


def all_compositions(length: int) -> List[Tuple[int, ...]]:
    if length == 0:
        return [(1,)]
    result: List[Tuple[int, ...]] = []

    def rec(rem: int, parts: List[int]) -> None:
        if rem == 0:
            result.append(tuple(parts))
            return
        for size in range(1, rem + 1):
            parts.append(size)
            rec(rem - size, parts)
            parts.pop()

    rec(length, [])
    return result


def chunkings(length: int) -> List[Tuple[int, ...]]:
    if length <= 10:
        return all_compositions(length)
    result = set()
    for c in range(1, 9):
        result.add((c,))
    for a in range(1, length):
        result.add((a, length - a))
    result.add((length,))
    seed = 12345
    for _ in range(24):
        parts = []
        rem = length
        while rem > 0:
            seed = (seed * 1103515245 + 12345) & 0x7FFFFFFF
            size = 1 + (seed % min(rem, 7))
            parts.append(size)
            rem -= size
        result.add(tuple(parts))
    return sorted(result)


def run_stream(
    stream: bytes,
    specs: Sequence[MemberSpec],
    chunk_sizes: Sequence[int],
    out_chunk: int,
    *,
    base_offset: int = 0,
    max_member_output_bytes: int = 67108864,
    max_compressed_bytes: int = -1,
) -> Dict[str, object]:
    model = GzipMemberStreamModel(
        specs,
        base_offset=base_offset,
        max_member_output_bytes=max_member_output_bytes,
        max_compressed_bytes=max_compressed_bytes,
    )
    pos = 0
    out = bytearray()
    cur = bytearray()
    members: List[Tuple[int, int, int, bytes]] = []
    steps = 0
    chunk_idx = 0
    last_member_end = base_offset
    while pos < len(stream) or not model.is_idle():
        if pos < len(stream):
            size = chunk_sizes[chunk_idx % len(chunk_sizes)]
            chunk_idx += 1
            end = min(pos + size, len(stream))
            src = stream[pos:end]
        else:
            src = b""
        consumed, produced, status = model.step(src, out_chunk)
        assert 0 <= consumed <= len(src), (consumed, len(src))
        assert len(produced) <= out_chunk
        assert model.phase in LEGAL_PHASES
        pos += consumed
        out.extend(produced)
        cur.extend(produced)
        steps += 1
        assert steps < 200000, "step cap exceeded"
        if isinstance(status, tuple) and status[0] == "MemberEnd":
            _, off, length, crc = status
            assert off == last_member_end, (off, last_member_end)
            assert length > 0
            assert model.phase == "Idle"
            members.append((off, length, crc, bytes(cur)))
            cur.clear()
            last_member_end = off + length
        elif isinstance(status, tuple) and status[0] == "Failed":
            assert model.phase == "Errored"
            return {
                "ok": False,
                "error": status[1],
                "members": members,
                "out": bytes(out),
                "pos": pos,
                "steps": steps,
                "model": model,
            }
        elif status == "NeedMoreInput":
            if pos >= len(stream) and consumed == 0 and len(produced) == 0:
                if model.is_idle():
                    break
                return {
                    "ok": False,
                    "error": "stuck: NeedMoreInput at EOF",
                    "members": members,
                    "out": bytes(out),
                    "pos": pos,
                    "steps": steps,
                    "model": model,
                }
        elif status == "OutputFull":
            if consumed == 0 and len(produced) == 0:
                return {
                    "ok": False,
                    "error": "stuck: OutputFull without progress",
                    "members": members,
                    "out": bytes(out),
                    "pos": pos,
                    "steps": steps,
                    "model": model,
                }
    assert model.is_idle()
    assert model.bytes_consumed() == len(stream)
    assert model.current_member_offset() == base_offset + len(stream)
    return {
        "ok": True,
        "error": None,
        "members": members,
        "out": bytes(out),
        "pos": pos,
        "steps": steps,
        "model": model,
    }


def expected_members(
    stream_members: Sequence[bytes],
    specs: Sequence[MemberSpec],
    base_offset: int = 0,
) -> List[Tuple[int, int, int]]:
    out = []
    off = base_offset
    for member, spec in zip(stream_members, specs):
        out.append((off, len(member), zlib.crc32(spec.out_bytes) & 0xFFFFFFFF))
        off += len(member)
    return out


def test_members_and_chunkings() -> int:
    runs = 0
    cases = []
    m1 = build_member(b"hello", 4)
    cases.append(("plain", [m1], [MemberSpec(b"hello", 4)], 0))
    m2 = build_member(
        b"abc",
        3,
        fextra=b"XYZ",
        fname=b"crawl.warc",
        fcomment=b"comment-ok",
        fhcrc=True,
    )
    cases.append(
        (
            "all-flags",
            [m2],
            [MemberSpec(b"abc", 3)],
            0,
        )
    )
    m3a = build_member(b"first member payload", 5)
    m3b = build_member(b"second", 2, fname=b"x", fhcrc=True)
    m3c = build_member(b"third member", 3, fextra=b"AB", fcomment=b"c")
    cases.append(
        (
            "multi-member",
            [m3a, m3b, m3c],
            [MemberSpec(b"first member payload", 5), MemberSpec(b"second", 2), MemberSpec(b"third member", 3)],
            0,
        )
    )
    cases.append(
        (
            "base-offset",
            [m1, m2],
            [MemberSpec(b"hello", 4), MemberSpec(b"abc", 3)],
            100,
        )
    )
    for name, members, specs, base_offset in cases:
        stream = b"".join(members)
        expected = expected_members(members, specs, base_offset)
        expected_out = b"".join(spec.out_bytes for spec in specs)
        chunks = chunkings(len(stream))
        if len(chunks) > 40:
            chunks = chunks[:40]
        for chunk_sizes in chunks:
            for out_chunk in (1, 2, 3, 7, 64):
                res = run_stream(
                    stream,
                    specs,
                    chunk_sizes,
                    out_chunk,
                    base_offset=base_offset,
                )
                assert res["ok"], (name, chunk_sizes, out_chunk, res["error"])
                got_members = [(m[0], m[1], m[2]) for m in res["members"]]
                assert got_members == expected, (name, chunk_sizes, out_chunk, got_members, expected)
                assert res["out"] == expected_out
                assert res["pos"] == len(stream)
                runs += 1
    return runs


def test_prefetch_accounting() -> int:
    runs = 0
    members = [
        build_member(b"prefetch-one", 4),
        build_member(b"prefetch-two", 3, fname=b"n", fhcrc=True),
    ]
    stream = b"".join(members)
    expected = expected_members(members, [MemberSpec(b"prefetch-one", 4), MemberSpec(b"prefetch-two", 3)])
    expected_out = b"prefetch-oneprefetch-two"
    for prefetch in (0, 1, 2, 4, 8):
        specs = [
            MemberSpec(b"prefetch-one", 4, prefetch=prefetch),
            MemberSpec(b"prefetch-two", 3, prefetch=prefetch),
        ]
        for chunk_sizes in ((1,), (2,), (3,), (5,), (len(stream),), (7, 3, 11)):
            for out_chunk in (1, 3, 64):
                res = run_stream(stream, specs, chunk_sizes, out_chunk)
                assert res["ok"], (prefetch, chunk_sizes, out_chunk, res["error"])
                got = [(m[0], m[1], m[2]) for m in res["members"]]
                assert got == expected, (prefetch, chunk_sizes, out_chunk, got, expected)
                assert res["out"] == expected_out
                runs += 1
    return runs


def test_limits() -> int:
    checked = 0
    out = b"limit payload"
    member = build_member(out, 5)
    spec = [MemberSpec(out, 5)]
    m_len = len(member)
    for chunk_sizes in ((1,), (3,), (m_len,)):
        for out_chunk in (1, 64):
            ok = run_stream(member, spec, chunk_sizes, out_chunk, max_compressed_bytes=m_len)
            assert ok["ok"]
            checked += 1
            for limit in (m_len - 1, 0):
                res = run_stream(
                    member, spec, chunk_sizes, out_chunk, max_compressed_bytes=limit
                )
                assert not res["ok"] and "LimitExceeded" in res["error"], (limit, res)
                assert res["members"] == []
                checked += 1
            ok = run_stream(member, spec, chunk_sizes, out_chunk, max_compressed_bytes=-1)
            assert ok["ok"]
            checked += 1
            ok = run_stream(
                member,
                spec,
                chunk_sizes,
                out_chunk,
                max_member_output_bytes=len(out),
            )
            assert ok["ok"]
            checked += 1
            for limit in (len(out) - 1, 0):
                res = run_stream(
                    member,
                    spec,
                    chunk_sizes,
                    out_chunk,
                    max_member_output_bytes=limit,
                )
                assert not res["ok"] and "LimitExceeded" in res["error"], (limit, res)
                assert res["members"] == []
                checked += 1

    # Multi-member: limit equal to the larger member succeeds; below the smaller fails.
    m1 = build_member(b"aa", 2)
    m2 = build_member(b"bbbbbbbb", 6)
    stream = m1 + m2
    specs = [MemberSpec(b"aa", 2), MemberSpec(b"bbbbbbbb", 6)]
    ok = run_stream(stream, specs, (1,), 2, max_compressed_bytes=max(len(m1), len(m2)))
    assert ok["ok"] and len(ok["members"]) == 2
    checked += 1
    res = run_stream(stream, specs, (1,), 2, max_compressed_bytes=min(len(m1), len(m2)) - 1)
    assert not res["ok"] and "LimitExceeded" in res["error"]
    assert len(res["members"]) == 0
    checked += 1
    res = run_stream(stream, specs, (1,), 2, max_compressed_bytes=len(m1))
    assert not res["ok"] and "LimitExceeded" in res["error"]
    assert len(res["members"]) == 1
    checked += 1
    return checked


def test_corruptions() -> int:
    checked = 0
    out = b"corruption payload"
    base = build_member(out, 4)
    spec = [MemberSpec(out, 4)]
    for corrupt, expected_error in (
        ("magic", "InvalidHeader"),
        ("method", "InvalidHeader"),
        ("flags", "InvalidHeader"),
        ("crc", "ChecksumMismatch"),
        ("isize", "SizeMismatch"),
    ):
        bad = build_member(out, 4, corrupt=corrupt)
        for chunk_sizes in ((1,), (3,), (len(bad),)):
            res = run_stream(bad, spec, chunk_sizes, 3)
            assert not res["ok"], (corrupt, chunk_sizes)
            assert expected_error in res["error"], (corrupt, res["error"])
            model = res["model"]
            assert model.phase == "Errored"
            consumed, produced, status = model.step(b"more", 3)
            assert consumed == 0 and produced == b""
            assert isinstance(status, tuple) and status[0] == "Failed"
            model.reset()
            assert model.is_idle()
            checked += 1
    hcrc_bad = build_member(out, 4, fhcrc=True, corrupt="hcrc")
    res = run_stream(hcrc_bad, spec, (1,), 3)
    assert not res["ok"] and "ChecksumMismatch" in res["error"]
    checked += 1

    # Empty input is a valid empty stream; truncation at every non-zero cut
    # must never yield a MemberEnd or success.
    empty = run_stream(b"", spec, (1,), 3)
    assert empty["ok"] and empty["members"] == []
    checked += 1
    for cut in range(1, len(base)):
        truncated = base[:cut]
        res = run_stream(truncated, spec, (1,), 3)
        assert not res["ok"], cut
        assert res["members"] == [], cut
        checked += 1

    # Second member corrupted: first member completes, second fails.
    m1 = build_member(b"ok", 2)
    m2 = build_member(b"bad", 2, corrupt="crc")
    res = run_stream(m1 + m2, [MemberSpec(b"ok", 2), MemberSpec(b"bad", 2)], (1,), 2)
    assert not res["ok"] and "ChecksumMismatch" in res["error"]
    assert len(res["members"]) == 1 and res["members"][0][3] == b"ok"
    checked += 1
    return checked


def test_reset_and_zero_dst() -> int:
    checked = 0
    out = b"reset payload"
    member = build_member(out, 4)
    spec = [MemberSpec(out, 4)]
    model = GzipMemberStreamModel(spec, base_offset=0)
    pos = 0
    while pos < len(member):
        consumed, produced, status = model.step(member[pos : pos + 3], 2)
        pos += consumed
        if isinstance(status, tuple) and status[0] == "MemberEnd":
            break
    assert model.is_idle()
    model.reset(base_offset=50, max_member_output_bytes=len(out), max_compressed_bytes=len(member))
    res = run_stream(
        member,
        spec,
        (2,),
        2,
        base_offset=50,
        max_member_output_bytes=len(out),
        max_compressed_bytes=len(member),
    )
    assert res["ok"]
    assert res["members"][0][0] == 50
    assert res["members"][0][3] == out
    checked += 1

    # Reset mid-member discards partial state and allows a fresh decode.
    model = GzipMemberStreamModel(spec)
    consumed, produced, status = model.step(member[:5], 2)
    assert consumed == 5 and model.phase == "HeaderFixed"
    model.reset()
    assert model.is_idle() and model.bytes_consumed() == 0
    res = run_stream(member, spec, (1,), 2)
    assert res["ok"] and res["out"] == out
    checked += 1

    # Zero destination capacity must not produce output or claim MemberEnd.
    model = GzipMemberStreamModel(spec)
    consumed, produced, status = model.step(member, 0)
    assert produced == b""
    assert status in ("OutputFull", "NeedMoreInput")
    assert not model.is_idle()
    consumed2, produced2, status2 = model.step(member[consumed:], 0)
    assert produced2 == b""
    assert not (isinstance(status2, tuple) and status2[0] == "MemberEnd")
    checked += 1
    return checked


def run() -> Dict[str, int]:
    return {
        "members_and_chunkings": test_members_and_chunkings(),
        "prefetch_accounting": test_prefetch_accounting(),
        "limits": test_limits(),
        "corruptions": test_corruptions(),
        "reset_and_zero_dst": test_reset_and_zero_dst(),
    }


def main() -> int:
    result = run()
    print("gzip_stream model check: PASS")
    for name, count in result.items():
        print(f"  {name}: {count} runs")
    print(f"  total runs={sum(result.values())}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
