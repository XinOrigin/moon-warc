///|
fn gzip_prop_next(state : UInt64) -> UInt64 {
  state * 6364136223846793005UL + 1442695040888963407UL
}

///|
fn gzip_prop_pick(state : UInt64, n : Int32) -> Int32 {
  ((state >> 33).to_int() % n + n) % n
}

///|
fn gzip_prop_bytes(len : Int32, seed : UInt64) -> Bytes {
  let mut state = seed
  Bytes::makei(len, fn(_i) {
    state = gzip_prop_next(state)
    ((state >> 33) & 0xffUL).to_int().to_byte()
  })
}

///|
fn gzip_prop_u16(buf : @buffer.Buffer, v : Int32) -> Unit {
  buf.write_byte((v & 0xff).to_byte())
  buf.write_byte(((v >> 8) & 0xff).to_byte())
}

///|
fn gzip_prop_u32(buf : @buffer.Buffer, v : UInt32) -> Unit {
  buf.write_byte((v & 0xffU).to_byte())
  buf.write_byte(((v >> 8) & 0xffU).to_byte())
  buf.write_byte(((v >> 16) & 0xffU).to_byte())
  buf.write_byte(((v >> 24) & 0xffU).to_byte())
}

///|
fn gzip_prop_set(src : Bytes, idx : Int32, value : Byte) -> Bytes {
  let out = @buffer.Buffer()
  out.write_bytesview(src[0:idx][:])
  out.write_byte(value)
  out.write_bytesview(src[idx + 1:][:])
  out.to_bytes()
}

///|
fn gzip_prop_member(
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
    gzip_prop_u16(hdr, extra.length())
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
    gzip_prop_u16(hdr, value.reinterpret_as_int())
  }
  let deflated = @gzip.deflate_raw(payload, level~)
  hdr.write_bytesview(deflated[:])
  gzip_prop_u32(hdr, @gzip.crc32(payload))
  gzip_prop_u32(hdr, payload.length().reinterpret_as_uint())
  hdr.to_bytes()
}

///|
fn gzip_prop_stream_inflate_random(
  deflated : BytesView,
  seed : UInt64,
  max_output_bytes~ : Int64 = 67108864L,
) -> Result[(Bytes, Int32), @gzip.GzipError] {
  let st = @gzip.InflateStream::new(max_output_bytes~)
  let mut state = seed
  let out = @buffer.Buffer()
  let mut pos = 0
  let mut total_consumed = 0
  let mut idle_steps = 0
  while true {
    state = gzip_prop_next(state)
    let in_chunk = 1 + gzip_prop_pick(state, 17)
    state = gzip_prop_next(state)
    let out_chunk = 1 + gzip_prop_pick(state, 37)
    let dst = FixedArray::make(out_chunk, b'\x00')
    let end = if pos + in_chunk > deflated.length() {
      deflated.length()
    } else {
      pos + in_chunk
    }
    let step = st.step(deflated[pos:end], dst, 0, out_chunk)
    pos = pos + step.consumed
    total_consumed = total_consumed + step.consumed
    for i in 0..<step.produced {
      out.write_byte(dst[i])
    }
    match step.status {
      StreamEnd => return Ok((out.to_bytes(), total_consumed))
      Failed(e) => return Err(e)
      OutputFull => idle_steps = 0
      NeedMoreInput =>
        if end == deflated.length() && step.consumed == 0 && step.produced == 0 {
          return Err(@gzip.UnexpectedEof("truncated test stream"))
        } else if step.consumed == 0 && step.produced == 0 {
          idle_steps = idle_steps + 1
          if idle_steps > 8 {
            return Err(@gzip.UnexpectedEof("no progress in InflateStream"))
          }
        } else {
          idle_steps = 0
        }
    }
  }
  Ok((out.to_bytes(), total_consumed))
}

///|
fn gzip_prop_stream_members_random(
  gz : BytesView,
  seed : UInt64,
  max_member_output_bytes~ : Int64 = 67108864L,
  max_compressed_bytes~ : Int64 = -1L,
  base_offset~ : Int64 = 0L,
) -> Result[Array[(Int64, Int64, UInt32, Bytes)], @gzip.GzipError] {
  let st = @gzip.GzipMemberStream::new(
    base_offset~,
    max_member_output_bytes~,
    max_compressed_bytes~,
  )
  let mut state = seed
  let cur = @buffer.Buffer()
  let out : Array[(Int64, Int64, UInt32, Bytes)] = []
  let mut pos = 0
  let mut idle_steps = 0
  while pos < gz.length() || !st.is_idle() {
    state = gzip_prop_next(state)
    let in_chunk = 1 + gzip_prop_pick(state, 19)
    state = gzip_prop_next(state)
    let out_chunk = 1 + gzip_prop_pick(state, 41)
    let dst = FixedArray::make(out_chunk, b'\x00')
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
        idle_steps = 0
      }
      Failed(e) => return Err(e)
      OutputFull => idle_steps = 0
      NeedMoreInput =>
        if pos >= gz.length() && step.consumed == 0 && step.produced == 0 {
          if st.is_idle() {
            break
          }
          return Err(@gzip.UnexpectedEof("truncated gzip member"))
        } else if step.consumed == 0 && step.produced == 0 {
          idle_steps = idle_steps + 1
          if idle_steps > 8 {
            return Err(@gzip.UnexpectedEof("no progress in GzipMemberStream"))
          }
        } else {
          idle_steps = 0
        }
    }
  }
  Ok(out)
}

