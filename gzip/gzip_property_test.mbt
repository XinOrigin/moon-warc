///|
test "gzip property: random payloads round-trip across levels and output limits" {
  let lengths = [0, 1, 2, 3, 64, 65, 128, 255, 256, 257, 258, 259, 4096, 65536]
  let levels = [-1, 0, 1, 5, 6, 9, 100]
  for seed in 0..<lengths.length() {
    let payload = rb(
      lengths[seed],
      (seed.to_uint64() + 1UL) * 0x9e3779b97f4a7c15UL,
    )
    levels.each(level => {
      let gz = compress(payload, level~)
      assert_eq(decompress(gz[:]), Ok(payload))
      let members = decompress_members(gz[:]).unwrap()
      assert_eq(members.length(), 1)
      check_gm((members[0], 0L, gz.length().to_int64(), payload))
      let deflated = deflate_raw(payload, level~)
      check_inf(deflated, payload)
      let _ = if payload.length() > 0 {
        check_inf_lim(deflated, payload.length() - 1)
      }
      assert_eq(
        sir((deflated[:], seed.to_uint64() + 31UL)),
        Ok((payload, deflated.length())),
      )
      assert_eq(sgr((gz[:], seed.to_uint64() + 53UL)).unwrap().length(), 1)
    })
  }
}

///|
test "gzip property: random deflate bitstreams never panic and streaming matches one-shot" {
  for seed in 0..<240 {
    let mut state = (seed.to_uint64() + 7UL) * 0xbf58476d1ce4e5b9UL
    state = rn(state)
    let raw = rb(rp(state, 72), state ^ 0x5555555555555555UL)
    let one_shot = inflate_raw(raw[:], max_output_bytes=4096)
    let streamed = sir((raw[:], seed.to_uint64() + 101UL), mo=4096L)
    if one_shot is Ok((out, consumed)) {
      assert_true(consumed >= 0 && consumed <= raw.length())
      let (sout, sconsumed) = streamed.unwrap()
      assert_eq(sout, out)
      assert_true(sconsumed >= 0 && sconsumed <= raw.length())
    } else {
      assert_true(streamed is Err(_))
    }
  }
}

///|
test "gzip property: stored block boundaries and LEN/NLEN validation" {
  [0, 1, 2, 255, 256, 65535].each(len => {
    let data = rb(len, (len.to_uint64() + 3UL) * 0x94d049bb133111ebUL)
    let raw = msb(data, is_final=true)
    check_inf(raw, data)
    let _ = if len > 0 { check_inf_lim(raw, len - 1) }
    let bad = msb(data, is_final=true, corrupt_nlen=true)
    assert_true(inflate_raw(bad[:]) is Err(@gzip.InvalidDeflateStream(_)))
  })
  let a = rb(300, 0x1111111111111111UL)
  let b = rb(17, 0x2222222222222222UL)
  let multi = msb(a, is_final=false) + msb(b, is_final=true)
  assert_eq(inflate_raw(multi[:]), Ok((a + b, multi.length())))
}

///|
test "gzip property: dynamic Huffman header fuzz never panics" {
  for seed in 0..<240 {
    let mut state = (seed.to_uint64() + 13UL) * 0x9e3779b97f4a7c15UL
    state = rn(state)
    let raw = b"\x05" + rb(rp(state, 48), state ^ 0xaaaaaaaaaaaaaaaaUL)
    let _ = if inflate_raw(raw[:], max_output_bytes=2048) is Ok((out, consumed)) {
      assert_true(out.length() <= 2048 && consumed <= raw.length())
    }
    let _ = if sir((raw[:], seed.to_uint64() + 211UL), mo=2048L) is Ok((out, _)) {
      assert_true(out.length() <= 2048)
    }
  }
  assert_true(
    inflate_raw(b"\x05\xff\xff\xff\xff\xff\xff\xff\xff"[:])
    is Err(@gzip.InvalidDeflateStream(_)),
  )
  assert_true(inflate_raw(b"\x07\x00"[:]) is Err(@gzip.InvalidDeflateStream(_)))
}

