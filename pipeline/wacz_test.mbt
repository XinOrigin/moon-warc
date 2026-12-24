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

///|
fn wacz_test_u16_le(buf : @buffer.Buffer, v : Int32) -> Unit {
  buf.write_byte((v & 0xff).to_byte())
  buf.write_byte(((v >> 8) & 0xff).to_byte())
}

///|
fn wacz_test_u32_le(buf : @buffer.Buffer, v : UInt32) -> Unit {
  buf.write_byte((v & 0xffU).to_byte())
  buf.write_byte(((v >> 8) & 0xffU).to_byte())
  buf.write_byte(((v >> 16) & 0xffU).to_byte())
  buf.write_byte(((v >> 24) & 0xffU).to_byte())
}

///|
fn wacz_test_sha256_uri(data : BytesView) -> String {
  "sha256:" + @digest.hex_encode(@digest.sha256(data))
}

///|
fn wacz_test_md5_uri(data : BytesView) -> String {
  "md5:" + @digest.hex_encode(@digest.md5(data))
}

///|
fn wacz_test_md5_resource_json(
  name : String,
  path : String,
  data : BytesView,
) -> String {
  let hash = wacz_test_md5_uri(data)
  let sz = data.length().to_string()
  "{\"name\":\"\{name}\",\"path\":\"\{path}\",\"hash\":\"\{hash}\",\"bytes\":\{sz}" +
  "}"
}

///|
fn wacz_test_resource_json(
  name : String,
  path : String,
  data : BytesView,
) -> String {
  let hash = wacz_test_sha256_uri(data)
  let sz = data.length().to_string()
  "{\"name\":\"\{name}\",\"path\":\"\{path}\",\"hash\":\"\{hash}\",\"bytes\":\{sz}" +
  "}"
}

///|
fn wacz_test_datapackage_json(resources_json : Array[String]) -> String {
  let sb = StringBuilder()
  sb.write_string(
    "{\"profile\":\"data-package\",\"wacz_version\":\"1.1.1\",\"title\":\"WACZ Hardening Test\",\"resources\":[",
  )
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
fn wacz_test_build_zip(
  entries : Array[(String, Bytes)],
  raw_deflate_names : Array[String],
) -> Bytes {
  let out = @buffer.Buffer()
  let cd_names : Array[Bytes] = []
  let cd_methods : Array[Int32] = []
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
    let comp_method = if use_deflate { 8 } else { 0 }
    let comp_data = if use_deflate {
      @gzip.deflate_raw(plain_data, level=6)
    } else {
      plain_data
    }
    let name_bytes = @utf8.encode(name)
    let crc = @gzip.crc32(plain_data)
    let comp_sz = comp_data.length().reinterpret_as_uint()
    let uncomp_sz = plain_data.length().reinterpret_as_uint()
    let lfh_off = cursor.reinterpret_as_uint()

    // Local File Header (30 bytes)
    wacz_test_u32_le(out, 0x04034b50U)
    wacz_test_u16_le(out, 20)
    wacz_test_u16_le(out, 0x0800)
    wacz_test_u16_le(out, comp_method)
    wacz_test_u16_le(out, 0)
    wacz_test_u16_le(out, 0x0021)
    wacz_test_u32_le(out, crc)
    wacz_test_u32_le(out, comp_sz)
    wacz_test_u32_le(out, uncomp_sz)
    wacz_test_u16_le(out, name_bytes.length())
    wacz_test_u16_le(out, 0)
    out.write_bytesview(name_bytes[:])
    out.write_bytesview(comp_data[:])

    cursor = cursor + 30 + name_bytes.length() + comp_data.length()
    cd_names.push(name_bytes)
    cd_methods.push(comp_method)
    cd_crcs.push(crc)
    cd_comp_sizes.push(comp_sz)
    cd_uncomp_sizes.push(uncomp_sz)
    cd_lfh_offsets.push(lfh_off)
  }

  let cd_offset = cursor.reinterpret_as_uint()
  let mut cd_size = 0
  for i in 0..<entries.length() {
    let nb = cd_names[i]
    wacz_test_u32_le(out, 0x02014b50U)
    wacz_test_u16_le(out, 0x0314)
    wacz_test_u16_le(out, 20)
    wacz_test_u16_le(out, 0x0800)
    wacz_test_u16_le(out, cd_methods[i])
    wacz_test_u16_le(out, 0)
    wacz_test_u16_le(out, 0x0021)
    wacz_test_u32_le(out, cd_crcs[i])
    wacz_test_u32_le(out, cd_comp_sizes[i])
    wacz_test_u32_le(out, cd_uncomp_sizes[i])
    wacz_test_u16_le(out, nb.length())
    wacz_test_u16_le(out, 0)
    wacz_test_u16_le(out, 0)
    wacz_test_u16_le(out, 0)
    wacz_test_u16_le(out, 0)
    wacz_test_u32_le(out, 0x81a40000U)
    wacz_test_u32_le(out, cd_lfh_offsets[i])
    out.write_bytesview(nb[:])
    cd_size = cd_size + 46 + nb.length()
  }

  // End of Central Directory Record (22 bytes)
  wacz_test_u32_le(out, 0x06054b50U)
  wacz_test_u16_le(out, 0)
  wacz_test_u16_le(out, 0)
  wacz_test_u16_le(out, entries.length())
  wacz_test_u16_le(out, entries.length())
  wacz_test_u32_le(out, cd_size.reinterpret_as_uint())
  wacz_test_u32_le(out, cd_offset)
  wacz_test_u16_le(out, 0)
  out.to_bytes()
}

