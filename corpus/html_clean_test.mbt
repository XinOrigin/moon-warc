///|
fn hc_u(s : String) -> Bytes {
  @utf8.encode(s)
}

///|
fn hc_ex(s : String, c : @corpus.HtmlCleaning) -> @corpus.ExtractedHtml {
  @corpus.extract_html_text(hc_u(s), cleaning=c)
}

///|
test "html cleaning handles empty and whitespace-only documents" {
  for c in [@corpus.Off, @corpus.Structural, @corpus.StructuralLinkDensity] {
    let r = @corpus.extract_html_text(b"", cleaning=c)
    assert_eq(
      (r.title, r.text, r.text_length, r.link_count, r.paragraph_count),
      (None, "", 0, 0, 0),
    )
    let w = hc_ex(" \n\t <p> </p> ", c)
    assert_eq(w.text, "")
  }
}

///|
test "structural cleaning drops hidden, controls, roles, and non-content anchors" {
  let html = "<html><head><title>T</title></head><body><p>Keep <a href=\"/in\">inline link</a> text.</p><div><a href=\"/out\">outside link</a> tail</div><div hidden>HIDDEN</div><div aria-hidden=\"TRUE\">ARIA</div><div style=\"color:red; DISPLAY : none\">STYLE</div><div style=\"visibility: hidden\">VIS</div><div role=\"navigation\">ROLE</div><button>BTN</button><select><option>OPT1<option>OPT2</select><label>LBL</label><textarea>TA</textarea><table><tr><td><a href=\"/t\">table link</a></td></tr></table></body></html>"
  let r = hc_ex(html, @corpus.Structural)
  assert_true(r.text.contains("Keep inline link text."))
  assert_true(r.text.contains("tail"))
  assert_true(r.text.contains("table link"))
  for
    bad in [
      "outside link", "HIDDEN", "ARIA", "STYLE", "VIS", "ROLE", "BTN", "OPT1", "OPT2",
      "LBL", "TA",
    ] {
    assert_false(r.text.contains(bad))
  }
}

///|
test "structural cleaning does not let hidden void tags swallow the document" {
  let html = "<body><img src=\"x\" style=\"display:none\"><input hidden><br hidden><p>Visible body text</p></body>"
  let r = hc_ex(html, @corpus.Structural)
  assert_eq(r.text, "Visible body text")
}

///|
test "structural cleaning handles nested anchors, hidden subtrees, and protected paragraphs" {
  let html = "<body><div hidden><div>INNER_HIDDEN</div><p>P_IN_HIDDEN</p></div><p>Outer <a href=\"/1\">link <span>nested</span></a> end.</p><a href=\"/2\">outer <p>inner p</p> tail</a><p>After</p></body>"
  let r = hc_ex(html, @corpus.Structural)
  assert_true(r.text.contains("Outer link nested end."))
  assert_true(r.text.contains("After"))
  for bad in ["INNER_HIDDEN", "P_IN_HIDDEN", "outer", "inner p", "tail"] {
    assert_false(r.text.contains(bad))
  }
}

///|
test "link-density block removal drops link-heavy blocks only when page guard holds" {
  let guarded = "<body><p>This is a sufficiently long non-link paragraph with more than thirty characters.</p><div><p><a href=\"/a\">Link A</a> <a href=\"/b\">Link B</a></p></div><p>Keep this closing paragraph with enough non-link text to remain.</p></body>"
  let s = hc_ex(guarded, @corpus.Structural)
  let l = hc_ex(guarded, @corpus.StructuralLinkDensity)
  assert_true(s.text.contains("Link A") && s.text.contains("Link B"))
  assert_false(l.text.contains("Link A") || l.text.contains("Link B"))
  assert_true(l.text.contains("sufficiently long non-link paragraph"))
  let unguarded = "<body><div><p><a href=\"/a\">Only Link</a></p></div></body>"
  let u = hc_ex(unguarded, @corpus.StructuralLinkDensity)
  assert_true(u.text.contains("Only Link"))
}

///|
test "link-density block removal respects p20, headings, article/main, length, and ratio guards" {
  let g = "<p>This page has a long non-link paragraph that enables the link density guard for all blocks.</p>"
  let p20 = g +
    "<div><p>Non-link paragraph with at least twenty chars <a href=\"/x\">Link</a></p></div>"
  let r1 = hc_ex(p20, @corpus.StructuralLinkDensity)
  assert_true(r1.text.contains("Link"))
  let head = g +
    "<div><h2>H</h2><p><a href=\"/x\">Link Link Link Link Link Link Link Link Link Link</a></p>Label</div>"
  let r2 = hc_ex(head, @corpus.StructuralLinkDensity)
  assert_true(r2.text.contains("H") && r2.text.contains("Label"))
  let art = g + "<article><div><p><a href=\"/x\">Link</a></p></div></article>"
  let r3 = hc_ex(art, @corpus.StructuralLinkDensity)
  assert_true(r3.text.contains("Link"))
  let long = g +
    "<div><p><a href=\"/x\">" +
    "Link ".repeat(130) +
    "</a></p></div>"
  let r4 = hc_ex(long, @corpus.StructuralLinkDensity)
  assert_true(r4.text.contains("Link"))
  let low = g + "<div><p>Non-link text here <a href=\"/x\">Link</a></p></div>"
  let r5 = hc_ex(low, @corpus.StructuralLinkDensity)
  assert_true(r5.text.contains("Link"))
}

