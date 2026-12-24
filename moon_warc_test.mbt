///|
fn res3(i : String, d : String, u : String) -> @codec.WarcRecord {
  @codec.build_resource(
    record_id=i,
    date=d,
    target_uri=u,
    content_type="text/plain",
    b"ok",
  )
}

///|
fn res_list(s : String) -> Array[@codec.WarcRecord] {
  let out = []
  for i, u in s.split(" ").to_array() {
    out.push(res3("<urn:uuid:\{i}>", "2026-11-25T10:00:0\{i}Z", u.to_owned()))
  }
  out
}

///|
fn idx_of(recs : Array[@codec.WarcRecord]) -> @cdxj.CdxjIndex {
  @moon_warc.build_cdxj_index(
    @moon_warc.parse_archive(@moon_warc.encode_archive(recs)).unwrap(),
  )
}

///|
fn surts(s : String) -> Array[String] {
  idx_of(res_list(s)).entries().map(e => e.surt)
}

///|
fn check_valid(recs : Array[@codec.WarcRecord]) -> Unit raise {
  let r = @moon_warc.validate_archive(recs)
  assert_true(r.is_valid() && r.error_count == 0 && r.warning_count == 0)
}

///|
test "root facade sample_archive_bytes parses, validates, indexes, resolves revisits, and round-trips" {
  let raw = @moon_warc.sample_archive_bytes()
  let records = @moon_warc.parse_archive(raw).unwrap()
  let wf = "sample-crawl-2026.warc"
  let index = @moon_warc.build_cdxj_index(records, filename=wf)
  let got = "\{@moon_warc.library_version()}|\{records.length()}|\{records.map(r => r.header.warc_type()).map(t => Debug::to_repr(t).to_string()).join(",")}|\{records[2].header.block_digest() is Some(_)}|\{records[2].header.payload_digest() is Some(_)}|\{records[4].header.block_digest() is Some(_)}|\{records[4].header.payload_digest() is Some(_)}|\{@moon_warc.validate_archive(records).is_valid()}|\{@moon_warc.validate_archive(records).record_count}|\{@moon_warc.validate_archive(records).error_count}|\{@moon_warc.validate_archive(records).warning_count}|\{index.entries().length()}|\{index.entries()[0].surt}|\{Debug::to_repr(index.entries()[0].status).to_string()}|\{Debug::to_repr(index.entries()[0].mime).to_string()}|\{index.entries()[1].surt}|\{index.entries()[1].warc_type}|\{index.entries()[2].surt}|\{index.entries()[2].warc_type}|\{index.lookup_exact("https://example.org:443/index.html#section").length()}|\{index.lookup_closest("https://example.org/index.html", "20261125121000").unwrap().warc_type}|\{@moon_warc.resolve_revisits(records).length()}|\{Debug::to_repr(@moon_warc.resolve_revisits(records)[0].match_kind).to_string()}|\{Debug::to_repr(@moon_warc.resolve_revisits(records)[0].target_index).to_string()}|\{Debug::to_repr(@moon_warc.resolve_revisits(records)[0].target_record_id).to_string()}|\{@moon_warc.encode_archive(records) == raw}"
  let exp = "0.8.8|6|Some(WarcInfo),Some(Request),Some(Response),Some(Metadata),Some(Resource),Some(Revisit)|true|true|true|true|true|6|0|0|3|org,example)/index.html|Some(200)|Some(\"text/html\")|org,example)/index.html|revisit|org,example,cdn)/app.json|resource|2|revisit|1|ByRecordId|Some(2)|Some(\"<urn:uuid:00000000-0000-4000-8000-000000000003>\")|true"
  assert_eq(got, exp)
}

///|
test "root facade parse_archive rejects malformed stream and encode_archive preserves custom records" {
  assert_true(@moon_warc.parse_archive(b"NOT_A_WARC\r\n\r\n") is Err(_))
  let got = "\{@moon_warc.parse_archive(@moon_warc.encode_archive([@moon_warc.parse_archive(b"WARC/1.1\r\nWARC-Type: resource\r\nWARC-Record-ID: <urn:uuid:facade-res-1>\r\nWARC-Date: 2026-11-25T13:00:00Z\r\nWARC-Target-URI: https://example.org/data.bin\r\nContent-Type: application/octet-stream\r\nContent-Length: 4\r\nWARC-Block-Digest: sha256:AVHN5QOQEEPWET7NBS6KTVHZIAFQ4SI4IN2CV4WFWCV6X4GJSDMA====\r\n\r\n\x00\x01\x02\x03\r\n\r\n").unwrap()[0]])).unwrap().length()}|\{@moon_warc.parse_archive(@moon_warc.encode_archive([@moon_warc.parse_archive(b"WARC/1.1\r\nWARC-Type: resource\r\nWARC-Record-ID: <urn:uuid:facade-res-1>\r\nWARC-Date: 2026-11-25T13:00:00Z\r\nWARC-Target-URI: https://example.org/data.bin\r\nContent-Type: application/octet-stream\r\nContent-Length: 4\r\nWARC-Block-Digest: sha256:AVHN5QOQEEPWET7NBS6KTVHZIAFQ4SI4IN2CV4WFWCV6X4GJSDMA====\r\n\r\n\x00\x01\x02\x03\r\n\r\n").unwrap()[0]])).unwrap()[0].payload == b"\x00\x01\x02\x03"}|\{@moon_warc.validate_archive(@moon_warc.parse_archive(@moon_warc.encode_archive([@moon_warc.parse_archive(b"WARC/1.1\r\nWARC-Type: resource\r\nWARC-Record-ID: <urn:uuid:facade-res-1>\r\nWARC-Date: 2026-11-25T13:00:00Z\r\nWARC-Target-URI: https://example.org/data.bin\r\nContent-Type: application/octet-stream\r\nContent-Length: 4\r\nWARC-Block-Digest: sha256:AVHN5QOQEEPWET7NBS6KTVHZIAFQ4SI4IN2CV4WFWCV6X4GJSDMA====\r\n\r\n\x00\x01\x02\x03\r\n\r\n").unwrap()[0]])).unwrap()).is_valid()}"
  assert_eq(got, "1|true|true")
}

