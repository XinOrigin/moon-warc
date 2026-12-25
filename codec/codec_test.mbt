///|
type Rec = @codec.WarcRecord

///|
type Lim = @codec.ReaderLimits

///|
type CErr = @codec.CodecError

///|
type S = String

///|
type B = Bytes

///|
type H = @header.WarcVersion

///|
type G = @codec.WarcGzReader

///|
type RA = Result[Array[Rec], CErr]

///|
type FN = () -> Result[Rec?, CErr]

///|
type FV = (BytesView) -> Unit

///|
type FF = () -> Result[Unit, CErr]

///|
let dl : Lim = @codec.ReaderLimits::default()

///|
fn lm(h : Int32, p : Int32) -> Lim {
  { max_header_bytes: h, max_payload_bytes: p, }
}

///|
fn r_(id : String, payload : Bytes, ct~ : String = "text/plain") -> Rec {
  @codec.build_resource(
    record_id="<urn:uuid:\{id}>",
    date="2026-12-04T00:00:00Z",
    target_uri="https://example.org/" + id,
    content_type=ct,
    payload,
  )
}

///|
let o_ : (S, B) -> Rec = (id, payload) => {
  r_(id, payload, ct="application/octet-stream")
}

///|
fn wi(id : S, p : B, filename? : S, version~ : H = @header.Warc1_1) -> Rec {
  @codec.build_warcinfo(
    record_id="<urn:uuid:\{id}>",
    date="2026-12-04T00:00:00Z",
    p,
    filename?,
    version~,
  )
}

///|
let sha : (Bytes) -> String = b => @digest.format_warc_digest_sha256(b)

///|
let sb : (Bytes, Int32, Byte) -> Bytes = (src, idx, value) => {
  Bytes::makei(src.length(), i => if i == idx { value } else { src[i] })
}

///|
let fb : (B, Int32, Int32) -> B = (src, idx, mask) => {
  sb(src, idx, (src[idx].to_int() ^ mask).to_byte())
}

///|
fn e_(rec : Rec, auto_digest~ : Bool = true) -> Bytes {
  @codec.encode_record(rec, auto_digest~)
}

///|
fn z_(rec : Rec, auto_digest~ : Bool = true, level~ : Int32 = 6) -> Bytes {
  @codec.encode_record_gz(rec, auto_digest~, level~)
}

///|
fn a_(recs : Array[Rec], auto_digest~ : Bool = true) -> Bytes {
  @codec.encode_all(recs, auto_digest~)
}

///|
fn p_(raw : BytesView, limits~ : Lim = dl) -> RA {
  @codec.parse_all(raw, limits~)
}

///|
fn g_(raw : BytesView, limits~ : Lim = dl) -> RA {
  @codec.parse_all_gz(raw, limits~)
}

///|
fn scp(raw : BytesView, limits~ : Lim = dl) -> RA {
  let out : Array[Rec] = []
  @codec.scan_all(raw, limits~, fn(r) { out.push(r) }).map(fn(_) { out })
}

///|
fn scz(raw : BytesView, limits~ : Lim = dl) -> RA {
  let out : Array[Rec] = []
  @codec.scan_all_gz(raw, limits~, fn(r) { out.push(r) }).map(fn(_) { out })
}

///|
fn nrd(limits~ : Lim = dl) -> @codec.WarcReader {
  @codec.WarcReader::new(limits~)
}

///|
fn ngz(limits~ : Lim = dl) -> G {
  @codec.WarcGzReader::new(limits~)
}

///|
let dr : (FN, Array[Rec]) -> Result[Unit, CErr] = (next, out) => {
  while next() is Ok(Some(rec)) {
    out.push(rec)
  }
  match next() {
    Err(e) => Err(e)
    _ => Ok(())
  }
}

