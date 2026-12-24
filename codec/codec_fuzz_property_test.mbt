///|
let pn : (UInt64) -> UInt64 = s => {
  s * 6364136223846793005UL + 1442695040888963407UL
}

///|
let pk : (UInt64, Int32) -> Int32 = (s, n) => ((s >> 33).to_int() % n + n) % n

///|
let pb : (Int32, UInt64) -> Bytes = (len, seed) => {
  let mut s = seed
  Bytes::makei(len, _ => {
    s = pn(s)
    ((s >> 33) & 0xffUL).to_int().to_byte()
  })
}

///|
let pp : (Int32, UInt64, Int32) -> Bytes = (len, seed, v) => {
  let b = pb(len, seed)
  let arr = [
    b,
    b"\x00\r\n\r\n\xff" + b,
    b + b"\r\n\r\nWARC/1.1\r\nContent-Length: 0\r\n\r\n",
    b"WARC/1.1\r\nWARC-Type: warcinfo\r\nContent-Length: 0\r\n\r\n\r\n\r\n" + b,
    b + b"\x00\xff\x80\x7f",
  ]
  arr[(v % 5 + 5) % 5]
}

///|
let pr : (UInt64, Int32) -> Rec = (seed, idx) => {
  let mut s = (seed + 1UL) * 0x9e3779b97f4a7c15UL
  s = pn(s)
  let ver = if seed % 2 == 0 { @header.Warc1_1 } else { @header.Warc1_0 }
  let lens = [0, 1, 2, 3, 7, 15, 63, 64, 65, 127, 255, 256, 257, 512, 1024]
  let len = lens[pk(s, lens.length())]
  s = pn(s)
  let payload = pp(len, s, idx + seed.to_int())
  let types = [
    "warcinfo", "response", "resource", "request", "metadata", "revisit", "conversion",
    "continuation", "custom-type",
  ]
  s = pn(s)
  let wt = types[pk(s, types.length())]
  let fields : Array[(String, String)] = [
    ("WARC-Type", wt),
    ("WARC-Record-ID", "<urn:uuid:p-\{seed}-\{idx}>"),
    ("WARC-Date", "2026-12-24T08:00:0\{idx}Z"),
    ("WARC-Target-URI", "https://e.org/\{seed}/\{idx}?a=1&b=2"),
    ("Content-Type", "application/octet-stream"),
    ("Content-Length", payload.length().to_string()),
  ]
  let names = ["X-A", "X-B", "X-C", "X-D", "X-E", "WARC-Concurrent-To"]
  let vals = ["v", "a b", "a\tb", "中文", "a:b", "", "x".repeat(24)]
  s = pn(s)
  for k in 0..<pk(s, 4) {
    s = pn(s)
    let name = names[pk(s, names.length())]
    s = pn(s)
    fields.push((name + "-\{k}", vals[pk(s, vals.length())]))
  }
  @codec.make_record(ver, fields, payload)
}

///|
let po : (Array[Rec], Int64) -> Unit raise = (recs, total) => {
  let mut off = 0L
  for r in recs {
    assert_eq((r.offset, r.record_length > 0L), (off, true))
    off = off + r.record_length
  }
  assert_eq(off, total)
}

///|
let pbd : (Array[Int32], Int32) -> Int32? = (bs, cut) => {
  for i in 0..<bs.length() {
    if bs[i] == cut {
      return Some(i)
    }
  }
  None
}

///|
let epd : (Rec) -> String? = rec => {
  let h = rec.header
  if h.warc_type() is Some(@header.Revisit) {
    Some("sha256:AAAA")
  } else if h.warc_type() is Some(@header.Response) &&
    h.content_type().unwrap_or("").has_prefix("application/http") {
    @http_payload.parse_http_response(rec.payload)
    .to_option()
    .bind(fn(resp) { @http_payload.extract_entity_body(resp).to_option() })
    .map(sha)
  } else {
    None
  }
}

