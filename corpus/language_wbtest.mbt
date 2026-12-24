///|
fn wchar(cp : Int32) -> Char {
  match cp.to_char() {
    Some(c) => c
    None => '?'
  }
}

///|
test "B15 white-box: sanitize_ratio and sanitize_hamming clamp edge cases" {
  assert_eq(
    (
      sanitize_ratio(0.0, 0.5),
      sanitize_ratio(1.0, 0.5),
      sanitize_ratio(0.25, 0.5),
      sanitize_ratio(-0.0001, 0.5),
      sanitize_ratio(1.0001, 0.5),
      sanitize_ratio(0.0 / 0.0, 0.5),
      sanitize_ratio(0.0 / 0.0, 0.0),
      sanitize_ratio(0.0 / 0.0, 1.0),
      sanitize_ratio(1.0 / 0.0, 0.5),
      sanitize_ratio(-1.0 / 0.0, 0.5),
    ),
    (0.0, 1.0, 0.25, 0.0, 1.0, 0.5, 0.0, 1.0, 1.0, 0.0),
  )
  assert_eq(
    (
      sanitize_hamming(-2147483648),
      sanitize_hamming(-1),
      sanitize_hamming(0),
      sanitize_hamming(3),
      sanitize_hamming(64),
      sanitize_hamming(65),
      sanitize_hamming(2147483647),
    ),
    (0, 0, 0, 3, 64, 64, 64),
  )
}

///|
test "B15 white-box: compute_quality_score reference and bounds" {
  for
    s in [
      (0, 0.0, 0.0, 0.0),
      (100, 0.5, 0.25, 0.75),
      (400, 0.9, 0.1, 0.8),
      (400, 1.0, 0.0, 1.0),
    ] {
    let (cc, alpha, dup, uniq) = s
    let got = compute_quality_score(cc, alpha, dup, uniq)
    let len_score = if cc >= 400 {
      1.0
    } else if cc <= 0 {
      0.0
    } else {
      cc.to_double() / 400.0
    }
    let raw = 0.40 * alpha + 0.25 * (1.0 - dup) + 0.20 * uniq + 0.15 * len_score
    let ex = if raw < 0.0 { 0.0 } else if raw > 1.0 { 1.0 } else { raw }
    assert_true((got - ex).abs() < 0.000000001 && got >= 0.0 && got <= 1.0)
  }
  let base = compute_quality_score(200, 0.5, 0.5, 0.5)
  assert_true(compute_quality_score(200, 0.6, 0.5, 0.5) > base)
  assert_true(compute_quality_score(300, 0.5, 0.5, 0.5) > base)
}

///|
test "B15 white-box: compute_alpha_ratio matches independent classification" {
  assert_eq(compute_alpha_ratio(""), 0.0)
  assert_eq(compute_alpha_ratio("abc123"), 0.5)
  assert_eq(compute_alpha_ratio("ＡＢＣ"), 1.0)
  assert_eq(compute_alpha_ratio("中文测试"), 1.0)
  assert_eq(compute_alpha_ratio("١٢٣"), 0.0)
  assert_eq(compute_alpha_ratio("aé中😀"), 0.75)
}

///|
test "B15 white-box: compute_duplicate_line_ratio reference and Unicode folding" {
  assert_eq(compute_duplicate_line_ratio(""), 0.0)
  assert_eq(compute_duplicate_line_ratio("a\nb\nc"), 0.0)
  assert_eq(compute_duplicate_line_ratio("a\nA\n a "), 2.0 / 3.0)
  assert_eq(compute_duplicate_line_ratio("Ä\nä"), 0.5)
  assert_eq(compute_duplicate_line_ratio("ς\nσ"), 0.5)
  assert_eq(compute_duplicate_line_ratio("ẞ\nß"), 0.5)
  assert_eq(compute_duplicate_line_ratio("Ａ\nａ"), 0.5)
}

///|
test "B15 white-box: compute_token_stats_from_tokens window boundaries" {
  for lang in ["en", "zh", "mixed"] {
    for n in [0, 1, 2, 200, 601] {
      let tokens : Array[String] = []
      for i in 0..<n {
        tokens.push("t" + (i % 7).to_string())
      }
      let got = compute_token_stats_from_tokens(tokens, lang)
      assert_eq(got.0, n)
      assert_true(got.1 >= 0.0 && got.1 <= 1.0)
    }
  }
  let empty : Array[String] = []
  assert_eq(compute_token_stats_from_tokens(empty, "en"), (0, 0.0))
  assert_eq(compute_token_stats_from_tokens(["only"], "zh"), (1, 1.0))
  assert_eq(
    compute_token_stats_from_tokens(["a", "b", "c", "d"], "en"),
    (4, 1.0),
  )
  assert_eq(
    compute_token_stats_from_tokens(["a", "a", "a", "a"], "en"),
    (4, 0.25),
  )
  assert_eq(
    compute_token_stats_from_tokens(["a", "b", "a", "b"], "zh"),
    (4, 2.0 / 3.0),
  )
}

