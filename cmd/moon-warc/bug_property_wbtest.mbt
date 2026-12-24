// Self-contained deterministic property tests for cmd/moon-warc bugs fixed
// in v0.8.2-v0.8.7. Helpers are prefixed `bpc_cli_` and do not depend on
// other test files.

///|
fn bpc_cli_format_name(f : ArchiveFormat) -> String {
  match f {
    Warc => "warc"
    WarcGz => "warc.gz"
    Wacz => "wacz"
  }
}

///|
fn bpc_cli_lcg_next(state : Int64) -> Int64 {
  (state * 6364136223846793005L + 1442695040888963407L) & 0x7fffffffffffffffL
}

///|
fn bpc_cli_make_record(
  warc_type : String,
  id : String,
  url : String?,
  date : String?,
  payload : Bytes,
) -> @codec.WarcRecord {
  let fields : Array[(String, String)] = [
    ("WARC-Type", warc_type),
    ("WARC-Record-ID", id),
  ]
  match url {
    Some(u) => fields.push(("WARC-Target-URI", u))
    None => ()
  }
  match date {
    Some(d) => fields.push(("WARC-Date", d))
    None => ()
  }
  fields.push(("Content-Length", payload.length().to_string()))
  @codec.make_record(@header.Warc1_1, fields, payload)
}

///|
fn bpc_cli_raw_chunked_response(
  id : String,
  raw_body : Bytes,
  payload_digest : String,
) -> @codec.WarcRecord {
  let payload = b"HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nTransfer-Encoding: chunked\r\n\r\n" +
    raw_body
  @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "response"),
      ("WARC-Record-ID", id),
      ("WARC-Date", "2026-12-24T00:00:00Z"),
      ("WARC-Target-URI", "https://example.org/chunked"),
      ("Content-Type", "application/http; msgtype=response"),
      ("Content-Length", payload.length().to_string()),
      ("WARC-Block-Digest", @digest.format_warc_digest_sha1(payload)),
      ("WARC-Payload-Digest", payload_digest),
    ],
    payload,
  )
}

///|
fn bpc_cli_raw_chunked_request(
  id : String,
  raw_body : Bytes,
  payload_digest : String,
) -> @codec.WarcRecord {
  let payload = b"POST /submit HTTP/1.1\r\nHost: example.org\r\nTransfer-Encoding: chunked\r\n\r\n" +
    raw_body
  @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "request"),
      ("WARC-Record-ID", id),
      ("WARC-Date", "2026-12-24T00:00:00Z"),
      ("WARC-Target-URI", "https://example.org/submit"),
      ("Content-Type", "application/http; msgtype=request"),
      ("Content-Length", payload.length().to_string()),
      ("WARC-Block-Digest", @digest.format_warc_digest_sha1(payload)),
      ("WARC-Payload-Digest", payload_digest),
    ],
    payload,
  )
}

///|
fn bpc_cli_segmented_raw_chunked(
  raw_body : Bytes,
  payload_digest : String,
) -> Array[@codec.WarcRecord] {
  let full = b"HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nTransfer-Encoding: chunked\r\n\r\n" +
    raw_body
  let split = full.length() / 2
  let seg1 = full[0:split].to_owned()
  let seg2 = full[split:].to_owned()
  let origin = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "response"),
      ("WARC-Record-ID", "<urn:uuid:bpc-cli-seg-orig>"),
      ("WARC-Date", "2026-12-24T00:00:00Z"),
      ("WARC-Target-URI", "https://example.org/segmented"),
      ("Content-Type", "application/http; msgtype=response"),
      ("WARC-Segment-Number", "1"),
      ("WARC-Payload-Digest", payload_digest),
      ("WARC-Block-Digest", @digest.format_warc_digest_sha1(seg1)),
      ("Content-Length", seg1.length().to_string()),
    ],
    seg1,
  )
  let cont = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "continuation"),
      ("WARC-Record-ID", "<urn:uuid:bpc-cli-seg-cont>"),
      ("WARC-Date", "2026-12-24T00:00:00Z"),
      ("WARC-Target-URI", "https://example.org/segmented"),
      ("WARC-Segment-Origin-ID", "<urn:uuid:bpc-cli-seg-orig>"),
      ("WARC-Segment-Number", "2"),
      ("WARC-Segment-Total-Length", full.length().to_string()),
      ("WARC-Payload-Digest", payload_digest),
      ("WARC-Block-Digest", @digest.format_warc_digest_sha1(seg2)),
      ("Content-Length", seg2.length().to_string()),
    ],
    seg2,
  )
  [origin, cont]
}

