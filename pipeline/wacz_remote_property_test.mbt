///|
fn qn(s : UInt64) -> UInt64 {
  s * 6364136223846793005UL + 1442695040888963407UL
}

///|
fn qp(st : Array[UInt64], n : Int32) -> Int32 {
  if n <= 0 {
    0
  } else {
    st[0] = qn(st[0])
    ((st[0] >> 33) & 0x7fffffffUL).to_int() % n
  }
}

///|
fn qh(url : String) -> String {
  match url.split_once("://") {
    Some((sc, rest)) =>
      match rest.split_once("/") {
        Some((h, p)) =>
          sc.to_owned() + "://" + h.to_owned().to_upper() + "/" + p.to_owned()
        None => sc.to_owned() + "://" + rest.to_owned().to_upper()
      }
    None => url
  }
}

///|
fn qe(raw : String) -> Int64? {
  match raw.trim().to_owned() {
    "2025-01-01T00:00:00Z" => Some(1735689600L)
    "2026-01-01T00:00:00Z" | "20260101000000" | "20260101000000000" =>
      Some(1767225600L)
    "2026-01-01T00:00:01Z" | "20260101000001000" => Some(1767225601L)
    "20260101000002000" => Some(1767225602L)
    "20260102000000000" => Some(1767312000L)
    "2026-06-01T00:00:00Z" => Some(1780272000L)
    "2027-06-01T00:00:00Z" => Some(1811808000L)
    "2028-01-01T00:00:00Z" => Some(1830297600L)
    "20260102123456000" => Some(1767357296L)
    "20260228235959000" => Some(1772323199L)
    "20260301000000000" => Some(1772323200L)
    "20261231235959000" => Some(1798761599L)
    "20270101000000000" => Some(1798761600L)
    _ => None
  }
}

///|
struct QC {
  url : String
  surt : String
  ts : String
  body : Bytes
  status : Int32?
  mime : String
  wtype : String
  file : String
  off : Int64
  len : Int64
  digest : String
}

///|
fn qr(
  id : String,
  d : String,
  u : String,
  st : Int32,
  mime : String,
  b : Bytes,
  ce~ : String = "",
  loc~ : String = "",
) -> @codec.WarcRecord {
  let reason = match st {
    200 => "OK"
    204 => "No Content"
    302 => "Found"
    404 => "Not Found"
    _ => "Status"
  }
  let mut h = "HTTP/1.1 " + st.to_string() + " " + reason + "\r\n"
  h = h + "Content-Type: " + mime + "\r\n"
  let _ = if !ce.is_empty() { h = h + "Content-Encoding: " + ce + "\r\n" }
  let _ = if !loc.is_empty() { h = h + "Location: " + loc + "\r\n" }
  h = h + "Content-Length: " + b.length().to_string() + "\r\n\r\n"
  @codec.build_response(record_id=id, date=d, target_uri=u, @utf8.encode(h) + b)
}

///|
fn qc(c : QC) -> String {
  let sb = StringBuilder()
  sb.write_string(c.surt + " " + c.ts + " {\"url\":\"" + c.url + "\"")
  sb.write_string(",\"mime\":\"" + c.mime + "\"")
  let _ = c.status.map(st => sb.write_string(",\"status\":" + st.to_string()))
  sb.write_string(",\"digest\":\"" + c.digest + "\"")
  sb.write_string(",\"length\":" + c.len.to_string())
  sb.write_string(",\"offset\":" + c.off.to_string())
  sb.write_string(",\"filename\":\"" + c.file + "\"")
  sb.write_string(",\"warc-type\":\"" + c.wtype + "\"}\n")
  sb.to_string()
}

///|
fn qo(a : QC, b : QC) -> Int32 {
  let c = a.surt.lexical_compare(b.surt)
  guard c == 0 else { return c }
  let c = a.ts.lexical_compare(b.ts)
  guard c == 0 else { return c }
  let c = a.off.compare(b.off)
  guard c == 0 else { return c }
  let c = a.wtype.lexical_compare(b.wtype)
  guard c == 0 else { return c }
  let c = a.url.lexical_compare(b.url)
  guard c == 0 else { return c }
  a.digest.lexical_compare(b.digest)
}

