///|
test "cdxj indexes response and revisit records and skips warcinfo/request/metadata" {
  let wi = @codec.build_warcinfo(
    record_id="<urn:uuid:wi>",
    date="2026-11-25T10:00:00Z",
    b"software: moon-warc\r\n",
  )
  let req = @codec.build_request(
    record_id="<urn:uuid:req>",
    date="2026-11-25T10:00:01Z",
    target_uri="https://example.org/b",
    b"GET /b HTTP/1.1\r\nHost: example.org\r\n\r\n",
  )
  let r1 = @codec.build_response(
    record_id="<urn:uuid:r1>",
    date="2026-11-25T10:00:02Z",
    target_uri="https://docs.example.org:443/z?b=2&a=1#frag",
    b"HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\n\r\n<h1>Hi</h1>",
  )
  let r2 = @codec.build_response(
    record_id="<urn:uuid:r2>",
    date="2026-11-25T10:00:01Z",
    target_uri="https://example.org/a",
    b"HTTP/1.1 200 OK\r\nContent-Type: application/json\r\n\r\n{}",
  )
  let rev = @codec.build_revisit(
    record_id="<urn:uuid:rev>",
    date="2026-11-25T10:10:00Z",
    target_uri="https://example.org/a",
    profile="http://netpreserve.org/warc/1.1/revisit/identical-payload-digest",
    payload_digest="sha256:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA",
    refers_to="<urn:uuid:r2>",
  )
  let wire = @codec.encode_all([wi, req, r1, r2, rev])
  let parsed = match @codec.parse_all(wire) {
    Ok(p) => p
    Err(_) => fail("parse_all failed")
  }
  let index = @cdxj.CdxjIndex::build(parsed, filename="test.warc")
  let entries = index.entries()
  assert_eq(entries.length(), 3)
  // Sorted lexicographically: "org,example)/a" before "org,example,docs)/z?a=1&b=2"
  assert_eq(entries[0].surt, "org,example)/a")
  assert_eq(entries[0].timestamp, "20261125100001")
  assert_eq(entries[0].status, Some(200))
  assert_eq(entries[0].mime, Some("application/json"))
  assert_eq(entries[1].surt, "org,example)/a")
  assert_eq(entries[1].warc_type, "revisit")
  assert_eq(entries[2].surt, "org,example,docs)/z?a=1&b=2")
}

///|
test "cdxj format_line and parse_line round-trip with JSON escaping" {
  let entry : @cdxj.CdxjEntry = {
    surt: "org,example)/path",
    timestamp: "20261125100001",
    url: "https://example.org/path?q=\"hello\\world\"",
    mime: Some("text/plain"),
    status: Some(200),
    digest: Some("sha256:ABC123"),
    length: 512L,
    offset: 1024L,
    filename: "crawl-\"01\".warc",
    warc_type: "response",
  }
  let line = @cdxj.format_line(entry)
  assert_eq(@cdxj.parse_line(line), Ok(entry))
}

///|
test "cdxj binary search lookup_exact, lookup_prefix, and lookup_closest" {
  let r1 = @codec.build_response(
    record_id="<urn:uuid:1>",
    date="2026-11-25T10:00:00Z",
    target_uri="https://example.org/item",
    b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\n\r\nv1",
  )
  let r2 = @codec.build_response(
    record_id="<urn:uuid:2>",
    date="2026-11-25T12:00:00Z",
    target_uri="https://example.org/item",
    b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\n\r\nv2",
  )
  let r3 = @codec.build_resource(
    record_id="<urn:uuid:3>",
    date="2026-11-25T11:00:00Z",
    target_uri="https://sub.example.org/asset.png",
    content_type="image/png",
    b"\x89PNG",
  )
  let parsed = match @codec.parse_all(@codec.encode_all([r1, r2, r3])) {
    Ok(p) => p
    Err(_) => fail("parse failed")
  }
  let idx = @cdxj.CdxjIndex::build(parsed, filename="demo.warc")
  assert_eq(idx.lookup_exact("https://example.org:443/item#top").length(), 2)
  assert_eq(idx.lookup_prefix("org,example").length(), 3)
  assert_eq(idx.lookup_prefix("org,example,sub)").length(), 1)
  match idx.lookup_closest("https://example.org/item", "20261125115000") {
    Some(hit) => assert_eq(hit.timestamp, "20261125120000")
    None => fail("expected closest hit")
  }
  assert_eq(
    idx.lookup_closest("https://missing.invalid/", "20261125120000"),
    None,
  )
}

