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
fn eq_ci(a : StringView, b : StringView) -> Bool {
  a.length() == b.length() && a.to_lower() == b.to_lower()
}

///|
pub fn WarcType::parse(val : StringView) -> WarcType {
  let trimmed = val.trim()
  match trimmed.to_lower() {
    "warcinfo" => WarcInfo
    "response" => Response
    "resource" => Resource
    "request" => Request
    "metadata" => Metadata
    "revisit" => Revisit
    "conversion" => Conversion
    "continuation" => Continuation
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
  name.length() > 0 && name.to_array().all(fn(ch) { is_tchar(ch.to_int()) })
}

///|
pub fn WarcHeader::parse(raw : BytesView) -> Result[WarcHeader, HeaderError] {
  let text = @utf8.decode_lossy(raw)
  let parts : Array[StringView] = text.split("\n").collect()
  let raw_lines : Array[String] = []
  let num_parts = parts.length()
  for idx, part in parts {
    let line = if idx + 1 < num_parts {
      match part.strip_suffix("\r") {
        Some(s) => s.to_owned()
        None =>
          return Err(
            InvalidHeaderLine("bare LF without preceding CR in WARC header"),
          )
      }
    } else {
      part.to_owned()
    }
    if line.contains("\r") {
      return Err(InvalidHeaderLine("bare CR inside WARC header line"))
    }
    if line.contains("\u0000") {
      return Err(InvalidHeaderLine("NUL byte inside WARC header line"))
    }
    raw_lines.push(line)
  }
  if raw_lines.is_empty() || raw_lines[0].is_empty() {
    return Err(InvalidVersion("empty WARC header"))
  }
  let version = WarcVersion::parse(raw_lines[0])
  let _ = if version is Err(e) { return Err(e) } else { () }
  let version = version.unwrap()
  let fields : Array[(String, String)] = []
  for i in 1..<raw_lines.length() {
    let line = raw_lines[i]
    if line.is_empty() {
      return Err(InvalidHeaderLine("empty line inside WARC header block"))
    }
    let first_ch = line[0].to_int()
    if first_ch == 32 || first_ch == 9 {
      if fields.is_empty() {
        return Err(InvalidHeaderLine(line))
      }
      let last_idx = fields.length() - 1
      let (k, v) = fields[last_idx]
      let cont = line.trim().to_owned()
      let merged = if v.is_empty() {
        cont
      } else if cont.is_empty() {
        v
      } else {
        v + " " + cont
      }
      fields[last_idx] = (k, merged)
    } else {
      let sp = line.split_once(":")
      let _ = if sp is None { return Err(InvalidHeaderLine(line)) } else { () }
      let (k, v) = sp.unwrap()
      if !valid_hname(k) {
        return Err(InvalidHeaderLine(line))
      }
      fields.push((k.to_owned(), v.trim().to_owned()))
    }
  }
  Ok({ version, fields, })
}

///|
pub fn WarcHeader::get(self : WarcHeader, name : StringView) -> String? {
  for pair in self.fields {
    let clean = san_name(pair.0)
    if !clean.is_empty() && eq_ci(clean, name) {
      return Some(pair.1)
    }
  }
  None
}

///|
pub fn WarcHeader::get_all(
  self : WarcHeader,
  name : StringView,
) -> Array[String] {
  self.fields.filter_map(fn(pair) {
    let clean = san_name(pair.0)
    if !clean.is_empty() && eq_ci(clean, name) {
      Some(pair.1)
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
  let clean_name = san_name(name)
  if clean_name.is_empty() {
    return { version: self.version, fields: self.fields.copy(), }
  }
  let next : Array[(String, String)] = []
  let mut replaced = false
  for pair in self.fields {
    let pair_clean = san_name(pair.0)
    let _ = if pair_clean.is_empty() { continue } else { () }
    if eq_ci(pair_clean, clean_name) {
      if !replaced {
        next.push((clean_name, value))
        replaced = true
      }
    } else {
      next.push(pair)
    }
  }
  if !replaced {
    next.push((clean_name, value))
  }
  { version: self.version, fields: next, }
}

///|
pub fn WarcHeader::without_field(
  self : WarcHeader,
  name : StringView,
) -> WarcHeader {
  let clean_name = san_name(name)
  if clean_name.is_empty() {
    return { version: self.version, fields: self.fields.copy(), }
  }
  let next = self.fields.filter(fn(pair) {
    !eq_ci(san_name(pair.0), clean_name)
  })
  { version: self.version, fields: next, }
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
fn parse_i32(raw : String) -> Int32? {
  parse_i64(raw).bind(fn(n) {
    if n <= 2147483647L {
      Some(n.to_int())
    } else {
      None
    }
  })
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
fn strip_angle(raw : String) -> String {
  let clean = raw.trim().to_owned()
  if clean.length() >= 2 && clean.has_prefix("<") && clean.has_suffix(">") {
    clean[1:clean.length() - 1].trim().to_owned()
  } else {
    clean
  }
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
  self.get("WARC-Segment-Number").bind(fn(raw) { parse_i32(raw) })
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
fn san_name(name : StringView) -> String {
  let sb = StringBuilder()
  for ch in name {
    if is_tchar(ch.to_int()) {
      sb.write_char(ch)
    }
  }
  sb.to_string()
}

///|
fn san_val(value : String) -> String {
  value
  .replace_all(old="\r", new=" ")
  .replace_all(old="\n", new=" ")
  .replace_all(old="\u0000", new=" ")
}

///|
pub fn WarcHeader::serialize(self : WarcHeader) -> Bytes {
  let sb = StringBuilder()
  sb.write_string(self.version.to_wire_string())
  sb.write_string("\r\n")
  for pair in self.fields {
    let k = san_name(pair.0)
    let _ = if k.is_empty() { continue } else { () }
    sb.write_string(k + ": " + san_val(pair.1) + "\r\n")
  }
  sb.write_string("\r\n")
  let text = sb.to_string()
  let buf = @buffer.Buffer(capacity=text.length() * 2)
  buf.write_string_utf8(text)
  buf.to_bytes()
}