///|
fn bpc_cli_strict(
  records : Array[@codec.WarcRecord],
) -> @validate.ValidationReport {
  @warc.validate_archive_with_options(
    records,
    @validate.ValidationOptions::strict(),
  )
}

///|
fn bpc_cli_compat(
  records : Array[@codec.WarcRecord],
) -> @validate.ValidationReport {
  @warc.validate_archive_with_options(
    records,
    @validate.ValidationOptions::compat(),
  )
}

///|
fn bpc_cli_count_code(
  report : @validate.ValidationReport,
  code : String,
) -> Int32 {
  let mut n = 0
  for d in report.diagnostics {
    if d.code == code {
      n = n + 1
    }
  }
  n
}

///|
test "bug CLI-01: classify_parse_error downgrades only genuine truncation errors" {
  let trunc : Array[@codec.CodecError] = [
    @codec.UnexpectedEof("eof"),
    @codec.InvalidTrailingSeparator("missing trailing crlf"),
    @codec.GzipError(@gzip.UnexpectedEof("gzip eof")),
  ]
  for err in trunc {
    assert_eq(classify_parse_error(err), "TRUNCATED_ARCHIVE")
  }
  let structural : Array[@codec.CodecError] = [
    @codec.HeaderError(@header.InvalidVersion("bad")),
    @codec.HeaderError(@header.InvalidHeaderLine("bad")),
    @codec.HeaderError(@header.MissingRequiredHeader("bad")),
    @codec.HeaderError(@header.InvalidDate("bad")),
    @codec.HeaderError(@header.InvalidContentLength("bad")),
    @codec.HeaderError(@header.MissingTerminator),
    @codec.InvalidContentLength("bad"),
    @codec.LimitExceeded("bad"),
    @codec.GzipError(@gzip.InvalidHeader("bad")),
    @codec.GzipError(@gzip.InvalidDeflateStream("bad")),
    @codec.GzipError(@gzip.ChecksumMismatch("bad")),
    @codec.GzipError(@gzip.SizeMismatch("bad")),
    @codec.GzipError(@gzip.LimitExceeded("bad")),
  ]
  for err in structural {
    assert_eq(classify_parse_error(err), "PARSE_ERROR")
  }
  // Seeded random messages never change the classification.
  let mut state = 0x51a7e5L
  for _ in 0..<40 {
    state = bpc_cli_lcg_next(state)
    let msg = "msg-\{state % 1000L}"
    assert_eq(
      classify_parse_error(@codec.UnexpectedEof(msg)),
      "TRUNCATED_ARCHIVE",
    )
    assert_eq(
      classify_parse_error(@codec.InvalidContentLength(msg)),
      "PARSE_ERROR",
    )
    assert_eq(
      classify_parse_error(@codec.GzipError(@gzip.UnexpectedEof(msg))),
      "TRUNCATED_ARCHIVE",
    )
    assert_eq(
      classify_parse_error(@codec.GzipError(@gzip.ChecksumMismatch(msg))),
      "PARSE_ERROR",
    )
  }
}

