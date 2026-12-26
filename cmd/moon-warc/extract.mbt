///|
struct ExtractParams {
  dedup : String
  min_chars : Int32
  max_chars : Int32
  max_docs : Int32
  url_prefix : String?
  from_ts : String?
  to_ts : String?
  allowed_languages : Array[String]?
  max_body_bytes : Int32
  artifact_format : String
  status_min : Int32
  status_max : Int32
  mime : String
}

///|
fn extract_params_from_options(opts : Options) -> ExtractParams raise CliError {
  let dedup = opts.extract_dedup.unwrap_or("none")
  if !["none", "exact", "simhash", "minhash", "hybrid"].contains(dedup) {
    raise Usage(
      "--dedup must be none, exact, simhash, minhash, or hybrid, got '\{dedup}'",
    )
  }
  let min_chars = opts.min_chars.unwrap_or(80)
  if min_chars < 0 || min_chars > 100000 {
    raise Usage(
      "--min-chars requires an integer in [0, 100000], got '\{min_chars}'",
    )
  }
  let max_chars = opts.max_chars.unwrap_or(500000)
  if max_chars < 1000 || max_chars > 2000000 {
    raise Usage(
      "--max-chars requires an integer in [1000, 2000000], got '\{max_chars}'",
    )
  }
  if min_chars > max_chars {
    raise Usage("--min-chars must be <= --max-chars")
  }
  let max_docs = opts.max_documents.unwrap_or(1000)
  if max_docs < 1 || max_docs > 1000000 {
    raise Usage(
      "--max-docs requires an integer in [1, 1000000], got '\{max_docs}'",
    )
  }
  let max_body_bytes = opts.max_body_bytes.unwrap_or(2097152L)
  if max_body_bytes < 1L || max_body_bytes > 16777216L {
    raise Usage(
      "--max-body-bytes requires an integer in [1, 16777216], got '\{max_body_bytes}'",
    )
  }
  let artifact_format = opts.artifact_format.unwrap_or("jsonl")
  if artifact_format != "jsonl" && artifact_format != "jsonl.gz" {
    raise Usage(
      "--artifact-format must be jsonl or jsonl.gz, got '\{artifact_format}'",
    )
  }
  let status_min = opts.status_min.unwrap_or(200)
  let status_max = opts.status_max.unwrap_or(299)
  if status_min > status_max {
    raise Usage("--status-min must be <= --status-max")
  }
  let mime = opts.mime.unwrap_or("text/html")
  let mime_trimmed = mime.trim()
  if mime_trimmed.is_empty() || mime_trimmed.char_length() > 128 {
    raise Usage("--mime requires a non-empty value of at most 128 characters")
  }
  let from_ts = match opts.from_ts {
    Some(v) => Some(validate_timestamp_flag("--from", v, '0'))
    None => None
  }
  let to_ts = match opts.to_ts {
    Some(v) => Some(validate_timestamp_flag("--to", v, '9'))
    None => None
  }
  let allowed_languages = match opts.allowed_languages {
    Some(csv) => {
      let langs : Array[String] = []
      for part in csv.split(",") {
        let lang = part.trim().to_owned()
        if lang.is_empty() {
          continue
        }
        if lang.char_length() > 16 {
          raise Usage("--allowed-languages entries must be <= 16 characters")
        }
        langs.push(lang)
      }
      if langs.length() > 32 {
        raise Usage("--allowed-languages accepts at most 32 languages")
      }
      if langs.is_empty() {
        None
      } else {
        Some(langs)
      }
    }
    None => None
  }
  {
    dedup,
    min_chars,
    max_chars,
    max_docs,
    url_prefix: opts.url_prefix,
    from_ts,
    to_ts,
    allowed_languages,
    max_body_bytes: max_body_bytes.to_int(),
    artifact_format,
    status_min,
    status_max,
    mime,
  }
}

