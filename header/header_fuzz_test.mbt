///|
fn hdr_fuzz_next(state : UInt64) -> UInt64 {
  state * 6364136223846793005UL + 1442695040888963407UL
}

///|
fn hdr_fuzz_bytes(len : Int32, seed : UInt64) -> Bytes {
  let mut state = seed
  Bytes::makei(len, fn(_i) {
    state = hdr_fuzz_next(state)
    ((state >> 33) & 0xffUL).to_int().to_byte()
  })
}

///|
fn hdr_fuzz_pick(state : UInt64, n : Int32) -> Int32 {
  ((state >> 33).to_int() % n + n) % n
}

///|
fn hdr_fuzz_sanitize_value(value : String) -> String {
  let sb = StringBuilder()
  for ch in value {
    if ch == '\r' || ch == '\n' || ch.to_int() == 0 {
      sb.write_char(' ')
    } else {
      sb.write_char(ch)
    }
  }
  sb.to_string()
}

///|
fn hdr_fuzz_sanitize_name(name : String) -> String {
  let sb = StringBuilder()
  for ch in name {
    let c = ch.to_int()
    let ok = (c >= 48 && c <= 57) ||
      (c >= 65 && c <= 90) ||
      (c >= 97 && c <= 122) ||
      c == 33 ||
      c == 35 ||
      c == 36 ||
      c == 37 ||
      c == 38 ||
      c == 39 ||
      c == 42 ||
      c == 43 ||
      c == 45 ||
      c == 46 ||
      c == 94 ||
      c == 95 ||
      c == 96 ||
      c == 124 ||
      c == 126
    if ok {
      sb.write_char(ch)
    }
  }
  sb.to_string()
}

///|
test "header fuzz: random bytes never panic and valid parses round-trip stably" {
  let prefixes : Array[Bytes] = [
    b"", b"WARC/1.1\r\n", b"WARC/1.0\r\n", b"WARC/1.1\r\nX: ", b"WARC/1.1\r\nContent-Length: 0\r\n",
    b"WARC/1.1\r\nX: a\r\n ",
  ]
  for seed in 0..<96 {
    let mut state = (seed.to_uint64() + 1UL) * 0x9e3779b97f4a7c15UL
    state = hdr_fuzz_next(state)
    let len = hdr_fuzz_pick(state, 96)
    let raw = hdr_fuzz_bytes(len, state ^ 0x5a5a5a5a5a5a5a5aUL)
    let prefix = prefixes[seed % prefixes.length()]
    let candidate = prefix + raw
    match @header.WarcHeader::parse(candidate[:]) {
      Ok(h) => {
        let ser = h.serialize()
        assert_true(ser.length() >= 4)
        assert_eq(ser[ser.length() - 4:ser.length()].to_owned(), b"\r\n\r\n")
        let body = ser[0:ser.length() - 4]
        match @header.WarcHeader::parse(body) {
          Ok(h2) => {
            assert_eq(h2.version, h.version)
            assert_eq(h2.fields, h.fields)
            let ser2 = h2.serialize()
            assert_eq(ser2, ser)
            match @header.WarcHeader::parse(ser2[0:ser2.length() - 4]) {
              Ok(h3) => assert_eq(h3.fields, h.fields)
              Err(_) => fail("second re-parse failed")
            }
          }
          Err(_) => fail("serialized header failed to re-parse")
        }
        // Parsing a header block that still includes the terminating blank line must fail.
        assert_true(@header.WarcHeader::parse(ser[:]) is Err(_))
      }
      Err(_) => ()
    }
  }
}

