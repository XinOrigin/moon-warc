///|
test "package_wacz and verify_wacz round-trip with ReplayWeb.page zero-RTT layout and HTML title extraction" {
  let fv = @codec.build_request(
    record_id="<urn:uuid:wacz-req-1>",
    date="2026-12-04T01:30:00Z",
    target_uri="https://archive.example.org/home",
    concurrent_to="<urn:uuid:wacz-resp-1>",
    b"GET /home HTTP/1.1\r\nHost: archive.example.org\r\n\r\n",
  )
  let ai = @codec.build_response(
    record_id="<urn:uuid:wacz-resp-1>",
    date="2026-12-04T01:30:00Z",
    target_uri="https://archive.example.org/home",
    concurrent_to="<urn:uuid:wacz-req-1>",
    b"HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\n\r\n<!doctype html><html><head><TITLE>  MoonBit &amp; WARC  </TITLE></head><body>Hi</body></html>",
  )
  let aj = @codec.encode_all_gz([fv, ai])
  let en = @codec.parse_all_gz(aj).unwrap()
  let ad = @pipeline.package_wacz(
    en,
    aj,
    warc_filename="../nested/crawl.warc.gz",
    title="MoonBit WACZ Test",
    main_page_url="https://archive.example.org/home",
    main_page_date="2026-12-04T01:30:00Z",
  ).unwrap()
  eq(ad.warc_entry_path, "archive/crawl.warc.gz")
  eq(ad.index_entry_path, "indexes/index.cdx")
  eq(ad.pages_entry_path, "pages/pages.jsonl")
  ok(ad.pages_jsonl.contains("\"format\":\"json-pages-1.0\""))
  ok(ad.pages_jsonl.contains("\"title\":\"MoonBit & WARC\""))
  ok(ad.pages_jsonl.contains("\"ts\":\"2026-12-04T01:30:00Z\""))
  ok(!ad.cdxj_text.contains("\"filename\":\"archive/"))
  ok(ad.cdxj_text.contains("\"filename\":\"crawl.warc.gz\""))
  let cx = @pipeline.verify_wacz(ad.bytes).unwrap()
  eq(cx.wacz_version, "1.1.1")
  let _ = (eq(cx.title, Some("MoonBit WACZ Test")), eq(cx.entry_count, 5))
  let _ = (eq(cx.resource_count, 3), eq(cx.page_count, 1))
  let _ = (eq(cx.cdxj_entry_count, 1), eq(cx.range_verified_records, 1))
  let z = @zip.ZipArchive::parse(ad.bytes).unwrap()
  let wm = z.find("archive/crawl.warc.gz").unwrap()
  let _ = (eq(wm.compression_method, 0), eq(wm.gp_flags, 0x0800))
  eq(wm.extra_field_length, 0)
}

///|
test "verify_wacz rejects tampered datapackage.json or archive payload bytes" {
  let ai = @codec.build_response(
    record_id="<urn:uuid:wacz-tamper-1>",
    date="2026-12-04T02:00:00Z",
    target_uri="https://example.org/tamper",
    b"HTTP/1.1 200 OK\r\nContent-Type: text/html\r\n\r\n<html><body>ok</body></html>",
  )
  let aj = @codec.encode_all_gz([ai])
  let en = @codec.parse_all_gz(aj).unwrap()
  let ad = @pipeline.package_wacz(en, aj).unwrap()
  let z = @zip.ZipArchive::parse(ad.bytes).unwrap()
  let px = z.find("datapackage.json").unwrap()
  let rn = px.data_offset.to_int() + 5
  let bu = Bytes::makei(ad.bytes.length(), i => {
    if i == rn {
      (ad.bytes[i].to_int() ^ 0x01).to_byte()
    } else {
      ad.bytes[i]
    }
  })
  ok(@pipeline.verify_wacz(bu) is Err(@pipeline.WaczError(_)))
}

///|
fn bk(aq : @buffer.Buffer, v : Int32) -> Unit {
  aq.write_byte((v & 0xff).to_byte())
  aq.write_byte(((v >> 8) & 0xff).to_byte())
}

///|
fn cq(aq : @buffer.Buffer, v : UInt32) -> Unit {
  aq.write_byte((v & 0xffU).to_byte())
  aq.write_byte(((v >> 8) & 0xffU).to_byte())
  aq.write_byte(((v >> 16) & 0xffU).to_byte())
  aq.write_byte(((v >> 24) & 0xffU).to_byte())
}

