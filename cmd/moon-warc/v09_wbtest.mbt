///|
fn v09_resp_record(
  id : String,
  url : String,
  date : String,
  payload : Bytes,
  offset : Int64,
  length : Int64,
) -> @codec.WarcRecord {
  let base = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "response"),
      ("WARC-Record-ID", "<urn:uuid:" + id + ">"),
      ("WARC-Date", date),
      ("WARC-Target-URI", url),
      ("Content-Type", "application/http; msgtype=response"),
      ("Content-Length", payload.length().to_string()),
    ],
    payload,
  )
  {
    header: base.header,
    payload: base.payload,
    offset,
    record_length: length,
    logical_offset: offset,
    logical_length: length,
  }
}

///|
fn v09_http_payload(
  status : String,
  headers : Array[(String, String)],
  body : Bytes,
) -> Bytes {
  let sb = StringBuilder()
  sb.write_string("HTTP/1.1 " + status + "\r\n")
  for pair in headers {
    sb.write_string(pair.0 + ": " + pair.1 + "\r\n")
  }
  sb.write_string("\r\n")
  @utf8.encode(sb.to_string()) + body
}

///|
fn v09_query(url : String?) -> SnapshotQuery {
  {
    url,
    timestamp: None,
    offset: None,
    length: None,
    snapshot_id: None,
    archive_id: None,
    max_body_bytes: DEFAULT_SNAPSHOT_BODY_BYTES,
    body_encoding: "auto",
    include_body: true,
  }
}

///|
fn v09_doc(
  record_id : String,
  url : String,
  text : String,
  sha : String,
  char_count : Int32,
  quality_score : Double,
) -> CorpusDoc {
  {
    line: "{\"record_id\":\"" + record_id + "\"}",
    record_id,
    url,
    title: Some(record_id),
    language: "en",
    text,
    char_count,
    word_count: 10,
    alpha_ratio: 0.8,
    duplicate_line_ratio: 0.0,
    unique_token_ratio: 0.9,
    quality_score,
    content_sha256: sha,
    simhash: "",
    link_count: None,
  }
}

///|
fn v09_base_text() -> String {
  "MoonBit is a modern programming language for cloud and edge computing. It compiles directly to WebAssembly, native binaries, and JavaScript. Web archives store HTTP responses with cryptographic digests and metadata. Corpus cleaning removes scripts, styles, navigation, and boilerplate. Deduplication uses exact SHA-256, SimHash locality-sensitive hashing, and MinHash LSH. "
}

///|
fn v09_near_text() -> String {
  v09_base_text().replace(old="modern", new="contemporary")
}

///|
fn v09_other_text() -> String {
  "Archival engineering preserves historical web pages for research and auditing. WARC files contain request and response records with headers and payloads. WACZ packages archives with indexes and manifests for replay. Quality metrics include length, language, duplicate lines, and token diversity. Datasets should record provenance so downstream users can verify sources. "
}

///|
fn v09_dedup_docs() -> Array[CorpusDoc] {
  [
    v09_doc("doc1", "https://example.org/a", v09_base_text(), "aaa", 373, 0.8),
    v09_doc(
      "doc2",
      "https://mirror.example.org/a",
      v09_base_text(),
      "aaa",
      373,
      0.9,
    ),
    v09_doc("doc3", "https://example.org/a2", v09_near_text(), "bbb", 379, 0.8),
    v09_doc(
      "doc4",
      "https://other.example.net/b",
      v09_other_text(),
      "ccc",
      370,
      0.6,
    ),
  ]
}

///|
fn v09_params(dedup_method : String, keep : String) -> DedupParams {
  {
    dedup_method,
    simhash_max_hamming: 3,
    minhash_threshold: 0.8,
    keep,
    preview_clusters: 20,
    max_documents: 100000,
  }
}

///|
test "v09 helpers: base64, crockford32, utf8 prefix, iso8601, ids" {
  assert_eq(base64_encode(b""), "")
  assert_eq(base64_encode(b"f"), "Zg==")
  assert_eq(base64_encode(b"fo"), "Zm8=")
  assert_eq(base64_encode(b"foo"), "Zm9v")
  assert_eq(base64_encode(b"foobar"), "Zm9vYmFy")
  assert_eq(base64_encode(b"\x00\xff\x10"), "AP8Q")
  assert_eq(crockford32_16(bytes16(0)), "00000000000000000000000000")
  assert_eq(crockford32_16(bytes16(255)), "ZZZZZZZZZZZZZZZZZZZZZZZZZW")
  assert_eq(
    snapshot_id_for("arc_TEST", 0L, 454L),
    "snap_95X1KF613W0F3GYF0G5JPT14P0",
  )
  assert_eq(cluster_id_for("doc1"), "clu_RRZBVJZ01G3BFP9H8C2PQRNV6W")
  assert_eq(cluster_id_for("doc4"), "clu_93QA3TGZFRQ9PB7R5E8B351TNM")
  assert_eq(iso8601_utc(0UL), "1970-01-01T00:00:00.000Z")
  assert_eq(iso8601_utc(1700000000123UL), "2023-11-14T22:13:20.123Z")
  assert_eq(iso8601_utc(1766596361603UL), "2025-12-24T17:12:41.603Z")
  let zh = "中文测试"
  let zhb = @utf8.encode(zh)
  assert_eq(utf8_prefix_len(zhb[:], 0), 0)
  assert_eq(utf8_prefix_len(zhb[:], 2), 0)
  assert_eq(utf8_prefix_len(zhb[:], 3), 3)
  assert_eq(utf8_prefix_len(zhb[:], 4), 3)
  assert_eq(utf8_prefix_len(zhb[:], 6), 6)
  assert_eq(utf8_prefix_len(zhb[:], 12), 12)
  assert_eq(utf8_prefix_len(zhb[:], 20), 12)
  assert_eq(normalize_sha("sha256:ABC"), "abc")
  assert_eq(normalize_sha("  ABC  "), "abc")
  assert_eq(parse_hex_u64("0000000000000000"), Some(0UL))
  assert_eq(parse_hex_u64("ffffffffffffffff"), Some(0xffffffffffffffffUL))
  assert_eq(parse_hex_u64("zz"), None)
  assert_eq(jd(0.7500000000000001), "0.75")
  assert_eq(jd(0.7750000000000001), "0.775")
  assert_eq(jd(0.6666666666666666), "0.666667")
  assert_eq(jd(0.0), "0")
}

///|
fn bytes16(v : Int32) -> Bytes {
  Bytes::makei(16, fn(_) { v.to_byte() })
}

///|
test "v09 snapshot: selection by url, timestamp, offset, snapshot-id" {
  let p = v09_http_payload(
    "200 OK",
    [("Content-Type", "text/html")],
    b"<html>ok</html>",
  )
  let rec1 = v09_resp_record(
    "r1", "https://example.org/a", "2026-12-24T00:00:01Z", p, 0L, 100L,
  )
  let rec2 = v09_resp_record(
    "r2", "https://example.org/a", "2026-12-24T00:00:02Z", p, 100L, 120L,
  )
  let rec3 = v09_resp_record(
    "r3", "https://example.org/b", "2026-12-24T00:00:03Z", p, 220L, 80L,
  )
  let records = [rec1, rec2, rec3]
  let offsets = logical_offsets(records)
  let (_, latest) = select_snapshot_record(
    records,
    offsets,
    v09_query(Some("https://example.org/a")),
  )
  assert_eq(latest.header.record_id(), Some("<urn:uuid:r2>"))
  let mut q = v09_query(Some("https://example.org/a"))
  q = { ..q, timestamp: Some("20261224000001"), }
  let (_, first) = select_snapshot_record(records, offsets, q)
  assert_eq(first.header.record_id(), Some("<urn:uuid:r1>"))
  let mut qp = v09_query(Some("https://example.org/a"))
  qp = { ..qp, timestamp: Some("2026"), }
  let (_, prefix) = select_snapshot_record(records, offsets, qp)
  assert_eq(prefix.header.record_id(), Some("<urn:uuid:r2>"))
  let mut qo = v09_query(None)
  qo = { ..qo, offset: Some(220L), }
  let (_, by_off) = select_snapshot_record(records, offsets, qo)
  assert_eq(by_off.header.record_id(), Some("<urn:uuid:r3>"))
  let mut ql = v09_query(None)
  ql = { ..ql, offset: Some(220L), length: Some(81L), }
  let err = try {
    ignore(select_snapshot_record(records, offsets, ql))
    "ok"
  } catch {
    Data(m) => m
    _ => "other"
  }
  assert_true(err.contains("not found"))
  let sid = snapshot_id_for("arc_TEST", 100L, 120L)
  let mut qs = v09_query(None)
  qs = { ..qs, snapshot_id: Some(sid), archive_id: Some("arc_TEST"), }
  let (_, by_id) = select_snapshot_record(records, offsets, qs)
  assert_eq(by_id.header.record_id(), Some("<urn:uuid:r2>"))
  let missing = try {
    ignore(
      select_snapshot_record(records, offsets, v09_query(Some("https://nope/"))),
    )
    "ok"
  } catch {
    Data(m) => m
    _ => "other"
  }
  assert_true(missing.contains("not found"))
  let usage = try {
    ignore(snapshot_query_from_options(new_options()))
    "ok"
  } catch {
    Usage(m) => m
    _ => "other"
  }
  assert_true(usage.contains("requires"))
}

