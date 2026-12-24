///|
fn remote_fuzz_cdxj_line(
  surt_key : String,
  timestamp : String,
  url : String,
  mime : String,
  status : Int32,
  digest : String,
  length : Int32,
  offset : Int32,
  filename : String,
  warc_type : String,
) -> String {
  surt_key +
  " " +
  timestamp +
  " {\"url\":\"" +
  url +
  "\",\"mime\":\"" +
  mime +
  "\",\"status\":" +
  status.to_string() +
  ",\"digest\":\"" +
  digest +
  "\",\"length\":" +
  length.to_string() +
  ",\"offset\":" +
  offset.to_string() +
  ",\"filename\":\"" +
  filename +
  "\",\"warc-type\":\"" +
  warc_type +
  "\"}\n"
}

///|
fn remote_fuzz_make_wacz(
  archive_path : String,
  archive_bytes : Bytes,
  cdx_text : String,
  pages_extra~ : String = "",
  extra_entries~ : Array[(String, Bytes)] = [],
  extra_resources~ : Array[String] = [],
) -> Bytes {
  let cdx_bytes = @utf8.encode(cdx_text)
  let pages_bytes = @utf8.encode(
    "{\"format\":\"json-pages-1.0\",\"id\":\"pages\",\"title\":\"All Pages\"}\n" +
    pages_extra,
  )
  let resources : Array[String] = [
    remote_test_resource_json("data.warc", archive_path, archive_bytes),
    remote_test_resource_json("index.cdx", "indexes/index.cdx", cdx_bytes),
    remote_test_resource_json("pages.jsonl", "pages/pages.jsonl", pages_bytes),
  ]
  for r in extra_resources {
    resources.push(r)
  }
  let dp_bytes = @utf8.encode(remote_test_datapackage_json(resources))
  let dd_bytes = @utf8.encode(
    "{\"path\":\"datapackage.json\",\"hash\":\"\{remote_test_sha256_uri(dp_bytes[:])}\"}",
  )
  let entries : Array[(String, Bytes)] = [
    (archive_path, archive_bytes),
    ("indexes/index.cdx", cdx_bytes),
    ("pages/pages.jsonl", pages_bytes),
    ("datapackage.json", dp_bytes),
    ("datapackage-digest.json", dd_bytes),
  ]
  for pair in extra_entries {
    entries.push(pair)
  }
  remote_test_build_zip(entries, [])
}

///|
fn remote_fuzz_http_response_record(
  record_id : String,
  date : String,
  uri : String,
  body : Bytes,
  content_encoding~ : String = "",
  content_type~ : String = "text/html",
) -> @codec.WarcRecord {
  let mut hdr = "HTTP/1.1 200 OK\r\nContent-Type: " +
    content_type +
    "; charset=utf-8\r\n"
  if !content_encoding.is_empty() {
    hdr = hdr + "Content-Encoding: " + content_encoding + "\r\n"
  }
  hdr = hdr + "\r\n"
  @codec.build_response(
    record_id=record_id,
    date=date,
    target_uri=uri,
    @utf8.encode(hdr) + body,
  )
}

///|
fn remote_fuzz_z64_extra(
  uncomp : Int64,
  comp : Int64,
  total_len : Int32,
) -> Bytes {
  let buf = @buffer.Buffer()
  remote_test_u16_le(buf, 0x0001)
  remote_test_u16_le(buf, total_len - 4)
  remote_test_u64_le(buf, uncomp)
  remote_test_u64_le(buf, comp)
  for _ in 0..<(total_len - 20) {
    buf.write_byte(b'\x00')
  }
  buf.to_bytes()
}

///|
fn remote_fuzz_drive_with_limits(
  wacz : Bytes,
  limits : @pipeline.RemoteSessionLimits,
) -> Result[@pipeline.WaczRemoteIndex, @pipeline.PipelineError] {
  let session = match
    @pipeline.WaczRemoteSession::new(wacz.length().to_int64(), limits~) {
    Ok(s) => s
    Err(e) => return Err(e)
  }
  remote_test_drive_to_index(session, wacz)
}

