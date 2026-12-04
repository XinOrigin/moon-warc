///|
test "WarcGzReader Member-Commit leaks zero records when member 2 CRC-32 is corrupted" {
  let r1 = @codec.build_resource(
    record_id="<urn:uuid:gz-commit-1>",
    date="2026-12-04T00:00:01Z",
    target_uri="https://example.org/m1.txt",
    content_type="text/plain",
    b"first valid member body",
  )
  let r2 = @codec.build_resource(
    record_id="<urn:uuid:gz-commit-2>",
    date="2026-12-04T00:00:02Z",
    target_uri="https://example.org/m2.txt",
    content_type="text/plain",
    b"second member body that must never leak when trailer crc fails",
  )
  let m1 = @codec.encode_record_gz(r1)
  let m2 = @codec.encode_record_gz(r2)
  let bad_m2 = Bytes::makei(m2.length(), i => {
    if i == m2.length() - 5 {
      (m2[i].to_int() ^ 0x5a).to_byte()
    } else {
      m2[i]
    }
  })
  let stream = @buffer.Buffer()
  stream.write_bytesview(m1[:])
  stream.write_bytesview(bad_m2[:])
  let wire = stream.to_bytes()

  let reader = @codec.WarcGzReader::new()
  let got : Array[@codec.WarcRecord] = []
  let mut err_seen : @codec.CodecError? = None
  let mut pos = 0
  while pos < wire.length() && err_seen is None {
    let end = if pos + 17 > wire.length() { wire.length() } else { pos + 17 }
    reader.feed(wire[pos:end])
    while true {
      match reader.next_record() {
        Ok(Some(rec)) => got.push(rec)
        Ok(None) => break
        Err(e) => {
          err_seen = Some(e)
          break
        }
      }
    }
    pos = end
  }
  assert_eq(got.length(), 1)
  assert_eq(got[0].header.record_id(), Some("<urn:uuid:gz-commit-1>"))
  assert_eq(got[0].offset, 0L)
  assert_eq(got[0].record_length, m1.length().to_int64())
  match err_seen {
    Some(@codec.GzipError(@gzip.ChecksumMismatch(_))) => ()
    other =>
      fail(
        "expected ChecksumMismatch on member 2, got \{Debug::to_repr(other).to_string()}",
      )
  }
}

///|
test "WarcGzReader streams large >64 KiB single member across 32 KiB output chunks in linear time" {
  let body_buf = @buffer.Buffer()
  for i in 0..<1200 {
    body_buf.write_string_utf8(
      "line-\{i.to_string()}: moon-warc v0.6.0 streaming incremental inflate payload\n",
    )
  }
  let body = body_buf.to_bytes()
  assert_true(body.length() > 70000)
  let rec = @codec.build_resource(
    record_id="<urn:uuid:gz-large-1>",
    date="2026-12-04T00:01:00Z",
    target_uri="https://example.org/large.txt",
    content_type="text/plain",
    body,
  )
  let gz_wire = @codec.encode_record_gz(rec)
  let reader = @codec.WarcGzReader::new()
  let out : Array[@codec.WarcRecord] = []
  let mut pos = 0
  while pos < gz_wire.length() {
    let end = if pos + 31 > gz_wire.length() {
      gz_wire.length()
    } else {
      pos + 31
    }
    reader.feed(gz_wire[pos:end])
    while true {
      match reader.next_record() {
        Ok(Some(r)) => out.push(r)
        Ok(None) => break
        Err(e) =>
          fail(
            "WarcGzReader large stream failed: \{Debug::to_repr(e).to_string()}",
          )
      }
    }
    pos = end
  }
  assert_eq(reader.finish(), Ok(()))
  assert_eq(reader.bytes_consumed(), gz_wire.length().to_int64())
  assert_eq(out.length(), 1)
  assert_eq(out[0].payload, body)
  assert_eq(out[0].offset, 0L)
  assert_eq(out[0].record_length, gz_wire.length().to_int64())
}

