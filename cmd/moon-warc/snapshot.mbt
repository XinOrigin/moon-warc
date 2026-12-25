///|
const MAX_SNAPSHOT_BODY_BYTES : Int32 = 67108864

///|
const DEFAULT_SNAPSHOT_BODY_BYTES : Int32 = 131072

///|
struct SnapshotQuery {
  url : String?
  timestamp : String?
  offset : Int64?
  length : Int64?
  snapshot_id : String?
  archive_id : String?
  max_body_bytes : Int32
  body_encoding : String
  include_body : Bool
}

///|
struct SnapshotBody {
  encoding : String
  data : String
  bytes : Int32
  total_bytes : Int32
  sha256 : String
  truncated : Bool
  decoded : Bool
  content_encoding : String?
}

///|
struct SnapshotInfo {
  file : String
  archive_id : String?
  snapshot_id : String?
  url : String
  surt : String
  timestamp : String
  record_type : String
  http_status : Int32?
  mime : String?
  record_id : String?
  offset : Int64
  length : Int64
  digest : String?
  headers : Array[(String, String)]
  body : SnapshotBody?
}

///|
struct SnapshotPayload {
  http_status : Int32?
  mime : String?
  headers : Array[(String, String)]
  body : Bytes
  decoded : Bool
  content_encoding : String?
}

///|
fn is_digits(s : String) -> Bool {
  if s.is_empty() {
    return false
  }
  for ch in s {
    let c = ch.to_int()
    if c < 48 || c > 57 {
      return false
    }
  }
  true
}

///|
fn is_valid_snapshot_id(s : String) -> Bool {
  if !s.has_prefix("snap_") || s.length() != 31 {
    return false
  }
  let alphabet = "0123456789ABCDEFGHJKMNPQRSTVWXYZ"
  for ch in s[5:].to_owned() {
    if !alphabet.contains(ch.to_string()) {
      return false
    }
  }
  true
}

///|
fn snapshot_query_from_options(opts : Options) -> SnapshotQuery raise CliError {
  let selectors = [
      opts.url is Some(_),
      opts.offset is Some(_),
      opts.snapshot_id is Some(_),
    ]
    .iter()
    .filter(fn(x) { x })
    .count()
  if selectors == 0 {
    raise Usage("snapshot requires --url, --offset, or --snapshot-id")
  }
  if selectors > 1 {
    raise Usage(
      "snapshot selectors --url, --offset, and --snapshot-id are mutually exclusive",
    )
  }
  if opts.timestamp is Some(_) && opts.url is None {
    raise Usage("--timestamp requires --url")
  }
  if opts.length is Some(_) && opts.offset is None {
    raise Usage("--length requires --offset")
  }
  if opts.snapshot_id is Some(_) && opts.archive_id is None {
    raise Usage("--snapshot-id requires --archive-id (or use --url/--offset)")
  }
  match opts.url {
    Some(u) =>
      if u.trim().is_empty() {
        raise Usage("--url requires a non-empty value")
      }
    None => ()
  }
  match opts.timestamp {
    Some(ts) =>
      if ts.length() < 4 || ts.length() > 17 || !is_digits(ts) {
        raise Usage("--timestamp requires 4-17 digits, got '\{ts}'")
      }
    None => ()
  }
  match opts.snapshot_id {
    Some(id) =>
      if !is_valid_snapshot_id(id) {
        raise Usage(
          "--snapshot-id must match snap_<26 Crockford Base32 chars>, got '\{id}'",
        )
      }
    None => ()
  }
  match opts.archive_id {
    Some(aid) =>
      if aid.trim().is_empty() {
        raise Usage("--archive-id requires a non-empty value")
      }
    None => ()
  }
  let max_body = match opts.max_body_bytes {
    Some(v) =>
      if v < 1L || v > MAX_SNAPSHOT_BODY_BYTES.to_int64() {
        raise Usage(
          "--max-body-bytes requires an integer in [1, \{MAX_SNAPSHOT_BODY_BYTES}], got '\{v}'",
        )
      } else {
        v.to_int()
      }
    None => DEFAULT_SNAPSHOT_BODY_BYTES
  }
  let body_encoding = opts.body_encoding.unwrap_or("auto")
  if !["auto", "utf8", "base64"].contains(body_encoding) {
    raise Usage(
      "--body-encoding must be auto, utf8, or base64, got '\{body_encoding}'",
    )
  }
  {
    url: opts.url,
    timestamp: opts.timestamp,
    offset: opts.offset,
    length: opts.length,
    snapshot_id: opts.snapshot_id,
    archive_id: opts.archive_id,
    max_body_bytes: max_body,
    body_encoding,
    include_body: !opts.no_body,
  }
}

