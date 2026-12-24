///|
fn b14_next(state : UInt64) -> UInt64 {
  state * 6364136223846793005UL + 1442695040888963407UL
}

///|
fn b14_count_chars(s : String) -> Int32 {
  let mut n = 0
  for _ in s {
    n = n + 1
  }
  n
}

///|
fn b14_has_nonws_control(s : String) -> Bool {
  for ch in s {
    let c = ch.to_int()
    if (c < 0x20 && !(c >= 9 && c <= 13)) || (c >= 0x7F && c <= 0x9F) {
      return true
    }
  }
  false
}

///|
fn b14_relaxed_config() -> @corpus.CorpusConfig {
  let base = @corpus.CorpusConfig::default()
  {
    ..base,
    min_chars: 0,
    max_chars: 0,
    min_alpha_ratio: 0.0,
    max_duplicate_line_ratio: 1.0,
    min_unique_token_ratio: 0.0,
    allowed_languages: None,
    dedup_mode: @corpus.ExactOnly,
  }
}

///|
fn b14_response(
  id : String,
  content_type : String,
  body : Bytes,
) -> @codec.WarcRecord {
  @codec.build_response(
    record_id="<urn:uuid:" + id + ">",
    date="2026-12-24T00:00:00Z",
    target_uri="https://enc.example.org/" + id,
    @utf8.encode(
      "HTTP/1.1 200 OK\r\nContent-Type: " + content_type + "\r\n\r\n",
    ) +
    body,
  )
}

///|
fn b14_win1252_map(cp : Int32) -> Char? {
  let mapped = match cp {
    0x80 => 0x20AC
    0x82 => 0x201A
    0x83 => 0x0192
    0x84 => 0x201E
    0x85 => 0x2026
    0x86 => 0x2020
    0x87 => 0x2021
    0x88 => 0x02C6
    0x89 => 0x2030
    0x8A => 0x0160
    0x8B => 0x2039
    0x8C => 0x0152
    0x8E => 0x017D
    0x91 => 0x2018
    0x92 => 0x2019
    0x93 => 0x201C
    0x94 => 0x201D
    0x95 => 0x2022
    0x96 => 0x2013
    0x97 => 0x2014
    0x98 => 0x02DC
    0x99 => 0x2122
    0x9A => 0x0161
    0x9B => 0x203A
    0x9C => 0x0153
    0x9E => 0x017E
    0x9F => 0x0178
    _ => return None
  }
  mapped.to_char()
}

///|
fn b14_hex(cp : Int32) -> String {
  if cp == 0 {
    return "0"
  }
  let digits = "0123456789abcdef"
  let buf : Array[Char] = []
  let mut v = cp
  while v > 0 {
    buf.push(digits[v % 16].to_int().to_char().unwrap())
    v = v / 16
  }
  let sb = StringBuilder()
  for i in 0..<buf.length() {
    sb.write_char(buf[buf.length() - 1 - i])
  }
  sb.to_string()
}

///|
fn b14_expected_numeric(cp : Int32) -> String? {
  if cp <= 0 || cp > 0x10FFFF || (cp >= 0xD800 && cp <= 0xDFFF) {
    return None
  }
  if (cp >= 0x01 && cp <= 0x08) ||
    cp == 0x0B ||
    cp == 0x0C ||
    (cp >= 0x0E && cp <= 0x1F) ||
    cp == 0x7F {
    return Some("")
  }
  if cp >= 0x80 && cp <= 0x9F {
    match b14_win1252_map(cp) {
      Some(ch) => return Some(String::make(1, ch))
      None => return Some("")
    }
  }
  match cp.to_char() {
    Some(ch) => Some(String::make(1, ch))
    None => None
  }
}

///|
fn b14_ref_named(name : String) -> String? {
  match name {
    "amp" | "AMP" => Some("&")
    "lt" | "LT" => Some("<")
    "gt" | "GT" => Some(">")
    "quot" | "QUOT" => Some("\"")
    "apos" => Some("'")
    "nbsp" => Some(" ")
    "mdash" => Some("\u{2014}")
    "ndash" => Some("\u{2013}")
    "hellip" => Some("\u{2026}")
    "copy" | "COPY" => Some("\u{00A9}")
    "reg" | "REG" => Some("\u{00AE}")
    "trade" => Some("\u{2122}")
    "lsquo" => Some("\u{2018}")
    "rsquo" => Some("\u{2019}")
    "ldquo" => Some("\u{201C}")
    "rdquo" => Some("\u{201D}")
    "bull" => Some("\u{2022}")
    "middot" => Some("\u{00B7}")
    _ => None
  }
}