///|
fn gzip_prop_concat(payloads : Array[Bytes]) -> Bytes {
  let out = @buffer.Buffer()
  for p in payloads {
    out.write_bytesview(p[:])
  }
  out.to_bytes()
}

///|
test "gzip property: random payloads round-trip across levels and output limits" {
  let lengths = [
    0, 1, 2, 3, 4, 5, 7, 15, 31, 63, 64, 65, 127, 128, 129, 255, 256, 257, 258, 259,
    511, 512, 1000, 4096, 32768, 32769, 65535, 65536,
  ]
  let levels = [-1, 0, 1, 5, 6, 9, 100]
  for seed in 0..<lengths.length() {
    let len = lengths[seed]
    let payload = gzip_prop_bytes(
      len,
      (seed.to_uint64() + 1UL) * 0x9e3779b97f4a7c15UL,
    )
    for level in levels {
      let gz = @gzip.compress(payload, level~)
      assert_eq(@gzip.decompress(gz[:]), Ok(payload))
      let members = @gzip.decompress_members(gz[:]).unwrap()
      assert_eq(members.length(), 1)
      assert_eq(members[0].compressed_offset, 0L)
      assert_eq(members[0].compressed_length, gz.length().to_int64())
      assert_eq(members[0].uncompressed, payload)
      assert_eq(members[0].crc32, @gzip.crc32(payload))
      match @gzip.try_decompress_member(gz[:]) {
        @gzip.Parsed(m, next_pos) => {
          assert_eq(next_pos, gz.length())
          assert_eq(m.uncompressed, payload)
          assert_eq(m.crc32, @gzip.crc32(payload))
        }
        _ => fail("try_decompress_member failed on valid gzip")
      }
      // Header/trailer wire invariants.
      assert_eq(gz[0], b'\x1f')
      assert_eq(gz[1], b'\x8b')
      assert_eq(gz[2], b'\x08')
      assert_eq(gz[3], b'\x00')
      assert_eq(gz[9], b'\xff')
      let trailer_crc = gz[gz.length() - 8].to_uint() |
        (gz[gz.length() - 7].to_uint() << 8) |
        (gz[gz.length() - 6].to_uint() << 16) |
        (gz[gz.length() - 5].to_uint() << 24)
      let trailer_isize = gz[gz.length() - 4].to_uint() |
        (gz[gz.length() - 3].to_uint() << 8) |
        (gz[gz.length() - 2].to_uint() << 16) |
        (gz[gz.length() - 1].to_uint() << 24)
      assert_eq(trailer_crc, @gzip.crc32(payload))
      assert_eq(trailer_isize, payload.length().reinterpret_as_uint())
      // Raw DEFLATE round-trip and exact max_output_bytes boundary.
      let deflated = @gzip.deflate_raw(payload, level~)
      assert_eq(
        @gzip.inflate_raw(deflated[:]),
        Ok((payload, deflated.length())),
      )
      assert_eq(
        @gzip.inflate_raw(deflated[:], max_output_bytes=payload.length()),
        Ok((payload, deflated.length())),
      )
      if payload.length() > 0 {
        assert_true(
          @gzip.inflate_raw(deflated[:], max_output_bytes=payload.length() - 1)
          is Err(@gzip.LimitExceeded(_)),
        )
      }
      // Random chunk streaming for InflateStream and GzipMemberStream.
      match
        gzip_prop_stream_inflate_random(deflated[:], seed.to_uint64() + 31UL) {
        Ok((decoded, consumed)) => {
          assert_eq(decoded, payload)
          assert_eq(consumed, deflated.length())
        }
        Err(_) => fail("InflateStream random streaming failed")
      }
      match gzip_prop_stream_members_random(gz[:], seed.to_uint64() + 53UL) {
        Ok(streamed) => {
          assert_eq(streamed.length(), 1)
          assert_eq(streamed[0].0, 0L)
          assert_eq(streamed[0].1, gz.length().to_int64())
          assert_eq(streamed[0].2, @gzip.crc32(payload))
          assert_eq(streamed[0].3, payload)
        }
        Err(_) => fail("GzipMemberStream random streaming failed")
      }
    }
  }
}