///|
fn qk(caps : Array[QC], qurl : String, qts : String) -> QC? {
  let qs = @surt.to_surt(qurl).to_option()
  let mut ms = qs.map(x => caps.filter(c => c.surt == x)).unwrap_or([])
  let _ = if ms.is_empty() { ms = caps.filter(c => c.url == qurl) }
  if ms.is_empty() {
    ms = caps.filter(c => @surt.uris_equivalent(c.url, qurl))
  }
  if ms.is_empty() {
    ms = caps.filter(c => c.url.to_lower() == qurl.to_lower())
  }
  guard !ms.is_empty() else { return None }
  ms.sort_by(qo)
  guard qe(qts) is Some(tgt) else { return Some(ms[0]) }
  let mx = 9223372036854775807L
  let mut best = ms[0]
  let mut bd = qe(best.ts).map(v => (v - tgt).abs()).unwrap_or(mx)
  for i in 1..<ms.length() {
    let c = ms[i]
    let d = qe(c.ts).map(v => (v - tgt).abs()).unwrap_or(mx)
    if d < bd {
      best = c
      bd = d
    }
  }
  Some(best)
}

///|
fn qb(st : Array[UInt64]) -> (Bytes, Array[QC]) {
  let (uc, gz) = (qp(st, 4) + 1, qp(st, 2) == 0)
  let ap = if gz { "archive/data.warc.gz" } else { "archive/data.warc" }
  let file = if gz { "data.warc.gz" } else { "data.warc" }
  let pool = "2026-01-01T00:00:00Z|20260101000000000,2026-01-01T00:00:01Z|20260101000001000,2026-01-01T00:00:02Z|20260101000002000,2026-01-02T12:34:56Z|20260102123456000,2026-02-28T23:59:59Z|20260228235959000,2026-03-01T00:00:00Z|20260301000000000,2026-12-31T23:59:59Z|20261231235959000,2027-01-01T00:00:00Z|20270101000000000"
    .split(",")
    .to_array()
  let pn = pool.length()
  let caps : Array[QC] = []
  let (ab, cdx) = (@buffer.Buffer(), StringBuilder())
  let mut off = 0L
  for u in 0..<uc {
    let base = "https://site" + u.to_string() + ".example.org"
    let url = base + "/page"
    let (surt, cc) = (@surt.to_surt(url).unwrap(), qp(st, 4) + 1)
    let used : Array[Int32] = []
    for c in 0..<cc {
      let mut ti = qp(st, pn)
      while used.contains(ti) {
        ti = (ti + 1) % pn
      }
      used.push(ti)
      let (d0, t0) = pool[ti].split_once("|").unwrap()
      let (date, ts) = (d0.to_owned(), t0.to_owned())
      let kind = qp(st, 7)
      let marker = "CAP_" + u.to_string() + "_" + c.to_string() + "_MARKER"
      let mb = @utf8.encode(marker)
      let mimes = "text/html,text/plain,text/plain,text/html,application/octet-stream,text/html,text/plain"
        .split(",")
        .to_array()
      let wtypes = "response,response,response,response,resource,response,response"
        .split(",")
        .to_array()
      let sts = [200, 200, 404, 302, 0, 200, 204]
      let (mime, wtype) = (mimes[kind].to_owned(), wtypes[kind].to_owned())
      let ce = ",,,,,gzip,".split(",").to_array()[kind].to_owned()
      let status : Int32? = if kind == 4 { None } else { Some(sts[kind]) }
      let loc = if kind == 3 { base + "/next" } else { "" }
      let mut stored = if kind == 5 { @gzip.compress(mb, level=6) } else { mb }
      let _ = if kind == 6 { stored = b"" }
      let (expected, is_res) = (if kind == 6 { b"" } else { mb }, kind == 4)
      let id = "<urn:uuid:prop-" + u.to_string() + "-" + c.to_string() + ">"
      let rec = if is_res {
        @codec.build_resource(
          record_id=id,
          date~,
          target_uri=url,
          content_type=mime,
          stored,
        )
      } else {
        qr(id, date, url, status.unwrap(), mime, stored, ce~, loc~)
      }
      let wire = if gz {
        @codec.encode_record_gz(rec)
      } else {
        @codec.encode_record(rec)
      }
      let digest = "sha-256:" + @digest.hex_encode(@digest.sha256(stored))
      let cap : QC = {
        url,
        surt,
        ts,
        body: expected,
        status,
        mime,
        wtype,
        file,
        off,
        len: wire.length().to_int64(),
        digest,
      }
      caps.push(cap)
      cdx.write_string(qc(cap))
      ab.write_bytesview(wire[:])
      off = off + wire.length().to_int64()
    }
  }
  (pk(ap, ab.to_bytes(), cdx.to_string()), caps)
}

