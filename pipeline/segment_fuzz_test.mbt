///|
fn seg_fuzz_next(state : UInt64) -> UInt64 {
  state * 6364136223846793005UL + 1442695040888963407UL
}

///|
fn seg_fuzz_pick(st : Array[UInt64], n : Int32) -> Int32 {
  if n <= 0 {
    0
  } else {
    st[0] = seg_fuzz_next(st[0])
    ((st[0] >> 33) & 0x7fffffffUL).to_int() % n
  }
}

///|
fn seg_fuzz_bytes(st : Array[UInt64], max_len : Int32) -> Bytes {
  let len = seg_fuzz_pick(st, max_len + 1)
  Bytes::makei(len, fn(_i) {
    st[0] = seg_fuzz_next(st[0])
    ((st[0] >> 33) & 0xffUL).to_int().to_byte()
  })
}

///|
fn seg_fuzz_exact_bytes(st : Array[UInt64], len : Int32) -> Bytes {
  Bytes::makei(len, fn(_i) {
    st[0] = seg_fuzz_next(st[0])
    ((st[0] >> 33) & 0xffUL).to_int().to_byte()
  })
}

///|
fn seg_fuzz_digest(algo : Int32, data : Bytes) -> String {
  match algo % 5 {
    0 => @digest.format_warc_digest_md5(data)
    1 => @digest.format_warc_digest_sha1(data)
    2 => @digest.format_warc_digest_sha256(data)
    3 => @digest.format_warc_digest_sha384(data)
    _ => @digest.format_warc_digest_sha512(data)
  }
}

///|
fn seg_fuzz_chunked(chunks : Array[Bytes]) -> Bytes {
  let buf = @buffer.Buffer()
  for c in chunks {
    buf.write_bytesview(@utf8.encode(c.length().to_string(radix=16))[:])
    buf.write_bytesview(b"\r\n")
    buf.write_bytesview(c[:])
    buf.write_bytesview(b"\r\n")
  }
  buf.write_bytesview(b"0\r\n\r\n")
  buf.to_bytes()
}

///|
fn seg_fuzz_concat(chunks : Array[Bytes]) -> Bytes {
  let buf = @buffer.Buffer()
  for c in chunks {
    buf.write_bytesview(c[:])
  }
  buf.to_bytes()
}

///|
fn seg_fuzz_is_bodiless_status(status : Int32) -> Bool {
  (status >= 100 && status < 200) || status == 204 || status == 304
}

///|
fn seg_fuzz_make_record(
  st : Array[UInt64],
  idx : Int32,
) -> (@codec.WarcRecord, String?) {
  let kind = seg_fuzz_pick(st, 10)
  let version = if seg_fuzz_pick(st, 2) == 0 {
    @header.Warc1_0
  } else {
    @header.Warc1_1
  }
  let id = "<urn:uuid:seg-fuzz-" + idx.to_string() + ">"
  let date = "2026-12-24T00:00:00Z"
  let uri = "https://example.org/fuzz/" + idx.to_string()
  let algo = seg_fuzz_pick(st, 5)
  let include_pd = seg_fuzz_pick(st, 2) == 0
  let truncated = seg_fuzz_pick(st, 6) == 0
  let fields : Array[(String, String)] = []
  let mut payload = b""
  let mut expected_pd : String? = None
  match kind {
    0 => {
      payload = seg_fuzz_bytes(st, 80)
      fields.push(("WARC-Type", "resource"))
      fields.push(("WARC-Record-ID", id))
      fields.push(("WARC-Date", date))
      fields.push(("WARC-Target-URI", uri))
      fields.push(("Content-Type", "text/plain"))
      if include_pd {
        let pd = seg_fuzz_digest(algo, payload)
        fields.push(("WARC-Payload-Digest", pd))
        expected_pd = Some(pd)
      } else if !truncated {
        expected_pd = Some(@digest.format_warc_digest_sha256(payload))
      }
    }
    1 => {
      let status = [200, 201, 204, 304, 404, 500][seg_fuzz_pick(st, 6)]
      let body = if seg_fuzz_is_bodiless_status(status) {
        b""
      } else {
        seg_fuzz_bytes(st, 60)
      }
      let reason = match status {
        200 => "OK"
        201 => "Created"
        204 => "No Content"
        304 => "Not Modified"
        404 => "Not Found"
        _ => "Internal Server Error"
      }
      let raw = @utf8.encode(
          "HTTP/1.1 " +
          status.to_string() +
          " " +
          reason +
          "\r\nContent-Type: text/plain\r\nContent-Length: " +
          body.length().to_string() +
          "\r\n\r\n",
        ) +
        body
      payload = raw
      fields.push(("WARC-Type", "response"))
      fields.push(("WARC-Record-ID", id))
      fields.push(("WARC-Date", date))
      fields.push(("WARC-Target-URI", uri))
      fields.push(("Content-Type", "application/http; msgtype=response"))
      if include_pd {
        let pd = seg_fuzz_digest(algo, body)
        fields.push(("WARC-Payload-Digest", pd))
        expected_pd = Some(pd)
      } else if !truncated {
        expected_pd = Some(@digest.format_warc_digest_sha256(body))
      }
    }
    2 => {
      let status = [200, 201, 204, 304, 404, 500][seg_fuzz_pick(st, 6)]
      let chunk_count = seg_fuzz_pick(st, 5)
      let chunks : Array[Bytes] = []
      for _ in 0..<chunk_count {
        let len = seg_fuzz_pick(st, 20) + 1
        chunks.push(seg_fuzz_exact_bytes(st, len))
      }
      let entity = if seg_fuzz_is_bodiless_status(status) {
        b""
      } else {
        seg_fuzz_concat(chunks)
      }
      let raw = @utf8.encode(
          "HTTP/1.1 " +
          status.to_string() +
          " Status\r\nTransfer-Encoding: chunked\r\n\r\n",
        ) +
        seg_fuzz_chunked(chunks)
      payload = raw
      fields.push(("WARC-Type", "response"))
      fields.push(("WARC-Record-ID", id))
      fields.push(("WARC-Date", date))
      fields.push(("WARC-Target-URI", uri))
      fields.push(("Content-Type", "application/http; msgtype=response"))
      if include_pd {
        let pd = seg_fuzz_digest(algo, entity)
        fields.push(("WARC-Payload-Digest", pd))
        expected_pd = Some(pd)
      } else if !truncated {
        expected_pd = Some(@digest.format_warc_digest_sha256(entity))
      }
    }
    3 => {
      let verb = ["GET", "POST", "PUT", "DELETE", "HEAD", "CONNECT"][seg_fuzz_pick(
          st, 6,
        )]
      let chunked = seg_fuzz_pick(st, 2) == 0
      let body = if verb == "HEAD" || verb == "CONNECT" {
        b""
      } else {
        seg_fuzz_bytes(st, 40)
      }
      let raw = if chunked {
        @utf8.encode(
          verb +
          " /fuzz HTTP/1.1\r\nHost: example.org\r\nTransfer-Encoding: chunked\r\n\r\n",
        ) +
        seg_fuzz_chunked(if body.is_empty() { [] } else { [body] })
      } else {
        @utf8.encode(
          verb +
          " /fuzz HTTP/1.1\r\nHost: example.org\r\nContent-Length: " +
          body.length().to_string() +
          "\r\n\r\n",
        ) +
        body
      }
      payload = raw
      fields.push(("WARC-Type", "request"))
      fields.push(("WARC-Record-ID", id))
      fields.push(("WARC-Date", date))
      fields.push(("WARC-Target-URI", uri))
      fields.push(("Content-Type", "application/http; msgtype=request"))
      if include_pd {
        let pd = seg_fuzz_digest(algo, body)
        fields.push(("WARC-Payload-Digest", pd))
        expected_pd = Some(pd)
      } else if !truncated {
        expected_pd = Some(@digest.format_warc_digest_sha256(body))
      }
    }
    4 => {
      payload = b"HTTP/1.1 304 Not Modified\r\nETag: \"fuzz\"\r\n\r\n"
      fields.push(("WARC-Type", "revisit"))
      fields.push(("WARC-Record-ID", id))
      fields.push(("WARC-Date", date))
      fields.push(("WARC-Target-URI", uri))
      fields.push(
        (
          "WARC-Profile", "http://netpreserve.org/warc/1.1/revisit/server-not-modified",
        ),
      )
      fields.push(("Content-Type", "application/http; msgtype=response"))
      if include_pd {
        let pd = seg_fuzz_digest(algo, payload)
        fields.push(("WARC-Payload-Digest", pd))
        expected_pd = Some(pd)
      }
    }
    5 => {
      payload = seg_fuzz_bytes(st, 80)
      fields.push(("WARC-Type", "warcinfo"))
      fields.push(("WARC-Record-ID", id))
      fields.push(("WARC-Date", date))
      fields.push(("Content-Type", "application/warc-fields"))
      if include_pd {
        let pd = seg_fuzz_digest(algo, payload)
        fields.push(("WARC-Payload-Digest", pd))
        expected_pd = Some(pd)
      }
    }
    6 => {
      payload = seg_fuzz_bytes(st, 80)
      fields.push(("WARC-Type", "metadata"))
      fields.push(("WARC-Record-ID", id))
      fields.push(("WARC-Date", date))
      fields.push(("WARC-Target-URI", uri))
      fields.push(("Content-Type", "application/json"))
      if include_pd {
        let pd = seg_fuzz_digest(algo, payload)
        fields.push(("WARC-Payload-Digest", pd))
        expected_pd = Some(pd)
      }
    }
    7 => {
      payload = seg_fuzz_bytes(st, 80)
      fields.push(("WARC-Type", "conversion"))
      fields.push(("WARC-Record-ID", id))
      fields.push(("WARC-Date", date))
      fields.push(("WARC-Target-URI", uri))
      fields.push(("Content-Type", "text/plain"))
      if include_pd {
        let pd = seg_fuzz_digest(algo, payload)
        fields.push(("WARC-Payload-Digest", pd))
        expected_pd = Some(pd)
      } else if !truncated {
        expected_pd = Some(@digest.format_warc_digest_sha256(payload))
      }
    }
    8 => {
      payload = seg_fuzz_bytes(st, 80)
      fields.push(("WARC-Type", "response"))
      fields.push(("WARC-Record-ID", id))
      fields.push(("WARC-Date", date))
      fields.push(("WARC-Target-URI", uri))
      fields.push(("Content-Type", "application/octet-stream"))
      if include_pd {
        let pd = seg_fuzz_digest(algo, payload)
        fields.push(("WARC-Payload-Digest", pd))
        expected_pd = Some(pd)
      } else if !truncated {
        expected_pd = Some(@digest.format_warc_digest_sha256(payload))
      }
    }
    _ => {
      let status = if seg_fuzz_pick(st, 2) == 0 { 200 } else { 404 }
      payload = @utf8.encode(
        "HTTP/1.1 " +
        status.to_string() +
        " Status\r\nTransfer-Encoding: chunked\r\n\r\n",
      )
      fields.push(("WARC-Type", "response"))
      fields.push(("WARC-Record-ID", id))
      fields.push(("WARC-Date", date))
      fields.push(("WARC-Target-URI", uri))
      fields.push(("Content-Type", "application/http; msgtype=response"))
    }
  }
  if truncated {
    fields.push(("WARC-Truncated", "length"))
  }
  fields.push(("Content-Length", payload.length().to_string()))
  (@codec.make_record(version, fields, payload), expected_pd)
}

