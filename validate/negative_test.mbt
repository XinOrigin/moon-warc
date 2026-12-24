///|
test "negative bad WARC version rejected by header parser and codec" {
  for v in ["WARC/1.2", "WARC/0.9", "WARC/2.0"] {
    assert_true(@header.WarcVersion::parse(v) is Err(_))
  }
  let w = b"WARC/1.2\r\nWARC-Type: warcinfo\r\nWARC-Record-ID: <u:13>\r\nWARC-Date: 2026-11-25T00:00:00Z\r\nContent-Length: 0\r\n\r\n\r\n\r\n"
  let e = @codec.parse_all(w)
  assert_true(e is Err(@codec.HeaderError(@header.InvalidVersion(_))))
}

///|
test "negative malformed WARC header lines rejected by codec" {
  for h in [b"BadHeaderWithoutColon", b": missing-name", b"  orphan-fold"] {
    let w = b"WARC/1.1\r\n" + h + b"\r\nContent-Length: 0\r\n\r\n\r\n\r\n"
    let e = @codec.parse_all(w)
    assert_true(e is Err(@codec.HeaderError(@header.InvalidHeaderLine(_))))
  }
}

///|
test "negative Content-Length negative values rejected by codec and validator" {
  let w = b"WARC/1.1\r\nWARC-Type: warcinfo\r\nWARC-Record-ID: <u:14>\r\nWARC-Date: 2026-11-25T00:00:00Z\r\nContent-Length: -1\r\n\r\n\r\n\r\n"
  let e = @codec.parse_all(w)
  assert_true(e is Err(@codec.HeaderError(@header.InvalidContentLength(_))))
  let r = rc("warcinfo", "<u:14>", b"", "", [("Content-Length", "-42")])
  ignore(chk([r], false, ["INVALID_CONTENT_LENGTH"]))
}

///|
test "negative Content-Length overflow, non-numeric, empty, and missing rejected" {
  for
    bad_cl in [
      "9223372036854775808", "99999999999999999999", "12abc", "", "12.5",
    ] {
    let h = @header.WarcHeader::new(@header.Warc1_1, [
      ("WARC-Type", "warcinfo"),
      ("WARC-Record-ID", "<u:15>"),
      ("WARC-Date", dd),
      ("Content-Length", bad_cl),
    ])
    let e = h.parse_content_length()
    assert_true(e is Err(@header.InvalidContentLength(_)))
  }
  let h = @header.WarcHeader::new(@header.Warc1_1, [
    ("WARC-Type", "warcinfo"),
    ("WARC-Record-ID", "<u:16>"),
    ("WARC-Date", dd),
  ])
  let e = h.parse_content_length()
  assert_true(e is Err(@header.MissingRequiredHeader("Content-Length")))
  let r = mk(h.fields, b"")
  ignore(chk([r], false, ["INVALID_CONTENT_LENGTH"]))
}

///|
test "negative Content-Length mismatch flagged by validate_archive" {
  let f : F = [("Content-Length", "10")]
  let r = rc("resource", "<u:17>", b"12345", "https://e", f)
  ignore(chk([r], false, ["CONTENT_LENGTH_MISMATCH"]))
}

///|
test "negative truncated WARC payload rejected with UnexpectedEof" {
  let w = @codec.encode_record(rs("<u:18>", "https://e", b"0123456789abcdef"))
  let e1 = @codec.parse_all(w[0:w.length() - 5])
  assert_true(e1 is Err(@codec.UnexpectedEof(_)))
  let e2 = @codec.parse_all(w[0:w.length() - 10])
  assert_true(e2 is Err(@codec.UnexpectedEof(_)))
}

///|
test "negative bad trailing record separator rejected" {
  let w = @codec.encode_record(wi("<u:19>", b"software: moon-warc\r\n"))
  let p = w[0:w.length() - 4].to_owned()
  for s in [b"\r\n\n\n", b"\n\n\r\n", b"\r\n\rX"] {
    let e = @codec.parse_all(p + s)
    assert_true(e is Err(@codec.InvalidTrailingSeparator(_)))
  }
  let e = @codec.parse_all(p + b"\r\n")
  assert_true(e is Err(@codec.UnexpectedEof(_)))
}

