"""Executable formal model of the remote ZIP HTTP Range planner in zip/range_plan.mbt.

Models ByteRange, plan_tail_probe, the EOCD plan arithmetic of
parse_remote_eocd, validate_data_offset_bounds, plan_entry_fetch,
plan_lfh_header_probe, plan_store_member_range, and the LFH-window bounds of
extract_from_lfh_window.  All arithmetic uses Python ints with explicit
Int64 overflow guards matching checked_add_nonneg / ByteRange::new.

Checked invariants (see README.md for source-line mapping):
  R1  every returned ByteRange has 0 <= start <= end_inclusive < Int64::MAX
      and length == end_inclusive - start + 1 >= 1
  R2  plan_tail_probe returns exactly [max(0, total_size-tail_bytes),
      total_size-1] and rejects total_size < 22 or tail_bytes < 22
  R3  plan_lfh_header_probe returns exactly [lfh_offset,
      lfh_offset + 30 + name_len - 1] and never exceeds total_size
  R4  plan_entry_fetch starts at lfh_offset, never crosses max_end
      (cd_offset-1 when cd_offset >= 0, else total_size-1), covers the full
      LFH+name+extra+compressed payload whenever it fits, and clamps to
      max_end otherwise
  R5  plan_store_member_range returns exactly [verified_data_offset +
      member_offset, + member_length - 1], stays inside the entry's
      compressed_size and inside cd_offset when cd_offset >= 0
  R6  validate_data_offset_bounds accepts only data offsets >=
      lfh_offset + 30 + name_len, consistent with entry.data_offset, and
      with compressed payload ending before cd_offset
  R7  parse_remote_eocd's final plan has cd_range == [cd_offset,
      cd_offset+cd_size-1], cd_offset+cd_size <= cd_upper_bound <= total_size,
      and cd_in_tail iff the whole CD lies inside [tail_start, total_size]
  R8  extract_from_lfh_window only succeeds when the fetched window covers
      the LFH and the full compressed payload

Run `python3 verification/formal/zip_range_model.py`; `--search` prints the
first counterexample found in the bounded search (the default run already
fails fast with a concrete witness on any violation).
"""

from __future__ import annotations

import argparse
import struct
import zlib

from checklib import Checker, run_main
import inflate_model

I64_MAX = 9223372036854775807
I64_MIN = -9223372036854775808


def checked_add_nonneg(a: int, b: int):
    if a < 0 or b < 0 or b > I64_MAX - a:
        return None
    return a + b


def byte_range_new(start: int, end_inclusive: int):
    if start < 0 or end_inclusive < start or end_inclusive == I64_MAX:
        return None
    return (start, end_inclusive)


def byte_range_length(r: tuple[int, int]) -> int:
    return r[1] - r[0] + 1


def plan_tail_probe(total_size: int, tail_bytes: int = 65664):
    if total_size < 22:
        return None
    if tail_bytes < 22:
        return None
    start = total_size - tail_bytes if total_size > tail_bytes else 0
    end_inclusive = total_size - 1
    return byte_range_new(start, end_inclusive)


def eocd_plan_arithmetic(
    total_size: int,
    tail_start: int,
    entry_count: int,
    cd_offset: int,
    cd_size: int,
    cd_upper_bound: int,
):
    """Final bounds/range block of parse_remote_eocd (range_plan.mbt:283-307)."""
    if (
        entry_count < 0
        or cd_offset < 0
        or cd_size < 0
        or cd_offset > cd_upper_bound
        or cd_size > cd_upper_bound - cd_offset
    ):
        return None
    if cd_size <= 0:
        return None
    cd_end = cd_offset + cd_size
    cd_range = byte_range_new(cd_offset, cd_end - 1)
    if cd_range is None:
        return None
    cd_in_tail = cd_offset >= tail_start and cd_end <= total_size
    return {
        "total_size": total_size,
        "cd_offset": cd_offset,
        "cd_size": cd_size,
        "cd_upper_bound": cd_upper_bound,
        "entry_count": entry_count,
        "cd_range": cd_range,
        "cd_in_tail": cd_in_tail,
    }


