///|
type WS = @pipeline.WaczRemoteSession

///|
type WR = @pipeline.RemoteSessionLimits

///|
type E = @pipeline.PipelineError

///|
fn u16(b : @buffer.Buffer, v : Int32) -> Unit {
  b.write_uint16_le(v.to_uint16())
}

///|
fn sha(d : BytesView) -> String {
  "sha256:" + @digest.hex_encode(@digest.sha256(d))
}

///|
fn d2(b : BytesView) -> String {
  @digest.format_warc_digest_sha256(b)
}

///|
fn d1(b : BytesView) -> String {
  @digest.format_warc_digest_sha1(b)
}

///|
fn gz(
  r : @codec.WarcRecord,
  level~ : Int32 = 6,
  auto_digest~ : Bool = true,
) -> Bytes {
  @codec.encode_record_gz(r, level~, auto_digest~)
}

///|
fn u8(s : String) -> Bytes {
  @utf8.encode(s)
}

///|
fn gzc(b : BytesView) -> Bytes {
  @gzip.compress(b, level=6)
}

///|
fn wrj(n : String, p : String, d : BytesView) -> String {
  "{\"name\":\"\{n}\",\"path\":\"\{p}\",\"hash\":\"\{sha(d)}\",\"bytes\":\{d.length().to_string()}}"
}

///|
fn dj(rs : Array[String]) -> String {
  "{\"profile\":\"data-package\",\"wacz_version\":\"1.1.1\",\"title\":\"Remote Test WACZ\",\"resources\":[" +
  rs.join(",") +
  "]}"
}

///|
fn zp(
  es : Array[(String, Bytes)],
  wrd : Array[String],
  lfh_extras~ : Map[String, Bytes] = Map([]),
  cd_extras~ : Map[String, Bytes] = Map([]),
  z64_extra~ : Bytes? = None,
  overlap_pad~ : Bool = false,
) -> Bytes {
  let out = @buffer.Buffer()
  let meta : Array[(Bytes, Int32, UInt32, UInt32, UInt32, UInt32)] = []
  let mut cur = 0
  let (z64, ex0) = (z64_extra is Some(_), z64_extra.unwrap_or(b""))
  for idx in 0..<es.length() {
    let (name, plain) = es[idx]
    let deflate = wrd.contains(name)
    let mode = if deflate { 8 } else { 0 }
    let comp = if deflate { @gzip.deflate_raw(plain, level=6) } else { plain }
    let (nb, crc) = (@utf8.encode(name), @gzip.crc32(plain))
    let csz = comp.length().reinterpret_as_uint()
    let (usz, z0) = (plain.length().reinterpret_as_uint(), idx == 0 && z64)
    let extra = if z0 { ex0 } else { lfh_extras.get(name).unwrap_or(b"") }
    let off = cur.reinterpret_as_uint()
    out.write_uint_le(0x04034b50U)
    u16(out, if z64 { 45 } else { 20 })
    u16(out, 0x0800)
    u16(out, mode)
    u16(out, 0)
    u16(out, if overlap_pad { 0 } else { 0x0021 })
    out.write_uint_le(crc)
    out.write_uint_le(if z0 { 0xffffffffU } else { csz })
    out.write_uint_le(if z0 { 0xffffffffU } else { usz })
    u16(out, nb.length())
    u16(out, extra.length())
    out.write_bytesview(nb[:])
    out.write_bytesview(extra[:])
    if idx == 0 && overlap_pad {
      let t = 30 + nb.length() + plain.length()
      out.write_bytesview(Bytes::make(t - out.length(), b'\x00')[:])
      cur = t
    } else {
      out.write_bytesview(comp[:])
      cur = cur + 30 + nb.length() + extra.length() + comp.length()
    }
    meta.push((nb, mode, crc, csz, usz, off))
  }
  let cds = cur.reinterpret_as_uint()
  for i in 0..<es.length() {
    let (nb, mode, crc, csz, usz, off) = meta[i]
    let extra = cd_extras.get(es[i].0).unwrap_or(b"")
    out.write_uint_le(0x02014b50U)
    u16(out, if z64 { 0x032d } else if overlap_pad { 20 } else { 0x0314 })
    u16(out, if z64 { 45 } else { 20 })
    u16(out, 0x0800)
    u16(out, mode)
    u16(out, 0)
    u16(out, if overlap_pad { 0 } else { 0x0021 })
    out.write_uint_le(crc)
    out.write_uint_le(csz)
    out.write_uint_le(usz)
    u16(out, nb.length())
    u16(out, extra.length())
    u16(out, 0)
    u16(out, 0)
    u16(out, 0)
    out.write_uint_le(if overlap_pad { 0U } else { 0x81a40000U })
    out.write_uint_le(off)
    out.write_bytesview(nb[:])
    out.write_bytesview(extra[:])
  }
  let csz = out.length().reinterpret_as_uint() - cds
  out.write_uint_le(0x06054b50U)
  u16(out, 0)
  u16(out, 0)
  u16(out, es.length())
  u16(out, es.length())
  out.write_uint_le(csz)
  out.write_uint_le(cds)
  u16(out, 0)
  out.to_bytes()
}

///|
fn z64(
  gz : Bytes,
  cdx : Bytes,
  pages : Bytes,
  dp : Bytes,
  dd : Bytes,
  extra : Bytes,
  extra_entries~ : Array[(String, Bytes)] = [],
) -> Bytes {
  let es = [
      ("archive/data.warc.gz", gz),
      ("indexes/index.cdx", cdx),
      ("pages/pages.jsonl", pages),
      ("datapackage.json", dp),
      ("datapackage-digest.json", dd),
    ] +
    extra_entries
  zp(es, [], z64_extra=Some(extra))
}

///|
fn sl(raw : Bytes, r : @zip.ByteRange) -> BytesView {
  raw[r.start.to_int():(r.end_inclusive + 1L).to_int()]
}

///|
fn wdr(s : WS, w : Bytes) -> Result[@pipeline.WaczRemoteIndex, E] {
  let mut n = 0
  while n < 16 {
    n += 1
    match s.next_step() {
      @pipeline.NeedRanges(rs) =>
        for r in rs {
          let x = sl(w, r.range)
          let sr = s.supply_range(r.tag, r.range.start, x)
          guard sr is Ok(_) else { return Err(sr.unwrap_err()) }
        }
      @pipeline.IndexReady(i) => return Ok(i)
      @pipeline.Failed(e) => return Err(e)
    }
  }
  Err(@pipeline.WaczError("session did not reach IndexReady"))
}

///|
fn ht(rs : Array[@pipeline.RemoteRangeRequest], tag : String) -> Bool {
  rs.any(r => r.tag == tag)
}

///|
fn ct(rs : Array[@pipeline.RemoteRangeRequest], tag : String) -> Int32 {
  rs.filter(r => r.tag == tag).length()
}

///|
fn[T] er(res : Result[T, E], needle : String) -> Unit raise {
  guard res is Err(@pipeline.WaczError(m)) else { fail("expected WaczError") }
  assert_true(m.contains(needle))
}

///|
fn sme(
  w : BytesView,
  u : String,
  ts : String,
  needle : String,
  limits~ : WR = WR::default(),
) -> Unit raise {
  let r = @pipeline.simulate_remote_wacz_replay(w, u, ts, limits~)
  guard r is Err(@pipeline.WaczError(m)) else { fail("expected WaczError") }
  assert_true(m.contains(needle))
}

///|
fn sm(
  w : BytesView,
  u : String,
  ts : String,
  tail_bytes~ : Int64 = 65664L,
  limits~ : WR = WR::default(),
) -> (
  @pipeline.WaczRemoteIndex,
  @pipeline.WaczRemoteReplay,
  Array[@pipeline.RemoteRangeRequest],
) {
  @pipeline.simulate_remote_wacz_replay(w, u, ts, tail_bytes~, limits~).unwrap()
}

///|
fn wrd(
  w : Bytes,
  tail_bytes~ : Int64 = 65664L,
  limits~ : WR = WR::default(),
) -> WS {
  let s = WS::new(w.length().to_int64(), tail_bytes~, limits~).unwrap()
  ignore(wdr(s, w).unwrap())
  s
}

///|
fn ri(w : Bytes) -> (WS, @pipeline.WaczRemoteIndex) {
  let s = WS::new(w.length().to_int64()).unwrap()
  (s, wdr(s, w).unwrap())
}

///|
fn ld(w : Bytes, lim : WR) -> Result[@pipeline.WaczRemoteIndex, E] {
  WS::new(w.length().to_int64(), limits=lim).bind(s => wdr(s, w))
}

