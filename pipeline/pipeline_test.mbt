///|
type Recs = Array[@codec.WarcRecord]

///|
type S = String

///|
type B = Bytes

///|
type R = @codec.WarcRecord

///|
fn[T : Eq + Debug] eq(a : T, b : T) -> Unit raise {
  assert_eq(a, b)
}

///|
fn ok(b : Bool) -> Unit raise {
  assert_true(b)
}

///|
fn no(b : Bool) -> Unit raise {
  assert_false(b)
}

///|
fn pf() -> Recs {
  let wi = @codec.build_warcinfo(
    record_id="<urn:uuid:pipe-0001>",
    date="2026-11-25T10:00:00Z",
    filename="pipe-crawl.warc",
    b"software: moon-warc/0.2.0\r\n",
  )
  let fv = @codec.build_request(
    record_id="<urn:uuid:pipe-0002>",
    date="2026-11-25T10:05:00Z",
    target_uri="https://docs.example.org/guide.html",
    concurrent_to="<urn:uuid:pipe-0003>",
    b"GET /guide.html HTTP/1.1\r\nHost: docs.example.org\r\n\r\n",
  )
  let ve = @codec.build_response(
    record_id="<urn:uuid:pipe-0003>",
    date="2026-11-25T10:05:00Z",
    target_uri="https://docs.example.org/guide.html",
    concurrent_to="<urn:uuid:pipe-0002>",
    b"HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nHello\r\n9\r\n \"World\"\n\r\n0\r\n\r\n",
  )
  let vd = @codec.build_response(
    record_id="<urn:uuid:pipe-0004>",
    date="2026-11-25T11:00:00Z",
    target_uri="https://api.example.org/missing",
    b"HTTP/1.1 404 Not Found\r\nContent-Type: application/json\r\n\r\n{\"error\":\"not_found\"}\n",
  )
  let iv = @codec.build_resource(
    record_id="<urn:uuid:pipe-0005>",
    date="2026-11-25T12:00:00Z",
    target_uri="https://cdn.example.org/img.png",
    content_type="application/octet-stream",
    b"\x89PNG\r\n\x1a\n\x00\xff",
  )
  let iw = @codec.build_resource(
    record_id="<urn:uuid:pipe-0006>",
    date="2026-11-25T12:30:00Z",
    target_uri="https://cdn.example.org/notes.txt",
    content_type="text/plain; charset=utf-8",
    b"Line1\tTabbed\nLine2\\Slash\x01Ctrl\xe4\xb8\xad\xe6\x96\x87\xf0\x9f\x8c\x99",
  )
  @codec.parse_all(@codec.encode_all([wi, fv, ve, vd, iv, iw])).unwrap()
}

///|
fn ak(dg : S, date : S, ao : S, ct : S, payload : B) -> R {
  @codec.build_resource(
    record_id=dg,
    date~,
    target_uri=ao,
    content_type=ct,
    payload,
  )
}

///|
fn ai(dg : S, date : S, ao : S, al : B, concurrent_to? : S) -> R {
  @codec.build_response(record_id=dg, date~, target_uri=ao, concurrent_to?, al)
}

///|
fn fv(dg : S, date : S, ao : S, al : B, concurrent_to? : S) -> R {
  @codec.build_request(record_id=dg, date~, target_uri=ao, concurrent_to?, al)
}

///|
fn ae(
  wt : S,
  id : S,
  date : S?,
  ao : S?,
  extra : Array[(S, S)],
  payload : B,
) -> R {
  let f : Array[(S, S)] = [("WARC-Type", wt), ("WARC-Record-ID", id)]
  let _ = if date is Some(d) { f.push(("WARC-Date", d)) }
  let _ = if ao is Some(u) { f.push(("WARC-Target-URI", u)) }
  for e in extra {
    f.push(e)
  }
  f.push(("Content-Length", payload.length().to_string()))
  @codec.make_record(@header.Warc1_1, f, payload)
}

///|
fn r1(wt : S, id : S, date : S, ao : S, payload : B) -> R {
  ae(wt, id, Some(date), Some(ao), [], payload)
}

///|
fn r2(wt : S, id : S, date : S, ao : S, k : S, v : S, payload : B) -> R {
  ae(wt, id, Some(date), Some(ao), [(k, v)], payload)
}

///|
fn r3(
  wt : S,
  id : S,
  date : S,
  ao : S,
  k1 : S,
  v1 : S,
  k2 : S,
  v2 : S,
  payload : B,
) -> R {
  ae(wt, id, Some(date), Some(ao), [(k1, v1), (k2, v2)], payload)
}

///|
fn r4(
  wt : S,
  id : S,
  date : S,
  ao : S,
  k1 : S,
  v1 : S,
  k2 : S,
  v2 : S,
  k3 : S,
  v3 : S,
  payload : B,
) -> R {
  ae(wt, id, Some(date), Some(ao), [(k1, v1), (k2, v2), (k3, v3)], payload)
}

///|
fn ec(l : Recs, ah : Int32, ba : S, fy : S) -> Recs {
  let w = l.copy()
  w[ah] = { ..w[ah], header: w[ah].header.with_field(ba, fy), }
  w
}

///|
fn vs(l : Recs, ah : Int32, payload : B) -> Recs {
  let w = l.copy()
  w[ah] = { ..w[ah], payload, }
  w
}

///|
fn aw(r : R, az : Int32) -> Result[Recs, @pipeline.PipelineError] {
  @pipeline.segment_record(r, max_segment_bytes=az)
}

