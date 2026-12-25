///|
fn wb20_args(s : String) -> Array[String] {
  Array::from_iter(s.split(" ").map(x => x.to_owned()))
}

///|
fn wb20_next(state : UInt64) -> UInt64 {
  state * 6364136223846793005UL + 1442695040888963407UL
}

///|
fn wb20_parse_err(args : Array[String]) -> String {
  try {
    ignore(parse_options(args))
    "ok"
  } catch {
    Usage(m) => m
    _ => "other"
  }
}

///|
fn wb20_parse_ref(args : Array[String]) -> Options {
  let o = new_options()
  let mut end = false
  for a in args {
    if end {
      o.positionals.push(a)
      continue
    }
    if a == "--" {
      end = true
      continue
    }
    match a {
      "--json" => o.json = true
      "--strict" => o.strict = true
      "--compat" => o.compat = true
      "--help" | "-h" => o.help = true
      "--version" | "-V" => o.version = true
      _ => o.positionals.push(a)
    }
  }
  o
}

///|
fn wb20_flags_eq(a : Options, b : Options) -> Bool {
  a.json == b.json &&
  a.strict == b.strict &&
  a.compat == b.compat &&
  a.help == b.help &&
  a.version == b.version &&
  a.positionals == b.positionals
}

///|
fn wb20_random_args(state : UInt64) -> (Array[String], UInt64) {
  let pool = wb20_args("--json --strict --compat --help -h --version -V -- -")
  let mut s = state
  let args : Array[String] = []
  s = wb20_next(s)
  let len = (s % 11UL).to_int()
  for _ in 0..<len {
    s = wb20_next(s)
    args.push(pool[(s % pool.length().to_uint64()).to_int()])
  }
  (args, s)
}

///|
fn wb20_rec(
  a : (String?, String?, String?, Int64, Int64, Int32),
) -> @codec.WarcRecord {
  let (wt, uri, date, offset, record_length, payload_len) = a
  let fields : Array[(String, String)] = []
  for p in [("WARC-Type", wt), ("WARC-Target-URI", uri), ("WARC-Date", date)] {
    if p.1 is Some(v) {
      fields.push((p.0, v))
    }
  }
  let payload = Bytes::make(payload_len, b'x')
  let base = @codec.make_record(@header.Warc1_1, fields, payload)
  {
    header: base.header,
    payload: base.payload,
    offset,
    record_length,
    logical_offset: offset,
    logical_length: record_length,
  }
}

///|
fn wb20_rec0(wt : String?, uri : String?, date : String?) -> @codec.WarcRecord {
  wb20_rec((wt, uri, date, 0L, 10L, 0))
}

///|
fn wb20_make(
  wt : String,
  id : String,
  uri : String,
  ctype : String,
  payload : Bytes,
  extra : Array[(String, String)],
) -> @codec.WarcRecord {
  let fields : Array[(String, String)] = [
    ("WARC-Type", wt),
    ("WARC-Record-ID", "<urn:uuid:" + id + ">"),
    ("WARC-Date", "2026-12-24T00:00:00Z"),
    ("WARC-Target-URI", uri),
  ]
  if !ctype.is_empty() {
    fields.push(("Content-Type", ctype))
  }
  fields.append(extra)
  @codec.make_record(@header.Warc1_1, fields, payload)
}

///|
fn wb20_raw_chunked(
  id : String,
  raw_body : Bytes,
  req : Bool,
) -> @codec.WarcRecord {
  let payload = (if req {
      b"POST /submit HTTP/1.1\r\nHost: example.org\r\nTransfer-Encoding: chunked\r\n\r\n"
    } else {
      b"HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nTransfer-Encoding: chunked\r\n\r\n"
    }) +
    raw_body
  let wt = if req { "request" } else { "response" }
  let ct = if req {
    "application/http; msgtype=request"
  } else {
    "application/http; msgtype=response"
  }
  wb20_make(wt, id, "https://example.org/" + id, ct, payload, [
    ("Content-Length", payload.length().to_string()),
    ("WARC-Payload-Digest", @digest.format_warc_digest_sha1(raw_body)),
  ])
}

///|
fn wb20_resp(
  id : String,
  uri : String,
  ctype : String,
  payload : Bytes,
  extra : Array[(String, String)],
) -> @codec.WarcRecord {
  wb20_make("response", id, uri, ctype, payload, extra)
}

