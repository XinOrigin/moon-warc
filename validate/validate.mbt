///|
/// Diagnostic severity level emitted during ISO 28500 validation.
#derive(Eq, Debug)
pub(all) enum Severity {
  Error
  Warning
}

///|
/// Structured conformance diagnostic pointing to a specific record and byte offset.
#derive(Eq, Debug)
pub(all) struct Diagnostic {
  severity : Severity
  code : String
  record_index : Int32
  offset : Int64
  message : String
}

///|
/// Summary report produced by `validate_archive`.
#derive(Eq, Debug)
pub(all) struct ValidationReport {
  record_count : Int32
  error_count : Int32
  warning_count : Int32
  diagnostics : Array[Diagnostic]
}

///|
/// Returns `true` when validation produced zero errors (warnings may still exist).
pub fn ValidationReport::is_valid(self : ValidationReport) -> Bool {
  self.error_count == 0
}

///|
fn is_valid_warc_type_token(s : String) -> Bool {
  if s.is_empty() {
    return false
  }
  for i in 0..<s.length() {
    let c = s[i].to_int()
    let ok = (c >= 48 && c <= 57) ||
      (c >= 65 && c <= 90) ||
      (c >= 97 && c <= 122) ||
      c == 33 ||
      c == 35 ||
      c == 36 ||
      c == 37 ||
      c == 38 ||
      c == 39 ||
      c == 42 ||
      c == 43 ||
      c == 45 ||
      c == 46 ||
      c == 94 ||
      c == 95 ||
      c == 96 ||
      c == 124 ||
      c == 126
    if !ok {
      return false
    }
  }
  true
}

///|
fn is_uri_angle_wrapped(s : String) -> Bool {
  let clean = s.trim().to_owned()
  let len = clean.length()
  if len < 3 || !clean.has_prefix("<") || !clean.has_suffix(">") {
    return false
  }
  for i in 1..<(len - 1) {
    let code = clean[i].to_int()
    if code <= 32 || code == 60 || code == 62 {
      return false
    }
  }
  true
}

///|
fn push_diag(
  diags : Array[Diagnostic],
  severity : Severity,
  code : String,
  record_index : Int32,
  offset : Int64,
  message : String,
) -> Unit {
  diags.push({ severity, code, record_index, offset, message, })
}

///|
fn is_http_media_type(
  hdr : @header.WarcHeader,
  default_when_absent~ : Bool,
) -> Bool {
  match hdr.content_type() {
    None => default_when_absent
    Some(ct) => {
      let media = match ct.split_once(";") {
        Some((m, _)) => m.trim().to_owned().to_lower()
        None => ct.trim().to_owned().to_lower()
      }
      media == "application/http"
    }
  }
}

///|
fn is_truncated_header(hdr : @header.WarcHeader) -> Bool {
  match hdr.truncated() {
    Some(reason) => !reason.trim().is_empty()
    None => false
  }
}

///|
fn has_revisit_original_capture_hint(hdr : @header.WarcHeader) -> Bool {
  match hdr.refers_to_target_uri() {
    Some(u) if !u.trim().is_empty() => true
    _ =>
      match hdr.refers_to_date() {
        Some(d) if !d.trim().is_empty() => true
        _ => false
      }
  }
}

///|
fn check_duplicate_singleton_headers(
  diags : Array[Diagnostic],
  idx : Int32,
  off : Int64,
  hdr : @header.WarcHeader,
) -> Unit {
  let singletons : Array[String] = [
    "WARC-Type", "WARC-Record-ID", "WARC-Date", "Content-Length", "Content-Type",
    "WARC-Target-URI", "WARC-Block-Digest", "WARC-Payload-Digest", "WARC-IP-Address",
    "WARC-Refers-To", "WARC-Refers-To-Target-URI", "WARC-Refers-To-Date", "WARC-Profile",
    "WARC-Truncated", "WARC-Warcinfo-ID", "WARC-Filename", "WARC-Identified-Payload-Type",
    "WARC-Segment-Origin-ID", "WARC-Segment-Number", "WARC-Segment-Total-Length",
  ]
  for name in singletons {
    if hdr.get_all(name).length() > 1 {
      push_diag(
        diags,
        Error,
        "DUPLICATE_HEADER",
        idx,
        off,
        "duplicate non-repeatable WARC header: \{name}",
      )
    }
  }
}

///|
fn report_digest_verification(
  diags : Array[Diagnostic],
  idx : Int32,
  off : Int64,
  header_name : String,
  invalid_code : String,
  mismatch_code : String,
  raw_digest : String,
  res : Result[Bool, @digest.DigestError],
) -> Unit {
  match res {
    Ok(true) => ()
    Ok(false) =>
      push_diag(
        diags,
        Error,
        mismatch_code,
        idx,
        off,
        "\{header_name} verification failed",
      )
    Err(@digest.InvalidAlgorithm(msg)) =>
      push_diag(
        diags,
        Warning,
        "UNSUPPORTED_DIGEST_ALGORITHM",
        idx,
        off,
        "\{header_name} uses unsupported algorithm (\{msg}); syntax valid",
      )
    Err(_) =>
      push_diag(
        diags,
        Error,
        invalid_code,
        idx,
        off,
        "invalid \{header_name} header: \{raw_digest}",
      )
  }
}

///|
fn classify_concurrent_requests(
  hdr : @header.WarcHeader,
  record_by_id : Map[String, @codec.WarcRecord],
  head_response_ids : Map[String, Bool],
  connect_response_ids : Map[String, Bool],
) -> (Bool, Bool) {
  let mut is_head = match hdr.record_id() {
    Some(rid) => head_response_ids.contains(rid)
    None => false
  }
  let mut is_connect = match hdr.record_id() {
    Some(rid) => connect_response_ids.contains(rid)
    None => false
  }
  for cid in hdr.concurrent_to() {
    match record_by_id.get(cid) {
      Some(req_rec) =>
        if req_rec.header.warc_type() == Some(@header.Request) {
          match @http_payload.parse_http_request(req_rec.payload) {
            Ok(req) => {
              let m = req.method_name.to_upper()
              if m == "HEAD" {
                is_head = true
              } else if m == "CONNECT" {
                is_connect = true
              }
            }
            Err(_) => ()
          }
        }
      None => ()
    }
  }
  (is_head, is_connect)
}

///|
fn has_concurrent_body_carrying_request(
  hdr : @header.WarcHeader,
  record_by_id : Map[String, @codec.WarcRecord],
  body_carrying_response_ids : Map[String, Bool],
) -> Bool {
  match hdr.record_id() {
    Some(rid) => if body_carrying_response_ids.contains(rid) { return true }
    None => ()
  }
  for cid in hdr.concurrent_to() {
    match record_by_id.get(cid) {
      Some(req_rec) =>
        if req_rec.header.warc_type() == Some(@header.Request) {
          match @http_payload.parse_http_request(req_rec.payload) {
            Ok(req) => {
              let m = req.method_name.to_upper()
              if m != "HEAD" && m != "CONNECT" {
                return true
              }
            }
            Err(_) => return true
          }
        }
      None => ()
    }
  }
  false
}

