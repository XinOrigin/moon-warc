"""Executable formal model of the RFC 1951 DEFLATE inflater in gzip/inflate.mbt.

The model is a line-by-line port of the MoonBit implementation (BitReader,
ByteSink, Huffman table construction/decoding, stored/fixed/dynamic block
machine and the max_output_bytes guard).  It is intentionally independent of
zlib so that the two can be differentially checked.

Checked invariants (see README.md for the mapping to source lines):
  I1  output length never exceeds max_output_bytes when max_output_bytes >= 0
  I2  a match distance always satisfies 1 <= dist <= current output length
  I3  a match length always satisfies 3 <= match_len <= 258
  I4  BitReader never reads past the input; bit_cnt stays in [0, 31] and
      bit_buf stays a 32-bit value
  I5  stored blocks require LEN == NLEN ^ 0xffff
  I6  block type 3 is rejected; a stream terminates only after bfinal == 1
  I7  end_pos is in [start, len(data)] and equals the byte offset after the
      final block aligned to a byte boundary

Run `python3 verification/formal/inflate_model.py` for the default bounded
exhaustive + structured + differential suite, or pass `--full` for the wider
3-byte sweep.  `--search-hex <hex>` runs the model on one concrete input and
prints the result (counterexample search helper).
"""

from __future__ import annotations

import argparse
import sys
import zlib

from checklib import Checker, run_main

I32_MAX = 2147483647
MAX_HUFF_BITS = 15

LEN_BASE = [
    3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43, 51, 59,
    67, 83, 99, 115, 131, 163, 195, 227, 258,
]
LEN_EXTRA = [
    0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4,
    5, 5, 5, 5, 0,
]
DIST_BASE = [
    1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193, 257, 385, 513,
    769, 1025, 1537, 2049, 3073, 4097, 6145, 8193, 12289, 16385, 24577,
]
DIST_EXTRA = [
    0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8, 9, 9, 10, 10,
    11, 11, 12, 12, 13, 13,
]
CODELEN_ORDER = [16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15]


class GzipError(Exception):
    def __init__(self, kind: str, message: str) -> None:
        super().__init__(f"{kind}: {message}")
        self.kind = kind
        self.message = message


class InvariantViolation(AssertionError):
    pass


class BitReader:
    def __init__(self, data: bytes, start: int) -> None:
        self.data = data
        self.byte_pos = start
        self.bit_buf = 0
        self.bit_cnt = 0

    def _invariants(self) -> None:
        if not (0 <= self.byte_pos <= len(self.data)):
            raise InvariantViolation(f"byte_pos out of range: {self.byte_pos}")
        if not (0 <= self.bit_cnt <= 31):
            raise InvariantViolation(f"bit_cnt out of range: {self.bit_cnt}")
        if not (0 <= self.bit_buf <= 0xFFFFFFFF):
            raise InvariantViolation(f"bit_buf exceeds 32 bits: {self.bit_buf:#x}")

    def ensure_bits(self, n: int) -> None:
        while self.bit_cnt < n:
            if self.byte_pos >= len(self.data):
                raise GzipError("UnexpectedEof", "unexpected EOF inside DEFLATE bitstream")
            b = self.data[self.byte_pos]
            self.byte_pos += 1
            self.bit_buf = (self.bit_buf | (b << self.bit_cnt)) & 0xFFFFFFFF
            self.bit_cnt += 8
            self._invariants()
        self._invariants()

    def read_bits(self, n: int) -> int:
        if not (0 <= n <= MAX_HUFF_BITS):
            raise InvariantViolation(f"read_bits width out of range: {n}")
        if n == 0:
            return 0
        self.ensure_bits(n)
        mask = (1 << n) - 1
        val = self.bit_buf & mask
        self.bit_buf >>= n
        self.bit_cnt -= n
        self._invariants()
        return val

    def align_to_byte(self) -> None:
        drop = self.bit_cnt % 8
        if drop > 0:
            self.bit_buf >>= drop
            self.bit_cnt -= drop
        self._invariants()

    def read_aligned_u16_le(self) -> int:
        lo = self.read_bits(8)
        hi = self.read_bits(8)
        return lo | (hi << 8)

    def byte_offset_after_align(self) -> int:
        self.align_to_byte()
        buffered_bytes = self.bit_cnt // 8
        return self.byte_pos - buffered_bytes


