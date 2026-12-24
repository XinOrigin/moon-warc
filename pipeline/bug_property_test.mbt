// Self-contained deterministic property tests for pipeline bugs fixed in
// v0.8.2-v0.8.7. Helpers are prefixed `bpp_` and intentionally do not depend
// on other test files so they survive test-suite refactors.

///|
fn bpp_u16_le(buf : @buffer.Buffer, v : Int32) -> Unit {
  buf.write_byte((v & 0xff).to_byte())
  buf.write_byte(((v >> 8) & 0xff).to_byte())
}

///|
fn bpp_u32_le(buf : @buffer.Buffer, v : UInt32) -> Unit {
  buf.write_byte((v & 0xffU).to_byte())
  buf.write_byte(((v >> 8) & 0xffU).to_byte())
  buf.write_byte(((v >> 16) & 0xffU).to_byte())
  buf.write_byte(((v >> 24) & 0xffU).to_byte())
}

///|
fn bpp_u64_le(buf : @buffer.Buffer, v : Int64) -> Unit {
  let u = v.reinterpret_as_uint64()
  for shift in [0, 8, 16, 24, 32, 40, 48, 56] {
    buf.write_byte(((u >> shift) & 0xffUL).to_int().to_byte())
  }
}

///|
fn bpp_sha256_uri(data : BytesView) -> String {
  "sha256:" + @digest.hex_encode(@digest.sha256(data))
}

///|
fn bpp_md5_uri(data : BytesView) -> String {
  "md5:" + @digest.hex_encode(@digest.md5(data))
}

///|
fn bpp_json_escape(s : String) -> String {
  let sb = StringBuilder()
  for ch in s {
    let c = ch.to_int()
    if ch == '"' {
      sb.write_string("\\\"")
    } else if ch == '\\' {
      sb.write_string("\\\\")
    } else if c < 32 {
      let hex = "0123456789abcdef"
      sb.write_string("\\u00")
      sb.write_char(hex[(c >> 4) & 0x0f].to_int().to_char().unwrap())
      sb.write_char(hex[c & 0x0f].to_int().to_char().unwrap())
    } else {
      sb.write_char(ch)
    }
  }
  sb.to_string()
}

///|
fn bpp_resource_json(
  name : String,
  path : String,
  data : BytesView,
  algo~ : String = "sha256",
) -> String {
  let hash = if algo == "md5" {
    bpp_md5_uri(data)
  } else {
    bpp_sha256_uri(data)
  }
  let sz = data.length().to_string()
  "{\"name\":\"\{bpp_json_escape(name)}\",\"path\":\"\{bpp_json_escape(path)}\",\"hash\":\"\{hash}\",\"bytes\":\{sz}}"
}

///|
fn bpp_datapackage_json(
  resources_json : Array[String],
  extra~ : String = "",
) -> String {
  let sb = StringBuilder()
  sb.write_string(
    "{\"profile\":\"data-package\",\"wacz_version\":\"1.1.1\",\"title\":\"Bug Property WACZ\"",
  )
  if !extra.is_empty() {
    sb.write_char(',')
    sb.write_string(extra)
  }
  sb.write_string(",\"resources\":[")
  for i in 0..<resources_json.length() {
    if i > 0 {
      sb.write_char(',')
    }
    sb.write_string(resources_json[i])
  }
  sb.write_string("]}")
  sb.to_string()
}

///|
fn bpp_build_zip(
  entries : Array[(String, Bytes)],
  raw_deflate_names : Array[String],
  lfh_extras~ : Map[String, Bytes] = Map([]),
  cd_extras~ : Map[String, Bytes] = Map([]),
) -> Bytes {
  let out = @buffer.Buffer()
  let cd_names : Array[Bytes] = []
  let cd_comp_modes : Array[Int32] = []
  let cd_crcs : Array[UInt32] = []
  let cd_comp_sizes : Array[UInt32] = []
  let cd_uncomp_sizes : Array[UInt32] = []
  let cd_lfh_offsets : Array[UInt32] = []
  let mut cursor = 0
  for entry in entries {
    let (name, plain_data) = entry
    let mut use_deflate = false
    for dn in raw_deflate_names {
      if dn == name {
        use_deflate = true
        break
      }
    }
    let comp_mode = if use_deflate { 8 } else { 0 }
    let comp_data = if use_deflate {
      @gzip.deflate_raw(plain_data, level=6)
    } else {
      plain_data
    }
    let lfh_extra = match lfh_extras.get(name) {
      Some(ex) => ex
      None => b""
    }
    let name_bytes = @utf8.encode(name)
    let crc = @gzip.crc32(plain_data)
    let comp_sz = comp_data.length().reinterpret_as_uint()
    let uncomp_sz = plain_data.length().reinterpret_as_uint()
    let lfh_off = cursor.reinterpret_as_uint()
    bpp_u32_le(out, 0x04034b50U)
    bpp_u16_le(out, 20)
    bpp_u16_le(out, 0x0800)
    bpp_u16_le(out, comp_mode)
    bpp_u16_le(out, 0)
    bpp_u16_le(out, 0x0021)
    bpp_u32_le(out, crc)
    bpp_u32_le(out, comp_sz)
    bpp_u32_le(out, uncomp_sz)
    bpp_u16_le(out, name_bytes.length())
    bpp_u16_le(out, lfh_extra.length())
    out.write_bytesview(name_bytes[:])
    out.write_bytesview(lfh_extra[:])
    out.write_bytesview(comp_data[:])
    cursor = cursor +
      30 +
      name_bytes.length() +
      lfh_extra.length() +
      comp_data.length()
    cd_names.push(name_bytes)
    cd_comp_modes.push(comp_mode)
    cd_crcs.push(crc)
    cd_comp_sizes.push(comp_sz)
    cd_uncomp_sizes.push(uncomp_sz)
    cd_lfh_offsets.push(lfh_off)
  }
  let cd_offset = cursor.reinterpret_as_uint()
  let mut cd_size = 0
  for i in 0..<entries.length() {
    let nb = cd_names[i]
    let cd_extra = match cd_extras.get(entries[i].0) {
      Some(ex) => ex
      None => b""
    }
    bpp_u32_le(out, 0x02014b50U)
    bpp_u16_le(out, 0x0314)
    bpp_u16_le(out, 20)
    bpp_u16_le(out, 0x0800)
    bpp_u16_le(out, cd_comp_modes[i])
    bpp_u16_le(out, 0)
    bpp_u16_le(out, 0x0021)
    bpp_u32_le(out, cd_crcs[i])
    bpp_u32_le(out, cd_comp_sizes[i])
    bpp_u32_le(out, cd_uncomp_sizes[i])
    bpp_u16_le(out, nb.length())
    bpp_u16_le(out, cd_extra.length())
    bpp_u16_le(out, 0)
    bpp_u16_le(out, 0)
    bpp_u16_le(out, 0)
    bpp_u32_le(out, 0x81a40000U)
    bpp_u32_le(out, cd_lfh_offsets[i])
    out.write_bytesview(nb[:])
    out.write_bytesview(cd_extra[:])
    cd_size = cd_size + 46 + nb.length() + cd_extra.length()
  }
  bpp_u32_le(out, 0x06054b50U)
  bpp_u16_le(out, 0)
  bpp_u16_le(out, 0)
  bpp_u16_le(out, entries.length())
  bpp_u16_le(out, entries.length())
  bpp_u32_le(out, cd_size.reinterpret_as_uint())
  bpp_u32_le(out, cd_offset)
  bpp_u16_le(out, 0)
  out.to_bytes()
}

///|
fn bpp_slice(raw : Bytes, range : @zip.ByteRange) -> BytesView {
  let start = range.start.to_int()
  let end_excl = (range.end_inclusive + 1L).to_int()
  raw[start:end_excl]
}

///|
fn bpp_drive(
  session : @pipeline.WaczRemoteSession,
  wacz_bytes : Bytes,
) -> Result[@pipeline.WaczRemoteIndex, @pipeline.PipelineError] {
  let mut steps = 0
  while steps < 16 {
    steps = steps + 1
    match session.next_step() {
      @pipeline.NeedRanges(reqs) =>
        for req in reqs {
          let slice = bpp_slice(wacz_bytes, req.range)
          match session.supply_range(req.tag, req.range.start, slice) {
            Ok(_) => ()
            Err(e) => return Err(e)
          }
        }
      @pipeline.IndexReady(idx) => return Ok(idx)
      @pipeline.Failed(err) => return Err(err)
    }
  }
  Err(@pipeline.WaczError("session did not reach IndexReady"))
}

///|
fn bpp_cdxj_line(
  surt_key : String,
  timestamp : String,
  url : String,
  mime : String,
  status : Int32,
  digest : String,
  length : Int32,
  offset : Int32,
  filename : String,
  warc_type : String,
) -> String {
  surt_key +
  " " +
  timestamp +
  " {\"url\":\"" +
  url +
  "\",\"mime\":\"" +
  mime +
  "\",\"status\":" +
  status.to_string() +
  ",\"digest\":\"" +
  digest +
  "\",\"length\":" +
  length.to_string() +
  ",\"offset\":" +
  offset.to_string() +
  ",\"filename\":\"" +
  filename +
  "\",\"warc-type\":\"" +
  warc_type +
  "\"}\n"
}

///|
fn bpp_make_wacz(
  archive_path : String,
  archive_bytes : Bytes,
  cdx_text : String,
  pages_extra~ : String = "",
  extra_entries~ : Array[(String, Bytes)] = [],
  extra_resources~ : Array[String] = [],
  dp_extra~ : String = "",
  dd_algo~ : String = "sha256",
  raw_deflate_names~ : Array[String] = [],
  lfh_extras~ : Map[String, Bytes] = Map([]),
  cd_extras~ : Map[String, Bytes] = Map([]),
  dp_override~ : String? = None,
  dd_override~ : String? = None,
  index_path~ : String = "indexes/index.cdx",
  index_bytes~ : Bytes? = None,
) -> Bytes {
  let cdx_bytes = match index_bytes {
    Some(b) => b
    None => @utf8.encode(cdx_text)
  }
  let pages_bytes = @utf8.encode(
    "{\"format\":\"json-pages-1.0\",\"id\":\"pages\",\"title\":\"All Pages\"}\n" +
    pages_extra,
  )
  let resources : Array[String] = [
    bpp_resource_json("data.warc", archive_path, archive_bytes),
    bpp_resource_json("index.cdx", index_path, cdx_bytes),
    bpp_resource_json("pages.jsonl", "pages/pages.jsonl", pages_bytes),
  ]
  for r in extra_resources {
    resources.push(r)
  }
  let dp_bytes = match dp_override {
    Some(s) => @utf8.encode(s)
    None => @utf8.encode(bpp_datapackage_json(resources, extra=dp_extra))
  }
  let dd_bytes = match dd_override {
    Some(s) => @utf8.encode(s)
    None => {
      let hash = if dd_algo == "md5" {
        bpp_md5_uri(dp_bytes[:])
      } else {
        bpp_sha256_uri(dp_bytes[:])
      }
      @utf8.encode("{\"path\":\"datapackage.json\",\"hash\":\"\{hash}\"}")
    }
  }
  let entries : Array[(String, Bytes)] = [
    (archive_path, archive_bytes),
    (index_path, cdx_bytes),
    ("pages/pages.jsonl", pages_bytes),
    ("datapackage.json", dp_bytes),
    ("datapackage-digest.json", dd_bytes),
  ]
  for pair in extra_entries {
    entries.push(pair)
  }
  bpp_build_zip(entries, raw_deflate_names, lfh_extras~, cd_extras~)
}

///|
fn bpp_http_response_record(
  record_id : String,
  date : String,
  uri : String,
  body : Bytes,
  content_encoding~ : String = "",
  content_type~ : String = "text/html",
) -> @codec.WarcRecord {
  let mut hdr = "HTTP/1.1 200 OK\r\nContent-Type: " +
    content_type +
    "; charset=utf-8\r\n"
  if !content_encoding.is_empty() {
    hdr = hdr + "Content-Encoding: " + content_encoding + "\r\n"
  }
  hdr = hdr + "\r\n"
  @codec.build_response(
    record_id~,
    date~,
    target_uri=uri,
    @utf8.encode(hdr) + body,
  )
}

///|
fn bpp_lcg_next(state : Int64) -> Int64 {
  (state * 6364136223846793005L + 1442695040888963407L) & 0x7fffffffffffffffL
}

///|
fn bpp_seg_clone(segs : Array[@codec.WarcRecord]) -> Array[@codec.WarcRecord] {
  let out : Array[@codec.WarcRecord] = []
  for s in segs {
    out.push(s)
  }
  out
}

///|
fn bpp_seg_set_header(
  segs : Array[@codec.WarcRecord],
  idx : Int32,
  name : String,
  value : String,
) -> Array[@codec.WarcRecord] {
  let out = bpp_seg_clone(segs)
  out[idx] = { ..out[idx], header: out[idx].header.with_field(name, value), }
  out
}

///|
fn bpp_seg_remove_header(
  segs : Array[@codec.WarcRecord],
  idx : Int32,
  name : String,
) -> Array[@codec.WarcRecord] {
  let out = bpp_seg_clone(segs)
  out[idx] = { ..out[idx], header: out[idx].header.without_field(name), }
  out
}

///|
fn bpp_seg_dup_header(
  segs : Array[@codec.WarcRecord],
  idx : Int32,
  name : String,
  value : String,
) -> Array[@codec.WarcRecord] {
  let out = bpp_seg_clone(segs)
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
fn bpp_seg_base_segments() -> Array[@codec.WarcRecord] {
  let payload = b"0123456789abcdefghijklmnopqrstuvwxyz"
  let rec = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "resource"),
      ("WARC-Record-ID", "<urn:uuid:bpp-seg-base>"),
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
test "bug SEG-01: segment_record rejects invalid sizes, continuations, re-segmentation, and non-angle IDs" {
  let payload = b"abcdefghijklmnopqrstuvwxyz"
  let base = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "resource"),
      ("WARC-Record-ID", "<urn:uuid:bpp-seg-01>"),
      ("WARC-Date", "2026-12-24T00:00:00Z"),
      ("WARC-Target-URI", "https://example.org/seg01"),
      ("Content-Type", "text/plain"),
      ("Content-Length", payload.length().to_string()),
    ],
    payload,
  )
  for bad_size in [-7, -1, 0] {
    assert_true(
      @pipeline.segment_record(base, max_segment_bytes=bad_size)
      is Err(@pipeline.InvalidSegmentSize(_)),
    )
  }
  let segs = @pipeline.segment_record(base, max_segment_bytes=10).unwrap()
  assert_true(segs.length() > 1)
  assert_true(
    @pipeline.segment_record(segs[1], max_segment_bytes=10)
    is Err(@pipeline.OutOfOrderSegment(_)),
  )
  assert_true(
    @pipeline.segment_record(segs[0], max_segment_bytes=10)
    is Err(@pipeline.OutOfOrderSegment(_)),
  )
  let no_id = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "resource"),
      ("WARC-Date", "2026-12-24T00:00:00Z"),
      ("WARC-Target-URI", "https://example.org/seg01"),
      ("Content-Type", "text/plain"),
      ("Content-Length", payload.length().to_string()),
    ],
    payload,
  )
  assert_true(
    @pipeline.segment_record(no_id, max_segment_bytes=10)
    is Err(@pipeline.MissingOriginRecord(_)),
  )
  let bare_id = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "resource"),
      ("WARC-Record-ID", "urn:uuid:not-angle"),
      ("WARC-Date", "2026-12-24T00:00:00Z"),
      ("WARC-Target-URI", "https://example.org/seg01"),
      ("Content-Type", "text/plain"),
      ("Content-Length", payload.length().to_string()),
    ],
    payload,
  )
  assert_true(
    @pipeline.segment_record(bare_id, max_segment_bytes=10)
    is Err(@pipeline.MissingOriginRecord(_)),
  )
  // Small payloads are returned unchanged.
  let small = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "resource"),
      ("WARC-Record-ID", "<urn:uuid:bpp-seg-small>"),
      ("WARC-Date", "2026-12-24T00:00:00Z"),
      ("WARC-Target-URI", "https://example.org/small"),
      ("Content-Type", "text/plain"),
      ("Content-Length", "3"),
    ],
    b"abc",
  )
  let same = @pipeline.segment_record(small, max_segment_bytes=10).unwrap()
  assert_eq(same.length(), 1)
  assert_eq(same[0].payload, b"abc")
}

///|
test "bug SEG-02: WARC-Truncated placement on origin/non-final/final segments is enforced" {
  let payload = b"truncated-payload-0123456789abcdefghijklmnopqrstuvwxyz"
  let rec = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "response"),
      ("WARC-Record-ID", "<urn:uuid:bpp-seg-trunc>"),
      ("WARC-Date", "2026-12-24T00:00:00Z"),
      ("WARC-Target-URI", "https://example.org/trunc"),
      ("Content-Type", "application/http; msgtype=response"),
      ("WARC-Truncated", "length"),
      ("Content-Length", payload.length().to_string()),
    ],
    payload,
  )
  let segs = @pipeline.segment_record(rec, max_segment_bytes=12).unwrap()
  assert_true(segs.length() >= 3)
  assert_eq(segs[0].header.truncated(), None)
  for i in 1..<(segs.length() - 1) {
    assert_eq(segs[i].header.truncated(), None)
  }
  assert_eq(segs[segs.length() - 1].header.truncated(), Some("length"))
  let out = @pipeline.reassemble_segments(segs).unwrap()
  assert_eq(out.length(), 1)
  assert_eq(out[0].payload, payload)
  assert_eq(out[0].header.truncated(), Some("length"))
  assert_eq(out[0].header.get("WARC-Segment-Number"), None)
  assert_eq(out[0].header.get("WARC-Segment-Origin-ID"), None)
  assert_eq(out[0].header.get("WARC-Segment-Total-Length"), None)
  // Origin carrying WARC-Truncated must be rejected.
  let origin_trunc = bpp_seg_set_header(segs, 0, "WARC-Truncated", "length")
  assert_true(
    @pipeline.reassemble_segments(origin_trunc)
    is Err(@pipeline.OutOfOrderSegment(_)),
  )
  // Non-final continuation carrying WARC-Truncated must be rejected.
  let mid_trunc = bpp_seg_set_header(segs, 1, "WARC-Truncated", "length")
  assert_true(
    @pipeline.reassemble_segments(mid_trunc)
    is Err(@pipeline.OutOfOrderSegment(_)),
  )
}

///|
test "bug SEG-03: continuation URI mismatch is rejected while RFC 3986 equivalents are accepted" {
  let payload = b"uri-mismatch-payload-0123456789abcdefghijklmnopqrstuvwxyz"
  let rec = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "resource"),
      ("WARC-Record-ID", "<urn:uuid:bpp-seg-uri>"),
      ("WARC-Date", "2026-12-24T00:00:00Z"),
      ("WARC-Target-URI", "https://example.org/a/b?x=%7E"),
      ("Content-Type", "text/plain"),
      ("Content-Length", payload.length().to_string()),
    ],
    payload,
  )
  let segs = @pipeline.segment_record(rec, max_segment_bytes=12).unwrap()
  let mismatch = bpp_seg_set_header(
    segs, 1, "WARC-Target-URI", "https://example.org/other",
  )
  assert_true(
    @pipeline.reassemble_segments(mismatch)
    is Err(@pipeline.OutOfOrderSegment(_)),
  )
  let missing = bpp_seg_remove_header(segs, 1, "WARC-Target-URI")
  assert_true(
    @pipeline.reassemble_segments(missing)
    is Err(@pipeline.OutOfOrderSegment(_)),
  )
  let equiv = bpp_seg_set_header(
    segs, 1, "WARC-Target-URI", "HTTPS://EXAMPLE.ORG:443/a/b?x=~",
  )
  let out = @pipeline.reassemble_segments(equiv).unwrap()
  assert_eq(out[0].payload, payload)
}