///|
test "v09 snapshot: malformed dates only qualify for URL fallback" {
  let url = "https://example.org/bad-date"
  let payload = v09_http_payload("200 OK", [], b"capture")
  let invalid = v09_resp_record(
    "invalid", url, "2026-02-30T00:00:00Z", payload, 100L, 100L,
  )
  let valid = v09_resp_record(
    "valid", url, "2025-12-31T00:00:00Z", payload, 0L, 100L,
  )
  let request = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "request"),
      ("WARC-Target-URI", url),
      ("WARC-Date", "2026-01-01T00:00:00Z"),
      ("Content-Length", "0"),
    ],
    b"",
  )
  let q = v09_query(Some(url))
  let (_, fallback) = select_snapshot_record([request, invalid], [0L, 100L], q)
  let info = snapshot_info_from_record(fallback, "bad-date.warc", q)
  assert_eq(info.timestamp, "")
  let undated = v09_resp_record(
    "undated", url, "not-a-date", payload, 200L, 100L,
  )
  let undated_info = snapshot_info_from_record(undated, "bad-date.warc", q)
  assert_eq(undated_info.timestamp, "")
  for records in [[valid, invalid], [invalid, valid]] {
    let (_, latest) = select_snapshot_record(
      records,
      logical_offsets(records),
      q,
    )
    assert_eq(latest.header.record_id(), valid.header.record_id())
  }
  let filtered = { ..q, timestamp: Some("2026"), }
  let missed = try {
    ignore(select_snapshot_record([invalid], [0L], filtered))
    false
  } catch {
    Data(_) => true
    _ => false
  }
  assert_true(missed)
}

///|
test "v09 snapshot: non-http records report header mime and svg auto-encodes utf8" {
  let dns_payload = b"\x00\x01\x81\x80dns-message"
  let dns_base = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "response"),
      ("WARC-Record-ID", "<urn:uuid:dns>"),
      ("WARC-Date", "2026-12-24T00:00:00Z"),
      ("WARC-Target-URI", "dns:example.org"),
      ("Content-Type", "text/dns"),
      ("Content-Length", dns_payload.length().to_string()),
    ],
    dns_payload,
  )
  let dns_rec : @codec.WarcRecord = {
    ..dns_base,
    offset: 0L,
    record_length: 200L,
    logical_offset: 0L,
    logical_length: 200L,
  }
  let dns_info = snapshot_info_from_record(
    dns_rec,
    "test.warc",
    v09_query(Some("dns:example.org")),
  )
  assert_eq(dns_info.mime, Some("text/dns"))
  assert_eq(dns_info.http_status, None)
  let request_payload = b"GET / HTTP/1.1\r\nHost: example.org\r\n\r\n"
  let request_base = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "request"),
      ("WARC-Record-ID", "<urn:uuid:req>"),
      ("WARC-Date", "2026-12-24T00:00:00Z"),
      ("WARC-Target-URI", "https://example.org/"),
      ("Content-Type", "application/http; msgtype=request"),
      ("Content-Length", request_payload.length().to_string()),
    ],
    request_payload,
  )
  let request_rec : @codec.WarcRecord = {
    ..request_base,
    offset: 200L,
    record_length: 250L,
    logical_offset: 200L,
    logical_length: 250L,
  }
  let request_info = snapshot_info_from_record(
    request_rec,
    "test.warc",
    v09_query(Some("https://example.org/")),
  )
  assert_eq(request_info.mime, Some("application/http"))
  let svg = "<svg xmlns=\"http://www.w3.org/2000/svg\"><text>ok</text></svg>"
  let svg_base = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "resource"),
      ("WARC-Record-ID", "<urn:uuid:svg>"),
      ("WARC-Date", "2026-12-24T00:00:00Z"),
      ("WARC-Target-URI", "https://example.org/icon.svg"),
      ("Content-Type", "image/svg+xml"),
      ("Content-Length", @utf8.encode(svg).length().to_string()),
    ],
    @utf8.encode(svg),
  )
  let svg_rec : @codec.WarcRecord = {
    ..svg_base,
    offset: 450L,
    record_length: 500L,
    logical_offset: 450L,
    logical_length: 500L,
  }
  let svg_info = snapshot_info_from_record(
    svg_rec,
    "test.warc",
    v09_query(Some("https://example.org/icon.svg")),
  )
  assert_eq(svg_info.mime, Some("image/svg+xml"))
  let svg_body = svg_info.body.unwrap()
  assert_eq(svg_body.encoding, "utf8")
  assert_eq(svg_body.data, svg)
}

