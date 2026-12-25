///|
let dl : ReaderLimits = ReaderLimits::default()

///|
#derive(Eq, Debug)
pub(all) enum CodecError {
  HeaderError(@header.HeaderError)
  UnexpectedEof(String)
  InvalidTrailingSeparator(String)
  InvalidContentLength(String)
  LimitExceeded(String)
  GzipError(@gzip.GzipError)
}

///|
#derive(Eq, Debug)
pub(all) struct ReaderLimits {
  max_header_bytes : Int32
  max_payload_bytes : Int32
}

///|
pub fn ReaderLimits::default() -> ReaderLimits {
  { max_header_bytes: 65536, max_payload_bytes: 67108864, }
}

///|
#derive(Eq, Debug)
pub(all) struct WarcRecord {
  header : @header.WarcHeader
  payload : Bytes
  offset : Int64
  record_length : Int64
  logical_offset : Int64
  logical_length : Int64
}

///|
priv enum ReaderState {
  SeekHeader
  ReadPayload(@header.WarcHeader, Int32, Int64, Int64)
  ReadTrailingCrlf(@header.WarcHeader, Bytes, Int64, Int64)
}

///|
let rec_at : (@header.WarcHeader, Bytes, Int64, Int64, Int64, Int64) -> WarcRecord = (
  header,
  payload,
  offset,
  record_length,
  logical_offset,
  logical_length,
) => { header, payload, offset, record_length, logical_offset, logical_length, }

///|
let header_limit_err : (Int32) -> CodecError = n => {
  LimitExceeded("WARC header exceeds max_header_bytes (\{n})")
}

///|
let sep_err : (Int64) -> CodecError = o => {
  InvalidTrailingSeparator(
    "expected \\r\\n\\r\\n after WARC payload at offset \{o}",
  )
}

///|
let offset_overflow_err : () -> CodecError = () => {
  InvalidContentLength("WARC stream byte offset exceeds Int64 range")
}

///|
let unconsumed_err : (Int32) -> CodecError = n => {
  UnexpectedEof(
    "unconsumed or incomplete WARC record remaining at EOF (\{n} bytes)",
  )
}

///|
priv struct ByteBuf {
  mut data : FixedArray[Byte]
  mut len : Int32
  mut cursor : Int32
  mut scan : Int32
}

///|
let bavail : (ByteBuf) -> Int32 = b => b.len - b.cursor

///|
fn ByteBuf::feed(self : Self, chunk : BytesView, msg : String) -> CodecError? {
  let n = chunk.length()
  if self.cursor == self.len {
    self.len = 0
    self.cursor = 0
    self.scan = 0
  } else if n > self.data.length() - self.len && self.cursor > 0 {
    let rem = bavail(self)
    FixedArray::unsafe_blit(self.data, 0, self.data, self.cursor, rem)
    let s = if self.scan > self.cursor { self.scan - self.cursor } else { 0 }
    self.scan = s
    self.len = rem
    self.cursor = 0
  }
  if n > 2147483647 - self.len {
    return Some(LimitExceeded(msg))
  }
  let needed = self.len + n
  if needed > self.data.length() {
    let len = self.data.length()
    let doubled = if len > 1073741823 { 2147483647 } else { len * 2 }
    let next = FixedArray::make_and_blit(
      self.data,
      allocate_len=doubled.max(256).max(needed),
      init=b'\x00',
      len=self.len,
    )
    self.data = next
  }
  self.data.blit_from_bytesview(self.len, chunk)
  self.len = needed
  None
}

///|
struct WarcReader {
  buf : ByteBuf
  mut total_consumed : Int64
  limits : ReaderLimits
  mut state : ReaderState
  mut sticky_err : CodecError?
}

///|
pub fn WarcReader::new(limits~ : ReaderLimits = dl) -> Self {
  {
    buf: { data: FixedArray::make(0, b'\x00'), len: 0, cursor: 0, scan: 0, },
    total_consumed: 0L,
    limits,
    state: SeekHeader,
    sticky_err: None,
  }
}

///|
pub fn WarcReader::bytes_consumed(self : WarcReader) -> Int64 {
  self.total_consumed
}