///|
fn wacz_test_resign(
  dp_json_str : String,
  entries : Array[(String, Bytes)],
  raw_deflate_names~ : Array[String] = [],
) -> Bytes {
  let dp_bytes = @utf8.encode(dp_json_str)
  let dp_hash = wacz_test_sha256_uri(dp_bytes)
  let dd_json_str = "{\"path\":\"datapackage.json\",\"hash\":\"\{dp_hash}\"}"
  let dd_bytes = @utf8.encode(dd_json_str)
  let all_entries : Array[(String, Bytes)] = []
  for e in entries {
    all_entries.push(e)
  }
  all_entries.push(("datapackage.json", dp_bytes))
  all_entries.push(("datapackage-digest.json", dd_bytes))
  wacz_test_build_zip(all_entries, raw_deflate_names)
}

///|
fn wacz_test_base_fixture() -> (Bytes, @pipeline.WaczPackage) {
  let resp = @codec.build_response(
    record_id="<urn:uuid:wacz-sec-resp-1>",
    date="2026-12-04T03:00:00Z",
    target_uri="https://example.org/sec",
    b"HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\n\r\n<html><head><title>Sec Test</title></head><body>Hello</body></html>",
  )
  let gz_wire = @codec.encode_all_gz([resp])
  let gz_recs = @codec.parse_all_gz(gz_wire).unwrap()
  let pkg = @pipeline.package_wacz(gz_recs, gz_wire).unwrap()
  (gz_wire, pkg)
}

///|
fn wacz_test_assert_err(
  res : Result[@pipeline.WaczInspection, @pipeline.PipelineError],
  expected_substr : String,
) -> Unit raise {
  match res {
    Err(@pipeline.WaczError(msg)) => assert_true(msg.contains(expected_substr))
    _ => fail("expected WaczError containing: \{expected_substr}")
  }
}

///|
test "P0-03: verify_wacz rejects unlisted ZIP entries and CDXJ pointing to unhashed archives" {
  let (gz_wire, pkg) = wacz_test_base_fixture()
  let cdx_bytes = @utf8.encode(pkg.cdxj_text)
  let pages_bytes = @utf8.encode(pkg.pages_jsonl)

  // Rebuild with all original entries plus an unlisted extra/smuggled.txt file
  let smuggled_wacz = wacz_test_resign(pkg.datapackage_json, [
    ("archive/data.warc.gz", gz_wire),
    ("indexes/index.cdx", cdx_bytes),
    ("pages/pages.jsonl", pages_bytes),
    ("extra/smuggled.txt", b"unhashed-smuggled-payload"),
  ])
  wacz_test_assert_err(@pipeline.verify_wacz(smuggled_wacz), "unlisted file")

  // Re-sign with a CDXJ row referencing evil.warc.gz (absent from datapackage.json)
  let evil_cdx = "org,example)/sec 20261204030000 {\"url\":\"https://example.org/sec\",\"mime\":\"text/html\",\"status\":\"200\",\"filename\":\"evil.warc.gz\",\"offset\":\"0\",\"length\":\"\{gz_wire.length().to_string()}\"}\n"
  let evil_cdx_bytes = @utf8.encode(evil_cdx)
  let dp_evil_cdx = wacz_test_datapackage_json([
    wacz_test_resource_json("data.warc.gz", "archive/data.warc.gz", gz_wire),
    wacz_test_resource_json("index.cdx", "indexes/index.cdx", evil_cdx_bytes),
    wacz_test_resource_json("pages.jsonl", "pages/pages.jsonl", pages_bytes),
  ])
  let evil_cdx_wacz = wacz_test_resign(dp_evil_cdx, [
    ("archive/data.warc.gz", gz_wire),
    ("indexes/index.cdx", evil_cdx_bytes),
    ("pages/pages.jsonl", pages_bytes),
  ])
  wacz_test_assert_err(
    @pipeline.verify_wacz(evil_cdx_wacz),
    "not verified in datapackage.json",
  )
}

