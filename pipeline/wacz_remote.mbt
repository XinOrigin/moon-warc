///|
#derive(Eq, Debug)
pub(all) struct RemoteRangeRequest {
  tag : String
  range : @zip.ByteRange
  purpose : String
}

///|
#derive(Eq, Debug)
pub(all) struct RemoteFetchStats {
  total_archive_bytes : Int64
  fetched_bytes : Int64
  request_count : Int32
  round_trips : Int32
  bandwidth_saved_pct : Double
}

///|
#derive(Eq, Debug)
pub(all) struct RemoteSessionLimits {
  max_cd_bytes : Int64
  max_manifest_bytes : Int64
  max_manifest_requests : Int32
  max_total_index_bytes : Int32
  max_replay_compressed_bytes : Int64
  max_replay_uncompressed_bytes : Int32
  max_http_gzip_bytes : Int32
}

///|
pub fn RemoteSessionLimits::default() -> RemoteSessionLimits {
  {
    max_cd_bytes: 16777216L,
    max_manifest_bytes: 16777216L,
    max_manifest_requests: 256,
    max_total_index_bytes: 67108864,
    max_replay_compressed_bytes: 33554432L,
    max_replay_uncompressed_bytes: 67108864,
    max_http_gzip_bytes: 67108864,
  }
}

///|
#derive(Eq, Debug)
pub(all) struct WaczRemotePage {
  url : String
  ts : String
  title : String?
}

///|
#derive(Eq, Debug)
pub(all) struct WaczRemoteIndex {
  wacz_version : String
  title : String?
  entry_count : Int32
  archive_paths : Array[String]
  index_paths : Array[String]
  pages : Array[WaczRemotePage]
  cdxj_entries : Array[@cdxj.CdxjEntry]
  datapackage_json : String
  datapackage_digest_json : String
  pages_jsonl : String
  stats : RemoteFetchStats
}

///|
#derive(Eq, Debug)
pub(all) struct WaczRemoteReplay {
  cdxj_entry : @cdxj.CdxjEntry
  archive_path : String
  range : @zip.ByteRange
  record : @codec.WarcRecord
  http_status : Int32?
  mime : String?
  http_headers_text : String
  body_bytes : Bytes
  body_text : String
  stats : RemoteFetchStats
}

///|
#derive(Eq, Debug)
pub(all) enum RemoteStep {
  NeedRanges(Array[RemoteRangeRequest])
  IndexReady(WaczRemoteIndex)
  Failed(PipelineError)
}

///|
priv enum Ph {
  AT
  AC
  AM
  RD
  FS(PipelineError)
}

///|
priv struct PR {
  e : @cdxj.CdxjEntry
  p : String
  r : @zip.ByteRange
}

///|
struct WaczRemoteSession {
  tot : Int64
  lim : RemoteSessionLimits
  mut ph : Ph
  tr : @zip.ByteRange
  mut dp : @zip.ZipRemoteDirPlan?
  mut es : Array[@zip.ZipEntryMeta]
  ebn : Map[String, @zip.ZipEntryMeta]
  mut pmr : Array[RemoteRangeRequest]
  pmt : Map[String, RemoteRangeRequest]
  rmt : Map[String, Bool]
  tmt : Map[String, Bool]
  mut mrc : Bool
  mut rem : Int32
  mut pmc : Int64
  mut pmu : Int64
  mut pmw : Int64
  mut fmb : Int64
  mut fmw : Int64
  mut pmn : Int32
  ff : Map[String, Bytes]
  vedo : Map[String, Int64]
  vas : Map[String, Int64]
  mut ri : WaczRemoteIndex?
  mut ci : @cdxj.CdxjIndex?
  mut pr : PR?
  mut fb : Int64
  mut rc : Int32
  mut rt : Int32
}

///|
fn[T] rf(m : String) -> Result[T, PipelineError] {
  Err(WaczError(m))
}

///|
fn[T, E : Debug] em(p : String, r : Result[T, E]) -> String {
  p + Debug::to_repr(r.unwrap_err()).to_string()
}

///|
fn is_idx_path(p : String) -> Bool {
  guard !(!p.has_prefix("indexes/") || p.has_suffix("/")) else { return false }
  let l = ascii_lower_str(p)
  [".cdx", ".cdxj", ".cdx.gz", ".cdxj.gz"].any(s => l.has_suffix(s))
}

///|
fn is_empty_dir(m : @zip.ZipEntryMeta) -> Bool {
  m.name.has_suffix("/") &&
  m.compression_method == 0 &&
  m.compressed_size == 0L &&
  m.uncompressed_size == 0L
}

///|
fn lfh_hdr_len(m : @zip.ZipEntryMeta, d : BytesView) -> Int64? {
  if d.length() < 30 ||
    d[0] != b'\x50' ||
    d[1] != b'\x4b' ||
    d[2] != b'\x03' ||
    d[3] != b'\x04' {
    return None
  }
  let nl = d[26].to_int() | (d[27].to_int() << 8)
  guard !(nl != @utf8.encode(m.name).length()) else { return None }
  let el = d[28].to_int() | (d[29].to_int() << 8)
  Some(30L + nl.to_int64() + el.to_int64())
}

///|
fn norm_dig(raw : String) -> String {
  let c = raw.trim().to_owned()
  let n = c.length()
  let pre = match n {
    32 | 40 => "sha1:"
    52 | 56 | 64 => "sha256:"
    _ => ""
  }
  if c.contains(":") || pre.is_empty() {
    c
  } else {
    pre + c
  }
}

///|
fn rej_algo(
  r : Result[@digest.WarcDigest, @digest.DigestError],
) -> Result[@digest.WarcDigest, @digest.DigestError] {
  match r {
    Ok(@digest.Other(a, _)) =>
      Err(@digest.InvalidAlgorithm("unsupported digest algorithm: \{a}"))
    o => o
  }
}

///|
fn parse_ndig(raw : String) -> Result[@digest.WarcDigest, @digest.DigestError] {
  rej_algo(@digest.parse_warc_digest(norm_dig(raw)))
}

///|
fn val_dig_hdr(raw : String) -> Result[Unit, @digest.DigestError] {
  rej_algo(@digest.parse_warc_digest(raw)).map(_ => ())
}

///|
fn dig_eq(a : String, b : String) -> Bool {
  parse_ndig(a).bind(x => parse_ndig(b).map(y => x == y)).unwrap_or(false)
}

///|
fn pd_err(e : @digest.DigestError) -> PipelineError {
  match e {
    @digest.InvalidAlgorithm(m) =>
      WaczError("remote replay unsupported WARC-Payload-Digest algorithm: \{m}")
    _ =>
      WaczError(
        "remote replay cryptographic digest mismatch: invalid WARC-Payload-Digest (\{Debug::to_repr(e).to_string()})",
      )
  }
}

///|
fn ver_pd(
  h : @header.WarcHeader,
  d : BytesView,
  tr : Bool,
  p : String,
  raw? : BytesView,
) -> Result[Unit, PipelineError] {
  guard h.payload_digest() is Some(pd) else { return Ok(()) }
  if tr {
    match val_dig_hdr(pd) {
      Ok(_) => Ok(())
      Err(e) => Err(pd_err(e))
    }
  } else {
    match @digest.verify_warc_digest(pd, d) {
      Ok(true) => Ok(())
      Ok(false) =>
        match raw {
          Some(r) if @digest.verify_warc_digest(pd, r) == Ok(true) => Ok(())
          _ =>
            rf(
              "remote replay cryptographic digest mismatch: WARC-Payload-Digest failed for \{p}",
            )
        }
      Err(e) => Err(pd_err(e))
    }
  }
}

///|
fn ver_mime(
  exp_opt : String?,
  act_opt : String?,
  p : String,
  rev~ : Bool = false,
) -> Result[Unit, PipelineError] {
  let em = exp_opt.bind(strip_mime_params)
  guard em is Some(exp) else { return Ok(()) }
  if exp == "-" || exp == "unk" || (rev && exp == "warc/revisit") {
    return Ok(())
  }
  let am = act_opt.bind(strip_mime_params)
  match am {
    Some(act) if act == exp => Ok(())
    Some(act) =>
      rf("remote replay MIME mismatch: expected \{exp}, got \{act} for \{p}")
    None =>
      rf("remote replay MIME mismatch: expected \{exp}, got <missing> for \{p}")
  }
}

///|
fn valid_hash(s : String) -> Bool {
  let l = ascii_lower_str(s)
  let pl = if l.has_prefix("sha256:") {
    7
  } else if l.has_prefix("md5:") {
    4
  } else {
    return false
  }
  let el = if pl == 7 { 71 } else { 36 }
  guard !(l.length() != el) else { return false }
  for i in pl..<el {
    let c = l[i].to_int()
    if !((c >= 48 && c <= 57) || (c >= 97 && c <= 102)) {
      return false
    }
  }
  true
}