///|
fn gc(wire : BytesView, step : Int32, rd : G, out : Array[Rec]) -> CErr? {
  let mut pos = 0
  while pos < wire.length() {
    let end = (pos + step).min(wire.length())
    rd.feed(wire[pos:end])
    if dr(fn() { rd.next_record() }, out) is Err(e) {
      return Some(e)
    }
    pos = end
  }
  None
}

///|
let sr : (BytesView, Int32, FV, FN, FF) -> RA = (r, c, f, n, e) => {
  let out : Array[Rec] = []
  let mut pos = 0
  let step = if c <= 0 { r.length() } else { c }
  while pos < r.length() {
    let end = (pos + step).min(r.length())
    f(r[pos:end])
    if dr(n, out) is Err(err) {
      return Err(err)
    }
    pos = end
  }
  e().map(fn(_) { out })
}

///|
fn spl(raw : BytesView, chunk_sz : Int32, limits~ : Lim = dl) -> RA {
  let r = nrd(limits~)
  sr(raw, chunk_sz, fn(c) { r.feed(c) }, fn() { r.next_record() }, fn() {
    r.finish()
  })
}

///|
fn sgz(raw : BytesView, chunk_sz : Int32, limits~ : Lim = dl) -> RA {
  let r = ngz(limits~)
  sr(raw, chunk_sz, fn(c) { r.feed(c) }, fn() { r.next_record() }, fn() {
    r.finish()
  })
}

///|
let eo : (BytesView, Int32) -> Bool = (r, c) => {
  spl(r, c) is Err(@codec.UnexpectedEof(_))
}

///|
let ron : (@codec.WarcReader, Bytes) -> Rec = (r, w) => {
  r.feed(w[:])
  r.next_record().unwrap().unwrap()
}

///|
let rr : (S, Array[(S, S)], B) -> Rec = (warc_type, extra, payload) => {
  let fields : Array[(String, String)] = [("WARC-Type", warc_type)]
  fields.append(extra)
  @codec.make_record(@header.Warc1_1, fields, payload)
}

///|
let rc1 : (S, S, S, B) -> Rec = (t, k, v, p) => rr(t, [(k, v)], p)

///|
let rc2 : (S, S, S, S, S, B) -> Rec = (t, a, b, c, d, p) => {
  rr(t, [(a, b), (c, d)], p)
}

///|
let t_ : (S, B) -> Rec = (t, p) => {
  let ct = match t {
    "response" => "application/http; msgtype=response"
    "request" => "application/http; msgtype=request"
    "resource" => "application/octet-stream"
    _ => "application/warc-fields"
  }
  rr(t, [("Content-Type", ct)], p)
}

///|
let cr : (Rec, Int64, Int64, Rec) -> Unit raise = (r, o, l, e) => {
  csp(r, o, l)
  assert_eq(r.header.record_id(), e.header.record_id())
  assert_eq(r.payload, e.payload)
}

///|
let csp : (Rec, Int64, Int64) -> Unit raise = (rec, off, len) => {
  assert_eq((rec.offset, rec.record_length), (off, len))
}

///|
fn[T] le(r : Result[T, CErr]) -> Bool {
  r is Err(@codec.LimitExceeded(_))
}

///|
fn[T] ee(r : Result[T, CErr]) -> Bool {
  r is Err(@codec.UnexpectedEof(_))
}

///|
fn[T] her(r : Result[T, CErr]) -> Bool {
  r is Err(@codec.HeaderError(_))
}

///|
fn[T] se(r : Result[T, CErr]) -> Bool {
  r is Err(@codec.InvalidTrailingSeparator(_))
}

///|
fn[T] ger(r : Result[T, CErr]) -> Bool {
  r is Err(@codec.GzipError(_))
}

///|
fn[T] go(r : Result[T, CErr]) -> Bool {
  r is Err(@codec.GzipError(@gzip.UnexpectedEof(_)))
}

///|
fn[T] gcr(r : Result[T, CErr]) -> Bool {
  r is Err(@codec.GzipError(@gzip.ChecksumMismatch(_)))
}

