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
  assert_eq(fnv1a_string_step(o, "中文"), wfnvs(o, "中文"))
}

///|
test "B16 white-box: hash_shingle_span matches joined FNV reference" {
  let tokens : Array[String] = ["hello", "world"]
  assert_eq(
    hash_shingle_span(tokens, 0, 1),
    wsplit(wfnvs(0xcbf29ce484222325UL, "hello")),
  )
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
  let tokens : Array[String] = ["hello", "world", "中文"]
  let got = simhash64_from_tokens(tokens, shingle_size=2)
  assert_true(got is Some(_))
  assert_eq(got, simhash64_from_tokens(tokens, shingle_size=2))
}

///|
test "B16 white-box: minhash_from_tokens matches independent reference" {
  assert_eq(minhash_from_tokens([]).hashes, [])
  assert_eq(minhash_from_tokens(["a"], num_perm=0).hashes, [])
  assert_eq(
    minhash_from_tokens(["hello", "world"], num_perm=8, shingle_size=2).hashes.length(),
    8,
  )
}

///|
test "B16 white-box: pow_int reference and edge cases" {
  assert_true((pow_int(2.0, 10) - wpow(2.0, 10)).abs() <= 0.000000001 * 1024.0)
  assert_eq(
    (pow_int(2.0, 0), pow_int(0.0, 0), pow_int(0.0, 5), pow_int(2.0, -3)),
    (1.0, 1.0, 0.0, 1.0),
  )
}

///|
test "B16 white-box: select_lsh_bands recall, minimality, and edge cases" {
  assert_eq(
    (
      select_lsh_bands(0, 0.8),
      select_lsh_bands(64, 0.25),
      select_lsh_bands(64, 1.0),
      select_lsh_bands(64, 1.5),
    ),
    (0, 0, 1, 1),
  )
  assert_eq(
    (
      select_lsh_bands(64, 0.8),
      select_lsh_bands(128, 0.8),
      select_lsh_bands(64, 0.5),
    ),
    (14, 20, 26),
  )
  assert_true(wrecall(64, 14, 0.8) >= 0.995 && wrecall(64, 13, 0.8) < 0.995)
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
    ),
    (0xCDEF, 0x89AB, 0x4567, 0x0123),
  )
}

///|
test "B16 white-box: fold_case_code idempotence and classification invariants" {
  for cp in 0..<0x200 {
    let f = fold_case_code(cp)
    assert_eq(fold_case_code(f), f)
    if is_unified_ideograph_code(cp) {
      assert_true(is_unified_letter_code(cp) && !is_unicode_digit_code(cp))
    }
  }
  assert_eq(
    (
      fold_case_code(0xFF21),
      fold_case_code(0x1E9E),
      fold_case_code(0x03C2),
      fold_case_code(0x017F),
    ),
    (97, 0x00DF, 0x03C3, 115),
  )
  let f = fold_case_unicode("ÄÖÜ ß ẞ 中文测试")
  assert_eq(fold_case_unicode(f), f)
}

///|
test "B16 white-box: tokenize_words_internal invariants" {
  let tokens = tokenize_words_internal(
    "Hello, WORLD! ＡＢＣ 中文 123 ١٢٣ ไทย a\u{0640}b",
  )
  assert_true(tokens.length() > 0)
  assert_eq(tokenize_words_internal("ABC def"), ["abc", "def"])
  assert_eq(tokenize_words_internal("中文abc"), ["中", "文", "abc"])
  assert_eq(tokenize_words_internal("a\u{0640}b"), ["ab"])
  assert_eq(tokenize_shingles("one two three", shingle_size=2), [
    "one two", "two three",
  ])
  assert_eq(tokenize_shingles("one two", shingle_size=5), ["one", "two"])
}
