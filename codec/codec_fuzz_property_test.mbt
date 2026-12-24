///|
fn codec_prop_next(state : UInt64) -> UInt64 {
  state * 6364136223846793005UL + 1442695040888963407UL
}

///|
fn codec_prop_pick(state : UInt64, n : Int32) -> Int32 {
  ((state >> 33).to_int() % n + n) % n
}

///|
fn codec_prop_bytes(len : Int32, seed : UInt64) -> Bytes {
  let mut state = seed
  Bytes::makei(len, fn(_i) {
    state = codec_prop_next(state)
    ((state >> 33) & 0xffUL).to_int().to_byte()
  })
}

///|
fn codec_prop_payload(len : Int32, seed : UInt64, variant : Int32) -> Bytes {
  let base = codec_prop_bytes(len, seed)
  match variant % 5 {
    0 => base
    1 => b"\x00\r\n\r\n\xff" + base
    2 => base + b"\r\n\r\nWARC/1.1\r\nContent-Length: 0\r\n\r\n"
    3 =>
      b"WARC/1.1\r\nWARC-Type: warcinfo\r\nContent-Length: 0\r\n\r\n\r\n\r\n" +
      base
    _ => base + b"\x00\xff\x80\x7f"
  }
}

///|
fn codec_prop_record(seed : UInt64, idx : Int32) -> @codec.WarcRecord {
  let mut state = (seed + 1UL) * 0x9e3779b97f4a7c15UL
  state = codec_prop_next(state)
  let version = if seed % 2 == 0 { @header.Warc1_1 } else { @header.Warc1_0 }
  let lengths = [0, 1, 2, 3, 7, 15, 63, 64, 65, 127, 255, 256, 257, 512, 1024]
  let len = lengths[codec_prop_pick(state, lengths.length())]
  state = codec_prop_next(state)
  let payload = codec_prop_payload(len, state, idx + seed.to_int())
  let types = [
    "warcinfo", "response", "resource", "request", "metadata", "revisit", "conversion",
    "continuation", "custom-type",
  ]
  state = codec_prop_next(state)
  let warc_type = types[codec_prop_pick(state, types.length())]
  let fields : Array[(String, String)] = [
    ("WARC-Type", warc_type),
    (
      "WARC-Record-ID",
      "<urn:uuid:codec-prop-\{seed.to_string()}-\{idx.to_string()}>",
    ),
    ("WARC-Date", "2026-12-24T08:00:0\{idx.to_string()}Z"),
    (
      "WARC-Target-URI",
      "https://example.org/prop/\{seed.to_string()}/\{idx.to_string()}?a=1&b=2",
    ),
    ("Content-Type", "application/octet-stream"),
    ("Content-Length", payload.length().to_string()),
  ]
  let extra_names = [
    "X-Note", "X-Tab", "X-Unicode", "X-Colon", "X-Empty", "WARC-Concurrent-To",
  ]
  let extra_values = [
    "plain-value",
    "a b c",
    "a\tb",
    "中文值",
    "a:b:c",
    "",
    "x".repeat(24),
  ]
  state = codec_prop_next(state)
  let extra_count = codec_prop_pick(state, 4)
  for k in 0..<extra_count {
    state = codec_prop_next(state)
    let name = extra_names[codec_prop_pick(state, extra_names.length())]
    state = codec_prop_next(state)
    let value = extra_values[codec_prop_pick(state, extra_values.length())]
    fields.push((name + "-\{k.to_string()}", value))
  }
  @codec.make_record(version, fields, payload)
}

///|
fn codec_prop_scan(
  raw : BytesView,
  limits~ : @codec.ReaderLimits = @codec.ReaderLimits::default(),
) -> Result[Array[@codec.WarcRecord], @codec.CodecError] {
  let out : Array[@codec.WarcRecord] = []
  match @codec.scan_all(raw, limits~, fn(r) { out.push(r) }) {
    Ok(_) => Ok(out)
    Err(e) => Err(e)
  }
}

