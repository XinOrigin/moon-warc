"""Models for zip/zip.mbt and zip/range_plan.mbt implicit invariants."""

from __future__ import annotations

import struct
import zlib

from checklib import Harness, eq, main_exit, require, z3_prove_unsat

I64_MAX = 9223372036854775807
DEFAULT_DOS_DATE = 0x0021


def checked_add_nonneg(a: int, b: int):
    if a < 0 or b < 0 or b > I64_MAX - a:
        return None
    return a + b


def byte_range_new(start: int, end_inclusive: int):
    if start < 0 or end_inclusive < start or end_inclusive == I64_MAX:
        return ("Err", "InvalidArchive: invalid byte range")
    return ("Ok", {"start": start, "end_inclusive": end_inclusive})


def byte_range_length(r: dict) -> int:
    return r["end_inclusive"] - r["start"] + 1


def byte_range_header(r: dict) -> str:
    return f"bytes={r['start']}-{r['end_inclusive']}"


def plan_tail_probe(total_size: int, tail_bytes: int = 65664):
    if total_size < 22:
        return ("Err", "InvalidArchive: total_size smaller than minimum EOCD size")
    if tail_bytes < 22:
        return ("Err", "InvalidArchive: tail_bytes must be at least 22")
    start = total_size - tail_bytes if total_size > tail_bytes else 0
    end_inclusive = total_size - 1
    return byte_range_new(start, end_inclusive)


def validate_entry_path(name: str, allow_dir: bool = False):
    if name == "":
        return ("Err", "InvalidPath: empty")
    if name.startswith("/"):
        return ("Err", "InvalidPath: absolute")
    if len(name) >= 2 and name[0].isalpha() and name[0].isascii() and name[1] == ":":
        return ("Err", "InvalidPath: drive letter")
    if name.endswith("/"):
        if not allow_dir or len(name) == 1:
            return ("Err", "InvalidPath: trailing slash")
        check_name = name[:-1]
    else:
        check_name = name
    for ch in check_name:
        code = ord(ch)
        if code < 32 or code == 127 or (128 <= code <= 159) or code == 92:
            return ("Err", "InvalidPath: control char or backslash")
    for seg in check_name.split("/"):
        if seg == "" or seg == "." or seg == "..":
            return ("Err", "InvalidPath: invalid segment")
    return ("Ok", None)


