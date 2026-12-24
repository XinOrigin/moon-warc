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
fn hdr_fuzz_str(seed : UInt64, len : Int32, alphabet : String) -> String {
  let mut state = seed
  let (chars, sb) = (alphabet.to_array(), StringBuilder())
  for _ in 0..<len {
    state = hdr_fuzz_next(state)
    sb.write_char(chars[hdr_fuzz_pick(state, chars.length())])
  }
  sb.to_string()
}

///|
fn hdr_fuzz_sanitize_value(value : String) -> String {
  value
  .replace_all(old="\r", new=" ")
  .replace_all(old="\n", new=" ")
  .replace_all(old="\u0000", new=" ")
}

///|
fn hdr_fuzz_sanitize_name(name : String) -> String {
  name
  .to_array()
  .filter_map(fn(ch) {
    let c = ch.to_int()
    let ok = (c >= 48 && c <= 57) ||
      (c >= 65 && c <= 90) ||
      (c >= 97 && c <= 122) ||
      "!#$%&'*+-.^_`|~".contains_char(ch)
    if ok {
      Some(ch.to_string())
    } else {
      None
    }
  })
  .join("")
}

///|
fn pad_test(v : Int32, width : Int32) -> String {
  v.to_string().pad_start(width, '0')
}

///|
fn split_str(s : String) -> Array[String] {
  s.split("\u0002").collect().map(fn(v) { v.to_owned() })
}

///|
fn split_bytes(s : String) -> Array[Bytes] {
  split_str(s).map(fn(v) { @utf8.encode(v) })
}

///|
fn mk_hdr(version : @header.WarcVersion, spec : String) -> @header.WarcHeader {
  let fields : Array[(String, String)] = []
  for pair in split_str(spec) {
    let (k, v) = pair.split_once(":").unwrap()
    fields.push((k.to_owned(), v.to_owned()))
  }
  @header.WarcHeader::new(version, fields)
}

///|
test "header fuzz: random bytes never panic and valid parses round-trip stably" {
  let parse = @header.WarcHeader::parse
  let prefixes : Array[Bytes] = [
    b"", b"WARC/1.1\r\n", b"WARC/1.0\r\n", b"WARC/1.1\r\nX: ", b"WARC/1.1\r\nContent-Length: 0\r\n",
    b"WARC/1.1\r\nX: a\r\n ",
  ]
  for seed in 0..<96 {
    let mut state = (seed.to_uint64() + 1UL) * 0x9e3779b97f4a7c15UL
    state = hdr_fuzz_next(state)
    let len = hdr_fuzz_pick(state, 96)
    let raw = hdr_fuzz_bytes(len, state ^ 0x5a5a5a5a5a5a5a5aUL)
    let candidate = prefixes[seed % prefixes.length()] + raw
    if parse(candidate[:]) is Ok(h) {
      let ser = h.serialize()
      assert_true(ser.length() >= 4)
      assert_eq(ser[ser.length() - 4:ser.length()].to_owned(), b"\r\n\r\n")
      let body = ser[0:ser.length() - 4]
      let h2 = parse(body).unwrap()
      assert_eq((h2.version, h2.fields), (h.version, h.fields))
      let ser2 = h2.serialize()
      assert_eq(ser2, ser)
      let h3 = parse(ser2[0:ser2.length() - 4]).unwrap()
      assert_eq(h3.fields, h.fields)
      assert_true(parse(ser[:]) is Err(_))
    }
  }
}