///|
test "negative incomplete header missing CRLFCRLF terminator rejected" {
  let p = b"WARC/1.1\r\nWARC-Type: warcinfo\r\nWARC-Record-ID: <u:20>\r\nContent-Length: 0\r\n"
  let e = @codec.parse_all(p)
  assert_true(e is Err(@codec.UnexpectedEof(_)))
}

///|
test "negative tampered SHA-256 WARC-Block-Digest detected" {
  let r = rs("<u:21>", "https://e", b"authentic-block-bytes")
  let p = @codec.parse_all(@codec.encode_record(r)).unwrap()
  let t = @codec.make_record(
    p[0].header.version,
    p[0].header.fields,
    b"tampered!-block-bytes",
  )
  ignore(chk([t], false, ["BLOCK_DIGEST_MISMATCH"]))
}

///|
test "negative tampered SHA-1 WARC-Block-Digest detected" {
  let f : F = [("WARC-Block-Digest", "sha1:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA")]
  let r = rx("<u:22>", "https://e", b"sha1-block-data", f)
  ignore(chk([r], false, ["BLOCK_DIGEST_MISMATCH"]))
}

///|
test "negative malformed WARC-Block-Digest flagged as Error while valid unsupported algorithms warn" {
  for bad_bd in ["sha256:SHORT", "nocolon", "bad algo:1234", "md5:bad space"] {
    let r = rc("warcinfo", "<u:23>", b"hi", "", [("WARC-Block-Digest", bad_bd)])
    ignore(chk([r], false, ["INVALID_BLOCK_DIGEST"]))
  }
  for valid_dig in [dg(b"hi", "md5"), dg(b"hi", "sha384"), dg(b"hi", "sha512")] {
    let r = rx("<u:24>", "https://e", b"hi", [
      ("WARC-Block-Digest", valid_dig),
      ("WARC-Payload-Digest", valid_dig),
    ])
    ignore(ok([r]))
  }
  let cs = ["BLOCK_DIGEST_MISMATCH", "PAYLOAD_DIGEST_MISMATCH"]
  for
    tampered_dig in [
      "md5:d41d8cd98f00b204e9800998ecf8427e", "sha384:38b060a751ac96384cd9327eb1b1e36a21fdb71114be07434c0cc7bf63f6e1da274edebfe76f65fbd51ad2f14898b95b",
      "sha512:cf83e1357eefb8bdf1542850d66d8007d620e4050b5715dc83f4a921d36ce9ce47d0d13c5d85f2b0ff8318d2877eec2f63b931bd47417a81a538327af927da3e",
    ] {
    let r = rx("<u:25>", "https://e", b"hi", [
      ("WARC-Block-Digest", tampered_dig),
      ("WARC-Payload-Digest", tampered_dig),
    ])
    ignore(chk([r], false, cs))
  }
  for
    other_bd in [
      "blake2b:d41d8cd98f00b204e9800998ecf8427e", "sha999:cf83e1357eefb8bdf1542850d66d8007",
    ] {
    let r = rx("<u:26>", "https://e", b"hi", [
      ("WARC-Block-Digest", other_bd),
      ("WARC-Payload-Digest", other_bd),
    ])
    ignore(chk([r], true, ["UNSUPPORTED_DIGEST_ALGORITHM"]))
  }
}

///|
test "negative tampered WARC-Payload-Digest on non-chunked HTTP response" {
  let raw = b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\n\r\nreal body"
  let r = rp("<u:27>", "https://e", raw, dg(b"different body", "sha256"))
  let p = bad1([r], "PAYLOAD_DIGEST_MISMATCH")
  assert_false(cc(p, "BLOCK_DIGEST_MISMATCH") > 0)
}

///|
test "negative tampered WARC-Payload-Digest on chunked HTTP response" {
  let raw = b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nHello\r\n7\r\n, World\r\n0\r\n\r\n"
  let r = rp("<u:28>", "https://e", raw, dg(b"Hello, Tampered", "sha256"))
  let p = bad1([r], "PAYLOAD_DIGEST_MISMATCH")
  assert_false(cc(p, "BLOCK_DIGEST_MISMATCH") > 0)
}

///|
test "negative tampered SHA-1 WARC-Payload-Digest on chunked HTTP response" {
  let raw = b"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n4\r\nABCD\r\n0\r\n\r\n"
  let r = rpx("<u:29>", "https://e", raw, [
    ("WARC-Block-Digest", dg(raw, "sha1")),
    ("WARC-Payload-Digest", dg(b"WXYZ", "sha1")),
  ])
  let p = bad1([r], "PAYLOAD_DIGEST_MISMATCH")
  assert_false(cc(p, "BLOCK_DIGEST_MISMATCH") > 0)
}

