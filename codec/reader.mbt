///|
/// Errors returned by the Sans-IO streaming WARC reader.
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
/// Resource bounds enforced by `WarcReader` to guard against untrusted oversized frames.
#derive(Eq, Debug)
pub(all) struct ReaderLimits {
  max_header_bytes : Int32
  max_payload_bytes : Int32
}

///|
/// Default reader limits (`64 KiB` max header block, `64 MiB` max payload).
pub fn ReaderLimits::default() -> ReaderLimits {
  { max_header_bytes: 65536, max_payload_bytes: 67108864, }
}

///|
/// Decoded ISO 28500 WARC record with exact byte offset and total encoded length.
#derive(Eq, Debug)
pub(all) struct WarcRecord {
  header : @header.WarcHeader
  payload : Bytes
  offset : Int64
  record_length : Int64
}

///|
priv enum ReaderState {
  SeekHeader
  ReadPayload(@header.WarcHeader, Int32, Int64, Int64)
  ReadTrailingCrlf(@header.WarcHeader, Bytes, Int64, Int64)
}

///|
fn checked_add_i64(a : Int64, b : Int64) -> Int64? {
  if b < 0L || a < 0L || a > 9223372036854775807L - b {
    None
  } else {
    Some(a + b)
  }
}

///|
/// Sans-IO incremental streaming parser for ISO 28500 WARC 1.0/1.1 archives.
struct WarcReader {
  mut buf : FixedArray[Byte]
  mut buf_len : Int32
  mut cursor : Int32
  mut header_scan_pos : Int32
  mut total_consumed : Int64
  limits : ReaderLimits
  mut state : ReaderState
  mut sticky_err : CodecError?
}

///|
/// Creates a fresh streaming `WarcReader`.
pub fn WarcReader::new(
  limits~ : ReaderLimits = ReaderLimits::default(),
) -> WarcReader {
  {
    buf: FixedArray::make(0, b'\x00'),
    buf_len: 0,
    cursor: 0,
    header_scan_pos: 0,
    total_consumed: 0L,
    limits,
    state: SeekHeader,
    sticky_err: None,
  }
}

///|
/// Returns the cumulative number of uncompressed WARC stream bytes consumed so far.
pub fn WarcReader::bytes_consumed(self : WarcReader) -> Int64 {
  self.total_consumed
}

///|
/// Sets the starting stream byte offset before parsing resumes (for windowed/multi-part streams).
pub fn WarcReader::set_bytes_consumed(
  self : WarcReader,
  offset : Int64,
) -> Unit {
  if offset >= 0L {
    self.total_consumed = offset
  }
}

///|
/// Resets parser state and stream offset for zero-reallocation reuse across streams or `.warc.gz` members.
/// Retains the internal buffer unless it exceeds 1 MiB, in which case it shrinks back to 4 KiB.
pub fn WarcReader::reset(self : WarcReader, base_offset~ : Int64 = 0L) -> Unit {
  if self.buf.length() > 1048576 {
    self.buf = FixedArray::make(4096, b'\x00')
  }
  self.buf_len = 0
  self.cursor = 0
  self.header_scan_pos = 0
  self.total_consumed = if base_offset >= 0L { base_offset } else { 0L }
  self.state = SeekHeader
  self.sticky_err = None
}

///|
/// Appends raw archive bytes into the streaming reader buffer.
pub fn WarcReader::feed(self : WarcReader, chunk : BytesView) -> Unit {
  if self.sticky_err is Some(_) {
    return
  }
  let n = chunk.length()
  if n == 0 {
    return
  }
  if self.cursor == self.buf_len {
    self.buf_len = 0
    self.cursor = 0
    self.header_scan_pos = 0
  } else if n > self.buf.length() - self.buf_len && self.cursor > 0 {
    let rem = self.available()
    for i in 0..<rem {
      self.buf[i] = self.buf[self.cursor + i]
    }
    self.header_scan_pos = if self.header_scan_pos > self.cursor {
      self.header_scan_pos - self.cursor
    } else {
      0
    }
    self.buf_len = rem
    self.cursor = 0
  }
  if n > 2147483647 - self.buf_len {
    self.sticky_err = Some(
      LimitExceeded("WarcReader internal buffer exceeds 2 GiB capacity"),
    )
    return
  }
  let needed = self.buf_len + n
  if needed > self.buf.length() {
    let doubled = if self.buf.length() > 1073741823 {
      2147483647
    } else {
      self.buf.length() * 2
    }
    let cap0 = if doubled < 256 { 256 } else { doubled }
    let new_cap = if cap0 < needed { needed } else { cap0 }
    let next = FixedArray::make(new_cap, b'\x00')
    for i in 0..<self.buf_len {
      next[i] = self.buf[i]
    }
    self.buf = next
  }
  let base = self.buf_len
  for i in 0..<n {
    self.buf[base + i] = chunk[i]
  }
  self.buf_len = needed
}