///|
fn wb20_sample_pkg() -> (@pipeline.WaczPackage, @pipeline.WaczInspection) {
  let records = @warc.parse_archive(@warc.sample_archive_bytes()).unwrap()
  let archive_bytes = @warc.encode_archive_gz(records)
  let gz = @warc.parse_archive_gz(archive_bytes).unwrap()
  let pkg = @warc.package_wacz(
    gz,
    archive_bytes,
    warc_filename="sample.warc.gz",
    title="T",
  ).unwrap()
  (pkg, @warc.verify_wacz(pkg.bytes).unwrap())
}

///|
fn wb20_val(
  records : Array[@codec.WarcRecord],
  compat : Bool,
) -> @validate.ValidationReport {
  let opts = if compat {
    @validate.ValidationOptions::compat()
  } else {
    @validate.ValidationOptions::strict()
  }
  @warc.validate_archive_with_options(records, opts)
}

///|
fn wb20_count_code(report : @validate.ValidationReport, code : String) -> Int32 {
  report.diagnostics.iter().filter(d => d.code == code).count()
}

///|
fn wb20_diag(
  a : (@validate.Severity, String, Int32, Int64, String),
) -> @validate.Diagnostic {
  let (sev, code, idx, off, msg) = a
  { severity: sev, code, record_index: idx, offset: off, message: msg, }
}

///|
fn wb20_report(
  a : (Int32, Int32, Int32, Array[@validate.Diagnostic]),
) -> @validate.ValidationReport {
  let (rc, ec, wc, ds) = a
  { record_count: rc, error_count: ec, warning_count: wc, diagnostics: ds, }
}

///|
fn wb20_ir(
  a : (ArchiveFormat, Int64, RecordStats, @pipeline.WaczInspection?),
) -> InspectResult {
  let (f, sz, st, w) = a
  { format: f, size_bytes: sz, stats: st, wacz: w, }
}

///|
fn wb20_vo(
  a : (
    ArchiveFormat,
    @validate.ValidationReport,
    @pipeline.WaczInspection?,
    String?,
  ),
) -> ValidateOutcome {
  let (f, rep, w, err) = a
  { format: f, report: rep, wacz: w, error: err, }
}

///|
test "B20 fuzz: parse_options matches reference parser on random args" {
  let mut state = 0x0123456789ABCDEFUL
  for _ in 0..<500 {
    let (args, next) = wb20_random_args(state)
    state = next
    assert_true(wb20_flags_eq(parse_options(args), wb20_parse_ref(args)))
  }
}

///|
test "B20 fuzz: parse_options flags, values, separators, and errors" {
  assert_eq(parse_options([]).positionals, [])
  let f = parse_options(wb20_args("--json --strict --compat --help --version"))
  assert_true(f.json && f.strict && f.compat && f.help && f.version)
  let a = parse_options(wb20_args("--format cdx11 -o o --title T --url u"))
  assert_eq(a.format, Some("cdx11"))
  let d = parse_options(wb20_args("--date d --timestamp t --tail-bytes 2"))
  assert_eq(d.tail_bytes, Some(2L))
  let b = parse_options(wb20_args("--format=cdx11 --output=o --title=T"))
  assert_eq(b.format, Some("cdx11"))
  let s = parse_options(["--", "--json", "-o", "x", "--", "-"])
  assert_eq(s.positionals, ["--json", "-o", "x", "--", "-"])
  let errors : Array[(String, String)] = [
    ("--format", "--format requires a value"),
    ("--tail-bytes 0", "--tail-bytes requires a positive integer, got '0'"),
  ]
  for x in errors {
    assert_eq(wb20_parse_err(wb20_args(x.0)), x.1)
  }
  assert_true(parse_options(["-h", "-V"]).help)
}

///|
test "B20 fuzz: detect_format magic precedence and extension fallback" {
  let pre = "unrecognized archive format for '"
  let suf = "' (expected .warc, .warc.gz, or .wacz)"
  let err = fn(p : String) { Err(pre + p + suf) }
  let fixed : Array[(String, Bytes, Result[ArchiveFormat, String])] = [
    ("x", b"PK\x03\x04rest", Ok(Wacz)),
    ("x", b"PK\x07\x08", err("x")),
    ("x", b"\x1f\x8b\x08\x00", Ok(WarcGz)),
    ("x", b"WARC/1.1\r\n", Ok(Warc)),
    ("x", b"WARC", err("x")),
    ("a.warc", b"", Ok(Warc)),
    ("a.wacz", b"", Ok(Wacz)),
  ]
  for f in fixed {
    let got = Ok(detect_format(f.0, f.1)) catch {
      Data(m) => Err(m)
      _ => Err("other")
    }
    assert_eq(got.map(a => a.name()), f.2.map(a => a.name()))
  }
}

