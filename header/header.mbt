///|
/// Supported WARC format versions: ISO 28500 WARC/1.0 and WARC/1.1 plus the
/// pre-ISO WARC/0.17 draft used by Internet Archive's canonical sample files.
#derive(Eq, Debug)
pub(all) enum WarcVersion {
  Warc0_17
  Warc1_0
  Warc1_1
}

///|
/// Converts a `WarcVersion` into its wire-format line (`WARC/0.17`, `WARC/1.0`, or `WARC/1.1`).
pub fn WarcVersion::to_wire_string(self : WarcVersion) -> String {
  match self {
    Warc0_17 => "WARC/0.17"
    Warc1_0 => "WARC/1.0"
    Warc1_1 => "WARC/1.1"
  }
}

///|
/// Parses a WARC version line (`WARC/0.17`, `WARC/1.0`, or `WARC/1.1`).
pub fn WarcVersion::parse(
  line : StringView,
) -> Result[WarcVersion, HeaderError] {
  let s = line.to_owned()
  if s == "WARC/0.17" {
    Ok(Warc0_17)
  } else if s == "WARC/1.0" {
    Ok(Warc1_0)
  } else if s == "WARC/1.1" {
    Ok(Warc1_1)
  } else {
    Err(InvalidVersion(s))
  }
}

///|
/// ISO 28500 record types plus extensibility for custom types.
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
/// Converts a `WarcType` to its canonical lowercase header value.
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
fn ascii_lower_code(c : Int32) -> Int32 {
  if c >= 65 && c <= 90 {
    c + 32
  } else {
    c
  }
}

///|
fn eq_ignore_ascii_case(a : StringView, b : StringView) -> Bool {
  let len = a.length()
  if len != b.length() {
    return false
  }
  for i in 0..<len {
    if ascii_lower_code(a[i].to_int()) != ascii_lower_code(b[i].to_int()) {
      return false
    }
  }
  true
}

///|
/// Parses a `WARC-Type` value (case-insensitive for standard ISO 28500 types).
pub fn WarcType::parse(val : StringView) -> WarcType {
  let trimmed = val.trim()
  if eq_ignore_ascii_case(trimmed, "warcinfo") {
    WarcInfo
  } else if eq_ignore_ascii_case(trimmed, "response") {
    Response
  } else if eq_ignore_ascii_case(trimmed, "resource") {
    Resource
  } else if eq_ignore_ascii_case(trimmed, "request") {
    Request
  } else if eq_ignore_ascii_case(trimmed, "metadata") {
    Metadata
  } else if eq_ignore_ascii_case(trimmed, "revisit") {
    Revisit
  } else if eq_ignore_ascii_case(trimmed, "conversion") {
    Conversion
  } else if eq_ignore_ascii_case(trimmed, "continuation") {
    Continuation
  } else {
    Extension(trimmed.to_owned())
  }
}

///|
/// Parsed ISO 28500 WARC record header block.
#derive(Eq, Debug)
pub(all) struct WarcHeader {
  version : WarcVersion
  fields : Array[(String, String)]
}

///|
/// Constructs a `WarcHeader` from version and field pairs.
pub fn WarcHeader::new(
  version : WarcVersion,
  fields : Array[(String, String)],
) -> WarcHeader {
  { version, fields, }
}

///|
fn is_warc_token_char(c : Int32) -> Bool {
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
fn is_valid_header_name(name : StringView) -> Bool {
  if name.length() == 0 {
    return false
  }
  for i in 0..<name.length() {
    if !is_warc_token_char(name[i].to_int()) {
      return false
    }
  }
  true
}

///|
/// Parses a raw WARC header block (without the terminating `\r\n\r\n` separator).
/// Supports folded continuation lines starting with space or tab.
pub fn WarcHeader::parse(raw : BytesView) -> Result[WarcHeader, HeaderError] {
  let text = @utf8.decode_lossy(raw)
  let parts : Array[StringView] = []
  for part in text.split("\n") {
    parts.push(part)
  }
  let raw_lines : Array[String] = []
  let num_parts = parts.length()
  for idx in 0..<num_parts {
    let part = parts[idx]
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
  let version = match WarcVersion::parse(raw_lines[0]) {
    Ok(v) => v
    Err(e) => return Err(e)
  }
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
      match line.split_once(":") {
        None => return Err(InvalidHeaderLine(line))
        Some((k, v)) => {
          if !is_valid_header_name(k) {
            return Err(InvalidHeaderLine(line))
          }
          fields.push((k.to_owned(), v.trim().to_owned()))
        }
      }
    }
  }
  Ok({ version, fields, })
}