///|
test "bug SEG-04: segment header placement, numbering, and duplicate IDs fail closed" {
  let base = bpp_seg_base_segments()
  assert_eq(base.length(), 4)
  // WARC-Segment-Origin-ID on a non-continuation record.
  let origin_on_origin = bpp_seg_set_header(
    base, 0, "WARC-Segment-Origin-ID", "<urn:uuid:bpp-seg-base>",
  )
  assert_true(
    @pipeline.reassemble_segments(origin_on_origin)
    is Err(@pipeline.OutOfOrderSegment(_)),
  )
  // WARC-Segment-Total-Length on a non-final continuation.
  let total_on_mid = bpp_seg_set_header(
    base, 1, "WARC-Segment-Total-Length", "36",
  )
  assert_true(
    @pipeline.reassemble_segments(total_on_mid)
    is Err(@pipeline.TotalLengthMismatch(_)),
  )
  // WARC-Segment-Total-Length on a non-continuation record.
  let total_on_origin = bpp_seg_set_header(
    base, 0, "WARC-Segment-Total-Length", "36",
  )
  assert_true(
    @pipeline.reassemble_segments(total_on_origin)
    is Err(@pipeline.TotalLengthMismatch(_)),
  )
  // Non-continuation record with segment number != 1.
  let bad_origin_num = bpp_seg_set_header(base, 0, "WARC-Segment-Number", "2")
  assert_true(
    @pipeline.reassemble_segments(bad_origin_num)
    is Err(@pipeline.OutOfOrderSegment(_)),
  )
  // Continuation with segment number < 2.
  let cont_one = bpp_seg_set_header(base, 1, "WARC-Segment-Number", "1")
  assert_true(
    @pipeline.reassemble_segments(cont_one)
    is Err(@pipeline.OutOfOrderSegment(_)),
  )
  // Duplicate continuation segment number.
  let dup_num = bpp_seg_set_header(base, 2, "WARC-Segment-Number", "2")
  assert_true(
    @pipeline.reassemble_segments(dup_num)
    is Err(@pipeline.OutOfOrderSegment(_)),
  )
  // Duplicate WARC-Record-ID across segments.
  let dup_id = bpp_seg_set_header(
    base,
    2,
    "WARC-Record-ID",
    base[1].header.record_id().unwrap(),
  )
  assert_true(
    @pipeline.reassemble_segments(dup_id) is Err(@pipeline.OutOfOrderSegment(_)),
  )
  // Duplicate singleton header on a segment.
  let dup_hdr = bpp_seg_dup_header(base, 0, "WARC-Target-URI", "https://x/")
  assert_true(
    @pipeline.reassemble_segments(dup_hdr)
    is Err(@pipeline.OutOfOrderSegment(_)),
  )
  // WARC-Concurrent-To is repeatable and must not be rejected as a duplicate.
  let concurrent = bpp_seg_dup_header(
    base, 0, "WARC-Concurrent-To", "<urn:uuid:other>",
  )
  let concurrent2 = bpp_seg_dup_header(
    concurrent, 0, "WARC-Concurrent-To", "<urn:uuid:other2>",
  )
  let ok = @pipeline.reassemble_segments(concurrent2).unwrap()
  assert_eq(ok.length(), 1)
}

///|
test "bug SEG-05: segmented revisit digest exemption and unsupported algorithms" {
  let payload = b"revisit-payload-0123456789abcdefghijklmnopqrstuvwxyz"
  let wrong_digest = @digest.format_warc_digest_sha256(
    b"target-not-this-payload",
  )
  let rec = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "revisit"),
      ("WARC-Record-ID", "<urn:uuid:bpp-seg-revisit>"),
      ("WARC-Date", "2026-12-24T00:00:00Z"),
      ("WARC-Target-URI", "https://example.org/revisit"),
      (
        "WARC-Profile", "http://netpreserve.org/warc/1.1/revisit/identical-payload-digest",
      ),
      ("WARC-Payload-Digest", wrong_digest),
      ("Content-Length", payload.length().to_string()),
    ],
    payload,
  )
  let segs = @pipeline.segment_record(rec, max_segment_bytes=12).unwrap()
  let out = @pipeline.reassemble_segments(segs).unwrap()
  assert_eq(out[0].payload, payload)
  assert_eq(out[0].header.payload_digest(), Some(wrong_digest))
  // Unsupported digest algorithm on a revisit must fail closed.
  let bad_algo = bpp_seg_set_header(
    segs, 0, "WARC-Payload-Digest", "sha999:deadbeef",
  )
  assert_true(
    @pipeline.reassemble_segments(bad_algo)
    is Err(@pipeline.PayloadDigestMismatch(_)),
  )
  // Unsupported WARC-Block-Digest algorithm on a segment must fail closed.
  let bad_block = bpp_seg_set_header(
    segs, 0, "WARC-Block-Digest", "sha999:deadbeef",
  )
  assert_true(
    @pipeline.reassemble_segments(bad_block)
    is Err(@pipeline.PayloadDigestMismatch(_)),
  )
  // Truncated segmented record with an unsupported payload digest fails closed.
  let trunc = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "response"),
      ("WARC-Record-ID", "<urn:uuid:bpp-seg-trunc-algo>"),
      ("WARC-Date", "2026-12-24T00:00:00Z"),
      ("WARC-Target-URI", "https://example.org/trunc-algo"),
      ("Content-Type", "application/http; msgtype=response"),
      ("WARC-Truncated", "length"),
      ("WARC-Payload-Digest", "sha999:deadbeef"),
      ("Content-Length", payload.length().to_string()),
    ],
    payload,
  )
  let tsegs = @pipeline.segment_record(trunc, max_segment_bytes=12).unwrap()
  assert_true(
    @pipeline.reassemble_segments(tsegs)
    is Err(@pipeline.PayloadDigestMismatch(_)),
  )
}

///|
test "bug SEG-06: HEAD/CONNECT empty chunked tolerance and concurrent GET rejection" {
  let empty_pd = @digest.format_warc_digest_sha256(b"")
  let resp_raw = b"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n"
  let make_resp = fn(verb : String) -> Array[@codec.WarcRecord] {
    let req_raw = @utf8.encode(
      verb + " /x HTTP/1.1\r\nHost: example.org\r\n\r\n",
    )
    let req = @codec.make_record(
      @header.Warc1_1,
      [
        ("WARC-Type", "request"),
        ("WARC-Record-ID", "<urn:uuid:bpp-seg-req>"),
        ("WARC-Date", "2026-12-24T00:00:00Z"),
        ("WARC-Target-URI", "https://example.org/x"),
        ("WARC-Concurrent-To", "<urn:uuid:bpp-seg-resp>"),
        ("Content-Type", "application/http; msgtype=request"),
        ("Content-Length", req_raw.length().to_string()),
      ],
      req_raw,
    )
    let resp = @codec.make_record(
      @header.Warc1_1,
      [
        ("WARC-Type", "response"),
        ("WARC-Record-ID", "<urn:uuid:bpp-seg-resp>"),
        ("WARC-Date", "2026-12-24T00:00:00Z"),
        ("WARC-Target-URI", "https://example.org/x"),
        ("WARC-Concurrent-To", "<urn:uuid:bpp-seg-req>"),
        ("Content-Type", "application/http; msgtype=response"),
        ("WARC-Payload-Digest", empty_pd),
        ("Content-Length", resp_raw.length().to_string()),
      ],
      resp_raw,
    )
    let rsegs = @pipeline.segment_record(req, max_segment_bytes=10).unwrap()
    let psegs = @pipeline.segment_record(resp, max_segment_bytes=20).unwrap()
    let all : Array[@codec.WarcRecord] = []
    for s in rsegs {
      all.push(s)
    }
    for s in psegs {
      all.push(s)
    }
    all
  }
  for verb in ["HEAD", "CONNECT"] {
    let out = @pipeline.reassemble_segments(make_resp(verb)).unwrap()
    assert_eq(out.length(), 2)
  }
  // A concurrent GET with a body-bearing request must NOT get the tolerance.
  let get_segs = make_resp("GET")
  assert_true(
    @pipeline.reassemble_segments(get_segs)
    is Err(@pipeline.PayloadDigestMismatch(_)),
  )
}

///|
test "bug SEG-07: segmented request payload is reassembled before concurrent classification" {
  let head_raw = b"HEAD /head HTTP/1.1\r\nHost: example.org\r\n\r\n"
  let head_req = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "request"),
      ("WARC-Record-ID", "<urn:uuid:bpp-seg-head-req>"),
      ("WARC-Date", "2026-12-24T00:00:00Z"),
      ("WARC-Target-URI", "https://example.org/head"),
      ("WARC-Concurrent-To", "<urn:uuid:bpp-seg-head-resp>"),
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
      ("WARC-Record-ID", "<urn:uuid:bpp-seg-head-resp>"),
      ("WARC-Date", "2026-12-24T00:00:00Z"),
      ("WARC-Target-URI", "https://example.org/head"),
      ("WARC-Concurrent-To", "<urn:uuid:bpp-seg-head-req>"),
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
  let out = @pipeline.reassemble_segments(all).unwrap()
  assert_eq(out.length(), 2)
  // Reversing the order (response before request) must still classify via record_by_id.
  let reversed : Array[@codec.WarcRecord] = []
  for s in resp_segs {
    reversed.push(s)
  }
  for s in head_segs {
    reversed.push(s)
  }
  let out2 = @pipeline.reassemble_segments(reversed).unwrap()
  assert_eq(out2.length(), 2)
}

///|
test "bug SEG-08: empty chunked 200 without payload digest does not fabricate sha256(empty)" {
  let raw = b"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n"
  let rec = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "response"),
      ("WARC-Record-ID", "<urn:uuid:bpp-seg-empty-chunk>"),
      ("WARC-Date", "2026-12-24T00:00:00Z"),
      ("WARC-Target-URI", "https://example.org/empty-chunk"),
      ("Content-Type", "application/http; msgtype=response"),
      ("Content-Length", raw.length().to_string()),
    ],
    raw,
  )
  let segs = @pipeline.segment_record(rec, max_segment_bytes=20).unwrap()
  assert_eq(segs[0].header.payload_digest(), None)
  let out = @pipeline.reassemble_segments(segs).unwrap()
  assert_eq(out[0].payload, raw)
  assert_eq(out[0].header.payload_digest(), None)
  // A standalone empty chunked 200 without a HEAD/CONNECT request must not
  // accept an explicit sha256(empty) digest either: chunk decoding fails closed.
  let with_empty = bpp_seg_set_header(
    segs,
    0,
    "WARC-Payload-Digest",
    @digest.format_warc_digest_sha256(b""),
  )
  assert_true(
    @pipeline.reassemble_segments(with_empty)
    is Err(@pipeline.PayloadDigestMismatch(_)),
  )
}

///|
test "bug SEG-09: missing final segment, total length mismatch, and ordering errors fail closed" {
  let base = bpp_seg_base_segments()
  // Drop the final continuation: missing WARC-Segment-Total-Length.
  let dropped : Array[@codec.WarcRecord] = []
  for i in 0..<(base.length() - 1) {
    dropped.push(base[i])
  }
  assert_true(
    @pipeline.reassemble_segments(dropped)
    is Err(@pipeline.TotalLengthMismatch(_)),
  )
  // Wrong total length on the final segment.
  let wrong_total = bpp_seg_set_header(
    base,
    base.length() - 1,
    "WARC-Segment-Total-Length",
    "999",
  )
  assert_true(
    @pipeline.reassemble_segments(wrong_total)
    is Err(@pipeline.TotalLengthMismatch(_)),
  )
  // Invalid total length value.
  let bad_total = bpp_seg_set_header(
    base,
    base.length() - 1,
    "WARC-Segment-Total-Length",
    "abc",
  )
  assert_true(
    @pipeline.reassemble_segments(bad_total)
    is Err(@pipeline.TotalLengthMismatch(_)),
  )
  // Out-of-order continuation segments.
  let swapped = bpp_seg_clone(base)
  let tmp = swapped[1]
  swapped[1] = swapped[2]
  swapped[2] = tmp
  assert_true(
    @pipeline.reassemble_segments(swapped)
    is Err(@pipeline.OutOfOrderSegment(_)),
  )
  // Continuation before origin.
  let before : Array[@codec.WarcRecord] = []
  before.push(base[1])
  before.push(base[0])
  before.push(base[2])
  before.push(base[3])
  assert_true(
    @pipeline.reassemble_segments(before) is Err(@pipeline.OutOfOrderSegment(_)),
  )
  // Orphan continuation (origin missing).
  let orphan : Array[@codec.WarcRecord] = []
  orphan.push(base[1])
  assert_true(
    @pipeline.reassemble_segments(orphan)
    is Err(@pipeline.MissingOriginRecord(_)),
  )
  // Origin with no continuations.
  let only_origin : Array[@codec.WarcRecord] = [base[0]]
  assert_true(
    @pipeline.reassemble_segments(only_origin)
    is Err(@pipeline.OutOfOrderSegment(_)),
  )
  // Segment Content-Length mismatch.
  let bad_cl = bpp_seg_set_header(base, 0, "Content-Length", "999")
  assert_true(
    @pipeline.reassemble_segments(bad_cl)
    is Err(@pipeline.TotalLengthMismatch(_)),
  )
  let missing_cl = bpp_seg_remove_header(base, 1, "Content-Length")
  assert_true(
    @pipeline.reassemble_segments(missing_cl)
    is Err(@pipeline.TotalLengthMismatch(_)),
  )
}

///|
test "bug SEG-10: seeded segment/reassemble round-trip preserves payload and invariants" {
  let mut state = 0x5eed1234L
  for round in 0..<24 {
    state = bpp_lcg_next(state)
    let len = 1 + (state % 300L).to_int()
    let max_seg = 1 + ((state >> 9) % 40L).to_int()
    let payload = Bytes::makei(len, i => ((i * 37 + round * 11) % 251).to_byte())
    let rec = @codec.make_record(
      @header.Warc1_1,
      [
        ("WARC-Type", "resource"),
        ("WARC-Record-ID", "<urn:uuid:bpp-seg-rt-\{round}>"),
        ("WARC-Date", "2026-12-24T00:00:00Z"),
        ("WARC-Target-URI", "https://example.org/rt/\{round}"),
        ("Content-Type", "application/octet-stream"),
        ("WARC-Payload-Digest", @digest.format_warc_digest_sha256(payload)),
        ("Content-Length", payload.length().to_string()),
      ],
      payload,
    )
    let segs = @pipeline.segment_record(rec, max_segment_bytes=max_seg).unwrap()
    let expected_count = (len + max_seg - 1) / max_seg
    assert_eq(segs.length(), expected_count)
    for seg in segs {
      assert_true(seg.payload.length() <= max_seg)
      assert_eq(
        seg.header.parse_content_length().unwrap(),
        seg.payload.length().to_int64(),
      )
    }
    if expected_count > 1 {
      assert_eq(segs[0].header.segment_number(), Some(1))
      for i in 1..<segs.length() {
        assert_eq(segs[i].header.segment_number(), Some(i + 1))
        assert_eq(
          segs[i].header.segment_origin_id(),
          Some("<urn:uuid:bpp-seg-rt-\{round}>"),
        )
      }
    }
    let out = @pipeline.reassemble_segments(segs).unwrap()
    assert_eq(out.length(), 1)
    assert_eq(out[0].payload, payload)
    assert_eq(
      out[0].header.payload_digest(),
      Some(@digest.format_warc_digest_sha256(payload)),
    )
    assert_eq(out[0].header.get("WARC-Segment-Number"), None)
  }
}

///|
fn bpp_json_obj(line : String) -> Map[String, Json] raise {
  let parsed = @json.parse(line) catch { _ => fail("invalid JSON: \{line}") }
  match parsed {
    Json::Object(o) => o
    _ => fail("JSON is not an object: \{line}")
  }
}

///|
fn bpp_json_str(obj : Map[String, Json], key : String) -> String? raise {
  match obj.get(key) {
    Some(Json::String(s)) => Some(s)
    Some(_) => fail("expected JSON string for key \{key}")
    None => None
  }
}

///|
fn bpp_json_int(obj : Map[String, Json], key : String) -> Int64? raise {
  match obj.get(key) {
    Some(Json::Number(n, ..)) => Some(n.to_int64())
    Some(_) => fail("expected JSON number for key \{key}")
    None => None
  }
}

///|
fn bpp_has_control(s : String) -> Bool {
  for ch in s {
    let c = ch.to_int()
    if c < 32 || c == 127 {
      return true
    }
  }
  false
}

///|
test "bug EXP-01: CDX-11 strips digest prefix, sanitizes C0/DEL, and skips 1xx responses" {
  let raw = @utf8.encode(
    "HTTP/1.1 100 Continue\r\n\r\nHTTP/1.1 302 Found\r\nLocation: https://example.org/new path\r\nContent-Type: text/html\r\nContent-Length: 0\r\n\r\n",
  )
  let digest = "sha-256:" + @digest.hex_encode(@digest.sha256(b"body"))
  let rec = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "response"),
      ("WARC-Record-ID", "<urn:uuid:bpp-exp-01>"),
      ("WARC-Date", "2026-12-24T00:00:00Z"),
      ("WARC-Target-URI", "https://example.org/a b\u0001"),
      ("Content-Type", "application/http; msgtype=response"),
      ("WARC-Payload-Digest", digest),
      ("Content-Length", raw.length().to_string()),
    ],
    raw,
  )
  let cdx = @pipeline.export_cdx11(
    [rec],
    filename="my file\u007f.warc",
    include_header=false,
  )
  assert_false(bpp_has_control(cdx))
  let cols : Array[String] = []
  for c in cdx.split(" ") {
    cols.push(c.to_owned())
  }
  assert_eq(cols.length(), 11)
  assert_eq(cols[2], "https://example.org/a%20b%01")
  assert_eq(cols[3], "text/html")
  assert_eq(cols[4], "302")
  assert_eq(cols[5], @digest.hex_encode(@digest.sha256(b"body")))
  assert_eq(cols[6], "https://example.org/new%20path")
  assert_eq(cols[10], "my%20file%7F.warc")
  // DEL-only filename (no space) must still be escaped.
  let cdx_del = @pipeline.export_cdx11(
    [rec],
    filename="del\u007f.warc",
    include_header=false,
  )
  assert_false(bpp_has_control(cdx_del))
  let cols_del : Array[String] = []
  for c in cdx_del.split(" ") {
    cols_del.push(c.to_owned())
  }
  assert_eq(cols_del[10], "del%7F.warc")
  // Empty filename becomes "-".
  let cdx_empty = @pipeline.export_cdx11(
    [rec],
    filename="",
    include_header=false,
  )
  let cols_empty : Array[String] = []
  for c in cdx_empty.split(" ") {
    cols_empty.push(c.to_owned())
  }
  assert_eq(cols_empty[10], "-")
}

///|
test "bug EXP-02: JSONL skips 1xx, frames Content-Length, and fails closed on unsupported/stacked encodings" {
  let body = b"hello"
  let interim = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "response"),
      ("WARC-Record-ID", "<urn:uuid:bpp-exp-02-interim>"),
      ("WARC-Date", "2026-12-24T00:00:00Z"),
      ("WARC-Target-URI", "https://example.org/interim"),
      ("Content-Type", "application/http; msgtype=response"),
      ("Content-Length", "0"),
    ],
    @utf8.encode(
      "HTTP/1.1 100 Continue\r\n\r\nHTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 5\r\n\r\n",
    ) +
    body,
  )
  let interim_obj = bpp_json_obj(@pipeline.export_jsonl([interim]))
  assert_eq(bpp_json_int(interim_obj, "status"), Some(200L))
  assert_eq(bpp_json_str(interim_obj, "text"), Some("hello"))
  let make_enc = fn(enc : String) -> @codec.WarcRecord {
    @codec.make_record(
      @header.Warc1_1,
      [
        ("WARC-Type", "response"),
        ("WARC-Record-ID", "<urn:uuid:bpp-exp-02-\{enc}>"),
        ("WARC-Date", "2026-12-24T00:00:00Z"),
        ("WARC-Target-URI", "https://example.org/enc"),
        ("Content-Type", "application/http; msgtype=response"),
        ("Content-Length", "0"),
      ],
      @utf8.encode(
        "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Encoding: " +
        enc +
        "\r\nContent-Length: 5\r\n\r\nhello",
      ),
    )
  }
  for enc in ["br", "deflate", "gzip, gzip", "gzip, br"] {
    let obj = bpp_json_obj(@pipeline.export_jsonl([make_enc(enc)]))
    assert_true(!obj.contains("text"))
  }
  let identity = bpp_json_obj(@pipeline.export_jsonl([make_enc("identity")]))
  assert_eq(bpp_json_str(identity, "text"), Some("hello"))
  // Content-Length framing: body shorter than declared must not read past the record.
  let short = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "response"),
      ("WARC-Record-ID", "<urn:uuid:bpp-exp-02-short>"),
      ("WARC-Date", "2026-12-24T00:00:00Z"),
      ("WARC-Target-URI", "https://example.org/short"),
      ("Content-Type", "application/http; msgtype=response"),
      ("Content-Length", "0"),
    ],
    @utf8.encode(
      "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 100\r\n\r\nabc",
    ),
  )
  let short_obj = bpp_json_obj(@pipeline.export_jsonl([short]))
  assert_eq(bpp_json_str(short_obj, "text"), Some("abc"))
  // Excess trailing bytes beyond Content-Length are truncated.
  let excess = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "response"),
      ("WARC-Record-ID", "<urn:uuid:bpp-exp-02-excess>"),
      ("WARC-Date", "2026-12-24T00:00:00Z"),
      ("WARC-Target-URI", "https://example.org/excess"),
      ("Content-Type", "application/http; msgtype=response"),
      ("Content-Length", "0"),
    ],
    @utf8.encode(
      "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 3\r\n\r\nabcdef",
    ),
  )
  let excess_obj = bpp_json_obj(@pipeline.export_jsonl([excess]))
  assert_eq(bpp_json_str(excess_obj, "text"), Some("abc"))
}

