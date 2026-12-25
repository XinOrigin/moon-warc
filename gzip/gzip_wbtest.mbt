///|
test "wbtest ByteSink ensure_extra rejects >2GiB overflow without abort and parse_member_at caps initial sink" {
  let sink = Sk::new(16)
  sink.n = 2147483640
  let r = try {
    sink.g(16)
    Ok(())
  } catch {
    e => Err(e)
  }
  assert_true(r is Err(GzLim(_)))
  assert_true(r16(b"ab", 2147483646) is Err(UnexpectedEof(_)))
  assert_true(r32(b"abcd", 2147483645) is Err(UnexpectedEof(_)))
  let sc = Sc::new()
  assert_eq(pm((b"1234567890", 2147483640, 0L, 1024, sc, 0L)), NeedMoreInput)
  let padded = compress(b"tiny", level=6) + Bytes::make(120000, b'\x00')
  guard pm((padded, 0, 0L, 67108864, sc, 0L)) is Parsed(m, _) else {
    fail("expected tiny member followed by trailing bytes to parse")
  }
  assert_eq(m.uncompressed, b"tiny")
  assert_true(sc.k.a.length() <= 65536)
}

///|
test "CRC32 builds the base and slicing tables independently and reuses both" {
  // A local cache keeps the test independent of earlier gzip operations.
  let cache = Crc32Tables::new()
  assert_true(cache.base is None)
  assert_true(cache.slices is None)
  let base = cache.base_table()
  assert_true(cache.slices is None)
  assert_true(physical_equal(base, cache.base_table()))
  let slices = cache.slice_tables()
  assert_true(physical_equal(base, slices[0]))
  assert_true(physical_equal(slices, cache.slice_tables()))
}

///|
test "CRC32 slicing matches byte updates across unaligned eight-byte boundaries" {
  let data = Bytes::makei(32, i => (i * 37).to_byte())
  let h = Crc32Hasher::new()
  for len in [0, 1, 7, 8, 9, 15, 16, 17, 23] {
    let part = data[1:1 + len]
    h.reset()
    for b in part {
      h.update_byte(b)
    }
    let expected = h.finalize()
    assert_eq(crc32(part), expected)
    h.reset()
    h.update(data[:1])
    h.update(part)
    assert_eq(h.finalize(), crc32(data[:1 + len]))
  }
}
