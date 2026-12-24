///|
/// Errors returned by ISO 28500 §9 record segmentation and reassembly.
#derive(Eq, Debug)
pub(all) enum PipelineError {
  InvalidSegmentSize(String)
  MissingOriginRecord(String)
  MissingSegmentNumber(String)
  OutOfOrderSegment(String)
  TotalLengthMismatch(String)
  PayloadDigestMismatch(String)
  WaczError(String)
}

///|
fn derive_continuation_id(origin_id : String, seg_num : Int32) -> String {
  let clean = origin_id.trim().to_owned()
  if clean.length() >= 3 && clean.has_prefix("<") && clean.has_suffix(">") {
    let inner = clean[0:clean.length() - 1].to_owned()
    inner + "-seg-" + seg_num.to_string() + ">"
  } else {
    "<urn:segment:" + seg_num.to_string() + ">"
  }
}

///|
fn next_segment_end(
  pos : Int32,
  max_segment_bytes : Int32,
  total : Int32,
) -> Int32 {
  let rem = total - pos
  if max_segment_bytes < rem {
    pos + max_segment_bytes
  } else {
    total
  }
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
fn find_duplicate_segment_singleton(hdr : @header.WarcHeader) -> String? {
  let singletons : Array[String] = [
    "WARC-Type", "WARC-Record-ID", "Content-Length", "WARC-Target-URI", "WARC-Block-Digest",
    "WARC-Payload-Digest", "WARC-Truncated", "WARC-Segment-Number", "WARC-Segment-Origin-ID",
    "WARC-Segment-Total-Length",
  ]
  for name in singletons {
    if hdr.get_all(name).length() > 1 {
      return Some(name)
    }
  }
  None
}

///|
fn compute_logical_payload_digest(record : @codec.WarcRecord) -> String? {
  match record.header.payload_digest() {
    Some(pd) => Some(pd)
    None => {
      if is_truncated_header(record.header) {
        return None
      }
      match record.header.warc_type() {
        Some(@header.Response) if is_http_media_type(
            record.header,
            default_when_absent=true,
          ) =>
          match @http_payload.parse_http_response(record.payload) {
            Ok(resp) =>
              match @http_payload.extract_entity_body(resp) {
                Ok(entity) => Some(@digest.format_warc_digest_sha256(entity))
                Err(_) => None
              }
            Err(_) => None
          }
        Some(@header.Request) if is_http_media_type(
            record.header,
            default_when_absent=true,
          ) =>
          match @http_payload.parse_http_request(record.payload) {
            Ok(req) =>
              match @http_payload.extract_request_entity_body(req) {
                Ok(entity) => Some(@digest.format_warc_digest_sha256(entity))
                Err(_) => None
              }
            Err(_) => None
          }
        Some(@header.WarcInfo)
        | Some(@header.Metadata)
        | Some(@header.Revisit) => None
        _ => Some(@digest.format_warc_digest_sha256(record.payload))
      }
    }
  }
}

///|
/// Splits an oversized `WarcRecord` into ISO 28500 §9 segmented records (`WARC-Segment-Number: 1`
/// origin record plus `continuation` records), each with payload `<= max_segment_bytes`.
pub fn segment_record(
  record : @codec.WarcRecord,
  max_segment_bytes~ : Int32,
) -> Result[Array[@codec.WarcRecord], PipelineError] {
  if max_segment_bytes <= 0 {
    return Err(InvalidSegmentSize("max_segment_bytes must be > 0"))
  }
  if record.header.warc_type() == Some(@header.Continuation) {
    return Err(OutOfOrderSegment("cannot segment a continuation record"))
  }
  if record.header.get("WARC-Segment-Number") is Some(_) ||
    record.header.get("WARC-Segment-Origin-ID") is Some(_) ||
    record.header.get("WARC-Segment-Total-Length") is Some(_) {
    return Err(
      OutOfOrderSegment("cannot re-segment an already segmented record"),
    )
  }
  let total = record.payload.length()
  if total <= max_segment_bytes {
    return Ok([record])
  }
  let origin_id = match record.header.record_id() {
    Some(id) =>
      if !is_uri_angle_wrapped(id) {
        return Err(
          MissingOriginRecord(
            "cannot segment record without valid <...> WARC-Record-ID",
          ),
        )
      } else {
        id.trim().to_owned()
      }
    None =>
      return Err(
        MissingOriginRecord("cannot segment record without WARC-Record-ID"),
      )
  }
  let trunc_reason : String? = match record.header.truncated() {
    Some(r) if !r.trim().is_empty() => Some(r)
    _ => None
  }
  let logical_pd = compute_logical_payload_digest(record)
  let first_slice = record.payload[0:max_segment_bytes].to_owned()
  let mut first_hdr = record.header
    .without_field("WARC-Segment-Origin-ID")
    .without_field("WARC-Segment-Total-Length")
    .without_field("WARC-Truncated")
    .with_field("WARC-Segment-Number", "1")
    .with_field("Content-Length", first_slice.length().to_string())
    .with_field(
      "WARC-Block-Digest",
      @digest.format_warc_digest_sha256(first_slice),
    )
  match logical_pd {
    Some(pd) => first_hdr = first_hdr.with_field("WARC-Payload-Digest", pd)
    None => ()
  }
  let out : Array[@codec.WarcRecord] = [
    { header: first_hdr, payload: first_slice, offset: 0L, record_length: 0L, },
  ]
  let mut pos = max_segment_bytes
  let mut seg_num = 2
  while pos < total {
    let end = next_segment_end(pos, max_segment_bytes, total)
    let slice = record.payload[pos:end].to_owned()
    let fields : Array[(String, String)] = [
      ("WARC-Type", "continuation"),
      ("WARC-Record-ID", derive_continuation_id(origin_id, seg_num)),
    ]
    match record.header.warc_date() {
      Some(d) => fields.push(("WARC-Date", d))
      None => ()
    }
    match record.header.target_uri() {
      Some(u) => fields.push(("WARC-Target-URI", u))
      None => ()
    }
    fields.push(("WARC-Segment-Origin-ID", origin_id))
    fields.push(("WARC-Segment-Number", seg_num.to_string()))
    if end == total {
      fields.push(("WARC-Segment-Total-Length", total.to_string()))
      match trunc_reason {
        Some(tr) => fields.push(("WARC-Truncated", tr))
        None => ()
      }
    }
    fields.push(("WARC-Block-Digest", @digest.format_warc_digest_sha256(slice)))
    fields.push(("Content-Length", slice.length().to_string()))
    out.push(@codec.make_record(record.header.version, fields, slice))
    pos = end
    seg_num = seg_num + 1
  }
  Ok(out)
}

///|
fn verify_segment_block_digest(
  record : @codec.WarcRecord,
) -> Result[Unit, PipelineError] {
  match record.header.block_digest() {
    None => Ok(())
    Some(bd) =>
      match @digest.verify_warc_digest(bd, record.payload) {
        Ok(true) => Ok(())
        Err(@digest.InvalidAlgorithm(msg)) =>
          Err(
            PayloadDigestMismatch(
              "unsupported segment WARC-Block-Digest algorithm: \{msg}",
            ),
          )
        _ =>
          Err(
            PayloadDigestMismatch(
              "segment WARC-Block-Digest verification failed",
            ),
          )
      }
  }
}

///|
fn classify_seg_concurrent_requests(
  hdr : @header.WarcHeader,
  record_by_id : Map[String, @codec.WarcRecord],
  head_response_ids : Map[String, Bool],
  connect_response_ids : Map[String, Bool],
  body_req_response_ids : Map[String, Bool],
) -> (Bool, Bool, Bool) {
  let mut is_head = match hdr.record_id() {
    Some(rid) => head_response_ids.contains(rid)
    None => false
  }
  let mut is_connect = match hdr.record_id() {
    Some(rid) => connect_response_ids.contains(rid)
    None => false
  }
  let mut has_body_req = match hdr.record_id() {
    Some(rid) => body_req_response_ids.contains(rid)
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
              } else {
                has_body_req = true
              }
            }
            Err(_) => ()
          }
        }
      None => ()
    }
  }
  (is_head, is_connect, has_body_req)
}