///|
fn has_gz_magic(d : BytesView) -> Bool {
  d.length() >= 2 && d[0] == b'\x1f' && d[1] == b'\x8b'
}

///|
fn norm_cdxj_ts(raw : String) -> String? {
  let s = raw.trim().to_owned()
  guard !(s.length() < 14 || s.length() > 17) else { return None }
  for i in 0..<s.length() {
    let c = s[i].to_int()
    guard !(c < 48 || c > 57) else { return None }
  }
  let b = s[0:14].to_owned()
  @header.WarcDate::parse_cdxj_timestamp(b).map(_ => b).to_option()
}

///|
fn ts_epoch(raw : String) -> Int64? {
  guard norm_cdxj_ts(raw) is Some(n) else { return None }
  let wd = @header.WarcDate::parse_cdxj_timestamp(n).to_option()
  guard wd is Some(wd) else { return None }
  let y = if wd.month <= 2 {
    (wd.year - 1).to_int64()
  } else {
    wd.year.to_int64()
  }
  let era = if y >= 0L { y / 400L } else { (y - 399L) / 400L }
  let yoe = y - era * 400L
  let am = wd.month + (if wd.month > 2 { -3 } else { 9 })
  let doy = (153L * am.to_int64() + 2L) / 5L + wd.day.to_int64() - 1L
  let doe = yoe * 365L + yoe / 4L - yoe / 100L + doy
  let days = era * 146097L + doe - 719468L
  Some(
    days * 86400L +
    wd.hour.to_int64() * 3600L +
    wd.minute.to_int64() * 60L +
    wd.second.to_int64(),
  )
}

///|
fn ts_diff(ts : String, tgt : Int64) -> Int64 {
  ts_epoch(ts).map_or(9223372036854775807L, v => (v - tgt).abs())
}

///|
fn pick_closest(ms : Array[@cdxj.CdxjEntry], ts : String) -> @cdxj.CdxjEntry? {
  guard !ms.is_empty() else { return None }
  guard ts_epoch(ts) is Some(tgt) else { return Some(ms[0]) }
  let mut best = ms[0]
  let mut bd = ts_diff(best.timestamp, tgt)
  for i in 1..<ms.length() {
    let c = ms[i]
    let d = ts_diff(c.timestamp, tgt)
    if d < bd {
      best = c
      bd = d
    }
  }
  Some(best)
}

///|
fn closest_by_url(
  es : Array[@cdxj.CdxjEntry],
  url : String,
  ts : String,
) -> @cdxj.CdxjEntry? {
  let mut ms = es.filter(e => e.url == url)
  if ms.is_empty() {
    ms = es.filter(e => @surt.uris_equivalent(e.url, url))
  }
  if ms.is_empty() {
    let low = ascii_lower_str(url)
    ms = es.filter(e => ascii_lower_str(e.url) == low)
  }
  pick_closest(ms, ts)
}

///|
fn remote_has_gzip_content_encoding(hs : Array[(String, String)]) -> Bool {
  for pair in hs {
    if ascii_lower_str(pair.0) == "content-encoding" {
      for part in ascii_lower_str(pair.1).split(",") {
        let tok = part.trim().to_owned()
        guard !(tok == "gzip" || tok == "x-gzip") else { return true }
      }
    }
  }
  false
}

///|
fn WaczRemoteSession::cdo(self : WaczRemoteSession) -> Int64 {
  self.dp.map(p => p.cd_offset).unwrap_or(-1L)
}

///|
fn norm_ts(raw : String) -> String {
  match normalize_timestamp(raw) {
    Some(t) => t
    None => norm_cdxj_ts(raw).unwrap_or(raw.trim().to_owned())
  }
}

///|
fn[T] WaczRemoteSession::fs(
  self : WaczRemoteSession,
  e : PipelineError,
) -> Result[T, PipelineError] {
  self.ph = FS(e)
  Err(e)
}

///|
fn[T] WaczRemoteSession::fm(
  self : WaczRemoteSession,
  m : String,
) -> Result[T, PipelineError] {
  self.fs(WaczError(m))
}

///|
pub fn WaczRemoteSession::new(
  total_size : Int64,
  tail_bytes~ : Int64 = 65664L,
  limits~ : RemoteSessionLimits = RemoteSessionLimits::default(),
) -> Result[WaczRemoteSession, PipelineError] {
  let ok = limits.max_cd_bytes >= 0L &&
    limits.max_manifest_bytes >= 0L &&
    limits.max_manifest_requests >= 0 &&
    limits.max_total_index_bytes >= 0 &&
    limits.max_replay_compressed_bytes >= 0L &&
    limits.max_replay_uncompressed_bytes >= 0 &&
    limits.max_http_gzip_bytes >= 0
  let m = "RemoteSessionLimits fields must be non-negative"
  guard ok else { return Err(WaczError(m)) }
  let r = @zip.plan_tail_probe(total_size, tail_bytes~)
  let m = "failed to plan remote WACZ tail probe: "
  guard r is Ok(tr) else { return rf(em(m, r)) }
  Ok({
    tot: total_size,
    lim: limits,
    ph: AT,
    tr,
    dp: None,
    es: [],
    ebn: Map([]),
    pmr: [],
    pmt: Map([]),
    rmt: Map([]),
    tmt: Map([]),
    mrc: false,
    rem: 0,
    pmc: 0L,
    pmu: 0L,
    pmw: 0L,
    fmb: 0L,
    fmw: 0L,
    pmn: 0,
    ff: Map([]),
    vedo: Map([]),
    vas: Map([]),
    ri: None,
    ci: None,
    pr: None,
    fb: 0L,
    rc: 0,
    rt: 0,
  })
}

///|
pub fn WaczRemoteSession::stats(self : WaczRemoteSession) -> RemoteFetchStats {
  let tot = self.tot
  let fb = self.fb
  let pct = if tot <= 0L {
    0.0
  } else {
    ((1.0 - fb.to_double() / tot.to_double()) * 100.0).max(0.0)
  }
  {
    total_archive_bytes: tot,
    fetched_bytes: fb,
    request_count: self.rc,
    round_trips: self.rt,
    bandwidth_saved_pct: pct,
  }
}

///|
pub fn WaczRemoteSession::next_step(self : WaczRemoteSession) -> RemoteStep {
  let m1 = "ZIP EOCD / Central Directory tail probe"
  let m2 = "ZIP Central Directory"
  let m3 = "internal error: missing ZIP directory plan in AwaitCd phase"
  let m4 = "internal error: missing WaczRemoteIndex in Ready phase"
  match self.ph {
    AT => NeedRanges([{ tag: "tail", range: self.tr, purpose: m1, }])
    AC =>
      match self.dp {
        Some(p) => NeedRanges([{ tag: "cd", range: p.cd_range, purpose: m2, }])
        None => Failed(WaczError(m3))
      }
    AM => NeedRanges(self.pmr.filter(req => !self.rmt.contains(req.tag)))
    RD => self.ri.map(idx => IndexReady(idx)).unwrap_or(Failed(WaczError(m4)))
    FS(e) => Failed(e)
  }
}

///|
fn WaczRemoteSession::add_mreq(
  self : WaczRemoteSession,
  req : RemoteRangeRequest,
) -> Result[Unit, PipelineError] {
  guard !self.pmt.contains(req.tag) else { return Ok(()) }
  let mm = "remote WACZ manifest/LFH request count exceeds max_manifest_requests limit (\{self.lim.max_manifest_requests.to_string()})"
  guard self.pmn < self.lim.max_manifest_requests else { return self.fm(mm) }
  let wl = req.range.length()
  let mm = "remote WACZ manifest/LFH range fetch for \{req.tag} (\{wl.to_string()} bytes) exceeds max_manifest_bytes limit (\{self.lim.max_manifest_bytes.to_string()})"
  guard wl <= self.lim.max_manifest_bytes else { return self.fm(mm) }
  let mt = self.max_tm()
  let mm = "cumulative remote WACZ manifest/LFH wire bytes exceed total_manifest_bytes limit (\{mt.to_string()})"
  guard wl <= mt - self.pmw else { return self.fm(mm) }
  self.pmw += wl
  self.pmn += 1
  self.pmr.push(req)
  self.pmt[req.tag] = req
  Ok(())
}

///|
fn WaczRemoteSession::max_tm(self : WaczRemoteSession) -> Int64 {
  let mx = 9223372036854775807L
  let m = self.lim.max_manifest_bytes
  let r = if m > mx / 4L { mx } else { m * 4L }
  r
}