///|
test "bug CLI-02: compat downgrades only raw-chunked payload digest errors" {
  let raw_body = b"5\r\nhello\r\n0\r\n\r\n"
  let raw_digest = @digest.format_warc_digest_sha1(raw_body)
  let wrong_digest = @digest.format_warc_digest_sha1(b"not the body")
  let resp = bpc_cli_raw_chunked_response(
    "<urn:uuid:bpc-cli-raw-resp>", raw_body, raw_digest,
  )
  let req = bpc_cli_raw_chunked_request(
    "<urn:uuid:bpc-cli-raw-req>", raw_body, raw_digest,
  )
  let seg = bpc_cli_segmented_raw_chunked(raw_body, raw_digest)
  let malformed = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "response"),
      ("WARC-Record-ID", "<urn:uuid:bpc-cli-malformed>"),
      ("WARC-Date", "2026-12-24T00:00:00Z"),
      ("WARC-Target-URI", "https://example.org/bad"),
      ("Content-Type", "application/http; msgtype=response"),
      ("WARC-Payload-Digest", raw_digest),
    ],
    b"not http at all",
  )
  let nonhttp_payload = b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nTransfer-Encoding: chunked\r\n\r\n" +
    raw_body
  let nonhttp = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "response"),
      ("WARC-Record-ID", "<urn:uuid:bpc-cli-nonhttp>"),
      ("WARC-Date", "2026-12-24T00:00:00Z"),
      ("WARC-Target-URI", "https://example.org/nonhttp"),
      ("Content-Type", "text/plain"),
      ("Content-Length", nonhttp_payload.length().to_string()),
      ("WARC-Block-Digest", @digest.format_warc_digest_sha1(nonhttp_payload)),
      ("WARC-Payload-Digest", raw_digest),
    ],
    nonhttp_payload,
  )
  let wrong = bpc_cli_raw_chunked_response(
    "<urn:uuid:bpc-cli-wrong>", raw_body, wrong_digest,
  )
  let valid = @codec.build_response(
    record_id="<urn:uuid:bpc-cli-valid>",
    date="2026-12-24T00:00:00Z",
    target_uri="https://example.org/valid",
    b"HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: 5\r\n\r\nhello",
  )
  let cases : Array[(String, Array[@codec.WarcRecord], Bool)] = [
    ("raw response", [resp], true),
    ("raw request", [req], true),
    ("segmented raw", seg, true),
    ("malformed http", [malformed], false),
    ("non-http payload", [nonhttp], false),
    ("wrong digest", [wrong], false),
    ("valid", [valid], false),
  ]
  for pair in cases {
    let (label, records, expect_downgrade) = pair
    let strict = bpc_cli_strict(records)
    let compat = bpc_cli_compat(records)
    let raw_errors = bpc_cli_count_code(
      strict, "PAYLOAD_DIGEST_MATCHES_RAW_CHUNKED",
    )
    assert_eq(compat.diagnostics.length(), strict.diagnostics.length())
    assert_eq(compat.record_count, strict.record_count)
    assert_eq(compat.error_count, strict.error_count - raw_errors)
    assert_eq(compat.warning_count, strict.warning_count + raw_errors)
    for i in 0..<strict.diagnostics.length() {
      let sd = strict.diagnostics[i]
      let cd = compat.diagnostics[i]
      assert_eq(cd.code, sd.code)
      assert_eq(cd.record_index, sd.record_index)
      assert_eq(cd.offset, sd.offset)
      if sd.code == "PAYLOAD_DIGEST_MATCHES_RAW_CHUNKED" {
        assert_eq(sd.severity, @validate.Error)
        assert_eq(cd.severity, @validate.Warning)
        assert_true(sd.message.contains("matches the raw chunked HTTP body"))
        assert_true(cd.message.contains("matches the raw chunked HTTP body"))
      } else {
        assert_eq(cd.severity, sd.severity)
        assert_eq(cd.message, sd.message)
      }
    }
    if expect_downgrade {
      assert_true(raw_errors > 0)
      assert_true(compat.is_valid())
    } else {
      assert_eq(raw_errors, 0)
      assert_eq(strict, compat)
      if !strict.is_valid() {
        assert_false(compat.is_valid())
      }
    }
    ignore(label)
  }
}

