///|
/// A single HTTP `206 Partial Content` byte-range fetch requested by `WaczRemoteSession`.
#derive(Eq, Debug)
pub(all) struct RemoteRangeRequest {
  tag : String
  range : @zip.ByteRange
  purpose : String
}

///|
/// Cumulative bandwidth and round-trip telemetry for a remote HTTP `206` `.wacz` session.
#derive(Eq, Debug)
pub(all) struct RemoteFetchStats {
  total_archive_bytes : Int64
  fetched_bytes : Int64
  request_count : Int32
  round_trips : Int32
  bandwidth_saved_pct : Double
}

///|
/// A single page entry parsed from `pages/pages.jsonl` (`json-pages-1.0`).
#derive(Eq, Debug)
pub(all) struct WaczRemotePage {
  url : String
  ts : String
  title : String?
}

///|
/// Verified remote `.wacz` manifest, page list, and sorted CDXJ index assembled via HTTP `206` Range requests.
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
/// Decoded single-record WARC replay retrieved via a targeted HTTP `206` byte-range slice.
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
/// Next Sans-IO state machine action emitted by `WaczRemoteSession::next_step`.
#derive(Eq, Debug)
pub(all) enum RemoteStep {
  NeedRanges(Array[RemoteRangeRequest])
  IndexReady(WaczRemoteIndex)
  Failed(PipelineError)
}

///|
priv enum RemotePhase {
  AwaitTail
  AwaitCd
  AwaitManifests
  Ready
  FailedState(PipelineError)
}

///|
priv struct PendingReplay {
  cdxj_entry : @cdxj.CdxjEntry
  archive_path : String
  range : @zip.ByteRange
}

///|
/// Sans-IO HTTP `206 Partial Content` state machine for inspecting and replaying
/// remote WebRecorder `.wacz` archives without downloading `.warc.gz` payloads upfront.
pub struct WaczRemoteSession {
  priv total_size : Int64
  priv mut phase : RemotePhase
  priv tail_range : @zip.ByteRange
  priv mut dir_plan : @zip.ZipRemoteDirPlan?
  priv mut entries : Array[@zip.ZipEntryMeta]
  priv entries_by_name : Map[String, @zip.ZipEntryMeta]
  priv mut pending_manifest_reqs : Array[RemoteRangeRequest]
  priv pending_manifest_tags : Map[String, RemoteRangeRequest]
  priv received_manifest_tags : Map[String, Bool]
  priv mut remaining_manifests : Int32
  priv fetched_files : Map[String, Bytes]
  priv verified_archive_data_offsets : Map[String, Int64]
  priv verified_archive_sizes : Map[String, Int64]
  priv mut ready_index : WaczRemoteIndex?
  priv mut cdxj_index : @cdxj.CdxjIndex?
  priv mut pending_replay : PendingReplay?
  priv mut fetched_bytes : Int64
  priv mut request_count : Int32
  priv mut round_trips : Int32
}

///|
fn remote_compute_stats(
  total_archive_bytes : Int64,
  fetched_bytes : Int64,
  request_count : Int32,
  round_trips : Int32,
) -> RemoteFetchStats {
  let bandwidth_saved_pct = if total_archive_bytes <= 0L {
    0.0
  } else {
    let pct = (
        1.0 - fetched_bytes.to_double() / total_archive_bytes.to_double()
      ) *
      100.0
    if pct < 0.0 {
      0.0
    } else {
      pct
    }
  }
  {
    total_archive_bytes,
    fetched_bytes,
    request_count,
    round_trips,
    bandwidth_saved_pct,
  }
}

///|
fn remote_is_index_path(path : String) -> Bool {
  if !path.has_prefix("indexes/") || path.has_suffix("/") {
    return false
  }
  let lower = ascii_lower_str(path)
  lower.has_suffix(".cdx") ||
  lower.has_suffix(".cdxj") ||
  lower.has_suffix(".cdx.gz") ||
  lower.has_suffix(".cdxj.gz")
}

///|
fn remote_is_archive_path(path : String) -> Bool {
  if !path.has_prefix("archive/") || path.has_suffix("/") {
    return false
  }
  let lower = ascii_lower_str(path)
  lower.has_suffix(".warc.gz") || lower.has_suffix(".warc")
}

///|
fn remote_is_valid_sha256_uri(s : String) -> Bool {
  let lower = ascii_lower_str(s)
  if !lower.has_prefix("sha256:") || lower.length() != 71 {
    return false
  }
  for i in 7..<71 {
    let c = lower[i].to_int()
    let is_hex = (c >= 48 && c <= 57) || (c >= 97 && c <= 102)
    if !is_hex {
      return false
    }
  }
  true
}

///|
fn remote_has_gzip_magic(data : BytesView) -> Bool {
  data.length() >= 2 && data[0] == b'\x1f' && data[1] == b'\x8b'
}

///|
fn remote_has_gzip_content_encoding(headers : Array[(String, String)]) -> Bool {
  for pair in headers {
    if ascii_lower_str(pair.0) == "content-encoding" {
      let lower_val = ascii_lower_str(pair.1)
      for part in lower_val.split(",") {
        let tok = part.trim().to_owned()
        if tok == "gzip" || tok == "x-gzip" {
          return true
        }
      }
    }
  }
  false
}

