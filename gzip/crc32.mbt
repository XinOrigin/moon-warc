///|
let crc32_table : FixedArray[UInt32] = FixedArray::makei(256, fn(i) {
  let mut c = i.reinterpret_as_uint()
  for _ in 0..<8 {
    c = if (c & 1U) != 0U { 0xedb88320U ^ (c >> 1) } else { c >> 1 }
  }
  c
})

///|
fn crc_byte(crc : UInt32, b : Byte) -> UInt32 {
  crc32_table[((crc ^ b.to_uint()) & 0xffU).reinterpret_as_int()] ^ (crc >> 8)
}

///|
struct Crc32Hasher {
  mut state : UInt32
}

///|
pub fn Crc32Hasher::new() -> Crc32Hasher {
  { state: 0xffffffffU, }
}

///|
pub fn Crc32Hasher::update(self : Crc32Hasher, data : BytesView) -> Unit {
  let mut crc = self.state
  for i in 0..<data.length() {
    crc = crc_byte(crc, data[i])
  }
  self.state = crc
}

///|
pub fn Crc32Hasher::reset(self : Crc32Hasher) -> Unit {
  self.state = 0xffffffffU
}

///|
pub fn Crc32Hasher::update_byte(self : Crc32Hasher, b : Byte) -> Unit {
  self.state = crc_byte(self.state, b)
}

///|
pub fn Crc32Hasher::update_fixed_array(
  self : Crc32Hasher,
  data : FixedArray[Byte],
  start : Int32,
  len : Int32,
) -> Unit {
  let total = data.length()
  let _ = if len <= 0 || start < 0 || start >= total { return }
  let safe_len = if len > total - start { total - start } else { len }
  let mut crc = self.state
  for i in start..<(start + safe_len) {
    crc = crc_byte(crc, data[i])
  }
  self.state = crc
}

///|
pub fn Crc32Hasher::finalize(self : Crc32Hasher) -> UInt32 {
  self.state ^ 0xffffffffU
}

///|
pub fn crc32(data : BytesView) -> UInt32 {
  let h = Crc32Hasher::new()
  h.update(data)
  h.finalize()
}
