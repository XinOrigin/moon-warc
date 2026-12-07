///|
/// Errors returned when parsing HTTP/1.x payloads or decoding chunked bodies.
#derive(Eq, Debug)
pub(all) enum HttpError {
  MissingHeaderTerminator
  InvalidStartLine(String)
  InvalidHeaderLine(String)
  InvalidChunkSize(String)
  TruncatedChunkBody
  MissingChunkCrlf
}

///|
/// Parsed HTTP/1.x response captured inside a WARC `response` record.
#derive(Eq, Debug)
pub struct HttpResponse {
  version : String
  status_code : Int32
  reason : String
  headers : Array[(String, String)]
  body : Bytes
}

///|
/// Parsed HTTP/1.x request captured inside a WARC `request` record.
#derive(Eq, Debug)
pub struct HttpRequest {
  method_name : String
  target : String
  version : String
  headers : Array[(String, String)]
  body : Bytes
}

///|
fn find_header_split(raw : BytesView) -> (Int32, Int32)? {
  match (raw.find(b"\r\n\r\n"), raw.find(b"\n\n")) {
    (Some(a), Some(b)) =>
      if a <= b {
        Some((a, a + 4))
      } else {
        Some((b, b + 2))
      }
    (Some(a), None) => Some((a, a + 4))
    (None, Some(b)) => Some((b, b + 2))
    (None, None) => None
  }
}

///|
fn parse_ascii_int(s : String) -> Int32? {
  if s.is_empty() {
    return None
  }
  let mut acc = 0
  for i in 0..<s.length() {
    let c = s[i].to_int()
    if c < 48 || c > 57 {
      return None
    }
    acc = acc * 10 + (c - 48)
    if acc > 999999 {
      return None
    }
  }
  Some(acc)
}

///|
fn parse_header_lines(
  lines : Array[String],
) -> Result[Array[(String, String)], HttpError] {
  let out : Array[(String, String)] = []
  for i in 1..<lines.length() {
    let line = lines[i]
    if line.is_empty() {
      return Err(InvalidHeaderLine("empty line inside HTTP header block"))
    }
    if line.has_prefix(" ") || line.has_prefix("\t") {
      if out.is_empty() {
        return Err(InvalidHeaderLine(line))
      }
      let last_idx = out.length() - 1
      let (prev_k, prev_v) = out[last_idx]
      let folded = line.trim().to_owned()
      out[last_idx] = if folded.is_empty() {
        (prev_k, prev_v)
      } else if prev_v.is_empty() {
        (prev_k, folded)
      } else {
        (prev_k, prev_v + " " + folded)
      }
      continue
    }
    match line.split_once(":") {
      None => return Err(InvalidHeaderLine(line))
      Some((k, v)) => {
        let name = k.trim().to_owned()
        if name.is_empty() {
          return Err(InvalidHeaderLine(line))
        }
        out.push((name, v.trim().to_owned()))
      }
    }
  }
  Ok(out)
}

///|
fn split_header_lines(header_bytes : BytesView) -> Array[String] {
  let header_str = @utf8.decode_lossy(header_bytes)
  let lines : Array[String] = []
  for line_v in header_str.split("\n") {
    let clean = match line_v.strip_suffix("\r") {
      Some(stripped) => stripped.to_owned()
      None => line_v.to_owned()
    }
    lines.push(clean)
  }
  lines
}

///|
/// Performs a case-insensitive header lookup on HTTP headers.
pub fn header_value(
  headers : Array[(String, String)],
  name : StringView,
) -> String? {
  let target = name.to_owned().to_lower()
  for pair in headers {
    if pair.0.to_lower() == target {
      return Some(pair.1)
    }
  }
  None
}