///|
test "P0-04: verify_wacz rejects unsafe resource paths and unsafe CDXJ filenames" {
  let (gz_wire, pkg) = wacz_test_base_fixture()
  let cdx_bytes = @utf8.encode(pkg.cdxj_text)
  let pages_bytes = @utf8.encode(pkg.pages_jsonl)

  // Resource path "./archive/data.warc.gz" in datapackage.json
  let dp_dot_archive = wacz_test_datapackage_json([
    wacz_test_resource_json("data.warc.gz", "./archive/data.warc.gz", gz_wire),
    wacz_test_resource_json("index.cdx", "indexes/index.cdx", cdx_bytes),
    wacz_test_resource_json("pages.jsonl", "pages/pages.jsonl", pages_bytes),
  ])
  let dot_archive_wacz = wacz_test_resign(dp_dot_archive, [
    ("archive/data.warc.gz", gz_wire),
    ("indexes/index.cdx", cdx_bytes),
    ("pages/pages.jsonl", pages_bytes),
  ])
  wacz_test_assert_err(
    @pipeline.verify_wacz(dot_archive_wacz),
    "invalid WACZ resource path",
  )

  // Resource path "./datapackage.json" in datapackage.json
  let dp_dot_self = wacz_test_datapackage_json([
    wacz_test_resource_json("datapackage.json", "./datapackage.json", b"{}"),
    wacz_test_resource_json("data.warc.gz", "archive/data.warc.gz", gz_wire),
    wacz_test_resource_json("index.cdx", "indexes/index.cdx", cdx_bytes),
    wacz_test_resource_json("pages.jsonl", "pages/pages.jsonl", pages_bytes),
  ])
  let dot_self_wacz = wacz_test_resign(dp_dot_self, [
    ("archive/data.warc.gz", gz_wire),
    ("indexes/index.cdx", cdx_bytes),
    ("pages/pages.jsonl", pages_bytes),
  ])
  wacz_test_assert_err(
    @pipeline.verify_wacz(dot_self_wacz),
    "invalid WACZ resource path",
  )

  // CDXJ row with path-traversal filename "../evil.warc.gz"
  let trav_cdx = "org,example)/sec 20261204030000 {\"url\":\"https://example.org/sec\",\"mime\":\"text/html\",\"status\":\"200\",\"filename\":\"../evil.warc.gz\",\"offset\":\"0\",\"length\":\"\{gz_wire.length().to_string()}\"}\n"
  let trav_cdx_bytes = @utf8.encode(trav_cdx)
  let dp_trav_cdx = wacz_test_datapackage_json([
    wacz_test_resource_json("data.warc.gz", "archive/data.warc.gz", gz_wire),
    wacz_test_resource_json("index.cdx", "indexes/index.cdx", trav_cdx_bytes),
    wacz_test_resource_json("pages.jsonl", "pages/pages.jsonl", pages_bytes),
  ])
  let trav_cdx_wacz = wacz_test_resign(dp_trav_cdx, [
    ("archive/data.warc.gz", gz_wire),
    ("indexes/index.cdx", trav_cdx_bytes),
    ("pages/pages.jsonl", pages_bytes),
  ])
  wacz_test_assert_err(
    @pipeline.verify_wacz(trav_cdx_wacz),
    "safe bare basename",
  )
}

