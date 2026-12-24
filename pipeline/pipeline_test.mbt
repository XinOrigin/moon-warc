///|
fn make_pipeline_fixture() -> Array[@codec.WarcRecord] {
  let wi = @codec.build_warcinfo(
    record_id="<urn:uuid:pipe-0001>",
    date="2026-11-25T10:00:00Z",
    filename="pipe-crawl.warc",
    b"software: moon-warc/0.2.0\r\n",
  )
  let req = @codec.build_request(
    record_id="<urn:uuid:pipe-0002>",
    date="2026-11-25T10:05:00Z",
    target_uri="https://docs.example.org/guide.html",
    concurrent_to="<urn:uuid:pipe-0003>",
    b"GET /guide.html HTTP/1.1\r\nHost: docs.example.org\r\n\r\n",
  )
  let resp_ok = @codec.build_response(
    record_id="<urn:uuid:pipe-0003>",
    date="2026-11-25T10:05:00Z",
    target_uri="https://docs.example.org/guide.html",
    concurrent_to="<urn:uuid:pipe-0002>",
    b"HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nHello\r\n9\r\n \"World\"\n\r\n0\r\n\r\n",
  )
  let resp_not_found = @codec.build_response(
    record_id="<urn:uuid:pipe-0004>",
    date="2026-11-25T11:00:00Z",
    target_uri="https://api.example.org/missing",
    b"HTTP/1.1 404 Not Found\r\nContent-Type: application/json\r\n\r\n{\"error\":\"not_found\"}\n",
  )
  let res_bin = @codec.build_resource(
    record_id="<urn:uuid:pipe-0005>",
    date="2026-11-25T12:00:00Z",
    target_uri="https://cdn.example.org/img.png",
    content_type="application/octet-stream",
    b"\x89PNG\r\n\x1a\n\x00\xff",
  )
  let res_txt = @codec.build_resource(
    record_id="<urn:uuid:pipe-0006>",
    date="2026-11-25T12:30:00Z",
    target_uri="https://cdn.example.org/notes.txt",
    content_type="text/plain; charset=utf-8",
    b"Line1\tTabbed\nLine2\\Slash\x01Ctrl\xe4\xb8\xad\xe6\x96\x87\xf0\x9f\x8c\x99",
  )
  let raw = @codec.encode_all([
    wi, req, resp_ok, resp_not_found, res_bin, res_txt,
  ])
  match @codec.parse_all(raw) {
    Ok(recs) => recs
    Err(_) => abort("fixture parse failed")
  }
}

///|
test "segment_record rejects non-positive max_segment_bytes" {
  let recs = make_pipeline_fixture()
  assert_true(
    @pipeline.segment_record(recs[2], max_segment_bytes=0)
    is Err(@pipeline.InvalidSegmentSize(_)),
  )
  assert_true(
    @pipeline.segment_record(recs[2], max_segment_bytes=-16)
    is Err(@pipeline.InvalidSegmentSize(_)),
  )
}

///|
test "segment_record returns original record unsplit when payload <= max_segment_bytes" {
  let small = @codec.build_resource(
    record_id="<urn:uuid:small-1>",
    date="2026-11-25T12:00:00Z",
    target_uri="https://example.org/s.txt",
    content_type="text/plain",
    b"abc",
  )
  match @pipeline.segment_record(small, max_segment_bytes=3) {
    Ok(segs) => {
      assert_eq(segs.length(), 1)
      assert_eq(segs[0], small)
    }
    Err(_) => fail("expected unsplit record")
  }
}

///|
test "segment_record splits chunked HTTP response and preserves logical WARC-Payload-Digest" {
  let recs = make_pipeline_fixture()
  let orig = recs[2]
  let segs = match @pipeline.segment_record(orig, max_segment_bytes=25) {
    Ok(s) => s
    Err(_) => fail("segment_record failed")
  }
  assert_true(segs.length() >= 4)
  assert_eq(segs[0].header.warc_type(), Some(@header.Response))
  assert_eq(segs[0].header.segment_number(), Some(1))
  assert_eq(segs[0].header.payload_digest(), orig.header.payload_digest())
  assert_eq(segs[0].payload.length(), 25)
  for k in 1..<segs.length() {
    assert_eq(segs[k].header.warc_type(), Some(@header.Continuation))
    assert_eq(segs[k].header.segment_origin_id(), orig.header.record_id())
    assert_eq(segs[k].header.segment_number(), Some(k + 1))
    assert_true(segs[k].payload.length() <= 25)
  }
  assert_eq(
    segs[segs.length() - 1].header.segment_total_length(),
    Some(orig.payload.length().to_int64()),
  )
}

///|
test "segment_record encodes to wire bytes and reassembles cleanly via WarcReader" {
  let recs = make_pipeline_fixture()
  let orig = recs[2]
  let segs = match @pipeline.segment_record(orig, max_segment_bytes=31) {
    Ok(s) => s
    Err(_) => fail("segment_record failed")
  }
  let wire = @codec.encode_all(segs, auto_digest=true)
  let reparsed = match @codec.parse_all(wire) {
    Ok(r) => r
    Err(_) => fail("parse_all failed on segmented wire bytes")
  }
  assert_eq(reparsed[0].header.payload_digest(), orig.header.payload_digest())
  let reassembled = match @pipeline.reassemble_segments(reparsed) {
    Ok(r) => r
    Err(_) => fail("reassemble_segments failed")
  }
  assert_eq(reassembled.length(), 1)
  assert_eq(reassembled[0].payload, orig.payload)
  assert_eq(reassembled[0].header.segment_number(), None)
  assert_eq(
    reassembled[0].header.content_length(),
    Some(orig.payload.length().to_int64()),
  )
  assert_eq(
    reassembled[0].header.block_digest(),
    Some(@digest.format_warc_digest_sha256(orig.payload)),
  )
}

///|
test "segment_record splits resource record without WARC-Payload-Digest and computes digest" {
  let res = @codec.build_resource(
    record_id="<urn:uuid:res-seg-1>",
    date="2026-11-25T10:00:00Z",
    target_uri="https://example.org/raw.txt",
    content_type="text/plain",
    b"0123456789abcdefghijklmnopqrstuvwxyz",
  )
  let segs = match @pipeline.segment_record(res, max_segment_bytes=10) {
    Ok(s) => s
    Err(_) => fail("segment_record failed")
  }
  assert_eq(segs.length(), 4)
  assert_eq(
    segs[0].header.payload_digest(),
    Some(@digest.format_warc_digest_sha256(res.payload)),
  )
  let reassembled = match @pipeline.reassemble_segments(segs) {
    Ok(r) => r
    Err(_) => fail("reassemble failed")
  }
  assert_eq(reassembled[0].payload, res.payload)
}

///|
test "reassemble_segments passes through non-segmented records mixed with segmented records" {
  let recs = make_pipeline_fixture()
  let segs = match @pipeline.segment_record(recs[2], max_segment_bytes=40) {
    Ok(s) => s
    Err(_) => fail("segment_record failed")
  }
  let mixed : Array[@codec.WarcRecord] = [recs[0], recs[1]]
  for s in segs {
    mixed.push(s)
  }
  mixed.push(recs[4])
  let reassembled = match @pipeline.reassemble_segments(mixed) {
    Ok(r) => r
    Err(_) => fail("reassemble failed")
  }
  assert_eq(reassembled.length(), 4)
  assert_eq(reassembled[0].header.record_id(), recs[0].header.record_id())
  assert_eq(reassembled[1].header.record_id(), recs[1].header.record_id())
  assert_eq(reassembled[2].payload, recs[2].payload)
  assert_eq(reassembled[3].header.record_id(), recs[4].header.record_id())
}

///|
test "segment_record rejects record without WARC-Record-ID" {
  let no_id = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "resource"),
      ("WARC-Date", "2026-11-25T10:00:00Z"),
      ("WARC-Target-URI", "https://example.org/a"),
      ("Content-Length", "10"),
    ],
    b"0123456789",
  )
  assert_true(
    @pipeline.segment_record(no_id, max_segment_bytes=4)
    is Err(@pipeline.MissingOriginRecord(_)),
  )
}

///|
test "reassemble_segments rejects orphan continuation record" {
  let orphan = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "continuation"),
      ("WARC-Record-ID", "<urn:uuid:orphan-2>"),
      ("WARC-Date", "2026-11-25T10:00:00Z"),
      ("WARC-Segment-Origin-ID", "<urn:uuid:absent>"),
      ("WARC-Segment-Number", "2"),
      ("Content-Length", "3"),
    ],
    b"xyz",
  )
  assert_true(
    @pipeline.reassemble_segments([orphan])
    is Err(@pipeline.MissingOriginRecord(_)),
  )
}

///|
test "reassemble_segments rejects continuation missing WARC-Segment-Origin-ID" {
  let c = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "continuation"),
      ("WARC-Record-ID", "<urn:uuid:c-noid>"),
      ("WARC-Segment-Number", "2"),
      ("Content-Length", "1"),
    ],
    b"x",
  )
  assert_true(
    @pipeline.reassemble_segments([c]) is Err(@pipeline.MissingOriginRecord(_)),
  )
}

///|
test "reassemble_segments rejects continuation missing WARC-Segment-Number" {
  let c = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "continuation"),
      ("WARC-Record-ID", "<urn:uuid:c-nonum>"),
      ("WARC-Segment-Origin-ID", "<urn:uuid:orig>"),
      ("Content-Length", "1"),
    ],
    b"x",
  )
  assert_true(
    @pipeline.reassemble_segments([c]) is Err(@pipeline.MissingSegmentNumber(_)),
  )
}

///|
test "reassemble_segments rejects out-of-order and gapped continuation segments" {
  let recs = make_pipeline_fixture()
  let segs = match @pipeline.segment_record(recs[2], max_segment_bytes=30) {
    Ok(s) => s
    Err(_) => fail("segment_record failed")
  }
  assert_true(segs.length() >= 3)
  let swapped : Array[@codec.WarcRecord] = [segs[0], segs[2], segs[1]]
  for i in 3..<segs.length() {
    swapped.push(segs[i])
  }
  assert_true(
    @pipeline.reassemble_segments(swapped)
    is Err(@pipeline.OutOfOrderSegment(_)),
  )
  let gapped = [segs[0], segs[2]]
  assert_true(
    @pipeline.reassemble_segments(gapped) is Err(@pipeline.OutOfOrderSegment(_)),
  )
}