///|
test "gzip property: CRC32 incremental chunking and update_fixed_array bounds" {
  for seed in 0..<24 {
    let mut state = (seed.to_uint64() + 19UL) * 0xbf58476d1ce4e5b9UL
    state = rn(state)
    let data = rb(rp(state, 5000), state ^ 0x3333333333333333UL)
    let expected = crc32(data[:])
    let h = Crc32Hasher::new()
    let mut pos = 0
    while pos < data.length() {
      state = rn(state)
      let end = min_i(pos + 1 + rp(state, 97), data.length())
      h.update(data[pos:end])
      pos = end
    }
    assert_eq(h.finalize(), expected)
    let arr = FixedArray::makei(data.length(), i => data[i])
    let h3 = Crc32Hasher::new()
    h3.update_fixed_array(arr, -1, 3)
    h3.update_fixed_array(arr, data.length() + 5, 3)
    h3.update_fixed_array(arr, 0, -1)
    assert_eq(h3.finalize(), crc32(b""))
  }
  assert_eq(crc32(b""), 0U)
  assert_eq(crc32(b"123456789"), 0xcbf43926U)
}

///|
test "gzip property: multi-member offsets, early stop, and limit boundaries" {
  let p1 = rb(120, 1UL)
  let p2 = b""
  let p3 = rb(80, 3UL)
  let m1 = mm(p1, flg=0x04, extra=b"ex", level=0)
  let m2 = mm(p2, flg=0x08, name=b"m", level=1)
  let m3 = mm(p3, flg=0x1e, extra=b"e", name=b"n", comment=b"c", level=6)
  let multi = m1 + m2 + m3
  let expected = p1 + p3
  assert_eq(decompress(multi[:]), Ok(expected))
  let decoded = decompress_members(multi[:]).unwrap()
  assert_eq(decoded.length(), 3)
  let mut off = 0L
  for i in 0..<3 {
    check_gm(
      (decoded[i], off, [m1, m2, m3][i].length().to_int64(), [p1, p2, p3][i]),
    )
    off = off + decoded[i].compressed_length
  }
  assert_eq(off, multi.length().to_int64())
  let mut visited = 0
  let res = scan_members_while(multi[:], fn(_m) {
    visited = visited + 1
    visited < 2
  })
  assert_eq((res, visited), (Ok(2L), 2))
  let max_comp = max_len([m1, m2, m3])
  assert_eq(scan_lim(multi[:], max_comp.to_int64()), Ok(3L))
  assert_true(
    scan_lim(multi[:], (max_comp - 1).to_int64()) is Err(@gzip.LimitExceeded(_)),
  )
}

///|
test "gzip property: GzipMemberStream random chunk/output sizes and base_offset/reset" {
  let payloads = [rb(0, 1UL), rb(1, 2UL), rb(257, 3UL), rb(4096, 4UL)]
  let members = [
    mm(payloads[0], flg=0x08, name=b"empty"),
    mm(payloads[1], flg=0x04, extra=b"\x01\x02"),
    mm(payloads[2], flg=0x10, comment=b"comment"),
    mm(payloads[3], flg=0x1e, extra=b"ex", name=b"n", comment=b"c"),
  ]
  let multi = cat(members[:])
  assert_eq(sgr((multi[:], 0x1234UL), bo=500L).unwrap().length(), 4)
  let st2 = GzipMemberStream::new(
    base_offset=10L,
    max_member_output_bytes=4096L,
    max_compressed_bytes=100000L,
  )
  let dst = FixedArray::make(4096, b'\x00')
  cem(st2, members[0], dst, 10L, payloads[0])
  st2.reset(base_offset=200L, max_member_output_bytes=4096L)
  check_st((st2, true, 0L, 200L, 0L))
  cem(st2, members[1], dst, 200L, payloads[1])
  st2.reset(base_offset=0L)
  cem(st2, members[2], dst, 0L, payloads[2])
}

///|
fn boundary_index(boundaries : Array[Int32], cut : Int32) -> Int32? {
  for i in 0..<boundaries.length() {
    let _ = if boundaries[i] == cut { return Some(i) }
  }
  None
}

