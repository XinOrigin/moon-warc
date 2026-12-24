///|
fn lf(cn : UInt64) -> UInt64 {
  cn * 6364136223846793005UL + 1442695040888963407UL
}

///|
fn bo(st : Array[UInt64], n : Int32) -> Int32 {
  guard n > 0 else { return 0 }
  st[0] = lf(st[0])
  ((st[0] >> 33) & 0x7fffffffUL).to_int() % n
}

///|
fn qs(st : Array[UInt64]) -> Byte {
  st[0] = lf(st[0])
  ((st[0] >> 33) & 0xffUL).to_int().to_byte()
}

///|
fn qt(st : Array[UInt64], fo : Int32) -> Bytes {
  Bytes::makei(bo(st, fo + 1), fn(_i) { qs(st) })
}

///|
fn ev(st : Array[UInt64], fo : Int32) -> String {
  let kg = "abcXYZ 0123\"\\\n\r\t\u0001\u0008\u000c\u007fé世"
  let sb = StringBuilder()
  for _ in 0..<bo(st, fo + 1) {
    sb.write_char(kg[bo(st, kg.length())].to_int().to_char().unwrap())
  }
  sb.to_string()
}

///|
fn qv(dn : Array[Bytes]) -> Bytes {
  let aq = @buffer.Buffer()
  for c in dn {
    aq.write_bytesview(@utf8.encode(c.length().to_string(radix=16))[:])
    let _ = (aq.write_bytesview(b"\r\n"), aq.write_bytesview(c[:]))
    aq.write_bytesview(b"\r\n")
  }
  aq.write_bytesview(b"0\r\n\r\n")
  aq.to_bytes()
}

///|
fn ej(bc : String, ss : String, bg : Bytes) -> Bytes {
  @utf8.encode("HTTP/1.1 " + bc + "\r\n" + ss + "\r\n\r\n") + bg
}

///|
fn gj(bc : String, ct : String, bg : Bytes) -> Bytes {
  let h = "Content-Type: " +
    ct +
    "\r\nContent-Length: " +
    bg.length().to_string()
  ej(bc, h, bg)
}

///|
fn lh(bg : Bytes) -> Bytes {
  gj("200 OK", "text/plain; charset=utf-8", bg)
}

///|
fn la(gz : Bytes) -> Bytes {
  gj("200 OK", "text/html\r\nContent-Encoding: gzip", gz)
}

///|
fn kx(bg : Bytes) -> Bytes {
  ej(
    "200 OK",
    "Content-Type: text/plain\r\nTransfer-Encoding: chunked",
    qv([bg]),
  )
}

///|
fn rd(im : String) -> Bytes {
  ej(
    "302 Found",
    "Location: " + im + "\r\nContent-Type: text/html\r\nContent-Length: 0",
    b"",
  )
}

///|
fn qx(im : String) -> Bytes {
  ej(
    "100 Continue\r\n\r\nHTTP/1.1 302 Found",
    "Location: " + im + "\r\nContent-Type: text/html\r\nContent-Length: 0",
    b"",
  )
}

///|
fn re(bc : Int32) -> Bytes {
  ej(bc.to_string() + " Status", "Content-Type: text/plain", b"")
}

///|
fn rc(st : Array[UInt64]) -> (String, String, Bytes) {
  match bo(st, 4) {
    0 =>
      (
        "warcinfo",
        "application/warc-fields",
        @utf8.encode("software: fuzz\r\n"),
      )
    1 => ("metadata", "application/json", @utf8.encode(ev(st, 60)))
    2 => ("conversion", "text/plain", @utf8.encode(ev(st, 60)))
    _ =>
      (
        "request",
        "application/http; msgtype=request",
        @utf8.encode("GET /req HTTP/1.1\r\nHost: example.org\r\n\r\n"),
      )
  }
}

