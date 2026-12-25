///|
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
fn[T] esize(m : String) -> Result[T, PipelineError] {
  Err(InvalidSegmentSize(m))
}

///|
fn[T] morig(m : String) -> Result[T, PipelineError] {
  Err(MissingOriginRecord(m))
}

///|
fn[T] mseg(m : String) -> Result[T, PipelineError] {
  Err(MissingSegmentNumber(m))
}

///|
fn[T] ooo(m : String) -> Result[T, PipelineError] {
  Err(OutOfOrderSegment(m))
}

///|
fn[T] tlm(m : String) -> Result[T, PipelineError] {
  Err(TotalLengthMismatch(m))
}

///|
fn[T] pdm(m : String) -> Result[T, PipelineError] {
  Err(PayloadDigestMismatch(m))
}

///|
fn cid(oid : String, n : Int32) -> String {
  let clean = oid.trim().to_owned()
  if clean.length() >= 3 && clean.has_prefix("<") && clean.has_suffix(">") {
    clean[0:clean.length() - 1].to_owned() + "-seg-" + n.to_string() + ">"
  } else {
    "<urn:segment:" + n.to_string() + ">"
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
      let media = ct.split_once(";").map_or(ct, fn(p) { p.0.to_owned() })
      media.trim().to_owned().to_lower() == "application/http"
    }
  }
}

///|
fn is_truncated_header(hdr : @header.WarcHeader) -> Bool {
  hdr.truncated().map_or(false, fn(r) { !r.trim().is_empty() })
}

///|
fn angle_uri(s : String) -> Bool {
  let clean = s.trim().to_owned()
  let len = clean.length()
  guard len >= 3 && clean.has_prefix("<") && clean.has_suffix(">") else {
    return false
  }
  for i in 1..<(len - 1) {
    let code = clean[i].to_int()
    guard !(code <= 32 || code == 60 || code == 62) else { return false }
  }
  true
}

///|
fn dup_singleton(hdr : @header.WarcHeader) -> String? {
  let singletons = "WARC-Type WARC-Record-ID Content-Length WARC-Target-URI WARC-Block-Digest WARC-Payload-Digest WARC-Truncated WARC-Segment-Number WARC-Segment-Origin-ID WARC-Segment-Total-Length"
  for name in singletons.split(" ") {
    let n = name.to_owned()
    guard hdr.get_all(n).length() <= 1 else { return Some(n) }
  }
  None
}

///|
fn lpd(record : @codec.WarcRecord) -> String? {
  if record.header.payload_digest() is Some(pd) {
    return Some(pd)
  }
  guard !is_truncated_header(record.header) else { return None }
  let hdr = record.header
  match hdr.warc_type() {
    Some(@header.Response) if is_http_media_type(hdr, default_when_absent=true) =>
      @http_payload.parse_http_response(record.payload)
      .to_option()
      .bind(fn(resp) {
        @http_payload.extract_entity_body(resp)
        .to_option()
        .map(fn(entity) { @digest.format_warc_digest_sha256(entity) })
      })
    Some(@header.Request) if is_http_media_type(hdr, default_when_absent=true) =>
      @http_payload.parse_http_request(record.payload)
      .to_option()
      .bind(fn(req) {
        @http_payload.extract_request_entity_body(req)
        .to_option()
        .map(fn(entity) { @digest.format_warc_digest_sha256(entity) })
      })
    Some(@header.WarcInfo) | Some(@header.Metadata) | Some(@header.Revisit) =>
      None
    _ => Some(@digest.format_warc_digest_sha256(record.payload))
  }
}