///|
fn parse_single_http_response(
  raw : BytesView,
) -> Result[HttpResponse, HttpError] {
  let (header_end, body_start) = match find_header_split(raw) {
    Some(pair) => pair
    None => return Err(MissingHeaderTerminator)
  }
  let lines = split_header_lines(raw[0:header_end])
  if lines.is_empty() || lines[0].is_empty() {
    return Err(InvalidStartLine("empty response start line"))
  }
  let start = lines[0]
  let (version, rest1) = match start.split_once(" ") {
    Some((v, r)) => (v.to_owned(), r.trim_start().to_owned())
    None => return Err(InvalidStartLine(start))
  }
  if !version.has_prefix("HTTP/") {
    return Err(InvalidStartLine(start))
  }
  let (code_str, reason) = match rest1.split_once(" ") {
    Some((c, r)) => (c.to_owned(), r.trim().to_owned())
    None => (rest1, "")
  }
  if code_str.length() != 3 {
    return Err(InvalidStartLine(start))
  }
  let status_code = match parse_ascii_int(code_str) {
    Some(c) =>
      if c >= 100 && c <= 599 {
        c
      } else {
        return Err(InvalidStartLine(start))
      }
    None => return Err(InvalidStartLine(start))
  }
  let headers = match parse_header_lines(lines) {
    Ok(h) => h
    Err(e) => return Err(e)
  }
  let body = raw[body_start:raw.length()].to_owned()
  Ok({ version, status_code, reason, headers, body, })
}

///|
fn starts_with_http_prefix(raw : BytesView) -> Bool {
  raw.length() >= 5 &&
  raw[0] == b'H' &&
  raw[1] == b'T' &&
  raw[2] == b'T' &&
  raw[3] == b'P' &&
  raw[4] == b'/'
}

///|
/// Parses a raw HTTP/1.x response (`status line + headers + binary body`),
/// skipping RFC 9110 `1xx` interim responses (other than `101 Switching Protocols`)
/// when followed by the final HTTP response.
pub fn parse_http_response(raw : BytesView) -> Result[HttpResponse, HttpError] {
  let mut cur = match parse_single_http_response(raw) {
    Ok(r) => r
    Err(e) => return Err(e)
  }
  let mut skips = 0
  while cur.status_code >= 100 &&
        cur.status_code <= 199 &&
        cur.status_code != 101 &&
        skips < 8 &&
        starts_with_http_prefix(cur.body[:]) {
    match parse_single_http_response(cur.body[:]) {
      Ok(next) => {
        cur = next
        skips = skips + 1
      }
      Err(e) => return Err(e)
    }
  }
  Ok(cur)
}

///|
/// Parses a raw HTTP/1.x request (`request line + headers + binary body`).
pub fn parse_http_request(raw : BytesView) -> Result[HttpRequest, HttpError] {
  let (header_end, body_start) = match find_header_split(raw) {
    Some(pair) => pair
    None => return Err(MissingHeaderTerminator)
  }
  let lines = split_header_lines(raw[0:header_end])
  if lines.is_empty() || lines[0].is_empty() {
    return Err(InvalidStartLine("empty request start line"))
  }
  let start = lines[0]
  let (method_name, rest1) = match start.split_once(" ") {
    Some((m, r)) => (m.to_owned(), r.trim_start().to_owned())
    None => return Err(InvalidStartLine(start))
  }
  let (target, version) = match rest1.split_once(" ") {
    Some((t, v)) => (t.to_owned(), v.trim().to_owned())
    None => return Err(InvalidStartLine(start))
  }
  if method_name.is_empty() || target.is_empty() || !version.has_prefix("HTTP/") {
    return Err(InvalidStartLine(start))
  }
  let headers = match parse_header_lines(lines) {
    Ok(h) => h
    Err(e) => return Err(e)
  }
  let body = raw[body_start:raw.length()].to_owned()
  Ok({ method_name, target, version, headers, body, })
}

///|
/// Returns the MIME media type from `Content-Type` without parameters (e.g. `text/html`).
pub fn HttpResponse::content_type_mime(self : HttpResponse) -> String? {
  match header_value(self.headers, "content-type") {
    None => None
    Some(ct) => {
      let mime = match ct.split_once(";") {
        Some((m, _)) => m.trim().to_owned()
        None => ct.trim().to_owned()
      }
      if mime.is_empty() {
        None
      } else {
        Some(mime.to_lower())
      }
    }
  }
}

///|
/// Returns the `Location` header value if present.
pub fn HttpResponse::location(self : HttpResponse) -> String? {
  header_value(self.headers, "location")
}

