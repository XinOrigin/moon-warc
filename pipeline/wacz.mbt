///|
/// Frictionless Data & WebRecorder WACZ 1.1.1 manifest artifacts generated for a `.warc.gz` archive.
#derive(Eq, Debug)
pub(all) struct WaczManifests {
  datapackage_json : String
  datapackage_digest_json : String
  cdxj_text : String
}

///|
fn write_wacz_resource_json(
  sb : StringBuilder,
  name : String,
  path : String,
  raw_bytes : BytesView,
) -> Unit {
  let hash_str = "sha256:" + @digest.hex_encode(@digest.sha256(raw_bytes))
  sb.write_char('{')
  let mut first = true
  first = write_json_str_field(sb, first, "name", name)
  first = write_json_str_field(sb, first, "path", path)
  first = write_json_str_field(sb, first, "hash", hash_str)
  first = write_json_int64_field(
    sb,
    first,
    "bytes",
    raw_bytes.length().to_int64(),
  )
  ignore(first)
  sb.write_char('}')
}

///|
fn sanitize_wacz_basename(raw : String, fallback : String) -> String {
  let trimmed = raw.trim().to_owned()
  let mut last_sep = -1
  for i in 0..<trimmed.length() {
    let ch = trimmed[i].to_int()
    if ch == 47 || ch == 92 {
      last_sep = i
    }
  }
  let base = if last_sep >= 0 {
    trimmed[last_sep + 1:trimmed.length()].trim().to_owned()
  } else {
    trimmed
  }
  if base.is_empty() || base == "." || base == ".." {
    return fallback
  }
  for ch in base {
    let c = ch.to_int()
    if c < 32 || c == 127 || (c >= 128 && c <= 159) {
      return fallback
    }
  }
  base
}

///|
fn sanitize_wacz_filename(raw : String) -> String {
  sanitize_wacz_basename(raw, "data.warc.gz")
}

///|
fn wacz_normalize_records(
  records : Array[@codec.WarcRecord],
  warc_gz_bytes : BytesView,
) -> Array[@codec.WarcRecord] {
  match @codec.parse_all_gz(warc_gz_bytes) {
    Ok(parsed) if parsed.length() == records.length() => parsed
    _ => records
  }
}

///|
/// Generates WebRecorder WACZ 1.1.1 specification manifests (`datapackage.json`,
/// `datapackage-digest.json`, and `indexes/index.cdxj`) over `records` and their
/// corresponding compressed `.warc.gz` archive bytes (`warc_gz_bytes`), computing
/// exact lowercase SHA-256 hex digests and byte sizes across archive and index payloads.
pub fn build_wacz_manifests(
  records : Array[@codec.WarcRecord],
  warc_gz_bytes : BytesView,
  warc_filename~ : String = "data.warc.gz",
  title~ : String = "moon-warc archive",
  main_page_url? : String,
  main_page_date? : String,
) -> WaczManifests {
  let clean_warc_name = sanitize_wacz_filename(warc_filename)
  let effective_records = wacz_normalize_records(records, warc_gz_bytes)
  let cdx_body = @cdxj.CdxjIndex::build(
    effective_records,
    filename=clean_warc_name,
  ).format_all()
  let cdxj_text = if cdx_body.is_empty() { "" } else { cdx_body + "\n" }
  let cdxj_bytes = @utf8.encode(cdxj_text)

  let dp = StringBuilder()
  dp.write_char('{')
  let mut first = true
  first = write_json_str_field(dp, first, "profile", "data-package")
  first = write_json_str_field(dp, first, "wacz_version", "1.1.1")
  first = write_json_str_field(dp, first, "title", title)
  match main_page_url {
    Some(u) => first = write_json_str_field(dp, first, "mainPageUrl", u)
    None => ()
  }
  match main_page_date {
    Some(d) => first = write_json_str_field(dp, first, "mainPageDate", d)
    None => ()
  }
  if !first {
    dp.write_char(',')
  }
  write_json_escaped(dp, "resources")
  dp.write_string(":[")
  write_wacz_resource_json(
    dp,
    clean_warc_name,
    "archive/" + clean_warc_name,
    warc_gz_bytes,
  )
  dp.write_char(',')
  write_wacz_resource_json(dp, "index.cdxj", "indexes/index.cdxj", cdxj_bytes)
  dp.write_string("]}")
  let datapackage_json = dp.to_string()

  let dp_hash = "sha256:" +
    @digest.hex_encode(@digest.sha256(@utf8.encode(datapackage_json)))
  let dd = StringBuilder()
  dd.write_char('{')
  let mut dd_first = true
  dd_first = write_json_str_field(dd, dd_first, "path", "datapackage.json")
  dd_first = write_json_str_field(dd, dd_first, "hash", dp_hash)
  ignore(dd_first)
  dd.write_char('}')
  let datapackage_digest_json = dd.to_string()

  { datapackage_json, datapackage_digest_json, cdxj_text, }
}

///|
/// Complete binary WebRecorder WACZ 1.1.1 package output along with its constituent manifests.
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
/// Verified inspection summary returned by `verify_wacz`.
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
fn sanitize_wacz_index_name(raw : String) -> String {
  let base = sanitize_wacz_basename(raw, "index.cdx")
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
    if c >= 65 && c <= 90 {
      sb.write_char(Int32::unsafe_to_char(c + 32))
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
    Some((algo, hex)) =>
      match algo {
        "sha256" => hex == @digest.hex_encode(@digest.sha256(data))
        "md5" => hex == @digest.hex_encode(@digest.md5(data))
        _ => false
      }
    None => false
  }
}