///|
let rst : (Bytes, UInt64) -> Result[Array[Rec], CErr] = (wire, seed) => {
  let r = nrd()
  let out : Array[Rec] = []
  let mut pos = 0
  let mut st = seed
  while pos < wire.length() {
    st = pn(st)
    if st % 7UL == 0UL {
      r.feed(b""[:])
    }
    st = pn(st)
    let end = (pos + 1 + pk(st, 31)).min(wire.length())
    r.feed(wire[pos:end])
    if dr(fn() { r.next_record() }, out) is Err(e) {
      return Err(e)
    }
    pos = end
  }
  r.finish().map(fn(_) { out })
}

///|
test "codec property: random records round-trip across encode_all/parse_all/scan_all and random chunk streaming" {
  for seed in 0..<20 {
    let n = 1 + seed % 4
    let recs = Array::makei(n, fn(i) { pr(seed.to_uint64(), i) })
    let w = a_(recs, auto_digest=false)
    let b = p_(w).unwrap()
    sm(b, recs)
    po(b, w.length().to_int64())
    assert_eq(scp(w).unwrap(), b)
    [1, 2, 7, 64, w.length()].each(c => assert_eq(spl(w, c).unwrap(), b))
    assert_eq(rst(w, seed.to_uint64() + 77UL).unwrap(), b)
    let dw = a_(recs)
    let dg = p_(dw).unwrap()
    assert_eq(dg.length(), n)
    assert_eq(
      dg.map(d => {
        (d.payload, d.header.content_length(), d.header.block_digest())
      }),
      recs.map(r => {
        (r.payload, Some(r.payload.length().to_int64()), Some(sha(r.payload)))
      }),
    )
    po(dg, dw.length().to_int64())
    let level = [0, 1, 6, 9][seed % 4]
    let gw = @codec.encode_all_gz(recs, auto_digest=false, level~)
    let gb = g_(gw).unwrap()
    sm(gb, recs)
    po(gb, gw.length().to_int64())
    assert_eq(scz(gw).unwrap(), gb)
    [1, 3, 17, 64, gw.length()].each(c => assert_eq(sgz(gw, c).unwrap(), gb))
  }
}

///|
test "codec property: random byte fuzz never panics and parse/scan/stream agree" {
  let ps = [
    b"", b"WARC/1.1\r\n", b"WARC/1.0\r\n", b"WARC/1.1\r\nWARC-Type: resource\r\nContent-Length: 0\r\n\r\n\r\n\r\n",
  ]
  for seed in 0..<96 {
    let mut st = (seed.to_uint64() + 5UL) * 0xbf58476d1ce4e5b9UL
    st = pn(st)
    let raw = ps[seed % ps.length()] + pb(pk(st, 128), st ^ 0x1234UL)
    let (p, s) = (p_(raw), scp(raw))
    let st2 = spl(raw, 1 + seed % 13)
    if p is Ok(rs) {
      assert_eq((s.unwrap(), st2.unwrap()), (rs, rs))
      po(rs, raw.length().to_int64())
      sm(p_(a_(rs, auto_digest=false)).unwrap(), rs)
    } else {
      assert_true(s is Err(_) && st2 is Err(_))
    }
  }
}

///|
test "codec property: truncation at every byte boundary and single-byte mutations" {
  let wire = a_([pr(101UL, 0), pr(102UL, 1), pr(103UL, 2)], auto_digest=false)
  let base = p_(wire).unwrap()
  let bs = base.fold(init=[0], (acc, r) => {
    acc.push(acc[acc.length() - 1] + r.record_length.to_int())
    acc
  })
  assert_eq(bs[bs.length() - 1], wire.length())
  for cut in 0..<=wire.length() {
    let (p, bi) = (wire[0:cut], pbd(bs, cut))
    let ok = bi is Some(_)
    if p_(p) is Ok(rs) {
      assert_true(ok)
      assert_eq(rs.length(), bi.unwrap())
      assert_eq(rs, base[0:rs.length()].to_owned())
    } else {
      assert_false(ok)
    }
    if cut % 3 == 0 {
      assert_eq(spl(p, 1 + cut % 7) is Ok(_), ok)
    }
  }
  for i in 0..<wire.length() {
    for m in [fb(wire, i, 0x01), sb(wire, i, b'\x00'), sb(wire, i, b'\xff')] {
      let (p, s) = (p_(m), spl(m, 1 + i % 11))
      if p is Ok(rs) {
        assert_eq(s.unwrap(), rs)
        po(rs, m.length().to_int64())
      } else {
        assert_true(s is Err(_))
      }
    }
  }
}

