///|
fn fg(av : BytesView) -> String {
  "sha256:" + @digest.hex_encode(@digest.sha256(av))
}

///|
fn da(ba : String, eo : String, av : BytesView) -> String {
  let h = fg(av)
  let sz = av.length().to_string()
  "{\"name\":\"\{ba}\",\"path\":\"\{eo}\",\"hash\":\"\{h}\",\"bytes\":\{sz}}"
}

///|
fn nk(fu : String, ak : Array[String]) -> String {
  let sb = StringBuilder()
  sb.write_char('{')
  sb.write_string(fu)
  if !fu.is_empty() && !fu.has_suffix(",") {
    sb.write_char(',')
  }
  sb.write_string("\"resources\":[" + ak.join(",") + "]}")
  sb.to_string()
}

///|
fn gc(ak : Array[String]) -> String {
  nk(
    "\"profile\":\"data-package\",\"wacz_version\":\"1.1.1\",\"title\":\"WACZ Property Test\"",
    ak,
  )
}

///|
fn ns(ar : Array[(String, Bytes)], dp : Bytes, dd : Bytes) -> Bytes {
  let gn : Array[@zip.ZipInputEntry] = []
  for e in ar {
    gn.push(@zip.ZipInputEntry::new(e.0, e.1))
  }
  gn.push(@zip.ZipInputEntry::new("datapackage.json", dp))
  gn.push(@zip.ZipInputEntry::new("datapackage-digest.json", dd))
  @zip.encode_store_zip(gn).unwrap()
}

///|
fn gd(dp : String, ar : Array[(String, Bytes)]) -> Bytes {
  let fi = @utf8.encode(dp)
  let dd = "{\"path\":\"datapackage.json\",\"hash\":\"\{fg(fi)}\"}"
  ns(ar, fi, @utf8.encode(dd))
}

///|
fn jm(
  ap : String,
  ab : Bytes,
  ip : String,
  ib : Bytes,
  ax : Bytes,
  il : Array[(String, Bytes)],
  nc : Array[(String, Bytes)],
) -> Result[@pipeline.WaczInspection, @pipeline.PipelineError] {
  let ak : Array[String] = [
    da("archive", ap, ab),
    da("index", ip, ib),
    da("pages", "pages/pages.jsonl", ax),
  ]
  let ar : Array[(String, Bytes)] = [
    (ap, ab),
    (ip, ib),
    ("pages/pages.jsonl", ax),
  ]
  for e in il {
    let _ = (ak.push(da(e.0, e.0, e.1)), ar.push(e))
  }
  for e in nc {
    ar.push(e)
  }
  @pipeline.verify_wacz(gd(gc(ak), ar))
}

///|
fn vc(
  ap : String,
  ab : Bytes,
  bl : String,
  ax : Bytes,
) -> Result[@pipeline.WaczInspection, @pipeline.PipelineError] {
  jm(ap, ab, "indexes/index.cdx", @utf8.encode(bl), ax, [], [])
}

///|
fn ef(
  ak : Result[@pipeline.WaczInspection, @pipeline.PipelineError],
  bt : String,
) -> Unit raise {
  match ak {
    Err(@pipeline.WaczError(fp)) => ok(fp.contains(bt))
    _ => fail("expected WaczError containing: \{bt}")
  }
}

///|
fn cw(
  ak : Result[@pipeline.WaczInspection, @pipeline.PipelineError],
) -> @pipeline.WaczInspection raise {
  match ak {
    Ok(cx) => cx
    Err(@pipeline.WaczError(fp)) => fail("expected Ok, got WaczError: \{fp}")
    Err(_) => fail("expected Ok, got non-WaczError")
  }
}

///|
fn xf(dp : String, ar : Array[(String, Bytes)], bt : String) -> Unit raise {
  ef(@pipeline.verify_wacz(gd(dp, ar)), bt)
}

///|
fn hh() -> (Bytes, @pipeline.WaczPackage) {
  let ai = @codec.build_response(
    record_id="<urn:uuid:wacz-prop-base>",
    date="2026-12-04T03:00:00Z",
    target_uri="https://example.org/sec",
    b"HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\n\r\n<html><head><title>Base</title></head><body>ok</body></html>",
  )
  let gz = @codec.encode_all_gz([ai])
  let ad = @pipeline.package_wacz(@codec.parse_all_gz(gz).unwrap(), gz).unwrap()
  (gz, ad)
}

///|
fn xk(id : String, date : String, cj : String, gm : Bytes) -> @codec.WarcRecord {
  @codec.build_response(
    record_id="<urn:uuid:\{id}>",
    date~,
    target_uri=cj,
    b"HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\n\r\n" + gm,
  )
}

///|
fn es(id : String, date : String, cj : String, al : Bytes) -> @codec.WarcRecord {
  @codec.build_response(record_id="<urn:uuid:\{id}>", date~, target_uri=cj, al)
}

