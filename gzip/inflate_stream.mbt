///|
/// Status returned by a single step of `InflateStream`.
#derive(Eq, Debug)
pub(all) enum InflateStatus {
  NeedMoreInput
  OutputFull
  StreamEnd
  Failed(GzipError)
}

///|
/// Result of one resumable `InflateStream::step` invocation.
#derive(Eq, Debug)
pub(all) struct InflateStep {
  consumed : Int32
  produced : Int32
  status : InflateStatus
}

///|
#derive(Eq)
priv enum InflatePhase {
  BlockHeader
  StoredHeader
  StoredBody
  DynHeader
  DynCodeLens
  DynSymLens
  DecodeLitLen
  ReadLenExtra
  DecodeDist
  ReadDistExtra
  CopyMatch
  Done
  Errored
}

///|
/// Resumable, constant-memory RFC 1951 DEFLATE streaming decompressor using a
/// 64-bit bit accumulator (`UInt64`) and a fixed 32 KiB sliding ring window.
pub struct InflateStream {
  priv mut bit_buf : UInt64
  priv mut bit_cnt : Int32
  priv window : FixedArray[Byte]
  priv mut win_pos : Int32
  priv mut win_filled : Int32
  priv mut total_out : Int64
  priv mut max_output_bytes : Int64
  priv mut is_final : Bool
  priv mut use_fixed : Bool
  priv mut phase : InflatePhase
  priv cl_tbl : HuffmanTable
  priv lit_tbl : HuffmanTable
  priv dist_tbl : HuffmanTable
  priv offsets : FixedArray[Int32]
  priv bl_code : FixedArray[Int32]
  priv cl_lens : FixedArray[Int32]
  priv all_lens : FixedArray[Int32]
  priv stored_hdr : FixedArray[Byte]
  priv mut stored_hdr_got : Int32
  priv mut stored_rem : Int32
  priv mut dyn_hlit : Int32
  priv mut dyn_hdist : Int32
  priv mut dyn_hclen : Int32
  priv mut dyn_idx : Int32
  priv mut dyn_rep_sym : Int32
  priv mut cur_len_idx : Int32
  priv mut cur_match_len : Int32
  priv mut cur_dist_sym : Int32
  priv mut cur_copy_rem : Int32
  priv mut cur_copy_dist : Int32
  priv mut failed_err : GzipError?
}

///|
/// Creates a fresh resumable `InflateStream` with a 32 KiB sliding dictionary window.
/// Pass `max_output_bytes < 0L` to disable the decompression output cap.
pub fn InflateStream::new(
  max_output_bytes~ : Int64 = 67108864L,
) -> InflateStream {
  {
    bit_buf: 0UL,
    bit_cnt: 0,
    window: FixedArray::make(32768, b'\x00'),
    win_pos: 0,
    win_filled: 0,
    total_out: 0L,
    max_output_bytes,
    is_final: false,
    use_fixed: true,
    phase: BlockHeader,
    cl_tbl: HuffmanTable::new_empty(19, 7),
    lit_tbl: HuffmanTable::new_empty(288, 9),
    dist_tbl: HuffmanTable::new_empty(32, 8),
    offsets: FixedArray::make(16, 0),
    bl_code: FixedArray::make(16, 0),
    cl_lens: FixedArray::make(19, 0),
    all_lens: FixedArray::make(320, 0),
    stored_hdr: FixedArray::make(4, b'\x00'),
    stored_hdr_got: 0,
    stored_rem: 0,
    dyn_hlit: 0,
    dyn_hdist: 0,
    dyn_hclen: 0,
    dyn_idx: 0,
    dyn_rep_sym: 0,
    cur_len_idx: 0,
    cur_match_len: 0,
    cur_dist_sym: 0,
    cur_copy_rem: 0,
    cur_copy_dist: 0,
    failed_err: None,
  }
}