///|
fn headers_have_chunked(headers : Array[(String, String)]) -> Bool {
  let mut last_coding = ""
  for pair in headers {
    if pair.0.to_lower() == "transfer-encoding" {
      let lower_val = pair.1.to_lower()
      for part in lower_val.split(",") {
        let token = part.trim().to_owned()
        if !token.is_empty() {
          last_coding = token
        }
      }
    }
  }
  last_coding == "chunked"
}

///|
/// Reports whether `Transfer-Encoding` includes `chunked`.
pub fn HttpResponse::is_chunked(self : HttpResponse) -> Bool {
  headers_have_chunked(self.headers)
}

///|
/// Reports whether an HTTP request's `Transfer-Encoding` includes `chunked`.
pub fn HttpRequest::is_chunked(self : HttpRequest) -> Bool {
  headers_have_chunked(self.headers)
}

///|
fn parse_hex_size(s : String) -> Result[Int32, HttpError] {
  let clean = match s.split_once(";") {
    Some((sz, _)) => sz.trim().to_owned()
    None => s.trim().to_owned()
  }
  if clean.is_empty() {
    return Err(InvalidChunkSize(s))
  }
  let mut val = 0
  for i in 0..<clean.length() {
    let c = clean[i].to_int()
    let digit = if c >= 48 && c <= 57 {
      c - 48
    } else if c >= 97 && c <= 102 {
      c - 97 + 10
    } else if c >= 65 && c <= 70 {
      c - 65 + 10
    } else {
      return Err(InvalidChunkSize(s))
    }
    if val > 0x07ffffff {
      return Err(InvalidChunkSize(s))
    }
    val = (val << 4) | digit
  }
  Ok(val)
}

///|
fn is_http_tchar(c : Int32) -> Bool {
  (c >= 48 && c <= 57) || // 0-9
  (c >= 65 && c <= 90) || // A-Z
  (c >= 97 && c <= 122) || // a-z
  c == 33 || // !
  c == 35 || // #
  c == 36 || // $
  c == 37 || // %
  c == 38 || // &
  c == 39 || // '
  c == 42 || // *
  c == 43 || // +
  c == 45 || // -
  c == 46 || // .
  c == 94 || // ^
  c == 95 || // _
  c == 96 || // `
  c == 124 || // |
  c == 126 // ~
}

///|
fn is_valid_http_field_name(name : String) -> Bool {
  if name.is_empty() {
    return false
  }
  for i in 0..<name.length() {
    if !is_http_tchar(name[i].to_int()) {
      return false
    }
  }
  true
}

///|
/// Decodes an RFC 9112 `Transfer-Encoding: chunked` message body.
pub fn decode_chunked(raw : BytesView) -> Result[Bytes, HttpError] {
  let out = @buffer.Buffer(capacity=raw.length())
  let len = raw.length()
  let mut pos = 0
  while true {
    if pos >= len {
      return Err(TruncatedChunkBody)
    }
    let slice = raw[pos:len]
    let line_end = match slice.find(b"\r\n") {
      Some(rel) => rel
      None => return Err(MissingChunkCrlf)
    }
    let size_line = @utf8.decode_lossy(raw[pos:pos + line_end])
    let chunk_size = match parse_hex_size(size_line) {
      Ok(sz) => sz
      Err(e) => return Err(e)
    }
    pos = pos + line_end + 2
    if chunk_size == 0 {
      // Consume optional trailer lines until an empty CRLF line (RFC 9112 §7.1 / §7.1.2).
      while true {
        if len - pos < 2 {
          return Err(TruncatedChunkBody)
        }
        if raw[pos] == b'\r' && raw[pos + 1] == b'\n' {
          if pos + 2 != len {
            return Err(
              InvalidHeaderLine("trailing bytes after chunked body terminator"),
            )
          }
          return Ok(out.to_bytes())
        }
        let rem = raw[pos:len]
        match rem.find(b"\r\n") {
          Some(rel) => {
            let line_bytes = raw[pos:pos + rel]
            for bi in 0..<line_bytes.length() {
              if line_bytes[bi] == b'\r' || line_bytes[bi] == b'\n' {
                return Err(
                  InvalidHeaderLine("bare CR/LF inside chunked trailer line"),
                )
              }
            }
            let trailer_line = @utf8.decode_lossy(line_bytes)
            match trailer_line.split_once(":") {
              None => return Err(InvalidHeaderLine(trailer_line))
              Some((k, _)) =>
                if !is_valid_http_field_name(k.to_owned()) {
                  return Err(InvalidHeaderLine(trailer_line))
                }
            }
            pos = pos + rel + 2
          }
          None => return Err(MissingChunkCrlf)
        }
      }
    }
    if chunk_size < 0 || len - pos < chunk_size {
      return Err(TruncatedChunkBody)
    }
    out.write_bytesview(raw[pos:pos + chunk_size])
    pos = pos + chunk_size
    if len - pos < 2 {
      return Err(TruncatedChunkBody)
    }
    if raw[pos] != b'\r' || raw[pos + 1] != b'\n' {
      return Err(MissingChunkCrlf)
    }
    pos = pos + 2
  }
  Ok(out.to_bytes())
}

