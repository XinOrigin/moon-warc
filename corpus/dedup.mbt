///|
/// Deterministic MinHash signature containing per-permutation minimum 64-bit hashes.
#derive(Eq, Debug)
pub(all) struct MinHashSignature {
  hashes : Array[UInt64]
}

///|
/// 4-Band 16-bit pigeonhole LSH index over 64-bit Charikar SimHash fingerprints.
/// Guarantees zero false negatives whenever `max_hamming <= 3`.
pub struct SimHashIndex {
  priv max_hamming : Int32
  priv fingerprints : Array[UInt64]
  priv bands : Array[Map[Int32, Array[Int32]]]
}

///|
/// Banded LSH index over MinHash signatures for fast near-duplicate candidate retrieval
/// with exact Jaccard threshold verification.
pub struct MinHashLshIndex {
  priv threshold : Double
  priv bands : Int32
  priv rows_per_band : Int32
  priv signatures : Array[MinHashSignature]
  priv tables : Array[Map[UInt64, Array[Int32]]]
}

///|
fn is_ideograph_code(c : Int32) -> Bool {
  (c >= 0x4E00 && c <= 0x9FFF) ||
  (c >= 0x3400 && c <= 0x4DBF) ||
  (c >= 0x3040 && c <= 0x30FF) ||
  (c >= 0xAC00 && c <= 0xD7AF)
}

///|
fn fold_word_char(ch : Char) -> Char? {
  let c = ch.to_int()
  if c >= 65 && c <= 90 {
    (c + 32).to_char()
  } else if (c >= 97 && c <= 122) || (c >= 48 && c <= 57) {
    Some(ch)
  } else if c >= 0x00C0 && c <= 0x00DE && c != 0x00D7 {
    (c + 32).to_char()
  } else if c >= 0x00DF && c <= 0x024F && c != 0x00F7 {
    Some(ch)
  } else if c >= 0x0410 && c <= 0x042F {
    (c + 32).to_char()
  } else if c >= 0x0400 && c <= 0x04FF {
    Some(ch)
  } else if c >= 0x0600 && c <= 0x06FF {
    Some(ch)
  } else {
    None
  }
}

///|
/// Tokenizes text into normalized lowercase alphanumeric/script words plus individual
/// CJK/Hiragana/Katakana/Hangul ideographs, and emits sliding n-gram shingles of
/// length `shingle_size` (falling back to unigrams when fewer than `shingle_size` tokens exist).
pub fn tokenize_shingles(
  text : String,
  shingle_size~ : Int32 = 3,
) -> Array[String] {
  let tokens : Array[String] = []
  let mut word = StringBuilder()
  for ch in text {
    let c = ch.to_int()
    if is_ideograph_code(c) {
      if !word.is_empty() {
        tokens.push(word.to_string())
        word = StringBuilder()
      }
      tokens.push(String::make(1, ch))
    } else {
      match fold_word_char(ch) {
        Some(norm) => word.write_char(norm)
        None =>
          if !word.is_empty() {
            tokens.push(word.to_string())
            word = StringBuilder()
          }
      }
    }
  }
  if !word.is_empty() {
    tokens.push(word.to_string())
  }
  let k = if shingle_size <= 0 { 1 } else { shingle_size }
  let total = tokens.length()
  if total == 0 || k == 1 || total < k {
    return tokens
  }
  let shingles : Array[String] = []
  let limit = total - k
  for i in 0..<=limit {
    let sb = StringBuilder()
    for j in 0..<k {
      if j > 0 {
        sb.write_char(' ')
      }
      sb.write_string(tokens[i + j])
    }
    shingles.push(sb.to_string())
  }
  shingles
}

///|
fn splitmix64_mix(z0 : UInt64) -> UInt64 {
  let mut z = z0
  z = (z ^ (z >> 30)) * 0xbf58476d1ce4e5b9UL
  z = (z ^ (z >> 27)) * 0x94d049bb133111ebUL
  z ^ (z >> 31)
}

///|
fn fnv1a_byte(h : UInt64, b : Int32) -> UInt64 {
  (h ^ (b & 0xff).to_uint64()) * 0x100000001b3UL
}