def validate_data_offset_bounds(
    lfh_offset: int,
    name_len: int,
    entry_data_offset: int,
    compressed_size: int,
    verified_data_offset: int,
    cd_offset: int,
) -> bool:
    min_data_offset = checked_add_nonneg(lfh_offset, 30 + name_len)
    if min_data_offset is None:
        return False
    if verified_data_offset < min_data_offset:
        return False
    if entry_data_offset >= 0 and verified_data_offset != entry_data_offset:
        return False
    if cd_offset >= 0:
        if (
            verified_data_offset > cd_offset
            or compressed_size < 0
            or compressed_size > cd_offset - verified_data_offset
        ):
            return False
    return True


def plan_entry_fetch(
    lfh_offset: int,
    name_len: int,
    extra_len: int,
    compressed_size: int,
    total_size: int,
    lfh_extra_slack: int = 256,
    cd_offset: int = -1,
):
    if lfh_offset < 0 or total_size <= lfh_offset:
        return None
    if lfh_extra_slack < 0:
        return None
    if compressed_size < 0 or extra_len < 0:
        return None
    if cd_offset >= 0:
        min_header_len = 30 + name_len
        if (
            cd_offset < lfh_offset
            or cd_offset - lfh_offset < min_header_len
            or compressed_size > cd_offset - lfh_offset - min_header_len
        ):
            return None
    max_end = cd_offset - 1 if (cd_offset >= 0 and cd_offset < total_size) else total_size - 1
    if max_end < lfh_offset:
        return None
    avail = max_end - lfh_offset
    base_span = 30 + name_len + extra_len
    core_span = checked_add_nonneg(base_span, compressed_size)
    if core_span is None:
        core_span = I64_MAX
    span = checked_add_nonneg(core_span, lfh_extra_slack)
    if span is None:
        span = I64_MAX
    end_inclusive = max_end if span - 1 > avail else lfh_offset + (span - 1)
    return byte_range_new(lfh_offset, end_inclusive)


def plan_lfh_header_probe(lfh_offset: int, name_len: int, total_size: int):
    if lfh_offset < 0 or total_size < 0:
        return None
    header_min = 30 + name_len
    end_exclusive = checked_add_nonneg(lfh_offset, header_min)
    if end_exclusive is None:
        return None
    if end_exclusive > total_size:
        return None
    return byte_range_new(lfh_offset, end_exclusive - 1)


def plan_store_member_range(
    method: int,
    lfh_offset: int,
    name_len: int,
    compressed_size: int,
    entry_data_offset: int,
    verified_data_offset: int,
    member_offset: int,
    member_length: int,
    cd_offset: int = -1,
):
    if method != 0:
        return None
    if (
        verified_data_offset < 0
        or compressed_size < 0
        or member_offset < 0
        or member_length <= 0
        or member_offset > compressed_size
        or member_length > compressed_size - member_offset
    ):
        return None
    if not validate_data_offset_bounds(
        lfh_offset, name_len, entry_data_offset, compressed_size,
        verified_data_offset, cd_offset,
    ):
        return None
    start = checked_add_nonneg(verified_data_offset, member_offset)
    if start is None:
        return None
    end_inclusive = checked_add_nonneg(start, member_length - 1)
    if end_inclusive is None:
        return None
    return byte_range_new(start, end_inclusive)


def extract_window_bounds_ok(
    window_start: int,
    window_len: int,
    lfh_offset: int,
    name_len: int,
    extra_len: int,
    compressed_size: int,
    uncompressed_size: int,
    method: int,
    entry_data_offset: int,
    cd_offset: int,
) -> bool:
    """Bounds checks of extract_from_lfh_window (range_plan.mbt:923-966)."""
    if window_start < 0 or lfh_offset < window_start:
        return False
    rel_lfh = lfh_offset - window_start
    if rel_lfh > window_len:
        return False
    header_len = 30 + name_len + extra_len
    verified_data_offset = checked_add_nonneg(lfh_offset, header_len)
    if verified_data_offset is None:
        return False
    if compressed_size < 0 or uncompressed_size < 0:
        return False
    if not validate_data_offset_bounds(
        lfh_offset, name_len, entry_data_offset, compressed_size,
        verified_data_offset, cd_offset,
    ):
        return False
    if method == 0 and compressed_size != uncompressed_size:
        return False
    rel_data = rel_lfh + header_len
    if rel_data > window_len or compressed_size > window_len - rel_data:
        return False
    return True