///|
test "root facade segment_record and reassemble_segments round-trip with validation" {
  let recs = @moon_warc.parse_archive(@moon_warc.sample_archive_bytes()).unwrap()
  let segs = @moon_warc.segment_record(recs[2], max_segment_bytes=48).unwrap()
  let reparsed = @moon_warc.parse_archive(@moon_warc.encode_archive(segs)).unwrap()
  check_valid([recs[1], ..reparsed])
  let got = "\{segs.length() >= 3}|\{@moon_warc.reassemble_segments(reparsed).unwrap().length()}|\{@moon_warc.reassemble_segments(reparsed).unwrap()[0].payload == recs[2].payload}|\{@moon_warc.validate_archive(@moon_warc.reassemble_segments(reparsed).unwrap()).is_valid()}"
  assert_eq(got, "true|1|true|true")
}

///|
test "root facade filter_records and extract_subset produce self-consistent WARC" {
  let got = "\{@moon_warc.filter_records(@moon_warc.parse_archive(@moon_warc.sample_archive_bytes()).unwrap(), @pipeline.ArchiveFilter::new(surt_prefix="org,example,cdn)", mime_prefix="application/json")).length()}|\{@moon_warc.parse_archive(@moon_warc.extract_subset(@moon_warc.parse_archive(@moon_warc.sample_archive_bytes()).unwrap(), @pipeline.ArchiveFilter::new(surt_prefix="org,example,cdn)", mime_prefix="application/json"), include_warcinfo=true)).unwrap().length()}|\{@moon_warc.validate_archive(@moon_warc.parse_archive(@moon_warc.extract_subset(@moon_warc.parse_archive(@moon_warc.sample_archive_bytes()).unwrap(), @pipeline.ArchiveFilter::new(surt_prefix="org,example,cdn)", mime_prefix="application/json"), include_warcinfo=true)).unwrap()).is_valid()}"
  assert_eq(got, "1|2|true")
}

///|
test "root facade export_cdx11 and export_jsonl reflect sample archive" {
  let got = "\{@moon_warc.export_cdx11(@moon_warc.parse_archive(@moon_warc.sample_archive_bytes()).unwrap(), filename="sample-crawl-2026.warc").has_prefix(" CDX N b a m s k r M S V g\n")}|\{@moon_warc.export_jsonl(@moon_warc.parse_archive(@moon_warc.sample_archive_bytes()).unwrap()).contains("\"warc_type\":\"response\"")}|\{@moon_warc.export_jsonl(@moon_warc.parse_archive(@moon_warc.sample_archive_bytes()).unwrap()).contains("\"text\":\"<!doctype html><html><body><h1>Hello WARC</h1></body></html>\\n\"")}"
  assert_eq(got, "true|true|true")
}

