///|
/// Status returned by a single incremental step of `GzipMemberStream`.
#derive(Eq, Debug)
pub(all) enum GzipStreamStatus {
  NeedMoreInput
  OutputFull
  MemberEnd(Int64, Int64, UInt32)
  Failed(GzipError)
}

///|
/// Result of one resumable `GzipMemberStream::step` invocation.
#derive(Eq, Debug)
pub(all) struct GzipStreamStep {
  consumed : Int32
  produced : Int32
  status : GzipStreamStatus
}

///|
#derive(Eq)
priv enum GzipPhase {
  Idle
  HeaderFixed
  HeaderXlen
  HeaderExtra
  HeaderName
  HeaderComment
  HeaderCrc16
  Deflate
  Trailer
  Errored
}

///|
/// Incremental, constant-memory RFC 1952 multi-member Gzip stream decoder.
/// Processes arbitrary input chunk sizes and output buffer capacities while
/// tracking exact compressed `(offset, length)` per member and validating
/// `FHCRC16`, `CRC-32`, and `ISIZE (mod 2^32)` without buffering entire members.
struct GzipMemberStream {
  inflate : InflateStream
  crc : Crc32Hasher
  header_crc : Crc32Hasher
  mut phase : GzipPhase
  hdr_buf : FixedArray[Byte]
  mut hdr_got : Int32
  mut flg : Int32
  xlen_buf : FixedArray[Byte]
  mut xlen_got : Int32
  mut extra_rem : Int32
  hcrc_buf : FixedArray[Byte]
  mut hcrc_got : Int32
  trailer_buf : FixedArray[Byte]
  mut trailer_got : Int32
  mut base_offset : Int64
  mut stream_offset : Int64
  mut member_start_offset : Int64
  mut member_compressed_bytes : Int64
  mut member_out_bytes : Int64
  mut max_member_output_bytes : Int64
  mut max_compressed_bytes : Int64
  mut failed_err : GzipError?
}

///|
/// Creates a fresh incremental RFC 1952 multi-member Gzip stream decoder.
pub fn GzipMemberStream::new(
  base_offset~ : Int64 = 0L,
  max_member_output_bytes~ : Int64 = 67108864L,
  max_compressed_bytes~ : Int64 = -1L,
) -> GzipMemberStream {
  {
    inflate: InflateStream::new(max_output_bytes=max_member_output_bytes),
    crc: Crc32Hasher::new(),
    header_crc: Crc32Hasher::new(),
    phase: Idle,
    hdr_buf: FixedArray::make(10, b'\x00'),
    hdr_got: 0,
    flg: 0,
    xlen_buf: FixedArray::make(2, b'\x00'),
    xlen_got: 0,
    extra_rem: 0,
    hcrc_buf: FixedArray::make(2, b'\x00'),
    hcrc_got: 0,
    trailer_buf: FixedArray::make(8, b'\x00'),
    trailer_got: 0,
    base_offset,
    stream_offset: base_offset,
    member_start_offset: base_offset,
    member_compressed_bytes: 0L,
    member_out_bytes: 0L,
    max_member_output_bytes,
    max_compressed_bytes,
    failed_err: None,
  }
}

///|
/// Returns `true` when positioned cleanly on a member boundary (no partial member in progress).
pub fn GzipMemberStream::is_idle(self : GzipMemberStream) -> Bool {
  self.phase == Idle
}

///|
/// Returns the cumulative number of compressed input bytes consumed across all completed
/// and in-progress members since `base_offset`.
pub fn GzipMemberStream::bytes_consumed(self : GzipMemberStream) -> Int64 {
  self.stream_offset - self.base_offset
}

///|
/// Returns the starting compressed byte offset of the current (or next) member.
pub fn GzipMemberStream::current_member_offset(
  self : GzipMemberStream,
) -> Int64 {
  self.member_start_offset
}

///|
/// Returns the number of compressed bytes consumed within the current member so far.
pub fn GzipMemberStream::current_member_bytes(self : GzipMemberStream) -> Int64 {
  self.member_compressed_bytes
}