///|
fn timestamp_matches(record_ts : String, query_ts : String) -> Bool {
  if query_ts.length() >= 14 {
    record_ts == query_ts[:14].to_owned()
  } else {
    record_ts.has_prefix(query_ts)
  }
}

///|
fn select_snapshot_record(
  records : Array[@codec.WarcRecord],
  offsets : Array[Int64],
  q : SnapshotQuery,
) -> (Int32, @codec.WarcRecord) raise CliError {
  match q.offset {
    Some(off) => {
      for idx, rec in records {
        if offsets[idx] == off &&
          (q.length is None || rec.logical_length == q.length.unwrap()) {
          return (idx, rec)
        }
      }
      let suffix = match q.length {
        Some(len) => " with length \{len}"
        None => ""
      }
      raise Data("snapshot not found at offset \{off}\{suffix}")
    }
    None => ()
  }
  match q.url {
    Some(url) => {
      let mut best_idx = -1
      let mut best_ts = ""
      for idx, rec in records {
        let target = match rec.header.target_uri() {
          Some(u) => u
          None => continue
        }
        if target != url && !@surt.uris_equivalent(target, url) {
          continue
        }
        match rec.header.warc_type() {
          Some(@header.Response)
          | Some(@header.Resource)
          | Some(@header.Revisit)
          | Some(@header.Conversion) => ()
          _ => continue
        }
        if @surt.to_surt(target) is Err(_) {
          continue
        }
        let raw_date = match rec.header.warc_date() {
          Some(d) => d
          None => continue
        }
        // An unparseable date sorts before every dated capture and matches no timestamp.
        let ts = match @header.WarcDate::parse(raw_date) {
          Ok(d) => d.to_cdxj_timestamp()
          Err(_) => ""
        }
        match q.timestamp {
          Some(prefix) => if !timestamp_matches(ts, prefix) { continue }
          None => ()
        }
        if ts >= best_ts {
          best_idx = idx
          best_ts = ts
        }
      }
      if best_idx >= 0 {
        return (best_idx, records[best_idx])
      }
      let suffix = match q.timestamp {
        Some(ts) => " at timestamp \{ts}"
        None => ""
      }
      raise Data("snapshot not found for url '\{url}'\{suffix}")
    }
    None => ()
  }
  match q.snapshot_id {
    Some(sid) => {
      let aid = q.archive_id.unwrap()
      for idx, rec in records {
        if snapshot_id_for(aid, offsets[idx], rec.logical_length) == sid {
          return (idx, rec)
        }
      }
      raise Data("snapshot not found for snapshot_id '\{sid}'")
    }
    None => raise Usage("snapshot requires --url, --offset, or --snapshot-id")
  }
}

///|
fn resolve_revisit_payload(
  records : Array[@codec.WarcRecord],
  idx : Int32,
) -> @codec.WarcRecord raise CliError {
  let rec = records[idx]
  if rec.header.warc_type() != Some(@header.Revisit) {
    return rec
  }
  for r in @warc.resolve_revisits(records) {
    if r.revisit_index == idx {
      match r.target_index {
        Some(ti) => return records[ti]
        None => ()
      }
    }
  }
  if rec.payload.length() > 0 {
    let p = snapshot_payload(rec)
    if p.http_status is Some(_) || p.body.length() > 0 {
      return rec
    }
  }
  raise Data(
    "revisit record '\{rec.header.record_id().unwrap_or("")}' could not be resolved to a payload record",
  )
}

///|
fn normalize_content_encoding(raw : String?) -> String? {
  match raw {
    Some(s) => {
      let t = s.trim().to_owned().to_lower()
      if t.is_empty() || t == "identity" {
        None
      } else {
        Some(t)
      }
    }
    None => None
  }
}