///|
test "P1-08: verify_wacz validates CDXJ length, Gzip/WARC magic, missing index, and cdx.gz + DEFLATE" {
  let (gz_wire, pkg) = wacz_test_base_fixture()
  let pages_bytes = @utf8.encode(pkg.pages_jsonl)

  // 1. CDXJ row with length == "0"
  let zero_cdx = "org,example)/sec 20261204030000 {\"url\":\"https://example.org/sec\",\"mime\":\"text/html\",\"status\":\"200\",\"filename\":\"data.warc.gz\",\"offset\":\"0\",\"length\":\"0\"}\n"
  let zero_cdx_bytes = @utf8.encode(zero_cdx)
  let dp_zero = wacz_test_datapackage_json([
    wacz_test_resource_json("data.warc.gz", "archive/data.warc.gz", gz_wire),
    wacz_test_resource_json("index.cdx", "indexes/index.cdx", zero_cdx_bytes),
    wacz_test_resource_json("pages.jsonl", "pages/pages.jsonl", pages_bytes),
  ])
  let zero_wacz = wacz_test_resign(dp_zero, [
    ("archive/data.warc.gz", gz_wire),
    ("indexes/index.cdx", zero_cdx_bytes),
    ("pages/pages.jsonl", pages_bytes),
  ])
  wacz_test_assert_err(@pipeline.verify_wacz(zero_wacz), "length > 0")

  // 2a. Non-Gzip garbage in archive/data.warc.gz (with freshly recomputed SHA-256)
  let bad_gz = b"NOT-A-GZIP-PAYLOAD-AT-ALL"
  let bad_gz_cdx = "org,example)/sec 20261204030000 {\"url\":\"https://example.org/sec\",\"mime\":\"text/html\",\"status\":\"200\",\"filename\":\"data.warc.gz\",\"offset\":\"0\",\"length\":\"\{bad_gz.length().to_string()}\"}\n"
  let bad_gz_cdx_bytes = @utf8.encode(bad_gz_cdx)
  let dp_bad_gz = wacz_test_datapackage_json([
    wacz_test_resource_json("data.warc.gz", "archive/data.warc.gz", bad_gz),
    wacz_test_resource_json("index.cdx", "indexes/index.cdx", bad_gz_cdx_bytes),
    wacz_test_resource_json("pages.jsonl", "pages/pages.jsonl", pages_bytes),
  ])
  let bad_gz_wacz = wacz_test_resign(dp_bad_gz, [
    ("archive/data.warc.gz", bad_gz),
    ("indexes/index.cdx", bad_gz_cdx_bytes),
    ("pages/pages.jsonl", pages_bytes),
  ])
  wacz_test_assert_err(@pipeline.verify_wacz(bad_gz_wacz), "RFC 1952 magic")

  // 2b. Valid Gzip member whose decompressed slice does not start with WARC/
  let non_warc_gz = @gzip.compress(b"HELLO-NOT-WARC-RECORD", level=6)
  let non_warc_cdx = "org,example)/sec 20261204030000 {\"url\":\"https://example.org/sec\",\"mime\":\"text/html\",\"status\":\"200\",\"filename\":\"data.warc.gz\",\"offset\":\"0\",\"length\":\"\{non_warc_gz.length().to_string()}\"}\n"
  let non_warc_cdx_bytes = @utf8.encode(non_warc_cdx)
  let dp_non_warc = wacz_test_datapackage_json([
    wacz_test_resource_json("data.warc.gz", "archive/data.warc.gz", non_warc_gz),
    wacz_test_resource_json(
      "index.cdx", "indexes/index.cdx", non_warc_cdx_bytes,
    ),
    wacz_test_resource_json("pages.jsonl", "pages/pages.jsonl", pages_bytes),
  ])
  let non_warc_wacz = wacz_test_resign(dp_non_warc, [
    ("archive/data.warc.gz", non_warc_gz),
    ("indexes/index.cdx", non_warc_cdx_bytes),
    ("pages/pages.jsonl", pages_bytes),
  ])
  wacz_test_assert_err(
    @pipeline.verify_wacz(non_warc_wacz),
    "does not begin with WARC/",
  )

  // 3. Missing indexes/index.cdx from both resources and ZIP
  let dp_no_idx = wacz_test_datapackage_json([
    wacz_test_resource_json("data.warc.gz", "archive/data.warc.gz", gz_wire),
    wacz_test_resource_json("pages.jsonl", "pages/pages.jsonl", pages_bytes),
  ])
  let no_idx_wacz = wacz_test_resign(dp_no_idx, [
    ("archive/data.warc.gz", gz_wire),
    ("pages/pages.jsonl", pages_bytes),
  ])
  wacz_test_assert_err(
    @pipeline.verify_wacz(no_idx_wacz),
    "no valid CDX/CDXJ index",
  )

  // 4. Valid WACZ with gzip-compressed indexes/index.cdx.gz AND DEFLATE-compressed ZIP entries
  let cdx_gz_bytes = @gzip.compress(@utf8.encode(pkg.cdxj_text), level=6)
  let dp_deflate = wacz_test_datapackage_json([
    wacz_test_resource_json("data.warc.gz", "archive/data.warc.gz", gz_wire),
    wacz_test_resource_json(
      "index.cdx.gz", "indexes/index.cdx.gz", cdx_gz_bytes,
    ),
    wacz_test_resource_json("pages.jsonl", "pages/pages.jsonl", pages_bytes),
  ])
  let deflate_wacz = wacz_test_resign(
    dp_deflate,
    [
      ("archive/data.warc.gz", gz_wire),
      ("indexes/index.cdx.gz", cdx_gz_bytes),
      ("pages/pages.jsonl", pages_bytes),
    ],
    raw_deflate_names=[
      "archive/data.warc.gz", "indexes/index.cdx.gz", "pages/pages.jsonl", "datapackage.json",
      "datapackage-digest.json",
    ],
  )
  let dz = @zip.ZipArchive::parse(deflate_wacz).unwrap()
  assert_eq(dz.find("archive/data.warc.gz").unwrap().compression_method, 8)
  assert_eq(dz.find("indexes/index.cdx.gz").unwrap().compression_method, 8)
  let insp = @pipeline.verify_wacz(deflate_wacz).unwrap()
  assert_true(insp.range_verified_records > 0)
  assert_eq(insp.range_verified_records, 1)
  assert_eq(insp.cdxj_entry_count, 1)
  assert_eq(insp.index_paths, ["indexes/index.cdx.gz"])
  assert_eq(insp.page_count, 1)
}

