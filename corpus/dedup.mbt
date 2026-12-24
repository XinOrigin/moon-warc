///|
#derive(Eq, Debug)
pub(all) struct MinHashSignature {
  hashes : Array[UInt64]
}

///|
struct SimHashIndex {
  max_hamming : Int32
  fingerprints : Array[UInt64?]
  bands : Array[Map[Int32, Array[Int32]]]
}

///|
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
  match cp {
    0x4E00..<=0x9FFF | 0x3400..<=0x4DBF | 0xF900..<=0xFAFF => true
    0x20000..<=0x2A6DF | 0x3041..<=0x3096 | 0x30A1..<=0x30FA => true
    0x31F0..<=0x31FF | 0xFF66..<=0xFF9F => true
    _ => false
  }
}

///|
fn is_unicode_digit_code(cp : Int32) -> Bool {
  match cp {
    48..<=57 | 0x0660..<=0x0669 | 0x06F0..<=0x06F9 => true
    0x0966..<=0x096F | 0x09E6..<=0x09EF | 0x0A66..<=0x0A6F => true
    0x0AE6..<=0x0AEF | 0x0B66..<=0x0B6F | 0x0BE6..<=0x0BEF => true
    0x0C66..<=0x0C6F | 0x0CE6..<=0x0CEF | 0x0D66..<=0x0D6F => true
    0x0E50..<=0x0E59 | 0x0ED0..<=0x0ED9 | 0xFF10..<=0xFF19 => true
    _ => false
  }
}

///|
fn is_indic_or_thai_letter_code(cp : Int32) -> Bool {
  match cp {
    0x0900..<=0x0D7F | 0x0E00..<=0x0E7F => !is_unicode_digit_code(cp)
    _ => false
  }
}

///|
fn is_unified_letter_code(cp : Int32) -> Bool {
  match cp {
    65..<=90 | 97..<=122 | 0x00C0..<=0x00D6 | 0x00D8..<=0x00F6 => true
    0x00F8..<=0x00FF | 0x0100..<=0x024F | 0x1E00..<=0x1EFF => true
    0x0370..<=0x0373 | 0x0376..<=0x0377 | 0x037A..<=0x037D | 0x037F => true
    0x0386 | 0x0388..<=0x038A | 0x038C | 0x038E..<=0x03A1 => true
    0x03A3..<=0x03F5 | 0x03F7..<=0x03FF | 0x0400..<=0x04FF => true
    0x05D0..<=0x05EA | 0x0620..<=0x063F | 0x0641..<=0x064A => true
    0x066E..<=0x066F | 0x0671..<=0x06D3 | 0x06D5 | 0x06EE..<=0x06EF => true
    0x06FA..<=0x06FC | 0x06FF | 0x0750..<=0x077F => true
    0x0900..<=0x0D7F | 0x0E00..<=0x0E7F => is_indic_or_thai_letter_code(cp)
    0xAC00..<=0xD7AF | 0x1100..<=0x11FF | 0x3130..<=0x318F => true
    0xFF21..<=0xFF3A | 0xFF41..<=0xFF5A => true
    _ => is_unified_ideograph_code(cp)
  }
}

///|
fn fold_case_code(cp : Int32) -> Int32 {
  match cp {
    0x0130 => 105
    65..<=90 | 0x00C0..<=0x00D6 | 0x00D8..<=0x00DE => cp + 32
    0x0391..<=0x03A1 | 0x03A3..<=0x03AB | 0x0410..<=0x042F => cp + 32
    0x0400..<=0x040F => cp + 0x50
    0xFF21..<=0xFF3A => cp - 0xFEC0
    0xFF41..<=0xFF5A => cp - 0xFEE0
    0x0100..<=0x0137 | 0x014A..<=0x0177 | 0x01DE..<=0x01EF if (cp & 1) == 0 =>
      cp + 1
    0x01F8..<=0x021F | 0x0222..<=0x0233 | 0x0246..<=0x024F if (cp & 1) == 0 =>
      cp + 1
    0x1E00..<=0x1E95 | 0x1EA0..<=0x1EFF if (cp & 1) == 0 => cp + 1
    0x0139..<=0x0148 | 0x0179..<=0x017E | 0x01CD..<=0x01DC if (cp & 1) == 1 =>
      cp + 1
    0x0178 => 0x00FF
    0x017F => 115
    0x01A0 | 0x01AF => cp + 1
    0x0386 => 0x03AC
    0x0388 | 0x0389 | 0x038A => cp + 0x25
    0x038C => 0x03CC
    0x038E | 0x038F => cp + 0x3F
    0x03C2 => 0x03C3
    0x1E9E => 0x00DF
    _ => cp
  }
}