///|
test "reassemble_segments rejects segment total length mismatch" {
  let recs = make_pipeline_fixture()
  let segs = match @pipeline.segment_record(recs[2], max_segment_bytes=50) {
    Ok(s) => s
    Err(_) => fail("segment_record failed")
  }
  let last_idx = segs.length() - 1
  let bad_last : @codec.WarcRecord = {
    header: segs[last_idx].header.with_field(
      "WARC-Segment-Total-Length", "99999",
    ),
    payload: segs[last_idx].payload,
    offset: 0L,
    record_length: 0L,
  }
  let bad_segs = segs[0:last_idx].to_owned()
  bad_segs.push(bad_last)
  assert_true(
    @pipeline.reassemble_segments(bad_segs)
    is Err(@pipeline.TotalLengthMismatch(_)),
  )
}

///|
test "reassemble_segments detects tampered payload digest across segments" {
  let recs = make_pipeline_fixture()
  let segs = match @pipeline.segment_record(recs[5], max_segment_bytes=12) {
    Ok(s) => s
    Err(_) => fail("segment_record failed")
  }
  let tampered_seg0 : @codec.WarcRecord = {
    header: segs[0].header.with_field(
      "WARC-Payload-Digest",
      @digest.format_warc_digest_sha256(b"wrong-content"),
    ),
    payload: segs[0].payload,
    offset: 0L,
    record_length: 0L,
  }
  let modified = [tampered_seg0]
  for i in 1..<segs.length() {
    modified.push(segs[i])
  }
  assert_true(
    @pipeline.reassemble_segments(modified)
    is Err(@pipeline.PayloadDigestMismatch(_)),
  )
}

///|
test "reassemble_segments rejects origin segment 1 with no continuation records" {
  let solo_seg1 = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "resource"),
      ("WARC-Record-ID", "<urn:uuid:solo-1>"),
      ("WARC-Date", "2026-11-25T10:00:00Z"),
      ("WARC-Target-URI", "https://example.org/solo"),
      ("WARC-Segment-Number", "1"),
      ("Content-Length", "3"),
    ],
    b"abc",
  )
  assert_true(
    @pipeline.reassemble_segments([solo_seg1])
    is Err(@pipeline.OutOfOrderSegment(_)),
  )
}

///|
test "ArchiveFilter::all matches every record" {
  let recs = make_pipeline_fixture()
  let filtered = @pipeline.filter_records(recs, @pipeline.ArchiveFilter::all())
  assert_eq(filtered.length(), 6)
}

///|
test "ArchiveFilter filters by warc_types and include_warcinfo flag" {
  let recs = make_pipeline_fixture()
  let f = @pipeline.ArchiveFilter::new(warc_types=[@header.Response])
  assert_eq(@pipeline.filter_records(recs, f).length(), 2)
  let with_wi = @pipeline.filter_records(recs, f, include_warcinfo=true)
  assert_eq(with_wi.length(), 3)
  assert_eq(with_wi[0].header.warc_type(), Some(@header.WarcInfo))
}

///|
test "ArchiveFilter filters by surt_prefix" {
  let recs = make_pipeline_fixture()
  let f = @pipeline.ArchiveFilter::new(surt_prefix="org,example,cdn)")
  let matched = @pipeline.filter_records(recs, f)
  assert_eq(matched.length(), 2)
  assert_eq(matched[0].header.record_id(), Some("<urn:uuid:pipe-0005>"))
  assert_eq(matched[1].header.record_id(), Some("<urn:uuid:pipe-0006>"))
}

///|
test "ArchiveFilter filters by mime_prefix across HTTP responses and resources" {
  let recs = make_pipeline_fixture()
  let f_text = @pipeline.ArchiveFilter::new(mime_prefix="TEXT/")
  let matched_text = @pipeline.filter_records(recs, f_text)
  assert_eq(matched_text.length(), 2)
  assert_eq(matched_text[0].header.record_id(), Some("<urn:uuid:pipe-0003>"))
  assert_eq(matched_text[1].header.record_id(), Some("<urn:uuid:pipe-0006>"))
  let f_json = @pipeline.ArchiveFilter::new(mime_prefix="application/json")
  let matched_json = @pipeline.filter_records(recs, f_json)
  assert_eq(matched_json.length(), 1)
  assert_eq(matched_json[0].header.record_id(), Some("<urn:uuid:pipe-0004>"))
}

///|
test "ArchiveFilter filters by HTTP status_min and status_max bounds" {
  let recs = make_pipeline_fixture()
  let f2xx = @pipeline.ArchiveFilter::new(status_min=200, status_max=299)
  let m2xx = @pipeline.filter_records(recs, f2xx)
  assert_eq(m2xx.length(), 1)
  assert_eq(m2xx[0].header.record_id(), Some("<urn:uuid:pipe-0003>"))
  let f4xx = @pipeline.ArchiveFilter::new(status_min=400, status_max=499)
  let m4xx = @pipeline.filter_records(recs, f4xx)
  assert_eq(m4xx.length(), 1)
  assert_eq(m4xx[0].header.record_id(), Some("<urn:uuid:pipe-0004>"))
}

///|
test "ArchiveFilter filters by date_from and date_to using lexical_compare" {
  let recs = make_pipeline_fixture()
  let f = @pipeline.ArchiveFilter::new(
    date_from="2026-11-25T11:00:00Z",
    date_to="20261125120000",
  )
  let matched = @pipeline.filter_records(recs, f)
  assert_eq(matched.length(), 2)
  assert_eq(matched[0].header.record_id(), Some("<urn:uuid:pipe-0004>"))
  assert_eq(matched[1].header.record_id(), Some("<urn:uuid:pipe-0005>"))
}

///|
test "ArchiveFilter handles combined predicates cleanly" {
  let recs = make_pipeline_fixture()
  let f = @pipeline.ArchiveFilter::new(
    warc_types=[@header.Response],
    surt_prefix="org,example,docs)",
    mime_prefix="text/html",
    status_min=200,
    status_max=299,
    date_from="2026-11-25T10:00:00Z",
    date_to="2026-11-25T10:10:00Z",
  )
  let matched = @pipeline.filter_records(recs, f)
  assert_eq(matched.length(), 1)
  assert_eq(matched[0].header.record_id(), Some("<urn:uuid:pipe-0003>"))
}

///|
test "ArchiveFilter returns false on invalid date_from bound" {
  let recs = make_pipeline_fixture()
  let f = @pipeline.ArchiveFilter::new(date_from="not-a-date")
  assert_eq(@pipeline.filter_records(recs, f).length(), 0)
}

///|
test "extract_subset produces valid wire WARC with recalculated offsets and warcinfo" {
  let recs = make_pipeline_fixture()
  let f = @pipeline.ArchiveFilter::new(status_min=200, status_max=299)
  let wire = @pipeline.extract_subset(recs, f, include_warcinfo=true)
  let sub = match @codec.parse_all(wire) {
    Ok(r) => r
    Err(_) => fail("extract_subset parse_all failed")
  }
  assert_eq(sub.length(), 2)
  assert_eq(sub[0].header.warc_type(), Some(@header.WarcInfo))
  assert_eq(sub[0].offset, 0L)
  assert_eq(sub[1].header.warc_type(), Some(@header.Response))
  assert_eq(sub[1].offset, sub[0].record_length)
  assert_eq(sub[1].header.record_id(), Some("<urn:uuid:pipe-0003>"))
}

///|
test "export_cdx11 outputs header and 11 space-delimited fields sorted lexicographically" {
  let recs = make_pipeline_fixture()
  let cdx = @pipeline.export_cdx11(recs, filename="pipe-crawl.warc")
  let lines : Array[String] = []
  for lv in cdx.split("\n") {
    lines.push(lv.to_owned())
  }
  // 1 header + 4 indexable records (response x2, resource x2)
  assert_eq(lines.length(), 5)
  assert_eq(lines[0], " CDX N b a m s k r M S V g")
  for i in 1..<lines.length() {
    let cols : Array[String] = []
    for c in lines[i].split(" ") {
      cols.push(c.to_owned())
    }
    assert_eq(cols.length(), 11)
    assert_eq(cols[6], "-")
    assert_eq(cols[7], "-")
    assert_eq(cols[10], "pipe-crawl.warc")
  }
  // Verify SURT order: api.example.org < cdn/img < cdn/notes < docs/guide
  assert_true(lines[1].has_prefix("org,example,api)/missing "))
  assert_true(lines[2].has_prefix("org,example,cdn)/img.png "))
  assert_true(lines[3].has_prefix("org,example,cdn)/notes.txt "))
  assert_true(lines[4].has_prefix("org,example,docs)/guide.html "))
}

///|
test "export_cdx11 strips digest algorithm prefix to match CDX-11 base32 convention" {
  let recs = make_pipeline_fixture()
  let cdx = @pipeline.export_cdx11(recs, filename="pipe-crawl.warc")
  let lines : Array[String] = []
  for lv in cdx.split("\n") {
    lines.push(lv.to_owned())
  }
  assert_true(lines.length() > 1)
  for i in 1..<lines.length() {
    let cols : Array[String] = []
    for c in lines[i].split(" ") {
      cols.push(c.to_owned())
    }
    assert_eq(cols.length(), 11)
    assert_false(cols[5].contains(":"))
    assert_false(cols[5].has_prefix("sha1:"))
    assert_false(cols[5].has_prefix("sha256:"))
    if cols[5] != "-" {
      assert_true(
        cols[5].length() == 32 ||
        cols[5].length() == 52 ||
        cols[5].length() == 56,
      )
    }
  }
}

///|
test "export_cdx11 can omit header line" {
  let recs = make_pipeline_fixture()
  let cdx = @pipeline.export_cdx11(
    recs,
    filename="pipe.warc",
    include_header=false,
  )
  let lines : Array[String] = []
  for lv in cdx.split("\n") {
    lines.push(lv.to_owned())
  }
  assert_eq(lines.length(), 4)
  assert_false(lines[0].has_prefix(" CDX"))
}

///|
test "export_jsonl emits one RFC 8259 JSON line per record with escaped body text" {
  let recs = make_pipeline_fixture()
  let jsonl = @pipeline.export_jsonl(recs)
  let lines : Array[String] = []
  for lv in jsonl.split("\n") {
    lines.push(lv.to_owned())
  }
  assert_eq(lines.length(), 6)
  // Chunked HTTP response de-chunked body with escaped quotes and newline
  assert_true(lines[2].contains("\"warc_type\":\"response\""))
  assert_true(lines[2].contains("\"status\":200"))
  assert_true(lines[2].contains("\"mime\":\"text/html\""))
  assert_true(lines[2].contains("\"text\":\"Hello \\\"World\\\"\\n\""))
  // Binary resource omits text
  assert_true(lines[4].contains("\"warc_type\":\"resource\""))
  assert_false(lines[4].contains("\"text\":"))
  // Text resource escapes tabs, newlines, backslashes, control chars, and preserves UTF-8 emoji
  assert_true(
    lines[5].contains(
      "\"text\":\"Line1\\tTabbed\\nLine2\\\\Slash\\u0001Ctrl中文🌙\"",
    ),
  )
}