///|
/// Resets the stream for a new independent DEFLATE member without reallocating
/// the 32 KiB sliding window or Huffman lookup tables.
pub fn InflateStream::reset(
  self : InflateStream,
  max_output_bytes? : Int64,
) -> Unit {
  self.bit_buf = 0UL
  self.bit_cnt = 0
  self.win_pos = 0
  self.win_filled = 0
  self.total_out = 0L
  match max_output_bytes {
    Some(cap) => self.max_output_bytes = cap
    None => ()
  }
  self.is_final = false
  self.use_fixed = true
  self.phase = BlockHeader
  self.stored_hdr_got = 0
  self.stored_rem = 0
  self.dyn_hlit = 0
  self.dyn_hdist = 0
  self.dyn_hclen = 0
  self.dyn_idx = 0
  self.dyn_rep_sym = 0
  self.cur_len_idx = 0
  self.cur_match_len = 0
  self.cur_dist_sym = 0
  self.cur_copy_rem = 0
  self.cur_copy_dist = 0
  self.failed_err = None
}

///|
/// Returns the total number of uncompressed bytes produced in the current DEFLATE stream.
pub fn InflateStream::total_out(self : InflateStream) -> Int64 {
  self.total_out
}

///|
/// Returns the number of whole trailing bytes prefetched from an earlier input chunk
/// that remain buffered after `StreamEnd`.
pub fn InflateStream::trailing_bytes_count(self : InflateStream) -> Int32 {
  self.bit_cnt / 8
}

///|
/// Pops the next whole trailing byte buffered in the bit accumulator after `StreamEnd`, if any.
pub fn InflateStream::take_trailing_byte(self : InflateStream) -> Byte? {
  if self.bit_cnt >= 8 {
    let b = (self.bit_buf & 0xffUL).to_int().to_byte()
    self.bit_buf = self.bit_buf >> 8
    self.bit_cnt = self.bit_cnt - 8
    Some(b)
  } else {
    None
  }
}

///|
fn InflateStream::align_to_byte(self : InflateStream) -> Unit {
  let drop = self.bit_cnt & 7
  if drop > 0 {
    self.bit_buf = self.bit_buf >> drop
    self.bit_cnt = self.bit_cnt - drop
  }
}

///|
fn InflateStream::fail(
  self : InflateStream,
  err : GzipError,
  consumed : Int32,
  produced : Int32,
) -> InflateStep {
  self.failed_err = Some(err)
  self.phase = Errored
  { consumed, produced, status: Failed(err), }
}

///|
/// Non-destructively peeks the next Huffman symbol and its bit length `(sym, bit_len)`
/// across both the fast prefix table and the 10..15-bit slow path without mutating `bit_buf`.
fn InflateStream::try_peek_huffman(
  self : InflateStream,
  table : HuffmanTable,
) -> Result[(Int32, Int32), GzipError]? {
  if table.total_syms == 0 {
    return Some(
      Err(InvalidDeflateStream("cannot decode symbol from empty Huffman tree")),
    )
  }
  let entry = table.fast[(self.bit_buf & table.fast_mask.to_uint64()).to_int()]
  if entry != 0 {
    let len = entry >> 16
    if self.bit_cnt >= len {
      return Some(Ok((entry & 0xffff, len)))
    }
    return None
  }
  let mut tmp = self.bit_buf
  let mut code = 0
  let mut first = 0
  let mut index = 0
  for len in 1..<=table.max_bits {
    if len > self.bit_cnt {
      return None
    }
    let bit = (tmp & 1UL).to_int()
    tmp = tmp >> 1
    code = code | bit
    let count = table.counts[len]
    if code - count < first {
      return Some(Ok((table.symbols[index + (code - first)], len)))
    }
    index = index + count
    first = (first + count) << 1
    code = code << 1
  }
  Some(Err(InvalidDeflateStream("invalid Huffman code in DEFLATE stream")))
}

///|
fn InflateStream::try_decode_huffman(
  self : InflateStream,
  table : HuffmanTable,
) -> Result[Int32, GzipError]? {
  match self.try_peek_huffman(table) {
    None => None
    Some(Err(e)) => Some(Err(e))
    Some(Ok((sym, len))) => {
      self.bit_buf = self.bit_buf >> len
      self.bit_cnt = self.bit_cnt - len
      Some(Ok(sym))
    }
  }
}

