///|
fn stream_inflate_chunked(
  deflated : BytesView,
  in_chunk : Int32,
  out_chunk : Int32,
  max_output_bytes~ : Int64 = 67108864L,
) -> Result[(Bytes, Int32), @gzip.GzipError] {
  let st = @gzip.InflateStream::new(max_output_bytes~)
  let dst = FixedArray::make(out_chunk, b'\x00')
  let out = @buffer.Buffer()
  let mut pos = 0
  let mut total_consumed = 0
  while true {
    let end = if pos + in_chunk > deflated.length() {
      deflated.length()
    } else {
      pos + in_chunk
    }
    let slice = deflated[pos:end]
    let step = st.step(slice, dst, 0, out_chunk)
    pos = pos + step.consumed
    total_consumed = total_consumed + step.consumed
    for i in 0..<step.produced {
      out.write_byte(dst[i])
    }
    match step.status {
      StreamEnd => return Ok((out.to_bytes(), total_consumed))
      Failed(e) => return Err(e)
      OutputFull => ()
      NeedMoreInput =>
        if end == deflated.length() && step.consumed == 0 && step.produced == 0 {
          return Err(@gzip.UnexpectedEof("truncated test stream"))
        }
    }
  }
  Ok((out.to_bytes(), total_consumed))
}

///|
fn stream_gzip_members_chunked(
  gz : BytesView,
  in_chunk : Int32,
  out_chunk : Int32,
  max_member_output_bytes~ : Int64 = 67108864L,
  max_compressed_bytes~ : Int64 = -1L,
) -> Result[Array[(Int64, Int64, UInt32, Bytes)], @gzip.GzipError] {
  let st = @gzip.GzipMemberStream::new(
    max_member_output_bytes~,
    max_compressed_bytes~,
  )
  let dst = FixedArray::make(out_chunk, b'\x00')
  let cur = @buffer.Buffer()
  let out : Array[(Int64, Int64, UInt32, Bytes)] = []
  let mut pos = 0
  while pos < gz.length() || !st.is_idle() {
    let end = if pos + in_chunk > gz.length() {
      gz.length()
    } else {
      pos + in_chunk
    }
    let step = st.step(gz[pos:end], dst, 0, out_chunk)
    pos = pos + step.consumed
    for i in 0..<step.produced {
      cur.write_byte(dst[i])
    }
    match step.status {
      MemberEnd(off, len, sum) => {
        out.push((off, len, sum, cur.to_bytes()))
        cur.reset()
      }
      Failed(e) => return Err(e)
      OutputFull => ()
      NeedMoreInput =>
        if pos >= gz.length() && step.consumed == 0 && step.produced == 0 {
          if st.is_idle() {
            break
          }
          return Err(@gzip.UnexpectedEof("truncated gzip member"))
        }
    }
  }
  Ok(out)
}

///|
test "InflateStream round-trips Stored, Fixed, and Dynamic across tiny in/out chunks" {
  let payload_buf = @buffer.Buffer()
  for i in 0..<400 {
    payload_buf.write_string_utf8(
      "WARC/1.1 streaming line #\{i.to_string()} payload=alpha-beta-gamma-0123456789\r\n",
    )
  }
  let payload = payload_buf.to_bytes()
  for level in [0, 1, 6] {
    let deflated = @gzip.deflate_raw(payload, level~)
    for in_sz in [1, 2, 7, 13, 257] {
      for out_sz in [1, 7, 257, 4096] {
        match stream_inflate_chunked(deflated, in_sz, out_sz) {
          Ok((decoded, consumed)) => {
            assert_eq(decoded, payload)
            assert_eq(consumed, deflated.length())
          }
          Err(e) =>
            fail(
              "InflateStream failed level=\{level} in=\{in_sz} out=\{out_sz}: \{Debug::to_repr(e).to_string()}",
            )
        }
      }
    }
  }
}

///|
test "InflateStream crosses 32 KiB sliding ring window and RLE overlap cleanly" {
  let buf = @buffer.Buffer()
  // Write 40 KiB of structured repeating + unique data to cross 32768 window wrap
  for i in 0..<512 {
    buf.write_string_utf8("BLOCK-\{i.to_string()}-")
    for _ in 0..<64 {
      buf.write_byte(b'A')
    }
    buf.write_string_utf8("-END\n")
  }
  let raw = buf.to_bytes()
  assert_true(raw.length() > 36000)
  let deflated = @gzip.deflate_raw(raw, level=6)
  match stream_inflate_chunked(deflated, 17, 113) {
    Ok((decoded, consumed)) => {
      assert_eq(decoded, raw)
      assert_eq(consumed, deflated.length())
    }
    Err(e) =>
      fail("32 KiB window wrap failed: \{Debug::to_repr(e).to_string()}")
  }
}

