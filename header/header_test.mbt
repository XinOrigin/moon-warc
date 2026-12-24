///|
test "WarcDate strict UTC validation and leap years" {
  let parse = @header.WarcDate::parse
  let d = parse("2024-02-29T23:59:59Z").unwrap()
  assert_eq((d.year, d.month, d.day), (2024, 2, 29))
  assert_eq(d.to_cdxj_timestamp(), "20240229235959")
  assert_eq(d.to_iso_string(), "2024-02-29T23:59:59Z")
  let f = parse("2026-11-25T12:30:45.123456Z").unwrap()
  assert_eq(f.fraction, Some("123456"))
  assert_eq(f.to_cdxj_timestamp(), "20261125123045")
  let bads = split_str(
    "2025-02-29T00:00:00Z\u00022026-04-31T00:00:00Z\u00022026-11-25T24:00:00Z\u00022026-11-25T00:00:60Z\u00022026-11-25T00:00:00+08:00\u00022026-11-25T00:00:00.Z",
  )
  bads.each(fn(bad) raise { assert_true(parse(bad) is Err(_)) })
}

///|
test "WarcHeader parses folded headers case-insensitive getters and round-trips" {
  let raw = b"WARC/1.1\r\nWARC-Type: RESPONSE\r\nWARC-Record-ID: <urn:uuid:11111111-2222-3333-4444-555555555555>\r\nWARC-Date: 2026-11-25T10:00:00Z\r\nWARC-Target-URI: https://example.org/hello\r\nWARC-Concurrent-To: <urn:uuid:aaaa>\r\nWARC-Concurrent-To: <urn:uuid:bbbb>\r\nX-Note: folded\r\n  header\r\n\tvalue\r\nContent-Length: 42"
  let parse = @header.WarcHeader::parse
  let h = parse(raw).unwrap()
  assert_eq(h.version, @header.Warc1_1)
  assert_eq(h.warc_type(), Some(@header.Response))
  assert_eq(h.content_length(), Some(42L))
  assert_eq(h.target_uri(), Some("https://example.org/hello"))
  assert_eq(h.concurrent_to(), ["<urn:uuid:aaaa>", "<urn:uuid:bbbb>"])
  assert_eq(h.get("x-note"), Some("folded header value"))
  let ser = h.serialize()
  assert_true(ser.has_suffix(b"\r\n\r\n"))
  let h2 = parse(ser[0:ser.length() - 4]).unwrap()
  assert_eq(h2.get("x-note"), Some("folded header value"))
}

///|
test "WarcHeader error cases and WarcType extension" {
  let tp = @header.WarcType::parse
  assert_true(tp("custom-type") is @header.Extension("custom-type"))
  let parse = @header.WarcHeader::parse
  let bads = split_bytes(
    "HTTP/1.1 200 OK\r\nContent-Length: 0\u0002WARC/1.1\r\n  leading-fold\u0002WARC/1.1\r\nMalformedHeaderLine",
  )
  bads.each(fn(bad) raise { assert_true(parse(bad) is Err(_)) })
  let h = mk_hdr(@header.Warc1_0, "WARC-Type:warcinfo\u0002Content-Length:-5")
  assert_true(h.parse_content_length() is Err(_))
}

///|
test "WarcVersion parses WARC/1.0 and WARC/1.1" {
  let p = @header.WarcVersion::parse
  assert_eq(p("WARC/1.0"), Ok(@header.Warc1_0))
  assert_eq(p("WARC/1.1"), Ok(@header.Warc1_1))
  assert_true(p("WARC/2.0") is Err(_))
}

///|
test "WarcVersion parses and serializes pre-ISO WARC/0.17" {
  assert_eq(@header.WarcVersion::parse("WARC/0.17"), Ok(@header.Warc0_17))
  assert_eq(@header.Warc0_17.to_wire_string(), "WARC/0.17")
  let h = mk_hdr(
    @header.Warc0_17,
    "WARC-Type:warcinfo\u0002WARC-Record-ID:<urn:uuid:warc017-1>\u0002WARC-Date:2008-04-30T20:48:25Z\u0002Content-Length:0",
  )
  let wire = h.serialize()
  assert_true(wire.has_prefix(b"WARC/0.17\r\n"))
  let body = wire[0:wire.length() - 4]
  assert_eq(@header.WarcHeader::parse(body).unwrap().version, @header.Warc0_17)
}