///|
test "bug EXP-03: JSONL gzip and UTF-8 prefix decoding is bounded and UTF-8 safe" {
  let long_text = "abcdefghij".repeat(2000)
  let long_bytes = @utf8.encode(long_text)
  let gz = @gzip.compress(long_bytes, level=6)
  let rec = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "response"),
      ("WARC-Record-ID", "<urn:uuid:bpp-exp-03-gz>"),
      ("WARC-Date", "2026-12-24T00:00:00Z"),
      ("WARC-Target-URI", "https://example.org/gz"),
      ("Content-Type", "application/http; msgtype=response"),
      ("Content-Length", "0"),
    ],
    @utf8.encode(
      "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Encoding: gzip\r\nContent-Length: " +
      gz.length().to_string() +
      "\r\n\r\n",
    ) +
    gz,
  )
  let obj = bpp_json_obj(
    @pipeline.export_jsonl([rec], options={
      include_body_text: true,
      max_body_chars: 10,
    }),
  )
  assert_eq(bpp_json_str(obj, "text"), Some("abcdefghij"))
  // Multibyte UTF-8 truncation must never split a code point.
  let multi = "é世界".repeat(50)
  let multi_bytes = @utf8.encode(multi)
  let multi_rec = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "response"),
      ("WARC-Record-ID", "<urn:uuid:bpp-exp-03-multi>"),
      ("WARC-Date", "2026-12-24T00:00:00Z"),
      ("WARC-Target-URI", "https://example.org/multi"),
      ("Content-Type", "application/http; msgtype=response"),
      ("Content-Length", "0"),
    ],
    @utf8.encode(
      "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: " +
      multi_bytes.length().to_string() +
      "\r\n\r\n",
    ) +
    multi_bytes,
  )
  for max_chars in [1, 2, 3, 5, 17] {
    let m = bpp_json_obj(
      @pipeline.export_jsonl([multi_rec], options={
        include_body_text: true,
        max_body_chars: max_chars,
      }),
    )
    let text = bpp_json_str(m, "text").unwrap()
    let mut count = 0
    for _ in text {
      count = count + 1
    }
    assert_eq(count, max_chars)
    assert_true(multi.has_prefix(text))
  }
  // Gzip bomb prefix is bounded by max_body_chars.
  let bomb_plain = Bytes::make(1048576, b'a')
  let bomb_gz = @gzip.compress(bomb_plain, level=6)
  let bomb_rec = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "response"),
      ("WARC-Record-ID", "<urn:uuid:bpp-exp-03-bomb>"),
      ("WARC-Date", "2026-12-24T00:00:00Z"),
      ("WARC-Target-URI", "https://example.org/bomb"),
      ("Content-Type", "application/http; msgtype=response"),
      ("Content-Length", "0"),
    ],
    @utf8.encode(
      "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Encoding: gzip\r\nContent-Length: " +
      bomb_gz.length().to_string() +
      "\r\n\r\n",
    ) +
    bomb_gz,
  )
  let bomb_obj = bpp_json_obj(
    @pipeline.export_jsonl([bomb_rec], options={
      include_body_text: true,
      max_body_chars: 12,
    }),
  )
  assert_eq(bpp_json_str(bomb_obj, "text"), Some("aaaaaaaaaaaa"))
  // Excessive empty gzip members fail closed instead of looping.
  let empty_buf = @buffer.Buffer()
  let empty_member = @gzip.compress(b"")
  for _ in 0..<300 {
    empty_buf.write_bytesview(empty_member[:])
  }
  empty_buf.write_bytesview(@gzip.compress(b"hello")[:])
  let empty_gz = empty_buf.to_bytes()
  let empty_rec = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "response"),
      ("WARC-Record-ID", "<urn:uuid:bpp-exp-03-empty-members>"),
      ("WARC-Date", "2026-12-24T00:00:00Z"),
      ("WARC-Target-URI", "https://example.org/empty-members"),
      ("Content-Type", "application/http; msgtype=response"),
      ("Content-Length", "0"),
    ],
    @utf8.encode(
      "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Encoding: gzip\r\nContent-Length: " +
      empty_gz.length().to_string() +
      "\r\n\r\n",
    ) +
    empty_gz,
  )
  let empty_obj = bpp_json_obj(@pipeline.export_jsonl([empty_rec]))
  assert_true(!empty_obj.contains("text"))
}

///|
test "bug EXP-04: JSONL omits body text for revisit and continuation records" {
  let revisit = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "revisit"),
      ("WARC-Record-ID", "<urn:uuid:bpp-exp-04-revisit>"),
      ("WARC-Date", "2026-12-24T00:00:00Z"),
      ("WARC-Target-URI", "https://example.org/revisit"),
      ("Content-Type", "application/http; msgtype=response"),
      ("Content-Length", "0"),
    ],
    @utf8.encode(
      "HTTP/1.1 304 Not Modified\r\nContent-Type: text/html\r\n\r\n<html>ignored</html>",
    ),
  )
  let rev_obj = bpp_json_obj(@pipeline.export_jsonl([revisit]))
  assert_true(!rev_obj.contains("text"))
  assert_eq(bpp_json_int(rev_obj, "status"), Some(304L))
  assert_eq(bpp_json_str(rev_obj, "mime"), Some("text/html"))
  let cont = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "continuation"),
      ("WARC-Record-ID", "<urn:uuid:bpp-exp-04-cont>"),
      ("WARC-Date", "2026-12-24T00:00:00Z"),
      ("WARC-Target-URI", "https://example.org/cont"),
      ("WARC-Segment-Origin-ID", "<urn:uuid:bpp-exp-04-origin>"),
      ("WARC-Segment-Number", "2"),
      ("Content-Type", "text/plain"),
      ("Content-Length", "5"),
    ],
    b"hello",
  )
  let cont_obj = bpp_json_obj(@pipeline.export_jsonl([cont]))
  assert_true(!cont_obj.contains("text"))
  assert_eq(bpp_json_str(cont_obj, "mime"), Some("text/plain"))
  let resource = @codec.build_resource(
    record_id="<urn:uuid:bpp-exp-04-res>",
    date="2026-12-24T00:00:00Z",
    target_uri="https://example.org/res",
    content_type="text/plain",
    b"hello",
  )
  let res_obj = bpp_json_obj(@pipeline.export_jsonl([resource]))
  assert_eq(bpp_json_str(res_obj, "text"), Some("hello"))
}

///|
test "bug EXP-05: JSONL escaping round-trips controls/unicode and rejects invalid UTF-8" {
  let tricky = "quote\" slash\\ bs\u0008 ff\u000c nl\n cr\r tab\t nul\u0000 ctrl\u0001 del\u007f é世"
  let rec = @codec.build_resource(
    record_id="<urn:uuid:bpp-exp-05-tricky>",
    date="2026-12-24T00:00:00Z",
    target_uri="https://example.org/tricky",
    content_type="text/plain; charset=utf-8",
    @utf8.encode(tricky),
  )
  let obj = bpp_json_obj(@pipeline.export_jsonl([rec]))
  assert_eq(bpp_json_str(obj, "text"), Some(tricky))
  let bad = @codec.build_resource(
    record_id="<urn:uuid:bpp-exp-05-bad>",
    date="2026-12-24T00:00:00Z",
    target_uri="https://example.org/bad",
    content_type="text/plain",
    b"ok\xff\xfe",
  )
  let bad_obj = bpp_json_obj(@pipeline.export_jsonl([bad]))
  assert_true(!bad_obj.contains("text"))
  let bin = @codec.build_resource(
    record_id="<urn:uuid:bpp-exp-05-bin>",
    date="2026-12-24T00:00:00Z",
    target_uri="https://example.org/bin",
    content_type="application/octet-stream",
    b"abc",
  )
  let bin_obj = bpp_json_obj(@pipeline.export_jsonl([bin]))
  assert_true(!bin_obj.contains("text"))
}

///|
test "bug EXP-06: filter_records, matches_filter, and extract_subset stay in parity" {
  let resp_ok = @codec.build_response(
    record_id="<urn:uuid:bpp-exp-06-ok>",
    date="2026-12-24T00:00:00Z",
    target_uri="https://example.org/page",
    b"HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: 5\r\n\r\nhello",
  )
  let resp_404 = @codec.build_response(
    record_id="<urn:uuid:bpp-exp-06-404>",
    date="2026-12-25T00:00:00Z",
    target_uri="https://example.org/missing",
    b"HTTP/1.1 404 Not Found\r\nContent-Type: text/html\r\nContent-Length: 4\r\n\r\nnope",
  )
  let json_res = @codec.build_resource(
    record_id="<urn:uuid:bpp-exp-06-json>",
    date="2026-12-26T00:00:00Z",
    target_uri="https://example.org/data.json",
    content_type="application/json",
    b"{\"a\":1}",
  )
  let warcinfo = @codec.build_warcinfo(
    record_id="<urn:uuid:bpp-exp-06-wi>",
    date="2026-12-24T00:00:00Z",
    b"software: moon-warc\r\n",
  )
  let req = @codec.build_request(
    record_id="<urn:uuid:bpp-exp-06-req>",
    date="2026-12-24T00:00:00Z",
    target_uri="https://example.org/page",
    b"GET /page HTTP/1.1\r\nHost: example.org\r\n\r\n",
  )
  let records = [resp_ok, resp_404, json_res, warcinfo, req]
  let filters : Array[@pipeline.ArchiveFilter] = [
    @pipeline.ArchiveFilter::all(),
    @pipeline.ArchiveFilter::new(warc_types=[@header.Response]),
    @pipeline.ArchiveFilter::new(status_min=200, status_max=299),
    @pipeline.ArchiveFilter::new(mime_prefix="text/"),
    @pipeline.ArchiveFilter::new(surt_prefix="org,example)/page"),
    @pipeline.ArchiveFilter::new(
      date_from="2026-12-24T00:00:00Z",
      date_to="2026-12-25T23:59:59Z",
    ),
    @pipeline.ArchiveFilter::new(
      warc_types=[@header.Response, @header.Resource],
      mime_prefix="application/",
    ),
  ]
  for filter in filters {
    let matched : Array[@codec.WarcRecord] = []
    for rec in records {
      if @pipeline.matches_filter(rec, filter) {
        matched.push(rec)
      }
    }
    let filtered = @pipeline.filter_records(records, filter)
    assert_eq(filtered.length(), matched.length())
    for i in 0..<matched.length() {
      assert_eq(filtered[i].header.record_id(), matched[i].header.record_id())
    }
    let with_wi = @pipeline.filter_records(
      records,
      filter,
      include_warcinfo=true,
    )
    let expected_wi_len = matched.length() +
      (if filter.warc_types is Some(_) ||
        filter.surt_prefix is Some(_) ||
        filter.mime_prefix is Some(_) ||
        filter.status_min is Some(_) ||
        filter.status_max is Some(_) ||
        filter.date_from is Some(_) ||
        filter.date_to is Some(_) {
        if @pipeline.matches_filter(warcinfo, filter) {
          0
        } else {
          1
        }
      } else {
        0
      })
    assert_eq(with_wi.length(), expected_wi_len)
    let subset = @pipeline.extract_subset(
      records,
      filter,
      include_warcinfo=true,
    )
    let parsed = @codec.parse_all(subset).unwrap()
    assert_eq(parsed.length(), with_wi.length())
    for i in 0..<parsed.length() {
      assert_eq(parsed[i].header.record_id(), with_wi[i].header.record_id())
      assert_eq(parsed[i].payload, with_wi[i].payload)
    }
    let subset_no_wi = @pipeline.extract_subset(
      records,
      filter,
      include_warcinfo=false,
    )
    let parsed_no_wi = @codec.parse_all(subset_no_wi).unwrap()
    assert_eq(parsed_no_wi.length(), filtered.length())
  }
}

///|
fn bpp_wacz_single_plain(
  rec : @codec.WarcRecord,
  cdx_override~ : String? = None,
  archive_path~ : String = "archive/data.warc",
  raw_deflate_names~ : Array[String] = [],
  extra_entries~ : Array[(String, Bytes)] = [],
  extra_resources~ : Array[String] = [],
  dp_extra~ : String = "",
  dd_algo~ : String = "sha256",
  dp_override~ : String? = None,
  dd_override~ : String? = None,
  index_path~ : String = "indexes/index.cdx",
  index_bytes~ : Bytes? = None,
) -> Bytes {
  let wire = @codec.encode_record(rec, auto_digest=true)
  let parsed = @codec.parse_all(wire).unwrap()
  let p = parsed[0]
  let cdx_line = match cdx_override {
    Some(s) => s
    None =>
      bpp_cdxj_line(
        "org,example)/x",
        "20261224000000",
        "https://example.org/x",
        "text/plain",
        200,
        @digest.format_warc_digest_sha256(p.payload),
        p.record_length.to_int(),
        p.offset.to_int(),
        "data.warc",
        "resource",
      )
  }
  let cdx_bytes = match index_bytes {
    Some(b) => b
    None => @utf8.encode(cdx_line)
  }
  let pages_bytes = @utf8.encode(
    "{\"format\":\"json-pages-1.0\",\"id\":\"pages\",\"title\":\"All Pages\"}\n",
  )
  let resources : Array[String] = [
    bpp_resource_json("data.warc", archive_path, wire),
    bpp_resource_json("index.cdx", index_path, cdx_bytes),
    bpp_resource_json("pages.jsonl", "pages/pages.jsonl", pages_bytes),
  ]
  for r in extra_resources {
    resources.push(r)
  }
  let dp_bytes = match dp_override {
    Some(s) => @utf8.encode(s)
    None => @utf8.encode(bpp_datapackage_json(resources, extra=dp_extra))
  }
  let dd_bytes = match dd_override {
    Some(s) => @utf8.encode(s)
    None => {
      let hash = if dd_algo == "md5" {
        bpp_md5_uri(dp_bytes[:])
      } else {
        bpp_sha256_uri(dp_bytes[:])
      }
      @utf8.encode("{\"path\":\"datapackage.json\",\"hash\":\"\{hash}\"}")
    }
  }
  let entries : Array[(String, Bytes)] = [
    (archive_path, wire),
    (index_path, cdx_bytes),
    ("pages/pages.jsonl", pages_bytes),
    ("datapackage.json", dp_bytes),
    ("datapackage-digest.json", dd_bytes),
  ]
  for pair in extra_entries {
    entries.push(pair)
  }
  bpp_build_zip(entries, raw_deflate_names)
}

///|
test "bug WACZ-01: gzip-magic .warc archive and md5 hashes are accepted; unsupported hashes rejected" {
  let body = b"<html><head><title>Gzip Magic</title></head><body>ok</body></html>"
  let rec = bpp_http_response_record(
    "<urn:uuid:bpp-wacz-01>", "2026-12-24T00:00:00Z", "https://example.org/gz", body,
  )
  let gz_wire = @codec.encode_record_gz(rec, level=6)
  let digest = "sha-256:" + @digest.hex_encode(@digest.sha256(body))
  let cdx = bpp_cdxj_line(
    "org,example)/gz",
    "20261224000000",
    "https://example.org/gz",
    "text/html",
    200,
    digest,
    gz_wire.length(),
    0,
    "data.warc",
    "response",
  )
  // Archive path is .warc (no .gz) but content is a gzip member.
  let wacz = bpp_make_wacz("archive/data.warc", gz_wire, cdx)
  let insp = @pipeline.verify_wacz(wacz[:]).unwrap()
  assert_eq(insp.range_verified_records, 1)
  assert_eq(insp.archive_paths, ["archive/data.warc"])
  // MD5 datapackage-digest and MD5 resource hashes are accepted.
  let cdx_bytes = @utf8.encode(cdx)
  let pages_bytes = @utf8.encode(
    "{\"format\":\"json-pages-1.0\",\"id\":\"pages\",\"title\":\"All Pages\"}\n",
  )
  let resources = [
    bpp_resource_json("data.warc", "archive/data.warc", gz_wire, algo="md5"),
    bpp_resource_json("index.cdx", "indexes/index.cdx", cdx_bytes, algo="md5"),
    bpp_resource_json(
      "pages.jsonl",
      "pages/pages.jsonl",
      pages_bytes,
      algo="md5",
    ),
  ]
  let dp_bytes = @utf8.encode(bpp_datapackage_json(resources))
  let dd_bytes = @utf8.encode(
    "{\"path\":\"datapackage.json\",\"hash\":\"\{bpp_md5_uri(dp_bytes[:])}\"}",
  )
  let md5_wacz = bpp_build_zip(
    [
      ("archive/data.warc", gz_wire),
      ("indexes/index.cdx", cdx_bytes),
      ("pages/pages.jsonl", pages_bytes),
      ("datapackage.json", dp_bytes),
      ("datapackage-digest.json", dd_bytes),
    ],
    [],
  )
  let md5_insp = @pipeline.verify_wacz(md5_wacz[:]).unwrap()
  assert_eq(md5_insp.range_verified_records, 1)
  // Unsupported hash algorithm fails closed.
  let bad_dd = @utf8.encode(
    "{\"path\":\"datapackage.json\",\"hash\":\"sha1:deadbeef\"}",
  )
  let bad_wacz = bpp_build_zip(
    [
      ("archive/data.warc", gz_wire),
      ("indexes/index.cdx", cdx_bytes),
      ("pages/pages.jsonl", pages_bytes),
      ("datapackage.json", dp_bytes),
      ("datapackage-digest.json", bad_dd),
    ],
    [],
  )
  match @pipeline.verify_wacz(bad_wacz[:]) {
    Err(@pipeline.WaczError(msg)) =>
      assert_true(msg.contains("unsupported hash algorithm"))
    _ => fail("expected unsupported hash algorithm rejection")
  }
}