///|
test "negative invalid HTTP payload in response triggers INVALID_HTTP_PAYLOAD" {
  let raw = b"NOT AN HTTP RESPONSE"
  let ff : F = [("WARC-Payload-Digest", dg(raw, "sha256"))]
  let r = rpx("<u:30>", "https://e", raw, ff)
  ignore(chk([r], false, ["INVALID_HTTP_PAYLOAD"]))
}

///|
test "negative malformed chunked hex sizes rejected by http_payload and validator" {
  for
    c in [
      b"ZZ\r\nab\r\n0\r\n\r\n", b"-5\r\nhello\r\n0\r\n\r\n", b"\r\nab\r\n0\r\n\r\n",
      b"ffffffff\r\nab\r\n0\r\n\r\n",
    ] {
    let e = @http_payload.decode_chunked(c)
    assert_true(e is Err(@http_payload.InvalidChunkSize(_)))
  }
  let raw = b"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\nG1\r\nhello\r\n0\r\n\r\n"
  let pd = dg(b"hello", "sha256")
  let r = rpx("<u:31>", "https://e", raw, [("WARC-Payload-Digest", pd)])
  ignore(chk([r], false, ["INVALID_HTTP_CHUNKED_BODY"]))
}

///|
test "negative truncated chunk body and missing chunk CRLF flagged by validator" {
  let h1 = b"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nHelloXX0\r\n\r\n"
  let pd = dg(b"Hello", "sha256")
  let r1 = rpx("<u:32>", "https://e", h1, [("WARC-Payload-Digest", pd)])
  let h2 = b"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nHel"
  let r2 = rpx("<u:33>", "https://e", h2, [("WARC-Payload-Digest", pd)])
  let p = chk([r1, r2], false, ["INVALID_HTTP_CHUNKED_BODY"])
  assert_eq(cc(p, "INVALID_HTTP_CHUNKED_BODY"), 2)
}

///|
test "negative invalid leap-day 2025-02-29T00:00:00Z and century 1900-02-29 rejected" {
  for d in ["2025-02-29T00:00:00Z", "1900-02-29T00:00:00Z"] {
    let e = @header.WarcDate::parse(d)
    assert_true(e is Err(@header.InvalidDate(_)))
  }
  assert_true(@header.WarcDate::parse("2000-02-29T23:59:59Z") is Ok(_))
  let r = mk(
    [
      ("WARC-Type", "warcinfo"),
      ("WARC-Record-ID", "<u:34>"),
      ("WARC-Date", "2025-02-29T00:00:00Z"),
      ("Content-Length", "11"),
    ],
    b"test: leap\r\n",
  )
  ignore(chk([r], false, ["INVALID_WARC_DATE"]))
}

///|
test "negative out-of-range and non-UTC WARC-Date formats rejected" {
  for
    d in [
      "2026-00-01T00:00:00Z", "2026-13-01T00:00:00Z", "2026-04-31T00:00:00Z", "2026-11-25T24:00:00Z",
      "2026-11-25T00:60:00Z", "2026-11-25T00:00:60Z", "2026-11-25T00:00:00+00:00",
      "2026-11-25 00:00:00Z", "2026-11-25T00:00:00.Z",
    ] {
    let e = @header.WarcDate::parse(d)
    assert_true(e is Err(@header.InvalidDate(_)))
  }
}

///|
test "negative duplicate WARC-Record-ID summarized once per duplicated ID" {
  let r1 = wi("<u:2>", b"a: 1\r\n")
  let r2 = rs("<u:2>", "https://e", b"one")
  let r3 = rs("<u:2>", "https://e", b"two")
  let p = bad1([r1, r2, r3], "DUPLICATE_RECORD_ID")
  let s = fm(p, "DUPLICATE_RECORD_ID")
  for x in ["3 times", "#0", "#1", "#2"] {
    assert_true(s.contains(x))
  }
}

///|
test "negative missing or malformed WARC-Record-ID and missing WARC-Type/Date" {
  let r1 = mk([("Content-Length", "0")], b"")
  let r2 = rc("warcinfo", "urn:uuid:no-brackets", b"", "", [])
  let r3 = rc("warcinfo", "<>", b"", "", [])
  let cs = ["MISSING_WARC_TYPE", "MISSING_RECORD_ID", "MISSING_WARC_DATE"]
  let p = chk([r1, r2, r3], false, cs)
  assert_eq(cc(p, "INVALID_RECORD_ID"), 2)
}