///|
test "cdxj parse_line rejects malformed input" {
  assert_true(@cdxj.parse_line("only_one_token") is Err(_))
  assert_true(
    @cdxj.parse_line(
      "org,example)/ {\"url\": \"https://example.org/\", \"length\": 1, \"offset\": 0}",
    )
    is Err(_),
  )
  assert_true(@cdxj.parse_line("surt ts {bad-json") is Err(_))
  assert_true(@cdxj.parse_line("surt ts {\"mime\":\"text/html\"}") is Err(_))
}

///|
test "cdxj format_all round-trip, numeric JSON fields, and conversion indexing" {
  let conv = @codec.build_conversion(
    record_id="<urn:uuid:conv-1>",
    date="2026-11-25T10:15:00Z",
    target_uri="https://example.org/doc.pdf",
    content_type="text/plain",
    refers_to="<urn:uuid:orig-doc>",
    b"Extracted text",
  )
  let parsed = match @codec.parse_all(@codec.encode_all([conv])) {
    Ok(p) => p
    Err(_) => fail("parse failed")
  }
  let idx = @cdxj.CdxjIndex::build(parsed, filename="conv.warc")
  let idx_entries = idx.entries()
  assert_eq(idx_entries.length(), 1)
  assert_eq(idx_entries[0].warc_type, "conversion")
  assert_eq(idx_entries[0].mime, Some("text/plain"))
  let rendered = idx.format_all()
  match @cdxj.parse_line(rendered) {
    Ok(e) => assert_eq(e, idx_entries[0])
    Err(_) => fail("format_all line failed parse_line")
  }
  let numeric_line = "org,example)/n 20261125101500 {\"url\":\"https://example.org/n\",\"status\":200,\"length\":64,\"offset\":128}"
  match @cdxj.parse_line(numeric_line) {
    Ok(e) => {
      assert_eq(e.status, Some(200))
      assert_eq(e.length, 64L)
      assert_eq(e.offset, 128L)
      assert_eq(e.warc_type, "response")
    }
    Err(_) => fail("numeric JSON fields failed")
  }
  let empty = @cdxj.CdxjIndex::build([])
  assert_eq(empty.format_all(), "")
  assert_eq(empty.lookup_exact("https://example.org/"), [])
  assert_eq(empty.lookup_prefix("org,example"), [])
}

///|
test "cdxj lookup_closest uses epoch seconds across midnight and month-end boundaries" {
  let midnight_entries : Array[@cdxj.CdxjEntry] = [
    {
      surt: "org,example)/boundary",
      timestamp: "20261126000001",
      url: "https://example.org/boundary",
      mime: Some("text/html"),
      status: Some(200),
      digest: None,
      length: 100L,
      offset: 200L,
      filename: "b.warc",
      warc_type: "response",
    },
    {
      surt: "org,example)/boundary",
      timestamp: "20261125235000",
      url: "https://example.org/boundary",
      mime: Some("text/html"),
      status: Some(200),
      digest: None,
      length: 100L,
      offset: 0L,
      filename: "b.warc",
      warc_type: "response",
    },
  ]
  let idx = @cdxj.CdxjIndex::from_entries(midnight_entries)
  let m_entries = idx.entries()
  assert_eq(m_entries[0].timestamp, "20261125235000")
  assert_eq(m_entries[1].timestamp, "20261126000001")
  // Mutating returned array does not corrupt internal sorted state
  m_entries.rev_in_place()
  assert_eq(idx.get(0).map(e => e.timestamp), Some("20261125235000"))
  match idx.lookup_closest("https://example.org/boundary", "20261125235959") {
    Some(hit) => assert_eq(hit.timestamp, "20261126000001")
    None => fail("expected cross-midnight hit")
  }
  let month_idx = @cdxj.CdxjIndex::from_entries([
    {
      surt: "org,example)/month",
      timestamp: "20260228235000",
      url: "https://example.org/month",
      mime: None,
      status: Some(200),
      digest: None,
      length: 10L,
      offset: 0L,
      filename: "m.warc",
      warc_type: "response",
    },
    {
      surt: "org,example)/month",
      timestamp: "20260301000001",
      url: "https://example.org/month",
      mime: None,
      status: Some(200),
      digest: None,
      length: 10L,
      offset: 50L,
      filename: "m.warc",
      warc_type: "response",
    },
  ])
  match
    month_idx.lookup_closest("https://example.org/month", "20260228235959") {
    Some(hit) => assert_eq(hit.timestamp, "20260301000001")
    None => fail("expected cross-month hit")
  }
}

