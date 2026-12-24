///|
fn rhtml(seed : UInt64) -> String {
  let fragments : Array[String] = [
    "<!DOCTYPE html>", "<html>", "<head>", "</head>", "<body>", "</body>", "<title>",
    "</title>", "<textarea>", "</textarea>", "<p>", "</p>", "<div>", "</div>", "<a href=\"/x\">",
    "</a>", "<script>", "</script>", "<style>", "</style>", "<svg>", "</svg>", "<math>",
    "</math>", "<nav>", "</nav>", "<footer>", "</footer>", "<template>", "</template>",
    "<br/>", "<div data-x=\"a > b\">", "<a title='q'>", "<a title=\"unclosed>", "<svg class=\"icon\"/>",
    "<!--", "-->", "<!-->", "<!--->", "--!>", "<![CDATA[", "]]>", "<?xml version=\"1.0\"?>",
    "<?php echo 1; ?>", "<?unclosed", "&amp;", "&lt;", "&gt;", "&quot;", "&apos;",
    "&nbsp;", "&mdash;", "&hellip;", "&copy;", "&trade;", "&#65;", "&#x1F680;", "&#146;",
    "&#0;", "&#xD800;", "&nope;", "&", "Hello", "World", "MoonBit", "网页归档",
    "中文", "日本語", "한국어", "Привет", "مرحبا", "😀", " ",
    "\n", "\t", "\u{0000}", "\u{0007}", "\u{2003}", "\u{FEFF}", "<", ">", "\"", "'",
    "SECRET", "Visible", "Body", "Title",
  ]
  let mut state = seed
  let sb = StringBuilder()
  state = nx(state)
  let count = (state >> 33).to_int() % 28 + 1
  for _ in 0..<count {
    state = nx(state)
    sb.write_string(fragments[(state >> 33).to_int() % fragments.length()])
  }
  sb.to_string()
}

///|
fn b13_attrs(seed : UInt64, pieces : Array[String], max : Int32) -> String {
  let mut state = seed
  let sb = StringBuilder()
  state = nx(state)
  let count = (state >> 33).to_int() % max + 1
  for _ in 0..<count {
    state = nx(state)
    sb.write_string(pieces[(state >> 33).to_int() % pieces.length()])
  }
  sb.to_string()
}

///|
test "B13 HTML fuzz: random tag soup invariants, truncation, BOM, and control-free output" {
  let bom = b"\xef\xbb\xbf"
  for seed in 0..<3 {
    let bytes = u(rhtml((seed.to_uint64() + 1UL) * 0x9e3779b97f4a7c15UL))
    let res = ex(bytes)
    assert_eq(res.text_length, res.text.char_length())
    assert_eq(res.paragraph_count, lines(res.text))
    assert_false(ctrl(res.text))
    let rb = ex(bom + bytes)
    assert_eq((rb.title, rb.text), (res.title, res.text))
    for k in [0, 1, 16, bytes.length()] {
      let rk = exm(bytes, k)
      assert_false(rk.text.contains("\u{FFFD}"))
      assert_eq(rk.text_length, rk.text.char_length())
    }
  }
}

///|
test "B13 HTML fuzz: byte-boundary truncation, PI recovery, incomplete tags, and foreign raw text" {
  let bytes = u("<p>aé中😀b</p><p>c&amp;d</p>")
  let full = ex(bytes)
  for k in 0..<=bytes.length() {
    let r = exm(bytes, k)
    assert_false(r.text.contains("\u{FFFD}"))
    assert_eq(r.text_length, r.text.char_length())
    if k == bytes.length() {
      assert_eq((r.text, r.title), (full.text, full.title))
    }
  }
  let cases : Array[(String, String)] = [
    ("<?xml version=\"1.0\"><p>Body</p>", "Body"),
    ("<?unclosed", ""),
    ("<p>Before</p><?pi <b>Hidden</b>?><p>After</p>", "Before\nAfter"),
    ("<svg><script>SECRET</script></svg><p>Body</p>", "Body"),
  ]
  for c in cases {
    assert_eq(ex(u(c.0)).text, c.1)
  }
  assert_eq(ex(u("<p>Hi</p><a href=\"x\">")).link_count, 1)
  assert_eq(
    ex(u("<p>a\u{0000}b\u{0007}c\u{007F}d\u{0081}e\u{0085}f</p>")).text,
    "abcde f",
  )
  assert_eq(
    ex(u("<p>a\u{2003}\u{2028}\u{2029}\u{202F}\u{205F}\u{FEFF}b</p>")).text,
    "a b",
  )
  assert_eq(
    ex(
      u(
        "<head><title>A\u{0007}B\u{2003}C</title></head><body><p>Body</p></body>",
      ),
    ).title,
    Some("AB C"),
  )
}