///|
test "codec property: ReaderLimits exact boundaries and parity across parse_all/scan_all/WarcReader" {
  let payload = pb(37, 0x7777777777777777UL)
  let rec = o_("limits-prop", payload)
  let wire = e_(rec, auto_digest=false)
  let (hl, pl) = (wire[:].find(b"\r\n\r\n").unwrap(), payload.length())
  for mh in [hl - 1, hl, hl + 1, 0, -1] {
    for mp in [pl - 1, pl, pl + 1, 0, -1] {
      let (l, ok) = (lm(mh, mp), (mh < 0 || hl <= mh) && (mp < 0 || pl <= mp))
      let (p, s) = (p_(wire, limits=l), scp(wire, limits=l))
      let st = spl(wire, 1, limits=l)
      assert_eq((p is Ok(_), s is Ok(_), st is Ok(_)), (ok, ok, ok))
      if ok {
        let rs = p.unwrap()
        assert_eq((rs.length(), rs[0].payload), (1, payload))
        assert_eq((s.unwrap(), st.unwrap()), (rs, rs))
      } else {
        assert_true(le(p) && le(s) && le(st))
      }
    }
  }
  assert_true(her(p_(b"\r\n\r\n", limits=lm(0, 0))))
  let zw = e_(o_("zero-lim", b""), auto_digest=false)
  assert_eq(p_(zw, limits=lm(-1, 0)).unwrap().length(), 1)
  let (gw, tight) = (z_(rec, auto_digest=false, level=6), lm(hl - 1, pl))
  assert_true(le(g_(gw, limits=tight)) && le(scz(gw, limits=tight)))
  assert_true(le(sgz(gw, 7, limits=tight)))
  let unl = lm(-1, -1)
  assert_eq(g_(gw, limits=unl).unwrap().length(), 1)
  assert_eq(scz(gw, limits=unl).unwrap().length(), 1)
  assert_eq(sgz(gw, 7, limits=unl).unwrap().length(), 1)
}

///|
test "codec property: encode_record auto_digest invariants across record types and HTTP payloads" {
  let hrc = b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nHello\r\n0\r\n\r\n"
  let hrg = b"HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Encoding: gzip\r\n\r\n" +
    @gzip.compress(b"<html><title>Gzip</title></html>", level=6)
  let hrb = b"NOT-HTTP\r\n\r\nbody"
  let hrq = b"POST /submit HTTP/1.1\r\nHost: example.org\r\nContent-Length: 4\r\n\r\nbody"
  let hrbq = b"BAD REQUEST"
  let cs : Array[Rec] = [
    t_("response", hrc),
    t_("response", hrg),
    t_("response", hrb),
    t_("request", hrq),
    t_("request", hrbq),
    t_("resource", b"\x00\x01\x02\xff"),
    t_("conversion", b"converted"),
    rc1("revisit", "WARC-Payload-Digest", "sha256:AAAA", b""),
    t_("metadata", b"meta: true\r\n"),
    t_("warcinfo", b"software: moon-warc\r\n"),
  ]
  for rec in cs {
    let p = p_(e_(rec)).unwrap()
    let h = p[0].header
    assert_eq(p.length(), 1)
    assert_eq(h.content_length(), Some(rec.payload.length().to_int64()))
    assert_eq(h.block_digest(), Some(sha(rec.payload)))
    assert_eq(h.payload_digest(), epd(rec))
  }
  let rwd = rc1("resource", "WARC-Payload-Digest", "x", b"abc")
  assert_eq(p_(e_(rwd)).unwrap()[0].header.payload_digest(), Some(sha(b"abc")))
  let q = rc2(
    "request", "Content-Type", "application/http; msgtype=request", "WARC-Payload-Digest",
    "x", hrq,
  )
  assert_eq(p_(e_(q)).unwrap()[0].header.payload_digest(), Some(sha(b"body")))
  let exact = rc2("resource", "Content-Length", "3", "X-Keep", "yes", b"abc")
  let eh = p_(e_(exact, auto_digest=false)).unwrap()[0].header
  assert_eq(eh.get_all("Content-Length"), ["3"])
  assert_eq(eh.get("X-Keep"), Some("yes"))
  let d = rc2("resource", "Content-Length", "3", "content-length", "99", b"abc")
  let dh = p_(e_(d, auto_digest=false)).unwrap()[0].header
  assert_eq(dh.get_all("Content-Length"), ["3"])
  let wrong = rc1("resource", "Content-Length", "99", b"abc")
  let wh = p_(e_(wrong, auto_digest=false)).unwrap()[0].header
  assert_eq(wh.get_all("Content-Length"), ["3"])
  let cc = cs.fold(init=b"", (a, r) => a + e_(r, auto_digest=false))
  assert_eq(a_(cs, auto_digest=false), cc)
  let cg = cs.fold(init=b"", (a, r) => a + z_(r, auto_digest=false))
  let ga = @codec.encode_all_gz(cs, auto_digest=false)
  assert_eq((ga, g_(ga).unwrap().length()), (cg, cs.length()))
}

