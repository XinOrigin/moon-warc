///|
test "WarcGzReader Member-Commit leaks zero records when member 2 CRC-32 is corrupted" {
  let r1 = r_("gz-commit-1", b"first valid member body")
  let (m1, r2) = (z_(r1), r_("gz-commit-2", b"second member body"))
  let m2 = z_(r2)
  let wire = m1 + fb(m2, m2.length() - 5, 0x5a)
  let (rd, got) = (ngz(), [])
  let err = gc(wire, 17, rd, got)
  assert_eq(got.length(), 1)
  cr(got[0], 0L, m1.length().to_int64(), r1)
  assert_true(err is Some(@codec.GzipError(@gzip.ChecksumMismatch(_))))
}

///|
test "WarcGzReader streams large >64 KiB single member across 32 KiB output chunks in linear time" {
  let body = Bytes::make(72000, b'A')
  let gz = z_(r_("gz-large-1", body))
  let (rd, out) = (ngz(), [])
  let (n, err) = (gz.length(), gc(gz, 31, rd, out))
  assert_eq((err, rd.finish()), (None, Ok(())))
  assert_eq(rd.bytes_consumed(), n.to_int64())
  assert_eq((out.length(), out[0].payload), (1, body))
  csp(out[0], 0L, n.to_int64())
}

///|
test "WarcGzReader and parse_all_gz surface Gzip ChecksumMismatch without masking by inner WARC HeaderError" {
  for lvl in [0, 6] {
    let gz = @gzip.compress(b"NOT-A-WARC\r\n\r\n", level=lvl)
    let bad = fb(gz, gz.length() - 8, 0xff)
    assert_true(gcr(g_(bad[:])))
    let rd = ngz()
    rd.feed(bad[:])
    assert_true(gcr(rd.next_record()) && gcr(rd.finish()))
    let sp = ngz()
    sp.feed(bad[0:10])
    assert_eq(sp.next_record(), Ok(None))
    sp.feed(bad[10:bad.length()])
    assert_true(gcr(sp.next_record()))
  }
}

///|
test "WarcGzReader and parse_all_gz treat negative ReaderLimits as unlimited across multi-member streams" {
  let r1 = r_("n1", b"first negative-limit payload")
  let r2 = r_("n2", Bytes::make(200, b'B'))
  let r3 = r_("n3", b"third negative-limit payload")
  let (m1, m2, m3) = (z_(r1), z_(r2), z_(r3))
  let wire = m1 + m2 + m3
  let (l1, l2) = (m1.length().to_int64(), m2.length().to_int64())
  for limits in [lm(-1, 1048576), lm(65536, -1), lm(-1, -1)] {
    let p = g_(wire[:], limits~).unwrap()
    assert_eq(p.length(), 3)
    cr(p[0], 0L, l1, r1)
    cr(p[1], l1, l2, r2)
    cr(p[2], l1 + l2, m3.length().to_int64(), r3)
    assert_eq(sgz(wire[:], 29, limits~).unwrap(), p)
  }
  assert_true(le(g_(wire[:], limits=lm(-1, 64))))
  let rcp = ngz(limits=lm(-1, 64))
  rcp.feed(wire[:])
  assert_true(rcp.next_record() is Ok(Some(_)) && le(rcp.next_record()))
  assert_true(le(g_(wire[:], limits=lm(64, -1))))
  let rch = ngz(limits=lm(64, -1))
  rch.feed(wire[:])
  assert_true(le(rch.next_record()))
}

///|
test "WarcGzReader ignores further feed chunks after sticky error without advancing" {
  let r1 = r_("sticky-gz-1", b"valid first member")
  let m1 = z_(r1)
  let bad = b"\x1f\x8b\x09\x00\x00\x00\x00\x00\x00\x03\x03\x00\x00\x00\x00\x00\x00\x00\x00\x00"
  let rd = ngz()
  rd.feed(m1[:])
  cr(rd.next_record().unwrap().unwrap(), 0L, m1.length().to_int64(), r1)
  let before = rd.bytes_consumed()
  assert_eq(before, m1.length().to_int64())
  rd.feed(bad[:])
  let e = rd.next_record().unwrap_err()
  assert_true(e is @codec.GzipError(_))
  Array::make(8, 0).each(_ => rd.feed(Bytes::make(65536, b'Z')[:]))
  assert_eq(rd.bytes_consumed(), before)
  assert_eq((rd.next_record(), rd.finish()), (Err(e), Err(e)))
  assert_eq(rd.bytes_consumed(), before)
}

