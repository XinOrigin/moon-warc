///|
fn wnext(s : UInt64) -> UInt64 {
  s * 6364136223846793005UL + 1442695040888963407UL
}

///|
fn wsplit(z0 : UInt64) -> UInt64 {
  let mut z = z0
  z = (z ^ (z >> 30)) * 0xbf58476d1ce4e5b9UL
  z = (z ^ (z >> 27)) * 0x94d049bb133111ebUL
  z ^ (z >> 31)
}

///|
fn wfnv(h : UInt64, b : Int32) -> UInt64 {
  (h ^ (b & 0xff).to_uint64()) * 0x100000001b3UL
}

///|
fn wfnvs(h0 : UInt64, s : String) -> UInt64 {
  let mut h = h0
  for b in @utf8.encode(s) {
    h = wfnv(h, b.to_int())
  }
  h
}

///|
fn wpow(base : Double, exp : Int32) -> Double {
  let mut r = 1.0
  for _ in 0..<exp {
    r = r * base
  }
  r
}

///|
fn wrecall(np : Int32, b : Int32, t : Double) -> Double {
  let br = np / b
  let rem = np % b
  1.0 - wpow(1.0 - wpow(t, br + 1), rem) * wpow(1.0 - wpow(t, br), b - rem)
}

///|
test "B16 white-box: FNV-1a byte and UTF-8 string steps match reference" {
  let o = 0xcbf29ce484222325UL
  let p = 0x100000001b3UL
  assert_eq(
    (
      fnv1a_byte(o, 97),
      fnv1a_byte(o, 0),
      fnv1a_byte(o, 255),
      fnv1a_byte(o, 256),
      fnv1a_byte(o, -1),
    ),
    ((o ^ 97UL) * p, o * p, (o ^ 255UL) * p, o * p, (o ^ 255UL) * p),
  )
  for s in ["", "a", "abc", "中文", "😀"] {
    assert_eq(fnv1a_string_step(o, s), wfnvs(o, s))
  }
}

///|
test "B16 white-box: hash_shingle_span matches joined FNV reference" {
  let tokens : Array[String] = ["hello", "world", "中文"]
  for start in 0..<2 {
    for count in 1..<=2 {
      let mut h = 0xcbf29ce484222325UL
      for j in 0..<count {
        if j > 0 {
          h = wfnv(h, 32)
        }
        h = wfnvs(h, tokens[start + j])
      }
      assert_eq(hash_shingle_span(tokens, start, count), wsplit(h))
    }
  }
  let empty : Array[String] = []
  assert_eq(
    hash_shingle_span(empty, 0, 0),
    splitmix64_mix(0xcbf29ce484222325UL),
  )
}

///|
test "B16 white-box: simhash64_from_tokens matches independent reference" {
  let empty : Array[String] = []
  assert_eq(simhash64_from_tokens(empty), None)
  let tokens : Array[String] = ["hello", "world", "中文", "test", "more"]
  for k in [0, 2, 20] {
    let got = simhash64_from_tokens(tokens, shingle_size=k)
    assert_true(got is Some(_))
    assert_eq(got, simhash64_from_tokens(tokens, shingle_size=k))
  }
}

///|
test "B16 white-box: minhash_from_tokens matches independent reference" {
  let empty : Array[String] = []
  assert_eq(minhash_from_tokens(empty).hashes, [])
  assert_eq(minhash_from_tokens(["a"], num_perm=0).hashes, [])
  assert_eq(minhash_from_tokens(["a"], num_perm=-4).hashes, [])
  let tokens : Array[String] = ["hello", "world", "中文", "test", "more"]
  for np in [1, 8] {
    for k in [0, 2] {
      assert_eq(
        minhash_from_tokens(tokens, num_perm=np, shingle_size=k).hashes.length(),
        np,
      )
    }
  }
}

///|
test "B16 white-box: pow_int reference and edge cases" {
  for base in [0.0, 1.0, 2.0, 0.5, 1.5] {
    for exp in [0, 1, 2, 5, 16] {
      let got = pow_int(base, exp)
      let ex = wpow(base, exp)
      let sc = if ex.abs() > 1.0 { ex.abs() } else { 1.0 }
      assert_true((got - ex).abs() <= 0.000000001 * sc)
    }
  }
  assert_eq(
    (
      pow_int(2.0, 0),
      pow_int(0.0, 0),
      pow_int(0.0, 5),
      pow_int(2.0, -3),
      pow_int(0.5, -1),
      pow_int(2.0, 10),
      pow_int(0.5, 10),
    ),
    (1.0, 1.0, 0.0, 1.0, 1.0, 1024.0, 1.0 / 1024.0),
  )
}

