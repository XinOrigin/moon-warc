///|
fn wb14_next(state : UInt64) -> UInt64 {
  state * 6364136223846793005UL + 1442695040888963407UL
}

///|
fn wb14_count_chars(s : String) -> Int32 {
  let mut n = 0
  for _ in s {
    n = n + 1
  }
  n
}

///|
fn wb14_count_lines(s : String) -> Int32 {
  if s.is_empty() {
    return 0
  }
  let mut n = 0
  for line in s.split("\n") {
    if !line.trim().is_empty() {
      n = n + 1
    }
  }
  n
}

///|
fn wb14_has_nonws_control(s : String) -> Bool {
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
fn wb14_is_win1252_charset_name(cs : String) -> Bool {
  cs == "windows-1252" ||
  cs == "iso-8859-1" ||
  cs == "iso_8859-1" ||
  cs == "latin1" ||
  cs == "latin-1" ||
  cs == "cp1252"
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
fn wb14_enc_err_str(e : ContentEncodingErr) -> String {
  match e {
    UnsupportedEncoding(s) => "unsupported:" + s
    DecodeFailed(s) => "decode:" + s
  }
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
  let expected_sb = StringBuilder()
  for b in 0..<256 {
    expected_sb.write_string(wb14_expected_win1252_byte(b))
  }
  assert_eq(decode_win1252_bytes(all[:]), expected_sb.to_string())
  assert_eq(
    decode_win1252_bytes(b"\x80\x93\x94\x97\xe9"[:]),
    "€\u{201C}\u{201D}\u{2014}é",
  )
  assert_eq(decode_win1252_bytes(b"\x81\x8d\x8f\x90\x9d"[:]), "")
  assert_eq(decode_win1252_bytes(b"\x00\x07\x7f"[:]), "")
  assert_eq(decode_win1252_bytes(b"\x09\x0a\x0d"[:]), "\t\n\r")
  let ct_cases : Array[(String, String?)] = [
    ("text/html; charset=utf-8", Some("utf-8")),
    ("text/html; charset=windows-1252", Some("windows-1252")),
    ("text/html; charset=\"windows-1252\"", Some("windows-1252")),
    ("text/html; charset='windows-1252'", Some("windows-1252")),
    ("text/html; charset = \"Windows-1252\" ", Some("windows-1252")),
    ("text/html;charset=ISO-8859-1", Some("iso-8859-1")),
    ("text/html; foo=bar; charset=latin1", Some("latin1")),
    ("text/html; charset=windows-1252; charset=utf-8", Some("windows-1252")),
    ("text/html; charset=utf-8; charset=windows-1252", Some("utf-8")),
    ("text/html; charset=", None),
    ("text/html; charset=\"\"", None),
    ("text/html; charset=''", None),
    ("text/html; charset=   ", None),
    ("text/html", None),
    ("text/html; foo=bar", None),
    ("text/html; charset=windows-1252;", Some("windows-1252")),
    ("text/html; charset=windows-1252 ;", Some("windows-1252")),
    ("text/html; charset=windows-1252\t", Some("windows-1252")),
    ("text/html; charset=\"windows-1252\" ; foo=bar", Some("windows-1252")),
    ("text/html; CHARSET=Windows-1252", Some("windows-1252")),
  ]
  for c in ct_cases {
    let (value, expected) = c
    let headers : Array[(String, String)] = [("Content-Type", value)]
    assert_eq(extract_content_type_charset(headers), expected)
  }
  let upper_headers : Array[(String, String)] = [
    ("CONTENT-TYPE", "text/html; charset=windows-1252"),
  ]
  assert_eq(extract_content_type_charset(upper_headers), Some("windows-1252"))
  let ct_tokens = [
    "text/html", "charset", "=", "\"", "'", "windows-1252", "utf-8", "latin1", " ",
    ";", "foo", "bar", "CHARSET", "Windows-1252", "", "\t",
  ]
  for seed in 0..<100 {
    let mut state = (seed.to_uint64() + 23UL) * 0x9e3779b97f4a7c15UL
    let sb = StringBuilder()
    state = wb14_next(state)
    let n = (state >> 33).to_int() % 12
    for _ in 0..<n {
      state = wb14_next(state)
      sb.write_string(ct_tokens[(state >> 33).to_int() % ct_tokens.length()])
    }
    let headers : Array[(String, String)] = [("Content-Type", sb.to_string())]
    match extract_content_type_charset(headers) {
      Some(cs) => {
        assert_false(cs.is_empty())
        assert_eq(cs, cs.trim().to_owned().to_lower())
      }
      None => ()
    }
  }
  for seed in 0..<20 {
    let mut state = (seed.to_uint64() + 29UL) * 0xbf58476d1ce4e5b9UL
    state = wb14_next(state)
    let n = (state >> 33).to_int() % 300
    let arr : Array[Byte] = []
    for _ in 0..<n {
      state = wb14_next(state)
      arr.push(((state >> 33) & 0xffUL).to_int().to_byte())
    }
    let data = Bytes::from_array(arr[:])
    assert_eq(adler32(data[:]), wb14_adler32_ref(data))
  }
}

///|
test "B14 whitebox: charset extraction invariants, prefix equivalence, and BOM override" {
  let charsets : Array[String?] = [
    None,
    Some("utf-8"),
    Some("windows-1252"),
    Some("iso-8859-1"),
    Some("latin1"),
    Some("cp1252"),
    Some("latin-1"),
    Some("iso_8859-1"),
    Some("bogus"),
  ]
  for seed in 0..<30 {
    let mut state = (seed.to_uint64() + 31UL) * 0x94d049bb133111ebUL
    state = wb14_next(state)
    let n = (state >> 33).to_int() % 150
    let arr : Array[Byte] = []
    for _ in 0..<n {
      state = wb14_next(state)
      arr.push(((state >> 33) & 0xffUL).to_int().to_byte())
    }
    let bytes = Bytes::from_array(arr[:])
    for cs in charsets {
      let full = extract_html_text_with_charset(bytes, cs)
      assert_eq(full.text_length, wb14_count_chars(full.text))
      assert_eq(full.paragraph_count, wb14_count_lines(full.text))
      assert_false(wb14_has_nonws_control(full.text))
      if cs is Some(name) && wb14_is_win1252_charset_name(name) {
        assert_false(full.text.contains("\u{FFFD}"))
      }
      let cuts = [
        0,
        1,
        2,
        3,
        5,
        7,
        11,
        16,
        32,
        64,
        bytes.length() / 2,
        bytes.length(),
      ]
      for k in cuts {
        let r = extract_html_text_with_charset(bytes, cs, max_scan_bytes=k)
        assert_eq(r.text_length, wb14_count_chars(r.text))
        assert_eq(r.paragraph_count, wb14_count_lines(r.text))
        assert_false(wb14_has_nonws_control(r.text))
        let eff = if k > 0 { k } else { 1048576 }
        assert_true(r.text_length <= eff)
        if cs is Some(name) && wb14_is_win1252_charset_name(name) {
          assert_false(r.text.contains("\u{FFFD}"))
        }
        if k == 0 || k >= bytes.length() {
          assert_eq(r.text, full.text)
          assert_eq(r.title, full.title)
          assert_eq(r.link_count, full.link_count)
          assert_eq(r.paragraph_count, full.paragraph_count)
        }
      }
    }
    assert_eq(
      extract_html_text_with_charset(bytes, None).text,
      extract_html_text(bytes).text,
    )
  }
  let win_bytes = b"<html><head><title>Caf\xe9</title></head><body><p>\x93MoonBit\x94 r\xe9sum\xe9 \x97 \x81\x8d\x8f\x90\x9d legacy text.</p></body></html>"
  let win_full = extract_html_text_with_charset(win_bytes, Some("windows-1252"))
  assert_eq(win_full.title, Some("Café"))
  assert_true(
    win_full.text.contains("\u{201C}MoonBit\u{201D} résumé \u{2014}"),
  )
  assert_false(win_full.text.contains("\u{FFFD}"))
  for k in 1..<=win_bytes.length() {
    let r1 = extract_html_text_with_charset(
      win_bytes,
      Some("windows-1252"),
      max_scan_bytes=k,
    )
    let r2 = extract_html_text_with_charset(
      win_bytes[0:k],
      Some("windows-1252"),
    )
    assert_eq(r1.text, r2.text)
    assert_eq(r1.title, r2.title)
    assert_eq(r1.link_count, r2.link_count)
    assert_eq(r1.paragraph_count, r2.paragraph_count)
  }
  let utf8_bytes = @utf8.encode("<p>aé中😀b</p><p>c&amp;d</p>")
  for k in 1..<=utf8_bytes.length() {
    let r1 = extract_html_text_with_charset(
      utf8_bytes,
      Some("utf-8"),
      max_scan_bytes=k,
    )
    let prefix = utf8_bytes[0:k]
    let lossy = @utf8.decode_lossy(prefix)
    if !lossy.contains("\u{FFFD}") {
      let r2 = extract_html_text_with_charset(prefix, Some("utf-8"))
      assert_eq(r1.text, r2.text)
      assert_eq(r1.title, r2.title)
      assert_eq(r1.link_count, r2.link_count)
      assert_eq(r1.paragraph_count, r2.paragraph_count)
    }
  }
  let bom_bytes = b"\xef\xbb\xbf<html><head><title>BOM Title</title></head><body><p>UTF-8 BOM content overrides legacy charset headers cleanly.</p></body></html>"
  let bom_expected = extract_html_text(bom_bytes)
  for cs in charsets {
    let r = extract_html_text_with_charset(bom_bytes, cs)
    assert_eq(r.title, bom_expected.title)
    assert_eq(r.text, bom_expected.text)
    assert_eq(r.link_count, bom_expected.link_count)
    assert_eq(r.paragraph_count, bom_expected.paragraph_count)
  }
}

///|
test "B14 whitebox: content-encoding chain round-trips, truncation, and failure modes" {
  let plain_html = "<!DOCTYPE html><html><head><title>Chain</title></head><body><main><p>Random chained content-encoding round-trip text with 中文 and é for alignment checks.</p></main></body></html>"
  let plain = @utf8.encode(plain_html)
  let enc_tokens = ["gzip", "x-gzip", "deflate-raw", "deflate-zlib", "identity"]
  for seed in 0..<30 {
    let mut state = (seed.to_uint64() + 37UL) * 0x9e3779b97f4a7c15UL
    state = wb14_next(state)
    let layers = (state >> 33).to_int() % 3 + 1
    let chosen : Array[String] = []
    for _ in 0..<layers {
      state = wb14_next(state)
      chosen.push(enc_tokens[(state >> 33).to_int() % enc_tokens.length()])
    }
    let mut body = plain
    let header_tokens : Array[String] = []
    for enc in chosen {
      if enc == "gzip" {
        body = @gzip.compress(body, level=6)
        header_tokens.push(if seed % 2 == 0 { "gzip" } else { "GZIP" })
      } else if enc == "x-gzip" {
        body = @gzip.compress(body, level=6)
        header_tokens.push(if seed % 3 == 0 { "X-GZIP" } else { "x-gzip" })
      } else if enc == "deflate-raw" {
        body = @gzip.deflate_raw(body, level=6)
        header_tokens.push(if seed % 2 == 0 { "deflate" } else { "DEFLATE" })
      } else if enc == "deflate-zlib" {
        body = wb14_zlib(body, level=6)
        header_tokens.push(if seed % 2 == 0 { "deflate" } else { "Deflate" })
      } else {
        header_tokens.push("identity")
      }
    }
    let headers : Array[(String, String)] = [
      ("Content-Encoding", header_tokens.join(", ")),
    ]
    match decode_http_content_encoding(headers, body, 1048576) {
      Ok(out) => assert_eq(out, plain)
      Err(e) =>
        fail(
          "expected chain round-trip for \{Debug::to_repr(chosen).to_string()}, got \{wb14_enc_err_str(e)}",
        )
    }
  }
  let gz = @gzip.compress(plain, level=6)
  let double_gz = @gzip.compress(gz, level=6)
  let multi_headers : Array[(String, String)] = [
    ("Content-Encoding", "identity"),
    ("Content-Encoding", "gzip"),
    ("Content-Encoding", "gzip"),
  ]
  match decode_http_content_encoding(multi_headers, double_gz, 1048576) {
    Ok(out) => assert_eq(out, plain)
    Err(e) =>
      fail("expected multi-header double gzip Ok, got \{wb14_enc_err_str(e)}")
  }
  let no_headers : Array[(String, String)] = [("Content-Type", "text/html")]
  match decode_http_content_encoding(no_headers, plain, 1048576) {
    Ok(out) => assert_eq(out, plain)
    Err(e) => fail("expected no-encoding Ok, got \{wb14_enc_err_str(e)}")
  }
  let identity_headers : Array[(String, String)] = [
    ("Content-Encoding", "identity"),
  ]
  match decode_http_content_encoding(identity_headers, plain, 1048576) {
    Ok(out) => assert_eq(out, plain)
    Err(e) => fail("expected identity Ok, got \{wb14_enc_err_str(e)}")
  }
  let comma_headers : Array[(String, String)] = [
    ("Content-Encoding", " , gzip , "),
  ]
  match decode_http_content_encoding(comma_headers, gz, 1048576) {
    Ok(out) => assert_eq(out, plain)
    Err(e) => fail("expected comma-token gzip Ok, got \{wb14_enc_err_str(e)}")
  }
  let deep_headers : Array[(String, String)] = [
    ("Content-Encoding", "gzip, gzip, gzip, gzip"),
  ]
  assert_true(
    decode_http_content_encoding(deep_headers, plain, 1048576)
    is Err(DecodeFailed("content-encoding chain exceeds maximum depth")),
  )
  let br_headers : Array[(String, String)] = [("Content-Encoding", "BR")]
  assert_true(
    decode_http_content_encoding(br_headers, plain, 1048576)
    is Err(UnsupportedEncoding("br")),
  )
  let bad_gz_headers : Array[(String, String)] = [("Content-Encoding", "gzip")]
  assert_true(
    decode_http_content_encoding(bad_gz_headers, b"not-gzip", 1048576)
    is Err(DecodeFailed(_)),
  )
  let bad_deflate_headers : Array[(String, String)] = [
    ("Content-Encoding", "deflate"),
  ]
  assert_true(
    decode_http_content_encoding(
      bad_deflate_headers, b"\xff\xff\xff\xff", 1048576,
    )
    is Err(DecodeFailed(_)),
  )
  let zlib_good = wb14_zlib(plain)
  let zlib_bad_adler = Bytes::makei(zlib_good.length(), i => {
    if i == zlib_good.length() - 1 {
      (zlib_good[i].to_int() ^ 1).to_byte()
    } else {
      zlib_good[i]
    }
  })
  assert_true(
    decode_http_content_encoding(bad_deflate_headers, zlib_bad_adler, 1048576)
    is Err(DecodeFailed("deflate zlib Adler-32 checksum mismatch")),
  )
  let fdict = Bytes::from_array([b'\x78', b'\xbb', b'\x01', b'\x02']) +
    @gzip.deflate_raw(plain, level=6) +
    zlib_good[zlib_good.length() - 4:].to_owned()
  assert_true(
    decode_http_content_encoding(bad_deflate_headers, fdict, 1048576)
    is Err(DecodeFailed("deflate preset dictionary (FDICT) is not supported")),
  )
  for max_scan in [1, 2, 3, 5, 7, 11, 16, 32, 64, 128] {
    let gz_headers : Array[(String, String)] = [("Content-Encoding", "gzip")]
    match decode_http_content_encoding(gz_headers, gz, max_scan) {
      Ok(out) => {
        assert_true(out.length() <= max_scan)
        assert_false(@utf8.decode_lossy(out).contains("\u{FFFD}"))
      }
      Err(e) => fail("expected gzip prefix Ok, got \{wb14_enc_err_str(e)}")
    }
    let def_headers : Array[(String, String)] = [
      ("Content-Encoding", "deflate"),
    ]
    match
      decode_http_content_encoding(
        def_headers,
        @gzip.deflate_raw(plain, level=6),
        max_scan,
      ) {
      Ok(out) => {
        assert_true(out.length() <= max_scan)
        assert_false(@utf8.decode_lossy(out).contains("\u{FFFD}"))
      }
      Err(e) => fail("expected deflate prefix Ok, got \{wb14_enc_err_str(e)}")
    }
  }
}
