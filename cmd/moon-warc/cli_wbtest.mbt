///|
test "detect_format magic and extension" {
  assert_true(detect_format("x", b"WARC/1.1\r\n") is Warc)
  assert_true(detect_format("x", b"\x1f\x8b\x08\x00") is WarcGz)
  assert_true(detect_format("x", b"PK\x03\x04rest") is Wacz)
  assert_true(detect_format("a.warc.gz", b"") is WarcGz)
}

///|
test "parse_options handles flags and values" {
  let o = parse_options(["in.warc", "--json", "--format=cdx11", "-o", "out.cdx"])
  assert_eq((o.json, o.positionals), (true, ["in.warc"]))
  assert_eq((o.format, o.output), (Some("cdx11"), Some("out.cdx")))
}

///|
test "parse_options rejects unknown option" {
  assert_eq(wb20_parse_err(["--bogus"]), "unknown option '--bogus'")
}

///|
// The help branch prints without suspending. Intercept println only for that
// call in the white-box test build and forward all other output as usual.
let help_stdout : Ref[StringBuilder?] = Ref(None)

///|
fn[T : Show] println(value : T) -> Unit {
  match help_stdout.val {
    Some(out) => {
      out.write_string(value.to_string())
      out.write_char('\n')
    }
    None => @moonbitlang/core/prelude.println(value)
  }
}

///|
async fn help_output(args : Array[String]) -> String {
  let out = StringBuilder()
  help_stdout.val = Some(out)
  defer {
    help_stdout.val = None
  }
  let code = run_cli(args)
  assert_eq(code, 0)
  out.to_string()
}

///|
async test "run_cli help prints subcommand help" {
  let replay = help_output(["help", "replay"])
  assert_true(replay.has_prefix("Usage: moon-warc replay <wacz-url>"))
  assert_true(replay.contains("Without --url, replays the first page"))
  let inspect = help_output(["help", "inspect"])
  assert_true(inspect.has_prefix("Usage: moon-warc inspect <file-or-dir>"))
  assert_true(inspect.contains("streamed in 64 KiB chunks"))
}

///|
async test "run_cli help unknown keeps generic help behavior" {
  let generic = help_output(["help"])
  assert_true(generic.contains("moon-warc <command> [options]"))
  assert_eq(help_output(["help", "unknown"]), generic)
}

///|
test "basename handles unix and windows separators" {
  assert_eq(basename("a/b/c.warc.gz"), "c.warc.gz")
  assert_eq(basename("a\\b\\c.warc"), "c.warc")
}

///|
test "compat downgrades raw-chunked payload digest mismatch" {
  let rec = wb20_raw_chunked("raw-chunked-1", b"5\r\nhello\r\n0\r\n\r\n", false)
  let records = [rec]
  let code = "PAYLOAD_DIGEST_MATCHES_RAW_CHUNKED"
  let strict = @warc.validate_archive(records)
  assert_false(strict.is_valid())
  assert_true(strict.diagnostics.iter().any(d => d.code == code))
  let compat = @warc.validate_archive_with_options(
    records,
    @validate.ValidationOptions::compat(),
  )
  assert_true(compat.is_valid())
  assert_eq((compat.error_count, compat.warning_count), (0, 1))
  assert_true(
    compat.diagnostics
    .iter()
    .any(d => d.code == code && d.severity == @validate.Warning),
  )
  assert_eq(compat, @warc.validate_archive_compat(records))
}

///|
test "compat adds TRUNCATED_ARCHIVE warning" {
  let records = @warc.parse_archive(@warc.sample_archive_bytes()).unwrap()
  let report = @warc.validate_archive(records)
  let compat = append_truncated_warning((report, Some("unexpected eof"), 100L))
  assert_true(compat.is_valid())
  assert_eq(compat.warning_count, report.warning_count + 1)
  assert_true(compat.diagnostics.iter().any(d => d.code == "TRUNCATED_ARCHIVE"))
}

///|
test "classify_parse_error distinguishes truncation from structural errors" {
  let cases : Array[(@codec.CodecError, String)] = [
    (@codec.UnexpectedEof("eof"), "TRUNCATED_ARCHIVE"),
    (@codec.InvalidTrailingSeparator("bad"), "TRUNCATED_ARCHIVE"),
    (@codec.GzipError(@gzip.UnexpectedEof("eof")), "TRUNCATED_ARCHIVE"),
    (@codec.InvalidContentLength("bad"), "PARSE_ERROR"),
    (@codec.GzipError(@gzip.ChecksumMismatch("bad")), "PARSE_ERROR"),
  ]
  for c in cases {
    assert_eq(classify_parse_error(c.0), c.1)
  }
}

///|
test "inspect_json and validate_json are valid JSON" {
  let records = @warc.parse_archive(@warc.sample_archive_bytes()).unwrap()
  let stats = new_record_stats()
  records.each(rec => record_stats_add(stats, rec))
  let e = "{\"file\":\"sample.warc\",\"format\":\"warc\",\"size_bytes\":123,\"records\":6,\"types\":{\"warcinfo\":1,\"request\":1,\"response\":1,\"metadata\":1,\"resource\":1,\"revisit\":1},\"offsets\":{\"first\":0,\"last\":2519,\"total_record_bytes\":3188,\"total_payload_bytes\":498,\"min_record_length\":436,\"max_record_length\":669}}"
  assert_eq(ijson("sample.warc", wb20_ir((Warc, 123L, stats, None))), e)
  let report = @warc.validate_archive(records)
  let v = "{\"file\":\"sample.warc\",\"format\":\"warc\",\"mode\":\"strict\",\"valid\":true,\"record_count\":6,\"error_count\":0,\"warning_count\":0,\"diagnostics\":[]}"
  assert_eq(
    vjson("sample.warc", Strict, wb20_vo((Warc, report, None, None))),
    v,
  )
}