///|
fn WarcReader::available(self : WarcReader) -> Int32 {
  self.buf_len - self.cursor
}

///|
fn WarcReader::compact_if_needed(self : WarcReader) -> Unit {
  if self.cursor == 0 {
    return
  }
  if self.cursor == self.buf_len {
    self.buf_len = 0
    self.cursor = 0
    self.header_scan_pos = 0
    return
  }
  let rem = self.available()
  if self.cursor >= 4096 && self.cursor >= rem {
    for i in 0..<rem {
      self.buf[i] = self.buf[self.cursor + i]
    }
    self.header_scan_pos = if self.header_scan_pos > self.cursor {
      self.header_scan_pos - self.cursor
    } else {
      0
    }
    self.buf_len = rem
    self.cursor = 0
  }
}

///|
fn WarcReader::slice_bytes(
  self : WarcReader,
  start : Int32,
  end : Int32,
) -> Bytes {
  let len = end - start
  Bytes::makei(len, i => self.buf[start + i])
}

///|
fn trailing_crlfcrlf_prefix_fixed(
  buf : FixedArray[Byte],
  start : Int32,
  end : Int32,
) -> Int32 {
  let rem = end - start
  if rem >= 3 &&
    buf[end - 3] == b'\r' &&
    buf[end - 2] == b'\n' &&
    buf[end - 1] == b'\r' {
    3
  } else if rem >= 2 && buf[end - 2] == b'\r' && buf[end - 1] == b'\n' {
    2
  } else if rem >= 1 && buf[end - 1] == b'\r' {
    1
  } else {
    0
  }
}

///|
fn trailing_crlfcrlf_prefix_view(
  raw : BytesView,
  start : Int32,
  end : Int32,
) -> Int32 {
  let rem = end - start
  if rem >= 3 &&
    raw[end - 3] == b'\r' &&
    raw[end - 2] == b'\n' &&
    raw[end - 1] == b'\r' {
    3
  } else if rem >= 2 && raw[end - 2] == b'\r' && raw[end - 1] == b'\n' {
    2
  } else if rem >= 1 && raw[end - 1] == b'\r' {
    1
  } else {
    0
  }
}

///|
fn WarcReader::find_crlfcrlf(self : WarcReader) -> Int32? {
  let limit = self.buf_len - 3
  let mut i = if self.header_scan_pos > self.cursor {
    self.header_scan_pos
  } else {
    self.cursor
  }
  while i < limit {
    if self.limits.max_header_bytes >= 0 &&
      i - self.cursor > self.limits.max_header_bytes {
      self.header_scan_pos = i
      return None
    }
    if self.buf[i] == b'\r' &&
      self.buf[i + 1] == b'\n' &&
      self.buf[i + 2] == b'\r' &&
      self.buf[i + 3] == b'\n' {
      return Some(i)
    }
    i = i + 1
  }
  self.header_scan_pos = if limit > self.cursor { limit } else { self.cursor }
  None
}

///|
fn WarcReader::latch_error(
  self : WarcReader,
  err : CodecError,
) -> Result[WarcRecord?, CodecError] {
  self.sticky_err = Some(err)
  Err(err)
}