///|
test "InflateStream enforces max_output_bytes immediately on compression bomb" {
  let bomb_src = Bytes::make(262144, b'\x00')
  let deflated = @gzip.deflate_raw(bomb_src, level=6)
  assert_true(deflated.length() < 2048)
  match stream_inflate_chunked(deflated, 64, 512, max_output_bytes=4096L) {
    Err(@gzip.LimitExceeded(_)) => ()
    other =>
      fail("expected LimitExceeded, got \{Debug::to_repr(other).to_string()}")
  }
}

///|
test "GzipMemberStream decodes multi-member stream with FEXTRA/FNAME/FCOMMENT/FHCRC at 1B chunks" {
  let m1_raw = b"first member stored payload\r\n"
  let m2_raw = b"second member dynamic huffman payload repeated repeated repeated!\r\n"
  let m3_raw = b"third member fixed huffman payload"
  // Build custom m1 with FEXTRA + FNAME + FCOMMENT + FHCRC
  let m1_defl = @gzip.deflate_raw(m1_raw, level=0)
  let hdr = @buffer.Buffer()
  hdr.write_byte(b'\x1f')
  hdr.write_byte(b'\x8b')
  hdr.write_byte(b'\x08')
  hdr.write_byte(b'\x1e') // FHCRC | FEXTRA | FNAME | FCOMMENT
  for _ in 0..<6 {
    hdr.write_byte(b'\x00')
  }
  hdr.write_byte(b'\x03') // XLEN = 3
  hdr.write_byte(b'\x00')
  hdr.write_bytesview(b"XYZ"[:])
  hdr.write_bytesview(b"crawl.warc\x00"[:])
  hdr.write_bytesview(b"comment-ok\x00"[:])
  let hdr_bytes = hdr.to_bytes()
  let hcrc = @gzip.crc32(hdr_bytes) & 0xffffU
  let m1_buf = @buffer.Buffer()
  m1_buf.write_bytesview(hdr_bytes[:])
  m1_buf.write_byte((hcrc & 0xffU).to_byte())
  m1_buf.write_byte(((hcrc >> 8) & 0xffU).to_byte())
  m1_buf.write_bytesview(m1_defl[:])
  let c1 = @gzip.crc32(m1_raw)
  let l1 = m1_raw.length().reinterpret_as_uint()
  for v in [c1, l1] {
    m1_buf.write_byte((v & 0xffU).to_byte())
    m1_buf.write_byte(((v >> 8) & 0xffU).to_byte())
    m1_buf.write_byte(((v >> 16) & 0xffU).to_byte())
    m1_buf.write_byte(((v >> 24) & 0xffU).to_byte())
  }
  let m1 = m1_buf.to_bytes()
  let m2 = @gzip.compress(m2_raw, level=6)
  let m3 = @gzip.compress(m3_raw, level=1)

  let combined = @buffer.Buffer()
  combined.write_bytesview(m1[:])
  combined.write_bytesview(m2[:])
  combined.write_bytesview(m3[:])
  let wire = combined.to_bytes()

  for in_sz in [1, 3, 19, 1024] {
    for out_sz in [1, 11, 256] {
      match stream_gzip_members_chunked(wire, in_sz, out_sz) {
        Ok(members) => {
          assert_eq(members.length(), 3)
          assert_eq(members[0].0, 0L)
          assert_eq(members[0].1, m1.length().to_int64())
          assert_eq(members[0].2, c1)
          assert_eq(members[0].3, m1_raw)

          assert_eq(members[1].0, m1.length().to_int64())
          assert_eq(members[1].1, m2.length().to_int64())
          assert_eq(members[1].3, m2_raw)

          assert_eq(members[2].0, (m1.length() + m2.length()).to_int64())
          assert_eq(members[2].1, m3.length().to_int64())
          assert_eq(members[2].3, m3_raw)
        }
        Err(e) =>
          fail(
            "GzipMemberStream failed in=\{in_sz} out=\{out_sz}: \{Debug::to_repr(e).to_string()}",
          )
      }
    }
  }
}

