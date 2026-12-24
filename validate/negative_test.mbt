///|
fn neg_has_code(report : @validate.ValidationReport, code : String) -> Bool {
  for d in report.diagnostics {
    if d.code == code {
      return true
    }
  }
  false
}

///|
fn neg_count_code(report : @validate.ValidationReport, code : String) -> Int32 {
  let mut count = 0
  for d in report.diagnostics {
    if d.code == code {
      count = count + 1
    }
  }
  count
}

///|
test "negative bad WARC version rejected by header parser and codec" {
  assert_true(@header.WarcVersion::parse("WARC/1.2") is Err(_))
  assert_true(@header.WarcVersion::parse("WARC/0.9") is Err(_))
  assert_true(@header.WarcVersion::parse("WARC/2.0") is Err(_))
  let bad_wire = b"WARC/1.2\r\nWARC-Type: warcinfo\r\nWARC-Record-ID: <urn:uuid:v1>\r\nWARC-Date: 2026-11-25T00:00:00Z\r\nContent-Length: 0\r\n\r\n\r\n\r\n"
  assert_true(
    @codec.parse_all(bad_wire)
    is Err(@codec.HeaderError(@header.InvalidVersion(_))),
  )
}

///|
test "negative malformed WARC header lines rejected by codec" {
  let no_colon = b"WARC/1.1\r\nBadHeaderWithoutColon\r\nContent-Length: 0\r\n\r\n\r\n\r\n"
  assert_true(
    @codec.parse_all(no_colon)
    is Err(@codec.HeaderError(@header.InvalidHeaderLine(_))),
  )
  let empty_name = b"WARC/1.1\r\n: missing-name\r\nContent-Length: 0\r\n\r\n\r\n\r\n"
  assert_true(
    @codec.parse_all(empty_name)
    is Err(@codec.HeaderError(@header.InvalidHeaderLine(_))),
  )
  let leading_fold = b"WARC/1.1\r\n  orphan-fold\r\nContent-Length: 0\r\n\r\n\r\n\r\n"
  assert_true(
    @codec.parse_all(leading_fold)
    is Err(@codec.HeaderError(@header.InvalidHeaderLine(_))),
  )
}

///|
test "negative Content-Length negative values rejected by codec and validator" {
  let neg_wire = b"WARC/1.1\r\nWARC-Type: warcinfo\r\nWARC-Record-ID: <urn:uuid:neg-cl>\r\nWARC-Date: 2026-11-25T00:00:00Z\r\nContent-Length: -1\r\n\r\n\r\n\r\n"
  assert_true(
    @codec.parse_all(neg_wire)
    is Err(@codec.HeaderError(@header.InvalidContentLength(_))),
  )
  let rec = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "warcinfo"),
      ("WARC-Record-ID", "<urn:uuid:neg-cl>"),
      ("WARC-Date", "2026-11-25T00:00:00Z"),
      ("Content-Length", "-42"),
    ],
    b"",
  )
  let report = @validate.validate_archive([rec])
  assert_false(report.is_valid())
  assert_true(neg_has_code(report, "INVALID_CONTENT_LENGTH"))
}

///|
test "negative Content-Length overflow, non-numeric, empty, and missing rejected" {
  for
    bad_cl in [
      "9223372036854775808", "99999999999999999999", "12abc", "", "12.5",
    ] {
    let hdr = @header.WarcHeader::new(@header.Warc1_1, [
      ("WARC-Type", "warcinfo"),
      ("WARC-Record-ID", "<urn:uuid:cl-err>"),
      ("WARC-Date", "2026-11-25T00:00:00Z"),
      ("Content-Length", bad_cl),
    ])
    assert_true(
      hdr.parse_content_length() is Err(@header.InvalidContentLength(_)),
    )
  }
  let missing_hdr = @header.WarcHeader::new(@header.Warc1_1, [
    ("WARC-Type", "warcinfo"),
    ("WARC-Record-ID", "<urn:uuid:cl-miss>"),
    ("WARC-Date", "2026-11-25T00:00:00Z"),
  ])
  assert_true(
    missing_hdr.parse_content_length()
    is Err(@header.MissingRequiredHeader("Content-Length")),
  )
  let report = @validate.validate_archive([
    @codec.make_record(@header.Warc1_1, missing_hdr.fields, b""),
  ])
  assert_false(report.is_valid())
  assert_true(neg_has_code(report, "INVALID_CONTENT_LENGTH"))
}

///|
test "negative Content-Length mismatch flagged by validate_archive" {
  let rec = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "resource"),
      ("WARC-Record-ID", "<urn:uuid:cl-mismatch>"),
      ("WARC-Date", "2026-11-25T00:00:00Z"),
      ("WARC-Target-URI", "https://example.org/a"),
      ("Content-Length", "10"),
    ],
    b"12345",
  )
  let report = @validate.validate_archive([rec])
  assert_false(report.is_valid())
  assert_true(neg_has_code(report, "CONTENT_LENGTH_MISMATCH"))
}

///|
test "negative truncated WARC payload rejected with UnexpectedEof" {
  let rec = @codec.build_resource(
    record_id="<urn:uuid:trunc-pay>",
    date="2026-11-25T00:00:00Z",
    target_uri="https://example.org/t",
    content_type="text/plain",
    b"0123456789abcdef",
  )
  let wire = @codec.encode_record(rec)
  assert_true(
    @codec.parse_all(wire[0:wire.length() - 5]) is Err(@codec.UnexpectedEof(_)),
  )
  assert_true(
    @codec.parse_all(wire[0:wire.length() - 10]) is Err(@codec.UnexpectedEof(_)),
  )
}

///|
test "negative bad trailing record separator rejected" {
  let rec = @codec.build_warcinfo(
    record_id="<urn:uuid:bad-sep>",
    date="2026-11-25T00:00:00Z",
    b"software: moon-warc\r\n",
  )
  let wire = @codec.encode_record(rec)
  let prefix = wire[0:wire.length() - 4].to_owned()
  assert_true(
    @codec.parse_all(prefix + b"\r\n\n\n")
    is Err(@codec.InvalidTrailingSeparator(_)),
  )
  assert_true(
    @codec.parse_all(prefix + b"\n\n\r\n")
    is Err(@codec.InvalidTrailingSeparator(_)),
  )
  assert_true(
    @codec.parse_all(prefix + b"\r\n\rX")
    is Err(@codec.InvalidTrailingSeparator(_)),
  )
  assert_true(
    @codec.parse_all(prefix + b"\r\n") is Err(@codec.UnexpectedEof(_)),
  )
}

///|
test "negative incomplete header missing CRLFCRLF terminator rejected" {
  let partial_hdr = b"WARC/1.1\r\nWARC-Type: warcinfo\r\nWARC-Record-ID: <urn:uuid:h1>\r\nContent-Length: 0\r\n"
  assert_true(@codec.parse_all(partial_hdr) is Err(@codec.UnexpectedEof(_)))
}

///|
test "negative tampered SHA-256 WARC-Block-Digest detected" {
  let rec = @codec.build_resource(
    record_id="<urn:uuid:tamper-bd-256>",
    date="2026-11-25T00:00:00Z",
    target_uri="https://example.org/bd",
    content_type="application/octet-stream",
    b"authentic-block-bytes",
  )
  let wire = @codec.encode_record(rec)
  let parsed = match @codec.parse_all(wire) {
    Ok(p) => p
    Err(_) => fail("parse failed")
  }
  let tampered : @codec.WarcRecord = {
    header: parsed[0].header,
    payload: b"tampered!-block-bytes",
    offset: 0L,
    record_length: parsed[0].record_length,
  }
  let report = @validate.validate_archive([tampered])
  assert_false(report.is_valid())
  assert_true(neg_has_code(report, "BLOCK_DIGEST_MISMATCH"))
}

///|
test "negative tampered SHA-1 WARC-Block-Digest detected" {
  let payload = b"sha1-block-data"
  let bad_sha1 = "sha1:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"
  let rec = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "resource"),
      ("WARC-Record-ID", "<urn:uuid:tamper-bd-1>"),
      ("WARC-Date", "2026-11-25T00:00:00Z"),
      ("WARC-Target-URI", "https://example.org/bd1"),
      ("WARC-Block-Digest", bad_sha1),
      ("Content-Length", payload.length().to_string()),
    ],
    payload,
  )
  let report = @validate.validate_archive([rec])
  assert_false(report.is_valid())
  assert_true(neg_has_code(report, "BLOCK_DIGEST_MISMATCH"))
}

