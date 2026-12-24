///|
#derive(Eq, Debug)
pub(all) enum DedupMode {
  ExactOnly
  SimHash(Int32)
  MinHash(Double)
  Hybrid(Int32, Double)
}

///|
#derive(Eq, Debug)
pub(all) struct CorpusConfig {
  min_chars : Int32
  max_chars : Int32
  min_alpha_ratio : Double
  max_duplicate_line_ratio : Double
  min_unique_token_ratio : Double
  allowed_languages : Array[String]?
  dedup_mode : DedupMode
  keep_http_status_min : Int32
  keep_http_status_max : Int32
  max_html_scan_bytes : Int32
  quality_profile : QualityFilterProfile
}

///|
pub fn CorpusConfig::default() -> CorpusConfig {
  {
    min_chars: 80,
    max_chars: 500000,
    min_alpha_ratio: 0.50,
    max_duplicate_line_ratio: 0.40,
    min_unique_token_ratio: 0.25,
    allowed_languages: None,
    dedup_mode: Hybrid(3, 0.8),
    keep_http_status_min: 200,
    keep_http_status_max: 299,
    max_html_scan_bytes: 1048576,
    quality_profile: Basic,
  }
}

///|
#derive(Eq, Debug)
pub(all) struct CorpusDocument {
  record_id : String
  url : String
  surt : String
  date : String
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
  warc_offset : Int64
  warc_length : Int64
}

///|
#derive(Eq, Debug)
pub(all) struct CorpusStats {
  total_records : Int32
  html_candidates : Int32
  kept_documents : Int32
  dropped_non_html : Int32
  dropped_http_status : Int32
  dropped_too_short : Int32
  dropped_low_quality : Int32
  dropped_language : Int32
  dropped_exact_dup : Int32
  dropped_near_dup : Int32
  total_input_bytes : Int64
  total_output_chars : Int64
}

///|
#derive(Eq, Debug)
pub(all) enum CorpusDecision {
  Kept(CorpusDocument)
  DroppedNonHtml
  DroppedHttpStatus(Int32)
  DroppedTooShort(Int32)
  DroppedLowQuality(String)
  DroppedLanguage(String)
  DroppedExactDup(String)
  DroppedNearDup(String)
}

///|
#derive(Eq, Debug)
pub(all) struct CorpusResult {
  documents : Array[CorpusDocument]
  stats : CorpusStats
}

///|
struct CorpusPipeline {
  config : CorpusConfig
  documents : Array[CorpusDocument]
  seen_sha256 : Map[String, String]
  simhash_index : SimHashIndex
  minhash_index : MinHashLshIndex
  unsupported_encodings : Map[String, Int32]
  mut total_records : Int32
  mut html_candidates : Int32
  mut kept_documents : Int32
  mut dropped_non_html : Int32
  mut dropped_http_status : Int32
  mut dropped_too_short : Int32
  mut dropped_low_quality : Int32
  mut dropped_language : Int32
  mut dropped_exact_dup : Int32
  mut dropped_near_dup : Int32
  mut total_input_bytes : Int64
  mut total_output_chars : Int64
}

///|
fn script_index(c : Int32) -> Int32 {
  match c {
    0x4E00..<=0x9FFF
    | 0x3400..<=0x4DBF
    | 0xF900..<=0xFAFF
    | 0x20000..<=0x2A6DF => 0
    0x3041..<=0x3096 | 0x30A1..<=0x30FA | 0x31F0..<=0x31FF | 0xFF66..<=0xFF9F =>
      1
    0xAC00..<=0xD7AF | 0x1100..<=0x11FF | 0x3130..<=0x318F => 2
    65..<=90
    | 97..<=122
    | 0x00C0..<=0x00D6
    | 0x00D8..<=0x00F6
    | 0x00F8..<=0x024F
    | 0x1E00..<=0x1EFF
    | 0xFF21..<=0xFF3A
    | 0xFF41..<=0xFF5A => 3
    0x0400..<=0x04FF => 4
    0x0620..<=0x063F
    | 0x0641..<=0x064A
    | 0x066E..<=0x066F
    | 0x0671..<=0x06D3
    | 0x06D5
    | 0x06EE..<=0x06EF
    | 0x06FA..<=0x06FC
    | 0x06FF
    | 0x0750..<=0x077F => 5
    _ => 6
  }
}