///|
fn b14_ref_numeric(raw : String, start : Int32, end : Int32) -> String? {
  if start >= end {
    return None
  }
  let first = raw[start].to_int()
  let mut cp = 0L
  if first == 120 || first == 88 {
    if start + 1 >= end {
      return None
    }
    for k in (start + 1)..<end {
      let c = raw[k].to_int()
      let digit = if c >= 48 && c <= 57 {
        c - 48
      } else if c >= 97 && c <= 102 {
        10 + c - 97
      } else if c >= 65 && c <= 70 {
        10 + c - 65
      } else {
        return None
      }
      if cp > 0x10FFFFL {
        return None
      }
      cp = cp * 16L + digit.to_int64()
    }
  } else {
    for k in start..<end {
      let c = raw[k].to_int()
      if c < 48 || c > 57 {
        return None
      }
      if cp > 0x10FFFFL {
        return None
      }
      cp = cp * 10L + (c - 48).to_int64()
    }
  }
  if cp <= 0L || cp > 0x10FFFFL || (cp >= 0xD800L && cp <= 0xDFFFL) {
    return None
  }
  let v = cp.to_int()
  if (v >= 0x01 && v <= 0x08) ||
    v == 0x0B ||
    v == 0x0C ||
    (v >= 0x0E && v <= 0x1F) ||
    v == 0x7F {
    return Some("")
  }
  if v >= 0x80 && v <= 0x9F {
    match b14_win1252_map(v) {
      Some(ch) => return Some(String::make(1, ch))
      None => return Some("")
    }
  }
  match v.to_char() {
    Some(ch) => Some(String::make(1, ch))
    None => None
  }
}

///|
fn b14_ref_decode(raw : String) -> String {
  let len = raw.length()
  let sb = StringBuilder()
  let mut i = 0
  while i < len {
    let code = raw[i].to_int()
    if code != 38 {
      match code.to_char() {
        Some(ch) => sb.write_char(ch)
        None => ()
      }
      i = i + 1
      continue
    }
    let scan_limit = if i + 1 < len && raw[i + 1].to_int() == 35 {
      80
    } else {
      16
    }
    let max_end = if i + scan_limit < len { i + scan_limit } else { len }
    let mut semi = -1
    let mut j = i + 1
    while j < max_end {
      let c = raw[j].to_int()
      if c == 59 {
        semi = j
        break
      }
      if c == 38 || c == 60 || c <= 32 {
        break
      }
      j = j + 1
    }
    if semi > i + 1 {
      let decoded : String? = if i + 2 < semi && raw[i + 1].to_int() == 35 {
        b14_ref_numeric(raw, i + 2, semi)
      } else {
        b14_ref_named(raw[i + 1:semi].to_owned())
      }
      match decoded {
        Some(s) => {
          sb.write_string(s)
          i = semi + 1
          continue
        }
        None => ()
      }
    }
    match code.to_char() {
      Some(ch) => sb.write_char(ch)
      None => ()
    }
    i = i + 1
  }
  sb.to_string()
}

///|
fn b14_adler32(data : Bytes) -> UInt32 {
  let mut s1 = 1U
  let mut s2 = 0U
  for i in 0..<data.length() {
    s1 = (s1 + data[i].to_uint()) % 65521U
    s2 = (s2 + s1) % 65521U
  }
  (s2 << 16) | s1
}