///|
fn report_raw_chunked_digest(
  diags : Array[Diagnostic],
  mode : ValidationMode,
  idx : Int32,
  off : Int64,
  pd : String,
) -> Unit {
  match mode {
    Strict =>
      push_diag(
        diags,
        Error,
        "PAYLOAD_DIGEST_MATCHES_RAW_CHUNKED",
        idx,
        off,
        "WARC-Payload-Digest \{pd} matches the raw chunked HTTP body instead of the dechunked entity (known producer bug: warcio#74 / Heritrix3#769); ISO 28500 requires the digest of the decoded entity; strict mode rejects this producer quirk (use compat mode to downgrade to a warning)",
      )
    Compat =>
      push_diag(
        diags,
        Warning,
        "PAYLOAD_DIGEST_MATCHES_RAW_CHUNKED",
        idx,
        off,
        "WARC-Payload-Digest \{pd} matches the raw chunked HTTP body instead of the dechunked entity (known producer bug: warcio#74 / Heritrix3#769); ISO 28500 requires the digest of the decoded entity; compat mode downgrades this producer quirk to a warning",
      )
  }
}

///|
fn report_raw_body_digest(
  diags : Array[Diagnostic],
  mode : ValidationMode,
  idx : Int32,
  off : Int64,
  pd : String,
) -> Unit {
  match mode {
    Strict =>
      push_diag(
        diags,
        Error,
        "PAYLOAD_DIGEST_MATCHES_RAW_BODY",
        idx,
        off,
        "WARC-Payload-Digest \{pd} matches the raw HTTP body instead of the Content-Length-delimited entity (known producer quirk: stale HTTP Content-Length, e.g. ArchiveWeb.page/warcio.js); ISO 28500 requires the digest of the entity body; strict mode rejects this producer quirk (use compat mode to downgrade to a warning)",
      )
    Compat =>
      push_diag(
        diags,
        Warning,
        "PAYLOAD_DIGEST_MATCHES_RAW_BODY",
        idx,
        off,
        "WARC-Payload-Digest \{pd} matches the raw HTTP body instead of the Content-Length-delimited entity (known producer quirk: stale HTTP Content-Length, e.g. ArchiveWeb.page/warcio.js); ISO 28500 requires the digest of the entity body; compat mode downgrades this producer quirk to a warning",
      )
  }
}

///|
fn report_payload_digest_verification(
  diags : Array[Diagnostic],
  mode : ValidationMode,
  idx : Int32,
  off : Int64,
  pd : String,
  entity_res : Result[Bool, @digest.DigestError],
  is_chunked : Bool,
  raw_body : Bytes,
) -> Unit {
  match entity_res {
    Ok(false) if @digest.verify_warc_digest(pd, raw_body) is Ok(true) =>
      if is_chunked {
        report_raw_chunked_digest(diags, mode, idx, off, pd)
      } else {
        report_raw_body_digest(diags, mode, idx, off, pd)
      }
    _ =>
      report_digest_verification(
        diags, idx, off, "WARC-Payload-Digest", "INVALID_PAYLOAD_DIGEST", "PAYLOAD_DIGEST_MISMATCH",
        pd, entity_res,
      )
  }
}

///|
fn parse_http_request_without_version(
  raw : Bytes,
) -> @http_payload.HttpRequest? {
  let nl = match raw.find(b"\n") {
    Some(i) => i
    None => return None
  }
  let line_end = if nl > 0 && raw[nl - 1] == b'\r' { nl - 1 } else { nl }
  let first_line = @utf8.decode_lossy(raw[0:line_end])
  let (method_name, rest) = match first_line.split_once(" ") {
    Some(pair) => pair
    None => return None
  }
  if method_name.is_empty() || rest.is_empty() || rest.contains(" ") {
    return None
  }
  for i in 0..<method_name.length() {
    let c = method_name[i].to_int()
    if c < 65 || c > 90 {
      return None
    }
  }
  let out = @buffer.Buffer(capacity=raw.length() + 10)
  out.write_string_utf8(method_name + " " + rest + " HTTP/0.9")
  out.write_bytesview(raw[line_end:])
  let rewritten = out.to_bytes()
  match @http_payload.parse_http_request(rewritten[:]) {
    Ok(req) => Some(req)
    Err(_) => None
  }
}

