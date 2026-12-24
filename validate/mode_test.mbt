///|
fn mode_count_code(report : @validate.ValidationReport, code : String) -> Int32 {
  let mut count = 0
  for d in report.diagnostics {
    if d.code == code {
      count = count + 1
    }
  }
  count
}

///|
fn mode_first_message(
  report : @validate.ValidationReport,
  code : String,
) -> String {
  for d in report.diagnostics {
    if d.code == code {
      return d.message
    }
  }
  ""
}

///|
test "strict and compat raw-chunked payload digest diagnostic" {
  let raw_http = b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nHello\r\n6\r\n World\r\n0\r\n\r\n"
  let raw_body = b"5\r\nHello\r\n6\r\n World\r\n0\r\n\r\n"
  let entity = b"Hello World"
  let raw_pd = @digest.format_warc_digest_sha1(raw_body)
  let entity_pd = @digest.format_warc_digest_sha1(entity)
  let wrong_pd = @digest.format_warc_digest_sha1(b"neither")
  let make = fn(pd : String) {
    @codec.make_record(
      @header.Warc1_1,
      [
        ("WARC-Type", "response"),
        ("WARC-Record-ID", "<urn:uuid:raw-chunked>"),
        ("WARC-Date", "2026-12-24T00:00:00Z"),
        ("WARC-Target-URI", "https://example.org/chunked"),
        ("Content-Type", "application/http; msgtype=response"),
        ("WARC-Block-Digest", @digest.format_warc_digest_sha1(raw_http)),
        ("WARC-Payload-Digest", pd),
        ("Content-Length", raw_http.length().to_string()),
      ],
      raw_http,
    )
  }
  // Strict (default): raw-chunked digest is an explicit error.
  let strict = @validate.validate_archive([make(raw_pd)])
  assert_false(strict.is_valid())
  assert_eq(strict.error_count, 1)
  assert_eq(strict.warning_count, 0)
  assert_eq(mode_count_code(strict, "PAYLOAD_DIGEST_MATCHES_RAW_CHUNKED"), 1)
  assert_eq(mode_count_code(strict, "PAYLOAD_DIGEST_MISMATCH"), 0)
  assert_true(
    mode_first_message(strict, "PAYLOAD_DIGEST_MATCHES_RAW_CHUNKED").contains(
      "raw chunked",
    ),
  )
  let strict_opts = @validate.validate_archive_with_options(
    [make(raw_pd)],
    @validate.ValidationOptions::strict(),
  )
  assert_eq(strict_opts, strict)
  // Compat: same diagnostic downgraded to Warning; archive is valid with 1 warning.
  let compat = @validate.validate_archive_with_options(
    [make(raw_pd)],
    @validate.ValidationOptions::compat(),
  )
  assert_true(compat.is_valid())
  assert_eq(compat.error_count, 0)
  assert_eq(compat.warning_count, 1)
  assert_eq(mode_count_code(compat, "PAYLOAD_DIGEST_MATCHES_RAW_CHUNKED"), 1)
  assert_eq(compat.diagnostics[0].severity, @validate.Warning)
  let compat_short = @validate.validate_archive_compat([make(raw_pd)])
  assert_eq(compat_short, compat)
  // Spec-correct dechunked digest passes in both modes.
  let strict_ok = @validate.validate_archive([make(entity_pd)])
  assert_true(strict_ok.is_valid())
  assert_eq(strict_ok.error_count, 0)
  assert_eq(strict_ok.warning_count, 0)
  let compat_ok = @validate.validate_archive_compat([make(entity_pd)])
  assert_true(compat_ok.is_valid())
  assert_eq(compat_ok.error_count, 0)
  assert_eq(compat_ok.warning_count, 0)
  // Digest matching neither entity nor raw chunked body stays an error in compat.
  let compat_bad = @validate.validate_archive_compat([make(wrong_pd)])
  assert_false(compat_bad.is_valid())
  assert_eq(compat_bad.error_count, 1)
  assert_eq(mode_count_code(compat_bad, "PAYLOAD_DIGEST_MISMATCH"), 1)
  assert_eq(
    mode_count_code(compat_bad, "PAYLOAD_DIGEST_MATCHES_RAW_CHUNKED"),
    0,
  )
}

