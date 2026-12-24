///|
fn bugprop_gzip_next(state : UInt64) -> UInt64 {
  state * 6364136223846793005UL + 1442695040888963407UL
}

///|
fn bugprop_gzip_pick(state : UInt64, n : Int32) -> Int32 {
  if n <= 0 {
    0
  } else {
    ((state >> 33) & 0x7fffffffUL).to_int() % n
  }
}

///|
fn bugprop_gzip_bytes(len : Int32, seed : UInt64) -> Bytes {
  let mut state = seed
  Bytes::makei(len, fn(_i) {
    state = bugprop_gzip_next(state)
    ((state >> 33) & 0xffUL).to_int().to_byte()
  })
}

///|
fn bugprop_gzip_u16(buf : @buffer.Buffer, v : Int32) -> Unit {
  buf.write_byte((v & 0xff).to_byte())
  buf.write_byte(((v >> 8) & 0xff).to_byte())
}

///|
fn bugprop_gzip_u32(buf : @buffer.Buffer, v : UInt32) -> Unit {
  buf.write_byte((v & 0xffU).to_byte())
  buf.write_byte(((v >> 8) & 0xffU).to_byte())
  buf.write_byte(((v >> 16) & 0xffU).to_byte())
  buf.write_byte(((v >> 24) & 0xffU).to_byte())
}

///|
fn bugprop_gzip_member(
  payload : Bytes,
  flg~ : Int32 = 0,
  extra~ : Bytes = b"",
  name~ : Bytes = b"",
  comment~ : Bytes = b"",
) -> Bytes {
  let hdr = @buffer.Buffer()
  hdr.write_byte(b'\x1f')
  hdr.write_byte(b'\x8b')
  hdr.write_byte(b'\x08')
  hdr.write_byte(flg.to_byte())
  hdr.write_byte(b'\x00')
  hdr.write_byte(b'\x00')
  hdr.write_byte(b'\x00')
  hdr.write_byte(b'\x00')
  hdr.write_byte(b'\x00')
  hdr.write_byte(b'\x03')
  if (flg & 0x04) != 0 {
    bugprop_gzip_u16(hdr, extra.length())
    hdr.write_bytesview(extra[:])
  }
  if (flg & 0x08) != 0 {
    hdr.write_bytesview(name[:])
    hdr.write_byte(b'\x00')
  }
  if (flg & 0x10) != 0 {
    hdr.write_bytesview(comment[:])
    hdr.write_byte(b'\x00')
  }
  let deflated = @gzip.deflate_raw(payload, level=6)
  hdr.write_bytesview(deflated[:])
  bugprop_gzip_u32(hdr, @gzip.crc32(payload))
  bugprop_gzip_u32(hdr, payload.length().reinterpret_as_uint())
  hdr.to_bytes()
}

///|
fn bugprop_gzip_push_bits(
  bits : Array[Int32],
  value : Int32,
  n : Int32,
) -> Unit {
  for i in 0..<n {
    bits.push((value >> i) & 1)
  }
}

///|
fn bugprop_gzip_bits_to_bytes(bits : Array[Int32]) -> Bytes {
  let out = @buffer.Buffer()
  let mut i = 0
  while i < bits.length() {
    let mut b = 0
    for j in 0..<8 {
      if i + j < bits.length() && bits[i + j] != 0 {
        b = b | (1 << j)
      }
    }
    out.write_byte(b.to_byte())
    i = i + 8
  }
  out.to_bytes()
}

///|
priv struct BugpropBitReader {
  data : BytesView
  mut pos : Int32
  mut bit_buf : Int32
  mut bit_cnt : Int32
}

///|
fn bugprop_br_new(data : BytesView) -> BugpropBitReader {
  { data, pos: 0, bit_buf: 0, bit_cnt: 0, }
}

///|
fn bugprop_br_bits(br : BugpropBitReader, n : Int32) -> Int32 raise {
  while br.bit_cnt < n {
    if br.pos >= br.data.length() {
      fail("unexpected EOF in deflate bitstream")
    }
    br.bit_buf = br.bit_buf | (br.data[br.pos].to_int() << br.bit_cnt)
    br.pos = br.pos + 1
    br.bit_cnt = br.bit_cnt + 8
  }
  let mask = (1 << n) - 1
  let v = br.bit_buf & mask
  br.bit_buf = br.bit_buf >> n
  br.bit_cnt = br.bit_cnt - n
  v
}