///|
fn b14_zlib(plain : Bytes, level~ : Int32 = 6) -> Bytes {
  let raw_def = @gzip.deflate_raw(plain[:], level~)
  let adler = b14_adler32(plain)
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
test "B14 entity fuzz: numeric reference boundaries, named entities, and random entity soup" {
  let cps = [
    0, 1, 7, 8, 9, 10, 11, 12, 13, 14, 31, 32, 33, 38, 60, 65, 90, 97, 126, 127,
    128, 129, 130, 141, 143, 144, 145, 157, 159, 160, 255, 256, 0x0370, 0x03C2, 0x05D0,
    0x0620, 0x063B, 0x0640, 0x0670, 0x06FF, 0x0750, 0x0900, 0x0966, 0x096F, 0x0970,
    0x0E50, 0x0E59, 0x0E7F, 0x1E9E, 0x2000, 0x3000, 0x3041, 0x30FB, 0x4E00, 0x9FFF,
    0xAC00, 0xD7AF, 0xD7FF, 0xD800, 0xDBFF, 0xDC00, 0xDFFF, 0xE000, 0xF900, 0xFAFF,
    0xFF10, 0xFF21, 0xFF41, 0xFF66, 0xFF9F, 0x10000, 0x1F680, 0x20000, 0x2A6DF, 0x2A700,
    0x10FFFF, 0x110000, 0x7FFFFFFF,
  ]
  for cp in cps {
    let dec_lit = "&#" + cp.to_string() + ";"
    let hex_lit = "&#x" + b14_hex(cp) + ";"
    let hex_upper_lit = "&#X" + b14_hex(cp).to_upper() + ";"
    let expected = match b14_expected_numeric(cp) {
      Some(s) => s
      None => dec_lit
    }
    assert_eq(@corpus.decode_html_entities(dec_lit), expected)
    let hex_expected = match b14_expected_numeric(cp) {
      Some(s) => s
      None => hex_lit
    }
    assert_eq(@corpus.decode_html_entities(hex_lit), hex_expected)
    let upper_expected = match b14_expected_numeric(cp) {
      Some(s) => s
      None => hex_upper_lit
    }
    assert_eq(@corpus.decode_html_entities(hex_upper_lit), upper_expected)
  }
  assert_eq(@corpus.decode_html_entities("&#00065;"), "A")
  assert_eq(@corpus.decode_html_entities("&#x00041;"), "A")
  assert_eq(@corpus.decode_html_entities("&#X00041;"), "A")
  assert_eq(
    @corpus.decode_html_entities("&#999999999999999999999999999999;"),
    "&#999999999999999999999999999999;",
  )
  assert_eq(
    @corpus.decode_html_entities("&#xFFFFFFFFFFFFFFFF;"),
    "&#xFFFFFFFFFFFFFFFF;",
  )
  let d77 = "0".repeat(75) + "65"
  let d78 = "0".repeat(76) + "65"
  let h76 = "0".repeat(74) + "41"
  let h77 = "0".repeat(75) + "41"
  assert_eq(@corpus.decode_html_entities("&#" + d77 + ";"), "A")
  assert_eq(@corpus.decode_html_entities("&#" + d78 + ";"), "&#" + d78 + ";")
  assert_eq(@corpus.decode_html_entities("&#x" + h76 + ";"), "A")
  assert_eq(@corpus.decode_html_entities("&#x" + h77 + ";"), "&#x" + h77 + ";")
  let named = "A &amp; B &lt; C &gt; &quot;D&quot; &apos;E&apos; F&nbsp;G &mdash; &ndash; &hellip; &copy; &reg; &trade; &lsquo;q&rsquo; &ldquo;Q&rdquo; &bull; &middot;"
  assert_eq(
    @corpus.decode_html_entities(named),
    "A & B < C > \"D\" 'E' F G \u{2014} \u{2013} \u{2026} \u{00A9} \u{00AE} \u{2122} \u{2018}q\u{2019} \u{201C}Q\u{201D} \u{2022} \u{00B7}",
  )
  assert_eq(
    @corpus.decode_html_entities("&AMP; &LT; &GT; &QUOT; &COPY; &REG;"),
    "& < > \" \u{00A9} \u{00AE}",
  )
  assert_eq(
    @corpus.decode_html_entities("&Amp; &Lt; &Copy; &APOS; &NBSP;"),
    "&Amp; &Lt; &Copy; &APOS; &NBSP;",
  )
  assert_eq(@corpus.decode_html_entities("&amp;lt;"), "&lt;")
  assert_eq(@corpus.decode_html_entities("&&amp;"), "&&")
  assert_eq(
    @corpus.decode_html_entities("&; &#; &#x; &amp &#65"),
    "&; &#; &#x; &amp &#65",
  )
  assert_eq(@corpus.decode_html_entities(""), "")
  assert_eq(
    @corpus.decode_html_entities("plain text 中文 😀"),
    "plain text 中文 😀",
  )
  let alphabet = [
    "&", "#", "x", "X", "0", "1", "6", "5", ";", "a", "m", "p", "l", "t", "g", "q",
    "u", "o", "s", " ", "<", ">", "中", "-", "+", "A", "M", "P", "L", "T", "G",
    "Q", "U", "O", "S", "e", "c", "r", "i", "d", "n", "b", "h", "f", "9",
  ]
  for seed in 0..<200 {
    let mut state = (seed.to_uint64() + 13UL) * 0x9e3779b97f4a7c15UL
    let sb = StringBuilder()
    state = b14_next(state)
    let n = (state >> 33).to_int() % 30
    for _ in 0..<n {
      state = b14_next(state)
      sb.write_string(alphabet[(state >> 33).to_int() % alphabet.length()])
    }
    let raw = sb.to_string()
    let got = @corpus.decode_html_entities(raw)
    let expected = b14_ref_decode(raw)
    assert_eq(got, expected)
    assert_true(b14_count_chars(got) <= b14_count_chars(raw))
    assert_false(b14_has_nonws_control(got))
  }
}

///|
test "B14 encoding fuzz: charset matrix, BOM override, control stripping, and tiny scan bounds" {
  let relaxed = b14_relaxed_config()
  let win_body = b"<html><head><title>Caf\xe9</title></head><body><p>\x93MoonBit\x94 r\xe9sum\xe9 \x97 archival corpus extraction for European legacy documents works cleanly without replacement characters.</p></body></html>"
  let win_types = [
    "text/html; charset=windows-1252", "text/html; charset=WINDOWS-1252", "text/html; charset=\"windows-1252\"",
    "text/html; charset='windows-1252'", "text/html; charset= windows-1252 ", "text/html; charset=iso-8859-1",
    "text/html; charset=ISO-8859-1", "text/html; charset=iso_8859-1", "text/html; charset=latin1",
    "text/html; charset=latin-1", "text/html; charset=cp1252", "text/html; charset=windows-1252; foo=bar",
    "text/html; foo=bar; charset=windows-1252", "text/html; charset=windows-1252; charset=utf-8",
    "TEXT/HTML; CHARSET=Windows-1252", "application/xhtml+xml; charset=windows-1252",
    "text/html;charset=windows-1252", "text/html; charset = \"windows-1252\"", "text/html; charset=windows-1252;",
    "text/html; charset=\"windows-1252\" ;",
  ]
  for idx in 0..<win_types.length() {
    let ct = win_types[idx]
    let rec = b14_response("win-" + idx.to_string(), ct, win_body)
    let pipe = @corpus.CorpusPipeline::new(config=relaxed)
    match pipe.feed_record(rec) {
      @corpus.Kept(doc) => {
        assert_eq(doc.title, Some("Café"))
        assert_true(
          doc.text.contains("\u{201C}MoonBit\u{201D} résumé \u{2014}"),
        )
        assert_false(doc.text.contains("\u{FFFD}"))
        assert_false(b14_has_nonws_control(doc.text))
      }
      other =>
        fail(
          "expected Kept for charset variant \{ct}, got \{Debug::to_repr(other).to_string()}",
        )
    }
  }
  let utf8_types = [
    "text/html; charset=utf-8", "text/html; charset=bogus", "text/html", "text/html; charset=",
    "text/html; charset=\"\"", "text/html; charset=\"windows-1252", "text/html; charset=windows-1252 extra",
    "text/html; charset=utf-8; charset=windows-1252",
  ]
  for idx in 0..<utf8_types.length() {
    let ct = utf8_types[idx]
    let rec = b14_response("utf8-" + idx.to_string(), ct, win_body)
    let pipe = @corpus.CorpusPipeline::new(config=relaxed)
    match pipe.feed_record(rec) {
      @corpus.Kept(doc) => {
        assert_true(doc.text.contains("\u{FFFD}"))
        assert_false(doc.title == Some("Café"))
      }
      other =>
        fail(
          "expected Kept for utf8 fallback \{ct}, got \{Debug::to_repr(other).to_string()}",
        )
    }
  }
  let bom_body = b"\xef\xbb\xbf<html><head><title>BOM Title</title></head><body><p>UTF-8 BOM content must override a legacy windows-1252 charset header and decode cleanly without mojibake.</p></body></html>"
  for
    ct in [
      "text/html; charset=windows-1252", "text/html; charset=iso-8859-1", "text/html; charset=utf-8",
    ] {
    let rec = b14_response("bom", ct, bom_body)
    let pipe = @corpus.CorpusPipeline::new(config=relaxed)
    match pipe.feed_record(rec) {
      @corpus.Kept(doc) => {
        assert_eq(doc.title, Some("BOM Title"))
        assert_true(doc.text.contains("UTF-8 BOM content must override"))
        assert_false(doc.text.contains("\u{FFFD}"))
      }
      other =>
        fail(
          "expected BOM override Kept for \{ct}, got \{Debug::to_repr(other).to_string()}",
        )
    }
  }
  let ctrl_body = b"<p>A\x81B\x8dC\x8fD\x90E\x9dF\x00G\x07H\x93I\x94J\xe9K</p>"
  let ctrl_rec = b14_response(
    "win-ctrl", "text/html; charset=windows-1252", ctrl_body,
  )
  let ctrl_pipe = @corpus.CorpusPipeline::new(config=relaxed)
  match ctrl_pipe.feed_record(ctrl_rec) {
    @corpus.Kept(doc) => {
      assert_eq(doc.text, "ABCDEFGH\u{201C}I\u{201D}JéK")
      assert_false(b14_has_nonws_control(doc.text))
      assert_false(doc.text.contains("\u{FFFD}"))
    }
    other =>
      fail(
        "expected win1252 control-stripped Kept, got \{Debug::to_repr(other).to_string()}",
      )
  }
  let tiny_html = "<!DOCTYPE html><html><head><title>Tiny 标题</title></head><body><main><p>中文内容 é 😀 MoonBit archival text for truncation testing.</p></main></body></html>"
  let tiny_plain = @utf8.encode(tiny_html)
  let tiny_bodies : Array[(String, String, Bytes)] = [
    ("plain", "", tiny_plain),
    ("gzip", "gzip", @gzip.compress(tiny_plain, level=6)),
    ("deflate-raw", "deflate", @gzip.deflate_raw(tiny_plain, level=6)),
    ("deflate-zlib", "deflate", b14_zlib(tiny_plain, level=6)),
  ]
  for tb in tiny_bodies {
    let (label, enc, body) = tb
    for max_scan in [1, 2, 3, 5, 7, 11, 16, 32, 64, 128, 256] {
      let headers = "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\n" +
        (if enc.is_empty() { "" } else { "Content-Encoding: " + enc + "\r\n" }) +
        "\r\n"
      let rec = @codec.build_response(
        record_id="<urn:uuid:tiny-" + label + "-" + max_scan.to_string() + ">",
        date="2026-12-24T00:00:00Z",
        target_uri="https://enc.example.org/tiny/" +
          label +
          "/" +
          max_scan.to_string(),
        @utf8.encode(headers) + body,
      )
      let cfg : @corpus.CorpusConfig = {
        ..relaxed,
        max_html_scan_bytes: max_scan,
      }
      let pipe = @corpus.CorpusPipeline::new(config=cfg)
      match pipe.feed_record(rec) {
        @corpus.Kept(doc) => {
          assert_false(doc.text.contains("\u{FFFD}"))
          assert_eq(doc.char_count, b14_count_chars(doc.text))
          assert_true(doc.char_count <= max_scan)
          assert_false(b14_has_nonws_control(doc.text))
        }
        other =>
          fail(
            "expected Kept for tiny \{label} max=\{max_scan}, got \{Debug::to_repr(other).to_string()}",
          )
      }
    }
  }
  // Chained encodings with mixed case, identity tokens, and whitespace.
  let chain_html = "<!DOCTYPE html><html><head><title>Chain Title</title></head><body><main><p>Chained content-encoding layers with mixed case tokens and identity entries decode cleanly through the corpus pipeline.</p></main></body></html>"
  let chain_plain = @utf8.encode(chain_html)
  let chain_body = @gzip.compress(
    @gzip.deflate_raw(@gzip.compress(chain_plain, level=6), level=6),
    level=6,
  )
  let chain_payload = @utf8.encode(
      "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Encoding: GZIP, identity, DEFLATE, gzip\r\n\r\n",
    ) +
    chain_body
  let chain_rec = @codec.build_response(
    record_id="<urn:uuid:chain3>",
    date="2026-12-24T00:00:00Z",
    target_uri="https://enc.example.org/chain3",
    chain_payload,
  )
  let chain_pipe = @corpus.CorpusPipeline::new(config=relaxed)
  match chain_pipe.feed_record(chain_rec) {
    @corpus.Kept(doc) => {
      assert_eq(doc.title, Some("Chain Title"))
      assert_true(doc.text.contains("Chained content-encoding layers"))
    }
    other =>
      fail(
        "expected 3-layer mixed-case chain Kept, got \{Debug::to_repr(other).to_string()}",
      )
  }
  let unsupported_payload = @utf8.encode(
      "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Encoding: BR\r\n\r\n",
    ) +
    chain_plain
  let unsupported_rec = @codec.build_response(
    record_id="<urn:uuid:br-upper>",
    date="2026-12-24T00:00:00Z",
    target_uri="https://enc.example.org/br-upper",
    unsupported_payload,
  )
  let unsupported_pipe = @corpus.CorpusPipeline::new(config=relaxed)
  assert_true(
    unsupported_pipe.feed_record(unsupported_rec)
    is @corpus.DroppedLowQuality("unsupported content-encoding: br"),
  )
  assert_eq(unsupported_pipe.unsupported_encoding_counts().get("br"), Some(1))
  // Random byte bodies across charsets never panic and keep text invariants.
  let charsets = [
    "utf-8", "windows-1252", "iso-8859-1", "latin1", "cp1252", "latin-1", "iso_8859-1",
    "bogus", "",
  ]
  for seed in 0..<20 {
    let mut state = (seed.to_uint64() + 19UL) * 0xbf58476d1ce4e5b9UL
    state = b14_next(state)
    let n = (state >> 33).to_int() % 120
    let arr : Array[Byte] = []
    for _ in 0..<n {
      state = b14_next(state)
      arr.push(((state >> 33) & 0xffUL).to_int().to_byte())
    }
    let body = Bytes::from_array(arr[:])
    for ci in 0..<charsets.length() {
      let cs = charsets[ci]
      let ct = if cs.is_empty() {
        "text/html"
      } else {
        "text/html; charset=" + cs
      }
      let rec = b14_response(
        "rand-" + seed.to_string() + "-" + ci.to_string(),
        ct,
        body,
      )
      let pipe = @corpus.CorpusPipeline::new(config=relaxed)
      match pipe.feed_record(rec) {
        @corpus.Kept(doc) => {
          assert_eq(doc.char_count, b14_count_chars(doc.text))
          assert_false(b14_has_nonws_control(doc.text))
          assert_true(doc.alpha_ratio >= 0.0 && doc.alpha_ratio <= 1.0)
          assert_true(
            doc.duplicate_line_ratio >= 0.0 && doc.duplicate_line_ratio <= 1.0,
          )
          assert_true(
            doc.unique_token_ratio >= 0.0 && doc.unique_token_ratio <= 1.0,
          )
          assert_true(doc.quality_score >= 0.0 && doc.quality_score <= 1.0)
          assert_eq(doc.content_sha256.length(), 64)
          assert_eq(doc.simhash.length(), 16)
          if cs == "windows-1252" ||
            cs == "iso-8859-1" ||
            cs == "latin1" ||
            cs == "cp1252" ||
            cs == "latin-1" ||
            cs == "iso_8859-1" {
            assert_false(doc.text.contains("\u{FFFD}"))
          }
        }
        _ => ()
      }
    }
  }
}