///|
test "gzip property: random deflate bitstreams never panic and streaming matches one-shot" {
  for seed in 0..<240 {
    let mut state = (seed.to_uint64() + 7UL) * 0xbf58476d1ce4e5b9UL
    state = gzip_prop_next(state)
    let len = gzip_prop_pick(state, 72)
    let raw = gzip_prop_bytes(len, state ^ 0x5555555555555555UL)
    let cap = 4096
    let one_shot = @gzip.inflate_raw(raw[:], max_output_bytes=cap)
    let streamed = gzip_prop_stream_inflate_random(
      raw[:],
      seed.to_uint64() + 101UL,
      max_output_bytes=cap.to_int64(),
    )
    match one_shot {
      Ok((out, consumed)) => {
        assert_true(consumed >= 0 && consumed <= raw.length())
        assert_true(out.length() <= cap)
        match streamed {
          Ok((sout, sconsumed)) => {
            assert_eq(sout, out)
            assert_true(sconsumed >= 0 && sconsumed <= raw.length())
          }
          Err(_) => fail("InflateStream failed where inflate_raw succeeded")
        }
      }
      Err(_) =>
        match streamed {
          Ok(_) => fail("InflateStream succeeded where inflate_raw failed")
          Err(_) => ()
        }
    }
  }
  // Truncation at every byte boundary of valid DEFLATE streams must fail closed.
  let payload = gzip_prop_bytes(180, 0x123456789abcdefUL)
  for level in [0, 1, 6, 9] {
    let deflated = @gzip.deflate_raw(payload, level~)
    for cut in 0..<deflated.length() {
      assert_true(@gzip.inflate_raw(deflated[0:cut]) is Err(_))
    }
    assert_eq(@gzip.inflate_raw(deflated[:]), Ok((payload, deflated.length())))
  }
  // Single-byte mutations of a valid DEFLATE stream never panic and stay within limits.
  let deflated = @gzip.deflate_raw(payload, level=6)
  for i in 0..<deflated.length() {
    for
      mutated in [
        gzip_prop_set(deflated, i, (deflated[i].to_int() ^ 0x01).to_byte()),
        gzip_prop_set(deflated, i, b'\x00'),
        gzip_prop_set(deflated, i, b'\xff'),
      ] {
      match @gzip.inflate_raw(mutated[:], max_output_bytes=1024) {
        Ok((out, consumed)) => {
          assert_true(out.length() <= 1024)
          assert_true(consumed >= 0 && consumed <= mutated.length())
          match
            gzip_prop_stream_inflate_random(
              mutated[:],
              9UL,
              max_output_bytes=1024L,
            ) {
            Ok((sout, _)) => assert_eq(sout, out)
            Err(_) => ()
          }
        }
        Err(_) => ()
      }
    }
  }
}

///|
fn gzip_prop_stored_block(
  data : Bytes,
  is_final~ : Bool,
  corrupt_nlen~ : Bool = false,
) -> Bytes {
  let out = @buffer.Buffer()
  out.write_byte(if is_final { b'\x01' } else { b'\x00' })
  let len = data.length()
  let nlen = if corrupt_nlen { len ^ 0xffff ^ 0x0001 } else { len ^ 0xffff }
  gzip_prop_u16(out, len)
  gzip_prop_u16(out, nlen)
  out.write_bytesview(data[:])
  out.to_bytes()
}

///|
test "gzip property: stored block boundaries and LEN/NLEN validation" {
  for len in [0, 1, 2, 255, 256, 65535] {
    let data = gzip_prop_bytes(
      len,
      (len.to_uint64() + 3UL) * 0x94d049bb133111ebUL,
    )
    let raw = gzip_prop_stored_block(data, is_final=true)
    assert_eq(@gzip.inflate_raw(raw[:]), Ok((data, raw.length())))
    assert_eq(
      @gzip.inflate_raw(raw[:], max_output_bytes=len),
      Ok((data, raw.length())),
    )
    if len > 0 {
      assert_true(
        @gzip.inflate_raw(raw[:], max_output_bytes=len - 1)
        is Err(@gzip.LimitExceeded(_)),
      )
    }
    let bad = gzip_prop_stored_block(data, is_final=true, corrupt_nlen=true)
    assert_true(@gzip.inflate_raw(bad[:]) is Err(@gzip.InvalidDeflateStream(_)))
    // Truncated stored payload fails closed.
    if len > 0 {
      assert_true(@gzip.inflate_raw(raw[0:raw.length() - 1]) is Err(_))
    }
  }
  // Multi-block stored stream: non-final block followed by final block.
  let a = gzip_prop_bytes(300, 0x1111111111111111UL)
  let b = gzip_prop_bytes(17, 0x2222222222222222UL)
  let multi = gzip_prop_stored_block(a, is_final=false) +
    gzip_prop_stored_block(b, is_final=true)
  assert_eq(@gzip.inflate_raw(multi[:]), Ok((a + b, multi.length())))
  // Non-final block followed by fixed empty final block.
  let fixed_empty = b"\x03\x00"
  let mixed = gzip_prop_stored_block(a, is_final=false) + fixed_empty
  assert_eq(@gzip.inflate_raw(mixed[:]), Ok((a, mixed.length())))
  // Stored block with trailing bytes reports exact consumed offset.
  let trailing = gzip_prop_stored_block(a, is_final=true) + b"TRAILING"
  match @gzip.inflate_raw(trailing[:]) {
    Ok((out, consumed)) => {
      assert_eq(out, a)
      assert_eq(consumed, trailing.length() - 8)
    }
    Err(_) => fail("stored block with trailing bytes failed")
  }
}