///|
pub fn segment_record(
  record : @codec.WarcRecord,
  max_segment_bytes~ : Int32,
) -> Result[Array[@codec.WarcRecord], PipelineError] {
  guard max_segment_bytes > 0 else {
    return esize("max_segment_bytes must be > 0")
  }
  guard record.header.warc_type() != Some(@header.Continuation) else {
    return ooo("cannot segment a continuation record")
  }
  guard record.header.get("WARC-Segment-Number") is None &&
    record.header.get("WARC-Segment-Origin-ID") is None &&
    record.header.get("WARC-Segment-Total-Length") is None else {
    return ooo("cannot re-segment an already segmented record")
  }
  let total = record.payload.length()
  if total <= max_segment_bytes {
    return Ok([record])
  }
  let oid = match record.header.record_id() {
    Some(id) =>
      if !angle_uri(id) {
        return morig("cannot segment record without valid <...> WARC-Record-ID")
      } else {
        id.trim().to_owned()
      }
    None => return morig("cannot segment record without WARC-Record-ID")
  }
  let trunc : String? = match record.header.truncated() {
    Some(r) if !r.trim().is_empty() => Some(r)
    _ => None
  }
  let lpd = lpd(record)
  let fslice = record.payload[0:max_segment_bytes].to_owned()
  let mut fhdr = record.header
    .without_field("WARC-Segment-Origin-ID")
    .without_field("WARC-Segment-Total-Length")
    .without_field("WARC-Truncated")
    .with_field("WARC-Segment-Number", "1")
    .with_field("Content-Length", fslice.length().to_string())
    .with_field("WARC-Block-Digest", @digest.format_warc_digest_sha256(fslice))
  if lpd is Some(pd) {
    fhdr = fhdr.with_field("WARC-Payload-Digest", pd)
  }
  let out : Array[@codec.WarcRecord] = [
    {
      header: fhdr,
      payload: fslice,
      offset: 0L,
      record_length: 0L,
      logical_offset: 0L,
      logical_length: 0L,
    },
  ]
  let mut pos = max_segment_bytes
  let mut n = 2
  while pos < total {
    let end = next_segment_end(pos, max_segment_bytes, total)
    let sl = record.payload[pos:end].to_owned()
    let fs : Array[(String, String)] = [
      ("WARC-Type", "continuation"),
      ("WARC-Record-ID", cid(oid, n)),
    ]
    let _ = if record.header.warc_date() is Some(d) {
      fs.push(("WARC-Date", d))
    }
    let _ = if record.header.target_uri() is Some(u) {
      fs.push(("WARC-Target-URI", u))
    }
    fs.push(("WARC-Segment-Origin-ID", oid))
    fs.push(("WARC-Segment-Number", n.to_string()))
    if end == total {
      fs.push(("WARC-Segment-Total-Length", total.to_string()))
      let _ = if trunc is Some(tr) { fs.push(("WARC-Truncated", tr)) }
    }
    fs.push(("WARC-Block-Digest", @digest.format_warc_digest_sha256(sl)))
    fs.push(("Content-Length", sl.length().to_string()))
    out.push(@codec.make_record(record.header.version, fs, sl))
    pos = end
    n = n + 1
  }
  Ok(out)
}

///|
fn check_bd(record : @codec.WarcRecord) -> Result[Unit, PipelineError] {
  match record.header.block_digest() {
    None => Ok(())
    Some(bd) =>
      match @digest.verify_warc_digest(bd, record.payload) {
        Ok(true) => Ok(())
        Err(@digest.InvalidAlgorithm(msg)) =>
          pdm("unsupported segment WARC-Block-Digest algorithm: \{msg}")
        _ => pdm("segment WARC-Block-Digest verification failed")
      }
  }
}

///|
fn id_in(rid : String?, m : Map[String, Bool]) -> Bool {
  match rid {
    Some(r) => m.contains(r)
    None => false
  }
}

///|
fn classify_conc(
  hdr : @header.WarcHeader,
  by_id : Map[String, @codec.WarcRecord],
  head_ids : Map[String, Bool],
  conn_ids : Map[String, Bool],
  body_ids : Map[String, Bool],
) -> (Bool, Bool, Bool) {
  let rid = hdr.record_id()
  let mut is_head = id_in(rid, head_ids)
  let mut is_connect = id_in(rid, conn_ids)
  let mut has_body_req = id_in(rid, body_ids)
  for cid in hdr.concurrent_to() {
    guard by_id.get(cid) is Some(req_rec) else { continue }
    guard req_rec.header.warc_type() == Some(@header.Request) else { continue }
    guard @http_payload.parse_http_request(req_rec.payload) is Ok(req) else {
      continue
    }
    match req.method_name.to_upper() {
      "HEAD" => is_head = true
      "CONNECT" => is_connect = true
      _ => has_body_req = true
    }
  }
  (is_head, is_connect, has_body_req)
}

///|
fn verify_digest(
  pd : String,
  data : BytesView,
  unsupported : String,
  mismatch : String,
) -> Result[Unit, PipelineError] {
  match @digest.verify_warc_digest(pd, data) {
    Ok(true) => Ok(())
    Err(@digest.InvalidAlgorithm(msg)) => pdm(unsupported + msg)
    _ => pdm(mismatch)
  }
}

