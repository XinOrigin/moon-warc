///|
fn fq(
  d : String,
  u : String,
  b : Bytes,
  ce~ : String = "",
  ct~ : String = "text/html",
) -> @codec.WarcRecord {
  let mut h = "HTTP/1.1 200 OK\r\nContent-Type: " + ct + "; charset=utf-8\r\n"
  let _ = if !ce.is_empty() { h = h + "Content-Encoding: " + ce + "\r\n" }
  h = h + "\r\n"
  @codec.build_response(
    record_id="<urn:uuid:rf>",
    date=d,
    target_uri=u,
    @utf8.encode(h) + b,
  )
}

///|
fn fz(uncomp : Int64, comp : Int64, total_len : Int32) -> Bytes {
  let b = @buffer.Buffer()
  u16(b, 0x0001)
  u16(b, total_len - 4)
  b.write_int64_le(uncomp)
  b.write_int64_le(comp)
  for _ in 0..<(total_len - 20) {
    b.write_byte(b'\x00')
  }
  b.to_bytes()
}

///|
test "remote fuzz: 17-digit timestamp, SURT/URL fallback, and gzip-in-.warc real-pattern regressions" {
  let body = b"<html><head><title>Real Pattern</title></head><body>REAL_PATTERN_MARKER</body></html>"
  let url = "https://fonts.googleapis.com/css2?family=Source+Sans+Pro:wght@700;900&display=swap"
  let surt = "com,googleapis,fonts)/css2?display=swap&family=source+sans+pro%3Awght%40700%3B900"
  let (d, ts) = ("2022-09-16T19:15:07Z", "20220916191507333")
  let mime = "text/css"
  let rec = fq(d, url, body, ct=mime)
  let gz = @codec.encode_record_gz(rec, level=6)
  let dg = "sha-256:" + @digest.hex_encode(@digest.sha256(body))
  let fl = "data.warc"
  let cdx = cx(surt, ts, url, Some(dg), gz.length(), fl~, mime~)
  let wacz = pk("archive/data.warc", gz, cdx)
  for qts in [ts, "20220916191507", d] {
    let (idx, x, reqs) = sm(wacz[:], url, qts)
    assert_eq((idx.cdxj_entries.length(), x.cdxj_entry.timestamp), (1, ts))
    assert_eq(x.archive_path, "archive/data.warc")
    assert_eq(x.range.length(), gz.length().to_int64())
    assert_eq((x.http_status, x.mime), (Some(200), Some(mime)))
    assert_true(x.body_text.contains("REAL_PATTERN_MARKER"))
    assert_true(ht(reqs, "lfh:archive/data.warc"))
    assert_true(ht(reqs, "replay"))
  }
  let lower = "https://fonts.googleapis.com/css2?family=source+sans+pro:wght@700;900&display=swap"
  let (_, lx, _) = sm(wacz[:], lower, ts)
  assert_true(lx.body_text.contains("REAL_PATTERN_MARKER"))
  let s = WS::new(wacz.length().to_int64()).unwrap()
  ignore(wdr(s, wacz).unwrap())
  assert_eq(s.lookup_prefix("https://fonts.googleapis.com/css2?").length(), 1)
  assert_eq(s.lookup_prefix("com,googleapis,fonts)").length(), 1)
  assert_eq(s.lookup_prefix("").length(), 1)
  assert_true(s.lookup_closest(url, ts) is Some(_))
  assert_true(s.lookup_closest(lower, d) is Some(_))
  let wurl = "https://www.google-analytics.com/analytics.js"
  let (wb, wd) = (b"window.ga = function() {};", "2022-10-02T03:46:07Z")
  let wts = "20221002034607816"
  let wsurt = "com,google-analytics)/analytics.js"
  let wmime = "text/javascript"
  let wgz = @codec.encode_record_gz(fq(wd, wurl, wb, ct=wmime), level=6)
  let wdg = "sha-256:" + @digest.hex_encode(@digest.sha256(wb))
  let wcdx = cx(wsurt, wts, wurl, Some(wdg), wgz.length(), fl~, mime=wmime)
  let (_, wx, _) = sm(pk("archive/data.warc", wgz, wcdx)[:], wurl, wts)
  assert_true(wx.body_text.contains("window.ga"))
  let qurl = "https://example.org/a/b?x=%7E&y=2"
  let qwurl = "https://example.org/a/b?y=2&x=~"
  let qb = b"<html><body>QUERY_EQUIV_MARKER</body></html>"
  let (qd, qts) = ("2023-05-11T15:35:13Z", "20230511153513629")
  let qsurt = "org,example)/a/b?x=~&y=2"
  let qgz = @codec.encode_record_gz(fq(qd, qwurl, qb), level=6)
  let qdg = "sha-256:" + @digest.hex_encode(@digest.sha256(qb))
  let qcdx = cx(qsurt, qts, qurl, Some(qdg), qgz.length(), fl~)
  let (_, qx, _) = sm(pk("archive/data.warc", qgz, qcdx)[:], qwurl, qts)
  assert_true(qx.body_text.contains("QUERY_EQUIV_MARKER"))
  let plain = @codec.encode_record(rec)
  let pcdx = cx(surt, ts, url, Some(dg), plain.length(), fl~, mime~)
  let (_, px, _) = sm(pk("archive/data.warc", plain, pcdx)[:], url, ts)
  assert_true(px.body_text.contains("REAL_PATTERN_MARKER"))
  let fl2 = "data.warc.gz"
  let gzcdx = cx(surt, ts, url, Some(dg), gz.length(), fl=fl2, mime~)
  let (_, gx, _) = sm(pk("archive/data.warc.gz", gz, gzcdx)[:], url, ts)
  assert_true(gx.body_text.contains("REAL_PATTERN_MARKER"))
  let p2cdx = cx(surt, ts, url, Some(dg), plain.length(), fl=fl2, mime~)
  sme(pk("archive/data.warc.gz", plain, p2cdx), url, ts, "RFC 1952 gzip magic")
  let ih = b"<html><head><title>Double Gzip</title></head><body>DOUBLE_GZIP_MARKER</body></html>"
  let hgb = @gzip.compress(ih, level=6)
  let (du, dd) = ("https://example.org/double-gzip", "2023-05-11T15:35:14Z")
  let dts = "20230511153514000"
  let dsurt = "org,example)/double-gzip"
  let dgz = @codec.encode_record_gz(fq(dd, du, hgb, ce="gzip"), level=6)
  let ddg = "sha-256:" + @digest.hex_encode(@digest.sha256(hgb))
  let dcdx = cx(dsurt, dts, du, Some(ddg), dgz.length(), fl~)
  let (_, dx, _) = sm(pk("archive/data.warc", dgz, dcdx)[:], du, dts)
  assert_eq(dx.body_bytes, ih)
  assert_true(dx.body_text.contains("DOUBLE_GZIP_MARKER"))
}