///|
pub fn detect_script_language(text : String) -> String {
  let n : FixedArray[Int64] = FixedArray::make(7, 0L)
  for ch in text {
    n[script_index(ch.to_int())] += 1L
  }
  let t = n[0] + n[1] + n[2] + n[3] + n[4] + n[5]
  if t == 0L {
    return "unknown"
  }
  let ka = n[1]
  let cj = n[0]
  let ck = ka + cj
  if (n[1] > 0L && n[0] == 0L && ka * 10L >= t * 6L) ||
    (n[1] >= 3L && ka * 20L >= ck && ck * 10L >= t * 6L) {
    "ja"
  } else if cj * 10L >= t * 6L {
    "zh"
  } else if n[2] * 10L >= t * 6L {
    "ko"
  } else if n[3] * 10L >= t * 6L {
    "en"
  } else if n[4] * 10L >= t * 6L {
    "ru"
  } else if n[5] * 10L >= t * 6L {
    "ar"
  } else {
    "mixed"
  }
}

///|
fn is_html_mime_type(mime : String) -> Bool {
  let l = mime.trim().to_owned().to_lower()
  l == "text/html" || l == "application/xhtml+xml"
}

///|
fn language_allowed(allowed : Array[String], lang : String) -> Bool {
  let t = lang.to_lower()
  for e in allowed {
    if e.trim().to_owned().to_lower() == t {
      return true
    }
  }
  false
}

///|
fn adler32(data : BytesView) -> UInt32 {
  let mut s1 = 1U
  let mut s2 = 0U
  for i in 0..<data.length() {
    s1 = (s1 + data[i].to_uint()) % 65521U
    s2 = (s2 + s1) % 65521U
  }
  (s2 << 16) | s1
}

///|
fn decompress_gzip_prefix(
  src : BytesView,
  max_scan : Int32,
  allow_truncate~ : Bool = true,
) -> Result[Bytes, String] {
  let n = src.length()
  if n == 0 {
    return Ok(b"")
  }
  let lim = if max_scan > 0 { max_scan } else { 1048576 }
  let sc = lim.to_int64() * 4L
  let mc = if sc < 65536L { 65536L } else { sc }
  let st = @gzip.GzipMemberStream::new(
    max_member_output_bytes=-1L,
    max_compressed_bytes=mc,
  )
  let ck = if lim < 16384 { lim } else { 16384 }
  let dst = FixedArray::make(ck, b'\x00')
  let out : Array[Byte] = []
  let mut p = 0
  let mut zp = 0L
  let mut mp = 0
  let mut ce = 0
  let mut te = 0
  let mut tr = false
  while p < n || !st.is_idle() {
    let rem = lim - out.length()
    if rem <= 0 && allow_truncate {
      tr = true
      break
    }
    let want = if rem <= 0 { 1 } else if rem < ck { rem } else { ck }
    let e = if n - p > 16384 { p + 16384 } else { n }
    let s = st.step(src[p:e], dst, 0, want)
    p += s.consumed
    if p.to_int64() > mc {
      return Err("gzip content-encoding exceeds maximum compressed size")
    }
    if s.produced > 0 {
      if !allow_truncate && s.produced > rem {
        return Err("gzip content-encoding exceeds maximum output size")
      }
      let take = if s.produced < rem { s.produced } else { rem }
      out.append(dst[0:take])
      mp += s.produced
      zp = 0L
    } else {
      zp += s.consumed.to_int64()
      if zp > 32768L {
        return Err("gzip content-encoding produces no output")
      }
    }
    match s.status {
      Failed(_) => return Err("failed to decompress gzip content-encoding")
      MemberEnd(_, _, _) => {
        if mp == 0 {
          ce += 1
          te += 1
          if ce > 64 || te > 256 {
            return Err("gzip content-encoding contains too many empty members")
          }
        } else {
          ce = 0
        }
        mp = 0
        if allow_truncate && out.length() >= lim {
          if p < n {
            tr = true
          }
          break
        }
      }
      OutputFull =>
        if out.length() >= lim {
          if allow_truncate {
            tr = true
            break
          } else if rem <= 0 {
            return Err("gzip content-encoding exceeds maximum output size")
          }
        }
      NeedMoreInput =>
        if p >= n {
          if allow_truncate && out.length() >= lim {
            tr = true
            break
          }
          if st.is_idle() {
            break
          }
          return Err("failed to decompress gzip content-encoding")
        } else if s.consumed == 0 && s.produced == 0 {
          return Err("failed to decompress gzip content-encoding")
        }
    }
  }
  let raw = Bytes::from_array(out[:])
  if tr {
    let cut = align_utf8_cut(raw[:], raw.length())
    if cut < raw.length() {
      return Ok(raw[0:cut].to_owned())
    }
  }
  Ok(raw)
}

///|
priv enum DeflateErr {
  InflateCorrupt(String)
  InflateBomb(String)
}

///|
priv enum ContentEncodingErr {
  UnsupportedEncoding(String)
  DecodeFailed(String)
}

