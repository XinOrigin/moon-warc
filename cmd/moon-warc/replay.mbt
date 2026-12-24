///|
fn parse_content_range_total(value : String) -> Int64? {
  let trimmed = value.trim()
  if !trimmed.has_prefix("bytes ") {
    return None
  }
  let mut slash = -1
  for i in 0..<trimmed.length() {
    if trimmed[i] == '/' {
      slash = i
    }
  }
  if slash < 0 || slash + 1 >= trimmed.length() {
    return None
  }
  let total_str = trimmed[slash + 1:].trim()
  if total_str.is_empty() || total_str == "*" {
    return None
  }
  try {
    let n = @string.parse_int64(total_str)
    if n > 0L {
      Some(n)
    } else {
      None
    }
  } catch {
    _ => None
  }
}

///|
fn url_scheme(url : String) -> String {
  if url.has_prefix("https://") {
    "https"
  } else if url.has_prefix("http://") {
    "http"
  } else {
    ""
  }
}

///|
fn url_authority(url : String) -> String {
  let start = match url.find("://") {
    Some(i) => i + 3
    None => 0
  }
  let mut end = url.length()
  for i in start..<url.length() {
    let c = url[i]
    if c == '/' || c == '?' || c == '#' {
      end = i
      break
    }
  }
  url[start:end].to_owned()
}

///|
fn resolve_redirect_url(base : String, location : String) -> String {
  let loc = location.trim().to_owned()
  if loc.has_prefix("http://") || loc.has_prefix("https://") {
    return loc
  }
  let scheme = url_scheme(base)
  if loc.has_prefix("//") {
    return scheme + ":" + loc
  }
  let authority = url_authority(base)
  if loc.has_prefix("/") {
    return scheme + "://" + authority + loc
  }
  let mut cut = base.length()
  for i in 0..<base.length() {
    let c = base[i]
    if c == '?' || c == '#' {
      cut = i
      break
    }
  }
  let clean = base[:cut].to_owned()
  let mut last_slash = -1
  for i in 0..<clean.length() {
    if clean[i] == '/' {
      last_slash = i
    }
  }
  let dir = if last_slash >= 0 {
    clean[:last_slash + 1].to_owned()
  } else {
    clean + "/"
  }
  dir + loc
}

///|
struct HttpRangeResult {
  status : Int32
  content_range : String?
  content_encoding : String?
  body : Bytes
}

///|
async fn http_range_get(
  url : String,
  start : Int64,
  end_inclusive : Int64,
) -> HttpRangeResult raise CliError {
  let mut current = url
  let mut hops = 0
  while hops < 6 {
    hops = hops + 1
    let range_header = "bytes=" +
      start.to_string() +
      "-" +
      end_inclusive.to_string()
    let headers : Map[@http.CaseInsensitiveString, String] = {
      "Range": range_header,
      "Accept-Encoding": "identity",
      "User-Agent": "moon-warc-cli/" + @warc.library_version(),
    }
    let (resp, body) = @http.get(current, headers~) catch {
      err =>
        raise Io(
          "HTTP request failed for '" + current + "': " + err.to_string(),
        )
    }
    let status = resp.code
    if status == 301 ||
      status == 302 ||
      status == 303 ||
      status == 307 ||
      status == 308 {
      match resp.headers.get("Location") {
        Some(loc) => {
          current = resolve_redirect_url(current, loc)
          continue
        }
        None =>
          raise Io(
            "HTTP " +
            status.to_string() +
            " redirect without Location header for '" +
            current +
            "'",
          )
      }
    }
    let content_range = match resp.headers.get("Content-Range") {
      Some(v) => Some(v)
      None => None
    }
    let content_encoding = match resp.headers.get("Content-Encoding") {
      Some(v) => Some(v)
      None => None
    }
    return { status, content_range, content_encoding, body: body.binary(), }
  }
  raise Io("too many HTTP redirects for '" + url + "'")
}

///|
async fn fetch_range_slice(
  wacz_url : String,
  range : @zip.ByteRange,
) -> Bytes raise CliError {
  let res = http_range_get(wacz_url, range.start, range.end_inclusive)
  if res.status != 206 {
    raise Io(
      "expected HTTP 206 Partial Content for range " +
      range.start.to_string() +
      "-" +
      range.end_inclusive.to_string() +
      ", got HTTP " +
      res.status.to_string() +
      " from '" +
      wacz_url +
      "'",
    )
  }
  match res.content_encoding {
    Some(enc) if enc.trim().to_lower() != "identity" =>
      raise Io(
        "server applied Content-Encoding '" +
        enc +
        "' to a 206 range response from '" +
        wacz_url +
        "'; byte ranges must be served identity-encoded",
      )
    _ => ()
  }
  let expected = range.end_inclusive - range.start + 1L
  if res.body.length().to_int64() != expected {
    raise Io(
      "range response length mismatch from '" +
      wacz_url +
      "': expected " +
      expected.to_string() +
      " bytes, got " +
      res.body.length().to_string(),
    )
  }
  res.body
}