///|
test "v09 snapshot: body decoding, truncation, base64, headers, json" {
  let body_text = "<html><body><p>Compressed snapshot body with gzip content encoding.</p></body></html>"
  let gz = @gzip.compress(@utf8.encode(body_text))
  let gz_payload = v09_http_payload(
    "200 OK",
    [
      ("Content-Type", "text/html; charset=utf-8"),
      ("Content-Encoding", "gzip"),
      ("Content-Length", gz.length().to_string()),
    ],
    gz,
  )
  let gz_rec = v09_resp_record(
    "gz", "https://example.org/gz", "2026-12-24T00:00:00Z", gz_payload, 0L, 400L,
  )
  let info = snapshot_info_from_record(
    gz_rec,
    "test.warc",
    v09_query(Some("https://example.org/gz")),
  )
  assert_eq(info.http_status, Some(200))
  assert_eq(info.mime, Some("text/html"))
  assert_eq(info.timestamp, "20261224000000")
  assert_eq(info.headers.length(), 3)
  let hdrs = build_headers([
    ("X-Ctrl", "a\u0001b"),
    ("Content-Type", "text/html"),
    ("content-type", "text/plain"),
  ])
  assert_eq(hdrs, [("x-ctrl", "ab"), ("content-type", "text/plain")])
  let many : Array[(String, String)] = []
  for i in 0..<70 {
    many.push(("X-H" + i.to_string(), "v" + i.to_string()))
  }
  assert_eq(build_headers(many).length(), 64)
  let long_val = "v".repeat(2000)
  let long_hdrs = build_headers([("X-Long", long_val)])
  assert_eq(long_hdrs.length(), 1)
  assert_eq(long_hdrs[0].1.char_length(), 1024)
  let zh_long = "中".repeat(1025)
  assert_eq(build_headers([("X-Zh", zh_long)])[0].1.char_length(), 1024)
  let b = info.body.unwrap()
  assert_true(b.decoded)
  assert_eq(b.content_encoding, Some("gzip"))
  assert_eq(b.total_bytes, body_text.char_length())
  assert_eq(b.data, body_text)
  assert_eq(b.sha256, sha256_prefixed(@utf8.encode(body_text)))
  assert_false(b.truncated)
  let parsed = @json.parse(snapshot_json(info)) catch {
    _ => fail("snapshot_json invalid")
  }
  match parsed {
    Json::Object(o) => {
      assert_eq(o.get("url"), Some(Json::string("https://example.org/gz")))
      assert_eq(o.get("http_status"), Some(Json::number(200.0)))
      assert_true(o.contains("body"))
    }
    _ => fail("snapshot_json not object")
  }
  let defl = @gzip.deflate_raw(@utf8.encode(body_text))
  let defl_payload = v09_http_payload(
    "200 OK",
    [
      ("Content-Type", "text/html"),
      ("Content-Encoding", "deflate"),
      ("Content-Length", defl.length().to_string()),
    ],
    defl,
  )
  let defl_rec = v09_resp_record(
    "defl", "https://example.org/defl", "2026-12-24T00:00:00Z", defl_payload, 0L,
    400L,
  )
  let dinfo = snapshot_info_from_record(
    defl_rec,
    "test.warc",
    v09_query(Some("https://example.org/defl")),
  )
  let db = dinfo.body.unwrap()
  assert_true(db.decoded)
  assert_eq(db.content_encoding, Some("deflate"))
  assert_eq(db.data, body_text)
  let br_body = b"\x0b\x02\x80hello"
  let br_payload = v09_http_payload(
    "200 OK",
    [
      ("Content-Type", "text/html"),
      ("Content-Encoding", "br"),
      ("Content-Length", br_body.length().to_string()),
    ],
    br_body,
  )
  let br_rec = v09_resp_record(
    "br", "https://example.org/br", "2026-12-24T00:00:00Z", br_payload, 0L, 400L,
  )
  let br_info = snapshot_info_from_record(
    br_rec,
    "test.warc",
    v09_query(Some("https://example.org/br")),
  )
  let bb = br_info.body.unwrap()
  assert_false(bb.decoded)
  assert_eq(bb.content_encoding, Some("br"))
  assert_eq(bb.encoding, "base64")
  assert_eq(bb.data, base64_encode(br_body[:]))
  let chunked_payload = v09_http_payload(
    "200 OK",
    [("Content-Type", "text/plain"), ("Transfer-Encoding", "chunked")],
    b"5\r\nhello\r\n0\r\n\r\n",
  )
  let chunked_rec = v09_resp_record(
    "chunked", "https://example.org/chunked", "2026-12-24T00:00:00Z", chunked_payload,
    0L, 400L,
  )
  let cinfo = snapshot_info_from_record(
    chunked_rec,
    "test.warc",
    v09_query(Some("https://example.org/chunked")),
  )
  assert_eq(cinfo.body.unwrap().data, "hello")
  assert_eq(cinfo.body.unwrap().total_bytes, 5)
  let mut qt = v09_query(Some("https://example.org/gz"))
  qt = { ..qt, max_body_bytes: 5, }
  let tinfo = snapshot_info_from_record(gz_rec, "test.warc", qt)
  let tb = tinfo.body.unwrap()
  assert_eq(tb.bytes, 5)
  assert_true(tb.truncated)
  assert_eq(tb.data, "<html")
  let mut qb = v09_query(Some("https://example.org/gz"))
  qb = { ..qb, max_body_bytes: 4, body_encoding: "base64", }
  let binfo = snapshot_info_from_record(gz_rec, "test.warc", qb)
  let b64 = binfo.body.unwrap()
  assert_eq(b64.encoding, "base64")
  assert_eq(b64.bytes, 4)
  assert_eq(b64.data, base64_encode(b"<htm"))
  let zh_payload = v09_http_payload(
    "200 OK",
    [("Content-Type", "text/plain; charset=utf-8")],
    @utf8.encode("中文测试"),
  )
  let zh_rec = v09_resp_record(
    "zh", "https://example.org/zh", "2026-12-24T00:00:00Z", zh_payload, 0L, 400L,
  )
  let mut qz = v09_query(Some("https://example.org/zh"))
  qz = { ..qz, max_body_bytes: 4, }
  let zinfo = snapshot_info_from_record(zh_rec, "test.warc", qz)
  let zb = zinfo.body.unwrap()
  assert_eq(zb.bytes, 3)
  assert_eq(zb.data, "中")
  assert_true(zb.truncated)
  let mut qn = v09_query(Some("https://example.org/gz"))
  qn = { ..qn, include_body: false, }
  let ninfo = snapshot_info_from_record(gz_rec, "test.warc", qn)
  assert_true(ninfo.body is None)
  assert_true(snapshot_json(ninfo).contains("\"body\":null"))
}

///|
test "v09 dedup: exact, simhash, minhash, hybrid, keep policies, json" {
  let docs = v09_dedup_docs()
  let exact = dedup_corpus_docs(docs, v09_params("exact", "first"))
  assert_eq(
    (exact.documents_in, exact.documents_kept, exact.documents_dropped),
    (4, 3, 1),
  )
  assert_eq(
    (exact.dropped_exact, exact.dropped_simhash, exact.dropped_minhash),
    (1, 0, 0),
  )
  let sim = dedup_corpus_docs(docs, v09_params("simhash", "first"))
  assert_eq((sim.documents_kept, sim.documents_dropped), (3, 1))
  assert_eq(sim.dropped_simhash, 1)
  assert_eq(sim.dropped_exact, 0)
  let min = dedup_corpus_docs(docs, v09_params("minhash", "first"))
  assert_eq((min.documents_kept, min.documents_dropped), (2, 2))
  assert_eq(min.dropped_minhash, 2)
  let hyb = dedup_corpus_docs(docs, v09_params("hybrid", "first"))
  assert_eq((hyb.documents_kept, hyb.documents_dropped), (2, 2))
  assert_eq(hyb.dropped_exact, 1)
  assert_eq(hyb.dropped_simhash + hyb.dropped_minhash, 1)
  assert_eq(hyb.kept_indices, [0, 3])
  assert_eq(hyb.clusters.length(), 2)
  assert_eq(hyb.clusters[0].members.length(), 3)
  assert_eq(hyb.clusters[0].kept_index, 0)
  assert_eq(hyb.clusters[0].cluster_id, "clu_RRZBVJZ01G3BFP9H8C2PQRNV6W")
  assert_eq(hyb.mapping.length(), 4)
  assert_true(hyb.mapping[0].kept)
  assert_eq(hyb.mapping[0].reason, "kept")
  assert_false(hyb.mapping[1].kept)
  assert_eq(hyb.mapping[1].reason, "exact")
  assert_eq(hyb.mapping[1].kept_record_id, Some("doc1"))
  let longest = dedup_corpus_docs(docs, v09_params("hybrid", "longest"))
  assert_eq(longest.clusters[0].kept_index, 2)
  assert_eq(longest.kept_indices, [2, 3])
  assert_eq(longest.mapping[2].reason, "kept")
  assert_false(longest.mapping[0].kept)
  let hq = dedup_corpus_docs(docs, v09_params("hybrid", "highest_quality"))
  assert_eq(hq.clusters[0].kept_index, 1)
  assert_eq(hq.kept_indices, [1, 3])
  assert_true(hq.mapping[1].kept)
  assert_false(hq.mapping[0].kept)
  let mut p = v09_params("hybrid", "first")
  p = { ..p, preview_clusters: 1, }
  let preview = dedup_preview_json(
    hyb,
    docs,
    "in.jsonl",
    "out.jsonl",
    "report.json",
    p.preview_clusters,
  )
  let full = dedup_report_json(
    hyb, docs, "in.jsonl", "out.jsonl", "report.json",
  )
  let pj = @json.parse(preview) catch { _ => fail("preview json invalid") }
  let fj = @json.parse(full) catch { _ => fail("full json invalid") }
  match (pj, fj) {
    (Json::Object(po), Json::Object(fo)) => {
      assert_eq(po.get("clusters_truncated"), Some(Json::boolean(true)))
      assert_eq(fo.get("clusters_truncated"), Some(Json::boolean(false)))
      assert_eq(po.get("documents_in"), Some(Json::number(4.0)))
      assert_eq(po.get("documents_kept"), Some(Json::number(2.0)))
      assert_eq(po.get("documents_dropped"), Some(Json::number(2.0)))
      assert_false(po.contains("mapping"))
      match (po.get("clusters"), fo.get("clusters")) {
        (Some(Json::Array(pa)), Some(Json::Array(fa))) => {
          assert_eq(pa.length(), 1)
          assert_eq(fa.length(), 2)
        }
        _ => fail("clusters not arrays")
      }
      match fo.get("mapping") {
        Some(Json::Array(ma)) => assert_eq(ma.length(), 4)
        _ => fail("mapping not array")
      }
    }
    _ => fail("dedup json not objects")
  }
  let noid_docs : Array[CorpusDoc] = [
    v09_doc("", "https://example.org/1", v09_base_text(), "aaa", 373, 0.8),
    v09_doc("", "https://example.org/2", v09_base_text(), "aaa", 373, 0.8),
    v09_doc("", "https://example.org/3", v09_other_text(), "ccc", 370, 0.6),
  ]
  let noid = dedup_corpus_docs(noid_docs, v09_params("exact", "first"))
  assert_eq(noid.clusters.length(), 2)
  assert_true(noid.clusters[0].cluster_id != noid.clusters[1].cluster_id)
  let many : Array[CorpusDoc] = []
  for i in 0..<3000 {
    many.push(
      v09_doc(
        "d" + i.to_string(),
        "https://example.org/" + i.to_string(),
        v09_base_text(),
        "same",
        373,
        0.8,
      ),
    )
  }
  let big = dedup_corpus_docs(many, v09_params("exact", "first"))
  let big_preview = dedup_preview_json(
    big, many, "in.jsonl", "out.jsonl", "report.json", 20,
  )
  assert_true(big_preview.length() <= 262144)
  let bp = @json.parse(big_preview) catch { _ => fail("big preview invalid") }
  match bp {
    Json::Object(o) => {
      assert_eq(o.get("clusters_truncated"), Some(Json::boolean(true)))
      assert_false(o.contains("mapping"))
    }
    _ => fail("big preview not object")
  }
}

