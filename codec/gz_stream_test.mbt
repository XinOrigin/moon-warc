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