///|
/// Advances the streaming parser and yields the next complete `WarcRecord`, if available.
pub fn WarcReader::next_record(
  self : WarcReader,
) -> Result[WarcRecord?, CodecError] {
  match self.sticky_err {
    Some(e) => return Err(e)
    None => ()
  }
  while true {
    match self.state {
      SeekHeader => {
        if self.available() == 0 {
          return Ok(None)
        }
        match self.find_crlfcrlf() {
          None => {
            let committed_hdr_len = self.available() -
              trailing_crlfcrlf_prefix_fixed(
                self.buf,
                self.cursor,
                self.buf_len,
              )
            if self.limits.max_header_bytes >= 0 &&
              committed_hdr_len > self.limits.max_header_bytes {
              return self.latch_error(
                LimitExceeded(
                  "WARC header exceeds max_header_bytes (\{self.limits.max_header_bytes.to_string()})",
                ),
              )
            }
            return Ok(None)
          }
          Some(end_idx) => {
            let hdr_body_len = end_idx - self.cursor
            if self.limits.max_header_bytes >= 0 &&
              hdr_body_len > self.limits.max_header_bytes {
              return self.latch_error(
                LimitExceeded(
                  "WARC header exceeds max_header_bytes (\{self.limits.max_header_bytes.to_string()})",
                ),
              )
            }
            let hdr_bytes = self.slice_bytes(self.cursor, end_idx)
            let hdr_len = (hdr_body_len + 4).to_int64()
            let rec_offset = self.total_consumed
            let hdr = match @header.WarcHeader::parse(hdr_bytes) {
              Ok(h) => h
              Err(e) => return self.latch_error(HeaderError(e))
            }
            let content_len_i64 = match hdr.parse_content_length() {
              Ok(n) => n
              Err(e) => return self.latch_error(HeaderError(e))
            }
            if self.limits.max_payload_bytes >= 0 &&
              content_len_i64 > self.limits.max_payload_bytes.to_int64() {
              return self.latch_error(
                LimitExceeded(
                  "WARC Content-Length \{content_len_i64.to_string()} exceeds max_payload_bytes (\{self.limits.max_payload_bytes.to_string()})",
                ),
              )
            }
            if content_len_i64 > 2147483647L {
              return self.latch_error(
                LimitExceeded(
                  "WARC payload exceeds single-record buffer capacity (2 GiB)",
                ),
              )
            }
            let content_len = content_len_i64.to_int()
            let next_consumed = match
              checked_add_i64(self.total_consumed, hdr_len) {
              Some(v) => v
              None =>
                return self.latch_error(
                  InvalidContentLength(
                    "WARC stream byte offset exceeds Int64 range",
                  ),
                )
            }
            self.cursor = end_idx + 4
            self.header_scan_pos = self.cursor
            self.total_consumed = next_consumed
            self.state = ReadPayload(hdr, content_len, rec_offset, hdr_len)
          }
        }
      }
      ReadPayload(hdr, content_len, rec_offset, hdr_len) => {
        if self.available() < content_len {
          return Ok(None)
        }
        let content_len_i64 = content_len.to_int64()
        let body_plus_hdr = match checked_add_i64(hdr_len, content_len_i64) {
          Some(v) => v
          None =>
            return self.latch_error(
              InvalidContentLength("WARC record length exceeds Int64 range"),
            )
        }
        let next_consumed = match
          checked_add_i64(self.total_consumed, content_len_i64) {
          Some(v) => v
          None =>
            return self.latch_error(
              InvalidContentLength(
                "WARC stream byte offset exceeds Int64 range",
              ),
            )
        }
        let payload = self.slice_bytes(self.cursor, self.cursor + content_len)
        self.cursor = self.cursor + content_len
        self.total_consumed = next_consumed
        self.state = ReadTrailingCrlf(hdr, payload, rec_offset, body_plus_hdr)
      }
      ReadTrailingCrlf(hdr, payload, rec_offset, body_plus_hdr_len) => {
        if self.available() < 4 {
          return Ok(None)
        }
        let c = self.cursor
        if self.buf[c] != b'\r' ||
          self.buf[c + 1] != b'\n' ||
          self.buf[c + 2] != b'\r' ||
          self.buf[c + 3] != b'\n' {
          return self.latch_error(
            InvalidTrailingSeparator(
              "expected \\r\\n\\r\\n after WARC payload at offset \{self.total_consumed.to_string()}",
            ),
          )
        }
        let total_rec_len = match checked_add_i64(body_plus_hdr_len, 4L) {
          Some(v) => v
          None =>
            return self.latch_error(
              InvalidContentLength("WARC record length exceeds Int64 range"),
            )
        }
        let next_consumed = match checked_add_i64(self.total_consumed, 4L) {
          Some(v) => v
          None =>
            return self.latch_error(
              InvalidContentLength(
                "WARC stream byte offset exceeds Int64 range",
              ),
            )
        }
        self.cursor = c + 4
        self.header_scan_pos = self.cursor
        self.total_consumed = next_consumed
        self.state = SeekHeader
        self.compact_if_needed()
        return Ok(
          Some({
            header: hdr,
            payload,
            offset: rec_offset,
            record_length: total_rec_len,
          }),
        )
      }
    }
  }
  Ok(None)
}

