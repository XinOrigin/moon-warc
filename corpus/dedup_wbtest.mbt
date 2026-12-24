///|
fn wb16_next(state : UInt64) -> UInt64 {
  state * 6364136223846793005UL + 1442695040888963407UL
}

///|
fn wb16_splitmix(z0 : UInt64) -> UInt64 {
  let mut z = z0
  z = (z ^ (z >> 30)) * 0xbf58476d1ce4e5b9UL
  z = (z ^ (z >> 27)) * 0x94d049bb133111ebUL
  z ^ (z >> 31)
}

///|
fn wb16_fnv_byte(h : UInt64, b : Int32) -> UInt64 {
  (h ^ (b & 0xff).to_uint64()) * 0x100000001b3UL
}

///|
fn wb16_fnv_bytes(h0 : UInt64, s : String) -> UInt64 {
  let mut h = h0
  for b in @utf8.encode(s) {
    h = wb16_fnv_byte(h, b.to_int())
  }
  h
}

///|
fn wb16_shingle_hash_ref(
  tokens : Array[String],
  start : Int32,
  count : Int32,
) -> UInt64 {
  let mut h = 0xcbf29ce484222325UL
  for j in 0..<count {
    if j > 0 {
      h = wb16_fnv_byte(h, 32)
    }
    h = wb16_fnv_bytes(h, tokens[start + j])
  }
  wb16_splitmix(h)
}

///|
fn wb16_simhash_tokens_ref(
  tokens : Array[String],
  shingle_size : Int32,
) -> UInt64? {
  let total = tokens.length()
  if total == 0 {
    return None
  }
  let k = if shingle_size <= 0 { 1 } else { shingle_size }
  let weights : FixedArray[Int32] = FixedArray::make(64, 0)
  let mut min_shingle = 0xffffffffffffffffUL
  if total < k {
    let h = wb16_shingle_hash_ref(tokens, 0, total)
    min_shingle = h
    for bit in 0..<64 {
      if ((h >> bit) & 1UL) == 1UL {
        weights[bit] = weights[bit] + 1
      } else {
        weights[bit] = weights[bit] - 1
      }
    }
  } else {
    let limit = total - k
    for i in 0..<=limit {
      let h = wb16_shingle_hash_ref(tokens, i, k)
      if h < min_shingle {
        min_shingle = h
      }
      for bit in 0..<64 {
        if ((h >> bit) & 1UL) == 1UL {
          weights[bit] = weights[bit] + 1
        } else {
          weights[bit] = weights[bit] - 1
        }
      }
    }
  }
  let tie_hash = wb16_splitmix(min_shingle)
  let mut fp = 0UL
  for bit in 0..<64 {
    if weights[bit] > 0 ||
      (weights[bit] == 0 && ((tie_hash >> bit) & 1UL) == 1UL) {
      fp = fp | (1UL << bit)
    }
  }
  Some(fp)
}

///|
fn wb16_minhash_tokens_ref(
  tokens : Array[String],
  num_perm : Int32,
  shingle_size : Int32,
) -> Array[UInt64] {
  let n = if num_perm <= 0 { 0 } else { num_perm }
  let total = tokens.length()
  if n == 0 || total == 0 {
    return []
  }
  let k = if shingle_size <= 0 { 1 } else { shingle_size }
  let base_hashes : Array[UInt64] = []
  if total < k {
    base_hashes.push(wb16_shingle_hash_ref(tokens, 0, total))
  } else {
    let seen : Map[UInt64, Unit] = Map([])
    let limit = total - k
    for i in 0..<=limit {
      let h = wb16_shingle_hash_ref(tokens, i, k)
      if !seen.contains(h) {
        seen[h] = ()
        base_hashes.push(h)
      }
    }
  }
  let mut seed_state = 0x9e3779b97f4a7c15UL
  let hashes : Array[UInt64] = []
  for _ in 0..<n {
    seed_state = seed_state + 0x9e3779b97f4a7c15UL
    let a = wb16_splitmix(seed_state) | 1UL
    seed_state = seed_state + 0x9e3779b97f4a7c15UL
    let b = wb16_splitmix(seed_state)
    let mut min_val = 0xffffffffffffffffUL
    for h in base_hashes {
      let perm = wb16_splitmix(a * h + b)
      if perm < min_val {
        min_val = perm
      }
    }
    hashes.push(min_val)
  }
  hashes
}