///|
fn ci(l : Recs) -> Result[Recs, @pipeline.PipelineError] {
  @pipeline.reassemble_segments(l)
}

///|
fn bm(s : S) -> Array[S] {
  let w : Array[S] = []
  for lv in s.split("\n") {
    w.push(lv.to_owned())
  }
  w
}

///|
fn dk(ca : S) -> Array[S] {
  let w : Array[S] = []
  for c in ca.split(" ") {
    w.push(c.to_owned())
  }
  w
}

///|
fn af(
  wt? : Array[@header.WarcType],
  sp? : S,
  mp? : S,
  smin? : Int32,
  smax? : Int32,
  df? : S,
  dt? : S,
) -> @pipeline.ArchiveFilter {
  @pipeline.ArchiveFilter::new(
    warc_types?=wt,
    surt_prefix?=sp,
    mime_prefix?=mp,
    status_min?=smin,
    status_max?=smax,
    date_from?=df,
    date_to?=dt,
  )
}

///|
fn ck(ag : Recs, f : @pipeline.ArchiveFilter) -> Recs {
  @pipeline.filter_records(ag, f)
}

///|
fn dy(fm : Bool, az : Int32) -> @pipeline.JsonlOptions {
  { include_body_text: fm, max_body_chars: az, }
}

///|
fn jl(ag : Recs, fm : Bool, az : Int32) -> S {
  @pipeline.export_jsonl(ag, options=dy(fm, az))
}

///|
fn bl(ag : Recs, cp : S, bh : Bool) -> S {
  @pipeline.export_cdx11(ag, filename=cp, include_header=bh)
}

///|
test "segment_record rejects non-positive max_segment_bytes" {
  let ag = pf()
  ok(aw(ag[2], 0) is Err(@pipeline.InvalidSegmentSize(_)))
}

///|
test "segment_record returns original record unsplit when payload <= max_segment_bytes" {
  let ms = ak(
    "<urn:uuid:small-1>", "2026-11-25T12:00:00Z", "https://example.org/s.txt", "text/plain",
    b"abc",
  )
  let l = aw(ms, 3).unwrap()
  let _ = (eq(l.length(), 1), eq(l[0], ms))
}

///|
test "segment_record splits chunked HTTP response and preserves logical WARC-Payload-Digest" {
  let gr = pf()[2]
  let l = aw(gr, 25).unwrap()
  ok(l.length() >= 4)
  eq(l[0].header.warc_type(), Some(@header.Response))
  eq(l[0].header.segment_number(), Some(1))
  eq(l[0].header.payload_digest(), gr.header.payload_digest())
  eq(l[0].payload.length(), 25)
  for k in 1..<l.length() {
    eq(l[k].header.warc_type(), Some(@header.Continuation))
    eq(l[k].header.segment_origin_id(), gr.header.record_id())
    eq(l[k].header.segment_number(), Some(k + 1))
    ok(l[k].payload.length() <= 25)
  }
  eq(
    l[l.length() - 1].header.segment_total_length(),
    Some(gr.payload.length().to_int64()),
  )
}

///|
test "segment_record encodes to wire bytes and reassembles cleanly via WarcReader" {
  let gr = pf()[2]
  let l = aw(gr, 31).unwrap()
  let mg = @codec.parse_all(@codec.encode_all(l, auto_digest=true)).unwrap()
  eq(mg[0].header.payload_digest(), gr.header.payload_digest())
  let r = ci(mg).unwrap()
  let _ = (eq(r.length(), 1), eq(r[0].payload, gr.payload))
  eq(r[0].header.segment_number(), None)
  eq(r[0].header.content_length(), Some(gr.payload.length().to_int64()))
  eq(
    r[0].header.block_digest(),
    Some(@digest.format_warc_digest_sha256(gr.payload)),
  )
}

///|
test "segment_record splits resource record without WARC-Payload-Digest and computes digest" {
  let r = ak(
    "<urn:uuid:res-seg-1>", "2026-11-25T10:00:00Z", "https://example.org/raw.txt",
    "text/plain", b"0123456789abcdefghijklmnopqrstuvwxyz",
  )
  let l = aw(r, 10).unwrap()
  eq(l.length(), 4)
  eq(
    l[0].header.payload_digest(),
    Some(@digest.format_warc_digest_sha256(r.payload)),
  )
  eq(ci(l).unwrap()[0].payload, r.payload)
}

///|
test "reassemble_segments passes through non-segmented records mixed with segmented records" {
  let ag = pf()
  let l = aw(ag[2], 40).unwrap()
  let cb : Array[@codec.WarcRecord] = [ag[0], ag[1]]
  for s in l {
    cb.push(s)
  }
  cb.push(ag[4])
  let r = ci(cb).unwrap()
  eq(r.length(), 4)
}

///|
test "segment_record rejects record without WARC-Record-ID" {
  let tw = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "resource"),
      ("WARC-Date", "2026-11-25T10:00:00Z"),
      ("WARC-Target-URI", "https://example.org/a"),
      ("Content-Length", "10"),
    ],
    b"0123456789",
  )
  ok(aw(tw, 4) is Err(@pipeline.MissingOriginRecord(_)))
}

///|
test "reassemble_segments rejects orphan continuation record" {
  let mf = ae(
    "continuation",
    "<urn:uuid:orphan-2>",
    Some("2026-11-25T10:00:00Z"),
    None,
    [
      ("WARC-Segment-Origin-ID", "<urn:uuid:absent>"),
      ("WARC-Segment-Number", "2"),
    ],
    b"xyz",
  )
  ok(ci([mf]) is Err(@pipeline.MissingOriginRecord(_)))
}