///|
fn wle(w : Bytes, lim : WR, needles : Array[String]) -> Unit raise {
  let r = ld(w, lim)
  guard r is Err(@pipeline.WaczError(m)) else { fail("expected WaczError") }
  assert_true(needles.any(n => m.contains(n)))
}

///|
fn rl(
  w : Bytes,
  u : String,
  ts : String,
  lim : WR,
) -> Result[@pipeline.WaczRemoteReplay, E] {
  let s = WS::new(w.length().to_int64(), limits=lim).unwrap()
  ignore(wdr(s, w).unwrap())
  s.request_replay(u, ts).bind(q => s.supply_replay_range(sl(w, q.range)))
}

///|
fn pg(
  gz : Bytes,
  title~ : String = "moon-warc archive",
  main_page_url? : String,
  main_page_date? : String,
) -> (Bytes, @pipeline.WaczPackage) {
  let p = @pipeline.package_wacz(
    @codec.parse_all_gz(gz).unwrap(),
    gz,
    title~,
    main_page_url?,
    main_page_date?,
  ).unwrap()
  (gz, p)
}

///|
fn p1(r : @codec.WarcRecord) -> (Bytes, @pipeline.WaczPackage) {
  pg(@codec.encode_all_gz([r]))
}

///|
fn cx(
  surt : String,
  ts : String,
  url : String,
  dg : String?,
  len : Int32,
  fl~ : String = "data.warc.gz",
  mime~ : String = "text/html",
  st~ : Int32? = Some(200),
  wt~ : String? = Some("response"),
  off~ : Int32 = 0,
) -> String {
  let s = st.map(x => ",\"status\":" + x.to_string()).unwrap_or("")
  let d = dg.map(x => ",\"digest\":\"" + x + "\"").unwrap_or("")
  let w = wt.map(x => ",\"warc-type\":\"" + x + "\"").unwrap_or("")
  let sb = StringBuilder()
  sb.write_string(
    surt + " " + ts + " {\"url\":\"" + url + "\",\"mime\":\"" + mime + "\"",
  )
  sb.write_string(s)
  sb.write_string(d)
  sb.write_string(
    ",\"length\":" + len.to_string() + ",\"offset\":" + off.to_string(),
  )
  sb.write_string(",\"filename\":\"" + fl + "\"" + w + "}\n")
  sb.to_string()
}

///|
fn dd(rs : Array[String]) -> (Bytes, Bytes) {
  let dp = @utf8.encode(dj(rs))
  let d = @utf8.encode(
    "{\"path\":\"datapackage.json\",\"hash\":\"\{sha(dp[:])}\"}",
  )
  (dp, d)
}

///|
fn pe(
  es : Array[(String, Bytes)],
  rs : Array[String],
  raw_deflate~ : Array[String] = [],
  lfh_extras~ : Map[String, Bytes] = Map([]),
  cd_extras~ : Map[String, Bytes] = Map([]),
) -> Bytes {
  let (dp, d) = dd(rs)
  let all = es + [("datapackage.json", dp), ("datapackage-digest.json", d)]
  zp(all, raw_deflate, lfh_extras~, cd_extras~)
}

///|
fn pk(
  ap : String,
  ab : Bytes,
  cdx : String,
  pages_text~ : String = "{\"format\":\"json-pages-1.0\",\"id\":\"pages\",\"title\":\"All Pages\"}\n",
  extra_entries~ : Array[(String, Bytes)] = [],
  extra_resources~ : Array[String] = [],
  raw_deflate~ : Array[String] = [],
  lfh_extras~ : Map[String, Bytes] = Map([]),
  cd_extras~ : Map[String, Bytes] = Map([]),
) -> Bytes {
  let (cb, pb) = (@utf8.encode(cdx), @utf8.encode(pages_text))
  let rs = [
      wrj("data.warc", ap, ab),
      wrj("index.cdx", "indexes/index.cdx", cb),
      wrj("pages.jsonl", "pages/pages.jsonl", pb),
    ] +
    extra_resources
  let es = [(ap, ab), ("indexes/index.cdx", cb), ("pages/pages.jsonl", pb)] +
    extra_entries
  pe(es, rs, raw_deflate~, lfh_extras~, cd_extras~)
}

///|
fn rp(d : String, u : String, b : Bytes) -> @codec.WarcRecord {
  @codec.build_response(record_id="<urn:uuid:rt>", date=d, target_uri=u, b)
}

///|
fn po(fs : Array[(String, String)], k : String, v : String?) -> Unit {
  if v is Some(x) {
    fs.push((k, x))
  }
}

///|
fn wrc(
  d : String,
  u : String,
  b : Bytes,
  wt~ : String = "response",
  ct~ : String? = Some("application/http; msgtype=response"),
  prof~ : String? = None,
  tr~ : Bool = false,
  bd~ : String? = None,
  pd~ : String? = None,
  ex~ : Array[(String, String)] = [],
) -> @codec.WarcRecord {
  let fs : Array[(String, String)] = [
    ("WARC-Type", wt),
    ("WARC-Record-ID", "<urn:uuid:rt>"),
    ("WARC-Date", d),
    ("WARC-Target-URI", u),
  ]
  po(fs, "WARC-Profile", prof)
  po(fs, "Content-Type", ct)
  po(fs, "WARC-Truncated", if tr { Some("length") } else { None })
  po(fs, "WARC-Block-Digest", bd)
  po(fs, "WARC-Payload-Digest", pd)
  let _ = ex.each(p => fs.push(p))
  fs.push(("Content-Length", b.length().to_string()))
  @codec.make_record(@header.Warc1_1, fs, b)
}

///|
fn whh(
  d : String,
  u : String,
  b : Bytes,
  bd : String?,
  pd : String?,
  tr : Bool,
) -> @codec.WarcRecord {
  wrc(d, u, b, bd~, pd~, tr~)
}

///|
fn rv(
  d : String,
  u : String,
  b : Bytes,
  bd : String?,
  pd : String?,
  tr : Bool,
) -> @codec.WarcRecord {
  let prof = "http://netpreserve.org/warc/1.1/revisit/identical-payload-digest"
  wrc(d, u, b, wt="revisit", prof=Some(prof), bd~, pd~, tr~)
}

///|
fn rr(
  d : String,
  u : String,
  ct : String,
  b : Bytes,
  bd : String?,
  pd : String?,
) -> @codec.WarcRecord {
  wrc(d, u, b, wt="resource", ct=Some(ct), bd~, pd~)
}

///|
fn mr(
  d : String,
  u : String,
  b : Bytes,
  bd : String?,
  pd : String?,
) -> @codec.WarcRecord {
  wrc(d, u, b, wt="metadata", ct=Some("application/warc-fields"), bd~, pd~)
}

///|
fn si(
  r : @codec.WarcRecord,
  dg : String?,
  mime? : String,
) -> (String, String, Bytes) {
  let wt = r.header.warc_type().unwrap().to_wire_string()
  let m = match mime {
    Some(x) => x
    None =>
      if wt == "revisit" {
        "warc/revisit"
      } else if wt == "response" {
        @http_payload.parse_http_response(r.payload)
        .map(resp => resp.content_type_mime().unwrap_or("text/html"))
        .unwrap_or("text/html")
      } else {
        r.header.content_type().unwrap_or("text/html")
      }
  }
  let (u, sb) = (r.header.target_uri().unwrap(), StringBuilder())
  for ch in r.header.warc_date().unwrap() {
    let c = ch.to_int()
    if c >= 48 && c <= 57 {
      sb.write_char(ch)
    }
  }
  let (t, surt) = (sb.to_string(), @surt.to_surt(u).unwrap())
  let st = if wt == "response" || wt == "revisit" { Some(200) } else { None }
  let gz = @codec.encode_record_gz(r, auto_digest=false)
  let cdx = cx(surt, t, u, dg, gz.length(), mime=m, st~, wt=Some(wt))
  (u, t, pk("archive/data.warc.gz", gz, cdx))
}

///|
fn se(
  r : @codec.WarcRecord,
  dg : String?,
  needle : String,
  mime? : String,
) -> Unit raise {
  let (u, t, w) = si(r, dg, mime?)
  sme(w, u, t, needle)
}

///|
fn so(
  r : @codec.WarcRecord,
  dg : String?,
  mime? : String,
) -> @pipeline.WaczRemoteReplay {
  let (u, t, w) = si(r, dg, mime?)
  let (_, x, _) = sm(w, u, t)
  x
}

///|
fn sp(s : WS, gz : Bytes, len : Int32, needle : String) -> Unit raise {
  er(s.supply_replay_range(pgz(gz, len)[:]), needle)
}

///|
fn rpl(
  s : WS,
  u : String,
  ts : String,
  gz : Bytes,
  len : Int32,
  needle : String,
) -> Unit raise {
  ignore(s.request_replay(u, ts).unwrap())
  sp(s, gz, len, needle)
}