///|
test "root facade validate_archive flags dangling segment origin with warning and incomplete error" {
  let got = "\{@moon_warc.validate_archive([@moon_warc.parse_archive(b"WARC/1.1\r\nWARC-Type: continuation\r\nWARC-Record-ID: <urn:uuid:dangling-cont-2>\r\nWARC-Date: 2026-11-25T12:00:00Z\r\nWARC-Segment-Origin-ID: <urn:uuid:missing-origin>\r\nWARC-Segment-Number: 2\r\nContent-Length: 4\r\n\r\npart\r\n\r\n").unwrap()[0]]).is_valid()}|\{@moon_warc.validate_archive([@moon_warc.parse_archive(b"WARC/1.1\r\nWARC-Type: continuation\r\nWARC-Record-ID: <urn:uuid:dangling-cont-2>\r\nWARC-Date: 2026-11-25T12:00:00Z\r\nWARC-Segment-Origin-ID: <urn:uuid:missing-origin>\r\nWARC-Segment-Number: 2\r\nContent-Length: 4\r\n\r\npart\r\n\r\n").unwrap()[0]]).error_count}|\{@moon_warc.validate_archive([@moon_warc.parse_archive(b"WARC/1.1\r\nWARC-Type: continuation\r\nWARC-Record-ID: <urn:uuid:dangling-cont-2>\r\nWARC-Date: 2026-11-25T12:00:00Z\r\nWARC-Segment-Origin-ID: <urn:uuid:missing-origin>\r\nWARC-Segment-Number: 2\r\nContent-Length: 4\r\n\r\npart\r\n\r\n").unwrap()[0]]).warning_count}|\{@moon_warc.validate_archive([@moon_warc.parse_archive(b"WARC/1.1\r\nWARC-Type: continuation\r\nWARC-Record-ID: <urn:uuid:dangling-cont-2>\r\nWARC-Date: 2026-11-25T12:00:00Z\r\nWARC-Segment-Origin-ID: <urn:uuid:missing-origin>\r\nWARC-Segment-Number: 2\r\nContent-Length: 4\r\n\r\npart\r\n\r\n").unwrap()[0]]).diagnostics.length()}|\{Debug::to_repr(@moon_warc.validate_archive([@moon_warc.parse_archive(b"WARC/1.1\r\nWARC-Type: continuation\r\nWARC-Record-ID: <urn:uuid:dangling-cont-2>\r\nWARC-Date: 2026-11-25T12:00:00Z\r\nWARC-Segment-Origin-ID: <urn:uuid:missing-origin>\r\nWARC-Segment-Number: 2\r\nContent-Length: 4\r\n\r\npart\r\n\r\n").unwrap()[0]]).diagnostics[0].severity).to_string()}|\{@moon_warc.validate_archive([@moon_warc.parse_archive(b"WARC/1.1\r\nWARC-Type: continuation\r\nWARC-Record-ID: <urn:uuid:dangling-cont-2>\r\nWARC-Date: 2026-11-25T12:00:00Z\r\nWARC-Segment-Origin-ID: <urn:uuid:missing-origin>\r\nWARC-Segment-Number: 2\r\nContent-Length: 4\r\n\r\npart\r\n\r\n").unwrap()[0]]).diagnostics[0].code}|\{Debug::to_repr(@moon_warc.validate_archive([@moon_warc.parse_archive(b"WARC/1.1\r\nWARC-Type: continuation\r\nWARC-Record-ID: <urn:uuid:dangling-cont-2>\r\nWARC-Date: 2026-11-25T12:00:00Z\r\nWARC-Segment-Origin-ID: <urn:uuid:missing-origin>\r\nWARC-Segment-Number: 2\r\nContent-Length: 4\r\n\r\npart\r\n\r\n").unwrap()[0]]).diagnostics[1].severity).to_string()}|\{@moon_warc.validate_archive([@moon_warc.parse_archive(b"WARC/1.1\r\nWARC-Type: continuation\r\nWARC-Record-ID: <urn:uuid:dangling-cont-2>\r\nWARC-Date: 2026-11-25T12:00:00Z\r\nWARC-Segment-Origin-ID: <urn:uuid:missing-origin>\r\nWARC-Segment-Number: 2\r\nContent-Length: 4\r\n\r\npart\r\n\r\n").unwrap()[0]]).diagnostics[1].code}"
  let exp = "false|1|1|2|Warning|UNRESOLVED_SEGMENT_ORIGIN_ID|Error|INCOMPLETE_SEGMENTED_RECORD"
  assert_eq(got, exp)
}

///|
test "root facade new_reader streams sample archive incrementally" {
  let wire = @moon_warc.sample_archive_bytes()
  let n = wire.length()
  let reader = @moon_warc.new_reader()
  let streamed : Array[@codec.WarcRecord] = []
  let mut pos = 0
  while pos < n {
    let end = if pos + 43 > n { n } else { pos + 43 }
    reader.feed(wire[pos:end])
    while reader.next_record() is Ok(Some(r)) {
      streamed.push(r)
    }
    pos = end
  }
  let got = "\{Debug::to_repr(reader.finish()).to_string()}|\{streamed == @moon_warc.parse_archive(wire).unwrap()}"
  assert_eq(got, "Ok(())|true")
}

