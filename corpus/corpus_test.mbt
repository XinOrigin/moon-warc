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
    "<title></title>" +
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
  // HTML5 implicit head closure keeps `<title-bar>` text rather than wiping on `<body>`
  assert_eq(res.paragraph_count, 3)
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

///|
fn make_html_warc_record(
  record_id : String,
  target_uri : String,
  html : String,
) -> @codec.WarcRecord {
  @codec.build_response(
    record_id~,
    date="2026-12-03T12:00:00Z",
    target_uri~,
    @utf8.encode(
      "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\n\r\n" + html,
    ),
  )
}

///|
fn hangul_to_nfd(s : String) -> String {
  let sb = StringBuilder()
  for ch in s {
    let cp = ch.to_int()
    if cp >= 0xAC00 && cp <= 0xD7A3 {
      let s_idx = cp - 0xAC00
      let l = s_idx / 588
      let v = s_idx % 588 / 28
      let t = s_idx % 28
      sb.write_char((0x1100 + l).to_char().unwrap())
      sb.write_char((0x1161 + v).to_char().unwrap())
      if t > 0 {
        sb.write_char((0x11A7 + t).to_char().unwrap())
      }
    } else {
      sb.write_char(ch)
    }
  }
  sb.to_string()
}

///|
fn test_adler32(data : Bytes) -> UInt32 {
  let mut s1 : UInt32 = 1U
  let mut s2 : UInt32 = 0U
  for i in 0..<data.length() {
    s1 = (s1 + data[i].to_uint()) % 65521U
    s2 = (s2 + s1) % 65521U
  }
  (s2 << 16) | s1
}

///|
fn build_prime_cjk_html(
  title : String,
  pool_str : String,
  line_len : Int32,
  comma : String,
  period : String,
  min_total_chars : Int32,
) -> String {
  let pool : Array[Char] = []
  for ch in pool_str {
    pool.push(ch)
  }
  let n = pool.length()
  let sb = StringBuilder()
  sb.write_string("<!DOCTYPE html><html><head><title>")
  sb.write_string(title)
  sb.write_string("</title></head><body><main>")
  let mut produced = 0
  for step in 1..<20 {
    if produced >= min_total_chars {
      break
    }
    let mut i = 0
    while i < n && produced < min_total_chars {
      sb.write_string("<p>")
      let mid = line_len / 2
      for j in 0..<line_len {
        let pos = (i + j * step) % n
        sb.write_char(pool[pos])
        if j == mid - 1 {
          sb.write_string(comma)
        }
      }
      sb.write_string(period)
      sb.write_string("</p>")
      produced = produced + line_len + 2
      i = i + line_len
    }
  }
  sb.write_string("</main></body></html>")
  sb.to_string()
}

///|
test "v0.7.1 P1-01 MinHashLshIndex dynamic banding and CorpusPipeline catch 50-word near-duplicates" {
  // Exact 50-word witness with a single mid-document word edit ("token" -> "revision")
  // whose MinHash Jaccard is 53/64 (0.8281 >= 0.80) yet misses fixed 8x8 bands and SimHash(3).
  let doc_a = "modern distributed web archive engineering systems capture immutable snapshots " +
    "across global internet domains while preserving cryptographic checksums " +
    "structured metadata canonical resource identifiers compressed payload streams " +
    "deterministic token extraction pipelines clean multilingual documents " +
    "filtering boilerplate navigation fragments before indexing high quality " +
    "corpora for reproducible scientific language model evaluation and archival retrieval"
  let doc_b = "modern distributed web archive engineering systems capture immutable snapshots " +
    "across global internet domains while preserving cryptographic checksums " +
    "structured metadata canonical resource identifiers compressed payload streams " +
    "deterministic revision extraction pipelines clean multilingual documents " +
    "filtering boilerplate navigation fragments before indexing high quality " +
    "corpora for reproducible scientific language model evaluation and archival retrieval"
  // 2-word edit (~0.6875 Jaccard) for threshold 0.6 and 3-word edit (~0.5938) for threshold 0.5
  let doc_c = "modern distributed web archive engineering systems capture immutable snapshots " +
    "across telemetry internet verification while preserving cryptographic checksums " +
    "structured metadata canonical resource identifiers compressed payload streams " +
    "deterministic token extraction pipelines clean multilingual documents " +
    "filtering boilerplate navigation fragments before indexing high quality " +
    "corpora for reproducible scientific language model evaluation and archival retrieval"
  let doc_d = "modern distributed web archive engineering systems capture immutable telemetry " +
    "across global internet domains while preserving cryptographic checksums " +
    "repositories metadata canonical verification identifiers compressed payload streams " +
    "deterministic token extraction pipelines clean multilingual documents " +
    "filtering boilerplate navigation fragments before indexing high quality " +
    "corpora for reproducible scientific language model evaluation and archival retrieval"

  let sig_a = @corpus.minhash_signature(doc_a, num_perm=64, shingle_size=5)
  let sig_b = @corpus.minhash_signature(doc_b, num_perm=64, shingle_size=5)
  let sig_c = @corpus.minhash_signature(doc_c, num_perm=64, shingle_size=5)
  let sig_d = @corpus.minhash_signature(doc_d, num_perm=64, shingle_size=5)
  assert_true(@corpus.minhash_jaccard(sig_a, sig_b) >= 0.8)
  assert_true(@corpus.minhash_jaccard(sig_a, sig_c) >= 0.6)
  assert_true(@corpus.minhash_jaccard(sig_a, sig_d) >= 0.5)

  // Dynamic auto-tuned MinHashLshIndex (default bands=0) catches doc_b directly
  let lsh80 = @corpus.MinHashLshIndex::new(threshold=0.8)
  assert_eq(lsh80.insert(sig_a), 0)
  assert_eq(lsh80.find_near_duplicate(sig_b), Some(0))

  let rec_a = make_html_warc_record(
    "<urn:uuid:p1-01-a>",
    "https://p101.example.org/a",
    "<main><p>" + doc_a + "</p></main>",
  )
  let rec_b = make_html_warc_record(
    "<urn:uuid:p1-01-b>",
    "https://p101.example.org/b",
    "<main><p>" + doc_b + "</p></main>",
  )
  let rec_c = make_html_warc_record(
    "<urn:uuid:p1-01-c>",
    "https://p101.example.org/c",
    "<main><p>" + doc_c + "</p></main>",
  )
  let rec_d = make_html_warc_record(
    "<urn:uuid:p1-01-d>",
    "https://p101.example.org/d",
    "<main><p>" + doc_d + "</p></main>",
  )

  let base = @corpus.CorpusConfig::default()

  let pipe_m80 = @corpus.CorpusPipeline::new(config={
    ..base,
    dedup_mode: @corpus.MinHash(0.8),
  })
  assert_true(pipe_m80.feed_record(rec_a) is @corpus.Kept(_))
  assert_true(
    pipe_m80.feed_record(rec_b) is @corpus.DroppedNearDup("<urn:uuid:p1-01-a>"),
  )

  let pipe_m60 = @corpus.CorpusPipeline::new(config={
    ..base,
    dedup_mode: @corpus.MinHash(0.6),
  })
  assert_true(pipe_m60.feed_record(rec_a) is @corpus.Kept(_))
  assert_true(
    pipe_m60.feed_record(rec_b) is @corpus.DroppedNearDup("<urn:uuid:p1-01-a>"),
  )
  assert_true(
    pipe_m60.feed_record(rec_c) is @corpus.DroppedNearDup("<urn:uuid:p1-01-a>"),
  )

  let pipe_m50 = @corpus.CorpusPipeline::new(config={
    ..base,
    dedup_mode: @corpus.MinHash(0.5),
  })
  assert_true(pipe_m50.feed_record(rec_a) is @corpus.Kept(_))
  assert_true(
    pipe_m50.feed_record(rec_b) is @corpus.DroppedNearDup("<urn:uuid:p1-01-a>"),
  )
  assert_true(
    pipe_m50.feed_record(rec_d) is @corpus.DroppedNearDup("<urn:uuid:p1-01-a>"),
  )

  let pipe_hybrid = @corpus.CorpusPipeline::new(config={
    ..base,
    dedup_mode: @corpus.Hybrid(3, 0.8),
  })
  assert_true(pipe_hybrid.feed_record(rec_a) is @corpus.Kept(_))
  assert_true(
    pipe_hybrid.feed_record(rec_b)
    is @corpus.DroppedNearDup("<urn:uuid:p1-01-a>"),
  )
}