///|
fn wb16_pow_ref(base : Double, exp : Int32) -> Double {
  let mut res = 1.0
  for _ in 0..<exp {
    res = res * base
  }
  res
}

///|
fn wb16_recall_ref(
  num_perm : Int32,
  bands : Int32,
  threshold : Double,
) -> Double {
  let base_r = num_perm / bands
  let rem = num_perm % bands
  let p_miss_long = 1.0 - wb16_pow_ref(threshold, base_r + 1)
  let p_miss_short = 1.0 - wb16_pow_ref(threshold, base_r)
  let miss = wb16_pow_ref(p_miss_long, rem) *
    wb16_pow_ref(p_miss_short, bands - rem)
  1.0 - miss
}

///|
fn wb16_band_key_ref(
  sig : MinHashSignature,
  band : Int32,
  start : Int32,
  rows : Int32,
) -> UInt64 {
  let mut acc = 0xcbf29ce484222325UL ^ band.to_uint64()
  for i in 0..<rows {
    acc = wb16_splitmix(acc ^ sig.hashes[start + i])
  }
  acc
}

///|
fn wb16_random_tokens(
  state : UInt64,
  max_len : Int32,
) -> (Array[String], UInt64) {
  let vocab : Array[String] = [
    "a", "b", "c", "hello", "world", "中文", "中", "文", "123", "١٢٣", "ＡＢＣ",
    "abc", "مرحبا", "привет", "😀", "x",
  ]
  let mut s = state
  let tokens : Array[String] = []
  s = wb16_next(s)
  let len = (s % (max_len + 1).to_uint64()).to_int()
  for _ in 0..<len {
    s = wb16_next(s)
    let idx = (s % vocab.length().to_uint64()).to_int()
    tokens.push(vocab[idx])
  }
  (tokens, s)
}

///|
test "B16 white-box: FNV-1a byte and UTF-8 string steps match reference" {
  let offset = 0xcbf29ce484222325UL
  assert_eq(fnv1a_byte(offset, 97), (offset ^ 97UL) * 0x100000001b3UL)
  assert_eq(fnv1a_byte(offset, 0), offset * 0x100000001b3UL)
  assert_eq(fnv1a_byte(offset, 255), (offset ^ 255UL) * 0x100000001b3UL)
  assert_eq(fnv1a_byte(offset, 256), offset * 0x100000001b3UL)
  assert_eq(fnv1a_byte(offset, -1), (offset ^ 255UL) * 0x100000001b3UL)
  let fixed : Array[String] = [
    "", "a", "abc", "\u{0000}", "\u{007F}", "\u{0080}", "\u{07FF}", "\u{0800}", "\u{FFFF}",
    "\u{10000}", "\u{10FFFF}", "中文", "😀", "ＡＢＣ", "مرحبا",
  ]
  for s in fixed {
    let mut h = offset
    for b in @utf8.encode(s) {
      h = wb16_fnv_byte(h, b.to_int())
    }
    assert_eq(fnv1a_string_step(offset, s), h)
    assert_eq(fnv1a_string_step(offset, s), wb16_fnv_bytes(offset, s))
  }
  let mut state = 0x13579BDF2468ACE0UL
  for _ in 0..<200 {
    let (tokens, next) = wb16_random_tokens(state, 8)
    state = next
    let mut h = offset
    for tok in tokens {
      h = fnv1a_string_step(h, tok)
    }
    let mut href = offset
    for tok in tokens {
      href = wb16_fnv_bytes(href, tok)
    }
    assert_eq(h, href)
  }
}

