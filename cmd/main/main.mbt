///|
fn main {
  println(
    "moon-warc v\{@warc.library_version()} — ISO 28500 WARC 1.0/1.1 Showcase",
  )
  let raw = @warc.sample_archive_bytes()
  println("Sample archive size: \{raw.length().to_string()} bytes")
  let records = match @warc.parse_archive(raw) {
    Ok(recs) => recs
    Err(e) => {
      println("Parse failed: \{Debug::to_repr(e).to_string()}")
      return
    }
  }
  println("")
  println("=== Records (\{records.length().to_string()}) ===")
  for i in 0..<records.length() {
    let rec = records[i]
    let hdr = rec.header
    let ver = @header.WarcVersion::to_wire_string(hdr.version)
    let wt = match @header.WarcHeader::warc_type(hdr) {
      Some(t) => t.to_wire_string()
      None => "unknown"
    }
    let rid = hdr.record_id().unwrap_or("-")
    let uri = hdr.target_uri().unwrap_or("-")
    let bdig = hdr.block_digest().unwrap_or("-")
    let pdig = hdr.payload_digest().unwrap_or("-")
    println(
      "#\{i.to_string()} [\{ver}] type=\{wt} offset=\{rec.offset.to_string()} len=\{rec.record_length.to_string()} payload=\{rec.payload.length().to_string()} id=\{rid} uri=\{uri}",
    )
    println("   block-digest=\{bdig}")
    println("   payload-digest=\{pdig}")
  }

  println("")
  let report = @warc.validate_archive(records)
  println(
    "=== ISO 28500 Validation: valid=\{report.is_valid().to_string()} records=\{report.record_count.to_string()} errors=\{report.error_count.to_string()} warnings=\{report.warning_count.to_string()} ===",
  )
  for d in report.diagnostics {
    println(
      "  [\{Debug::to_repr(d.severity).to_string()}] #\{d.record_index.to_string()} @\{d.offset.to_string()} \{d.code}: \{d.message}",
    )
  }

  println("")
  let index = @warc.build_cdxj_index(records, filename="sample-crawl-2026.warc")
  println("=== Sorted CDXJ Index (\{index.length().to_string()} entries) ===")
  println(index.format_all())

  let exact = index.lookup_exact("https://example.org:443/index.html#top")
  println("")
  println(
    "lookup_exact('https://example.org:443/index.html#top') -> \{exact.length().to_string()} hit(s)",
  )
  match
    index.lookup_closest("https://example.org/index.html", "20261125121000") {
    Some(hit) =>
      println(
        "lookup_closest('https://example.org/index.html', '20261125121000') -> ts=\{hit.timestamp} warc_type=\{hit.warc_type} offset=\{hit.offset.to_string()}",
      )
    None => println("lookup_closest -> none")
  }

  println("")
  let revisits = @warc.resolve_revisits(records)
  println("=== Revisit Resolution (\{revisits.length().to_string()}) ===")
  for rv in revisits {
    let target_str = match rv.target_record_id {
      Some(tid) => tid
      None => "<none>"
    }
    println(
      "  revisit #\{rv.revisit_index.to_string()} (\{rv.revisit_id}) -> kind=\{Debug::to_repr(rv.match_kind).to_string()} target=\{target_str}",
    )
  }

  let reencoded = @warc.encode_archive(records)
  let eq = reencoded == raw
  println("")
  println(
    "=== Round-trip byte equality: \{eq.to_string()} (\{reencoded.length().to_string()} == \{raw.length().to_string()} bytes) ===",
  )
  if !eq {
    println("ERROR: round-trip mismatch")
  }

  println("")
  println("=== ISO 28500 §9 Segmentation & Reassembly ===")
  let orig_resp = records[2]
  match @warc.segment_record(orig_resp, max_segment_bytes=64) {
    Err(e) => println("Segmentation failed: \{Debug::to_repr(e).to_string()}")
    Ok(segs) => {
      let seg_wire = @warc.encode_archive(segs)
      match @warc.parse_archive(seg_wire) {
        Err(e) =>
          println("Segmented parse failed: \{Debug::to_repr(e).to_string()}")
        Ok(seg_parsed) => {
          let seg_rep = @warc.validate_archive(seg_parsed)
          println(
            "Segmented response (max=64B): segments=\{seg_parsed.length().to_string()} wire=\{seg_wire.length().to_string()}B valid=\{seg_rep.is_valid().to_string()} errors=\{seg_rep.error_count.to_string()} warnings=\{seg_rep.warning_count.to_string()}",
          )
          match @warc.reassemble_segments(seg_parsed) {
            Err(e) =>
              println("Reassembly failed: \{Debug::to_repr(e).to_string()}")
            Ok(reassembled) => {
              let payload_eq = reassembled.length() == 1 &&
                reassembled[0].payload == orig_resp.payload
              println(
                "Reassembled records=\{reassembled.length().to_string()} payload_exact=\{payload_eq.to_string()} bytes=\{orig_resp.payload.length().to_string()}",
              )
            }
          }
        }
      }
    }
  }

  println("")
  println("=== Subset Filter & Export (CDX-11 / JSONL) ===")
  let sub_filter = @pipeline.ArchiveFilter::new(
    surt_prefix="org,example)",
    status_min=200,
    status_max=299,
  )
  let sub_wire = @warc.extract_subset(
    records,
    sub_filter,
    include_warcinfo=true,
  )
  match @warc.parse_archive(sub_wire) {
    Err(e) => println("Subset parse failed: \{Debug::to_repr(e).to_string()}")
    Ok(sub_recs) => {
      let sub_rep = @warc.validate_archive(sub_recs)
      let cdx11 = @warc.export_cdx11(records, filename="sample-crawl-2026.warc")
      let cdx11_lines : Array[String] = []
      for lv in cdx11.split("\n") {
        cdx11_lines.push(lv.to_owned())
      }
      let jsonl = @warc.export_jsonl(records)
      let jsonl_lines : Array[String] = []
      for lv in jsonl.split("\n") {
        jsonl_lines.push(lv.to_owned())
      }
      println(
        "Subset (surt='org,example)' status=200..299 +warcinfo): records=\{sub_recs.length().to_string()} wire=\{sub_wire.length().to_string()}B valid=\{sub_rep.is_valid().to_string()}",
      )
      println(
        "CDX-11 lines=\{cdx11_lines.length().to_string()} (1 header + \{index.length().to_string()} rows) | JSONL lines=\{jsonl_lines.length().to_string()}",
      )
    }
  }

  println("")
  println("=== Multi-Member .warc.gz & Compressed CDXJ ===")
  let gz_wire = @warc.encode_archive_gz(records)
  let gz_recs = match @warc.parse_archive_gz(gz_wire) {
    Err(e) => {
      println("Gzip parse failed: \{Debug::to_repr(e).to_string()}")
      return
    }
    Ok(v) => v
  }
  let gz_rep = @warc.validate_archive(gz_recs)
  let gz_idx = @warc.build_cdxj_index(
    gz_recs,
    filename="sample-crawl-2026.warc.gz",
  )
  println(
    "Multi-member .warc.gz: members=\{gz_recs.length().to_string()} compressed=\{gz_wire.length().to_string()}B raw=\{raw.length().to_string()}B valid=\{gz_rep.is_valid().to_string()} cdxj=\{gz_idx.length().to_string()}",
  )
  println("")
  println("=== Streaming WarcGzReader & Crawler HTTP Exchange ===")
  let mut gz_scanned = 0L
  match
    @warc.scan_archive_gz(gz_wire, fn(_r) { gz_scanned = gz_scanned + 1L }) {
    Ok(cnt) =>
      println(
        "scan_archive_gz streamed=\{cnt.to_string()} records (\{gz_scanned.to_string()} emitted)",
      )
    Err(e) =>
      println("scan_archive_gz failed: \{Debug::to_repr(e).to_string()}")
  }
  let gz_reader = @warc.new_gz_reader()
  let chunked_recs = []
  let mut gpos = 0
  while gpos < gz_wire.length() {
    let gend = if gpos + 17 > gz_wire.length() {
      gz_wire.length()
    } else {
      gpos + 17
    }
    gz_reader.feed(gz_wire[gpos:gend])
    while true {
      match gz_reader.next_record() {
        Ok(Some(r)) => chunked_recs.push(r)
        Ok(None) => break
        Err(e) => {
          println("WarcGzReader failed: \{Debug::to_repr(e).to_string()}")
          return
        }
      }
    }
    gpos = gend
  }
  let gz_finish_ok = gz_reader.finish() is Ok(_)
  println(
    "WarcGzReader (17B chunks): records=\{chunked_recs.length().to_string()} consumed=\{gz_reader.bytes_consumed().to_string()}B finish_ok=\{gz_finish_ok.to_string()}",
  )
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
  match @warc.parse_archive_gz(ex_gz) {
    Ok(ex_recs) => {
      let ex_rep = @warc.validate_archive(ex_recs)
      println(
        "Crawler HTTP exchange .warc.gz: records=\{ex_recs.length().to_string()} compressed=\{ex_gz.length().to_string()}B valid=\{ex_rep.is_valid().to_string()}",
      )
    }
    Err(e) =>
      println("Crawler HTTP exchange failed: \{Debug::to_repr(e).to_string()}")
  }

  println("")
  println("=== AI Corpus Cleaning & SimHash/MinHash Dedup ===")
  let corpus_raw = @warc.sample_corpus_warc_bytes()
  match @warc.parse_archive(corpus_raw) {
    Err(e) =>
      println("Corpus sample parse failed: \{Debug::to_repr(e).to_string()}")
    Ok(corpus_recs) => {
      let corpus = @warc.build_corpus(corpus_recs)
      let st = corpus.stats
      println(
        "Corpus records=\{st.total_records.to_string()} kept=\{st.kept_documents.to_string()} exact_dup=\{st.dropped_exact_dup.to_string()} near_dup=\{st.dropped_near_dup.to_string()} low_quality=\{st.dropped_low_quality.to_string()} http_status=\{st.dropped_http_status.to_string()} non_html=\{st.dropped_non_html.to_string()}",
      )
      for doc in corpus.documents {
        let title_str = doc.title.unwrap_or("-")
        println(
          "  doc lang=\{doc.language} chars=\{doc.char_count.to_string()} simhash=\{doc.simhash} title=\{title_str}",
        )
      }
    }
  }

  println("")
  println("=== Remote HTTP 206 Range WACZ Time Machine ===")
  match
    @warc.package_wacz(
      gz_recs,
      gz_wire,
      warc_filename="sample-crawl-2026.warc.gz",
      title="moon-warc CLI Showcase",
      main_page_url="https://example.org/index.html",
      main_page_date="2026-11-25T12:00:01Z",
    ) {
    Err(e) => println("WACZ package failed: \{Debug::to_repr(e).to_string()}")
    Ok(wacz_pkg) =>
      match
        @warc.simulate_remote_wacz_replay(
          wacz_pkg.bytes,
          "https://example.org/index.html",
          "20261125120001",
        ) {
        Err(e) =>
          println("Remote WACZ replay failed: \{Debug::to_repr(e).to_string()}")
        Ok((remote_idx, replay, req_log)) => {
          let status_str = match replay.http_status {
            Some(code) => code.to_string()
            None => "-"
          }
          let mime_str = replay.mime.unwrap_or("-")
          println(
            "Remote WACZ 206 replay: wacz=\{wacz_pkg.bytes.length().to_string()}B rtts=\{replay.stats.round_trips.to_string()} requests=\{req_log.length().to_string()} fetched=\{replay.stats.fetched_bytes.to_string()}B index_entries=\{remote_idx.cdxj_entries.length().to_string()} status=\{status_str} mime=\{mime_str} body_bytes=\{replay.body_bytes.length().to_string()}B",
          )
        }
      }
  }
}