///|
test "negative missing or blank WARC-Target-URI flagged across URI-bearing types" {
  let recs : Array[R] = []
  for wt in ["response", "request", "resource", "revisit", "conversion"] {
    let f : F = [
      ("WARC-Type", wt),
      ("WARC-Record-ID", "<u:35>"),
      ("WARC-Date", dd),
      ("Content-Length", "0"),
    ]
    if wt == "revisit" {
      f.push(("WARC-Profile", ip))
    }
    recs.push(mk(f, b""))
  }
  recs.push(rc("resource", "<u:36>", b"", "   ", []))
  let p = chk(recs, false, ["MISSING_TARGET_URI"])
  assert_eq(cc(p, "MISSING_TARGET_URI"), 6)
}

///|
test "negative missing, blank WARC-Profile and invalid Payload-Digest on revisit" {
  let r1 = rc("revisit", "<u:37>", b"", "https://e", [])
  let ff : F = [("WARC-Profile", "   "), ("WARC-Payload-Digest", "sha256:BAD")]
  let r2 = rc("revisit", "<u:38>", b"", "https://e", ff)
  let cs = ["MISSING_WARC_PROFILE", "INVALID_PAYLOAD_DIGEST"]
  let p = chk([r1, r2], false, cs)
  assert_eq(cc(p, "MISSING_WARC_PROFILE"), 2)
}

///|
test "negative self-referential revisit fails validation and does not self-resolve while dangling refs warn only" {
  let sr = rv("<u:39>", "https://e", dg(b"absent", "sha256"), "<u:39>")
  let gq = b"GET /self HTTP/1.1\r\nHost: e\r\n\r\n"
  let dr = rqx("<u:40>", "https://e", gq, [("WARC-Concurrent-To", "<u:41>")])
  let cs = ["INVALID_REFERS_TO", "UNRESOLVED_CONCURRENT_TO"]
  let p = chk([sr, dr], false, cs)
  assert_eq(p.error_count, 1)
  assert_eq(p.warning_count, 1)
  let q = @validate.validate_archive([dr])
  assert_true(q.is_valid())
  assert_eq(q.warning_count, 1)
  assert_true(cc(q, "UNRESOLVED_CONCURRENT_TO") > 0)
  let z = @validate.resolve_revisits([sr, dr])
  assert_eq(z.length(), 1)
  assert_eq(z[0].match_kind, @validate.Unresolved)
}

///|
test "segmented response and continuation records validate cleanly when well-formed" {
  let full = b"Hello segmented world!"
  let p1 = b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\n\r\nHello "
  let p2 = b"segmented world!"
  let o = rpx("<u:42>", "https://e", p1, [
    ("WARC-Segment-Number", "1"),
    ("WARC-Payload-Digest", dg(full, "sha256")),
    ("WARC-Block-Digest", dg(p1, "sha256")),
  ])
  let c = ctx("<u:43>", "<u:42>", "2", "https://e", p2, [
    ("WARC-Segment-Total-Length", (p1.length() + p2.length()).to_string()),
    ("WARC-Block-Digest", dg(p2, "sha256")),
  ])
  ignore(ok([o, c]))
}

///|
test "negative continuation records catch missing origin, invalid segment number, and unresolved origin warning" {
  let r1 = rc("continuation", "<u:44>", b"", "", [("WARC-Segment-Number", "2")])
  let r2 = ctx("<u:45>", "<u:46>", "1", "", b"", [])
  let cs = [
    "MISSING_SEGMENT_ORIGIN_ID", "INVALID_SEGMENT_NUMBER", "UNRESOLVED_SEGMENT_ORIGIN_ID",
  ]
  ignore(chk([r1, r2], false, cs))
}

///|
test "negative validate_archive rejects bad non-continuation segment numbers and continuation-targeting origin ID" {
  let r1 = rx("<u:47>", "https://e", b"abc", [("WARC-Segment-Number", "2")])
  let r2 = ctx("<u:48>", "<u:47>", "2", "", b"def", [])
  let cs = ["INVALID_SEGMENT_NUMBER", "INVALID_SEGMENT_ORIGIN_ID"]
  ignore(chk([r1, r2], false, cs))
}