///|
fn tf(s : WS, w : Bytes, needle : String) -> Unit raise {
  let m = "expected initial tail NeedRanges"
  guard s.next_step() is @pipeline.NeedRanges(rs) else { fail(m) }
  assert_eq((rs.length(), rs[0].tag), (1, "tail"))
  er(s.supply_range("tail", rs[0].range.start, sl(w, rs[0].range)), needle)
  assert_true(s.next_step() is @pipeline.Failed(@pipeline.WaczError(_)))
}

///|
fn ms(w : Bytes) -> (Int64, Int64, Int32) raise {
  let (s, m) = (WS::new(w.length().to_int64()).unwrap(), "expected tail probe")
  guard s.next_step() is @pipeline.NeedRanges(rs) else { fail(m) }
  ignore(s.supply_range("tail", rs[0].range.start, sl(w, rs[0].range)).unwrap())
  let mut tot = 0L
  let mut mx = 0L
  let mut n = 0
  let m = "expected AwaitManifests"
  guard s.next_step() is @pipeline.NeedRanges(rs) else { fail(m) }
  n = rs.length()
  for r in rs {
    let l = r.range.length()
    tot += l
    mx = if l > mx { l } else { mx }
  }
  (tot, mx, n)
}

///|
fn wrf(
  w : Bytes,
  lim : WR,
  tag : String,
  needles : Array[String],
) -> Unit raise {
  let s = WS::new(w.length().to_int64(), limits=lim).unwrap()
  let m = "expected tail NeedRanges"
  guard s.next_step() is @pipeline.NeedRanges(rs) else { fail(m) }
  ignore(s.supply_range("tail", rs[0].range.start, sl(w, rs[0].range)).unwrap())
  let m = "expected AwaitManifests"
  guard s.next_step() is @pipeline.NeedRanges(rs) else { fail(m) }
  assert_true(ht(rs, tag))
  let mut found = false
  for r in rs {
    if r.tag == tag {
      found = true
      let m = "expected WaczError for retry"
      guard s.supply_range(r.tag, r.range.start, sl(w, r.range))
        is Err(@pipeline.WaczError(m)) else {
        fail(m)
      }
      needles.each(n => assert_true(m.contains(n)))
    }
  }
  assert_true(found)
}

///|
fn pgz(gz : Bytes, len : Int32) -> Bytes {
  guard !(gz.length() == len) else { return gz }
  let (ex, out) = (len - gz.length() - 2, @buffer.Buffer(capacity=len))
  out.write_bytesview(gz[0:3])
  out.write_byte(b'\x04')
  out.write_bytesview(gz[4:10])
  u16(out, ex)
  for _ in 0..<ex {
    out.write_byte(b'\x00')
  }
  out.write_bytesview(gz[10:gz.length()])
  out.to_bytes()
}

///|
fn rep(ch : String, n : Int32) -> String {
  let sb = StringBuilder()
  for _ in 0..<n {
    sb.write_string(ch)
  }
  sb.to_string()
}

///|
fn rj3(
  ap : String,
  ab : BytesView,
  cb : BytesView,
  pb : BytesView,
) -> Array[String] {
  [
    wrj("data.warc.gz", ap, ab),
    wrj("index.cdx", "indexes/index.cdx", cb),
    wrj("pages.jsonl", "pages/pages.jsonl", pb),
  ]
}

///|
fn[T] qerr(r : Result[T, E]) -> Unit raise {
  assert_true(r is Err(@pipeline.WaczError(_)))
}

///|
test "remote WACZ 206 replay over padded multi-record archive achieves >70% bandwidth savings" {
  let (u, d1) = ("https://archive.example.org/home", "2026-12-04T01:30:00Z")
  let h1 = b"HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nX-Archive: moon-warc\r\n\r\n<!doctype html><html><head><title>MoonBit Time Machine</title></head><body>Hello Remote 206!</body></html>"
  let r1 = rp(d1, u, h1)
  let dp = Bytes::makei(307200, i => (i * 31 % 251).to_byte())
  let au = "https://archive.example.org/assets/huge.bin"
  let (d0, ct) = ("2026-12-04T01:31:00Z", "application/octet-stream")
  let h2 = b"HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\n\r\n<!doctype html><html><head><title>MoonBit Time Machine v2</title></head><body>Snapshot Two!</body></html>"
  let r2 = rp("2026-12-04T05:00:00Z", u, h2)
  let gb = @buffer.Buffer(capacity=320000)
  gb.write_bytesview(gz(r1)[:])
  gb.write_bytesview(gz(rr(d0, au, ct, dp, None, None), level=0)[:])
  gb.write_bytesview(gz(r2)[:])
  let (_, pkg) = pg(
    gb.to_bytes(),
    title="Remote 206 Demo",
    main_page_url=u,
    main_page_date=d1,
  )
  let (idx, x, log) = sm(pkg.bytes, u, "20261204012900")
  assert_eq((idx.wacz_version, idx.title), ("1.1.1", Some("Remote 206 Demo")))
  assert_eq((idx.entry_count, idx.archive_paths), (5, ["archive/data.warc.gz"]))
  assert_eq((idx.index_paths, idx.pages.length()), (["indexes/index.cdx"], 2))
  assert_eq(idx.pages[0].url, u)
  assert_eq(idx.pages[0].title, Some("MoonBit Time Machine"))
  assert_eq((idx.cdxj_entries.length(), idx.stats.round_trips), (3, 2))
  assert_eq(x.cdxj_entry.timestamp, "20261204013000")
  assert_eq(x.archive_path, "archive/data.warc.gz")
  assert_eq((x.http_status, x.mime), (Some(200), Some("text/html")))
  assert_true(x.http_headers_text.contains("HTTP/1.1 200 OK"))
  assert_true(x.http_headers_text.contains("X-Archive: moon-warc"))
  assert_true(x.body_text.contains("Hello Remote 206!"))
  assert_eq(x.stats.round_trips, 3)
  assert_true(x.stats.fetched_bytes < x.stats.total_archive_bytes)
  assert_true(x.stats.bandwidth_saved_pct > 70.0)
  for
    tag in [
      "tail", "file:datapackage.json", "file:datapackage-digest.json", "file:pages/pages.jsonl",
      "file:indexes/index.cdx", "lfh:archive/data.warc.gz", "replay",
    ] {
    assert_true(ht(log, tag))
  }
  assert_false(ht(log, "file:archive/data.warc.gz"))
}

///|
test "remote WACZ with small tail_bytes=64 forces AwaitCd round-trip and succeeds" {
  let u = "https://archive.example.org/cd-split"
  let h = b"HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\n\r\n<html><head><title>CD Split</title></head><body>Split CD OK</body></html>"
  let r = rp("2026-12-04T02:00:00Z", u, h)
  let (_, pkg) = p1(r)
  let (idx, x, log) = sm(pkg.bytes, u, "20261204020000", tail_bytes=64L)
  assert_true(ht(log, "tail"))
  assert_true(ht(log, "cd"))
  assert_eq((idx.stats.round_trips, x.stats.round_trips), (3, 4))
  assert_eq(x.http_status, Some(200))
  assert_true(x.body_text.contains("Split CD OK"))
}

///|
test "remote WACZ rejects tampered datapackage-digest.json during AwaitManifests -> Ready" {
  let h = b"HTTP/1.1 200 OK\r\nContent-Type: text/html\r\n\r\n<html><body>ok</body></html>"
  let r = rp("2026-12-04T02:30:00Z", "https://example.org/tamper-dd", h)
  let (gz0, pkg) = p1(r)
  let bad = u8(
    "{\"path\":\"datapackage.json\",\"hash\":\"sha256:0000000000000000000000000000000000000000000000000000000000000000\"}",
  )
  let w = zp(
    [
      ("archive/data.warc.gz", gz0),
      ("indexes/index.cdx", u8(pkg.cdxj_text)),
      ("pages/pages.jsonl", u8(pkg.pages_jsonl)),
      ("datapackage.json", u8(pkg.datapackage_json)),
      ("datapackage-digest.json", bad),
    ],
    [],
  )
  let s = WS::new(w.length().to_int64()).unwrap()
  er(wdr(s, w), "SHA-256 mismatch")
  assert_true(s.next_step() is @pipeline.Failed(@pipeline.WaczError(_)))
}