///|
fn verify_one_pd(
  hdr : @header.WarcHeader,
  full : Bytes,
  pd : String,
  by_id : Map[String, @codec.WarcRecord],
  head_ids : Map[String, Bool],
  conn_ids : Map[String, Bool],
  body_ids : Map[String, Bool],
) -> Result[Unit, PipelineError] {
  if is_truncated_header(hdr) || hdr.warc_type() == Some(@header.Revisit) {
    return match @digest.parse_warc_digest(pd) {
      Ok(@digest.Other(algo, _)) =>
        pdm("unsupported reassembled WARC-Payload-Digest algorithm: \{algo}")
      Ok(_) => Ok(())
      Err(_) =>
        pdm(
          "invalid WARC-Payload-Digest header on truncated or revisit reassembled record",
        )
    }
  }
  match hdr.warc_type() {
    Some(@header.Response) if is_http_media_type(hdr, default_when_absent=true) =>
      match @http_payload.parse_http_response(full) {
        Err(_) =>
          pdm(
            "failed to parse HTTP response for reassembled WARC-Payload-Digest verification",
          )
        Ok(resp) => {
          let (is_head, is_connect, has_body_req) = classify_conc(
            hdr, by_id, head_ids, conn_ids, body_ids,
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
              pdm(
                "failed to decode chunked HTTP body for reassembled WARC-Payload-Digest verification",
              )
            Ok(entity) =>
              verify_digest(
                pd, entity, "unsupported reassembled HTTP response WARC-Payload-Digest algorithm: ",
                "reassembled HTTP response payload digest mismatch",
              )
          }
        }
      }
    Some(@header.Request) if is_http_media_type(hdr, default_when_absent=true) =>
      match @http_payload.parse_http_request(full) {
        Err(_) =>
          pdm(
            "failed to parse HTTP request for reassembled WARC-Payload-Digest verification",
          )
        Ok(req) =>
          match @http_payload.extract_request_entity_body(req) {
            Err(_) =>
              pdm(
                "failed to decode chunked HTTP request body for reassembled WARC-Payload-Digest verification",
              )
            Ok(entity) =>
              verify_digest(
                pd, entity, "unsupported reassembled HTTP request WARC-Payload-Digest algorithm: ",
                "reassembled HTTP request payload digest mismatch",
              )
          }
      }
    _ =>
      verify_digest(
        pd, full, "unsupported reassembled WARC-Payload-Digest algorithm: ", "reassembled record payload digest mismatch",
      )
  }
}

///|
fn verify_reasm_pd(
  hdr : @header.WarcHeader,
  full : Bytes,
  by_id : Map[String, @codec.WarcRecord],
  head_ids : Map[String, Bool],
  conn_ids : Map[String, Bool],
  body_ids : Map[String, Bool],
) -> Result[Unit, PipelineError] {
  match hdr.payload_digest() {
    None => Ok(())
    Some(pd) =>
      verify_one_pd(hdr, full, pd, by_id, head_ids, conn_ids, body_ids)
  }
}

///|
fn check_cl(rec : @codec.WarcRecord) -> Result[Unit, PipelineError] {
  match rec.header.parse_content_length() {
    Ok(cl) =>
      if cl == rec.payload.length().to_int64() {
        Ok(())
      } else {
        tlm(
          "segment Content-Length \{cl.to_string()} != payload length \{rec.payload.length().to_string()}",
        )
      }
    Err(_) => tlm("segment has missing or invalid Content-Length")
  }
}

