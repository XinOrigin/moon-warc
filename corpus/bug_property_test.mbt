// Self-contained deterministic property tests for corpus bugs fixed in
// v0.8.2-v0.8.7. Helpers are prefixed `bpc_` and do not depend on other test
// files.

///|
fn bpc_u32_le(buf : Array[Byte], v : UInt32) -> Unit {
  buf.push((v & 0xffU).to_byte())
  buf.push(((v >> 8) & 0xffU).to_byte())
  buf.push(((v >> 16) & 0xffU).to_byte())
  buf.push(((v >> 24) & 0xffU).to_byte())
}

///|
fn bpc_adler32(data : BytesView) -> UInt32 {
  let mut s1 = 1U
  let mut s2 = 0U
  for i in 0..<data.length() {
    s1 = (s1 + data[i].to_uint()) % 65521U
    s2 = (s2 + s1) % 65521U
  }
  (s2 << 16) | s1
}

///|
fn bpc_zlib_deflate(data : BytesView) -> Bytes {
  let raw = @gzip.deflate_raw(data, level=6)
  let buf : Array[Byte] = [b'\x78', b'\x9c']
  for i in 0..<raw.length() {
    buf.push(raw[i])
  }
  let ad = bpc_adler32(data)
  buf.push(((ad >> 24) & 0xffU).to_byte())
  buf.push(((ad >> 16) & 0xffU).to_byte())
  buf.push(((ad >> 8) & 0xffU).to_byte())
  buf.push((ad & 0xffU).to_byte())
  Bytes::from_array(buf)
}

///|
fn bpc_gzip_stored_blocks(data : BytesView, empty_blocks : Int32) -> Bytes {
  let buf : Array[Byte] = [
    b'\x1f', b'\x8b', b'\x08', b'\x00', b'\x00', b'\x00', b'\x00', b'\x00', b'\x00',
    b'\x03',
  ]
  for _ in 0..<empty_blocks {
    buf.push(b'\x00')
    buf.push(b'\x00')
    buf.push(b'\x00')
    buf.push(b'\xff')
    buf.push(b'\xff')
  }
  buf.push(b'\x01')
  let len = data.length()
  buf.push((len & 0xff).to_byte())
  buf.push(((len >> 8) & 0xff).to_byte())
  let nlen = len ^ 0xffff
  buf.push((nlen & 0xff).to_byte())
  buf.push(((nlen >> 8) & 0xff).to_byte())
  for i in 0..<data.length() {
    buf.push(data[i])
  }
  let crc = @gzip.crc32(data)
  bpc_u32_le(buf, crc)
  bpc_u32_le(buf, len.reinterpret_as_uint())
  Bytes::from_array(buf)
}

///|
fn bpc_response(
  id : String,
  url : String,
  html : Bytes,
  content_type~ : String = "text/html; charset=utf-8",
  content_encoding~ : String = "",
  status~ : Int32 = 200,
  date~ : String = "2026-12-24T00:00:00Z",
) -> @codec.WarcRecord {
  let mut hdr = "HTTP/1.1 " +
    status.to_string() +
    " OK\r\nContent-Type: " +
    content_type +
    "\r\n"
  if !content_encoding.is_empty() {
    hdr = hdr + "Content-Encoding: " + content_encoding + "\r\n"
  }
  hdr = hdr + "Content-Length: " + html.length().to_string() + "\r\n\r\n"
  @codec.build_response(
    record_id=id,
    date~,
    target_uri=url,
    @utf8.encode(hdr) + html,
  )
}

///|
fn bpc_config(
  min_chars~ : Int32 = 1,
  min_alpha_ratio~ : Double = 0.5,
  max_duplicate_line_ratio~ : Double = 1.0,
  min_unique_token_ratio~ : Double = 0.0,
  dedup_mode~ : @corpus.DedupMode = @corpus.ExactOnly,
  max_html_scan_bytes~ : Int32 = 1048576,
  max_chars~ : Int32 = 500000,
) -> @corpus.CorpusConfig {
  {
    ..@corpus.CorpusConfig::default(),
    min_chars,
    max_chars,
    min_alpha_ratio,
    max_duplicate_line_ratio,
    min_unique_token_ratio,
    dedup_mode,
    max_html_scan_bytes,
  }
}

///|
fn bpc_lcg_next(state : Int64) -> Int64 {
  (state * 6364136223846793005L + 1442695040888963407L) & 0x7fffffffffffffffL
}