///|
fn budget_rem(b : Int64, h : Int64, c : Int64) -> Int64 {
  let r = if h > b || c > b - h { 0L } else { b - h - c }
  r
}

///|
fn WaczRemoteSession::queue_mf(
  self : WaczRemoteSession,
  meta : @zip.ZipEntryMeta,
  plan : @zip.ZipRemoteDirPlan,
  purpose : String,
) -> Result[Unit, PipelineError] {
  let m = "remote WACZ manifest/index entry \{meta.name} compressed size (\{meta.compressed_size.to_string()} bytes) exceeds max_manifest_bytes limit (\{self.lim.max_manifest_bytes.to_string()})"
  let ok = meta.compressed_size <= self.lim.max_manifest_bytes
  guard ok else { return self.fm(m) }
  let m = "remote WACZ manifest/index entry \{meta.name} uncompressed size (\{meta.uncompressed_size.to_string()} bytes) exceeds max_total_index_bytes limit (\{self.lim.max_total_index_bytes.to_string()})"
  let ok = meta.uncompressed_size <= self.lim.max_total_index_bytes.to_int64()
  guard ok else { return self.fm(m) }
  let ft = "file:" + meta.name
  guard !self.pmt.contains(ft) else { return Ok(()) }
  let mt = self.max_tm()
  let mm = "cumulative remote WACZ manifest/index compressed bytes exceed total_manifest_bytes limit (\{mt.to_string()})"
  guard meta.compressed_size <= mt - self.pmc else { return self.fm(mm) }
  let mm = "cumulative remote WACZ manifest/index uncompressed bytes exceed total_manifest_bytes limit (\{mt.to_string()})"
  guard meta.uncompressed_size <= mt - self.pmu else { return self.fm(mm) }
  let nb = @utf8.encode(meta.name).length().to_int64()
  let he = 30L + nb + meta.extra_field_length.to_int64()
  let pr = budget_rem(self.lim.max_manifest_bytes, he, meta.compressed_size)
  let cr = budget_rem(mt - self.pmw, he, meta.compressed_size)
  let mr = if pr < cr { pr } else { cr }
  let slack = if mr >= 256L { 256L } else if mr > 0L { mr } else { 0L }
  let r = @zip.plan_entry_fetch(
    meta,
    self.tot,
    lfh_extra_slack=slack,
    cd_offset=plan.cd_offset,
  )
  let m = "failed to plan range fetch for \{meta.name}: "
  guard r is Ok(range) else { return self.fm(em(m, r)) }
  let ar = self.add_mreq({ tag: ft, range, purpose, })
  guard ar is Ok(_) else { return self.fs(ar.unwrap_err()) }
  self.pmc += meta.compressed_size
  self.pmu += meta.uncompressed_size
  Ok(())
}

///|
fn WaczRemoteSession::on_cd(
  self : WaczRemoteSession,
  cd : BytesView,
  plan : @zip.ZipRemoteDirPlan,
) -> Result[Unit, PipelineError] {
  let r = @zip.parse_remote_central_directory(cd, plan)
  let m = "failed to parse remote WACZ ZIP Central Directory: "
  guard r is Ok(es) else { return self.fm(em(m, r)) }
  self.es = es
  for m in es {
    let mm = "duplicate ZIP entry in remote WACZ: \{m.name}"
    guard !self.ebn.contains(m.name) else { return self.fm(mm) }
    self.ebn[m.name] = m
  }
  let reqs : Array[(String, String)] = [
    ("datapackage.json", "WACZ datapackage.json manifest"),
    ("datapackage-digest.json", "WACZ datapackage-digest.json digest"),
    ("pages/pages.jsonl", "WACZ pages/pages.jsonl page list"),
  ]
  self.pmr = []
  self.pmt.clear()
  self.rmt.clear()
  self.tmt.clear()
  self.mrc = false
  self.pmc = 0L
  self.pmu = 0L
  self.pmw = 0L
  self.fmb = 0L
  self.fmw = 0L
  self.pmn = 0
  for (path, purpose) in reqs {
    let mm = "missing required WACZ ZIP entry: \{path}"
    guard self.ebn.get(path) is Some(m) else { return self.fm(mm) }
    let qr = self.queue_mf(m, plan, purpose)
    guard qr is Ok(_) else { return self.fs(qr.unwrap_err()) }
  }
  for m in es.filter(m => !is_empty_dir(m)) {
    if m.name.has_prefix("archive/") {
      let r = @zip.plan_lfh_header_probe(m, self.tot)
      let mm = "failed to plan LFH header probe for WACZ archive \{m.name}: "
      guard r is Ok(br) else { return self.fm(em(mm, r)) }
      let range = if m.compressed_size >= 0xffffffffL ||
        m.uncompressed_size >= 0xffffffffL {
        let co = plan.cd_offset
        let me = if co > 0L && co < self.tot { co - 1L } else { self.tot - 1L }
        let ef = m.extra_field_length
        let zh = if ef > 20 { ef.to_int64() } else { 20L }
        let be = br.end_inclusive
        let we = if zh <= me - be { be + zh } else { me }
        @zip.ByteRange::new(br.start, we).unwrap_or(br)
      } else {
        br
      }
      let ar = self.add_mreq({
        tag: "lfh:" + m.name,
        range,
        purpose: "ZIP Local File Header probe: " + m.name,
      })
      guard ar is Ok(_) else { return self.fs(ar.unwrap_err()) }
    } else {
      let ft = "file:" + m.name
      guard !self.pmt.contains(ft) else { continue }
      let purpose = if is_idx_path(m.name) {
        "WACZ CDXJ index: " + m.name
      } else {
        "WACZ auxiliary resource: " + m.name
      }
      let qr = self.queue_mf(m, plan, purpose)
      guard qr is Ok(_) else { return self.fs(qr.unwrap_err()) }
    }
  }
  self.rem = self.pmr.length()
  self.ph = AM
  Ok(())
}

///|
fn parse_json_obj(
  raw : String,
  label : String,
) -> Result[Map[String, Json], PipelineError] {
  let m = "\{label} is not valid JSON"
  let val = @json.parse(raw) catch { _ => return rf(m) }
  match val {
    Object(m) => Ok(m)
    _ => rf("\{label} must be a JSON object")
  }
}

///|
fn dec_utf8(b : Bytes, label : String) -> Result[String, PipelineError] {
  let s = @utf8.decode(b) catch {
    _ => return rf("\{label} is not valid UTF-8")
  }
  Ok(s)
}

