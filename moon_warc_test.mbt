///|
test "root facade sample_archive_bytes parses, validates, indexes, resolves revisits, and round-trips" {
  assert_eq(@moon_warc.library_version(), "0.8.6")
  let raw = @moon_warc.sample_archive_bytes()
  let records = match @moon_warc.parse_archive(raw) {
    Ok(recs) => recs
    Err(_) => fail("parse_archive failed")
  }
  assert_eq(records.length(), 6)
  assert_eq(records[0].header.warc_type(), Some(@header.WarcInfo))
  assert_eq(records[1].header.warc_type(), Some(@header.Request))
  assert_eq(records[2].header.warc_type(), Some(@header.Response))
  assert_eq(records[3].header.warc_type(), Some(@header.Metadata))
  assert_eq(records[4].header.warc_type(), Some(@header.Resource))
  assert_eq(records[5].header.warc_type(), Some(@header.Revisit))

  // Verify response has both SHA-256 block digest and de-chunked payload digest
  assert_true(records[2].header.block_digest() is Some(_))
  assert_true(records[2].header.payload_digest() is Some(_))
  assert_true(records[4].header.block_digest() is Some(_))
  assert_true(records[4].header.payload_digest() is Some(_))

  let report = @moon_warc.validate_archive(records)
  assert_true(report.is_valid())
  assert_eq(report.record_count, 6)
  assert_eq(report.error_count, 0)
  assert_eq(report.warning_count, 0)

  let index = @moon_warc.build_cdxj_index(
    records,
    filename="sample-crawl-2026.warc",
  )
  let entries = index.entries()
  assert_eq(entries.length(), 3)
  assert_eq(entries[0].surt, "org,example)/index.html")
  assert_eq(entries[0].status, Some(200))
  assert_eq(entries[0].mime, Some("text/html"))
  assert_eq(entries[1].surt, "org,example)/index.html")
  assert_eq(entries[1].warc_type, "revisit")
  assert_eq(entries[2].surt, "org,example,cdn)/app.json")
  assert_eq(entries[2].warc_type, "resource")

  assert_eq(
    index.lookup_exact("https://example.org:443/index.html#section").length(),
    2,
  )
  match
    index.lookup_closest("https://example.org/index.html", "20261125121000") {
    Some(hit) => assert_eq(hit.warc_type, "revisit")
    None => fail("expected closest CDXJ hit")
  }

  let revisits = @moon_warc.resolve_revisits(records)
  assert_eq(revisits.length(), 1)
  assert_eq(revisits[0].match_kind, @validate.ByRecordId)
  assert_eq(revisits[0].target_index, Some(2))
  assert_eq(
    revisits[0].target_record_id,
    Some("<urn:uuid:00000000-0000-4000-8000-000000000003>"),
  )

  let reencoded = @moon_warc.encode_archive(records)
  assert_eq(reencoded, raw)
}

///|
test "root facade parse_archive rejects malformed stream and encode_archive preserves custom records" {
  assert_true(@moon_warc.parse_archive(b"NOT_A_WARC\r\n\r\n") is Err(_))
  let rec = @codec.build_resource(
    record_id="<urn:uuid:facade-res-1>",
    date="2026-11-25T13:00:00Z",
    target_uri="https://example.org/data.bin",
    content_type="application/octet-stream",
    b"\x00\x01\x02\x03",
  )
  let wire = @moon_warc.encode_archive([rec])
  let parsed = match @moon_warc.parse_archive(wire) {
    Ok(p) => p
    Err(_) => fail("parse_archive failed")
  }
  assert_eq(parsed.length(), 1)
  assert_eq(parsed[0].payload, b"\x00\x01\x02\x03")
  let rep = @moon_warc.validate_archive(parsed)
  assert_true(rep.is_valid())
}