///|
fn remote_format_http_headers(resp : @http_payload.HttpResponse) -> String {
  let sb = StringBuilder()
  sb.write_string(resp.version)
  sb.write_char(' ')
  sb.write_string(resp.status_code.to_string())
  if !resp.reason.is_empty() {
    sb.write_char(' ')
    sb.write_string(resp.reason)
  }
  for pair in resp.headers {
    sb.write_string("\r\n")
    sb.write_string(pair.0)
    sb.write_string(": ")
    sb.write_string(pair.1)
  }
  sb.to_string()
}

///|
fn WaczRemoteSession::fail_session(
  self : WaczRemoteSession,
  err : PipelineError,
) -> Result[Unit, PipelineError] {
  self.phase = FailedState(err)
  Err(err)
}

///|
/// Creates a new Sans-IO remote `.wacz` session for an archive of exact byte length `total_size`.
pub fn WaczRemoteSession::new(
  total_size : Int64,
  tail_bytes~ : Int64 = 65558L,
) -> Result[WaczRemoteSession, PipelineError] {
  let tail_range = match @zip.plan_tail_probe(total_size, tail_bytes~) {
    Ok(r) => r
    Err(e) =>
      return Err(
        WaczError(
          "failed to plan remote WACZ tail probe: \{Debug::to_repr(e).to_string()}",
        ),
      )
  }
  Ok({
    total_size,
    phase: AwaitTail,
    tail_range,
    dir_plan: None,
    entries: [],
    entries_by_name: Map([]),
    pending_manifest_reqs: [],
    pending_manifest_tags: Map([]),
    received_manifest_tags: Map([]),
    remaining_manifests: 0,
    fetched_files: Map([]),
    verified_archive_data_offsets: Map([]),
    verified_archive_sizes: Map([]),
    ready_index: None,
    cdxj_index: None,
    pending_replay: None,
    fetched_bytes: 0L,
    request_count: 0,
    round_trips: 0,
  })
}

///|
/// Returns cumulative bandwidth and round-trip statistics for this session.
pub fn WaczRemoteSession::stats(self : WaczRemoteSession) -> RemoteFetchStats {
  remote_compute_stats(
    self.total_size,
    self.fetched_bytes,
    self.request_count,
    self.round_trips,
  )
}

///|
/// Returns the next Sans-IO action required to drive the remote `.wacz` session to `IndexReady`.
pub fn WaczRemoteSession::next_step(self : WaczRemoteSession) -> RemoteStep {
  match self.phase {
    AwaitTail =>
      NeedRanges([
        {
          tag: "tail",
          range: self.tail_range,
          purpose: "ZIP EOCD / Central Directory tail probe",
        },
      ])
    AwaitCd =>
      match self.dir_plan {
        Some(plan) =>
          NeedRanges([
            {
              tag: "cd",
              range: plan.cd_range,
              purpose: "ZIP Central Directory",
            },
          ])
        None =>
          Failed(
            WaczError(
              "internal error: missing ZIP directory plan in AwaitCd phase",
            ),
          )
      }
    AwaitManifests => {
      let remaining : Array[RemoteRangeRequest] = []
      for req in self.pending_manifest_reqs {
        if !self.received_manifest_tags.contains(req.tag) {
          remaining.push(req)
        }
      }
      NeedRanges(remaining)
    }
    Ready =>
      match self.ready_index {
        Some(idx) => IndexReady(idx)
        None =>
          Failed(
            WaczError("internal error: missing WaczRemoteIndex in Ready phase"),
          )
      }
    FailedState(err) => Failed(err)
  }
}

///|
fn WaczRemoteSession::add_manifest_request(
  self : WaczRemoteSession,
  req : RemoteRangeRequest,
) -> Unit {
  if !self.pending_manifest_tags.contains(req.tag) {
    self.pending_manifest_reqs.push(req)
    self.pending_manifest_tags[req.tag] = req
  }
}

///|
fn WaczRemoteSession::on_central_directory_ready(
  self : WaczRemoteSession,
  cd_bytes : BytesView,
  plan : @zip.ZipRemoteDirPlan,
) -> Result[Unit, PipelineError] {
  let parsed_entries = match
    @zip.parse_remote_central_directory(cd_bytes, plan) {
    Ok(es) => es
    Err(e) =>
      return self.fail_session(
        WaczError(
          "failed to parse remote WACZ ZIP Central Directory: \{Debug::to_repr(e).to_string()}",
        ),
      )
  }
  self.entries = parsed_entries
  for meta in parsed_entries {
    if self.entries_by_name.contains(meta.name) {
      return self.fail_session(
        WaczError("duplicate ZIP entry in remote WACZ: \{meta.name}"),
      )
    }
    self.entries_by_name[meta.name] = meta
  }

  let required_files : Array[(String, String)] = [
    ("datapackage.json", "WACZ datapackage.json manifest"),
    ("datapackage-digest.json", "WACZ datapackage-digest.json digest"),
    ("pages/pages.jsonl", "WACZ pages/pages.jsonl page list"),
  ]
  self.pending_manifest_reqs = []
  for pair in required_files {
    let path = pair.0
    let purpose = pair.1
    let meta = match self.entries_by_name.get(path) {
      Some(m) => m
      None =>
        return self.fail_session(
          WaczError("missing required WACZ ZIP entry: \{path}"),
        )
    }
    let range = match @zip.plan_entry_fetch(meta, self.total_size) {
      Ok(r) => r
      Err(e) =>
        return self.fail_session(
          WaczError(
            "failed to plan range fetch for \{path}: \{Debug::to_repr(e).to_string()}",
          ),
        )
    }
    self.add_manifest_request({ tag: "file:" + path, range, purpose, })
  }

  for meta in parsed_entries {
    if remote_is_index_path(meta.name) {
      let range = match @zip.plan_entry_fetch(meta, self.total_size) {
        Ok(r) => r
        Err(e) =>
          return self.fail_session(
            WaczError(
              "failed to plan range fetch for WACZ index \{meta.name}: \{Debug::to_repr(e).to_string()}",
            ),
          )
      }
      self.add_manifest_request({
        tag: "file:" + meta.name,
        range,
        purpose: "WACZ CDXJ index: " + meta.name,
      })
    } else if remote_is_archive_path(meta.name) {
      let range = match @zip.plan_lfh_header_probe(meta, self.total_size) {
        Ok(r) => r
        Err(e) =>
          return self.fail_session(
            WaczError(
              "failed to plan LFH header probe for WACZ archive \{meta.name}: \{Debug::to_repr(e).to_string()}",
            ),
          )
      }
      self.add_manifest_request({
        tag: "lfh:" + meta.name,
        range,
        purpose: "ZIP Local File Header probe: " + meta.name,
      })
    }
  }

  self.remaining_manifests = self.pending_manifest_reqs.length()
  self.phase = AwaitManifests
  Ok(())
}

