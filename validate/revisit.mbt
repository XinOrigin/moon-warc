///|
/// Strategy used to link a `revisit` record back to its original captured payload.
#derive(Eq, Debug)
pub(all) enum RevisitMatchKind {
  ByRecordId
  ByUriAndDigest
  Unresolved
}

///|
/// Resolution result for a single `revisit` record.
#derive(Eq, Debug)
pub(all) struct ResolvedRevisit {
  revisit_index : Int32
  revisit_id : String
  target_uri : String
  revisit_date : String
  match_kind : RevisitMatchKind
  target_index : Int32?
  target_record_id : String?
}

///|
fn canonical_digest_key(raw : String) -> String? {
  match @digest.parse_warc_digest(raw) {
    Ok(@digest.Md5(b)) => Some("md5:" + @digest.hex_encode(b))
    Ok(@digest.Sha1(b)) => Some("sha1:" + @digest.hex_encode(b))
    Ok(@digest.Sha256(b)) => Some("sha256:" + @digest.hex_encode(b))
    Ok(@digest.Sha384(b)) => Some("sha384:" + @digest.hex_encode(b))
    Ok(@digest.Sha512(b)) => Some("sha512:" + @digest.hex_encode(b))
    Ok(@digest.Other(algo, val)) => Some("other:" + algo + ":" + val)
    Err(_) => None
  }
}

///|
fn is_payload_bearing_type(wt : @header.WarcType?) -> Bool {
  match wt {
    Some(@header.Response)
    | Some(@header.Resource)
    | Some(@header.Conversion) => true
    _ => false
  }
}

///|
fn verify_digest_against_target_payload(
  rev_pd : String,
  target_rec : @codec.WarcRecord,
) -> Bool? {
  let thdr = target_rec.header
  if thdr.segment_number() is Some(_) || is_truncated_header(thdr) {
    return None
  }
  let entity_opt : Bytes? = match thdr.warc_type() {
    Some(@header.Response) if is_http_media_type(thdr, default_when_absent=true) =>
      match @http_payload.parse_http_response(target_rec.payload) {
        Ok(resp) =>
          match @http_payload.extract_entity_body(resp) {
            Ok(e) => Some(e)
            Err(_) => None
          }
        Err(_) => None
      }
    Some(@header.Response)
    | Some(@header.Resource)
    | Some(@header.Conversion) => Some(target_rec.payload)
    _ => None
  }
  match entity_opt {
    Some(entity) =>
      match @digest.verify_warc_digest(rev_pd, entity) {
        Ok(matched) => Some(matched)
        Err(_) => None
      }
    None => None
  }
}

///|
/// Compares a `revisit` record's `WARC-Payload-Digest` with its target record's
/// `WARC-Payload-Digest`. Returns `Some(true)` when compatible, `Some(false)` on
/// a proven conflict, and `None` when either digest value fails syntax parsing.
fn compare_revisit_digests(
  rev_pd : String,
  target_pd : String,
  target_rec : @codec.WarcRecord,
) -> Bool? {
  match
    (@digest.parse_warc_digest(rev_pd), @digest.parse_warc_digest(target_pd)) {
    (Ok(@digest.Md5(a)), Ok(@digest.Md5(b))) => Some(a == b)
    (Ok(@digest.Sha1(a)), Ok(@digest.Sha1(b))) => Some(a == b)
    (Ok(@digest.Sha256(a)), Ok(@digest.Sha256(b))) => Some(a == b)
    (Ok(@digest.Sha384(a)), Ok(@digest.Sha384(b))) => Some(a == b)
    (Ok(@digest.Sha512(a)), Ok(@digest.Sha512(b))) => Some(a == b)
    (Ok(@digest.Other(a1, v1)), Ok(@digest.Other(a2, v2))) =>
      if a1 == a2 {
        Some(v1 == v2)
      } else {
        Some(true)
      }
    (Ok(_), Ok(_)) =>
      match verify_digest_against_target_payload(rev_pd, target_rec) {
        Some(matched) => Some(matched)
        None => Some(true)
      }
    _ => None
  }
}