///|
fn jh(av : BytesView) -> String {
  "sha256:" + @digest.hex_encode(@digest.sha256(av))
}

///|
fn jg(av : BytesView) -> String {
  "md5:" + @digest.hex_encode(@digest.md5(av))
}

///|
fn nh(h : String, ba : String, eo : String, av : BytesView) -> String {
  let sz = av.length().to_string()
  "{\"name\":\"\{ba}\",\"path\":\"\{eo}\",\"hash\":\"\{h}\",\"bytes\":\{sz}}"
}

///|
fn gb(ba : String, eo : String, av : BytesView) -> String {
  nh(jg(av), ba, eo, av)
}

///|
fn ay(ba : String, eo : String, av : BytesView) -> String {
  nh(jh(av), ba, eo, av)
}

///|
fn dm(ak : Array[String]) -> String {
  "{\"profile\":\"data-package\",\"wacz_version\":\"1.1.1\",\"title\":\"WACZ Hardening Test\",\"resources\":[" +
  ak.join(",") +
  "]}"
}

///|
fn jf(ar : Array[(String, Bytes)], raw_deflate_names : Array[String]) -> Bytes {
  let w = @buffer.Buffer()
  let kc : Array[Bytes] = []
  let kb : Array[Int32] = []
  let jz : Array[UInt32] = []
  let jy : Array[UInt32] = []
  let kd : Array[UInt32] = []
  let ka : Array[UInt32] = []
  let mut gh = 0
  for ql in ar {
    let (ba, gv) = ql
    let nd = raw_deflate_names.contains(ba)
    let kj = if nd { 8 } else { 0 }
    let hw = if nd { @gzip.deflate_raw(gv, level=6) } else { gv }
    let gq = @utf8.encode(ba)
    let km = @gzip.crc32(gv)
    let kk = hw.length().reinterpret_as_uint()
    let na = gv.length().reinterpret_as_uint()
    let tk = gh.reinterpret_as_uint()
    let _ = (cq(w, 0x04034b50U), bk(w, 20))
    let _ = (bk(w, 0x0800), bk(w, kj))
    let _ = (bk(w, 0), bk(w, 0x0021))
    let _ = (cq(w, km), cq(w, kk))
    cq(w, na)
    bk(w, gq.length())
    let _ = (bk(w, 0), w.write_bytesview(gq[:]))
    w.write_bytesview(hw[:])
    gh = gh + 30 + gq.length() + hw.length()
    let _ = (kc.push(gq), kb.push(kj))
    let _ = (jz.push(km), jy.push(kk))
    let _ = (kd.push(na), ka.push(tk))
  }
  let ow = gh.reinterpret_as_uint()
  let mut hp = 0
  for i in 0..<ar.length() {
    let nb = kc[i]
    let _ = (cq(w, 0x02014b50U), bk(w, 0x0314))
    let _ = (bk(w, 20), bk(w, 0x0800))
    let _ = (bk(w, kb[i]), bk(w, 0))
    let _ = (bk(w, 0x0021), cq(w, jz[i]))
    cq(w, jy[i])
    cq(w, kd[i])
    let _ = (bk(w, nb.length()), bk(w, 0))
    let _ = (bk(w, 0), bk(w, 0))
    let _ = (bk(w, 0), cq(w, 0x81a40000U))
    cq(w, ka[i])
    w.write_bytesview(nb[:])
    hp = hp + 46 + nb.length()
  }
  let _ = (cq(w, 0x06054b50U), bk(w, 0))
  let _ = (bk(w, 0), bk(w, ar.length()))
  bk(w, ar.length())
  cq(w, hp.reinterpret_as_uint())
  let _ = (cq(w, ow), bk(w, 0))
  w.to_bytes()
}

///|
fn dw(
  dp : String,
  ar : Array[(String, Bytes)],
  raw_deflate_names~ : Array[String] = [],
) -> Bytes {
  let fi = @utf8.encode(dp)
  let dd = "{\"path\":\"datapackage.json\",\"hash\":\"" + jh(fi) + "\"}"
  let co = ar.copy()
  co.push(("datapackage.json", fi))
  co.push(("datapackage-digest.json", @utf8.encode(dd)))
  jf(co, raw_deflate_names)
}