///|
test "GzipMemberStream detects corrupted CRC-32 and isolates cross-member window" {
  let m1 = @gzip.compress(b"member one valid payload", level=6)
  let m2 = @gzip.compress(b"member two payload", level=6)
  // Corrupt last byte of m2's CRC-32 (offset len - 5)
  let bad_m2 = Bytes::makei(m2.length(), i => {
    if i == m2.length() - 5 {
      (m2[i].to_int() ^ 0xff).to_byte()
    } else {
      m2[i]
    }
  })
  let buf = @buffer.Buffer()
  buf.write_bytesview(m1[:])
  buf.write_bytesview(bad_m2[:])
  match stream_gzip_members_chunked(buf.to_bytes(), 7, 13) {
    Err(@gzip.ChecksumMismatch(_)) => ()
    other =>
      fail(
        "expected ChecksumMismatch on bad m2 CRC, got \{Debug::to_repr(other).to_string()}",
      )
  }

  // Verify reset() clears win_filled: a Fixed Huffman back-reference at start of member 2 must fail
  // Fixed block (bfinal=1, btype=1 => 0b011) followed by sym=257 (code 0000001 -> 7 bits reversed 1000000)
  // and dist=0 (5 bits 00000) -> 15 bits total = 0b00000_1000000_011 = 0x0203
  let st = @gzip.InflateStream::new()
  let dst = FixedArray::make(64, b'\x00')
  let valid_defl = @gzip.deflate_raw(b"seed dictionary bytes", level=6)
  let r1 = st.step(valid_defl, dst, 0, 64)
  assert_eq(r1.status, @gzip.StreamEnd)
  st.reset()
  let bad_ref = Bytes::from_array([b'\x03', b'\x02', b'\x00'])
  let r2 = st.step(bad_ref, dst, 0, 64)
  match r2.status {
    @gzip.Failed(@gzip.InvalidDeflateStream(_)) => ()
    other =>
      fail(
        "expected InvalidDeflateStream after reset() window clear, got \{Debug::to_repr(other).to_string()}",
      )
  }
}

///|
fn build_empty_stored_gzip_member(non_final_blocks : Int32) -> Bytes {
  let buf = @buffer.Buffer()
  // RFC 1952 10-byte header
  buf.write_byte(b'\x1f')
  buf.write_byte(b'\x8b')
  buf.write_byte(b'\x08')
  for _ in 0..<6 {
    buf.write_byte(b'\x00')
  }
  buf.write_byte(b'\xff')
  // Empty non-final RFC 1951 Stored blocks (BFINAL=0, BTYPE=00, LEN=0, NLEN=0xffff)
  for _ in 0..<non_final_blocks {
    buf.write_bytesview(b"\x00\x00\x00\xff\xff"[:])
  }
  // Final empty Stored block (BFINAL=1, BTYPE=00, LEN=0, NLEN=0xffff)
  buf.write_bytesview(b"\x01\x00\x00\xff\xff"[:])
  // Valid 8-byte RFC 1952 trailer for empty payload (CRC32=0, ISIZE=0)
  for _ in 0..<8 {
    buf.write_byte(b'\x00')
  }
  buf.to_bytes()
}

///|
fn reverse_test_bits(code : Int32, nbits : Int32) -> Int32 {
  let mut rev = 0
  let mut m = code
  for _ in 0..<nbits {
    rev = (rev << 1) | (m & 1)
    m = m >> 1
  }
  rev
}