///|
test "bug WACZ-02: pages.jsonl title extraction handles quotes, comments, script/style/textarea, gzip, and invalid dates" {
  let make_html = fn(
    id : String,
    date : String,
    url : String,
    raw : Bytes,
    enc : String,
  ) -> @codec.WarcRecord {
    let mut hdr = "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\n"
    if !enc.is_empty() {
      hdr = hdr + "Content-Encoding: " + enc + "\r\n"
    }
    hdr = hdr + "Content-Length: " + raw.length().to_string() + "\r\n\r\n"
    @codec.build_response(
      record_id=id,
      date~,
      target_uri=url,
      @utf8.encode(hdr) + raw,
    )
  }
  let recs : Array[@codec.WarcRecord] = [
    make_html(
      "<urn:uuid:bpp-wacz-02-1>", "2026-12-24T00:00:00Z", "https://example.org/entity",
      b"<html><head><title>  Hello &amp; World  </title></head></html>", "",
    ),
    make_html(
      "<urn:uuid:bpp-wacz-02-2>", "2026-12-24T00:00:01Z", "https://example.org/no-title",
      b"<html><body>no title</body></html>", "",
    ),
    make_html(
      "<urn:uuid:bpp-wacz-02-3>",
      "2026-12-24T00:00:02Z",
      "https://example.org/gzip-title",
      @gzip.compress(b"<html><head><title>Gzip Title</title></head></html>"),
      "gzip",
    ),
    make_html(
      "<urn:uuid:bpp-wacz-02-4>", "not-a-date", "https://example.org/bad-date", b"<html><head><title>Bad Date</title></head></html>",
      "",
    ),
    make_html(
      "<urn:uuid:bpp-wacz-02-5>", "2026-12-24T00:00:03Z", "https://example.org/script",
      b"<html><head><script>var x = \"<title>bad</title>\";</script><title>Good</title></head></html>",
      "",
    ),
    make_html(
      "<urn:uuid:bpp-wacz-02-6>", "2026-12-24T00:00:04Z", "https://example.org/textarea",
      b"<html><head><textarea><title>bad</title></textarea><title>Good</title></head></html>",
      "",
    ),
    make_html(
      "<urn:uuid:bpp-wacz-02-7>", "2026-12-24T00:00:05Z", "https://example.org/comment",
      b"<html><head><!-- <title>bad</title> --><title>Good</title></head></html>",
      "",
    ),
    make_html(
      "<urn:uuid:bpp-wacz-02-8>", "2026-12-24T00:00:06Z", "https://example.org/title-bar",
      b"<html><head><title-bar>bad</title-bar><title>Good</title></head></html>",
      "",
    ),
    make_html(
      "<urn:uuid:bpp-wacz-02-9>", "2026-12-24T00:00:07Z", "https://example.org/quoted",
      b"<html><head><title data-x=\">\">Quoted</title></head></html>", "",
    ),
    make_html(
      "<urn:uuid:bpp-wacz-02-10>", "2026-12-24T00:00:08Z", "https://example.org/dup",
      b"<html><head><title>First</title></head></html>", "",
    ),
    make_html(
      "<urn:uuid:bpp-wacz-02-11>", "2026-12-24T00:00:08Z", "https://example.org/dup",
      b"<html><head><title>Second</title></head></html>", "",
    ),
  ]
  let pages = @pipeline.build_wacz_pages_jsonl(recs)
  let lines : Array[String] = []
  for lv in pages.split("\n") {
    let l = lv.trim().to_owned()
    if !l.is_empty() {
      lines.push(l)
    }
  }
  assert_eq(lines.length(), 10)
  let header = bpp_json_obj(lines[0])
  assert_eq(bpp_json_str(header, "format"), Some("json-pages-1.0"))
  let titles : Array[(String, String)] = []
  for i in 1..<lines.length() {
    let o = bpp_json_obj(lines[i])
    titles.push(
      (bpp_json_str(o, "url").unwrap(), bpp_json_str(o, "title").unwrap()),
    )
  }
  assert_eq(titles[0], ("https://example.org/entity", "Hello & World"))
  assert_eq(
    titles[1],
    ("https://example.org/no-title", "https://example.org/no-title"),
  )
  assert_eq(titles[2], ("https://example.org/gzip-title", "Gzip Title"))
  assert_eq(titles[3], ("https://example.org/script", "Good"))
  assert_eq(titles[4], ("https://example.org/textarea", "Good"))
  assert_eq(titles[5], ("https://example.org/comment", "Good"))
  assert_eq(titles[6], ("https://example.org/title-bar", "Good"))
  assert_eq(titles[7], ("https://example.org/quoted", "Quoted"))
  assert_eq(titles[8], ("https://example.org/dup", "First"))
}

///|
test "bug WACZ-03: package_wacz sanitizes traversal/control filenames and verify_wacz rejects unsafe resource paths" {
  let rec = @codec.build_resource(
    record_id="<urn:uuid:bpp-wacz-03>",
    date="2026-12-24T00:00:00Z",
    target_uri="https://example.org/x",
    content_type="text/plain",
    b"hello",
  )
  let gz = @codec.encode_all_gz([rec])
  let pkg = @pipeline.package_wacz(
    [rec],
    gz,
    warc_filename="../../evil/data.warc.gz",
    index_filename="../x.cdx",
  ).unwrap()
  assert_eq(pkg.warc_entry_path, "archive/data.warc.gz")
  assert_eq(pkg.index_entry_path, "indexes/x.cdx")
  assert_true(@pipeline.verify_wacz(pkg.bytes[:]) is Ok(_))
  let pkg2 = @pipeline.package_wacz(
    [rec],
    gz,
    warc_filename="bad\u007f\u0085name.warc.gz",
    index_filename="evil.txt",
  ).unwrap()
  assert_eq(pkg2.warc_entry_path, "archive/data.warc.gz")
  assert_eq(pkg2.index_entry_path, "indexes/index.cdx")
  let pkg3 = @pipeline.package_wacz(
    [rec],
    gz,
    warc_filename="..",
    index_filename="..",
  ).unwrap()
  assert_eq(pkg3.warc_entry_path, "archive/data.warc.gz")
  assert_eq(pkg3.index_entry_path, "indexes/index.cdx")
  // Unsafe resource paths in datapackage.json are rejected before extraction.
  for
    bad_path in [
      "archive/../evil", "C:/evil", "archive\\evil", "archive/\u0001evil", "/archive/evil",
      "archive/evil/", "archive//evil",
    ] {
    let cdx_bytes = @utf8.encode("")
    let pages_bytes = @utf8.encode(
      "{\"format\":\"json-pages-1.0\",\"id\":\"pages\",\"title\":\"All Pages\"}\n",
    )
    let resources = [
      bpp_resource_json("data.warc", "archive/data.warc", gz),
      bpp_resource_json("index.cdx", "indexes/index.cdx", cdx_bytes),
      bpp_resource_json("pages.jsonl", "pages/pages.jsonl", pages_bytes),
      bpp_resource_json("evil", bad_path, b"x"),
    ]
    let dp_bytes = @utf8.encode(bpp_datapackage_json(resources))
    let dd_bytes = @utf8.encode(
      "{\"path\":\"datapackage.json\",\"hash\":\"\{bpp_sha256_uri(dp_bytes[:])}\"}",
    )
    let wacz = bpp_build_zip(
      [
        ("archive/data.warc", gz),
        ("indexes/index.cdx", cdx_bytes),
        ("pages/pages.jsonl", pages_bytes),
        ("datapackage.json", dp_bytes),
        ("datapackage-digest.json", dd_bytes),
      ],
      [],
    )
    match @pipeline.verify_wacz(wacz[:]) {
      Err(@pipeline.WaczError(msg)) =>
        assert_true(msg.contains("invalid WACZ resource path"))
      _ => fail("expected unsafe path rejection for \{bad_path}")
    }
  }
}

///|
test "bug WACZ-04: duplicate JSON keys and non-integer number representations are rejected" {
  let rec = @codec.build_resource(
    record_id="<urn:uuid:bpp-wacz-04>",
    date="2026-12-24T00:00:00Z",
    target_uri="https://example.org/x",
    content_type="text/plain",
    b"hello",
  )
  let wire = @codec.encode_record(rec, auto_digest=true)
  let cdx = bpp_cdxj_line(
    "org,example)/x",
    "20261224000000",
    "https://example.org/x",
    "text/plain",
    200,
    @digest.format_warc_digest_sha256(b"hello"),
    wire.length(),
    0,
    "data.warc",
    "resource",
  )
  let cdx_bytes = @utf8.encode(cdx)
  let pages_bytes = @utf8.encode(
    "{\"format\":\"json-pages-1.0\",\"id\":\"pages\",\"title\":\"All Pages\"}\n",
  )
  let resources = [
    bpp_resource_json("data.warc", "archive/data.warc", wire),
    bpp_resource_json("index.cdx", "indexes/index.cdx", cdx_bytes),
    bpp_resource_json("pages.jsonl", "pages/pages.jsonl", pages_bytes),
  ]
  let good_dp = bpp_datapackage_json(resources)
  let build = fn(
    dp : String,
    dd : String,
    cdx_b : Bytes,
    pages_b : Bytes,
  ) -> Bytes {
    bpp_build_zip(
      [
        ("archive/data.warc", wire),
        ("indexes/index.cdx", cdx_b),
        ("pages/pages.jsonl", pages_b),
        ("datapackage.json", @utf8.encode(dp)),
        ("datapackage-digest.json", @utf8.encode(dd)),
      ],
      [],
    )
  }
  // Duplicate key in datapackage.json.
  let dup_dp = "{\"profile\":\"data-package\",\"profile\":\"data-package\",\"wacz_version\":\"1.1.1\",\"resources\":[" +
    resources[0] +
    "," +
    resources[1] +
    "," +
    resources[2] +
    "]}"
  let dup_dd = "{\"path\":\"datapackage.json\",\"hash\":\"\{bpp_sha256_uri(@utf8.encode(dup_dp)[:])}\"}"
  match
    @pipeline.verify_wacz(build(dup_dp, dup_dd, cdx_bytes, pages_bytes)[:]) {
    Err(@pipeline.WaczError(msg)) =>
      assert_true(msg.contains("datapackage.json is not valid JSON"))
    _ => fail("expected duplicate datapackage key rejection")
  }
  // Duplicate key in datapackage-digest.json.
  let dup_dd2 = "{\"path\":\"datapackage.json\",\"path\":\"datapackage.json\",\"hash\":\"\{bpp_sha256_uri(@utf8.encode(good_dp)[:])}\"}"
  match
    @pipeline.verify_wacz(build(good_dp, dup_dd2, cdx_bytes, pages_bytes)[:]) {
    Err(@pipeline.WaczError(msg)) =>
      assert_true(msg.contains("datapackage-digest.json is not valid JSON"))
    _ => fail("expected duplicate digest key rejection")
  }
  // Duplicate key in pages.jsonl.
  let dup_pages = @utf8.encode(
    "{\"format\":\"json-pages-1.0\",\"id\":\"pages\",\"title\":\"All Pages\"}\n{\"url\":\"https://example.org/x\",\"url\":\"https://example.org/y\",\"ts\":\"2026-12-24T00:00:00Z\"}\n",
  )
  let dup_pages_res = [
    resources[0],
    resources[1],
    bpp_resource_json("pages.jsonl", "pages/pages.jsonl", dup_pages),
  ]
  let dup_pages_dp = bpp_datapackage_json(dup_pages_res)
  let dup_pages_dd = "{\"path\":\"datapackage.json\",\"hash\":\"\{bpp_sha256_uri(@utf8.encode(dup_pages_dp)[:])}\"}"
  match
    @pipeline.verify_wacz(
      build(dup_pages_dp, dup_pages_dd, cdx_bytes, dup_pages)[:],
    ) {
    Err(@pipeline.WaczError(msg)) =>
      assert_true(msg.contains("invalid JSON in pages/pages.jsonl"))
    _ => fail("expected duplicate pages key rejection")
  }
  // Duplicate key in CDXJ JSON payload.
  let dup_cdx = @utf8.encode(
    "org,example)/x 20261224000000 {\"url\":\"https://example.org/x\",\"url\":\"https://example.org/y\",\"filename\":\"data.warc\",\"offset\":0,\"length\":1}\n",
  )
  let dup_cdx_res = [
    resources[0],
    bpp_resource_json("index.cdx", "indexes/index.cdx", dup_cdx),
    resources[2],
  ]
  let dup_cdx_dp = bpp_datapackage_json(dup_cdx_res)
  let dup_cdx_dd = "{\"path\":\"datapackage.json\",\"hash\":\"\{bpp_sha256_uri(@utf8.encode(dup_cdx_dp)[:])}\"}"
  match
    @pipeline.verify_wacz(
      build(dup_cdx_dp, dup_cdx_dd, dup_cdx, pages_bytes)[:],
    ) {
    Err(@pipeline.WaczError(msg)) =>
      assert_true(msg.contains("invalid JSON payload in WACZ CDXJ line"))
    _ => fail("expected duplicate CDXJ key rejection")
  }
  // Non-integer bytes representation (1.0) must be rejected.
  let float_dp = good_dp.replace(
    old="\"bytes\":\{wire.length()}",
    new="\"bytes\":1.0",
  )
  let float_dd = "{\"path\":\"datapackage.json\",\"hash\":\"\{bpp_sha256_uri(@utf8.encode(float_dp)[:])}\"}"
  match
    @pipeline.verify_wacz(build(float_dp, float_dd, cdx_bytes, pages_bytes)[:]) {
    Err(@pipeline.WaczError(msg)) =>
      assert_true(msg.contains("non-numeric bytes"))
    _ => fail("expected float bytes rejection")
  }
}

///|
test "bug WACZ-05: CDXJ url/status validation and multi-space line splitting" {
  let rec = @codec.build_resource(
    record_id="<urn:uuid:bpp-wacz-05>",
    date="2026-12-24T00:00:00Z",
    target_uri="https://example.org/x",
    content_type="text/plain",
    b"hello",
  )
  let wire = @codec.encode_record(rec, auto_digest=true)
  let base_json = "{\"url\":\"https://example.org/x\",\"mime\":\"text/plain\",\"status\":200,\"digest\":\"sha-256:abc\",\"length\":" +
    wire.length().to_string() +
    ",\"offset\":0,\"filename\":\"data.warc\",\"warc-type\":\"resource\"}"
  let build_cdx = fn(cdx_text : String) -> Bytes {
    let cdx_bytes = @utf8.encode(cdx_text)
    let pages_bytes = @utf8.encode(
      "{\"format\":\"json-pages-1.0\",\"id\":\"pages\",\"title\":\"All Pages\"}\n",
    )
    let resources = [
      bpp_resource_json("data.warc", "archive/data.warc", wire),
      bpp_resource_json("index.cdx", "indexes/index.cdx", cdx_bytes),
      bpp_resource_json("pages.jsonl", "pages/pages.jsonl", pages_bytes),
    ]
    let dp_bytes = @utf8.encode(bpp_datapackage_json(resources))
    let dd_bytes = @utf8.encode(
      "{\"path\":\"datapackage.json\",\"hash\":\"\{bpp_sha256_uri(dp_bytes[:])}\"}",
    )
    bpp_build_zip(
      [
        ("archive/data.warc", wire),
        ("indexes/index.cdx", cdx_bytes),
        ("pages/pages.jsonl", pages_bytes),
        ("datapackage.json", dp_bytes),
        ("datapackage-digest.json", dd_bytes),
      ],
      [],
    )
  }
  // Multiple spaces between fields are tolerated.
  let multi = "org,example)/x   20261224000000   " + base_json + "\n"
  let insp = @pipeline.verify_wacz(build_cdx(multi)[:]).unwrap()
  assert_eq(insp.cdxj_entry_count, 1)
  // Missing url.
  let no_url = "org,example)/x 20261224000000 {\"mime\":\"text/plain\",\"length\":" +
    wire.length().to_string() +
    ",\"offset\":0,\"filename\":\"data.warc\"}\n"
  match @pipeline.verify_wacz(build_cdx(no_url)[:]) {
    Err(@pipeline.WaczError(msg)) => assert_true(msg.contains("missing url"))
    _ => fail("expected missing url rejection")
  }
  // Invalid statuses.
  for bad_status in ["\"abc\"", "-1", "2147483648", "1.5", "true"] {
    let bad_json = base_json.replace(
      old="\"status\":200",
      new="\"status\":" + bad_status,
    )
    let line = "org,example)/x 20261224000000 " + bad_json + "\n"
    match @pipeline.verify_wacz(build_cdx(line)[:]) {
      Err(@pipeline.WaczError(msg)) =>
        assert_true(msg.contains("invalid status field"))
      _ => fail("expected invalid status rejection for \{bad_status}")
    }
  }
  // String status "200" is accepted by json_get_int64.
  let str_status_json = base_json.replace(
    old="\"status\":200",
    new="\"status\":\"200\"",
  )
  let str_line = "org,example)/x 20261224000000 " + str_status_json + "\n"
  assert_true(@pipeline.verify_wacz(build_cdx(str_line)[:]) is Ok(_))
}

///|
test "bug WACZ-06: range slice WARC validation, py-wacz CRLFCRLF padding, gzip magic, and slice dedup" {
  let rec = @codec.build_resource(
    record_id="<urn:uuid:bpp-wacz-06>",
    date="2026-12-24T00:00:00Z",
    target_uri="https://example.org/x",
    content_type="text/plain",
    b"hello",
  )
  let wire = @codec.encode_record(rec, auto_digest=true)
  let digest = @digest.format_warc_digest_sha256(b"hello")
  let make_cdx = fn(
    filename : String,
    offset : Int32,
    length : Int32,
    extra : String,
  ) -> String {
    let line = bpp_cdxj_line(
      "org,example)/x", "20261224000000", "https://example.org/x", "text/plain",
      200, digest, length, offset, filename, "resource",
    )
    if extra.is_empty() {
      line
    } else {
      line + extra
    }
  }
  // py-wacz length excluding trailing CRLFCRLF is accepted via padding.
  let short_len = wire.length() - 4
  let padded = bpp_wacz_single_plain(
    rec,
    cdx_override=Some(make_cdx("data.warc", 0, short_len, "")),
  )
  let insp = @pipeline.verify_wacz(padded[:]).unwrap()
  assert_eq(insp.range_verified_records, 1)
  // Duplicate CDXJ entries for the same slice are counted without re-validating.
  let dup = bpp_wacz_single_plain(
    rec,
    cdx_override=Some(
      make_cdx("data.warc", 0, wire.length(), "") +
      make_cdx("data.warc", 0, wire.length(), ""),
    ),
  )
  let dup_insp = @pipeline.verify_wacz(dup[:]).unwrap()
  assert_eq(dup_insp.cdxj_entry_count, 2)
  assert_eq(dup_insp.range_verified_records, 2)
  // Slice that is not a valid WARC record.
  let bad_slice = bpp_wacz_single_plain(
    rec,
    cdx_override=Some(make_cdx("data.warc", 0, 10, "")),
  )
  match @pipeline.verify_wacz(bad_slice[:]) {
    Err(@pipeline.WaczError(msg)) =>
      assert_true(msg.contains("not a valid WARC record"))
    _ => fail("expected invalid WARC slice rejection")
  }
  // .gz archive path with plain WARC bytes must be rejected.
  let plain_in_gz = bpp_wacz_single_plain(
    rec,
    archive_path="archive/data.warc.gz",
    cdx_override=Some(make_cdx("data.warc.gz", 0, wire.length(), "")),
  )
  match @pipeline.verify_wacz(plain_in_gz[:]) {
    Err(@pipeline.WaczError(msg)) =>
      assert_true(msg.contains("lacks RFC 1952 magic bytes"))
    _ => fail("expected missing gzip magic rejection")
  }
  // Gzip slice with trailing bytes / multiple members must be rejected.
  let gz_wire = @codec.encode_record_gz(rec, level=6)
  let two_members = gz_wire + gz_wire
  // Replace archive bytes with the two-member gzip stream.
  let cdx_bytes = @utf8.encode(
    make_cdx("data.warc.gz", 0, two_members.length(), ""),
  )
  let pages_bytes = @utf8.encode(
    "{\"format\":\"json-pages-1.0\",\"id\":\"pages\",\"title\":\"All Pages\"}\n",
  )
  let resources = [
    bpp_resource_json("data.warc.gz", "archive/data.warc.gz", two_members),
    bpp_resource_json("index.cdx", "indexes/index.cdx", cdx_bytes),
    bpp_resource_json("pages.jsonl", "pages/pages.jsonl", pages_bytes),
  ]
  let dp_bytes = @utf8.encode(bpp_datapackage_json(resources))
  let dd_bytes = @utf8.encode(
    "{\"path\":\"datapackage.json\",\"hash\":\"\{bpp_sha256_uri(dp_bytes[:])}\"}",
  )
  let multi_wacz = bpp_build_zip(
    [
      ("archive/data.warc.gz", two_members),
      ("indexes/index.cdx", cdx_bytes),
      ("pages/pages.jsonl", pages_bytes),
      ("datapackage.json", dp_bytes),
      ("datapackage-digest.json", dd_bytes),
    ],
    [],
  )
  match @pipeline.verify_wacz(multi_wacz[:]) {
    Err(@pipeline.WaczError(msg)) =>
      assert_true(msg.contains("trailing bytes or multiple gzip members"))
    _ => fail("expected multi-member gzip slice rejection")
  }
  // Gzip slice decompressing to non-WARC bytes must be rejected.
  let not_warc = @gzip.compress(b"not a warc record at all")
  let nw_cdx = @utf8.encode(make_cdx("data.warc.gz", 0, not_warc.length(), ""))
  let nw_resources = [
    bpp_resource_json("data.warc.gz", "archive/data.warc.gz", not_warc),
    bpp_resource_json("index.cdx", "indexes/index.cdx", nw_cdx),
    bpp_resource_json("pages.jsonl", "pages/pages.jsonl", pages_bytes),
  ]
  let nw_dp = @utf8.encode(bpp_datapackage_json(nw_resources))
  let nw_dd = @utf8.encode(
    "{\"path\":\"datapackage.json\",\"hash\":\"\{bpp_sha256_uri(nw_dp[:])}\"}",
  )
  let nw_wacz = bpp_build_zip(
    [
      ("archive/data.warc.gz", not_warc),
      ("indexes/index.cdx", nw_cdx),
      ("pages/pages.jsonl", pages_bytes),
      ("datapackage.json", nw_dp),
      ("datapackage-digest.json", nw_dd),
    ],
    [],
  )
  match @pipeline.verify_wacz(nw_wacz[:]) {
    Err(@pipeline.WaczError(msg)) =>
      assert_true(msg.contains("does not begin with WARC/"))
    _ => fail("expected non-WARC gzip slice rejection")
  }
}