///|
fn bugprop_br_align(br : BugpropBitReader) -> Unit {
  let drop = br.bit_cnt % 8
  if drop > 0 {
    br.bit_buf = br.bit_buf >> drop
    br.bit_cnt = br.bit_cnt - drop
  }
}

///|
priv struct BugpropHuff {
  lens : FixedArray[Int32]
  codes : FixedArray[Int32]
  max_bits : Int32
}

///|
fn bugprop_huff_build(lens : FixedArray[Int32]) -> BugpropHuff raise {
  let n = lens.length()
  let counts = FixedArray::make(16, 0)
  let mut max_bits = 0
  for i in 0..<n {
    let l = lens[i]
    if l < 0 || l > 15 {
      fail("invalid Huffman code length")
    }
    if l > 0 {
      counts[l] = counts[l] + 1
      if l > max_bits {
        max_bits = l
      }
    }
  }
  let next_code = FixedArray::make(16, 0)
  let mut code = 0
  for len in 1..<=15 {
    code = (code + counts[len - 1]) << 1
    next_code[len] = code
  }
  let codes = FixedArray::make(n, 0)
  for sym in 0..<n {
    let l = lens[sym]
    if l > 0 {
      codes[sym] = next_code[l]
      next_code[l] = next_code[l] + 1
    }
  }
  { lens, codes, max_bits, }
}

///|
fn bugprop_huff_decode(h : BugpropHuff, br : BugpropBitReader) -> Int32 raise {
  let mut code = 0
  for len in 1..<=h.max_bits {
    code = (code << 1) | bugprop_br_bits(br, 1)
    for sym in 0..<h.lens.length() {
      if h.lens[sym] == len && h.codes[sym] == code {
        return sym
      }
    }
  }
  fail("invalid Huffman code in deflate stream")
}

///|
fn bugprop_gzip_len_base(idx : Int32) -> Int32 {
  let bases : FixedArray[Int32] = [
    3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43, 51, 59, 67,
    83, 99, 115, 131, 163, 195, 227, 258,
  ]
  bases[idx]
}

///|
fn bugprop_gzip_len_extra(idx : Int32) -> Int32 {
  let extras : FixedArray[Int32] = [
    0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5,
    5, 5, 0,
  ]
  extras[idx]
}

///|
fn bugprop_gzip_dist_base(idx : Int32) -> Int32 {
  let bases : FixedArray[Int32] = [
    1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193, 257, 385, 513, 769,
    1025, 1537, 2049, 3073, 4097, 6145, 8193, 12289, 16385, 24577,
  ]
  bases[idx]
}

///|
fn bugprop_gzip_dist_extra(idx : Int32) -> Int32 {
  let extras : FixedArray[Int32] = [
    0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8, 9, 9, 10, 10, 11,
    11, 12, 12, 13, 13,
  ]
  extras[idx]
}

///|
fn bugprop_gzip_fixed_lit_lens() -> FixedArray[Int32] {
  let lens = FixedArray::make(288, 0)
  for i in 0..<144 {
    lens[i] = 8
  }
  for i in 144..<256 {
    lens[i] = 9
  }
  for i in 256..<280 {
    lens[i] = 7
  }
  for i in 280..<288 {
    lens[i] = 8
  }
  lens
}

///|
fn bugprop_gzip_decode_block(
  br : BugpropBitReader,
  lit_h : BugpropHuff,
  dist_h : BugpropHuff,
  out : @buffer.Buffer,
) -> (Int32, Int32) raise {
  let mut bad_284_31 = 0
  let mut sym_285 = 0
  while true {
    let sym = bugprop_huff_decode(lit_h, br)
    if sym < 256 {
      out.write_byte(sym.to_byte())
    } else if sym == 256 {
      break
    } else {
      let l_idx = sym - 257
      if l_idx < 0 || l_idx >= 29 {
        fail("invalid length symbol")
      }
      let extra = bugprop_br_bits(br, bugprop_gzip_len_extra(l_idx))
      if sym == 284 && extra == 31 {
        bad_284_31 = bad_284_31 + 1
      }
      if sym == 285 {
        sym_285 = sym_285 + 1
      }
      let match_len = bugprop_gzip_len_base(l_idx) + extra
      let d_sym = bugprop_huff_decode(dist_h, br)
      if d_sym < 0 || d_sym >= 30 {
        fail("invalid distance symbol")
      }
      let d_extra = bugprop_br_bits(br, bugprop_gzip_dist_extra(d_sym))
      let dist = bugprop_gzip_dist_base(d_sym) + d_extra
      let cur = out.to_bytes()
      if dist <= 0 || dist > cur.length() {
        fail("distance exceeds output history")
      }
      for _ in 0..<match_len {
        let all = out.to_bytes()
        let b = all[all.length() - dist]
        out.write_byte(b)
      }
    }
  }
  (bad_284_31, sym_285)
}

