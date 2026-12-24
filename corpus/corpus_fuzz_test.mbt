///|
fn corpus_fuzz_next(state : UInt64) -> UInt64 {
  state * 6364136223846793005UL + 1442695040888963407UL
}

///|
fn corpus_fuzz_push_u16(arr : Array[Byte], v : Int32) -> Unit {
  arr.push((v & 0xff).to_byte())
  arr.push(((v >> 8) & 0xff).to_byte())
}

///|
fn corpus_fuzz_push_u32(arr : Array[Byte], v : UInt32) -> Unit {
  arr.push((v & 0xffU).to_byte())
  arr.push(((v >> 8) & 0xffU).to_byte())
  arr.push(((v >> 16) & 0xffU).to_byte())
  arr.push(((v >> 24) & 0xffU).to_byte())
}

///|
fn corpus_fuzz_gzip_member(
  payload : Bytes,
  flg~ : Int32 = 0,
  extra~ : Bytes = b"",
  name~ : Bytes = b"",
  comment~ : Bytes = b"",
  hcrc_ok~ : Bool = true,
  level~ : Int32 = 6,
) -> Bytes {
  let hdr : Array[Byte] = [
    b'\x1f',
    b'\x8b',
    b'\x08',
    flg.to_byte(),
    b'\x00',
    b'\x00',
    b'\x00',
    b'\x00',
    b'\x00',
    b'\x03',
  ]
  if (flg & 0x04) != 0 {
    corpus_fuzz_push_u16(hdr, extra.length())
    for b in extra {
      hdr.push(b)
    }
  }
  if (flg & 0x08) != 0 {
    for b in name {
      hdr.push(b)
    }
    hdr.push(b'\x00')
  }
  if (flg & 0x10) != 0 {
    for b in comment {
      hdr.push(b)
    }
    hdr.push(b'\x00')
  }
  if (flg & 0x02) != 0 {
    let hcrc = @gzip.crc32(Bytes::from_array(hdr[:])[:]) & 0xffffU
    let value = if hcrc_ok { hcrc } else { hcrc ^ 0x0001U }
    corpus_fuzz_push_u16(hdr, value.reinterpret_as_int())
  }
  let deflated = @gzip.deflate_raw(payload, level~)
  for b in deflated {
    hdr.push(b)
  }
  corpus_fuzz_push_u32(hdr, @gzip.crc32(payload))
  corpus_fuzz_push_u32(hdr, payload.length().reinterpret_as_uint())
  Bytes::from_array(hdr[:])
}

