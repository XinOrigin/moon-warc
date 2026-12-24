///|
test "gzip fuzz: random payloads round-trip across levels, members, and 1-byte streaming chunks" {
  let lengths = [0, 1, 2, 3, 5, 17, 63, 64, 65, 127, 128, 129, 257, 1000, 4097]
  lengths.each(len => {
    let payload = rb(len, (len.to_uint64() + 5UL) * 0x9e3779b97f4a7c15UL)
    [0, 1, 6, 9].each(level => {
      let gz = compress(payload, level~)
      assert_eq(decompress(gz[:]), Ok(payload))
      let members = decompress_members(gz[:]).unwrap()
      assert_eq(members.length(), 1)
      check_gm((members[0], 0L, gz.length().to_int64(), payload))
      let deflated = deflate_raw(payload, level~)
      assert_eq(si((deflated[:], 1, 1)), Ok((payload, deflated.length())))
      assert_eq(sg((gz[:], 1, 1)).unwrap().length(), 1)
    })
  })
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
  variants.each(v => {
    let (flg, extra, name, comment) = v
    let gz = mm(payload, flg~, extra~, name~, comment~)
    assert_eq(decompress(gz[:]), Ok(payload))
    let members = sg((gz[:], 1, 3)).unwrap()
    assert_eq((members.length(), members[0].3), (1, payload))
  })
  let bad_hcrc = mm(payload, flg=0x02, hcrc_ok=false)
  assert_true(decompress(bad_hcrc[:]) is Err(@gzip.ChecksumMismatch(_)))
  let b = mm(payload)
  assert_true(decompress(sb(b, 3, b'\x20')[:]) is Err(@gzip.InvalidHeader(_)))
  assert_true(decompress(sb(b, 2, b'\x09')[:]) is Err(@gzip.InvalidHeader(_)))
  assert_true(decompress(sb(b, 0, b'\x00')[:]) is Err(@gzip.InvalidHeader(_)))
  for cut in 0..<b.length() {
    let t = b[0:cut]
    assert_false(try_decompress_member(t[:]) is @gzip.Parsed(_, _))
    let _ = if cut == 0 {
      assert_eq(decompress(t[:]), Ok(b""))
    } else {
      assert_true(decompress(t[:]) is Err(_))
    }
  }
}

///|
test "gzip fuzz: multi-member offsets, empty members, early stop, and compressed limits" {
  let p1 = rb(200, 0x1111111111111111UL)
  let p2 = b""
  let p3 = rb(50, 0x3333333333333333UL)
  let m1 = mm(p1, flg=0x08, name=b"one")
  let m2 = mm(p2, flg=0x10, comment=b"empty")
  let m3 = mm(p3, flg=0x04, extra=b"\xaa\xbb")
  let multi = m1 + m2 + m3
  assert_eq(decompress(multi[:]), Ok(p1 + p3))
  let members = decompress_members(multi[:]).unwrap()
  assert_eq(members.length(), 3)
  check_gm((members[0], 0L, m1.length().to_int64(), p1))
  assert_eq(sg((multi[:], 1, 5)).unwrap().length(), 3)
  let mut seen = 0
  let count = scan_members_while(multi[:], fn(_m) {
    seen = seen + 1
    false
  }).unwrap()
  assert_eq((count, seen), (1L, 1))
  let ml = max_len([m1, m2, m3])
  assert_eq(scan_lim(multi, ml.to_int64()), Ok(3L))
  assert_true(
    scan_lim(multi, (ml - 1).to_int64()) is Err(@gzip.LimitExceeded(_)),
  )
  let total_out = p1.length() + p3.length()
  assert_eq(decompress(multi[:], max_output_bytes=total_out), Ok(p1 + p3))
  assert_true(
    decompress(multi[:], max_output_bytes=total_out - 1)
    is Err(@gzip.LimitExceeded(_)),
  )
}

///|
test "gzip fuzz: CRC-32/ISIZE mismatch, trailing garbage, and inflate_raw trailing-byte accounting" {
  let payload = rb(333, 0xabcdef0123456789UL)
  let gz = compress(payload, level=6)
  let bad_crc = sb(
    gz,
    gz.length() - 8,
    (gz[gz.length() - 8].to_int() ^ 1).to_byte(),
  )
  assert_true(decompress(bad_crc[:]) is Err(@gzip.ChecksumMismatch(_)))
  let bad_isize = sb(
    gz,
    gz.length() - 4,
    (gz[gz.length() - 4].to_int() ^ 1).to_byte(),
  )
  assert_true(decompress(bad_isize[:]) is Err(@gzip.SizeMismatch(_)))
  [1, 2, 3, 4, 5, 6, 7].each(cut => {
    assert_true(decompress(gz[0:gz.length() - cut]) is Err(_))
  })
  assert_true(decompress(gz + b"GARBAGE") is Err(_))
  let deflated = deflate_raw(payload, level=6)
  [0, 1, 2, 3, 7, 16, 64].each(extra_len => {
    let extra = rb(
      extra_len,
      (extra_len.to_uint64() + 1UL) * 0x94d049bb133111ebUL,
    )
    let combined = deflated + extra
    assert_eq(inflate_raw(combined[:]), Ok((payload, deflated.length())))
  })
  assert_eq(
    inflate_raw(deflated[:], max_output_bytes=payload.length()),
    Ok((payload, deflated.length())),
  )
  assert_true(
    inflate_raw(deflated[:], max_output_bytes=payload.length() - 1)
    is Err(@gzip.LimitExceeded(_)),
  )
  let h = Crc32Hasher::new()
  let mut pos = 0
  let mut state = 0x5555555555555555UL
  while pos < payload.length() {
    state = rn(state)
    let end = min_i(pos + (state >> 33).to_int() % 17 + 1, payload.length())
    h.update(payload[pos:end])
    pos = end
  }
  assert_eq(h.finalize(), crc32(payload))
}
