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
