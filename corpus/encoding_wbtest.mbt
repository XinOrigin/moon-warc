///|
fn wlines(s : String) -> Int32 {
  let mut n = 0
  for line in s.split("\n") {
    if !line.trim().is_empty() {
      n = n + 1
    }
  }
  n
}

///|
fn wctrl(s : String) -> Bool {
  for ch in s {
    let c = ch.to_int()
    if (c < 0x20 && !(c >= 9 && c <= 13)) || (c >= 0x7F && c <= 0x9F) {
      return true
    }
  }
  false
}

///|
fn wb14_expected_win1252_byte(b : Int32) -> String {
  if b >= 0x80 && b <= 0x9F {
    match map_win1252_entity(b) {
      Emit(ch) => String::make(1, ch)
      Omit | Invalid => ""
    }
  } else if (b < 0x20 && !is_ascii_ws_code(b)) || b == 0x7F {
    ""
  } else {
    match b.to_char() {
      Some(ch) => String::make(1, ch)
      None => ""
    }
  }
}

///|
fn wb14_adler32_ref(data : Bytes) -> UInt32 {
  let mut s1 = 1U
  let mut s2 = 0U
  for i in 0..<data.length() {
    s1 = (s1 + data[i].to_uint()) % 65521U
    s2 = (s2 + s1) % 65521U
  }
  (s2 << 16) | s1
}

///|
fn wb14_zlib(plain : Bytes, level~ : Int32 = 6) -> Bytes {
  let raw_def = @gzip.deflate_raw(plain[:], level~)
  let adler = wb14_adler32_ref(plain)
  Bytes::from_array([b'\x78', b'\x9c']) +
  raw_def +
  Bytes::from_array([
    ((adler >> 24) & 0xffU).to_byte(),
    ((adler >> 16) & 0xffU).to_byte(),
    ((adler >> 8) & 0xffU).to_byte(),
    (adler & 0xffU).to_byte(),
  ])
}

///|
test "B14 whitebox: win1252 byte table, charset parser, and Adler-32 reference" {
  let all = Bytes::makei(256, i => i.to_byte())
  let sb = StringBuilder()
  for b in 0..<256 {
    sb.write_string(wb14_expected_win1252_byte(b))
  }
  assert_eq(decode_win1252_bytes(all[:]), sb.to_string())
  assert_eq(
    decode_win1252_bytes(b"\x80\x93\x94\x97\xe9"[:]),
    "€\u{201C}\u{201D}\u{2014}é",
  )
  assert_eq(decode_win1252_bytes(b"\x81\x8d\x8f\x90\x9d"[:]), "")
  assert_eq(decode_win1252_bytes(b"\x09\x0a\x0d"[:]), "\t\n\r")
  let ct_cases : Array[(String, String?)] = [
    ("text/html; charset=utf-8", Some("utf-8")),
    ("text/html; charset=\"windows-1252\"", Some("windows-1252")),
    ("text/html; charset = \"Windows-1252\" ", Some("windows-1252")),
    ("text/html; foo=bar; charset=latin1", Some("latin1")),
    ("text/html; charset=windows-1252; charset=utf-8", Some("windows-1252")),
    ("text/html; charset=", None),
    ("text/html", None),
  ]
  for c in ct_cases {
    assert_eq(extract_content_type_charset([("Content-Type", c.0)]), c.1)
  }
  assert_eq(
    extract_content_type_charset([
      ("CONTENT-TYPE", "text/html; charset=windows-1252"),
    ]),
    Some("windows-1252"),
  )
  assert_eq(adler32(b"123456789"), 0x091E01DEU)
}

///|
test "B14 whitebox: charset extraction invariants, prefix equivalence, and BOM override" {
  let bytes = b"<html><head><title>Caf\xe9</title></head><body><p>\x93MoonBit\x94 r\xe9sum\xe9 \x97 \x81\x8d\x8f\x90\x9d legacy text.</p></body></html>"
  let charsets : Array[String?] = [
    None,
    Some("utf-8"),
    Some("windows-1252"),
    Some("bogus"),
  ]
  for cs in charsets {
    let full = extract_html_text_with_charset(bytes, cs)
    assert_eq(full.text_length, full.text.char_length())
    assert_eq(full.paragraph_count, wlines(full.text))
    assert_false(wctrl(full.text))
    if cs is Some("windows-1252") ||
      cs is Some("iso-8859-1") ||
      cs is Some("latin1") ||
      cs is Some("cp1252") {
      assert_false(full.text.contains("\u{FFFD}"))
    }
    for k in [0, 1, 16, bytes.length()] {
      let r = extract_html_text_with_charset(bytes, cs, max_scan_bytes=k)
      assert_eq(r.text_length, r.text.char_length())
      assert_eq(r.paragraph_count, wlines(r.text))
      if k == 0 || k >= bytes.length() {
        assert_eq((r.text, r.title), (full.text, full.title))
      }
    }
  }
  assert_eq(
    extract_html_text_with_charset(bytes, None).text,
    extract_html_text(bytes).text,
  )
  let win_full = extract_html_text_with_charset(bytes, Some("windows-1252"))
  assert_eq(win_full.title, Some("Café"))
  assert_true(
    win_full.text.contains("\u{201C}MoonBit\u{201D} résumé \u{2014}"),
  )
  assert_false(win_full.text.contains("\u{FFFD}"))
  for k in [1, 2, 16, bytes.length()] {
    let r1 = extract_html_text_with_charset(
      bytes,
      Some("windows-1252"),
      max_scan_bytes=k,
    )
    let r2 = extract_html_text_with_charset(bytes[0:k], Some("windows-1252"))
    assert_eq((r1.text, r1.title), (r2.text, r2.title))
  }
  let bom_bytes = b"\xef\xbb\xbf<html><head><title>BOM Title</title></head><body><p>UTF-8 BOM content overrides legacy charset headers cleanly.</p></body></html>"
  let bom_expected = extract_html_text(bom_bytes)
  for cs in charsets {
    let r = extract_html_text_with_charset(bom_bytes, cs)
    assert_eq((r.title, r.text), (bom_expected.title, bom_expected.text))
  }
}

