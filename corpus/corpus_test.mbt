///|
test "decode_html_entities handles named, decimal, hex, emoji, and invalid surrogate references" {
  let raw = "A &amp; B &lt; C &gt; &quot;D&quot; &apos;E&apos; F&nbsp;G &mdash; &ndash; &hellip; &copy; &reg; &trade; &lsquo;q&rsquo; &ldquo;Q&rdquo; &bull; &middot;"
  let decoded = @corpus.decode_html_entities(raw)
  assert_eq(
    decoded, "A & B < C > \"D\" 'E' F G \u{2014} \u{2013} \u{2026} \u{00A9} \u{00AE} \u{2122} \u{2018}q\u{2019} \u{201C}Q\u{201D} \u{2022} \u{00B7}",
  )

  // Decimal + hex + non-BMP emoji + existing surrogate pair preservation
  let numeric = "Rocket &#x1F680; / &#X1f680; / &#65; / &#39; / \u{1F680} &amp; 中文"
  assert_eq(
    @corpus.decode_html_entities(numeric),
    "Rocket \u{1F680} / \u{1F680} / A / ' / \u{1F680} & 中文",
  )

  // Invalid surrogates, NUL, out-of-range, malformed, and unknown entities remain literal
  let edge = "Surrogate &#xD800; &#xDFFF; Nul &#0; Big &#x110000; Unknown &nope; Bare & end"
  assert_eq(@corpus.decode_html_entities(edge), edge)
}

///|
test "extract_html_text strips boilerplate, handles quoted attributes, and guards title parsing" {
  let html = "<!DOCTYPE html><?xml version=\"1.0\"?>" +
    "<!-- <title>Comment Title</title> -->" +
    "<html><head>" +
    "<script>var x = \"<title>Script Title</title>\"; if (a < b && c > d) { var s = '</div>'; }</script>" +
    "<style>.hidden { content: '<title>Style Title</title>'; }</style>" +
    "<noscript><title>NoScript Title</title>Enable JS</noscript>" +
    "<template><title>Template Title</title>Hidden template</template>" +
    "<svg><title>SVG Icon Title</title><path d=\"M0 0\"/></svg>" +
    "<title-bar>Custom Element Not Title</title-bar>" +
    "<title/>" +
    "<title>Real &amp; Clean &mdash; Page Title</title>" +
    "</head><body>" +
    "<header><nav><a href=\"/\">Nav Link</a></nav></header>" +
    "<main>" +
    "<p>First paragraph with <a href=\"https://example.org\" title=\"a > b\">quoted &gt; link</a> and <![CDATA[raw <cdata> text]]>.</p>" +
    "<p>   &nbsp;   </p>" +
    "<p>Second paragraph with <a href=\"/more\">another link</a> &hellip;</p>" +
    "</main>" +
    "<aside>Sidebar Ad</aside>" +
    "<footer>Footer boilerplate</footer>" +
    "</body></html>"

  let res = @corpus.extract_html_text(@utf8.encode(html))
  assert_eq(res.title, Some("Real & Clean \u{2014} Page Title"))
  assert_eq(
    @corpus.extract_html_title(@utf8.encode(html)),
    Some("Real & Clean \u{2014} Page Title"),
  )
  assert_eq(res.link_count, 2)
  assert_eq(res.paragraph_count, 2)
  assert_true(
    res.text.contains(
      "First paragraph with quoted > link and raw <cdata> text.",
    ),
  )
  assert_true(res.text.contains("Second paragraph with another link \u{2026}"))
  assert_false(res.text.contains("Nav Link"))
  assert_false(res.text.contains("Sidebar Ad"))
  assert_false(res.text.contains("Footer boilerplate"))
  assert_false(res.text.contains("Script Title"))
  assert_false(res.text.contains("Enable JS"))
  assert_false(res.text.contains("Hidden template"))
  assert_false(res.text.contains("SVG Icon Title"))
  assert_true(res.text_length > 50)

  // max_scan_bytes bounds scanned input cleanly
  let tiny = @corpus.extract_html_text(
    @utf8.encode("<p>Hello world from MoonBit</p>"),
    max_scan_bytes=12,
  )
  assert_eq(tiny.text, "Hello wor")
}