///|
test "remote fuzz: 17-digit timestamp, SURT/URL fallback, and gzip-in-.warc real-pattern regressions" {
  let body = b"<html><head><title>Real Pattern</title></head><body>REAL_PATTERN_MARKER</body></html>"
  let url = "https://fonts.googleapis.com/css2?family=Source+Sans+Pro:wght@700;900&display=swap"
  let surt_key = "com,googleapis,fonts)/css2?display=swap&family=source+sans+pro%3Awght%40700%3B900"
  let rec = remote_fuzz_http_response_record(
    "<urn:uuid:real-pattern-1>",
    "2022-09-16T19:15:07Z",
    url,
    body,
    content_type="text/css",
  )
  let gz_wire = @codec.encode_record_gz(rec, level=6)
  let digest = "sha-256:" + @digest.hex_encode(@digest.sha256(body))
  let cdx_line = remote_fuzz_cdxj_line(
    surt_key,
    "20220916191507333",
    url,
    "text/css",
    200,
    digest,
    gz_wire.length(),
    0,
    "data.warc",
    "response",
  )
  // Archive path is .warc (no .gz) but content is a gzip member.
  let wacz = remote_fuzz_make_wacz("archive/data.warc", gz_wire, cdx_line)
  for query_ts in [
    "20220916191507333", "20220916191507", "2022-09-16T19:15:07Z",
  ] {
    let (idx, replay, reqs) = match
      @pipeline.simulate_remote_wacz_replay(wacz[:], url, query_ts) {
      Ok(v) => v
      Err(e) =>
        fail(
          "real-pattern replay failed for ts=\{query_ts}: \{Debug::to_repr(e).to_string()}",
        )
    }
    assert_eq(idx.cdxj_entries.length(), 1)
    assert_eq(replay.cdxj_entry.timestamp, "20220916191507333")
    assert_eq(replay.archive_path, "archive/data.warc")
    assert_eq(replay.range.length(), gz_wire.length().to_int64())
    assert_eq(replay.http_status, Some(200))
    assert_eq(replay.mime, Some("text/css"))
    assert_true(replay.body_text.contains("REAL_PATTERN_MARKER"))
    assert_true(remote_test_has_tag(reqs, "lfh:archive/data.warc"))
    assert_true(remote_test_has_tag(reqs, "replay"))
  }
  // Query URL with lowercased query string exercises case-insensitive URL fallback.
  let lower_url = "https://fonts.googleapis.com/css2?family=source+sans+pro:wght@700;900&display=swap"
  let (_, lower_replay, _) = @pipeline.simulate_remote_wacz_replay(
    wacz[:],
    lower_url,
    "20220916191507333",
  ).unwrap()
  assert_true(lower_replay.body_text.contains("REAL_PATTERN_MARKER"))
  // lookup_prefix URL fallback and SURT prefix lookup.
  let session = @pipeline.WaczRemoteSession::new(wacz.length().to_int64()).unwrap()
  ignore(remote_test_drive_to_index(session, wacz).unwrap())
  assert_eq(session.lookup_prefix("https://fonts.googleapis.com/css2?").length(), 1)
  assert_eq(session.lookup_prefix("com,googleapis,fonts)").length(), 1)
  assert_eq(session.lookup_prefix("").length(), 1)
  assert_true(
    session.lookup_closest(url, "20220916191507333") is Some(_),
  )
  assert_true(
    session.lookup_closest(lower_url, "2022-09-16T19:15:07Z") is Some(_),
  )
  // py-wacz SURT key strips www while JSON url keeps www: URL fallback must find it.
  let www_url = "https://www.google-analytics.com/analytics.js"
  let www_rec = remote_fuzz_http_response_record(
    "<urn:uuid:real-pattern-www>",
    "2022-10-02T03:46:07Z",
    www_url,
    b"window.ga = function() {};",
    content_type="text/javascript",
  )
  let www_gz = @codec.encode_record_gz(www_rec, level=6)
  let www_digest = "sha-256:" +
    @digest.hex_encode(@digest.sha256(b"window.ga = function() {};"))
  let www_cdx = remote_fuzz_cdxj_line(
    "com,google-analytics)/analytics.js",
    "20221002034607816",
    www_url,
    "text/javascript",
    200,
    www_digest,
    www_gz.length(),
    0,
    "data.warc",
    "response",
  )
  let www_wacz = remote_fuzz_make_wacz("archive/data.warc", www_gz, www_cdx)
  let (_, www_replay, _) = @pipeline.simulate_remote_wacz_replay(
    www_wacz[:],
    www_url,
    "20221002034607816",
  ).unwrap()
  assert_true(www_replay.body_text.contains("window.ga"))
  // Query order + percent-encoding differences between CDXJ JSON url and WARC-Target-URI.
  let q_cdx_url = "https://example.org/a/b?x=%7E&y=2"
  let q_warc_url = "https://example.org/a/b?y=2&x=~"
  let q_body = b"<html><body>QUERY_EQUIV_MARKER</body></html>"
  let q_rec = remote_fuzz_http_response_record(
    "<urn:uuid:real-pattern-query>",
    "2023-05-11T15:35:13Z",
    q_warc_url,
    q_body,
  )
  let q_gz = @codec.encode_record_gz(q_rec, level=6)
  let q_digest = "sha-256:" + @digest.hex_encode(@digest.sha256(q_body))
  let q_cdx = remote_fuzz_cdxj_line(
    "org,example)/a/b?x=~&y=2",
    "20230511153513629",
    q_cdx_url,
    "text/html",
    200,
    q_digest,
    q_gz.length(),
    0,
    "data.warc",
    "response",
  )
  let q_wacz = remote_fuzz_make_wacz("archive/data.warc", q_gz, q_cdx)
  let (_, q_replay, _) = @pipeline.simulate_remote_wacz_replay(
    q_wacz[:],
    q_warc_url,
    "20230511153513629",
  ).unwrap()
  assert_true(q_replay.body_text.contains("QUERY_EQUIV_MARKER"))
  // Plain .warc archive and .warc.gz archive both work; .warc.gz with plain bytes fails.
  let plain_wire = @codec.encode_record(rec, auto_digest=true)
  let plain_cdx = remote_fuzz_cdxj_line(
    surt_key,
    "20220916191507333",
    url,
    "text/css",
    200,
    digest,
    plain_wire.length(),
    0,
    "data.warc",
    "response",
  )
  let plain_wacz = remote_fuzz_make_wacz("archive/data.warc", plain_wire, plain_cdx)
  let (_, plain_replay, _) = @pipeline.simulate_remote_wacz_replay(
    plain_wacz[:],
    url,
    "20220916191507333",
  ).unwrap()
  assert_true(plain_replay.body_text.contains("REAL_PATTERN_MARKER"))
  let gz_path_cdx = remote_fuzz_cdxj_line(
    surt_key,
    "20220916191507333",
    url,
    "text/css",
    200,
    digest,
    gz_wire.length(),
    0,
    "data.warc.gz",
    "response",
  )
  let gz_path_wacz = remote_fuzz_make_wacz(
    "archive/data.warc.gz",
    gz_wire,
    gz_path_cdx,
  )
  let (_, gz_path_replay, _) = @pipeline.simulate_remote_wacz_replay(
    gz_path_wacz[:],
    url,
    "20220916191507333",
  ).unwrap()
  assert_true(gz_path_replay.body_text.contains("REAL_PATTERN_MARKER"))
  let plain_in_gz_path_cdx = remote_fuzz_cdxj_line(
    surt_key,
    "20220916191507333",
    url,
    "text/css",
    200,
    digest,
    plain_wire.length(),
    0,
    "data.warc.gz",
    "response",
  )
  let plain_in_gz_path_wacz = remote_fuzz_make_wacz(
    "archive/data.warc.gz",
    plain_wire,
    plain_in_gz_path_cdx,
  )
  match
    @pipeline.simulate_remote_wacz_replay(
      plain_in_gz_path_wacz[:],
      url,
      "20220916191507333",
    ) {
    Err(@pipeline.WaczError(msg)) =>
      assert_true(msg.contains("RFC 1952 gzip magic"))
    _ => fail("expected .warc.gz path with plain WARC bytes to be rejected")
  }
  // Gzip-in-.warc combined with HTTP Content-Encoding: gzip response body.
  let inner_html = b"<html><head><title>Double Gzip</title></head><body>DOUBLE_GZIP_MARKER</body></html>"
  let http_gz_body = @gzip.compress(inner_html, level=6)
  let dg_rec = remote_fuzz_http_response_record(
    "<urn:uuid:real-pattern-double-gzip>",
    "2023-05-11T15:35:14Z",
    "https://example.org/double-gzip",
    http_gz_body,
    content_encoding="gzip",
  )
  let dg_wire = @codec.encode_record_gz(dg_rec, level=6)
  let dg_digest = "sha-256:" + @digest.hex_encode(@digest.sha256(http_gz_body))
  let dg_cdx = remote_fuzz_cdxj_line(
    "org,example)/double-gzip",
    "20230511153514000",
    "https://example.org/double-gzip",
    "text/html",
    200,
    dg_digest,
    dg_wire.length(),
    0,
    "data.warc",
    "response",
  )
  let dg_wacz = remote_fuzz_make_wacz("archive/data.warc", dg_wire, dg_cdx)
  let (_, dg_replay, _) = @pipeline.simulate_remote_wacz_replay(
    dg_wacz[:],
    "https://example.org/double-gzip",
    "20230511153514000",
  ).unwrap()
  assert_eq(dg_replay.body_bytes, inner_html)
  assert_true(dg_replay.body_text.contains("DOUBLE_GZIP_MARKER"))
}

