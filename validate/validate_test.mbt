///|
test "validate_archive passes clean multi-record archive with zero errors or warnings" {
  let wi = @codec.build_warcinfo(
    record_id="<urn:uuid:01>",
    date="2026-11-25T10:00:00Z",
    b"software: moon-warc\r\n",
  )
  let req = @codec.build_request(
    record_id="<urn:uuid:02>",
    date="2026-11-25T10:00:01Z",
    target_uri="https://example.org/hello",
    concurrent_to="<urn:uuid:03>",
    b"GET /hello HTTP/1.1\r\nHost: example.org\r\n\r\n",
  )
  let resp = @codec.build_response(
    record_id="<urn:uuid:03>",
    date="2026-11-25T10:00:01Z",
    target_uri="https://example.org/hello",
    b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nHello\r\n0\r\n\r\n",
  )
  let rev = @codec.build_revisit(
    record_id="<urn:uuid:04>",
    date="2026-11-25T10:05:00Z",
    target_uri="https://example.org/hello",
    profile="http://netpreserve.org/warc/1.1/revisit/identical-payload-digest",
    payload_digest=@digest.format_warc_digest_sha256(b"Hello"),
    refers_to="<urn:uuid:03>",
  )
  let wire = @codec.encode_all([wi, req, resp, rev])
  let parsed = match @codec.parse_all(wire) {
    Ok(p) => p
    Err(_) => fail("parse failed")
  }
  let report = @validate.validate_archive(parsed)
  assert_true(report.is_valid())
  assert_eq(report.record_count, 4)
  assert_eq(report.error_count, 0)
  assert_eq(report.warning_count, 0)
}

///|
test "validate_archive detects tampered block digest and tampered HTTP payload digest" {
  let resp = @codec.build_response(
    record_id="<urn:uuid:10>",
    date="2026-11-25T10:00:01Z",
    target_uri="https://example.org/data",
    b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\n\r\nOriginal",
  )
  let wire = @codec.encode_record(resp)
  let parsed = match @codec.parse_all(wire) {
    Ok(p) => p
    Err(_) => fail("parse failed")
  }
  let tampered : @codec.WarcRecord = {
    header: parsed[0].header,
    payload: b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\n\r\nTampered",
    offset: 0L,
    record_length: parsed[0].record_length,
  }
  let report = @validate.validate_archive([tampered])
  assert_false(report.is_valid())
  let codes = report.diagnostics.map(d => d.code)
  assert_true(codes.contains("BLOCK_DIGEST_MISMATCH"))
  assert_true(codes.contains("PAYLOAD_DIGEST_MISMATCH"))
}

///|
test "validate_archive flags duplicate IDs, bad date, missing target URI, missing profile, and dangling refs" {
  let r1 = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "response"),
      ("WARC-Record-ID", "<urn:uuid:dup>"),
      ("WARC-Date", "2025-02-29T00:00:00Z"),
      ("WARC-Concurrent-To", "<urn:uuid:missing-concurrent>"),
      ("Content-Length", "18"),
    ],
    b"HTTP/1.1 200 OK\r\n\r\n",
  )
  let r2 = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "revisit"),
      ("WARC-Record-ID", "<urn:uuid:dup>"),
      ("WARC-Date", "2026-11-25T10:00:00Z"),
      ("WARC-Target-URI", "https://example.org/"),
      ("WARC-Refers-To", "<urn:uuid:missing-ref>"),
      ("Content-Length", "0"),
    ],
    b"",
  )
  let report = @validate.validate_archive([r1, r2])
  assert_false(report.is_valid())
  let codes = report.diagnostics.map(d => d.code)
  assert_true(codes.contains("DUPLICATE_RECORD_ID"))
  assert_true(codes.contains("INVALID_WARC_DATE"))
  assert_true(codes.contains("MISSING_TARGET_URI"))
  assert_true(codes.contains("CONTENT_LENGTH_MISMATCH"))
  assert_true(codes.contains("MISSING_WARC_PROFILE"))
  assert_true(codes.contains("UNRESOLVED_CONCURRENT_TO"))
  assert_true(codes.contains("UNRESOLVED_REFERS_TO"))
  assert_eq(report.warning_count, 2)
}

