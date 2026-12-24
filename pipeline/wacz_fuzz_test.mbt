///|
fn wacz_prop_sha256(data : BytesView) -> String {
  "sha256:" + @digest.hex_encode(@digest.sha256(data))
}

///|
fn wacz_prop_resource_json(
  name : String,
  path : String,
  data : BytesView,
) -> String {
  let hash = wacz_prop_sha256(data)
  let sz = data.length().to_string()
  "{\"name\":\"\{name}\",\"path\":\"\{path}\",\"hash\":\"\{hash}\",\"bytes\":\{sz}}"
}

///|
fn wacz_prop_dp_prefix(prefix : String, resources : Array[String]) -> String {
  let sb = StringBuilder()
  sb.write_char('{')
  sb.write_string(prefix)
  if !prefix.is_empty() && !prefix.has_suffix(",") {
    sb.write_char(',')
  }
  sb.write_string("\"resources\":[")
  for i in 0..<resources.length() {
    if i > 0 {
      sb.write_char(',')
    }
    sb.write_string(resources[i])
  }
  sb.write_string("]}")
  sb.to_string()
}

///|
fn wacz_prop_dp(resources : Array[String]) -> String {
  wacz_prop_dp_prefix(
    "\"profile\":\"data-package\",\"wacz_version\":\"1.1.1\",\"title\":\"WACZ Property Test\"",
    resources,
  )
}

///|
fn wacz_prop_resign(
  dp_json : String,
  entries : Array[(String, Bytes)],
) -> Bytes {
  let dp_bytes = @utf8.encode(dp_json)
  let dd_json = "{\"path\":\"datapackage.json\",\"hash\":\"\{wacz_prop_sha256(dp_bytes)}\"}"
  let dd_bytes = @utf8.encode(dd_json)
  let inputs : Array[@zip.ZipInputEntry] = []
  for e in entries {
    inputs.push(@zip.ZipInputEntry::new(e.0, e.1))
  }
  inputs.push(@zip.ZipInputEntry::new("datapackage.json", dp_bytes))
  inputs.push(@zip.ZipInputEntry::new("datapackage-digest.json", dd_bytes))
  @zip.encode_store_zip(inputs).unwrap()
}

///|
fn wacz_prop_verify_dd(
  dd_json : String,
  dp_json : String,
  entries : Array[(String, Bytes)],
) -> Result[@pipeline.WaczInspection, @pipeline.PipelineError] {
  let dp_bytes = @utf8.encode(dp_json)
  let dd_bytes = @utf8.encode(dd_json)
  let inputs : Array[@zip.ZipInputEntry] = []
  for e in entries {
    inputs.push(@zip.ZipInputEntry::new(e.0, e.1))
  }
  inputs.push(@zip.ZipInputEntry::new("datapackage.json", dp_bytes))
  inputs.push(@zip.ZipInputEntry::new("datapackage-digest.json", dd_bytes))
  @pipeline.verify_wacz(@zip.encode_store_zip(inputs).unwrap())
}

///|
fn wacz_prop_verify_custom(
  archive_path : String,
  archive_bytes : Bytes,
  index_path : String,
  index_bytes : Bytes,
  pages_bytes : Bytes,
  listed_extras : Array[(String, Bytes)],
  unlisted_extras : Array[(String, Bytes)],
) -> Result[@pipeline.WaczInspection, @pipeline.PipelineError] {
  let resources : Array[String] = [
    wacz_prop_resource_json("archive", archive_path, archive_bytes),
    wacz_prop_resource_json("index", index_path, index_bytes),
    wacz_prop_resource_json("pages", "pages/pages.jsonl", pages_bytes),
  ]
  let entries : Array[(String, Bytes)] = [
    (archive_path, archive_bytes),
    (index_path, index_bytes),
    ("pages/pages.jsonl", pages_bytes),
  ]
  for e in listed_extras {
    resources.push(wacz_prop_resource_json(e.0, e.0, e.1))
    entries.push(e)
  }
  for e in unlisted_extras {
    entries.push(e)
  }
  let dp = wacz_prop_dp(resources)
  @pipeline.verify_wacz(wacz_prop_resign(dp, entries))
}

///|
fn wacz_prop_assert_err(
  res : Result[@pipeline.WaczInspection, @pipeline.PipelineError],
  expected_substr : String,
) -> Unit raise {
  match res {
    Err(@pipeline.WaczError(msg)) => assert_true(msg.contains(expected_substr))
    _ => fail("expected WaczError containing: \{expected_substr}")
  }
}

///|
fn wacz_prop_assert_ok(
  res : Result[@pipeline.WaczInspection, @pipeline.PipelineError],
) -> @pipeline.WaczInspection raise {
  match res {
    Ok(insp) => insp
    Err(@pipeline.WaczError(msg)) => fail("expected Ok, got WaczError: \{msg}")
    Err(_) => fail("expected Ok, got non-WaczError")
  }
}

///|
fn wacz_prop_base() -> (Bytes, @pipeline.WaczPackage) {
  let resp = @codec.build_response(
    record_id="<urn:uuid:wacz-prop-base>",
    date="2026-12-04T03:00:00Z",
    target_uri="https://example.org/sec",
    b"HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\n\r\n<html><head><title>Base</title></head><body>ok</body></html>",
  )
  let gz_wire = @codec.encode_all_gz([resp])
  let gz_recs = @codec.parse_all_gz(gz_wire).unwrap()
  let pkg = @pipeline.package_wacz(gz_recs, gz_wire).unwrap()
  (gz_wire, pkg)
}

///|
fn wacz_prop_count_lines(s : String) -> Int32 {
  let mut n = 0
  for line in s.split("\n") {
    if !line.trim().is_empty() {
      n = n + 1
    }
  }
  n
}

///|
fn wacz_prop_html_resp(
  id : String,
  date : String,
  url : String,
  html : Bytes,
) -> @codec.WarcRecord {
  @codec.build_response(
    record_id="<urn:uuid:\{id}>",
    date~,
    target_uri=url,
    b"HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\n\r\n" + html,
  )
}