///|
fn fe() -> (Bytes, @pipeline.WaczPackage) {
  let ai = @codec.build_response(
    record_id="<urn:uuid:wacz-sec-resp-1>",
    date="2026-12-04T03:00:00Z",
    target_uri="https://example.org/sec",
    b"HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\n\r\n<html><head><title>Sec Test</title></head><body>Hello</body></html>",
  )
  let aj = @codec.encode_all_gz([ai])
  let en = @codec.parse_all_gz(aj).unwrap()
  let ad = @pipeline.package_wacz(en, aj).unwrap()
  (aj, ad)
}

///|
fn fd(
  ak : Result[@pipeline.WaczInspection, @pipeline.PipelineError],
  bt : String,
) -> Unit raise {
  match ak {
    Err(@pipeline.WaczError(fp)) => ok(fp.contains(bt))
    _ => fail("expected WaczError containing: \{bt}")
  }
}

///|
fn ga(cp : String, fr : String, bi : String) -> String {
  "org,example)/sec 20261204030000 {\"url\":\"https://example.org/sec\",\"mime\":\"text/html\",\"status\":\"200\",\"filename\":\"\{cp}\",\"offset\":\"\{fr}\",\"length\":\"\{bi}\"}\n"
}

///|
fn ng(cj : String, ts : String) -> String {
  "{\"format\":\"json-pages-1.0\",\"id\":\"pages\",\"title\":\"All Pages\"}\n{\"url\":\"\{cj}\",\"ts\":\"\{ts}\"}\n"
}

///|
fn ed(
  aj : Bytes,
  bl : Bytes,
  ax : Bytes,
  data_res? : String,
  pages_res? : String,
  extra~ : Array[String] = [],
) -> Bytes {
  let ak : Array[String] = []
  match data_res {
    Some(r) => ak.push(r)
    None => ak.push(ay("data.warc.gz", "archive/data.warc.gz", aj))
  }
  ak.push(ay("index.cdx", "indexes/index.cdx", bl))
  match pages_res {
    Some(r) => ak.push(r)
    None => ak.push(ay("pages.jsonl", "pages/pages.jsonl", ax))
  }
  for e in extra {
    ak.push(e)
  }
  let dp = dm(ak)
  dw(dp, [
    ("archive/data.warc.gz", aj),
    ("indexes/index.cdx", bl),
    ("pages/pages.jsonl", ax),
  ])
}

///|
fn ji(ad : @pipeline.WaczPackage, aj : Bytes, bl : String) -> Bytes {
  ed(aj, @utf8.encode(bl), @utf8.encode(ad.pages_jsonl))
}

///|
test "P0-03: verify_wacz rejects unlisted ZIP entries and CDXJ pointing to unhashed archives" {
  let (aj, ad) = fe()
  let at = @utf8.encode(ad.cdxj_text)
  let am = @utf8.encode(ad.pages_jsonl)
  let vy = dw(ad.datapackage_json, [
    ("archive/data.warc.gz", aj),
    ("indexes/index.cdx", at),
    ("pages/pages.jsonl", am),
    ("extra/smuggled.txt", b"unhashed-smuggled-payload"),
  ])
  fd(@pipeline.verify_wacz(vy), "unlisted file")
  let ec = ji(ad, aj, ga("evil.warc.gz", "0", aj.length().to_string()))
  fd(@pipeline.verify_wacz(ec), "not verified in datapackage.json")
}

///|
test "P0-04: verify_wacz rejects unsafe resource paths and unsafe CDXJ filenames" {
  let (aj, ad) = fe()
  let at = @utf8.encode(ad.cdxj_text)
  let am = @utf8.encode(ad.pages_jsonl)
  let pt = ed(
    aj,
    at,
    am,
    data_res=ay("data.warc.gz", "./archive/data.warc.gz", aj),
  )
  fd(@pipeline.verify_wacz(pt), "invalid WACZ resource path")
  let ds = ed(aj, at, am, extra=[
    ay("datapackage.json", "./datapackage.json", b"{}"),
  ])
  fd(@pipeline.verify_wacz(ds), "invalid WACZ resource path")
  let tv = ji(ad, aj, ga("../evil.warc.gz", "0", aj.length().to_string()))
  fd(@pipeline.verify_wacz(tv), "safe bare basename")
}