///|
fn WaczRemoteSession::verify_and_build_index(
  self : WaczRemoteSession,
) -> Result[Unit, PipelineError] {
  let dp_bytes = match self.fetched_files.get("datapackage.json") {
    Some(b) => b
    None =>
      return self.fail_session(
        WaczError("missing fetched datapackage.json bytes"),
      )
  }
  let dd_bytes = match self.fetched_files.get("datapackage-digest.json") {
    Some(b) => b
    None =>
      return self.fail_session(
        WaczError("missing fetched datapackage-digest.json bytes"),
      )
  }
  let datapackage_json = @utf8.decode(dp_bytes) catch {
    _ =>
      return self.fail_session(WaczError("datapackage.json is not valid UTF-8"))
  }
  let datapackage_digest_json = @utf8.decode(dd_bytes) catch {
    _ =>
      return self.fail_session(
        WaczError("datapackage-digest.json is not valid UTF-8"),
      )
  }

  let dd_val = @json.parse(datapackage_digest_json) catch {
    _ =>
      return self.fail_session(
        WaczError("datapackage-digest.json is not valid JSON"),
      )
  }
  let dd_obj = match dd_val {
    Object(m) => m
    _ =>
      return self.fail_session(
        WaczError("datapackage-digest.json must be a JSON object"),
      )
  }
  if json_get_string(dd_obj, "path") != Some("datapackage.json") {
    return self.fail_session(
      WaczError("datapackage-digest.json path must be \"datapackage.json\""),
    )
  }
  let expected_dp_hash = "sha256:" +
    @digest.hex_encode(@digest.sha256(dp_bytes))
  match json_get_string(dd_obj, "hash") {
    Some(h) if ascii_lower_str(h) == expected_dp_hash => ()
    _ =>
      return self.fail_session(
        WaczError(
          "datapackage-digest.json SHA-256 mismatch against datapackage.json",
        ),
      )
  }

  let dp_val = @json.parse(datapackage_json) catch {
    _ =>
      return self.fail_session(WaczError("datapackage.json is not valid JSON"))
  }
  let dp_obj = match dp_val {
    Object(m) => m
    _ =>
      return self.fail_session(
        WaczError("datapackage.json must be a JSON object"),
      )
  }
  if json_get_string(dp_obj, "profile") != Some("data-package") {
    return self.fail_session(
      WaczError("datapackage.json profile must be \"data-package\""),
    )
  }
  let wacz_version = match json_get_string(dp_obj, "wacz_version") {
    Some(v) if !v.is_empty() => v
    _ =>
      return self.fail_session(
        WaczError("datapackage.json missing wacz_version"),
      )
  }
  let title = json_get_string(dp_obj, "title")
  let resources = match dp_obj.get("resources") {
    Some(Array(arr)) if !arr.is_empty() => arr
    _ =>
      return self.fail_session(
        WaczError("datapackage.json missing non-empty resources"),
      )
  }

  let archive_paths : Array[String] = []
  let index_paths : Array[String] = []
  let index_texts : Array[String] = []
  let pages : Array[WaczRemotePage] = []
  let seen_paths : Map[String, Bool] = Map([])
  let accounted_paths : Map[String, Bool] = Map([])
  accounted_paths["datapackage.json"] = true
  accounted_paths["datapackage-digest.json"] = true
  let mut pages_jsonl = ""
  let mut has_pages_jsonl = false

  for item in resources {
    let robj = match item {
      Object(m) => m
      _ =>
        return self.fail_session(
          WaczError("datapackage resource entry must be a JSON object"),
        )
    }
    let path = match json_get_string(robj, "path") {
      Some(p) if !p.is_empty() => p
      _ =>
        return self.fail_session(WaczError("datapackage resource missing path"))
    }
    if !is_safe_wacz_resource_path(path) {
      return self.fail_session(WaczError("invalid WACZ resource path: \{path}"))
    }
    if path == "datapackage.json" || path == "datapackage-digest.json" {
      return self.fail_session(
        WaczError("datapackage.json resources must not list \{path}"),
      )
    }
    if seen_paths.contains(path) {
      return self.fail_session(
        WaczError("duplicate WACZ resource path in datapackage.json: \{path}"),
      )
    }
    seen_paths[path] = true
    accounted_paths[path] = true

    let exp_bytes = match json_get_strict_uint_i64(robj, "bytes") {
      Some(v) => v
      None =>
        return self.fail_session(
          WaczError(
            "WACZ resource missing or non-numeric bytes field for \{path}",
          ),
        )
    }

    if path.has_prefix("archive/") {
      let meta = match self.entries_by_name.get(path) {
        Some(m) => m
        None =>
          return self.fail_session(
            WaczError("missing WACZ archive entry in ZIP: \{path}"),
          )
      }
      if meta.uncompressed_size != exp_bytes {
        return self.fail_session(
          WaczError("WACZ archive byte size mismatch for \{path}"),
        )
      }
      if !self.verified_archive_data_offsets.contains(path) {
        return self.fail_session(
          WaczError(
            "missing verified LFH data offset for WACZ archive: \{path}",
          ),
        )
      }
      match json_get_string(robj, "hash") {
        Some(h) if remote_is_valid_sha256_uri(h) => ()
        _ =>
          return self.fail_session(
            WaczError("WACZ archive missing valid sha256 hash for \{path}"),
          )
      }
      archive_paths.push(path)
      self.verified_archive_sizes[path] = meta.uncompressed_size
    } else {
      let data = match self.fetched_files.get(path) {
        Some(b) => b
        None =>
          return self.fail_session(
            WaczError("WACZ non-archive resource was not fetched: \{path}"),
          )
      }
      if data.length().to_int64() != exp_bytes {
        return self.fail_session(
          WaczError("WACZ resource byte size mismatch for \{path}"),
        )
      }
      let actual_hash = "sha256:" + @digest.hex_encode(@digest.sha256(data))
      match json_get_string(robj, "hash") {
        Some(h) if ascii_lower_str(h) == actual_hash => ()
        _ =>
          return self.fail_session(
            WaczError("WACZ resource SHA-256 mismatch for \{path}"),
          )
      }
      if path.has_prefix("indexes/") {
        index_paths.push(path)
        let lower_path = ascii_lower_str(path)
        let idx_raw_opt : Bytes? = if lower_path.has_suffix(".cdx") ||
          lower_path.has_suffix(".cdxj") {
          Some(data)
        } else if lower_path.has_suffix(".cdx.gz") ||
          lower_path.has_suffix(".cdxj.gz") {
          match @gzip.decompress(data) {
            Ok(plain) => Some(plain)
            Err(e) =>
              return self.fail_session(
                WaczError(
                  "failed decompressing WACZ index \{path}: \{Debug::to_repr(e).to_string()}",
                ),
              )
          }
        } else {
          None
        }
        match idx_raw_opt {
          Some(idx_bytes) => {
            let idx_str = @utf8.decode(idx_bytes) catch {
              _ =>
                return self.fail_session(
                  WaczError("WACZ index \{path} is not valid UTF-8"),
                )
            }
            index_texts.push(idx_str)
          }
          None => ()
        }
      } else if path == "pages/pages.jsonl" {
        has_pages_jsonl = true
        let pstr = @utf8.decode(data) catch {
          _ =>
            return self.fail_session(
              WaczError("pages/pages.jsonl is not valid UTF-8"),
            )
        }
        pages_jsonl = pstr
        let mut line_no = 0
        for raw_line in pstr.split("\n") {
          let line = raw_line.trim().to_owned()
          if line.is_empty() {
            continue
          }
          let jv = @json.parse(line) catch {
            _ =>
              return self.fail_session(
                WaczError(
                  "invalid JSON in pages/pages.jsonl line \{line_no.to_string()}",
                ),
              )
          }
          let jo = match jv {
            Object(m) => m
            _ =>
              return self.fail_session(
                WaczError(
                  "pages/pages.jsonl line \{line_no.to_string()} must be a JSON object",
                ),
              )
          }
          if line_no == 0 {
            if json_get_string(jo, "format") != Some("json-pages-1.0") {
              return self.fail_session(
                WaczError(
                  "pages/pages.jsonl header missing format=json-pages-1.0",
                ),
              )
            }
          } else {
            let page_url = match json_get_string(jo, "url") {
              Some(u) if !u.trim().is_empty() => u.trim().to_owned()
              _ =>
                return self.fail_session(
                  WaczError(
                    "pages/pages.jsonl entry missing non-empty url/ts at line \{line_no.to_string()}",
                  ),
                )
            }
            let page_ts = match json_get_string(jo, "ts") {
              Some(t) if !t.trim().is_empty() => t.trim().to_owned()
              _ =>
                return self.fail_session(
                  WaczError(
                    "pages/pages.jsonl entry missing non-empty url/ts at line \{line_no.to_string()}",
                  ),
                )
            }
            let page_title = json_get_string(jo, "title")
            pages.push({ url: page_url, ts: page_ts, title: page_title, })
          }
          line_no = line_no + 1
        }
        if line_no == 0 {
          return self.fail_session(
            WaczError("pages/pages.jsonl must contain header line"),
          )
        }
      }
    }
  }

  for entry in self.entries {
    if accounted_paths.contains(entry.name) {
      continue
    }
    let is_empty_dir = entry.name.has_suffix("/") &&
      entry.compression_method == 0 &&
      entry.compressed_size == 0L &&
      entry.uncompressed_size == 0L
    if !is_empty_dir {
      return self.fail_session(
        WaczError(
          "unlisted file in WACZ ZIP not accounted for in datapackage.json: \{entry.name}",
        ),
      )
    }
  }

  if archive_paths.is_empty() {
    return self.fail_session(
      WaczError("WACZ datapackage has no archive/ resources"),
    )
  }
  if index_paths.is_empty() || index_texts.is_empty() {
    return self.fail_session(
      WaczError("WACZ datapackage has no valid CDX/CDXJ index resources"),
    )
  }
  if !has_pages_jsonl {
    return self.fail_session(
      WaczError("WACZ datapackage missing required pages/pages.jsonl resource"),
    )
  }

  let parsed_cdxj : Array[@cdxj.CdxjEntry] = []
  for idx_body in index_texts {
    for raw_line in idx_body.split("\n") {
      let line = raw_line.trim().to_owned()
      if line.is_empty() || line.has_prefix("!") {
        continue
      }
      let entry = match @cdxj.parse_line(line) {
        Ok(e) => e
        Err(e) =>
          return self.fail_session(
            WaczError(
              "invalid CDXJ line in WACZ index: \{Debug::to_repr(e).to_string()}",
            ),
          )
      }
      if entry.filename.is_empty() {
        return self.fail_session(WaczError("CDXJ line missing filename"))
      }
      if !is_safe_bare_filename(entry.filename) {
        return self.fail_session(
          WaczError(
            "CDXJ filename must be a safe bare basename without path prefix: \{entry.filename}",
          ),
        )
      }
      let target_entry = "archive/" + entry.filename
      let archive_size = match self.verified_archive_sizes.get(target_entry) {
        Some(sz) => sz
        None =>
          return self.fail_session(
            WaczError(
              "CDXJ filename references archive not declared in datapackage.json: \{target_entry}",
            ),
          )
      }
      if entry.offset < 0L || entry.length <= 0L {
        return self.fail_session(
          WaczError(
            "CDXJ range offset/length must satisfy offset >= 0 and length > 0 for \{target_entry}",
          ),
        )
      }
      if entry.offset > archive_size ||
        entry.length > archive_size - entry.offset {
        return self.fail_session(
          WaczError(
            "CDXJ range out of bounds for \{target_entry}: offset=\{entry.offset.to_string()} length=\{entry.length.to_string()} archive_size=\{archive_size.to_string()}",
          ),
        )
      }
      parsed_cdxj.push(entry)
    }
  }

  let cdxj_idx = @cdxj.CdxjIndex::from_entries(parsed_cdxj)
  self.cdxj_index = Some(cdxj_idx)
  let remote_index : WaczRemoteIndex = {
    wacz_version,
    title,
    entry_count: self.entries.length(),
    archive_paths,
    index_paths,
    pages,
    cdxj_entries: cdxj_idx.entries(),
    datapackage_json,
    datapackage_digest_json,
    pages_jsonl,
    stats: self.stats(),
  }
  self.ready_index = Some(remote_index)
  self.phase = Ready
  Ok(())
}