///|
fn inflate_raw_prefix(
  src : BytesView,
  start : Int32,
  max_scan : Int32,
) -> Result[(Bytes, Int32, Bool), DeflateErr] {
  let n = src.length()
  if start < 0 || start >= n {
    return Err(InflateCorrupt("failed to decompress deflate content-encoding"))
  }
  let sc = max_scan.to_int64() * 4L
  let mc = if sc < 65536L { 65536L } else { sc }
  let st = @gzip.InflateStream::new(max_output_bytes=-1L)
  let ck = if max_scan < 16384 { max_scan } else { 16384 }
  let dst = FixedArray::make(ck, b'\x00')
  let out : Array[Byte] = []
  let mut p = start
  let mut zp = 0L
  let mut tr = false
  let mut re = false
  while !re {
    let rem = max_scan - out.length()
    if rem <= 0 {
      tr = true
      break
    }
    let want = if rem < ck { rem } else { ck }
    let e = if p + 16384 < n { p + 16384 } else { n }
    let s = st.step(src[p:e], dst, 0, want)
    p += s.consumed
    if (p - start).to_int64() > mc {
      return Err(
        InflateBomb("deflate content-encoding exceeds maximum compressed size"),
      )
    }
    if s.produced > 0 {
      let take = if s.produced < rem { s.produced } else { rem }
      out.append(dst[0:take])
      zp = 0L
    } else {
      zp += s.consumed.to_int64()
      if zp > 32768L {
        return Err(InflateBomb("deflate content-encoding produces no output"))
      }
    }
    match s.status {
      Failed(_) =>
        return Err(
          InflateCorrupt("failed to decompress deflate content-encoding"),
        )
      StreamEnd => re = true
      OutputFull =>
        if out.length() >= max_scan {
          tr = true
          break
        }
      NeedMoreInput =>
        if p >= n || (s.consumed == 0 && s.produced == 0) {
          return Err(
            InflateCorrupt("failed to decompress deflate content-encoding"),
          )
        }
    }
  }
  let mut ep = p
  if re {
    let a = p - st.trailing_bytes_count()
    ep = if a < start { start } else { a }
  }
  let raw = Bytes::from_array(out[:])
  if tr {
    let cut = align_utf8_cut(raw[:], raw.length())
    if cut < raw.length() {
      return Ok((raw[0:cut].to_owned(), ep, true))
    }
  }
  Ok((raw, ep, tr))
}

///|
fn decompress_deflate_layer(
  cur : Bytes,
  limit : Int32,
  allow_truncate~ : Bool = true,
) -> Result[Bytes, String] {
  let ms = if limit > 0 { limit } else { 1048576 }
  let zl = cur.length() >= 6 &&
    ({
      let cmf = cur[0].to_int()
      let flg = cur[1].to_int()
      (cmf & 0x0f) == 8 && cmf >> 4 <= 7 && (cmf * 256 + flg) % 31 == 0
    })
  if zl {
    if (cur[1].to_int() & 0x20) != 0 {
      return Err("deflate preset dictionary (FDICT) is not supported")
    }
    match inflate_raw_prefix(cur[:], 2, ms) {
      Ok((out, ep, tr)) => {
        if tr && !allow_truncate {
          return Err("deflate content-encoding exceeds maximum output size")
        }
        if !tr {
          if cur.length() - ep < 4 {
            return Err("truncated deflate zlib Adler-32 trailer")
          }
          let ex = (cur[ep].to_uint() << 24) |
            (cur[ep + 1].to_uint() << 16) |
            (cur[ep + 2].to_uint() << 8) |
            cur[ep + 3].to_uint()
          if adler32(out[:]) != ex {
            return Err("deflate zlib Adler-32 checksum mismatch")
          }
        }
        return Ok(out)
      }
      Err(InflateBomb(msg)) => return Err(msg)
      Err(InflateCorrupt(_)) => ()
    }
  }
  match inflate_raw_prefix(cur[:], 0, ms) {
    Ok((out, _, tr)) =>
      if tr && !allow_truncate {
        Err("deflate content-encoding exceeds maximum output size")
      } else {
        Ok(out)
      }
    Err(InflateBomb(msg)) | Err(InflateCorrupt(msg)) => Err(msg)
  }
}