///|
fn parse_nonneg_int64_ascii(s : String) -> Int64? {
  if s.is_empty() {
    return None
  }
  let mut acc = 0L
  for i in 0..<s.length() {
    let c = s[i].to_int()
    if c < 48 || c > 57 {
      return None
    }
    let digit = (c - 48).to_int64()
    if acc > 922337203685477580L || (acc == 922337203685477580L && digit > 7L) {
      return None
    }
    acc = acc * 10L + digit
  }
  Some(acc)
}

///|
fn parse_http_content_length(
  headers : Array[(String, String)],
) -> Result[Int64?, HttpError] {
  let mut found : Int64? = None
  for pair in headers {
    if pair.0.to_lower() == "content-length" {
      let raw_val = pair.1
      let mut saw_part = false
      for part_v in raw_val.split(",") {
        saw_part = true
        let token = part_v.trim().to_owned()
        match parse_nonneg_int64_ascii(token) {
          None =>
            return Err(
              InvalidHeaderLine("invalid HTTP Content-Length: \{raw_val}"),
            )
          Some(n) =>
            match found {
              None => found = Some(n)
              Some(prev) =>
                if prev != n {
                  return Err(
                    InvalidHeaderLine(
                      "conflicting HTTP Content-Length values: \{prev.to_string()} vs \{n.to_string()}",
                    ),
                  )
                }
            }
        }
      }
      if !saw_part {
        return Err(InvalidHeaderLine("empty HTTP Content-Length header"))
      }
    }
  }
  Ok(found)
}

///|
/// Returns the decoded HTTP entity body per RFC 9112 §6.3:
/// - Bodiless status codes (`1xx`, `204`, `304`) always yield `Ok(b"")`.
/// - `Transfer-Encoding: chunked` takes precedence over `Content-Length` and is de-chunked.
/// - Otherwise, validates any `Content-Length` header(s) (rejecting malformed or conflicting
///   values) and truncates excess trailing bytes to `Content-Length` while preserving short
///   bodies (e.g., `HEAD` responses or truncated captures).
pub fn extract_entity_body(resp : HttpResponse) -> Result[Bytes, HttpError] {
  if resp.status_code == 204 ||
    resp.status_code == 304 ||
    (resp.status_code >= 100 && resp.status_code < 200) {
    return Ok(b"")
  }
  if resp.is_chunked() {
    return decode_chunked(resp.body)
  }
  match parse_http_content_length(resp.headers) {
    Err(e) => Err(e)
    Ok(Some(cl)) =>
      if resp.body.length().to_int64() > cl {
        Ok(resp.body[0:cl.to_int()].to_owned())
      } else {
        Ok(resp.body)
      }
    Ok(None) => Ok(resp.body)
  }
}

///|
/// Returns the decoded HTTP request entity body per RFC 9112 §6.3 (de-chunking
/// if `chunked`, or validating/truncating excess trailing bytes to `Content-Length`).
pub fn extract_request_entity_body(
  req : HttpRequest,
) -> Result[Bytes, HttpError] {
  if req.is_chunked() {
    return decode_chunked(req.body)
  }
  match parse_http_content_length(req.headers) {
    Err(e) => Err(e)
    Ok(Some(cl)) =>
      if req.body.length().to_int64() > cl {
        Ok(req.body[0:cl.to_int()].to_owned())
      } else {
        Ok(req.body)
      }
    Ok(None) => Ok(req.body)
  }
}