///|
/// Resets the decoder to a clean member boundary at `base_offset`, optionally
/// updating `max_member_output_bytes` and/or `max_compressed_bytes`.
pub fn GzipMemberStream::reset(
  self : GzipMemberStream,
  base_offset~ : Int64 = 0L,
  max_member_output_bytes? : Int64,
  max_compressed_bytes? : Int64,
) -> Unit {
  match max_member_output_bytes {
    Some(v) => self.max_member_output_bytes = v
    None => ()
  }
  match max_compressed_bytes {
    Some(v) => self.max_compressed_bytes = v
    None => ()
  }
  self.inflate.reset(max_output_bytes=self.max_member_output_bytes)
  self.crc.reset()
  self.header_crc.reset()
  self.phase = Idle
  self.hdr_got = 0
  self.flg = 0
  self.xlen_got = 0
  self.extra_rem = 0
  self.hcrc_got = 0
  self.trailer_got = 0
  self.base_offset = base_offset
  self.stream_offset = base_offset
  self.member_start_offset = base_offset
  self.member_compressed_bytes = 0L
  self.member_out_bytes = 0L
  self.failed_err = None
}

///|
fn GzipMemberStream::fail(
  self : GzipMemberStream,
  err : GzipError,
  consumed : Int32,
  produced : Int32,
) -> GzipStreamStep {
  self.failed_err = Some(err)
  self.phase = Errored
  { consumed, produced, status: Failed(err), }
}

///|
fn GzipMemberStream::advance_after_fixed_header(
  self : GzipMemberStream,
) -> Unit {
  if (self.flg & 0x04) != 0 {
    self.xlen_got = 0
    self.phase = HeaderXlen
  } else if (self.flg & 0x08) != 0 {
    self.phase = HeaderName
  } else if (self.flg & 0x10) != 0 {
    self.phase = HeaderComment
  } else if (self.flg & 0x02) != 0 {
    self.hcrc_got = 0
    self.phase = HeaderCrc16
  } else {
    self.start_deflate()
  }
}

///|
fn GzipMemberStream::advance_after_extra(self : GzipMemberStream) -> Unit {
  if (self.flg & 0x08) != 0 {
    self.phase = HeaderName
  } else if (self.flg & 0x10) != 0 {
    self.phase = HeaderComment
  } else if (self.flg & 0x02) != 0 {
    self.hcrc_got = 0
    self.phase = HeaderCrc16
  } else {
    self.start_deflate()
  }
}

///|
fn GzipMemberStream::advance_after_name(self : GzipMemberStream) -> Unit {
  if (self.flg & 0x10) != 0 {
    self.phase = HeaderComment
  } else if (self.flg & 0x02) != 0 {
    self.hcrc_got = 0
    self.phase = HeaderCrc16
  } else {
    self.start_deflate()
  }
}

///|
fn GzipMemberStream::advance_after_comment(self : GzipMemberStream) -> Unit {
  if (self.flg & 0x02) != 0 {
    self.hcrc_got = 0
    self.phase = HeaderCrc16
  } else {
    self.start_deflate()
  }
}

///|
fn GzipMemberStream::start_deflate(self : GzipMemberStream) -> Unit {
  self.inflate.reset(max_output_bytes=self.max_member_output_bytes)
  self.crc.reset()
  self.member_out_bytes = 0L
  self.phase = Deflate
}

///|
fn GzipMemberStream::check_comp_limit(
  self : GzipMemberStream,
  consumed : Int32,
  produced : Int32,
) -> GzipStreamStep? {
  if self.max_compressed_bytes >= 0L &&
    self.member_compressed_bytes > self.max_compressed_bytes {
    return Some(
      self.fail(
        LimitExceeded(
          "incomplete RFC 1952 Gzip member (\{self.member_compressed_bytes.to_string()} bytes) exceeds compressed member limit (\{self.max_compressed_bytes.to_string()})",
        ),
        consumed,
        produced,
      ),
    )
  }
  None
}

///|
fn GzipMemberStream::check_comp_limit_with_trailer(
  self : GzipMemberStream,
  consumed : Int32,
  produced : Int32,
  prefetched_trailer : Int32,
) -> GzipStreamStep? {
  let needed = if prefetched_trailer >= 8 {
    0L
  } else {
    8L - prefetched_trailer.to_int64()
  }
  if self.max_compressed_bytes >= 0L &&
    (
      self.max_compressed_bytes < needed ||
      self.member_compressed_bytes > self.max_compressed_bytes - needed
    ) {
    return Some(
      self.fail(
        LimitExceeded(
          "incomplete RFC 1952 Gzip member (\{self.member_compressed_bytes.to_string()} bytes) exceeds compressed member limit (\{self.max_compressed_bytes.to_string()})",
        ),
        consumed,
        produced,
      ),
    )
  }
  None
}