///|
test "header fuzz: structured random headers serialize/parse idempotent and with_field/without_field invariants" {
  let names : Array[String] = [
    "WARC-Type", "warc-type", "Content-Length", "X-Note", "X-Empty", "X-Valid_Token!#$%&'*+-.^_`|~",
    "X(Bad)", "X/Bad", "X-中文", "()[]/", "中文", "Content-Length:", " X-Fold",
    "\tTab-Fold", ": \r\n", "", "X\r\nInjected", "X\u0000Null",
  ]
  let values : Array[String] = [
    "response",
    "0",
    "hello world",
    "  padded  ",
    "a\tb",
    "a:b:c",
    "line1\r\nline2",
    "nul\u0000byte",
    "中文值",
    "🚀 emoji",
    "",
    "folded value",
    "x".repeat(40),
  ]
  let versions : Array[@header.WarcVersion] = [@header.Warc1_0, @header.Warc1_1]
  for seed in 0..<64 {
    let mut state = (seed.to_uint64() + 11UL) * 0xbf58476d1ce4e5b9UL
    state = hdr_fuzz_next(state)
    let field_count = hdr_fuzz_pick(state, 7)
    let fields : Array[(String, String)] = []
    for _ in 0..<field_count {
      state = hdr_fuzz_next(state)
      let name = names[hdr_fuzz_pick(state, names.length())]
      state = hdr_fuzz_next(state)
      let value = values[hdr_fuzz_pick(state, values.length())]
      fields.push((name, value))
    }
    let version = versions[seed % versions.length()]
    let h = @header.WarcHeader::new(version, fields)
    let ser = h.serialize()
    let body = ser[0:ser.length() - 4]
    let parsed = match @header.WarcHeader::parse(body) {
      Ok(p) => p
      Err(_) => fail("serialized structured header failed to parse")
    }
    assert_eq(parsed.version, version)
    // Every parsed field name is a valid non-empty token and values are trimmed/sanitized.
    for pair in parsed.fields {
      let (k, v) = pair
      assert_true(!k.is_empty())
      assert_eq(hdr_fuzz_sanitize_name(k), k)
      assert_false(v.contains("\r"))
      assert_false(v.contains("\n"))
      assert_false(v.contains("\u0000"))
      assert_eq(v.trim().to_owned(), v)
    }
    let ser2 = parsed.serialize()
    let parsed2 = @header.WarcHeader::parse(ser2[0:ser2.length() - 4]).unwrap()
    assert_eq(parsed2.fields, parsed.fields)
    assert_eq(parsed2.serialize(), ser2)

    // with_field replaces all case-insensitive matches and appends when absent.
    state = hdr_fuzz_next(state)
    let target = names[hdr_fuzz_pick(state, 6)]
    state = hdr_fuzz_next(state)
    let new_value = values[hdr_fuzz_pick(state, values.length())]
    let updated = parsed.with_field(target, new_value)
    assert_eq(updated.get_all(target), [new_value])
    let updated_ser = updated.serialize()
    let updated_parsed = @header.WarcHeader::parse(
      updated_ser[0:updated_ser.length() - 4],
    ).unwrap()
    assert_eq(updated_parsed.get_all(target), [
      hdr_fuzz_sanitize_value(new_value).trim().to_owned(),
    ])
    let updated_twice = updated.with_field(target, new_value)
    assert_eq(updated_twice.fields, updated.fields)

    // without_field removes all case-insensitive matches and is idempotent.
    let stripped = parsed.without_field(target)
    assert_eq(stripped.get_all(target), [])
    let stripped_twice = stripped.without_field(target)
    assert_eq(stripped_twice.fields, stripped.fields)
    let stripped_ser = stripped.serialize()
    let stripped_parsed = @header.WarcHeader::parse(
      stripped_ser[0:stripped_ser.length() - 4],
    ).unwrap()
    assert_eq(stripped_parsed.get_all(target), [])

    // Invalid/empty names are ignored by with_field/without_field.
    for bad in ["", "()[]/", "中文", "🚀", " \t\r\n"] {
      let same = parsed.with_field(bad, "ignored")
      assert_eq(same.fields, parsed.fields)
      let same2 = parsed.without_field(bad)
      assert_eq(same2.fields, parsed.fields)
    }
  }
}