///|
test "gzip property: truncation at every byte boundary and single-byte mutations" {
  let payloads = [
    rb(40, 0x1111111111111111UL),
    rb(0, 0x2222222222222222UL),
    rb(300, 0x3333333333333333UL),
  ]
  let members = [
    mm(payloads[0], level=6),
    mm(payloads[1], flg=0x08, name=b"empty", level=0),
    mm(payloads[2], flg=0x04, extra=b"\xaa\xbb", level=1),
  ]
  let multi = cat(members[:])
  let boundaries : Array[Int32] = [0]
  let mut acc = 0
  for m in members {
    acc = acc + m.length()
    boundaries.push(acc)
  }
  assert_eq(boundaries[boundaries.length() - 1], multi.length())
  for cut in 0..<=multi.length() {
    let prefix = multi[0:cut]
    let boundary_idx = boundary_index(boundaries, cut)
    let is_boundary = boundary_idx is Some(_)
    match decompress(prefix) {
      Ok(out) => {
        assert_true(is_boundary)
        assert_eq(out, cat(payloads[0:boundary_idx.unwrap()]))
      }
      Err(_) => assert_false(is_boundary)
    }
  }
  for i in 0..<multi.length() {
    let _ = decompress(sb(multi, i, (multi[i].to_int() ^ 0x01).to_byte())[:])
  }
}

///|
test "gzip property: reentrant scratch slots and nested compress/decompress" {
  let p1 = rb(120, 0x4444444444444444UL)
  let p2 = rb(60, 0x5555555555555555UL)
  let multi = mm(p1, level=6) + mm(p2, level=1)
  let mut seen = 0
  let mut nested_ok = true
  let res = scan_members_while(multi[:], fn(m) {
    seen = seen + 1
    let nested_gz = compress(m.uncompressed, level=6)
    let nested_deflate = deflate_raw(m.uncompressed, level=9)
    nested_ok = nested_ok &&
      decompress(nested_gz[:]) == Ok(m.uncompressed) &&
      inflate_raw(nested_deflate[:]) ==
      Ok((m.uncompressed, nested_deflate.length()))
    true
  })
  assert_eq((res, seen), (Ok(2L), 2))
  assert_true(nested_ok)
  let s1 = InflateStream::new()
  let d1 = deflate_raw(p1, level=6)
  let dst1 = FixedArray::make(256, b'\x00')
  let r1 = s1.step(d1[:], dst1, 0, dst1.length())
  assert_true(r1.status is @gzip.StreamEnd)
  assert_eq(Bytes::makei(r1.produced, i => dst1[i]), p1)
}

///|
test "gzip property: GzipMemberStream rejects impossible compressed budgets early and guards trailing API" {
  let dst = FixedArray::make(64, b'\x00')
  let hdr = b"\x1f\x8b\x08\x00\x00\x00\x00\x00\x00\x03"
  let st_hdr = GzipMemberStream::new(max_compressed_bytes=10L)
  assert_true(
    st_hdr.step(hdr[:], dst, 0, dst.length()).status
    is @gzip.Failed(@gzip.LimitExceeded(_)),
  )
  assert_true(scan_lim(hdr[:], 10L) is Err(@gzip.LimitExceeded(_)))
  let empty_gz = compress(b"")
  let st_exact = GzipMemberStream::new(
    max_compressed_bytes=empty_gz.length().to_int64(),
  )
  cem(st_exact, empty_gz, dst, 0L, b"")
  let payload = rb(200, 0xabcdef1234567890UL)
  let gz = compress(payload, level=6)
  let deflate_len = gz.length() - 18
  let inflater = InflateStream::new()
  let small_dst = FixedArray::make(8, b'\x00')
  let mut consumed = 0
  let mut produced = 0
  let mut ended = false
  while !ended {
    let step = inflater.step(
      gz[10:10 + deflate_len].to_owned()[:],
      small_dst,
      0,
      8,
    )
    consumed = consumed + step.consumed
    produced = produced + step.produced
    let _ = if step.status is @gzip.StreamEnd { ended = true }
    let _ = if step.status is @gzip.Failed(e) {
      fail("inflate failed: \{Debug::to_repr(e).to_string()}")
    }
  }
  assert_eq((produced, consumed), (payload.length(), deflate_len))
  assert_eq(
    (inflater.trailing_bytes_count(), inflater.take_trailing_byte()),
    (0, None),
  )
}

///|
test "gzip property: single-symbol code-length tree is rejected as incomplete" {
  let b = BO::new()
  b.ws([(1, 1), (2, 2), (0, 5), (0, 5), (0, 4), (0, 3), (0, 3), (0, 3), (1, 3)])
  let raw = b.f()
  assert_true(
    bad_msg(inflate_raw(raw[:])).contains("incomplete Huffman code tree"),
  )
}