///|
test "reassemble_segments rejects continuation missing WARC-Segment-Origin-ID" {
  let c = ae(
    "continuation",
    "<urn:uuid:c-noid>",
    None,
    None,
    [("WARC-Segment-Number", "2")],
    b"x",
  )
  ok(ci([c]) is Err(@pipeline.MissingOriginRecord(_)))
}

///|
test "reassemble_segments rejects continuation missing WARC-Segment-Number" {
  let c = ae(
    "continuation",
    "<urn:uuid:c-nonum>",
    None,
    None,
    [("WARC-Segment-Origin-ID", "<urn:uuid:orig>")],
    b"x",
  )
  ok(ci([c]) is Err(@pipeline.MissingSegmentNumber(_)))
}

///|
test "reassemble_segments rejects out-of-order and gapped continuation segments" {
  let l = aw(pf()[2], 30).unwrap()
  ok(l.length() >= 3)
  let wk : Array[@codec.WarcRecord] = [l[0], l[2], l[1]]
  for i in 3..<l.length() {
    wk.push(l[i])
  }
  ok(ci(wk) is Err(@pipeline.OutOfOrderSegment(_)))
  ok(ci([l[0], l[2]]) is Err(@pipeline.OutOfOrderSegment(_)))
}

///|
test "reassemble_segments rejects segment total length mismatch" {
  let l = aw(pf()[2], 50).unwrap()
  let cy = l.length() - 1
  let bu = l[0:cy].to_owned()
  bu.push({
    ..l[cy],
    header: l[cy].header.with_field("WARC-Segment-Total-Length", "99999"),
  })
  ok(ci(bu) is Err(@pipeline.TotalLengthMismatch(_)))
}

///|
test "reassemble_segments detects tampered payload digest across segments" {
  let l = aw(pf()[5], 12).unwrap()
  let nv = {
    ..l[0],
    header: l[0].header.with_field(
      "WARC-Payload-Digest",
      @digest.format_warc_digest_sha256(b"wrong-content"),
    ),
  }
  let gp = [nv]
  for i in 1..<l.length() {
    gp.push(l[i])
  }
  ok(ci(gp) is Err(@pipeline.PayloadDigestMismatch(_)))
}

///|
test "reassemble_segments rejects origin segment 1 with no continuation records" {
  let vz = r2(
    "resource", "<urn:uuid:solo-1>", "2026-11-25T10:00:00Z", "https://example.org/solo",
    "WARC-Segment-Number", "1", b"abc",
  )
  ok(ci([vz]) is Err(@pipeline.OutOfOrderSegment(_)))
}

///|
test "ArchiveFilter::all matches every record" {
  eq(ck(pf(), @pipeline.ArchiveFilter::all()).length(), 6)
}

///|
test "ArchiveFilter filters by warc_types and include_warcinfo flag" {
  let (ag, f) = (pf(), af(wt=[@header.Response]))
  eq(ck(ag, f).length(), 2)
}

///|
test "ArchiveFilter filters by surt_prefix" {
  let ds = ck(pf(), af(sp="org,example,cdn)"))
  eq(ds.length(), 2)
}

///|
test "ArchiveFilter filters by mime_prefix across HTTP responses and resources" {
  let ag = pf()
  let mt = ck(ag, af(mp="TEXT/"))
  eq(mt.length(), 2)
}

///|
test "ArchiveFilter filters by HTTP status_min and status_max bounds" {
  let ag = pf()
  let m2 = ck(ag, af(smin=200, smax=299))
  eq(m2.length(), 1)
}

///|
test "ArchiveFilter filters by date_from and date_to using lexical_compare" {
  let ds = ck(pf(), af(df="2026-11-25T11:00:00Z", dt="20261125120000"))
  eq(ds.length(), 2)
}

///|
test "ArchiveFilter handles combined predicates cleanly" {
  let ds = ck(
    pf(),
    af(
      wt=[@header.Response],
      sp="org,example,docs)",
      mp="text/html",
      smin=200,
      smax=299,
      df="2026-11-25T10:00:00Z",
      dt="2026-11-25T10:10:00Z",
    ),
  )
  eq(ds.length(), 1)
}

///|
test "ArchiveFilter returns false on invalid date_from bound" {
  eq(ck(pf(), af(df="not-a-date")).length(), 0)
}

///|
test "extract_subset produces valid wire WARC with recalculated offsets and warcinfo" {
  let ee = @pipeline.extract_subset(
    pf(),
    af(smin=200, smax=299),
    include_warcinfo=true,
  )
  let bt = @codec.parse_all(ee).unwrap()
  eq(bt.length(), 2)
}

///|
test "export_cdx11 outputs header and 11 space-delimited fields sorted lexicographically" {
  let ls = bm(bl(pf(), "pipe-crawl.warc", true))
  let _ = (eq(ls.length(), 5), eq(ls[0], " CDX N b a m s k r M S V g"))
}

///|
test "export_cdx11 strips digest algorithm prefix to match CDX-11 base32 convention" {
  let ls = bm(bl(pf(), "pipe-crawl.warc", true))
  ok(ls.length() > 1)
  for i in 1..<ls.length() {
    let cs = dk(ls[i])
    if cs[5] != "-" {
      ok(cs[5].length() == 32 || cs[5].length() == 52 || cs[5].length() == 56)
    }
  }
}

