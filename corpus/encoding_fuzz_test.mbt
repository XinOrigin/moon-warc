///|
fn b14_cfg() -> @corpus.CorpusConfig {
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
fn b14_rec(id : String, ct : String, body : Bytes) -> @codec.WarcRecord {
  rec(
    id,
    "https://enc.example.org/" + id,
    u("HTTP/1.1 200 OK\r\nContent-Type: " + ct + "\r\n\r\n") + body,
  )
}

///|
test "B14 entity fuzz: numeric reference boundaries, named entities, and random entity soup" {
  let cases : Array[(String, String)] = [
    ("&#0;", "&#0;"),
    ("&#1;", ""),
    ("&#9;", "\t"),
    ("&#65;", "A"),
    ("&#128;", "€"),
    ("&#146;", "\u{2019}"),
    ("&#xD800;", "&#xD800;"),
    ("&#x10FFFF;", "\u{10FFFF}"),
    ("&#x110000;", "&#x110000;"),
    ("&#999999999999999999999999999999;", "&#999999999999999999999999999999;"),
  ]
  for c in cases {
    assert_eq(dec(c.0), c.1)
  }
  let named = "A &amp; B &lt; C &gt; &quot;D&quot; &apos;E&apos; F&nbsp;G &mdash; &ndash; &hellip; &copy; &reg; &trade; &lsquo;q&rsquo; &ldquo;Q&rdquo; &bull; &middot;"
  assert_eq(
    dec(named),
    "A & B < C > \"D\" 'E' F G \u{2014} \u{2013} \u{2026} \u{00A9} \u{00AE} \u{2122} \u{2018}q\u{2019} \u{201C}Q\u{201D} \u{2022} \u{00B7}",
  )
  assert_eq(
    dec("&AMP; &LT; &GT; &QUOT; &COPY; &REG;"),
    "& < > \" \u{00A9} \u{00AE}",
  )
  assert_eq(
    dec("&Amp; &Lt; &Copy; &APOS; &NBSP;"),
    "&Amp; &Lt; &Copy; &APOS; &NBSP;",
  )
  assert_eq(dec("&amp;lt;"), "&lt;")
  assert_eq(dec("&; &#; &#x; &amp &#65"), "&; &#; &#x; &amp &#65")
  let alphabet : Array[String] = [
    "&", "#", "x", "0", "1", "6", "5", ";", "a", "m", "p", "l", "t", "g", "q", "u",
    "o", "s", " ", "<", ">", "中", "-", "A", "M", "P", "L", "T", "G", "Q", "U",
    "O", "S", "e", "c", "r", "i", "d", "n", "b", "h", "f", "9",
  ]
  for seed in 0..<3 {
    let mut state = (seed.to_uint64() + 13UL) * 0x9e3779b97f4a7c15UL
    let sb = StringBuilder()
    state = nx(state)
    let n = (state >> 33).to_int() % 30
    for _ in 0..<n {
      state = nx(state)
      sb.write_string(alphabet[(state >> 33).to_int() % alphabet.length()])
    }
    let raw = sb.to_string()
    let got = dec(raw)
    assert_true(got.char_length() <= raw.char_length())
    assert_false(ctrl(got))
  }
}

///|
test "B14 encoding fuzz: charset matrix, BOM override, control stripping, and tiny scan bounds" {
  let relaxed = b14_cfg()
  let win_body = b"<html><head><title>Caf\xe9</title></head><body><p>\x93MoonBit\x94 r\xe9sum\xe9 \x97 archival corpus extraction for European legacy documents works cleanly without replacement characters.</p></body></html>"
  let win_types = [
    "text/html; charset=windows-1252", "text/html; charset=WINDOWS-1252", "text/html; charset=iso-8859-1",
    "text/html; charset=cp1252", "TEXT/HTML; CHARSET=Windows-1252", "application/xhtml+xml; charset=windows-1252",
  ]
  for idx in 0..<win_types.length() {
    let doc = fdoc(
      relaxed,
      b14_rec("win-" + idx.to_string(), win_types[idx], win_body),
    )
    assert_eq(doc.title, Some("Café"))
    assert_true(doc.text.contains("\u{201C}MoonBit\u{201D} résumé \u{2014}"))
    assert_false(doc.text.contains("\u{FFFD}") || ctrl(doc.text))
  }
  for
    ct in ["text/html; charset=utf-8", "text/html; charset=bogus", "text/html"] {
    let doc = fdoc(relaxed, b14_rec("utf8", ct, win_body))
    assert_true(doc.text.contains("\u{FFFD}"))
  }
  let bom_body = b"\xef\xbb\xbf<html><head><title>BOM Title</title></head><body><p>UTF-8 BOM content must override a legacy windows-1252 charset header and decode cleanly without mojibake.</p></body></html>"
  for ct in ["text/html; charset=windows-1252", "text/html; charset=utf-8"] {
    let doc = fdoc(relaxed, b14_rec("bom", ct, bom_body))
    assert_eq(doc.title, Some("BOM Title"))
    assert_true(
      doc.text.contains("UTF-8 BOM content must override") &&
      !doc.text.contains("\u{FFFD}"),
    )
  }
  let ctrl_doc = fdoc(
    relaxed,
    b14_rec(
      "win-ctrl", "text/html; charset=windows-1252", b"<p>A\x81B\x8dC\x8fD\x90E\x9dF\x00G\x07H\x93I\x94J\xe9K</p>",
    ),
  )
  assert_eq(ctrl_doc.text, "ABCDEFGH\u{201C}I\u{201D}JéK")
  let tiny_plain = u(
    "<!DOCTYPE html><html><head><title>Tiny 标题</title></head><body><main><p>中文内容 é 😀 MoonBit archival text for truncation testing.</p></main></body></html>",
  )
  let tiny_bodies : Array[(String, String, Bytes)] = [
    ("plain", "", tiny_plain),
    ("gzip", "gzip", @gzip.compress(tiny_plain, level=6)),
    ("deflate-zlib", "deflate", make_zlib_bytes(tiny_plain, level=6)),
  ]
  for tb in tiny_bodies {
    for max_scan in [1, 16, 256] {
      let doc = fdoc(
        { ..relaxed, max_html_scan_bytes: max_scan, },
        grec("tiny-" + tb.0, "https://enc.example.org/tiny", tb.1, tb.2),
      )
      assert_false(doc.text.contains("\u{FFFD}") || ctrl(doc.text))
      assert_eq(doc.char_count, doc.text.char_length())
      assert_true(doc.char_count <= max_scan)
    }
  }
  let chain_plain = u(
    "<!DOCTYPE html><html><head><title>Chain Title</title></head><body><main><p>Chained content-encoding layers with mixed case tokens and identity entries decode cleanly through the corpus pipeline.</p></main></body></html>",
  )
  let chain_body = @gzip.compress(
    @gzip.deflate_raw(@gzip.compress(chain_plain, level=6), level=6),
    level=6,
  )
  let chain_doc = fdoc(
    relaxed,
    grec(
      "chain3", "https://enc.example.org/chain3", "GZIP, identity, DEFLATE, gzip",
      chain_body,
    ),
  )
  assert_eq(chain_doc.title, Some("Chain Title"))
  let unsupported_pipe = pnew(config=relaxed)
  assert_true(
    unsupported_pipe.feed_record(
      grec("br-upper", "https://enc.example.org/br-upper", "BR", chain_plain),
    )
    is @corpus.DroppedLowQuality("unsupported content-encoding: br"),
  )
  assert_eq(unsupported_pipe.unsupported_encoding_counts().get("br"), Some(1))
  for cs in ["utf-8", "windows-1252", "latin1", "bogus", ""] {
    let ct = if cs.is_empty() {
      "text/html"
    } else {
      "text/html; charset=" + cs
    }
    match pnew(config=relaxed).feed_record(b14_rec("rand", ct, win_body)) {
      @corpus.Kept(doc) => {
        assert_eq(doc.char_count, doc.text.char_length())
        assert_false(ctrl(doc.text))
      }
      _ => ()
    }
  }
}