///|
test "link-density block removal handles pure link blocks and nested blocks" {
  let pure = "<body><div><a href=\"/1\">One</a><a href=\"/2\">Two</a></div></body>"
  let r = hc_ex(pure, @corpus.StructuralLinkDensity)
  assert_eq(r.text, "")
  let nested = "<body><p>This page has a long non-link paragraph that enables the link density guard for all blocks.</p><div><p><a href=\"/1\">Outer Link</a></p><div><p><a href=\"/2\">Inner Link</a></p></div></div><p>Closing paragraph with enough non-link text to keep the page guard active.</p></body>"
  let n = hc_ex(nested, @corpus.StructuralLinkDensity)
  assert_false(n.text.contains("Outer Link") || n.text.contains("Inner Link"))
  assert_true(n.text.contains("Closing paragraph"))
}

///|
test "html cleaning preserves UTF-8, fullwidth, BOM, and entity text" {
  let html = "<body><p>Ｈｅｌｌｏ　世界 &amp; café — <a href=\"/x\">链接</a></p><div hidden>隐藏</div><div style=\"display:none\">ＦＵＬＬ</div></body>"
  let r = hc_ex(html, @corpus.StructuralLinkDensity)
  assert_true(r.text.contains("Ｈｅｌｌｏ 世界 & café — 链接"))
  assert_false(r.text.contains("隐藏") || r.text.contains("ＦＵＬＬ"))
  assert_eq(r.text_length, r.text.char_length())
  let bom = b"\xef\xbb\xbf" + hc_u("<p>全角ＡＢＣ</p>")
  let b = @corpus.extract_html_text(bom, cleaning=@corpus.Structural)
  assert_eq(b.text, "全角ＡＢＣ")
}

///|
test "html cleaning keeps decoded text and raw CDATA with link density" {
  let r = hc_ex(
    "<body><p>Visible &amp; text.</p><![CDATA[Raw &amp; marker]]></body>",
    @corpus.StructuralLinkDensity,
  )
  assert_true(r.text.contains("Visible & text."))
  assert_true(r.text.contains("Raw &amp; marker"))
}

///|
test "CorpusConfig html_cleaning wires structural cleaning through the pipeline" {
  let html = "<html><head><title>Clean</title></head><body><p>Visible paragraph with enough text for corpus quality filters and language detection to keep this document.</p><div hidden>HIDDEN</div><textarea>TEXTAREA</textarea></body></html>"
  let rec = hrec("<urn:uuid:clean-1>", "https://example.org/clean", html)
  let off = @corpus.build_corpus([rec])
  let on = @corpus.build_corpus([rec], config={
    ..@corpus.CorpusConfig::default(),
    html_cleaning: @corpus.Structural,
  })
  assert_true(
    off.documents[0].text.contains("HIDDEN") &&
    off.documents[0].text.contains("TEXTAREA"),
  )
  assert_false(
    on.documents[0].text.contains("HIDDEN") ||
    on.documents[0].text.contains("TEXTAREA"),
  )
  assert_true(on.documents[0].text.contains("Visible paragraph"))
}

///|
test "CorpusConfig html_cleaning works with Win1252 charset decoding" {
  let html = b"<html><head><title>Win</title></head><body><p>caf\xe9 visible paragraph with enough text for corpus quality filters and language detection to keep this document.</p><div hidden>HIDDEN</div></body></html>"
  let rec = bpc_response(
    "<urn:uuid:clean-win>",
    "https://example.org/win",
    html,
    content_type="text/html; charset=windows-1252",
  )
  let res = @corpus.build_corpus([rec], config={
    ..@corpus.CorpusConfig::default(),
    html_cleaning: @corpus.Structural,
  })
  assert_eq(
    res.documents[0].text,
    "caf\u{00E9} visible paragraph with enough text for corpus quality filters and language detection to keep this document.",
  )
}

///|
test "html cleaning handles malformed nesting and unclosed tags" {
  let cases : Array[(String, String, String)] = [
    ("<p>before<div/>after</p>", "before", "ZZZ"),
    (
      "<div hidden><div>inner</div>after</div><p>visible</p>", "visible", "inner",
    ),
    ("<select><option>one<option>two</select><p>visible</p>", "visible", "one"),
    ("<a href=\"/x\">unclosed anchor", "", "unclosed"),
    ("<p>text<a href=\"/x\">link</p>tail", "link", "ZZZ"),
  ]
  for c in cases {
    let r = hc_ex(c.0, @corpus.StructuralLinkDensity)
    if !c.1.is_empty() {
      assert_true(r.text.contains(c.1))
    }
    assert_false(r.text.contains(c.2))
  }
  assert_true(
    hc_ex(cases[0].0, @corpus.StructuralLinkDensity).text.contains("after"),
  )
  assert_true(
    hc_ex(cases[4].0, @corpus.StructuralLinkDensity).text.contains("tail"),
  )
}

///|
test "html cleaning is deterministic across repeated runs and truncation boundaries" {
  let html = "<html><head><title>T</title></head><body><p>正文 <a href=\"/x\">链接</a> text</p><div hidden><p>hidden</p></div><div><p><a href=\"/y\">Link</a></p></div><p>This is a long non-link paragraph that enables the link density guard for the page.</p></body></html>"
  let bytes = hc_u(html)
  for c in [@corpus.Structural, @corpus.StructuralLinkDensity] {
    let a = @corpus.extract_html_text(bytes, cleaning=c)
    let b = @corpus.extract_html_text(bytes, cleaning=c)
    assert_eq(a, b)
    for k in 0..<=bytes.length() {
      let t = @corpus.extract_html_text(bytes, max_scan_bytes=k, cleaning=c)
      assert_eq(t.text_length, t.text.char_length())
      assert_false(t.text.contains("\u{FFFD}"))
    }
  }
}
