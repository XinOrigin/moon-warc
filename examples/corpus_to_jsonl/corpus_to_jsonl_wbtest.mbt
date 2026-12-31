///|
test "corpus_to_jsonl summary matches README" {
  let records = @warc.parse_archive(@warc.sample_corpus_warc_bytes()).unwrap()
  let result = @warc.build_corpus(records)
  let st = result.stats
  assert_eq(
    summary_line(
      st.total_records,
      st.kept_documents,
      st.dropped_exact_dup,
      st.dropped_near_dup,
      st.dropped_low_quality,
      st.dropped_http_status,
    ),
    "moon-warc v0.9.0 corpus_to_jsonl: records=7 kept=2 exact_dup=1 near_dup=1 low_quality=1 http_status=1",
  )
}

///|
test "corpus_to_jsonl emits documented RFC 8259 JSONL fields" {
  let records = @warc.parse_archive(@warc.sample_corpus_warc_bytes()).unwrap()
  let result = @warc.build_corpus(records)
  let jsonl = @warc.export_corpus_jsonl(result)
  assert_true(jsonl.has_suffix("\n"))
  let lines = jsonl.split("\n").filter(fn(l) { l.length() > 0 }).to_array()
  assert_eq(lines.length(), 2)
  let expected_fields = [
    "record_id", "url", "surt", "date", "title", "language", "text", "char_count",
    "word_count", "alpha_ratio", "duplicate_line_ratio", "unique_token_ratio", "quality_score",
    "content_sha256", "simhash", "warc_offset", "warc_length",
  ]
  let languages = []
  for line in lines {
    let parsed = @json.parse(line) catch {
      _ => abort("corpus_to_jsonl emitted invalid JSON: \{line}")
    }
    let obj = match parsed {
      Json::Object(o) => o
      _ => abort("corpus_to_jsonl line is not a JSON object")
    }
    assert_eq(obj.length(), expected_fields.length())
    for field in expected_fields {
      assert_true(obj.contains(field))
    }
    match obj.get("language") {
      Some(Json::String(lang)) => languages.push(lang)
      _ => abort("corpus_to_jsonl line is missing language")
    }
  }
  assert_eq(languages, ["en", "zh"])
}