///|
test "remote fuzz: session limits matrix, state-machine errors, and random manifest ordering" {
  let body = b"<html><body>LIMITS_MATRIX_MARKER</body></html>"
  let (url, d) = ("https://limits.example.org/page", "2026-12-10T01:00:00Z")
  let ts = "20261210010000"
  let surt = "org,example,limits)/page"
  let rec = fq(d, url, body)
  let gz = @codec.encode_record_gz(rec, level=6)
  let dg = "sha-256:" + @digest.hex_encode(@digest.sha256(body))
  let cdx = cx(surt, ts, url, Some(dg), gz.length(), fl="data.warc")
  let wacz = pk("archive/data.warc", gz, cdx)
  let total = wacz.length().to_int64()
  let plan = @zip.parse_remote_eocd(total, 0L, wacz[:]).unwrap()
  let (cd_size, base) = (plan.cd_size, WR::default())
  qerr(WS::new(21L))
  qerr(WS::new(0L))
  qerr(WS::new(total, tail_bytes=21L))
  let neg : Array[WR] = [
    { ..base, max_cd_bytes: -1L, },
    { ..base, max_manifest_bytes: -1L, },
    { ..base, max_manifest_requests: -1, },
    { ..base, max_total_index_bytes: -1, },
    { ..base, max_replay_compressed_bytes: -1L, },
    { ..base, max_replay_uncompressed_bytes: -1, },
    { ..base, max_http_gzip_bytes: -1, },
  ]
  for lim in neg {
    assert_true(
      WS::new(total, limits=lim)
      is Err(
        @pipeline.WaczError("RemoteSessionLimits fields must be non-negative"),
      ),
    )
  }
  let s = WS::new(total).unwrap()
  let tr = match s.next_step() {
    @pipeline.NeedRanges(rs) => {
      assert_eq((rs.length(), rs[0].tag), (1, "tail"))
      rs[0]
    }
    _ => fail("expected initial tail NeedRanges")
  }
  qerr(s.supply_range("wrong", 0L, wacz[:]))
  let tsl = sl(wacz, tr.range)
  qerr(s.supply_range("tail", tr.range.start + 1L, tsl))
  assert_true(s.next_step() is @pipeline.Failed(@pipeline.WaczError(_)))
  qerr(s.supply_range("tail", tr.range.start, tsl))
  let l1 : WR = { ..base, max_cd_bytes: cd_size - 1L, }
  wle(wacz, l1, ["max_cd_bytes"])
  assert_true(ld(wacz, { ..base, max_cd_bytes: cd_size, }) is Ok(_))
  wle(wacz, { ..base, max_manifest_bytes: 0L, }, ["max_manifest_bytes"])
  for rl0 in [0, 1, 2, 3, 4] {
    wle(wacz, { ..base, max_manifest_requests: rl0, }, ["max_manifest_requests"])
  }
  assert_true(ld(wacz, { ..base, max_manifest_requests: 5, }) is Ok(_))
  for il in [0, 1] {
    let li : WR = { ..base, max_total_index_bytes: il, }
    wle(wacz, li, ["max_total_index_bytes", "total_manifest_bytes"])
  }
  let huge : WR = {
    max_cd_bytes: 9223372036854775807L,
    max_manifest_bytes: 9223372036854775807L,
    max_manifest_requests: 2147483647,
    max_total_index_bytes: 2147483647,
    max_replay_compressed_bytes: 9223372036854775807L,
    max_replay_uncompressed_bytes: 2147483647,
    max_http_gzip_bytes: 2147483647,
  }
  let (_, hx, _) = sm(wacz[:], url, ts, limits=huge)
  assert_true(hx.body_text.contains("LIMITS_MATRIX_MARKER"))
  let session = WS::new(total).unwrap()
  ignore(wdr(session, wacz).unwrap())
  let rreq = session.request_replay(url, ts).unwrap()
  let sc : WR = {
    ..base,
    max_replay_compressed_bytes: rreq.range.length() - 1L,
  }
  let s_comp = WS::new(total, limits=sc).unwrap()
  ignore(wdr(s_comp, wacz).unwrap())
  er(s_comp.request_replay(url, ts), "max_replay_compressed_bytes")
  let su : WR = { ..base, max_replay_uncompressed_bytes: 0, }
  let s_uncomp = WS::new(total, limits=su).unwrap()
  ignore(wdr(s_uncomp, wacz).unwrap())
  ignore(s_uncomp.request_replay(url, ts).unwrap())
  qerr(s_uncomp.supply_replay_range(sl(wacz, rreq.range)))
  let gzb = @gzip.compress(body, level=6)
  let (gu, gd) = ("https://limits.example.org/http-gz", "2026-12-10T01:00:01Z")
  let gts = "20261210010001"
  let gsurt = "org,example,limits)/http-gz"
  let gzw = @codec.encode_record_gz(fq(gd, gu, gzb, ce="gzip"), level=6)
  let gzdg = "sha-256:" + @digest.hex_encode(@digest.sha256(gzb))
  let gzcdx = cx(gsurt, gts, gu, Some(gzdg), gzw.length(), fl="data.warc")
  let gzwacz = pk("archive/data.warc", gzw, gzcdx)
  let tiny : WR = { ..base, max_http_gzip_bytes: 0, }
  sme(gzwacz[:], gu, gts, "Content-Encoding: gzip", limits=tiny)
  let so = WS::new(total).unwrap()
  let mut mreqs : Array[@pipeline.RemoteRangeRequest] = []
  while mreqs.is_empty() {
    match so.next_step() {
      @pipeline.NeedRanges(rs) =>
        if rs.length() == 1 && rs[0].tag == "tail" {
          ignore(
            so
            .supply_range("tail", rs[0].range.start, sl(wacz, rs[0].range))
            .unwrap(),
          )
        } else {
          mreqs = rs
        }
      _ => fail("expected manifest NeedRanges")
    }
  }
  assert_true(mreqs.length() >= 4)
  let first = mreqs[0]
  let fsl = sl(wacz, first.range)
  ignore(so.supply_range(first.tag, first.range.start, fsl).unwrap())
  let dup = so.supply_range(first.tag, first.range.start, fsl)
  er(dup, "duplicate range supplied for tag")
  for i in 1..<mreqs.length() {
    let r = mreqs[mreqs.length() - i]
    ignore(so.supply_range(r.tag, r.range.start, sl(wacz, r.range)).unwrap())
  }
  assert_true(so.next_step() is @pipeline.IndexReady(_))
  qerr(so.supply_range("tail", 0L, b""[:]))
  let r1 = so.request_replay(url, ts).unwrap()
  qerr(so.request_replay(url, ts))
  so.cancel_pending_replay()
  qerr(so.supply_replay_range(b""[:]))
  let r2 = so.request_replay(url, ts).unwrap()
  assert_eq(r2.range, r1.range)
  assert_true(so.supply_replay_range(sl(wacz, r2.range)) is Ok(_))
}

