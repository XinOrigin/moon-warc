///|
/// Options controlling JSONL export and textual body extraction.
#derive(Eq, Debug)
pub(all) struct JsonlOptions {
  include_body_text : Bool
  max_body_chars : Int32
}

///|
/// Default JSONL export options (`include_body_text: true`, `max_body_chars: 4096`).
pub fn JsonlOptions::default() -> JsonlOptions {
  { include_body_text: true, max_body_chars: 4096, }
}

///|
fn sanitize_cdx_field(s : String) -> String {
  if s.is_empty() {
    return "-"
  }
  let mut needs_escape = false
  for i in 0..<s.length() {
    let c = s[i].to_int()
    if c == 32 || c == 9 || c == 13 || c == 10 {
      needs_escape = true
      break
    }
  }
  if !needs_escape {
    return s
  }
  let sb = StringBuilder()
  for ch in s {
    if ch == ' ' {
      sb.write_string("%20")
    } else if ch == '\t' {
      sb.write_string("%09")
    } else if ch == '\r' {
      sb.write_string("%0D")
    } else if ch == '\n' {
      sb.write_string("%0A")
    } else {
      sb.write_char(ch)
    }
  }
  sb.to_string()
}

///|
fn find_http_header_split(raw : BytesView) -> (Int32, Int32)? {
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
fn ascii_lower_byte(b : Byte) -> Byte {
  let v = b.to_int()
  if v >= 65 && v <= 90 {
    (v + 32).to_byte()
  } else {
    b
  }
}

///|
fn header_may_have_location(hdr : BytesView) -> Bool {
  let len = hdr.length()
  if len < 8 {
    return false
  }
  let limit = len - 8
  for i in 0..<=limit {
    if ascii_lower_byte(hdr[i]) == b'l' &&
      ascii_lower_byte(hdr[i + 1]) == b'o' &&
      ascii_lower_byte(hdr[i + 2]) == b'c' &&
      ascii_lower_byte(hdr[i + 3]) == b'a' &&
      ascii_lower_byte(hdr[i + 4]) == b't' &&
      ascii_lower_byte(hdr[i + 5]) == b'i' &&
      ascii_lower_byte(hdr[i + 6]) == b'o' &&
      ascii_lower_byte(hdr[i + 7]) == b'n' {
      return true
    }
  }
  false
}

///|
fn extract_response_location(payload : BytesView) -> String? {
  let (header_end, body_start) = match find_http_header_split(payload) {
    Some(pair) => pair
    None => return None
  }
  if !header_may_have_location(payload[0:header_end]) {
    return None
  }
  match @http_payload.parse_http_response(payload[0:body_start]) {
    Ok(resp) => resp.location()
    Err(_) => None
  }
}

///|
fn cdx_redirect_key(e : @cdxj.CdxjEntry) -> String {
  let sb = StringBuilder()
  sb.write_string(e.surt)
  sb.write_string("\u0000")
  sb.write_string(e.timestamp)
  sb.write_string("\u0000")
  sb.write_string(e.offset.to_string())
  sb.write_string("\u0000")
  sb.write_string(e.length.to_string())
  sb.write_string("\u0000")
  sb.write_string(e.url)
  sb.write_string("\u0000")
  match e.status {
    Some(st) => sb.write_string(st.to_string())
    None => ()
  }
  sb.write_string("\u0000")
  match e.mime {
    Some(m) => sb.write_string(m)
    None => ()
  }
  sb.write_string("\u0000")
  match e.digest {
    Some(d) => sb.write_string(d)
    None => ()
  }
  sb.to_string()
}

///|
/// Exports records in classic 11-column space-delimited CDX format
/// (`N b a m s k r M S V g`: SURT, timestamp, URL, MIME, status, digest, redirect, -, length, offset, filename),
/// sorted lexicographically identically to `CdxjIndex`.
pub fn export_cdx11(
  records : Array[@codec.WarcRecord],
  filename~ : String = "archive.warc",
  include_header~ : Bool = true,
) -> String {
  let entries : Array[@cdxj.CdxjEntry] = []
  let redirects : Map[String, String] = Map([])
  for rec in records {
    match @cdxj.from_record(rec, filename~) {
      Some(entry) => {
        entries.push(entry)
        if entry.warc_type == "response" && entry.status is Some(_) {
          match extract_response_location(rec.payload) {
            Some(loc) => redirects[cdx_redirect_key(entry)] = loc
            None => ()
          }
        }
      }
      None => ()
    }
  }
  let index = @cdxj.CdxjIndex::from_entries(entries)
  let out = StringBuilder()
  let mut has_line = false
  if include_header {
    out.write_string(" CDX N b a m s k r M S V g")
    has_line = true
  }
  let file_s = sanitize_cdx_field(filename)
  let no_redirects = redirects.is_empty()
  for i in 0..<index.length() {
    let e = match index.get(i) {
      Some(v) => v
      None => continue
    }
    if has_line {
      out.write_char('\n')
    } else {
      has_line = true
    }
    out.write_string(sanitize_cdx_field(e.surt))
    out.write_char(' ')
    out.write_string(e.timestamp)
    out.write_char(' ')
    out.write_string(sanitize_cdx_field(e.url))
    out.write_char(' ')
    match e.mime {
      Some(m) => out.write_string(sanitize_cdx_field(m))
      None => out.write_char('-')
    }
    out.write_char(' ')
    match e.status {
      Some(st) => out.write_string(st.to_string())
      None => out.write_char('-')
    }
    out.write_char(' ')
    match e.digest {
      Some(d) => out.write_string(sanitize_cdx_field(d))
      None => out.write_char('-')
    }
    out.write_char(' ')
    if no_redirects || e.warc_type != "response" || e.status is None {
      out.write_char('-')
    } else {
      match redirects.get(cdx_redirect_key(e)) {
        Some(loc) => out.write_string(sanitize_cdx_field(loc))
        None => out.write_char('-')
      }
    }
    out.write_string(" - ")
    out.write_string(e.length.to_string())
    out.write_char(' ')
    out.write_string(e.offset.to_string())
    out.write_char(' ')
    out.write_string(file_s)
  }
  out.to_string()
}

///|
fn hex_nibble(n : Int32) -> Char {
  let v = n & 0x0f
  if v < 10 {
    (48 + v).to_char().unwrap()
  } else {
    (97 + v - 10).to_char().unwrap()
  }
}

///|
fn write_json_escaped(sb : StringBuilder, s : String) -> Unit {
  sb.write_char('"')
  for ch in s {
    let code = ch.to_int()
    if ch == '"' {
      sb.write_string("\\\"")
    } else if ch == '\\' {
      sb.write_string("\\\\")
    } else if code == 8 {
      sb.write_string("\\b")
    } else if code == 12 {
      sb.write_string("\\f")
    } else if code == 10 {
      sb.write_string("\\n")
    } else if code == 13 {
      sb.write_string("\\r")
    } else if code == 9 {
      sb.write_string("\\t")
    } else if code >= 0 && code < 32 {
      sb.write_string("\\u00")
      sb.write_char(hex_nibble((code >> 4) & 0x0f))
      sb.write_char(hex_nibble(code & 0x0f))
    } else {
      sb.write_char(ch)
    }
  }
  sb.write_char('"')
}

///|
fn write_json_str_field(
  sb : StringBuilder,
  first : Bool,
  key : String,
  val : String,
) -> Bool {
  if !first {
    sb.write_char(',')
  }
  write_json_escaped(sb, key)
  sb.write_char(':')
  write_json_escaped(sb, val)
  false
}

///|
fn write_json_int_field(
  sb : StringBuilder,
  first : Bool,
  key : String,
  val : Int32,
) -> Bool {
  if !first {
    sb.write_char(',')
  }
  write_json_escaped(sb, key)
  sb.write_char(':')
  sb.write_string(val.to_string())
  false
}

///|
fn write_json_int64_field(
  sb : StringBuilder,
  first : Bool,
  key : String,
  val : Int64,
) -> Bool {
  if !first {
    sb.write_char(',')
  }
  write_json_escaped(sb, key)
  sb.write_char(':')
  sb.write_string(val.to_string())
  false
}

///|
fn is_textual_mime(mime : String) -> Bool {
  mime.has_prefix("text/") ||
  mime == "application/json" ||
  mime == "application/xml" ||
  mime == "application/warc-fields" ||
  mime == "application/xhtml+xml" ||
  mime.has_suffix("+json") ||
  mime.has_suffix("+xml")
}

///|
fn try_decode_utf8(raw : BytesView) -> String? {
  let decoded = @utf8.decode(raw) catch { _ => return None }
  Some(decoded)
}

///|
fn truncate_chars(s : String, max_chars : Int32) -> String {
  if max_chars <= 0 {
    return ""
  }
  if s.length() <= max_chars {
    return s
  }
  let sb = StringBuilder()
  let mut count = 0
  for ch in s {
    if count >= max_chars {
      break
    }
    sb.write_char(ch)
    count = count + 1
  }
  sb.to_string()
}

///|
fn parse_http_response_headers(
  payload : BytesView,
) -> (@http_payload.HttpResponse, Int32)? {
  match find_http_header_split(payload) {
    None => None
    Some((_, body_start)) =>
      match @http_payload.parse_http_response(payload[0:body_start]) {
        Ok(resp) => Some((resp, body_start))
        Err(_) => None
      }
  }
}

///|
fn extract_jsonl_payload_info(
  rec : @codec.WarcRecord,
  include_body_text : Bool,
  max_chars : Int32,
) -> (String?, Int32?, String?) {
  let warc_mime = match rec.header.content_type() {
    Some(ct) => strip_mime_params(ct)
    None => None
  }
  let want_text = include_body_text && max_chars > 0
  match rec.header.warc_type() {
    Some(@header.Response) =>
      match parse_http_response_headers(rec.payload) {
        Some((resp, body_start)) => {
          let mime_opt = match resp.content_type_mime() {
            Some(m) => Some(m)
            None => warc_mime
          }
          let text_opt = if want_text {
            match mime_opt {
              Some(m) if is_textual_mime(m) => {
                let raw_body = rec.payload[body_start:rec.payload.length()]
                let body_view : BytesView? = if resp.is_chunked() {
                  match @http_payload.decode_chunked(raw_body) {
                    Ok(ent) => Some(ent[:])
                    Err(_) => None
                  }
                } else {
                  Some(raw_body)
                }
                match body_view {
                  Some(b) =>
                    match try_decode_utf8(b) {
                      Some(text) => Some(truncate_chars(text, max_chars))
                      None => None
                    }
                  None => None
                }
              }
              _ => None
            }
          } else {
            None
          }
          (mime_opt, Some(resp.status_code), text_opt)
        }
        None => (warc_mime, None, None)
      }
    Some(@header.Revisit) =>
      match parse_http_response_headers(rec.payload) {
        Some((resp, _)) => {
          let mime_opt = match resp.content_type_mime() {
            Some(m) => Some(m)
            None => warc_mime
          }
          (mime_opt, Some(resp.status_code), None)
        }
        None => (warc_mime, None, None)
      }
    Some(@header.Continuation) => (warc_mime, None, None)
    _ => {
      let text_opt = if want_text {
        match warc_mime {
          Some(m) if is_textual_mime(m) =>
            match try_decode_utf8(rec.payload) {
              Some(text) => Some(truncate_chars(text, max_chars))
              None => None
            }
          _ => None
        }
      } else {
        None
      }
      (warc_mime, None, text_opt)
    }
  }
}

///|
/// Exports WARC records as newline-delimited RFC 8259 JSON Lines (JSONL),
/// including structured headers, optional SURT/status/MIME/digests, and decoded UTF-8 body text
/// for archival search and LLM corpus pipelines.
pub fn export_jsonl(
  records : Array[@codec.WarcRecord],
  options~ : JsonlOptions = JsonlOptions::default(),
) -> String {
  let sb = StringBuilder()
  for idx in 0..<records.length() {
    if idx > 0 {
      sb.write_char('\n')
    }
    let rec = records[idx]
    let hdr = rec.header
    let mut first = true
    sb.write_char('{')
    first = write_json_str_field(
      sb,
      first,
      "record_id",
      hdr.record_id().unwrap_or(""),
    )
    let wt_str = match hdr.warc_type() {
      Some(wt) => wt.to_wire_string()
      None => ""
    }
    first = write_json_str_field(sb, first, "warc_type", wt_str)
    first = write_json_str_field(
      sb,
      first,
      "date",
      hdr.warc_date().unwrap_or(""),
    )
    first = write_json_int64_field(sb, first, "offset", rec.offset)
    first = write_json_int64_field(sb, first, "length", rec.record_length)
    first = write_json_int_field(
      sb,
      first,
      "payload_length",
      rec.payload.length(),
    )
    match hdr.target_uri() {
      Some(u) => {
        first = write_json_str_field(sb, first, "target_uri", u)
        match @surt.to_surt(u) {
          Ok(s) => first = write_json_str_field(sb, first, "surt", s)
          Err(_) => ()
        }
      }
      None => ()
    }
    let (mime_opt, status_opt, text_opt) = extract_jsonl_payload_info(
      rec,
      options.include_body_text,
      options.max_body_chars,
    )
    match mime_opt {
      Some(m) => first = write_json_str_field(sb, first, "mime", m)
      None => ()
    }
    match status_opt {
      Some(st) => first = write_json_int_field(sb, first, "status", st)
      None => ()
    }
    match hdr.block_digest() {
      Some(bd) => first = write_json_str_field(sb, first, "block_digest", bd)
      None => ()
    }
    match hdr.payload_digest() {
      Some(pd) => first = write_json_str_field(sb, first, "payload_digest", pd)
      None => ()
    }
    match text_opt {
      Some(text) => first = write_json_str_field(sb, first, "text", text)
      None => ()
    }
    ignore(first)
    sb.write_char('}')
  }
  sb.to_string()
}