///|
fn qf(es : Array[@cdxj.CdxjEntry], cap : QC) -> @cdxj.CdxjEntry raise {
  let i = es.search_by(e => {
    e.surt == cap.surt &&
    e.timestamp == cap.ts &&
    e.offset == cap.off &&
    e.length == cap.len &&
    e.filename == cap.file
  })
  guard i is Some(i) else {
    fail("missing CDXJ entry for capture \{cap.url} \{cap.ts}")
  }
  es[i]
}

///|
test "remote property: random multi-capture WACZ closest/prefix/replay parity" {
  let st : Array[UInt64] = [0x0badf00dcafebabeUL]
  for ci in 0..<6 {
    let (wacz, caps) = qb(st)
    let total = wacz.length().to_int64()
    let tb = if ci % 2 == 0 { 64L } else { 65664L }
    let s = WS::new(total, tail_bytes=tb).unwrap()
    let idx = wdr(s, wacz).unwrap()
    assert_eq((idx.entry_count, idx.cdxj_entries.length()), (5, caps.length()))
    assert_eq((idx.archive_paths.length(), idx.index_paths.length()), (1, 1))
    let init = s.stats()
    assert_true(init.request_count >= init.round_trips)
    assert_true(init.fetched_bytes >= 0L)
    let bp0 = init.bandwidth_saved_pct
    assert_true(bp0 >= 0.0 && bp0 <= 100.0)
    let prefixes = [
        "", "org,example", "org,example,site0", "https://unknown.example/",
      ] +
      caps.map(c => c.surt) +
      caps.map(c => c.url)
    for prefix in prefixes {
      let (got, clean) = (s.lookup_prefix(prefix), prefix.trim().to_owned())
      let exp = if clean.is_empty() {
        idx.cdxj_entries
      } else {
        let lower = clean.to_lower()
        if ["http://", "https://", "ftp://"].any(p => lower.has_prefix(p)) {
          let hits = @surt.to_surt(clean)
            .map(p => idx.cdxj_entries.filter(e => e.surt.has_prefix(p)))
            .unwrap_or([])
          if !hits.is_empty() {
            hits
          } else {
            idx.cdxj_entries.filter(e => e.url.to_lower().has_prefix(lower))
          }
        } else {
          idx.cdxj_entries.filter(e => e.surt.has_prefix(clean))
        }
      }
      assert_eq(got, exp)
    }
    let qts_pool : Array[String] = [
      "2025-01-01T00:00:00Z", "2026-01-01T00:00:00Z", "20260101000000", "2026-01-01T00:00:01Z",
      "20260102000000000", "2026-06-01T00:00:00Z", "2027-06-01T00:00:00Z", "2028-01-01T00:00:00Z",
      "not-a-date",
    ]
    let mut rc = 0
    let mut rb = 0L
    for cap in caps {
      for qurl in [cap.url, qh(cap.url)] {
        for qts in qts_pool {
          let exp = qk(caps, qurl, qts).unwrap()
          let got = s.lookup_closest(qurl, qts).unwrap()
          assert_eq((got.surt, got.timestamp), (exp.surt, exp.ts))
          assert_eq((got.url, got.offset), (exp.url, exp.off))
          assert_eq((got.length, got.filename), (exp.len, exp.file))
          assert_eq((got.warc_type, got.status), (exp.wtype, exp.status))
          assert_eq((got.mime, got.digest), (Some(exp.mime), Some(exp.digest)))
        }
      }
      let req = s.request_replay(cap.url, cap.ts).unwrap()
      assert_eq(req.range.length(), cap.len)
      let x = s.supply_replay_range(sl(wacz, req.range)).unwrap()
      assert_eq((x.cdxj_entry.timestamp, x.body_bytes), (cap.ts, cap.body))
      assert_eq((x.http_status, x.mime), (cap.status, Some(cap.mime)))
      rc += 1
      rb += cap.len
    }
    let after = s.stats()
    assert_eq(after.request_count, init.request_count + rc)
    assert_eq(after.round_trips, init.round_trips + rc)
    assert_eq(after.fetched_bytes, init.fetched_bytes + rb)
    let bp1 = after.bandwidth_saved_pct
    assert_true(bp1 >= 0.0 && bp1 <= 100.0)
    for cap in caps {
      let entry = qf(idx.cdxj_entries, cap)
      let req = s.request_replay_entry(entry).unwrap()
      let x = s.supply_replay_range(sl(wacz, req.range)).unwrap()
      assert_eq((x.cdxj_entry, x.body_bytes), (entry, cap.body))
      let bads : Array[@cdxj.CdxjEntry] = [
        { ..entry, offset: entry.offset + 1L, },
        { ..entry, length: entry.length + 1L, },
        { ..entry, filename: "other.warc", },
        { ..entry, timestamp: "19990101000000", },
        { ..entry, surt: entry.surt + "x", },
      ]
      let _ = bads.each(b => qerr(s.request_replay_entry(b)))
      let forged : @cdxj.CdxjEntry = {
        ..entry,
        url: "https://forged.example/x",
        mime: Some("application/octet-stream"),
        status: Some(500),
        digest: Some(
          "sha256:0000000000000000000000000000000000000000000000000000000000000000",
        ),
      }
      let fq = s.request_replay_entry(forged).unwrap()
      let fx = s.supply_replay_range(sl(wacz, fq.range)).unwrap()
      assert_eq((fx.cdxj_entry, fx.body_bytes), (entry, cap.body))
    }
    let sample = caps[0]
    let (sidx, sx, sreqs) = @pipeline.simulate_remote_wacz_replay(
      wacz[:],
      sample.url,
      sample.ts,
      tail_bytes=tb,
    ).unwrap()
    assert_eq((sidx.entry_count, sx.cdxj_entry.timestamp), (5, sample.ts))
    assert_eq(sx.body_bytes, sample.body)
    assert_true(ht(sreqs, "tail") && ht(sreqs, "replay"))
  }
}