///|
fn bugprop_gzip_scan_deflate(
  deflated : BytesView,
) -> (Bytes, Int32, Int32) raise {
  let br = bugprop_br_new(deflated)
  let out = @buffer.Buffer()
  let mut bad = 0
  let mut s285 = 0
  let mut is_final = false
  while !is_final {
    is_final = bugprop_br_bits(br, 1) == 1
    let btype = bugprop_br_bits(br, 2)
    if btype == 0 {
      bugprop_br_align(br)
      let len = bugprop_br_bits(br, 16)
      let nlen = bugprop_br_bits(br, 16)
      if (len ^ 0xffff) != nlen {
        fail("stored block LEN/NLEN mismatch")
      }
      for _ in 0..<len {
        out.write_byte(bugprop_br_bits(br, 8).to_byte())
      }
    } else if btype == 1 {
      let lit_h = bugprop_huff_build(bugprop_gzip_fixed_lit_lens())
      let dist_h = bugprop_huff_build(FixedArray::make(32, 5))
      let (b, s) = bugprop_gzip_decode_block(br, lit_h, dist_h, out)
      bad = bad + b
      s285 = s285 + s
    } else if btype == 2 {
      let hlit = bugprop_br_bits(br, 5) + 257
      let hdist = bugprop_br_bits(br, 5) + 1
      let hclen = bugprop_br_bits(br, 4) + 4
      let order : FixedArray[Int32] = [
        16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15,
      ]
      let cl_lens = FixedArray::make(19, 0)
      for i in 0..<hclen {
        cl_lens[order[i]] = bugprop_br_bits(br, 3)
      }
      let cl_huff = bugprop_huff_build(cl_lens)
      let all_lens = FixedArray::make(hlit + hdist, 0)
      let mut idx = 0
      while idx < hlit + hdist {
        let sym = bugprop_huff_decode(cl_huff, br)
        if sym < 16 {
          all_lens[idx] = sym
          idx = idx + 1
        } else if sym == 16 {
          let prev = all_lens[idx - 1]
          let rep = 3 + bugprop_br_bits(br, 2)
          for _ in 0..<rep {
            all_lens[idx] = prev
            idx = idx + 1
          }
        } else if sym == 17 {
          let rep = 3 + bugprop_br_bits(br, 3)
          for _ in 0..<rep {
            all_lens[idx] = 0
            idx = idx + 1
          }
        } else {
          let rep = 11 + bugprop_br_bits(br, 7)
          for _ in 0..<rep {
            all_lens[idx] = 0
            idx = idx + 1
          }
        }
      }
      let lit_lens = FixedArray::make(hlit, 0)
      for i in 0..<hlit {
        lit_lens[i] = all_lens[i]
      }
      let dist_lens = FixedArray::make(hdist, 0)
      for i in 0..<hdist {
        dist_lens[i] = all_lens[hlit + i]
      }
      let lit_h = bugprop_huff_build(lit_lens)
      let dist_h = bugprop_huff_build(dist_lens)
      let (b, s) = bugprop_gzip_decode_block(br, lit_h, dist_h, out)
      bad = bad + b
      s285 = s285 + s
    } else {
      fail("reserved deflate block type")
    }
  }
  (out.to_bytes(), bad, s285)
}

///|
test "bug v0.8.5: deflate_raw encodes length 258 with symbol 285 not 284+31" {
  for seed in 0..<24 {
    let mut state = (seed.to_uint64() + 1UL) * 0x9e3779b97f4a7c15UL
    state = bugprop_gzip_next(state)
    let byte = bugprop_gzip_pick(state, 256).to_byte()
    state = bugprop_gzip_next(state)
    let run_len = 258 + bugprop_gzip_pick(state, 200)
    state = bugprop_gzip_next(state)
    let tail = bugprop_gzip_bytes(bugprop_gzip_pick(state, 40), state)
    let payload = Bytes::make(run_len, byte) + tail
    let deflated = @gzip.deflate_raw(payload, level=6)
    let (decoded, bad, s285) = bugprop_gzip_scan_deflate(deflated[:])
    assert_eq(decoded, payload)
    assert_eq(bad, 0)
    assert_true(s285 > 0)
    assert_eq(@gzip.inflate_raw(deflated[:]).unwrap().0, payload)
  }
}