///|
test "root facade scan_archive and encode_archive_gz/parse_archive_gz round-trip with compressed CDXJ" {
  let wire = @moon_warc.sample_archive_bytes()
  let seen : Array[@codec.WarcRecord] = []
  let got = "\{Debug::to_repr(@moon_warc.scan_archive(wire, fn(r) { seen.push(r) })).to_string()}|\{seen.length()}|\{@moon_warc.parse_archive_gz(@moon_warc.encode_archive_gz(@moon_warc.parse_archive(wire).unwrap())).unwrap().length()}|\{@moon_warc.validate_archive(@moon_warc.parse_archive_gz(@moon_warc.encode_archive_gz(@moon_warc.parse_archive(wire).unwrap())).unwrap()).is_valid()}|\{@moon_warc.build_cdxj_index(@moon_warc.parse_archive_gz(@moon_warc.encode_archive_gz(@moon_warc.parse_archive(wire).unwrap())).unwrap(), filename="sample-crawl-2026.warc.@moon_warc.encode_archive_gz(@moon_warc.parse_archive(wire).unwrap())").length()}|\{Debug::to_repr(@moon_warc.build_cdxj_index(@moon_warc.parse_archive_gz(@moon_warc.encode_archive_gz(@moon_warc.parse_archive(wire).unwrap())).unwrap(), filename="sample-crawl-2026.warc.@moon_warc.encode_archive_gz(@moon_warc.parse_archive(wire).unwrap())").get(0).map(e => e.offset)).to_string()}|\{Debug::to_repr(@moon_warc.build_cdxj_index(@moon_warc.parse_archive_gz(@moon_warc.encode_archive_gz(@moon_warc.parse_archive(wire).unwrap())).unwrap(), filename="sample-crawl-2026.warc.@moon_warc.encode_archive_gz(@moon_warc.parse_archive(wire).unwrap())").get(0).map(e => e.length)).to_string()}|\{@moon_warc.parse_archive_gz(@moon_warc.encode_archive_gz(@moon_warc.parse_archive(wire).unwrap())).unwrap()[2].offset}|\{@moon_warc.parse_archive_gz(@moon_warc.encode_archive_gz(@moon_warc.parse_archive(wire).unwrap())).unwrap()[2].record_length}"
  assert_eq(got, "Ok(6)|6|6|true|3|Some(666)|Some(435)|666|435")
}

///|
test "root facade new_gz_reader and scan_archive_gz stream multi-member .warc.gz across tiny chunks" {
  let recs = @moon_warc.parse_archive(@moon_warc.sample_archive_bytes()).unwrap()
  let gz = @moon_warc.encode_archive_gz(recs)
  let scanned : Array[@codec.WarcRecord] = []
  let batch = @moon_warc.parse_archive_gz(gz).unwrap()
  assert_eq(@moon_warc.scan_archive_gz(gz, fn(r) { scanned.push(r) }), Ok(6L))
  assert_eq(scanned, batch)
  for step in [1, 7, 17, 64] {
    let reader = @moon_warc.new_gz_reader()
    let streamed : Array[@codec.WarcRecord] = []
    let mut pos = 0
    while pos < gz.length() {
      let end = if pos + step > gz.length() { gz.length() } else { pos + step }
      reader.feed(gz[pos:end])
      while reader.next_record() is Ok(Some(r)) {
        streamed.push(r)
      }
      pos = end
    }
    let g = "\{Debug::to_repr(reader.finish()).to_string()}|\{reader.bytes_consumed()}|\{streamed == batch}"
    assert_eq(g, "Ok(())|2090|true")
  }
}

