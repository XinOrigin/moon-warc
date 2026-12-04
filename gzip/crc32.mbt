///|
fn make_crc32_table() -> FixedArray[UInt32] {
  let table = FixedArray::make(256, 0U)
  for i in 0..<256 {
    let mut c = i.reinterpret_as_uint()
    for _ in 0..<8 {
      if (c & 1U) != 0U {
        c = 0xedb88320U ^ (c >> 1)
      } else {
        c = c >> 1
      }
    }
    table[i] = c
  }
  table
}

///|
let crc32_table : FixedArray[UInt32] = make_crc32_table()

///|
/// Incremental IEEE 802.3 CRC-32 checksum calculator for RFC 1952 Gzip streams.
pub struct Crc32Hasher {
  priv mut state : UInt32
}

///|
/// Creates a fresh CRC-32 hasher.
pub fn Crc32Hasher::new() -> Crc32Hasher {
  { state: 0xffffffffU, }
}

///|
/// Feeds additional input bytes into the CRC-32 state.
pub fn Crc32Hasher::update(self : Crc32Hasher, data : BytesView) -> Unit {
  let mut crc = self.state
  for i in 0..<data.length() {
    let idx = ((crc ^ data[i].to_uint()) & 0xffU).reinterpret_as_int()
    crc = crc32_table[idx] ^ (crc >> 8)
  }
  self.state = crc
}

///|
/// Resets the CRC-32 hasher to its initial state for zero-allocation reuse.
pub fn Crc32Hasher::reset(self : Crc32Hasher) -> Unit {
  self.state = 0xffffffffU
}

///|
/// Feeds a single byte into the CRC-32 state.
pub fn Crc32Hasher::update_byte(self : Crc32Hasher, b : Byte) -> Unit {
  let idx = ((self.state ^ b.to_uint()) & 0xffU).reinterpret_as_int()
  self.state = crc32_table[idx] ^ (self.state >> 8)
}

///|
/// Feeds up to `len` bytes starting at `start` from `data` into the CRC-32 state.
/// Out-of-range offsets or non-positive lengths are ignored, and lengths past
/// the end of `data` are safely clamped without integer overflow.
pub fn Crc32Hasher::update_fixed_array(
  self : Crc32Hasher,
  data : FixedArray[Byte],
  start : Int32,
  len : Int32,
) -> Unit {
  let total = data.length()
  if len <= 0 || start < 0 || start >= total {
    return
  }
  let max_len = total - start
  let safe_len = if len > max_len { max_len } else { len }
  let mut crc = self.state
  for i in 0..<safe_len {
    let idx = ((crc ^ data[start + i].to_uint()) & 0xffU).reinterpret_as_int()
    crc = crc32_table[idx] ^ (crc >> 8)
  }
  self.state = crc
}

///|
/// Returns the finalized 32-bit CRC-32 digest.
pub fn Crc32Hasher::finalize(self : Crc32Hasher) -> UInt32 {
  self.state ^ 0xffffffffU
}

///|
/// Computes the IEEE 802.3 CRC-32 digest of `data`.
pub fn crc32(data : BytesView) -> UInt32 {
  let h = Crc32Hasher::new()
  h.update(data)
  h.finalize()
}