///|
test "wacz property: seeded package/verify round-trip and direct-record normalization" {
  for seed in 0..<6 {
    let mut state = 0x13579BDFU + seed.reinterpret_as_uint() * 2654435761U
    let records : Array[@codec.WarcRecord] = []
    let n = 1 + seed % 3
    for j in 0..<n {
      state = state * 1664525U + 1013904223U
      let v = ((state >> 16) & 0x7fffU).reinterpret_as_int()
      let date = if j == 0 && seed % 2 == 0 {
        "2026-12-04T01:30:0\{j}Z"
      } else if j == 1 && seed % 3 == 0 {
        "not-a-date-\{seed}"
      } else if j == 2 && seed % 2 == 1 {
        ""
      } else {
        "2026-12-04T02:0\{j}:00Z"
      }
      let url = "https://example.org/seed/\{seed}/page-\{j}?v=\{v}"
      if j % 3 == 0 {
        let html = "<html><head><title data-x=\">\">Seed \{seed} &amp; \{j}</title></head><body>ok</body></html>"
        let payload = if seed % 2 == 1 && j == 0 {
          let gz_html = @gzip.compress(@utf8.encode(html))
          b"HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Encoding: gzip\r\n\r\n" +
          gz_html
        } else {
          b"HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\n\r\n" +
          @utf8.encode(html)
        }
        records.push(
          @codec.build_response(
            record_id="<urn:uuid:seed-\{seed}-\{j}>",
            date~,
            target_uri=url,
            payload,
          ),
        )
      } else if j % 3 == 1 {
        records.push(
          @codec.build_resource(
            record_id="<urn:uuid:seed-\{seed}-\{j}>",
            date~,
            target_uri=url,
            content_type="text/plain",
            b"resource-\{seed}-\{j}",
          ),
        )
      } else {
        records.push(
          @codec.build_response(
            record_id="<urn:uuid:seed-\{seed}-\{j}>",
            date~,
            target_uri=url,
            b"HTTP/1.1 404 Not Found\r\nContent-Type: text/html\r\n\r\n<title>Missing</title>",
          ),
        )
      }
    }
    let gz_wire = @codec.encode_all_gz(records)
    let parsed = @codec.parse_all_gz(gz_wire).unwrap()
    let warc_name = "../nested/seed-\{seed}.warc.gz"
    let index_name = "nested/seed-\{seed}.cdxj"
    let pkg = @pipeline.package_wacz(
      parsed,
      gz_wire,
      warc_filename=warc_name,
      index_filename=index_name,
      title="Seed \"\{seed}\"\nTitle",
      main_page_url="https://example.org/seed/\{seed}/page-0",
      main_page_date="2026-12-04T01:30:00Z",
    ).unwrap()
    assert_eq(pkg.warc_entry_path, "archive/seed-\{seed}.warc.gz")
    assert_eq(pkg.index_entry_path, "indexes/seed-\{seed}.cdxj")
    let insp = wacz_prop_assert_ok(@pipeline.verify_wacz(pkg.bytes))
    assert_eq(insp.entry_count, 5)
    assert_eq(insp.resource_count, 3)
    let cdxj_count = wacz_prop_count_lines(pkg.cdxj_text)
    assert_true(cdxj_count > 0)
    assert_eq(insp.cdxj_entry_count, cdxj_count)
    assert_eq(insp.range_verified_records, cdxj_count)
    assert_eq(insp.archive_paths, ["archive/seed-\{seed}.warc.gz"])
    assert_eq(insp.index_paths, ["indexes/seed-\{seed}.cdxj"])
    assert_true(insp.pages_jsonl.has_prefix("{\"format\":\"json-pages-1.0\""))

    // Direct-constructed records carry offset=0 / record_length=0; package_wacz
    // must normalize CDXJ pointers from warc_gz_bytes.
    let direct_pkg = @pipeline.package_wacz(
      records,
      gz_wire,
      warc_filename=warc_name,
      index_filename=index_name,
    ).unwrap()
    let direct_insp = wacz_prop_assert_ok(
      @pipeline.verify_wacz(direct_pkg.bytes),
    )
    let direct_count = wacz_prop_count_lines(direct_pkg.cdxj_text)
    assert_true(direct_count > 0)
    assert_eq(direct_insp.cdxj_entry_count, direct_count)
    assert_eq(direct_insp.range_verified_records, direct_count)
    assert_true(
      direct_pkg.cdxj_text.contains(
        "\"length\":\"\{parsed[0].record_length.to_string()}\"",
      ),
    )
    assert_false(direct_pkg.cdxj_text.contains("\"length\":\"0\""))

    let manifests = @pipeline.build_wacz_manifests(
      records,
      gz_wire,
      warc_filename=warc_name,
    )
    assert_true(
      manifests.datapackage_json.contains(
        "\"path\":\"archive/seed-\{seed}.warc.gz\"",
      ),
    )
    assert_true(
      manifests.cdxj_text.contains("\"filename\":\"seed-\{seed}.warc.gz\""),
    )
    assert_true(
      manifests.cdxj_text.contains(
        "\"length\":\"\{parsed[0].record_length.to_string()}\"",
      ),
    )
    assert_false(manifests.cdxj_text.contains("\"length\":\"0\""))
  }
}

///|
test "wacz property: filename sanitization rejects traversal and control chars" {
  let (gz_wire, _) = wacz_prop_base()
  let parsed = @codec.parse_all_gz(gz_wire).unwrap()
  let warc_cases : Array[(String, String)] = [
    ("../nested/crawl.warc.gz", "crawl.warc.gz"),
    ("a\\b\\c.warc.gz", "c.warc.gz"),
    ("..", "data.warc.gz"),
    (".", "data.warc.gz"),
    ("", "data.warc.gz"),
    ("   ", "data.warc.gz"),
    ("bad\u{1}name.warc.gz", "data.warc.gz"),
    ("bad\u{7f}name.warc.gz", "data.warc.gz"),
    ("bad\u{80}name.warc.gz", "data.warc.gz"),
    ("ok.warc.gz", "ok.warc.gz"),
    ("  spaced.warc.gz  ", "spaced.warc.gz"),
  ]
  for c in warc_cases {
    let pkg = @pipeline.package_wacz(parsed, gz_wire, warc_filename=c.0).unwrap()
    assert_eq(pkg.warc_entry_path, "archive/" + c.1)
    let insp = wacz_prop_assert_ok(@pipeline.verify_wacz(pkg.bytes))
    assert_eq(insp.archive_paths, ["archive/" + c.1])
    assert_true(pkg.cdxj_text.contains("\"filename\":\"\{c.1}\""))
    let manifests = @pipeline.build_wacz_manifests(
      parsed,
      gz_wire,
      warc_filename=c.0,
    )
    assert_true(
      manifests.datapackage_json.contains("\"path\":\"archive/\{c.1}\""),
    )
  }
  let index_cases : Array[(String, String)] = [
    ("evil/../x.cdxj", "x.cdxj"),
    ("x.cdx", "x.cdx"),
    ("x.cdxj", "x.cdxj"),
    ("x.txt", "index.cdx"),
    ("bad\u{7f}.cdx", "index.cdx"),
    ("", "index.cdx"),
    ("../", "index.cdx"),
  ]
  for c in index_cases {
    let pkg = @pipeline.package_wacz(parsed, gz_wire, index_filename=c.0).unwrap()
    assert_eq(pkg.index_entry_path, "indexes/" + c.1)
    let insp = wacz_prop_assert_ok(@pipeline.verify_wacz(pkg.bytes))
    assert_eq(insp.index_paths, ["indexes/" + c.1])
  }
}