class ByteSink:
    def __init__(self, initial_cap: int) -> None:
        self.cap = 256 if initial_cap < 256 else initial_cap
        self.buf = bytearray()
        self.len = 0

    def _invariants(self, max_output: int) -> None:
        if max_output >= 0 and self.len > max_output:
            raise InvariantViolation(
                f"output length {self.len} exceeds max_output_bytes {max_output}"
            )
        if len(self.buf) < self.len:
            raise InvariantViolation("sink buffer shorter than logical length")

    def ensure_extra(self, extra: int) -> None:
        if extra <= 0 or extra <= self.cap - self.len:
            return
        if extra > I32_MAX - self.len:
            raise GzipError(
                "LimitExceeded", "decompressed DEFLATE stream exceeds 2 GiB buffer limit"
            )
        needed = self.len + extra
        doubled = I32_MAX if self.cap > 1073741823 else self.cap * 2
        self.cap = needed if doubled < needed else doubled

    def _grow_to(self, n: int) -> None:
        if len(self.buf) < n:
            self.buf.extend(b"\x00" * (n - len(self.buf)))

    def push_byte(self, b: int, max_output: int) -> None:
        if self.len >= self.cap:
            self.ensure_extra(1)
        self._grow_to(self.len + 1)
        self.buf[self.len] = b & 0xFF
        self.len += 1
        self._invariants(max_output)

    def push_slice(self, src: bytes, start: int, n: int, max_output: int) -> None:
        if n <= 0:
            return
        self.ensure_extra(n)
        dst = self.len
        self._grow_to(dst + n)
        self.buf[dst:dst + n] = src[start:start + n]
        self.len = dst + n
        self._invariants(max_output)

    def copy_match(self, dist: int, match_len: int, max_output: int) -> None:
        self.ensure_extra(match_len)
        dst = self.len
        src = dst - dist
        self._grow_to(dst + match_len)
        for i in range(match_len):
            # Byte-by-byte copy mirrors the MoonBit loop and supports overlap.
            self.buf[dst + i] = self.buf[src + i]
        self.len = dst + match_len
        self._invariants(max_output)

    def to_bytes(self) -> bytes:
        return bytes(self.buf[: self.len])


class HuffmanTable:
    def __init__(self, max_syms: int, fast_bits: int) -> None:
        self.counts = [0] * 16
        self.symbols = [0] * max_syms
        self.fast = [0] * (1 << fast_bits)
        self.fast_bits = fast_bits
        self.fast_mask = (1 << fast_bits) - 1
        self.total_syms = 0
        self.max_bits = 0


def build_huffman_into(
    lengths: list[int],
    offset: int,
    num_syms: int,
    tbl: HuffmanTable,
    offsets: list[int],
    bl_code: list[int],
    allow_empty: bool = False,
    allow_single_symbol: bool = True,
) -> None:
    counts = tbl.counts
    for i in range(MAX_HUFF_BITS + 1):
        counts[i] = 0
        offsets[i] = 0
        bl_code[i] = 0
    tbl.total_syms = 0
    tbl.max_bits = 0
    total_syms = 0
    max_len = 0
    for i in range(num_syms):
        l = lengths[offset + i]
        if l < 0 or l > MAX_HUFF_BITS:
            raise GzipError("InvalidDeflateStream", "invalid Huffman code length")
        if l > 0:
            counts[l] += 1
            total_syms += 1
            if l > max_len:
                max_len = l
    if total_syms == 0:
        if allow_empty:
            for i in range(len(tbl.fast)):
                tbl.fast[i] = 0
            return
        raise GzipError("InvalidDeflateStream", "empty Huffman code tree")
    left = 1
    for length in range(1, MAX_HUFF_BITS + 1):
        left = (left << 1) - counts[length]
        if left < 0:
            raise GzipError("InvalidDeflateStream", "oversubscribed Huffman code tree")
    if left > 0 and not (allow_single_symbol and total_syms == 1 and counts[1] == 1):
        raise GzipError("InvalidDeflateStream", "incomplete Huffman code tree")
    tbl.total_syms = total_syms
    tbl.max_bits = max_len
    c = 0
    for length in range(1, MAX_HUFF_BITS):
        offsets[length + 1] = offsets[length] + counts[length]
        c = (c + counts[length]) << 1
        bl_code[length + 1] = c
    symbols = tbl.symbols
    fast = tbl.fast
    fast_size = len(fast)
    for i in range(fast_size):
        fast[i] = 0
    fast_bits = tbl.fast_bits
    for sym in range(num_syms):
        l = lengths[offset + sym]
        if l != 0:
            symbols[offsets[l]] = sym
            offsets[l] += 1
            if l <= fast_bits:
                msb_code = bl_code[l]
                bl_code[l] = msb_code + 1
                rev = 0
                m = msb_code
                for _ in range(l):
                    rev = (rev << 1) | (m & 1)
                    m >>= 1
                entry = (l << 16) | sym
                step = 1 << l
                slot = rev
                while slot < fast_size:
                    fast[slot] = entry
                    slot += step


