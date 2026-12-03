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