///|
test "negative malformed WARC-Block-Digest flagged as Error while valid unsupported algorithms warn" {
  for bad_bd in ["sha256:SHORT", "nocolon", "bad algo:1234", "md5:bad space"] {
    let rec = @codec.make_record(
      @header.Warc1_1,
      [
        ("WARC-Type", "warcinfo"),
        ("WARC-Record-ID", "<urn:uuid:bad-bd>"),
        ("WARC-Date", "2026-11-25T00:00:00Z"),
        ("WARC-Block-Digest", bad_bd),
        ("Content-Length", "2"),
      ],
      b"hi",
    )
    let report = @validate.validate_archive([rec])
    assert_false(report.is_valid())
    assert_true(neg_has_code(report, "INVALID_BLOCK_DIGEST"))
  }
  // Built-in md5, sha384, and sha512 are cryptographically verified (valid passes cleanly; tampered fails)
  for
    valid_dig in [
      @digest.format_warc_digest_md5(b"hi"),
      @digest.format_warc_digest_sha384(b"hi"),
      @digest.format_warc_digest_sha512(b"hi"),
    ] {
    let rec = @codec.make_record(
      @header.Warc1_1,
      [
        ("WARC-Type", "resource"),
        ("WARC-Record-ID", "<urn:uuid:builtin-algo-ok>"),
        ("WARC-Date", "2026-12-04T10:00:00Z"),
        ("WARC-Target-URI", "https://example.org/a"),
        ("WARC-Block-Digest", valid_dig),
        ("WARC-Payload-Digest", valid_dig),
        ("Content-Length", "2"),
      ],
      b"hi",
    )
    let report = @validate.validate_archive([rec])
    assert_true(report.is_valid())
    assert_eq(report.error_count, 0)
    assert_eq(report.warning_count, 0)
  }
  for
    tampered_dig in [
      "md5:d41d8cd98f00b204e9800998ecf8427e", "sha384:38b060a751ac96384cd9327eb1b1e36a21fdb71114be07434c0cc7bf63f6e1da274edebfe76f65fbd51ad2f14898b95b",
      "sha512:cf83e1357eefb8bdf1542850d66d8007d620e4050b5715dc83f4a921d36ce9ce47d0d13c5d85f2b0ff8318d2877eec2f63b931bd47417a81a538327af927da3e",
    ] {
    let rec = @codec.make_record(
      @header.Warc1_1,
      [
        ("WARC-Type", "resource"),
        ("WARC-Record-ID", "<urn:uuid:builtin-algo-bad>"),
        ("WARC-Date", "2026-12-04T10:00:00Z"),
        ("WARC-Target-URI", "https://example.org/a"),
        ("WARC-Block-Digest", tampered_dig),
        ("WARC-Payload-Digest", tampered_dig),
        ("Content-Length", "2"),
      ],
      b"hi",
    )
    let report = @validate.validate_archive([rec])
    assert_false(report.is_valid())
    assert_true(neg_has_code(report, "BLOCK_DIGEST_MISMATCH"))
    assert_true(neg_has_code(report, "PAYLOAD_DIGEST_MISMATCH"))
  }
  // ISO 28500 §5.9 permits extension digest algorithms; valid unknown syntax warns without false Error
  for
    other_bd in [
      "blake2b:d41d8cd98f00b204e9800998ecf8427e", "sha999:cf83e1357eefb8bdf1542850d66d8007",
    ] {
    let rec = @codec.make_record(
      @header.Warc1_1,
      [
        ("WARC-Type", "resource"),
        ("WARC-Record-ID", "<urn:uuid:other-algo-ok>"),
        ("WARC-Date", "2026-12-04T10:00:00Z"),
        ("WARC-Target-URI", "https://example.org/a"),
        ("WARC-Block-Digest", other_bd),
        ("WARC-Payload-Digest", other_bd),
        ("Content-Length", "2"),
      ],
      b"hi",
    )
    let report = @validate.validate_archive([rec])
    assert_true(report.is_valid())
    assert_eq(report.error_count, 0)
    assert_true(neg_has_code(report, "UNSUPPORTED_DIGEST_ALGORITHM"))
  }
}

///|
test "negative tampered WARC-Payload-Digest on non-chunked HTTP response" {
  let http_raw = b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\n\r\nreal body"
  let rec = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "response"),
      ("WARC-Record-ID", "<urn:uuid:bad-pd-raw>"),
      ("WARC-Date", "2026-11-25T00:00:00Z"),
      ("WARC-Target-URI", "https://example.org/raw-resp"),
      ("WARC-Block-Digest", @digest.format_warc_digest_sha256(http_raw)),
      (
        "WARC-Payload-Digest",
        @digest.format_warc_digest_sha256(b"different body"),
      ),
      ("Content-Length", http_raw.length().to_string()),
    ],
    http_raw,
  )
  let report = @validate.validate_archive([rec])
  assert_false(report.is_valid())
  assert_false(neg_has_code(report, "BLOCK_DIGEST_MISMATCH"))
  assert_true(neg_has_code(report, "PAYLOAD_DIGEST_MISMATCH"))
}

///|
test "negative tampered WARC-Payload-Digest on chunked HTTP response" {
  let chunked_http = b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nHello\r\n7\r\n, World\r\n0\r\n\r\n"
  let rec = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "response"),
      ("WARC-Record-ID", "<urn:uuid:bad-pd-chunked>"),
      ("WARC-Date", "2026-11-25T00:00:00Z"),
      ("WARC-Target-URI", "https://example.org/chunked"),
      ("WARC-Block-Digest", @digest.format_warc_digest_sha256(chunked_http)),
      (
        "WARC-Payload-Digest",
        @digest.format_warc_digest_sha256(b"Hello, Tampered"),
      ),
      ("Content-Length", chunked_http.length().to_string()),
    ],
    chunked_http,
  )
  let report = @validate.validate_archive([rec])
  assert_false(report.is_valid())
  assert_false(neg_has_code(report, "BLOCK_DIGEST_MISMATCH"))
  assert_true(neg_has_code(report, "PAYLOAD_DIGEST_MISMATCH"))
}

///|
test "negative tampered SHA-1 WARC-Payload-Digest on chunked HTTP response" {
  let chunked_http = b"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n4\r\nABCD\r\n0\r\n\r\n"
  let rec = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "response"),
      ("WARC-Record-ID", "<urn:uuid:bad-pd-chunked-sha1>"),
      ("WARC-Date", "2026-11-25T00:00:00Z"),
      ("WARC-Target-URI", "https://example.org/chunked-sha1"),
      ("WARC-Block-Digest", @digest.format_warc_digest_sha1(chunked_http)),
      ("WARC-Payload-Digest", @digest.format_warc_digest_sha1(b"WXYZ")),
      ("Content-Length", chunked_http.length().to_string()),
    ],
    chunked_http,
  )
  let report = @validate.validate_archive([rec])
  assert_false(report.is_valid())
  assert_false(neg_has_code(report, "BLOCK_DIGEST_MISMATCH"))
  assert_true(neg_has_code(report, "PAYLOAD_DIGEST_MISMATCH"))
}

///|
test "negative invalid HTTP payload in response triggers INVALID_HTTP_PAYLOAD" {
  let bad_http = b"NOT AN HTTP RESPONSE"
  let rec = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "response"),
      ("WARC-Record-ID", "<urn:uuid:bad-http>"),
      ("WARC-Date", "2026-11-25T00:00:00Z"),
      ("WARC-Target-URI", "https://example.org/bad-http"),
      ("WARC-Payload-Digest", @digest.format_warc_digest_sha256(bad_http)),
      ("Content-Length", bad_http.length().to_string()),
    ],
    bad_http,
  )
  let report = @validate.validate_archive([rec])
  assert_false(report.is_valid())
  assert_true(neg_has_code(report, "INVALID_HTTP_PAYLOAD"))
}

///|
test "negative malformed chunked hex sizes rejected by http_payload and validator" {
  assert_true(
    @http_payload.decode_chunked(b"ZZ\r\nab\r\n0\r\n\r\n")
    is Err(@http_payload.InvalidChunkSize(_)),
  )
  assert_true(
    @http_payload.decode_chunked(b"-5\r\nhello\r\n0\r\n\r\n")
    is Err(@http_payload.InvalidChunkSize(_)),
  )
  assert_true(
    @http_payload.decode_chunked(b"\r\nab\r\n0\r\n\r\n")
    is Err(@http_payload.InvalidChunkSize(_)),
  )
  assert_true(
    @http_payload.decode_chunked(b"ffffffff\r\nab\r\n0\r\n\r\n")
    is Err(@http_payload.InvalidChunkSize(_)),
  )
  let bad_chunk_http = b"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\nG1\r\nhello\r\n0\r\n\r\n"
  let rec = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "response"),
      ("WARC-Record-ID", "<urn:uuid:bad-chunk-hex>"),
      ("WARC-Date", "2026-11-25T00:00:00Z"),
      ("WARC-Target-URI", "https://example.org/bad-chunk"),
      ("WARC-Payload-Digest", @digest.format_warc_digest_sha256(b"hello")),
      ("Content-Length", bad_chunk_http.length().to_string()),
    ],
    bad_chunk_http,
  )
  let report = @validate.validate_archive([rec])
  assert_false(report.is_valid())
  assert_true(neg_has_code(report, "INVALID_HTTP_CHUNKED_BODY"))
}

///|
test "negative truncated chunk body and missing chunk CRLF flagged by validator" {
  let missing_crlf_http = b"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nHelloXX0\r\n\r\n"
  let r1 = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "response"),
      ("WARC-Record-ID", "<urn:uuid:chunk-no-crlf>"),
      ("WARC-Date", "2026-11-25T00:00:00Z"),
      ("WARC-Target-URI", "https://example.org/c1"),
      ("WARC-Payload-Digest", @digest.format_warc_digest_sha256(b"Hello")),
      ("Content-Length", missing_crlf_http.length().to_string()),
    ],
    missing_crlf_http,
  )
  let trunc_http = b"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nHel"
  let r2 = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "response"),
      ("WARC-Record-ID", "<urn:uuid:chunk-trunc>"),
      ("WARC-Date", "2026-11-25T00:00:00Z"),
      ("WARC-Target-URI", "https://example.org/c2"),
      ("WARC-Payload-Digest", @digest.format_warc_digest_sha256(b"Hello")),
      ("Content-Length", trunc_http.length().to_string()),
    ],
    trunc_http,
  )
  let report = @validate.validate_archive([r1, r2])
  assert_false(report.is_valid())
  assert_eq(neg_count_code(report, "INVALID_HTTP_CHUNKED_BODY"), 2)
}

///|
test "negative invalid leap-day 2025-02-29T00:00:00Z and century 1900-02-29 rejected" {
  assert_true(
    @header.WarcDate::parse("2025-02-29T00:00:00Z")
    is Err(@header.InvalidDate(_)),
  )
  assert_true(
    @header.WarcDate::parse("1900-02-29T00:00:00Z")
    is Err(@header.InvalidDate(_)),
  )
  assert_true(@header.WarcDate::parse("2000-02-29T23:59:59Z") is Ok(_))
  let rec = @codec.build_warcinfo(
    record_id="<urn:uuid:bad-leap>",
    date="2025-02-29T00:00:00Z",
    b"test: leap\r\n",
  )
  let report = @validate.validate_archive([rec])
  assert_false(report.is_valid())
  assert_true(neg_has_code(report, "INVALID_WARC_DATE"))
}

