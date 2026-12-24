///|
let ip = "http://netpreserve.org/warc/1.1/revisit/identical-payload-digest"

///|
let sp = "http://netpreserve.org/warc/1.1/revisit/server-not-modified"

///|
let dd = "2026-12-24T00:00:00Z"

///|
type F = Array[(String, String)]

///|
type R = @codec.WarcRecord

///|
fn dg(b : Bytes, algo : String) -> String {
  match algo {
    "md5" => @digest.format_warc_digest_md5(b)
    "sha1" => @digest.format_warc_digest_sha1(b)
    "sha256" => @digest.format_warc_digest_sha256(b)
    "sha384" => @digest.format_warc_digest_sha384(b)
    _ => @digest.format_warc_digest_sha512(b)
  }
}

///|
fn mk(f : F, p : Bytes) -> R {
  @codec.make_record(@header.Warc1_1, f, p)
}

///|
fn rc(wt : String, id : String, p : Bytes, uri : String, x : F) -> R {
  let f : F = [("WARC-Type", wt), ("WARC-Record-ID", id)]
  f.push(("WARC-Date", dd))
  if !uri.is_empty() {
    f.push(("WARC-Target-URI", uri))
  }
  f.append(x)
  if !x.iter().any(fn(e) { e.0 == "Content-Length" }) {
    f.push(("Content-Length", p.length().to_string()))
  }
  mk(f, p)
}

///|
fn wi(id : String, p : Bytes) -> R {
  rc("warcinfo", id, p, "", [("Content-Type", "application/warc-fields")])
}

///|
fn rs(id : String, uri : String, p : Bytes) -> R {
  rc("resource", id, p, uri, [])
}

///|
fn rx(id : String, uri : String, p : Bytes, x : F) -> R {
  rc("resource", id, p, uri, x)
}

///|
fn rp(id : String, uri : String, raw : Bytes, pd : String) -> R {
  let x : F = [("Content-Type", "application/http; msgtype=response")]
  x.push(("WARC-Block-Digest", dg(raw, "sha256")))
  if !pd.is_empty() {
    x.push(("WARC-Payload-Digest", pd))
  }
  rc("response", id, raw, uri, x)
}

///|
fn rpx(id : String, uri : String, raw : Bytes, x : F) -> R {
  let e : F = [("Content-Type", "application/http; msgtype=response")]
  e.append(x)
  rc("response", id, raw, uri, e)
}

///|
fn rq(id : String, uri : String, raw : Bytes) -> R {
  rc("request", id, raw, uri, [
    ("Content-Type", "application/http; msgtype=request"),
  ])
}

///|
fn rqp(id : String, uri : String, raw : Bytes, pd : String) -> R {
  let x : F = [("Content-Type", "application/http; msgtype=request")]
  x.push(("WARC-Block-Digest", dg(raw, "sha256")))
  x.push(("WARC-Payload-Digest", pd))
  rc("request", id, raw, uri, x)
}

///|
fn rqx(id : String, uri : String, raw : Bytes, x : F) -> R {
  let e : F = [("Content-Type", "application/http; msgtype=request")]
  e.append(x)
  rc("request", id, raw, uri, e)
}

///|
fn rv(id : String, uri : String, pd : String, rt : String) -> R {
  let x : F = [
    ("WARC-Profile", ip),
    ("WARC-Payload-Digest", pd),
    ("Content-Type", "application/http; msgtype=response"),
  ]
  if !rt.is_empty() {
    x.push(("WARC-Refers-To", rt))
  }
  rc("revisit", id, b"", uri, x)
}

///|
fn rvx(id : String, uri : String, pd : String, x : F) -> R {
  let e : F = [
    ("WARC-Profile", ip),
    ("WARC-Payload-Digest", pd),
    ("Content-Type", "application/http; msgtype=response"),
  ]
  e.append(x)
  rc("revisit", id, b"", uri, e)
}

///|
fn rvl(id : String, uri : String, target : String) -> R {
  rc("revisit", id, b"", uri, [("WARC-Profile", sp), ("WARC-Refers-To", target)])
}

///|
fn ctx(
  id : String,
  org : String,
  num : String,
  uri : String,
  p : Bytes,
  x : F,
) -> R {
  let e : F = [("WARC-Segment-Origin-ID", org), ("WARC-Segment-Number", num)]
  e.append(x)
  rc("continuation", id, p, uri, e)
}

///|
fn cc(r : @validate.ValidationReport, code : String) -> Int32 {
  r.diagnostics.iter().filter(fn(d) { d.code == code }).count()
}

///|
fn fm(r : @validate.ValidationReport, code : String) -> String {
  r.diagnostics
  .iter()
  .find_first(fn(d) { d.code == code })
  .map(fn(d) { d.message })
  .unwrap_or("")
}

///|
fn ok(recs : Array[R]) -> @validate.ValidationReport raise {
  let r = @validate.validate_archive(recs)
  assert_true(r.is_valid())
  assert_eq(r.error_count, 0)
  assert_eq(r.warning_count, 0)
  r
}

///|
fn chk(
  recs : Array[R],
  valid : Bool,
  codes : Array[String],
) -> @validate.ValidationReport raise {
  let r = @validate.validate_archive(recs)
  assert_eq(r.is_valid(), valid)
  for c in codes {
    assert_true(cc(r, c) > 0)
  }
  r
}

///|
fn okc(recs : Array[R]) -> @validate.ValidationReport raise {
  let r = @validate.validate_archive_compat(recs)
  assert_true(r.is_valid())
  assert_eq(r.error_count, 0)
  assert_eq(r.warning_count, 0)
  r
}

///|
fn bad1(recs : Array[R], code : String) -> @validate.ValidationReport raise {
  let p = chk(recs, false, [code])
  assert_eq(p.error_count, 1)
  assert_eq(p.warning_count, 0)
  assert_eq(cc(p, code), 1)
  p
}

///|
fn bad1c(recs : Array[R], code : String) -> @validate.ValidationReport raise {
  let p = @validate.validate_archive_compat(recs)
  assert_false(p.is_valid())
  assert_eq(p.error_count, 1)
  assert_eq(p.warning_count, 0)
  assert_eq(cc(p, code), 1)
  p
}

///|
fn warn1c(recs : Array[R], code : String) -> @validate.ValidationReport raise {
  let p = @validate.validate_archive_compat(recs)
  assert_true(p.is_valid())
  assert_eq(p.error_count, 0)
  assert_eq(p.warning_count, 1)
  assert_eq(cc(p, code), 1)
  p
}