///|
/// Validates that no partial header, payload, or trailing separator remains at EOF.
pub fn WarcReader::finish(self : WarcReader) -> Result[Unit, CodecError] {
  match self.sticky_err {
    Some(e) => return Err(e)
    None => ()
  }
  match self.state {
    SeekHeader =>
      if self.available() == 0 {
        Ok(())
      } else {
        match self.find_crlfcrlf() {
          Some(end_idx) => {
            let hdr_body_len = end_idx - self.cursor
            if self.limits.max_header_bytes >= 0 &&
              hdr_body_len > self.limits.max_header_bytes {
              let err = LimitExceeded(
                "WARC header exceeds max_header_bytes (\{self.limits.max_header_bytes.to_string()})",
              )
              self.sticky_err = Some(err)
              Err(err)
            } else {
              let hdr_bytes = self.slice_bytes(self.cursor, end_idx)
              let hdr = match @header.WarcHeader::parse(hdr_bytes) {
                Ok(h) => h
                Err(e) => {
                  let err = HeaderError(e)
                  self.sticky_err = Some(err)
                  return Err(err)
                }
              }
              let content_len_i64 = match hdr.parse_content_length() {
                Ok(n) => n
                Err(e) => {
                  let err = HeaderError(e)
                  self.sticky_err = Some(err)
                  return Err(err)
                }
              }
              if self.limits.max_payload_bytes >= 0 &&
                content_len_i64 > self.limits.max_payload_bytes.to_int64() {
                let err = LimitExceeded(
                  "WARC Content-Length \{content_len_i64.to_string()} exceeds max_payload_bytes (\{self.limits.max_payload_bytes.to_string()})",
                )
                self.sticky_err = Some(err)
                return Err(err)
              }
              if content_len_i64 > 2147483647L {
                let err = LimitExceeded(
                  "WARC payload exceeds single-record buffer capacity (2 GiB)",
                )
                self.sticky_err = Some(err)
                return Err(err)
              }
              Err(
                UnexpectedEof(
                  "unconsumed or incomplete WARC record remaining at EOF (\{self.available().to_string()} bytes)",
                ),
              )
            }
          }
          None => {
            let committed_hdr_len = self.available() -
              trailing_crlfcrlf_prefix_fixed(
                self.buf,
                self.cursor,
                self.buf_len,
              )
            if self.limits.max_header_bytes >= 0 &&
              committed_hdr_len > self.limits.max_header_bytes {
              let err = LimitExceeded(
                "WARC header exceeds max_header_bytes (\{self.limits.max_header_bytes.to_string()})",
              )
              self.sticky_err = Some(err)
              Err(err)
            } else {
              Err(
                UnexpectedEof(
                  "trailing \{self.available().to_string()} bytes of incomplete WARC header at EOF",
                ),
              )
            }
          }
        }
      }
    ReadPayload(_, expected, _, _) => {
      let avail = self.available()
      if avail < expected {
        return Err(
          UnexpectedEof(
            "truncated WARC payload at EOF: expected \{expected.to_string()} bytes, got \{avail.to_string()}",
          ),
        )
      }
      if avail - expected < 4 {
        return Err(
          UnexpectedEof("missing trailing \\r\\n\\r\\n record separator at EOF"),
        )
      }
      let sep = self.cursor + expected
      if self.buf[sep] != b'\r' ||
        self.buf[sep + 1] != b'\n' ||
        self.buf[sep + 2] != b'\r' ||
        self.buf[sep + 3] != b'\n' {
        let err = InvalidTrailingSeparator(
          "expected \\r\\n\\r\\n after WARC payload at offset \{self.total_consumed.to_string()}",
        )
        self.sticky_err = Some(err)
        return Err(err)
      }
      Err(
        UnexpectedEof(
          "unconsumed or incomplete WARC record remaining at EOF (\{avail.to_string()} bytes)",
        ),
      )
    }
    ReadTrailingCrlf(_, _, _, _) => {
      let avail = self.available()
      if avail < 4 {
        return Err(
          UnexpectedEof("missing trailing \\r\\n\\r\\n record separator at EOF"),
        )
      }
      let c = self.cursor
      if self.buf[c] != b'\r' ||
        self.buf[c + 1] != b'\n' ||
        self.buf[c + 2] != b'\r' ||
        self.buf[c + 3] != b'\n' {
        let err = InvalidTrailingSeparator(
          "expected \\r\\n\\r\\n after WARC payload at offset \{self.total_consumed.to_string()}",
        )
        self.sticky_err = Some(err)
        return Err(err)
      }
      Err(
        UnexpectedEof(
          "unconsumed or incomplete WARC record remaining at EOF (\{avail.to_string()} bytes)",
        ),
      )
    }
  }
}

