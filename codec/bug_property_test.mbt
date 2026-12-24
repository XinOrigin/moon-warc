///|
fn bugprop_codec_next(state : UInt64) -> UInt64 {
  state * 6364136223846793005UL + 1442695040888963407UL
}

///|
fn bugprop_codec_pick(state : UInt64, n : Int32) -> Int32 {
  if n <= 0 {
    0
  } else {
    ((state >> 33) & 0x7fffffffUL).to_int() % n
  }
}

///|
fn bugprop_codec_bytes(len : Int32, seed : UInt64) -> Bytes {
  let mut state = seed
  Bytes::makei(len, fn(_i) {
    state = bugprop_codec_next(state)
    ((state >> 33) & 0xffUL).to_int().to_byte()
  })
}

///|
fn bugprop_codec_str_bytes(s : String) -> Bytes {
  let buf = @buffer.Buffer()
  buf.write_string_utf8(s)
  buf.to_bytes()
}

///|
fn bugprop_codec_u16(buf : @buffer.Buffer, v : Int32) -> Unit {
  buf.write_byte((v & 0xff).to_byte())
  buf.write_byte(((v >> 8) & 0xff).to_byte())
}

///|
fn bugprop_codec_u32(buf : @buffer.Buffer, v : UInt32) -> Unit {
  buf.write_byte((v & 0xffU).to_byte())
  buf.write_byte(((v >> 8) & 0xffU).to_byte())
  buf.write_byte(((v >> 16) & 0xffU).to_byte())
  buf.write_byte(((v >> 24) & 0xffU).to_byte())
}

///|
fn bugprop_codec_gz_member(
  payload : Bytes,
  flg~ : Int32 = 0,
  extra~ : Bytes = b"",
  name~ : Bytes = b"",
  comment~ : Bytes = b"",
) -> Bytes {
  let hdr = @buffer.Buffer()
  hdr.write_byte(b'\x1f')
  hdr.write_byte(b'\x8b')
  hdr.write_byte(b'\x08')
  hdr.write_byte(flg.to_byte())
  hdr.write_byte(b'\x00')
  hdr.write_byte(b'\x00')
  hdr.write_byte(b'\x00')
  hdr.write_byte(b'\x00')
  hdr.write_byte(b'\x00')
  hdr.write_byte(b'\x03')
  if (flg & 0x04) != 0 {
    bugprop_codec_u16(hdr, extra.length())
    hdr.write_bytesview(extra[:])
  }
  if (flg & 0x08) != 0 {
    hdr.write_bytesview(name[:])
    hdr.write_byte(b'\x00')
  }
  if (flg & 0x10) != 0 {
    hdr.write_bytesview(comment[:])
    hdr.write_byte(b'\x00')
  }
  let deflated = @gzip.deflate_raw(payload, level=6)
  hdr.write_bytesview(deflated[:])
  bugprop_codec_u32(hdr, @gzip.crc32(payload))
  bugprop_codec_u32(hdr, payload.length().reinterpret_as_uint())
  hdr.to_bytes()
}

///|
fn bugprop_codec_limits(
  max_header : Int32,
  max_payload : Int32,
) -> @codec.ReaderLimits {
  { max_header_bytes: max_header, max_payload_bytes: max_payload, }
}

///|
fn bugprop_codec_max_comp(limits : @codec.ReaderLimits) -> Int64 {
  let max_out = limits.max_header_bytes.to_int64() +
    limits.max_payload_bytes.to_int64() +
    1024L
  let hdr_slack = if limits.max_header_bytes > 4096 {
    limits.max_header_bytes.to_int64()
  } else {
    4096L
  }
  max_out + max_out / 1024L + hdr_slack
}

///|
fn bugprop_codec_resource(seed : Int32, payload : Bytes) -> @codec.WarcRecord {
  @codec.build_resource(
    record_id="<urn:uuid:bugprop-codec-\{seed.to_string()}>",
    date="2026-12-24T00:00:00Z",
    target_uri="https://example.org/bugprop/\{seed.to_string()}",
    content_type="text/plain",
    payload,
  )
}

