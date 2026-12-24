///|
test "validate_archive passes clean multi-record archive with zero errors or warnings" {
  let w = wi("<u:120>", b"software: moon-warc\r\n")
  let gq = b"GET /hello HTTP/1.1\r\nHost: e\r\n\r\n"
  let q = rqx("<u:121>", "https://e", gq, [("WARC-Concurrent-To", "<u:122>")])
  let hp = b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nHello\r\n0\r\n\r\n"
  let p = rpx("<u:122>", "https://e", hp, [])
  let v = rv("<u:123>", "https://e", dg(b"Hello", "sha256"), "<u:122>")
  let ps = @codec.parse_all(@codec.encode_all([w, q, p, v])).unwrap()
  let r = ok(ps)
  assert_eq(r.record_count, 4)
}

///|
test "validate_archive detects tampered block digest and tampered HTTP payload digest" {
  let raw = b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\n\r\nOriginal"
  let r = rp("<u:124>", "https://e", raw, dg(b"Original", "sha256"))
  let raw2 = b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\n\r\nTampered"
  let t = @codec.make_record(r.header.version, r.header.fields, raw2)
  let cs = ["BLOCK_DIGEST_MISMATCH", "PAYLOAD_DIGEST_MISMATCH"]
  ignore(chk([t], false, cs))
}

///|
test "validate_archive flags duplicate IDs, bad date, missing target URI, missing profile, and dangling refs" {
  let r1 = mk(
    [
      ("WARC-Type", "response"),
      ("WARC-Record-ID", "<u:125>"),
      ("WARC-Date", "2025-02-29T00:00:00Z"),
      ("WARC-Concurrent-To", "<u:126>"),
      ("Content-Length", "18"),
    ],
    b"HTTP/1.1 200 OK\r\n\r\n",
  )
  let f : F = [("WARC-Refers-To", "<u:127>")]
  let r2 = rc("revisit", "<u:125>", b"", "https://e", f)
  let cs = [
    "DUPLICATE_RECORD_ID", "INVALID_WARC_DATE", "MISSING_TARGET_URI", "CONTENT_LENGTH_MISMATCH",
    "MISSING_WARC_PROFILE", "UNRESOLVED_CONCURRENT_TO", "UNRESOLVED_REFERS_TO",
  ]
  let p = chk([r1, r2], false, cs)
  assert_eq(p.warning_count, 2)
}

///|
test "resolve_revisits resolves ByRecordId, ByUriAndDigest, and Unresolved" {
  let o = rpx("<u:128>", "https://e", b"HTTP/1.1 200 OK\r\n\r\nPayload", [])
  let a = rv("<u:129>", "https://e", dg(b"Payload", "sha256"), "<u:128>")
  let b = rv("<u:130>", "https://e", dg(b"Payload", "sha256"), "")
  let c = rv("<u:131>", "https://e", dg(b"Missing", "sha256"), "")
  let ps = @codec.parse_all(@codec.encode_all([o, a, b, c])).unwrap()
  let z = @validate.resolve_revisits(ps)
  assert_eq(z.length(), 3)
  assert_eq(z[0].match_kind, @validate.ByRecordId)
  assert_eq(z[0].target_index, Some(0))
  assert_eq(z[0].target_record_id, Some("<u:128>"))
  assert_eq(z[1].match_kind, @validate.ByUriAndDigest)
  assert_eq(z[1].target_index, Some(0))
  assert_eq(z[2].match_kind, @validate.Unresolved)
  assert_eq(z[2].target_index, None)
}

///|
test "validate_archive verifies SHA-1 digests and WARC/1.0 non-HTTP resource records" {
  let p = b"resource-bytes"
  let r = @codec.make_record(
    @header.Warc1_0,
    [
      ("WARC-Type", "resource"),
      ("WARC-Record-ID", "<u:132>"),
      ("WARC-Date", dd),
      ("WARC-Target-URI", "https://e"),
      ("WARC-Block-Digest", dg(p, "sha1")),
      ("WARC-Payload-Digest", dg(p, "sha1")),
      ("Content-Type", "application/octet-stream"),
      ("Content-Length", p.length().to_string()),
    ],
    p,
  )
  let ps = @codec.parse_all(@codec.encode_record(r, auto_digest=false)).unwrap()
  ignore(ok(ps))
}

