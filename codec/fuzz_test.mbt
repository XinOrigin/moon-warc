///|
let fpattern : (Int32, Int32) -> B = (len, seed) => {
  Bytes::makei(len, i => ((i * 37 + seed * 13) % 256).to_byte())
}

///|
let fcorpus : () -> Array[Rec] = () => {
  let chunked = b"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n1\r\n\x00\r\n0\r\n\r\n"
  [
    t_("warcinfo", b"software: moon-warc/0.1.0\r\nhost: fuzz.local\r\n"),
    rc2(
      "request", "Content-Type", "application/http; msgtype=request", "WARC-Concurrent-To",
      "<u:f3>", b"GET / HTTP/1.1\r\n\r\n",
    ),
    t_("response", chunked),
    t_("resource", b"\x00\r\n\r\n\xff\xfe\x00\r\n\r\n\xff"),
    rc1("revisit", "WARC-Payload-Digest", sha(b"Hello\x00\r\n\r\n\xff"), b""),
  ]
}

///|
let fstream : (B, Array[Rec], Int32) -> Unit raise = (w, exp, sz) => {
  let got = spl(w, sz).unwrap()
  assert_eq(got, exp)
  po(got, w.length().to_int64())
}

///|
let fboundary : (Int32) -> Unit raise = n => {
  let p = fpattern(n, n + 1)
  let (r1, p2) = (o_("bound-\{n}-a", p), b"\x00\r\n\r\n\xff" + p)
  let w = a_([r1, o_("bound-\{n}-b", p2)])
  let b = p_(w).unwrap()
  assert_eq(b.map(fn(r) { r.payload }), [p, p2])
  [1, 2, 3, 7, 13, 31, 64, 256, w.length()].each(c => fstream(w, b, c))
}

///|
let fchunk : (Int32) -> Unit raise = chunk_sz => {
  let wire = a_(fcorpus())
  fstream(wire, p_(wire).unwrap(), chunk_sz)
}

///|
test "fuzz stream chunk_size=1 byte-by-byte across multi-record archive" {
  fchunk(1)
}

///|
test "fuzz stream chunk_size=2 across multi-record archive" {
  fchunk(2)
}

///|
test "fuzz stream chunk_size=3 across multi-record archive" {
  fchunk(3)
}

///|
test "fuzz stream chunk_size=7 across multi-record archive" {
  fchunk(7)
}

///|
test "fuzz stream chunk_size=13 across multi-record archive" {
  fchunk(13)
}

///|
test "fuzz stream chunk_size=31 across multi-record archive" {
  fchunk(31)
}

///|
test "fuzz stream chunk_size=64 across multi-record archive" {
  fchunk(64)
}

///|
test "fuzz stream chunk_size=256 across multi-record archive" {
  fchunk(256)
}

///|
test "fuzz stream chunk_size=full single feed" {
  fchunk(a_(fcorpus()).length())
}

///|
test "fuzz stream alternating empty feeds and prime chunk splits" {
  let wire = a_(fcorpus())
  let baseline = p_(wire).unwrap()
  let (reader, got) = (nrd(), [])
  let steps = [0, 1, 0, 3, 0, 7, 0, 13, 0, 31]
  let mut pos = 0
  let mut idx = 0
  while pos < wire.length() {
    let sz = steps[idx % steps.length()]
    idx = idx + 1
    let end = (pos + sz).min(wire.length())
    reader.feed(wire[pos:end])
    if dr(fn() { reader.next_record() }, got) is Err(_) {
      fail("stream failed with empty feeds")
    }
    pos = end
  }
  assert_eq((reader.finish(), got), (Ok(()), baseline))
}

///|
test "fuzz boundary payload length=0 across chunk sizes 1..full" {
  fboundary(0)
}

///|
test "fuzz boundary payload length=1 across chunk sizes 1..full" {
  fboundary(1)
}

///|
test "fuzz boundary payload length=63 across chunk sizes 1..full" {
  fboundary(63)
}

///|
test "fuzz boundary payload length=64 across chunk sizes 1..full" {
  fboundary(64)
}

///|
test "fuzz boundary payload length=65 across chunk sizes 1..full" {
  fboundary(65)
}

///|
test "fuzz boundary payload length=512 across chunk sizes 1..full" {
  fboundary(512)
}

