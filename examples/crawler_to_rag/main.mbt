///|
fn main {
  println(
    "moon-warc v\{@warc.library_version()} Example: Crawler Capture -> .warc.gz -> WarcGzReader -> WACZ 1.1.1 -> Remote 206 & Corpus RAG JSONL",
  )

  // 1. Capture crawled HTTP exchanges directly as linked RFC 1952 multi-member .warc.gz
  let exchange_a = @warc.record_http_exchange_gz(
    request_id="<urn:uuid:crawl-req-1>",
    response_id="<urn:uuid:crawl-resp-1>",
    metadata_id="<urn:uuid:crawl-meta-1>",
    date="2026-11-28T01:00:00Z",
    target_uri="https://docs.example.org/moonbit/warc.html",
    request_bytes=b"GET /moonbit/warc.html HTTP/1.1\r\nHost: docs.example.org\r\n\r\n",
    response_bytes=b"HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nTransfer-Encoding: chunked\r\n\r\n26\r\n<html><body>MoonBit WARC</body></html>\r\n0\r\n\r\n",
    metadata_bytes=b"fetchTimeMs: 14\r\ncrawler: example-bot/1.0\r\n",
  )
  let exchange_b = @warc.record_http_exchange_gz(
    request_id="<urn:uuid:crawl-req-2>",
    response_id="<urn:uuid:crawl-resp-2>",
    date="2026-11-28T01:05:00Z",
    target_uri="https://docs.example.org/moonbit/warc.html",
    request_bytes=b"GET /moonbit/warc.html HTTP/1.1\r\nHost: docs.example.org\r\n\r\n",
    response_bytes=b"HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\n\r\n<html><body>MoonBit WARC v2</body></html>",
  )
  let archive_gz = exchange_a + exchange_b

  // 2. Stream chunk-by-chunk (19B chunks) via Sans-IO WarcGzReader
  let gz_reader = @warc.new_gz_reader()
  let records = []
  let mut pos = 0
  while pos < archive_gz.length() {
    let end = if pos + 19 > archive_gz.length() {
      archive_gz.length()
    } else {
      pos + 19
    }
    gz_reader.feed(archive_gz[pos:end])
    while true {
      match gz_reader.next_record() {
        Ok(Some(r)) => records.push(r)
        Ok(None) => break
        Err(e) => {
          println("Stream decode error: \{Debug::to_repr(e).to_string()}")
          return
        }
      }
    }
    pos = end
  }
  match gz_reader.finish() {
    Ok(_) => ()
    Err(e) => {
      println("Stream finish error: \{Debug::to_repr(e).to_string()}")
      return
    }
  }

  // 3. Validate ISO 28500 conformance, package binary WACZ 1.1.1, and verify in memory
  let report = @warc.validate_archive(records)
  let wacz_pkg = match
    @warc.package_wacz(
      records,
      archive_gz,
      warc_filename="crawl-session.warc.gz",
      title="MoonBit Crawl Session",
      main_page_url="https://docs.example.org/moonbit/warc.html",
      main_page_date="2026-11-28T01:05:00Z",
    ) {
    Ok(pkg) => pkg
    Err(e) => {
      println("WACZ package error: \{Debug::to_repr(e).to_string()}")
      return
    }
  }
  let wacz_verified = match @warc.verify_wacz(wacz_pkg.bytes) {
    Ok(info) => info
    Err(e) => {
      println("WACZ verify error: \{Debug::to_repr(e).to_string()}")
      return
    }
  }

  // 4. Simulate HTTP 206 Partial Content remote replay (reusing packaged CDXJ index)
  let (remote_idx, remote_replay, remote_reqs) = match
    @warc.simulate_remote_wacz_replay(
      wacz_pkg.bytes,
      "https://docs.example.org/moonbit/warc.html",
      "20261128010400",
    ) {
    Ok(res) => res
    Err(e) => {
      println("Remote WACZ replay error: \{Debug::to_repr(e).to_string()}")
      return
    }
  }
  let hit = remote_replay.cdxj_entry

  // 5. Filter clean HTTP 200 captures & export UTF-8 LLM RAG JSONL
  let docs_only = @warc.filter_records(
    records,
    @pipeline.ArchiveFilter::new(
      surt_prefix="org,example,docs)",
      status_min=200,
      status_max=200,
    ),
  )
  let jsonl = @warc.export_jsonl(docs_only)

  println(
    "Captured: bytes=\{archive_gz.length().to_string()} records=\{records.length().to_string()} valid=\{report.is_valid().to_string()} errors=\{report.error_count.to_string()}",
  )
  println(
    "WACZ 1.1.1 datapackage bytes=\{wacz_pkg.datapackage_json.length().to_string()} cdxj_entries=\{wacz_verified.cdxj_entry_count.to_string()}",
  )
  println("WACZ digest: \{wacz_pkg.datapackage_digest_json}")
  println(
    "WACZ binary .wacz: bytes=\{wacz_pkg.bytes.length().to_string()} entries=\{wacz_verified.entry_count.to_string()} pages=\{wacz_verified.page_count.to_string()} range_verified=\{wacz_verified.range_verified_records.to_string()}",
  )
  println(
    "Closest hit @20261128010400: ts=\{hit.timestamp} offset=\{hit.offset.to_string()} length=\{hit.length.to_string()}",
  )
  println("RAG JSONL lines: \{docs_only.length().to_string()}")
  println(jsonl)

  // 6. Report HTTP 206 Range Time Machine replay & run FineWeb-style corpus dedup pipeline
  let replay_status = match remote_replay.http_status {
    Some(code) => code.to_string()
    None => "-"
  }
  println(
    "Remote HTTP 206 replay: rtts=\{remote_replay.stats.round_trips.to_string()} requests=\{remote_reqs.length().to_string()} fetched=\{remote_replay.stats.fetched_bytes.to_string()}B index_entries=\{remote_idx.cdxj_entries.length().to_string()} status=\{replay_status} body=\{remote_replay.body_text}",
  )

  let corpus_raw = @warc.sample_corpus_warc_bytes()
  let corpus_recs = match @warc.parse_archive(corpus_raw) {
    Ok(recs) => recs
    Err(e) => {
      println("Corpus parse error: \{Debug::to_repr(e).to_string()}")
      return
    }
  }
  let corpus_res = @warc.build_corpus(corpus_recs)
  let corpus_jsonl = @warc.export_corpus_jsonl(corpus_res)
  let mut corpus_jsonl_lines = 0
  for lv in corpus_jsonl.split("\n") {
    let line = lv.to_owned()
    if !line.is_empty() {
      corpus_jsonl_lines = corpus_jsonl_lines + 1
    }
  }
  let st = corpus_res.stats
  println(
    "Corpus pipeline: records=\{st.total_records.to_string()} kept=\{st.kept_documents.to_string()} exact_dup=\{st.dropped_exact_dup.to_string()} near_dup=\{st.dropped_near_dup.to_string()} low_quality=\{st.dropped_low_quality.to_string()} jsonl_lines=\{corpus_jsonl_lines.to_string()}",
  )
  for doc in corpus_res.documents {
    println(
      "  corpus_doc lang=\{doc.language} chars=\{doc.char_count.to_string()} simhash=\{doc.simhash} url=\{doc.url}",
    )
  }
}