///|
test "WarcHeader typed accessors cover optional ISO 28500 fields" {
  let h = mk_hdr(
    @header.Warc1_1,
    "WARC-Type:revisit\u0002WARC-Record-ID:<urn:uuid:rev-1>\u0002WARC-Date:2026-11-25T10:00:00Z\u0002WARC-Target-URI:https://example.org/a\u0002WARC-Profile:http://netpreserve.org/warc/1.1/revisit/identical-payload-digest\u0002WARC-Refers-To:<urn:uuid:orig-1>\u0002WARC-Truncated:length\u0002WARC-Identified-Payload-Type:text/html\u0002Content-Length:0",
  )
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
  let h = mk_hdr(
    @header.Warc1_1,
    "WARC-Type:continuation\u0002WARC-Record-ID:<urn:uuid:orig-1-seg-2>\u0002WARC-Date:2026-11-25T10:00:00Z\u0002WARC-Segment-Origin-ID:<urn:uuid:orig-1>\u0002WARC-Segment-Number:2\u0002WARC-Segment-Total-Length:128\u0002Content-Length:28",
  )
  assert_eq(h.segment_number(), Some(2))
  assert_eq(h.segment_origin_id(), Some("<urn:uuid:orig-1>"))
  assert_eq(h.segment_total_length(), Some(128L))
  let stripped = h.without_field("warc-segment-number")
  assert_eq(stripped.segment_number(), None)
  assert_eq(stripped.segment_origin_id(), Some("<urn:uuid:orig-1>"))
  let invalid = mk_hdr(
    @header.Warc1_1,
    "WARC-Segment-Number:abc\u0002WARC-Segment-Total-Length:-1",
  )
  assert_eq(invalid.segment_number(), None)
  assert_eq(invalid.segment_total_length(), None)
}

///|
test "WarcHeader rejects embedded empty lines, sanitizes CRLF serialization, and validates 14-digit CDXJ dates" {
  let parse = @header.WarcHeader::parse
  let raw = b"WARC/1.1\r\nWARC-Type: warcinfo\r\n\r\nContent-Length: 0"
  assert_true(parse(raw) is Err(_))
  let dirty = mk_hdr(
    @header.Warc1_1,
    "WARC-Type:warcinfo\r\nWARC-Fake: injected\u0002WARC-Record-ID:<urn:uuid:crlf-safe>\u0002WARC-Date:2026-11-26T00:00:00Z\u0002Content-Length:0",
  )
  let wire = dirty.serialize()
  assert_false(@utf8.decode_lossy(wire).contains("\nWARC-Fake:"))
  let reparsed = parse(wire[0:wire.length() - 4]).unwrap()
  assert_eq(reparsed.get("WARC-Fake"), None)
  let pdate = @header.WarcDate::parse
  let pcdxj = @header.WarcDate::parse_cdxj_timestamp
  assert_true(pcdxj("20240229120000") is Ok(_))
  for bad in split_str("20250229120000\u000220269999999999") {
    assert_true(pcdxj(bad) is Err(_))
  }
  let frac = pdate("0987-01-02T03:04:05.123456Z").unwrap()
  assert_eq(frac.to_iso_string(), "0987-01-02T03:04:05.123456Z")
  assert_true(pdate("0026-01-02T03:04:05Z") is Ok(_))
  let bad_dates = split_str(
    "abcd-01-02T03:04:05Z\u00022026-ab-02T03:04:05Z\u00022026-01-xxT03:04:05Z\u00022026-01-02Tab:04:05Z\u00022026-01-02T03:ab:05Z\u00022026-01-02T03:04:abZ",
  )
  for bad in bad_dates {
    assert_true(pdate(bad) is Err(@header.InvalidDate(_)))
  }
  let bad14 = split_str(
    "abcd0102030405\u00022026ab02030405\u0002202601ab030405\u000220260102ab0405\u00022026010203ab05\u0002202601020304ab",
  )
  bad14.each(fn(bad) raise {
    assert_true(pcdxj(bad) is Err(@header.InvalidDate(_)))
  })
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
  let dup_cl = mk_hdr(
    @header.Warc1_1,
    "WARC-Type:resource\u0002WARC-Record-ID:<urn:uuid:dup-cl>\u0002WARC-Date:2026-12-04T10:00:00Z\u0002Content-Length:5\u0002Content-Length:9999",
  )
  assert_true(
    dup_cl.parse_content_length() is Err(@header.InvalidContentLength(_)),
  )
  assert_eq(dup_cl.content_length(), None)
  let wget_hdr = mk_hdr(
    @header.Warc1_0,
    "WARC-Type:response\u0002WARC-Record-ID:<urn:uuid:wget-1>\u0002WARC-Date:2026-12-04T10:00:00Z\u0002WARC-Target-URI:<http://example.org/index.html>\u0002WARC-Refers-To-Target-URI:<http://example.org/old.html>\u0002WARC-Refers-To-Date:2026-12-01T00:00:00Z\u0002Content-Length:0",
  )
  assert_eq(wget_hdr.target_uri(), Some("http://example.org/index.html"))
  assert_eq(
    wget_hdr.refers_to_target_uri(),
    Some("http://example.org/old.html"),
  )
  assert_eq(wget_hdr.refers_to_date(), Some("2026-12-01T00:00:00Z"))
  let pdate = @header.WarcDate::parse
  assert_true(pdate("2026-12-04T10:00:00.123456789Z") is Ok(_))
  assert_true(
    pdate("2026-12-04T10:00:00.1234567890Z") is Err(@header.InvalidDate(_)),
  )
}