///|
fn decode_http_content_encoding(
  headers : Array[(String, String)],
  entity : Bytes,
  max_output_bytes : Int32,
) -> Result[Bytes, ContentEncodingErr] {
  let encs : Array[String] = []
  for pair in headers {
    let (k, v) = pair
    if k.trim().to_owned().to_lower() == "content-encoding" {
      for part in v.split(",") {
        let t = part.trim().to_owned().to_lower()
        if !t.is_empty() && t != "identity" {
          encs.push(t)
        }
      }
    }
  }
  if encs.is_empty() {
    return Ok(entity)
  }
  if encs.length() > 3 {
    return Err(DecodeFailed("content-encoding chain exceeds maximum depth"))
  }
  for e in encs {
    if e != "gzip" && e != "x-gzip" && e != "deflate" {
      return Err(UnsupportedEncoding(e))
    }
  }
  let ms = if max_output_bytes > 0 { max_output_bytes } else { 1048576 }
  let il = if ms > 2147483647 - 65536 { 2147483647 } else { ms + 65536 }
  let mut cur = entity
  let mut i = encs.length() - 1
  while i >= 0 {
    let e = encs[i]
    let o = i == 0
    let l = if o { ms } else { il }
    let r = if e == "gzip" || e == "x-gzip" {
      decompress_gzip_prefix(cur[:], l, allow_truncate=o)
    } else {
      decompress_deflate_layer(cur, l, allow_truncate=o)
    }
    match r {
      Ok(b) => cur = b
      Err(m) => return Err(DecodeFailed(m))
    }
    i -= 1
  }
  Ok(cur)
}

///|
fn extract_content_type_charset(headers : Array[(String, String)]) -> String? {
  let ct = match @http_payload.header_value(headers, "content-type") {
    None => return None
    Some(v) => v
  }
  for part in ct.split(";") {
    match part.split_once("=") {
      Some((k, v)) =>
        if k.trim().to_owned().to_lower() == "charset" {
          let raw = v.trim().to_owned()
          let n = raw.length()
          let q = (raw.has_prefix("\"") && raw.has_suffix("\"")) ||
            (raw.has_prefix("'") && raw.has_suffix("'"))
          let unq = if n >= 2 && q { raw[1:n - 1].to_owned() } else { raw }
          let lo = unq.trim().to_owned().to_lower()
          if !lo.is_empty() {
            return Some(lo)
          }
        }
      None => ()
    }
  }
  None
}

///|
fn compute_alpha_ratio(text : String) -> Double {
  let mut l = 0
  let mut n = 0
  for ch in text {
    if !is_ws_char(ch) {
      n += 1
      l += if is_unified_letter_code(ch.to_int()) { 1 } else { 0 }
    }
  }
  if n == 0 {
    0.0
  } else {
    l.to_double() / n.to_double()
  }
}

///|
fn compute_duplicate_line_ratio(text : String) -> Double {
  let seen : Map[String, Bool] = Map([])
  let mut tot = 0
  let mut dup = 0
  for lv in text.split("\n") {
    let nm = fold_case_unicode(lv.trim().to_owned())
    if nm.is_empty() {
      continue
    }
    tot += 1
    if seen.contains(nm) {
      dup += 1
    } else {
      seen[nm] = true
    }
  }
  if tot == 0 {
    0.0
  } else {
    dup.to_double() / tot.to_double()
  }
}

///|
fn count_unique_tokens(
  tokens : Array[String],
  s : Int32,
  e : Int32,
  pm : Bool,
) -> (Int32, Int32) {
  let mut ut = 0
  if pm {
    if e - s < 2 {
      return (0, 0)
    }
    let seen : Map[(String, String), Bool] = Map([])
    for k in s..<(e - 1) {
      let p = (tokens[k], tokens[k + 1])
      if !seen.contains(p) {
        seen[p] = true
        ut += 1
      }
    }
    return (ut, e - s - 1)
  }
  let seen : Map[String, Bool] = Map([])
  for k in s..<e {
    let t = tokens[k]
    if !seen.contains(t) {
      seen[t] = true
      ut += 1
    }
  }
  (ut, e - s)
}

///|
fn compute_token_stats_from_tokens(
  tokens : Array[String],
  lang : String,
) -> (Int32, Double) {
  let tot = tokens.length()
  if tot == 0 {
    return (0, 0.0)
  }
  let pm = lang == "zh" || lang == "ja"
  if pm && tot == 1 {
    return (1, 1.0)
  }
  let mut ut = 0
  let mut it = 0
  let mut s = 0
  while s < tot {
    let e = if s + 200 < tot { s + 200 } else { tot }
    let (u, i) = count_unique_tokens(tokens, s, e, pm)
    ut += u
    it += i
    s = e
  }
  if it == 0 {
    (tot, 1.0)
  } else {
    (tot, ut.to_double() / it.to_double())
  }
}