///|
test "codec property: WarcReader reset/reuse, sticky errors, and non-sticky EOF recovery" {
  let w1 = e_(o_("reset-1", b"first-record"), auto_digest=false)
  let (w2, r) = (e_(o_("reset-2", b"second-record"), auto_digest=false), nrd())
  let g1 = ron(r, w1)
  assert_eq((g1.payload, g1.offset), (b"first-record", 0L))
  assert_eq((r.next_record(), r.finish()), (Ok(None), Ok(())))
  assert_eq(r.bytes_consumed(), w1.length().to_int64())
  r.reset(base_offset=1000L)
  assert_eq(r.bytes_consumed(), 1000L)
  let g2 = ron(r, w2)
  assert_eq((g2.payload, g2.offset), (b"second-record", 1000L))
  assert_eq(r.finish(), Ok(()))
  assert_eq(r.bytes_consumed(), 1000L + w2.length().to_int64())
  r.set_bytes_consumed(-5L)
  assert_eq(r.bytes_consumed(), 1000L + w2.length().to_int64())
  r.set_bytes_consumed(2000L)
  assert_eq(r.bytes_consumed(), 2000L)
  let bad = b"WARC/1.1\r\nBadHeaderLine\r\n\r\n\r\n\r\n"
  r.reset()
  r.feed(bad[:])
  let e1 = r.next_record().unwrap_err()
  assert_true(e1 is @codec.HeaderError(_))
  r.feed(w1[:])
  assert_eq((r.next_record(), r.finish()), (Err(e1), Err(e1)))
  r.reset()
  assert_eq((ron(r, w1).payload, r.finish()), (b"first-record", Ok(())))
  r.reset()
  let cut = w1.length() - 5
  r.feed(w1[0:cut])
  assert_eq((r.next_record(), ee(r.finish())), (Ok(None), true))
  r.feed(w1[cut:w1.length()])
  assert_eq(r.next_record().unwrap().unwrap().payload, b"first-record")
  assert_eq(r.finish(), Ok(()))
  let bs = w1[0:w1.length() - 1].to_owned() + b"X"
  r.reset()
  r.feed(bs[:])
  assert_true(se(r.next_record()))
  r.feed(w1[:])
  assert_true(se(r.next_record()))
  r.reset()
  assert_eq((ron(r, w1).payload, r.finish()), (b"first-record", Ok(())))
}