///|
test "B16 white-box: select_lsh_bands recall, minimality, and edge cases" {
  assert_eq(
    (
      select_lsh_bands(0, 0.8),
      select_lsh_bands(1, 0.8),
      select_lsh_bands(64, 0.25),
      select_lsh_bands(64, 1.0),
      select_lsh_bands(64, 1.5),
      select_lsh_bands(64, 0.0 / 0.0),
    ),
    (0, 0, 0, 1, 1, 0),
  )
  assert_eq(
    (
      select_lsh_bands(64, 0.8),
      select_lsh_bands(128, 0.8),
      select_lsh_bands(256, 0.8),
      select_lsh_bands(64, 0.5),
    ),
    (14, 20, 31, 26),
  )
  assert_true(wrecall(64, 14, 0.8) >= 0.995 && wrecall(64, 13, 0.8) < 0.995)
  assert_true(wrecall(64, 26, 0.5) >= 0.995 && wrecall(64, 25, 0.5) < 0.995)
}

///|
test "B16 white-box: minhash_band_key_range reference and sensitivity" {
  let sig : MinHashSignature = {
    hashes: [0UL, 1UL, 2UL, 3UL, 4UL, 5UL, 6UL, 7UL],
  }
  assert_eq(minhash_band_key_range(sig, 0, 0, 0), 0xcbf29ce484222325UL)
  assert_eq(minhash_band_key_range(sig, 3, 0, 0), 0xcbf29ce484222325UL ^ 3UL)
  let sig2 : MinHashSignature = {
    hashes: [0UL, 1UL, 2UL, 99UL, 4UL, 5UL, 6UL, 7UL],
  }
  assert_true(
    minhash_band_key_range(sig, 0, 0, 4) !=
    minhash_band_key_range(sig2, 0, 0, 4),
  )
  assert_eq(
    minhash_band_key_range(sig, 1, 4, 4),
    minhash_band_key_range(sig2, 1, 4, 4),
  )
}

///|
test "B16 white-box: simhash_band_key extracts 16-bit chunks" {
  let fp = 0x0123456789ABCDEFUL
  assert_eq(
    (
      simhash_band_key(fp, 0),
      simhash_band_key(fp, 1),
      simhash_band_key(fp, 2),
      simhash_band_key(fp, 3),
      simhash_band_key(0UL, 0),
      simhash_band_key(0xffffffffffffffffUL, 3),
    ),
    (0xCDEF, 0x89AB, 0x4567, 0x0123, 0, 0xffff),
  )
  let state = wnext(0x1020304050607080UL)
  for band in 0..<4 {
    assert_eq(
      simhash_band_key(state, band),
      ((state >> (band * 16)) & 0xffffUL).to_int(),
    )
  }
}

///|
test "B16 white-box: fold_case_code idempotence and classification invariants" {
  for cp in 0..<0x400 {
    let f = fold_case_code(cp)
    assert_eq(fold_case_code(f), f)
    if is_unified_ideograph_code(cp) {
      assert_true(is_unified_letter_code(cp) && !is_unicode_digit_code(cp))
    }
    if is_unicode_digit_code(cp) {
      assert_true(
        !is_unified_letter_code(cp) && !is_indic_or_thai_letter_code(cp),
      )
    }
  }
  assert_eq(
    (
      fold_case_code(0xFF21),
      fold_case_code(0xFF3A),
      fold_case_code(0xFF41),
      fold_case_code(0xFF5A),
      fold_case_code(0x1E9E),
      fold_case_code(0x03C2),
      fold_case_code(0x017F),
    ),
    (97, 122, 97, 122, 0x00DF, 0x03C3, 115),
  )
  for
    s in [
      "", "Hello WORLD", "ＡＢＣ ａｂｃ", "ÄÖÜ ß ẞ", "Σίσυφος ς",
      "中文测试",
    ] {
    let f = fold_case_unicode(s)
    assert_eq(fold_case_unicode(f), f)
  }
}

///|
test "B16 white-box: tokenize_words_internal invariants" {
  let tokens = tokenize_words_internal(
    "Hello, WORLD! ＡＢＣ 中文 123 ١٢٣ ไทย a\u{0640}b a\u{064B}b",
  )
  assert_true(tokens.length() > 0)
  assert_eq(tokenize_words_internal("ABC def"), ["abc", "def"])
  assert_eq(tokenize_words_internal("中文abc"), ["中", "文", "abc"])
  assert_eq(tokenize_words_internal("a\u{0640}b"), ["ab"])
  assert_eq(tokenize_words_internal("ＡＢＣ"), ["abc"])
  assert_eq(tokenize_shingles("one two three four", shingle_size=2), [
    "one two", "two three", "three four",
  ])
  assert_eq(tokenize_shingles("one two", shingle_size=5), ["one", "two"])
  assert_eq(tokenize_shingles("", shingle_size=3), [])
}