///|
fn inflate_deflate(data : BytesView) -> Result[Bytes, String] {
  if data.length() == 0 {
    return Ok(b"")
  }
  let zlib = data.length() >= 6 &&
    (data[0].to_int() & 0x0f) == 8 &&
    data[0].to_int() >> 4 <= 7 &&
    (data[0].to_int() * 256 + data[1].to_int()) % 31 == 0
  let start = if zlib { 2 } else { 0 }
  match
    @gzip.inflate_raw(data, start~, max_output_bytes=MAX_SNAPSHOT_BODY_BYTES) {
    Ok((out, _)) => Ok(out)
    Err(@gzip.LimitExceeded(_)) =>
      Err("snapshot body exceeds MAX_SNAPSHOT_BODY_BYTES")
    Err(e) => Err(repr(e))
  }
}

///|
fn decode_content_encoding(
  entity : Bytes,
  content_encoding : String?,
) -> Result[(Bytes, Bool, String?), String] {
  match content_encoding {
    None => Ok((entity, true, None))
    Some(raw) => {
      let tokens : Array[String] = []
      for part in raw.split(",") {
        let t = part.trim().to_owned().to_lower()
        if !t.is_empty() && t != "identity" {
          tokens.push(t)
        }
      }
      if tokens.is_empty() {
        return Ok((entity, true, None))
      }
      let normalized = tokens.join(", ")
      for t in tokens {
        if t != "gzip" && t != "x-gzip" && t != "deflate" {
          return Ok((entity, false, Some(normalized)))
        }
      }
      let mut cur = entity
      let mut i = tokens.length() - 1
      while i >= 0 {
        let tok = tokens[i]
        let decoded = if tok == "gzip" || tok == "x-gzip" {
          match
            @gzip.decompress(cur[:], max_output_bytes=MAX_SNAPSHOT_BODY_BYTES) {
            Ok(b) => Ok(b)
            Err(@gzip.LimitExceeded(_)) =>
              Err("snapshot body exceeds MAX_SNAPSHOT_BODY_BYTES")
            Err(e) => Err(repr(e))
          }
        } else {
          inflate_deflate(cur[:])
        }
        match decoded {
          Ok(b) => cur = b
          Err(msg) =>
            if msg.contains("MAX_SNAPSHOT_BODY_BYTES") {
              return Err(msg)
            } else {
              return Ok((entity, false, Some(normalized)))
            }
        }
        i -= 1
      }
      if cur.length() > MAX_SNAPSHOT_BODY_BYTES {
        return Err("snapshot body exceeds MAX_SNAPSHOT_BODY_BYTES")
      }
      Ok((cur, true, Some(normalized)))
    }
  }
}

///|
fn build_headers(hdrs : Array[(String, String)]) -> Array[(String, String)] {
  let keys : Array[String] = []
  let vals : Map[String, String] = Map([])
  for pair in hdrs {
    let name = strip_control(pair.0.trim().to_owned()).to_lower()
    if name.is_empty() {
      continue
    }
    if !vals.contains(name) && keys.length() >= 64 {
      continue
    }
    if !vals.contains(name) {
      keys.push(name)
    }
    vals[name] = truncate_chars(strip_control(pair.1.trim().to_owned()), 1024)
  }
  keys.map(k => (k, vals[k]))
}

///|
fn snapshot_payload(rec : @codec.WarcRecord) -> SnapshotPayload raise CliError {
  let wt = rec.header.warc_type()
  let http_like = wt is Some(@header.Response) ||
    wt is Some(@header.Revisit) ||
    (rec.payload.length() >= 5 && rec.payload[:5] == b"HTTP/")
  if http_like {
    match @http_payload.parse_http_response(rec.payload) {
      Ok(resp) => {
        let entity = match @http_payload.extract_entity_body(resp) {
          Ok(b) => b
          Err(_) => resp.body
        }
        let mime = match resp.content_type_mime() {
          Some(m) => Some(m)
          None => rec.header.content_type().bind(strip_mime_params)
        }
        let ce = normalize_content_encoding(
          @http_payload.header_value(resp.headers, "content-encoding"),
        )
        let (body, decoded, ce_out) = match
          decode_content_encoding(entity, ce) {
          Ok(v) => v
          Err(msg) => raise Data(msg)
        }
        return {
          http_status: Some(resp.status_code),
          mime,
          headers: build_headers(resp.headers),
          body,
          decoded,
          content_encoding: ce_out,
        }
      }
      Err(_) => ()
    }
  }
  let mime = rec.header.content_type().bind(strip_mime_params)
  {
    http_status: None,
    mime,
    headers: [],
    body: rec.payload,
    decoded: true,
    content_encoding: None,
  }
}