///|
let sm : (Array[Rec], Array[Rec]) -> Unit raise = (a, b) => {
  assert_eq(
    a.map(fn(r) { (r.header.fields, r.payload) }),
    b.map(fn(r) { (r.header.fields, r.payload) }),
  )
}

///|
let mr : () -> Array[Rec] = () => {
  let http = b"HTTP/1.1 200 OK\r\n\r\n"
  [
    t_("warcinfo", b"software: moon-warc\r\n"),
    t_("request", b"GET /hello HTTP/1.1\r\nHost: example.org\r\n\r\n"),
    t_("response", b"HTTP/1.1 200 OK\r\n\r\n"),
    t_("resource", b"\x00\x01\xff\xfe\r\n\r\n\x00"),
    t_("metadata", b"via: https://example.org/\r\n"),
    rc1("revisit", "WARC-Payload-Digest", sha(b"Hello"), http),
    t_("conversion", b"# Hello\n"),
    rc1("continuation", "WARC-Segment-Number", "2", b"tail"),
  ]
}

///|
test "encode_all and parse_all round-trip across all 8 WARC types" {
  let recs = mr()
  let wire = a_(recs)
  let parsed = p_(wire).unwrap()
  assert_eq(parsed.length(), 8)
  let mut off = 0L
  for i, r in parsed {
    assert_eq((r.offset, r.payload), (off, recs[i].payload))
    assert_true(r.record_length > r.payload.length().to_int64())
    off = off + r.record_length
  }
  assert_eq(off, wire.length().to_int64())
  assert_eq(a_(parsed, auto_digest=false), wire)
}

///|
test "auto_digest computes block digest and de-chunked response payload digest" {
  let p = b"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nHello\r\n0\r\n\r\n"
  let r = t_("response", p)
  let parsed = p_(e_(r)).unwrap()
  assert_eq(parsed.length(), 1)
  let h = parsed[0].header
  assert_eq(h.block_digest(), Some(sha(parsed[0].payload)))
  assert_eq(h.payload_digest(), Some(sha(b"Hello")))
}

///|
test "streaming WarcReader yields identical records across chunk sizes 1..64" {
  let w = a_(mr())
  [1, 2, 5, 17, 64].each(c => assert_eq(spl(w, c), Ok(p_(w).unwrap())))
}

///|
test "WarcReader rejects truncated payload, bad trailing CRLF, and trailing garbage" {
  let wire = e_(r_("2222", b"abcdef"))
  assert_true(p_(wire[0:wire.length() - 6]) is Err(_))
  assert_true(p_(wire[0:wire.length() - 2]) is Err(_))
  assert_true(p_(wire[0:wire.length() - 4].to_owned() + b"XXXX") is Err(_))
  assert_true(p_(wire + b"WARC/1.1\r\n") is Err(_))
}

///|
test "parse_all handles empty archive and zero-byte payload records" {
  assert_eq(p_(b""), Ok([]))
  let wire = e_(r_("empty-1", b""))
  let parsed = p_(wire).unwrap()
  assert_eq((parsed.length(), parsed[0].payload), (1, b""))
  csp(parsed[0], 0L, wire.length().to_int64())
}

///|
test "WarcReader compacts large multi-record stream beyond 4KB without losing offsets" {
  let big_body = Bytes::makei(2500, i => (65 + i % 26).to_byte())
  let wire = a_(Array::makei(4, fn(idx) { o_("big-\{idx}", big_body) }))
  assert_true(wire.length() > 10000)
  let got = spl(wire, 137).unwrap()
  assert_eq(got.length(), 4)
  let mut off = 0L
  for r in got {
    assert_eq((r.offset, r.payload), (off, big_body))
    off = off + r.record_length
  }
  assert_eq(off, wire.length().to_int64())
}

