"""Models for gzip/crc32.mbt, gzip/deflate.mbt, gzip/inflate.mbt, gzip/gzip.mbt."""

from __future__ import annotations

import struct
import zlib

from checklib import Harness, eq, main_exit, require, rng

I32_MAX = 2147483647

LEN_BASE = [3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258]
LEN_EXTRA = [0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0]
DIST_BASE = [1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193, 257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097, 6145, 8193, 12289, 16385, 24577]
DIST_EXTRA = [0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13]


def make_crc32_table() -> list[int]:
    table = []
    for i in range(256):
        c = i
        for _ in range(8):
            if c & 1:
                c = 0xEDB88320 ^ (c >> 1)
            else:
                c >>= 1
        table.append(c & 0xFFFFFFFF)
    return table


CRC32_TABLE = make_crc32_table()


def crc32(data: bytes) -> int:
    state = 0xFFFFFFFF
    for b in data:
        idx = (state ^ b) & 0xFF
        state = CRC32_TABLE[idx] ^ (state >> 8)
    return (state ^ 0xFFFFFFFF) & 0xFFFFFFFF


def crc32_incremental(chunks: list[bytes]) -> int:
    state = 0xFFFFFFFF
    for chunk in chunks:
        for b in chunk:
            idx = (state ^ b) & 0xFF
            state = CRC32_TABLE[idx] ^ (state >> 8)
    return (state ^ 0xFFFFFFFF) & 0xFFFFFFFF


def build_len_packed_lut() -> list[int]:
    lut = [0] * 259
    for length in range(3, 258):
        for idx in range(28):
            base = LEN_BASE[idx]
            extra_bits = LEN_EXTRA[idx]
            span = 1 << extra_bits
            if base <= length < base + span:
                sym = 257 + idx
                extra = length - base
                lut[length] = sym | (extra << 9) | (extra_bits << 16)
                break
    lut[258] = 285
    return lut


def build_dist_lo_lut() -> list[int]:
    lut = [0] * 256
    for dist in range(1, 257):
        for idx in range(16):
            base = DIST_BASE[idx]
            extra_bits = DIST_EXTRA[idx]
            span = 1 << extra_bits
            if base <= dist < base + span:
                extra = dist - base
                lut[dist - 1] = idx | (extra << 5) | (extra_bits << 19)
                break
    return lut


def build_dist_hi_lut() -> list[int]:
    lut = [0] * 256
    for hi in range(2, 256):
        sample_dist = (hi << 7) + 1
        found = 29
        for idx in range(16, 30):
            base = DIST_BASE[idx]
            extra_bits = DIST_EXTRA[idx]
            span = 1 << extra_bits
            if base <= sample_dist < base + span:
                found = idx
                break
        lut[hi] = found
    return lut


LEN_PACKED_LUT = build_len_packed_lut()
DIST_LO_LUT = build_dist_lo_lut()
DIST_HI_LUT = build_dist_hi_lut()


def encode_dist_packed(dist: int) -> int:
    if dist <= 256:
        return DIST_LO_LUT[dist - 1]
    d_sym = DIST_HI_LUT[(dist - 1) >> 7]
    d_extra = dist - DIST_BASE[d_sym]
    d_bits = DIST_EXTRA[d_sym]
    return d_sym | (d_extra << 5) | (d_bits << 19)


def build_huffman_into(lengths: list[int], num_syms: int, allow_empty: bool = False, allow_single_symbol: bool = True):
    counts = [0] * 16
    total_syms = 0
    max_len = 0
    for i in range(num_syms):
        l = lengths[i]
        if l < 0 or l > 15:
            return ("Err", "invalid Huffman code length")
        if l > 0:
            counts[l] += 1
            total_syms += 1
            max_len = max(max_len, l)
    if total_syms == 0:
        if allow_empty:
            return ("Ok", counts, 0, 0)
        return ("Err", "empty Huffman code tree")
    left = 1
    for length in range(1, 16):
        left = (left << 1) - counts[length]
        if left < 0:
            return ("Err", "oversubscribed Huffman code tree")
    if left > 0 and not (allow_single_symbol and total_syms == 1 and counts[1] == 1):
        return ("Err", "incomplete Huffman code tree")
    return ("Ok", counts, max_len, total_syms)


