///|
fn bad(v : @corpus.FilterVerdict, r : String) -> Unit raise {
  assert_eq((v.passed, v.reason), (false, r))
}

///|
fn badc(r : @corpus.C4FilterResult, s : String) -> Unit raise {
  assert_eq((r.passed, r.reason), (false, s))
}

///|
test "gopher_repetition_verdict passes clean prose and rejects each repetition rule" {
  let clean = "Archival pipelines preserve raw HTTP exchanges together with cryptographic digests and canonical URLs. Deterministic cleaning removes navigation boilerplate while retaining article structure and multilingual text. Streaming readers keep memory bounded even when compressed members span gigabytes of crawl data."
  assert_true(@corpus.gopher_repetition_verdict(clean).passed)
  assert_eq(@corpus.gopher_repetition_verdict("").reason, "empty")
  let dup_lines = "alpha beta gamma delta\nunique one two three\nalpha beta gamma delta\nunique four five six\nalpha beta gamma delta\nunique seven eight nine\nalpha beta gamma delta\nunique ten eleven twelve\nalpha beta gamma delta\nunique thirteen fourteen"
  bad(@corpus.gopher_repetition_verdict(dup_lines), "dup_line_frac")
  let phrase = "abcdefghijklmnopqrst uvwxyzabcdefghijklmn opqrstuvwxyzabcdefgh ijklmnopqrstuvwxyzab cdefghijklmnopqrstuv"
  let sb3 = StringBuilder()
  sb3.write_string((phrase + " ").repeat(4) + phrase)
  for i in 0..<440 {
    sb3.write_string(" f" + i.to_string())
  }
  bad(
    @corpus.gopher_repetition_verdict(sb3.to_string()),
    "duplicated_5_n_grams",
  )
}

///|
test "gopher_quality_verdict enforces word count, length, symbol, line, and alpha rules" {
  let clean = "Archival pipelines preserve raw HTTP exchanges together with cryptographic digests and canonical URLs. Deterministic cleaning removes navigation boilerplate while retaining article structure and multilingual text. Streaming readers keep memory bounded even when compressed members span gigabytes of crawl data. Engineers validate every record against the specification before exporting clean corpora for downstream training."
  assert_true(@corpus.gopher_quality_verdict(clean).passed)
  bad(@corpus.gopher_quality_verdict("hello world"), "gopher_short_doc")
  bad(
    @corpus.gopher_quality_verdict("ab ".repeat(60)),
    "gopher_below_avg_threshold",
  )
  bad(
    @corpus.gopher_quality_verdict("word ".repeat(60) + "# ".repeat(7)),
    "gopher_too_many_hashes",
  )
  bad(
    @corpus.gopher_quality_verdict(
      "- bullet item with six words here\n".repeat(10),
    ),
    "gopher_too_many_bullets",
  )
  bad(
    @corpus.gopher_quality_verdict("word ".repeat(20) + "1234 ".repeat(40)),
    "gopher_below_alpha_threshold",
  )
  let ns = "alpha bravo charlie delta echo foxtrot golf hotel india juliet kilo lima mike november oscar papa quebec romeo sierra tango uniform victor whiskey xray yankee zulu"
  let no_stops = (ns + " ").repeat(2) + ns
  assert_true(@corpus.gopher_quality_verdict(no_stops).passed)
  bad(
    @corpus.gopher_quality_verdict(no_stops, min_stop_words=2),
    "gopher_enough_stop_words",
  )
}

///|
test "fineweb_quality_verdict enforces punctuation, short-line, duplicate, and list ratios" {
  let clean = "Archival pipelines preserve raw HTTP exchanges with cryptographic digests and canonical URLs.\nDeterministic cleaning removes navigation boilerplate while retaining article structure and multilingual text.\nStreaming readers keep memory bounded even when compressed members span gigabytes of crawl data.\nEngineers validate every record against the specification before exporting clean corpora for training.\nThe resulting JSONL documents carry stable identifiers, language tags, and quality telemetry."
  assert_true(@corpus.fineweb_quality_verdict(clean).passed)
  assert_eq(@corpus.fineweb_quality_verdict("").reason, "empty")
  bad(
    @corpus.fineweb_quality_verdict(
      "line without terminal punctuation\nanother line without terminal punctuation\nthird line without terminal punctuation\nfourth line without terminal punctuation",
    ),
    "line_punct_ratio",
  )
  bad(
    @corpus.fineweb_quality_verdict(
      "Short line one.\nShort line two.\nShort line three.\nShort line four.\nShort line five.",
    ),
    "short_line_ratio",
  )
  let p : Array[String] = []
  for i in 0..<10 {
    p.push("line" + i.to_string() + " " + "x".repeat(35) + ".")
  }
  bad(@corpus.fineweb_quality_verdict(p.join("\n")), "list_ratio")
}