///|
test "root facade record_http_exchange and record_http_exchange_gz produce valid linked WARC captures" {
  let got = "\{@moon_warc.record_http_exchange(request_id="<urn:uuid:ex-req-1>", response_id="<urn:uuid:ex-resp-1>", metadata_id="<urn:uuid:ex-meta-1>", date="2026-11-27T12:00:00Z", target_uri="https://news.example.org/article", request_bytes=b"GET /article HTTP/1.1\r\nHost: news.example.org\r\n\r\n", response_bytes=b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nHello\r\n0\r\n\r\n", metadata_bytes=b"fetchTimeMs: 18\r\nhopsFromSeed: 1\r\n").length()}|\{@moon_warc.parse_archive_gz(@moon_warc.record_http_exchange_gz(request_id="<urn:uuid:ex-req-1>", response_id="<urn:uuid:ex-resp-1>", metadata_id="<urn:uuid:ex-meta-1>", date="2026-11-27T12:00:00Z", target_uri="https://news.example.org/article", request_bytes=b"GET /article HTTP/1.1\r\nHost: news.example.org\r\n\r\n", response_bytes=b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nHello\r\n0\r\n\r\n", metadata_bytes=b"fetchTimeMs: 18\r\nhopsFromSeed: 1\r\n")).unwrap().length()}|\{@moon_warc.validate_archive(@moon_warc.parse_archive_gz(@moon_warc.record_http_exchange_gz(request_id="<urn:uuid:ex-req-1>", response_id="<urn:uuid:ex-resp-1>", metadata_id="<urn:uuid:ex-meta-1>", date="2026-11-27T12:00:00Z", target_uri="https://news.example.org/article", request_bytes=b"GET /article HTTP/1.1\r\nHost: news.example.org\r\n\r\n", response_bytes=b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nHello\r\n0\r\n\r\n", metadata_bytes=b"fetchTimeMs: 18\r\nhopsFromSeed: 1\r\n")).unwrap()).is_valid()}|\{@moon_warc.validate_archive(@moon_warc.parse_archive_gz(@moon_warc.record_http_exchange_gz(request_id="<urn:uuid:ex-req-1>", response_id="<urn:uuid:ex-resp-1>", metadata_id="<urn:uuid:ex-meta-1>", date="2026-11-27T12:00:00Z", target_uri="https://news.example.org/article", request_bytes=b"GET /article HTTP/1.1\r\nHost: news.example.org\r\n\r\n", response_bytes=b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nHello\r\n0\r\n\r\n", metadata_bytes=b"fetchTimeMs: 18\r\nhopsFromSeed: 1\r\n")).unwrap()).error_count}|\{@moon_warc.parse_archive_gz(@moon_warc.record_http_exchange_gz(request_id="<urn:uuid:ex-req-1>", response_id="<urn:uuid:ex-resp-1>", metadata_id="<urn:uuid:ex-meta-1>", date="2026-11-27T12:00:00Z", target_uri="https://news.example.org/article", request_bytes=b"GET /article HTTP/1.1\r\nHost: news.example.org\r\n\r\n", response_bytes=b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nHello\r\n0\r\n\r\n", metadata_bytes=b"fetchTimeMs: 18\r\nhopsFromSeed: 1\r\n")).unwrap().map(r => r.header.get("WARC-Concurrent-To")).map(x => Debug::to_repr(x).to_string()).join(",")}|\{@moon_warc.parse_archive_gz(@moon_warc.encode_record_gz(@moon_warc.record_http_exchange(request_id="<urn:uuid:ex-req-1>", response_id="<urn:uuid:ex-resp-1>", metadata_id="<urn:uuid:ex-meta-1>", date="2026-11-27T12:00:00Z", target_uri="https://news.example.org/article", request_bytes=b"GET /article HTTP/1.1\r\nHost: news.example.org\r\n\r\n", response_bytes=b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nHello\r\n0\r\n\r\n", metadata_bytes=b"fetchTimeMs: 18\r\nhopsFromSeed: 1\r\n")[1])).unwrap().length()}|\{@moon_warc.build_wacz_manifests(@moon_warc.parse_archive_gz(@moon_warc.record_http_exchange_gz(request_id="<urn:uuid:ex-req-1>", response_id="<urn:uuid:ex-resp-1>", metadata_id="<urn:uuid:ex-meta-1>", date="2026-11-27T12:00:00Z", target_uri="https://news.example.org/article", request_bytes=b"GET /article HTTP/1.1\r\nHost: news.example.org\r\n\r\n", response_bytes=b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nHello\r\n0\r\n\r\n", metadata_bytes=b"fetchTimeMs: 18\r\nhopsFromSeed: 1\r\n")).unwrap(), @moon_warc.record_http_exchange_gz(request_id="<urn:uuid:ex-req-1>", response_id="<urn:uuid:ex-resp-1>", metadata_id="<urn:uuid:ex-meta-1>", date="2026-11-27T12:00:00Z", target_uri="https://news.example.org/article", request_bytes=b"GET /article HTTP/1.1\r\nHost: news.example.org\r\n\r\n", response_bytes=b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nHello\r\n0\r\n\r\n", metadata_bytes=b"fetchTimeMs: 18\r\nhopsFromSeed: 1\r\n"), warc_filename="exchange.warc.gz", title="Exchange WACZ", main_page_url="https://news.example.org/article", main_page_date="2026-11-27T12:00:00Z").datapackage_json.contains("\"wacz_version\":\"1.1.1\"")}|\{@moon_warc.build_wacz_manifests(@moon_warc.parse_archive_gz(@moon_warc.record_http_exchange_gz(request_id="<urn:uuid:ex-req-1>", response_id="<urn:uuid:ex-resp-1>", metadata_id="<urn:uuid:ex-meta-1>", date="2026-11-27T12:00:00Z", target_uri="https://news.example.org/article", request_bytes=b"GET /article HTTP/1.1\r\nHost: news.example.org\r\n\r\n", response_bytes=b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nHello\r\n0\r\n\r\n", metadata_bytes=b"fetchTimeMs: 18\r\nhopsFromSeed: 1\r\n")).unwrap(), @moon_warc.record_http_exchange_gz(request_id="<urn:uuid:ex-req-1>", response_id="<urn:uuid:ex-resp-1>", metadata_id="<urn:uuid:ex-meta-1>", date="2026-11-27T12:00:00Z", target_uri="https://news.example.org/article", request_bytes=b"GET /article HTTP/1.1\r\nHost: news.example.org\r\n\r\n", response_bytes=b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nHello\r\n0\r\n\r\n", metadata_bytes=b"fetchTimeMs: 18\r\nhopsFromSeed: 1\r\n"), warc_filename="exchange.warc.gz", title="Exchange WACZ", main_page_url="https://news.example.org/article", main_page_date="2026-11-27T12:00:00Z").datapackage_json.contains("\"archive/exchange.warc.gz\"")}|\{@moon_warc.build_wacz_manifests(@moon_warc.parse_archive_gz(@moon_warc.record_http_exchange_gz(request_id="<urn:uuid:ex-req-1>", response_id="<urn:uuid:ex-resp-1>", metadata_id="<urn:uuid:ex-meta-1>", date="2026-11-27T12:00:00Z", target_uri="https://news.example.org/article", request_bytes=b"GET /article HTTP/1.1\r\nHost: news.example.org\r\n\r\n", response_bytes=b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nHello\r\n0\r\n\r\n", metadata_bytes=b"fetchTimeMs: 18\r\nhopsFromSeed: 1\r\n")).unwrap(), @moon_warc.record_http_exchange_gz(request_id="<urn:uuid:ex-req-1>", response_id="<urn:uuid:ex-resp-1>", metadata_id="<urn:uuid:ex-meta-1>", date="2026-11-27T12:00:00Z", target_uri="https://news.example.org/article", request_bytes=b"GET /article HTTP/1.1\r\nHost: news.example.org\r\n\r\n", response_bytes=b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nHello\r\n0\r\n\r\n", metadata_bytes=b"fetchTimeMs: 18\r\nhopsFromSeed: 1\r\n"), warc_filename="exchange.warc.gz", title="Exchange WACZ", main_page_url="https://news.example.org/article", main_page_date="2026-11-27T12:00:00Z").datapackage_json.contains("\"indexes/index.cdxj\"")}|\{@moon_warc.build_wacz_manifests(@moon_warc.parse_archive_gz(@moon_warc.record_http_exchange_gz(request_id="<urn:uuid:ex-req-1>", response_id="<urn:uuid:ex-resp-1>", metadata_id="<urn:uuid:ex-meta-1>", date="2026-11-27T12:00:00Z", target_uri="https://news.example.org/article", request_bytes=b"GET /article HTTP/1.1\r\nHost: news.example.org\r\n\r\n", response_bytes=b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nHello\r\n0\r\n\r\n", metadata_bytes=b"fetchTimeMs: 18\r\nhopsFromSeed: 1\r\n")).unwrap(), @moon_warc.record_http_exchange_gz(request_id="<urn:uuid:ex-req-1>", response_id="<urn:uuid:ex-resp-1>", metadata_id="<urn:uuid:ex-meta-1>", date="2026-11-27T12:00:00Z", target_uri="https://news.example.org/article", request_bytes=b"GET /article HTTP/1.1\r\nHost: news.example.org\r\n\r\n", response_bytes=b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nHello\r\n0\r\n\r\n", metadata_bytes=b"fetchTimeMs: 18\r\nhopsFromSeed: 1\r\n"), warc_filename="exchange.warc.gz", title="Exchange WACZ", main_page_url="https://news.example.org/article", main_page_date="2026-11-27T12:00:00Z").datapackage_digest_json.contains("\"path\":\"datapackage.json\"")}|\{@moon_warc.build_wacz_manifests(@moon_warc.parse_archive_gz(@moon_warc.record_http_exchange_gz(request_id="<urn:uuid:ex-req-1>", response_id="<urn:uuid:ex-resp-1>", metadata_id="<urn:uuid:ex-meta-1>", date="2026-11-27T12:00:00Z", target_uri="https://news.example.org/article", request_bytes=b"GET /article HTTP/1.1\r\nHost: news.example.org\r\n\r\n", response_bytes=b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nHello\r\n0\r\n\r\n", metadata_bytes=b"fetchTimeMs: 18\r\nhopsFromSeed: 1\r\n")).unwrap(), @moon_warc.record_http_exchange_gz(request_id="<urn:uuid:ex-req-1>", response_id="<urn:uuid:ex-resp-1>", metadata_id="<urn:uuid:ex-meta-1>", date="2026-11-27T12:00:00Z", target_uri="https://news.example.org/article", request_bytes=b"GET /article HTTP/1.1\r\nHost: news.example.org\r\n\r\n", response_bytes=b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nHello\r\n0\r\n\r\n", metadata_bytes=b"fetchTimeMs: 18\r\nhopsFromSeed: 1\r\n"), warc_filename="exchange.warc.gz", title="Exchange WACZ", main_page_url="https://news.example.org/article", main_page_date="2026-11-27T12:00:00Z").cdxj_text.contains("org,example,news)/article")}"
  let exp = "3|3|true|0|Some(\"<urn:uuid:ex-resp-1>\"),Some(\"<urn:uuid:ex-req-1>\"),Some(\"<urn:uuid:ex-resp-1>\")|1|true|true|true|true|true"
  assert_eq(got, exp)
}