///|
test "validate_archive rejects WARC-Record-ID and WARC-Segment-Origin-ID with inner whitespace or nested angle brackets" {
  let a = rs("<u:bad space>", "https://e", b"hi")
  let b = ctx("<u:134>", "<<u:135>>", "2", "", b"hi", [])
  let cs = ["INVALID_RECORD_ID", "INVALID_SEGMENT_ORIGIN_ID"]
  ignore(chk([a, b], false, cs))
}

///|
test "validate_archive accepts valid WARC-Payload-Digest on HTTP request, non-HTTP DNS response, 100-Continue, 204/304/HEAD, truncated, Base64/hyphenated, and continuation records" {
  let post = b"POST /api HTTP/1.1\r\nHost: e\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nhello\r\n0\r\n\r\n"
  let r1 = rqp("<u:136>", "https://e", post, dg(b"hello", "sha256"))
  let get = b"GET /empty HTTP/1.1\r\nHost: e\r\n\r\n"
  let b64 = "sha-1:2jmj7l5rSw0yVb/vlWAYkK/YBwk="
  let r2 = rqp("<u:137>", "https://e", get, b64)
  let dns = b"20261204100002\ne.\t300\tIN\tA\t93.184.216.34\n"
  let r3 = rc("response", "<u:138>", dns, "dns:e", [
    ("Content-Type", "text/dns"),
    ("WARC-Block-Digest", dg(dns, "sha256")),
    ("WARC-Payload-Digest", dg(dns, "sha256")),
  ])
  let interim = b"HTTP/1.1 100 Continue\r\n\r\nHTTP/1.1 200 OK\r\nContent-Type: text/plain\r\n\r\nfinal-body"
  let r4 = rp("<u:139>", "https://e", interim, dg(b"final-body", "sha256"))
  let r304 = b"HTTP/1.1 304 Not Modified\r\nTransfer-Encoding: chunked\r\n\r\n"
  let b64s = "sha-256:47DEQpj8HBSa+/TImW+5JCeuQeRkm5NMpJWZG3hSuFU="
  let r5 = rp("<u:140>", "https://e", r304, b64s)
  let hq = b"HEAD /item HTTP/1.1\r\nHost: e\r\n\r\n"
  let f1 : F = [("WARC-Concurrent-To", "<u:142>")]
  f1.push(("WARC-Block-Digest", dg(hq, "sha256")))
  let r6 = rqx("<u:141>", "https://e", hq, f1)
  let hr = b"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n"
  let f2 : F = [("WARC-Concurrent-To", "<u:141>")]
  f2.push(("WARC-Block-Digest", dg(hr, "sha256")))
  f2.push(("WARC-Payload-Digest", dg(b"", "sha256")))
  let r7 = rpx("<u:142>", "https://e", hr, f2)
  let tr = b"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n20\r\npartial-chunk-cut-off"
  let f3 : F = [("WARC-Truncated", "length")]
  f3.push(("WARC-Block-Digest", dg(tr, "sha256")))
  f3.push(("WARC-Payload-Digest", dg(b"full-untruncated-payload", "sha256")))
  let r8 = rpx("<u:143>", "https://e", tr, f3)
  let s1 = b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\n\r\nHello "
  let s2 = b"World!"
  let fd = dg(b"Hello World!", "sha256")
  let f4 : F = [("WARC-Segment-Number", "1")]
  f4.push(("WARC-Payload-Digest", fd))
  f4.push(("WARC-Block-Digest", dg(s1, "sha256")))
  let r9 = rpx("<u:144>", "https://e", s1, f4)
  let tl = (s1.length() + s2.length()).to_string()
  let f5 : F = [("WARC-Segment-Total-Length", tl)]
  f5.push(("WARC-Payload-Digest", fd))
  f5.push(("WARC-Block-Digest", dg(s2, "sha256")))
  let r10 = ctx("<u:145>", "<u:144>", "2", "https://e", s2, f5)
  ignore(ok([r1, r2, r3, r4, r5, r6, r7, r8, r9, r10]))
}