///|
test "cdxj supports Int64 offsets > 2GiB, rejects negative/float JSON numbers, and round-trips whitespace URLs" {
  let big_entry : @cdxj.CdxjEntry = {
    surt: "org,example)/hello%20world?q=1",
    timestamp: "20261126010000",
    url: "https://example.org/hello world?q=1",
    mime: Some("text/html"),
    status: Some(200),
    digest: Some("sha256:ABC"),
    length: 4096L,
    offset: 5000000000L,
    filename: "big.warc.gz",
    warc_type: "response",
  }
  let big_line = @cdxj.format_line(big_entry)
  assert_eq(@cdxj.parse_line(big_line), Ok(big_entry))
  assert_true(
    @cdxj.parse_line(
      "org,example)/x 20261126010000 {\"url\":\"https://example.org/x\",\"length\":10,\"offset\":-5}",
    )
    is Err(@cdxj.InvalidJsonBlock(_)),
  )
  assert_true(
    @cdxj.parse_line(
      "org,example)/x 20261126010000 {\"url\":\"https://example.org/x\",\"length\":1.5,\"offset\":0}",
    )
    is Err(@cdxj.InvalidJsonBlock(_)),
  )
  assert_true(
    @cdxj.parse_line(
      "org,example)/x 20261126010000 {\"url\":\"https://example.org/x\",\"status\":-1,\"length\":10,\"offset\":0}",
    )
    is Err(@cdxj.InvalidJsonBlock(_)),
  )
  assert_true(
    @cdxj.parse_line(
      "org,example)/ov 20261125101500 {\"url\":\"https://example.org/ov\",\"length\":\"99999999999999999999\",\"offset\":0}",
    )
    is Err(@cdxj.InvalidJsonBlock(_)),
  )
}

///|
test "cdxj tie-breaking is deterministic when records share surt, timestamp, and offset" {
  let e_resp : @cdxj.CdxjEntry = {
    surt: "org,example)/x",
    timestamp: "20261126010000",
    url: "https://example.org/x",
    mime: Some("text/html"),
    status: Some(200),
    digest: Some("sha256:bbbb"),
    length: 512L,
    offset: 0L,
    filename: "single-member.warc.gz",
    warc_type: "response",
  }
  let e_res : @cdxj.CdxjEntry = {
    surt: "org,example)/x",
    timestamp: "20261126010000",
    url: "https://example.org/x",
    mime: Some("text/plain"),
    status: None,
    digest: Some("sha256:aaaa"),
    length: 512L,
    offset: 0L,
    filename: "single-member.warc.gz",
    warc_type: "resource",
  }
  let forward = @cdxj.CdxjIndex::from_entries([e_resp, e_res])
  let reverse = @cdxj.CdxjIndex::from_entries([e_res, e_resp])
  assert_eq(forward, reverse)
  assert_eq(forward.get(0).unwrap().warc_type, "resource")
  assert_eq(forward.get(1).unwrap().warc_type, "response")
  assert_false(forward.is_empty())
  assert_eq(forward.get(-1), None)
  assert_eq(forward.get(99), None)
  assert_true(@cdxj.CdxjIndex::from_entries([]).is_empty())
  assert_true(
    @cdxj.parse_line(
      "org,example)/null 20261126010000 {\"url\":\"https://example.org/null\",\"status\":null,\"length\":10,\"offset\":0}",
    )
    is Ok(_),
  )
  assert_true(
    @cdxj.parse_line(
      "org,example)/badstatus 20261126010000 {\"url\":\"https://example.org/badstatus\",\"status\":9999999999999999,\"length\":10,\"offset\":0}",
    )
    is Err(@cdxj.InvalidJsonBlock(_)),
  )
  assert_eq(forward.lookup_exact("://invalid"), [])
  assert_eq(
    forward.lookup_closest("https://example.org/x", "20269999999999"),
    forward.get(0),
  )
  assert_eq(
    forward.lookup_closest("https://example.org/missing", "20261126010000"),
    None,
  )
  let e_url_a = {
    ..e_res,
    url: "https://example.org/a",
    digest: Some("sha256:cccc"),
  }
  let e_url_b = {
    ..e_res,
    url: "https://example.org/b",
    digest: Some("sha256:aaaa"),
  }
  let tie = @cdxj.CdxjIndex::from_entries([e_url_b, e_url_a])
  assert_eq(tie.get(0).unwrap().url, "https://example.org/a")
}