///|
test "WarcGzReader and parse_all_gz surface Gzip ChecksumMismatch without masking by inner WARC HeaderError" {
  for lvl in [0, 6] {
    let gz = @gzip.compress(b"NOT-A-WARC\r\n\r\n", level=lvl)
    let bad_crc_gz = Bytes::makei(gz.length(), i => {
      if i == gz.length() - 8 {
        (gz[i].to_int() ^ 0xff).to_byte()
      } else {
        gz[i]
      }
    })
    match @codec.parse_all_gz(bad_crc_gz[:]) {
      Err(@codec.GzipError(@gzip.ChecksumMismatch(_))) => ()
      other =>
        fail(
          "expected parse_all_gz GzipError(ChecksumMismatch) level=\{lvl}, got \{Debug::to_repr(other).to_string()}",
        )
    }

    let reader = @codec.WarcGzReader::new()
    reader.feed(bad_crc_gz[:])
    match reader.next_record() {
      Err(@codec.GzipError(@gzip.ChecksumMismatch(_))) => ()
      other =>
        fail(
          "expected WarcGzReader GzipError(ChecksumMismatch) level=\{lvl}, got \{Debug::to_repr(other).to_string()}",
        )
    }
    match reader.finish() {
      Err(@codec.GzipError(@gzip.ChecksumMismatch(_))) => ()
      other =>
        fail(
          "expected sticky GzipError(ChecksumMismatch) from finish() level=\{lvl}, got \{Debug::to_repr(other).to_string()}",
        )
    }

    let split_reader = @codec.WarcGzReader::new()
    split_reader.feed(bad_crc_gz[0:10])
    assert_eq(split_reader.next_record(), Ok(None))
    split_reader.feed(bad_crc_gz[10:bad_crc_gz.length()])
    match split_reader.next_record() {
      Err(@codec.GzipError(@gzip.ChecksumMismatch(_))) => ()
      other =>
        fail(
          "expected split-header WarcGzReader GzipError(ChecksumMismatch) level=\{lvl}, got \{Debug::to_repr(other).to_string()}",
        )
    }
  }
}

///|
test "WarcGzReader and parse_all_gz treat negative ReaderLimits as unlimited across multi-member streams" {
  let r1 = @codec.build_resource(
    record_id="<urn:uuid:neg-lim-1>",
    date="2026-12-04T00:02:01Z",
    target_uri="https://example.org/neg1.txt",
    content_type="text/plain",
    b"first negative-limit payload",
  )
  let r2_body = Bytes::make(200, b'B')
  let r2 = @codec.build_resource(
    record_id="<urn:uuid:neg-lim-2>",
    date="2026-12-04T00:02:02Z",
    target_uri="https://example.org/neg2.txt",
    content_type="text/plain",
    r2_body,
  )
  let r3 = @codec.build_resource(
    record_id="<urn:uuid:neg-lim-3>",
    date="2026-12-04T00:02:03Z",
    target_uri="https://example.org/neg3.txt",
    content_type="text/plain",
    b"third negative-limit payload",
  )
  let m1 = @codec.encode_record_gz(r1)
  let m2 = @codec.encode_record_gz(r2)
  let m3 = @codec.encode_record_gz(r3)
  let len1 = m1.length().to_int64()
  let len2 = m2.length().to_int64()
  let len3 = m3.length().to_int64()

  let combined = @buffer.Buffer()
  combined.write_bytesview(m1[:])
  combined.write_bytesview(m2[:])
  combined.write_bytesview(m3[:])
  let wire = combined.to_bytes()

  let limit_cases : Array[@codec.ReaderLimits] = [
    { max_header_bytes: -1, max_payload_bytes: 1048576, },
    { max_header_bytes: 65536, max_payload_bytes: -1, },
    { max_header_bytes: -1, max_payload_bytes: -1, },
  ]
  for limits in limit_cases {
    let parsed = match @codec.parse_all_gz(wire[:], limits~) {
      Ok(recs) => recs
      Err(e) =>
        fail(
          "parse_all_gz failed with negative limits \{Debug::to_repr(limits).to_string()}: \{Debug::to_repr(e).to_string()}",
        )
    }
    assert_eq(parsed.length(), 3)
    assert_eq(parsed[0].offset, 0L)
    assert_eq(parsed[0].record_length, len1)
    assert_eq(parsed[0].header.record_id(), Some("<urn:uuid:neg-lim-1>"))
    assert_eq(parsed[0].payload, r1.payload)
    assert_eq(parsed[1].offset, len1)
    assert_eq(parsed[1].record_length, len2)
    assert_eq(parsed[1].header.record_id(), Some("<urn:uuid:neg-lim-2>"))
    assert_eq(parsed[1].payload, r2_body)
    assert_eq(parsed[2].offset, len1 + len2)
    assert_eq(parsed[2].record_length, len3)
    assert_eq(parsed[2].header.record_id(), Some("<urn:uuid:neg-lim-3>"))
    assert_eq(parsed[2].payload, r3.payload)

    let reader = @codec.WarcGzReader::new(limits~)
    let streamed : Array[@codec.WarcRecord] = []
    let mut pos = 0
    while pos < wire.length() {
      let end = if pos + 29 > wire.length() { wire.length() } else { pos + 29 }
      reader.feed(wire[pos:end])
      while true {
        match reader.next_record() {
          Ok(Some(rec)) => streamed.push(rec)
          Ok(None) => break
          Err(e) =>
            fail(
              "WarcGzReader failed with negative limits \{Debug::to_repr(limits).to_string()}: \{Debug::to_repr(e).to_string()}",
            )
        }
      }
      pos = end
    }
    assert_eq(reader.finish(), Ok(()))
    assert_eq(reader.bytes_consumed(), wire.length().to_int64())
    assert_eq(streamed, parsed)
  }

  // Verify the positive half of a mixed negative/positive ReaderLimits is still enforced
  let cap_payload : @codec.ReaderLimits = {
    max_header_bytes: -1,
    max_payload_bytes: 64,
  }
  assert_true(
    @codec.parse_all_gz(wire[:], limits=cap_payload)
    is Err(@codec.LimitExceeded(_)),
  )
  let r_cap_payload = @codec.WarcGzReader::new(limits=cap_payload)
  r_cap_payload.feed(wire[:])
  assert_true(r_cap_payload.next_record() is Ok(Some(_)))
  assert_true(r_cap_payload.next_record() is Err(@codec.LimitExceeded(_)))

  let cap_header : @codec.ReaderLimits = {
    max_header_bytes: 64,
    max_payload_bytes: -1,
  }
  assert_true(
    @codec.parse_all_gz(wire[:], limits=cap_header)
    is Err(@codec.LimitExceeded(_)),
  )
  let r_cap_header = @codec.WarcGzReader::new(limits=cap_header)
  r_cap_header.feed(wire[:])
  assert_true(r_cap_header.next_record() is Err(@codec.LimitExceeded(_)))
}

