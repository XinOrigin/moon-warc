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
  let _ = if a is None && b is None { return None } else { () }
  let (p, n) = if a is Some(a) && (b is None || a <= b.unwrap()) {
    (a, 4)
  } else {
    (b.unwrap(), 2)
  }
  Some((p, p + n))
}

///|
fn parse_int(s : String) -> Int32? {
  let _ = if s.is_empty() { return None } else { () }
  let mut v = 0
  for ch in s {
    let c = ch.to_int()
    let _ = if c < 48 || c > 57 { return None } else { () }
    v = v * 10 + (c - 48)
    let _ = if v > 999999 { return None } else { () }
  }
  Some(v)
}

///|
fn is_framing(name : String) -> Bool {
  [
    "content-length", "transfer-encoding", "host", "connection", "trailer", "te",
    "upgrade",
  ].contains(name.to_lower())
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
  let ok = s.length() == 8 && s.has_prefix("HTTP/") && s[6] == '.'
  let _ = if !ok { return false } else { () }
  let a = s[5].to_int()
  let b = s[7].to_int()
  a >= 48 && a <= 57 && b >= 48 && b <= 57
}

///|
fn parse_hdrs(ls : Array[String]) -> Result[Array[(String, String)], HttpError] {
  let o : Array[(String, String)] = []
  for i in 1..<ls.length() {
    let l = ls[i]
    if l.is_empty() {
      return Err(InvalidHeaderLine("empty line inside HTTP header block"))
    }
    if l.contains("\r") {
      return Err(InvalidHeaderLine("bare CR inside HTTP header line"))
    }
    if l.has_prefix(" ") || l.has_prefix("\t") {
      let _ = if o.is_empty() { return Err(InvalidHeaderLine(l)) } else { () }
      let li = o.length() - 1
      let (k, v) = o[li]
      let f = l.trim().to_owned()
      let _ = if !valid_fv(f) { return Err(InvalidHeaderLine(l)) } else { () }
      let m = if f.is_empty() {
        v
      } else if v.is_empty() {
        f
      } else {
        v + " " + f
      }
      o[li] = (k, m)
      continue
    }
    let sp = l.split_once(":")
    let _ = if sp is None { return Err(InvalidHeaderLine(l)) } else { () }
    let (k, v) = sp.unwrap()
    let n = k.to_owned().trim_end(chars=" \t").to_owned()
    let _ = if n.is_empty() { continue } else { () }
    if (n.length() != k.length() && is_framing(n)) || !valid_fn(n) {
      return Err(InvalidHeaderLine(l))
    }
    let val = v.trim().to_owned()
    let _ = if !valid_fv(val) { return Err(InvalidHeaderLine(l)) } else { () }
    o.push((n, val))
  }
  Ok(o)
}

///|
fn split_hdrs(hb : BytesView, sc : Bool) -> Array[String] {
  let ls : Array[StringView] = @utf8.decode_lossy(hb).split("\n").collect()
  let li = ls.length() - 1
  ls.mapi(fn(i, l) {
    if i < li || sc {
      l.strip_suffix("\r").unwrap_or(l).to_owned()
    } else {
      l.to_owned()
    }
  })
}

///|
pub fn header_value(hs : Array[(String, String)], name : StringView) -> String? {
  let t = name.to_owned().to_lower()
  for p in hs {
    let _ = if p.0.to_lower() == t { return Some(p.1) } else { () }
  }
  None
}