///|
test "cdxj indexes WARC/1.0 angle-bracketed target URI and preserves warc/revisit MIME with HTTP headers" {
  let wget_rec = @codec.make_record(
    @header.Warc1_0,
    [
      ("WARC-Type", "response"),
      ("WARC-Record-ID", "<urn:uuid:wget-cdxj>"),
      ("WARC-Date", "2026-12-04T10:00:00Z"),
      ("WARC-Target-URI", "<http://example.org/index.html>"),
      ("Content-Type", "application/http;msgtype=response"),
      ("Content-Length", "46"),
    ],
    b"HTTP/1.1 200 OK\r\nContent-Type: text/html\r\n\r\nhi",
  )
  let rev_with_http = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "revisit"),
      ("WARC-Record-ID", "<urn:uuid:rev-http-cdxj>"),
      ("WARC-Date", "2026-12-04T11:00:00Z"),
      ("WARC-Target-URI", "http://example.org/index.html"),
      (
        "WARC-Profile", "http://netpreserve.org/warc/1.1/revisit/identical-payload-digest",
      ),
      (
        "WARC-Payload-Digest", "sha256:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA",
      ),
      ("Content-Type", "application/http; msgtype=response"),
      ("Content-Length", "44"),
    ],
    b"HTTP/1.1 200 OK\r\nContent-Type: text/html\r\n\r\n",
  )
  let idx = @cdxj.CdxjIndex::build(
    [wget_rec, rev_with_http],
    filename="wget.warc",
  )
  assert_eq(idx.length(), 2)
  assert_eq(idx.get(0).unwrap().surt, "org,example)/index.html")
  assert_eq(idx.get(0).unwrap().mime, Some("text/html"))
  assert_eq(idx.get(1).unwrap().warc_type, "revisit")
  assert_eq(idx.get(1).unwrap().mime, Some("warc/revisit"))
  assert_eq(idx.get(1).unwrap().status, Some(200))

  // cdxj-indexer omits "warc-type" and signals revisits via "mime": "warc/revisit"
  let cdxj_indexer_rev = @cdxj.parse_line(
    "org,example)/index.html  20261125121500  {\"url\":\"https://example.org/index.html\",\"mime\":\"warc/revisit\",\"digest\":\"sha256:AAAA\",\"length\":\"390\",\"offset\":\"1698\",\"filename\":\"a.warc.gz\"}",
  ).unwrap()
  assert_eq(cdxj_indexer_rev.warc_type, "revisit")
  assert_eq(cdxj_indexer_rev.mime, Some("warc/revisit"))
}