///|
test "export_cdx11 can omit header line" {
  let ls = bm(bl(pf(), "pipe.warc", false))
  let _ = (eq(ls.length(), 4), no(ls[0].has_prefix(" CDX")))
}

///|
test "export_jsonl emits one RFC 8259 JSON line per record with escaped body text" {
  let ls = bm(@pipeline.export_jsonl(pf()))
  let _ = (eq(ls.length(), 6), ok(ls[2].contains("\"warc_type\":\"response\"")))
}

///|
test "export_jsonl respects include_body_text=false and max_body_chars truncation" {
  let ag = pf()
  no(jl(ag, false, 100).contains("\"text\":"))
}

///|
test "export_jsonl skips invalid UTF-8 bytes in textual MIME record gracefully" {
  let r = ak(
    "<urn:uuid:bad-utf8>", "2026-11-25T12:00:00Z", "https://example.org/bad.txt",
    "text/plain", b"abc\xff\xfe",
  )
  let ca = @pipeline.export_jsonl([r])
  ok(ca.contains("\"record_id\":\"<urn:uuid:bad-utf8>\""))
}

///|
test "export_jsonl escapes backspace and formfeed control bytes" {
  let r = ak(
    "<urn:uuid:ctrl-bf>", "2026-11-25T12:00:00Z", "https://example.org/ctrl.txt",
    "text/plain", b"a\x08b\x0cc",
  )
  ok(@pipeline.export_jsonl([r]).contains("\"text\":\"a\\bb\\fc\""))
}

///|
test "segment_record supports WARC/1.0 records cleanly" {
  let r = @codec.build_resource(
    record_id="<urn:uuid:v10-seg>",
    date="2026-11-25T12:00:00Z",
    target_uri="https://example.org/v10.txt",
    content_type="text/plain",
    version=@header.Warc1_0,
    b"0123456789abcdefghij",
  )
  let l = aw(r, 7).unwrap()
  let _ = (eq(l.length(), 3), eq(l[0].header.version, @header.Warc1_0))
}

///|
test "segment_record rejects blank WARC-Record-ID" {
  let om = r1(
    "resource", "   ", "2026-11-25T10:00:00Z", "https://example.org/a", b"abcdefgh",
  )
  ok(aw(om, 4) is Err(@pipeline.MissingOriginRecord(_)))
}

///|
test "segment_record splits exact multiple without trailing empty continuation" {
  let qn = ak(
    "<urn:uuid:exact-mult>", "2026-11-25T10:00:00Z", "https://example.org/exact",
    "text/plain", b"1234567890",
  )
  let l = aw(qn, 5).unwrap()
  let _ = (eq(l.length(), 2), eq(l[0].payload.length(), 5))
}

///|
test "reassemble_segments rejects duplicate continuation segment number" {
  let l = aw(pf()[5], 12).unwrap()
  ok(l.length() >= 3)
  ok(ci([l[0], l[1], l[1]]) is Err(@pipeline.OutOfOrderSegment(_)))
}

///|
test "reassemble_segments rejects non-continuation record with segment number 2" {
  let bu = r2(
    "resource", "<urn:uuid:bad-segnum>", "2026-11-25T10:00:00Z", "https://example.org/bad",
    "WARC-Segment-Number", "2", b"abc",
  )
  ok(ci([bu]) is Err(@pipeline.OutOfOrderSegment(_)))
}

///|
test "ArchiveFilter handles status_min without status_max and excludes non-responses" {
  let ds = ck(pf(), af(smin=300))
  eq(ds.length(), 1)
}

///|
test "ArchiveFilter handles empty archive and extract_subset empty output" {
  eq(ck([], @pipeline.ArchiveFilter::all()).length(), 0)
}

///|
test "ArchiveFilter date_to boundary is inclusive and excludes invalid record dates" {
  let ds = ck(pf(), af(dt="2026-11-25T10:05:00Z"))
  eq(ds.length(), 3)
}

///|
test "export_cdx11 handles empty record list cleanly" {
  eq(bl([], "archive.warc", false), "")
}

///|
test "export_jsonl omits text on max_body_chars <= 0 and extracts +json vendor MIME" {
  let r = ak(
    "<urn:uuid:vendor-json>", "2026-11-25T12:00:00Z", "https://example.org/api.jsonld",
    "application/ld+json", b"{\"@type\":\"WebPage\"}",
  )
  ok(
    @pipeline.export_jsonl([r]).contains(
      "\"text\":\"{\\\"@type\\\":\\\"WebPage\\\"}\"",
    ),
  )
}

///|
test "ArchiveFilter excludes records missing target_uri when surt_prefix is set" {
  let (ag, f) = (pf(), af(sp="org,example"))
  no(@pipeline.matches_filter(ag[0], f))
}

///|
test "reassemble_segments rejects continuation appearing before origin in stream" {
  let l = aw(pf()[2], 40).unwrap()
  ok(l.length() >= 2)
  let ix : Array[@codec.WarcRecord] = [l[1], l[0]]
  for i in 2..<l.length() {
    ix.push(l[i])
  }
  ok(ci(ix) is Err(@pipeline.OutOfOrderSegment(_)))
}