///|
test "B13 HTML fuzz: attribute scanner, entity integration, link/paragraph counts, and RCDATA" {
  let attr_pieces : Array[String] = [
    " a=\"x>y\"", " b='q<r'", " c=unquoted", " d = \"z\"", " e=\"x\"f=\"y\"", " g/",
    " h='a > b'", " i=\"\"", " j=''", " k=1/2", " l=\"<p>no</p>\"", " m='\"'", " n=\"'\"",
    " o=Bob's",
  ]
  for seed in 0..<3 {
    let attrs = b13_attrs(
      (seed.to_uint64() + 3UL) * 0xbf58476d1ce4e5b9UL,
      attr_pieces,
      6,
    )
    let r = ex(u("<div" + attrs + ">MARKER</div>"))
    assert_true(r.text.contains("MARKER"))
    assert_false(r.text.contains("no"))
  }
  let svg_pieces : Array[String] = [
    " a=\"x>y\"", " b='q<r'", " c=\"\"", " d=''", " e=\"x\"f=\"y\"", " g = \"z\"",
    " h='a > b'",
  ]
  for seed in 0..<3 {
    let attrs = b13_attrs(
      (seed.to_uint64() + 5UL) * 0x94d049bb133111ebUL,
      svg_pieces,
      5,
    )
    assert_true(ex(u("<svg" + attrs + "/>MARKER")).text.contains("MARKER"))
    let r2 = ex(u("<svg" + attrs + ">Hidden</svg>MARKER"))
    assert_true(r2.text.contains("MARKER") && !r2.text.contains("Hidden"))
  }
  let entity_pieces : Array[String] = [
    "&amp;", "&lt;", "&gt;", "&quot;", "&apos;", "&mdash;", "&ndash;", "&hellip;",
    "&copy;", "&reg;", "&trade;", "&lsquo;", "&rsquo;", "&ldquo;", "&rdquo;", "&bull;",
    "&middot;", "&#65;", "&#x1F680;", "&#146;", "&#0;", "&#xD800;", "&#x110000;",
    "&nope;", "&", "&#", "&#x", "&#;", "&#x;", "Hello", "MoonBit", "中文", "日本語",
    "😀", "123",
  ]
  for seed in 0..<3 {
    let raw = b13_attrs(
      (seed.to_uint64() + 7UL) * 0x9e3779b97f4a7c15UL,
      entity_pieces,
      12,
    )
    let decoded = dec(raw)
    assert_eq(ex(u("<p>" + raw + "</p>")).text, decoded)
    let t = ex(
      u("<head><title>" + raw + "</title></head><body><p>Body</p></body>"),
    )
    assert_eq(
      t.title,
      if decoded.trim().is_empty() {
        None
      } else {
        Some(decoded)
      },
    )
  }
  let links = ex(
    u(
      "<p><a href=\"/1\">One</a> <a>Two</a></p><nav><a href=\"/nav\">NAVX</a></nav><header><a>HDRX</a></header><footer><a>FTRX</a></footer><aside><a>ASIDEX</a></aside><template><a>TPLX</a></template><svg><a>SVGX</a></svg><script><a>SCRX</a></script><style><a>STYX</a></style><!-- <a>CMTX</a> --><a href=\"/2\">Three</a>",
    ),
  )
  assert_eq(links.link_count, 3)
  for s in ["One", "Two", "Three"] {
    assert_true(links.text.contains(s))
  }
  for
    s in [
      "NAVX", "HDRX", "FTRX", "ASIDEX", "TPLX", "SVGX", "SCRX", "STYX", "CMTX",
    ] {
    assert_false(links.text.contains(s))
  }
  let title_rc = ex(
    u(
      "<head><title>Using <script> &amp; <b> in HTML</title></head><body><p>Body</p></body>",
    ),
  )
  assert_eq(
    (title_rc.title, title_rc.text),
    (Some("Using <script> & <b> in HTML"), "Body"),
  )
}
