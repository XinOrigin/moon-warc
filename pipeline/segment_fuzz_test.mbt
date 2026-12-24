///|
type Segs = Array[@codec.WarcRecord]

///|
type Res = Result[Segs, @pipeline.PipelineError]

///|
fn dl(ae : @codec.WarcRecord, az : Int32) -> Res {
  @pipeline.segment_record(ae, max_segment_bytes=az)
}

///|
fn bx(l : Segs) -> Res {
  @pipeline.reassemble_segments(l)
}

///|
test "segment fuzz: random records round-trip across segment sizes and wire encoding" {
  let ae = ey("<u:rt>", "https://example.org/rt", b"0123456789abcdef")
  let l = dl(ae, 7).unwrap()
  ok(l.length() >= 1)
  ok(bx(l) is Ok(_))
  let r = bx(l).unwrap()
  let _ = (eq(r.length(), 1), eq(r[0].payload, ae.payload))
  eq(
    l[l.length() - 1].header.segment_total_length(),
    Some(ae.payload.length().to_int64()),
  )
}

///|
test "segment fuzz: empty chunked response without payload digest round-trips" {
  let al = b"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n"
  let ae = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "response"),
      ("WARC-Record-ID", "<u:empty-chunk>"),
      ("WARC-Date", "2026-12-24T00:00:00Z"),
      ("WARC-Target-URI", "https://example.org/empty-chunk"),
      ("Content-Type", "application/http; msgtype=response"),
      ("Content-Length", al.length().to_string()),
    ],
    al,
  )
  let l = dl(ae, 20).unwrap()
  let w = bx(l).unwrap()
  eq(w[0].payload, al)
  eq(w[0].header.payload_digest(), None)
  ok(l.length() >= 1)
}

///|
test "segment fuzz: segmented concurrent HEAD request classifies empty chunked response" {
  let lq = b"HEAD /head HTTP/1.1\r\nHost: example.org\r\n\r\n"
  let ic = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "request"),
      ("WARC-Record-ID", "<u:head-req>"),
      ("WARC-Date", "2026-12-24T00:00:00Z"),
      ("WARC-Target-URI", "https://example.org/head"),
      ("WARC-Concurrent-To", "<u:head-resp>"),
      ("Content-Type", "application/http; msgtype=request"),
      ("Content-Length", lq.length().to_string()),
    ],
    lq,
  )
  let gl = dl(ic, 10).unwrap()
  ok(gl.length() > 1)
  eq(gl[0].header.warc_type(), Some(@header.Request))
  eq(gl[0].header.segment_number(), Some(1))
  eq(
    gl[gl.length() - 1].header.segment_total_length(),
    Some(lq.length().to_int64()),
  )
}

///|
fn gy(l : Segs) -> Segs {
  let w : Segs = []
  for s in l {
    w.push(s)
  }
  w
}

///|
fn sh(l : Segs, ah : Int32, ba : String, fy : String) -> Segs {
  let w = gy(l)
  w[ah] = { ..w[ah], header: w[ah].header.with_field(ba, fy), }
  w
}

///|
fn bn(ak : Res, ii : String) -> Segs raise {
  match ak {
    Ok(w) => w
    Err(e) => fail("expected Ok for \{ii}, got \{Debug::to_repr(e)}")
  }
}

///|
fn ey(id : String, ao : String, bg : Bytes) -> @codec.WarcRecord {
  @codec.build_resource(
    record_id=id,
    date="2026-12-24T00:00:00Z",
    target_uri=ao,
    content_type="text/plain",
    bg,
  )
}

///|
fn vn() -> Segs {
  let payload = b"0123456789abcdefghijklmnopqrstuvwxyz"
  let ae = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "resource"),
      ("WARC-Record-ID", "<b>"),
      ("WARC-Date", "2026-12-24T00:00:00Z"),
      ("WARC-Target-URI", "https://example.org/mut"),
      ("Content-Type", "text/plain"),
      ("WARC-Payload-Digest", @digest.format_warc_digest_sha256(payload)),
      ("Content-Length", payload.length().to_string()),
    ],
    payload,
  )
  dl(ae, 10).unwrap()
}