///|
fn InflateStream::finish_stream(
  self : InflateStream,
  in_pos : Int32,
  produced : Int32,
) -> InflateStep {
  self.align_to_byte()
  let unread = self.bit_cnt / 8
  let back = if unread <= in_pos { unread } else { in_pos }
  let final_consumed = in_pos - back
  if back > 0 {
    self.bit_cnt = self.bit_cnt - back * 8
    if self.bit_cnt == 0 {
      self.bit_buf = 0UL
    } else {
      let mask = (1UL << self.bit_cnt) - 1UL
      self.bit_buf = self.bit_buf & mask
    }
  }
  self.phase = Done
  { consumed: final_consumed, produced, status: StreamEnd, }
}

///|
/// Advances DEFLATE decompression using compressed bytes from `src` and writing
/// uncompressed bytes into `dst[dst_off .. dst_off + dst_len]`.
pub fn InflateStream::step(
  self : InflateStream,
  src : BytesView,
  dst : FixedArray[Byte],
  dst_off : Int32,
  dst_len : Int32,
) -> InflateStep {
  if dst_off < 0 || dst_len < 0 || dst_len > dst.length() - dst_off {
    return self.fail(
      InvalidDeflateStream("invalid InflateStream destination slice"),
      0,
      0,
    )
  }
  let src_len = src.length()
  let dst_end = dst_off + dst_len
  let mut in_pos = 0
  let mut out_pos = dst_off
  let window = self.window

  while true {
    match self.phase {
      Errored => {
        let err = self.failed_err.unwrap_or(
          InvalidDeflateStream("InflateStream in errored state"),
        )
        return {
          consumed: in_pos,
          produced: out_pos - dst_off,
          status: Failed(err),
        }
      }
      Done =>
        return {
          consumed: in_pos,
          produced: out_pos - dst_off,
          status: StreamEnd,
        }
      BlockHeader => {
        while self.bit_cnt <= 56 && in_pos < src_len {
          self.bit_buf = self.bit_buf |
            (src[in_pos].to_uint().to_uint64() << self.bit_cnt)
          self.bit_cnt = self.bit_cnt + 8
          in_pos = in_pos + 1
        }
        if self.bit_cnt < 3 {
          return {
            consumed: in_pos,
            produced: out_pos - dst_off,
            status: NeedMoreInput,
          }
        }
        let bfinal = (self.bit_buf & 1UL).to_int()
        let btype = ((self.bit_buf >> 1) & 3UL).to_int()
        self.bit_buf = self.bit_buf >> 3
        self.bit_cnt = self.bit_cnt - 3
        self.is_final = bfinal != 0
        if btype == 0 {
          self.align_to_byte()
          self.stored_hdr_got = 0
          self.phase = StoredHeader
        } else if btype == 1 {
          self.use_fixed = true
          self.phase = DecodeLitLen
        } else if btype == 2 {
          self.use_fixed = false
          self.phase = DynHeader
        } else {
          return self.fail(
            InvalidDeflateStream("reserved DEFLATE block type 3"),
            in_pos,
            out_pos - dst_off,
          )
        }
      }
      StoredHeader => {
        while self.stored_hdr_got < 4 {
          if self.bit_cnt >= 8 {
            self.stored_hdr[self.stored_hdr_got] = (self.bit_buf & 0xffUL)
              .to_int()
              .to_byte()
            self.bit_buf = self.bit_buf >> 8
            self.bit_cnt = self.bit_cnt - 8
            self.stored_hdr_got = self.stored_hdr_got + 1
          } else if in_pos < src_len {
            self.stored_hdr[self.stored_hdr_got] = src[in_pos]
            in_pos = in_pos + 1
            self.stored_hdr_got = self.stored_hdr_got + 1
          } else {
            return {
              consumed: in_pos,
              produced: out_pos - dst_off,
              status: NeedMoreInput,
            }
          }
        }
        let len = self.stored_hdr[0].to_int() |
          (self.stored_hdr[1].to_int() << 8)
        let nlen = self.stored_hdr[2].to_int() |
          (self.stored_hdr[3].to_int() << 8)
        if (len ^ 0xffff) != nlen {
          return self.fail(
            InvalidDeflateStream("stored block LEN/NLEN mismatch"),
            in_pos,
            out_pos - dst_off,
          )
        }
        self.stored_rem = len
        if len == 0 {
          if self.is_final {
            return self.finish_stream(in_pos, out_pos - dst_off)
          }
          self.phase = BlockHeader
        } else {
          self.phase = StoredBody
        }
      }
      StoredBody => {
        while self.stored_rem > 0 {
          if out_pos >= dst_end {
            return {
              consumed: in_pos,
              produced: out_pos - dst_off,
              status: OutputFull,
            }
          }
          if self.max_output_bytes >= 0L &&
            self.total_out >= self.max_output_bytes {
            return self.fail(
              LimitExceeded(
                "decompressed stream exceeds max_output_bytes limit",
              ),
              in_pos,
              out_pos - dst_off,
            )
          }
          if self.bit_cnt >= 8 {
            let b = (self.bit_buf & 0xffUL).to_int().to_byte()
            self.bit_buf = self.bit_buf >> 8
            self.bit_cnt = self.bit_cnt - 8
            dst[out_pos] = b
            out_pos = out_pos + 1
            window[self.win_pos] = b
            self.win_pos = (self.win_pos + 1) & 0x7fff
            if self.win_filled < 32768 {
              self.win_filled = self.win_filled + 1
            }
            self.total_out = self.total_out + 1L
            self.stored_rem = self.stored_rem - 1
          } else if in_pos < src_len {
            let avail_in = src_len - in_pos
            let avail_out = dst_end - out_pos
            let mut n = if self.stored_rem < avail_in {
              self.stored_rem
            } else {
              avail_in
            }
            if avail_out < n {
              n = avail_out
            }
            if self.max_output_bytes >= 0L {
              let rem_cap = self.max_output_bytes - self.total_out
              if rem_cap <= 0L {
                return self.fail(
                  LimitExceeded(
                    "decompressed stream exceeds max_output_bytes limit",
                  ),
                  in_pos,
                  out_pos - dst_off,
                )
              }
              if rem_cap < n.to_int64() {
                n = rem_cap.to_int()
              }
            }
            let mut wp = self.win_pos
            for i in 0..<n {
              let b = src[in_pos + i]
              dst[out_pos + i] = b
              window[wp] = b
              wp = (wp + 1) & 0x7fff
            }
            in_pos = in_pos + n
            out_pos = out_pos + n
            self.win_pos = wp
            let next_filled = self.win_filled + n
            self.win_filled = if next_filled > 32768 {
              32768
            } else {
              next_filled
            }
            self.total_out = self.total_out + n.to_int64()
            self.stored_rem = self.stored_rem - n
          } else {
            return {
              consumed: in_pos,
              produced: out_pos - dst_off,
              status: NeedMoreInput,
            }
          }
        }
        if self.is_final {
          return self.finish_stream(in_pos, out_pos - dst_off)
        }
        self.phase = BlockHeader
      }
      DynHeader => {
        while self.bit_cnt <= 56 && in_pos < src_len {
          self.bit_buf = self.bit_buf |
            (src[in_pos].to_uint().to_uint64() << self.bit_cnt)
          self.bit_cnt = self.bit_cnt + 8
          in_pos = in_pos + 1
        }
        if self.bit_cnt < 14 {
          return {
            consumed: in_pos,
            produced: out_pos - dst_off,
            status: NeedMoreInput,
          }
        }
        let hlit = (self.bit_buf & 0x1fUL).to_int() + 257
        let hdist = ((self.bit_buf >> 5) & 0x1fUL).to_int() + 1
        let hclen = ((self.bit_buf >> 10) & 0xfUL).to_int() + 4
        self.bit_buf = self.bit_buf >> 14
        self.bit_cnt = self.bit_cnt - 14
        if hlit > 286 || hdist > 30 {
          return self.fail(
            InvalidDeflateStream("invalid dynamic Huffman symbol counts"),
            in_pos,
            out_pos - dst_off,
          )
        }
        for i in 0..<19 {
          self.cl_lens[i] = 0
        }
        self.dyn_hlit = hlit
        self.dyn_hdist = hdist
        self.dyn_hclen = hclen
        self.dyn_idx = 0
        self.phase = DynCodeLens
      }
      DynCodeLens => {
        while self.dyn_idx < self.dyn_hclen {
          while self.bit_cnt <= 56 && in_pos < src_len {
            self.bit_buf = self.bit_buf |
              (src[in_pos].to_uint().to_uint64() << self.bit_cnt)
            self.bit_cnt = self.bit_cnt + 8
            in_pos = in_pos + 1
          }
          if self.bit_cnt < 3 {
            return {
              consumed: in_pos,
              produced: out_pos - dst_off,
              status: NeedMoreInput,
            }
          }
          let v = (self.bit_buf & 7UL).to_int()
          self.bit_buf = self.bit_buf >> 3
          self.bit_cnt = self.bit_cnt - 3
          self.cl_lens[codelen_order[self.dyn_idx]] = v
          self.dyn_idx = self.dyn_idx + 1
        }
        match
          build_huffman_into(
            self.cl_lens,
            0,
            19,
            self.cl_tbl,
            self.offsets,
            self.bl_code,
            allow_empty=false,
          ) {
          Ok(_) => ()
          Err(e) => return self.fail(e, in_pos, out_pos - dst_off)
        }
        self.dyn_idx = 0
        self.dyn_rep_sym = 0
        self.phase = DynSymLens
      }
      DynSymLens => {
        let total = self.dyn_hlit + self.dyn_hdist
        while self.dyn_idx < total {
          while self.bit_cnt <= 56 && in_pos < src_len {
            self.bit_buf = self.bit_buf |
              (src[in_pos].to_uint().to_uint64() << self.bit_cnt)
            self.bit_cnt = self.bit_cnt + 8
            in_pos = in_pos + 1
          }
          if self.dyn_rep_sym != 0 {
            let sym = self.dyn_rep_sym
            let (ebits, base, rep_len) = if sym == 16 {
              (2, 3, self.all_lens[self.dyn_idx - 1])
            } else if sym == 17 {
              (3, 3, 0)
            } else {
              (7, 11, 0)
            }
            if self.bit_cnt < ebits {
              return {
                consumed: in_pos,
                produced: out_pos - dst_off,
                status: NeedMoreInput,
              }
            }
            let extra = (self.bit_buf & ((1UL << ebits) - 1UL)).to_int()
            self.bit_buf = self.bit_buf >> ebits
            self.bit_cnt = self.bit_cnt - ebits
            self.dyn_rep_sym = 0
            let rep_cnt = base + extra
            if self.dyn_idx + rep_cnt > total {
              return self.fail(
                InvalidDeflateStream(
                  "dynamic Huffman code lengths overflow table",
                ),
                in_pos,
                out_pos - dst_off,
              )
            }
            for _ in 0..<rep_cnt {
              self.all_lens[self.dyn_idx] = rep_len
              self.dyn_idx = self.dyn_idx + 1
            }
          } else {
            match self.try_decode_huffman(self.cl_tbl) {
              None =>
                return {
                  consumed: in_pos,
                  produced: out_pos - dst_off,
                  status: NeedMoreInput,
                }
              Some(Err(e)) => return self.fail(e, in_pos, out_pos - dst_off)
              Some(Ok(sym)) =>
                if sym < 16 {
                  self.all_lens[self.dyn_idx] = sym
                  self.dyn_idx = self.dyn_idx + 1
                } else {
                  if sym == 16 && self.dyn_idx == 0 {
                    return self.fail(
                      InvalidDeflateStream("code length repeat 16 at index 0"),
                      in_pos,
                      out_pos - dst_off,
                    )
                  }
                  self.dyn_rep_sym = sym
                }
            }
          }
        }
        if self.all_lens[256] == 0 {
          return self.fail(
            InvalidDeflateStream("missing end-of-block symbol 256"),
            in_pos,
            out_pos - dst_off,
          )
        }
        match
          build_huffman_into(
            self.all_lens,
            0,
            self.dyn_hlit,
            self.lit_tbl,
            self.offsets,
            self.bl_code,
            allow_empty=false,
          ) {
          Ok(_) => ()
          Err(e) => return self.fail(e, in_pos, out_pos - dst_off)
        }
        match
          build_huffman_into(
            self.all_lens,
            self.dyn_hlit,
            self.dyn_hdist,
            self.dist_tbl,
            self.offsets,
            self.bl_code,
            allow_empty=true,
          ) {
          Ok(_) => ()
          Err(e) => return self.fail(e, in_pos, out_pos - dst_off)
        }
        self.phase = DecodeLitLen
      }
      DecodeLitLen => {
        let (lit_tbl, dist_tbl) = if self.use_fixed {
          fixed_tables
        } else {
          (self.lit_tbl, self.dist_tbl)
        }
        // Fast path: when avail_in >= 6 and avail_out >= 258 (and cap slack >= 258)
        let lit_fast = lit_tbl.fast
        let lit_mask = lit_tbl.fast_mask.to_uint64()
        let dist_fast = dist_tbl.fast
        let dist_mask = dist_tbl.fast_mask.to_uint64()
        while src_len - in_pos >= 6 && dst_end - out_pos >= 258 {
          if self.max_output_bytes >= 0L &&
            self.max_output_bytes - self.total_out < 258L {
            break
          }
          while self.bit_cnt <= 56 && in_pos < src_len {
            self.bit_buf = self.bit_buf |
              (src[in_pos].to_uint().to_uint64() << self.bit_cnt)
            self.bit_cnt = self.bit_cnt + 8
            in_pos = in_pos + 1
          }
          let entry = lit_fast[(self.bit_buf & lit_mask).to_int()]
          if entry == 0 {
            break
          }
          let clen = entry >> 16
          let sym = entry & 0xffff
          self.bit_buf = self.bit_buf >> clen
          self.bit_cnt = self.bit_cnt - clen
          if sym < 256 {
            let b = sym.to_byte()
            dst[out_pos] = b
            out_pos = out_pos + 1
            window[self.win_pos] = b
            self.win_pos = (self.win_pos + 1) & 0x7fff
            if self.win_filled < 32768 {
              self.win_filled = self.win_filled + 1
            }
            self.total_out = self.total_out + 1L
          } else if sym == 256 {
            if self.is_final {
              return self.finish_stream(in_pos, out_pos - dst_off)
            }
            self.phase = BlockHeader
            break
          } else {
            let l_idx = sym - 257
            if l_idx < 0 || l_idx >= 29 {
              return self.fail(
                InvalidDeflateStream(
                  "invalid literal/length symbol \{sym.to_string()}",
                ),
                in_pos,
                out_pos - dst_off,
              )
            }
            let le = len_extra[l_idx]
            let extra_l = if le > 0 {
              let v = (self.bit_buf & ((1UL << le) - 1UL)).to_int()
              self.bit_buf = self.bit_buf >> le
              self.bit_cnt = self.bit_cnt - le
              v
            } else {
              0
            }
            let match_len = len_base[l_idx] + extra_l
            let d_entry = dist_fast[(self.bit_buf & dist_mask).to_int()]
            if d_entry == 0 {
              self.cur_match_len = match_len
              self.phase = DecodeDist
              break
            }
            let dlen = d_entry >> 16
            let d_sym = d_entry & 0xffff
            self.bit_buf = self.bit_buf >> dlen
            self.bit_cnt = self.bit_cnt - dlen
            if d_sym < 0 || d_sym >= 30 {
              return self.fail(
                InvalidDeflateStream(
                  "invalid distance symbol \{d_sym.to_string()}",
                ),
                in_pos,
                out_pos - dst_off,
              )
            }
            let de = dist_extra[d_sym]
            let extra_d = if de > 0 {
              let v = (self.bit_buf & ((1UL << de) - 1UL)).to_int()
              self.bit_buf = self.bit_buf >> de
              self.bit_cnt = self.bit_cnt - de
              v
            } else {
              0
            }
            let dist = dist_base[d_sym] + extra_d
            if dist <= 0 || dist > self.win_filled {
              return self.fail(
                InvalidDeflateStream(
                  "DEFLATE match distance exceeds output history",
                ),
                in_pos,
                out_pos - dst_off,
              )
            }
            let mut wp = self.win_pos
            for _ in 0..<match_len {
              let b = window[(wp - dist) & 0x7fff]
              dst[out_pos] = b
              out_pos = out_pos + 1
              window[wp] = b
              wp = (wp + 1) & 0x7fff
            }
            self.win_pos = wp
            let next_filled = self.win_filled + match_len
            self.win_filled = if next_filled > 32768 {
              32768
            } else {
              next_filled
            }
            self.total_out = self.total_out + match_len.to_int64()
          }
        }
        if self.phase != DecodeLitLen {
          continue
        }
        // General resumable single-symbol path
        while self.bit_cnt <= 56 && in_pos < src_len {
          self.bit_buf = self.bit_buf |
            (src[in_pos].to_uint().to_uint64() << self.bit_cnt)
          self.bit_cnt = self.bit_cnt + 8
          in_pos = in_pos + 1
        }
        // Check output space before consuming a literal; EOB (256) of ANY length (1..15 bits) needs 0 output space!
        if out_pos >= dst_end {
          match self.try_peek_huffman(lit_tbl) {
            Some(Ok((256, clen))) => {
              self.bit_buf = self.bit_buf >> clen
              self.bit_cnt = self.bit_cnt - clen
              if self.is_final {
                return self.finish_stream(in_pos, out_pos - dst_off)
              }
              self.phase = BlockHeader
              continue
            }
            Some(Err(e)) => return self.fail(e, in_pos, out_pos - dst_off)
            None =>
              if out_pos == dst_off {
                return { consumed: in_pos, produced: 0, status: NeedMoreInput, }
              } else {
                return {
                  consumed: in_pos,
                  produced: out_pos - dst_off,
                  status: OutputFull,
                }
              }
            Some(Ok(_)) =>
              return {
                consumed: in_pos,
                produced: out_pos - dst_off,
                status: OutputFull,
              }
          }
        }
        match self.try_decode_huffman(lit_tbl) {
          None =>
            return {
              consumed: in_pos,
              produced: out_pos - dst_off,
              status: NeedMoreInput,
            }
          Some(Err(e)) => return self.fail(e, in_pos, out_pos - dst_off)
          Some(Ok(sym)) =>
            if sym < 256 {
              if self.max_output_bytes >= 0L &&
                self.total_out >= self.max_output_bytes {
                return self.fail(
                  LimitExceeded(
                    "decompressed stream exceeds max_output_bytes limit",
                  ),
                  in_pos,
                  out_pos - dst_off,
                )
              }
              let b = sym.to_byte()
              dst[out_pos] = b
              out_pos = out_pos + 1
              window[self.win_pos] = b
              self.win_pos = (self.win_pos + 1) & 0x7fff
              if self.win_filled < 32768 {
                self.win_filled = self.win_filled + 1
              }
              self.total_out = self.total_out + 1L
            } else if sym == 256 {
              if self.is_final {
                return self.finish_stream(in_pos, out_pos - dst_off)
              }
              self.phase = BlockHeader
            } else {
              let l_idx = sym - 257
              if l_idx < 0 || l_idx >= 29 {
                return self.fail(
                  InvalidDeflateStream(
                    "invalid literal/length symbol \{sym.to_string()}",
                  ),
                  in_pos,
                  out_pos - dst_off,
                )
              }
              self.cur_len_idx = l_idx
              self.phase = ReadLenExtra
            }
        }
      }
      ReadLenExtra => {
        let le = len_extra[self.cur_len_idx]
        if le > 0 {
          while self.bit_cnt <= 56 && in_pos < src_len {
            self.bit_buf = self.bit_buf |
              (src[in_pos].to_uint().to_uint64() << self.bit_cnt)
            self.bit_cnt = self.bit_cnt + 8
            in_pos = in_pos + 1
          }
          if self.bit_cnt < le {
            return {
              consumed: in_pos,
              produced: out_pos - dst_off,
              status: NeedMoreInput,
            }
          }
          let extra_l = (self.bit_buf & ((1UL << le) - 1UL)).to_int()
          self.bit_buf = self.bit_buf >> le
          self.bit_cnt = self.bit_cnt - le
          self.cur_match_len = len_base[self.cur_len_idx] + extra_l
        } else {
          self.cur_match_len = len_base[self.cur_len_idx]
        }
        self.phase = DecodeDist
      }
      DecodeDist => {
        let dist_tbl = if self.use_fixed {
          fixed_tables.1
        } else {
          self.dist_tbl
        }
        while self.bit_cnt <= 56 && in_pos < src_len {
          self.bit_buf = self.bit_buf |
            (src[in_pos].to_uint().to_uint64() << self.bit_cnt)
          self.bit_cnt = self.bit_cnt + 8
          in_pos = in_pos + 1
        }
        match self.try_decode_huffman(dist_tbl) {
          None =>
            return {
              consumed: in_pos,
              produced: out_pos - dst_off,
              status: NeedMoreInput,
            }
          Some(Err(e)) => return self.fail(e, in_pos, out_pos - dst_off)
          Some(Ok(d_sym)) => {
            if d_sym < 0 || d_sym >= 30 {
              return self.fail(
                InvalidDeflateStream(
                  "invalid distance symbol \{d_sym.to_string()}",
                ),
                in_pos,
                out_pos - dst_off,
              )
            }
            self.cur_dist_sym = d_sym
            self.phase = ReadDistExtra
          }
        }
      }
      ReadDistExtra => {
        let de = dist_extra[self.cur_dist_sym]
        let extra_d = if de > 0 {
          while self.bit_cnt <= 56 && in_pos < src_len {
            self.bit_buf = self.bit_buf |
              (src[in_pos].to_uint().to_uint64() << self.bit_cnt)
            self.bit_cnt = self.bit_cnt + 8
            in_pos = in_pos + 1
          }
          if self.bit_cnt < de {
            return {
              consumed: in_pos,
              produced: out_pos - dst_off,
              status: NeedMoreInput,
            }
          }
          let v = (self.bit_buf & ((1UL << de) - 1UL)).to_int()
          self.bit_buf = self.bit_buf >> de
          self.bit_cnt = self.bit_cnt - de
          v
        } else {
          0
        }
        let dist = dist_base[self.cur_dist_sym] + extra_d
        if dist <= 0 || dist > self.win_filled {
          return self.fail(
            InvalidDeflateStream(
              "DEFLATE match distance exceeds output history",
            ),
            in_pos,
            out_pos - dst_off,
          )
        }
        self.cur_copy_dist = dist
        self.cur_copy_rem = self.cur_match_len
        self.phase = CopyMatch
      }
      CopyMatch => {
        if self.cur_copy_rem > 0 && out_pos >= dst_end {
          return {
            consumed: in_pos,
            produced: out_pos - dst_off,
            status: OutputFull,
          }
        }
        if self.max_output_bytes >= 0L &&
          self.max_output_bytes - self.total_out < self.cur_copy_rem.to_int64() {
          return self.fail(
            LimitExceeded("decompressed stream exceeds max_output_bytes limit"),
            in_pos,
            out_pos - dst_off,
          )
        }
        let avail_out = dst_end - out_pos
        let step_n = if self.cur_copy_rem < avail_out {
          self.cur_copy_rem
        } else {
          avail_out
        }
        let dist = self.cur_copy_dist
        let mut wp = self.win_pos
        for _ in 0..<step_n {
          let b = window[(wp - dist) & 0x7fff]
          dst[out_pos] = b
          out_pos = out_pos + 1
          window[wp] = b
          wp = (wp + 1) & 0x7fff
        }
        self.win_pos = wp
        let next_filled = self.win_filled + step_n
        self.win_filled = if next_filled > 32768 { 32768 } else { next_filled }
        self.total_out = self.total_out + step_n.to_int64()
        self.cur_copy_rem = self.cur_copy_rem - step_n
        if self.cur_copy_rem > 0 {
          return {
            consumed: in_pos,
            produced: out_pos - dst_off,
            status: OutputFull,
          }
        }
        self.phase = DecodeLitLen
      }
    }
  }
  { consumed: in_pos, produced: out_pos - dst_off, status: NeedMoreInput, }
}