def decode_huffman(br: BitReader, table: HuffmanTable) -> int:
    if table.total_syms == 0:
        raise GzipError(
            "InvalidDeflateStream", "cannot decode symbol from empty Huffman tree"
        )
    data_len = len(br.data)
    while br.bit_cnt <= 23 and br.byte_pos < data_len:
        b = br.data[br.byte_pos]
        br.byte_pos += 1
        br.bit_buf = (br.bit_buf | (b << br.bit_cnt)) & 0xFFFFFFFF
        br.bit_cnt += 8
        br._invariants()
    entry = table.fast[br.bit_buf & table.fast_mask]
    if entry != 0:
        length = entry >> 16
        if br.bit_cnt >= length:
            br.bit_buf >>= length
            br.bit_cnt -= length
            br._invariants()
            return entry & 0xFFFF
    code = 0
    first = 0
    index = 0
    for length in range(1, table.max_bits + 1):
        bit = br.read_bits(1)
        code |= bit
        count = table.counts[length]
        if code - count < first:
            return table.symbols[index + (code - first)]
        index += count
        first = (first + count) << 1
        code <<= 1
    raise GzipError("InvalidDeflateStream", "invalid Huffman code in DEFLATE stream")


def _build_fixed_tables() -> tuple[HuffmanTable, HuffmanTable]:
    lit_lens = [0] * 288
    for i in range(0, 144):
        lit_lens[i] = 8
    for i in range(144, 256):
        lit_lens[i] = 9
    for i in range(256, 280):
        lit_lens[i] = 7
    for i in range(280, 288):
        lit_lens[i] = 8
    dist_lens = [5] * 32
    offsets = [0] * 16
    bl_code = [0] * 16
    lit_tbl = HuffmanTable(288, 9)
    build_huffman_into(lit_lens, 0, 288, lit_tbl, offsets, bl_code)
    dist_tbl = HuffmanTable(32, 8)
    build_huffman_into(dist_lens, 0, 32, dist_tbl, offsets, bl_code)
    return lit_tbl, dist_tbl


FIXED_TABLES = _build_fixed_tables()


class InflateScratch:
    def __init__(self) -> None:
        self.cl_tbl = HuffmanTable(19, 7)
        self.lit_tbl = HuffmanTable(288, 9)
        self.dist_tbl = HuffmanTable(32, 8)
        self.offsets = [0] * 16
        self.bl_code = [0] * 16
        self.cl_lens = [0] * 19
        self.all_lens = [0] * 320
        self.sink = ByteSink(4096)