///|
test "bug v0.8.2 P0-1: duplicate Content-Length fails fast in parse_all/scan_all/WarcReader" {
  for seed in 0..<24 {
    let mut state = (seed.to_uint64() + 1UL) * 0x9e3779b97f4a7c15UL
    state = bugprop_codec_next(state)
    let len = bugprop_codec_pick(state, 48)
    state = bugprop_codec_next(state)
    let payload = bugprop_codec_bytes(len, state)
    state = bugprop_codec_next(state)
    let a = bugprop_codec_pick(state, 1000)
    state = bugprop_codec_next(state)
    let b = bugprop_codec_pick(state, 1000)
    let header = "WARC/1.1\r\nWARC-Type: resource\r\nWARC-Record-ID: <urn:uuid:bugprop-dup-\{seed.to_string()}>\r\nWARC-Date: 2026-12-24T00:00:00Z\r\nWARC-Target-URI: https://example.org/dup/\{seed.to_string()}\r\nContent-Type: text/plain\r\nContent-Length: \{a.to_string()}\r\nContent-Length: \{b.to_string()}\r\n\r\n"
    let raw = bugprop_codec_str_bytes(header) + payload + b"\r\n\r\n"
    assert_true(
      @codec.parse_all(raw[:])
      is Err(@codec.HeaderError(@header.InvalidContentLength(_))),
    )
    let scanned : Array[@codec.WarcRecord] = []
    assert_true(
      @codec.scan_all(raw[:], fn(r) { scanned.push(r) })
      is Err(@codec.HeaderError(@header.InvalidContentLength(_))),
    )
    assert_eq(scanned.length(), 0)
    let reader = @codec.WarcReader::new()
    reader.feed(raw[:])
    assert_true(
      reader.next_record()
      is Err(@codec.HeaderError(@header.InvalidContentLength(_))),
    )
    let good_header = "WARC/1.1\r\nWARC-Type: resource\r\nWARC-Record-ID: <urn:uuid:bugprop-ok-\{seed.to_string()}>\r\nWARC-Date: 2026-12-24T00:00:00Z\r\nWARC-Target-URI: https://example.org/ok/\{seed.to_string()}\r\nContent-Type: text/plain\r\nContent-Length: \{len.to_string()}\r\n\r\n"
    let good = bugprop_codec_str_bytes(good_header) + payload + b"\r\n\r\n"
    let parsed = @codec.parse_all(good[:]).unwrap()
    assert_eq(parsed.length(), 1)
    assert_eq(parsed[0].payload, payload)
  }
}

///|
test "bug v0.8.2 P0-6: encode_record auto_digest handles empty chunked response bodies" {
  let statuses = [200, 201, 202, 206, 301, 302, 400, 404, 500, 503]
  let empty_digest = @digest.format_warc_digest_sha256(b"")
  for seed in 0..<24 {
    let mut state = (seed.to_uint64() + 5UL) * 0x9e3779b97f4a7c15UL
    state = bugprop_codec_next(state)
    let status = statuses[bugprop_codec_pick(state, statuses.length())]
    let payload = bugprop_codec_str_bytes(
      "HTTP/1.1 \{status.to_string()} OK\r\nTransfer-Encoding: chunked\r\nContent-Type: text/plain\r\n\r\n",
    )
    let rec = @codec.build_response(
      record_id="<urn:uuid:bugprop-chunked-\{seed.to_string()}>",
      date="2026-12-24T00:00:00Z",
      target_uri="https://example.org/chunked/\{seed.to_string()}",
      payload,
    )
    let wire = @codec.encode_record(rec, auto_digest=true)
    let parsed = @codec.parse_all(wire[:]).unwrap()
    assert_eq(parsed.length(), 1)
    assert_eq(parsed[0].header.payload_digest(), Some(empty_digest))
    assert_eq(
      parsed[0].header.block_digest(),
      Some(@digest.format_warc_digest_sha256(payload)),
    )
    assert_eq(
      parsed[0].header.content_length(),
      Some(payload.length().to_int64()),
    )
  }
}