///|
test "resolve_revisits resolves ByRecordId, ByUriAndDigest, and Unresolved" {
  let orig = @codec.build_response(
    record_id="<urn:uuid:orig-1>",
    date="2026-11-25T10:00:00Z",
    target_uri="https://example.org/page",
    b"HTTP/1.1 200 OK\r\n\r\nPayload",
  )
  let rev_by_id = @codec.build_revisit(
    record_id="<urn:uuid:rev-1>",
    date="2026-11-25T10:01:00Z",
    target_uri="https://example.org/page",
    profile="http://netpreserve.org/warc/1.1/revisit/identical-payload-digest",
    payload_digest=@digest.format_warc_digest_sha256(b"Payload"),
    refers_to="<urn:uuid:orig-1>",
  )
  let rev_by_uri_digest = @codec.build_revisit(
    record_id="<urn:uuid:rev-2>",
    date="2026-11-25T10:02:00Z",
    target_uri="https://example.org/page",
    profile="http://netpreserve.org/warc/1.1/revisit/identical-payload-digest",
    payload_digest=@digest.format_warc_digest_sha256(b"Payload"),
  )
  let rev_unresolved = @codec.build_revisit(
    record_id="<urn:uuid:rev-3>",
    date="2026-11-25T10:03:00Z",
    target_uri="https://example.org/other",
    profile="http://netpreserve.org/warc/1.1/revisit/identical-payload-digest",
    payload_digest=@digest.format_warc_digest_sha256(b"Missing"),
  )
  let wire = @codec.encode_all([
    orig, rev_by_id, rev_by_uri_digest, rev_unresolved,
  ])
  let parsed = match @codec.parse_all(wire) {
    Ok(p) => p
    Err(_) => fail("parse failed")
  }
  let res = @validate.resolve_revisits(parsed)
  assert_eq(res.length(), 3)
  assert_eq(res[0].match_kind, @validate.ByRecordId)
  assert_eq(res[0].target_index, Some(0))
  assert_eq(res[0].target_record_id, Some("<urn:uuid:orig-1>"))
  assert_eq(res[1].match_kind, @validate.ByUriAndDigest)
  assert_eq(res[1].target_index, Some(0))
  assert_eq(res[2].match_kind, @validate.Unresolved)
  assert_eq(res[2].target_index, None)
}

///|
test "validate_archive verifies SHA-1 digests and WARC/1.0 non-HTTP resource records" {
  let payload = b"resource-bytes"
  let res_rec = @codec.make_record(
    @header.Warc1_0,
    [
      ("WARC-Type", "resource"),
      ("WARC-Record-ID", "<urn:uuid:sha1-res>"),
      ("WARC-Date", "2026-11-25T10:00:00Z"),
      ("WARC-Target-URI", "https://example.org/res.bin"),
      ("WARC-Block-Digest", @digest.format_warc_digest_sha1(payload)),
      ("WARC-Payload-Digest", @digest.format_warc_digest_sha1(payload)),
      ("Content-Type", "application/octet-stream"),
      ("Content-Length", payload.length().to_string()),
    ],
    payload,
  )
  let wire = @codec.encode_record(res_rec, auto_digest=false)
  let parsed = match @codec.parse_all(wire) {
    Ok(p) => p
    Err(_) => fail("parse failed")
  }
  let report = @validate.validate_archive(parsed)
  assert_true(report.is_valid())
  assert_eq(report.error_count, 0)
  assert_eq(report.warning_count, 0)
}

///|
test "validate_archive rejects WARC-Record-ID and WARC-Segment-Origin-ID with inner whitespace or nested angle brackets" {
  let bad_id = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "resource"),
      ("WARC-Record-ID", "<urn:uuid:bad space>"),
      ("WARC-Date", "2026-11-28T00:00:00Z"),
      ("WARC-Target-URI", "https://example.org/a"),
      ("Content-Length", "2"),
    ],
    b"hi",
  )
  let bad_cont = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "continuation"),
      ("WARC-Record-ID", "<urn:uuid:ok-cont>"),
      ("WARC-Date", "2026-11-28T00:00:01Z"),
      ("WARC-Segment-Origin-ID", "<<urn:uuid:nested>>"),
      ("WARC-Segment-Number", "2"),
      ("Content-Length", "2"),
    ],
    b"hi",
  )
  let report = @validate.validate_archive([bad_id, bad_cont])
  assert_false(report.is_valid())
  let codes = report.diagnostics.map(d => d.code)
  assert_true(codes.contains("INVALID_RECORD_ID"))
  assert_true(codes.contains("INVALID_SEGMENT_ORIGIN_ID"))
}

