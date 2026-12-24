///|
test "WarcDate strict UTC validation and leap years" {
  match @header.WarcDate::parse("2024-02-29T23:59:59Z") {
    Ok(d) => {
      assert_eq(d.year, 2024)
      assert_eq(d.month, 2)
      assert_eq(d.day, 29)
      assert_eq(d.to_cdxj_timestamp(), "20240229235959")
      assert_eq(d.to_iso_string(), "2024-02-29T23:59:59Z")
    }
    Err(_) => fail("valid leap date rejected")
  }
  match @header.WarcDate::parse("2026-11-25T12:30:45.123456Z") {
    Ok(d) => {
      assert_eq(d.fraction, Some("123456"))
      assert_eq(d.to_cdxj_timestamp(), "20261125123045")
    }
    Err(_) => fail("WARC 1.1 fractional date rejected")
  }
  assert_true(@header.WarcDate::parse("2025-02-29T00:00:00Z") is Err(_))
  assert_true(@header.WarcDate::parse("2026-04-31T00:00:00Z") is Err(_))
  assert_true(@header.WarcDate::parse("2026-11-25T24:00:00Z") is Err(_))
  assert_true(@header.WarcDate::parse("2026-11-25T00:00:60Z") is Err(_))
  assert_true(@header.WarcDate::parse("2026-11-25T00:00:00+08:00") is Err(_))
  assert_true(@header.WarcDate::parse("2026-11-25T00:00:00.Z") is Err(_))
}

///|
test "WarcHeader parses folded headers case-insensitive getters and round-trips" {
  let raw = b"WARC/1.1\r\nWARC-Type: RESPONSE\r\nWARC-Record-ID: <urn:uuid:11111111-2222-3333-4444-555555555555>\r\nWARC-Date: 2026-11-25T10:00:00Z\r\nWARC-Target-URI: https://example.org/hello\r\nWARC-Concurrent-To: <urn:uuid:aaaa>\r\nWARC-Concurrent-To: <urn:uuid:bbbb>\r\nX-Note: folded\r\n  header\r\n\tvalue\r\nContent-Length: 42"
  match @header.WarcHeader::parse(raw) {
    Ok(h) => {
      assert_eq(h.version, @header.Warc1_1)
      assert_eq(h.warc_type(), Some(@header.Response))
      assert_eq(h.content_length(), Some(42L))
      assert_eq(h.target_uri(), Some("https://example.org/hello"))
      assert_eq(h.concurrent_to(), ["<urn:uuid:aaaa>", "<urn:uuid:bbbb>"])
      assert_eq(h.get("x-note"), Some("folded header value"))
      let ser = h.serialize()
      assert_true(ser.has_suffix(b"\r\n\r\n"))
      let body = ser[0:ser.length() - 4]
      match @header.WarcHeader::parse(body) {
        Ok(h2) => assert_eq(h2.get("x-note"), Some("folded header value"))
        Err(_) => fail("re-parse failed")
      }
    }
    Err(_) => fail("header parse failed")
  }
}

///|
test "WarcHeader error cases and WarcType extension" {
  assert_eq(
    @header.WarcType::parse("custom-type"),
    @header.Extension("custom-type"),
  )
  assert_true(
    @header.WarcHeader::parse(b"HTTP/1.1 200 OK\r\nContent-Length: 0") is Err(_),
  )
  assert_true(
    @header.WarcHeader::parse(b"WARC/1.1\r\n  leading-fold") is Err(_),
  )
  assert_true(
    @header.WarcHeader::parse(b"WARC/1.1\r\nMalformedHeaderLine") is Err(_),
  )
  let h = @header.WarcHeader::new(@header.Warc1_0, [
    ("WARC-Type", "warcinfo"),
    ("Content-Length", "-5"),
  ])
  assert_true(h.parse_content_length() is Err(_))
}

