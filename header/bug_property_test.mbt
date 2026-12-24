///|
fn bugprop_hdr_next(state : UInt64) -> UInt64 {
  state * 6364136223846793005UL + 1442695040888963407UL
}

///|
fn bugprop_hdr_pick(state : UInt64, n : Int32) -> Int32 {
  if n <= 0 {
    0
  } else {
    ((state >> 33) & 0x7fffffffUL).to_int() % n
  }
}

///|
fn bugprop_hdr_str(seed : UInt64, max_len : Int32, charset : String) -> String {
  let mut state = seed
  state = bugprop_hdr_next(state)
  let len = bugprop_hdr_pick(state, max_len + 1)
  let sb = StringBuilder()
  for _ in 0..<len {
    state = bugprop_hdr_next(state)
    let idx = bugprop_hdr_pick(state, charset.length())
    sb.write_char(charset[idx].to_int().to_char().unwrap())
  }
  sb.to_string()
}

///|
fn bugprop_hdr_pad2(v : Int32) -> String {
  if v < 10 {
    "0" + v.to_string()
  } else {
    v.to_string()
  }
}

///|
fn bugprop_hdr_pad4(v : Int32) -> String {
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
fn bugprop_hdr_is_token_char(c : Int32) -> Bool {
  (c >= 48 && c <= 57) ||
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
}

///|
fn bugprop_hdr_sanitize_name(s : String) -> String {
  let sb = StringBuilder()
  for ch in s {
    if bugprop_hdr_is_token_char(ch.to_int()) {
      sb.write_char(ch)
    }
  }
  sb.to_string()
}

///|
fn bugprop_hdr_parse(
  s : String,
) -> Result[@header.WarcHeader, @header.HeaderError] {
  @header.WarcHeader::parse(@utf8.encode(s)[:])
}

///|
fn bugprop_hdr_insert(s : String, pos : Int32, ch : Char) -> String {
  let sb = StringBuilder()
  sb.write_string(s[0:pos].to_owned())
  sb.write_char(ch)
  sb.write_string(s[pos:s.length()].to_owned())
  sb.to_string()
}

///|
test "bug v0.8.2 P0-1: duplicate Content-Length rejected by parse_content_length" {
  let names = [
    "Content-Length", "content-length", "CONTENT-LENGTH", "Content-length",
  ]
  for seed in 0..<32 {
    let mut state = (seed.to_uint64() + 1UL) * 0x9e3779b97f4a7c15UL
    state = bugprop_hdr_next(state)
    let a = bugprop_hdr_pick(state, 100000)
    state = bugprop_hdr_next(state)
    let b = bugprop_hdr_pick(state, 100000)
    state = bugprop_hdr_next(state)
    let n1 = names[bugprop_hdr_pick(state, names.length())]
    state = bugprop_hdr_next(state)
    let n2 = names[bugprop_hdr_pick(state, names.length())]
    let dup = @header.WarcHeader::new(@header.Warc1_1, [
      ("WARC-Type", "resource"),
      (n1, a.to_string()),
      (n2, b.to_string()),
    ])
    assert_true(
      dup.parse_content_length() is Err(@header.InvalidContentLength(_)),
    )
    assert_eq(dup.content_length(), None)
    let triple = @header.WarcHeader::new(@header.Warc1_1, [
      ("WARC-Type", "resource"),
      (n1, a.to_string()),
      (n2, b.to_string()),
      ("Content-Length", "0"),
    ])
    assert_true(
      triple.parse_content_length() is Err(@header.InvalidContentLength(_)),
    )
    let single = @header.WarcHeader::new(@header.Warc1_1, [
      ("WARC-Type", "resource"),
      (n1, a.to_string()),
    ])
    assert_eq(single.parse_content_length(), Ok(a.to_int64()))
    assert_eq(single.content_length(), Some(a.to_int64()))
  }
}

///|
test "bug v0.8.2 P0-3: target_uri and refers_to_target_uri strip angle brackets" {
  let uri_chars = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~:/?#[]@!$&'()*+,;=%"
  for seed in 0..<32 {
    let mut state = (seed.to_uint64() + 3UL) * 0x9e3779b97f4a7c15UL
    state = bugprop_hdr_next(state)
    let uri = "https://example.org/" + bugprop_hdr_str(state, 24, uri_chars)
    state = bugprop_hdr_next(state)
    let pad1 = " ".repeat(bugprop_hdr_pick(state, 3))
    state = bugprop_hdr_next(state)
    let pad2 = "\t".repeat(bugprop_hdr_pick(state, 2))
    let wrapped = "<" + pad1 + uri + pad2 + ">"
    let h = @header.WarcHeader::new(@header.Warc1_0, [
      ("WARC-Target-URI", wrapped),
      ("WARC-Refers-To-Target-URI", wrapped),
    ])
    assert_eq(h.target_uri(), Some(uri))
    assert_eq(h.refers_to_target_uri(), Some(uri))
    let plain = @header.WarcHeader::new(@header.Warc1_1, [
      ("WARC-Target-URI", " " + uri + " "),
      ("WARC-Refers-To-Target-URI", uri),
    ])
    assert_eq(plain.target_uri(), Some(uri))
    assert_eq(plain.refers_to_target_uri(), Some(uri))
    let ser = h.serialize()
    let h2 = @header.WarcHeader::parse(ser[0:ser.length() - 4]).unwrap()
    assert_eq(h2.get("WARC-Target-URI"), Some(wrapped))
    assert_eq(h2.target_uri(), Some(uri))
    assert_eq(h2.refers_to_target_uri(), Some(uri))
  }
}

///|
test "bug v0.8.2 P2-3: WarcDate::parse enforces 1..=9 fractional digits" {
  for seed in 0..<24 {
    let mut state = (seed.to_uint64() + 7UL) * 0x9e3779b97f4a7c15UL
    state = bugprop_hdr_next(state)
    let year = 1 + bugprop_hdr_pick(state, 9999)
    state = bugprop_hdr_next(state)
    let month = 1 + bugprop_hdr_pick(state, 12)
    state = bugprop_hdr_next(state)
    let day = 1 + bugprop_hdr_pick(state, 28)
    state = bugprop_hdr_next(state)
    let hour = bugprop_hdr_pick(state, 24)
    state = bugprop_hdr_next(state)
    let minute = bugprop_hdr_pick(state, 60)
    state = bugprop_hdr_next(state)
    let second = bugprop_hdr_pick(state, 60)
    let base = bugprop_hdr_pad4(year) +
      "-" +
      bugprop_hdr_pad2(month) +
      "-" +
      bugprop_hdr_pad2(day) +
      "T" +
      bugprop_hdr_pad2(hour) +
      ":" +
      bugprop_hdr_pad2(minute) +
      ":" +
      bugprop_hdr_pad2(second)
    let whole = base + "Z"
    let d0 = @header.WarcDate::parse(whole).unwrap()
    assert_eq(d0.fraction, None)
    assert_eq(d0.to_iso_string(), whole)
    assert_true(
      @header.WarcDate::parse(base + ".Z") is Err(@header.InvalidDate(_)),
    )
    for frac_len in 1..<=12 {
      state = bugprop_hdr_next(state)
      let digits = bugprop_hdr_str(state, frac_len, "0123456789")
      let frac = if digits.length() == frac_len {
        digits
      } else {
        "0".repeat(frac_len)
      }
      let raw = base + "." + frac + "Z"
      if frac_len <= 9 {
        let parsed = @header.WarcDate::parse(raw).unwrap()
        assert_eq(parsed.fraction, Some(frac))
        assert_eq(parsed.to_iso_string(), raw)
      } else {
        assert_true(@header.WarcDate::parse(raw) is Err(@header.InvalidDate(_)))
      }
    }
    let bad_frac = base + ".12aZ"
    assert_true(
      @header.WarcDate::parse(bad_frac) is Err(@header.InvalidDate(_)),
    )
  }
}

///|
test "bug v0.8.3: record_id/refers_to/concurrent_to/segment_origin_id trim whitespace" {
  let ws = " \t"
  for seed in 0..<24 {
    let mut state = (seed.to_uint64() + 11UL) * 0x9e3779b97f4a7c15UL
    state = bugprop_hdr_next(state)
    let core = "<urn:uuid:" +
      bugprop_hdr_str(state, 12, "abcdef0123456789-") +
      ">"
    state = bugprop_hdr_next(state)
    let pre = bugprop_hdr_str(state, 3, ws)
    state = bugprop_hdr_next(state)
    let post = bugprop_hdr_str(state, 3, ws)
    let padded = pre + core + post
    let h = @header.WarcHeader::new(@header.Warc1_1, [
      ("WARC-Record-ID", padded),
      ("WARC-Refers-To", padded),
      ("WARC-Segment-Origin-ID", padded),
      ("WARC-Concurrent-To", padded),
      ("WARC-Concurrent-To", " " + core + "\t"),
    ])
    assert_eq(h.record_id(), Some(core))
    assert_eq(h.refers_to(), Some(core))
    assert_eq(h.segment_origin_id(), Some(core))
    assert_eq(h.concurrent_to(), [core, core])
  }
}

///|
test "bug v0.8.5: version whitespace and bare LF/CR rejected in WARC headers" {
  let versions = ["WARC/1.0", "WARC/1.1", "WARC/0.17"]
  for seed in 0..<24 {
    let mut state = (seed.to_uint64() + 13UL) * 0x9e3779b97f4a7c15UL
    state = bugprop_hdr_next(state)
    let v = versions[bugprop_hdr_pick(state, versions.length())]
    state = bugprop_hdr_next(state)
    let ws_raw = bugprop_hdr_str(state, 3, " \t")
    let ws = if ws_raw.is_empty() { " " } else { ws_raw }
    assert_true(
      @header.WarcVersion::parse(ws + v) is Err(@header.InvalidVersion(_)),
    )
    assert_true(
      @header.WarcVersion::parse(v + ws) is Err(@header.InvalidVersion(_)),
    )
    let good = v + "\r\nWARC-Type: resource\r\nContent-Length: 0"
    let h = bugprop_hdr_parse(good).unwrap()
    assert_eq(h.version.to_wire_string(), v)
    let bare_lf = v + "\nWARC-Type: resource\nContent-Length: 0"
    assert_true(bugprop_hdr_parse(bare_lf) is Err(@header.InvalidHeaderLine(_)))
    let bare_cr = v + "\r\nWARC-Type: res\rource\r\nContent-Length: 0"
    assert_true(bugprop_hdr_parse(bare_cr) is Err(@header.InvalidHeaderLine(_)))
    let bad_ver = ws + v + "\r\nContent-Length: 0"
    assert_true(bugprop_hdr_parse(bad_ver) is Err(@header.InvalidVersion(_)))
  }
}

///|
test "bug v0.8.5: header field names enforce RFC 7230 token characters" {
  let token_chars = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789!#$%&'*+-.^_`|~"
  let bad_chars = " \t()/@[]{};=\"<>?\\中"
  for seed in 0..<32 {
    let mut state = (seed.to_uint64() + 17UL) * 0x9e3779b97f4a7c15UL
    state = bugprop_hdr_next(state)
    let name = "X-" + bugprop_hdr_str(state, 8, token_chars)
    let raw = "WARC/1.1\r\n" + name + ": value\r\nContent-Length: 0"
    let h = bugprop_hdr_parse(raw).unwrap()
    assert_eq(h.fields[0].0, name)
    assert_eq(h.get(name), Some("value"))
    state = bugprop_hdr_next(state)
    let pos = bugprop_hdr_pick(state, name.length() + 1)
    for bi in 0..<bad_chars.length() {
      let bad_ch = bad_chars[bi].to_int().to_char().unwrap()
      let bad_name = bugprop_hdr_insert(name, pos, bad_ch)
      let bad_raw = "WARC/1.1\r\n" + bad_name + ": value\r\nContent-Length: 0"
      assert_true(
        bugprop_hdr_parse(bad_raw) is Err(@header.InvalidHeaderLine(_)),
      )
    }
  }
}

///|
test "bug v0.8.5: sanitize_header_name parity across serialize/with_field/without_field" {
  let token_chars = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789!#$%&'*+-.^_`|~"
  let bad_chars = " \t()/@[]{};=\"<>?\\中"
  for seed in 0..<32 {
    let mut state = (seed.to_uint64() + 19UL) * 0x9e3779b97f4a7c15UL
    state = bugprop_hdr_next(state)
    let mut raw_name = "X-" + bugprop_hdr_str(state, 6, token_chars)
    state = bugprop_hdr_next(state)
    let inserts = 1 + bugprop_hdr_pick(state, 3)
    for _ in 0..<inserts {
      state = bugprop_hdr_next(state)
      let pos = bugprop_hdr_pick(state, raw_name.length() + 1)
      state = bugprop_hdr_next(state)
      let bad_ch = bad_chars[bugprop_hdr_pick(state, bad_chars.length())]
        .to_int()
        .to_char()
        .unwrap()
      raw_name = bugprop_hdr_insert(raw_name, pos, bad_ch)
    }
    let expected = bugprop_hdr_sanitize_name(raw_name)
    assert_true(expected.length() >= 2)
    let h = @header.WarcHeader::new(@header.Warc1_1, [])
    let h2 = h.with_field(raw_name, "v")
    assert_eq(h2.get(expected), Some("v"))
    if raw_name != expected {
      assert_eq(h2.get(raw_name), None)
    }
    let text = @utf8.decode_lossy(h2.serialize()[:])
    assert_true(text.contains(expected + ": v\r\n"))
    let h3 = h2.without_field(raw_name)
    assert_eq(h3.get(expected), None)
    assert_eq(h3.fields.length(), 0)
    let h4 = @header.WarcHeader::new(@header.Warc1_1, [(raw_name, "v")])
    let text4 = @utf8.decode_lossy(h4.serialize()[:])
    assert_true(text4.contains(expected + ": v\r\n"))
  }
}

///|
test "bug PR#33: WarcHeader::parse rejects NUL bytes in header lines" {
  for seed in 0..<24 {
    let mut state = (seed.to_uint64() + 23UL) * 0x9e3779b97f4a7c15UL
    state = bugprop_hdr_next(state)
    let val = bugprop_hdr_str(state, 12, "abcdefghijklmnopqrstuvwxyz0123456789")
    state = bugprop_hdr_next(state)
    let pos = bugprop_hdr_pick(state, val.length() + 1)
    let raw = "WARC/1.1\r\nX-Note: " +
      bugprop_hdr_insert(val, pos, '\u0000') +
      "\r\nContent-Length: 0"
    assert_true(bugprop_hdr_parse(raw) is Err(@header.InvalidHeaderLine(_)))
    let raw_name = "WARC/1.1\r\nX-N\u0000ote: v\r\nContent-Length: 0"
    assert_true(
      bugprop_hdr_parse(raw_name) is Err(@header.InvalidHeaderLine(_)),
    )
    let good = "WARC/1.1\r\nX-Note: " + val + "\r\nContent-Length: 0"
    assert_true(bugprop_hdr_parse(good) is Ok(_))
  }
}

///|
test "bug PR#33: get/get_all sanitize stored field names consistently with serialize" {
  let token_chars = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789!#$%&'*+-.^_`|~"
  let bad_chars = " \t()/@[]{};=\"<>?\\中"
  for seed in 0..<32 {
    let mut state = (seed.to_uint64() + 29UL) * 0x9e3779b97f4a7c15UL
    state = bugprop_hdr_next(state)
    let mut raw_name = "X-" + bugprop_hdr_str(state, 6, token_chars)
    state = bugprop_hdr_next(state)
    let pos = bugprop_hdr_pick(state, raw_name.length() + 1)
    state = bugprop_hdr_next(state)
    let bad_ch = bad_chars[bugprop_hdr_pick(state, bad_chars.length())]
      .to_int()
      .to_char()
      .unwrap()
    raw_name = bugprop_hdr_insert(raw_name, pos, bad_ch)
    let expected = bugprop_hdr_sanitize_name(raw_name)
    state = bugprop_hdr_next(state)
    let value = "v" + bugprop_hdr_str(state, 8, "abcdef0123456789")
    let h = @header.WarcHeader::new(@header.Warc1_1, [(raw_name, value)])
    assert_eq(h.get(expected), Some(value))
    assert_eq(h.get_all(expected), [value])
    if raw_name != expected {
      assert_eq(h.get(raw_name), None)
      assert_eq(h.get_all(raw_name), [])
    }
    let text = @utf8.decode_lossy(h.serialize()[:])
    assert_true(text.contains(expected + ": " + value + "\r\n"))
    let h2 = @header.WarcHeader::new(@header.Warc1_1, [
      ("Content-Length", "1"),
      ("Content-Length()", "2"),
    ])
    assert_eq(h2.get_all("Content-Length"), ["1", "2"])
    assert_true(
      h2.parse_content_length() is Err(@header.InvalidContentLength(_)),
    )
  }
}

///|
test "bug PR#38: WARC/0.17 version parses and serializes round-trip" {
  assert_eq(@header.WarcVersion::parse("WARC/0.17"), Ok(@header.Warc0_17))
  assert_eq(@header.Warc0_17.to_wire_string(), "WARC/0.17")
  for seed in 0..<16 {
    let mut state = (seed.to_uint64() + 31UL) * 0x9e3779b97f4a7c15UL
    state = bugprop_hdr_next(state)
    let id = "<urn:uuid:" + bugprop_hdr_str(state, 10, "abcdef0123456789") + ">"
    state = bugprop_hdr_next(state)
    let path = bugprop_hdr_str(state, 8, "abc/")
    let h = @header.WarcHeader::new(@header.Warc0_17, [
      ("WARC-Type", "response"),
      ("WARC-Record-ID", id),
      ("WARC-Date", "2026-12-24T00:00:00Z"),
      ("WARC-Target-URI", "http://example.org/" + path),
      ("Content-Length", "0"),
    ])
    let ser = h.serialize()
    let text = @utf8.decode_lossy(ser[:])
    assert_true(text.has_prefix("WARC/0.17\r\n"))
    let h2 = @header.WarcHeader::parse(ser[0:ser.length() - 4]).unwrap()
    assert_eq(h2.version, @header.Warc0_17)
    assert_eq(h2.fields, h.fields)
    assert_eq(h2.serialize(), ser)
  }
}