///|
test "negative validate_archive flags missing final segment, wrong segment total length, and tampered reassembled payload digest" {
  let s1 = rx("<u:49>", "https://e", b"part1-", [
    ("Content-Type", "application/octet-stream"),
    ("WARC-Segment-Number", "1"),
    ("WARC-Block-Digest", dg(b"part1-", "sha256")),
  ])
  let ff : F = [("WARC-Block-Digest", dg(b"part2-", "sha256"))]
  let s2 = ctx("<u:50>", "<u:49>", "2", "https://e", b"part2-", ff)
  ignore(chk([s1, s2], false, ["INCOMPLETE_SEGMENTED_RECORD"]))
  ignore(chk([s1], false, ["INCOMPLETE_SEGMENTED_RECORD"]))
  let s2b = ctx("<u:50>", "<u:49>", "2", "https://e", b"part2-", [
    ("WARC-Segment-Total-Length", "999"),
    ("WARC-Block-Digest", dg(b"part2-", "sha256")),
  ])
  ignore(chk([s1, s2b], false, ["SEGMENT_TOTAL_LENGTH_MISMATCH"]))
  let s1h = s1.header.with_field(
    "WARC-Payload-Digest",
    dg(b"wrong-logical-payload", "sha256"),
  )
  let s1b = @codec.make_record(s1.header.version, s1h.fields, s1.payload)
  let s2h = s2.header.with_field("WARC-Segment-Total-Length", "12")
  let s2c = @codec.make_record(s2.header.version, s2h.fields, s2.payload)
  ignore(chk([s1b, s2c], false, ["PAYLOAD_DIGEST_MISMATCH"]))
}

///|
test "negative validate_archive catches tampered WARC-Payload-Digest on HTTP request and non-HTTP DNS response" {
  let req = b"POST /x HTTP/1.1\r\nHost: e\r\n\r\nreal"
  let dns = b"e. 60 IN A 1.2.3.4\n"
  let r1 = rqp("<u:51>", "https://e", req, dg(b"fake", "sha256"))
  let r2 = rc("response", "<u:52>", dns, "dns:e", [
    ("Content-Type", "text/dns"),
    ("WARC-Block-Digest", dg(dns, "sha256")),
    ("WARC-Payload-Digest", dg(b"tampered", "sha256")),
  ])
  let p = chk([r1, r2], false, ["PAYLOAD_DIGEST_MISMATCH"])
  assert_eq(cc(p, "PAYLOAD_DIGEST_MISMATCH"), 2)
}