///|
test "root facade segment_record and reassemble_segments round-trip with validation" {
  let raw = @moon_warc.sample_archive_bytes()
  let recs = match @moon_warc.parse_archive(raw) {
    Ok(r) => r
    Err(_) => fail("parse failed")
  }
  let orig = recs[2]
  let segs = match @moon_warc.segment_record(orig, max_segment_bytes=48) {
    Ok(s) => s
    Err(_) => fail("segment_record failed")
  }
  assert_true(segs.length() >= 3)
  let seg_wire = @moon_warc.encode_archive(segs)
  let reparsed = match @moon_warc.parse_archive(seg_wire) {
    Ok(r) => r
    Err(_) => fail("parse segmented failed")
  }
  let val = @moon_warc.validate_archive([recs[1], ..reparsed])
  assert_true(val.is_valid())
  assert_eq(val.error_count, 0)
  assert_eq(val.warning_count, 0)
  let rebuilt = match @moon_warc.reassemble_segments(reparsed) {
    Ok(r) => r
    Err(_) => fail("reassemble failed")
  }
  assert_eq(rebuilt.length(), 1)
  assert_eq(rebuilt[0].payload, orig.payload)
  assert_true(@moon_warc.validate_archive(rebuilt).is_valid())
}

///|
test "root facade filter_records and extract_subset produce self-consistent WARC" {
  let raw = @moon_warc.sample_archive_bytes()
  let recs = match @moon_warc.parse_archive(raw) {
    Ok(r) => r
    Err(_) => fail("parse failed")
  }
  let flt = @pipeline.ArchiveFilter::new(
    surt_prefix="org,example,cdn)",
    mime_prefix="application/json",
  )
  assert_eq(@moon_warc.filter_records(recs, flt).length(), 1)
  let sub_wire = @moon_warc.extract_subset(recs, flt, include_warcinfo=true)
  let sub_recs = match @moon_warc.parse_archive(sub_wire) {
    Ok(r) => r
    Err(_) => fail("parse subset failed")
  }
  assert_eq(sub_recs.length(), 2)
  assert_true(@moon_warc.validate_archive(sub_recs).is_valid())
}

///|
test "root facade export_cdx11 and export_jsonl reflect sample archive" {
  let raw = @moon_warc.sample_archive_bytes()
  let recs = match @moon_warc.parse_archive(raw) {
    Ok(r) => r
    Err(_) => fail("parse failed")
  }
  let cdx11 = @moon_warc.export_cdx11(recs, filename="sample-crawl-2026.warc")
  assert_true(cdx11.has_prefix(" CDX N b a m s k r M S V g\n"))
  let jsonl = @moon_warc.export_jsonl(recs)
  assert_true(jsonl.contains("\"warc_type\":\"response\""))
  assert_true(
    jsonl.contains(
      "\"text\":\"<!doctype html><html><body><h1>Hello WARC</h1></body></html>\\n\"",
    ),
  )
}

///|
test "root facade validate_archive flags dangling segment origin with warning and incomplete error" {
  let dangling_cont = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "continuation"),
      ("WARC-Record-ID", "<urn:uuid:dangling-cont-2>"),
      ("WARC-Date", "2026-11-25T12:00:00Z"),
      ("WARC-Segment-Origin-ID", "<urn:uuid:missing-origin>"),
      ("WARC-Segment-Number", "2"),
      ("Content-Length", "4"),
    ],
    b"part",
  )
  let rep = @moon_warc.validate_archive([dangling_cont])
  assert_false(rep.is_valid())
  assert_eq(rep.error_count, 1)
  assert_eq(rep.warning_count, 1)
  assert_eq(rep.diagnostics.length(), 2)
  assert_eq(rep.diagnostics[0].severity, @validate.Warning)
  assert_eq(rep.diagnostics[0].code, "UNRESOLVED_SEGMENT_ORIGIN_ID")
  assert_eq(rep.diagnostics[1].severity, @validate.Error)
  assert_eq(rep.diagnostics[1].code, "INCOMPLETE_SEGMENTED_RECORD")
}

///|
test "root facade new_reader streams sample archive incrementally" {
  let wire = @moon_warc.sample_archive_bytes()
  let reader = @moon_warc.new_reader()
  let streamed : Array[@codec.WarcRecord] = []
  let mut pos = 0
  while pos < wire.length() {
    let end = if pos + 43 > wire.length() { wire.length() } else { pos + 43 }
    reader.feed(wire[pos:end])
    while true {
      match reader.next_record() {
        Ok(Some(r)) => streamed.push(r)
        Ok(None) => break
        Err(_) => fail("root reader failed")
      }
    }
    pos = end
  }
  assert_eq(reader.finish(), Ok(()))
  let batch = match @moon_warc.parse_archive(wire) {
    Ok(v) => v
    Err(_) => fail("batch parse failed")
  }
  assert_eq(streamed, batch)
}