///|
fn qy() -> (Bytes, Array[QC], String) {
  let (ap, file) = ("archive/data.warc.gz", "data.warc.gz")
  let url = "https://boundary.example.org/page"
  let caps : Array[QC] = []
  let (ab, cdx) = (@buffer.Buffer(), StringBuilder())
  let mut off = 0L
  let (pb, gp) = (b"BOUNDARY_PLAIN_MARKER", b"BOUNDARY_GZIP_MARKER")
  let (gb, rb) = (@gzip.compress(gp, level=6), b"BOUNDARY_RESOURCE_MARKER")
  let dates = [
    "2026-01-01T00:00:00Z", "2026-01-01T00:00:01Z", "2026-01-01T00:00:02Z",
  ]
  let tss = ["20260101000000000", "20260101000001000", "20260101000002000"]
  let statuses : Array[Int32?] = [Some(200), Some(200), None]
  let mimes = ["text/html", "text/html", "application/octet-stream"]
  let (stored, expected) = ([pb, gb, rb], [pb, gp, rb])
  let wtypes = ["response", "response", "resource"]
  for i in 0..<3 {
    let (date, ts) = (dates[i], tss[i])
    let (status, mime) = (statuses[i], mimes[i])
    let (wtype, id) = (wtypes[i], "<urn:uuid:boundary-" + i.to_string() + ">")
    let rec = if wtype == "resource" {
      @codec.build_resource(
        record_id=id,
        date~,
        target_uri=url,
        content_type=mime,
        stored[i],
      )
    } else if i == 1 {
      qr(id, date, url, 200, mime, stored[i], ce="gzip")
    } else {
      qr(id, date, url, 200, mime, stored[i])
    }
    let wire = @codec.encode_record_gz(rec, level=6)
    let cap : QC = {
      url,
      surt: @surt.to_surt(url).unwrap(),
      ts,
      body: expected[i],
      status,
      mime,
      wtype,
      file,
      off,
      len: wire.length().to_int64(),
      digest: "sha-256:" + @digest.hex_encode(@digest.sha256(stored[i])),
    }
    caps.push(cap)
    cdx.write_string(qc(cap))
    ab.write_bytesview(wire[:])
    off = off + wire.length().to_int64()
  }
  (pk(ap, ab.to_bytes(), cdx.to_string()), caps, cdx.to_string())
}