///|
test "validate_archive accepts valid WARC-Payload-Digest on HTTP request, non-HTTP DNS response, 100-Continue, 204/304/HEAD, truncated, Base64/hyphenated, and continuation records" {
  // 1. HTTP POST request with chunked body + valid WARC-Payload-Digest over request entity body
  let post_raw = b"POST /api HTTP/1.1\r\nHost: example.org\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nhello\r\n0\r\n\r\n"
  let req_post = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "request"),
      ("WARC-Record-ID", "<urn:uuid:req-post-1>"),
      ("WARC-Date", "2026-12-04T10:00:00Z"),
      ("WARC-Target-URI", "https://example.org/api"),
      ("Content-Type", "application/http; msgtype=request"),
      ("WARC-Block-Digest", @digest.format_warc_digest_sha256(post_raw)),
      ("WARC-Payload-Digest", @digest.format_warc_digest_sha256(b"hello")),
      ("Content-Length", post_raw.length().to_string()),
    ],
    post_raw,
  )
  // 2. HTTP GET request with empty entity body + sha-1 Base64 digest
  let get_raw = b"GET /empty HTTP/1.1\r\nHost: example.org\r\n\r\n"
  let req_get = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "request"),
      ("WARC-Record-ID", "<urn:uuid:req-get-1>"),
      ("WARC-Date", "2026-12-04T10:00:01Z"),
      ("WARC-Target-URI", "https://example.org/empty"),
      ("Content-Type", "application/http; msgtype=request"),
      ("WARC-Block-Digest", @digest.format_warc_digest_sha256(get_raw)),
      ("WARC-Payload-Digest", "sha-1:2jmj7l5rSw0yVb/vlWAYkK/YBwk="),
      ("Content-Length", get_raw.length().to_string()),
    ],
    get_raw,
  )
  // 3. Non-HTTP DNS response (Content-Type: text/dns) with valid payload digest over raw DNS bytes
  let dns_raw = b"20261204100002\nexample.org.\t300\tIN\tA\t93.184.216.34\n"
  let resp_dns = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "response"),
      ("WARC-Record-ID", "<urn:uuid:resp-dns-1>"),
      ("WARC-Date", "2026-12-04T10:00:02Z"),
      ("WARC-Target-URI", "dns:example.org"),
      ("Content-Type", "text/dns"),
      ("WARC-Block-Digest", @digest.format_warc_digest_sha256(dns_raw)),
      ("WARC-Payload-Digest", @digest.format_warc_digest_sha256(dns_raw)),
      ("Content-Length", dns_raw.length().to_string()),
    ],
    dns_raw,
  )
  // 4. HTTP 100 Continue interim response followed by 200 OK
  let interim_raw = b"HTTP/1.1 100 Continue\r\n\r\nHTTP/1.1 200 OK\r\nContent-Type: text/plain\r\n\r\nfinal-body"
  let resp_interim = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "response"),
      ("WARC-Record-ID", "<urn:uuid:resp-100-1>"),
      ("WARC-Date", "2026-12-04T10:00:03Z"),
      ("WARC-Target-URI", "https://example.org/upload"),
      ("Content-Type", "application/http; msgtype=response"),
      ("WARC-Block-Digest", @digest.format_warc_digest_sha256(interim_raw)),
      ("WARC-Payload-Digest", @digest.format_warc_digest_sha256(b"final-body")),
      ("Content-Length", interim_raw.length().to_string()),
    ],
    interim_raw,
  )
  // 5. HTTP 304 Not Modified + HEAD response with empty body and Transfer-Encoding: chunked
  let resp304_raw = b"HTTP/1.1 304 Not Modified\r\nTransfer-Encoding: chunked\r\n\r\n"
  let resp_304 = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "response"),
      ("WARC-Record-ID", "<urn:uuid:resp-304-1>"),
      ("WARC-Date", "2026-12-04T10:00:04Z"),
      ("WARC-Target-URI", "https://example.org/cached"),
      ("Content-Type", "application/http; msgtype=response"),
      ("WARC-Block-Digest", @digest.format_warc_digest_sha256(resp304_raw)),
      (
        "WARC-Payload-Digest", "sha-256:47DEQpj8HBSa+/TImW+5JCeuQeRkm5NMpJWZG3hSuFU=",
      ),
      ("Content-Length", resp304_raw.length().to_string()),
    ],
    resp304_raw,
  )
  let head_req_raw = b"HEAD /item HTTP/1.1\r\nHost: example.org\r\n\r\n"
  let head_req = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "request"),
      ("WARC-Record-ID", "<urn:uuid:req-head-1>"),
      ("WARC-Date", "2026-12-04T10:00:05Z"),
      ("WARC-Target-URI", "https://example.org/item"),
      ("WARC-Concurrent-To", "<urn:uuid:resp-head-1>"),
      ("Content-Type", "application/http; msgtype=request"),
      ("WARC-Block-Digest", @digest.format_warc_digest_sha256(head_req_raw)),
      ("Content-Length", head_req_raw.length().to_string()),
    ],
    head_req_raw,
  )
  let head_resp_raw = b"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n"
  let head_resp = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "response"),
      ("WARC-Record-ID", "<urn:uuid:resp-head-1>"),
      ("WARC-Date", "2026-12-04T10:00:05Z"),
      ("WARC-Target-URI", "https://example.org/item"),
      ("WARC-Concurrent-To", "<urn:uuid:req-head-1>"),
      ("Content-Type", "application/http; msgtype=response"),
      ("WARC-Block-Digest", @digest.format_warc_digest_sha256(head_resp_raw)),
      ("WARC-Payload-Digest", @digest.format_warc_digest_sha256(b"")),
      ("Content-Length", head_resp_raw.length().to_string()),
    ],
    head_resp_raw,
  )
  // 6. Truncated HTTP chunked response with pre-truncation WARC-Payload-Digest (ISO 28500 §5.10/§5.13)
  let trunc_raw = b"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n20\r\npartial-chunk-cut-off"
  let resp_trunc = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "response"),
      ("WARC-Record-ID", "<urn:uuid:resp-trunc-1>"),
      ("WARC-Date", "2026-12-04T10:00:06Z"),
      ("WARC-Target-URI", "https://example.org/huge"),
      ("Content-Type", "application/http; msgtype=response"),
      ("WARC-Truncated", "length"),
      ("WARC-Block-Digest", @digest.format_warc_digest_sha256(trunc_raw)),
      (
        "WARC-Payload-Digest",
        @digest.format_warc_digest_sha256(b"full-untruncated-payload"),
      ),
      ("Content-Length", trunc_raw.length().to_string()),
    ],
    trunc_raw,
  )
  // 7. Segmented response where continuation also carries logical WARC-Payload-Digest (ISO 28500 §5.10)
  let seg1_bytes = b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\n\r\nHello "
  let seg2_bytes = b"World!"
  let full_digest = @digest.format_warc_digest_sha256(b"Hello World!")
  let seg_orig = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "response"),
      ("WARC-Record-ID", "<urn:uuid:seg-cont-pd-1>"),
      ("WARC-Date", "2026-12-04T10:00:07Z"),
      ("WARC-Target-URI", "https://example.org/seg"),
      ("Content-Type", "application/http; msgtype=response"),
      ("WARC-Segment-Number", "1"),
      ("WARC-Payload-Digest", full_digest),
      ("WARC-Block-Digest", @digest.format_warc_digest_sha256(seg1_bytes)),
      ("Content-Length", seg1_bytes.length().to_string()),
    ],
    seg1_bytes,
  )
  let seg_cont = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "continuation"),
      ("WARC-Record-ID", "<urn:uuid:seg-cont-pd-2>"),
      ("WARC-Date", "2026-12-04T10:00:07Z"),
      ("WARC-Target-URI", "https://example.org/seg"),
      ("WARC-Segment-Origin-ID", "<urn:uuid:seg-cont-pd-1>"),
      ("WARC-Segment-Number", "2"),
      (
        "WARC-Segment-Total-Length",
        (seg1_bytes.length() + seg2_bytes.length()).to_string(),
      ),
      ("WARC-Payload-Digest", full_digest),
      ("WARC-Block-Digest", @digest.format_warc_digest_sha256(seg2_bytes)),
      ("Content-Length", seg2_bytes.length().to_string()),
    ],
    seg2_bytes,
  )
  let report = @validate.validate_archive([
    req_post, req_get, resp_dns, resp_interim, resp_304, head_req, head_resp, resp_trunc,
    seg_orig, seg_cont,
  ])
  assert_true(report.is_valid())
  assert_eq(report.error_count, 0)
  assert_eq(report.warning_count, 0)
}