///|
test "bug v0.8.5: scan_all_gz enforces compressed member limit from ReaderLimits" {
  for seed in 0..<16 {
    let mut state = (seed.to_uint64() + 7UL) * 0x9e3779b97f4a7c15UL
    state = bugprop_codec_next(state)
    let limits = bugprop_codec_limits(
      256 + bugprop_codec_pick(state, 64),
      64 + bugprop_codec_pick(state, 64),
    )
    let max_comp = bugprop_codec_max_comp(limits)
    let payload = bugprop_codec_bytes(4 + bugprop_codec_pick(state, 16), state)
    let rec = bugprop_codec_resource(seed, payload)
    let wire = @codec.encode_record(rec, auto_digest=false)
    let ok_member = bugprop_codec_gz_member(wire)
    let parsed = @codec.parse_all_gz(ok_member[:], limits~).unwrap()
    assert_eq(parsed.length(), 1)
    assert_eq(parsed[0].payload, payload)
    let mut scanned = 0L
    let scan_ok = @codec.scan_all_gz(ok_member[:], limits~, fn(_) {
      scanned = scanned + 1L
    })
    assert_true(scan_ok is Ok(1L))
    assert_eq(scanned, 1L)
    let extra_len = (max_comp + 1L + bugprop_codec_pick(state, 64).to_int64()).to_int()
    let extra_member = bugprop_codec_gz_member(
      wire,
      flg=0x04,
      extra=Bytes::make(extra_len, b'x'),
    )
    assert_true(
      @codec.parse_all_gz(extra_member[:], limits~)
      is Err(@codec.LimitExceeded(_)),
    )
    assert_true(
      @codec.scan_all_gz(extra_member[:], limits~, fn(_) { () })
      is Err(@codec.LimitExceeded(_)),
    )
    let name_member = bugprop_codec_gz_member(
      wire,
      flg=0x08,
      name=Bytes::make(extra_len, b'n'),
    )
    assert_true(
      @codec.parse_all_gz(name_member[:], limits~)
      is Err(@codec.LimitExceeded(_)),
    )
    assert_true(
      @codec.scan_all_gz(name_member[:], limits~, fn(_) { () })
      is Err(@codec.LimitExceeded(_)),
    )
    let comment_member = bugprop_codec_gz_member(
      wire,
      flg=0x10,
      comment=Bytes::make(extra_len, b'c'),
    )
    assert_true(
      @codec.parse_all_gz(comment_member[:], limits~)
      is Err(@codec.LimitExceeded(_)),
    )
    assert_true(
      @codec.scan_all_gz(comment_member[:], limits~, fn(_) { () })
      is Err(@codec.LimitExceeded(_)),
    )
    let unterminated = b"\x1f\x8b\x08\x08\x00\x00\x00\x00\x00\xff" +
      Bytes::make((max_comp + 16L).to_int(), b'a')
    assert_true(
      @codec.scan_all_gz(unterminated[:], limits~, fn(_) { () })
      is Err(@codec.LimitExceeded(_)),
    )
    let oversized_corrupt = unterminated + b"\x00\xff\xff\xff\xff"
    assert_true(
      @codec.scan_all_gz(oversized_corrupt[:], limits~, fn(_) { () })
      is Err(@codec.LimitExceeded(_)),
    )
  }
}

///|
test "bug PR#33: scan_all_gz stages records per gzip member on inner errors" {
  let bad_records = [
    b"WARC/1.1\r\nBad Header: x\r\n\r\n", b"WARC/1.1\r\nWARC-Type: resource\r\nContent-Length: 10\r\n\r\nshort",
    b"WARC/1.1\r\nWARC-Type: resource\r\nContent-Length: abc\r\n\r\n",
  ]
  for seed in 0..<18 {
    let mut state = (seed.to_uint64() + 11UL) * 0x9e3779b97f4a7c15UL
    state = bugprop_codec_next(state)
    let payload = bugprop_codec_bytes(1 + bugprop_codec_pick(state, 24), state)
    let rec = bugprop_codec_resource(seed, payload)
    let valid = @codec.encode_record(rec, auto_digest=false)
    state = bugprop_codec_next(state)
    let bad = bad_records[bugprop_codec_pick(state, bad_records.length())]
    let gz_member = @gzip.compress(valid + bad, level=6)
    let scanned : Array[@codec.WarcRecord] = []
    let res = @codec.scan_all_gz(gz_member[:], fn(r) { scanned.push(r) })
    assert_true(res is Err(_))
    assert_eq(scanned.length(), 0)
    assert_true(@codec.parse_all_gz(gz_member[:]) is Err(_))
    let multi = @gzip.compress(valid, level=6) + @gzip.compress(bad, level=6)
    let scanned2 : Array[@codec.WarcRecord] = []
    let res2 = @codec.scan_all_gz(multi[:], fn(r) { scanned2.push(r) })
    assert_true(res2 is Err(_))
    assert_eq(scanned2.length(), 1)
    assert_eq(scanned2[0].payload, payload)
  }
}