///|
test "header fuzz: WarcDate random strings and calendar invariants" {
  let alphabet = "0123456789-T:.Z abcXYZé🚀"
  for seed in 0..<160 {
    let mut state = (seed.to_uint64() + 3UL) * 0x94d049bb133111ebUL
    state = hdr_fuzz_next(state)
    let len = hdr_fuzz_pick(state, 34)
    let sb = StringBuilder()
    for _ in 0..<len {
      state = hdr_fuzz_next(state)
      let idx = hdr_fuzz_pick(state, alphabet.length())
      sb.write_char(Int32::unsafe_to_char(alphabet[idx].to_int()))
    }
    let raw = sb.to_string()
    match @header.WarcDate::parse(raw) {
      Ok(d) => {
        assert_true(d.year >= 1 && d.year <= 9999)
        assert_true(d.month >= 1 && d.month <= 12)
        assert_true(d.day >= 1 && d.day <= 31)
        assert_true(d.hour >= 0 && d.hour <= 23)
        assert_true(d.minute >= 0 && d.minute <= 59)
        assert_true(d.second >= 0 && d.second <= 59)
        let iso = d.to_iso_string()
        assert_eq(@header.WarcDate::parse(iso), Ok(d))
        let cdxj = d.to_cdxj_timestamp()
        assert_eq(cdxj.length(), 14)
        match @header.WarcDate::parse_cdxj_timestamp(cdxj) {
          Ok(d2) => {
            assert_eq(d2.year, d.year)
            assert_eq(d2.month, d.month)
            assert_eq(d2.day, d.day)
            assert_eq(d2.hour, d.hour)
            assert_eq(d2.minute, d.minute)
            assert_eq(d2.second, d.second)
            assert_eq(d2.fraction, None)
            assert_eq(d2.to_cdxj_timestamp(), cdxj)
          }
          Err(_) => fail("valid date produced invalid CDXJ timestamp")
        }
      }
      Err(_) => ()
    }
  }
  // Valid calendar dates round-trip through ISO and CDXJ forms.
  let years = [1, 4, 100, 400, 1900, 2000, 2024, 2025, 2026, 2100, 2400, 9999]
  for year in years {
    for month in 1..<=12 {
      let max_day = match month {
        1 | 3 | 5 | 7 | 8 | 10 | 12 => 31
        4 | 6 | 9 | 11 => 30
        _ =>
          if (year % 4 == 0 && year % 100 != 0) || year % 400 == 0 {
            29
          } else {
            28
          }
      }
      let day = if max_day == 31 { 31 } else { max_day }
      let iso = pad4_test(year) +
        "-" +
        pad2_test(month) +
        "-" +
        pad2_test(day) +
        "T23:59:59Z"
      match @header.WarcDate::parse(iso) {
        Ok(d) => {
          assert_eq(d.to_iso_string(), iso)
          assert_eq(
            d.to_cdxj_timestamp(),
            pad4_test(year) + pad2_test(month) + pad2_test(day) + "235959",
          )
        }
        Err(_) => fail("valid calendar date rejected: \{iso}")
      }
      // One day past the month end must be rejected.
      let bad_day = max_day + 1
      if bad_day <= 31 {
        let bad = pad4_test(year) +
          "-" +
          pad2_test(month) +
          "-" +
          pad2_test(bad_day) +
          "T00:00:00Z"
        assert_true(@header.WarcDate::parse(bad) is Err(_))
      }
    }
  }
  for
    bad in [
      "0000-01-01T00:00:00Z", "2026-00-01T00:00:00Z", "2026-13-01T00:00:00Z", "2026-01-00T00:00:00Z",
      "2026-01-32T00:00:00Z", "2026-01-01T24:00:00Z", "2026-01-01T00:60:00Z", "2026-01-01T00:00:60Z",
      "2026-01-01T00:00:00", "2026-01-01T00:00:00+00:00", "2026-01-01T00:00:00.Z",
      "2026-01-01T00:00:00.1234567890Z", "2026-01-01T00:00:00🚀",
    ] {
    assert_true(@header.WarcDate::parse(bad) is Err(_))
  }
  // Random 14-digit CDXJ timestamps: Ok iff valid calendar.
  for seed in 0..<160 {
    let mut state = (seed.to_uint64() + 17UL) * 0xbf58476d1ce4e5b9UL
    let sb = StringBuilder()
    for _ in 0..<14 {
      state = hdr_fuzz_next(state)
      let digit = hdr_fuzz_pick(state, 10)
      sb.write_char(Int32::unsafe_to_char(48 + digit))
    }
    let raw = sb.to_string()
    match @header.WarcDate::parse_cdxj_timestamp(raw) {
      Ok(d) => {
        assert_eq(d.to_cdxj_timestamp(), raw)
        assert_true(d.month >= 1 && d.month <= 12)
        assert_true(d.day >= 1 && d.day <= 31)
      }
      Err(_) => ()
    }
  }
}

///|
fn pad2_test(v : Int32) -> String {
  if v < 10 {
    "0" + v.to_string()
  } else {
    v.to_string()
  }
}

///|
fn pad4_test(v : Int32) -> String {
  if v < 10 {
    "000" + v.to_string()
  } else if v < 100 {
    "00" + v.to_string()
  } else if v < 1000 {
    "0" + v.to_string()
  } else {
    v.to_string()
  }
}