///|
struct ReplayOutcome {
  index : @pipeline.WaczRemoteIndex
  replay : @pipeline.WaczRemoteReplay
  requests : Array[@pipeline.RemoteRangeRequest]
}

///|
fn pick_default_replay_url(index : @pipeline.WaczRemoteIndex) -> String? {
  if index.pages.length() > 0 {
    return Some(index.pages[0].url)
  }
  if index.cdxj_entries.length() > 0 {
    return Some(index.cdxj_entries[0].url)
  }
  None
}

///|
fn pick_latest_timestamp(
  session : @pipeline.WaczRemoteSession,
  url : String,
) -> String {
  let entries = session.lookup_prefix(url)
  let mut best : String? = None
  for e in entries {
    if e.url == url {
      match best {
        None => best = Some(e.timestamp)
        Some(b) => if e.timestamp.compare(b) > 0 { best = Some(e.timestamp) }
      }
    }
  }
  match best {
    Some(t) => t
    None => ""
  }
}

///|
async fn fetch_remote_wacz_replay(
  wacz_url : String,
  target_url : String?,
  timestamp : String?,
  tail_bytes : Int64?,
) -> ReplayOutcome raise CliError {
  let probe = http_range_get(wacz_url, 0L, 0L)
  if probe.status != 206 {
    if probe.status == 200 {
      raise Io(
        "server does not support HTTP Range requests for '" +
        wacz_url +
        "' (returned HTTP 200 instead of 206 Partial Content)",
      )
    } else {
      raise Io(
        "HTTP " +
        probe.status.to_string() +
        " for '" +
        wacz_url +
        "' (expected 206 Partial Content)",
      )
    }
  }
  let total_size = match probe.content_range {
    Some(cr) =>
      match parse_content_range_total(cr) {
        Some(n) => n
        None =>
          raise Io(
            "invalid Content-Range header from '" + wacz_url + "': '" + cr + "'",
          )
      }
    None =>
      raise Io(
        "missing Content-Range header from '" +
        wacz_url +
        "' (server must return 206 with Content-Range)",
      )
  }
  let tail = match tail_bytes {
    Some(n) => n
    None => 65664L
  }
  let session = match
    @pipeline.WaczRemoteSession::new(total_size, tail_bytes=tail) {
    Ok(s) => s
    Err(e) =>
      raise Data(
        "failed to start remote WACZ session: " + Debug::to_repr(e).to_string(),
      )
  }
  let requests : Array[@pipeline.RemoteRangeRequest] = []
  let mut index_opt : @pipeline.WaczRemoteIndex? = None
  let mut steps = 0
  while steps < 64 {
    steps = steps + 1
    match session.next_step() {
      NeedRanges(reqs) => {
        if reqs.is_empty() {
          raise Data("remote WACZ session emitted an empty range batch")
        }
        for req in reqs {
          requests.push(req)
          let slice = fetch_range_slice(wacz_url, req.range)
          match session.supply_range(req.tag, req.range.start, slice) {
            Ok(_) => ()
            Err(e) =>
              raise Data(
                "remote WACZ range rejected: " + Debug::to_repr(e).to_string(),
              )
          }
        }
      }
      IndexReady(idx) => {
        index_opt = Some(idx)
        break
      }
      Failed(err) =>
        raise Data(
          "remote WACZ session failed: " + Debug::to_repr(err).to_string(),
        )
    }
  }
  let index = match index_opt {
    Some(i) => i
    None => raise Data("remote WACZ session did not reach IndexReady")
  }
  let url = match target_url {
    Some(u) => u
    None =>
      match pick_default_replay_url(index) {
        Some(u) => u
        None =>
          raise Usage(
            "no page URL found in remote WACZ index; pass --url <target-url>",
          )
      }
  }
  let ts = match timestamp {
    Some(t) => t
    None => pick_latest_timestamp(session, url)
  }
  let replay_req = match session.request_replay(url, ts) {
    Ok(r) => r
    Err(e) =>
      raise Data(
        "remote replay request failed: " + Debug::to_repr(e).to_string(),
      )
  }
  requests.push(replay_req)
  let replay_slice = fetch_range_slice(wacz_url, replay_req.range)
  let replay = match session.supply_replay_range(replay_slice) {
    Ok(r) => r
    Err(e) =>
      raise Data(
        "remote replay verification failed: " + Debug::to_repr(e).to_string(),
      )
  }
  { index, replay, requests, }
}

///|
fn format_pct(pct : Double) -> String {
  let clamped = if pct < 0.0 { 0.0 } else if pct > 100.0 { 100.0 } else { pct }
  let tenths = (clamped * 10.0 + 0.5).to_int()
  (tenths / 10).to_string() + "." + (tenths % 10).to_string() + "%"
}