///|
test "tokenize_shingles handles Latin words, CJK/Kana/Hangul ideographs, and unigram fallback" {
  let en_shingles = @corpus.tokenize_shingles(
    "MoonBit builds WARC tools!",
    shingle_size=3,
  )
  assert_eq(en_shingles, ["moonbit builds warc", "builds warc tools"])

  // Fewer tokens than shingle_size falls back to unigrams
  let short_shingles = @corpus.tokenize_shingles("Hello World", shingle_size=5)
  assert_eq(short_shingles, ["hello", "world"])

  // Chinese + Latin mixed tokens produce rich overlapping shingles
  let zh_shingles = @corpus.tokenize_shingles(
    "MoonBit 网页归档",
    shingle_size=3,
  )
  assert_eq(zh_shingles, ["moonbit 网 页", "网 页 归", "页 归 档"])

  // Deterministic 64-bit FNV-1a + SplitMix64 hash
  let h1 = @corpus.hash64_fnv1a("moonbit warc")
  let h2 = @corpus.hash64_fnv1a("moonbit warc")
  let h3 = @corpus.hash64_fnv1a("moonbit ward")
  assert_eq(h1, h2)
  assert_true(h1 != h3)
  assert_true(h1 != 0UL)
}

///|
test "simhash64 and 4-band SimHashIndex detect near-duplicates with zero false negatives" {
  let doc_en_a = "MoonBit compiles clean functional and imperative modules directly to compact WebAssembly, native binaries, and JavaScript for portable web archive processing. ISO 28500 WARC 1.1 captures raw HTTP exchanges with SHA-256 digests, SURT canonical URLs, and multi-member RFC 1952 Gzip compression for petabyte crawl retrieval. Building pretraining datasets requires linear HTML extraction, language detection, quality scoring, exact deduplication, and locality-sensitive near-duplicate filtering across multilingual web snapshots. Revision 2026."
  let doc_en_b = "MoonBit compiles clean functional and imperative modules directly to compact WebAssembly, native binaries, and JavaScript for portable web archive processing. ISO 28500 WARC 1.1 captures raw HTTP exchanges with SHA-256 digests, SURT canonical URLs, and multi-member RFC 1952 Gzip compression for petabyte crawl retrieval. Building pretraining datasets requires linear HTML extraction, language detection, quality scoring, exact deduplication, and locality-sensitive near-duplicate filtering across multilingual web snapshots. Revision 2027."
  let doc_en_unrelated = "Alpine botanical gardens cultivate hardy perennial flowers across rocky high-altitude limestone slopes where winter snowpack protects dormant roots until late spring sunshine melts frozen mountain streams."

  let fp_a = @corpus.simhash64(doc_en_a)
  let fp_b = @corpus.simhash64(doc_en_b)
  let fp_u = @corpus.simhash64(doc_en_unrelated)

  assert_eq(@corpus.hamming_distance64(fp_a, fp_a), 0)
  assert_true(@corpus.hamming_distance64(fp_a, fp_b) <= 3)
  assert_true(@corpus.hamming_distance64(fp_a, fp_u) > 10)
  assert_eq(@corpus.simhash_hex(fp_a).length(), 16)
  assert_eq(@corpus.simhash_hex(0x0123456789abcdefUL), "0123456789abcdef")

  // Chinese near-duplicates vs unrelated Chinese text
  let zh_core = "MoonBit 是一门面向云计算与边缘计算的现代编程语言，支持直接编译为高效紧凑的 WebAssembly、原生二进制与 JavaScript 目标代码，非常适合构建跨平台的网页归档与数据处理工具链。遵循 ISO 28500 标准的 WARC 1.1 网页归档格式完整保留了 HTTP 响应头、内容编码与加密校验摘要，配合多成员 Gzip 压缩布局与 CDXJ 索引即可实现低内存流式解析与精确字节范围定位。面向大语言模型训练的语料清洗流程需要去除脚本、样式表与导航栏噪声，自动识别文本语种并结合字符质量指标与近似去重算法，持续沉淀高价值中文知识文档。"
  let doc_zh_a = zh_core + "修订版。"
  let doc_zh_b = zh_core + "更新版。"
  let doc_zh_u = "高山植物园在寒冷的石灰岩坡地栽培耐寒多年生花卉，冬季积雪保护休眠根系直到春季阳光融化溪流。"
  let fp_za = @corpus.simhash64(doc_zh_a)
  let fp_zb = @corpus.simhash64(doc_zh_b)
  let fp_zu = @corpus.simhash64(doc_zh_u)
  assert_true(@corpus.hamming_distance64(fp_za, fp_zb) <= 3)
  assert_true(@corpus.hamming_distance64(fp_za, fp_zu) > 10)

  // 4-band pigeonhole LSH guarantees zero false negatives for max_hamming <= 3
  let idx = @corpus.SimHashIndex::new(max_hamming=3)
  assert_eq(idx.insert(fp_a), 0)
  assert_eq(idx.length(), 1)
  assert_eq(idx.find_near_duplicate(fp_b), Some(0))
  assert_eq(idx.find_near_duplicate(fp_u), None)

  // Exact bit-flip verification across 3 distinct 16-bit bands
  let base = 0x123456789abcdef0UL
  let idx2 = @corpus.SimHashIndex::new(max_hamming=3)
  assert_eq(idx2.insert(base), 0)
  let flip3 = base ^ (1UL << 2) ^ (1UL << 19) ^ (1UL << 37)
  let flip4 = flip3 ^ (1UL << 55)
  assert_eq(@corpus.hamming_distance64(base, flip3), 3)
  assert_eq(@corpus.hamming_distance64(base, flip4), 4)
  assert_eq(idx2.find_near_duplicate(flip3), Some(0))
  assert_eq(idx2.find_near_duplicate(flip4), None)

  // Linear scan fallback when max_hamming > 3
  let idx_wide = @corpus.SimHashIndex::new(max_hamming=4)
  assert_eq(idx_wide.insert(base), 0)
  assert_eq(idx_wide.find_near_duplicate(flip4), Some(0))
}