def compute_code_lengths_into(freqs: list[int], num_syms: int, max_bits: int) -> list[int]:
    lens = [0] * num_syms
    syms = []
    weights = []
    for sym in range(num_syms):
        f = freqs[sym]
        if f > 0:
            syms.append(sym)
            weights.append(f)
    n = len(syms)
    if n == 0:
        return lens
    if n == 1:
        only = syms[0]
        other = 1 if only == 0 else 0
        lens[only] = 1
        if other < num_syms:
            lens[other] = 1
        return lens
    order = sorted(range(n), key=lambda i: (weights[i], syms[i]))
    syms = [syms[i] for i in order]
    weights = [weights[i] for i in order]
    parent = [-1] * (2 * n)
    node_w = [0] * (2 * n)
    depth = [0] * (2 * n)
    for i in range(n):
        node_w[i] = weights[i]
        parent[i] = -1
    leaf_idx = 0
    int_idx = n
    next_node = n
    for _ in range(n - 1):
        if leaf_idx < n and (int_idx >= next_node or node_w[leaf_idx] <= node_w[int_idx]):
            left_node = leaf_idx
            leaf_idx += 1
        else:
            left_node = int_idx
            int_idx += 1
        if leaf_idx < n and (int_idx >= next_node or node_w[leaf_idx] <= node_w[int_idx]):
            right_node = leaf_idx
            leaf_idx += 1
        else:
            right_node = int_idx
            int_idx += 1
        cur = next_node
        next_node += 1
        node_w[cur] = node_w[left_node] + node_w[right_node]
        parent[left_node] = cur
        parent[right_node] = cur
        parent[cur] = -1
    root = next_node - 1
    depth[root] = 0
    for node in range(root - 1, -1, -1):
        depth[node] = depth[parent[node]] + 1
    bl_count = [0] * (max_bits + 1)
    target = 1 << max_bits
    kraft = 0
    for i in range(n):
        d = depth[i]
        c = max_bits if d > max_bits else d
        bl_count[c] += 1
        kraft += 1 << (max_bits - c)
    while kraft > target:
        bits = max_bits - 1
        while bits > 1 and bl_count[bits] == 0:
            bits -= 1
        if bl_count[bits] <= 0:
            raise AssertionError(f"length-limit underflow at bits={bits}, bl_count={bl_count}")
        bl_count[bits] -= 1
        bl_count[bits + 1] += 2
        bl_count[max_bits] -= 1
        kraft -= 1
    sym_idx = 0
    for bits in range(max_bits, 0, -1):
        cnt = bl_count[bits]
        if cnt < 0:
            raise AssertionError(f"negative bl_count[{bits}]={cnt}")
        for _ in range(cnt):
            lens[syms[sym_idx]] = bits
            sym_idx += 1
    if sym_idx != n:
        raise AssertionError(f"assigned {sym_idx} of {n} symbols")
    return lens


def check_crc32() -> None:
    eq(len(CRC32_TABLE), 256, "table size")
    eq(crc32(b""), 0, "empty crc")
    eq(crc32(b"123456789"), 0xCBF43926, "standard crc")
    for data in [b"", b"a", b"hello", bytes(range(256)), b"\x00" * 1000, b"\xff" * 1000]:
        eq(crc32(data), zlib.crc32(data) & 0xFFFFFFFF, f"zlib parity {len(data)}")
    r = rng(0xC2C)
    for _ in range(200):
        data = bytes(r.randrange(256) for _ in range(r.randint(0, 200)))
        eq(crc32(data), zlib.crc32(data) & 0xFFFFFFFF, "random crc")
        chunks = []
        pos = 0
        while pos < len(data):
            n = r.randint(1, 17)
            chunks.append(data[pos : pos + n])
            pos += n
        eq(crc32_incremental(chunks), crc32(data), "incremental crc")