///|
fn verify_payload_digest_against(
  diags : Array[Diagnostic],
  idx : Int32,
  off : Int64,
  hdr : @header.WarcHeader,
  wt_opt : @header.WarcType?,
  payload_bytes : Bytes,
  pd : String,
  record_by_id : Map[String, @codec.WarcRecord],
  head_response_ids : Map[String, Bool],
  connect_response_ids : Map[String, Bool],
  body_carrying_response_ids : Map[String, Bool],
  mode : ValidationMode,
) -> Unit {
  match wt_opt {
    Some(@header.Response) if is_http_media_type(hdr, default_when_absent=true) =>
      match @http_payload.parse_http_response(payload_bytes) {
        Err(_) =>
          push_diag(
            diags,
            Error,
            "INVALID_HTTP_PAYLOAD",
            idx,
            off,
            "failed to parse HTTP response for WARC-Payload-Digest verification",
          )
        Ok(resp) => {
          let (is_head, is_connect) = classify_concurrent_requests(
            hdr, record_by_id, head_response_ids, connect_response_ids,
          )
          let is_bodiless_status = resp.status_code == 204 ||
            resp.status_code == 304 ||
            (resp.status_code >= 100 && resp.status_code < 200)
          let is_explicit_bodiless = is_bodiless_status ||
            is_head ||
            (is_connect && resp.status_code >= 200 && resp.status_code <= 299)
          let entity_res = if resp.body.is_empty() &&
            resp.is_chunked() &&
            is_explicit_bodiless {
            Ok(b"")
          } else {
            @http_payload.extract_entity_body(resp)
          }
          match entity_res {
            Err(@http_payload.InvalidHeaderLine(_)) if !resp.is_chunked() =>
              push_diag(
                diags,
                Error,
                "INVALID_HTTP_PAYLOAD",
                idx,
                off,
                "invalid HTTP Content-Length header for WARC-Payload-Digest verification",
              )
            Err(_) =>
              if resp.body.is_empty() &&
                resp.is_chunked() &&
                !is_explicit_bodiless &&
                !has_concurrent_body_carrying_request(
                  hdr, record_by_id, body_carrying_response_ids,
                ) &&
                @digest.verify_warc_digest(pd, b"") is Ok(true) {
                push_diag(
                  diags,
                  Warning,
                  "INVALID_HTTP_CHUNKED_BODY",
                  idx,
                  off,
                  "empty chunked HTTP body without terminator; treating as bodiless HEAD/CONNECT response because WARC-Payload-Digest matches empty body",
                )
              } else {
                push_diag(
                  diags,
                  Error,
                  "INVALID_HTTP_CHUNKED_BODY",
                  idx,
                  off,
                  "failed to decode chunked HTTP body for WARC-Payload-Digest verification",
                )
              }
            Ok(entity) =>
              report_payload_digest_verification(
                diags,
                mode,
                idx,
                off,
                pd,
                @digest.verify_warc_digest(pd, entity),
                resp.is_chunked(),
                resp.body,
              )
          }
        }
      }
    Some(@header.Request) if is_http_media_type(hdr, default_when_absent=true) => {
      let parsed_req = match @http_payload.parse_http_request(payload_bytes) {
        Ok(req) => Ok(req)
        Err(e) =>
          match mode {
            Compat =>
              match parse_http_request_without_version(payload_bytes) {
                Some(req) => {
                  push_diag(
                    diags,
                    Warning,
                    "HTTP_REQUEST_LINE_WITHOUT_VERSION",
                    idx,
                    off,
                    "HTTP request line lacks HTTP-version (known producer quirk: ArchiveWeb.page/warcio.js); compat mode accepts the request for WARC-Payload-Digest verification with a warning",
                  )
                  Ok(req)
                }
                None => Err(e)
              }
            Strict => Err(e)
          }
      }
      match parsed_req {
        Err(_) =>
          push_diag(
            diags,
            Error,
            "INVALID_HTTP_PAYLOAD",
            idx,
            off,
            "failed to parse HTTP request for WARC-Payload-Digest verification",
          )
        Ok(req) =>
          match @http_payload.extract_request_entity_body(req) {
            Err(@http_payload.InvalidHeaderLine(_)) if !req.is_chunked() =>
              push_diag(
                diags,
                Error,
                "INVALID_HTTP_PAYLOAD",
                idx,
                off,
                "invalid HTTP request Content-Length header for WARC-Payload-Digest verification",
              )
            Err(_) =>
              push_diag(
                diags,
                Error,
                "INVALID_HTTP_CHUNKED_BODY",
                idx,
                off,
                "failed to decode chunked HTTP request body for WARC-Payload-Digest verification",
              )
            Ok(entity) =>
              report_payload_digest_verification(
                diags,
                mode,
                idx,
                off,
                pd,
                @digest.verify_warc_digest(pd, entity),
                req.is_chunked(),
                req.body,
              )
          }
      }
    }
    _ =>
      report_digest_verification(
        diags,
        idx,
        off,
        "WARC-Payload-Digest",
        "INVALID_PAYLOAD_DIGEST",
        "PAYLOAD_DIGEST_MISMATCH",
        pd,
        @digest.verify_warc_digest(pd, payload_bytes),
      )
  }
}

///|
fn check_revisit_digest_by_uri(
  diags : Array[Diagnostic],
  idx : Int32,
  off : Int64,
  hdr : @header.WarcHeader,
  records : Array[@codec.WarcRecord],
  payload_by_uri : Map[String, Array[Int32]],
  payload_by_norm_uri : Map[String, Array[Int32]],
) -> Unit {
  let rev_pd = match hdr.payload_digest() {
    Some(pd) => pd
    None => return
  }
  match @digest.parse_warc_digest(rev_pd) {
    Ok(@digest.Other(_, _)) | Err(_) => return
    Ok(_) => ()
  }
  let candidate_uris : Array[String] = []
  match hdr.refers_to_target_uri() {
    Some(u) if !u.trim().is_empty() => candidate_uris.push(u.trim().to_owned())
    _ => ()
  }
  match hdr.target_uri() {
    Some(u) if !u.trim().is_empty() => {
      let t = u.trim().to_owned()
      if !candidate_uris.contains(t) {
        candidate_uris.push(t)
      }
    }
    _ => ()
  }
  if candidate_uris.is_empty() {
    push_diag(
      diags,
      Warning,
      "UNRESOLVED_REVISIT",
      idx,
      off,
      "revisit WARC-Payload-Digest could not be verified: no target URI",
    )
    return
  }
  let candidate_indices : Array[Int32] = []
  let seen_candidates : Map[Int32, Bool] = Map([])
  for cu in candidate_uris {
    match payload_by_uri.get(cu) {
      Some(arr) =>
        for j in arr {
          if j != idx && !seen_candidates.contains(j) {
            seen_candidates[j] = true
            candidate_indices.push(j)
          }
        }
      None => ()
    }
    let norm_cu = @surt.canonical_uri(cu)
    match payload_by_norm_uri.get(norm_cu) {
      Some(arr) =>
        for j in arr {
          if j != idx && !seen_candidates.contains(j) {
            seen_candidates[j] = true
            candidate_indices.push(j)
          }
        }
      None => ()
    }
  }
  let mut matched = false
  let mut saw_candidate = false
  let mut conflict = false
  let mut conflict_id = ""
  let mut conflict_date_match = false
  let ref_date = hdr.refers_to_date()
  for j in candidate_indices {
    let cand = records[j]
    let chdr = cand.header
    saw_candidate = true
    let cand_segmented = chdr.segment_number() is Some(_) ||
      is_truncated_header(chdr)
    let cmp = match chdr.payload_digest() {
      Some(cpd) => compare_revisit_digests(rev_pd, cpd, cand)
      None => verify_revisit_digest_without_target_header(rev_pd, cand)
    }
    match cmp {
      Some(true) => {
        matched = true
        break
      }
      Some(false) =>
        if !cand_segmented && !conflict {
          conflict = true
          conflict_id = chdr.record_id().unwrap_or("")
          conflict_date_match = match (ref_date, chdr.warc_date()) {
            (Some(rd), Some(cd)) => rd == cd
            _ => false
          }
        }
      None => ()
    }
  }
  if matched {
    return
  }
  if conflict && conflict_date_match {
    push_diag(
      diags,
      Error,
      "PAYLOAD_DIGEST_MISMATCH",
      idx,
      off,
      "revisit WARC-Payload-Digest conflicts with same-URI record \{conflict_id} at WARC-Refers-To-Date",
    )
  } else if conflict {
    push_diag(
      diags,
      Warning,
      "UNRESOLVED_REVISIT",
      idx,
      off,
      "revisit WARC-Payload-Digest does not match same-URI record \{conflict_id} in archive",
    )
  } else if saw_candidate {
    push_diag(
      diags,
      Warning,
      "UNRESOLVED_REVISIT",
      idx,
      off,
      "revisit WARC-Payload-Digest could not be verified against same-URI records in archive",
    )
  } else {
    push_diag(
      diags,
      Warning,
      "UNRESOLVED_REVISIT",
      idx,
      off,
      "revisit WARC-Payload-Digest could not be resolved to a payload-bearing record in archive",
    )
  }
}