///|
test "fuzz folded multi-line headers with spaces tabs and empty continuation" {
  let (p, hb) = (b"\x00\r\n\r\n\xffpayload", @buffer.Buffer(capacity=512))
  let h = "WARC/1.1\r\nWARC-Type: resource\r\nWARC-Record-ID: <urn:uuid:folded-1>\r\nWARC-Date: 2026-11-25T12:00:00Z\r\nWARC-Target-URI: https://example.org/\r\n  folded/path\r\nX-Folded: first\r\n  second\r\n\t\r\n\tthird\r\nWARC-Block-Digest: \{sha(p)}\r\nContent-Type: application/octet-stream\r\nContent-Length: 13\r\n\r\n"
  hb.write_string_utf8(h)
  let w = hb.to_bytes() + p + b"\r\n\r\n"
  let b = p_(w).unwrap()
  assert_eq((b.length(), b[0].payload), (1, p))
  let h = b[0].header
  assert_eq(h.target_uri(), Some("https://example.org/ folded/path"))
  assert_eq(h.get("X-Folded"), Some("first second third"))
  [1, 2, 3, 7, 13, 31, 64, 256, w.length()].each(c => fstream(w, b, c))
}

///|
test "fuzz binary payload containing NUL CRLFCRLF and 0xFF bytes" {
  let bin = b"\x00\r\n\r\n\xff\x00\r\n\r\n\xff\x80\x7f\r\n\r\n"
  let rec = o_("bin-crlfcrlf", bin)
  let wire = a_([rec, rec])
  let baseline = p_(wire).unwrap()
  assert_eq(baseline.map(fn(r) { r.payload }), [bin, bin])
  [1, 2, 3, 7, 13, 31, 64, 256, wire.length()].each(chunk_sz => {
    fstream(wire, baseline, chunk_sz)
  })
}

///|
test "fuzz binary payload mimicking fake WARC/1.1 header inside body" {
  let fake_inner = b"WARC/1.1\r\nWARC-Type: warcinfo\r\nContent-Length: 0\r\n\r\n\r\n\r\n\x00\xff"
  let outer = r_("nested-fake-warc", fake_inner, ct="application/warc")
  let wire = a_([outer, wi("follower-ok", b"ok: true\r\n")])
  let baseline = p_(wire).unwrap()
  assert_eq(baseline.map(fn(r) { r.payload }), [fake_inner, b"ok: true\r\n"])
  [1, 2, 3, 7, 13, 31, 64, 256, wire.length()].each(chunk_sz => {
    fstream(wire, baseline, chunk_sz)
  })
}

///|
test "fuzz WARC/1.0 and WARC/1.1 mixed records with CRLF split across chunks" {
  let r1 = wi("v10-wi", b"format: WARC/1.0\r\n", version=@header.Warc1_0)
  let wire = a_([r1, t_("response", b"HTTP/1.1 200 OK\r\n\r\n")])
  let baseline = p_(wire).unwrap()
  assert_eq(baseline[0].header.version, @header.Warc1_0)
  assert_eq(baseline[1].header.version, @header.Warc1_1)
  [1, 3, 7].each(chunk_sz => fstream(wire, baseline, chunk_sz))
}

///|
test "fuzz streaming compaction exactly at and across 4096-byte boundary" {
  let recs = Array::makei(5, idx => {
    o_("compact-\{idx}", fpattern(1024 + idx, idx))
  })
  let wire = a_(recs)
  assert_true(wire.length() > 5120)
  [13, 31, 256].each(chunk_sz => fstream(wire, p_(wire).unwrap(), chunk_sz))
}

///|
test "fuzz codec rejects truncated header, truncated payload, split bad trailer, and trailing byte" {
  let wire = e_(o_("err-stream", b"\x00\x01\x02\x03\x04\x05"))
  assert_true(eo(wire[0:20], 1) && eo(wire[0:wire.length() - 5], 3))
  assert_true(eo(wire[0:wire.length() - 1], 1))
  let bt = wire[0:wire.length() - 1].to_owned() + b"X"
  assert_true(spl(bt, 1) is Err(@codec.InvalidTrailingSeparator(_)))
  assert_true(eo(wire + b"!", 7))
}
