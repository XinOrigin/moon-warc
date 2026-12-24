///|
#derive(Eq, Debug)
pub(all) struct JsonlOptions {
  include_body_text : Bool
  max_body_chars : Int32
}

///|
pub fn JsonlOptions::default() -> JsonlOptions {
  { include_body_text: true, max_body_chars: 4096, }
}

///|
fn hex_digit(n : Int32, upper : Bool) -> Char {
  let v = n & 15
  let base = if v < 10 { 48 } else if upper { 55 } else { 87 }
  (base + v).to_char().unwrap()
}

///|
fn is_cdx_ctrl(c : Int32) -> Bool {
  c <= 32 || c == 127
}

///|
fn pct_hex(c : Int32) -> String {
  "%" + hex_digit(c >> 4, true).to_string() + hex_digit(c, true).to_string()
}

///|
fn cdx_field(s : String) -> String {
  guard !s.is_empty() else { return "-" }
  guard s.any(fn(ch) { is_cdx_ctrl(ch.to_int()) }) else { return s }
  let sb = StringBuilder()
  for ch in s {
    let c = ch.to_int()
    let _ = if is_cdx_ctrl(c) {
      sb.write_string(pct_hex(c))
    } else {
      sb.write_char(ch)
    }
  }
  sb.to_string()
}

///|
fn digest_hex(d : String) -> String {
  d.rev_split_once(":").map_or(d, fn(p) { p.1.to_owned() })
}

///|
fn find_hdr_split(raw : BytesView) -> (Int32, Int32)? {
  let (a, b) = (raw.find(b"\r\n\r\n"), raw.find(b"\n\n"))
  match (a, b) {
    (Some(x), Some(y)) => Some(if x <= y { (x, x + 4) } else { (y, y + 2) })
    (Some(x), None) => Some((x, x + 4))
    (None, Some(y)) => Some((y, y + 2))
    (None, None) => None
  }
}

///|
fn has_http_prefix(raw : BytesView) -> Bool {
  raw.length() >= 5 && raw[0:5] == b"HTTP/"
}

///|
fn parse_http_hdrs(
  payload : BytesView,
) -> (@http_payload.HttpResponse, Int32, Int32)? {
  let mut offset = 0
  let mut skips = 0
  while offset < payload.length() {
    let slice = payload[offset:payload.length()]
    guard find_hdr_split(slice) is Some((_, body_start)) else { return None }
    guard @http_payload.parse_http_response(slice[0:body_start]) is Ok(resp) else {
      return None
    }
    let next_offset = offset + body_start
    if resp.status_code >= 100 &&
      resp.status_code <= 199 &&
      resp.status_code != 101 &&
      skips < 8 &&
      has_http_prefix(payload[next_offset:payload.length()]) {
      offset = next_offset
      skips = skips + 1
      continue
    }
    return Some((resp, offset, next_offset))
  }
  None
}

///|
fn resp_loc(payload : BytesView) -> String? {
  parse_http_hdrs(payload).bind(fn(p) { p.0.location() })
}

///|
fn rkey(e : @cdxj.CdxjEntry) -> String {
  [
    e.surt,
    e.timestamp,
    e.offset.to_string(),
    e.length.to_string(),
    e.url,
    e.status.map(fn(st) { st.to_string() }).unwrap_or(""),
    e.mime.unwrap_or(""),
    e.digest.unwrap_or(""),
  ].join("\u0000")
}

///|
fn redirect_col(
  e : @cdxj.CdxjEntry,
  redirects : Map[String, String],
  no_redirects : Bool,
) -> String {
  guard !no_redirects && e.warc_type == "response" && e.status is Some(_) else {
    return "-"
  }
  redirects.get(rkey(e)).map_or("-", fn(l) { cdx_field(l) })
}