///|
test "bug CLI-03: append_truncated_warning preserves diagnostics and records offset" {
  let mut state = 0x7a11c0deL
  for round in 0..<20 {
    state = bpc_cli_lcg_next(state)
    let diag_count = (state % 5L).to_int()
    let diags : Array[@validate.Diagnostic] = []
    for i in 0..<diag_count {
      diags.push({
        severity: if i % 2 == 0 {
          @validate.Error
        } else {
          @validate.Warning
        },
        code: "CODE_\{i}",
        record_index: i,
        offset: (i * 17).to_int64(),
        message: "diag \{i}",
      })
    }
    let errors = diag_count / 2 + diag_count % 2
    let warnings = diag_count / 2
    let report : @validate.ValidationReport = {
      record_count: round,
      error_count: errors,
      warning_count: warnings,
      diagnostics: diags,
    }
    assert_eq(append_truncated_warning((report, None, 99L)), report)
    let bytes_read = state % 10000L
    let msg = "unexpected eof at \{bytes_read}"
    let out = append_truncated_warning((report, Some(msg), bytes_read))
    assert_eq(out.record_count, report.record_count)
    assert_eq(out.error_count, report.error_count)
    assert_eq(out.warning_count, report.warning_count + 1)
    assert_eq(out.diagnostics.length(), report.diagnostics.length() + 1)
    for i in 0..<report.diagnostics.length() {
      assert_eq(out.diagnostics[i], report.diagnostics[i])
    }
    let added = out.diagnostics[out.diagnostics.length() - 1]
    assert_eq(added.severity, @validate.Warning)
    assert_eq(added.code, "TRUNCATED_ARCHIVE")
    assert_eq(added.record_index, -1)
    assert_eq(added.offset, bytes_read)
    assert_true(added.message.contains(msg))
    assert_true(
      added.message.contains(
        "validated \{report.record_count} parsed prefix record(s)",
      ),
    )
  }
}

///|
test "bug CLI-04: validate_error_json emits valid JSON with exact fields and escaping" {
  let formats : Array[(ArchiveFormat, String)] = [
    (Warc, "warc"),
    (WarcGz, "warc.gz"),
    (Wacz, "wacz"),
  ]
  let modes : Array[(ValidateMode, String)] = [
    (Strict, "strict"),
    (Compat, "compat"),
  ]
  let messages = [
    "plain error", "quote \" backslash \\ newline \n tab \t", "unicode 中文 é 🚀",
    "control \u0001 \u007f", "",
  ]
  for pair in formats {
    let (format, format_name) = pair
    for mpair in modes {
      let (mode, mode_name) = mpair
      for msg in messages {
        let text = vejson("dir/file.warc", mode, verr(format, msg))
        let parsed = @json.parse(text) catch {
          _ => fail("vejson produced invalid JSON: \{text}")
        }
        let obj = match parsed {
          Json::Object(o) => o
          _ => fail("vejson is not an object")
        }
        assert_eq(obj.get("file"), Some(Json::string("dir/file.warc")))
        assert_eq(obj.get("format"), Some(Json::string(format_name)))
        assert_eq(obj.get("mode"), Some(Json::string(mode_name)))
        assert_eq(obj.get("valid"), Some(Json::boolean(false)))
        assert_eq(obj.get("error"), Some(Json::string(msg)))
        assert_eq(obj.length(), 5)
      }
    }
  }
  // Seeded adversarial strings round-trip through JSON.
  let mut state = 0x0e770a5L
  let charset = "abcXYZ 0123\"\\\n\r\t\u0001\u007fé世"
  for _ in 0..<30 {
    let sb = StringBuilder()
    state = bpc_cli_lcg_next(state)
    let len = (state % 20L).to_int()
    for _ in 0..<len {
      state = bpc_cli_lcg_next(state)
      sb.write_char(
        charset[(state % charset.length().to_int64()).to_int()]
        .to_int()
        .to_char()
        .unwrap(),
      )
    }
    let msg = sb.to_string()
    let text = vejson("p", Strict, verr(Warc, msg))
    let parsed = @json.parse(text) catch {
      _ => fail("invalid JSON for adversarial message")
    }
    let obj = match parsed {
      Json::Object(o) => o
      _ => fail("not object")
    }
    assert_eq(obj.get("error"), Some(Json::string(msg)))
  }
}

