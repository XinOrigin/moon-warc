///|
#derive(Eq, Debug)
pub(all) enum CdxjError {
  InvalidLineFormat(String)
  InvalidJsonBlock(String)
  MissingJsonField(String)
}

///|
#derive(Eq, Debug)
pub(all) struct CdxjEntry {
  surt : String
  timestamp : String
  url : String
  mime : String?
  status : Int32?
  digest : String?
  length : Int64
  offset : Int64
  filename : String
  warc_type : String
}

///|
#derive(Eq, Debug)
struct CdxjIndex {
  entries : Array[CdxjEntry]
}

///|
pub fn CdxjIndex::length(self : CdxjIndex) -> Int32 {
  self.entries.length()
}

///|
pub fn CdxjIndex::is_empty(self : CdxjIndex) -> Bool {
  self.entries.is_empty()
}

///|
pub fn CdxjIndex::get(self : CdxjIndex, index : Int32) -> CdxjEntry? {
  self.entries.get(index)
}

///|
pub fn CdxjIndex::entries(self : CdxjIndex) -> Array[CdxjEntry] {
  self.entries.copy()
}

///|
fn strip_mime(ct : String) -> String? {
  let mime = ct.split(";").collect()[0].trim().to_owned()
  let _ = if mime.is_empty() { return None } else { () }
  Some(mime.to_lower())
}

///|
fn parse_i64(s : String) -> Int64? {
  let clean = s.trim().to_owned()
  let _ = if clean.is_empty() { return None } else { () }
  let mut acc = 0L
  for ch in clean {
    let c = ch.to_int()
    let _ = if c < 48 || c > 57 { return None } else { () }
    let digit = (c - 48).to_int64()
    if acc > 922337203685477580L || (acc == 922337203685477580L && digit > 7L) {
      return None
    }
    acc = acc * 10L + digit
  }
  Some(acc)
}

///|
fn ts_epoch(ts : String) -> Int64? {
  match @header.WarcDate::parse_cdxj_timestamp(ts) {
    Err(_) => None
    Ok(d) => {
      let y = (d.year - (d.month <= 2).to_int()).to_int64()
      let era = if y >= 0L { y / 400L } else { (y - 399L) / 400L }
      let yoe = y - era * 400L
      let adj_m = (d.month + 9) % 12
      let doy = (153L * adj_m.to_int64() + 2L) / 5L + d.day.to_int64() - 1L
      let doe = yoe * 365L + yoe / 4L - yoe / 100L + doy
      let days = era * 146097L + doe - 719468L
      Some(
        days * 86400L +
        d.hour.to_int64() * 3600L +
        d.minute.to_int64() * 60L +
        d.second.to_int64(),
      )
    }
  }
}

///|
pub fn from_record(
  record : @codec.WarcRecord,
  filename~ : String = "archive.warc",
) -> CdxjEntry? {
  let hdr = record.header
  let wt = hdr.warc_type()
  let _ = if wt is None { return None } else { () }
  let wt = wt.unwrap()
  let ok = wt is @header.Response ||
    wt is @header.Resource ||
    wt is @header.Revisit ||
    wt is @header.Conversion
  let _ = if !ok { return None } else { () }
  let url = hdr.target_uri()
  let _ = if url is None { return None } else { () }
  let url = url.unwrap()
  let surt_key = @surt.to_surt(url)
  let _ = if surt_key is Err(_) { return None } else { () }
  let surt_key = surt_key.unwrap()
  let timestamp = hdr
    .warc_date()
    .bind(fn(d) {
      @header.WarcDate::parse(d)
      .to_option()
      .map(fn(p) { p.to_cdxj_timestamp() })
    })
  let _ = if timestamp is None { return None } else { () }
  let timestamp = timestamp.unwrap()
  let resp = @http_payload.parse_http_response(record.payload).to_option()
  let (mime, status) = match wt {
    @header.Response =>
      resp
      .map(fn(r) { (r.content_type_mime(), Some(r.status_code)) })
      .unwrap_or((hdr.content_type().bind(strip_mime), None))
    @header.Revisit => (Some("warc/revisit"), resp.map(fn(r) { r.status_code }))
    _ => (hdr.content_type().bind(strip_mime), None)
  }
  let pd = hdr.payload_digest()
  let digest = if pd is None &&
    (wt is @header.Resource || wt is @header.Conversion) {
    hdr.block_digest()
  } else {
    pd
  }
  Some({
    surt: surt_key,
    timestamp,
    url,
    mime,
    status,
    digest,
    length: record.record_length,
    offset: record.offset,
    filename,
    warc_type: wt.to_wire_string(),
  })
}

