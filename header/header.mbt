///|
#derive(Eq, Debug)
pub(all) enum WarcVersion {
  Warc0_17
  Warc1_0
  Warc1_1
}

///|
pub fn WarcVersion::to_wire_string(self : WarcVersion) -> String {
  match self {
    Warc0_17 => "WARC/0.17"
    Warc1_0 => "WARC/1.0"
    Warc1_1 => "WARC/1.1"
  }
}

///|
pub fn WarcVersion::parse(
  line : StringView,
) -> Result[WarcVersion, HeaderError] {
  match line {
    "WARC/0.17" => Ok(Warc0_17)
    "WARC/1.0" => Ok(Warc1_0)
    "WARC/1.1" => Ok(Warc1_1)
    _ => Err(InvalidVersion(line.to_owned()))
  }
}

///|
#derive(Eq, Debug)
pub(all) enum WarcType {
  WarcInfo
  Response
  Resource
  Request
  Metadata
  Revisit
  Conversion
  Continuation
  Extension(String)
}

///|
pub fn WarcType::to_wire_string(self : WarcType) -> String {
  match self {
    WarcInfo => "warcinfo"
    Response => "response"
    Resource => "resource"
    Request => "request"
    Metadata => "metadata"
    Revisit => "revisit"
    Conversion => "conversion"
    Continuation => "continuation"
    Extension(name) => name
  }
}

///|
/// Compare ASCII tokens (field names and standard WARC types). Reject
/// non-ASCII on either side, even when the two strings are identical.
fn eq_ci(a : StringView, b : StringView) -> Bool {
  if a.length() != b.length() {
    return false
  }
  for i in 0..<a.length() {
    let x = a[i].to_int()
    let y = b[i].to_int()
    if (x | y) >= 128 {
      return false
    }
    if x != y {
      // Only letters may differ by the ASCII case bit.
      let lower = x | 0x20
      if lower < 97 || lower > 122 || lower != (y | 0x20) {
        return false
      }
    }
  }
  true
}

///|
pub fn WarcType::parse(val : StringView) -> WarcType {
  let trimmed = val.trim()
  match trimmed {
    s if eq_ci(s, "warcinfo") => WarcInfo
    s if eq_ci(s, "response") => Response
    s if eq_ci(s, "resource") => Resource
    s if eq_ci(s, "request") => Request
    s if eq_ci(s, "metadata") => Metadata
    s if eq_ci(s, "revisit") => Revisit
    s if eq_ci(s, "conversion") => Conversion
    s if eq_ci(s, "continuation") => Continuation
    _ => Extension(trimmed.to_owned())
  }
}

///|
#derive(Eq, Debug)
pub(all) struct WarcHeader {
  version : WarcVersion
  fields : Array[(String, String)]
}

///|
pub fn WarcHeader::new(
  version : WarcVersion,
  fields : Array[(String, String)],
) -> WarcHeader {
  { version, fields, }
}

///|
fn is_tchar(c : Int32) -> Bool {
  (c >= 48 && c <= 57) ||
  (c >= 65 && c <= 90) ||
  (c >= 97 && c <= 122) ||
  "!#$%&'*+-.^_`|~".contains_char(c.to_char().unwrap())
}

///|
fn valid_hname(name : StringView) -> Bool {
  if name.length() == 0 {
    return false
  }
  for ch in name {
    guard is_tchar(ch.to_int()) else { return false }
  }
  true
}