///|
test "WarcVersion parses WARC/1.0 and WARC/1.1" {
  assert_eq(@header.WarcVersion::parse("WARC/1.0"), Ok(@header.Warc1_0))
  assert_eq(@header.WarcVersion::parse("WARC/1.1"), Ok(@header.Warc1_1))
  assert_true(@header.WarcVersion::parse("WARC/2.0") is Err(_))
}

///|
test "WarcVersion parses and serializes pre-ISO WARC/0.17" {
  assert_eq(@header.WarcVersion::parse("WARC/0.17"), Ok(@header.Warc0_17))
  assert_eq(@header.Warc0_17.to_wire_string(), "WARC/0.17")
  let h = @header.WarcHeader::new(@header.Warc0_17, [
    ("WARC-Type", "warcinfo"),
    ("WARC-Record-ID", "<urn:uuid:warc017-1>"),
    ("WARC-Date", "2008-04-30T20:48:25Z"),
    ("Content-Length", "0"),
  ])
  let wire = h.serialize()
  assert_true(wire.has_prefix(b"WARC/0.17\r\n"))
  let body = wire[0:wire.length() - 4]
  match @header.WarcHeader::parse(body) {
    Ok(parsed) => assert_eq(parsed.version, @header.Warc0_17)
    Err(_) => fail("WARC/0.17 header roundtrip failed")
  }
}

///|
test "WarcHeader typed accessors cover optional ISO 28500 fields" {
  let h = @header.WarcHeader::new(@header.Warc1_1, [
    ("WARC-Type", "revisit"),
    ("WARC-Record-ID", "<urn:uuid:rev-1>"),
    ("WARC-Date", "2026-11-25T10:00:00Z"),
    ("WARC-Target-URI", "https://example.org/a"),
    (
      "WARC-Profile", "http://netpreserve.org/warc/1.1/revisit/identical-payload-digest",
    ),
    ("WARC-Refers-To", "<urn:uuid:orig-1>"),
    ("WARC-Truncated", "length"),
    ("WARC-Identified-Payload-Type", "text/html"),
    ("Content-Length", "0"),
  ])
  assert_eq(h.record_id(), Some("<urn:uuid:rev-1>"))
  assert_eq(h.warc_date(), Some("2026-11-25T10:00:00Z"))
  assert_eq(h.refers_to(), Some("<urn:uuid:orig-1>"))
  assert_eq(h.truncated(), Some("length"))
  assert_eq(h.identified_payload_type(), Some("text/html"))
  assert_eq(
    h.profile(),
    Some("http://netpreserve.org/warc/1.1/revisit/identical-payload-digest"),
  )
}

///|
test "WarcHeader segment helpers and without_field remove case-insensitively" {
  let h = @header.WarcHeader::new(@header.Warc1_1, [
    ("WARC-Type", "continuation"),
    ("WARC-Record-ID", "<urn:uuid:orig-1-seg-2>"),
    ("WARC-Date", "2026-11-25T10:00:00Z"),
    ("WARC-Segment-Origin-ID", "<urn:uuid:orig-1>"),
    ("WARC-Segment-Number", "2"),
    ("WARC-Segment-Total-Length", "128"),
    ("Content-Length", "28"),
  ])
  assert_eq(h.segment_number(), Some(2))
  assert_eq(h.segment_origin_id(), Some("<urn:uuid:orig-1>"))
  assert_eq(h.segment_total_length(), Some(128L))
  let stripped = h.without_field("warc-segment-number")
  assert_eq(stripped.segment_number(), None)
  assert_eq(stripped.segment_origin_id(), Some("<urn:uuid:orig-1>"))
  let invalid = @header.WarcHeader::new(@header.Warc1_1, [
    ("WARC-Segment-Number", "abc"),
    ("WARC-Segment-Total-Length", "-1"),
  ])
  assert_eq(invalid.segment_number(), None)
  assert_eq(invalid.segment_total_length(), None)
}

