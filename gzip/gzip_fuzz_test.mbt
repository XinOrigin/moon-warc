///|
fn gzip_fuzz_next(state : UInt64) -> UInt64 {
  state * 6364136223846793005UL + 1442695040888963407UL
}

///|
fn gzip_fuzz_bytes(len : Int32, seed : UInt64) -> Bytes {
  let mut state = seed
  Bytes::makei(len, fn(_i) {
    state = gzip_fuzz_next(state)
    ((state >> 33) & 0xffUL).to_int().to_byte()
  })
}

///|
fn gzip_fuzz_u16(buf : @buffer.Buffer, v : Int32) -> Unit {
  buf.write_byte((v & 0xff).to_byte())
  buf.write_byte(((v >> 8) & 0xff).to_byte())
}

///|
fn gzip_fuzz_u32(buf : @buffer.Buffer, v : UInt32) -> Unit {
  buf.write_byte((v & 0xffU).to_byte())
  buf.write_byte(((v >> 8) & 0xffU).to_byte())
  buf.write_byte(((v >> 16) & 0xffU).to_byte())
  buf.write_byte(((v >> 24) & 0xffU).to_byte())
}

///|
fn gzip_fuzz_set(src : Bytes, idx : Int32, value : Byte) -> Bytes {
  let out = @buffer.Buffer()
  out.write_bytesview(src[0:idx][:])
  out.write_byte(value)
  out.write_bytesview(src[idx + 1:][:])
  out.to_bytes()
}

///|
fn gzip_fuzz_member(
  payload : Bytes,
  flg~ : Int32 = 0,
  extra~ : Bytes = b"",
  name~ : Bytes = b"",
  comment~ : Bytes = b"",
  hcrc_ok~ : Bool = true,
  level~ : Int32 = 6,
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
    gzip_fuzz_u16(hdr, extra.length())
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
  if (flg & 0x02) != 0 {
    let hcrc = @gzip.crc32(hdr.to_bytes()[:]) & 0xffffU
    let value = if hcrc_ok { hcrc } else { hcrc ^ 0x0001U }
    gzip_fuzz_u16(hdr, value.reinterpret_as_int())
  }
  let deflated = @gzip.deflate_raw(payload, level~)
  hdr.write_bytesview(deflated[:])
  gzip_fuzz_u32(hdr, @gzip.crc32(payload))
  gzip_fuzz_u32(hdr, payload.length().reinterpret_as_uint())
  hdr.to_bytes()
}

///|
test "gzip fuzz: random payloads round-trip across levels, members, and 1-byte streaming chunks" {
  let lengths = [0, 1, 2, 3, 5, 17, 63, 64, 65, 127, 128, 129, 257, 1000, 4097]
  for len in lengths {
    let payload = gzip_fuzz_bytes(
      len,
      (len.to_uint64() + 5UL) * 0x9e3779b97f4a7c15UL,
    )
    for level in [0, 1, 6, 9] {
      let gz = @gzip.compress(payload, level~)
      assert_eq(@gzip.decompress(gz[:]), Ok(payload))
      let members = @gzip.decompress_members(gz[:]).unwrap()
      assert_eq(members.length(), 1)
      assert_eq(members[0].compressed_offset, 0L)
      assert_eq(members[0].compressed_length, gz.length().to_int64())
      assert_eq(members[0].uncompressed, payload)
      assert_eq(members[0].crc32, @gzip.crc32(payload))
      // InflateStream and GzipMemberStream with 1-byte input/output chunks
      let deflated = @gzip.deflate_raw(payload, level~)
      match stream_inflate_chunked(deflated[:], 1, 1) {
        Ok((decoded, consumed)) => {
          assert_eq(decoded, payload)
          assert_eq(consumed, deflated.length())
        }
        Err(e) =>
          fail(
            "InflateStream 1B round-trip failed len=\{len} level=\{level}: \{Debug::to_repr(e).to_string()}",
          )
      }
      match stream_gzip_members_chunked(gz[:], 1, 1) {
        Ok(streamed) => {
          assert_eq(streamed.length(), 1)
          assert_eq(streamed[0].0, 0L)
          assert_eq(streamed[0].1, gz.length().to_int64())
          assert_eq(streamed[0].2, @gzip.crc32(payload))
          assert_eq(streamed[0].3, payload)
        }
        Err(e) =>
          fail(
            "GzipMemberStream 1B round-trip failed len=\{len} level=\{level}: \{Debug::to_repr(e).to_string()}",
          )
      }
    }
  }
}