///|
test "bug v0.8.5: scan_members_while enforces max_compressed_bytes on oversized/unterminated headers" {
  for seed in 0..<20 {
    let mut state = (seed.to_uint64() + 3UL) * 0x9e3779b97f4a7c15UL
    state = bugprop_gzip_next(state)
    let max_comp = 64 + bugprop_gzip_pick(state, 256)
    state = bugprop_gzip_next(state)
    let payload = bugprop_gzip_bytes(8 + bugprop_gzip_pick(state, 32), state)
    let ok_member = bugprop_gzip_member(payload)
    if ok_member.length().to_int64() <= max_comp.to_int64() {
      assert_eq(
        @gzip.scan_members_while(
          ok_member[:],
          max_compressed_bytes=max_comp.to_int64(),
          fn(_) { true },
        ),
        Ok(1L),
      )
    }
    let big = max_comp + 1 + bugprop_gzip_pick(state, 64)
    let extra_member = bugprop_gzip_member(
      payload,
      flg=0x04,
      extra=Bytes::make(big, b'x'),
    )
    assert_true(
      @gzip.scan_members_while(
        extra_member[:],
        max_compressed_bytes=max_comp.to_int64(),
        fn(_) { true },
      )
      is Err(@gzip.LimitExceeded(_)),
    )
    let name_member = bugprop_gzip_member(
      payload,
      flg=0x08,
      name=Bytes::make(big, b'n'),
    )
    assert_true(
      @gzip.scan_members_while(
        name_member[:],
        max_compressed_bytes=max_comp.to_int64(),
        fn(_) { true },
      )
      is Err(@gzip.LimitExceeded(_)),
    )
    let comment_member = bugprop_gzip_member(
      payload,
      flg=0x10,
      comment=Bytes::make(big, b'c'),
    )
    assert_true(
      @gzip.scan_members_while(
        comment_member[:],
        max_compressed_bytes=max_comp.to_int64(),
        fn(_) { true },
      )
      is Err(@gzip.LimitExceeded(_)),
    )
    let hdr = b"\x1f\x8b\x08\x08\x00\x00\x00\x00\x00\x03"
    let unterminated_name = hdr + Bytes::make(big, b'a')
    assert_true(
      @gzip.scan_members_while(
        unterminated_name[:],
        max_compressed_bytes=max_comp.to_int64(),
        fn(_) { true },
      )
      is Err(@gzip.LimitExceeded(_)),
    )
    let extra_hdr = b"\x1f\x8b\x08\x04\x00\x00\x00\x00\x00\x03"
    let xlen_buf = @buffer.Buffer()
    bugprop_gzip_u16(xlen_buf, big)
    let unterminated_extra = extra_hdr +
      xlen_buf.to_bytes() +
      Bytes::make(4, b'e')
    assert_true(
      @gzip.scan_members_while(
        unterminated_extra[:],
        max_compressed_bytes=max_comp.to_int64(),
        fn(_) { true },
      )
      is Err(@gzip.LimitExceeded(_)),
    )
  }
}

///|
test "bug PR#33: GzipMemberStream rejects impossible compressed budgets early" {
  let dst = FixedArray::make(512, b'\x00')
  let hdr = b"\x1f\x8b\x08\x00\x00\x00\x00\x00\x00\x03"
  for seed in 0..<20 {
    let mut state = (seed.to_uint64() + 5UL) * 0x9e3779b97f4a7c15UL
    state = bugprop_gzip_next(state)
    let max_comp = 10 + bugprop_gzip_pick(state, 6)
    let st = @gzip.GzipMemberStream::new(
      max_compressed_bytes=max_comp.to_int64(),
    )
    let step = st.step(hdr[:], dst, 0, dst.length())
    assert_true(step.status is @gzip.Failed(@gzip.LimitExceeded(_)))
    state = bugprop_gzip_next(state)
    let payload = bugprop_gzip_bytes(16 + bugprop_gzip_pick(state, 64), state)
    let gz = @gzip.compress(payload, level=6)
    state = bugprop_gzip_next(state)
    let mc = 10 + bugprop_gzip_pick(state, gz.length() - 11)
    state = bugprop_gzip_next(state)
    let cut = mc + 1 + bugprop_gzip_pick(state, 4)
    let cut_len = if cut > gz.length() - 1 { gz.length() - 1 } else { cut }
    let st2 = @gzip.GzipMemberStream::new(max_compressed_bytes=mc.to_int64())
    let step2 = st2.step(gz[0:cut_len], dst, 0, dst.length())
    assert_true(step2.status is @gzip.Failed(@gzip.LimitExceeded(_)))
    let st3 = @gzip.GzipMemberStream::new(
      max_compressed_bytes=gz.length().to_int64(),
    )
    let step3 = st3.step(gz[:], dst, 0, dst.length())
    assert_true(step3.status is @gzip.MemberEnd(_, _, _))
  }
}