///|
test "WarcHeader rejects invalid field name tokens, bare LF/CR, and whitespace-padded version lines" {
  let pv = @header.WarcVersion::parse
  for
    bad in split_str(" WARC/1.0\u0002WARC/1.0 \u0002WARC/1.1\t\u0002\rWARC/1.1") {
    assert_true(pv(bad) is Err(@header.InvalidVersion(_)))
  }
  let parse = @header.WarcHeader::parse
  let bad_ver = split_bytes(
    " WARC/1.1\r\nContent-Length: 0\u0002WARC/1.1 \r\nContent-Length: 0",
  )
  for bad in bad_ver {
    assert_true(parse(bad) is Err(@header.InvalidVersion(_)))
  }
  let bads = split_bytes(
    "WARC/1.1\r\nContent-\u0000Length: 0\u0002WARC/1.1\r\nContent-Length : 0\u0002WARC/1.1\r\nContent-Length\t: 0\u0002WARC/1.1\r\nX-\u0001Bad: 0\u0002WARC/1.1\r\nX-\u007fBad: 0\u0002WARC/1.1\r\nX(Bad): 0\u0002WARC/1.1\r\n: 0\u0002WARC/1.1\nContent-Length: 0\u0002WARC/1.1\r\nWARC-Type: warcinfo\nContent-Length: 0\u0002WARC/1.1\r\nWARC-Type: warcinfo\rinjected\r\nContent-Length: 0\u0002WARC/1.1\r\nContent-Length: 0\r\u0002WARC/1.1\r\nContent-Length: 0\n",
  )
  for bad in bads {
    assert_true(parse(bad) is Err(@header.InvalidHeaderLine(_)))
  }
}

///|
test "WarcHeader sanitize_header_name enforces RFC 7230 / ISO 28500 token parity across serialize, with_field, and without_field" {
  let dirty = mk_hdr(
    @header.Warc1_1,
    "WARC-Type:resource\u0002WARC-Record-ID:<urn:uuid:a07-01-parity>\u0002WARC-Date:2026-12-07T00:00:00Z\u0002Content-Length():999\u0002Content-Length:0\u0002X(Bad):sep1\u0002X/Bad:sep2\u0002X-中文:non-ascii\u0002头:drop-cjk-single\u0002()[]/:drop-all-separators\u0002中文:drop-all-cjk\u0002X-Valid_Token!#$%&'*+-.^_`|~:tchar-ok",
  )
  let (parse, direct_wire) = (@header.WarcHeader::parse, dirty.serialize())
  let direct_txt = @utf8.decode_lossy(direct_wire)
  assert_false(direct_txt.contains("drop-cjk-single"))
  assert_false(direct_txt.contains("drop-all-separators"))
  assert_false(direct_txt.contains("drop-all-cjk"))
  let direct_parsed = parse(direct_wire[0:direct_wire.length() - 4]).unwrap()
  assert_eq(direct_parsed.get_all("Content-Length"), ["999", "0"])
  assert_eq(direct_parsed.get_all("XBad"), ["sep1", "sep2"])
  assert_eq(direct_parsed.get("X-"), Some("non-ascii"))
  assert_eq(direct_parsed.get("X-Valid_Token!#$%&'*+-.^_`|~"), Some("tchar-ok"))
  let updated = dirty.with_field("Content-Length", "42")
  assert_eq(updated.get_all("Content-Length"), ["42"])
  assert_eq(updated.get_all("Content-Length()"), [])
  let updated_wire = updated.serialize()
  let updated_txt = @utf8.decode_lossy(updated_wire)
  assert_false(updated_txt.contains("999"))
  assert_false(updated_txt.contains("drop-all-separators"))
  assert_false(updated_txt.contains("drop-all-cjk"))
  let updated_parsed = parse(updated_wire[0:updated_wire.length() - 4]).unwrap()
  assert_eq(updated_parsed.get_all("Content-Length"), ["42"])
  assert_eq(updated_parsed.get_all("XBad"), ["sep1", "sep2"])
  assert_eq(updated_parsed.get("X-"), Some("non-ascii"))
  assert_eq(
    updated_parsed.get("X-Valid_Token!#$%&'*+-.^_`|~"),
    Some("tchar-ok"),
  )
  let stripped = dirty.without_field("Content-Length")
  assert_eq(stripped.get_all("Content-Length"), [])
  assert_eq(stripped.get_all("Content-Length()"), [])
  let stripped_wire = stripped.serialize()
  let stripped_parsed = parse(stripped_wire[0:stripped_wire.length() - 4]).unwrap()
  assert_eq(stripped_parsed.get_all("Content-Length"), [])
}