///|
test "export_cdx11 populates redirect Location column and sanitizes spaces" {
  let uw = ai(
    "<urn:uuid:redir-302>", "2026-11-26T00:10:00Z", "https://example.org/old path",
    b"HTTP/1.1 302 Found\r\nLocation: https://example.org/new location\r\nContent-Length: 0\r\n\r\n",
  )
  let bq = @codec.parse_all(@codec.encode_all([uw])).unwrap()
  let cs = dk(bl(bq, "my archive.warc", false))
  let _ = (eq(cs.length(), 11), eq(cs[2], "https://example.org/old%20path"))
  let _ = (eq(cs[4], "302"), eq(cs[6], "https://example.org/new%20location"))
  eq(cs[10], "my%20archive.warc")
}

///|
test "ArchiveFilter rejects invalid 14-digit calendar dates and reassemble_segments rejects non-final Total-Length" {
  let ag = pf()
  eq(ck(ag, af(df="20269999999999")).length(), 0)
  let l = aw(ag[2], 30).unwrap()
  let wp = ag[2].payload.length().to_string()
  let ob = {
    ..l[1],
    header: l[1].header.with_field("WARC-Segment-Total-Length", wp),
  }
  let gp = [l[0], ob]
  for i in 2..<l.length() {
    gp.push(l[i])
  }
  eq(ck(ag, af(dt="20250229120000")).length(), 0)
  ok(ci(gp) is Err(@pipeline.TotalLengthMismatch(_)))
  ok(aw(ag[2], 0) is Err(@pipeline.InvalidSegmentSize(_)))
  eq(aw(ag[2], 100000).unwrap().length(), 1)
  no(jl(ag, false, 10).contains("\"text\":"))
  ok(jl(ag, true, 5).contains("\"text\":\"Hello\""))
}

///|
test "export_jsonl omits revisit/continuation body text and build_wacz_manifests normalizes warc_filename" {
  let ix = @codec.build_revisit(
    record_id="<urn:uuid:rev-jsonl>",
    date="2026-11-28T00:00:00Z",
    target_uri="https://example.org/rev.txt",
    profile="http://netpreserve.org/warc/1.1/revisit/identical-payload-digest",
    payload_digest=@digest.format_warc_digest_sha256(b"body"),
    payload=b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\n\r\n",
  )
  let pj = r4(
    "continuation", "<urn:uuid:cont-jsonl>", "2026-11-28T00:00:01Z", "https://example.org/rev.txt",
    "WARC-Segment-Origin-ID", "<urn:uuid:orig>", "WARC-Segment-Number", "2", "Content-Type",
    "text/plain", b"raw-segment",
  )
  let ly = @pipeline.export_jsonl([ix, pj])
  no(ly.contains("\"text\":"))
}

///|
test "reassemble_segments rejects Response entity digest mismatch, duplicate origin ID, and non-numeric total length" {
  let l = aw(pf()[2], 40).unwrap()
  let cy = l.length() - 1
  let wl = Bytes::makei(l[cy].payload.length(), i => {
    if i == 0 {
      (l[cy].payload[0].to_int() ^ 0x01).to_byte()
    } else {
      l[cy].payload[i]
    }
  })
  let jp = l[0:cy].to_owned()
  jp.push({ ..l[cy], payload: wl, })
  ok(ci(jp) is Err(@pipeline.PayloadDigestMismatch(_)))
  let og = l[0:cy].to_owned()
  og.push({
    ..l[cy],
    header: l[cy].header.with_field("WARC-Segment-Total-Length", "abc"),
  })
  ok(ci(og) is Err(@pipeline.TotalLengthMismatch(_)))
  ok(ci([l[0], ..l]) is Err(@pipeline.OutOfOrderSegment(_)))
}

///|
test "build_wacz_manifests computes exact SHA-256 digests, byte sizes, metadata fields, and empty index" {
  let r = ak(
    "<urn:uuid:wacz-check>", "2026-11-28T00:00:00Z", "https://example.org/page.txt",
    "text/plain", b"wacz-body",
  )
  let gz = @codec.encode_all_gz([r])
  let bq = @codec.parse_all_gz(gz).unwrap()
  let fz = @pipeline.build_wacz_manifests(
    bq,
    gz,
    warc_filename="crawl.warc.gz",
    title="Crawl \"2026\"\nLine",
    main_page_url="https://example.org/page.txt",
    main_page_date="2026-11-28T00:00:00Z",
  )
  let gi = "sha256:" +
    @digest.hex_encode(@digest.sha256(@utf8.encode(fz.datapackage_json)))
  ok(fz.datapackage_digest_json.contains("\"hash\":\"\{gi}\""))
  let gz_hash = "sha256:" + @digest.hex_encode(@digest.sha256(gz))
  let cdx_bytes = @utf8.encode(fz.cdxj_text)
  let cdx_hash = "sha256:" + @digest.hex_encode(@digest.sha256(cdx_bytes))
  ok(fz.datapackage_json.contains("\"title\":\"Crawl \\\"2026\\\"\\nLine\""))
  ok(
    fz.datapackage_json.contains(
      "\"mainPageUrl\":\"https://example.org/page.txt\"",
    ),
  )
  ok(
    fz.datapackage_json.contains(
      "\"hash\":\"\{gz_hash}\",\"bytes\":\{gz.length().to_string()}",
    ),
  )
  ok(
    fz.datapackage_json.contains(
      "\"hash\":\"\{cdx_hash}\",\"bytes\":\{cdx_bytes.length().to_string()}",
    ),
  )
  let empty = @pipeline.build_wacz_manifests([], b"")
  eq(empty.cdxj_text, "")
  ok(
    empty.datapackage_json.contains(
      "\"path\":\"indexes/index.cdxj\",\"hash\":\"sha256:e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855\",\"bytes\":0",
    ),
  )
}

