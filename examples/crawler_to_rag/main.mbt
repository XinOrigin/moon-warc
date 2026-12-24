///|
fn format_saved_pct(total : Int64, fetched : Int64) -> String {
  let tenths = ((total - fetched) * 1000L + total / 2L) / total
  "\{(tenths / 10L).to_string()}.\{(tenths % 10L).to_string()}%"
}

///|
fn[T, E : Debug] ok(r : Result[T, E], msg : String) -> T {
  match r {
    Ok(v) => v
    Err(e) => abort("\{msg}: \{Debug::to_repr(e).to_string()}")
  }
}

///|
fn main {
  let req = b"GET /moonbit/warc.html HTTP/1.1\r\nHost: docs.example.org\r\n\r\n"
  let uri = "https://docs.example.org/moonbit/warc.html"
  let exchange_a = @warc.record_http_exchange_gz(
    request_id="<urn:uuid:crawl-req-1>",
    response_id="<urn:uuid:crawl-resp-1>",
    metadata_id="<urn:uuid:crawl-meta-1>",
    date="2026-11-28T01:00:00Z",
    target_uri=uri,
    request_bytes=req,
    response_bytes=b"HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nTransfer-Encoding: chunked\r\n\r\n26\r\n<html><body>MoonBit WARC</body></html>\r\n0\r\n\r\n",
    metadata_bytes=b"fetchTimeMs: 14\r\ncrawler: example-bot/1.0\r\n",
  )
  let exchange_b = @warc.record_http_exchange_gz(
    request_id="<urn:uuid:crawl-req-2>",
    response_id="<urn:uuid:crawl-resp-2>",
    date="2026-11-28T01:05:00Z",
    target_uri=uri,
    request_bytes=req,
    response_bytes=b"HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\n\r\n<html><body>MoonBit WARC v2</body></html>",
  )
  let archive_gz = exchange_a + exchange_b
  let n = archive_gz.length()
  let gz_reader = @warc.new_gz_reader()
  let records = []
  let mut pos = 0
  while pos < n {
    let end = if pos + 19 > n { n } else { pos + 19 }
    gz_reader.feed(archive_gz[pos:end])
    while true {
      match gz_reader.next_record() {
        Ok(Some(r)) => records.push(r)
        Ok(None) => break
        Err(e) => abort("Stream decode error: \{Debug::to_repr(e).to_string()}")
      }
    }
    pos = end
  }
  ignore(ok(gz_reader.finish(), "Stream finish error"))
  if !@warc.validate_archive(records).is_valid() {
    abort("Crawler capture validation failed")
  }
  let p1 = @warc.package_wacz(
    records,
    archive_gz,
    warc_filename="crawl-session.warc.gz",
    title="MoonBit Crawl Session",
    main_page_url=uri,
    main_page_date="2026-11-28T01:05:00Z",
  )
  let wacz_pkg = ok(p1, "WACZ package error")
  let wacz_verified = ok(@warc.verify_wacz(wacz_pkg.bytes), "WACZ verify error")
  let mut state = 0x12345678U
  let asset_payload = Bytes::makei(32768, _ => {
    state = state * 1664525U + 1013904223U
    ((state >> 24) & 0xffU).to_byte()
  })
  let asset_wire = b"WARC/1.1\r\nWARC-Type: resource\r\nWARC-Record-ID: <urn:uuid:crawl-asset-32k>\r\nWARC-Date: 2026-11-28T01:06:00Z\r\nWARC-Target-URI: https://docs.example.org/assets/media-32k.bin\r\nContent-Type: application/octet-stream\r\nContent-Length: 32768\r\n\r\n" +
    asset_payload +
    b"\r\n\r\n"
  let m1 = "Remote asset parse error"
  let asset_recs = ok(@warc.parse_archive(asset_wire), m1)
  let remote_archive_gz = archive_gz + @warc.encode_archive_gz(asset_recs)
  let m2 = "Remote gzip parse error"
  let remote_records = ok(@warc.parse_archive_gz(remote_archive_gz), m2)
  let p2 = @warc.package_wacz(
    remote_records,
    remote_archive_gz,
    warc_filename="crawl-session-remote.warc.gz",
    title="MoonBit Crawl Session Remote 206",
    main_page_url=uri,
    main_page_date="2026-11-28T01:05:00Z",
  )
  let remote_wacz_pkg = ok(p2, "Remote WACZ package error")
  let pb = remote_wacz_pkg.bytes
  let ts = "20261128010400"
  let sim = @warc.simulate_remote_wacz_replay(pb, uri, ts, tail_bytes=2048L)
  let m3 = "Remote WACZ replay error"
  let (remote_idx, remote_replay, remote_reqs) = ok(sim, m3)
  let hs = remote_replay.http_status
  let st2 = remote_replay.stats
  if hs != Some(200) || st2.round_trips != 3 || st2.bandwidth_saved_pct <= 65.0 {
    abort("Remote HTTP 206 replay invariants failed")
  }
  let flt = @pipeline.ArchiveFilter::new(
    surt_prefix="org,example,docs)",
    status_min=200,
    status_max=200,
  )
  let docs_only = @warc.filter_records(records, flt)
  let jsonl = @warc.export_jsonl(docs_only)
  let s1 = "moon-warc v\{@warc.library_version()} Example: Crawler Capture -> .warc.gz -> WarcGzReader -> WACZ 1.1.1 -> Remote 206 & Corpus RAG JSONL\nCaptured: bytes=\{n.to_string()} records=\{records.length().to_string()} valid=\{@warc.validate_archive(records).is_valid().to_string()} errors=\{@warc.validate_archive(records).error_count.to_string()}"
  let s2 = "WACZ 1.1.1 datapackage bytes=\{wacz_pkg.datapackage_json.length().to_string()} cdxj_entries=\{wacz_verified.cdxj_entry_count.to_string()}"
  let s3 = "WACZ digest: \{wacz_pkg.datapackage_digest_json}\nWACZ binary .wacz: bytes=\{wacz_pkg.bytes.length().to_string()} entries=\{wacz_verified.entry_count.to_string()} pages=\{wacz_verified.page_count.to_string()} range_verified=\{wacz_verified.range_verified_records.to_string()}"
  let s4 = "Closest hit @20261128010400: ts=\{remote_replay.cdxj_entry.timestamp} offset=\{remote_replay.cdxj_entry.offset.to_string()} length=\{remote_replay.cdxj_entry.length.to_string()}\nRAG JSONL lines: \{docs_only.length().to_string()}"
  let s5 = "Remote HTTP 206 replay: wacz=\{pb.length().to_string()}B rtts=\{st2.round_trips.to_string()} requests=\{remote_reqs.length().to_string()} fetched=\{st2.fetched_bytes.to_string()}B saved=\{format_saved_pct(st2.total_archive_bytes, st2.fetched_bytes)} index_entries=\{remote_idx.cdxj_entries.length().to_string()} status=\{hs.map(fn(c) { c.to_string() }).unwrap_or("-")} body=\{remote_replay.body_text}"
  let corpus_raw = @warc.sample_corpus_warc_bytes()
  let corpus_recs = ok(@warc.parse_archive(corpus_raw), "Corpus parse error")
  let corpus_res = @warc.build_corpus(corpus_recs)
  let corpus_jsonl = @warc.export_corpus_jsonl(corpus_res)
  let s6 = "Corpus pipeline: records=\{corpus_res.stats.total_records.to_string()} kept=\{corpus_res.stats.kept_documents.to_string()} exact_dup=\{corpus_res.stats.dropped_exact_dup.to_string()} near_dup=\{corpus_res.stats.dropped_near_dup.to_string()} low_quality=\{corpus_res.stats.dropped_low_quality.to_string()} jsonl_lines=\{corpus_jsonl.split("\n").filter(fn(l) { l.length() > 0 }).count().to_string()}"
  println(s1 + "\n" + s2 + "\n" + s3 + "\n" + s4)
  println(jsonl + "\n" + s5 + "\n" + s6)
  for doc in corpus_res.documents {
    let s7 = "  corpus_doc lang=\{doc.language} chars=\{doc.char_count.to_string()} simhash=\{doc.simhash} url=\{doc.url}"
    println(s7)
  }
}
