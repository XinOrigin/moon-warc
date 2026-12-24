///|
fn b15_cfg() -> @corpus.CorpusConfig {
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
fn b15_doc(
  relaxed : @corpus.CorpusConfig,
  id : String,
  html : String,
) -> @corpus.CorpusDocument raise {
  match
    pnew(config=relaxed).feed_record(
      hrec(id, "https://lang.example.org/" + id, html),
    ) {
    @corpus.Kept(doc) => doc
    _ => fail("expected Kept for " + id)
  }
}

///|
test "B15 language fuzz: script thresholds, representative chars, and tokenization properties" {
  let groups : Array[(String, Array[String])] = [
    ("en", ["a", "Z", "é", "Ä", "ạ", "ế", "Ａ", "ｚ"]),
    ("zh", ["中", "\u{20000}"]),
    ("ja", ["あ", "ア", "ｱ"]),
    ("ko", ["한", "ᄀ"]),
    ("ru", ["д", "Ё"]),
    ("ar", ["م", "\u{0620}", "\u{063B}", "\u{06FF}"]),
    (
      "unknown",
      ["1", "٠", "१", " ", "!", "ـ", "\u{0670}", "α", "अ", "ก", "😀"],
    ),
  ]
  for g in groups {
    for ch in g.1 {
      assert_eq(dsl(ch), g.0)
      if g.0 != "unknown" {
        assert_eq(@corpus.tokenize_shingles(ch, shingle_size=1).length(), 1)
      }
    }
  }
  let s = "Hello 中文 123"
  let tokens = @corpus.tokenize_shingles(s, shingle_size=1)
  assert_true(tokens.length() > 0)
  for k in [-2, 0, 1, 2, 5, 20] {
    let shingles = @corpus.tokenize_shingles(s, shingle_size=k)
    let eff_k = if k <= 0 { 1 } else { k }
    let ex = if tokens.length() < eff_k {
      tokens.length()
    } else {
      tokens.length() - eff_k + 1
    }
    assert_eq(shingles.length(), ex)
  }
  let edges : Array[(String, String)] = [
    ("", "unknown"),
    ("12345 !!! ---", "unknown"),
    ("あ", "ja"),
    ("ああ中", "mixed"),
    ("あああ中", "ja"),
    ("中".repeat(57) + "あ".repeat(3), "ja"),
    ("中".repeat(58) + "あ".repeat(2), "zh"),
    ("a".repeat(3) + "中".repeat(2), "en"),
    ("д".repeat(3) + "a".repeat(2), "ru"),
    ("\u{0670}".repeat(3), "unknown"),
  ]
  for e in edges {
    assert_eq(dsl(e.0), e.1)
  }
}

///|
test "B15 language fuzz: case folding pairs, alpha ratios, MATTR, and quality score" {
  let pairs : Array[(String, String)] = [
    ("ABC", "abc"),
    ("ÄÖÜ", "äöü"),
    ("ΑΒΓΔΣ", "αβγδσ"),
    ("ς", "σ"),
    ("ẞ", "ß"),
    ("ſ", "s"),
    ("ＡＢＣ", "ａｂｃ"),
  ]
  for p in pairs {
    assert_eq(
      @corpus.tokenize_shingles(p.0, shingle_size=1),
      @corpus.tokenize_shingles(p.1, shingle_size=1),
    )
    assert_eq(@corpus.simhash64(p.0), @corpus.simhash64(p.1))
  }
  let relaxed = b15_cfg()
  let alpha_cases : Array[(String, Double)] = [
    ("Hello World", 1.0),
    ("中文测试", 1.0),
    ("한국어", 1.0),
    ("привет", 1.0),
    ("12345", 0.0),
    ("٠١٢٣٤", 0.0),
    ("😀😀😀", 0.0),
  ]
  for idx in 0..<alpha_cases.length() {
    let (text, expected_alpha) = alpha_cases[idx]
    let doc = b15_doc(
      relaxed,
      "alpha-" + idx.to_string(),
      "<p>" + text + "</p>",
    )
    assert_eq(doc.alpha_ratio, expected_alpha)
    assert_eq(doc.language, dsl(text))
  }
  let dup = b15_doc(
    relaxed, "dup-lines", "<p>Alpha line</p><p>alpha line</p><p>ALPHA LINE</p><p>Beta line</p>",
  )
  assert_eq(dup.duplicate_line_ratio, 0.5)
  let distinct_words : Array[String] = []
  for i in 0..<400 {
    distinct_words.push("word" + i.to_string())
  }
  let distinct = b15_doc(
    relaxed,
    "distinct",
    "<p>" + distinct_words.join(" ") + "</p>",
  )
  assert_eq((distinct.word_count, distinct.unique_token_ratio), (400, 1.0))
  let repeated = b15_doc(
    relaxed,
    "repeated",
    "<p>" + "word ".repeat(400) + "</p>",
  )
  assert_eq(repeated.word_count, 400)
  let zh_distinct = "天地玄黄宇宙洪荒日月盈昃辰宿列张寒来暑往秋收冬藏闰余成岁律吕调阳云腾致雨露结为霜金生丽水玉出昆冈剑号巨阙珠称夜光果珍李柰菜重芥姜海咸河淡鳞潜羽翔龙师火帝鸟官人皇始制文字乃服衣裳推位让国有虞陶唐吊民伐罪周发殷汤坐朝问道垂拱平章爱育黎首臣伏戎羌遐迩一体率宾归王鸣凤在竹白驹食场化被草木赖及万方盖此身四大五常恭惟鞠养岂敢毁伤女慕贞洁男效才良知过必改得能莫忘罔谈彼短靡恃己长信使可覆器欲难量墨悲丝染诗赞羔羊景行维贤克念作圣德建名立形端表正空谷传声虚堂习听祸因恶积福缘善庆尺璧非宝寸阴是竞资父事君曰严与敬孝当竭力忠则尽命临深履薄夙兴温清似兰斯馨如松之盛川流不息渊澄取映容止若思言辞安定笃初诚美慎终宜令荣业所基籍甚无竟学优登仕摄职从政存以甘棠去而益咏乐殊贵贱礼别尊卑上和下睦夫唱妇随外受傅训入奉母仪诸姑伯叔犹子比儿孔怀兄弟同气连枝交友投分切磨箴规仁慈隐恻造次弗离节义廉退颠沛匪亏"
  let zh_d = b15_doc(relaxed, "zh-distinct", "<p>" + zh_distinct + "</p>")
  assert_eq((zh_d.language, zh_d.unique_token_ratio), ("zh", 1.0))
  let zh_r = b15_doc(relaxed, "zh-repeat", "<p>" + "中".repeat(400) + "</p>")
  assert_eq(zh_r.language, "zh")
  let allowed_cfg : @corpus.CorpusConfig = {
    ..relaxed,
    allowed_languages: Some([" ZH ", "en"]),
  }
  let allowed_pipe = pnew(config=allowed_cfg)
  assert_true(
    allowed_pipe.feed_record(
      hrec(
        "allow-en", "https://lang.example.org/allow-en", "<p>Hello world</p>",
      ),
    )
    is @corpus.Kept(_),
  )
  assert_true(
    allowed_pipe.feed_record(
      hrec(
        "allow-ru", "https://lang.example.org/allow-ru", "<p>привет мир</p>",
      ),
    )
    is @corpus.DroppedLanguage("ru"),
  )
}