///|
test "header fuzz: Content-Length and segment numeric parsing boundaries" {
  let h = fn(v : String) {
    @header.WarcHeader::new(@header.Warc1_1, [
      ("WARC-Type", "resource"),
      ("Content-Length", v),
    ])
  }
  assert_eq(h("0").parse_content_length(), Ok(0L))
  assert_eq(h("0000").parse_content_length(), Ok(0L))
  assert_eq(h("0005").parse_content_length(), Ok(5L))
  assert_eq(h(" 5 ").parse_content_length(), Ok(5L))
  assert_eq(
    h("9223372036854775807").parse_content_length(),
    Ok(9223372036854775807L),
  )
  for
    bad in [
      "", " ", "-1", "+1", "1.0", "1e3", "0x10", "9223372036854775808", "18446744073709551615",
      "999999999999999999999999999999", "5a", "a5",
    ] {
    assert_true(
      h(bad).parse_content_length() is Err(@header.InvalidContentLength(_)),
    )
  }
  let missing = @header.WarcHeader::new(@header.Warc1_1, [
    ("WARC-Type", "resource"),
  ])
  assert_true(
    missing.parse_content_length() is Err(@header.MissingRequiredHeader(_)),
  )
  let dup = @header.WarcHeader::new(@header.Warc1_1, [
    ("Content-Length", "5"),
    ("content-length", "5"),
  ])
  assert_true(
    dup.parse_content_length() is Err(@header.InvalidContentLength(_)),
  )
  assert_eq(dup.content_length(), None)

  let seg = fn(n : String, total : String) {
    @header.WarcHeader::new(@header.Warc1_1, [
      ("WARC-Segment-Number", n),
      ("WARC-Segment-Total-Length", total),
    ])
  }
  assert_eq(seg("0", "0").segment_number(), Some(0))
  assert_eq(seg("2", "128").segment_number(), Some(2))
  assert_eq(
    seg("2147483647", "9223372036854775807").segment_number(),
    Some(2147483647),
  )
  assert_eq(
    seg("2147483647", "9223372036854775807").segment_total_length(),
    Some(9223372036854775807L),
  )
  assert_eq(seg("2147483648", "9223372036854775808").segment_number(), None)
  assert_eq(
    seg("2147483648", "9223372036854775808").segment_total_length(),
    None,
  )
  assert_eq(seg("-1", "-1").segment_number(), None)
  assert_eq(seg("-1", "-1").segment_total_length(), None)
  assert_eq(seg(" 2 ", " 128 ").segment_number(), Some(2))
  assert_eq(seg(" 2 ", " 128 ").segment_total_length(), Some(128L))
  assert_eq(seg("abc", "abc").segment_number(), None)
  assert_eq(seg("abc", "abc").segment_total_length(), None)
}

///|
test "header fuzz: folded headers, NUL rejection, and injection sanitization" {
  // Folded continuation lines merge with single spaces and round-trip stably.
  let folded = b"WARC/1.1\r\nX-Fold: first\r\n  second\r\n\t\r\n\tthird\r\nContent-Length: 0"
  match @header.WarcHeader::parse(folded) {
    Ok(h) => {
      assert_eq(h.get("X-Fold"), Some("first second third"))
      let ser = h.serialize()
      let reparsed = @header.WarcHeader::parse(ser[0:ser.length() - 4]).unwrap()
      assert_eq(reparsed.get("X-Fold"), Some("first second third"))
      assert_eq(reparsed.serialize(), ser)
    }
    Err(_) => fail("folded header parse failed")
  }
  // NUL bytes anywhere in a header line are rejected (parse/serialize round-trip safety).
  for
    bad in [
      b"WARC/1.1\r\nX-Test: a\x00b\r\nContent-Length: 0", b"WARC/1.1\r\nX-Test: a\r\n \x00folded\r\nContent-Length: 0",
      b"WARC/1.1\r\nX-\x00Test: a\r\nContent-Length: 0", b"WARC/1.1\x00\r\nContent-Length: 0",
    ] {
    assert_true(
      @header.WarcHeader::parse(bad) is Err(@header.InvalidHeaderLine(_)),
    )
  }
  // Constructed headers with CR/LF/NUL in values or invalid names serialize safely.
  let dirty = @header.WarcHeader::new(@header.Warc1_1, [
    ("WARC-Type", "resource\r\nX-Injected: yes"),
    ("X-Nul", "a\u0000b"),
    ("X-Bad\r\nName", "v"),
    ("Content-Length", "0"),
  ])
  let wire = dirty.serialize()
  let txt = @utf8.decode_lossy(wire)
  assert_false(txt.contains("\u0000"))
  assert_false(txt.contains("\r\nX-Injected:"))
  let parsed = @header.WarcHeader::parse(wire[0:wire.length() - 4]).unwrap()
  assert_eq(parsed.get("X-Injected"), None)
  assert_eq(parsed.get("X-Nul"), Some("a b"))
  assert_eq(parsed.get("X-BadName"), Some("v"))
  assert_eq(parsed.get("Content-Length"), Some("0"))
  // with_field sanitizes the name and collapses duplicate/smuggled Content-Length.
  let updated = dirty.with_field("Content-Length()", "9")
  assert_eq(updated.get_all("Content-Length"), ["9"])
  let updated2 = dirty.with_field("Content-Length", "7")
  assert_eq(updated2.get_all("Content-Length"), ["7"])
  assert_eq(updated2.get_all("Content-Length()"), [])
  let stripped = dirty.without_field("Content-Length")
  assert_eq(stripped.get_all("Content-Length"), [])
  assert_eq(stripped.get_all("Content-Length()"), [])
}
