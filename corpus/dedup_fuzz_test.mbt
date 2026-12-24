///|
fn b16_next(state : UInt64) -> UInt64 {
  state * 6364136223846793005UL + 1442695040888963407UL
}

///|
fn b16_splitmix(z0 : UInt64) -> UInt64 {
  let mut z = z0
  z = (z ^ (z >> 30)) * 0xbf58476d1ce4e5b9UL
  z = (z ^ (z >> 27)) * 0x94d049bb133111ebUL
  z ^ (z >> 31)
}

///|
fn b16_fnv_byte(h : UInt64, b : Int32) -> UInt64 {
  (h ^ (b & 0xff).to_uint64()) * 0x100000001b3UL
}

///|
fn b16_fnv_ref(s : String) -> UInt64 {
  let mut h = 0xcbf29ce484222325UL
  for b in @utf8.encode(s) {
    h = b16_fnv_byte(h, b.to_int())
  }
  b16_splitmix(h)
}

///|
fn b16_popcount(x : UInt64) -> Int32 {
  let mut n = 0
  for bit in 0..<64 {
    if ((x >> bit) & 1UL) == 1UL {
      n = n + 1
    }
  }
  n
}

///|
fn b16_hex_ref(fp : UInt64) -> String {
  let sb = StringBuilder()
  for i in 0..<16 {
    let shift = (15 - i) * 4
    let nibble = ((fp >> shift) & 0x0fUL).to_int()
    let ch = if nibble < 10 {
      (48 + nibble).to_char().unwrap()
    } else {
      (97 + nibble - 10).to_char().unwrap()
    }
    sb.write_char(ch)
  }
  sb.to_string()
}

///|
fn b16_shingle_hash(
  tokens : Array[String],
  start : Int32,
  count : Int32,
) -> UInt64 {
  let mut h = 0xcbf29ce484222325UL
  for j in 0..<count {
    if j > 0 {
      h = b16_fnv_byte(h, 32)
    }
    for b in @utf8.encode(tokens[start + j]) {
      h = b16_fnv_byte(h, b.to_int())
    }
  }
  b16_splitmix(h)
}

