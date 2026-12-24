///|
fn b13_next(state : UInt64) -> UInt64 {
  state * 6364136223846793005UL + 1442695040888963407UL
}

///|
fn b13_count_chars(s : String) -> Int32 {
  let mut n = 0
  for _ in s {
    n = n + 1
  }
  n
}

///|
fn b13_count_lines(s : String) -> Int32 {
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
fn b13_has_nonws_control(s : String) -> Bool {
  for ch in s {
    let c = ch.to_int()
    if (c < 0x20 && !(c >= 9 && c <= 13)) || (c >= 0x7F && c <= 0x9F) {
      return true
    }
  }
  false
}

///|
fn b13_has_any_control(s : String) -> Bool {
  for ch in s {
    let c = ch.to_int()
    if c < 0x20 || (c >= 0x7F && c <= 0x9F) {
      return true
    }
  }
  false
}

///|
fn b13_random_html(seed : UInt64) -> String {
  let fragments = [
    "<!DOCTYPE html>", "<!DOCTYPE html PUBLIC \"a > b\">", "<html>", "<head>", "</head>",
    "<body>", "</body>", "<title>", "</title>", "<textarea>", "</textarea>", "<p>",
    "</p>", "<div>", "</div>", "<span>", "</span>", "<a href=\"/x\">", "</a>", "<a>",
    "<script>", "</script>", "<style>", "</style>", "<iframe>", "</iframe>", "<noscript>",
    "</noscript>", "<template>", "</template>", "<svg>", "</svg>", "<math>", "</math>",
    "<nav>", "</nav>", "<footer>", "</footer>", "<aside>", "</aside>", "<header>",
    "</header>", "<br/>", "<img src='x.png'/>", "<meta charset=\"utf-8\">", "<div data-x=\"a > b\">",
    "<a title='q'>", "<a title=\"unclosed>", "<a title='unclosed>", "<div a=\"x\"b=\"y\">",
    "<div a = \"x\">", "<svg class=\"icon\"/>", "<svg id=foo/>", "<math/>", "<!--",
    "-->", "<!-->", "<!--->", "--!>", "<!-- --!>", "<![CDATA[", "]]>", "<?xml version=\"1.0\"?>",
    "<?xml version=\"1.0\">", "<?php echo 1; ?>", "<?unclosed", "&amp;", "&lt;",
    "&gt;", "&quot;", "&apos;", "&nbsp;", "&mdash;", "&ndash;", "&hellip;", "&copy;",
    "&reg;", "&trade;", "&lsquo;", "&rsquo;", "&ldquo;", "&rdquo;", "&bull;", "&middot;",
    "&#65;", "&#x1F680;", "&#146;", "&#0;", "&#xD800;", "&#x110000;", "&nope;", "&",
    "&#", "&#x", "&#;", "&#x;", "Hello", "World", "MoonBit", "archive", "网页归档",
    "中文", "日本語", "한국어", "Привет", "مرحبا", "😀", " ",
    "\n", "\t", "\u{0000}", "\u{0007}", "\u{0081}", "\u{2003}", "\u{2028}", "\u{FEFF}",
    "<", ">", "\"", "'", "SECRET", "Visible", "Body", "Title",
  ]
  let mut state = seed
  let sb = StringBuilder()
  state = b13_next(state)
  let count = (state >> 33).to_int() % 28 + 1
  for _ in 0..<count {
    state = b13_next(state)
    sb.write_string(fragments[(state >> 33).to_int() % fragments.length()])
  }
  sb.to_string()
}

///|
test "B13 HTML fuzz: random tag soup invariants, truncation, BOM, and control-free output" {
  let bom = b"\xef\xbb\xbf"
  for seed in 0..<40 {
    let html = b13_random_html((seed.to_uint64() + 1UL) * 0x9e3779b97f4a7c15UL)
    let bytes = @utf8.encode(html)
    let res = @corpus.extract_html_text(bytes)
    assert_eq(res.text_length, b13_count_chars(res.text))
    assert_eq(res.paragraph_count, b13_count_lines(res.text))
    assert_true(res.link_count >= 0)
    assert_false(b13_has_nonws_control(res.text))
    match res.title {
      Some(t) => {
        assert_false(t.is_empty())
        assert_eq(t, t.trim().to_owned())
        assert_false(b13_has_any_control(t))
      }
      None => ()
    }
    assert_eq(
      @corpus.extract_html_title(bytes, max_scan_bytes=1048576),
      res.title,
    )
    let res_bom = @corpus.extract_html_text(bom + bytes)
    assert_eq(res_bom.title, res.title)
    assert_eq(res_bom.text, res.text)
    assert_eq(res_bom.link_count, res.link_count)
    assert_eq(res_bom.paragraph_count, res.paragraph_count)
    let cuts = [
      0,
      1,
      2,
      3,
      4,
      5,
      7,
      11,
      16,
      32,
      64,
      bytes.length() / 2,
      bytes.length() - 1,
      bytes.length(),
    ]
    for k in cuts {
      let rk = @corpus.extract_html_text(bytes, max_scan_bytes=k)
      assert_false(rk.text.contains("\u{FFFD}"))
      assert_eq(rk.text_length, b13_count_chars(rk.text))
      assert_eq(rk.paragraph_count, b13_count_lines(rk.text))
      let eff = if k > 0 { k } else { 1048576 }
      assert_true(rk.text_length <= eff)
      if k >= bytes.length() {
        assert_eq(rk.text, res.text)
        assert_eq(rk.title, res.title)
      }
    }
  }
}

///|
test "B13 HTML fuzz: byte-boundary truncation, PI recovery, incomplete tags, and foreign raw text" {
  let html = "<p>aé中😀b</p><p>c&amp;d</p>"
  let bytes = @utf8.encode(html)
  let full = @corpus.extract_html_text(bytes)
  for k in 0..<=bytes.length() {
    let r = @corpus.extract_html_text(bytes, max_scan_bytes=k)
    assert_false(r.text.contains("\u{FFFD}"))
    assert_eq(r.text_length, b13_count_chars(r.text))
    assert_eq(r.paragraph_count, b13_count_lines(r.text))
    let eff = if k > 0 { k } else { 1048576 }
    assert_true(r.text_length <= eff)
    if k == bytes.length() {
      assert_eq(r.text, full.text)
      assert_eq(r.title, full.title)
    }
  }
  let bom_bytes = b"\xef\xbb\xbf" + bytes
  for k in 0..<=bytes.length() {
    let r = @corpus.extract_html_text(bom_bytes, max_scan_bytes=k)
    assert_false(r.text.contains("\u{FFFD}"))
    assert_eq(r.text_length, b13_count_chars(r.text))
    let eff = if k > 0 { k } else { 1048576 }
    assert_true(r.text_length <= eff)
  }
  // Unclosed processing instructions recover at the first '>' instead of
  // swallowing the remainder of the document.
  assert_eq(
    @corpus.extract_html_text(@utf8.encode("<?xml version=\"1.0\"><p>Body</p>")).text,
    "Body",
  )
  assert_eq(
    @corpus.extract_html_text(@utf8.encode("<?php echo 1; <p>Body</p>")).text,
    "Body",
  )
  assert_eq(@corpus.extract_html_text(@utf8.encode("<?unclosed")).text, "")
  assert_eq(
    @corpus.extract_html_text(@utf8.encode("<?unclosed <p>Body</p>")).text,
    "Body",
  )
  assert_eq(
    @corpus.extract_html_text(
      @utf8.encode("<?xml version=\"1.0\"?><p>Body</p>"),
    ).text,
    "Body",
  )
  assert_eq(
    @corpus.extract_html_text(
      @utf8.encode("<p>Before</p><?pi <b>Hidden</b>?><p>After</p>"),
    ).text,
    "Before\nAfter",
  )
  // Incomplete tags at EOF do not count as links or emit block breaks.
  assert_eq(
    @corpus.extract_html_text(@utf8.encode("<p>Hi</p><a")).link_count,
    0,
  )
  assert_eq(
    @corpus.extract_html_text(@utf8.encode("<p>Hi</p><a href=\"x\"")).link_count,
    0,
  )
  assert_eq(
    @corpus.extract_html_text(@utf8.encode("<p>Hi</p><a href=\"x\">")).link_count,
    1,
  )
  let complete_a = @corpus.extract_html_text(
    @utf8.encode("<p>Hi</p><a href=\"x\">Link</a>"),
  )
  assert_eq(complete_a.link_count, 1)
  assert_eq(complete_a.text, "Hi\nLink")
  // Foreign-content raw-text tags keep data-state tokenization so an unclosed
  // <script>/<style> inside <svg>/<math> cannot swallow following body content.
  assert_eq(
    @corpus.extract_html_text(
      @utf8.encode("<svg><script>var x=1;</svg><p>Body</p>"),
    ).text,
    "Body",
  )
  assert_eq(
    @corpus.extract_html_text(
      @utf8.encode("<svg><script>var x=1;</script></svg><p>Body</p>"),
    ).text,
    "Body",
  )
  assert_eq(
    @corpus.extract_html_text(@utf8.encode("<svg><style>.x{}</svg><p>Body</p>")).text,
    "Body",
  )
  let math_script = @corpus.extract_html_text(
    @utf8.encode("<math><script>var x=1;</math><p>Body</p>"),
  )
  assert_true(math_script.text.contains("Body"))
  assert_true(math_script.text.contains("var x=1;"))
  let svg_secret = @corpus.extract_html_text(
    @utf8.encode("<svg><script>SECRET</script></svg><p>Body</p>"),
  )
  assert_eq(svg_secret.text, "Body")
  assert_false(svg_secret.text.contains("SECRET"))
  // Unclosed RCDATA recovery keeps both preceding and following body text.
  let ta = @corpus.extract_html_text(
    @utf8.encode("<p>Before</p><textarea><p>Inside</p>"),
  )
  assert_true(ta.text.contains("Before"))
  assert_true(ta.text.contains("Inside"))
  let ti = @corpus.extract_html_text(
    @utf8.encode("<body><title>My Title<p>Body</p>"),
  )
  assert_true(ti.text.contains("Body"))
  // Control characters are stripped; Unicode whitespace collapses to one space.
  let ctrl = @corpus.extract_html_text(
    @utf8.encode("<p>a\u{0000}b\u{0007}c\u{007F}d\u{0081}e\u{0085}f</p>"),
  )
  assert_eq(ctrl.text, "abcde f")
  let ws = @corpus.extract_html_text(
    @utf8.encode("<p>a\u{2003}\u{2028}\u{2029}\u{202F}\u{205F}\u{FEFF}b</p>"),
  )
  assert_eq(ws.text, "a b")
  let ws_only = @corpus.extract_html_text(
    @utf8.encode("<p>\u{1680}\u{3000}\u{00A0}</p>"),
  )
  assert_eq(ws_only.text, "")
  let tctrl = @corpus.extract_html_text(
    @utf8.encode(
      "<head><title>A\u{0007}B\u{2003}C</title></head><body><p>Body</p></body>",
    ),
  )
  assert_eq(tctrl.title, Some("AB C"))
}

///|
test "B13 HTML fuzz: attribute scanner, entity integration, link/paragraph counts, and RCDATA" {
  let attr_pieces = [
    " a=\"x>y\"", " b='q<r'", " c=unquoted", " d = \"z\"", " e=\"x\"f=\"y\"", " g/",
    " h='a > b'", " i=\"\"", " j=''", " k=1/2", " l=\"<p>no</p>\"", " m='\"'", " n=\"'\"",
    " o=Bob's",
  ]
  for seed in 0..<30 {
    let mut state = (seed.to_uint64() + 3UL) * 0xbf58476d1ce4e5b9UL
    let sb = StringBuilder()
    sb.write_string("<div")
    state = b13_next(state)
    let count = (state >> 33).to_int() % 6 + 1
    for _ in 0..<count {
      state = b13_next(state)
      sb.write_string(
        attr_pieces[(state >> 33).to_int() % attr_pieces.length()],
      )
    }
    sb.write_string(">MARKER</div>")
    let r = @corpus.extract_html_text(@utf8.encode(sb.to_string()))
    assert_true(r.text.contains("MARKER"))
    assert_false(r.text.contains("no"))
  }
  let svg_attr_pieces = [
    " a=\"x>y\"", " b='q<r'", " c=\"\"", " d=''", " e=\"x\"f=\"y\"", " g = \"z\"",
    " h='a > b'",
  ]
  for seed in 0..<20 {
    let mut state = (seed.to_uint64() + 5UL) * 0x94d049bb133111ebUL
    let sb = StringBuilder()
    sb.write_string("<svg")
    state = b13_next(state)
    let count = (state >> 33).to_int() % 5 + 1
    for _ in 0..<count {
      state = b13_next(state)
      sb.write_string(
        svg_attr_pieces[(state >> 33).to_int() % svg_attr_pieces.length()],
      )
    }
    sb.write_string("/>MARKER")
    let r = @corpus.extract_html_text(@utf8.encode(sb.to_string()))
    assert_true(r.text.contains("MARKER"))
    let sb2 = StringBuilder()
    sb2.write_string("<svg")
    state = b13_next(state)
    let count2 = (state >> 33).to_int() % 5 + 1
    for _ in 0..<count2 {
      state = b13_next(state)
      sb2.write_string(
        svg_attr_pieces[(state >> 33).to_int() % svg_attr_pieces.length()],
      )
    }
    sb2.write_string(">Hidden</svg>MARKER")
    let r2 = @corpus.extract_html_text(@utf8.encode(sb2.to_string()))
    assert_true(r2.text.contains("MARKER"))
    assert_false(r2.text.contains("Hidden"))
  }
  for seed in 0..<20 {
    let quote = if seed % 2 == 0 { "\"" } else { "'" }
    let marker = "MARKER" + seed.to_string()
    let html = "<a title=" + quote + "oops><p>" + marker + "</p>"
    let r = @corpus.extract_html_text(@utf8.encode(html))
    assert_true(r.text.contains(marker))
  }
  let entity_pieces = [
    "&amp;", "&lt;", "&gt;", "&quot;", "&apos;", "&mdash;", "&ndash;", "&hellip;",
    "&copy;", "&reg;", "&trade;", "&lsquo;", "&rsquo;", "&ldquo;", "&rdquo;", "&bull;",
    "&middot;", "&#65;", "&#x1F680;", "&#146;", "&#0;", "&#xD800;", "&#x110000;",
    "&nope;", "&", "&#", "&#x", "&#;", "&#x;", "Hello", "MoonBit", "中文", "日本語",
    "😀", "123",
  ]
  for seed in 0..<40 {
    let mut state = (seed.to_uint64() + 7UL) * 0x9e3779b97f4a7c15UL
    let sb = StringBuilder()
    state = b13_next(state)
    let count = (state >> 33).to_int() % 12 + 1
    for _ in 0..<count {
      state = b13_next(state)
      sb.write_string(
        entity_pieces[(state >> 33).to_int() % entity_pieces.length()],
      )
    }
    let raw = sb.to_string()
    let decoded = @corpus.decode_html_entities(raw)
    let r = @corpus.extract_html_text(@utf8.encode("<p>" + raw + "</p>"))
    assert_eq(r.text, decoded)
    let t = @corpus.extract_html_text(
      @utf8.encode(
        "<head><title>" + raw + "</title></head><body><p>Body</p></body>",
      ),
    )
    if decoded.trim().is_empty() {
      assert_eq(t.title, None)
    } else {
      assert_eq(t.title, Some(decoded))
    }
    assert_eq(t.text, "Body")
  }
  let links = @corpus.extract_html_text(
    @utf8.encode(
      "<p><a href=\"/1\">One</a> <a>Two</a></p><nav><a href=\"/nav\">NAVX</a></nav><header><a>HDRX</a></header><footer><a>FTRX</a></footer><aside><a>ASIDEX</a></aside><template><a>TPLX</a></template><svg><a>SVGX</a></svg><script><a>SCRX</a></script><style><a>STYX</a></style><!-- <a>CMTX</a> --><a href=\"/2\">Three</a>",
    ),
  )
  assert_eq(links.link_count, 3)
  assert_true(links.text.contains("One"))
  assert_true(links.text.contains("Two"))
  assert_true(links.text.contains("Three"))
  assert_false(links.text.contains("NAVX"))
  assert_false(links.text.contains("HDRX"))
  assert_false(links.text.contains("FTRX"))
  assert_false(links.text.contains("ASIDEX"))
  assert_false(links.text.contains("TPLX"))
  assert_false(links.text.contains("SVGX"))
  assert_false(links.text.contains("SCRX"))
  assert_false(links.text.contains("STYX"))
  assert_false(links.text.contains("CMTX"))
  let paras = @corpus.extract_html_text(
    @utf8.encode(
      "<p>One</p><p>Two<br>Three</p><div>Four</div><span>Five</span>",
    ),
  )
  assert_eq(paras.paragraph_count, 5)
  assert_eq(paras.text, "One\nTwo\nThree\nFour\nFive")
  let empty_paras = @corpus.extract_html_text(
    @utf8.encode("<p>   </p><p>&nbsp;</p><p>\u{3000}</p>"),
  )
  assert_eq(empty_paras.paragraph_count, 0)
  assert_eq(empty_paras.text, "")
  let title_rc = @corpus.extract_html_text(
    @utf8.encode(
      "<head><title>Using <script> &amp; <b> in HTML</title></head><body><p>Body</p></body>",
    ),
  )
  assert_eq(title_rc.title, Some("Using <script> & <b> in HTML"))
  assert_eq(title_rc.text, "Body")
  let ta_rc = @corpus.extract_html_text(
    @utf8.encode("<textarea><nav>X</nav><p>Y</p></textarea><p>Body</p>"),
  )
  assert_true(ta_rc.text.contains("X"))
  assert_true(ta_rc.text.contains("Y"))
  assert_true(ta_rc.text.contains("Body"))
}
