///|
type Recs = Array[@codec.WarcRecord]

///|
#derive(Eq, Debug)
pub(all) struct WaczManifests {
  datapackage_json : String
  datapackage_digest_json : String
  cdxj_text : String
}

///|
fn res_json(s : StringBuilder, n : String, p : String, d : BytesView) -> Unit {
  let hash = "sha256:" + @digest.hex_encode(@digest.sha256(d))
  s.write_char('{')
  let mut f = true
  f = wj_str(s, f, "name", n)
  f = wj_str(s, f, "path", p)
  f = wj_str(s, f, "hash", hash)
  f = wj_num(s, f, "bytes", d.length().to_string())
  ignore(f)
  s.write_char('}')
}

///|
fn is_ctrl(c : Int32) -> Bool {
  c < 32 || c == 127 || (c >= 128 && c <= 159)
}

///|
fn sanitize_base(raw : String, fallback : String) -> String {
  let trimmed = raw.trim().to_owned()
  let mut last_sep = -1
  for i in 0..<trimmed.length() {
    let ch = trimmed[i].to_int()
    let _ = if ch == 47 || ch == 92 { last_sep = i }
  }
  let base = if last_sep >= 0 {
    trimmed[last_sep + 1:trimmed.length()].trim().to_owned()
  } else {
    trimmed
  }
  guard !(base.is_empty() || base == "." || base == "..") else {
    return fallback
  }
  for ch in base {
    guard !is_ctrl(ch.to_int()) else { return fallback }
  }
  base
}

///|
fn sanitize_file(raw : String) -> String {
  sanitize_base(raw, "data.warc.gz")
}

///|
/// Only reuse records with one length and one standard type. Extension
/// types and ambiguous headers go through the archive reader.
fn indexed_record_header(rec : @codec.WarcRecord) -> Bool {
  // The version line, blank line and payload terminator add four CRLFs.
  // String lengths give a lower bound on UTF-8 bytes even for folded fields.
  let mut min_len = rec.payload.length().to_int64() +
    rec.header.version.to_wire_string().length().to_int64() +
    8L
  let mut has_type = false
  let mut has_length = false
  for (name, value) in rec.header.fields {
    // Each field also needs a colon and CRLF. Spaces are optional.
    min_len = min_len +
      name.length().to_int64() +
      value.length().to_int64() +
      3L
    if min_len > rec.logical_length {
      return false
    }
    if name[:].equal_ignore_ascii_case("WARC-Type") {
      if has_type || @header.WarcType::parse(value) is @header.Extension(_) {
        return false
      }
      has_type = true
    } else if name[:].equal_ignore_ascii_case("Content-Length") {
      if has_length || parse_dec(value) != Some(rec.payload.length().to_int64()) {
        return false
      }
      has_length = true
    }
  }
  has_type && has_length
}

///|
/// Check the layout without inflating or copying any member. The codec
/// stores each member in a single byte array, so ISIZE cannot wrap at 4 GiB.
fn recs_gz_indexed(recs : Recs, gz : BytesView) -> Bool {
  if recs.is_empty() {
    return false
  }
  let total = gz.length().to_int64()
  let mut pos = 0L
  let mut logical = 0L
  let mut i = 0
  while i < recs.length() {
    let len = recs[i].record_length
    // A member needs a 10-byte header, at least 2 deflate bytes and a trailer.
    if recs[i].offset != pos || len < 20L || len > total - pos {
      return false
    }
    let span = gz[pos.to_int():(pos + len).to_int()]
    if !gz_magic(span) || span[2] != b'\x08' || (span[3].to_int() & 0xe0) != 0 {
      return false
    }
    let mut remaining = 0L
    for j in 0..<4 {
      let b = span[span.length() - 4 + j].to_int().to_int64()
      remaining = remaining | (b << (8 * j))
    }
    if remaining > 2147483647L {
      return false
    }
    // Records sharing a compressed range must partition the logical bytes.
    while i < recs.length() && recs[i].offset == pos {
      let rec = recs[i]
      if rec.record_length != len ||
        rec.logical_offset != logical ||
        rec.logical_length <= 0L ||
        rec.logical_length > remaining ||
        !indexed_record_header(rec) {
        return false
      }
      remaining = remaining - rec.logical_length
      logical = logical + rec.logical_length
      i = i + 1
    }
    if remaining != 0L {
      return false
    }
    pos = pos + len
  }
  pos == total
}

///|
fn norm_recs(recs : Recs, gz : BytesView) -> Recs {
  if recs_gz_indexed(recs, gz) {
    return recs
  }
  match @codec.parse_all_gz(gz) {
    // Missing or repeated records can change the count. Prefer the archive
    // whenever it parses, preserving the best-effort fallback on errors.
    Ok(parsed) => parsed
    Err(_) => recs
  }
}