///|
test "bug CORP-01: self-closing only applies to void and foreign svg/math tags" {
  let span = @corpus.extract_html_text(b"<p>before<span/>after</p>")
  assert_true(span.text.contains("beforeafter"))
  let div = @corpus.extract_html_text(b"<p>before<div/>after</p>")
  assert_true(div.text.contains("before"))
  assert_true(div.text.contains("after"))
  let br = @corpus.extract_html_text(b"<p>before<br/>after</p>")
  assert_true(br.text.contains("before"))
  assert_true(br.text.contains("after"))
  // Foreign self-closing <svg/> and <math/> must not swallow following text.
  let svg_self = @corpus.extract_html_text(b"<svg/>after")
  assert_eq(svg_self.text, "after")
  let math_self = @corpus.extract_html_text(b"<math/>after")
  assert_eq(math_self.text, "after")
  // Non-self-closing <svg> still skips its subtree.
  let svg_skip = @corpus.extract_html_text(
    b"<svg><text>hidden</text></svg><p>visible</p>",
  )
  assert_eq(svg_skip.text, "visible")
  // Non-void self-closing <script/> is still a start tag in HTML5, so it
  // enters raw-text mode until </script> and swallows following text.
  let script_self = @corpus.extract_html_text(b"<script/>visible<p>after</p>")
  assert_eq(script_self.text, "")
}

///|
test "bug CORP-02: huge quoted attributes are linear and unclosed quotes recover at EOF" {
  let huge = "a".repeat(100000)
  let html = "<div data-x=\"" + huge + "\">AFTER</div>"
  let out = @corpus.extract_html_text(@utf8.encode(html))
  assert_eq(out.text, "AFTER")
  // Run several times to catch accidental quadratic behavior.
  for _ in 0..<5 {
    let again = @corpus.extract_html_text(@utf8.encode(html))
    assert_eq(again.text, "AFTER")
  }
  // Unclosed double-quoted attribute at EOF falls back to first '>'.
  let unclosed = @corpus.extract_html_text(b"<div title=\"unclosed>VISIBLE")
  assert_true(unclosed.text.contains("VISIBLE"))
  // Unclosed single-quoted attribute at EOF.
  let unclosed_sq = @corpus.extract_html_text(b"<div title='unclosed>VISIBLE")
  assert_true(unclosed_sq.text.contains("VISIBLE"))
}

///|
test "bug CORP-03: implicit head closure and bare text before body are extracted" {
  let normal = @corpus.extract_html_text(
    b"<html><head><title>T</title></head><body>BODY</body></html>",
  )
  assert_eq(normal.title, Some("T"))
  assert_eq(normal.text, "BODY")
  let bare = @corpus.extract_html_text(b"<head><title>T</title>bare text")
  assert_eq(bare.title, Some("T"))
  assert_eq(bare.text, "bare text")
  let meta = @corpus.extract_html_text(b"<head><meta charset=\"utf-8\">visible")
  assert_eq(meta.text, "visible")
  let body = @corpus.extract_html_text(b"<head><title>T</title><body>B</body>")
  assert_eq(body.title, Some("T"))
  assert_eq(body.text, "B")
  // Text inside <head> metadata tags is not emitted as body text.
  let only_head = @corpus.extract_html_text(
    b"<head><title>Only Title</title><meta name=\"x\" content=\"y\"></head>",
  )
  assert_eq(only_head.title, Some("Only Title"))
  assert_eq(only_head.text, "")
}

///|
test "bug CORP-04: UTF-8 BOM is stripped and overrides legacy charset" {
  let bom_html = b"\xef\xbb\xbf<html><head><title>BOM Title</title></head><body>Hello</body></html>"
  let out = @corpus.extract_html_text(bom_html)
  assert_eq(out.title, Some("BOM Title"))
  assert_eq(out.text, "Hello")
  let title = @corpus.extract_html_title(bom_html)
  assert_eq(title, Some("BOM Title"))
  // BOM + UTF-8 bytes with charset=iso-8859-1 must decode as UTF-8.
  let utf8_body = @utf8.encode(
    "<html><head><title>世界</title></head><body>你好世界</body></html>",
  )
  let bom_utf8 = b"\xef\xbb\xbf" + utf8_body
  let rec = bpc_response(
    "<urn:uuid:bpc-corp-04>",
    "https://example.org/bom",
    bom_utf8,
    content_type="text/html; charset=iso-8859-1",
  )
  let pipeline = @corpus.CorpusPipeline::new(config=bpc_config())
  match pipeline.feed_record(rec) {
    @corpus.Kept(doc) => {
      assert_eq(doc.title, Some("世界"))
      assert_eq(doc.text, "你好世界")
      assert_eq(doc.language, "zh")
    }
    other => fail("expected Kept, got \{Debug::to_repr(other)}")
  }
}