///|
test "negative out-of-range and non-UTC WARC-Date formats rejected" {
  for
    bad_date in [
      "2026-00-01T00:00:00Z", "2026-13-01T00:00:00Z", "2026-04-31T00:00:00Z", "2026-11-25T24:00:00Z",
      "2026-11-25T00:60:00Z", "2026-11-25T00:00:60Z", "2026-11-25T00:00:00+00:00",
      "2026-11-25 00:00:00Z", "2026-11-25T00:00:00.Z",
    ] {
    assert_true(
      @header.WarcDate::parse(bad_date) is Err(@header.InvalidDate(_)),
    )
  }
}

///|
test "negative duplicate WARC-Record-ID summarized once per duplicated ID" {
  let r1 = @codec.build_warcinfo(
    record_id="<urn:uuid:dup-id>",
    date="2026-11-25T10:00:00Z",
    b"a: 1\r\n",
  )
  let r2 = @codec.build_resource(
    record_id="<urn:uuid:dup-id>",
    date="2026-11-25T10:00:01Z",
    target_uri="https://example.org/1",
    content_type="text/plain",
    b"one",
  )
  let r3 = @codec.build_resource(
    record_id="<urn:uuid:dup-id>",
    date="2026-11-25T10:00:02Z",
    target_uri="https://example.org/2",
    content_type="text/plain",
    b"two",
  )
  let report = @validate.validate_archive([r1, r2, r3])
  assert_false(report.is_valid())
  assert_eq(neg_count_code(report, "DUPLICATE_RECORD_ID"), 1)
  let mut summary = ""
  for d in report.diagnostics {
    if d.code == "DUPLICATE_RECORD_ID" {
      summary = d.message
    }
  }
  assert_true(summary.contains("3 times"))
  assert_true(summary.contains("#0"))
  assert_true(summary.contains("#1"))
  assert_true(summary.contains("#2"))
}

///|
test "negative missing or malformed WARC-Record-ID and missing WARC-Type/Date" {
  let r_missing = @codec.make_record(
    @header.Warc1_1,
    [("Content-Length", "0")],
    b"",
  )
  let r_bad_id = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "warcinfo"),
      ("WARC-Record-ID", "urn:uuid:no-brackets"),
      ("WARC-Date", "2026-11-25T10:00:00Z"),
      ("Content-Length", "0"),
    ],
    b"",
  )
  let r_empty_brackets = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "warcinfo"),
      ("WARC-Record-ID", "<>"),
      ("WARC-Date", "2026-11-25T10:00:00Z"),
      ("Content-Length", "0"),
    ],
    b"",
  )
  let report = @validate.validate_archive([
    r_missing, r_bad_id, r_empty_brackets,
  ])
  assert_false(report.is_valid())
  assert_true(neg_has_code(report, "MISSING_WARC_TYPE"))
  assert_true(neg_has_code(report, "MISSING_RECORD_ID"))
  assert_true(neg_has_code(report, "MISSING_WARC_DATE"))
  assert_eq(neg_count_code(report, "INVALID_RECORD_ID"), 2)
}

///|
test "negative missing or blank WARC-Target-URI flagged across URI-bearing types" {
  let recs : Array[@codec.WarcRecord] = []
  for wt in ["response", "request", "resource", "revisit", "conversion"] {
    let fields : Array[(String, String)] = [
      ("WARC-Type", wt),
      ("WARC-Record-ID", "<urn:uuid:no-uri-\{wt}>"),
      ("WARC-Date", "2026-11-25T10:00:00Z"),
      ("Content-Length", "0"),
    ]
    if wt == "revisit" {
      fields.push(
        (
          "WARC-Profile", "http://netpreserve.org/warc/1.1/revisit/identical-payload-digest",
        ),
      )
    }
    recs.push(@codec.make_record(@header.Warc1_1, fields, b""))
  }
  recs.push(
    @codec.make_record(
      @header.Warc1_1,
      [
        ("WARC-Type", "resource"),
        ("WARC-Record-ID", "<urn:uuid:blank-uri>"),
        ("WARC-Date", "2026-11-25T10:00:00Z"),
        ("WARC-Target-URI", "   "),
        ("Content-Length", "0"),
      ],
      b"",
    ),
  )
  let report = @validate.validate_archive(recs)
  assert_false(report.is_valid())
  assert_eq(neg_count_code(report, "MISSING_TARGET_URI"), 6)
}

///|
test "negative missing, blank WARC-Profile and invalid Payload-Digest on revisit" {
  let r_no_profile = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "revisit"),
      ("WARC-Record-ID", "<urn:uuid:rev-no-prof>"),
      ("WARC-Date", "2026-11-25T10:00:00Z"),
      ("WARC-Target-URI", "https://example.org/rev"),
      ("Content-Length", "0"),
    ],
    b"",
  )
  let r_blank_profile = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "revisit"),
      ("WARC-Record-ID", "<urn:uuid:rev-blank-prof>"),
      ("WARC-Date", "2026-11-25T10:00:01Z"),
      ("WARC-Target-URI", "https://example.org/rev"),
      ("WARC-Profile", "   "),
      ("WARC-Payload-Digest", "sha256:BAD"),
      ("Content-Length", "0"),
    ],
    b"",
  )
  let report = @validate.validate_archive([r_no_profile, r_blank_profile])
  assert_false(report.is_valid())
  assert_eq(neg_count_code(report, "MISSING_WARC_PROFILE"), 2)
  assert_true(neg_has_code(report, "INVALID_PAYLOAD_DIGEST"))
}

///|
test "negative self-referential revisit fails validation and does not self-resolve while dangling refs warn only" {
  let self_rev = @codec.build_revisit(
    record_id="<urn:uuid:self-rev>",
    date="2026-11-25T10:00:00Z",
    target_uri="https://example.org/self",
    profile="http://netpreserve.org/warc/1.1/revisit/identical-payload-digest",
    payload_digest=@digest.format_warc_digest_sha256(b"absent"),
    refers_to="<urn:uuid:self-rev>",
  )
  let dangling_req = @codec.build_request(
    record_id="<urn:uuid:req-warn>",
    date="2026-11-25T10:00:01Z",
    target_uri="https://example.org/self",
    concurrent_to="<urn:uuid:nonexistent>",
    b"GET /self HTTP/1.1\r\nHost: example.org\r\n\r\n",
  )
  let report = @validate.validate_archive([self_rev, dangling_req])
  assert_false(report.is_valid())
  assert_eq(report.error_count, 1)
  assert_eq(report.warning_count, 1)
  assert_true(neg_has_code(report, "INVALID_REFERS_TO"))
  assert_true(neg_has_code(report, "UNRESOLVED_CONCURRENT_TO"))
  let rep_dangling = @validate.validate_archive([dangling_req])
  assert_true(rep_dangling.is_valid())
  assert_eq(rep_dangling.error_count, 0)
  assert_eq(rep_dangling.warning_count, 1)
  assert_true(neg_has_code(rep_dangling, "UNRESOLVED_CONCURRENT_TO"))
  let resolved = @validate.resolve_revisits([self_rev, dangling_req])
  assert_eq(resolved.length(), 1)
  assert_eq(resolved[0].match_kind, @validate.Unresolved)
}

///|
test "segmented response and continuation records validate cleanly when well-formed" {
  let full_entity = b"Hello segmented world!"
  let seg1_payload = b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\n\r\nHello "
  let seg2_payload = b"segmented world!"
  let origin = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "response"),
      ("WARC-Record-ID", "<urn:uuid:seg-orig-1>"),
      ("WARC-Date", "2026-11-25T12:00:00Z"),
      ("WARC-Target-URI", "https://example.org/large.txt"),
      ("Content-Type", "application/http; msgtype=response"),
      ("WARC-Segment-Number", "1"),
      ("WARC-Payload-Digest", @digest.format_warc_digest_sha256(full_entity)),
      ("WARC-Block-Digest", @digest.format_warc_digest_sha256(seg1_payload)),
      ("Content-Length", seg1_payload.length().to_string()),
    ],
    seg1_payload,
  )
  let cont = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "continuation"),
      ("WARC-Record-ID", "<urn:uuid:seg-orig-1-seg-2>"),
      ("WARC-Date", "2026-11-25T12:00:00Z"),
      ("WARC-Target-URI", "https://example.org/large.txt"),
      ("WARC-Segment-Origin-ID", "<urn:uuid:seg-orig-1>"),
      ("WARC-Segment-Number", "2"),
      (
        "WARC-Segment-Total-Length",
        (seg1_payload.length() + seg2_payload.length()).to_string(),
      ),
      ("WARC-Block-Digest", @digest.format_warc_digest_sha256(seg2_payload)),
      ("Content-Length", seg2_payload.length().to_string()),
    ],
    seg2_payload,
  )
  let report = @validate.validate_archive([origin, cont])
  assert_true(report.is_valid())
  assert_eq(report.error_count, 0)
  assert_eq(report.warning_count, 0)
}