///|
test "remote fuzz: session limits matrix, state-machine errors, and random manifest ordering" {
  let body = b"<html><body>LIMITS_MATRIX_MARKER</body></html>"
  let url = "https://limits.example.org/page"
  let rec = remote_fuzz_http_response_record(
    "<urn:uuid:limits-1>",
    "2026-12-10T01:00:00Z",
    url,
    body,
  )
  let gz_wire = @codec.encode_record_gz(rec, level=6)
  let digest = "sha-256:" + @digest.hex_encode(@digest.sha256(body))
  let cdx_line = remote_fuzz_cdxj_line(
    "org,example,limits)/page",
    "20261210010000",
    url,
    "text/html",
    200,
    digest,
    gz_wire.length(),
    0,
    "data.warc",
    "response",
  )
  let wacz = remote_fuzz_make_wacz("archive/data.warc", gz_wire, cdx_line)
  let total = wacz.length().to_int64()
  let plan = @zip.parse_remote_eocd(total, 0L, wacz[:]).unwrap()
  let cd_size = plan.cd_size
  let base_limits = @pipeline.RemoteSessionLimits::default()
  // Invalid constructor inputs fail closed.
  assert_true(@pipeline.WaczRemoteSession::new(21L) is Err(@pipeline.WaczError(_)))
  assert_true(@pipeline.WaczRemoteSession::new(0L) is Err(@pipeline.WaczError(_)))
  assert_true(
    @pipeline.WaczRemoteSession::new(total, tail_bytes=21L)
    is Err(@pipeline.WaczError(_)),
  )
  let neg_cases : Array[@pipeline.RemoteSessionLimits] = [
    { ..base_limits, max_cd_bytes: -1L },
    { ..base_limits, max_manifest_bytes: -1L },
    { ..base_limits, max_manifest_requests: -1 },
    { ..base_limits, max_total_index_bytes: -1 },
    { ..base_limits, max_replay_compressed_bytes: -1L },
    { ..base_limits, max_replay_uncompressed_bytes: -1 },
    { ..base_limits, max_http_gzip_bytes: -1 },
  ]
  for lim in neg_cases {
    assert_true(
      @pipeline.WaczRemoteSession::new(total, limits=lim)
      is Err(@pipeline.WaczError("RemoteSessionLimits fields must be non-negative")),
    )
  }
  // State-machine wrong tag/start/length errors.
  let s = @pipeline.WaczRemoteSession::new(total).unwrap()
  match s.next_step() {
    @pipeline.NeedRanges(reqs) => {
      assert_eq(reqs.length(), 1)
      assert_eq(reqs[0].tag, "tail")
    }
    _ => fail("expected initial tail NeedRanges")
  }
  assert_true(
    s.supply_range("wrong", 0L, wacz[:]) is Err(@pipeline.WaczError(_)),
  )
  let tail_req = match s.next_step() {
    @pipeline.NeedRanges(reqs) => reqs[0]
    _ => fail("expected tail request")
  }
  let tail_slice = remote_test_slice(wacz, tail_req.range)
  assert_true(
    s.supply_range("tail", tail_req.range.start + 1L, tail_slice)
    is Err(@pipeline.WaczError(_)),
  )
  assert_true(s.next_step() is @pipeline.Failed(@pipeline.WaczError(_)))
  assert_true(
    s.supply_range("tail", tail_req.range.start, tail_slice)
    is Err(@pipeline.WaczError(_)),
  )
  // max_cd_bytes boundary.
  let small_cd = { ..base_limits, max_cd_bytes: cd_size - 1L }
  match remote_fuzz_drive_with_limits(wacz, small_cd) {
    Err(@pipeline.WaczError(msg)) => assert_true(msg.contains("max_cd_bytes"))
    _ => fail("expected max_cd_bytes rejection")
  }
  let exact_cd = { ..base_limits, max_cd_bytes: cd_size }
  assert_true(remote_fuzz_drive_with_limits(wacz, exact_cd) is Ok(_))
  // max_manifest_bytes / max_manifest_requests / max_total_index_bytes boundaries.
  let zero_manifest = { ..base_limits, max_manifest_bytes: 0L }
  match remote_fuzz_drive_with_limits(wacz, zero_manifest) {
    Err(@pipeline.WaczError(msg)) =>
      assert_true(msg.contains("max_manifest_bytes"))
    _ => fail("expected max_manifest_bytes rejection")
  }
  for req_limit in [0, 1, 2, 3, 4] {
    let lim = { ..base_limits, max_manifest_requests: req_limit }
    match remote_fuzz_drive_with_limits(wacz, lim) {
      Err(@pipeline.WaczError(msg)) =>
        assert_true(msg.contains("max_manifest_requests"))
      _ => fail("expected max_manifest_requests rejection for \{req_limit}")
    }
  }
  let exact_req = { ..base_limits, max_manifest_requests: 5 }
  assert_true(remote_fuzz_drive_with_limits(wacz, exact_req) is Ok(_))
  for idx_limit in [0, 1] {
    let lim = { ..base_limits, max_total_index_bytes: idx_limit }
    match remote_fuzz_drive_with_limits(wacz, lim) {
      Err(@pipeline.WaczError(msg)) =>
        assert_true(
          msg.contains("max_total_index_bytes") ||
          msg.contains("total_manifest_bytes"),
        )
      _ => fail("expected index byte limit rejection for \{idx_limit}")
    }
  }
  // Huge limits must not overflow and still succeed.
  let huge_limits : @pipeline.RemoteSessionLimits = {
    max_cd_bytes: 9223372036854775807L,
    max_manifest_bytes: 9223372036854775807L,
    max_manifest_requests: 2147483647,
    max_total_index_bytes: 2147483647,
    max_replay_compressed_bytes: 9223372036854775807L,
    max_replay_uncompressed_bytes: 2147483647,
    max_http_gzip_bytes: 2147483647,
  }
  let (_, huge_replay, _) = @pipeline.simulate_remote_wacz_replay(
    wacz[:],
    url,
    "20261210010000",
    limits=huge_limits,
  ).unwrap()
  assert_true(huge_replay.body_text.contains("LIMITS_MATRIX_MARKER"))
  // Replay limits: compressed, uncompressed, and HTTP gzip caps.
  let session = @pipeline.WaczRemoteSession::new(total).unwrap()
  ignore(remote_test_drive_to_index(session, wacz).unwrap())
  let replay_req = session.request_replay(url, "20261210010000").unwrap()
  let replay_slice = remote_test_slice(wacz, replay_req.range)
  let small_comp = {
    ..base_limits,
    max_replay_compressed_bytes: replay_req.range.length() - 1L,
  }
  let s_comp = @pipeline.WaczRemoteSession::new(total, limits=small_comp).unwrap()
  ignore(remote_test_drive_to_index(s_comp, wacz).unwrap())
  match s_comp.request_replay(url, "20261210010000") {
    Err(@pipeline.WaczError(msg)) =>
      assert_true(msg.contains("max_replay_compressed_bytes"))
    _ => fail("expected max_replay_compressed_bytes rejection")
  }
  let small_uncomp = {
    ..base_limits,
    max_replay_uncompressed_bytes: 0,
  }
  let s_uncomp = @pipeline.WaczRemoteSession::new(total, limits=small_uncomp).unwrap()
  ignore(remote_test_drive_to_index(s_uncomp, wacz).unwrap())
  ignore(s_uncomp.request_replay(url, "20261210010000").unwrap())
  assert_true(
    s_uncomp.supply_replay_range(replay_slice) is Err(@pipeline.WaczError(_)),
  )
  // HTTP Content-Encoding: gzip cap.
  let gz_body = @gzip.compress(body, level=6)
  let gz_rec = remote_fuzz_http_response_record(
    "<urn:uuid:limits-http-gz>",
    "2026-12-10T01:00:01Z",
    "https://limits.example.org/http-gz",
    gz_body,
    content_encoding="gzip",
  )
  let gz_rec_wire = @codec.encode_record_gz(gz_rec, level=6)
  let gz_rec_digest = "sha-256:" + @digest.hex_encode(@digest.sha256(gz_body))
  let gz_rec_cdx = remote_fuzz_cdxj_line(
    "org,example,limits)/http-gz",
    "20261210010001",
    "https://limits.example.org/http-gz",
    "text/html",
    200,
    gz_rec_digest,
    gz_rec_wire.length(),
    0,
    "data.warc",
    "response",
  )
  let gz_rec_wacz = remote_fuzz_make_wacz(
    "archive/data.warc",
    gz_rec_wire,
    gz_rec_cdx,
  )
  let tiny_http_gz = {
    ..base_limits,
    max_http_gzip_bytes: 0,
  }
  match
    @pipeline.simulate_remote_wacz_replay(
      gz_rec_wacz[:],
      "https://limits.example.org/http-gz",
      "20261210010001",
      limits=tiny_http_gz,
    ) {
    Err(@pipeline.WaczError(msg)) =>
      assert_true(msg.contains("Content-Encoding: gzip"))
    _ => fail("expected max_http_gzip_bytes rejection")
  }
  // Random manifest supply order and duplicate/after-Ready errors.
  let s_order = @pipeline.WaczRemoteSession::new(total).unwrap()
  let mut steps = 0
  let mut manifest_reqs : Array[@pipeline.RemoteRangeRequest] = []
  while steps < 8 {
    steps = steps + 1
    match s_order.next_step() {
      @pipeline.NeedRanges(reqs) => {
        if reqs.length() == 1 && reqs[0].tag == "tail" {
          let sl = remote_test_slice(wacz, reqs[0].range)
          ignore(s_order.supply_range("tail", reqs[0].range.start, sl).unwrap())
        } else {
          manifest_reqs = reqs
          break
        }
      }
      _ => fail("expected manifest NeedRanges")
    }
  }
  assert_true(manifest_reqs.length() >= 4)
  // Supply in reverse order; duplicate first tag before completion must error.
  let first = manifest_reqs[0]
  let first_slice = remote_test_slice(wacz, first.range)
  ignore(s_order.supply_range(first.tag, first.range.start, first_slice).unwrap())
  match s_order.supply_range(first.tag, first.range.start, first_slice) {
    Err(@pipeline.WaczError(msg)) =>
      assert_true(msg.contains("duplicate range supplied for tag"))
    _ => fail("expected duplicate range supplied error")
  }
  // After duplicate error the session is still AwaitManifests; continue reverse order.
  for i in 1..<manifest_reqs.length() {
    let req = manifest_reqs[manifest_reqs.length() - i]
    let sl = remote_test_slice(wacz, req.range)
    ignore(s_order.supply_range(req.tag, req.range.start, sl).unwrap())
  }
  assert_true(s_order.next_step() is @pipeline.IndexReady(_))
  assert_true(
    s_order.supply_range("tail", 0L, b""[:]) is Err(@pipeline.WaczError(_)),
  )
  // Replay single-flight and cancel semantics.
  let req1 = s_order.request_replay(url, "20261210010000").unwrap()
  assert_true(
    s_order.request_replay(url, "20261210010000") is Err(@pipeline.WaczError(_)),
  )
  s_order.cancel_pending_replay()
  assert_true(
    s_order.supply_replay_range(b""[:]) is Err(@pipeline.WaczError(_)),
  )
  let req2 = s_order.request_replay(url, "20261210010000").unwrap()
  assert_eq(req2.range, req1.range)
  let sl2 = remote_test_slice(wacz, req2.range)
  assert_true(s_order.supply_replay_range(sl2) is Ok(_))
}