///|
/// Computes a deterministic 64-bit FNV-1a hash over the UTF-8 encoding of `s`
/// followed by a SplitMix64 avalanche finalizer. Pure `UInt64` integer math ensures
/// bit-identical outputs across `wasm`, `wasm-gc`, `js`, and `native`.
pub fn hash64_fnv1a(s : String) -> UInt64 {
  let mut h = 0xcbf29ce484222325UL
  for ch in s {
    let cp = ch.to_int()
    if cp <= 0x7F {
      h = fnv1a_byte(h, cp)
    } else if cp <= 0x7FF {
      h = fnv1a_byte(h, 0xC0 | (cp >> 6))
      h = fnv1a_byte(h, 0x80 | (cp & 0x3F))
    } else if cp <= 0xFFFF {
      h = fnv1a_byte(h, 0xE0 | (cp >> 12))
      h = fnv1a_byte(h, 0x80 | ((cp >> 6) & 0x3F))
      h = fnv1a_byte(h, 0x80 | (cp & 0x3F))
    } else {
      h = fnv1a_byte(h, 0xF0 | (cp >> 18))
      h = fnv1a_byte(h, 0x80 | ((cp >> 12) & 0x3F))
      h = fnv1a_byte(h, 0x80 | ((cp >> 6) & 0x3F))
      h = fnv1a_byte(h, 0x80 | (cp & 0x3F))
    }
  }
  splitmix64_mix(h)
}

///|
/// Computes a 64-bit Charikar SimHash fingerprint over sliding n-gram shingles.
pub fn simhash64(text : String, shingle_size~ : Int32 = 3) -> UInt64 {
  let shingles = tokenize_shingles(text, shingle_size~)
  if shingles.is_empty() {
    return 0UL
  }
  let weights : FixedArray[Int32] = FixedArray::make(64, 0)
  for sh in shingles {
    let h = hash64_fnv1a(sh)
    for bit in 0..<64 {
      if ((h >> bit) & 1UL) == 1UL {
        weights[bit] = weights[bit] + 1
      } else {
        weights[bit] = weights[bit] - 1
      }
    }
  }
  let mut fp = 0UL
  for bit in 0..<64 {
    if weights[bit] > 0 {
      fp = fp | (1UL << bit)
    }
  }
  fp
}

///|
/// Computes the exact Hamming distance (`0..64`) between two 64-bit fingerprints.
pub fn hamming_distance64(a : UInt64, b : UInt64) -> Int32 {
  let mut x = a ^ b
  x = x - ((x >> 1) & 0x5555555555555555UL)
  x = (x & 0x3333333333333333UL) + ((x >> 2) & 0x3333333333333333UL)
  x = (x + (x >> 4)) & 0x0f0f0f0f0f0f0f0fUL
  (((x * 0x0101010101010101UL) >> 56) & 0xffUL).to_int()
}