def check_deflate_luts() -> None:
    for length in range(3, 259):
        packed = LEN_PACKED_LUT[length]
        sym = packed & 0x1FF
        extra = (packed >> 9) & 0x1F
        extra_bits = (packed >> 16) & 0x1F
        if length == 258:
            eq(sym, 285, "length 258 sym")
            eq(extra, 0, "length 258 extra")
            eq(extra_bits, 0, "length 258 extra bits")
        else:
            idx = sym - 257
            require(0 <= idx < 28, f"length {length} sym {sym}")
            eq(extra_bits, LEN_EXTRA[idx], f"length {length} extra bits")
            eq(LEN_BASE[idx] + extra, length, f"length {length} reconstruct")
            eq(extra, length - LEN_BASE[idx], f"length {length} extra")
    for dist in range(1, 257):
        packed = DIST_LO_LUT[dist - 1]
        sym = packed & 0x1F
        extra = (packed >> 5) & 0x1FFF
        extra_bits = (packed >> 19) & 0x1F
        eq(extra_bits, DIST_EXTRA[sym], f"dist {dist} extra bits")
        eq(DIST_BASE[sym] + extra, dist, f"dist {dist} reconstruct")
    for hi in range(2, 256):
        sample = (hi << 7) + 1
        expected = 29
        for idx in range(16, 30):
            span = 1 << DIST_EXTRA[idx]
            if DIST_BASE[idx] <= sample < DIST_BASE[idx] + span:
                expected = idx
                break
        eq(DIST_HI_LUT[hi], expected, f"dist_hi_lut[{hi}]")
    for dist in range(1, 32769):
        packed = encode_dist_packed(dist)
        sym = packed & 0x1F
        extra = (packed >> 5) & 0x1FFF
        extra_bits = (packed >> 19) & 0x1F
        require(0 <= sym < 30, f"dist {dist} sym {sym}")
        eq(extra_bits, DIST_EXTRA[sym], f"dist {dist} extra bits")
        eq(extra, dist - DIST_BASE[sym], f"dist {dist} extra")
        eq(DIST_BASE[sym] + extra, dist, f"dist {dist} reconstruct")


def check_huffman_and_code_lengths() -> None:
    fixed_lit = [8 if s <= 143 else 9 if s <= 255 else 7 if s <= 279 else 8 for s in range(288)]
    fixed_dist = [5] * 32
    for lens, n, allow_empty, allow_single, expected in [
        (fixed_lit, 288, False, True, "Ok"),
        (fixed_dist, 32, False, True, "Ok"),
        ([1, 1], 2, False, True, "Ok"),
        ([0, 1], 2, False, True, "Ok"),
        ([0, 2], 2, False, True, "Err"),
        ([1, 1, 1], 3, False, True, "Err"),
        ([2, 2], 2, False, True, "Err"),
        ([1, 2], 2, False, True, "Err"),
        ([0, 0], 2, True, True, "Ok"),
        ([0, 0], 2, False, True, "Err"),
        ([0, 1], 2, False, False, "Err"),
        ([-1, 1], 2, False, True, "Err"),
        ([16, 1], 2, False, True, "Err"),
    ]:
        res = build_huffman_into(lens, n, allow_empty=allow_empty, allow_single_symbol=allow_single)
        eq(res[0], expected, f"build_huffman {lens} allow_empty={allow_empty} allow_single={allow_single}")
    # compute_code_lengths_into invariants
    r = rng(0xC0DE)
    vectors = []
    for num_syms, max_bits in [(2, 15), (3, 15), (4, 7), (5, 7), (8, 7), (19, 7), (30, 15), (286, 15)]:
        vectors.append(([1] * num_syms, num_syms, max_bits))
        vectors.append(([1 << (i % 20) for i in range(num_syms)], num_syms, max_bits))
        vectors.append(([0] * (num_syms - 1) + [1], num_syms, max_bits))
        vectors.append(([1] + [0] * (num_syms - 1), num_syms, max_bits))
        fib = [1, 1]
        while len(fib) < num_syms:
            fib.append(fib[-1] + fib[-2])
        vectors.append((fib[:num_syms], num_syms, max_bits))
        vectors.append(([1000000] + [1] * (num_syms - 1), num_syms, max_bits))
        for _ in range(40):
            vectors.append(([r.randint(0, 10000) for _ in range(num_syms)], num_syms, max_bits))
    for freqs, num_syms, max_bits in vectors:
        lens = compute_code_lengths_into(freqs, num_syms, max_bits)
        active = [i for i, f in enumerate(freqs) if f > 0]
        n = len(active)
        if n == 0:
            eq(lens, [0] * num_syms, "empty freqs")
            continue
        for i, f in enumerate(freqs):
            if f > 0:
                require(1 <= lens[i] <= max_bits, f"active length {lens[i]} for {freqs[:10]}")
            else:
                sibling = n == 1 and num_syms >= 2 and i == (1 if active[0] == 0 else 0)
                if sibling:
                    eq(lens[i], 1, "single sibling length")
                else:
                    eq(lens[i], 0, "inactive length")
        if n == 1:
            only = active[0]
            eq(lens[only], 1, "single active length")
            if num_syms >= 2:
                other = 1 if only == 0 else 0
                eq(lens[other], 1, "single sibling length")
                eq(sum(1 << (max_bits - l) for l in lens if l > 0), 1 << max_bits, "single Kraft")
        else:
            eq(sum(1 << (max_bits - l) for l in lens if l > 0), 1 << max_bits, f"Kraft equality {num_syms}/{max_bits}")
            res = build_huffman_into(lens, num_syms, allow_empty=False, allow_single_symbol=True)
            eq(res[0], "Ok", f"generated lengths accepted {num_syms}/{max_bits}")
        lens2 = compute_code_lengths_into(freqs, num_syms, max_bits)
        eq(lens2, lens, "deterministic code lengths")