///|
fn qm(w : Bytes) -> Array[@pipeline.RemoteRangeRequest] raise {
  let s = WS::new(w.length().to_int64()).unwrap()
  let out : Array[@pipeline.RemoteRangeRequest] = []
  let mut n = 0
  while n < 16 {
    n += 1
    match s.next_step() {
      @pipeline.NeedRanges(rs) =>
        for r in rs {
          let _ = if r.tag != "tail" && r.tag != "cd" { out.push(r) }
          ignore(s.supply_range(r.tag, r.range.start, sl(w, r.range)).unwrap())
        }
      @pipeline.IndexReady(_) => break
      @pipeline.Failed(e) => fail("boundary index failed: \{Debug::to_repr(e)}")
    }
  }
  out
}

///|
fn qul(x : BytesView) -> Int32 raise {
  match @gzip.try_decompress_member(x, max_member_output_bytes=100000000) {
    @gzip.Parsed(m, _) => m.uncompressed.length()
    @gzip.NeedMoreInput => fail("unexpected truncated gzip member")
    @gzip.Failed(e) => fail("unexpected gzip failure: \{Debug::to_repr(e)}")
  }
}

///|
test "remote property: session limits exact and one-less boundaries" {
  let (wacz, caps, cdx_text) = qy()
  let (total, base) = (wacz.length().to_int64(), WR::default())
  let plan = @zip.parse_remote_eocd(total, 0L, wacz[:]).unwrap()
  let (cd_size, mreqs) = (plan.cd_size, qm(wacz))
  assert_true(mreqs.length() >= 4)
  let lens = mreqs.map(r => r.range.length())
  let max_mr = lens.fold(init=0L, (a, b) => a.max(b))
  let cq = (lens.fold(init=0L, (a, b) => a + b) + 3L) / 4L
  let exact_mr = mreqs.length()
  assert_true(ld(wacz, { ..base, max_cd_bytes: cd_size, }) is Ok(_))
  wle(wacz, { ..base, max_cd_bytes: cd_size - 1L, }, ["max_cd_bytes"])
  let mut lo = 0L
  let mut hi = if max_mr > cq { max_mr } else { cq }
  while lo < hi {
    let mid = lo + (hi - lo) / 2L
    let r = ld(wacz, { ..base, max_manifest_bytes: mid, })
    let _ = if r is Ok(_) { hi = mid } else { lo = mid + 1L }
  }
  let min_mb = lo
  assert_true(min_mb > 0L)
  assert_true(ld(wacz, { ..base, max_manifest_bytes: min_mb, }) is Ok(_))
  wle(wacz, { ..base, max_manifest_bytes: min_mb - 1L, }, [
    "max_manifest_bytes", "total_manifest_bytes",
  ])
  assert_true(ld(wacz, { ..base, max_manifest_requests: exact_mr, }) is Ok(_))
  wle(wacz, { ..base, max_manifest_requests: exact_mr - 1, }, [
    "max_manifest_requests",
  ])
  let cd_sl = sl(wacz, plan.cd_range)
  let max_mu = @zip.parse_remote_central_directory(cd_sl, plan)
    .unwrap()
    .filter(m => !m.name.has_prefix("archive/"))
    .map(m => m.uncompressed_size.to_int())
    .fold(init=0, (a, b) => a.max(b))
  let cdx_len = @utf8.encode(cdx_text).length()
  let exact_idx0 = if cdx_len > max_mu { cdx_len } else { max_mu }
  assert_true(ld(wacz, { ..base, max_total_index_bytes: exact_idx0, }) is Ok(_))
  wle(wacz, { ..base, max_total_index_bytes: exact_idx0 - 1, }, [
    "max_total_index_bytes", "total_manifest_bytes",
  ])
  let bs = WS::new(total).unwrap()
  ignore(wdr(bs, wacz).unwrap())
  for cap in caps {
    let ul = qul(sl(wacz, bs.request_replay(cap.url, cap.ts).unwrap().range))
    bs.cancel_pending_replay()
    assert_true(
      rl(wacz, cap.url, cap.ts, {
        ..base,
        max_replay_compressed_bytes: cap.len,
      })
      is Ok(_),
    )
    qerr(
      rl(wacz, cap.url, cap.ts, {
        ..base,
        max_replay_compressed_bytes: cap.len - 1L,
      }),
    )
    let eu = rl(wacz, cap.url, cap.ts, {
      ..base,
      max_replay_uncompressed_bytes: ul,
    })
    assert_eq(eu.unwrap().body_bytes, cap.body)
    qerr(
      rl(wacz, cap.url, cap.ts, {
        ..base,
        max_replay_uncompressed_bytes: ul - 1,
      }),
    )
  }
  let gcap = caps[1]
  let gl = gcap.body.length()
  assert_eq(
    rl(wacz, gcap.url, gcap.ts, { ..base, max_http_gzip_bytes: gl, }).unwrap().body_bytes,
    gcap.body,
  )
  let sg = rl(wacz, gcap.url, gcap.ts, { ..base, max_http_gzip_bytes: gl - 1, })
  guard sg is Err(@pipeline.WaczError(m)) else {
    fail("expected max_http_gzip_bytes failure")
  }
  assert_true(m.contains("Content-Encoding: gzip"))
  let all_exact : WR = {
    max_cd_bytes: cd_size,
    max_manifest_bytes: min_mb,
    max_manifest_requests: exact_mr,
    max_total_index_bytes: exact_idx0,
    max_replay_compressed_bytes: caps[0].len,
    max_replay_uncompressed_bytes: qul(
      sl(wacz, bs.request_replay(caps[0].url, caps[0].ts).unwrap().range),
    ),
    max_http_gzip_bytes: gl,
  }
  assert_true(ld(wacz, all_exact) is Ok(_))
}