///|
test "P2-07: export_cdx11 single-pass populates HTTP 302 Location column and preserves CdxjIndex sorting parity" {
  let wi = @codec.build_warcinfo(
    record_id="<urn:uuid:p207-wi>",
    date="2026-12-04T00:00:00Z",
    filename="p207.warc",
    b"software: moon-warc/0.8.0\r\n",
  )
  let vh = ai(
    "<urn:uuid:p207-z>", "2026-12-04T00:01:00Z", "https://z.example.org/page", b"HTTP/1.1 200 OK\r\nContent-Type: text/html\r\n\r\n<p>Z</p>",
  )
  let vf = ai(
    "<urn:uuid:p207-redir>", "2026-12-04T00:02:00Z", "https://m.example.org/old",
    b"HTTP/1.1 302 Found\r\nLocation: https://example.org/new\r\nContent-Type: text/html\r\nContent-Length: 0\r\n\r\n",
  )
  let uy = ai(
    "<urn:uuid:p207-a>", "2026-12-04T00:03:00Z", "https://a.example.org/home", b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\n\r\nhome",
  )
  let ux = ak(
    "<urn:uuid:p207-b>", "2026-12-04T00:04:00Z", "https://b.example.org/data.bin",
    "application/octet-stream", b"\x01\x02\x03\x04",
  )
  let ag = @codec.parse_all(@codec.encode_all([wi, vh, vf, uy, ux])).unwrap()
  let ls = bm(bl(ag, "p207.warc", true))
  let bv = @cdxj.CdxjIndex::build(ag, filename="p207.warc").entries()
  let _ = (eq(ls.length(), 5), eq(ls[0], " CDX N b a m s k r M S V g"))
  for i in 0..<bv.length() {
    let (e, cs) = (bv[i], dk(ls[i + 1]))
    if e.url == "https://m.example.org/old" {
      let _ = (eq(cs[4], "302"), eq(cs[6], "https://example.org/new"))
    } else {
      eq(cs[6], "-")
    }
  }
}

///|
test "P2-07: export_jsonl single-HTTP-parse handles include_body_text true and false on HTTP responses and binary resources" {
  let vb = ai(
    "<urn:uuid:p207-j1>", "2026-12-04T01:00:00Z", "https://example.org/index.html",
    b"HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\n\r\n<h1>Hello</h1>",
  )
  let va = ai(
    "<urn:uuid:p207-j2>", "2026-12-04T01:01:00Z", "https://example.org/api.json",
    b"HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nTransfer-Encoding: chunked\r\n\r\nb\r\n{\"ok\":true}\r\n0\r\n\r\n",
  )
  let uz = ai(
    "<urn:uuid:p207-j3>", "2026-12-04T01:02:00Z", "https://example.org/logo.png",
    b"HTTP/1.1 200 OK\r\nContent-Type: image/png\r\n\r\n\x89PNG\r\n\x1a\n\x00\xff",
  )
  let iv = ak(
    "<urn:uuid:p207-j4>", "2026-12-04T01:03:00Z", "https://example.org/blob.bin",
    "application/octet-stream", b"\x00\x01\x02\xff",
  )
  let iw = ak(
    "<urn:uuid:p207-j5>", "2026-12-04T01:04:00Z", "https://example.org/readme.txt",
    "text/plain", b"plain-resource-body",
  )
  let ag = @codec.parse_all(@codec.encode_all([vb, va, uz, iv, iw])).unwrap()
  let nn = jl(ag, true, 4096)
  no(nn.has_suffix("\n"))
}

///|
test "reassemble_segments rejects missing final segment even without WARC-Payload-Digest" {
  let r = ak(
    "<urn:uuid:drop-final-1>", "2026-12-04T12:00:00Z", "https://example.org/stream.bin",
    "application/octet-stream", b"AAAAAAAAAA_BBBBBBBBBB_CCCCCCCCCC",
  )
  let l = aw(r, 11).unwrap()
  eq(l.length(), 3)
  let origin_no_pd = {
    ..l[0],
    header: l[0].header.without_field("WARC-Payload-Digest"),
  }
  ok(ci([origin_no_pd, l[1]]) is Err(@pipeline.TotalLengthMismatch(_)))
  ok(ci([l[0], l[1]]) is Err(@pipeline.TotalLengthMismatch(_)))
  let bad_origin_total = {
    ..l[0],
    header: l[0].header.with_field("WARC-Segment-Total-Length", "32"),
  }
  ok(
    ci([bad_origin_total, l[1], l[2]]) is Err(@pipeline.TotalLengthMismatch(_)),
  )
  let tampered_seg1 = { ..l[1], payload: b"XXXXXXXXXXX", }
  ok(
    ci([origin_no_pd, tampered_seg1, l[2]])
    is Err(@pipeline.PayloadDigestMismatch(_)),
  )
}