///|
fn seg_fuzz_assert_reassembled(
  rebuilt : @codec.WarcRecord,
  original : @codec.WarcRecord,
  expected_pd : String?,
  expected_bd : String?,
) -> Unit raise {
  assert_eq(rebuilt.payload, original.payload)
  assert_eq(rebuilt.header.warc_type(), original.header.warc_type())
  assert_eq(rebuilt.header.record_id(), original.header.record_id())
  assert_eq(rebuilt.header.warc_date(), original.header.warc_date())
  assert_eq(rebuilt.header.target_uri(), original.header.target_uri())
  assert_eq(rebuilt.header.version, original.header.version)
  assert_eq(
    rebuilt.header.content_length(),
    Some(original.payload.length().to_int64()),
  )
  assert_eq(rebuilt.header.block_digest(), expected_bd)
  assert_eq(rebuilt.header.segment_number(), None)
  assert_eq(rebuilt.header.segment_origin_id(), None)
  assert_eq(rebuilt.header.segment_total_length(), None)
  let expected_trunc = match original.header.truncated() {
    Some(r) if !r.trim().is_empty() => Some(r)
    _ => None
  }
  assert_eq(rebuilt.header.truncated(), expected_trunc)
  assert_eq(rebuilt.header.payload_digest(), expected_pd)
}

///|
test "segment fuzz: random records round-trip across segment sizes and wire encoding" {
  let st : Array[UInt64] = [0x123456789abcdefUL]
  for idx in 0..<120 {
    let (rec, expected_pd) = seg_fuzz_make_record(st, idx)
    let total = rec.payload.length()
    let sizes : Array[Int32] = [
      1,
      2,
      3,
      5,
      7,
      13,
      21,
      total / 2,
      total,
      total + 1,
    ]
    for size in sizes {
      let max = if size <= 0 { 1 } else { size }
      let segs = match @pipeline.segment_record(rec, max_segment_bytes=max) {
        Ok(s) => s
        Err(e) =>
          fail(
            "segment_record failed idx=\{idx} kind=\{Debug::to_repr(rec.header.warc_type())} size=\{max}: \{Debug::to_repr(e)}",
          )
      }
      if total <= max {
        assert_eq(segs.length(), 1)
        assert_eq(segs[0], rec)
        let pass_rebuilt = match @pipeline.reassemble_segments(segs) {
          Ok(out) => out
          Err(e) =>
            fail(
              "pass-through reassemble failed idx=\{idx} size=\{max}: \{Debug::to_repr(e)}",
            )
        }
        assert_eq(pass_rebuilt.length(), 1)
        assert_eq(pass_rebuilt[0], rec)
        let pass_wire = @codec.parse_all(
          @codec.encode_all(segs, auto_digest=false),
        ).unwrap()
        let pass_wire_rebuilt = @pipeline.reassemble_segments(pass_wire).unwrap()
        assert_eq(pass_wire_rebuilt.length(), 1)
        assert_eq(pass_wire_rebuilt[0].payload, rec.payload)
        let pass_auto = @codec.parse_all(
          @codec.encode_all(segs, auto_digest=true),
        ).unwrap()
        let pass_auto_rebuilt = @pipeline.reassemble_segments(pass_auto).unwrap()
        assert_eq(pass_auto_rebuilt.length(), 1)
        assert_eq(pass_auto_rebuilt[0].payload, rec.payload)
      } else {
        let expected_count = (total + max - 1) / max
        assert_eq(segs.length(), expected_count)
        let origin_id = rec.header.record_id().unwrap()
        let joined = @buffer.Buffer()
        let cont_ids : Array[String] = []
        for i, seg in segs {
          assert_true(seg.payload.length() <= max)
          assert_true(seg.payload.length() > 0)
          joined.write_bytesview(seg.payload[:])
          assert_eq(
            seg.header.content_length(),
            Some(seg.payload.length().to_int64()),
          )
          assert_eq(
            seg.header.block_digest(),
            Some(@digest.format_warc_digest_sha256(seg.payload)),
          )
          assert_eq(seg.header.version, rec.header.version)
          if i == 0 {
            assert_eq(seg.header.warc_type(), rec.header.warc_type())
            assert_eq(seg.header.record_id(), rec.header.record_id())
            assert_eq(seg.header.segment_number(), Some(1))
            assert_eq(seg.header.segment_origin_id(), None)
            assert_eq(seg.header.segment_total_length(), None)
            assert_eq(seg.header.truncated(), None)
            assert_eq(seg.header.payload_digest(), expected_pd)
          } else {
            assert_eq(seg.header.warc_type(), Some(@header.Continuation))
            assert_eq(seg.header.segment_origin_id(), Some(origin_id))
            assert_eq(seg.header.segment_number(), Some(i + 1))
            assert_eq(seg.header.warc_date(), rec.header.warc_date())
            assert_eq(seg.header.target_uri(), rec.header.target_uri())
            assert_eq(seg.header.payload_digest(), None)
            let cid = seg.header.record_id().unwrap()
            assert_true(cid.has_prefix("<") && cid.has_suffix(">"))
            cont_ids.push(cid)
            if i == segs.length() - 1 {
              assert_eq(
                seg.header.segment_total_length(),
                Some(total.to_int64()),
              )
              let expected_trunc = match rec.header.truncated() {
                Some(r) if !r.trim().is_empty() => Some(r)
                _ => None
              }
              assert_eq(seg.header.truncated(), expected_trunc)
            } else {
              assert_eq(seg.header.segment_total_length(), None)
              assert_eq(seg.header.truncated(), None)
            }
          }
        }
        assert_eq(joined.to_bytes(), rec.payload)
        for i in 0..<cont_ids.length() {
          for j in (i + 1)..<cont_ids.length() {
            assert_true(cont_ids[i] != cont_ids[j])
          }
        }
      }
      if total > max {
        let expected_bd = Some(@digest.format_warc_digest_sha256(rec.payload))
        let rebuilt = match @pipeline.reassemble_segments(segs) {
          Ok(out) => out
          Err(e) =>
            fail(
              "reassemble_segments failed idx=\{idx} kind=\{Debug::to_repr(rec.header.warc_type())} size=\{max}: \{Debug::to_repr(e)}",
            )
        }
        assert_eq(rebuilt.length(), 1)
        seg_fuzz_assert_reassembled(rebuilt[0], rec, expected_pd, expected_bd)
        let wire = @codec.encode_all(segs, auto_digest=false)
        let parsed = match @codec.parse_all(wire) {
          Ok(p) => p
          Err(e) =>
            fail(
              "parse_all failed idx=\{idx} size=\{max}: \{Debug::to_repr(e)}",
            )
        }
        let wire_rebuilt = match @pipeline.reassemble_segments(parsed) {
          Ok(out) => out
          Err(e) =>
            fail(
              "wire reassemble failed idx=\{idx} size=\{max}: \{Debug::to_repr(e)}",
            )
        }
        assert_eq(wire_rebuilt.length(), 1)
        seg_fuzz_assert_reassembled(
          wire_rebuilt[0],
          rec,
          expected_pd,
          expected_bd,
        )
        let auto_wire = @codec.encode_all(segs, auto_digest=true)
        let auto_parsed = @codec.parse_all(auto_wire).unwrap()
        let auto_rebuilt = @pipeline.reassemble_segments(auto_parsed).unwrap()
        assert_eq(auto_rebuilt.length(), 1)
        seg_fuzz_assert_reassembled(
          auto_rebuilt[0],
          rec,
          expected_pd,
          expected_bd,
        )
      }
    }
    assert_true(
      @pipeline.segment_record(rec, max_segment_bytes=0)
      is Err(@pipeline.InvalidSegmentSize(_)),
    )
    assert_true(
      @pipeline.segment_record(rec, max_segment_bytes=-7)
      is Err(@pipeline.InvalidSegmentSize(_)),
    )
  }
}