///|
test "minhash_signature and MinHashLshIndex separate near-duplicates from unrelated documents" {
  let doc_a = "MoonBit compiles clean functional and imperative modules directly to compact WebAssembly, native binaries, and JavaScript for portable web archive processing. ISO 28500 WARC 1.1 captures raw HTTP exchanges with SHA-256 digests, SURT canonical URLs, and multi-member RFC 1952 Gzip compression for petabyte crawl retrieval. Building pretraining datasets requires linear HTML extraction, language detection, quality scoring, exact deduplication, and locality-sensitive near-duplicate filtering. Edition alpha."
  let doc_b = "MoonBit compiles clean functional and imperative modules directly to compact WebAssembly, native binaries, and JavaScript for portable web archive processing. ISO 28500 WARC 1.1 captures raw HTTP exchanges with SHA-256 digests, SURT canonical URLs, and multi-member RFC 1952 Gzip compression for petabyte crawl retrieval. Building pretraining datasets requires linear HTML extraction, language detection, quality scoring, exact deduplication, and locality-sensitive near-duplicate filtering. Edition beta."
  let doc_c = "Sourdough fermentation relies on wild lactobacilli and natural yeast cultures developing aromatic organic acids inside hydrated wheat flour dough resting overnight at cool kitchen temperatures."

  let sig_a = @corpus.minhash_signature(doc_a, num_perm=64, shingle_size=5)
  let sig_b = @corpus.minhash_signature(doc_b, num_perm=64, shingle_size=5)
  let sig_c = @corpus.minhash_signature(doc_c, num_perm=64, shingle_size=5)
  let sig_empty = @corpus.minhash_signature("")

  assert_eq(sig_a.hashes.length(), 64)
  assert_eq(@corpus.minhash_jaccard(sig_a, sig_a), 1.0)
  assert_eq(@corpus.minhash_jaccard(sig_empty, sig_a), 0.0)
  assert_true(@corpus.minhash_jaccard(sig_a, sig_b) >= 0.8)
  assert_true(@corpus.minhash_jaccard(sig_a, sig_c) < 0.2)

  let lsh = @corpus.MinHashLshIndex::new(threshold=0.8, num_perm=64, bands=8)
  assert_eq(lsh.insert(sig_a), 0)
  assert_eq(lsh.length(), 1)
  assert_eq(lsh.find_near_duplicate(sig_b), Some(0))
  assert_eq(lsh.find_near_duplicate(sig_c), None)
}