///|
test "negative continuation records catch missing origin, invalid segment number, and unresolved origin warning" {
  let missing_origin = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "continuation"),
      ("WARC-Record-ID", "<urn:uuid:c-missing>"),
      ("WARC-Date", "2026-11-25T12:00:00Z"),
      ("WARC-Segment-Number", "2"),
      ("Content-Length", "0"),
    ],
    b"",
  )
  let bad_seg_num = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "continuation"),
      ("WARC-Record-ID", "<urn:uuid:c-bad-num>"),
      ("WARC-Date", "2026-11-25T12:00:00Z"),
      ("WARC-Segment-Origin-ID", "<urn:uuid:absent-orig>"),
      ("WARC-Segment-Number", "1"),
      ("Content-Length", "0"),
    ],
    b"",
  )
  let report = @validate.validate_archive([missing_origin, bad_seg_num])
  assert_false(report.is_valid())
  assert_true(neg_has_code(report, "MISSING_SEGMENT_ORIGIN_ID"))
  assert_true(neg_has_code(report, "INVALID_SEGMENT_NUMBER"))
  assert_true(neg_has_code(report, "UNRESOLVED_SEGMENT_ORIGIN_ID"))
}

///|
test "negative validate_archive rejects bad non-continuation segment numbers and continuation-targeting origin ID" {
  let bad_non_cont = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "resource"),
      ("WARC-Record-ID", "<urn:uuid:orig-bad-sn>"),
      ("WARC-Date", "2026-11-26T00:00:00Z"),
      ("WARC-Target-URI", "https://example.org/orig"),
      ("WARC-Segment-Number", "2"),
      ("Content-Length", "3"),
    ],
    b"abc",
  )
  let cont_to_bad = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "continuation"),
      ("WARC-Record-ID", "<urn:uuid:cont-bad-orig>"),
      ("WARC-Date", "2026-11-26T00:00:00Z"),
      ("WARC-Segment-Origin-ID", "<urn:uuid:orig-bad-sn>"),
      ("WARC-Segment-Number", "2"),
      ("Content-Length", "3"),
    ],
    b"def",
  )
  let report = @validate.validate_archive([bad_non_cont, cont_to_bad])
  assert_false(report.is_valid())
  assert_true(neg_has_code(report, "INVALID_SEGMENT_NUMBER"))
  assert_true(neg_has_code(report, "INVALID_SEGMENT_ORIGIN_ID"))
}

///|
test "negative validate_archive flags missing final segment, wrong segment total length, and tampered reassembled payload digest" {
  let seg1 = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "resource"),
      ("WARC-Record-ID", "<urn:uuid:miss-tail-1>"),
      ("WARC-Date", "2026-12-04T11:00:00Z"),
      ("WARC-Target-URI", "https://example.org/big.bin"),
      ("Content-Type", "application/octet-stream"),
      ("WARC-Segment-Number", "1"),
      ("WARC-Block-Digest", @digest.format_warc_digest_sha256(b"part1-")),
      ("Content-Length", "6"),
    ],
    b"part1-",
  )
  let seg2_no_total = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "continuation"),
      ("WARC-Record-ID", "<urn:uuid:miss-tail-2>"),
      ("WARC-Date", "2026-12-04T11:00:00Z"),
      ("WARC-Target-URI", "https://example.org/big.bin"),
      ("WARC-Segment-Origin-ID", "<urn:uuid:miss-tail-1>"),
      ("WARC-Segment-Number", "2"),
      ("WARC-Block-Digest", @digest.format_warc_digest_sha256(b"part2-")),
      ("Content-Length", "6"),
    ],
    b"part2-",
  )
  // Missing final segment 3 (seg2 lacks mandatory WARC-Segment-Total-Length)
  let rep_missing_tail = @validate.validate_archive([seg1, seg2_no_total])
  assert_false(rep_missing_tail.is_valid())
  assert_true(neg_has_code(rep_missing_tail, "INCOMPLETE_SEGMENTED_RECORD"))

  // Solo segment 1 with no continuation records at all
  let rep_solo = @validate.validate_archive([seg1])
  assert_false(rep_solo.is_valid())
  assert_true(neg_has_code(rep_solo, "INCOMPLETE_SEGMENTED_RECORD"))

  // Wrong WARC-Segment-Total-Length on final segment
  let seg2_bad_len = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "continuation"),
      ("WARC-Record-ID", "<urn:uuid:miss-tail-2>"),
      ("WARC-Date", "2026-12-04T11:00:00Z"),
      ("WARC-Target-URI", "https://example.org/big.bin"),
      ("WARC-Segment-Origin-ID", "<urn:uuid:miss-tail-1>"),
      ("WARC-Segment-Number", "2"),
      ("WARC-Segment-Total-Length", "999"),
      ("WARC-Block-Digest", @digest.format_warc_digest_sha256(b"part2-")),
      ("Content-Length", "6"),
    ],
    b"part2-",
  )
  let rep_bad_len = @validate.validate_archive([seg1, seg2_bad_len])
  assert_false(rep_bad_len.is_valid())
  assert_true(neg_has_code(rep_bad_len, "SEGMENT_TOTAL_LENGTH_MISMATCH"))

  // Complete segmented record with tampered logical WARC-Payload-Digest
  let seg1_bad_pd : @codec.WarcRecord = {
    ..seg1,
    header: seg1.header.with_field(
      "WARC-Payload-Digest",
      @digest.format_warc_digest_sha256(b"wrong-logical-payload"),
    ),
  }
  let seg2_ok_len : @codec.WarcRecord = {
    ..seg2_no_total,
    header: seg2_no_total.header.with_field("WARC-Segment-Total-Length", "12"),
  }
  let rep_bad_pd = @validate.validate_archive([seg1_bad_pd, seg2_ok_len])
  assert_false(rep_bad_pd.is_valid())
  assert_true(neg_has_code(rep_bad_pd, "PAYLOAD_DIGEST_MISMATCH"))
}

///|
test "negative validate_archive catches tampered WARC-Payload-Digest on HTTP request and non-HTTP DNS response" {
  let req_raw = b"POST /x HTTP/1.1\r\nHost: example.org\r\n\r\nreal"
  let bad_req = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "request"),
      ("WARC-Record-ID", "<urn:uuid:bad-req-pd>"),
      ("WARC-Date", "2026-12-04T11:05:00Z"),
      ("WARC-Target-URI", "https://example.org/x"),
      ("Content-Type", "application/http; msgtype=request"),
      ("WARC-Block-Digest", @digest.format_warc_digest_sha256(req_raw)),
      ("WARC-Payload-Digest", @digest.format_warc_digest_sha256(b"fake")),
      ("Content-Length", req_raw.length().to_string()),
    ],
    req_raw,
  )
  let dns_raw = b"example.org. 60 IN A 1.2.3.4\n"
  let bad_dns = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "response"),
      ("WARC-Record-ID", "<urn:uuid:bad-dns-pd>"),
      ("WARC-Date", "2026-12-04T11:05:01Z"),
      ("WARC-Target-URI", "dns:example.org"),
      ("Content-Type", "text/dns"),
      ("WARC-Block-Digest", @digest.format_warc_digest_sha256(dns_raw)),
      ("WARC-Payload-Digest", @digest.format_warc_digest_sha256(b"tampered")),
      ("Content-Length", dns_raw.length().to_string()),
    ],
    dns_raw,
  )
  let report = @validate.validate_archive([bad_req, bad_dns])
  assert_false(report.is_valid())
  assert_eq(neg_count_code(report, "PAYLOAD_DIGEST_MISMATCH"), 2)
}