///|
test "WarcGzReader ignores further feed chunks after sticky error without advancing" {
  let valid_rec = @codec.build_resource(
    record_id="<urn:uuid:sticky-gz-1>",
    date="2026-12-04T00:03:01Z",
    target_uri="https://example.org/sticky-gz-1",
    content_type="text/plain",
    b"valid first member",
  )
  let m1 = @codec.encode_record_gz(valid_rec)
  let corrupt_m2 = b"\x1f\x8b\x09\x00\x00\x00\x00\x00\x00\x03\x03\x00\x00\x00\x00\x00\x00\x00\x00\x00"

  let reader = @codec.WarcGzReader::new()
  reader.feed(m1[:])
  match reader.next_record() {
    Ok(Some(got)) => {
      assert_eq(got.header.record_id(), Some("<urn:uuid:sticky-gz-1>"))
      assert_eq(got.payload, b"valid first member")
    }
    other =>
      fail(
        "expected first valid record, got \{Debug::to_repr(other).to_string()}",
      )
  }
  let consumed_before = reader.bytes_consumed()
  assert_eq(consumed_before, m1.length().to_int64())

  reader.feed(corrupt_m2[:])
  let first_err = match reader.next_record() {
    Err(e) => {
      assert_true(e is @codec.GzipError(_))
      e
    }
    other =>
      fail(
        "expected GzipError on corrupt member 2, got \{Debug::to_repr(other).to_string()}",
      )
  }

  let chunk64k = Bytes::make(65536, b'Z')
  for _ in 0..<8 {
    reader.feed(chunk64k[:])
  }
  assert_eq(reader.bytes_consumed(), consumed_before)
  assert_eq(reader.next_record(), Err(first_err))
  assert_eq(reader.finish(), Err(first_err))
  assert_eq(reader.bytes_consumed(), consumed_before)
}

