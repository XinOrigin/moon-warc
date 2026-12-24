///|
test "gopher_repetition_verdict passes clean prose and rejects each repetition rule" {
  let clean = "Archival pipelines preserve raw HTTP exchanges together with cryptographic digests and canonical URLs. " +
    "Deterministic cleaning removes navigation boilerplate while retaining article structure and multilingual text. " +
    "Streaming readers keep memory bounded even when compressed members span gigabytes of crawl data."
  assert_true(@corpus.gopher_repetition_verdict(clean).passed)
  assert_eq(@corpus.gopher_repetition_verdict("").reason, "empty")

  // Duplicate line fraction > 0.30
  let dup_lines = "alpha beta gamma delta\n" +
    "unique one two three\n" +
    "alpha beta gamma delta\n" +
    "unique four five six\n" +
    "alpha beta gamma delta\n" +
    "unique seven eight nine\n" +
    "alpha beta gamma delta\n" +
    "unique ten eleven twelve\n" +
    "alpha beta gamma delta\n" +
    "unique thirteen fourteen"
  let dup_line_v = @corpus.gopher_repetition_verdict(dup_lines)
  assert_false(dup_line_v.passed)
  assert_eq(dup_line_v.reason, "dup_line_frac")

  // Duplicate paragraph fraction > 0.30
  let dup_paras = "first paragraph with enough words\n\n" +
    "second paragraph with other words\n\n" +
    "third paragraph with distinct words\n\n" +
    "first paragraph with enough words\n\n" +
    "first paragraph with enough words"
  let dup_para_v = @corpus.gopher_repetition_verdict(dup_paras)
  assert_false(dup_para_v.passed)
  assert_eq(dup_para_v.reason, "dup_para_frac")

  // Duplicate paragraph character fraction > 0.20 with duplicate fraction <= 0.30
  let long_para = "long repeated paragraph content with many distinct words and enough characters to dominate the document"
  let short_para = "short text"
  let sb_para = StringBuilder()
  for i in 0..<10 {
    if i > 0 {
      sb_para.write_string("\n\n")
    }
    if i < 3 {
      sb_para.write_string(long_para)
    } else {
      sb_para.write_string(short_para + " " + i.to_string())
    }
  }
  let para_char_v = @corpus.gopher_repetition_verdict(sb_para.to_string())
  assert_false(para_char_v.passed)
  assert_eq(para_char_v.reason, "dup_para_char_frac")

  // Duplicate line character fraction > 0.20 with duplicate fraction <= 0.30
  let long_line = "a long duplicated line that contains plenty of characters to exceed the character fraction threshold"
  let sb_line = StringBuilder()
  for i in 0..<10 {
    if i > 0 {
      sb_line.write_string("\n")
    }
    if i < 2 {
      sb_line.write_string(long_line)
    } else {
      sb_line.write_string("short " + i.to_string())
    }
  }
  let line_char_v = @corpus.gopher_repetition_verdict(sb_line.to_string())
  assert_false(line_char_v.passed)
  assert_eq(line_char_v.reason, "dup_line_char_frac")

  // Top 2-gram character fraction > 0.20
  let sb_top = StringBuilder()
  for _ in 0..<30 {
    sb_top.write_string("the same ")
  }
  let top_v = @corpus.gopher_repetition_verdict(sb_top.to_string())
  assert_false(top_v.passed)
  assert_eq(top_v.reason, "top_2_gram")

  // Duplicated 5-gram character fraction > 0.15 while top 2/3/4-gram stay below threshold
  let phrase = "abcdefghijklmnopqrst uvwxyzabcdefghijklmn opqrstuvwxyzabcdefgh ijklmnopqrstuvwxyzab cdefghijklmnopqrstuv"
  let sb_dup5 = StringBuilder()
  for i in 0..<5 {
    if i > 0 {
      sb_dup5.write_string(" ")
    }
    sb_dup5.write_string(phrase)
  }
  for i in 0..<440 {
    sb_dup5.write_string(" f")
    sb_dup5.write_string(i.to_string())
  }
  let dup5_v = @corpus.gopher_repetition_verdict(sb_dup5.to_string())
  assert_false(dup5_v.passed)
  assert_eq(dup5_v.reason, "duplicated_5_n_grams")
}