///|
fn find_crlfcrlf_view(
  raw : BytesView,
  start : Int32,
  total_len : Int32,
  max_header_bytes : Int32,
) -> Result[Int32?, CodecError] {
  let limit = total_len - 3
  let mut i = start
  while i < limit {
    if max_header_bytes >= 0 && i - start > max_header_bytes {
      return Err(
        LimitExceeded(
          "WARC header exceeds max_header_bytes (\{max_header_bytes.to_string()})",
        ),
      )
    }
    if raw[i] == b'\r' &&
      raw[i + 1] == b'\n' &&
      raw[i + 2] == b'\r' &&
      raw[i + 3] == b'\n' {
      return Ok(Some(i))
    }
    i = i + 1
  }
  Ok(None)
}

///|
/// Streams through a complete WARC byte sequence invoking `on_record` per decoded record
/// without allocating a combined `Array[WarcRecord]` or copying the input buffer, returning the count.
pub fn scan_all(
  raw : BytesView,
  limits~ : ReaderLimits = ReaderLimits::default(),
  on_record : (WarcRecord) -> Unit,
) -> Result[Int64, CodecError] {
  let total_len = raw.length()
  let mut pos = 0
  let mut consumed = 0L
  let mut count = 0L
  while pos < total_len {
    let end_idx = match
      find_crlfcrlf_view(raw, pos, total_len, limits.max_header_bytes) {
      Err(e) => return Err(e)
      Ok(Some(idx)) => idx
      Ok(None) => {
        let rem = total_len - pos
        let committed_hdr_len = rem -
          trailing_crlfcrlf_prefix_view(raw, pos, total_len)
        if limits.max_header_bytes >= 0 &&
          committed_hdr_len > limits.max_header_bytes {
          return Err(
            LimitExceeded(
              "WARC header exceeds max_header_bytes (\{limits.max_header_bytes.to_string()})",
            ),
          )
        }
        return Err(
          UnexpectedEof(
            "trailing \{rem.to_string()} bytes of incomplete WARC header at EOF",
          ),
        )
      }
    }
    let hdr_body_len = end_idx - pos
    if limits.max_header_bytes >= 0 && hdr_body_len > limits.max_header_bytes {
      return Err(
        LimitExceeded(
          "WARC header exceeds max_header_bytes (\{limits.max_header_bytes.to_string()})",
        ),
      )
    }
    let hdr_len = (hdr_body_len + 4).to_int64()
    let rec_offset = consumed
    let hdr = match @header.WarcHeader::parse(raw[pos:end_idx]) {
      Ok(h) => h
      Err(e) => return Err(HeaderError(e))
    }
    let content_len_i64 = match hdr.parse_content_length() {
      Ok(n) => n
      Err(e) => return Err(HeaderError(e))
    }
    if limits.max_payload_bytes >= 0 &&
      content_len_i64 > limits.max_payload_bytes.to_int64() {
      return Err(
        LimitExceeded(
          "WARC Content-Length \{content_len_i64.to_string()} exceeds max_payload_bytes (\{limits.max_payload_bytes.to_string()})",
        ),
      )
    }
    if content_len_i64 > 2147483647L {
      return Err(
        LimitExceeded(
          "WARC payload exceeds single-record buffer capacity (2 GiB)",
        ),
      )
    }
    let content_len = content_len_i64.to_int()
    let payload_start = end_idx + 4
    let avail_after_hdr = total_len - payload_start
    if avail_after_hdr < content_len {
      return Err(
        UnexpectedEof(
          "truncated WARC payload at EOF: expected \{content_len.to_string()} bytes, got \{avail_after_hdr.to_string()}",
        ),
      )
    }
    let sep_start = payload_start + content_len
    let avail_after_payload = total_len - sep_start
    if avail_after_payload < 4 {
      return Err(
        UnexpectedEof("missing trailing \\r\\n\\r\\n record separator at EOF"),
      )
    }
    if raw[sep_start] != b'\r' ||
      raw[sep_start + 1] != b'\n' ||
      raw[sep_start + 2] != b'\r' ||
      raw[sep_start + 3] != b'\n' {
      let sep_offset = rec_offset + hdr_len + content_len_i64
      return Err(
        InvalidTrailingSeparator(
          "expected \\r\\n\\r\\n after WARC payload at offset \{sep_offset.to_string()}",
        ),
      )
    }
    let total_rec_len = match checked_add_i64(hdr_len + content_len_i64, 4L) {
      Some(v) => v
      None =>
        return Err(
          InvalidContentLength("WARC record length exceeds Int64 range"),
        )
    }
    let next_consumed = match checked_add_i64(consumed, total_rec_len) {
      Some(v) => v
      None =>
        return Err(
          InvalidContentLength("WARC stream byte offset exceeds Int64 range"),
        )
    }
    let payload = raw[payload_start:sep_start].to_owned()
    on_record({
      header: hdr,
      payload,
      offset: rec_offset,
      record_length: total_rec_len,
    })
    pos = sep_start + 4
    consumed = next_consumed
    count = count + 1L
  }
  Ok(count)
}