///|
test "v0.7.1 P1-02 unrelated Greek and Hindi texts do not collide in SimHashIndex or CorpusPipeline" {
  let doc_el = "Η επεξεργασία ψηφιακών αρχείων ιστού απαιτεί ακριβή ανάλυση κειμένου, φιλτράρισμα θορύβου, αναγνώριση γραφής και αξιόπιστη αφαίρεση διπλότυπων εγγράφων μεγάλης κλίμακας."
  let doc_hi = "डिजिटल वेब अभिलेखागार के प्रसंस्करण के लिए सटीक पाठ निष्कर्षण, गुणवत्ता मूल्यांकन, भाषा पहचान और बड़े पैमाने पर लगभग समान दस्तावेजों की कुशल छंटाई अत्यंत आवश्यक होती है।"

  assert_eq(@corpus.simhash64_opt("!!! --- ***"), None)
  let fp_el = match @corpus.simhash64_opt(doc_el) {
    Some(fp) => fp
    None => fail("expected non-empty SimHash for Greek text")
  }
  let fp_hi = match @corpus.simhash64_opt(doc_hi) {
    Some(fp) => fp
    None => fail("expected non-empty SimHash for Hindi text")
  }
  assert_true(@corpus.hamming_distance64(fp_el, fp_hi) > 10)

  let idx = @corpus.SimHashIndex::new(max_hamming=3)
  assert_eq(idx.insert_opt(None), 0)
  assert_eq(idx.find_near_duplicate_opt(None), None)
  assert_eq(idx.insert_opt(Some(fp_el)), 1)
  assert_eq(idx.find_near_duplicate_opt(Some(fp_hi)), None)
  assert_eq(idx.insert_opt(Some(fp_hi)), 2)
  assert_eq(idx.find_near_duplicate_opt(Some(fp_el)), Some(1))
  assert_eq(idx.find_near_duplicate_opt(Some(fp_hi)), Some(2))
  assert_eq(idx.length(), 3)

  // Linear-scan mode (max_hamming > 3) also safely skips None slots
  let idx_wide = @corpus.SimHashIndex::new(max_hamming=4)
  assert_eq(idx_wide.insert_opt(None), 0)
  assert_eq(idx_wide.insert_opt(Some(fp_el)), 1)
  assert_eq(idx_wide.find_near_duplicate_opt(None), None)
  assert_eq(idx_wide.find_near_duplicate_opt(Some(fp_hi)), None)
  assert_eq(idx_wide.find_near_duplicate_opt(Some(fp_el)), Some(1))

  let rec_el = make_html_warc_record(
    "<urn:uuid:p1-02-el>",
    "https://el.example.org/article",
    "<main><p>" + doc_el + "</p></main>",
  )
  let rec_hi = make_html_warc_record(
    "<urn:uuid:p1-02-hi>",
    "https://hi.example.org/article",
    "<main><p>" + doc_hi + "</p></main>",
  )
  let pipe = @corpus.CorpusPipeline::new()
  assert_true(pipe.feed_record(rec_el) is @corpus.Kept(_))
  assert_true(pipe.feed_record(rec_hi) is @corpus.Kept(_))
  assert_eq(pipe.stats().kept_documents, 2)
  assert_eq(pipe.stats().dropped_near_dup, 0)
}

///|
test "v0.7.1 P1-03 NFD Korean Hangul Jamo and Vietnamese are preserved without false drops" {
  let nfd_ko_a = hangul_to_nfd(
    "MoonBit 2026 분산 웹 아카이브 시스템은 고성능 컴파일러와 정적 타입 검증을 바탕으로 대규모 문서 정제와 언어 판별 파이프라인을 안정적으로 처리합니다.",
  )
  let nfd_ko_b = hangul_to_nfd(
    "MoonBit 2026 해양 생태계 관측 연구소는 심해 온도 변화와 해류 순환 모델을 분석하여 계절별 플랑크톤 분포와 어족 자원 회복 추세를 기록합니다.",
  )
  let mut jamo_count = 0
  for ch in nfd_ko_a {
    let cp = ch.to_int()
    if cp >= 0x1100 && cp <= 0x11FF {
      jamo_count = jamo_count + 1
    }
    assert_false(cp >= 0xAC00 && cp <= 0xD7A3)
  }
  assert_true(jamo_count > 100)

  let rec_ko_a = make_html_warc_record(
    "<urn:uuid:p1-03-ko-a>",
    "https://ko.example.org/nfd-a",
    "<main><p>" + nfd_ko_a + "</p></main>",
  )
  let rec_ko_b = make_html_warc_record(
    "<urn:uuid:p1-03-ko-b>",
    "https://ko.example.org/nfd-b",
    "<main><p>" + nfd_ko_b + "</p></main>",
  )

  let pipe = @corpus.CorpusPipeline::new()
  match pipe.feed_record(rec_ko_a) {
    @corpus.Kept(doc) => assert_eq(doc.language, "ko")
    _ => fail("expected first NFD Korean document to be kept")
  }
  match pipe.feed_record(rec_ko_b) {
    @corpus.Kept(doc) => assert_eq(doc.language, "ko")
    _ =>
      fail(
        "expected second distinct NFD Korean document not to collide on shared MoonBit 2026 tokens",
      )
  }

  // Vietnamese Latin Extended Additional (0x1E00..0x1EFF) preserved and case-folded
  assert_eq(
    @corpus.tokenize_shingles(
      "TIẾNG VIỆT Tiếng Việt 2026",
      shingle_size=1,
    ),
    ["tiếng", "việt", "tiếng", "việt", "2026"],
  )
  let vi_text = "Tiếng Việt sử dụng hệ thống chữ Quốc ngữ với nhiều dấu thanh điệu phong phú và các ký tự Latinh mở rộng phục vụ xử lý ngôn ngữ tự nhiên hiện đại."
  let rec_vi = make_html_warc_record(
    "<urn:uuid:p1-03-vi>",
    "https://vi.example.org/article",
    "<main><p>" + vi_text + "</p></main>",
  )
  match pipe.feed_record(rec_vi) {
    @corpus.Kept(doc) => {
      assert_true(doc.text.contains("Tiếng Việt"))
      assert_true(doc.alpha_ratio > 0.85)
    }
    _ => fail("expected Vietnamese document to be kept")
  }
}

///|
test "v0.7.1 P1-04 clean long Japanese (>1600 chars) and Chinese (>4000 chars) articles are kept" {
  // Prime-length unique character pools guarantee low 1-char ratio (<0.15) with rich bigram diversity (>0.60)
  let ja_pool = "あいうえおかきくけこさしすせそたちつてとなにぬねのはひふへほまみむめもやゆよらりるれろわをん" +
    "アイウエオカキクケコサシスセソタチツテトナニヌネノハヒフヘホマミムメモヤユヨラリルレロワ" +
    "春夏秋冬山川海空風雲雨雪花鳥月星光影水火木金土石森草竹松梅桜菊楓鶴亀龍虎" +
    "東西南北上下左右前後内外大小長短高低新古明暗強弱軽重遠近早遅多寡広狭深浅" +
    "朝昼夕夜時分秒年週間今昔未来歴史文化科学技術言語情報記録研究設計解析評価鏡"
  let zh_pool = "天地玄黄宇宙洪荒日月盈昃辰宿列张寒来暑往秋收冬藏闰余成岁律吕调阳" +
    "云腾致雨露结为霜金生丽水玉出昆冈剑号巨阙珠称夜光果珍李柰菜重芥姜" +
    "海咸河淡鳞潜羽翔龙师火帝鸟官人皇始制文字乃服衣裳推位让国有虞陶唐" +
    "吊民伐罪周发殷汤坐朝问道垂拱平章爱育黎首臣伏戎羌遐迩一体率宾归王" +
    "鸣凤在竹白驹食场化被草木赖及万方盖此身四大五常恭惟鞠养岂敢毁伤" +
    "女慕贞洁男效才良知过必改得能莫忘罔谈彼短靡恃己长信使可覆器欲难量" +
    "墨悲丝染诗赞羔羊景行维贤克念作圣德建名立形端表正空谷传声虚堂习听" +
    "祸因恶积福缘善庆尺璧非宝寸阴是竞资父事君曰严与敬孝当竭力忠则尽命" +
    "临深履薄夙兴温清似兰斯馨如松之盛川流不息渊澄取映容止若思言辞安定" +
    "笃初诚美慎终宜令荣业所基籍甚无竟学优登仕摄职从政存以甘棠去而益咏" +
    "乐殊贵贱礼别尊卑上和下睦夫唱妇随外受傅训入奉母仪诸姑伯叔犹子比儿" +
    "孔怀兄弟同气连枝交友投分切磨箴规仁慈隐恻造次弗离节义廉退颠沛匪亏"

  let ja_html = build_prime_cjk_html(
    "長文日本語記事", ja_pool, 14, "、", "。", 1750,
  )
  let zh_html = build_prime_cjk_html(
    "长篇中文知识文章", zh_pool, 12, "，", "。", 4200,
  )
  let rec_ja = make_html_warc_record(
    "<urn:uuid:p1-04-ja>", "https://ja.example.org/long-article", ja_html,
  )
  let rec_zh = make_html_warc_record(
    "<urn:uuid:p1-04-zh>", "https://zh.example.org/long-article", zh_html,
  )

  let pipe = @corpus.CorpusPipeline::new()
  match pipe.feed_record(rec_ja) {
    @corpus.Kept(doc) => {
      assert_eq(doc.language, "ja")
      assert_true(doc.char_count > 1600)
    }
    _ => fail("expected clean >1600-char Japanese article to be kept")
  }
  match pipe.feed_record(rec_zh) {
    @corpus.Kept(doc) => {
      assert_eq(doc.language, "zh")
      assert_true(doc.char_count > 4000)
    }
    _ => fail("expected clean >4000-char Chinese article to be kept")
  }
}