///|
pub fn WarcHeader::parse(raw : BytesView) -> Result[WarcHeader, HeaderError] {
  let t = @utf8.decode_lossy(raw)
  let ps : Array[StringView] = t.split("\n").collect()
  let ls : Array[String] = []
  let np = ps.length()
  for i, p in ps {
    let l = if i + 1 < np {
      match p.strip_suffix("\r") {
        Some(s) => s.to_owned()
        None =>
          return Err(
            InvalidHeaderLine("bare LF without preceding CR in WARC header"),
          )
      }
    } else {
      p.to_owned()
    }
    if l.contains("\r") {
      return Err(InvalidHeaderLine("bare CR inside WARC header line"))
    }
    if l.contains("\u0000") {
      return Err(InvalidHeaderLine("NUL byte inside WARC header line"))
    }
    ls.push(l)
  }
  if ls.is_empty() || ls[0].is_empty() {
    return Err(InvalidVersion("empty WARC header"))
  }
  let ver = WarcVersion::parse(ls[0])
  let _ = if ver is Err(e) { return Err(e) } else { () }
  let ver = ver.unwrap()
  let fs : Array[(String, String)] = []
  for i in 1..<ls.length() {
    let l = ls[i]
    if l.is_empty() {
      return Err(InvalidHeaderLine("empty line inside WARC header block"))
    }
    let fc = l[0].to_int()
    if fc == 32 || fc == 9 {
      let _ = if fs.is_empty() { return Err(InvalidHeaderLine(l)) } else { () }
      let li = fs.length() - 1
      let (k, v) = fs[li]
      let c = l.trim().to_owned()
      let m = if v.is_empty() {
        c
      } else if c.is_empty() {
        v
      } else {
        v + " " + c
      }
      fs[li] = (k, m)
    } else {
      let sp = l.split_once(":")
      let _ = if sp is None { return Err(InvalidHeaderLine(l)) } else { () }
      let (k, v) = sp.unwrap()
      let _ = if !valid_hname(k) {
        return Err(InvalidHeaderLine(l))
      } else {
        ()
      }
      fs.push((k.to_owned(), v.trim().to_owned()))
    }
  }
  Ok({ version: ver, fields: fs, })
}

///|
fn name_matches(raw : String, name : StringView) -> Bool {
  if valid_hname(raw) {
    eq_ci(raw, name)
  } else {
    let c = san_name(raw)
    !c.is_empty() && eq_ci(c, name)
  }
}

///|
pub fn WarcHeader::get(self : WarcHeader, name : StringView) -> String? {
  for p in self.fields {
    if name_matches(p.0, name) {
      return Some(p.1)
    }
  }
  None
}

///|
pub fn WarcHeader::get_all(
  self : WarcHeader,
  name : StringView,
) -> Array[String] {
  self.fields.filter_map(fn(p) {
    if name_matches(p.0, name) {
      Some(p.1)
    } else {
      None
    }
  })
}

///|
pub fn WarcHeader::with_field(
  self : WarcHeader,
  name : String,
  value : String,
) -> WarcHeader {
  let cn = san_name(name)
  if cn.is_empty() {
    return { version: self.version, fields: self.fields.copy(), }
  }
  let ns : Array[(String, String)] = []
  let mut rp = false
  for p in self.fields {
    let pc = san_name(p.0)
    let _ = if pc.is_empty() { continue } else { () }
    let _ = if eq_ci(pc, cn) && !rp { ns.push((cn, value)) } else { () }
    let _ = if eq_ci(pc, cn) { rp = true } else { ns.push(p) }
  }
  let _ = if !rp { ns.push((cn, value)) } else { () }
  { version: self.version, fields: ns, }
}

///|
pub fn WarcHeader::without_field(
  self : WarcHeader,
  name : StringView,
) -> WarcHeader {
  let cn = san_name(name)
  if cn.is_empty() {
    return { version: self.version, fields: self.fields.copy(), }
  }
  let ns = self.fields.filter(fn(p) { !eq_ci(san_name(p.0), cn) })
  { version: self.version, fields: ns, }
}

///|
fn parse_i64(raw : String) -> Int64? {
  let s = raw.trim().to_owned()
  let _ = if s.is_empty() { return None } else { () }
  let mut acc = 0L
  for ch in s {
    let c = ch.to_int()
    let _ = if c < 48 || c > 57 { return None } else { () }
    let digit = (c - 48).to_int64()
    if acc > 922337203685477580L || (acc == 922337203685477580L && digit > 7L) {
      return None
    }
    acc = acc * 10L + digit
  }
  Some(acc)
}

///|
pub fn WarcHeader::warc_type(self : WarcHeader) -> WarcType? {
  self.get("WARC-Type").map(fn(v) { WarcType::parse(v) })
}

///|
pub fn WarcHeader::record_id(self : WarcHeader) -> String? {
  self.get("WARC-Record-ID").map(fn(v) { v.trim().to_owned() })
}

///|
pub fn WarcHeader::warc_date(self : WarcHeader) -> String? {
  self.get("WARC-Date")
}