///|
test "negative validate_archive rejects duplicate singletons, illegal segment truncation/origin-id/target-uri mismatch, and malformed refers-to/concurrent-to" {
  // 1. Duplicate singleton WARC-Payload-Digest and Content-Length
  let dup_rec = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "resource"),
      ("WARC-Record-ID", "<urn:uuid:dup-hdrs>"),
      ("WARC-Date", "2026-12-04T12:00:00Z"),
      ("WARC-Target-URI", "https://example.org/dup"),
      ("WARC-Payload-Digest", @digest.format_warc_digest_sha256(b"hello")),
      ("WARC-Payload-Digest", @digest.format_warc_digest_sha256(b"tampered")),
      ("Content-Length", "5"),
      ("Content-Length", "9999"),
    ],
    b"hello",
  )
  let rep_dup = @validate.validate_archive([dup_rec])
  assert_false(rep_dup.is_valid())
  assert_true(neg_has_code(rep_dup, "DUPLICATE_HEADER"))
  assert_true(neg_has_code(rep_dup, "INVALID_CONTENT_LENGTH"))

  // Also ensure wire-level parse_all rejects duplicate Content-Length smuggling
  let smuggle_wire = b"WARC/1.1\r\nWARC-Type: resource\r\nWARC-Record-ID: <urn:uuid:smug>\r\nWARC-Date: 2026-12-04T12:00:00Z\r\nWARC-Target-URI: https://example.org/a\r\nContent-Length: 5\r\nContent-Length: 9999\r\n\r\nhello\r\n\r\n"
  assert_true(@codec.parse_all(smuggle_wire) is Err(_))

  // 2. Illegal WARC-Truncated on segment 1 must NOT bypass digest check
  let seg1_trunc = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "resource"),
      ("WARC-Record-ID", "<urn:uuid:bad-trunc-seg1>"),
      ("WARC-Date", "2026-12-04T12:00:00Z"),
      ("WARC-Target-URI", "https://example.org/t"),
      ("WARC-Segment-Number", "1"),
      ("WARC-Truncated", "length"),
      ("WARC-Payload-Digest", @digest.format_warc_digest_sha256(b"WRONG")),
      ("Content-Length", "5"),
    ],
    b"part1",
  )
  let seg2_ok = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "continuation"),
      ("WARC-Record-ID", "<urn:uuid:bad-trunc-seg2>"),
      ("WARC-Date", "2026-12-04T12:00:00Z"),
      ("WARC-Target-URI", "https://example.org/t"),
      ("WARC-Segment-Origin-ID", "<urn:uuid:bad-trunc-seg1>"),
      ("WARC-Segment-Number", "2"),
      ("WARC-Segment-Total-Length", "10"),
      ("Content-Length", "5"),
    ],
    b"part2",
  )
  let rep_trunc_s1 = @validate.validate_archive([seg1_trunc, seg2_ok])
  assert_false(rep_trunc_s1.is_valid())
  assert_true(neg_has_code(rep_trunc_s1, "INVALID_SEGMENT_TRUNCATION"))

  // 3. Illegal WARC-Truncated on intermediate segment 2 of 3
  let s1 = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "resource"),
      ("WARC-Record-ID", "<urn:uuid:mid-trunc-1>"),
      ("WARC-Date", "2026-12-04T12:00:00Z"),
      ("WARC-Target-URI", "https://example.org/m"),
      ("WARC-Segment-Number", "1"),
      ("Content-Length", "3"),
    ],
    b"aaa",
  )
  let s2_mid_trunc = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "continuation"),
      ("WARC-Record-ID", "<urn:uuid:mid-trunc-2>"),
      ("WARC-Date", "2026-12-04T12:00:00Z"),
      ("WARC-Target-URI", "https://example.org/m"),
      ("WARC-Segment-Origin-ID", "<urn:uuid:mid-trunc-1>"),
      ("WARC-Segment-Number", "2"),
      ("WARC-Truncated", "disconnect"),
      ("Content-Length", "3"),
    ],
    b"bbb",
  )
  let s3 = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "continuation"),
      ("WARC-Record-ID", "<urn:uuid:mid-trunc-3>"),
      ("WARC-Date", "2026-12-04T12:00:00Z"),
      ("WARC-Target-URI", "https://example.org/m"),
      ("WARC-Segment-Origin-ID", "<urn:uuid:mid-trunc-1>"),
      ("WARC-Segment-Number", "3"),
      ("WARC-Segment-Total-Length", "9"),
      ("Content-Length", "3"),
    ],
    b"ccc",
  )
  let rep_mid = @validate.validate_archive([s1, s2_mid_trunc, s3])
  assert_false(rep_mid.is_valid())
  assert_true(neg_has_code(rep_mid, "INVALID_SEGMENT_TRUNCATION"))

  // 4. Mismatched continuation WARC-Target-URI, illegal WARC-Segment-Origin-ID on resource, malformed Refers-To & Concurrent-To
  let s2_bad_uri : @codec.WarcRecord = {
    ..seg2_ok,
    header: seg2_ok.header
    .with_field("WARC-Segment-Origin-ID", "<urn:uuid:mid-trunc-1>")
    .with_field("WARC-Target-URI", "https://evil.example/hijack")
    .with_field("WARC-Segment-Total-Length", "8"),
  }
  let bad_refs = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "resource"),
      ("WARC-Record-ID", "<urn:uuid:bad-refs-1>"),
      ("WARC-Date", "2026-12-04T12:00:00Z"),
      ("WARC-Target-URI", "https://example.org/r"),
      ("WARC-Segment-Origin-ID", "<urn:uuid:illegal-on-resource>"),
      ("WARC-Refers-To", "missing-angle-brackets"),
      ("WARC-Concurrent-To", "also bad"),
      ("Content-Length", "2"),
    ],
    b"ok",
  )
  let rep_misc = @validate.validate_archive([s1, s2_bad_uri, bad_refs])
  assert_false(rep_misc.is_valid())
  assert_true(neg_has_code(rep_misc, "SEGMENT_TARGET_URI_MISMATCH"))
  assert_true(neg_has_code(rep_misc, "INVALID_SEGMENT_ORIGIN_ID"))
  assert_true(neg_has_code(rep_misc, "INVALID_REFERS_TO"))
  assert_true(neg_has_code(rep_misc, "INVALID_CONCURRENT_TO"))

  // 5. Concurrent GET request with empty chunked response still fails INVALID_HTTP_CHUNKED_BODY
  let get_req_raw = b"GET /empty-bad HTTP/1.1\r\nHost: example.org\r\n\r\n"
  let get_req = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "request"),
      ("WARC-Record-ID", "<urn:uuid:get-empty-req>"),
      ("WARC-Date", "2026-12-04T12:00:00Z"),
      ("WARC-Target-URI", "https://example.org/empty-bad"),
      ("WARC-Concurrent-To", "<urn:uuid:get-empty-resp>"),
      ("Content-Type", "application/http; msgtype=request"),
      ("Content-Length", get_req_raw.length().to_string()),
    ],
    get_req_raw,
  )
  let get_empty_resp_raw = b"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n"
  let get_empty_resp = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "response"),
      ("WARC-Record-ID", "<urn:uuid:get-empty-resp>"),
      ("WARC-Date", "2026-12-04T12:00:00Z"),
      ("WARC-Target-URI", "https://example.org/empty-bad"),
      ("Content-Type", "application/http; msgtype=response"),
      ("WARC-Payload-Digest", @digest.format_warc_digest_sha256(b"")),
      ("Content-Length", get_empty_resp_raw.length().to_string()),
    ],
    get_empty_resp_raw,
  )
  let rep_get_empty = @validate.validate_archive([get_req, get_empty_resp])
  assert_false(rep_get_empty.is_valid())
  assert_true(neg_has_code(rep_get_empty, "INVALID_HTTP_CHUNKED_BODY"))

  // 6. Blank or invalid-token WARC-Type rejected with INVALID_WARC_TYPE
  let blank_wt = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "   "),
      ("WARC-Record-ID", "<urn:uuid:blank-wt>"),
      ("WARC-Date", "2026-12-04T12:30:00Z"),
      ("Content-Length", "0"),
    ],
    b"",
  )
  let bad_wt = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "bad type"),
      ("WARC-Record-ID", "<urn:uuid:bad-wt>"),
      ("WARC-Date", "2026-12-04T12:30:01Z"),
      ("Content-Length", "0"),
    ],
    b"",
  )
  let rep_wt = @validate.validate_archive([blank_wt, bad_wt])
  assert_false(rep_wt.is_valid())
  assert_eq(neg_count_code(rep_wt, "INVALID_WARC_TYPE"), 2)

  // 7. Incomplete segmented chain with unknown extension payload digest still emits UNSUPPORTED_DIGEST_ALGORITHM warning
  let inc_ext = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "resource"),
      ("WARC-Record-ID", " <urn:uuid:inc-ext-1> "),
      ("WARC-Date", "2026-12-04T12:30:02Z"),
      ("WARC-Target-URI", "https://example.org/inc-ext"),
      ("WARC-Segment-Number", "1"),
      ("WARC-Payload-Digest", "blake2b:cf83e1357eefb8bdf1542850d66d8007"),
      ("Content-Length", "3"),
    ],
    b"abc",
  )
  let rep_inc_ext = @validate.validate_archive([inc_ext])
  assert_false(rep_inc_ext.is_valid())
  assert_true(neg_has_code(rep_inc_ext, "INCOMPLETE_SEGMENTED_RECORD"))
  assert_true(neg_has_code(rep_inc_ext, "UNSUPPORTED_DIGEST_ALGORITHM"))

  // 8. Unknown algorithm (sha999) cannot bypass empty-body chunked decoding in validate_archive
  let bad_chunk_sha999 = b"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n"
  let rec_chunk_sha999 = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "response"),
      ("WARC-Record-ID", "<urn:uuid:chunk-sha999>"),
      ("WARC-Date", "2026-12-07T12:00:00Z"),
      ("WARC-Target-URI", "https://example.org/chunk-sha999"),
      ("Content-Type", "application/http; msgtype=response"),
      ("WARC-Payload-Digest", "sha999:deadbeef"),
      ("Content-Length", bad_chunk_sha999.length().to_string()),
    ],
    bad_chunk_sha999,
  )
  let rep_chunk_sha999 = @validate.validate_archive([rec_chunk_sha999])
  assert_false(rep_chunk_sha999.is_valid())
  assert_true(neg_has_code(rep_chunk_sha999, "INVALID_HTTP_CHUNKED_BODY"))

  // 9. Conflicting HTTP Content-Length headers fail validation as INVALID_HTTP_PAYLOAD
  let bad_cl_http = b"HTTP/1.1 200 OK\r\nContent-Length: 5\r\nContent-Length: 10\r\n\r\nHelloWorld"
  let rec_bad_cl = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "response"),
      ("WARC-Record-ID", "<urn:uuid:bad-http-cl>"),
      ("WARC-Date", "2026-12-07T12:00:01Z"),
      ("WARC-Target-URI", "https://example.org/bad-cl"),
      ("Content-Type", "application/http; msgtype=response"),
      ("WARC-Payload-Digest", @digest.format_warc_digest_sha256(b"Hello")),
      ("Content-Length", bad_cl_http.length().to_string()),
    ],
    bad_cl_http,
  )
  let rep_bad_cl = @validate.validate_archive([rec_bad_cl])
  assert_false(rep_bad_cl.is_valid())
  assert_true(neg_has_code(rep_bad_cl, "INVALID_HTTP_PAYLOAD"))
}

