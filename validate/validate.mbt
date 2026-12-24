///|
#derive(Eq, Debug)
pub(all) enum Severity {
  Error
  Warning
}

///|
#derive(Eq, Debug)
pub(all) struct Diagnostic {
  severity : Severity
  code : String
  record_index : Int32
  offset : Int64
  message : String
}

///|
#derive(Eq, Debug)
pub(all) struct ValidationReport {
  record_count : Int32
  error_count : Int32
  warning_count : Int32
  diagnostics : Array[Diagnostic]
}

///|
pub fn ValidationReport::is_valid(self : ValidationReport) -> Bool {
  self.error_count == 0
}

///|
priv struct Ctx {
  diags : Array[Diagnostic]
  idx : Int32
  off : Int64
}

///|
fn Ctx::a(self : Ctx, sev : Severity, code : String, msg : String) -> Unit {
  self.diags.push({
    severity: sev,
    code,
    record_index: self.idx,
    offset: self.off,
    message: msg,
  })
}

///|
fn Ctx::e(self : Ctx, code : String, msg : String) -> Unit {
  self.a(Error, code, msg)
}

///|
fn Ctx::w(self : Ctx, code : String, msg : String) -> Unit {
  self.a(Warning, code, msg)
}

///|
priv struct Refs {
  by_id : Map[String, @codec.WarcRecord]
  head : Map[String, Bool]
  connect : Map[String, Bool]
  body : Map[String, Bool]
}

///|
fn ivt(s : String) -> Bool {
  if s.is_empty() {
    return false
  }
  let punct = [33, 35, 36, 37, 38, 39, 42, 43, 45, 46, 94, 95, 96, 124, 126]
  for i in 0..<s.length() {
    let c = s[i].to_int()
    if !((c >= 48 && c <= 57) ||
      (c >= 65 && c <= 90) ||
      (c >= 97 && c <= 122) ||
      punct.contains(c)) {
      return false
    }
  }
  true
}