///|
test "root facade scan_archive and encode_archive_gz/parse_archive_gz round-trip with compressed CDXJ" {
  let wire = @moon_warc.sample_archive_bytes()
  let recs = match @moon_warc.parse_archive(wire) {
    Ok(v) => v
    Err(_) => fail("parse_archive failed")
  }
  let mut scanned_count = 0L
  assert_eq(
    @moon_warc.scan_archive(wire, fn(r) {
      ignore(r)
      scanned_count = scanned_count + 1L
    }),
    Ok(6L),
  )
  assert_eq(scanned_count, 6L)
  let gz = @moon_warc.encode_archive_gz(recs)
  let parsed_gz = match @moon_warc.parse_archive_gz(gz) {
    Ok(v) => v
    Err(_) => fail("parse_archive_gz failed")
  }
  assert_eq(parsed_gz.length(), 6)
  assert_true(@moon_warc.validate_archive(parsed_gz).is_valid())
  let gz_cdx = @moon_warc.build_cdxj_index(
    parsed_gz,
    filename="sample-crawl-2026.warc.gz",
  )
  assert_eq(gz_cdx.length(), 3)
  assert_eq(gz_cdx.get(0).map(e => e.offset), Some(parsed_gz[2].offset))
  assert_eq(gz_cdx.get(0).map(e => e.length), Some(parsed_gz[2].record_length))
}

///|
test "root facade new_gz_reader and scan_archive_gz stream multi-member .warc.gz across tiny chunks" {
  let wire = @moon_warc.sample_archive_bytes()
  let recs = @moon_warc.parse_archive(wire).unwrap()
  let gz = @moon_warc.encode_archive_gz(recs)
  let scanned : Array[@codec.WarcRecord] = []
  assert_eq(@moon_warc.scan_archive_gz(gz, fn(r) { scanned.push(r) }), Ok(6L))
  let batch = @moon_warc.parse_archive_gz(gz).unwrap()
  assert_eq(scanned, batch)

  for step in [1, 7, 17, 64] {
    let reader = @moon_warc.new_gz_reader()
    let streamed : Array[@codec.WarcRecord] = []
    let mut pos = 0
    while pos < gz.length() {
      let end = if pos + step > gz.length() { gz.length() } else { pos + step }
      reader.feed(gz[pos:end])
      while true {
        match reader.next_record() {
          Ok(Some(r)) => streamed.push(r)
          Ok(None) => break
          Err(_) => fail("WarcGzReader failed")
        }
      }
      pos = end
    }
    assert_eq(reader.finish(), Ok(()))
    assert_eq(reader.bytes_consumed(), gz.length().to_int64())
    assert_eq(streamed, batch)
  }
}