///|
fn WaczRemoteSession::build_idx(
  self : WaczRemoteSession,
) -> Result[Unit, PipelineError] {
  let mm = "missing fetched datapackage.json bytes"
  guard self.ff.get("datapackage.json") is Some(dpb) else { return self.fm(mm) }
  let m = "missing fetched datapackage-digest.json bytes"
  let ddb0 = self.ff.get("datapackage-digest.json")
  guard ddb0 is Some(ddb) else { return self.fm(m) }
  let r0 = dec_utf8(dpb, "datapackage.json")
  guard r0 is Ok(dpj) else { return self.fs(r0.unwrap_err()) }
  let r1 = dec_utf8(ddb, "datapackage-digest.json")
  guard r1 is Ok(ddj) else { return self.fs(r1.unwrap_err()) }
  let r2 = parse_json_obj(ddj, "datapackage-digest.json")
  guard r2 is Ok(ddo) else { return self.fs(r2.unwrap_err()) }
  let m = "datapackage-digest.json path must be \"datapackage.json\""
  let ok = json_get_string(ddo, "path") == Some("datapackage.json")
  guard ok else { return self.fm(m) }
  let hr0 = json_get_string(ddo, "hash")
  let m = "datapackage-digest.json missing or malformed hash"
  guard hr0 is Some(h) else { return self.fm(m) }
  let ok = wacz_hash_matches(h, dpb)
  guard ok else { return self.fm(wacz_digest_mismatch_message(h)) }
  let r3 = parse_json_obj(dpj, "datapackage.json")
  guard r3 is Ok(dpo) else { return self.fs(r3.unwrap_err()) }
  let m = "datapackage.json profile must be \"data-package\""
  let ok = json_get_string(dpo, "profile") == Some("data-package")
  guard ok else { return self.fm(m) }
  let wvr = json_get_string(dpo, "wacz_version")
  let m = "datapackage.json missing wacz_version"
  guard wvr is Some(wv) && !wv.is_empty() else { return self.fm(m) }
  let title = json_get_string(dpo, "title")
  let rsr = dpo.get("resources")
  let m = "datapackage.json missing non-empty resources"
  guard rsr is Some(Array(resources)) && !resources.is_empty() else {
    return self.fm(m)
  }
  let aps : Array[String] = []
  let ips : Array[String] = []
  let itx : Array[String] = []
  let pages : Array[WaczRemotePage] = []
  let seen : Map[String, Bool] = Map([])
  let acc : Map[String, Bool] = Map([])
  acc["datapackage.json"] = true
  acc["datapackage-digest.json"] = true
  let mut pjl = ""
  let mut has_pjl = false
  let mut cum_idx = 0L
  for item in resources {
    let m = "datapackage resource entry must be a JSON object"
    guard item is Object(ro) else { return self.fm(m) }
    let pr = json_get_string(ro, "path")
    let m = "datapackage resource missing path"
    guard pr is Some(path) && !path.is_empty() else { return self.fm(m) }
    let mm = "invalid WACZ resource path: \{path}"
    guard is_safe_wacz_resource_path(path) else { return self.fm(mm) }
    let m = "datapackage.json resources must not list \{path}"
    let ok = path != "datapackage.json" && path != "datapackage-digest.json"
    guard ok else { return self.fm(m) }
    let mm = "duplicate WACZ resource path in datapackage.json: \{path}"
    guard !seen.contains(path) else { return self.fm(mm) }
    seen[path] = true
    acc[path] = true
    let er = json_get_strict_uint_i64(ro, "bytes")
    let m = "WACZ resource missing or non-numeric bytes field for \{path}"
    guard er is Some(exp) else { return self.fm(m) }
    if path.has_prefix("archive/") {
      let mm = "missing WACZ archive entry in ZIP: \{path}"
      guard self.ebn.get(path) is Some(m) else { return self.fm(mm) }
      let mm = "WACZ archive byte size mismatch for \{path}"
      guard m.uncompressed_size == exp else { return self.fm(mm) }
      let mm = "missing verified LFH data offset for WACZ archive: \{path}"
      guard self.vedo.contains(path) else { return self.fm(mm) }
      let hr = json_get_string(ro, "hash")
      let mm = "WACZ archive missing valid sha256/md5 hash for \{path}"
      guard hr is Some(h) && valid_hash(h) else { return self.fm(mm) }
      aps.push(path)
      self.vas[path] = m.uncompressed_size
    } else {
      let mm = "WACZ non-archive resource was not fetched: \{path}"
      guard self.ff.get(path) is Some(data) else { return self.fm(mm) }
      let mm = "WACZ resource byte size mismatch for \{path}"
      guard data.length().to_int64() == exp else { return self.fm(mm) }
      let hr = json_get_string(ro, "hash")
      let m = "WACZ resource missing hash for \{path}"
      guard hr is Some(h) else { return self.fm(m) }
      let ok = wacz_hash_matches(h, data)
      guard ok else { return self.fm(wacz_hash_mismatch_message(h, path)) }
      if path.has_prefix("indexes/") {
        ips.push(path)
        let lp = ascii_lower_str(path)
        let rem = self.lim.max_total_index_bytes.to_int64() - cum_idx
        let mm = "cumulative uncompressed WACZ index bytes exceed max_total_index_bytes limit (\{self.lim.max_total_index_bytes.to_string()})"
        guard rem >= 0L else { return self.fm(mm) }
        let is_cdx = lp.has_suffix(".cdx") || lp.has_suffix(".cdxj")
        let is_gz = lp.has_suffix(".cdx.gz") || lp.has_suffix(".cdxj.gz")
        let raw_opt : Bytes? = if is_cdx {
          Some(data)
        } else if is_gz {
          let r = @gzip.decompress(data, max_output_bytes=rem.to_int())
          let m = "failed decompressing WACZ index \{path}: "
          guard r is Ok(plain) else { return self.fm(em(m, r)) }
          Some(plain)
        } else {
          None
        }
        let dl = data.length().to_int64()
        let il = raw_opt.map(b => b.length().to_int64()).unwrap_or(dl)
        guard il <= rem else { return self.fm(mm) }
        cum_idx += il
        if raw_opt is Some(ib) {
          let r = dec_utf8(ib, "WACZ index \{path}")
          guard r is Ok(s) else { return self.fs(r.unwrap_err()) }
          itx.push(s)
        }
      } else if path == "pages/pages.jsonl" {
        has_pjl = true
        let r = dec_utf8(data, "pages/pages.jsonl")
        guard r is Ok(ps) else { return self.fs(r.unwrap_err()) }
        pjl = ps
        let mut ln = 0
        for rl in ps.split("\n") {
          let line = rl.trim().to_owned()
          guard !line.is_empty() else { continue }
          let m = "invalid JSON in pages/pages.jsonl line \{ln.to_string()}"
          let jv = @json.parse(line) catch { _ => return self.fm(m) }
          let m = "pages/pages.jsonl line \{ln.to_string()} must be a JSON object"
          guard jv is Object(jo) else { return self.fm(m) }
          if ln == 0 {
            let m = "pages/pages.jsonl header missing format=json-pages-1.0"
            let ok = json_get_string(jo, "format") == Some("json-pages-1.0")
            guard ok else { return self.fm(m) }
          } else {
            let ur = json_get_string(jo, "url")
            let tr = json_get_string(jo, "ts")
            let m = "pages/pages.jsonl entry missing non-empty url/ts at line \{ln.to_string()}"
            guard ur is Some(u) && !u.trim().is_empty() else {
              return self.fm(m)
            }
            guard tr is Some(t) && !t.trim().is_empty() else {
              return self.fm(m)
            }
            pages.push({
              url: u.trim().to_owned(),
              ts: t.trim().to_owned(),
              title: json_get_string(jo, "title"),
            })
          }
          ln += 1
        }
        let mm = "pages/pages.jsonl must contain header line"
        guard ln > 0 else { return self.fm(mm) }
      }
    }
  }
  for e in self.es.filter(e => !acc.contains(e.name)) {
    let mm = "unlisted file in WACZ ZIP not accounted for in datapackage.json: \{e.name}"
    guard is_empty_dir(e) else { return self.fm(mm) }
  }
  if self.es.length() > 1 {
    let cdo = self.cdo()
    let spans : Array[(Int64, Int64, String)] = []
    for e in self.es.filter(e => !is_empty_dir(e)) {
      let nb = @utf8.encode(e.name).length().to_int64()
      let ae = self.vedo.get(e.name).unwrap_or(e.local_header_offset + 30L + nb) +
        e.compressed_size
      let mm = "verified ZIP entry data exceeds Central Directory boundary: \{e.name}"
      guard cdo < 0L || ae <= cdo else { return self.fm(mm) }
      spans.push((e.local_header_offset, ae, e.name))
    }
    if spans.length() > 1 {
      spans.sort_by(fn(a, b) { a.0.compare(b.0) })
      for i in 1..<spans.length() {
        let p = spans[i - 1]
        let c = spans[i]
        let mm = "overlapping ZIP entries detected after LFH verification (\{p.2} \{p.0.to_string()}..\{p.1.to_string()} overlaps \{c.2} \{c.0.to_string()}..\{c.1.to_string()})"
        guard p.1 <= c.0 else { return self.fm(mm) }
      }
    }
  }
  let mm = "WACZ datapackage has no archive/ resources"
  guard !aps.is_empty() else { return self.fm(mm) }
  let mm = "WACZ datapackage has no valid CDX/CDXJ index resources"
  guard !ips.is_empty() && !itx.is_empty() else { return self.fm(mm) }
  let mm = "WACZ datapackage missing required pages/pages.jsonl resource"
  guard has_pjl else { return self.fm(mm) }
  let pc : Array[@cdxj.CdxjEntry] = []
  for body in itx {
    for rl in body.split("\n") {
      let line = rl.trim().to_owned()
      guard !line.is_empty() && !line.has_prefix("!") else { continue }
      let r = @cdxj.parse_line(line)
      let m = "invalid CDXJ line in WACZ index: "
      guard r is Ok(entry) else { return self.fm(em(m, r)) }
      let mm = "CDXJ line missing filename"
      guard !entry.filename.is_empty() else { return self.fm(mm) }
      let mm = "CDXJ filename must be a safe bare basename without path prefix: \{entry.filename}"
      guard is_safe_bare_filename(entry.filename) else { return self.fm(mm) }
      let te = "archive/" + entry.filename
      let mm = "CDXJ filename references archive not declared in datapackage.json: \{te}"
      guard self.vas.get(te) is Some(sz) else { return self.fm(mm) }
      let mm = "CDXJ range offset/length must satisfy offset >= 0 and length > 0 for \{te}"
      guard entry.offset >= 0L && entry.length > 0L else { return self.fm(mm) }
      let m = "CDXJ range out of bounds for \{te}: offset=\{entry.offset.to_string()} length=\{entry.length.to_string()} archive_size=\{sz.to_string()}"
      let ok = entry.offset <= sz && entry.length <= sz - entry.offset
      guard ok else { return self.fm(m) }
      pc.push(entry)
    }
  }
  let ci = @cdxj.CdxjIndex::from_entries(pc)
  self.ci = Some(ci)
  let ri : WaczRemoteIndex = {
    wacz_version: wv,
    title,
    entry_count: self.es.length(),
    archive_paths: aps,
    index_paths: ips,
    pages,
    cdxj_entries: ci.entries(),
    datapackage_json: dpj,
    datapackage_digest_json: ddj,
    pages_jsonl: pjl,
    stats: self.stats(),
  }
  self.ff.clear()
  self.fmb = 0L
  self.fmw = 0L
  self.ri = Some(ri)
  self.ph = RD
  Ok(())
}