///|
test "root facade enforces ReaderLimits, rejects corrupt/truncated .warc.gz, and supports non-default params" {
  let wire = @moon_warc.sample_archive_bytes()
  let recs = @moon_warc.parse_archive(wire).unwrap()
  let gz = @moon_warc.encode_archive_gz(recs, auto_digest=false, level=0)
  let n = gz.length()
  let r = @moon_warc.new_gz_reader()
  r.feed(gz[0:n - 2])
  while r.next_record() is Ok(Some(_)) {
    ()
  }
  let got = "\{@moon_warc.parse_archive(wire, limits={ max_header_bytes: 32, max_payload_bytes: 16 }) is Err(@codec.LimitExceeded(_))}|\{@moon_warc.parse_archive_gz(gz, limits={ max_header_bytes: 32, max_payload_bytes: 16 }) is Err(@codec.LimitExceeded(_))}|\{@moon_warc.scan_archive_gz(gz, limits={ max_header_bytes: 32, max_payload_bytes: 16 }, fn(_) { () }) is Err(@codec.LimitExceeded(_))}|\{@moon_warc.parse_archive_gz(gz[0:n - 8].to_owned() + Bytes::makei(1, _ => (gz[n - 8].to_int() ^ 0x01).to_byte()) + gz[n - 7:n].to_owned()) is Err(@codec.GzipError(_))}|\{@moon_warc.scan_archive_gz(gz[0:n - 3], fn(_) { () }) is Err(@codec.GzipError(_))}|\{r.finish() is Err(@codec.GzipError(_))}|\{@moon_warc.record_http_exchange(request_id="<urn:uuid:v10-req>", response_id="<urn:uuid:v10-resp>", date="2026-11-28T00:00:00Z", target_uri="https://example.org/v10", request_bytes=b"GET /v10 HTTP/1.0\r\n\r\n", response_bytes=b"HTTP/1.0 200 OK\r\n\r\nok", version=@header.Warc1_0).length()}|\{Debug::to_repr(@moon_warc.record_http_exchange(request_id="<urn:uuid:v10-req>", response_id="<urn:uuid:v10-resp>", date="2026-11-28T00:00:00Z", target_uri="https://example.org/v10", request_bytes=b"GET /v10 HTTP/1.0\r\n\r\n", response_bytes=b"HTTP/1.0 200 OK\r\n\r\nok", version=@header.Warc1_0)[0].header.version).to_string()}"
  assert_eq(got, "true|true|true|true|true|true|2|Warc1_0")
}