///|
/// Verifies a `revisit` record's `WARC-Payload-Digest` directly against a
/// payload-bearing target record when the target omits optional `WARC-Payload-Digest`.
/// Returns `None` on malformed revisit digest syntax, `Some(false)` on a proven
/// payload conflict, and `Some(true)` when verified or inconclusive (unsupported
/// algorithm, truncated/segmented target, or unparseable HTTP target).
fn verify_revisit_digest_without_target_header(
  rev_pd : String,
  target_rec : @codec.WarcRecord,
) -> Bool? {
  match @digest.parse_warc_digest(rev_pd) {
    Err(_) => None
    Ok(_) =>
      match verify_digest_against_target_payload(rev_pd, target_rec) {
        Some(matched) => Some(matched)
        None => Some(true)
      }
  }
}

///|
priv enum ByIdResolution {
  ResolvedId(Int32, String?)
  InvalidExplicitTarget
  NoIdMatch
}

///|
fn resolve_revisit_by_id(
  records : Array[@codec.WarcRecord],
  all_id_to_index : Map[String, Int32],
  idx : Int32,
  hdr : @header.WarcHeader,
  rev_id : String,
) -> ByIdResolution {
  let ref_id = match hdr.refers_to() {
    Some(r) if !r.is_empty() => r
    _ => return NoIdMatch
  }
  if !rev_id.is_empty() && ref_id == rev_id {
    return InvalidExplicitTarget
  }
  if !all_id_to_index.contains(ref_id) {
    return NoIdMatch
  }
  let visited : Map[Int32, Bool] = Map([])
  visited[idx] = true
  let mut result : ByIdResolution = NoIdMatch
  let mut cur_ref = ref_id
  while true {
    match all_id_to_index.get(cur_ref) {
      None => break
      Some(t_idx) => {
        if visited.contains(t_idx) {
          result = InvalidExplicitTarget
          break
        }
        visited[t_idx] = true
        let target_rec = records[t_idx]
        let target_wt = target_rec.header.warc_type()
        if is_payload_bearing_type(target_wt) {
          match (hdr.payload_digest(), target_rec.header.payload_digest()) {
            (Some(rev_pd), Some(target_pd)) =>
              if compare_revisit_digests(rev_pd, target_pd, target_rec) !=
                Some(true) {
                result = InvalidExplicitTarget
                break
              }
            (Some(rev_pd), None) =>
              if verify_revisit_digest_without_target_header(rev_pd, target_rec) !=
                Some(true) {
                result = InvalidExplicitTarget
                break
              }
            _ => ()
          }
          result = ResolvedId(t_idx, target_rec.header.record_id())
          break
        } else if target_wt == Some(@header.Revisit) {
          match (hdr.payload_digest(), target_rec.header.payload_digest()) {
            (Some(rev_pd), Some(target_pd)) =>
              if compare_revisit_digests(rev_pd, target_pd, target_rec) !=
                Some(true) {
                result = InvalidExplicitTarget
                break
              }
            _ => ()
          }
          match target_rec.header.refers_to() {
            Some(next_ref) if !next_ref.is_empty() =>
              if target_rec.header.record_id() == Some(next_ref) {
                result = InvalidExplicitTarget
                break
              } else {
                cur_ref = next_ref
              }
            _ => break
          }
        } else if target_wt == Some(@header.Request) &&
          has_revisit_original_capture_hint(hdr) {
          result = NoIdMatch
          break
        } else {
          result = InvalidExplicitTarget
          break
        }
      }
    }
  }
  result
}