///|
test "validate_archive handles bodiless 204 and CONNECT 2xx chunked responses, segmented revisit, WARC/1.0 fractional warning, and canonical resolve_revisits" {
  let b204 = b"HTTP/1.1 204 No Content\r\nTransfer-Encoding: chunked\r\n\r\n"
  let r1 = rp("<u:146>", "https://e", b204, dg(b"", "sha256"))
  let re = @codec.parse_all(@codec.encode_record(r1)).unwrap()
  assert_eq(re[0].header.payload_digest(), Some(dg(b"", "sha256")))
  let cq = b"CONNECT e:443 HTTP/1.1\r\nHost: e:443\r\n\r\n"
  let r2 = rqx("<u:147>", "https://e", cq, [("WARC-Concurrent-To", "<u:148>")])
  let cr = b"HTTP/1.1 200 Connection Established\r\nTransfer-Encoding: chunked\r\n\r\n"
  let r3 = rp("<u:148>", "https://e", cr, dg(b"", "sha256"))
  let r4 = rc("revisit", "<u:149>", b"HTTP/1.1 200 OK\r\n", "https://e", [
    ("WARC-Profile", ip),
    ("WARC-Payload-Digest", dg(b"original-body", "sha256")),
    ("Content-Type", "application/http; msgtype=response"),
    ("WARC-Segment-Number", "1"),
  ])
  let ff : F = [("WARC-Segment-Total-Length", "19")]
  let r5 = ctx("<u:150>", "<u:149>", "2", "https://e", b"\r\n", ff)
  ignore(ok([r1, r2, r3, r4, r5]))
  let wf : F = [
    ("WARC-Type", "warcinfo"),
    ("WARC-Record-ID", "<u:151>"),
    ("WARC-Date", "2026-12-04T12:10:03.123Z"),
    ("Content-Length", "2"),
  ]
  let w10 = @codec.make_record(@header.Warc1_0, wf, b"ok")
  let p = @validate.validate_archive([w10])
  assert_true(p.is_valid())
  assert_true(
    p.diagnostics.iter().any(fn(d) { d.code == "WARC10_FRACTIONAL_DATE" }),
  )
  let ff : F = [
    ("WARC-Payload-Digest", "sha1:3I42H3S6NNFQ2MSVX7XZKYAYSCX5QBYJ"),
  ]
  let o = rc(
    "response", "<u:152>", b"HTTP/1.1 200 OK\r\n\r\n", "<https://e>", ff,
  )
  let ff : F = [("WARC-Refers-To-Target-URI", "https://e")]
  let b64 = rvx(
    "<u:153>", "https://e", "sha-1:2jmj7l5rSw0yVb/vlWAYkK/YBwk=", ff,
  )
  let ca = rvl("<u:154>", "https://e", "<u:155>")
  let cb = rvl("<u:155>", "https://e", "<u:154>")
  let rq = rvl("<u:86>", "https://e", "<u:147>")
  let z = @validate.resolve_revisits([o, r2, b64, ca, cb, rq])
  assert_eq(z.length(), 4)
  assert_eq(z[0].match_kind, @validate.ByUriAndDigest)
  assert_eq(z[0].target_record_id, Some("<u:152>"))
  assert_eq(z[1].match_kind, @validate.Unresolved)
  assert_eq(z[2].match_kind, @validate.Unresolved)
  assert_eq(z[3].match_kind, @validate.Unresolved)
}

///|
test "resolve_revisits and validate_archive handle RFC 3986 URI equivalence, Content-Length truncation, and SHA-512/MD5 digests" {
  let op = b"RFC 3986 normalized payload"
  let o = rx("<u:156>", "https://e/docs/index.html?k=~1", op, [
    ("WARC-Block-Digest", dg(op, "sha512")),
    ("WARC-Payload-Digest", dg(op, "sha512")),
  ])
  let eqpd = "sha-512:" + @digest.hex_encode(@digest.sha512(op))
  let eq = rvx(
    "<u:157>",
    "HTTPS://E:443/docs/./sub/../index.html?k=%7e1",
    eqpd,
    [],
  )
  let ds = rvx("<u:158>", "http://e/docs/index.html?k=~1", dg(op, "sha512"), [])
  let z = @validate.resolve_revisits([o, eq, ds])
  assert_eq(z.length(), 2)
  assert_eq(z[0].match_kind, @validate.ByUriAndDigest)
  assert_eq(z[0].target_record_id, Some("<u:156>"))
  assert_eq(z[1].match_kind, @validate.Unresolved)
  let s1 = b"hello "
  let s2 = b"segments"
  let full = b"hello segments"
  let r1 = rx("<u:159>", "HTTP://E:80/a/b/../c", s1, [
    ("WARC-Segment-Number", "1"),
    ("WARC-Block-Digest", dg(s1, "md5")),
    ("WARC-Payload-Digest", dg(full, "sha512")),
  ])
  let r2 = ctx("<u:160>", "<u:159>", "2", "http://e/a/c", s2, [
    ("WARC-Segment-Total-Length", full.length().to_string()),
    ("WARC-Block-Digest", dg(s2, "sha384")),
    ("WARC-Payload-Digest", dg(full, "sha512")),
  ])
  let cl = b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 5\r\n\r\nHelloEXTRA"
  let r3 = rp("<u:161>", "https://e", cl, dg(b"Hello", "sha256"))
  ignore(ok([o, r1, r2, r3]))
}