///|
test "bug WACZ-07: cumulative index cap counts unrecognized indexes/* and gzip index decompression" {
  let rec = @codec.build_resource(
    record_id="<urn:uuid:bpp-wacz-07>",
    date="2026-12-24T00:00:00Z",
    target_uri="https://example.org/x",
    content_type="text/plain",
    b"hello",
  )
  let wire = @codec.encode_record(rec, auto_digest=true)
  let cdx = bpp_cdxj_line(
    "org,example)/x",
    "20261224000000",
    "https://example.org/x",
    "text/plain",
    200,
    @digest.format_warc_digest_sha256(b"hello"),
    wire.length(),
    0,
    "data.warc",
    "resource",
  )
  let cdx_bytes = @utf8.encode(cdx)
  let pages_bytes = @utf8.encode(
    "{\"format\":\"json-pages-1.0\",\"id\":\"pages\",\"title\":\"All Pages\"}\n",
  )
  // Unrecognized indexes/* file counts toward the cumulative cap: a 2 KiB
  // file must be accepted under the 128 MiB cap (mutation lowering the cap
  // below 2 KiB makes this test fail).
  let notes = Bytes::make(2048, b'n')
  let resources = [
    bpp_resource_json("data.warc", "archive/data.warc", wire),
    bpp_resource_json("index.cdx", "indexes/index.cdx", cdx_bytes),
    bpp_resource_json("notes.txt", "indexes/notes.txt", notes),
    bpp_resource_json("pages.jsonl", "pages/pages.jsonl", pages_bytes),
  ]
  let dp_bytes = @utf8.encode(bpp_datapackage_json(resources))
  let dd_bytes = @utf8.encode(
    "{\"path\":\"datapackage.json\",\"hash\":\"\{bpp_sha256_uri(dp_bytes[:])}\"}",
  )
  let wacz = bpp_build_zip(
    [
      ("archive/data.warc", wire),
      ("indexes/index.cdx", cdx_bytes),
      ("indexes/notes.txt", notes),
      ("pages/pages.jsonl", pages_bytes),
      ("datapackage.json", dp_bytes),
      ("datapackage-digest.json", dd_bytes),
    ],
    [],
  )
  let insp = @pipeline.verify_wacz(wacz[:]).unwrap()
  assert_eq(insp.index_paths, ["indexes/index.cdx", "indexes/notes.txt"])
  assert_eq(insp.cdxj_entry_count, 1)
  // Gzip-compressed index is decompressed and counted.
  let gz_cdx = @gzip.compress(cdx_bytes, level=6)
  let gz_resources = [
    bpp_resource_json("data.warc", "archive/data.warc", wire),
    bpp_resource_json("index.cdx.gz", "indexes/index.cdx.gz", gz_cdx),
    bpp_resource_json("pages.jsonl", "pages/pages.jsonl", pages_bytes),
  ]
  let gz_dp = @utf8.encode(bpp_datapackage_json(gz_resources))
  let gz_dd = @utf8.encode(
    "{\"path\":\"datapackage.json\",\"hash\":\"\{bpp_sha256_uri(gz_dp[:])}\"}",
  )
  let gz_wacz = bpp_build_zip(
    [
      ("archive/data.warc", wire),
      ("indexes/index.cdx.gz", gz_cdx),
      ("pages/pages.jsonl", pages_bytes),
      ("datapackage.json", gz_dp),
      ("datapackage-digest.json", gz_dd),
    ],
    [],
  )
  let gz_insp = @pipeline.verify_wacz(gz_wacz[:]).unwrap()
  assert_eq(gz_insp.cdxj_entry_count, 1)
  assert_eq(gz_insp.range_verified_records, 1)
}

///|
test "bug WACZ-08: deflated archive range bounds are overflow-safe" {
  let rec = @codec.build_resource(
    record_id="<urn:uuid:bpp-wacz-08>",
    date="2026-12-24T00:00:00Z",
    target_uri="https://example.org/x",
    content_type="text/plain",
    b"hello deflated",
  )
  let wire = @codec.encode_record(rec, auto_digest=true)
  let parsed = @codec.parse_all(wire).unwrap()[0]
  let digest = @digest.format_warc_digest_sha256(b"hello deflated")
  let make_cdx = fn(offset : Int64, length : Int64) -> String {
    "org,example)/x 20261224000000 {\"url\":\"https://example.org/x\",\"mime\":\"text/plain\",\"status\":200,\"digest\":\"" +
    digest +
    "\",\"length\":" +
    length.to_string() +
    ",\"offset\":" +
    offset.to_string() +
    ",\"filename\":\"data.warc\",\"warc-type\":\"resource\"}\n"
  }
  let build = fn(cdx_text : String) -> Bytes {
    let cdx_bytes = @utf8.encode(cdx_text)
    let pages_bytes = @utf8.encode(
      "{\"format\":\"json-pages-1.0\",\"id\":\"pages\",\"title\":\"All Pages\"}\n",
    )
    let resources = [
      bpp_resource_json("data.warc", "archive/data.warc", wire),
      bpp_resource_json("index.cdx", "indexes/index.cdx", cdx_bytes),
      bpp_resource_json("pages.jsonl", "pages/pages.jsonl", pages_bytes),
    ]
    let dp_bytes = @utf8.encode(bpp_datapackage_json(resources))
    let dd_bytes = @utf8.encode(
      "{\"path\":\"datapackage.json\",\"hash\":\"\{bpp_sha256_uri(dp_bytes[:])}\"}",
    )
    bpp_build_zip(
      [
        ("archive/data.warc", wire),
        ("indexes/index.cdx", cdx_bytes),
        ("pages/pages.jsonl", pages_bytes),
        ("datapackage.json", dp_bytes),
        ("datapackage-digest.json", dd_bytes),
      ],
      ["archive/data.warc"],
    )
  }
  let ok = build(make_cdx(parsed.offset, parsed.record_length))
  let insp = @pipeline.verify_wacz(ok[:]).unwrap()
  assert_eq(insp.range_verified_records, 1)
  for
    pair in [
      (9223372036854775807L, 1L),
      (1L, 9223372036854775807L),
      (wire.length().to_int64(), 1L),
      (0L, wire.length().to_int64() + 1L),
    ] {
    let bad = build(make_cdx(pair.0, pair.1))
    match @pipeline.verify_wacz(bad[:]) {
      Err(@pipeline.WaczError(msg)) =>
        assert_true(msg.contains("out of bounds"))
      _ => fail("expected deflated range out-of-bounds rejection")
    }
  }
}

///|
test "bug WACZ-09: datapackage/pages field type validation fails closed" {
  let rec = @codec.build_resource(
    record_id="<urn:uuid:bpp-wacz-09>",
    date="2026-12-24T00:00:00Z",
    target_uri="https://example.org/x",
    content_type="text/plain",
    b"hello",
  )
  let wire = @codec.encode_record(rec, auto_digest=true)
  let cdx = bpp_cdxj_line(
    "org,example)/x",
    "20261224000000",
    "https://example.org/x",
    "text/plain",
    200,
    @digest.format_warc_digest_sha256(b"hello"),
    wire.length(),
    0,
    "data.warc",
    "resource",
  )
  let cdx_bytes = @utf8.encode(cdx)
  let pages_bytes = @utf8.encode(
    "{\"format\":\"json-pages-1.0\",\"id\":\"pages\",\"title\":\"All Pages\"}\n",
  )
  let base_resources = [
    bpp_resource_json("data.warc", "archive/data.warc", wire),
    bpp_resource_json("index.cdx", "indexes/index.cdx", cdx_bytes),
    bpp_resource_json("pages.jsonl", "pages/pages.jsonl", pages_bytes),
  ]
  let build = fn(
    resources : Array[String],
    extra : String,
    pages_b : Bytes,
  ) -> Bytes {
    let res : Array[String] = []
    for i in 0..<resources.length() {
      if i == 2 {
        res.push(bpp_resource_json("pages.jsonl", "pages/pages.jsonl", pages_b))
      } else {
        res.push(resources[i])
      }
    }
    let sb = StringBuilder()
    sb.write_string("{\"profile\":\"data-package\",\"wacz_version\":\"1.1.1\"")
    if !extra.is_empty() {
      sb.write_char(',')
      sb.write_string(extra)
    }
    sb.write_string(",\"resources\":[")
    for i in 0..<res.length() {
      if i > 0 {
        sb.write_char(',')
      }
      sb.write_string(res[i])
    }
    sb.write_string("]}")
    let dp_bytes = @utf8.encode(sb.to_string())
    let dd_bytes = @utf8.encode(
      "{\"path\":\"datapackage.json\",\"hash\":\"\{bpp_sha256_uri(dp_bytes[:])}\"}",
    )
    bpp_build_zip(
      [
        ("archive/data.warc", wire),
        ("indexes/index.cdx", cdx_bytes),
        ("pages/pages.jsonl", pages_b),
        ("datapackage.json", dp_bytes),
        ("datapackage-digest.json", dd_bytes),
      ],
      [],
    )
  }
  let expect_err = fn(wacz : Bytes, needle : String, label : String) raise {
    match @pipeline.verify_wacz(wacz[:]) {
      Err(@pipeline.WaczError(msg)) => assert_true(msg.contains(needle))
      _ => fail("expected error containing \{needle} for \{label}")
    }
  }
  expect_err(
    build(base_resources, "\"title\":123", pages_bytes),
    "title must be a string",
    "numeric title",
  )
  expect_err(
    build(base_resources, "\"mainPageUrl\":123", pages_bytes),
    "mainPageUrl must be a non-empty string",
    "numeric mainPageUrl",
  )
  expect_err(
    build(base_resources, "\"mainPageUrl\":\"\"", pages_bytes),
    "mainPageUrl must be a non-empty string",
    "empty mainPageUrl",
  )
  expect_err(
    build(base_resources, "\"mainPageDate\":123", pages_bytes),
    "mainPageDate must be a non-empty string",
    "numeric mainPageDate",
  )
  expect_err(
    build(base_resources, "\"mainPageDate\":\"\"", pages_bytes),
    "mainPageDate must be a non-empty string",
    "empty mainPageDate",
  )
  // Resource name missing / non-string.
  let no_name = [
    "{\"path\":\"archive/data.warc\",\"hash\":\"\{bpp_sha256_uri(wire[:])}\",\"bytes\":\{wire.length()}}",
    base_resources[1],
    base_resources[2],
  ]
  expect_err(
    build(no_name, "", pages_bytes),
    "missing name",
    "missing resource name",
  )
  let num_name = [
    "{\"name\":123,\"path\":\"archive/data.warc\",\"hash\":\"\{bpp_sha256_uri(wire[:])}\",\"bytes\":\{wire.length()}}",
    base_resources[1],
    base_resources[2],
  ]
  expect_err(
    build(num_name, "", pages_bytes),
    "missing name",
    "numeric resource name",
  )
  // Pages validation.
  let bad_header = @utf8.encode(
    "{\"format\":\"wrong\",\"id\":\"pages\",\"title\":\"All Pages\"}\n",
  )
  expect_err(
    build(base_resources, "", bad_header),
    "header missing format=json-pages-1.0",
    "bad pages header",
  )
  let missing_url = @utf8.encode(
    "{\"format\":\"json-pages-1.0\",\"id\":\"pages\",\"title\":\"All Pages\"}\n{\"ts\":\"2026-12-24T00:00:00Z\"}\n",
  )
  expect_err(
    build(base_resources, "", missing_url),
    "missing non-empty url/ts",
    "missing pages url",
  )
  let num_title = @utf8.encode(
    "{\"format\":\"json-pages-1.0\",\"id\":\"pages\",\"title\":\"All Pages\"}\n{\"url\":\"https://example.org/x\",\"ts\":\"2026-12-24T00:00:00Z\",\"title\":123}\n",
  )
  expect_err(
    build(base_resources, "", num_title),
    "title must be a string",
    "numeric pages title",
  )
  let non_obj = @utf8.encode(
    "{\"format\":\"json-pages-1.0\",\"id\":\"pages\",\"title\":\"All Pages\"}\n[]\n",
  )
  expect_err(
    build(base_resources, "", non_obj),
    "must be a JSON object",
    "non-object pages line",
  )
}

///|
test "bug WACZ-10: wacz_normalize_records derives offsets/lengths from gzip archive bytes" {
  let r1 = @codec.build_resource(
    record_id="<urn:uuid:bpp-wacz-10-a>",
    date="2026-12-24T00:00:00Z",
    target_uri="https://example.org/a",
    content_type="text/plain",
    b"first",
  )
  let r2 = @codec.build_response(
    record_id="<urn:uuid:bpp-wacz-10-b>",
    date="2026-12-24T00:00:01Z",
    target_uri="https://example.org/b",
    b"HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: 5\r\n\r\nhello",
  )
  let gz = @codec.encode_all_gz([r1, r2], level=6)
  let parsed = @codec.parse_all_gz(gz).unwrap()
  assert_eq(parsed.length(), 2)
  let stale : Array[@codec.WarcRecord] = [
    { ..r1, offset: 0L, record_length: 0L, },
    { ..r2, offset: 0L, record_length: 0L, },
  ]
  let manifests = @pipeline.build_wacz_manifests(stale, gz)
  let lines : Array[String] = []
  for lv in manifests.cdxj_text.split("\n") {
    let l = lv.trim().to_owned()
    if !l.is_empty() {
      lines.push(l)
    }
  }
  assert_eq(lines.length(), 2)
  for i in 0..<2 {
    let json_part = match lines[i].split_once(" {") {
      Some((_, rest)) => "{" + rest.to_owned()
      None => fail("malformed cdxj line")
    }
    let o = bpp_json_obj(json_part)
    assert_eq(bpp_json_str(o, "offset"), Some(parsed[i].offset.to_string()))
    assert_eq(
      bpp_json_str(o, "length"),
      Some(parsed[i].record_length.to_string()),
    )
  }
  let pkg = @pipeline.package_wacz(stale, gz).unwrap()
  let insp = @pipeline.verify_wacz(pkg.bytes[:]).unwrap()
  assert_eq(insp.cdxj_entry_count, 2)
  assert_eq(insp.range_verified_records, 2)
  assert_eq(insp.page_count, 1)
}

///|
test "bug WACZ-11: verify_wacz rejects unlisted entries, duplicate paths, self-listing, and missing pages" {
  let rec = @codec.build_resource(
    record_id="<urn:uuid:bpp-wacz-11>",
    date="2026-12-24T00:00:00Z",
    target_uri="https://example.org/x",
    content_type="text/plain",
    b"hello",
  )
  let wire = @codec.encode_record(rec, auto_digest=true)
  let cdx = bpp_cdxj_line(
    "org,example)/x",
    "20261224000000",
    "https://example.org/x",
    "text/plain",
    200,
    @digest.format_warc_digest_sha256(b"hello"),
    wire.length(),
    0,
    "data.warc",
    "resource",
  )
  let cdx_bytes = @utf8.encode(cdx)
  let pages_bytes = @utf8.encode(
    "{\"format\":\"json-pages-1.0\",\"id\":\"pages\",\"title\":\"All Pages\"}\n",
  )
  let resources = [
    bpp_resource_json("data.warc", "archive/data.warc", wire),
    bpp_resource_json("index.cdx", "indexes/index.cdx", cdx_bytes),
    bpp_resource_json("pages.jsonl", "pages/pages.jsonl", pages_bytes),
  ]
  let dp_bytes = @utf8.encode(bpp_datapackage_json(resources))
  let dd_bytes = @utf8.encode(
    "{\"path\":\"datapackage.json\",\"hash\":\"\{bpp_sha256_uri(dp_bytes[:])}\"}",
  )
  let entries = [
    ("archive/data.warc", wire),
    ("indexes/index.cdx", cdx_bytes),
    ("pages/pages.jsonl", pages_bytes),
    ("datapackage.json", dp_bytes),
    ("datapackage-digest.json", dd_bytes),
  ]
  // Unlisted file.
  let unlisted = entries.copy()
  unlisted.push(("evil.txt", b"smuggled"))
  match @pipeline.verify_wacz(bpp_build_zip(unlisted, [])[:]) {
    Err(@pipeline.WaczError(msg)) =>
      assert_true(msg.contains("unlisted file in WACZ ZIP"))
    _ => fail("expected unlisted file rejection")
  }
  // Empty directory entry is allowed.
  let with_dir = entries.copy()
  with_dir.push(("empty/", b""))
  assert_true(@pipeline.verify_wacz(bpp_build_zip(with_dir, [])[:]) is Ok(_))
  // Duplicate resource path in datapackage.json.
  let dup_resources = [
    resources[0],
    resources[1],
    resources[2],
    bpp_resource_json("dup", "archive/data.warc", wire),
  ]
  let dup_dp = @utf8.encode(bpp_datapackage_json(dup_resources))
  let dup_dd = @utf8.encode(
    "{\"path\":\"datapackage.json\",\"hash\":\"\{bpp_sha256_uri(dup_dp[:])}\"}",
  )
  let dup_entries = entries.copy()
  dup_entries[3] = ("datapackage.json", dup_dp)
  dup_entries[4] = ("datapackage-digest.json", dup_dd)
  match @pipeline.verify_wacz(bpp_build_zip(dup_entries, [])[:]) {
    Err(@pipeline.WaczError(msg)) =>
      assert_true(msg.contains("duplicate WACZ resource path"))
    _ => fail("expected duplicate resource path rejection")
  }
  // Resource listing datapackage.json itself.
  let self_resources = [
    resources[0],
    resources[1],
    resources[2],
    bpp_resource_json("self", "datapackage.json", dp_bytes),
  ]
  let self_dp = @utf8.encode(bpp_datapackage_json(self_resources))
  let self_dd = @utf8.encode(
    "{\"path\":\"datapackage.json\",\"hash\":\"\{bpp_sha256_uri(self_dp[:])}\"}",
  )
  let self_entries = entries.copy()
  self_entries[3] = ("datapackage.json", self_dp)
  self_entries[4] = ("datapackage-digest.json", self_dd)
  match @pipeline.verify_wacz(bpp_build_zip(self_entries, [])[:]) {
    Err(@pipeline.WaczError(msg)) => assert_true(msg.contains("must not list"))
    _ => fail("expected self-listing rejection")
  }
  // Missing pages/pages.jsonl resource.
  let no_pages_resources = [resources[0], resources[1]]
  let no_pages_dp = @utf8.encode(bpp_datapackage_json(no_pages_resources))
  let no_pages_dd = @utf8.encode(
    "{\"path\":\"datapackage.json\",\"hash\":\"\{bpp_sha256_uri(no_pages_dp[:])}\"}",
  )
  let no_pages_entries = [
    ("archive/data.warc", wire),
    ("indexes/index.cdx", cdx_bytes),
    ("datapackage.json", no_pages_dp),
    ("datapackage-digest.json", no_pages_dd),
  ]
  match @pipeline.verify_wacz(bpp_build_zip(no_pages_entries, [])[:]) {
    Err(@pipeline.WaczError(msg)) =>
      assert_true(msg.contains("missing required pages/pages.jsonl"))
    _ => fail("expected missing pages rejection")
  }
}