///|
fn build_long_eob_dynamic_deflate() -> Bytes {
  let out = @buffer.Buffer()
  let mut bit_buf = 0U
  let mut bit_cnt = 0
  let write_bits = fn(val : Int32, nbits : Int32) {
    bit_buf = bit_buf | (val.reinterpret_as_uint() << bit_cnt)
    bit_cnt = bit_cnt + nbits
    while bit_cnt >= 8 {
      out.write_byte((bit_buf & 0xffU).to_byte())
      bit_buf = bit_buf >> 8
      bit_cnt = bit_cnt - 8
    }
  }
  let write_huff = fn(msb_code : Int32, nbits : Int32) {
    write_bits(reverse_test_bits(msb_code, nbits), nbits)
  }
  // BFINAL=1 (1 bit), BTYPE=2 Dynamic Huffman (2 bits)
  write_bits(1, 1)
  write_bits(2, 2)
  // HLIT=257 (0), HDIST=2 (1), HCLEN=19 (15)
  write_bits(0, 5)
  write_bits(1, 5)
  write_bits(15, 4)
  // Code-length alphabet in RFC 1951 order:
  // Uniform length 4 for 16 symbols (0..14 and 18) => Kraft sum = 16/16 = 1.0.
  // Canonical 4-bit MSB codes: sym 0..14 => msb_code=sym, sym 18 => msb_code=15.
  let cl_order : FixedArray[Int32] = [
    16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15,
  ]
  for i in 0..<19 {
    let sym = cl_order[i]
    let len = if sym == 15 || sym == 16 || sym == 17 { 0 } else { 4 }
    write_bits(len, 3)
  }
  // Encode 257 literal/length code lengths + 2 distance code lengths = 259 total:
  // - syms 0..64: 65 zeros (sym 18, extra = 65 - 11 = 54)
  write_huff(15, 4)
  write_bits(54, 7)
  // - syms 65..74 ('A'..'J'): lengths 1..10
  for len in 1..<=10 {
    write_huff(len, 4)
  }
  // - syms 75..255: 181 zeros = 138 (extra=127) + 43 (extra=32)
  write_huff(15, 4)
  write_bits(127, 7)
  write_huff(15, 4)
  write_bits(32, 7)
  // - sym 256 (EOB): length 10 (> 9-bit fast table), Kraft sum = 1.0 exactly
  write_huff(10, 4)
  // - dist 0 and dist 1: length 1 each (Kraft sum = 1.0)
  write_huff(1, 4)
  write_huff(1, 4)
  // Payload: four 'A' literals (sym 65 => 1-bit code 0) + 10-bit EOB 256 (0x3ff)
  for _ in 0..<4 {
    write_bits(0, 1)
  }
  write_huff(0x3ff, 10)
  if bit_cnt > 0 {
    out.write_byte((bit_buf & 0xffU).to_byte())
  }
  out.to_bytes()
}

///|
test "GzipMemberStream enforces max_compressed_bytes across Stored blocks, OutputFull, StreamEnd, and Trailer" {
  let bomb = build_empty_stored_gzip_member(300)
  assert_eq(bomb.length(), 1523)
  // Sanity-check that the crafted empty-Stored-block member is valid RFC 1952
  assert_eq(@gzip.decompress(bomb[:]), Ok(b""))

  // (a) Single-shot full buffer call must fail immediately when crossing 1024L
  let dst = FixedArray::make(256, b'\x00')
  let st_single = @gzip.GzipMemberStream::new(max_compressed_bytes=1024L)
  let step_single = st_single.step(bomb[:], dst, 0, dst.length())
  match step_single.status {
    @gzip.Failed(@gzip.LimitExceeded(msg)) =>
      assert_true(msg.contains("compressed member limit"))
    other =>
      fail(
        "expected single-shot compressed LimitExceeded, got \{Debug::to_repr(other).to_string()}",
      )
  }
  assert_eq(step_single.produced, 0)
  assert_eq(st_single.current_member_bytes(), 1025L)

  // (b) 64-byte chunked calls must also fail with compressed member LimitExceeded
  match
    stream_gzip_members_chunked(bomb[:], 64, 256, max_compressed_bytes=1024L) {
    Err(@gzip.LimitExceeded(msg)) =>
      assert_true(msg.contains("compressed member limit"))
    other =>
      fail(
        "expected 64B chunked compressed LimitExceeded, got \{Debug::to_repr(other).to_string()}",
      )
  }

  // (c) Crossing max_compressed_bytes during OutputFull steps must not bypass the cap
  let stored_big = @gzip.compress(Bytes::make(2048, b'X'), level=0)
  match
    stream_gzip_members_chunked(
      stored_big[:],
      64,
      16,
      max_compressed_bytes=512L,
    ) {
    Err(@gzip.LimitExceeded(msg)) =>
      assert_true(msg.contains("compressed member limit"))
    other =>
      fail(
        "expected OutputFull compressed LimitExceeded, got \{Debug::to_repr(other).to_string()}",
      )
  }

  // (d) Crossing max_compressed_bytes inside the 8-byte GZIP trailer (post-StreamEnd)
  let small = @gzip.compress(b"trailer-cap-boundary-payload", level=6)
  let trailer_cap = (small.length() - 2).to_int64()
  let st_trailer = @gzip.GzipMemberStream::new(max_compressed_bytes=trailer_cap)
  let step_trailer = st_trailer.step(small[:], dst, 0, dst.length())
  match step_trailer.status {
    @gzip.Failed(@gzip.LimitExceeded(msg)) =>
      assert_true(msg.contains("compressed member limit"))
    other =>
      fail(
        "expected single-shot trailer LimitExceeded, got \{Debug::to_repr(other).to_string()}",
      )
  }
  match
    stream_gzip_members_chunked(
      small[:],
      8,
      4,
      max_compressed_bytes=trailer_cap,
    ) {
    Err(@gzip.LimitExceeded(msg)) =>
      assert_true(msg.contains("compressed member limit"))
    other =>
      fail(
        "expected chunked trailer LimitExceeded, got \{Debug::to_repr(other).to_string()}",
      )
  }
  // Exact-size cap must succeed cleanly
  match
    stream_gzip_members_chunked(
      small[:],
      8,
      4,
      max_compressed_bytes=small.length().to_int64(),
    ) {
    Ok(members) => {
      assert_eq(members.length(), 1)
      assert_eq(members[0].1, small.length().to_int64())
      assert_eq(members[0].3, b"trailer-cap-boundary-payload")
    }
    Err(e) =>
      fail(
        "expected exact-boundary max_compressed_bytes to succeed, got \{Debug::to_repr(e).to_string()}",
      )
  }
}

