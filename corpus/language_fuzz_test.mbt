///|
fn b15_next(state : UInt64) -> UInt64 {
  state * 6364136223846793005UL + 1442695040888963407UL
}

///|
fn b15_count_chars(s : String) -> Int32 {
  let mut n = 0
  for _ in s {
    n = n + 1
  }
  n
}

///|
fn b15_relaxed_config() -> @corpus.CorpusConfig {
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
fn b15_response(id : String, html : String) -> @codec.WarcRecord {
  @codec.build_response(
    record_id="<urn:uuid:" + id + ">",
    date="2026-12-24T00:00:00Z",
    target_uri="https://lang.example.org/" + id,
    @utf8.encode(
      "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\n\r\n" + html,
    ),
  )
}

///|
fn b15_expected_lang(
  cjk : Int32,
  kana : Int32,
  hangul : Int32,
  latin : Int32,
  cyrillic : Int32,
  arabic : Int32,
) -> String {
  let total = cjk + kana + hangul + latin + cyrillic + arabic
  if total == 0 {
    return "unknown"
  }
  let threshold = total * 6
  let cjk_kana = kana + cjk
  if (kana > 0 && cjk == 0 && kana * 10 >= threshold) ||
    (kana >= 3 && kana * 20 >= cjk_kana && cjk_kana * 10 >= threshold) {
    return "ja"
  }
  if cjk * 10 >= threshold {
    return "zh"
  }
  if hangul * 10 >= threshold {
    return "ko"
  }
  if latin * 10 >= threshold {
    return "en"
  }
  if cyrillic * 10 >= threshold {
    return "ru"
  }
  if arabic * 10 >= threshold {
    return "ar"
  }
  "mixed"
}

///|
fn b15_mattr_ref(tokens : Array[String], lang : String) -> (Int32, Double) {
  let total = tokens.length()
  if total == 0 {
    return (0, 0.0)
  }
  let window_size = 200
  if lang == "zh" || lang == "ja" {
    if total == 1 {
      return (1, 1.0)
    }
    let mut unique_total = 0
    let mut item_total = 0
    let mut start = 0
    while start < total {
      let end = if start + window_size < total {
        start + window_size
      } else {
        total
      }
      if end - start >= 2 {
        let seen : Map[(String, String), Bool] = Map([])
        let mut win_unique = 0
        for k in start..<(end - 1) {
          let pair = (tokens[k], tokens[k + 1])
          if !seen.contains(pair) {
            seen[pair] = true
            win_unique = win_unique + 1
          }
        }
        unique_total = unique_total + win_unique
        item_total = item_total + (end - start - 1)
      }
      start = end
    }
    if item_total == 0 {
      (total, 1.0)
    } else {
      (total, unique_total.to_double() / item_total.to_double())
    }
  } else {
    let mut unique_total = 0
    let mut item_total = 0
    let mut start = 0
    while start < total {
      let end = if start + window_size < total {
        start + window_size
      } else {
        total
      }
      let seen : Map[String, Bool] = Map([])
      let mut win_unique = 0
      for k in start..<end {
        let tok = tokens[k]
        if !seen.contains(tok) {
          seen[tok] = true
          win_unique = win_unique + 1
        }
      }
      unique_total = unique_total + win_unique
      item_total = item_total + (end - start)
      start = end
    }
    (total, unique_total.to_double() / item_total.to_double())
  }
}

///|
fn b15_quality_ref(
  char_count : Int32,
  alpha_ratio : Double,
  duplicate_line_ratio : Double,
  unique_token_ratio : Double,
) -> Double {
  let len_score = if char_count >= 400 {
    1.0
  } else if char_count <= 0 {
    0.0
  } else {
    char_count.to_double() / 400.0
  }
  let score = 0.40 * alpha_ratio +
    0.25 * (1.0 - duplicate_line_ratio) +
    0.20 * unique_token_ratio +
    0.15 * len_score
  if score < 0.0 {
    0.0
  } else if score > 1.0 {
    1.0
  } else {
    score
  }
}

///|
fn b15_ascii_alpha_ref(text : String) -> Double {
  let mut letters = 0
  let mut non_ws = 0
  for ch in text {
    let c = ch.to_int()
    let ws = c == 32 || (c >= 9 && c <= 13)
    if !ws {
      non_ws = non_ws + 1
      if (c >= 65 && c <= 90) || (c >= 97 && c <= 122) {
        letters = letters + 1
      }
    }
  }
  if non_ws == 0 {
    0.0
  } else {
    letters.to_double() / non_ws.to_double()
  }
}

///|
fn b15_ascii_dup_ref(text : String) -> Double {
  let seen : Map[String, Bool] = Map([])
  let mut total = 0
  let mut dups = 0
  for line in text.split("\n") {
    let norm = line.trim().to_owned().to_lower()
    if norm.is_empty() {
      continue
    }
    total = total + 1
    if seen.contains(norm) {
      dups = dups + 1
    } else {
      seen[norm] = true
    }
  }
  if total == 0 {
    0.0
  } else {
    dups.to_double() / total.to_double()
  }
}

///|
fn b15_is_ascii(s : String) -> Bool {
  for ch in s {
    if ch.to_int() >= 0x80 {
      return false
    }
  }
  true
}

///|
test "B15 language fuzz: script thresholds, representative chars, and tokenization properties" {
  let latin_chars = ["a", "Z", "é", "Ä", "ạ", "ế", "Ａ", "ｚ"]
  let cjk_chars = ["中", "\u{20000}"]
  let kana_chars = ["あ", "ア", "ｱ"]
  let hangul_chars = ["한", "ᄀ"]
  let cyrillic_chars = ["д", "Ё"]
  let arabic_chars = ["م", "\u{0620}", "\u{063B}", "\u{06FF}"]
  let neutral_chars = [
    "1", "٠", "१", "๑", "０", " ", "!", "ـ", "\u{0670}", "α", "अ", "ก",
    "😀",
  ]
  for ch in latin_chars {
    assert_eq(@corpus.detect_script_language(ch), "en")
    assert_eq(@corpus.tokenize_shingles(ch, shingle_size=1).length(), 1)
  }
  for ch in cjk_chars {
    assert_eq(@corpus.detect_script_language(ch), "zh")
    assert_eq(@corpus.tokenize_shingles(ch, shingle_size=1).length(), 1)
  }
  for ch in kana_chars {
    assert_eq(@corpus.detect_script_language(ch), "ja")
    assert_eq(@corpus.tokenize_shingles(ch, shingle_size=1).length(), 1)
  }
  for ch in hangul_chars {
    assert_eq(@corpus.detect_script_language(ch), "ko")
    assert_eq(@corpus.tokenize_shingles(ch, shingle_size=1).length(), 1)
  }
  for ch in cyrillic_chars {
    assert_eq(@corpus.detect_script_language(ch), "ru")
    assert_eq(@corpus.tokenize_shingles(ch, shingle_size=1).length(), 1)
  }
  for ch in arabic_chars {
    assert_eq(@corpus.detect_script_language(ch), "ar")
    assert_eq(@corpus.tokenize_shingles(ch, shingle_size=1).length(), 1)
  }
  for ch in neutral_chars {
    assert_eq(@corpus.detect_script_language(ch), "unknown")
  }
  let categories : Array[(String, Array[String])] = [
    ("latin", latin_chars),
    ("cjk", cjk_chars),
    ("kana", kana_chars),
    ("hangul", hangul_chars),
    ("cyrillic", cyrillic_chars),
    ("arabic", arabic_chars),
    ("neutral", neutral_chars),
  ]
  for seed in 0..<200 {
    let mut state = (seed.to_uint64() + 41UL) * 0x9e3779b97f4a7c15UL
    let sb = StringBuilder()
    state = b15_next(state)
    let n = (state >> 33).to_int() % 40
    let mut cjk = 0
    let mut kana = 0
    let mut hangul = 0
    let mut latin = 0
    let mut cyrillic = 0
    let mut arabic = 0
    for _ in 0..<n {
      state = b15_next(state)
      let cat = categories[(state >> 33).to_int() % categories.length()]
      state = b15_next(state)
      let ch = cat.1[(state >> 33).to_int() % cat.1.length()]
      sb.write_string(ch)
      match cat.0 {
        "latin" => latin = latin + 1
        "cjk" => cjk = cjk + 1
        "kana" => kana = kana + 1
        "hangul" => hangul = hangul + 1
        "cyrillic" => cyrillic = cyrillic + 1
        "arabic" => arabic = arabic + 1
        _ => ()
      }
    }
    let s = sb.to_string()
    let expected = b15_expected_lang(cjk, kana, hangul, latin, cyrillic, arabic)
    assert_eq(@corpus.detect_script_language(s), expected)
    let tokens = @corpus.tokenize_shingles(s, shingle_size=1)
    for tok in tokens {
      assert_false(tok.is_empty())
      for ch in tok {
        let c = ch.to_int()
        assert_true(c > 32 && c != 0x7F)
      }
    }
    for k in [-2, 0, 1, 2, 3, 5, 20] {
      let shingles = @corpus.tokenize_shingles(s, shingle_size=k)
      let eff_k = if k <= 0 { 1 } else { k }
      let expected_count = if tokens.length() == 0 ||
        eff_k == 1 ||
        tokens.length() < eff_k {
        tokens.length()
      } else {
        tokens.length() - eff_k + 1
      }
      assert_eq(shingles.length(), expected_count)
      if eff_k > 1 && tokens.length() >= eff_k {
        for sh in shingles {
          let parts : Array[String] = []
          for p in sh.split(" ") {
            parts.push(p.to_owned())
          }
          assert_eq(parts.length(), eff_k)
          assert_false(sh.has_prefix(" "))
          assert_false(sh.has_suffix(" "))
          assert_false(sh.contains("  "))
        }
      }
      if k <= 0 {
        assert_eq(shingles, tokens)
      }
    }
  }
  // Threshold edge cases.
  assert_eq(@corpus.detect_script_language(""), "unknown")
  assert_eq(@corpus.detect_script_language("12345 !!! ---"), "unknown")
  assert_eq(@corpus.detect_script_language("あ"), "ja")
  assert_eq(@corpus.detect_script_language("ああ中"), "mixed")
  assert_eq(@corpus.detect_script_language("あああ中"), "ja")
  assert_eq(
    @corpus.detect_script_language("中".repeat(57) + "あ".repeat(3)),
    "ja",
  )
  assert_eq(
    @corpus.detect_script_language("中".repeat(58) + "あ".repeat(2)),
    "zh",
  )
  assert_eq(
    @corpus.detect_script_language("中".repeat(95) + "あ".repeat(5)),
    "ja",
  )
  assert_eq(
    @corpus.detect_script_language("中".repeat(96) + "あ".repeat(4)),
    "zh",
  )
  assert_eq(
    @corpus.detect_script_language("中".repeat(97) + "あ".repeat(3)),
    "zh",
  )
  assert_eq(
    @corpus.detect_script_language(
      "中".repeat(56) + "あ".repeat(3) + "a".repeat(41),
    ),
    "mixed",
  )
  assert_eq(
    @corpus.detect_script_language(
      "中".repeat(57) + "あ".repeat(3) + "a".repeat(40),
    ),
    "ja",
  )
  assert_eq(
    @corpus.detect_script_language("あ".repeat(6) + "a".repeat(4)),
    "ja",
  )
  assert_eq(
    @corpus.detect_script_language("あ".repeat(5) + "a".repeat(5)),
    "mixed",
  )
  assert_eq(
    @corpus.detect_script_language("a".repeat(3) + "中".repeat(2)),
    "en",
  )
  assert_eq(
    @corpus.detect_script_language("a".repeat(2) + "中".repeat(3)),
    "zh",
  )
  assert_eq(
    @corpus.detect_script_language("a".repeat(2) + "中".repeat(2) + "д"),
    "mixed",
  )
  assert_eq(
    @corpus.detect_script_language("д".repeat(3) + "a".repeat(2)),
    "ru",
  )
  assert_eq(
    @corpus.detect_script_language("م".repeat(3) + "a".repeat(2)),
    "ar",
  )
  assert_eq(
    @corpus.detect_script_language("한".repeat(3) + "a".repeat(2)),
    "ko",
  )
  assert_eq(@corpus.detect_script_language("Ａ".repeat(3)), "en")
  assert_eq(
    @corpus.detect_script_language("Ａ".repeat(3) + "中".repeat(2)),
    "en",
  )
  assert_eq(
    @corpus.detect_script_language("Ａ".repeat(2) + "中".repeat(3)),
    "zh",
  )
  assert_eq(@corpus.detect_script_language("\u{0620}".repeat(3)), "ar")
  assert_eq(@corpus.detect_script_language("\u{063B}".repeat(3)), "ar")
  assert_eq(@corpus.detect_script_language("\u{06FF}".repeat(3)), "ar")
  assert_eq(@corpus.detect_script_language("\u{0670}".repeat(3)), "unknown")
  assert_eq(@corpus.detect_script_language("ـ".repeat(3)), "unknown")
  assert_eq(@corpus.detect_script_language("٠".repeat(3)), "unknown")
  assert_eq(@corpus.detect_script_language("१".repeat(3)), "unknown")
  assert_eq(@corpus.detect_script_language("๑".repeat(3)), "unknown")
  assert_eq(@corpus.detect_script_language("０".repeat(3)), "unknown")
  assert_eq(@corpus.detect_script_language("\u{20000}".repeat(3)), "zh")
  assert_eq(@corpus.detect_script_language("ｱ".repeat(3)), "ja")
  assert_eq(@corpus.detect_script_language("ᄀ".repeat(3)), "ko")
}

///|
test "B15 language fuzz: case folding pairs, alpha ratios, MATTR, and quality score" {
  let pairs : Array[(String, String)] = [
    ("ABC", "abc"),
    ("ÄÖÜ", "äöü"),
    ("ĀĶŅŹ", "āķņź"),
    ("ȘȚȞ", "șțȟ"),
    ("ǍǏǑǓ", "ǎǐǒǔ"),
    ("ǞǠǢǤ", "ǟǡǣǥ"),
    ("ȀȂȄȆ", "ȁȃȅȇ"),
    ("ȢȤȦȨ", "ȣȥȧȩ"),
    ("ɆɈɊɌ", "ɇɉɋɍ"),
    ("ΑΒΓΔΣ", "αβγδσ"),
    ("ς", "σ"),
    ("ПРИВЕТ", "привет"),
    ("ЁЖ", "ёж"),
    ("ẠẾỆ", "ạếệ"),
    ("ẞ", "ß"),
    ("ſ", "s"),
    ("ＡＢＣ", "ａｂｃ"),
    ("İ", "i"),
    ("Ÿ", "ÿ"),
    ("ƠƯ", "ơư"),
  ]
  for p in pairs {
    let (upper, lower) = p
    assert_eq(
      @corpus.tokenize_shingles(upper, shingle_size=1),
      @corpus.tokenize_shingles(lower, shingle_size=1),
    )
    assert_eq(@corpus.simhash64(upper), @corpus.simhash64(lower))
    assert_eq(
      @corpus.minhash_signature(upper, num_perm=16, shingle_size=1),
      @corpus.minhash_signature(lower, num_perm=16, shingle_size=1),
    )
  }
  let relaxed = b15_relaxed_config()
  let alpha_cases : Array[(String, String, Double)] = [
    ("latin", "Hello World", 1.0),
    ("fullwidth latin", "ＡＢＣ", 1.0),
    ("cjk", "中文测试", 1.0),
    ("kana", "あいう", 1.0),
    ("hangul", "한국어", 1.0),
    ("cyrillic", "привет", 1.0),
    ("arabic", "مرحبا", 1.0),
    ("arabic 0620", "\u{0620}\u{0620}\u{0620}", 1.0),
    ("arabic 063B", "\u{063B}\u{063B}\u{063B}", 1.0),
    ("arabic 06FF", "\u{06FF}\u{06FF}\u{06FF}", 1.0),
    ("greek", "αβγ", 1.0),
    ("devanagari", "अभिलेख", 1.0),
    ("thai", "กขค", 1.0),
    ("ascii digits", "12345", 0.0),
    ("arabic digits", "٠١٢٣٤", 0.0),
    ("devanagari digits", "०१२३४", 0.0),
    ("thai digits", "๐๑๒๓๔", 0.0),
    ("fullwidth digits", "０１２３４", 0.0),
    ("arabic tatweel", "ــــ", 0.0),
    ("arabic 0670", "\u{0670}\u{0670}\u{0670}", 0.0),
    ("emoji", "😀😀😀", 0.0),
    ("punctuation", "!!!---", 0.0),
  ]
  for idx in 0..<alpha_cases.length() {
    let (label, text, expected_alpha) = alpha_cases[idx]
    let rec = b15_response("alpha-" + idx.to_string(), "<p>" + text + "</p>")
    let pipe = @corpus.CorpusPipeline::new(config=relaxed)
    match pipe.feed_record(rec) {
      @corpus.Kept(doc) => {
        assert_eq(doc.alpha_ratio, expected_alpha)
        assert_eq(doc.language, @corpus.detect_script_language(text))
        assert_eq(doc.char_count, b15_count_chars(doc.text))
        assert_true(doc.quality_score >= 0.0 && doc.quality_score <= 1.0)
      }
      other =>
        fail(
          "expected Kept for alpha case \{label}, got \{Debug::to_repr(other).to_string()}",
        )
    }
  }
  let dup_rec = b15_response(
    "dup-lines", "<p>Alpha line</p><p>alpha line</p><p>ALPHA LINE</p><p>Beta line</p>",
  )
  let dup_pipe = @corpus.CorpusPipeline::new(config=relaxed)
  match dup_pipe.feed_record(dup_rec) {
    @corpus.Kept(doc) => assert_eq(doc.duplicate_line_ratio, 0.5)
    other =>
      fail(
        "expected Kept for duplicate lines, got \{Debug::to_repr(other).to_string()}",
      )
  }
  let distinct_words : Array[String] = []
  for i in 0..<400 {
    distinct_words.push("word" + i.to_string())
  }
  let distinct_text = distinct_words.join(" ")
  let distinct_rec = b15_response("distinct", "<p>" + distinct_text + "</p>")
  let distinct_pipe = @corpus.CorpusPipeline::new(config=relaxed)
  match distinct_pipe.feed_record(distinct_rec) {
    @corpus.Kept(doc) => {
      assert_eq(doc.word_count, 400)
      assert_eq(doc.unique_token_ratio, 1.0)
    }
    other =>
      fail(
        "expected Kept for distinct words, got \{Debug::to_repr(other).to_string()}",
      )
  }
  let repeated_text = "word ".repeat(400)
  let repeated_rec = b15_response("repeated", "<p>" + repeated_text + "</p>")
  let repeated_pipe = @corpus.CorpusPipeline::new(config=relaxed)
  match repeated_pipe.feed_record(repeated_rec) {
    @corpus.Kept(doc) => {
      assert_eq(doc.word_count, 400)
      assert_true((doc.unique_token_ratio - 0.005).abs() < 0.000000000001)
    }
    other =>
      fail(
        "expected Kept for repeated word, got \{Debug::to_repr(other).to_string()}",
      )
  }
  let zh_distinct = "天地玄黄宇宙洪荒日月盈昃辰宿列张寒来暑往秋收冬藏闰余成岁律吕调阳云腾致雨露结为霜金生丽水玉出昆冈剑号巨阙珠称夜光果珍李柰菜重芥姜海咸河淡鳞潜羽翔龙师火帝鸟官人皇始制文字乃服衣裳推位让国有虞陶唐吊民伐罪周发殷汤坐朝问道垂拱平章爱育黎首臣伏戎羌遐迩一体率宾归王鸣凤在竹白驹食场化被草木赖及万方盖此身四大五常恭惟鞠养岂敢毁伤女慕贞洁男效才良知过必改得能莫忘罔谈彼短靡恃己长信使可覆器欲难量墨悲丝染诗赞羔羊景行维贤克念作圣德建名立形端表正空谷传声虚堂习听祸因恶积福缘善庆尺璧非宝寸阴是竞资父事君曰严与敬孝当竭力忠则尽命临深履薄夙兴温清似兰斯馨如松之盛川流不息渊澄取映容止若思言辞安定笃初诚美慎终宜令荣业所基籍甚无竟学优登仕摄职从政存以甘棠去而益咏乐殊贵贱礼别尊卑上和下睦夫唱妇随外受傅训入奉母仪诸姑伯叔犹子比儿孔怀兄弟同气连枝交友投分切磨箴规仁慈隐恻造次弗离节义廉退颠沛匪亏"
  let zh_distinct_rec = b15_response(
    "zh-distinct",
    "<p>" + zh_distinct + "</p>",
  )
  let zh_distinct_pipe = @corpus.CorpusPipeline::new(config=relaxed)
  match zh_distinct_pipe.feed_record(zh_distinct_rec) {
    @corpus.Kept(doc) => {
      assert_eq(doc.language, "zh")
      assert_eq(doc.unique_token_ratio, 1.0)
    }
    other =>
      fail(
        "expected Kept for distinct Chinese chars, got \{Debug::to_repr(other).to_string()}",
      )
  }
  let zh_repeat = "中".repeat(400)
  let zh_repeat_rec = b15_response("zh-repeat", "<p>" + zh_repeat + "</p>")
  let zh_repeat_pipe = @corpus.CorpusPipeline::new(config=relaxed)
  match zh_repeat_pipe.feed_record(zh_repeat_rec) {
    @corpus.Kept(doc) => {
      assert_eq(doc.language, "zh")
      assert_true((doc.unique_token_ratio - 1.0 / 199.0).abs() < 0.000000000001)
    }
    other =>
      fail(
        "expected Kept for repeated Chinese char, got \{Debug::to_repr(other).to_string()}",
      )
  }
  let word_pool = [
    "alpha", "beta", "gamma", "delta", "epsilon", "zeta", "theta", "lambda", "moonbit",
    "archive", "warc", "corpus", "pipeline", "dedup", "shingle", "token", "quality",
    "filter", "document", "web", "crawl", "index", "digest", "stream", "native",
    "wasm", "javascript", "unicode", "language", "matrix",
  ]
  let zh_pool = "天地玄黄宇宙洪荒日月盈昃辰宿列张寒来暑往秋收冬藏闰余成岁律吕调阳云腾致雨露结为霜金生丽水玉出昆冈剑号巨阙珠称夜光果珍李柰菜重芥姜海咸河淡鳞潜羽翔龙师火帝鸟官人皇始制文字乃服衣裳推位让国有虞陶唐吊民伐罪周发殷汤坐朝问道垂拱平章爱育黎首臣伏戎羌遐迩一体率宾归王鸣凤在竹白驹食场化被草木赖及万方"
  let ja_pool = "あいうえおかきくけこさしすせそたちつてとなにぬねのはひふへほまみむめもやゆよらりるれろわをんアイウエオカキクケコサシスセソタチツテトナニヌネノハヒフヘホマミムメモヤユヨラリルレロワ春夏秋冬山川海空風雲雨雪花鳥月星光影"
  for seed in 0..<40 {
    let mut state = (seed.to_uint64() + 43UL) * 0xbf58476d1ce4e5b9UL
    let sb = StringBuilder()
    sb.write_string("<!DOCTYPE html><html><head><title>Doc ")
    sb.write_string(seed.to_string())
    sb.write_string("</title></head><body><main>")
    state = b15_next(state)
    let mode = (state >> 33).to_int() % 3
    state = b15_next(state)
    let lines = (state >> 33).to_int() % 8 + 1
    for _ in 0..<lines {
      sb.write_string("<p>")
      state = b15_next(state)
      let words = (state >> 33).to_int() % 40 + 1
      for _ in 0..<words {
        state = b15_next(state)
        let pick = (state >> 33).to_int()
        if mode == 0 {
          sb.write_string(word_pool[pick % word_pool.length()])
          sb.write_string(" ")
        } else if mode == 1 {
          sb.write_char(
            zh_pool[pick % zh_pool.length()].to_int().to_char().unwrap(),
          )
        } else {
          sb.write_char(
            ja_pool[pick % ja_pool.length()].to_int().to_char().unwrap(),
          )
        }
      }
      sb.write_string("</p>")
    }
    sb.write_string("</main></body></html>")
    let rec = b15_response("rand-doc-" + seed.to_string(), sb.to_string())
    let pipe = @corpus.CorpusPipeline::new(config=relaxed)
    match pipe.feed_record(rec) {
      @corpus.Kept(doc) => {
        assert_eq(doc.char_count, b15_count_chars(doc.text))
        assert_eq(doc.language, @corpus.detect_script_language(doc.text))
        assert_true(doc.alpha_ratio >= 0.0 && doc.alpha_ratio <= 1.0)
        assert_true(
          doc.duplicate_line_ratio >= 0.0 && doc.duplicate_line_ratio <= 1.0,
        )
        assert_true(
          doc.unique_token_ratio >= 0.0 && doc.unique_token_ratio <= 1.0,
        )
        assert_true(doc.quality_score >= 0.0 && doc.quality_score <= 1.0)
        assert_eq(doc.content_sha256.length(), 64)
        assert_eq(doc.simhash.length(), 16)
        let tokens = @corpus.tokenize_shingles(doc.text, shingle_size=1)
        let (ref_words, ref_unique) = b15_mattr_ref(tokens, doc.language)
        assert_eq(doc.word_count, ref_words)
        assert_true((doc.unique_token_ratio - ref_unique).abs() < 0.000000001)
        let ref_quality = b15_quality_ref(
          doc.char_count,
          doc.alpha_ratio,
          doc.duplicate_line_ratio,
          doc.unique_token_ratio,
        )
        assert_true((doc.quality_score - ref_quality).abs() < 0.000000001)
        if b15_is_ascii(doc.text) {
          assert_true(
            (doc.alpha_ratio - b15_ascii_alpha_ref(doc.text)).abs() <
            0.000000001,
          )
          assert_true(
            (doc.duplicate_line_ratio - b15_ascii_dup_ref(doc.text)).abs() <
            0.000000001,
          )
        }
      }
      other =>
        fail(
          "expected Kept for random doc \{seed}, got \{Debug::to_repr(other).to_string()}",
        )
    }
  }
  let allowed_cfg : @corpus.CorpusConfig = {
    ..relaxed,
    allowed_languages: Some([" ZH ", "en"]),
  }
  let allowed_pipe = @corpus.CorpusPipeline::new(config=allowed_cfg)
  assert_true(
    allowed_pipe.feed_record(b15_response("allow-en", "<p>Hello world</p>"))
    is @corpus.Kept(_),
  )
  assert_true(
    allowed_pipe.feed_record(b15_response("allow-zh", "<p>中文测试</p>"))
    is @corpus.Kept(_),
  )
  assert_true(
    allowed_pipe.feed_record(
      b15_response("allow-ru", "<p>привет мир</p>"),
    )
    is @corpus.DroppedLanguage("ru"),
  )
}