///|
fn is_wget_metadata_duplicate(
  records : Array[@codec.WarcRecord],
  indices : Array[Int32],
) -> Bool {
  if indices.length() < 2 {
    return false
  }
  for i in indices {
    if i < 0 || i >= records.length() {
      return false
    }
    let hdr = records[i].header
    let type_ok = match hdr.warc_type() {
      Some(@header.Resource) | Some(@header.Metadata) => true
      _ => false
    }
    if !type_ok {
      return false
    }
    let uri_ok = match hdr.target_uri() {
      Some(u) => u.has_prefix("metadata://gnu.org/software/wget/warc/")
      None => false
    }
    if !uri_ok {
      return false
    }
  }
  true
}

///|
fn is_identical_warcinfo_duplicate(
  records : Array[@codec.WarcRecord],
  indices : Array[Int32],
) -> Bool {
  if indices.length() < 2 {
    return false
  }
  let first = records[indices[0]]
  for i in indices {
    if i < 0 || i >= records.length() {
      return false
    }
    let rec = records[i]
    let type_ok = match rec.header.warc_type() {
      Some(@header.WarcInfo) => true
      _ => false
    }
    if !type_ok || rec.header != first.header || rec.payload != first.payload {
      return false
    }
  }
  true
}

///|
/// Validates an array of parsed `WarcRecord`s against ISO 28500 conformance rules
/// using the default strict profile.
pub fn validate_archive(records : Array[@codec.WarcRecord]) -> ValidationReport {
  validate_archive_with_mode(records, Strict)
}

///|
/// Validates an array of parsed `WarcRecord`s with explicit strict/compat options.
pub fn validate_archive_with_options(
  records : Array[@codec.WarcRecord],
  options : ValidationOptions,
) -> ValidationReport {
  validate_archive_with_mode(records, options.mode)
}

///|
/// Validates an array of parsed `WarcRecord`s using the compatibility profile:
/// known producer quirks are reported as explicit warnings, while structural
/// corruption remains an error.
pub fn validate_archive_compat(
  records : Array[@codec.WarcRecord],
) -> ValidationReport {
  validate_archive_with_mode(records, Compat)
}