///|
pub fn format_line(entry : CdxjEntry) -> String {
  let obj : Map[String, Json] = Map([
    ("url", Json::string(entry.url)),
    ("length", Json::string(entry.length.to_string())),
    ("offset", Json::string(entry.offset.to_string())),
    ("filename", Json::string(entry.filename)),
    ("warc-type", Json::string(entry.warc_type)),
  ])
  ignore(entry.mime.map(fn(m) { obj["mime"] = Json::string(m) }))
  ignore(
    entry.status.map(fn(s) { obj["status"] = Json::string(s.to_string()) }),
  )
  ignore(entry.digest.map(fn(d) { obj["digest"] = Json::string(d) }))
  let json_str = Json::object(obj).stringify(escape_slash=false)
  entry.surt + " " + entry.timestamp + " " + json_str
}

///|
fn j_str(obj : Map[String, Json], key : String) -> String? {
  match obj.get(key) {
    Some(Json::String(s)) => Some(s)
    _ => None
  }
}

///|
fn j_i64(v : Json) -> Int64? {
  match v {
    Json::String(s) => parse_i64(s)
    Json::Number(n, ..) =>
      if !(n >= 0.0 && n <= 9007199254740991.0 && n.floor() == n) {
        None
      } else {
        Some(n.to_int64())
      }
    _ => None
  }
}

///|
fn j_i64_field(
  obj : Map[String, Json],
  key : String,
) -> Result[Int64, CdxjError] {
  let v = obj.get(key)
  let _ = if v is None { return Err(MissingJsonField(key)) } else { () }
  let n = j_i64(v.unwrap())
  let msg = "invalid non-negative integer field '\{key}'"
  let _ = if n is None { return Err(InvalidJsonBlock(msg)) } else { () }
  Ok(n.unwrap())
}

///|
fn j_status(obj : Map[String, Json]) -> Result[Int32?, CdxjError] {
  let v = obj.get("status")
  let _ = if v is None || v is Some(Json::Null) { return Ok(None) } else { () }
  let n = j_i64(v.unwrap())
  let m1 = "invalid non-negative integer field 'status'"
  let _ = if n is None { return Err(InvalidJsonBlock(m1)) } else { () }
  let n = n.unwrap()
  let m2 = "overflowing integer field 'status'"
  let _ = if n > 2147483647L { return Err(InvalidJsonBlock(m2)) } else { () }
  Ok(Some(n.to_int()))
}

///|
pub fn parse_line(line_view : StringView) -> Result[CdxjEntry, CdxjError] {
  let line = line_view.trim().to_owned()
  let sp1 = line.split_once(" ")
  let _ = if sp1 is None { return Err(InvalidLineFormat(line)) } else { () }
  let (surt_v, rest1) = sp1.unwrap()
  let sp2 = rest1.trim_start().split_once(" ")
  let _ = if sp2 is None { return Err(InvalidLineFormat(line)) } else { () }
  let (ts_v, json_v) = sp2.unwrap()
  let sk = surt_v.to_owned()
  let ts = ts_v.to_owned()
  let bad_surt = sk.is_empty() ||
    sk.to_array().any(fn(ch) { ch.to_int() <= 32 || ch.to_int() == 127 })
  let _ = if bad_surt || ts.is_empty() || ts.has_prefix("{") {
    return Err(InvalidLineFormat(line))
  } else {
    ()
  }
  let jr = json_v.trim().to_owned()
  let pr = @json.parse(jr) catch { _ => return Err(InvalidJsonBlock(jr)) }
  let o = match pr {
    Json::Object(m) => m
    _ => return Err(InvalidJsonBlock(jr))
  }
  let url = j_str(o, "url")
  let _ = if url is None { return Err(MissingJsonField("url")) } else { () }
  let url = url.unwrap()
  let ln = j_i64_field(o, "length")
  let _ = if ln is Err(e) { return Err(e) } else { () }
  let ln = ln.unwrap()
  let off = j_i64_field(o, "offset")
  let _ = if off is Err(e) { return Err(e) } else { () }
  let off = off.unwrap()
  let st = j_status(o)
  let _ = if st is Err(e) { return Err(e) } else { () }
  let st = st.unwrap()
  let fname = j_str(o, "filename").unwrap_or("")
  let mi = j_str(o, "mime")
  let dwt = if mi is Some(m) && m.trim().to_lower() == "warc/revisit" {
    "revisit"
  } else {
    "response"
  }
  let wt = j_str(o, "warc-type").unwrap_or(dwt)
  let ts_ok = ts.length() >= 14 &&
    ts.length() <= 17 &&
    ts.to_array().all(fn(ch) { ch.to_int() >= 48 && ch.to_int() <= 57 }) &&
    @header.WarcDate::parse_cdxj_timestamp(ts[0:14]) is Ok(_)
  let _ = if !ts_ok { return Err(InvalidLineFormat(line)) } else { () }
  Ok({
    surt: sk,
    timestamp: ts,
    url,
    mime: mi,
    status: st,
    digest: j_str(o, "digest"),
    length: ln,
    offset: off,
    filename: fname,
    warc_type: wt,
  })
}