///|
fn validate_timestamp_flag(
  flag : String,
  value : String,
  pad : Char,
) -> String raise CliError {
  let trimmed = value.trim().to_owned()
  if trimmed.length() < 4 || trimmed.length() > 17 {
    raise Usage(
      "\{flag} requires 4-17 digits (YYYY...YYYYMMDDhhmmssSSS), got '\{value}'",
    )
  }
  for ch in trimmed {
    let c = ch.to_int()
    if c < 48 || c > 57 {
      raise Usage(
        "\{flag} requires 4-17 digits (YYYY...YYYYMMDDhhmmssSSS), got '\{value}'",
      )
    }
  }
  trimmed.pad_end(17, pad)
}

///|
fn normalize_warc_date(raw : String) -> String {
  match @header.WarcDate::parse(raw) {
    Ok(d) => {
      let frac = match d.fraction {
        Some(f) => f.pad_end(3, '0')[:3].to_owned()
        None => "000"
      }
      d.to_cdxj_timestamp() + frac
    }
    Err(_) => {
      let sb = StringBuilder()
      for ch in raw {
        let c = ch.to_int()
        if c >= 48 && c <= 57 {
          sb.write_char(ch)
        }
      }
      let digits = sb.to_string()
      if digits.is_empty() {
        ""
      } else if digits.length() > 17 {
        digits[:17].to_owned()
      } else {
        digits.pad_end(17, '0')
      }
    }
  }
}

///|
fn extract_record_matches_filter(
  rec : @codec.WarcRecord,
  params : ExtractParams,
) -> Bool {
  match params.url_prefix {
    Some(prefix) =>
      if !rec.header.target_uri().unwrap_or("").has_prefix(prefix) {
        return false
      }
    None => ()
  }
  if params.from_ts is Some(_) || params.to_ts is Some(_) {
    let ts = normalize_warc_date(rec.header.warc_date().unwrap_or(""))
    if ts.is_empty() {
      return false
    }
    match params.from_ts {
      Some(from) => if ts < from { return false }
      None => ()
    }
    match params.to_ts {
      Some(to) => if ts > to { return false }
      None => ()
    }
  }
  true
}

///|
fn extract_mime_matches(filter : String, mime : String) -> Bool {
  let f = filter.trim().to_lower()
  let m = mime.trim().to_lower()
  if f == "*/*" {
    true
  } else if f.has_suffix("*") {
    let prefix = f[:f.length() - 1]
    m.has_prefix(prefix)
  } else {
    m == f
  }
}

///|
fn extract_record_matches_mime(
  rec : @codec.WarcRecord,
  params : ExtractParams,
) -> Bool {
  if rec.header.warc_type() != Some(@header.Response) {
    return false
  }
  match @http_payload.parse_http_response(rec.payload) {
    Ok(resp) =>
      match resp.content_type_mime() {
        Some(mime) => extract_mime_matches(params.mime, mime)
        None => false
      }
    Err(_) => false
  }
}

///|
fn corpus_doc_from_extracted(doc : @corpus.CorpusDocument) -> CorpusDoc {
  {
    line: "",
    record_id: doc.record_id,
    url: doc.url,
    title: doc.title,
    language: doc.language,
    text: doc.text,
    char_count: doc.char_count,
    word_count: doc.word_count,
    alpha_ratio: doc.alpha_ratio,
    duplicate_line_ratio: doc.duplicate_line_ratio,
    unique_token_ratio: doc.unique_token_ratio,
    quality_score: doc.quality_score,
    content_sha256: doc.content_sha256,
    simhash: doc.simhash,
    link_count: None,
  }
}

///|
fn extract_languages_json(languages : Map[String, Int32]) -> String {
  let keys : Array[String] = []
  for k, _ in languages {
    keys.push(k)
  }
  keys.sort_by(fn(a, b) { a.lexical_compare(b) })
  keys.map(k => q(k) + ":" + languages[k].to_string()).join(",")
}