///|
test "P1-09: verify_wacz enforces pages/pages.jsonl, rejects duplicate resource paths and empty url/ts" {
  let (gz_wire, pkg) = wacz_test_base_fixture()
  let cdx_bytes = @utf8.encode(pkg.cdxj_text)
  let pages_bytes = @utf8.encode(pkg.pages_jsonl)

  // 1. Missing pages/pages.jsonl
  let dp_no_pages = wacz_test_datapackage_json([
    wacz_test_resource_json("data.warc.gz", "archive/data.warc.gz", gz_wire),
    wacz_test_resource_json("index.cdx", "indexes/index.cdx", cdx_bytes),
  ])
  let no_pages_wacz = wacz_test_resign(dp_no_pages, [
    ("archive/data.warc.gz", gz_wire),
    ("indexes/index.cdx", cdx_bytes),
  ])
  wacz_test_assert_err(
    @pipeline.verify_wacz(no_pages_wacz),
    "missing required pages/pages.jsonl",
  )

  // 2. Duplicate resource path in datapackage.json
  let warc_res = wacz_test_resource_json(
    "data.warc.gz", "archive/data.warc.gz", gz_wire,
  )
  let dp_dup_res = wacz_test_datapackage_json([
    warc_res,
    warc_res,
    wacz_test_resource_json("index.cdx", "indexes/index.cdx", cdx_bytes),
    wacz_test_resource_json("pages.jsonl", "pages/pages.jsonl", pages_bytes),
  ])
  let dup_res_wacz = wacz_test_resign(dp_dup_res, [
    ("archive/data.warc.gz", gz_wire),
    ("indexes/index.cdx", cdx_bytes),
    ("pages/pages.jsonl", pages_bytes),
  ])
  wacz_test_assert_err(
    @pipeline.verify_wacz(dup_res_wacz),
    "duplicate WACZ resource path",
  )

  // 3a. pages/pages.jsonl row with empty url
  let empty_url_pages = @utf8.encode(
    "{\"format\":\"json-pages-1.0\",\"id\":\"pages\",\"title\":\"All Pages\"}\n{\"url\":\"\",\"ts\":\"2026-12-04T03:00:00Z\"}\n",
  )
  let dp_empty_url = wacz_test_datapackage_json([
    wacz_test_resource_json("data.warc.gz", "archive/data.warc.gz", gz_wire),
    wacz_test_resource_json("index.cdx", "indexes/index.cdx", cdx_bytes),
    wacz_test_resource_json("pages.jsonl", "pages/pages.jsonl", empty_url_pages),
  ])
  let empty_url_wacz = wacz_test_resign(dp_empty_url, [
    ("archive/data.warc.gz", gz_wire),
    ("indexes/index.cdx", cdx_bytes),
    ("pages/pages.jsonl", empty_url_pages),
  ])
  wacz_test_assert_err(
    @pipeline.verify_wacz(empty_url_wacz),
    "missing non-empty url/ts",
  )

  // 3b. pages/pages.jsonl row missing ts
  let missing_ts_pages = @utf8.encode(
    "{\"format\":\"json-pages-1.0\",\"id\":\"pages\",\"title\":\"All Pages\"}\n{\"url\":\"https://example.org/sec\"}\n",
  )
  let dp_missing_ts = wacz_test_datapackage_json([
    wacz_test_resource_json("data.warc.gz", "archive/data.warc.gz", gz_wire),
    wacz_test_resource_json("index.cdx", "indexes/index.cdx", cdx_bytes),
    wacz_test_resource_json(
      "pages.jsonl", "pages/pages.jsonl", missing_ts_pages,
    ),
  ])
  let missing_ts_wacz = wacz_test_resign(dp_missing_ts, [
    ("archive/data.warc.gz", gz_wire),
    ("indexes/index.cdx", cdx_bytes),
    ("pages/pages.jsonl", missing_ts_pages),
  ])
  wacz_test_assert_err(
    @pipeline.verify_wacz(missing_ts_wacz),
    "missing non-empty url/ts",
  )
}