///|
fn wacz_hash_mismatch_message(declared : String, path : String) -> String {
  let lower = ascii_lower_str(declared.trim().to_owned())
  match lower.split_once(":") {
    Some((algo, _)) =>
      match algo {
        "md5" => "WACZ resource MD5 mismatch for \{path}"
        "sha256" => "WACZ resource SHA-256 mismatch for \{path}"
        _ => "WACZ resource unsupported hash algorithm for \{path}"
      }
    None => "WACZ resource missing or malformed hash for \{path}"
  }
}

///|
fn wacz_digest_mismatch_message(declared : String) -> String {
  let lower = ascii_lower_str(declared.trim().to_owned())
  match lower.split_once(":") {
    Some((algo, _)) =>
      match algo {
        "md5" => "datapackage-digest.json MD5 mismatch against datapackage.json"
        "sha256" =>
          "datapackage-digest.json SHA-256 mismatch against datapackage.json"
        _ => "datapackage-digest.json unsupported hash algorithm"
      }
    None => "datapackage-digest.json missing or malformed hash"
  }
}

///|
fn find_substr(haystack : String, needle : String, start : Int32) -> Int32? {
  let hlen = haystack.length()
  let nlen = needle.length()
  if nlen == 0 {
    return Some(start)
  }
  if start < 0 || nlen > hlen - start {
    return None
  }
  let limit = hlen - nlen
  for i in start..<=limit {
    let mut matched = true
    for j in 0..<nlen {
      if haystack[i + j] != needle[j] {
        matched = false
        break
      }
    }
    if matched {
      return Some(i)
    }
  }
  None
}

///|
fn decode_basic_html_entities(raw : String) -> String {
  let sb = StringBuilder()
  let len = raw.length()
  let mut seg_start = 0
  let mut i = 0
  while i < len {
    if raw[i] == '&' {
      let mut repl : Char? = None
      let mut adv = 0
      if i + 5 <= len && raw[i:i + 5] == "&amp;" {
        repl = Some('&')
        adv = 5
      } else if i + 4 <= len && raw[i:i + 4] == "&lt;" {
        repl = Some('<')
        adv = 4
      } else if i + 4 <= len && raw[i:i + 4] == "&gt;" {
        repl = Some('>')
        adv = 4
      } else if i + 6 <= len && raw[i:i + 6] == "&quot;" {
        repl = Some('"')
        adv = 6
      } else if i + 5 <= len && raw[i:i + 5] == "&#39;" {
        repl = Some('\'')
        adv = 5
      }
      match repl {
        Some(ch) => {
          if i > seg_start {
            sb.write_view(raw[seg_start:i])
          }
          sb.write_char(ch)
          i = i + adv
          seg_start = i
          continue
        }
        None => ()
      }
    }
    i = i + 1
  }
  if seg_start < len {
    sb.write_view(raw[seg_start:len])
  }
  sb.to_string()
}

///|
fn collapse_whitespace(raw : String) -> String {
  let sb = StringBuilder()
  let mut in_ws = true
  for ch in raw {
    let c = ch.to_int()
    if c == 32 || c == 9 || c == 10 || c == 13 {
      if !in_ws {
        sb.write_char(' ')
        in_ws = true
      }
    } else {
      sb.write_char(ch)
      in_ws = false
    }
  }
  sb.to_string().trim().to_owned()
}

///|
fn starts_with_at(s : String, pos : Int32, needle : String) -> Bool {
  pos >= 0 &&
  pos + needle.length() <= s.length() &&
  s[pos:pos + needle.length()] == needle
}

///|
fn is_tag_name_delim(s : String, pos : Int32) -> Bool {
  if pos >= s.length() {
    return true
  }
  let c = s[pos].to_int()
  c == 32 || c == 9 || c == 10 || c == 13 || c == 47 || c == 62
}