///|
test "segment fuzz: empty chunked response without payload digest round-trips" {
  let raw = b"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n"
  let rec = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "response"),
      ("WARC-Record-ID", "<urn:uuid:seg-empty-chunk>"),
      ("WARC-Date", "2026-12-24T00:00:00Z"),
      ("WARC-Target-URI", "https://example.org/empty-chunk"),
      ("Content-Type", "application/http; msgtype=response"),
      ("Content-Length", raw.length().to_string()),
    ],
    raw,
  )
  let segs = @pipeline.segment_record(rec, max_segment_bytes=20).unwrap()
  match @pipeline.reassemble_segments(segs) {
    Ok(out) => {
      assert_eq(out[0].payload, raw)
      assert_eq(out[0].header.payload_digest(), None)
    }
    Err(e) =>
      fail("empty chunked response failed reassembly: \{Debug::to_repr(e)}")
  }
}

///|
test "segment fuzz: segmented concurrent HEAD request classifies empty chunked response" {
  let head_raw = b"HEAD /head HTTP/1.1\r\nHost: example.org\r\n\r\n"
  let head_req = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "request"),
      ("WARC-Record-ID", "<urn:uuid:seg-head-req-fuzz>"),
      ("WARC-Date", "2026-12-24T00:00:00Z"),
      ("WARC-Target-URI", "https://example.org/head"),
      ("WARC-Concurrent-To", "<urn:uuid:seg-head-resp-fuzz>"),
      ("Content-Type", "application/http; msgtype=request"),
      ("Content-Length", head_raw.length().to_string()),
    ],
    head_raw,
  )
  let head_segs = @pipeline.segment_record(head_req, max_segment_bytes=10).unwrap()
  assert_true(head_segs.length() > 1)
  let resp_raw = b"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n"
  let resp = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "response"),
      ("WARC-Record-ID", "<urn:uuid:seg-head-resp-fuzz>"),
      ("WARC-Date", "2026-12-24T00:00:00Z"),
      ("WARC-Target-URI", "https://example.org/head"),
      ("WARC-Concurrent-To", "<urn:uuid:seg-head-req-fuzz>"),
      ("Content-Type", "application/http; msgtype=response"),
      ("WARC-Payload-Digest", @digest.format_warc_digest_sha256(b"")),
      ("Content-Length", resp_raw.length().to_string()),
    ],
    resp_raw,
  )
  let resp_segs = @pipeline.segment_record(resp, max_segment_bytes=20).unwrap()
  let all : Array[@codec.WarcRecord] = []
  for s in head_segs {
    all.push(s)
  }
  for s in resp_segs {
    all.push(s)
  }
  match @pipeline.reassemble_segments(all) {
    Ok(out) => assert_eq(out.length(), 2)
    Err(e) =>
      fail("segmented concurrent HEAD request failed: \{Debug::to_repr(e)}")
  }
}

///|
fn seg_fuzz_clone(segs : Array[@codec.WarcRecord]) -> Array[@codec.WarcRecord] {
  let out : Array[@codec.WarcRecord] = []
  for s in segs {
    out.push(s)
  }
  out
}

///|
fn seg_fuzz_set_header(
  segs : Array[@codec.WarcRecord],
  idx : Int32,
  name : String,
  value : String,
) -> Array[@codec.WarcRecord] {
  let out = seg_fuzz_clone(segs)
  out[idx] = { ..out[idx], header: out[idx].header.with_field(name, value), }
  out
}

///|
fn seg_fuzz_remove_header(
  segs : Array[@codec.WarcRecord],
  idx : Int32,
  name : String,
) -> Array[@codec.WarcRecord] {
  let out = seg_fuzz_clone(segs)
  out[idx] = { ..out[idx], header: out[idx].header.without_field(name), }
  out
}

///|
fn seg_fuzz_set_payload(
  segs : Array[@codec.WarcRecord],
  idx : Int32,
  payload : Bytes,
) -> Array[@codec.WarcRecord] {
  let out = seg_fuzz_clone(segs)
  out[idx] = { ..out[idx], payload, }
  out
}

///|
fn seg_fuzz_dup_header(
  segs : Array[@codec.WarcRecord],
  idx : Int32,
  name : String,
  value : String,
) -> Array[@codec.WarcRecord] {
  let out = seg_fuzz_clone(segs)
  let hdr = out[idx].header
  let fields = hdr.fields.copy()
  fields.push((name, value))
  out[idx] = {
    ..out[idx],
    header: @header.WarcHeader::new(hdr.version, fields),
  }
  out
}

///|
fn seg_fuzz_flip_byte(data : Bytes, idx : Int32) -> Bytes {
  let buf = @buffer.Buffer()
  buf.write_bytesview(data[0:idx][:])
  buf.write_byte((data[idx].to_int() ^ 0xff).to_byte())
  buf.write_bytesview(data[idx + 1:][:])
  buf.to_bytes()
}

///|
fn seg_fuzz_expect_ok(
  res : Result[Array[@codec.WarcRecord], @pipeline.PipelineError],
  label : String,
) -> Array[@codec.WarcRecord] raise {
  match res {
    Ok(out) => out
    Err(e) => fail("expected Ok for \{label}, got \{Debug::to_repr(e)}")
  }
}

///|
fn seg_fuzz_base_segments() -> Array[@codec.WarcRecord] {
  let payload = b"0123456789abcdefghijklmnopqrstuvwxyz"
  let rec = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "resource"),
      ("WARC-Record-ID", "<urn:uuid:seg-mut-base>"),
      ("WARC-Date", "2026-12-24T00:00:00Z"),
      ("WARC-Target-URI", "https://example.org/mut"),
      ("Content-Type", "text/plain"),
      ("WARC-Payload-Digest", @digest.format_warc_digest_sha256(payload)),
      ("Content-Length", payload.length().to_string()),
    ],
    payload,
  )
  @pipeline.segment_record(rec, max_segment_bytes=10).unwrap()
}