///|
test "remote fuzz: ZIP64 LFH retry sizes, single-member enforcement, and sha999 fail-closed matrix" {
  let body = b"<html><body>ZIP64_RETRY_MARKER</body></html>"
  let (url, d) = ("https://z64.example.org/page", "2026-12-10T02:00:00Z")
  let ts = "20261210020000"
  let surt = "org,example,z64)/page"
  let rec = fq(d, url, body)
  let gz = @codec.encode_record_gz(rec, level=6)
  let dg = "sha-256:" + @digest.hex_encode(@digest.sha256(body))
  let cdx = @utf8.encode(cx(surt, ts, url, Some(dg), gz.length()))
  let pages = @utf8.encode(
    "{\"format\":\"json-pages-1.0\",\"id\":\"pages\",\"title\":\"All Pages\"}\n",
  )
  let dp = @utf8.encode(
    dj([
      wrj("data.warc.gz", "archive/data.warc.gz", gz),
      wrj("index.cdx", "indexes/index.cdx", cdx),
      wrj("pages.jsonl", "pages/pages.jsonl", pages),
    ]),
  )
  let dd0 = @utf8.encode(
    "{\"path\":\"datapackage.json\",\"hash\":\"\{sha(dp[:])}\"}",
  )
  for el in [20, 21, 64, 255, 256, 257, 512, 1024, 4096] {
    let extra = fz(gz.length().to_int64(), gz.length().to_int64(), el)
    let wacz = z64(gz, cdx, pages, dp, dd0, extra)
    let (_, x, log) = sm(wacz[:], url, ts)
    assert_true(x.body_text.contains("ZIP64_RETRY_MARKER"))
    let n = ct(log, "lfh:archive/data.warc.gz")
    assert_true(n >= 1 && n <= 2)
    if el > 20 {
      assert_eq(n, 2)
    }
  }
  let bad : Array[(String, Bytes)] = [
    ("missing-0x0001", Bytes::make(20, b'\x00')),
    (
      "short-0x0001",
      Bytes::from_array([
        b'\x01', b'\x00', b'\x0c', b'\x00', b'\x00', b'\x00', b'\x00', b'\x00', b'\x00',
        b'\x00', b'\x00', b'\x00', b'\x00', b'\x00', b'\x00', b'\x00',
      ]),
    ),
    (
      "mismatched-uncomp",
      fz(gz.length().to_int64() + 1L, gz.length().to_int64(), 20),
    ),
    (
      "mismatched-comp",
      fz(gz.length().to_int64(), gz.length().to_int64() + 1L, 20),
    ),
  ]
  for c in bad {
    let (_, extra) = c
    sme(z64(gz, cdx, pages, dp, dd0, extra), url, ts, "")
  }
  let rec2 = fq(
    "2026-12-10T02:00:01Z", "https://z64.example.org/second", b"<html><body>SECOND</body></html>",
  )
  let two_plain = @codec.encode_record(rec) + @codec.encode_record(rec2)
  let two_one = @gzip.compress(two_plain, level=6)
  let two_mem = @codec.encode_record_gz(rec, level=6) +
    @codec.encode_record_gz(rec2, level=6)
  let trailing = gz + b"TRAILING"
  let cases : Array[(String, Bytes, String)] = [
    ("two-in-one-gz", two_one, "exactly 1 WARC record"),
    ("two-gz-members", two_mem, "trailing bytes or multiple gzip members"),
    ("plain-two-records", two_plain, "exactly 1 WARC record"),
    ("trailing-garbage-gz", trailing, "trailing bytes or multiple gzip members"),
  ]
  for c in cases {
    let (_, ab, msg) = c
    let cdx0 = cx(surt, ts, url, Some(dg), ab.length(), fl="data.warc")
    sme(pk("archive/data.warc", ab, cdx0), url, ts, msg)
  }
  let bad_digests = [
    "sha999:AAAA", "sha3-256:AAAA", "sha256:short", "", "sha256:0000",
  ]
  for bd in bad_digests {
    let cdx0 = cx(surt, ts, url, Some(bd), gz.length())
    sme(pk("archive/data.warc.gz", gz, cdx0), url, ts, "")
  }
  let bb = b"HTTP/1.1 200 OK\r\nContent-Type: text/html\r\n\r\n<html><body>ZIP64_RETRY_MARKER</body></html>"
  let bad_recs : Array[@codec.WarcRecord] = [
    wrc(d, url, bb, pd=Some("sha999:AAAA")),
    wrc(d, url, bb, bd=Some("sha999:AAAA")),
  ]
  for br in bad_recs {
    let bgz = @codec.encode_record_gz(br, auto_digest=false)
    let cdx0 = cx(surt, ts, url, Some(dg), bgz.length())
    sme(pk("archive/data.warc.gz", bgz, cdx0), url, ts, "")
  }
}