///|
fn parse_one_resp(raw : BytesView) -> Result[HttpResponse, HttpError] {
  let hs = find_hs(raw)
  let _ = if hs is None { return Err(MissingHeaderTerminator) } else { () }
  let (he, bs) = hs.unwrap()
  let ls = split_hdrs(raw[0:he], bs - he == 2)
  let _ = if ls.is_empty() || ls[0].is_empty() {
    return Err(InvalidStartLine("empty response start line"))
  }
  let s = ls[0]
  let _ = if s.contains("\r") { return Err(InvalidStartLine(s)) } else { () }
  let sp = s.split_once(" ")
  let _ = if sp is None { return Err(InvalidStartLine(s)) } else { () }
  let (v, r) = sp.unwrap()
  let ver = v.to_owned()
  let r1 = r.trim_start().to_owned()
  let _ = if !valid_ver(ver) { return Err(InvalidStartLine(s)) } else { () }
  let sp2 = r1.split_once(" ")
  let (cs, rs) = sp2
    .map(fn(p) { (p.0.to_owned(), p.1.trim().to_owned()) })
    .unwrap_or((r1, ""))
  if !valid_fv(rs) || cs.length() != 3 {
    return Err(InvalidStartLine(s))
  }
  let sc = parse_int(cs)
  let _ = if sc is None { return Err(InvalidStartLine(s)) } else { () }
  let code = sc.unwrap()
  let _ = if code < 100 || code > 599 {
    return Err(InvalidStartLine(s))
  } else {
    ()
  }
  let hdrs = parse_hdrs(ls)
  let _ = if hdrs is Err(e) { return Err(e) } else { () }
  let body = raw[bs:raw.length()].to_owned()
  Ok({
    version: ver,
    status_code: code,
    reason: rs,
    headers: hdrs.unwrap(),
    body,
  })
}

///|
pub fn parse_http_response(raw : BytesView) -> Result[HttpResponse, HttpError] {
  let f = parse_one_resp(raw)
  let _ = if f is Err(e) { return Err(e) } else { () }
  let mut c = f.unwrap()
  let mut k = 0
  while c.status_code >= 100 &&
        c.status_code <= 199 &&
        c.status_code != 101 &&
        k < 8 &&
        c.body[:].has_prefix(b"HTTP/") {
    let n = parse_one_resp(c.body[:])
    let _ = if n is Err(e) { return Err(e) } else { () }
    c = n.unwrap()
    k = k + 1
  }
  Ok(c)
}

///|
pub fn parse_http_request(raw : BytesView) -> Result[HttpRequest, HttpError] {
  let hs = find_hs(raw)
  let _ = if hs is None { return Err(MissingHeaderTerminator) } else { () }
  let (he, bs) = hs.unwrap()
  let ls = split_hdrs(raw[0:he], bs - he == 2)
  let _ = if ls.is_empty() || ls[0].is_empty() {
    return Err(InvalidStartLine("empty request start line"))
  }
  let s = ls[0]
  let _ = if s.contains("\r") { return Err(InvalidStartLine(s)) } else { () }
  let sp = s.split_once(" ")
  let _ = if sp is None { return Err(InvalidStartLine(s)) } else { () }
  let (m, r) = sp.unwrap()
  let mth = m.to_owned()
  let r1 = r.trim_start().to_owned()
  let sp2 = r1.split_once(" ")
  let _ = if sp2 is None { return Err(InvalidStartLine(s)) } else { () }
  let (t, v) = sp2.unwrap()
  let target = t.to_owned()
  let ver = v.trim().to_owned()
  let _ = if !valid_fn(mth) ||
    target.is_empty() ||
    !valid_fv(target) ||
    !valid_ver(ver) {
    return Err(InvalidStartLine(s))
  }
  let hdrs = parse_hdrs(ls)
  let _ = if hdrs is Err(e) { return Err(e) } else { () }
  let body = raw[bs:raw.length()].to_owned()
  Ok({ method_name: mth, target, version: ver, headers: hdrs.unwrap(), body, })
}