///|
fn b16_simhash_ref(text : String, shingle_size : Int32) -> UInt64? {
  let tokens = @corpus.tokenize_shingles(text, shingle_size=1)
  let total = tokens.length()
  if total == 0 {
    return None
  }
  let k = if shingle_size <= 0 { 1 } else { shingle_size }
  let weights : FixedArray[Int32] = FixedArray::make(64, 0)
  let mut min_shingle = 0xffffffffffffffffUL
  if total < k {
    let h = b16_shingle_hash(tokens, 0, total)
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
      let h = b16_shingle_hash(tokens, i, k)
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
  let tie_hash = b16_splitmix(min_shingle)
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
fn b16_minhash_ref(
  text : String,
  num_perm : Int32,
  shingle_size : Int32,
) -> Array[UInt64] {
  let tokens = @corpus.tokenize_shingles(text, shingle_size=1)
  let n = if num_perm <= 0 { 0 } else { num_perm }
  let total = tokens.length()
  if n == 0 || total == 0 {
    return []
  }
  let k = if shingle_size <= 0 { 1 } else { shingle_size }
  let base_hashes : Array[UInt64] = []
  if total < k {
    base_hashes.push(b16_shingle_hash(tokens, 0, total))
  } else {
    let seen : Map[UInt64, Unit] = Map([])
    let limit = total - k
    for i in 0..<=limit {
      let h = b16_shingle_hash(tokens, i, k)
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
    let a = b16_splitmix(seed_state) | 1UL
    seed_state = seed_state + 0x9e3779b97f4a7c15UL
    let b = b16_splitmix(seed_state)
    let mut min_val = 0xffffffffffffffffUL
    for h in base_hashes {
      let perm = b16_splitmix(a * h + b)
      if perm < min_val {
        min_val = perm
      }
    }
    hashes.push(min_val)
  }
  hashes
}

///|
fn b16_piece(cp : Int32) -> String {
  match cp.to_char() {
    Some(c) => String::make(1, c)
    None => "?"
  }
}

///|
fn b16_random_text(state : UInt64, max_len : Int32) -> (String, UInt64) {
  let alphabet : Array[Int32] = [
    65, 90, 97, 122, 48, 57, 32, 9, 10, 44, 46, 33, 63, 45, 95, 0x00C4, 0x00E4, 0x03A3,
    0x03C2, 0x03C3, 0x0410, 0x0430, 0x0627, 0x0640, 0x064B, 0x0661, 0x0966, 0x0E50,
    0x4E00, 0x4E2D, 0x3042, 0x30A2, 0xAC00, 0xFF21, 0xFF41, 0x1F600, 0x20000,
  ]
  let mut s = state
  let sb = StringBuilder()
  s = b16_next(s)
  let len = (s % (max_len + 1).to_uint64()).to_int()
  for _ in 0..<len {
    s = b16_next(s)
    let idx = (s % alphabet.length().to_uint64()).to_int()
    sb.write_string(b16_piece(alphabet[idx]))
  }
  (sb.to_string(), s)
}

///|
fn b16_flip_bits(fp : UInt64, bits : Array[Int32]) -> UInt64 {
  let mut out = fp
  for bit in bits {
    out = out ^ (1UL << bit)
  }
  out
}

///|
fn b16_sig(hashes : Array[UInt64]) -> @corpus.MinHashSignature {
  { hashes, }
}

///|
test "B16 fuzz: hash64_fnv1a matches UTF-8 FNV-1a + SplitMix64 reference" {
  let fixed : Array[String] = [
    "", "a", "abc", "hello world", "\u{0000}", "\u{007F}", "\u{0080}", "\u{07FF}",
    "\u{0800}", "\u{FFFF}", "\u{10000}", "\u{10FFFF}", "中文", "😀", "ＡＢＣ",
    "مرحبا", "привет", "a\u{0000}b",
  ]
  for s in fixed {
    assert_eq(@corpus.hash64_fnv1a(s), b16_fnv_ref(s))
  }
  let mut state = 0x0123456789ABCDEFUL
  for _ in 0..<300 {
    let (text, next) = b16_random_text(state, 40)
    state = next
    assert_eq(@corpus.hash64_fnv1a(text), b16_fnv_ref(text))
    assert_eq(@corpus.hash64_fnv1a(text), @corpus.hash64_fnv1a(text))
  }
  assert_true(@corpus.hash64_fnv1a("a") != @corpus.hash64_fnv1a("b"))
  assert_true(@corpus.hash64_fnv1a("") != @corpus.hash64_fnv1a("\u{0000}"))
}

///|
test "B16 fuzz: hamming_distance64 matches naive popcount" {
  let mut state = 0xDEADBEEFCAFEBABEUL
  for _ in 0..<500 {
    state = b16_next(state)
    let a = state
    state = b16_next(state)
    let b = state
    let got = @corpus.hamming_distance64(a, b)
    let expected = b16_popcount(a ^ b)
    assert_eq(got, expected)
    assert_eq(@corpus.hamming_distance64(b, a), expected)
    assert_true(got >= 0)
    assert_true(got <= 64)
  }
  assert_eq(@corpus.hamming_distance64(0UL, 0UL), 0)
  assert_eq(
    @corpus.hamming_distance64(0xffffffffffffffffUL, 0xffffffffffffffffUL),
    0,
  )
  assert_eq(@corpus.hamming_distance64(0UL, 0xffffffffffffffffUL), 64)
  for bit in 0..<64 {
    assert_eq(@corpus.hamming_distance64(0UL, 1UL << bit), 1)
    assert_eq(
      @corpus.hamming_distance64(
        0xffffffffffffffffUL,
        0xffffffffffffffffUL ^ (1UL << bit),
      ),
      1,
    )
  }
}

///|
test "B16 fuzz: simhash_hex formats fixed lowercase hex" {
  assert_eq(@corpus.simhash_hex(0UL), "0000000000000000")
  assert_eq(@corpus.simhash_hex(0xffffffffffffffffUL), "ffffffffffffffff")
  assert_eq(@corpus.simhash_hex(0x0123456789abcdefUL), "0123456789abcdef")
  assert_eq(@corpus.simhash_hex(1UL), "0000000000000001")
  assert_eq(@corpus.simhash_hex(0x8000000000000000UL), "8000000000000000")
  let mut state = 0x1111222233334444UL
  for _ in 0..<200 {
    state = b16_next(state)
    let fp = state
    let hex = @corpus.simhash_hex(fp)
    assert_eq(hex, b16_hex_ref(fp))
    assert_eq(hex.length(), 16)
    for ch in hex {
      let c = ch.to_int()
      assert_true((c >= 48 && c <= 57) || (c >= 97 && c <= 102))
    }
  }
}

///|
test "B16 fuzz: simhash64 matches independent shingle reference" {
  let fixed : Array[String] = [
    "", "   ", "!!!", "a", "a b", "a b c", "a b c d", "Hello world", "hello, WORLD!",
    "中文测试", "a a a a a", "one two three four five six", "ＡＢＣ abc 123",
    "مرحبا بالعالم", "привет мир",
  ]
  for text in fixed {
    for k in [0, -2, 1, 2, 3, 5, 100] {
      let got = @corpus.simhash64_opt(text, shingle_size=k)
      let expected = b16_simhash_ref(text, k)
      assert_eq(got, expected)
      assert_eq(
        @corpus.simhash64(text, shingle_size=k),
        expected.unwrap_or(0UL),
      )
    }
  }
  let mut state = 0x5555AAAA12345678UL
  for _ in 0..<200 {
    let (text, next) = b16_random_text(state, 30)
    state = next
    for k in [0, 1, 2, 3, 5] {
      let got = @corpus.simhash64_opt(text, shingle_size=k)
      let expected = b16_simhash_ref(text, k)
      assert_eq(got, expected)
    }
  }
  assert_eq(@corpus.simhash64_opt(""), None)
  assert_eq(@corpus.simhash64_opt("   \t\n"), None)
  assert_eq(@corpus.simhash64_opt("!!! --- ..."), None)
  assert_eq(@corpus.simhash64(""), 0UL)
  assert_eq(@corpus.simhash64("!!!"), 0UL)
  assert_eq(
    @corpus.simhash64("Hello, WORLD!"),
    @corpus.simhash64("hello world"),
  )
  assert_eq(@corpus.simhash64("ＡＢＣ"), @corpus.simhash64("abc"))
  assert_eq(
    @corpus.simhash64("a b c", shingle_size=1),
    @corpus.simhash64("a b c", shingle_size=0),
  )
  assert_true(
    @corpus.simhash64("alpha beta gamma delta") !=
    @corpus.simhash64("one two three four"),
  )
}

///|
test "B16 fuzz: minhash_signature matches independent permutation reference" {
  let fixed : Array[String] = [
    "", "   ", "!!!", "a", "a b", "a b c d e", "Hello world", "hello, WORLD!", "中文测试",
    "a a a a a", "one two three four five six", "ＡＢＣ abc 123", "مرحبا بالعالم",
    "привет мир",
  ]
  for text in fixed {
    for num_perm in [0, -1, 1, 2, 16, 64] {
      for k in [0, -1, 1, 2, 5, 100] {
        let got = @corpus.minhash_signature(text, num_perm~, shingle_size=k)
        let expected = b16_minhash_ref(text, num_perm, k)
        assert_eq(got.hashes, expected)
      }
    }
  }
  let mut state = 0x777788889999AAAAUL
  for _ in 0..<150 {
    let (text, next) = b16_random_text(state, 30)
    state = next
    for num_perm in [1, 8, 32] {
      for k in [0, 1, 3, 5] {
        let got = @corpus.minhash_signature(text, num_perm~, shingle_size=k)
        let expected = b16_minhash_ref(text, num_perm, k)
        assert_eq(got.hashes, expected)
      }
    }
  }
  assert_eq(@corpus.minhash_signature("", num_perm=64).hashes, [])
  assert_eq(@corpus.minhash_signature("!!!", num_perm=64).hashes, [])
  assert_eq(@corpus.minhash_signature("hello", num_perm=0).hashes, [])
  assert_eq(@corpus.minhash_signature("hello", num_perm=-5).hashes, [])
  let sig = @corpus.minhash_signature("hello world", num_perm=16)
  assert_eq(sig.hashes.length(), 16)
  assert_eq(sig, @corpus.minhash_signature("HELLO, world!", num_perm=16))
  assert_true(sig != @corpus.minhash_signature("different text", num_perm=16))
}

///|
test "B16 fuzz: minhash_jaccard properties" {
  let empty = b16_sig([])
  assert_eq(@corpus.minhash_jaccard(empty, empty), 0.0)
  let a = b16_sig([1UL, 2UL, 3UL, 4UL])
  let b = b16_sig([1UL, 9UL, 3UL, 8UL])
  assert_eq(@corpus.minhash_jaccard(a, a), 1.0)
  assert_eq(@corpus.minhash_jaccard(a, b), 0.5)
  assert_eq(@corpus.minhash_jaccard(b, a), 0.5)
  let c = b16_sig([1UL, 2UL])
  assert_eq(@corpus.minhash_jaccard(a, c), 1.0)
  assert_eq(@corpus.minhash_jaccard(c, a), 1.0)
  let d = b16_sig([9UL, 9UL])
  assert_eq(@corpus.minhash_jaccard(a, d), 0.0)
  assert_eq(@corpus.minhash_jaccard(empty, a), 0.0)
  let mut state = 0xABCDEF0123456789UL
  for _ in 0..<200 {
    let len = ((state >> 8) % 17UL).to_int()
    let arr_a : Array[UInt64] = []
    let arr_b : Array[UInt64] = []
    for _ in 0..<len {
      state = b16_next(state)
      arr_a.push(state % 8UL)
      state = b16_next(state)
      arr_b.push(state % 8UL)
    }
    let sa = b16_sig(arr_a)
    let sb = b16_sig(arr_b)
    let j = @corpus.minhash_jaccard(sa, sb)
    assert_true(j >= 0.0)
    assert_true(j <= 1.0)
    assert_eq(j, @corpus.minhash_jaccard(sb, sa))
    if len == 0 {
      assert_eq(j, 0.0)
    }
  }
}

///|
test "B16 fuzz: SimHashIndex exact, LSH, and linear-scan recall" {
  let base = 0x0123456789ABCDEFUL
  for max_h in [0, 1, 2, 3] {
    let idx = @corpus.SimHashIndex::new(max_hamming=max_h)
    assert_eq(idx.length(), 0)
    assert_eq(idx.insert(base), 0)
    assert_eq(idx.length(), 1)
    assert_eq(idx.find_near_duplicate(base), Some(0))
    for bit in 0..<64 {
      let one = b16_flip_bits(base, [bit])
      let expected = if max_h >= 1 { Some(0) } else { None }
      assert_eq(idx.find_near_duplicate(one), expected)
    }
    if max_h >= 2 {
      assert_eq(idx.find_near_duplicate(b16_flip_bits(base, [0, 63])), Some(0))
    }
    if max_h >= 3 {
      assert_eq(
        idx.find_near_duplicate(b16_flip_bits(base, [0, 17, 63])),
        Some(0),
      )
    }
    let too_far = b16_flip_bits(base, [0, 1, 2, 3, 4])
    assert_eq(idx.find_near_duplicate(too_far), None)
  }
  for max_h in [4, 5, 16, 63, 64, 100] {
    let idx = @corpus.SimHashIndex::new(max_hamming=max_h)
    assert_eq(idx.insert(base), 0)
    let bits : Array[Int32] = []
    for i in 0..<4 {
      bits.push(i * 7)
    }
    assert_eq(idx.find_near_duplicate(b16_flip_bits(base, bits)), Some(0))
    if max_h < 64 {
      let far_bits : Array[Int32] = []
      for i in 0..<65 {
        far_bits.push(i % 64)
      }
      let far = b16_flip_bits(base, far_bits)
      let dist = @corpus.hamming_distance64(base, far)
      if dist > max_h {
        assert_eq(idx.find_near_duplicate(far), None)
      }
    }
  }
  let neg = @corpus.SimHashIndex::new(max_hamming=-5)
  assert_eq(neg.insert(base), 0)
  assert_eq(neg.find_near_duplicate(base), Some(0))
  assert_eq(neg.find_near_duplicate(b16_flip_bits(base, [0])), None)
  let none_idx = @corpus.SimHashIndex::new(max_hamming=3)
  assert_eq(none_idx.insert_opt(None), 0)
  assert_eq(none_idx.length(), 1)
  assert_eq(none_idx.find_near_duplicate_opt(None), None)
  assert_eq(none_idx.find_near_duplicate(base), None)
  assert_eq(none_idx.insert(base), 1)
  assert_eq(none_idx.find_near_duplicate(base), Some(1))
  assert_eq(none_idx.insert(b16_flip_bits(base, [5])), 2)
  assert_eq(none_idx.find_near_duplicate(base), Some(1))
  assert_eq(none_idx.find_near_duplicate_opt(Some(base)), Some(1))
  let dup_idx = @corpus.SimHashIndex::new(max_hamming=0)
  assert_eq(dup_idx.insert(base), 0)
  assert_eq(dup_idx.insert(base), 1)
  assert_eq(dup_idx.find_near_duplicate(base), Some(0))
  let all_idx = @corpus.SimHashIndex::new(max_hamming=64)
  assert_eq(all_idx.insert_opt(None), 0)
  assert_eq(all_idx.insert(base), 1)
  assert_eq(all_idx.find_near_duplicate(0UL), Some(1))
  assert_eq(all_idx.find_near_duplicate(0xffffffffffffffffUL), Some(1))
}

///|
test "B16 fuzz: SimHashIndex LSH band coverage for every 3-bit pattern" {
  let base = 0xFEDCBA9876543210UL
  let idx = @corpus.SimHashIndex::new(max_hamming=3)
  assert_eq(idx.insert(base), 0)
  for b0 in 0..<4 {
    for b1 in b0..<4 {
      for b2 in b1..<4 {
        let bits = [b0 * 16, b1 * 16 + 5, b2 * 16 + 15]
        let fp = b16_flip_bits(base, bits)
        assert_eq(@corpus.hamming_distance64(base, fp), 3)
        assert_eq(idx.find_near_duplicate(fp), Some(0))
      }
    }
  }
  for band in 0..<4 {
    let bits = [band * 16, band * 16 + 1, band * 16 + 2]
    assert_eq(idx.find_near_duplicate(b16_flip_bits(base, bits)), Some(0))
  }
  let four = b16_flip_bits(base, [0, 16, 32, 48])
  assert_eq(@corpus.hamming_distance64(base, four), 4)
  assert_eq(idx.find_near_duplicate(four), None)
}

///|
test "B16 fuzz: MinHashLshIndex threshold, bands, and defensive copy" {
  let sig_a = b16_sig([0UL, 1UL, 2UL, 3UL, 4UL, 5UL, 6UL, 7UL])
  let sig_b = b16_sig([0UL, 1UL, 2UL, 3UL, 4UL, 5UL, 6UL, 99UL])
  let sig_c = b16_sig([0UL, 1UL, 2UL, 3UL, 4UL, 5UL, 6UL, 7UL])
  let idx = @corpus.MinHashLshIndex::new(threshold=0.8, num_perm=8)
  assert_eq(idx.length(), 0)
  assert_eq(idx.insert(sig_a), 0)
  assert_eq(idx.length(), 1)
  assert_eq(idx.find_near_duplicate(sig_a), Some(0))
  assert_eq(idx.find_near_duplicate(sig_c), Some(0))
  assert_eq(idx.find_near_duplicate(sig_b), Some(0))
  let sig_far = b16_sig([10UL, 11UL, 12UL, 13UL, 14UL, 15UL, 16UL, 17UL])
  assert_eq(idx.find_near_duplicate(sig_far), None)
  assert_eq(idx.insert(sig_far), 1)
  assert_eq(idx.find_near_duplicate(sig_far), Some(1))
  let empty = b16_sig([])
  assert_eq(idx.insert(empty), 2)
  assert_eq(idx.length(), 3)
  assert_eq(idx.find_near_duplicate(empty), None)
  let nan_idx = @corpus.MinHashLshIndex::new(threshold=0.0 / 0.0, num_perm=8)
  assert_eq(nan_idx.insert(sig_a), 0)
  assert_eq(nan_idx.find_near_duplicate(sig_a), Some(0))
  let zero_idx = @corpus.MinHashLshIndex::new(threshold=0.0, num_perm=8)
  assert_eq(zero_idx.insert(empty), 0)
  assert_eq(zero_idx.insert(sig_a), 1)
  assert_eq(zero_idx.find_near_duplicate(empty), None)
  assert_eq(zero_idx.find_near_duplicate(sig_far), Some(1))
  let one_idx = @corpus.MinHashLshIndex::new(threshold=1.0, num_perm=8)
  assert_eq(one_idx.insert(sig_a), 0)
  assert_eq(one_idx.find_near_duplicate(sig_c), Some(0))
  assert_eq(one_idx.find_near_duplicate(sig_b), None)
  let neg_idx = @corpus.MinHashLshIndex::new(threshold=-2.0, num_perm=8)
  assert_eq(neg_idx.insert(sig_a), 0)
  assert_eq(neg_idx.find_near_duplicate(sig_far), Some(0))
  let high_idx = @corpus.MinHashLshIndex::new(threshold=2.0, num_perm=8)
  assert_eq(high_idx.insert(sig_a), 0)
  assert_eq(high_idx.find_near_duplicate(sig_c), Some(0))
  assert_eq(high_idx.find_near_duplicate(sig_b), None)
  let copy_idx = @corpus.MinHashLshIndex::new(threshold=1.0, num_perm=8)
  let mutable_sig = b16_sig([0UL, 1UL, 2UL, 3UL, 4UL, 5UL, 6UL, 7UL])
  assert_eq(copy_idx.insert(mutable_sig), 0)
  mutable_sig.hashes[0] = 999UL
  assert_eq(copy_idx.find_near_duplicate(sig_a), Some(0))
  assert_eq(copy_idx.find_near_duplicate(mutable_sig), None)
}

///|
test "B16 fuzz: MinHashLshIndex short signatures, explicit bands, and recall" {
  let short = b16_sig([1UL, 2UL, 3UL])
  let short_same = b16_sig([1UL, 2UL, 3UL])
  let short_diff = b16_sig([1UL, 2UL, 99UL])
  let idx = @corpus.MinHashLshIndex::new(threshold=0.8, num_perm=16)
  assert_eq(idx.insert(short), 0)
  assert_eq(idx.find_near_duplicate(short_same), Some(0))
  assert_eq(idx.find_near_duplicate(short_diff), None)
  let full = b16_sig([1UL, 2UL, 3UL, 4UL, 5UL, 6UL, 7UL, 8UL])
  assert_eq(idx.find_near_duplicate(full), Some(0))
  let full_diff = b16_sig([9UL, 9UL, 9UL, 4UL, 5UL, 6UL, 7UL, 8UL])
  assert_eq(idx.find_near_duplicate(full_diff), None)
  for bands in [-3, 0, 1, 2, 4, 100] {
    let bidx = @corpus.MinHashLshIndex::new(threshold=0.5, num_perm=16, bands~)
    let a = b16_sig([
      0UL, 1UL, 2UL, 3UL, 4UL, 5UL, 6UL, 7UL, 8UL, 9UL, 10UL, 11UL, 12UL, 13UL, 14UL,
      15UL,
    ])
    let b = b16_sig([
      0UL, 1UL, 2UL, 3UL, 4UL, 5UL, 6UL, 7UL, 8UL, 9UL, 10UL, 11UL, 12UL, 13UL, 14UL,
      99UL,
    ])
    let c = b16_sig([
      99UL, 98UL, 97UL, 96UL, 95UL, 94UL, 93UL, 92UL, 91UL, 90UL, 89UL, 88UL, 87UL,
      86UL, 85UL, 84UL,
    ])
    assert_eq(bidx.insert(a), 0)
    assert_eq(bidx.find_near_duplicate(a), Some(0))
    if bands == 1 {
      assert_eq(bidx.find_near_duplicate(b), None)
    } else {
      assert_eq(bidx.find_near_duplicate(b), Some(0))
    }
    assert_eq(bidx.find_near_duplicate(c), None)
    assert_eq(bidx.insert(c), 1)
    assert_eq(bidx.find_near_duplicate(c), Some(1))
  }
  let tiny = @corpus.MinHashLshIndex::new(threshold=0.8, num_perm=1)
  let t1 = b16_sig([42UL])
  let t2 = b16_sig([43UL])
  assert_eq(tiny.insert(t1), 0)
  assert_eq(tiny.find_near_duplicate(t1), Some(0))
  assert_eq(tiny.find_near_duplicate(t2), None)
  let low = @corpus.MinHashLshIndex::new(threshold=0.25, num_perm=16)
  let la = b16_sig([
    0UL, 1UL, 2UL, 3UL, 4UL, 5UL, 6UL, 7UL, 8UL, 9UL, 10UL, 11UL, 12UL, 13UL, 14UL,
    15UL,
  ])
  let lb = b16_sig([
    0UL, 1UL, 2UL, 3UL, 99UL, 98UL, 97UL, 96UL, 95UL, 94UL, 93UL, 92UL, 91UL, 90UL,
    89UL, 88UL,
  ])
  assert_eq(low.insert(la), 0)
  assert_eq(low.find_near_duplicate(lb), Some(0))
  let zero_perm = @corpus.MinHashLshIndex::new(threshold=0.8, num_perm=0)
  assert_eq(zero_perm.insert(la), 0)
  assert_eq(zero_perm.find_near_duplicate(la), Some(0))
  assert_eq(zero_perm.find_near_duplicate(lb), None)
}

///|
test "B16 fuzz: tokenize_shingles properties" {
  let fixed : Array[String] = [
    "", "   ", "!!!", "a", "a b", "a b c", "a b c d", "Hello, WORLD!", "中文测试",
    "a a a a", "ＡＢＣ abc 123", "a\u{0640}b", "a\u{064B}b", "مرحبا بالعالم",
    "привет мир", "😀 emoji test",
  ]
  for text in fixed {
    let tokens = @corpus.tokenize_shingles(text, shingle_size=1)
    for tok in tokens {
      assert_true(!tok.is_empty())
      for ch in tok {
        let cp = ch.to_int()
        assert_true(
          (cp >= 48 && cp <= 57) ||
          (cp >= 65 && cp <= 90) ||
          (cp >= 97 && cp <= 122) ||
          cp >= 0x80,
        )
      }
    }
    for k in [0, -1, 1, 2, 3, 5, 100] {
      let shingles = @corpus.tokenize_shingles(text, shingle_size=k)
      let kk = if k <= 0 { 1 } else { k }
      let n = tokens.length()
      if n == 0 || kk == 1 || n < kk {
        assert_eq(shingles, tokens)
      } else {
        assert_eq(shingles.length(), n - kk + 1)
        for i in 0..<shingles.length() {
          let sb = StringBuilder()
          for j in 0..<kk {
            if j > 0 {
              sb.write_char(' ')
            }
            sb.write_string(tokens[i + j])
          }
          assert_eq(shingles[i], sb.to_string())
        }
      }
    }
  }
  assert_eq(@corpus.tokenize_shingles("Hello, WORLD!"), ["hello", "world"])
  assert_eq(@corpus.tokenize_shingles("中文abc", shingle_size=1), [
    "中", "文", "abc",
  ])
  assert_eq(@corpus.tokenize_shingles("a\u{0640}b"), ["ab"])
  assert_eq(@corpus.tokenize_shingles("a\u{064B}b"), ["ab"])
  assert_eq(@corpus.tokenize_shingles("ＡＢＣ"), ["abc"])
  assert_eq(@corpus.tokenize_shingles("123 ١٢٣"), ["123", "١٢٣"])
  assert_eq(@corpus.tokenize_shingles("one two three", shingle_size=2), [
    "one two", "two three",
  ])
  assert_eq(@corpus.tokenize_shingles("one two", shingle_size=5), ["one", "two"])
  assert_eq(@corpus.tokenize_shingles("one two", shingle_size=0), ["one", "two"])
}