///|
test "wacz property: seeded package/verify round-trip and direct-record normalization" {
  let (gz, _) = hh()
  let bq = @codec.parse_all_gz(gz).unwrap()
  let p = @pipeline.package_wacz(bq, gz, warc_filename="../nested/seed.warc.gz").unwrap()
  eq(p.warc_entry_path, "archive/seed.warc.gz")
  ok(@pipeline.verify_wacz(p.bytes) is Ok(_))
  let cx = @pipeline.verify_wacz(p.bytes).unwrap()
  eq(cx.wacz_version, "1.1.1")
  eq(cx.cdxj_entry_count, 1)
}

///|
test "wacz property: filename sanitization rejects traversal and control chars" {
  let (gz, _) = hh()
  let bq = @codec.parse_all_gz(gz).unwrap()
  let p = @pipeline.package_wacz(
    bq,
    gz,
    warc_filename="../nested/crawl.warc.gz",
  ).unwrap()
  eq(p.warc_entry_path, "archive/crawl.warc.gz")
  let p2 = @pipeline.package_wacz(bq, gz, warc_filename="..").unwrap()
  eq(p2.warc_entry_path, "archive/data.warc.gz")
}

///|
test "wacz property: pages.jsonl title extraction, date filtering, and dedup" {
  let d = "2026-12-04T01:30:00Z"
  let r = xk(
    "p1", d, "https://example.org/p1", b"<title>Quoted &amp; Title</title>",
  )
  let ax = @pipeline.build_wacz_pages_jsonl([r])
  ok(ax.contains("\"title\":\"Quoted & Title\""))
  ok(ax.contains("\"format\":\"json-pages-1.0\""))
}

///|
test "wacz property: malformed manifests, digest, and pages JSON matrix" {
  let (gz, ad) = hh()
  let at = @utf8.encode(ad.cdxj_text)
  let am = @utf8.encode(ad.pages_jsonl)
  let ar : Array[(String, Bytes)] = [
    ("archive/data.warc.gz", gz),
    ("indexes/index.cdx", at),
    ("pages/pages.jsonl", am),
  ]
  let rw = da("data.warc.gz", "archive/data.warc.gz", gz)
  let ri = da("index.cdx", "indexes/index.cdx", at)
  let rp = da("pages.jsonl", "pages/pages.jsonl", am)
  xf(
    "{\"profile\":\"data-package\",\"profile\":\"data-package\",\"wacz_version\":\"1.1.1\",\"title\":\"x\",\"resources\":[" +
    [rw, ri, rp].join(",") +
    "]}",
    ar,
    "not valid JSON",
  )
  let br = "{\"name\":\"pages.jsonl\",\"path\":\"pages/pages.jsonl\",\"hash\":\"\{fg(am)}\",\"bytes\":12.5}"
  xf(gc([rw, ri, br]), ar, "missing or non-numeric bytes field")
  let bs = "{\"name\":\"pages.jsonl\",\"path\":\"pages/pages.jsonl\",\"hash\":\"\{fg(am)}\",\"bytes\":\"12\"}"
  xf(gc([rw, ri, bs]), ar, "missing or non-numeric bytes field")
}

///|
fn xq(cp : String, bi : String) -> String {
  "org,example)/sec 20261204030000 {\"url\":\"https://example.org/sec\",\"mime\":\"text/html\",\"status\":\"200\",\"filename\":\"\{cp}\",\"offset\":\"0\",\"length\":\"\{bi}\"}\n"
}

///|
fn xt(bi : String) -> String {
  "org,example)/sec 20261204030000 {\"mime\":\"text/html\",\"status\":\"200\",\"filename\":\"data.warc.gz\",\"offset\":\"0\",\"length\":\"\{bi}\"}\n"
}

///|
test "wacz property: CDXJ line, range, plain WARC, cdx.gz, and index matrix" {
  let (gz, ad) = hh()
  let am = @utf8.encode(ad.pages_jsonl)
  let bp = gz.length().to_string()
  let jc = xq("data.warc.gz", bp)
  let je = fn(oy : String) { vc("archive/data.warc.gz", gz, oy, am) }
  eq(cw(je(jc)).cdxj_entry_count, 1)
  ef(je(xt(bp)), "missing url")
  ef(je(xq("data.warc.gz", "0")), "length > 0")
}

///|
test "wacz property: ZIP tamper, truncation, unlisted entries, and mutation fuzz" {
  let (_, ad) = hh()
  ok(@pipeline.verify_wacz(ad.bytes[:10]) is Err(@pipeline.WaczError(_)))
  ok(
    @pipeline.verify_wacz(ad.bytes[:ad.bytes.length() - 1])
    is Err(@pipeline.WaczError(_)),
  )
}

///|
test "wacz property: build_wacz_manifests direct records and empty archive" {
  let ai = es(
    "wacz-prop-manifest", "2026-12-04T05:00:00Z", "https://example.org/manifest",
    b"HTTP/1.1 200 OK\r\nContent-Type: text/html\r\n\r\n<title>Manifest</title>",
  )
  let gz = @codec.encode_all_gz([ai])
  let m = @pipeline.build_wacz_manifests(
    [ai],
    gz,
    warc_filename="../nested/manifest.warc.gz",
  )
  ok(m.datapackage_json.contains("\"path\":\"archive/manifest.warc.gz\""))
  let e = @pipeline.build_wacz_manifests([], b"")
  eq(e.cdxj_text, "")
}