def read_dynamic_tables(br: BitReader, sc: InflateScratch) -> tuple[HuffmanTable, HuffmanTable]:
    hlit = br.read_bits(5) + 257
    hdist = br.read_bits(5) + 1
    hclen = br.read_bits(4) + 4
    if hlit > 286 or hdist > 30:
        raise GzipError("InvalidDeflateStream", "invalid dynamic Huffman symbol counts")
    cl_lens = sc.cl_lens
    for i in range(19):
        cl_lens[i] = 0
    for i in range(hclen):
        cl_lens[CODELEN_ORDER[i]] = br.read_bits(3)
    build_huffman_into(
        cl_lens, 0, 19, sc.cl_tbl, sc.offsets, sc.bl_code,
        allow_empty=False, allow_single_symbol=False,
    )
    cl_table = sc.cl_tbl
    total = hlit + hdist
    all_lens = sc.all_lens
    idx = 0
    while idx < total:
        sym = decode_huffman(br, cl_table)
        if sym < 16:
            all_lens[idx] = sym
            idx += 1
        else:
            rep_len = 0
            if sym == 16:
                if idx == 0:
                    raise GzipError("InvalidDeflateStream", "code length repeat 16 at index 0")
                rep_len = all_lens[idx - 1]
                rep_cnt = 3 + br.read_bits(2)
            elif sym == 17:
                rep_cnt = 3 + br.read_bits(3)
            else:
                rep_cnt = 11 + br.read_bits(7)
            if idx + rep_cnt > total:
                raise GzipError(
                    "InvalidDeflateStream", "dynamic Huffman code lengths overflow table"
                )
            for _ in range(rep_cnt):
                all_lens[idx] = rep_len
                idx += 1
    if all_lens[256] == 0:
        raise GzipError("InvalidDeflateStream", "missing end-of-block symbol 256")
    build_huffman_into(all_lens, 0, hlit, sc.lit_tbl, sc.offsets, sc.bl_code, allow_empty=False)
    build_huffman_into(
        all_lens, hlit, hdist, sc.dist_tbl, sc.offsets, sc.bl_code, allow_empty=True
    )
    return sc.lit_tbl, sc.dist_tbl


def inflate_huffman_block(
    br: BitReader,
    lit_tbl: HuffmanTable,
    dist_tbl: HuffmanTable,
    out: ByteSink,
    max_output: int,
) -> None:
    while True:
        sym = decode_huffman(br, lit_tbl)
        if sym < 256:
            if max_output >= 0 and max_output - out.len < 1:
                raise GzipError(
                    "LimitExceeded", "decompressed stream exceeds max_output_bytes limit"
                )
            out.push_byte(sym, max_output)
        elif sym == 256:
            return
        else:
            l_idx = sym - 257
            if l_idx < 0 or l_idx >= 29:
                raise GzipError(
                    "InvalidDeflateStream", f"invalid literal/length symbol {sym}"
                )
            extra_l = br.read_bits(LEN_EXTRA[l_idx])
            match_len = LEN_BASE[l_idx] + extra_l
            if not (3 <= match_len <= 258):
                raise InvariantViolation(f"match_len out of range: {match_len}")
            d_sym = decode_huffman(br, dist_tbl)
            if d_sym < 0 or d_sym >= 30:
                raise GzipError("InvalidDeflateStream", f"invalid distance symbol {d_sym}")
            extra_d = br.read_bits(DIST_EXTRA[d_sym])
            dist = DIST_BASE[d_sym] + extra_d
            if dist <= 0 or dist > out.len:
                raise GzipError(
                    "InvalidDeflateStream", "DEFLATE match distance exceeds output history"
                )
            if max_output >= 0 and max_output - out.len < match_len:
                raise GzipError(
                    "LimitExceeded", "decompressed stream exceeds max_output_bytes limit"
                )
            out.copy_match(dist, match_len, max_output)


