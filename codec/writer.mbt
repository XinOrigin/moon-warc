///|
type F = Array[(String, String)]

///|
pub fn make_record(v : @header.WarcVersion, f : F, p : Bytes) -> WarcRecord {
  let header = @header.WarcHeader::new(v, f)
  {
    header,
    payload: p,
    offset: 0L,
    record_length: 0L,
    logical_offset: 0L,
    logical_length: 0L,
  }
}

///|
fn fields3(t : String, id : String, d : String) -> F {
  [("WARC-Type", t), ("WARC-Record-ID", id), ("WARC-Date", d)]
}

///|
pub fn build_warcinfo(
  record_id~ : String,
  date~ : String,
  payload : Bytes,
  filename? : String,
  version~ : @header.WarcVersion = @header.Warc1_1,
) -> WarcRecord {
  let f = fields3("warcinfo", record_id, date)
  f.push(("Content-Type", "application/warc-fields"))
  ignore(filename.map(x => f.push(("WARC-Filename", x))))
  f.push(("Content-Length", payload.length().to_string()))
  make_record(version, f, payload)
}

///|
pub fn build_request(
  record_id~ : String,
  date~ : String,
  target_uri~ : String,
  payload : Bytes,
  concurrent_to? : String,
  version~ : @header.WarcVersion = @header.Warc1_1,
) -> WarcRecord {
  let f = fields3("request", record_id, date)
  f.push(("WARC-Target-URI", target_uri))
  f.push(("Content-Type", "application/http; msgtype=request"))
  ignore(concurrent_to.map(c => f.push(("WARC-Concurrent-To", c))))
  f.push(("Content-Length", payload.length().to_string()))
  make_record(version, f, payload)
}

///|
pub fn build_response(
  record_id~ : String,
  date~ : String,
  target_uri~ : String,
  payload : Bytes,
  concurrent_to? : String,
  version~ : @header.WarcVersion = @header.Warc1_1,
) -> WarcRecord {
  let f = fields3("response", record_id, date)
  f.push(("WARC-Target-URI", target_uri))
  f.push(("Content-Type", "application/http; msgtype=response"))
  ignore(concurrent_to.map(c => f.push(("WARC-Concurrent-To", c))))
  f.push(("Content-Length", payload.length().to_string()))
  make_record(version, f, payload)
}

///|
pub fn build_resource(
  record_id~ : String,
  date~ : String,
  target_uri~ : String,
  content_type~ : String,
  payload : Bytes,
  version~ : @header.WarcVersion = @header.Warc1_1,
) -> WarcRecord {
  let f = fields3("resource", record_id, date)
  f.append([("WARC-Target-URI", target_uri), ("Content-Type", content_type)])
  f.push(("Content-Length", payload.length().to_string()))
  make_record(version, f, payload)
}

///|
pub fn build_metadata(
  record_id~ : String,
  date~ : String,
  target_uri~ : String,
  payload : Bytes,
  concurrent_to? : String,
  version~ : @header.WarcVersion = @header.Warc1_1,
) -> WarcRecord {
  let f = fields3("metadata", record_id, date)
  f.push(("WARC-Target-URI", target_uri))
  f.push(("Content-Type", "application/warc-fields"))
  ignore(concurrent_to.map(c => f.push(("WARC-Concurrent-To", c))))
  f.push(("Content-Length", payload.length().to_string()))
  make_record(version, f, payload)
}

///|
pub fn build_revisit(
  record_id~ : String,
  date~ : String,
  target_uri~ : String,
  profile~ : String,
  payload_digest~ : String,
  refers_to? : String,
  refers_to_target_uri? : String,
  refers_to_date? : String,
  payload~ : Bytes = b"",
  version~ : @header.WarcVersion = @header.Warc1_1,
) -> WarcRecord {
  let f = fields3("revisit", record_id, date)
  f.push(("WARC-Target-URI", target_uri))
  f.push(("WARC-Profile", profile))
  f.push(("WARC-Payload-Digest", payload_digest))
  ignore(refers_to.map(r => f.push(("WARC-Refers-To", r))))
  ignore(
    refers_to_target_uri.map(u => f.push(("WARC-Refers-To-Target-URI", u))),
  )
  ignore(refers_to_date.map(d => f.push(("WARC-Refers-To-Date", d))))
  f.push(("Content-Type", "application/http; msgtype=response"))
  f.push(("Content-Length", payload.length().to_string()))
  make_record(version, f, payload)
}

///|
pub fn build_conversion(
  record_id~ : String,
  date~ : String,
  target_uri~ : String,
  content_type~ : String,
  payload : Bytes,
  refers_to? : String,
  version~ : @header.WarcVersion = @header.Warc1_1,
) -> WarcRecord {
  let f = fields3("conversion", record_id, date)
  f.append([("WARC-Target-URI", target_uri), ("Content-Type", content_type)])
  ignore(refers_to.map(r => f.push(("WARC-Refers-To", r))))
  f.push(("Content-Length", payload.length().to_string()))
  make_record(version, f, payload)
}

///|
fn set_pd(h : @header.WarcHeader, e : Bytes?) -> @header.WarcHeader {
  match e {
    Some(x) =>
      h.with_field("WARC-Payload-Digest", @digest.format_warc_digest_sha256(x))
    None => h.without_field("WARC-Payload-Digest")
  }
}