///|
test "B14 whitebox: content-encoding chain round-trips, truncation, and failure modes" {
  let plain_html = "<!DOCTYPE html><html><head><title>Chain</title></head><body><main><p>Random chained content-encoding round-trip text with 中文 and é for alignment checks.</p></main></body></html>"
  let plain = @utf8.encode(plain_html)
  let gz = @gzip.compress(plain, level=6)
  let raw = @gzip.deflate_raw(plain, level=6)
  let zl = wb14_zlib(plain)
  let cases : Array[(String, Bytes)] = [
    ("gzip", gz),
    ("x-gzip", gz),
    ("deflate", raw),
    ("deflate", zl),
    ("identity", plain),
    ("deflate, gzip", @gzip.compress(raw, level=6)),
  ]
  for c in cases {
    match
      decode_http_content_encoding([("Content-Encoding", c.0)], c.1, 1048576) {
      Ok(out) => assert_eq(out, plain)
      Err(_) => fail("expected chain round-trip")
    }
  }
  let double_gz = @gzip.compress(gz, level=6)
  match
    decode_http_content_encoding(
      [
        ("Content-Encoding", "identity"),
        ("Content-Encoding", "gzip"),
        ("Content-Encoding", "gzip"),
      ],
      double_gz,
      1048576,
    ) {
    Ok(out) => assert_eq(out, plain)
    Err(_) => fail("expected multi-header double gzip Ok")
  }
  match
    decode_http_content_encoding(
      [("Content-Type", "text/html")],
      plain,
      1048576,
    ) {
    Ok(out) => assert_eq(out, plain)
    Err(_) => fail("expected no-encoding Ok")
  }
  match
    decode_http_content_encoding(
      [("Content-Encoding", " , gzip , ")],
      gz,
      1048576,
    ) {
    Ok(out) => assert_eq(out, plain)
    Err(_) => fail("expected comma-token gzip Ok")
  }
  assert_true(
    decode_http_content_encoding(
      [("Content-Encoding", "gzip, gzip, gzip, gzip")],
      plain,
      1048576,
    )
    is Err(DecodeFailed("content-encoding chain exceeds maximum depth")),
  )
  assert_true(
    decode_http_content_encoding([("Content-Encoding", "BR")], plain, 1048576)
    is Err(UnsupportedEncoding("br")),
  )
  assert_true(
    decode_http_content_encoding(
      [("Content-Encoding", "gzip")],
      b"not-gzip",
      1048576,
    )
    is Err(DecodeFailed(_)),
  )
  let zlib_bad_adler = Bytes::makei(zl.length(), i => {
    if i == zl.length() - 1 {
      (zl[i].to_int() ^ 1).to_byte()
    } else {
      zl[i]
    }
  })
  assert_true(
    decode_http_content_encoding(
      [("Content-Encoding", "deflate")],
      zlib_bad_adler,
      1048576,
    )
    is Err(DecodeFailed("deflate zlib Adler-32 checksum mismatch")),
  )
  let fdict = Bytes::from_array([b'\x78', b'\xbb', b'\x01', b'\x02']) +
    raw +
    zl[zl.length() - 4:].to_owned()
  assert_true(
    decode_http_content_encoding(
      [("Content-Encoding", "deflate")],
      fdict,
      1048576,
    )
    is Err(DecodeFailed("deflate preset dictionary (FDICT) is not supported")),
  )
  for max_scan in [1, 2, 16, 128] {
    for pair in [("gzip", gz)] {
      match
        decode_http_content_encoding(
          [("Content-Encoding", pair.0)],
          pair.1,
          max_scan,
        ) {
        Ok(out) => {
          assert_true(out.length() <= max_scan)
          assert_false(@utf8.decode_lossy(out).contains("\u{FFFD}"))
        }
        Err(_) => fail("expected gzip prefix Ok")
      }
    }
  }
}
