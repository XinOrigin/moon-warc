///|
test "InflateStream round-trips Stored, Fixed, and Dynamic across tiny in/out chunks" {
  let payload = Bytes::make(4096, b'A')
  [0, 1, 6].each(level => {
    let deflated = deflate_raw(payload, level~)
    [1, 7].each(in_sz => {
      [1, 257].each(out_sz => {
        assert_eq(
          si((deflated[:], in_sz, out_sz)),
          Ok((payload, deflated.length())),
        )
      })
    })
  })
}

///|
test "InflateStream crosses 32 KiB sliding ring window and RLE overlap cleanly" {
  let raw = Bytes::make(40000, b'A')
  let deflated = deflate_raw(raw, level=6)
  assert_eq(si((deflated[:], 17, 113)), Ok((raw, deflated.length())))
}

///|
test "InflateStream enforces max_output_bytes immediately on compression bomb" {
  let deflated = deflate_raw(Bytes::make(262144, b'\x00'), level=6)
  assert_true(deflated.length() < 2048)
  assert_true(
    si((deflated[:], 64, 512), mo=4096L) is Err(@gzip.LimitExceeded(_)),
  )
}

///|
test "GzipMemberStream decodes multi-member stream with FEXTRA/FNAME/FCOMMENT/FHCRC at 1B chunks" {
  let m1_raw = b"first member stored payload\r\n"
  let m2_raw = b"second member dynamic huffman payload repeated repeated repeated!\r\n"
  let m3_raw = b"third member fixed huffman payload"
  let m1 = mm(m1_raw, flg=0x1e, extra=b"XYZ", name=b"c", comment=b"k", level=0)
  let m2 = compress(m2_raw, level=6)
  let m3 = compress(m3_raw, level=1)
  let got = sg((m1 + m2 + m3, 1, 1)).unwrap()
  assert_eq((got.length(), got[0].3, got[2].3), (3, m1_raw, m3_raw))
}

///|
test "GzipMemberStream detects corrupted CRC-32 and isolates cross-member window" {
  let m1 = compress(b"member one valid payload", level=6)
  let m2 = compress(b"member two payload", level=6)
  let bad_m2 = sb(
    m2,
    m2.length() - 5,
    (m2[m2.length() - 5].to_int() ^ 0xff).to_byte(),
  )
  assert_true(sg((m1 + bad_m2, 7, 13)) is Err(@gzip.ChecksumMismatch(_)))
  let st = InflateStream::new()
  let dst = FixedArray::make(64, b'\x00')
  assert_eq(
    st.step(deflate_raw(b"seed dictionary bytes", level=6)[:], dst, 0, 64).status,
    @gzip.StreamEnd,
  )
  st.reset()
  assert_true(
    st.step(b"\x03\x02\x00"[:], dst, 0, 64).status
    is @gzip.Failed(@gzip.InvalidDeflateStream(_)),
  )
}

///|
fn build_long_eob_dynamic_deflate() -> Bytes {
  let b = BO::new()
  b.ws([(1, 1), (2, 2), (0, 5), (1, 5), (15, 4)])
  co.each(sym => b.w(if sym == 15 || sym == 16 || sym == 17 { 0 } else { 4 }, 3))
  b.w(6439791, 23)
  b.w(9561762, 24)
  b.w(524277, 19)
  b.w(279200, 23)
  b.w(1023, 10)
  b.f()
}

