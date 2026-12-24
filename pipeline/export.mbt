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
fn hex_upper_nibble(n : Int32) -> Char {
  let v = n & 0x0f
  if v < 10 {
    (48 + v).to_char().unwrap()
  } else {
    (55 + v).to_char().unwrap()
  }
}

///|
fn sanitize_cdx_field(s : String) -> String {
  if s.is_empty() {
    return "-"
  }
  let mut needs_escape = false
  for i in 0..<s.length() {
    let c = s[i].to_int()
    if c <= 32 || c == 127 {
      needs_escape = true
      break
    }
  }
  if !needs_escape {
    return s
  }
  let sb = StringBuilder()
  for ch in s {
    let c = ch.to_int()
    if c <= 32 || c == 127 {
      sb.write_char('%')
      sb.write_char(hex_upper_nibble((c >> 4) & 0x0f))
      sb.write_char(hex_upper_nibble(c & 0x0f))
    } else {
      sb.write_char(ch)
    }
  }
  sb.to_string()
}

///|
fn cdx11_digest_value(d : String) -> String {
  match d.rev_split_once(":") {
    Some((_, hex)) => hex.to_owned()
    None => d
  }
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
fn starts_with_http_prefix_view(raw : BytesView) -> Bool {
  raw.length() >= 5 &&
  raw[0] == b'H' &&
  raw[1] == b'T' &&
  raw[2] == b'T' &&
  raw[3] == b'P' &&
  raw[4] == b'/'
}

///|
fn parse_http_response_headers(
  payload : BytesView,
) -> (@http_payload.HttpResponse, Int32, Int32)? {
  let mut offset = 0
  let mut skips = 0
  while offset < payload.length() {
    let slice = payload[offset:payload.length()]
    let (_, body_start) = match find_http_header_split(slice) {
      Some(pair) => pair
      None => return None
    }
    let resp = match @http_payload.parse_http_response(slice[0:body_start]) {
      Ok(r) => r
      Err(_) => return None
    }
    let next_offset = offset + body_start
    if resp.status_code >= 100 &&
      resp.status_code <= 199 &&
      resp.status_code != 101 &&
      skips < 8 &&
      starts_with_http_prefix_view(payload[next_offset:payload.length()]) {
      offset = next_offset
      skips = skips + 1
      continue
    }
    return Some((resp, offset, next_offset))
  }
  None
}

///|
fn extract_response_location(payload : BytesView) -> String? {
  match parse_http_response_headers(payload) {
    Some((resp, _, _)) => resp.location()
    None => None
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
/// (`N b a m s k r M S V g`: SURT, timestamp, URL, MIME, status, base32 digest without
/// algorithm prefix, redirect, -, length, offset, filename), sorted lexicographically
/// identically to `CdxjIndex`.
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
      Some(d) => out.write_string(sanitize_cdx_field(cdx11_digest_value(d)))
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
const MAX_JSONL_BODY_DECODE_BYTES : Int32 = 16777216

///|
priv enum JsonlContentEncoding {
  NoEncoding
  SingleGzip
  UnsupportedEncoding
}

///|
fn classify_jsonl_content_encoding(
  headers : Array[(String, String)],
) -> JsonlContentEncoding {
  let encodings : Array[String] = []
  for pair in headers {
    if pair.0.trim().to_owned().to_lower() == "content-encoding" {
      for part in pair.1.split(",") {
        let tok = part.trim().to_owned().to_lower()
        if !tok.is_empty() && tok != "identity" {
          encodings.push(tok)
        }
      }
    }
  }
  if encodings.is_empty() {
    NoEncoding
  } else if encodings.length() == 1 &&
    (encodings[0] == "gzip" || encodings[0] == "x-gzip") {
    SingleGzip
  } else {
    UnsupportedEncoding
  }
}

///|
fn has_transfer_encoding_header(headers : Array[(String, String)]) -> Bool {
  for pair in headers {
    if pair.0.trim().to_owned().to_lower() == "transfer-encoding" {
      return true
    }
  }
  false
}

///|
fn is_bodiless_http_status(status : Int32) -> Bool {
  status == 204 || status == 304 || (status >= 100 && status < 200)
}

///|
fn jsonl_prefix_byte_budget(max_chars : Int32) -> Int32 {
  if max_chars <= 0 {
    return 0
  }
  let limit64 = MAX_JSONL_BODY_DECODE_BYTES.to_int64()
  let needed64 = max_chars.to_int64() * 4L + 4L
  if needed64 > limit64 {
    MAX_JSONL_BODY_DECODE_BYTES
  } else {
    needed64.to_int()
  }
}

///|
fn align_utf8_cut(data : BytesView, cut : Int32) -> Int32 {
  let bound = if cut > data.length() { data.length() } else { cut }
  if bound <= 0 {
    return 0
  }
  let mut lead = bound - 1
  while lead >= 0 && bound - lead <= 4 && (data[lead].to_int() & 0xC0) == 0x80 {
    lead = lead - 1
  }
  if lead >= 0 {
    let b = data[lead].to_int()
    let expected = if b >= 0xC2 && b <= 0xDF {
      2
    } else if b >= 0xE0 && b <= 0xEF {
      3
    } else if b >= 0xF0 && b <= 0xF4 {
      4
    } else {
      1
    }
    if expected > 1 && lead + expected > bound {
      return lead
    }
  }
  bound
}

///|
fn decode_utf8_prefix(
  raw : BytesView,
  max_bytes : Int32,
  already_truncated~ : Bool = false,
) -> String? {
  if max_bytes <= 0 {
    return Some("")
  }
  let view = if raw.length() > max_bytes {
    let cut = align_utf8_cut(raw, max_bytes)
    raw[0:cut]
  } else if already_truncated {
    let cut = align_utf8_cut(raw, raw.length())
    raw[0:cut]
  } else {
    raw
  }
  try_decode_utf8(view)
}

///|
fn decompress_gzip_prefix(src : BytesView, max_scan : Int32) -> (Bytes, Bool)? {
  if max_scan <= 0 {
    return Some((b"", src.length() > 0))
  }
  let total_in = src.length()
  if total_in == 0 {
    return Some((b"", false))
  }
  let limit = if max_scan >= MAX_JSONL_BODY_DECODE_BYTES {
    MAX_JSONL_BODY_DECODE_BYTES + 1
  } else {
    max_scan + 1
  }
  let scaled_comp = limit.to_int64() * 4L
  let max_comp64 = if scaled_comp < 65536L { 65536L } else { scaled_comp }
  let stream = @gzip.GzipMemberStream::new(
    max_member_output_bytes=-1L,
    max_compressed_bytes=max_comp64,
  )
  let chunk_size = if limit < 16384 { limit } else { 16384 }
  let dst = FixedArray::make(chunk_size, b'\x00')
  let out : Array[Byte] = []
  let mut in_pos = 0
  let mut zero_prod_bytes = 0L
  let mut member_produced = 0
  let mut consecutive_empty_members = 0
  let mut total_empty_members = 0
  let mut truncated_prefix = false
  while in_pos < total_in || !stream.is_idle() {
    let rem = limit - out.length()
    if rem <= 0 {
      truncated_prefix = true
      break
    }
    let want = if rem < chunk_size { rem } else { chunk_size }
    let in_end = if total_in - in_pos > 16384 {
      in_pos + 16384
    } else {
      total_in
    }
    let step = stream.step(src[in_pos:in_end], dst, 0, want)
    in_pos = in_pos + step.consumed
    if in_pos.to_int64() > max_comp64 {
      return None
    }
    if step.produced > 0 {
      let take = if step.produced < rem { step.produced } else { rem }
      if take > 0 {
        out.append(dst[0:take])
      }
      member_produced = member_produced + step.produced
      zero_prod_bytes = 0L
    } else {
      zero_prod_bytes = zero_prod_bytes + step.consumed.to_int64()
      if zero_prod_bytes > 32768L {
        return None
      }
    }
    match step.status {
      Failed(_) => return None
      MemberEnd(_, _, _) => {
        if member_produced == 0 {
          consecutive_empty_members = consecutive_empty_members + 1
          total_empty_members = total_empty_members + 1
          if consecutive_empty_members > 64 || total_empty_members > 256 {
            return None
          }
        } else {
          consecutive_empty_members = 0
        }
        member_produced = 0
        if out.length() >= limit {
          truncated_prefix = true
          break
        }
      }
      OutputFull =>
        if out.length() >= limit {
          truncated_prefix = true
          break
        }
      NeedMoreInput =>
        if in_pos >= total_in {
          if out.length() >= limit {
            truncated_prefix = true
            break
          }
          if stream.is_idle() {
            break
          }
          return None
        } else if step.consumed == 0 && step.produced == 0 {
          return None
        }
    }
  }
  Some((Bytes::from_array(out[:]), truncated_prefix))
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
  let max_bytes = jsonl_prefix_byte_budget(max_chars)
  match rec.header.warc_type() {
    Some(@header.Response) =>
      match parse_http_response_headers(rec.payload) {
        Some((resp, final_hdr_start, body_offset)) => {
          let mime_opt = match resp.content_type_mime() {
            Some(m) => Some(m)
            None => warc_mime
          }
          let text_opt = if want_text {
            match mime_opt {
              Some(m) if is_textual_mime(m) =>
                match classify_jsonl_content_encoding(resp.headers) {
                  UnsupportedEncoding => None
                  NoEncoding =>
                    if is_bodiless_http_status(resp.status_code) {
                      Some("")
                    } else if !has_transfer_encoding_header(resp.headers) {
                      let rem_body = rec.payload.length() - body_offset
                      let slice_end = if rem_body > max_bytes {
                        body_offset + max_bytes + 1
                      } else {
                        rec.payload.length()
                      }
                      match
                        @http_payload.parse_http_response(
                          rec.payload[final_hdr_start:slice_end],
                        ) {
                        Ok(full_resp) =>
                          match @http_payload.extract_entity_body(full_resp) {
                            Ok(ent) =>
                              match decode_utf8_prefix(ent[:], max_bytes) {
                                Some(text) =>
                                  Some(truncate_chars(text, max_chars))
                                None => None
                              }
                            Err(_) => None
                          }
                        Err(_) => None
                      }
                    } else {
                      match
                        @http_payload.parse_http_response(
                          rec.payload[final_hdr_start:rec.payload.length()],
                        ) {
                        Ok(full_resp) =>
                          match @http_payload.extract_entity_body(full_resp) {
                            Ok(ent) =>
                              match decode_utf8_prefix(ent[:], max_bytes) {
                                Some(text) =>
                                  Some(truncate_chars(text, max_chars))
                                None => None
                              }
                            Err(_) => None
                          }
                        Err(_) => None
                      }
                    }
                  SingleGzip =>
                    if is_bodiless_http_status(resp.status_code) {
                      Some("")
                    } else {
                      match
                        @http_payload.parse_http_response(
                          rec.payload[final_hdr_start:rec.payload.length()],
                        ) {
                        Ok(full_resp) =>
                          match @http_payload.extract_entity_body(full_resp) {
                            Ok(ent) =>
                              match decompress_gzip_prefix(ent[:], max_bytes) {
                                Some((plain, trunc)) =>
                                  match
                                    decode_utf8_prefix(
                                      plain[:],
                                      max_bytes,
                                      already_truncated=trunc,
                                    ) {
                                    Some(text) =>
                                      Some(truncate_chars(text, max_chars))
                                    None => None
                                  }
                                None => None
                              }
                            Err(_) => None
                          }
                        Err(_) => None
                      }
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
        Some((resp, _, _)) => {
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
            match decode_utf8_prefix(rec.payload, max_bytes) {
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