///|
test "B20 fuzz: basename and derive_warc_filename handle separators and Unicode" {
  assert_eq(basename("a/b/c.warc.gz"), "c.warc.gz")
  assert_eq(basename("a\\b\\c.warc"), "c.warc")
  assert_eq(basename("a//b///c"), "c")
  assert_eq(basename("中文/文件.warc"), "文件.warc")
  assert_eq(derive_warc_filename("dir/a.warc", Warc), "a.warc.gz")
  assert_eq(derive_warc_filename("dir/a.warc.gz", WarcGz), "a.warc.gz")
  assert_eq(derive_warc_filename("dir/a.wacz", Wacz), "a.wacz")
  assert_eq(derive_warc_filename("dir/a.gz", Warc), "a.warc.gz")
  assert_eq(derive_warc_filename("", Warc), "")
}

///|
test "B20 fuzz: record_stats_add matches reference accumulators" {
  let types = ["response", "request", "warcinfo", "resource"]
  let mut state = 0xCAFEBABE12345678UL
  for _ in 0..<100 {
    let stats = new_record_stats()
    let mut count = 0
    let mut total_rec = 0L
    let n = ((state >> 4) % 6UL).to_int()
    for _ in 0..<n {
      state = wb20_next(state)
      let wt = types.get((state % (types.length() + 1).to_uint64()).to_int())
      state = wb20_next(state)
      let offset = (state % 100000UL).to_int().to_int64()
      state = wb20_next(state)
      let rec_len = (state % 5000UL).to_int().to_int64()
      state = wb20_next(state)
      let payload_len = (state % 1000UL).to_int()
      let rec = wb20_rec((wt, None, None, offset, rec_len, payload_len))
      record_stats_add(stats, rec)
      count += 1
      total_rec += rec_len
    }
    assert_eq(stats.count, count)
    assert_eq(stats.total_record_bytes, total_rec)
  }
}

///|
test "B20 fuzz: find_main_page selects first response url and date" {
  let first = [
    wb20_rec0(Some("response"), Some("u2"), Some("d2")),
    wb20_rec0(Some("response"), Some("u3"), Some("d3")),
  ]
  assert_eq(find_main_page(first), (Some("u2"), Some("d2")))
}

///|
test "B20 fuzz: JSON helpers preserve adversarial strings and Int64 exactness" {
  let evil = "a\"b\\c\n\t\r\u{0000}\u{001F}中文😀</script>&<>"
  for s in [evil, "中文😀"] {
    let encoded = q(s)
    let parsed = @json.parse(encoded) catch {
      _ => abort("invalid JSON string encoding: " + encoded)
    }
    match parsed {
      Json::String(out) => assert_eq(out, s)
      _ => abort("JSON string did not round-trip")
    }
  }
  for v in [0L, -1L, 9007199254740993L] {
    assert_eq(oi(Some(v)), v.to_string())
    assert_eq(opt_int64_string(Some(v)), v.to_string())
  }
}