///|
test "P1-08: verify_wacz validates CDXJ length, Gzip/WARC magic, missing index, and cdx.gz + DEFLATE" {
  let (aj, ad) = fe()
  let am = @utf8.encode(ad.pages_jsonl)
  let xy = ga("data.warc.gz", "0", "0")
  let xz = ji(ad, aj, xy)
  fd(@pipeline.verify_wacz(xz), "length > 0")
  let bg = b"NOT-A-GZIP-PAYLOAD-AT-ALL"
  let bc = ga("data.warc.gz", "0", bg.length().to_string())
  let bd = dm([
    ay("data.warc.gz", "archive/data.warc.gz", bg),
    ay("index.cdx", "indexes/index.cdx", @utf8.encode(bc)),
    ay("pages.jsonl", "pages/pages.jsonl", am),
  ])
  let bw = dw(bd, [
    ("archive/data.warc.gz", bg),
    ("indexes/index.cdx", @utf8.encode(bc)),
    ("pages/pages.jsonl", am),
  ])
  fd(@pipeline.verify_wacz(bw), "RFC 1952 magic")
  let nw = @gzip.compress(b"HELLO-NOT-WARC-RECORD", level=6)
  let nc = ga("data.warc.gz", "0", nw.length().to_string())
  let nd = dm([
    ay("data.warc.gz", "archive/data.warc.gz", nw),
    ay("index.cdx", "indexes/index.cdx", @utf8.encode(nc)),
    ay("pages.jsonl", "pages/pages.jsonl", am),
  ])
  let nv = dw(nd, [
    ("archive/data.warc.gz", nw),
    ("indexes/index.cdx", @utf8.encode(nc)),
    ("pages/pages.jsonl", am),
  ])
  fd(@pipeline.verify_wacz(nv), "does not begin with WARC/")
  let ni = dm([
    ay("data.warc.gz", "archive/data.warc.gz", aj),
    ay("pages.jsonl", "pages/pages.jsonl", am),
  ])
  let nw2 = dw(ni, [("archive/data.warc.gz", aj), ("pages/pages.jsonl", am)])
  fd(@pipeline.verify_wacz(nw2), "no valid CDX/CDXJ index")
  let cg = @gzip.compress(@utf8.encode(ad.cdxj_text), level=6)
  let dd = dm([
    ay("data.warc.gz", "archive/data.warc.gz", aj),
    ay("index.cdx.gz", "indexes/index.cdx.gz", cg),
    ay("pages.jsonl", "pages/pages.jsonl", am),
  ])
  let df = dw(
    dd,
    [
      ("archive/data.warc.gz", aj),
      ("indexes/index.cdx.gz", cg),
      ("pages/pages.jsonl", am),
    ],
    raw_deflate_names=[
      "archive/data.warc.gz", "indexes/index.cdx.gz", "pages/pages.jsonl", "datapackage.json",
      "datapackage-digest.json",
    ],
  )
  let dz = @zip.ZipArchive::parse(df).unwrap()
  eq(dz.find("archive/data.warc.gz").unwrap().compression_method, 8)
  eq(dz.find("indexes/index.cdx.gz").unwrap().compression_method, 8)
  let di = @pipeline.verify_wacz(df).unwrap()
  let _ = (eq(di.range_verified_records, 1), eq(di.cdxj_entry_count, 1))
  eq(di.index_paths, ["indexes/index.cdx.gz"])
  eq(di.page_count, 1)
}

///|
test "P1-09: verify_wacz enforces pages/pages.jsonl, rejects duplicate resource paths and empty url/ts" {
  let (aj, ad) = fe()
  let at = @utf8.encode(ad.cdxj_text)
  let am = @utf8.encode(ad.pages_jsonl)
  let tz = dm([
    ay("data.warc.gz", "archive/data.warc.gz", aj),
    ay("index.cdx", "indexes/index.cdx", at),
  ])
  let uc = dw(tz, [("archive/data.warc.gz", aj), ("indexes/index.cdx", at)])
  fd(@pipeline.verify_wacz(uc), "missing required pages/pages.jsonl")
  let dup = ed(aj, at, am, extra=[
    ay("data.warc.gz", "archive/data.warc.gz", aj),
  ])
  fd(@pipeline.verify_wacz(dup), "duplicate WACZ resource path")
  let eu = ed(aj, at, @utf8.encode(ng("", "2026-12-04T03:00:00Z")))
  fd(@pipeline.verify_wacz(eu), "missing non-empty url/ts")
  let mt = ed(
    aj,
    at,
    @utf8.encode(
      "{\"format\":\"json-pages-1.0\",\"id\":\"pages\",\"title\":\"All Pages\"}\n{\"url\":\"https://example.org/sec\"}\n",
    ),
  )
  fd(@pipeline.verify_wacz(mt), "missing non-empty url/ts")
}