///|
pub fn HttpResponse::content_type_mime(self : HttpResponse) -> String? {
  let ct = header_value(self.headers, "content-type")
  let _ = if ct is None { return None } else { () }
  let ct = ct.unwrap()
  let m = ct
    .split_once(";")
    .map(fn(p) { p.0.trim().to_owned() })
    .unwrap_or(ct.trim().to_owned())
  let _ = if m.is_empty() { return None } else { () }
  Some(m.to_lower())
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
  hs : Array[(String, String)],
) -> Result[TransferEncodingKind, HttpError] {
  let mut ht = false
  let mut cc = 0
  let mut lc = ""
  for p in hs {
    if p.0.to_lower() == "transfer-encoding" {
      ht = true
      let lv = p.1.to_lower()
      let mut sp = false
      for part in lv.split(",") {
        sp = true
        let t = part.trim().to_owned()
        let _ = if t.is_empty() {
          return Err(
            InvalidHeaderLine("empty token in HTTP Transfer-Encoding: \{p.1}"),
          )
        } else {
          ()
        }
        let _ = if t == "chunked" { cc = cc + 1 } else { () }
        let _ = if cc > 1 {
          return Err(
            InvalidHeaderLine(
              "duplicate chunked token in HTTP Transfer-Encoding",
            ),
          )
        } else {
          ()
        }
        lc = t
      }
      if !sp {
        return Err(InvalidHeaderLine("empty HTTP Transfer-Encoding header"))
      }
    }
  }
  let _ = if !ht { return Ok(NoTe) } else { () }
  if lc == "chunked" {
    Ok(ChunkedTe)
  } else {
    Ok(NonChunkedTe)
  }
}

///|
pub fn HttpResponse::is_chunked(self : HttpResponse) -> Bool {
  parse_te(self.headers) is Ok(ChunkedTe)
}

///|
pub fn HttpRequest::is_chunked(self : HttpRequest) -> Bool {
  parse_te(self.headers) is Ok(ChunkedTe)
}

///|
fn parse_hex(s : String) -> Result[Int32, HttpError] {
  let c = if s.split_once(";") is Some((sz, ext)) {
    let _ = if !valid_fv(ext) { return Err(InvalidChunkSize(s)) } else { () }
    sz.to_owned()
  } else {
    s
  }
  let _ = if c.is_empty() { return Err(InvalidChunkSize(s)) } else { () }
  let mut v = 0
  for ch in c {
    let x = ch.to_int()
    let d = if x >= 48 && x <= 57 {
      x - 48
    } else if x >= 97 && x <= 102 {
      x - 87
    } else if x >= 65 && x <= 70 {
      x - 55
    } else {
      return Err(InvalidChunkSize(s))
    }
    let _ = if v > 0x07ffffff { return Err(InvalidChunkSize(s)) } else { () }
    v = (v << 4) | d
  }
  Ok(v)
}

///|
fn valid_fn(n : StringView) -> Bool {
  n.length() > 0 &&
  n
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
  let o = @buffer.Buffer(capacity=raw.length())
  let n = raw.length()
  let mut p = 0
  while true {
    let _ = if p >= n { return Err(TruncatedChunkBody) } else { () }
    let le = raw[p:n].find(b"\r\n")
    let _ = if le is None { return Err(MissingChunkCrlf) } else { () }
    let le = le.unwrap()
    let sb = raw[p:p + le]
    for bi in 0..<sb.length() {
      let b = sb[bi].to_int()
      let _ = if (b < 32 && b != 9) || b == 127 {
        return Err(InvalidChunkSize(@utf8.decode_lossy(sb)))
      }
    }
    let cs = parse_hex(@utf8.decode_lossy(sb))
    let _ = if cs is Err(e) { return Err(e) } else { () }
    let cs = cs.unwrap()
    p = p + le + 2
    if cs == 0 {
      while true {
        let _ = if n - p < 2 { return Err(TruncatedChunkBody) } else { () }
        if raw[p] == b'\r' && raw[p + 1] == b'\n' {
          let _ = if p + 2 != n {
            return Err(
              InvalidHeaderLine("trailing bytes after chunked body terminator"),
            )
          }
          return Ok(o.to_bytes())
        }
        let rl = raw[p:n].find(b"\r\n")
        let _ = if rl is None { return Err(MissingChunkCrlf) } else { () }
        let rl = rl.unwrap()
        let lb = raw[p:p + rl]
        if lb.find(b"\r") is Some(_) || lb.find(b"\n") is Some(_) {
          return Err(
            InvalidHeaderLine("bare CR/LF inside chunked trailer line"),
          )
        }
        let tl = @utf8.decode_lossy(lb)
        let sp = tl.split_once(":")
        let _ = if sp is None { return Err(InvalidHeaderLine(tl)) } else { () }
        let (k, v) = sp.unwrap()
        if !valid_fn(k) || !valid_fv(v.trim()) {
          return Err(InvalidHeaderLine(tl))
        }
        p = p + rl + 2
      }
    }
    if cs < 0 || n - p < cs {
      return Err(TruncatedChunkBody)
    }
    o.write_bytesview(raw[p:p + cs])
    p = p + cs
    let _ = if n - p < 2 { return Err(TruncatedChunkBody) } else { () }
    let _ = if raw[p] != b'\r' || raw[p + 1] != b'\n' {
      return Err(MissingChunkCrlf)
    } else {
      ()
    }
    p = p + 2
  }
  Ok(o.to_bytes())
}