///|
test "wacz property: pages.jsonl title extraction, date filtering, and dedup" {
  let records : Array[@codec.WarcRecord] = [
    wacz_prop_html_resp(
      "p1", "2026-12-04T01:30:00Z", "https://example.org/p1", b"<title data-x=\">\">Quoted &amp; Title</title>",
    ),
    wacz_prop_html_resp(
      "p2", "2026-12-04T01:30:00Z", "https://example.org/p2", b"<script>var x=\"<title>Fake</title>\";</script><title>Real</title>",
    ),
    wacz_prop_html_resp(
      "p3", "2026-12-04T01:30:00Z", "https://example.org/p3", b"<!-- <title>Fake</title> --><title>Real2</title>",
    ),
    wacz_prop_html_resp(
      "p4", "2026-12-04T01:30:00Z", "https://example.org/p4", b"<title-bar>Not</title-bar><title>Real3</title>",
    ),
    wacz_prop_html_resp(
      "p5", "2026-12-04T01:30:00Z", "https://example.org/p5", b"<TITLE>  Upper\n Title </TITLE>",
    ),
    wacz_prop_html_resp(
      "p6", "2026-12-04T01:30:00Z", "https://example.org/p6", b"<title>No close",
    ),
    wacz_prop_html_resp(
      "p7", "2026-12-04T01:30:00Z", "https://example.org/p7", b"<title></title>",
    ),
    wacz_prop_html_resp(
      "p8", "2026-12-04T01:30:00Z", "https://example.org/p8", b"<title>foo</title >",
    ),
    wacz_prop_html_resp(
      "p9", "2026-12-04T01:30:00Z", "https://example.org/p9", b"<style><title>Fake</title></style><title>Real4</title>",
    ),
    wacz_prop_html_resp(
      "p10", "2026-12-04T01:30:00Z", "https://example.org/p10", b"<textarea><title>Fake</title></textarea><title>Real5</title>",
    ),
    wacz_prop_html_resp(
      "p11", "2026-12-04T01:30:00Z", "https://example.org/p11", b"<title>\xf0\x9f\x9a\x80 &lt;x&gt; &quot;q&quot; &#39;s&#39;</title>",
    ),
    @codec.build_response(
      record_id="<urn:uuid:p12>",
      date="2026-12-04T01:30:00Z",
      target_uri="https://example.org/p12",
      b"HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Encoding: gzip\r\n\r\n" +
      @gzip.compress(b"<title>Gzip Title</title>"),
    ),
    @codec.build_response(
      record_id="<urn:uuid:p13>",
      date="2026-12-04T01:30:00Z",
      target_uri="https://example.org/p13",
      b"HTTP/1.1 404 Not Found\r\nContent-Type: text/html\r\n\r\n<title>Not Found</title>",
    ),
    @codec.build_response(
      record_id="<urn:uuid:p14>",
      date="2026-12-04T01:30:00Z",
      target_uri="https://example.org/p14",
      b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\n\r\n<title>Text</title>",
    ),
    @codec.build_request(
      record_id="<urn:uuid:p15>",
      date="2026-12-04T01:30:00Z",
      target_uri="https://example.org/p15",
      b"GET /p15 HTTP/1.1\r\nHost: example.org\r\n\r\n",
    ),
    wacz_prop_html_resp(
      "p16", "not-a-date", "https://example.org/p16", b"<title>Bad Date</title>",
    ),
    wacz_prop_html_resp(
      "p17", "", "https://example.org/p17", b"<title>Empty Date</title>",
    ),
    wacz_prop_html_resp(
      "p18", "2026-12-04T01:30:00Z", "https://example.org/p1", b"<title>Second</title>",
    ),
    wacz_prop_html_resp(
      "p19", "2026-12-04T01:30:01Z", "https://example.org/p1", b"<title>Later</title>",
    ),
    wacz_prop_html_resp(
      "p20", "2026-12-04T01:30:00Z", "https://example.org/p20", b"<h1>No title</h1>",
    ),
  ]
  let pages = @pipeline.build_wacz_pages_jsonl(records)
  let titles : Map[String, String] = Map([])
  let mut row_count = 0
  let mut line_no = 0
  for raw_line in pages.split("\n") {
    let line = raw_line.trim().to_owned()
    if line.is_empty() {
      continue
    }
    if line_no > 0 {
      let jv = @json.parse(line) catch { _ => fail("invalid pages JSON") }
      let jo = match jv {
        Object(m) => m
        _ => fail("pages row must be object")
      }
      let url = match jo.get("url") {
        Some(String(u)) => u
        _ => fail("pages row missing url")
      }
      let title = match jo.get("title") {
        Some(String(t)) => t
        _ => fail("pages row missing title")
      }
      let ts = match jo.get("ts") {
        Some(String(t)) => t
        _ => fail("pages row missing ts")
      }
      assert_true(ts.length() >= 20 && ts.has_suffix("Z"))
      titles[url + "|" + ts] = title
      row_count = row_count + 1
    }
    line_no = line_no + 1
  }
  assert_eq(row_count, 14)
  assert_eq(
    titles.get("https://example.org/p1|2026-12-04T01:30:00Z"),
    Some("Quoted & Title"),
  )
  assert_eq(
    titles.get("https://example.org/p2|2026-12-04T01:30:00Z"),
    Some("Real"),
  )
  assert_eq(
    titles.get("https://example.org/p3|2026-12-04T01:30:00Z"),
    Some("Real2"),
  )
  assert_eq(
    titles.get("https://example.org/p4|2026-12-04T01:30:00Z"),
    Some("Real3"),
  )
  assert_eq(
    titles.get("https://example.org/p5|2026-12-04T01:30:00Z"),
    Some("Upper Title"),
  )
  assert_eq(
    titles.get("https://example.org/p6|2026-12-04T01:30:00Z"),
    Some("https://example.org/p6"),
  )
  assert_eq(
    titles.get("https://example.org/p7|2026-12-04T01:30:00Z"),
    Some("https://example.org/p7"),
  )
  assert_eq(
    titles.get("https://example.org/p8|2026-12-04T01:30:00Z"),
    Some("foo"),
  )
  assert_eq(
    titles.get("https://example.org/p9|2026-12-04T01:30:00Z"),
    Some("Real4"),
  )
  assert_eq(
    titles.get("https://example.org/p10|2026-12-04T01:30:00Z"),
    Some("Real5"),
  )
  assert_eq(
    titles.get("https://example.org/p11|2026-12-04T01:30:00Z"),
    Some("🚀 <x> \"q\" 's'"),
  )
  assert_eq(
    titles.get("https://example.org/p12|2026-12-04T01:30:00Z"),
    Some("Gzip Title"),
  )
  assert_eq(
    titles.get("https://example.org/p1|2026-12-04T01:30:01Z"),
    Some("Later"),
  )
  assert_eq(
    titles.get("https://example.org/p20|2026-12-04T01:30:00Z"),
    Some("https://example.org/p20"),
  )
  assert_false(pages.contains("Bad Date"))
  assert_false(pages.contains("Empty Date"))
  assert_false(pages.contains("Second"))
  assert_false(pages.contains("Not Found"))
  assert_false(pages.contains("Text"))

  let gz_wire = @codec.encode_all_gz(records)
  let parsed = @codec.parse_all_gz(gz_wire).unwrap()
  let pkg = @pipeline.package_wacz(parsed, gz_wire).unwrap()
  let insp = wacz_prop_assert_ok(@pipeline.verify_wacz(pkg.bytes))
  assert_eq(insp.page_count, 14)
  assert_eq(insp.pages_jsonl, pages)
}