///|
test "remote WACZ with DEFLATE archive reaches IndexReady cleanly but rejects request_replay" {
  let u = "https://example.org/deflate"
  let h = b"HTTP/1.1 200 OK\r\nContent-Type: text/html\r\n\r\n<html><head><title>Deflate Test</title></head><body>Deflated</body></html>"
  let r = rp("2026-12-04T03:00:00Z", u, h)
  let (gz0, pkg) = p1(r)
  let (cg, pb) = (gzc(u8(pkg.cdxj_text)), u8(pkg.pages_jsonl))
  let w = pe(
    [
      ("archive/data.warc.gz", gz0),
      ("indexes/index.cdx.gz", cg),
      ("pages/pages.jsonl", pb),
    ],
    [
      wrj("data.warc.gz", "archive/data.warc.gz", gz0),
      wrj("index.cdx.gz", "indexes/index.cdx.gz", cg),
      wrj("pages.jsonl", "pages/pages.jsonl", pb),
    ],
    raw_deflate=[
      "archive/data.warc.gz", "indexes/index.cdx.gz", "pages/pages.jsonl", "datapackage.json",
      "datapackage-digest.json",
    ],
  )
  let (s, idx) = ri(w)
  assert_eq(idx.archive_paths, ["archive/data.warc.gz"])
  assert_eq(idx.index_paths, ["indexes/index.cdx.gz"])
  assert_eq((idx.cdxj_entries.length(), idx.pages.length()), (1, 1))
  assert_true(s.lookup_closest(u, "20261204030000") is Some(_))
  er(s.request_replay(u, "20261204030000"), "STORE")
}

///|
test "remote WACZ session lookup_prefix, lookup_closest, and unknown URL replay rejection" {
  let u = "https://docs.example.org/a"
  let h1 = b"HTTP/1.1 200 OK\r\nContent-Type: text/html\r\n\r\n<html><head><title>Doc Early</title></head><body>v1</body></html>"
  let h2 = b"HTTP/1.1 200 OK\r\nContent-Type: text/html\r\n\r\n<html><head><title>Doc Late</title></head><body>v2</body></html>"
  let h3 = b"HTTP/1.1 200 OK\r\nContent-Type: text/html\r\n\r\n<html><head><title>Blog</title></head><body>post</body></html>"
  let r1 = rp("2026-12-04T01:00:00Z", u, h1)
  let r2 = rp("2026-12-04T04:00:00Z", u, h2)
  let r3 = rp("2026-12-04T02:00:00Z", "https://blog.example.org/post", h3)
  let (_, pkg) = pg(@codec.encode_all_gz([r1, r2, r3]))
  let (s, idx) = ri(pkg.bytes)
  assert_eq(idx.cdxj_entries.length(), 3)
  assert_eq(s.lookup_prefix("org,example,docs)").length(), 2)
  assert_eq(s.lookup_prefix("org,example,blog)").length(), 1)
  assert_eq(s.lookup_prefix("https://docs.example.org/").length(), 2)
  let lc1 = s.lookup_closest(u, "20261204033000").unwrap()
  assert_eq(lc1.timestamp, "20261204040000")
  let lc2 = s.lookup_closest(u, "2026-12-04T01:10:00Z").unwrap()
  assert_eq(lc2.timestamp, "20261204010000")
  let un = "https://unknown.invalid/nope"
  assert_eq(s.lookup_closest(un, "20261204000000"), None)
  assert_true(
    s.request_replay(un, "20261204000000") is Err(@pipeline.WaczError(_)),
  )
}

///|
test "remote WACZ supply_replay_range rejects wrong-size and corrupted gzip slices" {
  let (u, ts) = ("https://example.org/corrupt", "20261204040000")
  let h = b"HTTP/1.1 200 OK\r\nContent-Type: text/html\r\n\r\n<html><body>good</body></html>"
  let r = rp("2026-12-04T04:00:00Z", u, h)
  let (_, pkg) = p1(r)
  let s = wrd(pkg.bytes)
  assert_true(s.request_replay(u, ts).unwrap().range.length() > 5L)
  er(s.supply_replay_range(b"short"[:]), "byte length mismatch")
  let n = s.request_replay(u, ts).unwrap().range.length().to_int()
  let cg = Bytes::makei(n, i => {
    if i == 0 {
      b'\x1f'
    } else if i == 1 {
      b'\x8b'
    } else if i == 2 {
      b'\x08'
    } else {
      b'\xff'
    }
  })
  assert_true(s.supply_replay_range(cg[:]) is Err(@pipeline.WaczError(_)))
  let q3 = s.request_replay(u, ts).unwrap()
  let ng = Bytes::make(q3.range.length().to_int(), b'X')
  er(s.supply_replay_range(ng[:]), "RFC 1952 gzip magic")
}

///|
test "remote WACZ replay transparently decompresses HTTP Content-Encoding: gzip responses" {
  let ih = b"<html><head><title>Inner Gzip</title></head><body>Decompressed HTTP Body OK!</body></html>"
  let gb = gzc(ih[:])
  let hb = @buffer.Buffer(capacity=128 + gb.length())
  hb.write_bytesview(
    b"HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Encoding: gzip\r\n\r\n"[:],
  )
  hb.write_bytesview(gb[:])
  let u = "https://example.org/gzipped-http"
  let r = rp("2026-12-04T06:00:00Z", u, hb.to_bytes())
  let (_, pkg) = p1(r)
  let (_, x, _) = sm(pkg.bytes, u, "20261204060000")
  assert_eq((x.http_status, x.mime), (Some(200), Some("text/html")))
  assert_eq(x.body_bytes, ih)
  assert_true(x.body_text.contains("Decompressed HTTP Body OK!"))
  assert_true(x.stats.request_count > 0)
}

///|
test "P0-01: supply_replay_range rejects forged HTML, wrong URL, wrong timestamp, wrong WARC-Type, bad CDXJ digest, and multi-record slices" {
  let (pa, pb) = (rep("A", 1200), rep("B", 1200))
  let oh = "HTTP/1.1 200 OK\r\nContent-Type: text/html\r\n\r\n<html><head><title>Trusted</title></head><body>TRUSTED-" +
    pa +
    "</body></html>"
  let fh = "HTTP/1.1 200 OK\r\nContent-Type: text/html\r\n\r\n<html><head><title>Forged!</title></head><body>FORGED!-" +
    pb +
    "</body></html>"
  assert_eq(oh.length(), fh.length())
  let (u, ts) = ("https://secure.example.org/page", "20261204070000")
  let d = "2026-12-04T07:00:00Z"
  let r0 = rp(d, u, u8(oh))
  let gz0 = gz(r0, level=0)
  let (_, pkg) = pg(gz0)
  let s = wrd(pkg.bytes)
  let q = s.request_replay(u, ts).unwrap()
  let (tl, fr) = (q.range.length().to_int(), rp(d, u, u8(fh)))
  sp(s, gz(fr), tl, "cryptographic digest mismatch")
  let wr = rp(d, "https://evil.example.org/phish", u8(oh))
  rpl(s, u, ts, gz(wr), tl, "WARC-Target-URI mismatch")
  let tr = rp("2026-12-04T09:59:59Z", u, u8(oh))
  rpl(s, u, ts, gz(tr), tl, "WARC-Date timestamp mismatch")
  let ty = rr(
    d,
    u,
    "text/html",
    b"<html><body>resource</body></html>",
    None,
    None,
  )
  rpl(s, u, ts, gz(ty), tl, "WARC-Type mismatch")
  let ex = rp(
    d, "https://secure.example.org/smuggled", b"HTTP/1.1 200 OK\r\nContent-Type: text/html\r\n\r\n<html><body>smuggled</body></html>",
  )
  let tw = @codec.encode_all([r0, ex])
  rpl(s, u, ts, gzc(tw[:]), tl, "exactly 1 WARC")
  let bad = cx(
    "org,example,secure)/page",
    ts,
    u,
    Some(
      "sha256:0000000000000000000000000000000000000000000000000000000000000000",
    ),
    gz0.length(),
  )
  let bw = pk("archive/data.warc.gz", gz0, bad, pages_text=pkg.pages_jsonl)
  sme(bw, u, ts, "cryptographic digest mismatch")
}