///|
fn dp_json(
  title : String,
  main_page_url : String?,
  main_page_date : String?,
  resources : Array[(String, String, BytesView)],
) -> String {
  let dp = StringBuilder()
  dp.write_char('{')
  let mut f = true
  f = wj_str(dp, f, "profile", "data-package")
  f = wj_str(dp, f, "wacz_version", "1.1.1")
  f = wj_str(dp, f, "title", title)
  f = wj_opt(dp, f, "mainPageUrl", main_page_url)
  f = wj_opt(dp, f, "mainPageDate", main_page_date)
  let _ = if !f { dp.write_char(',') }
  wj_esc(dp, "resources")
  dp.write_string(":[")
  for i in 0..<resources.length() {
    let _ = if i > 0 { dp.write_char(',') }
    let (n, p, d) = resources[i]
    res_json(dp, n, p, d)
  }
  dp.write_string("]}")
  dp.to_string()
}

///|
fn dd_json(dp_json : String) -> String {
  let dp_hash = "sha256:" +
    @digest.hex_encode(@digest.sha256(@utf8.encode(dp_json)))
  let dd = StringBuilder()
  dd.write_char('{')
  let mut f = true
  f = wj_str(dd, f, "path", "datapackage.json")
  f = wj_str(dd, f, "hash", dp_hash)
  ignore(f)
  dd.write_char('}')
  dd.to_string()
}

///|
/// Supply all records in archive order. Indexed records must come unchanged
/// from this archive. Layout checks cannot detect same-size content changes.
pub fn build_wacz_manifests(
  records : Array[@codec.WarcRecord],
  warc_gz_bytes : BytesView,
  warc_filename~ : String = "data.warc.gz",
  title~ : String = "moon-warc archive",
  main_page_url? : String,
  main_page_date? : String,
) -> WaczManifests {
  let clean = sanitize_file(warc_filename)
  let recs = norm_recs(records, warc_gz_bytes)
  let cdx_body = @cdxj.CdxjIndex::build(recs, filename=clean).format_all()
  let cdxj_text = if cdx_body.is_empty() { "" } else { cdx_body + "\n" }
  let dp = dp_json(title, main_page_url, main_page_date, [
    (clean, "archive/" + clean, warc_gz_bytes),
    ("index.cdxj", "indexes/index.cdxj", @utf8.encode(cdxj_text)),
  ])
  { datapackage_json: dp, datapackage_digest_json: dd_json(dp), cdxj_text, }
}

///|
#derive(Eq, Debug)
pub(all) struct WaczPackage {
  bytes : Bytes
  datapackage_json : String
  datapackage_digest_json : String
  cdxj_text : String
  pages_jsonl : String
  warc_entry_path : String
  index_entry_path : String
  pages_entry_path : String
}

///|
#derive(Eq, Debug)
pub(all) struct WaczInspection {
  wacz_version : String
  title : String?
  entry_count : Int32
  resource_count : Int32
  archive_paths : Array[String]
  index_paths : Array[String]
  page_count : Int32
  cdxj_entry_count : Int32
  range_verified_records : Int32
  datapackage_json : String
  datapackage_digest_json : String
  pages_jsonl : String
  cdxj_text : String
}

///|
fn sanitize_idx(raw : String) -> String {
  let base = sanitize_base(raw, "index.cdx")
  let lower = ascii_lower_str(base)
  if lower.has_suffix(".cdx") || lower.has_suffix(".cdxj") {
    base
  } else {
    "index.cdx"
  }
}

///|
fn ascii_lower_str(s : String) -> String {
  let sb = StringBuilder()
  for ch in s {
    let c = ch.to_int()
    let _ = if c >= 65 && c <= 90 {
      sb.write_char((c + 32).to_byte().to_char())
    } else {
      sb.write_char(ch)
    }
  }
  sb.to_string()
}

///|
fn wacz_hash_matches(declared : String, data : BytesView) -> Bool {
  let lower = ascii_lower_str(declared.trim().to_owned())
  match lower.split_once(":") {
    Some(("sha256", hex)) => hex == @digest.hex_encode(@digest.sha256(data))
    Some(("md5", hex)) => hex == @digest.hex_encode(@digest.md5(data))
    _ => false
  }
}

///|
fn wacz_hash_mismatch_message(declared : String, path : String) -> String {
  let lower = ascii_lower_str(declared.trim().to_owned())
  match lower.split_once(":") {
    Some(("md5", _)) => "WACZ resource MD5 mismatch for \{path}"
    Some(("sha256", _)) => "WACZ resource SHA-256 mismatch for \{path}"
    Some(_) => "WACZ resource unsupported hash algorithm for \{path}"
    None => "WACZ resource missing or malformed hash for \{path}"
  }
}

///|
fn wacz_digest_mismatch_message(declared : String) -> String {
  let lower = ascii_lower_str(declared.trim().to_owned())
  match lower.split_once(":") {
    Some(("md5", _)) =>
      "datapackage-digest.json MD5 mismatch against datapackage.json"
    Some(("sha256", _)) =>
      "datapackage-digest.json SHA-256 mismatch against datapackage.json"
    Some(_) => "datapackage-digest.json unsupported hash algorithm"
    None => "datapackage-digest.json missing or malformed hash"
  }
}