///|
test "WarcReader latches HeaderError as sticky and ignores further feed chunks" {
  let valid_rec = @codec.build_resource(
    record_id="<urn:uuid:sticky-plain-1>",
    date="2026-12-04T00:03:02Z",
    target_uri="https://example.org/sticky-plain-1",
    content_type="text/plain",
    b"ok-body",
  )
  let valid_wire = @codec.encode_record(valid_rec)
  let bad_header = b"NOT-WARC/1.1\r\nWARC-Type: resource\r\nContent-Length: 0\r\n\r\n"

  let reader = @codec.WarcReader::new()
  reader.feed(valid_wire[:])
  match reader.next_record() {
    Ok(Some(got)) => {
      assert_eq(got.header.record_id(), Some("<urn:uuid:sticky-plain-1>"))
      assert_eq(got.payload, b"ok-body")
    }
    other =>
      fail(
        "expected first valid record, got \{Debug::to_repr(other).to_string()}",
      )
  }
  let consumed_before = reader.bytes_consumed()
  assert_eq(consumed_before, valid_wire.length().to_int64())

  reader.feed(bad_header[:])
  let first_err = match reader.next_record() {
    Err(e) => {
      assert_true(e is @codec.HeaderError(_))
      e
    }
    other =>
      fail(
        "expected HeaderError on malformed header, got \{Debug::to_repr(other).to_string()}",
      )
  }

  let chunk64k = Bytes::make(65536, b'Q')
  for _ in 0..<8 {
    reader.feed(chunk64k[:])
  }
  reader.feed(valid_wire[:])
  assert_eq(reader.bytes_consumed(), consumed_before)
  assert_eq(reader.next_record(), Err(first_err))
  assert_eq(reader.finish(), Err(first_err))
  assert_eq(reader.bytes_consumed(), consumed_before)
}

///|
test "WarcReader::reset reuses buffer with custom base_offset and recovers from sticky error" {
  let a1 = @codec.build_resource(
    record_id="<urn:uuid:reset-a1>",
    date="2026-12-04T00:04:01Z",
    target_uri="https://example.org/reset/a1",
    content_type="text/plain",
    b"archive-one-payload",
  )
  let wire1 = @codec.encode_record(a1)

  let b1 = @codec.build_resource(
    record_id="<urn:uuid:reset-b1>",
    date="2026-12-04T00:04:02Z",
    target_uri="https://example.org/reset/b1",
    content_type="text/plain",
    b"archive-two-first",
  )
  let b2 = @codec.build_resource(
    record_id="<urn:uuid:reset-b2>",
    date="2026-12-04T00:04:03Z",
    target_uri="https://example.org/reset/b2",
    content_type="text/plain",
    b"archive-two-second",
  )
  let wire2_r1 = @codec.encode_record(b1)
  let wire2_r2 = @codec.encode_record(b2)
  let wire2 = wire2_r1 + wire2_r2

  let reader = @codec.WarcReader::new()
  reader.feed(wire1[:])
  match reader.next_record() {
    Ok(Some(rec)) => {
      assert_eq(rec.offset, 0L)
      assert_eq(rec.record_length, wire1.length().to_int64())
      assert_eq(rec.payload, b"archive-one-payload")
    }
    other =>
      fail(
        "expected archive 1 record, got \{Debug::to_repr(other).to_string()}",
      )
  }
  assert_eq(reader.next_record(), Ok(None))
  assert_eq(reader.finish(), Ok(()))

  // Reset with custom base_offset=128L and parse archive 2
  reader.reset(base_offset=128L)
  assert_eq(reader.bytes_consumed(), 128L)
  reader.feed(wire2[:])
  match reader.next_record() {
    Ok(Some(rec)) => {
      assert_eq(rec.header.record_id(), Some("<urn:uuid:reset-b1>"))
      assert_eq(rec.offset, 128L)
      assert_eq(rec.record_length, wire2_r1.length().to_int64())
      assert_eq(rec.payload, b"archive-two-first")
    }
    other =>
      fail(
        "expected archive 2 record 1, got \{Debug::to_repr(other).to_string()}",
      )
  }
  match reader.next_record() {
    Ok(Some(rec)) => {
      assert_eq(rec.header.record_id(), Some("<urn:uuid:reset-b2>"))
      assert_eq(rec.offset, 128L + wire2_r1.length().to_int64())
      assert_eq(rec.record_length, wire2_r2.length().to_int64())
      assert_eq(rec.payload, b"archive-two-second")
    }
    other =>
      fail(
        "expected archive 2 record 2, got \{Debug::to_repr(other).to_string()}",
      )
  }
  assert_eq(reader.next_record(), Ok(None))
  assert_eq(reader.finish(), Ok(()))
  assert_eq(reader.bytes_consumed(), 128L + wire2.length().to_int64())

  // Trigger a sticky HeaderError, then verify reset() recovers cleanly
  reader.feed(b"CORRUPT-HEADER\r\n\r\n"[:])
  assert_true(reader.next_record() is Err(@codec.HeaderError(_)))
  assert_true(reader.finish() is Err(@codec.HeaderError(_)))

  reader.reset()
  assert_eq(reader.bytes_consumed(), 0L)
  reader.feed(wire1[:])
  match reader.next_record() {
    Ok(Some(rec)) => {
      assert_eq(rec.header.record_id(), Some("<urn:uuid:reset-a1>"))
      assert_eq(rec.offset, 0L)
      assert_eq(rec.record_length, wire1.length().to_int64())
      assert_eq(rec.payload, b"archive-one-payload")
    }
    other =>
      fail(
        "expected clean recovery after reset(), got \{Debug::to_repr(other).to_string()}",
      )
  }
  assert_eq(reader.next_record(), Ok(None))
  assert_eq(reader.finish(), Ok(()))

  // Verify oversized >1 MiB buffer shrinks and parses cleanly after reset()
  let huge_payload = Bytes::make(1100000, b'M')
  let huge_rec = @codec.build_resource(
    record_id="<urn:uuid:reset-huge>",
    date="2026-12-04T00:04:04Z",
    target_uri="https://example.org/reset/huge",
    content_type="application/octet-stream",
    huge_payload,
  )
  let huge_wire = @codec.encode_record(huge_rec, auto_digest=false)
  reader.reset(base_offset=-42L)
  assert_eq(reader.bytes_consumed(), 0L)
  reader.feed(huge_wire[:])
  match reader.next_record() {
    Ok(Some(rec)) => {
      assert_eq(rec.payload.length(), 1100000)
      assert_eq(rec.offset, 0L)
    }
    other =>
      fail(
        "expected oversized record parse, got \{Debug::to_repr(other).to_string()}",
      )
  }
  assert_eq(reader.finish(), Ok(()))
  reader.reset()
  reader.feed(wire1[:])
  match reader.next_record() {
    Ok(Some(rec)) => {
      assert_eq(rec.header.record_id(), Some("<urn:uuid:reset-a1>"))
      assert_eq(rec.offset, 0L)
    }
    other =>
      fail(
        "expected post-shrink parse, got \{Debug::to_repr(other).to_string()}",
      )
  }
  assert_eq(reader.finish(), Ok(()))
}