///|
test "export_jsonl respects include_body_text=false and max_body_chars truncation" {
  let recs = make_pipeline_fixture()
  let no_body = @pipeline.export_jsonl(recs, options={
    include_body_text: false,
    max_body_chars: 100,
  })
  assert_false(no_body.contains("\"text\":"))
  let short_body = @pipeline.export_jsonl([recs[2]], options={
    include_body_text: true,
    max_body_chars: 5,
  })
  assert_true(short_body.contains("\"text\":\"Hello\""))
  assert_false(short_body.contains("World"))
}

///|
test "export_jsonl skips invalid UTF-8 bytes in textual MIME record gracefully" {
  let bad_utf8_rec = @codec.build_resource(
    record_id="<urn:uuid:bad-utf8>",
    date="2026-11-25T12:00:00Z",
    target_uri="https://example.org/bad.txt",
    content_type="text/plain",
    b"abc\xff\xfe",
  )
  let line = @pipeline.export_jsonl([bad_utf8_rec])
  assert_true(line.contains("\"record_id\":\"<urn:uuid:bad-utf8>\""))
  assert_false(line.contains("\"text\":"))
}

///|
test "export_jsonl escapes backspace and formfeed control bytes" {
  let ctrl_rec = @codec.build_resource(
    record_id="<urn:uuid:ctrl-bf>",
    date="2026-11-25T12:00:00Z",
    target_uri="https://example.org/ctrl.txt",
    content_type="text/plain",
    b"a\x08b\x0cc",
  )
  let line = @pipeline.export_jsonl([ctrl_rec])
  assert_true(line.contains("\"text\":\"a\\bb\\fc\""))
}

///|
test "segment_record supports WARC/1.0 records cleanly" {
  let rec = @codec.build_resource(
    record_id="<urn:uuid:v10-seg>",
    date="2026-11-25T12:00:00Z",
    target_uri="https://example.org/v10.txt",
    content_type="text/plain",
    version=@header.Warc1_0,
    b"0123456789abcdefghij",
  )
  let segs = match @pipeline.segment_record(rec, max_segment_bytes=7) {
    Ok(s) => s
    Err(_) => fail("segment_record failed")
  }
  assert_eq(segs.length(), 3)
  assert_eq(segs[0].header.version, @header.Warc1_0)
  assert_eq(segs[1].header.version, @header.Warc1_0)
  let rebuilt = match @pipeline.reassemble_segments(segs) {
    Ok(r) => r
    Err(_) => fail("reassemble failed")
  }
  assert_eq(rebuilt[0].header.version, @header.Warc1_0)
  assert_eq(rebuilt[0].payload, b"0123456789abcdefghij")
}

///|
test "segment_record rejects blank WARC-Record-ID" {
  let blank_id = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "resource"),
      ("WARC-Record-ID", "   "),
      ("WARC-Date", "2026-11-25T10:00:00Z"),
      ("WARC-Target-URI", "https://example.org/a"),
      ("Content-Length", "8"),
    ],
    b"abcdefgh",
  )
  assert_true(
    @pipeline.segment_record(blank_id, max_segment_bytes=4)
    is Err(@pipeline.MissingOriginRecord(_)),
  )
}

///|
test "segment_record splits exact multiple without trailing empty continuation" {
  let exact = @codec.build_resource(
    record_id="<urn:uuid:exact-mult>",
    date="2026-11-25T10:00:00Z",
    target_uri="https://example.org/exact",
    content_type="text/plain",
    b"1234567890",
  )
  let segs = match @pipeline.segment_record(exact, max_segment_bytes=5) {
    Ok(s) => s
    Err(_) => fail("segment_record failed")
  }
  assert_eq(segs.length(), 2)
  assert_eq(segs[0].payload.length(), 5)
  assert_eq(segs[1].payload.length(), 5)
  assert_eq(segs[1].header.segment_total_length(), Some(10L))
}

///|
test "reassemble_segments rejects duplicate continuation segment number" {
  let recs = make_pipeline_fixture()
  let segs = match @pipeline.segment_record(recs[5], max_segment_bytes=12) {
    Ok(s) => s
    Err(_) => fail("segment failed")
  }
  assert_true(segs.length() >= 3)
  let dup = [segs[0], segs[1], segs[1]]
  assert_true(
    @pipeline.reassemble_segments(dup) is Err(@pipeline.OutOfOrderSegment(_)),
  )
}

///|
test "reassemble_segments rejects non-continuation record with segment number 2" {
  let bad = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "resource"),
      ("WARC-Record-ID", "<urn:uuid:bad-segnum>"),
      ("WARC-Date", "2026-11-25T10:00:00Z"),
      ("WARC-Target-URI", "https://example.org/bad"),
      ("WARC-Segment-Number", "2"),
      ("Content-Length", "3"),
    ],
    b"abc",
  )
  assert_true(
    @pipeline.reassemble_segments([bad]) is Err(@pipeline.OutOfOrderSegment(_)),
  )
}

///|
test "ArchiveFilter handles status_min without status_max and excludes non-responses" {
  let recs = make_pipeline_fixture()
  let f = @pipeline.ArchiveFilter::new(status_min=300)
  let matched = @pipeline.filter_records(recs, f)
  assert_eq(matched.length(), 1)
  assert_eq(matched[0].header.record_id(), Some("<urn:uuid:pipe-0004>"))
}

///|
test "ArchiveFilter handles empty archive and extract_subset empty output" {
  let empty = @pipeline.filter_records([], @pipeline.ArchiveFilter::all())
  assert_eq(empty.length(), 0)
  let wire = @pipeline.extract_subset(
    make_pipeline_fixture(),
    @pipeline.ArchiveFilter::new(status_min=500),
    include_warcinfo=false,
  )
  assert_eq(wire, b"")
}

///|
test "ArchiveFilter date_to boundary is inclusive and excludes invalid record dates" {
  let recs = make_pipeline_fixture()
  let f = @pipeline.ArchiveFilter::new(date_to="2026-11-25T10:05:00Z")
  let matched = @pipeline.filter_records(recs, f)
  assert_eq(matched.length(), 3)
  let bad_rec = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "resource"),
      ("WARC-Record-ID", "<urn:uuid:bad-dt>"),
      ("WARC-Date", "2025-02-29T00:00:00Z"),
      ("WARC-Target-URI", "https://example.org/bad"),
      ("Content-Length", "2"),
    ],
    b"hi",
  )
  assert_false(
    @pipeline.matches_filter(
      bad_rec,
      @pipeline.ArchiveFilter::new(date_from="2020-01-01T00:00:00Z"),
    ),
  )
}

///|
test "export_cdx11 handles empty record list cleanly" {
  assert_eq(@pipeline.export_cdx11([], include_header=false), "")
  assert_eq(
    @pipeline.export_cdx11([], include_header=true),
    " CDX N b a m s k r M S V g",
  )
}

///|
test "export_jsonl omits text on max_body_chars <= 0 and extracts +json vendor MIME" {
  let vendor_json = @codec.build_resource(
    record_id="<urn:uuid:vendor-json>",
    date="2026-11-25T12:00:00Z",
    target_uri="https://example.org/api.jsonld",
    content_type="application/ld+json",
    b"{\"@type\":\"WebPage\"}",
  )
  let with_text = @pipeline.export_jsonl([vendor_json])
  assert_true(
    with_text.contains("\"text\":\"{\\\"@type\\\":\\\"WebPage\\\"}\""),
  )
  let zero_max = @pipeline.export_jsonl([vendor_json], options={
    include_body_text: true,
    max_body_chars: 0,
  })
  assert_false(zero_max.contains("\"text\":"))
}

///|
test "ArchiveFilter excludes records missing target_uri when surt_prefix is set" {
  let recs = make_pipeline_fixture()
  // warcinfo has no WARC-Target-URI
  let f = @pipeline.ArchiveFilter::new(surt_prefix="org,example")
  assert_false(@pipeline.matches_filter(recs[0], f))
  assert_true(@pipeline.matches_filter(recs[1], f))
}

///|
test "reassemble_segments rejects continuation appearing before origin in stream" {
  let recs = make_pipeline_fixture()
  let segs = match @pipeline.segment_record(recs[2], max_segment_bytes=40) {
    Ok(s) => s
    Err(_) => fail("segment failed")
  }
  assert_true(segs.length() >= 2)
  let reversed : Array[@codec.WarcRecord] = [segs[1], segs[0]]
  for i in 2..<segs.length() {
    reversed.push(segs[i])
  }
  assert_true(
    @pipeline.reassemble_segments(reversed)
    is Err(@pipeline.OutOfOrderSegment(_)),
  )
}

///|
test "export_cdx11 populates redirect Location column and sanitizes spaces" {
  let redir = @codec.build_response(
    record_id="<urn:uuid:redir-302>",
    date="2026-11-26T00:10:00Z",
    target_uri="https://example.org/old path",
    b"HTTP/1.1 302 Found\r\nLocation: https://example.org/new location\r\nContent-Length: 0\r\n\r\n",
  )
  let parsed = match @codec.parse_all(@codec.encode_all([redir])) {
    Ok(r) => r
    Err(_) => fail("parse failed")
  }
  let cdx = @pipeline.export_cdx11(
    parsed,
    filename="my archive.warc",
    include_header=false,
  )
  let cols : Array[String] = []
  for c in cdx.split(" ") {
    cols.push(c.to_owned())
  }
  assert_eq(cols.length(), 11)
  assert_eq(cols[2], "https://example.org/old%20path")
  assert_eq(cols[4], "302")
  assert_eq(cols[6], "https://example.org/new%20location")
  assert_eq(cols[10], "my%20archive.warc")
}

///|
test "ArchiveFilter rejects invalid 14-digit calendar dates and reassemble_segments rejects non-final Total-Length" {
  let recs = make_pipeline_fixture()
  assert_eq(
    @pipeline.filter_records(
      recs,
      @pipeline.ArchiveFilter::new(date_from="20269999999999"),
    ).length(),
    0,
  )
  assert_eq(
    @pipeline.filter_records(
      recs,
      @pipeline.ArchiveFilter::new(date_to="20250229120000"),
    ).length(),
    0,
  )
  let segs = match @pipeline.segment_record(recs[2], max_segment_bytes=30) {
    Ok(s) => s
    Err(_) => fail("segment failed")
  }
  assert_true(segs.length() >= 3)
  let total_s = recs[2].payload.length().to_string()
  let bad_mid : @codec.WarcRecord = {
    header: segs[1].header.with_field("WARC-Segment-Total-Length", total_s),
    payload: segs[1].payload,
    offset: 0L,
    record_length: 0L,
  }
  let modified = [segs[0], bad_mid]
  for i in 2..<segs.length() {
    modified.push(segs[i])
  }
  assert_true(
    @pipeline.reassemble_segments(modified)
    is Err(@pipeline.TotalLengthMismatch(_)),
  )
  // Negative segmentation & JSONL binary/truncation coverage
  assert_true(
    @pipeline.segment_record(recs[2], max_segment_bytes=0)
    is Err(@pipeline.InvalidSegmentSize(_)),
  )
  assert_true(
    @pipeline.segment_record(recs[2], max_segment_bytes=100000)
    .unwrap()
    .length() ==
    1,
  )
  let jsonl_no_body = @pipeline.export_jsonl(recs, options={
    include_body_text: false,
    max_body_chars: 10,
  })
  assert_false(jsonl_no_body.contains("\"text\":"))
  let jsonl_short = @pipeline.export_jsonl(recs, options={
    include_body_text: true,
    max_body_chars: 5,
  })
  assert_true(jsonl_short.contains("\"text\":\"Hello\""))
}