def check_byte_range(chk: Checker) -> None:
    for start in range(-2, 8):
        for end in range(-2, 8):
            r = byte_range_new(start, end)
            chk.case()
            if r is None:
                chk.check(
                    start < 0 or end < start or end == I64_MAX,
                    f"ByteRange::new rejected valid ({start},{end})",
                )
            else:
                chk.check(0 <= r[0] <= r[1] < I64_MAX, f"R1 violated for ({start},{end})")
                chk.eq(byte_range_length(r), end - start + 1, "length formula")
    for start, end in [
        (0, I64_MAX), (I64_MAX, I64_MAX), (I64_MAX - 1, I64_MAX - 1),
        (0, I64_MAX - 1), (I64_MAX - 1, I64_MAX), (-1, 0), (1, 0),
    ]:
        r = byte_range_new(start, end)
        chk.case()
        chk.eq(r is not None, 0 <= start <= end < I64_MAX, f"boundary ({start},{end})")


def check_tail_probe(chk: Checker) -> None:
    accepted = 0
    for total_size in range(0, 41):
        for tail_bytes in range(0, 41):
            r = plan_tail_probe(total_size, tail_bytes)
            chk.case()
            if total_size < 22 or tail_bytes < 22:
                chk.check(r is None, f"R2 expected Err for ({total_size},{tail_bytes})")
            else:
                chk.check(r is not None, f"R2 unexpected Err for ({total_size},{tail_bytes})")
                accepted += 1
                start = max(0, total_size - tail_bytes)
                chk.eq(r, (start, total_size - 1), f"R2 range for ({total_size},{tail_bytes})")
                chk.eq(byte_range_length(r), min(total_size, tail_bytes), "R2 length")
                chk.check(r[1] - r[0] + 1 >= 22, "R2 tail must cover min EOCD")
    for total_size, tail_bytes in [
        (22, 22), (22, 65664), (I64_MAX, 22), (I64_MAX, 65664),
        (I64_MAX, I64_MAX), (23, 22), (21, 22), (22, 21), (I64_MAX, I64_MAX - 1),
    ]:
        r = plan_tail_probe(total_size, tail_bytes)
        chk.case()
        if total_size < 22 or tail_bytes < 22:
            chk.check(r is None, f"R2 boundary expected Err ({total_size},{tail_bytes})")
        else:
            chk.check(r is not None, f"R2 boundary unexpected Err ({total_size},{tail_bytes})")
            chk.eq(r[0], max(0, total_size - tail_bytes), "R2 boundary start")
            chk.eq(r[1], total_size - 1, "R2 boundary end")
            chk.check(r[1] < I64_MAX, "R2 boundary end < I64_MAX")
    chk.check(accepted > 0, "R2 search accepted no case (vacuous check)")


def check_eocd_arithmetic(chk: Checker) -> None:
    accepted = 0
    for total_size in range(22, 27):
        for tail_start in range(0, total_size + 1):
            for cd_upper_bound in range(0, total_size + 1):
                for cd_offset in range(0, cd_upper_bound + 1):
                    for cd_size in range(0, cd_upper_bound - cd_offset + 1):
                        for entry_count in (0, 1):
                            plan = eocd_plan_arithmetic(
                                total_size, tail_start, entry_count,
                                cd_offset, cd_size, cd_upper_bound,
                            )
                            chk.case()
                            if plan is None:
                                chk.check(
                                    cd_size <= 0 or cd_offset + cd_size > cd_upper_bound,
                                    f"R7 unexpected Err ({total_size},{tail_start},{cd_offset},{cd_size},{cd_upper_bound})",
                                )
                            else:
                                accepted += 1
                                r = plan["cd_range"]
                                chk.eq(r[0], cd_offset, "R7 cd_range.start")
                                chk.eq(r[1], cd_offset + cd_size - 1, "R7 cd_range.end")
                                chk.eq(byte_range_length(r), cd_size, "R7 cd_range.length")
                                chk.check(
                                    cd_offset + cd_size <= cd_upper_bound <= total_size,
                                    "R7 CD exceeds upper bound/total size",
                                )
                                chk.check(0 <= r[0] <= r[1] < I64_MAX, "R1 for EOCD plan")
                                want_in_tail = cd_offset >= tail_start and cd_offset + cd_size <= total_size
                                chk.eq(plan["cd_in_tail"], want_in_tail, "R7 cd_in_tail")
                                if plan["cd_in_tail"]:
                                    chk.check(
                                        r[0] >= tail_start and r[1] < total_size,
                                        "R7 cd_in_tail range outside tail window",
                                    )
    chk.check(accepted > 0, "R7 search accepted no case (vacuous check)")