///|
fn find_sub(haystack : String, needle : String, start : Int32) -> Int32? {
  if needle.is_empty() {
    return Some(start)
  }
  guard start >= 0 && start <= haystack.length() else { return None }
  match haystack[start:].find(needle) {
    Some(p) => Some(p + start)
    None => None
  }
}

///|
fn decode_entities(raw : String) -> String {
  let (sb, len) = (StringBuilder(), raw.length())
  let mut seg_start = 0
  let mut i = 0
  let entities : Array[(String, Char)] = [
    ("&amp;", '&'),
    ("&lt;", '<'),
    ("&gt;", '>'),
    ("&quot;", '"'),
    ("&#39;", '\''),
  ]
  while i < len {
    if raw[i] == '&' {
      let mut repl : Char? = None
      let mut adv = 0
      for e in entities {
        if starts_at(raw, i, e.0) {
          repl = Some(e.1)
          adv = e.0.length()
          break
        }
      }
      if repl is Some(ch) {
        let _ = if i > seg_start { sb.write_view(raw[seg_start:i]) }
        sb.write_char(ch)
        i = i + adv
        seg_start = i
        continue
      }
    }
    i = i + 1
  }
  let _ = if seg_start < len { sb.write_view(raw[seg_start:len]) }
  sb.to_string()
}

///|
fn collapse_ws(raw : String) -> String {
  let sb = StringBuilder()
  let mut in_ws = true
  for ch in raw {
    let c = ch.to_int()
    let ws = c == 32 || c == 9 || c == 10 || c == 13
    let _ = if ws && !in_ws { sb.write_char(' ') }
    in_ws = ws
    let _ = if !ws { sb.write_char(ch) }
  }
  sb.to_string().trim().to_owned()
}

///|
fn starts_at(s : String, pos : Int32, needle : String) -> Bool {
  pos >= 0 &&
  pos + needle.length() <= s.length() &&
  s[pos:pos + needle.length()] == needle
}

///|
fn tag_delim(s : String, pos : Int32) -> Bool {
  guard pos < s.length() else { return true }
  let c = s[pos].to_int()
  c == 32 || c == 9 || c == 10 || c == 13 || c == 47 || c == 62
}

///|
fn tag_end(lower : String, start : Int32) -> Int32? {
  let len = lower.length()
  let mut i = start
  let mut quote = 0
  while i < len {
    let c = lower[i].to_int()
    if quote != 0 {
      let _ = if c == quote { quote = 0 }
    } else if c == 34 || c == 39 {
      quote = c
    } else if c == 62 {
      return Some(i)
    }
    i = i + 1
  }
  None
}

///|
fn title_close(lower : String, start : Int32) -> Int32? {
  let len = lower.length()
  let mut pos = start
  while true {
    guard find_sub(lower, "</title", pos) is Some(p) else { return None }
    let mut j = p + 7
    while j < len {
      let c = lower[j].to_int()
      guard c == 32 || c == 9 || c == 10 || c == 13 else { break }
      j = j + 1
    }
    guard j >= len || lower[j] != '>' else { return Some(p) }
    pos = p + 7
  }
  None
}

///|
fn html_title(html_bytes : BytesView) -> String? {
  let text = @utf8.decode_lossy(html_bytes)
  let lower = ascii_lower_str(text)
  let len = lower.length()
  let mut i = 0
  while i < len {
    guard lower[i] == '<' else {
      i = i + 1
      continue
    }
    if starts_at(lower, i, "<!--") {
      guard find_sub(lower, "-->", i + 4) is Some(p) else { return None }
      i = p + 3
      continue
    }
    if starts_at(lower, i, "<script") && tag_delim(lower, i + 7) {
      guard find_sub(lower, "</script>", i + 7) is Some(p) else { return None }
      i = p + 9
      continue
    }
    if starts_at(lower, i, "<style") && tag_delim(lower, i + 6) {
      guard find_sub(lower, "</style>", i + 6) is Some(p) else { return None }
      i = p + 8
      continue
    }
    if starts_at(lower, i, "<textarea") && tag_delim(lower, i + 9) {
      guard find_sub(lower, "</textarea>", i + 9) is Some(p) else {
        return None
      }
      i = p + 11
      continue
    }
    if starts_at(lower, i, "<title") && tag_delim(lower, i + 6) {
      let tag_end = match tag_end(lower, i + 6) {
        Some(p) => p
        None => return None
      }
      let close_pos = match title_close(lower, tag_end + 1) {
        Some(p) => p
        None => return None
      }
      guard close_pos > tag_end + 1 else { return None }
      let raw_title = text[tag_end + 1:close_pos].to_owned()
      let cleaned = collapse_ws(decode_entities(raw_title))
      return if cleaned.is_empty() { None } else { Some(cleaned) }
    }
    i = i + 1
  }
  None
}