///|
test "duplicate WARC-Record-ID summarized once per duplicated ID" {
  let r1 = @codec.build_warcinfo(
    record_id="<urn:uuid:dup-id>",
    date="2026-12-24T10:00:00Z",
    b"a: 1\r\n",
  )
  let r2 = @codec.build_resource(
    record_id="<urn:uuid:dup-id>",
    date="2026-12-24T10:00:01Z",
    target_uri="https://example.org/1",
    content_type="text/plain",
    b"one",
  )
  let r3 = @codec.build_resource(
    record_id="<urn:uuid:dup-id>",
    date="2026-12-24T10:00:02Z",
    target_uri="https://example.org/2",
    content_type="text/plain",
    b"two",
  )
  let strict = @validate.validate_archive([r1, r2, r3])
  assert_false(strict.is_valid())
  assert_eq(mode_count_code(strict, "DUPLICATE_RECORD_ID"), 1)
  let msg = mode_first_message(strict, "DUPLICATE_RECORD_ID")
  assert_true(msg.contains("3 times"))
  assert_true(msg.contains("#0"))
  assert_true(msg.contains("#1"))
  assert_true(msg.contains("#2"))
  let compat = @validate.validate_archive_compat([r1, r2, r3])
  assert_eq(mode_count_code(compat, "DUPLICATE_RECORD_ID"), 1)
  assert_eq(compat.error_count, strict.error_count)
}

///|
test "lenient parse returns complete prefix plus TRUNCATED_ARCHIVE diagnostic" {
  let r1 = @codec.build_warcinfo(
    record_id="<urn:uuid:lenient-1>",
    date="2026-12-24T10:00:00Z",
    b"software: moon-warc\r\n",
  )
  let r2 = @codec.build_resource(
    record_id="<urn:uuid:lenient-2>",
    date="2026-12-24T10:00:01Z",
    target_uri="https://example.org/lenient",
    content_type="text/plain",
    b"payload-that-will-be-truncated",
  )
  let full = @codec.encode_all([r1, r2])
  // Complete input: complete=true, no diagnostics.
  let ok = @validate.parse_archive_lenient(full)
  assert_true(ok.complete)
  assert_eq(ok.records.length(), 2)
  assert_eq(ok.diagnostics.length(), 0)
  // Truncate the second record's payload: prefix is 1 complete record.
  let truncated = full[:full.length() - 8]
  assert_true(@codec.parse_all(truncated) is Err(_))
  let res = @validate.parse_archive_lenient(truncated)
  assert_false(res.complete)
  assert_eq(res.records.length(), 1)
  assert_eq(res.records[0].header.record_id(), Some("<urn:uuid:lenient-1>"))
  assert_eq(res.diagnostics.length(), 1)
  assert_eq(res.diagnostics[0].severity, @validate.Error)
  assert_eq(res.diagnostics[0].code, "TRUNCATED_ARCHIVE")
  assert_true(res.diagnostics[0].message.contains("truncated"))
  // Misaligned trailing separator after a complete record (example-trunc.warc shape):
  // first record is valid; second record declares Content-Length 2 bytes too long.
  let r3 = @codec.build_resource(
    record_id="<urn:uuid:lenient-3>",
    date="2026-12-24T10:00:03Z",
    target_uri="https://example.org/after-bad",
    content_type="text/plain",
    b"after",
  )
  let bad_wire = b"WARC/1.1\r\nWARC-Type: resource\r\nWARC-Record-ID: <urn:uuid:lenient-bad>\r\nWARC-Date: 2026-12-24T10:00:02Z\r\nWARC-Target-URI: https://example.org/bad\r\nContent-Type: text/plain\r\nContent-Length: 7\r\n\r\nshort\r\n\r\n"
  let combined = @codec.encode_all([r1]) + bad_wire + @codec.encode_all([r3])
  assert_true(
    @codec.parse_all(combined) is Err(@codec.InvalidTrailingSeparator(_)),
  )
  let res2 = @validate.parse_archive_lenient(combined)
  assert_false(res2.complete)
  assert_eq(res2.records.length(), 1)
  assert_eq(res2.diagnostics.length(), 1)
  assert_eq(res2.diagnostics[0].code, "TRUNCATED_ARCHIVE")
  assert_eq(res2.diagnostics[0].record_index, 1)
  // Gzip lenient parse: truncate the trailing gzip member.
  let gz = @codec.encode_all_gz([r1, r2])
  let gz_trunc = gz[:gz.length() - 8]
  assert_true(@codec.parse_all_gz(gz_trunc) is Err(_))
  let gz_res = @validate.parse_archive_gz_lenient(gz_trunc)
  assert_false(gz_res.complete)
  assert_eq(gz_res.records.length(), 1)
  assert_eq(gz_res.diagnostics.length(), 1)
  assert_eq(gz_res.diagnostics[0].code, "TRUNCATED_ARCHIVE")
  // Unsupported version is a PARSE_ERROR, not silently complete.
  let old = b"WARC/0.18\r\nWARC-Type: warcinfo\r\nWARC-Record-ID: <urn:uuid:old>\r\nWARC-Date: 2008-04-30T20:48:25Z\r\nContent-Length: 0\r\n\r\n\r\n\r\n"
  let old_res = @validate.parse_archive_lenient(old)
  assert_false(old_res.complete)
  assert_eq(old_res.records.length(), 0)
  assert_eq(old_res.diagnostics.length(), 1)
  assert_eq(old_res.diagnostics[0].code, "PARSE_ERROR")
}