def check_data_offset_bounds(chk: Checker) -> None:
    accepted = 0
    for lfh_offset in range(0, 3):
        for name_len in range(0, 3):
            min_off = lfh_offset + 30 + name_len
            for verified in range(min_off - 2, min_off + 5):
                for entry_off in (-1, verified - 1, verified, verified + 1):
                    for comp_size in range(0, 5):
                        for cd_offset in sorted({-1, 0, verified, verified + comp_size,
                                                 verified + comp_size + 1, 50}):
                            ok = validate_data_offset_bounds(
                                lfh_offset, name_len, entry_off, comp_size,
                                verified, cd_offset,
                            )
                            chk.case()
                            want = (
                                verified >= min_off
                                and (entry_off < 0 or verified == entry_off)
                                and (
                                    cd_offset < 0
                                    or (verified <= cd_offset and comp_size <= cd_offset - verified)
                                )
                            )
                            chk.eq(ok, want, f"R6 ({lfh_offset},{name_len},{entry_off},{comp_size},{verified},{cd_offset})")
                            if ok:
                                accepted += 1
                                chk.check(verified >= min_off, "R6 min offset")
                                if cd_offset >= 0:
                                    chk.check(verified + comp_size <= cd_offset, "R6 CD boundary")
    chk.check(accepted > 0, "R6 search accepted no case (vacuous check)")


def check_plan_entry_fetch(chk: Checker) -> None:
    accepted = 0
    for lfh_offset in range(0, 6):
        for name_len in range(0, 4):
            for extra_len in range(0, 3):
                for comp_size in range(0, 6):
                    for slack in range(0, 3):
                        for total_size in range(0, 19):
                            cd_candidates = {-1, 0, total_size - 1, total_size, total_size + 1}
                            cd_candidates.add(lfh_offset)
                            cd_candidates.add(lfh_offset + 30 + name_len - 1)
                            cd_candidates.add(lfh_offset + 30 + name_len)
                            cd_candidates.add(lfh_offset + 30 + name_len + comp_size)
                            for cd_offset in sorted(cd_candidates):
                                if cd_offset < -1:
                                    continue
                                r = plan_entry_fetch(
                                    lfh_offset, name_len, extra_len, comp_size,
                                    total_size, slack, cd_offset,
                                )
                                chk.case()
                                if r is None:
                                    continue
                                accepted += 1
                                chk.check(0 <= r[0] <= r[1] < I64_MAX, "R1 for entry fetch")
                                chk.eq(r[0], lfh_offset, "R4 start == lfh_offset")
                                max_end = (
                                    cd_offset - 1
                                    if (cd_offset >= 0 and cd_offset < total_size)
                                    else total_size - 1
                                )
                                chk.check(r[1] <= max_end, "R4 end <= max_end")
                                if cd_offset >= 0:
                                    chk.check(r[1] <= cd_offset - 1, "R4 end <= cd_offset-1")
                                core_span = 30 + name_len + extra_len + comp_size
                                if lfh_offset + core_span - 1 <= max_end:
                                    chk.check(
                                        r[1] >= lfh_offset + core_span - 1,
                                        "R4 range does not cover LFH+name+extra+payload",
                                    )
                                else:
                                    chk.eq(r[1], max_end, "R4 clamped to max_end")
                                span = core_span + slack
                                want_end = max_end if span - 1 > max_end - lfh_offset else lfh_offset + span - 1
                                chk.eq(r[1], want_end, "R4 exact end formula")
    # Int64 overflow boundary cases.
    for args in [
        (0, 0, 0, I64_MAX, I64_MAX, 0, -1),
        (0, 0, 0, I64_MAX - 30, I64_MAX, 0, -1),
        (I64_MAX - 1, 0, 0, 0, I64_MAX, 0, -1),
        (I64_MAX - 30, 0, 0, 0, I64_MAX, 0, -1),
        (0, 0, 0, 0, 100, I64_MAX, -1),
        (0, 0, 0, 0, 100, 0, 100),
    ]:
        r = plan_entry_fetch(*args)
        chk.case()
        if r is not None:
            accepted += 1
            chk.check(0 <= r[0] <= r[1] < I64_MAX, f"R1 overflow case {args}")
    chk.check(accepted > 0, "R4 search accepted no case (vacuous check)")


