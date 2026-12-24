///|
#derive(Eq, Debug)
pub(all) enum RevisitMatchKind {
  ByRecordId
  ByUriAndDigest
  Unresolved
}

///|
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
fn cdk(raw : String) -> String? {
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
fn ipb(wt : @header.WarcType?) -> Bool {
  wt is Some(@header.Response | @header.Resource | @header.Conversion)
}

///|
fn vdp(rev_pd : String, t : @codec.WarcRecord) -> Bool? {
  let thdr = t.header
  if thdr.segment_number() is Some(_) || ith(thdr) {
    return None
  }
  let entity : Bytes? = match thdr.warc_type() {
    Some(@header.Response) if ihm(thdr, default_when_absent=true) =>
      match @http_payload.parse_http_response(t.payload) {
        Ok(resp) => @http_payload.extract_entity_body(resp).to_option()
        Err(_) => None
      }
    Some(@header.Response | @header.Resource | @header.Conversion) =>
      Some(t.payload)
    _ => None
  }
  entity.bind(fn(e) { @digest.verify_warc_digest(rev_pd, e).to_option() })
}

///|
fn crd(rev_pd : String, target_pd : String, t : @codec.WarcRecord) -> Bool? {
  match
    (@digest.parse_warc_digest(rev_pd), @digest.parse_warc_digest(target_pd)) {
    (Ok(@digest.Md5(a)), Ok(@digest.Md5(b))) => Some(a == b)
    (Ok(@digest.Sha1(a)), Ok(@digest.Sha1(b))) => Some(a == b)
    (Ok(@digest.Sha256(a)), Ok(@digest.Sha256(b))) => Some(a == b)
    (Ok(@digest.Sha384(a)), Ok(@digest.Sha384(b))) => Some(a == b)
    (Ok(@digest.Sha512(a)), Ok(@digest.Sha512(b))) => Some(a == b)
    (Ok(@digest.Other(a1, v1)), Ok(@digest.Other(a2, v2))) =>
      Some(a1 != a2 || v1 == v2)
    (Ok(_), Ok(_)) => Some(vdp(rev_pd, t).unwrap_or(true))
    _ => None
  }
}

///|
fn vrh(rev_pd : String, t : @codec.WarcRecord) -> Bool? {
  if @digest.parse_warc_digest(rev_pd) is Err(_) {
    return None
  }
  Some(vdp(rev_pd, t).unwrap_or(true))
}

///|
fn rdo(h : @header.WarcHeader, t : @codec.WarcRecord, am : Bool) -> Bool {
  let a = h.payload_digest()
  let b = t.header.payload_digest()
  if a is Some(rpd) && b is Some(tpd) {
    crd(rpd, tpd, t) == Some(true)
  } else if a is Some(rpd) && b is None {
    if am {
      vrh(rpd, t) == Some(true)
    } else {
      true
    }
  } else {
    true
  }
}

///|
priv enum BIR {
  Rid(Int32, String?)
  Inv
  No
}

///|
fn rri(
  rs : Array[@codec.WarcRecord],
  idm : Map[String, Int32],
  idx : Int32,
  h : @header.WarcHeader,
  rv : String,
) -> BIR {
  let rf = h.refers_to().filter(fn(r) { !r.is_empty() }).unwrap_or("")
  if rf.is_empty() {
    return No
  }
  if !rv.is_empty() && rf == rv {
    return Inv
  }
  if !idm.contains(rf) {
    return No
  }
  let v : Map[Int32, Bool] = Map([])
  v[idx] = true
  let mut cr = rf
  while idm.get(cr) is Some(ti) {
    if v.contains(ti) {
      return Inv
    }
    v[ti] = true
    let t = rs[ti]
    let tw = t.header.warc_type()
    if ipb(tw) {
      return if rdo(h, t, true) { Rid(ti, t.header.record_id()) } else { Inv }
    } else if tw == Some(@header.Revisit) {
      if !rdo(h, t, false) {
        return Inv
      }
      if t.header.refers_to() is Some(nr) && !nr.is_empty() {
        if t.header.record_id() == Some(nr) {
          return Inv
        } else {
          cr = nr
        }
      } else {
        return No
      }
    } else if tw == Some(@header.Request) && hrh(h) {
      return No
    } else {
      return Inv
    }
  }
  No
}

///|
fn wt(
  b : ResolvedRevisit,
  k : RevisitMatchKind,
  ti : Int32?,
  tr : String?,
) -> ResolvedRevisit {
  { ..b, match_kind: k, target_index: ti, target_record_id: tr, }
}

///|
pub fn resolve_revisits(
  records : Array[@codec.WarcRecord],
) -> Array[ResolvedRevisit] {
  let idm : Map[String, Int32] = Map([])
  let udm : Map[String, Int32] = Map([])
  let ndm : Map[String, Int32] = Map([])
  for i in 0..<records.length() {
    let h = records[i].header
    if h.record_id() is Some(r) && !idm.contains(r) {
      idm[r] = i
    }
    if ipb(h.warc_type()) &&
      h.target_uri() is Some(u) &&
      !u.is_empty() &&
      h.payload_digest() is Some(d) &&
      cdk(d) is Some(cd) {
      let k = u + "\u0000" + cd
      if !udm.contains(k) {
        udm[k] = i
      }
      let nk = @surt.canonical_uri(u) + "\u0000" + cd
      if !ndm.contains(nk) {
        ndm[nk] = i
      }
    }
  }
  let o : Array[ResolvedRevisit] = []
  for i in 0..<records.length() {
    let h = records[i].header
    if h.warc_type() == Some(@header.Revisit) {
      let r = h.record_id().unwrap_or("")
      let u = h.target_uri().unwrap_or("")
      let dt = h.warc_date().unwrap_or("")
      let b : ResolvedRevisit = {
        revisit_index: i,
        revisit_id: r,
        target_uri: u,
        revisit_date: dt,
        match_kind: Unresolved,
        target_index: None,
        target_record_id: None,
      }
      match rri(records, idm, i, h, r) {
        Rid(ti, tr) => o.push(wt(b, ByRecordId, Some(ti), tr))
        Inv => o.push(b)
        No => {
          let mt : Int32? = if h.payload_digest() is Some(pd) &&
            cdk(pd) is Some(cd) {
            let cs = [
              h.refers_to_target_uri().filter(fn(ru) { !ru.is_empty() }),
              Some(u).filter(fn(u) { !u.is_empty() }),
            ]
            cs
            .iter()
            .filter_map(fn(o) { o })
            .filter_map(fn(u) {
              match udm.get(u + "\u0000" + cd) {
                Some(j) => Some(j)
                None => ndm.get(@surt.canonical_uri(u) + "\u0000" + cd)
              }
            })
            .next()
          } else {
            None
          }
          if mt is Some(ti) {
            o.push(
              wt(b, ByUriAndDigest, Some(ti), records[ti].header.record_id()),
            )
          } else {
            o.push(b)
          }
        }
      }
    }
  }
  o
}