///|
test "P1-10: verify_wacz rejects float and string bytes fields in datapackage.json" {
  let (gz_wire, pkg) = wacz_test_base_fixture()
  let cdx_bytes = @utf8.encode(pkg.cdxj_text)
  let pages_bytes = @utf8.encode(pkg.pages_jsonl)
  let pages_hash = wacz_test_sha256_uri(pages_bytes)

  // 1. Float bytes: 12.5
  let float_res = "{\"name\":\"pages.jsonl\",\"path\":\"pages/pages.jsonl\",\"hash\":\"\{pages_hash}\",\"bytes\":12.5}"
  let dp_float = wacz_test_datapackage_json([
    wacz_test_resource_json("data.warc.gz", "archive/data.warc.gz", gz_wire),
    wacz_test_resource_json("index.cdx", "indexes/index.cdx", cdx_bytes),
    float_res,
  ])
  let float_wacz = wacz_test_resign(dp_float, [
    ("archive/data.warc.gz", gz_wire),
    ("indexes/index.cdx", cdx_bytes),
    ("pages/pages.jsonl", pages_bytes),
  ])
  wacz_test_assert_err(
    @pipeline.verify_wacz(float_wacz),
    "missing or non-numeric bytes field",
  )

  // 2. String bytes: "12"
  let str_res = "{\"name\":\"pages.jsonl\",\"path\":\"pages/pages.jsonl\",\"hash\":\"\{pages_hash}\",\"bytes\":\"12\"}"
  let dp_str = wacz_test_datapackage_json([
    wacz_test_resource_json("data.warc.gz", "archive/data.warc.gz", gz_wire),
    wacz_test_resource_json("index.cdx", "indexes/index.cdx", cdx_bytes),
    str_res,
  ])
  let str_wacz = wacz_test_resign(dp_str, [
    ("archive/data.warc.gz", gz_wire),
    ("indexes/index.cdx", cdx_bytes),
    ("pages/pages.jsonl", pages_bytes),
  ])
  wacz_test_assert_err(
    @pipeline.verify_wacz(str_wacz),
    "missing or non-numeric bytes field",
  )

  // 3. String bytes matching exact length
  let exact_str_res = "{\"name\":\"pages.jsonl\",\"path\":\"pages/pages.jsonl\",\"hash\":\"\{pages_hash}\",\"bytes\":\"\{pages_bytes.length().to_string()}\"}"
  let dp_exact_str = wacz_test_datapackage_json([
    wacz_test_resource_json("data.warc.gz", "archive/data.warc.gz", gz_wire),
    wacz_test_resource_json("index.cdx", "indexes/index.cdx", cdx_bytes),
    exact_str_res,
  ])
  let exact_str_wacz = wacz_test_resign(dp_exact_str, [
    ("archive/data.warc.gz", gz_wire),
    ("indexes/index.cdx", cdx_bytes),
    ("pages/pages.jsonl", pages_bytes),
  ])
  wacz_test_assert_err(
    @pipeline.verify_wacz(exact_str_wacz),
    "missing or non-numeric bytes field",
  )
}

///|
test "P1-11: package_wacz sanitizes traversal index_filename back to indexes/index.cdx" {
  let resp = @codec.build_response(
    record_id="<urn:uuid:wacz-p1-11-idx>",
    date="2026-12-04T03:30:00Z",
    target_uri="https://example.org/idx-fallback",
    b"HTTP/1.1 200 OK\r\nContent-Type: text/html\r\n\r\n<html><head><title>Idx</title></head><body>ok</body></html>",
  )
  let gz_wire = @codec.encode_all_gz([resp])
  let gz_recs = @codec.parse_all_gz(gz_wire).unwrap()
  let pkg = @pipeline.package_wacz(gz_recs, gz_wire, index_filename="../").unwrap()
  assert_eq(pkg.index_entry_path, "indexes/index.cdx")
  let insp = @pipeline.verify_wacz(pkg.bytes).unwrap()
  assert_eq(insp.index_paths, ["indexes/index.cdx"])
  assert_eq(insp.range_verified_records, 1)
}

