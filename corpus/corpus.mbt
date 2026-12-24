///|
/// Deduplication strategy applied by `CorpusPipeline` and `build_corpus`.
#derive(Eq, Debug)
pub(all) enum DedupMode {
  ExactOnly
  SimHash(Int32)
  MinHash(Double)
  Hybrid(Int32, Double)
}

///|
/// FineWeb-inspired quality filtering, language gating, and deduplication configuration.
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
/// Returns the default FineWeb-inspired corpus extraction configuration.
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
/// Cleaned, scored, and deduplicated LLM training document extracted from a WARC record.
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
/// Cumulative filtering, quality, and deduplication telemetry for a corpus run.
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
/// Per-record disposition returned by `CorpusPipeline::feed_record`.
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
/// Completed corpus extraction output containing kept documents and full telemetry.
#derive(Eq, Debug)
pub(all) struct CorpusResult {
  documents : Array[CorpusDocument]
  stats : CorpusStats
}

///|
/// Streaming incremental WARC-to-LLM corpus cleaning, filtering, and deduplication pipeline.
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
fn is_arabic_letter_code(c : Int32) -> Bool {
  (c >= 0x0620 && c <= 0x064A && c != 0x0640) ||
  (c >= 0x066E && c <= 0x066F) ||
  (c >= 0x0671 && c <= 0x06D3) ||
  c == 0x06D5 ||
  (c >= 0x06EE && c <= 0x06EF) ||
  (c >= 0x06FA && c <= 0x06FC) ||
  c == 0x06FF ||
  (c >= 0x0750 && c <= 0x077F)
}

///|
/// Classifies the dominant Unicode script language of `text`.
///
/// Counts CJK (`"zh"`), true Hiragana/Katakana letters (`"ja"`), Hangul (`"ko"`),
/// Latin (`"en"`, including Latin Extended Additional), Cyrillic (`"ru"`), and true
/// Arabic letters (`"ar"`, excluding Arabic-Indic digits and punctuation). Returns
/// `"unknown"` when no classified script letters are present, `"ja"` for pure Kana
/// (>= 60%) or Kana+CJK (>= 60%) with >= 3 Kana and >= 5% Kana share of Kana+CJK,
/// the dominant script when its share is >= 60%, and `"mixed"` otherwise.
pub fn detect_script_language(text : String) -> String {
  let mut cjk = 0
  let mut kana = 0
  let mut hangul = 0
  let mut latin = 0
  let mut cyrillic = 0
  let mut arabic = 0
  for ch in text {
    let c = ch.to_int()
    if (c >= 0x4E00 && c <= 0x9FFF) ||
      (c >= 0x3400 && c <= 0x4DBF) ||
      (c >= 0xF900 && c <= 0xFAFF) ||
      (c >= 0x20000 && c <= 0x2A6DF) {
      cjk = cjk + 1
    } else if (c >= 0x3041 && c <= 0x3096) ||
      (c >= 0x30A1 && c <= 0x30FA) ||
      (c >= 0x31F0 && c <= 0x31FF) ||
      (c >= 0xFF66 && c <= 0xFF9F) {
      kana = kana + 1
    } else if (c >= 0xAC00 && c <= 0xD7AF) ||
      (c >= 0x1100 && c <= 0x11FF) ||
      (c >= 0x3130 && c <= 0x318F) {
      hangul = hangul + 1
    } else if (c >= 65 && c <= 90) ||
      (c >= 97 && c <= 122) ||
      (c >= 0x00C0 && c <= 0x024F && c != 0x00D7 && c != 0x00F7) ||
      (c >= 0x1E00 && c <= 0x1EFF) ||
      (c >= 0xFF21 && c <= 0xFF3A) ||
      (c >= 0xFF41 && c <= 0xFF5A) {
      latin = latin + 1
    } else if c >= 0x0400 && c <= 0x04FF {
      cyrillic = cyrillic + 1
    } else if is_arabic_letter_code(c) {
      arabic = arabic + 1
    }
  }
  let total = cjk + kana + hangul + latin + cyrillic + arabic
  if total == 0 {
    return "unknown"
  }
  let total64 = total.to_int64()
  let threshold64 = total64 * 6L
  let kana64 = kana.to_int64()
  let cjk64 = cjk.to_int64()
  let cjk_kana64 = kana64 + cjk64
  if (kana > 0 && cjk == 0 && kana64 * 10L >= threshold64) ||
    (kana >= 3 && kana64 * 20L >= cjk_kana64 && cjk_kana64 * 10L >= threshold64) {
    "ja"
  } else if cjk64 * 10L >= threshold64 {
    "zh"
  } else if hangul.to_int64() * 10L >= threshold64 {
    "ko"
  } else if latin.to_int64() * 10L >= threshold64 {
    "en"
  } else if cyrillic.to_int64() * 10L >= threshold64 {
    "ru"
  } else if arabic.to_int64() * 10L >= threshold64 {
    "ar"
  } else {
    "mixed"
  }
}