///|
test "parse_all and chunked WarcReader match exactly across >64KB multi-record compaction cycles" {
  let body = Bytes::makei(2400, i => (48 + i % 40).to_byte())
  let pad = "abcdefghijklmnopqrstuvwxyz-0123456789-abcdefghijklmnopqrstuvwxyz"
  let recs = Array::makei(30, fn(idx) {
    let r = o_("large-\{idx}", body)
    let f = r.header.with_field("X-Padding", pad).fields
    @codec.make_record(@header.Warc1_1, f, r.payload)
  })
  let wire = a_(recs)
  assert_true(wire.length() > 65536)
  let full = p_(wire).unwrap()
  assert_eq(full.length(), 30)
  [1, 17].each(step => assert_eq(spl(wire, step), Ok(full)))
}

///|
test "encode_record updates Resource WARC-Payload-Digest unless segmented" {
  let base = o_("res-digest-update", b"initial-data")
  let f = base.header.with_field("WARC-Payload-Digest", sha(b"initial-data")).fields
  let edited = @codec.make_record(@header.Warc1_1, f, b"updated-data")
  let reparsed = p_(e_(edited)).unwrap()
  assert_eq(reparsed[0].header.payload_digest(), Some(sha(b"updated-data")))
  let full_digest = sha(b"updated-data-full-entity")
  let seg_h = base.header
    .with_field("WARC-Segment-Number", "1")
    .with_field("WARC-Payload-Digest", full_digest)
  let segmented = @codec.make_record(@header.Warc1_1, seg_h.fields, b"part-one")
  let seg_reparsed = p_(e_(segmented)).unwrap()
  assert_eq(seg_reparsed[0].header.payload_digest(), Some(full_digest))
}

///|
test "WarcReader enforces ReaderLimits, supports Int64 offsets > 2GiB, and scan_all streams cleanly" {
  let wire = e_(r_("limit-test", b"0123456789abcdef"))
  let raw = b"WARC/1.1\r\nX-Huge-Unterminated: abcdefghijklmnopqrstuvwxyz"
  assert_true(le(p_(wire, limits=lm(32, 1024))))
  assert_true(le(p_(wire, limits=lm(4096, 8))))
  assert_true(le(p_(raw, limits=lm(24, 1024))))
  let big = nrd()
  big.set_bytes_consumed(5000000000L)
  csp(ron(big, wire), 5000000000L, wire.length().to_int64())
  assert_eq(big.bytes_consumed(), 5000000000L + wire.length().to_int64())
  let mut scanned = 0L
  let r_ = @codec.scan_all(wire + wire, r => scanned = scanned + r.record_length)
  assert_eq((r_, scanned), (Ok(2L), (wire.length() * 2).to_int64()))
}

///|
test "encode_all_gz and parse_all_gz preserve payloads and exact per-member compressed offsets" {
  let recs = mr()
  let gz_wire = @codec.encode_all_gz(recs)
  assert_true(gz_wire.length() < a_(recs).length())
  let parsed = g_(gz_wire).unwrap()
  assert_eq(parsed.length(), recs.length())
  let mut off = 0L
  for i, p in parsed {
    assert_eq((p.payload, p.offset), (recs[i].payload, off))
    assert_true(p.record_length > 18L)
    let slice = gz_wire[p.offset.to_int():(p.offset + p.record_length).to_int()]
    assert_eq((slice[0], slice[1]), (b'\x1f', b'\x8b'))
    off = off + p.record_length
  }
  assert_eq(off, gz_wire.length().to_int64())
}