///|
test "WarcGzReader streams 20 consecutive .warc.gz members in 19-byte chunks reusing member_reader" {
  let expected_payloads : Array[Bytes] = []
  let expected_offsets : Array[Int64] = []
  let expected_lengths : Array[Int64] = []
  let combined = @buffer.Buffer()
  let mut running_offset = 0L

  for i in 0..<20 {
    let payload = Bytes::makei(40 + i * 13, j => (65 + (i + j) % 26).to_byte())
    let sec_str = if i < 10 { "0" + i.to_string() } else { i.to_string() }
    let rec = @codec.build_resource(
      record_id="<urn:uuid:reuse-member-\{i.to_string()}>",
      date="2026-12-04T00:05:\{sec_str}Z",
      target_uri="https://example.org/member/\{i.to_string()}",
      content_type="text/plain",
      payload,
    )
    let member_gz = @codec.encode_record_gz(rec)
    let m_len = member_gz.length().to_int64()
    expected_payloads.push(payload)
    expected_offsets.push(running_offset)
    expected_lengths.push(m_len)
    combined.write_bytesview(member_gz[:])
    running_offset = running_offset + m_len
  }

  let wire = combined.to_bytes()
  assert_eq(running_offset, wire.length().to_int64())

  let reader = @codec.WarcGzReader::new()
  let got : Array[@codec.WarcRecord] = []
  let mut pos = 0
  while pos < wire.length() {
    let end = if pos + 19 > wire.length() { wire.length() } else { pos + 19 }
    reader.feed(wire[pos:end])
    while true {
      match reader.next_record() {
        Ok(Some(rec)) => got.push(rec)
        Ok(None) => break
        Err(e) =>
          fail(
            "WarcGzReader 20-member stream failed: \{Debug::to_repr(e).to_string()}",
          )
      }
    }
    pos = end
  }

  assert_eq(reader.finish(), Ok(()))
  assert_eq(reader.bytes_consumed(), wire.length().to_int64())
  assert_eq(got.length(), 20)
  for i in 0..<20 {
    assert_eq(
      got[i].header.record_id(),
      Some("<urn:uuid:reuse-member-\{i.to_string()}>"),
    )
    assert_eq(got[i].offset, expected_offsets[i])
    assert_eq(got[i].record_length, expected_lengths[i])
    assert_eq(got[i].payload, expected_payloads[i])
  }
}