///|
test "gopher_quality_verdict enforces word count, length, symbol, line, and alpha rules" {
  let clean = "Archival pipelines preserve raw HTTP exchanges together with cryptographic digests and canonical URLs. " +
    "Deterministic cleaning removes navigation boilerplate while retaining article structure and multilingual text. " +
    "Streaming readers keep memory bounded even when compressed members span gigabytes of crawl data. " +
    "Engineers validate every record against the specification before exporting clean corpora for downstream training."
  assert_true(@corpus.gopher_quality_verdict(clean).passed)

  let short_v = @corpus.gopher_quality_verdict("hello world")
  assert_false(short_v.passed)
  assert_eq(short_v.reason, "gopher_short_doc")

  let sb_long_words = StringBuilder()
  for i in 0..<60 {
    sb_long_words.write_string("extraordinary" + i.to_string() + " ")
  }
  let long_v = @corpus.gopher_quality_verdict(sb_long_words.to_string())
  assert_false(long_v.passed)
  assert_eq(long_v.reason, "gopher_above_avg_threshold")

  let sb_short_words = StringBuilder()
  for _ in 0..<60 {
    sb_short_words.write_string("ab ")
  }
  let short_word_v = @corpus.gopher_quality_verdict(sb_short_words.to_string())
  assert_false(short_word_v.passed)
  assert_eq(short_word_v.reason, "gopher_below_avg_threshold")

  let sb_hash = StringBuilder()
  for _ in 0..<60 {
    sb_hash.write_string("word ")
  }
  for _ in 0..<7 {
    sb_hash.write_string("# ")
  }
  let hash_v = @corpus.gopher_quality_verdict(sb_hash.to_string())
  assert_false(hash_v.passed)
  assert_eq(hash_v.reason, "gopher_too_many_hashes")

  let sb_ellipsis = StringBuilder()
  for _ in 0..<60 {
    sb_ellipsis.write_string("word ")
  }
  for _ in 0..<7 {
    sb_ellipsis.write_string("... ")
  }
  let ellipsis_v = @corpus.gopher_quality_verdict(sb_ellipsis.to_string())
  assert_false(ellipsis_v.passed)
  assert_eq(ellipsis_v.reason, "gopher_too_many_ellipsis")

  let sb_bullets = StringBuilder()
  for i in 0..<10 {
    if i > 0 {
      sb_bullets.write_string("\n")
    }
    sb_bullets.write_string("- bullet item with six words here")
  }
  let bullet_v = @corpus.gopher_quality_verdict(sb_bullets.to_string())
  assert_false(bullet_v.passed)
  assert_eq(bullet_v.reason, "gopher_too_many_bullets")

  let sb_end_ellipsis = StringBuilder()
  for i in 0..<10 {
    if i > 0 {
      sb_end_ellipsis.write_string("\n")
    }
    if i < 4 {
      sb_end_ellipsis.write_string("line ending with an ellipsis...")
    } else {
      sb_end_ellipsis.write_string("line ending with a period here.")
    }
  }
  let end_ellipsis_v = @corpus.gopher_quality_verdict(
    sb_end_ellipsis.to_string(),
  )
  assert_false(end_ellipsis_v.passed)
  assert_eq(end_ellipsis_v.reason, "gopher_too_many_end_ellipsis")

  let sb_alpha = StringBuilder()
  for _ in 0..<20 {
    sb_alpha.write_string("word ")
  }
  for _ in 0..<40 {
    sb_alpha.write_string("1234 ")
  }
  let alpha_v = @corpus.gopher_quality_verdict(sb_alpha.to_string())
  assert_false(alpha_v.passed)
  assert_eq(alpha_v.reason, "gopher_below_alpha_threshold")

  // Stop-word rule is opt-in and does not drop multilingual text by default.
  let no_stops = "alpha bravo charlie delta echo foxtrot golf hotel india juliet kilo lima mike november oscar papa quebec romeo sierra tango uniform victor whiskey xray yankee zulu " +
    "alpha bravo charlie delta echo foxtrot golf hotel india juliet kilo lima mike november oscar papa quebec romeo sierra tango uniform victor whiskey xray yankee zulu " +
    "alpha bravo charlie delta echo foxtrot golf hotel india juliet kilo lima mike november oscar papa quebec romeo sierra tango uniform victor whiskey xray yankee zulu"
  assert_true(@corpus.gopher_quality_verdict(no_stops).passed)
  let stop_v = @corpus.gopher_quality_verdict(no_stops, min_stop_words=2)
  assert_false(stop_v.passed)
  assert_eq(stop_v.reason, "gopher_enough_stop_words")

  // CJK text skips the Latin average-word-length rule.
  let zh = "开源网页归档格式与大模型语料清洗系统需要保持确定性过滤规则并支持中文文本质量评估与去重处理流程"
  let zh_text = zh + zh + zh
  assert_true(@corpus.gopher_quality_verdict(zh_text).passed)
}