///|
test "B20 fuzz: inspect_json and validate_json handle adversarial fields" {
  let evil = "a\"b\\c\n\t\r\u{0000}中文😀</script>"
  let stats = new_record_stats()
  record_stats_add(
    stats,
    wb20_rec(
      (Some("response"), None, None, 9007199254740993L, 9007199254740995L, 10),
    ),
  )
  record_stats_add(stats, wb20_rec((Some("request"), None, None, 2L, 3L, 0)))
  let e = "{\"file\":\"a\\\"b\\\\c\\n\\t\\r\\u0000中文😀</script>\",\"format\":\"warc.gz\",\"size_bytes\":9007199254740997,\"records\":2,\"types\":{\"response\":1,\"request\":1},\"offsets\":{\"first\":9007199254740993,\"last\":2,\"total_record_bytes\":9007199254740998,\"total_payload_bytes\":10,\"min_record_length\":3,\"max_record_length\":9007199254740995}}"
  assert_eq(ijson(evil, wb20_ir((WarcGz, 9007199254740997L, stats, None))), e)
  let (_, info) = wb20_sample_pkg()
  let diag1 = wb20_diag(
    (@validate.Error, "CODE\"\\\n" + evil, 3, 9007199254740993L, "msg " + evil),
  )
  let diag2 = wb20_diag((@validate.Warning, "WARN", -1, 0L, "warn"))
  let report = wb20_report((4, 1, 1, [diag1, diag2]))
  let v = "{\"file\":\"a\\\"b\\\\c\\n\\t\\r\\u0000中文😀</script>\",\"format\":\"wacz\",\"mode\":\"compat\",\"valid\":false,\"record_count\":4,\"error_count\":1,\"warning_count\":1,\"diagnostics\":[{\"severity\":\"error\",\"code\":\"CODE\\\"\\\\\\na\\\"b\\\\c\\n\\t\\r\\u0000中文😀</script>\",\"record_index\":3,\"offset\":9007199254740993,\"message\":\"msg a\\\"b\\\\c\\n\\t\\r\\u0000中文😀</script>\"},{\"severity\":\"warning\",\"code\":\"WARN\",\"record_index\":-1,\"offset\":0,\"message\":\"warn\"}],\"wacz_verified\":true,\"wacz_version\":\"1.1.1\"}"
  assert_eq(vjson(evil, Compat, wb20_vo((Wacz, report, Some(info), None))), v)
  let valid = wb20_report((0, 0, 0, []))
  let ve = "{\"file\":\"a\\\"b\\\\c\\n\\t\\r\\u0000中文😀</script>\",\"format\":\"wacz\",\"mode\":\"compat\",\"valid\":false,\"error\":\"bad a\\\"b\\\\c\\n\\t\\r\\u0000中文😀</script>\"}"
  assert_eq(
    vejson(evil, Compat, wb20_vo((Wacz, valid, None, Some("bad " + evil)))),
    ve,
  )
}

///|
test "B20 fuzz: verify_json, pack_json, and clean_json serialize fields" {
  let evil = "a\"b\\c\n\t\r\u{0000}中文😀</script>"
  let (pkg, info) = wb20_sample_pkg()
  let v = "{\"file\":\"a\\\"b\\\\c\\n\\t\\r\\u0000中文😀</script>\",\"valid\":true,\"wacz_version\":\"1.1.1\",\"title\":\"T\",\"entry_count\":5,\"resource_count\":3,\"page_count\":1,\"cdxj_entry_count\":3,\"range_verified_records\":3,\"archive_paths\":[\"archive/sample.warc.gz\"],\"index_paths\":[\"indexes/index.cdx\"],\"datapackage_digest\":\"{\\\"path\\\":\\\"datapackage.json\\\",\\\"hash\\\":\\\"sha256:7b41d417f7cd1071c8fc3fc8eab032593f1703ccf3d718a61f14f6540bdef5b9\\\"}\"}"
  assert_eq(verify_json(evil, info), v)
  let out = "out " + evil
  let url = Some("https://example.org/")
  let p = "{\"file\":\"a\\\"b\\\\c\\n\\t\\r\\u0000中文😀</script>\",\"output\":\"out a\\\"b\\\\c\\n\\t\\r\\u0000中文😀</script>\",\"format\":\"warc.gz\",\"records\":6,\"warc_bytes\":2088,\"wacz_bytes\":4267,\"warc_entry\":\"archive/sample.warc.gz\",\"index_entry\":\"indexes/index.cdx\",\"pages_entry\":\"pages/pages.jsonl\",\"datapackage_digest\":\"{\\\"path\\\":\\\"datapackage.json\\\",\\\"hash\\\":\\\"sha256:7b41d417f7cd1071c8fc3fc8eab032593f1703ccf3d718a61f14f6540bdef5b9\\\"}\",\"main_page_url\":\"https://example.org/\",\"main_page_date\":null}"
  assert_eq(pjson(evil, out, WarcGz, 6, 2088, pkg, url, None), p)
  let st : @corpus.CorpusStats = {
    total_records: 10,
    html_candidates: 8,
    kept_documents: 3,
    dropped_non_html: 2,
    dropped_http_status: 1,
    dropped_too_short: 1,
    dropped_low_quality: 1,
    dropped_language: 1,
    dropped_exact_dup: 1,
    dropped_near_dup: 1,
    total_input_bytes: 9007199254740993L,
    total_output_chars: 123L,
  }
  let c = "{\"file\":\"a\\\"b\\\\c\\n\\t\\r\\u0000中文😀</script>\",\"output\":\"out a\\\"b\\\\c\\n\\t\\r\\u0000中文😀</script>\",\"format\":\"wacz\",\"records\":10,\"kept_documents\":3,\"dropped\":{\"non_html\":2,\"http_status\":1,\"too_short\":1,\"low_quality\":1,\"language\":1,\"exact_dup\":1,\"near_dup\":1},\"jsonl_bytes\":456}"
  assert_eq(cjson((evil, out, Wacz, st, 456)), c)
}