///|
test "validate_archive handles bodiless 204 and CONNECT 2xx chunked responses, segmented revisit, WARC/1.0 fractional warning, and canonical resolve_revisits" {
  // 1. Standalone bodiless 204 chunked response with valid empty payload digest
  let bodiless_raw = b"HTTP/1.1 204 No Content\r\nTransfer-Encoding: chunked\r\n\r\n"
  let bodiless_204 = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "response"),
      ("WARC-Record-ID", "<urn:uuid:bodiless-204>"),
      ("WARC-Date", "2026-12-04T12:10:00Z"),
      ("WARC-Target-URI", "https://example.org/no-content"),
      ("Content-Type", "application/http; msgtype=response"),
      ("WARC-Block-Digest", @digest.format_warc_digest_sha256(bodiless_raw)),
      ("WARC-Payload-Digest", @digest.format_warc_digest_sha256(b"")),
      ("Content-Length", bodiless_raw.length().to_string()),
    ],
    bodiless_raw,
  )
  // Verify encode_record(auto_digest=true) preserves empty-body chunked WARC-Payload-Digest on 204
  let reencoded = @codec.parse_all(@codec.encode_record(bodiless_204)).unwrap()
  assert_eq(
    reencoded[0].header.payload_digest(),
    Some(@digest.format_warc_digest_sha256(b"")),
  )

  // 2. Concurrent CONNECT 200 chunked response
  let conn_req_raw = b"CONNECT example.org:443 HTTP/1.1\r\nHost: example.org:443\r\n\r\n"
  let conn_req = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "request"),
      ("WARC-Record-ID", "<urn:uuid:conn-req>"),
      ("WARC-Date", "2026-12-04T12:10:01Z"),
      ("WARC-Target-URI", "https://example.org:443/"),
      ("WARC-Concurrent-To", "<urn:uuid:conn-resp>"),
      ("Content-Type", "application/http; msgtype=request"),
      ("Content-Length", conn_req_raw.length().to_string()),
    ],
    conn_req_raw,
  )
  let conn_resp_raw = b"HTTP/1.1 200 Connection Established\r\nTransfer-Encoding: chunked\r\n\r\n"
  let conn_resp = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "response"),
      ("WARC-Record-ID", "<urn:uuid:conn-resp>"),
      ("WARC-Date", "2026-12-04T12:10:01Z"),
      ("WARC-Target-URI", "https://example.org:443/"),
      ("Content-Type", "application/http; msgtype=response"),
      ("WARC-Block-Digest", @digest.format_warc_digest_sha256(conn_resp_raw)),
      ("WARC-Payload-Digest", @digest.format_warc_digest_sha256(b"")),
      ("Content-Length", conn_resp_raw.length().to_string()),
    ],
    conn_resp_raw,
  )

  // 3. Segmented revisit carrying original payload digest (must NOT false-error)
  let rev_s1 = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "revisit"),
      ("WARC-Record-ID", "<urn:uuid:seg-rev-1>"),
      ("WARC-Date", "2026-12-04T12:10:02Z"),
      ("WARC-Target-URI", "https://example.org/page"),
      (
        "WARC-Profile", "http://netpreserve.org/warc/1.1/revisit/identical-payload-digest",
      ),
      ("WARC-Segment-Number", "1"),
      (
        "WARC-Payload-Digest",
        @digest.format_warc_digest_sha256(b"original-body"),
      ),
      ("Content-Type", "application/http; msgtype=response"),
      ("Content-Length", "17"),
    ],
    b"HTTP/1.1 200 OK\r\n",
  )
  let rev_s2 = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "continuation"),
      ("WARC-Record-ID", "<urn:uuid:seg-rev-2>"),
      ("WARC-Date", "2026-12-04T12:10:02Z"),
      ("WARC-Target-URI", "https://example.org/page"),
      ("WARC-Segment-Origin-ID", "<urn:uuid:seg-rev-1>"),
      ("WARC-Segment-Number", "2"),
      ("WARC-Segment-Total-Length", "19"),
      ("Content-Length", "2"),
    ],
    b"\r\n",
  )
  let rep_ok = @validate.validate_archive([
    bodiless_204, conn_req, conn_resp, rev_s1, rev_s2,
  ])
  assert_true(rep_ok.is_valid())
  assert_eq(rep_ok.error_count, 0)
  assert_eq(rep_ok.warning_count, 0)

  // 4. WARC/1.0 fractional date emits Warning("WARC10_FRACTIONAL_DATE")
  let w10_frac = @codec.make_record(
    @header.Warc1_0,
    [
      ("WARC-Type", "warcinfo"),
      ("WARC-Record-ID", "<urn:uuid:w10-frac>"),
      ("WARC-Date", "2026-12-04T12:10:03.123Z"),
      ("Content-Length", "2"),
    ],
    b"ok",
  )
  let rep_w10 = @validate.validate_archive([w10_frac])
  assert_true(rep_w10.is_valid())
  assert_true(
    rep_w10.diagnostics.iter().any(d => d.code == "WARC10_FRACTIONAL_DATE"),
  )

  // 5. Canonical digest matching (Base32 <-> Base64 hyphenated), WARC-Refers-To-Target-URI,
  //    empty-digest non-match, and cycle / non-payload target rejection in resolve_revisits
  let orig = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "response"),
      ("WARC-Record-ID", "<urn:uuid:orig-canon>"),
      ("WARC-Date", "2026-12-04T10:00:00Z"),
      ("WARC-Target-URI", "<https://example.org/orig>"),
      ("WARC-Payload-Digest", "sha1:3I42H3S6NNFQ2MSVX7XZKYAYSCX5QBYJ"),
      ("Content-Length", "19"),
    ],
    b"HTTP/1.1 200 OK\r\n\r\n",
  )
  let rev_b64 = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "revisit"),
      ("WARC-Record-ID", "<urn:uuid:rev-b64>"),
      ("WARC-Date", "2026-12-04T11:00:00Z"),
      ("WARC-Target-URI", "https://example.org/moved"),
      ("WARC-Refers-To-Target-URI", "https://example.org/orig"),
      ("WARC-Payload-Digest", "sha-1:2jmj7l5rSw0yVb/vlWAYkK/YBwk="),
      (
        "WARC-Profile", "http://netpreserve.org/warc/1.1/revisit/identical-payload-digest",
      ),
      ("Content-Length", "0"),
    ],
    b"",
  )
  let rev_cycle_a = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "revisit"),
      ("WARC-Record-ID", "<urn:uuid:cyc-a>"),
      ("WARC-Date", "2026-12-04T11:01:00Z"),
      ("WARC-Target-URI", "https://example.org/cyc"),
      ("WARC-Refers-To", "<urn:uuid:cyc-b>"),
      (
        "WARC-Profile", "http://netpreserve.org/warc/1.1/revisit/server-not-modified",
      ),
      ("Content-Length", "0"),
    ],
    b"",
  )
  let rev_cycle_b = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "revisit"),
      ("WARC-Record-ID", "<urn:uuid:cyc-b>"),
      ("WARC-Date", "2026-12-04T11:02:00Z"),
      ("WARC-Target-URI", "https://example.org/cyc"),
      ("WARC-Refers-To", "<urn:uuid:cyc-a>"),
      (
        "WARC-Profile", "http://netpreserve.org/warc/1.1/revisit/server-not-modified",
      ),
      ("Content-Length", "0"),
    ],
    b"",
  )
  let rev_to_req = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "revisit"),
      ("WARC-Record-ID", "<urn:uuid:rev-to-req>"),
      ("WARC-Date", "2026-12-04T11:03:00Z"),
      ("WARC-Target-URI", "https://example.org/req-ref"),
      ("WARC-Refers-To", "<urn:uuid:conn-req>"),
      (
        "WARC-Profile", "http://netpreserve.org/warc/1.1/revisit/server-not-modified",
      ),
      ("Content-Length", "0"),
    ],
    b"",
  )
  let resolved = @validate.resolve_revisits([
    orig, conn_req, rev_b64, rev_cycle_a, rev_cycle_b, rev_to_req,
  ])
  assert_eq(resolved.length(), 4)
  assert_eq(resolved[0].match_kind, @validate.ByUriAndDigest)
  assert_eq(resolved[0].target_record_id, Some("<urn:uuid:orig-canon>"))
  assert_eq(resolved[1].match_kind, @validate.Unresolved)
  assert_eq(resolved[2].match_kind, @validate.Unresolved)
  assert_eq(resolved[3].match_kind, @validate.Unresolved)
}