///|
test "bug CLI-05: derive_warc_filename invariants across extensions and separators" {
  let bases = [
    "a.warc", "a.warc.gz", "a.WARC", "a.WARC.GZ", "a.gz", "a.GZ", "a", "a.warc.warc",
    "a.warc.gz.gz", "a.tar.gz", "  spaced.warc  ", "中文.warc", ".warc", "..warc",
    "a.", "a.warc ", "a.warc.gz ",
  ]
  let prefixes = ["", "dir/", "dir\\", "a/b/c/", "C:\\dir\\"]
  for prefix in prefixes {
    for base in bases {
      let path = prefix + base
      let trimmed_base = base.trim()
      let expected_base = if trimmed_base.is_empty() {
        ""
      } else {
        trimmed_base.to_owned()
      }
      let wacz = derive_warc_filename(path, Wacz)
      assert_eq(wacz, expected_base)
      let warc_gz = derive_warc_filename(path, WarcGz)
      let warc = derive_warc_filename(path, Warc)
      if expected_base.is_empty() {
        assert_eq(warc_gz, "")
        assert_eq(warc, "")
      } else {
        assert_false(warc_gz.contains("/"))
        assert_false(warc_gz.contains("\\"))
        assert_false(warc.contains("/"))
        assert_false(warc.contains("\\"))
        assert_true(warc_gz.to_lower().has_suffix(".gz"))
        assert_true(warc.to_lower().has_suffix(".warc.gz"))
        assert_false(warc_gz.to_lower().has_suffix(".warc.gz.warc.gz"))
        // Idempotence.
        assert_eq(derive_warc_filename(warc_gz, WarcGz), warc_gz)
        assert_eq(derive_warc_filename(warc, Warc), warc)
        // WarcGz preserves .warc.gz/.gz and appends .gz to .warc.
        let lower = expected_base.to_lower()
        if lower.has_suffix(".warc.gz") || lower.has_suffix(".gz") {
          assert_eq(warc_gz, expected_base)
        } else if lower.has_suffix(".warc") {
          assert_eq(warc_gz, expected_base + ".gz")
        } else {
          assert_eq(warc_gz, expected_base + ".warc.gz")
        }
        // Warc preserves .warc.gz, appends .gz to .warc, replaces .gz.
        if lower.has_suffix(".warc.gz") {
          assert_eq(warc, expected_base)
        } else if lower.has_suffix(".warc") {
          assert_eq(warc, expected_base + ".gz")
        } else if lower.has_suffix(".gz") {
          assert_eq(
            warc,
            expected_base[0:expected_base.length() - 3].to_owned() + ".warc.gz",
          )
        } else {
          assert_eq(warc, expected_base + ".warc.gz")
        }
      }
    }
  }
  // Seeded random names with mixed separators and extensions.
  let mut state = 0x0f11e5L
  let exts = [".warc", ".warc.gz", ".WARC", ".WARC.GZ", ".gz", "", ".txt"]
  for _ in 0..<40 {
    state = bpc_cli_lcg_next(state)
    let name = "f" + (state % 1000L).to_string() + exts[(state % 7L).to_int()]
    let sep = if state % 2L == 0L { "/" } else { "\\" }
    let path = "dir" + sep + name
    let warc = derive_warc_filename(path, Warc)
    let gz = derive_warc_filename(path, WarcGz)
    assert_true(warc.to_lower().has_suffix(".warc.gz"))
    assert_true(gz.to_lower().has_suffix(".gz"))
    assert_false(warc.contains(sep))
    assert_false(gz.contains(sep))
    assert_eq(derive_warc_filename(warc, Warc), warc)
    assert_eq(derive_warc_filename(gz, WarcGz), gz)
  }
}