///|
test "negative orphan continuation chains fail validation and still enforce §9 segment checks" {
  // 1. Orphan [seg2, seg3] without origin (segment 1) must fail with INCOMPLETE_SEGMENTED_RECORD
  let orph_s2 = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "continuation"),
      ("WARC-Record-ID", "<urn:uuid:orph-s2>"),
      ("WARC-Date", "2026-12-07T12:10:00Z"),
      ("WARC-Target-URI", "https://example.org/orphan.bin"),
      ("WARC-Segment-Origin-ID", "<urn:uuid:orph-missing-orig>"),
      ("WARC-Segment-Number", "2"),
      ("Content-Length", "6"),
    ],
    b"chunk2",
  )
  let orph_s3 = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "continuation"),
      ("WARC-Record-ID", "<urn:uuid:orph-s3>"),
      ("WARC-Date", "2026-12-07T12:10:00Z"),
      ("WARC-Target-URI", "https://example.org/orphan.bin"),
      ("WARC-Segment-Origin-ID", "<urn:uuid:orph-missing-orig>"),
      ("WARC-Segment-Number", "3"),
      ("WARC-Segment-Total-Length", "20"),
      ("Content-Length", "6"),
    ],
    b"chunk3",
  )
  let rep_orph = @validate.validate_archive([orph_s2, orph_s3])
  assert_false(rep_orph.is_valid())
  assert_true(neg_has_code(rep_orph, "INCOMPLETE_SEGMENTED_RECORD"))
  assert_true(neg_has_code(rep_orph, "UNRESOLVED_SEGMENT_ORIGIN_ID"))

  // 2. Orphan chain with non-final Total-Length, non-final Truncated, duplicate/out-of-order seg num,
  //    mismatched Target-URI, and final Total-Length < observed sum
  let bad_s2 = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "continuation"),
      ("WARC-Record-ID", "<urn:uuid:orph-bad-s2>"),
      ("WARC-Date", "2026-12-07T12:11:00Z"),
      ("WARC-Target-URI", "https://example.org/a"),
      ("WARC-Segment-Origin-ID", "<urn:uuid:orph-bad-orig>"),
      ("WARC-Segment-Number", "2"),
      ("WARC-Segment-Total-Length", "100"),
      ("WARC-Truncated", "length"),
      ("Content-Length", "6"),
    ],
    b"aaaaaa",
  )
  let bad_s2_dup = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "continuation"),
      ("WARC-Record-ID", "<urn:uuid:orph-bad-s2-dup>"),
      ("WARC-Date", "2026-12-07T12:11:00Z"),
      ("WARC-Target-URI", "https://evil.example/b"),
      ("WARC-Segment-Origin-ID", "<urn:uuid:orph-bad-orig>"),
      ("WARC-Segment-Number", "2"),
      ("WARC-Segment-Total-Length", "10"),
      ("Content-Length", "6"),
    ],
    b"bbbbbb",
  )
  let rep_bad_orph = @validate.validate_archive([bad_s2, bad_s2_dup])
  assert_false(rep_bad_orph.is_valid())
  assert_true(neg_has_code(rep_bad_orph, "INCOMPLETE_SEGMENTED_RECORD"))
  assert_true(neg_has_code(rep_bad_orph, "OUT_OF_ORDER_SEGMENT"))
  assert_true(neg_has_code(rep_bad_orph, "INVALID_SEGMENT_TOTAL_LENGTH"))
  assert_true(neg_has_code(rep_bad_orph, "INVALID_SEGMENT_TRUNCATION"))
  assert_true(neg_has_code(rep_bad_orph, "SEGMENT_TARGET_URI_MISMATCH"))
  assert_true(neg_has_code(rep_bad_orph, "SEGMENT_TOTAL_LENGTH_MISMATCH"))

  // 3. Out-of-order orphan [seg3, seg2]
  let ooo_s3 = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "continuation"),
      ("WARC-Record-ID", "<urn:uuid:orph-ooo-3>"),
      ("WARC-Date", "2026-12-07T12:12:00Z"),
      ("WARC-Target-URI", "https://example.org/ooo"),
      ("WARC-Segment-Origin-ID", "<urn:uuid:orph-ooo-orig>"),
      ("WARC-Segment-Number", "3"),
      ("Content-Length", "3"),
    ],
    b"333",
  )
  let ooo_s2 = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "continuation"),
      ("WARC-Record-ID", "<urn:uuid:orph-ooo-2>"),
      ("WARC-Date", "2026-12-07T12:12:00Z"),
      ("WARC-Target-URI", "https://example.org/ooo"),
      ("WARC-Segment-Origin-ID", "<urn:uuid:orph-ooo-orig>"),
      ("WARC-Segment-Number", "2"),
      ("WARC-Segment-Total-Length", "20"),
      ("Content-Length", "3"),
    ],
    b"222",
  )
  let rep_ooo = @validate.validate_archive([ooo_s3, ooo_s2])
  assert_false(rep_ooo.is_valid())
  assert_true(neg_has_code(rep_ooo, "INCOMPLETE_SEGMENTED_RECORD"))
  assert_true(neg_has_code(rep_ooo, "OUT_OF_ORDER_SEGMENT"))
}