///|
test "segment fuzz: reassemble_segments mutation matrix fails closed" {
  let base = seg_fuzz_base_segments()
  assert_eq(base.length(), 4)
  let base_ok = seg_fuzz_expect_ok(@pipeline.reassemble_segments(base), "base")
  assert_eq(base_ok.length(), 1)
  assert_eq(base_ok[0].payload, b"0123456789abcdefghijklmnopqrstuvwxyz")
  let full_pd = @digest.format_warc_digest_sha256(
    b"0123456789abcdefghijklmnopqrstuvwxyz",
  )
  let wrong_pd = @digest.format_warc_digest_sha256(b"wrong")
  let wrong_bd = @digest.format_warc_digest_sha256(b"wrong-block")
  // payload tampering
  let bad_payload0 = seg_fuzz_set_payload(
    base,
    0,
    seg_fuzz_flip_byte(base[0].payload, 0),
  )
  assert_true(
    @pipeline.reassemble_segments(bad_payload0)
    is Err(@pipeline.PayloadDigestMismatch(_)),
  )
  let bad_payload1 = seg_fuzz_set_payload(
    base,
    1,
    seg_fuzz_flip_byte(base[1].payload, 0),
  )
  assert_true(
    @pipeline.reassemble_segments(bad_payload1)
    is Err(@pipeline.PayloadDigestMismatch(_)),
  )
  // block digest tampering
  assert_true(
    @pipeline.reassemble_segments(
      seg_fuzz_set_header(base, 0, "WARC-Block-Digest", wrong_bd),
    )
    is Err(@pipeline.PayloadDigestMismatch(_)),
  )
  assert_true(
    @pipeline.reassemble_segments(
      seg_fuzz_set_header(base, 1, "WARC-Block-Digest", "sha256:!!!"),
    )
    is Err(@pipeline.PayloadDigestMismatch(_)),
  )
  assert_true(
    @pipeline.reassemble_segments(
      seg_fuzz_set_header(base, 0, "WARC-Block-Digest", "sha999:deadbeef"),
    )
    is Err(@pipeline.PayloadDigestMismatch(_)),
  )
  let _ = seg_fuzz_expect_ok(
    @pipeline.reassemble_segments(
      seg_fuzz_remove_header(base, 0, "WARC-Block-Digest"),
    ),
    "missing origin block digest",
  )
  let _ = seg_fuzz_expect_ok(
    @pipeline.reassemble_segments(
      seg_fuzz_remove_header(base, 1, "WARC-Block-Digest"),
    ),
    "missing continuation block digest",
  )
  // payload digest tampering
  assert_true(
    @pipeline.reassemble_segments(
      seg_fuzz_set_header(base, 0, "WARC-Payload-Digest", wrong_pd),
    )
    is Err(@pipeline.PayloadDigestMismatch(_)),
  )
  assert_true(
    @pipeline.reassemble_segments(
      seg_fuzz_set_header(base, 0, "WARC-Payload-Digest", "sha999:deadbeef"),
    )
    is Err(@pipeline.PayloadDigestMismatch(_)),
  )
  assert_true(
    @pipeline.reassemble_segments(
      seg_fuzz_set_header(base, 0, "WARC-Payload-Digest", "sha256:!!!"),
    )
    is Err(@pipeline.PayloadDigestMismatch(_)),
  )
  assert_true(
    @pipeline.reassemble_segments(
      seg_fuzz_set_header(base, 1, "WARC-Payload-Digest", wrong_pd),
    )
    is Err(@pipeline.PayloadDigestMismatch(_)),
  )
  let _ = seg_fuzz_expect_ok(
    @pipeline.reassemble_segments(
      seg_fuzz_set_header(base, 1, "WARC-Payload-Digest", full_pd),
    ),
    "correct continuation payload digest",
  )
  let _ = seg_fuzz_expect_ok(
    @pipeline.reassemble_segments(
      seg_fuzz_remove_header(base, 0, "WARC-Payload-Digest"),
    ),
    "missing origin payload digest",
  )
  // content length tampering
  assert_true(
    @pipeline.reassemble_segments(
      seg_fuzz_set_header(base, 0, "Content-Length", "9"),
    )
    is Err(@pipeline.TotalLengthMismatch(_)),
  )
  assert_true(
    @pipeline.reassemble_segments(
      seg_fuzz_remove_header(base, 0, "Content-Length"),
    )
    is Err(@pipeline.TotalLengthMismatch(_)),
  )
  assert_true(
    @pipeline.reassemble_segments(
      seg_fuzz_set_header(base, 1, "Content-Length", "9"),
    )
    is Err(@pipeline.TotalLengthMismatch(_)),
  )
  assert_true(
    @pipeline.reassemble_segments(
      seg_fuzz_remove_header(base, 1, "Content-Length"),
    )
    is Err(@pipeline.TotalLengthMismatch(_)),
  )
  // segment number tampering
  assert_true(
    @pipeline.reassemble_segments(
      seg_fuzz_set_header(base, 0, "WARC-Segment-Number", "2"),
    )
    is Err(@pipeline.OutOfOrderSegment(_)),
  )
  assert_true(
    @pipeline.reassemble_segments(
      seg_fuzz_remove_header(base, 0, "WARC-Segment-Number"),
    )
    is Err(@pipeline.MissingOriginRecord(_)),
  )
  assert_true(
    @pipeline.reassemble_segments(
      seg_fuzz_set_header(base, 0, "WARC-Segment-Number", "0"),
    )
    is Err(@pipeline.OutOfOrderSegment(_)),
  )
  assert_true(
    @pipeline.reassemble_segments(
      seg_fuzz_set_header(base, 0, "WARC-Segment-Number", "abc"),
    )
    is Err(@pipeline.OutOfOrderSegment(_)),
  )
  assert_true(
    @pipeline.reassemble_segments(
      seg_fuzz_set_header(base, 1, "WARC-Segment-Number", "1"),
    )
    is Err(@pipeline.OutOfOrderSegment(_)),
  )
  assert_true(
    @pipeline.reassemble_segments(
      seg_fuzz_set_header(base, 1, "WARC-Segment-Number", "0"),
    )
    is Err(@pipeline.OutOfOrderSegment(_)),
  )
  assert_true(
    @pipeline.reassemble_segments(
      seg_fuzz_set_header(base, 1, "WARC-Segment-Number", "4"),
    )
    is Err(@pipeline.OutOfOrderSegment(_)),
  )
  assert_true(
    @pipeline.reassemble_segments(
      seg_fuzz_set_header(base, 1, "WARC-Segment-Number", "abc"),
    )
    is Err(@pipeline.MissingSegmentNumber(_)),
  )
  assert_true(
    @pipeline.reassemble_segments(
      seg_fuzz_remove_header(base, 1, "WARC-Segment-Number"),
    )
    is Err(@pipeline.MissingSegmentNumber(_)),
  )
  // origin id tampering
  assert_true(
    @pipeline.reassemble_segments(
      seg_fuzz_set_header(base, 1, "WARC-Segment-Origin-ID", "<urn:uuid:other>"),
    )
    is Err(@pipeline.MissingOriginRecord(_)),
  )
  assert_true(
    @pipeline.reassemble_segments(
      seg_fuzz_remove_header(base, 1, "WARC-Segment-Origin-ID"),
    )
    is Err(@pipeline.MissingOriginRecord(_)),
  )
  assert_true(
    @pipeline.reassemble_segments(
      seg_fuzz_set_header(base, 1, "WARC-Segment-Origin-ID", ""),
    )
    is Err(@pipeline.MissingOriginRecord(_)),
  )
  assert_true(
    @pipeline.reassemble_segments(
      seg_fuzz_set_header(base, 1, "WARC-Segment-Origin-ID", "   "),
    )
    is Err(@pipeline.MissingOriginRecord(_)),
  )
  // record id tampering
  assert_true(
    @pipeline.reassemble_segments(
      seg_fuzz_set_header(base, 1, "WARC-Record-ID", "<urn:uuid:seg-mut-base>"),
    )
    is Err(@pipeline.OutOfOrderSegment(_)),
  )
  assert_true(
    @pipeline.reassemble_segments(
      seg_fuzz_set_header(base, 1, "WARC-Record-ID", "bad"),
    )
    is Err(@pipeline.MissingOriginRecord(_)),
  )
  assert_true(
    @pipeline.reassemble_segments(
      seg_fuzz_remove_header(base, 1, "WARC-Record-ID"),
    )
    is Err(@pipeline.MissingOriginRecord(_)),
  )
  assert_true(
    @pipeline.reassemble_segments(
      seg_fuzz_set_header(base, 0, "WARC-Record-ID", "bad"),
    )
    is Err(@pipeline.MissingOriginRecord(_)),
  )
  assert_true(
    @pipeline.reassemble_segments(
      seg_fuzz_remove_header(base, 0, "WARC-Record-ID"),
    )
    is Err(@pipeline.MissingOriginRecord(_)),
  )
  // target uri tampering
  assert_true(
    @pipeline.reassemble_segments(
      seg_fuzz_set_header(base, 1, "WARC-Target-URI", "https://evil.example/x"),
    )
    is Err(@pipeline.OutOfOrderSegment(_)),
  )
  assert_true(
    @pipeline.reassemble_segments(
      seg_fuzz_remove_header(base, 1, "WARC-Target-URI"),
    )
    is Err(@pipeline.OutOfOrderSegment(_)),
  )
  assert_true(
    @pipeline.reassemble_segments(
      seg_fuzz_set_header(base, 0, "WARC-Target-URI", "https://evil.example/x"),
    )
    is Err(@pipeline.OutOfOrderSegment(_)),
  )
  assert_true(
    @pipeline.reassemble_segments(
      seg_fuzz_remove_header(base, 0, "WARC-Target-URI"),
    )
    is Err(@pipeline.OutOfOrderSegment(_)),
  )
  let no_uri = seg_fuzz_remove_header(base, 0, "WARC-Target-URI")
  for i in 1..<no_uri.length() {
    no_uri[i] = {
      ..no_uri[i],
      header: no_uri[i].header.without_field("WARC-Target-URI"),
    }
  }
  let _ = seg_fuzz_expect_ok(
    @pipeline.reassemble_segments(no_uri),
    "no target uri",
  )
  // total length tampering
  assert_true(
    @pipeline.reassemble_segments(
      seg_fuzz_set_header(base, 3, "WARC-Segment-Total-Length", "35"),
    )
    is Err(@pipeline.TotalLengthMismatch(_)),
  )
  assert_true(
    @pipeline.reassemble_segments(
      seg_fuzz_remove_header(base, 3, "WARC-Segment-Total-Length"),
    )
    is Err(@pipeline.TotalLengthMismatch(_)),
  )
  assert_true(
    @pipeline.reassemble_segments(
      seg_fuzz_set_header(base, 3, "WARC-Segment-Total-Length", "abc"),
    )
    is Err(@pipeline.TotalLengthMismatch(_)),
  )
  assert_true(
    @pipeline.reassemble_segments(
      seg_fuzz_set_header(base, 1, "WARC-Segment-Total-Length", "36"),
    )
    is Err(@pipeline.TotalLengthMismatch(_)),
  )
  assert_true(
    @pipeline.reassemble_segments(
      seg_fuzz_set_header(base, 0, "WARC-Segment-Total-Length", "36"),
    )
    is Err(@pipeline.TotalLengthMismatch(_)),
  )
  // truncated placement
  assert_true(
    @pipeline.reassemble_segments(
      seg_fuzz_set_header(base, 0, "WARC-Truncated", "length"),
    )
    is Err(@pipeline.OutOfOrderSegment(_)),
  )
  assert_true(
    @pipeline.reassemble_segments(
      seg_fuzz_set_header(base, 1, "WARC-Truncated", "length"),
    )
    is Err(@pipeline.OutOfOrderSegment(_)),
  )
  let trunc_final = seg_fuzz_expect_ok(
    @pipeline.reassemble_segments(
      seg_fuzz_set_header(base, 3, "WARC-Truncated", "length"),
    ),
    "truncated final continuation",
  )
  assert_eq(trunc_final[0].header.truncated(), Some("length"))
  let trunc_empty = seg_fuzz_expect_ok(
    @pipeline.reassemble_segments(
      seg_fuzz_set_header(base, 3, "WARC-Truncated", ""),
    ),
    "empty truncated final continuation",
  )
  assert_eq(trunc_empty[0].header.truncated(), None)
  // origin id on origin
  assert_true(
    @pipeline.reassemble_segments(
      seg_fuzz_set_header(
        base, 0, "WARC-Segment-Origin-ID", "<urn:uuid:seg-mut-base>",
      ),
    )
    is Err(@pipeline.OutOfOrderSegment(_)),
  )
  // ordering and completeness
  let missing_final : Array[@codec.WarcRecord] = [base[0], base[1], base[2]]
  assert_true(
    @pipeline.reassemble_segments(missing_final)
    is Err(@pipeline.TotalLengthMismatch(_)),
  )
  let dup_final : Array[@codec.WarcRecord] = [
    base[0],
    base[1],
    base[2],
    base[3],
    base[3],
  ]
  assert_true(
    @pipeline.reassemble_segments(dup_final)
    is Err(@pipeline.OutOfOrderSegment(_)),
  )
  let reversed : Array[@codec.WarcRecord] = [base[0], base[3], base[2], base[1]]
  assert_true(
    @pipeline.reassemble_segments(reversed)
    is Err(@pipeline.OutOfOrderSegment(_)),
  )
  let before : Array[@codec.WarcRecord] = [base[1], base[0], base[2], base[3]]
  assert_true(
    @pipeline.reassemble_segments(before) is Err(@pipeline.OutOfOrderSegment(_)),
  )
  let orphan : Array[@codec.WarcRecord] = [base[1]]
  assert_true(
    @pipeline.reassemble_segments(orphan)
    is Err(@pipeline.MissingOriginRecord(_)),
  )
  let origin_only : Array[@codec.WarcRecord] = [base[0]]
  assert_true(
    @pipeline.reassemble_segments(origin_only)
    is Err(@pipeline.OutOfOrderSegment(_)),
  )
  let empty : Array[@codec.WarcRecord] = []
  let empty_ok = seg_fuzz_expect_ok(
    @pipeline.reassemble_segments(empty),
    "empty input",
  )
  assert_eq(empty_ok.length(), 0)
  // duplicate singleton headers
  let dup_names : Array[String] = [
    "WARC-Type", "WARC-Record-ID", "Content-Length", "WARC-Target-URI", "WARC-Block-Digest",
    "WARC-Payload-Digest", "WARC-Truncated", "WARC-Segment-Number", "WARC-Segment-Origin-ID",
    "WARC-Segment-Total-Length",
  ]
  for name in dup_names {
    let dup = seg_fuzz_dup_header(
      seg_fuzz_dup_header(base, 0, name, "x"),
      0,
      name,
      "y",
    )
    let res = @pipeline.reassemble_segments(dup)
    if !(res is Err(@pipeline.OutOfOrderSegment(_))) {
      fail(
        "duplicate header \{name} did not fail closed: \{Debug::to_repr(res)}",
      )
    }
  }
  let dup_date = seg_fuzz_dup_header(
    base, 0, "WARC-Date", "2026-12-24T00:00:01Z",
  )
  let _ = seg_fuzz_expect_ok(
    @pipeline.reassemble_segments(dup_date),
    "duplicate date",
  )
  // mixed unsegmented and segmented records
  let unseg_a = @codec.build_resource(
    record_id="<urn:uuid:seg-mut-unseg-a>",
    date="2026-12-24T00:00:00Z",
    target_uri="https://example.org/unseg-a",
    content_type="text/plain",
    b"normal-a",
  )
  let unseg_b = @codec.build_resource(
    record_id="<urn:uuid:seg-mut-unseg-b>",
    date="2026-12-24T00:00:00Z",
    target_uri="https://example.org/unseg-b",
    content_type="text/plain",
    b"normal-b",
  )
  let mixed : Array[@codec.WarcRecord] = [unseg_a]
  for s in base {
    mixed.push(s)
  }
  mixed.push(unseg_b)
  let mixed_ok = seg_fuzz_expect_ok(
    @pipeline.reassemble_segments(mixed),
    "mixed records",
  )
  assert_eq(mixed_ok.length(), 3)
  assert_eq(mixed_ok[0].payload, b"normal-a")
  assert_eq(mixed_ok[1].payload, b"0123456789abcdefghijklmnopqrstuvwxyz")
  assert_eq(mixed_ok[2].payload, b"normal-b")
  let unseg_origin_id = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "resource"),
      ("WARC-Record-ID", "<urn:uuid:seg-mut-unseg-oid>"),
      ("WARC-Date", "2026-12-24T00:00:00Z"),
      ("WARC-Segment-Origin-ID", "<urn:uuid:seg-mut-base>"),
      ("Content-Length", "1"),
    ],
    b"x",
  )
  assert_true(
    @pipeline.reassemble_segments([unseg_origin_id])
    is Err(@pipeline.OutOfOrderSegment(_)),
  )
  let unseg_total = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "resource"),
      ("WARC-Record-ID", "<urn:uuid:seg-mut-unseg-total>"),
      ("WARC-Date", "2026-12-24T00:00:00Z"),
      ("WARC-Segment-Total-Length", "1"),
      ("Content-Length", "1"),
    ],
    b"x",
  )
  assert_true(
    @pipeline.reassemble_segments([unseg_total])
    is Err(@pipeline.TotalLengthMismatch(_)),
  )
  let unseg_sn2 = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "resource"),
      ("WARC-Record-ID", "<urn:uuid:seg-mut-unseg-sn2>"),
      ("WARC-Date", "2026-12-24T00:00:00Z"),
      ("WARC-Segment-Number", "2"),
      ("Content-Length", "1"),
    ],
    b"x",
  )
  assert_true(
    @pipeline.reassemble_segments([unseg_sn2])
    is Err(@pipeline.OutOfOrderSegment(_)),
  )
  let unseg_sn1 = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "resource"),
      ("WARC-Record-ID", "<urn:uuid:seg-mut-unseg-sn1>"),
      ("WARC-Date", "2026-12-24T00:00:00Z"),
      ("WARC-Segment-Number", "1"),
      ("Content-Length", "1"),
    ],
    b"x",
  )
  assert_true(
    @pipeline.reassemble_segments([unseg_sn1])
    is Err(@pipeline.OutOfOrderSegment(_)),
  )
  let dup_origin_id = @codec.build_resource(
    record_id="<urn:uuid:seg-mut-base>",
    date="2026-12-24T00:00:00Z",
    target_uri="https://example.org/dup",
    content_type="text/plain",
    b"dup",
  )
  assert_true(
    @pipeline.reassemble_segments([
      dup_origin_id,
      base[0],
      base[1],
      base[2],
      base[3],
    ])
    is Err(@pipeline.OutOfOrderSegment(_)),
  )
  let dup_cont_id = @codec.build_resource(
    record_id=base[1].header.record_id().unwrap(),
    date="2026-12-24T00:00:00Z",
    target_uri="https://example.org/dup",
    content_type="text/plain",
    b"dup",
  )
  assert_true(
    @pipeline.reassemble_segments([
      base[0],
      base[1],
      base[2],
      base[3],
      dup_cont_id,
    ])
    is Err(@pipeline.OutOfOrderSegment(_)),
  )
  let dup_unseg_a = @codec.build_resource(
    record_id="<urn:uuid:seg-mut-dup-unseg>",
    date="2026-12-24T00:00:00Z",
    target_uri="https://example.org/dup",
    content_type="text/plain",
    b"dup",
  )
  let dup_unseg_b = @codec.build_resource(
    record_id="<urn:uuid:seg-mut-dup-unseg>",
    date="2026-12-24T00:00:01Z",
    target_uri="https://example.org/dup2",
    content_type="text/plain",
    b"dup2",
  )
  assert_true(
    @pipeline.reassemble_segments([dup_unseg_a, dup_unseg_b])
    is Err(@pipeline.OutOfOrderSegment(_)),
  )
}