///|
test "bug WACZ-12: verify_wacz rejects digest mismatches, missing hashes, and bad sizes" {
  let rec = @codec.build_resource(
    record_id="<urn:uuid:bpp-wacz-12>",
    date="2026-12-24T00:00:00Z",
    target_uri="https://example.org/x",
    content_type="text/plain",
    b"hello",
  )
  let wire = @codec.encode_record(rec, auto_digest=true)
  let cdx = bpp_cdxj_line(
    "org,example)/x",
    "20261224000000",
    "https://example.org/x",
    "text/plain",
    200,
    @digest.format_warc_digest_sha256(b"hello"),
    wire.length(),
    0,
    "data.warc",
    "resource",
  )
  let cdx_bytes = @utf8.encode(cdx)
  let pages_bytes = @utf8.encode(
    "{\"format\":\"json-pages-1.0\",\"id\":\"pages\",\"title\":\"All Pages\"}\n",
  )
  let resources = [
    bpp_resource_json("data.warc", "archive/data.warc", wire),
    bpp_resource_json("index.cdx", "indexes/index.cdx", cdx_bytes),
    bpp_resource_json("pages.jsonl", "pages/pages.jsonl", pages_bytes),
  ]
  let dp_bytes = @utf8.encode(bpp_datapackage_json(resources))
  let build = fn(dp : Bytes, dd : String) -> Bytes {
    bpp_build_zip(
      [
        ("archive/data.warc", wire),
        ("indexes/index.cdx", cdx_bytes),
        ("pages/pages.jsonl", pages_bytes),
        ("datapackage.json", dp),
        ("datapackage-digest.json", @utf8.encode(dd)),
      ],
      [],
    )
  }
  // Wrong digest path.
  match
    @pipeline.verify_wacz(
      build(
        dp_bytes,
        "{\"path\":\"other.json\",\"hash\":\"\{bpp_sha256_uri(dp_bytes[:])}\"}",
      )[:],
    ) {
    Err(@pipeline.WaczError(msg)) => assert_true(msg.contains("path must be"))
    _ => fail("expected wrong digest path rejection")
  }
  // Digest mismatch.
  match
    @pipeline.verify_wacz(
      build(
        dp_bytes, "{\"path\":\"datapackage.json\",\"hash\":\"sha256:0000\"}",
      )[:],
    ) {
    Err(@pipeline.WaczError(msg)) =>
      assert_true(msg.contains("SHA-256 mismatch"))
    _ => fail("expected datapackage digest mismatch rejection")
  }
  // Missing hash.
  match
    @pipeline.verify_wacz(build(dp_bytes, "{\"path\":\"datapackage.json\"}")[:]) {
    Err(@pipeline.WaczError(msg)) =>
      assert_true(msg.contains("missing or malformed hash"))
    _ => fail("expected missing digest hash rejection")
  }
  // Resource hash mismatch.
  let bad_hash_res = [
    bpp_resource_json("data.warc", "archive/data.warc", wire).replace(
      old=bpp_sha256_uri(wire[:]),
      new="sha256:0000",
    ),
    resources[1],
    resources[2],
  ]
  let bad_hash_dp = @utf8.encode(bpp_datapackage_json(bad_hash_res))
  let bad_hash_dd = "{\"path\":\"datapackage.json\",\"hash\":\"\{bpp_sha256_uri(bad_hash_dp[:])}\"}"
  match @pipeline.verify_wacz(build(bad_hash_dp, bad_hash_dd)[:]) {
    Err(@pipeline.WaczError(msg)) =>
      assert_true(msg.contains("SHA-256 mismatch for archive/data.warc"))
    _ => fail("expected resource hash mismatch rejection")
  }
  // Resource size mismatch.
  let bad_size_res = [
    bpp_resource_json("data.warc", "archive/data.warc", wire).replace(
      old="\"bytes\":\{wire.length()}",
      new="\"bytes\":\{wire.length() + 1}",
    ),
    resources[1],
    resources[2],
  ]
  let bad_size_dp = @utf8.encode(bpp_datapackage_json(bad_size_res))
  let bad_size_dd = "{\"path\":\"datapackage.json\",\"hash\":\"\{bpp_sha256_uri(bad_size_dp[:])}\"}"
  match @pipeline.verify_wacz(build(bad_size_dp, bad_size_dd)[:]) {
    Err(@pipeline.WaczError(msg)) =>
      assert_true(msg.contains("byte size mismatch"))
    _ => fail("expected resource size mismatch rejection")
  }
  // Missing resource hash.
  let no_hash_res = [
    "{\"name\":\"data.warc\",\"path\":\"archive/data.warc\",\"bytes\":\{wire.length()}}",
    resources[1],
    resources[2],
  ]
  let no_hash_dp = @utf8.encode(bpp_datapackage_json(no_hash_res))
  let no_hash_dd = "{\"path\":\"datapackage.json\",\"hash\":\"\{bpp_sha256_uri(no_hash_dp[:])}\"}"
  match @pipeline.verify_wacz(build(no_hash_dp, no_hash_dd)[:]) {
    Err(@pipeline.WaczError(msg)) => assert_true(msg.contains("missing hash"))
    _ => fail("expected missing resource hash rejection")
  }
}

///|
test "bug WACZ-13: seeded package/verify round-trip preserves records, pages, and ranges" {
  let mut state = 0x0bacc0deL
  for round in 0..<6 {
    state = bpp_lcg_next(state)
    let recs : Array[@codec.WarcRecord] = []
    let mut expected_pages = 0
    let mut expected_indexable = 0
    for i in 0..<4 {
      state = bpp_lcg_next(state)
      let len = 1 + (state % 80L).to_int()
      let payload = Bytes::makei(len, j => {
        ((j * 13 + round + i) % 251).to_byte()
      })
      let id = "<urn:uuid:bpp-wacz-13-\{round}-\{i}>"
      let date = "2026-12-24T00:00:0\{i}Z"
      let url = "https://example.org/rt/\{round}/\{i}"
      let rec = if i == 0 {
        expected_pages = expected_pages + 1
        expected_indexable = expected_indexable + 1
        @codec.build_response(
          record_id=id,
          date~,
          target_uri=url,
          @utf8.encode(
            "HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: " +
            len.to_string() +
            "\r\n\r\n",
          ) +
          payload,
        )
      } else if i == 1 {
        expected_indexable = expected_indexable + 1
        @codec.build_resource(
          record_id=id,
          date~,
          target_uri=url,
          content_type="application/octet-stream",
          payload,
        )
      } else if i == 2 {
        expected_indexable = expected_indexable + 1
        @codec.build_revisit(
          record_id=id,
          date~,
          target_uri=url,
          profile="http://netpreserve.org/warc/1.1/revisit/identical-payload-digest",
          payload_digest=@digest.format_warc_digest_sha256(payload),
          refers_to="<urn:uuid:bpp-wacz-13-\{round}-1>",
        )
      } else {
        @codec.build_metadata(record_id=id, date~, target_uri=url, b"meta")
      }
      recs.push(rec)
    }
    let gz = @codec.encode_all_gz(recs, level=6)
    let pkg = @pipeline.package_wacz(
      recs,
      gz,
      title="Round \{round}",
      main_page_url="https://example.org/rt/\{round}/0",
      main_page_date="2026-12-24T00:00:00Z",
    ).unwrap()
    let insp = @pipeline.verify_wacz(pkg.bytes[:]).unwrap()
    assert_eq(insp.wacz_version, "1.1.1")
    assert_eq(insp.title, Some("Round \{round}"))
    assert_eq(insp.entry_count, 5)
    assert_eq(insp.resource_count, 3)
    assert_eq(insp.cdxj_entry_count, expected_indexable)
    assert_eq(insp.range_verified_records, expected_indexable)
    assert_eq(insp.page_count, expected_pages)
    assert_eq(insp.archive_paths, ["archive/data.warc.gz"])
    assert_eq(insp.index_paths, ["indexes/index.cdx"])
  }
}

///|
fn bpp_base64_encode(data : BytesView) -> String {
  let alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
  let sb = StringBuilder()
  let len = data.length()
  let mut i = 0
  while i < len {
    let b0 = data[i].to_int()
    let has1 = i + 1 < len
    let has2 = i + 2 < len
    let b1 = if has1 { data[i + 1].to_int() } else { 0 }
    let b2 = if has2 { data[i + 2].to_int() } else { 0 }
    let c0 = (b0 >> 2) & 0x3f
    let c1 = ((b0 & 0x03) << 4) | ((b1 >> 4) & 0x0f)
    let c2 = ((b1 & 0x0f) << 2) | ((b2 >> 6) & 0x03)
    let c3 = b2 & 0x3f
    sb.write_char(alphabet[c0].to_int().to_char().unwrap())
    sb.write_char(alphabet[c1].to_int().to_char().unwrap())
    if has1 {
      sb.write_char(alphabet[c2].to_int().to_char().unwrap())
    } else {
      sb.write_char('=')
    }
    if has2 {
      sb.write_char(alphabet[c3].to_int().to_char().unwrap())
    } else {
      sb.write_char('=')
    }
    i = i + 3
  }
  sb.to_string()
}

///|
fn bpp_remote_single_wacz(
  rec : @codec.WarcRecord,
  digest : String,
  gz~ : Bool = true,
  archive_path~ : String = "archive/data.warc.gz",
  cdx_filename~ : String = "data.warc.gz",
  url~ : String = "https://example.org/x",
  surt~ : String = "org,example)/x",
  ts~ : String = "20261224000000",
  mime~ : String? = Some("text/html"),
  status~ : Int32? = Some(200),
  warc_type~ : String? = Some("response"),
  cdx_extra~ : String = "",
  cdx_line~ : String? = None,
  raw_deflate_names~ : Array[String] = [],
  extra_entries~ : Array[(String, Bytes)] = [],
  extra_resources~ : Array[String] = [],
  pages_extra~ : String = "",
  dp_extra~ : String = "",
  dd_algo~ : String = "sha256",
  lfh_extras~ : Map[String, Bytes] = Map([]),
  cd_extras~ : Map[String, Bytes] = Map([]),
  dp_override~ : String? = None,
  dd_override~ : String? = None,
  index_path~ : String = "indexes/index.cdx",
  index_bytes~ : Bytes? = None,
  auto_digest~ : Bool = true,
) -> Bytes {
  let wire = if gz {
    @codec.encode_record_gz(rec, auto_digest~, level=6)
  } else {
    @codec.encode_record(rec, auto_digest~)
  }
  let parsed = if gz {
    @codec.parse_all_gz(wire).unwrap()
  } else {
    @codec.parse_all(wire).unwrap()
  }
  let p = parsed[0]
  let cdx = match cdx_line {
    Some(s) => s
    None => {
      let sb = StringBuilder()
      sb.write_string(
        surt + " " + ts + " {\"url\":\"" + bpp_json_escape(url) + "\"",
      )
      match mime {
        Some(m) => sb.write_string(",\"mime\":\"" + bpp_json_escape(m) + "\"")
        None => ()
      }
      match status {
        Some(st) => sb.write_string(",\"status\":" + st.to_string())
        None => ()
      }
      sb.write_string(
        ",\"digest\":\"" +
        bpp_json_escape(digest) +
        "\",\"length\":" +
        p.record_length.to_string() +
        ",\"offset\":" +
        p.offset.to_string() +
        ",\"filename\":\"" +
        bpp_json_escape(cdx_filename) +
        "\"",
      )
      match warc_type {
        Some(wt) =>
          sb.write_string(",\"warc-type\":\"" + bpp_json_escape(wt) + "\"")
        None => ()
      }
      sb.write_string(cdx_extra)
      sb.write_string("}\n")
      sb.to_string()
    }
  }
  bpp_make_wacz(
    archive_path,
    wire,
    cdx,
    pages_extra~,
    extra_entries~,
    extra_resources~,
    dp_extra~,
    dd_algo~,
    raw_deflate_names~,
    lfh_extras~,
    cd_extras~,
    dp_override~,
    dd_override~,
    index_path~,
    index_bytes~,
  )
}

///|
fn bpp_replay(
  wacz : Bytes,
  url : String,
  ts : String,
) -> Result[@pipeline.WaczRemoteReplay, @pipeline.PipelineError] {
  match @pipeline.simulate_remote_wacz_replay(wacz[:], url, ts) {
    Ok((_, replay, _)) => Ok(replay)
    Err(e) => Err(e)
  }
}

///|
fn bpp_replay_limits(
  wacz : Bytes,
  url : String,
  ts : String,
  limits : @pipeline.RemoteSessionLimits,
) -> Result[@pipeline.WaczRemoteReplay, @pipeline.PipelineError] {
  match @pipeline.simulate_remote_wacz_replay(wacz[:], url, ts, limits~) {
    Ok((_, replay, _)) => Ok(replay)
    Err(e) => Err(e)
  }
}

///|
fn bpp_drive_limits(
  wacz : Bytes,
  limits : @pipeline.RemoteSessionLimits,
) -> Result[@pipeline.WaczRemoteIndex, @pipeline.PipelineError] {
  let session = match
    @pipeline.WaczRemoteSession::new(wacz.length().to_int64(), limits~) {
    Ok(s) => s
    Err(e) => return Err(e)
  }
  bpp_drive(session, wacz)
}

///|
test "bug REMOTE-01: 17-digit timestamps normalize and closest capture selection works" {
  let url = "https://example.org/ts"
  let body1 = b"<html><body>FIRST</body></html>"
  let body2 = b"<html><body>SECOND</body></html>"
  let r1 = bpp_http_response_record(
    "<urn:uuid:bpp-remote-01-a>", "2022-09-16T19:15:07Z", url, body1,
  )
  let r2 = bpp_http_response_record(
    "<urn:uuid:bpp-remote-01-b>", "2022-09-16T19:15:08Z", url, body2,
  )
  let gz = @codec.encode_all_gz([r1, r2], level=6)
  let parsed = @codec.parse_all_gz(gz).unwrap()
  let cdx = bpp_cdxj_line(
      "org,example)/ts",
      "20220916191507333",
      url,
      "text/html",
      200,
      @digest.format_warc_digest_sha256(body1),
      parsed[0].record_length.to_int(),
      parsed[0].offset.to_int(),
      "data.warc.gz",
      "response",
    ) +
    bpp_cdxj_line(
      "org,example)/ts",
      "20220916191508333",
      url,
      "text/html",
      200,
      @digest.format_warc_digest_sha256(body2),
      parsed[1].record_length.to_int(),
      parsed[1].offset.to_int(),
      "data.warc.gz",
      "response",
    )
  let wacz = bpp_make_wacz("archive/data.warc.gz", gz, cdx)
  for query in ["20220916191507", "2022-09-16T19:15:07Z", "20220916191507999"] {
    let replay = bpp_replay(wacz, url, query).unwrap()
    assert_eq(replay.cdxj_entry.timestamp, "20220916191507333")
    assert_true(replay.body_text.contains("FIRST"))
  }
  for query in ["20220916191508", "2022-09-16T19:15:08Z", "20220916191508500"] {
    let replay = bpp_replay(wacz, url, query).unwrap()
    assert_eq(replay.cdxj_entry.timestamp, "20220916191508333")
    assert_true(replay.body_text.contains("SECOND"))
  }
  let session = @pipeline.WaczRemoteSession::new(wacz.length().to_int64()).unwrap()
  ignore(bpp_drive(session, wacz).unwrap())
  let closest = session.lookup_closest(url, "20220916191508").unwrap()
  assert_eq(closest.timestamp, "20220916191508333")
  let closest2 = session.lookup_closest(url, "2022-09-16T19:15:07Z").unwrap()
  assert_eq(closest2.timestamp, "20220916191507333")
}

///|
test "bug REMOTE-02: SURT/URL fallback, RFC 3986 equivalence, and case-insensitive lookup" {
  let body = b"<html><body>FALLBACK</body></html>"
  let url = "https://www.example.org/a?x=%7E"
  let rec = bpp_http_response_record(
    "<urn:uuid:bpp-remote-02>", "2022-09-16T19:15:07Z", url, body,
  )
  let wacz = bpp_remote_single_wacz(
    rec,
    @digest.format_warc_digest_sha256(body),
    url~,
    surt="org,example)/a?x=~",
    ts="20220916191507333",
  )
  for
    query in [
      url, "https://www.example.org/a?x=~", "HTTPS://WWW.EXAMPLE.ORG/a?x=~", "https://www.example.org/a?x=%7e",
    ] {
    let replay = bpp_replay(wacz, query, "20220916191507").unwrap()
    assert_true(replay.body_text.contains("FALLBACK"))
  }
  let session = @pipeline.WaczRemoteSession::new(wacz.length().to_int64()).unwrap()
  ignore(bpp_drive(session, wacz).unwrap())
  assert_eq(session.lookup_prefix("org,example)/a").length(), 1)
  assert_eq(session.lookup_prefix("https://www.example.org/a").length(), 1)
  assert_eq(session.lookup_prefix("").length(), 1)
  assert_true(
    session.lookup_closest("https://www.example.org/a?x=~", "20220916191507")
    is Some(_),
  )
  // Case-insensitive URL fallback when RFC 3986 normalization differs only by path case.
  let case_url = "https://example.org/Case"
  let case_rec = bpp_http_response_record(
    "<urn:uuid:bpp-remote-02-case>", "2022-09-16T19:15:07Z", case_url, body,
  )
  let case_wacz = bpp_remote_single_wacz(
    case_rec,
    @digest.format_warc_digest_sha256(body),
    url=case_url,
    surt="org,example)/Case",
    ts="20220916191507",
  )
  let case_replay = bpp_replay(
    case_wacz, "https://example.org/case", "20220916191507",
  ).unwrap()
  assert_true(case_replay.body_text.contains("FALLBACK"))
}

///|
test "bug REMOTE-03: cdxj-indexer resource/conversion entries omitting warc-type/status replay" {
  let res_payload = b"plain resource payload"
  let res = @codec.build_resource(
    record_id="<urn:uuid:bpp-remote-03-res>",
    date="2026-12-24T00:00:00Z",
    target_uri="https://example.org/res",
    content_type="text/plain",
    res_payload,
  )
  let res_wacz = bpp_remote_single_wacz(
    res,
    @digest.format_warc_digest_sha256(res_payload),
    url="https://example.org/res",
    surt="org,example)/res",
    mime=Some("text/plain"),
    status=None,
    warc_type=None,
  )
  let res_replay = bpp_replay(
    res_wacz, "https://example.org/res", "20261224000000",
  ).unwrap()
  assert_eq(res_replay.http_status, None)
  assert_eq(res_replay.mime, Some("text/plain"))
  assert_eq(res_replay.body_text, "plain resource payload")
  let conv_payload = b"<html><body>CONVERSION</body></html>"
  let conv = @codec.build_conversion(
    record_id="<urn:uuid:bpp-remote-03-conv>",
    date="2026-12-24T00:00:00Z",
    target_uri="https://example.org/conv",
    content_type="text/html",
    conv_payload,
  )
  let conv_wacz = bpp_remote_single_wacz(
    conv,
    @digest.format_warc_digest_sha256(conv_payload),
    url="https://example.org/conv",
    surt="org,example)/conv",
    mime=Some("text/html"),
    status=None,
    warc_type=None,
  )
  let conv_replay = bpp_replay(
    conv_wacz, "https://example.org/conv", "20261224000000",
  ).unwrap()
  assert_eq(conv_replay.http_status, None)
  assert_true(conv_replay.body_text.contains("CONVERSION"))
  // WARC-Type mismatch must still fail closed.
  let body = b"<html><body>MISMATCH</body></html>"
  let resp = bpp_http_response_record(
    "<urn:uuid:bpp-remote-03-mismatch>", "2026-12-24T00:00:00Z", "https://example.org/mismatch",
    body,
  )
  let mismatch_wacz = bpp_remote_single_wacz(
    resp,
    @digest.format_warc_digest_sha256(body),
    url="https://example.org/mismatch",
    surt="org,example)/mismatch",
    warc_type=Some("resource"),
  )
  match
    bpp_replay(mismatch_wacz, "https://example.org/mismatch", "20261224000000") {
    Err(@pipeline.WaczError(msg)) =>
      assert_true(msg.contains("WARC-Type mismatch"))
    _ => fail("expected WARC-Type mismatch rejection")
  }
}