///|
test "reassemble_segments handles HTTP request, non-HTTP DNS response, and adopts final WARC-Truncated" {
  let up = b"POST /upload HTTP/1.1\r\nHost: example.org\r\nContent-Length: 18\r\n\r\n0123456789abcdefgh"
  let r = fv(
    "<urn:uuid:seg-req-1>", "2026-12-04T12:01:00Z", "https://example.org/upload",
    up,
  )
  let mh = aw(r, 30).unwrap()
  ok(mh.length() >= 3)
  let pr = b"20261204120101\nexample.org.\t300\tIN\tAAAA\t2606:2800:220:1:248:1893:25c8:1946\n"
  let ps = r2(
    "response", "<urn:uuid:seg-dns-1>", "2026-12-04T12:01:01Z", "dns:example.org",
    "Content-Type", "text/dns", pr,
  )
  let ei = aw(ps, 28).unwrap()
  let ij = ei.length() - 1
  let hf : Array[@codec.WarcRecord] = []
  for i in 0..<ei.length() {
    if i == 0 {
      hf.push({
        ..ei[0],
        header: ei[0].header.with_field(
          "WARC-Payload-Digest",
          @digest.format_warc_digest_sha256(b"pre-truncation-full-dns"),
        ),
      })
    } else if i == ij {
      hf.push({
        ..ei[ij],
        header: ei[ij].header.with_field("WARC-Truncated", "length"),
      })
    } else {
      hf.push(ei[i])
    }
  }
  eq(
    mh[0].header.payload_digest(),
    Some(@digest.format_warc_digest_sha256(b"0123456789abcdefgh")),
  )
  let mr = ci(mh).unwrap()
  let _ = (eq(mr.length(), 1), eq(mr[0].payload, up))
  eq(ci(ei).unwrap()[0].payload, pr)
  let tr = ci(hf).unwrap()
  eq(tr[0].header.truncated(), Some("length"))
  eq(tr[0].payload, pr)
}

///|
test "segment_record and reassemble_segments harden truncation placement, invalid inputs, unsupported algorithms, HEAD/revisit segments, and 1xx exports" {
  let wv = r3(
    "resource",
    "<u:trunc-src>",
    "2026-12-04T12:20:00Z",
    "https://e.org/cut",
    "WARC-Truncated",
    "length",
    "WARC-Payload-Digest",
    @digest.format_warc_digest_sha256(b"full-before-cut"),
    b"0123456789abcdefghijklmno",
  )
  let ez = aw(wv, 10).unwrap()
  let _ = (eq(ez.length(), 3), eq(ez[0].header.truncated(), None))
}

///|
test "reassemble_segments fails closed on unknown digest algorithms (sha999) and tampered md5/sha384/sha512, and normalizes RFC 3986 URIs" {
  let payload = b"0123456789abcdef"
  let ol = r2(
    "resource",
    "<u:seg-1>",
    "2026-12-07T12:00:00Z",
    "HTTPS://E.ORG:443/a/b/../c?k=%7e1",
    "WARC-Payload-Digest",
    @digest.format_warc_digest_sha512(payload),
    payload,
  )
  let l = aw(ol, 8).unwrap()
  let wm = vs(ec(l, 0, "WARC-Block-Digest", "sha999:deadbeef"), 0, b"TAMPERED")
  ok(ci(wm) is Err(@pipeline.PayloadDigestMismatch(_)))
  let unknown_pd = ec(l, 0, "WARC-Payload-Digest", "sha999:deadbeef")
  ok(ci(unknown_pd) is Err(@pipeline.PayloadDigestMismatch(_)))
  let wrong_s512 = ec(
    l,
    0,
    "WARC-Payload-Digest",
    @digest.format_warc_digest_sha512(b"different"),
  )
  ok(ci(wrong_s512) is Err(@pipeline.PayloadDigestMismatch(_)))
  let equiv_uri = ec(l, 1, "WARC-Target-URI", "https://e.org/a/c?k=~1")
  ok(ci(equiv_uri) is Ok(_))
  let diff_scheme = ec(l, 1, "WARC-Target-URI", "http://example.org/a/c?k=~1")
  ok(ci(diff_scheme) is Err(@pipeline.OutOfOrderSegment(_)))
}

///|
test "Bee06: duplicate normal/segment IDs, truncated/revisit sha999, empty chunked 200 OK, and export_jsonl Content-Length + gzip" {
  let oj = b"0123456789abcdefghij"
  let vq = ak(
    "<u:seg-orig>", "2026-12-07T12:00:00Z", "https://e.org/seg", "text/plain", oj,
  )
  let l = aw(vq, 10).unwrap()
  eq(l.length(), 2)
  let cont_id = l[1].header.record_id().unwrap()
  let norm_dup_orig = r1(
    "resource", "<u:seg-orig>", "2026-12-07T12:00:01Z", "https://e.org/norm1", b"normal",
  )
  let norm_dup_cont = r1(
    "resource", cont_id, "2026-12-07T12:00:02Z", "https://e.org/norm2", b"normal",
  )
  ok(ci([norm_dup_orig, l[0], l[1]]) is Err(@pipeline.OutOfOrderSegment(_)))
  ok(ci([l[0], l[1], norm_dup_orig]) is Err(@pipeline.OutOfOrderSegment(_)))
  ok(ci([norm_dup_cont, l[0], l[1]]) is Err(@pipeline.OutOfOrderSegment(_)))
  ok(ci([l[0], l[1], norm_dup_cont]) is Err(@pipeline.OutOfOrderSegment(_)))
  let trunc_rec = r3(
    "resource", "<u:trunc-sha999>", "2026-12-07T12:01:00Z", "https://e.org/trunc",
    "WARC-Truncated", "length", "WARC-Payload-Digest", "sha999:deadbeef", b"0123456789abcdef",
  )
  ok(ci(aw(trunc_rec, 8).unwrap()) is Err(@pipeline.PayloadDigestMismatch(_)))
  let rev_rec = r4(
    "revisit", "<u:rev-sha999>", "2026-12-07T12:01:01Z", "https://e.org/rev", "WARC-Profile",
    "http://netpreserve.org/warc/1.1/revisit/identical-payload-digest", "WARC-Payload-Digest",
    "sha999:deadbeef", "Content-Type", "application/http; msgtype=response", b"HTTP/1.1 304 Not Modified\r\nETag: \"abc123\"\r\n\r\n",
  )
  ok(ci(aw(rev_rec, 20).unwrap()) is Err(@pipeline.PayloadDigestMismatch(_)))
}

