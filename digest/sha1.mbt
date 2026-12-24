///|
fn rotl32(x : UInt32, n : Int32) -> UInt32 {
  (x << n) | (x >> (32 - n))
}

///|
fn read_u32_be_fixed(buf : FixedArray[Byte], offset : Int32) -> UInt32 {
  (buf[offset].to_uint() << 24) |
  (buf[offset + 1].to_uint() << 16) |
  (buf[offset + 2].to_uint() << 8) |
  buf[offset + 3].to_uint()
}

///|
struct Sha1Hasher {
  mut h0 : UInt32
  mut h1 : UInt32
  mut h2 : UInt32
  mut h3 : UInt32
  mut h4 : UInt32
  block : FixedArray[Byte]
  w : FixedArray[UInt32]
  mut block_len : Int32
  mut total_bytes : UInt64
}

///|
pub fn Sha1Hasher::new() -> Sha1Hasher {
  {
    h0: 0x67452301U,
    h1: 0xefcdab89U,
    h2: 0x98badcfeU,
    h3: 0x10325476U,
    h4: 0xc3d2e1f0U,
    block: FixedArray::make(64, b'\x00'),
    w: FixedArray::make(80, 0U),
    block_len: 0,
    total_bytes: 0UL,
  }
}

///|
fn Sha1Hasher::compress_block(
  self : Sha1Hasher,
  block : FixedArray[Byte],
) -> Unit {
  let w = self.w
  ignore(Array::makei(16, fn(i) { w[i] = read_u32_be_fixed(block, i * 4) }))
  for i in 16..<80 {
    w[i] = rotl32(w[i - 3] ^ w[i - 8] ^ w[i - 14] ^ w[i - 16], 1)
  }
  let mut a = self.h0
  let mut b = self.h1
  let mut c = self.h2
  let mut d = self.h3
  let mut e = self.h4
  for i in 0..<80 {
    let (f, k) = if i < 20 {
      ((b & c) | (b.lnot() & d), 0x5a827999U)
    } else if i < 40 {
      (b ^ c ^ d, 0x6ed9eba1U)
    } else if i < 60 {
      ((b & c) | (b & d) | (c & d), 0x8f1bbcdcU)
    } else {
      (b ^ c ^ d, 0xca62c1d6U)
    }
    let temp = rotl32(a, 5) + f + e + k + w[i]
    e = d
    d = c
    c = rotl32(b, 30)
    b = a
    a = temp
  }
  self.h0 = self.h0 + a
  self.h1 = self.h1 + b
  self.h2 = self.h2 + c
  self.h3 = self.h3 + d
  self.h4 = self.h4 + e
}

///|
pub fn Sha1Hasher::update(self : Sha1Hasher, data : BytesView) -> Unit {
  self.block_len = feed_block(data, self.block, self.block_len, fn(b) {
    self.compress_block(b)
  })
  self.total_bytes = self.total_bytes + data.length().to_uint64()
}

///|
pub fn Sha1Hasher::finalize(self : Sha1Hasher) -> Bytes {
  let clone : Sha1Hasher = {
    h0: self.h0,
    h1: self.h1,
    h2: self.h2,
    h3: self.h3,
    h4: self.h4,
    block: self.block.copy(),
    w: FixedArray::make(80, 0U),
    block_len: self.block_len,
    total_bytes: self.total_bytes,
  }
  finish_block(
    clone.block,
    clone.block_len,
    clone.total_bytes,
    64,
    56,
    true,
    8,
    fn(b) { clone.compress_block(b) },
  )
  let out = FixedArray::make(20, b'\x00')
  put_u32_be(out, 0, clone.h0)
  put_u32_be(out, 4, clone.h1)
  put_u32_be(out, 8, clone.h2)
  put_u32_be(out, 12, clone.h3)
  put_u32_be(out, 16, clone.h4)
  Bytes::from_array(out[:])
}

///|
pub fn sha1(data : BytesView) -> Bytes {
  let h = Sha1Hasher::new()
  h.update(data)
  h.finalize()
}