///|
fn html_mime(mime : String) -> Bool {
  let lower = ascii_lower_str(mime.trim().to_owned())
  lower == "text/html" || lower == "application/xhtml+xml"
}

///|
fn gz_magic(b : BytesView) -> Bool {
  b.length() >= 2 && b[0] == b'\x1f' && b[1] == b'\x8b'
}

///|
pub fn build_wacz_pages_jsonl(records : Array[@codec.WarcRecord]) -> String {
  let sb = StringBuilder()
  sb.write_string(
    "{\"format\":\"json-pages-1.0\",\"id\":\"pages\",\"title\":\"All Pages\"}\n",
  )
  let seen : Map[String, Bool] = Map([])
  for rec in records {
    guard rec.header.warc_type() == Some(@header.Response) else { continue }
    let url = match rec.header.target_uri() {
      Some(u) if !u.trim().is_empty() => u.trim().to_owned()
      _ => continue
    }
    let raw_date = match rec.header.warc_date() {
      Some(d) => d.trim().to_owned()
      None => continue
    }
    let ts = match @header.WarcDate::parse(raw_date) {
      Ok(wd) => wd.to_iso_string()
      Err(_) => continue
    }
    let resp = match @http_payload.parse_http_response(rec.payload) {
      Ok(r) => r
      Err(_) => continue
    }
    guard resp.status_code == 200 else { continue }
    guard html_mime(resp.content_type_mime().unwrap_or("")) else { continue }
    let dedup_key = url.length().to_string() + ":" + url + ts
    guard !seen.contains(dedup_key) else { continue }
    seen[dedup_key] = true
    let title_opt = match @http_payload.extract_entity_body(resp) {
      Ok(ent) => {
        let html_bytes = if gz_magic(ent) &&
          remote_has_gzip_content_encoding(resp.headers) {
          match @gzip.decompress(ent[:], max_output_bytes=16777216) {
            Ok(plain) => plain
            Err(_) => ent
          }
        } else {
          ent
        }
        html_title(html_bytes)
      }
      Err(_) => None
    }
    let page_title = title_opt.unwrap_or(url)
    sb.write_char('{')
    let mut f = true
    f = wj_str(sb, f, "url", url)
    f = wj_str(sb, f, "ts", ts)
    f = wj_str(sb, f, "title", page_title)
    ignore(f)
    sb.write_string("}\n")
  }
  sb.to_string()
}

///|
fn dos_of(d : @header.WarcDate) -> (UInt32, UInt32) {
  @zip.dos_date_time(d.year, d.month, d.day, d.hour, d.minute, d.second)
}

///|
fn pick_dos(
  records : Array[@codec.WarcRecord],
  main_page_date : String?,
) -> (UInt32, UInt32) {
  if main_page_date is Some(d) && @header.WarcDate::parse(d) is Ok(wd) {
    return dos_of(wd)
  }
  for rec in records {
    if rec.header.warc_date() is Some(d) && @header.WarcDate::parse(d) is Ok(wd) {
      return dos_of(wd)
    }
  }
  (0U, @zip.default_dos_date)
}

///|
/// Supply all records in archive order. Indexed records must come unchanged
/// from this archive. Layout checks cannot detect same-size content changes.
pub fn package_wacz(
  records : Array[@codec.WarcRecord],
  warc_gz_bytes : BytesView,
  warc_filename~ : String = "data.warc.gz",
  index_filename~ : String = "index.cdx",
  title~ : String = "moon-warc archive",
  main_page_url? : String,
  main_page_date? : String,
) -> Result[WaczPackage, PipelineError] {
  let clean_warc = sanitize_file(warc_filename)
  let clean_index = sanitize_idx(index_filename)
  let warc_path = "archive/" + clean_warc
  let index_path = "indexes/" + clean_index
  let pages_path = "pages/pages.jsonl"
  let recs = norm_recs(records, warc_gz_bytes)
  let cdx_body = @cdxj.CdxjIndex::build(recs, filename=clean_warc).format_all()
  let cdxj_text = if cdx_body.is_empty() { "" } else { cdx_body + "\n" }
  let cdxj_bytes = @utf8.encode(cdxj_text)
  let pages_jsonl = build_wacz_pages_jsonl(recs)
  let pages_bytes = @utf8.encode(pages_jsonl)
  let dp = dp_json(title, main_page_url, main_page_date, [
    (clean_warc, warc_path, warc_gz_bytes),
    (clean_index, index_path, cdxj_bytes),
    ("pages.jsonl", pages_path, pages_bytes),
  ])
  let dp_bytes = @utf8.encode(dp)
  let dd = dd_json(dp)
  let dd_bytes = @utf8.encode(dd)
  let (mod_time, mod_date) = pick_dos(recs, main_page_date)
  let entries : Array[(String, Bytes)] = [
    (warc_path, warc_gz_bytes.to_owned()),
    (index_path, cdxj_bytes),
    (pages_path, pages_bytes),
    ("datapackage.json", dp_bytes),
    ("datapackage-digest.json", dd_bytes),
  ]
  let inputs = entries.map(fn(e) {
    @zip.ZipInputEntry::new(e.0, e.1, mod_time~, mod_date~)
  })
  let zip_bytes = match @zip.encode_store_zip(inputs) {
    Ok(b) => b
    Err(e) =>
      return werr(
        "failed to encode WACZ ZIP container: \{Debug::to_repr(e).to_string()}",
      )
  }
  Ok({
    bytes: zip_bytes,
    datapackage_json: dp,
    datapackage_digest_json: dd,
    cdxj_text,
    pages_jsonl,
    warc_entry_path: warc_path,
    index_entry_path: index_path,
    pages_entry_path: pages_path,
  })
}