///|
test "WarcReader latches HeaderError as sticky and ignores further feed chunks" {
  let r = r_("sticky-plain-1", b"ok-body")
  let w = e_(r)
  let bad = b"NOT-WARC/1.1\r\nWARC-Type: resource\r\nContent-Length: 0\r\n\r\n"
  let rd = nrd()
  rd.feed(w[:])
  cr(rd.next_record().unwrap().unwrap(), 0L, w.length().to_int64(), r)
  let before = rd.bytes_consumed()
  assert_eq(before, w.length().to_int64())
  rd.feed(bad[:])
  let e = rd.next_record().unwrap_err()
  assert_true(e is @codec.HeaderError(_))
  Array::make(8, 0).each(_ => rd.feed(Bytes::make(65536, b'Q')[:]))
  rd.feed(w[:])
  assert_eq(rd.bytes_consumed(), before)
  assert_eq((rd.next_record(), rd.finish()), (Err(e), Err(e)))
  assert_eq(rd.bytes_consumed(), before)
}

///|
test "WarcReader::reset reuses buffer with custom base_offset and recovers from sticky error" {
  let ra = r_("reset-a1", b"archive-one-payload")
  let (w1, rb1) = (e_(ra), r_("reset-b1", b"archive-two-first"))
  let rb2 = r_("reset-b2", b"archive-two-second")
  let (w2a, w2b) = (e_(rb1), e_(rb2))
  let (w2, rd) = (w2a + w2b, nrd())
  cr(ron(rd, w1), 0L, w1.length().to_int64(), ra)
  assert_eq((rd.next_record(), rd.finish()), (Ok(None), Ok(())))
  rd.reset(base_offset=128L)
  assert_eq(rd.bytes_consumed(), 128L)
  cr(ron(rd, w2), 128L, w2a.length().to_int64(), rb1)
  let r = rd.next_record().unwrap().unwrap()
  cr(r, 128L + w2a.length().to_int64(), w2b.length().to_int64(), rb2)
  assert_eq((rd.next_record(), rd.finish()), (Ok(None), Ok(())))
  assert_eq(rd.bytes_consumed(), 128L + w2.length().to_int64())
  rd.feed(b"CORRUPT-HEADER\r\n\r\n"[:])
  assert_true(her(rd.next_record()) && her(rd.finish()))
  rd.reset()
  assert_eq(rd.bytes_consumed(), 0L)
  cr(ron(rd, w1), 0L, w1.length().to_int64(), ra)
  assert_eq((rd.next_record(), rd.finish()), (Ok(None), Ok(())))
  let hw = e_(o_("reset-huge", Bytes::make(1100000, b'M')), auto_digest=false)
  rd.reset(base_offset=-42L)
  assert_eq(rd.bytes_consumed(), 0L)
  let huge = ron(rd, hw)
  assert_eq((huge.payload.length(), huge.offset), (1100000, 0L))
  assert_eq(rd.finish(), Ok(()))
  rd.reset()
  cr(ron(rd, w1), 0L, w1.length().to_int64(), ra)
  assert_eq(rd.finish(), Ok(()))
}

///|
test "WarcGzReader streams 20 consecutive .warc.gz members in 19-byte chunks reusing member_reader" {
  let recs = Array::makei(20, i => {
    r_("r-\{i}", Bytes::makei(40 + i * 13, j => (i + j).to_byte()))
  })
  let gzs = recs.map(fn(r) { z_(r) })
  let wire = gzs.fold(init=b"", (a, g) => a + g)
  let got = sgz(wire, 19).unwrap()
  assert_eq(got.length(), 20)
  let mut off = 0L
  for i, r in got {
    cr(r, off, gzs[i].length().to_int64(), recs[i])
    off = off + gzs[i].length().to_int64()
  }
  assert_eq(off, wire.length().to_int64())
}