///|
test "export_jsonl omits revisit/continuation body text and build_wacz_manifests normalizes warc_filename" {
  let rev = @codec.build_revisit(
    record_id="<urn:uuid:rev-jsonl>",
    date="2026-11-28T00:00:00Z",
    target_uri="https://example.org/rev.txt",
    profile="http://netpreserve.org/warc/1.1/revisit/identical-payload-digest",
    payload_digest=@digest.format_warc_digest_sha256(b"body"),
    payload=b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\n\r\n",
  )
  let cont = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "continuation"),
      ("WARC-Record-ID", "<urn:uuid:cont-jsonl>"),
      ("WARC-Date", "2026-11-28T00:00:01Z"),
      ("WARC-Target-URI", "https://example.org/rev.txt"),
      ("WARC-Segment-Origin-ID", "<urn:uuid:orig>"),
      ("WARC-Segment-Number", "2"),
      ("Content-Type", "text/plain"),
      ("Content-Length", "11"),
    ],
    b"raw-segment",
  )
  let jsonl = @pipeline.export_jsonl([rev, cont])
  assert_false(jsonl.contains("\"text\":"))
  assert_true(jsonl.contains("\"warc_type\":\"revisit\""))
  assert_true(jsonl.contains("\"warc_type\":\"continuation\""))

  let res = @codec.build_resource(
    record_id="<urn:uuid:wacz-path-res>",
    date="2026-11-28T00:00:02Z",
    target_uri="https://example.org/doc.txt",
    content_type="text/plain",
    b"ok",
  )
  let gz = @codec.encode_all_gz([res])
  let parsed = @codec.parse_all_gz(gz).unwrap()
  let wacz_nested = @pipeline.build_wacz_manifests(
    parsed,
    gz,
    warc_filename="archive/sub/crawl.warc.gz",
  )
  assert_true(
    wacz_nested.datapackage_json.contains("\"path\":\"archive/crawl.warc.gz\""),
  )
  assert_true(wacz_nested.cdxj_text.contains("\"filename\":\"crawl.warc.gz\""))
  let wacz_traversal = @pipeline.build_wacz_manifests(
    parsed,
    gz,
    warc_filename="../..",
  )
  assert_true(
    wacz_traversal.datapackage_json.contains(
      "\"path\":\"archive/data.warc.gz\"",
    ),
  )
}

///|
test "reassemble_segments rejects Response entity digest mismatch, duplicate origin ID, and non-numeric total length" {
  let recs = make_pipeline_fixture()
  let segs = @pipeline.segment_record(recs[2], max_segment_bytes=40).unwrap()
  let last = segs.length() - 1
  let tampered_payload = Bytes::makei(segs[last].payload.length(), i => {
    if i == 0 {
      (segs[last].payload[0].to_int() ^ 0x01).to_byte()
    } else {
      segs[last].payload[i]
    }
  })
  let bad_body_segs = segs[0:last].to_owned()
  bad_body_segs.push({ ..segs[last], payload: tampered_payload, })
  assert_true(
    @pipeline.reassemble_segments(bad_body_segs)
    is Err(@pipeline.PayloadDigestMismatch(_)),
  )

  let bad_total = segs[0:last].to_owned()
  bad_total.push({
    ..segs[last],
    header: segs[last].header.with_field("WARC-Segment-Total-Length", "abc"),
  })
  assert_true(
    @pipeline.reassemble_segments(bad_total)
    is Err(@pipeline.TotalLengthMismatch(_)),
  )

  assert_true(
    @pipeline.reassemble_segments([segs[0], ..segs])
    is Err(@pipeline.OutOfOrderSegment(_)),
  )
}

///|
test "build_wacz_manifests computes exact SHA-256 digests, byte sizes, metadata fields, and empty index" {
  let res = @codec.build_resource(
    record_id="<urn:uuid:wacz-check>",
    date="2026-11-28T00:00:00Z",
    target_uri="https://example.org/page.txt",
    content_type="text/plain",
    b"wacz-body",
  )
  let gz = @codec.encode_all_gz([res])
  let parsed = @codec.parse_all_gz(gz).unwrap()
  let wacz = @pipeline.build_wacz_manifests(
    parsed,
    gz,
    warc_filename="crawl.warc.gz",
    title="Crawl \"2026\"\nLine",
    main_page_url="https://example.org/page.txt",
    main_page_date="2026-11-28T00:00:00Z",
  )
  let dp_hash = "sha256:" +
    @digest.hex_encode(@digest.sha256(@utf8.encode(wacz.datapackage_json)))
  let gz_hash = "sha256:" + @digest.hex_encode(@digest.sha256(gz))
  let cdx_bytes = @utf8.encode(wacz.cdxj_text)
  let cdx_hash = "sha256:" + @digest.hex_encode(@digest.sha256(cdx_bytes))
  assert_true(wacz.datapackage_digest_json.contains("\"hash\":\"\{dp_hash}\""))
  assert_true(
    wacz.datapackage_json.contains("\"title\":\"Crawl \\\"2026\\\"\\nLine\""),
  )
  assert_true(
    wacz.datapackage_json.contains(
      "\"mainPageUrl\":\"https://example.org/page.txt\"",
    ),
  )
  assert_true(
    wacz.datapackage_json.contains(
      "\"hash\":\"\{gz_hash}\",\"bytes\":\{gz.length().to_string()}",
    ),
  )
  assert_true(
    wacz.datapackage_json.contains(
      "\"hash\":\"\{cdx_hash}\",\"bytes\":\{cdx_bytes.length().to_string()}",
    ),
  )

  let empty_wacz = @pipeline.build_wacz_manifests([], b"")
  assert_eq(empty_wacz.cdxj_text, "")
  assert_true(
    empty_wacz.datapackage_json.contains(
      "\"path\":\"indexes/index.cdxj\",\"hash\":\"sha256:e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855\",\"bytes\":0",
    ),
  )
}

///|
test "P2-07: export_cdx11 single-pass populates HTTP 302 Location column and preserves CdxjIndex sorting parity" {
  let wi = @codec.build_warcinfo(
    record_id="<urn:uuid:p207-wi>",
    date="2026-12-04T00:00:00Z",
    filename="p207.warc",
    b"software: moon-warc/0.8.0\r\n",
  )
  let resp_z = @codec.build_response(
    record_id="<urn:uuid:p207-z>",
    date="2026-12-04T00:01:00Z",
    target_uri="https://z.example.org/page",
    b"HTTP/1.1 200 OK\r\nContent-Type: text/html\r\n\r\n<p>Z</p>",
  )
  let resp_redir = @codec.build_response(
    record_id="<urn:uuid:p207-redir>",
    date="2026-12-04T00:02:00Z",
    target_uri="https://m.example.org/old",
    b"HTTP/1.1 302 Found\r\nLocation: https://example.org/new\r\nContent-Type: text/html\r\nContent-Length: 0\r\n\r\n",
  )
  let resp_a = @codec.build_response(
    record_id="<urn:uuid:p207-a>",
    date="2026-12-04T00:03:00Z",
    target_uri="https://a.example.org/home",
    b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\n\r\nhome",
  )
  let res_b = @codec.build_resource(
    record_id="<urn:uuid:p207-b>",
    date="2026-12-04T00:04:00Z",
    target_uri="https://b.example.org/data.bin",
    content_type="application/octet-stream",
    b"\x01\x02\x03\x04",
  )
  let recs = @codec.parse_all(
    @codec.encode_all([wi, resp_z, resp_redir, resp_a, res_b]),
  ).unwrap()
  let cdx = @pipeline.export_cdx11(recs, filename="p207.warc")
  let expected_entries = @cdxj.CdxjIndex::build(recs, filename="p207.warc").entries()
  let lines : Array[String] = []
  for lv in cdx.split("\n") {
    lines.push(lv.to_owned())
  }
  assert_eq(lines.length(), 5)
  assert_eq(lines[0], " CDX N b a m s k r M S V g")
  assert_eq(expected_entries.length(), 4)
  for i in 0..<expected_entries.length() {
    let e = expected_entries[i]
    let cols : Array[String] = []
    for c in lines[i + 1].split(" ") {
      cols.push(c.to_owned())
    }
    assert_eq(cols.length(), 11)
    assert_eq(cols[0], e.surt)
    assert_eq(cols[1], e.timestamp)
    assert_eq(cols[2], e.url)
    assert_eq(cols[7], "-")
    assert_eq(cols[8], e.length.to_string())
    assert_eq(cols[9], e.offset.to_string())
    assert_eq(cols[10], "p207.warc")
    if e.url == "https://m.example.org/old" {
      assert_eq(cols[4], "302")
      assert_eq(cols[6], "https://example.org/new")
    } else {
      assert_eq(cols[6], "-")
    }
  }
}