///|
fn json_get_string(obj : Map[String, Json], key : String) -> String? {
  match obj.get(key) {
    Some(String(s)) => Some(s)
    _ => None
  }
}

///|
fn json_ne_str(obj : Map[String, Json], key : String) -> Bool {
  match json_get_string(obj, key) {
    Some(v) => !v.trim().is_empty()
    None => false
  }
}

///|
fn parse_json(s : String) -> Json? {
  let v = @json.parse(s, reject_duplicate_keys=true, preserve_number_repr=true) catch {
    _ => return None
  }
  Some(v)
}

///|
fn parse_num(n : Double, repr : String?) -> Int64? {
  match repr {
    Some(raw) => parse_dec(raw)
    None =>
      if n.is_nan() ||
        n.is_inf() ||
        n < 0.0 ||
        n > 9007199254740991.0 ||
        n.floor() != n {
        None
      } else {
        Some(n.to_int64())
      }
  }
}

///|
fn json_get_strict_uint_i64(obj : Map[String, Json], key : String) -> Int64? {
  match obj.get(key) {
    Some(Number(n, repr~)) => parse_num(n, repr)
    _ => None
  }
}

///|
fn json_get_int64(obj : Map[String, Json], key : String) -> Int64? {
  match obj.get(key) {
    Some(Number(n, repr~)) => parse_num(n, repr)
    Some(String(s)) => parse_dec(s)
    _ => None
  }
}

///|
fn parse_dec(s : String) -> Int64? {
  let t = s.trim()
  guard !t.is_empty() else { return None }
  let mut acc = 0L
  for ch in t {
    let c = ch.to_int()
    guard c >= 48 && c <= 57 else { return None }
    let d = (c - 48).to_int64()
    guard acc <= (9223372036854775807L - d) / 10L else { return None }
    acc = acc * 10L + d
  }
  Some(acc)
}

///|
fn is_safe_wacz_resource_path(path : String) -> Bool {
  guard !path.is_empty() && !path.has_prefix("/") && !path.has_suffix("/") else {
    return false
  }
  if path.length() >= 2 && path[1].to_int() == 58 {
    let c0 = path[0].to_int()
    guard !((c0 >= 65 && c0 <= 90) || (c0 >= 97 && c0 <= 122)) else {
      return false
    }
  }
  for ch in path {
    let c = ch.to_int()
    guard !(is_ctrl(c) || c == 92) else { return false }
  }
  for seg in path.split("/") {
    let s = seg.to_owned()
    guard !(s.is_empty() || s == "." || s == "..") else { return false }
  }
  true
}

///|
fn is_safe_bare_filename(fname : String) -> Bool {
  guard !(fname.is_empty() || fname == "." || fname == "..") else {
    return false
  }
  for ch in fname {
    let c = ch.to_int()
    guard !(is_ctrl(c) || c == 47 || c == 92) else { return false }
  }
  true
}

///|
fn starts_with_warc_magic(data : BytesView) -> Bool {
  data.length() >= 5 && data[0:5] == b"WARC/"
}

///|
fn status_ok(co : Map[String, Json]) -> Bool {
  match co.get("status") {
    None | Some(Null) => true
    Some(_) =>
      match json_get_int64(co, "status") {
        Some(v) => v >= 0L && v <= 2147483647L
        None => false
      }
  }
}

///|
fn check_slice(
  slice : BytesView,
  target_entry : String,
) -> Result[Unit, PipelineError] {
  let limits : @codec.ReaderLimits = {
    max_header_bytes: slice.length(),
    max_payload_bytes: slice.length(),
  }
  match @codec.parse_all(slice, limits~) {
    Ok(recs) if !recs.is_empty() => Ok(())
    Ok(_) => werr("WACZ Range slice contains no WARC records: \{target_entry}")
    Err(e) => {
      let padded = slice.to_owned() + b"\r\n\r\n"
      match @codec.parse_all(padded[:], limits~) {
        Ok(recs) if !recs.is_empty() => Ok(())
        _ =>
          werr(
            "WACZ Range slice is not a valid WARC record: \{Debug::to_repr(e).to_string()}: \{target_entry}",
          )
      }
    }
  }
}