def check_lfh_probe(chk: Checker) -> None:
    accepted = 0
    for lfh_offset in range(-2, 10):
        for name_len in range(0, 6):
            for total_size in range(-2, 20):
                r = plan_lfh_header_probe(lfh_offset, name_len, total_size)
                chk.case()
                if r is None:
                    want_err = (
                        lfh_offset < 0
                        or total_size < 0
                        or lfh_offset + 30 + name_len > total_size
                    )
                    chk.check(want_err, f"R3 unexpected Err ({lfh_offset},{name_len},{total_size})")
                else:
                    accepted += 1
                    chk.eq(r[0], lfh_offset, "R3 start")
                    chk.eq(r[1], lfh_offset + 30 + name_len - 1, "R3 end")
                    chk.check(r[1] < total_size, "R3 end < total_size")
                    chk.eq(byte_range_length(r), 30 + name_len, "R3 length")
    for args in [
        (0, 0, 30), (0, 0, 29), (I64_MAX - 30, 0, I64_MAX),
        (I64_MAX - 29, 0, I64_MAX), (I64_MAX, 0, I64_MAX),
    ]:
        r = plan_lfh_header_probe(*args)
        chk.case()
        if r is not None:
            accepted += 1
            chk.check(0 <= r[0] <= r[1] < I64_MAX, f"R1 lfh probe overflow {args}")
    chk.check(accepted > 0, "R3 search accepted no case (vacuous check)")


def check_store_member_range(chk: Checker) -> None:
    accepted = 0
    for method in (0, 8):
        for lfh_offset, name_len in ((0, 0), (0, 2), (2, 1)):
            min_data = lfh_offset + 30 + name_len
            for verified in range(min_data - 2, min_data + 5):
                for comp_size in range(0, 7):
                    for member_offset in range(0, 7):
                        for member_length in range(0, 7):
                            cd_candidates = {
                                -1, 0, verified, verified + comp_size,
                                verified + comp_size + 1, 50,
                            }
                            for cd_offset in sorted(cd_candidates):
                                for entry_off in (-1, verified, verified + 1):
                                    r = plan_store_member_range(
                                        method, lfh_offset, name_len, comp_size,
                                        entry_off, verified, member_offset,
                                        member_length, cd_offset,
                                    )
                                    chk.case()
                                    if r is None:
                                        continue
                                    accepted += 1
                                    chk.check(method == 0, "R5 method must be STORE")
                                    chk.eq(r[0], verified + member_offset, "R5 start")
                                    chk.eq(r[1], verified + member_offset + member_length - 1, "R5 end")
                                    chk.eq(byte_range_length(r), member_length, "R5 length")
                                    chk.check(
                                        r[1] <= verified + comp_size - 1,
                                        "R5 range exceeds compressed_size",
                                    )
                                    if cd_offset >= 0:
                                        chk.check(r[1] <= cd_offset - 1, "R5 range crosses CD")
                                    chk.check(0 <= r[0] <= r[1] < I64_MAX, "R1 for store member")
    chk.check(accepted > 0, "R5 search accepted no case (vacuous check)")
    # Overflow boundary: verified + member_offset overflows Int64.
    r = plan_store_member_range(
        0, 0, 0, I64_MAX, -1, I64_MAX - 1, 1, 1, -1
    )
    chk.case()
    chk.check(r is None, "R5 overflow start must be rejected")
    r = plan_store_member_range(
        0, 0, 0, I64_MAX, -1, I64_MAX - 1, 0, 2, -1
    )
    chk.case()
    chk.check(r is None, "R5 overflow end must be rejected")