///|
test "detect_script_language classifies en, zh, ja, ko, ru, ar, mixed, and unknown" {
  assert_eq(
    @corpus.detect_script_language("MoonBit WebAssembly archival pipeline"),
    "en",
  )
  assert_eq(
    @corpus.detect_script_language(
      "开源网页归档格式与大模型语料清洗系统",
    ),
    "zh",
  )
  assert_eq(
    @corpus.detect_script_language(
      "日本語のウェブアーカイブ処理システムです",
    ),
    "ja",
  )
  assert_eq(
    @corpus.detect_script_language("ひらがなとカタカナのテスト"),
    "ja",
  )
  assert_eq(
    @corpus.detect_script_language(
      "한국어 웹 아카이브 데이터 정제 파이프라인",
    ),
    "ko",
  )
  assert_eq(
    @corpus.detect_script_language(
      "Обработка веб-архивов и очистка текстов",
    ),
    "ru",
  )
  assert_eq(
    @corpus.detect_script_language(
      "معالجة أرشيف الويب وتنظيف النصوص العربية",
    ),
    "ar",
  )
  assert_eq(
    @corpus.detect_script_language("English text 中文内容 Русский"),
    "mixed",
  )
  assert_eq(@corpus.detect_script_language("123456 !@#$%^&*() ---"), "unknown")
}

///|
test "sample_corpus_warc_bytes end-to-end build_corpus and export_corpus_jsonl" {
  let warc_bytes = @corpus.sample_corpus_warc_bytes()
  let records = match @codec.parse_all(warc_bytes) {
    Ok(r) => r
    Err(_) => fail("failed to parse sample_corpus_warc_bytes")
  }
  assert_eq(records.length(), 7)

  let result = @corpus.build_corpus(records)
  assert_eq(result.stats.total_records, 7)
  assert_eq(result.stats.html_candidates, 5)
  assert_eq(result.stats.kept_documents, 2)
  assert_eq(result.stats.dropped_non_html, 1)
  assert_eq(result.stats.dropped_http_status, 1)
  assert_eq(result.stats.dropped_too_short, 0)
  assert_eq(result.stats.dropped_low_quality, 1)
  assert_eq(result.stats.dropped_language, 0)
  assert_eq(result.stats.dropped_exact_dup, 1)
  assert_eq(result.stats.dropped_near_dup, 1)
  assert_true(result.stats.total_input_bytes > 0L)
  assert_true(result.stats.total_output_chars > 300L)

  // Verify HTTP Content-Encoding: gzip decoded English doc cleanly
  let doc_en = result.documents[0]
  assert_eq(doc_en.language, "en")
  assert_eq(
    doc_en.title,
    Some("MoonBit WebAssembly & WARC Archiving Guide \u{2014} 2026"),
  )
  assert_true(doc_en.text.contains("\u{1F680}"))
  assert_true(doc_en.text.contains("\u{2014}"))
  assert_false(doc_en.text.contains("Script Trap"))
  assert_false(doc_en.text.contains("Copyright"))
  assert_eq(doc_en.content_sha256.length(), 64)
  assert_eq(doc_en.simhash.length(), 16)
  assert_true(doc_en.quality_score > 0.7)
  assert_true(doc_en.surt.has_prefix("org,example,docs)"))

  // Verify Chinese doc
  let doc_zh = result.documents[1]
  assert_eq(doc_zh.language, "zh")
  assert_eq(doc_zh.title, Some("MoonBit 开源生态与网页归档实践"))
  assert_true(doc_zh.text.contains("ISO 28500"))
  assert_false(doc_zh.text.contains("版权所有"))

  // Verify JSONL export produces valid RFC 8259 JSON lines with escape_slash=false
  let jsonl = @corpus.export_corpus_jsonl(result)
  assert_true(jsonl.has_suffix("\n"))
  let mut line_count = 0
  for line_v in jsonl.split("\n") {
    let line = line_v.to_owned()
    if line.is_empty() {
      continue
    }
    line_count = line_count + 1
    assert_false(line.contains("\\/"))
    let parsed = @json.parse(line) catch {
      _ => fail("exported corpus JSONL line is not valid JSON")
    }
    match parsed {
      Object(m) => {
        assert_true(m.contains("record_id"))
        assert_true(m.contains("url"))
        assert_true(m.contains("surt"))
        assert_true(m.contains("language"))
        assert_true(m.contains("text"))
        assert_true(m.contains("content_sha256"))
        assert_true(m.contains("simhash"))
        assert_true(m.contains("quality_score"))
      }
      _ => fail("exported corpus JSONL line must be a JSON object")
    }
  }
  assert_eq(line_count, 2)
}