///|
test "P2-07: export_jsonl single-HTTP-parse handles include_body_text true and false on HTTP responses and binary resources" {
  let resp_html = @codec.build_response(
    record_id="<urn:uuid:p207-j1>",
    date="2026-12-04T01:00:00Z",
    target_uri="https://example.org/index.html",
    b"HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\n\r\n<h1>Hello</h1>",
  )
  let resp_chunked = @codec.build_response(
    record_id="<urn:uuid:p207-j2>",
    date="2026-12-04T01:01:00Z",
    target_uri="https://example.org/api.json",
    b"HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nTransfer-Encoding: chunked\r\n\r\nb\r\n{\"ok\":true}\r\n0\r\n\r\n",
  )
  let resp_bin = @codec.build_response(
    record_id="<urn:uuid:p207-j3>",
    date="2026-12-04T01:02:00Z",
    target_uri="https://example.org/logo.png",
    b"HTTP/1.1 200 OK\r\nContent-Type: image/png\r\n\r\n\x89PNG\r\n\x1a\n\x00\xff",
  )
  let res_bin = @codec.build_resource(
    record_id="<urn:uuid:p207-j4>",
    date="2026-12-04T01:03:00Z",
    target_uri="https://example.org/blob.bin",
    content_type="application/octet-stream",
    b"\x00\x01\x02\xff",
  )
  let res_txt = @codec.build_resource(
    record_id="<urn:uuid:p207-j5>",
    date="2026-12-04T01:04:00Z",
    target_uri="https://example.org/readme.txt",
    content_type="text/plain",
    b"plain-resource-body",
  )
  let recs = @codec.parse_all(
    @codec.encode_all([resp_html, resp_chunked, resp_bin, res_bin, res_txt]),
  ).unwrap()

  let jsonl_with = @pipeline.export_jsonl(recs, options={
    include_body_text: true,
    max_body_chars: 4096,
  })
  assert_false(jsonl_with.has_suffix("\n"))
  let lines_with : Array[String] = []
  for lv in jsonl_with.split("\n") {
    lines_with.push(lv.to_owned())
  }
  assert_eq(lines_with.length(), 5)
  assert_true(lines_with[0].contains("\"status\":200"))
  assert_true(lines_with[0].contains("\"mime\":\"text/html\""))
  assert_true(lines_with[0].contains("\"text\":\"<h1>Hello</h1>\""))
  assert_true(lines_with[1].contains("\"status\":200"))
  assert_true(lines_with[1].contains("\"mime\":\"application/json\""))
  assert_true(lines_with[1].contains("\"text\":\"{\\\"ok\\\":true}\""))
  assert_true(lines_with[2].contains("\"status\":200"))
  assert_true(lines_with[2].contains("\"mime\":\"image/png\""))
  assert_false(lines_with[2].contains("\"text\":"))
  assert_true(lines_with[3].contains("\"mime\":\"application/octet-stream\""))
  assert_false(lines_with[3].contains("\"status\":"))
  assert_false(lines_with[3].contains("\"text\":"))
  assert_true(lines_with[4].contains("\"mime\":\"text/plain\""))
  assert_true(lines_with[4].contains("\"text\":\"plain-resource-body\""))

  let jsonl_without = @pipeline.export_jsonl(recs, options={
    include_body_text: false,
    max_body_chars: 4096,
  })
  assert_false(jsonl_without.has_suffix("\n"))
  assert_false(jsonl_without.contains("\"text\":"))
  let lines_without : Array[String] = []
  for lv in jsonl_without.split("\n") {
    lines_without.push(lv.to_owned())
  }
  assert_eq(lines_without.length(), 5)
  assert_true(lines_without[0].contains("\"status\":200"))
  assert_true(lines_without[0].contains("\"mime\":\"text/html\""))
  assert_true(lines_without[1].contains("\"status\":200"))
  assert_true(lines_without[1].contains("\"mime\":\"application/json\""))
  assert_eq(lines_with[2], lines_without[2])
  assert_eq(lines_with[3], lines_without[3])
}

///|
test "reassemble_segments rejects missing final segment even without WARC-Payload-Digest" {
  // Construct a 3-segment resource with NO WARC-Payload-Digest, then drop segment 3
  let res = @codec.build_resource(
    record_id="<urn:uuid:drop-final-1>",
    date="2026-12-04T12:00:00Z",
    target_uri="https://example.org/stream.bin",
    content_type="application/octet-stream",
    b"AAAAAAAAAA_BBBBBBBBBB_CCCCCCCCCC",
  )
  let segs = match @pipeline.segment_record(res, max_segment_bytes=11) {
    Ok(s) => s
    Err(_) => fail("segment_record failed")
  }
  assert_eq(segs.length(), 3)
  // Strip WARC-Payload-Digest from origin and drop final segment 3 (carrying WARC-Segment-Total-Length)
  let origin_no_pd : @codec.WarcRecord = {
    ..segs[0],
    header: segs[0].header.without_field("WARC-Payload-Digest"),
  }
  let missing_final = [origin_no_pd, segs[1]]
  assert_true(
    @pipeline.reassemble_segments(missing_final)
    is Err(@pipeline.TotalLengthMismatch(_)),
  )
  // Also must fail when WARC-Payload-Digest IS present and final segment is dropped
  let missing_final_with_pd = [segs[0], segs[1]]
  assert_true(
    @pipeline.reassemble_segments(missing_final_with_pd)
    is Err(@pipeline.TotalLengthMismatch(_)),
  )
  // Origin segment carrying WARC-Segment-Total-Length must also be rejected
  let bad_origin_total : @codec.WarcRecord = {
    ..segs[0],
    header: segs[0].header.with_field("WARC-Segment-Total-Length", "32"),
  }
  assert_true(
    @pipeline.reassemble_segments([bad_origin_total, segs[1], segs[2]])
    is Err(@pipeline.TotalLengthMismatch(_)),
  )
  // Tampered continuation WARC-Block-Digest must be rejected even without WARC-Payload-Digest
  let tampered_seg1 : @codec.WarcRecord = {
    ..segs[1],
    payload: b"XXXXXXXXXXX",
  }
  assert_true(
    @pipeline.reassemble_segments([origin_no_pd, tampered_seg1, segs[2]])
    is Err(@pipeline.PayloadDigestMismatch(_)),
  )
}

///|
test "reassemble_segments handles HTTP request, non-HTTP DNS response, and adopts final WARC-Truncated" {
  // 1. Segmented HTTP POST request
  let post_raw = b"POST /upload HTTP/1.1\r\nHost: example.org\r\nContent-Length: 18\r\n\r\n0123456789abcdefgh"
  let req = @codec.build_request(
    record_id="<urn:uuid:seg-req-1>",
    date="2026-12-04T12:01:00Z",
    target_uri="https://example.org/upload",
    post_raw,
  )
  let req_segs = match @pipeline.segment_record(req, max_segment_bytes=30) {
    Ok(s) => s
    Err(_) => fail("segment_record(request) failed")
  }
  assert_true(req_segs.length() >= 3)
  assert_eq(
    req_segs[0].header.payload_digest(),
    Some(@digest.format_warc_digest_sha256(b"0123456789abcdefgh")),
  )
  let req_rebuilt = match @pipeline.reassemble_segments(req_segs) {
    Ok(r) => r
    Err(_) => fail("reassemble_segments(request) failed")
  }
  assert_eq(req_rebuilt.length(), 1)
  assert_eq(req_rebuilt[0].payload, post_raw)

  // 2. Segmented non-HTTP DNS response
  let dns_raw = b"20261204120101\nexample.org.\t300\tIN\tAAAA\t2606:2800:220:1:248:1893:25c8:1946\n"
  let dns_resp = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "response"),
      ("WARC-Record-ID", "<urn:uuid:seg-dns-1>"),
      ("WARC-Date", "2026-12-04T12:01:01Z"),
      ("WARC-Target-URI", "dns:example.org"),
      ("Content-Type", "text/dns"),
      ("Content-Length", dns_raw.length().to_string()),
    ],
    dns_raw,
  )
  let dns_segs = match
    @pipeline.segment_record(dns_resp, max_segment_bytes=28) {
    Ok(s) => s
    Err(_) => fail("segment_record(dns response) failed")
  }
  assert_true(dns_segs.length() >= 3)
  let dns_rebuilt = match @pipeline.reassemble_segments(dns_segs) {
    Ok(r) => r
    Err(_) => fail("reassemble_segments(dns response) failed")
  }
  assert_eq(dns_rebuilt[0].payload, dns_raw)

  // 3. Final continuation segment with WARC-Truncated: length adopted onto reassembled record
  let last_i = dns_segs.length() - 1
  let trunc_segs : Array[@codec.WarcRecord] = []
  for i in 0..<dns_segs.length() {
    if i == 0 {
      trunc_segs.push({
        ..dns_segs[0],
        header: dns_segs[0].header.with_field(
          "WARC-Payload-Digest",
          @digest.format_warc_digest_sha256(b"pre-truncation-full-dns"),
        ),
      })
    } else if i == last_i {
      trunc_segs.push({
        ..dns_segs[last_i],
        header: dns_segs[last_i].header.with_field("WARC-Truncated", "length"),
      })
    } else {
      trunc_segs.push(dns_segs[i])
    }
  }
  let trunc_rebuilt = match @pipeline.reassemble_segments(trunc_segs) {
    Ok(r) => r
    Err(_) => fail("reassemble_segments(truncated final segment) failed")
  }
  assert_eq(trunc_rebuilt[0].header.truncated(), Some("length"))
  assert_eq(trunc_rebuilt[0].payload, dns_raw)
}