///|
fn seg_fuzz_random_chain_record(
  st : Array[UInt64],
  idx : Int32,
) -> @codec.WarcRecord {
  let kind = seg_fuzz_pick(st, 7)
  let version = if seg_fuzz_pick(st, 2) == 0 {
    @header.Warc1_0
  } else {
    @header.Warc1_1
  }
  let payload = seg_fuzz_bytes(st, 30)
  let fields : Array[(String, String)] = []
  let warc_type = match kind {
    0 => "resource"
    1 => "response"
    2 => "request"
    3 => "continuation"
    4 => "revisit"
    5 => "warcinfo"
    _ => "metadata"
  }
  fields.push(("WARC-Type", warc_type))
  match seg_fuzz_pick(st, 5) {
    0 =>
      fields.push(("WARC-Record-ID", "<urn:uuid:rand-" + idx.to_string() + ">"))
    1 =>
      fields.push(
        ("WARC-Record-ID", "<urn:uuid:rand-alt-" + idx.to_string() + ">"),
      )
    2 => fields.push(("WARC-Record-ID", "bad-id"))
    3 => fields.push(("WARC-Record-ID", ""))
    _ => ()
  }
  if seg_fuzz_pick(st, 3) != 0 {
    fields.push(("WARC-Date", "2026-12-24T00:00:00Z"))
  }
  match seg_fuzz_pick(st, 4) {
    0 =>
      fields.push(
        ("WARC-Target-URI", "https://example.org/rand/" + idx.to_string()),
      )
    1 => fields.push(("WARC-Target-URI", "https://other.example/x"))
    2 => fields.push(("WARC-Target-URI", ""))
    _ => ()
  }
  if kind == 1 || kind == 2 {
    fields.push(
      (
        "Content-Type",
        if kind == 1 {
          "application/http; msgtype=response"
        } else {
          "application/http; msgtype=request"
        },
      ),
    )
  } else if seg_fuzz_pick(st, 2) == 0 {
    fields.push(("Content-Type", "text/plain"))
  }
  match seg_fuzz_pick(st, 5) {
    0 =>
      fields.push(
        ("WARC-Payload-Digest", @digest.format_warc_digest_sha256(payload)),
      )
    1 =>
      fields.push(
        ("WARC-Payload-Digest", @digest.format_warc_digest_sha256(b"wrong")),
      )
    2 => fields.push(("WARC-Payload-Digest", "sha256:!!!"))
    3 => fields.push(("WARC-Payload-Digest", "sha999:deadbeef"))
    _ => ()
  }
  match seg_fuzz_pick(st, 5) {
    0 =>
      fields.push(
        ("WARC-Block-Digest", @digest.format_warc_digest_sha256(payload)),
      )
    1 =>
      fields.push(
        ("WARC-Block-Digest", @digest.format_warc_digest_sha256(b"wrong")),
      )
    2 => fields.push(("WARC-Block-Digest", "sha256:!!!"))
    3 => fields.push(("WARC-Block-Digest", "sha999:deadbeef"))
    _ => ()
  }
  match seg_fuzz_pick(st, 4) {
    0 => fields.push(("WARC-Truncated", "length"))
    1 => fields.push(("WARC-Truncated", ""))
    2 => fields.push(("WARC-Truncated", "disconnect"))
    _ => ()
  }
  match seg_fuzz_pick(st, 7) {
    0 => fields.push(("WARC-Segment-Number", "1"))
    1 => fields.push(("WARC-Segment-Number", "2"))
    2 => fields.push(("WARC-Segment-Number", "0"))
    3 => fields.push(("WARC-Segment-Number", "abc"))
    4 => fields.push(("WARC-Segment-Number", "-1"))
    5 => fields.push(("WARC-Segment-Number", "999999999999999999999"))
    _ => ()
  }
  match seg_fuzz_pick(st, 6) {
    0 => fields.push(("WARC-Segment-Origin-ID", "<urn:uuid:rand-origin>"))
    1 =>
      fields.push(
        ("WARC-Segment-Origin-ID", "<urn:uuid:rand-" + idx.to_string() + ">"),
      )
    2 => fields.push(("WARC-Segment-Origin-ID", ""))
    3 => fields.push(("WARC-Segment-Origin-ID", "   "))
    4 => fields.push(("WARC-Segment-Origin-ID", "bad"))
    _ => ()
  }
  match seg_fuzz_pick(st, 6) {
    0 => fields.push(("WARC-Segment-Total-Length", "0"))
    1 => fields.push(("WARC-Segment-Total-Length", "10"))
    2 => fields.push(("WARC-Segment-Total-Length", "100"))
    3 => fields.push(("WARC-Segment-Total-Length", "-1"))
    4 => fields.push(("WARC-Segment-Total-Length", "abc"))
    _ => ()
  }
  match seg_fuzz_pick(st, 5) {
    0 => fields.push(("Content-Length", payload.length().to_string()))
    1 => fields.push(("Content-Length", (payload.length() + 1).to_string()))
    2 => fields.push(("Content-Length", "0"))
    3 => fields.push(("Content-Length", "abc"))
    _ => ()
  }
  @codec.make_record(version, fields, payload)
}