///|
test "gzip property: dynamic Huffman header fuzz never panics" {
  // Prefix BFINAL=1, BTYPE=2 (dynamic) in the low 3 bits, then random header bytes.
  for seed in 0..<240 {
    let mut state = (seed.to_uint64() + 13UL) * 0x9e3779b97f4a7c15UL
    state = gzip_prop_next(state)
    let len = gzip_prop_pick(state, 48)
    let body = gzip_prop_bytes(len, state ^ 0xaaaaaaaaaaaaaaaaUL)
    let raw = b"\x05" + body
    match @gzip.inflate_raw(raw[:], max_output_bytes=2048) {
      Ok((out, consumed)) => {
        assert_true(out.length() <= 2048)
        assert_true(consumed >= 0 && consumed <= raw.length())
      }
      Err(_) => ()
    }
    // Also exercise the streaming decoder on the same random dynamic headers.
    match
      gzip_prop_stream_inflate_random(
        raw[:],
        seed.to_uint64() + 211UL,
        max_output_bytes=2048L,
      ) {
      Ok((out, _)) => assert_true(out.length() <= 2048)
      Err(_) => ()
    }
  }
  // Dynamic block with HLIT/HDIST out of range must fail closed.
  let bad_counts = b"\x05\xff\xff\xff\xff\xff\xff\xff\xff"
  assert_true(
    @gzip.inflate_raw(bad_counts[:]) is Err(@gzip.InvalidDeflateStream(_)),
  )
  // Reserved block type 3 must fail closed.
  assert_true(
    @gzip.inflate_raw(b"\x07\x00") is Err(@gzip.InvalidDeflateStream(_)),
  )
}

///|
test "gzip property: CRC32 incremental chunking and update_fixed_array bounds" {
  for seed in 0..<24 {
    let mut state = (seed.to_uint64() + 19UL) * 0xbf58476d1ce4e5b9UL
    state = gzip_prop_next(state)
    let len = gzip_prop_pick(state, 5000)
    let data = gzip_prop_bytes(len, state ^ 0x3333333333333333UL)
    let expected = @gzip.crc32(data[:])
    let h = @gzip.Crc32Hasher::new()
    let mut pos = 0
    while pos < data.length() {
      state = gzip_prop_next(state)
      let step = 1 + gzip_prop_pick(state, 97)
      let end = if pos + step > data.length() {
        data.length()
      } else {
        pos + step
      }
      h.update(data[pos:end])
      pos = end
    }
    assert_eq(h.finalize(), expected)
    h.reset()
    h.update(data[:])
    assert_eq(h.finalize(), expected)
    // update_fixed_array with offset/length matches the corresponding slice.
    let arr = FixedArray::makei(data.length(), i => data[i])
    let h2 = @gzip.Crc32Hasher::new()
    let off = if data.length() == 0 {
      0
    } else {
      gzip_prop_pick(state, data.length())
    }
    let take = if data.length() == 0 {
      0
    } else {
      gzip_prop_pick(state, data.length() - off + 1)
    }
    h2.update_fixed_array(arr, off, take)
    assert_eq(h2.finalize(), @gzip.crc32(data[off:off + take]))
    // Out-of-bounds fixed-array updates are ignored safely (no panic).
    let h3 = @gzip.Crc32Hasher::new()
    h3.update_fixed_array(arr, -1, 3)
    h3.update_fixed_array(arr, data.length() + 5, 3)
    h3.update_fixed_array(arr, 0, -1)
    assert_eq(h3.finalize(), @gzip.crc32(b""))
  }
  assert_eq(@gzip.crc32(b""), 0U)
  assert_eq(@gzip.crc32(b"123456789"), 0xcbf43926U)
}