///|
test "fineweb_quality_verdict enforces punctuation, short-line, duplicate, and list ratios" {
  let clean = "Archival pipelines preserve raw HTTP exchanges with cryptographic digests and canonical URLs.\n" +
    "Deterministic cleaning removes navigation boilerplate while retaining article structure and multilingual text.\n" +
    "Streaming readers keep memory bounded even when compressed members span gigabytes of crawl data.\n" +
    "Engineers validate every record against the specification before exporting clean corpora for training.\n" +
    "The resulting JSONL documents carry stable identifiers, language tags, and quality telemetry."
  assert_true(@corpus.fineweb_quality_verdict(clean).passed)
  assert_eq(@corpus.fineweb_quality_verdict("").reason, "empty")

  let no_punct = "line without terminal punctuation\n" +
    "another line without terminal punctuation\n" +
    "third line without terminal punctuation\n" +
    "fourth line without terminal punctuation"
  let punct_v = @corpus.fineweb_quality_verdict(no_punct)
  assert_false(punct_v.passed)
  assert_eq(punct_v.reason, "line_punct_ratio")

  let short_lines = "Short line one.\nShort line two.\nShort line three.\nShort line four.\nShort line five."
  let short_v = @corpus.fineweb_quality_verdict(short_lines)
  assert_false(short_v.passed)
  assert_eq(short_v.reason, "short_line_ratio")

  let dup_line = "This is a sufficiently long line that ends with a period.\n" +
    "Another distinct long line that also ends with a period.\n" +
    "This is a sufficiently long line that ends with a period.\n" +
    "Third distinct long line that also ends with a period.\n" +
    "Fourth distinct long line that also ends with a period."
  let dup_v = @corpus.fineweb_quality_verdict(dup_line)
  assert_false(dup_v.passed)
  assert_eq(dup_v.reason, "char_dup_ratio")

  let sb_list = StringBuilder()
  for i in 0..<10 {
    if i > 0 {
      sb_list.write_string("\n")
    }
    sb_list.write_string("line")
    sb_list.write_string(i.to_string())
    sb_list.write_string(" ")
    for _ in 0..<35 {
      sb_list.write_string("x")
    }
    sb_list.write_string(".")
  }
  let list_v = @corpus.fineweb_quality_verdict(sb_list.to_string())
  assert_false(list_v.passed)
  assert_eq(list_v.reason, "list_ratio")
}

///|
test "c4_filter_text drops boilerplate lines, rejects bad documents, and keeps valid sentences" {
  let clean = "Archival pipelines preserve raw HTTP exchanges with cryptographic digests.\n" +
    "Deterministic cleaning removes navigation boilerplate from captured pages.\n" +
    "Streaming readers keep memory bounded across compressed members.\n" +
    "Engineers validate every record against the specification.\n" +
    "The resulting JSONL documents carry stable identifiers and quality telemetry."
  let clean_res = @corpus.c4_filter_text(clean)
  assert_true(clean_res.passed)
  assert_eq(clean_res.kept_lines, 5)
  assert_eq(clean_res.dropped_lines, 0)
  assert_eq(clean_res.sentence_count, 5)
  assert_eq(clean_res.text, clean)

  let mixed = "This is a complete sentence with enough words.\n" +
    "no terminal punctuation here\n" +
    "Too short.\n" +
    "Another complete sentence with enough words.\n" +
    "This line mentions JavaScript in the middle.\n" +
    "Please read our privacy policy carefully before continuing.\n" +
    "Third complete sentence with enough words.\n" +
    "Fourth complete sentence with enough words.\n" +
    "Fifth complete sentence with enough words."
  let mixed_res = @corpus.c4_filter_text(mixed)
  assert_true(mixed_res.passed)
  assert_eq(mixed_res.kept_lines, 5)
  assert_eq(mixed_res.dropped_lines, 4)
  assert_false(mixed_res.text.contains("no terminal punctuation"))
  assert_false(mixed_res.text.contains("Too short"))
  assert_false(mixed_res.text.contains("JavaScript"))
  assert_false(mixed_res.text.contains("privacy policy"))

  let lorem = @corpus.c4_filter_text(
    "Lorem ipsum dolor sit amet consectetur adipiscing elit.\n" +
    "Second complete sentence with enough words.\n" +
    "Third complete sentence with enough words.\n" +
    "Fourth complete sentence with enough words.\n" +
    "Fifth complete sentence with enough words.",
  )
  assert_false(lorem.passed)
  assert_eq(lorem.reason, "lorem_ipsum")

  let brace = @corpus.c4_filter_text(
    "This line contains a { curly bracket and enough words.\n" +
    "Second complete sentence with enough words.\n" +
    "Third complete sentence with enough words.\n" +
    "Fourth complete sentence with enough words.\n" +
    "Fifth complete sentence with enough words.",
  )
  assert_false(brace.passed)
  assert_eq(brace.reason, "curly_bracket")

  let few = @corpus.c4_filter_text(
    "Only one complete sentence here.\nOnly two complete sentences here.",
  )
  assert_false(few.passed)
  assert_eq(few.reason, "too_few_sentences")

  let cited = @corpus.c4_filter_text(
    "This is a fact [12] with citation [edit] and [citation needed] here.\n" +
    "Second complete sentence with enough words.\n" +
    "Third complete sentence with enough words.\n" +
    "Fourth complete sentence with enough words.\n" +
    "Fifth complete sentence with enough words.",
  )
  assert_true(cited.passed)
  assert_false(cited.text.contains("[12]"))
  assert_false(cited.text.contains("[edit]"))
  assert_false(cited.text.contains("[citation needed]"))

  let ellipsis = @corpus.c4_filter_text(
    "This line ends with an ellipsis...\n" +
    "Second complete sentence with enough words.\n" +
    "Third complete sentence with enough words.\n" +
    "Fourth complete sentence with enough words.\n" +
    "Fifth complete sentence with enough words.\n" +
    "Sixth complete sentence with enough words.",
  )
  assert_true(ellipsis.passed)
  assert_eq(ellipsis.dropped_lines, 1)
  assert_false(ellipsis.text.contains("ellipsis..."))

  let zh = "这是一个完整的中文句子，包含足够多的词语用于测试。\n" +
    "这是第二个完整的中文句子，同样包含足够多的词语。\n" +
    "这是第三个完整的中文句子，用于验证中文标点处理。\n" +
    "这是第四个完整的中文句子，确保过滤逻辑正确运行。\n" +
    "这是第五个完整的中文句子，覆盖多语言语料场景。"
  let zh_res = @corpus.c4_filter_text(zh)
  assert_true(zh_res.passed)
  assert_eq(zh_res.kept_lines, 5)
  assert_eq(zh_res.sentence_count, 5)
}