///|
test "root facade record_http_exchange and record_http_exchange_gz produce valid linked WARC captures" {
  let req_bytes = b"GET /article HTTP/1.1\r\nHost: news.example.org\r\n\r\n"
  let resp_bytes = b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nHello\r\n0\r\n\r\n"
  let meta_bytes = b"fetchTimeMs: 18\r\nhopsFromSeed: 1\r\n"
  let recs = @moon_warc.record_http_exchange(
    request_id="<urn:uuid:ex-req-1>",
    response_id="<urn:uuid:ex-resp-1>",
    metadata_id="<urn:uuid:ex-meta-1>",
    date="2026-11-27T12:00:00Z",
    target_uri="https://news.example.org/article",
    request_bytes=req_bytes,
    response_bytes=resp_bytes,
    metadata_bytes=meta_bytes,
  )
  assert_eq(recs.length(), 3)
  let gz = @moon_warc.record_http_exchange_gz(
    request_id="<urn:uuid:ex-req-1>",
    response_id="<urn:uuid:ex-resp-1>",
    metadata_id="<urn:uuid:ex-meta-1>",
    date="2026-11-27T12:00:00Z",
    target_uri="https://news.example.org/article",
    request_bytes=req_bytes,
    response_bytes=resp_bytes,
    metadata_bytes=meta_bytes,
  )
  let parsed = @moon_warc.parse_archive_gz(gz).unwrap()
  assert_eq(parsed.length(), 3)
  let rep = @moon_warc.validate_archive(parsed)
  assert_true(rep.is_valid())
  assert_eq(rep.error_count, 0)
  assert_eq(
    parsed[0].header.get("WARC-Concurrent-To"),
    Some("<urn:uuid:ex-resp-1>"),
  )
  assert_eq(
    parsed[1].header.get("WARC-Concurrent-To"),
    Some("<urn:uuid:ex-req-1>"),
  )
  assert_eq(
    parsed[2].header.get("WARC-Concurrent-To"),
    Some("<urn:uuid:ex-resp-1>"),
  )
  let single_gz = @moon_warc.encode_record_gz(recs[1])
  assert_eq(@moon_warc.parse_archive_gz(single_gz).unwrap().length(), 1)

  let wacz = @moon_warc.build_wacz_manifests(
    parsed,
    gz,
    warc_filename="exchange.warc.gz",
    title="Exchange WACZ",
    main_page_url="https://news.example.org/article",
    main_page_date="2026-11-27T12:00:00Z",
  )
  assert_true(wacz.datapackage_json.contains("\"wacz_version\":\"1.1.1\""))
  assert_true(wacz.datapackage_json.contains("\"archive/exchange.warc.gz\""))
  assert_true(wacz.datapackage_json.contains("\"indexes/index.cdxj\""))
  assert_true(
    wacz.datapackage_digest_json.contains("\"path\":\"datapackage.json\""),
  )
  assert_true(wacz.cdxj_text.contains("org,example,news)/article"))
}

///|
test "root facade enforces ReaderLimits, rejects corrupt/truncated .warc.gz, and supports non-default params" {
  let wire = @moon_warc.sample_archive_bytes()
  let tight : @codec.ReaderLimits = {
    max_header_bytes: 32,
    max_payload_bytes: 16,
  }
  assert_true(
    @moon_warc.parse_archive(wire, limits=tight) is Err(@codec.LimitExceeded(_)),
  )
  let recs = @moon_warc.parse_archive(wire).unwrap()
  let gz = @moon_warc.encode_archive_gz(recs, auto_digest=false, level=0)
  assert_true(
    @moon_warc.parse_archive_gz(gz, limits=tight)
    is Err(@codec.LimitExceeded(_)),
  )
  assert_true(
    @moon_warc.scan_archive_gz(gz, limits=tight, fn(_) { () })
    is Err(@codec.LimitExceeded(_)),
  )
  let bad_crc = gz[0:gz.length() - 8].to_owned() +
    Bytes::makei(1, _ => (gz[gz.length() - 8].to_int() ^ 0x01).to_byte()) +
    gz[gz.length() - 7:gz.length()].to_owned()
  assert_true(@moon_warc.parse_archive_gz(bad_crc) is Err(@codec.GzipError(_)))
  assert_true(
    @moon_warc.scan_archive_gz(gz[0:gz.length() - 3], fn(_) { () })
    is Err(@codec.GzipError(_)),
  )
  let r = @moon_warc.new_gz_reader()
  r.feed(gz[0:gz.length() - 2])
  while true {
    match r.next_record() {
      Ok(Some(_)) => ()
      Ok(None) => break
      Err(_) => fail("unexpected error before finish")
    }
  }
  assert_true(r.finish() is Err(@codec.GzipError(_)))
  let ex = @moon_warc.record_http_exchange(
    request_id="<urn:uuid:v10-req>",
    response_id="<urn:uuid:v10-resp>",
    date="2026-11-28T00:00:00Z",
    target_uri="https://example.org/v10",
    request_bytes=b"GET /v10 HTTP/1.0\r\n\r\n",
    response_bytes=b"HTTP/1.0 200 OK\r\n\r\nok",
    version=@header.Warc1_0,
  )
  assert_eq(ex.length(), 2)
  assert_eq(ex[0].header.version, @header.Warc1_0)
}