///|
/// Parses a complete WARC archive byte sequence into an array of `WarcRecord`s.
pub fn parse_all(
  raw : BytesView,
  limits~ : ReaderLimits = ReaderLimits::default(),
) -> Result[Array[WarcRecord], CodecError] {
  let out : Array[WarcRecord] = []
  match scan_all(raw, limits~, fn(rec) { out.push(rec) }) {
    Ok(_) => Ok(out)
    Err(e) => Err(e)
  }
}

///|
fn max_member_output_i64_for_limits(limits : ReaderLimits) -> Int64 {
  if limits.max_header_bytes >= 0 && limits.max_payload_bytes >= 0 {
    limits.max_header_bytes.to_int64() +
    limits.max_payload_bytes.to_int64() +
    1024L
  } else {
    -1L
  }
}

///|
fn max_member_output_for_limits(limits : ReaderLimits) -> Int32 {
  let cap = max_member_output_i64_for_limits(limits)
  if cap < 0L {
    -1
  } else if cap > 2147483647L {
    2147483647
  } else {
    cap.to_int()
  }
}

///|
fn max_compressed_member_for_limits(limits : ReaderLimits) -> Int64 {
  if limits.max_header_bytes >= 0 && limits.max_payload_bytes >= 0 {
    let max_out = max_member_output_i64_for_limits(limits)
    let hdr_slack = if limits.max_header_bytes > 4096 {
      limits.max_header_bytes.to_int64()
    } else {
      4096L
    }
    max_out + max_out / 1024L + hdr_slack
  } else {
    -1L
  }
}

///|
/// Scans a single- or multi-member RFC 1952 `.warc.gz` byte stream record-by-record without
/// retaining prior decompressed members or all decoded records in RAM, returning record count.
pub fn scan_all_gz(
  raw : BytesView,
  limits~ : ReaderLimits = ReaderLimits::default(),
  on_record : (WarcRecord) -> Unit,
) -> Result[Int64, CodecError] {
  let max_member_out = max_member_output_for_limits(limits)
  let max_comp = max_compressed_member_for_limits(limits)
  let mut count = 0L
  let mut last_member_end = 0L
  let mut err_opt : CodecError? = None
  let gz_res = @gzip.scan_members_while(
    raw,
    max_member_output_bytes=max_member_out,
    max_compressed_bytes=max_comp,
    fn(m) {
      if max_comp >= 0L && m.compressed_length > max_comp {
        err_opt = Some(
          LimitExceeded(
            "RFC 1952 Gzip member (\{m.compressed_length.to_string()} bytes) exceeds compressed member limit (\{max_comp.to_string()})",
          ),
        )
        return false
      }
      last_member_end = m.compressed_offset + m.compressed_length
      let staged : Array[WarcRecord] = []
      match
        scan_all(m.uncompressed, limits~, fn(rec) {
          staged.push({
            header: rec.header,
            payload: rec.payload,
            offset: m.compressed_offset,
            record_length: m.compressed_length,
          })
        }) {
        Ok(_) => {
          for rec in staged {
            on_record(rec)
            count = count + 1L
          }
          true
        }
        Err(e) => {
          err_opt = Some(e)
          false
        }
      }
    },
  )
  match err_opt {
    Some(e) => Err(e)
    None =>
      match gz_res {
        Ok(_) => Ok(count)
        Err(@gzip.LimitExceeded(msg)) => Err(LimitExceeded(msg))
        Err(@gzip.UnexpectedEof(msg)) => {
          let trailing_comp = raw.length().to_int64() - last_member_end
          if max_comp >= 0L && trailing_comp > max_comp {
            Err(
              LimitExceeded(
                "incomplete RFC 1952 Gzip member (\{trailing_comp.to_string()} bytes) exceeds compressed member limit (\{max_comp.to_string()})",
              ),
            )
          } else {
            Err(GzipError(@gzip.UnexpectedEof(msg)))
          }
        }
        Err(e) => Err(GzipError(e))
      }
  }
}