///|
pub fn WarcReader::set_bytes_consumed(self : WarcReader, o : Int64) -> Unit {
  self.total_consumed = if o >= 0L { o } else { self.total_consumed }
}

///|
pub fn WarcReader::reset(self : WarcReader, base_offset~ : Int64 = 0L) -> Unit {
  if self.buf.data.length() > 1048576 {
    self.buf.data = FixedArray::make(4096, b'\x00')
  }
  self.buf.len = 0
  self.buf.cursor = 0
  self.buf.scan = 0
  self.total_consumed = if base_offset >= 0L { base_offset } else { 0L }
  self.state = SeekHeader
  self.sticky_err = None
}

///|
pub fn WarcReader::feed(self : WarcReader, chunk : BytesView) -> Unit {
  if self.sticky_err is None {
    if self.buf.feed(chunk, "WarcReader internal buffer exceeds 2 GiB capacity")
      is Some(e) {
      self.sticky_err = Some(e)
    }
  }
}

///|
#trust_unsafe
fn WarcReader::find_crlfcrlf(self : WarcReader) -> Int32? {
  let limit = self.buf.len - 3
  let max_h = self.limits.max_header_bytes
  let mut i = self.buf.scan.max(self.buf.cursor)
  while i < limit && (max_h < 0 || i - self.buf.cursor <= max_h) {
    if self.buf.data.unsafe_reinterpret_as_bytes()[i:i + 4] == b"\r\n\r\n"[:] {
      return Some(i)
    }
    i = i + 1
  }
  self.buf.scan = if i < limit { i } else { limit.max(self.buf.cursor) }
  None
}

///|
fn[T] WarcReader::latch(self : Self, e : CodecError) -> Result[T, CodecError] {
  self.sticky_err = Some(e)
  Err(e)
}

///|
#trust_unsafe
fn WarcReader::header_limit_hit(self : WarcReader) -> Bool {
  let rem = bavail(self.buf)
  let end = self.buf.len
  let d = self.buf.data.unsafe_reinterpret_as_bytes()
  let mut trailing = 0
  for (pat, n) in [(b"\r\n\r", 3), (b"\r\n", 2), (b"\r", 1)] {
    if trailing == 0 && rem >= n && d[end - n:end] == pat[:] {
      trailing = n
    }
  }
  self.limits.max_header_bytes >= 0 &&
  rem - trailing > self.limits.max_header_bytes
}

///|
fn WarcReader::parse_header_at(
  self : WarcReader,
  end_idx : Int32,
) -> Result[(@header.WarcHeader, Int64, Int64), CodecError] {
  let hdr = match
    @header.WarcHeader::parse(
      Bytes::from_array(
        self.buf.data.exact_view(start=self.buf.cursor, end=end_idx),
      ),
    ) {
    Ok(h) => h
    Err(e) => return self.latch(HeaderError(e))
  }
  let content_len_i64 = match hdr.parse_content_length() {
    Ok(n) => n
    Err(e) => return self.latch(HeaderError(e))
  }
  if self.limits.max_payload_bytes >= 0 &&
    content_len_i64 > self.limits.max_payload_bytes.to_int64() {
    return self.latch(
      LimitExceeded(
        "WARC Content-Length \{content_len_i64} exceeds max_payload_bytes (\{self.limits.max_payload_bytes})",
      ),
    )
  }
  if content_len_i64 > 2147483647L {
    let msg = "WARC payload exceeds single-record buffer capacity (2 GiB)"
    return self.latch(LimitExceeded(msg))
  }
  Ok((hdr, content_len_i64, (end_idx - self.buf.cursor + 4).to_int64()))
}