///|
fn WaczRemoteSession::plan_retry(
  self : WaczRemoteSession,
  path : String,
  start : Int64,
  end_excl : Int64,
) -> Result[@zip.ByteRange, PipelineError] {
  let r = @zip.ByteRange::new(start, end_excl - 1L)
  guard r is Ok(x) else {
    return self.fm(
      "failed planning LFH extra-field retry range for \{path}: \{Debug::to_repr(r.unwrap_err()).to_string()}",
    )
  }
  Ok(x)
}

///|
fn WaczRemoteSession::sched_retry(
  self : WaczRemoteSession,
  tag : String,
  path : String,
  req : RemoteRangeRequest,
  rr : @zip.ByteRange,
  mt : Int64,
) -> Result[Unit, PipelineError] {
  let mm = "remote WACZ manifest/LFH request count with retry for \{path} exceeds max_manifest_requests limit (\{self.lim.max_manifest_requests.to_string()})"
  guard self.pmn < self.lim.max_manifest_requests else { return self.fm(mm) }
  let mm = "LFH extra-field retry range for \{path} (\{rr.length().to_string()} bytes) exceeds max_manifest_bytes limit (\{self.lim.max_manifest_bytes.to_string()})"
  guard rr.length() <= self.lim.max_manifest_bytes else { return self.fm(mm) }
  let mm = "cumulative remote WACZ manifest/LFH wire bytes with retry for \{path} exceed total_manifest_bytes limit (\{mt.to_string()})"
  guard rr.length() <= mt - self.pmw else { return self.fm(mm) }
  self.pmw += rr.length()
  self.pmn += 1
  let rq : RemoteRangeRequest = { tag, range: rr, purpose: req.purpose, }
  self.tmt[tag] = true
  self.pmt[tag] = rq
  self.pmr = self.pmr.map(r => if r.tag == tag { rq } else { r })
  if !self.mrc {
    self.rt += 1
    self.mrc = true
  }
  Ok(())
}

///|
pub fn WaczRemoteSession::supply_range(
  self : WaczRemoteSession,
  tag : String,
  range_start : Int64,
  data : BytesView,
) -> Result[Unit, PipelineError] {
  let mrd = "WACZ remote session is already Ready; use supply_replay_range for replay fetches"
  let dl = data.length().to_int64()
  match self.ph {
    FS(e) => Err(e)
    RD => rf(mrd)
    AT => {
      let m = "expected range tag \"tail\" in AwaitTail phase, got \"\{tag}\""
      guard tag == "tail" else { return Err(WaczError(m)) }
      let mm = "tail range_start mismatch: expected \{self.tr.start.to_string()}, got \{range_start.to_string()}"
      guard range_start == self.tr.start else { return self.fm(mm) }
      let m = "tail range byte length mismatch: expected \{self.tr.length().to_string()}, got \{data.length().to_string()}"
      guard dl == self.tr.length() else { return self.fm(m) }
      self.fb += dl
      self.rc += 1
      self.rt += 1
      let r = @zip.parse_remote_eocd(self.tot, range_start, data)
      let m = "failed to parse remote WACZ ZIP EOCD: "
      guard r is Ok(plan) else { return self.fm(em(m, r)) }
      let mm = "ZIP Central Directory size (\{plan.cd_size.to_string()} bytes) exceeds max_cd_bytes limit (\{self.lim.max_cd_bytes.to_string()})"
      guard plan.cd_size <= self.lim.max_cd_bytes else { return self.fm(mm) }
      self.dp = Some(plan)
      if plan.cd_in_tail {
        let rs = plan.cd_offset - range_start
        let dl = dl
        let m = "ZIP Central Directory slice exceeds fetched tail window"
        let ok = rs >= 0L && plan.cd_size >= 0L && rs <= dl
        guard ok && plan.cd_size <= dl - rs else { return self.fm(m) }
        let a = rs.to_int()
        let b = (rs + plan.cd_size).to_int()
        self.on_cd(data[a:b], plan)
      } else {
        self.ph = AC
        Ok(())
      }
    }
    AC => {
      let m = "expected range tag \"cd\" in AwaitCd phase, got \"\{tag}\""
      guard tag == "cd" else { return Err(WaczError(m)) }
      let mm = "internal error: missing ZIP directory plan in AwaitCd"
      guard self.dp is Some(plan) else { return self.fm(mm) }
      let mm = "Central Directory range_start mismatch: expected \{plan.cd_range.start.to_string()}, got \{range_start.to_string()}"
      guard range_start == plan.cd_range.start else { return self.fm(mm) }
      let m = "Central Directory byte length mismatch: expected \{plan.cd_range.length().to_string()}, got \{data.length().to_string()}"
      guard dl == plan.cd_range.length() else { return self.fm(m) }
      self.fb += dl
      self.rc += 1
      self.rt += 1
      self.on_cd(data, plan)
    }
    AM => {
      let m = "unexpected range tag in AwaitManifests phase: \{tag}"
      guard self.pmt.get(tag) is Some(req) else { return Err(WaczError(m)) }
      let mm = "duplicate range supplied for tag: \{tag}"
      guard !self.rmt.contains(tag) else { return Err(WaczError(mm)) }
      let m = "range mismatch for \{tag}: expected start=\{req.range.start.to_string()} len=\{req.range.length().to_string()}, got start=\{range_start.to_string()} len=\{data.length().to_string()}"
      let ok = range_start == req.range.start && dl == req.range.length()
      guard ok else { return self.fm(m) }
      self.fb += dl
      self.rc += 1
      let mtw = self.max_tm()
      let m = "cumulative fetched remote WACZ manifest/LFH wire bytes exceed total_manifest_bytes limit (\{mtw.to_string()})"
      guard dl <= mtw - self.fmw else { return self.fm(m) }
      self.fmw += dl
      let cdo = self.cdo()
      if tag.has_prefix("file:") {
        let path = tag[5:tag.length()].to_owned()
        let mm = "missing ZIP entry metadata for \{path}"
        guard self.ebn.get(path) is Some(meta) else { return self.fm(mm) }
        let mt = self.max_tm()
        let rem = mt - self.fmb
        let mm = "cumulative fetched remote WACZ manifest/index bytes exceed total_manifest_bytes limit (\{mt.to_string()})"
        guard rem >= 0L else { return self.fm(mm) }
        let mi = self.lim.max_total_index_bytes.to_int64()
        let eff = if rem < mi { rem } else { mi }
        let emo = if eff > 2147483647L { 2147483647 } else { eff.to_int() }
        let r = @zip.extract_from_lfh_window(
          meta,
          range_start,
          data,
          max_output_bytes=emo,
          cd_offset=cdo,
        )
        match r {
          Ok((plain, voff)) => {
            let m = "cumulative fetched remote WACZ manifest/index bytes exceed total_manifest_bytes limit (\{mt.to_string()})"
            let ok = plain.length().to_int64() <= mt - self.fmb
            guard ok else { return self.fm(m) }
            self.fmb += plain.length().to_int64()
            self.ff[path] = plain
            self.vedo[path] = voff
          }
          Err(@zip.TruncatedEntry(_)) if !self.tmt.contains(tag) => {
            let vdo : Int64? = match
              @zip.parse_lfh_data_offset(meta, data, cd_offset=cdo) {
              Ok(off) => Some(off)
              Err(@zip.TruncatedEntry(_)) => {
                let maxl = 9223372036854775807L - meta.local_header_offset
                lfh_hdr_len(meta, data)
                .filter(hl => hl <= maxl)
                .map(hl => meta.local_header_offset + hl)
              }
              Err(e) =>
                return self.fm(
                  "failed extracting remote WACZ entry \{path}: \{Debug::to_repr(e).to_string()}",
                )
            }
            let mm = "failed extracting remote WACZ entry \{path}: truncated LFH window"
            guard vdo is Some(voff) else { return self.fm(mm) }
            let fe = range_start + dl
            let ub = if cdo >= 0L && cdo < self.tot { cdo } else { self.tot }
            let ok = voff <= ub && meta.compressed_size <= ub - voff
            guard ok else { return self.fm(mm) }
            let ne = voff + meta.compressed_size
            guard ne > fe else { return self.fm(mm) }
            let rr = self.plan_retry(path, meta.local_header_offset, ne)
            guard rr is Ok(x) else { return Err(rr.unwrap_err()) }
            return self.sched_retry(tag, path, req, x, mt)
          }
          Err(e) =>
            return self.fm(
              "failed extracting remote WACZ entry \{path}: \{Debug::to_repr(e).to_string()}",
            )
        }
      } else if tag.has_prefix("lfh:") {
        let path = tag[4:tag.length()].to_owned()
        let mm = "missing ZIP entry metadata for \{path}"
        guard self.ebn.get(path) is Some(meta) else { return self.fm(mm) }
        let r = @zip.parse_lfh_data_offset(meta, data, cd_offset=cdo)
        guard r is Ok(voff) else {
          let e = r.unwrap_err()
          let m = "failed verifying LFH for WACZ archive \{path}: \{Debug::to_repr(e).to_string()}"
          guard e is @zip.TruncatedEntry(_) && !self.tmt.contains(tag) else {
            return self.fm(m)
          }
          let m = "failed verifying LFH for WACZ archive \{path}: truncated LFH header"
          guard lfh_hdr_len(meta, data) is Some(hl) &&
            hl <= 9223372036854775807L - meta.local_header_offset else {
            return self.fm(m)
          }
          let fe = range_start + dl
          let ne = meta.local_header_offset + hl
          let ub = if cdo >= 0L && cdo < self.tot { cdo } else { self.tot }
          let m = "failed verifying LFH for WACZ archive \{path}: truncated ZIP64/LFH extra field"
          let ok = ne > fe && ne <= ub && meta.compressed_size <= ub - ne
          guard ok else { return self.fm(m) }
          let rr = self.plan_retry(path, meta.local_header_offset, ne)
          guard rr is Ok(x) else { return Err(rr.unwrap_err()) }
          return self.sched_retry(tag, path, req, x, self.max_tm())
        }
        let co = self.cdo()
        let m = "verified LFH data offset places archive \{path} past Central Directory"
        let ok = co < 0L || (voff <= co && meta.compressed_size <= co - voff)
        guard ok else { return self.fm(m) }
        self.vedo[path] = voff
      } else {
        return self.fm("internal error: unrecognized manifest tag \{tag}")
      }
      self.rmt[tag] = true
      self.rem -= 1
      let _ = if self.rem == 0 { self.rt += 1 }
      guard self.rem != 0 else { return self.build_idx() }
      Ok(())
    }
  }
}