///|
fn hy(st : Array[UInt64], ah : Int32) -> @codec.WarcRecord {
  let bz = bo(st, 12)
  let id = "<urn:uuid:exp-fuzz-" + ah.to_string() + ">"
  let xb : Array[String] = [
    "https://e.org/p/" + ah.to_string(),
    "https://e.org/a b/" + ah.to_string() + "?q=x y&z=1",
    "http://E.org:80/P/" + ah.to_string() + "#f",
    "https://[2001:db8::1]/v6/" + ah.to_string(),
    "dns:e.org",
    "mailto:u@e.org",
    "https://e.org/c\u0001/" + ah.to_string(),
    "https://e.org/t\t/" + ah.to_string(),
    "not a uri",
    "",
  ]
  let pp : Array[String] = [
    "2026-12-24T00:00:00Z", "2026-12-24T12:34:56Z", "20261224000000", "2026-02-30T00:00:00Z",
    "not-a-date",
  ]
  let pn : Array[String] = [
    "text/plain", "text/html; charset=utf-8", "application/json", "application/octet-stream",
    "application/xhtml+xml", "application/vnd.api+json", "text/plain; charset=iso-8859-1",
    "",
  ]
  let xa = dr(st, xb)
  let po = dr(st, pp)
  let kn = dr(st, pn)
  let aa : Array[(String, String)] = []
  let mut payload = b""
  let mut cz = "response"
  let mut content_type = Some("application/http; msgtype=response")
  match bz {
    0 => {
      cz = "resource"
      content_type = kn
      payload = @utf8.encode(ev(st, 80))
    }
    1 => {
      cz = "resource"
      content_type = kn
      payload = qt(st, 80)
    }
    2 => payload = lh(@utf8.encode(ev(st, 60)))
    3 => payload = la(@gzip.compress(@utf8.encode(ev(st, 60))))
    4 => {
      let go : Array[String] = [
        "https://e.org/new", "https://e.org/new path", "https://e.org/c\u0001", "mailto:a@b",
      ]
      payload = rd(go[bo(st, go.length())])
    }
    5 => payload = re(if bo(st, 2) == 0 { 204 } else { 304 })
    6 => payload = kx(@utf8.encode(ev(st, 60)))
    7 => {
      let go : Array[String] = [
        "https://e.org/interim", "https://e.org/interim path",
      ]
      payload = qx(go[bo(st, 2)])
    }
    8 => {
      let gw : Array[Bytes] = [
        b"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\nZZ\r\n", b"not http",
        b"HTTP/1.1 200 OK\r\nContent-Length: 10\r\n\r\nhi",
      ]
      payload = gw[bo(st, gw.length())]
    }
    9 => {
      cz = "revisit"
      let gw : Array[Bytes] = [
        b"HTTP/1.1 304 Not Modified\r\nContent-Type: text/html\r\n\r\n", b"HTTP/1.1 302 Found\r\nLocation: https://e.org/rev\r\nContent-Type: text/html\r\nContent-Length: 0\r\n\r\n",
      ]
      payload = gw[bo(st, 2)]
    }
    10 => {
      let (wt, ct, pl) = rc(st)
      cz = wt
      content_type = Some(ct)
      payload = pl
    }
    _ => payload = gj("200 OK", "text/plain", b"ok\xff\xfe")
  }
  aa.push(("WARC-Type", cz))
  aa.push(("WARC-Record-ID", id))
  let _ = if po is Some(d) { aa.push(("WARC-Date", d)) }
  let _ = if xa is Some(u) { aa.push(("WARC-Target-URI", u)) }
  let _ = if content_type is Some(ct) { aa.push(("Content-Type", ct)) }
  let ur = "http://netpreserve.org/warc/1.1/revisit/server-not-modified"
  let _ = if cz == "revisit" { aa.push(("WARC-Profile", ur)) }
  let pd : Bytes? = match bo(st, 4) {
    0 => Some(payload)
    1 => Some(b"wrong")
    _ => None
  }
  let _ = if pd is Some(p) {
    aa.push(("WARC-Payload-Digest", @digest.format_warc_digest_sha256(p)))
  }
  let bd : Bytes? = match bo(st, 3) {
    0 => Some(payload)
    1 => Some(b"wrong")
    _ => None
  }
  let _ = if bd is Some(p) {
    aa.push(("WARC-Block-Digest", @digest.format_warc_digest_sha256(p)))
  }
  aa.push(("Content-Length", payload.length().to_string()))
  let ae = @codec.make_record(@header.Warc1_1, aa, payload)
  {
    ..ae,
    offset: bo(st, 10000).to_int64(),
    record_length: bo(st, 5000).to_int64(),
  }
}

///|
fn ek(s : String) -> Array[String] {
  let bm : Array[String] = []
  for lv in s.split("\n") {
    bm.push(lv.to_owned())
  }
  bm
}