///|
test "bug PR#33: WarcReader::finish validates payload separator and returns InvalidTrailingSeparator" {
  for seed in 0..<24 {
    let mut state = (seed.to_uint64() + 13UL) * 0x9e3779b97f4a7c15UL
    state = bugprop_codec_next(state)
    let payload = bugprop_codec_bytes(1 + bugprop_codec_pick(state, 32), state)
    let rec = bugprop_codec_resource(seed, payload)
    let wire = @codec.encode_record(rec, auto_digest=false)
    let n = wire.length()
    let bad_sep = b"X" + bugprop_codec_bytes(3, state ^ 0x5a5a5a5a5a5a5a5aUL)
    let bad_wire = wire[0:n - 4].to_owned() + bad_sep
    let r1 = @codec.WarcReader::new()
    r1.feed(bad_wire[0:n - 5])
    assert_eq(r1.next_record(), Ok(None))
    r1.feed(bad_wire[n - 5:n])
    assert_true(r1.finish() is Err(@codec.InvalidTrailingSeparator(_)))
    let r2 = @codec.WarcReader::new()
    r2.feed(bad_wire[0:n - 4])
    assert_eq(r2.next_record(), Ok(None))
    r2.feed(bad_wire[n - 4:n])
    assert_true(r2.finish() is Err(@codec.InvalidTrailingSeparator(_)))
    let r3 = @codec.WarcReader::new()
    r3.feed(wire[0:n - 2])
    assert_eq(r3.next_record(), Ok(None))
    r3.feed(wire[n - 2:n])
    assert_true(r3.finish() is Err(@codec.UnexpectedEof(_)))
    match r3.next_record() {
      Ok(Some(rec2)) => assert_eq(rec2.payload, payload)
      other =>
        fail(
          "expected buffered record after finish, got \{Debug::to_repr(other).to_string()}",
        )
    }
    let r4 = @codec.WarcReader::new()
    r4.feed(wire[0:n - 1])
    assert_true(r4.finish() is Err(@codec.UnexpectedEof(_)))
  }
}

///|
test "bug PR#33: WarcGzReader::finish drains pending input and maps LimitExceeded" {
  for seed in 0..<16 {
    let mut state = (seed.to_uint64() + 17UL) * 0x9e3779b97f4a7c15UL
    state = bugprop_codec_next(state)
    let limits = bugprop_codec_limits(
      256 + bugprop_codec_pick(state, 64),
      64 + bugprop_codec_pick(state, 64),
    )
    let max_comp = bugprop_codec_max_comp(limits)
    let payload = bugprop_codec_bytes(1 + bugprop_codec_pick(state, 16), state)
    let rec = bugprop_codec_resource(seed, payload)
    let wire = @codec.encode_record(rec, auto_digest=false)
    let huge_name = bugprop_codec_gz_member(
      wire,
      flg=0x08,
      name=Bytes::make((max_comp + 16L).to_int(), b'a'),
    )
    let r1 = @codec.WarcGzReader::new(limits~)
    r1.feed(huge_name[:])
    assert_true(r1.finish() is Err(@codec.LimitExceeded(_)))
    let gz = @gzip.compress(wire, level=6)
    let r2 = @codec.WarcGzReader::new(limits~)
    r2.feed(gz[:])
    assert_true(r2.finish() is Err(@codec.UnexpectedEof(_)))
    let r3 = @codec.WarcGzReader::new(limits~)
    r3.feed(gz[0:gz.length() - 3])
    assert_true(r3.finish() is Err(@codec.GzipError(_)))
  }
}

///|
test "bug 06aad64: WarcReader::finish reports header/content-length/limit errors before UnexpectedEof" {
  for seed in 0..<16 {
    let mut state = (seed.to_uint64() + 19UL) * 0x9e3779b97f4a7c15UL
    state = bugprop_codec_next(state)
    let limits = bugprop_codec_limits(256, 16)
    let bad_header = bugprop_codec_str_bytes(
      "WARC/1.1\r\nBad Header: x\r\nContent-Length: 0\r\n\r\n",
    )
    let r1 = @codec.WarcReader::new(limits~)
    r1.feed(bad_header[:])
    assert_true(r1.finish() is Err(@codec.HeaderError(_)))
    let cl = 17 + bugprop_codec_pick(state, 100)
    let over_limit = bugprop_codec_str_bytes(
      "WARC/1.1\r\nWARC-Type: resource\r\nContent-Length: \{cl.to_string()}\r\n\r\n",
    )
    let r2 = @codec.WarcReader::new(limits~)
    r2.feed(over_limit[:])
    assert_true(r2.finish() is Err(@codec.LimitExceeded(_)))
    let dup_cl = bugprop_codec_str_bytes(
      "WARC/1.1\r\nWARC-Type: resource\r\nContent-Length: 0\r\nContent-Length: 0\r\n\r\n",
    )
    let r3 = @codec.WarcReader::new(limits~)
    r3.feed(dup_cl[:])
    assert_true(
      r3.finish() is Err(@codec.HeaderError(@header.InvalidContentLength(_))),
    )
    let incomplete = bugprop_codec_str_bytes(
      "WARC/1.1\r\nWARC-Type: resource\r\nContent-Length: 10\r\n\r\n",
    )
    let r4 = @codec.WarcReader::new(limits~)
    r4.feed(incomplete[:])
    assert_true(r4.finish() is Err(@codec.UnexpectedEof(_)))
  }
}