///|
test "codec property: scan_all_gz/WarcGzReader parity, empty members, and gzip error mapping" {
  let r1 = o_("gz-parity-1", pb(300, 0x1111111111111111UL))
  let r2 = o_("gz-parity-2", pb(17, 0x2222222222222222UL))
  let (r3, m1) = (o_("gz-parity-3", b""), z_(r1, auto_digest=false, level=6))
  let m2 = z_(r2, auto_digest=false, level=1)
  let m3 = z_(r3, auto_digest=false, level=0)
  let em = @gzip.compress(b"", level=6)
  let m = m1 + em + m2 + m3
  let b = g_(m).unwrap()
  sm(b, [r1, r2, r3])
  let o2 = (m1.length() + em.length()).to_int64()
  csp(b[0], 0L, m1.length().to_int64())
  csp(b[1], o2, m2.length().to_int64())
  csp(b[2], o2 + m2.length().to_int64(), m3.length().to_int64())
  assert_eq(scz(m).unwrap(), b)
  [1, 2, 5, 19, 64, m.length()].each(c => assert_eq(sgz(m, c).unwrap(), b))
  let two = @gzip.compress(a_([r1, r2], auto_digest=false), level=6)
  let tb = g_(two).unwrap()
  assert_eq(tb.length(), 2)
  csp(tb[0], 0L, two.length().to_int64())
  csp(tb[1], 0L, two.length().to_int64())
  assert_eq((scz(two).unwrap(), sgz(two, 3).unwrap()), (tb, tb))
  let (bc, bi) = (fb(m1, m1.length() - 8, 0x01), fb(m1, m1.length() - 4, 0x01))
  let (bm, tr) = (fb(m1, 0, 0x01), m1[0:m1.length() - 3].to_owned())
  let (tg, st) = (m1 + b"GARBAGE-GARBAGE", m1 + b"GARBAGE")
  let cases : Array[(Bytes, String)] = [
    (bc, "ChecksumMismatch"),
    (bi, "SizeMismatch"),
    (bm, "InvalidHeader"),
    (tr, "UnexpectedEof"),
    (tg, "InvalidHeader"),
    (st, "UnexpectedEof"),
  ]
  for (raw, label) in cases {
    let p = g_(raw)
    assert_true(p is Err(_) && scz(raw) is Err(_) && sgz(raw, 3) is Err(_))
    match p {
      Err(@codec.GzipError(e)) =>
        assert_true(Debug::to_repr(e).to_string().contains(label))
      _ => fail("expected GzipError")
    }
  }
  let cs = m1 + fb(m2, m2.length() - 8, 0x01)
  assert_true(ger(g_(cs)) && ger(scz(cs)) && ger(sgz(cs, 1)))
  let gr = ngz()
  gr.feed(bc[:])
  let ge = gr.next_record().unwrap_err()
  assert_true(ge is @codec.GzipError(_))
  gr.feed(m1[:])
  assert_eq((gr.next_record(), gr.finish()), (Err(ge), Err(ge)))
}

///|
test "codec property: sanitized header names drive auto_digest and getter parity" {
  let h = @header.WarcHeader::new(@header.Warc1_1, [
    ("WARC-Type()", "response"),
    ("Content-Length()", "5"),
  ])
  assert_eq((h.get_all("Content-Length"), h.get("WARC-Type()")), (["5"], None))
  assert_eq((h.get("WARC-Type()"), h.get_all("Content-Length()")), (None, []))
  let seg = rc2(
    "resource", "WARC-Segment-Number()", "1", "WARC-Payload-Digest", "x", b"x",
  )
  let sh = p_(e_(seg)).unwrap()[0].header
  assert_eq(sh.get("WARC-Segment-Number"), Some("1"))
  assert_eq(sh.get("WARC-Payload-Digest"), Some("x"))
  let trunc = rc2(
    "response", "WARC-Truncated()", "length", "WARC-Payload-Digest", "x", b"HTTP/1.1 200 OK\r\n\r\nhello",
  )
  let th = p_(e_(trunc)).unwrap()[0].header
  assert_eq(th.get("WARC-Truncated"), Some("length"))
  assert_eq(th.get("WARC-Payload-Digest"), Some("x"))
  let stale = rc1("resource", "WARC-Payload-Digest()", "x", b"x")
  let sth = p_(e_(stale)).unwrap()[0].header
  assert_eq(sth.get("WARC-Payload-Digest"), Some(sha(b"x")))
  let ct = rc2(
    "response", "Content-Type()", "text/plain", "WARC-Payload-Digest", "x", b"hello",
  )
  let ch = p_(e_(ct)).unwrap()[0].header
  assert_eq(ch.get("Content-Type"), Some("text/plain"))
  assert_eq(ch.get("WARC-Payload-Digest"), Some(sha(b"hello")))
  let f = [
    ("WARC-Type()", "response"),
    ("WARC-Record-ID", "<urn:uuid:codec-prop-wt>"),
    ("WARC-Date", "2026-12-04T00:00:00Z"),
    ("Content-Length", "0"),
  ]
  let p = b"HTTP/1.1 200 OK\r\n\r\nbody"
  let wh = p_(e_(@codec.make_record(@header.Warc1_1, f, p))).unwrap()[0].header
  assert_eq(wh.warc_type(), Some(@header.Response))
  assert_eq(wh.get("WARC-Payload-Digest"), Some(sha(b"body")))
  let d = rc2("resource", "Content-Length", "1", "Content-Length()", "2", b"x")
  assert_true(
    d.header.parse_content_length() is Err(@header.InvalidContentLength(_)),
  )
  assert_eq(p_(e_(d)).unwrap()[0].header.get_all("Content-Length"), ["1"])
}