///|
test "WarcReader accepts 1-byte chunked header at exact max_header_bytes across split CRLFCRLF" {
  let rec = @codec.build_resource(
    record_id="<urn:uuid:exact-hdr-limit>",
    date="2026-12-04T06:00:00Z",
    target_uri="https://example.org/exact-header",
    content_type="text/plain",
    b"ok",
  )
  let wire = @codec.encode_record(rec, auto_digest=false)
  let hdr_wire = rec.header.serialize()
  // serialize() ends with "\r\n\r\n" (4 bytes), so hdr_body_len == hdr_wire.length() - 4
  let exact_limit = hdr_wire.length() - 4
  let reader = @codec.WarcReader::new(limits={
    max_header_bytes: exact_limit,
    max_payload_bytes: 1024,
  })
  let mut parsed : @codec.WarcRecord? = None
  for i in 0..<wire.length() {
    reader.feed(wire[i:i + 1])
    match reader.next_record() {
      Ok(Some(r)) => parsed = Some(r)
      Ok(None) => ()
      Err(e) =>
        fail(
          "1-byte chunked exact max_header_bytes failed at byte \{i.to_string()}: \{Debug::to_repr(e).to_string()}",
        )
    }
  }
  match parsed {
    Some(r) => {
      assert_eq(r.header.record_id(), Some("<urn:uuid:exact-hdr-limit>"))
      assert_eq(r.payload, b"ok")
    }
    None => fail("expected exact-limit record to parse")
  }
  assert_eq(reader.finish(), Ok(()))
}

///|
fn stream_plain_with_chunk(
  raw : BytesView,
  limits : @codec.ReaderLimits,
  chunk_sz : Int32,
) -> Result[Array[@codec.WarcRecord], @codec.CodecError] {
  let reader = @codec.WarcReader::new(limits~)
  let out : Array[@codec.WarcRecord] = []
  let mut pos = 0
  let step = if chunk_sz <= 0 { raw.length() } else { chunk_sz }
  while pos < raw.length() {
    let end = if pos + step > raw.length() { raw.length() } else { pos + step }
    reader.feed(raw[pos:end])
    while true {
      match reader.next_record() {
        Ok(Some(rec)) => out.push(rec)
        Ok(None) => break
        Err(e) => return Err(e)
      }
    }
    pos = end
  }
  match reader.finish() {
    Ok(_) => Ok(out)
    Err(e) => Err(e)
  }
}

///|
fn stream_gz_with_chunk(
  raw : BytesView,
  limits : @codec.ReaderLimits,
  chunk_sz : Int32,
) -> Result[Array[@codec.WarcRecord], @codec.CodecError] {
  let reader = @codec.WarcGzReader::new(limits~)
  let out : Array[@codec.WarcRecord] = []
  let mut pos = 0
  let step = if chunk_sz <= 0 { raw.length() } else { chunk_sz }
  while pos < raw.length() {
    let end = if pos + step > raw.length() { raw.length() } else { pos + step }
    reader.feed(raw[pos:end])
    while true {
      match reader.next_record() {
        Ok(Some(rec)) => out.push(rec)
        Ok(None) => break
        Err(e) => return Err(e)
      }
    }
    pos = end
  }
  match reader.finish() {
    Ok(_) => Ok(out)
    Err(e) => Err(e)
  }
}