///|
fn codec_prop_stream(
  raw : BytesView,
  chunk_sz : Int32,
  limits~ : @codec.ReaderLimits = @codec.ReaderLimits::default(),
) -> Result[Array[@codec.WarcRecord], @codec.CodecError] {
  let reader = @codec.WarcReader::new(limits~)
  let out : Array[@codec.WarcRecord] = []
  let mut pos = 0
  while pos < raw.length() {
    let end = if pos + chunk_sz > raw.length() {
      raw.length()
    } else {
      pos + chunk_sz
    }
    reader.feed(raw[pos:end])
    while true {
      match reader.next_record() {
        Ok(Some(r)) => out.push(r)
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
fn codec_prop_stream_random(
  raw : BytesView,
  seed : UInt64,
  limits~ : @codec.ReaderLimits = @codec.ReaderLimits::default(),
) -> Result[Array[@codec.WarcRecord], @codec.CodecError] {
  let reader = @codec.WarcReader::new(limits~)
  let out : Array[@codec.WarcRecord] = []
  let mut pos = 0
  let mut state = seed
  while pos < raw.length() {
    state = codec_prop_next(state)
    if state % 7UL == 0UL {
      reader.feed(b""[:])
    }
    state = codec_prop_next(state)
    let step = 1 + codec_prop_pick(state, 31)
    let end = if pos + step > raw.length() { raw.length() } else { pos + step }
    reader.feed(raw[pos:end])
    while true {
      match reader.next_record() {
        Ok(Some(r)) => out.push(r)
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
fn codec_prop_stream_gz(
  raw : BytesView,
  chunk_sz : Int32,
  limits~ : @codec.ReaderLimits = @codec.ReaderLimits::default(),
) -> Result[Array[@codec.WarcRecord], @codec.CodecError] {
  let reader = @codec.WarcGzReader::new(limits~)
  let out : Array[@codec.WarcRecord] = []
  let mut pos = 0
  while pos < raw.length() {
    let end = if pos + chunk_sz > raw.length() {
      raw.length()
    } else {
      pos + chunk_sz
    }
    reader.feed(raw[pos:end])
    while true {
      match reader.next_record() {
        Ok(Some(r)) => out.push(r)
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
fn codec_prop_scan_gz(
  raw : BytesView,
  limits~ : @codec.ReaderLimits = @codec.ReaderLimits::default(),
) -> Result[Array[@codec.WarcRecord], @codec.CodecError] {
  let out : Array[@codec.WarcRecord] = []
  match @codec.scan_all_gz(raw, limits~, fn(r) { out.push(r) }) {
    Ok(_) => Ok(out)
    Err(e) => Err(e)
  }
}

///|
fn codec_prop_assert_offsets(
  records : Array[@codec.WarcRecord],
  total : Int64,
) -> Unit raise {
  let mut off = 0L
  for rec in records {
    assert_eq(rec.offset, off)
    assert_true(rec.record_length > 0L)
    off = off + rec.record_length
  }
  assert_eq(off, total)
}

///|
test "codec property: random records round-trip across encode_all/parse_all/scan_all and random chunk streaming" {
  for seed in 0..<20 {
    let count = 1 + seed % 4
    let records : Array[@codec.WarcRecord] = []
    for idx in 0..<count {
      records.push(codec_prop_record(seed.to_uint64(), idx))
    }
    let wire = @codec.encode_all(records, auto_digest=false)
    let baseline = match @codec.parse_all(wire) {
      Ok(v) => v
      Err(_) => fail("parse_all failed on encoded random records")
    }
    assert_eq(baseline.length(), count)
    for i in 0..<count {
      assert_eq(baseline[i].header.fields, records[i].header.fields)
      assert_eq(baseline[i].payload, records[i].payload)
    }
    codec_prop_assert_offsets(baseline, wire.length().to_int64())
    match codec_prop_scan(wire) {
      Ok(scanned) => assert_eq(scanned, baseline)
      Err(_) => fail("scan_all disagreed with parse_all")
    }
    for chunk_sz in [1, 2, 7, 64, wire.length()] {
      match codec_prop_stream(wire, chunk_sz) {
        Ok(streamed) => assert_eq(streamed, baseline)
        Err(_) =>
          fail("streaming parse failed at chunk_sz=\{chunk_sz.to_string()}")
      }
    }
    match codec_prop_stream_random(wire, seed.to_uint64() + 77UL) {
      Ok(streamed) => assert_eq(streamed, baseline)
      Err(_) => fail("random-chunk streaming parse failed")
    }
    // auto_digest=true updates Content-Length and block digest while preserving payloads.
    let digested_wire = @codec.encode_all(records, auto_digest=true)
    let digested = match @codec.parse_all(digested_wire) {
      Ok(v) => v
      Err(_) => fail("parse_all failed on auto-digested random records")
    }
    assert_eq(digested.length(), count)
    for i in 0..<count {
      assert_eq(digested[i].payload, records[i].payload)
      assert_eq(
        digested[i].header.content_length(),
        Some(records[i].payload.length().to_int64()),
      )
      assert_eq(
        digested[i].header.block_digest(),
        Some(@digest.format_warc_digest_sha256(records[i].payload)),
      )
    }
    codec_prop_assert_offsets(digested, digested_wire.length().to_int64())
    // Multi-member .warc.gz round-trip across levels and streaming chunk sizes.
    let level = [0, 1, 6, 9][seed % 4]
    let gz_wire = @codec.encode_all_gz(records, auto_digest=false, level~)
    let gz_baseline = match @codec.parse_all_gz(gz_wire) {
      Ok(v) => v
      Err(_) => fail("parse_all_gz failed on encoded random records")
    }
    assert_eq(gz_baseline.length(), count)
    for i in 0..<count {
      assert_eq(gz_baseline[i].header.fields, records[i].header.fields)
      assert_eq(gz_baseline[i].payload, records[i].payload)
    }
    codec_prop_assert_offsets(gz_baseline, gz_wire.length().to_int64())
    match codec_prop_scan_gz(gz_wire) {
      Ok(scanned) => assert_eq(scanned, gz_baseline)
      Err(_) => fail("scan_all_gz disagreed with parse_all_gz")
    }
    for chunk_sz in [1, 3, 17, 64, gz_wire.length()] {
      match codec_prop_stream_gz(gz_wire, chunk_sz) {
        Ok(streamed) => assert_eq(streamed, gz_baseline)
        Err(_) =>
          fail("WarcGzReader failed at chunk_sz=\{chunk_sz.to_string()}")
      }
    }
  }
}

///|
test "codec property: random byte fuzz never panics and parse/scan/stream agree" {
  let prefixes : Array[Bytes] = [
    b"", b"WARC/1.1\r\n", b"WARC/1.0\r\n", b"WARC/1.1\r\nWARC-Type: resource\r\nContent-Length: 0\r\n\r\n\r\n\r\n",
  ]
  for seed in 0..<96 {
    let mut state = (seed.to_uint64() + 5UL) * 0xbf58476d1ce4e5b9UL
    state = codec_prop_next(state)
    let len = codec_prop_pick(state, 128)
    let raw = prefixes[seed % prefixes.length()] +
      codec_prop_bytes(len, state ^ 0x123456789abcdefUL)
    let parsed = @codec.parse_all(raw)
    let scanned = codec_prop_scan(raw)
    let streamed = codec_prop_stream(raw, 1 + seed % 13)
    match parsed {
      Ok(records) => {
        match scanned {
          Ok(s) => assert_eq(s, records)
          Err(_) => fail("scan_all failed where parse_all succeeded")
        }
        match streamed {
          Ok(s) => assert_eq(s, records)
          Err(_) => fail("streaming failed where parse_all succeeded")
        }
        codec_prop_assert_offsets(records, raw.length().to_int64())
        // Re-encoding parsed records with auto_digest=false preserves header fields and payloads.
        let reencoded = @codec.encode_all(records, auto_digest=false)
        match @codec.parse_all(reencoded) {
          Ok(again) => {
            assert_eq(again.length(), records.length())
            for i in 0..<records.length() {
              assert_eq(again[i].header.fields, records[i].header.fields)
              assert_eq(again[i].payload, records[i].payload)
            }
          }
          Err(_) => fail("re-encoded parsed records failed to parse")
        }
      }
      Err(_) => {
        assert_true(scanned is Err(_))
        assert_true(streamed is Err(_))
      }
    }
  }
}

///|
test "codec property: truncation at every byte boundary and single-byte mutations" {
  let records = [
    codec_prop_record(101UL, 0),
    codec_prop_record(102UL, 1),
    codec_prop_record(103UL, 2),
  ]
  let wire = @codec.encode_all(records, auto_digest=false)
  let baseline = @codec.parse_all(wire).unwrap()
  let boundaries : Array[Int32] = [0]
  let mut acc = 0
  for rec in baseline {
    acc = acc + rec.record_length.to_int()
    boundaries.push(acc)
  }
  assert_eq(boundaries[boundaries.length() - 1], wire.length())
  for cut in 0..<=wire.length() {
    let prefix = wire[0:cut]
    let boundary_idx = codec_prop_boundary_index(boundaries, cut)
    let is_boundary = boundary_idx is Some(_)
    match @codec.parse_all(prefix) {
      Ok(recs) => {
        assert_true(is_boundary)
        let expected_count = boundary_idx.unwrap()
        assert_eq(recs.length(), expected_count)
        for i in 0..<recs.length() {
          assert_eq(recs[i].payload, baseline[i].payload)
          assert_eq(recs[i].header.fields, baseline[i].header.fields)
        }
      }
      Err(_) => assert_false(is_boundary)
    }
    if cut % 3 == 0 {
      let streamed = codec_prop_stream(prefix, 1 + cut % 7)
      assert_eq(streamed is Ok(_), is_boundary)
    }
  }
  // Single-byte mutations: parse_all and streaming agree and never panic.
  for i in 0..<wire.length() {
    for
      mutated in [
        codec_prop_set(wire, i, (wire[i].to_int() ^ 0x01).to_byte()),
        codec_prop_set(wire, i, b'\x00'),
        codec_prop_set(wire, i, b'\xff'),
      ] {
      let parsed = @codec.parse_all(mutated)
      let streamed = codec_prop_stream(mutated, 1 + i % 11)
      match parsed {
        Ok(recs) => {
          assert_true(streamed is Ok(_))
          match streamed {
            Ok(s) => assert_eq(s, recs)
            Err(_) => ()
          }
          codec_prop_assert_offsets(recs, mutated.length().to_int64())
        }
        Err(_) => assert_true(streamed is Err(_))
      }
    }
  }
}

///|
fn codec_prop_boundary_index(boundaries : Array[Int32], cut : Int32) -> Int32? {
  for i in 0..<boundaries.length() {
    if boundaries[i] == cut {
      return Some(i)
    }
  }
  None
}

///|
fn codec_prop_set(src : Bytes, idx : Int32, value : Byte) -> Bytes {
  let out = @buffer.Buffer()
  out.write_bytesview(src[0:idx][:])
  out.write_byte(value)
  out.write_bytesview(src[idx + 1:][:])
  out.to_bytes()
}

///|
test "codec property: ReaderLimits exact boundaries and parity across parse_all/scan_all/WarcReader" {
  let payload = codec_prop_bytes(37, 0x7777777777777777UL)
  let rec = @codec.build_resource(
    record_id="<urn:uuid:limits-prop>",
    date="2026-12-24T09:00:00Z",
    target_uri="https://example.org/limits",
    content_type="application/octet-stream",
    payload,
  )
  let wire = @codec.encode_record(rec, auto_digest=false)
  let sep = codec_prop_find_crlfcrlf(wire)
  let header_len = sep
  let payload_len = payload.length()
  for max_header in [header_len - 1, header_len, header_len + 1, 0, -1] {
    for max_payload in [payload_len - 1, payload_len, payload_len + 1, 0, -1] {
      let limits : @codec.ReaderLimits = {
        max_header_bytes: max_header,
        max_payload_bytes: max_payload,
      }
      let expected_ok = (max_header < 0 || header_len <= max_header) &&
        (max_payload < 0 || payload_len <= max_payload)
      let parsed = @codec.parse_all(wire, limits~)
      let scanned = codec_prop_scan(wire, limits~)
      let streamed = codec_prop_stream(wire, 1, limits~)
      assert_eq(parsed is Ok(_), expected_ok)
      assert_eq(scanned is Ok(_), expected_ok)
      assert_eq(streamed is Ok(_), expected_ok)
      if expected_ok {
        let recs = parsed.unwrap()
        assert_eq(recs.length(), 1)
        assert_eq(recs[0].payload, payload)
        assert_eq(scanned.unwrap(), recs)
        assert_eq(streamed.unwrap(), recs)
      } else {
        assert_true(parsed is Err(@codec.LimitExceeded(_)))
        assert_true(scanned is Err(@codec.LimitExceeded(_)))
        assert_true(streamed is Err(@codec.LimitExceeded(_)))
      }
    }
  }
  // Empty header block with max_header_bytes=0 is a HeaderError, not LimitExceeded.
  let empty_hdr = b"\r\n\r\n"
  let zero_lim : @codec.ReaderLimits = {
    max_header_bytes: 0,
    max_payload_bytes: 0,
  }
  assert_true(
    @codec.parse_all(empty_hdr, limits=zero_lim) is Err(@codec.HeaderError(_)),
  )
  // Zero-length payload with max_payload_bytes=0 succeeds.
  let zero_rec = @codec.build_resource(
    record_id="<urn:uuid:zero-lim>",
    date="2026-12-24T09:00:01Z",
    target_uri="https://example.org/zero",
    content_type="application/octet-stream",
    b"",
  )
  let zero_wire = @codec.encode_record(zero_rec, auto_digest=false)
  let zero_payload_lim : @codec.ReaderLimits = {
    max_header_bytes: -1,
    max_payload_bytes: 0,
  }
  assert_eq(
    @codec.parse_all(zero_wire, limits=zero_payload_lim).unwrap().length(),
    1,
  )
  // gz parity: limits that reject the uncompressed record also reject the gz form.
  let gz_wire = @codec.encode_record_gz(rec, auto_digest=false, level=6)
  let tight : @codec.ReaderLimits = {
    max_header_bytes: header_len - 1,
    max_payload_bytes: payload_len,
  }
  assert_true(
    @codec.parse_all_gz(gz_wire, limits=tight) is Err(@codec.LimitExceeded(_)),
  )
  assert_true(
    codec_prop_scan_gz(gz_wire, limits=tight) is Err(@codec.LimitExceeded(_)),
  )
  assert_true(
    codec_prop_stream_gz(gz_wire, 7, limits=tight)
    is Err(@codec.LimitExceeded(_)),
  )
  let unlimited : @codec.ReaderLimits = {
    max_header_bytes: -1,
    max_payload_bytes: -1,
  }
  assert_eq(@codec.parse_all_gz(gz_wire, limits=unlimited).unwrap().length(), 1)
  assert_eq(codec_prop_scan_gz(gz_wire, limits=unlimited).unwrap().length(), 1)
  assert_eq(
    codec_prop_stream_gz(gz_wire, 7, limits=unlimited).unwrap().length(),
    1,
  )
}

///|
fn codec_prop_find_crlfcrlf(raw : Bytes) -> Int32 {
  let mut i = 0
  while i + 3 < raw.length() {
    if raw[i] == b'\r' &&
      raw[i + 1] == b'\n' &&
      raw[i + 2] == b'\r' &&
      raw[i + 3] == b'\n' {
      return i
    }
    i = i + 1
  }
  -1
}

///|
test "codec property: encode_record auto_digest invariants across record types and HTTP payloads" {
  let http_resp_chunked = b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nHello\r\n0\r\n\r\n"
  let http_resp_gzip = b"HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Encoding: gzip\r\n\r\n" +
    @gzip.compress(b"<html><title>Gzip</title></html>", level=6)
  let http_resp_bad = b"NOT-HTTP\r\n\r\nbody"
  let http_req = b"POST /submit HTTP/1.1\r\nHost: example.org\r\nContent-Length: 4\r\n\r\nbody"
  let http_req_bad = b"BAD REQUEST"
  let cases : Array[@codec.WarcRecord] = [
    @codec.build_response(
      record_id="<urn:uuid:ad-resp-chunked>",
      date="2026-12-24T10:00:00Z",
      target_uri="https://example.org/chunked",
      http_resp_chunked,
    ),
    @codec.build_response(
      record_id="<urn:uuid:ad-resp-gzip>",
      date="2026-12-24T10:00:01Z",
      target_uri="https://example.org/gzip",
      http_resp_gzip,
    ),
    @codec.build_response(
      record_id="<urn:uuid:ad-resp-bad>",
      date="2026-12-24T10:00:02Z",
      target_uri="https://example.org/bad",
      http_resp_bad,
    ),
    @codec.build_request(
      record_id="<urn:uuid:ad-req>",
      date="2026-12-24T10:00:03Z",
      target_uri="https://example.org/submit",
      http_req,
    ),
    @codec.build_request(
      record_id="<urn:uuid:ad-req-bad>",
      date="2026-12-24T10:00:04Z",
      target_uri="https://example.org/bad-req",
      http_req_bad,
    ),
    @codec.build_resource(
      record_id="<urn:uuid:ad-res>",
      date="2026-12-24T10:00:05Z",
      target_uri="https://example.org/raw",
      content_type="application/octet-stream",
      b"\x00\x01\x02\xff",
    ),
    @codec.build_conversion(
      record_id="<urn:uuid:ad-conv>",
      date="2026-12-24T10:00:06Z",
      target_uri="https://example.org/conv",
      content_type="text/plain",
      b"converted",
    ),
    @codec.build_revisit(
      record_id="<urn:uuid:ad-rev>",
      date="2026-12-24T10:00:07Z",
      target_uri="https://example.org/rev",
      profile="http://netpreserve.org/warc/1.1/revisit/identical-payload-digest",
      payload_digest="sha256:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA",
      refers_to="<urn:uuid:ad-resp-chunked>",
    ),
    @codec.build_metadata(
      record_id="<urn:uuid:ad-meta>",
      date="2026-12-24T10:00:08Z",
      target_uri="https://example.org/meta",
      b"meta: true\r\n",
    ),
    @codec.build_warcinfo(
      record_id="<urn:uuid:ad-wi>",
      date="2026-12-24T10:00:09Z",
      b"software: moon-warc\r\n",
    ),
  ]
  for rec in cases {
    let wire = @codec.encode_record(rec, auto_digest=true)
    let parsed = @codec.parse_all(wire).unwrap()
    assert_eq(parsed.length(), 1)
    let h = parsed[0].header
    assert_eq(h.content_length(), Some(rec.payload.length().to_int64()))
    assert_eq(
      h.block_digest(),
      Some(@digest.format_warc_digest_sha256(rec.payload)),
    )
    match rec.header.warc_type() {
      Some(@header.Response) =>
        if rec.header
          .content_type()
          .unwrap_or("")
          .has_prefix("application/http") {
          match @http_payload.parse_http_response(rec.payload) {
            Ok(resp) =>
              match @http_payload.extract_entity_body(resp) {
                Ok(entity) =>
                  assert_eq(
                    h.payload_digest(),
                    Some(@digest.format_warc_digest_sha256(entity)),
                  )
                Err(_) => assert_eq(h.payload_digest(), None)
              }
            Err(_) => assert_eq(h.payload_digest(), None)
          }
        } else {
          assert_eq(h.payload_digest(), None)
        }
      Some(@header.Request) => assert_eq(h.payload_digest(), None)
      Some(@header.Resource) | Some(@header.Conversion) =>
        assert_eq(h.payload_digest(), None)
      Some(@header.Revisit) =>
        assert_eq(
          h.payload_digest(),
          Some("sha256:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"),
        )
      _ => assert_eq(h.payload_digest(), None)
    }
  }
  // Existing WARC-Payload-Digest is recomputed for Resource/Conversion and HTTP Request/Response.
  let res_with_digest = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "resource"),
      ("WARC-Record-ID", "<urn:uuid:ad-res-digest>"),
      ("WARC-Date", "2026-12-24T10:01:00Z"),
      ("WARC-Target-URI", "https://example.org/res-digest"),
      ("Content-Type", "application/octet-stream"),
      ("WARC-Payload-Digest", "sha256:OLD"),
      ("Content-Length", "3"),
    ],
    b"abc",
  )
  let res_wire = @codec.encode_record(res_with_digest, auto_digest=true)
  let res_h = @codec.parse_all(res_wire).unwrap()[0].header
  assert_eq(
    res_h.payload_digest(),
    Some(@digest.format_warc_digest_sha256(b"abc")),
  )
  let req_with_digest = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "request"),
      ("WARC-Record-ID", "<urn:uuid:ad-req-digest>"),
      ("WARC-Date", "2026-12-24T10:01:01Z"),
      ("WARC-Target-URI", "https://example.org/req-digest"),
      ("Content-Type", "application/http; msgtype=request"),
      ("WARC-Payload-Digest", "sha256:OLD"),
      ("Content-Length", http_req.length().to_string()),
    ],
    http_req,
  )
  let req_h = @codec.parse_all(
      @codec.encode_record(req_with_digest, auto_digest=true),
    ).unwrap()[0].header
  assert_eq(
    req_h.payload_digest(),
    Some(@digest.format_warc_digest_sha256(b"body")),
  )
  // auto_digest=false preserves an exact single Content-Length, otherwise collapses duplicates.
  let exact = @codec.make_record(
    @header.Warc1_1,
    [("WARC-Type", "resource"), ("Content-Length", "3"), ("X-Keep", "yes")],
    b"abc",
  )
  let exact_wire = @codec.encode_record(exact, auto_digest=false)
  let exact_h = @codec.parse_all(exact_wire).unwrap()[0].header
  assert_eq(exact_h.get_all("Content-Length"), ["3"])
  assert_eq(exact_h.get("X-Keep"), Some("yes"))
  let dup = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "resource"),
      ("Content-Length", "3"),
      ("content-length", "99"),
    ],
    b"abc",
  )
  let dup_h = @codec.parse_all(@codec.encode_record(dup, auto_digest=false)).unwrap()[0].header
  assert_eq(dup_h.get_all("Content-Length"), ["3"])
  let wrong = @codec.make_record(
    @header.Warc1_1,
    [("WARC-Type", "resource"), ("Content-Length", "99")],
    b"abc",
  )
  let wrong_h = @codec.parse_all(@codec.encode_record(wrong, auto_digest=false)).unwrap()[0].header
  assert_eq(wrong_h.get_all("Content-Length"), ["3"])
  // encode_all equals concatenated encode_record; encode_all_gz equals concatenated encode_record_gz.
  let all_wire = @codec.encode_all(cases, auto_digest=false)
  let mut concat = b""
  for rec in cases {
    concat = concat + @codec.encode_record(rec, auto_digest=false)
  }
  assert_eq(all_wire, concat)
  let all_gz = @codec.encode_all_gz(cases, auto_digest=false, level=6)
  let mut concat_gz = b""
  for rec in cases {
    concat_gz = concat_gz +
      @codec.encode_record_gz(rec, auto_digest=false, level=6)
  }
  assert_eq(all_gz, concat_gz)
  assert_eq(@codec.parse_all_gz(all_gz).unwrap().length(), cases.length())
}

///|
test "codec property: WarcReader reset/reuse, sticky errors, and non-sticky EOF recovery" {
  let r1 = @codec.build_resource(
    record_id="<urn:uuid:reset-1>",
    date="2026-12-24T11:00:00Z",
    target_uri="https://example.org/reset/1",
    content_type="application/octet-stream",
    b"first-record",
  )
  let r2 = @codec.build_resource(
    record_id="<urn:uuid:reset-2>",
    date="2026-12-24T11:00:01Z",
    target_uri="https://example.org/reset/2",
    content_type="application/octet-stream",
    b"second-record",
  )
  let wire1 = @codec.encode_record(r1, auto_digest=false)
  let wire2 = @codec.encode_record(r2, auto_digest=false)
  let reader = @codec.WarcReader::new()
  reader.feed(wire1[:])
  let got1 = reader.next_record().unwrap().unwrap()
  assert_eq(got1.payload, b"first-record")
  assert_eq(got1.offset, 0L)
  assert_eq(reader.next_record(), Ok(None))
  assert_eq(reader.finish(), Ok(()))
  assert_eq(reader.bytes_consumed(), wire1.length().to_int64())
  reader.reset(base_offset=1000L)
  assert_eq(reader.bytes_consumed(), 1000L)
  reader.feed(wire2[:])
  let got2 = reader.next_record().unwrap().unwrap()
  assert_eq(got2.payload, b"second-record")
  assert_eq(got2.offset, 1000L)
  assert_eq(reader.finish(), Ok(()))
  assert_eq(reader.bytes_consumed(), 1000L + wire2.length().to_int64())
  reader.set_bytes_consumed(-5L)
  assert_eq(reader.bytes_consumed(), 1000L + wire2.length().to_int64())
  reader.set_bytes_consumed(2000L)
  assert_eq(reader.bytes_consumed(), 2000L)

  // Sticky HeaderError: further feeds are ignored and reset recovers.
  let bad = b"WARC/1.1\r\nBadHeaderLine\r\n\r\n\r\n\r\n"
  reader.reset()
  reader.feed(bad[:])
  let err1 = match reader.next_record() {
    Err(e) => e
    _ => fail("expected sticky HeaderError")
  }
  assert_true(err1 is @codec.HeaderError(_))
  reader.feed(wire1[:])
  assert_eq(reader.next_record(), Err(err1))
  assert_eq(reader.finish(), Err(err1))
  reader.reset()
  reader.feed(wire1[:])
  assert_eq(reader.next_record().unwrap().unwrap().payload, b"first-record")
  assert_eq(reader.finish(), Ok(()))

  // Truncated payload: finish reports UnexpectedEof without latching; feeding the rest recovers.
  reader.reset()
  let cut = wire1.length() - 5
  reader.feed(wire1[0:cut])
  assert_eq(reader.next_record(), Ok(None))
  assert_true(reader.finish() is Err(@codec.UnexpectedEof(_)))
  reader.feed(wire1[cut:wire1.length()])
  let recovered = reader.next_record().unwrap().unwrap()
  assert_eq(recovered.payload, b"first-record")
  assert_eq(reader.finish(), Ok(()))
  // Invalid trailing separator latches InvalidTrailingSeparator; reset recovers.
  let bad_sep = wire1[0:wire1.length() - 1].to_owned() + b"X"
  reader.reset()
  reader.feed(bad_sep[:])
  assert_true(reader.next_record() is Err(@codec.InvalidTrailingSeparator(_)))
  reader.feed(wire1[:])
  assert_true(reader.next_record() is Err(@codec.InvalidTrailingSeparator(_)))
  reader.reset()
  reader.feed(wire1[:])
  assert_eq(reader.next_record().unwrap().unwrap().payload, b"first-record")
  assert_eq(reader.finish(), Ok(()))
}

///|
test "codec property: scan_all_gz/WarcGzReader parity, empty members, and gzip error mapping" {
  let r1 = @codec.build_resource(
    record_id="<urn:uuid:gz-parity-1>",
    date="2026-12-24T12:00:00Z",
    target_uri="https://example.org/gz/1",
    content_type="application/octet-stream",
    codec_prop_bytes(300, 0x1111111111111111UL),
  )
  let r2 = @codec.build_resource(
    record_id="<urn:uuid:gz-parity-2>",
    date="2026-12-24T12:00:01Z",
    target_uri="https://example.org/gz/2",
    content_type="application/octet-stream",
    codec_prop_bytes(17, 0x2222222222222222UL),
  )
  let r3 = @codec.build_resource(
    record_id="<urn:uuid:gz-parity-3>",
    date="2026-12-24T12:00:02Z",
    target_uri="https://example.org/gz/3",
    content_type="application/octet-stream",
    b"",
  )
  let m1 = @codec.encode_record_gz(r1, auto_digest=false, level=6)
  let m2 = @codec.encode_record_gz(r2, auto_digest=false, level=1)
  let m3 = @codec.encode_record_gz(r3, auto_digest=false, level=0)
  // Empty gzip member between valid members is skipped cleanly.
  let empty_member = @gzip.compress(b"", level=6)
  let multi = m1 + empty_member + m2 + m3
  let baseline = @codec.parse_all_gz(multi).unwrap()
  assert_eq(baseline.length(), 3)
  assert_eq(baseline[0].payload, r1.payload)
  assert_eq(baseline[1].payload, r2.payload)
  assert_eq(baseline[2].payload, b"")
  assert_eq(baseline[0].offset, 0L)
  assert_eq(baseline[0].record_length, m1.length().to_int64())
  assert_eq(
    baseline[1].offset,
    (m1.length() + empty_member.length()).to_int64(),
  )
  assert_eq(baseline[1].record_length, m2.length().to_int64())
  assert_eq(
    baseline[2].offset,
    (m1.length() + empty_member.length() + m2.length()).to_int64(),
  )
  assert_eq(baseline[2].record_length, m3.length().to_int64())
  match codec_prop_scan_gz(multi) {
    Ok(scanned) => assert_eq(scanned, baseline)
    Err(_) => fail("scan_all_gz disagreed with parse_all_gz")
  }
  for chunk_sz in [1, 2, 5, 19, 64, multi.length()] {
    match codec_prop_stream_gz(multi, chunk_sz) {
      Ok(streamed) => assert_eq(streamed, baseline)
      Err(_) => fail("WarcGzReader failed at chunk_sz=\{chunk_sz.to_string()}")
    }
  }
  // One gzip member containing two WARC records: both records share member offset/length.
  let two_in_one = @gzip.compress(
    @codec.encode_all([r1, r2], auto_digest=false),
    level=6,
  )
  let two_baseline = @codec.parse_all_gz(two_in_one).unwrap()
  assert_eq(two_baseline.length(), 2)
  assert_eq(two_baseline[0].offset, 0L)
  assert_eq(two_baseline[0].record_length, two_in_one.length().to_int64())
  assert_eq(two_baseline[1].offset, 0L)
  assert_eq(two_baseline[1].record_length, two_in_one.length().to_int64())
  assert_eq(codec_prop_scan_gz(two_in_one).unwrap(), two_baseline)
  assert_eq(codec_prop_stream_gz(two_in_one, 3).unwrap(), two_baseline)

  // Error mapping parity across parse_all_gz, scan_all_gz, and WarcGzReader.
  let flip = fn(src : Bytes, idx : Int32) {
    codec_prop_set(src, idx, (src[idx].to_int() ^ 0x01).to_byte())
  }
  let bad_crc = flip(m1, m1.length() - 8)
  let bad_isize = flip(m1, m1.length() - 4)
  let bad_magic = flip(m1, 0)
  let truncated = m1[0:m1.length() - 3].to_owned()
  let trailing = m1 + b"GARBAGE-GARBAGE"
  let short_trailing = m1 + b"GARBAGE"
  let cases : Array[(Bytes, String)] = [
    (bad_crc, "ChecksumMismatch"),
    (bad_isize, "SizeMismatch"),
    (bad_magic, "InvalidHeader"),
    (truncated, "UnexpectedEof"),
    (trailing, "InvalidHeader"),
    (short_trailing, "UnexpectedEof"),
  ]
  for pair in cases {
    let (raw, label) = pair
    let p = @codec.parse_all_gz(raw)
    let s = codec_prop_scan_gz(raw)
    let w = codec_prop_stream_gz(raw, 3)
    assert_true(p is Err(_))
    assert_true(s is Err(_))
    assert_true(w is Err(_))
    match p {
      Err(@codec.GzipError(e)) =>
        match label {
          "ChecksumMismatch" => assert_true(e is @gzip.ChecksumMismatch(_))
          "SizeMismatch" => assert_true(e is @gzip.SizeMismatch(_))
          "InvalidHeader" => assert_true(e is @gzip.InvalidHeader(_))
          "UnexpectedEof" => assert_true(e is @gzip.UnexpectedEof(_))
          _ => fail("unexpected label")
        }
      _ => fail("expected GzipError for \{label}")
    }
  }
  // Corrupt member after a valid member: no partial records leak from the corrupt member.
  let corrupt_second = m1 + flip(m2, m2.length() - 8)
  assert_true(@codec.parse_all_gz(corrupt_second) is Err(@codec.GzipError(_)))
  assert_true(codec_prop_scan_gz(corrupt_second) is Err(@codec.GzipError(_)))
  assert_true(
    codec_prop_stream_gz(corrupt_second, 1) is Err(@codec.GzipError(_)),
  )
  // Sticky error on WarcGzReader: further feeds are ignored and finish returns the same error.
  let gz_reader = @codec.WarcGzReader::new()
  gz_reader.feed(bad_crc[:])
  let gz_err = match gz_reader.next_record() {
    Err(e) => e
    _ => fail("expected sticky GzipError")
  }
  assert_true(gz_err is @codec.GzipError(_))
  gz_reader.feed(m1[:])
  assert_eq(gz_reader.next_record(), Err(gz_err))
  assert_eq(gz_reader.finish(), Err(gz_err))
}

///|
test "codec property: sanitized header names drive auto_digest and getter parity" {
  let h = @header.WarcHeader::new(@header.Warc1_1, [
    ("WARC-Type()", "response"),
    ("Content-Length()", "5"),
  ])
  assert_eq(h.get("WARC-Type"), Some("response"))
  assert_eq(h.get_all("Content-Length"), ["5"])
  assert_eq(h.get("WARC-Type()"), None)
  assert_eq(h.get_all("Content-Length()"), [])

  // Segmented resource preserves an existing payload digest.
  let seg = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "resource"),
      ("WARC-Record-ID", "<urn:uuid:codec-prop-seg>"),
      ("WARC-Date", "2026-12-04T00:00:00Z"),
      ("WARC-Segment-Number()", "1"),
      ("WARC-Payload-Digest", "sha256:OLD"),
      ("Content-Length", "8"),
    ],
    b"part-one",
  )
  let seg_wire = @codec.encode_record(seg, auto_digest=true)
  let seg_parsed = @codec.parse_all(seg_wire).unwrap()[0]
  assert_eq(seg_parsed.header.get("WARC-Segment-Number"), Some("1"))
  assert_eq(seg_parsed.header.get("WARC-Payload-Digest"), Some("sha256:OLD"))

  // Truncated response preserves an existing payload digest.
  let trunc = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "response"),
      ("WARC-Record-ID", "<urn:uuid:codec-prop-trunc>"),
      ("WARC-Date", "2026-12-04T00:00:00Z"),
      ("WARC-Truncated()", "length"),
      ("WARC-Payload-Digest", "sha256:OLD"),
      ("Content-Length", "0"),
    ],
    b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\n\r\nhello",
  )
  let trunc_wire = @codec.encode_record(trunc, auto_digest=true)
  let trunc_parsed = @codec.parse_all(trunc_wire).unwrap()[0]
  assert_eq(trunc_parsed.header.get("WARC-Truncated"), Some("length"))
  assert_eq(trunc_parsed.header.get("WARC-Payload-Digest"), Some("sha256:OLD"))

  // Stale digest on a resource is recomputed despite the invalid raw field name.
  let stale = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "resource"),
      ("WARC-Record-ID", "<urn:uuid:codec-prop-stale>"),
      ("WARC-Date", "2026-12-04T00:00:00Z"),
      ("WARC-Payload-Digest()", "sha256:STALE"),
      ("Content-Length", "3"),
    ],
    b"abc",
  )
  let stale_wire = @codec.encode_record(stale, auto_digest=true)
  let stale_parsed = @codec.parse_all(stale_wire).unwrap()[0]
  assert_eq(
    stale_parsed.header.get("WARC-Payload-Digest"),
    Some(@digest.format_warc_digest_sha256(b"abc")),
  )

  // Content-Type() is honored: non-HTTP response updates existing payload digest.
  let ct = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "response"),
      ("WARC-Record-ID", "<urn:uuid:codec-prop-ct>"),
      ("WARC-Date", "2026-12-04T00:00:00Z"),
      ("Content-Type()", "text/plain"),
      ("WARC-Payload-Digest", "sha256:OLD"),
      ("Content-Length", "5"),
    ],
    b"hello",
  )
  let ct_wire = @codec.encode_record(ct, auto_digest=true)
  let ct_parsed = @codec.parse_all(ct_wire).unwrap()[0]
  assert_eq(ct_parsed.header.get("Content-Type"), Some("text/plain"))
  assert_eq(
    ct_parsed.header.get("WARC-Payload-Digest"),
    Some(@digest.format_warc_digest_sha256(b"hello")),
  )

  // WARC-Type() is honored: HTTP response gets a payload digest.
  let wt = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type()", "response"),
      ("WARC-Record-ID", "<urn:uuid:codec-prop-wt>"),
      ("WARC-Date", "2026-12-04T00:00:00Z"),
      ("Content-Length", "0"),
    ],
    b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\n\r\nbody",
  )
  let wt_wire = @codec.encode_record(wt, auto_digest=true)
  let wt_parsed = @codec.parse_all(wt_wire).unwrap()[0]
  assert_eq(wt_parsed.header.warc_type(), Some(@header.Response))
  assert_eq(
    wt_parsed.header.get("WARC-Payload-Digest"),
    Some(@digest.format_warc_digest_sha256(b"body")),
  )

  // Duplicate Content-Length with one invalid raw name is detected and collapsed.
  let dup_cl = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "resource"),
      ("WARC-Record-ID", "<urn:uuid:codec-prop-dup-cl>"),
      ("WARC-Date", "2026-12-04T00:00:00Z"),
      ("Content-Length", "5"),
      ("Content-Length()", "6"),
    ],
    b"hello",
  )
  assert_true(
    dup_cl.header.parse_content_length() is Err(@header.InvalidContentLength(_)),
  )
  let dup_wire = @codec.encode_record(dup_cl, auto_digest=true)
  let dup_parsed = @codec.parse_all(dup_wire).unwrap()[0]
  assert_eq(dup_parsed.header.get_all("Content-Length"), ["5"])
}