///|
test "wacz property: malformed manifests, digest, and pages JSON matrix" {
  let (gz_wire, pkg) = wacz_prop_base()
  let cdx_bytes = @utf8.encode(pkg.cdxj_text)
  let pages_bytes = @utf8.encode(pkg.pages_jsonl)
  let entries : Array[(String, Bytes)] = [
    ("archive/data.warc.gz", gz_wire),
    ("indexes/index.cdx", cdx_bytes),
    ("pages/pages.jsonl", pages_bytes),
  ]
  let res_warc = wacz_prop_resource_json(
    "data.warc.gz", "archive/data.warc.gz", gz_wire,
  )
  let res_idx = wacz_prop_resource_json(
    "index.cdx", "indexes/index.cdx", cdx_bytes,
  )
  let res_pages = wacz_prop_resource_json(
    "pages.jsonl", "pages/pages.jsonl", pages_bytes,
  )
  let base_resources = [res_warc, res_idx, res_pages]
  let base_prefix = "\"profile\":\"data-package\",\"wacz_version\":\"1.1.1\",\"title\":\"WACZ Property Test\""
  let base_dp = wacz_prop_dp(base_resources)

  // Duplicate keys and BOM in datapackage.json
  let dup_dp = "{\"profile\":\"data-package\",\"profile\":\"data-package\",\"wacz_version\":\"1.1.1\",\"title\":\"x\",\"resources\":[" +
    res_warc +
    "," +
    res_idx +
    "," +
    res_pages +
    "]}"
  wacz_prop_assert_err(
    @pipeline.verify_wacz(wacz_prop_resign(dup_dp, entries)),
    "not valid JSON",
  )
  wacz_prop_assert_err(
    @pipeline.verify_wacz(wacz_prop_resign("\u{FEFF}" + base_dp, entries)),
    "not valid JSON",
  )
  let dup_res_dp = wacz_prop_dp([
    "{\"name\":\"a\",\"name\":\"b\",\"path\":\"archive/data.warc.gz\",\"hash\":\"\{wacz_prop_sha256(gz_wire)}\",\"bytes\":\{gz_wire.length().to_string()}}",
    res_idx,
    res_pages,
  ])
  wacz_prop_assert_err(
    @pipeline.verify_wacz(wacz_prop_resign(dup_res_dp, entries)),
    "not valid JSON",
  )

  // Strict numeric bytes fields
  let pages_hash = wacz_prop_sha256(pages_bytes)
  let pages_len = pages_bytes.length().to_string()
  let float_res = "{\"name\":\"pages.jsonl\",\"path\":\"pages/pages.jsonl\",\"hash\":\"\{pages_hash}\",\"bytes\":12.5}"
  let str_res = "{\"name\":\"pages.jsonl\",\"path\":\"pages/pages.jsonl\",\"hash\":\"\{pages_hash}\",\"bytes\":\"12\"}"
  let neg_res = "{\"name\":\"pages.jsonl\",\"path\":\"pages/pages.jsonl\",\"hash\":\"\{pages_hash}\",\"bytes\":-1}"
  let exp_res = "{\"name\":\"pages.jsonl\",\"path\":\"pages/pages.jsonl\",\"hash\":\"\{pages_hash}\",\"bytes\":1e2}"
  for bad_res in [float_res, str_res, neg_res, exp_res] {
    let dp = wacz_prop_dp([res_warc, res_idx, bad_res])
    wacz_prop_assert_err(
      @pipeline.verify_wacz(wacz_prop_resign(dp, entries)),
      "missing or non-numeric bytes field",
    )
  }
  let exact_str_res = "{\"name\":\"pages.jsonl\",\"path\":\"pages/pages.jsonl\",\"hash\":\"\{pages_hash}\",\"bytes\":\"\{pages_len}\"}"
  wacz_prop_assert_err(
    @pipeline.verify_wacz(
      wacz_prop_resign(
        wacz_prop_dp([res_warc, res_idx, exact_str_res]),
        entries,
      ),
    ),
    "missing or non-numeric bytes field",
  )

  // Resource name and metadata field validation
  let no_name_res = "{\"path\":\"pages/pages.jsonl\",\"hash\":\"\{pages_hash}\",\"bytes\":\{pages_len}}"
  let num_name_res = "{\"name\":123,\"path\":\"pages/pages.jsonl\",\"hash\":\"\{pages_hash}\",\"bytes\":\{pages_len}}"
  for bad_res in [no_name_res, num_name_res] {
    let dp = wacz_prop_dp([res_warc, res_idx, bad_res])
    wacz_prop_assert_err(
      @pipeline.verify_wacz(wacz_prop_resign(dp, entries)),
      "missing name",
    )
  }
  let bad_prefixes : Array[(String, String)] = [
    (
      "\"profile\":\"data-package\",\"wacz_version\":\"1.1.1\",\"title\":123", "title must be a string",
    ),
    (
      "\"profile\":\"data-package\",\"wacz_version\":\"1.1.1\",\"title\":\"x\",\"mainPageUrl\":123",
      "mainPageUrl must be a non-empty string",
    ),
    (
      "\"profile\":\"data-package\",\"wacz_version\":\"1.1.1\",\"title\":\"x\",\"mainPageUrl\":\"\"",
      "mainPageUrl must be a non-empty string",
    ),
    (
      "\"profile\":\"data-package\",\"wacz_version\":\"1.1.1\",\"title\":\"x\",\"mainPageDate\":123",
      "mainPageDate must be a non-empty string",
    ),
    (
      "\"profile\":\"data-package\",\"wacz_version\":\"1.1.1\",\"title\":\"x\",\"mainPageDate\":\"\"",
      "mainPageDate must be a non-empty string",
    ),
    (
      "\"profile\":\"data-package\",\"wacz_version\":\"   \",\"title\":\"x\"", "missing wacz_version",
    ),
    (
      "\"profile\":\"other\",\"wacz_version\":\"1.1.1\",\"title\":\"x\"", "profile must be",
    ),
  ]
  for p in bad_prefixes {
    let dp = wacz_prop_dp_prefix(p.0, base_resources)
    wacz_prop_assert_err(
      @pipeline.verify_wacz(wacz_prop_resign(dp, entries)),
      p.1,
    )
  }
  wacz_prop_assert_err(
    @pipeline.verify_wacz(
      wacz_prop_resign(wacz_prop_dp_prefix(base_prefix, []), entries),
    ),
    "missing non-empty resources",
  )
  let dup_path_dp = wacz_prop_dp([res_warc, res_warc, res_idx, res_pages])
  wacz_prop_assert_err(
    @pipeline.verify_wacz(wacz_prop_resign(dup_path_dp, entries)),
    "duplicate WACZ resource path",
  )
  let self_res = wacz_prop_resource_json(
    "datapackage.json", "datapackage.json", b"{}",
  )
  let self_dp = wacz_prop_dp([res_warc, res_idx, res_pages, self_res])
  wacz_prop_assert_err(
    @pipeline.verify_wacz(wacz_prop_resign(self_dp, entries)),
    "must not list",
  )
  let dot_res = wacz_prop_resource_json(
    "data.warc.gz", "./archive/data.warc.gz", gz_wire,
  )
  let dot_dp = wacz_prop_dp([dot_res, res_idx, res_pages])
  wacz_prop_assert_err(
    @pipeline.verify_wacz(wacz_prop_resign(dot_dp, entries)),
    "invalid WACZ resource path",
  )

  // datapackage-digest.json validation
  let dp_hash = wacz_prop_sha256(@utf8.encode(base_dp))
  let good_dd = "{\"path\":\"datapackage.json\",\"hash\":\"\{dp_hash}\"}"
  wacz_prop_assert_err(
    wacz_prop_verify_dd(
      "{\"path\":\"other.json\",\"hash\":\"\{dp_hash}\"}",
      base_dp,
      entries,
    ),
    "path must be",
  )
  wacz_prop_assert_err(
    wacz_prop_verify_dd(
      "{\"path\":\"datapackage.json\",\"hash\":\"sha256:0000000000000000000000000000000000000000000000000000000000000000\"}",
      base_dp, entries,
    ),
    "SHA-256 mismatch",
  )
  wacz_prop_assert_err(
    wacz_prop_verify_dd(
      "{\"path\":\"datapackage.json\",\"path\":\"datapackage.json\",\"hash\":\"\{dp_hash}\"}",
      base_dp,
      entries,
    ),
    "not valid JSON",
  )
  wacz_prop_assert_err(
    wacz_prop_verify_dd("\u{FEFF}" + good_dd, base_dp, entries),
    "not valid JSON",
  )

  // pages/pages.jsonl validation
  let no_pages_dp = wacz_prop_dp([res_warc, res_idx])
  let no_pages_entries : Array[(String, Bytes)] = [
    ("archive/data.warc.gz", gz_wire),
    ("indexes/index.cdx", cdx_bytes),
  ]
  wacz_prop_assert_err(
    @pipeline.verify_wacz(wacz_prop_resign(no_pages_dp, no_pages_entries)),
    "missing required pages/pages.jsonl",
  )
  let bad_pages_cases : Array[(Bytes, String)] = [
    (@utf8.encode("{\"format\":\"other\"}\n"), "header missing format"),
    (@utf8.encode("{\"format\":\"json-pages-1.0\"}\n{bad\n"), "invalid JSON"),
    (
      @utf8.encode("{\"format\":\"json-pages-1.0\"}\n[]\n"),
      "must be a JSON object",
    ),
    (
      @utf8.encode(
        "{\"format\":\"json-pages-1.0\"}\n{\"url\":\"\",\"ts\":\"2026-12-04T03:00:00Z\"}\n",
      ),
      "missing non-empty url/ts",
    ),
    (
      @utf8.encode(
        "{\"format\":\"json-pages-1.0\"}\n{\"url\":\"https://example.org/x\"}\n",
      ),
      "missing non-empty url/ts",
    ),
    (
      @utf8.encode(
        "{\"format\":\"json-pages-1.0\"}\n{\"url\":123,\"ts\":\"2026-12-04T03:00:00Z\"}\n",
      ),
      "missing non-empty url/ts",
    ),
    (
      @utf8.encode(
        "{\"format\":\"json-pages-1.0\"}\n{\"url\":\"https://example.org/x\",\"ts\":123}\n",
      ),
      "missing non-empty url/ts",
    ),
    (
      @utf8.encode(
        "{\"format\":\"json-pages-1.0\"}\n{\"url\":\"https://example.org/x\",\"ts\":\"2026-12-04T03:00:00Z\",\"title\":123}\n",
      ),
      "title must be a string",
    ),
    (
      @utf8.encode(
        "{\"format\":\"json-pages-1.0\"}\n{\"url\":\"https://example.org/x\",\"url\":\"https://example.org/y\",\"ts\":\"2026-12-04T03:00:00Z\"}\n",
      ),
      "invalid JSON",
    ),
    (@utf8.encode("\u{FEFF}{\"format\":\"json-pages-1.0\"}\n"), "invalid JSON"),
  ]
  for c in bad_pages_cases {
    wacz_prop_assert_err(
      wacz_prop_verify_custom(
        "archive/data.warc.gz",
        gz_wire,
        "indexes/index.cdx",
        cdx_bytes,
        c.0,
        [],
        [],
      ),
      c.1,
    )
  }
  let bad_utf8_buf = @buffer.Buffer()
  bad_utf8_buf.write_bytesview(
    @utf8.encode("{\"format\":\"json-pages-1.0\"}\n")[:],
  )
  bad_utf8_buf.write_byte(b'\xff')
  wacz_prop_assert_err(
    wacz_prop_verify_custom(
      "archive/data.warc.gz",
      gz_wire,
      "indexes/index.cdx",
      cdx_bytes,
      bad_utf8_buf.to_bytes(),
      [],
      [],
    ),
    "not valid UTF-8",
  )
  // Missing title remains accepted for compatibility with existing WACZ samples.
  let no_title_pages = @utf8.encode(
    "{\"format\":\"json-pages-1.0\",\"id\":\"pages\",\"title\":\"All Pages\"}\n{\"url\":\"https://example.org/x\",\"ts\":\"2026-12-04T03:00:00Z\"}\n",
  )
  let no_title_insp = wacz_prop_assert_ok(
    wacz_prop_verify_custom(
      "archive/data.warc.gz",
      gz_wire,
      "indexes/index.cdx",
      cdx_bytes,
      no_title_pages,
      [],
      [],
    ),
  )
  assert_eq(no_title_insp.page_count, 1)
}