///|
fn extract_summary_json(
  file : String,
  output : String,
  format : String,
  records_scanned : Int32,
  html_candidates : Int32,
  kept : Int32,
  dropped_non_html : Int32,
  dropped_http_status : Int32,
  dropped_too_short : Int32,
  dropped_low_quality : Int32,
  dropped_language : Int32,
  dropped_exact_dup : Int32,
  dropped_near_dup : Int32,
  dropped_unsupported : Int32,
  total_input_bytes : Int64,
  total_output_chars : Int64,
  languages : Map[String, Int32],
  jsonl_bytes : Int32,
) -> String {
  "{\"ok\":true,\"file\":" +
  q(file) +
  ",\"output\":" +
  q(output) +
  ",\"format\":" +
  q(format) +
  ",\"records\":" +
  records_scanned.to_string() +
  ",\"html_candidates\":" +
  html_candidates.to_string() +
  ",\"kept_documents\":" +
  kept.to_string() +
  ",\"dropped\":{\"non_html\":" +
  dropped_non_html.to_string() +
  ",\"http_status\":" +
  dropped_http_status.to_string() +
  ",\"too_short\":" +
  dropped_too_short.to_string() +
  ",\"low_quality\":" +
  dropped_low_quality.to_string() +
  ",\"language\":" +
  dropped_language.to_string() +
  ",\"exact_dup\":" +
  dropped_exact_dup.to_string() +
  ",\"near_dup\":" +
  dropped_near_dup.to_string() +
  ",\"unsupported_encoding\":" +
  dropped_unsupported.to_string() +
  "},\"total_input_bytes\":" +
  total_input_bytes.to_string() +
  ",\"total_output_chars\":" +
  total_output_chars.to_string() +
  ",\"languages\":{" +
  extract_languages_json(languages) +
  "},\"jsonl_bytes\":" +
  jsonl_bytes.to_string() +
  "}"
}