///|
test "gzip fuzz: FEXTRA/FNAME/FCOMMENT/FHCRC header combinations and malformed headers" {
  let payload = b"header-fuzz-payload-0123456789"
  let variants : Array[(Int32, Bytes, Bytes, Bytes)] = [
    (0x00, b"", b"", b""),
    (0x04, b"", b"", b""),
    (0x04, b"\x01\x02\x03\x04", b"", b""),
    (0x08, b"", b"", b""),
    (0x08, b"", b"file.warc.gz", b""),
    (0x10, b"", b"", b""),
    (0x10, b"", b"", b"a comment"),
    (0x02, b"", b"", b""),
    (0x1e, b"ex", b"name", b"comment"),
  ]
  for v in variants {
    let (flg, extra, name, comment) = v
    let gz = gzip_fuzz_member(payload, flg~, extra~, name~, comment~)
    assert_eq(@gzip.decompress(gz[:]), Ok(payload))
    match stream_gzip_members_chunked(gz[:], 1, 3) {
      Ok(members) => {
        assert_eq(members.length(), 1)
        assert_eq(members[0].1, gz.length().to_int64())
        assert_eq(members[0].3, payload)
      }
      Err(e) =>
        fail(
          "GzipMemberStream header variant flg=\{flg} failed: \{Debug::to_repr(e).to_string()}",
        )
    }
  }
  // Bad FHCRC16 must fail closed in both one-shot and streaming decoders.
  let bad_hcrc = gzip_fuzz_member(payload, flg=0x02, hcrc_ok=false)
  assert_true(@gzip.decompress(bad_hcrc[:]) is Err(@gzip.ChecksumMismatch(_)))
  assert_true(
    stream_gzip_members_chunked(bad_hcrc[:], 1, 4)
    is Err(@gzip.ChecksumMismatch(_)),
  )
  // Reserved flags, unsupported CM, and bad magic must fail closed.
  let base = gzip_fuzz_member(payload)
  let reserved = gzip_fuzz_set(base, 3, b'\x20')
  assert_true(@gzip.decompress(reserved[:]) is Err(@gzip.InvalidHeader(_)))
  let bad_cm = gzip_fuzz_set(base, 2, b'\x09')
  assert_true(@gzip.decompress(bad_cm[:]) is Err(@gzip.InvalidHeader(_)))
  let bad_magic = gzip_fuzz_set(base, 0, b'\x00')
  assert_true(@gzip.decompress(bad_magic[:]) is Err(@gzip.InvalidHeader(_)))
  // Truncation at every byte boundary must never panic and must fail closed.
  for cut in 0..<base.length() {
    let truncated = base[0:cut]
    match @gzip.try_decompress_member(truncated[:]) {
      @gzip.Parsed(_, _) => fail("truncated gzip member parsed at cut=\{cut}")
      @gzip.NeedMoreInput | @gzip.Failed(_) => ()
    }
    if cut == 0 {
      assert_eq(@gzip.decompress(truncated[:]), Ok(b""))
      assert_eq(stream_gzip_members_chunked(truncated[:], 1, 2), Ok([]))
    } else {
      assert_true(@gzip.decompress(truncated[:]) is Err(_))
      assert_true(stream_gzip_members_chunked(truncated[:], 1, 2) is Err(_))
    }
  }
}

///|
test "gzip fuzz: multi-member offsets, empty members, early stop, and compressed limits" {
  let p1 = gzip_fuzz_bytes(200, 0x1111111111111111UL)
  let p2 = b""
  let p3 = gzip_fuzz_bytes(50, 0x3333333333333333UL)
  let m1 = gzip_fuzz_member(p1, flg=0x08, name=b"one")
  let m2 = gzip_fuzz_member(p2, flg=0x10, comment=b"empty")
  let m3 = gzip_fuzz_member(p3, flg=0x04, extra=b"\xaa\xbb")
  let multi = m1 + m2 + m3
  assert_eq(@gzip.decompress(multi[:]), Ok(p1 + p3))
  let members = @gzip.decompress_members(multi[:]).unwrap()
  assert_eq(members.length(), 3)
  assert_eq(members[0].compressed_offset, 0L)
  assert_eq(members[0].compressed_length, m1.length().to_int64())
  assert_eq(members[1].compressed_offset, m1.length().to_int64())
  assert_eq(members[1].compressed_length, m2.length().to_int64())
  assert_eq(
    members[2].compressed_offset,
    (m1.length() + m2.length()).to_int64(),
  )
  assert_eq(members[2].compressed_length, m3.length().to_int64())
  assert_eq(members[0].uncompressed, p1)
  assert_eq(members[1].uncompressed, p2)
  assert_eq(members[2].uncompressed, p3)
  match stream_gzip_members_chunked(multi[:], 1, 5) {
    Ok(streamed) => {
      assert_eq(streamed.length(), 3)
      assert_eq(streamed[0].1, m1.length().to_int64())
      assert_eq(streamed[1].1, m2.length().to_int64())
      assert_eq(streamed[2].1, m3.length().to_int64())
    }
    Err(e) =>
      fail("multi-member 1B streaming failed: \{Debug::to_repr(e).to_string()}")
  }
  // scan_members_while early stop after the first member
  let mut seen = 0
  let count = @gzip.scan_members_while(multi[:], fn(_m) {
    seen = seen + 1
    false
  }).unwrap()
  assert_eq(count, 1L)
  assert_eq(seen, 1)
  // Per-member compressed limit: exact length succeeds, one byte less fails.
  let max_len = if m1.length() > m2.length() {
    m1.length()
  } else {
    m2.length()
  }
  let max_len = if max_len > m3.length() { max_len } else { m3.length() }
  assert_eq(
    @gzip.scan_members_while(
      multi[:],
      max_compressed_bytes=max_len.to_int64(),
      fn(_m) { true },
    ),
    Ok(3L),
  )
  assert_true(
    @gzip.scan_members_while(
      multi[:],
      max_compressed_bytes=(max_len - 1).to_int64(),
      fn(_m) { true },
    )
    is Err(@gzip.LimitExceeded(_)),
  )
  assert_true(
    stream_gzip_members_chunked(
      multi[:],
      1,
      4,
      max_compressed_bytes=(max_len - 1).to_int64(),
    )
    is Err(@gzip.LimitExceeded(_)),
  )
  // Aggregate output limit across members: exact succeeds, one less fails.
  let total_out = p1.length() + p3.length()
  assert_eq(@gzip.decompress(multi[:], max_output_bytes=total_out), Ok(p1 + p3))
  assert_true(
    @gzip.decompress(multi[:], max_output_bytes=total_out - 1)
    is Err(@gzip.LimitExceeded(_)),
  )
}