def inflate_raw_with_scratch(
    data: bytes, start: int, max_output_bytes: int, sc: InflateScratch
) -> tuple[bytes, int]:
    if start < 0 or start > len(data):
        raise GzipError(
            "InvalidDeflateStream",
            f"invalid DEFLATE start offset {start} for buffer length {len(data)}",
        )
    br = BitReader(data, start)
    sc.sink.len = 0
    out = sc.sink
    rem_in = len(data) - start
    if rem_in > 0:
        est = 65536 if rem_in > 32768 else rem_in * 2
        target_cap = max_output_bytes if (max_output_bytes >= 0 and est > max_output_bytes) else est
        out.ensure_extra(target_cap)
    bfinal = 0
    while bfinal == 0:
        bfinal = br.read_bits(1)
        btype = br.read_bits(2)
        if btype == 0:
            br.align_to_byte()
            length = br.read_aligned_u16_le()
            nlen = br.read_aligned_u16_le()
            if (length ^ 0xFFFF) != nlen:
                raise GzipError("InvalidDeflateStream", "stored block LEN/NLEN mismatch")
            _read_aligned_bytes(br, length, out, max_output_bytes)
        elif btype == 1:
            lit_tbl, dist_tbl = FIXED_TABLES
            inflate_huffman_block(br, lit_tbl, dist_tbl, out, max_output_bytes)
        elif btype == 2:
            lit_tbl, dist_tbl = read_dynamic_tables(br, sc)
            inflate_huffman_block(br, lit_tbl, dist_tbl, out, max_output_bytes)
        else:
            raise GzipError("InvalidDeflateStream", "reserved DEFLATE block type 3")
    end_pos = br.byte_offset_after_align()
    if not (start <= end_pos <= len(data)):
        raise InvariantViolation(f"end_pos out of range: {end_pos}")
    out._invariants(max_output_bytes)
    return out.to_bytes(), end_pos


def _read_aligned_bytes(br: BitReader, n: int, out: ByteSink, max_output: int) -> None:
    buffered_bytes = br.bit_cnt // 8
    unread_start = br.byte_pos - buffered_bytes
    br.byte_pos = unread_start
    br.bit_buf = 0
    br.bit_cnt = 0
    if len(br.data) - br.byte_pos < n:
        raise GzipError("UnexpectedEof", "truncated DEFLATE stored block")
    if max_output >= 0 and max_output - out.len < n:
        raise GzipError("LimitExceeded", "decompressed stream exceeds max_output_bytes limit")
    out.push_slice(br.data, br.byte_pos, n, max_output)
    br.byte_pos += n


def inflate_raw(data: bytes, start: int = 0, max_output_bytes: int = 67108864):
    """Returns ('ok', bytes, end_pos) or ('err', kind, message)."""
    sc = InflateScratch()
    try:
        out, end_pos = inflate_raw_with_scratch(data, start, max_output_bytes, sc)
        return ("ok", out, end_pos)
    except GzipError as exc:
        return ("err", exc.kind, exc.message)


def zlib_raw(data: bytes):
    """Reference raw inflate via Python's zlib.  Returns ('ok', out, consumed) or ('err',)."""
    d = zlib.decompressobj(-15)
    try:
        out = d.decompress(data)
        out += d.flush()
    except zlib.error:
        return ("err",)
    if d.eof:
        consumed = len(data) - len(d.unused_data)
        return ("ok", out, consumed)
    return ("err",)


def compare_with_zlib(chk: Checker, data: bytes, max_output: int | None = None) -> None:
    chk.case()
    res = inflate_raw(data, max_output_bytes=67108864 if max_output is None else max_output)
    ref = zlib_raw(data)
    if res[0] == "ok":
        chk.check(ref[0] == "ok", f"model accepted {data.hex()} but zlib rejected it")
        chk.eq(res[1], ref[1], f"output mismatch for {data.hex()}")
        chk.eq(res[2], ref[2], f"consumed offset mismatch for {data.hex()}")
        if max_output is not None and max_output >= 0:
            chk.check(len(res[1]) <= max_output, f"output exceeds limit for {data.hex()}")
    else:
        chk.check(ref[0] == "err", f"model rejected {data.hex()} ({res[1]}: {res[2]}) but zlib accepted it")
        if max_output is not None and max_output >= 0:
            # If the only reason for rejection is the output limit, the stream
            # must be valid and produce more than max_output bytes.
            if res[1] == "LimitExceeded":
                chk.check(ref[0] == "ok", f"spurious LimitExceeded for {data.hex()}")
                chk.check(len(ref[1]) > max_output, f"LimitExceeded with output <= limit for {data.hex()}")


def _fixed_lit_code(sym: int) -> tuple[int, int]:
    """Returns (code, nbits) for a fixed-Huffman literal/length symbol."""
    if sym < 144:
        return 0x30 + sym, 8
    if sym < 256:
        return 0x190 + (sym - 144), 9
    if sym < 280:
        return sym - 256, 7
    return 0xC0 + (sym - 280), 8