///|
test "allowed_languages filter keeps only requested script languages" {
  let records = match @codec.parse_all(@corpus.sample_corpus_warc_bytes()) {
    Ok(r) => r
    Err(_) => fail("parse_all failed")
  }
  let base = @corpus.CorpusConfig::default()
  let zh_only : @corpus.CorpusConfig = {
    ..base,
    allowed_languages: Some(["zh"]),
  }
  let res = @corpus.build_corpus(records, config=zh_only)
  assert_eq(res.stats.kept_documents, 1)
  assert_eq(res.documents[0].language, "zh")
  assert_true(res.stats.dropped_language >= 2)
}

///|
test "incremental CorpusPipeline matches build_corpus with exact per-record decisions" {
  let records = match @codec.parse_all(@corpus.sample_corpus_warc_bytes()) {
    Ok(r) => r
    Err(_) => fail("parse_all failed")
  }
  let pipe = @corpus.CorpusPipeline::new()
  assert_true(pipe.feed_record(records[0]) is @corpus.DroppedNonHtml)
  assert_true(pipe.feed_record(records[1]) is @corpus.Kept(_))
  assert_true(pipe.feed_record(records[2]) is @corpus.Kept(_))
  assert_true(
    pipe.feed_record(records[3])
    is @corpus.DroppedNearDup("<urn:uuid:corpus-sample-0002>"),
  )
  assert_true(
    pipe.feed_record(records[4])
    is @corpus.DroppedExactDup("<urn:uuid:corpus-sample-0003>"),
  )
  assert_true(pipe.feed_record(records[5]) is @corpus.DroppedLowQuality(_))
  assert_true(pipe.feed_record(records[6]) is @corpus.DroppedHttpStatus(404))

  let streamed = pipe.finish()
  let batched = @corpus.build_corpus(records)
  assert_eq(streamed, batched)
  assert_eq(pipe.documents().length(), 2)
  assert_eq(pipe.stats(), batched.stats)
}

///|
test "DedupMode variants ExactOnly, SimHash, and MinHash behave as configured" {
  let records = match @codec.parse_all(@corpus.sample_corpus_warc_bytes()) {
    Ok(r) => r
    Err(_) => fail("parse_all failed")
  }
  let base = @corpus.CorpusConfig::default()

  let exact_res = @corpus.build_corpus(records, config={
    ..base,
    dedup_mode: @corpus.ExactOnly,
  })
  assert_eq(exact_res.stats.kept_documents, 3)
  assert_eq(exact_res.stats.dropped_exact_dup, 1)
  assert_eq(exact_res.stats.dropped_near_dup, 0)

  let sim_res = @corpus.build_corpus(records, config={
    ..base,
    dedup_mode: @corpus.SimHash(3),
  })
  assert_eq(sim_res.stats.kept_documents, 2)
  assert_eq(sim_res.stats.dropped_near_dup, 1)

  let min_res = @corpus.build_corpus(records, config={
    ..base,
    dedup_mode: @corpus.MinHash(0.8),
  })
  assert_eq(min_res.stats.kept_documents, 2)
  assert_eq(min_res.stats.dropped_near_dup, 1)
}