///|
fn snapshot_payload_meta(rec : @codec.WarcRecord) -> SnapshotPayload {
  let wt = rec.header.warc_type()
  let http_like = wt is Some(@header.Response) ||
    wt is Some(@header.Revisit) ||
    (rec.payload.length() >= 5 && rec.payload[:5] == b"HTTP/")
  if http_like {
    match @http_payload.parse_http_response(rec.payload) {
      Ok(resp) => {
        let mime = match resp.content_type_mime() {
          Some(m) => Some(m)
          None => rec.header.content_type().bind(strip_mime_params)
        }
        let ce = normalize_content_encoding(
          @http_payload.header_value(resp.headers, "content-encoding"),
        )
        return {
          http_status: Some(resp.status_code),
          mime,
          headers: build_headers(resp.headers),
          body: b"",
          decoded: false,
          content_encoding: ce,
        }
      }
      Err(_) => ()
    }
  }
  let mime = if wt is Some(@header.Resource) || wt is Some(@header.Conversion) {
    rec.header.content_type().bind(strip_mime_params)
  } else {
    None
  }
  {
    http_status: None,
    mime,
    headers: [],
    body: b"",
    decoded: false,
    content_encoding: None,
  }
}

///|
fn utf8_valid(data : BytesView) -> Bool {
  let decoded = @utf8.decode(data) catch { _ => return false }
  ignore(decoded)
  true
}

///|
fn build_snapshot_body(
  body_bytes : Bytes,
  mime : String?,
  decoded : Bool,
  content_encoding : String?,
  max_body_bytes : Int32,
  body_encoding : String,
) -> SnapshotBody {
  let total = body_bytes.length()
  let sha = sha256_prefixed(body_bytes[:])
  let encoding = match body_encoding {
    "base64" => "base64"
    "utf8" => "utf8"
    _ =>
      if is_text_mime(mime) && utf8_valid(body_bytes[:]) {
        "utf8"
      } else {
        "base64"
      }
  }
  if encoding == "utf8" {
    let cut = utf8_prefix_len(body_bytes[:], max_body_bytes)
    let slice = body_bytes[:cut]
    let data = @utf8.decode(slice) catch { _ => @utf8.decode_lossy(slice) }
    {
      encoding,
      data,
      bytes: cut,
      total_bytes: total,
      sha256: sha,
      truncated: cut < total,
      decoded,
      content_encoding,
    }
  } else {
    let take = max_body_bytes.min(total)
    let slice = body_bytes[:take]
    {
      encoding,
      data: base64_encode(slice),
      bytes: take,
      total_bytes: total,
      sha256: sha,
      truncated: take < total,
      decoded,
      content_encoding,
    }
  }
}

///|
fn snapshot_info_from_record(
  rec : @codec.WarcRecord,
  file : String,
  q : SnapshotQuery,
  logical_offset? : Int64,
  payload_rec? : @codec.WarcRecord,
) -> SnapshotInfo raise CliError {
  let off = logical_offset.unwrap_or(rec.logical_offset)
  let prec = payload_rec.unwrap_or(rec)
  let payload = if q.include_body {
    let p = snapshot_payload(prec)
    if p.body.length() > MAX_SNAPSHOT_BODY_BYTES {
      raise Data("snapshot body exceeds MAX_SNAPSHOT_BODY_BYTES")
    }
    p
  } else {
    snapshot_payload_meta(prec)
  }
  let body = if q.include_body {
    Some(
      build_snapshot_body(
        payload.body,
        payload.mime,
        payload.decoded,
        payload.content_encoding,
        q.max_body_bytes,
        q.body_encoding,
      ),
    )
  } else {
    None
  }
  let url = rec.header.target_uri().unwrap_or("")
  let surt = if url.is_empty() { "" } else { @surt.to_surt(url).unwrap_or("") }
  let raw_date = rec.header.warc_date().unwrap_or("")
  let timestamp = match @header.WarcDate::parse(raw_date) {
    Ok(d) => d.to_cdxj_timestamp()
    Err(_) => raw_date
  }
  let record_type = rec.header
    .warc_type()
    .map(t => t.to_wire_string())
    .unwrap_or("unknown")
  let digest = match rec.header.payload_digest() {
    Some(d) => Some(d)
    None =>
      if record_type == "resource" || record_type == "conversion" {
        rec.header.block_digest()
      } else {
        None
      }
  }
  let snapshot_id = match q.snapshot_id {
    Some(id) => Some(id)
    None =>
      match q.archive_id {
        Some(aid) => Some(snapshot_id_for(aid, off, rec.logical_length))
        None => None
      }
  }
  {
    file,
    archive_id: q.archive_id,
    snapshot_id,
    url,
    surt,
    timestamp,
    record_type,
    http_status: payload.http_status,
    mime: payload.mime,
    record_id: rec.header.record_id(),
    offset: off,
    length: rec.logical_length,
    digest,
    headers: payload.headers,
    body,
  }
}