///|
test "validate_archive accepts Common Crawl request-targeted revisit with original capture hints" {
  let q = rq("<u:162>", "http://e", b"GET / HTTP/1.1\r\nHost: e\r\n\r\n")
  let rp = b"HTTP/1.1 304 Not Modified\r\nContent-Length: 0\r\n\r\n"
  let f : F = [
    ("Content-Type", "message/http"),
    ("WARC-Profile", sp),
    ("WARC-Refers-To", "<u:162>"),
    ("WARC-Refers-To-Target-URI", "http://e"),
    ("WARC-Refers-To-Date", "2025-08-11T20:09:54Z"),
    ("WARC-Block-Digest", dg(rp, "sha1")),
  ]
  let r = rc("revisit", "<u:163>", rp, "http://e", f)
  ignore(ok([q, r]))
  let z = @validate.resolve_revisits([q, r])
  assert_eq(z.length(), 1)
  assert_eq(z[0].match_kind, @validate.Unresolved)
  let r2 = rc("revisit", "<u:164>", rp, "http://e", [
    ("Content-Type", "message/http"),
    ("WARC-Profile", sp),
    ("WARC-Refers-To", "<u:162>"),
    ("WARC-Block-Digest", dg(rp, "sha1")),
  ])
  ignore(chk([q, r2], false, ["INVALID_REFERS_TO"]))
}

///|
test "validate_archive verifies revisit payload digest by URI without WARC-Refers-To" {
  let raw = b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\n\r\nhello"
  let o = rp("<u:165>", "https://e", raw, dg(b"hello", "sha256"))
  let rb = rvx("<u:166>", "https://e", dg(b"bogus", "sha256"), [])
  let p = chk([rb], true, ["UNRESOLVED_REVISIT"])
  assert_eq(p.warning_count, 1)
  let p = chk([o, rb], true, ["UNRESOLVED_REVISIT"])
  assert_eq(p.warning_count, 1)
  let ff : F = [("WARC-Refers-To-Target-URI", "https://e")]
  let rr = rvx("<u:167>", "https://e", dg(b"bogus", "sha256"), ff)
  let p = chk([o, rr], true, ["UNRESOLVED_REVISIT"])
  assert_eq(p.warning_count, 1)
  let rg = rvx("<u:168>", "https://e", dg(b"hello", "sha256"), [])
  ignore(ok([o, rg]))
  let rd = rvx("<u:169>", "https://e", dg(b"bogus", "sha256"), [
    ("WARC-Refers-To-Target-URI", "https://e"),
    ("WARC-Refers-To-Date", dd),
  ])
  ignore(chk([o, rd], false, ["PAYLOAD_DIGEST_MISMATCH"]))
}

///|
test "validate_archive accepts cross-file conversion WARC-Refers-To without warning" {
  let ff : F = [("Content-Type", "text/plain"), ("WARC-Refers-To", "<u:171>")]
  let c = rc("conversion", "<u:170>", b"Extracted text", "https://e", ff)
  ignore(ok([c]))
  let b = rc("conversion", "<u:172>", b"Extracted text", "https://e", [
    ("Content-Type", "text/plain"),
    ("WARC-Refers-To", "urn:uuid:not-angle-wrapped"),
  ])
  ignore(chk([b], false, ["INVALID_REFERS_TO"]))
}
