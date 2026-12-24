///|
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
#derive(Eq, Debug)
pub struct HttpResponse {
  version : String
  status_code : Int32
  reason : String
  headers : Array[(String, String)]
  body : Bytes
}

///|
#derive(Eq, Debug)
pub struct HttpRequest {
  method_name : String
  target : String
  version : String
  headers : Array[(String, String)]
  body : Bytes
}

///|
fn find_hs(raw : BytesView) -> (Int32, Int32)? {
  let a = raw.find(b"\r\n\r\n")
  let b = raw.find(b"\n\n")
  match (a, b) {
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
fn parse_int(s : String) -> Int32? {
  let _ = if s.is_empty() { return None } else { () }
  let mut acc = 0
  for ch in s {
    let c = ch.to_int()
    let _ = if c < 48 || c > 57 { return None } else { () }
    acc = acc * 10 + (c - 48)
    let _ = if acc > 999999 { return None } else { () }
  }
  Some(acc)
}

///|
fn trim_name(s : String) -> String {
  s.trim_end(chars=" \t").to_owned()
}

///|
fn is_framing(name : String) -> Bool {
  match name.to_lower() {
    "content-length" | "transfer-encoding" | "host" | "connection" => true
    "trailer" | "te" | "upgrade" => true
    _ => false
  }
}

///|
fn valid_fv(s : StringView) -> Bool {
  for ch in s {
    let c = ch.to_int()
    let _ = if (c < 32 && c != 9) || c == 127 { return false } else { () }
  }
  true
}

///|
fn valid_ver(s : String) -> Bool {
  let _ = if s.length() != 8 || !s.has_prefix("HTTP/") || s[6] != '.' {
    return false
  }
  let major = s[5].to_int()
  let minor = s[7].to_int()
  major >= 48 && major <= 57 && minor >= 48 && minor <= 57
}

///|
fn parse_hdrs(
  lines : Array[String],
) -> Result[Array[(String, String)], HttpError] {
  let out : Array[(String, String)] = []
  for i in 1..<lines.length() {
    let line = lines[i]
    if line.is_empty() {
      return Err(InvalidHeaderLine("empty line inside HTTP header block"))
    }
    if line.contains("\r") {
      return Err(InvalidHeaderLine("bare CR inside HTTP header line"))
    }
    if line.has_prefix(" ") || line.has_prefix("\t") {
      if out.is_empty() {
        return Err(InvalidHeaderLine(line))
      }
      let last_idx = out.length() - 1
      let (prev_k, prev_v) = out[last_idx]
      let folded = line.trim().to_owned()
      if !valid_fv(folded) {
        return Err(InvalidHeaderLine(line))
      }
      out[last_idx] = if folded.is_empty() {
        (prev_k, prev_v)
      } else if prev_v.is_empty() {
        (prev_k, folded)
      } else {
        (prev_k, prev_v + " " + folded)
      }
      continue
    }
    let sp = line.split_once(":")
    let _ = if sp is None { return Err(InvalidHeaderLine(line)) } else { () }
    let (k, v) = sp.unwrap()
    let name = trim_name(k.to_owned())
    let _ = if name.is_empty() { continue } else { () }
    if (name.length() != k.length() && is_framing(name)) || !valid_fn(name) {
      return Err(InvalidHeaderLine(line))
    }
    let value = v.trim().to_owned()
    if !valid_fv(value) {
      return Err(InvalidHeaderLine(line))
    }
    out.push((name, value))
  }
  Ok(out)
}

///|
fn split_hdrs(header_bytes : BytesView, strip_last_cr : Bool) -> Array[String] {
  let raw_lines : Array[StringView] = @utf8.decode_lossy(header_bytes)
    .split("\n")
    .collect()
  let last_idx = raw_lines.length() - 1
  raw_lines.mapi(fn(i, line_v) {
    if i < last_idx || strip_last_cr {
      line_v.strip_suffix("\r").unwrap_or(line_v).to_owned()
    } else {
      line_v.to_owned()
    }
  })
}

///|
pub fn header_value(
  headers : Array[(String, String)],
  name : StringView,
) -> String? {
  let target = name.to_owned().to_lower()
  for pair in headers {
    let _ = if pair.0.to_lower() == target { return Some(pair.1) } else { () }
  }
  None
}

///|
fn parse_one_resp(raw : BytesView) -> Result[HttpResponse, HttpError] {
  let hs = find_hs(raw)
  let _ = if hs is None { return Err(MissingHeaderTerminator) } else { () }
  let (header_end, body_start) = hs.unwrap()
  let lines = split_hdrs(raw[0:header_end], body_start - header_end == 2)
  let _ = if lines.is_empty() || lines[0].is_empty() {
    return Err(InvalidStartLine("empty response start line"))
  }
  let start = lines[0]
  if start.contains("\r") {
    return Err(InvalidStartLine(start))
  }
  let sp = start.split_once(" ")
  let _ = if sp is None { return Err(InvalidStartLine(start)) } else { () }
  let (v, r) = sp.unwrap()
  let version = v.to_owned()
  let rest1 = r.trim_start().to_owned()
  if !valid_ver(version) {
    return Err(InvalidStartLine(start))
  }
  let sp2 = rest1.split_once(" ")
  let (code_str, reason) = match sp2 {
    Some((c, r)) => (c.to_owned(), r.trim().to_owned())
    None => (rest1, "")
  }
  if !valid_fv(reason) || code_str.length() != 3 {
    return Err(InvalidStartLine(start))
  }
  let sc = parse_int(code_str)
  let _ = if sc is None { return Err(InvalidStartLine(start)) } else { () }
  let status_code = sc.unwrap()
  if status_code < 100 || status_code > 599 {
    return Err(InvalidStartLine(start))
  }
  let headers = parse_hdrs(lines)
  let _ = if headers is Err(e) { return Err(e) } else { () }
  let body = raw[body_start:raw.length()].to_owned()
  Ok({ version, status_code, reason, headers: headers.unwrap(), body, })
}

///|
pub fn parse_http_response(raw : BytesView) -> Result[HttpResponse, HttpError] {
  let first = parse_one_resp(raw)
  let _ = if first is Err(e) { return Err(e) } else { () }
  let mut cur = first.unwrap()
  let mut skips = 0
  while cur.status_code >= 100 &&
        cur.status_code <= 199 &&
        cur.status_code != 101 &&
        skips < 8 &&
        cur.body[:].has_prefix(b"HTTP/") {
    let next = parse_one_resp(cur.body[:])
    let _ = if next is Err(e) { return Err(e) } else { () }
    cur = next.unwrap()
    skips = skips + 1
  }
  Ok(cur)
}

///|
pub fn parse_http_request(raw : BytesView) -> Result[HttpRequest, HttpError] {
  let hs = find_hs(raw)
  let _ = if hs is None { return Err(MissingHeaderTerminator) } else { () }
  let (header_end, body_start) = hs.unwrap()
  let lines = split_hdrs(raw[0:header_end], body_start - header_end == 2)
  let _ = if lines.is_empty() || lines[0].is_empty() {
    return Err(InvalidStartLine("empty request start line"))
  }
  let start = lines[0]
  if start.contains("\r") {
    return Err(InvalidStartLine(start))
  }
  let sp = start.split_once(" ")
  let _ = if sp is None { return Err(InvalidStartLine(start)) } else { () }
  let (m, r) = sp.unwrap()
  let method_name = m.to_owned()
  let rest1 = r.trim_start().to_owned()
  let sp2 = rest1.split_once(" ")
  let _ = if sp2 is None { return Err(InvalidStartLine(start)) } else { () }
  let (t, v) = sp2.unwrap()
  let target = t.to_owned()
  let version = v.trim().to_owned()
  let _ = if !valid_fn(method_name) ||
    target.is_empty() ||
    !valid_fv(target) ||
    !valid_ver(version) {
    return Err(InvalidStartLine(start))
  }
  let headers = parse_hdrs(lines)
  let _ = if headers is Err(e) { return Err(e) } else { () }
  let body = raw[body_start:raw.length()].to_owned()
  Ok({ method_name, target, version, headers: headers.unwrap(), body, })
}

///|
pub fn HttpResponse::content_type_mime(self : HttpResponse) -> String? {
  match header_value(self.headers, "content-type") {
    None => None
    Some(ct) => {
      let mime = match ct.split_once(";") {
        Some((m, _)) => m.trim().to_owned()
        None => ct.trim().to_owned()
      }
      let _ = if mime.is_empty() { return None } else { () }
      Some(mime.to_lower())
    }
  }
}

///|
pub fn HttpResponse::location(self : HttpResponse) -> String? {
  header_value(self.headers, "location")
}

///|
priv enum TransferEncodingKind {
  NoTe
  ChunkedTe
  NonChunkedTe
}

///|
fn parse_te(
  headers : Array[(String, String)],
) -> Result[TransferEncodingKind, HttpError] {
  let mut has_te = false
  let mut chunked_count = 0
  let mut last_coding = ""
  for pair in headers {
    if pair.0.to_lower() == "transfer-encoding" {
      has_te = true
      let lower_val = pair.1.to_lower()
      let mut saw_part = false
      for part in lower_val.split(",") {
        saw_part = true
        let token = part.trim().to_owned()
        let _ = if token.is_empty() {
          return Err(
            InvalidHeaderLine(
              "empty token in HTTP Transfer-Encoding: \{pair.1}",
            ),
          )
        }
        if token == "chunked" {
          chunked_count = chunked_count + 1
          if chunked_count > 1 {
            return Err(
              InvalidHeaderLine(
                "duplicate chunked token in HTTP Transfer-Encoding",
              ),
            )
          }
        }
        last_coding = token
      }
      if !saw_part {
        return Err(InvalidHeaderLine("empty HTTP Transfer-Encoding header"))
      }
    }
  }
  let _ = if !has_te { return Ok(NoTe) } else { () }
  if last_coding == "chunked" {
    Ok(ChunkedTe)
  } else {
    Ok(NonChunkedTe)
  }
}

///|
fn has_chunked(headers : Array[(String, String)]) -> Bool {
  parse_te(headers) is Ok(ChunkedTe)
}

///|
pub fn HttpResponse::is_chunked(self : HttpResponse) -> Bool {
  has_chunked(self.headers)
}

///|
pub fn HttpRequest::is_chunked(self : HttpRequest) -> Bool {
  has_chunked(self.headers)
}

///|
fn parse_hex(s : String) -> Result[Int32, HttpError] {
  let sp = s.split_once(";")
  let clean = match sp {
    Some((sz, ext)) => {
      if !valid_fv(ext) {
        return Err(InvalidChunkSize(s))
      }
      sz.to_owned()
    }
    None => s
  }
  let _ = if clean.is_empty() { return Err(InvalidChunkSize(s)) } else { () }
  let mut val = 0
  for ch in clean {
    let c = ch.to_int()
    let digit = if c >= 48 && c <= 57 {
      c - 48
    } else if c >= 97 && c <= 102 {
      c - 87
    } else if c >= 65 && c <= 70 {
      c - 55
    } else {
      return Err(InvalidChunkSize(s))
    }
    let _ = if val > 0x07ffffff { return Err(InvalidChunkSize(s)) } else { () }
    val = (val << 4) | digit
  }
  Ok(val)
}

///|
fn valid_fn(name : StringView) -> Bool {
  name.length() > 0 &&
  name
  .to_array()
  .all(fn(ch) {
    let c = ch.to_int()
    (c >= 48 && c <= 57) ||
    (c >= 65 && c <= 90) ||
    (c >= 97 && c <= 122) ||
    "!#$%&'*+-.^_`|~".contains_char(ch)
  })
}

///|
pub fn decode_chunked(raw : BytesView) -> Result[Bytes, HttpError] {
  let out = @buffer.Buffer(capacity=raw.length())
  let len = raw.length()
  let mut pos = 0
  while true {
    let _ = if pos >= len { return Err(TruncatedChunkBody) } else { () }
    let le = raw[pos:len].find(b"\r\n")
    let _ = if le is None { return Err(MissingChunkCrlf) } else { () }
    let line_end = le.unwrap()
    let size_bytes = raw[pos:pos + line_end]
    for bi in 0..<size_bytes.length() {
      let b = size_bytes[bi].to_int()
      let _ = if (b < 32 && b != 9) || b == 127 {
        return Err(InvalidChunkSize(@utf8.decode_lossy(size_bytes)))
      }
    }
    let cs = parse_hex(@utf8.decode_lossy(size_bytes))
    let _ = if cs is Err(e) { return Err(e) } else { () }
    let chunk_size = cs.unwrap()
    pos = pos + line_end + 2
    if chunk_size == 0 {
      while true {
        let _ = if len - pos < 2 { return Err(TruncatedChunkBody) } else { () }
        if raw[pos] == b'\r' && raw[pos + 1] == b'\n' {
          let _ = if pos + 2 != len {
            return Err(
              InvalidHeaderLine("trailing bytes after chunked body terminator"),
            )
          }
          return Ok(out.to_bytes())
        }
        let rel = raw[pos:len].find(b"\r\n")
        let _ = if rel is None { return Err(MissingChunkCrlf) } else { () }
        let rel = rel.unwrap()
        let line_bytes = raw[pos:pos + rel]
        if line_bytes.find(b"\r") is Some(_) ||
          line_bytes.find(b"\n") is Some(_) {
          return Err(
            InvalidHeaderLine("bare CR/LF inside chunked trailer line"),
          )
        }
        let trailer_line = @utf8.decode_lossy(line_bytes)
        let tsp = trailer_line.split_once(":")
        if tsp is None {
          return Err(InvalidHeaderLine(trailer_line))
        }
        let (k, v) = tsp.unwrap()
        if !valid_fn(k) || !valid_fv(v.trim()) {
          return Err(InvalidHeaderLine(trailer_line))
        }
        pos = pos + rel + 2
      }
    }
    if chunk_size < 0 || len - pos < chunk_size {
      return Err(TruncatedChunkBody)
    }
    out.write_bytesview(raw[pos:pos + chunk_size])
    pos = pos + chunk_size
    let _ = if len - pos < 2 { return Err(TruncatedChunkBody) } else { () }
    if raw[pos] != b'\r' || raw[pos + 1] != b'\n' {
      return Err(MissingChunkCrlf)
    }
    pos = pos + 2
  }
  Ok(out.to_bytes())
}

///|
fn parse_i64(s : String) -> Int64? {
  let _ = if s.is_empty() { return None } else { () }
  let mut acc = 0L
  for ch in s {
    let c = ch.to_int()
    let _ = if c < 48 || c > 57 { return None } else { () }
    let digit = (c - 48).to_int64()
    let _ = if acc > 922337203685477580L ||
      (acc == 922337203685477580L && digit > 7L) {
      return None
    }
    acc = acc * 10L + digit
  }
  Some(acc)
}

///|
fn parse_cl(headers : Array[(String, String)]) -> Result[Int64?, HttpError] {
  let mut found : Int64? = None
  for pair in headers {
    if pair.0.to_lower() == "content-length" {
      let raw_val = pair.1
      let mut saw_part = false
      for part_v in raw_val.split(",") {
        saw_part = true
        let token = part_v.trim().to_owned()
        let parsed = parse_i64(token)
        if parsed is None {
          return Err(
            InvalidHeaderLine("invalid HTTP Content-Length: \{raw_val}"),
          )
        }
        let n = parsed.unwrap()
        match found {
          None => found = Some(n)
          Some(prev) =>
            if prev != n {
              let msg = "conflicting HTTP Content-Length values: \{prev} vs \{n}"
              return Err(InvalidHeaderLine(msg))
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
fn cl_body(
  headers : Array[(String, String)],
  body : Bytes,
) -> Result[Bytes, HttpError] {
  match parse_cl(headers) {
    Err(e) => Err(e)
    Ok(Some(cl)) =>
      if body.length().to_int64() > cl {
        Ok(body[0:cl.to_int()].to_owned())
      } else {
        Ok(body)
      }
    Ok(None) => Ok(body)
  }
}

///|
pub fn extract_entity_body(resp : HttpResponse) -> Result[Bytes, HttpError] {
  if resp.status_code == 204 ||
    resp.status_code == 304 ||
    (resp.status_code >= 100 && resp.status_code < 200) {
    return Ok(b"")
  }
  match parse_te(resp.headers) {
    Err(e) => Err(e)
    Ok(ChunkedTe) => decode_chunked(resp.body)
    Ok(NonChunkedTe) => Ok(resp.body)
    Ok(NoTe) => cl_body(resp.headers, resp.body)
  }
}

///|
pub fn extract_request_entity_body(
  req : HttpRequest,
) -> Result[Bytes, HttpError] {
  match parse_te(req.headers) {
    Err(e) => Err(e)
    Ok(ChunkedTe) => decode_chunked(req.body)
    Ok(NonChunkedTe) =>
      Err(
        InvalidHeaderLine(
          "non-chunked Transfer-Encoding is invalid in HTTP request",
        ),
      )
    Ok(NoTe) => cl_body(req.headers, req.body)
  }
}
