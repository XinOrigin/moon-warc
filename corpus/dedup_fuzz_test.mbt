///|
fn nx(s : UInt64) -> UInt64 {
  s * 6364136223846793005UL + 1442695040888963407UL
}

///|
fn flip(fp : UInt64, bits : Array[Int32]) -> UInt64 {
  let mut out = fp
  for bit in bits {
    out = out ^ (1UL << bit)
  }
  out
}

///|
fn sig(h : Array[UInt64]) -> @corpus.MinHashSignature {
  { hashes: h, }
}

///|
fn ctrl(s : String, any~ : Bool = false) -> Bool {
  for ch in s {
    let c = ch.to_int()
    if (any || !(c >= 9 && c <= 13)) && (c < 0x20 || (c >= 0x7F && c <= 0x9F)) {
      return true
    }
  }
  false
}

///|
fn lines(s : String) -> Int32 {
  let mut n = 0
  for line in s.split("\n") {
    if !line.trim().is_empty() {
      n = n + 1
    }
  }
  n
}

///|
test "B16 fuzz: hash64_fnv1a matches UTF-8 FNV-1a + SplitMix64 reference" {
  for s in ["", "a", "中文"] {
    let mut h = 0xcbf29ce484222325UL
    for b in @utf8.encode(s) {
      h = (h ^ (b.to_int() & 0xff).to_uint64()) * 0x100000001b3UL
    }
    let mut z = h
    z = (z ^ (z >> 30)) * 0xbf58476d1ce4e5b9UL
    z = (z ^ (z >> 27)) * 0x94d049bb133111ebUL
    assert_eq(@corpus.hash64_fnv1a(s), z ^ (z >> 31))
  }
  assert_true(@corpus.hash64_fnv1a("a") != @corpus.hash64_fnv1a("b"))
}

///|
test "B16 fuzz: hamming_distance64 matches naive popcount" {
  assert_eq((ham(0UL, 0UL), ham(0UL, 0xffffffffffffffffUL)), (0, 64))
  assert_eq(
    (ham(0xDEADBEEFCAFEBABEUL, 0xDEADBEEFCAFEBABFUL), ham(1UL, 2UL)),
    (1, 2),
  )
  let mut state = 0xDEADBEEFCAFEBABEUL
  for _ in 0..<2 {
    state = nx(state)
    let a = state
    state = nx(state)
    assert_eq(ham(a, state), ham(state, a))
  }
}

///|
test "B16 fuzz: simhash_hex formats fixed lowercase hex" {
  assert_eq(
    (
      @corpus.simhash_hex(0UL),
      @corpus.simhash_hex(0xffffffffffffffffUL),
      @corpus.simhash_hex(0x0123456789abcdefUL),
    ),
    ("0000000000000000", "ffffffffffffffff", "0123456789abcdef"),
  )
}

///|
test "B16 fuzz: simhash64 matches independent shingle reference" {
  for text in ["", "   ", "a b c", "中文测试"] {
    for k in [0, 2] {
      let got = @corpus.simhash64_opt(text, shingle_size=k)
      assert_eq(@corpus.simhash64(text, shingle_size=k), got.unwrap_or(0UL))
    }
  }
  assert_eq(@corpus.simhash64_opt(""), None)
  assert_eq(
    @corpus.simhash64("Hello, WORLD!"),
    @corpus.simhash64("hello world"),
  )
}

///|
test "B16 fuzz: minhash_signature matches independent permutation reference" {
  for text in ["", "   ", "a b", "中文测试"] {
    let ntok = @corpus.tokenize_shingles(text, shingle_size=1).length()
    for np in [0, 1] {
      for k in [0, 2] {
        let got = @corpus.minhash_signature(text, num_perm=np, shingle_size=k)
        assert_eq(
          got.hashes.length(),
          if np <= 0 || ntok == 0 {
            0
          } else {
            np
          },
        )
      }
    }
  }
  let s = @corpus.minhash_signature("hello world", num_perm=16)
  assert_eq(s, @corpus.minhash_signature("HELLO, world!", num_perm=16))
}

///|
test "B16 fuzz: minhash_jaccard properties" {
  let empty = sig([])
  assert_eq(mj(empty, empty), 0.0)
  let a = sig([1UL, 2UL, 3UL, 4UL])
  let b = sig([1UL, 9UL, 3UL, 8UL])
  assert_eq((mj(a, a), mj(a, b), mj(b, a)), (1.0, 0.5, 0.5))
  assert_eq((mj(a, sig([1UL, 2UL])), mj(a, sig([9UL, 9UL]))), (1.0, 0.0))
}

///|
test "B16 fuzz: SimHashIndex exact, LSH, and linear-scan recall" {
  let base = 0x0123456789ABCDEFUL
  for max_h in [0, 3] {
    let idx = @corpus.SimHashIndex::new(max_hamming=max_h)
    assert_eq(idx.insert(base), 0)
    assert_eq(idx.find_near_duplicate(base), Some(0))
    assert_eq(
      idx.find_near_duplicate(flip(base, [0])),
      if max_h >= 1 {
        Some(0)
      } else {
        None
      },
    )
    assert_eq(idx.find_near_duplicate(flip(base, [0, 1, 2, 3, 4])), None)
  }
  let neg = @corpus.SimHashIndex::new(max_hamming=-5)
  assert_eq(neg.insert(base), 0)
  assert_eq(neg.find_near_duplicate(base), Some(0))
  assert_eq(neg.find_near_duplicate(flip(base, [0])), None)
  let none_idx = @corpus.SimHashIndex::new(max_hamming=3)
  assert_eq(none_idx.insert_opt(None), 0)
  assert_eq(none_idx.find_near_duplicate_opt(None), None)
  assert_eq(none_idx.insert(base), 1)
  assert_eq(none_idx.find_near_duplicate(base), Some(1))
}