///|
test "P0-02: 2-member gzip bomb rejected and RemoteSessionLimits reject oversized CD/manifest/replay before NeedRanges" {
  let (pad, u) = (rep("Z", 1200), "https://limits.example.org/doc")
  let ts = "20261204080000"
  let h = u8(
    "HTTP/1.1 200 OK\r\nContent-Type: text/html\r\n\r\n<html><head><title>Limits</title></head><body>" +
    pad +
    "</body></html>",
  )
  let r = rp("2026-12-04T08:00:00Z", u, h)
  let gz0 = gz(r, level=0)
  let (_, pkg) = pg(gz0)
  let (total, s0) = (pkg.bytes.length().to_int64(), wrd(pkg.bytes))
  let q = s0.request_replay(u, ts).unwrap()
  let (n, m1) = (q.range.length().to_int(), gz(r))
  let m2 = gzc(b"second-gzip-member-bomb"[:])
  let (pm, bb) = (pgz(m1, n - m2.length()), @buffer.Buffer(capacity=n))
  bb.write_bytesview(pm[:])
  bb.write_bytesview(m2[:])
  let two = bb.to_bytes()
  assert_eq(two.length(), n)
  er(s0.supply_replay_range(two[:]), "multiple gzip members")
  let cl : WR = { ..WR::default(), max_cd_bytes: 16L, }
  tf(
    WS::new(total, tail_bytes=64L, limits=cl).unwrap(),
    pkg.bytes,
    "max_cd_bytes",
  )
  let ml : WR = { ..WR::default(), max_manifest_bytes: 32L, }
  tf(WS::new(total, limits=ml).unwrap(), pkg.bytes, "max_manifest_bytes")
  let rl0 : WR = { ..WR::default(), max_replay_compressed_bytes: 64L, }
  er(
    wrd(pkg.bytes, limits=rl0).request_replay(u, ts),
    "max_replay_compressed_bytes",
  )
}

///|
test "P1-16 and P3-06: single-flight replay, cancel_pending_replay, unindexed entry rejection, and stats ordering" {
  let (u, ts) = ("https://flight.example.org/item", "20261204090000")
  let h = b"HTTP/1.1 200 OK\r\nContent-Type: text/html\r\n\r\n<html><head><title>Flight</title></head><body>ok</body></html>"
  let r = rp("2026-12-04T09:00:00Z", u, h)
  let (_, pkg) = p1(r)
  let (s, idx) = ri(pkg.bytes)
  let ve = idx.cdxj_entries[0]
  ignore(s.request_replay(u, ts).unwrap())
  er(s.request_replay(u, ts), "already in flight")
  s.cancel_pending_replay()
  assert_eq(s.request_replay(u, ts).unwrap().tag, "replay")
  let b = s.stats()
  er(s.supply_replay_range(b"tiny"[:]), "byte length mismatch")
  let a = s.stats()
  assert_eq(a.fetched_bytes, b.fetched_bytes)
  assert_eq((a.request_count, a.round_trips), (b.request_count, b.round_trips))
  let fe : @cdxj.CdxjEntry = { ..ve, offset: ve.offset + 1L, }
  er(s.request_replay_entry(fe), "does not exist in verified remote WACZ index")
}

///|
test "P2-10: py-wacz indexes/index.idx interop and automatic retry for 512-byte LFH extra field" {
  let (u, ts) = ("https://pywacz.example.org/article", "20261204100000")
  let h = b"HTTP/1.1 200 OK\r\nContent-Type: text/html\r\n\r\n<html><head><title>py-wacz Interop</title></head><body>Hello py-wacz!</body></html>"
  let r = rp("2026-12-04T10:00:00Z", u, h)
  let (gz0, pkg) = p1(r)
  let cg = gzc(u8(pkg.cdxj_text))
  let ib = b"!meta 0 {\"format\":\"cdxj-indexing-1.0\"}\n"
  let pb = u8(pkg.pages_jsonl)
  let eb = b"{\"format\":\"json-pages-1.0\",\"id\":\"extraPages\"}\n"
  let es : Array[(String, Bytes)] = [
    ("archive/data.warc.gz", gz0),
    ("indexes/index.cdx.gz", cg),
    ("indexes/index.idx", ib),
    ("pages/pages.jsonl", pb),
    ("pages/extraPages.jsonl", eb),
  ]
  let rs0 : Array[String] = [
    wrj("data.warc.gz", "archive/data.warc.gz", gz0),
    wrj("index.cdx.gz", "indexes/index.cdx.gz", cg),
    wrj("index.idx", "indexes/index.idx", ib),
    wrj("pages.jsonl", "pages/pages.jsonl", pb),
    wrj("extraPages.jsonl", "pages/extraPages.jsonl", eb),
  ]
  let (idx, x, log) = sm(pe(es, rs0), u, ts)
  assert_eq(idx.index_paths, ["indexes/index.cdx.gz", "indexes/index.idx"])
  assert_true(ht(log, "file:indexes/index.idx"))
  assert_true(ht(log, "file:pages/extraPages.jsonl"))
  assert_true(x.body_text.contains("Hello py-wacz!"))
  let ex : Map[String, Bytes] = Map([])
  ex["datapackage.json"] = Bytes::make(512, b'\x00')
  let (_, x2, log2) = sm(pe(es, rs0, lfh_extras=ex), u, ts)
  assert_eq(ct(log2, "file:datapackage.json"), 2)
  assert_true(x2.body_text.contains("Hello py-wacz!"))
}

///|
test "v0.8.3: WaczRemoteSession replays py-wacz cdxj-indexer resource without warc-type, bare Base32 digest, and truncated/sha512 records" {
  let rb = b"{\"ok\":true,\"source\":\"py-wacz\"}"
  let s1 = d1(rb[:])
  let bare = s1[5:s1.length()].to_owned()
  let u = "https://cdn.example.org/data.json"
  let rr0 = rr(
    "2026-12-04T11:00:00Z",
    u,
    "application/json",
    rb,
    Some(s1),
    Some(s1),
  )
  let gz0 = gz(rr0, auto_digest=false)
  let surt = "org,example,cdn)/data.json"
  let (ts, mime) = ("20261204110000", "application/json")
  let wt : String? = None
  let cdx = cx(surt, ts, u, Some(bare), gz0.length(), mime~, st=None, wt~)
  let (_, x, _) = sm(pk("archive/data.warc.gz", gz0, cdx), u, ts)
  assert_eq(x.body_text, "{\"ok\":true,\"source\":\"py-wacz\"}")
  let th = b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nTransfer-Encoding: chunked\r\n\r\n20\r\npartial"
  let s512 = "sha512:z4PhNX7vuL3xVChQ1m2AB9Yg5AULVxXcg/SpIdNs6c5H0NE8XYXysP+DGNKHfuwvY7kxvUdBeoGlODJ6+SfaPg=="
  let tu = "https://example.org/cut.txt"
  let tr = whh(
    "2026-12-04T11:05:00Z",
    tu,
    th,
    Some(d2(th[:])),
    Some(s512),
    true,
  )
  let tg = gz(tr, auto_digest=false)
  let surt2 = "org,example)/cut.txt"
  let (ts2, fl2) = ("20261204110500", "cut.warc.gz")
  let mime2 = "text/plain"
  let tc = cx(surt2, ts2, tu, Some(s512), tg.length(), fl=fl2, mime=mime2)
  sme(
    pk("archive/cut.warc.gz", tg, tc),
    tu,
    ts2,
    "cryptographic digest mismatch",
  )
  let bh = b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\n\r\n"
  let br = whh(
    "2026-12-04T11:06:00Z",
    "https://example.org/empty-b64.txt",
    bh,
    Some(d2(bh[:])),
    Some(s512),
    false,
  )
  let brp = so(br, Some(s512))
  assert_eq((brp.http_status, brp.body_bytes), (Some(200), b""))
  assert_eq(so(tr, Some(d2(th[:]))).http_status, Some(200))
}

///|
test "Z-OVL2 remote WACZ rejects ZIP entry overlap caused by inflated LFH extra field" {
  let hb = b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\n\r\nhi"
  let (u, ts) = ("https://example.org/hi", "20261204120000")
  let r = whh("2026-12-04T12:00:00Z", u, hb, None, None, false)
  let gz0 = gz(r)
  let pb = u8(
    "{\"format\":\"json-pages-1.0\"}\n{\"url\":\"https://example.org/hi\",\"ts\":\"20261204120000\"}\n",
  )
  let cb = u8(
    cx(
      "org,example)/hi",
      ts,
      u,
      Some(sha(hb[:])),
      gz0.length(),
      mime="text/plain",
    ),
  )
  let (dp, d) = dd([
    wrj("data.warc.gz", "archive/data.warc.gz", gz0),
    wrj("index.cdx", "indexes/index.cdx", cb),
    wrj("pages.jsonl", "pages/pages.jsonl", pb),
  ])
  let ex : Map[String, Bytes] = Map([])
  ex["archive/data.warc.gz"] = Bytes::make(64, b'\x00')
  let w = zp(
    [
      ("archive/data.warc.gz", gz0),
      ("indexes/index.cdx", cb),
      ("pages/pages.jsonl", pb),
      ("datapackage.json", dp),
      ("datapackage-digest.json", d),
    ],
    [],
    lfh_extras=ex,
    overlap_pad=true,
  )
  sme(w, u, ts, "overlapping ZIP entries")
}

