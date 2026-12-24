///|
test "strict and compat raw-chunked payload digest diagnostic" {
  let raw = b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nHello\r\n6\r\n World\r\n0\r\n\r\n"
  let body = b"5\r\nHello\r\n6\r\n World\r\n0\r\n\r\n"
  let entity = b"Hello World"
  let rpd = dg(body, "sha1")
  let epd = dg(entity, "sha1")
  let wpd = dg(b"neither", "sha1")
  let mk = fn(pd : String) {
    rpx("<u:1>", "https://e", raw, [
      ("WARC-Block-Digest", dg(raw, "sha1")),
      ("WARC-Payload-Digest", pd),
    ])
  }
  let s = bad1([mk(rpd)], "PAYLOAD_DIGEST_MATCHES_RAW_CHUNKED")
  assert_eq(cc(s, "PAYLOAD_DIGEST_MISMATCH"), 0)
  assert_true(
    fm(s, "PAYLOAD_DIGEST_MATCHES_RAW_CHUNKED").contains("raw chunked"),
  )
  let so = @validate.ValidationOptions::strict()
  let co = @validate.ValidationOptions::compat()
  assert_eq(@validate.validate_archive_with_options([mk(rpd)], so), s)
  let c = @validate.validate_archive_with_options([mk(rpd)], co)
  assert_eq(c, warn1c([mk(rpd)], "PAYLOAD_DIGEST_MATCHES_RAW_CHUNKED"))
  assert_eq(c.diagnostics[0].severity, @validate.Warning)
  ignore(ok([mk(epd)]))
  ignore(okc([mk(epd)]))
  let cb = bad1c([mk(wpd)], "PAYLOAD_DIGEST_MISMATCH")
  assert_eq(cc(cb, "PAYLOAD_DIGEST_MATCHES_RAW_CHUNKED"), 0)
}

///|
test "duplicate WARC-Record-ID summarized once per duplicated ID" {
  let r1 = wi("<u:2>", b"a: 1\r\n")
  let r2 = rs("<u:2>", "https://e", b"one")
  let r3 = rs("<u:2>", "https://e", b"two")
  let s = bad1([r1, r2, r3], "DUPLICATE_RECORD_ID")
  let m = fm(s, "DUPLICATE_RECORD_ID")
  for x in ["3 times", "#0", "#1", "#2"] {
    assert_true(m.contains(x))
  }
  ignore(bad1c([r1, r2, r3], "DUPLICATE_RECORD_ID"))
}

///|
test "lenient parse returns complete prefix plus TRUNCATED_ARCHIVE diagnostic" {
  let r1 = wi("<u:3>", b"software: moon-warc\r\n")
  let r2 = rs("<u:4>", "https://e", b"payload-that-will-be-truncated")
  let full = @codec.encode_all([r1, r2])
  let ok = @validate.parse_archive_lenient(full)
  assert_true(ok.complete)
  assert_eq(ok.records.length(), 2)
  assert_eq(ok.diagnostics.length(), 0)
  let tr = full[:full.length() - 8]
  assert_true(@codec.parse_all(tr) is Err(_))
  let lr = @validate.parse_archive_lenient(tr)
  assert_false(lr.complete)
  assert_eq(lr.records.length(), 1)
  assert_eq(lr.records[0].header.record_id(), Some("<u:3>"))
  assert_eq(lr.diagnostics.length(), 1)
  let d = lr.diagnostics[0]
  assert_eq(d.severity, @validate.Error)
  assert_eq(d.code, "TRUNCATED_ARCHIVE")
  assert_true(d.message.contains("truncated"))
  let r3 = rs("<u:5>", "https://e", b"after")
  let bad = b"WARC/1.1\r\nWARC-Type: resource\r\nWARC-Record-ID: <u:6>\r\nWARC-Date: 2026-12-24T10:00:02Z\r\nWARC-Target-URI: https://e\r\nContent-Type: text/plain\r\nContent-Length: 7\r\n\r\nshort\r\n\r\n"
  let comb = @codec.encode_all([r1]) + bad + @codec.encode_all([r3])
  assert_true(@codec.parse_all(comb) is Err(@codec.InvalidTrailingSeparator(_)))
  let res2 = @validate.parse_archive_lenient(comb)
  assert_false(res2.complete)
  assert_eq(res2.records.length(), 1)
  assert_eq(res2.diagnostics.length(), 1)
  assert_eq(res2.diagnostics[0].code, "TRUNCATED_ARCHIVE")
  assert_eq(res2.diagnostics[0].record_index, 1)
  let gz = @codec.encode_all_gz([r1, r2])
  let gzt = gz[:gz.length() - 8]
  assert_true(@codec.parse_all_gz(gzt) is Err(_))
  let gzr = @validate.parse_archive_gz_lenient(gzt)
  assert_false(gzr.complete)
  assert_eq(gzr.records.length(), 1)
  assert_eq(gzr.diagnostics.length(), 1)
  assert_eq(gzr.diagnostics[0].code, "TRUNCATED_ARCHIVE")
  let old = b"WARC/0.18\r\nWARC-Type: warcinfo\r\nWARC-Record-ID: <u:7>\r\nWARC-Date: 2008-04-30T20:48:25Z\r\nContent-Length: 0\r\n\r\n\r\n\r\n"
  let oldr = @validate.parse_archive_lenient(old)
  assert_false(oldr.complete)
  assert_eq(oldr.records.length(), 0)
  assert_eq(oldr.diagnostics.length(), 1)
  assert_eq(oldr.diagnostics[0].code, "PARSE_ERROR")
}