///|
test "bug CORP-05: ISO-8859-1/Win1252 charset decoding omits undefined and control bytes" {
  let html = b"<html><head><title>Win1252</title></head><body>price \x80 \x93quote\x94 caf\xe9 \x81\x8d\x8f\x90\x9d\x01\x7f end</body></html>"
  for charset in ["iso-8859-1", "windows-1252", "cp1252", "latin1"] {
    let rec = bpc_response(
      "<urn:uuid:bpc-corp-05-\{charset}>",
      "https://example.org/win1252",
      html,
      content_type="text/html; charset=" + charset,
    )
    let pipeline = @corpus.CorpusPipeline::new(config=bpc_config())
    match pipeline.feed_record(rec) {
      @corpus.Kept(doc) => {
        assert_eq(doc.title, Some("Win1252"))
        // Undefined Win1252 bytes and C0/DEL controls must be omitted
        // entirely (no replacement characters or stray bytes).
        assert_eq(doc.text, "price € “quote” café end")
      }
      other =>
        fail("expected Kept for \{charset}, got \{Debug::to_repr(other)}")
    }
  }
}

///|
test "bug CORP-06: Unicode whitespace collapses and numeric entity controls are handled" {
  let out = @corpus.extract_html_text(
    @utf8.encode(
      "<p>alpha\u00a0\u2002beta\u3000\u0007gamma\u0085delta\u2028epsilon</p>",
    ),
  )
  assert_eq(out.text, "alpha beta gamma delta epsilon")
  // Numeric entity mapping: C0/C1 controls omitted, Win1252 mapped, invalid kept.
  assert_eq(@corpus.decode_html_entities("A&#1;B&#x7F;C"), "ABC")
  assert_eq(
    @corpus.decode_html_entities("A&#x81;B&#x8D;C&#x90;D&#x9D;E"),
    "ABCDE",
  )
  assert_eq(
    @corpus.decode_html_entities("&#x80;&#x93;&#x94;&#x9F;"),
    "€“”Ÿ",
  )
  assert_eq(@corpus.decode_html_entities("&#0;"), "&#0;")
  assert_eq(@corpus.decode_html_entities("&#xD800;"), "&#xD800;")
  assert_eq(@corpus.decode_html_entities("&#x110000;"), "&#x110000;")
  assert_eq(@corpus.decode_html_entities("&#x1F680;"), "🚀")
  assert_eq(@corpus.decode_html_entities("&#x00E9;"), "é")
}

///|
test "bug CORP-07: unclosed processing instructions and incomplete tags at EOF recover" {
  let closed = @corpus.extract_html_text(b"<?xml version=\"1.0\"?><p>Hello</p>")
  assert_eq(closed.text, "Hello")
  let unclosed = @corpus.extract_html_text(b"<?php echo \"x\" ><p>After</p>")
  assert_eq(unclosed.text, "After")
  let dangling = @corpus.extract_html_text(b"<?unclosed")
  assert_eq(dangling.text, "")
  let incomplete = @corpus.extract_html_text(b"<p>Hello<div")
  assert_eq(incomplete.text, "Hello")
  let bare_lt = @corpus.extract_html_text(b"<p>Hello<")
  assert_eq(bare_lt.text, "Hello<")
  let incomplete_attr = @corpus.extract_html_text(
    b"<p>Hello<div title=\"unclosed",
  )
  assert_eq(incomplete_attr.text, "Hello")
  let incomplete_comment = @corpus.extract_html_text(b"<p>Hello<!-- unclosed")
  assert_eq(incomplete_comment.text, "Hello")
}

///|
test "bug CORP-08: raw-text tags are not raw inside foreign SVG/MathML content" {
  let math = @corpus.extract_html_text(
    b"<math><script>alpha<b>beta</b></script></math>",
  )
  assert_true(math.text.contains("alpha"))
  assert_true(math.text.contains("beta"))
  let math_style = @corpus.extract_html_text(
    b"<math><style>css<b>bold</b></style></math>",
  )
  assert_true(math_style.text.contains("css"))
  assert_true(math_style.text.contains("bold"))
  // Normal HTML raw-text tags still skip their content.
  let normal = @corpus.extract_html_text(
    b"<script>var x = \"<p>no</p>\";</script><p>yes</p>",
  )
  assert_eq(normal.text, "yes")
  let style = @corpus.extract_html_text(
    b"<style>p { color: red; }</style><p>visible</p>",
  )
  assert_eq(style.text, "visible")
  // SVG subtree remains skipped even with script content.
  let svg = @corpus.extract_html_text(
    b"<svg><script>hidden</script></svg><p>after</p>",
  )
  assert_eq(svg.text, "after")
}