///|
fn compute_quality_score(
  char_count : Int32,
  alpha_ratio : Double,
  duplicate_line_ratio : Double,
  unique_token_ratio : Double,
) -> Double {
  let ls = if char_count >= 400 {
    1.0
  } else if char_count <= 0 {
    0.0
  } else {
    char_count.to_double() / 400.0
  }
  let s = 0.40 * alpha_ratio +
    0.25 * (1.0 - duplicate_line_ratio) +
    0.20 * unique_token_ratio +
    0.15 * ls
  if s < 0.0 {
    0.0
  } else if s > 1.0 {
    1.0
  } else {
    s
  }
}

///|
fn sanitize_ratio(v : Double, fallback : Double) -> Double {
  if v.is_nan() {
    fallback
  } else if v < 0.0 {
    0.0
  } else if v > 1.0 {
    1.0
  } else {
    v
  }
}

///|
fn sanitize_hamming(k : Int32) -> Int32 {
  if k < 0 {
    0
  } else if k > 64 {
    64
  } else {
    k
  }
}

///|
pub fn CorpusPipeline::new(
  config~ : CorpusConfig = CorpusConfig::default(),
) -> CorpusPipeline {
  let mn = if config.min_chars < 0 { 0 } else { config.min_chars }
  let mx = if config.max_chars < mn { mn } else { config.max_chars }
  let ma = sanitize_ratio(config.min_alpha_ratio, 0.50)
  let md = sanitize_ratio(config.max_duplicate_line_ratio, 0.40)
  let mu = sanitize_ratio(config.min_unique_token_ratio, 0.25)
  let ms = if config.max_html_scan_bytes <= 0 {
    1048576
  } else {
    config.max_html_scan_bytes
  }
  let (sk, mt, mode) = match config.dedup_mode {
    ExactOnly => (3, 0.80, ExactOnly)
    SimHash(k) => {
      let ck = sanitize_hamming(k)
      (ck, 0.80, SimHash(ck))
    }
    MinHash(t) => {
      let ct = sanitize_ratio(t, 0.80)
      (3, ct, MinHash(ct))
    }
    Hybrid(k, t) => {
      let ck = sanitize_hamming(k)
      let ct = sanitize_ratio(t, 0.80)
      (ck, ct, Hybrid(ck, ct))
    }
  }
  let clean : CorpusConfig = {
    ..config,
    min_chars: mn,
    max_chars: mx,
    min_alpha_ratio: ma,
    max_duplicate_line_ratio: md,
    min_unique_token_ratio: mu,
    dedup_mode: mode,
    max_html_scan_bytes: ms,
  }
  {
    config: clean,
    documents: [],
    seen_sha256: Map([]),
    simhash_index: SimHashIndex::new(max_hamming=sk),
    minhash_index: MinHashLshIndex::new(threshold=mt, num_perm=64, bands=0),
    unsupported_encodings: Map([]),
    total_records: 0,
    html_candidates: 0,
    kept_documents: 0,
    dropped_non_html: 0,
    dropped_http_status: 0,
    dropped_too_short: 0,
    dropped_low_quality: 0,
    dropped_language: 0,
    dropped_exact_dup: 0,
    dropped_near_dup: 0,
    total_input_bytes: 0L,
    total_output_chars: 0L,
  }
}