///|
async fn cmd_extract(path : String, opts : Options) -> Int32 raise CliError {
  let params = extract_params_from_options(opts)
  let out_path = require_output(opts, "extract requires -o <out.jsonl>")
  let cfg : @corpus.CorpusConfig = {
    ..@corpus.CorpusConfig::default(),
    min_chars: params.min_chars,
    max_chars: params.max_chars,
    allowed_languages: params.allowed_languages,
    keep_http_status_min: params.status_min,
    keep_http_status_max: params.status_max,
    max_html_scan_bytes: params.max_body_bytes,
    dedup_mode: @corpus.ExactOnly,
  }
  let mut records_scanned = 0
  let mut html_candidates = 0
  let mut dropped_non_html = 0
  let mut dropped_http_status = 0
  let mut dropped_too_short = 0
  let mut dropped_low_quality = 0
  let mut dropped_language = 0
  let mut dropped_exact_dup = 0
  let mut dropped_near_dup = 0
  let mut total_input_bytes = 0L
  let unsupported : Map[String, Int32] = Map([])
  let all_docs : Array[@corpus.CorpusDocument] = []
  let process_record = fn(rec : @codec.WarcRecord) {
    if all_docs.length() >= params.max_docs {
      return
    }
    records_scanned += 1
    if !extract_record_matches_filter(rec, params) {
      return
    }
    if !extract_record_matches_mime(rec, params) {
      dropped_non_html += 1
      return
    }
    let pipe = @corpus.CorpusPipeline::new(config=cfg)
    let _ = pipe.feed_record(rec)
    let st = pipe.stats()
    html_candidates += st.html_candidates
    dropped_non_html += st.dropped_non_html
    dropped_http_status += st.dropped_http_status
    dropped_too_short += st.dropped_too_short
    dropped_low_quality += st.dropped_low_quality
    dropped_language += st.dropped_language
    dropped_exact_dup += st.dropped_exact_dup
    dropped_near_dup += st.dropped_near_dup
    total_input_bytes += st.total_input_bytes
    for k, v in pipe.unsupported_encoding_counts() {
      unsupported[k] = unsupported.get(k).unwrap_or(0) + v
    }
    let docs = pipe.documents()
    if docs.length() > 0 {
      all_docs.push(docs[0])
    }
  }
  let format = detect_format(path, read_prefix(path, 8)) catch {
    Data(msg) => return report_data_error(opts.json, msg)
    e => raise e
  }
  if format is Wacz {
    let loaded = load_wacz(path) catch {
      Data(msg) => return report_data_error(opts.json, msg)
      e => raise e
    }
    for rec in loaded.records {
      process_record(rec)
    }
  } else {
    let outcome = scan_warc_stream(path, format, fn(rec) { process_record(rec) }) catch {
      Data(msg) => return report_data_error(opts.json, msg)
      e => raise e
    }
    if outcome.parse_error is Some(msg) {
      return report_data_error(opts.json, msg)
    }
  }
  let kept_docs : Array[@corpus.CorpusDocument] = []
  if params.dedup == "none" {
    for doc in all_docs {
      kept_docs.push(doc)
    }
  } else {
    let cdocs = all_docs.map(corpus_doc_from_extracted)
    let dparams : DedupParams = {
      dedup_method: params.dedup,
      simhash_max_hamming: 3,
      minhash_threshold: 0.8,
      keep: "first",
      preview_clusters: 0,
      max_documents: params.max_docs,
    }
    let outcome = dedup_corpus_docs(cdocs, dparams)
    dropped_exact_dup += outcome.dropped_exact
    dropped_near_dup += outcome.dropped_simhash + outcome.dropped_minhash
    for idx in outcome.kept_indices {
      kept_docs.push(all_docs[idx])
    }
  }
  let mut unsupported_total = 0
  for _, v in unsupported {
    unsupported_total += v
  }
  let low_quality_only = if dropped_low_quality > unsupported_total {
    dropped_low_quality - unsupported_total
  } else {
    0
  }
  let mut output_chars = 0L
  let languages : Map[String, Int32] = Map([])
  for doc in kept_docs {
    output_chars += doc.char_count.to_int64()
    let lang = if doc.language.is_empty() { "unknown" } else { doc.language }
    languages[lang] = languages.get(lang).unwrap_or(0) + 1
  }
  let kept = kept_docs.length()
  let stats : @corpus.CorpusStats = {
    total_records: records_scanned,
    html_candidates,
    kept_documents: kept,
    dropped_non_html,
    dropped_http_status,
    dropped_too_short,
    dropped_low_quality: low_quality_only,
    dropped_language,
    dropped_exact_dup,
    dropped_near_dup,
    total_input_bytes,
    total_output_chars: output_chars,
  }
  let jsonl = @corpus.export_corpus_jsonl({ documents: kept_docs, stats, })
  let raw = @utf8.encode(jsonl)
  let bytes = if params.artifact_format == "jsonl.gz" {
    @gzip.compress(raw[:])
  } else {
    raw
  }
  write_file_bytes(out_path, bytes)
  if opts.json {
    println(
      extract_summary_json(
        path,
        out_path,
        params.artifact_format,
        records_scanned,
        html_candidates,
        kept,
        dropped_non_html,
        dropped_http_status,
        dropped_too_short,
        low_quality_only,
        dropped_language,
        dropped_exact_dup,
        dropped_near_dup,
        unsupported_total,
        total_input_bytes,
        output_chars,
        languages,
        bytes.length(),
      ),
    )
  } else {
    println(
      "Extracted: \{kept} document(s) from \{records_scanned} record(s) -> \{out_path}\nDropped: non_html=\{dropped_non_html} http_status=\{dropped_http_status} too_short=\{dropped_too_short} low_quality=\{low_quality_only} language=\{dropped_language} exact_dup=\{dropped_exact_dup} near_dup=\{dropped_near_dup} unsupported_encoding=\{unsupported_total}",
    )
  }
  0
}
