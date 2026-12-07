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
/// Resolves each `revisit` record in `records` back to its original capture record,
/// preferring `WARC-Refers-To` ID lookup (to payload-bearing capture records) and falling
/// back to canonical `(WARC-Refers-To-Target-URI | WARC-Target-URI, WARC-Payload-Digest)`
/// with exact-URI priority followed by RFC 3986 URI equivalence normalization.
pub fn resolve_revisits(
  records : Array[@codec.WarcRecord],
) -> Array[ResolvedRevisit] {
  let id_to_index : Map[String, Int32] = Map([])
  let uri_digest_to_index : Map[String, Int32] = Map([])
  let norm_uri_digest_to_index : Map[String, Int32] = Map([])
  for idx in 0..<records.length() {
    let hdr = records[idx].header
    let is_original_payload = match hdr.warc_type() {
      Some(@header.Response)
      | Some(@header.Resource)
      | Some(@header.Conversion) => true
      _ => false
    }
    if is_original_payload {
      match hdr.record_id() {
        Some(rid) => if !id_to_index.contains(rid) { id_to_index[rid] = idx }
        None => ()
      }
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
        let by_id = match hdr.refers_to() {
          Some(ref_id) =>
            match id_to_index.get(ref_id) {
              Some(t_idx) =>
                if t_idx != idx {
                  Some((t_idx, records[t_idx].header.record_id()))
                } else {
                  None
                }
              None => None
            }
          None => None
        }
        match by_id {
          Some((t_idx, t_rid)) =>
            out.push({
              revisit_index: idx,
              revisit_id: rev_id,
              target_uri: uri,
              revisit_date: date,
              match_kind: ByRecordId,
              target_index: Some(t_idx),
              target_record_id: t_rid,
            })
          None => {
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