///|
test "WARC/0.17 pre-ISO draft parses, validates, and lenient-parses cleanly" {
  let p = b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 5\r\n\r\nhello"
  let r = @codec.make_record(
    @header.Warc0_17,
    [
      ("WARC-Type", "response"),
      ("WARC-Target-URI", "http://e"),
      ("WARC-Date", "2008-04-30T20:48:25Z"),
      ("WARC-Record-ID", "<u:8>"),
      ("Content-Type", "application/http; msgtype=response"),
      ("Content-Length", p.length().to_string()),
    ],
    p,
  )
  let w = @codec.encode_all([r])
  assert_true(w.has_prefix(b"WARC/0.17\r\n"))
  let ps = @codec.parse_all(w).unwrap()
  assert_eq(ps.length(), 1)
  assert_eq(ps[0].header.version, @header.Warc0_17)
  let s = @validate.validate_archive(ps)
  assert_true(s.is_valid())
  let l = @validate.parse_archive_lenient(w)
  assert_true(l.complete)
  assert_eq(l.records.length(), 1)
  assert_eq(l.diagnostics.length(), 0)
}

///|
test "compat downgrades wget metadata duplicate WARC-Record-ID quirk only" {
  let r1 = rs(
    "<u:9>", "metadata://gnu.org/software/wget/warc/MANIFEST.txt", b"manifest",
  )
  let r2 = rs(
    "<u:9>", "metadata://gnu.org/software/wget/warc/wget_arguments.txt", b"args",
  )
  ignore(bad1([r1, r2], "DUPLICATE_RECORD_ID"))
  ignore(warn1c([r1, r2], "DUPLICATE_RECORD_ID"))
}

///|
test "compat downgrades stale HTTP Content-Length raw-body payload digest quirk" {
  let full = b"<html>full body</html>"
  let p = b"HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: 5\r\n\r\n" +
    full
  let r = rpx("<u:124>", "https://e", p, [
    ("WARC-Block-Digest", dg(p, "sha1")),
    ("WARC-Payload-Digest", dg(full, "sha1")),
  ])
  let s = bad1([r], "PAYLOAD_DIGEST_MATCHES_RAW_BODY")
  assert_eq(cc(s, "PAYLOAD_DIGEST_MISMATCH"), 0)
  ignore(warn1c([r], "PAYLOAD_DIGEST_MATCHES_RAW_BODY"))
}

///|
test "compat accepts ArchiveWeb.page request line without HTTP version" {
  let p = b"GET /\r\nHost: e\r\n\r\n"
  let r = rqx("<u:11>", "https://e", p, [
    ("WARC-Block-Digest", dg(p, "sha1")),
    ("WARC-Payload-Digest", dg(b"", "sha1")),
  ])
  ignore(bad1([r], "INVALID_HTTP_PAYLOAD"))
  ignore(warn1c([r], "HTTP_REQUEST_LINE_WITHOUT_VERSION"))
}

///|
test "compat downgrades identical repeated warcinfo duplicate record ID quirk" {
  let r1 = wi("<u:12>", b"software: test\r\n")
  let r2 = wi("<u:12>", b"software: test\r\n")
  ignore(bad1([r1, r2], "DUPLICATE_RECORD_ID"))
  let c = warn1c([r1, r2], "DUPLICATE_RECORD_ID")
  assert_true(
    fm(c, "DUPLICATE_RECORD_ID").contains("identical repeated warcinfo"),
  )
}