///|
test "from_record omits block digest fallback for response and revisit but keeps it for resource and conversion" {
  let block_digest = "sha256:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"
  let resp = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "response"),
      ("WARC-Record-ID", "<urn:uuid:cdxj-resp-nopd>"),
      ("WARC-Date", "2026-12-07T10:00:00Z"),
      ("WARC-Target-URI", "https://example.org/resp"),
      ("Content-Type", "application/http; msgtype=response"),
      ("WARC-Block-Digest", block_digest),
      ("Content-Length", "19"),
    ],
    b"HTTP/1.1 200 OK\r\n\r\n",
  )
  let rev = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "revisit"),
      ("WARC-Record-ID", "<urn:uuid:cdxj-rev-nopd>"),
      ("WARC-Date", "2026-12-07T10:01:00Z"),
      ("WARC-Target-URI", "https://example.org/resp"),
      (
        "WARC-Profile", "http://netpreserve.org/warc/1.1/revisit/server-not-modified",
      ),
      ("WARC-Block-Digest", block_digest),
      ("Content-Length", "0"),
    ],
    b"",
  )
  let res = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "resource"),
      ("WARC-Record-ID", "<urn:uuid:cdxj-res-nopd>"),
      ("WARC-Date", "2026-12-07T10:02:00Z"),
      ("WARC-Target-URI", "file:///example%20with%20spaces.png"),
      ("Content-Type", "image/png"),
      ("WARC-Block-Digest", block_digest),
      ("Content-Length", "10"),
    ],
    b"block-bytes",
  )
  let conv = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "conversion"),
      ("WARC-Record-ID", "<urn:uuid:cdxj-conv-nopd>"),
      ("WARC-Date", "2026-12-07T10:03:00Z"),
      ("WARC-Target-URI", "dns:Example.ORG"),
      ("Content-Type", "text/plain"),
      ("WARC-Block-Digest", block_digest),
      ("Content-Length", "10"),
    ],
    b"block-bytes",
  )
  let resp_entry = @cdxj.from_record(resp).unwrap()
  assert_eq(resp_entry.digest, None)
  assert_false(@cdxj.format_line(resp_entry).contains("\"digest\""))
  let rev_entry = @cdxj.from_record(rev).unwrap()
  assert_eq(rev_entry.digest, None)
  assert_false(@cdxj.format_line(rev_entry).contains("\"digest\""))
  let res_entry = @cdxj.from_record(res).unwrap()
  assert_eq(res_entry.digest, Some(block_digest))
  assert_eq(res_entry.surt, "file:/example%20with%20spaces.png")
  let conv_entry = @cdxj.from_record(conv).unwrap()
  assert_eq(conv_entry.digest, Some(block_digest))
  assert_eq(conv_entry.surt, "dns:example.org")
}

///|
test "cdxj parse_line rejects control characters in surt and invalid timestamps" {
  assert_true(
    @cdxj.parse_line(
      "a\tb 20260101000000 {\"url\":\"u\",\"length\":1,\"offset\":0}",
    )
    is Err(@cdxj.InvalidLineFormat(_)),
  )
  assert_true(
    @cdxj.parse_line(
      "a\nb 20260101000000 {\"url\":\"u\",\"length\":1,\"offset\":0}",
    )
    is Err(@cdxj.InvalidLineFormat(_)),
  )
  assert_true(
    @cdxj.parse_line("a b {\"url\":\"u\",\"length\":1,\"offset\":0}")
    is Err(@cdxj.InvalidLineFormat(_)),
  )
  assert_true(
    @cdxj.parse_line(
      "a 2026010100000 {\"url\":\"u\",\"length\":1,\"offset\":0}",
    )
    is Err(@cdxj.InvalidLineFormat(_)),
  )
  assert_true(
    @cdxj.parse_line(
      "a 20260230000000 {\"url\":\"u\",\"length\":1,\"offset\":0}",
    )
    is Err(@cdxj.InvalidLineFormat(_)),
  )
  assert_true(
    @cdxj.parse_line(
      "a 20260101000000 {\"url\":\"u\",\"length\":1,\"offset\":0}",
    )
    is Ok(_),
  )
  assert_true(
    @cdxj.parse_line(
      "a 20260101000000123 {\"url\":\"u\",\"length\":1,\"offset\":0}",
    )
    is Ok(_),
  )
}