///|
pub fn CorpusPipeline::feed_record(
  self : CorpusPipeline,
  rec : @codec.WarcRecord,
) -> CorpusDecision {
  self.total_records += 1
  let rb = if rec.record_length > 0L {
    rec.record_length
  } else {
    rec.payload.length().to_int64()
  }
  self.total_input_bytes += rb
  let low = fn(m : String) -> CorpusDecision {
    self.dropped_low_quality += 1
    DroppedLowQuality(m)
  }
  if rec.header.warc_type() != Some(@header.Response) {
    self.dropped_non_html += 1
    return DroppedNonHtml
  }
  let resp = match @http_payload.parse_http_response(rec.payload) {
    Ok(r) => r
    Err(_) => {
      self.dropped_non_html += 1
      return DroppedNonHtml
    }
  }
  if resp.status_code < self.config.keep_http_status_min ||
    resp.status_code > self.config.keep_http_status_max {
    self.dropped_http_status += 1
    return DroppedHttpStatus(resp.status_code)
  }
  if !is_html_mime_type(resp.content_type_mime().unwrap_or("")) {
    self.dropped_non_html += 1
    return DroppedNonHtml
  }
  self.html_candidates += 1
  let ent = match @http_payload.extract_entity_body(resp) {
    Ok(e) => e
    Err(_) => return low("invalid http entity body")
  }
  let hb = match
    decode_http_content_encoding(
      resp.headers,
      ent,
      self.config.max_html_scan_bytes,
    ) {
    Ok(d) => d
    Err(UnsupportedEncoding(e)) => {
      let p = self.unsupported_encodings.get(e).unwrap_or(0)
      self.unsupported_encodings[e] = p + 1
      return low("unsupported content-encoding: " + e)
    }
    Err(DecodeFailed(m)) => return low(m)
  }
  let cs = extract_content_type_charset(resp.headers)
  let ex = extract_html_text_with_charset(
    hb,
    cs,
    max_scan_bytes=self.config.max_html_scan_bytes,
  )
  let mut text = ex.text
  let mut cc = ex.text_length
  if cc < self.config.min_chars {
    self.dropped_too_short += 1
    return DroppedTooShort(cc)
  }
  if self.config.max_chars > 0 && cc > self.config.max_chars {
    return low("exceeds max_chars")
  }
  match self.config.quality_profile {
    Basic => ()
    profile => {
      let o = apply_quality_profile(text, profile)
      if !o.passed {
        return low(o.reason)
      }
      if o.text != text {
        text = o.text
        cc = text.char_length()
        if cc < self.config.min_chars {
          self.dropped_too_short += 1
          return DroppedTooShort(cc)
        }
      }
    }
  }
  let lang = detect_script_language(text)
  if self.config.allowed_languages is Some(a) && !language_allowed(a, lang) {
    self.dropped_language += 1
    return DroppedLanguage(lang)
  }
  let ar = compute_alpha_ratio(text)
  if ar < self.config.min_alpha_ratio {
    return low("low alpha_ratio")
  }
  let dr = compute_duplicate_line_ratio(text)
  if dr > self.config.max_duplicate_line_ratio {
    return low("high duplicate_line_ratio")
  }
  let toks = tokenize_words_internal(text)
  let (wc, ur) = compute_token_stats_from_tokens(toks, lang)
  if ur < self.config.min_unique_token_ratio {
    return low("low unique_token_ratio")
  }
  let qs = compute_quality_score(cc, ar, dr, ur)
  let norm = fold_case_unicode(collapse_line_whitespace(text))
  let sha = @digest.hex_encode(@digest.sha256(@utf8.encode(norm)))
  match self.seen_sha256.get(sha) {
    Some(oid) => {
      self.dropped_exact_dup += 1
      return DroppedExactDup(oid)
    }
    None => ()
  }
  let so = simhash64_from_tokens(toks, shingle_size=3)
  let sh = match so {
    Some(fp) => simhash_hex(fp)
    None => "0000000000000000"
  }
  let (us, um) = match self.config.dedup_mode {
    ExactOnly => (false, false)
    SimHash(_) => (true, false)
    MinHash(_) => (false, true)
    Hybrid(_, _) => (true, true)
  }
  if us {
    match self.simhash_index.find_near_duplicate_opt(so) {
      Some(i) => {
        self.dropped_near_dup += 1
        return DroppedNearDup(self.documents[i].record_id)
      }
      None => ()
    }
  }
  let mut msig : MinHashSignature? = None
  if um {
    let sig = minhash_from_tokens(toks, num_perm=64, shingle_size=5)
    match self.minhash_index.find_near_duplicate(sig) {
      Some(i) => {
        self.dropped_near_dup += 1
        return DroppedNearDup(self.documents[i].record_id)
      }
      None => msig = Some(sig)
    }
  }
  let rid = rec.header.record_id().unwrap_or("")
  let url = rec.header.target_uri().unwrap_or("")
  let surt = if url.is_empty() {
    ""
  } else {
    match @surt.to_surt(url) {
      Ok(s) => s
      Err(_) => ""
    }
  }
  let date = match rec.header.warc_date() {
    Some(d) =>
      match @header.WarcDate::parse(d) {
        Ok(w) => w.to_iso_string()
        Err(_) => d.trim().to_owned()
      }
    None => ""
  }
  let doc : CorpusDocument = {
    record_id: rid,
    url,
    surt,
    date,
    title: ex.title,
    language: lang,
    text,
    char_count: cc,
    word_count: wc,
    alpha_ratio: ar,
    duplicate_line_ratio: dr,
    unique_token_ratio: ur,
    quality_score: qs,
    content_sha256: sha,
    simhash: sh,
    warc_offset: rec.offset,
    warc_length: rec.record_length,
  }
  self.seen_sha256[sha] = rid
  if us {
    ignore(self.simhash_index.insert_opt(so))
  }
  if um && msig is Some(sig) {
    ignore(self.minhash_index.insert(sig))
  }
  self.documents.push(doc)
  self.kept_documents += 1
  self.total_output_chars += cc.to_int64()
  Kept(doc)
}

