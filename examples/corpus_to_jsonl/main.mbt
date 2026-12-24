///|
fn main {
  let raw = @warc.sample_corpus_warc_bytes()
  let records = match @warc.parse_archive(raw) {
    Ok(recs) => recs
    Err(e) =>
      abort("sample corpus parse error: \{Debug::to_repr(e).to_string()}")
  }
  let result = @warc.build_corpus(records)
  let st = result.stats
  eprintln(
    "moon-warc v\{@warc.library_version()} corpus_to_jsonl: records=\{st.total_records.to_string()} kept=\{st.kept_documents.to_string()} exact_dup=\{st.dropped_exact_dup.to_string()} near_dup=\{st.dropped_near_dup.to_string()} low_quality=\{st.dropped_low_quality.to_string()} http_status=\{st.dropped_http_status.to_string()}",
  )
  let jsonl = @warc.export_corpus_jsonl(result)
  for lv in jsonl.split("\n") {
    let line = lv.to_owned()
    if !line.is_empty() {
      println(line)
    }
  }
}