///|
#trust_unsafe
pub fn WarcReader::next_record(self : Self) -> Result[WarcRecord?, CodecError] {
  if self.sticky_err is Some(e) {
    return Err(e)
  }
  while true {
    match self.state {
      SeekHeader =>
        match self.find_crlfcrlf() {
          None => {
            if self.header_limit_hit() {
              return self.latch(header_limit_err(self.limits.max_header_bytes))
            }
            return Ok(None)
          }
          Some(end_idx) => {
            let (hdr, content_len_i64, hdr_len) = match
              self.parse_header_at(end_idx) {
              Ok(v) => v
              Err(e) => return Err(e)
            }
            let next_consumed = self.total_consumed + hdr_len
            if next_consumed < self.total_consumed {
              return self.latch(offset_overflow_err())
            }
            self.buf.cursor = end_idx + 4
            self.buf.scan = self.buf.cursor
            let n = content_len_i64.to_int()
            self.state = ReadPayload(hdr, n, self.total_consumed, hdr_len)
            self.total_consumed = next_consumed
          }
        }
      ReadPayload(hdr, content_len, rec_offset, hdr_len) => {
        if bavail(self.buf) < content_len {
          return Ok(None)
        }
        let total_rec_len = hdr_len + content_len.to_int64() + 4L
        let next_consumed = self.total_consumed + content_len.to_int64()
        if next_consumed < self.total_consumed {
          return self.latch(offset_overflow_err())
        }
        let c = self.buf.cursor
        let payload = Bytes::from_array(
          self.buf.data.exact_view(start=c, end=c + content_len),
        )
        self.buf.cursor = c + content_len
        self.total_consumed = next_consumed
        self.state = ReadTrailingCrlf(hdr, payload, rec_offset, total_rec_len)
      }
      ReadTrailingCrlf(hdr, payload, rec_offset, total_rec_len) => {
        if bavail(self.buf) < 4 {
          return Ok(None)
        }
        let c = self.buf.cursor
        if !(self.buf.data.unsafe_reinterpret_as_bytes()[c:c + 4] ==
          b"\r\n\r\n"[:]) {
          return self.latch(sep_err(self.total_consumed))
        }
        let next_consumed = self.total_consumed + 4L
        if next_consumed < self.total_consumed {
          return self.latch(offset_overflow_err())
        }
        self.buf.cursor = c + 4
        self.buf.scan = self.buf.cursor
        self.total_consumed = next_consumed
        self.state = SeekHeader
        return Ok(
          Some(
            rec_at(
              hdr, payload, rec_offset, total_rec_len, rec_offset, total_rec_len,
            ),
          ),
        )
      }
    }
  }
  Ok(None)
}

///|
#trust_unsafe
fn WarcReader::finish_sep(self : Self, at : Int32) -> Result[Unit, CodecError] {
  if at + 4 > self.buf.len {
    let msg = "missing trailing \\r\\n\\r\\n record separator at EOF"
    return Err(UnexpectedEof(msg))
  }
  if !(self.buf.data.unsafe_reinterpret_as_bytes()[at:at + 4] == b"\r\n\r\n"[:]) {
    return self.latch(sep_err(self.total_consumed))
  }
  Err(unconsumed_err(bavail(self.buf)))
}

///|
pub fn WarcReader::finish(self : WarcReader) -> Result[Unit, CodecError] {
  if self.sticky_err is Some(e) {
    return Err(e)
  }
  match self.state {
    SeekHeader =>
      if bavail(self.buf) == 0 {
        Ok(())
      } else if self.find_crlfcrlf() is Some(end_idx) {
        match self.parse_header_at(end_idx) {
          Err(e) => Err(e)
          Ok(_) => Err(unconsumed_err(bavail(self.buf)))
        }
      } else if self.header_limit_hit() {
        return self.latch(header_limit_err(self.limits.max_header_bytes))
      } else {
        let msg = "trailing \{bavail(self.buf)} bytes of incomplete WARC header at EOF"
        Err(UnexpectedEof(msg))
      }
    ReadPayload(_, expected, _, _) => {
      if bavail(self.buf) < expected {
        let msg = "truncated WARC payload at EOF: expected \{expected} bytes, got \{bavail(self.buf)}"
        return Err(UnexpectedEof(msg))
      }
      self.finish_sep(self.buf.cursor + expected)
    }
    ReadTrailingCrlf(_, _, _, _) => self.finish_sep(self.buf.cursor)
  }
}

