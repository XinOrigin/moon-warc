///|
fn frec(
  id : String,
  ct : String,
  enc : String,
  body : Bytes,
) -> @codec.WarcRecord {
  let h = "HTTP/1.1 200 OK\r\nContent-Type: " +
    ct +
    "\r\n" +
    (if enc.is_empty() { "" } else { "Content-Encoding: " + enc + "\r\n" }) +
    "\r\n"
  rec(id, "https://fuzz.example.org/" + id, u(h) + body)
}

///|
fn fdoc(
  cfg : @corpus.CorpusConfig,
  r : @codec.WarcRecord,
) -> @corpus.CorpusDocument raise {
  match pnew(config=cfg).feed_record(r) {
    @corpus.Kept(doc) => doc
    _ => fail("expected Kept")
  }
}

///|
test "corpus fuzz: HTML extraction invariants across random tag soup, truncation, BOM, and entities" {
  let bom = b"\xef\xbb\xbf"
  for seed in 0..<2 {
    let bytes = u(rhtml((seed.to_uint64() + 1UL) * 0x9e3779b97f4a7c15UL))
    let res = ex(bytes)
    assert_eq(res.text_length, res.text.char_length())
    assert_eq(res.paragraph_count, lines(res.text))
    let rb = ex(bom + bytes)
    assert_eq((rb.title, rb.text), (res.title, res.text))
    let rk = exm(bytes, 16)
    assert_false(rk.text.contains("\u{FFFD}"))
    assert_eq(rk.text_length, rk.text.char_length())
  }
  assert_eq(dec("&#xD800;"), "&#xD800;")
  assert_eq(dec("&#146;"), "\u{2019}")
  for tag in ["script", "style", "iframe", "template", "svg", "nav", "footer"] {
    let r = ex(
      u(
        "<p>Before</p><" +
        tag +
        ">SECRET_" +
        tag +
        "<p>Inner</p></" +
        tag +
        "><p>After</p>",
      ),
    )
    assert_true(r.text.contains("Before") && r.text.contains("After"))
    assert_false(r.text.contains("SECRET_") || r.text.contains("Inner"))
  }
  for tag in ["br", "img", "input", "meta"] {
    let r = ex(u("<p>Before</p><" + tag + "><p>After</p>"))
    assert_true(r.text.contains("Before") && r.text.contains("After"))
  }
  let rcdata_title = ex(
    u(
      "<head><title>Using <script> &amp; <b> in HTML</title></head><body><p>Body</p></body>",
    ),
  )
  assert_eq(
    (rcdata_title.title, rcdata_title.text),
    (Some("Using <script> & <b> in HTML"), "Body"),
  )
}

///|
test "corpus fuzz: HTTP content-encoding gzip/deflate round-trip, prefix truncation, and failure modes" {
  let relaxed = b14_cfg()
  let marker = "ENCODING_FUZZ_MARKER"
  let html = "<!DOCTYPE html><html><head><title>Encoding Fuzz Title</title></head><body><main><p>" +
    marker +
    " clean editorial text for transparent HTTP content-encoding decoding across gzip, x-gzip, raw deflate, and RFC 1950 zlib layers.</p></main></body></html>"
  let plain = u(html)
  let gz = @gzip.compress(plain, level=6)
  let raw = @gzip.deflate_raw(plain, level=6)
  let zl = make_zlib_bytes(plain, level=6)
  let encs : Array[(String, String, Bytes)] = [
    ("gzip", "gzip", gz),
    ("x-gzip", "x-gzip", gz),
    ("deflate-raw", "deflate", raw),
    ("deflate-zlib", "deflate", zl),
  ]
  for e in encs {
    let doc = fdoc(
      relaxed,
      grec("enc-" + e.0, "https://enc.example.org/" + e.0, e.1, e.2),
    )
    assert_eq(doc.title, Some("Encoding Fuzz Title"))
  }
  let bad_gz = gz[0:gz.length() - 8].to_owned() +
    Bytes::from_array([(gz[gz.length() - 8].to_int() ^ 1).to_byte()]) +
    gz[gz.length() - 7:].to_owned()
  let bad_zl = zl[0:zl.length() - 1].to_owned() +
    Bytes::from_array([(zl[zl.length() - 1].to_int() ^ 1).to_byte()])
  for
    c in [
      ("bad-gz", "gzip", bad_gz),
      ("bad-zlib", "deflate", bad_zl),
      ("bad-garbage", "gzip", b"not-a-gzip-stream"),
    ] {
    assert_true(
      pnew(config=relaxed).feed_record(
        grec(c.0, "https://enc.example.org/" + c.0, c.1, c.2),
      )
      is @corpus.DroppedLowQuality(_),
    )
  }
  let chain_body = @gzip.compress(@gzip.deflate_raw(plain, level=6), level=6)
  assert_true(
    fdoc(
      relaxed,
      grec(
        "chain", "https://enc.example.org/chain", "deflate, gzip", chain_body,
      ),
    ).text.contains(marker),
  )
  assert_true(
    pnew(config=relaxed).feed_record(
      grec(
        "too-deep", "https://enc.example.org/deep", "gzip, gzip, gzip, gzip", plain,
      ),
    )
    is @corpus.DroppedLowQuality("content-encoding chain exceeds maximum depth"),
  )
  let unsup_pipe = pnew(config=relaxed)
  assert_true(
    unsup_pipe.feed_record(
      grec("unsupported", "https://enc.example.org/br", "gzip, br", plain),
    )
    is @corpus.DroppedLowQuality("unsupported content-encoding: br"),
  )
  let big_plain = u(
    "<!DOCTYPE html><html><head><title>Prefix Title</title></head><body><main><p>" +
    marker +
    " prefix truncation marker followed by a long tail.</p><p>" +
    "filler ".repeat(2000) +
    "</p></main></body></html>",
  )
  let doc = fdoc(
    { ..relaxed, max_html_scan_bytes: 200, },
    grec(
      "prefix",
      "https://enc.example.org/prefix",
      "gzip",
      @gzip.compress(big_plain, level=6),
    ),
  )
  assert_true(doc.text.contains(marker) && doc.char_count <= 200)
}