///|
/// Parses a single- or multi-member RFC 1952 `.warc.gz` byte stream into `WarcRecord`s.
/// Sets each record's `offset` and `record_length` to its enclosing gzip member's compressed
/// byte offset and compressed length so `CDXJ` / `CDX-11` indexes support HTTP range fetches.
pub fn parse_all_gz(
  raw : BytesView,
  limits~ : ReaderLimits = ReaderLimits::default(),
) -> Result[Array[WarcRecord], CodecError] {
  let out : Array[WarcRecord] = []
  match scan_all_gz(raw, limits~, fn(rec) { out.push(rec) }) {
    Ok(_) => Ok(out)
    Err(e) => Err(e)
  }
}

///|
/// Chunk-incremental Sans-IO streaming reader for single- and multi-member RFC 1952 `.warc.gz` archives.
/// Uses `GzipMemberStream` (32 KiB sliding ring window) to decompress chunks in strict `O(M)` linear time
/// and commits records per member only after RFC 1952 `CRC-32` and `ISIZE` trailer verification passes.
struct WarcGzReader {
  gz : @gzip.GzipMemberStream
  mut in_buf : FixedArray[Byte]
  mut in_cursor : Int32
  mut in_len : Int32
  scratch_out : FixedArray[Byte]
  member_reader : WarcReader
  member_staging : Array[WarcRecord]
  ready : Array[WarcRecord]
  mut ready_idx : Int32
  mut compressed_consumed : Int64
  mut gz_output_full : Bool
  mut pending_member_err : CodecError?
  mut sticky_err : CodecError?
}

///|
/// Creates a fresh incremental `.warc.gz` streaming reader.
pub fn WarcGzReader::new(
  limits~ : ReaderLimits = ReaderLimits::default(),
) -> WarcGzReader {
  let max_out = max_member_output_i64_for_limits(limits)
  let max_comp = max_compressed_member_for_limits(limits)
  {
    gz: @gzip.GzipMemberStream::new(
      base_offset=0L,
      max_member_output_bytes=max_out,
      max_compressed_bytes=max_comp,
    ),
    in_buf: FixedArray::make(0, b'\x00'),
    in_cursor: 0,
    in_len: 0,
    scratch_out: FixedArray::make(32768, b'\x00'),
    member_reader: WarcReader::new(limits~),
    member_staging: [],
    ready: [],
    ready_idx: 0,
    compressed_consumed: 0L,
    gz_output_full: false,
    pending_member_err: None,
    sticky_err: None,
  }
}

///|
/// Returns the cumulative number of compressed `.warc.gz` stream bytes consumed from completed members.
pub fn WarcGzReader::bytes_consumed(self : WarcGzReader) -> Int64 {
  self.compressed_consumed
}

///|
/// Appends a compressed `.warc.gz` chunk into the streaming reader buffer.
pub fn WarcGzReader::feed(self : WarcGzReader, chunk : BytesView) -> Unit {
  if self.sticky_err is Some(_) {
    return
  }
  let n = chunk.length()
  if n == 0 {
    return
  }
  if self.in_cursor == self.in_len {
    self.in_cursor = 0
    self.in_len = 0
  } else if n > self.in_buf.length() - self.in_len && self.in_cursor > 0 {
    let rem = self.in_len - self.in_cursor
    for i in 0..<rem {
      self.in_buf[i] = self.in_buf[self.in_cursor + i]
    }
    self.in_cursor = 0
    self.in_len = rem
  }
  if n > 2147483647 - self.in_len {
    self.sticky_err = Some(
      LimitExceeded("WarcGzReader internal input buffer exceeds 2 GiB capacity"),
    )
    return
  }
  let needed = self.in_len + n
  if needed > self.in_buf.length() {
    let doubled = if self.in_buf.length() > 1073741823 {
      2147483647
    } else {
      self.in_buf.length() * 2
    }
    let cap0 = if doubled < 256 { 256 } else { doubled }
    let new_cap = if cap0 < needed { needed } else { cap0 }
    let next = FixedArray::make(new_cap, b'\x00')
    for i in 0..<self.in_len {
      next[i] = self.in_buf[i]
    }
    self.in_buf = next
  }
  let base = self.in_len
  for i in 0..<n {
    self.in_buf[base + i] = chunk[i]
  }
  self.in_len = needed
}

///|
fn WarcGzReader::consume_input(self : WarcGzReader, n : Int32) -> Unit {
  if n <= 0 {
    return
  }
  self.in_cursor = self.in_cursor + n
  if self.in_cursor >= self.in_len {
    self.in_cursor = 0
    self.in_len = 0
    if self.in_buf.length() > 65536 {
      self.in_buf = FixedArray::make(0, b'\x00')
    }
  }
}