///|
test "v09 quality: metrics, histogram, languages, domains, duplicates, examples, json" {
  let base = v09_base_text()
  let other = v09_other_text()
  let docs : Array[CorpusDoc] = [
    {
      line: "{}",
      record_id: "q1",
      url: "https://example.org/a",
      title: Some("A"),
      language: "en",
      text: base,
      char_count: 100,
      word_count: 20,
      alpha_ratio: 0.8,
      duplicate_line_ratio: 0.1,
      unique_token_ratio: 0.9,
      quality_score: 0.2,
      content_sha256: "a",
      simhash: "",
      link_count: Some(2),
    },
    {
      line: "{}",
      record_id: "q2",
      url: "https://example.org/b",
      title: None,
      language: "en",
      text: base,
      char_count: 300,
      word_count: 60,
      alpha_ratio: 0.6,
      duplicate_line_ratio: 0.2,
      unique_token_ratio: 0.7,
      quality_score: 0.8,
      content_sha256: "a",
      simhash: "",
      link_count: Some(4),
    },
    {
      line: "{}",
      record_id: "q3",
      url: "https://other.example.net/c",
      title: Some("C"),
      language: "zh",
      text: other,
      char_count: 200,
      word_count: 40,
      alpha_ratio: 0.9,
      duplicate_line_ratio: 0.0,
      unique_token_ratio: 0.8,
      quality_score: 1.0,
      content_sha256: "b",
      simhash: "",
      link_count: None,
    },
  ]
  let r = analyze_quality_docs(docs, "corpus.jsonl", 2)
  assert_eq(r.documents, 3)
  assert_eq((r.total_chars, r.total_words), (600L, 120L))
  assert_eq((r.avg_chars, r.median_chars), (200.0, 200.0))
  assert_eq((r.min_chars, r.max_chars), (100, 300))
  assert_eq(r.avg_words, 40.0)
  assert_true((r.quality_mean - 0.6666666666666666).abs() < 0.000000001)
  assert_true((r.quality_p50 - 0.8).abs() < 0.000000001)
  assert_true((r.quality_p90 - 0.96).abs() < 0.000000001)
  assert_eq(r.languages, [("en", 2), ("zh", 1)])
  assert_eq(r.domains, [("example.org", 2), ("other.example.net", 1)])
  assert_eq(r.histogram, [0, 1, 0, 0, 2])
  assert_eq(
    (r.duplicates_exact, r.duplicates_simhash, r.duplicates_minhash),
    (1, 1, 1),
  )
  assert_true((r.avg_alpha_ratio - (0.8 + 0.6 + 0.9) / 3.0).abs() < 0.000000001)
  assert_true((r.avg_duplicate_line_ratio - 0.1).abs() < 0.000000001)
  assert_true((r.avg_unique_token_ratio - 0.8).abs() < 0.000000001)
  assert_eq(r.link_density, Some(0.05))
  assert_eq(r.examples.length(), 2)
  assert_eq(r.examples[0].url, "https://example.org/a")
  assert_eq(r.examples[1].title, None)
  let parsed = @json.parse(quality_json(r)) catch {
    _ => fail("quality json invalid")
  }
  match parsed {
    Json::Object(o) => {
      assert_eq(o.get("documents"), Some(Json::number(3.0)))
      assert_eq(o.get("encoding"), Some(Json::string("utf-8")))
      assert_eq(o.get("extraction"), Some(Json::null()))
      assert_eq(o.get("artifact"), Some(Json::null()))
      match o.get("source") {
        Some(Json::Object(so)) =>
          assert_eq(so.get("kind"), Some(Json::string("artifact")))
        _ => fail("source not object")
      }
      match o.get("languages") {
        Some(Json::Object(lo)) => {
          assert_eq(lo.get("en"), Some(Json::number(2.0)))
          assert_eq(lo.get("zh"), Some(Json::number(1.0)))
        }
        _ => fail("languages not object")
      }
      match o.get("quality_histogram") {
        Some(Json::Array(ha)) => assert_eq(ha.length(), 5)
        _ => fail("histogram not array")
      }
    }
    _ => fail("quality json not object")
  }
  let empty = analyze_quality_docs([], "empty.jsonl", 5)
  assert_eq(empty.documents, 0)
  assert_eq(empty.warnings, ["corpus contains no documents"])
  assert_eq(empty.link_density, None)
  assert_eq(empty.histogram, [0, 0, 0, 0, 0])
  let ej = @json.parse(quality_json(empty)) catch {
    _ => fail("empty quality json invalid")
  }
  match ej {
    Json::Object(o) => assert_eq(o.get("documents"), Some(Json::number(0.0)))
    _ => fail("empty quality json not object")
  }
}

///|
fn v09_export_records() -> Array[CorpusRecord] raise CliError {
  let line1 = "{\"record_id\":\"e1\",\"url\":\"https://example.org/a\",\"surt\":\"org,example)/a\",\"date\":\"2026-12-24T00:00:00Z\",\"title\":\"A\",\"language\":\"en\",\"text\":\"hello world\",\"char_count\":11,\"word_count\":2,\"alpha_ratio\":0.8,\"duplicate_line_ratio\":0.0,\"unique_token_ratio\":0.9,\"quality_score\":0.75,\"content_sha256\":\"abc\",\"simhash\":\"0000000000000001\",\"warc_offset\":9007199254740993,\"warc_length\":500}"
  let line2 = "{\"record_id\":\"e2\",\"url\":\"https://example.org/b\",\"surt\":\"org,example)/b\",\"date\":\"2026-12-24T00:00:01Z\",\"title\":null,\"language\":\"en\",\"text\":\"second doc\",\"char_count\":10,\"word_count\":2,\"alpha_ratio\":0.7,\"duplicate_line_ratio\":0.1,\"unique_token_ratio\":0.8,\"quality_score\":0.6,\"content_sha256\":\"def\",\"simhash\":\"0000000000000002\",\"warc_offset\":600,\"warc_length\":400}"
  parse_corpus_records_from_text(line1 + "\n" + line2 + "\n", "test.jsonl")
}

///|
fn v09_export_params() -> ExportParams {
  {
    format: "jsonl",
    fields: export_fields.copy(),
    include_provenance: true,
    split_bytes: None,
    name: "test-dataset",
    max_documents: 100,
    max_bytes: 1073741824L,
    archive_id: Some("arc_TEST"),
    archive_sha256: Some("sha256:abc"),
    corpus_artifact_id: "art_TEST",
  }
}