///|
test "segment_record and reassemble_segments harden truncation placement, invalid inputs, unsupported algorithms, HEAD/revisit segments, and 1xx exports" {
  // 1. segment_record on WARC-Truncated record moves WARC-Truncated to final continuation ONLY
  let trunc_orig = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "resource"),
      ("WARC-Record-ID", "<urn:uuid:seg-trunc-src>"),
      ("WARC-Date", "2026-12-04T12:20:00Z"),
      ("WARC-Target-URI", "https://example.org/cut"),
      ("WARC-Truncated", "length"),
      (
        "WARC-Payload-Digest",
        @digest.format_warc_digest_sha256(b"full-before-cut"),
      ),
      ("Content-Length", "25"),
    ],
    b"0123456789abcdefghijklmno",
  )
  let t_segs = @pipeline.segment_record(trunc_orig, max_segment_bytes=10).unwrap()
  assert_eq(t_segs.length(), 3)
  assert_eq(t_segs[0].header.truncated(), None)
  assert_eq(t_segs[1].header.truncated(), None)
  assert_eq(t_segs[2].header.truncated(), Some("length"))
  let t_rebuilt = @pipeline.reassemble_segments(t_segs).unwrap()
  assert_eq(t_rebuilt[0].header.truncated(), Some("length"))
  assert_eq(t_rebuilt[0].payload, trunc_orig.payload)

  // 2. segment_record rejects continuation, pre-segmented origin, and non-<...> ID; does not fabricate digest on revisit
  assert_true(
    @pipeline.segment_record(t_segs[1], max_segment_bytes=4)
    is Err(@pipeline.OutOfOrderSegment(_)),
  )
  assert_true(
    @pipeline.segment_record(t_segs[0], max_segment_bytes=4)
    is Err(@pipeline.OutOfOrderSegment(_)),
  )
  let bad_id_rec = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "resource"),
      ("WARC-Record-ID", "urn:uuid:no-angles"),
      ("WARC-Date", "2026-12-04T12:20:01Z"),
      ("Content-Length", "12"),
    ],
    b"0123456789ab",
  )
  assert_true(
    @pipeline.segment_record(bad_id_rec, max_segment_bytes=5)
    is Err(@pipeline.MissingOriginRecord(_)),
  )
  let rev_no_pd = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "revisit"),
      ("WARC-Record-ID", "<urn:uuid:seg-rev-nopd>"),
      ("WARC-Date", "2026-12-04T12:20:02Z"),
      ("WARC-Target-URI", "https://example.org/rev"),
      (
        "WARC-Profile", "http://netpreserve.org/warc/1.1/revisit/server-not-modified",
      ),
      ("Content-Type", "application/http; msgtype=response"),
      ("Content-Length", "45"),
    ],
    b"HTTP/1.1 304 Not Modified\r\nETag: \"abc123\"\r\n\r\n",
  )
  let rev_segs = @pipeline.segment_record(rev_no_pd, max_segment_bytes=20).unwrap()
  assert_eq(rev_segs[0].header.payload_digest(), None)
  assert_true(@pipeline.reassemble_segments(rev_segs) is Ok(_))

  // 3. reassemble_segments rejects illegal WARC-Truncated on seg1 or mid seg, mismatched URI, and bad Content-Length
  let bad_s1_trunc : Array[@codec.WarcRecord] = [
    {
      ..t_segs[0],
      header: t_segs[0].header.with_field("WARC-Truncated", "length"),
    },
    t_segs[1],
    { ..t_segs[2], header: t_segs[2].header.without_field("WARC-Truncated"), },
  ]
  assert_true(
    @pipeline.reassemble_segments(bad_s1_trunc)
    is Err(@pipeline.OutOfOrderSegment(_)),
  )
  let bad_mid_trunc : Array[@codec.WarcRecord] = [
    t_segs[0],
    {
      ..t_segs[1],
      header: t_segs[1].header.with_field("WARC-Truncated", "disconnect"),
    },
    { ..t_segs[2], header: t_segs[2].header.without_field("WARC-Truncated"), },
  ]
  assert_true(
    @pipeline.reassemble_segments(bad_mid_trunc)
    is Err(@pipeline.OutOfOrderSegment(_)),
  )
  let bad_uri_segs : Array[@codec.WarcRecord] = [
    t_segs[0],
    {
      ..t_segs[1],
      header: t_segs[1].header.with_field(
        "WARC-Target-URI", "https://evil.example/diff",
      ),
    },
    t_segs[2],
  ]
  assert_true(
    @pipeline.reassemble_segments(bad_uri_segs)
    is Err(@pipeline.OutOfOrderSegment(_)),
  )

  // 4. reassemble_segments cryptographically verifies md5/sha384/sha512 digests and segmented HEAD chunked responses
  let s512_payload = b"0123456789abcdef"
  let sha512_val = "sha512:" + @digest.hex_encode(@digest.sha512(s512_payload))
  let s512_rec = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "resource"),
      ("WARC-Record-ID", "<urn:uuid:seg-sha512>"),
      ("WARC-Date", "2026-12-04T12:20:03Z"),
      ("WARC-Target-URI", "https://example.org/s512"),
      ("WARC-Payload-Digest", sha512_val),
      ("Content-Length", "16"),
    ],
    s512_payload,
  )
  let s512_segs = @pipeline.segment_record(s512_rec, max_segment_bytes=8).unwrap()
  assert_true(@pipeline.reassemble_segments(s512_segs) is Ok(_))

  let head_req_raw = b"HEAD /head HTTP/1.1\r\nHost: example.org\r\n\r\n"
  let head_req = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "request"),
      ("WARC-Record-ID", "<urn:uuid:seg-head-req>"),
      ("WARC-Date", "2026-12-04T12:20:04Z"),
      ("WARC-Target-URI", "https://example.org/head"),
      ("WARC-Concurrent-To", "<urn:uuid:seg-head-resp>"),
      ("Content-Type", "application/http; msgtype=request"),
      ("Content-Length", head_req_raw.length().to_string()),
    ],
    head_req_raw,
  )
  let head_chunk_raw = b"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n"
  let head_chunk_rec = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "response"),
      ("WARC-Record-ID", "<urn:uuid:seg-head-resp>"),
      ("WARC-Date", "2026-12-04T12:20:04Z"),
      ("WARC-Target-URI", "https://example.org/head"),
      ("WARC-Concurrent-To", "<urn:uuid:seg-head-req>"),
      ("Content-Type", "application/http; msgtype=response"),
      ("WARC-Payload-Digest", @digest.format_warc_digest_sha256(b"")),
      ("Content-Length", head_chunk_raw.length().to_string()),
    ],
    head_chunk_raw,
  )
  let head_segs = @pipeline.segment_record(head_chunk_rec, max_segment_bytes=20).unwrap()
  assert_true(
    @pipeline.reassemble_segments(head_segs)
    is Err(@pipeline.PayloadDigestMismatch(_)),
  )
  let head_with_req : Array[@codec.WarcRecord] = [head_req]
  for s in head_segs {
    head_with_req.push(s)
  }
  assert_true(@pipeline.reassemble_segments(head_with_req) is Ok(_))

  // 5. export_jsonl & export_cdx11 handle RFC 9110 100 Continue interim headers cleanly
  let interim_ok = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "response"),
      ("WARC-Record-ID", "<urn:uuid:exp-100-ok>"),
      ("WARC-Date", "2026-12-04T12:21:00Z"),
      ("WARC-Target-URI", "https://example.org/100ok"),
      ("Content-Type", "application/http; msgtype=response"),
      ("Content-Length", "84"),
    ],
    b"HTTP/1.1 100 Continue\r\n\r\nHTTP/1.1 200 OK\r\nContent-Type: text/plain\r\n\r\nfinal-body",
  )
  let interim_302 = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "response"),
      ("WARC-Record-ID", "<urn:uuid:exp-100-302>"),
      ("WARC-Date", "2026-12-04T12:21:01Z"),
      ("WARC-Target-URI", "https://example.org/100redir"),
      ("Content-Type", "application/http; msgtype=response"),
      ("Content-Length", "82"),
    ],
    b"HTTP/1.1 100 Continue\r\n\r\nHTTP/1.1 302 Found\r\nLocation: https://example.org/dest\r\n\r\n",
  )
  let jsonl = @pipeline.export_jsonl(
    [interim_ok],
    options=@pipeline.JsonlOptions::default(),
  )
  assert_true(jsonl.contains("\"status\":200"))
  assert_true(jsonl.contains("\"mime\":\"text/plain\""))
  assert_true(jsonl.contains("final-body"))
  let cdx11 = @pipeline.export_cdx11([interim_302], include_header=false)
  assert_true(cdx11.contains("302"))
  assert_true(cdx11.contains("https://example.org/dest"))
}

///|
test "reassemble_segments fails closed on unknown digest algorithms (sha999) and tampered md5/sha384/sha512, and normalizes RFC 3986 URIs" {
  let payload = b"0123456789abcdef"
  let base_rec = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "resource"),
      ("WARC-Record-ID", "<urn:uuid:sec-seg-1>"),
      ("WARC-Date", "2026-12-07T12:00:00Z"),
      ("WARC-Target-URI", "HTTPS://Example.ORG:443/a/b/../c?k=%7e1"),
      ("WARC-Payload-Digest", @digest.format_warc_digest_sha512(payload)),
      ("Content-Length", payload.length().to_string()),
    ],
    payload,
  )
  let segs = @pipeline.segment_record(base_rec, max_segment_bytes=8).unwrap()

  // 1. Unknown algorithm (sha999) on WARC-Block-Digest MUST fail closed (no silent bypass / sha256 laundering)
  let tampered_bd_segs = [
    {
      ..segs[0],
      header: segs[0].header.with_field("WARC-Block-Digest", "sha999:deadbeef"),
      payload: b"TAMPERED",
    },
    segs[1],
  ]
  assert_true(
    @pipeline.reassemble_segments(tampered_bd_segs)
    is Err(@pipeline.PayloadDigestMismatch(_)),
  )

  // 2. Unknown algorithm (sha999) on logical WARC-Payload-Digest MUST fail closed (resource & HTTP response)
  let unknown_pd_segs = [
    {
      ..segs[0],
      header: segs[0].header.with_field(
        "WARC-Payload-Digest", "sha999:deadbeef",
      ),
    },
    segs[1],
  ]
  assert_true(
    @pipeline.reassemble_segments(unknown_pd_segs)
    is Err(@pipeline.PayloadDigestMismatch(_)),
  )
  let http_raw = b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\n\r\nhello world!"
  let http_rec = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "response"),
      ("WARC-Record-ID", "<urn:uuid:sec-http-seg>"),
      ("WARC-Date", "2026-12-07T12:00:01Z"),
      ("WARC-Target-URI", "https://example.org/http"),
      ("Content-Type", "application/http; msgtype=response"),
      ("WARC-Payload-Digest", "sha999:deadbeef"),
      ("Content-Length", http_raw.length().to_string()),
    ],
    http_raw,
  )
  let http_segs = @pipeline.segment_record(http_rec, max_segment_bytes=20).unwrap()
  assert_true(
    @pipeline.reassemble_segments(http_segs)
    is Err(@pipeline.PayloadDigestMismatch(_)),
  )

  // 3. Tampered sha512/md5/sha384 payload digests are caught cryptographically
  let wrong_s512_segs = [
    {
      ..segs[0],
      header: segs[0].header.with_field(
        "WARC-Payload-Digest",
        @digest.format_warc_digest_sha512(b"different"),
      ),
    },
    segs[1],
  ]
  assert_true(
    @pipeline.reassemble_segments(wrong_s512_segs)
    is Err(@pipeline.PayloadDigestMismatch(_)),
  )

  // 4. Continuation with RFC 3986 equivalent WARC-Target-URI succeeds; scheme change fails
  let equiv_uri_segs = [
    segs[0],
    {
      ..segs[1],
      header: segs[1].header.with_field(
        "WARC-Target-URI", "https://example.org/a/c?k=~1",
      ),
    },
  ]
  assert_true(@pipeline.reassemble_segments(equiv_uri_segs) is Ok(_))

  let diff_scheme_segs = [
    segs[0],
    {
      ..segs[1],
      header: segs[1].header.with_field(
        "WARC-Target-URI", "http://example.org/a/c?k=~1",
      ),
    },
  ]
  assert_true(
    @pipeline.reassemble_segments(diff_scheme_segs)
    is Err(@pipeline.OutOfOrderSegment(_)),
  )
}