///|
test "root facade build_corpus, export_corpus_jsonl, and SimHash/MinHash dedup on sample_corpus_warc_bytes" {
  let records = @moon_warc.parse_archive(@moon_warc.sample_corpus_warc_bytes()).unwrap()
  let pipe = @moon_warc.new_corpus_pipeline()
  records.each(fn(rec) { ignore(pipe.feed_record(rec)) })
  let got = "\{records.length()}|\{@moon_warc.build_corpus(records).stats.total_records}|\{@moon_warc.build_corpus(records).stats.kept_documents}|\{@moon_warc.build_corpus(records).stats.dropped_exact_dup}|\{@moon_warc.build_corpus(records).stats.dropped_near_dup}|\{@moon_warc.build_corpus(records).stats.dropped_low_quality}|\{@moon_warc.build_corpus(records).stats.dropped_http_status}|\{@moon_warc.build_corpus(records).stats.dropped_non_html}|\{pipe.finish() == @moon_warc.build_corpus(records)}|\{@moon_warc.export_corpus_jsonl(@moon_warc.build_corpus(records)).has_suffix("\n")}|\{@moon_warc.export_corpus_jsonl(@moon_warc.build_corpus(records)).contains("\"language\":\"en\"")}|\{@moon_warc.export_corpus_jsonl(@moon_warc.build_corpus(records)).contains("\"language\":\"zh\"")}|\{@moon_warc.export_corpus_jsonl(@moon_warc.build_corpus(records)).contains("\\/")}|\{@moon_warc.export_corpus_jsonl(@moon_warc.build_corpus(records)).split("\n").filter(fn(l) { l.length() > 0 }).count()}|\{@moon_warc.detect_script_language(@moon_warc.build_corpus(records).documents[0].text)}|\{@moon_warc.detect_script_language(@moon_warc.build_corpus(records).documents[1].text)}|\{@moon_warc.simhash_hex(@moon_warc.simhash64(@moon_warc.build_corpus(records).documents[0].text)) == @moon_warc.build_corpus(records).documents[0].simhash}|\{@moon_warc.hamming_distance64(@moon_warc.simhash64(@moon_warc.build_corpus(records).documents[0].text), @moon_warc.simhash64(@moon_warc.build_corpus(records).documents[0].text))}|\{@moon_warc.hamming_distance64(@moon_warc.simhash64(@moon_warc.build_corpus(records).documents[0].text), @moon_warc.simhash64(@moon_warc.build_corpus(records).documents[1].text)) > 3}|\{@moon_warc.minhash_jaccard(@moon_warc.minhash_signature(@moon_warc.build_corpus(records).documents[0].text), @moon_warc.minhash_signature(@moon_warc.build_corpus(records).documents[0].text))}|\{@moon_warc.minhash_jaccard(@moon_warc.minhash_signature(@moon_warc.build_corpus(records).documents[0].text), @moon_warc.minhash_signature(@moon_warc.build_corpus(records).documents[1].text)) < 0.8}|\{@moon_warc.decode_html_entities("WARC &amp; WACZ &mdash; &#x1F680;")}|\{Debug::to_repr(@moon_warc.extract_html_title(b"<html><head><title>Root &amp; Facade</title></head><body><p>Clean text</p></body></html>")).to_string()}|\{@moon_warc.extract_html_text(b"<html><head><title>Root &amp; Facade</title></head><body><p>Clean text</p></body></html>").text}"
  let exp = "7|7|2|1|1|1|1|1|true|true|true|true|false|2|en|zh|true|0|true|1|true|WARC & WACZ \u{2014} \u{1F680}|Some(\"Root & Facade\")|Clean text"
  assert_eq(got, exp)
}

