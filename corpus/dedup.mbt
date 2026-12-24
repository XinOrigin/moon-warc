///|
/// Deterministic MinHash signature containing per-permutation minimum 64-bit hashes.
#derive(Eq, Debug)
pub(all) struct MinHashSignature {
  hashes : Array[UInt64]
}

///|
/// 4-Band 16-bit pigeonhole LSH index over 64-bit Charikar SimHash fingerprints.
/// Guarantees zero false negatives whenever `max_hamming <= 3`, while safely ignoring
/// `None` fingerprints without breaking document-index alignment.
struct SimHashIndex {
  max_hamming : Int32
  fingerprints : Array[UInt64?]
  bands : Array[Map[Int32, Array[Int32]]]
}

///|
/// Dynamic banded LSH index over MinHash signatures for fast near-duplicate candidate
/// retrieval with exact Jaccard threshold verification, full tail-permutation coverage,
/// and short-signature symmetry.
struct MinHashLshIndex {
  threshold : Double
  num_perm : Int32
  bands : Int32
  use_lsh : Bool
  signatures : Array[MinHashSignature]
  short_indices : Array[Int32]
  tables : Array[Map[UInt64, Array[Int32]]]
}

///|
fn is_unified_ideograph_code(cp : Int32) -> Bool {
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
fn is_unicode_digit_code(cp : Int32) -> Bool {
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
fn is_indic_or_thai_letter_code(cp : Int32) -> Bool {
  if cp >= 0x0900 && cp <= 0x0D7F {
    !is_unicode_digit_code(cp)
  } else if cp >= 0x0E00 && cp <= 0x0E7F {
    !is_unicode_digit_code(cp)
  } else {
    false
  }
}

///|
fn is_unified_letter_code(cp : Int32) -> Bool {
  (cp >= 65 && cp <= 90) ||
  (cp >= 97 && cp <= 122) ||
  (cp >= 0x00C0 && cp <= 0x00FF && cp != 0x00D7 && cp != 0x00F7) ||
  (cp >= 0x0100 && cp <= 0x024F) ||
  (cp >= 0x1E00 && cp <= 0x1EFF) ||
  (cp >= 0x0370 && cp <= 0x0373) ||
  (cp >= 0x0376 && cp <= 0x0377) ||
  (cp >= 0x037A && cp <= 0x037D) ||
  cp == 0x037F ||
  cp == 0x0386 ||
  (cp >= 0x0388 && cp <= 0x038A) ||
  cp == 0x038C ||
  (cp >= 0x038E && cp <= 0x03A1) ||
  (cp >= 0x03A3 && cp <= 0x03F5) ||
  (cp >= 0x03F7 && cp <= 0x03FF) ||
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
  is_indic_or_thai_letter_code(cp) ||
  (cp >= 0xAC00 && cp <= 0xD7AF) ||
  (cp >= 0x1100 && cp <= 0x11FF) ||
  (cp >= 0x3130 && cp <= 0x318F) ||
  (cp >= 0xFF21 && cp <= 0xFF3A) ||
  (cp >= 0xFF41 && cp <= 0xFF5A) ||
  is_unified_ideograph_code(cp)
}

///|
fn fold_case_code(cp : Int32) -> Int32 {
  if cp >= 65 && cp <= 90 {
    cp + 32
  } else if cp >= 0x00C0 && cp <= 0x00DE && cp != 0x00D7 {
    cp + 32
  } else if cp == 0x0130 {
    105
  } else if cp >= 0x0100 && cp <= 0x0137 && (cp & 1) == 0 {
    cp + 1
  } else if cp >= 0x0139 && cp <= 0x0148 && (cp & 1) == 1 {
    cp + 1
  } else if cp >= 0x014A && cp <= 0x0177 && (cp & 1) == 0 {
    cp + 1
  } else if cp == 0x0178 {
    0x00FF
  } else if cp >= 0x0179 && cp <= 0x017E && (cp & 1) == 1 {
    cp + 1
  } else if cp == 0x017F {
    115
  } else if cp == 0x01A0 || cp == 0x01AF {
    cp + 1
  } else if cp >= 0x01CD && cp <= 0x01DC && (cp & 1) == 1 {
    cp + 1
  } else if cp >= 0x01DE && cp <= 0x01EF && (cp & 1) == 0 {
    cp + 1
  } else if cp >= 0x01F8 && cp <= 0x021F && (cp & 1) == 0 {
    cp + 1
  } else if cp >= 0x0222 && cp <= 0x0233 && (cp & 1) == 0 {
    cp + 1
  } else if cp >= 0x0246 && cp <= 0x024F && (cp & 1) == 0 {
    cp + 1
  } else if cp >= 0x0391 && cp <= 0x03A1 {
    cp + 32
  } else if cp >= 0x03A3 && cp <= 0x03AB {
    cp + 32
  } else if cp == 0x0386 {
    0x03AC
  } else if cp >= 0x0388 && cp <= 0x038A {
    cp + 0x25
  } else if cp == 0x038C {
    0x03CC
  } else if cp == 0x038E || cp == 0x038F {
    cp + 0x3F
  } else if cp == 0x03C2 {
    0x03C3
  } else if cp >= 0x0410 && cp <= 0x042F {
    cp + 32
  } else if cp >= 0x0400 && cp <= 0x040F {
    cp + 0x50
  } else if cp >= 0x1E00 && cp <= 0x1E95 && (cp & 1) == 0 {
    cp + 1
  } else if cp >= 0x1EA0 && cp <= 0x1EFF && (cp & 1) == 0 {
    cp + 1
  } else if cp == 0x1E9E {
    0x00DF
  } else if cp >= 0xFF21 && cp <= 0xFF3A {
    cp - 0xFF21 + 97
  } else if cp >= 0xFF41 && cp <= 0xFF5A {
    cp - 0xFF41 + 97
  } else {
    cp
  }
}

///|
fn fold_case_unicode(s : String) -> String {
  let sb = StringBuilder()
  for ch in s {
    let folded = fold_case_code(ch.to_int())
    match folded.to_char() {
      Some(c) => sb.write_char(c)
      None => sb.write_char(ch)
    }
  }
  sb.to_string()
}

///|
fn tokenize_words_internal(text : String) -> Array[String] {
  let tokens : Array[String] = []
  let mut word = StringBuilder()
  for ch in text {
    let cp = ch.to_int()
    if is_unified_ideograph_code(cp) {
      if !word.is_empty() {
        tokens.push(word.to_string())
        word = StringBuilder()
      }
      tokens.push(String::make(1, ch))
    } else if cp == 0x0640 || (cp >= 0x064B && cp <= 0x065F) {
      continue
    } else if is_unicode_digit_code(cp) || is_unified_letter_code(cp) {
      let folded = fold_case_code(cp)
      match folded.to_char() {
        Some(norm) => word.write_char(norm)
        None => word.write_char(ch)
      }
    } else if !word.is_empty() {
      tokens.push(word.to_string())
      word = StringBuilder()
    }
  }
  if !word.is_empty() {
    tokens.push(word.to_string())
  }
  tokens
}

///|
/// Tokenizes text into normalized lowercase multilingual script words plus individual
/// unsegmented CJK/Hiragana/Katakana ideographs, and emits sliding n-gram shingles of
/// length `shingle_size` (falling back to unigrams when fewer than `shingle_size` tokens exist).
pub fn tokenize_shingles(
  text : String,
  shingle_size~ : Int32 = 3,
) -> Array[String] {
  let tokens = tokenize_words_internal(text)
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
fn fnv1a_string_step(h0 : UInt64, s : String) -> UInt64 {
  let mut h = h0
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
  h
}

///|
/// Computes a deterministic 64-bit FNV-1a hash over the UTF-8 encoding of `s`
/// followed by a SplitMix64 avalanche finalizer. Pure `UInt64` integer math ensures
/// bit-identical outputs across `wasm`, `wasm-gc`, `js`, and `native`.
pub fn hash64_fnv1a(s : String) -> UInt64 {
  splitmix64_mix(fnv1a_string_step(0xcbf29ce484222325UL, s))
}

///|
fn hash_shingle_span(
  tokens : Array[String],
  start : Int32,
  count : Int32,
) -> UInt64 {
  let mut h = 0xcbf29ce484222325UL
  for j in 0..<count {
    if j > 0 {
      h = fnv1a_byte(h, 32)
    }
    h = fnv1a_string_step(h, tokens[start + j])
  }
  splitmix64_mix(h)
}

///|
fn simhash64_from_tokens(
  tokens : Array[String],
  shingle_size~ : Int32 = 3,
) -> UInt64? {
  let total = tokens.length()
  if total == 0 {
    return None
  }
  let k = if shingle_size <= 0 { 1 } else { shingle_size }
  let weights : FixedArray[Int32] = FixedArray::make(64, 0)
  let mut min_shingle = 0xffffffffffffffffUL
  if total < k {
    let h = hash_shingle_span(tokens, 0, total)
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
      let h = hash_shingle_span(tokens, i, k)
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
  let tie_hash = splitmix64_mix(min_shingle)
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
/// Computes an optional 64-bit Charikar SimHash fingerprint over sliding n-gram shingles,
/// returning `None` when `text` contains no indexable tokens.
pub fn simhash64_opt(text : String, shingle_size~ : Int32 = 3) -> UInt64? {
  simhash64_from_tokens(tokenize_words_internal(text), shingle_size~)
}

///|
/// Computes a 64-bit Charikar SimHash fingerprint over sliding n-gram shingles
/// (returning `0UL` when `text` contains no indexable tokens).
pub fn simhash64(text : String, shingle_size~ : Int32 = 3) -> UInt64 {
  simhash64_opt(text, shingle_size~).unwrap_or(0UL)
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
/// Creates an empty SimHash index with maximum Hamming distance `max_hamming`.
/// Allocates 4-band 16-bit LSH tables only when `max_hamming <= 3`.
pub fn SimHashIndex::new(max_hamming~ : Int32 = 3) -> SimHashIndex {
  let k = if max_hamming < 0 { 0 } else { max_hamming }
  let bands : Array[Map[Int32, Array[Int32]]] = if k <= 3 {
    [Map([]), Map([]), Map([]), Map([])]
  } else {
    []
  }
  { max_hamming: k, fingerprints: [], bands, }
}

///|
/// Searches the index for an existing non-`None` fingerprint within `max_hamming` bits
/// of `fp`. Returns `None` immediately when `fp` is `None`.
pub fn SimHashIndex::find_near_duplicate_opt(
  self : SimHashIndex,
  fp : UInt64?,
) -> Int32? {
  let target = match fp {
    Some(v) => v
    None => return None
  }
  if self.max_hamming <= 3 {
    for b in 0..<4 {
      let key = simhash_band_key(target, b)
      match self.bands[b].get(key) {
        Some(bucket) =>
          for doc_idx in bucket {
            match self.fingerprints[doc_idx] {
              Some(existing) =>
                if hamming_distance64(existing, target) <= self.max_hamming {
                  return Some(doc_idx)
                }
              None => ()
            }
          }
        None => ()
      }
    }
    None
  } else {
    for i in 0..<self.fingerprints.length() {
      match self.fingerprints[i] {
        Some(existing) =>
          if hamming_distance64(existing, target) <= self.max_hamming {
            return Some(i)
          }
        None => ()
      }
    }
    None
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
  self.find_near_duplicate_opt(Some(fp))
}

///|
/// Inserts an optional 64-bit fingerprint into the index and returns its assigned
/// document index. `None` occupies its slot without entering any LSH band bucket.
pub fn SimHashIndex::insert_opt(self : SimHashIndex, fp : UInt64?) -> Int32 {
  let idx = self.fingerprints.length()
  self.fingerprints.push(fp)
  match fp {
    Some(v) =>
      if self.max_hamming <= 3 {
        for b in 0..<4 {
          let key = simhash_band_key(v, b)
          match self.bands[b].get(key) {
            Some(bucket) => bucket.push(idx)
            None => self.bands[b][key] = [idx]
          }
        }
      }
    None => ()
  }
  idx
}

///|
/// Inserts a 64-bit fingerprint into the index and returns its assigned document index.
pub fn SimHashIndex::insert(self : SimHashIndex, fp : UInt64) -> Int32 {
  self.insert_opt(Some(fp))
}

///|
/// Returns the number of document slots currently stored in the index.
pub fn SimHashIndex::length(self : SimHashIndex) -> Int32 {
  self.fingerprints.length()
}

///|
fn minhash_from_tokens(
  tokens : Array[String],
  num_perm~ : Int32 = 64,
  shingle_size~ : Int32 = 5,
) -> MinHashSignature {
  let n = if num_perm <= 0 { 0 } else { num_perm }
  let total = tokens.length()
  if n == 0 || total == 0 {
    return { hashes: [], }
  }
  let k = if shingle_size <= 0 { 1 } else { shingle_size }
  let base_hashes : Array[UInt64] = []
  if total < k {
    base_hashes.push(hash_shingle_span(tokens, 0, total))
  } else {
    let seen : Map[UInt64, Unit] = Map([])
    let limit = total - k
    for i in 0..<=limit {
      let h = hash_shingle_span(tokens, i, k)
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
/// Computes a deterministic `num_perm`-permutation MinHash signature over n-gram shingles
/// using SplitMix64-derived odd universal multipliers `(a_i, b_i)` and pure `UInt64` math.
pub fn minhash_signature(
  text : String,
  num_perm~ : Int32 = 64,
  shingle_size~ : Int32 = 5,
) -> MinHashSignature {
  minhash_from_tokens(tokenize_words_internal(text), num_perm~, shingle_size~)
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
fn pow_int(base : Double, exp : Int32) -> Double {
  let mut res = 1.0
  let mut b = base
  let mut e = exp
  while e > 0 {
    if (e & 1) == 1 {
      res = res * b
    }
    b = b * b
    e = e >> 1
  }
  res
}

///|
/// Selects the smallest band count `b` with `rows_per_band >= 2` achieving >= 99.5%
/// theoretical recall at `threshold`. Returns `0` when no `r >= 2` configuration
/// satisfies the recall target (e.g., low thresholds or tiny `num_perm`), causing
/// `MinHashLshIndex` to fall back safely to exact linear scan instead of creating
/// degenerate `r = 1` single-row buckets.
fn select_lsh_bands(num_perm : Int32, threshold : Double) -> Int32 {
  if num_perm < 2 || threshold <= 0.25 {
    return 0
  }
  if threshold >= 1.0 {
    return 1
  }
  let max_bands = num_perm / 2
  for b in 1..<=max_bands {
    let base_r = num_perm / b
    let rem = num_perm % b
    let p_miss_long = 1.0 - pow_int(threshold, base_r + 1)
    let p_miss_short = 1.0 - pow_int(threshold, base_r)
    let miss = pow_int(p_miss_long, rem) * pow_int(p_miss_short, b - rem)
    if 1.0 - miss >= 0.995 {
      return b
    }
  }
  0
}

///|
fn minhash_band_key_range(
  sig : MinHashSignature,
  band : Int32,
  start : Int32,
  rows : Int32,
) -> UInt64 {
  let mut acc = 0xcbf29ce484222325UL ^ band.to_uint64()
  for i in 0..<rows {
    acc = splitmix64_mix(acc ^ sig.hashes[start + i])
  }
  acc
}

///|
/// Creates an empty banded MinHash LSH index with threshold sanitization and
/// automatic high-recall band tuning when `bands <= 0` (the default).
pub fn MinHashLshIndex::new(
  threshold~ : Double = 0.8,
  num_perm~ : Int32 = 64,
  bands~ : Int32 = 0,
) -> MinHashLshIndex {
  let clean_threshold = if threshold.is_nan() {
    0.8
  } else if threshold < 0.0 {
    0.0
  } else if threshold > 1.0 {
    1.0
  } else {
    threshold
  }
  let p = if num_perm <= 0 { 64 } else { num_perm }
  let (b, use_lsh) = if clean_threshold <= 0.0 {
    (0, false)
  } else if bands > 0 {
    let max_bands = p / 2
    let clamped = if bands > max_bands { max_bands } else { bands }
    if clamped <= 0 {
      (0, false)
    } else {
      (clamped, true)
    }
  } else {
    let auto_b = select_lsh_bands(p, clean_threshold)
    if auto_b <= 0 {
      (0, false)
    } else {
      (auto_b, true)
    }
  }
  let tables : Array[Map[UInt64, Array[Int32]]] = []
  if use_lsh {
    for _ in 0..<b {
      tables.push(Map([]))
    }
  }
  {
    threshold: clean_threshold,
    num_perm: p,
    bands: b,
    use_lsh,
    signatures: [],
    short_indices: [],
    tables,
  }
}

///|
/// Searches the LSH index for an existing non-empty signature whose exact MinHash Jaccard
/// similarity with `sig` is at least `threshold`.
pub fn MinHashLshIndex::find_near_duplicate(
  self : MinHashLshIndex,
  sig : MinHashSignature,
) -> Int32? {
  if sig.hashes.is_empty() {
    return None
  }
  if !self.use_lsh ||
    self.threshold <= 0.0 ||
    sig.hashes.length() < self.num_perm {
    for i in 0..<self.signatures.length() {
      if !self.signatures[i].hashes.is_empty() &&
        minhash_jaccard(self.signatures[i], sig) >= self.threshold {
        return Some(i)
      }
    }
    return None
  }
  let checked : Map[Int32, Bool] = Map([])
  let base_r = self.num_perm / self.bands
  let rem = self.num_perm % self.bands
  for b in 0..<self.bands {
    let (start, rows) = if b < rem {
      (b * (base_r + 1), base_r + 1)
    } else {
      (b * base_r + rem, base_r)
    }
    let key = minhash_band_key_range(sig, b, start, rows)
    match self.tables[b].get(key) {
      Some(bucket) =>
        for doc_idx in bucket {
          if !checked.contains(doc_idx) {
            checked[doc_idx] = true
            if !self.signatures[doc_idx].hashes.is_empty() &&
              minhash_jaccard(self.signatures[doc_idx], sig) >= self.threshold {
              return Some(doc_idx)
            }
          }
        }
      None => ()
    }
  }
  for doc_idx in self.short_indices {
    if !checked.contains(doc_idx) {
      checked[doc_idx] = true
      if !self.signatures[doc_idx].hashes.is_empty() &&
        minhash_jaccard(self.signatures[doc_idx], sig) >= self.threshold {
        return Some(doc_idx)
      }
    }
  }
  None
}

///|
/// Inserts a defensive copy of a MinHash signature into the LSH index and returns
/// its assigned document index.
pub fn MinHashLshIndex::insert(
  self : MinHashLshIndex,
  sig : MinHashSignature,
) -> Int32 {
  let idx = self.signatures.length()
  let copied : MinHashSignature = { hashes: sig.hashes.copy(), }
  self.signatures.push(copied)
  if copied.hashes.is_empty() {
    return idx
  }
  if self.use_lsh {
    if copied.hashes.length() >= self.num_perm {
      let base_r = self.num_perm / self.bands
      let rem = self.num_perm % self.bands
      for b in 0..<self.bands {
        let (start, rows) = if b < rem {
          (b * (base_r + 1), base_r + 1)
        } else {
          (b * base_r + rem, base_r)
        }
        let key = minhash_band_key_range(copied, b, start, rows)
        match self.tables[b].get(key) {
          Some(bucket) => bucket.push(idx)
          None => self.tables[b][key] = [idx]
        }
      }
    } else {
      self.short_indices.push(idx)
    }
  }
  idx
}

///|
/// Returns the number of signatures currently stored in the index.
pub fn MinHashLshIndex::length(self : MinHashLshIndex) -> Int32 {
  self.signatures.length()
}