///|
test "negative circular revisits, non-payload targets, and conflicting digests fail validate_archive and resolve_revisits" {
  // 1. Circular revisit cycle rev_a <-> rev_b
  let rev_a = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "revisit"),
      ("WARC-Record-ID", "<urn:uuid:neg-cyc-a>"),
      ("WARC-Date", "2026-12-07T12:20:00Z"),
      ("WARC-Target-URI", "https://example.org/cycle"),
      (
        "WARC-Profile", "http://netpreserve.org/warc/1.1/revisit/server-not-modified",
      ),
      ("WARC-Refers-To", "<urn:uuid:neg-cyc-b>"),
      ("Content-Length", "0"),
    ],
    b"",
  )
  let rev_b = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "revisit"),
      ("WARC-Record-ID", "<urn:uuid:neg-cyc-b>"),
      ("WARC-Date", "2026-12-07T12:20:01Z"),
      ("WARC-Target-URI", "https://example.org/cycle"),
      (
        "WARC-Profile", "http://netpreserve.org/warc/1.1/revisit/server-not-modified",
      ),
      ("WARC-Refers-To", "<urn:uuid:neg-cyc-a>"),
      ("Content-Length", "0"),
    ],
    b"",
  )
  let rep_cyc = @validate.validate_archive([rev_a, rev_b])
  assert_false(rep_cyc.is_valid())
  assert_eq(neg_count_code(rep_cyc, "INVALID_REFERS_TO"), 2)
  let res_cyc = @validate.resolve_revisits([rev_a, rev_b])
  assert_eq(res_cyc.length(), 2)
  assert_eq(res_cyc[0].match_kind, @validate.Unresolved)
  assert_eq(res_cyc[1].match_kind, @validate.Unresolved)

  // 2. Revisit targeting non-payload records: warcinfo, request, metadata, continuation
  let wi = @codec.build_warcinfo(
    record_id="<urn:uuid:np-wi>",
    date="2026-12-07T12:21:00Z",
    b"software: test\r\n",
  )
  let req = @codec.build_request(
    record_id="<urn:uuid:np-req>",
    date="2026-12-07T12:21:01Z",
    target_uri="https://example.org/np",
    b"GET /np HTTP/1.1\r\nHost: example.org\r\n\r\n",
  )
  let meta = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "metadata"),
      ("WARC-Record-ID", "<urn:uuid:np-meta>"),
      ("WARC-Date", "2026-12-07T12:21:02Z"),
      ("Content-Length", "4"),
    ],
    b"k: v",
  )
  let orig_s1 = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "resource"),
      ("WARC-Record-ID", "<urn:uuid:np-s1>"),
      ("WARC-Date", "2026-12-07T12:21:03Z"),
      ("WARC-Target-URI", "https://example.org/seg"),
      ("WARC-Segment-Number", "1"),
      ("Content-Length", "3"),
    ],
    b"abc",
  )
  let cont_s2 = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "continuation"),
      ("WARC-Record-ID", "<urn:uuid:np-cont>"),
      ("WARC-Date", "2026-12-07T12:21:03Z"),
      ("WARC-Target-URI", "https://example.org/seg"),
      ("WARC-Segment-Origin-ID", "<urn:uuid:np-s1>"),
      ("WARC-Segment-Number", "2"),
      ("WARC-Segment-Total-Length", "6"),
      ("Content-Length", "3"),
    ],
    b"def",
  )
  let rev_wi = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "revisit"),
      ("WARC-Record-ID", "<urn:uuid:rev-to-wi>"),
      ("WARC-Date", "2026-12-07T12:21:10Z"),
      ("WARC-Target-URI", "https://example.org/np"),
      (
        "WARC-Profile", "http://netpreserve.org/warc/1.1/revisit/server-not-modified",
      ),
      ("WARC-Refers-To", "<urn:uuid:np-wi>"),
      ("Content-Length", "0"),
    ],
    b"",
  )
  let rev_req = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "revisit"),
      ("WARC-Record-ID", "<urn:uuid:rev-to-req>"),
      ("WARC-Date", "2026-12-07T12:21:11Z"),
      ("WARC-Target-URI", "https://example.org/np"),
      (
        "WARC-Profile", "http://netpreserve.org/warc/1.1/revisit/server-not-modified",
      ),
      ("WARC-Refers-To", "<urn:uuid:np-req>"),
      ("Content-Length", "0"),
    ],
    b"",
  )
  let rev_meta = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "revisit"),
      ("WARC-Record-ID", "<urn:uuid:rev-to-meta>"),
      ("WARC-Date", "2026-12-07T12:21:12Z"),
      ("WARC-Target-URI", "https://example.org/np"),
      (
        "WARC-Profile", "http://netpreserve.org/warc/1.1/revisit/server-not-modified",
      ),
      ("WARC-Refers-To", "<urn:uuid:np-meta>"),
      ("Content-Length", "0"),
    ],
    b"",
  )
  let rev_cont = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "revisit"),
      ("WARC-Record-ID", "<urn:uuid:rev-to-cont>"),
      ("WARC-Date", "2026-12-07T12:21:13Z"),
      ("WARC-Target-URI", "https://example.org/np"),
      (
        "WARC-Profile", "http://netpreserve.org/warc/1.1/revisit/server-not-modified",
      ),
      ("WARC-Refers-To", "<urn:uuid:np-cont>"),
      ("Content-Length", "0"),
    ],
    b"",
  )
  let np_records = [
    wi, req, meta, orig_s1, cont_s2, rev_wi, rev_req, rev_meta, rev_cont,
  ]
  let rep_np = @validate.validate_archive(np_records)
  assert_false(rep_np.is_valid())
  assert_eq(neg_count_code(rep_np, "INVALID_REFERS_TO"), 4)
  let res_np = @validate.resolve_revisits(np_records)
  assert_eq(res_np.length(), 4)
  for r in res_np {
    assert_eq(r.match_kind, @validate.Unresolved)
  }

  // 3. Revisit WARC-Payload-Digest conflicting with referenced target's digest
  let orig_resp_raw = b"HTTP/1.1 200 OK\r\n\r\nRealBody"
  let orig_resp = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "response"),
      ("WARC-Record-ID", "<urn:uuid:orig-digest>"),
      ("WARC-Date", "2026-12-07T12:22:00Z"),
      ("WARC-Target-URI", "https://example.org/doc"),
      ("Content-Type", "application/http; msgtype=response"),
      ("WARC-Payload-Digest", @digest.format_warc_digest_sha256(b"RealBody")),
      ("Content-Length", orig_resp_raw.length().to_string()),
    ],
    orig_resp_raw,
  )
  let rev_bad_sha256 = @codec.build_revisit(
    record_id="<urn:uuid:rev-bad-sha256>",
    date="2026-12-07T12:22:01Z",
    target_uri="https://example.org/doc",
    profile="http://netpreserve.org/warc/1.1/revisit/identical-payload-digest",
    payload_digest=@digest.format_warc_digest_sha256(b"FakeBody"),
    refers_to="<urn:uuid:orig-digest>",
  )
  let rev_bad_sha1 = @codec.build_revisit(
    record_id="<urn:uuid:rev-bad-sha1>",
    date="2026-12-07T12:22:02Z",
    target_uri="https://example.org/doc",
    profile="http://netpreserve.org/warc/1.1/revisit/identical-payload-digest",
    payload_digest=@digest.format_warc_digest_sha1(b"FakeBody"),
    refers_to="<urn:uuid:orig-digest>",
  )
  let rev_good_sha1 = @codec.build_revisit(
    record_id="<urn:uuid:rev-good-sha1>",
    date="2026-12-07T12:22:03Z",
    target_uri="https://example.org/doc",
    profile="http://netpreserve.org/warc/1.1/revisit/identical-payload-digest",
    payload_digest=@digest.format_warc_digest_sha1(b"RealBody"),
    refers_to="<urn:uuid:orig-digest>",
  )
  let rep_dig = @validate.validate_archive([
    orig_resp, rev_bad_sha256, rev_bad_sha1, rev_good_sha1,
  ])
  assert_false(rep_dig.is_valid())
  assert_eq(neg_count_code(rep_dig, "PAYLOAD_DIGEST_MISMATCH"), 2)
  let res_dig = @validate.resolve_revisits([
    orig_resp, rev_bad_sha256, rev_bad_sha1, rev_good_sha1,
  ])
  assert_eq(res_dig.length(), 3)
  assert_eq(res_dig[0].match_kind, @validate.Unresolved)
  assert_eq(res_dig[1].match_kind, @validate.Unresolved)
  assert_eq(res_dig[2].match_kind, @validate.ByRecordId)
  assert_eq(res_dig[2].target_record_id, Some("<urn:uuid:orig-digest>"))

  // 4. Duplicate-ID self-reference in resolve_revisits must remain Unresolved
  let dup_rev = @codec.build_revisit(
    record_id="<urn:uuid:orig-digest>",
    date="2026-12-07T12:22:04Z",
    target_uri="https://example.org/doc",
    profile="http://netpreserve.org/warc/1.1/revisit/identical-payload-digest",
    payload_digest=@digest.format_warc_digest_sha256(b"RealBody"),
    refers_to="<urn:uuid:orig-digest>",
  )
  let res_dup = @validate.resolve_revisits([orig_resp, dup_rev])
  assert_eq(res_dup.length(), 1)
  assert_eq(res_dup[0].match_kind, @validate.Unresolved)

  // 5. Target payload-bearing records omitting optional WARC-Payload-Digest (A08-03)
  let orig_nodig_resp = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "response"),
      ("WARC-Record-ID", "<urn:uuid:orig-nodig-resp>"),
      ("WARC-Date", "2026-12-07T12:23:00Z"),
      ("WARC-Target-URI", "https://example.org/nodig"),
      ("Content-Type", "application/http; msgtype=response"),
      ("Content-Length", orig_resp_raw.length().to_string()),
    ],
    orig_resp_raw,
  )
  let rev_nodig_bad = @codec.build_revisit(
    record_id="<urn:uuid:rev-nodig-bad>",
    date="2026-12-07T12:23:01Z",
    target_uri="https://example.org/nodig",
    profile="http://netpreserve.org/warc/1.1/revisit/identical-payload-digest",
    payload_digest=@digest.format_warc_digest_sha256(b"FakeBody"),
    refers_to="<urn:uuid:orig-nodig-resp>",
  )
  let rev_nodig_malformed = @codec.build_revisit(
    record_id="<urn:uuid:rev-nodig-malformed>",
    date="2026-12-07T12:23:02Z",
    target_uri="https://example.org/nodig",
    profile="http://netpreserve.org/warc/1.1/revisit/identical-payload-digest",
    payload_digest="sha256:!!!",
    refers_to="<urn:uuid:orig-nodig-resp>",
  )
  let rev_nodig_mid = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "revisit"),
      ("WARC-Record-ID", "<urn:uuid:rev-nodig-mid>"),
      ("WARC-Date", "2026-12-07T12:23:03Z"),
      ("WARC-Target-URI", "https://example.org/nodig"),
      (
        "WARC-Profile", "http://netpreserve.org/warc/1.1/revisit/server-not-modified",
      ),
      ("WARC-Refers-To", "<urn:uuid:orig-nodig-resp>"),
      ("Content-Length", "0"),
    ],
    b"",
  )
  let rev_nodig_good = @codec.build_revisit(
    record_id="<urn:uuid:rev-nodig-good>",
    date="2026-12-07T12:23:04Z",
    target_uri="https://example.org/nodig",
    profile="http://netpreserve.org/warc/1.1/revisit/identical-payload-digest",
    payload_digest=@digest.format_warc_digest_sha256(b"RealBody"),
    refers_to="<urn:uuid:orig-nodig-resp>",
  )
  let rev_nodig_chain_good = @codec.build_revisit(
    record_id="<urn:uuid:rev-nodig-chain-good>",
    date="2026-12-07T12:23:05Z",
    target_uri="https://example.org/nodig",
    profile="http://netpreserve.org/warc/1.1/revisit/identical-payload-digest",
    payload_digest=@digest.format_warc_digest_sha256(b"RealBody"),
    refers_to="<urn:uuid:rev-nodig-mid>",
  )
  let rev_nodig_chain_bad = @codec.build_revisit(
    record_id="<urn:uuid:rev-nodig-chain-bad>",
    date="2026-12-07T12:23:06Z",
    target_uri="https://example.org/nodig",
    profile="http://netpreserve.org/warc/1.1/revisit/identical-payload-digest",
    payload_digest=@digest.format_warc_digest_sha256(b"FakeBody"),
    refers_to="<urn:uuid:rev-nodig-mid>",
  )

  // (5a) Conflicting digest -> PAYLOAD_DIGEST_MISMATCH + Unresolved (direct and chained)
  let rep_nodig_bad = @validate.validate_archive([
    orig_nodig_resp, rev_nodig_mid, rev_nodig_bad, rev_nodig_chain_bad,
  ])
  assert_false(rep_nodig_bad.is_valid())
  assert_eq(neg_count_code(rep_nodig_bad, "PAYLOAD_DIGEST_MISMATCH"), 2)
  let res_nodig_bad = @validate.resolve_revisits([
    orig_nodig_resp, rev_nodig_mid, rev_nodig_bad, rev_nodig_chain_bad,
  ])
  assert_eq(res_nodig_bad.length(), 3)
  assert_eq(res_nodig_bad[0].match_kind, @validate.ByRecordId)
  assert_eq(res_nodig_bad[1].match_kind, @validate.Unresolved)
  assert_eq(res_nodig_bad[2].match_kind, @validate.Unresolved)

  // (5b) Malformed digest -> INVALID_PAYLOAD_DIGEST only (no duplicate PAYLOAD_DIGEST_MISMATCH) + Unresolved
  let rep_nodig_mal = @validate.validate_archive([
    orig_nodig_resp, rev_nodig_malformed,
  ])
  assert_false(rep_nodig_mal.is_valid())
  assert_eq(neg_count_code(rep_nodig_mal, "INVALID_PAYLOAD_DIGEST"), 1)
  assert_eq(neg_count_code(rep_nodig_mal, "PAYLOAD_DIGEST_MISMATCH"), 0)
  let res_nodig_mal = @validate.resolve_revisits([
    orig_nodig_resp, rev_nodig_malformed,
  ])
  assert_eq(res_nodig_mal.length(), 1)
  assert_eq(res_nodig_mal[0].match_kind, @validate.Unresolved)

  // (5c) Matching digest (direct + chained via intermediate revisit) -> valid + ByRecordId
  let rep_nodig_good = @validate.validate_archive([
    orig_nodig_resp, rev_nodig_mid, rev_nodig_good, rev_nodig_chain_good,
  ])
  assert_true(rep_nodig_good.is_valid())
  assert_eq(rep_nodig_good.error_count, 0)
  let res_nodig_good = @validate.resolve_revisits([
    orig_nodig_resp, rev_nodig_mid, rev_nodig_good, rev_nodig_chain_good,
  ])
  assert_eq(res_nodig_good.length(), 3)
  assert_eq(res_nodig_good[1].match_kind, @validate.ByRecordId)
  assert_eq(
    res_nodig_good[1].target_record_id,
    Some("<urn:uuid:orig-nodig-resp>"),
  )
  assert_eq(res_nodig_good[2].match_kind, @validate.ByRecordId)
  assert_eq(
    res_nodig_good[2].target_record_id,
    Some("<urn:uuid:orig-nodig-resp>"),
  )

  // (5d) Resource target omitting WARC-Payload-Digest checks raw payload directly
  let res_body = b"ResourceBody"
  let orig_nodig_res = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "resource"),
      ("WARC-Record-ID", "<urn:uuid:orig-nodig-res>"),
      ("WARC-Date", "2026-12-07T12:23:10Z"),
      ("WARC-Target-URI", "https://example.org/nodig.bin"),
      ("Content-Type", "application/octet-stream"),
      ("Content-Length", res_body.length().to_string()),
    ],
    res_body,
  )
  let rev_res_bad = @codec.build_revisit(
    record_id="<urn:uuid:rev-res-bad>",
    date="2026-12-07T12:23:11Z",
    target_uri="https://example.org/nodig.bin",
    profile="http://netpreserve.org/warc/1.1/revisit/identical-payload-digest",
    payload_digest=@digest.format_warc_digest_sha256(b"FakeBody"),
    refers_to="<urn:uuid:orig-nodig-res>",
  )
  let rev_res_good = @codec.build_revisit(
    record_id="<urn:uuid:rev-res-good>",
    date="2026-12-07T12:23:12Z",
    target_uri="https://example.org/nodig.bin",
    profile="http://netpreserve.org/warc/1.1/revisit/identical-payload-digest",
    payload_digest=@digest.format_warc_digest_sha256(res_body),
    refers_to="<urn:uuid:orig-nodig-res>",
  )
  let rep_res_mix = @validate.validate_archive([
    orig_nodig_res, rev_res_bad, rev_res_good,
  ])
  assert_eq(neg_count_code(rep_res_mix, "PAYLOAD_DIGEST_MISMATCH"), 1)
  let res_res_mix = @validate.resolve_revisits([
    orig_nodig_res, rev_res_bad, rev_res_good,
  ])
  assert_eq(res_res_mix.length(), 2)
  assert_eq(res_res_mix[0].match_kind, @validate.Unresolved)
  assert_eq(res_res_mix[1].match_kind, @validate.ByRecordId)
  assert_eq(res_res_mix[1].target_record_id, Some("<urn:uuid:orig-nodig-res>"))

  // (5e) Truncated target omitting WARC-Payload-Digest must not false-positive
  let orig_trunc_nodig = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "response"),
      ("WARC-Record-ID", "<urn:uuid:orig-trunc-nodig>"),
      ("WARC-Date", "2026-12-07T12:23:20Z"),
      ("WARC-Target-URI", "https://example.org/trunc-nodig"),
      ("WARC-Truncated", "length"),
      ("Content-Type", "application/http; msgtype=response"),
      ("Content-Length", orig_resp_raw.length().to_string()),
    ],
    orig_resp_raw,
  )
  let rev_trunc_target = @codec.build_revisit(
    record_id="<urn:uuid:rev-trunc-target>",
    date="2026-12-07T12:23:21Z",
    target_uri="https://example.org/trunc-nodig",
    profile="http://netpreserve.org/warc/1.1/revisit/identical-payload-digest",
    payload_digest=@digest.format_warc_digest_sha256(b"FullUntruncatedBody"),
    refers_to="<urn:uuid:orig-trunc-nodig>",
  )
  let rep_trunc_nodig = @validate.validate_archive([
    orig_trunc_nodig, rev_trunc_target,
  ])
  assert_eq(neg_count_code(rep_trunc_nodig, "PAYLOAD_DIGEST_MISMATCH"), 0)
  assert_eq(rep_trunc_nodig.error_count, 0)
  let res_trunc_nodig = @validate.resolve_revisits([
    orig_trunc_nodig, rev_trunc_target,
  ])
  assert_eq(res_trunc_nodig.length(), 1)
  assert_eq(res_trunc_nodig[0].match_kind, @validate.ByRecordId)
  assert_eq(
    res_trunc_nodig[0].target_record_id,
    Some("<urn:uuid:orig-trunc-nodig>"),
  )
}