///|
test "remote fuzz: ZIP64 LFH retry sizes, single-member enforcement, and sha999 fail-closed matrix" {
  let body = b"<html><body>ZIP64_RETRY_MARKER</body></html>"
  let url = "https://z64.example.org/page"
  let rec = remote_fuzz_http_response_record(
    "<urn:uuid:z64-fuzz-1>",
    "2026-12-10T02:00:00Z",
    url,
    body,
  )
  let gz_wire = @codec.encode_record_gz(rec, level=6)
  let digest = "sha-256:" + @digest.hex_encode(@digest.sha256(body))
  let cdx_bytes = @utf8.encode(
    remote_fuzz_cdxj_line(
      "org,example,z64)/page",
      "20261210020000",
      url,
      "text/html",
      200,
      digest,
      gz_wire.length(),
      0,
      "data.warc.gz",
      "response",
    ),
  )
  let pages_bytes = @utf8.encode(
    "{\"format\":\"json-pages-1.0\",\"id\":\"pages\",\"title\":\"All Pages\"}\n",
  )
  let dp_bytes = @utf8.encode(
    remote_test_datapackage_json([
      remote_test_resource_json("data.warc.gz", "archive/data.warc.gz", gz_wire),
      remote_test_resource_json("index.cdx", "indexes/index.cdx", cdx_bytes),
      remote_test_resource_json("pages.jsonl", "pages/pages.jsonl", pages_bytes),
    ]),
  )
  let dd_bytes = @utf8.encode(
    "{\"path\":\"datapackage.json\",\"hash\":\"\{remote_test_sha256_uri(dp_bytes[:])}\"}",
  )
  // Valid ZIP64 LFH extra fields of varying sizes; retry path must succeed.
  for extra_len in [20, 21, 64, 255, 256, 257, 512, 1024, 4096] {
    let extra = remote_fuzz_z64_extra(
      gz_wire.length().to_int64(),
      gz_wire.length().to_int64(),
      extra_len,
    )
    let wacz = remote_test_build_z64_lfh_wacz(
      gz_wire,
      cdx_bytes,
      pages_bytes,
      dp_bytes,
      dd_bytes,
      extra,
    )
    let (_, replay, log) = @pipeline.simulate_remote_wacz_replay(
      wacz[:],
      url,
      "20261210020000",
    ).unwrap()
    assert_true(replay.body_text.contains("ZIP64_RETRY_MARKER"))
    let mut lfh_fetches = 0
    for r in log {
      if r.tag == "lfh:archive/data.warc.gz" {
        lfh_fetches = lfh_fetches + 1
      }
    }
    assert_true(lfh_fetches >= 1 && lfh_fetches <= 2)
    if extra_len > 20 {
      assert_eq(lfh_fetches, 2)
    }
  }
  // Invalid ZIP64 LFH extras fail closed.
  let bad_extras : Array[(String, Bytes)] = [
    ("missing-0x0001", Bytes::make(20, b'\x00')),
    ("short-0x0001", Bytes::from_array([
      b'\x01', b'\x00', b'\x0c', b'\x00', b'\x00', b'\x00', b'\x00', b'\x00',
      b'\x00', b'\x00', b'\x00', b'\x00', b'\x00', b'\x00', b'\x00', b'\x00',
    ])),
    (
      "mismatched-uncomp",
      remote_fuzz_z64_extra(
        gz_wire.length().to_int64() + 1L,
        gz_wire.length().to_int64(),
        20,
      ),
    ),
    (
      "mismatched-comp",
      remote_fuzz_z64_extra(
        gz_wire.length().to_int64(),
        gz_wire.length().to_int64() + 1L,
        20,
      ),
    ),
  ]
  for c in bad_extras {
    let (label, extra) = c
    let wacz = remote_test_build_z64_lfh_wacz(
      gz_wire,
      cdx_bytes,
      pages_bytes,
      dp_bytes,
      dd_bytes,
      extra,
    )
    match
      @pipeline.simulate_remote_wacz_replay(
        wacz[:],
        url,
        "20261210020000",
      ) {
      Err(@pipeline.WaczError(_)) => ()
      _ => fail("expected ZIP64 LFH rejection for \{label}")
    }
  }
  // Single-member enforcement: two records in one gzip member, two gzip members,
  // plain .warc with two records, and trailing garbage after a gzip member.
  let rec2 = remote_fuzz_http_response_record(
    "<urn:uuid:z64-fuzz-2>",
    "2026-12-10T02:00:01Z",
    "https://z64.example.org/second",
    b"<html><body>SECOND</body></html>",
  )
  let two_plain = @codec.encode_record(rec, auto_digest=true) +
    @codec.encode_record(rec2, auto_digest=true)
  let two_in_one_gz = @gzip.compress(two_plain, level=6)
  let two_members_gz = @codec.encode_record_gz(rec, level=6) +
    @codec.encode_record_gz(rec2, level=6)
  let trailing_gz = gz_wire + b"TRAILING"
  let single_cases : Array[(String, String, Bytes, String)] = [
    ("two-in-one-gz", "archive/data.warc", two_in_one_gz, "exactly 1 WARC record"),
    (
      "two-gz-members",
      "archive/data.warc",
      two_members_gz,
      "trailing bytes or multiple gzip members",
    ),
    ("plain-two-records", "archive/data.warc", two_plain, "exactly 1 WARC record"),
    (
      "trailing-garbage-gz",
      "archive/data.warc",
      trailing_gz,
      "trailing bytes or multiple gzip members",
    ),
  ]
  for c in single_cases {
    let (label, archive_path, archive_bytes, expected_msg) = c
    let filename = if archive_path.has_suffix(".gz") {
      "data.warc.gz"
    } else {
      "data.warc"
    }
    let cdx = remote_fuzz_cdxj_line(
      "org,example,z64)/page",
      "20261210020000",
      url,
      "text/html",
      200,
      digest,
      archive_bytes.length(),
      0,
      filename,
      "response",
    )
    let wacz = remote_fuzz_make_wacz(archive_path, archive_bytes, cdx)
    match
      @pipeline.simulate_remote_wacz_replay(
        wacz[:],
        url,
        "20261210020000",
      ) {
      Err(@pipeline.WaczError(msg)) =>
        assert_true(msg.contains(expected_msg))
      _ => fail("expected single-member rejection for \{label}")
    }
  }
  // sha999 / unknown / malformed digest algorithms fail closed across CDXJ and WARC headers.
  let bad_cdx_digests = [
    "sha999:AAAA", "sha3-256:AAAA", "sha256:short", "", "sha256:0000",
  ]
  for bad_digest in bad_cdx_digests {
    let cdx = remote_fuzz_cdxj_line(
      "org,example,z64)/page",
      "20261210020000",
      url,
      "text/html",
      200,
      bad_digest,
      gz_wire.length(),
      0,
      "data.warc.gz",
      "response",
    )
    let wacz = remote_fuzz_make_wacz("archive/data.warc.gz", gz_wire, cdx)
    match
      @pipeline.simulate_remote_wacz_replay(
        wacz[:],
        url,
        "20261210020000",
      ) {
      Err(@pipeline.WaczError(_)) => ()
      _ => fail("expected digest rejection for CDXJ digest \{bad_digest}")
    }
  }
  let bad_header_records : Array[(String, @codec.WarcRecord)] = [
    (
      "payload-sha999",
      @codec.make_record(
        @header.Warc1_1,
        [
          ("WARC-Type", "response"),
          ("WARC-Record-ID", "<urn:uuid:bad-pd>"),
          ("WARC-Date", "2026-12-10T02:00:00Z"),
          ("WARC-Target-URI", url),
          ("Content-Type", "application/http; msgtype=response"),
          ("WARC-Payload-Digest", "sha999:AAAA"),
          ("Content-Length", "0"),
        ],
        b"HTTP/1.1 200 OK\r\nContent-Type: text/html\r\n\r\n<html><body>ZIP64_RETRY_MARKER</body></html>",
      ),
    ),
    (
      "block-sha999",
      @codec.make_record(
        @header.Warc1_1,
        [
          ("WARC-Type", "response"),
          ("WARC-Record-ID", "<urn:uuid:bad-bd>"),
          ("WARC-Date", "2026-12-10T02:00:00Z"),
          ("WARC-Target-URI", url),
          ("Content-Type", "application/http; msgtype=response"),
          ("WARC-Block-Digest", "sha999:AAAA"),
          ("Content-Length", "0"),
        ],
        b"HTTP/1.1 200 OK\r\nContent-Type: text/html\r\n\r\n<html><body>ZIP64_RETRY_MARKER</body></html>",
      ),
    ),
  ]
  for c in bad_header_records {
    let (label, bad_rec) = c
    let bad_gz = @codec.encode_record_gz(bad_rec, auto_digest=false)
    let cdx = remote_fuzz_cdxj_line(
      "org,example,z64)/page",
      "20261210020000",
      url,
      "text/html",
      200,
      digest,
      bad_gz.length(),
      0,
      "data.warc.gz",
      "response",
    )
    let wacz = remote_fuzz_make_wacz("archive/data.warc.gz", bad_gz, cdx)
    match
      @pipeline.simulate_remote_wacz_replay(
        wacz[:],
        url,
        "20261210020000",
      ) {
      Err(@pipeline.WaczError(_)) => ()
      _ => fail("expected digest rejection for \{label}")
    }
  }
}