///|
test "bug REMOTE-04: bare Base32/Hex CDXJ digests are accepted" {
  let body = b"<html><body>BARE_DIGEST</body></html>"
  let rec = bpp_http_response_record(
    "<urn:uuid:bpp-remote-04>", "2026-12-24T00:00:00Z", "https://example.org/bare",
    body,
  )
  let sha256_hex = @digest.hex_encode(@digest.sha256(body))
  let sha256_b32 = @digest.base32_encode(@digest.sha256(body))
  let sha1_hex = @digest.hex_encode(@digest.sha1(body))
  let sha1_b32 = @digest.base32_encode(@digest.sha1(body))
  for digest in [sha256_hex, sha256_b32, sha1_hex, sha1_b32] {
    let wacz = bpp_remote_single_wacz(
      rec,
      digest,
      url="https://example.org/bare",
      surt="org,example)/bare",
    )
    let replay = bpp_replay(wacz, "https://example.org/bare", "20261224000000").unwrap()
    assert_true(replay.body_text.contains("BARE_DIGEST"))
  }
  // Wrong bare digest fails closed.
  let wrong = bpp_remote_single_wacz(
    rec,
    @digest.hex_encode(@digest.sha256(b"wrong")),
    url="https://example.org/bare",
    surt="org,example)/bare",
  )
  match bpp_replay(wrong, "https://example.org/bare", "20261224000000") {
    Err(@pipeline.WaczError(msg)) =>
      assert_true(msg.contains("digest mismatch"))
    _ => fail("expected bare digest mismatch rejection")
  }
}

///|
test "bug REMOTE-05: case-sensitive Base64 non-SHA digests and sha512/md5 verification" {
  let body = b"<html><body>NON_SHA_DIGEST</body></html>"
  let rec = bpp_http_response_record(
    "<urn:uuid:bpp-remote-05>", "2026-12-24T00:00:00Z", "https://example.org/nonsha",
    body,
  )
  let md5_b64 = "md5:" + bpp_base64_encode(@digest.md5(body))
  let sha512_b64 = "sha512:" + bpp_base64_encode(@digest.sha512(body))
  let sha384_b64 = "sha384:" + bpp_base64_encode(@digest.sha384(body))
  let sha512_hex = @digest.format_warc_digest_sha512(body)
  let md5_hex = @digest.format_warc_digest_md5(body)
  for digest in [md5_b64, sha512_b64, sha384_b64, sha512_hex, md5_hex] {
    let wacz = bpp_remote_single_wacz(
      rec,
      digest,
      url="https://example.org/nonsha",
      surt="org,example)/nonsha",
    )
    let replay = bpp_replay(
      wacz, "https://example.org/nonsha", "20261224000000",
    ).unwrap()
    assert_true(replay.body_text.contains("NON_SHA_DIGEST"))
  }
  // Base64 is case-sensitive: flipping one character must fail.
  let flipped = if md5_b64.length() > 4 && md5_b64[4] == 'A' {
    md5_b64[0:4].to_owned() + "B" + md5_b64[5:md5_b64.length()].to_owned()
  } else {
    md5_b64[0:4].to_owned() + "A" + md5_b64[5:md5_b64.length()].to_owned()
  }
  let bad = bpp_remote_single_wacz(
    rec,
    flipped,
    url="https://example.org/nonsha",
    surt="org,example)/nonsha",
  )
  match bpp_replay(bad, "https://example.org/nonsha", "20261224000000") {
    Err(@pipeline.WaczError(_)) => ()
    _ => fail("expected case-sensitive Base64 digest rejection")
  }
}

///|
test "bug REMOTE-06: WARC-Truncated and empty-body chunked HTTP responses replay" {
  let url = "https://example.org/trunc"
  let raw = b"HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: 100\r\n\r\npartial-body"
  let block_digest = @digest.format_warc_digest_sha256(raw)
  let rec = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "response"),
      ("WARC-Record-ID", "<urn:uuid:bpp-remote-06-trunc>"),
      ("WARC-Date", "2026-12-24T00:00:00Z"),
      ("WARC-Target-URI", url),
      ("Content-Type", "application/http; msgtype=response"),
      ("WARC-Truncated", "length"),
      ("WARC-Block-Digest", block_digest),
      (
        "WARC-Payload-Digest",
        @digest.format_warc_digest_sha256(b"partial-body"),
      ),
      ("Content-Length", raw.length().to_string()),
    ],
    raw,
  )
  let wacz = bpp_remote_single_wacz(
    rec,
    block_digest,
    url~,
    surt="org,example)/trunc",
    auto_digest=false,
  )
  let replay = bpp_replay(wacz, url, "20261224000000").unwrap()
  assert_true(replay.body_text.contains("partial-body"))
  // Truncated without a verified WARC-Block-Digest must be rejected.
  let no_block = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "response"),
      ("WARC-Record-ID", "<urn:uuid:bpp-remote-06-noblock>"),
      ("WARC-Date", "2026-12-24T00:00:00Z"),
      ("WARC-Target-URI", url),
      ("Content-Type", "application/http; msgtype=response"),
      ("WARC-Truncated", "length"),
      (
        "WARC-Payload-Digest",
        @digest.format_warc_digest_sha256(b"partial-body"),
      ),
      ("Content-Length", raw.length().to_string()),
    ],
    raw,
  )
  let no_block_wacz = bpp_remote_single_wacz(
    no_block,
    @digest.format_warc_digest_sha256(b"partial-body"),
    url~,
    surt="org,example)/trunc",
    auto_digest=false,
  )
  match bpp_replay(no_block_wacz, url, "20261224000000") {
    Err(@pipeline.WaczError(msg)) =>
      assert_true(msg.contains("requires verified WARC-Block-Digest"))
    _ => fail("expected truncated without block digest rejection")
  }
  // Truncated with a mismatched WARC-Block-Digest must be rejected.
  let bad_block = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "response"),
      ("WARC-Record-ID", "<urn:uuid:bpp-remote-06-badblock>"),
      ("WARC-Date", "2026-12-24T00:00:00Z"),
      ("WARC-Target-URI", url),
      ("Content-Type", "application/http; msgtype=response"),
      ("WARC-Truncated", "length"),
      ("WARC-Block-Digest", @digest.format_warc_digest_sha256(b"wrong")),
      ("Content-Length", raw.length().to_string()),
    ],
    raw,
  )
  let bad_block_wacz = bpp_remote_single_wacz(
    bad_block,
    block_digest,
    url~,
    surt="org,example)/trunc",
    auto_digest=false,
  )
  match bpp_replay(bad_block_wacz, url, "20261224000000") {
    Err(@pipeline.WaczError(msg)) =>
      assert_true(msg.contains("WARC-Block-Digest failed"))
    _ => fail("expected truncated block digest mismatch rejection")
  }
  // Empty-body chunked HTTP response with sha256(empty) digest replays.
  let empty_url = "https://example.org/empty-chunk"
  let empty_raw = b"HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nTransfer-Encoding: chunked\r\n\r\n"
  let empty_pd = @digest.format_warc_digest_sha256(b"")
  let empty_rec = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "response"),
      ("WARC-Record-ID", "<urn:uuid:bpp-remote-06-empty>"),
      ("WARC-Date", "2026-12-24T00:00:00Z"),
      ("WARC-Target-URI", empty_url),
      ("Content-Type", "application/http; msgtype=response"),
      ("WARC-Payload-Digest", empty_pd),
      ("Content-Length", empty_raw.length().to_string()),
    ],
    empty_raw,
  )
  let empty_wacz = bpp_remote_single_wacz(
    empty_rec,
    empty_pd,
    url=empty_url,
    surt="org,example)/empty-chunk",
  )
  let empty_replay = bpp_replay(empty_wacz, empty_url, "20261224000000").unwrap()
  assert_eq(empty_replay.body_bytes, b"")
  // Chunked body with actual chunks decodes to the entity body.
  let chunk_url = "https://example.org/chunked"
  let chunk_raw = b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nhello\r\n0\r\n\r\n"
  let chunk_rec = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "response"),
      ("WARC-Record-ID", "<urn:uuid:bpp-remote-06-chunk>"),
      ("WARC-Date", "2026-12-24T00:00:00Z"),
      ("WARC-Target-URI", chunk_url),
      ("Content-Type", "application/http; msgtype=response"),
      ("WARC-Payload-Digest", @digest.format_warc_digest_sha256(b"hello")),
      ("Content-Length", chunk_raw.length().to_string()),
    ],
    chunk_raw,
  )
  let chunk_wacz = bpp_remote_single_wacz(
    chunk_rec,
    @digest.format_warc_digest_sha256(b"hello"),
    url=chunk_url,
    surt="org,example)/chunked",
    mime=Some("text/plain"),
  )
  let chunk_replay = bpp_replay(chunk_wacz, chunk_url, "20261224000000").unwrap()
  assert_eq(chunk_replay.body_text, "hello")
}

///|
test "bug REMOTE-07: raw-chunked payload digest fallback verifies raw_body and decodes entity" {
  let url = "https://example.org/raw-chunked"
  let chunk_raw = b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nhello\r\n0\r\n\r\n"
  let raw_digest = @digest.format_warc_digest_sha256(b"5\r\nhello\r\n0\r\n\r\n")
  let rec = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "response"),
      ("WARC-Record-ID", "<urn:uuid:bpp-remote-07>"),
      ("WARC-Date", "2026-12-24T00:00:00Z"),
      ("WARC-Target-URI", url),
      ("Content-Type", "application/http; msgtype=response"),
      ("WARC-Payload-Digest", raw_digest),
      ("Content-Length", chunk_raw.length().to_string()),
    ],
    chunk_raw,
  )
  let wacz = bpp_remote_single_wacz(
    rec,
    raw_digest,
    url~,
    surt="org,example)/raw-chunked",
    mime=Some("text/plain"),
    auto_digest=false,
  )
  let replay = match bpp_replay(wacz, url, "20261224000000") {
    Ok(r) => r
    Err(e) => fail("REMOTE-07 replay failed: " + Debug::to_repr(e).to_string())
  }
  assert_eq(replay.body_text, "hello")
  // A wrong WARC-Payload-Digest that matches neither entity nor raw body fails.
  let bad_rec = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "response"),
      ("WARC-Record-ID", "<urn:uuid:bpp-remote-07-bad>"),
      ("WARC-Date", "2026-12-24T00:00:00Z"),
      ("WARC-Target-URI", url),
      ("Content-Type", "application/http; msgtype=response"),
      ("WARC-Payload-Digest", @digest.format_warc_digest_sha256(b"nope")),
      ("Content-Length", chunk_raw.length().to_string()),
    ],
    chunk_raw,
  )
  let bad_wacz = bpp_remote_single_wacz(
    bad_rec,
    raw_digest,
    url~,
    surt="org,example)/raw-chunked",
    mime=Some("text/plain"),
    auto_digest=false,
  )
  match bpp_replay(bad_wacz, url, "20261224000000") {
    Err(@pipeline.WaczError(msg)) =>
      assert_true(msg.contains("WARC-Payload-Digest failed"))
    _ => fail("expected raw-chunked payload digest mismatch rejection")
  }
}

///|
test "bug REMOTE-08: md5 datapackage/resource hashes are accepted and sha1 archive hashes rejected" {
  let body = b"<html><body>MD5_HASH_URI</body></html>"
  let rec = bpp_http_response_record(
    "<urn:uuid:bpp-remote-08>", "2026-12-24T00:00:00Z", "https://example.org/md5",
    body,
  )
  let gz = @codec.encode_record_gz(rec, level=6)
  let cdx = bpp_cdxj_line(
    "org,example)/md5",
    "20261224000000",
    "https://example.org/md5",
    "text/html",
    200,
    @digest.format_warc_digest_sha256(body),
    gz.length(),
    0,
    "data.warc.gz",
    "response",
  )
  let cdx_bytes = @utf8.encode(cdx)
  let pages_bytes = @utf8.encode(
    "{\"format\":\"json-pages-1.0\",\"id\":\"pages\",\"title\":\"All Pages\"}\n",
  )
  let build = fn(archive_hash : String, dd_algo : String) -> Bytes {
    let resources = [
      "{\"name\":\"data.warc.gz\",\"path\":\"archive/data.warc.gz\",\"hash\":\"" +
      archive_hash +
      "\",\"bytes\":" +
      gz.length().to_string() +
      "}",
      bpp_resource_json("index.cdx", "indexes/index.cdx", cdx_bytes, algo="md5"),
      bpp_resource_json(
        "pages.jsonl",
        "pages/pages.jsonl",
        pages_bytes,
        algo="md5",
      ),
    ]
    let dp_bytes = @utf8.encode(bpp_datapackage_json(resources))
    let dd_hash = if dd_algo == "md5" {
      bpp_md5_uri(dp_bytes[:])
    } else {
      bpp_sha256_uri(dp_bytes[:])
    }
    let dd_bytes = @utf8.encode(
      "{\"path\":\"datapackage.json\",\"hash\":\"\{dd_hash}\"}",
    )
    bpp_build_zip(
      [
        ("archive/data.warc.gz", gz),
        ("indexes/index.cdx", cdx_bytes),
        ("pages/pages.jsonl", pages_bytes),
        ("datapackage.json", dp_bytes),
        ("datapackage-digest.json", dd_bytes),
      ],
      [],
    )
  }
  let md5_wacz = build(bpp_md5_uri(gz[:]), "md5")
  let session = @pipeline.WaczRemoteSession::new(md5_wacz.length().to_int64()).unwrap()
  let idx = bpp_drive(session, md5_wacz).unwrap()
  assert_eq(idx.cdxj_entries.length(), 1)
  let replay = bpp_replay(md5_wacz, "https://example.org/md5", "20261224000000").unwrap()
  assert_true(replay.body_text.contains("MD5_HASH_URI"))
  // sha1 archive hash URI is not accepted by remote WACZ validation.
  let sha1_wacz = build(
    "sha1:" + @digest.hex_encode(@digest.sha1(gz)),
    "sha256",
  )
  match bpp_drive_limits(sha1_wacz, @pipeline.RemoteSessionLimits::default()) {
    Err(@pipeline.WaczError(msg)) =>
      assert_true(msg.contains("missing valid sha256/md5 hash"))
    _ => fail("expected sha1 archive hash rejection")
  }
}

///|
test "bug REMOTE-09: sha999/unknown digest algorithms fail closed in remote replay" {
  let url = "https://example.org/sha999"
  let body = b"<html><body>SHA999</body></html>"
  let base = bpp_http_response_record(
    "<urn:uuid:bpp-remote-09>", "2026-12-24T00:00:00Z", url, body,
  )
  let good_digest = @digest.format_warc_digest_sha256(body)
  let bad_pd = {
    ..base,
    header: base.header.with_field("WARC-Payload-Digest", "sha999:deadbeef"),
  }
  let bad_pd_wacz = bpp_remote_single_wacz(
    bad_pd,
    good_digest,
    url~,
    surt="org,example)/sha999",
    auto_digest=false,
  )
  match bpp_replay(bad_pd_wacz, url, "20261224000000") {
    Err(@pipeline.WaczError(msg)) =>
      assert_true(msg.contains("unsupported WARC-Payload-Digest algorithm"))
    _ => fail("expected sha999 payload digest rejection")
  }
  let bad_bd = {
    ..base,
    header: base.header.with_field("WARC-Block-Digest", "sha999:deadbeef"),
  }
  let bad_bd_wacz = bpp_remote_single_wacz(
    bad_bd,
    good_digest,
    url~,
    surt="org,example)/sha999",
    auto_digest=false,
  )
  match bpp_replay(bad_bd_wacz, url, "20261224000000") {
    Err(@pipeline.WaczError(msg)) =>
      assert_true(msg.contains("unsupported WARC-Block-Digest algorithm"))
    _ => fail("expected sha999 block digest rejection")
  }
  let bad_cdx_wacz = bpp_remote_single_wacz(
    base,
    "sha999:deadbeef",
    url~,
    surt="org,example)/sha999",
    auto_digest=false,
  )
  match bpp_replay(bad_cdx_wacz, url, "20261224000000") {
    Err(@pipeline.WaczError(_)) => ()
    _ => fail("expected sha999 CDXJ digest rejection")
  }
}

///|
test "bug REMOTE-10: segmented remote records are rejected" {
  let url = "https://example.org/seg"
  let raw = b"HTTP/1.1 200 OK\r\nContent-Type: text/html\r\n\r\nsegmented"
  let seg_rec = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "response"),
      ("WARC-Record-ID", "<urn:uuid:bpp-remote-10>"),
      ("WARC-Date", "2026-12-24T00:00:00Z"),
      ("WARC-Target-URI", url),
      ("Content-Type", "application/http; msgtype=response"),
      ("WARC-Segment-Number", "1"),
      ("WARC-Payload-Digest", @digest.format_warc_digest_sha256(b"segmented")),
      ("Content-Length", raw.length().to_string()),
    ],
    raw,
  )
  let wacz = bpp_remote_single_wacz(
    seg_rec,
    @digest.format_warc_digest_sha256(b"segmented"),
    url~,
    surt="org,example)/seg",
  )
  match bpp_replay(wacz, url, "20261224000000") {
    Err(@pipeline.WaczError(msg)) =>
      assert_true(msg.contains("rejects segmented WARC record"))
    _ => fail("expected segmented record rejection")
  }
  let cont_rec = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "continuation"),
      ("WARC-Record-ID", "<urn:uuid:bpp-remote-10-cont>"),
      ("WARC-Date", "2026-12-24T00:00:00Z"),
      ("WARC-Target-URI", url),
      ("WARC-Segment-Origin-ID", "<urn:uuid:bpp-remote-10>"),
      ("WARC-Segment-Number", "2"),
      ("WARC-Segment-Total-Length", raw.length().to_string()),
      ("Content-Length", raw.length().to_string()),
    ],
    raw,
  )
  let cont_wacz = bpp_remote_single_wacz(
    cont_rec,
    @digest.format_warc_digest_sha256(raw),
    url~,
    surt="org,example)/seg",
    warc_type=Some("continuation"),
  )
  match bpp_replay(cont_wacz, url, "20261224000000") {
    Err(@pipeline.WaczError(msg)) =>
      assert_true(msg.contains("rejects segmented WARC record"))
    _ => fail("expected continuation record rejection")
  }
}