///|
test "codec property: scan_all_gz stages records per gzip member on inner errors" {
  let r1 = @codec.build_resource(
    record_id="<urn:uuid:codec-prop-stage-1>",
    date="2026-12-04T00:00:00Z",
    target_uri="https://example.org/stage/1",
    content_type="text/plain",
    b"ok",
  )
  let valid_wire = @codec.encode_record(r1, auto_digest=false)
  let bad_second = b"WARC/1.1\r\nBadHeaderLine\r\n\r\n\r\n\r\n"
  let gz_member = @gzip.compress(valid_wire + bad_second, level=6)
  let scanned : Array[@codec.WarcRecord] = []
  let res = @codec.scan_all_gz(gz_member[:], fn(r) { scanned.push(r) })
  assert_true(res is Err(@codec.HeaderError(_)))
  assert_eq(scanned.length(), 0)
  let reader = @codec.WarcGzReader::new()
  reader.feed(gz_member[:])
  assert_true(reader.next_record() is Err(@codec.HeaderError(_)))
  assert_true(@codec.parse_all_gz(gz_member[:]) is Err(@codec.HeaderError(_)))

  // Truncated payload in the second record of the same member is also atomic.
  let trunc_second = @codec.encode_record(r1, auto_digest=false) +
    b"WARC/1.1\r\nWARC-Type: resource\r\nContent-Length: 10\r\n\r\nshort"
  let member2 = @gzip.compress(trunc_second, level=6)
  let scanned2 : Array[@codec.WarcRecord] = []
  assert_true(
    @codec.scan_all_gz(member2[:], fn(r) { scanned2.push(r) })
    is Err(@codec.UnexpectedEof(_)),
  )
  assert_eq(scanned2.length(), 0)
}