///|
pub fn scan_all(
  raw : BytesView,
  limits~ : ReaderLimits = dl,
  on_record : (WarcRecord) -> Unit,
) -> Result[Int64, CodecError] {
  let reader = WarcReader::new(limits~)
  reader.feed(raw)
  let mut count = 0L
  while reader.next_record() is Ok(Some(rec)) {
    on_record(rec)
    count = count + 1L
  }
  if reader.sticky_err is Some(e) {
    return Err(e)
  }
  reader.finish().map(fn(_) { count })
}

///|
pub fn parse_all(
  raw : BytesView,
  limits~ : ReaderLimits = dl,
) -> Result[Array[WarcRecord], CodecError] {
  let out : Array[WarcRecord] = []
  scan_all(raw, limits~, fn(rec) { out.push(rec) }).map(fn(_) { out })
}

///|
fn member_limits(limits : ReaderLimits) -> (Int64, Int64) {
  if limits.max_header_bytes >= 0 && limits.max_payload_bytes >= 0 {
    let h = limits.max_header_bytes.to_int64()
    let out = h + limits.max_payload_bytes.to_int64() + 1024L
    (out, out + out / 1024L + h.max(4096L))
  } else {
    (-1L, -1L)
  }
}

///|
pub fn scan_all_gz(
  raw : BytesView,
  limits~ : ReaderLimits = dl,
  on_record : (WarcRecord) -> Unit,
) -> Result[Int64, CodecError] {
  let (max_out, max_comp) = member_limits(limits)
  let max_member_out = max_out.min(2147483647L).to_int()
  let mut count = 0L
  let mut logical_base = 0L
  let mut err_opt : CodecError? = None
  let gz_res = @gzip.scan_members_while(
    raw,
    max_member_output_bytes=max_member_out,
    max_compressed_bytes=max_comp,
    fn(m) {
      let (off, len) = (m.compressed_offset, m.compressed_length)
      match parse_all(m.uncompressed, limits~) {
        Ok(recs) => {
          recs.each(rec => {
            on_record(
              rec_at(
                rec.header,
                rec.payload,
                off,
                len,
                logical_base + rec.offset,
                rec.record_length,
              ),
            )
          })
          logical_base = logical_base + m.uncompressed.length().to_int64()
          count = count + recs.length().to_int64()
          true
        }
        Err(e) => {
          err_opt = Some(e)
          false
        }
      }
    },
  )
  if err_opt is Some(e) {
    return Err(e)
  }
  match gz_res {
    Ok(_) => Ok(count)
    Err(@gzip.LimitExceeded(msg)) => Err(LimitExceeded(msg))
    Err(@gzip.UnexpectedEof(msg)) => Err(GzipError(@gzip.UnexpectedEof(msg)))
    Err(e) => Err(GzipError(e))
  }
}

///|
pub fn parse_all_gz(
  raw : BytesView,
  limits~ : ReaderLimits = dl,
) -> Result[Array[WarcRecord], CodecError] {
  let out : Array[WarcRecord] = []
  scan_all_gz(raw, limits~, fn(rec) { out.push(rec) }).map(fn(_) { out })
}

///|
struct WarcGzReader {
  gz : @gzip.GzipMemberStream
  in_buf : ByteBuf
  scratch_out : FixedArray[Byte]
  member_reader : WarcReader
  member_staging : Array[WarcRecord]
  mut ready : Array[WarcRecord]
  mut ready_idx : Int32
  mut compressed_consumed : Int64
  mut logical_base : Int64
  mut member_out_bytes : Int64
  mut gz_output_full : Bool
  mut sticky_err : CodecError?
}

///|
pub fn WarcGzReader::new(limits~ : ReaderLimits = dl) -> Self {
  let (max_out, max_comp) = member_limits(limits)
  {
    gz: @gzip.GzipMemberStream::new(
      max_member_output_bytes=max_out,
      max_compressed_bytes=max_comp,
    ),
    in_buf: { data: FixedArray::make(0, b'\x00'), len: 0, cursor: 0, scan: 0, },
    scratch_out: FixedArray::make(32768, b'\x00'),
    member_reader: WarcReader::new(limits~),
    member_staging: [],
    ready: [],
    ready_idx: 0,
    compressed_consumed: 0L,
    logical_base: 0L,
    member_out_bytes: 0L,
    gz_output_full: false,
    sticky_err: None,
  }
}