///|
pub fn CorpusPipeline::stats(self : CorpusPipeline) -> CorpusStats {
  {
    total_records: self.total_records,
    html_candidates: self.html_candidates,
    kept_documents: self.kept_documents,
    dropped_non_html: self.dropped_non_html,
    dropped_http_status: self.dropped_http_status,
    dropped_too_short: self.dropped_too_short,
    dropped_low_quality: self.dropped_low_quality,
    dropped_language: self.dropped_language,
    dropped_exact_dup: self.dropped_exact_dup,
    dropped_near_dup: self.dropped_near_dup,
    total_input_bytes: self.total_input_bytes,
    total_output_chars: self.total_output_chars,
  }
}

///|
pub fn CorpusPipeline::unsupported_encoding_counts(
  self : CorpusPipeline,
) -> Map[String, Int32] {
  self.unsupported_encodings.copy()
}

///|
pub fn CorpusPipeline::documents(
  self : CorpusPipeline,
) -> Array[CorpusDocument] {
  self.documents.copy()
}

///|
pub fn CorpusPipeline::finish(self : CorpusPipeline) -> CorpusResult {
  { documents: self.documents.copy(), stats: self.stats(), }
}

///|
pub fn build_corpus(
  records : Array[@codec.WarcRecord],
  config~ : CorpusConfig = CorpusConfig::default(),
) -> CorpusResult {
  let pipe = CorpusPipeline::new(config~)
  for rec in records {
    ignore(pipe.feed_record(rec))
  }
  pipe.finish()
}

///|
pub fn export_corpus_jsonl(result : CorpusResult) -> String {
  if result.documents.is_empty() {
    return ""
  }
  let sb = StringBuilder()
  let num = fn(v : Int64) { Json::number(v.to_double(), repr=v.to_string()) }
  for doc in result.documents {
    let obj : Map[String, Json] = Map([])
    obj["record_id"] = Json::string(doc.record_id)
    obj["url"] = Json::string(doc.url)
    obj["surt"] = Json::string(doc.surt)
    obj["date"] = Json::string(doc.date)
    obj["title"] = doc.title.map(Json::string).unwrap_or(@json.null)
    obj["language"] = Json::string(doc.language)
    obj["text"] = Json::string(doc.text)
    obj["char_count"] = Json::number(doc.char_count.to_double())
    obj["word_count"] = Json::number(doc.word_count.to_double())
    obj["alpha_ratio"] = Json::number(doc.alpha_ratio)
    obj["duplicate_line_ratio"] = Json::number(doc.duplicate_line_ratio)
    obj["unique_token_ratio"] = Json::number(doc.unique_token_ratio)
    obj["quality_score"] = Json::number(doc.quality_score)
    obj["content_sha256"] = Json::string(doc.content_sha256)
    obj["simhash"] = Json::string(doc.simhash)
    obj["warc_offset"] = num(doc.warc_offset)
    obj["warc_length"] = num(doc.warc_length)
    sb.write_string(Json::object(obj).stringify(escape_slash=false))
    sb.write_char('\n')
  }
  sb.to_string()
}