///|
test "logical offsets follow decompressed WARC stream across gzip members" {
  let recs = mr()
  let plain = p_(a_(recs)).unwrap()
  let mut poff = 0L
  for p in plain {
    assert_eq((p.logical_offset, p.logical_length), (p.offset, p.record_length))
    assert_eq(p.logical_offset, poff)
    poff = poff + p.logical_length
  }
  let gz_wire = @codec.encode_all_gz(recs)
  let parsed = g_(gz_wire).unwrap()
  let mut loff = 0L
  for i, p in parsed {
    assert_eq(
      (p.logical_offset, p.logical_length),
      (loff, plain[i].record_length),
    )
    loff = loff + p.logical_length
  }
  let m0 = @gzip.compress(a_([recs[0], recs[1]]), level=6)
  let c = m0 + @codec.encode_all_gz([recs[2], recs[3], recs[4], recs[5]])
  let multi = g_(c).unwrap()
  assert_eq(
    (multi[0].logical_offset, multi[1].logical_offset),
    (0L, plain[0].record_length),
  )
  assert_eq(
    multi[2].logical_offset,
    plain[0].record_length + plain[1].record_length,
  )
  let rd = ngz()
  rd.feed(c)
  let streamed : Array[Rec] = []
  while rd.next_record() is Ok(Some(rec)) {
    streamed.push(rec)
  }
  assert_eq(rd.finish(), Ok(()))
  assert_eq(
    streamed.map(r => (r.logical_offset, r.logical_length)),
    multi.map(r => (r.logical_offset, r.logical_length)),
  )
  assert_eq(
    streamed.map(r => (r.offset, r.record_length)),
    multi.map(r => (r.offset, r.record_length)),
  )
}

///|
test "WarcGzReader and scan_all_gz enforce finish EOF, hard corrupt failures, and multi-record members" {
  let recs = mr()
  let m0 = @gzip.compress(a_([recs[0], recs[1]]), level=6)
  let c = m0 + @codec.encode_all_gz([recs[2], recs[3], recs[4], recs[5]])
  let e = g_(c).unwrap()
  assert_eq((e.length(), e[0].offset, e[1].offset), (6, 0L, 0L))
  assert_eq(e[1].record_length, m0.length().to_int64())
  assert_eq(e[2].offset, m0.length().to_int64())
  let s : Array[Rec] = []
  assert_eq((@codec.scan_all_gz(c, fn(r) { s.push(r) }), s), (Ok(6L), e))
  let rd = ngz()
  rd.feed(b"")
  assert_eq((rd.next_record(), rd.finish()), (Ok(None), Ok(())))
  rd.feed(c[0:c.length() - 3])
  let g : Array[Rec] = []
  assert_true(dr(fn() { rd.next_record() }, g) is Ok(_))
  assert_eq(rd.next_record(), Ok(None))
  assert_true(ger(rd.finish()))
  let b = m0 +
    b"\x1f\x8b\x09\x00\x00\x00\x00\x00\x00\x03\x03\x00\x00\x00\x00\x00\x00\x00\x00\x00"
  assert_true(ger(@codec.scan_all_gz(b, fn(_) { () })))
  let br = ngz()
  br.feed(b)
  assert_true(br.next_record() is Ok(Some(_)))
  assert_true(br.next_record() is Ok(Some(_)) && ger(br.next_record()))
}

///|
test "WarcGzReader enforces compressed member limit on unterminated FNAME and shrinks large completed buffers" {
  let gz_limited = ngz(limits=lm(64, 128))
  let f = b"\x1f\x8b\x08\x08\x00\x00\x00\x00\x00\xff" + Bytes::make(6000, b'a')
  gz_limited.feed(f)
  assert_true(le(gz_limited.next_record()))
  let large_payload = Bytes::make(70000, b'X')
  let large_gz = z_(o_("large-gz-member", large_payload), level=0)
  assert_true(large_gz.length() > 65536)
  let r = ngz()
  r.feed(large_gz)
  assert_eq(r.next_record().unwrap().unwrap().payload, large_payload)
  assert_eq((r.next_record(), r.finish()), (Ok(None), Ok(())))
}