///|
pub fn WaczRemoteSession::lookup_prefix(
  self : WaczRemoteSession,
  prefix : String,
) -> Array[@cdxj.CdxjEntry] {
  guard self.ci is Some(idx) else { return [] }
  let clean = prefix.trim().to_owned()
  guard !clean.is_empty() else { return idx.entries() }
  let lower = ascii_lower_str(clean)
  if ["http://", "https://", "ftp://"].any(p => lower.has_prefix(p)) {
    let sr = @surt.to_surt(clean)
    let found = sr
      .map(s => idx.lookup_prefix(s))
      .unwrap_or(idx.lookup_prefix(clean))
    guard !(!found.is_empty()) else { return found }
    idx.entries().filter(e => ascii_lower_str(e.url).has_prefix(lower))
  } else {
    idx.lookup_prefix(clean)
  }
}

///|
pub fn WaczRemoteSession::lookup_closest(
  self : WaczRemoteSession,
  url : String,
  timestamp : String,
) -> @cdxj.CdxjEntry? {
  guard self.ci is Some(idx) else { return None }
  let nts = norm_ts(timestamp)
  let ex = idx.lookup_exact(url)
  if !ex.is_empty() {
    pick_closest(ex, nts)
  } else {
    closest_by_url(idx.entries(), url, nts)
  }
}

///|
pub fn WaczRemoteSession::cancel_pending_replay(
  self : WaczRemoteSession,
) -> Unit {
  self.pr = None
}

///|
fn WaczRemoteSession::ensure_ready(
  self : WaczRemoteSession,
) -> Result[Unit, PipelineError] {
  let _ = if self.ph is FS(e) { return Err(e) }
  let m = "WACZ remote session index is not ready yet"
  guard self.ph is RD else { return rf(m) }
  let mm = "a replay range request is already in flight; supply or cancel it before starting another"
  guard self.pr is None else { return rf(mm) }
  Ok(())
}

///|
pub fn WaczRemoteSession::request_replay(
  self : WaczRemoteSession,
  url : String,
  timestamp : String,
) -> Result[RemoteRangeRequest, PipelineError] {
  let er = self.ensure_ready()
  guard er is Ok(_) else { return Err(er.unwrap_err()) }
  match self.lookup_closest(url, timestamp) {
    Some(e) => self.request_replay_entry(e)
    None => rf("no CDXJ capture found for URL: \{url}")
  }
}

///|
pub fn WaczRemoteSession::request_replay_entry(
  self : WaczRemoteSession,
  entry : @cdxj.CdxjEntry,
) -> Result[RemoteRangeRequest, PipelineError] {
  let er = self.ensure_ready()
  guard er is Ok(_) else { return Err(er.unwrap_err()) }
  let mm = "WACZ remote session CDXJ index is not ready"
  guard self.ci is Some(idx) else { return rf(mm) }
  let mut ve : @cdxj.CdxjEntry? = None
  for c in idx.lookup_prefix(entry.surt) {
    guard !(c.surt != entry.surt) else { break }
    if c.timestamp == entry.timestamp &&
      c.filename == entry.filename &&
      c.offset == entry.offset &&
      c.length == entry.length {
      if c == entry {
        ve = Some(c)
        break
      } else if ve is None {
        ve = Some(c)
      }
    }
  }
  let mm = "CDXJ entry does not exist in verified remote WACZ index"
  guard ve is Some(v) else { return rf(mm) }
  let mm = "CDXJ replay member length (\{v.length.to_string()} bytes) exceeds max_replay_compressed_bytes limit (\{self.lim.max_replay_compressed_bytes.to_string()})"
  guard v.length <= self.lim.max_replay_compressed_bytes else { return rf(mm) }
  let mm = "CDXJ entry has unsafe archive filename: \{v.filename}"
  guard is_safe_bare_filename(v.filename) else { return rf(mm) }
  let ap = "archive/" + v.filename
  let mm = "CDXJ entry references undeclared WACZ archive: \{ap}"
  guard self.vas.contains(ap) else { return rf(mm) }
  let mm = "missing ZIP entry metadata for archive: \{ap}"
  guard self.ebn.get(ap) is Some(meta) else { return rf(mm) }
  let mm = "remote HTTP 206 member replay requires PKWARE STORE (method=0) archive, but \{ap} uses compression method \{meta.compression_method.to_string()}"
  guard meta.compression_method == 0 else { return rf(mm) }
  let mm = "missing verified LFH data offset for archive: \{ap}"
  guard self.vedo.get(ap) is Some(vdo) else { return rf(mm) }
  let cdo = self.cdo()
  let r = @zip.plan_store_member_range(
    meta,
    vdo,
    v.offset,
    v.length,
    cd_offset=cdo,
  )
  let m = "failed to plan HTTP 206 replay range for \{ap}: "
  guard r is Ok(range) else { return rf(em(m, r)) }
  self.pr = Some({ e: v, p: ap, r: range, })
  let purpose = "Single WARC member HTTP 206 fetch: " + v.url
  Ok({ tag: "replay", range, purpose, })
}

///|
fn chk_bd(
  rec : @codec.WarcRecord,
  path : String,
) -> Result[Bool, PipelineError] {
  guard rec.header.block_digest() is Some(bd) else { return Ok(false) }
  let r = @digest.verify_warc_digest(bd, rec.payload[:])
  let _ = if r is Ok(true) { return Ok(true) }
  let m = "remote replay cryptographic digest mismatch: WARC-Block-Digest failed for \{path}"
  let _ = if r is Ok(false) { return rf(m) }
  let m2 = "remote replay unsupported WARC-Block-Digest algorithm: "
  let _ = if r is Err(@digest.InvalidAlgorithm(m)) { return rf(m2 + m) }
  let e = r.unwrap_err()
  rf(
    "remote replay cryptographic digest mismatch: invalid WARC-Block-Digest (\{Debug::to_repr(e).to_string()})",
  )
}

///|
fn chk_status(
  exp : Int32?,
  act : Int32,
  path : String,
) -> Result[Unit, PipelineError] {
  match exp {
    Some(e) if act != e =>
      rf(
        "remote replay HTTP status mismatch: expected \{e.to_string()}, got \{act.to_string()} for \{path}",
      )
    _ => Ok(())
  }
}