///|
/// Supplies the fetched bytes for a `RemoteRangeRequest` emitted by `next_step()`.
pub fn WaczRemoteSession::supply_range(
  self : WaczRemoteSession,
  tag : String,
  range_start : Int64,
  data : BytesView,
) -> Result[Unit, PipelineError] {
  match self.phase {
    FailedState(err) => Err(err)
    Ready =>
      Err(
        WaczError(
          "WACZ remote session is already Ready; use supply_replay_range for replay fetches",
        ),
      )
    AwaitTail => {
      if tag != "tail" {
        return Err(
          WaczError(
            "expected range tag \"tail\" in AwaitTail phase, got \"\{tag}\"",
          ),
        )
      }
      if range_start != self.tail_range.start {
        return self.fail_session(
          WaczError(
            "tail range_start mismatch: expected \{self.tail_range.start.to_string()}, got \{range_start.to_string()}",
          ),
        )
      }
      if data.length().to_int64() != self.tail_range.length() {
        return self.fail_session(
          WaczError(
            "tail range byte length mismatch: expected \{self.tail_range.length().to_string()}, got \{data.length().to_string()}",
          ),
        )
      }
      self.fetched_bytes = self.fetched_bytes + data.length().to_int64()
      self.request_count = self.request_count + 1
      self.round_trips = self.round_trips + 1

      let plan = match
        @zip.parse_remote_eocd(self.total_size, range_start, data) {
        Ok(p) => p
        Err(e) =>
          return self.fail_session(
            WaczError(
              "failed to parse remote WACZ ZIP EOCD: \{Debug::to_repr(e).to_string()}",
            ),
          )
      }
      self.dir_plan = Some(plan)
      if plan.cd_in_tail {
        let rel_start_i64 = plan.cd_offset - range_start
        let data_len_i64 = data.length().to_int64()
        if rel_start_i64 < 0L ||
          plan.cd_size < 0L ||
          rel_start_i64 > data_len_i64 ||
          plan.cd_size > data_len_i64 - rel_start_i64 {
          return self.fail_session(
            WaczError("ZIP Central Directory slice exceeds fetched tail window"),
          )
        }
        let rel_start = rel_start_i64.to_int()
        let rel_end = (rel_start_i64 + plan.cd_size).to_int()
        self.on_central_directory_ready(data[rel_start:rel_end], plan)
      } else {
        self.phase = AwaitCd
        Ok(())
      }
    }
    AwaitCd => {
      if tag != "cd" {
        return Err(
          WaczError(
            "expected range tag \"cd\" in AwaitCd phase, got \"\{tag}\"",
          ),
        )
      }
      let plan = match self.dir_plan {
        Some(p) => p
        None =>
          return self.fail_session(
            WaczError("internal error: missing ZIP directory plan in AwaitCd"),
          )
      }
      if range_start != plan.cd_range.start {
        return self.fail_session(
          WaczError(
            "Central Directory range_start mismatch: expected \{plan.cd_range.start.to_string()}, got \{range_start.to_string()}",
          ),
        )
      }
      if data.length().to_int64() != plan.cd_range.length() {
        return self.fail_session(
          WaczError(
            "Central Directory byte length mismatch: expected \{plan.cd_range.length().to_string()}, got \{data.length().to_string()}",
          ),
        )
      }
      self.fetched_bytes = self.fetched_bytes + data.length().to_int64()
      self.request_count = self.request_count + 1
      self.round_trips = self.round_trips + 1
      self.on_central_directory_ready(data, plan)
    }
    AwaitManifests => {
      let req = match self.pending_manifest_tags.get(tag) {
        Some(r) => r
        None =>
          return Err(
            WaczError("unexpected range tag in AwaitManifests phase: \{tag}"),
          )
      }
      if self.received_manifest_tags.contains(tag) {
        return Err(WaczError("duplicate range supplied for tag: \{tag}"))
      }
      if range_start != req.range.start ||
        data.length().to_int64() != req.range.length() {
        return self.fail_session(
          WaczError(
            "range mismatch for \{tag}: expected start=\{req.range.start.to_string()} len=\{req.range.length().to_string()}, got start=\{range_start.to_string()} len=\{data.length().to_string()}",
          ),
        )
      }
      self.fetched_bytes = self.fetched_bytes + data.length().to_int64()
      self.request_count = self.request_count + 1

      if tag.has_prefix("file:") {
        let path = tag[5:tag.length()].to_owned()
        let meta = match self.entries_by_name.get(path) {
          Some(m) => m
          None =>
            return self.fail_session(
              WaczError("missing ZIP entry metadata for \{path}"),
            )
        }
        match @zip.extract_from_lfh_window(meta, range_start, data) {
          Ok((plain, _)) => self.fetched_files[path] = plain
          Err(e) =>
            return self.fail_session(
              WaczError(
                "failed extracting remote WACZ entry \{path}: \{Debug::to_repr(e).to_string()}",
              ),
            )
        }
      } else if tag.has_prefix("lfh:") {
        let path = tag[4:tag.length()].to_owned()
        let meta = match self.entries_by_name.get(path) {
          Some(m) => m
          None =>
            return self.fail_session(
              WaczError("missing ZIP entry metadata for \{path}"),
            )
        }
        let verified_off = match @zip.parse_lfh_data_offset(meta, data) {
          Ok(off) => off
          Err(e) =>
            return self.fail_session(
              WaczError(
                "failed verifying LFH for WACZ archive \{path}: \{Debug::to_repr(e).to_string()}",
              ),
            )
        }
        match self.dir_plan {
          Some(plan) =>
            if verified_off > plan.cd_offset ||
              meta.compressed_size > plan.cd_offset - verified_off {
              return self.fail_session(
                WaczError(
                  "verified LFH data offset places archive \{path} past Central Directory",
                ),
              )
            }
          None => ()
        }
        self.verified_archive_data_offsets[path] = verified_off
      } else {
        return self.fail_session(
          WaczError("internal error: unrecognized manifest tag \{tag}"),
        )
      }

      self.received_manifest_tags[tag] = true
      self.remaining_manifests = self.remaining_manifests - 1
      if self.remaining_manifests == 0 {
        self.round_trips = self.round_trips + 1
        self.verify_and_build_index()
      } else {
        Ok(())
      }
    }
  }
}