///|
test "remote fuzz: cumulative manifest/index limits with auxiliary files and index files" {
  let body = b"<html><body>CUMULATIVE_MARKER</body></html>"
  let (url, d) = ("https://cum.example.org/page", "2026-12-10T03:00:00Z")
  let ts = "20261210030000"
  let surt = "org,example,cum)/page"
  let gz = @codec.encode_record_gz(fq(d, url, body), level=6)
  let dg = "sha-256:" + @digest.hex_encode(@digest.sha256(body))
  let cdx = cx(surt, ts, url, Some(dg), gz.length(), fl="data.warc")
  let ees : Array[(String, Bytes)] = []
  let ers : Array[String] = []
  for i in 0..<12 {
    let nm = "extra/f" + i.to_string() + ".txt"
    let data = Bytes::make(1000, b'x')
    ees.push((nm, data))
    ers.push(wrj("f" + i.to_string(), nm, data))
  }
  let wacz = pk(
    "archive/data.warc",
    gz,
    cdx,
    extra_entries=ees,
    extra_resources=ers,
  )
  let base = WR::default()
  let l1 : WR = { ..base, max_manifest_bytes: 2500L, }
  wle(wacz, l1, ["total_manifest_bytes"])
  let l2 : WR = { ..base, max_manifest_requests: 8, }
  wle(wacz, l2, ["max_manifest_requests"])
  let (i1, i2) = (StringBuilder(), StringBuilder())
  for i in 0..<4 {
    let n = i.to_string()
    let u1 = "https://cum.example.org/idx1-" + n
    let u2 = "https://cum.example.org/idx2-" + n
    let s1 = "org,example,cum)/idx1-" + n
    let s2 = "org,example,cum)/idx2-" + n
    let (t1, t2) = ("2026121003000" + n, "2026121003001" + n)
    i1.write_string(cx(s1, t1, u1, Some(dg), gz.length(), fl="data.warc"))
    i2.write_string(cx(s2, t2, u2, Some(dg), gz.length(), fl="data.warc"))
  }
  let (b1, b2) = (@utf8.encode(i1.to_string()), @utf8.encode(i2.to_string()))
  let ies : Array[(String, Bytes)] = [
    ("indexes/extra1.cdx", b1),
    ("indexes/extra2.cdx", b2),
  ]
  let irs : Array[String] = [
    wrj("extra1.cdx", "indexes/extra1.cdx", b1),
    wrj("extra2.cdx", "indexes/extra2.cdx", b2),
  ]
  let iw = pk(
    "archive/data.warc",
    gz,
    cdx,
    extra_entries=ies,
    extra_resources=irs,
  )
  let l3 : WR = { ..base, max_total_index_bytes: 1000, }
  wle(iw, l3, [
    "max_total_index_bytes", "cumulative uncompressed WACZ index bytes",
  ])
  let l4 : WR = {
    ..base,
    max_total_index_bytes: b1.length() + b2.length() + cdx.length(),
  }
  assert_true(ld(iw, l4) is Ok(_))
}

