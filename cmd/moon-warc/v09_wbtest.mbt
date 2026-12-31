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
test "v09 snapshot_id: known vectors match MCP snapshotIdFor" {
  let vectors : Array[(String, Int64, Int64, String)] = [
    ("arc_TEST", 0L, 454L, "snap_95X1KF613W0F3GYF0G5JPT14P0"),
    ("arc_TEST", 100L, 120L, "snap_FX7V34NXJ5J4NEC43BYGV7GDSR"),
    ("arc_TEST", 0L, 0L, "snap_V10EGQR59EWC88PHKTHSYASM44"),
    (
      "arc_01J0000000000000000000000", 123456789L, 987654321L, "snap_ZRKJ8W7MQ7FN37AWYRD8HTX3MG",
    ),
    ("sample", 765L, 1046L, "snap_FN6KEPSQ2NM06KZ8N421MZ4M5G"),
  ]
  for v in vectors {
    assert_eq(snapshot_id_for(v.0, v.1, v.2), v.3)
  }
}

///|
#cfg(any(target="native", target="wasm"))
fn v09_wacz_resource_entry(
  name : String,
  path : String,
  data : Bytes,
) -> String {
  let hash = "sha256:" + @digest.hex_encode(@digest.sha256(data))
  "{\"name\":" +
  q(name) +
  ",\"path\":" +
  q(path) +
  ",\"hash\":" +
  q(hash) +
  ",\"bytes\":" +
  data.length().to_string() +
  "}"
}

///|
#cfg(any(target="native", target="wasm"))
fn v09_multi_member_wacz(
  members : Array[(String, Array[@codec.WarcRecord])],
) -> Bytes {
  let resources : Array[String] = []
  let entries : Array[(String, Bytes)] = []
  let cdx_parts : Array[String] = []
  for item in members {
    let name = item.0
    let gz = @warc.encode_archive_gz(item.1)
    let parsed = @warc.parse_archive_gz(gz).unwrap()
    let cdx = @warc.build_cdxj_index(parsed, filename=name).format_all()
    if !cdx.is_empty() {
      cdx_parts.push(cdx)
    }
    let path = "archive/" + name
    resources.push(v09_wacz_resource_entry(name, path, gz))
    entries.push((path, gz))
  }
  let cdxj_text = if cdx_parts.is_empty() {
    ""
  } else {
    cdx_parts.join("\n") + "\n"
  }
  let cdxj_bytes = @utf8.encode(cdxj_text)
  let pages_bytes = @utf8.encode(
    "{\"format\":\"json-pages-1.0\",\"id\":\"pages\",\"title\":\"All Pages\"}\n",
  )
  resources.push(
    v09_wacz_resource_entry("index.cdxj", "indexes/index.cdxj", cdxj_bytes),
  )
  resources.push(
    v09_wacz_resource_entry("pages.jsonl", "pages/pages.jsonl", pages_bytes),
  )
  entries.push(("indexes/index.cdxj", cdxj_bytes))
  entries.push(("pages/pages.jsonl", pages_bytes))
  let dp = "{\"profile\":\"data-package\",\"wacz_version\":\"1.1.1\",\"title\":\"Multi Member\"," +
    "\"resources\":[" +
    resources.join(",") +
    "]}"
  let dp_bytes = @utf8.encode(dp)
  let dd = "{\"path\":\"datapackage.json\",\"hash\":" +
    q("sha256:" + @digest.hex_encode(@digest.sha256(dp_bytes))) +
    "}"
  entries.push(("datapackage.json", dp_bytes))
  entries.push(("datapackage-digest.json", @utf8.encode(dd)))
  let inputs : Array[@zip.ZipInputEntry] = []
  for e in entries {
    inputs.push(@zip.ZipInputEntry::new(e.0, e.1))
  }
  @zip.encode_store_zip(inputs).unwrap()
}

///|
#cfg(any(target="native", target="wasm"))
async test "index --format jsonl requires non-empty archive-id" {
  let dir = @fs.tmpdir(prefix="moon-warc-index")
  defer @fs.remove(dir, recursive=true)
  let warc = dir + "/in.warc"
  write_file_bytes(warc, @warc.sample_archive_bytes())
  let missing = try {
    ignore(run_cli(["index", warc, "--format", "jsonl"]))
    "ok"
  } catch {
    Usage(m) => m
    _ => "other"
  }
  assert_eq(missing, "index --format jsonl requires --archive-id <id>")
  for aid in ["", "   "] {
    let empty = try {
      ignore(run_cli(["index", warc, "--format", "jsonl", "--archive-id", aid]))
      "ok"
    } catch {
      Usage(m) => m
      _ => "other"
    }
    assert_eq(empty, "index --format jsonl requires a non-empty --archive-id")
  }
}