///|
test "WarcHeader rejects embedded empty lines, sanitizes CRLF serialization, and validates 14-digit CDXJ dates" {
  assert_true(
    @header.WarcHeader::parse(
      b"WARC/1.1\r\nWARC-Type: warcinfo\r\n\r\nContent-Length: 0",
    )
    is Err(_),
  )
  let dirty = @header.WarcHeader::new(@header.Warc1_1, [
    ("WARC-Type", "warcinfo\r\nWARC-Fake: injected"),
    ("WARC-Record-ID", "<urn:uuid:crlf-safe>"),
    ("WARC-Date", "2026-11-26T00:00:00Z"),
    ("Content-Length", "0"),
  ])
  let wire = dirty.serialize()
  assert_false(@utf8.decode_lossy(wire).contains("\nWARC-Fake:"))
  let without_end = wire[0:wire.length() - 4]
  match @header.WarcHeader::parse(without_end) {
    Ok(reparsed) => assert_eq(reparsed.get("WARC-Fake"), None)
    Err(_) => fail("expected sanitized header to re-parse safely")
  }
  assert_true(@header.WarcDate::parse_cdxj_timestamp("20240229120000") is Ok(_))
  assert_true(
    @header.WarcDate::parse_cdxj_timestamp("20250229120000") is Err(_),
  )
  assert_true(
    @header.WarcDate::parse_cdxj_timestamp("20269999999999") is Err(_),
  )
  let frac = @header.WarcDate::parse("0987-01-02T03:04:05.123456Z").unwrap()
  assert_eq(frac.to_iso_string(), "0987-01-02T03:04:05.123456Z")
  assert_true(@header.WarcDate::parse("0026-01-02T03:04:05Z") is Ok(_))
  for
    bad in [
      "abcd-01-02T03:04:05Z", "2026-ab-02T03:04:05Z", "2026-01-xxT03:04:05Z", "2026-01-02Tab:04:05Z",
      "2026-01-02T03:ab:05Z", "2026-01-02T03:04:abZ",
    ] {
    assert_true(@header.WarcDate::parse(bad) is Err(@header.InvalidDate(_)))
  }
  for
    bad14 in [
      "abcd0102030405", "2026ab02030405", "202601ab030405", "20260102ab0405", "2026010203ab05",
      "202601020304ab",
    ] {
    assert_true(
      @header.WarcDate::parse_cdxj_timestamp(bad14)
      is Err(@header.InvalidDate(_)),
    )
  }
}

///|
test "WarcHeader with_field and without_field sanitize names, collapse duplicate Content-Length, and block folded header injection" {
  let dirty = @header.WarcHeader::new(@header.Warc1_1, [
    ("WARC-Type", "resource"),
    ("WARC-Record-ID", "<urn:uuid:hdr-smuggle>"),
    ("WARC-Date", "2026-11-28T00:00:00Z"),
    ("Content-Length:", "999"),
    ("Content-Length", "0"),
    (" X-Fold", "injected\u0000line"),
    ("\tTab-Fold", "val"),
    (": \r\n", "drop-empty-name"),
  ])
  let updated = dirty.with_field("Content-Length", "5")
  assert_eq(updated.get_all("Content-Length"), ["5"])
  let wire = updated.serialize()
  let txt = @utf8.decode_lossy(wire)
  assert_false(txt.contains("999"))
  assert_false(txt.contains("drop-empty-name"))
  assert_false(txt.contains("\u0000"))
  let reparsed = @header.WarcHeader::parse(wire[0:wire.length() - 4]).unwrap()
  assert_eq(reparsed.get_all("Content-Length"), ["5"])
  assert_eq(reparsed.get("X-Fold"), Some("injected line"))
  assert_eq(reparsed.get("Tab-Fold"), Some("val"))

  let stripped = dirty.without_field("Content-Length")
  assert_eq(stripped.get_all("Content-Length"), [])
  assert_eq(stripped.get_all("Content-Length:"), [])
}