///|
test "negative validate_archive rejects duplicate singletons, illegal segment truncation/origin-id/target-uri mismatch, and malformed refers-to/concurrent-to" {
  let d = rc("resource", "<u:53>", b"hello", "https://e", [
    ("WARC-Payload-Digest", dg(b"hello", "sha256")),
    ("WARC-Payload-Digest", dg(b"tampered", "sha256")),
    ("Content-Length", "5"),
    ("Content-Length", "9999"),
  ])
  let cs = ["DUPLICATE_HEADER", "INVALID_CONTENT_LENGTH"]
  ignore(chk([d], false, cs))
  let sw = b"WARC/1.1\r\nWARC-Type: resource\r\nWARC-Record-ID: <u:54>\r\nWARC-Date: 2026-12-04T12:00:00Z\r\nWARC-Target-URI: https://e\r\nContent-Length: 5\r\nContent-Length: 9999\r\n\r\nhello\r\n\r\n"
  assert_true(@codec.parse_all(sw) is Err(_))
  let s1 = rx("<u:55>", "https://e", b"part1", [
    ("WARC-Segment-Number", "1"),
    ("WARC-Truncated", "length"),
    ("WARC-Payload-Digest", dg(b"WRONG", "sha256")),
  ])
  let ff : F = [("WARC-Segment-Total-Length", "10")]
  let s2 = ctx("<u:56>", "<u:55>", "2", "https://e", b"part2", ff)
  ignore(chk([s1, s2], false, ["INVALID_SEGMENT_TRUNCATION"]))
  let a1 = rx("<u:57>", "https://e", b"aaa", [("WARC-Segment-Number", "1")])
  let ff : F = [("WARC-Truncated", "disconnect")]
  let a2 = ctx("<u:58>", "<u:57>", "2", "https://e", b"bbb", ff)
  let ff : F = [("WARC-Segment-Total-Length", "9")]
  let a3 = ctx("<u:59>", "<u:57>", "3", "https://e", b"ccc", ff)
  ignore(chk([a1, a2, a3], false, ["INVALID_SEGMENT_TRUNCATION"]))
  let bh = s2.header
    .with_field("WARC-Segment-Origin-ID", "<u:57>")
    .with_field("WARC-Target-URI", "https://evil/hijack")
    .with_field("WARC-Segment-Total-Length", "8")
  let bu = @codec.make_record(s2.header.version, bh.fields, s2.payload)
  let br = rc("resource", "<u:60>", b"ok", "https://e", [
    ("WARC-Segment-Origin-ID", "<u:61>"),
    ("WARC-Refers-To", "missing-angle-brackets"),
    ("WARC-Concurrent-To", "also bad"),
  ])
  let cs = [
    "SEGMENT_TARGET_URI_MISMATCH", "INVALID_SEGMENT_ORIGIN_ID", "INVALID_REFERS_TO",
    "INVALID_CONCURRENT_TO",
  ]
  ignore(chk([a1, bu, br], false, cs))
  let gq = b"GET /empty-bad HTTP/1.1\r\nHost: e\r\n\r\n"
  let gr = rqx("<u:62>", "https://e", gq, [("WARC-Concurrent-To", "<u:63>")])
  let gh = b"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n"
  let zpd = dg(b"", "sha256")
  let ge = rpx("<u:63>", "https://e", gh, [("WARC-Payload-Digest", zpd)])
  ignore(chk([gr, ge], false, ["INVALID_HTTP_CHUNKED_BODY"]))
  let bw = rc("   ", "<u:64>", b"", "", [])
  let bwt = rc("bad type", "<u:65>", b"", "", [])
  let p = chk([bw, bwt], false, ["INVALID_WARC_TYPE"])
  assert_eq(cc(p, "INVALID_WARC_TYPE"), 2)
  let ie = rx(" <u:66> ", "https://e", b"abc", [
    ("WARC-Segment-Number", "1"),
    ("WARC-Payload-Digest", "blake2b:cf83e1357eefb8bdf1542850d66d8007"),
  ])
  let cs = ["INCOMPLETE_SEGMENTED_RECORD", "UNSUPPORTED_DIGEST_ALGORITHM"]
  ignore(chk([ie], false, cs))
  let bpd = "sha999:deadbeef"
  let cs2 = rpx("<u:67>", "https://e", gh, [("WARC-Payload-Digest", bpd)])
  ignore(chk([cs2], false, ["INVALID_HTTP_CHUNKED_BODY"]))
  let bh = b"HTTP/1.1 200 OK\r\nContent-Length: 5\r\nContent-Length: 10\r\n\r\nHelloWorld"
  let hpd = dg(b"Hello", "sha256")
  let bc = rpx("<u:68>", "https://e", bh, [("WARC-Payload-Digest", hpd)])
  ignore(chk([bc], false, ["INVALID_HTTP_PAYLOAD"]))
}

///|
test "negative orphan continuation chains fail validation and still enforce §9 segment checks" {
  let o2 = ctx("<u:69>", "<u:70>", "2", "https://e", b"chunk2", [])
  let ff : F = [("WARC-Segment-Total-Length", "20")]
  let o3 = ctx("<u:71>", "<u:70>", "3", "https://e", b"chunk3", ff)
  let cs = ["INCOMPLETE_SEGMENTED_RECORD", "UNRESOLVED_SEGMENT_ORIGIN_ID"]
  ignore(chk([o2, o3], false, cs))
  let b2 = ctx("<u:72>", "<u:73>", "2", "https://e", b"aaaaaa", [
    ("WARC-Segment-Total-Length", "100"),
    ("WARC-Truncated", "length"),
  ])
  let ff : F = [("WARC-Segment-Total-Length", "10")]
  let b2d = ctx("<u:74>", "<u:73>", "2", "https://evil/b", b"bbbbbb", ff)
  let cs = [
    "INCOMPLETE_SEGMENTED_RECORD", "OUT_OF_ORDER_SEGMENT", "INVALID_SEGMENT_TOTAL_LENGTH",
    "INVALID_SEGMENT_TRUNCATION", "SEGMENT_TARGET_URI_MISMATCH", "SEGMENT_TOTAL_LENGTH_MISMATCH",
  ]
  ignore(chk([b2, b2d], false, cs))
  let o3b = ctx("<u:75>", "<u:76>", "3", "https://e", b"333", [])
  let ff : F = [("WARC-Segment-Total-Length", "20")]
  let o2b = ctx("<u:77>", "<u:76>", "2", "https://e", b"222", ff)
  let cs = ["INCOMPLETE_SEGMENTED_RECORD", "OUT_OF_ORDER_SEGMENT"]
  ignore(chk([o3b, o2b], false, cs))
}