///|
fn qfl(d : BytesView) -> Bytes {
  d[0:d.length() - 1].to_owned() +
  Bytes::make(1, (d[d.length() - 1].to_int() ^ 0xff).to_byte())
}

///|
fn qap(d : BytesView, x : Byte) -> Bytes {
  d.to_owned() + Bytes::make(1, x)
}

///|
fn qss(raw : Bytes, r : @zip.ByteRange) -> BytesView? {
  let tot = raw.length().to_int64()
  if r.start < 0L || r.end_inclusive < r.start || r.end_inclusive >= tot {
    None
  } else {
    Some(sl(raw, r))
  }
}

///|
fn qdt(s : WS, w : Bytes) -> Result[@pipeline.WaczRemoteIndex, E] {
  let mut n = 0
  while n < 16 {
    n += 1
    match s.next_step() {
      @pipeline.NeedRanges(rs) =>
        for r in rs {
          let x = match qss(w, r.range) {
            Some(v) => v
            None =>
              return Err(@pipeline.WaczError("simulated range out of bounds"))
          }
          match s.supply_range(r.tag, r.range.start, x) {
            Ok(_) => ()
            Err(e) => return Err(e)
          }
        }
      @pipeline.IndexReady(i) => return Ok(i)
      @pipeline.Failed(e) => return Err(e)
    }
  }
  Err(@pipeline.WaczError("session did not reach IndexReady"))
}

///|
fn qreq(s : WS, w : Bytes, want : String) -> @pipeline.RemoteRangeRequest raise {
  let mut n = 0
  while n < 8 {
    n += 1
    match s.next_step() {
      @pipeline.NeedRanges(rs) => {
        let r = rs[0]
        let is_man = r.tag != "tail" && r.tag != "cd"
        if (want == "manifest" && is_man) || r.tag == want {
          return r
        }
        ignore(s.supply_range(r.tag, r.range.start, sl(w, r.range)).unwrap())
      }
      _ => fail("expected request")
    }
  }
  fail("missing request")
}

///|
fn qbs(s : WS, w : Bytes, r : @pipeline.RemoteRangeRequest) -> Unit raise {
  let x = sl(w, r.range)
  qerr(s.supply_range(r.tag, r.range.start + 1L, x))
  assert_true(s.next_step() is @pipeline.Failed(_))
}

///|
fn qsh(s : WS, w : Bytes, r : @pipeline.RemoteRangeRequest) -> Unit raise {
  let x = sl(w, r.range)
  qerr(s.supply_range(r.tag, r.range.start, x[0:x.length() - 1]))
  assert_true(s.next_step() is @pipeline.Failed(_))
}

