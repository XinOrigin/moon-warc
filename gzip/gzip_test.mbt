///|
test "crc32 matches standard IEEE 802.3 vectors" {
  assert_eq([crc32(b""), crc32(b"123456789")], [0U, 0xcbf43926U])
  let h = Crc32Hasher::new()
  [b"1234", b"56789"].each(s => h.update(s))
  assert_eq(h.finalize(), 0xcbf43926U)
}

///|
test "gzip compress and decompress round-trip across empty, stored, and LZ77 fixed-Huffman payloads" {
  let samples = [
    b"", b"a", b"Hello WARC Gzip!", b"AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA",
    b"WARC/1.1\r\nWARC-Type: response\r\nWARC-Type: response\r\n\x00\x01\xff\xfe",
  ]
  samples.each(s => {
    [0, 1, 6].each(lvl => assert_eq(decompress(compress(s, level=lvl)), Ok(s)))
  })
}

///|
test "gzip decompresses concatenated multi-member streams and tracks exact member offsets" {
  let m0 = compress(b"first-warc-record-", level=0)
  let m1 = compress(b"second-warc-record-repeated-repeated-repeated", level=6)
  let combined = m0 + m1
  let members = decompress_members(combined).unwrap()
  assert_eq(members.length(), 2)
  check_gm((members[0], 0L, m0.length().to_int64(), b"first-warc-record-"))
}

///|
test "gzip decodes RFC 1952 FEXTRA, FNAME, FCOMMENT, and FHCRC headers and dynamic Huffman blocks" {
  let base = b"\x1f\x8b\x08\x1e\x00\x00\x00\x00\x00\x03\x02\x00\x41\x42test.warc\x00comment\x00"
  let hcrc_bytes = le(crc32(base) & 0xffffU, 2)
  let body = compress(b"hello!", level=6)
  let full = base + hcrc_bytes + body[10:body.length()].to_owned()
  assert_eq(decompress(full), Ok(b"hello!"))
}

///|
test "gzip rejects corrupted magic, CRC32, ISIZE, truncated streams, and output limit overflow" {
  let gz = compress(b"integrity-check-payload", level=6)
  assert_true(decompress(sb(gz, 1, b'\x8a')) is Err(@gzip.InvalidHeader(_)))
  let bad_crc = sb(
    gz,
    gz.length() - 8,
    (gz[gz.length() - 8].to_int() ^ 1).to_byte(),
  )
  assert_true(decompress(bad_crc) is Err(@gzip.ChecksumMismatch(_)))
  assert_true(decompress(gz[0:gz.length() - 2]) is Err(@gzip.UnexpectedEof(_)))
  assert_true(decompress(gz, max_output_bytes=8) is Err(@gzip.LimitExceeded(_)))
}

///|
test "gzip fast-table dynamic Huffman and overlapping LZ77 distance round-trip" {
  let payload = Bytes::makei(256, fn(i) { (i % 251).to_byte() }) +
    Bytes::make(512, b'A') +
    Bytes::makei(600, fn(i) { (i % 3 + 65).to_byte() })
  [0, 1, 6].each(lvl => {
    assert_eq(decompress(compress(payload, level=lvl)), Ok(payload))
  })
}

///|
test "gzip scan_members and try_decompress_member handle NeedMoreInput, offsets, and header error branches" {
  let m0 = compress(b"member-zero", level=0)
  let m1 = compress(b"member-one-repeated-repeated", level=6)
  let combined = m0 + m1
  let offsets : Array[(Int64, Int64)] = []
  assert_eq(
    scan_members(combined, fn(m) {
      offsets.push((m.compressed_offset, m.compressed_length))
    }),
    Ok(2L),
  )
  assert_eq(offsets, [
    (0L, m0.length().to_int64()),
    (m0.length().to_int64(), m1.length().to_int64()),
  ])
  [0, 5, 9, m0.length() - 1].each(cut => {
    assert_true(try_decompress_member(m0[0:cut]) is @gzip.NeedMoreInput)
  })
  let bad_cm = b"\x1f\x8b\x09\x00\x00\x00\x00\x00\x00\x03\x03\x00\x00\x00\x00\x00\x00\x00\x00\x00"
  assert_true(
    try_decompress_member(bad_cm) is @gzip.Failed(@gzip.InvalidHeader(_)),
  )
  let bad_flg = b"\x1f\x8b\x08\xe0\x00\x00\x00\x00\x00\x03\x03\x00\x00\x00\x00\x00\x00\x00\x00\x00"
  assert_true(decompress(bad_flg) is Err(@gzip.InvalidHeader(_)))
  let bad_hcrc = b"\x1f\x8b\x08\x02\x00\x00\x00\x00\x00\x03\xde\xad\x03\x00\x00\x00\x00\x00\x00\x00\x00\x00"
  assert_true(decompress(bad_hcrc) is Err(@gzip.ChecksumMismatch(_)))
  let bad_isize = b"\x1f\x8b\x08\x00\x00\x00\x00\x00\x00\x03\x03\x00\x00\x00\x00\x00\x00\x01\x00\x00\x00"
  assert_true(decompress(bad_isize) is Err(@gzip.SizeMismatch(_)))
}

