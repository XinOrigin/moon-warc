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
fn write_u32_le(buf : @buffer.Buffer, v : UInt32) -> Unit {
  buf.write_byte((v & 0xffU).to_byte())
  buf.write_byte(((v >> 8) & 0xffU).to_byte())
  buf.write_byte(((v >> 16) & 0xffU).to_byte())
  buf.write_byte(((v >> 24) & 0xffU).to_byte())
}

///|
/// Incremental RFC 1321 MD5 hasher for verifying legacy WARC `md5:` digests.
pub struct Md5Hasher {
  priv mut a0 : UInt32
  priv mut b0 : UInt32
  priv mut c0 : UInt32
  priv mut d0 : UInt32
  priv block : FixedArray[Byte]
  priv m : FixedArray[UInt32]
  priv mut block_len : Int32
  priv mut total_bytes : UInt64
}

///|
/// Creates a fresh MD5 hasher.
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
  for i in 0..<16 {
    m[i] = read_u32_le_fixed(block, i * 4)
  }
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
/// Feeds additional input bytes into the MD5 hasher.
pub fn Md5Hasher::update(self : Md5Hasher, data : BytesView) -> Unit {
  let len = data.length()
  for i in 0..<len {
    self.block[self.block_len] = data[i]
    self.block_len = self.block_len + 1
    if self.block_len == 64 {
      self.compress_block(self.block)
      self.block_len = 0
    }
  }
  self.total_bytes = self.total_bytes + len.to_uint64()
}

///|
/// Finalizes a snapshot of the current MD5 state and returns the 16-byte digest.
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
  let bit_len = clone.total_bytes * 8UL
  clone.block[clone.block_len] = b'\x80'
  clone.block_len = clone.block_len + 1
  if clone.block_len > 56 {
    while clone.block_len < 64 {
      clone.block[clone.block_len] = b'\x00'
      clone.block_len = clone.block_len + 1
    }
    clone.compress_block(clone.block)
    clone.block_len = 0
  }
  while clone.block_len < 56 {
    clone.block[clone.block_len] = b'\x00'
    clone.block_len = clone.block_len + 1
  }
  for i in 0..<8 {
    let shift = i * 8
    clone.block[56 + i] = ((bit_len >> shift) & 0xffUL).to_byte()
  }
  clone.compress_block(clone.block)
  let out = @buffer.Buffer(capacity=16)
  write_u32_le(out, clone.a0)
  write_u32_le(out, clone.b0)
  write_u32_le(out, clone.c0)
  write_u32_le(out, clone.d0)
  out.to_bytes()
}

///|
/// Computes the 16-byte MD5 digest of `data`.
pub fn md5(data : BytesView) -> Bytes {
  let h = Md5Hasher::new()
  h.update(data)
  h.finalize()
}