///|
test "header fuzz: structured random headers serialize/parse idempotent and with_field/without_field invariants" {
  let names = split_str(
    "WARC-Type\u0002warc-type\u0002Content-Length\u0002X-Note\u0002X-Empty\u0002X-Valid_Token!#$%&'*+-.^_`|~\u0002X(Bad)\u0002X/Bad\u0002X-中文\u0002()[]/\u0002中文\u0002Content-Length:\u0002 X-Fold\u0002\tTab-Fold\u0002: \r\n\u0002\u0002X\r\nInjected\u0002X\u0000Null",
  )
  let values = split_str(
    "response\u00020\u0002hello world\u0002  padded  \u0002a\tb\u0002a:b:c\u0002line1\r\nline2\u0002nul\u0000byte\u0002中文值\u0002🚀 emoji\u0002\u0002folded value\u0002\{("x").repeat(40)}",
  )
  let versions : Array[@header.WarcVersion] = [@header.Warc1_0, @header.Warc1_1]
  let parse = @header.WarcHeader::parse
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
    let parsed = parse(ser[0:ser.length() - 4]).unwrap()
    assert_eq(parsed.version, version)
    for pair in parsed.fields {
      let (k, v) = pair
      assert_true(!k.is_empty())
      assert_eq(hdr_fuzz_sanitize_name(k), k)
      assert_false(v.contains("\r") || v.contains("\n") || v.contains("\u0000"))
      assert_eq(v.trim().to_owned(), v)
    }
    let ser2 = parsed.serialize()
    let parsed2 = parse(ser2[0:ser2.length() - 4]).unwrap()
    assert_eq((parsed2.fields, parsed2.serialize()), (parsed.fields, ser2))
    state = hdr_fuzz_next(state)
    let target = names[hdr_fuzz_pick(state, 6)]
    state = hdr_fuzz_next(state)
    let new_value = values[hdr_fuzz_pick(state, values.length())]
    let updated = parsed.with_field(target, new_value)
    assert_eq(updated.get_all(target), [new_value])
    let updated_ser = updated.serialize()
    let up = parse(updated_ser[0:updated_ser.length() - 4]).unwrap()
    let expected = hdr_fuzz_sanitize_value(new_value).trim().to_owned()
    assert_eq(up.get_all(target), [expected])
    assert_eq(updated.with_field(target, new_value).fields, updated.fields)
    let stripped = parsed.without_field(target)
    assert_eq(stripped.get_all(target), [])
    assert_eq(stripped.without_field(target).fields, stripped.fields)
    let stripped_ser = stripped.serialize()
    let sp = parse(stripped_ser[0:stripped_ser.length() - 4]).unwrap()
    assert_eq(sp.get_all(target), [])
    for bad in ["", "()[]/", "中文", "🚀", " \t\r\n"] {
      assert_eq(parsed.with_field(bad, "ignored").fields, parsed.fields)
      assert_eq(parsed.without_field(bad).fields, parsed.fields)
    }
  }
}