///|
test "WARC/0.17 pre-ISO draft parses, validates, and lenient-parses cleanly" {
  let payload = b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 5\r\n\r\nhello"
  let rec = @codec.make_record(
    @header.Warc0_17,
    [
      ("WARC-Type", "response"),
      ("WARC-Target-URI", "http://example.org/"),
      ("WARC-Date", "2008-04-30T20:48:25Z"),
      ("WARC-Record-ID", "<urn:uuid:warc017-1>"),
      ("Content-Type", "application/http; msgtype=response"),
      ("Content-Length", payload.length().to_string()),
    ],
    payload,
  )
  let wire = @codec.encode_all([rec])
  assert_true(wire.has_prefix(b"WARC/0.17\r\n"))
  let parsed = @codec.parse_all(wire).unwrap()
  assert_eq(parsed.length(), 1)
  assert_eq(parsed[0].header.version, @header.Warc0_17)
  let strict = @validate.validate_archive(parsed)
  assert_true(strict.is_valid())
  assert_eq(strict.error_count, 0)
  let lenient = @validate.parse_archive_lenient(wire)
  assert_true(lenient.complete)
  assert_eq(lenient.records.length(), 1)
  assert_eq(lenient.diagnostics.length(), 0)
}

///|
test "compat downgrades wget metadata duplicate WARC-Record-ID quirk only" {
  let r1 = @codec.build_resource(
    record_id="<urn:uuid:wget-dup>",
    date="2013-10-21T21:53:18Z",
    target_uri="metadata://gnu.org/software/wget/warc/MANIFEST.txt",
    content_type="text/plain",
    b"manifest",
  )
  let r2 = @codec.build_resource(
    record_id="<urn:uuid:wget-dup>",
    date="2013-10-21T21:53:18Z",
    target_uri="metadata://gnu.org/software/wget/warc/wget_arguments.txt",
    content_type="text/plain",
    b"args",
  )
  let strict = @validate.validate_archive([r1, r2])
  assert_false(strict.is_valid())
  assert_eq(mode_count_code(strict, "DUPLICATE_RECORD_ID"), 1)
  let compat = @validate.validate_archive_compat([r1, r2])
  assert_true(compat.is_valid())
  assert_eq(compat.error_count, 0)
  assert_eq(mode_count_code(compat, "DUPLICATE_RECORD_ID"), 1)
  assert_eq(compat.warning_count, 1)
}

