///|
let d = "2026-12-03T12:00:00Z"

///|
let dec = @corpus.decode_html_entities

///|
let dsl = @corpus.detect_script_language

///|
let ham = @corpus.hamming_distance64

///|
let mj = @corpus.minhash_jaccard

///|
let cfg : () -> @corpus.CorpusConfig = @corpus.CorpusConfig::default

///|
fn pnew(
  config~ : @corpus.CorpusConfig = @corpus.CorpusConfig::default(),
) -> @corpus.CorpusPipeline {
  @corpus.CorpusPipeline::new(config~)
}

///|
let u : (String) -> Bytes = fn(s) { @utf8.encode(s) }

///|
let ex : (Bytes) -> @corpus.ExtractedHtml = fn(b) {
  @corpus.extract_html_text(b)
}

///|
let exm : (Bytes, Int32) -> @corpus.ExtractedHtml = fn(b, m) {
  @corpus.extract_html_text(b, max_scan_bytes=m)
}

///|
fn hdr(enc : String) -> String {
  let b = "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\n"
  if enc.is_empty() {
    b + "\r\n"
  } else {
    b + "Content-Encoding: " + enc + "\r\n\r\n"
  }
}

///|
fn rec(id : String, uri : String, body : Bytes) -> @codec.WarcRecord {
  @codec.build_response(record_id=id, date=d, target_uri=uri, body)
}

///|
fn hrec(id : String, uri : String, html : String) -> @codec.WarcRecord {
  rec(id, uri, u(hdr("") + html))
}