///|
/// Validates an array of parsed `WarcRecord`s against ISO 28500 conformance rules:
/// mandatory headers, date & ID syntax, `Content-Length`, SHA-1/SHA-256 block & payload
/// digests (including HTTP response/request de-chunking, non-HTTP responses, and truncated
/// records), duplicate IDs, cross-record references, and §9 segmentation completeness.
fn validate_archive_with_mode(
  records : Array[@codec.WarcRecord],
  mode : ValidationMode,
) -> ValidationReport {
  let diags : Array[Diagnostic] = []
  let id_counts : Map[String, Int32] = Map([])
  let id_indices : Map[String, Array[Int32]] = Map([])
  let record_by_id : Map[String, @codec.WarcRecord] = Map([])
  let origin_index_by_id : Map[String, Int32] = Map([])
  let head_response_ids : Map[String, Bool] = Map([])
  let connect_response_ids : Map[String, Bool] = Map([])
  let body_carrying_response_ids : Map[String, Bool] = Map([])
  let payload_by_uri : Map[String, Array[Int32]] = Map([])
  let payload_by_norm_uri : Map[String, Array[Int32]] = Map([])
  let cont_by_origin : Map[String, Array[(Int32, Int32, @codec.WarcRecord)]] = Map([],
  )
  let orphan_origin_order : Array[String] = []
  for idx in 0..<records.length() {
    let rec = records[idx]
    match rec.header.record_id() {
      Some(id) => {
        let prev = match id_counts.get(id) {
          Some(c) => c
          None => 0
        }
        id_counts[id] = prev + 1
        match id_indices.get(id) {
          Some(arr) => arr.push(idx)
          None => id_indices[id] = [idx]
        }
        if !record_by_id.contains(id) {
          record_by_id[id] = rec
          origin_index_by_id[id] = idx
        }
      }
      None => ()
    }
    if is_payload_bearing_type(rec.header.warc_type()) {
      match rec.header.target_uri() {
        Some(u) if !u.is_empty() => {
          match payload_by_uri.get(u) {
            Some(arr) => arr.push(idx)
            None => payload_by_uri[u] = [idx]
          }
          let norm_u = @surt.canonical_uri(u)
          match payload_by_norm_uri.get(norm_u) {
            Some(arr) => arr.push(idx)
            None => payload_by_norm_uri[norm_u] = [idx]
          }
        }
        _ => ()
      }
    }
    if rec.header.warc_type() == Some(@header.Request) {
      match @http_payload.parse_http_request(rec.payload) {
        Ok(req) => {
          let m = req.method_name.to_upper()
          for cid in rec.header.concurrent_to() {
            if m == "HEAD" {
              head_response_ids[cid] = true
            } else if m == "CONNECT" {
              connect_response_ids[cid] = true
            } else {
              body_carrying_response_ids[cid] = true
            }
          }
        }
        Err(_) =>
          for cid in rec.header.concurrent_to() {
            body_carrying_response_ids[cid] = true
          }
      }
    }
  }
  for idx in 0..<records.length() {
    let rec = records[idx]
    let hdr = rec.header
    let off = rec.offset
    check_duplicate_singleton_headers(diags, idx, off, hdr)
    let wt_opt = hdr.warc_type()
    match wt_opt {
      None =>
        push_diag(
          diags,
          Error,
          "MISSING_WARC_TYPE",
          idx,
          off,
          "missing mandatory WARC-Type header",
        )
      Some(@header.Extension(ext)) =>
        if !is_valid_warc_type_token(ext) {
          push_diag(
            diags,
            Error,
            "INVALID_WARC_TYPE",
            idx,
            off,
            "WARC-Type must be a non-empty RFC 7230 token: \{ext}",
          )
        }
      _ => ()
    }
    match hdr.record_id() {
      None =>
        push_diag(
          diags,
          Error,
          "MISSING_RECORD_ID",
          idx,
          off,
          "missing mandatory WARC-Record-ID header",
        )
      Some(id) => {
        if !is_uri_angle_wrapped(id) {
          push_diag(
            diags,
            Error,
            "INVALID_RECORD_ID",
            idx,
            off,
            "WARC-Record-ID must be enclosed in <...>: \{id}",
          )
        }
        match id_indices.get(id) {
          Some(indices) if indices.length() > 1 && indices[0] == idx => {
            let parts : Array[String] = []
            for i in indices {
              parts.push("#" + i.to_string())
            }
            let base_msg = "duplicate WARC-Record-ID \{id} appears \{indices.length().to_string()} times (records \{parts.join(", ")})"
            match mode {
              Compat if is_wget_metadata_duplicate(records, indices) =>
                push_diag(
                  diags,
                  Warning,
                  "DUPLICATE_RECORD_ID",
                  idx,
                  off,
                  base_msg +
                  " (known wget <1.14.1 metadata resource quirk; compat mode downgrades to a warning)",
                )
              Compat if is_identical_warcinfo_duplicate(records, indices) =>
                push_diag(
                  diags,
                  Warning,
                  "DUPLICATE_RECORD_ID",
                  idx,
                  off,
                  base_msg +
                  " (identical repeated warcinfo record quirk; compat mode downgrades to a warning)",
                )
              _ =>
                push_diag(
                  diags,
                  Error,
                  "DUPLICATE_RECORD_ID",
                  idx,
                  off,
                  base_msg,
                )
            }
          }
          _ => ()
        }
      }
    }
    match hdr.warc_date() {
      None =>
        push_diag(
          diags,
          Error,
          "MISSING_WARC_DATE",
          idx,
          off,
          "missing mandatory WARC-Date header",
        )
      Some(d) =>
        match @header.WarcDate::parse(d) {
          Ok(wd) =>
            if hdr.version == @header.Warc1_0 && wd.fraction is Some(_) {
              push_diag(
                diags,
                Warning,
                "WARC10_FRACTIONAL_DATE",
                idx,
                off,
                "WARC/1.0 WARC-Date should not include fractional seconds (ISO 28500:2009 §5.4): \{d}",
              )
            }
          Err(_) =>
            push_diag(
              diags,
              Error,
              "INVALID_WARC_DATE",
              idx,
              off,
              "invalid ISO 28500 UTC WARC-Date: \{d}",
            )
        }
    }
    match hdr.parse_content_length() {
      Err(_) =>
        push_diag(
          diags,
          Error,
          "INVALID_CONTENT_LENGTH",
          idx,
          off,
          "missing or invalid Content-Length header",
        )
      Ok(cl) =>
        if cl != rec.payload.length().to_int64() {
          push_diag(
            diags,
            Error,
            "CONTENT_LENGTH_MISMATCH",
            idx,
            off,
            "Content-Length \{cl.to_string()} != payload length \{rec.payload.length().to_string()}",
          )
        }
    }
    match wt_opt {
      Some(@header.Response)
      | Some(@header.Request)
      | Some(@header.Resource)
      | Some(@header.Revisit)
      | Some(@header.Conversion) =>
        match hdr.target_uri() {
          Some(u) =>
            if u.trim().is_empty() {
              push_diag(
                diags,
                Error,
                "MISSING_TARGET_URI",
                idx,
                off,
                "WARC-Target-URI cannot be empty",
              )
            }
          None =>
            push_diag(
              diags,
              Error,
              "MISSING_TARGET_URI",
              idx,
              off,
              "missing mandatory WARC-Target-URI header",
            )
        }
      _ => ()
    }
    match wt_opt {
      Some(@header.Revisit) =>
        match hdr.profile() {
          Some(p) =>
            if p.trim().is_empty() {
              push_diag(
                diags,
                Error,
                "MISSING_WARC_PROFILE",
                idx,
                off,
                "WARC-Profile cannot be empty for revisit record",
              )
            }
          None =>
            push_diag(
              diags,
              Error,
              "MISSING_WARC_PROFILE",
              idx,
              off,
              "missing mandatory WARC-Profile for revisit record",
            )
        }
      Some(@header.Continuation) => {
        let mut valid_oid : String? = None
        match hdr.segment_origin_id() {
          None =>
            push_diag(
              diags,
              Error,
              "MISSING_SEGMENT_ORIGIN_ID",
              idx,
              off,
              "missing mandatory WARC-Segment-Origin-ID for continuation record",
            )
          Some(oid) =>
            if oid.trim().is_empty() {
              push_diag(
                diags,
                Error,
                "MISSING_SEGMENT_ORIGIN_ID",
                idx,
                off,
                "WARC-Segment-Origin-ID cannot be empty for continuation record",
              )
            } else if !is_uri_angle_wrapped(oid) {
              push_diag(
                diags,
                Error,
                "INVALID_SEGMENT_ORIGIN_ID",
                idx,
                off,
                "WARC-Segment-Origin-ID must be enclosed in <...>: \{oid}",
              )
            } else {
              match record_by_id.get(oid) {
                None => {
                  push_diag(
                    diags,
                    Warning,
                    "UNRESOLVED_SEGMENT_ORIGIN_ID",
                    idx,
                    off,
                    "WARC-Segment-Origin-ID target not found in archive: \{oid}",
                  )
                  valid_oid = Some(oid)
                }
                Some(origin_rec) => {
                  let origin_wt = origin_rec.header.warc_type()
                  let origin_sn = origin_rec.header.segment_number()
                  if origin_wt == Some(@header.Continuation) ||
                    origin_sn != Some(1) {
                    push_diag(
                      diags,
                      Error,
                      "INVALID_SEGMENT_ORIGIN_ID",
                      idx,
                      off,
                      "WARC-Segment-Origin-ID target must be an origin record with WARC-Segment-Number: 1: \{oid}",
                    )
                  } else {
                    valid_oid = Some(oid)
                  }
                }
              }
            }
        }
        let mut valid_seg_num : Int32? = None
        match hdr.segment_number() {
          Some(n) =>
            if n < 2 {
              push_diag(
                diags,
                Error,
                "INVALID_SEGMENT_NUMBER",
                idx,
                off,
                "WARC-Segment-Number must be >= 2 for continuation record",
              )
            } else {
              valid_seg_num = Some(n)
            }
          None =>
            push_diag(
              diags,
              Error,
              "INVALID_SEGMENT_NUMBER",
              idx,
              off,
              "missing or invalid WARC-Segment-Number for continuation record",
            )
        }
        if hdr.get("WARC-Segment-Total-Length") is Some(_) {
          if hdr.get_all("WARC-Segment-Total-Length").length() > 1 ||
            hdr.segment_total_length() is None {
            push_diag(
              diags,
              Error,
              "INVALID_SEGMENT_TOTAL_LENGTH",
              idx,
              off,
              "invalid or duplicate WARC-Segment-Total-Length header on continuation record",
            )
          }
        }
        match (valid_oid, valid_seg_num) {
          (Some(oid), Some(n)) =>
            match cont_by_origin.get(oid) {
              Some(arr) => arr.push((idx, n, rec))
              None => {
                cont_by_origin[oid] = [(idx, n, rec)]
                if !record_by_id.contains(oid) {
                  orphan_origin_order.push(oid)
                }
              }
            }
          _ => ()
        }
      }
      _ => {
        if hdr.get("WARC-Segment-Origin-ID") is Some(_) {
          push_diag(
            diags,
            Error,
            "INVALID_SEGMENT_ORIGIN_ID",
            idx,
            off,
            "WARC-Segment-Origin-ID is only permitted on continuation records",
          )
        }
        if hdr.get("WARC-Segment-Number") is Some(_) &&
          hdr.segment_number() != Some(1) {
          push_diag(
            diags,
            Error,
            "INVALID_SEGMENT_NUMBER",
            idx,
            off,
            "non-continuation segmented origin record must have WARC-Segment-Number: 1",
          )
        }
        if hdr.segment_number() == Some(1) && is_truncated_header(hdr) {
          push_diag(
            diags,
            Error,
            "INVALID_SEGMENT_TRUNCATION",
            idx,
            off,
            "WARC-Truncated is only permitted on the final continuation segment",
          )
        }
        if hdr.get("WARC-Segment-Total-Length") is Some(_) {
          push_diag(
            diags,
            Error,
            "INVALID_SEGMENT_TOTAL_LENGTH",
            idx,
            off,
            "WARC-Segment-Total-Length is only permitted on the final continuation record",
          )
        }
      }
    }
    match hdr.block_digest() {
      Some(bd) =>
        report_digest_verification(
          diags,
          idx,
          off,
          "WARC-Block-Digest",
          "INVALID_BLOCK_DIGEST",
          "BLOCK_DIGEST_MISMATCH",
          bd,
          @digest.verify_warc_digest(bd, rec.payload),
        )
      None => ()
    }
    match hdr.payload_digest() {
      Some(pd) => {
        let is_segmented = hdr.segment_number() is Some(_) ||
          wt_opt == Some(@header.Continuation)
        if is_segmented ||
          wt_opt == Some(@header.Revisit) ||
          is_truncated_header(hdr) {
          match @digest.parse_warc_digest(pd) {
            Ok(@digest.Other(algo, _)) =>
              push_diag(
                diags,
                Warning,
                "UNSUPPORTED_DIGEST_ALGORITHM",
                idx,
                off,
                "WARC-Payload-Digest uses unsupported algorithm (\{algo}); syntax valid",
              )
            Ok(_) => ()
            Err(_) =>
              push_diag(
                diags,
                Error,
                "INVALID_PAYLOAD_DIGEST",
                idx,
                off,
                "invalid WARC-Payload-Digest header: \{pd}",
              )
          }
        } else {
          verify_payload_digest_against(
            diags,
            idx,
            off,
            hdr,
            wt_opt,
            rec.payload,
            pd,
            record_by_id,
            head_response_ids,
            connect_response_ids,
            body_carrying_response_ids,
            mode,
          )
        }
      }
      None => ()
    }
    match hdr.refers_to() {
      Some(ref_id) =>
        if !is_uri_angle_wrapped(ref_id) {
          push_diag(
            diags,
            Error,
            "INVALID_REFERS_TO",
            idx,
            off,
            "WARC-Refers-To must be enclosed in <...>: \{ref_id}",
          )
        } else if !id_counts.contains(ref_id) {
          if wt_opt != Some(@header.Conversion) {
            push_diag(
              diags,
              Warning,
              "UNRESOLVED_REFERS_TO",
              idx,
              off,
              "WARC-Refers-To target not found in archive: \{ref_id}",
            )
          }
        } else if wt_opt == Some(@header.Revisit) {
          if hdr.record_id() == Some(ref_id) ||
            origin_index_by_id.get(ref_id) == Some(idx) {
            push_diag(
              diags,
              Error,
              "INVALID_REFERS_TO",
              idx,
              off,
              "revisit WARC-Refers-To cannot reference itself: \{ref_id}",
            )
          } else {
            let visited_idx : Map[Int32, Bool] = Map([])
            visited_idx[idx] = true
            let mut cur_ref = ref_id
            let mut digest_conflict_reported = false
            while true {
              match origin_index_by_id.get(cur_ref) {
                None => break
                Some(t_idx) => {
                  if visited_idx.contains(t_idx) {
                    push_diag(
                      diags,
                      Error,
                      "INVALID_REFERS_TO",
                      idx,
                      off,
                      "revisit WARC-Refers-To forms a circular reference chain: \{ref_id}",
                    )
                    break
                  }
                  visited_idx[t_idx] = true
                  let target_rec = records[t_idx]
                  let target_wt = target_rec.header.warc_type()
                  if is_payload_bearing_type(target_wt) {
                    if !digest_conflict_reported {
                      match
                        (
                          hdr.payload_digest(),
                          target_rec.header.payload_digest(),
                        ) {
                        (Some(rev_pd), Some(target_pd)) =>
                          if compare_revisit_digests(
                              rev_pd, target_pd, target_rec,
                            ) ==
                            Some(false) {
                            push_diag(
                              diags,
                              Error,
                              "PAYLOAD_DIGEST_MISMATCH",
                              idx,
                              off,
                              "revisit WARC-Payload-Digest conflicts with referenced record \{cur_ref}",
                            )
                          }
                        (Some(rev_pd), None) =>
                          if verify_revisit_digest_without_target_header(
                              rev_pd, target_rec,
                            ) ==
                            Some(false) {
                            push_diag(
                              diags,
                              Error,
                              "PAYLOAD_DIGEST_MISMATCH",
                              idx,
                              off,
                              "revisit WARC-Payload-Digest conflicts with referenced record \{cur_ref}",
                            )
                          }
                        _ => ()
                      }
                    }
                    break
                  } else if target_wt == Some(@header.Revisit) {
                    if !digest_conflict_reported {
                      match
                        (
                          hdr.payload_digest(),
                          target_rec.header.payload_digest(),
                        ) {
                        (Some(rev_pd), Some(target_pd)) =>
                          if compare_revisit_digests(
                              rev_pd, target_pd, target_rec,
                            ) ==
                            Some(false) {
                            push_diag(
                              diags,
                              Error,
                              "PAYLOAD_DIGEST_MISMATCH",
                              idx,
                              off,
                              "revisit WARC-Payload-Digest conflicts with referenced record \{cur_ref}",
                            )
                            digest_conflict_reported = true
                          }
                        _ => ()
                      }
                    }
                    match target_rec.header.refers_to() {
                      Some(next_ref) =>
                        if !is_uri_angle_wrapped(next_ref) {
                          break
                        } else if target_rec.header.record_id() ==
                          Some(next_ref) {
                          push_diag(
                            diags,
                            Error,
                            "INVALID_REFERS_TO",
                            idx,
                            off,
                            "revisit WARC-Refers-To leads into a circular reference chain: \{ref_id}",
                          )
                          break
                        } else {
                          cur_ref = next_ref
                        }
                      None => break
                    }
                  } else if target_wt == Some(@header.Request) &&
                    has_revisit_original_capture_hint(hdr) {
                    // Apache Nutch / Common Crawl revisits point WARC-Refers-To at
                    // the paired request record while identifying the original
                    // capture via WARC-Refers-To-Target-URI / WARC-Refers-To-Date.
                    break
                  } else {
                    let target_kind = match target_wt {
                      Some(wt) => wt.to_wire_string()
                      None => "unknown"
                    }
                    push_diag(
                      diags,
                      Error,
                      "INVALID_REFERS_TO",
                      idx,
                      off,
                      "revisit WARC-Refers-To cannot target non-payload record (\{target_kind}): \{cur_ref}",
                    )
                    break
                  }
                }
              }
            }
          }
        }
      None => ()
    }
    if wt_opt == Some(@header.Revisit) &&
      hdr.segment_number() is None &&
      !is_truncated_header(hdr) &&
      hdr.payload_digest() is Some(_) {
      let mut should_check_by_uri = hdr.refers_to() is None
      match hdr.refers_to() {
        Some(ref_id) =>
          match origin_index_by_id.get(ref_id) {
            Some(t_idx) =>
              if records[t_idx].header.warc_type() == Some(@header.Request) &&
                has_revisit_original_capture_hint(hdr) {
                should_check_by_uri = true
              }
            None => ()
          }
        None => ()
      }
      if should_check_by_uri {
        check_revisit_digest_by_uri(
          diags, idx, off, hdr, records, payload_by_uri, payload_by_norm_uri,
        )
      }
    }
    for cid in hdr.concurrent_to() {
      if !is_uri_angle_wrapped(cid) {
        push_diag(
          diags,
          Error,
          "INVALID_CONCURRENT_TO",
          idx,
          off,
          "WARC-Concurrent-To must be enclosed in <...>: \{cid}",
        )
      } else if !id_counts.contains(cid) {
        push_diag(
          diags,
          Warning,
          "UNRESOLVED_CONCURRENT_TO",
          idx,
          off,
          "WARC-Concurrent-To target not found in archive: \{cid}",
        )
      }
    }
  }
  // Cross-record ISO 28500 §9 segmentation chain verification
  for idx in 0..<records.length() {
    let rec = records[idx]
    let hdr = rec.header
    let wt_opt = hdr.warc_type()
    if wt_opt == Some(@header.Continuation) || hdr.segment_number() != Some(1) {
      continue
    }
    let oid = match hdr.record_id() {
      Some(id) if is_uri_angle_wrapped(id) => id
      _ => continue
    }
    if id_counts.get(oid) != Some(1) || origin_index_by_id.get(oid) != Some(idx) {
      continue
    }
    let segs = match cont_by_origin.get(oid) {
      Some(arr) if !arr.is_empty() => arr
      _ => {
        push_diag(
          diags,
          Error,
          "INCOMPLETE_SEGMENTED_RECORD",
          idx,
          rec.offset,
          "segmented origin record \{oid} has no continuation segments (missing final segment)",
        )
        continue
      }
    }
    let mut chain_ok = !is_truncated_header(hdr)
    let mut total_i64 = rec.payload.length().to_int64()
    let mut size_overflow = false
    let origin_uri = hdr.target_uri()
    for j in 0..<segs.length() {
      let (c_idx, seg_num, cont_rec) = segs[j]
      if c_idx < idx {
        push_diag(
          diags,
          Error,
          "OUT_OF_ORDER_SEGMENT",
          c_idx,
          cont_rec.offset,
          "continuation segment for \{oid} appeared before origin record",
        )
        chain_ok = false
      }
      if seg_num != j + 2 {
        push_diag(
          diags,
          Error,
          "OUT_OF_ORDER_SEGMENT",
          c_idx,
          cont_rec.offset,
          "expected WARC-Segment-Number \{(j + 2).to_string()} for \{oid}, got \{seg_num.to_string()}",
        )
        chain_ok = false
      }
      match (origin_uri, cont_rec.header.target_uri()) {
        (Some(ou), Some(cu)) if !@surt.uris_equivalent(ou, cu) => {
          push_diag(
            diags,
            Error,
            "SEGMENT_TARGET_URI_MISMATCH",
            c_idx,
            cont_rec.offset,
            "continuation WARC-Target-URI (\{cu}) does not match origin (\{ou})",
          )
          chain_ok = false
        }
        (Some(ou), None) if !ou.is_empty() => {
          push_diag(
            diags,
            Error,
            "SEGMENT_TARGET_URI_MISMATCH",
            c_idx,
            cont_rec.offset,
            "continuation segment missing WARC-Target-URI matching origin (\{ou})",
          )
          chain_ok = false
        }
        (None, Some(cu)) if !cu.is_empty() => {
          push_diag(
            diags,
            Error,
            "SEGMENT_TARGET_URI_MISMATCH",
            c_idx,
            cont_rec.offset,
            "continuation segment carries WARC-Target-URI (\{cu}) absent from origin",
          )
          chain_ok = false
        }
        _ => ()
      }
      if j < segs.length() - 1 {
        if cont_rec.header.get("WARC-Segment-Total-Length") is Some(_) {
          push_diag(
            diags,
            Error,
            "INVALID_SEGMENT_TOTAL_LENGTH",
            c_idx,
            cont_rec.offset,
            "WARC-Segment-Total-Length is only permitted on the final continuation segment",
          )
          chain_ok = false
        }
        if is_truncated_header(cont_rec.header) {
          push_diag(
            diags,
            Error,
            "INVALID_SEGMENT_TRUNCATION",
            c_idx,
            cont_rec.offset,
            "WARC-Truncated is only permitted on the final continuation segment",
          )
          chain_ok = false
        }
      }
      total_i64 = total_i64 + cont_rec.payload.length().to_int64()
      if total_i64 > 2147483647L {
        size_overflow = true
      }
    }
    let (last_idx, _, last_rec) = segs[segs.length() - 1]
    let last_hdr = last_rec.header
    if last_hdr.get("WARC-Segment-Total-Length") is None {
      push_diag(
        diags,
        Error,
        "INCOMPLETE_SEGMENTED_RECORD",
        idx,
        rec.offset,
        "segmented record \{oid} is missing final continuation segment with mandatory WARC-Segment-Total-Length",
      )
      chain_ok = false
    } else if last_hdr.get_all("WARC-Segment-Total-Length").length() == 1 {
      match last_hdr.segment_total_length() {
        Some(expected_total) =>
          if expected_total != total_i64 {
            push_diag(
              diags,
              Error,
              "SEGMENT_TOTAL_LENGTH_MISMATCH",
              last_idx,
              last_rec.offset,
              "WARC-Segment-Total-Length \{expected_total.to_string()} != reassembled \{total_i64.to_string()}",
            )
            chain_ok = false
          }
        None => chain_ok = false
      }
    } else {
      chain_ok = false
    }
    if chain_ok && !size_overflow {
      let final_truncated = is_truncated_header(last_hdr)
      if !final_truncated && wt_opt != Some(@header.Revisit) {
        let mut need_digest_check = match hdr.payload_digest() {
          Some(pd) => @digest.parse_warc_digest(pd) is Ok(_)
          None => false
        }
        if !need_digest_check {
          for s in segs {
            match s.2.header.payload_digest() {
              Some(pd) if @digest.parse_warc_digest(pd) is Ok(_) => {
                need_digest_check = true
                break
              }
              _ => ()
            }
          }
        }
        if need_digest_check {
          let buf = @buffer.Buffer(capacity=total_i64.to_int())
          buf.write_bytesview(rec.payload[:])
          for s in segs {
            buf.write_bytesview(s.2.payload[:])
          }
          let full_payload = buf.to_bytes()
          match hdr.payload_digest() {
            Some(pd) =>
              match @digest.parse_warc_digest(pd) {
                Ok(@digest.Md5(_))
                | Ok(@digest.Sha1(_))
                | Ok(@digest.Sha256(_))
                | Ok(@digest.Sha384(_))
                | Ok(@digest.Sha512(_)) =>
                  verify_payload_digest_against(
                    diags,
                    idx,
                    rec.offset,
                    hdr,
                    wt_opt,
                    full_payload,
                    pd,
                    record_by_id,
                    head_response_ids,
                    connect_response_ids,
                    body_carrying_response_ids,
                    mode,
                  )
                _ => ()
              }
            None => ()
          }
          for s in segs {
            let (c_idx, _, cont_rec) = s
            match cont_rec.header.payload_digest() {
              Some(pd) =>
                match @digest.parse_warc_digest(pd) {
                  Ok(@digest.Md5(_))
                  | Ok(@digest.Sha1(_))
                  | Ok(@digest.Sha256(_))
                  | Ok(@digest.Sha384(_))
                  | Ok(@digest.Sha512(_)) =>
                    verify_payload_digest_against(
                      diags,
                      c_idx,
                      cont_rec.offset,
                      hdr,
                      wt_opt,
                      full_payload,
                      pd,
                      record_by_id,
                      head_response_ids,
                      connect_response_ids,
                      body_carrying_response_ids,
                      mode,
                    )
                  _ => ()
                }
              None => ()
            }
          }
        }
      }
    }
  }
  // Cross-record ISO 28500 §9 verification for orphan continuation chains (missing origin)
  for oid in orphan_origin_order {
    let segs = match cont_by_origin.get(oid) {
      Some(arr) if !arr.is_empty() => arr
      _ => continue
    }
    let (first_idx, _, first_rec) = segs[0]
    let (last_idx, _, last_rec) = segs[segs.length() - 1]
    let last_hdr = last_rec.header
    if last_hdr.get("WARC-Segment-Total-Length") is None {
      push_diag(
        diags,
        Error,
        "INCOMPLETE_SEGMENTED_RECORD",
        first_idx,
        first_rec.offset,
        "orphan continuation chain for \{oid} is missing origin record (segment 1) and final WARC-Segment-Total-Length",
      )
    } else {
      push_diag(
        diags,
        Error,
        "INCOMPLETE_SEGMENTED_RECORD",
        first_idx,
        first_rec.offset,
        "orphan continuation chain for \{oid} is missing origin record (segment 1)",
      )
    }
    let seen_seg_nums : Map[Int32, Bool] = Map([])
    let mut prev_seg_num = 0
    let mut observed_sum = 0L
    let first_uri = first_rec.header.target_uri()
    for j in 0..<segs.length() {
      let (c_idx, seg_num, cont_rec) = segs[j]
      if seen_seg_nums.contains(seg_num) {
        push_diag(
          diags,
          Error,
          "OUT_OF_ORDER_SEGMENT",
          c_idx,
          cont_rec.offset,
          "duplicate WARC-Segment-Number \{seg_num.to_string()} for orphan continuation chain \{oid}",
        )
      } else {
        seen_seg_nums[seg_num] = true
        if j > 0 && seg_num != prev_seg_num + 1 {
          push_diag(
            diags,
            Error,
            "OUT_OF_ORDER_SEGMENT",
            c_idx,
            cont_rec.offset,
            "expected WARC-Segment-Number \{(prev_seg_num + 1).to_string()} after \{prev_seg_num.to_string()} for orphan continuation chain \{oid}, got \{seg_num.to_string()}",
          )
        }
      }
      prev_seg_num = seg_num
      if j > 0 {
        match (first_uri, cont_rec.header.target_uri()) {
          (Some(fu), Some(cu)) if !@surt.uris_equivalent(fu, cu) =>
            push_diag(
              diags,
              Error,
              "SEGMENT_TARGET_URI_MISMATCH",
              c_idx,
              cont_rec.offset,
              "continuation WARC-Target-URI (\{cu}) does not match earlier continuation (\{fu})",
            )
          (Some(fu), None) if !fu.trim().is_empty() =>
            push_diag(
              diags,
              Error,
              "SEGMENT_TARGET_URI_MISMATCH",
              c_idx,
              cont_rec.offset,
              "continuation segment missing WARC-Target-URI matching earlier continuation (\{fu})",
            )
          (None, Some(cu)) if !cu.trim().is_empty() =>
            push_diag(
              diags,
              Error,
              "SEGMENT_TARGET_URI_MISMATCH",
              c_idx,
              cont_rec.offset,
              "continuation segment carries WARC-Target-URI (\{cu}) absent from earlier continuation",
            )
          _ => ()
        }
      }
      if j < segs.length() - 1 {
        if cont_rec.header.get("WARC-Segment-Total-Length") is Some(_) {
          push_diag(
            diags,
            Error,
            "INVALID_SEGMENT_TOTAL_LENGTH",
            c_idx,
            cont_rec.offset,
            "WARC-Segment-Total-Length is only permitted on the final continuation segment",
          )
        }
        if is_truncated_header(cont_rec.header) {
          push_diag(
            diags,
            Error,
            "INVALID_SEGMENT_TRUNCATION",
            c_idx,
            cont_rec.offset,
            "WARC-Truncated is only permitted on the final continuation segment",
          )
        }
      }
      observed_sum = observed_sum + cont_rec.payload.length().to_int64()
    }
    if last_hdr.get("WARC-Segment-Total-Length") is Some(_) &&
      last_hdr.get_all("WARC-Segment-Total-Length").length() == 1 {
      match last_hdr.segment_total_length() {
        Some(expected_total) =>
          if expected_total < observed_sum {
            push_diag(
              diags,
              Error,
              "SEGMENT_TOTAL_LENGTH_MISMATCH",
              last_idx,
              last_rec.offset,
              "WARC-Segment-Total-Length \{expected_total.to_string()} < observed orphan continuation length \{observed_sum.to_string()}",
            )
          }
        None => ()
      }
    }
  }
  let mut error_count = 0
  let mut warning_count = 0
  for d in diags {
    match d.severity {
      Error => error_count = error_count + 1
      Warning => warning_count = warning_count + 1
    }
  }
  {
    record_count: records.length(),
    error_count,
    warning_count,
    diagnostics: diags,
  }
}