def dos_date_time(year: int, month: int, day: int, hour: int, minute: int, second: int):
    if year < 1980:
        return (0, DEFAULT_DOS_DATE)
    y = 2107 - 1980 if year > 2107 else year - 1980
    m = 1 if month < 1 else 12 if month > 12 else month
    d = 1 if day < 1 else 31 if day > 31 else day
    h = 0 if hour < 0 else 23 if hour > 23 else hour
    mi = 0 if minute < 0 else 59 if minute > 59 else minute
    se = 0 if second < 0 else 59 if second > 59 else second
    mod_date = (y << 9) | (m << 5) | d
    mod_time = (h << 11) | (mi << 5) | (se // 2)
    return (mod_time, mod_date)


def write_u16(v: int) -> bytes:
    return struct.pack("<H", v & 0xFFFF)


def write_u32(v: int) -> bytes:
    return struct.pack("<I", v & 0xFFFFFFFF)


def write_u64(v: int) -> bytes:
    return struct.pack("<Q", v & 0xFFFFFFFFFFFFFFFF)


def encode_store_zip(entries: list[dict]):
    seen = set()
    encoded_names = []
    est_data_and_lfh = 0
    est_cd = 0
    for entry in entries:
        res, err = validate_entry_path(entry["name"])
        if res == "Err":
            return ("Err", err)
        if entry["name"] in seen:
            return ("Err", f"InvalidPath: duplicate ZIP entry name: {entry['name']}")
        seen.add(entry["name"])
        name_bytes = entry["name"].encode("utf-8")
        if len(name_bytes) > 65535:
            return ("Err", "InvalidPath: ZIP entry name exceeds 65535 bytes")
        need_z64 = est_data_and_lfh >= 0xFFFFFFFF
        est_data_and_lfh += 30 + len(name_bytes) + len(entry["data"])
        est_cd += 46 + len(name_bytes) + (12 if need_z64 else 0)
        encoded_names.append(name_bytes)
    total_entries = len(entries)
    need_z64_eocd = total_entries >= 0xFFFF or est_cd >= 0xFFFFFFFF or est_data_and_lfh >= 0xFFFFFFFF
    est_total = est_data_and_lfh + est_cd + (76 if need_z64_eocd else 0) + 22
    if est_total > 2147483647:
        return ("Err", "InvalidArchive: encoded ZIP archive exceeds 2 GiB")
    out = bytearray()
    cd_records = []
    cursor = 0
    for entry, name_bytes in zip(entries, encoded_names):
        data = entry["data"]
        size = len(data)
        crc = zlib.crc32(data) & 0xFFFFFFFF
        mod_time = entry.get("mod_time", 0) & 0xFFFF
        mod_date = entry.get("mod_date", DEFAULT_DOS_DATE) & 0xFFFF
        safe_date = DEFAULT_DOS_DATE if mod_date == 0 else mod_date
        lfh_offset = cursor
        out += write_u32(0x04034B50)
        out += write_u16(20)
        out += write_u16(0x0800)
        out += write_u16(0)
        out += write_u16(mod_time)
        out += write_u16(safe_date)
        out += write_u32(crc)
        out += write_u32(size)
        out += write_u32(size)
        out += write_u16(len(name_bytes))
        out += write_u16(0)
        out += name_bytes
        out += data
        cursor += 30 + len(name_bytes) + size
        cd_records.append(
            {
                "name_bytes": name_bytes,
                "crc": crc,
                "size": size,
                "lfh_offset": lfh_offset,
                "mod_time": mod_time,
                "mod_date": safe_date,
            }
        )
    cd_offset = cursor
    cd_size = 0
    for rec in cd_records:
        need_zip64_off = rec["lfh_offset"] >= 0xFFFFFFFF
        extra_len = 12 if need_zip64_off else 0
        ver_needed = 45 if need_zip64_off else 20
        lfh_off_u32 = 0xFFFFFFFF if need_zip64_off else rec["lfh_offset"] & 0xFFFFFFFF
        out += write_u32(0x02014B50)
        out += write_u16(0x0314)
        out += write_u16(ver_needed)
        out += write_u16(0x0800)
        out += write_u16(0)
        out += write_u16(rec["mod_time"])
        out += write_u16(rec["mod_date"])
        out += write_u32(rec["crc"])
        out += write_u32(rec["size"])
        out += write_u32(rec["size"])
        out += write_u16(len(rec["name_bytes"]))
        out += write_u16(extra_len)
        out += write_u16(0)
        out += write_u16(0)
        out += write_u16(0)
        out += write_u32(0x81A40000)
        out += write_u32(lfh_off_u32)
        out += rec["name_bytes"]
        if need_zip64_off:
            out += write_u16(0x0001)
            out += write_u16(8)
            out += write_u64(rec["lfh_offset"])
        cd_size += 46 + len(rec["name_bytes"]) + extra_len
    need_zip64_eocd = total_entries >= 0xFFFF or cd_size >= 0xFFFFFFFF or cd_offset >= 0xFFFFFFFF
    if need_zip64_eocd:
        zip64_eocd_offset = cd_offset + cd_size
        out += write_u32(0x06064B50)
        out += write_u64(44)
        out += write_u16(0x032D)
        out += write_u16(45)
        out += write_u32(0)
        out += write_u32(0)
        out += write_u64(total_entries)
        out += write_u64(total_entries)
        out += write_u64(cd_size)
        out += write_u64(cd_offset)
        out += write_u32(0x07064B50)
        out += write_u32(0)
        out += write_u64(zip64_eocd_offset)
        out += write_u32(1)
    eocd_entries = 0xFFFF if total_entries >= 0xFFFF else total_entries
    eocd_cd_size = 0xFFFFFFFF if cd_size >= 0xFFFFFFFF else cd_size
    eocd_cd_off = 0xFFFFFFFF if cd_offset >= 0xFFFFFFFF else cd_offset
    out += write_u32(0x06054B50)
    out += write_u16(0)
    out += write_u16(0)
    out += write_u16(eocd_entries)
    out += write_u16(eocd_entries)
    out += write_u32(eocd_cd_size)
    out += write_u32(eocd_cd_off)
    out += write_u16(0)
    return ("Ok", bytes(out))


def read_u16(raw: bytes, off: int):
    if off < 0 or len(raw) - off < 2:
        return None
    return raw[off] | (raw[off + 1] << 8)


def read_u32(raw: bytes, off: int):
    if off < 0 or len(raw) - off < 4:
        return None
    return raw[off] | (raw[off + 1] << 8) | (raw[off + 2] << 16) | (raw[off + 3] << 24)


def read_u64_i64(raw: bytes, off: int):
    if off < 0 or len(raw) - off < 8:
        return None
    val = struct.unpack("<Q", raw[off : off + 8])[0]
    if val > I64_MAX:
        return None
    return val


def eocd_candidate_plausible(raw: bytes, pos: int, base_offset: int = 0) -> bool:
    abs_pos = base_offset + pos
    disk_num = read_u16(raw, pos + 4)
    cd_disk = read_u16(raw, pos + 6)
    disk_entries = read_u16(raw, pos + 8)
    entry_count = read_u16(raw, pos + 10)
    cd_size = read_u32(raw, pos + 12)
    cd_offset = read_u32(raw, pos + 16)
    if None in (disk_num, cd_disk, disk_entries, entry_count, cd_size, cd_offset):
        return False
    has_sentinel = (
        disk_num == 0xFFFF
        or cd_disk == 0xFFFF
        or disk_entries == 0xFFFF
        or entry_count == 0xFFFF
        or cd_size == 0xFFFFFFFF
        or cd_offset == 0xFFFFFFFF
    )
    if has_sentinel:
        if pos < 20:
            return False
        loc_pos = pos - 20
        if read_u32(raw, loc_pos) != 0x07064B50:
            return False
        z64_off = read_u64_i64(raw, loc_pos + 8)
        if z64_off is None or z64_off < 0 or z64_off > abs_pos - 76:
            return False
        if z64_off >= base_offset:
            rel = z64_off - base_offset
            if read_u32(raw, rel) != 0x06064B50:
                return False
        return True
    if cd_offset + cd_size > abs_pos:
        return False
    if entry_count == 0:
        return cd_size == 0 and cd_offset == abs_pos
    if cd_size < 46:
        return False
    if cd_offset >= base_offset:
        rel = cd_offset - base_offset
        if read_u32(raw, rel) != 0x02014B50:
            return False
    return True


def find_eocd(raw: bytes, base_offset: int = 0):
    n = len(raw)
    if n < 22:
        return None
    max_back = 65557
    min_pos = n - max_back if n > max_back else 0
    pos = n - 22
    while pos >= min_pos:
        if raw[pos : pos + 4] == b"PK\x05\x06":
            comment_len = read_u16(raw, pos + 20)
            if comment_len is not None and pos + 22 + comment_len == n and eocd_candidate_plausible(raw, pos, base_offset):
                return pos
        if pos == 0:
            break
        pos -= 1
    return None


def verify_lfh_at(entry: dict, buf: bytes, rel_lfh: int):
    if entry["local_header_offset"] < 0:
        return ("Err", "InvalidArchive: negative local_header_offset")
    if rel_lfh < 0 or len(buf) - rel_lfh < 30:
        return ("Err", "TruncatedEntry: truncated ZIP local file header")
    if read_u32(buf, rel_lfh) != 0x04034B50:
        return ("Err", "InvalidArchive: invalid ZIP local file header signature")
    lfh_flags = read_u16(buf, rel_lfh + 6)
    if lfh_flags & 0x2041:
        return ("Err", "InvalidArchive: encrypted ZIP local header")
    if (lfh_flags & 0x0808) != (entry["gp_flags"] & 0x0808):
        return ("Err", "InvalidArchive: ZIP CDFH/LFH general purpose flags mismatch")
    lfh_method = read_u16(buf, rel_lfh + 8)
    if lfh_method != entry["compression_method"]:
        return ("Err", "InvalidArchive: ZIP CDFH/LFH compression method mismatch")
    lfh_crc = read_u32(buf, rel_lfh + 14)
    lfh_comp = read_u32(buf, rel_lfh + 18)
    lfh_uncomp = read_u32(buf, rel_lfh + 22)
    lfh_name_len = read_u16(buf, rel_lfh + 26)
    lfh_extra_len = read_u16(buf, rel_lfh + 28)
    expected_name = entry["name"].encode("utf-8")
    if lfh_name_len != len(expected_name):
        return ("Err", "InvalidArchive: ZIP CDFH/LFH filename length mismatch")
    if len(buf) - rel_lfh - 30 < lfh_name_len:
        return ("Err", "TruncatedEntry: truncated ZIP local header filename")
    name_start = rel_lfh + 30
    if buf[name_start : name_start + lfh_name_len] != expected_name:
        return ("Err", "InvalidArchive: ZIP CDFH/LFH filename mismatch")
    if entry["gp_flags"] & 0x0008:
        if lfh_crc != 0 and lfh_crc != entry["crc32"]:
            return ("Err", "InvalidArchive: ZIP CDFH/LFH CRC-32 mismatch")
        if lfh_comp != 0 and lfh_comp != 0xFFFFFFFF and lfh_comp != entry["compressed_size"]:
            return ("Err", "InvalidArchive: ZIP CDFH/LFH compressed size mismatch")
        if lfh_uncomp != 0 and lfh_uncomp != 0xFFFFFFFF and lfh_uncomp != entry["uncompressed_size"]:
            return ("Err", "InvalidArchive: ZIP CDFH/LFH uncompressed size mismatch")
    else:
        if lfh_crc != entry["crc32"]:
            return ("Err", "InvalidArchive: ZIP CDFH/LFH CRC-32 mismatch")
        if lfh_comp != 0xFFFFFFFF and lfh_comp != entry["compressed_size"]:
            return ("Err", "InvalidArchive: ZIP CDFH/LFH compressed size mismatch")
        if lfh_uncomp != 0xFFFFFFFF and lfh_uncomp != entry["uncompressed_size"]:
            return ("Err", "InvalidArchive: ZIP CDFH/LFH uncompressed size mismatch")
    if lfh_comp == 0xFFFFFFFF or lfh_uncomp == 0xFFFFFFFF:
        return ("Err", "InvalidArchive: ZIP64 LFH not modeled")
    header_len = 30 + lfh_name_len + lfh_extra_len
    verified_data_offset = checked_add_nonneg(entry["local_header_offset"], header_len)
    if verified_data_offset is None:
        return ("Err", "InvalidArchive: ZIP verified data offset overflow")
    return ("Ok", (header_len, verified_data_offset))


def parse_local(raw: bytes):
    eocd_pos = find_eocd(raw)
    if eocd_pos is None:
        return ("Err", "InvalidArchive: missing ZIP End of Central Directory (EOCD)")
    disk_num = read_u16(raw, eocd_pos + 4)
    cd_disk = read_u16(raw, eocd_pos + 6)
    disk_entries = read_u16(raw, eocd_pos + 8)
    entry_count = read_u16(raw, eocd_pos + 10)
    cd_size = read_u32(raw, eocd_pos + 12)
    cd_offset = read_u32(raw, eocd_pos + 16)
    has_sentinel = (
        disk_num == 0xFFFF
        or cd_disk == 0xFFFF
        or disk_entries == 0xFFFF
        or entry_count == 0xFFFF
        or cd_size == 0xFFFFFFFF
        or cd_offset == 0xFFFFFFFF
    )
    if has_sentinel:
        return ("Err", "InvalidArchive: ZIP64 local parse not modeled")
    if disk_num != 0 or cd_disk != 0 or disk_entries != entry_count:
        return ("Err", "InvalidArchive: multi-disk ZIP archives are not supported")
    cd_upper_bound = eocd_pos
    if cd_offset < 0 or cd_size < 0 or cd_size > cd_upper_bound - cd_offset:
        return ("Err", "InvalidArchive: ZIP Central Directory out of bounds")
    cd_end = cd_offset + cd_size
    pos = cd_offset
    entries = []
    spans = []
    seen = set()
    for _ in range(entry_count):
        if cd_end - pos < 46:
            return ("Err", "TruncatedEntry: truncated Central Directory File Header")
        if read_u32(raw, pos) != 0x02014B50:
            return ("Err", "InvalidArchive: invalid Central Directory signature")
        gp_flags = read_u16(raw, pos + 8)
        if gp_flags & 0x2041:
            return ("Err", "InvalidArchive: encrypted ZIP entry is not supported")
        method = read_u16(raw, pos + 10)
        mod_time = read_u16(raw, pos + 12)
        mod_date = read_u16(raw, pos + 14)
        crc = read_u32(raw, pos + 16)
        comp_size = read_u32(raw, pos + 20)
        uncomp_size = read_u32(raw, pos + 24)
        name_len = read_u16(raw, pos + 28)
        extra_len = read_u16(raw, pos + 30)
        comment_len = read_u16(raw, pos + 32)
        disk_start = read_u16(raw, pos + 34)
        lfh_offset = read_u32(raw, pos + 42)
        if disk_start not in (0, 0xFFFF):
            return ("Err", "InvalidArchive: multi-disk ZIP entry is not supported")
        var_total = name_len + extra_len + comment_len
        if cd_end - (pos + 46) < var_total:
            return ("Err", "TruncatedEntry: truncated Central Directory variable fields")
        name_start = pos + 46
        try:
            name = raw[name_start : name_start + name_len].decode("utf-8")
        except UnicodeDecodeError:
            return ("Err", "InvalidPath: ZIP entry filename is not valid UTF-8")
        if comp_size == 0xFFFFFFFF or uncomp_size == 0xFFFFFFFF or lfh_offset == 0xFFFFFFFF or disk_start == 0xFFFF:
            return ("Err", "InvalidArchive: ZIP64 extra not modeled")
        is_empty_dir = name.endswith("/") and method == 0 and comp_size == 0 and uncomp_size == 0
        res, err = validate_entry_path(name, allow_dir=is_empty_dir)
        if res == "Err":
            return ("Err", err)
        if name in seen:
            return ("Err", f"InvalidPath: duplicate ZIP entry name: {name}")
        seen.add(name)
        if method == 0 and comp_size != uncomp_size:
            return ("Err", "InvalidArchive: STORE ZIP entry compressed/uncompressed size mismatch")
        if lfh_offset < 0 or lfh_offset > cd_offset - 30:
            return ("Err", "TruncatedEntry: ZIP local header offset out of bounds")
        prelim = {
            "name": name,
            "compression_method": method,
            "gp_flags": gp_flags,
            "crc32": crc,
            "compressed_size": comp_size,
            "uncompressed_size": uncomp_size,
            "local_header_offset": lfh_offset,
            "data_offset": -1,
            "extra_field_length": extra_len,
            "mod_time": mod_time,
            "mod_date": mod_date,
        }
        res, ver = verify_lfh_at(prelim, raw, lfh_offset)
        if res == "Err":
            return ("Err", ver)
        header_len, data_offset = ver
        lfh_extra_len = header_len - 30 - name_len
        if comp_size < 0 or data_offset > cd_offset or comp_size > cd_offset - data_offset:
            return ("Err", "TruncatedEntry: ZIP entry data exceeds archive bounds")
        spans.append((lfh_offset, data_offset + comp_size))
        entries.append(
            {
                **prelim,
                "data_offset": data_offset,
                "extra_field_length": lfh_extra_len,
            }
        )
        pos += 46 + var_total
    if pos != cd_end:
        return ("Err", "InvalidArchive: ZIP Central Directory has trailing unparsed bytes")
    if len(spans) > 1:
        spans.sort()
        for i in range(1, len(spans)):
            prev, cur = spans[i - 1], spans[i]
            if prev[1] > cur[0]:
                return ("Err", f"InvalidArchive: overlapping ZIP entries detected in Central Directory ({prev[0]}..{prev[1]} overlaps {cur[0]}..{cur[1]})")
    return ("Ok", entries)


def parse_remote_eocd(total_size: int, tail_start: int, tail_bytes: bytes):
    if total_size < 22:
        return ("Err", "InvalidArchive: remote ZIP total_size smaller than minimum EOCD size")
    if tail_start < 0:
        return ("Err", "InvalidArchive: remote ZIP tail_start must be non-negative")
    tail_len = len(tail_bytes)
    tail_end = checked_add_nonneg(tail_start, tail_len)
    if tail_end is None:
        return ("Err", "InvalidArchive: remote ZIP tail window overflows Int64")
    if tail_end != total_size:
        return ("Err", "InvalidArchive: remote ZIP tail window does not end at total_size")
    eocd_rel = find_eocd(tail_bytes, base_offset=tail_start)
    if eocd_rel is None:
        return ("Err", "InvalidArchive: missing ZIP End of Central Directory (EOCD)")
    eocd_abs = tail_start + eocd_rel
    disk_num = read_u16(tail_bytes, eocd_rel + 4)
    cd_disk = read_u16(tail_bytes, eocd_rel + 6)
    disk_entries = read_u16(tail_bytes, eocd_rel + 8)
    entry_count = read_u16(tail_bytes, eocd_rel + 10)
    cd_size = read_u32(tail_bytes, eocd_rel + 12)
    cd_offset = read_u32(tail_bytes, eocd_rel + 16)
    has_sentinel = (
        disk_num == 0xFFFF
        or cd_disk == 0xFFFF
        or disk_entries == 0xFFFF
        or entry_count == 0xFFFF
        or cd_size == 0xFFFFFFFF
        or cd_offset == 0xFFFFFFFF
    )
    if has_sentinel:
        return ("Err", "InvalidArchive: ZIP64 remote parse not modeled")
    if disk_num != 0 or cd_disk != 0 or disk_entries != entry_count:
        return ("Err", "InvalidArchive: multi-disk ZIP archives are not supported")
    cd_upper_bound = eocd_abs
    if entry_count < 0 or cd_offset < 0 or cd_size < 0 or cd_offset > cd_upper_bound or cd_size > cd_upper_bound - cd_offset:
        return ("Err", "InvalidArchive: ZIP Central Directory out of bounds")
    if cd_size <= 0:
        return ("Err", "InvalidArchive: ZIP archive has empty Central Directory")
    cd_end = cd_offset + cd_size
    res, rng = byte_range_new(cd_offset, cd_end - 1)
    if res == "Err":
        return ("Err", rng)
    cd_in_tail = cd_offset >= tail_start and cd_end <= total_size
    return (
        "Ok",
        {
            "total_size": total_size,
            "cd_offset": cd_offset,
            "cd_size": cd_size,
            "cd_upper_bound": cd_upper_bound,
            "entry_count": entry_count,
            "cd_range": rng,
            "cd_in_tail": cd_in_tail,
        },
    )


def parse_remote_central_directory(cd_bytes: bytes, plan: dict):
    if plan["cd_offset"] < 0 or plan["cd_size"] < 0 or plan["entry_count"] < 0:
        return ("Err", "InvalidArchive: invalid remote Central Directory plan")
    if (
        plan["cd_upper_bound"] < 0
        or plan["total_size"] < 0
        or plan["cd_offset"] > plan["cd_upper_bound"]
        or plan["cd_size"] > plan["cd_upper_bound"] - plan["cd_offset"]
        or plan["cd_offset"] > plan["total_size"]
        or plan["cd_size"] > plan["total_size"] - plan["cd_offset"]
    ):
        return ("Err", "InvalidArchive: remote Central Directory plan out of bounds")
    if plan["cd_size"] > 0:
        expected_end = plan["cd_offset"] + plan["cd_size"] - 1
        if plan["cd_range"]["start"] != plan["cd_offset"] or plan["cd_range"]["end_inclusive"] != expected_end:
            return ("Err", "InvalidArchive: remote Central Directory plan range mismatch")
    if len(cd_bytes) != plan["cd_size"]:
        return ("Err", "InvalidArchive: Central Directory slice length mismatch")
    cd_end = len(cd_bytes)
    pos = 0
    entries = []
    spans = []
    seen = set()
    for _ in range(plan["entry_count"]):
        if cd_end - pos < 46:
            return ("Err", "TruncatedEntry: truncated Central Directory File Header")
        if read_u32(cd_bytes, pos) != 0x02014B50:
            return ("Err", "InvalidArchive: invalid Central Directory signature")
        gp_flags = read_u16(cd_bytes, pos + 8)
        if gp_flags & 0x2041:
            return ("Err", "InvalidArchive: encrypted ZIP entry is not supported")
        method = read_u16(cd_bytes, pos + 10)
        if method not in (0, 8):
            return ("Err", f"UnsupportedMethod({method})")
        mod_time = read_u16(cd_bytes, pos + 12)
        mod_date = read_u16(cd_bytes, pos + 14)
        crc = read_u32(cd_bytes, pos + 16)
        comp_size = read_u32(cd_bytes, pos + 20)
        uncomp_size = read_u32(cd_bytes, pos + 24)
        name_len = read_u16(cd_bytes, pos + 28)
        extra_len = read_u16(cd_bytes, pos + 30)
        comment_len = read_u16(cd_bytes, pos + 32)
        disk_start = read_u16(cd_bytes, pos + 34)
        lfh_offset = read_u32(cd_bytes, pos + 42)
        if disk_start not in (0, 0xFFFF):
            return ("Err", "InvalidArchive: multi-disk ZIP entry is not supported")
        var_total = name_len + extra_len + comment_len
        if cd_end - (pos + 46) < var_total:
            return ("Err", "TruncatedEntry: truncated Central Directory variable fields")
        name_start = pos + 46
        try:
            name = cd_bytes[name_start : name_start + name_len].decode("utf-8")
        except UnicodeDecodeError:
            return ("Err", "InvalidPath: ZIP entry filename is not valid UTF-8")
        if comp_size == 0xFFFFFFFF or uncomp_size == 0xFFFFFFFF or lfh_offset == 0xFFFFFFFF or disk_start == 0xFFFF:
            return ("Err", "InvalidArchive: ZIP64 extra not modeled")
        is_empty_dir = name.endswith("/") and method == 0 and comp_size == 0 and uncomp_size == 0
        res, err = validate_entry_path(name, allow_dir=is_empty_dir)
        if res == "Err":
            return ("Err", err)
        if name in seen:
            return ("Err", f"InvalidPath: duplicate ZIP entry name: {name}")
        seen.add(name)
        if method == 0 and comp_size != uncomp_size:
            return ("Err", "InvalidArchive: STORE ZIP entry compressed/uncompressed size mismatch")
        if lfh_offset < 0 or lfh_offset > plan["cd_offset"] - 30:
            return ("Err", "TruncatedEntry: ZIP local header offset out of bounds")
        avail_before_cd = plan["cd_offset"] - lfh_offset - 30
        if avail_before_cd < name_len or comp_size > avail_before_cd - name_len:
            return ("Err", "TruncatedEntry: ZIP entry data exceeds archive bounds")
        min_end = lfh_offset + 30 + name_len + comp_size
        spans.append((lfh_offset, min_end))
        entries.append(
            {
                "name": name,
                "compression_method": method,
                "gp_flags": gp_flags,
                "crc32": crc,
                "compressed_size": comp_size,
                "uncompressed_size": uncomp_size,
                "local_header_offset": lfh_offset,
                "data_offset": -1,
                "extra_field_length": extra_len,
                "mod_time": mod_time,
                "mod_date": mod_date,
            }
        )
        pos += 46 + var_total
    if pos != cd_end:
        return ("Err", "InvalidArchive: ZIP Central Directory has trailing unparsed bytes")
    if len(spans) > 1:
        spans.sort()
        for i in range(1, len(spans)):
            prev, cur = spans[i - 1], spans[i]
            if prev[1] > cur[0]:
                return ("Err", f"InvalidArchive: overlapping ZIP entries detected in Central Directory ({prev[0]}..{prev[1]} overlaps {cur[0]}..{cur[1]})")
    return ("Ok", entries)


def validate_data_offset_bounds(entry: dict, verified_data_offset: int, cd_offset: int):
    name_len = len(entry["name"].encode("utf-8"))
    min_data_offset = checked_add_nonneg(entry["local_header_offset"], 30 + name_len)
    if min_data_offset is None:
        return ("Err", "TruncatedEntry: ZIP entry data exceeds Central Directory boundary")
    if verified_data_offset < min_data_offset:
        return ("Err", "TruncatedEntry: ZIP entry data offset precedes LFH filename/extra field")
    if entry["data_offset"] >= 0 and verified_data_offset != entry["data_offset"]:
        return ("Err", "TruncatedEntry: ZIP entry data offset disagrees with parsed LFH")
    if cd_offset >= 0:
        if verified_data_offset > cd_offset or entry["compressed_size"] < 0 or entry["compressed_size"] > cd_offset - verified_data_offset:
            return ("Err", "TruncatedEntry: ZIP entry data exceeds Central Directory boundary")
    return ("Ok", None)


def plan_entry_fetch(entry: dict, total_size: int, lfh_extra_slack: int = 256, cd_offset: int = -1):
    if entry["local_header_offset"] < 0 or total_size <= entry["local_header_offset"]:
        return ("Err", "InvalidArchive: invalid local_header_offset for total_size")
    if lfh_extra_slack < 0:
        return ("Err", "InvalidArchive: lfh_extra_slack must be non-negative")
    if entry["compressed_size"] < 0 or entry["extra_field_length"] < 0:
        return ("Err", "InvalidArchive: ZIP entry has negative size or extra field length")
    name_len = len(entry["name"].encode("utf-8"))
    if cd_offset >= 0:
        min_header_len = 30 + name_len
        if (
            cd_offset < entry["local_header_offset"]
            or cd_offset - entry["local_header_offset"] < min_header_len
            or entry["compressed_size"] > cd_offset - entry["local_header_offset"] - min_header_len
        ):
            return ("Err", "TruncatedEntry: ZIP entry data exceeds Central Directory boundary")
    max_end = cd_offset - 1 if cd_offset >= 0 and cd_offset < total_size else total_size - 1
    if max_end < entry["local_header_offset"]:
        return ("Err", "TruncatedEntry: ZIP entry data exceeds Central Directory boundary")
    avail = max_end - entry["local_header_offset"]
    base_span = 30 + name_len + entry["extra_field_length"]
    core_span = checked_add_nonneg(base_span, entry["compressed_size"])
    if core_span is None:
        core_span = I64_MAX
    span = checked_add_nonneg(core_span, lfh_extra_slack)
    if span is None:
        span = I64_MAX
    end_inclusive = max_end if span - 1 > avail else entry["local_header_offset"] + (span - 1)
    return byte_range_new(entry["local_header_offset"], end_inclusive)


def plan_lfh_header_probe(entry: dict, total_size: int):
    if entry["local_header_offset"] < 0 or total_size < 0:
        return ("Err", "InvalidArchive: invalid local_header_offset or total_size")
    name_len = len(entry["name"].encode("utf-8"))
    header_min = 30 + name_len
    end_exclusive = checked_add_nonneg(entry["local_header_offset"], header_min)
    if end_exclusive is None:
        return ("Err", "InvalidArchive: LFH header probe offset overflow")
    if end_exclusive > total_size:
        return ("Err", "TruncatedEntry: ZIP LFH header exceeds remote archive total_size")
    return byte_range_new(entry["local_header_offset"], end_exclusive - 1)


def parse_lfh_data_offset(entry: dict, lfh_bytes: bytes, cd_offset: int = -1):
    res, ver = verify_lfh_at(entry, lfh_bytes, 0)
    if res == "Err":
        return ("Err", ver)
    _, verified_data_offset = ver
    res, err = validate_data_offset_bounds(entry, verified_data_offset, cd_offset)
    if res == "Err":
        return ("Err", err)
    return ("Ok", verified_data_offset)


def extract_from_lfh_window(entry: dict, window_start: int, window_bytes: bytes, max_output_bytes: int = 67108864, cd_offset: int = -1):
    if window_start < 0 or entry["local_header_offset"] < window_start:
        return ("Err", "InvalidArchive: window_start does not cover local_header_offset")
    rel_lfh_i64 = entry["local_header_offset"] - window_start
    win_len = len(window_bytes)
    if rel_lfh_i64 > win_len:
        return ("Err", "TruncatedEntry: ZIP local header starts past fetched window")
    rel_lfh = rel_lfh_i64
    res, ver = verify_lfh_at(entry, window_bytes, rel_lfh)
    if res == "Err":
        return ("Err", ver)
    header_len, verified_data_offset = ver
    if entry["compressed_size"] < 0 or entry["uncompressed_size"] < 0:
        return ("Err", "InvalidArchive: negative ZIP entry size")
    res, err = validate_data_offset_bounds(entry, verified_data_offset, cd_offset)
    if res == "Err":
        return ("Err", err)
    if entry["compression_method"] == 0 and entry["compressed_size"] != entry["uncompressed_size"]:
        return ("Err", "InvalidArchive: STORE ZIP entry compressed/uncompressed size mismatch")
    rel_data_i64 = rel_lfh_i64 + header_len
    if rel_data_i64 > win_len or entry["compressed_size"] > win_len - rel_data_i64:
        return ("Err", f"TruncatedEntry: fetched LFH window too small for ZIP entry {entry['name']}")
    rel_data = rel_data_i64
    comp_len = entry["compressed_size"]
    slice_data = window_bytes[rel_data : rel_data + comp_len]
    if entry["compression_method"] == 0:
        if max_output_bytes >= 0 and entry["compressed_size"] > max_output_bytes:
            return ("Err", "DecompressError: LimitExceeded")
        plain = slice_data
    elif entry["compression_method"] == 8:
        try:
            d = zlib.decompressobj(-15)
            plain = d.decompress(slice_data) + d.flush()
        except zlib.error:
            return ("Err", "DecompressError")
        if len(slice_data) - len(d.unused_data) != comp_len:
            return ("Err", "InvalidArchive: ZIP DEFLATE entry has trailing bytes")
    else:
        return ("Err", f"UnsupportedMethod({entry['compression_method']})")
    if len(plain) != entry["uncompressed_size"]:
        return ("Err", "TruncatedEntry: ZIP entry uncompressed size mismatch")
    if (zlib.crc32(plain) & 0xFFFFFFFF) != entry["crc32"]:
        return ("Err", "ChecksumMismatch: ZIP entry CRC-32 mismatch")
    return ("Ok", (plain, verified_data_offset))


def plan_store_member_range(entry: dict, verified_data_offset: int, member_offset: int, member_length: int, cd_offset: int = -1):
    if entry["compression_method"] != 0:
        return ("Err", f"UnsupportedMethod({entry['compression_method']})")
    if (
        verified_data_offset < 0
        or entry["compressed_size"] < 0
        or member_offset < 0
        or member_length <= 0
        or member_offset > entry["compressed_size"]
        or member_length > entry["compressed_size"] - member_offset
    ):
        return ("Err", "TruncatedEntry: remote STORE member range out of bounds")
    res, err = validate_data_offset_bounds(entry, verified_data_offset, cd_offset)
    if res == "Err":
        return ("Err", err)
    start = checked_add_nonneg(verified_data_offset, member_offset)
    if start is None:
        return ("Err", "TruncatedEntry: remote STORE member start offset overflow")
    end_inclusive = checked_add_nonneg(start, member_length - 1)
    if end_inclusive is None:
        return ("Err", "TruncatedEntry: remote STORE member end offset overflow")
    return byte_range_new(start, end_inclusive)


def make_lfh(name: str, extra: bytes = b"", data: bytes = b"", crc: int = 0, method: int = 0, flags: int = 0x0800) -> bytes:
    nb = name.encode("utf-8")
    return struct.pack(
        "<IHHHHHIIIHH",
        0x04034B50,
        20,
        flags,
        method,
        0,
        DEFAULT_DOS_DATE,
        crc,
        len(data),
        len(data),
        len(nb),
        len(extra),
    ) + nb + extra + data


def make_cdfh(name: str, lfh_offset: int, extra: bytes = b"", data_len: int = 0, crc: int = 0, method: int = 0, flags: int = 0x0800) -> bytes:
    nb = name.encode("utf-8")
    return struct.pack(
        "<IHHHHHHIIIHHHHHII",
        0x02014B50,
        0x0314,
        20,
        flags,
        method,
        0,
        DEFAULT_DOS_DATE,
        crc,
        data_len,
        data_len,
        len(nb),
        len(extra),
        0,
        0,
        0,
        0x81A40000,
        lfh_offset,
    ) + nb + extra


def make_eocd(entries: int, cd_size: int, cd_offset: int) -> bytes:
    return struct.pack("<IHHHHIIH", 0x06054B50, 0, 0, entries, entries, cd_size, cd_offset, 0)


def build_overlap_zip() -> bytes:
    a = make_lfh("a", b"X" * 20)
    b = make_lfh("b")
    raw = bytearray(a)
    raw[40 : 40 + len(b)] = b
    cd = make_cdfh("a", 0) + make_cdfh("b", 40)
    raw += cd + make_eocd(2, len(cd), 71)
    assert len(raw) == 187
    return bytes(raw)


def build_extra_mismatch_zip() -> bytes:
    lfh = make_lfh("a", b"Y" * 300, b"0123456789")
    cd = make_cdfh("a", 0, data_len=10)
    raw = lfh + cd + make_eocd(1, len(cd), len(lfh))
    assert len(raw) == 410
    return raw


def build_bounds_zip() -> bytes:
    lfh = make_lfh("a", b"Y" * 100, b"0123456789")
    raw = bytearray(lfh[:119])
    cd = make_cdfh("a", 0, data_len=10)
    raw[50 : 50 + len(cd)] = cd
    raw[97:119] = make_eocd(1, len(cd), 50)
    assert len(raw) == 119
    return bytes(raw)


def check_byte_range_and_arithmetic() -> None:
    for start, end, ok in [
        (0, 0, True),
        (0, 1, True),
        (5, 5, True),
        (0, I64_MAX - 1, True),
        (1, I64_MAX - 1, True),
        (-1, 0, False),
        (5, 4, False),
        (0, I64_MAX, False),
        (I64_MAX, I64_MAX, False),
    ]:
        res, r = byte_range_new(start, end)
        eq(res, "Ok" if ok else "Err", f"ByteRange({start},{end})")
        if ok:
            eq(byte_range_length(r), end - start + 1, "range length")
            eq(byte_range_header(r), f"bytes={start}-{end}", "range header")
    for a, b, expected in [
        (0, 0, 0),
        (1, 2, 3),
        (I64_MAX, 0, I64_MAX),
        (I64_MAX, 1, None),
        (I64_MAX - 1, 1, I64_MAX),
        (-1, 1, None),
        (1, -1, None),
    ]:
        eq(checked_add_nonneg(a, b), expected, f"checked_add({a},{b})")
    smt_len = """
(set-logic QF_LIA)
(declare-const s Int)
(declare-const e Int)
(assert (and (>= s 0) (<= s e) (<= e 9223372036854775806)))
(assert (not (and (>= (+ (- e s) 1) 1)
                  (= (+ s (+ (- e s) 1) -1) e)
                  (<= (+ (- e s) 1) 9223372036854775807))))
(check-sat)
"""
    z3_prove_unsat(smt_len)
    smt_add = """
(set-logic QF_LIA)
(declare-const a Int)
(declare-const b Int)
(assert (and (>= a 0) (>= b 0)))
(assert (not (= (> b (- 9223372036854775807 a)) (> (+ a b) 9223372036854775807))))
(check-sat)
"""
    z3_prove_unsat(smt_add)
    for total, tail, expected in [
        (22, 22, (0, 21)),
        (22, 23, (0, 21)),
        (23, 22, (1, 22)),
        (100, 22, (78, 99)),
        (100, 100, (0, 99)),
        (100, 200, (0, 99)),
        (I64_MAX, 22, (I64_MAX - 22, I64_MAX - 1)),
    ]:
        res, r = plan_tail_probe(total, tail)
        require(res == "Ok", f"plan_tail_probe({total},{tail}) failed: {r}")
        eq((r["start"], r["end_inclusive"]), expected, f"plan_tail_probe({total},{tail})")
    require(plan_tail_probe(21, 22)[0] == "Err", "total_size 21")
    require(plan_tail_probe(22, 21)[0] == "Err", "tail_bytes 21")
    require(plan_tail_probe(-1, 22)[0] == "Err", "negative total_size")


def check_paths_and_encode() -> None:
    valid = ["a", "a/b", "a/b.txt", "a..b", "ab:foo", "1:foo", "é", "a b", "dir/file"]
    for name in valid:
        eq(validate_entry_path(name)[0], "Ok", f"valid path {name!r}")
    invalid = [
        "",
        "/a",
        "C:foo",
        "c:foo",
        "a\\b",
        "a//b",
        "a/./b",
        "a/../b",
        ".",
        "..",
        "a/",
        "a\x00b",
        "a\x1fb",
        "a\x7fb",
        "a\x80b",
        "a\x9fb",
    ]
    for name in invalid:
        eq(validate_entry_path(name)[0], "Err", f"invalid path {name!r}")
    eq(validate_entry_path("dir/", allow_dir=True)[0], "Ok", "dir allowed")
    eq(validate_entry_path("dir/", allow_dir=False)[0], "Err", "dir not allowed")
    eq(validate_entry_path("/", allow_dir=True)[0], "Err", "root dir invalid")
    eq(validate_entry_path("dir//", allow_dir=True)[0], "Err", "double dir slash")
    for args, expected in [
        ((1979, 1, 1, 0, 0, 0), (0, DEFAULT_DOS_DATE)),
        ((1980, 1, 1, 0, 0, 0), (0, DEFAULT_DOS_DATE)),
        ((2107, 12, 31, 23, 59, 59), ((23 << 11) | (59 << 5) | 29, (127 << 9) | (12 << 5) | 31)),
        ((2108, 12, 31, 23, 59, 59), ((23 << 11) | (59 << 5) | 29, (127 << 9) | (12 << 5) | 31)),
        ((2026, 0, 0, -1, -1, -1), ((0 << 11) | (0 << 5) | 0, ((2026 - 1980) << 9) | (1 << 5) | 1)),
        ((2026, 13, 32, 24, 60, 60), ((23 << 11) | (59 << 5) | 29, ((2026 - 1980) << 9) | (12 << 5) | 31)),
    ]:
        eq(dos_date_time(*args), expected, f"dos_date_time{args}")
    res, empty = encode_store_zip([])
    require(res == "Ok" and len(empty) == 22, "empty zip")
    eq(parse_local(empty), ("Ok", []), "local empty zip")
    entries = [
        {"name": "a.txt", "data": b"hello", "mod_time": 0, "mod_date": 0},
        {"name": "dir/b.bin", "data": bytes(range(256)), "mod_time": 0x1234, "mod_date": 0x5678},
        {"name": "empty", "data": b"", "mod_time": 0, "mod_date": DEFAULT_DOS_DATE},
    ]
    res, z1 = encode_store_zip(entries)
    require(res == "Ok", f"encode failed: {z1}")
    res2, z2 = encode_store_zip(entries)
    eq(z1, z2, "deterministic encode")
    res, parsed = parse_local(z1)
    require(res == "Ok", f"local parse failed: {parsed}")
    eq([e["name"] for e in parsed], [e["name"] for e in entries], "names")
    for e, orig in zip(parsed, entries):
        eq(e["compression_method"], 0, "method")
        eq(e["gp_flags"], 0x0800, "flags")
        eq(e["extra_field_length"], 0, "lfh extra len")
        eq(e["data_offset"], e["local_header_offset"] + 30 + len(e["name"].encode()), "data offset")
        eq(e["crc32"], zlib.crc32(orig["data"]) & 0xFFFFFFFF, "crc")
        eq(e["compressed_size"], len(orig["data"]), "size")
        eq(z1[e["data_offset"] : e["data_offset"] + e["compressed_size"]], orig["data"], "data slice")
    require(encode_store_zip([{"name": "a", "data": b"1"}, {"name": "a", "data": b"2"}])[0] == "Err", "duplicate name")
    require(encode_store_zip([{"name": "../a", "data": b"1"}])[0] == "Err", "invalid path encode")
    require(encode_store_zip([{"name": "a" * 65536, "data": b""}])[0] == "Err", "long name")


def check_remote_plan() -> None:
    entries = [
        {"name": "a.txt", "data": b"hello", "mod_time": 0, "mod_date": DEFAULT_DOS_DATE},
        {"name": "dir/b.bin", "data": bytes(range(256)), "mod_time": 0, "mod_date": DEFAULT_DOS_DATE},
    ]
    res, raw = encode_store_zip(entries)
    require(res == "Ok", f"encode failed: {raw}")
    res, tail = plan_tail_probe(len(raw))
    require(res == "Ok", f"tail probe failed: {tail}")
    tail_bytes = raw[tail["start"] : tail["end_inclusive"] + 1]
    res, plan = parse_remote_eocd(len(raw), tail["start"], tail_bytes)
    require(res == "Ok", f"remote eocd failed: {plan}")
    cd_bytes = raw[plan["cd_offset"] : plan["cd_offset"] + plan["cd_size"]]
    res, remote_entries = parse_remote_central_directory(cd_bytes, plan)
    require(res == "Ok", f"remote cd failed: {remote_entries}")
    res, local_entries = parse_local(raw)
    require(res == "Ok", f"local parse failed: {local_entries}")
    eq(len(remote_entries), len(local_entries), "remote/local count")
    for re, le in zip(remote_entries, local_entries):
        eq(re["name"], le["name"], "name")
        eq(re["local_header_offset"], le["local_header_offset"], "lfh offset")
        eq(re["extra_field_length"], le["extra_field_length"], "extra len")
        eq(re["compressed_size"], le["compressed_size"], "comp size")
        res, rng = plan_entry_fetch(re, len(raw), cd_offset=plan["cd_offset"])
        require(res == "Ok", f"plan_entry_fetch failed: {rng}")
        eq(rng["start"], re["local_header_offset"], "fetch start")
        require(rng["end_inclusive"] >= le["data_offset"] + le["compressed_size"] - 1, "fetch covers data")
        res, off = parse_lfh_data_offset(re, raw[re["local_header_offset"] : re["local_header_offset"] + 30 + len(re["name"].encode())], cd_offset=plan["cd_offset"])
        require(res == "Ok" and off == le["data_offset"], f"parse_lfh_data_offset: {off}")
        res, extracted = extract_from_lfh_window(re, rng["start"], raw[rng["start"] : rng["end_inclusive"] + 1], cd_offset=plan["cd_offset"])
        require(res == "Ok", f"extract failed: {extracted}")
        eq(extracted[0], entries[0]["data"] if re["name"] == "a.txt" else entries[1]["data"], "extracted data")
        res, member = plan_store_member_range(re, off, 0, re["compressed_size"], cd_offset=plan["cd_offset"])
        require(res == "Ok", f"member range failed: {member}")
        eq(member["start"], off, "member start")
        eq(member["end_inclusive"], off + re["compressed_size"] - 1, "member end")
    # plan_entry_fetch boundary/error cases
    e = local_entries[0]
    require(plan_entry_fetch(e, len(raw), lfh_extra_slack=-1)[0] == "Err", "negative slack")
    require(plan_entry_fetch(e, e["local_header_offset"])[0] == "Err", "total_size <= lfh_offset")
    bad = dict(e)
    bad["compressed_size"] = -1
    require(plan_entry_fetch(bad, len(raw))[0] == "Err", "negative comp size")
    bad = dict(e)
    bad["extra_field_length"] = -1
    require(plan_entry_fetch(bad, len(raw))[0] == "Err", "negative extra len")
    require(plan_entry_fetch(e, len(raw), cd_offset=e["local_header_offset"] + 30)[0] == "Err", "cd boundary too small")
    require(plan_lfh_header_probe(e, len(raw))[0] == "Ok", "lfh probe")
    require(plan_lfh_header_probe(e, e["local_header_offset"] + 30 + len(e["name"].encode()) - 1)[0] == "Err", "lfh probe too small")
    require(plan_store_member_range(e, e["data_offset"], 0, 0)[0] == "Err", "zero member length")
    require(plan_store_member_range(e, e["data_offset"], e["compressed_size"], 1)[0] == "Err", "member past end")
    require(plan_store_member_range(e, e["data_offset"], 0, e["compressed_size"] + 1)[0] == "Err", "member too long")
    # plan_entry_fetch coverage proof
    smt = """
(set-logic QF_LIA)
(declare-const lfh Int)
(declare-const total Int)
(declare-const name_len Int)
(declare-const extra Int)
(declare-const comp Int)
(declare-const slack Int)
(declare-const cd Int)
(assert (and (>= lfh 0) (> total lfh) (>= name_len 0) (>= extra 0) (>= comp 0) (>= slack 0) (>= cd 0)))
(define-fun max_end () Int (ite (and (>= cd 0) (< cd total)) (- cd 1) (- total 1)))
(assert (>= max_end lfh))
(define-fun avail () Int (- max_end lfh))
(define-fun base_span () Int (+ 30 name_len extra))
(define-fun core_span () Int (+ base_span comp))
(define-fun span () Int (+ core_span slack))
(define-fun end () Int (ite (> (- span 1) avail) max_end (+ lfh (- span 1))))
(assert (not (and (>= end lfh) (<= end max_end)
                  (=> (<= (- span 1) avail) (>= end (+ lfh (- (+ base_span comp) 1)))))))
(check-sat)
"""
    z3_prove_unsat(smt)


def check_counterexamples(h: Harness) -> None:
    overlap = build_overlap_zip()
    res, local_err = parse_local(overlap)
    require(res == "Err" and "overlapping" in local_err, f"overlap local: {res} {local_err}")
    res, tail = plan_tail_probe(len(overlap))
    require(res == "Ok", "overlap tail")
    res, plan = parse_remote_eocd(len(overlap), tail["start"], overlap[tail["start"] : tail["end_inclusive"] + 1])
    require(res == "Ok", f"overlap eocd: {plan}")
    res, remote_entries = parse_remote_central_directory(overlap[plan["cd_offset"] : plan["cd_offset"] + plan["cd_size"]], plan)
    require(res == "Ok" and len(remote_entries) == 2, f"overlap remote: {res} {remote_entries}")
    res, off = parse_lfh_data_offset(remote_entries[0], overlap, cd_offset=plan["cd_offset"])
    require(res == "Ok" and off == 51, f"overlap remote data offset: {off}")
    h.counterexample(
        "zip-remote-overlap-ignores-lfh-extra",
        input_desc="187B ZIP: entry A LFH@0 extra_len=20 (span 0..51), entry B LFH@40..71, CD@71",
        actual=f"local parse => Err({local_err}); remote parse => Ok(2); parse_lfh_data_offset(A)={off} (overlaps B LFH@40)",
        expected="remote Central Directory overlap check rejects the archive like local ZipArchive::parse",
        invariant="remote overlap spans must include LFH extra_field_length, not only 30+name_len+compressed_size",
        severity="high",
        source="zip/range_plan.mbt parse_remote_central_directory min_end vs zip/zip.mbt parse entry_spans",
        evidence="OVERLAP_LOCAL_ERR InvalidArchive(\"overlapping ZIP entries detected in Central Directory (0..51 overlaps 40..71)\"); OVERLAP_REMOTE_OK count=2; OVERLAP_REMOTE_A_DATA_OFF=51",
    )
    mismatch = build_extra_mismatch_zip()
    res, local_entries = parse_local(mismatch)
    require(res == "Ok", f"mismatch local: {local_entries}")
    le = local_entries[0]
    eq(le["extra_field_length"], 300, "local extra len")
    eq(le["data_offset"], 331, "local data offset")
    res, tail = plan_tail_probe(len(mismatch))
    require(res == "Ok", "mismatch tail")
    res, plan = parse_remote_eocd(len(mismatch), tail["start"], mismatch[tail["start"] : tail["end_inclusive"] + 1])
    require(res == "Ok", f"mismatch eocd: {plan}")
    res, remote_entries = parse_remote_central_directory(mismatch[plan["cd_offset"] : plan["cd_offset"] + plan["cd_size"]], plan)
    require(res == "Ok", f"mismatch remote: {remote_entries}")
    re = remote_entries[0]
    eq(re["extra_field_length"], 0, "remote extra len")
    res, rng = plan_entry_fetch(re, len(mismatch), cd_offset=plan["cd_offset"])
    require(res == "Ok", f"mismatch fetch plan: {rng}")
    eq((rng["start"], rng["end_inclusive"]), (0, 296), "mismatch fetch range")
    res, ext = extract_from_lfh_window(re, rng["start"], mismatch[rng["start"] : rng["end_inclusive"] + 1], cd_offset=plan["cd_offset"])
    require(res == "Err" and "fetched LFH window too small" in ext, f"mismatch extract: {res} {ext}")
    h.counterexample(
        "zip-remote-extra-field-length-semantics",
        input_desc="410B ZIP: LFH extra_len=300, CDFH extra_len=0, data 10B, cd_offset=341",
        actual=f"local extra_field_length={le['extra_field_length']}, data_offset={le['data_offset']}; remote extra_field_length={re['extra_field_length']}; plan_entry_fetch default slack => {rng['start']}..{rng['end_inclusive']}; extract => Err({ext})",
        expected="remote ZipEntryMeta.extra_field_length has the same LFH-extra semantics as local parse, so default fetch covers data_offset=331",
        invariant="ZipEntryMeta.extra_field_length must describe LFH extra length for both local and remote parsers",
        severity="high",
        source="zip/range_plan.mbt parse_remote_central_directory extra_field_length: extra_len vs zip/zip.mbt parse extra_field_length: lfh_extra_len",
        evidence="LOCAL_EXTRA=300 LOCAL_DATA_OFF=331; REMOTE_EXTRA=0; REMOTE_FETCH_RANGE=0..296; REMOTE_EXTRACT_ERR TruncatedEntry(\"fetched LFH window too small for ZIP entry a\")",
    )
    bounds = build_bounds_zip()
    res, local_err = parse_local(bounds)
    require(res == "Err" and "exceeds archive bounds" in local_err, f"bounds local: {res} {local_err}")
    res, tail = plan_tail_probe(len(bounds))
    require(res == "Ok", "bounds tail")
    res, plan = parse_remote_eocd(len(bounds), tail["start"], bounds[tail["start"] : tail["end_inclusive"] + 1])
    require(res == "Ok", f"bounds eocd: {plan}")
    res, remote_entries = parse_remote_central_directory(bounds[plan["cd_offset"] : plan["cd_offset"] + plan["cd_size"]], plan)
    require(res == "Ok" and len(remote_entries) == 1, f"bounds remote: {res} {remote_entries}")
    h.counterexample(
        "zip-remote-cd-bounds-ignore-lfh-extra",
        input_desc="119B ZIP: LFH@0 name 'a' extra_len=100 comp_size=10, CD@50 (LFH extra would push data to 131 > cd_offset)",
        actual=f"local parse => Err({local_err}); remote parse => Ok(1)",
        expected="remote Central Directory bounds check rejects data that would exceed cd_offset once LFH extra is accounted for",
        invariant="remote CD bounds must reserve LFH extra_field_length, not only 30+name_len+compressed_size",
        severity="medium",
        source="zip/range_plan.mbt parse_remote_central_directory avail_before_cd/min_end",
        evidence="BOUNDS_LOCAL_ERR TruncatedEntry(\"ZIP entry data exceeds archive bounds: a\"); BOUNDS_REMOTE_OK count=1",
    )
    res, empty = encode_store_zip([])
    require(res == "Ok" and len(empty) == 22, "empty zip encode")
    res, local_empty = parse_local(empty)
    require(res == "Ok" and local_empty == [], "empty zip local")
    res, tail = plan_tail_probe(len(empty))
    require(res == "Ok", "empty tail")
    res, err = parse_remote_eocd(len(empty), tail["start"], empty[tail["start"] : tail["end_inclusive"] + 1])
    require(res == "Err" and "empty Central Directory" in err, f"empty remote: {res} {err}")
    h.counterexample(
        "zip-remote-rejects-empty-archive",
        input_desc="22B valid empty ZIP (encode_store_zip([]))",
        actual=f"local parse => Ok(0 entries); remote parse_remote_eocd => Err({err})",
        expected="remote parser accepts a valid empty ZIP like local ZipArchive::parse",
        invariant="local and remote ZIP parsers agree on valid empty archives",
        severity="low",
        source="zip/range_plan.mbt parse_remote_eocd cd_size <= 0 check vs zip/zip.mbt parse",
        evidence="EMPTY_LEN=22; EMPTY_LOCAL_OK count=0; EMPTY_REMOTE_ERR InvalidArchive(\"ZIP archive has empty Central Directory\")",
    )


def main() -> None:
    h = Harness("zip invariants")
    h.check("ByteRange/checked_add_nonneg/plan_tail_probe + z3 proofs", check_byte_range_and_arithmetic)
    h.check("path validation + encode_store_zip determinism/roundtrip", check_paths_and_encode)
    h.check("remote EOCD/CD planning + plan_entry_fetch + z3 coverage proof", check_remote_plan)
    h.check("ZIP remote/local counterexamples", lambda: check_counterexamples(h))
    main_exit(h)


if __name__ == "__main__":
    main()