///|
pub fn sample_corpus_warc_bytes() -> Bytes {
  let eb = "<p><a href=\"https://moonbitlang.com\" title=\"speed > bloat\">MoonBit</a> compiles clean functional and imperative modules directly to compact WebAssembly, native binaries, and JavaScript &mdash; making deterministic archival data pipelines portable across browsers and servers &#x1F680;.</p><p>ISO 28500 WARC 1.1 captures raw HTTP exchanges together with cryptographic block and payload digests, SURT canonical URLs, and multi-member RFC 1952 Gzip compression for random-access retrieval at petabyte crawl scale.</p><p>Building high-signal pretraining corpora from web archives requires linear-time HTML cleaning, transparent HTTP content-encoding decompression, FineWeb-style heuristic filtering, exact SHA-256 deduplication, and locality-sensitive SimHash and MinHash near-duplicate removal.</p><p>Every fingerprinting step in this library relies strictly on unsigned 64-bit integer arithmetic so that corpus digests and deduplication decisions remain bit-identical across WebAssembly, JavaScript, and native CPU backends.</p>"
  let eh = "<!DOCTYPE html><html lang=\"en\"><head><title>MoonBit WebAssembly &amp; WARC Archiving Guide &mdash; 2026</title><style>.nav { display: flex; } .ad { color: red; }</style><script>var fake = \"<title>Script Trap</title>\"; if (a < b && c > d) { console.log(1); }</script></head><body><header><nav><a href=\"/\">Home</a> <a href=\"/archive\">Archive</a></nav></header><main><article><h1>MoonBit WebAssembly and WARC Pipelines</h1>" +
    eb +
    "<p>Archival engineering edition: updated November 2026.</p></article></main><footer>Copyright &copy; 2026 Example Web Archive Consortium.</footer></body></html>"
  let zb = "<p>MoonBit 是一门面向云计算与边缘计算的现代编程语言，支持直接编译为高效紧凑的 WebAssembly、原生二进制与 JavaScript 目标代码，非常适合构建跨平台的网页归档与数据处理工具链。</p><p>遵循 ISO 28500 标准的 WARC 1.1 网页归档格式完整保留了 HTTP 响应头、内容编码与加密校验摘要，配合多成员 Gzip 压缩布局与 CDXJ 索引即可实现低内存流式解析与精确字节范围定位。</p><p>面向大语言模型训练的语料清洗流程需要去除脚本、样式表与导航栏噪声，自动识别文本语种并结合字符质量指标、SHA-256 精确去重以及 SimHash 与 MinHash 近似去重算法，持续沉淀高价值中文与多语种知识文档。</p>"
  let zh = "<!DOCTYPE html><html lang=\"zh\"><head><title>MoonBit 开源生态与网页归档实践</title></head><body><nav><a href=\"/\">首页</a> <a href=\"/blog\">博客</a></nav><main><article><h1>MoonBit 开源生态与网页归档实践</h1>" +
    zb +
    "</article></main><footer>版权所有 &copy; 2026 开放归档实验室</footer></body></html>"
  let en_near = "<!DOCTYPE html><html lang=\"en\"><head><title>Mirror: MoonBit WebAssembly &amp; WARC Guide</title></head><body><aside>Sponsored Cloud Promo Banner &mdash; Subscribe Today!</aside><main><article><h1>MoonBit WebAssembly and WARC Pipelines</h1>" +
    eb +
    "<p>Archival engineering edition: updated November 2027.</p></article></main><footer>Syndicated by Mirror Network 2026.</footer></body></html>"
  let zh_exact = "<!DOCTYPE html><html lang=\"zh\"><head><title>镜像站点：MoonBit 网页归档</title></head><body><header><nav><a href=\"/\">镜像首页</a></nav></header><main><article><h1>MoonBit 开源生态与网页归档实践</h1>" +
    zb +
    "</article></main><footer>由第三方镜像节点同步存档</footer></body></html>"
  let low_html = "<html><head><title>Promo 999</title></head><body><p>$$$ 99999 *** 88888 === !!! ### 123456 --- @@@ %%% 77777 *** $$$ 44444 === !!! ### 20260101 --- @@@ %%% 99% +++ *** === $$$ ### 55555 !!! @@@ 00000</p></body></html>"
  let nf_html = "<html><head><title>404 Not Found</title></head><body><p>The requested archival document could not be located on this origin server. Please verify the URL or browse the index.</p></body></html>"
  let h0 = "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\n"
  let hg = h0 + "Content-Encoding: gzip\r\n\r\n"
  let hp = h0 + "\r\n"
  let h4 = "HTTP/1.1 404 Not Found\r\nContent-Type: text/html; charset=utf-8\r\n\r\n"
  let gz = fn(s : String) { @gzip.compress(@utf8.encode(s), level=6) }
  let bodies = [
    @utf8.encode(hg) + gz(eh),
    @utf8.encode(hp + zh),
    @utf8.encode(hp + en_near),
    @utf8.encode(hp + zh_exact),
    @utf8.encode(hp + low_html),
    @utf8.encode(h4 + nf_html),
  ]
  let r1 = @codec.build_warcinfo(
    record_id="<urn:uuid:corpus-sample-0001>",
    date="2026-12-01T08:00:00Z",
    filename="sample-corpus.warc",
    b"software: moon-warc/0.7.0\r\nformat: WARC File Format 1.1\r\n",
  )
  let meta = "0002|2026-12-01T08:05:00Z|https://docs.example.org/articles/moonbit-warc-guide.html\n0003|2026-12-01T08:10:00Z|https://cn.example.org/blog/moonbit-web-archive.html\n0004|2026-12-01T08:15:00Z|https://mirror.example.org/repost/moonbit-warc-guide.html\n0005|2026-12-01T08:20:00Z|https://cn-mirror.example.org/articles/moonbit-web-archive.html\n0006|2026-12-01T08:25:00Z|https://spam.example.org/promo-999.html\n0007|2026-12-01T08:30:00Z|https://docs.example.org/missing-page.html"
  let recs = [r1]
  let mut i = 0
  for line in meta.split("\n") {
    let ps = line.split("|").map(fn(s) { s.to_owned() }).to_array()
    recs.push(
      @codec.build_response(
        record_id="<urn:uuid:corpus-sample-" + ps[0] + ">",
        date=ps[1],
        target_uri=ps[2],
        bodies[i],
      ),
    )
    i += 1
  }
  @codec.encode_all(recs, auto_digest=true)
}