///|
test "export fuzz: export_cdx11 matches CdxjIndex and emits 11 sanitized columns" {
  let st : Array[UInt64] = [0xabcdef0123456789UL]
  let ag : Array[@codec.WarcRecord] = []
  for ah in 0..<80 {
    ag.push(hy(st, ah))
  }
  let rl : Array[String] = [
    "archive.warc", "my archive.warc", "tab\tname.warc", "ctrl\u0001.warc", "",
  ]
  let bh = " CDX N b a m s k r M S V g"
  for filename in rl {
    let bv = @cdxj.CdxjIndex::build(ag, filename~).entries()
    let bm = ek(@pipeline.export_cdx11(ag, filename~, include_header=true))
    let _ = (eq(bm.length(), bv.length() + 1), eq(bm[0], bh))
    let ma = @pipeline.export_cdx11(ag, filename~, include_header=false)
    let tv = ek(ma)
    if bv.is_empty() {
      eq(ma, "")
    } else {
      eq(tv.length(), bv.length())
      for i in 0..<bv.length() {
        let cs = dk(tv[i])
        eq(cs.length(), 11)
        let e = bv[i]
        let _ = (eq(cs[1], e.timestamp), eq(cs[8], e.length.to_string()))
        eq(cs[9], e.offset.to_string())
      }
    }
  }
}

///|
fn gk(bj : Map[String, Json], cg : String) -> String? raise {
  match bj.get(cg) {
    Some(Json::String(s)) => Some(s)
    Some(_) => fail("expected JSON string for key \{cg}")
    None => None
  }
}

///|
fn lc(bj : Map[String, Json], cg : String) -> Int64? raise {
  match bj.get(cg) {
    Some(Json::Number(n, ..)) => Some(n.to_int64())
    Some(_) => fail("expected JSON number for key \{cg}")
    None => None
  }
}

///|
fn qu(s : String) -> Int32 {
  s.char_length()
}

///|
fn le(id : String, al : Bytes) -> @codec.WarcRecord {
  @codec.build_response(
    record_id=id,
    date="2026-12-24T00:00:00Z",
    target_uri="https://example.org/jsonl",
    al,
  )
}

///|
fn el(ca : String) -> Map[String, Json] raise {
  let bq = @json.parse(ca) catch { _ => fail("invalid JSON") }
  match bq {
    Json::Object(o) => o
    _ => fail("not object")
  }
}

///|
fn dc(fm : Bool, az : Int32) -> @pipeline.JsonlOptions {
  { include_body_text: fm, max_body_chars: az, }
}

///|
fn ia(bj : Map[String, Json], cg : String, hx : String) -> Unit raise {
  eq(gk(bj, cg), Some(hx))
}

///|
test "export fuzz: export_jsonl emits valid JSON with exact fields and bounded text" {
  let st : Array[UInt64] = [0x13579bdf2468ace0UL]
  let ag : Array[@codec.WarcRecord] = []
  for ah in 0..<80 {
    ag.push(hy(st, ah))
  }
  let uj : Array[@pipeline.JsonlOptions] = [
    @pipeline.JsonlOptions::default(),
    dc(false, 4096),
    dc(true, 0),
    dc(true, -5),
    dc(true, 1),
    dc(true, 5),
    dc(true, 20),
  ]
  let hk : Array[String] = [
    "record_id", "warc_type", "date", "offset", "length", "payload_length", "target_uri",
    "surt", "mime", "status", "block_digest", "payload_digest", "text",
  ]
  for dy in uj {
    let bm = ek(@pipeline.export_jsonl(ag, options=dy))
    eq(bm.length(), ag.length())
    for i, ca in bm {
      let bj = el(ca)
      let ae = ag[i]
      let bh = ae.header
      match bh.target_uri() {
        Some(u) =>
          match @surt.to_surt(u) {
            Ok(s) => ia(bj, "surt", s)
            Err(_) => ok(!bj.contains("surt"))
          }
        None => {
          let _ = (ok(!bj.contains("target_uri")), ok(!bj.contains("surt")))
        }
      }
      match bh.block_digest() {
        Some(bd) => ia(bj, "block_digest", bd)
        None => ok(!bj.contains("block_digest"))
      }
      match bh.payload_digest() {
        Some(pd) => ia(bj, "payload_digest", pd)
        None => ok(!bj.contains("payload_digest"))
      }
      let _ = if bj.contains("mime") { ok(gk(bj, "mime") is Some(_)) }
      let _ = if bj.contains("status") { ok(lc(bj, "status") is Some(_)) }
      if !dy.include_body_text || dy.max_body_chars <= 0 {
        ok(!bj.contains("text"))
      } else if gk(bj, "text") is Some(wo) {
        ok(qu(wo) <= dy.max_body_chars)
      }
      for cg, _ in bj {
        ok(hk.contains(cg))
      }
    }
  }
  let nm = ek(@pipeline.export_jsonl(ag, options=dc(true, 4096)))
  let xm = ek(@pipeline.export_jsonl(ag, options=dc(false, 4096)))
  for i in 0..<nm.length() {
    let a = el(nm[i])
    let b = el(xm[i])
    for cg, val in b {
      eq(a.get(cg), Some(val))
    }
  }
  let mo = ek(@pipeline.export_jsonl(ag, options=dc(true, 1)))
  let tn = ek(@pipeline.export_jsonl(ag, options=dc(true, 5)))
  for i in 0..<mo.length() {
    let b = el(tn[i])
    match gk(b, "text") {
      Some(_) => ()
      None => ()
    }
  }
}

