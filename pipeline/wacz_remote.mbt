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
/// Resource limits enforced by `WaczRemoteSession` before issuing or decoding HTTP `206` Range requests.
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
/// Returns default resource limits for remote HTTP `206` `.wacz` sessions.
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
struct WaczRemoteSession {
  total_size : Int64
  limits : RemoteSessionLimits
  mut phase : RemotePhase
  tail_range : @zip.ByteRange
  mut dir_plan : @zip.ZipRemoteDirPlan?
  mut entries : Array[@zip.ZipEntryMeta]
  entries_by_name : Map[String, @zip.ZipEntryMeta]
  mut pending_manifest_reqs : Array[RemoteRangeRequest]
  pending_manifest_tags : Map[String, RemoteRangeRequest]
  received_manifest_tags : Map[String, Bool]
  retried_manifest_tags : Map[String, Bool]
  mut manifest_retry_round_counted : Bool
  mut remaining_manifests : Int32
  mut planned_manifest_compressed_bytes : Int64
  mut planned_manifest_uncompressed_bytes : Int64
  mut planned_manifest_wire_bytes : Int64
  mut fetched_manifest_bytes : Int64
  mut fetched_manifest_wire_bytes : Int64
  mut planned_manifest_request_count : Int32
  fetched_files : Map[String, Bytes]
  verified_entry_data_offsets : Map[String, Int64]
  verified_archive_data_offsets : Map[String, Int64]
  verified_archive_sizes : Map[String, Int64]
  mut ready_index : WaczRemoteIndex?
  mut cdxj_index : @cdxj.CdxjIndex?
  mut pending_replay : PendingReplay?
  mut fetched_bytes : Int64
  mut request_count : Int32
  mut round_trips : Int32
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
fn remote_is_empty_dir_entry(meta : @zip.ZipEntryMeta) -> Bool {
  meta.name.has_suffix("/") &&
  meta.compression_method == 0 &&
  meta.compressed_size == 0L &&
  meta.uncompressed_size == 0L
}

///|
fn remote_lfh_total_header_len(
  meta : @zip.ZipEntryMeta,
  data : BytesView,
) -> Int64? {
  if data.length() < 30 {
    return None
  }
  if data[0] != b'\x50' ||
    data[1] != b'\x4b' ||
    data[2] != b'\x03' ||
    data[3] != b'\x04' {
    return None
  }
  let lfh_name_len = data[26].to_int() | (data[27].to_int() << 8)
  let expected_name_len = @utf8.encode(meta.name).length()
  if lfh_name_len != expected_name_len {
    return None
  }
  let lfh_extra_len = data[28].to_int() | (data[29].to_int() << 8)
  Some(30L + lfh_name_len.to_int64() + lfh_extra_len.to_int64())
}

///|
fn remote_normalize_cdxj_digest(raw : String) -> String {
  let clean = raw.trim().to_owned()
  if clean.contains(":") {
    clean
  } else if clean.length() == 32 || clean.length() == 40 {
    "sha1:" + clean
  } else if clean.length() == 52 || clean.length() == 56 || clean.length() == 64 {
    "sha256:" + clean
  } else {
    clean
  }
}

///|
fn remote_parse_normalized_digest(
  raw : String,
) -> Result[@digest.WarcDigest, @digest.DigestError] {
  match @digest.parse_warc_digest(remote_normalize_cdxj_digest(raw)) {
    Ok(@digest.Other(algo, _)) =>
      Err(@digest.InvalidAlgorithm("unsupported digest algorithm: \{algo}"))
    other => other
  }
}

///|
fn remote_validate_warc_digest_header(
  raw : String,
) -> Result[Unit, @digest.DigestError] {
  match @digest.parse_warc_digest(raw) {
    Ok(@digest.Other(algo, _)) =>
      Err(@digest.InvalidAlgorithm("unsupported digest algorithm: \{algo}"))
    Ok(_) => Ok(())
    Err(e) => Err(e)
  }
}

///|
fn remote_digests_equal(a : String, b : String) -> Bool {
  match (remote_parse_normalized_digest(a), remote_parse_normalized_digest(b)) {
    (Ok(@digest.Md5(x)), Ok(@digest.Md5(y))) => x == y
    (Ok(@digest.Sha1(x)), Ok(@digest.Sha1(y))) => x == y
    (Ok(@digest.Sha256(x)), Ok(@digest.Sha256(y))) => x == y
    (Ok(@digest.Sha384(x)), Ok(@digest.Sha384(y))) => x == y
    (Ok(@digest.Sha512(x)), Ok(@digest.Sha512(y))) => x == y
    _ => false
  }
}

///|
fn remote_verify_warc_payload_digest(
  hdr : @header.WarcHeader,
  data : BytesView,
  is_truncated : Bool,
  archive_path : String,
  raw_body? : BytesView,
) -> Result[Unit, PipelineError] {
  match hdr.payload_digest() {
    None => Ok(())
    Some(pd) =>
      if is_truncated {
        match remote_validate_warc_digest_header(pd) {
          Ok(_) => Ok(())
          Err(@digest.InvalidAlgorithm(msg)) =>
            Err(
              WaczError(
                "remote replay unsupported WARC-Payload-Digest algorithm: \{msg}",
              ),
            )
          Err(e) =>
            Err(
              WaczError(
                "remote replay cryptographic digest mismatch: invalid WARC-Payload-Digest (\{Debug::to_repr(e).to_string()})",
              ),
            )
        }
      } else {
        match @digest.verify_warc_digest(pd, data) {
          Ok(true) => Ok(())
          Ok(false) =>
            match raw_body {
              Some(raw) if @digest.verify_warc_digest(pd, raw) == Ok(true) =>
                Ok(())
              _ =>
                Err(
                  WaczError(
                    "remote replay cryptographic digest mismatch: WARC-Payload-Digest failed for \{archive_path}",
                  ),
                )
            }
          Err(@digest.InvalidAlgorithm(msg)) =>
            Err(
              WaczError(
                "remote replay unsupported WARC-Payload-Digest algorithm: \{msg}",
              ),
            )
          Err(e) =>
            Err(
              WaczError(
                "remote replay cryptographic digest mismatch: invalid WARC-Payload-Digest (\{Debug::to_repr(e).to_string()})",
              ),
            )
        }
      }
  }
}

///|
fn remote_verify_cdxj_mime(
  expected_opt : String?,
  actual_opt : String?,
  archive_path : String,
  allow_revisit_marker~ : Bool = false,
) -> Result[Unit, PipelineError] {
  let expected_norm = match expected_opt {
    Some(raw) => strip_mime_params(raw)
    None => None
  }
  match expected_norm {
    None => Ok(())
    Some(exp_m) =>
      if exp_m == "-" ||
        exp_m == "unk" ||
        (allow_revisit_marker && exp_m == "warc/revisit") {
        Ok(())
      } else {
        let actual_norm = match actual_opt {
          Some(raw) => strip_mime_params(raw)
          None => None
        }
        match actual_norm {
          Some(act_m) if act_m == exp_m => Ok(())
          Some(act_m) =>
            Err(
              WaczError(
                "remote replay MIME mismatch: expected \{exp_m}, got \{act_m} for \{archive_path}",
              ),
            )
          None =>
            Err(
              WaczError(
                "remote replay MIME mismatch: expected \{exp_m}, got <missing> for \{archive_path}",
              ),
            )
        }
      }
  }
}

///|
fn remote_is_valid_hash_uri(s : String) -> Bool {
  let lower = ascii_lower_str(s)
  let prefix_len = if lower.has_prefix("sha256:") {
    7
  } else if lower.has_prefix("md5:") {
    4
  } else {
    return false
  }
  let expected_len = if prefix_len == 7 { 71 } else { 36 }
  if lower.length() != expected_len {
    return false
  }
  for i in prefix_len..<expected_len {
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
fn remote_normalize_cdxj_timestamp(raw : String) -> String? {
  let s = raw.trim().to_owned()
  if s.length() < 14 || s.length() > 17 {
    return None
  }
  for i in 0..<s.length() {
    let c = s[i].to_int()
    if c < 48 || c > 57 {
      return None
    }
  }
  let base = s[0:14].to_owned()
  match @header.WarcDate::parse_cdxj_timestamp(base) {
    Ok(_) => Some(base)
    Err(_) => None
  }
}

///|
fn remote_timestamp_epoch_seconds(raw : String) -> Int64? {
  let norm = match remote_normalize_cdxj_timestamp(raw) {
    Some(v) => v
    None => return None
  }
  let wd = match @header.WarcDate::parse_cdxj_timestamp(norm) {
    Ok(v) => v
    Err(_) => return None
  }
  let y = if wd.month <= 2 {
    (wd.year - 1).to_int64()
  } else {
    wd.year.to_int64()
  }
  let era = if y >= 0L { y / 400L } else { (y - 399L) / 400L }
  let yoe = y - era * 400L
  let adj_m = wd.month + (if wd.month > 2 { -3 } else { 9 })
  let doy = (153L * adj_m.to_int64() + 2L) / 5L + wd.day.to_int64() - 1L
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
fn remote_pick_closest(
  matches : Array[@cdxj.CdxjEntry],
  timestamp : String,
) -> @cdxj.CdxjEntry? {
  if matches.is_empty() {
    return None
  }
  let target_sec = match remote_timestamp_epoch_seconds(timestamp) {
    Some(v) => v
    None => return Some(matches[0])
  }
  let max_diff = 9223372036854775807L
  let mut best = matches[0]
  let mut best_diff = match remote_timestamp_epoch_seconds(best.timestamp) {
    Some(v) => (v - target_sec).abs()
    None => max_diff
  }
  for i in 1..<matches.length() {
    let cand = matches[i]
    let diff = match remote_timestamp_epoch_seconds(cand.timestamp) {
      Some(v) => (v - target_sec).abs()
      None => max_diff
    }
    if diff < best_diff {
      best = cand
      best_diff = diff
    }
  }
  Some(best)
}

///|
fn remote_lookup_closest_by_url(
  entries : Array[@cdxj.CdxjEntry],
  url : String,
  timestamp : String,
) -> @cdxj.CdxjEntry? {
  let matches : Array[@cdxj.CdxjEntry] = []
  for e in entries {
    if e.url == url {
      matches.push(e)
    }
  }
  if matches.is_empty() {
    for e in entries {
      if @surt.uris_equivalent(e.url, url) {
        matches.push(e)
      }
    }
  }
  if matches.is_empty() {
    let lower_url = ascii_lower_str(url)
    for e in entries {
      if ascii_lower_str(e.url) == lower_url {
        matches.push(e)
      }
    }
  }
  remote_pick_closest(matches, timestamp)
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
  tail_bytes~ : Int64 = 65664L,
  limits~ : RemoteSessionLimits = RemoteSessionLimits::default(),
) -> Result[WaczRemoteSession, PipelineError] {
  if limits.max_cd_bytes < 0L ||
    limits.max_manifest_bytes < 0L ||
    limits.max_manifest_requests < 0 ||
    limits.max_total_index_bytes < 0 ||
    limits.max_replay_compressed_bytes < 0L ||
    limits.max_replay_uncompressed_bytes < 0 ||
    limits.max_http_gzip_bytes < 0 {
    return Err(WaczError("RemoteSessionLimits fields must be non-negative"))
  }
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
    limits,
    phase: AwaitTail,
    tail_range,
    dir_plan: None,
    entries: [],
    entries_by_name: Map([]),
    pending_manifest_reqs: [],
    pending_manifest_tags: Map([]),
    received_manifest_tags: Map([]),
    retried_manifest_tags: Map([]),
    manifest_retry_round_counted: false,
    remaining_manifests: 0,
    planned_manifest_compressed_bytes: 0L,
    planned_manifest_uncompressed_bytes: 0L,
    planned_manifest_wire_bytes: 0L,
    fetched_manifest_bytes: 0L,
    fetched_manifest_wire_bytes: 0L,
    planned_manifest_request_count: 0,
    fetched_files: Map([]),
    verified_entry_data_offsets: Map([]),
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
) -> Result[Unit, PipelineError] {
  if !self.pending_manifest_tags.contains(req.tag) {
    if self.planned_manifest_request_count >= self.limits.max_manifest_requests {
      return self.fail_session(
        WaczError(
          "remote WACZ manifest/LFH request count exceeds max_manifest_requests limit (\{self.limits.max_manifest_requests.to_string()})",
        ),
      )
    }
    let wire_len = req.range.length()
    if wire_len > self.limits.max_manifest_bytes {
      return self.fail_session(
        WaczError(
          "remote WACZ manifest/LFH range fetch for \{req.tag} (\{wire_len.to_string()} bytes) exceeds max_manifest_bytes limit (\{self.limits.max_manifest_bytes.to_string()})",
        ),
      )
    }
    let max_total_manifest = self.max_total_manifest_bytes()
    if wire_len > max_total_manifest - self.planned_manifest_wire_bytes {
      return self.fail_session(
        WaczError(
          "cumulative remote WACZ manifest/LFH wire bytes exceed total_manifest_bytes limit (\{max_total_manifest.to_string()})",
        ),
      )
    }
    self.planned_manifest_wire_bytes = self.planned_manifest_wire_bytes +
      wire_len
    self.planned_manifest_request_count = self.planned_manifest_request_count +
      1
    self.pending_manifest_reqs.push(req)
    self.pending_manifest_tags[req.tag] = req
  }
  Ok(())
}

///|
fn WaczRemoteSession::max_total_manifest_bytes(
  self : WaczRemoteSession,
) -> Int64 {
  let i64_max = 9223372036854775807L
  if self.limits.max_manifest_bytes > i64_max / 4L {
    i64_max
  } else {
    self.limits.max_manifest_bytes * 4L
  }
}

///|
fn WaczRemoteSession::queue_manifest_file_fetch(
  self : WaczRemoteSession,
  meta : @zip.ZipEntryMeta,
  plan : @zip.ZipRemoteDirPlan,
  purpose : String,
) -> Result[Unit, PipelineError] {
  if meta.compressed_size > self.limits.max_manifest_bytes {
    return self.fail_session(
      WaczError(
        "remote WACZ manifest/index entry \{meta.name} compressed size (\{meta.compressed_size.to_string()} bytes) exceeds max_manifest_bytes limit (\{self.limits.max_manifest_bytes.to_string()})",
      ),
    )
  }
  if meta.uncompressed_size > self.limits.max_total_index_bytes.to_int64() {
    return self.fail_session(
      WaczError(
        "remote WACZ manifest/index entry \{meta.name} uncompressed size (\{meta.uncompressed_size.to_string()} bytes) exceeds max_total_index_bytes limit (\{self.limits.max_total_index_bytes.to_string()})",
      ),
    )
  }
  let file_tag = "file:" + meta.name
  if self.pending_manifest_tags.contains(file_tag) {
    return Ok(())
  }
  let max_total_manifest = self.max_total_manifest_bytes()
  if meta.compressed_size >
    max_total_manifest - self.planned_manifest_compressed_bytes {
    return self.fail_session(
      WaczError(
        "cumulative remote WACZ manifest/index compressed bytes exceed total_manifest_bytes limit (\{max_total_manifest.to_string()})",
      ),
    )
  }
  if meta.uncompressed_size >
    max_total_manifest - self.planned_manifest_uncompressed_bytes {
    return self.fail_session(
      WaczError(
        "cumulative remote WACZ manifest/index uncompressed bytes exceed total_manifest_bytes limit (\{max_total_manifest.to_string()})",
      ),
    )
  }
  let hdr_est = 30L +
    @utf8.encode(meta.name).length().to_int64() +
    meta.extra_field_length.to_int64()
  let per_req_rem = if hdr_est > self.limits.max_manifest_bytes ||
    meta.compressed_size > self.limits.max_manifest_bytes - hdr_est {
    0L
  } else {
    self.limits.max_manifest_bytes - hdr_est - meta.compressed_size
  }
  let cum_budget = max_total_manifest - self.planned_manifest_wire_bytes
  let cum_rem = if hdr_est > cum_budget ||
    meta.compressed_size > cum_budget - hdr_est {
    0L
  } else {
    cum_budget - hdr_est - meta.compressed_size
  }
  let min_rem = if per_req_rem < cum_rem { per_req_rem } else { cum_rem }
  let lfh_extra_slack = if min_rem >= 256L {
    256L
  } else if min_rem > 0L {
    min_rem
  } else {
    0L
  }
  let range = match
    @zip.plan_entry_fetch(
      meta,
      self.total_size,
      lfh_extra_slack~,
      cd_offset=plan.cd_offset,
    ) {
    Ok(r) => r
    Err(e) =>
      return self.fail_session(
        WaczError(
          "failed to plan range fetch for \{meta.name}: \{Debug::to_repr(e).to_string()}",
        ),
      )
  }
  match self.add_manifest_request({ tag: file_tag, range, purpose, }) {
    Ok(_) => {
      self.planned_manifest_compressed_bytes = self.planned_manifest_compressed_bytes +
        meta.compressed_size
      self.planned_manifest_uncompressed_bytes = self.planned_manifest_uncompressed_bytes +
        meta.uncompressed_size
      Ok(())
    }
    Err(e) => Err(e)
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
  self.pending_manifest_tags.clear()
  self.received_manifest_tags.clear()
  self.retried_manifest_tags.clear()
  self.manifest_retry_round_counted = false
  self.planned_manifest_compressed_bytes = 0L
  self.planned_manifest_uncompressed_bytes = 0L
  self.planned_manifest_wire_bytes = 0L
  self.fetched_manifest_bytes = 0L
  self.fetched_manifest_wire_bytes = 0L
  self.planned_manifest_request_count = 0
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
    match self.queue_manifest_file_fetch(meta, plan, purpose) {
      Ok(_) => ()
      Err(e) => return Err(e)
    }
  }

  for meta in parsed_entries {
    if remote_is_empty_dir_entry(meta) {
      continue
    }
    if meta.name.has_prefix("archive/") {
      let base_range = match @zip.plan_lfh_header_probe(meta, self.total_size) {
        Ok(r) => r
        Err(e) =>
          return self.fail_session(
            WaczError(
              "failed to plan LFH header probe for WACZ archive \{meta.name}: \{Debug::to_repr(e).to_string()}",
            ),
          )
      }
      let range = if meta.compressed_size >= 0xffffffffL ||
        meta.uncompressed_size >= 0xffffffffL {
        let max_end = if plan.cd_offset > 0L && plan.cd_offset < self.total_size {
          plan.cd_offset - 1L
        } else {
          self.total_size - 1L
        }
        let z64_hint = if meta.extra_field_length > 20 {
          meta.extra_field_length.to_int64()
        } else {
          20L
        }
        let want_end = if z64_hint <= max_end - base_range.end_inclusive {
          base_range.end_inclusive + z64_hint
        } else {
          max_end
        }
        match @zip.ByteRange::new(base_range.start, want_end) {
          Ok(r) => r
          Err(_) => base_range
        }
      } else {
        base_range
      }
      match
        self.add_manifest_request({
          tag: "lfh:" + meta.name,
          range,
          purpose: "ZIP Local File Header probe: " + meta.name,
        }) {
        Ok(_) => ()
        Err(e) => return Err(e)
      }
    } else {
      let file_tag = "file:" + meta.name
      if self.pending_manifest_tags.contains(file_tag) {
        continue
      }
      let purpose = if remote_is_index_path(meta.name) {
        "WACZ CDXJ index: " + meta.name
      } else {
        "WACZ auxiliary resource: " + meta.name
      }
      match self.queue_manifest_file_fetch(meta, plan, purpose) {
        Ok(_) => ()
        Err(e) => return Err(e)
      }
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
  match json_get_string(dd_obj, "hash") {
    Some(h) if wacz_hash_matches(h, dp_bytes) => ()
    Some(h) =>
      return self.fail_session(WaczError(wacz_digest_mismatch_message(h)))
    None =>
      return self.fail_session(
        WaczError("datapackage-digest.json missing or malformed hash"),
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
  let mut cumulative_index_bytes = 0L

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
        Some(h) if remote_is_valid_hash_uri(h) => ()
        _ =>
          return self.fail_session(
            WaczError("WACZ archive missing valid sha256/md5 hash for \{path}"),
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
      match json_get_string(robj, "hash") {
        Some(h) if wacz_hash_matches(h, data) => ()
        Some(h) =>
          return self.fail_session(
            WaczError(wacz_hash_mismatch_message(h, path)),
          )
        None =>
          return self.fail_session(
            WaczError("WACZ resource missing hash for \{path}"),
          )
      }
      if path.has_prefix("indexes/") {
        index_paths.push(path)
        let lower_path = ascii_lower_str(path)
        let max_idx_i64 = self.limits.max_total_index_bytes.to_int64()
        let rem_i64 = max_idx_i64 - cumulative_index_bytes
        if rem_i64 < 0L {
          return self.fail_session(
            WaczError(
              "cumulative uncompressed WACZ index bytes exceed max_total_index_bytes limit (\{self.limits.max_total_index_bytes.to_string()})",
            ),
          )
        }
        let idx_raw_opt : Bytes? = if lower_path.has_suffix(".cdx") ||
          lower_path.has_suffix(".cdxj") {
          let idx_len = data.length().to_int64()
          if idx_len > rem_i64 {
            return self.fail_session(
              WaczError(
                "cumulative uncompressed WACZ index bytes exceed max_total_index_bytes limit (\{self.limits.max_total_index_bytes.to_string()})",
              ),
            )
          }
          cumulative_index_bytes = cumulative_index_bytes + idx_len
          Some(data)
        } else if lower_path.has_suffix(".cdx.gz") ||
          lower_path.has_suffix(".cdxj.gz") {
          match @gzip.decompress(data, max_output_bytes=rem_i64.to_int()) {
            Ok(plain) => {
              let plain_len = plain.length().to_int64()
              if plain_len > rem_i64 {
                return self.fail_session(
                  WaczError(
                    "cumulative uncompressed WACZ index bytes exceed max_total_index_bytes limit (\{self.limits.max_total_index_bytes.to_string()})",
                  ),
                )
              }
              cumulative_index_bytes = cumulative_index_bytes + plain_len
              Some(plain)
            }
            Err(e) =>
              return self.fail_session(
                WaczError(
                  "failed decompressing WACZ index \{path}: \{Debug::to_repr(e).to_string()}",
                ),
              )
          }
        } else {
          let idx_len = data.length().to_int64()
          if idx_len > rem_i64 {
            return self.fail_session(
              WaczError(
                "cumulative uncompressed WACZ index bytes exceed max_total_index_bytes limit (\{self.limits.max_total_index_bytes.to_string()})",
              ),
            )
          }
          cumulative_index_bytes = cumulative_index_bytes + idx_len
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

  // Z-OVL2: Re-verify pairwise non-overlap of all non-empty ZIP entries using
  // actual verified LFH data offsets (prevents huge LFH extra fields from shifting
  // one entry's payload across the next entry's local header).
  if self.entries.length() > 1 {
    let cd_off = match self.dir_plan {
      Some(p) => p.cd_offset
      None => -1L
    }
    let spans : Array[(Int64, Int64, String)] = []
    for entry in self.entries {
      let is_empty_dir = entry.name.has_suffix("/") &&
        entry.compression_method == 0 &&
        entry.compressed_size == 0L &&
        entry.uncompressed_size == 0L
      if is_empty_dir {
        continue
      }
      let actual_end = match self.verified_entry_data_offsets.get(entry.name) {
        Some(voff) => voff + entry.compressed_size
        None =>
          entry.local_header_offset +
          30L +
          @utf8.encode(entry.name).length().to_int64() +
          entry.compressed_size
      }
      if cd_off >= 0L && actual_end > cd_off {
        return self.fail_session(
          WaczError(
            "verified ZIP entry data exceeds Central Directory boundary: \{entry.name}",
          ),
        )
      }
      spans.push((entry.local_header_offset, actual_end, entry.name))
    }
    if spans.length() > 1 {
      spans.sort_by(fn(a, b) {
        let c = a.0.compare(b.0)
        if c != 0 {
          c
        } else {
          a.1.compare(b.1)
        }
      })
      for i in 1..<spans.length() {
        let prev = spans[i - 1]
        let cur = spans[i]
        if prev.1 > cur.0 {
          return self.fail_session(
            WaczError(
              "overlapping ZIP entries detected after LFH verification (\{prev.2} \{prev.0.to_string()}..\{prev.1.to_string()} overlaps \{cur.2} \{cur.0.to_string()}..\{cur.1.to_string()})",
            ),
          )
        }
      }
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
  self.fetched_files.clear()
  self.fetched_manifest_bytes = 0L
  self.fetched_manifest_wire_bytes = 0L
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
      if plan.cd_size > self.limits.max_cd_bytes {
        return self.fail_session(
          WaczError(
            "ZIP Central Directory size (\{plan.cd_size.to_string()} bytes) exceeds max_cd_bytes limit (\{self.limits.max_cd_bytes.to_string()})",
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
      let max_total_manifest_wire = self.max_total_manifest_bytes()
      if data.length().to_int64() >
        max_total_manifest_wire - self.fetched_manifest_wire_bytes {
        return self.fail_session(
          WaczError(
            "cumulative fetched remote WACZ manifest/LFH wire bytes exceed total_manifest_bytes limit (\{max_total_manifest_wire.to_string()})",
          ),
        )
      }
      self.fetched_manifest_wire_bytes = self.fetched_manifest_wire_bytes +
        data.length().to_int64()
      let cd_offset = match self.dir_plan {
        Some(p) => p.cd_offset
        None => -1L
      }

      if tag.has_prefix("file:") {
        let path = tag[5:tag.length()].to_owned()
        let meta = match self.entries_by_name.get(path) {
          Some(m) => m
          None =>
            return self.fail_session(
              WaczError("missing ZIP entry metadata for \{path}"),
            )
        }
        let max_total_manifest = self.max_total_manifest_bytes()
        let rem_manifest_i64 = max_total_manifest - self.fetched_manifest_bytes
        if rem_manifest_i64 < 0L {
          return self.fail_session(
            WaczError(
              "cumulative fetched remote WACZ manifest/index bytes exceed total_manifest_bytes limit (\{max_total_manifest.to_string()})",
            ),
          )
        }
        let max_idx_i64 = self.limits.max_total_index_bytes.to_int64()
        let eff_limit_i64 = if rem_manifest_i64 < max_idx_i64 {
          rem_manifest_i64
        } else {
          max_idx_i64
        }
        let eff_max_output : Int32 = if eff_limit_i64 > 2147483647L {
          2147483647
        } else {
          eff_limit_i64.to_int()
        }
        match
          @zip.extract_from_lfh_window(
            meta,
            range_start,
            data,
            max_output_bytes=eff_max_output,
            cd_offset~,
          ) {
          Ok((plain, verified_off)) => {
            if plain.length().to_int64() >
              max_total_manifest - self.fetched_manifest_bytes {
              return self.fail_session(
                WaczError(
                  "cumulative fetched remote WACZ manifest/index bytes exceed total_manifest_bytes limit (\{max_total_manifest.to_string()})",
                ),
              )
            }
            self.fetched_manifest_bytes = self.fetched_manifest_bytes +
              plain.length().to_int64()
            self.fetched_files[path] = plain
            self.verified_entry_data_offsets[path] = verified_off
          }
          Err(@zip.TruncatedEntry(_)) if !self.retried_manifest_tags.contains(
              tag,
            ) => {
            let verified_data_offset_opt : Int64? = match
              @zip.parse_lfh_data_offset(meta, data, cd_offset~) {
              Ok(off) => Some(off)
              Err(@zip.TruncatedEntry(_)) =>
                match remote_lfh_total_header_len(meta, data) {
                  Some(full_hdr_len) if full_hdr_len <=
                    9223372036854775807L - meta.local_header_offset =>
                    Some(meta.local_header_offset + full_hdr_len)
                  _ => None
                }
              Err(e) =>
                return self.fail_session(
                  WaczError(
                    "failed extracting remote WACZ entry \{path}: \{Debug::to_repr(e).to_string()}",
                  ),
                )
            }
            match verified_data_offset_opt {
              Some(verified_data_offset) => {
                let fetched_end_excl = range_start + data.length().to_int64()
                let upper_bound = if cd_offset >= 0L &&
                  cd_offset < self.total_size {
                  cd_offset
                } else {
                  self.total_size
                }
                if verified_data_offset <= upper_bound &&
                  meta.compressed_size <= upper_bound - verified_data_offset {
                  let needed_end_excl = verified_data_offset +
                    meta.compressed_size
                  if needed_end_excl > fetched_end_excl {
                    let retry_range = match
                      @zip.ByteRange::new(
                        meta.local_header_offset,
                        needed_end_excl - 1L,
                      ) {
                      Ok(r) => r
                      Err(e) =>
                        return self.fail_session(
                          WaczError(
                            "failed planning LFH extra-field retry range for \{path}: \{Debug::to_repr(e).to_string()}",
                          ),
                        )
                    }
                    if self.planned_manifest_request_count >=
                      self.limits.max_manifest_requests {
                      return self.fail_session(
                        WaczError(
                          "remote WACZ manifest/LFH request count with retry for \{path} exceeds max_manifest_requests limit (\{self.limits.max_manifest_requests.to_string()})",
                        ),
                      )
                    }
                    if retry_range.length() > self.limits.max_manifest_bytes {
                      return self.fail_session(
                        WaczError(
                          "LFH extra-field retry range for \{path} (\{retry_range.length().to_string()} bytes) exceeds max_manifest_bytes limit (\{self.limits.max_manifest_bytes.to_string()})",
                        ),
                      )
                    }
                    if retry_range.length() >
                      max_total_manifest - self.planned_manifest_wire_bytes {
                      return self.fail_session(
                        WaczError(
                          "cumulative remote WACZ manifest/LFH wire bytes with retry for \{path} exceed total_manifest_bytes limit (\{max_total_manifest.to_string()})",
                        ),
                      )
                    }
                    self.planned_manifest_wire_bytes = self.planned_manifest_wire_bytes +
                      retry_range.length()
                    self.planned_manifest_request_count = self.planned_manifest_request_count +
                      1
                    let retry_req : RemoteRangeRequest = {
                      tag,
                      range: retry_range,
                      purpose: req.purpose,
                    }
                    self.retried_manifest_tags[tag] = true
                    self.pending_manifest_tags[tag] = retry_req
                    for i in 0..<self.pending_manifest_reqs.length() {
                      if self.pending_manifest_reqs[i].tag == tag {
                        self.pending_manifest_reqs[i] = retry_req
                        break
                      }
                    }
                    if !self.manifest_retry_round_counted {
                      self.round_trips = self.round_trips + 1
                      self.manifest_retry_round_counted = true
                    }
                    return Ok(())
                  }
                }
                return self.fail_session(
                  WaczError(
                    "failed extracting remote WACZ entry \{path}: truncated LFH window",
                  ),
                )
              }
              None =>
                return self.fail_session(
                  WaczError(
                    "failed extracting remote WACZ entry \{path}: truncated LFH window",
                  ),
                )
            }
          }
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
        let verified_off = match
          @zip.parse_lfh_data_offset(meta, data, cd_offset~) {
          Ok(off) => off
          Err(@zip.TruncatedEntry(_)) if !self.retried_manifest_tags.contains(
              tag,
            ) =>
            match remote_lfh_total_header_len(meta, data) {
              Some(full_hdr_len) if full_hdr_len <=
                9223372036854775807L - meta.local_header_offset => {
                let fetched_end_excl = range_start + data.length().to_int64()
                let needed_end_excl = meta.local_header_offset + full_hdr_len
                let upper_bound = if cd_offset >= 0L &&
                  cd_offset < self.total_size {
                  cd_offset
                } else {
                  self.total_size
                }
                if needed_end_excl > fetched_end_excl &&
                  needed_end_excl <= upper_bound &&
                  meta.compressed_size <= upper_bound - needed_end_excl {
                  let retry_range = match
                    @zip.ByteRange::new(
                      meta.local_header_offset,
                      needed_end_excl - 1L,
                    ) {
                    Ok(r) => r
                    Err(e) =>
                      return self.fail_session(
                        WaczError(
                          "failed planning LFH extra-field retry range for \{path}: \{Debug::to_repr(e).to_string()}",
                        ),
                      )
                  }
                  if self.planned_manifest_request_count >=
                    self.limits.max_manifest_requests {
                    return self.fail_session(
                      WaczError(
                        "remote WACZ manifest/LFH request count with retry for \{path} exceeds max_manifest_requests limit (\{self.limits.max_manifest_requests.to_string()})",
                      ),
                    )
                  }
                  if retry_range.length() > self.limits.max_manifest_bytes {
                    return self.fail_session(
                      WaczError(
                        "LFH extra-field retry range for \{path} (\{retry_range.length().to_string()} bytes) exceeds max_manifest_bytes limit (\{self.limits.max_manifest_bytes.to_string()})",
                      ),
                    )
                  }
                  let max_total_manifest = self.max_total_manifest_bytes()
                  if retry_range.length() >
                    max_total_manifest - self.planned_manifest_wire_bytes {
                    return self.fail_session(
                      WaczError(
                        "cumulative remote WACZ manifest/LFH wire bytes with retry for \{path} exceed total_manifest_bytes limit (\{max_total_manifest.to_string()})",
                      ),
                    )
                  }
                  self.planned_manifest_wire_bytes = self.planned_manifest_wire_bytes +
                    retry_range.length()
                  self.planned_manifest_request_count = self.planned_manifest_request_count +
                    1
                  let retry_req : RemoteRangeRequest = {
                    tag,
                    range: retry_range,
                    purpose: req.purpose,
                  }
                  self.retried_manifest_tags[tag] = true
                  self.pending_manifest_tags[tag] = retry_req
                  for i in 0..<self.pending_manifest_reqs.length() {
                    if self.pending_manifest_reqs[i].tag == tag {
                      self.pending_manifest_reqs[i] = retry_req
                      break
                    }
                  }
                  if !self.manifest_retry_round_counted {
                    self.round_trips = self.round_trips + 1
                    self.manifest_retry_round_counted = true
                  }
                  return Ok(())
                }
                return self.fail_session(
                  WaczError(
                    "failed verifying LFH for WACZ archive \{path}: truncated ZIP64/LFH extra field",
                  ),
                )
              }
              _ =>
                return self.fail_session(
                  WaczError(
                    "failed verifying LFH for WACZ archive \{path}: truncated LFH header",
                  ),
                )
            }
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
        self.verified_entry_data_offsets[path] = verified_off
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
          let found = match @surt.to_surt(clean) {
            Ok(s) => idx.lookup_prefix(s)
            Err(_) => idx.lookup_prefix(clean)
          }
          if !found.is_empty() {
            return found
          }
          let lower_clean = ascii_lower_str(clean)
          let out : Array[@cdxj.CdxjEntry] = []
          for e in idx.entries() {
            if ascii_lower_str(e.url).has_prefix(lower_clean) {
              out.push(e)
            }
          }
          out
        } else {
          idx.lookup_prefix(clean)
        }
      }
    }
  }
}

///|
/// Queries the CDXJ entry for `url` closest in capture time to `timestamp`
/// (accepts 14-digit and 17-digit millisecond CDXJ timestamps plus ISO 8601 / RFC 3339 timestamps).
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
        None =>
          match remote_normalize_cdxj_timestamp(timestamp) {
            Some(t) => t
            None => timestamp.trim().to_owned()
          }
      }
      let exact_matches = idx.lookup_exact(url)
      if !exact_matches.is_empty() {
        remote_pick_closest(exact_matches, norm_ts)
      } else {
        remote_lookup_closest_by_url(idx.entries(), url, norm_ts)
      }
    }
  }
}

///|
/// Cancels any in-flight replay range request so a new `request_replay` or `request_replay_entry` can proceed.
pub fn WaczRemoteSession::cancel_pending_replay(
  self : WaczRemoteSession,
) -> Unit {
  self.pending_replay = None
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
  if self.pending_replay is Some(_) {
    return Err(
      WaczError(
        "a replay range request is already in flight; supply or cancel it before starting another",
      ),
    )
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
  if self.pending_replay is Some(_) {
    return Err(
      WaczError(
        "a replay range request is already in flight; supply or cancel it before starting another",
      ),
    )
  }
  let idx = match self.cdxj_index {
    Some(i) => i
    None => return Err(WaczError("WACZ remote session CDXJ index is not ready"))
  }
  let mut verified_entry_opt : @cdxj.CdxjEntry? = None
  for cand in idx.lookup_prefix(entry.surt) {
    if cand.surt != entry.surt {
      break
    }
    if cand.timestamp == entry.timestamp &&
      cand.filename == entry.filename &&
      cand.offset == entry.offset &&
      cand.length == entry.length {
      if cand == entry {
        verified_entry_opt = Some(cand)
        break
      } else if verified_entry_opt is None {
        verified_entry_opt = Some(cand)
      }
    }
  }
  let verified_entry = match verified_entry_opt {
    Some(e) => e
    None =>
      return Err(
        WaczError("CDXJ entry does not exist in verified remote WACZ index"),
      )
  }
  if verified_entry.length > self.limits.max_replay_compressed_bytes {
    return Err(
      WaczError(
        "CDXJ replay member length (\{verified_entry.length.to_string()} bytes) exceeds max_replay_compressed_bytes limit (\{self.limits.max_replay_compressed_bytes.to_string()})",
      ),
    )
  }
  if !is_safe_bare_filename(verified_entry.filename) {
    return Err(
      WaczError(
        "CDXJ entry has unsafe archive filename: \{verified_entry.filename}",
      ),
    )
  }
  let archive_path = "archive/" + verified_entry.filename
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
  let cd_offset = match self.dir_plan {
    Some(p) => p.cd_offset
    None => -1L
  }
  let range = match
    @zip.plan_store_member_range(
      meta,
      verified_data_offset,
      verified_entry.offset,
      verified_entry.length,
      cd_offset~,
    ) {
    Ok(r) => r
    Err(e) =>
      return Err(
        WaczError(
          "failed to plan HTTP 206 replay range for \{archive_path}: \{Debug::to_repr(e).to_string()}",
        ),
      )
  }
  self.pending_replay = Some({
    cdxj_entry: verified_entry,
    archive_path,
    range,
  })
  Ok({
    tag: "replay",
    range,
    purpose: "Single WARC member HTTP 206 fetch: " + verified_entry.url,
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
  if data.length().to_int64() != pending.range.length() {
    return Err(
      WaczError(
        "replay range byte length mismatch for \{pending.archive_path}: expected \{pending.range.length().to_string()} bytes, got \{data.length().to_string()}",
      ),
    )
  }
  if data.length().to_int64() > self.limits.max_replay_compressed_bytes {
    return Err(
      WaczError(
        "replay range slice (\{data.length().to_string()} bytes) exceeds max_replay_compressed_bytes limit (\{self.limits.max_replay_compressed_bytes.to_string()})",
      ),
    )
  }
  self.fetched_bytes = self.fetched_bytes + data.length().to_int64()
  self.request_count = self.request_count + 1
  self.round_trips = self.round_trips + 1

  let is_gz_path = ascii_lower_str(pending.archive_path).has_suffix(".gz")
  let slice_has_gz_magic = remote_has_gzip_magic(data)
  if is_gz_path && !slice_has_gz_magic {
    return Err(
      WaczError(
        "replay range slice for .gz archive lacks RFC 1952 gzip magic bytes: \{pending.archive_path}",
      ),
    )
  }
  let reader_limits : @codec.ReaderLimits = {
    max_header_bytes: 65536,
    max_payload_bytes: self.limits.max_replay_uncompressed_bytes,
  }
  let parsed_records = if slice_has_gz_magic {
    let plain = match
      @gzip.try_decompress_member(
        data,
        max_member_output_bytes=self.limits.max_replay_uncompressed_bytes,
      ) {
      @gzip.Parsed(gz_m, next_pos) => {
        if next_pos != data.length() {
          return Err(
            WaczError(
              "remote .warc.gz replay slice contains trailing bytes or multiple gzip members (\{next_pos.to_string()} != \{data.length().to_string()}): \{pending.archive_path}",
            ),
          )
        }
        gz_m.uncompressed
      }
      @gzip.NeedMoreInput =>
        return Err(
          WaczError(
            "truncated RFC 1952 gzip member in remote replay slice: \{pending.archive_path}",
          ),
        )
      @gzip.Failed(e) =>
        return Err(
          WaczError(
            "failed decompressing remote .warc.gz replay member: \{Debug::to_repr(e).to_string()}",
          ),
        )
    }
    match @codec.parse_all(plain[:], limits=reader_limits) {
      Ok(recs) => recs
      Err(e) =>
        return Err(
          WaczError(
            "failed parsing remote .warc.gz replay member: \{Debug::to_repr(e).to_string()}",
          ),
        )
    }
  } else {
    if !starts_with_warc_magic(data) {
      return Err(
        WaczError(
          "replay range slice for plain .warc archive does not begin with WARC/: \{pending.archive_path}",
        ),
      )
    }
    if data.length() > self.limits.max_replay_uncompressed_bytes {
      return Err(
        WaczError(
          "remote plain WARC replay slice (\{data.length().to_string()} bytes) exceeds max_replay_uncompressed_bytes limit (\{self.limits.max_replay_uncompressed_bytes.to_string()})",
        ),
      )
    }
    match @codec.parse_all(data, limits=reader_limits) {
      Ok(recs) => recs
      Err(@codec.UnexpectedEof(msg)) if msg.contains("missing trailing") => {
        let buf = @buffer.Buffer(capacity=data.length() + 4)
        buf.write_bytesview(data)
        buf.write_bytesview(b"\r\n\r\n")
        let padded = buf.to_bytes()
        match @codec.parse_all(padded[:], limits=reader_limits) {
          Ok(recs) if recs.length() == 1 &&
            recs[0].record_length == data.length().to_int64() + 4L => recs
          Ok(_) =>
            return Err(
              WaczError(
                "failed parsing remote plain WARC replay member after trailing-separator padding: unexpected record count",
              ),
            )
          Err(e) =>
            return Err(
              WaczError(
                "failed parsing remote plain WARC replay member: \{Debug::to_repr(e).to_string()}",
              ),
            )
        }
      }
      Err(e) =>
        return Err(
          WaczError(
            "failed parsing remote plain WARC replay member: \{Debug::to_repr(e).to_string()}",
          ),
        )
    }
  }

  if parsed_records.length() != 1 {
    return Err(
      WaczError(
        "remote replay range must decode to exactly 1 WARC record, got \{parsed_records.length().to_string()} for \{pending.archive_path}",
      ),
    )
  }
  let record = parsed_records[0]

  let actual_warc_type = match record.header.warc_type() {
    Some(wt) => wt
    None =>
      return Err(
        WaczError(
          "remote replay WARC record missing WARC-Type header: \{pending.archive_path}",
        ),
      )
  }
  let expected_warc_type = ascii_lower_str(
    pending.cdxj_entry.warc_type.trim().to_owned(),
  )
  let actual_type_str = ascii_lower_str(actual_warc_type.to_wire_string())
  let type_compatible = actual_type_str == expected_warc_type ||
    (
      expected_warc_type == "response" &&
      pending.cdxj_entry.status is None &&
      (
        actual_warc_type == @header.Resource ||
        actual_warc_type == @header.Conversion
      )
    )
  if !type_compatible {
    return Err(
      WaczError(
        "remote replay WARC-Type mismatch: expected \{pending.cdxj_entry.warc_type}, got \{actual_warc_type.to_wire_string()}",
      ),
    )
  }

  let actual_uri = match record.header.target_uri() {
    Some(u) if !u.trim().is_empty() => u.trim().to_owned()
    _ =>
      return Err(
        WaczError(
          "remote replay WARC record missing WARC-Target-URI header: \{pending.archive_path}",
        ),
      )
  }
  let uri_matches = actual_uri == pending.cdxj_entry.url ||
    @surt.uris_equivalent(actual_uri, pending.cdxj_entry.url) ||
    @surt.to_surt(actual_uri) == Ok(pending.cdxj_entry.surt)
  if !uri_matches {
    return Err(
      WaczError(
        "remote replay WARC-Target-URI mismatch: expected \{pending.cdxj_entry.url}, got \{actual_uri}",
      ),
    )
  }

  let actual_ts = match record.header.warc_date() {
    Some(d) =>
      match normalize_timestamp(d) {
        Some(ts) => ts
        None =>
          return Err(
            WaczError("remote replay WARC record has invalid WARC-Date: \{d}"),
          )
      }
    None =>
      return Err(
        WaczError(
          "remote replay WARC record missing WARC-Date header: \{pending.archive_path}",
        ),
      )
  }
  let expected_ts = match normalize_timestamp(pending.cdxj_entry.timestamp) {
    Some(ts) => ts
    None =>
      match remote_normalize_cdxj_timestamp(pending.cdxj_entry.timestamp) {
        Some(ts) => ts
        None => pending.cdxj_entry.timestamp.trim().to_owned()
      }
  }
  if actual_ts != expected_ts {
    return Err(
      WaczError(
        "remote replay WARC-Date timestamp mismatch: expected \{expected_ts}, got \{actual_ts}",
      ),
    )
  }

  let mut block_digest_verified = false
  match record.header.block_digest() {
    Some(bd) =>
      match @digest.verify_warc_digest(bd, record.payload[:]) {
        Ok(true) => block_digest_verified = true
        Ok(false) =>
          return Err(
            WaczError(
              "remote replay cryptographic digest mismatch: WARC-Block-Digest failed for \{pending.archive_path}",
            ),
          )
        Err(@digest.InvalidAlgorithm(msg)) =>
          return Err(
            WaczError(
              "remote replay unsupported WARC-Block-Digest algorithm: \{msg}",
            ),
          )
        Err(e) =>
          return Err(
            WaczError(
              "remote replay cryptographic digest mismatch: invalid WARC-Block-Digest (\{Debug::to_repr(e).to_string()})",
            ),
          )
      }
    None => ()
  }

  let is_segmented = record.header.segment_number() is Some(_) ||
    record.header.get("WARC-Segment-Number") is Some(_) ||
    record.header.segment_origin_id() is Some(_) ||
    actual_warc_type == @header.Continuation
  if is_segmented {
    return Err(
      WaczError(
        "remote replay rejects segmented WARC record (WARC-Segment-Number): cannot cryptographically verify un-reassembled segment for \{pending.archive_path}",
      ),
    )
  }
  let is_truncated = is_truncated_header(record.header)
  if is_truncated && !block_digest_verified {
    return Err(
      WaczError(
        "remote replay cryptographic digest mismatch: truncated WARC record requires verified WARC-Block-Digest for \{pending.archive_path}",
      ),
    )
  }
  let cdxj_dig = match pending.cdxj_entry.digest {
    Some(d) if !d.trim().is_empty() => d
    _ =>
      return Err(
        WaczError(
          "remote replay cryptographic digest missing: CDXJ entry lacks authenticated digest anchor for \{pending.archive_path}",
        ),
      )
  }
  let norm_cdxj = remote_normalize_cdxj_digest(cdxj_dig)
  let record_warc_mime = match record.header.content_type() {
    Some(ct) => strip_mime_params(ct)
    None => None
  }
  let warc_mime = match record_warc_mime {
    Some(m) => Some(m)
    None => pending.cdxj_entry.mime
  }

  let mut http_status : Int32? = None
  let mut mime : String? = warc_mime
  let mut http_headers_text = ""
  let mut body_bytes = record.payload

  match actual_warc_type {
    @header.Response if is_http_media_type(
        record.header,
        default_when_absent=true,
      ) => {
      let resp = match @http_payload.parse_http_response(record.payload) {
        Ok(r) => r
        Err(e) =>
          return Err(
            WaczError(
              "failed parsing HTTP response in remote replay: \{Debug::to_repr(e).to_string()}",
            ),
          )
      }
      match pending.cdxj_entry.status {
        Some(exp_status) if resp.status_code != exp_status =>
          return Err(
            WaczError(
              "remote replay HTTP status mismatch: expected \{exp_status.to_string()}, got \{resp.status_code.to_string()} for \{pending.archive_path}",
            ),
          )
        _ => ()
      }
      let actual_http_mime = match resp.content_type_mime() {
        Some(m) => Some(m)
        None => record_warc_mime
      }
      match
        remote_verify_cdxj_mime(
          pending.cdxj_entry.mime,
          actual_http_mime,
          pending.archive_path,
        ) {
        Ok(_) => ()
        Err(e) => return Err(e)
      }
      http_status = Some(resp.status_code)
      mime = match resp.content_type_mime() {
        Some(m) => Some(m)
        None => warc_mime
      }
      http_headers_text = remote_format_http_headers(resp)
      let entity = if is_truncated ||
        (resp.body.is_empty() && resp.is_chunked()) {
        match @http_payload.extract_entity_body(resp) {
          Ok(ent) => ent
          Err(_) => resp.body
        }
      } else {
        match @http_payload.extract_entity_body(resp) {
          Ok(ent) => ent
          Err(e) =>
            return Err(
              WaczError(
                "failed decoding HTTP entity body for replay: \{Debug::to_repr(e).to_string()}",
              ),
            )
        }
      }
      match
        remote_verify_warc_payload_digest(
          record.header,
          entity[:],
          is_truncated,
          pending.archive_path,
          raw_body=resp.body[:],
        ) {
        Ok(_) => ()
        Err(e) => return Err(e)
      }
      let cdxj_matches_entity = @digest.verify_warc_digest(norm_cdxj, entity[:]) ==
        Ok(true)
      let cdxj_matches_raw_body = @digest.verify_warc_digest(
          norm_cdxj,
          resp.body[:],
        ) ==
        Ok(true)
      let digest_ok = if is_truncated {
        block_digest_verified &&
        (
          cdxj_matches_entity ||
          @digest.verify_warc_digest(norm_cdxj, record.payload[:]) == Ok(true)
        )
      } else if cdxj_matches_entity || cdxj_matches_raw_body {
        true
      } else {
        match (record.header.payload_digest(), record.header.block_digest()) {
          (None, Some(bd)) =>
            block_digest_verified &&
            remote_digests_equal(bd, norm_cdxj) &&
            @digest.verify_warc_digest(norm_cdxj, record.payload[:]) == Ok(true)
          _ => false
        }
      }
      if !digest_ok {
        return Err(
          WaczError(
            "remote replay cryptographic digest mismatch against CDXJ digest for \{pending.archive_path}",
          ),
        )
      }
      let mut replay_entity = entity
      if !is_truncated &&
        !resp.is_chunked() &&
        !cdxj_matches_entity &&
        cdxj_matches_raw_body {
        replay_entity = resp.body
      }
      if !replay_entity.is_empty() &&
        remote_has_gzip_content_encoding(resp.headers) &&
        remote_has_gzip_magic(replay_entity) {
        match
          @gzip.decompress(
            replay_entity[:],
            max_output_bytes=self.limits.max_http_gzip_bytes,
          ) {
          Ok(plain) => body_bytes = plain
          Err(e) =>
            return Err(
              WaczError(
                "failed decompressing HTTP Content-Encoding: gzip replay body: \{Debug::to_repr(e).to_string()}",
              ),
            )
        }
      } else {
        body_bytes = replay_entity
      }
    }
    @header.Response | @header.Resource | @header.Conversion => {
      if actual_warc_type == @header.Response {
        match pending.cdxj_entry.status {
          Some(exp_status) =>
            return Err(
              WaczError(
                "remote replay HTTP status mismatch: expected \{exp_status.to_string()}, got non-HTTP response for \{pending.archive_path}",
              ),
            )
          None => ()
        }
      }
      match
        remote_verify_cdxj_mime(
          pending.cdxj_entry.mime,
          record_warc_mime,
          pending.archive_path,
        ) {
        Ok(_) => ()
        Err(e) => return Err(e)
      }
      match
        remote_verify_warc_payload_digest(
          record.header,
          record.payload[:],
          is_truncated,
          pending.archive_path,
        ) {
        Ok(_) => ()
        Err(e) => return Err(e)
      }
      if @digest.verify_warc_digest(norm_cdxj, record.payload[:]) != Ok(true) {
        return Err(
          WaczError(
            "remote replay cryptographic digest mismatch against CDXJ digest for \{pending.archive_path}",
          ),
        )
      }
    }
    @header.Revisit => {
      match record.header.payload_digest() {
        Some(pd) =>
          match remote_validate_warc_digest_header(pd) {
            Ok(_) => ()
            Err(@digest.InvalidAlgorithm(msg)) =>
              return Err(
                WaczError(
                  "remote replay unsupported WARC-Payload-Digest algorithm: \{msg}",
                ),
              )
            Err(e) =>
              return Err(
                WaczError(
                  "remote replay cryptographic digest mismatch: invalid WARC-Payload-Digest (\{Debug::to_repr(e).to_string()})",
                ),
              )
          }
        None => ()
      }
      match record.header.get("WARC-Profile") {
        Some(p) if !p.trim().is_empty() => ()
        _ =>
          return Err(
            WaczError(
              "remote replay revisit record missing required WARC-Profile header for \{pending.archive_path}",
            ),
          )
      }
      if is_truncated &&
        @digest.verify_warc_digest(norm_cdxj, record.payload[:]) != Ok(true) {
        return Err(
          WaczError(
            "remote replay cryptographic digest mismatch: truncated revisit record does not match CDXJ digest for \{pending.archive_path}",
          ),
        )
      }
      let revisit_ok = match record.header.payload_digest() {
        Some(pd) if remote_digests_equal(pd, cdxj_dig) => true
        _ =>
          match record.header.block_digest() {
            Some(bd) =>
              block_digest_verified && remote_digests_equal(bd, cdxj_dig)
            None => false
          }
      }
      if !revisit_ok {
        return Err(
          WaczError(
            "remote replay cryptographic digest mismatch against CDXJ revisit digest for \{pending.archive_path}",
          ),
        )
      }
      match @http_payload.parse_http_response(record.payload) {
        Ok(resp) => {
          match pending.cdxj_entry.status {
            Some(exp_status) if resp.status_code != exp_status =>
              return Err(
                WaczError(
                  "remote replay HTTP status mismatch: expected \{exp_status.to_string()}, got \{resp.status_code.to_string()} for \{pending.archive_path}",
                ),
              )
            _ => ()
          }
          let actual_http_mime = match resp.content_type_mime() {
            Some(m) => Some(m)
            None => record_warc_mime
          }
          match
            remote_verify_cdxj_mime(
              pending.cdxj_entry.mime,
              actual_http_mime,
              pending.archive_path,
              allow_revisit_marker=true,
            ) {
            Ok(_) => ()
            Err(e) => return Err(e)
          }
          http_status = Some(resp.status_code)
          mime = match resp.content_type_mime() {
            Some(m) => Some(m)
            None => warc_mime
          }
          http_headers_text = remote_format_http_headers(resp)
          if !resp.body.is_empty() {
            if !block_digest_verified {
              return Err(
                WaczError(
                  "remote replay rejects revisit body injection: non-empty revisit body requires verified WARC-Block-Digest for \{pending.archive_path}",
                ),
              )
            }
            let body_matches_cdxj = @digest.verify_warc_digest(
                norm_cdxj,
                resp.body[:],
              ) ==
              Ok(true) ||
              @digest.verify_warc_digest(norm_cdxj, record.payload[:]) ==
              Ok(true) ||
              (match @http_payload.extract_entity_body(resp) {
                Ok(ent) =>
                  @digest.verify_warc_digest(norm_cdxj, ent[:]) == Ok(true)
                Err(_) => false
              })
            if !body_matches_cdxj {
              return Err(
                WaczError(
                  "remote replay cryptographic digest mismatch: revisit non-empty body does not match CDXJ digest for \{pending.archive_path}",
                ),
              )
            }
          } else if !record.payload.is_empty() && !block_digest_verified {
            return Err(
              WaczError(
                "remote replay cryptographic digest mismatch: revisit headers require verified WARC-Block-Digest for \{pending.archive_path}",
              ),
            )
          }
          body_bytes = resp.body
        }
        Err(_) => {
          match pending.cdxj_entry.status {
            Some(exp_status) =>
              return Err(
                WaczError(
                  "remote replay HTTP status mismatch: expected \{exp_status.to_string()}, got non-HTTP revisit payload for \{pending.archive_path}",
                ),
              )
            None => ()
          }
          match
            remote_verify_cdxj_mime(
              pending.cdxj_entry.mime,
              record_warc_mime,
              pending.archive_path,
              allow_revisit_marker=true,
            ) {
            Ok(_) => ()
            Err(e) => return Err(e)
          }
          if record.payload.is_empty() {
            body_bytes = b""
          } else {
            if !block_digest_verified {
              return Err(
                WaczError(
                  "remote replay rejects revisit body injection: non-empty revisit payload requires verified WARC-Block-Digest for \{pending.archive_path}",
                ),
              )
            }
            if @digest.verify_warc_digest(norm_cdxj, record.payload[:]) !=
              Ok(true) {
              return Err(
                WaczError(
                  "remote replay cryptographic digest mismatch: revisit non-empty payload does not match CDXJ digest for \{pending.archive_path}",
                ),
              )
            }
          }
        }
      }
    }
    _ => {
      match
        remote_verify_cdxj_mime(
          pending.cdxj_entry.mime,
          record_warc_mime,
          pending.archive_path,
        ) {
        Ok(_) => ()
        Err(e) => return Err(e)
      }
      match
        remote_verify_warc_payload_digest(
          record.header,
          record.payload[:],
          is_truncated,
          pending.archive_path,
        ) {
        Ok(_) => ()
        Err(e) => return Err(e)
      }
      if @digest.verify_warc_digest(norm_cdxj, record.payload[:]) != Ok(true) {
        return Err(
          WaczError(
            "remote replay cryptographic digest mismatch against CDXJ digest for \{pending.archive_path}",
          ),
        )
      }
    }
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
  tail_bytes~ : Int64 = 65664L,
  limits~ : RemoteSessionLimits = RemoteSessionLimits::default(),
) -> Result[
  (WaczRemoteIndex, WaczRemoteReplay, Array[RemoteRangeRequest]),
  PipelineError,
] {
  let total_size = wacz_bytes.length().to_int64()
  let session = match WaczRemoteSession::new(total_size, tail_bytes~, limits~) {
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