///|
fn strip_angle(r : String) -> String {
  let c = r.trim().to_owned()
  let _ = if c.length() >= 2 && c.has_prefix("<") && c.has_suffix(">") {
    return c[1:c.length() - 1].trim().to_owned()
  } else {
    ()
  }
  c
}

///|
pub fn WarcHeader::parse_content_length(
  self : WarcHeader,
) -> Result[Int64, HeaderError] {
  let all = self.get_all("Content-Length")
  if all.is_empty() {
    return Err(MissingRequiredHeader("Content-Length"))
  }
  if all.length() > 1 {
    return Err(InvalidContentLength("duplicate Content-Length header"))
  }
  match parse_i64(all[0]) {
    Some(n) => Ok(n)
    None => Err(InvalidContentLength(all[0]))
  }
}

///|
pub fn WarcHeader::content_length(self : WarcHeader) -> Int64? {
  self.parse_content_length().to_option()
}

///|
pub fn WarcHeader::target_uri(self : WarcHeader) -> String? {
  self.get("WARC-Target-URI").map(fn(v) { strip_angle(v) })
}

///|
pub fn WarcHeader::content_type(self : WarcHeader) -> String? {
  self.get("Content-Type")
}

///|
pub fn WarcHeader::block_digest(self : WarcHeader) -> String? {
  self.get("WARC-Block-Digest")
}

///|
pub fn WarcHeader::payload_digest(self : WarcHeader) -> String? {
  self.get("WARC-Payload-Digest")
}

///|
pub fn WarcHeader::refers_to(self : WarcHeader) -> String? {
  self.get("WARC-Refers-To").map(fn(v) { v.trim().to_owned() })
}

///|
pub fn WarcHeader::refers_to_target_uri(self : WarcHeader) -> String? {
  self.get("WARC-Refers-To-Target-URI").map(fn(v) { strip_angle(v) })
}

///|
pub fn WarcHeader::refers_to_date(self : WarcHeader) -> String? {
  self.get("WARC-Refers-To-Date")
}

///|
pub fn WarcHeader::concurrent_to(self : WarcHeader) -> Array[String] {
  self.get_all("WARC-Concurrent-To").map(fn(v) { v.trim().to_owned() })
}

///|
pub fn WarcHeader::profile(self : WarcHeader) -> String? {
  self.get("WARC-Profile")
}

///|
pub fn WarcHeader::truncated(self : WarcHeader) -> String? {
  self.get("WARC-Truncated")
}

///|
pub fn WarcHeader::identified_payload_type(self : WarcHeader) -> String? {
  self.get("WARC-Identified-Payload-Type")
}

///|
pub fn WarcHeader::segment_number(self : WarcHeader) -> Int32? {
  self
  .get("WARC-Segment-Number")
  .bind(fn(raw) {
    parse_i64(raw).bind(fn(n) {
      if n <= 2147483647L {
        Some(n.to_int())
      } else {
        None
      }
    })
  })
}

///|
pub fn WarcHeader::segment_origin_id(self : WarcHeader) -> String? {
  self.get("WARC-Segment-Origin-ID").map(fn(v) { v.trim().to_owned() })
}

///|
pub fn WarcHeader::segment_total_length(self : WarcHeader) -> Int64? {
  self.get("WARC-Segment-Total-Length").bind(fn(raw) { parse_i64(raw) })
}

///|
fn san_name(n : StringView) -> String {
  let b = StringBuilder()
  for ch in n {
    let _ = if is_tchar(ch.to_int()) { b.write_char(ch) } else { () }
  }
  b.to_string()
}

///|
pub fn WarcHeader::serialize(self : WarcHeader) -> Bytes {
  let sb = StringBuilder()
  sb.write_string(self.version.to_wire_string())
  sb.write_string("\r\n")
  for p in self.fields {
    let k = san_name(p.0)
    let _ = if k.is_empty() { continue } else { () }
    let v = p.1
      .replace_all(old="\r", new=" ")
      .replace_all(old="\n", new=" ")
      .replace_all(old="\u0000", new=" ")
    sb.write_string(k + ": " + v + "\r\n")
  }
  sb.write_string("\r\n")
  let text = sb.to_string()
  let buf = @buffer.Buffer(capacity=text.length() * 2)
  buf.write_string_utf8(text)
  buf.to_bytes()
}