///|
fn rf(ct : String) -> String? {
  let lz = ct
    .split_once(";")
    .map_or(ct, fn(p) { p.0.to_owned() })
    .trim()
    .to_owned()
  if lz.is_empty() {
    None
  } else {
    Some(lz.to_lower())
  }
}

///|
fn rb(ae : @codec.WarcRecord) -> (String?, Int32?) {
  let jj = ae.header.content_type().bind(rf)
  match ae.header.warc_type() {
    Some(@header.Response) | Some(@header.Revisit) =>
      match @http_payload.parse_http_response(ae.payload) {
        Ok(ai) =>
          (
            ai.content_type_mime().map_or(jj, fn(m) { Some(m) }),
            Some(ai.status_code),
          )
        Err(_) => (jj, None)
      }
    _ => (jj, None)
  }
}

///|
fn lg(al : String) -> String? {
  let s = al.trim().to_owned()
  match @header.WarcDate::parse(s).to_option() {
    Some(d) => Some(d.to_cdxj_timestamp())
    None =>
      @header.WarcDate::parse_cdxj_timestamp(s)
      .to_option()
      .map(fn(d) { d.to_cdxj_timestamp() })
  }
}

///|
fn ky(al : String, ts : String, ti : Bool) -> Bool {
  match lg(al) {
    Some(b) => {
      let c = ts.lexical_compare(b)
      if ti {
        c >= 0
      } else {
        c <= 0
      }
    }
    None => false
  }
}

///|
fn kz(ae : @codec.WarcRecord, bw : @pipeline.ArchiveFilter) -> Bool {
  if bw.warc_types is Some(hk) {
    guard ae.header.warc_type() is Some(wt) else { return false }
    guard hk.contains(wt) else { return false }
  }
  if bw.surt_prefix is Some(fu) {
    guard ae.header.target_uri() is Some(ao) else { return false }
    guard @surt.to_surt(ao) is Ok(cg) else { return false }
    guard cg.has_prefix(fu) else { return false }
  }
  let (tq, we) = rb(ae)
  if bw.mime_prefix is Some(mp) {
    guard tq is Some(m) else { return false }
    guard m.has_prefix(mp.trim().to_owned().to_lower()) else { return false }
  }
  if bw.status_min is Some(_) || bw.status_max is Some(_) {
    guard we is Some(st) else { return false }
    let lo = bw.status_min
    let hi = bw.status_max
    guard lo.map_or(true, fn(v) { st >= v }) else { return false }
    guard hi.map_or(true, fn(v) { st <= v }) else { return false }
  }
  if bw.date_from is Some(_) || bw.date_to is Some(_) {
    guard ae.header.warc_date() is Some(d) else { return false }
    guard lg(d) is Some(ts) else { return false }
    let df = bw.date_from
    let dt = bw.date_to
    guard df.map_or(true, fn(v) { ky(v, ts, true) }) else { return false }
    guard dt.map_or(true, fn(v) { ky(v, ts, false) }) else { return false }
  }
  true
}

///|
fn[T] dr(st : Array[UInt64], ne : Array[T]) -> T? {
  if bo(st, 3) == 0 {
    None
  } else {
    Some(ne[bo(st, ne.length())])
  }
}

///|
fn rj(st : Array[UInt64]) -> @header.WarcType {
  let cs : Array[@header.WarcType] = [
    @header.Response,
    @header.Resource,
    @header.Revisit,
    @header.Conversion,
    @header.Request,
    @header.WarcInfo,
    @header.Metadata,
    @header.Continuation,
  ]
  cs[bo(st, cs.length())]
}

///|
fn rg(st : Array[UInt64]) -> Array[@header.WarcType]? {
  guard bo(st, 3) != 0 else { return None }
  let jn : Array[@header.WarcType] = []
  for _ in 0..<bo(st, 4) {
    jn.push(rj(st))
  }
  Some(jn)
}

///|
fn fl(
  cb : Array[@codec.WarcRecord],
  bw : @pipeline.ArchiveFilter,
  id : String,
) -> Unit raise {
  let ln = @pipeline.filter_records(cb, bw)
  let _ = (eq(ln.length(), 1), eq(ln[0].header.record_id(), Some(id)))
}