///|
/// Queries all CDXJ entries matching a SURT prefix (or HTTP/HTTPS/FTP URL prefix) once `IndexReady`.
pub fn WaczRemoteSession::lookup_prefix(
  self : WaczRemoteSession,
  prefix : String,
) -> Array[@cdxj.CdxjEntry] {
  match self.cdxj_index {
    None => []
    Some(idx) => {
      let clean = prefix.trim().to_owned()
      if clean.is_empty() {
        idx.entries()
      } else {
        let lower = ascii_lower_str(clean)
        if lower.has_prefix("http://") ||
          lower.has_prefix("https://") ||
          lower.has_prefix("ftp://") {
          match @surt.to_surt(clean) {
            Ok(s) => idx.lookup_prefix(s)
            Err(_) => idx.lookup_prefix(clean)
          }
        } else {
          idx.lookup_prefix(clean)
        }
      }
    }
  }
}

///|
/// Queries the CDXJ entry for `url` closest in capture time to `timestamp`
/// (accepts both 14-digit CDXJ timestamps and ISO 8601 / RFC 3339 timestamps).
pub fn WaczRemoteSession::lookup_closest(
  self : WaczRemoteSession,
  url : String,
  timestamp : String,
) -> @cdxj.CdxjEntry? {
  match self.cdxj_index {
    None => None
    Some(idx) => {
      let norm_ts = match normalize_timestamp(timestamp) {
        Some(t) => t
        None => timestamp
      }
      idx.lookup_closest(url, norm_ts)
    }
  }
}

