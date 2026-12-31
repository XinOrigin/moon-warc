///|
fn summary_line(
  total_records : Int32,
  kept_documents : Int32,
  dropped_exact_dup : Int32,
  dropped_near_dup : Int32,
  dropped_low_quality : Int32,
  dropped_http_status : Int32,
) -> String {
  "moon-warc v\{@warc.library_version()} corpus_to_jsonl: records=\{total_records.to_string()} kept=\{kept_documents.to_string()} exact_dup=\{dropped_exact_dup.to_string()} near_dup=\{dropped_near_dup.to_string()} low_quality=\{dropped_low_quality.to_string()} http_status=\{dropped_http_status.to_string()}"
}

///|
fn main {
  let records = match @warc.parse_archive(@warc.sample_corpus_warc_bytes()) {
    Ok(recs) => recs
    Err(e) =>
      abort("sample corpus parse error: \{Debug::to_repr(e).to_string()}")
  }
  let result = @warc.build_corpus(records)
  let st = result.stats
  eprintln(
    summary_line(
      st.total_records,
      st.kept_documents,
      st.dropped_exact_dup,
      st.dropped_near_dup,
      st.dropped_low_quality,
      st.dropped_http_status,
    ),
  )
  let jsonl = @warc.export_corpus_jsonl(result)
  jsonl
  .split("\n")
  .each(fn(lv) { if !lv.is_empty() { println(lv.to_owned()) } })
}