///|
fn chk_non_http(
  exp : Int32?,
  kind : String,
  path : String,
) -> Result[Unit, PipelineError] {
  exp
  .map(e => {
    rf(
      "remote replay HTTP status mismatch: expected \{e.to_string()}, got non-HTTP \{kind} for \{path}",
    )
  })
  .unwrap_or(Ok(()))
}

///|
fn apply_http_meta(
  resp : @http_payload.HttpResponse,
  rwm : String?,
  wm : String?,
  em : String?,
  path : String,
  rev : Bool,
) -> Result[(Int32, String?, String), PipelineError] {
  let cm = resp.content_type_mime()
  let ahm = if cm is Some(_) { cm } else { rwm }
  let vr = ver_mime(em, ahm, path, rev~)
  guard vr is Ok(_) else { return Err(vr.unwrap_err()) }
  let mime = if cm is Some(_) { cm } else { wm }
  let sb = StringBuilder()
  sb.write_string(resp.version + " " + resp.status_code.to_string())
  let _ = if !resp.reason.is_empty() { sb.write_string(" " + resp.reason) }
  resp.headers.each(p => sb.write_string("\r\n" + p.0 + ": " + p.1))
  Ok((resp.status_code, mime, sb.to_string()))
}

///|
fn vd(nd : String, d : BytesView) -> Bool {
  @digest.verify_warc_digest(nd, d) == Ok(true)
}

///|
pub fn WaczRemoteSession::supply_replay_range(
  self : WaczRemoteSession,
  data : BytesView,
) -> Result[WaczRemoteReplay, PipelineError] {
  let mm = "no pending replay range request; call request_replay or request_replay_entry first"
  guard self.pr is Some(p) else { return rf(mm) }
  self.pr = None
  let dl = data.length().to_int64()
  let mm = "replay range byte length mismatch for \{p.p}: expected \{p.r.length().to_string()} bytes, got \{data.length().to_string()}"
  guard dl == p.r.length() else { return rf(mm) }
  let m = "replay range slice (\{data.length().to_string()} bytes) exceeds max_replay_compressed_bytes limit (\{self.lim.max_replay_compressed_bytes.to_string()})"
  guard dl <= self.lim.max_replay_compressed_bytes else { return rf(m) }
  self.fb += dl
  self.rc += 1
  self.rt += 1
  let is_gz = ascii_lower_str(p.p).has_suffix(".gz")
  let magic = has_gz_magic(data)
  let mm = "replay range slice for .gz archive lacks RFC 1952 gzip magic bytes: \{p.p}"
  guard !is_gz || magic else { return rf(mm) }
  let mu = self.lim.max_replay_uncompressed_bytes
  let rl = { ..@codec.ReaderLimits::default(), max_payload_bytes: mu, }
  let recs = if magic {
    let plain = match
      @gzip.try_decompress_member(data, max_member_output_bytes=mu) {
      @gzip.Parsed(m, np) => {
        let mm = "remote .warc.gz replay slice contains trailing bytes or multiple gzip members (\{np.to_string()} != \{data.length().to_string()}): \{p.p}"
        guard np == data.length() else { return rf(mm) }
        m.uncompressed
      }
      @gzip.NeedMoreInput =>
        return rf(
          "truncated RFC 1952 gzip member in remote replay slice: \{p.p}",
        )
      @gzip.Failed(e) =>
        return rf(
          "failed decompressing remote .warc.gz replay member: \{Debug::to_repr(e).to_string()}",
        )
    }
    let r = @codec.parse_all(plain[:], limits=rl)
    let m = "failed parsing remote .warc.gz replay member: "
    guard r is Ok(x) else { return rf(em(m, r)) }
    x
  } else {
    let mm = "replay range slice for plain .warc archive does not begin with WARC/: \{p.p}"
    guard starts_with_warc_magic(data) else { return rf(mm) }
    let m = "remote plain WARC replay slice (\{data.length().to_string()} bytes) exceeds max_replay_uncompressed_bytes limit (\{self.lim.max_replay_uncompressed_bytes.to_string()})"
    guard data.length() <= mu else { return rf(m) }
    let r = @codec.parse_all(data, limits=rl)
    match r {
      Ok(x) => x
      Err(@codec.UnexpectedEof(m)) if m.contains("missing trailing") => {
        let padded = data.to_owned() + b"\r\n\r\n"
        let r2 = @codec.parse_all(padded[:], limits=rl)
        let m = "failed parsing remote plain WARC replay member: "
        let m2 = "failed parsing remote plain WARC replay member after trailing-separator padding: unexpected record count"
        guard r2 is Ok(x) && x.length() == 1 && x[0].record_length == dl + 4L else {
          let _ = if r2 is Ok(_) { return rf(m2) }
          return rf(em(m, r2))
        }
        x
      }
      Err(e) =>
        return rf(
          "failed parsing remote plain WARC replay member: \{Debug::to_repr(e).to_string()}",
        )
    }
  }
  let mm = "remote replay range must decode to exactly 1 WARC record, got \{recs.length().to_string()} for \{p.p}"
  guard recs.length() == 1 else { return rf(mm) }
  let rec = recs[0]
  let mm = "remote replay WARC record missing WARC-Type header: \{p.p}"
  guard rec.header.warc_type() is Some(wt) else { return rf(mm) }
  let ewt = ascii_lower_str(p.e.warc_type.trim().to_owned())
  let ats = ascii_lower_str(wt.to_wire_string())
  let is_res = wt == @header.Resource || wt == @header.Conversion
  let tc = ats == ewt || (ewt == "response" && p.e.status is None && is_res)
  let mm = "remote replay WARC-Type mismatch: expected \{p.e.warc_type}, got \{wt.to_wire_string()}"
  guard tc else { return rf(mm) }
  let ur = rec.header.target_uri()
  let m = "remote replay WARC record missing WARC-Target-URI header: \{p.p}"
  guard ur is Some(u) && !u.trim().is_empty() else { return rf(m) }
  let au = u.trim().to_owned()
  let um = au == p.e.url ||
    @surt.uris_equivalent(au, p.e.url) ||
    @surt.to_surt(au) == Ok(p.e.surt)
  let mm = "remote replay WARC-Target-URI mismatch: expected \{p.e.url}, got \{au}"
  guard um else { return rf(mm) }
  let dr = rec.header.warc_date()
  let m = "remote replay WARC record missing WARC-Date header: \{p.p}"
  guard dr is Some(d) else { return rf(m) }
  let tr = normalize_timestamp(d)
  let m = "remote replay WARC record has invalid WARC-Date: \{d}"
  guard tr is Some(at) else { return rf(m) }
  let et = norm_ts(p.e.timestamp)
  let mm = "remote replay WARC-Date timestamp mismatch: expected \{et}, got \{at}"
  guard at == et else { return rf(mm) }
  let br = chk_bd(rec, p.p)
  guard br is Ok(bdv) else { return Err(br.unwrap_err()) }
  let seg = rec.header.segment_number() is Some(_) ||
    rec.header.get("WARC-Segment-Number") is Some(_) ||
    rec.header.segment_origin_id() is Some(_) ||
    wt == @header.Continuation
  let mm = "remote replay rejects segmented WARC record (WARC-Segment-Number): cannot cryptographically verify un-reassembled segment for \{p.p}"
  guard !seg else { return rf(mm) }
  let trunc = is_truncated_header(rec.header)
  let mm = "remote replay cryptographic digest mismatch: truncated WARC record requires verified WARC-Block-Digest for \{p.p}"
  guard !trunc || bdv else { return rf(mm) }
  let cdr = p.e.digest
  let m = "remote replay cryptographic digest missing: CDXJ entry lacks authenticated digest anchor for \{p.p}"
  guard cdr is Some(cd) && !cd.trim().is_empty() else { return rf(m) }
  let nd = norm_dig(cd)
  let rwm = rec.header.content_type().bind(strip_mime_params)
  let wm = if rwm is Some(_) { rwm } else { p.e.mime }
  let mut hs : Int32? = None
  let mut mime : String? = wm
  let mut hht = ""
  let mut bb = rec.payload
  match wt {
    @header.Response if is_http_media_type(rec.header, default_when_absent=true) => {
      let r = @http_payload.parse_http_response(rec.payload)
      let m = "failed parsing HTTP response in remote replay: "
      guard r is Ok(resp) else { return rf(em(m, r)) }
      let sr = chk_status(p.e.status, resp.status_code, p.p)
      guard sr is Ok(_) else { return Err(sr.unwrap_err()) }
      let mr = apply_http_meta(resp, rwm, wm, p.e.mime, p.p, false)
      guard mr is Ok((st, m, h)) else { return Err(mr.unwrap_err()) }
      hs = Some(st)
      mime = m
      hht = h
      let ent = if trunc || (resp.body.is_empty() && resp.is_chunked()) {
        @http_payload.extract_entity_body(resp).unwrap_or(resp.body)
      } else {
        let r2 = @http_payload.extract_entity_body(resp)
        let m = "failed decoding HTTP entity body for replay: "
        guard r2 is Ok(x) else { return rf(em(m, r2)) }
        x
      }
      let pr = ver_pd(rec.header, ent[:], trunc, p.p, raw=resp.body[:])
      guard pr is Ok(_) else { return Err(pr.unwrap_err()) }
      let cme = vd(nd, ent[:])
      let cmr = vd(nd, resp.body[:])
      let pm = vd(nd, rec.payload[:])
      let dok = if trunc {
        bdv && (cme || pm)
      } else {
        cme ||
        cmr ||
        (
          rec.header.payload_digest() is None &&
          rec.header.block_digest() is Some(bd) &&
          bdv &&
          dig_eq(bd, nd) &&
          pm
        )
      }
      let mm = "remote replay cryptographic digest mismatch against CDXJ digest for \{p.p}"
      guard dok else { return rf(mm) }
      let mut re = ent
      let _ = if !trunc && !resp.is_chunked() && !cme && cmr { re = resp.body }
      let gz = !re.is_empty() &&
        remote_has_gzip_content_encoding(resp.headers) &&
        has_gz_magic(re)
      bb = if gz {
        let mg = self.lim.max_http_gzip_bytes
        let r3 = @gzip.decompress(re[:], max_output_bytes=mg)
        let m = "failed decompressing HTTP Content-Encoding: gzip replay body: "
        guard r3 is Ok(plain) else { return rf(em(m, r3)) }
        plain
      } else {
        re
      }
    }
    @header.Revisit => {
      let vr = rec.header.payload_digest().map(val_dig_hdr).unwrap_or(Ok(()))
      guard vr is Ok(_) else { return Err(pd_err(vr.unwrap_err())) }
      let prf = rec.header.get("WARC-Profile")
      let m = "remote replay revisit record missing required WARC-Profile header for \{p.p}"
      guard prf is Some(x) && !x.trim().is_empty() else { return rf(m) }
      let m = "remote replay cryptographic digest mismatch: truncated revisit record does not match CDXJ digest for \{p.p}"
      guard !trunc || vd(nd, rec.payload[:]) else { return rf(m) }
      let rok = rec.header
        .payload_digest()
        .map(pd => dig_eq(pd, cd))
        .unwrap_or(false) ||
        rec.header
        .block_digest()
        .map(bd => bdv && dig_eq(bd, cd))
        .unwrap_or(false)
      let mm = "remote replay cryptographic digest mismatch against CDXJ revisit digest for \{p.p}"
      guard rok else { return rf(mm) }
      let r = @http_payload.parse_http_response(rec.payload)
      if r is Ok(resp) {
        let sr = chk_status(p.e.status, resp.status_code, p.p)
        guard sr is Ok(_) else { return Err(sr.unwrap_err()) }
        let mr = apply_http_meta(resp, rwm, wm, p.e.mime, p.p, true)
        guard mr is Ok((st, m, h)) else { return Err(mr.unwrap_err()) }
        hs = Some(st)
        mime = m
        hht = h
        let mm = "remote replay rejects revisit body injection: non-empty revisit body requires verified WARC-Block-Digest for \{p.p}"
        guard resp.body.is_empty() || bdv else { return rf(mm) }
        let bmc = vd(nd, resp.body[:]) ||
          vd(nd, rec.payload[:]) ||
          @http_payload.extract_entity_body(resp)
          .map(x => vd(nd, x[:]))
          .unwrap_or(false)
        let mm = "remote replay cryptographic digest mismatch: revisit non-empty body does not match CDXJ digest for \{p.p}"
        guard resp.body.is_empty() || bmc else { return rf(mm) }
        let mm = "remote replay cryptographic digest mismatch: revisit headers require verified WARC-Block-Digest for \{p.p}"
        guard !resp.body.is_empty() || rec.payload.is_empty() || bdv else {
          return rf(mm)
        }
        bb = resp.body
      } else {
        let nr = chk_non_http(p.e.status, "revisit payload", p.p)
        guard nr is Ok(_) else { return Err(nr.unwrap_err()) }
        let vr = ver_mime(p.e.mime, rwm, p.p, rev=true)
        guard vr is Ok(_) else { return Err(vr.unwrap_err()) }
        let mm = "remote replay rejects revisit body injection: non-empty revisit payload requires verified WARC-Block-Digest for \{p.p}"
        let m = "remote replay cryptographic digest mismatch: revisit non-empty payload does not match CDXJ digest for \{p.p}"
        let _ = if rec.payload.is_empty() { bb = b"" }
        guard rec.payload.is_empty() || bdv else { return rf(mm) }
        guard rec.payload.is_empty() || vd(nd, rec.payload[:]) else {
          return rf(m)
        }
      }
    }
    _ => {
      if wt == @header.Response {
        let nr = chk_non_http(p.e.status, "response", p.p)
        guard nr is Ok(_) else { return Err(nr.unwrap_err()) }
      }
      let vr = ver_mime(p.e.mime, rwm, p.p)
      guard vr is Ok(_) else { return Err(vr.unwrap_err()) }
      let pr = ver_pd(rec.header, rec.payload[:], trunc, p.p)
      guard pr is Ok(_) else { return Err(pr.unwrap_err()) }
      let m = "remote replay cryptographic digest mismatch against CDXJ digest for \{p.p}"
      guard vd(nd, rec.payload[:]) else { return rf(m) }
    }
  }
  let bt = @utf8.decode_lossy(bb)
  Ok({
    cdxj_entry: p.e,
    archive_path: p.p,
    range: p.r,
    record: rec,
    http_status: hs,
    mime,
    http_headers_text: hht,
    body_bytes: bb,
    body_text: bt,
    stats: self.stats(),
  })
}