///|
test "bug CORP-09: fullwidth Latin detection and Unicode case folding dedup" {
  assert_eq(
    @corpus.detect_script_language("Ｈｅｌｌｏ ｗｏｒｌｄ"),
    "en",
  )
  assert_eq(@corpus.detect_script_language("ＡＢＣＤＥ"), "en")
  assert_eq(@corpus.detect_script_language("Hello world"), "en")
  assert_eq(@corpus.detect_script_language("12345 67890"), "unknown")
  // Exact dedup folds fullwidth Latin, ẞ/ß, ſ/s, Greek final sigma, and Ơ/ơ.
  let pipeline = @corpus.CorpusPipeline::new(config=bpc_config())
  let text1 = "The quick brown fox jumps over the lazy dog and then runs through the forest with ẞ ſ Σ Ơ"
  let text2 = "ＴＨＥ ＱＵＩＣＫ ＢＲＯＷＮ ＦＯＸ ＪＵＭＰＳ ＯＶＥＲ ＴＨＥ ＬＡＺＹ ＤＯＧ ＡＮＤ ＴＨＥＮ ＲＵＮＳ ＴＨＲＯＵＧＨ ＴＨＥ ＦＯＲＥＳＴ ＷＩＴＨ ß s ς ơ"
  let r1 = bpc_response(
    "<urn:uuid:bpc-corp-09-a>",
    "https://example.org/fold-a",
    @utf8.encode("<p>" + text1 + "</p>"),
  )
  let r2 = bpc_response(
    "<urn:uuid:bpc-corp-09-b>",
    "https://example.org/fold-b",
    @utf8.encode("<p>" + text2 + "</p>"),
  )
  match pipeline.feed_record(r1) {
    @corpus.Kept(_) => ()
    other => fail("expected first doc Kept, got \{Debug::to_repr(other)}")
  }
  match pipeline.feed_record(r2) {
    @corpus.DroppedExactDup(orig) => assert_eq(orig, "<urn:uuid:bpc-corp-09-a>")
    other => fail("expected DroppedExactDup, got \{Debug::to_repr(other)}")
  }
}

///|
test "bug CORP-10: Arabic letters/digits and Indic/Thai/fullwidth digits are classified consistently" {
  assert_eq(@corpus.detect_script_language("مرحبا بالعالم"), "ar")
  assert_eq(@corpus.detect_script_language("مرحبا ١٢٣٤٥"), "ar")
  assert_eq(@corpus.detect_script_language("١٢٣٤٥ ٦٧٨٩٠"), "unknown")
  // Arabic letters + Arabic-Indic digits: digits are not letters, so ratio is 0.5.
  let pipeline = @corpus.CorpusPipeline::new(
    config=bpc_config(min_alpha_ratio=0.8),
  )
  let arabic_mixed = bpc_response(
    "<urn:uuid:bpc-corp-10-ar>",
    "https://example.org/ar",
    @utf8.encode("<p>مرحبا ١٢٣٤٥</p>"),
  )
  match pipeline.feed_record(arabic_mixed) {
    @corpus.DroppedLowQuality(reason) => assert_eq(reason, "low alpha_ratio")
    other => fail("expected low alpha_ratio, got \{Debug::to_repr(other)}")
  }
  let arabic_letters = bpc_response(
    "<urn:uuid:bpc-corp-10-ar2>",
    "https://example.org/ar2",
    @utf8.encode("<p>مرحبا بالعالم الجميل</p>"),
  )
  match pipeline.feed_record(arabic_letters) {
    @corpus.Kept(doc) => assert_eq(doc.language, "ar")
    other => fail("expected Arabic Kept, got \{Debug::to_repr(other)}")
  }
  // Indic and Thai digits are excluded from the letter ratio.
  for digits in ["१२३४५", "๑๒๓๔๕", "１２３４５"] {
    let p = @corpus.CorpusPipeline::new(config=bpc_config(min_alpha_ratio=0.5))
    let rec = bpc_response(
      "<urn:uuid:bpc-corp-10-digits>",
      "https://example.org/digits",
      @utf8.encode("<p>" + digits + "</p>"),
    )
    match p.feed_record(rec) {
      @corpus.DroppedLowQuality(reason) => assert_eq(reason, "low alpha_ratio")
      other =>
        fail(
          "expected low alpha_ratio for \{digits}, got \{Debug::to_repr(other)}",
        )
    }
  }
  // Thai letters are counted as letters.
  let thai = @corpus.CorpusPipeline::new(config=bpc_config())
  let thai_rec = bpc_response(
    "<urn:uuid:bpc-corp-10-thai>",
    "https://example.org/thai",
    @utf8.encode("<p>สวัสดีชาวโลก</p>"),
  )
  match thai.feed_record(thai_rec) {
    @corpus.Kept(doc) => assert_true(doc.alpha_ratio > 0.9)
    other => fail("expected Thai Kept, got \{Debug::to_repr(other)}")
  }
}

