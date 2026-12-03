///|
test "package_wacz and verify_wacz round-trip with ReplayWeb.page zero-RTT layout and HTML title extraction" {
  let req = @codec.build_request(
    record_id="<urn:uuid:wacz-req-1>",
    date="2026-12-04T01:30:00Z",
    target_uri="https://archive.example.org/home",
    concurrent_to="<urn:uuid:wacz-resp-1>",
    b"GET /home HTTP/1.1\r\nHost: archive.example.org\r\n\r\n",
  )
  let resp = @codec.build_response(
    record_id="<urn:uuid:wacz-resp-1>",
    date="2026-12-04T01:30:00Z",
    target_uri="https://archive.example.org/home",
    concurrent_to="<urn:uuid:wacz-req-1>",
    b"HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\n\r\n<!doctype html><html><head><TITLE>  MoonBit &amp; WARC  </TITLE></head><body>Hi</body></html>",
  )
  let gz_wire = @codec.encode_all_gz([req, resp])
  let gz_recs = @codec.parse_all_gz(gz_wire).unwrap()

  let pkg = @pipeline.package_wacz(
    gz_recs,
    gz_wire,
    warc_filename="../nested/crawl.warc.gz",
    title="MoonBit WACZ Test",
    main_page_url="https://archive.example.org/home",
    main_page_date="2026-12-04T01:30:00Z",
  ).unwrap()
  assert_eq(pkg.warc_entry_path, "archive/crawl.warc.gz")
  assert_eq(pkg.index_entry_path, "indexes/index.cdx")
  assert_eq(pkg.pages_entry_path, "pages/pages.jsonl")
  assert_true(pkg.pages_jsonl.contains("\"format\":\"json-pages-1.0\""))
  assert_true(pkg.pages_jsonl.contains("\"title\":\"MoonBit & WARC\""))
  assert_true(pkg.pages_jsonl.contains("\"ts\":\"2026-12-04T01:30:00Z\""))
  assert_true(!pkg.cdxj_text.contains("\"filename\":\"archive/"))
  assert_true(pkg.cdxj_text.contains("\"filename\":\"crawl.warc.gz\""))

  let insp = @pipeline.verify_wacz(pkg.bytes).unwrap()
  assert_eq(insp.wacz_version, "1.1.1")
  assert_eq(insp.title, Some("MoonBit WACZ Test"))
  assert_eq(insp.entry_count, 5)
  assert_eq(insp.resource_count, 3)
  assert_eq(insp.page_count, 1)
  assert_eq(insp.cdxj_entry_count, 1)
  assert_eq(insp.range_verified_records, 1)

  // Verify zero-extra-RTT ZIP layout directly
  let z = @zip.ZipArchive::parse(pkg.bytes).unwrap()
  let warc_meta = z.find("archive/crawl.warc.gz").unwrap()
  assert_eq(warc_meta.compression_method, 0)
  assert_eq(warc_meta.gp_flags, 0x0800)
  assert_eq(warc_meta.extra_field_length, 0)
}

///|
test "verify_wacz rejects tampered datapackage.json or archive payload bytes" {
  let resp = @codec.build_response(
    record_id="<urn:uuid:wacz-tamper-1>",
    date="2026-12-04T02:00:00Z",
    target_uri="https://example.org/tamper",
    b"HTTP/1.1 200 OK\r\nContent-Type: text/html\r\n\r\n<html><body>ok</body></html>",
  )
  let gz_wire = @codec.encode_all_gz([resp])
  let gz_recs = @codec.parse_all_gz(gz_wire).unwrap()
  let pkg = @pipeline.package_wacz(gz_recs, gz_wire).unwrap()
  let z = @zip.ZipArchive::parse(pkg.bytes).unwrap()
  let dp_meta = z.find("datapackage.json").unwrap()
  let flip_idx = dp_meta.data_offset.to_int() + 5
  let bad = Bytes::makei(pkg.bytes.length(), i => {
    if i == flip_idx {
      (pkg.bytes[i].to_int() ^ 0x01).to_byte()
    } else {
      pkg.bytes[i]
    }
  })
  assert_true(@pipeline.verify_wacz(bad) is Err(@pipeline.WaczError(_)))
}