///|
test "P1-12: build_wacz_pages_jsonl preserves non-BMP Unicode with HTML entities in title" {
  let http_bytes = @utf8.encode(
    "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\n\r\n<!doctype html><html><head><title>🚀 MoonBit &amp; WARC &lt;v0.6.1&gt;</title></head><body>ok</body></html>",
  )
  let resp = @codec.build_response(
    record_id="<urn:uuid:wacz-p1-12-unicode>",
    date="2026-12-04T04:00:00Z",
    target_uri="https://example.org/unicode",
    http_bytes,
  )
  let pages = @pipeline.build_wacz_pages_jsonl([resp])
  assert_true(pages.contains("\"title\":\"🚀 MoonBit & WARC <v0.6.1>\""))
  assert_false(pages.contains("&amp;"))
  assert_false(pages.contains("&lt;"))
  assert_false(pages.contains("&gt;"))
}

///|
test "v0.8.3: build_wacz_pages_jsonl emits URL title fallback for Frictionless wacz validate and extracts gzipped HTML titles" {
  // 1. HTML without <title> still gets non-empty "title" (prevents wacz validate blank-row failure)
  let no_title_resp = @codec.build_response(
    record_id="<urn:uuid:wacz-no-title>",
    date="2026-12-04T10:00:00Z",
    target_uri="https://example.org/notitle.html",
    b"HTTP/1.1 200 OK\r\nContent-Type: text/html\r\n\r\n<h1>Body Only</h1>",
  )
  let p_no_title = @pipeline.build_wacz_pages_jsonl([no_title_resp])
  assert_true(
    p_no_title.contains("\"title\":\"https://example.org/notitle.html\""),
  )

  // 2. HTTP Content-Encoding: gzip HTML title extraction
  let gz_html = @gzip.compress(
    b"<html><head><title>Gzipped Title</title></head><body>ok</body></html>",
  )
  let gz_http = b"HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Encoding: gzip\r\n\r\n" +
    gz_html
  let gz_resp = @codec.build_response(
    record_id="<urn:uuid:wacz-gz-title>",
    date="2026-12-04T10:01:00Z",
    target_uri="https://example.org/gz.html",
    gz_http,
  )
  let p_gz = @pipeline.build_wacz_pages_jsonl([gz_resp])
  assert_true(p_gz.contains("\"title\":\"Gzipped Title\""))
}

///|
test "W5 P0: verify_wacz rejects multi-member gzip bomb in CDXJ Range slice and deduplicates identical slices" {
  let resp = @codec.build_response(
    record_id="<urn:uuid:wacz-w5-multimember>",
    date="2026-12-07T14:00:00Z",
    target_uri="https://example.org/w5",
    b"HTTP/1.1 200 OK\r\nContent-Type: text/html\r\n\r\n<html><head><title>W5</title></head><body>ok</body></html>",
  )
  let m1 = @codec.encode_record_gz(resp, level=6)
  let m2 = @gzip.compress(b"second-gzip-member-bomb-payload", level=6)
  let bomb_buf = @buffer.Buffer(capacity=m1.length() + m2.length())
  bomb_buf.write_bytesview(m1[:])
  bomb_buf.write_bytesview(m2[:])
  let combined = bomb_buf.to_bytes()
  let pages_bytes = @utf8.encode(
    "{\"format\":\"json-pages-1.0\",\"id\":\"pages\",\"title\":\"All Pages\"}\n{\"url\":\"https://example.org/w5\",\"ts\":\"2026-12-07T14:00:00Z\"}\n",
  )

  // 1. Single CDXJ Range slice spanning two concatenated gzip members MUST be rejected
  let bomb_cdx = "org,example)/w5 20261207140000 {\"url\":\"https://example.org/w5\",\"mime\":\"text/html\",\"status\":\"200\",\"filename\":\"data.warc.gz\",\"offset\":\"0\",\"length\":\"\{combined.length().to_string()}\"}\n"
  let bomb_cdx_bytes = @utf8.encode(bomb_cdx)
  let dp_bomb = wacz_test_datapackage_json([
    wacz_test_resource_json("data.warc.gz", "archive/data.warc.gz", combined),
    wacz_test_resource_json("index.cdx", "indexes/index.cdx", bomb_cdx_bytes),
    wacz_test_resource_json("pages.jsonl", "pages/pages.jsonl", pages_bytes),
  ])
  let bomb_wacz = wacz_test_resign(dp_bomb, [
    ("archive/data.warc.gz", combined),
    ("indexes/index.cdx", bomb_cdx_bytes),
    ("pages/pages.jsonl", pages_bytes),
  ])
  wacz_test_assert_err(
    @pipeline.verify_wacz(bomb_wacz),
    "multiple gzip members",
  )

  // 2. Duplicate CDXJ rows pointing to the same valid single gzip member succeed cleanly
  let single_row = "org,example)/w5 20261207140000 {\"url\":\"https://example.org/w5\",\"mime\":\"text/html\",\"status\":\"200\",\"filename\":\"data.warc.gz\",\"offset\":\"0\",\"length\":\"\{m1.length().to_string()}\"}\n"
  let dup_cdx_bytes = @utf8.encode(single_row + single_row)
  let dp_dup = wacz_test_datapackage_json([
    wacz_test_resource_json("data.warc.gz", "archive/data.warc.gz", m1),
    wacz_test_resource_json("index.cdx", "indexes/index.cdx", dup_cdx_bytes),
    wacz_test_resource_json("pages.jsonl", "pages/pages.jsonl", pages_bytes),
  ])
  let dup_wacz = wacz_test_resign(dp_dup, [
    ("archive/data.warc.gz", m1),
    ("indexes/index.cdx", dup_cdx_bytes),
    ("pages/pages.jsonl", pages_bytes),
  ])
  let insp = @pipeline.verify_wacz(dup_wacz).unwrap()
  assert_eq(insp.cdxj_entry_count, 2)
  assert_eq(insp.range_verified_records, 2)
}