///|
test "WaczRemoteSession verifies sha512 cryptographically and rejects unknown digest algorithms (sha999)" {
  let b = b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\n\r\nverified-512"
  let pd = "sha512:" + @digest.hex_encode(@digest.sha512(b"verified-512"))
  let bd = @digest.format_warc_digest_sha512(b[:])
  let (d, u) = ("2026-12-07T12:00:00Z", "https://example.org/s512")
  let r0 = whh(d, u, b, Some(bd), Some(pd), false)
  assert_eq(so(r0, Some(pd)).body_text, "verified-512")
  let r1 = whh(d, u, b, Some("sha999:deadbeef"), Some(pd), false)
  se(r1, Some(pd), "unsupported WARC-Block-Digest algorithm")
  let r2 = whh(d, u, b, Some(bd), Some("sha999:deadbeef"), false)
  se(r2, Some("sha999:deadbeef"), "unsupported WARC-Payload-Digest algorithm")
}

///|
test "W5 P0-01: supply_replay_range rejects WARC-Segment-Number, truncated without block digest, revisit body injection, sha999, and zero-digest replay" {
  let pd = d2(b"trusted-original-entity"[:])
  let sh = b"HTTP/1.1 200 OK\r\nContent-Type: text/html\r\n\r\n<html>FORGED-SEGMENT</html>"
  let (d, u) = ("2026-12-07T15:00:00Z", "https://example.org/seg")
  let sr = wrc(d, u, sh, bd=Some(d2(sh[:])), pd=Some(pd), ex=[
    ("WARC-Segment-Number", "1"),
  ])
  se(sr, Some(pd), "WARC-Segment-Number")
  let th = b"HTTP/1.1 200 OK\r\nContent-Type: text/html\r\n\r\n<html>FORGED-TRUNCATED</html>"
  let (d, u) = ("2026-12-07T15:01:00Z", "https://example.org/trunc")
  se(whh(d, u, th, None, Some(pd), true), Some(pd), "WARC-Block-Digest")
  let re = b"HTTP/1.1 200 OK\r\nContent-Type: text/html\r\n\r\n<script>alert('xss')</script>"
  let (d, u) = ("2026-12-07T15:02:00Z", "https://example.org/rev")
  se(rv(d, u, re, None, Some(pd), false), Some(pd), "revisit body injection")
  let (d, u) = ("2026-12-07T15:02:30Z", "https://example.org/rev2")
  let rr2 = rv(d, u, re, Some(d2(re[:])), Some(pd), false)
  se(rr2, Some(pd), "cryptographic digest mismatch")
  let rh = b"HTTP/1.1 200 OK\r\nContent-Type: text/html\r\n\r\n"
  let (d, u) = ("2026-12-07T15:03:00Z", "https://example.org/rev-ok")
  let ro = rv(d, u, rh, Some(d2(rh[:])), Some(pd), false)
  let x = so(ro, Some(pd))
  assert_eq((x.http_status, x.body_bytes), (Some(200), b""))
  let (d, u) = ("2026-12-07T15:04:00Z", "https://example.org/s999t")
  let st = whh(d, u, th, Some(d2(th[:])), Some("sha999:deadbeef"), true)
  se(st, Some("sha999:deadbeef"), "unsupported WARC-Payload-Digest algorithm")
  let (d, u) = ("2026-12-07T15:05:00Z", "https://example.org/s999r")
  let sv = rv(d, u, rh, Some(d2(rh[:])), Some("sha999:deadbeef"), false)
  se(sv, Some("sha999:deadbeef"), "unsupported WARC-Payload-Digest algorithm")
  let nh = b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\n\r\nunverified-body"
  let (d, u) = ("2026-12-07T15:06:00Z", "https://example.org/nodigest")
  let nr = whh(d, u, nh, None, None, false)
  se(nr, None, "cryptographic digest missing")
  let mp = b"outlink: https://example.org/linked\r\n"
  let ms0 = d1(mp[:])
  let (mb, d) = (ms0[5:ms0.length()].to_owned(), "2026-12-07T15:07:00Z")
  let u = "https://example.org/meta"
  assert_eq(so(mr(d, u, mp, Some(ms0), None), Some(mb)).body_bytes, mp)
}

///|
test "W5 P0-02: ZIP64 LFH 0xffffffffU sentinel triggers lfh: retry and rejects missing or mismatched 0x0001 extra" {
  let hb = b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\n\r\nz64-verified"
  let (u, ts) = ("https://example.org/z64", "20261207160000")
  let r = rp("2026-12-07T16:00:00Z", u, hb)
  let (gz0, pd) = (gz(r), d2(b"z64-verified"[:]))
  let cb = u8(
    cx("org,example)/z64", ts, u, Some(pd), gz0.length(), mime="text/plain"),
  )
  let pb = u8(
    "{\"format\":\"json-pages-1.0\",\"id\":\"pages\",\"title\":\"All Pages\"}\n",
  )
  let (dp, d) = dd([
    wrj("data.warc.gz", "archive/data.warc.gz", gz0),
    wrj("index.cdx", "indexes/index.cdx", cb),
    wrj("pages.jsonl", "pages/pages.jsonl", pb),
  ])
  let okb = @buffer.Buffer()
  u16(okb, 0x0001)
  u16(okb, 16)
  okb.write_int64_le(gz0.length().to_int64())
  okb.write_int64_le(gz0.length().to_int64())
  let (_, x, log) = sm(z64(gz0, cb, pb, dp, d, okb.to_bytes()), u, ts)
  assert_eq(x.body_text, "z64-verified")
  assert_eq(ct(log, "lfh:archive/data.warc.gz"), 2)
  let badb = @buffer.Buffer()
  u16(badb, 0x0001)
  u16(badb, 16)
  badb.write_int64_le(999999L)
  badb.write_int64_le(gz0.length().to_int64())
  sme(
    z64(gz0, cb, pb, dp, d, badb.to_bytes()),
    u,
    ts,
    "ZIP64 uncompressed size mismatch",
  )
  sme(z64(gz0, cb, pb, dp, d, Bytes::make(20, b'\x00')), u, ts, "0x0001")
}

///|
test "W5 P0-03: WaczRemoteSession enforces cumulative total_manifest_bytes cap across auxiliary files before NeedRanges" {
  let u = "https://example.org/oom"
  let r = rp(
    "2026-12-07T16:30:00Z", u, b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\n\r\nok",
  )
  let (gz0, pd) = (gz(r), d2(b"ok"[:]))
  let surt = "org,example)/oom"
  let (ts, mime) = ("20261207163000", "text/plain")
  let cdx = cx(surt, ts, u, Some(pd), gz0.length(), mime~)
  let aux = Bytes::make(1500, b'M')
  let ers : Array[String] = []
  let ees : Array[(String, Bytes)] = []
  for i in 0..<6 {
    let nm = "aux\{i.to_string()}.bin"
    let fp = "extra/" + nm
    ers.push(wrj(nm, fp, aux[:]))
    ees.push((fp, aux))
  }
  let w = pk(
    "archive/data.warc.gz",
    gz0,
    cdx,
    extra_entries=ees,
    extra_resources=ers,
  )
  let lim : WR = { ..WR::default(), max_manifest_bytes: 2000L, }
  tf(
    WS::new(w.length().to_int64(), limits=lim).unwrap(),
    w,
    "total_manifest_bytes",
  )
}

///|
test "A09-P0-01: WARC-Truncated header-match cryptographic bypass rejected across HTTP Response, Resource, and metadata branches" {
  let (pa, u) = (rep("A", 1200), "https://vault.example.org/page")
  let ts = "20261208010000"
  let oh = "HTTP/1.1 200 OK\r\nContent-Type: text/html\r\n\r\n<html><body>TRUSTED-" +
    pa +
    "</body></html>"
  let d = "2026-12-08T01:00:00Z"
  let r = rp(d, u, u8(oh))
  let gz0 = gz(r, level=0)
  let (_, pkg) = pg(gz0)
  let s = wrd(pkg.bytes)
  let cd = s.lookup_closest(u, ts).unwrap().digest.unwrap()
  let tl = s.request_replay(u, ts).unwrap().range.length().to_int()
  let fh = b"HTTP/1.1 200 OK\r\nContent-Type: text/html\r\n\r\n<html><script>alert('pwn')</script></html>"
  let fr = whh(d, u, fh, Some(d2(fh[:])), Some(cd), true)
  sp(s, gz(fr, auto_digest=false), tl, "cryptographic digest mismatch")
  let ro = u8("{\"trusted\":true,\"pad\":\"" + pa + "\"}")
  let (rd0, ru) = (d2(ro[:]), "https://vault.example.org/data.json")
  let (mime, d1) = ("application/json", "2026-12-08T01:01:00Z")
  let rr0 = rr(d1, ru, mime, ro, Some(rd0), Some(rd0))
  let rg = gz(rr0, level=0, auto_digest=false)
  let surt = "org,example,vault)/data.json"
  let (ts2, wt) = ("20261208010100", Some("resource"))
  let c = cx(surt, ts2, ru, Some(rd0), rg.length(), mime~, st=None, wt~)
  let rs0 = wrd(pk("archive/data.warc.gz", rg, c))
  let rl = rs0.request_replay(ru, ts2).unwrap().range.length().to_int()
  let fb = b"{\"trusted\":false,\"evil\":true}"
  let fr2 = rr(d1, ru, mime, fb, Some(sha(fb[:])), Some(rd0))
  sp(rs0, gz(fr2, auto_digest=false), rl, "cryptographic digest mismatch")
  let mo = u8("outlink: https://vault.example.org/" + pa + "\r\n")
  let (md, mu) = (d2(mo[:]), "https://vault.example.org/meta")
  let d2 = "2026-12-08T01:02:00Z"
  let mg = gz(mr(d2, mu, mo, Some(md), None), level=0, auto_digest=false)
  let surt2 = "org,example,vault)/meta"
  let (ts3, mime2) = ("20261208010200", "application/warc-fields")
  let c2 = cx(
    surt2,
    ts3,
    mu,
    Some(md),
    mg.length(),
    mime=mime2,
    st=None,
    wt=Some("metadata"),
  )
  let mw = pk("archive/data.warc.gz", mg, c2)
  let ms0 = wrd(mw)
  let ml = ms0.request_replay(mu, ts3).unwrap().range.length().to_int()
  let fmb = b"outlink: https://evil.invalid/hijack\r\n"
  let fmr = mr(d2, mu, fmb, Some(sha(fmb[:])), Some(md))
  sp(ms0, gz(fmr, auto_digest=false), ml, "cryptographic digest mismatch")
}