///|
test "InflateStream handles 10-bit Dynamic Huffman EOB symbol 256 when dst is full or split across chunks" {
  let deflate_bytes = build_long_eob_dynamic_deflate()
  // Prove the handcrafted dynamic Huffman bitstream is 100% RFC 1951 valid via one-shot inflate_raw
  match @gzip.inflate_raw(deflate_bytes[:]) {
    Ok((decoded, consumed)) => {
      assert_eq(decoded, b"AAAA")
      assert_eq(consumed, deflate_bytes.length())
    }
    Err(e) =>
      fail(
        "one-shot inflate_raw rejected handcrafted 10-bit EOB stream: \{Debug::to_repr(e).to_string()}",
      )
  }

  // Decode into an exact-size 4-byte dst: must reach StreamEnd in <= 2 steps without OutputFull livelock
  let st = @gzip.InflateStream::new()
  let dst = FixedArray::make(4, b'\x00')
  let mut in_pos = 0
  let mut out_pos = 0
  let mut steps = 0
  let mut reached_end = false
  while !reached_end && steps < 4 {
    steps = steps + 1
    let step = st.step(
      deflate_bytes[in_pos:deflate_bytes.length()],
      dst,
      out_pos,
      4 - out_pos,
    )
    in_pos = in_pos + step.consumed
    out_pos = out_pos + step.produced
    match step.status {
      @gzip.StreamEnd => reached_end = true
      @gzip.OutputFull => ()
      other =>
        fail(
          "unexpected InflateStream status on exact-size dst: \{Debug::to_repr(other).to_string()}",
        )
    }
  }
  assert_true(reached_end)
  assert_true(steps <= 2)
  assert_eq(out_pos, 4)
  assert_eq(in_pos, deflate_bytes.length())
  assert_eq(Bytes::makei(4, i => dst[i]), b"AAAA")

  // Explicit split inside the 10-bit EOB when dst_len == 0: must transition NeedMoreInput -> StreamEnd
  let split = deflate_bytes.length() - 1
  let st_split = @gzip.InflateStream::new()
  let dst_split = FixedArray::make(4, b'\x00')
  let r_a = st_split.step(deflate_bytes[0:split], dst_split, 0, 4)
  assert_eq(r_a.consumed, split)
  assert_eq(r_a.produced, 4)
  assert_true(r_a.status is @gzip.OutputFull)
  let r_b = st_split.step(b""[:], dst_split, 4, 0)
  assert_eq(r_b.consumed, 0)
  assert_eq(r_b.produced, 0)
  assert_true(r_b.status is @gzip.NeedMoreInput)
  let r_c = st_split.step(
    deflate_bytes[split:deflate_bytes.length()],
    dst_split,
    4,
    0,
  )
  assert_eq(r_c.consumed, 1)
  assert_eq(r_c.produced, 0)
  assert_eq(r_c.status, @gzip.StreamEnd)
  assert_eq(Bytes::makei(4, i => dst_split[i]), b"AAAA")

  // Feed the exact same deflate_bytes 1 byte at a time into a 4-byte dst
  let st_1b = @gzip.InflateStream::new()
  let dst_1b = FixedArray::make(4, b'\x00')
  let mut pos_1b = 0
  let mut out_1b = 0
  let mut steps_1b = 0
  let mut done_1b = false
  while !done_1b {
    steps_1b = steps_1b + 1
    if steps_1b > deflate_bytes.length() + 8 {
      fail("InflateStream livelocked on 1-byte chunked 10-bit EOB")
    }
    let slice = if pos_1b < deflate_bytes.length() {
      deflate_bytes[pos_1b:pos_1b + 1]
    } else {
      b""[:]
    }
    let step = st_1b.step(slice, dst_1b, out_1b, 4 - out_1b)
    pos_1b = pos_1b + step.consumed
    out_1b = out_1b + step.produced
    match step.status {
      @gzip.StreamEnd => done_1b = true
      @gzip.NeedMoreInput =>
        if pos_1b >= deflate_bytes.length() &&
          step.consumed == 0 &&
          step.produced == 0 {
          fail("unexpected EOF waiting for 10-bit EOB")
        }
      @gzip.OutputFull =>
        if step.consumed == 0 && step.produced == 0 {
          fail("zero-progress OutputFull livelock on 10-bit EOB")
        }
      @gzip.Failed(e) =>
        fail(
          "1-byte chunked 10-bit EOB failed: \{Debug::to_repr(e).to_string()}",
        )
    }
  }
  assert_eq(out_1b, 4)
  assert_eq(pos_1b, deflate_bytes.length())
  assert_eq(Bytes::makei(4, i => dst_1b[i]), b"AAAA")
}