def build_gzip_member(data: bytes, *, extra: bytes = b"", name: bytes | None = None, comment: bytes | None = None, fhcrc: bool = False, level: int = 6, bad_crc: bool = False, bad_isize: bool = False) -> bytes:
    flg = 0
    if extra:
        flg |= 0x04
    if name is not None:
        flg |= 0x08
    if comment is not None:
        flg |= 0x10
    if fhcrc:
        flg |= 0x02
    xfl = 2 if level >= 6 else 4 if level <= 0 else 0
    header = bytearray(b"\x1f\x8b\x08" + bytes([flg]) + b"\x00\x00\x00\x00" + bytes([xfl, 0xFF]))
    if extra:
        header += struct.pack("<H", len(extra)) + extra
    if name is not None:
        header += name + b"\x00"
    if comment is not None:
        header += comment + b"\x00"
    if fhcrc:
        header += struct.pack("<H", crc32(bytes(header)) & 0xFFFF)
    comp = zlib.compressobj(level, zlib.DEFLATED, -15)
    deflated = comp.compress(data) + comp.flush()
    crc = crc32(data)
    isize = len(data) & 0xFFFFFFFF
    if bad_crc:
        crc ^= 1
    if bad_isize:
        isize = (isize + 1) & 0xFFFFFFFF
    return bytes(header) + deflated + struct.pack("<II", crc, isize)


def parse_gzip_member(raw: bytes, max_output: int = 67108864, max_comp: int = 0):
    if len(raw) < 10:
        return ("NeedMoreInput", None)
    if raw[0:2] != b"\x1f\x8b":
        return ("Err", "InvalidHeader: magic")
    if raw[2] != 8:
        return ("Err", "InvalidHeader: method")
    flg = raw[3]
    if flg & 0xE0:
        return ("Err", "InvalidHeader: reserved flags")
    pos = 10
    if flg & 0x04:
        if len(raw) - pos < 2:
            return ("NeedMoreInput", None)
        xlen = raw[pos] | (raw[pos + 1] << 8)
        pos += 2
        if max_comp > 0 and pos + xlen + 8 > max_comp:
            return ("Err", "LimitExceeded: compressed")
        if len(raw) - pos < xlen:
            return ("NeedMoreInput", None)
        pos += xlen
    for bit, label in ((0x08, "FNAME"), (0x10, "FCOMMENT")):
        if flg & bit:
            end = raw.find(b"\x00", pos)
            if end == -1:
                if max_comp > 0 and len(raw) >= max_comp:
                    return ("Err", "LimitExceeded: compressed")
                return ("NeedMoreInput", None)
            pos = end + 1
    if flg & 0x02:
        if len(raw) - pos < 2:
            return ("NeedMoreInput", None)
        expected = raw[pos] | (raw[pos + 1] << 8)
        actual = crc32(raw[:pos]) & 0xFFFF
        if expected != actual:
            return ("Err", "ChecksumMismatch: FHCRC")
        pos += 2
    if max_comp > 0 and pos + 8 > max_comp:
        return ("Err", "LimitExceeded: compressed")
    d = zlib.decompressobj(-15)
    try:
        plain = d.decompress(raw[pos:])
        plain += d.flush()
    except zlib.error:
        return ("Err", "InvalidDeflateStream")
    if not d.eof:
        return ("NeedMoreInput", None)
    deflate_end = len(raw) - len(d.unused_data)
    if max_output >= 0 and len(plain) > max_output:
        return ("Err", "LimitExceeded: output")
    if max_comp > 0 and deflate_end + 8 > max_comp:
        return ("Err", "LimitExceeded: compressed")
    if len(raw) - deflate_end < 8:
        return ("NeedMoreInput", None)
    expected_crc, expected_isize = struct.unpack("<II", raw[deflate_end : deflate_end + 8])
    if crc32(plain) != expected_crc:
        return ("Err", "ChecksumMismatch: CRC32")
    if (len(plain) & 0xFFFFFFFF) != expected_isize:
        return ("Err", "SizeMismatch: ISIZE")
    return ("Parsed", {"plain": plain, "compressed_length": deflate_end + 8, "crc32": expected_crc})