///|
test "apply_quality_profile composes filters and rewrites C4 text deterministically" {
  let text = "Archival pipelines preserve raw HTTP exchanges with cryptographic digests.\n" +
    "Deterministic cleaning removes navigation boilerplate from captured pages.\n" +
    "Streaming readers keep memory bounded across compressed members.\n" +
    "Engineers validate every record against the specification.\n" +
    "The resulting JSONL documents carry stable identifiers and quality telemetry."
  let basic = @corpus.apply_quality_profile(text, @corpus.Basic)
  assert_true(basic.passed)
  assert_eq(basic.text, text)

  let short = @corpus.apply_quality_profile("short text", @corpus.Gopher)
  assert_false(short.passed)
  assert_eq(short.reason, "gopher_quality: gopher_short_doc")

  let c4_in = "This is a complete sentence with enough words.\n" +
    "no terminal punctuation here\n" +
    "Second complete sentence with enough words.\n" +
    "Third complete sentence with enough words.\n" +
    "Fourth complete sentence with enough words.\n" +
    "Fifth complete sentence with enough words."
  let c4 = @corpus.apply_quality_profile(c4_in, @corpus.C4)
  assert_true(c4.passed)
  assert_false(c4.text.contains("no terminal punctuation"))
  assert_true(c4.text.contains("This is a complete sentence"))

  let repeated = "alpha beta gamma delta\n" +
    "alpha beta gamma delta\n" +
    "alpha beta gamma delta\n" +
    "alpha beta gamma delta\n" +
    "unique one two three"
  let fw = @corpus.apply_quality_profile(repeated, @corpus.FineWeb)
  assert_false(fw.passed)
  assert_eq(fw.reason, "gopher_repetition: dup_line_frac")

  let strict_in = "Archival pipelines preserve raw HTTP exchanges with cryptographic digests.\n" +
    "no terminal punctuation here\n" +
    "Deterministic cleaning removes navigation boilerplate from captured pages.\n" +
    "Streaming readers keep memory bounded across compressed members.\n" +
    "Engineers validate every record against the specification.\n" +
    "The resulting JSONL documents carry stable identifiers and quality telemetry.\n" +
    "Additional complete sentence with enough words for the strict profile."
  let strict = @corpus.apply_quality_profile(strict_in, @corpus.Strict)
  assert_true(strict.passed)
  assert_false(strict.text.contains("no terminal punctuation"))
  assert_eq(@corpus.apply_quality_profile(strict_in, @corpus.Strict), strict)
}