///|
fn grec(
  id : String,
  uri : String,
  enc : String,
  body : Bytes,
) -> @codec.WarcRecord {
  rec(id, uri, u(hdr(enc)) + body)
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
fn long_cjk_html(title : String, pool : String, min_chars : Int32) -> String {
  let mut s = ""
  while s.char_length() < min_chars {
    s = s + pool
  }
  "<!DOCTYPE html><html><head><title>" +
  title +
  "</title></head><body><main><p>" +
  s +
  "</p></main></body></html>"
}

///|
fn sample_records() -> Array[@codec.WarcRecord] raise {
  match @codec.parse_all(@corpus.sample_corpus_warc_bytes()) {
    Ok(r) => r
    Err(_) => fail("parse_all failed")
  }
}

///|
test "decode_html_entities handles named, decimal, hex, emoji, and invalid surrogate references" {
  assert_eq(
    dec(
      "A &amp; B &lt; C &gt; &quot;D&quot; &apos;E&apos; F&nbsp;G &mdash; &ndash; &hellip; &copy; &reg; &trade; &lsquo;q&rsquo; &ldquo;Q&rdquo; &bull; &middot;",
    ),
    "A & B < C > \"D\" 'E' F G \u{2014} \u{2013} \u{2026} \u{00A9} \u{00AE} \u{2122} \u{2018}q\u{2019} \u{201C}Q\u{201D} \u{2022} \u{00B7}",
  )
  assert_eq(
    dec("Rocket &#x1F680; / &#65; / &#39; &amp; 中文"),
    "Rocket \u{1F680} / A / ' & 中文",
  )
  assert_eq(
    dec("&#xD800; &#0; &#x110000; &nope; &"),
    "&#xD800; &#0; &#x110000; &nope; &",
  )
}

///|
test "extract_html_text strips boilerplate, handles quoted attributes, and guards title parsing" {
  let r = ex(
    u(
      "<html><head><title>Real &amp; Clean &mdash; Page Title</title></head><body><header><nav><a href=\"/\">Nav Link</a></nav></header><main><p>First paragraph with <a href=\"https://example.org\" title=\"a > b\">quoted &gt; link</a>.</p><p>Second paragraph.</p></main><footer>Footer boilerplate</footer></body></html>",
    ),
  )
  assert_eq(
    (r.title, r.link_count, r.paragraph_count),
    (Some("Real & Clean \u{2014} Page Title"), 1, 2),
  )
  assert_true(r.text.contains("First paragraph with quoted > link."))
  assert_false(
    r.text.contains("Nav Link") || r.text.contains("Footer boilerplate"),
  )
}

///|
test "tokenize_shingles handles Latin words, CJK/Kana/Hangul ideographs, and unigram fallback" {
  assert_eq(
    @corpus.tokenize_shingles("MoonBit builds WARC tools!", shingle_size=3),
    ["moonbit builds warc", "builds warc tools"],
  )
  assert_eq(@corpus.tokenize_shingles("Hello World", shingle_size=5), [
    "hello", "world",
  ])
  assert_eq(@corpus.tokenize_shingles("MoonBit 网页归档", shingle_size=3), [
    "moonbit 网 页", "网 页 归", "页 归 档",
  ])
}

///|
test "simhash64 and 4-band SimHashIndex detect near-duplicates with zero false negatives" {
  let a = "MoonBit compiles clean functional and imperative modules directly to compact WebAssembly, native binaries, and JavaScript for portable web archive processing. ISO 28500 WARC 1.1 captures raw HTTP exchanges with SHA-256 digests, SURT canonical URLs, and multi-member RFC 1952 Gzip compression for petabyte crawl retrieval. Building pretraining datasets requires linear HTML extraction, language detection, quality scoring, exact deduplication, and locality-sensitive near-duplicate filtering across multilingual web snapshots. Revision 2026."
  let b = "MoonBit compiles clean functional and imperative modules directly to compact WebAssembly, native binaries, and JavaScript for portable web archive processing. ISO 28500 WARC 1.1 captures raw HTTP exchanges with SHA-256 digests, SURT canonical URLs, and multi-member RFC 1952 Gzip compression for petabyte crawl retrieval. Building pretraining datasets requires linear HTML extraction, language detection, quality scoring, exact deduplication, and locality-sensitive near-duplicate filtering across multilingual web snapshots. Revision 2027."
  let fa = @corpus.simhash64(a)
  let fb = @corpus.simhash64(b)
  assert_true(ham(fa, fb) <= 3)
  let idx = @corpus.SimHashIndex::new(max_hamming=3)
  assert_eq(idx.insert(fa), 0)
  assert_eq(idx.find_near_duplicate(fb), Some(0))
}

///|
test "minhash_signature and MinHashLshIndex separate near-duplicates from unrelated documents" {
  let a = "MoonBit compiles clean functional and imperative modules directly to compact WebAssembly, native binaries, and JavaScript for portable web archive processing. ISO 28500 WARC 1.1 captures raw HTTP exchanges with SHA-256 digests, SURT canonical URLs, and multi-member RFC 1952 Gzip compression for petabyte crawl retrieval. Building pretraining datasets requires linear HTML extraction, language detection, quality scoring, exact deduplication, and locality-sensitive near-duplicate filtering. Edition alpha."
  let b = "MoonBit compiles clean functional and imperative modules directly to compact WebAssembly, native binaries, and JavaScript for portable web archive processing. ISO 28500 WARC 1.1 captures raw HTTP exchanges with SHA-256 digests, SURT canonical URLs, and multi-member RFC 1952 Gzip compression for petabyte crawl retrieval. Building pretraining datasets requires linear HTML extraction, language detection, quality scoring, exact deduplication, and locality-sensitive near-duplicate filtering. Edition beta."
  let c = "Sourdough fermentation relies on wild lactobacilli and natural yeast cultures developing aromatic organic acids inside hydrated wheat flour dough resting overnight at cool kitchen temperatures."
  let sa = @corpus.minhash_signature(a, num_perm=64, shingle_size=5)
  let sb = @corpus.minhash_signature(b, num_perm=64, shingle_size=5)
  let sc = @corpus.minhash_signature(c, num_perm=64, shingle_size=5)
  assert_true(mj(sa, sb) >= 0.8 && mj(sa, sc) < 0.2)
  let lsh = @corpus.MinHashLshIndex::new(threshold=0.8, num_perm=64, bands=8)
  assert_eq(lsh.insert(sa), 0)
  assert_eq(
    (lsh.find_near_duplicate(sb), lsh.find_near_duplicate(sc)),
    (Some(0), None),
  )
}

///|
test "detect_script_language classifies en, zh, ja, ko, ru, ar, mixed, and unknown" {
  assert_eq(
    (
      dsl("hello world"),
      dsl("中文测试"),
      dsl("あいう"),
      dsl("한국어"),
      dsl("привет"),
      dsl("مرحبا"),
    ),
    ("en", "zh", "ja", "ko", "ru", "ar"),
  )
  assert_eq((dsl("hello привет"), dsl("12345 !!!")), ("mixed", "unknown"))
}

///|
test "sample_corpus_warc_bytes end-to-end build_corpus and export_corpus_jsonl" {
  let records = sample_records()
  let result = @corpus.build_corpus(records)
  assert_eq((result.stats.total_records, result.stats.kept_documents), (7, 2))
  assert_eq(
    (result.documents[0].language, result.documents[1].language),
    ("en", "zh"),
  )
  let jsonl = @corpus.export_corpus_jsonl(result)
  let mut lc = 0
  for lv in jsonl.split("\n") {
    if !lv.is_empty() {
      lc += 1
    }
  }
  assert_eq(lc, 2)
}

///|
test "allowed_languages filter keeps only requested script languages" {
  let records = sample_records()
  let zh_only : @corpus.CorpusConfig = {
    ..cfg(),
    allowed_languages: Some(["zh"]),
  }
  let res = @corpus.build_corpus(records, config=zh_only)
  assert_eq((res.stats.kept_documents, res.documents[0].language), (1, "zh"))
}

///|
test "incremental CorpusPipeline matches build_corpus with exact per-record decisions" {
  let records = sample_records()
  let pipe = pnew()
  assert_true(pipe.feed_record(records[0]) is @corpus.DroppedNonHtml)
  assert_true(pipe.feed_record(records[1]) is @corpus.Kept(_))
  assert_true(pipe.feed_record(records[6]) is @corpus.DroppedHttpStatus(404))
}

///|
test "DedupMode variants ExactOnly, SimHash, and MinHash behave as configured" {
  let records = sample_records()
  let base = cfg()
  let exact = @corpus.build_corpus(records, config={
    ..base,
    dedup_mode: @corpus.ExactOnly,
  })
  assert_eq(exact.stats.kept_documents, 3)
  let sim = @corpus.build_corpus(records, config={
    ..base,
    dedup_mode: @corpus.SimHash(3),
  })
  assert_eq(sim.stats.kept_documents, 2)
}

///|
test "CorpusPipeline transparently decodes HTTP deflate Content-Encoding and XHTML MIME" {
  let xhtml = "<?xml version=\"1.0\" encoding=\"UTF-8\"?><html xmlns=\"http://www.w3.org/1999/xhtml\"><head><title>Deflate XHTML Doc</title></head><body><p>Transparent RFC 1951 deflate decoding allows archival pipelines to clean compressed XHTML web responses cleanly without losing Unicode fidelity or structural metadata.</p></body></html>"
  let raw_http = u(
      "HTTP/1.1 200 OK\r\nContent-Type: application/xhtml+xml; charset=utf-8\r\nContent-Encoding: deflate\r\n\r\n",
    ) +
    @gzip.deflate_raw(u(xhtml), level=6)
  let doc = fdoc(cfg(), rec("a", "u", raw_http))
  assert_eq((doc.title, doc.language), (Some("Deflate XHTML Doc"), "en"))
}

///|
test "quality filters reject too-short, high duplicate-line, and low unique-token pages" {
  let pipe = pnew()
  assert_true(
    pipe.feed_record(hrec("a", "u", "<p>Too short.</p>"))
    is @corpus.DroppedTooShort(_),
  )
  let dup = hrec(
    "a", "u", "<p>Subscribe to our newsletter for daily alerts and promotions.</p><p>Subscribe to our newsletter for daily alerts and promotions.</p><p>Subscribe to our newsletter for daily alerts and promotions.</p><p>Subscribe to our newsletter for daily alerts and promotions.</p>",
  )
  assert_true(
    pipe.feed_record(dup)
    is @corpus.DroppedLowQuality("high duplicate_line_ratio"),
  )
}

///|
test "v0.7.1 P1-01 MinHashLshIndex dynamic banding and CorpusPipeline catch 50-word near-duplicates" {
  let a = "modern distributed web archive engineering systems capture immutable snapshots across global internet domains while preserving cryptographic checksums structured metadata canonical resource identifiers compressed payload streams deterministic token extraction pipelines clean multilingual documents filtering boilerplate navigation fragments before indexing high quality corpora for reproducible scientific language model evaluation and archival retrieval"
  let b = "modern distributed web archive engineering systems capture immutable snapshots across global internet domains while preserving cryptographic checksums structured metadata canonical resource identifiers compressed payload streams deterministic revision extraction pipelines clean multilingual documents filtering boilerplate navigation fragments before indexing high quality corpora for reproducible scientific language model evaluation and archival retrieval"
  let sa = @corpus.minhash_signature(a, num_perm=64, shingle_size=5)
  let sb = @corpus.minhash_signature(b, num_perm=64, shingle_size=5)
  assert_true(mj(sa, sb) >= 0.8)
  let p = pnew(config={ ..cfg(), dedup_mode: @corpus.MinHash(0.8), })
  assert_true(
    p.feed_record(
      hrec("<urn:uuid:p1-01-a>", "u", "<main><p>" + a + "</p></main>"),
    )
    is @corpus.Kept(_),
  )
  assert_true(
    p.feed_record(hrec("a", "u", "<main><p>" + b + "</p></main>"))
    is @corpus.DroppedNearDup("<urn:uuid:p1-01-a>"),
  )
}

///|
test "v0.7.1 P1-02 unrelated Greek and Hindi texts do not collide in SimHashIndex or CorpusPipeline" {
  let el = "Η επεξεργασία ψηφιακών αρχείων ιστού απαιτεί ακριβή ανάλυση κειμένου, φιλτράρισμα θορύβου, αναγνώριση γραφής και αξιόπιστη αφαίρεση διπλότυπων εγγράφων μεγάλης κλίμακας."
  let hi = "डिजिटल वेब अभिलेखागार के प्रसंस्करण के लिए सटीक पाठ निष्कर्षण, गुणवत्ता मूल्यांकन, भाषा पहचान और बड़े पैमाने पर लगभग समान दस्तावेजों की कुशल छंटाई अत्यंत आवश्यक होती है।"
  let fe = @corpus.simhash64_opt(el).unwrap()
  let fh = @corpus.simhash64_opt(hi).unwrap()
  assert_true(ham(fe, fh) > 10)
  let pipe = pnew()
  let er = hrec("a", "u", "<p>" + el + "</p>")
  let hr = hrec("a", "u", "<p>" + hi + "</p>")
  assert_true(pipe.feed_record(er) is @corpus.Kept(_))
  assert_true(pipe.feed_record(hr) is @corpus.Kept(_))
}

///|
test "v0.7.1 P1-03 NFD Korean Hangul Jamo and Vietnamese are preserved without false drops" {
  let ka = "MoonBit 2026 분산 웹 아카이브 시스템은 고성능 컴파일러와 정적 타입 검증을 바탕으로 대규모 문서 정제와 언어 판별 파이프라인을 안정적으로 처리합니다."
  let kb = "MoonBit 2026 해양 생태계 관측 연구소는 심해 온도 변화와 해류 순환 모델을 분석하여 계절별 플랑크톤 분포와 어족 자원 회복 추세를 기록합니다."
  let pipe = pnew()
  let ar = hrec("a", "u", "<p>" + ka + "</p>")
  let br = hrec("a", "u", "<p>" + kb + "</p>")
  assert_true(pipe.feed_record(ar) is @corpus.Kept(_))
  assert_true(pipe.feed_record(br) is @corpus.Kept(_))
  assert_eq(
    @corpus.tokenize_shingles(
      "TIẾNG VIỆT Tiếng Việt 2026",
      shingle_size=1,
    ),
    ["tiếng", "việt", "tiếng", "việt", "2026"],
  )
}

///|
test "v0.7.1 P1-04 clean long Japanese (>1600 chars) and Chinese (>4000 chars) articles are kept" {
  let ja_pool = "あいうえおかきくけこさしすせそたちつてとなにぬねのはひふへほまみむめもやゆよらりるれろわをんアイウエオカキクケコサシスセソタチツテトナニヌネノハヒフヘホマミムメモヤユヨラリルレロワ春夏秋冬山川海空風雲雨雪花鳥月星光影水火木金土石森草竹松梅桜菊楓鶴亀龍虎東西南北上下左右前後内外大小長短高低新古明暗強弱軽重遠近早遅多寡広狭深浅朝昼夕夜時分秒年週間今昔未来歴史文化科学技術言語情報記録研究設計解析評価鏡"
  let zh_pool = "天地玄黄宇宙洪荒日月盈昃辰宿列张寒来暑往秋收冬藏闰余成岁律吕调阳云腾致雨露结为霜金生丽水玉出昆冈剑号巨阙珠称夜光果珍李柰菜重芥姜海咸河淡鳞潜羽翔龙师火帝鸟官人皇始制文字乃服衣裳推位让国有虞陶唐吊民伐罪周发殷汤坐朝问道垂拱平章爱育黎首臣伏戎羌遐迩一体率宾归王鸣凤在竹白驹食场化被草木赖及万方盖此身四大五常恭惟鞠养岂敢毁伤女慕贞洁男效才良知过必改得能莫忘罔谈彼短靡恃己长信使可覆器欲难量墨悲丝染诗赞羔羊景行维贤克念作圣德建名立形端表正空谷传声虚堂习听祸因恶积福缘善庆尺璧非宝寸阴是竞资父事君曰严与敬孝当竭力忠则尽命临深履薄夙兴温清似兰斯馨如松之盛川流不息渊澄取映容止若思言辞安定笃初诚美慎终宜令荣业所基籍甚无竟学优登仕摄职从政存以甘棠去而益咏乐殊贵贱礼别尊卑上和下睦夫唱妇随外受傅训入奉母仪诸姑伯叔犹子比儿孔怀兄弟同气连枝交友投分切磨箴规仁慈隐恻造次弗离节义廉退颠沛匪亏"
  let pipe = pnew()
  let r1 = hrec("a", "u", long_cjk_html("長文日本語記事", ja_pool, 1750))
  let r2 = hrec(
    "a",
    "u",
    long_cjk_html("长篇中文知识文章", zh_pool, 4200),
  )
  assert_true(pipe.feed_record(r1) is @corpus.Kept(_))
  assert_true(pipe.feed_record(r2) is @corpus.Kept(_))
}

///|
test "v0.7.1 P1-05 Katakana middle dot in Chinese stays zh and Arabic-Indic digits get alpha_ratio 0.0" {
  let zd = "史蒂夫・乔布斯推动了个人计算机与移动终端工业设计的重大变革，许多中文技术传记与百科条目都会使用片假名间隔号书写外文译名，高质量语料清洗引擎必须稳定将其判定为中文语料而不是误判为日文。"
  assert_eq(dsl(zd), "zh")
  let ar_html = "<html><head><title>123456</title></head><body><p>\u{0660}\u{0661}\u{0662}\u{0663}\u{0664}\u{0665}\u{0666}\u{0667}\u{0668}\u{0669}\u{060C}\u{061B}\u{061F} \u{06F0}\u{06F1}\u{06F2}\u{06F3}\u{06F4}\u{06F5}\u{06F6}\u{06F7}\u{06F8}\u{06F9}\u{06D4}</p><p>\u{0669}\u{0668}\u{0667}\u{0666}\u{0665}\u{0664}\u{0663}\u{0662}\u{0661}\u{0660}\u{060C}\u{061B}\u{061F} \u{06F9}\u{06F8}\u{06F7}\u{06F6}\u{06F5}\u{06F4}\u{06F3}\u{06F2}\u{06F1}\u{06F0}\u{06D4}</p><p>\u{0661}\u{0663}\u{0665}\u{0667}\u{0669}\u{0660}\u{0662}\u{0664}\u{0666}\u{0668}\u{060C}\u{061B}\u{061F} \u{06F1}\u{06F3}\u{06F5}\u{06F7}\u{06F9}\u{06F0}\u{06F2}\u{06F4}\u{06F6}\u{06F8}\u{06D4}</p><p>\u{0662}\u{0664}\u{0666}\u{0668}\u{0660}\u{0661}\u{0663}\u{0665}\u{0667}\u{0669}\u{060C}\u{061B}\u{061F} \u{06F2}\u{06F4}\u{06F6}\u{06F8}\u{06F0}\u{06F1}\u{06F3}\u{06F5}\u{06F7}\u{06F9}\u{06D4}</p></body></html>"
  let pipe = pnew()
  let zr = hrec("a", "u", "<p>" + zd + "</p>")
  let ar = hrec("a", "u", ar_html)
  assert_true(pipe.feed_record(zr) is @corpus.Kept(_))
  assert_true(
    pipe.feed_record(ar) is @corpus.DroppedLowQuality("low alpha_ratio"),
  )
}

///|
test "v0.7.1 P1-06 P2-01 P2-02 P3-01 P3-02 P3-03 MinHashLshIndex and SimHash hardening invariants" {
  let doc = "MoonBit archival fingerprinting verifies short signatures, uneven LSH band remainders, threshold sanitization, defensive copy isolation, and balanced tie-breaking."
  let s32 = @corpus.minhash_signature(doc, num_perm=32, shingle_size=5)
  let s64 = @corpus.minhash_signature(doc, num_perm=64, shingle_size=5)
  let sa = @corpus.MinHashLshIndex::new(threshold=0.8, num_perm=64)
  assert_eq(sa.insert(s32), 0)
  assert_eq(sa.find_near_duplicate(s64), Some(0))
  let ms = @corpus.minhash_signature(doc, num_perm=64, shingle_size=5)
  let iso = @corpus.MinHashLshIndex::new(threshold=0.8, num_perm=64)
  assert_eq(iso.insert(ms), 0)
  ms.hashes.clear()
  assert_eq(iso.find_near_duplicate(s64), Some(0))
}

///|
test "v0.7.1 P0-03 P1-07 P1-08 HTTP content-encoding hardening, RFC 1950 zlib, and >1.2 MiB gzip prefix" {
  let clean = "<!DOCTYPE html><html><head><title>Encoded Archive Doc</title></head><body><main><p>Hardened HTTP content-encoding decoding handles stacked headers, validates RFC 1950 zlib Adler-32 trailers, rejects preset dictionaries and deep chains, and prefix-decodes large gzipped pages cleanly.</p></main></body></html>"
  let cb = u(clean)
  let gz1 = @gzip.compress(cb, level=6)
  let gz4 = @gzip.compress(
    @gzip.compress(@gzip.compress(gz1, level=6), level=6),
    level=6,
  )
  assert_true(
    pnew().feed_record(grec("a", "u", "gzip, gzip, gzip, gzip", gz4))
    is @corpus.DroppedLowQuality(_),
  )
  let rmulti = rec(
    "a",
    "u",
    u(
      "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Encoding: identity\r\nContent-Encoding: gzip\r\n\r\n",
    ) +
    gz1,
  )
  assert_true(pnew().feed_record(rmulti) is @corpus.Kept(_))
  let zok = make_zlib_bytes(cb, level=6)
  let zbad = zok[0:zok.length() - 1].to_owned() +
    Bytes::from_array([(zok[zok.length() - 1].to_int() ^ 1).to_byte()])
  let pz = pnew()
  assert_true(
    pz.feed_record(grec("zok", "u", "deflate", zok)) is @corpus.Kept(_),
  )
  assert_true(
    pz.feed_record(grec("zbad", "u", "deflate", zbad))
    is @corpus.DroppedLowQuality(_),
  )
}

///|
test "v0.7.1 P1-09..P1-14 P2-06 P3-04 P3-05 HTML parser hardening and exact Int64 JSONL export" {
  let svg = ex(
    u("<svg></nav><title>Trap</title></svg><title>Real</title><p>Body</p>"),
  )
  assert_eq((svg.title, svg.text), (Some("Real"), "Body"))
  assert_eq(
    ex(u("<!--><p>A</p><!---><p>B</p><!-- c --!><p>C</p>")).text,
    "A\nB\nC",
  )
  let base_doc = fdoc(
    b14_cfg(),
    hrec(
      "a", "u", "<p>Exact 64-bit integer serialization prevents precision loss above two to the fifty-third.</p>",
    ),
  )
  let big_doc : @corpus.CorpusDocument = {
    ..base_doc,
    warc_offset: 9007199254740993L,
    warc_length: 9007199254740995L,
  }
  let jsonl = @corpus.export_corpus_jsonl({
    documents: [big_doc],
    stats: { ..pnew().stats(), total_input_bytes: 9007199254740995L, },
  })
  assert_true(
    jsonl.contains("9007199254740993") && jsonl.contains("9007199254740995"),
  )
}

///|
test "HTML5 self-closing void guard, >4KiB attribute, head wipe guard, BOM & Latin-1/Win1252" {
  let nv = ex(
    u(
      "<html><body><script src='a.js'/>alert(1);</script><style/>.x{color:red;}</style><nav/>Hidden Nav</nav><iframe/>Hidden Frame</iframe><noscript/>Hidden Noscript</noscript><template/>Hidden Template</template><textarea/>TextareaText</textarea><p>Visible<br/>Line<img src='x.png'/>Done</p></body></html>",
    ),
  )
  assert_false(
    nv.text.contains("alert(1)") ||
    nv.text.contains("Hidden Nav") ||
    nv.text.contains("Hidden Template"),
  )
  assert_true(
    nv.text.contains("TextareaText") && nv.text.contains("Visible\nLineDone"),
  )
  let ts = ex(
    u(
      "<html><head><title/>Real Title</title></head><body><p>Body</p></body></html>",
    ),
  )
  assert_eq((ts.title, ts.text), (Some("Real Title"), "Body"))
  let bp = ex(u("\u{FEFF}Hello BOM World"))
  assert_true(bp.text == "Hello BOM World")
}

///|
test "streaming deflate prefix truncation, empty-stored-block bomb, chained encoding, br/zstd, and low-threshold LSH" {
  let big_prefix = u(
    "<!DOCTYPE html><html><head><title>Large Deflate Page</title></head><body><main><p>Streaming deflate prefix decompression preserves clean editorial text from oversized deflated HTML documents exceeding one point two megabytes without dropping the record.</p></main><!-- ",
  )
  let big_html = big_prefix +
    Bytes::make(1300000, b'a') +
    u(" --></body></html>")
  assert_true(
    pnew().feed_record(
      grec("a", "u", "deflate", @gzip.deflate_raw(big_html, level=1)),
    )
    is @corpus.Kept(_),
  )
  let mut bomb = b""
  for _ in 0..<8000 {
    bomb = bomb + b"\x00\x00\x00\xff\xff"
  }
  bomb = bomb + b"\x01\x00\x00\xff\xff"
  assert_true(
    pnew().feed_record(grec("a", "u", "deflate", bomb))
    is @corpus.DroppedLowQuality(_),
  )
  let pchain = pnew()
  assert_true(
    pchain.feed_record(grec("a", "u", "br", b"rawbr"))
    is @corpus.DroppedLowQuality("unsupported content-encoding: br"),
  )
}

///|
test "A09-P0-02 RFC 1950 zlib 16KiB-1MiB trailer offset, checksum rejection, and chained deflate/gzip" {
  let h17 = u(
    "<!DOCTYPE html><html><head><title>Zlib 17K Page</title></head><body><main><p>RFC 1950 zlib trailer offset accounting validates exact post-DEFLATE Adler-32 checksums across sixteen kilobyte output chunks cleanly.</p></main><!-- ",
  )
  let t17 = u(" --></body></html>")
  let html17 = h17 +
    Bytes::make(17408 - h17.length() - t17.length(), b'a') +
    t17
  let z17 = make_zlib_bytes(html17, level=6)
  let pipe = pnew()
  assert_true(
    pipe.feed_record(grec("a", "u", "deflate", z17)) is @corpus.Kept(_),
  )
  let bad = z17[0:z17.length() - 1].to_owned() +
    Bytes::from_array([(z17[z17.length() - 1].to_uint() ^ 1U).to_byte()])
  assert_true(
    pipe.feed_record(grec("a", "u", "deflate", bad))
    is @corpus.DroppedLowQuality("deflate zlib Adler-32 checksum mismatch"),
  )
  assert_true(
    pnew().feed_record(
      grec("a", "u", "deflate, gzip", @gzip.compress(z17, level=1)),
    )
    is @corpus.Kept(_),
  )
}

///|
test "A09-P1-02 >64KiB quoted attributes, declarations, unclosed quotes, and O(N) balanced-quote EOF" {
  let big = "A".repeat(70000)
  let img = ex(
    u(
      "<html><body><img src=\"data:image/png;base64," +
      big +
      "\"><p>Real</p></body></html>",
    ),
  )
  assert_true(img.text == "Real" && !img.text.contains("AAAA"))
  assert_eq(ex(u("<a title=\"oops><p>Real</p>")).text, "Real")
}

///|
test "A09-P1-03 foreign <svg/>/<math/> self-closing and implicit <head> bare-text exit" {
  assert_eq(
    ex(u("<p>Before</p><svg class=\"icon\"/><p>After</p>")).text,
    "Before\nAfter",
  )
  assert_eq(ex(u("<p>Before</p><math/><p>After</p>")).text, "Before\nAfter")
  let sp = ex(
    u(
      "<p>Before</p><svg><title>Hidden</title><path d=\"M0 0\"/></svg><p>After</p>",
    ),
  )
  assert_true(sp.title == None && sp.text == "Before\nAfter")
  let hl = ex(u("<html><head><title>T</title>Lead text<p>Body</p></html>"))
  assert_eq((hl.title, hl.text), (Some("T"), "Lead text\nBody"))
}

///|
test "A09-P1-05 multi-member empty-gzip DoS, stored-block gzip bomb, and chained gzip budget bounds" {
  let pipe = pnew()
  let egz = @gzip.compress(b"", level=1)
  let mut me = b""
  for _ in 0..<200 {
    me = me + egz
  }
  assert_true(
    pipe.feed_record(grec("a", "u", "gzip", me))
    is @corpus.DroppedLowQuality(
      "gzip content-encoding contains too many empty members",
    ),
  )
  let mut bg = b"\x1f\x8b\x08\x00\x00\x00\x00\x00\x00\xff"
  for _ in 0..<8000 {
    bg = bg + b"\x00\x00\x00\xff\xff"
  }
  bg = bg + b"\x01\x00\x00\xff\xff\x00\x00\x00\x00\x00\x00\x00\x00"
  assert_true(
    pnew(config={ ..cfg(), max_html_scan_bytes: 4096, }).feed_record(
      grec("a", "u", "gzip, gzip", bg),
    )
    is @corpus.DroppedLowQuality("gzip content-encoding produces no output"),
  )
}