///|
test "parse_content_range_total parses 206 totals" {
  assert_eq(parse_content_range_total("bytes 0-0/56112"), Some(56112L))
  assert_eq(parse_content_range_total("bytes 100-199/2048"), Some(2048L))
  assert_eq(parse_content_range_total("bytes 0-0/*"), None)
  assert_eq(parse_content_range_total("bytes 0-0/0"), None)
  assert_eq(parse_content_range_total("bytes 0-0/abc"), None)
}

///|
test "resolve_redirect_url handles absolute, root, relative, and scheme-relative" {
  let base = "https://example.org/a/b/archive.wacz?x=1"
  let cases : Array[(String, String)] = [
    ("https://cdn.example.net/w.wacz", "https://cdn.example.net/w.wacz"),
    ("/other/w.wacz", "https://example.org/other/w.wacz"),
    ("moved.wacz", "https://example.org/a/b/moved.wacz"),
    ("//cdn.example.net/w.wacz", "https://cdn.example.net/w.wacz"),
  ]
  for c in cases {
    assert_eq(resolve_redirect_url(base, c.0), c.1)
  }
}

///|
test "parse_options accepts replay options" {
  let o = parse_options([
    "http://127.0.0.1:8080/a.wacz", "--url", "https://example.org/page", "--timestamp=20261204080000",
    "--tail-bytes", "2048", "-o", "body.bin", "--json",
  ])
  assert_eq(
    (o.positionals.length(), o.url),
    (1, Some("https://example.org/page")),
  )
  assert_eq((o.timestamp, o.tail_bytes), (Some("20261204080000"), Some(2048L)))
  assert_eq((o.output, o.json), (Some("body.bin"), true))
}

///|
test "parse_positive_int64 rejects zero and non-numeric values" {
  assert_eq(parse_positive_int64("--tail-bytes", "2048"), 2048L)
  assert_eq(
    wb20_parse_err(["--tail-bytes", "0"]),
    "--tail-bytes requires a positive integer, got '0'",
  )
  assert_eq(
    wb20_parse_err(["--tail-bytes", "abc"]),
    "--tail-bytes requires a positive integer, got 'abc'",
  )
}

///|
test "is_archive_filename and join_path" {
  assert_true(is_archive_filename("a.warc"))
  assert_true(is_archive_filename("A.WARC.GZ"))
  assert_true(is_archive_filename("x.wacz"))
  assert_false(is_archive_filename("readme.txt"))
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
  assert_false(is_text_mime(Some("application/octet-stream")))
  assert_false(is_text_mime(None))
}

///|
test "inspect_batch_json and validate_batch_json are valid JSON with summaries" {
  let records = @warc.parse_archive(@warc.sample_archive_bytes()).unwrap()
  let stats = new_record_stats()
  records.each(rec => record_stats_add(stats, rec))
  let ok : InspectBatchEntry = {
    path: "sample.warc",
    result: Some(wb20_ir((Warc, 123L, stats, None))),
    error: None,
  }
  let bad : InspectBatchEntry = {
    path: "broken.warc",
    result: None,
    error: Some("boom"),
  }
  let e = "{\"files\":[{\"file\":\"sample.warc\",\"format\":\"warc\",\"size_bytes\":123,\"records\":6,\"types\":{\"warcinfo\":1,\"request\":1,\"response\":1,\"metadata\":1,\"resource\":1,\"revisit\":1},\"offsets\":{\"first\":0,\"last\":2519,\"total_record_bytes\":3188,\"total_payload_bytes\":498,\"min_record_length\":436,\"max_record_length\":669}},{\"file\":\"broken.warc\",\"error\":\"boom\"}],\"summary\":{\"files\":2,\"ok\":1,\"failed\":1,\"records\":6,\"total_bytes\":123}}"
  assert_eq(ibatch(([ok, bad], [1, 1, 6], 123L)), e)
  let report = @warc.validate_archive(records)
  let v : ValidateBatchEntry = {
    path: "sample.warc",
    outcome: Some(wb20_vo((Warc, report, None, None))),
    error: None,
  }
  let f : ValidateBatchEntry = {
    path: "broken.warc",
    outcome: None,
    error: Some("cannot read"),
  }
  let ve = "{\"files\":[{\"file\":\"sample.warc\",\"format\":\"warc\",\"mode\":\"strict\",\"valid\":true,\"record_count\":6,\"error_count\":0,\"warning_count\":0,\"diagnostics\":[]},{\"file\":\"broken.warc\",\"mode\":\"strict\",\"valid\":false,\"error\":\"cannot read\"}],\"summary\":{\"files\":2,\"valid\":1,\"invalid\":0,\"failed\":1,\"error_count\":0,\"warning_count\":0}}"
  assert_eq(vbatch(([v, f], Strict, [1, 0, 1, 0, 0])), ve)
}

///|
test "clean_batch_json reports combined corpus summary" {
  let records = @warc.parse_archive(@warc.sample_archive_bytes()).unwrap()
  let result = @warc.build_corpus(records)
  let e = "{\"output\":\"out.jsonl\",\"files\":[\"a.warc\",\"b.warc\"],\"file_count\":2,\"records\":6,\"kept_documents\":0,\"dropped\":{\"non_html\":5,\"http_status\":0,\"too_short\":1,\"low_quality\":0,\"language\":0,\"exact_dup\":0,\"near_dup\":0},\"jsonl_bytes\":42}"
  assert_eq(cbjson((["a.warc", "b.warc"], "out.jsonl", result.stats, 42)), e)
}
