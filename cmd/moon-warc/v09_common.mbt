///|
fn jd(v : Double) -> String {
  if v.is_nan() || v.is_inf() {
    "0"
  } else {
    let r = (v * 1000000.0).round() / 1000000.0
    if r == 0.0 {
      "0"
    } else {
      r.to_string()
    }
  }
}

///|
fn ojd(v : Double?) -> String {
  match v {
    Some(x) => jd(x)
    None => "null"
  }
}

///|
fn jbool(b : Bool) -> String {
  if b {
    "true"
  } else {
    "false"
  }
}

///|
fn pad_int(v : Int64, width : Int32) -> String {
  v.to_string().pad_start(width, '0')
}

///|
fn civil_from_days(z0 : Int64) -> (Int64, Int64, Int64) {
  let z = z0 + 719468L
  let era = if z >= 0L { z / 146097L } else { (z - 146096L) / 146097L }
  let doe = z - era * 146097L
  let yoe = (doe - doe / 1460L + doe / 36524L - doe / 146096L) / 365L
  let y = yoe + era * 400L
  let doy = doe - (365L * yoe + yoe / 4L - yoe / 100L)
  let mp = (5L * doy + 2L) / 153L
  let d = doy - (153L * mp + 2L) / 5L + 1L
  let m = if mp < 10L { mp + 3L } else { mp - 9L }
  (if m <= 2L { y + 1L } else { y }, m, d)
}

///|
fn iso8601_utc(ms : UInt64) -> String {
  let total = ms.reinterpret_as_int64()
  let secs = total / 1000L
  let millis = total % 1000L
  let days = secs / 86400L
  let rem = secs % 86400L
  let hour = rem / 3600L
  let minute = rem % 3600L / 60L
  let second = rem % 60L
  let (y, m, d) = civil_from_days(days)
  pad_int(y, 4) +
  "-" +
  pad_int(m, 2) +
  "-" +
  pad_int(d, 2) +
  "T" +
  pad_int(hour, 2) +
  ":" +
  pad_int(minute, 2) +
  ":" +
  pad_int(second, 2) +
  "." +
  pad_int(millis, 3) +
  "Z"
}

///|
fn strip_control(s : String) -> String {
  let sb = StringBuilder()
  for ch in s {
    let c = ch.to_int()
    if c >= 0x20 && c != 0x7F {
      sb.write_char(ch)
    }
  }
  sb.to_string()
}

///|
fn base64_encode(data : BytesView) -> String {
  let alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
  let sb = StringBuilder()
  let n = data.length()
  let mut i = 0
  while i + 3 <= n {
    let b0 = data[i].to_int()
    let b1 = data[i + 1].to_int()
    let b2 = data[i + 2].to_int()
    sb.write_char(alphabet.get_char((b0 >> 2) & 0x3f).unwrap())
    sb.write_char(
      alphabet.get_char(((b0 & 0x03) << 4) | ((b1 >> 4) & 0x0f)).unwrap(),
    )
    sb.write_char(
      alphabet.get_char(((b1 & 0x0f) << 2) | ((b2 >> 6) & 0x03)).unwrap(),
    )
    sb.write_char(alphabet.get_char(b2 & 0x3f).unwrap())
    i += 3
  }
  let rem = n - i
  if rem == 1 {
    let b0 = data[i].to_int()
    sb.write_char(alphabet.get_char((b0 >> 2) & 0x3f).unwrap())
    sb.write_char(alphabet.get_char((b0 & 0x03) << 4).unwrap())
    sb.write_string("==")
  } else if rem == 2 {
    let b0 = data[i].to_int()
    let b1 = data[i + 1].to_int()
    sb.write_char(alphabet.get_char((b0 >> 2) & 0x3f).unwrap())
    sb.write_char(
      alphabet.get_char(((b0 & 0x03) << 4) | ((b1 >> 4) & 0x0f)).unwrap(),
    )
    sb.write_char(alphabet.get_char((b1 & 0x0f) << 2).unwrap())
    sb.write_char('=')
  }
  sb.to_string()
}

///|
fn crockford32_16(bytes : BytesView) -> String {
  let alphabet = "0123456789ABCDEFGHJKMNPQRSTVWXYZ"
  let sb = StringBuilder()
  let mut acc = 0UL
  let mut bits = 0
  let n = bytes.length().min(16)
  for i in 0..<n {
    acc = (acc << 8) | bytes[i].to_uint().to_uint64()
    bits += 8
    while bits >= 5 {
      bits -= 5
      let idx = ((acc >> bits) & 0x1fUL).to_int()
      sb.write_char(alphabet.get_char(idx).unwrap())
      if bits == 0 {
        acc = 0UL
      } else {
        acc = acc & ((1UL << bits) - 1UL)
      }
    }
  }
  if bits > 0 {
    let idx = ((acc << (5 - bits)) & 0x1fUL).to_int()
    sb.write_char(alphabet.get_char(idx).unwrap())
  }
  sb.to_string()
}