///|
test "bug CORP-11: deflate zlib trailer/Adler32 validation and raw deflate fallback" {
  let html = @utf8.encode(
    "<html><body><p>The quick brown fox jumps over the lazy dog repeatedly in a long sentence.</p></body></html>",
  )
  let zlib = bpc_zlib_deflate(html[:])
  let ok_rec = bpc_response(
    "<urn:uuid:bpc-corp-11-ok>",
    "https://example.org/deflate",
    zlib,
    content_encoding="deflate",
  )
  let pipeline = @corpus.CorpusPipeline::new(config=bpc_config())
  match pipeline.feed_record(ok_rec) {
    @corpus.Kept(doc) => assert_true(doc.text.contains("quick brown fox"))
    other => fail("expected deflate Kept, got \{Debug::to_repr(other)}")
  }
  // Corrupt Adler-32 trailer must fail closed.
  let bad_adler = Bytes::makei(zlib.length(), fn(i) {
    if i == zlib.length() - 1 {
      (zlib[i].to_int() ^ 0xff).to_byte()
    } else {
      zlib[i]
    }
  })
  let bad_rec = bpc_response(
    "<urn:uuid:bpc-corp-11-bad>",
    "https://example.org/deflate-bad",
    bad_adler,
    content_encoding="deflate",
  )
  let p2 = @corpus.CorpusPipeline::new(config=bpc_config())
  match p2.feed_record(bad_rec) {
    @corpus.DroppedLowQuality(reason) =>
      assert_true(reason.contains("Adler-32 checksum mismatch"))
    other => fail("expected Adler-32 mismatch, got \{Debug::to_repr(other)}")
  }
  // Truncated zlib trailer must fail closed.
  let truncated = zlib[0:zlib.length() - 2].to_owned()
  let trunc_rec = bpc_response(
    "<urn:uuid:bpc-corp-11-trunc>",
    "https://example.org/deflate-trunc",
    truncated,
    content_encoding="deflate",
  )
  let p3 = @corpus.CorpusPipeline::new(config=bpc_config())
  match p3.feed_record(trunc_rec) {
    @corpus.DroppedLowQuality(reason) =>
      assert_true(reason.contains("truncated deflate zlib Adler-32 trailer"))
    other => fail("expected truncated trailer, got \{Debug::to_repr(other)}")
  }
  // Raw RFC 1951 deflate without a zlib header still decodes via fallback.
  let raw = @gzip.deflate_raw(html, level=6)
  let raw_rec = bpc_response(
    "<urn:uuid:bpc-corp-11-raw>",
    "https://example.org/deflate-raw",
    raw,
    content_encoding="deflate",
  )
  let p4 = @corpus.CorpusPipeline::new(config=bpc_config())
  match p4.feed_record(raw_rec) {
    @corpus.Kept(doc) => assert_true(doc.text.contains("quick brown fox"))
    other => fail("expected raw deflate Kept, got \{Debug::to_repr(other)}")
  }
}