def check_extract_window(chk: Checker) -> None:
    accepted = 0
    for window_start in range(0, 3):
        for window_len in range(0, 38):
            for lfh_offset in range(0, 7):
                for name_len in range(0, 3):
                    for extra_len in range(0, 3):
                        header_len = 30 + name_len + extra_len
                        data_offset = lfh_offset + header_len
                        for comp_size in range(0, 4):
                            for method in (0, 8):
                                uncomp_size = comp_size if method == 0 else comp_size + 1
                                for entry_off in (-1, data_offset):
                                    for cd_offset in (-1, 35, 40, 45):
                                        ok = extract_window_bounds_ok(
                                            window_start, window_len, lfh_offset,
                                            name_len, extra_len, comp_size,
                                            uncomp_size, method, entry_off, cd_offset,
                                        )
                                        chk.case()
                                        if ok:
                                            accepted += 1
                                            chk.check(lfh_offset >= window_start, "R8 window covers LFH")
                                            rel_data = lfh_offset - window_start + header_len
                                            chk.check(
                                                rel_data + comp_size <= window_len,
                                                "R8 window covers payload",
                                            )
                                            if cd_offset >= 0:
                                                chk.check(
                                                    lfh_offset + header_len + comp_size <= cd_offset,
                                                    "R8 payload before CD",
                                                )
                                            if method == 0:
                                                chk.check(comp_size == uncomp_size, "R8 STORE size equality")
    chk.check(accepted > 0, "R8 search accepted no case (vacuous check)")


def build_zip(entries: list[tuple[str, int, bytes]]) -> bytes:
    """Builds a minimal single-disk ZIP archive (no extra fields)."""
    out = bytearray()
    central = bytearray()
    for name, method, payload in entries:
        name_b = name.encode("utf-8")
        crc = zlib.crc32(payload) & 0xFFFFFFFF
        if method == 0:
            comp = payload
        elif method == 8:
            co = zlib.compressobj(6, zlib.DEFLATED, -15)
            comp = co.compress(payload) + co.flush()
        else:
            raise ValueError(method)
        lfh_offset = len(out)
        out += struct.pack(
            "<IHHHHHIIIHH", 0x04034B50, 20, 0, method, 0, 0,
            crc, len(comp), len(payload), len(name_b), 0,
        )
        out += name_b + comp
        central += struct.pack(
            "<IHHHHHHIIIHHHHHII", 0x02014B50, 20, 20, 0, method, 0, 0,
            crc, len(comp), len(payload), len(name_b), 0, 0, 0, 0, 0, lfh_offset,
        )
        central += name_b
    cd_offset = len(out)
    out += central
    out += struct.pack(
        "<IHHHHIIH", 0x06054B50, 0, 0, len(entries), len(entries),
        len(central), cd_offset, 0,
    )
    return bytes(out)


def parse_standard_eocd(zip_bytes: bytes):
    """Minimal standard-EOCD reader mirroring find_eocd + parse_remote_eocd fields."""
    pos = zip_bytes.rfind(b"PK\x05\x06")
    if pos < 0 or pos + 22 > len(zip_bytes):
        return None
    (_, disk_num, cd_disk, disk_entries, entry_count, cd_size, cd_offset, comment_len) = struct.unpack_from(
        "<IHHHHIIH", zip_bytes, pos
    )
    if pos + 22 + comment_len != len(zip_bytes):
        return None
    if disk_num != 0 or cd_disk != 0 or disk_entries != entry_count:
        return None
    return {
        "eocd_abs": pos,
        "entry_count": entry_count,
        "cd_size": cd_size,
        "cd_offset": cd_offset,
    }


