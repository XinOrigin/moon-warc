///|
let md5_k : FixedArray[UInt32] = [
  0xd76aa478U, 0xe8c7b756U, 0x242070dbU, 0xc1bdceeeU, 0xf57c0fafU, 0x4787c62aU, 0xa8304613U,
  0xfd469501U, 0x698098d8U, 0x8b44f7afU, 0xffff5bb1U, 0x895cd7beU, 0x6b901122U, 0xfd987193U,
  0xa679438eU, 0x49b40821U, 0xf61e2562U, 0xc040b340U, 0x265e5a51U, 0xe9b6c7aaU, 0xd62f105dU,
  0x02441453U, 0xd8a1e681U, 0xe7d3fbc8U, 0x21e1cde6U, 0xc33707d6U, 0xf4d50d87U, 0x455a14edU,
  0xa9e3e905U, 0xfcefa3f8U, 0x676f02d9U, 0x8d2a4c8aU, 0xfffa3942U, 0x8771f681U, 0x6d9d6122U,
  0xfde5380cU, 0xa4beea44U, 0x4bdecfa9U, 0xf6bb4b60U, 0xbebfbc70U, 0x289b7ec6U, 0xeaa127faU,
  0xd4ef3085U, 0x04881d05U, 0xd9d4d039U, 0xe6db99e5U, 0x1fa27cf8U, 0xc4ac5665U, 0xf4292244U,
  0x432aff97U, 0xab9423a7U, 0xfc93a039U, 0x655b59c3U, 0x8f0ccc92U, 0xffeff47dU, 0x85845dd1U,
  0x6fa87e4fU, 0xfe2ce6e0U, 0xa3014314U, 0x4e0811a1U, 0xf7537e82U, 0xbd3af235U, 0x2ad7d2bbU,
  0xeb86d391U,
]

///|
let md5_s : FixedArray[Int32] = [
  7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22, 5, 9, 14, 20, 5, 9,
  14, 20, 5, 9, 14, 20, 5, 9, 14, 20, 4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23,
  4, 11, 16, 23, 6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21,
]

///|
fn read_u32_le_fixed(buf : FixedArray[Byte], offset : Int32) -> UInt32 {
  buf[offset].to_uint() |
  (buf[offset + 1].to_uint() << 8) |
  (buf[offset + 2].to_uint() << 16) |
  (buf[offset + 3].to_uint() << 24)
}

///|
struct Md5Hasher {
  mut a0 : UInt32
  mut b0 : UInt32
  mut c0 : UInt32
  mut d0 : UInt32
  block : FixedArray[Byte]
  m : FixedArray[UInt32]
  mut block_len : Int32
  mut total_bytes : UInt64
}

///|
pub fn Md5Hasher::new() -> Md5Hasher {
  {
    a0: 0x67452301U,
    b0: 0xefcdab89U,
    c0: 0x98badcfeU,
    d0: 0x10325476U,
    block: FixedArray::make(64, b'\x00'),
    m: FixedArray::make(16, 0U),
    block_len: 0,
    total_bytes: 0UL,
  }
}

///|
fn Md5Hasher::compress_block(
  self : Md5Hasher,
  block : FixedArray[Byte],
) -> Unit {
  let m = self.m
  ignore(Array::makei(16, fn(i) { m[i] = read_u32_le_fixed(block, i * 4) }))
  let mut a = self.a0
  let mut b = self.b0
  let mut c = self.c0
  let mut d = self.d0
  for i in 0..<64 {
    let (f, g) = if i < 16 {
      ((b & c) | (b.lnot() & d), i)
    } else if i < 32 {
      ((d & b) | (d.lnot() & c), (5 * i + 1) % 16)
    } else if i < 48 {
      (b ^ c ^ d, (3 * i + 5) % 16)
    } else {
      (c ^ (b | d.lnot()), 7 * i % 16)
    }
    let next_b = b + rotl32(a + f + md5_k[i] + m[g], md5_s[i])
    a = d
    d = c
    c = b
    b = next_b
  }
  self.a0 = self.a0 + a
  self.b0 = self.b0 + b
  self.c0 = self.c0 + c
  self.d0 = self.d0 + d
}

///|
pub fn Md5Hasher::update(self : Md5Hasher, data : BytesView) -> Unit {
  self.block_len = feed_block(data, self.block, self.block_len, fn(b) {
    self.compress_block(b)
  })
  self.total_bytes = self.total_bytes + data.length().to_uint64()
}

///|
pub fn Md5Hasher::finalize(self : Md5Hasher) -> Bytes {
  let clone : Md5Hasher = {
    a0: self.a0,
    b0: self.b0,
    c0: self.c0,
    d0: self.d0,
    block: self.block.copy(),
    m: FixedArray::make(16, 0U),
    block_len: self.block_len,
    total_bytes: self.total_bytes,
  }
  finish_block(
    clone.block,
    clone.block_len,
    clone.total_bytes,
    64,
    56,
    false,
    8,
    fn(b) { clone.compress_block(b) },
  )
  let out = FixedArray::make(16, b'\x00')
  put_u32_le(out, 0, clone.a0)
  put_u32_le(out, 4, clone.b0)
  put_u32_le(out, 8, clone.c0)
  put_u32_le(out, 12, clone.d0)
  Bytes::from_array(out[:])
}

///|
pub fn md5(data : BytesView) -> Bytes {
  let h = Md5Hasher::new()
  h.update(data)
  h.finalize()
}