///|
test "gzip property: multi-member offsets, early stop, and limit boundaries" {
  for seed in 0..<12 {
    let mut state = (seed.to_uint64() + 23UL) * 0x9e3779b97f4a7c15UL
    state = gzip_prop_next(state)
    let count = 1 + gzip_prop_pick(state, 6)
    let payloads : Array[Bytes] = []
    let members : Array[Bytes] = []
    let flags_pool = [0x00, 0x04, 0x08, 0x10, 0x02, 0x1e]
    for i in 0..<count {
      state = gzip_prop_next(state)
      let len = if i == 0 && seed % 3 == 0 {
        0
      } else {
        gzip_prop_pick(state, 260)
      }
      state = gzip_prop_next(state)
      let payload = gzip_prop_bytes(len, state ^ 0x7777777777777777UL)
      state = gzip_prop_next(state)
      let flg = flags_pool[gzip_prop_pick(state, flags_pool.length())]
      state = gzip_prop_next(state)
      let level = [0, 1, 6, 9][gzip_prop_pick(state, 4)]
      let extra = if (flg & 0x04) != 0 {
        gzip_prop_bytes(gzip_prop_pick(state, 8), state)
      } else {
        b""
      }
      let name = if (flg & 0x08) != 0 { b"member.bin" } else { b"" }
      let comment = if (flg & 0x10) != 0 { b"comment" } else { b"" }
      let m = gzip_prop_member(payload, flg~, extra~, name~, comment~, level~)
      payloads.push(payload)
      members.push(m)
    }
    let multi = gzip_prop_concat(members)
    let expected_out = gzip_prop_concat(payloads)
    assert_eq(@gzip.decompress(multi[:]), Ok(expected_out))
    let decoded = @gzip.decompress_members(multi[:]).unwrap()
    assert_eq(decoded.length(), count)
    let mut off = 0L
    for i in 0..<count {
      assert_eq(decoded[i].compressed_offset, off)
      assert_eq(decoded[i].compressed_length, members[i].length().to_int64())
      assert_eq(decoded[i].uncompressed, payloads[i])
      assert_eq(decoded[i].crc32, @gzip.crc32(payloads[i]))
      off = off + decoded[i].compressed_length
    }
    assert_eq(off, multi.length().to_int64())
    // scan_members_while early stop visits exactly k members and returns k.
    for k in 1..<=count {
      let mut visited = 0
      let res = @gzip.scan_members_while(multi[:], fn(_m) {
        visited = visited + 1
        visited < k
      })
      assert_eq(res, Ok(k.to_int64()))
      assert_eq(visited, k)
    }
    // Per-member compressed limit: exact max succeeds, one less fails.
    let mut max_comp = 0
    for m in members {
      if m.length() > max_comp {
        max_comp = m.length()
      }
    }
    assert_eq(
      @gzip.scan_members_while(
        multi[:],
        max_compressed_bytes=max_comp.to_int64(),
        fn(_m) { true },
      ),
      Ok(count.to_int64()),
    )
    assert_true(
      @gzip.scan_members_while(
        multi[:],
        max_compressed_bytes=(max_comp - 1).to_int64(),
        fn(_m) { true },
      )
      is Err(@gzip.LimitExceeded(_)),
    )
    // Per-member output limit: exact max succeeds, one less fails.
    let mut max_out = 0
    for p in payloads {
      if p.length() > max_out {
        max_out = p.length()
      }
    }
    assert_eq(
      @gzip.decompress_members(multi[:], max_member_output_bytes=max_out),
      Ok(decoded),
    )
    if max_out > 0 {
      assert_true(
        @gzip.decompress_members(multi[:], max_member_output_bytes=max_out - 1)
        is Err(@gzip.LimitExceeded(_)),
      )
    }
    // Aggregate output limit: exact total succeeds, one less fails.
    let total_out = expected_out.length()
    assert_eq(
      @gzip.decompress(multi[:], max_output_bytes=total_out),
      Ok(expected_out),
    )
    if total_out > 0 {
      assert_true(
        @gzip.decompress(multi[:], max_output_bytes=total_out - 1)
        is Err(@gzip.LimitExceeded(_)),
      )
    }
    // Random-chunk GzipMemberStream matches decompress_members.
    match gzip_prop_stream_members_random(multi[:], seed.to_uint64() + 71UL) {
      Ok(streamed) => {
        assert_eq(streamed.length(), count)
        for i in 0..<count {
          assert_eq(streamed[i].0, decoded[i].compressed_offset)
          assert_eq(streamed[i].1, decoded[i].compressed_length)
          assert_eq(streamed[i].2, decoded[i].crc32)
          assert_eq(streamed[i].3, decoded[i].uncompressed)
        }
      }
      Err(_) => fail("random-chunk multi-member streaming failed")
    }
  }
}