///|
test "v0.7.1 P1-05 Katakana middle dot in Chinese stays zh and Arabic-Indic digits get alpha_ratio 0.0" {
  let zh_with_dot = "史蒂夫・乔布斯推动了个人计算机与移动终端工业设计的重大变革，许多中文技术传记与百科条目都会使用片假名间隔号书写外文译名，高质量语料清洗引擎必须稳定将其判定为中文语料而不是误判为日文。"
  assert_eq(@corpus.detect_script_language(zh_with_dot), "zh")
  assert_eq(
    @corpus.detect_script_language(
      "\u{0660}\u{0661}\u{0662}\u{0663}\u{0664}\u{0665}\u{0666}\u{0667}\u{0668}\u{0669}\u{060C}\u{061B}\u{061F}",
    ),
    "unknown",
  )

  let rec_zh = make_html_warc_record(
    "<urn:uuid:p1-05-zh>",
    "https://zh.example.org/jobs",
    "<main><p>" + zh_with_dot + "</p></main>",
  )
  let ar_digits_html = "<html><head><title>123456</title></head><body>" +
    "<p>\u{0660}\u{0661}\u{0662}\u{0663}\u{0664}\u{0665}\u{0666}\u{0667}\u{0668}\u{0669}\u{060C}\u{061B}\u{061F} \u{06F0}\u{06F1}\u{06F2}\u{06F3}\u{06F4}\u{06F5}\u{06F6}\u{06F7}\u{06F8}\u{06F9}\u{06D4}</p>" +
    "<p>\u{0669}\u{0668}\u{0667}\u{0666}\u{0665}\u{0664}\u{0663}\u{0662}\u{0661}\u{0660}\u{060C}\u{061B}\u{061F} \u{06F9}\u{06F8}\u{06F7}\u{06F6}\u{06F5}\u{06F4}\u{06F3}\u{06F2}\u{06F1}\u{06F0}\u{06D4}</p>" +
    "<p>\u{0661}\u{0663}\u{0665}\u{0667}\u{0669}\u{0660}\u{0662}\u{0664}\u{0666}\u{0668}\u{060C}\u{061B}\u{061F} \u{06F1}\u{06F3}\u{06F5}\u{06F7}\u{06F9}\u{06F0}\u{06F2}\u{06F4}\u{06F6}\u{06F8}\u{06D4}</p>" +
    "<p>\u{0662}\u{0664}\u{0666}\u{0668}\u{0660}\u{0661}\u{0663}\u{0665}\u{0667}\u{0669}\u{060C}\u{061B}\u{061F} \u{06F2}\u{06F4}\u{06F6}\u{06F8}\u{06F0}\u{06F1}\u{06F3}\u{06F5}\u{06F7}\u{06F9}\u{06D4}</p>" +
    "</body></html>"
  let rec_ar_digits = make_html_warc_record(
    "<urn:uuid:p1-05-ar-digits>", "https://ar.example.org/digits", ar_digits_html,
  )

  let pipe = @corpus.CorpusPipeline::new()
  match pipe.feed_record(rec_zh) {
    @corpus.Kept(doc) => assert_eq(doc.language, "zh")
    _ => fail("expected Chinese article with Katakana middle dot to be kept")
  }
  assert_true(
    pipe.feed_record(rec_ar_digits)
    is @corpus.DroppedLowQuality("low alpha_ratio"),
  )

  // Verify exact alpha_ratio == 0.0 when min_alpha_ratio gate is disabled
  let base = @corpus.CorpusConfig::default()
  let pipe_measure = @corpus.CorpusPipeline::new(config={
    ..base,
    min_alpha_ratio: 0.0,
    min_unique_token_ratio: 0.0,
  })
  match pipe_measure.feed_record(rec_ar_digits) {
    @corpus.Kept(doc) => {
      assert_eq(doc.alpha_ratio, 0.0)
      assert_eq(doc.language, "unknown")
    }
    _ => fail("expected Arabic-Indic digit measurement record to be kept")
  }
}

///|
test "v0.7.1 P1-06 P2-01 P2-02 P3-01 P3-02 P3-03 MinHashLshIndex and SimHash hardening invariants" {
  let doc = "MoonBit archival fingerprinting verifies short signatures, uneven LSH band remainders, threshold sanitization, defensive copy isolation, and balanced tie-breaking."
  let unrelated = "Botanical alpine expeditions survey subarctic lichens across crystalline granite ridges during summer solstice."

  // P1-06: short-signature symmetry (insert 32-perm, query 64-perm, and vice versa)
  let sig32 = @corpus.minhash_signature(doc, num_perm=32, shingle_size=5)
  let sig64 = @corpus.minhash_signature(doc, num_perm=64, shingle_size=5)
  let sig_u = @corpus.minhash_signature(unrelated, num_perm=64, shingle_size=5)

  let sym_a = @corpus.MinHashLshIndex::new(threshold=0.8, num_perm=64)
  assert_eq(sym_a.insert(sig32), 0)
  assert_eq(sym_a.find_near_duplicate(sig64), Some(0))

  let sym_b = @corpus.MinHashLshIndex::new(threshold=0.8, num_perm=64)
  assert_eq(sym_b.insert(sig64), 0)
  assert_eq(sym_b.find_near_duplicate(sig32), Some(0))

  // P2-01: uneven bands=10 over 64 permutations covers tail indices [58..63]
  let hashes_a : Array[UInt64] = []
  let hashes_b : Array[UInt64] = []
  for i in 0..<64 {
    hashes_a.push((1000 + i).to_uint64())
    if i >= 58 {
      hashes_b.push((1000 + i).to_uint64())
    } else {
      hashes_b.push((5000 + i).to_uint64())
    }
  }
  let tail_a : @corpus.MinHashSignature = { hashes: hashes_a, }
  let tail_b : @corpus.MinHashSignature = { hashes: hashes_b, }
  let idx_uneven = @corpus.MinHashLshIndex::new(
    threshold=0.05,
    num_perm=64,
    bands=10,
  )
  assert_eq(idx_uneven.insert(tail_a), 0)
  assert_eq(idx_uneven.find_near_duplicate(tail_b), Some(0))

  // P2-02: NaN threshold sanitizes to 0.8; threshold=0.0 skips empty stored signatures
  let nan_val = 0x7FF8000000000001L.reinterpret_as_double()
  let idx_nan = @corpus.MinHashLshIndex::new(threshold=nan_val, num_perm=64)
  assert_eq(idx_nan.insert(sig64), 0)
  assert_eq(idx_nan.find_near_duplicate(sig64), Some(0))
  assert_eq(idx_nan.find_near_duplicate(sig_u), None)

  let idx_zero = @corpus.MinHashLshIndex::new(threshold=0.0, num_perm=64)
  let empty_sig : @corpus.MinHashSignature = { hashes: [], }
  assert_eq(idx_zero.insert(empty_sig), 0)
  assert_eq(idx_zero.find_near_duplicate(sig64), None)
  assert_eq(idx_zero.insert(sig64), 1)
  assert_eq(idx_zero.find_near_duplicate(empty_sig), None)
  assert_eq(idx_zero.find_near_duplicate(sig_u), Some(1))

  // P3-03: defensive copy isolates index from caller post-insert mutation
  let mut_sig = @corpus.minhash_signature(doc, num_perm=64, shingle_size=5)
  let idx_iso = @corpus.MinHashLshIndex::new(threshold=0.8, num_perm=64)
  assert_eq(idx_iso.insert(mut_sig), 0)
  mut_sig.hashes.clear()
  assert_eq(idx_iso.find_near_duplicate(sig64), Some(0))

  // P3-01 & P3-02: short-doc full-span order sensitivity and balanced 2-shingle tie-breaking
  let fp_ab = @corpus.simhash64_opt("alpha beta", shingle_size=3)
  let fp_ba = @corpus.simhash64_opt("beta alpha", shingle_size=3)
  assert_true(fp_ab is Some(_))
  assert_true(fp_ba is Some(_))
  assert_true(fp_ab != fp_ba)
  let mut ones_sum = 0
  for i in 0..<24 {
    let sample = "alpha" +
      i.to_string() +
      " beta" +
      i.to_string() +
      " gamma" +
      i.to_string() +
      " delta" +
      i.to_string()
    ones_sum = ones_sum +
      @corpus.hamming_distance64(@corpus.simhash64(sample), 0UL)
  }
  let avg_ones = ones_sum.to_double() / 24.0
  assert_true(avg_ones > 26.0 && avg_ones < 38.0)
}