///|
test "corpus fuzz: language detection, quality filters, exact/near dedup, and JSONL export properties" {
  let langs : Array[(String, String)] = [
    ("中文测试文本", "zh"),
    ("あいうえお", "ja"),
    ("한국어 텍스트", "ko"),
    ("hello world", "en"),
    ("привет мир", "ru"),
    ("مرحبا بالعالم", "ar"),
    ("12345 !!! ---", "unknown"),
    ("hello привет", "mixed"),
  ]
  for l in langs {
    assert_eq(dsl(l.0), l.1)
  }
  let relaxed = b14_cfg()
  let long_en = "MoonBit archival pipelines preserve clean editorial text across deterministic extraction and deduplication stages with reliable Unicode fidelity and structural metadata for long term web corpus curation."
  let long_zh = "MoonBit 网页归档管线在确定性文本抽取与去重阶段完整保留高质量中文内容，并支持跨平台一致的 Unicode 处理与结构化元数据输出。"
  let en_rec = hrec(
    "lang-en",
    "https://lang.example.org/en",
    "<html><head><title>English Doc</title></head><body><p>" +
    long_en +
    "</p></body></html>",
  )
  let zh_rec = hrec(
    "lang-zh",
    "https://lang.example.org/zh",
    "<html><head><title>中文文档</title></head><body><p>" +
    long_zh +
    "</p></body></html>",
  )
  let pipe = pnew(config=relaxed)
  let doc = fdoc(relaxed, en_rec)
  assert_eq((doc.language, doc.title), ("en", Some("English Doc")))
  assert_eq((doc.content_sha256.length(), doc.simhash.length()), (64, 16))
  assert_true(pipe.feed_record(en_rec) is @corpus.Kept(_))
  assert_true(pipe.feed_record(zh_rec) is @corpus.Kept(_))
  assert_eq(pipe.stats().kept_documents, 2)
  let dup_rec = hrec("lang-en-dup", "u", "<p>" + long_en.to_upper() + "</p>")
  assert_true(pipe.feed_record(dup_rec) is @corpus.DroppedExactDup("lang-en"))
  let lang_pipe = pnew(config={ ..relaxed, allowed_languages: Some(["ZH"]), })
  assert_true(lang_pipe.feed_record(en_rec) is @corpus.DroppedLanguage("en"))
  assert_true(lang_pipe.feed_record(zh_rec) is @corpus.Kept(_))
  let other_rec = hrec(
    "near-other", "u", "<html><head><title>Other</title></head><body><p>Alpine botanical gardens cultivate hardy perennial flowers across rocky high altitude limestone slopes where winter snowpack protects dormant roots until late spring sunshine melts frozen mountain streams.</p></body></html>",
  )
  for
    mode in [@corpus.SimHash(64), @corpus.MinHash(0.0), @corpus.Hybrid(64, 0.0)] {
    let p = pnew(config={ ..relaxed, dedup_mode: mode, })
    assert_true(p.feed_record(en_rec) is @corpus.Kept(_))
    assert_true(p.feed_record(other_rec) is @corpus.DroppedNearDup("lang-en"))
  }
  let exact_pipe = pnew(config=relaxed)
  assert_true(exact_pipe.feed_record(en_rec) is @corpus.Kept(_))
  assert_true(exact_pipe.feed_record(other_rec) is @corpus.Kept(_))
  let result = exact_pipe.finish()
  assert_eq(result.documents.length(), 2)
  assert_true(@corpus.export_corpus_jsonl(result).has_suffix("\n"))
  assert_true(
    pnew(config={ ..relaxed, min_chars: 1000, }).feed_record(
      hrec("short", "u", "<p>tiny</p>"),
    )
    is @corpus.DroppedTooShort(_),
  )
  assert_true(
    pnew(config={ ..relaxed, max_chars: 10, }).feed_record(en_rec)
    is @corpus.DroppedLowQuality("exceeds max_chars"),
  )
  assert_true(
    pnew(config=relaxed).feed_record(
      rec(
        "status-404",
        "u",
        u(
          "HTTP/1.1 404 Not Found\r\nContent-Type: text/html\r\n\r\n<p>Not found page with enough text.</p>",
        ),
      ),
    )
    is @corpus.DroppedHttpStatus(404),
  )
  assert_true(
    pnew(config=relaxed).feed_record(
      frec("json", "application/json", "", u("{\"hello\":\"world\"}")),
    )
    is @corpus.DroppedNonHtml,
  )
}

