///|
#derive(Eq, Debug)
pub(all) struct ArchiveFilter {
  warc_types : Array[@header.WarcType]?
  surt_prefix : String?
  mime_prefix : String?
  status_min : Int32?
  status_max : Int32?
  date_from : String?
  date_to : String?
}

///|
pub fn ArchiveFilter::all() -> ArchiveFilter {
  ArchiveFilter::new()
}

///|
pub fn ArchiveFilter::new(
  warc_types? : Array[@header.WarcType],
  surt_prefix? : String,
  mime_prefix? : String,
  status_min? : Int32,
  status_max? : Int32,
  date_from? : String,
  date_to? : String,
) -> ArchiveFilter {
  {
    warc_types,
    surt_prefix,
    mime_prefix,
    status_min,
    status_max,
    date_from,
    date_to,
  }
}

///|
fn strip_mime_params(ct : String) -> String? {
  let mime = ct
    .split_once(";")
    .map_or(ct, fn(p) { p.0.to_owned() })
    .trim()
    .to_owned()
  if mime.is_empty() {
    None
  } else {
    Some(mime.to_lower())
  }
}

///|
fn extract_mime_and_status(record : @codec.WarcRecord) -> (String?, Int32?) {
  let warc_mime = record.header.content_type().bind(strip_mime_params)
  match record.header.warc_type() {
    Some(@header.Response) | Some(@header.Revisit) =>
      match @http_payload.parse_http_response(record.payload) {
        Ok(resp) =>
          (
            resp.content_type_mime().map_or(warc_mime, fn(m) { Some(m) }),
            Some(resp.status_code),
          )
        Err(_) => (warc_mime, None)
      }
    _ => (warc_mime, None)
  }
}

///|
fn normalize_timestamp(raw : String) -> String? {
  let s = raw.trim().to_owned()
  match @header.WarcDate::parse(s).to_option() {
    Some(d) => Some(d.to_cdxj_timestamp())
    None =>
      @header.WarcDate::parse_cdxj_timestamp(s)
      .to_option()
      .map(fn(d) { d.to_cdxj_timestamp() })
  }
}

///|
fn db_ok(raw : String, rec_ts : String, is_from : Bool) -> Bool {
  match normalize_timestamp(raw) {
    Some(b) => {
      let c = rec_ts.lexical_compare(b)
      if is_from {
        c >= 0
      } else {
        c <= 0
      }
    }
    None => false
  }
}

///|
pub fn matches_filter(
  record : @codec.WarcRecord,
  filter : ArchiveFilter,
) -> Bool {
  if filter.warc_types is Some(allowed) {
    guard record.header.warc_type() is Some(wt) else { return false }
    guard allowed.contains(wt) else { return false }
  }
  if filter.surt_prefix is Some(prefix) {
    guard record.header.target_uri() is Some(uri) else { return false }
    guard @surt.to_surt(uri) is Ok(k) else { return false }
    guard k.has_prefix(prefix) else { return false }
  }
  let (mime_opt, status_opt) = extract_mime_and_status(record)
  if filter.mime_prefix is Some(mp) {
    guard mime_opt is Some(m) else { return false }
    guard m.has_prefix(mp.trim().to_owned().to_lower()) else { return false }
  }
  if filter.status_min is Some(_) || filter.status_max is Some(_) {
    guard status_opt is Some(st) else { return false }
    let (lo, hi) = (filter.status_min, filter.status_max)
    guard lo.map_or(true, fn(v) { st >= v }) else { return false }
    guard hi.map_or(true, fn(v) { st <= v }) else { return false }
  }
  if filter.date_from is Some(_) || filter.date_to is Some(_) {
    guard record.header.warc_date() is Some(d) else { return false }
    guard normalize_timestamp(d) is Some(rec_ts) else { return false }
    let (df, dt) = (filter.date_from, filter.date_to)
    guard df.map_or(true, fn(v) { db_ok(v, rec_ts, true) }) else {
      return false
    }
    guard dt.map_or(true, fn(v) { db_ok(v, rec_ts, false) }) else {
      return false
    }
  }
  true
}

///|
pub fn filter_records(
  records : Array[@codec.WarcRecord],
  filter : ArchiveFilter,
  include_warcinfo~ : Bool = false,
) -> Array[@codec.WarcRecord] {
  let out : Array[@codec.WarcRecord] = []
  for rec in records {
    if (include_warcinfo && rec.header.warc_type() == Some(@header.WarcInfo)) ||
      matches_filter(rec, filter) {
      out.push(rec)
    }
  }
  out
}

///|
pub fn extract_subset(
  records : Array[@codec.WarcRecord],
  filter : ArchiveFilter,
  include_warcinfo~ : Bool = true,
) -> Bytes {
  @codec.encode_all(
    filter_records(records, filter, include_warcinfo~),
    auto_digest=false,
  )
}