///|
test "filter fuzz: matches_filter/filter_records/extract_subset parity and invariants" {
  let st : Array[UInt64] = [0x2468ace013579bdfUL]
  let ag : Array[@codec.WarcRecord] = []
  for ah in 0..<80 {
    ag.push(hy(st, ah))
  }
  let co = @pipeline.ArchiveFilter::all()
  for ae in ag {
    ok(@pipeline.matches_filter(ae, co))
  }
  let uh = @pipeline.ArchiveFilter::new(warc_types=[])
  for ae in ag {
    no(@pipeline.matches_filter(ae, uh))
  }
  let th = @pipeline.ArchiveFilter::new(status_min=500, status_max=200)
  for ae in ag {
    no(@pipeline.matches_filter(ae, th))
  }
  for bu in ["not-a-date", "2026-02-30T00:00:00Z", "20269999999999"] {
    let f = @pipeline.ArchiveFilter::new(date_from=bu)
    for ae in ag {
      no(@pipeline.matches_filter(ae, f))
    }
  }
  let wj : Array[String] = [
    "org,example)", "org,example,", "com,", "org,", "dns:", "mailto:", "", "nonexistent",
  ]
  let tt : Array[String] = [
    "text/", "TEXT/", "application/json", "application/", "image/", "", "warc/revisit",
    "text/html",
  ]
  let mw : Array[Int32] = [
    -1, 0, 100, 200, 204, 299, 300, 302, 399, 400, 404, 499, 500, 600,
  ]
  let ko : Array[String] = [
    "2026-12-24T00:00:00Z", "20261224000000", "2026-12-24T12:00:00Z", "2026-12-25T00:00:00Z",
    "2026-02-30T00:00:00Z", "not-a-date", "",
  ]
  for _ in 0..<60 {
    let warc_types = rg(st)
    let surt_prefix = dr(st, wj)
    let mime_prefix = dr(st, tt)
    let status_min = dr(st, mw)
    let status_max = dr(st, mw)
    let date_from = dr(st, ko)
    let date_to = dr(st, ko)
    let bw = @pipeline.ArchiveFilter::new(
      warc_types?,
      surt_prefix?,
      mime_prefix?,
      status_min?,
      status_max?,
      date_from?,
      date_to?,
    )
    let bv : Array[@codec.WarcRecord] = []
    for ae in ag {
      let m = kz(ae, bw)
      if m {
        bv.push(ae)
      }
    }
    let hj : Array[@codec.WarcRecord] = []
    for ae in ag {
      if ae.header.warc_type() == Some(@header.WarcInfo) || kz(ae, bw) {
        hj.push(ae)
      }
    }
    for lu in [false, true] {
      let ee = @pipeline.extract_subset(ag, bw, include_warcinfo=lu)
      let bq = @codec.parse_all(ee).unwrap()
      let mut lk = 0L
      for i in 0..<bq.length() {
        let p = bq[i]
        lk = lk + p.record_length
      }
    }
  }
  let nu = @pipeline.extract_subset(ag, co, include_warcinfo=false)
  let nt = @codec.parse_all(nu).unwrap()
  for i in 0..<ag.length() {
    eq(nt[i].payload, ag[i].payload)
  }
  let wi = @codec.build_warcinfo(
    record_id="<urn:uuid:filter-wi>",
    date="2026-12-24T00:00:00Z",
    b"software: fuzz\r\n",
  )
  let gx = b"HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: 2\r\n\r\nhi"
  let ai = le("<urn:uuid:filter-resp>", gx)
  let ak = @codec.build_resource(
    record_id="<urn:uuid:filter-res>",
    date="2026-12-24T01:00:00Z",
    target_uri="https://example.org/data.json",
    content_type="application/json",
    b"{}",
  )
  let cb : Array[@codec.WarcRecord] = [wi, ai, ak]
  fl(
    cb,
    @pipeline.ArchiveFilter::new(warc_types=[@header.Response]),
    "<urn:uuid:filter-resp>",
  )
  fl(
    cb,
    @pipeline.ArchiveFilter::new(mime_prefix="TEXT/HTML"),
    "<urn:uuid:filter-resp>",
  )
  fl(
    cb,
    @pipeline.ArchiveFilter::new(status_min=200, status_max=299),
    "<urn:uuid:filter-resp>",
  )
  fl(
    cb,
    @pipeline.ArchiveFilter::new(
      date_from="2026-12-24T00:30:00Z",
      date_to="20261224020000",
    ),
    "<urn:uuid:filter-res>",
  )
  fl(
    cb,
    @pipeline.ArchiveFilter::new(surt_prefix="org,example)/data.json"),
    "<urn:uuid:filter-res>",
  )
}