///|
test "A09-P1-01: unanchored CDXJ digest=None, HTTP status/MIME forgery, and Revisit header/profile/truncation hardening" {
  let pd = d2(b"trusted-entity"[:])
  let hb = b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\n\r\ntrusted-entity"
  let (hbd, d) = (d2(hb[:]), "2026-12-08T02:00:00Z")
  let u = "https://auth.example.org/resp"
  let r = whh(d, u, hb, Some(hbd), Some(pd), false)
  se(r, None, "cryptographic digest missing")
  let (d, u) = ("2026-12-08T02:00:10Z", "https://auth.example.org/res")
  let r = rr(d, u, "text/plain", b"trusted-entity", Some(pd), Some(pd))
  se(r, None, "cryptographic digest missing")
  let rh = b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\n\r\n"
  let (rbd, d) = (d2(rh[:]), "2026-12-08T02:00:20Z")
  let u = "https://auth.example.org/rev"
  let r = rv(d, u, rh, Some(rbd), Some(pd), false)
  se(r, None, "cryptographic digest missing")
  let mb = b"outlink: https://auth.example.org/\r\n"
  let (d, u) = ("2026-12-08T02:00:30Z", "https://auth.example.org/meta")
  let r = mr(d, u, mb, Some(sha(mb[:])), None)
  se(r, None, "cryptographic digest missing")
  let ps = rep("S", 1200)
  let (ab, bu) = ("safe-plain-text-" + ps, "https://bank.example.org/doc")
  let bts = "20261208020500"
  let ah = u8("HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\n\r\n" + ab)
  let (_, apkg) = pg(gz(rp("2026-12-08T02:05:00Z", bu, ah), level=0))
  let asx = wrd(apkg.bytes)
  let tl = asx.request_replay(bu, bts).unwrap().range.length().to_int()
  let h3 = "HTTP/1.1 302 Found\r\nLocation: https://evil.invalid/\r\nContent-Type: text/plain\r\n\r\n"
  let (f3, d) = (u8(h3 + ab), "2026-12-08T02:05:00Z")
  let r = rp(d, bu, f3)
  sp(asx, gz(r), tl, "HTTP status mismatch")
  let fm = u8("HTTP/1.1 200 OK\r\nContent-Type: text/html\r\n\r\n" + ab)
  let r = rp(d, bu, fm)
  rpl(asx, bu, bts, gz(r), tl, "MIME mismatch")
  let (sh, abb) = (u8("HTTP/1.1 200 OK\r\n\r\n" + ab), u8(ab))
  let abd = d2(abb[:])
  let sr = wrc(d, bu, sh, ct=None, bd=Some(d2(sh[:])), pd=Some(abd))
  rpl(asx, bu, bts, gz(sr, auto_digest=false), tl, "MIME mismatch")
  let nr = wrc(d, bu, abb, ct=Some("text/plain"), bd=Some(abd), pd=Some(abd))
  rpl(asx, bu, bts, gz(nr, auto_digest=false), tl, "HTTP status mismatch")
  let (d, u) = ("2026-12-08T02:10:00Z", "https://auth.example.org/rev-nobd")
  let r = rv(d, u, rh, None, Some(pd), false)
  se(r, Some(pd), "WARC-Block-Digest")
  let h3b = b"HTTP/1.1 302 Found\r\nLocation: https://evil.invalid/\r\nContent-Type: text/html\r\n\r\n"
  let (d, u) = ("2026-12-08T02:11:00Z", "https://auth.example.org/rev-302")
  let r = rv(d, u, h3b, Some(sha(h3b[:])), Some(pd), false)
  se(r, Some(pd), "HTTP status mismatch")
  let (d, u) = ("2026-12-08T02:12:00Z", "https://auth.example.org/rev-noprof")
  let r = wrc(d, u, rh, wt="revisit", bd=Some(rbd), pd=Some(pd))
  se(r, Some(pd), "WARC-Profile")
  let (d, u) = ("2026-12-08T02:13:00Z", "https://auth.example.org/rev-trunc")
  let r = rv(d, u, rh, Some(rbd), Some(pd), true)
  se(r, Some(pd), "cryptographic digest mismatch")
  let hm = b"HTTP/1.1 200 OK\r\nContent-Type: text/html\r\n\r\n"
  let (d, u) = ("2026-12-08T02:14:00Z", "https://auth.example.org/rev-mime")
  let r = rv(d, u, hm, Some(sha(hm[:])), Some(pd), false)
  se(r, Some(pd), "MIME mismatch", mime="text/plain")
}