///|
test "remote fuzz: cumulative manifest/index limits with auxiliary files and index files" {
  let body = b"<html><body>CUMULATIVE_MARKER</body></html>"
  let url = "https://cum.example.org/page"
  let rec = remote_fuzz_http_response_record(
    "<urn:uuid:cum-1>",
    "2026-12-10T03:00:00Z",
    url,
    body,
  )
  let gz_wire = @codec.encode_record_gz(rec, level=6)
  let digest = "sha-256:" + @digest.hex_encode(@digest.sha256(body))
  let cdx_line = remote_fuzz_cdxj_line(
    "org,example,cum)/page",
    "20261210030000",
    url,
    "text/html",
    200,
    digest,
    gz_wire.length(),
    0,
    "data.warc",
    "response",
  )
  // Many auxiliary files: cumulative wire/uncompressed caps must trigger.
  let extra_entries : Array[(String, Bytes)] = []
  let extra_resources : Array[String] = []
  for i in 0..<12 {
    let name = "extra/f" + i.to_string() + ".txt"
    let data = Bytes::make(1000, b'x')
    extra_entries.push((name, data))
    extra_resources.push(remote_test_resource_json("f" + i.to_string(), name, data))
  }
  let wacz = remote_fuzz_make_wacz(
    "archive/data.warc",
    gz_wire,
    cdx_line,
    extra_entries~,
    extra_resources~,
  )
  let base = @pipeline.RemoteSessionLimits::default()
  // Each extra file is 1000 bytes; max_manifest_bytes=2500 -> max_total_manifest=10000,
  // but 12 extra files exceed 10000 wire bytes cumulatively.
  let cum_lim = { ..base, max_manifest_bytes: 2500L }
  match remote_fuzz_drive_with_limits(wacz, cum_lim) {
    Err(@pipeline.WaczError(msg)) =>
      assert_true(msg.contains("total_manifest_bytes"))
    _ => fail("expected cumulative total_manifest_bytes rejection")
  }
  // Request count cap with many files.
  let req_lim = { ..base, max_manifest_requests: 8 }
  match remote_fuzz_drive_with_limits(wacz, req_lim) {
    Err(@pipeline.WaczError(msg)) =>
      assert_true(msg.contains("max_manifest_requests"))
    _ => fail("expected max_manifest_requests rejection with auxiliary files")
  }
  // Two index files: cumulative uncompressed index bytes cap.
  let idx1_sb = StringBuilder()
  let idx2_sb = StringBuilder()
  for i in 0..<4 {
    idx1_sb.write_string(
      remote_fuzz_cdxj_line(
        "org,example,cum)/idx1-" + i.to_string(),
        "2026121003000" + i.to_string(),
        "https://cum.example.org/idx1-" + i.to_string(),
        "text/html",
        200,
        digest,
        gz_wire.length(),
        0,
        "data.warc",
        "response",
      ),
    )
    idx2_sb.write_string(
      remote_fuzz_cdxj_line(
        "org,example,cum)/idx2-" + i.to_string(),
        "2026121003001" + i.to_string(),
        "https://cum.example.org/idx2-" + i.to_string(),
        "text/html",
        200,
        digest,
        gz_wire.length(),
        0,
        "data.warc",
        "response",
      ),
    )
  }
  let idx1 = @utf8.encode(idx1_sb.to_string())
  let idx2 = @utf8.encode(idx2_sb.to_string())
  let idx_entries : Array[(String, Bytes)] = [
    ("indexes/extra1.cdx", idx1),
    ("indexes/extra2.cdx", idx2),
  ]
  let idx_resources : Array[String] = [
    remote_test_resource_json("extra1.cdx", "indexes/extra1.cdx", idx1),
    remote_test_resource_json("extra2.cdx", "indexes/extra2.cdx", idx2),
  ]
  let idx_wacz = remote_fuzz_make_wacz(
    "archive/data.warc",
    gz_wire,
    cdx_line,
    extra_entries=idx_entries,
    extra_resources=idx_resources,
  )
  let idx_lim = {
    ..base,
    max_total_index_bytes: 1000,
  }
  match remote_fuzz_drive_with_limits(idx_wacz, idx_lim) {
    Err(@pipeline.WaczError(msg)) =>
      assert_true(
        msg.contains("max_total_index_bytes") ||
        msg.contains("cumulative uncompressed WACZ index bytes"),
      )
    _ => fail("expected cumulative max_total_index_bytes rejection")
  }
  let idx_ok = {
    ..base,
    max_total_index_bytes: idx1.length() + idx2.length() + cdx_line.length(),
  }
  assert_true(remote_fuzz_drive_with_limits(idx_wacz, idx_ok) is Ok(_))
}