///|
/// Formats a 64-bit fingerprint as a fixed 16-character lowercase hexadecimal string.
pub fn simhash_hex(fp : UInt64) -> String {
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
fn simhash_band_key(fp : UInt64, band : Int32) -> Int32 {
  ((fp >> (band * 16)) & 0xffffUL).to_int()
}

///|
/// Creates an empty 4-band SimHash LSH index with maximum Hamming distance `max_hamming`.
pub fn SimHashIndex::new(max_hamming~ : Int32 = 3) -> SimHashIndex {
  let k = if max_hamming < 0 { 0 } else { max_hamming }
  {
    max_hamming: k,
    fingerprints: [],
    bands: [Map([]), Map([]), Map([]), Map([])],
  }
}

///|
/// Searches the index for an existing fingerprint within `max_hamming` bits of `fp`.
/// Uses 4-band 16-bit LSH lookup with zero false negatives when `max_hamming <= 3`,
/// falling back to exact linear scan when `max_hamming > 3`.
pub fn SimHashIndex::find_near_duplicate(
  self : SimHashIndex,
  fp : UInt64,
) -> Int32? {
  if self.max_hamming <= 3 {
    for b in 0..<4 {
      let key = simhash_band_key(fp, b)
      match self.bands[b].get(key) {
        Some(bucket) =>
          for doc_idx in bucket {
            if hamming_distance64(self.fingerprints[doc_idx], fp) <=
              self.max_hamming {
              return Some(doc_idx)
            }
          }
        None => ()
      }
    }
    None
  } else {
    for i in 0..<self.fingerprints.length() {
      if hamming_distance64(self.fingerprints[i], fp) <= self.max_hamming {
        return Some(i)
      }
    }
    None
  }
}

///|
/// Inserts a 64-bit fingerprint into the index and returns its assigned document index.
pub fn SimHashIndex::insert(self : SimHashIndex, fp : UInt64) -> Int32 {
  let idx = self.fingerprints.length()
  self.fingerprints.push(fp)
  for b in 0..<4 {
    let key = simhash_band_key(fp, b)
    match self.bands[b].get(key) {
      Some(bucket) => bucket.push(idx)
      None => self.bands[b][key] = [idx]
    }
  }
  idx
}

///|
/// Returns the number of fingerprints currently stored in the index.
pub fn SimHashIndex::length(self : SimHashIndex) -> Int32 {
  self.fingerprints.length()
}

///|
/// Computes a deterministic `num_perm`-permutation MinHash signature over n-gram shingles
/// using SplitMix64-derived odd universal multipliers `(a_i, b_i)` and pure `UInt64` math.
pub fn minhash_signature(
  text : String,
  num_perm~ : Int32 = 64,
  shingle_size~ : Int32 = 5,
) -> MinHashSignature {
  let n = if num_perm <= 0 { 0 } else { num_perm }
  if n == 0 {
    return { hashes: [], }
  }
  let shingles = tokenize_shingles(text, shingle_size~)
  if shingles.is_empty() {
    return { hashes: [], }
  }
  let base_hashes : Array[UInt64] = []
  for sh in shingles {
    base_hashes.push(hash64_fnv1a(sh))
  }
  let mut seed_state = 0x9e3779b97f4a7c15UL
  let hashes : Array[UInt64] = []
  for _ in 0..<n {
    seed_state = seed_state + 0x9e3779b97f4a7c15UL
    let a = splitmix64_mix(seed_state) | 1UL
    seed_state = seed_state + 0x9e3779b97f4a7c15UL
    let b = splitmix64_mix(seed_state)
    let mut min_val = 0xffffffffffffffffUL
    for h in base_hashes {
      let perm = splitmix64_mix(a * h + b)
      if perm < min_val {
        min_val = perm
      }
    }
    hashes.push(min_val)
  }
  { hashes, }
}

///|
/// Estimates Jaccard similarity (`0.0..1.0`) between two MinHash signatures.
pub fn minhash_jaccard(a : MinHashSignature, b : MinHashSignature) -> Double {
  let n = if a.hashes.length() < b.hashes.length() {
    a.hashes.length()
  } else {
    b.hashes.length()
  }
  if n <= 0 {
    return 0.0
  }
  let mut matches = 0
  for i in 0..<n {
    if a.hashes[i] == b.hashes[i] {
      matches = matches + 1
    }
  }
  matches.to_double() / n.to_double()
}

///|
fn minhash_band_key(
  sig : MinHashSignature,
  band : Int32,
  rows : Int32,
) -> UInt64 {
  let start = band * rows
  let mut acc = 0xcbf29ce484222325UL ^ band.to_uint64()
  for i in 0..<rows {
    acc = splitmix64_mix(acc ^ sig.hashes[start + i])
  }
  acc
}

///|
/// Creates an empty banded MinHash LSH index (default: 8 bands x 8 rows for 64 permutations,
/// exact Jaccard confirmation threshold `0.8`).
pub fn MinHashLshIndex::new(
  threshold~ : Double = 0.8,
  num_perm~ : Int32 = 64,
  bands~ : Int32 = 8,
) -> MinHashLshIndex {
  let p = if num_perm <= 0 { 64 } else { num_perm }
  let b = if bands <= 0 { 1 } else if bands > p { p } else { bands }
  let r = p / b
  let tables : Array[Map[UInt64, Array[Int32]]] = []
  for _ in 0..<b {
    tables.push(Map([]))
  }
  { threshold, bands: b, rows_per_band: r, signatures: [], tables, }
}

///|
/// Searches the LSH index for an existing signature whose exact MinHash Jaccard
/// similarity with `sig` is at least `threshold`.
pub fn MinHashLshIndex::find_near_duplicate(
  self : MinHashLshIndex,
  sig : MinHashSignature,
) -> Int32? {
  if sig.hashes.is_empty() {
    return None
  }
  let required = self.bands * self.rows_per_band
  if sig.hashes.length() < required {
    for i in 0..<self.signatures.length() {
      if minhash_jaccard(self.signatures[i], sig) >= self.threshold {
        return Some(i)
      }
    }
    return None
  }
  let checked : Map[Int32, Bool] = Map([])
  for b in 0..<self.bands {
    let key = minhash_band_key(sig, b, self.rows_per_band)
    match self.tables[b].get(key) {
      Some(bucket) =>
        for doc_idx in bucket {
          if !checked.contains(doc_idx) {
            checked[doc_idx] = true
            if minhash_jaccard(self.signatures[doc_idx], sig) >= self.threshold {
              return Some(doc_idx)
            }
          }
        }
      None => ()
    }
  }
  None
}

///|
/// Inserts a MinHash signature into the LSH index and returns its assigned document index.
pub fn MinHashLshIndex::insert(
  self : MinHashLshIndex,
  sig : MinHashSignature,
) -> Int32 {
  let idx = self.signatures.length()
  self.signatures.push(sig)
  let required = self.bands * self.rows_per_band
  if sig.hashes.length() >= required {
    for b in 0..<self.bands {
      let key = minhash_band_key(sig, b, self.rows_per_band)
      match self.tables[b].get(key) {
        Some(bucket) => bucket.push(idx)
        None => self.tables[b][key] = [idx]
      }
    }
  }
  idx
}

///|
/// Returns the number of signatures currently stored in the index.
pub fn MinHashLshIndex::length(self : MinHashLshIndex) -> Int32 {
  self.signatures.length()
}
