///|
let crc32_table : FixedArray[UInt32] = FixedArray::makei(256, fn(i) {
  let mut c = i.reinterpret_as_uint()
  for _ in 0..<8 {
    c = if (c & 1U) != 0U { 0xedb88320U ^ (c >> 1) } else { c >> 1 }
  }
  c
})

///|
fn make_crc32_slice_tables() -> FixedArray[FixedArray[UInt32]] {
  let t0 = crc32_table
  let tables : FixedArray[FixedArray[UInt32]] = FixedArray::make(8, t0)
  for k in 1..<8 {
    let prev = tables[k - 1]
    let cur = FixedArray::make(256, 0U)
    for i in 0..<256 {
      let v = prev[i]
      cur[i] = (v >> 8) ^ t0[(v & 0xffU).reinterpret_as_int()]
    }
    tables[k] = cur
  }
  tables
}

///|
let crc32_slice_tables : FixedArray[FixedArray[UInt32]] = make_crc32_slice_tables()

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
  let len = data.length()
  let mut i = 0
  let t0 = crc32_slice_tables[0]
  let t1 = crc32_slice_tables[1]
  let t2 = crc32_slice_tables[2]
  let t3 = crc32_slice_tables[3]
  let t4 = crc32_slice_tables[4]
  let t5 = crc32_slice_tables[5]
  let t6 = crc32_slice_tables[6]
  let t7 = crc32_slice_tables[7]
  while i + 8 <= len {
    let lo = crc ^
      (
        data[i].to_uint() |
        (data[i + 1].to_uint() << 8) |
        (data[i + 2].to_uint() << 16) |
        (data[i + 3].to_uint() << 24)
      )
    crc = t7[(lo & 0xffU).reinterpret_as_int()] ^
      t6[((lo >> 8) & 0xffU).reinterpret_as_int()] ^
      t5[((lo >> 16) & 0xffU).reinterpret_as_int()] ^
      t4[((lo >> 24) & 0xffU).reinterpret_as_int()] ^
      t3[data[i + 4].to_uint().reinterpret_as_int()] ^
      t2[data[i + 5].to_uint().reinterpret_as_int()] ^
      t1[data[i + 6].to_uint().reinterpret_as_int()] ^
      t0[data[i + 7].to_uint().reinterpret_as_int()]
    i = i + 8
  }
  while i < len {
    crc = t0[((crc ^ data[i].to_uint()) & 0xffU).reinterpret_as_int()] ^
      (crc >> 8)
    i = i + 1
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
  self.update(data.unsafe_reinterpret_as_bytes()[start:start + safe_len])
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