///|
test "gzip property: GzipMemberStream random chunk/output sizes and base_offset/reset" {
  let payloads = [
    gzip_prop_bytes(0, 1UL),
    gzip_prop_bytes(1, 2UL),
    gzip_prop_bytes(257, 3UL),
    gzip_prop_bytes(4096, 4UL),
  ]
  let members = [
    gzip_prop_member(payloads[0], flg=0x08, name=b"empty"),
    gzip_prop_member(payloads[1], flg=0x04, extra=b"\x01\x02"),
    gzip_prop_member(payloads[2], flg=0x10, comment=b"comment"),
    gzip_prop_member(
      payloads[3],
      flg=0x1e,
      extra=b"ex",
      name=b"n",
      comment=b"c",
    ),
  ]
  let multi = gzip_prop_concat(members)
  let decoded = @gzip.decompress_members(multi[:]).unwrap()
  // Random chunk/output sizes with a non-zero base_offset shift offsets.
  match gzip_prop_stream_members_random(multi[:], 0x1234UL, base_offset=500L) {
    Ok(streamed) => {
      assert_eq(streamed.length(), 4)
      for i in 0..<4 {
        assert_eq(streamed[i].0, 500L + decoded[i].compressed_offset)
        assert_eq(streamed[i].1, decoded[i].compressed_length)
        assert_eq(streamed[i].2, decoded[i].crc32)
        assert_eq(streamed[i].3, decoded[i].uncompressed)
      }
    }
    Err(_) => fail("random-chunk base_offset streaming failed")
  }
  // Zero-length output buffer steps never panic and produce nothing; retrying with
  // output space completes the member cleanly.
  let st = @gzip.GzipMemberStream::new()
  let dst0 = FixedArray::make(0, b'\x00')
  let first_step = st.step(members[1][:], dst0, 0, 0)
  assert_eq(first_step.produced, 0)
  assert_true(first_step.consumed <= members[1].length())
  let dst = FixedArray::make(4096, b'\x00')
  let mut pos = first_step.consumed
  let mut produced = 0
  let mut finished = false
  let mut steps = 0
  while !finished {
    steps = steps + 1
    assert_true(steps < 1000)
    let end = if pos + 7 > members[1].length() {
      members[1].length()
    } else {
      pos + 7
    }
    let step = st.step(members[1][pos:end], dst, 0, dst.length())
    pos = pos + step.consumed
    produced = produced + step.produced
    match step.status {
      @gzip.MemberEnd(_, _, _) => finished = true
      @gzip.Failed(e) =>
        fail("zero-output recovery failed: \{Debug::to_repr(e).to_string()}")
      @gzip.OutputFull | @gzip.NeedMoreInput => ()
    }
  }
  assert_eq(produced, payloads[1].length())
  // Exact per-member compressed limit succeeds; one less fails.
  let max_comp = members[3].length()
  assert_eq(
    gzip_prop_stream_members_random(
      multi[:],
      7UL,
      max_compressed_bytes=max_comp.to_int64(),
    )
    .unwrap()
    .length(),
    4,
  )
  assert_true(
    gzip_prop_stream_members_random(
      multi[:],
      7UL,
      max_compressed_bytes=(max_comp - 1).to_int64(),
    )
    is Err(@gzip.LimitExceeded(_)),
  )
  // Exact per-member output limit succeeds; one less fails.
  assert_eq(
    gzip_prop_stream_members_random(
      multi[:],
      8UL,
      max_member_output_bytes=4096L,
    )
    .unwrap()
    .length(),
    4,
  )
  assert_true(
    gzip_prop_stream_members_random(
      multi[:],
      8UL,
      max_member_output_bytes=4095L,
    )
    is Err(@gzip.LimitExceeded(_)),
  )
  // reset() updates base_offset and optional limits while preserving omitted limits.
  let st2 = @gzip.GzipMemberStream::new(
    base_offset=10L,
    max_member_output_bytes=4096L,
    max_compressed_bytes=100000L,
  )
  let dst = FixedArray::make(4096, b'\x00')
  let first = st2.step(members[0][:], dst, 0, dst.length())
  assert_true(first.status is @gzip.MemberEnd(10L, _, _))
  st2.reset(base_offset=200L, max_member_output_bytes=4096L)
  assert_true(st2.is_idle())
  assert_eq(st2.bytes_consumed(), 0L)
  assert_eq(st2.current_member_offset(), 200L)
  let second = st2.step(members[1][:], dst, 0, dst.length())
  assert_true(second.status is @gzip.MemberEnd(200L, _, _))
  assert_eq(st2.bytes_consumed(), members[1].length().to_int64())
  // Omitted max_compressed_bytes is preserved across reset (still 100000L).
  st2.reset(base_offset=0L)
  let third = st2.step(members[2][:], dst, 0, dst.length())
  assert_true(third.status is @gzip.MemberEnd(0L, _, _))
}