///|
fn verify_single_logical_payload_digest(
  header : @header.WarcHeader,
  full_payload : Bytes,
  pd : String,
  record_by_id : Map[String, @codec.WarcRecord],
  head_response_ids : Map[String, Bool],
  connect_response_ids : Map[String, Bool],
  body_req_response_ids : Map[String, Bool],
) -> Result[Unit, PipelineError] {
  if is_truncated_header(header) || header.warc_type() == Some(@header.Revisit) {
    return match @digest.parse_warc_digest(pd) {
      Ok(@digest.Other(algo, _)) =>
        Err(
          PayloadDigestMismatch(
            "unsupported reassembled WARC-Payload-Digest algorithm: \{algo}",
          ),
        )
      Ok(_) => Ok(())
      Err(_) =>
        Err(
          PayloadDigestMismatch(
            "invalid WARC-Payload-Digest header on truncated or revisit reassembled record",
          ),
        )
    }
  }
  match header.warc_type() {
    Some(@header.Response) if is_http_media_type(
        header,
        default_when_absent=true,
      ) =>
      match @http_payload.parse_http_response(full_payload) {
        Err(_) =>
          Err(
            PayloadDigestMismatch(
              "failed to parse HTTP response for reassembled WARC-Payload-Digest verification",
            ),
          )
        Ok(resp) => {
          let (is_head, is_connect, has_body_req) = classify_seg_concurrent_requests(
            header, record_by_id, head_response_ids, connect_response_ids, body_req_response_ids,
          )
          let is_explicit_bodiless = !has_body_req &&
            (
              is_head ||
              (is_connect && resp.status_code >= 200 && resp.status_code <= 299)
            )
          let entity_res = if resp.body.is_empty() &&
            resp.is_chunked() &&
            is_explicit_bodiless {
            Ok(b"")
          } else {
            @http_payload.extract_entity_body(resp)
          }
          match entity_res {
            Err(_) =>
              Err(
                PayloadDigestMismatch(
                  "failed to decode chunked HTTP body for reassembled WARC-Payload-Digest verification",
                ),
              )
            Ok(entity) =>
              match @digest.verify_warc_digest(pd, entity) {
                Ok(true) => Ok(())
                Err(@digest.InvalidAlgorithm(msg)) =>
                  Err(
                    PayloadDigestMismatch(
                      "unsupported reassembled HTTP response WARC-Payload-Digest algorithm: \{msg}",
                    ),
                  )
                _ =>
                  Err(
                    PayloadDigestMismatch(
                      "reassembled HTTP response payload digest mismatch",
                    ),
                  )
              }
          }
        }
      }
    Some(@header.Request) if is_http_media_type(
        header,
        default_when_absent=true,
      ) =>
      match @http_payload.parse_http_request(full_payload) {
        Err(_) =>
          Err(
            PayloadDigestMismatch(
              "failed to parse HTTP request for reassembled WARC-Payload-Digest verification",
            ),
          )
        Ok(req) =>
          match @http_payload.extract_request_entity_body(req) {
            Err(_) =>
              Err(
                PayloadDigestMismatch(
                  "failed to decode chunked HTTP request body for reassembled WARC-Payload-Digest verification",
                ),
              )
            Ok(entity) =>
              match @digest.verify_warc_digest(pd, entity) {
                Ok(true) => Ok(())
                Err(@digest.InvalidAlgorithm(msg)) =>
                  Err(
                    PayloadDigestMismatch(
                      "unsupported reassembled HTTP request WARC-Payload-Digest algorithm: \{msg}",
                    ),
                  )
                _ =>
                  Err(
                    PayloadDigestMismatch(
                      "reassembled HTTP request payload digest mismatch",
                    ),
                  )
              }
          }
      }
    _ =>
      match @digest.verify_warc_digest(pd, full_payload) {
        Ok(true) => Ok(())
        Err(@digest.InvalidAlgorithm(msg)) =>
          Err(
            PayloadDigestMismatch(
              "unsupported reassembled WARC-Payload-Digest algorithm: \{msg}",
            ),
          )
        _ =>
          Err(
            PayloadDigestMismatch("reassembled record payload digest mismatch"),
          )
      }
  }
}