///|
test "verify_wacz accepts md5 resource and datapackage-digest hashes" {
  let (gz_wire, pkg) = wacz_test_base_fixture()
  let cdx_bytes = @utf8.encode(pkg.cdxj_text)
  let pages_bytes = @utf8.encode(pkg.pages_jsonl)
  let dp = wacz_test_datapackage_json([
    wacz_test_md5_resource_json("data.warc.gz", "archive/data.warc.gz", gz_wire),
    wacz_test_md5_resource_json("index.cdx", "indexes/index.cdx", cdx_bytes),
    wacz_test_md5_resource_json("pages.jsonl", "pages/pages.jsonl", pages_bytes),
  ])
  let dp_bytes = @utf8.encode(dp)
  let dd = "{\"path\":\"datapackage.json\",\"hash\":\"" +
    wacz_test_md5_uri(dp_bytes) +
    "\"}"
  let wacz = wacz_test_build_zip(
    [
      ("archive/data.warc.gz", gz_wire),
      ("indexes/index.cdx", cdx_bytes),
      ("pages/pages.jsonl", pages_bytes),
      ("datapackage.json", dp_bytes),
      ("datapackage-digest.json", @utf8.encode(dd)),
    ],
    [],
  )
  let insp = @pipeline.verify_wacz(wacz).unwrap()
  assert_eq(insp.wacz_version, "1.1.1")
  assert_eq(insp.cdxj_entry_count, 1)
  assert_eq(insp.range_verified_records, 1)

  // Tampered md5 resource hash must fail with an MD5 mismatch diagnostic.
  let bad_dp = wacz_test_datapackage_json([
    wacz_test_md5_resource_json("data.warc.gz", "archive/data.warc.gz", gz_wire),
    "{\"name\":\"index.cdx\",\"path\":\"indexes/index.cdx\",\"hash\":\"md5:00000000000000000000000000000000\",\"bytes\":" +
    cdx_bytes.length().to_string() +
    "}",
    wacz_test_md5_resource_json("pages.jsonl", "pages/pages.jsonl", pages_bytes),
  ])
  let bad_dp_bytes = @utf8.encode(bad_dp)
  let bad_dd = "{\"path\":\"datapackage.json\",\"hash\":\"" +
    wacz_test_md5_uri(bad_dp_bytes) +
    "\"}"
  let bad_wacz = wacz_test_build_zip(
    [
      ("archive/data.warc.gz", gz_wire),
      ("indexes/index.cdx", cdx_bytes),
      ("pages/pages.jsonl", pages_bytes),
      ("datapackage.json", bad_dp_bytes),
      ("datapackage-digest.json", @utf8.encode(bad_dd)),
    ],
    [],
  )
  wacz_test_assert_err(@pipeline.verify_wacz(bad_wacz), "MD5 mismatch")
}