///|
test "Bee06: duplicate normal/segment IDs, truncated/revisit sha999, empty chunked 200 OK, and export_jsonl Content-Length + gzip" {
  // 1(a). Duplicate WARC-Record-ID between normal record and segmented origin or continuation (both orders)
  let base_payload = b"0123456789abcdefghij"
  let seg_src = @codec.build_resource(
    record_id="<urn:uuid:bee06-seg-orig>",
    date="2026-12-07T12:00:00Z",
    target_uri="https://example.org/seg",
    content_type="text/plain",
    base_payload,
  )
  let segs = @pipeline.segment_record(seg_src, max_segment_bytes=10).unwrap()
  assert_eq(segs.length(), 2)
  let cont_id = segs[1].header.record_id().unwrap()
  let norm_dup_orig = @codec.build_resource(
    record_id="<urn:uuid:bee06-seg-orig>",
    date="2026-12-07T12:00:01Z",
    target_uri="https://example.org/norm1",
    content_type="text/plain",
    b"normal",
  )
  let norm_dup_cont = @codec.build_resource(
    record_id=cont_id,
    date="2026-12-07T12:00:02Z",
    target_uri="https://example.org/norm2",
    content_type="text/plain",
    b"normal",
  )
  assert_true(
    @pipeline.reassemble_segments([norm_dup_orig, segs[0], segs[1]])
    is Err(@pipeline.OutOfOrderSegment(_)),
  )
  assert_true(
    @pipeline.reassemble_segments([segs[0], segs[1], norm_dup_orig])
    is Err(@pipeline.OutOfOrderSegment(_)),
  )
  assert_true(
    @pipeline.reassemble_segments([norm_dup_cont, segs[0], segs[1]])
    is Err(@pipeline.OutOfOrderSegment(_)),
  )
  assert_true(
    @pipeline.reassemble_segments([segs[0], segs[1], norm_dup_cont])
    is Err(@pipeline.OutOfOrderSegment(_)),
  )

  // 1(b). Truncated and revisit segments fail closed on unknown sha999 digest algorithm
  let trunc_rec = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "resource"),
      ("WARC-Record-ID", "<urn:uuid:bee06-trunc-sha999>"),
      ("WARC-Date", "2026-12-07T12:01:00Z"),
      ("WARC-Target-URI", "https://example.org/trunc"),
      ("WARC-Truncated", "length"),
      ("WARC-Payload-Digest", "sha999:deadbeef"),
      ("Content-Length", "16"),
    ],
    b"0123456789abcdef",
  )
  let trunc_segs = @pipeline.segment_record(trunc_rec, max_segment_bytes=8).unwrap()
  assert_true(
    @pipeline.reassemble_segments(trunc_segs)
    is Err(@pipeline.PayloadDigestMismatch(_)),
  )
  let rev_rec = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "revisit"),
      ("WARC-Record-ID", "<urn:uuid:bee06-rev-sha999>"),
      ("WARC-Date", "2026-12-07T12:01:01Z"),
      ("WARC-Target-URI", "https://example.org/rev"),
      (
        "WARC-Profile", "http://netpreserve.org/warc/1.1/revisit/identical-payload-digest",
      ),
      ("WARC-Payload-Digest", "sha999:deadbeef"),
      ("Content-Type", "application/http; msgtype=response"),
      ("Content-Length", "45"),
    ],
    b"HTTP/1.1 304 Not Modified\r\nETag: \"abc123\"\r\n\r\n",
  )
  let rev_segs = @pipeline.segment_record(rev_rec, max_segment_bytes=20).unwrap()
  assert_true(
    @pipeline.reassemble_segments(rev_segs)
    is Err(@pipeline.PayloadDigestMismatch(_)),
  )

  // 1(c). Empty chunked 200 OK without concurrent HEAD/CONNECT fails closed; CONNECT 200 & 304 pass
  let empty_200_raw = b"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n"
  let empty_200 = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "response"),
      ("WARC-Record-ID", "<urn:uuid:bee06-empty-200>"),
      ("WARC-Date", "2026-12-07T12:02:00Z"),
      ("WARC-Target-URI", "https://example.org/empty200"),
      ("Content-Type", "application/http; msgtype=response"),
      ("WARC-Payload-Digest", @digest.format_warc_digest_sha256(b"")),
      ("Content-Length", empty_200_raw.length().to_string()),
    ],
    empty_200_raw,
  )
  let empty_200_segs = @pipeline.segment_record(empty_200, max_segment_bytes=20).unwrap()
  assert_true(
    @pipeline.reassemble_segments(empty_200_segs)
    is Err(@pipeline.PayloadDigestMismatch(_)),
  )
  let conn_req_raw = b"CONNECT example.org:443 HTTP/1.1\r\nHost: example.org:443\r\n\r\n"
  let conn_req = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "request"),
      ("WARC-Record-ID", "<urn:uuid:bee06-conn-req>"),
      ("WARC-Date", "2026-12-07T12:02:01Z"),
      ("WARC-Target-URI", "https://example.org:443/"),
      ("WARC-Concurrent-To", "<urn:uuid:bee06-empty-200>"),
      ("Content-Type", "application/http; msgtype=request"),
      ("Content-Length", conn_req_raw.length().to_string()),
    ],
    conn_req_raw,
  )
  let conn_stream : Array[@codec.WarcRecord] = [conn_req]
  for s in empty_200_segs {
    conn_stream.push(s)
  }
  assert_true(@pipeline.reassemble_segments(conn_stream) is Ok(_))

  let empty_304_raw = b"HTTP/1.1 304 Not Modified\r\nTransfer-Encoding: chunked\r\n\r\n"
  let empty_304 = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "response"),
      ("WARC-Record-ID", "<urn:uuid:bee06-empty-304>"),
      ("WARC-Date", "2026-12-07T12:02:02Z"),
      ("WARC-Target-URI", "https://example.org/304"),
      ("Content-Type", "application/http; msgtype=response"),
      ("WARC-Payload-Digest", @digest.format_warc_digest_sha256(b"")),
      ("Content-Length", empty_304_raw.length().to_string()),
    ],
    empty_304_raw,
  )
  let empty_304_segs = @pipeline.segment_record(empty_304, max_segment_bytes=20).unwrap()
  assert_true(@pipeline.reassemble_segments(empty_304_segs) is Ok(_))

  // 2. export_jsonl respects Content-Length framing and decompresses single-layer gzip HTML boundedly
  let fixed_cl_resp = @codec.build_response(
    record_id="<urn:uuid:bee06-cl-leak>",
    date="2026-12-07T12:03:00Z",
    target_uri="https://example.org/cl",
    b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 5\r\n\r\nHelloLEAKED_TRAILER",
  )
  let gz_html = @gzip.compress(
    b"<html><body><h1>Common Crawl</h1><p>Gzipped HTML</p></body></html>",
    level=6,
  )
  let gz_cl_http = b"HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Encoding: gzip\r\nContent-Length: " +
    @utf8.encode(gz_html.length().to_string()) +
    b"\r\n\r\n" +
    gz_html +
    b"TRAILING"
  let gz_cl_resp = @codec.build_response(
    record_id="<urn:uuid:bee06-gz-cl>",
    date="2026-12-07T12:03:01Z",
    target_uri="https://example.org/cc.html",
    gz_cl_http,
  )
  let gz_double = @gzip.compress(gz_html[:], level=6)
  let gz_double_resp = @codec.build_response(
    record_id="<urn:uuid:bee06-gz-double>",
    date="2026-12-07T12:03:02Z",
    target_uri="https://example.org/double.html",
    b"HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Encoding: gzip, gzip\r\n\r\n" +
    gz_double,
  )
  let gz_corrupt_resp = @codec.build_response(
    record_id="<urn:uuid:bee06-gz-corrupt>",
    date="2026-12-07T12:03:03Z",
    target_uri="https://example.org/corrupt.html",
    b"HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Encoding: gzip\r\n\r\n\x1f\x8b\x08\x00badgzip",
  )
  let gz_chunked_http = b"HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Encoding: gzip\r\nTransfer-Encoding: chunked\r\n\r\n" +
    @utf8.encode(gz_html.length().to_string(radix=16)) +
    b"\r\n" +
    gz_html +
    b"\r\n0\r\n\r\n"
  let gz_chunked_resp = @codec.build_response(
    record_id="<urn:uuid:bee06-gz-chunked>",
    date="2026-12-07T12:03:04Z",
    target_uri="https://example.org/cc-chunked.html",
    gz_chunked_http,
  )
  let jsonl_out = @pipeline.export_jsonl([
    fixed_cl_resp, gz_cl_resp, gz_double_resp, gz_corrupt_resp, gz_chunked_resp,
  ])
  let jlines : Array[String] = []
  for lv in jsonl_out.split("\n") {
    jlines.push(lv.to_owned())
  }
  assert_eq(jlines.length(), 5)
  assert_true(jlines[0].contains("\"text\":\"Hello\""))
  assert_false(jlines[0].contains("LEAKED_TRAILER"))
  assert_true(
    jlines[1].contains(
      "\"text\":\"<html><body><h1>Common Crawl</h1><p>Gzipped HTML</p></body></html>\"",
    ),
  )
  assert_false(jlines[2].contains("\"text\":"))
  assert_false(jlines[3].contains("\"text\":"))
  assert_true(
    jlines[4].contains(
      "\"text\":\"<html><body><h1>Common Crawl</h1><p>Gzipped HTML</p></body></html>\"",
    ),
  )
}