def check_gzip_container() -> None:
    for data in [b"", b"a", b"hello world", bytes(range(256)), b"A" * 10000]:
        for level in (0, 1, 6, 9):
            member = build_gzip_member(data, level=level)
            eq(member[0:4], b"\x1f\x8b\x08\x00", "gzip header magic/cm/flg")
            eq(member[8], 2 if level >= 6 else 4 if level <= 0 else 0, "XFL")
            eq(member[9], 0xFF, "OS")
            eq(struct.unpack("<I", member[-8:-4])[0], crc32(data), "trailer crc")
            eq(struct.unpack("<I", member[-4:])[0], len(data) & 0xFFFFFFFF, "trailer isize")
            res, parsed = parse_gzip_member(member)
            require(res == "Parsed", f"valid member rejected: {parsed}")
            eq(parsed["plain"], data, "plain")
            eq(parsed["compressed_length"], len(member), "compressed length")
    member = build_gzip_member(b"payload", extra=b"EXTRADATA", name=b"file.txt", comment=b"comment", fhcrc=True)
    res, parsed = parse_gzip_member(member)
    require(res == "Parsed" and parsed["plain"] == b"payload", f"optional header fields: {parsed}")
    for kwargs, expected in [
        ({"bad_crc": True}, "ChecksumMismatch"),
        ({"bad_isize": True}, "SizeMismatch"),
    ]:
        member = build_gzip_member(b"payload", **kwargs)
        res, err = parse_gzip_member(member)
        require(res == "Err" and expected in err, f"{kwargs}: {res} {err}")
    # malformed headers
    good = build_gzip_member(b"payload")
    for bad, expected in [
        (b"", "NeedMoreInput"),
        (b"\x1f\x8b\x08", "NeedMoreInput"),
        (b"\x00\x00\x08\x00" + good[4:], "InvalidHeader"),
        (b"\x1f\x8b\x09\x00" + good[4:], "InvalidHeader"),
        (b"\x1f\x8b\x08\xe0" + good[4:], "InvalidHeader"),
        (good[:-1], "NeedMoreInput"),
        (good[:-8], "NeedMoreInput"),
    ]:
        res, err = parse_gzip_member(bad)
        require(res == expected or (res == "Err" and expected in err), f"malformed gzip {bad[:8]!r}: {res} {err}")
    # FHCRC mismatch
    bad_hcrc = bytearray(build_gzip_member(b"payload", fhcrc=True))
    bad_hcrc[10] ^= 1
    res, err = parse_gzip_member(bytes(bad_hcrc))
    require(res == "Err" and "FHCRC" in err, f"FHCRC mismatch: {res} {err}")
    # output and compressed caps
    member = build_gzip_member(b"A" * 1000)
    res, err = parse_gzip_member(member, max_output=999)
    require(res == "Err" and "output" in err, f"output cap: {res} {err}")
    res, parsed = parse_gzip_member(member, max_output=1000)
    require(res == "Parsed", "output cap exact")
    res, err = parse_gzip_member(member, max_comp=len(member) - 1)
    require(res == "Err" and "compressed" in err, f"compressed cap: {res} {err}")
    res, parsed = parse_gzip_member(member, max_comp=len(member))
    require(res == "Parsed", "compressed cap exact")


def main() -> None:
    h = Harness("gzip invariants")
    h.check("CRC-32 table/vectors/incremental parity", check_crc32)
    h.check("DEFLATE length/distance LUT exhaustive 3..258 and 1..32768", check_deflate_luts)
    h.check("Huffman build validation + code-length Kraft/max_bits invariants", check_huffman_and_code_lengths)
    h.check("gzip member header/trailer/FHCRC/limit invariants", check_gzip_container)
    main_exit(h)


if __name__ == "__main__":
    main()
