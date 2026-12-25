///|
fn index_test_record() -> @codec.WarcRecord {
  @codec.make_record(
    @header.Warc1_1,
    [("WaRc-TyPe", "ReSoUrCe")],
    b"index sample",
  )
}

///|
test "WACZ reuses contiguous records including shared gzip members" {
  let r = index_test_record()
  let shared = @gzip.compress(@codec.encode_all([r, r], auto_digest=false))
  let last = @codec.encode_record_gz(r, auto_digest=false)
  let padded = b" " + shared + last
  let gz = padded[1:]
  let recs = @codec.parse_all_gz(gz).unwrap()
  assert_eq(recs.length(), 3)
  assert_eq(recs[0].header.warc_type(), Some(@header.Resource))
  assert_eq(recs[0].header.get("WARC-TYPÉ"), None)
  assert_true(recs_gz_indexed(recs, gz))
  assert_true(physical_equal(norm_recs(recs, gz), recs))
  let (a, b, c) = (recs[0], recs[1], recs[2])
  assert_false(recs_gz_indexed([a, a, c], gz))
  assert_false(recs_gz_indexed([a, { ..b, record_length: 20L, }, c], gz))
  assert_false(recs_gz_indexed([a, b, { ..c, offset: c.offset - 1L, }], gz))
  assert_false(recs_gz_indexed([a, b], gz))
  assert_false(recs_gz_indexed([a, c], gz))
  assert_eq(norm_recs([a, c], gz), recs)
  // Keep the records contiguous and ISIZE unchanged, but leave too little
  // space for the first header.
  let split = a.payload.length().to_int64() + 16L
  let shifted : Recs = [
    { ..a, logical_length: split, },
    { ..b, logical_offset: split, logical_length: c.logical_offset - split, },
    c,
  ]
  assert_false(recs_gz_indexed(shifted, gz))
}

///|
test "WACZ rejects stale lengths, types and offsets despite valid gzip magic" {
  let gz = @codec.encode_record_gz(index_test_record(), auto_digest=false)
  let parsed = @codec.parse_all_gz(gz).unwrap()
  let r = parsed[0]
  let h = r.header
  let stale : Recs = [
    { ..r, offset: -1L, },
    { ..r, record_length: 9223372036854775807L, },
    { ..r, logical_offset: 1L, },
    { ..r, logical_length: -1L, },
    { ..r, logical_length: r.logical_length - 1L, },
    { ..r, logical_length: 9223372036854775807L, },
    { ..r, payload: b"", },
    { ..r, header: h.without_field("Content-Length"), },
    { ..r, header: h.without_field("WARC-Type"), },
    { ..r, header: h.with_field("WARC-Type", "x-other"), },
    { ..r, header: h.with_field("Content-Length", "bad"), },
  ]
  for bad in stale {
    assert_false(recs_gz_indexed([bad], gz))
    assert_eq(norm_recs([bad], gz), parsed)
  }
  for field in h.fields {
    let duplicate = @header.WarcHeader::new(h.version, [..h.fields, field])
    assert_false(
      indexed_record_header({ ..r, header: duplicate, logical_length: 256L, }),
    )
  }
  assert_false(recs_gz_indexed([], gz))
  assert_false(recs_gz_indexed([{ ..r, record_length: 3L, }], gz[:3]))
  let bad_flags = gz[:3].to_owned() + b"\xe0" + gz[4:].to_owned()
  assert_false(recs_gz_indexed(parsed, bad_flags))
  let bad_size = gz[:gz.length() - 4].to_owned() + Bytes::make(4, b'\x00')
  assert_false(recs_gz_indexed(parsed, bad_size))
  let too_big = gz[:gz.length() - 4].to_owned() + Bytes::make(4, b'\xff')
  assert_false(
    recs_gz_indexed([{ ..r, logical_length: 4294967295L, }], too_big),
  )
}