///|
test "root facade build_corpus, export_corpus_jsonl, and SimHash/MinHash dedup on sample_corpus_warc_bytes" {
  let raw = @moon_warc.sample_corpus_warc_bytes()
  let records = match @moon_warc.parse_archive(raw) {
    Ok(recs) => recs
    Err(_) => fail("parse_archive failed on sample_corpus_warc_bytes")
  }
  assert_eq(records.length(), 7)

  let result = @moon_warc.build_corpus(records)
  assert_eq(result.stats.total_records, 7)
  assert_eq(result.stats.kept_documents, 2)
  assert_eq(result.stats.dropped_exact_dup, 1)
  assert_eq(result.stats.dropped_near_dup, 1)
  assert_eq(result.stats.dropped_low_quality, 1)
  assert_eq(result.stats.dropped_http_status, 1)
  assert_eq(result.stats.dropped_non_html, 1)

  let pipe = @moon_warc.new_corpus_pipeline()
  for rec in records {
    ignore(pipe.feed_record(rec))
  }
  assert_eq(pipe.finish(), result)

  let jsonl = @moon_warc.export_corpus_jsonl(result)
  assert_true(jsonl.has_suffix("\n"))
  assert_true(jsonl.contains("\"language\":\"en\""))
  assert_true(jsonl.contains("\"language\":\"zh\""))
  assert_false(jsonl.contains("\\/"))
  let mut line_count = 0
  for lv in jsonl.split("\n") {
    let line = lv.to_owned()
    if !line.is_empty() {
      line_count = line_count + 1
    }
  }
  assert_eq(line_count, 2)

  let doc_en = result.documents[0]
  let doc_zh = result.documents[1]
  assert_eq(@moon_warc.detect_script_language(doc_en.text), "en")
  assert_eq(@moon_warc.detect_script_language(doc_zh.text), "zh")

  let fp_en = @moon_warc.simhash64(doc_en.text)
  let fp_zh = @moon_warc.simhash64(doc_zh.text)
  assert_eq(@moon_warc.simhash_hex(fp_en), doc_en.simhash)
  assert_eq(@moon_warc.hamming_distance64(fp_en, fp_en), 0)
  assert_true(@moon_warc.hamming_distance64(fp_en, fp_zh) > 3)

  let sig_en = @moon_warc.minhash_signature(doc_en.text)
  let sig_zh = @moon_warc.minhash_signature(doc_zh.text)
  assert_eq(@moon_warc.minhash_jaccard(sig_en, sig_en), 1.0)
  assert_true(@moon_warc.minhash_jaccard(sig_en, sig_zh) < 0.8)

  assert_eq(
    @moon_warc.decode_html_entities("WARC &amp; WACZ &mdash; &#x1F680;"),
    "WARC & WACZ \u{2014} \u{1F680}",
  )
  let html_snippet = b"<html><head><title>Root &amp; Facade</title></head><body><p>Clean text</p></body></html>"
  assert_eq(@moon_warc.extract_html_title(html_snippet), Some("Root & Facade"))
  assert_eq(@moon_warc.extract_html_text(html_snippet).text, "Clean text")
}