///|
test "negative standalone empty chunked 200 OK warns on matching empty digest, fails on mismatch, while bodiless statuses and terminated chunked 200 pass" {
  // 1. Standalone empty chunked 200 OK without 0\r\n\r\n and without concurrent HEAD/CONNECT
  //    is ambiguous with a response-only HEAD capture: matching empty digest downgrades to Warning.
  let trunc_200_raw = b"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n"
  let trunc_200 = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "response"),
      ("WARC-Record-ID", "<urn:uuid:trunc-empty-chunked-200>"),
      ("WARC-Date", "2026-12-07T12:30:00Z"),
      ("WARC-Target-URI", "https://example.org/trunc200"),
      ("Content-Type", "application/http; msgtype=response"),
      ("WARC-Block-Digest", @digest.format_warc_digest_sha256(trunc_200_raw)),
      ("WARC-Payload-Digest", @digest.format_warc_digest_sha256(b"")),
      ("Content-Length", trunc_200_raw.length().to_string()),
    ],
    trunc_200_raw,
  )
  let rep_trunc = @validate.validate_archive([trunc_200])
  assert_true(rep_trunc.is_valid())
  assert_eq(rep_trunc.error_count, 0)
  assert_eq(rep_trunc.warning_count, 1)
  assert_true(neg_has_code(rep_trunc, "INVALID_HTTP_CHUNKED_BODY"))

  // 1b. Standalone empty chunked 200 OK with a non-empty payload digest still fails closed.
  let mismatch_200 = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "response"),
      ("WARC-Record-ID", "<urn:uuid:trunc-empty-chunked-200-mismatch>"),
      ("WARC-Date", "2026-12-07T12:30:00Z"),
      ("WARC-Target-URI", "https://example.org/trunc200-mismatch"),
      ("Content-Type", "application/http; msgtype=response"),
      ("WARC-Block-Digest", @digest.format_warc_digest_sha256(trunc_200_raw)),
      ("WARC-Payload-Digest", @digest.format_warc_digest_sha256(b"not-empty")),
      ("Content-Length", trunc_200_raw.length().to_string()),
    ],
    trunc_200_raw,
  )
  let rep_mismatch = @validate.validate_archive([mismatch_200])
  assert_false(rep_mismatch.is_valid())
  assert_true(neg_has_code(rep_mismatch, "INVALID_HTTP_CHUNKED_BODY"))

  // 1c. Standalone CONNECT 2xx empty chunked response with matching empty digest warns only.
  let connect_raw = b"HTTP/1.1 200 Connection Established\r\nTransfer-Encoding: chunked\r\n\r\n"
  let connect_resp = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "response"),
      ("WARC-Record-ID", "<urn:uuid:standalone-connect-chunked>"),
      ("WARC-Date", "2026-12-07T12:30:00Z"),
      ("WARC-Target-URI", "https://example.org:443/"),
      ("Content-Type", "application/http; msgtype=response"),
      ("WARC-Block-Digest", @digest.format_warc_digest_sha256(connect_raw)),
      ("WARC-Payload-Digest", @digest.format_warc_digest_sha256(b"")),
      ("Content-Length", connect_raw.length().to_string()),
    ],
    connect_raw,
  )
  let rep_connect = @validate.validate_archive([connect_resp])
  assert_true(rep_connect.is_valid())
  assert_eq(rep_connect.error_count, 0)
  assert_eq(rep_connect.warning_count, 1)
  assert_true(neg_has_code(rep_connect, "INVALID_HTTP_CHUNKED_BODY"))

  // 2. Properly terminated empty chunked 200 OK (with 0\r\n\r\n) and bodiless 100/204/304 pass cleanly
  let ok_200_raw = b"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n0\r\n\r\n"
  let ok_200 = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "response"),
      ("WARC-Record-ID", "<urn:uuid:ok-empty-chunked-200>"),
      ("WARC-Date", "2026-12-07T12:30:01Z"),
      ("WARC-Target-URI", "https://example.org/ok200"),
      ("Content-Type", "application/http; msgtype=response"),
      ("WARC-Block-Digest", @digest.format_warc_digest_sha256(ok_200_raw)),
      ("WARC-Payload-Digest", @digest.format_warc_digest_sha256(b"")),
      ("Content-Length", ok_200_raw.length().to_string()),
    ],
    ok_200_raw,
  )
  let ok_100_raw = b"HTTP/1.1 100 Continue\r\nTransfer-Encoding: chunked\r\n\r\n"
  let ok_100 = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "response"),
      ("WARC-Record-ID", "<urn:uuid:ok-empty-chunked-100>"),
      ("WARC-Date", "2026-12-07T12:30:02Z"),
      ("WARC-Target-URI", "https://example.org/ok100"),
      ("Content-Type", "application/http; msgtype=response"),
      ("WARC-Block-Digest", @digest.format_warc_digest_sha256(ok_100_raw)),
      ("WARC-Payload-Digest", @digest.format_warc_digest_sha256(b"")),
      ("Content-Length", ok_100_raw.length().to_string()),
    ],
    ok_100_raw,
  )
  let ok_204_raw = b"HTTP/1.1 204 No Content\r\nTransfer-Encoding: chunked\r\n\r\n"
  let ok_204 = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "response"),
      ("WARC-Record-ID", "<urn:uuid:ok-empty-chunked-204>"),
      ("WARC-Date", "2026-12-07T12:30:03Z"),
      ("WARC-Target-URI", "https://example.org/ok204"),
      ("Content-Type", "application/http; msgtype=response"),
      ("WARC-Block-Digest", @digest.format_warc_digest_sha256(ok_204_raw)),
      ("WARC-Payload-Digest", @digest.format_warc_digest_sha256(b"")),
      ("Content-Length", ok_204_raw.length().to_string()),
    ],
    ok_204_raw,
  )
  let rep_ok = @validate.validate_archive([ok_200, ok_100, ok_204])
  assert_true(rep_ok.is_valid())
  assert_eq(rep_ok.error_count, 0)
  assert_eq(rep_ok.warning_count, 0)
}