///|
test "root facade simulate_remote_wacz_replay verifies IndexReady, HTTP 200 HTML replay, and fetched_bytes" {
  let recs = @moon_warc.parse_archive(@moon_warc.sample_archive_bytes()).unwrap()
  let pb = @moon_warc.package_wacz(
      @moon_warc.parse_archive_gz(@moon_warc.encode_archive_gz(recs)).unwrap(),
      @moon_warc.encode_archive_gz(recs),
      warc_filename="sample-remote.warc.gz",
      title="Sample Remote WACZ",
      main_page_url="https://example.org/index.html",
      main_page_date="2026-11-25T12:00:01Z",
    ).unwrap().bytes
  let n = pb.length().to_int64()
  let session = @moon_warc.new_remote_wacz_session(n).unwrap()
  let mut ready_idx : @pipeline.WaczRemoteIndex? = None
  for _i in 0..<8 {
    match session.next_step() {
      @pipeline.NeedRanges(reqs) =>
        reqs.each(fn(req) {
          let s = req.range.start
          let start = s.to_int()
          let end_excl = (req.range.end_inclusive + 1L).to_int()
          ignore(session.supply_range(req.tag, s, pb[start:end_excl]).unwrap())
        })
      @pipeline.IndexReady(idx) => {
        ready_idx = Some(idx)
        break
      }
      @pipeline.Failed(_) => fail("remote WACZ session failed")
    }
  }
  let u = "https://example.org/index.html"
  let ts = "20261125120001"
  let sim = @moon_warc.simulate_remote_wacz_replay(pb, u, ts).unwrap()
  let (index, replay, req_log) = sim
  let got = "\{ready_idx is Some(_)}|\{ready_idx.unwrap().wacz_version}|\{Debug::to_repr(ready_idx.unwrap().title).to_string()}|\{ready_idx.unwrap().cdxj_entries.length()}|\{ready_idx.unwrap().stats.fetched_bytes > 0L}|\{index.wacz_version}|\{index.entry_count}|\{Debug::to_repr(index.archive_paths).to_string()}|\{index.cdxj_entries.length()}|\{Debug::to_repr(replay.http_status).to_string()}|\{Debug::to_repr(replay.mime).to_string()}|\{replay.body_text.contains("<h1>Hello WARC</h1>")}|\{replay.stats.total_archive_bytes == n}|\{replay.stats.fetched_bytes > index.stats.fetched_bytes}|\{replay.stats.request_count == req_log.length()}|\{replay.stats.round_trips}"
  let exp = "true|1.1.1|Some(\"Sample Remote WACZ\")|3|true|1.1.1|5|[\"archive/sample-remote.warc.gz\"]|3|Some(200)|Some(\"text/html\")|true|true|true|true|3"
  assert_eq(got, exp)
}

///|
test "root facade corpus helpers, LSH indices, and default_remote_session_limits" {
  let sh_idx = @moon_warc.new_simhash_index(max_hamming=3)
  let mh = @moon_warc.new_minhash_lsh_index(threshold=0.8, num_perm=64)
  let got = "\{@moon_warc.default_corpus_config().min_chars}|\{Debug::to_repr(@moon_warc.default_corpus_config().dedup_mode).to_string()}|\{Debug::to_repr(@moon_warc.tokenize_shingles("MoonBit WebAssembly WARC archive", shingle_size=3)).to_string()}|\{@moon_warc.hash64_fnv1a("moon-warc") == @moon_warc.hash64_fnv1a("moon-warc")}|\{@moon_warc.hash64_fnv1a("moon-warc") != @moon_warc.hash64_fnv1a("moon-wacz")}|\{Debug::to_repr(@moon_warc.simhash64_opt("!!! --- ???")).to_string()}|\{@moon_warc.simhash64_opt("MoonBit compiles functional modules to WebAssembly native and JavaScript for archival pipelines") is Some(_)}|\{sh_idx.length()}|\{sh_idx.insert_opt(None)}|\{Debug::to_repr(sh_idx.find_near_duplicate_opt(None)).to_string()}|\{sh_idx.insert_opt(@moon_warc.simhash64_opt("MoonBit compiles functional modules to WebAssembly native and JavaScript for archival pipelines"))}|\{Debug::to_repr(sh_idx.find_near_duplicate_opt(@moon_warc.simhash64_opt("MoonBit compiles functional modules to WebAssembly native and JavaScript for archival pipelines"))).to_string()}|\{sh_idx.length()}|\{mh.insert(@moon_warc.minhash_signature("MoonBit compiles functional modules to WebAssembly native and JavaScript for archival pipelines"))}|\{Debug::to_repr(mh.find_near_duplicate(@moon_warc.minhash_signature("MoonBit compiles functional modules to WebAssembly native and JavaScript for archival pipelines"))).to_string()}|\{mh.length()}|\{@moon_warc.default_remote_session_limits().max_cd_bytes > 0L}|\{@moon_warc.default_remote_session_limits().max_replay_compressed_bytes > 0L}|\{@moon_warc.new_remote_wacz_session(1024L, tail_bytes=512L, limits=@moon_warc.default_remote_session_limits()) is Ok(_)}"
  let exp = "80|Hybrid(3, 0.8)|[\"moonbit webassembly warc\", \"webassembly warc archive\"]|true|true|None|true|0|0|None|1|Some(1)|2|0|Some(0)|1|true|true|true"
  assert_eq(got, exp)
}