///|
test "B16 white-box: hash_shingle_span matches joined FNV reference" {
  let mut state = 0x2468ACE013579BDFUL
  for _ in 0..<200 {
    let (tokens, next) = wb16_random_tokens(state, 12)
    state = next
    let total = tokens.length()
    if total == 0 {
      continue
    }
    for start in 0..<total {
      let max_count = total - start
      for count in 1..<=max_count {
        let got = hash_shingle_span(tokens, start, count)
        let expected = wb16_shingle_hash_ref(tokens, start, count)
        assert_eq(got, expected)
        let sb = StringBuilder()
        for j in 0..<count {
          if j > 0 {
            sb.write_char(' ')
          }
          sb.write_string(tokens[start + j])
        }
        assert_eq(got, hash64_fnv1a(sb.to_string()))
      }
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
  assert_eq(simhash64_from_tokens(["a"]), wb16_simhash_tokens_ref(["a"], 3))
  let mut state = 0x0F0E0D0C0B0A0908UL
  for _ in 0..<200 {
    let (tokens, next) = wb16_random_tokens(state, 15)
    state = next
    for k in [0, -2, 1, 2, 3, 5, 20] {
      let got = simhash64_from_tokens(tokens, shingle_size=k)
      let expected = wb16_simhash_tokens_ref(tokens, k)
      assert_eq(got, expected)
    }
  }
  let repeated : Array[String] = ["a", "a", "a", "a", "a"]
  for k in [0, 1, 2, 3, 5, 10] {
    assert_eq(
      simhash64_from_tokens(repeated, shingle_size=k),
      wb16_simhash_tokens_ref(repeated, k),
    )
  }
  let single : Array[String] = ["only"]
  for k in [0, 1, 2, 3, 10] {
    assert_eq(
      simhash64_from_tokens(single, shingle_size=k),
      wb16_simhash_tokens_ref(single, k),
    )
  }
}

///|
test "B16 white-box: minhash_from_tokens matches independent reference" {
  let empty : Array[String] = []
  assert_eq(minhash_from_tokens(empty).hashes, [])
  assert_eq(minhash_from_tokens(["a"], num_perm=0).hashes, [])
  assert_eq(minhash_from_tokens(["a"], num_perm=-4).hashes, [])
  let mut state = 0x8877665544332211UL
  for _ in 0..<150 {
    let (tokens, next) = wb16_random_tokens(state, 15)
    state = next
    for num_perm in [0, 1, 2, 8, 32] {
      for k in [0, -1, 1, 2, 5, 20] {
        let got = minhash_from_tokens(tokens, num_perm~, shingle_size=k)
        let expected = wb16_minhash_tokens_ref(tokens, num_perm, k)
        assert_eq(got.hashes, expected)
      }
    }
  }
  let repeated : Array[String] = ["a", "a", "a", "a", "a"]
  for num_perm in [1, 4, 16] {
    for k in [0, 1, 2, 5, 10] {
      assert_eq(
        minhash_from_tokens(repeated, num_perm~, shingle_size=k).hashes,
        wb16_minhash_tokens_ref(repeated, num_perm, k),
      )
    }
  }
}

///|
test "B16 white-box: pow_int reference and edge cases" {
  let bases : Array[Double] = [0.0, 1.0, 2.0, 0.5, 1.5, 0.8, 0.25, 10.0]
  let exps : Array[Int32] = [0, 1, 2, 3, 4, 5, 8, 16, 31]
  for base in bases {
    for exp in exps {
      let got = pow_int(base, exp)
      let expected = wb16_pow_ref(base, exp)
      let scale = if expected.abs() > 1.0 { expected.abs() } else { 1.0 }
      assert_true((got - expected).abs() <= 0.000000001 * scale)
    }
  }
  assert_eq(pow_int(2.0, 0), 1.0)
  assert_eq(pow_int(0.0, 0), 1.0)
  assert_eq(pow_int(0.0, 5), 0.0)
  assert_eq(pow_int(2.0, -3), 1.0)
  assert_eq(pow_int(0.5, -1), 1.0)
  assert_eq(pow_int(2.0, 10), 1024.0)
  assert_eq(pow_int(0.5, 10), 1.0 / 1024.0)
}

///|
test "B16 white-box: select_lsh_bands recall, minimality, and edge cases" {
  assert_eq(select_lsh_bands(0, 0.8), 0)
  assert_eq(select_lsh_bands(1, 0.8), 0)
  assert_eq(select_lsh_bands(-5, 0.8), 0)
  assert_eq(select_lsh_bands(64, 0.0), 0)
  assert_eq(select_lsh_bands(64, 0.25), 0)
  assert_eq(select_lsh_bands(64, -1.0), 0)
  assert_eq(select_lsh_bands(64, 1.0), 1)
  assert_eq(select_lsh_bands(64, 1.5), 1)
  assert_eq(select_lsh_bands(2, 0.9), 0)
  assert_eq(select_lsh_bands(4, 0.9), 0)
  assert_eq(select_lsh_bands(64, 0.0 / 0.0), 0)
  let perms : Array[Int32] = [2, 3, 4, 8, 16, 32, 64, 128, 256]
  let thresholds : Array[Double] = [
    0.250001, 0.26, 0.3, 0.4, 0.5, 0.6, 0.7, 0.75, 0.8, 0.85, 0.9, 0.95, 0.99, 0.999,
    1.0,
  ]
  for p in perms {
    for t in thresholds {
      let b = select_lsh_bands(p, t)
      if t >= 1.0 {
        assert_eq(b, 1)
      } else if b == 0 {
        let max_bands = p / 2
        for cand in 1..<=max_bands {
          assert_true(wb16_recall_ref(p, cand, t) < 0.995)
        }
      } else {
        assert_true(b >= 1)
        assert_true(b <= p / 2)
        assert_true(p / b >= 2)
        assert_true(wb16_recall_ref(p, b, t) >= 0.995)
        if b > 1 {
          assert_true(wb16_recall_ref(p, b - 1, t) < 0.995)
        }
      }
    }
  }
  assert_eq(select_lsh_bands(64, 0.8), 14)
  assert_eq(select_lsh_bands(128, 0.8), 20)
  assert_eq(select_lsh_bands(256, 0.8), 31)
  assert_eq(select_lsh_bands(64, 0.5), 26)
}

///|
test "B16 white-box: minhash_band_key_range reference and sensitivity" {
  let sig : MinHashSignature = {
    hashes: [
      0UL, 1UL, 2UL, 3UL, 4UL, 5UL, 6UL, 7UL, 8UL, 9UL, 10UL, 11UL, 12UL, 13UL, 14UL,
      15UL,
    ],
  }
  assert_eq(minhash_band_key_range(sig, 0, 0, 0), 0xcbf29ce484222325UL)
  assert_eq(minhash_band_key_range(sig, 3, 0, 0), 0xcbf29ce484222325UL ^ 3UL)
  for band in 0..<4 {
    for rows in [1, 2, 4, 8] {
      let start = band * rows
      if start + rows <= sig.hashes.length() {
        let got = minhash_band_key_range(sig, band, start, rows)
        let expected = wb16_band_key_ref(sig, band, start, rows)
        assert_eq(got, expected)
      }
    }
  }
  let k0 = minhash_band_key_range(sig, 0, 0, 4)
  let k1 = minhash_band_key_range(sig, 1, 0, 4)
  assert_true(k0 != k1)
  let sig2 : MinHashSignature = {
    hashes: [
      0UL, 1UL, 2UL, 99UL, 4UL, 5UL, 6UL, 7UL, 8UL, 9UL, 10UL, 11UL, 12UL, 13UL,
      14UL, 15UL,
    ],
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
  assert_eq(simhash_band_key(fp, 0), 0xCDEF)
  assert_eq(simhash_band_key(fp, 1), 0x89AB)
  assert_eq(simhash_band_key(fp, 2), 0x4567)
  assert_eq(simhash_band_key(fp, 3), 0x0123)
  assert_eq(simhash_band_key(0UL, 0), 0)
  assert_eq(simhash_band_key(0xffffffffffffffffUL, 3), 0xffff)
  let mut state = 0x1020304050607080UL
  for _ in 0..<100 {
    state = wb16_next(state)
    let v = state
    for band in 0..<4 {
      let expected = ((v >> (band * 16)) & 0xffffUL).to_int()
      assert_eq(simhash_band_key(v, band), expected)
      assert_true(simhash_band_key(v, band) >= 0)
      assert_true(simhash_band_key(v, band) <= 0xffff)
    }
  }
}

///|
test "B16 white-box: fold_case_code idempotence and classification invariants" {
  for cp in 0..<0x3000 {
    let folded = fold_case_code(cp)
    assert_eq(fold_case_code(folded), folded)
    if is_unified_ideograph_code(cp) {
      assert_true(is_unified_letter_code(cp))
      assert_true(!is_unicode_digit_code(cp))
    }
    if is_unicode_digit_code(cp) {
      assert_true(!is_unified_letter_code(cp))
      assert_true(!is_indic_or_thai_letter_code(cp))
    }
    if is_indic_or_thai_letter_code(cp) {
      assert_true(is_unified_letter_code(cp))
      assert_true(!is_unicode_digit_code(cp))
    }
  }
  for cp in 0x3000..<0x10000 {
    let folded = fold_case_code(cp)
    assert_eq(fold_case_code(folded), folded)
  }
  for
    cp in [
      0x1E00, 0x1E95, 0x1E9E, 0x1EA0, 0x1EFF, 0xFF21, 0xFF3A, 0xFF41, 0xFF5A, 0x10000,
      0x10FFFF,
    ] {
    let folded = fold_case_code(cp)
    assert_eq(fold_case_code(folded), folded)
  }
  assert_eq(fold_case_code(0xFF21), 97)
  assert_eq(fold_case_code(0xFF3A), 122)
  assert_eq(fold_case_code(0xFF41), 97)
  assert_eq(fold_case_code(0xFF5A), 122)
  assert_eq(fold_case_code(0x1E9E), 0x00DF)
  assert_eq(fold_case_code(0x03C2), 0x03C3)
  assert_eq(fold_case_code(0x017F), 115)
  let samples : Array[String] = [
    "", "Hello WORLD", "ＡＢＣ ａｂｃ", "ÄÖÜ ß ẞ", "Σίσυφος ς",
    "中文测试", "مرحبا", "привет", "123 ١٢٣", "😀", "a\u{0000}b",
  ]
  for s in samples {
    let folded = fold_case_unicode(s)
    assert_eq(fold_case_unicode(folded), folded)
    assert_eq(fold_case_unicode(s), fold_case_unicode(s))
  }
  assert_eq(fold_case_unicode("ＡＢＣ"), "abc")
  assert_eq(fold_case_unicode("ａｂｃ"), "abc")
  assert_eq(fold_case_unicode("ẞ"), "ß")
  assert_eq(fold_case_unicode("ς"), "σ")
  assert_eq(fold_case_unicode("ſ"), "s")
}

///|
test "B16 white-box: tokenize_words_internal invariants" {
  let text = "Hello, WORLD! ＡＢＣ 中文 123 ١٢٣ ไทย a\u{0640}b a\u{064B}b"
  let tokens = tokenize_words_internal(text)
  assert_true(tokens.length() > 0)
  for tok in tokens {
    assert_true(!tok.is_empty())
    for ch in tok {
      let cp = ch.to_int()
      assert_true(
        is_unified_ideograph_code(cp) ||
        is_unicode_digit_code(cp) ||
        is_unified_letter_code(cp),
      )
    }
    assert_eq(tok, fold_case_unicode(tok))
  }
  assert_eq(tokenize_words_internal(""), [])
  assert_eq(tokenize_words_internal(" \t\n\u{3000}"), [])
  assert_eq(tokenize_words_internal("ABC def"), ["abc", "def"])
  assert_eq(tokenize_words_internal("中文abc"), ["中", "文", "abc"])
  assert_eq(tokenize_words_internal("a\u{0640}b"), ["ab"])
  assert_eq(tokenize_words_internal("a\u{064B}b"), ["ab"])
  assert_eq(tokenize_words_internal("a\u{065F}b"), ["ab"])
  assert_eq(tokenize_words_internal("ＡＢＣ"), ["abc"])
  assert_eq(tokenize_words_internal("123 ١٢٣"), ["123", "١٢٣"])
  assert_eq(tokenize_words_internal("a-b_c"), ["a", "b", "c"])
  let shingles = tokenize_shingles("one two three four", shingle_size=2)
  assert_eq(shingles, ["one two", "two three", "three four"])
  assert_eq(tokenize_shingles("one two", shingle_size=5), ["one", "two"])
  assert_eq(tokenize_shingles("one two", shingle_size=0), ["one", "two"])
  assert_eq(tokenize_shingles("one two", shingle_size=-3), ["one", "two"])
  assert_eq(tokenize_shingles("", shingle_size=3), [])
}