///|
test "gzip level=6 emits Dynamic Huffman BTYPE=2 smaller than Fixed BTYPE=1 and falls back to Stored on incompressible input" {
  let rep_data = cat(
    Array::makei(40, fn(i) {
      b"{\"id\":\"https://example.org/item/" +
      Bytes::make(1, (48 + i % 10).to_byte()) +
      b".html\",\"status\":200}\n"
    })[:],
  )
  let fixed_raw = deflate_raw(rep_data, level=1)
  let dyn_raw = deflate_raw(rep_data, level=6)
  assert_eq(fixed_raw[0].to_int() & 0x07, 3)
  assert_eq(dyn_raw[0].to_int() & 0x07, 5)
  assert_true(dyn_raw.length() < fixed_raw.length())
  assert_eq(decompress(compress(rep_data, level=6)), Ok(rep_data))
  let rand_bytes = rb(512, 0x1234UL)
  assert_eq(deflate_raw(rand_bytes, level=6)[0].to_int() & 0x07, 1)
}

///|
test "gzip scan_members_while supports early stop and re-entrant decompress" {
  let inner_gz = compress(b"nested-payload-check", level=6)
  let m0 = compress(b"first-member-aaaaaaaaaaaaaaaaaaaa", level=6)
  let m1 = compress(b"second-member-bbbbbbbbbbbbbbbbbbb", level=6)
  let seen : Array[Bytes] = []
  let inner_seen : Array[Result[Bytes, GzipError]] = []
  let res = scan_members_while(m0 + m1, fn(m) {
    inner_seen.push(decompress(inner_gz))
    seen.push(m.uncompressed)
    false
  })
  assert_eq(res, Ok(1L))
  assert_eq(seen, [b"first-member-aaaaaaaaaaaaaaaaaaaa"])
  assert_eq(inner_seen, [Ok(b"nested-payload-check")])
}

///|
test "gzip enforces aggregate max_output_bytes across multi-member stream and rejects invalid inflate start" {
  let m10_a = compress(Bytes::make(10, b'A'), level=6)
  let m10_b = compress(Bytes::make(10, b'B'), level=6)
  assert_eq(
    decompress(m10_a + m10_b, max_output_bytes=20),
    Ok(Bytes::make(10, b'A') + Bytes::make(10, b'B')),
  )
  assert_true(
    decompress(m10_a + m10_b, max_output_bytes=19)
    is Err(@gzip.LimitExceeded(_)),
  )
  let raw_def = deflate_raw(b"hello", level=6)
  assert_true(
    inflate_raw(raw_def, start=-1) is Err(@gzip.InvalidDeflateStream(_)),
  )
}

///|
test "gzip handles >65535B multi-block Stored and >32KiB LZ77 window at level 0 and 6" {
  let anchor = b"WINDOW-32K-ANCHOR-0123456789ABCDEF"
  let big = anchor + rb(70000, 0x1234UL) + anchor
  [0, 6].each(lvl => assert_eq(decompress(compress(big, level=lvl)), Ok(big)))
}

///|
test "gzip deflate_raw encodes length 258 using RFC 1951 symbol 285 with 0 extra bits" {
  let single = Bytes::make(512, b'Z')
  let raw512 = deflate_raw(single, level=6)
  assert_eq(inflate_raw(raw512), Ok((single, raw512.length())))
  assert_eq(raw512, b"\x8b\x1a\x05\x23\x1a\x00\x00")
}

///|
test "gzip scan_members_while enforces max_compressed_bytes and preserves 0L unlimited default" {
  let m_small = compress(b"small-member", level=6)
  let m_big = compress(rb(256, 0x1234UL), level=6)
  let combined = m_small + m_big
  assert_eq(scan_lim(combined, 0L), Ok(2L))
  let small_len = m_small.length().to_int64()
  assert_eq(scan_lim(m_small, small_len), Ok(1L))
  assert_true(scan_lim(m_small, small_len - 1L) is Err(@gzip.LimitExceeded(_)))
}