///|
/// Plans a targeted HTTP `206` byte-range fetch for the closest capture of `(url, timestamp)`.
pub fn WaczRemoteSession::request_replay(
  self : WaczRemoteSession,
  url : String,
  timestamp : String,
) -> Result[RemoteRangeRequest, PipelineError] {
  match self.phase {
    Ready => ()
    FailedState(err) => return Err(err)
    _ => return Err(WaczError("WACZ remote session index is not ready yet"))
  }
  match self.lookup_closest(url, timestamp) {
    Some(entry) => self.request_replay_entry(entry)
    None => Err(WaczError("no CDXJ capture found for URL: \{url}"))
  }
}

///|
/// Plans a targeted HTTP `206` byte-range fetch for an explicit verified `CdxjEntry`.
pub fn WaczRemoteSession::request_replay_entry(
  self : WaczRemoteSession,
  entry : @cdxj.CdxjEntry,
) -> Result[RemoteRangeRequest, PipelineError] {
  match self.phase {
    Ready => ()
    FailedState(err) => return Err(err)
    _ => return Err(WaczError("WACZ remote session index is not ready yet"))
  }
  if !is_safe_bare_filename(entry.filename) {
    return Err(
      WaczError("CDXJ entry has unsafe archive filename: \{entry.filename}"),
    )
  }
  let archive_path = "archive/" + entry.filename
  if !self.verified_archive_sizes.contains(archive_path) {
    return Err(
      WaczError(
        "CDXJ entry references undeclared WACZ archive: \{archive_path}",
      ),
    )
  }
  let meta = match self.entries_by_name.get(archive_path) {
    Some(m) => m
    None =>
      return Err(
        WaczError("missing ZIP entry metadata for archive: \{archive_path}"),
      )
  }
  if meta.compression_method != 0 {
    return Err(
      WaczError(
        "remote HTTP 206 member replay requires PKWARE STORE (method=0) archive, but \{archive_path} uses compression method \{meta.compression_method.to_string()}",
      ),
    )
  }
  let verified_data_offset = match
    self.verified_archive_data_offsets.get(archive_path) {
    Some(off) => off
    None =>
      return Err(
        WaczError(
          "missing verified LFH data offset for archive: \{archive_path}",
        ),
      )
  }
  let range = match
    @zip.plan_store_member_range(
      meta,
      verified_data_offset,
      entry.offset,
      entry.length,
    ) {
    Ok(r) => r
    Err(e) =>
      return Err(
        WaczError(
          "failed to plan HTTP 206 replay range for \{archive_path}: \{Debug::to_repr(e).to_string()}",
        ),
      )
  }
  self.pending_replay = Some({ cdxj_entry: entry, archive_path, range, })
  Ok({
    tag: "replay",
    range,
    purpose: "Single WARC member HTTP 206 fetch: " + entry.url,
  })
}

