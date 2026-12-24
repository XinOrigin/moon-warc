///|
fn parse_content_range_total(value : String) -> Int64? {
  let trimmed = value.trim()
  if !trimmed.has_prefix("bytes ") {
    return None
  }
  let slash = trimmed.rev_find("/").unwrap_or(-1)
  if slash < 0 || slash + 1 >= trimmed.length() {
    return None
  }
  let total_str = trimmed[slash + 1:].trim()
  if total_str.is_empty() || total_str == "*" {
    return None
  }
  let n = @string.parse_int64(total_str) catch { _ => return None }
  Some(n).filter(_ => n > 0L)
}

///|
fn resolve_redirect_url(base : String, location : String) -> String {
  let loc = location.trim().to_owned()
  if loc.has_prefix("http://") || loc.has_prefix("https://") {
    return loc
  }
  let scheme = match base.has_prefix("https://") {
    true => "https"
    false => if base.has_prefix("http://") { "http" } else { "" }
  }
  if loc.has_prefix("//") {
    return scheme + ":" + loc
  }
  let start = base.find("://").map(i => i + 3).unwrap_or(0)
  let mut end = base.length()
  for i in start..<base.length() {
    let c = base[i]
    if c == '/' || c == '?' || c == '#' {
      end = i
      break
    }
  }
  let authority = base[start:end].to_owned()
  if loc.has_prefix("/") {
    return scheme + "://" + authority + loc
  }
  let q = base.find("?").unwrap_or(base.length())
  let h = base.find("#").unwrap_or(base.length())
  let clean = base[:q.min(h)].to_owned()
  let dir = match clean.rev_find("/") {
    Some(i) => clean[:i + 1].to_owned()
    None => clean + "/"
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
  a : (String, Int64, Int64),
) -> HttpRangeResult raise CliError {
  let (url, start, end_inclusive) = a
  let mut current = url
  let mut hops = 0
  while hops < 6 {
    hops = hops + 1
    let headers : Map[@http.CaseInsensitiveString, String] = {
      "Range": "bytes=\{start}-\{end_inclusive}",
      "Accept-Encoding": "identity",
      "User-Agent": "moon-warc-cli/" + @warc.library_version(),
    }
    let (resp, body) = @http.get(current, headers~) catch {
      err =>
        raise Io("HTTP request failed for '\{current}': \{err.to_string()}")
    }
    let status = resp.code
    if [301, 302, 303, 307, 308].contains(status) {
      match resp.headers.get("Location") {
        Some(loc) => current = resolve_redirect_url(current, loc)
        None =>
          raise Io(
            "HTTP \{status} redirect without Location header for '\{current}'",
          )
      }
      continue
    }
    return {
      status,
      content_range: resp.headers.get("Content-Range"),
      content_encoding: resp.headers.get("Content-Encoding"),
      body: body.binary(),
    }
  }
  raise Io("too many HTTP redirects for '\{url}'")
}

///|
async fn fetch_range_slice(
  a : (String, @zip.ByteRange),
) -> Bytes raise CliError {
  let (wacz_url, range) = a
  let res = http_range_get((wacz_url, range.start, range.end_inclusive))
  if res.status != 206 {
    raise Io(
      "expected HTTP 206 Partial Content for range \{range.start}-\{range.end_inclusive}, got HTTP \{res.status} from '\{wacz_url}'",
    )
  }
  if res.content_encoding is Some(enc) && enc.trim().to_lower() != "identity" {
    raise Io(
      "server applied Content-Encoding '\{enc}' to a 206 range response from '\{wacz_url}'; byte ranges must be served identity-encoded",
    )
  }
  let expected = range.end_inclusive - range.start + 1L
  if res.body.length().to_int64() != expected {
    raise Io(
      "range response length mismatch from '\{wacz_url}': expected \{expected} bytes, got \{res.body.length()}",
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
  match index.pages.get(0) {
    Some(p) => Some(p.url)
    None => index.cdxj_entries.get(0).map(e => e.url)
  }
}

///|
fn pick_latest_timestamp(a : (@pipeline.WaczRemoteSession, String)) -> String {
  let (session, url) = a
  let mut best : String? = None
  for e in session.lookup_prefix(url) {
    if e.url == url && (best is None || e.timestamp.compare(best.unwrap()) > 0) {
      best = Some(e.timestamp)
    }
  }
  best.unwrap_or("")
}

///|
async fn fetch_remote_wacz_replay(
  a : (String, String?, String?, Int64?),
) -> ReplayOutcome raise CliError {
  let (wacz_url, target_url, timestamp, tail_bytes) = a
  let probe = http_range_get((wacz_url, 0L, 0L))
  if probe.status != 206 {
    let msg = if probe.status == 200 {
      "server does not support HTTP Range requests for '\{wacz_url}' (returned HTTP 200 instead of 206 Partial Content)"
    } else {
      "HTTP \{probe.status} for '\{wacz_url}' (expected 206 Partial Content)"
    }
    raise Io(msg)
  }
  let cr = match probe.content_range {
    Some(cr) => cr
    None =>
      raise Io(
        "missing Content-Range header from '\{wacz_url}' (server must return 206 with Content-Range)",
      )
  }
  let total_size = match parse_content_range_total(cr) {
    Some(n) => n
    None => raise Io("invalid Content-Range header from '\{wacz_url}': '\{cr}'")
  }
  let tail = tail_bytes.unwrap_or(65664L)
  let session = od(
    @pipeline.WaczRemoteSession::new(total_size, tail_bytes=tail),
    "failed to start remote WACZ session: ",
  )
  let requests : Array[@pipeline.RemoteRangeRequest] = []
  let mut index_opt : @pipeline.WaczRemoteIndex? = None
  let mut steps = 0
  while steps < 64 {
    steps += 1
    match session.next_step() {
      NeedRanges(reqs) => {
        if reqs.is_empty() {
          raise Data("remote WACZ session emitted an empty range batch")
        }
        for req in reqs {
          requests.push(req)
          let slice = fetch_range_slice((wacz_url, req.range))
          ignore(
            od(
              session.supply_range(req.tag, req.range.start, slice),
              "remote WACZ range rejected: ",
            ),
          )
        }
      }
      IndexReady(idx) => {
        index_opt = Some(idx)
        break
      }
      Failed(err) => raise Data("remote WACZ session failed: \{repr(err)}")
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
  let ts = timestamp.unwrap_or_else(fn() {
    pick_latest_timestamp((session, url))
  })
  let replay_req = od(
    session.request_replay(url, ts),
    "remote replay request failed: ",
  )
  requests.push(replay_req)
  let replay_slice = fetch_range_slice((wacz_url, replay_req.range))
  let replay = od(
    session.supply_replay_range(replay_slice),
    "remote replay verification failed: ",
  )
  { index, replay, requests, }
}

///|
fn format_pct(pct : Double) -> String {
  let clamped = pct.max(0.0).min(100.0)
  let tenths = (clamped * 10.0 + 0.5).to_int()
  "\{tenths / 10}.\{tenths % 10}%"
}

///|
fn is_text_mime(mime : String?) -> Bool {
  match mime {
    Some(m) => {
      let lower = m.to_lower()
      lower.has_prefix("text/") ||
      ["json", "xml", "javascript", "html"].iter().any(s => lower.contains(s))
    }
    None => false
  }
}

///|
fn replay_json(a : (String, ReplayOutcome, String?)) -> String {
  let (wacz_url, outcome, output) = a
  let replay = outcome.replay
  let entry = replay.cdxj_entry
  let st = replay.stats
  let reqs = outcome.requests
    .map(r => {
      "{\"tag\":\{q(r.tag)},\"start\":\{r.range.start},\"end_inclusive\":\{r.range.end_inclusive},\"length\":\{r.range.end_inclusive - r.range.start + 1L},\"purpose\":\{q(r.purpose)}}"
    })
    .join(",")
  let body_text = if is_text_mime(replay.mime) {
    q(replay.body_text)
  } else {
    "null"
  }
  let hs = replay.http_status.map(s => s.to_string()).unwrap_or("null")
  "{\"wacz\":\{q(wacz_url)},\"wacz_version\":\{q(outcome.index.wacz_version)},\"title\":\{oq(outcome.index.title)},\"url\":\{q(entry.url)},\"timestamp\":\{q(entry.timestamp)},\"surt\":\{q(entry.surt)},\"archive_path\":\{q(replay.archive_path)},\"offset\":\{entry.offset},\"length\":\{entry.length},\"record_id\":\{oq(replay.record.header.record_id())},\"http_status\":\{hs},\"mime\":\{oq(replay.mime)},\"body_bytes\":\{replay.body_bytes.length()},\"body_text\":\{body_text},\"output\":\{oq(output)},\"stats\":{\"total_archive_bytes\":\{st.total_archive_bytes},\"fetched_bytes\":\{st.fetched_bytes},\"request_count\":\{st.request_count},\"round_trips\":\{st.round_trips},\"bandwidth_saved_pct\":\{st.bandwidth_saved_pct}},\"requests\":[\{reqs}]}"
}

///|
fn print_replay_text(a : (String, ReplayOutcome, String?)) -> Unit {
  let (wacz_url, outcome, output) = a
  let replay = outcome.replay
  let entry = replay.cdxj_entry
  let status_text = replay.http_status.map(s => s.to_string()).unwrap_or("-")
  let mut s = "WACZ: \{wacz_url}\nWACZ version: \{outcome.index.wacz_version}\nTitle: \{outcome.index.title.unwrap_or("-")}\nURL: \{entry.url}\nTimestamp: \{entry.timestamp}\nArchive: \{replay.archive_path} @\{entry.offset}+\{entry.length}\nRecord ID: \{replay.record.header.record_id().unwrap_or("-")}\nHTTP status: \{status_text}\nMIME: \{replay.mime.unwrap_or("-")}\nBody bytes: \{replay.body_bytes.length()}\nFetched: \{replay.stats.fetched_bytes} / \{replay.stats.total_archive_bytes} bytes (\{format_pct(replay.stats.bandwidth_saved_pct)} saved) in \{replay.stats.request_count} range request(s)"
  match output {
    Some(path) => s += "\nWrote body to \{path}"
    None =>
      if is_text_mime(replay.mime) {
        s += "\n\n" + replay.body_text
      } else {
        s += "\n(binary body; use -o <file> to save)"
      }
  }
  println(s)
}

///|
async fn cmd_replay(wacz_url : String, opts : Options) -> Int32 raise CliError {
  let timestamp = opts.timestamp.map_or(opts.date, t => Some(t))
  let outcome = fetch_remote_wacz_replay(
    (wacz_url, opts.url, timestamp, opts.tail_bytes),
  )
  if opts.output is Some(out_path) {
    write_file_bytes(out_path, outcome.replay.body_bytes)
  }
  if opts.json {
    println(replay_json((wacz_url, outcome, opts.output)))
  } else {
    print_replay_text((wacz_url, outcome, opts.output))
  }
  0
}