///|
test "resolve_revisits and validate_archive handle RFC 3986 URI equivalence, Content-Length truncation, and SHA-512/MD5 digests" {
  // 1. Revisit resolution across RFC 3986 equivalent URIs + MD5/SHA-512 cross-encoding digests
  let orig_payload = b"RFC 3986 normalized payload"
  let orig = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "resource"),
      ("WARC-Record-ID", "<urn:uuid:rfc3986-orig>"),
      ("WARC-Date", "2026-12-07T10:00:00Z"),
      ("WARC-Target-URI", "https://example.org/docs/index.html?k=~1"),
      ("WARC-Block-Digest", @digest.format_warc_digest_sha512(orig_payload)),
      ("WARC-Payload-Digest", @digest.format_warc_digest_sha512(orig_payload)),
      ("Content-Length", orig_payload.length().to_string()),
    ],
    orig_payload,
  )
  let rev_equiv = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "revisit"),
      ("WARC-Record-ID", "<urn:uuid:rfc3986-rev-ok>"),
      ("WARC-Date", "2026-12-07T10:05:00Z"),
      (
        "WARC-Target-URI", "HTTPS://Example.ORG:443/docs/./sub/../index.html?k=%7e1",
      ),
      (
        "WARC-Profile", "http://netpreserve.org/warc/1.1/revisit/identical-payload-digest",
      ),
      (
        "WARC-Payload-Digest",
        "sha-512:" + @digest.hex_encode(@digest.sha512(orig_payload)),
      ),
      ("Content-Length", "0"),
    ],
    b"",
  )
  // Different scheme (http vs https) must NOT cross-match even with identical digest
  let rev_diff_scheme = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "revisit"),
      ("WARC-Record-ID", "<urn:uuid:rfc3986-rev-scheme>"),
      ("WARC-Date", "2026-12-07T10:06:00Z"),
      ("WARC-Target-URI", "http://example.org/docs/index.html?k=~1"),
      (
        "WARC-Profile", "http://netpreserve.org/warc/1.1/revisit/identical-payload-digest",
      ),
      ("WARC-Payload-Digest", @digest.format_warc_digest_sha512(orig_payload)),
      ("Content-Length", "0"),
    ],
    b"",
  )
  let resolved = @validate.resolve_revisits([orig, rev_equiv, rev_diff_scheme])
  assert_eq(resolved.length(), 2)
  assert_eq(resolved[0].match_kind, @validate.ByUriAndDigest)
  assert_eq(resolved[0].target_record_id, Some("<urn:uuid:rfc3986-orig>"))
  assert_eq(resolved[1].match_kind, @validate.Unresolved)

  // 2. Segmented record with RFC 3986 equivalent WARC-Target-URI and SHA-512 payload digest validates cleanly
  let seg1_bytes = b"hello "
  let seg2_bytes = b"segments"
  let full_seg = b"hello segments"
  let seg1 = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "resource"),
      ("WARC-Record-ID", "<urn:uuid:rfc3986-seg-1>"),
      ("WARC-Date", "2026-12-07T10:10:00Z"),
      ("WARC-Target-URI", "HTTP://Example.ORG:80/a/b/../c"),
      ("WARC-Segment-Number", "1"),
      ("WARC-Block-Digest", @digest.format_warc_digest_md5(seg1_bytes)),
      ("WARC-Payload-Digest", @digest.format_warc_digest_sha512(full_seg)),
      ("Content-Length", seg1_bytes.length().to_string()),
    ],
    seg1_bytes,
  )
  let seg2 = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "continuation"),
      ("WARC-Record-ID", "<urn:uuid:rfc3986-seg-2>"),
      ("WARC-Date", "2026-12-07T10:10:00Z"),
      ("WARC-Target-URI", "http://example.org/a/c"),
      ("WARC-Segment-Origin-ID", "<urn:uuid:rfc3986-seg-1>"),
      ("WARC-Segment-Number", "2"),
      ("WARC-Segment-Total-Length", full_seg.length().to_string()),
      ("WARC-Block-Digest", @digest.format_warc_digest_sha384(seg2_bytes)),
      ("WARC-Payload-Digest", @digest.format_warc_digest_sha512(full_seg)),
      ("Content-Length", seg2_bytes.length().to_string()),
    ],
    seg2_bytes,
  )
  // 3. HTTP response with Content-Length: 5 + trailing bytes verifies WARC-Payload-Digest over first 5 bytes
  let cl_http = b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 5\r\n\r\nHelloEXTRA"
  let cl_rec = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "response"),
      ("WARC-Record-ID", "<urn:uuid:cl-trunc-resp>"),
      ("WARC-Date", "2026-12-07T10:11:00Z"),
      ("WARC-Target-URI", "https://example.org/cl"),
      ("Content-Type", "application/http; msgtype=response"),
      ("WARC-Block-Digest", @digest.format_warc_digest_sha256(cl_http)),
      ("WARC-Payload-Digest", @digest.format_warc_digest_sha256(b"Hello")),
      ("Content-Length", cl_http.length().to_string()),
    ],
    cl_http,
  )
  let rep = @validate.validate_archive([orig, seg1, seg2, cl_rec])
  assert_true(rep.is_valid())
  assert_eq(rep.error_count, 0)
  assert_eq(rep.warning_count, 0)
}