///|
fn parse_i64(s : String) -> Int64? {
  let _ = if s.is_empty() { return None } else { () }
  let mut a = 0L
  for ch in s {
    let c = ch.to_int()
    let _ = if c < 48 || c > 57 { return None } else { () }
    let d = (c - 48).to_int64()
    let _ = if a > 922337203685477580L || (a == 922337203685477580L && d > 7L) {
      return None
    }
    a = a * 10L + d
  }
  Some(a)
}

///|
fn parse_cl(hs : Array[(String, String)]) -> Result[Int64?, HttpError] {
  let mut f : Int64? = None
  for p in hs {
    if p.0.to_lower() == "content-length" {
      let rv = p.1
      let mut sp = false
      for pv in rv.split(",") {
        sp = true
        let t = pv.trim().to_owned()
        let pr = parse_i64(t)
        let _ = if pr is None {
          return Err(InvalidHeaderLine("invalid HTTP Content-Length: \{rv}"))
        } else {
          ()
        }
        let n = pr.unwrap()
        let _ = if f is Some(prev) && prev != n {
          return Err(
            InvalidHeaderLine(
              "conflicting HTTP Content-Length values: \{prev} vs \{n}",
            ),
          )
        } else {
          ()
        }
        f = Some(n)
      }
      if !sp {
        return Err(InvalidHeaderLine("empty HTTP Content-Length header"))
      }
    }
  }
  Ok(f)
}

///|
fn cl_body(hs : Array[(String, String)], b : Bytes) -> Result[Bytes, HttpError] {
  let c = parse_cl(hs)
  let _ = if c is Err(e) { return Err(e) } else { () }
  let c = c.unwrap()
  let _ = if c is Some(c) && b.length().to_int64() > c {
    return Ok(b[0:c.to_int()].to_owned())
  } else {
    ()
  }
  Ok(b)
}

///|
pub fn extract_entity_body(r : HttpResponse) -> Result[Bytes, HttpError] {
  if r.status_code == 204 ||
    r.status_code == 304 ||
    (r.status_code >= 100 && r.status_code < 200) {
    return Ok(b"")
  }
  match parse_te(r.headers) {
    Err(e) => Err(e)
    Ok(ChunkedTe) => decode_chunked(r.body)
    Ok(NonChunkedTe) => Ok(r.body)
    Ok(NoTe) => cl_body(r.headers, r.body)
  }
}

///|
pub fn extract_request_entity_body(r : HttpRequest) -> Result[Bytes, HttpError] {
  match parse_te(r.headers) {
    Err(e) => Err(e)
    Ok(ChunkedTe) => decode_chunked(r.body)
    Ok(NonChunkedTe) =>
      Err(
        InvalidHeaderLine(
          "non-chunked Transfer-Encoding is invalid in HTTP request",
        ),
      )
    Ok(NoTe) => cl_body(r.headers, r.body)
  }
}