///|
test "corpus fuzz: tokenize/simhash/MinHash LSH properties and brute-force parity" {
  let sample = "MoonBit builds WARC tools 网页归档 2026"
  for k in [-2, 0, 1, 2, 3, 5, 20] {
    let shingles = @corpus.tokenize_shingles(sample, shingle_size=k)
    let tokens = @corpus.tokenize_shingles(sample, shingle_size=1)
    let eff_k = if k <= 0 { 1 } else { k }
    let exn = if tokens.length() == 0 || eff_k == 1 || tokens.length() < eff_k {
      tokens.length()
    } else {
      tokens.length() - eff_k + 1
    }
    assert_eq(shingles.length(), exn)
  }
  assert_eq(@corpus.tokenize_shingles("", shingle_size=3), [])
  assert_true(@corpus.simhash64_opt("") is None)
  let fp_a = @corpus.simhash64("MoonBit archival pipeline")
  let fp_b = @corpus.simhash64("MoonBit archival pipeline")
  let fp_c = @corpus.simhash64("Alpine botanical gardens perennial flowers")
  assert_eq(fp_a, fp_b)
  assert_eq(ham(fp_a, fp_b), 0)
  assert_eq(ham(fp_a, fp_c), ham(fp_c, fp_a))
  let neg_index = @corpus.SimHashIndex::new(max_hamming=-5)
  assert_eq(neg_index.insert(42UL), 0)
  assert_eq(neg_index.find_near_duplicate(42UL), Some(0))
  for n in [-1, 0, 8] {
    assert_eq(
      @corpus.minhash_signature("MoonBit archival pipeline", num_perm=n).hashes.length(),
      if n <= 0 {
        0
      } else {
        n
      },
    )
  }
  let sig_a = @corpus.minhash_signature(
    "MoonBit archival pipeline",
    num_perm=64,
  )
  let sig_b = @corpus.minhash_signature(
    "MoonBit archival pipeline",
    num_perm=64,
  )
  let sig_c = @corpus.minhash_signature("Alpine botanical gardens", num_perm=64)
  assert_eq(sig_a, sig_b)
  assert_eq(mj(sig_a, sig_b), 1.0)
  assert_eq(mj(sig_a, sig_c), mj(sig_c, sig_a))
  for threshold in [0.0, 0.8, 1.0] {
    for bands in [0, 1, 2] {
      let index = @corpus.MinHashLshIndex::new(threshold~, num_perm=4, bands~)
      let a = sig(Array::makei(4, i => (i + 1).to_uint64()))
      let b = sig(Array::makei(4, i => (i + 1).to_uint64()))
      assert_eq(index.insert(a), 0)
      assert_eq(index.find_near_duplicate(b), Some(0))
    }
  }
  let nan_index = @corpus.MinHashLshIndex::new(threshold=0.0 / 0.0, num_perm=64)
  let nan_sig = @corpus.minhash_signature("NaN threshold", num_perm=64)
  assert_eq(nan_index.insert(nan_sig), 0)
  assert_eq(nan_index.find_near_duplicate(nan_sig), Some(0))
}
