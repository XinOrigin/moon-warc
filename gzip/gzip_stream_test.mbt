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
) -> Result[Array[(Int64, Int64, UInt32, Bytes)], @gzip.GzipError] {
  let st = @gzip.GzipMemberStream::new(max_member_output_bytes~)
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