///|
test "bug CLI-06: find_main_page pairs URL and date from the same response record" {
  let empty : Array[@codec.WarcRecord] = []
  assert_eq(find_main_page(empty), (None, None))
  let url_only = bpc_cli_make_record(
    "response",
    "<urn:uuid:bpc-cli-url-only>",
    Some("https://e/url-only"),
    None,
    b"",
  )
  let date_only = bpc_cli_make_record(
    "response",
    "<urn:uuid:bpc-cli-date-only>",
    None,
    Some("2026-01-02T00:00:00Z"),
    b"",
  )
  let both = bpc_cli_make_record(
    "response",
    "<urn:uuid:bpc-cli-both>",
    Some("https://e/both"),
    Some("2026-01-03T00:00:00Z"),
    b"",
  )
  let other_type = bpc_cli_make_record(
    "resource",
    "<urn:uuid:bpc-cli-res>",
    Some("https://e/res"),
    Some("2026-01-01T00:00:00Z"),
    b"",
  )
  // First response with both wins even if earlier records have partial fields.
  assert_eq(
    find_main_page([url_only, date_only, both]),
    (Some("https://e/both"), Some("2026-01-03T00:00:00Z")),
  )
  // No response has both: fallback is the first response with either field,
  // and fields are never mixed across records.
  assert_eq(
    find_main_page([url_only, date_only]),
    (Some("https://e/url-only"), None),
  )
  assert_eq(
    find_main_page([date_only, url_only]),
    (None, Some("2026-01-02T00:00:00Z")),
  )
  // Non-response records are ignored.
  assert_eq(find_main_page([other_type]), (None, None))
  assert_eq(
    find_main_page([other_type, both]),
    (Some("https://e/both"), Some("2026-01-03T00:00:00Z")),
  )
  // Seeded random sequences match the reference pairing algorithm.
  let mut state = 0x6a1f9eL
  for _ in 0..<30 {
    state = bpc_cli_lcg_next(state)
    let n = 1 + (state % 6L).to_int()
    let recs : Array[@codec.WarcRecord] = []
    let mut expected : (String?, String?) = (None, None)
    let mut fallback : (String?, String?)? = None
    for i in 0..<n {
      state = bpc_cli_lcg_next(state)
      let is_resp = state % 3L != 0L
      let has_url = (state >> 3) % 2L == 0L
      let has_date = (state >> 4) % 2L == 0L
      let url = if has_url { Some("https://e/\{i}") } else { None }
      let date = if has_date {
        Some("2026-01-0\{(i % 9) + 1}T00:00:00Z")
      } else {
        None
      }
      let rec = bpc_cli_make_record(
        if is_resp {
          "response"
        } else {
          "resource"
        },
        "<urn:uuid:bpc-cli-\{i}>",
        url,
        date,
        b"",
      )
      recs.push(rec)
      if is_resp {
        if url is Some(_) && date is Some(_) && expected == (None, None) {
          expected = (url, date)
        }
        if fallback is None && (url is Some(_) || date is Some(_)) {
          fallback = Some((url, date))
        }
      }
    }
    let want = if expected != (None, None) {
      expected
    } else {
      match fallback {
        Some(p) => p
        None => (None, None)
      }
    }
    assert_eq(find_main_page(recs), want)
  }
}