def check_synthetic_zip(chk: Checker) -> None:
    entries = [
        ("a.txt", 0, b"hello world"),
        ("dir/b.bin", 8, (b"the quick brown fox " * 50)),
        ("empty.txt", 0, b""),
        ("big.bin", 8, bytes((i * 73 + 5) & 0xFF for i in range(4096))),
    ]
    raw = build_zip(entries)
    eocd = parse_standard_eocd(raw)
    chk.case()
    chk.check(eocd is not None, "synthetic ZIP EOCD not found")
    total_size = len(raw)
    tail = plan_tail_probe(total_size)
    chk.case()
    chk.check(tail is not None, "R2 tail probe failed on synthetic ZIP")
    tail_start, tail_end = tail
    chk.eq(tail_end, total_size - 1, "tail ends at total_size-1")
    chk.check(tail_start <= eocd["eocd_abs"], "tail covers EOCD")
    plan = eocd_plan_arithmetic(
        total_size, tail_start, eocd["entry_count"],
        eocd["cd_offset"], eocd["cd_size"], eocd["eocd_abs"],
    )
    chk.case()
    chk.check(plan is not None, "R7 EOCD plan rejected synthetic ZIP")
    chk.check(plan["cd_in_tail"], "synthetic ZIP CD should be inside tail window")
    cd_range = plan["cd_range"]
    chk.eq(raw[cd_range[0]:cd_range[1] + 1], raw[eocd["cd_offset"]:eocd["cd_offset"] + eocd["cd_size"]], "CD range slice")
    # Walk the Central Directory and plan/extract each entry.
    pos = 0
    cd = raw[cd_range[0]:cd_range[1] + 1]
    for name, method, payload in entries:
        chk.case()
        sig, _, _, _, _, _, _, crc, comp_size, uncomp_size, name_len, extra_len, comment_len, _, _, _, lfh_offset = struct.unpack_from(
            "<IHHHHHHIIIHHHHHII", cd, pos
        )
        chk.eq(sig, 0x02014B50, "CDFH signature")
        entry_name = cd[pos + 46:pos + 46 + name_len].decode("utf-8")
        chk.eq(entry_name, name, "CDFH name")
        pos += 46 + name_len + extra_len + comment_len
        # plan_entry_fetch with cd_offset must cover LFH + name + payload.
        r = plan_entry_fetch(
            lfh_offset, name_len, extra_len, comp_size, total_size,
            lfh_extra_slack=0, cd_offset=plan["cd_offset"],
        )
        chk.check(r is not None, f"plan_entry_fetch failed for {name}")
        chk.check(r[0] == lfh_offset, "entry fetch starts at LFH")
        chk.check(r[1] >= lfh_offset + 30 + name_len + comp_size - 1, "entry fetch covers payload")
        chk.check(r[1] <= plan["cd_offset"] - 1, "entry fetch stays before CD")
        # LFH header probe covers fixed header + name.
        probe = plan_lfh_header_probe(lfh_offset, name_len, total_size)
        chk.check(probe is not None, f"lfh probe failed for {name}")
        lfh = raw[probe[0]:probe[1] + 1]
        lfh_sig, _, _, lfh_method, _, _, lfh_crc, lfh_comp, lfh_uncomp, lfh_name_len, lfh_extra_len = struct.unpack_from(
            "<IHHHHHIIIHH", lfh, 0
        )
        chk.eq(lfh_sig, 0x04034B50, "LFH signature")
        chk.eq(lfh_method, method, "LFH method")
        chk.eq(lfh_name_len, name_len, "LFH name len")
        chk.eq(lfh_extra_len, extra_len, "LFH extra len")
        chk.eq(lfh_crc, crc, "LFH crc")
        chk.eq(lfh_comp, comp_size, "LFH comp size")
        chk.eq(lfh_uncomp, uncomp_size, "LFH uncomp size")
        data_offset = lfh_offset + 30 + name_len + lfh_extra_len
        chk.check(
            validate_data_offset_bounds(lfh_offset, name_len, -1, comp_size, data_offset, plan["cd_offset"]),
            "data offset bounds",
        )
        comp = raw[data_offset:data_offset + comp_size]
        if method == 0:
            plain = comp
        else:
            res = inflate_model.inflate_raw(comp)
            chk.check(res[0] == "ok", f"inflate failed for {name}")
            chk.eq(res[2], comp_size, f"inflate consumed all bytes for {name}")
            plain = res[1]
        chk.eq(plain, payload, f"payload mismatch for {name}")
        chk.eq(zlib.crc32(plain) & 0xFFFFFFFF, crc, f"crc mismatch for {name}")
        # plan_store_member_range for a STORE entry sub-slice.
        if method == 0 and len(payload) > 0:
            mr = plan_store_member_range(
                0, lfh_offset, name_len, comp_size, -1, data_offset,
                1, len(payload) - 1, plan["cd_offset"],
            )
            chk.check(mr is not None, f"store member range failed for {name}")
            chk.eq(raw[mr[0]:mr[1] + 1], payload[1:], f"store member slice for {name}")
    chk.eq(pos, len(cd), "CD fully parsed")


def check_all(chk: Checker) -> None:
    check_byte_range(chk)
    check_tail_probe(chk)
    check_eocd_arithmetic(chk)
    check_data_offset_bounds(chk)
    check_plan_entry_fetch(chk)
    check_lfh_probe(chk)
    check_store_member_range(chk)
    check_extract_window(chk)
    check_synthetic_zip(chk)


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--search", action="store_true", help="run bounded search (same as default)")
    parser.parse_args()
    chk = Checker("zip-range")
    check_all(chk)
    chk.done()


if __name__ == "__main__":
    run_main(main)