///|
test "bug CORP-12: >1.2 MiB deflated HTML is decoded as a bounded prefix" {
  let words = [
    "alpha", "bravo", "charlie", "delta", "echo", "foxtrot", "golf", "hotel", "india",
    "juliet", "kilo", "lima", "mike", "november", "oscar", "papa",
  ]
  let sb = StringBuilder()
  sb.write_string("<html><body><p>")
  let mut state = 0x1234abcdL
  let mut total_chars = 0
  while total_chars < 1300000 {
    state = bpc_lcg_next(state)
    let w = words[(state % 16L).to_int()]
    sb.write_string(w)
    sb.write_char(' ')
    total_chars = total_chars + w.length() + 1
  }
  sb.write_string("</p></body></html>")
  let html = @utf8.encode(sb.to_string())
  let gz = @gzip.compress(html, level=6)
  let rec = bpc_response(
    "<urn:uuid:bpc-corp-12>",
    "https://example.org/big",
    gz,
    content_encoding="gzip",
  )
  let pipeline = @corpus.CorpusPipeline::new(
    config=bpc_config(
      min_chars=1000,
      min_unique_token_ratio=0.0,
      max_duplicate_line_ratio=1.0,
      max_chars=2000000,
    ),
  )
  match pipeline.feed_record(rec) {
    @corpus.Kept(doc) => {
      assert_true(doc.char_count > 500000)
      assert_true(doc.char_count <= 1048576)
      assert_true(doc.text.contains("alpha") || doc.text.contains("bravo"))
    }
    other =>
      fail("expected big deflated HTML Kept, got \{Debug::to_repr(other)}")
  }
}

///|
test "bug CORP-13: empty stored blocks and excessive empty gzip members fail closed" {
  let html = @utf8.encode(
    "<html><body><p>The quick brown fox jumps over the lazy dog in the meadow.</p></body></html>",
  )
  // Many zero-length stored blocks produce no output and must be rejected.
  let bomb = bpc_gzip_stored_blocks(html[:], 10000)
  let bomb_rec = bpc_response(
    "<urn:uuid:bpc-corp-13-bomb>",
    "https://example.org/empty-blocks",
    bomb,
    content_encoding="gzip",
  )
  let p1 = @corpus.CorpusPipeline::new(config=bpc_config())
  match p1.feed_record(bomb_rec) {
    @corpus.DroppedLowQuality(reason) =>
      assert_true(reason.contains("produces no output"))
    other =>
      fail(
        "expected empty stored block rejection, got \{Debug::to_repr(other)}",
      )
  }
  // A few empty stored blocks followed by real data are accepted.
  let ok = bpc_gzip_stored_blocks(html[:], 10)
  let ok_rec = bpc_response(
    "<urn:uuid:bpc-corp-13-ok>",
    "https://example.org/empty-blocks-ok",
    ok,
    content_encoding="gzip",
  )
  let p2 = @corpus.CorpusPipeline::new(config=bpc_config())
  match p2.feed_record(ok_rec) {
    @corpus.Kept(doc) => assert_true(doc.text.contains("quick brown fox"))
    other => fail("expected stored-block Kept, got \{Debug::to_repr(other)}")
  }
  // More than 64 consecutive empty gzip members fail closed.
  let empty_member = @gzip.compress(b"")
  let buf : Array[Byte] = []
  for _ in 0..<70 {
    for i in 0..<empty_member.length() {
      buf.push(empty_member[i])
    }
  }
  let real_member = @gzip.compress(html, level=6)
  for i in 0..<real_member.length() {
    buf.push(real_member[i])
  }
  let many_rec = bpc_response(
    "<urn:uuid:bpc-corp-13-many>",
    "https://example.org/many-empty",
    Bytes::from_array(buf),
    content_encoding="gzip",
  )
  let p3 = @corpus.CorpusPipeline::new(config=bpc_config())
  match p3.feed_record(many_rec) {
    @corpus.DroppedLowQuality(reason) =>
      assert_true(reason.contains("too many empty members"))
    other =>
      fail("expected empty member rejection, got \{Debug::to_repr(other)}")
  }
  // A small number of empty members before real data is accepted.
  let buf2 : Array[Byte] = []
  for _ in 0..<10 {
    for i in 0..<empty_member.length() {
      buf2.push(empty_member[i])
    }
  }
  for i in 0..<real_member.length() {
    buf2.push(real_member[i])
  }
  let few_rec = bpc_response(
    "<urn:uuid:bpc-corp-13-few>",
    "https://example.org/few-empty",
    Bytes::from_array(buf2),
    content_encoding="gzip",
  )
  let p4 = @corpus.CorpusPipeline::new(config=bpc_config())
  match p4.feed_record(few_rec) {
    @corpus.Kept(doc) => assert_true(doc.text.contains("quick brown fox"))
    other =>
      fail("expected few empty members Kept, got \{Debug::to_repr(other)}")
  }
}

