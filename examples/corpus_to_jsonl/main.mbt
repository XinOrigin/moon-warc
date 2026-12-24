///|
fn main {
  let records = match @warc.parse_archive(@warc.sample_corpus_warc_bytes()) {
    Ok(recs) => recs
    Err(e) =>
      abort("sample corpus parse error: \{Debug::to_repr(e).to_string()}")
  }
  let result = @warc.build_corpus(records)
  let s = "moon-warc v\{@warc.library_version()} corpus_to_jsonl: records=\{result.stats.total_records.to_string()} kept=\{result.stats.kept_documents.to_string()} exact_dup=\{result.stats.dropped_exact_dup.to_string()} near_dup=\{result.stats.dropped_near_dup.to_string()} low_quality=\{result.stats.dropped_low_quality.to_string()} http_status=\{result.stats.dropped_http_status.to_string()}"
  eprintln(s)
  let jsonl = @warc.export_corpus_jsonl(result)
  jsonl
  .split("\n")
  .each(fn(lv) { if !lv.is_empty() { println(lv.to_owned()) } })
}