///|
test "negative circular revisits, non-payload targets, and conflicting digests fail validate_archive and resolve_revisits" {
  let va = rvl("<u:78>", "https://e", "<u:79>")
  let vb = rvl("<u:79>", "https://e", "<u:78>")
  let p = chk([va, vb], false, ["INVALID_REFERS_TO"])
  assert_eq(cc(p, "INVALID_REFERS_TO"), 2)
  let z = @validate.resolve_revisits([va, vb])
  assert_eq(z.length(), 2)
  for r in z {
    assert_eq(r.match_kind, @validate.Unresolved)
  }
  let w = wi("<u:80>", b"software: test\r\n")
  let q = rq("<u:81>", "https://e", b"GET /np HTTP/1.1\r\nHost: e\r\n\r\n")
  let m = rc("metadata", "<u:82>", b"k: v", "", [])
  let s1 = rx("<u:83>", "https://e", b"abc", [("WARC-Segment-Number", "1")])
  let ff : F = [("WARC-Segment-Total-Length", "6")]
  let c2 = ctx("<u:84>", "<u:83>", "2", "https://e", b"def", ff)
  let np = [w, q, m, s1, c2]
  np.push(rvl("<u:85>", "https://e", "<u:80>"))
  np.push(rvl("<u:86>", "https://e", "<u:81>"))
  np.push(rvl("<u:87>", "https://e", "<u:82>"))
  np.push(rvl("<u:88>", "https://e", "<u:84>"))
  let p = chk(np, false, ["INVALID_REFERS_TO"])
  assert_eq(cc(p, "INVALID_REFERS_TO"), 4)
  let z = @validate.resolve_revisits(np)
  assert_eq(z.length(), 4)
  for r in z {
    assert_eq(r.match_kind, @validate.Unresolved)
  }
  let raw = b"HTTP/1.1 200 OK\r\n\r\nRealBody"
  let rpd = dg(b"RealBody", "sha256")
  let o = rpx("<u:89>", "https://e", raw, [("WARC-Payload-Digest", rpd)])
  let v1 = rv("<u:90>", "https://e", dg(b"FakeBody", "sha256"), "<u:89>")
  let v2 = rv("<u:91>", "https://e", dg(b"FakeBody", "sha1"), "<u:89>")
  let v3 = rv("<u:92>", "https://e", dg(b"RealBody", "sha1"), "<u:89>")
  let p = chk([o, v1, v2, v3], false, ["PAYLOAD_DIGEST_MISMATCH"])
  assert_eq(cc(p, "PAYLOAD_DIGEST_MISMATCH"), 2)
  let z = @validate.resolve_revisits([o, v1, v2, v3])
  assert_eq(z.length(), 3)
  assert_eq(z[0].match_kind, @validate.Unresolved)
  assert_eq(z[1].match_kind, @validate.Unresolved)
  assert_eq(z[2].match_kind, @validate.ByRecordId)
  assert_eq(z[2].target_record_id, Some("<u:89>"))
  let dv = rv("<u:89>", "https://e", dg(b"RealBody", "sha256"), "<u:89>")
  let z = @validate.resolve_revisits([o, dv])
  assert_eq(z.length(), 1)
  assert_eq(z[0].match_kind, @validate.Unresolved)
  let on = rpx("<u:93>", "https://e", raw, [])
  let b1 = rv("<u:94>", "https://e", dg(b"FakeBody", "sha256"), "<u:93>")
  let b2 = rv("<u:95>", "https://e", "sha256:!!!", "<u:93>")
  let mid = rvl("<u:96>", "https://e", "<u:93>")
  let g1 = rv("<u:97>", "https://e", dg(b"RealBody", "sha256"), "<u:93>")
  let g2 = rv("<u:98>", "https://e", dg(b"RealBody", "sha256"), "<u:96>")
  let b3 = rv("<u:99>", "https://e", dg(b"FakeBody", "sha256"), "<u:96>")
  let p = chk([on, mid, b1, b3], false, ["PAYLOAD_DIGEST_MISMATCH"])
  assert_eq(cc(p, "PAYLOAD_DIGEST_MISMATCH"), 2)
  let z = @validate.resolve_revisits([on, mid, b1, b3])
  assert_eq(z.length(), 3)
  assert_eq(z[0].match_kind, @validate.ByRecordId)
  assert_eq(z[1].match_kind, @validate.Unresolved)
  assert_eq(z[2].match_kind, @validate.Unresolved)
  let p = bad1([on, b2], "INVALID_PAYLOAD_DIGEST")
  assert_eq(cc(p, "PAYLOAD_DIGEST_MISMATCH"), 0)
  let z = @validate.resolve_revisits([on, b2])
  assert_eq(z.length(), 1)
  assert_eq(z[0].match_kind, @validate.Unresolved)
  ignore(ok([on, mid, g1, g2]))
  let z = @validate.resolve_revisits([on, mid, g1, g2])
  assert_eq(z.length(), 3)
  assert_eq(z[1].match_kind, @validate.ByRecordId)
  assert_eq(z[1].target_record_id, Some("<u:93>"))
  assert_eq(z[2].match_kind, @validate.ByRecordId)
  assert_eq(z[2].target_record_id, Some("<u:93>"))
  let body = b"ResourceBody"
  let or = rs("<u:100>", "https://e", body)
  let rb = rv("<u:101>", "https://e", dg(b"FakeBody", "sha256"), "<u:100>")
  let rg = rv("<u:102>", "https://e", dg(body, "sha256"), "<u:100>")
  ignore(bad1([or, rb, rg], "PAYLOAD_DIGEST_MISMATCH"))
  let z = @validate.resolve_revisits([or, rb, rg])
  assert_eq(z.length(), 2)
  assert_eq(z[0].match_kind, @validate.Unresolved)
  assert_eq(z[1].match_kind, @validate.ByRecordId)
  assert_eq(z[1].target_record_id, Some("<u:100>"))
  let ot = rpx("<u:103>", "https://e", raw, [("WARC-Truncated", "length")])
  let fd = dg(b"FullUntruncatedBody", "sha256")
  let vt = rv("<u:104>", "https://e", fd, "<u:103>")
  let p = chk([ot, vt], true, [])
  assert_eq(cc(p, "PAYLOAD_DIGEST_MISMATCH"), 0)
  let z = @validate.resolve_revisits([ot, vt])
  assert_eq(z.length(), 1)
  assert_eq(z[0].match_kind, @validate.ByRecordId)
  assert_eq(z[0].target_record_id, Some("<u:103>"))
}