///|
test "codec property: WarcGzReader finish drains pending input and maps limits" {
  let lim : @codec.ReaderLimits = {
    max_header_bytes: 64,
    max_payload_bytes: 128,
  }
  let huge_fname = b"\x1f\x8b\x08\x08\x00\x00\x00\x00\x00\xff" +
    Bytes::make(6000, b'a')
  let r = @codec.WarcGzReader::new(limits=lim)
  r.feed(huge_fname[:])
  assert_true(r.finish() is Err(@codec.LimitExceeded(_)))
  assert_true(
    @codec.parse_all_gz(huge_fname[:], limits=lim)
    is Err(@codec.LimitExceeded(_)),
  )

  let rec = @codec.build_resource(
    record_id="<urn:uuid:codec-prop-finish>",
    date="2026-12-04T00:00:00Z",
    target_uri="https://example.org/finish",
    content_type="text/plain",
    b"finish-body",
  )
  let gz = @codec.encode_record_gz(rec, auto_digest=false, level=6)
  let r2 = @codec.WarcGzReader::new()
  r2.feed(gz[:])
  assert_true(r2.finish() is Err(@codec.UnexpectedEof(_)))
  let r3 = @codec.WarcGzReader::new()
  r3.feed(gz[0:gz.length() - 3])
  assert_true(r3.finish() is Err(@codec.GzipError(_)))
  let r4 = @codec.WarcGzReader::new()
  r4.feed(b"NOT-A-GZIP-MEMBER")
  assert_true(r4.finish() is Err(@codec.GzipError(_)))
}