///|
test "B15 white-box: fold_case_code idempotence and tokenizer invariants" {
  let ups = "AZÀÞĀİĹŊŸŹſƠƯǍǞǸȢɆΑΣςΆΈΌΎАЀḀẠẞＡＺａｚ"
  let lows = "azàþāiĺŋÿźsơưǎǟǹȣɇασσάέόύаѐḁạßazaz"
  let ua = ups.to_array()
  let la = lows.to_array()
  assert_eq(ua.length(), la.length())
  for i in 0..<ua.length() {
    let upper = ua[i].to_int()
    let lower = la[i].to_int()
    assert_eq(fold_case_code(upper), lower)
    assert_eq(fold_case_code(lower), lower)
  }
  for cp in 0..<0x400 {
    let folded = fold_case_code(cp)
    assert_eq(fold_case_code(folded), folded)
  }
  let tokens = tokenize_words_internal(
    "Hello, WORLD! ＡＢＣ 中文 123 ١٢٣ ไทย",
  )
  assert_true(tokens.length() > 0)
  for tok in tokens {
    assert_true(!tok.is_empty())
    assert_eq(tok, fold_case_unicode(tok))
  }
  assert_eq(tokenize_words_internal("a\u{0640}b"), ["ab"])
  assert_eq(tokenize_shingles("one two three four", shingle_size=2), [
    "one two", "two three", "three four",
  ])
  assert_eq(tokenize_shingles("one two", shingle_size=5), ["one", "two"])
  assert_eq(tokenize_shingles("", shingle_size=3), [])
}

///|
test "B15 white-box: detect_script_language and letter classification agree" {
  let groups : Array[(String, Array[Int32])] = [
    ("en", [65, 90, 0xC0, 0xFF21]),
    ("zh", [0x4E00, 0x9FFF, 0x20000]),
    ("ja", [0x3041, 0x3096, 0xFF66]),
    ("ko", [0xAC00, 0xD7AF, 0x1100]),
    ("ru", [0x400, 0x4FF]),
    ("ar", [0x620, 0x63F, 0x6FF]),
  ]
  for g in groups {
    for cp in g.1 {
      let s = String::make(1, wchar(cp))
      assert_eq(detect_script_language(s), g.0)
      assert_true(is_unified_letter_code(cp))
      assert_true(compute_alpha_ratio(s) == 1.0)
    }
  }
  for cp in [48, 57, 0x0660, 0x0966, 0x0E50, 0xFF10] {
    assert_true(is_unicode_digit_code(cp))
    assert_true(!is_unified_letter_code(cp))
    let s = String::make(1, wchar(cp))
    assert_eq(detect_script_language(s), "unknown")
    assert_eq(compute_alpha_ratio(s), 0.0)
  }
  for cp in [0x0640, 0x064B, 0x00D7, 0x1F600] {
    assert_true(!is_unified_letter_code(cp))
  }
  let known : Array[(String, String)] = [
    ("", "unknown"),
    ("12345 !!!", "unknown"),
    ("Hello world", "en"),
    ("中文测试", "zh"),
    ("あいう", "ja"),
    ("한국어", "ko"),
    ("привет", "ru"),
    ("مرحبا", "ar"),
    ("Hello 中文 привет", "mixed"),
  ]
  for k in known {
    assert_eq(detect_script_language(k.0), k.1)
  }
}

///|
test "B15 white-box: language_allowed and is_html_mime_type normalization" {
  assert_true(language_allowed(["en", "zh"], "en"))
  assert_true(language_allowed([" EN ", "Zh"], "ZH"))
  assert_true(!language_allowed(["en", "zh"], "ru"))
  assert_true(!language_allowed(["english"], "en"))
  assert_true(is_html_mime_type("text/html"))
  assert_true(is_html_mime_type(" TEXT/HTML "))
  assert_true(is_html_mime_type("application/xhtml+xml"))
  assert_true(!is_html_mime_type("text/plain"))
  assert_true(!is_html_mime_type("text/html; charset=utf-8"))
}