///|
test "negative standalone empty chunked 200 OK warns on matching empty digest, fails on mismatch, while bodiless statuses and terminated chunked 200 pass" {
  let raw = b"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n"
  let r = rp("<u:105>", "https://e", raw, dg(b"", "sha256"))
  let p = chk([r], true, ["INVALID_HTTP_CHUNKED_BODY"])
  assert_eq(p.warning_count, 1)
  let r = rp("<u:106>", "https://e", raw, dg(b"not-empty", "sha256"))
  ignore(chk([r], false, ["INVALID_HTTP_CHUNKED_BODY"]))
  let cr = b"HTTP/1.1 200 Connection Established\r\nTransfer-Encoding: chunked\r\n\r\n"
  let r = rp("<u:107>", "https://e", cr, dg(b"", "sha256"))
  let q = chk([r], true, ["INVALID_HTTP_CHUNKED_BODY"])
  assert_eq(q.warning_count, 1)
  let h200 = b"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n0\r\n\r\n"
  let r1 = rp("<u:108>", "https://e", h200, dg(b"", "sha256"))
  let h100 = b"HTTP/1.1 100 Continue\r\nTransfer-Encoding: chunked\r\n\r\n"
  let r2 = rp("<u:109>", "https://e", h100, dg(b"", "sha256"))
  let h204 = b"HTTP/1.1 204 No Content\r\nTransfer-Encoding: chunked\r\n\r\n"
  let r3 = rp("<u:110>", "https://e", h204, dg(b"", "sha256"))
  ignore(ok([r1, r2, r3]))
}