///|
fn fold_case_unicode(s : String) -> String {
  let sb = StringBuilder()
  for ch in s {
    let f = fold_case_code(ch.to_int())
    match f.to_char() {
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
      let f = fold_case_code(cp)
      match f.to_char() {
        Some(n) => word.write_char(n)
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
  for b in @utf8.encode(s) {
    h = fnv1a_byte(h, b.to_int())
  }
  h
}

///|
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
  let w : FixedArray[Int32] = FixedArray::make(64, 0)
  let mut min_shingle = 0xffffffffffffffffUL
  let add = fn(h : UInt64) {
    for bit in 0..<64 {
      w[bit] += if ((h >> bit) & 1UL) == 1UL { 1 } else { -1 }
    }
  }
  if total < k {
    let h = hash_shingle_span(tokens, 0, total)
    min_shingle = h
    add(h)
  } else {
    let limit = total - k
    for i in 0..<=limit {
      let h = hash_shingle_span(tokens, i, k)
      min_shingle = if h < min_shingle { h } else { min_shingle }
      add(h)
    }
  }
  let tie = splitmix64_mix(min_shingle)
  let mut fp = 0UL
  for bit in 0..<64 {
    if w[bit] > 0 || (w[bit] == 0 && ((tie >> bit) & 1UL) == 1UL) {
      fp = fp | (1UL << bit)
    }
  }
  Some(fp)
}

///|
pub fn simhash64_opt(text : String, shingle_size~ : Int32 = 3) -> UInt64? {
  simhash64_from_tokens(tokenize_words_internal(text), shingle_size~)
}

///|
pub fn simhash64(text : String, shingle_size~ : Int32 = 3) -> UInt64 {
  simhash64_opt(text, shingle_size~).unwrap_or(0UL)
}

///|
pub fn hamming_distance64(a : UInt64, b : UInt64) -> Int32 {
  let mut x = a ^ b
  x = x - ((x >> 1) & 0x5555555555555555UL)
  x = (x & 0x3333333333333333UL) + ((x >> 2) & 0x3333333333333333UL)
  x = (x + (x >> 4)) & 0x0f0f0f0f0f0f0f0fUL
  (((x * 0x0101010101010101UL) >> 56) & 0xffUL).to_int()
}

///|
pub fn simhash_hex(fp : UInt64) -> String {
  let sb = StringBuilder()
  for i in 0..<16 {
    let nib = ((fp >> ((15 - i) * 4)) & 0x0fUL).to_int()
    let ch = ((if nib < 10 { 48 } else { 87 }) + nib).to_char().unwrap()
    sb.write_char(ch)
  }
  sb.to_string()
}

///|
fn simhash_band_key(fp : UInt64, band : Int32) -> Int32 {
  ((fp >> (band * 16)) & 0xffffUL).to_int()
}

///|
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
      if self.bands[b].get(key) is Some(bucket) {
        for doc_idx in bucket {
          if self.fingerprints[doc_idx] is Some(existing) &&
            hamming_distance64(existing, target) <= self.max_hamming {
            return Some(doc_idx)
          }
        }
      }
    }
    None
  } else {
    for i in 0..<self.fingerprints.length() {
      if self.fingerprints[i] is Some(existing) &&
        hamming_distance64(existing, target) <= self.max_hamming {
        return Some(i)
      }
    }
    None
  }
}

///|
pub fn SimHashIndex::find_near_duplicate(
  self : SimHashIndex,
  fp : UInt64,
) -> Int32? {
  self.find_near_duplicate_opt(Some(fp))
}

///|
pub fn SimHashIndex::insert_opt(self : SimHashIndex, fp : UInt64?) -> Int32 {
  let idx = self.fingerprints.length()
  self.fingerprints.push(fp)
  if fp is Some(v) && self.max_hamming <= 3 {
    for b in 0..<4 {
      let key = simhash_band_key(v, b)
      if self.bands[b].get(key) is Some(bucket) {
        bucket.push(idx)
      } else {
        self.bands[b][key] = [idx]
      }
    }
  }
  idx
}

///|
pub fn SimHashIndex::insert(self : SimHashIndex, fp : UInt64) -> Int32 {
  self.insert_opt(Some(fp))
}

///|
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
  let base : Array[UInt64] = []
  if total < k {
    base.push(hash_shingle_span(tokens, 0, total))
  } else {
    let seen : Map[UInt64, Unit] = Map([])
    let limit = total - k
    for i in 0..<=limit {
      let h = hash_shingle_span(tokens, i, k)
      if !seen.contains(h) {
        seen[h] = ()
        base.push(h)
      }
    }
  }
  let mut seed = 0x9e3779b97f4a7c15UL
  let hashes : Array[UInt64] = []
  for _ in 0..<n {
    seed = seed + 0x9e3779b97f4a7c15UL
    let a = splitmix64_mix(seed) | 1UL
    seed = seed + 0x9e3779b97f4a7c15UL
    let b = splitmix64_mix(seed)
    let mut mv = 0xffffffffffffffffUL
    for h in base {
      let p = splitmix64_mix(a * h + b)
      mv = if p < mv { p } else { mv }
    }
    hashes.push(mv)
  }
  { hashes, }
}