///|
/// Decodes the fetched HTTP `206` WARC member bytes corresponding to the last `request_replay` call.
pub fn WaczRemoteSession::supply_replay_range(
  self : WaczRemoteSession,
  data : BytesView,
) -> Result[WaczRemoteReplay, PipelineError] {
  let pending = match self.pending_replay {
    Some(p) => {
      self.pending_replay = None
      p
    }
    None =>
      return Err(
        WaczError(
          "no pending replay range request; call request_replay or request_replay_entry first",
        ),
      )
  }
  self.fetched_bytes = self.fetched_bytes + data.length().to_int64()
  self.request_count = self.request_count + 1
  self.round_trips = self.round_trips + 1

  if data.length().to_int64() != pending.range.length() {
    return Err(
      WaczError(
        "replay range byte length mismatch for \{pending.archive_path}: expected \{pending.range.length().to_string()} bytes, got \{data.length().to_string()}",
      ),
    )
  }

  let is_gz_magic = remote_has_gzip_magic(data)
  let is_gz_path = ascii_lower_str(pending.archive_path).has_suffix(".gz")
  let parsed_records = if is_gz_path {
    if !is_gz_magic {
      return Err(
        WaczError(
          "replay range slice for .gz archive lacks RFC 1952 gzip magic bytes: \{pending.archive_path}",
        ),
      )
    }
    match @codec.parse_all_gz(data) {
      Ok(recs) => recs
      Err(e) =>
        return Err(
          WaczError(
            "failed parsing remote .warc.gz replay member: \{Debug::to_repr(e).to_string()}",
          ),
        )
    }
  } else if is_gz_magic {
    match @codec.parse_all_gz(data) {
      Ok(recs) => recs
      Err(e) =>
        return Err(
          WaczError(
            "failed parsing remote gzipped WARC replay member: \{Debug::to_repr(e).to_string()}",
          ),
        )
    }
  } else {
    match @codec.parse_all(data) {
      Ok(recs) => recs
      Err(e) =>
        return Err(
          WaczError(
            "failed parsing remote plain WARC replay member: \{Debug::to_repr(e).to_string()}",
          ),
        )
    }
  }

  if parsed_records.is_empty() {
    return Err(
      WaczError(
        "remote replay range decoded zero WARC records for \{pending.archive_path}",
      ),
    )
  }
  let record = parsed_records[0]
  let warc_mime = match record.header.content_type() {
    Some(ct) => strip_mime_params(ct)
    None => pending.cdxj_entry.mime
  }

  let mut http_status : Int32? = None
  let mut mime : String? = warc_mime
  let mut http_headers_text = ""
  let mut body_bytes = record.payload

  match record.header.warc_type() {
    Some(@header.Response) =>
      match @http_payload.parse_http_response(record.payload) {
        Ok(resp) => {
          http_status = Some(resp.status_code)
          mime = match resp.content_type_mime() {
            Some(m) => Some(m)
            None => warc_mime
          }
          http_headers_text = remote_format_http_headers(resp)
          let entity = match @http_payload.extract_entity_body(resp) {
            Ok(ent) => ent
            Err(e) =>
              return Err(
                WaczError(
                  "failed decoding HTTP entity body for replay: \{Debug::to_repr(e).to_string()}",
                ),
              )
          }
          if !entity.is_empty() &&
            remote_has_gzip_content_encoding(resp.headers) &&
            remote_has_gzip_magic(entity) {
            match @gzip.decompress(entity) {
              Ok(plain) => body_bytes = plain
              Err(e) =>
                return Err(
                  WaczError(
                    "failed decompressing HTTP Content-Encoding: gzip replay body: \{Debug::to_repr(e).to_string()}",
                  ),
                )
            }
          } else {
            body_bytes = entity
          }
        }
        Err(_) => ()
      }
    Some(@header.Revisit) =>
      match @http_payload.parse_http_response(record.payload) {
        Ok(resp) => {
          http_status = Some(resp.status_code)
          mime = match resp.content_type_mime() {
            Some(m) => Some(m)
            None => warc_mime
          }
          http_headers_text = remote_format_http_headers(resp)
          body_bytes = resp.body
        }
        Err(_) => ()
      }
    _ => ()
  }

  let body_text = @utf8.decode_lossy(body_bytes)
  Ok({
    cdxj_entry: pending.cdxj_entry,
    archive_path: pending.archive_path,
    range: pending.range,
    record,
    http_status,
    mime,
    http_headers_text,
    body_bytes,
    body_text,
    stats: self.stats(),
  })
}