///|
pub fn WarcGzReader::bytes_consumed(self : WarcGzReader) -> Int64 {
  self.compressed_consumed
}

///|
pub fn WarcGzReader::feed(self : WarcGzReader, chunk : BytesView) -> Unit {
  if self.sticky_err is None {
    let msg = "WarcGzReader internal input buffer exceeds 2 GiB capacity"
    if self.in_buf.feed(chunk, msg) is Some(e) {
      self.sticky_err = Some(e)
    }
  }
}

///|
#trust_unsafe
pub fn WarcGzReader::next_record(
  self : Self,
) -> Result[WarcRecord?, CodecError] {
  while true {
    if self.ready_idx < self.ready.length() {
      self.ready_idx = self.ready_idx + 1
      return Ok(Some(self.ready[self.ready_idx - 1]))
    }
    if self.sticky_err is Some(e) {
      return Err(e)
    }
    if bavail(self.in_buf) == 0 && !self.gz_output_full {
      return Ok(None)
    }
    let view = self.in_buf.data.unsafe_reinterpret_as_bytes()[self.in_buf.cursor:self.in_buf.len]
    let step = self.gz.step(view, self.scratch_out, 0, 32768)
    self.in_buf.cursor = self.in_buf.cursor + step.consumed
    if self.in_buf.cursor >= self.in_buf.len {
      self.in_buf.len = 0
      self.in_buf.cursor = 0
      self.in_buf.scan = 0
      if self.in_buf.data.length() > 65536 {
        self.in_buf.data = FixedArray::make(0, b'\x00')
      }
    }
    if step.status is Failed(e) {
      let err = match e {
        @gzip.LimitExceeded(msg) => LimitExceeded(msg)
        _ => GzipError(e)
      }
      self.sticky_err = Some(err)
      return Err(err)
    }
    if step.produced > 0 {
      self.member_out_bytes = self.member_out_bytes + step.produced.to_int64()
      if self.member_reader.sticky_err is None {
        let plain_chunk = self.scratch_out.unsafe_reinterpret_as_bytes()[0:step.produced]
        self.member_reader.feed(plain_chunk)
        while self.member_reader.next_record() is Ok(Some(rec)) {
          self.member_staging.push(rec)
        }
      }
    }
    match step.status {
      OutputFull => self.gz_output_full = true
      NeedMoreInput => {
        self.gz_output_full = false
        return Ok(None)
      }
      MemberEnd(o, l, _crc) => {
        self.gz_output_full = false
        if self.member_reader.sticky_err is Some(e) {
          self.sticky_err = Some(e)
          return Err(e)
        }
        if self.member_reader.finish() is Err(e) {
          self.sticky_err = Some(e)
          return Err(e)
        }
        self.compressed_consumed = self.compressed_consumed + l
        let base = self.logical_base
        let f = fn(r : WarcRecord) {
          rec_at(r.header, r.payload, o, l, base + r.offset, r.record_length)
        }
        self.ready = self.member_staging.map(f)
        self.member_staging.clear()
        self.member_reader.reset()
        self.logical_base = self.logical_base + self.member_out_bytes
        self.member_out_bytes = 0L
        self.ready_idx = 0
      }
      _ => ()
    }
  }
  Ok(None)
}

///|
let unconsumed_gz_err : () -> CodecError = () => {
  UnexpectedEof("unconsumed buffered records remaining at end of .warc.gz")
}

///|
pub fn WarcGzReader::finish(self : WarcGzReader) -> Result[Unit, CodecError] {
  if self.ready_idx < self.ready.length() {
    return Err(unconsumed_gz_err())
  } else if self.sticky_err is Some(e) {
    return Err(e)
  }
  match self.next_record() {
    Ok(Some(_)) => return Err(unconsumed_gz_err())
    Err(e) => return Err(e)
    Ok(None) => ()
  }
  if !self.gz.is_idle() {
    let msg = "truncated trailing RFC 1952 Gzip member (\{self.gz.current_member_bytes()} bytes) at offset \{self.compressed_consumed}"
    return Err(GzipError(@gzip.UnexpectedEof(msg)))
  }
  Ok(())
}