///|
fn snapshot_body_json(b : SnapshotBody) -> String {
  "{\"encoding\":" +
  q(b.encoding) +
  ",\"data\":" +
  q(b.data) +
  ",\"bytes\":" +
  b.bytes.to_string() +
  ",\"total_bytes\":" +
  b.total_bytes.to_string() +
  ",\"sha256\":" +
  q(b.sha256) +
  ",\"truncated\":" +
  jbool(b.truncated) +
  ",\"decoded\":" +
  jbool(b.decoded) +
  ",\"content_encoding\":" +
  oq(b.content_encoding) +
  "}"
}

///|
fn snapshot_json(info : SnapshotInfo) -> String {
  let headers = info.headers.map(p => q(p.0) + ":" + q(p.1)).join(",")
  let body = match info.body {
    Some(b) => snapshot_body_json(b)
    None => "null"
  }
  let hs = info.http_status.map(s => s.to_string()).unwrap_or("null")
  "{\"file\":" +
  q(info.file) +
  ",\"archive_id\":" +
  oq(info.archive_id) +
  ",\"snapshot_id\":" +
  oq(info.snapshot_id) +
  ",\"url\":" +
  q(info.url) +
  ",\"surt\":" +
  q(info.surt) +
  ",\"timestamp\":" +
  q(info.timestamp) +
  ",\"record_type\":" +
  q(info.record_type) +
  ",\"http_status\":" +
  hs +
  ",\"mime\":" +
  oq(info.mime) +
  ",\"record_id\":" +
  oq(info.record_id) +
  ",\"offset\":" +
  info.offset.to_string() +
  ",\"length\":" +
  info.length.to_string() +
  ",\"digest\":" +
  oq(info.digest) +
  ",\"headers\":{" +
  headers +
  "},\"body\":" +
  body +
  "}"
}

///|
fn snapshot_text(info : SnapshotInfo) -> String {
  let hs = info.http_status.map(s => s.to_string()).unwrap_or("-")
  let mut s = "File: \{info.file}\nURL: \{info.url}\nTimestamp: \{info.timestamp}\nRecord: \{info.record_type} @\{info.offset}+\{info.length}\nHTTP status: \{hs}\nMIME: \{info.mime.unwrap_or("-")}\nRecord ID: \{info.record_id.unwrap_or("-")}\nDigest: \{info.digest.unwrap_or("-")}"
  match info.body {
    Some(b) =>
      s += "\nBody: \{b.total_bytes} bytes (sha256: \{b.sha256}, decoded=\{b.decoded}, encoding=\{b.encoding}, truncated=\{b.truncated})"
    None => s += "\nBody: omitted"
  }
  s
}

///|
async fn cmd_snapshot(path : String, opts : Options) -> Int32 raise CliError {
  let q = snapshot_query_from_options(opts)
  let loaded = load_records(path) catch {
    Data(msg) => return report_data_error(opts.json, msg)
    e => raise e
  }
  let records = loaded.0
  let offsets = logical_offsets(records)
  let (idx, rec) = select_snapshot_record(records, offsets, q) catch {
    Data(msg) => return report_data_error(opts.json, msg)
    e => raise e
  }
  let payload_rec = resolve_revisit_payload(records, idx) catch {
    Data(msg) => return report_data_error(opts.json, msg)
    e => raise e
  }
  let info = snapshot_info_from_record(
    rec,
    path,
    q,
    logical_offset=offsets[idx],
    payload_rec~,
  ) catch {
    Data(msg) => return report_data_error(opts.json, msg)
    e => raise e
  }
  if opts.json {
    println(snapshot_json(info))
  } else {
    println(snapshot_text(info))
  }
  0
}