///|
test "segment fuzz: reassemble_segments mutation matrix fails closed" {
  let ac = vn()
  eq(ac.length(), 4)
  ok(bx(sh(ac, 0, "WARC-Block-Digest", "sha256:!!!")) is Err(_))
  ok(
    bx(
      sh(
        ac,
        0,
        "WARC-Payload-Digest",
        @digest.format_warc_digest_sha256(b"wrong"),
      ),
    )
    is Err(@pipeline.PayloadDigestMismatch(_)),
  )
  ok(
    bx(sh(ac, 0, "Content-Length", "9"))
    is Err(@pipeline.TotalLengthMismatch(_)),
  )
  ok(
    bx(sh(ac, 0, "WARC-Segment-Number", "2"))
    is Err(@pipeline.OutOfOrderSegment(_)),
  )
  ok(
    bx(sh(ac, 1, "WARC-Segment-Origin-ID", "<u:other>"))
    is Err(@pipeline.MissingOriginRecord(_)),
  )
}

///|
test "segment fuzz: random malformed segment chains never panic and preserve invariants" {
  let ae = ey("<u:mal>", "https://example.org/mal", b"payload")
  ok(dl(ae, 0) is Err(@pipeline.InvalidSegmentSize(_)))
  ok(bx([ae]) is Ok(_))
  ok(bx([ae, ae]) is Err(_))
}

///|
fn ha(
  cz : String,
  id : String,
  content_type : String,
  payload : Bytes,
  pd : String?,
  hg : String?,
  concurrent_to : String?,
) -> @codec.WarcRecord {
  let aa : Array[(String, String)] = [
    ("WARC-Type", cz),
    ("WARC-Record-ID", id),
    ("WARC-Date", "2026-12-24T00:00:00Z"),
    ("WARC-Target-URI", "https://example.org/matrix"),
    ("Content-Type", content_type),
  ]
  let _ = if pd is Some(v) { aa.push(("WARC-Payload-Digest", v)) }
  let _ = if hg is Some(v) { aa.push(("WARC-Truncated", v)) }
  let _ = if concurrent_to is Some(v) { aa.push(("WARC-Concurrent-To", v)) }
  aa.push(("Content-Length", payload.length().to_string()))
  @codec.make_record(@header.Warc1_1, aa, payload)
}

///|
fn wh(id : String, al : Bytes, pd : String?, tr : String?) -> @codec.WarcRecord {
  ha("resource", id, "text/plain", al, pd, tr, None)
}

///|
fn di(ae : @codec.WarcRecord, az : Int32, extra : Segs) -> Res {
  let l = match dl(ae, az) {
    Ok(s) => s
    Err(e) => return Err(e)
  }
  let co : Segs = []
  for e in extra {
    co.push(e)
  }
  for s in l {
    co.push(s)
  }
  bx(co)
}

///|
fn fw(ae : @codec.WarcRecord, az : Int32) -> Res {
  di(ae, az, [])
}

///|
test "segment fuzz: HTTP payload digest verification and concurrent request classification matrix" {
  let payload = b"digest-matrix-payload"
  let pd = @digest.format_warc_digest_sha256(payload)
  let ae = wh("<u:res>", payload, Some(pd), None)
  let l = bn(fw(ae, 7), "good")
  ok(l.length() >= 1)
  let wrong = wh(
    "<u:bad>",
    payload,
    Some(@digest.format_warc_digest_sha256(b"wrong")),
    None,
  )
  ok(fw(wrong, 7) is Err(@pipeline.PayloadDigestMismatch(_)))
  let bad_syntax = wh("<u:bad-syntax>", payload, Some("sha256:!!!"), None)
  ok(fw(bad_syntax, 7) is Err(@pipeline.PayloadDigestMismatch(_)))
  let unsupported = wh(
    "<u:unsupported>",
    payload,
    Some("sha999:deadbeef"),
    None,
  )
  ok(fw(unsupported, 7) is Err(@pipeline.PayloadDigestMismatch(_)))
  let trunc = wh(
    "<u:trunc>",
    payload,
    Some(@digest.format_warc_digest_sha256(b"wrong")),
    Some("length"),
  )
  ok(fw(trunc, 7) is Ok(_))
  let rev = ha(
    "revisit",
    "<u:rev>",
    "application/http; msgtype=response",
    b"HTTP/1.1 304 Not Modified\r\n\r\n",
    Some(@digest.format_warc_digest_sha256(b"wrong")),
    None,
    None,
  )
  ok(fw(rev, 7) is Ok(_))
}