///|
/// Advances the `.warc.gz` streaming parser and yields the next complete `WarcRecord`, if available.
pub fn WarcGzReader::next_record(
  self : WarcGzReader,
) -> Result[WarcRecord?, CodecError] {
  while true {
    if self.ready_idx < self.ready.length() {
      let rec = self.ready[self.ready_idx]
      self.ready_idx = self.ready_idx + 1
      if self.ready_idx >= self.ready.length() {
        self.ready.clear()
        self.ready_idx = 0
      }
      return Ok(Some(rec))
    }
    match self.sticky_err {
      Some(e) => return Err(e)
      None => ()
    }
    let rem_in = self.in_len - self.in_cursor
    if rem_in == 0 && !self.gz_output_full {
      return Ok(None)
    }
    let view = if rem_in > 0 {
      self.in_buf.unsafe_reinterpret_as_bytes()[self.in_cursor:self.in_len]
    } else {
      b""[:]
    }
    let step = self.gz.step(
      view,
      self.scratch_out,
      0,
      self.scratch_out.length(),
    )
    self.consume_input(step.consumed)
    match step.status {
      Failed(e) => {
        self.member_staging.clear()
        self.pending_member_err = None
        let err = match e {
          @gzip.LimitExceeded(msg) => LimitExceeded(msg)
          _ => GzipError(e)
        }
        self.sticky_err = Some(err)
        return Err(err)
      }
      _ => ()
    }
    if step.produced > 0 && self.pending_member_err is None {
      let plain_chunk = self.scratch_out.unsafe_reinterpret_as_bytes()[0:step.produced]
      self.member_reader.feed(plain_chunk)
      while true {
        match self.member_reader.next_record() {
          Ok(Some(rec)) => self.member_staging.push(rec)
          Ok(None) => break
          Err(e) => {
            self.member_staging.clear()
            self.pending_member_err = Some(e)
            break
          }
        }
      }
    }
    match step.status {
      Failed(_) => ()
      OutputFull => self.gz_output_full = true
      NeedMoreInput => {
        self.gz_output_full = false
        return Ok(None)
      }
      MemberEnd(m_offset, m_len, _crc) => {
        self.gz_output_full = false
        match self.pending_member_err {
          Some(e) => {
            self.pending_member_err = None
            self.member_staging.clear()
            self.member_reader.reset()
            self.sticky_err = Some(e)
            return Err(e)
          }
          None => ()
        }
        match self.member_reader.finish() {
          Ok(_) => ()
          Err(e) => {
            self.member_staging.clear()
            self.sticky_err = Some(e)
            return Err(e)
          }
        }
        let next_consumed = match
          checked_add_i64(self.compressed_consumed, m_len) {
          Some(v) => v
          None => {
            self.member_staging.clear()
            let err = InvalidContentLength(
              "WARC compressed stream byte offset exceeds Int64 range",
            )
            self.sticky_err = Some(err)
            return Err(err)
          }
        }
        self.compressed_consumed = next_consumed
        self.ready.clear()
        for rec in self.member_staging {
          self.ready.push({
            header: rec.header,
            payload: rec.payload,
            offset: m_offset,
            record_length: m_len,
          })
        }
        self.member_staging.clear()
        self.member_reader.reset()
        self.ready_idx = 0
      }
    }
  }
  Ok(None)
}

///|
/// Checks that no unconsumed or truncated trailing Gzip member bytes remain at EOF.
pub fn WarcGzReader::finish(self : WarcGzReader) -> Result[Unit, CodecError] {
  if self.ready_idx < self.ready.length() {
    return Err(
      UnexpectedEof("unconsumed buffered records remaining at end of .warc.gz"),
    )
  }
  match self.sticky_err {
    Some(e) => return Err(e)
    None => ()
  }
  while self.in_len > self.in_cursor ||
        !self.gz.is_idle() ||
        self.gz_output_full {
    match self.next_record() {
      Ok(Some(_)) =>
        return Err(
          UnexpectedEof(
            "unconsumed buffered records remaining at end of .warc.gz",
          ),
        )
      Ok(None) => break
      Err(e) => return Err(e)
    }
  }
  match self.sticky_err {
    Some(e) => return Err(e)
    None => ()
  }
  let rem_in = self.in_len - self.in_cursor
  if rem_in > 0 || !self.gz.is_idle() || self.gz_output_full {
    let pending_bytes = self.gz.current_member_bytes() + rem_in.to_int64()
    return Err(
      GzipError(
        @gzip.UnexpectedEof(
          "truncated trailing RFC 1952 Gzip member (\{pending_bytes.to_string()} bytes) at offset \{self.compressed_consumed.to_string()}",
        ),
      ),
    )
  }
  Ok(())
}