///|
test "gzip property: truncation at every byte boundary and single-byte mutations" {
  let payloads = [
    gzip_prop_bytes(40, 0x1111111111111111UL),
    gzip_prop_bytes(0, 0x2222222222222222UL),
    gzip_prop_bytes(300, 0x3333333333333333UL),
  ]
  let members = [
    gzip_prop_member(payloads[0], level=6),
    gzip_prop_member(payloads[1], flg=0x08, name=b"empty", level=0),
    gzip_prop_member(payloads[2], flg=0x04, extra=b"\xaa\xbb", level=1),
  ]
  let multi = gzip_prop_concat(members)
  let boundaries : Array[Int32] = [0]
  let mut acc = 0
  for m in members {
    acc = acc + m.length()
    boundaries.push(acc)
  }
  assert_eq(boundaries[boundaries.length() - 1], multi.length())
  for cut in 0..<=multi.length() {
    let prefix = multi[0:cut]
    let boundary_idx = gzip_prop_boundary_index(boundaries, cut)
    let is_boundary = boundary_idx is Some(_)
    match @gzip.decompress(prefix) {
      Ok(out) => {
        assert_true(is_boundary)
        let expected_buf = @buffer.Buffer()
        for j in 0..<boundary_idx.unwrap() {
          expected_buf.write_bytesview(payloads[j][:])
        }
        assert_eq(out, expected_buf.to_bytes())
      }
      Err(_) => assert_false(is_boundary)
    }
    // GzipMemberStream is idle exactly at member boundaries after consuming the prefix.
    let st = @gzip.GzipMemberStream::new()
    let dst = FixedArray::make(64, b'\x00')
    let mut pos = 0
    let mut err = false
    while pos < prefix.length() {
      let end = if pos + 5 > prefix.length() {
        prefix.length()
      } else {
        pos + 5
      }
      let step = st.step(prefix[pos:end], dst, 0, dst.length())
      pos = pos + step.consumed
      match step.status {
        @gzip.Failed(_) => {
          err = true
          break
        }
        @gzip.MemberEnd(_, _, _) => ()
        @gzip.OutputFull | @gzip.NeedMoreInput => ()
      }
      if step.consumed == 0 && step.produced == 0 && pos >= prefix.length() {
        break
      }
    }
    if !err {
      assert_eq(st.is_idle(), is_boundary)
      if is_boundary {
        assert_eq(st.bytes_consumed(), cut.to_int64())
      }
    }
  }
  // Single-byte mutations: decompress and decompress_members agree; streaming never panics.
  for i in 0..<multi.length() {
    for
      mutated in [
        gzip_prop_set(multi, i, (multi[i].to_int() ^ 0x01).to_byte()),
        gzip_prop_set(multi, i, b'\x00'),
        gzip_prop_set(multi, i, b'\xff'),
      ] {
      let d = @gzip.decompress(mutated[:])
      let ms = @gzip.decompress_members(mutated[:])
      match d {
        Ok(out) => {
          let decoded = ms.unwrap()
          let mut concat = b""
          for m in decoded {
            concat = concat + m.uncompressed
          }
          assert_eq(out, concat)
          match gzip_prop_stream_members_random(mutated[:], 3UL) {
            Ok(streamed) => {
              let mut sconcat = b""
              for m in streamed {
                sconcat = sconcat + m.3
              }
              assert_eq(sconcat, out)
            }
            Err(_) => fail("streaming failed where decompress succeeded")
          }
        }
        Err(_) => {
          assert_true(ms is Err(_))
          match gzip_prop_stream_members_random(mutated[:], 3UL) {
            Ok(_) => fail("streaming succeeded where decompress failed")
            Err(_) => ()
          }
        }
      }
    }
  }
}

///|
fn gzip_prop_boundary_index(boundaries : Array[Int32], cut : Int32) -> Int32? {
  for i in 0..<boundaries.length() {
    if boundaries[i] == cut {
      return Some(i)
    }
  }
  None
}