///|
fn verify_reassembled_payload_digest(
  header : @header.WarcHeader,
  full_payload : Bytes,
  record_by_id : Map[String, @codec.WarcRecord],
  head_response_ids : Map[String, Bool],
  connect_response_ids : Map[String, Bool],
  body_req_response_ids : Map[String, Bool],
) -> Result[Unit, PipelineError] {
  match header.payload_digest() {
    None => Ok(())
    Some(pd) =>
      verify_single_logical_payload_digest(
        header, full_payload, pd, record_by_id, head_response_ids, connect_response_ids,
        body_req_response_ids,
      )
  }
}

///|
fn verify_segment_content_length(
  rec : @codec.WarcRecord,
) -> Result[Unit, PipelineError] {
  match rec.header.parse_content_length() {
    Ok(cl) =>
      if cl == rec.payload.length().to_int64() {
        Ok(())
      } else {
        Err(
          TotalLengthMismatch(
            "segment Content-Length \{cl.to_string()} != payload length \{rec.payload.length().to_string()}",
          ),
        )
      }
    Err(_) =>
      Err(TotalLengthMismatch("segment has missing or invalid Content-Length"))
  }
}

///|
/// Reassembles ISO 28500 §9 segmented records (`segment 1` + `continuation` records)
/// back into logical unsegmented records and verifies total lengths and payload digests.
pub fn reassemble_segments(
  records : Array[@codec.WarcRecord],
) -> Result[Array[@codec.WarcRecord], PipelineError] {
  let origin_ids : Map[String, Bool] = Map([])
  let seen_record_ids : Map[String, Bool] = Map([])
  let record_by_id : Map[String, @codec.WarcRecord] = Map([])
  let head_response_ids : Map[String, Bool] = Map([])
  let connect_response_ids : Map[String, Bool] = Map([])
  let body_req_response_ids : Map[String, Bool] = Map([])
  let cont_by_origin : Map[String, Array[(Int32, @codec.WarcRecord)]] = Map([])
  let before_origin : Array[String] = []
  for rec in records {
    let hdr = rec.header
    match find_duplicate_segment_singleton(hdr) {
      Some(dup_name) =>
        return Err(
          OutOfOrderSegment("duplicate non-repeatable WARC header: \{dup_name}"),
        )
      None => ()
    }
    match hdr.record_id() {
      Some(id) if !id.trim().is_empty() =>
        if !record_by_id.contains(id) {
          record_by_id[id] = rec
        }
      _ => ()
    }
    match hdr.warc_type() {
      Some(@header.Continuation) => {
        let origin_id = match hdr.segment_origin_id() {
          Some(oid) =>
            if oid.trim().is_empty() {
              return Err(
                MissingOriginRecord(
                  "continuation record has empty WARC-Segment-Origin-ID",
                ),
              )
            } else {
              oid
            }
          None =>
            return Err(
              MissingOriginRecord(
                "continuation record missing WARC-Segment-Origin-ID",
              ),
            )
        }
        let seg_num = match hdr.get("WARC-Segment-Number") {
          None =>
            return Err(
              MissingSegmentNumber(
                "continuation record missing WARC-Segment-Number",
              ),
            )
          Some(_) =>
            match hdr.segment_number() {
              None =>
                return Err(
                  MissingSegmentNumber(
                    "continuation record has invalid WARC-Segment-Number",
                  ),
                )
              Some(n) =>
                if n < 2 {
                  return Err(
                    OutOfOrderSegment(
                      "continuation segment number must be >= 2, got \{n.to_string()}",
                    ),
                  )
                } else {
                  n
                }
            }
        }
        let cont_id = match hdr.record_id() {
          Some(id) if is_uri_angle_wrapped(id) => id.trim().to_owned()
          _ =>
            return Err(
              MissingOriginRecord(
                "continuation record missing valid <...> WARC-Record-ID",
              ),
            )
        }
        if seen_record_ids.contains(cont_id) {
          return Err(
            OutOfOrderSegment(
              "duplicate WARC-Record-ID across segments: \{cont_id}",
            ),
          )
        }
        seen_record_ids[cont_id] = true
        if !origin_ids.contains(origin_id) {
          before_origin.push(origin_id)
        }
        match cont_by_origin.get(origin_id) {
          Some(arr) => arr.push((seg_num, rec))
          None => cont_by_origin[origin_id] = [(seg_num, rec)]
        }
      }
      _ => {
        if hdr.get("WARC-Segment-Origin-ID") is Some(_) {
          return Err(
            OutOfOrderSegment(
              "WARC-Segment-Origin-ID is only permitted on continuation records",
            ),
          )
        }
        if hdr.get("WARC-Segment-Total-Length") is Some(_) {
          return Err(
            TotalLengthMismatch(
              "WARC-Segment-Total-Length is only permitted on the final continuation segment",
            ),
          )
        }
        match hdr.get("WARC-Segment-Number") {
          None =>
            match hdr.record_id() {
              Some(id) if !id.is_empty() => {
                if seen_record_ids.contains(id) {
                  return Err(
                    OutOfOrderSegment(
                      "duplicate WARC-Record-ID across segments: \{id}",
                    ),
                  )
                }
                seen_record_ids[id] = true
              }
              _ => ()
            }
          Some(_) =>
            match hdr.segment_number() {
              Some(1) => {
                let oid = match hdr.record_id() {
                  Some(id) if is_uri_angle_wrapped(id) => id.trim().to_owned()
                  _ =>
                    return Err(
                      MissingOriginRecord(
                        "segmented origin record missing valid <...> WARC-Record-ID",
                      ),
                    )
                }
                if origin_ids.contains(oid) || seen_record_ids.contains(oid) {
                  return Err(
                    OutOfOrderSegment(
                      "duplicate segmented origin WARC-Record-ID: \{oid}",
                    ),
                  )
                }
                origin_ids[oid] = true
                seen_record_ids[oid] = true
              }
              _ =>
                return Err(
                  OutOfOrderSegment(
                    "non-continuation record must have WARC-Segment-Number: 1",
                  ),
                )
            }
        }
      }
    }
  }
  for oid, _ in cont_by_origin {
    if !origin_ids.contains(oid) {
      return Err(
        MissingOriginRecord(
          "orphan continuation record refers to missing origin \{oid}",
        ),
      )
    }
  }
  for oid in before_origin {
    return Err(
      OutOfOrderSegment("continuation record appeared before origin \{oid}"),
    )
  }
  let request_full_payloads : Map[String, Bytes] = Map([])
  for oid, arr in cont_by_origin {
    match record_by_id.get(oid) {
      Some(origin) if origin.header.warc_type() == Some(@header.Request) &&
        origin.header.segment_number() == Some(1) => {
        let sorted = arr.copy()
        sorted.sort_by(fn(a, b) { a.0.compare(b.0) })
        let buf = @buffer.Buffer()
        buf.write_bytesview(origin.payload[:])
        for pair in sorted {
          buf.write_bytesview(pair.1.payload[:])
        }
        let full = buf.to_bytes()
        request_full_payloads[oid] = full
        record_by_id[oid] = { ..origin, payload: full, }
      }
      _ => ()
    }
  }
  for rec in records {
    if rec.header.warc_type() == Some(@header.Request) {
      let payload = match rec.header.segment_number() {
        Some(1) =>
          match rec.header.record_id() {
            Some(rid) =>
              match request_full_payloads.get(rid) {
                Some(full) => full
                None => rec.payload
              }
            None => rec.payload
          }
        _ => rec.payload
      }
      match @http_payload.parse_http_request(payload) {
        Ok(req) => {
          let m = req.method_name.to_upper()
          for cid in rec.header.concurrent_to() {
            if m == "HEAD" {
              head_response_ids[cid] = true
            } else if m == "CONNECT" {
              connect_response_ids[cid] = true
            } else {
              body_req_response_ids[cid] = true
            }
          }
        }
        _ => ()
      }
    }
  }
  let out : Array[@codec.WarcRecord] = []
  for rec in records {
    if rec.header.warc_type() == Some(@header.Continuation) {
      continue
    }
    match rec.header.segment_number() {
      None => out.push(rec)
      Some(1) => {
        if is_truncated_header(rec.header) {
          return Err(
            OutOfOrderSegment(
              "WARC-Truncated is only permitted on the final continuation segment",
            ),
          )
        }
        match verify_segment_content_length(rec) {
          Ok(_) => ()
          Err(e) => return Err(e)
        }
        let oid = rec.header.record_id().unwrap_or("")
        let origin_uri = rec.header.target_uri()
        let segs = match cont_by_origin.get(oid) {
          Some(arr) => arr
          None =>
            return Err(
              OutOfOrderSegment(
                "segmented origin record \{oid} has no continuation segments",
              ),
            )
        }
        if segs.is_empty() {
          return Err(
            OutOfOrderSegment(
              "segmented origin record \{oid} has no continuation segments",
            ),
          )
        }
        match verify_segment_block_digest(rec) {
          Ok(_) => ()
          Err(e) => return Err(e)
        }
        let mut total_i64 = rec.payload.length().to_int64()
        for i in 0..<segs.length() {
          let expected_seg = i + 2
          let (seg_num, cont_rec) = segs[i]
          if seg_num != expected_seg {
            return Err(
              OutOfOrderSegment(
                "expected segment \{expected_seg.to_string()} for \{oid}, got \{seg_num.to_string()}",
              ),
            )
          }
          match verify_segment_content_length(cont_rec) {
            Ok(_) => ()
            Err(e) => return Err(e)
          }
          match (origin_uri, cont_rec.header.target_uri()) {
            (Some(ou), Some(cu)) if !@surt.uris_equivalent(ou, cu) =>
              return Err(
                OutOfOrderSegment(
                  "continuation WARC-Target-URI (\{cu}) does not match origin (\{ou})",
                ),
              )
            (Some(ou), None) if !ou.is_empty() =>
              return Err(
                OutOfOrderSegment(
                  "continuation segment missing WARC-Target-URI matching origin (\{ou})",
                ),
              )
            (None, Some(cu)) if !cu.is_empty() =>
              return Err(
                OutOfOrderSegment(
                  "continuation segment carries WARC-Target-URI (\{cu}) absent from origin",
                ),
              )
            _ => ()
          }
          match verify_segment_block_digest(cont_rec) {
            Ok(_) => ()
            Err(e) => return Err(e)
          }
          total_i64 = total_i64 + cont_rec.payload.length().to_int64()
          if total_i64 > 2147483647L {
            return Err(
              InvalidSegmentSize(
                "reassembled segmented WARC payload exceeds 2 GiB buffer limit",
              ),
            )
          }
        }
        for j in 0..<(segs.length() - 1) {
          let cont_hdr = segs[j].1.header
          if cont_hdr.get("WARC-Segment-Total-Length") is Some(_) {
            return Err(
              TotalLengthMismatch(
                "WARC-Segment-Total-Length is only permitted on the final continuation segment",
              ),
            )
          }
          if is_truncated_header(cont_hdr) {
            return Err(
              OutOfOrderSegment(
                "WARC-Truncated is only permitted on the final continuation segment",
              ),
            )
          }
        }
        let last_hdr = segs[segs.length() - 1].1.header
        if last_hdr.get("WARC-Segment-Total-Length") is None {
          return Err(
            TotalLengthMismatch(
              "incomplete segmented record \{oid}: missing final continuation segment with mandatory WARC-Segment-Total-Length",
            ),
          )
        }
        match last_hdr.segment_total_length() {
          Some(expected_total) =>
            if expected_total != total_i64 {
              return Err(
                TotalLengthMismatch(
                  "WARC-Segment-Total-Length \{expected_total.to_string()} != reassembled \{total_i64.to_string()}",
                ),
              )
            }
          None =>
            return Err(
              TotalLengthMismatch(
                "invalid WARC-Segment-Total-Length header on continuation segment",
              ),
            )
        }
        let buf = @buffer.Buffer(capacity=total_i64.to_int())
        buf.write_bytesview(rec.payload[:])
        for i in 0..<segs.length() {
          buf.write_bytesview(segs[i].1.payload[:])
        }
        let full_payload = buf.to_bytes()
        let mut rebuilt_hdr = rec.header
          .without_field("WARC-Segment-Number")
          .without_field("WARC-Segment-Origin-ID")
          .without_field("WARC-Segment-Total-Length")
          .with_field("Content-Length", full_payload.length().to_string())
          .with_field(
            "WARC-Block-Digest",
            @digest.format_warc_digest_sha256(full_payload),
          )
        match last_hdr.truncated() {
          Some(reason) if !reason.trim().is_empty() =>
            rebuilt_hdr = rebuilt_hdr.with_field("WARC-Truncated", reason)
          _ => ()
        }
        match
          verify_reassembled_payload_digest(
            rebuilt_hdr, full_payload, record_by_id, head_response_ids, connect_response_ids,
            body_req_response_ids,
          ) {
          Ok(_) => ()
          Err(e) => return Err(e)
        }
        for i in 0..<segs.length() {
          match segs[i].1.header.payload_digest() {
            Some(pd) =>
              match
                verify_single_logical_payload_digest(
                  rebuilt_hdr, full_payload, pd, record_by_id, head_response_ids,
                  connect_response_ids, body_req_response_ids,
                ) {
                Ok(_) => ()
                Err(e) => return Err(e)
              }
            None => ()
          }
        }
        out.push({
          header: rebuilt_hdr,
          payload: full_payload,
          offset: rec.offset,
          record_length: 0L,
        })
      }
      Some(_) =>
        return Err(
          OutOfOrderSegment(
            "non-continuation record must have WARC-Segment-Number: 1",
          ),
        )
    }
  }
  Ok(out)
}