///|
pub fn reassemble_segments(
  records : Array[@codec.WarcRecord],
) -> Result[Array[@codec.WarcRecord], PipelineError] {
  let orig_ids : Map[String, Bool] = Map([])
  let seen_ids : Map[String, Bool] = Map([])
  let by_id : Map[String, @codec.WarcRecord] = Map([])
  let head_ids : Map[String, Bool] = Map([])
  let conn_ids : Map[String, Bool] = Map([])
  let body_ids : Map[String, Bool] = Map([])
  let cont_map : Map[String, Array[(Int32, @codec.WarcRecord)]] = Map([])
  let before : Array[String] = []
  for rec in records {
    let hdr = rec.header
    match dup_singleton(hdr) {
      Some(dup_name) =>
        return ooo("duplicate non-repeatable WARC header: \{dup_name}")
      None => ()
    }
    if hdr.record_id() is Some(id) &&
      !id.trim().is_empty() &&
      !by_id.contains(id) {
      by_id[id] = rec
    }
    match hdr.warc_type() {
      Some(@header.Continuation) => {
        let oid = match hdr.segment_origin_id() {
          Some(oid) if !oid.trim().is_empty() => oid
          Some(_) =>
            return morig("continuation record has empty WARC-Segment-Origin-ID")
          None =>
            return morig("continuation record missing WARC-Segment-Origin-ID")
        }
        let n = match hdr.get("WARC-Segment-Number") {
          None => return mseg("continuation record missing WARC-Segment-Number")
          Some(_) =>
            match hdr.segment_number() {
              None =>
                return mseg(
                  "continuation record has invalid WARC-Segment-Number",
                )
              Some(n) if n < 2 =>
                return ooo(
                  "continuation segment number must be >= 2, got \{n.to_string()}",
                )
              Some(n) => n
            }
        }
        let cid = match hdr.record_id() {
          Some(id) if angle_uri(id) => id.trim().to_owned()
          _ =>
            return morig(
              "continuation record missing valid <...> WARC-Record-ID",
            )
        }
        guard !seen_ids.contains(cid) else {
          return ooo("duplicate WARC-Record-ID across segments: \{cid}")
        }
        seen_ids[cid] = true
        let _ = if !orig_ids.contains(oid) { before.push(oid) }
        match cont_map.get(oid) {
          Some(arr) => arr.push((n, rec))
          None => cont_map[oid] = [(n, rec)]
        }
      }
      _ => {
        guard hdr.get("WARC-Segment-Origin-ID") is None else {
          return ooo(
            "WARC-Segment-Origin-ID is only permitted on continuation records",
          )
        }
        guard hdr.get("WARC-Segment-Total-Length") is None else {
          return tlm(
            "WARC-Segment-Total-Length is only permitted on the final continuation segment",
          )
        }
        match hdr.get("WARC-Segment-Number") {
          None =>
            match hdr.record_id() {
              Some(id) if !id.is_empty() => {
                guard !seen_ids.contains(id) else {
                  return ooo("duplicate WARC-Record-ID across segments: \{id}")
                }
                seen_ids[id] = true
              }
              _ => ()
            }
          Some(_) =>
            match hdr.segment_number() {
              Some(1) => {
                let oid = match hdr.record_id() {
                  Some(id) if angle_uri(id) => id.trim().to_owned()
                  _ =>
                    return morig(
                      "segmented origin record missing valid <...> WARC-Record-ID",
                    )
                }
                guard !(orig_ids.contains(oid) || seen_ids.contains(oid)) else {
                  return ooo(
                    "duplicate segmented origin WARC-Record-ID: \{oid}",
                  )
                }
                orig_ids[oid] = true
                seen_ids[oid] = true
              }
              _ =>
                return ooo(
                  "non-continuation record must have WARC-Segment-Number: 1",
                )
            }
        }
      }
    }
  }
  for oid, _ in cont_map {
    guard orig_ids.contains(oid) else {
      return morig("orphan continuation record refers to missing origin \{oid}")
    }
  }
  for oid in before {
    return ooo("continuation record appeared before origin \{oid}")
  }
  let req_full : Map[String, Bytes] = Map([])
  for oid, arr in cont_map {
    match by_id.get(oid) {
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
        req_full[oid] = full
        by_id[oid] = { ..origin, payload: full, }
      }
      _ => ()
    }
  }
  for rec in records {
    guard rec.header.warc_type() == Some(@header.Request) else { continue }
    let pl = match rec.header.segment_number() {
      Some(1) =>
        match rec.header.record_id() {
          Some(rid) => req_full.get(rid).unwrap_or(rec.payload)
          None => rec.payload
        }
      _ => rec.payload
    }
    guard @http_payload.parse_http_request(pl) is Ok(req) else { continue }
    let m = req.method_name.to_upper()
    for cid in rec.header.concurrent_to() {
      match m {
        "HEAD" => head_ids[cid] = true
        "CONNECT" => conn_ids[cid] = true
        _ => body_ids[cid] = true
      }
    }
  }
  let out : Array[@codec.WarcRecord] = []
  for rec in records {
    guard rec.header.warc_type() != Some(@header.Continuation) else { continue }
    match rec.header.segment_number() {
      None => out.push(rec)
      Some(1) => {
        guard !is_truncated_header(rec.header) else {
          return ooo(
            "WARC-Truncated is only permitted on the final continuation segment",
          )
        }
        match check_cl(rec) {
          Ok(_) => ()
          Err(e) => return Err(e)
        }
        let oid = rec.header.record_id().unwrap_or("")
        let ouri = rec.header.target_uri()
        let segs = match cont_map.get(oid) {
          Some(arr) if !arr.is_empty() => arr
          _ =>
            return ooo(
              "segmented origin record \{oid} has no continuation segments",
            )
        }
        match check_bd(rec) {
          Ok(_) => ()
          Err(e) => return Err(e)
        }
        let mut tot = rec.payload.length().to_int64()
        for i in 0..<segs.length() {
          let exp_seg = i + 2
          let (n, crec) = segs[i]
          guard n == exp_seg else {
            return ooo(
              "expected segment \{exp_seg.to_string()} for \{oid}, got \{n.to_string()}",
            )
          }
          match check_cl(crec) {
            Ok(_) => ()
            Err(e) => return Err(e)
          }
          match (ouri, crec.header.target_uri()) {
            (Some(ou), Some(cu)) if !@surt.uris_equivalent(ou, cu) =>
              return ooo(
                "continuation WARC-Target-URI (\{cu}) does not match origin (\{ou})",
              )
            (Some(ou), None) if !ou.is_empty() =>
              return ooo(
                "continuation segment missing WARC-Target-URI matching origin (\{ou})",
              )
            (None, Some(cu)) if !cu.is_empty() =>
              return ooo(
                "continuation segment carries WARC-Target-URI (\{cu}) absent from origin",
              )
            _ => ()
          }
          match check_bd(crec) {
            Ok(_) => ()
            Err(e) => return Err(e)
          }
          tot = tot + crec.payload.length().to_int64()
          guard tot <= 2147483647L else {
            return esize(
              "reassembled segmented WARC payload exceeds 2 GiB buffer limit",
            )
          }
        }
        for j in 0..<(segs.length() - 1) {
          let chdr = segs[j].1.header
          guard chdr.get("WARC-Segment-Total-Length") is None else {
            return tlm(
              "WARC-Segment-Total-Length is only permitted on the final continuation segment",
            )
          }
          guard !is_truncated_header(chdr) else {
            return ooo(
              "WARC-Truncated is only permitted on the final continuation segment",
            )
          }
        }
        let lhdr = segs[segs.length() - 1].1.header
        guard lhdr.get("WARC-Segment-Total-Length") is Some(_) else {
          return tlm(
            "incomplete segmented record \{oid}: missing final continuation segment with mandatory WARC-Segment-Total-Length",
          )
        }
        match lhdr.segment_total_length() {
          Some(exp_tot) =>
            if exp_tot != tot {
              return tlm(
                "WARC-Segment-Total-Length \{exp_tot.to_string()} != reassembled \{tot.to_string()}",
              )
            }
          None =>
            return tlm(
              "invalid WARC-Segment-Total-Length header on continuation segment",
            )
        }
        let buf = @buffer.Buffer(capacity=tot.to_int())
        buf.write_bytesview(rec.payload[:])
        for i in 0..<segs.length() {
          buf.write_bytesview(segs[i].1.payload[:])
        }
        let full = buf.to_bytes()
        let mut rhdr = rec.header
          .without_field("WARC-Segment-Number")
          .without_field("WARC-Segment-Origin-ID")
          .without_field("WARC-Segment-Total-Length")
          .with_field("Content-Length", full.length().to_string())
          .with_field(
            "WARC-Block-Digest",
            @digest.format_warc_digest_sha256(full),
          )
        match lhdr.truncated() {
          Some(reason) if !reason.trim().is_empty() =>
            rhdr = rhdr.with_field("WARC-Truncated", reason)
          _ => ()
        }
        match verify_reasm_pd(rhdr, full, by_id, head_ids, conn_ids, body_ids) {
          Ok(_) => ()
          Err(e) => return Err(e)
        }
        for i in 0..<segs.length() {
          match segs[i].1.header.payload_digest() {
            Some(pd) =>
              match
                verify_one_pd(
                  rhdr, full, pd, by_id, head_ids, conn_ids, body_ids,
                ) {
                Ok(_) => ()
                Err(e) => return Err(e)
              }
            None => ()
          }
        }
        out.push({
          header: rhdr,
          payload: full,
          offset: rec.offset,
          record_length: 0L,
          logical_offset: rec.logical_offset,
          logical_length: 0L,
        })
      }
      Some(_) =>
        return ooo("non-continuation record must have WARC-Segment-Number: 1")
    }
  }
  Ok(out)
}