///|
test "P1-10: verify_wacz rejects float and string bytes fields in datapackage.json" {
  let (aj, ad) = fe()
  let at = @utf8.encode(ad.cdxj_text)
  let am = @utf8.encode(ad.pages_jsonl)
  let ir = jh(am)
  let ro = "{\"name\":\"pages.jsonl\",\"path\":\"pages/pages.jsonl\",\"hash\":\"\{ir}\",\"bytes\":12.5}"
  let rq = ed(aj, at, am, pages_res=ro)
  fd(@pipeline.verify_wacz(rq), "missing or non-numeric bytes field")
  let rs = "{\"name\":\"pages.jsonl\",\"path\":\"pages/pages.jsonl\",\"hash\":\"\{ir}\",\"bytes\":\"12\"}"
  fd(
    @pipeline.verify_wacz(ed(aj, at, am, pages_res=rs)),
    "missing or non-numeric bytes field",
  )
  let re = "{\"name\":\"pages.jsonl\",\"path\":\"pages/pages.jsonl\",\"hash\":\"\{ir}\",\"bytes\":\"\{am.length().to_string()}\"}"
  fd(
    @pipeline.verify_wacz(ed(aj, at, am, pages_res=re)),
    "missing or non-numeric bytes field",
  )
}

///|
test "P1-11: package_wacz sanitizes traversal index_filename back to indexes/index.cdx" {
  let ai = @codec.build_response(
    record_id="<urn:uuid:wacz-p1-11-idx>",
    date="2026-12-04T03:30:00Z",
    target_uri="https://example.org/idx-fallback",
    b"HTTP/1.1 200 OK\r\nContent-Type: text/html\r\n\r\n<html><head><title>Idx</title></head><body>ok</body></html>",
  )
  let aj = @codec.encode_all_gz([ai])
  let en = @codec.parse_all_gz(aj).unwrap()
  let ad = @pipeline.package_wacz(en, aj, index_filename="../").unwrap()
  eq(ad.index_entry_path, "indexes/index.cdx")
  let cx = @pipeline.verify_wacz(ad.bytes).unwrap()
  let _ = (
    eq(cx.index_paths, ["indexes/index.cdx"]),
    eq(cx.range_verified_records, 1),
  )
}

///|
test "P1-12: build_wacz_pages_jsonl preserves non-BMP Unicode with HTML entities in title" {
  let sw = @utf8.encode(
    "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\n\r\n<!doctype html><html><head><title>🚀 MoonBit &amp; WARC &lt;v0.6.1&gt;</title></head><body>ok</body></html>",
  )
  let ai = @codec.build_response(
    record_id="<urn:uuid:wacz-p1-12-unicode>",
    date="2026-12-04T04:00:00Z",
    target_uri="https://example.org/unicode",
    sw,
  )
  let ax = @pipeline.build_wacz_pages_jsonl([ai])
  ok(ax.contains("\"title\":\"🚀 MoonBit & WARC <v0.6.1>\""))
  let _ = (no(ax.contains("&amp;")), no(ax.contains("&lt;")))
  no(ax.contains("&gt;"))
}

///|
test "v0.8.3: build_wacz_pages_jsonl emits URL title fallback for Frictionless wacz validate and extracts gzipped HTML titles" {
  let ue = @codec.build_response(
    record_id="<urn:uuid:wacz-no-title>",
    date="2026-12-04T10:00:00Z",
    target_uri="https://example.org/notitle.html",
    b"HTTP/1.1 200 OK\r\nContent-Type: text/html\r\n\r\n<h1>Body Only</h1>",
  )
  let ul = @pipeline.build_wacz_pages_jsonl([ue])
  ok(ul.contains("\"title\":\"https://example.org/notitle.html\""))
  let gz = @codec.build_response(
    record_id="<urn:uuid:wacz-gz-title>",
    date="2026-12-04T10:00:01Z",
    target_uri="https://example.org/gz.html",
    b"HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Encoding: gzip\r\n\r\n" +
    @gzip.compress(b"<title>Gzipped Title</title>"),
  )
  ok(
    @pipeline.build_wacz_pages_jsonl([gz]).contains(
      "\"title\":\"Gzipped Title\"",
    ),
  )
}