///|
test "WarcHeader rejects duplicate Content-Length, normalizes WARC/1.0 angle-bracket target_uri, and bounds WarcDate fractional digits" {
  let dup_cl = @header.WarcHeader::new(@header.Warc1_1, [
    ("WARC-Type", "resource"),
    ("WARC-Record-ID", "<urn:uuid:dup-cl>"),
    ("WARC-Date", "2026-12-04T10:00:00Z"),
    ("Content-Length", "5"),
    ("Content-Length", "9999"),
  ])
  assert_true(
    dup_cl.parse_content_length() is Err(@header.InvalidContentLength(_)),
  )
  assert_eq(dup_cl.content_length(), None)

  let wget_hdr = @header.WarcHeader::new(@header.Warc1_0, [
    ("WARC-Type", "response"),
    ("WARC-Record-ID", "<urn:uuid:wget-1>"),
    ("WARC-Date", "2026-12-04T10:00:00Z"),
    ("WARC-Target-URI", "<http://example.org/index.html>"),
    ("WARC-Refers-To-Target-URI", "<http://example.org/old.html>"),
    ("WARC-Refers-To-Date", "2026-12-01T00:00:00Z"),
    ("Content-Length", "0"),
  ])
  assert_eq(wget_hdr.target_uri(), Some("http://example.org/index.html"))
  assert_eq(
    wget_hdr.refers_to_target_uri(),
    Some("http://example.org/old.html"),
  )
  assert_eq(wget_hdr.refers_to_date(), Some("2026-12-01T00:00:00Z"))

  // ISO 28500:2017 §5.4: fractional seconds must be 1..=9 digits
  assert_true(
    @header.WarcDate::parse("2026-12-04T10:00:00.123456789Z") is Ok(_),
  )
  assert_true(
    @header.WarcDate::parse("2026-12-04T10:00:00.1234567890Z")
    is Err(@header.InvalidDate(_)),
  )
}

///|
test "WarcHeader rejects invalid field name tokens, bare LF/CR, and whitespace-padded version lines" {
  // WarcVersion::parse rejects leading/trailing whitespace
  assert_true(
    @header.WarcVersion::parse(" WARC/1.0") is Err(@header.InvalidVersion(_)),
  )
  assert_true(
    @header.WarcVersion::parse("WARC/1.0 ") is Err(@header.InvalidVersion(_)),
  )
  assert_true(
    @header.WarcVersion::parse("WARC/1.1\t") is Err(@header.InvalidVersion(_)),
  )
  assert_true(
    @header.WarcVersion::parse("\rWARC/1.1") is Err(@header.InvalidVersion(_)),
  )
  assert_true(
    @header.WarcHeader::parse(b" WARC/1.1\r\nContent-Length: 0")
    is Err(@header.InvalidVersion(_)),
  )
  assert_true(
    @header.WarcHeader::parse(b"WARC/1.1 \r\nContent-Length: 0")
    is Err(@header.InvalidVersion(_)),
  )

  // Invalid header field-name tokens (NUL, CTL, SP, HT, DEL, separators, empty)
  for
    bad_name in [
      b"WARC/1.1\r\nContent-\x00Length: 0", b"WARC/1.1\r\nContent-Length : 0", b"WARC/1.1\r\nContent-Length\t: 0",
      b"WARC/1.1\r\nX-\x01Bad: 0", b"WARC/1.1\r\nX-\x7fBad: 0", b"WARC/1.1\r\nX(Bad): 0",
      b"WARC/1.1\r\n: 0",
    ] {
    assert_true(
      @header.WarcHeader::parse(bad_name) is Err(@header.InvalidHeaderLine(_)),
    )
  }

  // Strict CRLF enforcement: reject bare LF and bare CR inside header lines/values
  for
    bad_eol in [
      b"WARC/1.1\nContent-Length: 0", b"WARC/1.1\r\nWARC-Type: warcinfo\nContent-Length: 0",
      b"WARC/1.1\r\nWARC-Type: warcinfo\rinjected\r\nContent-Length: 0", b"WARC/1.1\r\nContent-Length: 0\r",
      b"WARC/1.1\r\nContent-Length: 0\n",
    ] {
    assert_true(
      @header.WarcHeader::parse(bad_eol) is Err(@header.InvalidHeaderLine(_)),
    )
  }
}