///|
test "segment fuzz: random malformed segment chains never panic and preserve invariants" {
  let st : Array[UInt64] = [0xfeedfacecafebeefUL]
  for case_idx in 0..<80 {
    let chain_len = seg_fuzz_pick(st, 7)
    let chain : Array[@codec.WarcRecord] = []
    for j in 0..<chain_len {
      chain.push(seg_fuzz_random_chain_record(st, case_idx * 10 + j))
    }
    match @pipeline.reassemble_segments(chain) {
      Ok(out) => {
        assert_true(out.length() <= chain.length())
        for rec in out {
          assert_true(rec.header.warc_type() != Some(@header.Continuation))
          assert_eq(rec.header.segment_number(), None)
          assert_eq(rec.header.segment_origin_id(), None)
          assert_eq(rec.header.segment_total_length(), None)
        }
        let again = @pipeline.reassemble_segments(out).unwrap()
        assert_eq(again, out)
      }
      Err(_) => ()
    }
    for j in 0..<chain_len {
      let rec = chain[j]
      let max = seg_fuzz_pick(st, 20) + 1
      match @pipeline.segment_record(rec, max_segment_bytes=max) {
        Ok(segs) => {
          assert_true(segs.length() >= 1)
          let joined = @buffer.Buffer()
          for s in segs {
            assert_true(s.payload.length() <= max)
            joined.write_bytesview(s.payload[:])
          }
          assert_eq(joined.to_bytes(), rec.payload)
          match @pipeline.reassemble_segments(segs) {
            Ok(out) => {
              assert_eq(out.length(), 1)
              assert_eq(out[0].payload, rec.payload)
            }
            Err(@pipeline.PayloadDigestMismatch(_)) => ()
            Err(e) =>
              fail(
                "unexpected segment_record reassemble error case=\{case_idx} j=\{j} max=\{max}: \{Debug::to_repr(e)}",
              )
          }
        }
        Err(_) => ()
      }
      assert_true(
        @pipeline.segment_record(rec, max_segment_bytes=0)
        is Err(@pipeline.InvalidSegmentSize(_)),
      )
      assert_true(
        @pipeline.segment_record(rec, max_segment_bytes=-3)
        is Err(@pipeline.InvalidSegmentSize(_)),
      )
    }
  }
}

///|
fn seg_fuzz_make_http_record(
  warc_type : String,
  id : String,
  content_type : String,
  payload : Bytes,
  pd : String?,
  truncated : String?,
  concurrent_to : String?,
) -> @codec.WarcRecord {
  let fields : Array[(String, String)] = [
    ("WARC-Type", warc_type),
    ("WARC-Record-ID", id),
    ("WARC-Date", "2026-12-24T00:00:00Z"),
    ("WARC-Target-URI", "https://example.org/matrix"),
    ("Content-Type", content_type),
  ]
  match pd {
    Some(v) => fields.push(("WARC-Payload-Digest", v))
    None => ()
  }
  match truncated {
    Some(v) => fields.push(("WARC-Truncated", v))
    None => ()
  }
  match concurrent_to {
    Some(v) => fields.push(("WARC-Concurrent-To", v))
    None => ()
  }
  fields.push(("Content-Length", payload.length().to_string()))
  @codec.make_record(@header.Warc1_1, fields, payload)
}

///|
fn seg_fuzz_segment_reassemble(
  rec : @codec.WarcRecord,
  max : Int32,
  extra : Array[@codec.WarcRecord],
) -> Result[Array[@codec.WarcRecord], @pipeline.PipelineError] {
  let segs = match @pipeline.segment_record(rec, max_segment_bytes=max) {
    Ok(s) => s
    Err(e) => return Err(e)
  }
  let all : Array[@codec.WarcRecord] = []
  for e in extra {
    all.push(e)
  }
  for s in segs {
    all.push(s)
  }
  @pipeline.reassemble_segments(all)
}

///|
fn seg_fuzz_make_request_segments(
  verb : String,
  id : String,
  concurrent_to : String?,
  max : Int32,
) -> Array[@codec.WarcRecord] {
  let raw = @utf8.encode(
    verb + " /matrix HTTP/1.1\r\nHost: example.org\r\n\r\n",
  )
  let rec = seg_fuzz_make_http_record(
    "request",
    id,
    "application/http; msgtype=request",
    raw,
    None,
    None,
    concurrent_to,
  )
  @pipeline.segment_record(rec, max_segment_bytes=max).unwrap()
}