///|
fn iuw(s : String) -> Bool {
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
fn ihm(h : @header.WarcHeader, default_when_absent~ : Bool) -> Bool {
  match h.content_type() {
    None => default_when_absent
    Some(ct) => {
      let media = match ct.split_once(";") {
        Some((m, _)) => m.to_owned()
        None => ct
      }
      media.trim().to_owned().to_lower() == "application/http"
    }
  }
}

///|
fn ith(h : @header.WarcHeader) -> Bool {
  h.truncated().map(fn(r) { !r.trim().is_empty() }).unwrap_or(false)
}

///|
fn hrh(h : @header.WarcHeader) -> Bool {
  (h.refers_to_target_uri() is Some(u) && !u.trim().is_empty()) ||
  (h.refers_to_date() is Some(d) && !d.trim().is_empty())
}

///|
fn cds(c : Ctx, h : @header.WarcHeader) -> Unit {
  let singletons = [
    "WARC-Type", "WARC-Record-ID", "WARC-Date", "Content-Length", "Content-Type",
    "WARC-Target-URI", "WARC-Block-Digest", "WARC-Payload-Digest", "WARC-IP-Address",
    "WARC-Refers-To", "WARC-Refers-To-Target-URI", "WARC-Refers-To-Date", "WARC-Profile",
    "WARC-Truncated", "WARC-Warcinfo-ID", "WARC-Filename", "WARC-Identified-Payload-Type",
    "WARC-Segment-Origin-ID", "WARC-Segment-Number", "WARC-Segment-Total-Length",
  ]
  for name in singletons {
    if h.get_all(name).length() > 1 {
      c.e("DUPLICATE_HEADER", "duplicate non-repeatable WARC header: \{name}")
    }
  }
}

///|
fn rdv(
  c : Ctx,
  kind : String,
  raw : String,
  res : Result[Bool, @digest.DigestError],
) -> Unit {
  let name = "WARC-" + kind + "-Digest"
  let up = kind.to_upper()
  match res {
    Ok(true) => ()
    Ok(false) => c.e(up + "_DIGEST_MISMATCH", "\{name} verification failed")
    Err(@digest.InvalidAlgorithm(msg)) => {
      let m = "\{name} uses unsupported algorithm (\{msg}); syntax valid"
      c.w("UNSUPPORTED_DIGEST_ALGORITHM", m)
    }
    Err(_) => c.e("INVALID_" + up + "_DIGEST", "invalid \{name} header: \{raw}")
  }
}

///|
fn ccr(h : @header.WarcHeader, refs : Refs) -> (Bool, Bool, Bool) {
  let mut is_head = h.record_id() is Some(rid) && refs.head.contains(rid)
  let mut is_connect = h.record_id() is Some(rid) && refs.connect.contains(rid)
  let mut has_body = h.record_id() is Some(rid) && refs.body.contains(rid)
  for cid in h.concurrent_to() {
    if refs.by_id.get(cid) is Some(req_rec) &&
      req_rec.header.warc_type() == Some(@header.Request) {
      match @http_payload.parse_http_request(req_rec.payload) {
        Ok(req) => {
          let m = req.method_name.to_upper()
          if m == "HEAD" {
            is_head = true
          } else if m == "CONNECT" {
            is_connect = true
          } else {
            has_body = true
          }
        }
        Err(_) => has_body = true
      }
    }
  }
  (is_head, is_connect, has_body)
}

///|
fn rrd(
  c : Ctx,
  mode : ValidationMode,
  code : String,
  pd : String,
  detail : String,
) -> Unit {
  let base = "WARC-Payload-Digest \{pd} matches the " + detail
  match mode {
    Strict => {
      let m = base +
        "; strict mode rejects this producer quirk (use compat mode to downgrade to a warning)"
      c.e(code, m)
    }
    Compat => {
      let m = base + "; compat mode downgrades this producer quirk to a warning"
      c.w(code, m)
    }
  }
}

///|
fn rpv(
  c : Ctx,
  mode : ValidationMode,
  pd : String,
  entity_res : Result[Bool, @digest.DigestError],
  is_chunked : Bool,
  raw_body : Bytes,
) -> Unit {
  match entity_res {
    Ok(false) if @digest.verify_warc_digest(pd, raw_body) is Ok(true) =>
      if is_chunked {
        rrd(
          c, mode, "PAYLOAD_DIGEST_MATCHES_RAW_CHUNKED", pd, "raw chunked HTTP body instead of the dechunked entity (known producer bug: warcio#74 / Heritrix3#769); ISO 28500 requires the digest of the decoded entity",
        )
      } else {
        rrd(
          c, mode, "PAYLOAD_DIGEST_MATCHES_RAW_BODY", pd, "raw HTTP body instead of the Content-Length-delimited entity (known producer quirk: stale HTTP Content-Length, e.g. ArchiveWeb.page/warcio.js); ISO 28500 requires the digest of the entity body",
        )
      }
    _ => rdv(c, "Payload", pd, entity_res)
  }
}

///|
fn prv(raw : Bytes) -> @http_payload.HttpRequest? {
  let nl = match raw.find(b"\n") {
    Some(i) => i
    None => return None
  }
  let line_end = if nl > 0 && raw[nl - 1] == b'\r' { nl - 1 } else { nl }
  let (method_name, rest) = match
    @utf8.decode_lossy(raw[0:line_end]).split_once(" ") {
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
  match @http_payload.parse_http_request(out.to_bytes()[:]) {
    Ok(req) => Some(req)
    Err(_) => None
  }
}

///|
fn vpd(
  c : Ctx,
  h : @header.WarcHeader,
  wt : @header.WarcType?,
  pb : Bytes,
  pd : String,
  rf : Refs,
  md : ValidationMode,
) -> Unit {
  if wt is Some(@header.Response) && ihm(h, default_when_absent=true) {
    if @http_payload.parse_http_response(pb) is Ok(r) {
      let (ih, ic, hb) = ccr(h, rf)
      let sc = r.status_code
      let bl = sc == 204 || sc == 304 || (sc >= 100 && sc < 200)
      let eb = bl || ih || (ic && sc >= 200 && sc <= 299)
      let ec = r.body.is_empty() && r.is_chunked()
      let er = if ec && eb {
        Ok(b"")
      } else {
        @http_payload.extract_entity_body(r)
      }
      match er {
        Err(@http_payload.InvalidHeaderLine(_)) if !r.is_chunked() => {
          let m = "invalid HTTP Content-Length header for WARC-Payload-Digest verification"
          c.e("INVALID_HTTP_PAYLOAD", m)
        }
        Err(_) =>
          if ec && !eb && !hb && @digest.verify_warc_digest(pd, b"") is Ok(true) {
            let m = "empty chunked HTTP body without terminator; treating as bodiless HEAD/CONNECT response because WARC-Payload-Digest matches empty body"
            c.w("INVALID_HTTP_CHUNKED_BODY", m)
          } else {
            let m = "failed to decode chunked HTTP body for WARC-Payload-Digest verification"
            c.e("INVALID_HTTP_CHUNKED_BODY", m)
          }
        Ok(en) => {
          let vr = @digest.verify_warc_digest(pd, en)
          rpv(c, md, pd, vr, r.is_chunked(), r.body)
        }
      }
    } else {
      let m = "failed to parse HTTP response for WARC-Payload-Digest verification"
      c.e("INVALID_HTTP_PAYLOAD", m)
    }
  } else if wt is Some(@header.Request) && ihm(h, default_when_absent=true) {
    let pr = match @http_payload.parse_http_request(pb) {
      Ok(q) => Ok(q)
      Err(e) =>
        if md == Compat && prv(pb) is Some(q) {
          let m = "HTTP request line lacks HTTP-version (known producer quirk: ArchiveWeb.page/warcio.js); compat mode accepts the request for WARC-Payload-Digest verification with a warning"
          c.w("HTTP_REQUEST_LINE_WITHOUT_VERSION", m)
          Ok(q)
        } else {
          Err(e)
        }
    }
    if pr is Ok(q) {
      match @http_payload.extract_request_entity_body(q) {
        Err(@http_payload.InvalidHeaderLine(_)) if !q.is_chunked() => {
          let m = "invalid HTTP request Content-Length header for WARC-Payload-Digest verification"
          c.e("INVALID_HTTP_PAYLOAD", m)
        }
        Err(_) => {
          let m = "failed to decode chunked HTTP request body for WARC-Payload-Digest verification"
          c.e("INVALID_HTTP_CHUNKED_BODY", m)
        }
        Ok(en) => {
          let vr = @digest.verify_warc_digest(pd, en)
          rpv(c, md, pd, vr, q.is_chunked(), q.body)
        }
      }
    } else {
      let m = "failed to parse HTTP request for WARC-Payload-Digest verification"
      c.e("INVALID_HTTP_PAYLOAD", m)
    }
  } else {
    rdv(c, "Payload", pd, @digest.verify_warc_digest(pd, pb))
  }
}

///|
fn cru(
  c : Ctx,
  h : @header.WarcHeader,
  rs : Array[@codec.WarcRecord],
  pu : Map[String, Array[Int32]],
  pn : Map[String, Array[Int32]],
) -> Unit {
  let rp = match h.payload_digest() {
    Some(pd) => pd
    None => return
  }
  match @digest.parse_warc_digest(rp) {
    Ok(@digest.Other(_, _)) | Err(_) => return
    Ok(_) => ()
  }
  let cus : Array[String] = []
  if h.refers_to_target_uri() is Some(u) && !u.trim().is_empty() {
    cus.push(u.trim().to_owned())
  }
  if h.target_uri() is Some(u) && !u.trim().is_empty() {
    let t = u.trim().to_owned()
    if !cus.contains(t) {
      cus.push(t)
    }
  }
  if cus.is_empty() {
    let m = "revisit WARC-Payload-Digest could not be verified: no target URI"
    c.w("UNRESOLVED_REVISIT", m)
    return
  }
  let cis : Array[Int32] = []
  let sc : Map[Int32, Bool] = Map([])
  for cu in cus {
    for m in [pu.get(cu), pn.get(@surt.canonical_uri(cu))] {
      if m is Some(arr) {
        for j in arr {
          if j != c.idx && !sc.contains(j) {
            sc[j] = true
            cis.push(j)
          }
        }
      }
    }
  }
  let mut mt = false
  let mut saw = false
  let mut cf = false
  let mut cid = ""
  let mut cdm = false
  let rd = h.refers_to_date()
  for j in cis {
    let q = rs[j]
    let ch = q.header
    saw = true
    let cs = ch.segment_number() is Some(_) || ith(ch)
    let cmp = match ch.payload_digest() {
      Some(cpd) => crd(rp, cpd, q)
      None => vrh(rp, q)
    }
    if cmp == Some(true) {
      mt = true
      break
    } else if cmp == Some(false) && !cs && !cf {
      cf = true
      cid = ch.record_id().unwrap_or("")
      cdm = rd is Some(d) && ch.warc_date() is Some(cd) && d == cd
    }
  }
  if !mt {
    if cf && cdm {
      let m = "revisit WARC-Payload-Digest conflicts with same-URI record \{cid} at WARC-Refers-To-Date"
      c.e("PAYLOAD_DIGEST_MISMATCH", m)
    } else if cf {
      let m = "revisit WARC-Payload-Digest does not match same-URI record \{cid} in archive"
      c.w("UNRESOLVED_REVISIT", m)
    } else if saw {
      let m = "revisit WARC-Payload-Digest could not be verified against same-URI records in archive"
      c.w("UNRESOLVED_REVISIT", m)
    } else {
      let m = "revisit WARC-Payload-Digest could not be resolved to a payload-bearing record in archive"
      c.w("UNRESOLVED_REVISIT", m)
    }
  }
}

///|
fn iquirk(rs : Array[@codec.WarcRecord], indices : Array[Int32]) -> Int32 {
  if indices.length() < 2 {
    return 0
  }
  let first = rs[indices[0]]
  let mut wget = true
  let mut ident = true
  for i in indices {
    if i < 0 || i >= rs.length() {
      return 0
    }
    let r = rs[i]
    let h = r.header
    if !(h.warc_type() is Some(@header.Resource) ||
      h.warc_type() is Some(@header.Metadata)) ||
      !(h.target_uri() is Some(u) &&
      u.has_prefix("metadata://gnu.org/software/wget/warc/")) {
      wget = false
    }
    if h.warc_type() != Some(@header.WarcInfo) ||
      h != first.header ||
      r.payload != first.payload {
      ident = false
    }
  }
  if wget {
    1
  } else if ident {
    2
  } else {
    0
  }
}

///|
fn rdc(
  h : @header.WarcHeader,
  t : @codec.WarcRecord,
  allow_missing : Bool,
) -> Bool {
  match (h.payload_digest(), t.header.payload_digest()) {
    (Some(rev_pd), Some(target_pd)) => crd(rev_pd, target_pd, t) == Some(false)
    (Some(rev_pd), None) => allow_missing && vrh(rev_pd, t) == Some(false)
    _ => false
  }
}

///|
fn ikd(pd : String) -> Bool {
  match @digest.parse_warc_digest(pd) {
    Ok(@digest.Md5(_))
    | Ok(@digest.Sha1(_))
    | Ok(@digest.Sha256(_))
    | Ok(@digest.Sha384(_))
    | Ok(@digest.Sha512(_)) => true
    _ => false
  }
}

///|
pub fn validate_archive(records : Array[@codec.WarcRecord]) -> ValidationReport {
  vam(records, Strict)
}

///|
pub fn validate_archive_with_options(
  records : Array[@codec.WarcRecord],
  options : ValidationOptions,
) -> ValidationReport {
  vam(records, options.mode)
}

///|
pub fn validate_archive_compat(
  records : Array[@codec.WarcRecord],
) -> ValidationReport {
  vam(records, Compat)
}

///|
fn vam(rs : Array[@codec.WarcRecord], md : ValidationMode) -> ValidationReport {
  let ds : Array[Diagnostic] = []
  let idi : Map[String, Array[Int32]] = Map([])
  let rbi : Map[String, @codec.WarcRecord] = Map([])
  let oii : Map[String, Int32] = Map([])
  let hri : Map[String, Bool] = Map([])
  let cri : Map[String, Bool] = Map([])
  let bri : Map[String, Bool] = Map([])
  let pbu : Map[String, Array[Int32]] = Map([])
  let pbn : Map[String, Array[Int32]] = Map([])
  let cbo : Map[String, Array[(Int32, Int32, @codec.WarcRecord)]] = Map([])
  let ooo : Array[String] = []
  let stl = "WARC-Segment-Total-Length is only permitted on the final continuation segment"
  let trc = "WARC-Truncated is only permitted on the final continuation segment"
  let mwp = "MISSING_WARC_PROFILE"
  let irt = "INVALID_REFERS_TO"
  let x = "INVALID_SEGMENT_NUMBER"
  for ix in 0..<rs.length() {
    let r = rs[ix]
    if r.header.record_id() is Some(id) {
      match idi.get(id) {
        Some(a) => a.push(ix)
        None => idi[id] = [ix]
      }
      if !rbi.contains(id) {
        rbi[id] = r
        oii[id] = ix
      }
    }
    if ipb(r.header.warc_type()) &&
      r.header.target_uri() is Some(u) &&
      !u.is_empty() {
      match pbu.get(u) {
        Some(a) => a.push(ix)
        None => pbu[u] = [ix]
      }
      let nu = @surt.canonical_uri(u)
      match pbn.get(nu) {
        Some(a) => a.push(ix)
        None => pbn[nu] = [ix]
      }
    }
    if r.header.warc_type() == Some(@header.Request) {
      let m = match @http_payload.parse_http_request(r.payload) {
        Ok(q) => q.method_name.to_upper()
        Err(_) => ""
      }
      for cid in r.header.concurrent_to() {
        if m == "HEAD" {
          hri[cid] = true
        } else if m == "CONNECT" {
          cri[cid] = true
        } else {
          bri[cid] = true
        }
      }
    }
  }
  let refs : Refs = { by_id: rbi, head: hri, connect: cri, body: bri, }
  for ix in 0..<rs.length() {
    let r = rs[ix]
    let h = r.header
    let c : Ctx = { diags: ds, idx: ix, off: r.offset, }
    cds(c, h)
    let wt = h.warc_type()
    if wt is None {
      c.e("MISSING_WARC_TYPE", "missing mandatory WARC-Type header")
    } else if wt is Some(@header.Extension(ext)) && !ivt(ext) {
      c.e(
        "INVALID_WARC_TYPE",
        "WARC-Type must be a non-empty RFC 7230 token: \{ext}",
      )
    }
    if h.record_id() is Some(id) {
      if !iuw(id) {
        c.e(
          "INVALID_RECORD_ID",
          "WARC-Record-ID must be enclosed in <...>: \{id}",
        )
      }
      if idi.get(id) is Some(ixs) && ixs.length() > 1 && ixs[0] == ix {
        let ps = ixs.map(fn(i) { "#" + i.to_string() }).join(", ")
        let bm = "duplicate WARC-Record-ID \{id} appears \{ixs.length().to_string()} times (records \{ps})"
        let q = if md == Compat { iquirk(rs, ixs) } else { 0 }
        if q == 1 {
          let m = bm +
            " (known wget <1.14.1 metadata resource quirk; compat mode downgrades to a warning)"
          c.w("DUPLICATE_RECORD_ID", m)
        } else if q == 2 {
          let m = bm +
            " (identical repeated warcinfo record quirk; compat mode downgrades to a warning)"
          c.w("DUPLICATE_RECORD_ID", m)
        } else {
          c.e("DUPLICATE_RECORD_ID", bm)
        }
      }
    } else {
      c.e("MISSING_RECORD_ID", "missing mandatory WARC-Record-ID header")
    }
    if h.warc_date() is Some(d) {
      if @header.WarcDate::parse(d) is Ok(wd) {
        if h.version == @header.Warc1_0 && wd.fraction is Some(_) {
          let m = "WARC/1.0 WARC-Date should not include fractional seconds (ISO 28500:2009 §5.4): \{d}"
          c.w("WARC10_FRACTIONAL_DATE", m)
        }
      } else {
        c.e("INVALID_WARC_DATE", "invalid ISO 28500 UTC WARC-Date: \{d}")
      }
    } else {
      c.e("MISSING_WARC_DATE", "missing mandatory WARC-Date header")
    }
    if h.parse_content_length() is Ok(cl) {
      if cl != r.payload.length().to_int64() {
        let m = "Content-Length \{cl.to_string()} != payload length \{r.payload.length().to_string()}"
        c.e("CONTENT_LENGTH_MISMATCH", m)
      }
    } else {
      c.e("INVALID_CONTENT_LENGTH", "missing or invalid Content-Length header")
    }
    if wt
      is Some(
        @header.Response
        | @header.Request
        | @header.Resource
        | @header.Revisit
        | @header.Conversion,
      ) {
      if h.target_uri() is Some(u) {
        if u.trim().is_empty() {
          c.e("MISSING_TARGET_URI", "WARC-Target-URI cannot be empty")
        }
      } else {
        c.e("MISSING_TARGET_URI", "missing mandatory WARC-Target-URI header")
      }
    }
    if wt is Some(@header.Revisit) {
      if h.profile() is Some(p) {
        if p.trim().is_empty() {
          c.e(mwp, "WARC-Profile cannot be empty for revisit record")
        }
      } else {
        c.e(mwp, "missing mandatory WARC-Profile for revisit record")
      }
    } else if wt is Some(@header.Continuation) {
      let mut vo : String? = None
      if h.segment_origin_id() is Some(oid) {
        if oid.trim().is_empty() {
          let m = "WARC-Segment-Origin-ID cannot be empty for continuation record"
          c.e("MISSING_SEGMENT_ORIGIN_ID", m)
        } else if !iuw(oid) {
          let m = "WARC-Segment-Origin-ID must be enclosed in <...>: \{oid}"
          c.e("INVALID_SEGMENT_ORIGIN_ID", m)
        } else if rbi.get(oid) is Some(or) {
          if or.header.warc_type() == Some(@header.Continuation) ||
            or.header.segment_number() != Some(1) {
            let m = "WARC-Segment-Origin-ID target must be an origin record with WARC-Segment-Number: 1: \{oid}"
            c.e("INVALID_SEGMENT_ORIGIN_ID", m)
          } else {
            vo = Some(oid)
          }
        } else {
          let m = "WARC-Segment-Origin-ID target not found in archive: \{oid}"
          c.w("UNRESOLVED_SEGMENT_ORIGIN_ID", m)
          vo = Some(oid)
        }
      } else {
        let m = "missing mandatory WARC-Segment-Origin-ID for continuation record"
        c.e("MISSING_SEGMENT_ORIGIN_ID", m)
      }
      let mut vs : Int32? = None
      if h.segment_number() is Some(n) {
        if n < 2 {
          c.e(x, "WARC-Segment-Number must be >= 2 for continuation record")
        } else {
          vs = Some(n)
        }
      } else {
        c.e(x, "missing or invalid WARC-Segment-Number for continuation record")
      }
      if h.get("WARC-Segment-Total-Length") is Some(_) &&
        (
          h.get_all("WARC-Segment-Total-Length").length() > 1 ||
          h.segment_total_length() is None
        ) {
        let m = "invalid or duplicate WARC-Segment-Total-Length header on continuation record"
        c.e("INVALID_SEGMENT_TOTAL_LENGTH", m)
      }
      if vo is Some(oid) && vs is Some(n) {
        if cbo.get(oid) is Some(a) {
          a.push((ix, n, r))
        } else {
          cbo[oid] = [(ix, n, r)]
          if !rbi.contains(oid) {
            ooo.push(oid)
          }
        }
      }
    } else {
      if h.get("WARC-Segment-Origin-ID") is Some(_) {
        let m = "WARC-Segment-Origin-ID is only permitted on continuation records"
        c.e("INVALID_SEGMENT_ORIGIN_ID", m)
      }
      if h.get("WARC-Segment-Number") is Some(_) &&
        h.segment_number() != Some(1) {
        let m = "non-continuation segmented origin record must have WARC-Segment-Number: 1"
        c.e("INVALID_SEGMENT_NUMBER", m)
      }
      if h.segment_number() == Some(1) && ith(h) {
        c.e("INVALID_SEGMENT_TRUNCATION", trc)
      }
      if h.get("WARC-Segment-Total-Length") is Some(_) {
        let m = "WARC-Segment-Total-Length is only permitted on the final continuation record"
        c.e("INVALID_SEGMENT_TOTAL_LENGTH", m)
      }
    }
    if h.block_digest() is Some(bd) {
      rdv(c, "Block", bd, @digest.verify_warc_digest(bd, r.payload))
    }
    if h.payload_digest() is Some(pd) {
      let isg = h.segment_number() is Some(_) ||
        wt == Some(@header.Continuation)
      if isg || wt == Some(@header.Revisit) || ith(h) {
        let d = @digest.parse_warc_digest(pd)
        if d is Ok(@digest.Other(ag, _)) {
          let m = "WARC-Payload-Digest uses unsupported algorithm (\{ag}); syntax valid"
          c.w("UNSUPPORTED_DIGEST_ALGORITHM", m)
        } else if d is Err(_) {
          let m = "invalid WARC-Payload-Digest header: \{pd}"
          c.e("INVALID_PAYLOAD_DIGEST", m)
        }
      } else {
        vpd(c, h, wt, r.payload, pd, refs, md)
      }
    }
    if h.refers_to() is Some(rid) {
      if !iuw(rid) {
        c.e(irt, "WARC-Refers-To must be enclosed in <...>: \{rid}")
      } else if !idi.contains(rid) {
        if wt != Some(@header.Conversion) {
          let m = "WARC-Refers-To target not found in archive: \{rid}"
          c.w("UNRESOLVED_REFERS_TO", m)
        }
      } else if wt == Some(@header.Revisit) {
        if h.record_id() == Some(rid) || oii.get(rid) == Some(ix) {
          c.e(irt, "revisit WARC-Refers-To cannot reference itself: \{rid}")
        } else {
          let vi : Map[Int32, Bool] = Map([])
          vi[ix] = true
          let mut cr = rid
          let mut dc = false
          while oii.get(cr) is Some(ti) {
            if vi.contains(ti) {
              let m = "revisit WARC-Refers-To forms a circular reference chain: \{rid}"
              c.e("INVALID_REFERS_TO", m)
              break
            }
            vi[ti] = true
            let t = rs[ti]
            let tw = t.header.warc_type()
            if ipb(tw) {
              if rdc(h, t, true) {
                let m = "revisit WARC-Payload-Digest conflicts with referenced record \{cr}"
                c.e("PAYLOAD_DIGEST_MISMATCH", m)
              }
              break
            } else if tw == Some(@header.Revisit) {
              if !dc && rdc(h, t, false) {
                let m = "revisit WARC-Payload-Digest conflicts with referenced record \{cr}"
                c.e("PAYLOAD_DIGEST_MISMATCH", m)
                dc = true
              }
              if t.header.refers_to() is Some(nr) {
                if !iuw(nr) {
                  break
                } else if t.header.record_id() == Some(nr) {
                  let m = "revisit WARC-Refers-To leads into a circular reference chain: \{rid}"
                  c.e("INVALID_REFERS_TO", m)
                  break
                } else {
                  cr = nr
                }
              } else {
                break
              }
            } else if tw == Some(@header.Request) && hrh(h) {
              break
            } else {
              let tk = match tw {
                Some(w) => w.to_wire_string()
                None => "unknown"
              }
              let m = "revisit WARC-Refers-To cannot target non-payload record (\{tk}): \{cr}"
              c.e("INVALID_REFERS_TO", m)
              break
            }
          }
        }
      }
    }
    if wt == Some(@header.Revisit) &&
      h.segment_number() is None &&
      !ith(h) &&
      h.payload_digest() is Some(_) {
      let sb = if h.refers_to() is None {
        true
      } else if h.refers_to() is Some(rid) && oii.get(rid) is Some(ti) {
        rs[ti].header.warc_type() == Some(@header.Request) && hrh(h)
      } else {
        false
      }
      if sb {
        cru(c, h, rs, pbu, pbn)
      }
    }
    for cid in h.concurrent_to() {
      if !iuw(cid) {
        let m = "WARC-Concurrent-To must be enclosed in <...>: \{cid}"
        c.e("INVALID_CONCURRENT_TO", m)
      } else if !idi.contains(cid) {
        let m = "WARC-Concurrent-To target not found in archive: \{cid}"
        c.w("UNRESOLVED_CONCURRENT_TO", m)
      }
    }
  }
  for ix in 0..<rs.length() {
    let r = rs[ix]
    let h = r.header
    let wt = h.warc_type()
    if wt == Some(@header.Continuation) || h.segment_number() != Some(1) {
      continue
    }
    let oid = match h.record_id() {
      Some(id) if iuw(id) => id
      _ => continue
    }
    if oii.get(oid) != Some(ix) || !(idi.get(oid) is Some(a) && a.length() == 1) {
      continue
    }
    let c : Ctx = { diags: ds, idx: ix, off: r.offset, }
    let ss = cbo.get(oid).unwrap_or([])
    if ss.is_empty() {
      let m = "segmented origin record \{oid} has no continuation segments (missing final segment)"
      c.e("INCOMPLETE_SEGMENTED_RECORD", m)
      continue
    }
    let mut ok = !ith(h)
    let mut tot = r.payload.length().to_int64()
    let mut ov = false
    let ou = h.target_uri()
    for j in 0..<ss.length() {
      let (ci, sn, q) = ss[j]
      let cc : Ctx = { diags: ds, idx: ci, off: q.offset, }
      if ci < ix {
        let m = "continuation segment for \{oid} appeared before origin record"
        cc.e("OUT_OF_ORDER_SEGMENT", m)
        ok = false
      }
      if sn != j + 2 {
        let m = "expected WARC-Segment-Number \{(j + 2).to_string()} for \{oid}, got \{sn.to_string()}"
        cc.e("OUT_OF_ORDER_SEGMENT", m)
        ok = false
      }
      match (ou, q.header.target_uri()) {
        (Some(a), Some(b)) if !@surt.uris_equivalent(a, b) => {
          let m = "continuation WARC-Target-URI (\{b}) does not match origin (\{a})"
          cc.e("SEGMENT_TARGET_URI_MISMATCH", m)
          ok = false
        }
        (Some(a), None) if !a.is_empty() => {
          let m = "continuation segment missing WARC-Target-URI matching origin (\{a})"
          cc.e("SEGMENT_TARGET_URI_MISMATCH", m)
          ok = false
        }
        (None, Some(b)) if !b.is_empty() => {
          let m = "continuation segment carries WARC-Target-URI (\{b}) absent from origin"
          cc.e("SEGMENT_TARGET_URI_MISMATCH", m)
          ok = false
        }
        _ => ()
      }
      if j < ss.length() - 1 {
        if q.header.get("WARC-Segment-Total-Length") is Some(_) {
          cc.e("INVALID_SEGMENT_TOTAL_LENGTH", stl)
          ok = false
        }
        if ith(q.header) {
          cc.e("INVALID_SEGMENT_TRUNCATION", trc)
          ok = false
        }
      }
      tot = tot + q.payload.length().to_int64()
      if tot > 2147483647L {
        ov = true
      }
    }
    let (li, _, lr) = ss[ss.length() - 1]
    let lh = lr.header
    if lh.get("WARC-Segment-Total-Length") is None {
      let m = "segmented record \{oid} is missing final continuation segment with mandatory WARC-Segment-Total-Length"
      c.e("INCOMPLETE_SEGMENTED_RECORD", m)
      ok = false
    } else if lh.get_all("WARC-Segment-Total-Length").length() == 1 {
      if lh.segment_total_length() is Some(et) {
        if et != tot {
          let lc : Ctx = { diags: ds, idx: li, off: lr.offset, }
          let m = "WARC-Segment-Total-Length \{et.to_string()} != reassembled \{tot.to_string()}"
          lc.e("SEGMENT_TOTAL_LENGTH_MISMATCH", m)
          ok = false
        }
      } else {
        ok = false
      }
    } else {
      ok = false
    }
    if ok && !ov {
      let ft = ith(lh)
      if !ft && wt != Some(@header.Revisit) {
        let mut nd = h.payload_digest() is Some(pd) &&
          @digest.parse_warc_digest(pd) is Ok(_)
        if !nd {
          for s in ss {
            if s.2.header.payload_digest() is Some(pd) &&
              @digest.parse_warc_digest(pd) is Ok(_) {
              nd = true
              break
            }
          }
        }
        if nd {
          let b = @buffer.Buffer(capacity=tot.to_int())
          b.write_bytesview(r.payload[:])
          for s in ss {
            b.write_bytesview(s.2.payload[:])
          }
          let fp = b.to_bytes()
          if h.payload_digest() is Some(pd) && ikd(pd) {
            vpd(c, h, wt, fp, pd, refs, md)
          }
          for s in ss {
            let (ci, _, q) = s
            if q.header.payload_digest() is Some(pd) && ikd(pd) {
              vpd(
                { diags: ds, idx: ci, off: q.offset, },
                h,
                wt,
                fp,
                pd,
                refs,
                md,
              )
            }
          }
        }
      }
    }
  }
  for oid in ooo {
    let ss = match cbo.get(oid) {
      Some(a) if !a.is_empty() => a
      _ => continue
    }
    let (fi, _, fr) = ss[0]
    let (li, _, lr) = ss[ss.length() - 1]
    let lh = lr.header
    let fc : Ctx = { diags: ds, idx: fi, off: fr.offset, }
    let m = if lh.get("WARC-Segment-Total-Length") is None {
      "orphan continuation chain for \{oid} is missing origin record (segment 1) and final WARC-Segment-Total-Length"
    } else {
      "orphan continuation chain for \{oid} is missing origin record (segment 1)"
    }
    fc.e("INCOMPLETE_SEGMENTED_RECORD", m)
    let sns : Map[Int32, Bool] = Map([])
    let mut pv = 0
    let mut sm = 0L
    let fu = fr.header.target_uri()
    for j in 0..<ss.length() {
      let (ci, sn, q) = ss[j]
      let cc : Ctx = { diags: ds, idx: ci, off: q.offset, }
      if sns.contains(sn) {
        let m = "duplicate WARC-Segment-Number \{sn.to_string()} for orphan continuation chain \{oid}"
        cc.e("OUT_OF_ORDER_SEGMENT", m)
      } else {
        sns[sn] = true
        if j > 0 && sn != pv + 1 {
          let m = "expected WARC-Segment-Number \{(pv + 1).to_string()} after \{pv.to_string()} for orphan continuation chain \{oid}, got \{sn.to_string()}"
          cc.e("OUT_OF_ORDER_SEGMENT", m)
        }
      }
      pv = sn
      if j > 0 {
        match (fu, q.header.target_uri()) {
          (Some(a), Some(b)) if !@surt.uris_equivalent(a, b) => {
            let m = "continuation WARC-Target-URI (\{b}) does not match earlier continuation (\{a})"
            cc.e("SEGMENT_TARGET_URI_MISMATCH", m)
          }
          (Some(a), None) if !a.trim().is_empty() => {
            let m = "continuation segment missing WARC-Target-URI matching earlier continuation (\{a})"
            cc.e("SEGMENT_TARGET_URI_MISMATCH", m)
          }
          (None, Some(b)) if !b.trim().is_empty() => {
            let m = "continuation segment carries WARC-Target-URI (\{b}) absent from earlier continuation"
            cc.e("SEGMENT_TARGET_URI_MISMATCH", m)
          }
          _ => ()
        }
      }
      if j < ss.length() - 1 {
        if q.header.get("WARC-Segment-Total-Length") is Some(_) {
          cc.e("INVALID_SEGMENT_TOTAL_LENGTH", stl)
        }
        if ith(q.header) {
          cc.e("INVALID_SEGMENT_TRUNCATION", trc)
        }
      }
      sm = sm + q.payload.length().to_int64()
    }
    if lh.get("WARC-Segment-Total-Length") is Some(_) &&
      lh.get_all("WARC-Segment-Total-Length").length() == 1 {
      if lh.segment_total_length() is Some(et) {
        if et < sm {
          let lc : Ctx = { diags: ds, idx: li, off: lr.offset, }
          let m = "WARC-Segment-Total-Length \{et.to_string()} < observed orphan continuation length \{sm.to_string()}"
          lc.e("SEGMENT_TOTAL_LENGTH_MISMATCH", m)
        }
      }
    }
  }
  let ec = ds.iter().filter(fn(d) { d.severity == Error }).count()
  let wc = ds.length() - ec
  {
    record_count: rs.length(),
    error_count: ec,
    warning_count: wc,
    diagnostics: ds,
  }
}