///|
test "bug REMOTE-11: unanchored digest, forged status/MIME, and revisit metadata fail closed" {
  let url = "https://example.org/forge"
  let body = b"<html><body>FORGE</body></html>"
  let rec = bpp_http_response_record(
    "<urn:uuid:bpp-remote-11>", "2026-12-24T00:00:00Z", url, body,
  )
  let digest = @digest.format_warc_digest_sha256(body)
  let wire = @codec.encode_record_gz(rec, level=6)
  let parsed = @codec.parse_all_gz(wire).unwrap()[0]
  let no_digest_cdx = "org,example)/forge 20261224000000 {\"url\":\"" +
    url +
    "\",\"mime\":\"text/html\",\"status\":200,\"length\":" +
    parsed.record_length.to_string() +
    ",\"offset\":" +
    parsed.offset.to_string() +
    ",\"filename\":\"data.warc.gz\",\"warc-type\":\"response\"}\n"
  let no_digest_wacz = bpp_remote_single_wacz(
    rec,
    digest,
    url~,
    surt="org,example)/forge",
    cdx_line=Some(no_digest_cdx),
  )
  match bpp_replay(no_digest_wacz, url, "20261224000000") {
    Err(@pipeline.WaczError(msg)) =>
      assert_true(msg.contains("lacks authenticated digest anchor"))
    _ => fail("expected missing CDXJ digest rejection")
  }
  let forged_status = bpp_remote_single_wacz(
    rec,
    digest,
    url~,
    surt="org,example)/forge",
    status=Some(404),
  )
  match bpp_replay(forged_status, url, "20261224000000") {
    Err(@pipeline.WaczError(msg)) =>
      assert_true(msg.contains("HTTP status mismatch"))
    _ => fail("expected forged status rejection")
  }
  let forged_mime = bpp_remote_single_wacz(
    rec,
    digest,
    url~,
    surt="org,example)/forge",
    mime=Some("text/plain"),
  )
  match bpp_replay(forged_mime, url, "20261224000000") {
    Err(@pipeline.WaczError(msg)) => assert_true(msg.contains("MIME mismatch"))
    _ => fail("expected forged MIME rejection")
  }
  // Revisit without WARC-Profile.
  let rev_raw = b"HTTP/1.1 304 Not Modified\r\nContent-Type: text/html\r\n\r\n"
  let rev_no_profile = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "revisit"),
      ("WARC-Record-ID", "<urn:uuid:bpp-remote-11-rev>"),
      ("WARC-Date", "2026-12-24T00:00:00Z"),
      ("WARC-Target-URI", url),
      ("Content-Type", "application/http; msgtype=response"),
      ("WARC-Payload-Digest", digest),
      ("Content-Length", rev_raw.length().to_string()),
    ],
    rev_raw,
  )
  let rev_wacz = bpp_remote_single_wacz(
    rev_no_profile,
    digest,
    url~,
    surt="org,example)/forge",
    mime=Some("warc/revisit"),
    status=Some(304),
    warc_type=Some("revisit"),
  )
  match bpp_replay(rev_wacz, url, "20261224000000") {
    Err(@pipeline.WaczError(msg)) =>
      assert_true(msg.contains("missing required WARC-Profile"))
    _ => fail("expected revisit missing profile rejection")
  }
  // Revisit body injection without a verified WARC-Block-Digest.
  let inj_raw = b"HTTP/1.1 200 OK\r\nContent-Type: text/html\r\n\r\nINJECTED"
  let rev_inject = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "revisit"),
      ("WARC-Record-ID", "<urn:uuid:bpp-remote-11-inject>"),
      ("WARC-Date", "2026-12-24T00:00:00Z"),
      ("WARC-Target-URI", url),
      ("Content-Type", "application/http; msgtype=response"),
      (
        "WARC-Profile", "http://netpreserve.org/warc/1.1/revisit/identical-payload-digest",
      ),
      ("WARC-Payload-Digest", digest),
      ("Content-Length", inj_raw.length().to_string()),
    ],
    inj_raw,
  )
  let inject_wacz = bpp_remote_single_wacz(
    rev_inject,
    digest,
    url~,
    surt="org,example)/forge",
    mime=Some("warc/revisit"),
    status=Some(200),
    warc_type=Some("revisit"),
    auto_digest=false,
  )
  match bpp_replay(inject_wacz, url, "20261224000000") {
    Err(@pipeline.WaczError(msg)) =>
      assert_true(msg.contains("revisit body injection"))
    _ => fail("expected revisit body injection rejection")
  }
  // Valid revisit with profile and matching digest replays.
  let rev_ok = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "revisit"),
      ("WARC-Record-ID", "<urn:uuid:bpp-remote-11-ok>"),
      ("WARC-Date", "2026-12-24T00:00:00Z"),
      ("WARC-Target-URI", url),
      ("Content-Type", "application/http; msgtype=response"),
      (
        "WARC-Profile", "http://netpreserve.org/warc/1.1/revisit/identical-payload-digest",
      ),
      ("WARC-Payload-Digest", digest),
      ("Content-Length", rev_raw.length().to_string()),
    ],
    rev_raw,
  )
  let rev_ok_wacz = bpp_remote_single_wacz(
    rev_ok,
    digest,
    url~,
    surt="org,example)/forge",
    mime=Some("warc/revisit"),
    status=Some(304),
    warc_type=Some("revisit"),
  )
  let rev_replay = bpp_replay(rev_ok_wacz, url, "20261224000000").unwrap()
  assert_eq(rev_replay.http_status, Some(304))
  assert_eq(rev_replay.body_bytes, b"")
}

///|
fn bpp_z64_extra(uncomp : Int64, comp : Int64, total_len : Int32) -> Bytes {
  let buf = @buffer.Buffer()
  bpp_u16_le(buf, 0x0001)
  bpp_u16_le(buf, total_len - 4)
  bpp_u64_le(buf, uncomp)
  bpp_u64_le(buf, comp)
  for _ in 0..<(total_len - 20) {
    buf.write_byte(b'\x00')
  }
  buf.to_bytes()
}

///|
fn bpp_build_z64_lfh_wacz(
  gz_wire : Bytes,
  cdx_bytes : Bytes,
  pages_bytes : Bytes,
  dp_bytes : Bytes,
  dd_bytes : Bytes,
  archive_lfh_extra : Bytes,
) -> Bytes {
  let entries : Array[(String, Bytes)] = [
    ("archive/data.warc.gz", gz_wire),
    ("indexes/index.cdx", cdx_bytes),
    ("pages/pages.jsonl", pages_bytes),
    ("datapackage.json", dp_bytes),
    ("datapackage-digest.json", dd_bytes),
  ]
  let out = @buffer.Buffer()
  let cd_names : Array[Bytes] = []
  let cd_crcs : Array[UInt32] = []
  let cd_sizes : Array[UInt32] = []
  let cd_offs : Array[UInt32] = []
  for idx in 0..<entries.length() {
    let (nm, body) = entries[idx]
    let nb = @utf8.encode(nm)
    let off = out.length().reinterpret_as_uint()
    let crc = @gzip.crc32(body)
    let sz = body.length().reinterpret_as_uint()
    let is_arch = idx == 0
    let lfh_sz = if is_arch { 0xffffffffU } else { sz }
    let lfh_extra = if is_arch { archive_lfh_extra } else { b"" }
    bpp_u32_le(out, 0x04034b50U)
    bpp_u16_le(out, 45)
    bpp_u16_le(out, 0x0800)
    bpp_u16_le(out, 0)
    bpp_u16_le(out, 0)
    bpp_u16_le(out, 0x0021)
    bpp_u32_le(out, crc)
    bpp_u32_le(out, lfh_sz)
    bpp_u32_le(out, lfh_sz)
    bpp_u16_le(out, nb.length())
    bpp_u16_le(out, lfh_extra.length())
    out.write_bytesview(nb[:])
    out.write_bytesview(lfh_extra[:])
    out.write_bytesview(body[:])
    cd_names.push(nb)
    cd_crcs.push(crc)
    cd_sizes.push(sz)
    cd_offs.push(off)
  }
  let cd_start = out.length().reinterpret_as_uint()
  for i in 0..<cd_names.length() {
    bpp_u32_le(out, 0x02014b50U)
    bpp_u16_le(out, 0x032d)
    bpp_u16_le(out, 45)
    bpp_u16_le(out, 0x0800)
    bpp_u16_le(out, 0)
    bpp_u16_le(out, 0)
    bpp_u16_le(out, 0x0021)
    bpp_u32_le(out, cd_crcs[i])
    bpp_u32_le(out, cd_sizes[i])
    bpp_u32_le(out, cd_sizes[i])
    bpp_u16_le(out, cd_names[i].length())
    bpp_u16_le(out, 0)
    bpp_u16_le(out, 0)
    bpp_u16_le(out, 0)
    bpp_u16_le(out, 0)
    bpp_u32_le(out, 0x81a40000U)
    bpp_u32_le(out, cd_offs[i])
    out.write_bytesview(cd_names[i][:])
  }
  let cd_sz = out.length().reinterpret_as_uint() - cd_start
  bpp_u32_le(out, 0x06054b50U)
  bpp_u16_le(out, 0)
  bpp_u16_le(out, 0)
  bpp_u16_le(out, cd_names.length())
  bpp_u16_le(out, cd_names.length())
  bpp_u32_le(out, cd_sz)
  bpp_u32_le(out, cd_start)
  bpp_u16_le(out, 0)
  out.to_bytes()
}

///|
test "bug REMOTE-12: cumulative manifest/index caps and request-count boundaries are enforced" {
  let body = b"<html><body>CAPS</body></html>"
  let rec = bpp_http_response_record(
    "<urn:uuid:bpp-remote-12>", "2026-12-24T00:00:00Z", "https://example.org/caps",
    body,
  )
  let digest = @digest.format_warc_digest_sha256(body)
  let notes = Bytes::make(500, b'n')
  let gz = @codec.encode_record_gz(rec, level=6)
  let cdx = bpp_cdxj_line(
    "org,example)/caps",
    "20261224000000",
    "https://example.org/caps",
    "text/html",
    200,
    digest,
    gz.length(),
    0,
    "data.warc.gz",
    "response",
  )
  let base_wacz = bpp_remote_single_wacz(
    rec,
    digest,
    url="https://example.org/caps",
    surt="org,example)/caps",
    cdx_line=Some(cdx),
    extra_entries=[("indexes/notes.txt", notes)],
    extra_resources=[bpp_resource_json("notes.txt", "indexes/notes.txt", notes)],
  )
  let cdx_len = @utf8.encode(cdx).length()
  let base_limits = @pipeline.RemoteSessionLimits::default()
  // max_total_index_bytes: cdx + notes must fit; cdx + 100 must not.
  let too_small = { ..base_limits, max_total_index_bytes: cdx_len + 100, }
  match bpp_drive_limits(base_wacz, too_small) {
    Err(@pipeline.WaczError(msg)) =>
      assert_true(msg.contains("max_total_index_bytes"))
    _ => fail("expected max_total_index_bytes rejection")
  }
  let exact_idx = {
    ..base_limits,
    max_total_index_bytes: cdx_len + notes.length(),
  }
  assert_true(bpp_drive_limits(base_wacz, exact_idx) is Ok(_))
  // max_manifest_requests: 6 requests required (3 required files + index.cdx + archive LFH + notes).
  let five_reqs = { ..base_limits, max_manifest_requests: 5, }
  match bpp_drive_limits(base_wacz, five_reqs) {
    Err(@pipeline.WaczError(msg)) =>
      assert_true(msg.contains("max_manifest_requests"))
    _ => fail("expected max_manifest_requests rejection")
  }
  let six_reqs = { ..base_limits, max_manifest_requests: 6, }
  assert_true(bpp_drive_limits(base_wacz, six_reqs) is Ok(_))
  // max_manifest_bytes per-request cap.
  let zero_manifest = { ..base_limits, max_manifest_bytes: 0L, }
  match bpp_drive_limits(base_wacz, zero_manifest) {
    Err(@pipeline.WaczError(msg)) =>
      assert_true(msg.contains("max_manifest_bytes"))
    _ => fail("expected max_manifest_bytes rejection")
  }
  let tiny_manifest = { ..base_limits, max_manifest_bytes: 10L, }
  match bpp_drive_limits(base_wacz, tiny_manifest) {
    Err(@pipeline.WaczError(msg)) =>
      assert_true(msg.contains("max_manifest_bytes"))
    _ => fail("expected tiny max_manifest_bytes rejection")
  }
  // Cumulative total_manifest_bytes cap across auxiliary files.
  let aux_blob = Bytes::make(1500, b'M')
  let extra_entries : Array[(String, Bytes)] = []
  let extra_resources : Array[String] = []
  for i in 0..<6 {
    let fname = "aux\{i}.bin"
    let fpath = "extra/" + fname
    extra_entries.push((fpath, aux_blob))
    extra_resources.push(bpp_resource_json(fname, fpath, aux_blob))
  }
  let oom_wacz = bpp_remote_single_wacz(
    rec,
    digest,
    url="https://example.org/caps",
    surt="org,example)/caps",
    extra_entries~,
    extra_resources~,
  )
  let oom_limits = { ..base_limits, max_manifest_bytes: 2000L, }
  match bpp_drive_limits(oom_wacz, oom_limits) {
    Err(@pipeline.WaczError(msg)) =>
      assert_true(msg.contains("total_manifest_bytes"))
    _ => fail("expected cumulative total_manifest_bytes rejection")
  }
}

///|
test "bug REMOTE-13: ZIP64 0xffffffff LFH sentinel retries and duplicate ZIP entries are rejected" {
  let url = "https://example.org/z64"
  let body = b"z64-verified"
  let rec = bpp_http_response_record(
    "<urn:uuid:bpp-remote-13>",
    "2026-12-24T00:00:00Z",
    url,
    body,
    content_type="text/plain",
  )
  let gz = @codec.encode_record_gz(rec, level=6)
  let pd = @digest.format_warc_digest_sha256(body)
  let cdx_bytes = @utf8.encode(
    bpp_cdxj_line(
      "org,example)/z64",
      "20261224000000",
      url,
      "text/plain",
      200,
      pd,
      gz.length(),
      0,
      "data.warc.gz",
      "response",
    ),
  )
  let pages_bytes = @utf8.encode(
    "{\"format\":\"json-pages-1.0\",\"id\":\"pages\",\"title\":\"All Pages\"}\n",
  )
  let dp_bytes = @utf8.encode(
    bpp_datapackage_json([
      bpp_resource_json("data.warc.gz", "archive/data.warc.gz", gz),
      bpp_resource_json("index.cdx", "indexes/index.cdx", cdx_bytes),
      bpp_resource_json("pages.jsonl", "pages/pages.jsonl", pages_bytes),
    ]),
  )
  let dd_bytes = @utf8.encode(
    "{\"path\":\"datapackage.json\",\"hash\":\"\{bpp_sha256_uri(dp_bytes[:])}\"}",
  )
  let ok_extra = bpp_z64_extra(
    gz.length().to_int64(),
    gz.length().to_int64(),
    20,
  )
  let ok_wacz = bpp_build_z64_lfh_wacz(
    gz, cdx_bytes, pages_bytes, dp_bytes, dd_bytes, ok_extra,
  )
  let (_, ok_replay, ok_log) = @pipeline.simulate_remote_wacz_replay(
    ok_wacz[:],
    url,
    "20261224000000",
  ).unwrap()
  assert_eq(ok_replay.body_text, "z64-verified")
  let mut lfh_fetches = 0
  for r in ok_log {
    if r.tag == "lfh:archive/data.warc.gz" {
      lfh_fetches = lfh_fetches + 1
    }
  }
  assert_eq(lfh_fetches, 2)
  let bad_extra = bpp_z64_extra(999999L, gz.length().to_int64(), 20)
  let bad_wacz = bpp_build_z64_lfh_wacz(
    gz, cdx_bytes, pages_bytes, dp_bytes, dd_bytes, bad_extra,
  )
  match bpp_replay(bad_wacz, url, "20261224000000") {
    Err(@pipeline.WaczError(msg)) =>
      assert_true(msg.contains("ZIP64 uncompressed size mismatch"))
    _ => fail("expected ZIP64 size mismatch rejection")
  }
  let bogus_wacz = bpp_build_z64_lfh_wacz(
    gz,
    cdx_bytes,
    pages_bytes,
    dp_bytes,
    dd_bytes,
    Bytes::make(20, b'\x00'),
  )
  match bpp_replay(bogus_wacz, url, "20261224000000") {
    Err(@pipeline.WaczError(msg)) => assert_true(msg.contains("0x0001"))
    _ => fail("expected missing 0x0001 ZIP64 extra rejection")
  }
  // Duplicate ZIP entry names must be rejected during Central Directory parsing.
  let dup_wacz = bpp_build_zip(
    [
      ("archive/data.warc.gz", gz),
      ("archive/data.warc.gz", gz),
      ("indexes/index.cdx", cdx_bytes),
      ("pages/pages.jsonl", pages_bytes),
      ("datapackage.json", dp_bytes),
      ("datapackage-digest.json", dd_bytes),
    ],
    [],
  )
  match bpp_drive_limits(dup_wacz, @pipeline.RemoteSessionLimits::default()) {
    Err(@pipeline.WaczError(msg)) =>
      assert_true(msg.contains("duplicate ZIP entry"))
    _ => fail("expected duplicate ZIP entry rejection")
  }
}

///|
test "bug REMOTE-14: session and replay limits enforce exact boundaries" {
  let url = "https://example.org/limits"
  let body = b"<html><body>LIMITS</body></html>"
  let rec = bpp_http_response_record(
    "<urn:uuid:bpp-remote-14>", "2026-12-24T00:00:00Z", url, body,
  )
  let digest = @digest.format_warc_digest_sha256(body)
  let wacz = bpp_remote_single_wacz(
    rec,
    digest,
    url~,
    surt="org,example)/limits",
  )
  let total = wacz.length().to_int64()
  let base = @pipeline.RemoteSessionLimits::default()
  // Constructor boundaries.
  assert_true(
    @pipeline.WaczRemoteSession::new(21L) is Err(@pipeline.WaczError(_)),
  )
  assert_true(
    @pipeline.WaczRemoteSession::new(0L) is Err(@pipeline.WaczError(_)),
  )
  assert_true(
    @pipeline.WaczRemoteSession::new(total, tail_bytes=21L)
    is Err(@pipeline.WaczError(_)),
  )
  for
    lim in [
      { ..base, max_cd_bytes: -1L, },
      { ..base, max_manifest_bytes: -1L, },
      { ..base, max_manifest_requests: -1, },
      { ..base, max_total_index_bytes: -1, },
      { ..base, max_replay_compressed_bytes: -1L, },
      { ..base, max_replay_uncompressed_bytes: -1, },
      { ..base, max_http_gzip_bytes: -1, },
    ] {
    assert_true(
      @pipeline.WaczRemoteSession::new(total, limits=lim)
      is Err(
        @pipeline.WaczError("RemoteSessionLimits fields must be non-negative"),
      ),
    )
  }
  // Replay compressed-byte boundary.
  let session = @pipeline.WaczRemoteSession::new(total).unwrap()
  ignore(bpp_drive(session, wacz).unwrap())
  let req = session.request_replay(url, "20261224000000").unwrap()
  let slice = bpp_slice(wacz, req.range)
  let small_comp = {
    ..base,
    max_replay_compressed_bytes: req.range.length() - 1L,
  }
  let s_comp = @pipeline.WaczRemoteSession::new(total, limits=small_comp).unwrap()
  ignore(bpp_drive(s_comp, wacz).unwrap())
  match s_comp.request_replay(url, "20261224000000") {
    Err(@pipeline.WaczError(msg)) =>
      assert_true(msg.contains("max_replay_compressed_bytes"))
    _ => fail("expected max_replay_compressed_bytes rejection")
  }
  let exact_comp = { ..base, max_replay_compressed_bytes: req.range.length(), }
  let s_exact = @pipeline.WaczRemoteSession::new(total, limits=exact_comp).unwrap()
  ignore(bpp_drive(s_exact, wacz).unwrap())
  ignore(s_exact.request_replay(url, "20261224000000").unwrap())
  let exact_replay = s_exact.supply_replay_range(slice).unwrap()
  assert_true(exact_replay.body_text.contains("LIMITS"))
  // Replay uncompressed-byte boundary.
  let zero_uncomp = { ..base, max_replay_uncompressed_bytes: 0, }
  let s_uncomp = @pipeline.WaczRemoteSession::new(total, limits=zero_uncomp).unwrap()
  ignore(bpp_drive(s_uncomp, wacz).unwrap())
  ignore(s_uncomp.request_replay(url, "20261224000000").unwrap())
  assert_true(
    s_uncomp.supply_replay_range(slice) is Err(@pipeline.WaczError(_)),
  )
  // HTTP Content-Encoding: gzip output cap.
  let gz_body = @gzip.compress(Bytes::make(1000, b'a'), level=6)
  let gz_rec = bpp_http_response_record(
    "<urn:uuid:bpp-remote-14-gz>",
    "2026-12-24T00:00:00Z",
    "https://example.org/gz-cap",
    gz_body,
    content_encoding="gzip",
    content_type="text/plain",
  )
  let gz_digest = @digest.format_warc_digest_sha256(gz_body)
  let gz_wacz = bpp_remote_single_wacz(
    gz_rec,
    gz_digest,
    url="https://example.org/gz-cap",
    surt="org,example)/gz-cap",
    mime=Some("text/plain"),
  )
  let small_gz = { ..base, max_http_gzip_bytes: 10, }
  match
    bpp_replay_limits(
      gz_wacz, "https://example.org/gz-cap", "20261224000000", small_gz,
    ) {
    Err(@pipeline.WaczError(msg)) =>
      assert_true(
        msg.contains("failed decompressing HTTP Content-Encoding: gzip"),
      )
    _ => fail("expected max_http_gzip_bytes rejection")
  }
  let gz_replay = bpp_replay(
    gz_wacz, "https://example.org/gz-cap", "20261224000000",
  ).unwrap()
  assert_eq(gz_replay.body_bytes.length(), 1000)
  // State-machine wrong tag/start errors.
  let s = @pipeline.WaczRemoteSession::new(total).unwrap()
  match s.next_step() {
    @pipeline.NeedRanges(reqs) => {
      assert_eq(reqs[0].tag, "tail")
      assert_true(
        s.supply_range(
          "wrong",
          reqs[0].range.start,
          bpp_slice(wacz, reqs[0].range),
        )
        is Err(@pipeline.WaczError(_)),
      )
    }
    _ => fail("expected tail NeedRanges")
  }
}