///|
test "export_jsonl fails closed on unsupported Content-Encoding and boundedly prefix-decodes >16 MiB gzip and oversized UTF-8" {
  // (a) Unsupported or stacked Content-Encoding never leaks ASCII/UTF-8 wire bytes into "text"
  let br_empty = @codec.build_response(
    record_id="<urn:uuid:a08-br-empty>",
    date="2026-12-07T13:00:00Z",
    target_uri="https://example.org/br-empty",
    b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Encoding: br\r\n\r\n\x06",
  )
  let br_ascii = @codec.build_response(
    record_id="<urn:uuid:a08-br-ascii>",
    date="2026-12-07T13:00:01Z",
    target_uri="https://example.org/br-ascii",
    b"HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Encoding: br\r\n\r\nASCII_BROTLI",
  )
  let deflate_empty = @codec.build_response(
    record_id="<urn:uuid:a08-deflate>",
    date="2026-12-07T13:00:02Z",
    target_uri="https://example.org/deflate",
    b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Encoding: deflate\r\n\r\n\x03\x00",
  )
  let zstd_ascii = @codec.build_response(
    record_id="<urn:uuid:a08-zstd>",
    date="2026-12-07T13:00:03Z",
    target_uri="https://example.org/zstd",
    b"HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Encoding: zstd\r\n\r\nRAW_ZSTD_ASCII",
  )
  let stacked_gz_ascii = @codec.build_response(
    record_id="<urn:uuid:a08-stacked>",
    date="2026-12-07T13:00:04Z",
    target_uri="https://example.org/stacked",
    b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Encoding: gzip, gzip\r\n\r\nRAW_STACKED",
  )
  let dup_ce_hdr = @codec.build_response(
    record_id="<urn:uuid:a08-dup-ce>",
    date="2026-12-07T13:00:05Z",
    target_uri="https://example.org/dup-ce",
    b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Encoding: gzip\r\nContent-Encoding: gzip\r\n\r\nRAW_DUP_CE",
  )

  // (b) identity and x-gzip emit decoded "text"
  let id_resp = @codec.build_response(
    record_id="<urn:uuid:a08-identity>",
    date="2026-12-07T13:00:06Z",
    target_uri="https://example.org/identity",
    b"HTTP/1.1 200 OK\r\nContent-Type: text/plain; charset=utf-8\r\nContent-Encoding: identity\r\n\r\nIdentityText",
  )
  let xgz_body = @gzip.compress(b"XGzipText", level=6)
  let xgz_resp = @codec.build_response(
    record_id="<urn:uuid:a08-xgzip>",
    date="2026-12-07T13:00:07Z",
    target_uri="https://example.org/xgzip",
    b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Encoding: x-gzip\r\n\r\n" +
    xgz_body,
  )

  let out_enc = @pipeline.export_jsonl([
    br_empty, br_ascii, deflate_empty, zstd_ascii, stacked_gz_ascii, dup_ce_hdr,
    id_resp, xgz_resp,
  ])
  let enc_lines : Array[String] = []
  for lv in out_enc.split("\n") {
    enc_lines.push(lv.to_owned())
  }
  assert_eq(enc_lines.length(), 8)
  for i in 0..<6 {
    assert_false(enc_lines[i].contains("\"text\":"))
  }
  assert_true(enc_lines[6].contains("\"text\":\"IdentityText\""))
  assert_true(enc_lines[7].contains("\"text\":\"XGzipText\""))

  // (c) >16 MiB uncompressed gzipped UTF-8/CJK HTML succeeds boundedly with exact max_body_chars prefix
  // Build a 256 KiB CJK/HTML member and repeat 66x (> 16.5 MiB total uncompressed, ~25 KiB compressed)
  let prefix_str = "a中中中中中中中文结尾HTML"
  let chunk_sb = StringBuilder()
  chunk_sb.write_string(prefix_str)
  for _ in 0..<87380 {
    chunk_sb.write_string("中")
  }
  let cjk_member = @gzip.compress(
    @utf8.encode(chunk_sb.to_string())[:],
    level=1,
  )
  let huge_gz_buf = @buffer.Buffer(capacity=cjk_member.length() * 66)
  for _ in 0..<66 {
    huge_gz_buf.write_bytesview(cjk_member[:])
  }
  let huge_gz_bytes = huge_gz_buf.to_bytes()
  let huge_gz_resp = @codec.build_response(
    record_id="<urn:uuid:a08-huge-gz>",
    date="2026-12-07T13:00:08Z",
    target_uri="https://example.org/huge-cjk.html",
    b"HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Encoding: gzip\r\n\r\n" +
    huge_gz_bytes,
  )
  // max_body_chars = 5 => max_bytes = 24; byte 22..24 is 3-byte '文' straddling byte 24!
  let huge_small = @pipeline.export_jsonl([huge_gz_resp], options={
    include_body_text: true,
    max_body_chars: 5,
  })
  assert_true(huge_small.contains("\"text\":\"a中中中中\""))
  // Also succeeds with default 4096-char budget (16,388-byte streaming cap, never hits 16 MiB limit)
  let huge_default = @pipeline.export_jsonl([huge_gz_resp])
  assert_true(
    huge_default.contains("\"text\":\"a中中中中中中中文结尾HTML中"),
  )

  // (d) Oversized uncompressed non-chunked UTF-8 straddling max_body_chars * 4 + 4 aligns cleanly,
  //     while short body with incomplete/invalid UTF-8 at true EOF still omits "text"
  let plain_big_body = @utf8.encode(
    "a中中中中中中中文更多文本内容测试截断边界",
  )
  let plain_big_resp = @codec.build_response(
    record_id="<urn:uuid:a08-plain-straddle>",
    date="2026-12-07T13:00:09Z",
    target_uri="https://example.org/straddle",
    b"HTTP/1.1 200 OK\r\nContent-Type: text/plain; charset=utf-8\r\nContent-Length: " +
    @utf8.encode(plain_big_body.length().to_string()) +
    b"\r\n\r\n" +
    plain_big_body,
  )
  let short_bad_eof = @codec.build_response(
    record_id="<urn:uuid:a08-bad-eof>",
    date="2026-12-07T13:00:10Z",
    target_uri="https://example.org/bad-eof",
    b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\n\r\nHi\xe4\xb8",
  )
  let overlong_lead_at_cut = @codec.build_response(
    record_id="<urn:uuid:a08-overlong-cut>",
    date="2026-12-07T13:00:11Z",
    target_uri="https://example.org/overlong-cut",
    b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\n\r\n01234567890123456789012\xc0tail-exceeds-24",
  )
  let non_resp_straddle = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "resource"),
      ("WARC-Record-ID", "<urn:uuid:a08-res-straddle>"),
      ("WARC-Date", "2026-12-07T13:00:12Z"),
      ("WARC-Target-URI", "https://example.org/res.txt"),
      ("Content-Type", "text/plain; charset=utf-8"),
      ("Content-Length", plain_big_body.length().to_string()),
    ],
    plain_big_body,
  )
  let out_utf8 = @pipeline.export_jsonl(
    [plain_big_resp, short_bad_eof, overlong_lead_at_cut, non_resp_straddle],
    options={ include_body_text: true, max_body_chars: 5, },
  )
  let utf8_lines : Array[String] = []
  for lv in out_utf8.split("\n") {
    utf8_lines.push(lv.to_owned())
  }
  assert_eq(utf8_lines.length(), 4)
  assert_true(utf8_lines[0].contains("\"text\":\"a中中中中\""))
  assert_false(utf8_lines[1].contains("\"text\":"))
  assert_false(utf8_lines[2].contains("\"text\":"))
  assert_true(utf8_lines[3].contains("\"text\":\"a中中中中\""))

  // Verify large max_body_chars (Int32 max) does not overflow byte budget
  let max_i32_out = @pipeline.export_jsonl([id_resp], options={
    include_body_text: true,
    max_body_chars: 2147483647,
  })
  assert_true(max_i32_out.contains("\"text\":\"IdentityText\""))

  // (e) Exact-budget EOF boundary guards (max_body_chars=5 => max_bytes=24):
  //     1) Content-Length == 24 ending with incomplete UTF-8 + trailing bytes still omits "text"
  //     2) Gzipped 24-byte body ending with incomplete UTF-8 at true EOF still omits "text"
  //     3) Empty-member gzip bomb (>64 consecutive empty members) is rejected boundedly
  let exact_cl_bad_eof = @codec.build_response(
    record_id="<urn:uuid:a08-exact-cl-bad-eof>",
    date="2026-12-07T13:00:13Z",
    target_uri="https://example.org/exact-cl-bad",
    b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 24\r\n\r\n0123456789012345678901\xe4\xb8TRAILING_GARBAGE",
  )
  let exact_gz_bad_body = @gzip.compress(
    b"0123456789012345678901\xe4\xb8",
    level=6,
  )
  let exact_gz_bad_eof = @codec.build_response(
    record_id="<urn:uuid:a08-exact-gz-bad-eof>",
    date="2026-12-07T13:00:14Z",
    target_uri="https://example.org/exact-gz-bad",
    b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Encoding: gzip\r\n\r\n" +
    exact_gz_bad_body,
  )
  let empty_gz_member = @gzip.compress(b"", level=1)
  let empty_bomb_buf = @buffer.Buffer(capacity=empty_gz_member.length() * 80)
  for _ in 0..<80 {
    empty_bomb_buf.write_bytesview(empty_gz_member[:])
  }
  let empty_gz_bomb = @codec.build_response(
    record_id="<urn:uuid:a08-empty-gz-bomb>",
    date="2026-12-07T13:00:15Z",
    target_uri="https://example.org/empty-gz-bomb",
    b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Encoding: gzip\r\n\r\n" +
    empty_bomb_buf.to_bytes(),
  )
  let out_exact = @pipeline.export_jsonl(
    [exact_cl_bad_eof, exact_gz_bad_eof, empty_gz_bomb],
    options={ include_body_text: true, max_body_chars: 5, },
  )
  let exact_lines : Array[String] = []
  for lv in out_exact.split("\n") {
    exact_lines.push(lv.to_owned())
  }
  assert_eq(exact_lines.length(), 3)
  assert_false(exact_lines[0].contains("\"text\":"))
  assert_false(exact_lines[1].contains("\"text\":"))
  assert_false(exact_lines[2].contains("\"text\":"))
}

///|
test "export_cdx11 escapes all C0 control characters and DEL in URL and filename" {
  let resp = @codec.build_response(
    record_id="<urn:uuid:cdx11-ctrl>",
    date="2026-12-24T00:00:00Z",
    target_uri="https://example.org/a\u0001b\u007fc\td",
    b"HTTP/1.1 302 Found\r\nLocation: https://example.org/loc\tx y\r\nContent-Length: 0\r\n\r\n",
  )
  let cdx = @pipeline.export_cdx11(
    [resp],
    filename="f\u0001\u007f.warc",
    include_header=false,
  )
  assert_false(cdx.contains("\u0001"))
  assert_false(cdx.contains("\u007f"))
  assert_false(cdx.contains("\t"))
  assert_true(cdx.contains("%01"))
  assert_true(cdx.contains("%7F"))
  assert_true(cdx.contains("%09"))
  assert_true(cdx.contains("f%01%7F.warc"))
  let cols : Array[String] = []
  for c in cdx.split(" ") {
    cols.push(c.to_owned())
  }
  assert_eq(cols.length(), 11)
  assert_eq(cols[2], "https://example.org/a%01b%7Fc%09d")
  assert_eq(cols[6], "https://example.org/loc%09x%20y")
  assert_eq(cols[10], "f%01%7F.warc")
}

///|
test "export_cdx11 strips digest algorithm prefix for CDX-11 compatibility" {
  let recs = make_pipeline_fixture()
  let expected = @cdxj.CdxjIndex::build(recs, filename="pipe.warc").entries()
  let cdx = @pipeline.export_cdx11(recs, filename="pipe.warc")
  let lines : Array[String] = []
  for lv in cdx.split("\n") {
    lines.push(lv.to_owned())
  }
  assert_eq(lines.length(), expected.length() + 1)
  let mut saw_digest = false
  for i in 0..<expected.length() {
    let cols : Array[String] = []
    for c in lines[i + 1].split(" ") {
      cols.push(c.to_owned())
    }
    assert_eq(cols.length(), 11)
    match expected[i].digest {
      Some(d) => {
        saw_digest = true
        let stripped = match d.rev_split_once(":") {
          Some((_, hex)) => hex.to_owned()
          None => d
        }
        assert_eq(cols[5], stripped)
        assert_false(cols[5].contains(":"))
      }
      None => assert_eq(cols[5], "-")
    }
  }
  assert_true(saw_digest)
}