///|
fn cmp_entries(a : CdxjEntry, b : CdxjEntry) -> Int32 {
  let cs = a.surt.lexical_compare(b.surt)
  let _ = if cs != 0 { return cs } else { () }
  let ct = a.timestamp.lexical_compare(b.timestamp)
  let _ = if ct != 0 { return ct } else { () }
  let co = a.offset.compare(b.offset)
  let _ = if co != 0 { return co } else { () }
  let cw = a.warc_type.lexical_compare(b.warc_type)
  let _ = if cw != 0 { return cw } else { () }
  let cu = a.url.lexical_compare(b.url)
  let _ = if cu != 0 { return cu } else { () }
  match (a.digest, b.digest) {
    (Some(da), Some(db)) => da.lexical_compare(db)
    (None, Some(_)) => -1
    (Some(_), None) => 1
    (None, None) => 0
  }
}

///|
pub fn CdxjIndex::build(
  records : Array[@codec.WarcRecord],
  filename~ : String = "archive.warc",
) -> CdxjIndex {
  let entries = records.filter_map(fn(rec) { from_record(rec, filename~) })
  entries.sort_by(cmp_entries)
  { entries, }
}

///|
pub fn CdxjIndex::from_entries(entries : Array[CdxjEntry]) -> CdxjIndex {
  let copy = entries.copy()
  copy.sort_by(cmp_entries)
  { entries: copy, }
}

///|
pub fn CdxjIndex::format_all(self : CdxjIndex) -> String {
  self.entries.map(format_line).join("\n")
}

///|
fn lower_surt(entries : Array[CdxjEntry], target : String) -> Int32 {
  let mut lo = 0
  let mut hi = entries.length()
  while lo < hi {
    let mid = lo + (hi - lo) / 2
    if entries[mid].surt.lexical_compare(target) < 0 {
      lo = mid + 1
    } else {
      hi = mid
    }
  }
  lo
}

///|
pub fn CdxjIndex::lookup_exact(
  self : CdxjIndex,
  url : StringView,
) -> Array[CdxjEntry] {
  let key = @surt.to_surt(url)
  let _ = if key is Err(_) { return [] } else { () }
  let key = key.unwrap()
  let out : Array[CdxjEntry] = []
  let mut idx = lower_surt(self.entries, key)
  while idx < self.entries.length() && self.entries[idx].surt == key {
    out.push(self.entries[idx])
    idx = idx + 1
  }
  out
}

///|
pub fn CdxjIndex::lookup_prefix(
  self : CdxjIndex,
  surt_prefix : StringView,
) -> Array[CdxjEntry] {
  let prefix = surt_prefix.to_owned()
  let out : Array[CdxjEntry] = []
  let mut idx = lower_surt(self.entries, prefix)
  while idx < self.entries.length() && self.entries[idx].surt.has_prefix(prefix) {
    out.push(self.entries[idx])
    idx = idx + 1
  }
  out
}

///|
fn epoch_diff(ts : String, target : Int64) -> Int64 {
  ts_epoch(ts).map(fn(v) { (v - target).abs() }).unwrap_or(9223372036854775807L)
}

///|
pub fn CdxjIndex::lookup_closest(
  self : CdxjIndex,
  url : StringView,
  target_timestamp : StringView,
) -> CdxjEntry? {
  let ms = self.lookup_exact(url)
  let _ = if ms.is_empty() { return None } else { () }
  let ts = ts_epoch(target_timestamp.trim().to_owned())
  let _ = if ts is None { return Some(ms[0]) } else { () }
  let ts = ts.unwrap()
  let b = ms.fold(init=ms[0], fn(b, c) {
    let d = epoch_diff(c.timestamp, ts)
    let bd = epoch_diff(b.timestamp, ts)
    if d < bd {
      c
    } else {
      b
    }
  })
  Some(b)
}