///|
test "CorpusPipeline quality_profile drops low-quality records and rewrites C4 text" {
  let base = @corpus.CorpusConfig::default()
  let article_html = "<html><head><title>Quality Profile Article</title></head><body>" +
    "<p>Archival pipelines preserve raw HTTP exchanges together with cryptographic digests and canonical URLs for durable replay.</p>" +
    "<p>Deterministic cleaning removes navigation boilerplate while retaining article structure and multilingual text across captures.</p>" +
    "<p>Streaming readers keep memory bounded even when compressed members span gigabytes of crawl data during long archival jobs.</p>" +
    "<p>Engineers validate every record against the specification before exporting clean corpora for downstream model training.</p>" +
    "</body></html>"
  let article_rec = @codec.build_response(
    record_id="<urn:uuid:profile-article>",
    date="2026-12-01T11:00:00Z",
    target_uri="https://profile.example.org/article",
    @utf8.encode(
      "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\n\r\n" +
      article_html,
    ),
  )
  let gopher_cfg : @corpus.CorpusConfig = {
    ..base,
    quality_profile: @corpus.Gopher,
  }
  let gopher_pipe = @corpus.CorpusPipeline::new(config=gopher_cfg)
  match gopher_pipe.feed_record(article_rec) {
    @corpus.Kept(doc) => {
      assert_eq(doc.title, Some("Quality Profile Article"))
      assert_true(doc.text.contains("Archival pipelines preserve"))
    }
    other =>
      fail(
        "expected Gopher profile to keep article, got \{Debug::to_repr(other).to_string()}",
      )
  }

  let repeated_html = "<html><head><title>Repeated Lines</title></head><body>" +
    "<p>Subscribe to our newsletter for daily alerts and promotions right now.</p>" +
    "<p>Subscribe to our newsletter for daily alerts and promotions right now.</p>" +
    "<p>Subscribe to our newsletter for daily alerts and promotions right now.</p>" +
    "<p>Subscribe to our newsletter for daily alerts and promotions right now.</p>" +
    "<p>Unique closing paragraph with different words and enough length.</p>" +
    "</body></html>"
  let repeated_rec = @codec.build_response(
    record_id="<urn:uuid:profile-repeated>",
    date="2026-12-01T11:01:00Z",
    target_uri="https://profile.example.org/repeated",
    @utf8.encode(
      "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\n\r\n" +
      repeated_html,
    ),
  )
  let fw_cfg : @corpus.CorpusConfig = {
    ..base,
    quality_profile: @corpus.FineWeb,
  }
  let fw_pipe = @corpus.CorpusPipeline::new(config=fw_cfg)
  match fw_pipe.feed_record(repeated_rec) {
    @corpus.DroppedLowQuality(reason) =>
      assert_true(reason.has_prefix("gopher_repetition:"))
    other =>
      fail(
        "expected FineWeb profile to drop repeated lines, got \{Debug::to_repr(other).to_string()}",
      )
  }
  assert_eq(fw_pipe.stats().dropped_low_quality, 1)

  let c4_html = "<html><head><title>C4 Rewrite</title></head><body>" +
    "<p>Archival pipelines preserve raw HTTP exchanges with cryptographic digests and canonical URLs.</p>" +
    "<p>no terminal punctuation line here</p>" +
    "<p>Deterministic cleaning removes navigation boilerplate from captured pages.</p>" +
    "<p>Streaming readers keep memory bounded across compressed members.</p>" +
    "<p>Engineers validate every record against the specification.</p>" +
    "<p>The resulting JSONL documents carry stable identifiers and quality telemetry.</p>" +
    "</body></html>"
  let c4_rec = @codec.build_response(
    record_id="<urn:uuid:profile-c4>",
    date="2026-12-01T11:02:00Z",
    target_uri="https://profile.example.org/c4",
    @utf8.encode(
      "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\n\r\n" +
      c4_html,
    ),
  )
  let c4_cfg : @corpus.CorpusConfig = { ..base, quality_profile: @corpus.C4, }
  let c4_pipe = @corpus.CorpusPipeline::new(config=c4_cfg)
  match c4_pipe.feed_record(c4_rec) {
    @corpus.Kept(doc) => {
      assert_false(doc.text.contains("no terminal punctuation"))
      assert_true(doc.text.contains("Archival pipelines preserve"))
      assert_eq(doc.char_count, doc.text.char_length())
    }
    other =>
      fail(
        "expected C4 profile to keep rewritten article, got \{Debug::to_repr(other).to_string()}",
      )
  }
}
