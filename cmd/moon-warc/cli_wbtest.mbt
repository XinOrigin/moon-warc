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
  let compat = @warc.validate_archive_with_options(
    records,
    @validate.ValidationOptions::compat(),
  )
  assert_true(compat.is_valid())
  assert_eq(compat.error_count, 0)
  assert_eq(compat.warning_count, 1)
  assert_true(
    compat.diagnostics
    .iter()
    .any(d => {
      d.code == "PAYLOAD_DIGEST_MATCHES_RAW_CHUNKED" &&
      d.severity == @validate.Warning
    }),
  )
  assert_eq(compat, @warc.validate_archive_compat(records))
}

///|
test "compat adds TRUNCATED_ARCHIVE warning" {
  let records = @warc.parse_archive(@warc.sample_archive_bytes()).unwrap()
  let report = @warc.validate_archive(records)
  let compat = append_truncated_warning(report, Some("unexpected eof"), 100L)
  assert_true(compat.is_valid())
  assert_eq(compat.warning_count, report.warning_count + 1)
  assert_true(compat.diagnostics.iter().any(d => d.code == "TRUNCATED_ARCHIVE"))
}

///|
test "classify_parse_error distinguishes truncation from structural errors" {
  assert_eq(
    classify_parse_error(@codec.UnexpectedEof("eof")),
    "TRUNCATED_ARCHIVE",
  )
  assert_eq(
    classify_parse_error(@codec.InvalidTrailingSeparator("bad")),
    "TRUNCATED_ARCHIVE",
  )
  assert_eq(
    classify_parse_error(@codec.GzipError(@gzip.UnexpectedEof("eof"))),
    "TRUNCATED_ARCHIVE",
  )
  assert_eq(
    classify_parse_error(@codec.InvalidContentLength("bad")),
    "PARSE_ERROR",
  )
  assert_eq(
    classify_parse_error(@codec.GzipError(@gzip.ChecksumMismatch("bad"))),
    "PARSE_ERROR",
  )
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

///|
test "parse_content_range_total parses 206 totals" {
  assert_eq(parse_content_range_total("bytes 0-0/56112"), Some(56112L))
  assert_eq(parse_content_range_total("bytes 100-199/2048"), Some(2048L))
  assert_eq(parse_content_range_total("bytes 0-0/*"), None)
  assert_eq(parse_content_range_total("bytes 0-0/0"), None)
  assert_eq(parse_content_range_total("bytes 0-0/abc"), None)
  assert_eq(parse_content_range_total("items 0-0/10"), None)
  assert_eq(parse_content_range_total(""), None)
}

///|
test "resolve_redirect_url handles absolute, root, relative, and scheme-relative" {
  let base = "https://example.org/a/b/archive.wacz?x=1"
  assert_eq(
    resolve_redirect_url(base, "https://cdn.example.net/w.wacz"),
    "https://cdn.example.net/w.wacz",
  )
  assert_eq(
    resolve_redirect_url(base, "/other/w.wacz"),
    "https://example.org/other/w.wacz",
  )
  assert_eq(
    resolve_redirect_url(base, "moved.wacz"),
    "https://example.org/a/b/moved.wacz",
  )
  assert_eq(
    resolve_redirect_url(base, "//cdn.example.net/w.wacz"),
    "https://cdn.example.net/w.wacz",
  )
}

///|
test "parse_options accepts replay options" {
  let opts = parse_options([
    "http://127.0.0.1:8080/a.wacz", "--url", "https://example.org/page", "--timestamp=20261204080000",
    "--tail-bytes", "2048", "-o", "body.bin", "--json",
  ])
  assert_eq(opts.positionals.length(), 1)
  assert_eq(opts.url, Some("https://example.org/page"))
  assert_eq(opts.timestamp, Some("20261204080000"))
  assert_eq(opts.tail_bytes, Some(2048L))
  assert_eq(opts.output, Some("body.bin"))
  assert_true(opts.json)
}

///|
test "parse_positive_int64 rejects zero and non-numeric values" {
  assert_eq(parse_positive_int64("--tail-bytes", "2048"), 2048L)
  let mut zero_caught = false
  ignore(parse_positive_int64("--tail-bytes", "0")) catch {
    Usage(_) => zero_caught = true
    _ => ()
  }
  assert_true(zero_caught)
  let mut text_caught = false
  ignore(parse_positive_int64("--tail-bytes", "abc")) catch {
    Usage(_) => text_caught = true
    _ => ()
  }
  assert_true(text_caught)
}

///|
test "is_archive_filename and join_path" {
  assert_true(is_archive_filename("a.warc"))
  assert_true(is_archive_filename("A.WARC.GZ"))
  assert_true(is_archive_filename("x.wacz"))
  assert_false(is_archive_filename("readme.txt"))
  assert_false(is_archive_filename("a.warc.gz.tmp"))
  assert_eq(join_path("/tmp/dir", "a.warc"), "/tmp/dir/a.warc")
  assert_eq(join_path("/tmp/dir/", "a.warc"), "/tmp/dir/a.warc")
  assert_eq(join_path("", "a.warc"), "a.warc")
}

///|
test "format_pct and is_text_mime" {
  assert_eq(format_pct(88.549), "88.5%")
  assert_eq(format_pct(0.0), "0.0%")
  assert_eq(format_pct(100.0), "100.0%")
  assert_eq(format_pct(-5.0), "0.0%")
  assert_eq(format_pct(120.0), "100.0%")
  assert_true(is_text_mime(Some("text/html")))
  assert_true(is_text_mime(Some("application/json")))
  assert_true(is_text_mime(Some("application/xml")))
  assert_false(is_text_mime(Some("application/octet-stream")))
  assert_false(is_text_mime(None))
}

///|
test "inspect_batch_json and validate_batch_json are valid JSON with summaries" {
  let records = @warc.parse_archive(@warc.sample_archive_bytes()).unwrap()
  let stats = new_record_stats()
  for rec in records {
    record_stats_add(stats, rec)
  }
  let ok_entry : InspectBatchEntry = {
    path: "sample.warc",
    result: Some({ format: Warc, size_bytes: 123L, stats, wacz: None, }),
    error: None,
  }
  let bad_entry : InspectBatchEntry = {
    path: "broken.warc",
    result: None,
    error: Some("boom"),
  }
  let ij = inspect_batch_json([ok_entry, bad_entry], 1, 1, 6, 123L)
  let parsed = @json.parse(ij) catch { _ => fail("inspect_batch_json invalid") }
  match parsed {
    Object(m) => {
      match m.get("summary") {
        Some(Object(s)) => {
          match s.get("files") {
            Some(Json::Number(n, ..)) => assert_eq(n, 2.0)
            _ => fail("summary.files missing")
          }
          match s.get("ok") {
            Some(Json::Number(n, ..)) => assert_eq(n, 1.0)
            _ => fail("summary.ok missing")
          }
          match s.get("failed") {
            Some(Json::Number(n, ..)) => assert_eq(n, 1.0)
            _ => fail("summary.failed missing")
          }
        }
        _ => fail("summary missing")
      }
      match m.get("files") {
        Some(Array(files)) => assert_eq(files.length(), 2)
        _ => fail("files missing")
      }
    }
    _ => fail("inspect_batch_json root is not an object")
  }
  let report = @warc.validate_archive(records)
  let v_entry : ValidateBatchEntry = {
    path: "sample.warc",
    outcome: Some({ format: Warc, report, wacz: None, error: None, }),
    error: None,
  }
  let e_entry : ValidateBatchEntry = {
    path: "broken.warc",
    outcome: None,
    error: Some("cannot read"),
  }
  let vj = validate_batch_json([v_entry, e_entry], Strict, 1, 0, 1, 0, 0)
  let vparsed = @json.parse(vj) catch {
    _ => fail("validate_batch_json invalid")
  }
  match vparsed {
    Object(m) =>
      match m.get("summary") {
        Some(Object(s)) =>
          match s.get("valid") {
            Some(Json::Number(n, ..)) => assert_eq(n, 1.0)
            _ => fail("summary.valid missing")
          }
        _ => fail("summary missing")
      }
    _ => fail("validate_batch_json root is not an object")
  }
}

///|
test "clean_batch_json reports combined corpus summary" {
  let records = @warc.parse_archive(@warc.sample_archive_bytes()).unwrap()
  let result = @warc.build_corpus(records)
  let cj = clean_batch_json(["a.warc", "b.warc"], "out.jsonl", result.stats, 42)
  let parsed = @json.parse(cj) catch { _ => fail("clean_batch_json invalid") }
  match parsed {
    Object(m) => {
      match m.get("file_count") {
        Some(Json::Number(n, ..)) => assert_eq(n, 2.0)
        _ => fail("file_count missing")
      }
      match m.get("output") {
        Some(Json::String(s)) => assert_eq(s, "out.jsonl")
        _ => fail("output missing")
      }
    }
    _ => fail("clean_batch_json root is not an object")
  }
}