///|
fn is_text_mime(mime : String?) -> Bool {
  match mime {
    Some(m) => {
      let lower = m.to_lower()
      lower.has_prefix("text/") ||
      lower.contains("json") ||
      lower.contains("xml") ||
      lower.contains("javascript") ||
      lower.contains("html")
    }
    None => false
  }
}

///|
fn replay_json(
  wacz_url : String,
  outcome : ReplayOutcome,
  output : String?,
) -> String {
  let replay = outcome.replay
  let entry = replay.cdxj_entry
  let obj : Map[String, Json] = Map([])
  obj["wacz"] = Json::string(wacz_url)
  obj["wacz_version"] = Json::string(outcome.index.wacz_version)
  obj["title"] = json_opt_string(outcome.index.title)
  obj["url"] = Json::string(entry.url)
  obj["timestamp"] = Json::string(entry.timestamp)
  obj["surt"] = Json::string(entry.surt)
  obj["archive_path"] = Json::string(replay.archive_path)
  obj["offset"] = json_int64(entry.offset)
  obj["length"] = json_int64(entry.length)
  obj["record_id"] = json_opt_string(replay.record.header.record_id())
  obj["http_status"] = match replay.http_status {
    Some(s) => Json::number(s.to_double())
    None => Json::null()
  }
  obj["mime"] = json_opt_string(replay.mime)
  obj["body_bytes"] = Json::number(replay.body_bytes.length().to_double())
  obj["body_text"] = if is_text_mime(replay.mime) {
    Json::string(replay.body_text)
  } else {
    Json::null()
  }
  obj["output"] = json_opt_string(output)
  let stats : Map[String, Json] = Map([])
  stats["total_archive_bytes"] = json_int64(replay.stats.total_archive_bytes)
  stats["fetched_bytes"] = json_int64(replay.stats.fetched_bytes)
  stats["request_count"] = Json::number(replay.stats.request_count.to_double())
  stats["round_trips"] = Json::number(replay.stats.round_trips.to_double())
  stats["bandwidth_saved_pct"] = Json::number(replay.stats.bandwidth_saved_pct)
  obj["stats"] = Json::object(stats)
  let reqs = outcome.requests.map(r => {
    let robj : Map[String, Json] = Map([])
    robj["tag"] = Json::string(r.tag)
    robj["start"] = json_int64(r.range.start)
    robj["end_inclusive"] = json_int64(r.range.end_inclusive)
    robj["length"] = json_int64(r.range.end_inclusive - r.range.start + 1L)
    robj["purpose"] = Json::string(r.purpose)
    Json::object(robj)
  })
  obj["requests"] = Json::array(reqs)
  Json::object(obj).stringify(escape_slash=false)
}

///|
fn print_replay_text(
  wacz_url : String,
  outcome : ReplayOutcome,
  output : String?,
) -> Unit {
  let replay = outcome.replay
  let entry = replay.cdxj_entry
  println("WACZ: " + wacz_url)
  println("WACZ version: " + outcome.index.wacz_version)
  println("Title: " + outcome.index.title.unwrap_or("-"))
  println("URL: " + entry.url)
  println("Timestamp: " + entry.timestamp)
  println(
    "Archive: " +
    replay.archive_path +
    " @" +
    entry.offset.to_string() +
    "+" +
    entry.length.to_string(),
  )
  println("Record ID: " + replay.record.header.record_id().unwrap_or("-"))
  let status_text = match replay.http_status {
    Some(s) => s.to_string()
    None => "-"
  }
  println("HTTP status: " + status_text)
  println("MIME: " + replay.mime.unwrap_or("-"))
  println("Body bytes: " + replay.body_bytes.length().to_string())
  println(
    "Fetched: " +
    replay.stats.fetched_bytes.to_string() +
    " / " +
    replay.stats.total_archive_bytes.to_string() +
    " bytes (" +
    format_pct(replay.stats.bandwidth_saved_pct) +
    " saved) in " +
    replay.stats.request_count.to_string() +
    " range request(s)",
  )
  match output {
    Some(path) => println("Wrote body to " + path)
    None =>
      if is_text_mime(replay.mime) {
        println("")
        println(replay.body_text)
      } else {
        println("(binary body; use -o <file> to save)")
      }
  }
}

///|
async fn cmd_replay(
  wacz_url : String,
  target_url : String?,
  timestamp : String?,
  tail_bytes : Int64?,
  output : String?,
  json : Bool,
) -> Int32 raise CliError {
  let outcome = fetch_remote_wacz_replay(
    wacz_url, target_url, timestamp, tail_bytes,
  )
  match output {
    Some(out_path) => write_file_bytes(out_path, outcome.replay.body_bytes)
    None => ()
  }
  if json {
    println(replay_json(wacz_url, outcome, output))
  } else {
    print_replay_text(wacz_url, outcome, output)
  }
  0
}