///|
test "gzip fuzz: CRC-32/ISIZE mismatch, trailing garbage, and inflate_raw trailing-byte accounting" {
  let payload = gzip_fuzz_bytes(333, 0xabcdef0123456789UL)
  let gz = @gzip.compress(payload, level=6)
  // Flip CRC-32 trailer byte
  let bad_crc = gzip_fuzz_set(
    gz,
    gz.length() - 8,
    (gz[gz.length() - 8].to_int() ^ 1).to_byte(),
  )
  assert_true(@gzip.decompress(bad_crc[:]) is Err(@gzip.ChecksumMismatch(_)))
  assert_true(
    stream_gzip_members_chunked(bad_crc[:], 1, 7)
    is Err(@gzip.ChecksumMismatch(_)),
  )
  // Flip ISIZE trailer byte
  let bad_isize = gzip_fuzz_set(
    gz,
    gz.length() - 4,
    (gz[gz.length() - 4].to_int() ^ 1).to_byte(),
  )
  assert_true(@gzip.decompress(bad_isize[:]) is Err(@gzip.SizeMismatch(_)))
  // Truncated trailer
  for cut in [1, 2, 3, 4, 5, 6, 7] {
    assert_true(@gzip.decompress(gz[0:gz.length() - cut]) is Err(_))
  }
  // Trailing garbage after a valid member is rejected
  assert_true(@gzip.decompress(gz + b"GARBAGE") is Err(_))
  // inflate_raw consumed excludes trailing bytes for every trailing length
  let deflated = @gzip.deflate_raw(payload, level=6)
  for extra_len in [0, 1, 2, 3, 7, 16, 64] {
    let extra = gzip_fuzz_bytes(
      extra_len,
      (extra_len.to_uint64() + 1UL) * 0x94d049bb133111ebUL,
    )
    let combined = deflated + extra
    match @gzip.inflate_raw(combined[:]) {
      Ok((decoded, consumed)) => {
        assert_eq(decoded, payload)
        assert_eq(consumed, deflated.length())
      }
      Err(e) =>
        fail(
          "inflate_raw trailing bytes failed extra=\{extra_len}: \{Debug::to_repr(e).to_string()}",
        )
    }
    // start offset variant
    let prefixed = b"PREFIX" + combined
    match @gzip.inflate_raw(prefixed[:], start=6) {
      Ok((decoded, consumed)) => {
        assert_eq(decoded, payload)
        assert_eq(consumed, 6 + deflated.length())
      }
      Err(e) =>
        fail(
          "inflate_raw start offset failed extra=\{extra_len}: \{Debug::to_repr(e).to_string()}",
        )
    }
  }
  // max_output_bytes exact vs one less
  assert_eq(
    @gzip.inflate_raw(deflated[:], max_output_bytes=payload.length()),
    Ok((payload, deflated.length())),
  )
  assert_true(
    @gzip.inflate_raw(deflated[:], max_output_bytes=payload.length() - 1)
    is Err(@gzip.LimitExceeded(_)),
  )
  // CRC-32 incremental hasher matches one-shot across random chunk splits
  let h = @gzip.Crc32Hasher::new()
  let mut pos = 0
  let mut state = 0x5555555555555555UL
  while pos < payload.length() {
    state = gzip_fuzz_next(state)
    let step = (state >> 33).to_int() % 17 + 1
    let end = if pos + step > payload.length() {
      payload.length()
    } else {
      pos + step
    }
    h.update(payload[pos:end])
    pos = end
  }
  assert_eq(h.finalize(), @gzip.crc32(payload))
}