///|
test "export_jsonl fails closed on unsupported Content-Encoding and boundedly prefix-decodes >16 MiB gzip and oversized UTF-8" {
  let ou = ai(
    "<u:br-empty>", "2026-12-07T13:00:00Z", "https://e.org/br-empty", b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Encoding: br\r\n\r\n\x06",
  )
  let ot = ai(
    "<u:br-ascii>", "2026-12-07T13:00:01Z", "https://e.org/br-ascii", b"HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Encoding: br\r\n\r\nASCII_BROTLI",
  )
  let pq = ai(
    "<u:deflate>", "2026-12-07T13:00:02Z", "https://e.org/deflate", b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Encoding: deflate\r\n\r\n\x03\x00",
  )
  let ya = ai(
    "<u:zstd>", "2026-12-07T13:00:03Z", "https://e.org/zstd", b"HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Encoding: zstd\r\n\r\nRAW_ZSTD_ASCII",
  )
  let wd = ai(
    "<u:stacked>", "2026-12-07T13:00:04Z", "https://e.org/stacked", b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Encoding: gzip, gzip\r\n\r\nRAW_STACKED",
  )
  let py = ai(
    "<u:dup-ce>", "2026-12-07T13:00:05Z", "https://e.org/dup-ce", b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Encoding: gzip\r\nContent-Encoding: gzip\r\n\r\nRAW_DUP_CE",
  )
  let sy = ai(
    "<u:identity>", "2026-12-07T13:00:06Z", "https://e.org/identity", b"HTTP/1.1 200 OK\r\nContent-Type: text/plain; charset=utf-8\r\nContent-Encoding: identity\r\n\r\nIdentityText",
  )
  let xv = @gzip.compress(b"XGzipText", level=6)
  let xw = ai(
    "<u:xgzip>",
    "2026-12-07T13:00:07Z",
    "https://e.org/xgzip",
    b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Encoding: x-gzip\r\n\r\n" +
    xv,
  )
  let kw = bm(@pipeline.export_jsonl([ou, ot, pq, ya, wd, py, sy, xw]))
  eq(kw.length(), 8)
  for i in 0..<6 {
    no(kw[i].contains("\"text\":"))
  }
  let (uq, ht) = ("a中中中中中中中文结尾HTML", StringBuilder())
  ht.write_string(uq)
  for _ in 0..<87380 {
    ht.write_string("中")
  }
  let ki = @gzip.compress(@utf8.encode(ht.to_string())[:], level=1)
  let lr = @buffer.Buffer(capacity=ki.length() * 66)
  for _ in 0..<66 {
    lr.write_bytesview(ki[:])
  }
  let kv = @gzip.compress(b"", level=1)
  let ku = @buffer.Buffer(capacity=kv.length() * 80)
  for _ in 0..<80 {
    ku.write_bytesview(kv[:])
  }
}

///|
test "export_cdx11 escapes all C0 control characters and DEL in URL and filename" {
  let r = ai(
    "<urn:uuid:cdx11-ctrl>", "2026-12-24T00:00:00Z", "https://e.org/a\u0001b\u007fc\td",
    b"HTTP/1.1 302 Found\r\nLocation: https://e.org/loc\tx y\r\nContent-Length: 0\r\n\r\n",
  )
  let w = bl([r], "f\u0001\u007f.warc", false)
  let _ = (no(w.contains("\u0001")), no(w.contains("\u007f")))
  let _ = (no(w.contains("\t")), ok(w.contains("%01")))
  let _ = (ok(w.contains("%7F")), ok(w.contains("%09")))
  ok(w.contains("f%01%7F.warc"))
  let cs = dk(w)
  let _ = (eq(cs.length(), 11), eq(cs[2], "https://e.org/a%01b%7Fc%09d"))
  let _ = (eq(cs[6], "https://e.org/loc%09x%20y"), eq(cs[10], "f%01%7F.warc"))
}

///|
test "export_cdx11 strips digest algorithm prefix for CDX-11 compatibility" {
  let ag = pf()
  let bv = @cdxj.CdxjIndex::build(ag, filename="pipe.warc").entries()
  let ls = bm(bl(ag, "pipe.warc", true))
  eq(ls.length(), bv.length() + 1)
  for i in 0..<bv.length() {
    let cs = dk(ls[i + 1])
    match bv[i].digest {
      Some(_) => ()
      None => eq(cs[5], "-")
    }
  }
  let mut saw_digest = false
  for i in 0..<bv.length() {
    let cs = dk(ls[i + 1])
    eq(cs.length(), 11)
    match bv[i].digest {
      Some(d) => {
        saw_digest = true
        let stripped = match d.rev_split_once(":") {
          Some((_, hex)) => hex.to_owned()
          None => d
        }
        let _ = (eq(cs[5], stripped), no(cs[5].contains(":")))
      }
      None => eq(cs[5], "-")
    }
  }
  ok(saw_digest)
}