///|
pub fn encode_record(record : WarcRecord, auto_digest~ : Bool = true) -> Bytes {
  let hdr = if auto_digest {
    let digest = @digest.format_warc_digest_sha256(record.payload)
    let h = record.header
      .with_field("Content-Length", record.payload.length().to_string())
      .with_field("WARC-Block-Digest", digest)
    let can = h.get("WARC-Segment-Number") is None &&
      !h.truncated().map(r => !r.trim().is_empty()).unwrap_or(false)
    let has_pd = h.get("WARC-Payload-Digest") is Some(_)
    let http = h
      .content_type()
      .map(fn(ct) {
        let media = ct.split_once(";").map(p => p.0).unwrap_or(ct[:])
        media.trim().to_owned().to_lower() == "application/http"
      })
      .unwrap_or(true)
    let raw = h.with_field("WARC-Payload-Digest", digest)
    match h.warc_type() {
      Some(@header.Response) =>
        if can && http {
          set_pd(
            h,
            @http_payload.parse_http_response(record.payload)
            .to_option()
            .bind(fn(resp) {
              if resp.body.is_empty() && resp.is_chunked() {
                Some(b"")
              } else {
                @http_payload.extract_entity_body(resp).to_option()
              }
            }),
          )
        } else if can && has_pd {
          raw
        } else {
          h
        }
      Some(@header.Request) =>
        if can && has_pd && http {
          set_pd(
            h,
            @http_payload.parse_http_request(record.payload)
            .to_option()
            .bind(fn(req) {
              @http_payload.extract_request_entity_body(req).to_option()
            }),
          )
        } else if can && has_pd {
          raw
        } else {
          h
        }
      Some(@header.Resource) | Some(@header.Conversion) =>
        if can && has_pd {
          raw
        } else {
          h
        }
      _ => h
    }
  } else {
    let len = record.payload.length()
    let h = record.header
    if h.parse_content_length() == Ok(len.to_int64()) &&
      h.fields.length() - h.without_field("Content-Length").fields.length() == 1 {
      h
    } else {
      h.with_field("Content-Length", len.to_string())
    }
  }
  let hdr_bytes = hdr.serialize()
  let cap64 = hdr_bytes.length().to_int64() +
    record.payload.length().to_int64() +
    4L
  let cap = if cap64 > 2147483647L { 2147483647 } else { cap64.to_int() }
  let out = @buffer.Buffer(capacity=cap)
  out.write_bytesview(hdr_bytes[:])
  out.write_bytesview(record.payload[:])
  out.write_bytesview(b"\r\n\r\n"[:])
  out.to_bytes()
}

///|
pub fn encode_all(rs : Array[WarcRecord], auto_digest~ : Bool = true) -> Bytes {
  let out = @buffer.Buffer(capacity=1024)
  for rec in rs {
    out.write_bytesview(encode_record(rec, auto_digest~)[:])
  }
  out.to_bytes()
}

///|
pub fn encode_record_gz(
  record : WarcRecord,
  auto_digest~ : Bool = true,
  level~ : Int32 = 6,
) -> Bytes {
  @gzip.compress(encode_record(record, auto_digest~), level~)
}

///|
pub fn encode_all_gz(
  records : Array[WarcRecord],
  auto_digest~ : Bool = true,
  level~ : Int32 = 6,
) -> Bytes {
  let out = @buffer.Buffer(capacity=1024)
  for rec in records {
    out.write_bytesview(encode_record_gz(rec, auto_digest~, level~)[:])
  }
  out.to_bytes()
}

///|
pub fn build_http_exchange(
  request_id~ : String,
  response_id~ : String,
  metadata_id? : String,
  date~ : String,
  target_uri~ : String,
  request_bytes~ : Bytes,
  response_bytes~ : Bytes,
  metadata_bytes? : Bytes,
  version~ : @header.WarcVersion = @header.Warc1_1,
) -> Array[WarcRecord] {
  let req_fields = fields3("request", request_id, date)
  req_fields.push(("WARC-Target-URI", target_uri))
  req_fields.push(("Content-Type", "application/http; msgtype=request"))
  req_fields.push(("WARC-Concurrent-To", response_id))
  req_fields.push(("Content-Length", request_bytes.length().to_string()))
  let resp_fields = fields3("response", response_id, date)
  resp_fields.push(("WARC-Target-URI", target_uri))
  resp_fields.push(("Content-Type", "application/http; msgtype=response"))
  resp_fields.push(("WARC-Concurrent-To", request_id))
  resp_fields.push(("Content-Length", response_bytes.length().to_string()))
  let recs = [
    make_record(version, req_fields, request_bytes),
    make_record(version, resp_fields, response_bytes),
  ]
  if metadata_id is Some(mid) && metadata_bytes is Some(mbytes) {
    let fields = fields3("metadata", mid, date)
    fields.push(("WARC-Target-URI", target_uri))
    fields.push(("Content-Type", "application/warc-fields"))
    fields.push(("WARC-Concurrent-To", response_id))
    fields.push(("Content-Length", mbytes.length().to_string()))
    recs.push(make_record(version, fields, mbytes))
  }
  recs
}

///|
pub fn encode_http_exchange_gz(
  request_id~ : String,
  response_id~ : String,
  metadata_id? : String,
  date~ : String,
  target_uri~ : String,
  request_bytes~ : Bytes,
  response_bytes~ : Bytes,
  metadata_bytes? : Bytes,
  version~ : @header.WarcVersion = @header.Warc1_1,
  level~ : Int32 = 6,
) -> Bytes {
  let recs = build_http_exchange(
    request_id~,
    response_id~,
    metadata_id?,
    date~,
    target_uri~,
    request_bytes~,
    response_bytes~,
    metadata_bytes?,
    version~,
  )
  encode_all_gz(recs, auto_digest=true, level~)
}