///|
test "bug CORP-14: chained Content-Encoding budget and unsupported encoding counts" {
  let html = @utf8.encode(
    "<html><body><p>The quick brown fox jumps over the lazy dog in the meadow.</p></body></html>",
  )
  // Content-Encoding: gzip, deflate means entity = deflate(gzip(html)).
  let inner_gz = @gzip.compress(html, level=6)
  let chained = bpc_zlib_deflate(inner_gz[:])
  let chained_rec = bpc_response(
    "<urn:uuid:bpc-corp-14-chain>",
    "https://example.org/chain",
    chained,
    content_encoding="gzip, deflate",
  )
  let p1 = @corpus.CorpusPipeline::new(config=bpc_config())
  match p1.feed_record(chained_rec) {
    @corpus.Kept(doc) => assert_true(doc.text.contains("quick brown fox"))
    other =>
      fail("expected chained encoding Kept, got \{Debug::to_repr(other)}")
  }
  // Chain depth > 3 is rejected.
  let deep_rec = bpc_response(
    "<urn:uuid:bpc-corp-14-deep>",
    "https://example.org/deep",
    html,
    content_encoding="gzip, gzip, gzip, gzip",
  )
  let p2 = @corpus.CorpusPipeline::new(config=bpc_config())
  match p2.feed_record(deep_rec) {
    @corpus.DroppedLowQuality(reason) =>
      assert_true(reason.contains("chain exceeds maximum depth"))
    other =>
      fail("expected chain depth rejection, got \{Debug::to_repr(other)}")
  }
  // Unsupported encodings are counted per token.
  let p3 = @corpus.CorpusPipeline::new(config=bpc_config())
  for enc in ["br", "zstd", "br", "gzip, br"] {
    let rec = bpc_response(
      "<urn:uuid:bpc-corp-14-unsup>",
      "https://example.org/unsup",
      html,
      content_encoding=enc,
    )
    match p3.feed_record(rec) {
      @corpus.DroppedLowQuality(reason) =>
        assert_true(reason.contains("unsupported content-encoding"))
      other =>
        fail(
          "expected unsupported encoding drop for \{enc}, got \{Debug::to_repr(other)}",
        )
    }
  }
  let counts = p3.unsupported_encoding_counts()
  assert_eq(counts.get("br"), Some(3))
  assert_eq(counts.get("zstd"), Some(1))
  // Defensive copy: mutating returned map does not affect pipeline state.
  counts["br"] = 99
  assert_eq(p3.unsupported_encoding_counts().get("br"), Some(3))
}

///|
test "bug CORP-15: MinHash LSH band selection guards r>=2 and clamps bands" {
  let doc_a = "the quick brown fox jumps over the lazy dog and runs through the forest"
  let doc_b = "quantum mechanics describes the behavior of matter and energy at atomic scales"
  let sig_a = @corpus.minhash_signature(doc_a, num_perm=64, shingle_size=5)
  let sig_b = @corpus.minhash_signature(doc_b, num_perm=64, shingle_size=5)
  // Auto band selection finds identical signatures and rejects disjoint ones.
  let idx = @corpus.MinHashLshIndex::new(threshold=0.8, num_perm=64, bands=0)
  assert_eq(idx.insert(sig_a), 0)
  assert_eq(idx.find_near_duplicate(sig_a), Some(0))
  assert_eq(idx.find_near_duplicate(sig_b), None)
  assert_eq(idx.length(), 1)
  // Explicit bands larger than num_perm/2 are clamped instead of producing r<2.
  let clamped = @corpus.MinHashLshIndex::new(threshold=0.8, num_perm=2, bands=5)
  let small_a = @corpus.minhash_signature(doc_a, num_perm=2, shingle_size=5)
  let small_b = @corpus.minhash_signature(doc_b, num_perm=2, shingle_size=5)
  assert_eq(clamped.insert(small_a), 0)
  assert_eq(clamped.find_near_duplicate(small_a), Some(0))
  assert_eq(clamped.find_near_duplicate(small_b), None)
  // num_perm=1 has max_bands=0; index falls back to linear scan safely.
  let tiny = @corpus.MinHashLshIndex::new(threshold=0.8, num_perm=1, bands=5)
  let one_a = @corpus.minhash_signature(doc_a, num_perm=1, shingle_size=5)
  assert_eq(tiny.insert(one_a), 0)
  assert_eq(tiny.find_near_duplicate(one_a), Some(0))
  // threshold <= 0 disables LSH tables but linear fallback still finds exact dup.
  let zero = @corpus.MinHashLshIndex::new(threshold=0.0, num_perm=64, bands=0)
  assert_eq(zero.insert(sig_a), 0)
  assert_eq(zero.find_near_duplicate(sig_a), Some(0))
  // High threshold with num_perm=2 auto-selects 0 bands; fallback still works.
  let high = @corpus.MinHashLshIndex::new(threshold=0.99, num_perm=2, bands=0)
  assert_eq(high.insert(small_a), 0)
  assert_eq(high.find_near_duplicate(small_a), Some(0))
  // Empty signature never matches.
  let empty_sig : @corpus.MinHashSignature = { hashes: [], }
  assert_eq(idx.find_near_duplicate(empty_sig), None)
}