///|
fn corpus_fuzz_zlib(plain : Bytes, level~ : Int32 = 6) -> Bytes {
  let raw_def = @gzip.deflate_raw(plain[:], level~)
  let adler = test_adler32(plain)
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
fn corpus_fuzz_apply_encoding(body : Bytes, enc : String) -> Bytes {
  if enc == "gzip" || enc == "x-gzip" {
    @gzip.compress(body, level=6)
  } else if enc == "deflate" {
    @gzip.deflate_raw(body, level=6)
  } else {
    body
  }
}

///|
fn corpus_fuzz_response(
  record_id : String,
  uri : String,
  content_type : String,
  content_encoding : String,
  body : Bytes,
) -> @codec.WarcRecord {
  let mut hdr = "HTTP/1.1 200 OK\r\nContent-Type: " + content_type + "\r\n"
  if !content_encoding.is_empty() {
    hdr = hdr + "Content-Encoding: " + content_encoding + "\r\n"
  }
  hdr = hdr + "\r\n"
  @codec.build_response(
    record_id~,
    date="2026-12-10T00:00:00Z",
    target_uri=uri,
    @utf8.encode(hdr) + body,
  )
}

///|
fn corpus_fuzz_relaxed_config() -> @corpus.CorpusConfig {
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
fn corpus_fuzz_count_chars(s : String) -> Int32 {
  let mut n = 0
  for _ in s {
    n = n + 1
  }
  n
}

///|
fn corpus_fuzz_count_lines(s : String) -> Int32 {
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
fn corpus_fuzz_random_html(seed : UInt64) -> String {
  let fragments = [
    "<!DOCTYPE html>", "<html>", "<head>", "</head>", "<body>", "</body>", "<title>",
    "</title>", "<p>", "</p>", "<div>", "</div>", "<a href=\"/x\">", "</a>", "<script>",
    "</script>", "<style>", "</style>", "<nav>", "</nav>", "<footer>", "</footer>",
    "<svg>", "</svg>", "<template>", "</template>", "<textarea>", "</textarea>",
    "<iframe>", "</iframe>", "<noscript>", "</noscript>", "<!--", "-->", "<!-->",
    "<!--->", "--!>", "<![CDATA[", "]]>", "<!DOCTYPE html PUBLIC \"a > b\">", "<?xml version=\"1.0\"?>",
    "<br/>", "<img src='x.png'/>", "<div data-x=\"a > b\">", "<a title='q'>", "&amp;",
    "&lt;", "&gt;", "&quot;", "&apos;", "&nbsp;", "&mdash;", "&#65;", "&#x1F680;",
    "&#146;", "&#0;", "&#xD800;", "&nope;", "&", "Hello", "World", "MoonBit", "archive",
    "网页归档", "中文", "日本語", "한국어", "Привет", "مرحبا",
    " ", "\n", "\t", "<", ">", "\"", "'", "SECRET", "Visible", "Body", "Title",
  ]
  let mut state = seed
  let sb = StringBuilder()
  state = corpus_fuzz_next(state)
  let count = (state >> 33).to_int() % 24 + 1
  for _ in 0..<count {
    state = corpus_fuzz_next(state)
    let idx = (state >> 33).to_int() % fragments.length()
    sb.write_string(fragments[idx])
  }
  sb.to_string()
}

///|
test "corpus fuzz: HTML extraction invariants across random tag soup, truncation, BOM, and entities" {
  for seed in 0..<30 {
    let html = corpus_fuzz_random_html(
      (seed.to_uint64() + 1UL) * 0x9e3779b97f4a7c15UL,
    )
    let bytes = @utf8.encode(html)
    let res = @corpus.extract_html_text(bytes)
    assert_eq(res.text_length, corpus_fuzz_count_chars(res.text))
    assert_eq(res.paragraph_count, corpus_fuzz_count_lines(res.text))
    assert_true(res.link_count >= 0)
    assert_eq(
      @corpus.extract_html_title(bytes, max_scan_bytes=1048576),
      res.title,
    )
    match res.title {
      Some(t) => {
        assert_false(t.is_empty())
        assert_eq(t, t.trim().to_owned())
      }
      None => ()
    }
    // Leading UTF-8 BOM is stripped without changing extraction results.
    let bom = b"\xef\xbb\xbf"
    let res_bom = @corpus.extract_html_text(bom + bytes)
    assert_eq(res_bom.title, res.title)
    assert_eq(res_bom.text, res.text)
    assert_eq(res_bom.link_count, res.link_count)
    assert_eq(res_bom.paragraph_count, res.paragraph_count)
    // max_scan_bytes truncation never panics, emits no U+FFFD, and preserves invariants.
    for
      k in [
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
      ] {
      let rk = @corpus.extract_html_text(bytes, max_scan_bytes=k)
      assert_false(rk.text.contains("\u{FFFD}"))
      assert_eq(rk.text_length, corpus_fuzz_count_chars(rk.text))
      assert_eq(rk.paragraph_count, corpus_fuzz_count_lines(rk.text))
      if k >= bytes.length() {
        assert_eq(rk.text, res.text)
        assert_eq(rk.title, res.title)
      }
    }
  }
  // Random entity strings: decoding never panics and never grows character count.
  let entity_chars = [
    "&", "#", ";", "x", "X", "0", "1", "9", "a", "A", "f", "F", "amp", "lt", "gt",
    "quot", "apos", "nbsp", "mdash", "copy", "nope", " ", "<", ">", "中", "\u{1F680}",
    "&#", "&#x", "&#x1F680;", "&#65;", "&#0;", "&#xD800;",
  ]
  for seed in 0..<40 {
    let mut state = (seed.to_uint64() + 11UL) * 0xbf58476d1ce4e5b9UL
    let sb = StringBuilder()
    state = corpus_fuzz_next(state)
    let n = (state >> 33).to_int() % 40 + 1
    for _ in 0..<n {
      state = corpus_fuzz_next(state)
      sb.write_string(
        entity_chars[(state >> 33).to_int() % entity_chars.length()],
      )
    }
    let raw = sb.to_string()
    let decoded = @corpus.decode_html_entities(raw)
    assert_true(
      corpus_fuzz_count_chars(decoded) <= corpus_fuzz_count_chars(raw),
    )
  }
  assert_eq(@corpus.decode_html_entities("&#xD800;"), "&#xD800;")
  assert_eq(@corpus.decode_html_entities("&#0;"), "&#0;")
  assert_eq(@corpus.decode_html_entities("&#x110000;"), "&#x110000;")
  assert_eq(@corpus.decode_html_entities("&#146;"), "\u{2019}")
  assert_eq(@corpus.decode_html_entities("&#x1F680;"), "\u{1F680}")
  // Targeted HTML5 boilerplate, void, self-closing, and RCDATA rules.
  let skip_tags = [
    "script", "style", "iframe", "noscript", "template", "svg", "nav", "footer",
    "aside", "header",
  ]
  for tag in skip_tags {
    let html = "<p>Before</p><" +
      tag +
      ">SECRET_" +
      tag +
      "<p>Inner</p></" +
      tag +
      "><p>After</p>"
    let r = @corpus.extract_html_text(@utf8.encode(html))
    assert_true(r.text.contains("Before"))
    assert_true(r.text.contains("After"))
    assert_false(r.text.contains("SECRET_"))
    assert_false(r.text.contains("Inner"))
  }
  let void_tags = [
    "area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "param",
    "source", "track", "wbr",
  ]
  for tag in void_tags {
    let html = "<p>Before</p><" + tag + "><p>After</p>"
    let r = @corpus.extract_html_text(@utf8.encode(html))
    assert_true(r.text.contains("Before"))
    assert_true(r.text.contains("After"))
  }
  for tag in ["div", "span", "p", "a"] {
    let html = "<" + tag + "/>Hidden</" + tag + "><p>Visible</p>"
    let r = @corpus.extract_html_text(@utf8.encode(html))
    assert_true(r.text.contains("Hidden"))
    assert_true(r.text.contains("Visible"))
  }
  let svg_sc = @corpus.extract_html_text(
    @utf8.encode(
      "<p>Before</p><svg/>VisibleAfter</svg><math/>MathVisible</math><p>After</p>",
    ),
  )
  assert_true(svg_sc.text.contains("VisibleAfter"))
  assert_true(svg_sc.text.contains("MathVisible"))
  let svg_pair = @corpus.extract_html_text(
    @utf8.encode(
      "<p>Before</p><svg>Hidden</svg><math>MathVisible</math><p>After</p>",
    ),
  )
  assert_eq(svg_pair.text, "Before\nMathVisible\nAfter")
  let rcdata_title = @corpus.extract_html_text(
    @utf8.encode(
      "<head><title>Using <script> &amp; <b> in HTML</title></head><body><p>Body</p></body>",
    ),
  )
  assert_eq(rcdata_title.title, Some("Using <script> & <b> in HTML"))
  assert_eq(rcdata_title.text, "Body")
  let rcdata_ta = @corpus.extract_html_text(
    @utf8.encode("<textarea><nav>X</nav><p>Y</p></textarea><p>Body</p>"),
  )
  assert_true(rcdata_ta.text.contains("X"))
  assert_true(rcdata_ta.text.contains("Y"))
  assert_true(rcdata_ta.text.contains("Body"))
}

///|
test "corpus fuzz: HTTP content-encoding gzip/deflate round-trip, prefix truncation, and failure modes" {
  let relaxed = corpus_fuzz_relaxed_config()
  let marker = "ENCODING_FUZZ_MARKER"
  let html = "<!DOCTYPE html><html><head><title>Encoding Fuzz Title</title></head><body><main><p>" +
    marker +
    " clean editorial text for transparent HTTP content-encoding decoding across gzip, x-gzip, raw deflate, and RFC 1950 zlib layers.</p></main></body></html>"
  let plain = @utf8.encode(html)
  for enc in ["gzip", "x-gzip", "deflate-raw", "deflate-zlib"] {
    for level in [0, 1, 6, 9] {
      let body = if enc == "gzip" || enc == "x-gzip" {
        @gzip.compress(plain, level~)
      } else if enc == "deflate-raw" {
        @gzip.deflate_raw(plain, level~)
      } else {
        corpus_fuzz_zlib(plain, level~)
      }
      let header_enc = if enc == "deflate-raw" || enc == "deflate-zlib" {
        "deflate"
      } else {
        enc
      }
      let rec = corpus_fuzz_response(
        "<urn:uuid:enc-" + enc + "-" + level.to_string() + ">",
        "https://enc.example.org/" + enc + "/" + level.to_string(),
        "text/html; charset=utf-8",
        header_enc,
        body,
      )
      let pipe = @corpus.CorpusPipeline::new(config=relaxed)
      match pipe.feed_record(rec) {
        @corpus.Kept(doc) => {
          assert_eq(doc.title, Some("Encoding Fuzz Title"))
          assert_true(doc.text.contains(marker))
        }
        other =>
          fail(
            "expected Kept for \{enc} level=\{level}, got \{Debug::to_repr(other).to_string()}",
          )
      }
    }
  }
  // Multi-member gzip concatenates member outputs.
  let chunks = [
    "<!DOCTYPE html><html><head><title>Multi Member</title></head><body>", "<p>MEMBER_ONE</p>",
    "<p>MEMBER_TWO</p>", "<p>MEMBER_THREE</p></body></html>",
  ]
  let mut multi = b""
  for chunk in chunks {
    multi = multi + @gzip.compress(@utf8.encode(chunk), level=6)
  }
  let multi_rec = corpus_fuzz_response(
    "<urn:uuid:multi-member>", "https://enc.example.org/multi", "text/html; charset=utf-8",
    "gzip", multi,
  )
  let multi_pipe = @corpus.CorpusPipeline::new(config=relaxed)
  match multi_pipe.feed_record(multi_rec) {
    @corpus.Kept(doc) => {
      assert_eq(doc.title, Some("Multi Member"))
      assert_true(doc.text.contains("MEMBER_ONE"))
      assert_true(doc.text.contains("MEMBER_TWO"))
      assert_true(doc.text.contains("MEMBER_THREE"))
    }
    other =>
      fail(
        "expected multi-member gzip Kept, got \{Debug::to_repr(other).to_string()}",
      )
  }
  // Gzip header variants (FEXTRA/FNAME/FCOMMENT/FHCRC) decode cleanly.
  let hdr_variants : Array[(Int32, Bytes, Bytes, Bytes)] = [
    (0x04, b"\x01\x02\x03", b"", b""),
    (0x08, b"", b"page.html", b""),
    (0x10, b"", b"", b"comment"),
    (0x02, b"", b"", b""),
    (0x1e, b"ex", b"name", b"comment"),
  ]
  for v in hdr_variants {
    let (flg, extra, name, comment) = v
    let gz = corpus_fuzz_gzip_member(plain, flg~, extra~, name~, comment~)
    let rec = corpus_fuzz_response(
      "<urn:uuid:hdr-" + flg.to_string() + ">",
      "https://enc.example.org/hdr/" + flg.to_string(),
      "text/html; charset=utf-8",
      "gzip",
      gz,
    )
    let pipe = @corpus.CorpusPipeline::new(config=relaxed)
    match pipe.feed_record(rec) {
      @corpus.Kept(doc) => assert_true(doc.text.contains(marker))
      other =>
        fail(
          "expected gzip header variant flg=\{flg} Kept, got \{Debug::to_repr(other).to_string()}",
        )
    }
  }
  // Corrupt gzip/zlib streams fail closed as DroppedLowQuality.
  let good_gz = @gzip.compress(plain, level=6)
  let bad_gz_crc = Bytes::makei(good_gz.length(), i => {
    if i == good_gz.length() - 8 {
      (good_gz[i].to_int() ^ 1).to_byte()
    } else {
      good_gz[i]
    }
  })
  let bad_gz_trunc = good_gz[0:good_gz.length() - 5].to_owned()
  let good_zlib = corpus_fuzz_zlib(plain, level=6)
  let bad_zlib_adler = Bytes::makei(good_zlib.length(), i => {
    if i == good_zlib.length() - 1 {
      (good_zlib[i].to_int() ^ 1).to_byte()
    } else {
      good_zlib[i]
    }
  })
  let bad_zlib_trunc = good_zlib[0:good_zlib.length() - 2].to_owned()
  let fdict_zlib = Bytes::from_array([b'\x78', b'\xbb', b'\x01', b'\x02']) +
    @gzip.deflate_raw(plain, level=6) +
    good_zlib[good_zlib.length() - 4:].to_owned()
  let bad_cases : Array[(String, String, Bytes)] = [
    ("bad-gz-crc", "gzip", bad_gz_crc),
    ("bad-gz-trunc", "gzip", bad_gz_trunc),
    ("bad-gz-garbage", "gzip", b"not-a-gzip-stream"),
    ("bad-zlib-adler", "deflate", bad_zlib_adler),
    ("bad-zlib-trunc", "deflate", bad_zlib_trunc),
    ("bad-zlib-fdict", "deflate", fdict_zlib),
    ("bad-deflate-garbage", "deflate", b"\xff\xff\xff\xff"),
  ]
  for c in bad_cases {
    let (label, enc, body) = c
    let rec = corpus_fuzz_response(
      "<urn:uuid:" + label + ">",
      "https://enc.example.org/" + label,
      "text/html; charset=utf-8",
      enc,
      body,
    )
    let pipe = @corpus.CorpusPipeline::new(config=relaxed)
    match pipe.feed_record(rec) {
      @corpus.DroppedLowQuality(_) => ()
      other =>
        fail(
          "expected DroppedLowQuality for \{label}, got \{Debug::to_repr(other).to_string()}",
        )
    }
  }
  // Chained Content-Encoding round-trips and depth/unsupported rejection.
  let chains : Array[Array[String]] = [
    ["gzip", "gzip"],
    ["deflate", "gzip"],
    ["gzip", "deflate"],
    ["identity", "gzip"],
    ["gzip", "identity"],
    ["x-gzip", "deflate"],
  ]
  for chain in chains {
    let mut body = plain
    for enc in chain {
      body = corpus_fuzz_apply_encoding(body, enc)
    }
    let header_val = chain.join(", ")
    let rec = corpus_fuzz_response(
      "<urn:uuid:chain-" + header_val + ">",
      "https://enc.example.org/chain",
      "text/html; charset=utf-8",
      header_val,
      body,
    )
    let pipe = @corpus.CorpusPipeline::new(config=relaxed)
    match pipe.feed_record(rec) {
      @corpus.Kept(doc) => assert_true(doc.text.contains(marker))
      other =>
        fail(
          "expected chained \{header_val} Kept, got \{Debug::to_repr(other).to_string()}",
        )
    }
  }
  let too_deep = corpus_fuzz_response(
    "<urn:uuid:too-deep>", "https://enc.example.org/deep", "text/html; charset=utf-8",
    "gzip, gzip, gzip, gzip", plain,
  )
  let deep_pipe = @corpus.CorpusPipeline::new(config=relaxed)
  assert_true(
    deep_pipe.feed_record(too_deep)
    is @corpus.DroppedLowQuality("content-encoding chain exceeds maximum depth"),
  )
  let unsupported = corpus_fuzz_response(
    "<urn:uuid:unsupported>", "https://enc.example.org/br", "text/html; charset=utf-8",
    "gzip, br", plain,
  )
  let unsup_pipe = @corpus.CorpusPipeline::new(config=relaxed)
  assert_true(
    unsup_pipe.feed_record(unsupported)
    is @corpus.DroppedLowQuality("unsupported content-encoding: br"),
  )
  assert_eq(unsup_pipe.unsupported_encoding_counts().get("br"), Some(1))
  // Multiple Content-Encoding headers are combined in order.
  let double_gz = @gzip.compress(@gzip.compress(plain, level=6), level=6)
  let multi_hdr_payload = @utf8.encode(
      "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Encoding: gzip\r\nContent-Encoding: gzip\r\n\r\n",
    ) +
    double_gz
  let multi_hdr_rec = @codec.build_response(
    record_id="<urn:uuid:multi-hdr>",
    date="2026-12-10T00:00:01Z",
    target_uri="https://enc.example.org/multi-hdr",
    multi_hdr_payload,
  )
  let mh_pipe = @corpus.CorpusPipeline::new(config=relaxed)
  match mh_pipe.feed_record(multi_hdr_rec) {
    @corpus.Kept(doc) => assert_true(doc.text.contains(marker))
    other =>
      fail(
        "expected multiple Content-Encoding headers Kept, got \{Debug::to_repr(other).to_string()}",
      )
  }
  // Prefix truncation for oversized gzip/deflate pages keeps a clean prefix.
  let big_html = "<!DOCTYPE html><html><head><title>Prefix Title</title></head><body><main><p>" +
    marker +
    " prefix truncation marker followed by a long tail.</p><p>" +
    "filler ".repeat(2000) +
    "</p></main></body></html>"
  let big_plain = @utf8.encode(big_html)
  let big_encodings : Array[(String, Bytes)] = [
    ("gzip", @gzip.compress(big_plain, level=6)),
    ("deflate", @gzip.deflate_raw(big_plain, level=6)),
    ("deflate", corpus_fuzz_zlib(big_plain, level=6)),
  ]
  for be in big_encodings {
    let (enc, body) = be
    let rec = corpus_fuzz_response(
      "<urn:uuid:prefix-" + enc + ">",
      "https://enc.example.org/prefix",
      "text/html; charset=utf-8",
      enc,
      body,
    )
    let small_cfg : @corpus.CorpusConfig = {
      ..relaxed,
      max_html_scan_bytes: 200,
    }
    let pipe = @corpus.CorpusPipeline::new(config=small_cfg)
    match pipe.feed_record(rec) {
      @corpus.Kept(doc) => {
        assert_true(doc.text.contains(marker))
        assert_true(doc.char_count <= 200)
      }
      other =>
        fail(
          "expected prefix-truncated \{enc} Kept, got \{Debug::to_repr(other).to_string()}",
        )
    }
  }
}

///|
test "corpus fuzz: language detection, quality filters, exact/near dedup, and JSONL export properties" {
  // Script/language detection properties.
  assert_eq(@corpus.detect_script_language("中文测试文本"), "zh")
  assert_eq(@corpus.detect_script_language("あいうえお"), "ja")
  assert_eq(@corpus.detect_script_language("한국어 텍스트"), "ko")
  assert_eq(@corpus.detect_script_language("hello world"), "en")
  assert_eq(@corpus.detect_script_language("привет мир"), "ru")
  assert_eq(@corpus.detect_script_language("مرحبا بالعالم"), "ar")
  assert_eq(@corpus.detect_script_language("12345 !!! ---"), "unknown")
  assert_eq(@corpus.detect_script_language("٠١٢٣٤"), "unknown")
  assert_eq(@corpus.detect_script_language("ــــ"), "unknown")
  assert_eq(@corpus.detect_script_language("مرحباــــ"), "ar")
  assert_eq(@corpus.detect_script_language("hello привет"), "mixed")
  assert_eq(
    @corpus.detect_script_language(
      "中文中文中文中文中文中文中文中文中文中文あい",
    ),
    "zh",
  )
  assert_eq(
    @corpus.detect_script_language(
      "中文中文中文中文中文中文中文中文中文中文あいう",
    ),
    "ja",
  )
  assert_eq(
    @corpus.detect_script_language(
      "中文中文中文中文中文中文中文中文中文中文あいうえおかきくけこ",
    ),
    "ja",
  )
  let many_cjk = "中文".repeat(50)
  assert_eq(@corpus.detect_script_language(many_cjk + "あいう"), "zh")
  // Pipeline quality gates and stats.
  let relaxed = corpus_fuzz_relaxed_config()
  let long_en = "MoonBit archival pipelines preserve clean editorial text across deterministic extraction and deduplication stages with reliable Unicode fidelity and structural metadata for long term web corpus curation."
  let long_zh = "MoonBit 网页归档管线在确定性文本抽取与去重阶段完整保留高质量中文内容，并支持跨平台一致的 Unicode 处理与结构化元数据输出。"
  let en_rec = corpus_fuzz_response(
    "<urn:uuid:lang-en>",
    "https://lang.example.org/en",
    "text/html; charset=utf-8",
    "",
    @utf8.encode(
      "<html><head><title>English Doc</title></head><body><p>" +
      long_en +
      "</p></body></html>",
    ),
  )
  let zh_rec = corpus_fuzz_response(
    "<urn:uuid:lang-zh>",
    "https://lang.example.org/zh",
    "text/html; charset=utf-8",
    "",
    @utf8.encode(
      "<html><head><title>中文文档</title></head><body><p>" +
      long_zh +
      "</p></body></html>",
    ),
  )
  let pipe = @corpus.CorpusPipeline::new(config=relaxed)
  match pipe.feed_record(en_rec) {
    @corpus.Kept(doc) => {
      assert_eq(doc.language, "en")
      assert_eq(doc.title, Some("English Doc"))
      assert_eq(doc.char_count, corpus_fuzz_count_chars(doc.text))
      assert_true(doc.word_count > 0)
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
      assert_true(doc.surt.contains("org,example,lang"))
      assert_true(doc.date.contains("2026-12-10"))
    }
    other =>
      fail(
        "expected relaxed English record Kept, got \{Debug::to_repr(other).to_string()}",
      )
  }
  match pipe.feed_record(zh_rec) {
    @corpus.Kept(doc) => {
      assert_eq(doc.language, "zh")
      assert_eq(doc.title, Some("中文文档"))
    }
    other =>
      fail(
        "expected relaxed Chinese record Kept, got \{Debug::to_repr(other).to_string()}",
      )
  }
  let stats = pipe.stats()
  assert_eq(stats.total_records, 2)
  assert_eq(stats.kept_documents, 2)
  assert_eq(stats.html_candidates, 2)
  // Exact dedup ignores case/whitespace and reports original record id.
  let dup_rec = corpus_fuzz_response(
    "<urn:uuid:lang-en-dup>",
    "https://mirror.example.org/en",
    "text/html; charset=utf-8",
    "",
    @utf8.encode(
      "<html><head><title>Mirror</title></head><body><p>" +
      long_en.to_upper() +
      "</p></body></html>",
    ),
  )
  assert_true(
    pipe.feed_record(dup_rec) is @corpus.DroppedExactDup("<urn:uuid:lang-en>"),
  )
  // Language allowlist is case-insensitive and reports dropped language.
  let zh_only : @corpus.CorpusConfig = {
    ..relaxed,
    allowed_languages: Some(["ZH"]),
  }
  let lang_pipe = @corpus.CorpusPipeline::new(config=zh_only)
  assert_true(lang_pipe.feed_record(en_rec) is @corpus.DroppedLanguage("en"))
  assert_true(lang_pipe.feed_record(zh_rec) is @corpus.Kept(_))
  assert_eq(lang_pipe.stats().dropped_language, 1)
  // min_chars / max_chars gates.
  let short_rec = corpus_fuzz_response(
    "<urn:uuid:short>",
    "https://quality.example.org/short",
    "text/html; charset=utf-8",
    "",
    @utf8.encode("<p>tiny</p>"),
  )
  let min_pipe = @corpus.CorpusPipeline::new(config={
    ..relaxed,
    min_chars: 1000,
  })
  assert_true(min_pipe.feed_record(short_rec) is @corpus.DroppedTooShort(_))
  let max_pipe = @corpus.CorpusPipeline::new(config={
    ..relaxed,
    max_chars: 10,
  })
  assert_true(
    max_pipe.feed_record(en_rec)
    is @corpus.DroppedLowQuality("exceeds max_chars"),
  )
  // alpha_ratio / duplicate_line_ratio / unique_token_ratio gates.
  let symbol_rec = corpus_fuzz_response(
    "<urn:uuid:symbols>",
    "https://quality.example.org/symbols",
    "text/html; charset=utf-8",
    "",
    @utf8.encode(
      "<p>$$$ 99999 *** 88888 === !!! ### 123456 --- @@@ %%% 77777 *** $$$ 44444 === !!! ### 20260101 --- @@@ %%% 99% +++ *** === $$$ ### 55555 !!! @@@ 00000</p>",
    ),
  )
  let alpha_pipe = @corpus.CorpusPipeline::new(config={
    ..relaxed,
    min_alpha_ratio: 0.9,
  })
  assert_true(
    alpha_pipe.feed_record(symbol_rec)
    is @corpus.DroppedLowQuality("low alpha_ratio"),
  )
  let dup_line_rec = corpus_fuzz_response(
    "<urn:uuid:dup-lines>",
    "https://quality.example.org/dup-lines",
    "text/html; charset=utf-8",
    "",
    @utf8.encode(
      "<p>Repeated boilerplate line for corpus quality filtering.</p><p>Repeated boilerplate line for corpus quality filtering.</p><p>Repeated boilerplate line for corpus quality filtering.</p><p>Unique final line.</p>",
    ),
  )
  let dup_line_pipe = @corpus.CorpusPipeline::new(config={
    ..relaxed,
    max_duplicate_line_ratio: 0.2,
  })
  assert_true(
    dup_line_pipe.feed_record(dup_line_rec)
    is @corpus.DroppedLowQuality("high duplicate_line_ratio"),
  )
  let low_unique_rec = corpus_fuzz_response(
    "<urn:uuid:low-unique>",
    "https://quality.example.org/low-unique",
    "text/html; charset=utf-8",
    "",
    @utf8.encode(
      "<p>word word word word word word word word word word word word word word word word word word word word</p>",
    ),
  )
  let unique_pipe = @corpus.CorpusPipeline::new(config={
    ..relaxed,
    min_unique_token_ratio: 0.9,
  })
  assert_true(
    unique_pipe.feed_record(low_unique_rec)
    is @corpus.DroppedLowQuality("low unique_token_ratio"),
  )
  // HTTP status, MIME, non-response, and malformed HTTP payload gates.
  let status_rec = @codec.build_response(
    record_id="<urn:uuid:status-404>",
    date="2026-12-10T00:00:02Z",
    target_uri="https://quality.example.org/404",
    @utf8.encode(
      "HTTP/1.1 404 Not Found\r\nContent-Type: text/html\r\n\r\n<p>Not found page with enough text.</p>",
    ),
  )
  let status_pipe = @corpus.CorpusPipeline::new(config=relaxed)
  assert_true(
    status_pipe.feed_record(status_rec) is @corpus.DroppedHttpStatus(404),
  )
  let json_rec = corpus_fuzz_response(
    "<urn:uuid:json>",
    "https://quality.example.org/json",
    "application/json",
    "",
    @utf8.encode("{\"hello\":\"world\"}"),
  )
  assert_true(status_pipe.feed_record(json_rec) is @corpus.DroppedNonHtml)
  let warcinfo = @codec.build_warcinfo(
    record_id="<urn:uuid:warcinfo>",
    date="2026-12-10T00:00:03Z",
    filename="fuzz.warc",
    b"software: moon-warc\r\n",
  )
  assert_true(status_pipe.feed_record(warcinfo) is @corpus.DroppedNonHtml)
  let malformed_rec = @codec.build_response(
    record_id="<urn:uuid:malformed>",
    date="2026-12-10T00:00:04Z",
    target_uri="https://quality.example.org/malformed",
    b"not an http response",
  )
  assert_true(status_pipe.feed_record(malformed_rec) is @corpus.DroppedNonHtml)
  // Near-duplicate modes: SimHash(64), MinHash(0.0), Hybrid(64, 0.0), ExactOnly.
  let other_rec = corpus_fuzz_response(
    "<urn:uuid:near-other>",
    "https://near.example.org/other",
    "text/html; charset=utf-8",
    "",
    @utf8.encode(
      "<html><head><title>Other</title></head><body><p>Alpine botanical gardens cultivate hardy perennial flowers across rocky high altitude limestone slopes where winter snowpack protects dormant roots until late spring sunshine melts frozen mountain streams.</p></body></html>",
    ),
  )
  let sim_pipe = @corpus.CorpusPipeline::new(config={
    ..relaxed,
    dedup_mode: @corpus.SimHash(64),
  })
  assert_true(sim_pipe.feed_record(en_rec) is @corpus.Kept(_))
  assert_true(
    sim_pipe.feed_record(other_rec)
    is @corpus.DroppedNearDup("<urn:uuid:lang-en>"),
  )
  let min_pipe = @corpus.CorpusPipeline::new(config={
    ..relaxed,
    dedup_mode: @corpus.MinHash(0.0),
  })
  assert_true(min_pipe.feed_record(en_rec) is @corpus.Kept(_))
  assert_true(
    min_pipe.feed_record(other_rec)
    is @corpus.DroppedNearDup("<urn:uuid:lang-en>"),
  )
  let hybrid_pipe = @corpus.CorpusPipeline::new(config={
    ..relaxed,
    dedup_mode: @corpus.Hybrid(64, 0.0),
  })
  assert_true(hybrid_pipe.feed_record(en_rec) is @corpus.Kept(_))
  assert_true(
    hybrid_pipe.feed_record(other_rec)
    is @corpus.DroppedNearDup("<urn:uuid:lang-en>"),
  )
  let exact_pipe = @corpus.CorpusPipeline::new(config=relaxed)
  assert_true(exact_pipe.feed_record(en_rec) is @corpus.Kept(_))
  assert_true(exact_pipe.feed_record(other_rec) is @corpus.Kept(_))
  // JSONL export round-trips every kept document and preserves exact Int64 offsets.
  let result = exact_pipe.finish()
  assert_eq(result.documents.length(), 2)
  let jsonl = @corpus.export_corpus_jsonl(result)
  let lines : Array[String] = []
  for line in jsonl.split("\n") {
    if !line.trim().is_empty() {
      lines.push(line.to_owned())
    }
  }
  assert_eq(lines.length(), 2)
  for line in lines {
    let parsed = @json.parse(line) catch {
      _ => fail("exported JSONL line must parse as JSON")
    }
    assert_true(parsed is Object(_))
  }
  assert_eq(
    @corpus.export_corpus_jsonl({ documents: [], stats: result.stats, }),
    "",
  )
}

///|
test "corpus fuzz: tokenize/simhash/MinHash LSH properties and brute-force parity" {
  // tokenize_shingles properties.
  let sample = "MoonBit builds WARC tools 网页归档 2026"
  for k in [-2, 0, 1, 2, 3, 5, 20] {
    let shingles = @corpus.tokenize_shingles(sample, shingle_size=k)
    let tokens = @corpus.tokenize_shingles(sample, shingle_size=1)
    let eff_k = if k <= 0 { 1 } else { k }
    let expected = if tokens.length() == 0 ||
      eff_k == 1 ||
      tokens.length() < eff_k {
      tokens.length()
    } else {
      tokens.length() - eff_k + 1
    }
    assert_eq(shingles.length(), expected)
    if eff_k > 1 && tokens.length() >= eff_k {
      for sh in shingles {
        let parts : Array[String] = []
        for p in sh.split(" ") {
          parts.push(p.to_owned())
        }
        assert_eq(parts.length(), eff_k)
      }
    }
  }
  assert_eq(@corpus.tokenize_shingles("", shingle_size=3), [])
  // SimHash properties.
  assert_true(@corpus.simhash64_opt("") is None)
  assert_eq(@corpus.simhash64(""), 0UL)
  let fp_a = @corpus.simhash64(
    "MoonBit archival pipeline deterministic fingerprint",
  )
  let fp_b = @corpus.simhash64(
    "MoonBit archival pipeline deterministic fingerprint",
  )
  let fp_c = @corpus.simhash64("Alpine botanical gardens perennial flowers")
  assert_eq(fp_a, fp_b)
  assert_eq(@corpus.hamming_distance64(fp_a, fp_b), 0)
  assert_eq(
    @corpus.hamming_distance64(fp_a, fp_c),
    @corpus.hamming_distance64(fp_c, fp_a),
  )
  assert_true(@corpus.hamming_distance64(fp_a, fp_c) <= 64)
  let hex = @corpus.simhash_hex(fp_a)
  assert_eq(hex.length(), 16)
  for ch in hex {
    let c = ch.to_int()
    assert_true((c >= 48 && c <= 57) || (c >= 97 && c <= 102))
  }
  // SimHashIndex parity with brute-force linear scan.
  for max_hamming in [0, 1, 2, 3, 4, 10, 64] {
    let index = @corpus.SimHashIndex::new(max_hamming~)
    let inserted : Array[UInt64?] = []
    let mut state = (max_hamming.to_uint64() + 17UL) * 0x94d049bb133111ebUL
    for i in 0..<30 {
      state = corpus_fuzz_next(state)
      let fp_opt : UInt64? = if i % 7 == 3 { None } else { Some(state) }
      let assigned = index.insert_opt(fp_opt)
      assert_eq(assigned, i)
      inserted.push(fp_opt)
    }
    assert_eq(index.length(), 30)
    assert_true(index.find_near_duplicate_opt(None) is None)
    for _ in 0..<30 {
      state = corpus_fuzz_next(state)
      let query = state
      let mut brute : Int32? = None
      for i in 0..<inserted.length() {
        match inserted[i] {
          Some(existing) =>
            if brute is None &&
              @corpus.hamming_distance64(existing, query) <= max_hamming {
              brute = Some(i)
            }
          None => ()
        }
      }
      let got = index.find_near_duplicate_opt(Some(query))
      if max_hamming > 3 {
        assert_eq(got, brute)
      } else {
        match brute {
          Some(_) =>
            match got {
              Some(idx) => {
                assert_true(idx >= 0 && idx < inserted.length())
                match inserted[idx] {
                  Some(existing) =>
                    assert_true(
                      @corpus.hamming_distance64(existing, query) <= max_hamming,
                    )
                  None => fail("SimHashIndex returned a None slot")
                }
              }
              None =>
                fail("SimHashIndex LSH missed a brute-force near duplicate")
            }
          None => assert_true(got is None)
        }
      }
      assert_eq(index.find_near_duplicate(query), got)
    }
  }
  let neg_index = @corpus.SimHashIndex::new(max_hamming=-5)
  assert_eq(neg_index.insert(42UL), 0)
  assert_eq(neg_index.find_near_duplicate(42UL), Some(0))
  assert_true(neg_index.find_near_duplicate(43UL) is None)
  // MinHash signature and Jaccard properties.
  for n in [-1, 0, 1, 8, 64] {
    let sig = @corpus.minhash_signature("MoonBit archival pipeline", num_perm=n)
    assert_eq(sig.hashes.length(), if n <= 0 { 0 } else { n })
  }
  assert_eq(@corpus.minhash_signature("", num_perm=8).hashes.length(), 0)
  let sig_a = @corpus.minhash_signature(
    "MoonBit archival pipeline deterministic",
    num_perm=64,
  )
  let sig_b = @corpus.minhash_signature(
    "MoonBit archival pipeline deterministic",
    num_perm=64,
  )
  let sig_c = @corpus.minhash_signature(
    "Alpine botanical gardens perennial flowers",
    num_perm=64,
  )
  assert_eq(sig_a, sig_b)
  assert_eq(@corpus.minhash_jaccard(sig_a, sig_b), 1.0)
  assert_eq(
    @corpus.minhash_jaccard(sig_a, sig_c),
    @corpus.minhash_jaccard(sig_c, sig_a),
  )
  let jac = @corpus.minhash_jaccard(sig_a, sig_c)
  assert_true(jac >= 0.0 && jac <= 1.0)
  assert_eq(@corpus.minhash_jaccard({ hashes: [], }, { hashes: [], }), 0.0)
  // MinHashLshIndex properties across thresholds, bands, and num_perm.
  let thresholds = [0.0, 0.1, 0.25, 0.3, 0.5, 0.8, 0.99, 1.0, -1.0, 2.0]
  let bands_list = [0, 1, 2, 3, 5, 32, 64, 100, -1]
  let perms = [1, 2, 3, 4, 5, 8, 16, 64, 0, -1]
  for threshold in thresholds {
    for bands in bands_list {
      for num_perm in perms {
        let index = @corpus.MinHashLshIndex::new(threshold~, num_perm~, bands~)
        let clean_threshold = if threshold.is_nan() {
          0.8
        } else if threshold < 0.0 {
          0.0
        } else if threshold > 1.0 {
          1.0
        } else {
          threshold
        }
        let p = if num_perm <= 0 { 64 } else { num_perm }
        let use_lsh = clean_threshold > 0.0 &&
          (
            (bands > 0 && p / 2 > 0) ||
            (bands <= 0 && p >= 2 && clean_threshold > 0.25)
          )
        let mut state = (
            threshold.to_int().to_uint64() +
            bands.to_uint64() +
            num_perm.to_uint64() +
            31UL
          ) *
          0xbf58476d1ce4e5b9UL
        let sigs : Array[@corpus.MinHashSignature] = []
        for i in 0..<16 {
          state = corpus_fuzz_next(state)
          let len = if i == 0 { 0 } else if i % 5 == 0 { p / 2 } else { p }
          let hashes : Array[UInt64] = []
          for j in 0..<len {
            state = corpus_fuzz_next(state)
            hashes.push(state ^ (j.to_uint64() * 0x9e3779b97f4a7c15UL))
          }
          let sig : @corpus.MinHashSignature = { hashes, }
          assert_eq(index.insert(sig), i)
          sigs.push(sig)
        }
        assert_eq(index.length(), 16)
        for qi in 0..<16 {
          state = corpus_fuzz_next(state)
          let q_len = if qi == 0 { 0 } else if qi % 4 == 0 { p / 2 } else { p }
          let q_hashes : Array[UInt64] = []
          for j in 0..<q_len {
            state = corpus_fuzz_next(state)
            q_hashes.push(state ^ (j.to_uint64() * 0x9e3779b97f4a7c15UL))
          }
          let q : @corpus.MinHashSignature = { hashes: q_hashes, }
          let got = index.find_near_duplicate(q)
          if q.hashes.is_empty() {
            assert_true(got is None)
          } else {
            match got {
              Some(idx) => {
                assert_true(idx >= 0 && idx < sigs.length())
                assert_false(sigs[idx].hashes.is_empty())
                assert_true(
                  @corpus.minhash_jaccard(sigs[idx], q) >= clean_threshold,
                )
              }
              None => ()
            }
            // Identical signature must always be found.
            let identical_idx = 1
            let identical = sigs[identical_idx]
            if !identical.hashes.is_empty() {
              assert_true(index.find_near_duplicate(identical) is Some(_))
            }
            // Linear-scan configurations must match brute force exactly.
            let linear = !use_lsh ||
              clean_threshold <= 0.0 ||
              q.hashes.length() < p
            if linear {
              let mut brute : Int32? = None
              for i in 0..<sigs.length() {
                if !sigs[i].hashes.is_empty() &&
                  @corpus.minhash_jaccard(sigs[i], q) >= clean_threshold {
                  brute = Some(i)
                  break
                }
              }
              assert_eq(got, brute)
            }
          }
        }
      }
    }
  }
  // NaN threshold sanitizes to 0.8 and identical signatures still match.
  let nan_index = @corpus.MinHashLshIndex::new(threshold=0.0 / 0.0, num_perm=64)
  let nan_sig = @corpus.minhash_signature(
    "NaN threshold signature",
    num_perm=64,
  )
  assert_eq(nan_index.insert(nan_sig), 0)
  assert_eq(nan_index.find_near_duplicate(nan_sig), Some(0))
}