///|
test "GzipMemberStream enforces max_compressed_bytes across Stored blocks, OutputFull, StreamEnd, and Trailer" {
  let bomb = msm(300)
  assert_eq((bomb.length(), decompress(bomb[:])), (1523, Ok(b"")))
  let dst = FixedArray::make(256, b'\x00')
  let st_single = GzipMemberStream::new(max_compressed_bytes=1024L)
  let step_single = st_single.step(bomb[:], dst, 0, dst.length())
  assert_true(step_lim_msg(step_single).contains("compressed member limit"))
  let small = compress(b"trailer-cap-boundary-payload", level=6)
  let trailer_cap = (small.length() - 2).to_int64()
  let st_trailer = GzipMemberStream::new(max_compressed_bytes=trailer_cap)
  let step_trailer = st_trailer.step(small[:], dst, 0, dst.length())
  assert_true(step_lim_msg(step_trailer).contains("compressed member limit"))
  let members = sg((small[:], 8, 4), mc=small.length().to_int64()).unwrap()
  assert_eq(
    (members.length(), members[0].3),
    (1, b"trailer-cap-boundary-payload"),
  )
}

///|
test "InflateStream handles 10-bit Dynamic Huffman EOB symbol 256 when dst is full or split across chunks" {
  let deflate_bytes = build_long_eob_dynamic_deflate()
  assert_eq(
    inflate_raw(deflate_bytes[:]),
    Ok((b"AAAA", deflate_bytes.length())),
  )
  let st = InflateStream::new()
  let dst = FixedArray::make(4, b'\x00')
  let mut in_pos = 0
  let mut out_pos = 0
  let mut step = st.step(deflate_bytes[:], dst, 0, 4)
  while !(step.status is @gzip.StreamEnd) {
    in_pos = in_pos + step.consumed
    out_pos = out_pos + step.produced
    step = st.step(deflate_bytes[in_pos:], dst, out_pos, 4 - out_pos)
  }
  in_pos = in_pos + step.consumed
  out_pos = out_pos + step.produced
  assert_eq((out_pos, in_pos), (4, deflate_bytes.length()))
  let split = deflate_bytes.length() - 1
  let st_split = InflateStream::new()
  let dst_split = FixedArray::make(4, b'\x00')
  let r_a = st_split.step(deflate_bytes[0:split], dst_split, 0, 4)
  assert_eq((r_a.consumed, r_a.produced), (split, 4))
  let r_c = st_split.step(deflate_bytes[split:], dst_split, 4, 0)
  assert_eq((r_c.consumed, r_c.produced, r_c.status), (1, 0, @gzip.StreamEnd))
}

///|
test "GzipMemberStream reports base_offset-relative bytes_consumed and resets counters on MemberEnd" {
  let m1_raw = b"member-one-base-offset-test"
  let m2_raw = b"member-two-after-reset"
  let m1 = compress(m1_raw, level=6)
  let m2 = compress(m2_raw, level=6)
  let n1 = m1.length().to_int64()
  let n2 = m2.length().to_int64()
  let st = GzipMemberStream::new(base_offset=100L)
  check_st((st, true, 0L, 100L, 0L))
  let dst = FixedArray::make(256, b'\x00')
  let s1 = st.step(m1[:], dst, 0, dst.length())
  assert_eq((s1.consumed, s1.produced), (m1.length(), m1_raw.length()))
  assert_eq(s1.status, @gzip.MemberEnd(100L, n1, crc32(m1_raw)))
  check_st((st, true, n1, 100L + n1, 0L))
  let s2a = st.step(m2[0:6], dst, 0, dst.length())
  assert_eq((s2a.consumed, s2a.produced), (6, 0))
  check_st((st, false, n1 + 6L, 100L + n1, 6L))
  let s2b = st.step(m2[6:m2.length()], dst, 0, dst.length())
  assert_eq(s2b.status, @gzip.MemberEnd(100L + n1, n2, crc32(m2_raw)))
  check_st((st, true, n1 + n2, 100L + n1 + n2, 0L))
  st.reset(base_offset=250L)
  check_st((st, true, 0L, 250L, 0L))
}

///|
fn dyn_hdr2(b : BO, hlit : Int32, hdist : Int32) -> Unit {
  b.ws([(1, 1), (2, 2), (hlit - 257, 5), (hdist - 1, 5), (15, 4)])
  co.each(sym => {
    b.w(if sym == 0 || sym == 1 || sym == 2 || sym == 18 { 2 } else { 0 }, 3)
  })
}

