///|
fn wb15_next(state : UInt64) -> UInt64 {
  state * 6364136223846793005UL + 1442695040888963407UL
}

///|
fn wb15_char(cp : Int32) -> Char {
  match cp.to_char() {
    Some(c) => c
    None => '?'
  }
}

///|
fn wb15_is_expected_ws(cp : Int32) -> Bool {
  cp == 0x09 ||
  cp == 0x0A ||
  cp == 0x0B ||
  cp == 0x0C ||
  cp == 0x0D ||
  cp == 0x20 ||
  cp == 0x85 ||
  cp == 0xA0 ||
  cp == 0x1680 ||
  (cp >= 0x2000 && cp <= 0x200A) ||
  cp == 0x2028 ||
  cp == 0x2029 ||
  cp == 0x202F ||
  cp == 0x205F ||
  cp == 0x3000 ||
  cp == 0xFEFF
}

///|
fn wb15_is_expected_letter(cp : Int32) -> Bool {
  (cp >= 65 && cp <= 90) ||
  (cp >= 97 && cp <= 122) ||
  (cp >= 0x00C0 && cp <= 0x00FF && cp != 0x00D7 && cp != 0x00F7) ||
  (cp >= 0x0100 && cp <= 0x024F) ||
  (cp >= 0x0370 && cp <= 0x03FF && cp != 0x0374 && cp != 0x0375) ||
  (cp >= 0x0400 && cp <= 0x04FF) ||
  (cp >= 0x05D0 && cp <= 0x05EA) ||
  (cp >= 0x0620 && cp <= 0x063F) ||
  (cp >= 0x0641 && cp <= 0x064A) ||
  (cp >= 0x066E && cp <= 0x066F) ||
  (cp >= 0x0671 && cp <= 0x06D3) ||
  cp == 0x06D5 ||
  (cp >= 0x06EE && cp <= 0x06EF) ||
  (cp >= 0x06FA && cp <= 0x06FC) ||
  cp == 0x06FF ||
  (cp >= 0x0750 && cp <= 0x077F) ||
  (cp >= 0x0900 && cp <= 0x0D7F && !wb15_is_expected_digit(cp)) ||
  (cp >= 0x0E00 && cp <= 0x0E7F && !wb15_is_expected_digit(cp)) ||
  (cp >= 0x1E00 && cp <= 0x1EFF) ||
  (cp >= 0xAC00 && cp <= 0xD7AF) ||
  (cp >= 0x1100 && cp <= 0x11FF) ||
  (cp >= 0x3130 && cp <= 0x318F) ||
  (cp >= 0xFF21 && cp <= 0xFF3A) ||
  (cp >= 0xFF41 && cp <= 0xFF5A) ||
  (cp >= 0x4E00 && cp <= 0x9FFF) ||
  (cp >= 0x3400 && cp <= 0x4DBF) ||
  (cp >= 0x20000 && cp <= 0x2A6DF) ||
  (cp >= 0xF900 && cp <= 0xFAFF) ||
  (cp >= 0x3041 && cp <= 0x3096) ||
  (cp >= 0x30A1 && cp <= 0x30FA) ||
  (cp >= 0x31F0 && cp <= 0x31FF) ||
  (cp >= 0xFF66 && cp <= 0xFF9F)
}

///|
fn wb15_is_expected_digit(cp : Int32) -> Bool {
  (cp >= 48 && cp <= 57) ||
  (cp >= 0x0660 && cp <= 0x0669) ||
  (cp >= 0x06F0 && cp <= 0x06F9) ||
  (cp >= 0x0966 && cp <= 0x096F) ||
  (cp >= 0x09E6 && cp <= 0x09EF) ||
  (cp >= 0x0A66 && cp <= 0x0A6F) ||
  (cp >= 0x0AE6 && cp <= 0x0AEF) ||
  (cp >= 0x0B66 && cp <= 0x0B6F) ||
  (cp >= 0x0BE6 && cp <= 0x0BEF) ||
  (cp >= 0x0C66 && cp <= 0x0C6F) ||
  (cp >= 0x0CE6 && cp <= 0x0CEF) ||
  (cp >= 0x0D66 && cp <= 0x0D6F) ||
  (cp >= 0x0E50 && cp <= 0x0E59) ||
  (cp >= 0x0ED0 && cp <= 0x0ED9) ||
  (cp >= 0xFF10 && cp <= 0xFF19)
}