///|
test "remote fuzz: closest capture selection across dates and 17-digit timestamps" {
  let url = "https://closest.example.org/page"
  let surt = "org,example,closest)/page"
  let caps : Array[(String, String, String)] = [
    ("20200101000000000", "2020-01-01T00:00:00Z", "CAP_2020"),
    ("20210615123045000", "2021-06-15T12:30:45Z", "CAP_2021"),
    ("20220916191507000", "2022-09-16T19:15:07Z", "CAP_2022"),
    ("20231231235959000", "2023-12-31T23:59:59Z", "CAP_2023"),
  ]
  let (ab, cdx) = (@buffer.Buffer(), StringBuilder())
  let mut off = 0
  for c in caps {
    let (ts, date, marker) = c
    let body = @utf8.encode("<html><body>" + marker + "</body></html>")
    let gz = @codec.encode_record_gz(fq(date, url, body), level=6)
    let dg = "sha-256:" + @digest.hex_encode(@digest.sha256(body))
    cdx.write_string(cx(surt, ts, url, Some(dg), gz.length(), off~))
    ab.write_bytesview(gz[:])
    off = off + gz.length()
  }
  let wacz = pk("archive/data.warc.gz", ab.to_bytes(), cdx.to_string())
  let queries : Array[(String, String)] = [
    ("20200101000000000", "20200101000000000"),
    ("20210615123045", "20210615123045000"),
    ("2022-09-16T19:15:07Z", "20220916191507000"),
    ("2023-12-31T23:59:59Z", "20231231235959000"),
    ("2021-01-01T00:00:00Z", "20210615123045000"),
    ("2022-01-01T00:00:00Z", "20210615123045000"),
    ("2024-01-01T00:00:00Z", "20231231235959000"),
  ]
  for q in queries {
    let (qts, ets) = q
    let (_, x, _) = sm(wacz[:], url, qts)
    assert_eq(x.cdxj_entry.timestamp, ets)
    assert_true(x.body_text.contains("CAP_"))
  }
}