///|
test "WarcReader accepts 1-byte chunked header at exact max_header_bytes across split CRLFCRLF" {
  let rec = r_("exact-hdr-limit", b"ok")
  let (w, e) = (e_(rec, auto_digest=false), rec.header.serialize().length() - 4)
  let got = spl(w, 1, limits=lm(e, 1024)).unwrap()
  assert_eq(got.length(), 1)
  cr(got[0], 0L, w.length().to_int64(), rec)
}

///|
test "WarcReader and parse_all match across truncated separator and overlong header boundaries" {
  for
    rec in [
      r_("diff-anchor-res", b"HELLO"),
      wi("diff-anchor-wi", b"x", filename="anchor.warc"),
    ] {
    let wire = e_(rec)
    let he = wire[:].find(b"\r\n\r\n").unwrap()
    let l = lm(he, 67108864)
    for k in [1, 2, 3] {
      let cut = wire[0:he + k]
      assert_true(ee(p_(cut, limits=l)) && ee(scp(cut, limits=l)))
      [1, 2, 3, cut.length()].each(c => assert_true(ee(spl(cut, c, limits=l))))
    }
    for over in [1, 2, 3, 4] {
      let ro = wire[0:he].to_owned() + Bytes::make(over, b'X')
      let one = p_(ro[:], limits=l)
      assert_true(le(one))
      [1, 2, 3, ro.length()].each(c => assert_eq(spl(ro[:], c, limits=l), one))
    }
    let un = nrd(limits=l)
    un.feed(wire[:])
    assert_true(ee(un.finish()))
    let ot = nrd(limits=lm(he - 1, 67108864))
    ot.feed(wire[:])
    assert_true(le(ot.finish()) && le(ot.next_record()))
  }
  let (zl, z) = (lm(0, 1024), b"\r\n\r\n")
  assert_true(her(p_(z, limits=zl)) && her(spl(z, 1, limits=zl)))
  assert_true(le(p_(b"W", limits=zl)) && le(spl(b"W", 1, limits=zl)))
}

///|
test "WarcGzReader and parse_all_gz match on LimitExceeded mapping and compressed member caps" {
  let (g, s) = (z_(o_("gz-diff-lim-1", Bytes::make(2000, b'A'))), lm(512, 256))
  assert_true(le(g_(g[:], limits=s)))
  [1, 64, g.length()].each(c => assert_true(le(sgz(g[:], c, limits=s))))
  let fl = lm(64, 128)
  let hf = b"\x1f\x8b\x08\x08\x00\x00\x00\x00\x00\xff" + Bytes::make(6000, b'a')
  assert_true(le(g_(hf[:], limits=fl)) && le(sgz(hf[:], 37, limits=fl)))
  let plain = e_(r_("gz-diff-hdr", b"HELLO"))
  let he = plain[:].find(b"\r\n\r\n").unwrap()
  let (hl, ts) = (lm(he, 65536), @gzip.compress(plain[0:he + 2]))
  assert_true(ee(g_(ts[:], limits=hl)) && ee(sgz(ts[:], 1, limits=hl)))
  let oh = @gzip.compress(plain[0:he].to_owned() + b"XY")
  assert_true(le(g_(oh[:], limits=hl)) && le(sgz(oh[:], 1, limits=hl)))
}

///|
test "WarcGzReader 1-byte chunking preserves Gzip ChecksumMismatch and UnexpectedEof over inner HeaderError" {
  let l = @codec.ReaderLimits::default()
  for lvl in [0, 6] {
    let vg = @gzip.compress(b"NOT-A-WARC\r\n\r\n", level=lvl)
    let bc = fb(vg, vg.length() - 8, 0xff)
    [1, 2, 5, bc.length()].each(c => assert_true(gcr(sgz(bc[:], c, limits=l))))
    let tg = vg[0:vg.length() - 4]
    assert_true(go(g_(tg, limits=l)))
    [1, 3, tg.length()].each(c => assert_true(go(sgz(tg, c, limits=l))))
  }
}