///|
fn[T] werr(m : String) -> Result[T, PipelineError] {
  Err(WaczError(m))
}

///|
const IDX_LIM : String = "cumulative uncompressed WACZ index bytes exceed limit (134217728)"

///|
pub fn verify_wacz(raw : BytesView) -> Result[WaczInspection, PipelineError] {
  let z = match @zip.ZipArchive::parse(raw) {
    Ok(z) => z
    Err(e) =>
      return werr(
        "invalid WACZ ZIP container: \{Debug::to_repr(e).to_string()}",
      )
  }
  let dpb = match z.extract_view("datapackage.json") {
    Ok(b) => b
    Err(e) =>
      return werr(
        "missing or corrupt datapackage.json: \{Debug::to_repr(e).to_string()}",
      )
  }
  let ddb = match z.extract_view("datapackage-digest.json") {
    Ok(b) => b
    Err(e) =>
      return werr(
        "missing or corrupt datapackage-digest.json: \{Debug::to_repr(e).to_string()}",
      )
  }
  let dpt = @utf8.decode(dpb) catch {
    _ => return werr("datapackage.json is not valid UTF-8")
  }
  let ddt = @utf8.decode(ddb) catch {
    _ => return werr("datapackage-digest.json is not valid UTF-8")
  }
  let ddo = match parse_json(ddt) {
    Some(Object(m)) => m
    Some(_) => return werr("datapackage-digest.json must be a JSON object")
    None => return werr("datapackage-digest.json is not valid JSON")
  }
  guard json_get_string(ddo, "path") == Some("datapackage.json") else {
    return werr("datapackage-digest.json path must be \"datapackage.json\"")
  }
  match json_get_string(ddo, "hash") {
    Some(h) if wacz_hash_matches(h, dpb) => ()
    Some(h) => return werr(wacz_digest_mismatch_message(h))
    None => return werr("datapackage-digest.json missing or malformed hash")
  }
  let dpo = match parse_json(dpt) {
    Some(Object(m)) => m
    Some(_) => return werr("datapackage.json must be a JSON object")
    None => return werr("datapackage.json is not valid JSON")
  }
  guard json_get_string(dpo, "profile") == Some("data-package") else {
    return werr("datapackage.json profile must be \"data-package\"")
  }
  let wv = match json_get_string(dpo, "wacz_version") {
    Some(v) if !v.trim().is_empty() => v
    _ => return werr("datapackage.json missing wacz_version")
  }
  let title = match dpo.get("title") {
    None => None
    Some(String(t)) => Some(t)
    Some(_) => return werr("datapackage.json title must be a string")
  }
  match dpo.get("mainPageUrl") {
    None => ()
    Some(String(u)) if !u.trim().is_empty() => ()
    Some(_) =>
      return werr("datapackage.json mainPageUrl must be a non-empty string")
  }
  match dpo.get("mainPageDate") {
    None => ()
    Some(String(d)) if !d.trim().is_empty() => ()
    Some(_) =>
      return werr("datapackage.json mainPageDate must be a non-empty string")
  }
  let rs = match dpo.get("resources") {
    Some(Array(arr)) if !arr.is_empty() => arr
    _ => return werr("datapackage.json missing non-empty resources")
  }

  let ap : Array[String] = []
  let ip : Array[String] = []
  let it : Array[String] = []
  let sn : Map[String, Bool] = Map([])
  let ac : Map[String, Bool] = Map([])
  ac["datapackage.json"] = true
  ac["datapackage-digest.json"] = true
  let va : Map[String, Bool] = Map([])
  let vd : Map[String, BytesView] = Map([])
  let mut pt = ""
  let mut hp = false
  let mut ct = ""
  let mut pn = 0
  let mut ci = 0L

  for itm in rs {
    let ro = match itm {
      Object(m) => m
      _ => return werr("datapackage resource entry must be a JSON object")
    }
    guard json_ne_str(ro, "name") else {
      return werr("datapackage resource missing name")
    }
    guard json_get_string(ro, "path") is Some(p) && !p.is_empty() else {
      return werr("datapackage resource missing path")
    }
    guard is_safe_wacz_resource_path(p) else {
      return werr("invalid WACZ resource path: \{p}")
    }
    guard p != "datapackage.json" && p != "datapackage-digest.json" else {
      return werr("datapackage.json resources must not list \{p}")
    }
    guard !sn.contains(p) else {
      return werr("duplicate WACZ resource path in datapackage.json: \{p}")
    }
    sn[p] = true
    ac[p] = true
    let el = match z.find(p) {
      Some(m) if p.has_prefix("archive/") && m.compression_method == 0 =>
        raw.length()
      _ => 67108864
    }
    let da = match z.extract_view(p, max_output_bytes=el) {
      Ok(b) => b
      Err(e) =>
        return werr(
          "failed extracting WACZ resource \{p}: \{Debug::to_repr(e).to_string()}",
        )
    }
    match json_get_strict_uint_i64(ro, "bytes") {
      Some(ex) if ex == da.length().to_int64() => ()
      Some(_) => return werr("WACZ resource byte size mismatch for \{p}")
      None =>
        return werr("WACZ resource missing or non-numeric bytes field for \{p}")
    }
    match json_get_string(ro, "hash") {
      Some(h) if wacz_hash_matches(h, da) => ()
      Some(h) => return werr(wacz_hash_mismatch_message(h, p))
      None => return werr("WACZ resource missing hash for \{p}")
    }
    if p.has_prefix("archive/") {
      ap.push(p)
      va[p] = true
      match z.find(p) {
        Some(m) if m.compression_method != 0 => vd[p] = da
        _ => ()
      }
    } else if p.has_prefix("indexes/") {
      ip.push(p)
      let lp = ascii_lower_str(p)
      let rm = 134217728L - ci
      guard rm >= 0L else { return werr(IDX_LIM) }
      let mut iro : BytesView? = None
      if lp.has_suffix(".cdx") || lp.has_suffix(".cdxj") {
        guard da.length().to_int64() <= rm else { return werr(IDX_LIM) }
        ci = ci + da.length().to_int64()
        iro = Some(da)
      } else if lp.has_suffix(".cdx.gz") || lp.has_suffix(".cdxj.gz") {
        match @gzip.decompress(da, max_output_bytes=rm.to_int()) {
          Ok(plain) => {
            guard plain.length().to_int64() <= rm else { return werr(IDX_LIM) }
            ci = ci + plain.length().to_int64()
            iro = Some(plain[:])
          }
          Err(e) =>
            return werr(
              "failed decompressing WACZ index \{p}: \{Debug::to_repr(e).to_string()}",
            )
        }
      } else {
        guard da.length().to_int64() <= rm else { return werr(IDX_LIM) }
        ci = ci + da.length().to_int64()
      }
      if iro is Some(ib) {
        let ix = @utf8.decode(ib) catch {
          _ => return werr("WACZ index \{p} is not valid UTF-8")
        }
        it.push(ix)
        let _ = if ct.is_empty() { ct = ix }
      }
    } else if p == "pages/pages.jsonl" {
      hp = true
      let ps = @utf8.decode(da) catch {
        _ => return werr("pages/pages.jsonl is not valid UTF-8")
      }
      pt = ps
      let mut ln = 0
      for rl in ps.split("\n") {
        let li = rl.trim().to_owned()
        guard !li.is_empty() else { continue }
        let jo = match parse_json(li) {
          Some(Object(m)) => m
          Some(_) =>
            return werr(
              "pages/pages.jsonl line \{ln.to_string()} must be a JSON object",
            )
          None =>
            return werr(
              "invalid JSON in pages/pages.jsonl line \{ln.to_string()}",
            )
        }
        if ln == 0 {
          guard json_get_string(jo, "format") == Some("json-pages-1.0") else {
            return werr(
              "pages/pages.jsonl header missing format=json-pages-1.0",
            )
          }
        } else {
          guard json_ne_str(jo, "url") && json_ne_str(jo, "ts") else {
            return werr(
              "pages/pages.jsonl entry missing non-empty url/ts at line \{ln.to_string()}",
            )
          }
          match jo.get("title") {
            None | Some(String(_)) => ()
            Some(_) =>
              return werr(
                "pages/pages.jsonl title must be a string at line \{ln.to_string()}",
              )
          }
          pn = pn + 1
        }
        ln = ln + 1
      }
      guard ln > 0 else {
        return werr("pages/pages.jsonl must contain header line")
      }
    }
  }

  for en in z.entries() {
    guard !ac.contains(en.name) else { continue }
    let ed = en.name.has_suffix("/") &&
      en.compression_method == 0 &&
      en.compressed_size == 0L &&
      en.uncompressed_size == 0L
    guard ed else {
      return werr(
        "unlisted file in WACZ ZIP not accounted for in datapackage.json: \{en.name}",
      )
    }
  }
  guard !ap.is_empty() else {
    return werr("WACZ datapackage has no archive/ resources")
  }
  guard !(ip.is_empty() || it.is_empty()) else {
    return werr("WACZ datapackage has no valid CDX/CDXJ index resources")
  }
  guard hp else {
    return werr("WACZ datapackage missing required pages/pages.jsonl resource")
  }

  let mut cn = 0
  let mut rn = 0
  let vs : Map[String, Bool] = Map([])
  for ibd in it {
    for rl in ibd.split("\n") {
      let li = rl.trim().to_owned()
      guard !li.is_empty() && !li.has_prefix("!") else { continue }
      let (su, r1) = match li.split_once(" ") {
        Some(p) => p
        None => return werr("malformed CDXJ line in WACZ index")
      }
      guard !su.is_empty() else {
        return werr("malformed CDXJ line in WACZ index")
      }
      let (ts, jv) = match r1.trim_start().split_once(" ") {
        Some(p) => p
        None => return werr("malformed CDXJ line in WACZ index")
      }
      let tss = ts.to_owned()
      guard !tss.is_empty() && !tss.has_prefix("{") else {
        return werr("malformed CDXJ line in WACZ index")
      }
      let jp = jv.trim().to_owned()
      let co = match parse_json(jp) {
        Some(Object(m)) => m
        Some(_) => return werr("CDXJ JSON payload must be an object")
        None => return werr("invalid JSON payload in WACZ CDXJ line")
      }
      guard json_ne_str(co, "url") else { return werr("CDXJ line missing url") }
      guard status_ok(co) else {
        return werr("CDXJ line has invalid status field")
      }
      let fna = match json_get_string(co, "filename") {
        Some(f) if !f.is_empty() => f
        _ => return werr("CDXJ line missing filename")
      }
      guard is_safe_bare_filename(fna) else {
        return werr(
          "CDXJ filename must be a safe bare basename without path prefix: \{fna}",
        )
      }
      let tg = "archive/" + fna
      guard va.contains(tg) else {
        return werr(
          "CDXJ filename references archive not verified in datapackage.json: \{tg}",
        )
      }
      let mt = match z.find(tg) {
        Some(m) => m
        None =>
          return werr(
            "CDXJ filename references missing WACZ archive entry: \{tg}",
          )
      }
      let of = match json_get_int64(co, "offset") {
        Some(v) => v
        None => return werr("CDXJ line missing or invalid offset")
      }
      let le = match json_get_int64(co, "length") {
        Some(v) => v
        None => return werr("CDXJ line missing or invalid length")
      }
      guard of >= 0L && le > 0L else {
        return werr(
          "CDXJ range offset/length must satisfy offset >= 0 and length > 0 for \{tg}",
        )
      }
      let sl = if mt.compression_method == 0 {
        match z.read_range_view(tg, of, le) {
          Ok(s) => s
          Err(e) =>
            return werr(
              "WACZ Range read failed for \{tg}: \{Debug::to_repr(e).to_string()}",
            )
        }
      } else {
        match vd.get(tg) {
          Some(full) => {
            let flen = full.length().to_int64()
            guard of <= flen && le <= flen - of else {
              return werr(
                "WACZ CDXJ range out of bounds for deflated archive \{tg}",
              )
            }
            let st = of.to_int()
            full[st:st + le.to_int()]
          }
          None =>
            return werr(
              "missing extracted buffer for deflated WACZ archive \{tg}",
            )
        }
      }
      let sk = "\{tg}:\{of.to_string()}:\{le.to_string()}"
      if vs.contains(sk) {
        rn = rn + 1
      } else {
        let ig = ascii_lower_str(tg).has_suffix(".gz")
        let hg = gz_magic(sl)
        guard !ig || hg else {
          return werr(
            "WACZ Range slice for .gz archive lacks RFC 1952 magic bytes: \{tg}",
          )
        }
        if hg {
          match
            @gzip.try_decompress_member(sl, max_member_output_bytes=67108864) {
            @gzip.Parsed(gm, np) => {
              guard np == sl.length() else {
                return werr(
                  "WACZ Range gzip slice contains trailing bytes or multiple gzip members (\{np.to_string()} != \{sl.length().to_string()}): \{tg}",
                )
              }
              guard starts_with_warc_magic(gm.uncompressed[:]) else {
                return werr(
                  "WACZ Range decompressed slice does not begin with WARC/: \{tg}",
                )
              }
              match check_slice(gm.uncompressed[:], tg) {
                Ok(_) => ()
                Err(e) => return Err(e)
              }
            }
            @gzip.NeedMoreInput =>
              return werr(
                "WACZ Range gzip slice failed decompression: truncated RFC 1952 gzip member in \{tg}",
              )
            @gzip.Failed(e) =>
              return werr(
                "WACZ Range gzip slice failed decompression: \{Debug::to_repr(e).to_string()}",
              )
          }
        } else {
          guard starts_with_warc_magic(sl) else {
            return werr(
              "WACZ Range slice for plain WARC does not begin with WARC/: \{tg}",
            )
          }
          match check_slice(sl, tg) {
            Ok(_) => ()
            Err(e) => return Err(e)
          }
        }
        vs[sk] = true
        rn = rn + 1
      }
      cn = cn + 1
    }
  }

  Ok({
    wacz_version: wv,
    title,
    entry_count: z.entries().length(),
    resource_count: rs.length(),
    archive_paths: ap,
    index_paths: ip,
    page_count: pn,
    cdxj_entry_count: cn,
    range_verified_records: rn,
    datapackage_json: dpt,
    datapackage_digest_json: ddt,
    pages_jsonl: pt,
    cdxj_text: ct,
  })
}