///|
test "GzipMemberStream reports base_offset-relative bytes_consumed and resets counters on MemberEnd" {
  let m1_raw = b"member-one-base-offset-test"
  let m2_raw = b"member-two-after-reset"
  let m1 = @gzip.compress(m1_raw, level=6)
  let m2 = @gzip.compress(m2_raw, level=6)
  let n1 = m1.length().to_int64()
  let n2 = m2.length().to_int64()

  let st = @gzip.GzipMemberStream::new(base_offset=100L)
  assert_true(st.is_idle())
  assert_eq(st.bytes_consumed(), 0L)
  assert_eq(st.current_member_offset(), 100L)
  assert_eq(st.current_member_bytes(), 0L)

  let dst = FixedArray::make(256, b'\x00')
  let s1 = st.step(m1[:], dst, 0, dst.length())
  assert_eq(s1.consumed, m1.length())
  assert_eq(s1.produced, m1_raw.length())
  assert_eq(Bytes::makei(s1.produced, i => dst[i]), m1_raw)
  assert_eq(s1.status, @gzip.MemberEnd(100L, n1, @gzip.crc32(m1_raw)))
  assert_true(st.is_idle())
  // bytes_consumed() must be relative to base_offset (n1, NOT 100L + n1)
  assert_eq(st.bytes_consumed(), n1)
  assert_eq(st.current_member_offset(), 100L + n1)
  assert_eq(st.current_member_bytes(), 0L)

  // Stepping on empty EOF after MemberEnd preserves idle state and reset counters
  let s_eof = st.step(b""[:], dst, 0, dst.length())
  assert_true(s_eof.status is @gzip.NeedMoreInput)
  assert_eq(s_eof.consumed, 0)
  assert_eq(s_eof.produced, 0)
  assert_true(st.is_idle())
  assert_eq(st.bytes_consumed(), n1)
  assert_eq(st.current_member_offset(), 100L + n1)
  assert_eq(st.current_member_bytes(), 0L)

  // Subsequent truncated 2nd member starts from 0L compressed bytes at 100L + n1
  let s2a = st.step(m2[0:6], dst, 0, dst.length())
  assert_true(s2a.status is @gzip.NeedMoreInput)
  assert_eq(s2a.consumed, 6)
  assert_eq(s2a.produced, 0)
  assert_false(st.is_idle())
  assert_eq(st.current_member_offset(), 100L + n1)
  assert_eq(st.current_member_bytes(), 6L)
  assert_eq(st.bytes_consumed(), n1 + 6L)

  // Finishing the 2nd member reports exact offset 100L + n1 and resets again on MemberEnd
  let s2b = st.step(m2[6:m2.length()], dst, 0, dst.length())
  assert_eq(s2b.status, @gzip.MemberEnd(100L + n1, n2, @gzip.crc32(m2_raw)))
  assert_eq(Bytes::makei(s2b.produced, i => dst[i]), m2_raw)
  assert_true(st.is_idle())
  assert_eq(st.bytes_consumed(), n1 + n2)
  assert_eq(st.current_member_offset(), 100L + n1 + n2)
  assert_eq(st.current_member_bytes(), 0L)

  st.reset(base_offset=250L)
  assert_true(st.is_idle())
  assert_eq(st.bytes_consumed(), 0L)
  assert_eq(st.current_member_offset(), 250L)
  assert_eq(st.current_member_bytes(), 0L)
}