///|
fn wb15_alpha_ref(text : String) -> Double {
  let mut letters = 0
  let mut non_ws = 0
  for ch in text {
    let cp = ch.to_int()
    if !wb15_is_expected_ws(cp) {
      non_ws = non_ws + 1
      if wb15_is_expected_letter(cp) {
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
fn wb15_ascii_lower(s : String) -> String {
  let sb = StringBuilder()
  for ch in s {
    let cp = ch.to_int()
    if cp >= 65 && cp <= 90 {
      sb.write_char(wb15_char(cp + 32))
    } else {
      sb.write_char(ch)
    }
  }
  sb.to_string()
}

///|
fn wb15_dup_ref_ascii(text : String) -> Double {
  let seen : Map[String, Bool] = Map([])
  let mut total = 0
  let mut dups = 0
  for line in text.split("\n") {
    let norm = wb15_ascii_lower(line.trim().to_owned())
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
fn wb15_token_stats_ref(
  tokens : Array[String],
  lang : String,
) -> (Int32, Double) {
  let total = tokens.length()
  if total == 0 {
    return (0, 0.0)
  }
  let window = 200
  let pair_mode = lang == "zh" || lang == "ja"
  if pair_mode && total == 1 {
    return (1, 1.0)
  }
  let mut unique_total = 0
  let mut item_total = 0
  let mut start = 0
  while start < total {
    let end = if start + window < total { start + window } else { total }
    if pair_mode {
      if end - start >= 2 {
        let seen : Map[(String, String), Bool] = Map([])
        for k in start..<(end - 1) {
          let pair = (tokens[k], tokens[k + 1])
          if !seen.contains(pair) {
            seen[pair] = true
            unique_total = unique_total + 1
          }
        }
        item_total = item_total + (end - start - 1)
      }
    } else {
      let seen : Map[String, Bool] = Map([])
      for k in start..<end {
        let tok = tokens[k]
        if !seen.contains(tok) {
          seen[tok] = true
          unique_total = unique_total + 1
        }
      }
      item_total = item_total + (end - start)
    }
    start = end
  }
  if item_total == 0 {
    (total, 1.0)
  } else {
    (total, unique_total.to_double() / item_total.to_double())
  }
}

///|
fn wb15_quality_ref(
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
fn wb15_contains_only_token_chars(tok : String) -> Bool {
  if tok.is_empty() {
    return false
  }
  for ch in tok {
    let cp = ch.to_int()
    if !(is_unified_ideograph_code(cp) ||
      is_unicode_digit_code(cp) ||
      is_unified_letter_code(cp)) {
      return false
    }
  }
  true
}

///|
test "B15 white-box: sanitize_ratio and sanitize_hamming clamp edge cases" {
  assert_eq(sanitize_ratio(0.0, 0.5), 0.0)
  assert_eq(sanitize_ratio(1.0, 0.5), 1.0)
  assert_eq(sanitize_ratio(0.25, 0.5), 0.25)
  assert_eq(sanitize_ratio(-0.0001, 0.5), 0.0)
  assert_eq(sanitize_ratio(1.0001, 0.5), 1.0)
  assert_eq(sanitize_ratio(0.0 / 0.0, 0.5), 0.5)
  assert_eq(sanitize_ratio(0.0 / 0.0, 0.0), 0.0)
  assert_eq(sanitize_ratio(0.0 / 0.0, 1.0), 1.0)
  assert_eq(sanitize_ratio(1.0 / 0.0, 0.5), 1.0)
  assert_eq(sanitize_ratio(-1.0 / 0.0, 0.5), 0.0)
  assert_eq(sanitize_hamming(-2147483648), 0)
  assert_eq(sanitize_hamming(-1), 0)
  assert_eq(sanitize_hamming(0), 0)
  assert_eq(sanitize_hamming(3), 3)
  assert_eq(sanitize_hamming(64), 64)
  assert_eq(sanitize_hamming(65), 64)
  assert_eq(sanitize_hamming(2147483647), 64)
}

///|
test "B15 white-box: compute_quality_score reference and bounds" {
  let samples : Array[(Int32, Double, Double, Double)] = [
    (0, 0.0, 0.0, 0.0),
    (0, 1.0, 1.0, 1.0),
    (100, 0.5, 0.25, 0.75),
    (399, 0.9, 0.1, 0.8),
    (400, 0.9, 0.1, 0.8),
    (1000, 0.5, 0.5, 0.5),
    (-5, 0.5, 0.5, 0.5),
    (400, 1.0, 0.0, 1.0),
    (400, 0.0, 1.0, 0.0),
  ]
  for s in samples {
    let (cc, alpha, dup, uniq) = s
    let got = compute_quality_score(cc, alpha, dup, uniq)
    let expected = wb15_quality_ref(cc, alpha, dup, uniq)
    assert_true((got - expected).abs() < 0.000000001)
    assert_true(got >= 0.0)
    assert_true(got <= 1.0)
  }
  let base = compute_quality_score(200, 0.5, 0.5, 0.5)
  assert_true(compute_quality_score(200, 0.6, 0.5, 0.5) > base)
  assert_true(compute_quality_score(200, 0.5, 0.4, 0.5) > base)
  assert_true(compute_quality_score(200, 0.5, 0.5, 0.6) > base)
  assert_true(compute_quality_score(300, 0.5, 0.5, 0.5) > base)
  assert_eq(
    compute_quality_score(400, 0.5, 0.5, 0.5),
    compute_quality_score(1000, 0.5, 0.5, 0.5),
  )
}

///|
test "B15 white-box: compute_alpha_ratio matches independent classification" {
  let alphabet : Array[Int32] = [
    65, 90, 97, 122, 48, 57, 32, 9, 10, 0x0B, 0x0C, 0x0D, 0x85, 0xA0, 0x1680, 0x2000,
    0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000, 0xFEFF, 0x00C0, 0x00DF, 0x00D7,
    0x00F7, 0x0100, 0x024F, 0x0370, 0x03A3, 0x03C2, 0x0400, 0x04FF, 0x05D0, 0x0620,
    0x0640, 0x0641, 0x0660, 0x066E, 0x0671, 0x06F0, 0x0750, 0x0966, 0x096F, 0x0970,
    0x0E50, 0x0E59, 0x0E5A, 0x1E00, 0x1E9E, 0x1EFF, 0x3041, 0x30A1, 0x4E00, 0x9FFF,
    0xAC00, 0xD7AF, 0xFF10, 0xFF21, 0xFF41, 0xFF66, 0x20000, 0x2A6DF, 0x1F600, 0x0000,
    0x001F, 0x007F, 0x009F,
  ]
  let mut state = 0x123456789ABCDEF0UL
  for _ in 0..<300 {
    let sb = StringBuilder()
    state = wb15_next(state)
    let len = (state % 24UL).to_int()
    for _ in 0..<len {
      state = wb15_next(state)
      let idx = (state % alphabet.length().to_uint64()).to_int()
      sb.write_char(wb15_char(alphabet[idx]))
    }
    let text = sb.to_string()
    let got = compute_alpha_ratio(text)
    let expected = wb15_alpha_ref(text)
    assert_true((got - expected).abs() < 0.000000001)
    assert_true(got >= 0.0)
    assert_true(got <= 1.0)
  }
  assert_eq(compute_alpha_ratio(""), 0.0)
  assert_eq(compute_alpha_ratio(" \t\n\u{3000}"), 0.0)
  assert_eq(compute_alpha_ratio("abc123"), 0.5)
  assert_eq(compute_alpha_ratio("ＡＢＣ"), 1.0)
  assert_eq(compute_alpha_ratio("中文测试"), 1.0)
  assert_eq(compute_alpha_ratio("١٢٣"), 0.0)
  assert_eq(compute_alpha_ratio("abc\u{0000}def"), 6.0 / 7.0)
}

///|
test "B15 white-box: compute_duplicate_line_ratio reference and Unicode folding" {
  let lines : Array[String] = [
    "Hello", "hello", " HELLO ", "", "   ", "World", "world", "Äpfel", "äpfel",
    "Σίσυφος", "σίσυφοσ", "ς", "σ", "ẞ", "ß", "ＡＢＣ", "ａｂｃ",
    "中文", "中文", "line\t1", "LINE 1", "x", "X", "y", "z",
  ]
  let mut state = 0x0F1E2D3C4B5A6978UL
  for _ in 0..<200 {
    let sb = StringBuilder()
    state = wb15_next(state)
    let n = (state % 8UL).to_int()
    for i in 0..<n {
      if i > 0 {
        sb.write_char('\n')
      }
      state = wb15_next(state)
      let idx = (state % lines.length().to_uint64()).to_int()
      sb.write_string(lines[idx])
    }
    let text = sb.to_string()
    let got = compute_duplicate_line_ratio(text)
    assert_true(got >= 0.0)
    assert_true(got <= 1.0)
    let ascii_only = text
    let mut has_non_ascii = false
    for ch in ascii_only {
      if ch.to_int() > 127 {
        has_non_ascii = true
      }
    }
    if !has_non_ascii {
      let expected = wb15_dup_ref_ascii(text)
      assert_true((got - expected).abs() < 0.000000001)
    }
  }
  assert_eq(compute_duplicate_line_ratio(""), 0.0)
  assert_eq(compute_duplicate_line_ratio("a\nb\nc"), 0.0)
  assert_eq(compute_duplicate_line_ratio("a\nA\n a "), 2.0 / 3.0)
  assert_eq(compute_duplicate_line_ratio("Ä\nä"), 0.5)
  assert_eq(compute_duplicate_line_ratio("ς\nσ"), 0.5)
  assert_eq(compute_duplicate_line_ratio("ẞ\nß"), 0.5)
  assert_eq(compute_duplicate_line_ratio("Ａ\nａ"), 0.5)
  assert_eq(compute_duplicate_line_ratio("\n \n\t\n"), 0.0)
}

///|
test "B15 white-box: compute_token_stats_from_tokens window boundaries" {
  let lengths : Array[Int32] = [0, 1, 2, 3, 199, 200, 201, 399, 400, 401, 601]
  for lang in ["en", "zh", "ja", "ko", "ru", "ar", "mixed"] {
    for n in lengths {
      let tokens : Array[String] = []
      for i in 0..<n {
        let bucket = i % 7
        tokens.push("t" + bucket.to_string())
      }
      let got = compute_token_stats_from_tokens(tokens, lang)
      let expected = wb15_token_stats_ref(tokens, lang)
      assert_eq(got.0, expected.0)
      assert_true((got.1 - expected.1).abs() < 0.000000001)
      assert_true(got.1 >= 0.0)
      assert_true(got.1 <= 1.0)
    }
  }
  let empty : Array[String] = []
  assert_eq(compute_token_stats_from_tokens(empty, "en"), (0, 0.0))
  assert_eq(compute_token_stats_from_tokens(["only"], "zh"), (1, 1.0))
  assert_eq(compute_token_stats_from_tokens(["only"], "ja"), (1, 1.0))
  assert_eq(compute_token_stats_from_tokens(["only"], "en"), (1, 1.0))
  let uniq : Array[String] = ["a", "b", "c", "d"]
  assert_eq(compute_token_stats_from_tokens(uniq, "en"), (4, 1.0))
  let dup : Array[String] = ["a", "a", "a", "a"]
  assert_eq(compute_token_stats_from_tokens(dup, "en"), (4, 0.25))
  let pairs : Array[String] = ["a", "b", "a", "b"]
  assert_eq(compute_token_stats_from_tokens(pairs, "zh"), (4, 2.0 / 3.0))
  let repeated_pairs : Array[String] = ["a", "a", "a", "a"]
  assert_eq(
    compute_token_stats_from_tokens(repeated_pairs, "ja"),
    (4, 1.0 / 3.0),
  )
}

///|
test "B15 white-box: fold_case_code idempotence and tokenizer invariants" {
  let pairs : Array[(Int32, Int32)] = [
    (65, 97),
    (90, 122),
    (0x00C0, 0x00E0),
    (0x00DE, 0x00FE),
    (0x0100, 0x0101),
    (0x0130, 105),
    (0x0139, 0x013A),
    (0x014A, 0x014B),
    (0x0178, 0x00FF),
    (0x0179, 0x017A),
    (0x017F, 115),
    (0x01A0, 0x01A1),
    (0x01AF, 0x01B0),
    (0x01CD, 0x01CE),
    (0x01DE, 0x01DF),
    (0x01F8, 0x01F9),
    (0x0222, 0x0223),
    (0x0246, 0x0247),
    (0x0391, 0x03B1),
    (0x03A3, 0x03C3),
    (0x03C2, 0x03C3),
    (0x0386, 0x03AC),
    (0x0388, 0x03AD),
    (0x038C, 0x03CC),
    (0x038E, 0x03CD),
    (0x0410, 0x0430),
    (0x0400, 0x0450),
    (0x1E00, 0x1E01),
    (0x1EA0, 0x1EA1),
    (0x1E9E, 0x00DF),
    (0xFF21, 97),
    (0xFF3A, 122),
    (0xFF41, 97),
    (0xFF5A, 122),
  ]
  for p in pairs {
    let (upper, lower) = p
    assert_eq(fold_case_code(upper), lower)
    assert_eq(fold_case_code(lower), lower)
    assert_eq(fold_case_code(fold_case_code(upper)), lower)
  }
  for cp in 0..<0x3000 {
    let folded = fold_case_code(cp)
    assert_eq(fold_case_code(folded), folded)
  }
  for
    cp in [
      0x4E00, 0x9FFF, 0x3041, 0x30A1, 0xAC00, 0x20000, 0x1F600, 0x0660, 0x0966, 0x0E50,
      0xFF10,
    ] {
    assert_eq(fold_case_code(cp), cp)
  }
  let text = "Hello, WORLD! ＡＢＣ 中文 123 ١٢٣ ไทย"
  let tokens = tokenize_words_internal(text)
  assert_true(tokens.length() > 0)
  for tok in tokens {
    assert_true(wb15_contains_only_token_chars(tok))
    assert_eq(tok, fold_case_unicode(tok))
  }
  assert_eq(tokenize_words_internal(""), [])
  assert_eq(tokenize_words_internal("   \t\n"), [])
  assert_eq(tokenize_words_internal("ABC def"), ["abc", "def"])
  assert_eq(tokenize_words_internal("中文abc"), ["中", "文", "abc"])
  assert_eq(tokenize_words_internal("a\u{0640}b"), ["ab"])
  assert_eq(tokenize_words_internal("a\u{064B}b"), ["ab"])
  let shingles = tokenize_shingles("one two three four", shingle_size=2)
  assert_eq(shingles, ["one two", "two three", "three four"])
  assert_eq(tokenize_shingles("one two", shingle_size=5), ["one", "two"])
  assert_eq(tokenize_shingles("one two", shingle_size=0), ["one", "two"])
  assert_eq(tokenize_shingles("one two", shingle_size=-3), ["one", "two"])
  assert_eq(tokenize_shingles("", shingle_size=3), [])
}

///|
test "B15 white-box: detect_script_language and letter classification agree" {
  let cases : Array[(Int32, String)] = [
    (65, "en"),
    (122, "en"),
    (0x00C0, "en"),
    (0x00FF, "en"),
    (0x0100, "en"),
    (0x024F, "en"),
    (0x1E00, "en"),
    (0x1EFF, "en"),
    (0xFF21, "en"),
    (0xFF5A, "en"),
    (0x4E00, "zh"),
    (0x9FFF, "zh"),
    (0x3400, "zh"),
    (0x4DBF, "zh"),
    (0xF900, "zh"),
    (0xFAFF, "zh"),
    (0x20000, "zh"),
    (0x2A6DF, "zh"),
    (0x3041, "ja"),
    (0x3096, "ja"),
    (0x30A1, "ja"),
    (0x30FA, "ja"),
    (0x31F0, "ja"),
    (0x31FF, "ja"),
    (0xFF66, "ja"),
    (0xFF9F, "ja"),
    (0xAC00, "ko"),
    (0xD7AF, "ko"),
    (0x1100, "ko"),
    (0x11FF, "ko"),
    (0x3130, "ko"),
    (0x318F, "ko"),
    (0x0400, "ru"),
    (0x04FF, "ru"),
    (0x0620, "ar"),
    (0x063F, "ar"),
    (0x0641, "ar"),
    (0x064A, "ar"),
    (0x066E, "ar"),
    (0x0671, "ar"),
    (0x06D3, "ar"),
    (0x06D5, "ar"),
    (0x06EE, "ar"),
    (0x06FA, "ar"),
    (0x06FF, "ar"),
    (0x0750, "ar"),
    (0x077F, "ar"),
  ]
  for c in cases {
    let (cp, expected) = c
    let s = String::make(1, wb15_char(cp))
    assert_eq(detect_script_language(s), expected)
    assert_true(is_unified_letter_code(cp))
    assert_true(compute_alpha_ratio(s) == 1.0)
  }
  for
    cp in [
      48, 57, 0x0660, 0x0669, 0x06F0, 0x06F9, 0x0966, 0x096F, 0x0E50, 0x0E59, 0xFF10,
      0xFF19,
    ] {
    assert_true(is_unicode_digit_code(cp))
    assert_true(!is_unified_letter_code(cp))
    let s = String::make(1, wb15_char(cp))
    assert_eq(detect_script_language(s), "unknown")
    assert_eq(compute_alpha_ratio(s), 0.0)
  }
  for cp in [0x0640, 0x064B, 0x065F, 0x00D7, 0x00F7, 0x0374, 0x0375, 0x1F600] {
    assert_true(!is_unified_letter_code(cp))
  }
  assert_eq(detect_script_language(""), "unknown")
  assert_eq(detect_script_language("12345 !!!"), "unknown")
  assert_eq(detect_script_language("Hello world"), "en")
  assert_eq(detect_script_language("中文测试"), "zh")
  assert_eq(detect_script_language("あいう"), "ja")
  assert_eq(detect_script_language("한국어"), "ko")
  assert_eq(detect_script_language("привет"), "ru")
  assert_eq(detect_script_language("مرحبا"), "ar")
  assert_eq(detect_script_language("Hello 中文 привет"), "mixed")
}

///|
test "B15 white-box: language_allowed and is_html_mime_type normalization" {
  assert_true(language_allowed(["en", "zh"], "en"))
  assert_true(language_allowed([" EN ", "Zh"], "en"))
  assert_true(language_allowed([" EN ", "Zh"], "ZH"))
  assert_true(!language_allowed(["en", "zh"], "ru"))
  assert_true(!language_allowed([], "en"))
  assert_true(!language_allowed(["english"], "en"))
  assert_true(is_html_mime_type("text/html"))
  assert_true(is_html_mime_type(" TEXT/HTML "))
  assert_true(is_html_mime_type("application/xhtml+xml"))
  assert_true(is_html_mime_type("Application/XHTML+XML"))
  assert_true(!is_html_mime_type("text/plain"))
  assert_true(!is_html_mime_type("text/html; charset=utf-8"))
  assert_true(!is_html_mime_type(""))
}