///|
test "v09 export: fields, provenance, jsonl.gz, split, manifest, limits" {
  let records = v09_export_records() catch { _ => fail("bad test corpus") }
  let params = v09_export_params()
  let out = build_export_dataset(
    records, params, "in.jsonl", "out.jsonl", "manifest.json", "inputhash", 1700000000123UL,
  )
  assert_eq(out.documents, 2)
  assert_eq(out.parts.length(), 1)
  assert_eq(out.parts[0].filename, "out.jsonl")
  assert_eq(out.parts[0].size_bytes, out.parts[0].bytes.length())
  assert_eq(out.parts[0].sha256, sha256_prefixed(out.parts[0].bytes[:]))
  let text = @utf8.decode(out.parts[0].bytes)
  let lines = text.split("\n").to_array()
  assert_eq(lines.length(), 3)
  assert_true(lines[0].contains("\"warc_offset\":9007199254740993"))
  let first = @json.parse(lines[0]) catch { _ => fail("export line invalid") }
  match first {
    Json::Object(o) => {
      assert_eq(o.length(), 18)
      assert_true(o.contains("_provenance"))
      match o.get("_provenance") {
        Some(Json::Object(po)) => {
          assert_eq(po.get("archive_id"), Some(Json::string("arc_TEST")))
          assert_eq(po.get("archive_sha256"), Some(Json::string("sha256:abc")))
          assert_eq(
            po.get("corpus_artifact_id"),
            Some(Json::string("art_TEST")),
          )
          assert_eq(po.get("record_id"), Some(Json::string("e1")))
          assert_eq(po.get("url"), Some(Json::string("https://example.org/a")))
          assert_eq(
            po.get("exported_at"),
            Some(Json::string("2023-11-14T22:13:20.123Z")),
          )
          assert_eq(
            po.get("tool_version"),
            Some(Json::string(@warc.library_version())),
          )
        }
        _ => fail("_provenance not object")
      }
    }
    _ => fail("export line not object")
  }
  let mj = @json.parse(out.manifest_json) catch {
    _ => fail("manifest invalid")
  }
  match mj {
    Json::Object(m) => {
      assert_eq(m.get("schema"), Some(Json::string("moon-warc.dataset/1")))
      assert_eq(
        m.get("created_at"),
        Some(Json::string("2023-11-14T22:13:20.123Z")),
      )
      assert_eq(m.get("name"), Some(Json::string("test-dataset")))
      assert_eq(m.get("format"), Some(Json::string("jsonl")))
      assert_eq(m.get("documents"), Some(Json::number(2.0)))
      assert_eq(m.get("include_provenance"), Some(Json::boolean(true)))
      match m.get("source") {
        Some(Json::Object(so)) => {
          assert_eq(so.get("archive_id"), Some(Json::string("arc_TEST")))
          assert_eq(
            so.get("corpus_artifact_id"),
            Some(Json::string("art_TEST")),
          )
        }
        _ => fail("source not object")
      }
      match m.get("fields") {
        Some(Json::Array(fa)) => assert_eq(fa.length(), 17)
        _ => fail("fields not array")
      }
      match m.get("provenance") {
        Some(Json::Object(po)) => {
          assert_eq(
            po.get("schema"),
            Some(Json::string("moon-warc.provenance/1")),
          )
          assert_eq(po.get("tool"), Some(Json::string("export_dataset")))
          assert_eq(po.get("adapter"), Some(Json::string("cli")))
          assert_eq(po.get("content_trust"), Some(Json::string("untrusted")))
          assert_eq(po.get("archive_id"), Some(Json::string("arc_TEST")))
          match po.get("request_id") {
            Some(Json::String(rid)) =>
              assert_true(rid.has_prefix("req_") && rid.length() == 30)
            _ => fail("request_id missing")
          }
          match po.get("inputs_hash") {
            Some(Json::String(ih)) => {
              let canonical = "{\"archive_id\":\"arc_TEST\",\"archive_sha256\":\"sha256:abc\",\"corpus_artifact_id\":\"art_TEST\",\"fields\":[" +
                export_fields.map(q).join(",") +
                "],\"format\":\"jsonl\",\"include_provenance\":true,\"input_sha256\":\"inputhash\",\"max_bytes\":1073741824,\"max_documents\":100,\"name\":\"test-dataset\",\"split_bytes\":null}"
              assert_eq(ih, "sha256:" + sha256_hex(@utf8.encode(canonical)))
            }
            _ => fail("inputs_hash missing")
          }
        }
        _ => fail("provenance not object")
      }
    }
    _ => fail("manifest not object")
  }
  let out2 = build_export_dataset(
    records, params, "in.jsonl", "out.jsonl", "manifest.json", "inputhash", 1700000000123UL,
  )
  assert_eq(out2.manifest_json, out.manifest_json)
  assert_eq(out2.parts[0].sha256, out.parts[0].sha256)
  let sj = @json.parse(out.summary_json) catch { _ => fail("summary invalid") }
  match sj {
    Json::Object(s) => {
      assert_eq(s.get("ok"), Some(Json::boolean(true)))
      assert_true(s.contains("dataset"))
    }
    _ => fail("summary not object")
  }
  let subset = {
    ..params,
    fields: ["record_id", "url", "text"],
    include_provenance: false,
  }
  let sub = build_export_dataset(
    records, subset, "in.jsonl", "sub.jsonl", "sub-manifest.json", "inputhash", 1700000000123UL,
  )
  let sub_line = @utf8.decode(sub.parts[0].bytes).split("\n").to_array()[0]
  let sub_json = @json.parse(sub_line) catch {
    _ => fail("subset line invalid")
  }
  match sub_json {
    Json::Object(o) => {
      assert_eq(o.length(), 3)
      assert_false(o.contains("_provenance"))
    }
    _ => fail("subset line not object")
  }
  let gz_params = { ..params, format: "jsonl.gz", }
  let gz = build_export_dataset(
    records, gz_params, "in.jsonl", "out.jsonl.gz", "manifest.json", "inputhash",
    1700000000123UL,
  )
  let gzb = gz.parts[0].bytes
  assert_eq(gzb[0], b'\x1f')
  assert_eq(gzb[1], b'\x8b')
  let decompressed = @gzip.decompress(gzb[:]).unwrap()
  assert_eq(@utf8.decode(decompressed), text)
  let line_len = @utf8.encode(
      export_record_line(
        records[0],
        params,
        "2023-11-14T22:13:20.123Z",
        @warc.library_version(),
      ),
    )
    .length()
    .to_int64()
  let split_params = { ..params, split_bytes: Some(line_len + 1L), }
  let split = build_export_dataset(
    records, split_params, "in.jsonl", "parts", "manifest.json", "inputhash", 1700000000123UL,
  )
  assert_eq(split.parts.length(), 2)
  assert_eq(split.parts[0].filename, "part-00001.jsonl")
  assert_eq(split.parts[1].filename, "part-00002.jsonl")
  assert_eq(split.parts[0].path, "parts/part-00001.jsonl")
  assert_eq(split.parts[0].documents + split.parts[1].documents, 2)
  assert_true(split.parts[0].size_bytes.to_int64() <= line_len + 1L)
  assert_true(split.parts[1].size_bytes.to_int64() <= line_len + 1L)
  let too_many = { ..params, max_documents: 1, }
  let err1 = try {
    ignore(
      build_export_dataset(
        records, too_many, "in.jsonl", "out.jsonl", "manifest.json", "inputhash",
        1700000000123UL,
      ),
    )
    "ok"
  } catch {
    Data(m) => m
    _ => "other"
  }
  assert_true(err1.contains("max-documents"))
  let too_big = { ..params, max_bytes: 10L, }
  let err2 = try {
    ignore(
      build_export_dataset(
        records, too_big, "in.jsonl", "out.jsonl", "manifest.json", "inputhash",
        1700000000123UL,
      ),
    )
    "ok"
  } catch {
    Data(m) => m
    _ => "other"
  }
  assert_true(err2.contains("max-bytes"))
  let bad_split = { ..params, split_bytes: Some(10L), }
  let err3 = try {
    ignore(
      build_export_dataset(
        records, bad_split, "in.jsonl", "out.jsonl", "manifest.json", "inputhash",
        1700000000123UL,
      ),
    )
    "ok"
  } catch {
    Data(m) => m
    _ => "other"
  }
  assert_true(err3.contains("split-bytes"))
}