///|
test "v0.7.1 P0-03 P1-07 P1-08 HTTP content-encoding hardening, RFC 1950 zlib, and >1.2 MiB gzip prefix" {
  let clean_html = "<!DOCTYPE html><html><head><title>Encoded Archive Doc</title></head><body><main>" +
    "<p>Hardened HTTP content-encoding decoding handles stacked headers, validates RFC 1950 zlib Adler-32 trailers, rejects preset dictionaries and deep chains, and prefix-decodes large gzipped pages cleanly.</p>" +
    "</main></body></html>"
  let clean_bytes = @utf8.encode(clean_html)

  // P0-03: deep 4-layer Content-Encoding: gzip, gzip, gzip, gzip is rejected
  let gz1 = @gzip.compress(clean_bytes, level=6)
  let gz2 = @gzip.compress(gz1, level=6)
  let gz3 = @gzip.compress(gz2, level=6)
  let gz4 = @gzip.compress(gz3, level=6)
  let rec_deep = @codec.build_response(
    record_id="<urn:uuid:p0-03-deep>",
    date="2026-12-03T13:00:00Z",
    target_uri="https://enc.example.org/deep",
    @utf8.encode(
      "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Encoding: gzip, gzip, gzip, gzip\r\n\r\n",
    ) +
    gz4,
  )
  let pipe_deep = @corpus.CorpusPipeline::new()
  assert_true(pipe_deep.feed_record(rec_deep) is @corpus.DroppedLowQuality(_))

  // P1-07a: multiple Content-Encoding header lines (identity + gzip) decode properly
  let rec_multi_hdr = @codec.build_response(
    record_id="<urn:uuid:p1-07-multi>",
    date="2026-12-03T13:01:00Z",
    target_uri="https://enc.example.org/multi",
    @utf8.encode(
      "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Encoding: identity\r\nContent-Encoding: gzip\r\n\r\n",
    ) +
    gz1,
  )
  let pipe_multi = @corpus.CorpusPipeline::new()
  match pipe_multi.feed_record(rec_multi_hdr) {
    @corpus.Kept(doc) => {
      assert_eq(doc.title, Some("Encoded Archive Doc"))
      assert_true(doc.text.contains("Hardened HTTP content-encoding"))
    }
    _ =>
      fail(
        "expected response with separate identity + gzip Content-Encoding headers to be kept",
      )
  }

  // P1-07b: RFC 1950 zlib with valid Adler-32 accepted; bad Adler-32 & FDICT rejected
  let raw_deflated = @gzip.deflate_raw(clean_bytes, level=6)
  let adler = test_adler32(clean_bytes)
  let valid_trailer = Bytes::from_array([
    ((adler >> 24) & 0xffU).to_byte(),
    ((adler >> 16) & 0xffU).to_byte(),
    ((adler >> 8) & 0xffU).to_byte(),
    (adler & 0xffU).to_byte(),
  ])
  let bad_trailer = Bytes::from_array([
    ((adler >> 24) & 0xffU).to_byte(),
    ((adler >> 16) & 0xffU).to_byte(),
    ((adler >> 8) & 0xffU).to_byte(),
    ((adler & 0xffU) ^ 0x01U).to_byte(),
  ])
  let zlib_ok = Bytes::from_array([b'\x78', b'\x9c']) +
    raw_deflated +
    valid_trailer
  let zlib_bad_adler = Bytes::from_array([b'\x78', b'\x9c']) +
    raw_deflated +
    bad_trailer
  // CMF=0x78, FLG=0xBB -> (0x78*256 + 0xBB) % 31 == 0 and FDICT bit (0x20) set
  let zlib_fdict = Bytes::from_array([
      b'\x78', b'\xbb', b'\x01', b'\x02', b'\x03', b'\x04',
    ]) +
    raw_deflated +
    valid_trailer

  let deflate_hdr = @utf8.encode(
    "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Encoding: deflate\r\n\r\n",
  )
  let rec_zlib_ok = @codec.build_response(
    record_id="<urn:uuid:p1-07-zlib-ok>",
    date="2026-12-03T13:02:00Z",
    target_uri="https://enc.example.org/zlib-ok",
    deflate_hdr + zlib_ok,
  )
  let rec_zlib_bad = @codec.build_response(
    record_id="<urn:uuid:p1-07-zlib-bad>",
    date="2026-12-03T13:03:00Z",
    target_uri="https://enc.example.org/zlib-bad",
    deflate_hdr + zlib_bad_adler,
  )
  let rec_zlib_fdict = @codec.build_response(
    record_id="<urn:uuid:p1-07-zlib-fdict>",
    date="2026-12-03T13:04:00Z",
    target_uri="https://enc.example.org/zlib-fdict",
    deflate_hdr + zlib_fdict,
  )

  let pipe_zlib = @corpus.CorpusPipeline::new()
  match pipe_zlib.feed_record(rec_zlib_ok) {
    @corpus.Kept(doc) => assert_eq(doc.title, Some("Encoded Archive Doc"))
    _ => fail("expected valid RFC 1950 zlib response to be kept")
  }
  assert_true(
    pipe_zlib.feed_record(rec_zlib_bad) is @corpus.DroppedLowQuality(_),
  )
  assert_true(
    pipe_zlib.feed_record(rec_zlib_fdict) is @corpus.DroppedLowQuality(_),
  )

  // P1-08: valid >1.2 MiB gzipped HTML page prefix-decoded and kept under default config
  let big_prefix = @utf8.encode(
    "<!DOCTYPE html><html><head><title>Large Gzipped HTML Page</title></head><body><main>" +
    "<p>Streaming prefix decompression enables web archive pipelines to preserve clean editorial content from oversized gzipped HTML pages exceeding one point two megabytes under default limits.</p>" +
    "</main><!-- ",
  )
  let big_html = big_prefix +
    Bytes::make(1300000, b'a') +
    @utf8.encode(" --></body></html>")
  assert_true(big_html.length() > 1258291)
  let big_gz = @gzip.compress(big_html, level=1)
  let rec_big = @codec.build_response(
    record_id="<urn:uuid:p1-08-big-gz>",
    date="2026-12-03T13:05:00Z",
    target_uri="https://enc.example.org/large-page",
    @utf8.encode(
      "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Encoding: gzip\r\n\r\n",
    ) +
    big_gz,
  )
  let pipe_big = @corpus.CorpusPipeline::new()
  match pipe_big.feed_record(rec_big) {
    @corpus.Kept(doc) => {
      assert_eq(doc.title, Some("Large Gzipped HTML Page"))
      assert_true(doc.text.contains("Streaming prefix decompression"))
    }
    _ =>
      fail("expected >1.2 MiB gzipped HTML page to be prefix-decoded and kept")
  }
}