///|
test "bug PR#33: single-symbol code-length tree is rejected as incomplete" {
  for seed in 0..<24 {
    let mut state = (seed.to_uint64() + 7UL) * 0x9e3779b97f4a7c15UL
    state = bugprop_gzip_next(state)
    let hlit = bugprop_gzip_pick(state, 30)
    state = bugprop_gzip_next(state)
    let hdist = bugprop_gzip_pick(state, 30)
    state = bugprop_gzip_next(state)
    let hclen = bugprop_gzip_pick(state, 16)
    let entries = hclen + 4
    state = bugprop_gzip_next(state)
    let single = bugprop_gzip_pick(state, entries)
    let bits : Array[Int32] = []
    bugprop_gzip_push_bits(bits, 1, 1)
    bugprop_gzip_push_bits(bits, 2, 2)
    bugprop_gzip_push_bits(bits, hlit, 5)
    bugprop_gzip_push_bits(bits, hdist, 5)
    bugprop_gzip_push_bits(bits, hclen, 4)
    for i in 0..<entries {
      bugprop_gzip_push_bits(bits, if i == single { 1 } else { 0 }, 3)
    }
    for _ in 0..<32 {
      state = bugprop_gzip_next(state)
      bits.push((state >> 33).to_int() & 1)
    }
    let raw = bugprop_gzip_bits_to_bytes(bits)
    match @gzip.inflate_raw(raw[:]) {
      Err(@gzip.InvalidDeflateStream(msg)) =>
        assert_true(msg.contains("incomplete Huffman code tree"))
      other =>
        fail(
          "expected incomplete code-length tree error, got \{Debug::to_repr(other).to_string()}",
        )
    }
    let inflater = @gzip.InflateStream::new()
    let dst = FixedArray::make(16, b'\x00')
    let step = inflater.step(raw[:], dst, 0, dst.length())
    match step.status {
      @gzip.Failed(@gzip.InvalidDeflateStream(msg)) =>
        assert_true(msg.contains("incomplete Huffman code tree"))
      other =>
        fail(
          "expected streaming incomplete code-length tree error, got \{Debug::to_repr(other).to_string()}",
        )
    }
  }
}

///|
test "bug PR#33: InflateStream trailing-byte API only active after StreamEnd" {
  for seed in 0..<20 {
    let mut state = (seed.to_uint64() + 11UL) * 0x9e3779b97f4a7c15UL
    state = bugprop_gzip_next(state)
    let payload = bugprop_gzip_bytes(1 + bugprop_gzip_pick(state, 128), state)
    let deflated = @gzip.deflate_raw(payload, level=6)
    state = bugprop_gzip_next(state)
    let extra = bugprop_gzip_bytes(1 + bugprop_gzip_pick(state, 8), state)
    let combined = deflated + extra
    let inflater = @gzip.InflateStream::new()
    let dst = FixedArray::make(1, b'\x00')
    let mut pos = 0
    let out = @buffer.Buffer()
    let mut ended = false
    let mut steps = 0
    while !ended && steps < 10000 {
      steps = steps + 1
      let step = inflater.step(combined[pos:combined.length()], dst, 0, 1)
      pos = pos + step.consumed
      if step.produced > 0 {
        out.write_byte(dst[0])
      }
      match step.status {
        @gzip.StreamEnd => ended = true
        @gzip.Failed(e) =>
          fail("inflate failed: \{Debug::to_repr(e).to_string()}")
        _ => {
          assert_eq(inflater.trailing_bytes_count(), 0)
          assert_eq(inflater.take_trailing_byte(), None)
        }
      }
    }
    assert_true(ended)
    assert_eq(out.to_bytes(), payload)
    let got = @buffer.Buffer()
    while true {
      match inflater.take_trailing_byte() {
        Some(b) => got.write_byte(b)
        None => break
      }
    }
    got.write_bytesview(combined[pos:combined.length()])
    assert_eq(got.to_bytes(), extra)
    assert_eq(inflater.trailing_bytes_count(), 0)
  }
}
