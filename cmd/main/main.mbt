///|
fn make_incompressible_asset(len : Int32) -> Bytes {
  let mut state = 0x12345678U
  Bytes::makei(len, _ => {
    state = state * 1664525U + 1013904223U
    ((state >> 24) & 0xffU).to_byte()
  })
}

///|
fn format_saved_pct(total : Int64, fetched : Int64) -> String {
  if total <= 0L || fetched >= total {
    return "0.0%"
  }
  let tenths = ((total - fetched) * 1000L + total / 2L) / total
  "\{(tenths / 10L).to_string()}.\{(tenths % 10L).to_string()}%"
}

///|
fn main {
  let mut out = "moon-warc v\{@warc.library_version()} — ISO 28500 WARC 1.0/1.1 Showcase"
  let raw = @warc.sample_archive_bytes()
  out += "\nSample archive size: \{raw.length().to_string()} bytes"
  let records = @warc.parse_archive(raw).unwrap()
  out += "\n\n=== Records (\{records.length().to_string()}) ==="
  for i in 0..<records.length() {
    let rec = records[i]
    let hdr = rec.header
    let ver = @header.WarcVersion::to_wire_string(hdr.version)
    let wt = hdr.warc_type().map(t => t.to_wire_string()).unwrap_or("unknown")
    let rid = hdr.record_id().unwrap_or("-")
    let uri = hdr.target_uri().unwrap_or("-")
    let bdig = hdr.block_digest().unwrap_or("-")
    let pdig = hdr.payload_digest().unwrap_or("-")
    out += "\n#\{i.to_string()} [\{ver}] type=\{wt} offset=\{rec.offset.to_string()} len=\{rec.record_length.to_string()} payload=\{rec.payload.length().to_string()} id=\{rid} uri=\{uri}\n   block-digest=\{bdig}\n   payload-digest=\{pdig}"
  }
  let report = @warc.validate_archive(records)
  out += "\n\n=== ISO 28500 Validation: valid=\{report.is_valid().to_string()} records=\{report.record_count.to_string()} errors=\{report.error_count.to_string()} warnings=\{report.warning_count.to_string()} ==="
  for d in report.diagnostics {
    out += "\n  [\{Debug::to_repr(d.severity).to_string()}] #\{d.record_index.to_string()} @\{d.offset.to_string()} \{d.code}: \{d.message}"
  }
  if !report.is_valid() {
    abort("Sample archive validation failed")
  }
  let index = @warc.build_cdxj_index(records, filename="sample-crawl-2026.warc")
  out += "\n\n=== Sorted CDXJ Index (\{index.length().to_string()} entries) ===\n" +
    index.format_all()
  let exact = index.lookup_exact("https://example.org:443/index.html#top")
  out += "\n\nlookup_exact('https://example.org:443/index.html#top') -> \{exact.length().to_string()} hit(s)"
  let hit = index
    .lookup_closest("https://example.org/index.html", "20261125121000")
    .unwrap()
  out += "\nlookup_closest('https://example.org/index.html', '20261125121000') -> ts=\{hit.timestamp} warc_type=\{hit.warc_type} offset=\{hit.offset.to_string()}"
  let revisits = @warc.resolve_revisits(records)
  out += "\n\n=== Revisit Resolution (\{revisits.length().to_string()}) ==="
  for rv in revisits {
    let target_str = rv.target_record_id.unwrap_or("<none>")
    out += "\n  revisit #\{rv.revisit_index.to_string()} (\{rv.revisit_id}) -> kind=\{Debug::to_repr(rv.match_kind).to_string()} target=\{target_str}"
  }
  let reencoded = @warc.encode_archive(records)
  let eq = reencoded == raw
  out += "\n\n=== Round-trip byte equality: \{eq.to_string()} (\{reencoded.length().to_string()} == \{raw.length().to_string()} bytes) ==="
  if !eq {
    abort("ERROR: round-trip mismatch")
  }
  out += "\n\n=== ISO 28500 §9 Segmentation & Reassembly ==="
  let orig_resp = records[2]
  let segs = @warc.segment_record(orig_resp, max_segment_bytes=64).unwrap()
  let seg_wire = @warc.encode_archive(segs)
  let seg_parsed = @warc.parse_archive(seg_wire).unwrap()
  let seg_rep = @warc.validate_archive(seg_parsed)
  out += "\nSegmented response (max=64B): segments=\{seg_parsed.length().to_string()} wire=\{seg_wire.length().to_string()}B valid=\{seg_rep.is_valid().to_string()} errors=\{seg_rep.error_count.to_string()} warnings=\{seg_rep.warning_count.to_string()}"
  let reassembled = @warc.reassemble_segments(seg_parsed).unwrap()
  let payload_eq = reassembled.length() == 1 &&
    reassembled[0].payload == orig_resp.payload
  out += "\nReassembled records=\{reassembled.length().to_string()} payload_exact=\{payload_eq.to_string()} bytes=\{orig_resp.payload.length().to_string()}"
  if !payload_eq {
    abort("Reassembled payload mismatch")
  }
  out += "\n\n=== Subset Filter & Export (CDX-11 / JSONL) ==="
  let sub_filter = @pipeline.ArchiveFilter::new(
    surt_prefix="org,example)",
    status_min=200,
    status_max=299,
  )
  let sub_wire = @warc.extract_subset(records, sub_filter)
  let sub_recs = @warc.parse_archive(sub_wire).unwrap()
  let sub_rep = @warc.validate_archive(sub_recs)
  let cdx11 = @warc.export_cdx11(records, filename="sample-crawl-2026.warc")
  let cdx11_lines = Array::from_iter(cdx11.split("\n"))
  let jsonl = @warc.export_jsonl(records)
  let jsonl_lines = Array::from_iter(jsonl.split("\n"))
  out += "\nSubset (surt='org,example)' status=200..299 +warcinfo): records=\{sub_recs.length().to_string()} wire=\{sub_wire.length().to_string()}B valid=\{sub_rep.is_valid().to_string()}\nCDX-11 lines=\{cdx11_lines.length().to_string()} (1 header + \{index.length().to_string()} rows) | JSONL lines=\{jsonl_lines.length().to_string()}\n\n=== Multi-Member .warc.gz & Compressed CDXJ ==="
  let gz_wire = @warc.encode_archive_gz(records)
  let gz_recs = @warc.parse_archive_gz(gz_wire).unwrap()
  let gz_rep = @warc.validate_archive(gz_recs)
  let gz_name = "sample-crawl-2026.warc.gz"
  let gz_idx = @warc.build_cdxj_index(gz_recs, filename=gz_name)
  out += "\nMulti-member .warc.gz: members=\{gz_recs.length().to_string()} compressed=\{gz_wire.length().to_string()}B raw=\{raw.length().to_string()}B valid=\{gz_rep.is_valid().to_string()} cdxj=\{gz_idx.length().to_string()}\n\n=== Streaming WarcGzReader & Crawler HTTP Exchange ==="
  let mut gz_scanned = 0L
  let cnt = @warc.scan_archive_gz(gz_wire, fn(_r) {
    gz_scanned = gz_scanned + 1L
  }).unwrap()
  out += "\nscan_archive_gz streamed=\{cnt.to_string()} records (\{gz_scanned.to_string()} emitted)"
  let gz_reader = @warc.new_gz_reader()
  let chunked_recs = []
  let mut gpos = 0
  while gpos < gz_wire.length() {
    let gend = (gpos + 17).min(gz_wire.length())
    gz_reader.feed(gz_wire[gpos:gend])
    while true {
      match gz_reader.next_record() {
        Ok(Some(r)) => chunked_recs.push(r)
        Ok(None) => break
        Err(e) => abort("WarcGzReader failed: \{Debug::to_repr(e).to_string()}")
      }
    }
    gpos = gend
  }
  ignore(gz_reader.finish().unwrap())
  out += "\nWarcGzReader (17B chunks): records=\{chunked_recs.length().to_string()} consumed=\{gz_reader.bytes_consumed().to_string()}B finish_ok=true"
  let ex_gz = @warc.record_http_exchange_gz(
    request_id="<urn:uuid:cli-ex-req>",
    response_id="<urn:uuid:cli-ex-resp>",
    metadata_id="<urn:uuid:cli-ex-meta>",
    date="2026-11-27T12:00:00Z",
    target_uri="https://crawl.example.org/item",
    request_bytes=b"GET /item HTTP/1.1\r\nHost: crawl.example.org\r\n\r\n",
    response_bytes=b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\n\r\nok",
    metadata_bytes=b"fetchTimeMs: 9\r\n",
  )
  let ex_recs = @warc.parse_archive_gz(ex_gz).unwrap()
  let ex_rep = @warc.validate_archive(ex_recs)
  out += "\nCrawler HTTP exchange .warc.gz: records=\{ex_recs.length().to_string()} compressed=\{ex_gz.length().to_string()}B valid=\{ex_rep.is_valid().to_string()}\n\n=== AI Corpus Cleaning & SimHash/MinHash Dedup ==="
  let corpus_raw = @warc.sample_corpus_warc_bytes()
  let corpus_recs = @warc.parse_archive(corpus_raw).unwrap()
  let corpus = @warc.build_corpus(corpus_recs)
  let st = corpus.stats
  out += "\nCorpus records=\{st.total_records.to_string()} kept=\{st.kept_documents.to_string()} exact_dup=\{st.dropped_exact_dup.to_string()} near_dup=\{st.dropped_near_dup.to_string()} low_quality=\{st.dropped_low_quality.to_string()} http_status=\{st.dropped_http_status.to_string()} non_html=\{st.dropped_non_html.to_string()}"
  for doc in corpus.documents {
    let title_str = doc.title.unwrap_or("-")
    out += "\n  doc lang=\{doc.language} chars=\{doc.char_count.to_string()} simhash=\{doc.simhash} title=\{title_str}"
  }
  out += "\n\n=== Remote HTTP 206 Range WACZ Time Machine ==="
  let asset_wire = b"WARC/1.1\r\nWARC-Type: resource\r\nWARC-Record-ID: <urn:uuid:00000000-0000-4000-8000-000000000099>\r\nWARC-Date: 2026-11-25T12:00:06Z\r\nWARC-Target-URI: https://cdn.example.org/assets/media-32k.bin\r\nContent-Type: application/octet-stream\r\nContent-Length: 32768\r\n\r\n" +
    make_incompressible_asset(32768) +
    b"\r\n\r\n"
  let asset_recs = @warc.parse_archive(asset_wire).unwrap()
  let remote_gz_wire = gz_wire + @warc.encode_archive_gz(asset_recs)
  let remote_gz_recs = @warc.parse_archive_gz(remote_gz_wire).unwrap()
  let wacz_pkg = @warc.package_wacz(
    remote_gz_recs,
    remote_gz_wire,
    warc_filename="sample-crawl-2026.warc.gz",
    title="moon-warc CLI Showcase",
    main_page_url="https://example.org/index.html",
    main_page_date="2026-11-25T12:00:01Z",
  ).unwrap()
  let (remote_idx, replay, req_log) = @warc.simulate_remote_wacz_replay(
    wacz_pkg.bytes,
    "https://example.org/index.html",
    "20261125120001",
    tail_bytes=2048L,
  ).unwrap()
  if replay.http_status != Some(200) ||
    replay.stats.round_trips != 3 ||
    replay.stats.bandwidth_saved_pct <= 65.0 {
    abort("Remote WACZ 206 replay invariants failed")
  }
  let status_str = replay.http_status.unwrap_or(200).to_string()
  let mime_str = replay.mime.unwrap_or("-")
  let st = replay.stats
  let saved_str = format_saved_pct(st.total_archive_bytes, st.fetched_bytes)
  out += "\nRemote WACZ 206 replay: wacz=\{wacz_pkg.bytes.length().to_string()}B rtts=\{replay.stats.round_trips.to_string()} requests=\{req_log.length().to_string()} fetched=\{replay.stats.fetched_bytes.to_string()}B saved=\{saved_str} index_entries=\{remote_idx.cdxj_entries.length().to_string()} status=\{status_str} mime=\{mime_str} body_bytes=\{replay.body_bytes.length().to_string()}B"
  println(out)
}