def _reverse_bits(value: int, nbits: int) -> int:
    out = 0
    for _ in range(nbits):
        out = (out << 1) | (value & 1)
        value >>= 1
    return out


class BitWriter:
    def __init__(self) -> None:
        self.bits: list[int] = []

    def write(self, value: int, nbits: int) -> None:
        for i in range(nbits):
            self.bits.append((value >> i) & 1)

    def write_huff(self, code: int, nbits: int) -> None:
        self.write(_reverse_bits(code, nbits), nbits)

    def align(self) -> None:
        while len(self.bits) % 8:
            self.bits.append(0)

    def bytes(self) -> bytes:
        self.align()
        out = bytearray()
        for i in range(0, len(self.bits), 8):
            b = 0
            for j in range(8):
                b |= self.bits[i + j] << j
            out.append(b)
        return bytes(out)


def encode_fixed_block(literals: list[int], matches: list[tuple[int, int]], bfinal: int = 1) -> bytes:
    """Builds a fixed-Huffman block from literals and (length, distance) matches."""
    bw = BitWriter()
    bw.write(bfinal, 1)
    bw.write(1, 2)
    for sym in literals:
        code, nbits = _fixed_lit_code(sym)
        bw.write_huff(code, nbits)
    for match_len, dist in matches:
        l_idx = max(i for i in range(29) if LEN_BASE[i] <= match_len)
        extra_l = match_len - LEN_BASE[l_idx]
        code, nbits = _fixed_lit_code(257 + l_idx)
        bw.write_huff(code, nbits)
        bw.write(extra_l, LEN_EXTRA[l_idx])
        d_sym = max(i for i in range(30) if DIST_BASE[i] <= dist)
        extra_d = dist - DIST_BASE[d_sym]
        bw.write_huff(d_sym, 5)
        bw.write(extra_d, DIST_EXTRA[d_sym])
    code, nbits = _fixed_lit_code(256)
    bw.write_huff(code, nbits)
    return bw.bytes()


def encode_stored_block(payload: bytes, bfinal: int = 1, bad_nlen: bool = False) -> bytes:
    bw = BitWriter()
    bw.write(bfinal, 1)
    bw.write(0, 2)
    bw.align()
    length = len(payload)
    nlen = length ^ 0xFFFF
    if bad_nlen:
        nlen ^= 1
    bw.write(length, 16)
    bw.write(nlen, 16)
    out = bw.bytes() + payload
    return out


def structured_streams() -> list[bytes]:
    streams: list[bytes] = []
    # Stored blocks: empty, small payloads, bad NLEN, truncated.
    for bfinal in (0, 1):
        for payload in (b"", b"A", b"ABC", bytes(range(8))):
            streams.append(encode_stored_block(payload, bfinal=bfinal))
        streams.append(encode_stored_block(b"ABC", bfinal=bfinal, bad_nlen=True))
        streams.append(encode_stored_block(b"ABCD", bfinal=bfinal)[:-1])
    # Two-block stored stream (bfinal=0 then bfinal=1).
    streams.append(encode_stored_block(b"AB", bfinal=0) + encode_stored_block(b"CD", bfinal=1))
    # Fixed Huffman: literals, EOB, matches with overlapping copies.
    streams.append(encode_fixed_block([], []))
    streams.append(encode_fixed_block([ord("A")], []))
    streams.append(encode_fixed_block([ord("A"), ord("B"), ord("C")], []))
    for dist in (1, 2, 3, 4):
        streams.append(encode_fixed_block([ord("A"), ord("B"), ord("C"), ord("D")], [(3, dist)]))
    for match_len in (3, 4, 10, 258):
        streams.append(encode_fixed_block([ord("X")] * 8, [(match_len, 1)]))
    # Invalid distance (dist > output history) and invalid length symbol 286.
    streams.append(encode_fixed_block([ord("A")], [(3, 2)]))
    bw = BitWriter()
    bw.write(1, 1)
    bw.write(1, 2)
    code, nbits = _fixed_lit_code(286)
    bw.write_huff(code, nbits)
    streams.append(bw.bytes())
    # Reserved block type 3.
    bw = BitWriter()
    bw.write(1, 1)
    bw.write(3, 2)
    streams.append(bw.bytes())
    # Real zlib-produced streams (fixed and dynamic blocks).
    for payload in (
        b"",
        b"hello world",
        b"A" * 100,
        (b"the quick brown fox jumps over the lazy dog " * 40),
        bytes(range(256)) * 4,
        bytes((i * 37 + 11) & 0xFF for i in range(2000)),
    ):
        for level in (0, 1, 6, 9):
            co = zlib.compressobj(level, zlib.DEFLATED, -15)
            streams.append(co.compress(payload) + co.flush())
    return streams