///|
test "codec property: scan_all_gz stages records per gzip member on inner errors" {
  let vw = e_(r_("codec-prop-stage-1", b"ok"), auto_digest=false)
  let gz = @gzip.compress(vw + b"WARC/1.1\r\nBad\r\n\r\n\r\n\r\n", level=6)
  let s1 : Array[Rec] = []
  assert_true(her(@codec.scan_all_gz(gz[:], fn(r) { s1.push(r) })))
  assert_eq(s1.length(), 0)
  let r = ngz()
  r.feed(gz[:])
  assert_true(her(r.next_record()) && her(g_(gz[:])))
  let raw = vw + b"WARC/1.1\r\nWARC-Type: x\r\nContent-Length: 9\r\n\r\nshort"
  let m2 = @gzip.compress(raw, level=6)
  let s2 : Array[Rec] = []
  assert_true(ee(@codec.scan_all_gz(m2[:], fn(r) { s2.push(r) })))
  assert_eq(s2.length(), 0)
}

///|
test "codec property: WarcGzReader finish drains pending input and maps limits" {
  let l = lm(64, 128)
  let hf = b"\x1f\x8b\x08\x08\x00\x00\x00\x00\x00\xff" + Bytes::make(6000, b'a')
  let r = ngz(limits=l)
  r.feed(hf[:])
  assert_true(le(r.finish()) && le(g_(hf[:], limits=l)))
  let (g, r2) = (z_(r_("finish", b"finish-body"), auto_digest=false), ngz())
  r2.feed(g[:])
  assert_true(ee(r2.finish()))
  let r3 = ngz()
  r3.feed(g[0:g.length() - 3])
  assert_true(ger(r3.finish()))
  let r4 = ngz()
  r4.feed(b"NOT-A-GZIP-MEMBER")
  assert_true(ger(r4.finish()))
}

///|
test "codec property: WarcReader finish validates newly fed payload and separator" {
  let wire = e_(r_("codec-prop-warc-finish", b"abcdef"), auto_digest=false)
  let (n, r1) = (wire.length(), nrd())
  r1.feed(wire[0:n - 5])
  assert_eq(r1.next_record(), Ok(None))
  r1.feed(wire[n - 5:n])
  assert_true(
    r1.finish() is Err(@codec.UnexpectedEof(msg)) && msg.contains("unconsumed"),
  )
  assert_true(r1.next_record() is Ok(Some(_)))
  let (bs, r2) = (wire[0:n - 4].to_owned() + b"XXXX", nrd())
  r2.feed(bs[0:n - 5])
  assert_eq(r2.next_record(), Ok(None))
  r2.feed(bs[n - 5:n])
  assert_true(se(r2.finish()))
  let r3 = nrd()
  r3.feed(wire[0:n - 2])
  assert_eq(r3.next_record(), Ok(None))
  r3.feed(wire[n - 2:n])
  assert_true(
    r3.finish() is Err(@codec.UnexpectedEof(msg)) && msg.contains("unconsumed"),
  )
  assert_true(r3.next_record() is Ok(Some(_)))
  let r4 = nrd()
  r4.feed(wire[0:n - 4])
  assert_eq(r4.next_record(), Ok(None))
  r4.feed(b"XXXX")
  assert_true(se(r4.finish()))
}