///|
test "root facade simulate_remote_wacz_replay verifies IndexReady, HTTP 200 HTML replay, and fetched_bytes" {
  let raw = @moon_warc.sample_archive_bytes()
  let recs = match @moon_warc.parse_archive(raw) {
    Ok(r) => r
    Err(_) => fail("parse_archive failed")
  }
  let gz_wire = @moon_warc.encode_archive_gz(recs)
  let gz_recs = match @moon_warc.parse_archive_gz(gz_wire) {
    Ok(r) => r
    Err(_) => fail("parse_archive_gz failed")
  }
  let pkg = match
    @moon_warc.package_wacz(
      gz_recs,
      gz_wire,
      warc_filename="sample-remote.warc.gz",
      title="Sample Remote WACZ",
      main_page_url="https://example.org/index.html",
      main_page_date="2026-11-25T12:00:01Z",
    ) {
    Ok(p) => p
    Err(_) => fail("package_wacz failed")
  }

  let session = match
    @moon_warc.new_remote_wacz_session(pkg.bytes.length().to_int64()) {
    Ok(s) => s
    Err(_) => fail("new_remote_wacz_session failed")
  }
  let mut reached_ready = false
  let mut steps = 0
  while steps < 8 {
    steps = steps + 1
    match session.next_step() {
      @pipeline.NeedRanges(reqs) =>
        for req in reqs {
          let start = req.range.start.to_int()
          let end_excl = (req.range.end_inclusive + 1L).to_int()
          match
            session.supply_range(
              req.tag,
              req.range.start,
              pkg.bytes[start:end_excl],
            ) {
            Ok(_) => ()
            Err(_) => fail("supply_range failed")
          }
        }
      @pipeline.IndexReady(idx) => {
        assert_eq(idx.wacz_version, "1.1.1")
        assert_eq(idx.title, Some("Sample Remote WACZ"))
        assert_eq(idx.cdxj_entries.length(), 3)
        assert_true(idx.stats.fetched_bytes > 0L)
        reached_ready = true
        break
      }
      @pipeline.Failed(_) => fail("remote WACZ session failed")
    }
  }
  assert_true(reached_ready)

  let (index, replay, req_log) = match
    @moon_warc.simulate_remote_wacz_replay(
      pkg.bytes,
      "https://example.org/index.html",
      "20261125120001",
    ) {
    Ok(res) => res
    Err(_) => fail("simulate_remote_wacz_replay failed")
  }
  assert_eq(index.wacz_version, "1.1.1")
  assert_eq(index.entry_count, 5)
  assert_eq(index.archive_paths, ["archive/sample-remote.warc.gz"])
  assert_eq(index.cdxj_entries.length(), 3)
  assert_eq(replay.http_status, Some(200))
  assert_eq(replay.mime, Some("text/html"))
  assert_true(replay.body_text.contains("<h1>Hello WARC</h1>"))
  assert_eq(replay.stats.total_archive_bytes, pkg.bytes.length().to_int64())
  assert_true(replay.stats.fetched_bytes > index.stats.fetched_bytes)
  assert_eq(replay.stats.request_count, req_log.length())
  assert_eq(replay.stats.round_trips, 3)
}

///|
test "root facade corpus helpers, LSH indices, and default_remote_session_limits" {
  let cfg = @moon_warc.default_corpus_config()
  assert_eq(cfg.min_chars, 80)
  assert_eq(cfg.dedup_mode, @corpus.Hybrid(3, 0.8))

  let shingles = @moon_warc.tokenize_shingles(
    "MoonBit WebAssembly WARC archive",
    shingle_size=3,
  )
  assert_eq(shingles.length(), 2)
  assert_eq(shingles[0], "moonbit webassembly warc")
  assert_eq(shingles[1], "webassembly warc archive")
  assert_eq(
    @moon_warc.hash64_fnv1a("moon-warc"),
    @moon_warc.hash64_fnv1a("moon-warc"),
  )
  assert_true(
    @moon_warc.hash64_fnv1a("moon-warc") != @moon_warc.hash64_fnv1a("moon-wacz"),
  )

  assert_eq(@moon_warc.simhash64_opt("!!! --- ???"), None)
  let text_a = "MoonBit compiles functional modules to WebAssembly native and JavaScript for archival pipelines"
  let text_b = "MoonBit compiles functional modules to WebAssembly native and JavaScript for archival pipelines"
  let fp_opt = @moon_warc.simhash64_opt(text_a)
  assert_true(fp_opt is Some(_))

  let sh_idx = @moon_warc.new_simhash_index(max_hamming=3)
  assert_eq(sh_idx.length(), 0)
  assert_eq(sh_idx.insert_opt(None), 0)
  assert_eq(sh_idx.find_near_duplicate_opt(None), None)
  assert_eq(sh_idx.insert_opt(fp_opt), 1)
  assert_eq(sh_idx.find_near_duplicate_opt(fp_opt), Some(1))
  assert_eq(sh_idx.length(), 2)

  let mh_idx = @moon_warc.new_minhash_lsh_index(
    threshold=0.8,
    num_perm=64,
    bands=0,
  )
  let sig_a = @moon_warc.minhash_signature(text_a)
  let sig_b = @moon_warc.minhash_signature(text_b)
  assert_eq(mh_idx.insert(sig_a), 0)
  assert_eq(mh_idx.find_near_duplicate(sig_b), Some(0))
  assert_eq(mh_idx.length(), 1)

  let limits = @moon_warc.default_remote_session_limits()
  assert_true(limits.max_cd_bytes > 0L)
  assert_true(limits.max_replay_compressed_bytes > 0L)
  assert_true(
    @moon_warc.new_remote_wacz_session(1024L, tail_bytes=512L, limits~) is Ok(_),
  )
}