///|
test "W5 P0: verify_wacz rejects multi-member gzip bomb in CDXJ Range slice and deduplicates identical slices" {
  let ai = @codec.build_response(
    record_id="<urn:uuid:wacz-w5-multimember>",
    date="2026-12-07T14:00:00Z",
    target_uri="https://example.org/w5",
    b"HTTP/1.1 200 OK\r\nContent-Type: text/html\r\n\r\n<html><head><title>W5</title></head><body>ok</body></html>",
  )
  let m1 = @codec.encode_record_gz(ai, level=6)
  let m2 = @gzip.compress(b"second-gzip-member-bomb-payload", level=6)
  let ho = @buffer.Buffer(capacity=m1.length() + m2.length())
  let _ = (ho.write_bytesview(m1[:]), ho.write_bytesview(m2[:]))
  let hv = ho.to_bytes()
  let am = @utf8.encode(ng("https://example.org/w5", "2026-12-07T14:00:00Z"))
  let op = "org,example)/w5 20261207140000 {\"url\":\"https://example.org/w5\",\"mime\":\"text/html\",\"status\":\"200\",\"filename\":\"data.warc.gz\",\"offset\":\"0\",\"length\":\"\{hv.length().to_string()}\"}\n"
  let jt = @utf8.encode(op)
  let pu = dm([
    ay("data.warc.gz", "archive/data.warc.gz", hv),
    ay("index.cdx", "indexes/index.cdx", jt),
    ay("pages.jsonl", "pages/pages.jsonl", am),
  ])
  let oq = dw(pu, [
    ("archive/data.warc.gz", hv),
    ("indexes/index.cdx", jt),
    ("pages/pages.jsonl", am),
  ])
  fd(@pipeline.verify_wacz(oq), "multiple gzip members")
  let sr = "org,example)/w5 20261207140000 {\"url\":\"https://example.org/w5\",\"mime\":\"text/html\",\"status\":\"200\",\"filename\":\"data.warc.gz\",\"offset\":\"0\",\"length\":\"\{m1.length().to_string()}\"}\n"
  let dc = @utf8.encode(sr + sr)
  let dp = dm([
    ay("data.warc.gz", "archive/data.warc.gz", m1),
    ay("index.cdx", "indexes/index.cdx", dc),
    ay("pages.jsonl", "pages/pages.jsonl", am),
  ])
  let dw2 = dw(dp, [
    ("archive/data.warc.gz", m1),
    ("indexes/index.cdx", dc),
    ("pages/pages.jsonl", am),
  ])
  let di = @pipeline.verify_wacz(dw2).unwrap()
  let _ = (eq(di.cdxj_entry_count, 2), eq(di.range_verified_records, 2))
}

///|
test "verify_wacz accepts md5 resource and datapackage-digest hashes" {
  let (aj, ad) = fe()
  let at = @utf8.encode(ad.cdxj_text)
  let am = @utf8.encode(ad.pages_jsonl)
  let dp = dm([
    gb("data.warc.gz", "archive/data.warc.gz", aj),
    gb("index.cdx", "indexes/index.cdx", at),
    gb("pages.jsonl", "pages/pages.jsonl", am),
  ])
  let kr = @utf8.encode(dp)
  let dd = "{\"path\":\"datapackage.json\",\"hash\":\"" + jg(kr) + "\"}"
  let fz = jf(
    [
      ("archive/data.warc.gz", aj),
      ("indexes/index.cdx", at),
      ("pages/pages.jsonl", am),
      ("datapackage.json", kr),
      ("datapackage-digest.json", @utf8.encode(dd)),
    ],
    [],
  )
  let cx = @pipeline.verify_wacz(fz).unwrap()
  let _ = (eq(cx.wacz_version, "1.1.1"), eq(cx.cdxj_entry_count, 1))
  eq(cx.range_verified_records, 1)
  let bd = dm([
    nh("md5:deadbeef", "data.warc.gz", "archive/data.warc.gz", aj),
    gb("index.cdx", "indexes/index.cdx", at),
    gb("pages.jsonl", "pages/pages.jsonl", am),
  ])
  let bw = dw(bd, [
    ("archive/data.warc.gz", aj),
    ("indexes/index.cdx", at),
    ("pages/pages.jsonl", am),
  ])
  fd(@pipeline.verify_wacz(bw), "MD5 mismatch")
}