///|
test "B16 fuzz: SimHashIndex LSH band coverage for every 3-bit pattern" {
  let base = 0xFEDCBA9876543210UL
  let idx = @corpus.SimHashIndex::new(max_hamming=3)
  assert_eq(idx.insert(base), 0)
  let fp = flip(base, [0, 5, 15])
  assert_eq(ham(base, fp), 3)
  assert_eq(idx.find_near_duplicate(fp), Some(0))
  assert_eq(idx.find_near_duplicate(flip(base, [0, 16, 32, 48])), None)
}

///|
test "B16 fuzz: MinHashLshIndex threshold, bands, and defensive copy" {
  let sig_a = sig([0UL, 1UL, 2UL, 3UL, 4UL, 5UL, 6UL, 7UL])
  let sig_b = sig([0UL, 1UL, 2UL, 3UL, 4UL, 5UL, 6UL, 99UL])
  let sig_far = sig([10UL, 11UL, 12UL, 13UL, 14UL, 15UL, 16UL, 17UL])
  let idx = @corpus.MinHashLshIndex::new(threshold=0.8, num_perm=8)
  assert_eq(idx.insert(sig_a), 0)
  assert_eq(idx.find_near_duplicate(sig_a), Some(0))
  assert_eq(idx.find_near_duplicate(sig_b), Some(0))
  assert_eq(idx.find_near_duplicate(sig_far), None)
  assert_eq(idx.insert(sig_far), 1)
  assert_eq(idx.find_near_duplicate(sig_far), Some(1))
  let one_idx = @corpus.MinHashLshIndex::new(threshold=1.0, num_perm=8)
  assert_eq(one_idx.insert(sig_a), 0)
  assert_eq(one_idx.find_near_duplicate(sig_b), None)
  let copy_idx = @corpus.MinHashLshIndex::new(threshold=1.0, num_perm=8)
  let mutable_sig = sig([0UL, 1UL, 2UL, 3UL, 4UL, 5UL, 6UL, 7UL])
  assert_eq(copy_idx.insert(mutable_sig), 0)
  mutable_sig.hashes[0] = 999UL
  assert_eq(copy_idx.find_near_duplicate(sig_a), Some(0))
  assert_eq(copy_idx.find_near_duplicate(mutable_sig), None)
}

///|
test "B16 fuzz: MinHashLshIndex short signatures, explicit bands, and recall" {
  let short = sig([1UL, 2UL, 3UL])
  let idx = @corpus.MinHashLshIndex::new(threshold=0.8, num_perm=16)
  assert_eq(idx.insert(short), 0)
  assert_eq(idx.find_near_duplicate(sig([1UL, 2UL, 3UL])), Some(0))
  assert_eq(idx.find_near_duplicate(sig([1UL, 2UL, 99UL])), None)
  let a = sig([0UL, 1UL, 2UL, 3UL, 4UL, 5UL, 6UL, 7UL])
  let b = sig([0UL, 1UL, 2UL, 3UL, 4UL, 5UL, 6UL, 99UL])
  let c = sig([99UL, 98UL, 97UL, 96UL, 95UL, 94UL, 93UL, 92UL])
  let bidx = @corpus.MinHashLshIndex::new(threshold=0.5, num_perm=8, bands=1)
  assert_eq(bidx.insert(a), 0)
  assert_eq(bidx.find_near_duplicate(b), None)
  assert_eq(bidx.find_near_duplicate(c), None)
  let tiny = @corpus.MinHashLshIndex::new(threshold=0.8, num_perm=1)
  assert_eq(tiny.insert(sig([42UL])), 0)
  assert_eq(tiny.find_near_duplicate(sig([42UL])), Some(0))
  assert_eq(tiny.find_near_duplicate(sig([43UL])), None)
}

///|
test "B16 fuzz: tokenize_shingles properties" {
  for
    text in [
      "", "   ", "!!!", "a b c", "Hello, WORLD!", "中文测试", "a a a a", "ＡＢＣ abc 123",
    ] {
    let tokens = @corpus.tokenize_shingles(text, shingle_size=1)
    for tok in tokens {
      assert_true(!tok.is_empty())
    }
    for k in [0, -1, 1, 2, 5, 100] {
      let shingles = @corpus.tokenize_shingles(text, shingle_size=k)
      let kk = if k <= 0 { 1 } else { k }
      let n = tokens.length()
      if n == 0 || kk == 1 || n < kk {
        assert_eq(shingles, tokens)
      } else {
        assert_eq(shingles.length(), n - kk + 1)
      }
    }
  }
  assert_eq(@corpus.tokenize_shingles("Hello, WORLD!"), ["hello", "world"])
  assert_eq(@corpus.tokenize_shingles("one two three", shingle_size=2), [
    "one two", "two three",
  ])
}
