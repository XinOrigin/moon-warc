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
fn has_concurrent_head_request(
  hdr : @header.WarcHeader,
  record_by_id : Map[String, @codec.WarcRecord],
) -> Bool {
  for cid in hdr.concurrent_to() {
    match record_by_id.get(cid) {
      Some(req_rec) =>
        if req_rec.header.warc_type() == Some(@header.Request) {
          match @http_payload.parse_http_request(req_rec.payload) {
            Ok(req) => if req.method_name.to_upper() == "HEAD" { return true }
            Err(_) => ()
          }
        }
      None => ()
    }
  }
  false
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
          let is_head_resp = has_concurrent_head_request(hdr, record_by_id) ||
            (match hdr.record_id() {
              Some(rid) => head_response_ids.contains(rid)
              None => false
            })
          let entity_res = if resp.body.is_empty() &&
            resp.is_chunked() &&
            is_head_resp {
            Ok(b"")
          } else {
            @http_payload.extract_entity_body(resp)
          }
          match entity_res {
            Err(_) =>
              push_diag(
                diags,
                Error,
                "INVALID_HTTP_CHUNKED_BODY",
                idx,
                off,
                "failed to decode chunked HTTP body for WARC-Payload-Digest verification",
              )
            Ok(entity) =>
              match @digest.verify_warc_digest(pd, entity) {
                Ok(true) => ()
                Ok(false) =>
                  push_diag(
                    diags,
                    Error,
                    "PAYLOAD_DIGEST_MISMATCH",
                    idx,
                    off,
                    "WARC-Payload-Digest verification failed",
                  )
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
          }
        }
      }
    Some(@header.Request) if is_http_media_type(hdr, default_when_absent=true) =>
      match @http_payload.parse_http_request(payload_bytes) {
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
              match @digest.verify_warc_digest(pd, entity) {
                Ok(true) => ()
                Ok(false) =>
                  push_diag(
                    diags,
                    Error,
                    "PAYLOAD_DIGEST_MISMATCH",
                    idx,
                    off,
                    "WARC-Payload-Digest verification failed",
                  )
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
          }
      }
    _ =>
      match @digest.verify_warc_digest(pd, payload_bytes) {
        Ok(true) => ()
        Ok(false) =>
          push_diag(
            diags,
            Error,
            "PAYLOAD_DIGEST_MISMATCH",
            idx,
            off,
            "WARC-Payload-Digest verification failed",
          )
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
  }
}

///|
/// Validates an array of parsed `WarcRecord`s against ISO 28500 conformance rules:
/// mandatory headers, date & ID syntax, `Content-Length`, SHA-1/SHA-256 block & payload
/// digests (including HTTP response/request de-chunking, non-HTTP responses, and truncated
/// records), duplicate IDs, cross-record references, and §9 segmentation completeness.
pub fn validate_archive(records : Array[@codec.WarcRecord]) -> ValidationReport {
  let diags : Array[Diagnostic] = []
  let id_counts : Map[String, Int32] = Map([])
  let record_by_id : Map[String, @codec.WarcRecord] = Map([])
  let origin_index_by_id : Map[String, Int32] = Map([])
  let head_response_ids : Map[String, Bool] = Map([])
  let cont_by_origin : Map[String, Array[(Int32, Int32, @codec.WarcRecord)]] = Map([],
  )
  for idx in 0..<records.length() {
    let rec = records[idx]
    match rec.header.record_id() {
      Some(id) => {
        let prev = match id_counts.get(id) {
          Some(c) => c
          None => 0
        }
        id_counts[id] = prev + 1
        if !record_by_id.contains(id) {
          record_by_id[id] = rec
          origin_index_by_id[id] = idx
        }
      }
      None => ()
    }
    if rec.header.warc_type() == Some(@header.Request) {
      match @http_payload.parse_http_request(rec.payload) {
        Ok(req) if req.method_name.to_upper() == "HEAD" =>
          for cid in rec.header.concurrent_to() {
            head_response_ids[cid] = true
          }
        _ => ()
      }
    }
  }
  for idx in 0..<records.length() {
    let rec = records[idx]
    let hdr = rec.header
    let off = rec.offset
    let wt_opt = hdr.warc_type()
    if wt_opt is None {
      push_diag(
        diags,
        Error,
        "MISSING_WARC_TYPE",
        idx,
        off,
        "missing mandatory WARC-Type header",
      )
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
        match id_counts.get(id) {
          Some(cnt) =>
            if cnt > 1 {
              push_diag(
                diags,
                Error,
                "DUPLICATE_RECORD_ID",
                idx,
                off,
                "duplicate WARC-Record-ID: \{id}",
              )
            }
          None => ()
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
          Ok(_) => ()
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
                None =>
                  push_diag(
                    diags,
                    Warning,
                    "UNRESOLVED_SEGMENT_ORIGIN_ID",
                    idx,
                    off,
                    "WARC-Segment-Origin-ID target not found in archive: \{oid}",
                  )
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
              None => cont_by_origin[oid] = [(idx, n, rec)]
            }
          _ => ()
        }
      }
      _ => {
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
        match @digest.verify_warc_digest(bd, rec.payload) {
          Ok(true) => ()
          Ok(false) =>
            push_diag(
              diags,
              Error,
              "BLOCK_DIGEST_MISMATCH",
              idx,
              off,
              "WARC-Block-Digest verification failed",
            )
          Err(_) =>
            push_diag(
              diags,
              Error,
              "INVALID_BLOCK_DIGEST",
              idx,
              off,
              "invalid WARC-Block-Digest header: \{bd}",
            )
        }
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
          )
        }
      }
      None => ()
    }
    match hdr.refers_to() {
      Some(ref_id) =>
        if !id_counts.contains(ref_id) {
          push_diag(
            diags,
            Warning,
            "UNRESOLVED_REFERS_TO",
            idx,
            off,
            "WARC-Refers-To target not found in archive: \{ref_id}",
          )
        }
      None => ()
    }
    for cid in hdr.concurrent_to() {
      if !id_counts.contains(cid) {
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
    let mut chain_ok = true
    let mut total_i64 = rec.payload.length().to_int64()
    let mut size_overflow = false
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
      if j < segs.length() - 1 &&
        cont_rec.header.get("WARC-Segment-Total-Length") is Some(_) {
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
      let final_truncated = is_truncated_header(hdr) ||
        is_truncated_header(last_hdr)
      if !final_truncated {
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
            Some(pd) if @digest.parse_warc_digest(pd) is Ok(_) =>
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
              )
            _ => ()
          }
          for s in segs {
            let (c_idx, _, cont_rec) = s
            match cont_rec.header.payload_digest() {
              Some(pd) if @digest.parse_warc_digest(pd) is Ok(_) =>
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
                )
              _ => ()
            }
          }
        }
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