///|
test "WarcHeader sanitize_header_name enforces RFC 7230 / ISO 28500 token parity across serialize, with_field, and without_field" {
  let dirty = @header.WarcHeader::new(@header.Warc1_1, [
    ("WARC-Type", "resource"),
    ("WARC-Record-ID", "<urn:uuid:a07-01-parity>"),
    ("WARC-Date", "2026-12-07T00:00:00Z"),
    ("Content-Length()", "999"),
    ("Content-Length", "0"),
    ("X(Bad)", "sep1"),
    ("X/Bad", "sep2"),
    ("X-中文", "non-ascii"),
    ("头", "drop-cjk-single"),
    ("()[]/", "drop-all-separators"),
    ("中文", "drop-all-cjk"),
    ("X-Valid_Token!#$%&'*+-.^_`|~", "tchar-ok"),
  ])

  // Direct serialize -> parse round-trip succeeds despite separators and non-ASCII names
  let direct_wire = dirty.serialize()
  let direct_txt = @utf8.decode_lossy(direct_wire)
  assert_false(direct_txt.contains("drop-cjk-single"))
  assert_false(direct_txt.contains("drop-all-separators"))
  assert_false(direct_txt.contains("drop-all-cjk"))
  let direct_parsed = @header.WarcHeader::parse(
    direct_wire[0:direct_wire.length() - 4],
  ).unwrap()
  assert_eq(direct_parsed.get_all("Content-Length"), ["999", "0"])
  assert_eq(direct_parsed.get_all("XBad"), ["sep1", "sep2"])
  assert_eq(direct_parsed.get("X-"), Some("non-ascii"))
  assert_eq(direct_parsed.get("X-Valid_Token!#$%&'*+-.^_`|~"), Some("tchar-ok"))

  // with_field collapses smuggled separator Content-Length() and drops all-illegal names
  let updated = dirty.with_field("Content-Length", "42")
  assert_eq(updated.get_all("Content-Length"), ["42"])
  assert_eq(updated.get_all("Content-Length()"), [])
  let updated_wire = updated.serialize()
  let updated_txt = @utf8.decode_lossy(updated_wire)
  assert_false(updated_txt.contains("999"))
  assert_false(updated_txt.contains("drop-all-separators"))
  assert_false(updated_txt.contains("drop-all-cjk"))
  let updated_parsed = @header.WarcHeader::parse(
    updated_wire[0:updated_wire.length() - 4],
  ).unwrap()
  assert_eq(updated_parsed.get_all("Content-Length"), ["42"])
  assert_eq(updated_parsed.get_all("XBad"), ["sep1", "sep2"])
  assert_eq(updated_parsed.get("X-"), Some("non-ascii"))
  assert_eq(
    updated_parsed.get("X-Valid_Token!#$%&'*+-.^_`|~"),
    Some("tchar-ok"),
  )

  // without_field strips smuggled separator names matching Content-Length too
  let stripped = dirty.without_field("Content-Length")
  assert_eq(stripped.get_all("Content-Length"), [])
  assert_eq(stripped.get_all("Content-Length()"), [])
  let stripped_wire = stripped.serialize()
  let stripped_parsed = @header.WarcHeader::parse(
    stripped_wire[0:stripped_wire.length() - 4],
  ).unwrap()
  assert_eq(stripped_parsed.get_all("Content-Length"), [])
}