///|
test "validate_archive accepts Common Crawl request-targeted revisit with original capture hints" {
  let req_raw = b"GET / HTTP/1.1\r\nHost: example.org\r\n\r\n"
  let req = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "request"),
      ("WARC-Record-ID", "<urn:uuid:cc-req>"),
      ("WARC-Date", "2025-09-11T02:38:09Z"),
      ("WARC-Target-URI", "http://example.org/"),
      ("Content-Type", "application/http; msgtype=request"),
      ("Content-Length", req_raw.length().to_string()),
    ],
    req_raw,
  )
  let rev_payload = b"HTTP/1.1 304 Not Modified\r\nContent-Length: 0\r\n\r\n"
  let rev = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "revisit"),
      ("WARC-Record-ID", "<urn:uuid:cc-rev>"),
      ("WARC-Date", "2025-09-11T02:38:09Z"),
      ("WARC-Target-URI", "http://example.org/"),
      ("Content-Type", "message/http"),
      (
        "WARC-Profile", "http://netpreserve.org/warc/1.1/revisit/server-not-modified",
      ),
      ("WARC-Refers-To", "<urn:uuid:cc-req>"),
      ("WARC-Refers-To-Target-URI", "http://example.org/"),
      ("WARC-Refers-To-Date", "2025-08-11T20:09:54Z"),
      ("WARC-Block-Digest", @digest.format_warc_digest_sha1(rev_payload)),
      ("Content-Length", rev_payload.length().to_string()),
    ],
    rev_payload,
  )
  let rep = @validate.validate_archive([req, rev])
  assert_true(rep.is_valid())
  assert_eq(rep.error_count, 0)
  assert_eq(rep.warning_count, 0)
  let resolved = @validate.resolve_revisits([req, rev])
  assert_eq(resolved.length(), 1)
  assert_eq(resolved[0].match_kind, @validate.Unresolved)

  let rev_no_hints = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "revisit"),
      ("WARC-Record-ID", "<urn:uuid:cc-rev-no-hints>"),
      ("WARC-Date", "2025-09-11T02:38:09Z"),
      ("WARC-Target-URI", "http://example.org/"),
      ("Content-Type", "message/http"),
      (
        "WARC-Profile", "http://netpreserve.org/warc/1.1/revisit/server-not-modified",
      ),
      ("WARC-Refers-To", "<urn:uuid:cc-req>"),
      ("Content-Length", rev_payload.length().to_string()),
    ],
    rev_payload,
  )
  let rep_bad = @validate.validate_archive([req, rev_no_hints])
  assert_false(rep_bad.is_valid())
  assert_true(
    rep_bad.diagnostics.iter().any(d => d.code == "INVALID_REFERS_TO"),
  )
}