///|
fn find_tag_end_quote_aware(lower : String, start : Int32) -> Int32? {
  let len = lower.length()
  let mut i = start
  let mut quote = 0
  while i < len {
    let c = lower[i].to_int()
    if quote != 0 {
      if c == quote {
        quote = 0
      }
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
fn find_title_close(lower : String, start : Int32) -> Int32? {
  let len = lower.length()
  let mut pos = start
  while true {
    match find_substr(lower, "</title", pos) {
      Some(p) => {
        let mut j = p + 7
        while j < len {
          let c = lower[j].to_int()
          if c == 32 || c == 9 || c == 10 || c == 13 {
            j = j + 1
          } else {
            break
          }
        }
        if j < len && lower[j] == '>' {
          return Some(p)
        }
        pos = p + 7
      }
      None => return None
    }
  }
  None
}

///|
fn extract_html_title(html_bytes : BytesView) -> String? {
  let text = @utf8.decode_lossy(html_bytes)
  let lower = ascii_lower_str(text)
  let len = lower.length()
  let mut i = 0
  while i < len {
    if lower[i] != '<' {
      i = i + 1
      continue
    }
    if starts_with_at(lower, i, "<!--") {
      match find_substr(lower, "-->", i + 4) {
        Some(p) => {
          i = p + 3
          continue
        }
        None => return None
      }
    }
    if starts_with_at(lower, i, "<script") && is_tag_name_delim(lower, i + 7) {
      match find_substr(lower, "</script>", i + 7) {
        Some(p) => {
          i = p + 9
          continue
        }
        None => return None
      }
    }
    if starts_with_at(lower, i, "<style") && is_tag_name_delim(lower, i + 6) {
      match find_substr(lower, "</style>", i + 6) {
        Some(p) => {
          i = p + 8
          continue
        }
        None => return None
      }
    }
    if starts_with_at(lower, i, "<textarea") && is_tag_name_delim(lower, i + 9) {
      match find_substr(lower, "</textarea>", i + 9) {
        Some(p) => {
          i = p + 11
          continue
        }
        None => return None
      }
    }
    if starts_with_at(lower, i, "<title") && is_tag_name_delim(lower, i + 6) {
      let tag_end = match find_tag_end_quote_aware(lower, i + 6) {
        Some(p) => p
        None => return None
      }
      let close_pos = match find_title_close(lower, tag_end + 1) {
        Some(p) => p
        None => return None
      }
      if close_pos <= tag_end + 1 {
        return None
      }
      let raw_title = text[tag_end + 1:close_pos].to_owned()
      let cleaned = collapse_whitespace(decode_basic_html_entities(raw_title))
      if cleaned.is_empty() {
        return None
      } else {
        return Some(cleaned)
      }
    }
    i = i + 1
  }
  None
}

///|
fn is_html_mime(mime : String) -> Bool {
  let lower = ascii_lower_str(mime.trim().to_owned())
  lower == "text/html" || lower == "application/xhtml+xml"
}

///|
/// Builds a WACZ 1.1.1 `pages/pages.jsonl` document (`json-pages-1.0` header line
/// followed by one JSON object per HTTP 200 HTML response record with RFC 3339 `ts`
/// and optional extracted `<title>`).
pub fn build_wacz_pages_jsonl(records : Array[@codec.WarcRecord]) -> String {
  let sb = StringBuilder()
  sb.write_string(
    "{\"format\":\"json-pages-1.0\",\"id\":\"pages\",\"title\":\"All Pages\"}\n",
  )
  let seen : Map[String, Bool] = Map([])
  for rec in records {
    if rec.header.warc_type() != Some(@header.Response) {
      continue
    }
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
    if resp.status_code != 200 {
      continue
    }
    let mime = resp.content_type_mime().unwrap_or("")
    if !is_html_mime(mime) {
      continue
    }
    let dedup_key = url.length().to_string() + ":" + url + ts
    if seen.contains(dedup_key) {
      continue
    }
    seen[dedup_key] = true
    let title_opt = match @http_payload.extract_entity_body(resp) {
      Ok(ent) => {
        let html_bytes = if ent.length() >= 2 &&
          ent[0] == b'\x1f' &&
          ent[1] == b'\x8b' &&
          remote_has_gzip_content_encoding(resp.headers) {
          match @gzip.decompress(ent[:], max_output_bytes=16777216) {
            Ok(plain) => plain
            Err(_) => ent
          }
        } else {
          ent
        }
        extract_html_title(html_bytes)
      }
      Err(_) => None
    }
    let page_title = match title_opt {
      Some(t) => t
      None => url
    }
    sb.write_char('{')
    let mut first = true
    first = write_json_str_field(sb, first, "url", url)
    first = write_json_str_field(sb, first, "ts", ts)
    first = write_json_str_field(sb, first, "title", page_title)
    ignore(first)
    sb.write_string("}\n")
  }
  sb.to_string()
}

///|
fn pick_wacz_dos_timestamp(
  records : Array[@codec.WarcRecord],
  main_page_date : String?,
) -> (UInt32, UInt32) {
  match main_page_date {
    Some(d) =>
      match @header.WarcDate::parse(d) {
        Ok(wd) =>
          return @zip.dos_date_time(
            wd.year,
            wd.month,
            wd.day,
            wd.hour,
            wd.minute,
            wd.second,
          )
        Err(_) => ()
      }
    None => ()
  }
  for rec in records {
    match rec.header.warc_date() {
      Some(d) =>
        match @header.WarcDate::parse(d) {
          Ok(wd) =>
            return @zip.dos_date_time(
              wd.year,
              wd.month,
              wd.day,
              wd.hour,
              wd.minute,
              wd.second,
            )
          Err(_) => ()
        }
      None => ()
    }
  }
  (0U, @zip.default_dos_date)
}

///|
/// Packages `records` and their multi-member `.warc.gz` bytes into a complete,
/// deterministic WebRecorder WACZ 1.1.1 binary `.wacz` ZIP (`Method=0` `STORE`,
/// `GPFlag=0x0800`, `extra_field_length=0`) directly playable by `ReplayWeb.page` / `wabac.js`.
/// Writes `archive/<warc>`, `indexes/<index>` (default `index.cdx`), `pages/pages.jsonl`,
/// `datapackage.json`, and `datapackage-digest.json`.
pub fn package_wacz(
  records : Array[@codec.WarcRecord],
  warc_gz_bytes : BytesView,
  warc_filename~ : String = "data.warc.gz",
  index_filename~ : String = "index.cdx",
  title~ : String = "moon-warc archive",
  main_page_url? : String,
  main_page_date? : String,
) -> Result[WaczPackage, PipelineError] {
  let clean_warc_name = sanitize_wacz_filename(warc_filename)
  let clean_index_name = sanitize_wacz_index_name(index_filename)
  let warc_entry_path = "archive/" + clean_warc_name
  let index_entry_path = "indexes/" + clean_index_name
  let pages_entry_path = "pages/pages.jsonl"

  let effective_records = wacz_normalize_records(records, warc_gz_bytes)
  let cdx_body = @cdxj.CdxjIndex::build(
    effective_records,
    filename=clean_warc_name,
  ).format_all()
  let cdxj_text = if cdx_body.is_empty() { "" } else { cdx_body + "\n" }
  let cdxj_bytes = @utf8.encode(cdxj_text)
  let pages_jsonl = build_wacz_pages_jsonl(effective_records)
  let pages_bytes = @utf8.encode(pages_jsonl)

  let dp = StringBuilder()
  dp.write_char('{')
  let mut first = true
  first = write_json_str_field(dp, first, "profile", "data-package")
  first = write_json_str_field(dp, first, "wacz_version", "1.1.1")
  first = write_json_str_field(dp, first, "title", title)
  match main_page_url {
    Some(u) => first = write_json_str_field(dp, first, "mainPageUrl", u)
    None => ()
  }
  match main_page_date {
    Some(d) => first = write_json_str_field(dp, first, "mainPageDate", d)
    None => ()
  }
  if !first {
    dp.write_char(',')
  }
  write_json_escaped(dp, "resources")
  dp.write_string(":[")
  write_wacz_resource_json(dp, clean_warc_name, warc_entry_path, warc_gz_bytes)
  dp.write_char(',')
  write_wacz_resource_json(dp, clean_index_name, index_entry_path, cdxj_bytes)
  dp.write_char(',')
  write_wacz_resource_json(dp, "pages.jsonl", pages_entry_path, pages_bytes)
  dp.write_string("]}")
  let datapackage_json = dp.to_string()
  let dp_bytes = @utf8.encode(datapackage_json)

  let dp_hash = "sha256:" + @digest.hex_encode(@digest.sha256(dp_bytes))
  let dd = StringBuilder()
  dd.write_char('{')
  let mut dd_first = true
  dd_first = write_json_str_field(dd, dd_first, "path", "datapackage.json")
  dd_first = write_json_str_field(dd, dd_first, "hash", dp_hash)
  ignore(dd_first)
  dd.write_char('}')
  let datapackage_digest_json = dd.to_string()
  let dd_bytes = @utf8.encode(datapackage_digest_json)

  let (mod_time, mod_date) = pick_wacz_dos_timestamp(
    effective_records, main_page_date,
  )
  let zip_bytes = match
    @zip.encode_store_zip([
      @zip.ZipInputEntry::new(
        warc_entry_path,
        warc_gz_bytes.to_owned(),
        mod_time~,
        mod_date~,
      ),
      @zip.ZipInputEntry::new(
        index_entry_path,
        cdxj_bytes,
        mod_time~,
        mod_date~,
      ),
      @zip.ZipInputEntry::new(
        pages_entry_path,
        pages_bytes,
        mod_time~,
        mod_date~,
      ),
      @zip.ZipInputEntry::new(
        "datapackage.json",
        dp_bytes,
        mod_time~,
        mod_date~,
      ),
      @zip.ZipInputEntry::new(
        "datapackage-digest.json",
        dd_bytes,
        mod_time~,
        mod_date~,
      ),
    ]) {
    Ok(b) => b
    Err(e) =>
      return Err(
        WaczError(
          "failed to encode WACZ ZIP container: \{Debug::to_repr(e).to_string()}",
        ),
      )
  }
  Ok({
    bytes: zip_bytes,
    datapackage_json,
    datapackage_digest_json,
    cdxj_text,
    pages_jsonl,
    warc_entry_path,
    index_entry_path,
    pages_entry_path,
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
fn parse_json_nonneg_num_i64(n : Double, repr : String?) -> Int64? {
  match repr {
    Some(raw) => parse_decimal_i64(raw)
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
    Some(Number(n, repr~)) => parse_json_nonneg_num_i64(n, repr)
    _ => None
  }
}

///|
fn json_get_int64(obj : Map[String, Json], key : String) -> Int64? {
  match obj.get(key) {
    Some(Number(n, repr~)) => parse_json_nonneg_num_i64(n, repr)
    Some(String(s)) => parse_decimal_i64(s)
    _ => None
  }
}

///|
fn parse_decimal_i64(s : String) -> Int64? {
  let trimmed = s.trim().to_owned()
  if trimmed.is_empty() {
    return None
  }
  let mut acc = 0L
  for ch in trimmed {
    let c = ch.to_int()
    if c < 48 || c > 57 {
      return None
    }
    let d = (c - 48).to_int64()
    if acc > (9223372036854775807L - d) / 10L {
      return None
    }
    acc = acc * 10L + d
  }
  Some(acc)
}

///|
fn is_safe_wacz_resource_path(path : String) -> Bool {
  if path.is_empty() || path.has_prefix("/") || path.has_suffix("/") {
    return false
  }
  if path.length() >= 2 &&
    (
      (path[0].to_int() >= 65 && path[0].to_int() <= 90) ||
      (path[0].to_int() >= 97 && path[0].to_int() <= 122)
    ) &&
    path[1].to_int() == 58 {
    return false
  }
  for ch in path {
    let c = ch.to_int()
    if c < 32 || c == 127 || (c >= 128 && c <= 159) || c == 92 {
      return false
    }
  }
  for seg in path.split("/") {
    let s = seg.to_owned()
    if s.is_empty() || s == "." || s == ".." {
      return false
    }
  }
  true
}

///|
fn is_safe_bare_filename(fname : String) -> Bool {
  if fname.is_empty() || fname == "." || fname == ".." {
    return false
  }
  for ch in fname {
    let c = ch.to_int()
    if c < 32 || c == 127 || (c >= 128 && c <= 159) || c == 47 || c == 92 {
      return false
    }
  }
  true
}

///|
fn starts_with_warc_magic(data : BytesView) -> Bool {
  data.length() >= 5 &&
  data[0] == b'W' &&
  data[1] == b'A' &&
  data[2] == b'R' &&
  data[3] == b'C' &&
  data[4] == b'/'
}

///|
fn cdxj_status_valid(co : Map[String, Json]) -> Bool {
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
fn validate_wacz_warc_slice(
  slice : BytesView,
  target_entry : String,
) -> Result[Unit, PipelineError] {
  let limits : @codec.ReaderLimits = {
    max_header_bytes: slice.length(),
    max_payload_bytes: slice.length(),
  }
  match @codec.parse_all(slice, limits~) {
    Ok(recs) if !recs.is_empty() => Ok(())
    Ok(_) =>
      Err(
        WaczError("WACZ Range slice contains no WARC records: \{target_entry}"),
      )
    Err(e) => {
      // py-wacz CDXJ lengths may exclude the trailing CRLFCRLF separator.
      let padded = slice.to_owned() + b"\r\n\r\n"
      match @codec.parse_all(padded[:], limits~) {
        Ok(recs) if !recs.is_empty() => Ok(())
        _ =>
          Err(
            WaczError(
              "WACZ Range slice is not a valid WARC record: \{Debug::to_repr(e).to_string()}: \{target_entry}",
            ),
          )
      }
    }
  }
}

///|
/// Verifies a binary WebRecorder WACZ 1.1.1 container end-to-end in memory:
/// parses the PKWARE ZIP Central Directory, validates all entry paths and CRC-32s,
/// rejects unlisted non-directory files and duplicate resource entries,
/// verifies `datapackage-digest.json` hash over `datapackage.json` (sha256 or md5),
/// verifies every resource's declared hash and byte length (rejecting self-referencing manifests),
/// checks mandatory `pages/pages.jsonl` (`json-pages-1.0`), and performs simulated HTTP Range
/// extraction & Gzip decompression checks against all CDXJ `(offset, length)` pointers.
pub fn verify_wacz(raw : BytesView) -> Result[WaczInspection, PipelineError] {
  let archive = match @zip.ZipArchive::parse(raw) {
    Ok(z) => z
    Err(e) =>
      return Err(
        WaczError(
          "invalid WACZ ZIP container: \{Debug::to_repr(e).to_string()}",
        ),
      )
  }
  let dp_bytes = match archive.extract_view("datapackage.json") {
    Ok(b) => b
    Err(e) =>
      return Err(
        WaczError(
          "missing or corrupt datapackage.json: \{Debug::to_repr(e).to_string()}",
        ),
      )
  }
  let dd_bytes = match archive.extract_view("datapackage-digest.json") {
    Ok(b) => b
    Err(e) =>
      return Err(
        WaczError(
          "missing or corrupt datapackage-digest.json: \{Debug::to_repr(e).to_string()}",
        ),
      )
  }
  let datapackage_json = @utf8.decode(dp_bytes) catch {
    _ => return Err(WaczError("datapackage.json is not valid UTF-8"))
  }
  let datapackage_digest_json = @utf8.decode(dd_bytes) catch {
    _ => return Err(WaczError("datapackage-digest.json is not valid UTF-8"))
  }
  let dd_val = @json.parse(
    datapackage_digest_json,
    reject_duplicate_keys=true,
    preserve_number_repr=true,
  ) catch {
    _ => return Err(WaczError("datapackage-digest.json is not valid JSON"))
  }
  let dd_obj = match dd_val {
    Object(m) => m
    _ => return Err(WaczError("datapackage-digest.json must be a JSON object"))
  }
  if json_get_string(dd_obj, "path") != Some("datapackage.json") {
    return Err(
      WaczError("datapackage-digest.json path must be \"datapackage.json\""),
    )
  }
  match json_get_string(dd_obj, "hash") {
    Some(h) if wacz_hash_matches(h, dp_bytes) => ()
    Some(h) => return Err(WaczError(wacz_digest_mismatch_message(h)))
    None =>
      return Err(WaczError("datapackage-digest.json missing or malformed hash"))
  }

  let dp_val = @json.parse(
    datapackage_json,
    reject_duplicate_keys=true,
    preserve_number_repr=true,
  ) catch {
    _ => return Err(WaczError("datapackage.json is not valid JSON"))
  }
  let dp_obj = match dp_val {
    Object(m) => m
    _ => return Err(WaczError("datapackage.json must be a JSON object"))
  }
  if json_get_string(dp_obj, "profile") != Some("data-package") {
    return Err(WaczError("datapackage.json profile must be \"data-package\""))
  }
  let wacz_version = match json_get_string(dp_obj, "wacz_version") {
    Some(v) if !v.trim().is_empty() => v
    _ => return Err(WaczError("datapackage.json missing wacz_version"))
  }
  let title = match dp_obj.get("title") {
    None => None
    Some(String(t)) => Some(t)
    Some(_) => return Err(WaczError("datapackage.json title must be a string"))
  }
  match dp_obj.get("mainPageUrl") {
    None => ()
    Some(String(u)) if !u.trim().is_empty() => ()
    Some(_) =>
      return Err(
        WaczError("datapackage.json mainPageUrl must be a non-empty string"),
      )
  }
  match dp_obj.get("mainPageDate") {
    None => ()
    Some(String(d)) if !d.trim().is_empty() => ()
    Some(_) =>
      return Err(
        WaczError("datapackage.json mainPageDate must be a non-empty string"),
      )
  }
  let resources = match dp_obj.get("resources") {
    Some(Array(arr)) if !arr.is_empty() => arr
    _ => return Err(WaczError("datapackage.json missing non-empty resources"))
  }

  let archive_paths : Array[String] = []
  let index_paths : Array[String] = []
  let index_texts : Array[String] = []
  let seen_paths : Map[String, Bool] = Map([])
  let accounted_paths : Map[String, Bool] = Map([])
  accounted_paths["datapackage.json"] = true
  accounted_paths["datapackage-digest.json"] = true
  let verified_archive_paths : Map[String, Bool] = Map([])
  let verified_deflate_archives : Map[String, BytesView] = Map([])
  let mut pages_jsonl = ""
  let mut has_pages_jsonl = false
  let mut cdxj_text = ""
  let mut page_count = 0
  let mut cumulative_index_bytes = 0L

  for item in resources {
    let robj = match item {
      Object(m) => m
      _ =>
        return Err(
          WaczError("datapackage resource entry must be a JSON object"),
        )
    }
    match json_get_string(robj, "name") {
      Some(n) if !n.trim().is_empty() => ()
      _ => return Err(WaczError("datapackage resource missing name"))
    }
    let path = match json_get_string(robj, "path") {
      Some(p) if !p.is_empty() => p
      _ => return Err(WaczError("datapackage resource missing path"))
    }
    if !is_safe_wacz_resource_path(path) {
      return Err(WaczError("invalid WACZ resource path: \{path}"))
    }
    if path == "datapackage.json" || path == "datapackage-digest.json" {
      return Err(WaczError("datapackage.json resources must not list \{path}"))
    }
    if seen_paths.contains(path) {
      return Err(
        WaczError("duplicate WACZ resource path in datapackage.json: \{path}"),
      )
    }
    seen_paths[path] = true
    accounted_paths[path] = true
    let extract_limit = if path.has_prefix("archive/") {
      match archive.find(path) {
        Some(m) if m.compression_method == 0 => raw.length()
        _ => 67108864
      }
    } else {
      67108864
    }
    let data = match
      archive.extract_view(path, max_output_bytes=extract_limit) {
      Ok(b) => b
      Err(e) =>
        return Err(
          WaczError(
            "failed extracting WACZ resource \{path}: \{Debug::to_repr(e).to_string()}",
          ),
        )
    }
    match json_get_strict_uint_i64(robj, "bytes") {
      Some(exp_bytes) if exp_bytes == data.length().to_int64() => ()
      Some(_) =>
        return Err(WaczError("WACZ resource byte size mismatch for \{path}"))
      None =>
        return Err(
          WaczError(
            "WACZ resource missing or non-numeric bytes field for \{path}",
          ),
        )
    }
    match json_get_string(robj, "hash") {
      Some(h) if wacz_hash_matches(h, data) => ()
      Some(h) => return Err(WaczError(wacz_hash_mismatch_message(h, path)))
      None => return Err(WaczError("WACZ resource missing hash for \{path}"))
    }
    if path.has_prefix("archive/") {
      archive_paths.push(path)
      verified_archive_paths[path] = true
      match archive.find(path) {
        Some(m) if m.compression_method != 0 =>
          verified_deflate_archives[path] = data
        _ => ()
      }
    } else if path.has_prefix("indexes/") {
      index_paths.push(path)
      let lower_path = ascii_lower_str(path)
      let max_idx_bytes = 134217728L
      let rem_idx_bytes = max_idx_bytes - cumulative_index_bytes
      if rem_idx_bytes < 0L {
        return Err(
          WaczError(
            "cumulative uncompressed WACZ index bytes exceed limit (134217728)",
          ),
        )
      }
      let idx_raw_opt : BytesView? = if lower_path.has_suffix(".cdx") ||
        lower_path.has_suffix(".cdxj") {
        if data.length().to_int64() > rem_idx_bytes {
          return Err(
            WaczError(
              "cumulative uncompressed WACZ index bytes exceed limit (134217728)",
            ),
          )
        }
        cumulative_index_bytes = cumulative_index_bytes +
          data.length().to_int64()
        Some(data)
      } else if lower_path.has_suffix(".cdx.gz") ||
        lower_path.has_suffix(".cdxj.gz") {
        match @gzip.decompress(data, max_output_bytes=rem_idx_bytes.to_int()) {
          Ok(plain) => {
            if plain.length().to_int64() > rem_idx_bytes {
              return Err(
                WaczError(
                  "cumulative uncompressed WACZ index bytes exceed limit (134217728)",
                ),
              )
            }
            cumulative_index_bytes = cumulative_index_bytes +
              plain.length().to_int64()
            Some(plain[:])
          }
          Err(e) =>
            return Err(
              WaczError(
                "failed decompressing WACZ index \{path}: \{Debug::to_repr(e).to_string()}",
              ),
            )
        }
      } else {
        if data.length().to_int64() > rem_idx_bytes {
          return Err(
            WaczError(
              "cumulative uncompressed WACZ index bytes exceed limit (134217728)",
            ),
          )
        }
        cumulative_index_bytes = cumulative_index_bytes +
          data.length().to_int64()
        None
      }
      match idx_raw_opt {
        Some(idx_bytes) => {
          let idx_str = @utf8.decode(idx_bytes) catch {
            _ => return Err(WaczError("WACZ index \{path} is not valid UTF-8"))
          }
          index_texts.push(idx_str)
          if cdxj_text.is_empty() {
            cdxj_text = idx_str
          }
        }
        None => ()
      }
    } else if path == "pages/pages.jsonl" {
      has_pages_jsonl = true
      let pstr = @utf8.decode(data) catch {
        _ => return Err(WaczError("pages/pages.jsonl is not valid UTF-8"))
      }
      pages_jsonl = pstr
      let mut line_no = 0
      for raw_line in pstr.split("\n") {
        let line = raw_line.trim().to_owned()
        if line.is_empty() {
          continue
        }
        let jv = @json.parse(
          line,
          reject_duplicate_keys=true,
          preserve_number_repr=true,
        ) catch {
          _ =>
            return Err(
              WaczError(
                "invalid JSON in pages/pages.jsonl line \{line_no.to_string()}",
              ),
            )
        }
        let jo = match jv {
          Object(m) => m
          _ =>
            return Err(
              WaczError(
                "pages/pages.jsonl line \{line_no.to_string()} must be a JSON object",
              ),
            )
        }
        if line_no == 0 {
          if json_get_string(jo, "format") != Some("json-pages-1.0") {
            return Err(
              WaczError(
                "pages/pages.jsonl header missing format=json-pages-1.0",
              ),
            )
          }
        } else {
          let url_ok = match json_get_string(jo, "url") {
            Some(u) if !u.trim().is_empty() => true
            _ => false
          }
          let ts_ok = match json_get_string(jo, "ts") {
            Some(t) if !t.trim().is_empty() => true
            _ => false
          }
          if !url_ok || !ts_ok {
            return Err(
              WaczError(
                "pages/pages.jsonl entry missing non-empty url/ts at line \{line_no.to_string()}",
              ),
            )
          }
          match jo.get("title") {
            None => ()
            Some(String(_)) => ()
            Some(_) =>
              return Err(
                WaczError(
                  "pages/pages.jsonl title must be a string at line \{line_no.to_string()}",
                ),
              )
          }
          page_count = page_count + 1
        }
        line_no = line_no + 1
      }
      if line_no == 0 {
        return Err(WaczError("pages/pages.jsonl must contain header line"))
      }
    }
  }

  // Reject any unlisted non-directory file inside the ZIP container (prevents unhashed smuggling)
  for entry in archive.entries() {
    if accounted_paths.contains(entry.name) {
      continue
    }
    let is_empty_dir = entry.name.has_suffix("/") &&
      entry.compression_method == 0 &&
      entry.compressed_size == 0L &&
      entry.uncompressed_size == 0L
    if !is_empty_dir {
      return Err(
        WaczError(
          "unlisted file in WACZ ZIP not accounted for in datapackage.json: \{entry.name}",
        ),
      )
    }
  }

  if archive_paths.is_empty() {
    return Err(WaczError("WACZ datapackage has no archive/ resources"))
  }
  if index_paths.is_empty() || index_texts.is_empty() {
    return Err(
      WaczError("WACZ datapackage has no valid CDX/CDXJ index resources"),
    )
  }
  if !has_pages_jsonl {
    return Err(
      WaczError("WACZ datapackage missing required pages/pages.jsonl resource"),
    )
  }

  // Validate ALL CDXJ index files and perform simulated ReplayWeb.page HTTP Range extraction checks
  let mut cdxj_entry_count = 0
  let mut range_verified_records = 0
  let verified_slices : Map[String, Bool] = Map([])
  for idx_body in index_texts {
    for raw_line in idx_body.split("\n") {
      let line = raw_line.trim().to_owned()
      if line.is_empty() || line.has_prefix("!") {
        continue
      }
      let (surt, rest1) = match line.split_once(" ") {
        Some(p) => p
        None => return Err(WaczError("malformed CDXJ line in WACZ index"))
      }
      if surt.is_empty() {
        return Err(WaczError("malformed CDXJ line in WACZ index"))
      }
      let (ts, json_v) = match rest1.trim_start().split_once(" ") {
        Some(p) => p
        None => return Err(WaczError("malformed CDXJ line in WACZ index"))
      }
      let ts_str = ts.to_owned()
      if ts_str.is_empty() || ts_str.has_prefix("{") {
        return Err(WaczError("malformed CDXJ line in WACZ index"))
      }
      let json_part = json_v.trim().to_owned()
      let cv = @json.parse(
        json_part,
        reject_duplicate_keys=true,
        preserve_number_repr=true,
      ) catch {
        _ => return Err(WaczError("invalid JSON payload in WACZ CDXJ line"))
      }
      let co = match cv {
        Object(m) => m
        _ => return Err(WaczError("CDXJ JSON payload must be an object"))
      }
      match json_get_string(co, "url") {
        Some(u) if !u.trim().is_empty() => ()
        _ => return Err(WaczError("CDXJ line missing url"))
      }
      if !cdxj_status_valid(co) {
        return Err(WaczError("CDXJ line has invalid status field"))
      }
      let fname = match json_get_string(co, "filename") {
        Some(f) if !f.is_empty() => f
        _ => return Err(WaczError("CDXJ line missing filename"))
      }
      if !is_safe_bare_filename(fname) {
        return Err(
          WaczError(
            "CDXJ filename must be a safe bare basename without path prefix: \{fname}",
          ),
        )
      }
      let target_entry = "archive/" + fname
      if !verified_archive_paths.contains(target_entry) {
        return Err(
          WaczError(
            "CDXJ filename references archive not verified in datapackage.json: \{target_entry}",
          ),
        )
      }
      let meta = match archive.find(target_entry) {
        Some(m) => m
        None =>
          return Err(
            WaczError(
              "CDXJ filename references missing WACZ archive entry: \{target_entry}",
            ),
          )
      }
      let off = match json_get_int64(co, "offset") {
        Some(v) => v
        None => return Err(WaczError("CDXJ line missing or invalid offset"))
      }
      let len = match json_get_int64(co, "length") {
        Some(v) => v
        None => return Err(WaczError("CDXJ line missing or invalid length"))
      }
      if off < 0L || len <= 0L {
        return Err(
          WaczError(
            "CDXJ range offset/length must satisfy offset >= 0 and length > 0 for \{target_entry}",
          ),
        )
      }
      let slice = if meta.compression_method == 0 {
        match archive.read_range_view(target_entry, off, len) {
          Ok(s) => s
          Err(e) =>
            return Err(
              WaczError(
                "WACZ Range read failed for \{target_entry}: \{Debug::to_repr(e).to_string()}",
              ),
            )
        }
      } else {
        match verified_deflate_archives.get(target_entry) {
          Some(full) => {
            let full_len = full.length().to_int64()
            if off > full_len || len > full_len - off {
              return Err(
                WaczError(
                  "WACZ CDXJ range out of bounds for deflated archive \{target_entry}",
                ),
              )
            }
            let st = off.to_int()
            full[st:st + len.to_int()]
          }
          None =>
            return Err(
              WaczError(
                "missing extracted buffer for deflated WACZ archive \{target_entry}",
              ),
            )
        }
      }
      let slice_key = "\{target_entry}:\{off.to_string()}:\{len.to_string()}"
      if verified_slices.contains(slice_key) {
        range_verified_records = range_verified_records + 1
      } else {
        let is_gz_path = ascii_lower_str(target_entry).has_suffix(".gz")
        let slice_has_gz_magic = slice.length() >= 2 &&
          slice[0] == b'\x1f' &&
          slice[1] == b'\x8b'
        if is_gz_path && !slice_has_gz_magic {
          return Err(
            WaczError(
              "WACZ Range slice for .gz archive lacks RFC 1952 magic bytes: \{target_entry}",
            ),
          )
        }
        if slice_has_gz_magic {
          match
            @gzip.try_decompress_member(slice, max_member_output_bytes=67108864) {
            @gzip.Parsed(gz_m, next_pos) => {
              if next_pos != slice.length() {
                return Err(
                  WaczError(
                    "WACZ Range gzip slice contains trailing bytes or multiple gzip members (\{next_pos.to_string()} != \{slice.length().to_string()}): \{target_entry}",
                  ),
                )
              }
              if !starts_with_warc_magic(gz_m.uncompressed[:]) {
                return Err(
                  WaczError(
                    "WACZ Range decompressed slice does not begin with WARC/: \{target_entry}",
                  ),
                )
              }
              match
                validate_wacz_warc_slice(gz_m.uncompressed[:], target_entry) {
                Ok(_) => ()
                Err(e) => return Err(e)
              }
              verified_slices[slice_key] = true
              range_verified_records = range_verified_records + 1
            }
            @gzip.NeedMoreInput =>
              return Err(
                WaczError(
                  "WACZ Range gzip slice failed decompression: truncated RFC 1952 gzip member in \{target_entry}",
                ),
              )
            @gzip.Failed(e) =>
              return Err(
                WaczError(
                  "WACZ Range gzip slice failed decompression: \{Debug::to_repr(e).to_string()}",
                ),
              )
          }
        } else {
          if !starts_with_warc_magic(slice) {
            return Err(
              WaczError(
                "WACZ Range slice for plain WARC does not begin with WARC/: \{target_entry}",
              ),
            )
          }
          match validate_wacz_warc_slice(slice, target_entry) {
            Ok(_) => ()
            Err(e) => return Err(e)
          }
          verified_slices[slice_key] = true
          range_verified_records = range_verified_records + 1
        }
      }
      cdxj_entry_count = cdxj_entry_count + 1
    }
  }

  Ok({
    wacz_version,
    title,
    entry_count: archive.entries().length(),
    resource_count: resources.length(),
    archive_paths,
    index_paths,
    page_count,
    cdxj_entry_count,
    range_verified_records,
    datapackage_json,
    datapackage_digest_json,
    pages_jsonl,
    cdxj_text,
  })
}