///|
test "header fuzz: WarcDate random strings and calendar invariants" {
  let parse = @header.WarcDate::parse
  let pcdxj = @header.WarcDate::parse_cdxj_timestamp
  let alphabet = "0123456789-T:.Z abcXYZé🚀"
  for seed in 0..<160 {
    let mut state = (seed.to_uint64() + 3UL) * 0x94d049bb133111ebUL
    state = hdr_fuzz_next(state)
    let len = hdr_fuzz_pick(state, 34)
    let raw = hdr_fuzz_str(state, len, alphabet)
    if parse(raw) is Ok(d) {
      assert_true(d.year >= 1 && d.year <= 9999)
      assert_true(d.month >= 1 && d.month <= 12)
      assert_true((d.day >= 1 && d.day <= 31) && d.hour >= 0 && d.hour <= 23)
      assert_true(d.minute >= 0 && d.minute <= 59)
      assert_true(d.second >= 0 && d.second <= 59)
      let iso = d.to_iso_string()
      assert_eq(parse(iso), Ok(d))
      let cdxj = d.to_cdxj_timestamp()
      assert_eq(cdxj.length(), 14)
      let d2 = pcdxj(cdxj).unwrap()
      assert_eq((d2.year, d2.month), (d.year, d.month))
      assert_eq((d2.day, d2.hour), (d.day, d.hour))
      assert_eq((d2.minute, d2.second), (d.minute, d.second))
      assert_eq((d2.fraction, d2.to_cdxj_timestamp()), (None, cdxj))
    }
  }
  let years = [1, 4, 100, 400, 1900, 2000, 2024, 2025, 2026, 2100, 2400, 9999]
  for year in years {
    let leap = (year % 4 == 0 && year % 100 != 0) || year % 400 == 0
    for month in 1..<=12 {
      let max_day = match month {
        1 | 3 | 5 | 7 | 8 | 10 | 12 => 31
        4 | 6 | 9 | 11 => 30
        _ => if leap { 29 } else { 28 }
      }
      let (y, m) = (pad_test(year, 4), pad_test(month, 2))
      let ds = pad_test(max_day, 2)
      let iso = "\{y}-\{m}-\{ds}T23:59:59Z"
      let d = parse(iso).unwrap()
      assert_eq(d.to_iso_string(), iso)
      assert_eq(d.to_cdxj_timestamp(), "\{y}\{m}\{ds}235959")
      let bad_day = max_day + 1
      if bad_day <= 31 {
        let bad = "\{y}-\{m}-\{pad_test(bad_day, 2)}T00:00:00Z"
        assert_true(parse(bad) is Err(_))
      }
    }
  }
  let bads = [
    "0000-01-01T00:00:00Z", "2026-00-01T00:00:00Z", "2026-13-01T00:00:00Z", "2026-01-00T00:00:00Z",
    "2026-01-32T00:00:00Z", "2026-01-01T24:00:00Z", "2026-01-01T00:60:00Z", "2026-01-01T00:00:60Z",
    "2026-01-01T00:00:00", "2026-01-01T00:00:00+00:00", "2026-01-01T00:00:00.Z",
    "2026-01-01T00:00:00.1234567890Z", "2026-01-01T00:00:00🚀",
  ]
  bads.each(fn(bad) raise { assert_true(parse(bad) is Err(_)) })
  for seed in 0..<160 {
    let mut state = (seed.to_uint64() + 17UL) * 0xbf58476d1ce4e5b9UL
    let sb = StringBuilder()
    for _ in 0..<14 {
      state = hdr_fuzz_next(state)
      let digit = hdr_fuzz_pick(state, 10)
      sb.write_char((48 + digit).to_byte().to_char())
    }
    let raw = sb.to_string()
    if pcdxj(raw) is Ok(d) {
      assert_eq(d.to_cdxj_timestamp(), raw)
      assert_true(d.month >= 1 && d.month <= 12)
      assert_true(d.day >= 1 && d.day <= 31)
    }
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
  let max = h("9223372036854775807").parse_content_length()
  assert_eq(max, Ok(9223372036854775807L))
  let bads = [
    "", " ", "-1", "+1", "1.0", "1e3", "0x10", "9223372036854775808", "18446744073709551615",
    "999999999999999999999999999999", "5a", "a5",
  ]
  for bad in bads {
    let r = h(bad).parse_content_length()
    assert_true(r is Err(@header.InvalidContentLength(_)))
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
  let s0 = seg("0", "0")
  assert_eq(s0.segment_number(), Some(0))
  let s2 = seg("2", "128")
  assert_eq(s2.segment_number(), Some(2))
  let smax = seg("2147483647", "9223372036854775807")
  assert_eq(smax.segment_number(), Some(2147483647))
  assert_eq(smax.segment_total_length(), Some(9223372036854775807L))
  let sover = seg("2147483648", "9223372036854775808")
  assert_eq(sover.segment_number(), None)
  assert_eq(sover.segment_total_length(), None)
  let sneg = seg("-1", "-1")
  assert_eq((sneg.segment_number(), sneg.segment_total_length()), (None, None))
  let spad = seg(" 2 ", " 128 ")
  assert_eq(spad.segment_number(), Some(2))
  assert_eq(spad.segment_total_length(), Some(128L))
  let sabc = seg("abc", "abc")
  assert_eq((sabc.segment_number(), sabc.segment_total_length()), (None, None))
}

///|
test "header fuzz: folded headers, NUL rejection, and injection sanitization" {
  let parse = @header.WarcHeader::parse
  let folded = b"WARC/1.1\r\nX-Fold: first\r\n  second\r\n\t\r\n\tthird\r\nContent-Length: 0"
  let h = parse(folded).unwrap()
  assert_eq(h.get("X-Fold"), Some("first second third"))
  let ser = h.serialize()
  let reparsed = parse(ser[0:ser.length() - 4]).unwrap()
  assert_eq(reparsed.get("X-Fold"), Some("first second third"))
  assert_eq(reparsed.serialize(), ser)
  let bads = [
    b"WARC/1.1\r\nX-Test: a\x00b\r\nContent-Length: 0", b"WARC/1.1\r\nX-Test: a\r\n \x00folded\r\nContent-Length: 0",
    b"WARC/1.1\r\nX-\x00Test: a\r\nContent-Length: 0", b"WARC/1.1\x00\r\nContent-Length: 0",
  ]
  for bad in bads {
    assert_true(parse(bad) is Err(@header.InvalidHeaderLine(_)))
  }
  let dirty = @header.WarcHeader::new(@header.Warc1_1, [
    ("WARC-Type", "resource\r\nX-Injected: yes"),
    ("X-Nul", "a\u0000b"),
    ("X-Bad\r\nName", "v"),
    ("Content-Length", "0"),
  ])
  let wire = dirty.serialize()
  let txt = @utf8.decode_lossy(wire)
  assert_false(txt.contains("\u0000") || txt.contains("\r\nX-Injected:"))
  let parsed = parse(wire[0:wire.length() - 4]).unwrap()
  assert_eq(parsed.get("X-Injected"), None)
  assert_eq(parsed.get("X-Nul"), Some("a b"))
  assert_eq(parsed.get("X-BadName"), Some("v"))
  assert_eq(parsed.get("Content-Length"), Some("0"))
  let u1 = dirty.with_field("Content-Length()", "9")
  assert_eq(u1.get_all("Content-Length"), ["9"])
  let u2 = dirty.with_field("Content-Length", "7")
  assert_eq(u2.get_all("Content-Length"), ["7"])
  assert_eq(u2.get_all("Content-Length()"), [])
  let stripped = dirty.without_field("Content-Length")
  assert_eq(stripped.get_all("Content-Length"), [])
  assert_eq(stripped.get_all("Content-Length()"), [])
}
