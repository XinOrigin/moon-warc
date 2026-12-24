///|
fn feed_block(
  data : BytesView,
  block : FixedArray[Byte],
  block_len : Int32,
  compress : (FixedArray[Byte]) -> Unit,
) -> Int32 {
  let mut bl = block_len
  for i in 0..<data.length() {
    block[bl] = data[i]
    bl = bl + 1
    if bl == block.length() {
      compress(block)
      bl = 0
    }
  }
  bl
}

///|
fn finish_block(
  block : FixedArray[Byte],
  block_len : Int32,
  total_bytes : UInt64,
  block_size : Int32,
  len_pos : Int32,
  big_endian : Bool,
  len_bytes : Int32,
  compress : (FixedArray[Byte]) -> Unit,
) -> Unit {
  let bit_len = total_bytes * 8UL
  let mut bl = block_len
  block[bl] = b'\x80'
  bl = bl + 1
  if bl > len_pos {
    while bl < block_size {
      block[bl] = b'\x00'
      bl = bl + 1
    }
    compress(block)
    bl = 0
  }
  while bl < len_pos {
    block[bl] = b'\x00'
    bl = bl + 1
  }
  if len_bytes == 8 {
    for i in 0..<8 {
      let shift = (if big_endian { 7 - i } else { i }) * 8
      block[len_pos + i] = ((bit_len >> shift) & 0xffUL).to_byte()
    }
  } else {
    let bit_hi = total_bytes >> 61
    let bit_lo = total_bytes << 3
    for i in 0..<8 {
      let shift = (7 - i) * 8
      block[len_pos + i] = ((bit_hi >> shift) & 0xffUL).to_byte()
      block[len_pos + 8 + i] = ((bit_lo >> shift) & 0xffUL).to_byte()
    }
  }
  compress(block)
}

///|
fn put_u32_le(out : FixedArray[Byte], off : Int32, v : UInt32) -> Unit {
  for i in 0..<4 {
    out[off + i] = ((v >> (i * 8)) & 0xffU).to_byte()
  }
}

///|
fn put_u32_be(out : FixedArray[Byte], off : Int32, v : UInt32) -> Unit {
  for i in 0..<4 {
    out[off + i] = ((v >> (24 - i * 8)) & 0xffU).to_byte()
  }
}

///|
fn put_u64_be(out : FixedArray[Byte], off : Int32, v : UInt64) -> Unit {
  for i in 0..<8 {
    out[off + i] = ((v >> (56 - i * 8)) & 0xffUL).to_byte()
  }
}