///|
pub fn export_cdx11(
  records : Array[@codec.WarcRecord],
  filename~ : String = "archive.warc",
  include_header~ : Bool = true,
) -> String {
  let entries : Array[@cdxj.CdxjEntry] = []
  let redirects : Map[String, String] = Map([])
  for rec in records {
    guard @cdxj.from_record(rec, filename~) is Some(entry) else { continue }
    entries.push(entry)
    guard entry.warc_type == "response" && entry.status is Some(_) else {
      continue
    }
    let _ = if resp_loc(rec.payload) is Some(loc) {
      redirects[rkey(entry)] = loc
    }
  }
  let (index, out) = (@cdxj.CdxjIndex::from_entries(entries), StringBuilder())
  let mut has_line = include_header
  let _ = if include_header { out.write_string(" CDX N b a m s k r M S V g") }
  let (file_s, no_redirects) = (cdx_field(filename), redirects.is_empty())
  for i in 0..<index.length() {
    let e = match index.get(i) {
      Some(v) => v
      None => continue
    }
    let _ = if has_line { out.write_char('\n') } else { has_line = true }
    let redirect = redirect_col(e, redirects, no_redirects)
    out.write_string(
      [
        cdx_field(e.surt),
        e.timestamp,
        cdx_field(e.url),
        e.mime.map_or("-", fn(m) { cdx_field(m) }),
        e.status.map_or("-", fn(st) { st.to_string() }),
        e.digest.map_or("-", fn(d) { cdx_field(digest_hex(d)) }),
        redirect,
        "-",
        e.length.to_string(),
        e.offset.to_string(),
        file_s,
      ].join(" "),
    )
  }
  out.to_string()
}

///|
fn wj_esc(sb : StringBuilder, s : String) -> Unit {
  sb.write_char('"')
  for ch in s {
    let code = ch.to_int()
    match ch {
      '"' => sb.write_string("\\\"")
      '\\' => sb.write_string("\\\\")
      '\n' => sb.write_string("\\n")
      '\r' => sb.write_string("\\r")
      '\t' => sb.write_string("\\t")
      _ if code == 8 => sb.write_string("\\b")
      _ if code == 12 => sb.write_string("\\f")
      _ if code >= 0 && code < 32 => {
        sb.write_string("\\u00")
        sb.write_char(hex_digit(code >> 4, false))
        sb.write_char(hex_digit(code, false))
      }
      _ => sb.write_char(ch)
    }
  }
  sb.write_char('"')
}

///|
fn wj_key(sb : StringBuilder, f : Bool, k : String) -> Unit {
  let _ = if !f { sb.write_char(',') }
  wj_esc(sb, k)
  sb.write_char(':')
}

///|
fn wj_str(sb : StringBuilder, f : Bool, k : String, v : String) -> Bool {
  wj_key(sb, f, k)
  wj_esc(sb, v)
  false
}

///|
fn wj_num(sb : StringBuilder, f : Bool, k : String, v : String) -> Bool {
  wj_key(sb, f, k)
  sb.write_string(v)
  false
}

///|
fn wj_opt(sb : StringBuilder, f : Bool, k : String, v : String?) -> Bool {
  match v {
    Some(x) => wj_str(sb, f, k, x)
    None => f
  }
}

///|
fn is_text_mime(mime : String) -> Bool {
  mime.has_prefix("text/") ||
  mime == "application/json" ||
  mime == "application/xml" ||
  mime == "application/warc-fields" ||
  mime == "application/xhtml+xml" ||
  mime.has_suffix("+json") ||
  mime.has_suffix("+xml")
}

///|
fn decode_utf8_opt(raw : BytesView) -> String? {
  let decoded = @utf8.decode(raw) catch { _ => return None }
  Some(decoded)
}