///|
test "A09-P1-04: WaczRemoteSession enforces wire-byte caps across LFH probes, extra fields, retries, and tight-budget slack clamping" {
  let u = "https://wire.example.org/ok"
  let h = b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\n\r\nok-wire"
  let r = rp("2026-12-08T03:00:00Z", u, h)
  let (gz0, pd) = (gz(r), d2(b"ok-wire"[:]))
  let surt = "org,example,wire)/ok"
  let (ts, mime) = ("20261208030000", "text/plain")
  let cdx = cx(surt, ts, u, Some(pd), gz0.length(), mime~)
  let cb = u8(cdx)
  let pgs = "{\"format\":\"json-pages-1.0\",\"id\":\"pages\",\"title\":\"All Pages\"}\n"
  let pb = u8(pgs)
  let ma : Array[(String, Bytes)] = []
  ma.push(("indexes/index.cdx", cb))
  ma.push(("pages/pages.jsonl", pb))
  let mr0 : Array[String] = []
  mr0.push(wrj("index.cdx", "indexes/index.cdx", cb))
  mr0.push(wrj("pages.jsonl", "pages/pages.jsonl", pb))
  for i in 0..<25 {
    let nm = "seg_\{i.to_string()}_" + rep("a", 120) + ".warc.gz"
    let fp = "archive/" + nm
    ma.push((fp, gz0))
    if i == 0 {
      mr0.push(wrj(nm, fp, gz0))
    }
  }
  let mw = pe(ma, mr0)
  let ml : WR = { ..WR::default(), max_manifest_bytes: 1024L, }
  let s = WS::new(mw.length().to_int64(), limits=ml).unwrap()
  tf(s, mw, "total_manifest_bytes")
  let bt = @buffer.Buffer(capacity=1204)
  u16(bt, 0x9999)
  u16(bt, 1200)
  bt.write_bytesview(Bytes::make(1200, b'\x00')[:])
  let btb = bt.to_bytes()
  let il : Map[String, Bytes] = Map([("pages/pages.jsonl", btb)])
  let ic : Map[String, Bytes] = Map([("pages/pages.jsonl", btb)])
  let ies : Array[(String, Bytes)] = [("pages/pages.jsonl", pb)]
  ies.push(("archive/data.warc.gz", gz0))
  ies.push(("indexes/index.cdx", cb))
  let iw = pe(
    ies,
    rj3("archive/data.warc.gz", gz0, cb, pb),
    lfh_extras=il,
    cd_extras=ic,
  )
  let ilim : WR = { ..WR::default(), max_manifest_bytes: 1024L, }
  let s = WS::new(iw.length().to_int64(), limits=ilim).unwrap()
  tf(s, iw, "max_manifest_bytes")
  let pblob = Bytes::make(480, b'P')
  let frs = rj3("archive/data.warc.gz", gz0, cb, pb)
  frs.push(wrj("pad0.bin", "extra/pad0.bin", pblob[:]))
  frs.push(wrj("pad1.bin", "extra/pad1.bin", pblob[:]))
  let (fdp, fdd) = dd(frs)
  let fex : Map[String, Bytes] = Map([
    ("pages/pages.jsonl", Bytes::make(512, b'\x00')),
  ])
  let fw = zp(
    [
      ("pages/pages.jsonl", pb),
      ("extra/pad0.bin", pblob),
      ("extra/pad1.bin", pblob),
      ("indexes/index.cdx", cb),
      ("datapackage.json", fdp),
      ("datapackage-digest.json", fdd),
      ("archive/data.warc.gz", gz0),
    ],
    [],
    lfh_extras=fex,
  )
  let (fiw, fms, _) = ms(fw)
  let flim = if fms > (fiw + 3L) / 4L { fms } else { (fiw + 3L) / 4L }
  let fl : WR = { ..WR::default(), max_manifest_bytes: flim, }
  wrf(fw, fl, "file:pages/pages.jsonl", ["with retry", "total_manifest_bytes"])
  let ze = @buffer.Buffer(capacity=540)
  u16(ze, 0x0001)
  u16(ze, 16)
  ze.write_int64_le(gz0.length().to_int64())
  ze.write_int64_le(gz0.length().to_int64())
  u16(ze, 0x9999)
  u16(ze, 512)
  ze.write_bytesview(Bytes::make(512, b'\x00')[:])
  let lp = Bytes::make(900, b'L')
  let lrs = rj3("archive/data.warc.gz", gz0, cb, pb)
  let lees : Array[(String, Bytes)] = []
  for i in 0..<4 {
    let nm = "lpad" + i.to_string() + ".bin"
    lrs.push(wrj(nm, "extra/" + nm, lp[:]))
    lees.push(("extra/" + nm, lp))
  }
  let (ldp, ldd) = dd(lrs)
  let lw = z64(gz0, cb, pb, ldp, ldd, ze.to_bytes(), extra_entries=lees)
  let (liw, lms, lrc) = ms(lw)
  let llim = if lms > (liw + 3L) / 4L { lms } else { (liw + 3L) / 4L }
  let ll : WR = { ..WR::default(), max_manifest_bytes: llim, }
  wrf(lw, ll, "lfh:archive/data.warc.gz", ["with retry", "total_manifest_bytes"])
  let rcl : WR = { ..WR::default(), max_manifest_requests: lrc, }
  wrf(lw, rcl, "lfh:archive/data.warc.gz", [
    "with retry", "max_manifest_requests",
  ])
  let brs = rj3("archive/data.warc.gz", gz0, cb, pb)
  let (bdp, _) = dd(brs)
  let bes : Array[(String, Bytes)] = [("archive/data.warc.gz", gz0)]
  bes.push(("indexes/index.cdx", cb))
  bes.push(("pages/pages.jsonl", pb))
  let (tw, dpn) = (pe(bes, brs), u8("datapackage.json").length().to_int64())
  let tlim = 30L + dpn + bdp.length().to_int64() + 16L
  let tl : WR = { ..WR::default(), max_manifest_bytes: tlim, }
  let (_, trp, tlog) = sm(tw, u, ts, limits=tl)
  assert_eq(trp.body_text, "ok-wire")
  let mut sum = 0L
  for req in tlog {
    if req.tag.has_prefix("file:") || req.tag.has_prefix("lfh:") {
      assert_true(req.range.length() <= tlim)
      sum += req.range.length()
    }
  }
  assert_true(sum <= tlim * 4L)
}

///|
test "remote replay accepts plain WARC CDXJ length excluding trailing CRLFCRLF" {
  let u = "http://example.org/plain"
  let h = b"HTTP/1.1 200 OK\r\nContent-Type: text/html\r\n\r\n<html><body>Plain WARC replay</body></html>"
  let r = rp("2026-12-04T01:00:00Z", u, h)
  let wire = @codec.encode_all([r])
  let r0 = @codec.parse_all(wire).unwrap()[0]
  let surt = "org,example)/plain"
  let (ts, fl) = ("20261204010000", "plain.warc")
  let wt : String? = None
  let cdx = cx(
    surt,
    ts,
    u,
    Some(r0.header.payload_digest().unwrap()),
    (r0.record_length - 4L).to_int(),
    fl~,
    wt~,
  )
  let pages = "{\"format\":\"json-pages-1.0\",\"id\":\"pages\",\"title\":\"All Pages\"}\n{\"url\":\"http://example.org/plain\",\"ts\":\"2026-12-04T01:00:00Z\"}\n"
  let (idx, x, _) = sm(
    pk("archive/plain.warc", wire, cdx, pages_text=pages),
    u,
    ts,
  )
  assert_eq((idx.cdxj_entries.length(), x.http_status), (1, Some(200)))
  assert_true(x.body_text.contains("Plain WARC replay"))
}

///|
test "remote replay accepts known raw-chunked WARC-Payload-Digest producer quirk" {
  let (u, rb) = ("http://example.org/chunked", b"5\r\nhello\r\n0\r\n\r\n")
  let payload = b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nTransfer-Encoding: chunked\r\n\r\n" +
    rb
  let fs : Array[(String, String)] = [
    ("WARC-Type", "response"),
    ("WARC-Record-ID", "<urn:uuid:remote-raw-chunked-1>"),
    ("WARC-Date", "2026-12-04T02:00:00Z"),
    ("WARC-Target-URI", u),
    ("Content-Type", "application/http; msgtype=response"),
    ("Content-Length", payload.length().to_string()),
    ("WARC-Block-Digest", d1(payload[:])),
    ("WARC-Payload-Digest", d1(rb[:])),
  ]
  let rec = @codec.make_record(@header.Warc1_1, fs, payload)
  let wire = @codec.encode_all([rec], auto_digest=false)
  let cdx = cx(
    "org,example)/chunked",
    "20261204020000",
    u,
    Some(d1(rb[:])),
    (@codec.parse_all(wire).unwrap()[0].record_length - 4L).to_int(),
    fl="chunked.warc",
    mime="text/plain",
    wt=None,
  )
  let pages = "{\"format\":\"json-pages-1.0\",\"id\":\"pages\",\"title\":\"All Pages\"}\n{\"url\":\"http://example.org/chunked\",\"ts\":\"2026-12-04T02:00:00Z\"}\n"
  let (idx, x, _) = sm(
    pk("archive/chunked.warc", wire, cdx, pages_text=pages),
    u,
    "20261204020000",
  )
  assert_eq((idx.cdxj_entries.length(), x.http_status), (1, Some(200)))
  assert_eq(x.body_text, "hello")
}

///|
test "remote replay accepts stale HTTP Content-Length when WARC payload digest matches raw body" {
  let u = "http://example.org/stale-cl"
  let fb = b"<html><body>ArchiveWeb.page stale content-length body</body></html>"
  let payload = b"HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: 5\r\n\r\n" +
    fb
  let fs : Array[(String, String)] = [
    ("WARC-Type", "response"),
    ("WARC-Record-ID", "<urn:uuid:remote-stale-cl-1>"),
    ("WARC-Date", "2026-12-04T03:00:00Z"),
    ("WARC-Target-URI", u),
    ("Content-Type", "application/http; msgtype=response"),
    ("Content-Length", payload.length().to_string()),
    ("WARC-Block-Digest", d1(payload[:])),
    ("WARC-Payload-Digest", d1(fb[:])),
  ]
  let rec = @codec.make_record(@header.Warc1_1, fs, payload)
  let wire = @codec.encode_all([rec], auto_digest=false)
  let cdx = cx(
    "org,example)/stale-cl",
    "20261204030000",
    u,
    Some(d1(fb[:])),
    (@codec.parse_all(wire).unwrap()[0].record_length - 4L).to_int(),
    fl="stale-cl.warc",
    wt=None,
  )
  let pages = "{\"format\":\"json-pages-1.0\",\"id\":\"pages\",\"title\":\"All Pages\"}\n{\"url\":\"http://example.org/stale-cl\",\"ts\":\"2026-12-04T03:00:00Z\"}\n"
  let (idx, x, _) = sm(
    pk("archive/stale-cl.warc", wire, cdx, pages_text=pages),
    u,
    "20261204030000",
  )
  assert_eq((idx.cdxj_entries.length(), x.http_status), (1, Some(200)))
  assert_eq(
    x.body_text,
    "<html><body>ArchiveWeb.page stale content-length body</body></html>",
  )
}