///|
test "bug CLI-07: parse_options invariants across seeded random argument lists" {
  let tokens = [
    "--json", "--strict", "--compat", "--help", "-h", "--version", "-V", "--format",
    "cdxj", "--format=cdx11", "-o", "out.txt", "--output=o2", "--title", "T", "--url=https://e/x",
    "--date", "2026-01-01", "--timestamp=20260101000000", "--tail-bytes", "1024",
    "--tail-bytes=2048", "--", "-", "in.warc", "in2.warc.gz", "中文.warc",
  ]
  let mut state = 0x0a75e75L
  for _ in 0..<60 {
    state = bpc_cli_lcg_next(state)
    let n = (state % 8L).to_int()
    let args : Array[String] = []
    for _ in 0..<n {
      state = bpc_cli_lcg_next(state)
      args.push(tokens[(state % tokens.length().to_int64()).to_int()])
    }
    let mut res : Result[Options, String] = Err("unreachable")
    try {
      res = Ok(parse_options(args))
    } catch {
      e => res = Err(error_message(e))
    }
    match res {
      Ok(opts) => {
        // Positionals preserve order and are a subsequence of args.
        let mut pos_idx = 0
        for a in args {
          if pos_idx < opts.positionals.length() &&
            opts.positionals[pos_idx] == a {
            pos_idx = pos_idx + 1
          }
        }
        assert_eq(pos_idx, opts.positionals.length())
        // Flags are only set when present before "--" and not consumed as
        // the value of a preceding option.
        let mut seen_sep = false
        let mut has_json = false
        let mut has_strict = false
        let mut has_compat = false
        let mut i = 0
        while i < args.length() {
          let a = args[i]
          if seen_sep {
            i = i + 1
            continue
          }
          if a == "--" {
            seen_sep = true
            i = i + 1
          } else if a == "--json" {
            has_json = true
            i = i + 1
          } else if a == "--strict" {
            has_strict = true
            i = i + 1
          } else if a == "--compat" {
            has_compat = true
            i = i + 1
          } else if a == "--format" ||
            a == "-o" ||
            a == "--output" ||
            a == "--title" ||
            a == "--url" ||
            a == "--date" ||
            a == "--timestamp" ||
            a == "--tail-bytes" {
            i = i + 2
          } else {
            i = i + 1
          }
        }
        assert_eq(opts.json, has_json)
        assert_eq(opts.strict, has_strict)
        assert_eq(opts.compat, has_compat)
        // tail_bytes, when set, is always positive.
        match opts.tail_bytes {
          Some(v) => assert_true(v > 0L)
          None => ()
        }
      }
      Err(msg) =>
        assert_true(
          msg.contains("requires a value") ||
          msg.contains("requires a positive integer") ||
          msg.contains("unknown option"),
        )
    }
  }
  // Explicit edge cases.
  let sep = parse_options(["--", "--json", "-o", "x", "--", "-"])
  assert_false(sep.json)
  assert_eq(sep.positionals, ["--json", "-o", "x", "--", "-"])
  let dash = parse_options(["-", "a", "--", "-"])
  assert_eq(dash.positionals, ["-", "a", "-"])
  let empty_format = parse_options(["--format="])
  assert_eq(empty_format.format, Some(""))
  let repeated = parse_options(["--format", "cdxj", "--format=cdx11"])
  assert_eq(repeated.format, Some("cdx11"))
  let mut bad_tail = false
  ignore(parse_options(["--tail-bytes", "0"])) catch {
    Usage(msg) => {
      assert_true(msg.contains("positive integer"))
      bad_tail = true
    }
    _ => ()
  }
  assert_true(bad_tail)
  let mut missing = false
  ignore(parse_options(["--format"])) catch {
    Usage(msg) => {
      assert_true(msg.contains("requires a value"))
      missing = true
    }
    _ => ()
  }
  assert_true(missing)
}