///|
fn build_incomplete_lit_dynamic_deflate() -> Bytes {
  let b = BO::new()
  dyn_hdr2(b, 257, 1)
  b.w(4192987, 22)
  b.w(4265, 13)
  b.f()
}

///|
fn build_empty_dist_literals_dynamic_deflate() -> Bytes {
  let b = BO::new()
  dyn_hdr2(b, 257, 1)
  b.w(4193499, 22)
  b.w(65833, 17)
  b.f()
}

///|
fn build_empty_dist_backref_dynamic_deflate(
  dist0_len : Int32,
  pad_zero_bytes : Int32,
) -> Bytes {
  let b = BO::new()
  dyn_hdr2(b, 258, 1)
  b.w(4193499, 22)
  let _ = if dist0_len == 1 { b.w(185001, 19) } else { b.w(49833, 16) }
  b.f() + Bytes::make(pad_zero_bytes, b'\x00')
}

///|
test "P2-01 validates complete and empty dynamic Huffman trees with zero-hang decoding" {
  let incomplete = build_incomplete_lit_dynamic_deflate()
  assert_true(bad_msg(inflate_raw(incomplete[:])).contains("incomplete"))
  let empty_dist_ok = build_empty_dist_literals_dynamic_deflate()
  assert_eq(
    inflate_raw(empty_dist_ok[:]),
    Ok((b"AAAAA", empty_dist_ok.length())),
  )
  [0, 8].each(pad => {
    let bad = build_empty_dist_backref_dynamic_deflate(0, pad)
    assert_true(inflate_raw(bad[:]) is Err(@gzip.InvalidDeflateStream(_)))
  })
  let single = build_empty_dist_backref_dynamic_deflate(1, 0)
  assert_eq(inflate_raw(single[:]), Ok((b"AAAA", single.length())))
}

///|
test "P2-04 Crc32Hasher::update_fixed_array guards bounds and Int32 overflow cleanly" {
  let data : FixedArray[Byte] = [
    b'1', b'2', b'3', b'4', b'5', b'6', b'7', b'8', b'9',
  ]
  let h = Crc32Hasher::new()
  [(-1, 4), (0, -5), (9, 1), (2147483647, 1)].each(p => {
    h.update_fixed_array(data, p.0, p.1)
  })
  assert_eq(h.finalize(), 0x00000000U)
  h.update_fixed_array(data, 0, 4)
  h.update_fixed_array(data, 4, 2147483647)
  assert_eq(h.finalize(), 0xcbf43926U)
  h.reset()
  h.update_fixed_array(data, 0, 2147483647)
  assert_eq(h.finalize(), crc32(b"123456789"))
}

///|
test "P3-02 GzipMemberStream::reset supports optional limit overrides and preserves omitted limits" {
  let m_big_raw = Bytes::make(32, b'A')
  let m_big = compress(m_big_raw, level=6)
  let m_small_raw = b"0123456789abcdef"
  let m_small = compress(m_small_raw, level=6)
  let m_large_comp = msm(15)
  let dst = FixedArray::make(256, b'\x00')
  let st = GzipMemberStream::new()
  cem(st, m_big, dst, 0L, m_big_raw)
  st.reset(
    base_offset=50L,
    max_member_output_bytes=16L,
    max_compressed_bytes=64L,
  )
  check_st((st, true, 0L, 50L, 0L))
  let r_ok = st.step(m_small[:], dst, 0, dst.length())
  check_end((r_ok, 50L, m_small.length().to_int64(), crc32(m_small_raw)))
  st.reset(
    base_offset=120L,
    max_member_output_bytes=1024L,
    max_compressed_bytes=-1L,
  )
  cem(st, m_big, dst, 120L, m_big_raw)
  cem(st, m_large_comp, dst, 120L + m_big.length().to_int64(), b"")
}