///|
test "B20 fuzz: library compat classification for raw-chunked and non-HTTP payloads" {
  let raw_body = b"5\r\nhello\r\n0\r\n\r\n"
  let resp = wb20_raw_chunked("resp", raw_body, false)
  let req = wb20_raw_chunked("req", raw_body, true)
  let nonhttp_payload = b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nTransfer-Encoding: chunked\r\n\r\n" +
    raw_body
  let extra = [
    ("Content-Length", nonhttp_payload.length().to_string()),
    ("WARC-Payload-Digest", @digest.format_warc_digest_sha1(raw_body)),
  ]
  let nonhttp = wb20_resp("nh", "u", "text/plain", nonhttp_payload, extra)
  let code = "PAYLOAD_DIGEST_MATCHES_RAW_CHUNKED"
  for rec in [resp, req] {
    let strict = wb20_val([rec], false)
    assert_false(strict.is_valid())
    assert_eq(wb20_count_code(strict, code), 1)
    let compat = wb20_val([rec], true)
    assert_eq(wb20_count_code(compat, code), 1)
  }
  let compat_nh = wb20_val([nonhttp], true)
  assert_false(compat_nh.is_valid())
  assert_eq(wb20_count_code(compat_nh, "PAYLOAD_DIGEST_MISMATCH"), 1)
}

///|
test "B20 fuzz: library compat handles segmented raw-chunked digests" {
  let raw_body = b"5\r\nhello\r\n0\r\n\r\n"
  let full = b"HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nTransfer-Encoding: chunked\r\n\r\n" +
    raw_body
  let seg1 = full[0:full.length() / 2].to_owned()
  let seg2 = full[full.length() / 2:].to_owned()
  let uri = "https://example.org/segmented"
  let ct = "application/http; msgtype=response"
  let oe = [
    ("WARC-Segment-Number", "1"),
    ("WARC-Payload-Digest", @digest.format_warc_digest_sha1(raw_body)),
  ]
  let origin = wb20_resp("seg-orig", uri, ct, seg1, oe)
  let ce = [
    ("WARC-Segment-Origin-ID", "<urn:uuid:seg-orig>"),
    ("WARC-Segment-Number", "2"),
    ("WARC-Segment-Total-Length", full.length().to_string()),
    ("WARC-Payload-Digest", @digest.format_warc_digest_sha1(raw_body)),
  ]
  let cont = wb20_make("continuation", "seg-cont", uri, "", seg2, ce)
  let code = "PAYLOAD_DIGEST_MATCHES_RAW_CHUNKED"
  let strict = wb20_val([origin, cont], false)
  assert_false(strict.is_valid())
  assert_eq(wb20_count_code(strict, code), 2)
  let compat = wb20_val([origin, cont], true)
  assert_eq(wb20_count_code(compat, code), 2)
}

///|
test "B20 fuzz: append_truncated_warning and classify_parse_error invariants" {
  let diag1 = wb20_diag((@validate.Error, "OTHER_ERROR", 0, 7L, "err"))
  let diag2 = wb20_diag((@validate.Warning, "SOME_WARNING", 1, 9L, "warn"))
  let report = wb20_report((3, 1, 1, [diag1, diag2]))
  assert_eq(append_truncated_warning((report, None, 123L)), report)
  let w = Some("eof")
  let with_trunc = append_truncated_warning((report, w, 123L))
  let trunc = with_trunc.diagnostics[2]
  assert_eq(trunc.code, "TRUNCATED_ARCHIVE")
  assert_true(trunc.message.contains("eof"))
  let cases : Array[(@codec.CodecError, String)] = [
    (@codec.UnexpectedEof("x"), "TRUNCATED_ARCHIVE"),
    (@codec.InvalidTrailingSeparator("x"), "TRUNCATED_ARCHIVE"),
  ]
  for c in cases {
    assert_eq(classify_parse_error(c.0), c.1)
  }
}