///|
pub fn minhash_signature(
  text : String,
  num_perm~ : Int32 = 64,
  shingle_size~ : Int32 = 5,
) -> MinHashSignature {
  minhash_from_tokens(tokenize_words_internal(text), num_perm~, shingle_size~)
}

///|
pub fn minhash_jaccard(a : MinHashSignature, b : MinHashSignature) -> Double {
  let n = if a.hashes.length() < b.hashes.length() {
    a.hashes.length()
  } else {
    b.hashes.length()
  }
  if n <= 0 {
    return 0.0
  }
  let mut m = 0
  for i in 0..<n {
    if a.hashes[i] == b.hashes[i] {
      m = m + 1
    }
  }
  m.to_double() / n.to_double()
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
fn select_lsh_bands(num_perm : Int32, threshold : Double) -> Int32 {
  if num_perm < 2 || threshold <= 0.25 {
    return 0
  }
  if threshold >= 1.0 {
    return 1
  }
  let mb = num_perm / 2
  for b in 1..<=mb {
    let br = num_perm / b
    let rem = num_perm % b
    let pl = 1.0 - pow_int(threshold, br + 1)
    let ps = 1.0 - pow_int(threshold, br)
    let miss = pow_int(pl, rem) * pow_int(ps, b - rem)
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
pub fn MinHashLshIndex::new(
  threshold~ : Double = 0.8,
  num_perm~ : Int32 = 64,
  bands~ : Int32 = 0,
) -> MinHashLshIndex {
  let ct = if threshold.is_nan() {
    0.8
  } else if threshold < 0.0 {
    0.0
  } else if threshold > 1.0 {
    1.0
  } else {
    threshold
  }
  let p = if num_perm <= 0 { 64 } else { num_perm }
  let mut b = 0
  let mut use_lsh = false
  if ct > 0.0 {
    if bands > 0 {
      let mb = p / 2
      b = if bands > mb { mb } else { bands }
      use_lsh = b > 0
    } else {
      b = select_lsh_bands(p, ct)
      use_lsh = b > 0
    }
  }
  let tables : Array[Map[UInt64, Array[Int32]]] = []
  if use_lsh {
    for _ in 0..<b {
      tables.push(Map([]))
    }
  }
  {
    threshold: ct,
    num_perm: p,
    bands: b,
    use_lsh,
    signatures: [],
    short_indices: [],
    tables,
  }
}

///|
fn band_range(b : Int32, br : Int32, rem : Int32) -> (Int32, Int32) {
  if b < rem {
    (b * (br + 1), br + 1)
  } else {
    (b * br + rem, br)
  }
}

///|
pub fn MinHashLshIndex::find_near_duplicate(
  self : MinHashLshIndex,
  sig : MinHashSignature,
) -> Int32? {
  if sig.hashes.is_empty() {
    return None
  }
  let check = fn(i : Int32) -> Bool {
    !self.signatures[i].hashes.is_empty() &&
    minhash_jaccard(self.signatures[i], sig) >= self.threshold
  }
  if !self.use_lsh ||
    self.threshold <= 0.0 ||
    sig.hashes.length() < self.num_perm {
    for i in 0..<self.signatures.length() {
      if check(i) {
        return Some(i)
      }
    }
    return None
  }
  let checked : Map[Int32, Bool] = Map([])
  let br = self.num_perm / self.bands
  let rem = self.num_perm % self.bands
  for b in 0..<self.bands {
    let (start, rows) = band_range(b, br, rem)
    let key = minhash_band_key_range(sig, b, start, rows)
    if self.tables[b].get(key) is Some(bucket) {
      for doc_idx in bucket {
        if !checked.contains(doc_idx) {
          checked[doc_idx] = true
          if check(doc_idx) {
            return Some(doc_idx)
          }
        }
      }
    }
  }
  for doc_idx in self.short_indices {
    if !checked.contains(doc_idx) {
      checked[doc_idx] = true
      if check(doc_idx) {
        return Some(doc_idx)
      }
    }
  }
  None
}

///|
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
      let br = self.num_perm / self.bands
      let rem = self.num_perm % self.bands
      for b in 0..<self.bands {
        let (start, rows) = band_range(b, br, rem)
        let key = minhash_band_key_range(copied, b, start, rows)
        if self.tables[b].get(key) is Some(bucket) {
          bucket.push(idx)
        } else {
          self.tables[b][key] = [idx]
        }
      }
    } else {
      self.short_indices.push(idx)
    }
  }
  idx
}

///|
pub fn MinHashLshIndex::length(self : MinHashLshIndex) -> Int32 {
  self.signatures.length()
}