///|
test "validate_archive verifies revisit payload digest by URI without WARC-Refers-To" {
  let orig_raw = b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\n\r\nhello"
  let orig = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "response"),
      ("WARC-Record-ID", "<urn:uuid:rev-uri-orig>"),
      ("WARC-Date", "2026-12-07T10:00:00Z"),
      ("WARC-Target-URI", "https://example.org/x"),
      ("Content-Type", "application/http; msgtype=response"),
      ("WARC-Block-Digest", @digest.format_warc_digest_sha256(orig_raw)),
      ("WARC-Payload-Digest", @digest.format_warc_digest_sha256(b"hello")),
      ("Content-Length", orig_raw.length().to_string()),
    ],
    orig_raw,
  )
  let rev_bogus = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "revisit"),
      ("WARC-Record-ID", "<urn:uuid:rev-uri-bogus>"),
      ("WARC-Date", "2026-12-07T10:05:00Z"),
      ("WARC-Target-URI", "https://example.org/x"),
      (
        "WARC-Profile", "http://netpreserve.org/warc/1.1/revisit/identical-payload-digest",
      ),
      ("WARC-Payload-Digest", @digest.format_warc_digest_sha256(b"bogus")),
      ("Content-Length", "0"),
    ],
    b"",
  )
  let rep_x = @validate.validate_archive([rev_bogus])
  assert_true(rep_x.is_valid())
  assert_eq(rep_x.error_count, 0)
  assert_eq(rep_x.warning_count, 1)
  assert_true(rep_x.diagnostics.iter().any(d => d.code == "UNRESOLVED_REVISIT"))
  let rep_ba = @validate.validate_archive([orig, rev_bogus])
  assert_true(rep_ba.is_valid())
  assert_eq(rep_ba.error_count, 0)
  assert_eq(rep_ba.warning_count, 1)
  assert_true(
    rep_ba.diagnostics.iter().any(d => d.code == "UNRESOLVED_REVISIT"),
  )

  let rev_ref_uri = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "revisit"),
      ("WARC-Record-ID", "<urn:uuid:rev-uri-ref-bogus>"),
      ("WARC-Date", "2026-12-07T10:05:00Z"),
      ("WARC-Target-URI", "https://example.org/moved"),
      ("WARC-Refers-To-Target-URI", "https://example.org/x"),
      (
        "WARC-Profile", "http://netpreserve.org/warc/1.1/revisit/identical-payload-digest",
      ),
      ("WARC-Payload-Digest", @digest.format_warc_digest_sha256(b"bogus")),
      ("Content-Length", "0"),
    ],
    b"",
  )
  let rep_y = @validate.validate_archive([orig, rev_ref_uri])
  assert_true(rep_y.is_valid())
  assert_eq(rep_y.error_count, 0)
  assert_eq(rep_y.warning_count, 1)
  assert_true(rep_y.diagnostics.iter().any(d => d.code == "UNRESOLVED_REVISIT"))

  let rev_good = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "revisit"),
      ("WARC-Record-ID", "<urn:uuid:rev-uri-good>"),
      ("WARC-Date", "2026-12-07T10:05:00Z"),
      ("WARC-Target-URI", "https://example.org/x"),
      (
        "WARC-Profile", "http://netpreserve.org/warc/1.1/revisit/identical-payload-digest",
      ),
      ("WARC-Payload-Digest", @digest.format_warc_digest_sha256(b"hello")),
      ("Content-Length", "0"),
    ],
    b"",
  )
  let rep_good = @validate.validate_archive([orig, rev_good])
  assert_true(rep_good.is_valid())
  assert_eq(rep_good.error_count, 0)
  assert_eq(rep_good.warning_count, 0)

  let rev_date_bad = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "revisit"),
      ("WARC-Record-ID", "<urn:uuid:rev-uri-date-bogus>"),
      ("WARC-Date", "2026-12-07T10:05:00Z"),
      ("WARC-Target-URI", "https://example.org/x"),
      ("WARC-Refers-To-Target-URI", "https://example.org/x"),
      ("WARC-Refers-To-Date", "2026-12-07T10:00:00Z"),
      (
        "WARC-Profile", "http://netpreserve.org/warc/1.1/revisit/identical-payload-digest",
      ),
      ("WARC-Payload-Digest", @digest.format_warc_digest_sha256(b"bogus")),
      ("Content-Length", "0"),
    ],
    b"",
  )
  let rep_date_bad = @validate.validate_archive([orig, rev_date_bad])
  assert_false(rep_date_bad.is_valid())
  assert_true(
    rep_date_bad.diagnostics
    .iter()
    .any(d => d.code == "PAYLOAD_DIGEST_MISMATCH"),
  )
}

///|
test "validate_archive accepts cross-file conversion WARC-Refers-To without warning" {
  let conv = @codec.build_conversion(
    record_id="<urn:uuid:conv-1>",
    date="2026-11-25T10:00:00Z",
    target_uri="https://example.org/page",
    content_type="text/plain",
    b"Extracted text",
    refers_to="<urn:uuid:response-in-warc-file>",
  )
  let report = @validate.validate_archive([conv])
  assert_true(report.is_valid())
  assert_eq(report.error_count, 0)
  assert_eq(report.warning_count, 0)
  let bad = @codec.build_conversion(
    record_id="<urn:uuid:conv-2>",
    date="2026-11-25T10:00:00Z",
    target_uri="https://example.org/page",
    content_type="text/plain",
    b"Extracted text",
    refers_to="urn:uuid:not-angle-wrapped",
  )
  let bad_report = @validate.validate_archive([bad])
  assert_false(bad_report.is_valid())
  assert_true(
    bad_report.diagnostics.map(d => d.code).contains("INVALID_REFERS_TO"),
  )
}
