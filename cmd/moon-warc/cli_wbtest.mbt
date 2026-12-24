///|
test "detect_format magic and extension" {
  assert_true(detect_format("x", b"WARC/1.1\r\n") is Warc)
  assert_true(detect_format("x", b"\x1f\x8b\x08\x00") is WarcGz)
  assert_true(detect_format("x", b"PK\x03\x04rest") is Wacz)
  assert_true(detect_format("a.warc", b"") is Warc)
  assert_true(detect_format("a.warc.gz", b"") is WarcGz)
  assert_true(detect_format("a.wacz", b"") is Wacz)
}

///|
test "parse_options handles flags and values" {
  let opts = parse_options([
    "in.warc", "--json", "--format=cdx11", "-o", "out.cdx",
  ])
  assert_true(opts.json)
  assert_eq(opts.positionals.length(), 1)
  assert_eq(opts.positionals[0], "in.warc")
  assert_eq(opts.format, Some("cdx11"))
  assert_eq(opts.output, Some("out.cdx"))
}

///|
test "parse_options rejects unknown option" {
  let mut caught = false
  ignore(parse_options(["--bogus"])) catch {
    Usage(_) => caught = true
    _ => ()
  }
  assert_true(caught)
}

///|
test "basename handles unix and windows separators" {
  assert_eq(basename("a/b/c.warc.gz"), "c.warc.gz")
  assert_eq(basename("c.warc"), "c.warc")
  assert_eq(basename("a\\b\\c.warc"), "c.warc")
}

///|
test "compat downgrades raw-chunked payload digest mismatch" {
  let raw_body = b"5\r\nhello\r\n0\r\n\r\n"
  let payload = b"HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nTransfer-Encoding: chunked\r\n\r\n" +
    raw_body
  let fields : Array[(String, String)] = [
    ("WARC-Type", "response"),
    ("WARC-Record-ID", "<urn:uuid:raw-chunked-1>"),
    ("WARC-Date", "2026-12-24T00:00:00Z"),
    ("WARC-Target-URI", "https://example.org/chunked"),
    ("Content-Type", "application/http; msgtype=response"),
    ("Content-Length", payload.length().to_string()),
    ("WARC-Block-Digest", @digest.format_warc_digest_sha1(payload)),
    ("WARC-Payload-Digest", @digest.format_warc_digest_sha1(raw_body)),
  ]
  let rec = @codec.make_record(@header.Warc1_1, fields, payload)
  let records = [rec]
  let strict = @warc.validate_archive(records)
  assert_false(strict.is_valid())
  assert_true(
    strict.diagnostics
    .iter()
    .any(d => d.code == "PAYLOAD_DIGEST_MATCHES_RAW_CHUNKED"),
  )
  let compat = apply_compat(records, strict, None, 0L)
  assert_true(compat.is_valid())
  assert_eq(compat.error_count, 0)
  assert_true(
    compat.diagnostics
    .iter()
    .any(d => d.code == "PAYLOAD_DIGEST_MATCHES_RAW_CHUNKED"),
  )
}

///|
test "compat adds TRUNCATED_ARCHIVE warning" {
  let records = @warc.parse_archive(@warc.sample_archive_bytes()).unwrap()
  let report = @warc.validate_archive(records)
  let compat = apply_compat(records, report, Some("unexpected eof"), 100L)
  assert_true(compat.is_valid())
  assert_true(compat.diagnostics.iter().any(d => d.code == "TRUNCATED_ARCHIVE"))
}

///|
test "inspect_json and validate_json are valid JSON" {
  let records = @warc.parse_archive(@warc.sample_archive_bytes()).unwrap()
  let stats = new_record_stats()
  for rec in records {
    record_stats_add(stats, rec)
  }
  let ij = inspect_json("sample.warc", Warc, 123L, stats, None)
  let parsed = @json.parse(ij) catch {
    _ => fail("inspect_json is not valid JSON")
  }
  match parsed {
    Object(m) => {
      match m.get("format") {
        Some(Json::String(s)) => assert_eq(s, "warc")
        _ => fail("format field missing")
      }
      match m.get("records") {
        Some(Json::Number(n, ..)) => assert_eq(n, 6.0)
        _ => fail("records field missing")
      }
    }
    _ => fail("inspect_json root is not an object")
  }
  let report = @warc.validate_archive(records)
  let vj = validate_json("sample.warc", Warc, Strict, report, None)
  let vparsed = @json.parse(vj) catch {
    _ => fail("validate_json is not valid JSON")
  }
  match vparsed {
    Object(m) =>
      match m.get("valid") {
        Some(Json::True) => ()
        _ => fail("valid field missing")
      }
    _ => fail("validate_json root is not an object")
  }
}