///|
test "wacz property: CDXJ line, range, plain WARC, cdx.gz, and index matrix" {
  let (gz_wire, pkg) = wacz_prop_base()
  let pages_bytes = @utf8.encode(pkg.pages_jsonl)
  let rec = @codec.parse_all_gz(gz_wire).unwrap()[0]
  let len_str = gz_wire.length().to_string()
  let valid_row = "org,example)/sec 20261204030000 {\"url\":\"https://example.org/sec\",\"mime\":\"text/html\",\"status\":\"200\",\"filename\":\"data.warc.gz\",\"offset\":\"0\",\"length\":\"\{len_str}\"}\n"
  let verify_cdx = fn(cdx_text : String) {
    wacz_prop_verify_custom(
      "archive/data.warc.gz",
      gz_wire,
      "indexes/index.cdx",
      @utf8.encode(cdx_text),
      pages_bytes,
      [],
      [],
    )
  }
  let base_insp = wacz_prop_assert_ok(verify_cdx(valid_row))
  assert_eq(base_insp.cdxj_entry_count, 1)
  assert_eq(base_insp.range_verified_records, 1)
  assert_eq(base_insp.cdxj_text, valid_row)

  let bad_cdx_cases : Array[(String, String)] = [
    (
      "org,example)/sec 20261204030000 {\"mime\":\"text/html\",\"status\":\"200\",\"filename\":\"data.warc.gz\",\"offset\":\"0\",\"length\":\"\{len_str}\"}\n",
      "missing url",
    ),
    (
      "org,example)/sec 20261204030000 {\"url\":123,\"status\":\"200\",\"filename\":\"data.warc.gz\",\"offset\":\"0\",\"length\":\"\{len_str}\"}\n",
      "missing url",
    ),
    (
      "org,example)/sec 20261204030000 {\"url\":\"\",\"status\":\"200\",\"filename\":\"data.warc.gz\",\"offset\":\"0\",\"length\":\"\{len_str}\"}\n",
      "missing url",
    ),
    (
      "org,example)/sec 20261204030000 {\"url\":\"https://example.org/sec\",\"status\":-1,\"filename\":\"data.warc.gz\",\"offset\":\"0\",\"length\":\"\{len_str}\"}\n",
      "invalid status",
    ),
    (
      "org,example)/sec 20261204030000 {\"url\":\"https://example.org/sec\",\"status\":200.0,\"filename\":\"data.warc.gz\",\"offset\":\"0\",\"length\":\"\{len_str}\"}\n",
      "invalid status",
    ),
    (
      "org,example)/sec 20261204030000 {\"url\":\"https://example.org/sec\",\"status\":2147483648,\"filename\":\"data.warc.gz\",\"offset\":\"0\",\"length\":\"\{len_str}\"}\n",
      "invalid status",
    ),
    (
      "org,example)/sec 20261204030000 {\"url\":\"https://example.org/sec\",\"status\":\"abc\",\"filename\":\"data.warc.gz\",\"offset\":\"0\",\"length\":\"\{len_str}\"}\n",
      "invalid status",
    ),
    (
      "org,example)/sec {20261204030000} {\"url\":\"https://example.org/sec\",\"filename\":\"data.warc.gz\",\"offset\":\"0\",\"length\":\"\{len_str}\"}\n",
      "malformed CDXJ line",
    ),
    (
      " 20261204030000 {\"url\":\"https://example.org/sec\",\"filename\":\"data.warc.gz\",\"offset\":\"0\",\"length\":\"\{len_str}\"}\n",
      "malformed CDXJ line",
    ),
    ("org,example)/sec\n", "malformed CDXJ line"),
    ("org,example)/sec 20261204030000 {bad\n", "invalid JSON payload"),
    ("org,example)/sec 20261204030000 []\n", "must be an object"),
    (
      "org,example)/sec 20261204030000 {\"url\":\"a\",\"url\":\"b\",\"filename\":\"data.warc.gz\",\"offset\":\"0\",\"length\":\"\{len_str}\"}\n",
      "invalid JSON payload",
    ),
    (
      "org,example)/sec 20261204030000 {\"url\":\"https://example.org/sec\",\"filename\":\"data.warc.gz\",\"offset\":0.0,\"length\":\"\{len_str}\"}\n",
      "missing or invalid offset",
    ),
    (
      "org,example)/sec 20261204030000 {\"url\":\"https://example.org/sec\",\"filename\":\"data.warc.gz\",\"offset\":-1,\"length\":\"\{len_str}\"}\n",
      "missing or invalid offset",
    ),
    (
      "org,example)/sec 20261204030000 {\"url\":\"https://example.org/sec\",\"filename\":\"data.warc.gz\",\"offset\":\"0\",\"length\":\"0\"}\n",
      "length > 0",
    ),
    (
      "org,example)/sec 20261204030000 {\"url\":\"https://example.org/sec\",\"filename\":\"data.warc.gz\",\"offset\":\"0\",\"length\":1.0}\n",
      "missing or invalid length",
    ),
    (
      "org,example)/sec 20261204030000 {\"url\":\"https://example.org/sec\",\"filename\":\"../evil.warc.gz\",\"offset\":\"0\",\"length\":\"\{len_str}\"}\n",
      "safe bare basename",
    ),
    (
      "org,example)/sec 20261204030000 {\"url\":\"https://example.org/sec\",\"offset\":\"0\",\"length\":\"\{len_str}\"}\n",
      "missing filename",
    ),
    (
      "org,example)/sec 20261204030000 {\"url\":\"https://example.org/sec\",\"filename\":\"evil.warc.gz\",\"offset\":\"0\",\"length\":\"\{len_str}\"}\n",
      "not verified in datapackage.json",
    ),
  ]
  for c in bad_cdx_cases {
    wacz_prop_assert_err(verify_cdx(c.0), c.1)
  }
  // status null/missing/numeric/string and numeric offset are accepted
  let ok_variants : Array[String] = [
    "org,example)/sec 20261204030000 {\"url\":\"https://example.org/sec\",\"status\":null,\"filename\":\"data.warc.gz\",\"offset\":\"0\",\"length\":\"\{len_str}\"}\n",
    "org,example)/sec 20261204030000 {\"url\":\"https://example.org/sec\",\"filename\":\"data.warc.gz\",\"offset\":\"0\",\"length\":\"\{len_str}\"}\n",
    "org,example)/sec 20261204030000 {\"url\":\"https://example.org/sec\",\"status\":200,\"filename\":\"data.warc.gz\",\"offset\":0,\"length\":\{len_str}}\n",
  ]
  for row in ok_variants {
    let insp = wacz_prop_assert_ok(verify_cdx(row))
    assert_eq(insp.cdxj_entry_count, 1)
  }

  // Truncated gzip slice
  let short_len = (gz_wire.length() - 1).to_string()
  let short_row = "org,example)/sec 20261204030000 {\"url\":\"https://example.org/sec\",\"filename\":\"data.warc.gz\",\"offset\":\"0\",\"length\":\"\{short_len}\"}\n"
  wacz_prop_assert_err(verify_cdx(short_row), "failed decompression")

  // Gzip slice with WARC/ magic but truncated WARC header
  let trunc_warc_gz = @gzip.compress(b"WARC/1.1\r\nWARC-Type: response\r\n")
  let trunc_row = "org,example)/sec 20261204030000 {\"url\":\"https://example.org/sec\",\"filename\":\"data.warc.gz\",\"offset\":\"0\",\"length\":\"\{trunc_warc_gz.length().to_string()}\"}\n"
  wacz_prop_assert_err(
    wacz_prop_verify_custom(
      "archive/data.warc.gz",
      trunc_warc_gz,
      "indexes/index.cdx",
      @utf8.encode(trunc_row),
      pages_bytes,
      [],
      [],
    ),
    "not a valid WARC record",
  )

  // Gzip slice with a valid WARC record plus trailing garbage
  let garbage_gz = @gzip.compress(@codec.encode_record(rec) + b"GARBAGE")
  let garbage_row = "org,example)/sec 20261204030000 {\"url\":\"https://example.org/sec\",\"filename\":\"data.warc.gz\",\"offset\":\"0\",\"length\":\"\{garbage_gz.length().to_string()}\"}\n"
  wacz_prop_assert_err(
    wacz_prop_verify_custom(
      "archive/data.warc.gz",
      garbage_gz,
      "indexes/index.cdx",
      @utf8.encode(garbage_row),
      pages_bytes,
      [],
      [],
    ),
    "not a valid WARC record",
  )

  // Plain WARC archive slice validation
  let plain_wire = @codec.encode_record(rec)
  let plain_row = "org,example)/sec 20261204030000 {\"url\":\"https://example.org/sec\",\"filename\":\"data.warc\",\"offset\":\"0\",\"length\":\"\{plain_wire.length().to_string()}\"}\n"
  let plain_insp = wacz_prop_assert_ok(
    wacz_prop_verify_custom(
      "archive/data.warc",
      plain_wire,
      "indexes/index.cdx",
      @utf8.encode(plain_row),
      pages_bytes,
      [],
      [],
    ),
  )
  assert_eq(plain_insp.range_verified_records, 1)
  // py-wacz CDXJ lengths may exclude the trailing CRLFCRLF separator.
  let plain_no_sep_row = "org,example)/sec 20261204030000 {\"url\":\"https://example.org/sec\",\"filename\":\"data.warc\",\"offset\":\"0\",\"length\":\"\{(plain_wire.length() - 4).to_string()}\"}\n"
  let plain_no_sep_insp = wacz_prop_assert_ok(
    wacz_prop_verify_custom(
      "archive/data.warc",
      plain_wire,
      "indexes/index.cdx",
      @utf8.encode(plain_no_sep_row),
      pages_bytes,
      [],
      [],
    ),
  )
  assert_eq(plain_no_sep_insp.range_verified_records, 1)
  let gz_no_sep = @gzip.compress(plain_wire[0:plain_wire.length() - 4])
  let gz_no_sep_row = "org,example)/sec 20261204030000 {\"url\":\"https://example.org/sec\",\"filename\":\"data.warc.gz\",\"offset\":\"0\",\"length\":\"\{gz_no_sep.length().to_string()}\"}\n"
  let gz_no_sep_insp = wacz_prop_assert_ok(
    wacz_prop_verify_custom(
      "archive/data.warc.gz",
      gz_no_sep,
      "indexes/index.cdx",
      @utf8.encode(gz_no_sep_row),
      pages_bytes,
      [],
      [],
    ),
  )
  assert_eq(gz_no_sep_insp.range_verified_records, 1)
  let plain_short_row = "org,example)/sec 20261204030000 {\"url\":\"https://example.org/sec\",\"filename\":\"data.warc\",\"offset\":\"0\",\"length\":\"\{(plain_wire.length() - 1).to_string()}\"}\n"
  wacz_prop_assert_err(
    wacz_prop_verify_custom(
      "archive/data.warc",
      plain_wire,
      "indexes/index.cdx",
      @utf8.encode(plain_short_row),
      pages_bytes,
      [],
      [],
    ),
    "not a valid WARC record",
  )
  let plain_garbage = plain_wire + b"GARBAGE"
  let plain_garbage_row = "org,example)/sec 20261204030000 {\"url\":\"https://example.org/sec\",\"filename\":\"data.warc\",\"offset\":\"0\",\"length\":\"\{plain_garbage.length().to_string()}\"}\n"
  wacz_prop_assert_err(
    wacz_prop_verify_custom(
      "archive/data.warc",
      plain_garbage,
      "indexes/index.cdx",
      @utf8.encode(plain_garbage_row),
      pages_bytes,
      [],
      [],
    ),
    "not a valid WARC record",
  )

  // Multi-record gzip member slice is accepted
  let rec2 = @codec.build_response(
    record_id="<urn:uuid:wacz-prop-second>",
    date="2026-12-04T03:00:01Z",
    target_uri="https://example.org/second",
    b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\n\r\nsecond",
  )
  let two_gz = @gzip.compress(
    @codec.encode_record(rec) + @codec.encode_record(rec2),
  )
  let two_row = "org,example)/sec 20261204030000 {\"url\":\"https://example.org/sec\",\"filename\":\"data.warc.gz\",\"offset\":\"0\",\"length\":\"\{two_gz.length().to_string()}\"}\n"
  let two_insp = wacz_prop_assert_ok(
    wacz_prop_verify_custom(
      "archive/data.warc.gz",
      two_gz,
      "indexes/index.cdx",
      @utf8.encode(two_row),
      pages_bytes,
      [],
      [],
    ),
  )
  assert_eq(two_insp.range_verified_records, 1)

  // cdx.gz index and unrecognized indexes/* accounting
  let cdx_gz = @gzip.compress(@utf8.encode(valid_row))
  let cdx_gz_insp = wacz_prop_assert_ok(
    wacz_prop_verify_custom(
      "archive/data.warc.gz",
      gz_wire,
      "indexes/index.cdx.gz",
      cdx_gz,
      pages_bytes,
      [],
      [],
    ),
  )
  assert_eq(cdx_gz_insp.index_paths, ["indexes/index.cdx.gz"])
  assert_eq(cdx_gz_insp.cdxj_text, valid_row)
  let extra_insp = wacz_prop_assert_ok(
    wacz_prop_verify_custom(
      "archive/data.warc.gz",
      gz_wire,
      "indexes/index.cdx",
      @utf8.encode(valid_row),
      pages_bytes,
      [("indexes/notes.txt", b"notes")],
      [],
    ),
  )
  assert_eq(extra_insp.index_paths, ["indexes/index.cdx", "indexes/notes.txt"])
  wacz_prop_assert_err(
    wacz_prop_verify_custom(
      "archive/data.warc.gz",
      gz_wire,
      "indexes/notes.txt",
      b"notes",
      pages_bytes,
      [],
      [],
    ),
    "no valid CDX/CDXJ index",
  )
}

