///|
fn bpv_next(state : UInt64) -> UInt64 {
  state * 6364136223846793005UL + 1442695040888963407UL
}

///|
fn bpv_pick(state : UInt64, n : Int32) -> Int32 {
  if n <= 0 {
    0
  } else {
    ((state >> 33) & 0x7fffffffUL).to_int() % n
  }
}

///|
fn bpv_bytes(seed : UInt64, len : Int32) -> Bytes {
  let mut state = seed
  Bytes::makei(len, fn(_i) {
    state = bpv_next(state)
    ((state >> 33) & 0xffUL).to_int().to_byte()
  })
}

///|
fn bpv_ascii(seed : UInt64, len : Int32) -> String {
  let mut state = seed
  let sb = StringBuilder()
  for _ in 0..<len {
    state = bpv_next(state)
    let c = 97 + bpv_pick(state, 26)
    sb.write_char(c.to_char().unwrap())
  }
  sb.to_string()
}

///|
fn bpv_count(report : @validate.ValidationReport, code : String) -> Int32 {
  let mut n = 0
  for d in report.diagnostics {
    if d.code == code {
      n = n + 1
    }
  }
  n
}

///|
fn bpv_count_sev(
  report : @validate.ValidationReport,
  code : String,
  sev : @validate.Severity,
) -> Int32 {
  let mut n = 0
  for d in report.diagnostics {
    if d.code == code && d.severity == sev {
      n = n + 1
    }
  }
  n
}

///|
fn bpv_sha256(data : BytesView) -> String {
  @digest.format_warc_digest_sha256(data)
}

///|
fn bpv_md5(data : BytesView) -> String {
  @digest.format_warc_digest_md5(data)
}

///|
fn bpv_sha384(data : BytesView) -> String {
  @digest.format_warc_digest_sha384(data)
}

///|
fn bpv_sha512(data : BytesView) -> String {
  @digest.format_warc_digest_sha512(data)
}

///|
fn bpv_base64(data : BytesView) -> String {
  let alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
  let sb = StringBuilder()
  let mut i = 0
  while i + 3 <= data.length() {
    let a = data[i].to_int()
    let b = data[i + 1].to_int()
    let c = data[i + 2].to_int()
    sb.write_char(alphabet[(a >> 2) & 0x3f].to_int().to_char().unwrap())
    sb.write_char(
      alphabet[((a & 3) << 4) | (b >> 4)].to_int().to_char().unwrap(),
    )
    sb.write_char(
      alphabet[((b & 15) << 2) | (c >> 6)].to_int().to_char().unwrap(),
    )
    sb.write_char(alphabet[c & 0x3f].to_int().to_char().unwrap())
    i = i + 3
  }
  let rem = data.length() - i
  if rem == 1 {
    let a = data[i].to_int()
    sb.write_char(alphabet[(a >> 2) & 0x3f].to_int().to_char().unwrap())
    sb.write_char(alphabet[(a & 3) << 4].to_int().to_char().unwrap())
    sb.write_string("==")
  } else if rem == 2 {
    let a = data[i].to_int()
    let b = data[i + 1].to_int()
    sb.write_char(alphabet[(a >> 2) & 0x3f].to_int().to_char().unwrap())
    sb.write_char(
      alphabet[((a & 3) << 4) | (b >> 4)].to_int().to_char().unwrap(),
    )
    sb.write_char(alphabet[(b & 15) << 2].to_int().to_char().unwrap())
    sb.write_char('=')
  }
  sb.to_string()
}

///|
fn bpv_unpadded(s : String) -> String {
  let sb = StringBuilder()
  for ch in s {
    if ch != '=' {
      sb.write_char(ch)
    }
  }
  sb.to_string()
}