///|
test "compat downgrades stale HTTP Content-Length raw-body payload digest quirk" {
  let full_body = b"<html>full body</html>"
  let payload = b"HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: 5\r\n\r\n" +
    full_body
  let rec = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "response"),
      ("WARC-Record-ID", "<urn:uuid:stale-cl>"),
      ("WARC-Date", "2026-12-24T00:00:00Z"),
      ("WARC-Target-URI", "https://example.org/stale-cl"),
      ("Content-Type", "application/http; msgtype=response"),
      ("WARC-Block-Digest", @digest.format_warc_digest_sha1(payload)),
      ("WARC-Payload-Digest", @digest.format_warc_digest_sha1(full_body)),
      ("Content-Length", payload.length().to_string()),
    ],
    payload,
  )
  let strict = @validate.validate_archive([rec])
  assert_false(strict.is_valid())
  assert_eq(strict.error_count, 1)
  assert_eq(strict.warning_count, 0)
  assert_eq(mode_count_code(strict, "PAYLOAD_DIGEST_MATCHES_RAW_BODY"), 1)
  assert_eq(mode_count_code(strict, "PAYLOAD_DIGEST_MISMATCH"), 0)
  let compat = @validate.validate_archive_compat([rec])
  assert_true(compat.is_valid())
  assert_eq(compat.error_count, 0)
  assert_eq(compat.warning_count, 1)
  assert_eq(mode_count_code(compat, "PAYLOAD_DIGEST_MATCHES_RAW_BODY"), 1)
}

///|
test "compat accepts ArchiveWeb.page request line without HTTP version" {
  let payload = b"GET /\r\nHost: example.org\r\n\r\n"
  let rec = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "request"),
      ("WARC-Record-ID", "<urn:uuid:req-no-version>"),
      ("WARC-Date", "2026-12-24T00:00:00Z"),
      ("WARC-Target-URI", "https://example.org/"),
      ("Content-Type", "application/http; msgtype=request"),
      ("WARC-Block-Digest", @digest.format_warc_digest_sha1(payload)),
      ("WARC-Payload-Digest", @digest.format_warc_digest_sha1(b"")),
      ("Content-Length", payload.length().to_string()),
    ],
    payload,
  )
  let strict = @validate.validate_archive([rec])
  assert_false(strict.is_valid())
  assert_eq(mode_count_code(strict, "INVALID_HTTP_PAYLOAD"), 1)
  let compat = @validate.validate_archive_compat([rec])
  assert_true(compat.is_valid())
  assert_eq(compat.error_count, 0)
  assert_eq(compat.warning_count, 1)
  assert_eq(mode_count_code(compat, "HTTP_REQUEST_LINE_WITHOUT_VERSION"), 1)
}

///|
test "compat downgrades identical repeated warcinfo duplicate record ID quirk" {
  let r1 = @codec.build_warcinfo(
    record_id="<urn:uuid:dup-warcinfo>",
    date="2026-12-24T00:00:00Z",
    b"software: test\r\n",
  )
  let r2 = @codec.build_warcinfo(
    record_id="<urn:uuid:dup-warcinfo>",
    date="2026-12-24T00:00:00Z",
    b"software: test\r\n",
  )
  let strict = @validate.validate_archive([r1, r2])
  assert_false(strict.is_valid())
  assert_eq(mode_count_code(strict, "DUPLICATE_RECORD_ID"), 1)
  let compat = @validate.validate_archive_compat([r1, r2])
  assert_true(compat.is_valid())
  assert_eq(compat.error_count, 0)
  assert_eq(compat.warning_count, 1)
  assert_eq(mode_count_code(compat, "DUPLICATE_RECORD_ID"), 1)
  assert_true(
    mode_first_message(compat, "DUPLICATE_RECORD_ID").contains(
      "identical repeated warcinfo",
    ),
  )
}