///|
test "WarcReader and parse_all match across truncated separator and overlong header boundaries" {
  let anchors : Array[@codec.WarcRecord] = [
    @codec.build_resource(
      record_id="<urn:uuid:diff-anchor-res>",
      date="2026-12-04T08:00:00Z",
      target_uri="https://example.org/len",
      content_type="text/plain",
      b"HELLO",
    ),
    @codec.build_warcinfo(
      record_id="<urn:uuid:diff-anchor-wi>",
      date="2026-12-04T08:00:01Z",
      filename="anchor.warc",
      b"software: moon-warc\r\n",
    ),
  ]

  for rec in anchors {
    let wire = @codec.encode_record(rec)
    let hdr_end = match wire[:].find(b"\r\n\r\n") {
      Some(idx) => idx
      None => fail("expected CRLFCRLF in encoded WARC record")
    }
    let lim : @codec.ReaderLimits = {
      max_header_bytes: hdr_end,
      max_payload_bytes: 67108864,
    }

    // 1. Truncated inside CRLFCRLF separator (hdr_body_len == max_header_bytes, k = 1..3):
    // Header body did NOT exceed max_header_bytes; all paths must report UnexpectedEof.
    for k in [1, 2, 3] {
      let cut = wire[0:hdr_end + k]
      assert_true(
        @codec.parse_all(cut, limits=lim) is Err(@codec.UnexpectedEof(_)),
      )
      assert_true(
        @codec.scan_all(cut, limits=lim, fn(_) { () })
        is Err(@codec.UnexpectedEof(_)),
      )
      for chunk_sz in [1, 2, 3, cut.length()] {
        assert_true(
          stream_plain_with_chunk(cut, lim, chunk_sz)
          is Err(@codec.UnexpectedEof(_)),
        )
      }
    }

    // 2. Unterminated header body exceeding max_header_bytes by 1..4 non-CRLF bytes:
    // Committed header body exceeds max_header_bytes; all paths must report exact LimitExceeded.
    for over in [1, 2, 3, 4] {
      let extra = Bytes::make(over, b'X')
      let raw_over = wire[0:hdr_end].to_owned() + extra
      let oneshot = @codec.parse_all(raw_over[:], limits=lim)
      assert_true(oneshot is Err(@codec.LimitExceeded(_)))
      for chunk_sz in [1, 2, 3, raw_over.length()] {
        assert_eq(stream_plain_with_chunk(raw_over[:], lim, chunk_sz), oneshot)
      }
    }

    // 3. Direct finish() after feed() without next_record():
    // Valid complete record > max_header_bytes must report UnexpectedEof (unconsumed), NOT LimitExceeded.
    let unconsumed_reader = @codec.WarcReader::new(limits=lim)
    unconsumed_reader.feed(wire[:])
    assert_true(unconsumed_reader.finish() is Err(@codec.UnexpectedEof(_)))

    let tight_lim : @codec.ReaderLimits = {
      max_header_bytes: hdr_end - 1,
      max_payload_bytes: 67108864,
    }
    let over_term_reader = @codec.WarcReader::new(limits=tight_lim)
    over_term_reader.feed(wire[:])
    assert_true(over_term_reader.finish() is Err(@codec.LimitExceeded(_)))
    assert_true(over_term_reader.next_record() is Err(@codec.LimitExceeded(_)))
  }

  // 4. Zero max_header_bytes boundary across 1-byte chunks vs parse_all
  let zero_lim : @codec.ReaderLimits = {
    max_header_bytes: 0,
    max_payload_bytes: 1024,
  }
  assert_true(
    @codec.parse_all(b"\r\n\r\n", limits=zero_lim) is Err(@codec.HeaderError(_)),
  )
  assert_true(
    stream_plain_with_chunk(b"\r\n\r\n", zero_lim, 1)
    is Err(@codec.HeaderError(_)),
  )
  assert_true(
    @codec.parse_all(b"W", limits=zero_lim) is Err(@codec.LimitExceeded(_)),
  )
  assert_true(
    stream_plain_with_chunk(b"W", zero_lim, 1) is Err(@codec.LimitExceeded(_)),
  )
}