///|
/// Looks up the first value of header `name` (case-insensitive).
pub fn WarcHeader::get(self : WarcHeader, name : StringView) -> String? {
  for pair in self.fields {
    let clean = sanitize_header_name(pair.0)
    if !clean.is_empty() && eq_ignore_ascii_case(clean, name) {
      return Some(pair.1)
    }
  }
  None
}

///|
/// Returns all values of header `name` (case-insensitive), preserving order.
pub fn WarcHeader::get_all(
  self : WarcHeader,
  name : StringView,
) -> Array[String] {
  let out : Array[String] = []
  for pair in self.fields {
    let clean = sanitize_header_name(pair.0)
    if !clean.is_empty() && eq_ignore_ascii_case(clean, name) {
      out.push(pair.1)
    }
  }
  out
}

///|
/// Returns a new `WarcHeader` with `name` replaced across all matching fields or appended otherwise.
/// Collapses duplicate fields matching `name` (case-insensitive after header-name sanitization).
pub fn WarcHeader::with_field(
  self : WarcHeader,
  name : String,
  value : String,
) -> WarcHeader {
  let clean_name = sanitize_header_name(name)
  if clean_name.is_empty() {
    return { version: self.version, fields: self.fields.copy(), }
  }
  let next : Array[(String, String)] = []
  let mut replaced = false
  for pair in self.fields {
    let pair_clean = sanitize_header_name(pair.0)
    if pair_clean.is_empty() {
      continue
    }
    if eq_ignore_ascii_case(pair_clean, clean_name) {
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
/// Returns a new `WarcHeader` without any field matching `name` (case-insensitive).
pub fn WarcHeader::without_field(
  self : WarcHeader,
  name : StringView,
) -> WarcHeader {
  let clean_name = sanitize_header_name(name)
  if clean_name.is_empty() {
    return { version: self.version, fields: self.fields.copy(), }
  }
  let next : Array[(String, String)] = []
  for pair in self.fields {
    let pair_clean = sanitize_header_name(pair.0)
    if !eq_ignore_ascii_case(pair_clean, clean_name) {
      next.push(pair)
    }
  }
  { version: self.version, fields: next, }
}

///|
/// Parses a strict non-negative base-10 `Int32` integer string with overflow guard.
fn parse_nonneg_int32(raw : String) -> Int32? {
  let s = raw.trim().to_owned()
  if s.is_empty() {
    return None
  }
  let mut acc = 0
  for i in 0..<s.length() {
    let c = s[i].to_int()
    if c < 48 || c > 57 {
      return None
    }
    let digit = c - 48
    if acc > 214748364 || (acc == 214748364 && digit > 7) {
      return None
    }
    acc = acc * 10 + digit
  }
  Some(acc)
}

///|
/// Parses a strict non-negative base-10 `Int64` integer string with overflow guard.
fn parse_nonneg_int64(raw : String) -> Int64? {
  let s = raw.trim().to_owned()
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
/// Returns the parsed `WARC-Type` if present.
pub fn WarcHeader::warc_type(self : WarcHeader) -> WarcType? {
  match self.get("WARC-Type") {
    Some(v) => Some(WarcType::parse(v))
    None => None
  }
}

///|
/// Returns the `WARC-Record-ID` header value if present (trimmed).
pub fn WarcHeader::record_id(self : WarcHeader) -> String? {
  match self.get("WARC-Record-ID") {
    Some(v) => Some(v.trim().to_owned())
    None => None
  }
}

///|
/// Returns the raw `WARC-Date` header value if present.
pub fn WarcHeader::warc_date(self : WarcHeader) -> String? {
  self.get("WARC-Date")
}

///|
/// Strips optional WARC/1.0 angle brackets (`<uri>`) around a URI value.
fn strip_angle_brackets(raw : String) -> String {
  let clean = raw.trim().to_owned()
  if clean.length() >= 2 && clean.has_prefix("<") && clean.has_suffix(">") {
    clean[1:clean.length() - 1].trim().to_owned()
  } else {
    clean
  }
}

///|
/// Parses `Content-Length` strictly as a non-negative `Int64` integer.
/// Rejects duplicate `Content-Length` headers per ISO 28500 §5.1.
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
  let raw = all[0]
  match parse_nonneg_int64(raw) {
    Some(n) => Ok(n)
    None => Err(InvalidContentLength(raw))
  }
}

///|
/// Returns the parsed `Content-Length` (`Int64`) if present and valid.
pub fn WarcHeader::content_length(self : WarcHeader) -> Int64? {
  match self.parse_content_length() {
    Ok(n) => Some(n)
    Err(_) => None
  }
}

///|
/// Returns `WARC-Target-URI` if present, normalizing WARC/1.0 `<uri>` angle brackets when present.
pub fn WarcHeader::target_uri(self : WarcHeader) -> String? {
  match self.get("WARC-Target-URI") {
    Some(v) => Some(strip_angle_brackets(v))
    None => None
  }
}

///|
/// Returns `Content-Type` if present.
pub fn WarcHeader::content_type(self : WarcHeader) -> String? {
  self.get("Content-Type")
}

///|
/// Returns `WARC-Block-Digest` if present.
pub fn WarcHeader::block_digest(self : WarcHeader) -> String? {
  self.get("WARC-Block-Digest")
}

///|
/// Returns `WARC-Payload-Digest` if present.
pub fn WarcHeader::payload_digest(self : WarcHeader) -> String? {
  self.get("WARC-Payload-Digest")
}

///|
/// Returns `WARC-Refers-To` if present (trimmed).
pub fn WarcHeader::refers_to(self : WarcHeader) -> String? {
  match self.get("WARC-Refers-To") {
    Some(v) => Some(v.trim().to_owned())
    None => None
  }
}

///|
/// Returns `WARC-Refers-To-Target-URI` if present, normalizing optional `<uri>` angle brackets.
pub fn WarcHeader::refers_to_target_uri(self : WarcHeader) -> String? {
  match self.get("WARC-Refers-To-Target-URI") {
    Some(v) => Some(strip_angle_brackets(v))
    None => None
  }
}

///|
/// Returns `WARC-Refers-To-Date` if present.
pub fn WarcHeader::refers_to_date(self : WarcHeader) -> String? {
  self.get("WARC-Refers-To-Date")
}

///|
/// Returns all `WARC-Concurrent-To` values (trimmed).
pub fn WarcHeader::concurrent_to(self : WarcHeader) -> Array[String] {
  self.get_all("WARC-Concurrent-To").map(fn(v) { v.trim().to_owned() })
}

///|
/// Returns `WARC-Profile` if present.
pub fn WarcHeader::profile(self : WarcHeader) -> String? {
  self.get("WARC-Profile")
}

///|
/// Returns `WARC-Truncated` if present.
pub fn WarcHeader::truncated(self : WarcHeader) -> String? {
  self.get("WARC-Truncated")
}

///|
/// Returns `WARC-Identified-Payload-Type` if present.
pub fn WarcHeader::identified_payload_type(self : WarcHeader) -> String? {
  self.get("WARC-Identified-Payload-Type")
}

///|
/// Returns parsed `WARC-Segment-Number` if present and valid (non-negative `Int32`).
pub fn WarcHeader::segment_number(self : WarcHeader) -> Int32? {
  match self.get("WARC-Segment-Number") {
    Some(raw) => parse_nonneg_int32(raw)
    None => None
  }
}

///|
/// Returns `WARC-Segment-Origin-ID` if present (trimmed).
pub fn WarcHeader::segment_origin_id(self : WarcHeader) -> String? {
  match self.get("WARC-Segment-Origin-ID") {
    Some(v) => Some(v.trim().to_owned())
    None => None
  }
}

///|
/// Returns parsed `WARC-Segment-Total-Length` if present and valid (non-negative `Int64`).
pub fn WarcHeader::segment_total_length(self : WarcHeader) -> Int64? {
  match self.get("WARC-Segment-Total-Length") {
    Some(raw) => parse_nonneg_int64(raw)
    None => None
  }
}

///|
fn sanitize_header_name(name : StringView) -> String {
  let sb = StringBuilder()
  for ch in name {
    let c = ch.to_int()
    if is_warc_token_char(c) {
      sb.write_char(ch)
    }
  }
  sb.to_string()
}

///|
fn sanitize_header_value(value : String) -> String {
  let sb = StringBuilder()
  for ch in value {
    if ch == '\r' || ch == '\n' || ch.to_int() == 0 {
      sb.write_char(' ')
    } else {
      sb.write_char(ch)
    }
  }
  sb.to_string()
}

///|
/// Serializes the WARC header block including its terminating blank line (`\r\n\r\n`).
/// Strips non-ISO-28500 token characters from field names and sanitizes `\r` / `\n` / NUL
/// inside field values so callers cannot inject raw frame breaks or invalid field tokens.
pub fn WarcHeader::serialize(self : WarcHeader) -> Bytes {
  let sb = StringBuilder()
  sb.write_string(self.version.to_wire_string())
  sb.write_string("\r\n")
  for pair in self.fields {
    let k = sanitize_header_name(pair.0)
    if k.is_empty() {
      continue
    }
    sb.write_string(k)
    sb.write_string(": ")
    sb.write_string(sanitize_header_value(pair.1))
    sb.write_string("\r\n")
  }
  sb.write_string("\r\n")
  let text = sb.to_string()
  let buf = @buffer.Buffer(capacity=text.length() * 2)
  buf.write_string_utf8(text)
  buf.to_bytes()
}