///|
test "bug CLI-08: detect_format magic precedence and extension fallback" {
  let magic_cases : Array[(String, Bytes, ArchiveFormat)] = [
    ("a.wacz", b"WARC/1.1\r\n", Warc),
    ("a.warc", b"\x1f\x8b\x08\x00", WarcGz),
    ("a.warc.gz", b"PK\x03\x04rest", Wacz),
    ("a.warc", b"PK\x05\x06rest", Wacz),
    ("a.txt", b"WARC/1.0\r\n", Warc),
    ("a.txt", b"\x1f\x8b", WarcGz),
  ]
  for pair in magic_cases {
    let (path, prefix, expected) = pair
    assert_eq(
      bpc_cli_format_name(detect_format(path, prefix)),
      bpc_cli_format_name(expected),
    )
  }
  let ext_cases : Array[(String, ArchiveFormat)] = [
    ("a.warc", Warc),
    ("a.WARC", Warc),
    ("a.warc.gz", WarcGz),
    ("a.WARC.GZ", WarcGz),
    ("a.gz", WarcGz),
    ("a.wacz", Wacz),
    ("a.WACZ", Wacz),
  ]
  for pair in ext_cases {
    let (path, expected) = pair
    assert_eq(
      bpc_cli_format_name(detect_format(path, b"")),
      bpc_cli_format_name(expected),
    )
    assert_eq(
      bpc_cli_format_name(detect_format(path, b"short")),
      bpc_cli_format_name(expected),
    )
  }
  for path in ["a.txt", "a", "a.warc.txt", ""] {
    let mut raised = false
    ignore(detect_format(path, b"")) catch {
      Data(msg) => {
        assert_true(msg.contains("unrecognized archive format"))
        raised = true
      }
      _ => ()
    }
    assert_true(raised)
  }
  // Seeded random magic prefixes always win over contradictory extensions.
  let mut state = 0x0d37ec7L
  let prefixes : Array[Bytes] = [
    b"PK\x03\x04", b"PK\x05\x06", b"\x1f\x8b\x08\x00", b"WARC/1.1\r\n", b"", b"PK",
    b"\x1f", b"WARC", b"other",
  ]
  let paths = ["x.warc", "x.warc.gz", "x.wacz", "x.bin"]
  for _ in 0..<40 {
    state = bpc_cli_lcg_next(state)
    let prefix = prefixes[(state % prefixes.length().to_int64()).to_int()]
    let path = paths[((state >> 5) % paths.length().to_int64()).to_int()]
    let expected : ArchiveFormat? = if prefix.length() >= 4 &&
      prefix[0] == b'P' &&
      prefix[1] == b'K' &&
      (
        (prefix[2] == b'\x03' && prefix[3] == b'\x04') ||
        (prefix[2] == b'\x05' && prefix[3] == b'\x06')
      ) {
      Some(Wacz)
    } else if prefix.length() >= 2 &&
      prefix[0] == b'\x1f' &&
      prefix[1] == b'\x8b' {
      Some(WarcGz)
    } else if prefix.length() >= 5 &&
      prefix[0] == b'W' &&
      prefix[1] == b'A' &&
      prefix[2] == b'R' &&
      prefix[3] == b'C' &&
      prefix[4] == b'/' {
      Some(Warc)
    } else {
      None
    }
    match expected {
      Some(fmt) =>
        assert_eq(
          bpc_cli_format_name(detect_format(path, prefix)),
          bpc_cli_format_name(fmt),
        )
      None => {
        let lower = path.to_lower()
        let want = if lower.has_suffix(".wacz") {
          Wacz
        } else if lower.has_suffix(".warc.gz") || lower.has_suffix(".gz") {
          WarcGz
        } else if lower.has_suffix(".warc") {
          Warc
        } else {
          // x.bin is unrecognized.
          let mut raised = false
          ignore(detect_format(path, prefix)) catch {
            Data(_) => raised = true
            _ => ()
          }
          assert_true(raised)
          continue
        }
        assert_eq(
          bpc_cli_format_name(detect_format(path, prefix)),
          bpc_cli_format_name(want),
        )
      }
    }
  }
}