///|
fn bpv_chunked(chunks : Array[Bytes]) -> Bytes {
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
fn bpv_http_response(
  status : Int32,
  ct : String,
  body : Bytes,
  chunked : Bool,
  extra~ : String = "",
) -> (Bytes, Bytes) {
  let head = "HTTP/1.1 " +
    status.to_string() +
    " OK\r\nContent-Type: " +
    ct +
    "\r\n" +
    (if chunked { "Transfer-Encoding: chunked\r\n" } else { "" }) +
    extra +
    "\r\n"
  let head_bytes = @utf8.encode(head)
  if chunked {
    let raw_body = bpv_chunked([body])
    (head_bytes + raw_body, body)
  } else {
    (head_bytes + body, body)
  }
}

///|
fn bpv_resource(
  id : String,
  uri : String,
  date : String,
  payload : Bytes,
) -> @codec.WarcRecord {
  let rec = @codec.build_resource(
    record_id=id,
    date~,
    target_uri=uri,
    content_type="application/octet-stream",
    payload,
  )
  let hdr = rec.header
    .with_field("WARC-Block-Digest", bpv_sha256(payload))
    .with_field("WARC-Payload-Digest", bpv_sha256(payload))
  @codec.make_record(hdr.version, hdr.fields, payload)
}

///|
fn bpv_revisit(
  id : String,
  uri : String,
  date : String,
  pd : String,
  refers_to? : String,
  refers_to_target_uri? : String,
  refers_to_date? : String,
) -> @codec.WarcRecord {
  @codec.build_revisit(
    record_id=id,
    date~,
    target_uri=uri,
    profile="http://netpreserve.org/warc/1.1/revisit/identical-payload-digest",
    payload_digest=pd,
    refers_to?,
    refers_to_target_uri?,
    refers_to_date?,
  )
}

///|
fn bpv_split_sizes(total : Int32, n : Int32) -> Array[Int32] {
  let out : Array[Int32] = []
  if n <= 1 {
    out.push(total)
    return out
  }
  let base = total / n
  let rem = total % n
  for i in 0..<n {
    out.push(base + (if i < rem { 1 } else { 0 }))
  }
  out
}

///|
fn bpv_seg_chain(
  origin_id : String,
  uri : String,
  date : String,
  full : Bytes,
  n_segs : Int32,
  trunc_seg~ : Int32 = 0,
  trunc_reason~ : String = "length",
  cont_uri~ : String = "",
  revisit~ : Bool = false,
) -> Array[@codec.WarcRecord] {
  let sizes = bpv_split_sizes(full.length(), n_segs)
  let out : Array[@codec.WarcRecord] = []
  let mut pos = 0
  for i in 0..<n_segs {
    let sz = sizes[i]
    let slice = full[pos:pos + sz].to_owned()
    pos = pos + sz
    let seg_num = i + 1
    let fields : Array[(String, String)] = []
    if seg_num == 1 {
      fields.push(("WARC-Type", if revisit { "revisit" } else { "resource" }))
      fields.push(("WARC-Record-ID", origin_id))
      fields.push(("WARC-Date", date))
      fields.push(("WARC-Target-URI", uri))
      if revisit {
        fields.push(
          (
            "WARC-Profile", "http://netpreserve.org/warc/1.1/revisit/identical-payload-digest",
          ),
        )
      } else {
        fields.push(("Content-Type", "application/octet-stream"))
      }
      fields.push(("WARC-Segment-Number", "1"))
      fields.push(("WARC-Block-Digest", bpv_sha256(slice)))
      fields.push(("WARC-Payload-Digest", bpv_sha256(full)))
    } else {
      let cont_id = if origin_id.length() >= 3 &&
        origin_id.has_prefix("<") &&
        origin_id.has_suffix(">") {
        origin_id[0:origin_id.length() - 1].to_owned() +
        "-seg-" +
        seg_num.to_string() +
        ">"
      } else {
        "<urn:segment:" + seg_num.to_string() + ">"
      }
      fields.push(("WARC-Type", "continuation"))
      fields.push(("WARC-Record-ID", cont_id))
      fields.push(("WARC-Date", date))
      fields.push(
        ("WARC-Target-URI", if cont_uri.is_empty() { uri } else { cont_uri }),
      )
      fields.push(("WARC-Segment-Origin-ID", origin_id))
      fields.push(("WARC-Segment-Number", seg_num.to_string()))
      if seg_num == n_segs {
        fields.push(("WARC-Segment-Total-Length", full.length().to_string()))
      }
      fields.push(("WARC-Block-Digest", bpv_sha256(slice)))
      if revisit {
        fields.push(("WARC-Payload-Digest", bpv_sha256(full)))
      }
    }
    if seg_num == trunc_seg {
      fields.push(("WARC-Truncated", trunc_reason))
    }
    fields.push(("Content-Length", slice.length().to_string()))
    out.push(@codec.make_record(@header.Warc1_1, fields, slice))
  }
  out
}

///|
test "bug VAL-01: duplicate singleton headers flagged DUPLICATE_HEADER except WARC-Concurrent-To" {
  let singletons : Array[String] = [
    "WARC-Type", "WARC-Record-ID", "WARC-Date", "Content-Length", "Content-Type",
    "WARC-Target-URI", "WARC-Block-Digest", "WARC-Payload-Digest", "WARC-IP-Address",
    "WARC-Refers-To", "WARC-Refers-To-Target-URI", "WARC-Refers-To-Date", "WARC-Profile",
    "WARC-Truncated", "WARC-Warcinfo-ID", "WARC-Filename", "WARC-Identified-Payload-Type",
    "WARC-Segment-Origin-ID", "WARC-Segment-Number", "WARC-Segment-Total-Length",
  ]
  for seed in 0..<40 {
    let name = singletons[seed % singletons.length()]
    let payload = bpv_bytes(seed.to_uint64() + 7UL, 4 + seed % 9)
    let id = "<urn:uuid:bpv-dup-\{seed}>"
    let uri = "https://example.org/dup/\{seed}"
    let date = "2026-12-24T10:00:0\{seed % 10}Z"
    let fields : Array[(String, String)] = [
      ("WARC-Type", "resource"),
      ("WARC-Record-ID", id),
      ("WARC-Date", date),
      ("WARC-Target-URI", uri),
      ("Content-Type", "application/octet-stream"),
      ("Content-Length", payload.length().to_string()),
    ]
    let dup_val = match name {
      "WARC-Type" => "resource"
      "WARC-Record-ID" => id
      "WARC-Date" => date
      "Content-Length" => payload.length().to_string()
      "Content-Type" => "application/octet-stream"
      "WARC-Target-URI" => uri
      "WARC-Block-Digest" => bpv_sha256(payload)
      "WARC-Payload-Digest" => bpv_sha256(payload)
      "WARC-Refers-To" => "<urn:uuid:bpv-missing>"
      "WARC-Refers-To-Target-URI" => uri
      "WARC-Refers-To-Date" => date
      "WARC-Profile" =>
        "http://netpreserve.org/warc/1.1/revisit/identical-payload-digest"
      "WARC-Truncated" => "length"
      "WARC-Warcinfo-ID" => "<urn:uuid:bpv-wi>"
      "WARC-Filename" => "x.warc"
      "WARC-Identified-Payload-Type" => "text/plain"
      "WARC-Segment-Origin-ID" => "<urn:uuid:bpv-orig>"
      "WARC-Segment-Number" => "1"
      "WARC-Segment-Total-Length" => "4"
      _ => "127.0.0.1"
    }
    fields.push((name, dup_val))
    fields.push((name, dup_val))
    let rec = @codec.make_record(@header.Warc1_1, fields, payload)
    let rep = @validate.validate_archive([rec])
    assert_eq(bpv_count(rep, "DUPLICATE_HEADER"), 1)
    let conc = @codec.make_record(
      @header.Warc1_1,
      [
        ("WARC-Type", "resource"),
        ("WARC-Record-ID", id),
        ("WARC-Date", date),
        ("WARC-Target-URI", uri),
        ("Content-Length", payload.length().to_string()),
        ("WARC-Concurrent-To", "<urn:uuid:bpv-a>"),
        ("WARC-Concurrent-To", "<urn:uuid:bpv-b>"),
      ],
      payload,
    )
    let rep_conc = @validate.validate_archive([conc])
    assert_eq(bpv_count(rep_conc, "DUPLICATE_HEADER"), 0)
  }
}

///|
test "bug VAL-02: valid unsupported digest algorithms warn UNSUPPORTED_DIGEST_ALGORITHM not error" {
  let algos = ["blake2b", "sha3-256", "sha999", "xxh3"]
  for seed in 0..<16 {
    let payload = bpv_bytes(seed.to_uint64() + 11UL, 8 + seed % 20)
    let id = "<urn:uuid:bpv-algo-\{seed}>"
    let uri = "https://example.org/algo/\{seed}"
    let date = "2026-12-24T10:01:0\{seed % 10}Z"
    let algo = algos[seed % algos.length()]
    let val = @digest.hex_encode(bpv_bytes(seed.to_uint64() + 99UL, 16))
    let unknown = algo + ":" + val
    let rec = @codec.make_record(
      @header.Warc1_1,
      [
        ("WARC-Type", "resource"),
        ("WARC-Record-ID", id),
        ("WARC-Date", date),
        ("WARC-Target-URI", uri),
        ("Content-Type", "application/octet-stream"),
        ("WARC-Block-Digest", unknown),
        ("WARC-Payload-Digest", unknown),
        ("Content-Length", payload.length().to_string()),
      ],
      payload,
    )
    let rep = @validate.validate_archive([rec])
    assert_true(rep.is_valid())
    assert_eq(bpv_count(rep, "UNSUPPORTED_DIGEST_ALGORITHM"), 2)
    assert_eq(
      bpv_count_sev(rep, "UNSUPPORTED_DIGEST_ALGORITHM", @validate.Warning),
      2,
    )
    assert_eq(bpv_count(rep, "INVALID_BLOCK_DIGEST"), 0)
    assert_eq(bpv_count(rep, "INVALID_PAYLOAD_DIGEST"), 0)
    let supported = match seed % 3 {
      0 => bpv_md5(payload)
      1 => bpv_sha384(payload)
      _ => bpv_sha512(payload)
    }
    let rec_ok = @codec.make_record(
      @header.Warc1_1,
      [
        ("WARC-Type", "resource"),
        ("WARC-Record-ID", id),
        ("WARC-Date", date),
        ("WARC-Target-URI", uri),
        ("Content-Type", "application/octet-stream"),
        ("WARC-Block-Digest", supported),
        ("WARC-Payload-Digest", supported),
        ("Content-Length", payload.length().to_string()),
      ],
      payload,
    )
    let rep_ok = @validate.validate_archive([rec_ok])
    assert_true(rep_ok.is_valid())
    assert_eq(rep_ok.warning_count, 0)
  }
}

///|
test "bug VAL-03: WARC-Truncated on segment 1 or intermediate continuation flagged INVALID_SEGMENT_TRUNCATION" {
  for seed in 0..<12 {
    let full = bpv_bytes(seed.to_uint64() + 21UL, 30 + seed % 20)
    let id = "<urn:uuid:bpv-trunc-\{seed}>"
    let uri = "https://example.org/trunc/\{seed}"
    let date = "2026-12-24T10:02:0\{seed % 10}Z"
    let n_segs = 2 + seed % 2
    let bad1 = bpv_seg_chain(
      id,
      uri,
      date,
      full,
      n_segs,
      trunc_seg=1,
      trunc_reason="length",
    )
    let rep1 = @validate.validate_archive(bad1)
    assert_false(rep1.is_valid())
    assert_true(bpv_count(rep1, "INVALID_SEGMENT_TRUNCATION") >= 1)
    if n_segs >= 3 {
      let bad_mid = bpv_seg_chain(
        id,
        uri,
        date,
        full,
        n_segs,
        trunc_seg=2,
        trunc_reason="disconnect",
      )
      let rep_mid = @validate.validate_archive(bad_mid)
      assert_false(rep_mid.is_valid())
      assert_true(bpv_count(rep_mid, "INVALID_SEGMENT_TRUNCATION") >= 1)
    }
    let good = bpv_seg_chain(
      id,
      uri,
      date,
      full,
      n_segs,
      trunc_seg=n_segs,
      trunc_reason="length",
    )
    let rep_good = @validate.validate_archive(good)
    assert_eq(bpv_count(rep_good, "INVALID_SEGMENT_TRUNCATION"), 0)
  }
}

///|
test "bug VAL-04: segment target URI mismatch flagged SEGMENT_TARGET_URI_MISMATCH with RFC 3986 equivalence" {
  for seed in 0..<12 {
    let full = bpv_bytes(seed.to_uint64() + 31UL, 24 + seed % 16)
    let id = "<urn:uuid:bpv-uri-\{seed}>"
    let path = bpv_ascii(seed.to_uint64() + 5UL, 6)
    let origin_uri = "https://Example.ORG:443/a/b/../c/\{path}?q=1"
    let equiv_uri = "https://example.org/a/c/\{path}?q=1"
    let other_uri = "https://example.org/a/c/\{path}?q=2"
    let date = "2026-12-24T10:03:0\{seed % 10}Z"
    let good = bpv_seg_chain(id, origin_uri, date, full, 2, cont_uri=equiv_uri)
    let rep_good = @validate.validate_archive(good)
    assert_eq(bpv_count(rep_good, "SEGMENT_TARGET_URI_MISMATCH"), 0)
    let bad = bpv_seg_chain(id, origin_uri, date, full, 2, cont_uri=other_uri)
    let rep_bad = @validate.validate_archive(bad)
    assert_false(rep_bad.is_valid())
    assert_eq(bpv_count(rep_bad, "SEGMENT_TARGET_URI_MISMATCH"), 1)
    let missing = bpv_seg_chain(id, origin_uri, date, full, 2, cont_uri="")
    let cont = missing[1]
    let stripped = @codec.make_record(
      cont.header.version,
      cont.header.fields.filter(fn(p) { p.0 != "WARC-Target-URI" }),
      cont.payload,
    )
    let rep_missing = @validate.validate_archive([missing[0], stripped])
    assert_false(rep_missing.is_valid())
    assert_eq(bpv_count(rep_missing, "SEGMENT_TARGET_URI_MISMATCH"), 1)
  }
}

///|
test "bug VAL-05: WARC-Segment-Origin-ID on non-continuation flagged INVALID_SEGMENT_ORIGIN_ID" {
  for seed in 0..<12 {
    let payload = bpv_bytes(seed.to_uint64() + 41UL, 6 + seed % 10)
    let id = "<urn:uuid:bpv-oid-\{seed}>"
    let uri = "https://example.org/oid/\{seed}"
    let date = "2026-12-24T10:04:0\{seed % 10}Z"
    let bad = @codec.make_record(
      @header.Warc1_1,
      [
        ("WARC-Type", "resource"),
        ("WARC-Record-ID", id),
        ("WARC-Date", date),
        ("WARC-Target-URI", uri),
        ("WARC-Segment-Origin-ID", "<urn:uuid:bpv-other>"),
        ("Content-Length", payload.length().to_string()),
      ],
      payload,
    )
    let rep = @validate.validate_archive([bad])
    assert_false(rep.is_valid())
    assert_eq(bpv_count(rep, "INVALID_SEGMENT_ORIGIN_ID"), 1)
    let origin = bpv_resource(id, uri, date, payload)
    let cont = @codec.make_record(
      @header.Warc1_1,
      [
        ("WARC-Type", "continuation"),
        ("WARC-Record-ID", "<urn:uuid:bpv-oid-cont-\{seed}>"),
        ("WARC-Date", date),
        ("WARC-Target-URI", uri),
        ("WARC-Segment-Origin-ID", id),
        ("WARC-Segment-Number", "2"),
        ("WARC-Segment-Total-Length", payload.length().to_string()),
        ("Content-Length", payload.length().to_string()),
      ],
      payload,
    )
    let rep2 = @validate.validate_archive([origin, cont])
    assert_false(rep2.is_valid())
    assert_eq(bpv_count(rep2, "INVALID_SEGMENT_ORIGIN_ID"), 1)
  }
}

///|
test "bug VAL-06: segmented revisit exempt from raw-block payload digest checks" {
  for seed in 0..<10 {
    let full = bpv_bytes(seed.to_uint64() + 51UL, 20 + seed % 12)
    let id = "<urn:uuid:bpv-revseg-\{seed}>"
    let uri = "https://example.org/revseg/\{seed}"
    let date = "2026-12-24T10:05:0\{seed % 10}Z"
    let chain = bpv_seg_chain(id, uri, date, full, 2, revisit=true)
    let rep = @validate.validate_archive(chain)
    assert_eq(bpv_count(rep, "PAYLOAD_DIGEST_MISMATCH"), 0)
    assert_eq(bpv_count(rep, "INVALID_PAYLOAD_DIGEST"), 0)
    let bad = @codec.make_record(
      chain[0].header.version,
      chain[0].header.fields.map(fn(p) {
        if p.0 == "WARC-Payload-Digest" {
          ("WARC-Payload-Digest", "sha256:!!!")
        } else {
          p
        }
      }),
      chain[0].payload,
    )
    let rep_bad = @validate.validate_archive([bad, chain[1]])
    assert_false(rep_bad.is_valid())
    assert_eq(bpv_count(rep_bad, "INVALID_PAYLOAD_DIGEST"), 1)
  }
}

///|
test "bug VAL-07: standalone HEAD/CONNECT 2xx chunked tolerance and concurrent GET rejection" {
  let empty_chunked = b"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n"
  for seed in 0..<10 {
    let uri = "https://example.org/head/\{seed}"
    let date = "2026-12-24T10:06:0\{seed % 10}Z"
    let req_id = "<urn:uuid:bpv-head-req-\{seed}>"
    let resp_id = "<urn:uuid:bpv-head-resp-\{seed}>"
    let http_method = if seed % 2 == 0 { "HEAD" } else { "CONNECT" }
    let req_raw = if http_method == "HEAD" {
      b"HEAD /head HTTP/1.1\r\nHost: example.org\r\n\r\n"
    } else {
      b"CONNECT example.org:443 HTTP/1.1\r\nHost: example.org:443\r\n\r\n"
    }
    let req = @codec.make_record(
      @header.Warc1_1,
      [
        ("WARC-Type", "request"),
        ("WARC-Record-ID", req_id),
        ("WARC-Date", date),
        ("WARC-Target-URI", uri),
        ("Content-Type", "application/http; msgtype=request"),
        ("WARC-Concurrent-To", resp_id),
        ("Content-Length", req_raw.length().to_string()),
      ],
      req_raw,
    )
    let resp = @codec.make_record(
      @header.Warc1_1,
      [
        ("WARC-Type", "response"),
        ("WARC-Record-ID", resp_id),
        ("WARC-Date", date),
        ("WARC-Target-URI", uri),
        ("Content-Type", "application/http; msgtype=response"),
        ("WARC-Concurrent-To", req_id),
        ("WARC-Payload-Digest", bpv_sha256(b"")),
        ("Content-Length", empty_chunked.length().to_string()),
      ],
      empty_chunked,
    )
    let rep = @validate.validate_archive([req, resp])
    assert_true(rep.is_valid())
    assert_eq(bpv_count(rep, "INVALID_HTTP_CHUNKED_BODY"), 0)
    let get_raw = b"GET /head HTTP/1.1\r\nHost: example.org\r\n\r\n"
    let get_req = @codec.make_record(
      @header.Warc1_1,
      [
        ("WARC-Type", "request"),
        ("WARC-Record-ID", req_id),
        ("WARC-Date", date),
        ("WARC-Target-URI", uri),
        ("Content-Type", "application/http; msgtype=request"),
        ("WARC-Concurrent-To", resp_id),
        ("Content-Length", get_raw.length().to_string()),
      ],
      get_raw,
    )
    let rep_get = @validate.validate_archive([get_req, resp])
    assert_false(rep_get.is_valid())
    assert_eq(bpv_count(rep_get, "INVALID_HTTP_CHUNKED_BODY"), 1)
    let bad_digest = @codec.make_record(
      resp.header.version,
      resp.header.fields.map(fn(p) {
        if p.0 == "WARC-Payload-Digest" {
          ("WARC-Payload-Digest", bpv_sha256(b"not-empty"))
        } else {
          p
        }
      }),
      resp.payload,
    )
    let rep_bad = @validate.validate_archive([req, bad_digest])
    assert_false(rep_bad.is_valid())
    assert_eq(bpv_count(rep_bad, "PAYLOAD_DIGEST_MISMATCH"), 1)
  }
}

///|
test "bug VAL-08: resolve_revisits canonicalizes digests across encodings" {
  for seed in 0..<12 {
    let payload = bpv_bytes(seed.to_uint64() + 61UL, 12 + seed % 20)
    let uri = "https://example.org/canon/\{seed}"
    let date = "2026-12-24T10:07:0\{seed % 10}Z"
    let sha256_bytes = @digest.sha256(payload)
    let sha1_bytes = @digest.sha1(payload)
    let md5_bytes = @digest.md5(payload)
    let sha384_bytes = @digest.sha384(payload)
    let sha512_bytes = @digest.sha512(payload)
    let pairs : Array[(String, String)] = [
      (
        "sha256:" + @digest.hex_encode(sha256_bytes),
        "sha256:" + @digest.base32_encode(sha256_bytes),
      ),
      (
        "sha256:" + @digest.base32_encode(sha256_bytes),
        "sha256:" + bpv_unpadded(@digest.base32_encode(sha256_bytes)),
      ),
      (
        "sha256:" + @digest.hex_encode(sha256_bytes),
        "sha256:" + bpv_base64(sha256_bytes),
      ),
      (
        "sha256:" + @digest.base32_encode(sha256_bytes),
        "sha-256:" + @digest.hex_encode(sha256_bytes),
      ),
      (
        "sha1:" + @digest.hex_encode(sha1_bytes),
        "sha1:" + @digest.base32_encode(sha1_bytes),
      ),
      (
        "md5:" + @digest.hex_encode(md5_bytes),
        "md5:" + @digest.base32_encode(md5_bytes),
      ),
      (
        "sha384:" + @digest.hex_encode(sha384_bytes),
        "sha384:" + @digest.base32_encode(sha384_bytes),
      ),
      (
        "sha512:" + @digest.hex_encode(sha512_bytes),
        "sha-512:" + @digest.hex_encode(sha512_bytes),
      ),
    ]
    for i in 0..<pairs.length() {
      let (orig_d, rev_d) = pairs[i]
      let orig = bpv_resource(
        "<urn:uuid:bpv-canon-orig-\{seed}-\{i}>",
        uri,
        date,
        payload,
      )
      let orig = @codec.make_record(
        orig.header.version,
        orig.header.fields.map(fn(p) {
          if p.0 == "WARC-Payload-Digest" {
            ("WARC-Payload-Digest", orig_d)
          } else {
            p
          }
        }),
        orig.payload,
      )
      let rev = bpv_revisit(
        "<urn:uuid:bpv-canon-rev-\{seed}-\{i}>",
        uri,
        date,
        rev_d,
      )
      let res = @validate.resolve_revisits([orig, rev])
      assert_eq(res.length(), 1)
      assert_eq(res[0].match_kind, @validate.ByUriAndDigest)
      assert_eq(res[0].target_index, Some(0))
    }
    let orig = bpv_resource(
      "<urn:uuid:bpv-canon-wrong-orig-\{seed}>",
      uri,
      date,
      payload,
    )
    let wrong = bpv_revisit(
      "<urn:uuid:bpv-canon-wrong-\{seed}>",
      uri,
      date,
      bpv_sha256(b"different-payload"),
    )
    let res_wrong = @validate.resolve_revisits([orig, wrong])
    assert_eq(res_wrong[0].match_kind, @validate.Unresolved)
  }
}

///|
test "bug VAL-09: resolve_revisits honors WARC-Refers-To-Target-URI" {
  for seed in 0..<10 {
    let payload = bpv_bytes(seed.to_uint64() + 71UL, 10 + seed % 15)
    let orig_uri = "https://example.org/orig/\{seed}"
    let rev_uri = "https://example.org/moved/\{seed}"
    let date = "2026-12-24T10:08:0\{seed % 10}Z"
    let orig = bpv_resource(
      "<urn:uuid:bpv-refuri-orig-\{seed}>",
      orig_uri,
      date,
      payload,
    )
    let rev = bpv_revisit(
      "<urn:uuid:bpv-refuri-rev-\{seed}>",
      rev_uri,
      date,
      bpv_sha256(payload),
      refers_to_target_uri=orig_uri,
    )
    let res = @validate.resolve_revisits([orig, rev])
    assert_eq(res[0].match_kind, @validate.ByUriAndDigest)
    assert_eq(res[0].target_index, Some(0))
    let rev_no_hint = bpv_revisit(
      "<urn:uuid:bpv-refuri-nohint-\{seed}>",
      rev_uri,
      date,
      bpv_sha256(payload),
    )
    let res_no = @validate.resolve_revisits([orig, rev_no_hint])
    assert_eq(res_no[0].match_kind, @validate.Unresolved)
  }
}

///|
test "bug VAL-10: resolve_revisits skips blank digests" {
  for seed in 0..<8 {
    let payload = bpv_bytes(seed.to_uint64() + 81UL, 8 + seed % 10)
    let uri = "https://example.org/blank/\{seed}"
    let date = "2026-12-24T10:09:0\{seed % 10}Z"
    let orig = bpv_resource(
      "<urn:uuid:bpv-blank-orig-\{seed}>",
      uri,
      date,
      payload,
    )
    let blank = if seed % 2 == 0 { "" } else { "   " }
    let rev = bpv_revisit("<urn:uuid:bpv-blank-rev-\{seed}>", uri, date, blank)
    let res = @validate.resolve_revisits([orig, rev])
    assert_eq(res.length(), 1)
    assert_eq(res[0].match_kind, @validate.Unresolved)
    let rep = @validate.validate_archive([orig, rev])
    assert_false(rep.is_valid())
    assert_eq(bpv_count(rep, "INVALID_PAYLOAD_DIGEST"), 1)
  }
}

///|
test "bug VAL-11: resolve_revisits restricts ByRecordId to payload-bearing originals" {
  for seed in 0..<8 {
    let payload = bpv_bytes(seed.to_uint64() + 91UL, 10 + seed % 12)
    let uri = "https://example.org/np/\{seed}"
    let date = "2026-12-24T10:10:0\{seed % 10}Z"
    let a = bpv_revisit(
      "<urn:uuid:bpv-cyc-a-\{seed}>",
      uri,
      date,
      bpv_sha256(payload),
      refers_to="<urn:uuid:bpv-cyc-b-\{seed}>",
    )
    let b = bpv_revisit(
      "<urn:uuid:bpv-cyc-b-\{seed}>",
      uri,
      date,
      bpv_sha256(payload),
      refers_to="<urn:uuid:bpv-cyc-a-\{seed}>",
    )
    let rep_cyc = @validate.validate_archive([a, b])
    assert_false(rep_cyc.is_valid())
    assert_eq(bpv_count(rep_cyc, "INVALID_REFERS_TO"), 2)
    let res_cyc = @validate.resolve_revisits([a, b])
    assert_eq(res_cyc.length(), 2)
    assert_eq(res_cyc[0].match_kind, @validate.Unresolved)
    assert_eq(res_cyc[1].match_kind, @validate.Unresolved)
    let self_rev = bpv_revisit(
      "<urn:uuid:bpv-self-\{seed}>",
      uri,
      date,
      bpv_sha256(payload),
      refers_to="<urn:uuid:bpv-self-\{seed}>",
    )
    let res_self = @validate.resolve_revisits([self_rev])
    assert_eq(res_self[0].match_kind, @validate.Unresolved)
    let wi = @codec.build_warcinfo(
      record_id="<urn:uuid:bpv-np-wi-\{seed}>",
      date~,
      b"software: test\r\n",
    )
    let req = @codec.build_request(
      record_id="<urn:uuid:bpv-np-req-\{seed}>",
      date~,
      target_uri=uri,
      b"GET /np HTTP/1.1\r\nHost: example.org\r\n\r\n",
    )
    let meta = @codec.make_record(
      @header.Warc1_1,
      [
        ("WARC-Type", "metadata"),
        ("WARC-Record-ID", "<urn:uuid:bpv-np-meta-\{seed}>"),
        ("WARC-Date", date),
        ("Content-Length", "4"),
      ],
      b"k: v",
    )
    let targets : Array[(String, @codec.WarcRecord)] = [
      ("<urn:uuid:bpv-np-wi-\{seed}>", wi),
      ("<urn:uuid:bpv-np-req-\{seed}>", req),
      ("<urn:uuid:bpv-np-meta-\{seed}>", meta),
    ]
    for i in 0..<targets.length() {
      let (tid, trec) = targets[i]
      let rev = bpv_revisit(
        "<urn:uuid:bpv-np-rev-\{seed}-\{i}>",
        uri,
        date,
        bpv_sha256(payload),
        refers_to=tid,
      )
      let res = @validate.resolve_revisits([trec, rev])
      assert_eq(res[0].match_kind, @validate.Unresolved)
      let rep = @validate.validate_archive([trec, rev])
      assert_false(rep.is_valid())
      assert_eq(bpv_count(rep, "INVALID_REFERS_TO"), 1)
    }
    let orig = bpv_resource(
      "<urn:uuid:bpv-np-orig-\{seed}>",
      uri,
      date,
      payload,
    )
    let good = bpv_revisit(
      "<urn:uuid:bpv-np-good-\{seed}>",
      uri,
      date,
      bpv_sha256(payload),
      refers_to="<urn:uuid:bpv-np-orig-\{seed}>",
    )
    let res_good = @validate.resolve_revisits([orig, good])
    assert_eq(res_good[0].match_kind, @validate.ByRecordId)
    assert_eq(res_good[0].target_index, Some(0))
  }
}

///|
test "bug VAL-12: INVALID_REFERS_TO and INVALID_CONCURRENT_TO angle-bracket syntax" {
  let malformed = [
    "urn:uuid:bpv-x", "<urn:uuid:a b>", "<urn:uuid:a<b>", "<urn:uuid:a", "<urn:uuid:a>>",
    "<>", "< >", "<urn:uuid:a\tb>", "  <urn:uuid:a>  x",
  ]
  for seed in 0..<18 {
    let bad = malformed[seed % malformed.length()]
    let payload = bpv_bytes(seed.to_uint64() + 101UL, 4 + seed % 8)
    let rec = @codec.make_record(
      @header.Warc1_1,
      [
        ("WARC-Type", "resource"),
        ("WARC-Record-ID", "<urn:uuid:bpv-refs-\{seed}>"),
        ("WARC-Date", "2026-12-24T10:11:0\{seed % 10}Z"),
        ("WARC-Target-URI", "https://example.org/refs/\{seed}"),
        ("WARC-Refers-To", bad),
        ("WARC-Concurrent-To", bad),
        ("Content-Length", payload.length().to_string()),
      ],
      payload,
    )
    let rep = @validate.validate_archive([rec])
    assert_false(rep.is_valid())
    assert_eq(bpv_count(rep, "INVALID_REFERS_TO"), 1)
    assert_eq(bpv_count(rep, "INVALID_CONCURRENT_TO"), 1)
    let good = @codec.make_record(
      @header.Warc1_1,
      [
        ("WARC-Type", "resource"),
        ("WARC-Record-ID", "<urn:uuid:bpv-refs-good-\{seed}>"),
        ("WARC-Date", "2026-12-24T10:11:0\{seed % 10}Z"),
        ("WARC-Target-URI", "https://example.org/refs/\{seed}"),
        ("WARC-Refers-To", "<urn:uuid:bpv-missing-\{seed}>"),
        ("WARC-Concurrent-To", "<urn:uuid:bpv-missing2-\{seed}>"),
        ("Content-Length", payload.length().to_string()),
      ],
      payload,
    )
    let rep_good = @validate.validate_archive([good])
    assert_eq(bpv_count(rep_good, "INVALID_REFERS_TO"), 0)
    assert_eq(bpv_count(rep_good, "INVALID_CONCURRENT_TO"), 0)
    assert_eq(bpv_count(rep_good, "UNRESOLVED_REFERS_TO"), 1)
    assert_eq(bpv_count(rep_good, "UNRESOLVED_CONCURRENT_TO"), 1)
  }
}

///|
test "bug VAL-13: WARC/1.0 fractional date warns WARC10_FRACTIONAL_DATE" {
  for frac_len in 1..<=9 {
    let frac = bpv_ascii(frac_len.to_uint64() + 3UL, frac_len)
    let dsb = StringBuilder()
    for ch in frac {
      let c = ch.to_int()
      dsb.write_char((48 + c % 10).to_char().unwrap())
    }
    let date = "2026-12-24T10:12:00." + dsb.to_string() + "Z"
    let payload = bpv_bytes(frac_len.to_uint64() + 111UL, 5)
    let rec10 = @codec.make_record(
      @header.Warc1_0,
      [
        ("WARC-Type", "resource"),
        ("WARC-Record-ID", "<urn:uuid:bpv-frac10-\{frac_len}>"),
        ("WARC-Date", date),
        ("WARC-Target-URI", "https://example.org/frac/\{frac_len}"),
        ("Content-Length", payload.length().to_string()),
      ],
      payload,
    )
    let rep10 = @validate.validate_archive([rec10])
    assert_true(rep10.is_valid())
    assert_eq(bpv_count(rep10, "WARC10_FRACTIONAL_DATE"), 1)
    assert_eq(
      bpv_count_sev(rep10, "WARC10_FRACTIONAL_DATE", @validate.Warning),
      1,
    )
    let rec11 = @codec.make_record(
      @header.Warc1_1,
      [
        ("WARC-Type", "resource"),
        ("WARC-Record-ID", "<urn:uuid:bpv-frac11-\{frac_len}>"),
        ("WARC-Date", date),
        ("WARC-Target-URI", "https://example.org/frac/\{frac_len}"),
        ("Content-Length", payload.length().to_string()),
      ],
      payload,
    )
    let rep11 = @validate.validate_archive([rec11])
    assert_true(rep11.is_valid())
    assert_eq(bpv_count(rep11, "WARC10_FRACTIONAL_DATE"), 0)
  }
  let bad_dates = ["2026-12-24T10:12:00.Z", "2026-12-24T10:12:00.1234567890Z"]
  for i in 0..<bad_dates.length() {
    let rec = @codec.make_record(
      @header.Warc1_1,
      [
        ("WARC-Type", "resource"),
        ("WARC-Record-ID", "<urn:uuid:bpv-badfrac-\{i}>"),
        ("WARC-Date", bad_dates[i]),
        ("WARC-Target-URI", "https://example.org/badfrac/\{i}"),
        ("Content-Length", "1"),
      ],
      b"x",
    )
    let rep = @validate.validate_archive([rec])
    assert_false(rep.is_valid())
    assert_eq(bpv_count(rep, "INVALID_WARC_DATE"), 1)
  }
}

///|
test "bug VAL-14: INVALID_WARC_TYPE for blank or non-token WARC-Type" {
  let invalid = [
    "", "   ", "bad type", "bad\ttype", "bad(type)", "bad/type", "bad,type", "bad;type",
    "bad=type", "bad\"type", "bad\\type",
  ]
  for seed in 0..<invalid.length() {
    let payload = bpv_bytes(seed.to_uint64() + 121UL, 3)
    let rec = @codec.make_record(
      @header.Warc1_1,
      [
        ("WARC-Type", invalid[seed]),
        ("WARC-Record-ID", "<urn:uuid:bpv-wt-\{seed}>"),
        ("WARC-Date", "2026-12-24T10:13:0\{seed % 10}Z"),
        ("Content-Length", payload.length().to_string()),
      ],
      payload,
    )
    let rep = @validate.validate_archive([rec])
    assert_false(rep.is_valid())
    assert_eq(bpv_count(rep, "INVALID_WARC_TYPE"), 1)
  }
  let valid = ["resource", "x-custom", "foo.bar", "a+b", "v1~2"]
  for seed in 0..<valid.length() {
    let payload = bpv_bytes(seed.to_uint64() + 131UL, 3)
    let rec = @codec.make_record(
      @header.Warc1_1,
      [
        ("WARC-Type", valid[seed]),
        ("WARC-Record-ID", "<urn:uuid:bpv-wt-ok-\{seed}>"),
        ("WARC-Date", "2026-12-24T10:13:0\{seed % 10}Z"),
        ("WARC-Target-URI", "https://example.org/wt/\{seed}"),
        ("Content-Length", payload.length().to_string()),
      ],
      payload,
    )
    let rep = @validate.validate_archive([rec])
    assert_eq(bpv_count(rep, "INVALID_WARC_TYPE"), 0)
  }
}

///|
test "bug VAL-15: UNSUPPORTED_DIGEST_ALGORITHM warning emitted in pass 1 on segmented records" {
  for seed in 0..<8 {
    let payload = bpv_bytes(seed.to_uint64() + 141UL, 6 + seed % 8)
    let algo = ["blake2b", "sha3-256", "sha999"][seed % 3]
    let rec = @codec.make_record(
      @header.Warc1_1,
      [
        ("WARC-Type", "resource"),
        ("WARC-Record-ID", "<urn:uuid:bpv-pass1-\{seed}>"),
        ("WARC-Date", "2026-12-24T10:14:0\{seed % 10}Z"),
        ("WARC-Target-URI", "https://example.org/pass1/\{seed}"),
        ("WARC-Segment-Number", "1"),
        (
          "WARC-Payload-Digest",
          algo + ":" + @digest.hex_encode(bpv_bytes(seed.to_uint64() + 5UL, 16)),
        ),
        ("Content-Length", payload.length().to_string()),
      ],
      payload,
    )
    let rep = @validate.validate_archive([rec])
    assert_false(rep.is_valid())
    assert_eq(bpv_count(rep, "INCOMPLETE_SEGMENTED_RECORD"), 1)
    assert_eq(bpv_count(rep, "UNSUPPORTED_DIGEST_ALGORITHM"), 1)
    assert_eq(
      bpv_count_sev(rep, "UNSUPPORTED_DIGEST_ALGORITHM", @validate.Warning),
      1,
    )
  }
}

///|
test "bug VAL-16: unknown digest algorithm fails closed on empty chunked body" {
  let empty_chunked = b"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n"
  for seed in 0..<8 {
    let rec = @codec.make_record(
      @header.Warc1_1,
      [
        ("WARC-Type", "response"),
        ("WARC-Record-ID", "<urn:uuid:bpv-sha999-\{seed}>"),
        ("WARC-Date", "2026-12-24T10:15:0\{seed % 10}Z"),
        ("WARC-Target-URI", "https://example.org/sha999/\{seed}"),
        ("Content-Type", "application/http; msgtype=response"),
        ("WARC-Payload-Digest", "sha999:deadbeef"),
        ("Content-Length", empty_chunked.length().to_string()),
      ],
      empty_chunked,
    )
    let rep = @validate.validate_archive([rec])
    assert_false(rep.is_valid())
    assert_eq(bpv_count(rep, "INVALID_HTTP_CHUNKED_BODY"), 1)
    let body = bpv_bytes(seed.to_uint64() + 151UL, 8)
    let (raw, _) = bpv_http_response(200, "text/plain", body, false)
    let rec_ok = @codec.make_record(
      @header.Warc1_1,
      [
        ("WARC-Type", "response"),
        ("WARC-Record-ID", "<urn:uuid:bpv-sha999-ok-\{seed}>"),
        ("WARC-Date", "2026-12-24T10:15:0\{seed % 10}Z"),
        ("WARC-Target-URI", "https://example.org/sha999/\{seed}"),
        ("Content-Type", "application/http; msgtype=response"),
        ("WARC-Payload-Digest", "sha999:deadbeef"),
        ("Content-Length", raw.length().to_string()),
      ],
      raw,
    )
    let rep_ok = @validate.validate_archive([rec_ok])
    assert_true(rep_ok.is_valid())
    assert_eq(bpv_count(rep_ok, "UNSUPPORTED_DIGEST_ALGORITHM"), 1)
  }
}

///|
test "bug VAL-17: malformed or conflicting multiple Content-Length headers flagged INVALID_HTTP_PAYLOAD" {
  for seed in 0..<10 {
    let n = 4 + seed % 8
    let body = bpv_bytes(seed.to_uint64() + 161UL, n)
    let raw_conflict = b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: " +
      @utf8.encode(n.to_string()) +
      b"\r\nContent-Length: " +
      @utf8.encode((n + 3).to_string()) +
      b"\r\n\r\n" +
      body
    let rec_conflict = @codec.make_record(
      @header.Warc1_1,
      [
        ("WARC-Type", "response"),
        ("WARC-Record-ID", "<urn:uuid:bpv-cl-conflict-\{seed}>"),
        ("WARC-Date", "2026-12-24T10:16:0\{seed % 10}Z"),
        ("WARC-Target-URI", "https://example.org/cl/\{seed}"),
        ("Content-Type", "application/http; msgtype=response"),
        ("WARC-Payload-Digest", bpv_sha256(body)),
        ("Content-Length", raw_conflict.length().to_string()),
      ],
      raw_conflict,
    )
    let rep_conflict = @validate.validate_archive([rec_conflict])
    assert_false(rep_conflict.is_valid())
    assert_eq(bpv_count(rep_conflict, "INVALID_HTTP_PAYLOAD"), 1)
    let raw_bad = b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: abc\r\n\r\n" +
      body
    let rec_bad = @codec.make_record(
      @header.Warc1_1,
      [
        ("WARC-Type", "response"),
        ("WARC-Record-ID", "<urn:uuid:bpv-cl-bad-\{seed}>"),
        ("WARC-Date", "2026-12-24T10:16:0\{seed % 10}Z"),
        ("WARC-Target-URI", "https://example.org/cl/\{seed}"),
        ("Content-Type", "application/http; msgtype=response"),
        ("WARC-Payload-Digest", bpv_sha256(body)),
        ("Content-Length", raw_bad.length().to_string()),
      ],
      raw_bad,
    )
    let rep_bad = @validate.validate_archive([rec_bad])
    assert_false(rep_bad.is_valid())
    assert_eq(bpv_count(rep_bad, "INVALID_HTTP_PAYLOAD"), 1)
    let raw_same = b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: " +
      @utf8.encode(n.to_string()) +
      b"\r\nContent-Length: " +
      @utf8.encode(n.to_string()) +
      b"\r\n\r\n" +
      body
    let rec_same = @codec.make_record(
      @header.Warc1_1,
      [
        ("WARC-Type", "response"),
        ("WARC-Record-ID", "<urn:uuid:bpv-cl-same-\{seed}>"),
        ("WARC-Date", "2026-12-24T10:16:0\{seed % 10}Z"),
        ("WARC-Target-URI", "https://example.org/cl/\{seed}"),
        ("Content-Type", "application/http; msgtype=response"),
        ("WARC-Payload-Digest", bpv_sha256(body)),
        ("Content-Length", raw_same.length().to_string()),
      ],
      raw_same,
    )
    let rep_same = @validate.validate_archive([rec_same])
    assert_true(rep_same.is_valid())
    assert_eq(bpv_count(rep_same, "INVALID_HTTP_PAYLOAD"), 0)
    let req_raw = b"POST /cl HTTP/1.1\r\nHost: example.org\r\nContent-Length: " +
      @utf8.encode(n.to_string()) +
      b"\r\nContent-Length: " +
      @utf8.encode((n + 1).to_string()) +
      b"\r\n\r\n" +
      body
    let rec_req = @codec.make_record(
      @header.Warc1_1,
      [
        ("WARC-Type", "request"),
        ("WARC-Record-ID", "<urn:uuid:bpv-cl-req-\{seed}>"),
        ("WARC-Date", "2026-12-24T10:16:0\{seed % 10}Z"),
        ("WARC-Target-URI", "https://example.org/cl/\{seed}"),
        ("Content-Type", "application/http; msgtype=request"),
        ("WARC-Payload-Digest", bpv_sha256(body)),
        ("Content-Length", req_raw.length().to_string()),
      ],
      req_raw,
    )
    let rep_req = @validate.validate_archive([rec_req])
    assert_false(rep_req.is_valid())
    assert_eq(bpv_count(rep_req, "INVALID_HTTP_PAYLOAD"), 1)
  }
}

///|
test "bug VAL-18: excess trailing bytes truncated by Content-Length while short bodies preserved" {
  for seed in 0..<12 {
    let n = 3 + seed % 10
    let extra = 1 + seed % 5
    let body = bpv_bytes(seed.to_uint64() + 171UL, n)
    let tail = bpv_bytes(seed.to_uint64() + 181UL, extra)
    let raw = b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: " +
      @utf8.encode(n.to_string()) +
      b"\r\n\r\n" +
      body +
      tail
    let make = fn(pd : String) {
      @codec.make_record(
        @header.Warc1_1,
        [
          ("WARC-Type", "response"),
          ("WARC-Record-ID", "<urn:uuid:bpv-cl-trunc-\{seed}>"),
          ("WARC-Date", "2026-12-24T10:17:0\{seed % 10}Z"),
          ("WARC-Target-URI", "https://example.org/cltrunc/\{seed}"),
          ("Content-Type", "application/http; msgtype=response"),
          ("WARC-Payload-Digest", pd),
          ("Content-Length", raw.length().to_string()),
        ],
        raw,
      )
    }
    let rep_ok = @validate.validate_archive([make(bpv_sha256(body))])
    assert_true(rep_ok.is_valid())
    assert_eq(rep_ok.warning_count, 0)
    let rep_raw = @validate.validate_archive([make(bpv_sha256(body + tail))])
    assert_false(rep_raw.is_valid())
    assert_eq(bpv_count(rep_raw, "PAYLOAD_DIGEST_MATCHES_RAW_BODY"), 1)
    let rep_compat = @validate.validate_archive_compat([
      make(bpv_sha256(body + tail)),
    ])
    assert_true(rep_compat.is_valid())
    assert_eq(bpv_count(rep_compat, "PAYLOAD_DIGEST_MATCHES_RAW_BODY"), 1)
    assert_eq(
      bpv_count_sev(
        rep_compat,
        "PAYLOAD_DIGEST_MATCHES_RAW_BODY",
        @validate.Warning,
      ),
      1,
    )
    let raw_short = b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: " +
      @utf8.encode((n + extra).to_string()) +
      b"\r\n\r\n" +
      body
    let rec_short = @codec.make_record(
      @header.Warc1_1,
      [
        ("WARC-Type", "response"),
        ("WARC-Record-ID", "<urn:uuid:bpv-cl-short-\{seed}>"),
        ("WARC-Date", "2026-12-24T10:17:0\{seed % 10}Z"),
        ("WARC-Target-URI", "https://example.org/clshort/\{seed}"),
        ("Content-Type", "application/http; msgtype=response"),
        ("WARC-Payload-Digest", bpv_sha256(body)),
        ("Content-Length", raw_short.length().to_string()),
      ],
      raw_short,
    )
    let rep_short = @validate.validate_archive([rec_short])
    assert_true(rep_short.is_valid())
    assert_eq(rep_short.warning_count, 0)
    let req_raw = b"POST /cltrunc HTTP/1.1\r\nHost: example.org\r\nContent-Length: " +
      @utf8.encode(n.to_string()) +
      b"\r\n\r\n" +
      body +
      tail
    let rec_req = @codec.make_record(
      @header.Warc1_1,
      [
        ("WARC-Type", "request"),
        ("WARC-Record-ID", "<urn:uuid:bpv-cl-reqtrunc-\{seed}>"),
        ("WARC-Date", "2026-12-24T10:17:0\{seed % 10}Z"),
        ("WARC-Target-URI", "https://example.org/cltrunc/\{seed}"),
        ("Content-Type", "application/http; msgtype=request"),
        ("WARC-Payload-Digest", bpv_sha256(body)),
        ("Content-Length", req_raw.length().to_string()),
      ],
      req_raw,
    )
    let rep_req = @validate.validate_archive([rec_req])
    assert_true(rep_req.is_valid())
    assert_eq(rep_req.warning_count, 0)
  }
}

///|
test "bug VAL-19: RFC 3986 URI equivalence for revisit resolution" {
  for seed in 0..<10 {
    let payload = bpv_bytes(seed.to_uint64() + 191UL, 10 + seed % 12)
    let path = bpv_ascii(seed.to_uint64() + 7UL, 6)
    let orig_uri = "https://Example.ORG:443/docs/./sub/../\{path}?k=~1"
    let equiv_uri = "HTTPS://example.org/docs/\{path}?k=%7e1"
    let diff_uri = "http://example.org/docs/\{path}?k=~1"
    let date = "2026-12-24T10:18:0\{seed % 10}Z"
    let orig = bpv_resource(
      "<urn:uuid:bpv-rfc-orig-\{seed}>",
      orig_uri,
      date,
      payload,
    )
    let rev_ok = bpv_revisit(
      "<urn:uuid:bpv-rfc-ok-\{seed}>",
      equiv_uri,
      date,
      bpv_sha256(payload),
    )
    let res_ok = @validate.resolve_revisits([orig, rev_ok])
    assert_eq(res_ok[0].match_kind, @validate.ByUriAndDigest)
    let rep_ok = @validate.validate_archive([orig, rev_ok])
    assert_true(rep_ok.is_valid())
    assert_eq(bpv_count(rep_ok, "UNRESOLVED_REVISIT"), 0)
    let rev_diff = bpv_revisit(
      "<urn:uuid:bpv-rfc-diff-\{seed}>",
      diff_uri,
      date,
      bpv_sha256(payload),
    )
    let res_diff = @validate.resolve_revisits([orig, rev_diff])
    assert_eq(res_diff[0].match_kind, @validate.Unresolved)
  }
}

///|
test "bug VAL-20: orphan continuation chains audited for all §9 diagnostics" {
  for seed in 0..<8 {
    let p1 = bpv_bytes(seed.to_uint64() + 201UL, 6)
    let p2 = bpv_bytes(seed.to_uint64() + 211UL, 6)
    let uri = "https://example.org/orphan/\{seed}"
    let date = "2026-12-24T10:19:0\{seed % 10}Z"
    let oid = "<urn:uuid:bpv-orph-orig-\{seed}>"
    let s2 = @codec.make_record(
      @header.Warc1_1,
      [
        ("WARC-Type", "continuation"),
        ("WARC-Record-ID", "<urn:uuid:bpv-orph-s2-\{seed}>"),
        ("WARC-Date", date),
        ("WARC-Target-URI", uri),
        ("WARC-Segment-Origin-ID", oid),
        ("WARC-Segment-Number", "2"),
        ("Content-Length", p1.length().to_string()),
      ],
      p1,
    )
    let s3 = @codec.make_record(
      @header.Warc1_1,
      [
        ("WARC-Type", "continuation"),
        ("WARC-Record-ID", "<urn:uuid:bpv-orph-s3-\{seed}>"),
        ("WARC-Date", date),
        ("WARC-Target-URI", uri),
        ("WARC-Segment-Origin-ID", oid),
        ("WARC-Segment-Number", "3"),
        ("WARC-Segment-Total-Length", (p1.length() + p2.length()).to_string()),
        ("Content-Length", p2.length().to_string()),
      ],
      p2,
    )
    let rep = @validate.validate_archive([s2, s3])
    assert_false(rep.is_valid())
    assert_eq(bpv_count(rep, "INCOMPLETE_SEGMENTED_RECORD"), 1)
    assert_eq(bpv_count(rep, "UNRESOLVED_SEGMENT_ORIGIN_ID"), 2)
    let bad_s2 = @codec.make_record(
      @header.Warc1_1,
      [
        ("WARC-Type", "continuation"),
        ("WARC-Record-ID", "<urn:uuid:bpv-orph-bad-s2-\{seed}>"),
        ("WARC-Date", date),
        ("WARC-Target-URI", uri),
        ("WARC-Segment-Origin-ID", oid),
        ("WARC-Segment-Number", "2"),
        ("WARC-Segment-Total-Length", "100"),
        ("WARC-Truncated", "length"),
        ("Content-Length", p1.length().to_string()),
      ],
      p1,
    )
    let bad_s2_dup = @codec.make_record(
      @header.Warc1_1,
      [
        ("WARC-Type", "continuation"),
        ("WARC-Record-ID", "<urn:uuid:bpv-orph-bad-s2-dup-\{seed}>"),
        ("WARC-Date", date),
        ("WARC-Target-URI", "https://evil.example/hijack/\{seed}"),
        ("WARC-Segment-Origin-ID", oid),
        ("WARC-Segment-Number", "2"),
        ("WARC-Segment-Total-Length", "10"),
        ("Content-Length", p2.length().to_string()),
      ],
      p2,
    )
    let rep_bad = @validate.validate_archive([bad_s2, bad_s2_dup])
    assert_false(rep_bad.is_valid())
    assert_eq(bpv_count(rep_bad, "INCOMPLETE_SEGMENTED_RECORD"), 1)
    assert_true(bpv_count(rep_bad, "OUT_OF_ORDER_SEGMENT") >= 1)
    assert_eq(bpv_count(rep_bad, "INVALID_SEGMENT_TOTAL_LENGTH"), 1)
    assert_eq(bpv_count(rep_bad, "INVALID_SEGMENT_TRUNCATION"), 1)
    assert_eq(bpv_count(rep_bad, "SEGMENT_TARGET_URI_MISMATCH"), 1)
    assert_eq(bpv_count(rep_bad, "SEGMENT_TOTAL_LENGTH_MISMATCH"), 1)
    let ooo_s3 = @codec.make_record(
      @header.Warc1_1,
      [
        ("WARC-Type", "continuation"),
        ("WARC-Record-ID", "<urn:uuid:bpv-orph-ooo-3-\{seed}>"),
        ("WARC-Date", date),
        ("WARC-Target-URI", uri),
        ("WARC-Segment-Origin-ID", oid),
        ("WARC-Segment-Number", "3"),
        ("Content-Length", p1.length().to_string()),
      ],
      p1,
    )
    let ooo_s2 = @codec.make_record(
      @header.Warc1_1,
      [
        ("WARC-Type", "continuation"),
        ("WARC-Record-ID", "<urn:uuid:bpv-orph-ooo-2-\{seed}>"),
        ("WARC-Date", date),
        ("WARC-Target-URI", uri),
        ("WARC-Segment-Origin-ID", oid),
        ("WARC-Segment-Number", "2"),
        ("WARC-Segment-Total-Length", "20"),
        ("Content-Length", p2.length().to_string()),
      ],
      p2,
    )
    let rep_ooo = @validate.validate_archive([ooo_s3, ooo_s2])
    assert_false(rep_ooo.is_valid())
    assert_eq(bpv_count(rep_ooo, "INCOMPLETE_SEGMENTED_RECORD"), 1)
    assert_true(bpv_count(rep_ooo, "OUT_OF_ORDER_SEGMENT") >= 1)
  }
}

///|
test "bug VAL-21: circular and non-payload revisit chains rejected" {
  for seed in 0..<8 {
    let payload = bpv_bytes(seed.to_uint64() + 221UL, 10 + seed % 10)
    let uri = "https://example.org/chain/\{seed}"
    let date = "2026-12-24T10:20:0\{seed % 10}Z"
    let ids = [
      "<urn:uuid:bpv-cyc3-a-\{seed}>",
      "<urn:uuid:bpv-cyc3-b-\{seed}>",
      "<urn:uuid:bpv-cyc3-c-\{seed}>",
    ]
    let cyc : Array[@codec.WarcRecord] = []
    for i in 0..<3 {
      cyc.push(
        bpv_revisit(
          ids[i],
          uri,
          date,
          bpv_sha256(payload),
          refers_to=ids[(i + 1) % 3],
        ),
      )
    }
    let rep_cyc = @validate.validate_archive(cyc)
    assert_false(rep_cyc.is_valid())
    assert_eq(bpv_count(rep_cyc, "INVALID_REFERS_TO"), 3)
    let res_cyc = @validate.resolve_revisits(cyc)
    assert_eq(res_cyc.length(), 3)
    for r in res_cyc {
      assert_eq(r.match_kind, @validate.Unresolved)
    }
    let wi = @codec.build_warcinfo(
      record_id="<urn:uuid:bpv-c-wi-\{seed}>",
      date~,
      b"software: test\r\n",
    )
    let req = @codec.build_request(
      record_id="<urn:uuid:bpv-c-req-\{seed}>",
      date~,
      target_uri=uri,
      b"GET / HTTP/1.1\r\nHost: example.org\r\n\r\n",
    )
    let meta = @codec.make_record(
      @header.Warc1_1,
      [
        ("WARC-Type", "metadata"),
        ("WARC-Record-ID", "<urn:uuid:bpv-c-meta-\{seed}>"),
        ("WARC-Date", date),
        ("Content-Length", "3"),
      ],
      b"a:1",
    )
    let s1 = @codec.make_record(
      @header.Warc1_1,
      [
        ("WARC-Type", "resource"),
        ("WARC-Record-ID", "<urn:uuid:bpv-c-s1-\{seed}>"),
        ("WARC-Date", date),
        ("WARC-Target-URI", uri),
        ("WARC-Segment-Number", "1"),
        ("Content-Length", "3"),
      ],
      b"abc",
    )
    let cont = @codec.make_record(
      @header.Warc1_1,
      [
        ("WARC-Type", "continuation"),
        ("WARC-Record-ID", "<urn:uuid:bpv-c-cont-\{seed}>"),
        ("WARC-Date", date),
        ("WARC-Target-URI", uri),
        ("WARC-Segment-Origin-ID", "<urn:uuid:bpv-c-s1-\{seed}>"),
        ("WARC-Segment-Number", "2"),
        ("WARC-Segment-Total-Length", "6"),
        ("Content-Length", "3"),
      ],
      b"def",
    )
    let targets : Array[(String, Array[@codec.WarcRecord])] = [
      ("<urn:uuid:bpv-c-wi-\{seed}>", [wi]),
      ("<urn:uuid:bpv-c-req-\{seed}>", [req]),
      ("<urn:uuid:bpv-c-meta-\{seed}>", [meta]),
      ("<urn:uuid:bpv-c-cont-\{seed}>", [s1, cont]),
    ]
    for i in 0..<targets.length() {
      let (tid, base) = targets[i]
      let rev = bpv_revisit(
        "<urn:uuid:bpv-c-rev-\{seed}-\{i}>",
        uri,
        date,
        bpv_sha256(payload),
        refers_to=tid,
      )
      let all : Array[@codec.WarcRecord] = []
      for r in base {
        all.push(r)
      }
      all.push(rev)
      let rep = @validate.validate_archive(all)
      assert_false(rep.is_valid())
      assert_eq(bpv_count(rep, "INVALID_REFERS_TO"), 1)
      let res = @validate.resolve_revisits(all)
      assert_eq(res[0].match_kind, @validate.Unresolved)
    }
    let orig = bpv_resource("<urn:uuid:bpv-c-orig-\{seed}>", uri, date, payload)
    let bad = bpv_revisit(
      "<urn:uuid:bpv-c-bad-\{seed}>",
      uri,
      date,
      bpv_sha256(b"conflict"),
      refers_to="<urn:uuid:bpv-c-orig-\{seed}>",
    )
    let rep_bad = @validate.validate_archive([orig, bad])
    assert_false(rep_bad.is_valid())
    assert_eq(bpv_count(rep_bad, "PAYLOAD_DIGEST_MISMATCH"), 1)
    let res_bad = @validate.resolve_revisits([orig, bad])
    assert_eq(res_bad[0].match_kind, @validate.Unresolved)
  }
}

///|
test "bug VAL-22: revisit digest verified directly against payload-bearing target omitting WARC-Payload-Digest" {
  for seed in 0..<10 {
    let body = bpv_bytes(seed.to_uint64() + 231UL, 8 + seed % 12)
    let uri = "https://example.org/nodig/\{seed}"
    let date = "2026-12-24T10:21:0\{seed % 10}Z"
    let raw = b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: " +
      @utf8.encode(body.length().to_string()) +
      b"\r\n\r\n" +
      body
    let orig = @codec.make_record(
      @header.Warc1_1,
      [
        ("WARC-Type", "response"),
        ("WARC-Record-ID", "<urn:uuid:bpv-nodig-resp-\{seed}>"),
        ("WARC-Date", date),
        ("WARC-Target-URI", uri),
        ("Content-Type", "application/http; msgtype=response"),
        ("Content-Length", raw.length().to_string()),
      ],
      raw,
    )
    let good = bpv_revisit(
      "<urn:uuid:bpv-nodig-good-\{seed}>",
      uri,
      date,
      bpv_sha256(body),
      refers_to="<urn:uuid:bpv-nodig-resp-\{seed}>",
    )
    let rep_good = @validate.validate_archive([orig, good])
    assert_true(rep_good.is_valid())
    assert_eq(rep_good.error_count, 0)
    let res_good = @validate.resolve_revisits([orig, good])
    assert_eq(res_good[0].match_kind, @validate.ByRecordId)
    assert_eq(res_good[0].target_index, Some(0))
    let bad = bpv_revisit(
      "<urn:uuid:bpv-nodig-bad-\{seed}>",
      uri,
      date,
      bpv_sha256(b"wrong-body"),
      refers_to="<urn:uuid:bpv-nodig-resp-\{seed}>",
    )
    let rep_bad = @validate.validate_archive([orig, bad])
    assert_false(rep_bad.is_valid())
    assert_eq(bpv_count(rep_bad, "PAYLOAD_DIGEST_MISMATCH"), 1)
    let res_bad = @validate.resolve_revisits([orig, bad])
    assert_eq(res_bad[0].match_kind, @validate.Unresolved)
    let res_orig = @codec.build_resource(
      record_id="<urn:uuid:bpv-nodig-res-\{seed}>",
      date~,
      target_uri=uri,
      content_type="application/octet-stream",
      body,
    )
    let rev_res = bpv_revisit(
      "<urn:uuid:bpv-nodig-resrev-\{seed}>",
      uri,
      date,
      bpv_sha256(body),
      refers_to="<urn:uuid:bpv-nodig-res-\{seed}>",
    )
    let rep_res = @validate.validate_archive([res_orig, rev_res])
    assert_true(rep_res.is_valid())
    let res_res = @validate.resolve_revisits([res_orig, rev_res])
    assert_eq(res_res[0].match_kind, @validate.ByRecordId)
    let trunc_orig = @codec.make_record(
      @header.Warc1_1,
      [
        ("WARC-Type", "response"),
        ("WARC-Record-ID", "<urn:uuid:bpv-nodig-trunc-\{seed}>"),
        ("WARC-Date", date),
        ("WARC-Target-URI", uri),
        ("WARC-Truncated", "length"),
        ("Content-Type", "application/http; msgtype=response"),
        ("Content-Length", raw.length().to_string()),
      ],
      raw,
    )
    let rev_trunc = bpv_revisit(
      "<urn:uuid:bpv-nodig-trunc-rev-\{seed}>",
      uri,
      date,
      bpv_sha256(b"FullUntruncatedBody"),
      refers_to="<urn:uuid:bpv-nodig-trunc-\{seed}>",
    )
    let rep_trunc = @validate.validate_archive([trunc_orig, rev_trunc])
    assert_eq(bpv_count(rep_trunc, "PAYLOAD_DIGEST_MISMATCH"), 0)
    assert_eq(rep_trunc.error_count, 0)
  }
}

///|
test "bug VAL-23: empty chunked WARC-Payload-Digest tolerance restricted to bodiless statuses or concurrent HEAD/CONNECT 2xx" {
  let empty_chunked = b"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n"
  for seed in 0..<8 {
    let uri = "https://example.org/empty/\{seed}"
    let date = "2026-12-24T10:22:0\{seed % 10}Z"
    let make_resp = fn(id : String, raw : Bytes, pd : String) {
      @codec.make_record(
        @header.Warc1_1,
        [
          ("WARC-Type", "response"),
          ("WARC-Record-ID", id),
          ("WARC-Date", date),
          ("WARC-Target-URI", uri),
          ("Content-Type", "application/http; msgtype=response"),
          ("WARC-Payload-Digest", pd),
          ("Content-Length", raw.length().to_string()),
        ],
        raw,
      )
    }
    let standalone = make_resp(
      "<urn:uuid:bpv-empty-standalone-\{seed}>",
      empty_chunked,
      bpv_sha256(b""),
    )
    let rep_standalone = @validate.validate_archive([standalone])
    assert_true(rep_standalone.is_valid())
    assert_eq(bpv_count(rep_standalone, "INVALID_HTTP_CHUNKED_BODY"), 1)
    assert_eq(
      bpv_count_sev(
        rep_standalone,
        "INVALID_HTTP_CHUNKED_BODY",
        @validate.Warning,
      ),
      1,
    )
    let mismatch = make_resp(
      "<urn:uuid:bpv-empty-mismatch-\{seed}>",
      empty_chunked,
      bpv_sha256(b"non-empty"),
    )
    let rep_mismatch = @validate.validate_archive([mismatch])
    assert_false(rep_mismatch.is_valid())
    assert_eq(bpv_count(rep_mismatch, "INVALID_HTTP_CHUNKED_BODY"), 1)
    let statuses = [100, 204, 304]
    for st in statuses {
      let raw = @utf8.encode(
        "HTTP/1.1 " +
        st.to_string() +
        " Status\r\nTransfer-Encoding: chunked\r\n\r\n",
      )
      let rec = make_resp(
        "<urn:uuid:bpv-empty-\{st}-\{seed}>",
        raw,
        bpv_sha256(b""),
      )
      let rep = @validate.validate_archive([rec])
      assert_true(rep.is_valid())
      assert_eq(rep.warning_count, 0)
    }
    let get_raw = b"GET /empty HTTP/1.1\r\nHost: example.org\r\n\r\n"
    let resp_id = "<urn:uuid:bpv-empty-get-resp-\{seed}>"
    let get_req = @codec.make_record(
      @header.Warc1_1,
      [
        ("WARC-Type", "request"),
        ("WARC-Record-ID", "<urn:uuid:bpv-empty-get-req-\{seed}>"),
        ("WARC-Date", date),
        ("WARC-Target-URI", uri),
        ("Content-Type", "application/http; msgtype=request"),
        ("WARC-Concurrent-To", resp_id),
        ("Content-Length", get_raw.length().to_string()),
      ],
      get_raw,
    )
    let get_resp = make_resp(resp_id, empty_chunked, bpv_sha256(b""))
    let rep_get = @validate.validate_archive([get_req, get_resp])
    assert_false(rep_get.is_valid())
    assert_eq(bpv_count(rep_get, "INVALID_HTTP_CHUNKED_BODY"), 1)
  }
}

///|
test "bug VAL-24: resolve_revisits multi-hop chains, cycle detection, and invalid explicit targets" {
  for seed in 0..<8 {
    let payload = bpv_bytes(seed.to_uint64() + 241UL, 10 + seed % 10)
    let uri = "https://example.org/hop/\{seed}"
    let date = "2026-12-24T10:23:0\{seed % 10}Z"
    let orig_id = "<urn:uuid:bpv-hop-orig-\{seed}>"
    let mid_id = "<urn:uuid:bpv-hop-mid-\{seed}>"
    let leaf_id = "<urn:uuid:bpv-hop-leaf-\{seed}>"
    let orig = bpv_resource(orig_id, uri, date, payload)
    let mid = bpv_revisit(
      mid_id,
      uri,
      date,
      bpv_sha256(payload),
      refers_to=orig_id,
    )
    let leaf = bpv_revisit(
      leaf_id,
      uri,
      date,
      bpv_sha256(payload),
      refers_to=mid_id,
    )
    let rep = @validate.validate_archive([orig, mid, leaf])
    assert_true(rep.is_valid())
    let res = @validate.resolve_revisits([orig, mid, leaf])
    assert_eq(res.length(), 2)
    assert_eq(res[0].match_kind, @validate.ByRecordId)
    assert_eq(res[0].target_record_id, Some(orig_id))
    assert_eq(res[1].match_kind, @validate.ByRecordId)
    assert_eq(res[1].target_record_id, Some(orig_id))
    let cyc_a = bpv_revisit(
      "<urn:uuid:bpv-hop-ca-\{seed}>",
      uri,
      date,
      bpv_sha256(payload),
      refers_to="<urn:uuid:bpv-hop-cb-\{seed}>",
    )
    let cyc_b = bpv_revisit(
      "<urn:uuid:bpv-hop-cb-\{seed}>",
      uri,
      date,
      bpv_sha256(payload),
      refers_to="<urn:uuid:bpv-hop-ca-\{seed}>",
    )
    let res_cyc = @validate.resolve_revisits([cyc_a, cyc_b])
    assert_eq(res_cyc[0].match_kind, @validate.Unresolved)
    assert_eq(res_cyc[1].match_kind, @validate.Unresolved)
    let wi = @codec.build_warcinfo(
      record_id="<urn:uuid:bpv-hop-wi-\{seed}>",
      date~,
      b"software: test\r\n",
    )
    let bad_explicit = bpv_revisit(
      "<urn:uuid:bpv-hop-badexp-\{seed}>",
      uri,
      date,
      bpv_sha256(payload),
      refers_to="<urn:uuid:bpv-hop-wi-\{seed}>",
    )
    let res_bad = @validate.resolve_revisits([orig, wi, bad_explicit])
    assert_eq(res_bad[0].match_kind, @validate.Unresolved)
    let rep_bad = @validate.validate_archive([orig, wi, bad_explicit])
    assert_false(rep_bad.is_valid())
    assert_eq(bpv_count(rep_bad, "INVALID_REFERS_TO"), 1)
    let missing_explicit = bpv_revisit(
      "<urn:uuid:bpv-hop-missing-\{seed}>",
      uri,
      date,
      bpv_sha256(payload),
      refers_to="<urn:uuid:bpv-hop-absent-\{seed}>",
    )
    let res_missing = @validate.resolve_revisits([orig, missing_explicit])
    assert_eq(res_missing[0].match_kind, @validate.ByUriAndDigest)
    let bad_mid = bpv_revisit(
      "<urn:uuid:bpv-hop-badmid-\{seed}>",
      uri,
      date,
      bpv_sha256(b"wrong"),
      refers_to=orig_id,
    )
    let bad_leaf = bpv_revisit(
      "<urn:uuid:bpv-hop-badleaf-\{seed}>",
      uri,
      date,
      bpv_sha256(payload),
      refers_to="<urn:uuid:bpv-hop-badmid-\{seed}>",
    )
    let res_bad_chain = @validate.resolve_revisits([orig, bad_mid, bad_leaf])
    assert_eq(res_bad_chain[0].match_kind, @validate.Unresolved)
    assert_eq(res_bad_chain[1].match_kind, @validate.Unresolved)
  }
}

///|
test "bug VAL-25: duplicate WARC-Record-ID summarized once per duplicated ID" {
  for seed in 0..<8 {
    let n = 2 + seed % 3
    let dup_id = "<urn:uuid:bpv-dup-id-\{seed}>"
    let records : Array[@codec.WarcRecord] = []
    for i in 0..<n {
      let payload = bpv_bytes(seed.to_uint64() + 251UL + i.to_uint64(), 4)
      records.push(
        bpv_resource(
          dup_id,
          "https://example.org/dup/\{seed}/\{i}",
          "2026-12-24T10:24:0\{i}Z",
          payload,
        ),
      )
    }
    let rep = @validate.validate_archive(records)
    assert_false(rep.is_valid())
    assert_eq(bpv_count(rep, "DUPLICATE_RECORD_ID"), 1)
    let mut msg = ""
    for d in rep.diagnostics {
      if d.code == "DUPLICATE_RECORD_ID" {
        msg = d.message
      }
    }
    assert_true(msg.contains("appears \{n.to_string()} times"))
    assert_true(msg.contains("#0"))
    let wget1 = @codec.build_resource(
      record_id="<urn:uuid:bpv-wget-\{seed}>",
      date="2026-12-24T10:24:00Z",
      target_uri="metadata://gnu.org/software/wget/warc/MANIFEST.txt",
      content_type="text/plain",
      b"manifest",
    )
    let wget2 = @codec.build_resource(
      record_id="<urn:uuid:bpv-wget-\{seed}>",
      date="2026-12-24T10:24:00Z",
      target_uri="metadata://gnu.org/software/wget/warc/wget_arguments.txt",
      content_type="text/plain",
      b"args",
    )
    let strict_w = @validate.validate_archive([wget1, wget2])
    assert_false(strict_w.is_valid())
    assert_eq(bpv_count(strict_w, "DUPLICATE_RECORD_ID"), 1)
    let compat_w = @validate.validate_archive_compat([wget1, wget2])
    assert_true(compat_w.is_valid())
    assert_eq(bpv_count(compat_w, "DUPLICATE_RECORD_ID"), 1)
    assert_eq(
      bpv_count_sev(compat_w, "DUPLICATE_RECORD_ID", @validate.Warning),
      1,
    )
    let wi1 = @codec.build_warcinfo(
      record_id="<urn:uuid:bpv-wi-dup-\{seed}>",
      date="2026-12-24T10:24:00Z",
      b"software: test\r\n",
    )
    let wi2 = @codec.build_warcinfo(
      record_id="<urn:uuid:bpv-wi-dup-\{seed}>",
      date="2026-12-24T10:24:00Z",
      b"software: test\r\n",
    )
    let strict_i = @validate.validate_archive([wi1, wi2])
    assert_false(strict_i.is_valid())
    let compat_i = @validate.validate_archive_compat([wi1, wi2])
    assert_true(compat_i.is_valid())
    assert_eq(bpv_count(compat_i, "DUPLICATE_RECORD_ID"), 1)
    let wi3 = @codec.build_warcinfo(
      record_id="<urn:uuid:bpv-wi-dup-\{seed}>",
      date="2026-12-24T10:24:00Z",
      b"software: different\r\n",
    )
    let compat_diff = @validate.validate_archive_compat([wi1, wi3])
    assert_false(compat_diff.is_valid())
    assert_eq(bpv_count(compat_diff, "DUPLICATE_RECORD_ID"), 1)
  }
}

///|
test "bug VAL-26: HTTP request and non-HTTP response payload classification" {
  for seed in 0..<10 {
    let body = bpv_bytes(seed.to_uint64() + 261UL, 6 + seed % 10)
    let uri = "https://example.org/classify/\{seed}"
    let date = "2026-12-24T10:25:0\{seed % 10}Z"
    let req_raw = b"POST /submit HTTP/1.1\r\nHost: example.org\r\nContent-Length: " +
      @utf8.encode(body.length().to_string()) +
      b"\r\n\r\n" +
      body
    let req_ok = @codec.make_record(
      @header.Warc1_1,
      [
        ("WARC-Type", "request"),
        ("WARC-Record-ID", "<urn:uuid:bpv-req-ok-\{seed}>"),
        ("WARC-Date", date),
        ("WARC-Target-URI", uri),
        ("Content-Type", "application/http; msgtype=request"),
        ("WARC-Payload-Digest", bpv_sha256(body)),
        ("Content-Length", req_raw.length().to_string()),
      ],
      req_raw,
    )
    let rep_ok = @validate.validate_archive([req_ok])
    assert_true(rep_ok.is_valid())
    assert_eq(rep_ok.warning_count, 0)
    let req_raw_pd = @codec.make_record(
      req_ok.header.version,
      req_ok.header.fields.map(fn(p) {
        if p.0 == "WARC-Payload-Digest" {
          ("WARC-Payload-Digest", bpv_sha256(req_raw))
        } else {
          p
        }
      }),
      req_raw,
    )
    let rep_raw = @validate.validate_archive([req_raw_pd])
    assert_false(rep_raw.is_valid())
    assert_eq(bpv_count(rep_raw, "PAYLOAD_DIGEST_MISMATCH"), 1)
    let chunked_raw = b"POST /submit HTTP/1.1\r\nHost: example.org\r\nTransfer-Encoding: chunked\r\n\r\n" +
      bpv_chunked([body])
    let req_chunk_ok = @codec.make_record(
      @header.Warc1_1,
      [
        ("WARC-Type", "request"),
        ("WARC-Record-ID", "<urn:uuid:bpv-req-chunk-ok-\{seed}>"),
        ("WARC-Date", date),
        ("WARC-Target-URI", uri),
        ("Content-Type", "application/http; msgtype=request"),
        ("WARC-Payload-Digest", bpv_sha256(body)),
        ("Content-Length", chunked_raw.length().to_string()),
      ],
      chunked_raw,
    )
    let rep_chunk_ok = @validate.validate_archive([req_chunk_ok])
    assert_true(rep_chunk_ok.is_valid())
    let req_chunk_raw = @codec.make_record(
      req_chunk_ok.header.version,
      req_chunk_ok.header.fields.map(fn(p) {
        if p.0 == "WARC-Payload-Digest" {
          ("WARC-Payload-Digest", bpv_sha256(bpv_chunked([body])))
        } else {
          p
        }
      }),
      chunked_raw,
    )
    let rep_chunk_raw = @validate.validate_archive([req_chunk_raw])
    assert_false(rep_chunk_raw.is_valid())
    assert_eq(bpv_count(rep_chunk_raw, "PAYLOAD_DIGEST_MATCHES_RAW_CHUNKED"), 1)
    let rep_chunk_compat = @validate.validate_archive_compat([req_chunk_raw])
    assert_true(rep_chunk_compat.is_valid())
    assert_eq(
      bpv_count_sev(
        rep_chunk_compat,
        "PAYLOAD_DIGEST_MATCHES_RAW_CHUNKED",
        @validate.Warning,
      ),
      1,
    )
    let dns_payload = bpv_bytes(seed.to_uint64() + 271UL, 12)
    let dns_ok = @codec.make_record(
      @header.Warc1_1,
      [
        ("WARC-Type", "response"),
        ("WARC-Record-ID", "<urn:uuid:bpv-dns-ok-\{seed}>"),
        ("WARC-Date", date),
        ("WARC-Target-URI", uri),
        ("Content-Type", "text/dns"),
        ("WARC-Payload-Digest", bpv_sha256(dns_payload)),
        ("Content-Length", dns_payload.length().to_string()),
      ],
      dns_payload,
    )
    let rep_dns = @validate.validate_archive([dns_ok])
    assert_true(rep_dns.is_valid())
    assert_eq(bpv_count(rep_dns, "INVALID_HTTP_PAYLOAD"), 0)
    let dns_bad = @codec.make_record(
      dns_ok.header.version,
      dns_ok.header.fields.map(fn(p) {
        if p.0 == "WARC-Payload-Digest" {
          ("WARC-Payload-Digest", bpv_sha256(b"wrong"))
        } else {
          p
        }
      }),
      dns_payload,
    )
    let rep_dns_bad = @validate.validate_archive([dns_bad])
    assert_false(rep_dns_bad.is_valid())
    assert_eq(bpv_count(rep_dns_bad, "PAYLOAD_DIGEST_MISMATCH"), 1)
  }
}

///|
test "bug VAL-27: truncated and continuation payload digest handling" {
  for seed in 0..<10 {
    let full = bpv_bytes(seed.to_uint64() + 281UL, 20 + seed % 12)
    let partial = full[0:full.length() / 2].to_owned()
    let uri = "https://example.org/trunc/\{seed}"
    let date = "2026-12-24T10:26:0\{seed % 10}Z"
    let raw_partial = b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: " +
      @utf8.encode(full.length().to_string()) +
      b"\r\n\r\n" +
      partial
    let trunc_ok = @codec.make_record(
      @header.Warc1_1,
      [
        ("WARC-Type", "response"),
        ("WARC-Record-ID", "<urn:uuid:bpv-trunc-ok-\{seed}>"),
        ("WARC-Date", date),
        ("WARC-Target-URI", uri),
        ("WARC-Truncated", "length"),
        ("Content-Type", "application/http; msgtype=response"),
        ("WARC-Payload-Digest", bpv_sha256(full)),
        ("Content-Length", raw_partial.length().to_string()),
      ],
      raw_partial,
    )
    let rep_trunc = @validate.validate_archive([trunc_ok])
    assert_true(rep_trunc.is_valid())
    assert_eq(rep_trunc.warning_count, 0)
    let trunc_bad = @codec.make_record(
      trunc_ok.header.version,
      trunc_ok.header.fields.map(fn(p) {
        if p.0 == "WARC-Payload-Digest" {
          ("WARC-Payload-Digest", "sha256:!!!")
        } else {
          p
        }
      }),
      raw_partial,
    )
    let rep_trunc_bad = @validate.validate_archive([trunc_bad])
    assert_false(rep_trunc_bad.is_valid())
    assert_eq(bpv_count(rep_trunc_bad, "INVALID_PAYLOAD_DIGEST"), 1)
    let chain = bpv_seg_chain(
      "<urn:uuid:bpv-cont-orig-\{seed}>",
      uri,
      date,
      full,
      2,
    )
    let rep_chain = @validate.validate_archive(chain)
    assert_true(rep_chain.is_valid())
    assert_eq(rep_chain.warning_count, 0)
    let tampered = @codec.make_record(
      chain[0].header.version,
      chain[0].header.fields.map(fn(p) {
        if p.0 == "WARC-Payload-Digest" {
          ("WARC-Payload-Digest", bpv_sha256(b"tampered"))
        } else {
          p
        }
      }),
      chain[0].payload,
    )
    let rep_tampered = @validate.validate_archive([tampered, chain[1]])
    assert_false(rep_tampered.is_valid())
    assert_eq(bpv_count(rep_tampered, "PAYLOAD_DIGEST_MISMATCH"), 1)
  }
}

///|
test "bug VAL-28: 1xx interim response skipping and bodiless status tolerance" {
  for seed in 0..<10 {
    let body = bpv_bytes(seed.to_uint64() + 291UL, 5 + seed % 10)
    let uri = "https://example.org/interim/\{seed}"
    let date = "2026-12-24T10:27:0\{seed % 10}Z"
    let raw = b"HTTP/1.1 100 Continue\r\n\r\nHTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: " +
      @utf8.encode(body.length().to_string()) +
      b"\r\n\r\n" +
      body
    let rec_ok = @codec.make_record(
      @header.Warc1_1,
      [
        ("WARC-Type", "response"),
        ("WARC-Record-ID", "<urn:uuid:bpv-1xx-ok-\{seed}>"),
        ("WARC-Date", date),
        ("WARC-Target-URI", uri),
        ("Content-Type", "application/http; msgtype=response"),
        ("WARC-Payload-Digest", bpv_sha256(body)),
        ("Content-Length", raw.length().to_string()),
      ],
      raw,
    )
    let rep_ok = @validate.validate_archive([rec_ok])
    assert_true(rep_ok.is_valid())
    assert_eq(rep_ok.warning_count, 0)
    let rec_bad = @codec.make_record(
      rec_ok.header.version,
      rec_ok.header.fields.map(fn(p) {
        if p.0 == "WARC-Payload-Digest" {
          ("WARC-Payload-Digest", bpv_sha256(b"wrong"))
        } else {
          p
        }
      }),
      raw,
    )
    let rep_bad = @validate.validate_archive([rec_bad])
    assert_false(rep_bad.is_valid())
    assert_eq(bpv_count(rep_bad, "PAYLOAD_DIGEST_MISMATCH"), 1)
    let statuses = [204, 304]
    for st in statuses {
      let smuggled = @utf8.encode(
        "HTTP/1.1 " +
        st.to_string() +
        " Status\r\nContent-Length: 0\r\n\r\nSMUGGLED",
      )
      let rec = @codec.make_record(
        @header.Warc1_1,
        [
          ("WARC-Type", "response"),
          ("WARC-Record-ID", "<urn:uuid:bpv-bodiless-\{st}-\{seed}>"),
          ("WARC-Date", date),
          ("WARC-Target-URI", uri),
          ("Content-Type", "application/http; msgtype=response"),
          ("WARC-Payload-Digest", bpv_sha256(b"")),
          ("Content-Length", smuggled.length().to_string()),
        ],
        smuggled,
      )
      let rep = @validate.validate_archive([rec])
      assert_true(rep.is_valid())
      assert_eq(rep.warning_count, 0)
      let rec_smuggle = @codec.make_record(
        rec.header.version,
        rec.header.fields.map(fn(p) {
          if p.0 == "WARC-Payload-Digest" {
            ("WARC-Payload-Digest", bpv_sha256(b"SMUGGLED"))
          } else {
            p
          }
        }),
        smuggled,
      )
      let rep_smuggle = @validate.validate_archive([rec_smuggle])
      assert_false(rep_smuggle.is_valid())
      assert_eq(bpv_count(rep_smuggle, "PAYLOAD_DIGEST_MATCHES_RAW_BODY"), 1)
    }
    let broken = b"HTTP/1.1 100 Continue\r\n\r\nHTTP/1.1 200 OK\r\nContent-Length: abc\r\n\r\n"
    let rec_broken = @codec.make_record(
      @header.Warc1_1,
      [
        ("WARC-Type", "response"),
        ("WARC-Record-ID", "<urn:uuid:bpv-1xx-broken-\{seed}>"),
        ("WARC-Date", date),
        ("WARC-Target-URI", uri),
        ("Content-Type", "application/http; msgtype=response"),
        ("WARC-Payload-Digest", bpv_sha256(b"")),
        ("Content-Length", broken.length().to_string()),
      ],
      broken,
    )
    let rep_broken = @validate.validate_archive([rec_broken])
    assert_false(rep_broken.is_valid())
    assert_eq(bpv_count(rep_broken, "INVALID_HTTP_PAYLOAD"), 1)
  }
}

///|
test "bug VAL-29: strict/compat raw-chunked and raw-body producer quirk diagnostics" {
  for seed in 0..<10 {
    let body = bpv_bytes(seed.to_uint64() + 301UL, 5 + seed % 10)
    let uri = "https://example.org/quirk/\{seed}"
    let date = "2026-12-24T10:28:0\{seed % 10}Z"
    let raw_chunked = bpv_chunked([body])
    let raw = b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nTransfer-Encoding: chunked\r\n\r\n" +
      raw_chunked
    let make = fn(pd : String) {
      @codec.make_record(
        @header.Warc1_1,
        [
          ("WARC-Type", "response"),
          ("WARC-Record-ID", "<urn:uuid:bpv-quirk-\{seed}>"),
          ("WARC-Date", date),
          ("WARC-Target-URI", uri),
          ("Content-Type", "application/http; msgtype=response"),
          ("WARC-Payload-Digest", pd),
          ("Content-Length", raw.length().to_string()),
        ],
        raw,
      )
    }
    let strict_raw = @validate.validate_archive([make(bpv_sha256(raw_chunked))])
    assert_false(strict_raw.is_valid())
    assert_eq(bpv_count(strict_raw, "PAYLOAD_DIGEST_MATCHES_RAW_CHUNKED"), 1)
    assert_eq(
      bpv_count_sev(
        strict_raw,
        "PAYLOAD_DIGEST_MATCHES_RAW_CHUNKED",
        @validate.Error,
      ),
      1,
    )
    let compat_raw = @validate.validate_archive_compat([
      make(bpv_sha256(raw_chunked)),
    ])
    assert_true(compat_raw.is_valid())
    assert_eq(
      bpv_count_sev(
        compat_raw,
        "PAYLOAD_DIGEST_MATCHES_RAW_CHUNKED",
        @validate.Warning,
      ),
      1,
    )
    let strict_entity = @validate.validate_archive([make(bpv_sha256(body))])
    assert_true(strict_entity.is_valid())
    assert_eq(strict_entity.warning_count, 0)
    let compat_entity = @validate.validate_archive_compat([
      make(bpv_sha256(body)),
    ])
    assert_true(compat_entity.is_valid())
    assert_eq(compat_entity.warning_count, 0)
    let strict_wrong = @validate.validate_archive([make(bpv_sha256(b"neither"))])
    assert_false(strict_wrong.is_valid())
    assert_eq(bpv_count(strict_wrong, "PAYLOAD_DIGEST_MISMATCH"), 1)
    let compat_wrong = @validate.validate_archive_compat([
      make(bpv_sha256(b"neither")),
    ])
    assert_false(compat_wrong.is_valid())
    assert_eq(bpv_count(compat_wrong, "PAYLOAD_DIGEST_MISMATCH"), 1)
    let full_body = bpv_bytes(seed.to_uint64() + 311UL, body.length() + 4)
    let stale_raw = b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: " +
      @utf8.encode(body.length().to_string()) +
      b"\r\n\r\n" +
      full_body
    let stale = @codec.make_record(
      @header.Warc1_1,
      [
        ("WARC-Type", "response"),
        ("WARC-Record-ID", "<urn:uuid:bpv-stale-\{seed}>"),
        ("WARC-Date", date),
        ("WARC-Target-URI", uri),
        ("Content-Type", "application/http; msgtype=response"),
        ("WARC-Payload-Digest", bpv_sha256(full_body)),
        ("Content-Length", stale_raw.length().to_string()),
      ],
      stale_raw,
    )
    let strict_stale = @validate.validate_archive([stale])
    assert_false(strict_stale.is_valid())
    assert_eq(bpv_count(strict_stale, "PAYLOAD_DIGEST_MATCHES_RAW_BODY"), 1)
    let compat_stale = @validate.validate_archive_compat([stale])
    assert_true(compat_stale.is_valid())
    assert_eq(
      bpv_count_sev(
        compat_stale,
        "PAYLOAD_DIGEST_MATCHES_RAW_BODY",
        @validate.Warning,
      ),
      1,
    )
  }
}

///|
test "bug VAL-30: lenient parse returns complete prefix and never silently treats truncation as complete" {
  for seed in 0..<10 {
    let n = 1 + seed % 3
    let records : Array[@codec.WarcRecord] = []
    for i in 0..<n {
      let payload = bpv_bytes(
        seed.to_uint64() + 321UL + i.to_uint64(),
        8 + i * 3,
      )
      records.push(
        bpv_resource(
          "<urn:uuid:bpv-len-\{seed}-\{i}>",
          "https://example.org/len/\{seed}/\{i}",
          "2026-12-24T10:29:0\{i}Z",
          payload,
        ),
      )
    }
    let wire = @codec.encode_all(records)
    let ok = @validate.parse_archive_lenient(wire)
    assert_true(ok.complete)
    assert_eq(ok.records.length(), n)
    assert_eq(ok.diagnostics.length(), 0)
    let cuts = [wire.length() - 1, wire.length() - 2, wire.length() / 2, 1]
    for cut in cuts {
      if cut > 0 && cut < wire.length() {
        let trunc = wire[0:cut]
        assert_true(@codec.parse_all(trunc) is Err(_))
        let res = @validate.parse_archive_lenient(trunc)
        assert_false(res.complete)
        assert_eq(res.diagnostics.length(), 1)
        assert_true(
          res.diagnostics[0].code == "TRUNCATED_ARCHIVE" ||
          res.diagnostics[0].code == "PARSE_ERROR",
        )
        assert_true(res.records.length() <= n)
      }
    }
    let gz = @codec.encode_all_gz(records)
    let gz_trunc = gz[0:gz.length() - 6]
    assert_true(@codec.parse_all_gz(gz_trunc) is Err(_))
    let gz_res = @validate.parse_archive_gz_lenient(gz_trunc)
    assert_false(gz_res.complete)
    assert_eq(gz_res.diagnostics.length(), 1)
    assert_eq(gz_res.diagnostics[0].code, "TRUNCATED_ARCHIVE")
    let junk = bpv_bytes(seed.to_uint64() + 331UL, 5 + seed % 20)
    let junk_res = @validate.parse_archive_lenient(junk)
    assert_false(junk_res.complete)
    assert_eq(junk_res.diagnostics.length(), 1)
    assert_true(
      junk_res.diagnostics[0].code == "TRUNCATED_ARCHIVE" ||
      junk_res.diagnostics[0].code == "PARSE_ERROR",
    )
    let old = b"WARC/0.18\r\nWARC-Type: warcinfo\r\nWARC-Record-ID: <urn:uuid:bpv-old>\r\nWARC-Date: 2008-04-30T20:48:25Z\r\nContent-Length: 0\r\n\r\n\r\n\r\n"
    let old_res = @validate.parse_archive_lenient(old)
    assert_false(old_res.complete)
    assert_eq(old_res.diagnostics.length(), 1)
    assert_eq(old_res.diagnostics[0].code, "PARSE_ERROR")
  }
}

///|
test "bug VAL-31: WET conversion WARC-Refers-To skip UNRESOLVED_REFERS_TO" {
  for seed in 0..<8 {
    let payload = bpv_bytes(seed.to_uint64() + 341UL, 6 + seed % 10)
    let uri = "https://example.org/wet/\{seed}"
    let date = "2026-12-24T10:30:0\{seed % 10}Z"
    let conv = @codec.build_conversion(
      record_id="<urn:uuid:bpv-conv-\{seed}>",
      date~,
      target_uri=uri,
      content_type="text/plain",
      payload,
      refers_to="<urn:uuid:bpv-conv-missing-\{seed}>",
    )
    let rep = @validate.validate_archive([conv])
    assert_true(rep.is_valid())
    assert_eq(rep.warning_count, 0)
    assert_eq(bpv_count(rep, "UNRESOLVED_REFERS_TO"), 0)
    let bad_conv = @codec.build_conversion(
      record_id="<urn:uuid:bpv-conv-bad-\{seed}>",
      date~,
      target_uri=uri,
      content_type="text/plain",
      payload,
      refers_to="urn:uuid:not-wrapped",
    )
    let rep_bad = @validate.validate_archive([bad_conv])
    assert_false(rep_bad.is_valid())
    assert_eq(bpv_count(rep_bad, "INVALID_REFERS_TO"), 1)
    let rev = bpv_revisit(
      "<urn:uuid:bpv-conv-rev-\{seed}>",
      uri,
      date,
      bpv_sha256(payload),
      refers_to="<urn:uuid:bpv-conv-missing-\{seed}>",
    )
    let rep_rev = @validate.validate_archive([rev])
    assert_true(rep_rev.is_valid())
    assert_eq(bpv_count(rep_rev, "UNRESOLVED_REFERS_TO"), 1)
    let res = bpv_resource(
      "<urn:uuid:bpv-conv-res-\{seed}>",
      uri,
      date,
      payload,
    )
    let res_fields = res.header.fields.copy()
    res_fields.push(("WARC-Refers-To", "<urn:uuid:bpv-conv-missing-\{seed}>"))
    let res_ref = @codec.make_record(
      res.header.version,
      res_fields,
      res.payload,
    )
    let rep_res = @validate.validate_archive([res_ref])
    assert_true(rep_res.is_valid())
    assert_eq(bpv_count(rep_res, "UNRESOLVED_REFERS_TO"), 1)
  }
}

///|
test "bug VAL-32: revisit digest verified without WARC-Refers-To by URI" {
  for seed in 0..<10 {
    let body = bpv_bytes(seed.to_uint64() + 351UL, 8 + seed % 10)
    let uri = "https://example.org/byuri/\{seed}"
    let date = "2026-12-24T10:31:0\{seed % 10}Z"
    let raw = b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: " +
      @utf8.encode(body.length().to_string()) +
      b"\r\n\r\n" +
      body
    let orig = @codec.make_record(
      @header.Warc1_1,
      [
        ("WARC-Type", "response"),
        ("WARC-Record-ID", "<urn:uuid:bpv-byuri-orig-\{seed}>"),
        ("WARC-Date", date),
        ("WARC-Target-URI", uri),
        ("Content-Type", "application/http; msgtype=response"),
        ("WARC-Payload-Digest", bpv_sha256(body)),
        ("Content-Length", raw.length().to_string()),
      ],
      raw,
    )
    let good = bpv_revisit(
      "<urn:uuid:bpv-byuri-good-\{seed}>",
      uri,
      date,
      bpv_sha256(body),
    )
    let rep_good = @validate.validate_archive([orig, good])
    assert_true(rep_good.is_valid())
    assert_eq(rep_good.warning_count, 0)
    let bad = bpv_revisit(
      "<urn:uuid:bpv-byuri-bad-\{seed}>",
      uri,
      date,
      bpv_sha256(b"wrong"),
    )
    let rep_bad = @validate.validate_archive([orig, bad])
    assert_true(rep_bad.is_valid())
    assert_eq(bpv_count(rep_bad, "UNRESOLVED_REVISIT"), 1)
    let bad_date = bpv_revisit(
      "<urn:uuid:bpv-byuri-baddate-\{seed}>",
      uri,
      date,
      bpv_sha256(b"wrong"),
      refers_to_date=date,
    )
    let rep_bad_date = @validate.validate_archive([orig, bad_date])
    assert_false(rep_bad_date.is_valid())
    assert_eq(bpv_count(rep_bad_date, "PAYLOAD_DIGEST_MISMATCH"), 1)
    let orig_nodig = @codec.make_record(
      @header.Warc1_1,
      [
        ("WARC-Type", "response"),
        ("WARC-Record-ID", "<urn:uuid:bpv-byuri-nodig-\{seed}>"),
        ("WARC-Date", date),
        ("WARC-Target-URI", uri),
        ("Content-Type", "application/http; msgtype=response"),
        ("Content-Length", raw.length().to_string()),
      ],
      raw,
    )
    let good_nodig = bpv_revisit(
      "<urn:uuid:bpv-byuri-good-nodig-\{seed}>",
      uri,
      date,
      bpv_sha256(body),
    )
    let rep_nodig = @validate.validate_archive([orig_nodig, good_nodig])
    assert_true(rep_nodig.is_valid())
    assert_eq(rep_nodig.warning_count, 0)
  }
}

///|
test "bug VAL-33: missing final segment, total length mismatch, and out-of-order segments" {
  for seed in 0..<10 {
    let full = bpv_bytes(seed.to_uint64() + 361UL, 18 + seed % 12)
    let uri = "https://example.org/seg/\{seed}"
    let date = "2026-12-24T10:32:0\{seed % 10}Z"
    let id = "<urn:uuid:bpv-seg-\{seed}>"
    let solo = bpv_seg_chain(id, uri, date, full, 1)
    let rep_solo = @validate.validate_archive(solo)
    assert_false(rep_solo.is_valid())
    assert_eq(bpv_count(rep_solo, "INCOMPLETE_SEGMENTED_RECORD"), 1)
    let chain = bpv_seg_chain(id, uri, date, full, 2)
    let no_total = @codec.make_record(
      chain[1].header.version,
      chain[1].header.fields.filter(fn(p) { p.0 != "WARC-Segment-Total-Length" }),
      chain[1].payload,
    )
    let rep_no_total = @validate.validate_archive([chain[0], no_total])
    assert_false(rep_no_total.is_valid())
    assert_eq(bpv_count(rep_no_total, "INCOMPLETE_SEGMENTED_RECORD"), 1)
    let bad_total = @codec.make_record(
      chain[1].header.version,
      chain[1].header.fields.map(fn(p) {
        if p.0 == "WARC-Segment-Total-Length" {
          ("WARC-Segment-Total-Length", (full.length() + 1).to_string())
        } else {
          p
        }
      }),
      chain[1].payload,
    )
    let rep_bad_total = @validate.validate_archive([chain[0], bad_total])
    assert_false(rep_bad_total.is_valid())
    assert_eq(bpv_count(rep_bad_total, "SEGMENT_TOTAL_LENGTH_MISMATCH"), 1)
    let rep_order = @validate.validate_archive([chain[1], chain[0]])
    assert_false(rep_order.is_valid())
    assert_true(bpv_count(rep_order, "OUT_OF_ORDER_SEGMENT") >= 1)
    let three = bpv_seg_chain(id, uri, date, full, 3)
    let rep_ooo = @validate.validate_archive([three[0], three[2], three[1]])
    assert_false(rep_ooo.is_valid())
    assert_true(bpv_count(rep_ooo, "OUT_OF_ORDER_SEGMENT") >= 1)
  }
}

///|
test "bug VAL-34: segment Content-Length mismatch, duplicate IDs, and non-angle IDs" {
  for seed in 0..<10 {
    let full = bpv_bytes(seed.to_uint64() + 371UL, 16 + seed % 10)
    let uri = "https://example.org/segid/\{seed}"
    let date = "2026-12-24T10:33:0\{seed % 10}Z"
    let id = "<urn:uuid:bpv-segid-\{seed}>"
    let chain = bpv_seg_chain(id, uri, date, full, 2)
    let bad_cl = @codec.make_record(
      chain[1].header.version,
      chain[1].header.fields.map(fn(p) {
        if p.0 == "Content-Length" {
          ("Content-Length", (chain[1].payload.length() + 2).to_string())
        } else {
          p
        }
      }),
      chain[1].payload,
    )
    let rep_cl = @validate.validate_archive([chain[0], bad_cl])
    assert_false(rep_cl.is_valid())
    assert_eq(bpv_count(rep_cl, "CONTENT_LENGTH_MISMATCH"), 1)
    let dup_cont = @codec.make_record(
      chain[1].header.version,
      chain[1].header.fields.map(fn(p) {
        if p.0 == "WARC-Record-ID" {
          ("WARC-Record-ID", chain[0].header.record_id().unwrap())
        } else {
          p
        }
      }),
      chain[1].payload,
    )
    let rep_dup = @validate.validate_archive([chain[0], dup_cont])
    assert_false(rep_dup.is_valid())
    assert_eq(bpv_count(rep_dup, "DUPLICATE_RECORD_ID"), 1)
    let non_angle = "urn:uuid:bpv-nonangle-\{seed}"
    let origin_non_angle = @codec.make_record(
      chain[0].header.version,
      chain[0].header.fields.map(fn(p) {
        if p.0 == "WARC-Record-ID" {
          ("WARC-Record-ID", non_angle)
        } else {
          p
        }
      }),
      chain[0].payload,
    )
    let cont_non_angle = @codec.make_record(
      chain[1].header.version,
      chain[1].header.fields.map(fn(p) {
        if p.0 == "WARC-Segment-Origin-ID" {
          ("WARC-Segment-Origin-ID", non_angle)
        } else {
          p
        }
      }),
      chain[1].payload,
    )
    let rep_non_angle = @validate.validate_archive([
      origin_non_angle, cont_non_angle,
    ])
    assert_false(rep_non_angle.is_valid())
    assert_eq(bpv_count(rep_non_angle, "INVALID_RECORD_ID"), 1)
    assert_eq(bpv_count(rep_non_angle, "INVALID_SEGMENT_ORIGIN_ID"), 1)
    let dup_fields = chain[0].header.fields.copy()
    dup_fields.push(("WARC-Payload-Digest", bpv_sha256(full)))
    let dup_singleton = @codec.make_record(
      chain[0].header.version,
      dup_fields,
      chain[0].payload,
    )
    let rep_dup_singleton = @validate.validate_archive([dup_singleton, chain[1]])
    assert_false(rep_dup_singleton.is_valid())
    assert_eq(bpv_count(rep_dup_singleton, "DUPLICATE_HEADER"), 1)
  }
}

///|
test "bug VAL-35: WARC/0.17 pre-ISO draft parses, validates, and lenient-parses cleanly" {
  for seed in 0..<8 {
    let payload = bpv_bytes(seed.to_uint64() + 381UL, 6 + seed % 10)
    let uri = "http://example.org/old/\{seed}"
    let date = "2008-04-30T20:48:2\{seed % 10}Z"
    let rec = @codec.make_record(
      @header.Warc0_17,
      [
        ("WARC-Type", "resource"),
        ("WARC-Record-ID", "<urn:uuid:bpv-017-\{seed}>"),
        ("WARC-Date", date),
        ("WARC-Target-URI", uri),
        ("Content-Type", "application/octet-stream"),
        ("WARC-Payload-Digest", bpv_sha256(payload)),
        ("Content-Length", payload.length().to_string()),
      ],
      payload,
    )
    let wire = @codec.encode_all([rec])
    assert_true(wire.has_prefix(b"WARC/0.17\r\n"))
    let parsed = @codec.parse_all(wire).unwrap()
    assert_eq(parsed.length(), 1)
    assert_eq(parsed[0].header.version, @header.Warc0_17)
    let rep = @validate.validate_archive(parsed)
    assert_true(rep.is_valid())
    assert_eq(rep.error_count, 0)
    let lenient = @validate.parse_archive_lenient(wire)
    assert_true(lenient.complete)
    assert_eq(lenient.records.length(), 1)
    assert_eq(lenient.diagnostics.length(), 0)
  }
}