///|
fn truncate_chars(s : String, max_chars : Int32) -> String {
  guard max_chars > 0 else { return "" }
  guard s.char_length() > max_chars else { return s }
  s[:s.offset_of_nth_char(max_chars).unwrap()].to_owned()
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
fn hdr_name_is(p : (String, String), name : String) -> Bool {
  p.0.trim().to_owned().to_lower() == name
}

///|
fn content_encoding_kind(
  headers : Array[(String, String)],
) -> JsonlContentEncoding {
  let encodings : Array[String] = []
  for pair in headers {
    guard hdr_name_is(pair, "content-encoding") else { continue }
    for part in pair.1.split(",") {
      let tok = part.trim().to_owned().to_lower()
      let _ = if !tok.is_empty() && tok != "identity" { encodings.push(tok) }
    }
  }
  match encodings {
    [] => NoEncoding
    ["gzip"] | ["x-gzip"] => SingleGzip
    _ => UnsupportedEncoding
  }
}

///|
fn has_transfer_encoding(headers : Array[(String, String)]) -> Bool {
  headers.any(fn(p) { hdr_name_is(p, "transfer-encoding") })
}

///|
fn is_bodiless_status(status : Int32) -> Bool {
  status == 204 || status == 304 || (status >= 100 && status < 200)
}

///|
fn prefix_budget(max_chars : Int32) -> Int32 {
  guard max_chars > 0 else { return 0 }
  let limit = MAX_JSONL_BODY_DECODE_BYTES.to_int64()
  (max_chars.to_int64() * 4L + 4L).min(limit).to_int()
}

///|
fn utf8_len(b : Int32) -> Int32 {
  match b {
    0xC2..<=0xDF => 2
    0xE0..<=0xEF => 3
    0xF0..<=0xF4 => 4
    _ => 1
  }
}

///|
fn utf8_cut(data : BytesView, cut : Int32) -> Int32 {
  let bound = cut.min(data.length())
  guard bound > 0 else { return 0 }
  let mut lead = bound - 1
  while lead >= 0 && bound - lead <= 4 && (data[lead].to_int() & 0xC0) == 0x80 {
    lead = lead - 1
  }
  if lead >= 0 {
    let expected = utf8_len(data[lead].to_int())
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
  guard max_bytes > 0 else { return Some("") }
  let view = if raw.length() > max_bytes {
    raw[0:utf8_cut(raw, max_bytes)]
  } else if already_truncated {
    raw[0:utf8_cut(raw, raw.length())]
  } else {
    raw
  }
  decode_utf8_opt(view)
}

///|
fn gunzip_prefix(src : BytesView, max_scan : Int32) -> (Bytes, Bool)? {
  guard max_scan > 0 else { return Some((b"", src.length() > 0)) }
  let total_in = src.length()
  if total_in == 0 {
    return Some((b"", false))
  }
  let limit = if max_scan >= MAX_JSONL_BODY_DECODE_BYTES {
    MAX_JSONL_BODY_DECODE_BYTES + 1
  } else {
    max_scan + 1
  }
  let max_comp64 = (limit.to_int64() * 4L).max(65536L)
  let stream = @gzip.GzipMemberStream::new(
    max_member_output_bytes=-1L,
    max_compressed_bytes=max_comp64,
  )
  let chunk_size = limit.min(16384)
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
    guard rem > 0 else {
      truncated_prefix = true
      break
    }
    let want = rem.min(chunk_size)
    let in_end = (in_pos + 16384).min(total_in)
    let step = stream.step(src[in_pos:in_end], dst, 0, want)
    in_pos = in_pos + step.consumed
    guard in_pos.to_int64() <= max_comp64 else { return None }
    if step.produced > 0 {
      out.append(dst[0:step.produced.min(rem)])
      member_produced = member_produced + step.produced
      zero_prod_bytes = 0L
    } else {
      zero_prod_bytes = zero_prod_bytes + step.consumed.to_int64()
      guard zero_prod_bytes <= 32768L else { return None }
    }
    match step.status {
      Failed(_) => return None
      MemberEnd(_, _, _) => {
        if member_produced == 0 {
          consecutive_empty_members = consecutive_empty_members + 1
          total_empty_members = total_empty_members + 1
          guard consecutive_empty_members <= 64 && total_empty_members <= 256 else {
            return None
          }
        } else {
          consecutive_empty_members = 0
        }
        member_produced = 0
        guard out.length() < limit else {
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
          guard out.length() < limit else {
            truncated_prefix = true
            break
          }
          guard !stream.is_idle() else { break }
          return None
        } else {
          guard !(step.consumed == 0 && step.produced == 0) else { return None }
        }
    }
  }
  Some((Bytes::from_array(out[:]), truncated_prefix))
}

///|
fn jsonl_text(ent : BytesView, max_bytes : Int32, max_chars : Int32) -> String? {
  decode_utf8_prefix(ent, max_bytes).map(fn(t) { truncate_chars(t, max_chars) })
}

///|
fn parse_full_resp(
  payload : BytesView,
  start : Int32,
  end : Int32,
) -> @http_payload.HttpResponse? {
  @http_payload.parse_http_response(payload[start:end]).to_option()
}

///|
fn jsonl_resp_text(
  rec : @codec.WarcRecord,
  final_hdr_start : Int32,
  body_offset : Int32,
  resp : @http_payload.HttpResponse,
  max_bytes : Int32,
  max_chars : Int32,
) -> String? {
  match content_encoding_kind(resp.headers) {
    UnsupportedEncoding => None
    NoEncoding =>
      if is_bodiless_status(resp.status_code) {
        Some("")
      } else {
        let slice_end = if has_transfer_encoding(resp.headers) {
          rec.payload.length()
        } else if rec.payload.length() - body_offset > max_bytes {
          body_offset + max_bytes + 1
        } else {
          rec.payload.length()
        }
        parse_full_resp(rec.payload, final_hdr_start, slice_end).bind(fn(full) {
          @http_payload.extract_entity_body(full)
          .to_option()
          .bind(fn(ent) { jsonl_text(ent[:], max_bytes, max_chars) })
        })
      }
    SingleGzip =>
      if is_bodiless_status(resp.status_code) {
        Some("")
      } else {
        parse_full_resp(rec.payload, final_hdr_start, rec.payload.length()).bind(fn(
            full,
          ) {
            @http_payload.extract_entity_body(full)
            .to_option()
            .bind(fn(ent) {
              gunzip_prefix(ent[:], max_bytes).bind(fn(p) {
                decode_utf8_prefix(p.0[:], max_bytes, already_truncated=p.1).map(fn(
                    t,
                  ) {
                    truncate_chars(t, max_chars)
                  },
                )
              })
            })
          },
        )
      }
  }
}

///|
fn jsonl_text_for_mime(
  mime_opt : String?,
  want : Bool,
  f : () -> String?,
) -> String? {
  guard want && mime_opt is Some(m) && is_text_mime(m) else { return None }
  f()
}

///|
fn jsonl_info(
  rec : @codec.WarcRecord,
  include_body_text : Bool,
  max_chars : Int32,
) -> (String?, Int32?, String?) {
  let warc_mime = rec.header.content_type().bind(strip_mime_params)
  let want_text = include_body_text && max_chars > 0
  let max_bytes = prefix_budget(max_chars)
  match rec.header.warc_type() {
    Some(@header.Response) =>
      match parse_http_hdrs(rec.payload) {
        Some((resp, final_hdr_start, body_offset)) => {
          let mime_opt = resp
            .content_type_mime()
            .map_or(warc_mime, fn(m) { Some(m) })
          let text_opt = jsonl_text_for_mime(mime_opt, want_text, fn() {
            jsonl_resp_text(
              rec, final_hdr_start, body_offset, resp, max_bytes, max_chars,
            )
          })
          (mime_opt, Some(resp.status_code), text_opt)
        }
        None => (warc_mime, None, None)
      }
    Some(@header.Revisit) =>
      match parse_http_hdrs(rec.payload) {
        Some((resp, _, _)) =>
          (
            resp.content_type_mime().map_or(warc_mime, fn(m) { Some(m) }),
            Some(resp.status_code),
            None,
          )
        None => (warc_mime, None, None)
      }
    Some(@header.Continuation) => (warc_mime, None, None)
    _ => {
      let text_opt = jsonl_text_for_mime(warc_mime, want_text, fn() {
        jsonl_text(rec.payload, max_bytes, max_chars)
      })
      (warc_mime, None, text_opt)
    }
  }
}

///|
pub fn export_jsonl(
  records : Array[@codec.WarcRecord],
  options~ : JsonlOptions = JsonlOptions::default(),
) -> String {
  let lines : Array[String] = []
  for rec in records {
    let sb = StringBuilder()
    let hdr = rec.header
    let mut first = true
    sb.write_char('{')
    first = wj_str(sb, first, "record_id", hdr.record_id().unwrap_or(""))
    let wt = hdr.warc_type().map_or("", fn(w) { w.to_wire_string() })
    first = wj_str(sb, first, "warc_type", wt)
    first = wj_str(sb, first, "date", hdr.warc_date().unwrap_or(""))
    first = wj_num(sb, first, "offset", rec.offset.to_string())
    first = wj_num(sb, first, "length", rec.record_length.to_string())
    let pl = rec.payload.length().to_string()
    first = wj_num(sb, first, "payload_length", pl)
    if hdr.target_uri() is Some(u) {
      first = wj_str(sb, first, "target_uri", u)
      first = wj_opt(sb, first, "surt", @surt.to_surt(u).to_option())
    }
    let o = options
    let (m, st, tx) = jsonl_info(rec, o.include_body_text, o.max_body_chars)
    first = wj_opt(sb, first, "mime", m)
    let _ = if st is Some(v) {
      first = wj_num(sb, first, "status", v.to_string())
    }
    first = wj_opt(sb, first, "block_digest", hdr.block_digest())
    first = wj_opt(sb, first, "payload_digest", hdr.payload_digest())
    first = wj_opt(sb, first, "text", tx)
    ignore(first)
    sb.write_char('}')
    lines.push(sb.to_string())
  }
  lines.join("\n")
}