///|
test "v0.7.1 P1-09..P1-14 P2-06 P3-04 P3-05 HTML parser hardening and exact Int64 JSONL export" {
  // P1-09: mismatched close tags & unclosed nested skip containers
  let svg_res = @corpus.extract_html_text(
    @utf8.encode(
      "<svg></nav><title>Trap</title></svg><title>Real</title><p>Body</p>",
    ),
  )
  assert_eq(svg_res.title, Some("Real"))
  assert_eq(svg_res.text, "Body")

  let hdr_res = @corpus.extract_html_text(
    @utf8.encode("<header><nav>Menu</header><main><p>Body</p></main>"),
  )
  assert_eq(hdr_res.text, "Body")
  assert_false(hdr_res.text.contains("Menu"))

  let iframe_res = @corpus.extract_html_text(
    @utf8.encode("<iframe><nav>No frames</iframe><p>Body</p>"),
  )
  assert_eq(iframe_res.text, "Body")
  assert_false(iframe_res.text.contains("No frames"))

  // P1-10: RCDATA <title> and <textarea> do not open nested tags or skip subtrees
  let rcdata_title = @corpus.extract_html_text(
    @utf8.encode(
      "<head><title>Using <script> in HTML</title></head><body><p>Body</p></body>",
    ),
  )
  assert_eq(rcdata_title.title, Some("Using <script> in HTML"))
  assert_eq(rcdata_title.text, "Body")

  let rcdata_ta = @corpus.extract_html_text(
    @utf8.encode("<textarea><nav>x</textarea><p>Body</p>"),
  )
  assert_true(rcdata_ta.text.contains("Body"))

  // P1-11: <head> inside <template> and HTML5 omitted </head>/<body>
  let tpl_head = @corpus.extract_html_text(
    @utf8.encode("<template><head></template><p>Body</p>"),
  )
  assert_eq(tpl_head.text, "Body")

  let omitted_head = @corpus.extract_html_text(
    @utf8.encode("<html><head><title>T</title><main><p>Body</p></main></html>"),
  )
  assert_eq(omitted_head.title, Some("T"))
  assert_eq(omitted_head.text, "Body")

  // P1-12: apostrophe in unquoted attribute & slash in unquoted <script src=...>
  let unquoted_apos = @corpus.extract_html_text(
    @utf8.encode("<img alt=Bob's><p>Body</p>"),
  )
  assert_eq(unquoted_apos.text, "Body")

  let script_slash = @corpus.extract_html_text(
    @utf8.encode(
      "<script src=https://example.com/>alert(1);</script><p>Body</p>",
    ),
  )
  assert_eq(script_slash.text, "Body")
  assert_false(script_slash.text.contains("alert"))

  // P1-13: HTML5 abrupt comments <!-->, <!--->, and --!>
  let comments_res = @corpus.extract_html_text(
    @utf8.encode("<!--><p>A</p><!---><p>B</p><!-- c --!><p>C</p>"),
  )
  assert_eq(comments_res.text, "A\nB\nC")

  // P1-14: UTF-8 boundary-safe max_scan_bytes truncation emits no U+FFFD
  let trunc4 = @corpus.extract_html_text(
    @utf8.encode("<p>中文</p>"),
    max_scan_bytes=4,
  )
  assert_false(trunc4.text.contains("\u{FFFD}"))
  let trunc7 = @corpus.extract_html_text(
    @utf8.encode("<p>中文</p>"),
    max_scan_bytes=7,
  )
  assert_eq(trunc7.text, "中")
  assert_false(trunc7.text.contains("\u{FFFD}"))

  // P2-06: CDATA payload stays literal (entities are not decoded)
  let cdata_res = @corpus.extract_html_text(
    @utf8.encode("<p><![CDATA[&amp; &lt;]]></p>"),
  )
  assert_eq(cdata_res.text, "&amp; &lt;")

  // P3-04: Windows-1252 numeric entities, zero-padded numeric references, and control stripping
  assert_eq(
    @corpus.decode_html_entities("&#146; &#151; &#000000000000065;"),
    "\u{2019} \u{2014} A",
  )
  let ctrl_res = @corpus.extract_html_text(
    @utf8.encode("<p>X&#7;Y &#146; &#151; &#000000000000065;</p>"),
  )
  assert_eq(ctrl_res.text, "XY \u{2019} \u{2014} A")
  assert_false(ctrl_res.text.contains("\u{0007}"))

  // P3-05: export_corpus_jsonl preserves exact 64-bit integers above 2^53
  let big_doc : @corpus.CorpusDocument = {
    record_id: "<urn:uuid:p3-05-int64>",
    url: "https://int64.example.org/record",
    surt: "org,example,int64)/record",
    date: "2026-12-03T14:00:00Z",
    title: Some("Int64 Precision"),
    language: "en",
    text: "Exact 64-bit integer serialization prevents precision loss above two to the fifty-third.",
    char_count: 87,
    word_count: 13,
    alpha_ratio: 0.9,
    duplicate_line_ratio: 0.0,
    unique_token_ratio: 1.0,
    quality_score: 0.9,
    content_sha256: "0000000000000000000000000000000000000000000000000000000000000000",
    simhash: "0123456789abcdef",
    warc_offset: 9007199254740993L,
    warc_length: 9007199254740995L,
  }
  let big_stats : @corpus.CorpusStats = {
    total_records: 1,
    html_candidates: 1,
    kept_documents: 1,
    dropped_non_html: 0,
    dropped_http_status: 0,
    dropped_too_short: 0,
    dropped_low_quality: 0,
    dropped_language: 0,
    dropped_exact_dup: 0,
    dropped_near_dup: 0,
    total_input_bytes: 9007199254740995L,
    total_output_chars: 87L,
  }
  let jsonl = @corpus.export_corpus_jsonl({
    documents: [big_doc],
    stats: big_stats,
  })
  assert_true(jsonl.contains("9007199254740993"))
  assert_true(jsonl.contains("9007199254740995"))
  assert_false(jsonl.contains("9007199254740992"))
  assert_false(jsonl.contains("9007199254740996"))
  let trimmed = jsonl.trim().to_owned()
  let parsed = @json.parse(trimmed) catch {
    _ => fail("Int64 JSONL line must remain valid RFC 8259 JSON")
  }
  assert_true(parsed is Object(_))
}

///|
test "HTML5 self-closing void guard, >4KiB attribute, head wipe guard, BOM & Latin-1/Win1252" {
  // Non-void tags must NEVER self-close on trailing '/>'
  let non_void_html = "<html><body>" +
    "<script src='a.js'/>alert(1);</script>" +
    "<style/>.x{color:red;}</style>" +
    "<nav/>Hidden Nav</nav>" +
    "<iframe/>Hidden Frame</iframe>" +
    "<noscript/>Hidden Noscript</noscript>" +
    "<template/>Hidden Template</template>" +
    "<textarea/>TextareaText</textarea>" +
    "<p>Visible<br/>Line<img src='x.png'/>Done</p>" +
    "</body></html>"
  let non_void = @corpus.extract_html_text(@utf8.encode(non_void_html))
  assert_false(non_void.text.contains("alert(1)"))
  assert_false(non_void.text.contains(".x{color:red;}"))
  assert_false(non_void.text.contains("Hidden Nav"))
  assert_false(non_void.text.contains("Hidden Frame"))
  assert_false(non_void.text.contains("Hidden Noscript"))
  assert_false(non_void.text.contains("Hidden Template"))
  assert_true(non_void.text.contains("TextareaText"))
  assert_true(non_void.text.contains("Visible\nLineDone"))

  // <title/> must not self-close into body text
  let title_slash = @corpus.extract_html_text(
    @utf8.encode(
      "<html><head><title/>Real Title</title></head><body><p>Body</p></body></html>",
    ),
  )
  assert_eq(title_slash.title, Some("Real Title"))
  assert_eq(title_slash.text, "Body")

  // >4096-byte quoted attribute (e.g. data-state JSON with '>') must not rewind to first_gt
  let pad_sb = StringBuilder()
  for _ in 0..<250 {
    pad_sb.write_string("{\"k\":\"a > b\",\"html\":\"<p>leaked</p>\"},")
  }
  let long_json = "{\"items\":[" + pad_sb.to_string() + "{\"end\":true}]}"
  assert_true(long_json.length() > 8192)
  let attr_html = "<html><body><div id=\"app\" data-state='" +
    long_json +
    "'><p>Clean Body</p></div></body></html>"
  let attr_res = @corpus.extract_html_text(@utf8.encode(attr_html))
  assert_eq(attr_res.text, "Clean Body")
  assert_false(attr_res.text.contains("leaked"))

  // head_implicit_exit + </head> + <body> must never wipe accumulated body text
  let head_body = @corpus.extract_html_text(
    @utf8.encode(
      "<html><head><p>Early Intro</p></head><body><p>Main Body</p></body></html>",
    ),
  )
  assert_eq(head_body.text, "Early Intro\nMain Body")

  // Leading UTF-8 BOM stripped cleanly
  let bom_plain = @corpus.extract_html_text(
    @utf8.encode("\u{FEFF}Hello BOM World"),
  )
  assert_eq(bom_plain.text, "Hello BOM World")
  assert_false(bom_plain.text.contains("\u{FEFF}"))

  // Explicit Windows-1252 / ISO-8859-1 Content-Type charset fallback
  let win_body = b"<html><head><title>Caf\xe9</title></head><body><p>\x93MoonBit\x94 r\xe9sum\xe9 \x97 archival corpus extraction for European legacy documents works cleanly without replacement characters.</p></body></html>"
  let win_rec = @codec.build_response(
    record_id="<urn:uuid:win1252-1>",
    date="2026-12-07T10:00:00Z",
    target_uri="https://legacy.example.org/cafe",
    b"HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=windows-1252\r\n\r\n" +
    win_body,
  )
  let pipe = @corpus.CorpusPipeline::new()
  match pipe.feed_record(win_rec) {
    @corpus.Kept(doc) => {
      assert_eq(doc.title, Some("Café"))
      assert_true(
        doc.text.contains("\u{201C}MoonBit\u{201D} résumé \u{2014}"),
      )
      assert_false(doc.text.contains("\u{FFFD}"))
    }
    _ => fail("expected windows-1252 response to be kept")
  }
}