///|
test "wacz property: ZIP tamper, truncation, unlisted entries, and mutation fuzz" {
  let (gz_wire, pkg) = wacz_prop_base()
  let z = @zip.ZipArchive::parse(pkg.bytes).unwrap()
  let targets = [
    "datapackage.json", "datapackage-digest.json", "archive/data.warc.gz", "indexes/index.cdx",
    "pages/pages.jsonl",
  ]
  for name in targets {
    let meta = z.find(name).unwrap()
    let idx = meta.data_offset.to_int() + 1
    assert_true(idx < pkg.bytes.length())
    let bad = Bytes::makei(pkg.bytes.length(), i => {
      if i == idx {
        (pkg.bytes[i].to_int() ^ 0x01).to_byte()
      } else {
        pkg.bytes[i]
      }
    })
    assert_true(@pipeline.verify_wacz(bad) is Err(@pipeline.WaczError(_)))
  }
  let trunc_lens = [0, 1, 10, pkg.bytes.length() / 2, pkg.bytes.length() - 1]
  for n in trunc_lens {
    assert_true(
      @pipeline.verify_wacz(pkg.bytes[:n]) is Err(@pipeline.WaczError(_)),
    )
  }
  let mut state = 0x2468ACE1U
  for _ in 0..<64 {
    state = state * 1664525U + 1013904223U
    let pos = (state % pkg.bytes.length().reinterpret_as_uint()).reinterpret_as_int()
    state = state * 1664525U + 1013904223U
    let mask = ((state >> 24) & 0xffU).reinterpret_as_int()
    let bad = Bytes::makei(pkg.bytes.length(), i => {
      if i == pos {
        (pkg.bytes[i].to_int() ^ mask).to_byte()
      } else {
        pkg.bytes[i]
      }
    })
    match @pipeline.verify_wacz(bad) {
      Ok(_) => ()
      Err(_) => ()
    }
  }
  // Unlisted ZIP entry is rejected even when datapackage.json is re-signed.
  let cdx_bytes = @utf8.encode(pkg.cdxj_text)
  let pages_bytes = @utf8.encode(pkg.pages_jsonl)
  let dp = wacz_prop_dp([
    wacz_prop_resource_json("data.warc.gz", "archive/data.warc.gz", gz_wire),
    wacz_prop_resource_json("index.cdx", "indexes/index.cdx", cdx_bytes),
    wacz_prop_resource_json("pages.jsonl", "pages/pages.jsonl", pages_bytes),
  ])
  let unlisted = wacz_prop_resign(dp, [
    ("archive/data.warc.gz", gz_wire),
    ("indexes/index.cdx", cdx_bytes),
    ("pages/pages.jsonl", pages_bytes),
    ("extra/smuggled.txt", b"unhashed"),
  ])
  wacz_prop_assert_err(@pipeline.verify_wacz(unlisted), "unlisted file")
}