///|
fn read_u32_le_fixed(buf : FixedArray[Byte], off : Int32) -> UInt32 {
  buf[off].to_uint() |
  (buf[off + 1].to_uint() << 8) |
  (buf[off + 2].to_uint() << 16) |
  (buf[off + 3].to_uint() << 24)
}

///|
/// Advances incremental Gzip decoding over `src`, writing uncompressed payload
/// bytes into `dst[dst_off .. dst_off + dst_len]`. Stops cleanly at `MemberEnd`
/// (after verifying CRC-32 and ISIZE) so callers can commit per-member metadata.
pub fn GzipMemberStream::step(
  self : GzipMemberStream,
  src : BytesView,
  dst : FixedArray[Byte],
  dst_off : Int32,
  dst_len : Int32,
) -> GzipStreamStep {
  if dst_off < 0 || dst_len < 0 || dst_len > dst.length() - dst_off {
    return self.fail(
      InvalidHeader("invalid GzipMemberStream destination slice"),
      0,
      0,
    )
  }
  let src_len = src.length()
  let mut in_pos = 0
  let mut out_pos = dst_off
  let dst_end = dst_off + dst_len

  while true {
    match self.phase {
      Errored => {
        let err = self.failed_err.unwrap_or(
          InvalidHeader("GzipMemberStream in errored state"),
        )
        return {
          consumed: in_pos,
          produced: out_pos - dst_off,
          status: Failed(err),
        }
      }
      Idle => {
        if in_pos >= src_len {
          return {
            consumed: in_pos,
            produced: out_pos - dst_off,
            status: NeedMoreInput,
          }
        }
        self.member_start_offset = self.stream_offset
        self.member_compressed_bytes = 0L
        self.member_out_bytes = 0L
        self.hdr_got = 0
        self.flg = 0
        self.header_crc.reset()
        self.phase = HeaderFixed
      }
      HeaderFixed => {
        if self.max_compressed_bytes >= 0L &&
          self.max_compressed_bytes < 10L &&
          src_len.to_int64() > self.max_compressed_bytes {
          return self.fail(
            LimitExceeded(
              "incomplete RFC 1952 Gzip member (\{self.member_compressed_bytes.to_string()} bytes) exceeds compressed member limit (\{self.max_compressed_bytes.to_string()})",
            ),
            in_pos,
            out_pos - dst_off,
          )
        }
        while self.hdr_got < 10 {
          if in_pos >= src_len {
            match self.check_comp_limit(in_pos, out_pos - dst_off) {
              Some(s) => return s
              None => ()
            }
            return {
              consumed: in_pos,
              produced: out_pos - dst_off,
              status: NeedMoreInput,
            }
          }
          let b = src[in_pos]
          in_pos = in_pos + 1
          self.stream_offset = self.stream_offset + 1L
          self.member_compressed_bytes = self.member_compressed_bytes + 1L
          self.hdr_buf[self.hdr_got] = b
          self.header_crc.update_byte(b)
          self.hdr_got = self.hdr_got + 1
        }
        if self.hdr_buf[0] != b'\x1f' || self.hdr_buf[1] != b'\x8b' {
          return self.fail(
            InvalidHeader(
              "invalid gzip magic bytes at offset \{self.member_start_offset.to_string()}",
            ),
            in_pos,
            out_pos - dst_off,
          )
        }
        if self.hdr_buf[2] != b'\x08' {
          return self.fail(
            InvalidHeader(
              "unsupported gzip compression method \{self.hdr_buf[2].to_int().to_string()}",
            ),
            in_pos,
            out_pos - dst_off,
          )
        }
        let flg = self.hdr_buf[3].to_int()
        if (flg & 0xe0) != 0 {
          return self.fail(
            InvalidHeader("reserved gzip header flags set"),
            in_pos,
            out_pos - dst_off,
          )
        }
        self.flg = flg
        match self.check_comp_limit(in_pos, out_pos - dst_off) {
          Some(s) => return s
          None => ()
        }
        match self.check_comp_limit_with_trailer(in_pos, out_pos - dst_off, 0) {
          Some(s) => return s
          None => ()
        }
        self.advance_after_fixed_header()
      }
      HeaderXlen => {
        while self.xlen_got < 2 {
          if in_pos >= src_len {
            match self.check_comp_limit(in_pos, out_pos - dst_off) {
              Some(s) => return s
              None => ()
            }
            return {
              consumed: in_pos,
              produced: out_pos - dst_off,
              status: NeedMoreInput,
            }
          }
          let b = src[in_pos]
          in_pos = in_pos + 1
          self.stream_offset = self.stream_offset + 1L
          self.member_compressed_bytes = self.member_compressed_bytes + 1L
          self.xlen_buf[self.xlen_got] = b
          if (self.flg & 0x02) != 0 {
            self.header_crc.update_byte(b)
          }
          self.xlen_got = self.xlen_got + 1
        }
        let xlen = self.xlen_buf[0].to_int() | (self.xlen_buf[1].to_int() << 8)
        self.extra_rem = xlen
        match self.check_comp_limit(in_pos, out_pos - dst_off) {
          Some(s) => return s
          None => ()
        }
        if xlen == 0 {
          self.advance_after_extra()
        } else {
          self.phase = HeaderExtra
        }
      }
      HeaderExtra => {
        while self.extra_rem > 0 {
          if in_pos >= src_len {
            return {
              consumed: in_pos,
              produced: out_pos - dst_off,
              status: NeedMoreInput,
            }
          }
          let avail = src_len - in_pos
          let take = if self.extra_rem < avail { self.extra_rem } else { avail }
          if (self.flg & 0x02) != 0 {
            self.header_crc.update(src[in_pos:in_pos + take])
          }
          in_pos = in_pos + take
          self.stream_offset = self.stream_offset + take.to_int64()
          self.member_compressed_bytes = self.member_compressed_bytes +
            take.to_int64()
          self.extra_rem = self.extra_rem - take
          match self.check_comp_limit(in_pos, out_pos - dst_off) {
            Some(s) => return s
            None => ()
          }
        }
        self.advance_after_extra()
      }
      HeaderName => {
        let mut done_name = false
        while in_pos < src_len {
          let b = src[in_pos]
          in_pos = in_pos + 1
          self.stream_offset = self.stream_offset + 1L
          self.member_compressed_bytes = self.member_compressed_bytes + 1L
          if (self.flg & 0x02) != 0 {
            self.header_crc.update_byte(b)
          }
          if b == b'\x00' {
            done_name = true
            break
          }
          match self.check_comp_limit(in_pos, out_pos - dst_off) {
            Some(s) => return s
            None => ()
          }
        }
        match self.check_comp_limit(in_pos, out_pos - dst_off) {
          Some(s) => return s
          None => ()
        }
        if !done_name {
          return {
            consumed: in_pos,
            produced: out_pos - dst_off,
            status: NeedMoreInput,
          }
        }
        self.advance_after_name()
      }
      HeaderComment => {
        let mut done_comment = false
        while in_pos < src_len {
          let b = src[in_pos]
          in_pos = in_pos + 1
          self.stream_offset = self.stream_offset + 1L
          self.member_compressed_bytes = self.member_compressed_bytes + 1L
          if (self.flg & 0x02) != 0 {
            self.header_crc.update_byte(b)
          }
          if b == b'\x00' {
            done_comment = true
            break
          }
          match self.check_comp_limit(in_pos, out_pos - dst_off) {
            Some(s) => return s
            None => ()
          }
        }
        match self.check_comp_limit(in_pos, out_pos - dst_off) {
          Some(s) => return s
          None => ()
        }
        if !done_comment {
          return {
            consumed: in_pos,
            produced: out_pos - dst_off,
            status: NeedMoreInput,
          }
        }
        self.advance_after_comment()
      }
      HeaderCrc16 => {
        while self.hcrc_got < 2 {
          if in_pos >= src_len {
            match self.check_comp_limit(in_pos, out_pos - dst_off) {
              Some(s) => return s
              None => ()
            }
            return {
              consumed: in_pos,
              produced: out_pos - dst_off,
              status: NeedMoreInput,
            }
          }
          let b = src[in_pos]
          in_pos = in_pos + 1
          self.stream_offset = self.stream_offset + 1L
          self.member_compressed_bytes = self.member_compressed_bytes + 1L
          self.hcrc_buf[self.hcrc_got] = b
          self.hcrc_got = self.hcrc_got + 1
        }
        let expected_hcrc = self.hcrc_buf[0].to_int() |
          (self.hcrc_buf[1].to_int() << 8)
        let actual_hcrc = (self.header_crc.finalize() & 0xffffU).reinterpret_as_int()
        if expected_hcrc != actual_hcrc {
          return self.fail(
            ChecksumMismatch("gzip header FHCRC16 mismatch"),
            in_pos,
            out_pos - dst_off,
          )
        }
        match self.check_comp_limit(in_pos, out_pos - dst_off) {
          Some(s) => return s
          None => ()
        }
        self.start_deflate()
      }
      Deflate => {
        match self.check_comp_limit(in_pos, out_pos - dst_off) {
          Some(s) => return s
          None => ()
        }
        let mut step_end = src_len
        if self.max_compressed_bytes >= 0L {
          let rem = self.max_compressed_bytes - self.member_compressed_bytes
          let allowed = rem + 1L
          let avail = (src_len - in_pos).to_int64()
          if allowed < avail {
            step_end = in_pos + allowed.to_int()
          }
        }
        let res = self.inflate.step(
          src[in_pos:step_end],
          dst,
          out_pos,
          dst_end - out_pos,
        )
        in_pos = in_pos + res.consumed
        self.stream_offset = self.stream_offset + res.consumed.to_int64()
        self.member_compressed_bytes = self.member_compressed_bytes +
          res.consumed.to_int64()
        if res.produced > 0 {
          self.crc.update_fixed_array(dst, out_pos, res.produced)
          out_pos = out_pos + res.produced
          self.member_out_bytes = self.member_out_bytes +
            res.produced.to_int64()
        }
        match self.check_comp_limit(in_pos, out_pos - dst_off) {
          Some(s) => return s
          None => ()
        }
        match res.status {
          Failed(e) => return self.fail(e, in_pos, out_pos - dst_off)
          NeedMoreInput =>
            return {
              consumed: in_pos,
              produced: out_pos - dst_off,
              status: NeedMoreInput,
            }
          OutputFull =>
            return {
              consumed: in_pos,
              produced: out_pos - dst_off,
              status: OutputFull,
            }
          StreamEnd => {
            match
              self.check_comp_limit_with_trailer(
                in_pos,
                out_pos - dst_off,
                self.inflate.trailing_bytes_count(),
              ) {
              Some(s) => return s
              None => ()
            }
            self.trailer_got = 0
            self.phase = Trailer
          }
        }
      }
      Trailer => {
        while self.trailer_got < 8 {
          match self.inflate.take_trailing_byte() {
            Some(b) => {
              // Already accounted in stream_offset / member_compressed_bytes from prior chunk
              self.trailer_buf[self.trailer_got] = b
              self.trailer_got = self.trailer_got + 1
            }
            None => {
              if in_pos >= src_len {
                match self.check_comp_limit(in_pos, out_pos - dst_off) {
                  Some(s) => return s
                  None => ()
                }
                return {
                  consumed: in_pos,
                  produced: out_pos - dst_off,
                  status: NeedMoreInput,
                }
              }
              let b = src[in_pos]
              in_pos = in_pos + 1
              self.stream_offset = self.stream_offset + 1L
              self.member_compressed_bytes = self.member_compressed_bytes + 1L
              self.trailer_buf[self.trailer_got] = b
              self.trailer_got = self.trailer_got + 1
              match self.check_comp_limit(in_pos, out_pos - dst_off) {
                Some(s) => return s
                None => ()
              }
            }
          }
        }
        match self.check_comp_limit(in_pos, out_pos - dst_off) {
          Some(s) => return s
          None => ()
        }
        let expected_crc = read_u32_le_fixed(self.trailer_buf, 0)
        let expected_isize = read_u32_le_fixed(self.trailer_buf, 4)
        let actual_crc = self.crc.finalize()
        if actual_crc != expected_crc {
          return self.fail(
            ChecksumMismatch(
              "gzip member CRC-32 mismatch at offset \{self.member_start_offset.to_string()}",
            ),
            in_pos,
            out_pos - dst_off,
          )
        }
        let actual_isize = (self.member_out_bytes & 0xffffffffL)
          .to_int()
          .reinterpret_as_uint()
        if actual_isize != expected_isize {
          return self.fail(
            SizeMismatch(
              "gzip member ISIZE mismatch at offset \{self.member_start_offset.to_string()}",
            ),
            in_pos,
            out_pos - dst_off,
          )
        }
        let member_offset = self.member_start_offset
        let member_len = self.member_compressed_bytes
        self.phase = Idle
        self.member_start_offset = self.stream_offset
        self.member_compressed_bytes = 0L
        self.member_out_bytes = 0L
        return {
          consumed: in_pos,
          produced: out_pos - dst_off,
          status: MemberEnd(member_offset, member_len, actual_crc),
        }
      }
    }
  }
  { consumed: in_pos, produced: out_pos - dst_off, status: NeedMoreInput, }
}