///|
test "streaming deflate prefix truncation, empty-stored-block bomb, chained encoding, br/zstd, and low-threshold LSH" {
  // >1.2 MiB raw deflate and RFC 1950 zlib HTML pages are prefix-decoded and kept
  let big_prefix = @utf8.encode(
    "<!DOCTYPE html><html><head><title>Large Deflate Page</title></head><body><main>" +
    "<p>Streaming deflate prefix decompression preserves clean editorial text from oversized deflated HTML documents exceeding one point two megabytes without dropping the record.</p>" +
    "</main><!-- ",
  )
  let big_html = big_prefix +
    Bytes::make(1300000, b'a') +
    @utf8.encode(" --></body></html>")
  assert_true(big_html.length() > 1258291)

  let big_raw_def = @gzip.deflate_raw(big_html, level=1)
  let rec_big_raw = @codec.build_response(
    record_id="<urn:uuid:big-deflate-raw>",
    date="2026-12-07T11:00:00Z",
    target_uri="https://enc.example.org/big-raw-deflate",
    @utf8.encode(
      "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Encoding: deflate\r\n\r\n",
    ) +
    big_raw_def,
  )

  let big_adler = test_adler32(big_html)
  let big_zlib = Bytes::from_array([b'\x78', b'\x9c']) +
    big_raw_def +
    Bytes::from_array([
      ((big_adler >> 24) & 0xffU).to_byte(),
      ((big_adler >> 16) & 0xffU).to_byte(),
      ((big_adler >> 8) & 0xffU).to_byte(),
      (big_adler & 0xffU).to_byte(),
    ])
  let rec_big_zlib = @codec.build_response(
    record_id="<urn:uuid:big-deflate-zlib>",
    date="2026-12-07T11:01:00Z",
    target_uri="https://enc.example.org/big-zlib-deflate",
    @utf8.encode(
      "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Encoding: deflate\r\n\r\n",
    ) +
    big_zlib,
  )

  let pipe_raw = @corpus.CorpusPipeline::new()
  match pipe_raw.feed_record(rec_big_raw) {
    @corpus.Kept(doc) => {
      assert_eq(doc.title, Some("Large Deflate Page"))
      assert_true(doc.text.contains("Streaming deflate prefix decompression"))
    }
    _ => fail("expected >1.2 MiB raw deflate page to be prefix-decoded")
  }

  let pipe_zlib = @corpus.CorpusPipeline::new()
  match pipe_zlib.feed_record(rec_big_zlib) {
    @corpus.Kept(doc) => {
      assert_eq(doc.title, Some("Large Deflate Page"))
      assert_true(doc.text.contains("Streaming deflate prefix decompression"))
    }
    _ => fail("expected >1.2 MiB zlib deflate page to be prefix-decoded")
  }

  // Empty-stored-block deflate bomb (>32 KiB zero-output input) is stopped
  let bomb_arr : Array[Byte] = []
  for _ in 0..<8000 {
    bomb_arr.push(b'\x00')
    bomb_arr.push(b'\x00')
    bomb_arr.push(b'\x00')
    bomb_arr.push(b'\xff')
    bomb_arr.push(b'\xff')
  }
  bomb_arr.push(b'\x01')
  bomb_arr.push(b'\x00')
  bomb_arr.push(b'\x00')
  bomb_arr.push(b'\xff')
  bomb_arr.push(b'\xff')
  let rec_bomb = @codec.build_response(
    record_id="<urn:uuid:deflate-bomb>",
    date="2026-12-07T11:02:00Z",
    target_uri="https://enc.example.org/bomb",
    @utf8.encode(
      "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Encoding: deflate\r\n\r\n",
    ) +
    Bytes::from_array(bomb_arr[:]),
  )
  assert_true(pipe_raw.feed_record(rec_bomb) is @corpus.DroppedLowQuality(_))

  // Chained Content-Encoding: inner compressed size does not eat outer scan budget
  let sb_chain = StringBuilder()
  sb_chain.write_string(
    "<!DOCTYPE html><html><head><title>Chained</title></head><body><p>",
  )
  let nouns = [
    "archive", "crawler", "dataset", "envelope", "fragment", "gateway", "harness",
    "indexer",
  ]
  let verbs = [
    "preserves", "validates", "decodes", "streams", "collects", "verifies", "inspects",
    "extracts",
  ]
  for i in 0..<40 {
    let n = nouns[i % nouns.length()]
    let v = verbs[i / nouns.length() % verbs.length()]
    sb_chain.write_string(
      "Clause" +
      i.to_string() +
      " " +
      n +
      i.to_string() +
      " " +
      v +
      " chained" +
      i.to_string() +
      " payload" +
      i.to_string() +
      " cleanly. ",
    )
  }
  sb_chain.write_string("FinalTailBudgetMarker.</p></body></html>")
  let chain_html = @utf8.encode(sb_chain.to_string())
  let gz_inner = @gzip.compress(chain_html, level=1)
  assert_true(gz_inner.length() > 32)
  let gz_outer = @gzip.compress(gz_inner, level=1)
  let rec_chain = @codec.build_response(
    record_id="<urn:uuid:chained-gzip>",
    date="2026-12-07T11:03:00Z",
    target_uri="https://enc.example.org/chained",
    @utf8.encode(
      "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Encoding: gzip, gzip\r\n\r\n",
    ) +
    gz_outer,
  )
  let base = @corpus.CorpusConfig::default()
  let tight_limit = chain_html.length() + 32
  let pipe_chain = @corpus.CorpusPipeline::new(config={
    ..base,
    max_html_scan_bytes: tight_limit,
  })
  match pipe_chain.feed_record(rec_chain) {
    @corpus.Kept(doc) => {
      assert_eq(doc.title, Some("Chained"))
      assert_true(doc.text.contains("FinalTailBudgetMarker"))
    }
    _ => fail("expected chained gzip response to keep full outer budget")
  }

  // Unsupported encodings (br, zstd) are dropped and tracked cleanly
  let rec_br = @codec.build_response(
    record_id="<urn:uuid:enc-br>",
    date="2026-12-07T11:04:00Z",
    target_uri="https://enc.example.org/br",
    b"HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Encoding: br\r\n\r\nrawbr",
  )
  let rec_zstd = @codec.build_response(
    record_id="<urn:uuid:enc-zstd>",
    date="2026-12-07T11:05:00Z",
    target_uri="https://enc.example.org/zstd",
    b"HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Encoding: zstd\r\n\r\nrawzstd",
  )
  assert_true(
    pipe_chain.feed_record(rec_br)
    is @corpus.DroppedLowQuality("unsupported content-encoding: br"),
  )
  assert_true(
    pipe_chain.feed_record(rec_zstd)
    is @corpus.DroppedLowQuality("unsupported content-encoding: zstd"),
  )
  let unsup = pipe_chain.unsupported_encoding_counts()
  assert_eq(unsup.get("br"), Some(1))
  assert_eq(unsup.get("zstd"), Some(1))

  // Low-threshold MinHashLshIndex avoids r=1 degenerate buckets and preserves recall
  let low_a : Array[UInt64] = []
  let low_b : Array[UInt64] = []
  for i in 0..<64 {
    low_a.push((100 + i).to_uint64())
    if i < 20 {
      low_b.push((100 + i).to_uint64())
    } else {
      low_b.push((9000 + i).to_uint64())
    }
  }
  let sig_low_a : @corpus.MinHashSignature = { hashes: low_a, }
  let sig_low_b : @corpus.MinHashSignature = { hashes: low_b, }
  assert_true(@corpus.minhash_jaccard(sig_low_a, sig_low_b) >= 0.3)
  let lsh_low = @corpus.MinHashLshIndex::new(threshold=0.3, num_perm=64)
  assert_eq(lsh_low.insert(sig_low_a), 0)
  assert_eq(lsh_low.find_near_duplicate(sig_low_b), Some(0))
}