///|
fn is_html_mime_type(mime : String) -> Bool {
  let lower = mime.trim().to_owned().to_lower()
  lower == "text/html" || lower == "application/xhtml+xml"
}

///|
fn language_allowed(allowed : Array[String], lang : String) -> Bool {
  let target = lang.to_lower()
  for entry in allowed {
    if entry.trim().to_owned().to_lower() == target {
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
  let total_in = src.length()
  if total_in == 0 {
    return Ok(b"")
  }
  let limit = if max_scan > 0 { max_scan } else { 1048576 }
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
    if rem <= 0 && allow_truncate {
      truncated_prefix = true
      break
    }
    let want = if rem <= 0 {
      1
    } else if rem < chunk_size {
      rem
    } else {
      chunk_size
    }
    let in_end = if total_in - in_pos > 16384 {
      in_pos + 16384
    } else {
      total_in
    }
    let step = stream.step(src[in_pos:in_end], dst, 0, want)
    in_pos = in_pos + step.consumed
    if in_pos.to_int64() > max_comp64 {
      return Err("gzip content-encoding exceeds maximum compressed size")
    }
    if step.produced > 0 {
      if !allow_truncate && step.produced > rem {
        return Err("gzip content-encoding exceeds maximum output size")
      }
      let take = if step.produced < rem { step.produced } else { rem }
      if take > 0 {
        out.append(dst[0:take])
      }
      member_produced = member_produced + step.produced
      zero_prod_bytes = 0L
    } else {
      zero_prod_bytes = zero_prod_bytes + step.consumed.to_int64()
      if zero_prod_bytes > 32768L {
        return Err("gzip content-encoding produces no output")
      }
    }
    match step.status {
      Failed(_) => return Err("failed to decompress gzip content-encoding")
      MemberEnd(_, _, _) => {
        if member_produced == 0 {
          consecutive_empty_members = consecutive_empty_members + 1
          total_empty_members = total_empty_members + 1
          if consecutive_empty_members > 64 || total_empty_members > 256 {
            return Err("gzip content-encoding contains too many empty members")
          }
        } else {
          consecutive_empty_members = 0
        }
        member_produced = 0
        if allow_truncate && out.length() >= limit {
          if in_pos < total_in {
            truncated_prefix = true
          }
          break
        }
      }
      OutputFull =>
        if out.length() >= limit {
          if allow_truncate {
            truncated_prefix = true
            break
          } else if rem <= 0 {
            return Err("gzip content-encoding exceeds maximum output size")
          }
        }
      NeedMoreInput =>
        if in_pos >= total_in {
          if allow_truncate && out.length() >= limit {
            truncated_prefix = true
            break
          }
          if stream.is_idle() {
            break
          }
          return Err("failed to decompress gzip content-encoding")
        } else if step.consumed == 0 && step.produced == 0 {
          return Err("failed to decompress gzip content-encoding")
        }
    }
  }
  let raw = Bytes::from_array(out[:])
  if truncated_prefix {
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
  let total_in = src.length()
  if start < 0 || start >= total_in {
    return Err(InflateCorrupt("failed to decompress deflate content-encoding"))
  }
  let scaled_comp = max_scan.to_int64() * 4L
  let max_comp64 = if scaled_comp < 65536L { 65536L } else { scaled_comp }
  let stream = @gzip.InflateStream::new(max_output_bytes=-1L)
  let chunk_size = if max_scan < 16384 { max_scan } else { 16384 }
  let dst = FixedArray::make(chunk_size, b'\x00')
  let out : Array[Byte] = []
  let mut in_pos = start
  let mut zero_prod_bytes = 0L
  let mut truncated_prefix = false
  let mut reached_end = false
  while !reached_end {
    let rem = max_scan - out.length()
    if rem <= 0 {
      truncated_prefix = true
      break
    }
    let want = if rem < chunk_size { rem } else { chunk_size }
    let in_end = if in_pos + 16384 < total_in {
      in_pos + 16384
    } else {
      total_in
    }
    let step = stream.step(src[in_pos:in_end], dst, 0, want)
    in_pos = in_pos + step.consumed
    if (in_pos - start).to_int64() > max_comp64 {
      return Err(
        InflateBomb("deflate content-encoding exceeds maximum compressed size"),
      )
    }
    if step.produced > 0 {
      let take = if step.produced < rem { step.produced } else { rem }
      out.append(dst[0:take])
      zero_prod_bytes = 0L
    } else {
      zero_prod_bytes = zero_prod_bytes + step.consumed.to_int64()
      if zero_prod_bytes > 32768L {
        return Err(InflateBomb("deflate content-encoding produces no output"))
      }
    }
    match step.status {
      Failed(_) =>
        return Err(
          InflateCorrupt("failed to decompress deflate content-encoding"),
        )
      StreamEnd => reached_end = true
      OutputFull =>
        if out.length() >= max_scan {
          truncated_prefix = true
          break
        }
      NeedMoreInput =>
        if in_pos >= total_in || (step.consumed == 0 && step.produced == 0) {
          return Err(
            InflateCorrupt("failed to decompress deflate content-encoding"),
          )
        }
    }
  }
  let end_pos = if reached_end {
    let adjusted = in_pos - stream.trailing_bytes_count()
    if adjusted < start {
      start
    } else {
      adjusted
    }
  } else {
    in_pos
  }
  let raw = Bytes::from_array(out[:])
  if truncated_prefix {
    let cut = align_utf8_cut(raw[:], raw.length())
    if cut < raw.length() {
      return Ok((raw[0:cut].to_owned(), end_pos, true))
    }
  }
  Ok((raw, end_pos, truncated_prefix))
}

///|
fn decompress_deflate_layer(
  cur : Bytes,
  limit : Int32,
  allow_truncate~ : Bool = true,
) -> Result[Bytes, String] {
  let max_scan = if limit > 0 { limit } else { 1048576 }
  let is_zlib_header = if cur.length() >= 6 {
    let cmf = cur[0].to_int()
    let flg = cur[1].to_int()
    (cmf & 0x0f) == 8 && cmf >> 4 <= 7 && (cmf * 256 + flg) % 31 == 0
  } else {
    false
  }
  if is_zlib_header {
    let flg = cur[1].to_int()
    if (flg & 0x20) != 0 {
      return Err("deflate preset dictionary (FDICT) is not supported")
    }
    match inflate_raw_prefix(cur[:], 2, max_scan) {
      Ok((out, end_pos, truncated)) => {
        if truncated && !allow_truncate {
          return Err("deflate content-encoding exceeds maximum output size")
        }
        if !truncated {
          if cur.length() - end_pos < 4 {
            return Err("truncated deflate zlib Adler-32 trailer")
          }
          let expected_adler = (cur[end_pos].to_uint() << 24) |
            (cur[end_pos + 1].to_uint() << 16) |
            (cur[end_pos + 2].to_uint() << 8) |
            cur[end_pos + 3].to_uint()
          let actual_adler = adler32(out[:])
          if actual_adler != expected_adler {
            return Err("deflate zlib Adler-32 checksum mismatch")
          }
        }
        return Ok(out)
      }
      Err(InflateBomb(msg)) => return Err(msg)
      Err(InflateCorrupt(_)) =>
        // Fallback once to raw RFC 1951 DEFLATE in case of coincidental FCHECK match
        match inflate_raw_prefix(cur[:], 0, max_scan) {
          Ok((out, _, truncated)) =>
            if truncated && !allow_truncate {
              return Err("deflate content-encoding exceeds maximum output size")
            } else {
              return Ok(out)
            }
          Err(InflateBomb(msg)) | Err(InflateCorrupt(msg)) => return Err(msg)
        }
    }
  }
  match inflate_raw_prefix(cur[:], 0, max_scan) {
    Ok((out, _, truncated)) =>
      if truncated && !allow_truncate {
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
  let encodings : Array[String] = []
  for pair in headers {
    let (k, v) = pair
    if k.trim().to_owned().to_lower() == "content-encoding" {
      for part in v.split(",") {
        let tok = part.trim().to_owned().to_lower()
        if !tok.is_empty() && tok != "identity" {
          encodings.push(tok)
        }
      }
    }
  }
  if encodings.is_empty() {
    return Ok(entity)
  }
  if encodings.length() > 3 {
    return Err(DecodeFailed("content-encoding chain exceeds maximum depth"))
  }
  for enc in encodings {
    if enc != "gzip" && enc != "x-gzip" && enc != "deflate" {
      return Err(UnsupportedEncoding(enc))
    }
  }
  let max_scan = if max_output_bytes > 0 { max_output_bytes } else { 1048576 }
  if encodings.length() == 1 {
    let enc = encodings[0]
    if enc == "gzip" || enc == "x-gzip" {
      return match decompress_gzip_prefix(entity[:], max_scan) {
        Ok(b) => Ok(b)
        Err(msg) => Err(DecodeFailed(msg))
      }
    }
    return match
      decompress_deflate_layer(entity, max_scan, allow_truncate=true) {
      Ok(b) => Ok(b)
      Err(msg) => Err(DecodeFailed(msg))
    }
  }
  let inter_limit = if max_scan > 2147483647 - 65536 {
    2147483647
  } else {
    max_scan + 65536
  }
  let mut cur = entity
  let mut idx = encodings.length() - 1
  while idx >= 0 {
    let enc = encodings[idx]
    let is_outermost = idx == 0
    let out = if enc == "gzip" || enc == "x-gzip" {
      let layer_limit = if is_outermost { max_scan } else { inter_limit }
      match
        decompress_gzip_prefix(cur[:], layer_limit, allow_truncate=is_outermost) {
        Ok(b) => b
        Err(msg) => return Err(DecodeFailed(msg))
      }
    } else {
      let layer_limit = if is_outermost { max_scan } else { inter_limit }
      match
        decompress_deflate_layer(cur, layer_limit, allow_truncate=is_outermost) {
        Ok(b) => b
        Err(msg) => return Err(DecodeFailed(msg))
      }
    }
    cur = out
    idx = idx - 1
  }
  Ok(cur)
}

///|
fn extract_content_type_charset(headers : Array[(String, String)]) -> String? {
  match @http_payload.header_value(headers, "content-type") {
    None => None
    Some(ct) => {
      for part in ct.split(";") {
        match part.split_once("=") {
          Some((k, v)) =>
            if k.trim().to_owned().to_lower() == "charset" {
              let raw_cs = v.trim().to_owned()
              let unquoted = if raw_cs.length() >= 2 &&
                (
                  (raw_cs.has_prefix("\"") && raw_cs.has_suffix("\"")) ||
                  (raw_cs.has_prefix("'") && raw_cs.has_suffix("'"))
                ) {
                raw_cs[1:raw_cs.length() - 1].to_owned()
              } else {
                raw_cs
              }
              let lower = unquoted.trim().to_owned().to_lower()
              if !lower.is_empty() {
                return Some(lower)
              }
            }
          None => ()
        }
      }
      None
    }
  }
}

///|
fn compute_alpha_ratio(text : String) -> Double {
  let mut letters = 0
  let mut non_ws = 0
  for ch in text {
    if !is_ws_char(ch) {
      non_ws = non_ws + 1
      if is_unified_letter_code(ch.to_int()) {
        letters = letters + 1
      }
    }
  }
  if non_ws == 0 {
    0.0
  } else {
    letters.to_double() / non_ws.to_double()
  }
}

///|
fn compute_duplicate_line_ratio(text : String) -> Double {
  let seen : Map[String, Bool] = Map([])
  let mut total = 0
  let mut dups = 0
  for line_v in text.split("\n") {
    let norm = fold_case_unicode(line_v.trim().to_owned())
    if norm.is_empty() {
      continue
    }
    total = total + 1
    if seen.contains(norm) {
      dups = dups + 1
    } else {
      seen[norm] = true
    }
  }
  if total == 0 {
    0.0
  } else {
    dups.to_double() / total.to_double()
  }
}

///|
fn compute_token_stats_from_tokens(
  tokens : Array[String],
  lang : String,
) -> (Int32, Double) {
  let total = tokens.length()
  if total == 0 {
    return (0, 0.0)
  }
  let window_size = 200
  if lang == "zh" || lang == "ja" {
    if total == 1 {
      return (1, 1.0)
    }
    let mut unique_total = 0
    let mut item_total = 0
    let mut start = 0
    while start < total {
      let end = if start + window_size < total {
        start + window_size
      } else {
        total
      }
      if end - start >= 2 {
        let seen : Map[(String, String), Bool] = Map([])
        let mut win_unique = 0
        for k in start..<(end - 1) {
          let pair = (tokens[k], tokens[k + 1])
          if !seen.contains(pair) {
            seen[pair] = true
            win_unique = win_unique + 1
          }
        }
        unique_total = unique_total + win_unique
        item_total = item_total + (end - start - 1)
      }
      start = end
    }
    if item_total == 0 {
      (total, 1.0)
    } else {
      (total, unique_total.to_double() / item_total.to_double())
    }
  } else {
    let mut unique_total = 0
    let mut item_total = 0
    let mut start = 0
    while start < total {
      let end = if start + window_size < total {
        start + window_size
      } else {
        total
      }
      let seen : Map[String, Bool] = Map([])
      let mut win_unique = 0
      for k in start..<end {
        let tok = tokens[k]
        if !seen.contains(tok) {
          seen[tok] = true
          win_unique = win_unique + 1
        }
      }
      unique_total = unique_total + win_unique
      item_total = item_total + (end - start)
      start = end
    }
    (total, unique_total.to_double() / item_total.to_double())
  }
}

///|
fn compute_quality_score(
  char_count : Int32,
  alpha_ratio : Double,
  duplicate_line_ratio : Double,
  unique_token_ratio : Double,
) -> Double {
  let len_score = if char_count >= 400 {
    1.0
  } else if char_count <= 0 {
    0.0
  } else {
    char_count.to_double() / 400.0
  }
  let score = 0.40 * alpha_ratio +
    0.25 * (1.0 - duplicate_line_ratio) +
    0.20 * unique_token_ratio +
    0.15 * len_score
  if score < 0.0 {
    0.0
  } else if score > 1.0 {
    1.0
  } else {
    score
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
/// Creates a fresh incremental `CorpusPipeline` configured with `config`.
pub fn CorpusPipeline::new(
  config~ : CorpusConfig = CorpusConfig::default(),
) -> CorpusPipeline {
  let min_chars = if config.min_chars < 0 { 0 } else { config.min_chars }
  let max_chars = if config.max_chars < min_chars {
    min_chars
  } else {
    config.max_chars
  }
  let min_alpha_ratio = sanitize_ratio(config.min_alpha_ratio, 0.50)
  let max_duplicate_line_ratio = sanitize_ratio(
    config.max_duplicate_line_ratio,
    0.40,
  )
  let min_unique_token_ratio = sanitize_ratio(
    config.min_unique_token_ratio,
    0.25,
  )
  let max_html_scan_bytes = if config.max_html_scan_bytes <= 0 {
    1048576
  } else {
    config.max_html_scan_bytes
  }
  let (sim_k, min_t, clean_dedup_mode) = match config.dedup_mode {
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
  let clean_config : CorpusConfig = {
    ..config,
    min_chars,
    max_chars,
    min_alpha_ratio,
    max_duplicate_line_ratio,
    min_unique_token_ratio,
    dedup_mode: clean_dedup_mode,
    max_html_scan_bytes,
  }
  {
    config: clean_config,
    documents: [],
    seen_sha256: Map([]),
    simhash_index: SimHashIndex::new(max_hamming=sim_k),
    minhash_index: MinHashLshIndex::new(threshold=min_t, num_perm=64, bands=0),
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
/// Processes a single WARC record through HTTP/MIME filtering, transparent gzip/deflate
/// decoding, HTML text extraction, language & quality gating, and exact/near deduplication.
pub fn CorpusPipeline::feed_record(
  self : CorpusPipeline,
  rec : @codec.WarcRecord,
) -> CorpusDecision {
  self.total_records = self.total_records + 1
  let rec_bytes = if rec.record_length > 0L {
    rec.record_length
  } else {
    rec.payload.length().to_int64()
  }
  self.total_input_bytes = self.total_input_bytes + rec_bytes

  if rec.header.warc_type() != Some(@header.Response) {
    self.dropped_non_html = self.dropped_non_html + 1
    return DroppedNonHtml
  }
  let resp = match @http_payload.parse_http_response(rec.payload) {
    Ok(r) => r
    Err(_) => {
      self.dropped_non_html = self.dropped_non_html + 1
      return DroppedNonHtml
    }
  }
  if resp.status_code < self.config.keep_http_status_min ||
    resp.status_code > self.config.keep_http_status_max {
    self.dropped_http_status = self.dropped_http_status + 1
    return DroppedHttpStatus(resp.status_code)
  }
  let mime = resp.content_type_mime().unwrap_or("")
  if !is_html_mime_type(mime) {
    self.dropped_non_html = self.dropped_non_html + 1
    return DroppedNonHtml
  }

  self.html_candidates = self.html_candidates + 1

  let entity = match @http_payload.extract_entity_body(resp) {
    Ok(ent) => ent
    Err(_) => {
      self.dropped_low_quality = self.dropped_low_quality + 1
      return DroppedLowQuality("invalid http entity body")
    }
  }
  let html_bytes = match
    decode_http_content_encoding(
      resp.headers,
      entity,
      self.config.max_html_scan_bytes,
    ) {
    Ok(decoded) => decoded
    Err(UnsupportedEncoding(enc)) => {
      let prev = self.unsupported_encodings.get(enc).unwrap_or(0)
      self.unsupported_encodings[enc] = prev + 1
      self.dropped_low_quality = self.dropped_low_quality + 1
      return DroppedLowQuality("unsupported content-encoding: " + enc)
    }
    Err(DecodeFailed(msg)) => {
      self.dropped_low_quality = self.dropped_low_quality + 1
      return DroppedLowQuality(msg)
    }
  }

  let charset = extract_content_type_charset(resp.headers)
  let extracted = extract_html_text_with_charset(
    html_bytes,
    charset,
    max_scan_bytes=self.config.max_html_scan_bytes,
  )
  let mut text = extracted.text
  let mut char_count = extracted.text_length

  if char_count < self.config.min_chars {
    self.dropped_too_short = self.dropped_too_short + 1
    return DroppedTooShort(char_count)
  }
  if self.config.max_chars > 0 && char_count > self.config.max_chars {
    self.dropped_low_quality = self.dropped_low_quality + 1
    return DroppedLowQuality("exceeds max_chars")
  }

  match self.config.quality_profile {
    Basic => ()
    profile => {
      let outcome = apply_quality_profile(text, profile)
      if !outcome.passed {
        self.dropped_low_quality = self.dropped_low_quality + 1
        return DroppedLowQuality(outcome.reason)
      }
      if outcome.text != text {
        text = outcome.text
        char_count = text.char_length()
        if char_count < self.config.min_chars {
          self.dropped_too_short = self.dropped_too_short + 1
          return DroppedTooShort(char_count)
        }
      }
    }
  }

  let language = detect_script_language(text)
  match self.config.allowed_languages {
    Some(allowed) =>
      if !language_allowed(allowed, language) {
        self.dropped_language = self.dropped_language + 1
        return DroppedLanguage(language)
      }
    None => ()
  }

  let alpha_ratio = compute_alpha_ratio(text)
  if alpha_ratio < self.config.min_alpha_ratio {
    self.dropped_low_quality = self.dropped_low_quality + 1
    return DroppedLowQuality("low alpha_ratio")
  }
  let duplicate_line_ratio = compute_duplicate_line_ratio(text)
  if duplicate_line_ratio > self.config.max_duplicate_line_ratio {
    self.dropped_low_quality = self.dropped_low_quality + 1
    return DroppedLowQuality("high duplicate_line_ratio")
  }
  let tokens = tokenize_words_internal(text)
  let (word_count, unique_token_ratio) = compute_token_stats_from_tokens(
    tokens, language,
  )
  if unique_token_ratio < self.config.min_unique_token_ratio {
    self.dropped_low_quality = self.dropped_low_quality + 1
    return DroppedLowQuality("low unique_token_ratio")
  }
  let quality_score = compute_quality_score(
    char_count, alpha_ratio, duplicate_line_ratio, unique_token_ratio,
  )

  let normalized_text = fold_case_unicode(collapse_line_whitespace(text))
  let content_sha256 = @digest.hex_encode(
    @digest.sha256(@utf8.encode(normalized_text)),
  )
  match self.seen_sha256.get(content_sha256) {
    Some(orig_id) => {
      self.dropped_exact_dup = self.dropped_exact_dup + 1
      return DroppedExactDup(orig_id)
    }
    None => ()
  }

  let simhash_opt = simhash64_from_tokens(tokens, shingle_size=3)
  let simhash = match simhash_opt {
    Some(fp) => simhash_hex(fp)
    None => "0000000000000000"
  }
  let mut minhash_sig : MinHashSignature? = None

  match self.config.dedup_mode {
    ExactOnly => ()
    SimHash(_) =>
      match self.simhash_index.find_near_duplicate_opt(simhash_opt) {
        Some(idx) => {
          self.dropped_near_dup = self.dropped_near_dup + 1
          return DroppedNearDup(self.documents[idx].record_id)
        }
        None => ()
      }
    MinHash(_) => {
      let sig = minhash_from_tokens(tokens, num_perm=64, shingle_size=5)
      match self.minhash_index.find_near_duplicate(sig) {
        Some(idx) => {
          self.dropped_near_dup = self.dropped_near_dup + 1
          return DroppedNearDup(self.documents[idx].record_id)
        }
        None => minhash_sig = Some(sig)
      }
    }
    Hybrid(_, _) =>
      match self.simhash_index.find_near_duplicate_opt(simhash_opt) {
        Some(idx) => {
          self.dropped_near_dup = self.dropped_near_dup + 1
          return DroppedNearDup(self.documents[idx].record_id)
        }
        None => {
          let sig = minhash_from_tokens(tokens, num_perm=64, shingle_size=5)
          match self.minhash_index.find_near_duplicate(sig) {
            Some(idx) => {
              self.dropped_near_dup = self.dropped_near_dup + 1
              return DroppedNearDup(self.documents[idx].record_id)
            }
            None => minhash_sig = Some(sig)
          }
        }
      }
  }

  let record_id = rec.header.record_id().unwrap_or("")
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
    Some(raw_d) =>
      match @header.WarcDate::parse(raw_d) {
        Ok(wd) => wd.to_iso_string()
        Err(_) => raw_d.trim().to_owned()
      }
    None => ""
  }

  let doc : CorpusDocument = {
    record_id,
    url,
    surt,
    date,
    title: extracted.title,
    language,
    text,
    char_count,
    word_count,
    alpha_ratio,
    duplicate_line_ratio,
    unique_token_ratio,
    quality_score,
    content_sha256,
    simhash,
    warc_offset: rec.offset,
    warc_length: rec.record_length,
  }

  self.seen_sha256[content_sha256] = record_id
  match self.config.dedup_mode {
    ExactOnly => ()
    SimHash(_) => ignore(self.simhash_index.insert_opt(simhash_opt))
    MinHash(_) =>
      match minhash_sig {
        Some(sig) => ignore(self.minhash_index.insert(sig))
        None => ()
      }
    Hybrid(_, _) => {
      ignore(self.simhash_index.insert_opt(simhash_opt))
      match minhash_sig {
        Some(sig) => ignore(self.minhash_index.insert(sig))
        None => ()
      }
    }
  }
  self.documents.push(doc)
  self.kept_documents = self.kept_documents + 1
  self.total_output_chars = self.total_output_chars + char_count.to_int64()
  Kept(doc)
}

///|
/// Returns a snapshot of the cumulative corpus filtering and deduplication statistics.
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
/// Returns a defensive copy of dropped record counts keyed by unsupported
/// HTTP `Content-Encoding` token (such as `"br"` or `"zstd"`).
pub fn CorpusPipeline::unsupported_encoding_counts(
  self : CorpusPipeline,
) -> Map[String, Int32] {
  let out : Map[String, Int32] = Map([])
  for k, v in self.unsupported_encodings {
    out[k] = v
  }
  out
}

///|
/// Returns a defensive copy of all kept `CorpusDocument`s collected so far.
pub fn CorpusPipeline::documents(
  self : CorpusPipeline,
) -> Array[CorpusDocument] {
  self.documents.copy()
}

///|
/// Finalizes the pipeline and returns kept documents together with cumulative telemetry.
pub fn CorpusPipeline::finish(self : CorpusPipeline) -> CorpusResult {
  { documents: self.documents.copy(), stats: self.stats(), }
}

///|
/// Runs the complete WARC-to-LLM corpus pipeline over an array of parsed `WarcRecord`s.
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
/// Exports kept corpus documents as newline-delimited RFC 8259 JSON Lines (JSONL),
/// one JSON object per kept `CorpusDocument`, with unescaped forward slashes and a
/// trailing newline when non-empty.
pub fn export_corpus_jsonl(result : CorpusResult) -> String {
  if result.documents.is_empty() {
    return ""
  }
  let sb = StringBuilder()
  for doc in result.documents {
    let obj : Map[String, Json] = Map([])
    obj["record_id"] = Json::string(doc.record_id)
    obj["url"] = Json::string(doc.url)
    obj["surt"] = Json::string(doc.surt)
    obj["date"] = Json::string(doc.date)
    obj["title"] = match doc.title {
      Some(t) => Json::string(t)
      None => @json.null
    }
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
    obj["warc_offset"] = Json::number(
      doc.warc_offset.to_double(),
      repr=doc.warc_offset.to_string(),
    )
    obj["warc_length"] = Json::number(
      doc.warc_length.to_double(),
      repr=doc.warc_length.to_string(),
    )
    sb.write_string(Json::object(obj).stringify(escape_slash=false))
    sb.write_char('\n')
  }
  sb.to_string()
}

///|
/// Builds a realistic 7-record ISO 28500 WARC/1.1 archive demonstrating every stage
/// of `build_corpus`:
/// 1. `warcinfo` metadata record (`DroppedNonHtml`)
/// 2. Clean English article with `Content-Encoding: gzip`, `<script>`/`<nav>`/`<footer>`,
///    and HTML entities `&mdash;` / `&#x1F680;` (`Kept`)
/// 3. Clean Chinese UTF-8 article (`Kept`)
/// 4. Near-duplicate of record #2 with tweaked date and ad banner (`DroppedNearDup`)
/// 5. Exact duplicate of record #3 on a mirror URL (`DroppedExactDup`)
/// 6. Low-quality symbol-heavy boilerplate page (`DroppedLowQuality`)
/// 7. HTTP 404 Not Found page (`DroppedHttpStatus(404)`)
pub fn sample_corpus_warc_bytes() -> Bytes {
  let r1_warcinfo = @codec.build_warcinfo(
    record_id="<urn:uuid:corpus-sample-0001>",
    date="2026-12-01T08:00:00Z",
    filename="sample-corpus.warc",
    b"software: moon-warc/0.8.7\r\nformat: WARC File Format 1.1\r\n",
  )

  let en_body_core = "<p><a href=\"https://moonbitlang.com\" title=\"speed > bloat\">MoonBit</a> compiles clean functional and imperative modules directly to compact WebAssembly, native binaries, and JavaScript &mdash; making deterministic archival data pipelines portable across browsers and servers &#x1F680;.</p>" +
    "<p>ISO 28500 WARC 1.1 captures raw HTTP exchanges together with cryptographic block and payload digests, SURT canonical URLs, and multi-member RFC 1952 Gzip compression for random-access retrieval at petabyte crawl scale.</p>" +
    "<p>Building high-signal pretraining corpora from web archives requires linear-time HTML cleaning, transparent HTTP content-encoding decompression, FineWeb-style heuristic filtering, exact SHA-256 deduplication, and locality-sensitive SimHash and MinHash near-duplicate removal.</p>" +
    "<p>Every fingerprinting step in this library relies strictly on unsigned 64-bit integer arithmetic so that corpus digests and deduplication decisions remain bit-identical across WebAssembly, JavaScript, and native CPU backends.</p>"

  let en_html = "<!DOCTYPE html><html lang=\"en\"><head>" +
    "<title>MoonBit WebAssembly &amp; WARC Archiving Guide &mdash; 2026</title>" +
    "<style>.nav { display: flex; } .ad { color: red; }</style>" +
    "<script>var fake = \"<title>Script Trap</title>\"; if (a < b && c > d) { console.log(1); }</script>" +
    "</head><body>" +
    "<header><nav><a href=\"/\">Home</a> <a href=\"/archive\">Archive</a></nav></header>" +
    "<main><article><h1>MoonBit WebAssembly and WARC Pipelines</h1>" +
    en_body_core +
    "<p>Archival engineering edition: updated November 2026.</p>" +
    "</article></main>" +
    "<footer>Copyright &copy; 2026 Example Web Archive Consortium.</footer>" +
    "</body></html>"

  let en_gz = @gzip.compress(@utf8.encode(en_html), level=6)
  let en_resp_bytes = @utf8.encode(
      "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Encoding: gzip\r\n\r\n",
    ) +
    en_gz
  let r2_en = @codec.build_response(
    record_id="<urn:uuid:corpus-sample-0002>",
    date="2026-12-01T08:05:00Z",
    target_uri="https://docs.example.org/articles/moonbit-warc-guide.html",
    en_resp_bytes,
  )

  let zh_body_core = "<p>MoonBit 是一门面向云计算与边缘计算的现代编程语言，支持直接编译为高效紧凑的 WebAssembly、原生二进制与 JavaScript 目标代码，非常适合构建跨平台的网页归档与数据处理工具链。</p>" +
    "<p>遵循 ISO 28500 标准的 WARC 1.1 网页归档格式完整保留了 HTTP 响应头、内容编码与加密校验摘要，配合多成员 Gzip 压缩布局与 CDXJ 索引即可实现低内存流式解析与精确字节范围定位。</p>" +
    "<p>面向大语言模型训练的语料清洗流程需要去除脚本、样式表与导航栏噪声，自动识别文本语种并结合字符质量指标、SHA-256 精确去重以及 SimHash 与 MinHash 近似去重算法，持续沉淀高价值中文与多语种知识文档。</p>"

  let zh_html = "<!DOCTYPE html><html lang=\"zh\"><head>" +
    "<title>MoonBit 开源生态与网页归档实践</title>" +
    "</head><body>" +
    "<nav><a href=\"/\">首页</a> <a href=\"/blog\">博客</a></nav>" +
    "<main><article><h1>MoonBit 开源生态与网页归档实践</h1>" +
    zh_body_core +
    "</article></main>" +
    "<footer>版权所有 &copy; 2026 开放归档实验室</footer>" +
    "</body></html>"

  let r3_zh = @codec.build_response(
    record_id="<urn:uuid:corpus-sample-0003>",
    date="2026-12-01T08:10:00Z",
    target_uri="https://cn.example.org/blog/moonbit-web-archive.html",
    @utf8.encode(
      "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\n\r\n" +
      zh_html,
    ),
  )

  // Near-duplicate of r2_en: identical core paragraphs, minor date/edition tweak + ad aside
  let en_near_dup_html = "<!DOCTYPE html><html lang=\"en\"><head>" +
    "<title>Mirror: MoonBit WebAssembly &amp; WARC Guide</title>" +
    "</head><body>" +
    "<aside>Sponsored Cloud Promo Banner &mdash; Subscribe Today!</aside>" +
    "<main><article><h1>MoonBit WebAssembly and WARC Pipelines</h1>" +
    en_body_core +
    "<p>Archival engineering edition: updated November 2027.</p>" +
    "</article></main>" +
    "<footer>Syndicated by Mirror Network 2026.</footer>" +
    "</body></html>"

  let r4_near_dup = @codec.build_response(
    record_id="<urn:uuid:corpus-sample-0004>",
    date="2026-12-01T08:15:00Z",
    target_uri="https://mirror.example.org/repost/moonbit-warc-guide.html",
    @utf8.encode(
      "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\n\r\n" +
      en_near_dup_html,
    ),
  )

  // Exact duplicate of r3_zh on a different mirror URL with different nav/footer chrome
  let zh_exact_dup_html = "<!DOCTYPE html><html lang=\"zh\"><head>" +
    "<title>镜像站点：MoonBit 网页归档</title>" +
    "</head><body>" +
    "<header><nav><a href=\"/\">镜像首页</a></nav></header>" +
    "<main><article><h1>MoonBit 开源生态与网页归档实践</h1>" +
    zh_body_core +
    "</article></main>" +
    "<footer>由第三方镜像节点同步存档</footer>" +
    "</body></html>"

  let r5_exact_dup = @codec.build_response(
    record_id="<urn:uuid:corpus-sample-0005>",
    date="2026-12-01T08:20:00Z",
    target_uri="https://cn-mirror.example.org/articles/moonbit-web-archive.html",
    @utf8.encode(
      "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\n\r\n" +
      zh_exact_dup_html,
    ),
  )

  // Low-quality symbol-heavy boilerplate (>= 80 chars, alpha_ratio << 0.50)
  let low_quality_html = "<html><head><title>Promo 999</title></head><body>" +
    "<p>$$$ 99999 *** 88888 === !!! ### 123456 --- @@@ %%% 77777 *** $$$ 44444 === !!! ### 20260101 --- @@@ %%% 99% +++ *** === $$$ ### 55555 !!! @@@ 00000</p>" +
    "</body></html>"

  let r6_low_quality = @codec.build_response(
    record_id="<urn:uuid:corpus-sample-0006>",
    date="2026-12-01T08:25:00Z",
    target_uri="https://spam.example.org/promo-999.html",
    @utf8.encode(
      "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\n\r\n" +
      low_quality_html,
    ),
  )

  // HTTP 404 Not Found
  let not_found_html = "<html><head><title>404 Not Found</title></head><body>" +
    "<p>The requested archival document could not be located on this origin server. Please verify the URL or browse the index.</p>" +
    "</body></html>"

  let r7_not_found = @codec.build_response(
    record_id="<urn:uuid:corpus-sample-0007>",
    date="2026-12-01T08:30:00Z",
    target_uri="https://docs.example.org/missing-page.html",
    @utf8.encode(
      "HTTP/1.1 404 Not Found\r\nContent-Type: text/html; charset=utf-8\r\n\r\n" +
      not_found_html,
    ),
  )

  @codec.encode_all(
    [
      r1_warcinfo, r2_en, r3_zh, r4_near_dup, r5_exact_dup, r6_low_quality, r7_not_found,
    ],
    auto_digest=true,
  )
}