///|
test "WarcGzReader and parse_all_gz match on LimitExceeded mapping and compressed member caps" {
  // 1. Oversized payload exceeding both max_payload_bytes and max_member_output_for_limits
  let big_rec = @codec.build_resource(
    record_id="<urn:uuid:gz-diff-lim-1>",
    date="2026-12-04T08:10:00Z",
    target_uri="https://example.org/big",
    content_type="application/octet-stream",
    Bytes::make(2000, b'A'),
  )
  let big_gz = @codec.encode_record_gz(big_rec)
  let small_lim : @codec.ReaderLimits = {
    max_header_bytes: 512,
    max_payload_bytes: 256,
  }
  assert_true(
    @codec.parse_all_gz(big_gz[:], limits=small_lim)
    is Err(@codec.LimitExceeded(_)),
  )
  for chunk_sz in [1, 64, big_gz.length()] {
    assert_true(
      stream_gz_with_chunk(big_gz[:], small_lim, chunk_sz)
      is Err(@codec.LimitExceeded(_)),
    )
  }

  // 2. Incomplete Gzip member with 6000-byte FNAME exceeding compressed cap
  let fname_lim : @codec.ReaderLimits = {
    max_header_bytes: 64,
    max_payload_bytes: 128,
  }
  let huge_fname = b"\x1f\x8b\x08\x08\x00\x00\x00\x00\x00\xff" +
    Bytes::make(6000, b'a')
  assert_true(
    @codec.parse_all_gz(huge_fname[:], limits=fname_lim)
    is Err(@codec.LimitExceeded(_)),
  )
  assert_true(
    stream_gz_with_chunk(huge_fname[:], fname_lim, 37)
    is Err(@codec.LimitExceeded(_)),
  )

  // 3. Valid Gzip member wrapping truncated/overlong WARC headers in (max, max+3]
  let rec = @codec.build_resource(
    record_id="<urn:uuid:gz-diff-hdr>",
    date="2026-12-04T08:11:00Z",
    target_uri="https://example.org/gz-hdr",
    content_type="text/plain",
    b"HELLO",
  )
  let plain = @codec.encode_record(rec)
  let hdr_end = plain[:].find(b"\r\n\r\n").unwrap()
  let hdr_lim : @codec.ReaderLimits = {
    max_header_bytes: hdr_end,
    max_payload_bytes: 65536,
  }
  let gz_trunc_sep = @gzip.compress(plain[0:hdr_end + 2])
  assert_true(
    @codec.parse_all_gz(gz_trunc_sep[:], limits=hdr_lim)
    is Err(@codec.UnexpectedEof(_)),
  )
  assert_true(
    stream_gz_with_chunk(gz_trunc_sep[:], hdr_lim, 1)
    is Err(@codec.UnexpectedEof(_)),
  )

  let gz_over_hdr = @gzip.compress(plain[0:hdr_end].to_owned() + b"XY")
  assert_true(
    @codec.parse_all_gz(gz_over_hdr[:], limits=hdr_lim)
    is Err(@codec.LimitExceeded(_)),
  )
  assert_true(
    stream_gz_with_chunk(gz_over_hdr[:], hdr_lim, 1)
    is Err(@codec.LimitExceeded(_)),
  )
}

///|
test "WarcGzReader 1-byte chunking preserves Gzip ChecksumMismatch and UnexpectedEof over inner HeaderError" {
  let lim = @codec.ReaderLimits::default()
  for lvl in [0, 6] {
    let valid_gz = @gzip.compress(b"NOT-A-WARC\r\n\r\n", level=lvl)
    let bad_crc_gz = Bytes::makei(valid_gz.length(), i => {
      if i == valid_gz.length() - 8 {
        (valid_gz[i].to_int() ^ 0xff).to_byte()
      } else {
        valid_gz[i]
      }
    })
    for chunk_sz in [1, 2, 5, bad_crc_gz.length()] {
      match stream_gz_with_chunk(bad_crc_gz[:], lim, chunk_sz) {
        Err(@codec.GzipError(@gzip.ChecksumMismatch(_))) => ()
        other =>
          fail(
            "expected ChecksumMismatch at chunk=\{chunk_sz.to_string()} level=\{lvl.to_string()}, got \{Debug::to_repr(other).to_string()}",
          )
      }
    }

    // Truncated before 8-byte Gzip trailer must report GzipError(UnexpectedEof) across all chunk sizes
    let trunc_gz = valid_gz[0:valid_gz.length() - 4]
    assert_true(
      @codec.parse_all_gz(trunc_gz, limits=lim)
      is Err(@codec.GzipError(@gzip.UnexpectedEof(_))),
    )
    for chunk_sz in [1, 3, trunc_gz.length()] {
      match stream_gz_with_chunk(trunc_gz, lim, chunk_sz) {
        Err(@codec.GzipError(@gzip.UnexpectedEof(_))) => ()
        other =>
          fail(
            "expected GzipError(UnexpectedEof) at chunk=\{chunk_sz.to_string()} level=\{lvl.to_string()}, got \{Debug::to_repr(other).to_string()}",
          )
      }
    }
  }
}