def check_structured(chk: Checker) -> None:
    for data in structured_streams():
        compare_with_zlib(chk, data)
        res = inflate_raw(data)
        if res[0] == "ok":
            out = res[1]
            # Output limit boundary: every max_output below len(out) must fail
            # with LimitExceeded; len(out) and above must succeed unchanged.
            for limit in sorted({0, 1, max(0, len(out) - 1), len(out), len(out) + 1}):
                lim_res = inflate_raw(data, max_output_bytes=limit)
                chk.case()
                if limit < len(out):
                    chk.check(
                        lim_res[0] == "err" and lim_res[1] == "LimitExceeded",
                        f"expected LimitExceeded at limit {limit} for {data.hex()[:60]}",
                    )
                else:
                    chk.check(lim_res[0] == "ok", f"unexpected failure at limit {limit}")
                    chk.eq(lim_res[1], out, f"output changed at limit {limit}")
                    chk.eq(lim_res[2], res[2], f"end_pos changed at limit {limit}")
            # Every proper prefix must be rejected (never silently truncated).
            for cut in range(0, len(data)):
                prefix = data[:cut]
                pres = inflate_raw(prefix)
                chk.case()
                chk.check(
                    pres[0] == "err",
                    f"truncated prefix accepted ({cut}/{len(data)} bytes) for {data.hex()[:60]}",
                )
            # Trailing bytes after a complete stream are ignored and end_pos
            # stays at the stream end.
            for extra in (0x00, 0x01, 0x7F, 0x80, 0xFF):
                tres = inflate_raw(data + bytes([extra]))
                chk.case()
                chk.check(tres[0] == "ok", f"trailing byte rejected for {data.hex()[:60]}")
                chk.eq(tres[1], out, "trailing byte changed output")
                chk.eq(tres[2], res[2], "trailing byte changed end_pos")
        else:
            # A rejected structured stream must also be rejected by zlib.
            ref = zlib_raw(data)
            chk.case()
            chk.check(ref[0] == "err", f"model rejected structured stream zlib accepts: {data.hex()[:80]}")


def check_exhaustive(chk: Checker, full: bool) -> None:
    compare_with_zlib(chk, b"")
    for b in range(256):
        compare_with_zlib(chk, bytes([b]))
    for hi in range(256):
        prefix = bytes([hi])
        for lo in range(256):
            compare_with_zlib(chk, prefix + bytes([lo]))
    if full:
        # All 3-byte inputs whose first byte selects a block header
        # (bfinal in {0,1}, btype in {0,1,2,3}).
        for first in range(8):
            for second in range(256):
                for third in range(256):
                    compare_with_zlib(chk, bytes([first, second, third]))


def search_hex(hex_input: str) -> int:
    data = bytes.fromhex(hex_input)
    res = inflate_raw(data)
    ref = zlib_raw(data)
    print(f"input={data.hex()} model={res!r} zlib={ref!r}")
    if res[0] == "ok" and ref[0] == "ok":
        ok = res[1] == ref[1] and res[2] == ref[2]
    else:
        ok = res[0] == ref[0]
    print("MATCH" if ok else "MISMATCH")
    return 0 if ok else 1


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--full", action="store_true", help="also sweep 3-byte block-header inputs")
    parser.add_argument("--search-hex", help="run one hex input and compare with zlib")
    args = parser.parse_args()
    if args.search_hex is not None:
        sys.exit(search_hex(args.search_hex))
    chk = Checker("inflate")
    check_structured(chk)
    check_exhaustive(chk, args.full)
    chk.done()


if __name__ == "__main__":
    run_main(main)