///|
fn slice_bytes(
  raw : BytesView,
  r : @zip.ByteRange,
) -> Result[BytesView, PipelineError] {
  let tot = raw.length().to_int64()
  let m = "simulated HTTP 206 range out of bounds: \{r.start.to_string()}..\{r.end_inclusive.to_string()} (total=\{tot.to_string()})"
  let ok = r.start >= 0L && r.end_inclusive >= r.start && r.end_inclusive < tot
  guard ok else { return rf(m) }
  Ok(raw[r.start.to_int():(r.end_inclusive + 1L).to_int()])
}

///|
pub fn simulate_remote_wacz_replay(
  wacz_bytes : BytesView,
  url : String,
  timestamp : String,
  tail_bytes~ : Int64 = 65664L,
  limits~ : RemoteSessionLimits = RemoteSessionLimits::default(),
) -> Result[
  (WaczRemoteIndex, WaczRemoteReplay, Array[RemoteRangeRequest]),
  PipelineError,
] {
  let tot = wacz_bytes.length().to_int64()
  let r = WaczRemoteSession::new(tot, tail_bytes~, limits~)
  guard r is Ok(s) else { return Err(r.unwrap_err()) }
  let log : Array[RemoteRangeRequest] = []
  let mut rio : WaczRemoteIndex? = None
  let mut steps = 0
  while steps < 16 {
    steps += 1
    match s.next_step() {
      NeedRanges(reqs) => {
        let mm = "remote WACZ session emitted empty NeedRanges batch"
        guard !reqs.is_empty() else { return rf(mm) }
        for req in reqs {
          log.push(req)
          let sr = slice_bytes(wacz_bytes, req.range)
          guard sr is Ok(sl) else { return Err(sr.unwrap_err()) }
          let sr2 = s.supply_range(req.tag, req.range.start, sl)
          guard sr2 is Ok(_) else { return Err(sr2.unwrap_err()) }
        }
      }
      IndexReady(idx) => {
        rio = Some(idx)
        break
      }
      Failed(err) => return Err(err)
    }
  }
  let mm = "remote WACZ session did not reach IndexReady"
  guard rio is Some(index) else { return rf(mm) }
  let rr = s.request_replay(url, timestamp)
  guard rr is Ok(rq) else { return Err(rr.unwrap_err()) }
  log.push(rq)
  let sr = slice_bytes(wacz_bytes, rq.range)
  guard sr is Ok(sl) else { return Err(sr.unwrap_err()) }
  let rp = s.supply_replay_range(sl)
  guard rp is Ok(replay) else { return Err(rp.unwrap_err()) }
  Ok((index, replay, log))
}