///|
/// Resolves each `revisit` record in `records` back to its original capture record,
/// preferring `WARC-Refers-To` ID lookup (to payload-bearing capture records with
/// non-circular references and compatible payload digests) and falling back to
/// canonical `(WARC-Refers-To-Target-URI | WARC-Target-URI, WARC-Payload-Digest)`
/// with exact-URI priority followed by RFC 3986 URI equivalence normalization.
pub fn resolve_revisits(
  records : Array[@codec.WarcRecord],
) -> Array[ResolvedRevisit] {
  let all_id_to_index : Map[String, Int32] = Map([])
  let uri_digest_to_index : Map[String, Int32] = Map([])
  let norm_uri_digest_to_index : Map[String, Int32] = Map([])
  for idx in 0..<records.length() {
    let hdr = records[idx].header
    match hdr.record_id() {
      Some(rid) =>
        if !all_id_to_index.contains(rid) {
          all_id_to_index[rid] = idx
        }
      None => ()
    }
    if is_payload_bearing_type(hdr.warc_type()) {
      match (hdr.target_uri(), hdr.payload_digest()) {
        (Some(u), Some(d)) if !u.is_empty() =>
          match canonical_digest_key(d) {
            Some(canon_d) => {
              let key = u + "\u0000" + canon_d
              if !uri_digest_to_index.contains(key) {
                uri_digest_to_index[key] = idx
              }
              let norm_key = @surt.canonical_uri(u) + "\u0000" + canon_d
              if !norm_uri_digest_to_index.contains(norm_key) {
                norm_uri_digest_to_index[norm_key] = idx
              }
            }
            None => ()
          }
        _ => ()
      }
    }
  }
  let out : Array[ResolvedRevisit] = []
  for idx in 0..<records.length() {
    let hdr = records[idx].header
    match hdr.warc_type() {
      Some(@header.Revisit) => {
        let rev_id = hdr.record_id().unwrap_or("")
        let uri = hdr.target_uri().unwrap_or("")
        let date = hdr.warc_date().unwrap_or("")
        match
          resolve_revisit_by_id(records, all_id_to_index, idx, hdr, rev_id) {
          ResolvedId(t_idx, t_rid) =>
            out.push({
              revisit_index: idx,
              revisit_id: rev_id,
              target_uri: uri,
              revisit_date: date,
              match_kind: ByRecordId,
              target_index: Some(t_idx),
              target_record_id: t_rid,
            })
          InvalidExplicitTarget =>
            out.push({
              revisit_index: idx,
              revisit_id: rev_id,
              target_uri: uri,
              revisit_date: date,
              match_kind: Unresolved,
              target_index: None,
              target_record_id: None,
            })
          NoIdMatch => {
            let matched : Int32? = match hdr.payload_digest() {
              Some(pd) =>
                match canonical_digest_key(pd) {
                  Some(canon_d) => {
                    let ref_uri_opt = match hdr.refers_to_target_uri() {
                      Some(ru) if !ru.is_empty() => Some(ru)
                      _ => None
                    }
                    let by_exact_ref = match ref_uri_opt {
                      Some(ru) =>
                        uri_digest_to_index.get(ru + "\u0000" + canon_d)
                      None => None
                    }
                    match by_exact_ref {
                      Some(t_idx) => Some(t_idx)
                      None => {
                        let by_norm_ref = match ref_uri_opt {
                          Some(ru) =>
                            norm_uri_digest_to_index.get(
                              @surt.canonical_uri(ru) + "\u0000" + canon_d,
                            )
                          None => None
                        }
                        match by_norm_ref {
                          Some(t_idx) => Some(t_idx)
                          None => {
                            let by_exact_uri = if !uri.is_empty() {
                              uri_digest_to_index.get(uri + "\u0000" + canon_d)
                            } else {
                              None
                            }
                            match by_exact_uri {
                              Some(t_idx) => Some(t_idx)
                              None =>
                                if !uri.is_empty() {
                                  norm_uri_digest_to_index.get(
                                    @surt.canonical_uri(uri) +
                                    "\u0000" +
                                    canon_d,
                                  )
                                } else {
                                  None
                                }
                            }
                          }
                        }
                      }
                    }
                  }
                  None => None
                }
              None => None
            }
            match matched {
              Some(t_idx) =>
                out.push({
                  revisit_index: idx,
                  revisit_id: rev_id,
                  target_uri: uri,
                  revisit_date: date,
                  match_kind: ByUriAndDigest,
                  target_index: Some(t_idx),
                  target_record_id: records[t_idx].header.record_id(),
                })
              None =>
                out.push({
                  revisit_index: idx,
                  revisit_id: rev_id,
                  target_uri: uri,
                  revisit_date: date,
                  match_kind: Unresolved,
                  target_index: None,
                  target_record_id: None,
                })
            }
          }
        }
      }
      _ => ()
    }
  }
  out
}