///|
test "CorpusPipeline transparently decodes HTTP deflate Content-Encoding and XHTML MIME" {
  let xhtml = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>" +
    "<html xmlns=\"http://www.w3.org/1999/xhtml\"><head><title>Deflate XHTML Doc</title></head>" +
    "<body><p>Transparent RFC 1951 deflate decoding allows archival pipelines to clean compressed XHTML web responses cleanly without losing Unicode fidelity or structural metadata.</p></body></html>"
  let deflated = @gzip.deflate_raw(@utf8.encode(xhtml), level=6)
  let raw_http = @utf8.encode(
      "HTTP/1.1 200 OK\r\nContent-Type: application/xhtml+xml; charset=utf-8\r\nContent-Encoding: deflate\r\n\r\n",
    ) +
    deflated
  let rec = @codec.build_response(
    record_id="<urn:uuid:deflate-xhtml-1>",
    date="2026-12-01T09:00:00Z",
    target_uri="https://xhtml.example.org/doc.xhtml",
    raw_http,
  )
  let pipe = @corpus.CorpusPipeline::new()
  match pipe.feed_record(rec) {
    @corpus.Kept(doc) => {
      assert_eq(doc.title, Some("Deflate XHTML Doc"))
      assert_eq(doc.language, "en")
      assert_true(doc.text.contains("Transparent RFC 1951 deflate decoding"))
    }
    _ => fail("expected deflated XHTML document to be kept")
  }
}

///|
test "quality filters reject too-short, high duplicate-line, and low unique-token pages" {
  let short_rec = @codec.build_response(
    record_id="<urn:uuid:q-short>",
    date="2026-12-01T10:00:00Z",
    target_uri="https://q.example.org/short",
    b"HTTP/1.1 200 OK\r\nContent-Type: text/html\r\n\r\n<p>Too short.</p>",
  )
  let dup_line_rec = @codec.build_response(
    record_id="<urn:uuid:q-dupline>",
    date="2026-12-01T10:01:00Z",
    target_uri="https://q.example.org/dupline",
    @utf8.encode(
      "HTTP/1.1 200 OK\r\nContent-Type: text/html\r\n\r\n" +
      "<p>Subscribe to our newsletter for daily alerts and promotions.</p>" +
      "<p>Subscribe to our newsletter for daily alerts and promotions.</p>" +
      "<p>Subscribe to our newsletter for daily alerts and promotions.</p>" +
      "<p>Subscribe to our newsletter for daily alerts and promotions.</p>",
    ),
  )
  let low_uniq_rec = @codec.build_response(
    record_id="<urn:uuid:q-lowuniq>",
    date="2026-12-01T10:02:00Z",
    target_uri="https://q.example.org/lowuniq",
    @utf8.encode(
      "HTTP/1.1 200 OK\r\nContent-Type: text/html\r\n\r\n" +
      "<p>buy now save big buy now save big buy now save big buy now save big buy now save big buy now save big buy now save big buy now save big</p>",
    ),
  )
  let pipe = @corpus.CorpusPipeline::new()
  assert_true(pipe.feed_record(short_rec) is @corpus.DroppedTooShort(_))
  assert_true(
    pipe.feed_record(dup_line_rec)
    is @corpus.DroppedLowQuality("high duplicate_line_ratio"),
  )
  assert_true(
    pipe.feed_record(low_uniq_rec)
    is @corpus.DroppedLowQuality("low unique_token_ratio"),
  )
  let stats = pipe.stats()
  assert_eq(stats.kept_documents, 0)
  assert_eq(stats.dropped_too_short, 1)
  assert_eq(stats.dropped_low_quality, 2)
}