///|
test "bug CORP-16: seeded corpus pipeline stats, dedup, and JSONL export are consistent" {
  let mut state = 0x0c0ffee1L
  let words = [
    "alpha", "bravo", "charlie", "delta", "echo", "foxtrot", "golf", "hotel", "india",
    "juliet", "kilo", "lima", "mike", "november", "oscar", "papa",
  ]
  let records : Array[@codec.WarcRecord] = []
  let mut first_html = b""
  for i in 0..<24 {
    state = bpc_lcg_next(state)
    let n = 12 + (state % 20L).to_int()
    let sb = StringBuilder()
    sb.write_string("<html><head><title>Doc \{i}</title></head><body><p>")
    for j in 0..<n {
      state = bpc_lcg_next(state)
      sb.write_string(words[(state % 16L).to_int()])
      sb.write_char(' ')
      if j == 5 {
        sb.write_string("unique\{i}word\{j} ")
      }
    }
    sb.write_string("</p></body></html>")
    let html = @utf8.encode(sb.to_string())
    if i == 0 {
      first_html = html
    }
    let (body, enc) = match i % 4 {
      0 => (html, "")
      1 => (@gzip.compress(html, level=6), "gzip")
      2 => (bpc_zlib_deflate(html[:]), "deflate")
      _ => (html, "")
    }
    records.push(
      bpc_response(
        "<urn:uuid:bpc-corp-16-\{i}>",
        "https://example.org/doc/\{i}",
        body,
        content_encoding=enc,
      ),
    )
  }
  // Add a duplicate of record 0 and a non-HTML record.
  records.push(
    bpc_response(
      "<urn:uuid:bpc-corp-16-dup>", "https://example.org/dup", first_html,
    ),
  )
  records.push(
    @codec.build_resource(
      record_id="<urn:uuid:bpc-corp-16-res>",
      date="2026-12-24T00:00:00Z",
      target_uri="https://example.org/res",
      content_type="application/octet-stream",
      b"binary",
    ),
  )
  let config = bpc_config(
    min_chars=20,
    min_unique_token_ratio=0.0,
    max_duplicate_line_ratio=1.0,
    dedup_mode=@corpus.ExactOnly,
  )
  let pipeline = @corpus.CorpusPipeline::new(config~)
  for rec in records {
    ignore(pipeline.feed_record(rec))
  }
  let result = pipeline.finish()
  let stats = result.stats
  assert_eq(stats.total_records, records.length())
  assert_eq(stats.kept_documents, result.documents.length())
  assert_eq(
    stats.kept_documents +
    stats.dropped_non_html +
    stats.dropped_http_status +
    stats.dropped_too_short +
    stats.dropped_low_quality +
    stats.dropped_language +
    stats.dropped_exact_dup +
    stats.dropped_near_dup,
    stats.total_records,
  )
  assert_true(stats.kept_documents >= 20)
  assert_eq(stats.dropped_non_html, 1)
  assert_true(stats.dropped_exact_dup >= 1)
  let jsonl = @corpus.export_corpus_jsonl(result)
  let lines : Array[String] = []
  for lv in jsonl.split("\n") {
    let l = lv.trim().to_owned()
    if !l.is_empty() {
      lines.push(l)
    }
  }
  assert_eq(lines.length(), result.documents.length())
  for line in lines {
    let parsed = @json.parse(line) catch {
      _ => fail("invalid corpus JSONL line: \{line}")
    }
    match parsed {
      Json::Object(o) => {
        assert_true(o.contains("record_id"))
        assert_true(o.contains("text"))
        assert_true(o.contains("language"))
      }
      _ => fail("corpus JSONL line is not an object")
    }
  }
  // Deterministic replay produces identical JSONL.
  let pipeline2 = @corpus.CorpusPipeline::new(config~)
  for rec in records {
    ignore(pipeline2.feed_record(rec))
  }
  assert_eq(@corpus.export_corpus_jsonl(pipeline2.finish()), jsonl)
}