///|
test "encode_record synchronizes mismatched Content-Length when auto_digest=false and strips stale payload digest on corrupt response" {
  let smuggle_payload = b"ok\r\n\r\nWARC/1.1\r\nWARC-Type: warcinfo\r\nWARC-Record-ID: <urn:uuid:fake>\r\nWARC-Date: 2026-11-28T00:00:00Z\r\nContent-Length: 0\r\n\r\n"
  let smuggled = rr("resource", [("Content-Length", "0")], smuggle_payload)
  let parsed = p_(e_(smuggled, auto_digest=false)).unwrap()
  assert_eq((parsed.length(), parsed[0].payload), (1, smuggle_payload))
  let corrupt_resp = rc1("response", "WARC-Payload-Digest", "x", b"x")
  assert_eq(p_(e_(corrupt_resp)).unwrap()[0].header.payload_digest(), None)
}

///|
test "WarcGzReader incremental multi-record member offsets, unconsumed finish, and inner WARC error" {
  let recs = mr()
  let m0 = @gzip.compress(a_([recs[0], recs[1]]), level=6)
  let combined = m0 + z_(recs[2])
  let (baseline, n) = (g_(combined).unwrap(), combined.length())
  for step in [1, 11] {
    let (r, got) = (ngz(), [])
    let mut pos = 0
    while pos < n {
      let end = (pos + step).min(n)
      r.feed(combined[pos:end])
      let before = got.length()
      assert_true(dr(fn() { r.next_record() }, got) is Ok(_))
      for i in before..<got.length() {
        let expected = if i < 2 { m0.length().to_int64() } else { n.to_int64() }
        assert_eq(r.bytes_consumed(), expected)
      }
      pos = end
    }
    assert_eq((r.finish(), got), (Ok(()), baseline))
  }
  let partial = ngz()
  partial.feed(m0)
  assert_true(partial.next_record() is Ok(Some(_)) && ee(partial.finish()))
  let raw = b"WARC/1.1\r\nWARC-Type: resource\r\nContent-Length: nope\r\n\r\n"
  let (bad_gz, bad_reader) = (@gzip.compress(raw, level=6), ngz())
  bad_reader.feed(bad_gz)
  assert_true(her(bad_reader.next_record()))
}

///|
test "WarcReader::finish parses buffered complete header and reports HeaderError instead of UnexpectedEof" {
  let r = nrd()
  r.feed(b"WARC/1.1\r\nWARC-Type: resource\r\nContent-Length: nope\r\n\r\n")
  assert_true(her(r.finish()) && her(r.finish()))
  let r2 = nrd(limits=lm(4096, 4))
  let raw = b"WARC/1.1\r\nWARC-Type: resource\r\nWARC-Record-ID: <urn:uuid:1>\r\nWARC-Date: 2026-12-04T00:00:00Z\r\nContent-Length: 100\r\n\r\n"
  r2.feed(raw)
  assert_true(le(r2.finish()))
}

///|
test "scan_all_gz and parse_all_gz enforce real-time compressed member limits and codec rejects smuggled headers" {
  let l = lm(64, 128)
  let f = b"\x1f\x8b\x08\x08\x00\x00\x00\x00\x00\xff" + Bytes::make(6000, b'a')
  assert_true(le(g_(f, limits=l)) && le(scz(f, limits=l)))
  let corrupt = f + b"\x00\xff\xff\xff\xff"
  assert_true(le(g_(corrupt, limits=l)) && le(scz(corrupt, limits=l)))
  for
    raw in [
      b"WARC/1.1\r\nWARC-Type: resource\r\nContent-Length : 0\r\n\r\n\r\n\r\n", b"WARC/1.1\r\nWARC-Type: resource\r\nContent-\x00Length: 0\r\n\r\n\r\n\r\n",
      b"WARC/1.1\nWARC-Type: resource\r\nContent-Length: 0\r\n\r\n\r\n\r\n", b"WARC/1.1\r\nWARC-Type: resource\rsmuggled\r\nContent-Length: 0\r\n\r\n\r\n\r\n",
    ] {
    assert_true(
      p_(raw) is Err(@codec.HeaderError(@header.InvalidHeaderLine(_))),
    )
  }
}