///|
fn make_zlib_bytes(plain : Bytes, level~ : Int32 = 6) -> Bytes {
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
fn make_pseudo_random_ascii(len : Int32, seed : UInt32) -> Bytes {
  let mut state = seed
  let arr : Array[Byte] = []
  for _ in 0..<len {
    state = state * 1664525U + 1013904223U
    let v = (state >> 24) % 62U
    let b = if v < 26U {
      (65U + v).to_byte()
    } else if v < 52U {
      (97U + (v - 26U)).to_byte()
    } else {
      (48U + (v - 52U)).to_byte()
    }
    arr.push(b)
  }
  Bytes::from_array(arr[:])
}

///|
test "A09-P0-02 RFC 1950 zlib 16KiB-1MiB trailer offset, checksum rejection, and chained deflate/gzip" {
  // 17 KiB (17,408 B) HTML compressed to <16 KiB: step 1 prefetches Adler-32 into bit_buf
  let head17 = @utf8.encode(
    "<!DOCTYPE html><html><head><title>Zlib 17K Page</title></head><body><main>" +
    "<p>RFC 1950 zlib trailer offset accounting validates exact post-DEFLATE Adler-32 checksums across sixteen kilobyte output chunks cleanly.</p>" +
    "</main><!-- ",
  )
  let tail17 = @utf8.encode(" --></body></html>")
  let html17 = head17 +
    Bytes::make(17408 - head17.length() - tail17.length(), b'a') +
    tail17
  assert_eq(html17.length(), 17408)
  let zlib17 = make_zlib_bytes(html17, level=6)
  assert_true(zlib17.length() < 16384)

  let rec17 = @codec.build_response(
    record_id="<urn:uuid:a09-p0-02-zlib-17k>",
    date="2026-12-08T01:00:00Z",
    target_uri="https://zlib.example.org/17k",
    @utf8.encode(
      "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Encoding: deflate\r\n\r\n",
    ) +
    zlib17,
  )
  let pipe = @corpus.CorpusPipeline::new()
  match pipe.feed_record(rec17) {
    @corpus.Kept(doc) => {
      assert_eq(doc.title, Some("Zlib 17K Page"))
      assert_true(doc.text.contains("RFC 1950 zlib trailer offset accounting"))
    }
    _ => fail("expected 17 KiB RFC 1950 zlib HTML record to be kept")
  }

  // 1-bit flipped Adler-32 trailer on 17 KiB zlib payload must be rejected
  let bad_arr : Array[Byte] = []
  for idx in 0..<zlib17.length() {
    if idx == zlib17.length() - 1 {
      bad_arr.push((zlib17[idx].to_uint() ^ 1U).to_byte())
    } else {
      bad_arr.push(zlib17[idx])
    }
  }
  let rec17_bad = @codec.build_response(
    record_id="<urn:uuid:a09-p0-02-zlib-17k-bad>",
    date="2026-12-08T01:00:01Z",
    target_uri="https://zlib.example.org/17k-bad",
    @utf8.encode(
      "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Encoding: deflate\r\n\r\n",
    ) +
    Bytes::from_array(bad_arr[:]),
  )
  assert_true(
    pipe.feed_record(rec17_bad)
    is @corpus.DroppedLowQuality("deflate zlib Adler-32 checksum mismatch"),
  )

  // 64 KiB HTML with high-entropy comment so compressed payload also straddles 16 KiB input chunks
  let head64 = @utf8.encode(
    "<!DOCTYPE html><html><head><title>Zlib 64K Straddle</title></head><body><main>" +
    "<p>Sixty-four kilobyte zlib streams straddling both compressed input and uncompressed output boundaries verify Adler-32 without truncation.</p>" +
    "</main><!-- ",
  )
  let tail64 = @utf8.encode(" --></body></html>")
  let html64 = head64 +
    make_pseudo_random_ascii(
      65536 - head64.length() - tail64.length(),
      0x2468ace1U,
    ) +
    tail64
  assert_eq(html64.length(), 65536)
  let zlib64 = make_zlib_bytes(html64, level=6)
  assert_true(zlib64.length() > 16384)
  let rec64 = @codec.build_response(
    record_id="<urn:uuid:a09-p0-02-zlib-64k>",
    date="2026-12-08T01:00:02Z",
    target_uri="https://zlib.example.org/64k",
    @utf8.encode(
      "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Encoding: deflate\r\n\r\n",
    ) +
    zlib64,
  )
  match pipe.feed_record(rec64) {
    @corpus.Kept(doc) => {
      assert_eq(doc.title, Some("Zlib 64K Straddle"))
      assert_true(doc.text.contains("Sixty-four kilobyte zlib streams"))
    }
    _ =>
      fail(
        "expected 64 KiB chunk-straddling RFC 1950 zlib HTML record to be kept",
      )
  }

  // Chained Content-Encoding: deflate, gzip (17 KiB zlib inner + gzip outer)
  let gz_of_zlib17 = @gzip.compress(zlib17, level=1)
  let rec_def_gz = @codec.build_response(
    record_id="<urn:uuid:a09-p0-02-deflate-gzip>",
    date="2026-12-08T01:00:03Z",
    target_uri="https://zlib.example.org/deflate-gzip",
    @utf8.encode(
      "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Encoding: deflate, gzip\r\n\r\n",
    ) +
    gz_of_zlib17,
  )
  let pipe_chain = @corpus.CorpusPipeline::new()
  match pipe_chain.feed_record(rec_def_gz) {
    @corpus.Kept(doc) => {
      assert_eq(doc.title, Some("Zlib 17K Page"))
      assert_true(doc.text.contains("RFC 1950 zlib trailer offset accounting"))
    }
    _ => fail("expected chained deflate, gzip 17 KiB zlib response to be kept")
  }

  // Chained Content-Encoding: gzip, deflate where intermediate deflate layer (allow_truncate=false) is >16 KiB
  let gz_incomp = @gzip.compress(html64, level=1)
  assert_true(gz_incomp.length() > 16384)
  let zlib_of_gz = make_zlib_bytes(gz_incomp, level=6)
  let rec_gz_def = @codec.build_response(
    record_id="<urn:uuid:a09-p0-02-gzip-deflate>",
    date="2026-12-08T01:00:04Z",
    target_uri="https://zlib.example.org/gzip-deflate",
    @utf8.encode(
      "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Encoding: gzip, deflate\r\n\r\n",
    ) +
    zlib_of_gz,
  )
  match pipe_chain.feed_record(rec_gz_def) {
    @corpus.Kept(doc) => {
      assert_eq(doc.title, Some("Zlib 64K Straddle"))
      assert_true(doc.text.contains("Sixty-four kilobyte zlib streams"))
    }
    _ =>
      fail(
        "expected chained gzip, deflate (>16 KiB intermediate zlib) response to be kept",
      )
  }
}

///|
test "A09-P1-02 >64KiB quoted attributes, declarations, unclosed quotes, and O(N) balanced-quote EOF" {
  // 1) 70 KiB quoted attribute without '>' (e.g., inline data URI)
  let b64_sb = StringBuilder()
  for _ in 0..<70000 {
    b64_sb.write_char('A')
  }
  let big_a = b64_sb.to_string()
  let img_html = "<html><body><img src=\"data:image/png;base64," +
    big_a +
    "\"><p>Real</p></body></html>"
  let img_res = @corpus.extract_html_text(@utf8.encode(img_html))
  assert_eq(img_res.text, "Real")
  assert_false(img_res.text.contains("AAAA"))
  assert_false(img_res.text.contains("base64"))

  // 2) 70 KiB single-quoted attribute containing '>'
  let state_sb = StringBuilder()
  for _ in 0..<2500 {
    state_sb.write_string("{\"cmp\":\"a > b\",\"leak\":\"<p>No</p>\"},")
  }
  let state_str = state_sb.to_string()
  assert_true(state_str.length() > 70000)
  let state_html = "<html><body><div data-state='" +
    state_str +
    "'><p>Real</p></div></body></html>"
  let state_res = @corpus.extract_html_text(@utf8.encode(state_html))
  assert_eq(state_res.text, "Real")
  assert_false(state_res.text.contains("leak"))

  // 3) 70 KiB <!DOCTYPE ...> declaration (both without and with '>')
  let decl_html = "<!DOCTYPE html PUBLIC \"" +
    big_a +
    "\"><html><body><p>Real</p></body></html>"
  let decl_res = @corpus.extract_html_text(@utf8.encode(decl_html))
  assert_eq(decl_res.text, "Real")
  assert_false(decl_res.text.contains("AAAA"))

  let decl_gt_html = "<!DOCTYPE html PUBLIC \"a > b " +
    big_a +
    "\"><html><body><p>Real</p></body></html>"
  let decl_gt_res = @corpus.extract_html_text(@utf8.encode(decl_gt_html))
  assert_eq(decl_gt_res.text, "Real")
  assert_false(decl_gt_res.text.contains("AAAA"))

  // 4) Truly unclosed double and single quotes still recover at first '>'
  let unclosed_dq = @corpus.extract_html_text(
    @utf8.encode("<a title=\"oops><p>Real</p>"),
  )
  assert_eq(unclosed_dq.text, "Real")
  let unclosed_sq = @corpus.extract_html_text(
    @utf8.encode("<a title='oops><p>Real</p>"),
  )
  assert_eq(unclosed_sq.text, "Real")

  // 5) Adversarial balanced-quote EOF in tags and declarations runs in strict O(N) time
  let adv_tag_sb = StringBuilder()
  for _ in 0..<5000 {
    adv_tag_sb.write_string("<a x=\"> y=\"\"")
  }
  let adv_tag_res = @corpus.extract_html_text(
    @utf8.encode(adv_tag_sb.to_string()),
  )
  assert_true(adv_tag_res.text_length < 100)

  let adv_decl_sb = StringBuilder()
  for _ in 0..<5000 {
    adv_decl_sb.write_string("<!\">\"")
  }
  let adv_decl_res = @corpus.extract_html_text(
    @utf8.encode(adv_decl_sb.to_string()),
  )
  assert_true(adv_decl_res.text_length < 100)
}

///|
test "A09-P1-03 foreign <svg/>/<math/> self-closing and implicit <head> bare-text exit" {
  // 1) Self-closing <svg/> and <math/> do not swallow following body content
  let svg_sc = @corpus.extract_html_text(
    @utf8.encode("<p>Before</p><svg class=\"icon\"/><p>After</p>"),
  )
  assert_eq(svg_sc.text, "Before\nAfter")

  let math_sc = @corpus.extract_html_text(
    @utf8.encode("<p>Before</p><math/><p>After</p>"),
  )
  assert_eq(math_sc.text, "Before\nAfter")

  // Non-self-closing <svg> still skips its subtree, and unquoted trailing slash <svg id=foo/> does not self-close
  let svg_pair = @corpus.extract_html_text(
    @utf8.encode(
      "<p>Before</p><svg><title>Hidden</title><path d=\"M0 0\"/></svg><p>After</p>",
    ),
  )
  assert_eq(svg_pair.title, None)
  assert_eq(svg_pair.text, "Before\nAfter")
  assert_false(svg_pair.text.contains("Hidden"))

  let svg_unquoted = @corpus.extract_html_text(
    @utf8.encode("<svg id=foo/>HiddenInSvg</svg><p>After</p>"),
  )
  assert_eq(svg_unquoted.text, "After")
  assert_false(svg_unquoted.text.contains("HiddenInSvg"))

  // HTML non-void elements remain strictly non-self-closing
  let html_non_void = @corpus.extract_html_text(
    @utf8.encode("<script/>x</script><nav/>y</nav><p>Visible</p>"),
  )
  assert_eq(html_non_void.text, "Visible")

  // 2) Implicit <head> exit on bare text before tag
  let head_lead = @corpus.extract_html_text(
    @utf8.encode("<html><head><title>T</title>Lead text<p>Body</p></html>"),
  )
  assert_eq(head_lead.title, Some("T"))
  assert_eq(head_lead.text, "Lead text\nBody")

  // 3) Implicit <head> exit on bare text before </html>
  let head_plain = @corpus.extract_html_text(
    @utf8.encode("<html><head><title>T</title>Plain text</html>"),
  )
  assert_eq(head_plain.title, Some("T"))
  assert_eq(head_plain.text, "Plain text")

  // 4) Implicit <head> exit on trailing EOF bare text
  let head_eof = @corpus.extract_html_text(
    @utf8.encode("<html><head><title>T</title>EOF bare text"),
  )
  assert_eq(head_eof.title, Some("T"))
  assert_eq(head_eof.text, "EOF bare text")

  // 5) Implicit <head> exit on bare non-close '<' not starting a tag name
  let head_bare_lt = @corpus.extract_html_text(
    @utf8.encode("<html><head><title>T</title>< 5 items</html>"),
  )
  assert_eq(head_bare_lt.title, Some("T"))
  assert_eq(head_bare_lt.text, "< 5 items")

  // 6) Implicit <head> exit on trailing bare '<' at EOF
  let head_eof_lt = @corpus.extract_html_text(
    @utf8.encode("<html><head><title>T</title><"),
  )
  assert_eq(head_eof_lt.title, Some("T"))
  assert_eq(head_eof_lt.text, "<")

  // 7) ASCII whitespace inside <head> preserves in_head until real content or </head>
  let head_ws = @corpus.extract_html_text(
    @utf8.encode(
      "<html><head>\n  \t <meta charset=\"utf-8\">\r\n  <title>KeptTitle</title>\n</head><body><p>Body</p></body></html>",
    ),
  )
  assert_eq(head_ws.title, Some("KeptTitle"))
  assert_eq(head_ws.text, "Body")
}

///|
test "A09-P1-05 multi-member empty-gzip DoS, stored-block gzip bomb, and chained gzip budget bounds" {
  let pipe = @corpus.CorpusPipeline::new()

  // 1) 200 concatenated 20-byte empty gzip members rejected (>64 consecutive empty members)
  let empty_gz = @gzip.compress(b"", level=1)
  assert_eq(empty_gz.length(), 20)
  let many_empty_arr : Array[Byte] = []
  for _ in 0..<200 {
    for b in empty_gz {
      many_empty_arr.push(b)
    }
  }
  let rec_many_empty = @codec.build_response(
    record_id="<urn:uuid:a09-p1-05-many-empty-gz>",
    date="2026-12-08T01:10:00Z",
    target_uri="https://dos.example.org/empty-gz",
    @utf8.encode(
      "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Encoding: gzip\r\n\r\n",
    ) +
    Bytes::from_array(many_empty_arr[:]),
  )
  assert_true(
    pipe.feed_record(rec_many_empty)
    is @corpus.DroppedLowQuality(
      "gzip content-encoding contains too many empty members",
    ),
  )

  // 2) Interleaved [60 empty members + 1-byte member] x 10 (>256 total empty members) rejected
  let one_byte_gz = @gzip.compress(b"a", level=1)
  let interleaved_arr : Array[Byte] = []
  for _ in 0..<10 {
    for _ in 0..<60 {
      for b in empty_gz {
        interleaved_arr.push(b)
      }
    }
    for b in one_byte_gz {
      interleaved_arr.push(b)
    }
  }
  let rec_interleaved = @codec.build_response(
    record_id="<urn:uuid:a09-p1-05-interleaved-empty-gz>",
    date="2026-12-08T01:10:01Z",
    target_uri="https://dos.example.org/interleaved-empty-gz",
    @utf8.encode(
      "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Encoding: gzip\r\n\r\n",
    ) +
    Bytes::from_array(interleaved_arr[:]),
  )
  assert_true(
    pipe.feed_record(rec_interleaved)
    is @corpus.DroppedLowQuality(
      "gzip content-encoding contains too many empty members",
    ),
  )

  // 3) Empty-stored-block gzip bomb (8000 * 5 zero-output bytes in valid RFC 1952 wrapper)
  //    sent as Content-Encoding: gzip, gzip with small max_html_scan_bytes=4096 is stopped early
  let bomb_gz_arr : Array[Byte] = [
    b'\x1f', b'\x8b', b'\x08', b'\x00', b'\x00', b'\x00', b'\x00', b'\x00', b'\x00',
    b'\xff',
  ]
  for _ in 0..<8000 {
    bomb_gz_arr.push(b'\x00')
    bomb_gz_arr.push(b'\x00')
    bomb_gz_arr.push(b'\x00')
    bomb_gz_arr.push(b'\xff')
    bomb_gz_arr.push(b'\xff')
  }
  bomb_gz_arr.push(b'\x01')
  bomb_gz_arr.push(b'\x00')
  bomb_gz_arr.push(b'\x00')
  bomb_gz_arr.push(b'\xff')
  bomb_gz_arr.push(b'\xff')
  // CRC-32(0) = 0, ISIZE(0) = 0
  for _ in 0..<8 {
    bomb_gz_arr.push(b'\x00')
  }
  let rec_gz_bomb = @codec.build_response(
    record_id="<urn:uuid:a09-p1-05-chained-gz-bomb>",
    date="2026-12-08T01:10:02Z",
    target_uri="https://dos.example.org/chained-gz-bomb",
    @utf8.encode(
      "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Encoding: gzip, gzip\r\n\r\n",
    ) +
    Bytes::from_array(bomb_gz_arr[:]),
  )
  let base = @corpus.CorpusConfig::default()
  let pipe_small = @corpus.CorpusPipeline::new(config={
    ..base,
    max_html_scan_bytes: 4096,
  })
  assert_true(
    pipe_small.feed_record(rec_gz_bomb)
    is @corpus.DroppedLowQuality("gzip content-encoding produces no output"),
  )

  // 4) Chained Content-Encoding: gzip, gzip exact-boundary check (inner == max_scan + 65536 vs +1)
  let chain_head = @utf8.encode(
    "<!DOCTYPE html><html><head><title>Exact Chained Gzip</title></head><body><main>" +
    "<p>Chained gzip layers enforce proportional intermediate limits while validating exact boundary CRC-32 and ISIZE trailers cleanly without false rejections.</p>" +
    "</main><!-- ",
  )
  let chain_tail = @utf8.encode(" --></body></html>")
  let big_incomp_html = chain_head +
    make_pseudo_random_ascii(96000, 0x9e3779b9U) +
    chain_tail
  let gz_inner = @gzip.compress(big_incomp_html, level=1)
  assert_true(gz_inner.length() > 67000)
  let gz_outer = @gzip.compress(gz_inner, level=1)
  let rec_exact = @codec.build_response(
    record_id="<urn:uuid:a09-p1-05-chained-exact>",
    date="2026-12-08T01:10:03Z",
    target_uri="https://dos.example.org/chained-exact",
    @utf8.encode(
      "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Encoding: gzip, gzip\r\n\r\n",
    ) +
    gz_outer,
  )

  // Exact limit: inter_limit = max_scan + 65536 == gz_inner.length() -> Kept
  let exact_scan = gz_inner.length() - 65536
  let pipe_exact = @corpus.CorpusPipeline::new(config={
    ..base,
    max_html_scan_bytes: exact_scan,
  })
  match pipe_exact.feed_record(rec_exact) {
    @corpus.Kept(doc) => {
      assert_eq(doc.title, Some("Exact Chained Gzip"))
      assert_true(doc.text.contains("Chained gzip layers enforce proportional"))
    }
    _ => fail("expected exact-limit chained gzip, gzip record to be kept")
  }

  // Over limit by 1 byte: inter_limit = gz_inner.length() - 1 -> DroppedLowQuality
  let pipe_over = @corpus.CorpusPipeline::new(config={
    ..base,
    max_html_scan_bytes: exact_scan - 1,
  })
  assert_true(
    pipe_over.feed_record(rec_exact)
    is @corpus.DroppedLowQuality(
      "gzip content-encoding exceeds maximum output size",
    ),
  )
}