///|
fn utf8_prefix_len(data : BytesView, max_bytes : Int32) -> Int32 {
  let n = data.length()
  if max_bytes >= n {
    return n
  }
  if max_bytes <= 0 {
    return 0
  }
  let bound = max_bytes
  let mut lead = bound - 1
  while lead >= 0 && bound - lead <= 4 && (data[lead].to_int() & 0xC0) == 0x80 {
    lead -= 1
  }
  if lead < 0 {
    return 0
  }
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
  bound
}

///|
fn sha256_hex(data : BytesView) -> String {
  @digest.hex_encode(@digest.sha256(data))
}

///|
fn sha256_prefixed(data : BytesView) -> String {
  "sha256:" + sha256_hex(data)
}

///|
fn snapshot_id_for(
  archive_id : String,
  offset : Int64,
  length : Int64,
) -> String {
  let input = archive_id +
    "\u0000" +
    offset.to_string() +
    "\u0000" +
    length.to_string()
  let hash = @digest.sha256(@utf8.encode(input))
  "snap_" + crockford32_16(hash[:16])
}

///|
fn cluster_id_for(record_id : String) -> String {
  let hash = @digest.sha256(@utf8.encode(record_id))
  "clu_" + crockford32_16(hash[:16])
}

///|
fn request_id_for(inputs_hash : String, generated_at : String) -> String {
  let hash = @digest.sha256(@utf8.encode(inputs_hash + "\u0000" + generated_at))
  "req_" + crockford32_16(hash[:16])
}

///|
fn normalize_sha(s : String) -> String {
  let t = s.trim().to_owned().to_lower()
  if t.has_prefix("sha256:") {
    t[7:].to_owned()
  } else {
    t
  }
}

///|
fn parse_i64_opt(s : String) -> Int64? {
  let t = s.trim().to_owned()
  if t.is_empty() {
    return None
  }
  let v = @string.parse_int64(t) catch { _ => return None }
  Some(v)
}

///|
fn parse_double_opt(s : String) -> Double? {
  let t = s.trim().to_owned()
  if t.is_empty() {
    return None
  }
  let v = @string.parse_double(t) catch { _ => return None }
  Some(v)
}

///|
fn parse_hex_u64(s : String) -> UInt64? {
  let t = s.trim().to_owned()
  match @digest.hex_decode(t) {
    Ok(bytes) =>
      if bytes.length() == 8 {
        let mut v = 0UL
        for b in bytes {
          v = (v << 8) | b.to_uint().to_uint64()
        }
        Some(v)
      } else {
        None
      }
    Err(_) => None
  }
}

///|
fn jstr_opt(m : Map[String, Json], k : String) -> String? {
  match m.get(k) {
    Some(Json::String(s)) => Some(s)
    _ => None
  }
}

///|
fn jstr_or(m : Map[String, Json], k : String, d : String) -> String {
  jstr_opt(m, k).unwrap_or(d)
}

///|
fn jint64_opt(m : Map[String, Json], k : String) -> Int64? {
  match m.get(k) {
    Some(Json::Number(n, repr=Some(r))) =>
      match parse_i64_opt(r) {
        Some(v) => Some(v)
        None => Some(n.to_int64())
      }
    Some(Json::Number(n, ..)) => Some(n.to_int64())
    Some(Json::String(s)) => parse_i64_opt(s)
    _ => None
  }
}

///|
fn jdouble_opt(m : Map[String, Json], k : String) -> Double? {
  match m.get(k) {
    Some(Json::Number(n, ..)) => Some(n)
    Some(Json::String(s)) => parse_double_opt(s)
    _ => None
  }
}

///|
fn strip_mime_params(s : String) -> String? {
  let m = s.split(";").collect()[0].trim().to_owned()
  if m.is_empty() {
    None
  } else {
    Some(m.to_lower())
  }
}

///|
fn domain_of_url(url : String) -> String {
  if url.is_empty() {
    return "unknown"
  }
  match @surt.parse_uri(url) {
    Ok(u) => if u.host.is_empty() { "unknown" } else { u.host }
    Err(_) => "unknown"
  }
}

///|
fn percentile_sorted(sorted : Array[Double], p : Double) -> Double {
  let n = sorted.length()
  if n == 0 {
    return 0.0
  }
  if n == 1 {
    return sorted[0]
  }
  let rank = p * (n - 1).to_double()
  let lo = rank.to_int()
  let hi = if lo + 1 < n { lo + 1 } else { lo }
  let frac = rank - lo.to_double()
  sorted[lo] * (1.0 - frac) + sorted[hi] * frac
}