///|
test "segment fuzz: HTTP payload digest verification and concurrent request classification matrix" {
  let payload = b"digest-matrix-payload"
  let empty_pd = @digest.format_warc_digest_sha256(b"")
  let wrong_pd = @digest.format_warc_digest_sha256(b"wrong")
  let non_chunked_resp = @utf8.encode(
      "HTTP/1.1 200 OK\r\nContent-Length: " +
      payload.length().to_string() +
      "\r\n\r\n",
    ) +
    payload
  let chunked_resp = @utf8.encode(
      "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n" +
      payload.length().to_string(radix=16) +
      "\r\n",
    ) +
    payload +
    b"\r\n0\r\n\r\n"
  let non_chunked_req = @utf8.encode(
      "POST /matrix HTTP/1.1\r\nHost: example.org\r\nContent-Length: " +
      payload.length().to_string() +
      "\r\n\r\n",
    ) +
    payload
  let chunked_req = @utf8.encode(
      "POST /matrix HTTP/1.1\r\nHost: example.org\r\nTransfer-Encoding: chunked\r\n\r\n" +
      payload.length().to_string(radix=16) +
      "\r\n",
    ) +
    payload +
    b"\r\n0\r\n\r\n"
  for algo in 0..<5 {
    let correct = seg_fuzz_digest(algo, payload)
    let wrong = seg_fuzz_digest(algo, b"wrong")
    let cases : Array[(@codec.WarcRecord, @codec.WarcRecord)] = [
      (
        seg_fuzz_make_http_record(
          "resource",
          "<urn:uuid:mx-res>",
          "text/plain",
          payload,
          Some(correct),
          None,
          None,
        ),
        seg_fuzz_make_http_record(
          "resource",
          "<urn:uuid:mx-res>",
          "text/plain",
          payload,
          Some(wrong),
          None,
          None,
        ),
      ),
      (
        seg_fuzz_make_http_record(
          "warcinfo",
          "<urn:uuid:mx-wi>",
          "application/warc-fields",
          payload,
          Some(correct),
          None,
          None,
        ),
        seg_fuzz_make_http_record(
          "warcinfo",
          "<urn:uuid:mx-wi>",
          "application/warc-fields",
          payload,
          Some(wrong),
          None,
          None,
        ),
      ),
      (
        seg_fuzz_make_http_record(
          "metadata",
          "<urn:uuid:mx-md>",
          "application/json",
          payload,
          Some(correct),
          None,
          None,
        ),
        seg_fuzz_make_http_record(
          "metadata",
          "<urn:uuid:mx-md>",
          "application/json",
          payload,
          Some(wrong),
          None,
          None,
        ),
      ),
      (
        seg_fuzz_make_http_record(
          "conversion",
          "<urn:uuid:mx-cv>",
          "text/plain",
          payload,
          Some(correct),
          None,
          None,
        ),
        seg_fuzz_make_http_record(
          "conversion",
          "<urn:uuid:mx-cv>",
          "text/plain",
          payload,
          Some(wrong),
          None,
          None,
        ),
      ),
      (
        seg_fuzz_make_http_record(
          "response",
          "<urn:uuid:mx-rbin>",
          "application/octet-stream",
          payload,
          Some(correct),
          None,
          None,
        ),
        seg_fuzz_make_http_record(
          "response",
          "<urn:uuid:mx-rbin>",
          "application/octet-stream",
          payload,
          Some(wrong),
          None,
          None,
        ),
      ),
      (
        seg_fuzz_make_http_record(
          "response",
          "<urn:uuid:mx-rhttp>",
          "application/http; msgtype=response",
          non_chunked_resp,
          Some(correct),
          None,
          None,
        ),
        seg_fuzz_make_http_record(
          "response",
          "<urn:uuid:mx-rhttp>",
          "application/http; msgtype=response",
          non_chunked_resp,
          Some(wrong),
          None,
          None,
        ),
      ),
      (
        seg_fuzz_make_http_record(
          "response",
          "<urn:uuid:mx-rchunk>",
          "application/http; msgtype=response",
          chunked_resp,
          Some(correct),
          None,
          None,
        ),
        seg_fuzz_make_http_record(
          "response",
          "<urn:uuid:mx-rchunk>",
          "application/http; msgtype=response",
          chunked_resp,
          Some(wrong),
          None,
          None,
        ),
      ),
      (
        seg_fuzz_make_http_record(
          "request",
          "<urn:uuid:mx-qhttp>",
          "application/http; msgtype=request",
          non_chunked_req,
          Some(correct),
          None,
          None,
        ),
        seg_fuzz_make_http_record(
          "request",
          "<urn:uuid:mx-qhttp>",
          "application/http; msgtype=request",
          non_chunked_req,
          Some(wrong),
          None,
          None,
        ),
      ),
      (
        seg_fuzz_make_http_record(
          "request",
          "<urn:uuid:mx-qchunk>",
          "application/http; msgtype=request",
          chunked_req,
          Some(correct),
          None,
          None,
        ),
        seg_fuzz_make_http_record(
          "request",
          "<urn:uuid:mx-qchunk>",
          "application/http; msgtype=request",
          chunked_req,
          Some(wrong),
          None,
          None,
        ),
      ),
    ]
    for pair in cases {
      let (good_rec, bad_rec) = pair
      let good = seg_fuzz_expect_ok(
        seg_fuzz_segment_reassemble(good_rec, 7, []),
        "algo=\{algo} good",
      )
      assert_eq(good.length(), 1)
      assert_eq(good[0].payload, good_rec.payload)
      assert_true(
        seg_fuzz_segment_reassemble(bad_rec, 7, [])
        is Err(@pipeline.PayloadDigestMismatch(_)),
      )
    }
  }
  // invalid and unsupported digest syntax
  let invalid_cases : Array[(@codec.WarcRecord, @codec.WarcRecord)] = [
    (
      seg_fuzz_make_http_record(
        "resource",
        "<urn:uuid:mx-inv-res>",
        "text/plain",
        payload,
        Some("sha256:!!!"),
        None,
        None,
      ),
      seg_fuzz_make_http_record(
        "resource",
        "<urn:uuid:mx-inv-res>",
        "text/plain",
        payload,
        Some("sha999:deadbeef"),
        None,
        None,
      ),
    ),
    (
      seg_fuzz_make_http_record(
        "response",
        "<urn:uuid:mx-inv-rhttp>",
        "application/http; msgtype=response",
        non_chunked_resp,
        Some("sha256:!!!"),
        None,
        None,
      ),
      seg_fuzz_make_http_record(
        "response",
        "<urn:uuid:mx-inv-rhttp>",
        "application/http; msgtype=response",
        non_chunked_resp,
        Some("sha999:deadbeef"),
        None,
        None,
      ),
    ),
    (
      seg_fuzz_make_http_record(
        "request",
        "<urn:uuid:mx-inv-qhttp>",
        "application/http; msgtype=request",
        non_chunked_req,
        Some("sha256:!!!"),
        None,
        None,
      ),
      seg_fuzz_make_http_record(
        "request",
        "<urn:uuid:mx-inv-qhttp>",
        "application/http; msgtype=request",
        non_chunked_req,
        Some("sha999:deadbeef"),
        None,
        None,
      ),
    ),
  ]
  for pair in invalid_cases {
    let (bad_syntax, unsupported) = pair
    assert_true(
      seg_fuzz_segment_reassemble(bad_syntax, 7, [])
      is Err(@pipeline.PayloadDigestMismatch(_)),
    )
    assert_true(
      seg_fuzz_segment_reassemble(unsupported, 7, [])
      is Err(@pipeline.PayloadDigestMismatch(_)),
    )
  }
  // truncated and revisit only require syntactically valid digests
  let trunc_bad = seg_fuzz_make_http_record(
    "resource",
    "<urn:uuid:mx-trunc>",
    "text/plain",
    payload,
    Some("sha256:!!!"),
    Some("length"),
    None,
  )
  assert_true(
    seg_fuzz_segment_reassemble(trunc_bad, 7, [])
    is Err(@pipeline.PayloadDigestMismatch(_)),
  )
  let trunc_wrong = seg_fuzz_make_http_record(
    "resource",
    "<urn:uuid:mx-trunc>",
    "text/plain",
    payload,
    Some(wrong_pd),
    Some("length"),
    None,
  )
  let _ = seg_fuzz_expect_ok(
    seg_fuzz_segment_reassemble(trunc_wrong, 7, []),
    "truncated wrong digest",
  )
  let rev_bad = seg_fuzz_make_http_record(
    "revisit",
    "<urn:uuid:mx-rev>",
    "application/http; msgtype=response",
    b"HTTP/1.1 304 Not Modified\r\n\r\n",
    Some("sha256:!!!"),
    None,
    None,
  )
  assert_true(
    seg_fuzz_segment_reassemble(rev_bad, 7, [])
    is Err(@pipeline.PayloadDigestMismatch(_)),
  )
  let rev_wrong = seg_fuzz_make_http_record(
    "revisit",
    "<urn:uuid:mx-rev>",
    "application/http; msgtype=response",
    b"HTTP/1.1 304 Not Modified\r\n\r\n",
    Some(wrong_pd),
    None,
    None,
  )
  let _ = seg_fuzz_expect_ok(
    seg_fuzz_segment_reassemble(rev_wrong, 7, []),
    "revisit wrong digest",
  )
  // malformed HTTP bodies without payload digest pass, with payload digest fail closed
  let bad_chunked_resp = b"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\nZZ\r\n"
  let bad_chunked_req = b"POST /matrix HTTP/1.1\r\nHost: example.org\r\nTransfer-Encoding: chunked\r\n\r\nZZ\r\n"
  let bad_cl_resp = b"HTTP/1.1 200 OK\r\nContent-Length: 10\r\n\r\nhello"
  let bad_cl_req = b"POST /matrix HTTP/1.1\r\nHost: example.org\r\nContent-Length: 10\r\n\r\nhello"
  let malformed_cases : Array[(String, String, Bytes)] = [
    ("response", "application/http; msgtype=response", bad_chunked_resp),
    ("request", "application/http; msgtype=request", bad_chunked_req),
    ("response", "application/http; msgtype=response", bad_cl_resp),
    ("request", "application/http; msgtype=request", bad_cl_req),
  ]
  for i, item in malformed_cases {
    let (warc_type, ct, raw) = item
    let no_pd = seg_fuzz_make_http_record(
      warc_type,
      "<urn:uuid:mx-mal-" + i.to_string() + ">",
      ct,
      raw,
      None,
      None,
      None,
    )
    let _ = seg_fuzz_expect_ok(
      seg_fuzz_segment_reassemble(no_pd, 7, []),
      "malformed HTTP without digest",
    )
    let with_pd = seg_fuzz_make_http_record(
      warc_type,
      "<urn:uuid:mx-mal-" + i.to_string() + ">",
      ct,
      raw,
      Some(wrong_pd),
      None,
      None,
    )
    assert_true(
      seg_fuzz_segment_reassemble(with_pd, 7, [])
      is Err(@pipeline.PayloadDigestMismatch(_)),
    )
  }
  // empty chunked 200 OK matrix
  let empty_chunked = b"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n"
  let empty_resp = seg_fuzz_make_http_record(
    "response",
    "<urn:uuid:mx-empty-resp>",
    "application/http; msgtype=response",
    empty_chunked,
    Some(empty_pd),
    None,
    None,
  )
  let empty_resp_no_pd = seg_fuzz_make_http_record(
    "response",
    "<urn:uuid:mx-empty-resp>",
    "application/http; msgtype=response",
    empty_chunked,
    None,
    None,
    None,
  )
  let _ = seg_fuzz_expect_ok(
    seg_fuzz_segment_reassemble(empty_resp_no_pd, 20, []),
    "empty chunked without digest",
  )
  assert_true(
    seg_fuzz_segment_reassemble(empty_resp, 20, [])
    is Err(@pipeline.PayloadDigestMismatch(_)),
  )
  let head_unseg = seg_fuzz_make_request_segments(
    "HEAD",
    "<urn:uuid:mx-head-unseg>",
    Some("<urn:uuid:mx-empty-resp>"),
    1000,
  )
  let connect_unseg = seg_fuzz_make_request_segments(
    "CONNECT",
    "<urn:uuid:mx-connect-unseg>",
    Some("<urn:uuid:mx-empty-resp>"),
    1000,
  )
  let get_unseg = seg_fuzz_make_request_segments(
    "GET",
    "<urn:uuid:mx-get-unseg>",
    Some("<urn:uuid:mx-empty-resp>"),
    1000,
  )
  let _ = seg_fuzz_expect_ok(
    seg_fuzz_segment_reassemble(empty_resp, 20, head_unseg),
    "empty chunked with HEAD",
  )
  let _ = seg_fuzz_expect_ok(
    seg_fuzz_segment_reassemble(empty_resp, 20, connect_unseg),
    "empty chunked with CONNECT",
  )
  assert_true(
    seg_fuzz_segment_reassemble(empty_resp, 20, get_unseg)
    is Err(@pipeline.PayloadDigestMismatch(_)),
  )
  let both_head_get : Array[@codec.WarcRecord] = []
  for r in head_unseg {
    both_head_get.push(r)
  }
  for r in get_unseg {
    both_head_get.push(r)
  }
  assert_true(
    seg_fuzz_segment_reassemble(empty_resp, 20, both_head_get)
    is Err(@pipeline.PayloadDigestMismatch(_)),
  )
  let both_head_connect : Array[@codec.WarcRecord] = []
  for r in head_unseg {
    both_head_connect.push(r)
  }
  for r in connect_unseg {
    both_head_connect.push(r)
  }
  let _ = seg_fuzz_expect_ok(
    seg_fuzz_segment_reassemble(empty_resp, 20, both_head_connect),
    "empty chunked with HEAD and CONNECT",
  )
  let head_seg = seg_fuzz_make_request_segments(
    "HEAD",
    "<urn:uuid:mx-head-seg>",
    Some("<urn:uuid:mx-empty-resp>"),
    10,
  )
  let connect_seg = seg_fuzz_make_request_segments(
    "CONNECT",
    "<urn:uuid:mx-connect-seg>",
    Some("<urn:uuid:mx-empty-resp>"),
    10,
  )
  let get_seg = seg_fuzz_make_request_segments(
    "GET",
    "<urn:uuid:mx-get-seg>",
    Some("<urn:uuid:mx-empty-resp>"),
    10,
  )
  assert_true(head_seg.length() > 1)
  assert_true(connect_seg.length() > 1)
  assert_true(get_seg.length() > 1)
  let _ = seg_fuzz_expect_ok(
    seg_fuzz_segment_reassemble(empty_resp, 20, head_seg),
    "empty chunked with segmented HEAD",
  )
  let _ = seg_fuzz_expect_ok(
    seg_fuzz_segment_reassemble(empty_resp, 20, connect_seg),
    "empty chunked with segmented CONNECT",
  )
  assert_true(
    seg_fuzz_segment_reassemble(empty_resp, 20, get_seg)
    is Err(@pipeline.PayloadDigestMismatch(_)),
  )
  // request -> response direction (only request carries WARC-Concurrent-To)
  let head_reverse_unseg = seg_fuzz_make_request_segments(
    "HEAD",
    "<urn:uuid:mx-head-rev-unseg>",
    Some("<urn:uuid:mx-empty-resp>"),
    1000,
  )
  let head_reverse_seg = seg_fuzz_make_request_segments(
    "HEAD",
    "<urn:uuid:mx-head-rev-seg>",
    Some("<urn:uuid:mx-empty-resp>"),
    10,
  )
  let _ = seg_fuzz_expect_ok(
    seg_fuzz_segment_reassemble(empty_resp, 20, head_reverse_unseg),
    "reverse HEAD unsegmented",
  )
  let _ = seg_fuzz_expect_ok(
    seg_fuzz_segment_reassemble(empty_resp, 20, head_reverse_seg),
    "reverse HEAD segmented",
  )
  let connect_reverse_seg = seg_fuzz_make_request_segments(
    "CONNECT",
    "<urn:uuid:mx-connect-rev-seg>",
    Some("<urn:uuid:mx-empty-resp>"),
    10,
  )
  let _ = seg_fuzz_expect_ok(
    seg_fuzz_segment_reassemble(empty_resp, 20, connect_reverse_seg),
    "reverse CONNECT segmented",
  )
  // CONNECT non-2xx and bodiless statuses
  let connect_404 = seg_fuzz_make_http_record(
    "response",
    "<urn:uuid:mx-empty-resp>",
    "application/http; msgtype=response",
    b"HTTP/1.1 404 Not Found\r\nTransfer-Encoding: chunked\r\n\r\n",
    Some(empty_pd),
    None,
    None,
  )
  assert_true(
    seg_fuzz_segment_reassemble(connect_404, 20, connect_unseg)
    is Err(@pipeline.PayloadDigestMismatch(_)),
  )
  let resp_204 = seg_fuzz_make_http_record(
    "response",
    "<urn:uuid:mx-empty-resp>",
    "application/http; msgtype=response",
    b"HTTP/1.1 204 No Content\r\nTransfer-Encoding: chunked\r\n\r\n",
    Some(empty_pd),
    None,
    None,
  )
  let _ = seg_fuzz_expect_ok(
    seg_fuzz_segment_reassemble(resp_204, 20, []),
    "204 empty chunked",
  )
  let resp_304 = seg_fuzz_make_http_record(
    "response",
    "<urn:uuid:mx-empty-resp>",
    "application/http; msgtype=response",
    b"HTTP/1.1 304 Not Modified\r\nTransfer-Encoding: chunked\r\n\r\n",
    Some(empty_pd),
    None,
    None,
  )
  let _ = seg_fuzz_expect_ok(
    seg_fuzz_segment_reassemble(resp_304, 20, []),
    "304 empty chunked",
  )
  // missing or non-request concurrent target fails closed
  let missing_target = seg_fuzz_make_http_record(
    "response",
    "<urn:uuid:mx-empty-resp>",
    "application/http; msgtype=response",
    empty_chunked,
    Some(empty_pd),
    None,
    Some("<urn:uuid:mx-missing>"),
  )
  assert_true(
    seg_fuzz_segment_reassemble(missing_target, 20, [])
    is Err(@pipeline.PayloadDigestMismatch(_)),
  )
  let non_request = @codec.build_resource(
    record_id="<urn:uuid:mx-non-request>",
    date="2026-12-24T00:00:00Z",
    target_uri="https://example.org/matrix",
    content_type="text/plain",
    b"not a request",
  )
  let non_request_target = seg_fuzz_make_http_record(
    "response",
    "<urn:uuid:mx-empty-resp>",
    "application/http; msgtype=response",
    empty_chunked,
    Some(empty_pd),
    None,
    Some("<urn:uuid:mx-non-request>"),
  )
  assert_true(
    seg_fuzz_segment_reassemble(non_request_target, 20, [non_request])
    is Err(@pipeline.PayloadDigestMismatch(_)),
  )
  let invalid_head = seg_fuzz_make_http_record(
    "request",
    "<urn:uuid:mx-invalid-head>",
    "application/http; msgtype=request",
    b"not http",
    None,
    None,
    Some("<urn:uuid:mx-empty-resp>"),
  )
  assert_true(
    seg_fuzz_segment_reassemble(empty_resp, 20, [invalid_head])
    is Err(@pipeline.PayloadDigestMismatch(_)),
  )
  // truncated empty chunked response skips digest verification
  let trunc_empty = seg_fuzz_make_http_record(
    "response",
    "<urn:uuid:mx-trunc-empty>",
    "application/http; msgtype=response",
    empty_chunked,
    Some(empty_pd),
    Some("length"),
    None,
  )
  let _ = seg_fuzz_expect_ok(
    seg_fuzz_segment_reassemble(trunc_empty, 20, []),
    "truncated empty chunked",
  )
}