///|
test "v09 options: parse_options accepts new flags and reject enforces scope" {
  let s = parse_options([
    "a.warc", "--url", "https://example.org/", "--timestamp", "20261224000000", "--max-body-bytes",
    "4096", "--body-encoding", "base64", "--no-body", "--archive-id", "arc_TEST",
    "--json",
  ])
  assert_eq(s.url, Some("https://example.org/"))
  assert_eq(s.timestamp, Some("20261224000000"))
  assert_eq(s.max_body_bytes, Some(4096L))
  assert_eq(s.body_encoding, Some("base64"))
  assert_true(s.no_body)
  assert_eq(s.archive_id, Some("arc_TEST"))
  let d = parse_options([
    "c.jsonl", "--method", "simhash", "--simhash-max-hamming", "4", "--minhash-threshold",
    "0.9", "--keep", "longest", "--preview-clusters", "5", "--max-documents", "10",
    "-o", "out.jsonl", "--report", "r.json",
  ])
  assert_eq(d.dedup_method, Some("simhash"))
  assert_eq(d.simhash_max_hamming, Some(4))
  assert_eq(d.minhash_threshold, Some(0.9))
  assert_eq(d.keep, Some("longest"))
  assert_eq(d.preview_clusters, Some(5))
  assert_eq(d.max_documents, Some(10))
  assert_eq(d.report, Some("r.json"))
  let q = parse_options([
    "c.jsonl", "--preview-examples", "3", "--max-documents", "20", "-o", "q.json",
    "--json",
  ])
  assert_eq(q.preview_examples, Some(3))
  assert_eq(q.max_documents, Some(20))
  let e = parse_options([
    "c.jsonl", "--format", "jsonl.gz", "--fields", "record_id,url,text", "--include-provenance",
    "--split-bytes", "1048576", "--name", "ds", "--max-bytes", "2048", "--archive-id",
    "arc_TEST", "--archive-sha256", "sha256:abc", "--corpus-artifact-id", "art_TEST",
    "-o", "out", "--manifest", "m.json", "--json",
  ])
  assert_eq(e.format, Some("jsonl.gz"))
  assert_eq(e.fields, Some("record_id,url,text"))
  assert_true(e.include_provenance)
  assert_true(e.provenance_flag)
  assert_false(e.no_provenance)
  assert_eq(e.split_bytes, Some(1048576L))
  assert_eq(e.name, Some("ds"))
  assert_eq(e.max_bytes, Some(2048L))
  assert_eq(e.archive_sha256, Some("sha256:abc"))
  assert_eq(e.corpus_artifact_id, Some("art_TEST"))
  let np = parse_options(["c.jsonl", "--no-provenance"])
  assert_false(np.include_provenance)
  assert_true(np.no_provenance)
  let bad = try {
    ignore(parse_options(["--offset", "-1"]))
    "ok"
  } catch {
    Usage(m) => m
    _ => "other"
  }
  assert_true(bad.contains("non-negative"))
  let bad2 = try {
    ignore(parse_options(["--minhash-threshold", "0.1"]))
    "ok"
  } catch {
    Usage(m) => m
    _ => "other"
  }
  assert_true(bad2.contains("0.5"))
  let bad3 = try {
    ignore(parse_options(["--simhash-max-hamming", "17"]))
    "ok"
  } catch {
    Usage(m) => m
    _ => "other"
  }
  assert_true(bad3.contains("16"))
  let bad4 = try {
    ignore(parse_options(["--preview-clusters", "101"]))
    "ok"
  } catch {
    Usage(m) => m
    _ => "other"
  }
  assert_true(bad4.contains("100"))
  let bad5 = try {
    ignore(parse_options(["--max-documents", "0"]))
    "ok"
  } catch {
    Usage(m) => m
    _ => "other"
  }
  assert_true(bad5.contains("1"))
  let scoped = try {
    reject(parse_options(["--method", "exact"]), "quality", ["json"])
    "ok"
  } catch {
    Usage(m) => m
    _ => "other"
  }
  assert_eq(scoped, "unsupported option for quality")
  let missing_art = try {
    ignore(
      export_params_from_options(
        parse_options([
          "c.jsonl", "--format", "jsonl", "-o", "x", "--manifest", "m",
        ]),
      ),
    )
    "ok"
  } catch {
    Usage(m) => m
    _ => "other"
  }
  assert_true(missing_art.contains("corpus-artifact-id"))
}

///|
test "v09 logical offsets: plain, single-member gz, revisit resolution" {
  let p1 = v09_http_payload(
    "200 OK",
    [("Content-Type", "text/html")],
    b"<html>one</html>",
  )
  let p2 = v09_http_payload(
    "200 OK",
    [("Content-Type", "text/html")],
    b"<html>two</html>",
  )
  let p3 = v09_http_payload(
    "200 OK",
    [("Content-Type", "text/html")],
    b"<html>three</html>",
  )
  let r1 = @codec.build_response(
    record_id="<urn:uuid:r1>",
    date="2026-12-24T00:00:01Z",
    target_uri="https://example.org/1",
    p1,
  )
  let r2 = @codec.build_response(
    record_id="<urn:uuid:r2>",
    date="2026-12-24T00:00:02Z",
    target_uri="https://example.org/2",
    p2,
  )
  let r3 = @codec.build_response(
    record_id="<urn:uuid:r3>",
    date="2026-12-24T00:00:03Z",
    target_uri="https://example.org/3",
    p3,
  )
  let plain = @warc.parse_archive(@warc.encode_archive([r1, r2, r3])).unwrap()
  let poff = logical_offsets(plain)
  assert_eq(poff, plain.map(rec => rec.offset))
  assert_eq(poff[0], 0L)
  assert_true(poff[1] > 0L && poff[2] > poff[1])
  let gz_bytes = @gzip.compress(@warc.encode_archive([r1, r2, r3]))
  let gz = @warc.parse_archive_gz(gz_bytes).unwrap()
  assert_eq(gz.length(), 3)
  assert_eq(gz[0].offset, gz[1].offset)
  assert_eq(gz[0].record_length, gz[1].record_length)
  let goff = logical_offsets(gz)
  assert_true(goff[0] != goff[1] && goff[1] != goff[2])
  let ids = goff.mapi(fn(i, o) {
    snapshot_id_for("arc_TEST", o, gz[i].logical_length)
  })
  assert_true(ids[0] != ids[1] && ids[1] != ids[2])
  let mut q = v09_query(None)
  q = { ..q, snapshot_id: Some(ids[1]), archive_id: Some("arc_TEST"), }
  let (idx, picked) = select_snapshot_record(gz, goff, q) catch {
    _ => fail("select gz")
  }
  assert_eq(idx, 1)
  assert_eq(picked.header.record_id(), Some("<urn:uuid:r2>"))
  let info = snapshot_info_from_record(
    picked,
    "single.warc.gz",
    q,
    logical_offset=goff[1],
  ) catch {
    _ => fail("info gz")
  }
  assert_eq(info.offset, goff[1])
  assert_eq(info.length, gz[1].logical_length)
  assert_eq(info.snapshot_id, Some(ids[1]))
  assert_eq(info.body.unwrap().data, "<html>two</html>")
  let pd = @digest.format_warc_digest_sha256(b"<html>one</html>")
  let rev = @codec.build_revisit(
    record_id="<urn:uuid:rev>",
    date="2026-12-24T00:00:04Z",
    target_uri="https://example.org/1",
    profile="http://netpreserve.org/warc/1.1/revisit/identical-payload-digest",
    payload_digest=pd,
    refers_to="<urn:uuid:r1>",
  )
  let records = @warc.parse_archive(@warc.encode_archive([r1, r2, rev])).unwrap()
  let offsets = logical_offsets(records)
  let (ridx, rrec) = select_snapshot_record(
    records,
    offsets,
    v09_query(Some("https://example.org/1")),
  ) catch {
    _ => fail("select revisit")
  }
  assert_eq(ridx, 2)
  assert_eq(rrec.header.record_id(), Some("<urn:uuid:rev>"))
  let payload = resolve_revisit_payload(records, ridx) catch {
    _ => fail("resolve revisit")
  }
  assert_eq(payload.header.record_id(), Some("<urn:uuid:r1>"))
  let rinfo = snapshot_info_from_record(
    rrec,
    "revisit.warc",
    v09_query(Some("https://example.org/1")),
    logical_offset=offsets[ridx],
    payload_rec=payload,
  ) catch {
    _ => fail("revisit info")
  }
  assert_eq(rinfo.record_type, "revisit")
  assert_eq(rinfo.http_status, Some(200))
  assert_eq(rinfo.body.unwrap().data, "<html>one</html>")
  assert_eq(rinfo.offset, offsets[ridx])
  let bad_rev = @codec.build_revisit(
    record_id="<urn:uuid:rev-bad>",
    date="2026-12-24T00:00:05Z",
    target_uri="https://example.org/missing",
    profile="http://netpreserve.org/warc/1.1/revisit/identical-payload-digest",
    payload_digest=pd,
    refers_to="<urn:uuid:missing>",
  )
  let bad_records = [r1, bad_rev]
  let bad_err = try {
    ignore(resolve_revisit_payload(bad_records, 1))
    "ok"
  } catch {
    Data(m) => m
    _ => "other"
  }
  assert_true(bad_err.contains("could not be resolved"))
}