///|
#cfg(any(target="native", target="wasm"))
async test "index --format jsonl concatenates multi-member WACZ logical offsets" {
  let dir = @fs.tmpdir(prefix="moon-warc-index")
  defer @fs.remove(dir, recursive=true)
  let rec_a1 = @codec.build_response(
    record_id="<urn:uuid:a1>",
    date="2026-12-24T00:00:01Z",
    target_uri="https://example.org/a1",
    v09_http_payload(
      "200 OK",
      [("Content-Type", "text/html")],
      b"<html>a1</html>",
    ),
  )
  let rec_a2 = @codec.build_response(
    record_id="<urn:uuid:a2>",
    date="2026-12-24T00:00:02Z",
    target_uri="https://example.org/a2",
    v09_http_payload(
      "200 OK",
      [("Content-Type", "text/html")],
      b"<html>a2</html>",
    ),
  )
  let rec_b1 = @codec.build_response(
    record_id="<urn:uuid:b1>",
    date="2026-12-24T00:00:03Z",
    target_uri="https://example.org/b1",
    v09_http_payload(
      "200 OK",
      [("Content-Type", "text/html")],
      b"<html>b1</html>",
    ),
  )
  let wacz = dir + "/multi.wacz"
  write_file_bytes(
    wacz,
    v09_multi_member_wacz([
      ("part-a.warc.gz", [rec_a1, rec_a2]),
      ("part-b.warc.gz", [rec_b1]),
    ]),
  )
  let out = dir + "/index.jsonl"
  let code = run_cli([
    "index", wacz, "--format", "jsonl", "--archive-id", "arc_TEST", "-o", out,
  ])
  assert_eq(code, 0)
  let text = @utf8.decode(read_file_bytes(out))
  assert_true(text.has_suffix("\n"))
  assert_false(text.has_suffix("\n\n"))
  let lines = text.split("\n").filter(fn(l) { !l.is_empty() }).collect()
  assert_eq(lines.length(), 3)
  let expected_files = ["part-a.warc.gz", "part-a.warc.gz", "part-b.warc.gz"]
  let offsets : Array[Int64] = []
  let lengths : Array[Int64] = []
  let mut expected_offset = 0L
  for i, line in lines {
    let parsed = @json.parse(line) catch { _ => fail("invalid jsonl line") }
    let fields = match parsed {
      Json::Object(m) => m
      _ => fail("jsonl line is not an object")
    }
    let offset = jint64_opt(fields, "offset").unwrap()
    let length = jint64_opt(fields, "length").unwrap()
    assert_eq(offset, expected_offset)
    assert_eq(
      jstr_opt(fields, "snapshot_id"),
      Some(snapshot_id_for("arc_TEST", offset, length)),
    )
    assert_eq(jstr_opt(fields, "filename"), Some(expected_files[i]))
    offsets.push(offset)
    lengths.push(length)
    expected_offset += length
  }
  assert_eq(offsets[0], 0L)
  assert_eq(offsets[1], lengths[0])
  assert_eq(offsets[2], lengths[0] + lengths[1])
  assert_true(offsets[2] > offsets[1])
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
fn v09_export_usage(args : Array[String]) -> String {
  try {
    ignore(export_params_from_options(parse_options(args)))
    "ok"
  } catch {
    Usage(m) => m
    _ => "other"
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
fn v09_export_opts_usage(o : Options) -> String {
  try {
    ignore(export_params_from_options(o))
    "ok"
  } catch {
    Usage(m) => m
    _ => "other"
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

///|
test "v09 export options: fields, provenance, name, limits, and error messages" {
  let base = ["c.jsonl", "--corpus-artifact-id", "art_TEST"]
  let p = export_params_from_options(parse_options(base))
  assert_eq(p.format, "jsonl.gz")
  assert_eq(p.fields, export_fields)
  assert_eq(p.fields.length(), 17)
  assert_true(p.include_provenance)
  assert_eq(p.split_bytes, None)
  assert_eq(p.name, "dataset")
  assert_eq(p.max_documents, 100000)
  assert_eq(p.max_bytes, 536870912L)
  assert_eq(p.archive_id, None)
  assert_eq(p.archive_sha256, None)
  assert_eq(p.corpus_artifact_id, "art_TEST")
  let subset = export_params_from_options(
    parse_options(base + ["--fields", " text , record_id ,url "]),
  )
  let expected_fields : Array[String] = ["text", "record_id", "url"]
  assert_eq(subset.fields, expected_fields)
  let np = export_params_from_options(parse_options(base + ["--no-provenance"]))
  assert_false(np.include_provenance)
  let ip = export_params_from_options(
    parse_options(base + ["--include-provenance"]),
  )
  assert_true(ip.include_provenance)
  let n64 = "a".repeat(64)
  assert_eq(
    export_params_from_options(parse_options(base + ["--name", n64])).name,
    n64,
  )
  assert_eq(
    export_params_from_options(parse_options(base + ["--name", "A.b_c-9"])).name,
    "A.b_c-9",
  )
  let lo = export_params_from_options(
    parse_options(base + ["--max-documents", "1", "--max-bytes", "1"]),
  )
  assert_eq(lo.max_documents, 1)
  assert_eq(lo.max_bytes, 1L)
  let hi = export_params_from_options(
    parse_options(
      base +
      [
        "--max-documents", "1000000", "--max-bytes", "1073741824", "--split-bytes",
        "1073741824",
      ],
    ),
  )
  assert_eq(hi.max_documents, 1000000)
  assert_eq(hi.max_bytes, 1073741824L)
  assert_eq(hi.split_bytes, Some(1073741824L))
  let split_eq = export_params_from_options(
    parse_options(base + ["--max-bytes", "1048576", "--split-bytes", "1048576"]),
  )
  assert_eq(split_eq.split_bytes, Some(1048576L))
  let archived = export_params_from_options(
    parse_options(
      base + ["--archive-id", "arc_TEST", "--archive-sha256", "sha256:abc"],
    ),
  )
  assert_eq(archived.archive_id, Some("arc_TEST"))
  assert_eq(archived.archive_sha256, Some("sha256:abc"))
  let cases : Array[(Array[String], String)] = [
    (["--format", "xml"], "--format must be jsonl or jsonl.gz"),
    (["--fields", "bogus"], "unknown export field 'bogus'"),
    (["--fields", "record_id,record_id"], "duplicate export field 'record_id'"),
    (["--fields", ""], "--fields requires a comma-separated list"),
    (["--fields", "record_id,"], "--fields requires a comma-separated list"),
    (["--fields", " , "], "--fields requires a comma-separated list"),
    (["--name", ""], "--name must be 1-64 characters"),
    (["--name", "a".repeat(65)], "--name must be 1-64 characters"),
    (["--name", "bad name"], "--name must be 1-64 characters"),
    (["--name", "bad/name"], "--name must be 1-64 characters"),
    (
      ["--max-documents", "0"],
      "--max-documents requires an integer in [1, 1000000]",
    ),
    (
      ["--max-documents", "1000001"],
      "--max-documents requires an integer in [1, 1000000]",
    ),
    (["--max-bytes", "0"], "--max-bytes requires a positive integer"),
    (
      ["--max-bytes", "1073741825"],
      "--max-bytes requires an integer in [1, 1073741824]",
    ),
    (
      ["--split-bytes", "1048575"],
      "--split-bytes requires an integer in [1048576, 1073741824]",
    ),
    (
      ["--split-bytes", "1073741825"],
      "--split-bytes requires an integer in [1048576, 1073741824]",
    ),
    (["--split-bytes", "1073741824"], "--split-bytes must be <= --max-bytes"),
    (
      ["--max-bytes", "1048575", "--split-bytes", "1048576"],
      "--split-bytes must be <= --max-bytes",
    ),
    (["--archive-id", "  "], "--archive-id requires a non-empty value"),
    (["--archive-sha256", "  "], "--archive-sha256 requires a non-empty value"),
    (
      ["--corpus-artifact-id", "  "],
      "--corpus-artifact-id requires a non-empty value",
    ),
  ]
  for (extra, expected) in cases {
    let msg = v09_export_usage(base + extra)
    assert_true(msg.contains(expected))
  }
  let unknown = v09_export_usage(base + ["--fields", "bogus"])
  assert_true(unknown.contains("record_id") && unknown.contains("warc_length"))
  let missing = v09_export_usage(["c.jsonl"])
  assert_true(missing.contains("export requires --corpus-artifact-id"))
  let o0 = new_options()
  o0.corpus_artifact_id = Some("art_TEST")
  o0.max_documents = Some(0)
  assert_true(
    v09_export_opts_usage(o0).contains(
      "--max-documents requires an integer in [1, 1000000]",
    ),
  )
  let o1 = new_options()
  o1.corpus_artifact_id = Some("art_TEST")
  o1.max_bytes = Some(0L)
  assert_true(
    v09_export_opts_usage(o1).contains(
      "--max-bytes requires an integer in [1, 1073741824]",
    ),
  )
  let o2 = new_options()
  o2.corpus_artifact_id = Some("art_TEST")
  o2.split_bytes = Some(0L)
  assert_true(
    v09_export_opts_usage(o2).contains(
      "--split-bytes requires an integer in [1048576, 1073741824]",
    ),
  )
  let export_allowed = [
    "json", "output", "manifest", "format", "fields", "include-provenance", "no-provenance",
    "split-bytes", "name", "max-documents", "max-bytes", "archive-id", "archive-sha256",
    "corpus-artifact-id",
  ]
  let scoped = try {
    reject(
      parse_options(["c.jsonl", "--method", "exact"]),
      "export",
      export_allowed,
    )
    "ok"
  } catch {
    Usage(m) => m
    _ => "other"
  }
  assert_eq(scoped, "unsupported option for export")
  for
    flag in [
      ["--fields", "record_id"],
      ["--no-provenance"],
      ["--split-bytes", "1048576"],
      ["--name", "ds"],
      ["--max-bytes", "1024"],
      ["--manifest", "m.json"],
      ["--corpus-artifact-id", "art_TEST"],
    ] {
    let msg = try {
      reject(parse_options(["c.jsonl"] + flag), "quality", [
        "json", "output", "preview-examples", "max-documents",
      ])
      "ok"
    } catch {
      Usage(m) => m
      _ => "other"
    }
    assert_eq(msg, "unsupported option for quality")
  }
}

///|
test "v09 export: field subset order, no-provenance, archive provenance, and manifest stability" {
  let records = v09_export_records() catch { _ => fail("bad test corpus") }
  let base = v09_export_params()
  let subset = {
    ..base,
    fields: ["text", "record_id", "url"],
    include_provenance: false,
  }
  let out = build_export_dataset(
    records, subset, "in.jsonl", "sub.jsonl", "sub-manifest.json", "inputhash", 1700000000123UL,
  )
  let text = @utf8.decode(out.parts[0].bytes)
  let expected = "{\"text\":\"hello world\",\"record_id\":\"e1\",\"url\":\"https://example.org/a\"}\n" +
    "{\"text\":\"second doc\",\"record_id\":\"e2\",\"url\":\"https://example.org/b\"}\n"
  assert_eq(text, expected)
  let mj = @json.parse(out.manifest_json) catch {
    _ => fail("manifest invalid")
  }
  match mj {
    Json::Object(m) => {
      assert_eq(
        m.get("created_at"),
        Some(Json::string("2023-11-14T22:13:20.123Z")),
      )
      assert_eq(m.get("include_provenance"), Some(Json::boolean(false)))
      match m.get("fields") {
        Some(Json::Array(fa)) => {
          assert_eq(fa.length(), 3)
          assert_eq(fa[0], Json::string("text"))
          assert_eq(fa[1], Json::string("record_id"))
          assert_eq(fa[2], Json::string("url"))
        }
        _ => fail("fields not array")
      }
      match m.get("provenance") {
        Some(Json::Object(po)) => {
          let canonical = "{\"archive_id\":\"arc_TEST\",\"archive_sha256\":\"sha256:abc\",\"corpus_artifact_id\":\"art_TEST\",\"fields\":[\"text\",\"record_id\",\"url\"],\"format\":\"jsonl\",\"include_provenance\":false,\"input_sha256\":\"inputhash\",\"max_bytes\":1073741824,\"max_documents\":100,\"name\":\"test-dataset\",\"split_bytes\":null}"
          assert_eq(
            po.get("inputs_hash"),
            Some(Json::string("sha256:" + sha256_hex(@utf8.encode(canonical)))),
          )
          assert_eq(
            po.get("generated_at"),
            Some(Json::string("2023-11-14T22:13:20.123Z")),
          )
          match po.get("request_id") {
            Some(Json::String(rid)) =>
              assert_true(rid.has_prefix("req_") && rid.length() == 30)
            _ => fail("request_id missing")
          }
        }
        _ => fail("provenance not object")
      }
    }
    _ => fail("manifest not object")
  }
  let out2 = build_export_dataset(
    records, subset, "in.jsonl", "sub.jsonl", "sub-manifest.json", "inputhash", 1700000000123UL,
  )
  assert_eq(out2.manifest_json, out.manifest_json)
  assert_eq(out2.summary_json, out.summary_json)
  assert_eq(out2.parts[0].sha256, out.parts[0].sha256)
  assert_eq(out2.parts[0].size_bytes, out.parts[0].size_bytes)
  let out3 = build_export_dataset(
    records, subset, "in.jsonl", "sub.jsonl", "sub-manifest.json", "inputhash", 1700000000124UL,
  )
  assert_true(out3.manifest_json != out.manifest_json)
  assert_true(out3.manifest_json.contains("2023-11-14T22:13:20.124Z"))
  let no_archive = { ..base, archive_id: None, archive_sha256: None, }
  let na = build_export_dataset(
    records, no_archive, "in.jsonl", "na.jsonl", "na-manifest.json", "inputhash",
    1700000000123UL,
  )
  let na_line = @json.parse(
    @utf8.decode(na.parts[0].bytes).split("\n").to_array()[0],
  ) catch {
    _ => fail("na line invalid")
  }
  match na_line {
    Json::Object(o) =>
      match o.get("_provenance") {
        Some(Json::Object(po)) => {
          assert_eq(po.get("archive_id"), Some(Json::null()))
          assert_eq(po.get("archive_sha256"), Some(Json::null()))
          assert_eq(
            po.get("corpus_artifact_id"),
            Some(Json::string("art_TEST")),
          )
        }
        _ => fail("na provenance not object")
      }
    _ => fail("na line not object")
  }
  let namj = @json.parse(na.manifest_json) catch {
    _ => fail("na manifest invalid")
  }
  match namj {
    Json::Object(m) => {
      match m.get("source") {
        Some(Json::Object(so)) => {
          assert_eq(so.get("archive_id"), Some(Json::null()))
          assert_eq(so.get("archive_sha256"), Some(Json::null()))
          assert_eq(
            so.get("corpus_artifact_id"),
            Some(Json::string("art_TEST")),
          )
        }
        _ => fail("na source not object")
      }
      match m.get("provenance") {
        Some(Json::Object(po)) => {
          assert_false(po.contains("archive_id"))
          assert_false(po.contains("archive_sha256"))
        }
        _ => fail("na provenance not object")
      }
    }
    _ => fail("na manifest not object")
  }
  let sparse = parse_corpus_records_from_text(
    "{\"record_id\":\"x\"}\n", "sparse.jsonl",
  ) catch {
    _ => fail("sparse record invalid")
  }
  let missing_field = {
    ..base,
    fields: ["title", "record_id"],
    include_provenance: false,
  }
  let mf = build_export_dataset(
    sparse, missing_field, "in.jsonl", "mf.jsonl", "mf-manifest.json", "inputhash",
    1700000000123UL,
  )
  assert_eq(
    @utf8.decode(mf.parts[0].bytes),
    "{\"title\":null,\"record_id\":\"x\"}\n",
  )
}

///|
test "v09 export: split parts, manifest consistency, 64-part limit, and max-bytes boundaries" {
  let records = v09_export_records() catch { _ => fail("bad test corpus") }
  let base = v09_export_params()
  let line_len = @utf8.encode(
      export_record_line(
        records[0],
        base,
        "2023-11-14T22:13:20.123Z",
        @warc.library_version(),
      ),
    )
    .length()
    .to_int64()
  let split_params = { ..base, split_bytes: Some(line_len + 1L), }
  let split = build_export_dataset(
    records, split_params, "in.jsonl", "parts", "manifest.json", "inputhash", 1700000000123UL,
  )
  assert_eq(split.parts.length(), 2)
  assert_eq(split.parts[0].filename, "part-00001.jsonl")
  assert_eq(split.parts[1].filename, "part-00002.jsonl")
  assert_eq(split.parts[0].path, "parts/part-00001.jsonl")
  assert_eq(split.parts[1].path, "parts/part-00002.jsonl")
  assert_eq(split.parts[0].documents, 1)
  assert_eq(split.parts[1].documents, 1)
  assert_eq(
    split.total_bytes,
    split.parts[0].size_bytes.to_int64() + split.parts[1].size_bytes.to_int64(),
  )
  let smj = @json.parse(split.manifest_json) catch {
    _ => fail("split manifest invalid")
  }
  match smj {
    Json::Object(m) => {
      assert_eq(m.get("documents"), Some(Json::number(2.0)))
      assert_eq(
        m.get("bytes"),
        Some(Json::number(split.total_bytes.to_double())),
      )
      match m.get("parts") {
        Some(Json::Array(pa)) => {
          assert_eq(pa.length(), 2)
          for i, p in split.parts {
            match pa[i] {
              Json::Object(po) => {
                assert_eq(
                  po.get("part"),
                  Some(Json::number(p.part.to_double())),
                )
                assert_eq(po.get("filename"), Some(Json::string(p.filename)))
                assert_eq(
                  po.get("documents"),
                  Some(Json::number(p.documents.to_double())),
                )
                assert_eq(
                  po.get("size_bytes"),
                  Some(Json::number(p.size_bytes.to_double())),
                )
                assert_eq(po.get("sha256"), Some(Json::string(p.sha256)))
                assert_false(po.contains("path"))
                assert_false(po.contains("artifact_id"))
              }
              _ => fail("manifest part not object")
            }
          }
        }
        _ => fail("manifest parts not array")
      }
    }
    _ => fail("split manifest not object")
  }
  let sp0 = @json.parse(
    @utf8.decode(split.parts[0].bytes).split("\n").to_array()[0],
  ) catch {
    _ => fail("split line invalid")
  }
  match sp0 {
    Json::Object(o) => assert_eq(o.get("record_id"), Some(Json::string("e1")))
    _ => fail("split line not object")
  }
  let gz_params = {
    ..base,
    format: "jsonl.gz",
    split_bytes: Some(line_len + 1024L),
  }
  let gz_split = build_export_dataset(
    records, gz_params, "in.jsonl", "gzparts", "gzmanifest.json", "inputhash", 1700000000123UL,
  )
  assert_eq(gz_split.parts.length(), 2)
  assert_eq(gz_split.parts[0].filename, "part-00001.jsonl.gz")
  assert_eq(gz_split.parts[1].filename, "part-00002.jsonl.gz")
  assert_eq(gz_split.parts[0].path, "gzparts/part-00001.jsonl.gz")
  assert_eq(
    @utf8.decode(@gzip.decompress(gz_split.parts[0].bytes[:]).unwrap()),
    export_record_line(
      records[0],
      gz_params,
      "2023-11-14T22:13:20.123Z",
      @warc.library_version(),
    ),
  )
  let gzm = @json.parse(gz_split.manifest_json) catch {
    _ => fail("gz manifest invalid")
  }
  match gzm {
    Json::Object(m) =>
      match m.get("parts") {
        Some(Json::Array(pa)) => {
          assert_eq(pa.length(), 2)
          match pa[0] {
            Json::Object(po) => {
              assert_eq(
                po.get("filename"),
                Some(Json::string("part-00001.jsonl.gz")),
              )
              assert_eq(
                po.get("size_bytes"),
                Some(Json::number(gz_split.parts[0].size_bytes.to_double())),
              )
              assert_eq(
                po.get("sha256"),
                Some(Json::string(gz_split.parts[0].sha256)),
              )
            }
            _ => fail("gz part not object")
          }
        }
        _ => fail("gz parts not array")
      }
    _ => fail("gz manifest not object")
  }
  let big_text = "x".repeat(2000)
  let big_records = parse_corpus_records_from_text(
    "{\"record_id\":\"big\",\"text\":\"" + big_text + "\"}\n",
    "big.jsonl",
  ) catch {
    _ => fail("big record invalid")
  }
  let big_params = {
    ..base,
    format: "jsonl.gz",
    fields: ["record_id", "text"],
    include_provenance: false,
  }
  let big_line_len = @utf8.encode(
      export_record_line(
        big_records[0],
        big_params,
        "2023-11-14T22:13:20.123Z",
        @warc.library_version(),
      ),
    )
    .length()
    .to_int64()
  let near_params = { ..big_params, split_bytes: Some(big_line_len + 512L), }
  let near = build_export_dataset(
    big_records, near_params, "in.jsonl", "near", "near.json", "inputhash", 1700000000123UL,
  )
  assert_eq(near.parts.length(), 1)
  assert_eq(near.parts[0].filename, "part-00001.jsonl.gz")
  assert_true(near.parts[0].size_bytes.to_int64() <= big_line_len + 512L)
  assert_eq(
    @utf8.decode(@gzip.decompress(near.parts[0].bytes[:]).unwrap()),
    export_record_line(
      big_records[0],
      big_params,
      "2023-11-14T22:13:20.123Z",
      @warc.library_version(),
    ),
  )
  let small_records : Array[CorpusRecord] = []
  for i in 0..<64 {
    let line = "{\"record_id\":\"r" +
      pad_int(i.to_int64(), 2) +
      "\",\"text\":\"x\"}"
    let parsed = parse_corpus_records_from_text(line + "\n", "small.jsonl") catch {
      _ => fail("small record invalid")
    }
    small_records.push(parsed[0])
  }
  let small_params = {
    ..base,
    fields: ["record_id", "text"],
    include_provenance: false,
  }
  let small_line_len = @utf8.encode(
      export_record_line(
        small_records[0],
        small_params,
        "2023-11-14T22:13:20.123Z",
        @warc.library_version(),
      ),
    )
    .length()
    .to_int64()
  let exact_params = { ..small_params, split_bytes: Some(small_line_len), }
  let p64 = build_export_dataset(
    small_records, exact_params, "in.jsonl", "p64", "m64.json", "inputhash", 1700000000123UL,
  )
  assert_eq(p64.parts.length(), 64)
  assert_eq(p64.parts[0].filename, "part-00001.jsonl")
  assert_eq(p64.parts[63].filename, "part-00064.jsonl")
  assert_eq(p64.parts[63].part, 64)
  let p64_manifest = @json.parse(p64.manifest_json) catch {
    _ => fail("p64 manifest invalid")
  }
  match p64_manifest {
    Json::Object(m) =>
      match m.get("parts") {
        Some(Json::Array(pa)) => assert_eq(pa.length(), 64)
        _ => fail("p64 parts not array")
      }
    _ => fail("p64 manifest not object")
  }
  let small65 = small_records.copy()
  let extra = parse_corpus_records_from_text(
    "{\"record_id\":\"r64\",\"text\":\"x\"}\n", "small.jsonl",
  ) catch {
    _ => fail("extra record invalid")
  }
  small65.push(extra[0])
  let err65 = try {
    ignore(
      build_export_dataset(
        small65, exact_params, "in.jsonl", "p65", "m65.json", "inputhash", 1700000000123UL,
      ),
    )
    "ok"
  } catch {
    Data(m) => m
    _ => "other"
  }
  assert_true(err65.contains("exceeds 64 parts"))
  assert_true(err65.contains("65"))
  let single = build_export_dataset(
    records, base, "in.jsonl", "out.jsonl", "manifest.json", "inputhash", 1700000000123UL,
  )
  let exact_max = { ..base, max_bytes: single.total_bytes, }
  let ok_max = build_export_dataset(
    records, exact_max, "in.jsonl", "out.jsonl", "manifest.json", "inputhash", 1700000000123UL,
  )
  assert_eq(ok_max.total_bytes, single.total_bytes)
  let under_max = { ..base, max_bytes: single.total_bytes - 1L, }
  let err_under = try {
    ignore(
      build_export_dataset(
        records, under_max, "in.jsonl", "out.jsonl", "manifest.json", "inputhash",
        1700000000123UL,
      ),
    )
    "ok"
  } catch {
    Data(m) => m
    _ => "other"
  }
  assert_true(err_under.contains("exceeding --max-bytes"))
  assert_true(err_under.contains(single.total_bytes.to_string()))
  assert_true(err_under.contains((single.total_bytes - 1L).to_string()))
  let split_exact = { ..split_params, max_bytes: split.total_bytes, }
  let split_ok = build_export_dataset(
    records, split_exact, "in.jsonl", "parts", "manifest.json", "inputhash", 1700000000123UL,
  )
  assert_eq(split_ok.total_bytes, split.total_bytes)
  let split_under = { ..split_params, max_bytes: split.total_bytes - 1L, }
  let err_split = try {
    ignore(
      build_export_dataset(
        records, split_under, "in.jsonl", "parts", "manifest.json", "inputhash",
        1700000000123UL,
      ),
    )
    "ok"
  } catch {
    Data(m) => m
    _ => "other"
  }
  assert_true(err_split.contains("exceeding --max-bytes"))
  let docs_exact = { ..base, max_documents: 2, }
  let docs_ok = build_export_dataset(
    records, docs_exact, "in.jsonl", "out.jsonl", "manifest.json", "inputhash", 1700000000123UL,
  )
  assert_eq(docs_ok.documents, 2)
  let docs_under = { ..base, max_documents: 1, }
  let err_docs = try {
    ignore(
      build_export_dataset(
        records, docs_under, "in.jsonl", "out.jsonl", "manifest.json", "inputhash",
        1700000000123UL,
      ),
    )
    "ok"
  } catch {
    Data(m) => m
    _ => "other"
  }
  assert_true(err_docs.contains("max-documents"))
  let empty_records : Array[CorpusRecord] = []
  let empty_split = build_export_dataset(
    empty_records, split_params, "in.jsonl", "empty-parts", "empty-manifest.json",
    "inputhash", 1700000000123UL,
  )
  assert_eq(empty_split.parts.length(), 1)
  assert_eq(empty_split.parts[0].filename, "part-00001.jsonl")
  assert_eq(empty_split.parts[0].documents, 0)
  assert_eq(empty_split.parts[0].size_bytes, 0)
  assert_eq(empty_split.total_bytes, 0L)
}

///|
async test "v09 export end-to-end: CLI writes parts, manifest, and repeated exports are byte-stable" {
  let dir = ext_tmpdir()
  defer @async.protect_from_cancel(() => ext_cleanup(dir))
  let input = dir + "/corpus.jsonl"
  let corpus = "{\"record_id\":\"e1\",\"url\":\"https://example.org/a\",\"surt\":\"org,example)/a\",\"date\":\"2026-12-24T00:00:00Z\",\"title\":\"A\",\"language\":\"en\",\"text\":\"hello world\",\"char_count\":11,\"word_count\":2,\"alpha_ratio\":0.8,\"duplicate_line_ratio\":0.0,\"unique_token_ratio\":0.9,\"quality_score\":0.75,\"content_sha256\":\"abc\",\"simhash\":\"0000000000000001\",\"warc_offset\":9007199254740993,\"warc_length\":500}\n" +
    "{\"record_id\":\"e2\",\"url\":\"https://example.org/b\",\"surt\":\"org,example)/b\",\"date\":\"2026-12-24T00:00:01Z\",\"title\":null,\"language\":\"en\",\"text\":\"second doc\",\"char_count\":10,\"word_count\":2,\"alpha_ratio\":0.7,\"duplicate_line_ratio\":0.1,\"unique_token_ratio\":0.8,\"quality_score\":0.6,\"content_sha256\":\"def\",\"simhash\":\"0000000000000002\",\"warc_offset\":600,\"warc_length\":400}\n"
  write_file_bytes(input, @utf8.encode(corpus))
  let out = dir + "/out.jsonl"
  let manifest = dir + "/manifest.json"
  let args = [
    input, "--format", "jsonl", "--corpus-artifact-id", "art_TEST", "--fields", "text,record_id,url",
    "--no-provenance", "--name", "stable-ds", "--archive-id", "arc_TEST", "--archive-sha256",
    "sha256:abc", "-o", out, "--manifest", manifest, "--json",
  ]
  assert_eq(dispatch("export", args), 0)
  let out_bytes = read_file_bytes(out)
  let manifest_bytes = read_file_bytes(manifest)
  assert_eq(
    @utf8.decode(out_bytes),
    "{\"text\":\"hello world\",\"record_id\":\"e1\",\"url\":\"https://example.org/a\"}\n{\"text\":\"second doc\",\"record_id\":\"e2\",\"url\":\"https://example.org/b\"}\n",
  )
  let mtime = file_mtime_ms(input)
  let expected_created = iso8601_utc(mtime)
  let mj = @json.parse(@utf8.decode(manifest_bytes)) catch {
    _ => fail("manifest invalid")
  }
  match mj {
    Json::Object(m) => {
      assert_eq(m.get("created_at"), Some(Json::string(expected_created)))
      assert_eq(m.get("name"), Some(Json::string("stable-ds")))
      assert_eq(m.get("include_provenance"), Some(Json::boolean(false)))
      match m.get("source") {
        Some(Json::Object(so)) => {
          assert_eq(
            so.get("corpus_artifact_id"),
            Some(Json::string("art_TEST")),
          )
          assert_eq(so.get("archive_id"), Some(Json::string("arc_TEST")))
          assert_eq(so.get("archive_sha256"), Some(Json::string("sha256:abc")))
        }
        _ => fail("source not object")
      }
      match m.get("fields") {
        Some(Json::Array(fa)) => {
          assert_eq(fa.length(), 3)
          assert_eq(fa[0], Json::string("text"))
          assert_eq(fa[1], Json::string("record_id"))
          assert_eq(fa[2], Json::string("url"))
        }
        _ => fail("fields not array")
      }
      match m.get("provenance") {
        Some(Json::Object(po)) => {
          assert_eq(
            po.get("generated_at"),
            Some(Json::string(expected_created)),
          )
          assert_eq(po.get("archive_id"), Some(Json::string("arc_TEST")))
          assert_eq(po.get("archive_sha256"), Some(Json::string("sha256:abc")))
          match po.get("inputs_hash") {
            Some(Json::String(ih)) => {
              let input_hash = sha256_hex(@utf8.encode(corpus))
              let canonical = "{\"archive_id\":\"arc_TEST\",\"archive_sha256\":\"sha256:abc\",\"corpus_artifact_id\":\"art_TEST\",\"fields\":[\"text\",\"record_id\",\"url\"],\"format\":\"jsonl\",\"include_provenance\":false,\"input_sha256\":\"" +
                input_hash +
                "\",\"max_bytes\":536870912,\"max_documents\":100000,\"name\":\"stable-ds\",\"split_bytes\":null}"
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
  assert_eq(dispatch("export", args), 0)
  assert_eq(read_file_bytes(manifest), manifest_bytes)
  assert_eq(read_file_bytes(out), out_bytes)
  let big_text = "x".repeat(600000)
  let big_input = dir + "/big.jsonl"
  let big_corpus = "{\"record_id\":\"b1\",\"url\":\"https://example.org/1\",\"text\":\"" +
    big_text +
    "\"}\n{\"record_id\":\"b2\",\"url\":\"https://example.org/2\",\"text\":\"" +
    big_text +
    "\"}\n"
  write_file_bytes(big_input, @utf8.encode(big_corpus))
  let parts_dir = dir + "/parts"
  let split_manifest = dir + "/split-manifest.json"
  let split_args = [
    big_input, "--format", "jsonl", "--corpus-artifact-id", "art_TEST", "--split-bytes",
    "1048576", "--no-provenance", "--name", "split-ds", "-o", parts_dir, "--manifest",
    split_manifest, "--json",
  ]
  assert_eq(dispatch("export", split_args), 0)
  let split_manifest_bytes = read_file_bytes(split_manifest)
  let smj = @json.parse(@utf8.decode(split_manifest_bytes)) catch {
    _ => fail("split manifest invalid")
  }
  match smj {
    Json::Object(m) => {
      assert_eq(m.get("documents"), Some(Json::number(2.0)))
      match m.get("parts") {
        Some(Json::Array(pa)) => {
          assert_eq(pa.length(), 2)
          let mut total = 0L
          for i, pv in pa {
            match pv {
              Json::Object(po) => {
                let filename = match po.get("filename") {
                  Some(Json::String(s)) => s
                  _ => fail("part filename missing")
                }
                assert_eq(
                  filename,
                  if i == 0 {
                    "part-00001.jsonl"
                  } else {
                    "part-00002.jsonl"
                  },
                )
                let part_bytes = read_file_bytes(parts_dir + "/" + filename)
                assert_eq(
                  po.get("size_bytes"),
                  Some(Json::number(part_bytes.length().to_double())),
                )
                assert_eq(
                  po.get("sha256"),
                  Some(Json::string(sha256_prefixed(part_bytes[:]))),
                )
                assert_eq(po.get("documents"), Some(Json::number(1.0)))
                total += part_bytes.length().to_int64()
              }
              _ => fail("split part not object")
            }
          }
          assert_eq(m.get("bytes"), Some(Json::number(total.to_double())))
        }
        _ => fail("split parts not array")
      }
    }
    _ => fail("split manifest not object")
  }
  assert_eq(dispatch("export", split_args), 0)
  assert_eq(read_file_bytes(split_manifest), split_manifest_bytes)
  let sentinel_out = dir + "/sentinel.jsonl"
  let sentinel_manifest = dir + "/sentinel-manifest.json"
  write_file_bytes(sentinel_out, b"keep-out")
  write_file_bytes(sentinel_manifest, b"keep-manifest")
  let over_code = dispatch("export", [
    input, "--format", "jsonl", "--corpus-artifact-id", "art_TEST", "--max-bytes",
    "1", "-o", sentinel_out, "--manifest", sentinel_manifest, "--json",
  ])
  assert_eq(over_code, 1)
  assert_eq(read_file_bytes(sentinel_out), b"keep-out")
  assert_eq(read_file_bytes(sentinel_manifest), b"keep-manifest")
  let missing_out = try {
    ignore(
      dispatch("export", [
        input, "--corpus-artifact-id", "art_TEST", "--manifest", sentinel_manifest,
      ]),
    )
    "ok"
  } catch {
    Usage(m) => m
    _ => "other"
  }
  assert_eq(missing_out, "export requires -o <out>")
  let missing_manifest = try {
    ignore(
      dispatch("export", [
        input, "--corpus-artifact-id", "art_TEST", "-o", sentinel_out,
      ]),
    )
    "ok"
  } catch {
    Usage(m) => m
    _ => "other"
  }
  assert_eq(missing_manifest, "export requires --manifest <manifest.json>")
  let bad_field = try {
    ignore(
      dispatch("export", [
        input, "--corpus-artifact-id", "art_TEST", "--fields", "bogus", "-o", sentinel_out,
        "--manifest", sentinel_manifest,
      ]),
    )
    "ok"
  } catch {
    Usage(m) => m
    _ => "other"
  }
  assert_true(bad_field.contains("unknown export field 'bogus'"))
  let bad_input = dir + "/bad.jsonl"
  write_file_bytes(bad_input, b"not json\n")
  let bad_code = dispatch("export", [
    bad_input, "--format", "jsonl", "--corpus-artifact-id", "art_TEST", "-o", sentinel_out,
    "--manifest", sentinel_manifest, "--json",
  ])
  assert_eq(bad_code, 1)
  assert_eq(read_file_bytes(sentinel_out), b"keep-out")
  assert_eq(read_file_bytes(sentinel_manifest), b"keep-manifest")
}