///|
test "gzip property: reentrant scratch slots and nested compress/decompress" {
  let p1 = gzip_prop_bytes(120, 0x4444444444444444UL)
  let p2 = gzip_prop_bytes(60, 0x5555555555555555UL)
  let m1 = gzip_prop_member(p1, level=6)
  let m2 = gzip_prop_member(p2, level=1)
  let multi = m1 + m2
  // Re-enter decompress, deflate_raw, and try_decompress_member from inside scan_members_while.
  let mut seen = 0
  let mut nested_ok = true
  let res = @gzip.scan_members_while(multi[:], fn(m) {
    seen = seen + 1
    let nested_gz = @gzip.compress(m.uncompressed, level=6)
    if @gzip.decompress(nested_gz[:]) != Ok(m.uncompressed) {
      nested_ok = false
    }
    let nested_deflate = @gzip.deflate_raw(m.uncompressed, level=9)
    if @gzip.inflate_raw(nested_deflate[:]) !=
      Ok((m.uncompressed, nested_deflate.length())) {
      nested_ok = false
    }
    match @gzip.try_decompress_member(nested_gz[:]) {
      @gzip.Parsed(nm, next_pos) =>
        if next_pos != nested_gz.length() || nm.uncompressed != m.uncompressed {
          nested_ok = false
        }
      _ => nested_ok = false
    }
    true
  })
  assert_eq(res, Ok(2L))
  assert_eq(seen, 2)
  assert_true(nested_ok)
  // Re-enter scan_members_while from inside decompress_members callback? Covered by nested compress.
  // Nested InflateStream/GzipMemberStream instances remain independent.
  let s1 = @gzip.InflateStream::new()
  let s2 = @gzip.InflateStream::new()
  let d1 = @gzip.deflate_raw(p1, level=6)
  let d2 = @gzip.deflate_raw(p2, level=6)
  let dst1 = FixedArray::make(256, b'\x00')
  let dst2 = FixedArray::make(256, b'\x00')
  let r1 = s1.step(d1[:], dst1, 0, dst1.length())
  let r2 = s2.step(d2[:], dst2, 0, dst2.length())
  assert_true(r1.status is @gzip.StreamEnd)
  assert_true(r2.status is @gzip.StreamEnd)
  assert_eq(Bytes::makei(r1.produced, i => dst1[i]), p1)
  assert_eq(Bytes::makei(r2.produced, i => dst2[i]), p2)
}

///|
test "gzip property: GzipMemberStream rejects impossible compressed budgets early and guards trailing API" {
  let dst = FixedArray::make(64, b'\x00')
  let hdr = b"\x1f\x8b\x08\x00\x00\x00\x00\x00\x00\x03"
  let st_hdr = @gzip.GzipMemberStream::new(max_compressed_bytes=10L)
  let step_hdr = st_hdr.step(hdr[:], dst, 0, dst.length())
  assert_true(step_hdr.status is @gzip.Failed(@gzip.LimitExceeded(_)))
  assert_true(
    @gzip.scan_members_while(hdr[:], max_compressed_bytes=10L, fn(_) { true })
    is Err(@gzip.LimitExceeded(_)),
  )
  let empty_gz = @gzip.compress(b"")
  let st_empty = @gzip.GzipMemberStream::new(max_compressed_bytes=18L)
  let step_empty = st_empty.step(empty_gz[0:18], dst, 0, dst.length())
  assert_true(step_empty.status is @gzip.Failed(@gzip.LimitExceeded(_)))
  assert_true(
    @gzip.scan_members_while(empty_gz[0:18], max_compressed_bytes=18L, fn(_) {
      true
    })
    is Err(@gzip.LimitExceeded(_)),
  )
  let st_exact = @gzip.GzipMemberStream::new(
    max_compressed_bytes=empty_gz.length().to_int64(),
  )
  let step_exact = st_exact.step(empty_gz[:], dst, 0, dst.length())
  assert_true(step_exact.status is @gzip.MemberEnd(0L, _, _))

  // Trailing-byte APIs are inert before StreamEnd and do not corrupt live decoding.
  let payload = gzip_prop_bytes(200, 0xabcdef1234567890UL)
  let gz = @gzip.compress(payload, level=6)
  let deflate_len = gz.length() - 18
  let inflater = @gzip.InflateStream::new()
  let small_dst = FixedArray::make(8, b'\x00')
  let mut consumed = 0
  let mut produced = 0
  let mut ended = false
  while !ended {
    let step = inflater.step(
      gz[10:10 + deflate_len],
      small_dst,
      0,
      small_dst.length(),
    )
    consumed = consumed + step.consumed
    produced = produced + step.produced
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
  assert_eq(produced, payload.length())
  assert_eq(consumed, deflate_len)
}

///|
fn gzip_prop_push_bits(bits : Array[Int32], value : Int32, n : Int32) -> Unit {
  for i in 0..<n {
    bits.push((value >> i) & 1)
  }
}

///|
fn gzip_prop_bits_to_bytes(bits : Array[Int32]) -> Bytes {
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
test "gzip property: single-symbol code-length tree is rejected as incomplete" {
  let bits : Array[Int32] = []
  gzip_prop_push_bits(bits, 1, 1)
  gzip_prop_push_bits(bits, 2, 2)
  gzip_prop_push_bits(bits, 0, 5)
  gzip_prop_push_bits(bits, 0, 5)
  gzip_prop_push_bits(bits, 0, 4)
  gzip_prop_push_bits(bits, 0, 3)
  gzip_prop_push_bits(bits, 0, 3)
  gzip_prop_push_bits(bits, 0, 3)
  gzip_prop_push_bits(bits, 1, 3)
  let raw = gzip_prop_bits_to_bytes(bits)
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