///|
fn v09_range_result(
  status : Int32,
  content_range : String?,
  content_encoding : String?,
  body : Bytes,
) -> HttpRangeResult {
  { status, content_range, content_encoding, body, }
}

///|
fn v09_cli_error(f : () -> Unit raise CliError) -> (String, Int32) {
  try {
    f()
    ("ok", 0)
  } catch {
    err => (error_message(err), error_exit_code(err))
  }
}

///|
async fn v09_fake_fetch_tick(url : String) -> Unit raise CliError {
  @async.sleep(0)
  if url.is_empty() {
    raise Io("unexpected empty fetch url")
  }
}

///|
test "replay: parse_content_range_total accepts valid totals" {
  assert_eq(parse_content_range_total("bytes 0-0/56112"), Some(56112L))
  assert_eq(parse_content_range_total("bytes 100-199/2048"), Some(2048L))
  assert_eq(parse_content_range_total("  bytes 0-0/123  "), Some(123L))
  assert_eq(parse_content_range_total("bytes 0-0/1"), Some(1L))
  assert_eq(parse_content_range_total("bytes 0-0/ 12"), Some(12L))
  assert_eq(
    parse_content_range_total("bytes 0-0/9223372036854775807"),
    Some(9223372036854775807L),
  )
}

///|
test "replay: parse_content_range_total rejects malformed values" {
  let bads = [
    "", "bytes", "bytes 0-0", "bytes 0-0/", "bytes 0-0/*", "bytes 0-0/0", "bytes 0-0/-1",
    "bytes 0-0/abc", "bytes 0-0/12x", "bytes 0-0/ 12 34", "items 0-0/100", "bytes 0-0/9223372036854775808",
  ]
  for bad in bads {
    assert_eq(parse_content_range_total(bad), None)
  }
}

///|
test "replay: resolve_redirect_url resolves absolute and relative locations" {
  let base = "https://example.org/a/b/archive.wacz?x=1#frag"
  let cases : Array[(String, String)] = [
    ("https://cdn.example.net/w.wacz", "https://cdn.example.net/w.wacz"),
    ("http://cdn.example.net/w.wacz", "http://cdn.example.net/w.wacz"),
    ("//cdn.example.net/w.wacz", "https://cdn.example.net/w.wacz"),
    ("/other/w.wacz", "https://example.org/other/w.wacz"),
    ("moved.wacz", "https://example.org/a/b/moved.wacz"),
    ("../up.wacz", "https://example.org/a/b/../up.wacz"),
    ("  /trimmed.wacz  ", "https://example.org/trimmed.wacz"),
  ]
  for c in cases {
    assert_eq(resolve_redirect_url(base, c.0), c.1)
  }
  assert_eq(
    resolve_redirect_url("http://example.org/a/b.wacz", "/c.wacz"),
    "http://example.org/c.wacz",
  )
  assert_eq(
    resolve_redirect_url(
      "http://example.org/a/b.wacz", "//cdn.example.net/w.wacz",
    ),
    "http://cdn.example.net/w.wacz",
  )
  assert_eq(
    resolve_redirect_url("https://example.org/a/b/", "c.wacz"),
    "https://example.org/a/b/c.wacz",
  )
  assert_eq(
    resolve_redirect_url("https://example.org", "moved.wacz"),
    "https://example.org/moved.wacz",
  )
  assert_eq(
    resolve_redirect_url("https://example.org?x=1", "moved.wacz"),
    "https://example.org/moved.wacz",
  )
}

///|
test "replay: redirect_next_url follows redirect statuses only" {
  for status in [301, 302, 303, 307, 308] {
    assert_eq(
      redirect_next_url("https://example.org/a.wacz", status, Some("/b.wacz")),
      Some("https://example.org/b.wacz"),
    )
  }
  for status in [200, 204, 206, 304, 404, 500] {
    assert_eq(
      redirect_next_url("https://example.org/a.wacz", status, Some("/b.wacz")),
      None,
    )
  }
}

///|
test "replay: redirect without Location raises Io with exit code 2" {
  let (msg, code) = v09_cli_error(fn() raise CliError {
    ignore(redirect_next_url("https://example.org/a.wacz", 302, None))
  })
  assert_eq(
    msg, "HTTP 302 redirect without Location header for 'https://example.org/a.wacz'",
  )
  assert_eq(code, 2)
}

///|
async test "replay: follow_redirects returns non-redirect response" {
  let visited : Array[String] = []
  let res = follow_redirects("https://example.org/a.wacz", async fn(
    url,
  ) raise CliError {
    v09_fake_fetch_tick(url)
    visited.push(url)
    (206, None, v09_range_result(206, Some("bytes 0-0/10"), None, b"x"))
  })
  assert_eq(res.status, 206)
  assert_eq(res.body, b"x")
  assert_eq(visited, ["https://example.org/a.wacz"])
}

///|
async test "replay: follow_redirects resolves relative and absolute hops" {
  let visited : Array[String] = []
  let res = follow_redirects("https://example.org/a/b.wacz", async fn(
    url,
  ) raise CliError {
    v09_fake_fetch_tick(url)
    visited.push(url)
    if visited.length() == 1 {
      (302, Some("/c/d.wacz"), v09_range_result(302, None, None, b""))
    } else if visited.length() == 2 {
      (
        301,
        Some("https://cdn.example.net/final.wacz"),
        v09_range_result(301, None, None, b""),
      )
    } else {
      (206, None, v09_range_result(206, Some("bytes 0-0/4"), None, b"body"))
    }
  })
  assert_eq(res.status, 206)
  assert_eq(res.body, b"body")
  assert_eq(visited, [
    "https://example.org/a/b.wacz", "https://example.org/c/d.wacz", "https://cdn.example.net/final.wacz",
  ])
}

///|
async test "replay: follow_redirects allows up to five redirects" {
  let visited : Array[String] = []
  let res = follow_redirects("https://example.org/start.wacz", async fn(
    url,
  ) raise CliError {
    v09_fake_fetch_tick(url)
    visited.push(url)
    if visited.length() <= 5 {
      (
        307,
        Some("/hop-\{visited.length()}"),
        v09_range_result(307, None, None, b""),
      )
    } else {
      (206, None, v09_range_result(206, Some("bytes 0-0/2"), None, b"ok"))
    }
  })
  assert_eq(res.status, 206)
  assert_eq(res.body, b"ok")
  assert_eq(visited.length(), 6)
  assert_eq(visited[0], "https://example.org/start.wacz")
  assert_eq(visited[5], "https://example.org/hop-5")
}

///|
async test "replay: follow_redirects enforces redirect hop limit" {
  let visited : Array[String] = []
  let (msg, code) = try {
    ignore(
      follow_redirects("https://example.org/start.wacz", async fn(
        url,
      ) raise CliError {
        v09_fake_fetch_tick(url)
        visited.push(url)
        (
          302,
          Some("/hop-\{visited.length()}"),
          v09_range_result(302, None, None, b""),
        )
      }),
    )
    ("ok", 0)
  } catch {
    err => (error_message(err), error_exit_code(err))
  }
  assert_eq(msg, "too many HTTP redirects for 'https://example.org/start.wacz'")
  assert_eq(code, 2)
  assert_eq(visited.length(), max_redirect_hops)
  assert_eq(visited[0], "https://example.org/start.wacz")
  assert_eq(visited[1], "https://example.org/hop-1")
  assert_eq(visited[max_redirect_hops - 1], "https://example.org/hop-5")
}