///|
test "codec property: WarcReader finish validates newly fed payload and separator" {
  let rec = @codec.build_resource(
    record_id="<urn:uuid:codec-prop-warc-finish>",
    date="2026-12-04T00:00:00Z",
    target_uri="https://example.org/warc-finish",
    content_type="text/plain",
    b"abcdef",
  )
  let wire = @codec.encode_record(rec, auto_digest=false)
  let n = wire.length()

  // Complete payload + separator fed after entering ReadPayload: unconsumed record.
  let r1 = @codec.WarcReader::new()
  r1.feed(wire[0:n - 5])
  assert_eq(r1.next_record(), Ok(None))
  r1.feed(wire[n - 5:n])
  match r1.finish() {
    Err(@codec.UnexpectedEof(msg)) => assert_true(msg.contains("unconsumed"))
    other =>
      fail(
        "expected UnexpectedEof unconsumed, got \{Debug::to_repr(other).to_string()}",
      )
  }
  assert_true(r1.next_record() is Ok(Some(_)))

  // Invalid separator fed after entering ReadPayload: InvalidTrailingSeparator.
  let bad_sep = wire[0:n - 4].to_owned() + b"XXXX"
  let r2 = @codec.WarcReader::new()
  r2.feed(bad_sep[0:n - 5])
  assert_eq(r2.next_record(), Ok(None))
  r2.feed(bad_sep[n - 5:n])
  assert_true(r2.finish() is Err(@codec.InvalidTrailingSeparator(_)))

  // Complete separator fed after entering ReadTrailingCrlf: unconsumed record.
  let r3 = @codec.WarcReader::new()
  r3.feed(wire[0:n - 2])
  assert_eq(r3.next_record(), Ok(None))
  r3.feed(wire[n - 2:n])
  match r3.finish() {
    Err(@codec.UnexpectedEof(msg)) => assert_true(msg.contains("unconsumed"))
    other =>
      fail(
        "expected UnexpectedEof unconsumed, got \{Debug::to_repr(other).to_string()}",
      )
  }
  assert_true(r3.next_record() is Ok(Some(_)))

  // Invalid separator fed after entering ReadTrailingCrlf: InvalidTrailingSeparator.
  let r4 = @codec.WarcReader::new()
  r4.feed(wire[0:n - 4])
  assert_eq(r4.next_record(), Ok(None))
  r4.feed(b"XXXX")
  assert_true(r4.finish() is Err(@codec.InvalidTrailingSeparator(_)))
}