///|
fn report_data_error(json : Bool, msg : String) -> Int32 {
  if json {
    println("{\"ok\":false,\"error\":" + q(msg) + "}")
  }
  eprintln("error: " + msg)
  1
}

///|
fn logical_offsets(records : Array[@codec.WarcRecord]) -> Array[Int64] {
  let out : Array[Int64] = []
  let mut off = 0L
  for rec in records {
    out.push(off)
    off += rec.logical_length
  }
  out
}

///|
fn utf8_len(s : String) -> Int32 {
  @utf8.encode(s).length()
}

///|
fn truncate_chars(s : String, max_chars : Int32) -> String {
  if s.char_length() <= max_chars {
    return s
  }
  let sb = StringBuilder()
  let mut n = 0
  for ch in s {
    if n >= max_chars {
      break
    }
    sb.write_char(ch)
    n += 1
  }
  sb.to_string()
}

///|
struct CorpusRecord {
  line : String
  fields : Map[String, Json]
}

///|
struct CorpusDoc {
  line : String
  record_id : String
  url : String
  title : String?
  language : String
  text : String
  char_count : Int32
  word_count : Int32
  alpha_ratio : Double
  duplicate_line_ratio : Double
  unique_token_ratio : Double
  quality_score : Double
  content_sha256 : String
  simhash : String
  link_count : Int32?
}

///|
fn parse_corpus_records_from_text(
  text : String,
  source : String,
) -> Array[CorpusRecord] raise CliError {
  let out : Array[CorpusRecord] = []
  let lines = text.split("\n").to_array()
  for i, raw in lines {
    let line = raw.trim_end(chars="\r").to_owned()
    if line.trim().is_empty() {
      continue
    }
    let parsed = @json.parse(line, preserve_number_repr=true) catch {
      err =>
        raise Data(
          "invalid JSON in '\{source}' at line \{i + 1}: \{err.to_string()}",
        )
    }
    match parsed {
      Json::Object(fields) => out.push({ line, fields, })
      _ =>
        raise Data(
          "invalid corpus JSONL in '\{source}' at line \{i + 1}: expected a JSON object",
        )
    }
  }
  out
}

///|
fn corpus_doc_from_record(rec : CorpusRecord) -> CorpusDoc {
  let m = rec.fields
  let text = jstr_or(m, "text", "")
  let url = jstr_or(m, "url", "")
  let char_count = jint64_opt(m, "char_count")
    .map(v => v.to_int())
    .unwrap_or(text.char_length())
  let word_count = jint64_opt(m, "word_count").map(v => v.to_int()).unwrap_or(0)
  let alpha_ratio = jdouble_opt(m, "alpha_ratio").unwrap_or(0.0)
  let duplicate_line_ratio = jdouble_opt(m, "duplicate_line_ratio").unwrap_or(
    0.0,
  )
  let unique_token_ratio = jdouble_opt(m, "unique_token_ratio").unwrap_or(0.0)
  let quality_score = jdouble_opt(m, "quality_score").unwrap_or(0.0)
  let content_sha256 = match jstr_opt(m, "content_sha256") {
    Some(s) => normalize_sha(s)
    None => sha256_hex(@utf8.encode(text))
  }
  let simhash = jstr_or(m, "simhash", "")
  let link_count = jint64_opt(m, "link_count").map(v => v.to_int())
  {
    line: rec.line,
    record_id: jstr_or(m, "record_id", ""),
    url,
    title: jstr_opt(m, "title"),
    language: jstr_or(m, "language", ""),
    text,
    char_count,
    word_count,
    alpha_ratio,
    duplicate_line_ratio,
    unique_token_ratio,
    quality_score,
    content_sha256,
    simhash,
    link_count,
  }
}

///|
async fn load_corpus_records(
  path : String,
) -> Array[CorpusRecord] raise CliError {
  let bytes = read_file_bytes(path)
  let text = @utf8.decode(bytes) catch {
    _ => raise Data("invalid UTF-8 in corpus file '\{path}'")
  }
  parse_corpus_records_from_text(text, path)
}

///|
async fn load_corpus_docs(path : String) -> Array[CorpusDoc] raise CliError {
  load_corpus_records(path).map(corpus_doc_from_record)
}

///|
fn doc_simhash_fp(doc : CorpusDoc) -> UInt64? {
  if !doc.simhash.is_empty() {
    match parse_hex_u64(doc.simhash) {
      Some(v) => return Some(v)
      None => ()
    }
  }
  @corpus.simhash64_opt(doc.text, shingle_size=3)
}