///|
test "wacz property: build_wacz_manifests direct records and empty archive" {
  let resp = @codec.build_response(
    record_id="<urn:uuid:wacz-prop-manifest>",
    date="2026-12-04T05:00:00Z",
    target_uri="https://example.org/manifest",
    b"HTTP/1.1 200 OK\r\nContent-Type: text/html\r\n\r\n<title>Manifest</title>",
  )
  let gz_wire = @codec.encode_all_gz([resp])
  let manifests = @pipeline.build_wacz_manifests(
    [resp],
    gz_wire,
    warc_filename="../nested/manifest.warc.gz",
  )
  assert_true(
    manifests.datapackage_json.contains("\"path\":\"archive/manifest.warc.gz\""),
  )
  assert_true(
    manifests.cdxj_text.contains(
      "\"length\":\"\{gz_wire.length().to_string()}\"",
    ),
  )
  let dp_hash = wacz_prop_sha256(@utf8.encode(manifests.datapackage_json))
  assert_true(
    manifests.datapackage_digest_json.contains("\"hash\":\"\{dp_hash}\""),
  )
  let empty = @pipeline.build_wacz_manifests([], b"")
  assert_eq(empty.cdxj_text, "")
  assert_true(
    empty.datapackage_json.contains(
      "\"path\":\"indexes/index.cdxj\",\"hash\":\"sha256:e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855\",\"bytes\":0",
    ),
  )
  let empty_pkg = @pipeline.package_wacz([], b"").unwrap()
  let empty_insp = wacz_prop_assert_ok(@pipeline.verify_wacz(empty_pkg.bytes))
  assert_eq(empty_insp.cdxj_entry_count, 0)
  assert_eq(empty_insp.page_count, 0)
  assert_eq(empty_insp.entry_count, 5)
  let empty_pages = @pipeline.build_wacz_pages_jsonl([])
  assert_eq(
    empty_pages, "{\"format\":\"json-pages-1.0\",\"id\":\"pages\",\"title\":\"All Pages\"}\n",
  )
}