///|
test "remote property: random range supply and replay slice mutations fail closed" {
  let (wacz, caps, _) = qy()
  let total = wacz.length().to_int64()
  let st : Array[UInt64] = [0xdeadbeef12345678UL]
  for ci in 0..<20 {
    let tb = if qp(st, 2) == 0 { 64L } else { 65664L }
    let s = WS::new(total, tail_bytes=tb).unwrap()
    let mut n = 0
    while n < 16 {
      n += 1
      match s.next_step() {
        @pipeline.NeedRanges(rs) => {
          let order : Array[Int32] = Array::makei(rs.length(), i => i)
          for i in 0..<order.length() {
            order.swap(i, i + qp(st, order.length() - i))
          }
          for oi in order {
            let r = rs[oi]
            let x = sl(wacz, r.range)
            if qp(st, 3) == 0 {
              let before = s.next_step()
              qerr(s.supply_range("bogus", r.range.start, x))
              assert_eq(s.next_step(), before)
            }
            ignore(s.supply_range(r.tag, r.range.start, x).unwrap())
            if qp(st, 3) == 0 {
              qerr(s.supply_range(r.tag, r.range.start, x))
            }
          }
        }
        @pipeline.IndexReady(_) => break
        @pipeline.Failed(e) =>
          fail("random drive failed case=\{ci}: \{Debug::to_repr(e)}")
      }
    }
    assert_true(s.next_step() is @pipeline.IndexReady(_))
    let cap = caps[qp(st, caps.length())]
    let x1 = sl(wacz, s.request_replay(cap.url, cap.ts).unwrap().range)
    qerr(s.supply_replay_range(x1[0:x1.length() - 1]))
    let q2 = s.request_replay(cap.url, cap.ts).unwrap()
    qerr(s.supply_replay_range(qfl(sl(wacz, q2.range))[:]))
    let q3 = s.request_replay(cap.url, cap.ts).unwrap()
    qerr(s.supply_replay_range(qap(sl(wacz, q3.range), b'\x00')[:]))
    let x4 = sl(wacz, s.request_replay(cap.url, cap.ts).unwrap().range)
    qerr(s.supply_replay_range(Bytes::make(x4.length(), b'\x00')[:]))
    let q5 = s.request_replay(cap.url, cap.ts).unwrap()
    assert_eq(
      s.supply_replay_range(sl(wacz, q5.range)).unwrap().body_bytes,
      cap.body,
    )
  }
  let s1 = WS::new(total).unwrap()
  qbs(s1, wacz, qreq(s1, wacz, "tail"))
  let s2 = WS::new(total).unwrap()
  qsh(s2, wacz, qreq(s2, wacz, "tail"))
  let s3 = WS::new(total, tail_bytes=64L).unwrap()
  qbs(s3, wacz, qreq(s3, wacz, "cd"))
  let s4 = WS::new(total, tail_bytes=64L).unwrap()
  qsh(s4, wacz, qreq(s4, wacz, "cd"))
  let s5 = WS::new(total).unwrap()
  qbs(s5, wacz, qreq(s5, wacz, "manifest"))
  let s6 = WS::new(total).unwrap()
  qsh(s6, wacz, qreq(s6, wacz, "manifest"))
}

///|
fn qmu(src : Bytes, st : Array[UInt64]) -> Bytes {
  let mode = qp(st, 4)
  if mode == 0 {
    let idx = qp(st, src.length())
    src[0:idx].to_owned() +
    Bytes::make(1, (src[idx].to_int() ^ 0xff).to_byte()) +
    src[idx + 1:].to_owned()
  } else if mode == 1 {
    src[0:qp(st, src.length())].to_owned()
  } else if mode == 2 {
    src[:].to_owned() + Bytes::makei(qp(st, 8) + 1, _ => qp(st, 256).to_byte())
  } else {
    let (start, len) = (qp(st, src.length()), qp(st, 8) + 1)
    let end = (start + len).min(src.length())
    src[0:start].to_owned() +
    Bytes::make(end - start, b'\x00') +
    src[end:].to_owned()
  }
}

///|
test "remote property: random WACZ byte mutations never panic and preserve invariants" {
  let (wacz, caps, _) = qy()
  let st : Array[UInt64] = [0xfeedfacecafebeefUL]
  let cap = caps[0]
  for _ in 0..<40 {
    let mutd = qmu(wacz, st)
    match @pipeline.simulate_remote_wacz_replay(mutd[:], cap.url, cap.ts) {
      Ok((idx, x, _)) => {
        assert_true(idx.cdxj_entries.length() >= 1)
        assert_true(caps.any(c => x.body_bytes == c.body))
        assert_true(x.stats.request_count >= x.stats.round_trips)
        assert_true(
          x.stats.bandwidth_saved_pct >= 0.0 &&
          x.stats.bandwidth_saved_pct <= 100.0,
        )
      }
      Err(_) => ()
    }
    for delta in [-1L, 1L, 100L, -100L] {
      let total = mutd.length().to_int64() + delta
      if total >= 0L {
        if WS::new(total) is Ok(s) {
          ignore(qdt(s, mutd))
        }
      }
    }
  }
}