///|
test "c4_filter_text drops boilerplate lines, rejects bad documents, and keeps valid sentences" {
  let clean = "Archival pipelines preserve raw HTTP exchanges with cryptographic digests.\nDeterministic cleaning removes navigation boilerplate from captured pages.\nStreaming readers keep memory bounded across compressed members.\nEngineers validate every record against the specification.\nThe resulting JSONL documents carry stable identifiers and quality telemetry."
  let cr = @corpus.c4_filter_text(clean)
  assert_eq(
    (cr.passed, cr.kept_lines, cr.dropped_lines, cr.sentence_count, cr.text),
    (true, 5, 0, 5, clean),
  )
  let mixed = "This is a complete sentence with enough words.\nno terminal punctuation here\nToo short.\nAnother complete sentence with enough words.\nThis line mentions JavaScript in the middle.\nPlease read our privacy policy carefully before continuing.\nThird complete sentence with enough words.\nFourth complete sentence with enough words.\nFifth complete sentence with enough words."
  let mr = @corpus.c4_filter_text(mixed)
  assert_true(mr.passed && mr.kept_lines == 5 && mr.dropped_lines == 4)
  let tail = "Second complete sentence with enough words.\nThird complete sentence with enough words.\nFourth complete sentence with enough words.\nFifth complete sentence with enough words."
  badc(
    @corpus.c4_filter_text(
      "Lorem ipsum dolor sit amet consectetur adipiscing elit.\n" + tail,
    ),
    "lorem_ipsum",
  )
  badc(
    @corpus.c4_filter_text(
      "This line contains a { curly bracket and enough words.\n" + tail,
    ),
    "curly_bracket",
  )
  badc(
    @corpus.c4_filter_text(
      "Only one complete sentence here.\nOnly two complete sentences here.",
    ),
    "too_few_sentences",
  )
}

///|
test "apply_quality_profile composes filters and rewrites C4 text deterministically" {
  let c4_in = "This is a complete sentence with enough words.\nno terminal punctuation here\nSecond complete sentence with enough words.\nThird complete sentence with enough words.\nFourth complete sentence with enough words.\nFifth complete sentence with enough words."
  let c4r = @corpus.apply_quality_profile(c4_in, @corpus.C4)
  assert_true(c4r.passed && !c4r.text.contains("no terminal punctuation"))
  let repeated = "alpha beta gamma delta\nalpha beta gamma delta\nalpha beta gamma delta\nalpha beta gamma delta\nunique one two three"
  assert_eq(
    @corpus.apply_quality_profile(repeated, @corpus.FineWeb).reason,
    "gopher_repetition: dup_line_frac",
  )
}

///|
test "CorpusPipeline quality_profile drops low-quality records and rewrites C4 text" {
  let base = cfg()
  let article_html = "<html><head><title>Quality Profile Article</title></head><body><p>Archival pipelines preserve raw HTTP exchanges together with cryptographic digests and canonical URLs for durable replay.</p><p>Deterministic cleaning removes navigation boilerplate while retaining article structure and multilingual text across captures.</p><p>Streaming readers keep memory bounded even when compressed members span gigabytes of crawl data during long archival jobs.</p><p>Engineers validate every record against the specification before exporting clean corpora for downstream model training.</p></body></html>"
  match
    pnew(config={ ..base, quality_profile: @corpus.Gopher, }).feed_record(
      hrec("profile-article", "u", article_html),
    ) {
    @corpus.Kept(doc) =>
      assert_true(doc.title == Some("Quality Profile Article"))
    _ => fail("expected Gopher profile to keep article")
  }
  let repeated_html = "<html><head><title>Repeated Lines</title></head><body><p>Subscribe to our newsletter for daily alerts and promotions right now.</p><p>Subscribe to our newsletter for daily alerts and promotions right now.</p><p>Subscribe to our newsletter for daily alerts and promotions right now.</p><p>Subscribe to our newsletter for daily alerts and promotions right now.</p><p>Unique closing paragraph with different words and enough length.</p></body></html>"
  match
    pnew(config={ ..base, quality_profile: @corpus.FineWeb, }).feed_record(
      hrec("profile-repeated", "u", repeated_html),
    ) {
    @corpus.DroppedLowQuality(reason) =>
      assert_true(reason.has_prefix("gopher_repetition:"))
    _ => fail("expected FineWeb profile to drop repeated lines")
  }
  let c4_html = "<html><head><title>C4 Rewrite</title></head><body><p>Archival pipelines preserve raw HTTP exchanges with cryptographic digests and canonical URLs.</p><p>no terminal punctuation line here</p><p>Deterministic cleaning removes navigation boilerplate from captured pages.</p><p>Streaming readers keep memory bounded across compressed members.</p><p>Engineers validate every record against the specification.</p><p>The resulting JSONL documents carry stable identifiers and quality telemetry.</p></body></html>"
  match
    pnew(config={ ..base, quality_profile: @corpus.C4, }).feed_record(
      hrec("profile-c4", "u", c4_html),
    ) {
    @corpus.Kept(doc) =>
      assert_true(
        !doc.text.contains("no terminal punctuation") &&
        doc.text.contains("Archival pipelines preserve"),
      )
    _ => fail("expected C4 profile to keep rewritten article")
  }
}