///|
fn remote_slice_bytes(
  raw : BytesView,
  range : @zip.ByteRange,
) -> Result[BytesView, PipelineError] {
  let total = raw.length().to_int64()
  if range.start < 0L ||
    range.end_inclusive < range.start ||
    range.end_inclusive >= total {
    return Err(
      WaczError(
        "simulated HTTP 206 range out of bounds: \{range.start.to_string()}..\{range.end_inclusive.to_string()} (total=\{total.to_string()})",
      ),
    )
  }
  let start_i = range.start.to_int()
  let end_excl = (range.end_inclusive + 1L).to_int()
  Ok(raw[start_i:end_excl])
}

///|
/// Simulates a full remote HTTP `206 Partial Content` `.wacz` Time Machine session
/// in memory by slicing `wacz_bytes` on each `RemoteRangeRequest`, returning the
/// verified index, decoded single-record replay, and full ordered range request log.
pub fn simulate_remote_wacz_replay(
  wacz_bytes : BytesView,
  url : String,
  timestamp : String,
  tail_bytes~ : Int64 = 65558L,
) -> Result[
  (WaczRemoteIndex, WaczRemoteReplay, Array[RemoteRangeRequest]),
  PipelineError,
] {
  let total_size = wacz_bytes.length().to_int64()
  let session = match WaczRemoteSession::new(total_size, tail_bytes~) {
    Ok(s) => s
    Err(e) => return Err(e)
  }
  let request_log : Array[RemoteRangeRequest] = []
  let mut ready_idx_opt : WaczRemoteIndex? = None
  let mut steps = 0
  while steps < 16 {
    steps = steps + 1
    match session.next_step() {
      NeedRanges(reqs) => {
        if reqs.is_empty() {
          return Err(
            WaczError("remote WACZ session emitted empty NeedRanges batch"),
          )
        }
        for req in reqs {
          request_log.push(req)
          let slice = match remote_slice_bytes(wacz_bytes, req.range) {
            Ok(s) => s
            Err(e) => return Err(e)
          }
          match session.supply_range(req.tag, req.range.start, slice) {
            Ok(_) => ()
            Err(e) => return Err(e)
          }
        }
      }
      IndexReady(idx) => {
        ready_idx_opt = Some(idx)
        break
      }
      Failed(err) => return Err(err)
    }
  }
  let index = match ready_idx_opt {
    Some(idx) => idx
    None =>
      return Err(WaczError("remote WACZ session did not reach IndexReady"))
  }
  let replay_req = match session.request_replay(url, timestamp) {
    Ok(r) => r
    Err(e) => return Err(e)
  }
  request_log.push(replay_req)
  let replay_slice = match remote_slice_bytes(wacz_bytes, replay_req.range) {
    Ok(s) => s
    Err(e) => return Err(e)
  }
  let replay = match session.supply_replay_range(replay_slice) {
    Ok(r) => r
    Err(e) => return Err(e)
  }
  Ok((index, replay, request_log))
}