///|
async test "replay: follow_redirects rejects redirect without Location" {
  let (msg, code) = try {
    ignore(
      follow_redirects("https://example.org/a.wacz", async fn(
        url,
      ) raise CliError {
        v09_fake_fetch_tick(url)
        (302, None, v09_range_result(302, None, None, b""))
      }),
    )
    ("ok", 0)
  } catch {
    err => (error_message(err), error_exit_code(err))
  }
  assert_eq(
    msg, "HTTP 302 redirect without Location header for 'https://example.org/a.wacz'",
  )
  assert_eq(code, 2)
}

///|
test "replay: content_range_total validates header presence and format" {
  assert_eq(
    content_range_total("https://example.org/a.wacz", Some("bytes 0-0/100")),
    100L,
  )
  let (msg, code) = v09_cli_error(fn() raise CliError {
    ignore(content_range_total("https://example.org/a.wacz", None))
  })
  assert_eq(
    msg, "missing Content-Range header from 'https://example.org/a.wacz' (server must return 206 with Content-Range)",
  )
  assert_eq(code, 2)
  let (msg2, code2) = v09_cli_error(fn() raise CliError {
    ignore(
      content_range_total("https://example.org/a.wacz", Some("bytes 0-0/*")),
    )
  })
  assert_eq(
    msg2, "invalid Content-Range header from 'https://example.org/a.wacz': 'bytes 0-0/*'",
  )
  assert_eq(code2, 2)
}

///|
test "replay: validate_probe_response reports 200 and other statuses" {
  validate_probe_response(
    "https://example.org/a.wacz",
    v09_range_result(206, Some("bytes 0-0/10"), None, b"x"),
  )
  let (msg, code) = v09_cli_error(fn() raise CliError {
    validate_probe_response(
      "https://example.org/a.wacz",
      v09_range_result(200, None, None, b""),
    )
  })
  assert_eq(
    msg, "server does not support HTTP Range requests for 'https://example.org/a.wacz' (returned HTTP 200 instead of 206 Partial Content)",
  )
  assert_eq(code, 2)
  let (msg2, code2) = v09_cli_error(fn() raise CliError {
    validate_probe_response(
      "https://example.org/a.wacz",
      v09_range_result(404, None, None, b""),
    )
  })
  assert_eq(
    msg2, "HTTP 404 for 'https://example.org/a.wacz' (expected 206 Partial Content)",
  )
  assert_eq(code2, 2)
}

///|
test "replay: validate_range_response checks status, encoding, and length" {
  let range : @zip.ByteRange = { start: 10L, end_inclusive: 13L, }
  validate_range_response(
    "https://example.org/a.wacz",
    range,
    v09_range_result(206, Some("bytes 10-13/100"), Some("identity"), b"abcd"),
  )
  let (msg, code) = v09_cli_error(fn() raise CliError {
    validate_range_response(
      "https://example.org/a.wacz",
      range,
      v09_range_result(200, None, None, b"abcd"),
    )
  })
  assert_eq(
    msg, "expected HTTP 206 Partial Content for range 10-13, got HTTP 200 from 'https://example.org/a.wacz'",
  )
  assert_eq(code, 2)
  let (msg2, code2) = v09_cli_error(fn() raise CliError {
    validate_range_response(
      "https://example.org/a.wacz",
      range,
      v09_range_result(206, Some("bytes 10-13/100"), Some("gzip"), b"abcd"),
    )
  })
  assert_eq(
    msg2, "server applied Content-Encoding 'gzip' to a 206 range response from 'https://example.org/a.wacz'; byte ranges must be served identity-encoded",
  )
  assert_eq(code2, 2)
  let (msg3, code3) = v09_cli_error(fn() raise CliError {
    validate_range_response(
      "https://example.org/a.wacz",
      range,
      v09_range_result(206, Some("bytes 10-13/100"), None, b"ab"),
    )
  })
  assert_eq(
    msg3, "range response length mismatch from 'https://example.org/a.wacz': expected 4 bytes, got 2",
  )
  assert_eq(code3, 2)
}

///|
test "replay: timestamp prefers --timestamp over --date" {
  let date_only = parse_options([
    "https://example.org/a.wacz", "--date", "20261204080000",
  ])
  assert_eq(replay_timestamp(date_only), Some("20261204080000"))
  let ts_only = parse_options([
    "https://example.org/a.wacz", "--timestamp=20260101000000",
  ])
  assert_eq(replay_timestamp(ts_only), Some("20260101000000"))
  let both = parse_options([
    "https://example.org/a.wacz", "--date", "20261204080000", "--timestamp", "20260101000000",
  ])
  assert_eq(replay_timestamp(both), Some("20260101000000"))
  let both_rev = parse_options([
    "https://example.org/a.wacz", "--timestamp", "20260101000000", "--date=20261204080000",
  ])
  assert_eq(replay_timestamp(both_rev), Some("20260101000000"))
  let neither = parse_options(["https://example.org/a.wacz"])
  assert_eq(replay_timestamp(neither), None)
}

///|
test "replay: --tail-bytes accepts positive integers" {
  let o = parse_options(["https://example.org/a.wacz", "--tail-bytes", "2048"])
  assert_eq(o.tail_bytes, Some(2048L))
  let inline = parse_options(["https://example.org/a.wacz", "--tail-bytes=4096"])
  assert_eq(inline.tail_bytes, Some(4096L))
  let padded = parse_options([
    "https://example.org/a.wacz", "--tail-bytes", " 1 ",
  ])
  assert_eq(padded.tail_bytes, Some(1L))
  let max = parse_options([
    "https://example.org/a.wacz", "--tail-bytes", "9223372036854775807",
  ])
  assert_eq(max.tail_bytes, Some(9223372036854775807L))
}

///|
test "replay: --tail-bytes rejects non-positive and malformed values" {
  for bad in ["0", "-1", "abc", "", "1.5", " 0 ", "9223372036854775808"] {
    assert_eq(
      wb20_parse_err(["https://example.org/a.wacz", "--tail-bytes", bad]),
      "--tail-bytes requires a positive integer, got '\{bad}'",
    )
  }
  assert_eq(
    wb20_parse_err(["https://example.org/a.wacz", "--tail-bytes"]),
    "--tail-bytes requires a value",
  )
  assert_eq(
    wb20_parse_err(["https://example.org/a.wacz", "--tail-bytes", "--json"]),
    "--tail-bytes requires a positive integer, got '--json'",
  )
}

///|
test "replay: options accept --url, --json, -o and reject unknown options" {
  let o = parse_options([
    "https://example.org/a.wacz", "--url", "https://example.org/page", "--json",
    "-o", "body.bin",
  ])
  assert_eq(o.positionals, ["https://example.org/a.wacz"])
  assert_eq(o.url, Some("https://example.org/page"))
  assert_eq((o.json, o.output), (true, Some("body.bin")))
  let o2 = parse_options(["https://example.org/a.wacz", "--output=out.bin"])
  assert_eq(o2.output, Some("out.bin"))
  assert_eq(wb20_parse_err(["--bogus"]), "unknown option '--bogus'")
  assert_eq(
    wb20_parse_err(["https://example.org/a.wacz", "--url"]),
    "--url requires a value",
  )
}

///|
test "replay: reject enforces replay option allowlist" {
  let allowed = ["json", "output", "url", "date", "timestamp", "tail-bytes"]
  let ok = parse_options([
    "https://example.org/a.wacz", "--json", "--date", "20261204080000",
  ])
  reject(ok, "replay", allowed)
  let bad = parse_options(["https://example.org/a.wacz", "--format", "cdx11"])
  let (msg, code) = v09_cli_error(fn() raise CliError {
    reject(bad, "replay", allowed)
  })
  assert_eq(msg, "unsupported option for replay")
  assert_eq(code, 2)
}

///|
test "replay: error exit codes map Usage/Io to 2 and Data to 1" {
  assert_eq(error_exit_code(Usage("u")), 2)
  assert_eq(error_exit_code(Io("i")), 2)
  assert_eq(error_exit_code(Data("d")), 1)
  assert_eq(error_message(Usage("u")), "u")
  assert_eq(error_message(Io("i")), "i")
  assert_eq(error_message(Data("d")), "d")
}