///|
test "remote fuzz: closest capture selection across dates and 17-digit timestamps" {
  let url = "https://closest.example.org/page"
  let captures : Array[(String, String, String)] = [
    ("20200101000000000", "2020-01-01T00:00:00Z", "CAP_2020"),
    ("20210615123045000", "2021-06-15T12:30:45Z", "CAP_2021"),
    ("20220916191507000", "2022-09-16T19:15:07Z", "CAP_2022"),
    ("20231231235959000", "2023-12-31T23:59:59Z", "CAP_2023"),
  ]
  let archive = @buffer.Buffer()
  let cdx_sb = StringBuilder()
  let mut offset = 0
  for c in captures {
    let (ts, date, marker) = c
    let body = @utf8.encode("<html><body>" + marker + "</body></html>")
    let rec = remote_fuzz_http_response_record(
      "<urn:uuid:closest-" + ts + ">",
      date,
      url,
      body,
    )
    let gz = @codec.encode_record_gz(rec, level=6)
    let digest = "sha-256:" + @digest.hex_encode(@digest.sha256(body))
    cdx_sb.write_string(
      remote_fuzz_cdxj_line(
        "org,example,closest)/page",
        ts,
        url,
        "text/html",
        200,
        digest,
        gz.length(),
        offset,
        "data.warc.gz",
        "response",
      ),
    )
    archive.write_bytesview(gz[:])
    offset = offset + gz.length()
  }
  let wacz = remote_fuzz_make_wacz(
    "archive/data.warc.gz",
    archive.to_bytes(),
    cdx_sb.to_string(),
  )
  let queries : Array[(String, String)] = [
    ("20200101000000000", "20200101000000000"),
    ("20210615123045", "20210615123045000"),
    ("2022-09-16T19:15:07Z", "20220916191507000"),
    ("2023-12-31T23:59:59Z", "20231231235959000"),
    ("2021-01-01T00:00:00Z", "20210615123045000"),
    ("2022-01-01T00:00:00Z", "20210615123045000"),
    ("2024-01-01T00:00:00Z", "20231231235959000"),
  ]
  for q in queries {
    let (query_ts, expected_ts) = q
    let (_, replay, _) = @pipeline.simulate_remote_wacz_replay(
      wacz[:],
      url,
      query_ts,
    ).unwrap()
    assert_eq(replay.cdxj_entry.timestamp, expected_ts)
    assert_true(replay.body_text.contains("CAP_"))
  }
}
