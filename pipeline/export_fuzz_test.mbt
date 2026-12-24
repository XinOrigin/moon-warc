///|
fn exp_fuzz_next(state : UInt64) -> UInt64 {
  state * 6364136223846793005UL + 1442695040888963407UL
}

///|
fn exp_fuzz_pick(st : Array[UInt64], n : Int32) -> Int32 {
  if n <= 0 {
    0
  } else {
    st[0] = exp_fuzz_next(st[0])
    ((st[0] >> 33) & 0x7fffffffUL).to_int() % n
  }
}

///|
fn exp_fuzz_bytes(st : Array[UInt64], max_len : Int32) -> Bytes {
  let len = exp_fuzz_pick(st, max_len + 1)
  Bytes::makei(len, fn(_i) {
    st[0] = exp_fuzz_next(st[0])
    ((st[0] >> 33) & 0xffUL).to_int().to_byte()
  })
}

///|
fn exp_fuzz_text(st : Array[UInt64], max_len : Int32) -> String {
  let charset = "abcXYZ 0123\"\\\n\r\t\u0001\u0008\u000c\u007fé世"
  let len = exp_fuzz_pick(st, max_len + 1)
  let sb = StringBuilder()
  for _ in 0..<len {
    let idx = exp_fuzz_pick(st, charset.length())
    sb.write_char(charset[idx].to_int().to_char().unwrap())
  }
  sb.to_string()
}

///|
fn exp_fuzz_has_control(s : String) -> Bool {
  for ch in s {
    let c = ch.to_int()
    if c < 32 || c == 127 {
      return true
    }
  }
  false
}

///|
fn exp_fuzz_hex_upper(n : Int32) -> Char {
  let v = n & 0x0f
  if v < 10 {
    (48 + v).to_char().unwrap()
  } else {
    (55 + v).to_char().unwrap()
  }
}

///|
fn exp_fuzz_sanitize(s : String) -> String {
  if s.is_empty() {
    return "-"
  }
  let sb = StringBuilder()
  for ch in s {
    let c = ch.to_int()
    if c <= 32 || c == 127 {
      sb.write_char('%')
      sb.write_char(exp_fuzz_hex_upper((c >> 4) & 0x0f))
      sb.write_char(exp_fuzz_hex_upper(c & 0x0f))
    } else {
      sb.write_char(ch)
    }
  }
  sb.to_string()
}

///|
fn exp_fuzz_chunked(chunks : Array[Bytes]) -> Bytes {
  let buf = @buffer.Buffer()
  for c in chunks {
    buf.write_bytesview(@utf8.encode(c.length().to_string(radix=16))[:])
    buf.write_bytesview(b"\r\n")
    buf.write_bytesview(c[:])
    buf.write_bytesview(b"\r\n")
  }
  buf.write_bytesview(b"0\r\n\r\n")
  buf.to_bytes()
}

///|
fn exp_fuzz_make_record(st : Array[UInt64], idx : Int32) -> @codec.WarcRecord {
  let kind = exp_fuzz_pick(st, 12)
  let id = "<urn:uuid:exp-fuzz-" + idx.to_string() + ">"
  let uris : Array[String] = [
    "https://example.org/page/" + idx.to_string(),
    "https://example.org/a b/" + idx.to_string() + "?q=x y&z=1",
    "http://EXAMPLE.org:80/Path/" + idx.to_string() + "#frag",
    "https://[2001:db8::1]/v6/" + idx.to_string(),
    "dns:example.org",
    "mailto:user@example.org",
    "https://example.org/ctrl\u0001/" + idx.to_string(),
    "https://example.org/tab\t/" + idx.to_string(),
    "not a uri",
    "",
  ]
  let dates : Array[String] = [
    "2026-12-24T00:00:00Z", "2026-12-24T12:34:56Z", "20261224000000", "2026-02-30T00:00:00Z",
    "not-a-date",
  ]
  let cts : Array[String] = [
    "text/plain", "text/html; charset=utf-8", "application/json", "application/octet-stream",
    "application/xhtml+xml", "application/vnd.api+json", "text/plain; charset=iso-8859-1",
    "",
  ]
  let uri_opt : String? = if exp_fuzz_pick(st, 6) == 0 {
    None
  } else {
    Some(uris[exp_fuzz_pick(st, uris.length())])
  }
  let date_opt : String? = if exp_fuzz_pick(st, 6) == 0 {
    None
  } else {
    Some(dates[exp_fuzz_pick(st, dates.length())])
  }
  let ct_opt : String? = if exp_fuzz_pick(st, 6) == 0 {
    None
  } else {
    Some(cts[exp_fuzz_pick(st, cts.length())])
  }
  let fields : Array[(String, String)] = []
  let mut payload = b""
  let mut warc_type = "resource"
  let mut content_type = ct_opt
  match kind {
    0 => {
      warc_type = "resource"
      payload = @utf8.encode(exp_fuzz_text(st, 80))
    }
    1 => {
      warc_type = "resource"
      payload = exp_fuzz_bytes(st, 80)
    }
    2 => {
      warc_type = "response"
      content_type = Some("application/http; msgtype=response")
      let body = @utf8.encode(exp_fuzz_text(st, 60))
      payload = @utf8.encode(
          "HTTP/1.1 200 OK\r\nContent-Type: text/plain; charset=utf-8\r\nContent-Length: " +
          body.length().to_string() +
          "\r\n\r\n",
        ) +
        body
    }
    3 => {
      warc_type = "response"
      content_type = Some("application/http; msgtype=response")
      let body = @utf8.encode(exp_fuzz_text(st, 60))
      let gz = @gzip.compress(body)
      payload = @utf8.encode(
          "HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Encoding: gzip\r\nContent-Length: " +
          gz.length().to_string() +
          "\r\n\r\n",
        ) +
        gz
    }
    4 => {
      warc_type = "response"
      content_type = Some("application/http; msgtype=response")
      let locs : Array[String] = [
        "https://example.org/new", "https://example.org/new path", "https://example.org/ctrl\u0001",
        "mailto:a@b",
      ]
      let loc = locs[exp_fuzz_pick(st, locs.length())]
      payload = @utf8.encode(
        "HTTP/1.1 302 Found\r\nLocation: " +
        loc +
        "\r\nContent-Type: text/html\r\nContent-Length: 0\r\n\r\n",
      )
    }
    5 => {
      warc_type = "response"
      content_type = Some("application/http; msgtype=response")
      let status = if exp_fuzz_pick(st, 2) == 0 { 204 } else { 304 }
      payload = @utf8.encode(
        "HTTP/1.1 " +
        status.to_string() +
        " Status\r\nContent-Type: text/plain\r\n\r\n",
      )
    }
    6 => {
      warc_type = "response"
      content_type = Some("application/http; msgtype=response")
      let body = @utf8.encode(exp_fuzz_text(st, 60))
      payload = @utf8.encode(
          "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nTransfer-Encoding: chunked\r\n\r\n",
        ) +
        exp_fuzz_chunked([body])
    }
    7 => {
      warc_type = "response"
      content_type = Some("application/http; msgtype=response")
      let loc = if exp_fuzz_pick(st, 2) == 0 {
        "https://example.org/interim"
      } else {
        "https://example.org/interim path"
      }
      payload = @utf8.encode(
        "HTTP/1.1 100 Continue\r\n\r\nHTTP/1.1 302 Found\r\nLocation: " +
        loc +
        "\r\nContent-Type: text/html\r\nContent-Length: 0\r\n\r\n",
      )
    }
    8 => {
      warc_type = "response"
      content_type = Some("application/http; msgtype=response")
      let raws : Array[Bytes] = [
        b"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\nZZ\r\n", b"not http",
        b"HTTP/1.1 200 OK\r\nContent-Length: 10\r\n\r\nhi",
      ]
      payload = raws[exp_fuzz_pick(st, raws.length())]
    }
    9 => {
      warc_type = "revisit"
      content_type = Some("application/http; msgtype=response")
      if exp_fuzz_pick(st, 2) == 0 {
        payload = b"HTTP/1.1 304 Not Modified\r\nContent-Type: text/html\r\n\r\n"
      } else {
        payload = b"HTTP/1.1 302 Found\r\nLocation: https://example.org/rev\r\nContent-Type: text/html\r\nContent-Length: 0\r\n\r\n"
      }
    }
    10 => {
      let sub = exp_fuzz_pick(st, 4)
      if sub == 0 {
        warc_type = "warcinfo"
        content_type = Some("application/warc-fields")
        payload = @utf8.encode("software: fuzz\r\n")
      } else if sub == 1 {
        warc_type = "metadata"
        content_type = Some("application/json")
        payload = @utf8.encode(exp_fuzz_text(st, 60))
      } else if sub == 2 {
        warc_type = "conversion"
        content_type = Some("text/plain")
        payload = @utf8.encode(exp_fuzz_text(st, 60))
      } else {
        warc_type = "request"
        content_type = Some("application/http; msgtype=request")
        payload = @utf8.encode("GET /req HTTP/1.1\r\nHost: example.org\r\n\r\n")
      }
    }
    _ => {
      warc_type = "response"
      content_type = Some("application/http; msgtype=response")
      payload = @utf8.encode(
          "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 4\r\n\r\n",
        ) +
        b"ok\xff\xfe"
    }
  }
  fields.push(("WARC-Type", warc_type))
  fields.push(("WARC-Record-ID", id))
  match date_opt {
    Some(d) => fields.push(("WARC-Date", d))
    None => ()
  }
  match uri_opt {
    Some(u) => fields.push(("WARC-Target-URI", u))
    None => ()
  }
  match content_type {
    Some(ct) => fields.push(("Content-Type", ct))
    None => ()
  }
  if warc_type == "revisit" {
    fields.push(
      (
        "WARC-Profile", "http://netpreserve.org/warc/1.1/revisit/server-not-modified",
      ),
    )
  }
  match exp_fuzz_pick(st, 4) {
    0 =>
      fields.push(
        ("WARC-Payload-Digest", @digest.format_warc_digest_sha256(payload)),
      )
    1 =>
      fields.push(
        ("WARC-Payload-Digest", @digest.format_warc_digest_sha256(b"wrong")),
      )
    _ => ()
  }
  match exp_fuzz_pick(st, 3) {
    0 =>
      fields.push(
        ("WARC-Block-Digest", @digest.format_warc_digest_sha256(payload)),
      )
    1 =>
      fields.push(
        ("WARC-Block-Digest", @digest.format_warc_digest_sha256(b"wrong")),
      )
    _ => ()
  }
  fields.push(("Content-Length", payload.length().to_string()))
  let rec = @codec.make_record(@header.Warc1_1, fields, payload)
  {
    ..rec,
    offset: exp_fuzz_pick(st, 10000).to_int64(),
    record_length: exp_fuzz_pick(st, 5000).to_int64(),
  }
}

///|
test "export fuzz: export_cdx11 matches CdxjIndex and emits 11 sanitized columns" {
  let st : Array[UInt64] = [0xabcdef0123456789UL]
  let recs : Array[@codec.WarcRecord] = []
  for idx in 0..<80 {
    recs.push(exp_fuzz_make_record(st, idx))
  }
  let filenames : Array[String] = [
    "archive.warc", "my archive.warc", "tab\tname.warc", "ctrl\u0001.warc", "",
  ]
  for filename in filenames {
    let expected = @cdxj.CdxjIndex::build(recs, filename~).entries()
    let cdx = @pipeline.export_cdx11(recs, filename~, include_header=true)
    let lines : Array[String] = []
    for lv in cdx.split("\n") {
      lines.push(lv.to_owned())
    }
    assert_eq(lines.length(), expected.length() + 1)
    assert_eq(lines[0], " CDX N b a m s k r M S V g")
    for i in 0..<expected.length() {
      let line = lines[i + 1]
      assert_false(exp_fuzz_has_control(line))
      let cols : Array[String] = []
      for c in line.split(" ") {
        cols.push(c.to_owned())
      }
      assert_eq(cols.length(), 11)
      let e = expected[i]
      assert_eq(cols[0], exp_fuzz_sanitize(e.surt))
      assert_eq(cols[1], e.timestamp)
      assert_eq(cols[2], exp_fuzz_sanitize(e.url))
      assert_eq(
        cols[3],
        match e.mime {
          Some(m) => exp_fuzz_sanitize(m)
          None => "-"
        },
      )
      assert_eq(
        cols[4],
        match e.status {
          Some(s) => s.to_string()
          None => "-"
        },
      )
      assert_eq(
        cols[5],
        match e.digest {
          Some(d) =>
            match d.rev_split_once(":") {
              Some((_, hex)) => exp_fuzz_sanitize(hex.to_owned())
              None => exp_fuzz_sanitize(d)
            }
          None => "-"
        },
      )
      assert_eq(cols[7], "-")
      assert_eq(cols[8], e.length.to_string())
      assert_eq(cols[9], e.offset.to_string())
      assert_eq(cols[10], exp_fuzz_sanitize(filename))
    }
    let no_header = @pipeline.export_cdx11(
      recs,
      filename~,
      include_header=false,
    )
    let no_header_lines : Array[String] = []
    for lv in no_header.split("\n") {
      no_header_lines.push(lv.to_owned())
    }
    if expected.is_empty() {
      assert_eq(no_header, "")
    } else {
      assert_eq(no_header_lines.length(), expected.length())
      assert_eq(no_header_lines[0], lines[1])
    }
  }
  assert_eq(
    @pipeline.export_cdx11([], include_header=true),
    " CDX N b a m s k r M S V g",
  )
  assert_eq(@pipeline.export_cdx11([], include_header=false), "")
}

///|
fn exp_fuzz_json_str(obj : Map[String, Json], key : String) -> String? raise {
  match obj.get(key) {
    Some(Json::String(s)) => Some(s)
    Some(_) => fail("expected JSON string for key \{key}")
    None => None
  }
}

///|
fn exp_fuzz_json_int64(obj : Map[String, Json], key : String) -> Int64? raise {
  match obj.get(key) {
    Some(Json::Number(n, ..)) => Some(n.to_int64())
    Some(_) => fail("expected JSON number for key \{key}")
    None => None
  }
}

///|
fn exp_fuzz_char_count(s : String) -> Int32 {
  let mut count = 0
  for _ in s {
    count = count + 1
  }
  count
}

///|
fn exp_fuzz_truncate(s : String, max_chars : Int32) -> String {
  if max_chars <= 0 {
    return ""
  }
  let sb = StringBuilder()
  let mut count = 0
  for ch in s {
    if count >= max_chars {
      break
    }
    sb.write_char(ch)
    count = count + 1
  }
  sb.to_string()
}

///|
fn exp_fuzz_make_resource(
  id : String,
  content_type : String,
  payload : Bytes,
) -> @codec.WarcRecord {
  @codec.build_resource(
    record_id=id,
    date="2026-12-24T00:00:00Z",
    target_uri="https://example.org/jsonl",
    content_type~,
    payload,
  )
}

///|
fn exp_fuzz_make_response(
  id : String,
  raw : Bytes,
  warc_ct~ : String = "application/http; msgtype=response",
) -> @codec.WarcRecord {
  @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "response"),
      ("WARC-Record-ID", id),
      ("WARC-Date", "2026-12-24T00:00:00Z"),
      ("WARC-Target-URI", "https://example.org/jsonl"),
      ("Content-Type", warc_ct),
      ("Content-Length", raw.length().to_string()),
    ],
    raw,
  )
}

///|
test "export fuzz: export_jsonl emits valid JSON with exact fields and bounded text" {
  let st : Array[UInt64] = [0x13579bdf2468ace0UL]
  let recs : Array[@codec.WarcRecord] = []
  for idx in 0..<80 {
    recs.push(exp_fuzz_make_record(st, idx))
  }
  let option_sets : Array[@pipeline.JsonlOptions] = [
    @pipeline.JsonlOptions::default(),
    { include_body_text: false, max_body_chars: 4096, },
    { include_body_text: true, max_body_chars: 0, },
    { include_body_text: true, max_body_chars: -5, },
    { include_body_text: true, max_body_chars: 1, },
    { include_body_text: true, max_body_chars: 5, },
    { include_body_text: true, max_body_chars: 20, },
  ]
  let allowed_keys : Array[String] = [
    "record_id", "warc_type", "date", "offset", "length", "payload_length", "target_uri",
    "surt", "mime", "status", "block_digest", "payload_digest", "text",
  ]
  for opts in option_sets {
    let jsonl = @pipeline.export_jsonl(recs, options=opts)
    let lines : Array[String] = []
    for lv in jsonl.split("\n") {
      lines.push(lv.to_owned())
    }
    assert_eq(lines.length(), recs.length())
    for i, line in lines {
      let parsed = @json.parse(line) catch {
        _ => fail("invalid JSON line idx=\{i}")
      }
      let obj = match parsed {
        Json::Object(o) => o
        _ => fail("JSON line is not an object idx=\{i}")
      }
      let rec = recs[i]
      let hdr = rec.header
      assert_eq(
        exp_fuzz_json_str(obj, "record_id"),
        Some(hdr.record_id().unwrap_or("")),
      )
      assert_eq(
        exp_fuzz_json_str(obj, "warc_type"),
        Some(
          match hdr.warc_type() {
            Some(wt) => wt.to_wire_string()
            None => ""
          },
        ),
      )
      assert_eq(
        exp_fuzz_json_str(obj, "date"),
        Some(hdr.warc_date().unwrap_or("")),
      )
      assert_eq(exp_fuzz_json_int64(obj, "offset"), Some(rec.offset))
      assert_eq(exp_fuzz_json_int64(obj, "length"), Some(rec.record_length))
      assert_eq(
        exp_fuzz_json_int64(obj, "payload_length"),
        Some(rec.payload.length().to_int64()),
      )
      match hdr.target_uri() {
        Some(u) => {
          assert_eq(exp_fuzz_json_str(obj, "target_uri"), Some(u))
          match @surt.to_surt(u) {
            Ok(s) => assert_eq(exp_fuzz_json_str(obj, "surt"), Some(s))
            Err(_) => assert_true(!obj.contains("surt"))
          }
        }
        None => {
          assert_true(!obj.contains("target_uri"))
          assert_true(!obj.contains("surt"))
        }
      }
      match hdr.block_digest() {
        Some(bd) => assert_eq(exp_fuzz_json_str(obj, "block_digest"), Some(bd))
        None => assert_true(!obj.contains("block_digest"))
      }
      match hdr.payload_digest() {
        Some(pd) =>
          assert_eq(exp_fuzz_json_str(obj, "payload_digest"), Some(pd))
        None => assert_true(!obj.contains("payload_digest"))
      }
      if obj.contains("mime") {
        assert_true(exp_fuzz_json_str(obj, "mime") is Some(_))
      }
      if obj.contains("status") {
        assert_true(exp_fuzz_json_int64(obj, "status") is Some(_))
      }
      if !opts.include_body_text || opts.max_body_chars <= 0 {
        assert_true(!obj.contains("text"))
      } else {
        match exp_fuzz_json_str(obj, "text") {
          Some(text) =>
            assert_true(exp_fuzz_char_count(text) <= opts.max_body_chars)
          None => ()
        }
      }
      for key, _ in obj {
        assert_true(allowed_keys.contains(key))
      }
    }
  }
  let with_text = @pipeline.export_jsonl(recs, options={
    include_body_text: true,
    max_body_chars: 4096,
  })
  let without_text = @pipeline.export_jsonl(recs, options={
    include_body_text: false,
    max_body_chars: 4096,
  })
  let with_lines : Array[String] = []
  for lv in with_text.split("\n") {
    with_lines.push(lv.to_owned())
  }
  let without_lines : Array[String] = []
  for lv in without_text.split("\n") {
    without_lines.push(lv.to_owned())
  }
  assert_eq(with_lines.length(), without_lines.length())
  for i in 0..<with_lines.length() {
    let parsed_a = @json.parse(with_lines[i]) catch {
      _ => fail("invalid with_text JSON")
    }
    let a = match parsed_a {
      Json::Object(o) => o
      _ => fail("not object")
    }
    let parsed_b = @json.parse(without_lines[i]) catch {
      _ => fail("invalid without_text JSON")
    }
    let b = match parsed_b {
      Json::Object(o) => o
      _ => fail("not object")
    }
    assert_true(!b.contains("text"))
    let a_keys : Array[String] = []
    for key, _ in a {
      if key != "text" {
        a_keys.push(key)
      }
    }
    assert_eq(a_keys.length(), b.length())
    for key, val in b {
      assert_eq(a.get(key), Some(val))
    }
  }
  let short = @pipeline.export_jsonl(recs, options={
    include_body_text: true,
    max_body_chars: 1,
  })
  let medium = @pipeline.export_jsonl(recs, options={
    include_body_text: true,
    max_body_chars: 5,
  })
  let short_lines : Array[String] = []
  for lv in short.split("\n") {
    short_lines.push(lv.to_owned())
  }
  let medium_lines : Array[String] = []
  for lv in medium.split("\n") {
    medium_lines.push(lv.to_owned())
  }
  for i in 0..<short_lines.length() {
    let parsed_a = @json.parse(short_lines[i]) catch {
      _ => fail("invalid short JSON")
    }
    let a = match parsed_a {
      Json::Object(o) => o
      _ => fail("not object")
    }
    let parsed_b = @json.parse(medium_lines[i]) catch {
      _ => fail("invalid medium JSON")
    }
    let b = match parsed_b {
      Json::Object(o) => o
      _ => fail("not object")
    }
    match exp_fuzz_json_str(b, "text") {
      Some(mt) =>
        match exp_fuzz_json_str(a, "text") {
          Some(st) => assert_true(mt.has_prefix(st))
          None => fail("medium text present but short text absent idx=\{i}")
        }
      None => ()
    }
  }
  assert_eq(@pipeline.export_jsonl([]), "")
  // deterministic text extraction and escaping matrix
  let tricky = "quote\" slash\\ bs\u0008 ff\u000c nl\n cr\r tab\t nul\u0000 ctrl\u0001 del\u007f é世"
  let tricky_rec = exp_fuzz_make_resource(
    "<urn:uuid:jsonl-tricky>",
    "text/plain; charset=utf-8",
    @utf8.encode(tricky),
  )
  let tricky_line = @pipeline.export_jsonl([tricky_rec])
  let parsed_tricky_obj = @json.parse(tricky_line) catch {
    _ => fail("tricky JSON invalid")
  }
  let tricky_obj = match parsed_tricky_obj {
    Json::Object(o) => o
    _ => fail("tricky not object")
  }
  assert_eq(exp_fuzz_json_str(tricky_obj, "text"), Some(tricky))
  let tricky_short = @pipeline.export_jsonl([tricky_rec], options={
    include_body_text: true,
    max_body_chars: 5,
  })
  let parsed_tricky_short_obj = @json.parse(tricky_short) catch {
    _ => fail("tricky short JSON invalid")
  }
  let tricky_short_obj = match parsed_tricky_short_obj {
    Json::Object(o) => o
    _ => fail("tricky short not object")
  }
  assert_eq(
    exp_fuzz_json_str(tricky_short_obj, "text"),
    Some(exp_fuzz_truncate(tricky, 5)),
  )
  let binary_rec = exp_fuzz_make_resource(
    "<urn:uuid:jsonl-bin>", "application/octet-stream", b"\x00\x01\x02",
  )
  let parsed_binary_obj = @json.parse(@pipeline.export_jsonl([binary_rec])) catch {
    _ => fail("binary JSON invalid")
  }
  let binary_obj = match parsed_binary_obj {
    Json::Object(o) => o
    _ => fail("binary not object")
  }
  assert_true(!binary_obj.contains("text"))
  let invalid_utf8_rec = exp_fuzz_make_resource(
    "<urn:uuid:jsonl-badutf8>", "text/plain", b"ok\xff\xfe",
  )
  let parsed_invalid_obj = @json.parse(
    @pipeline.export_jsonl([invalid_utf8_rec]),
  ) catch {
    _ => fail("invalid utf8 JSON invalid")
  }
  let invalid_obj = match parsed_invalid_obj {
    Json::Object(o) => o
    _ => fail("invalid utf8 not object")
  }
  assert_true(!invalid_obj.contains("text"))
  let body_text = "hello 世界\nline2"
  let body_bytes = @utf8.encode(body_text)
  let resp_plain = exp_fuzz_make_response(
    "<urn:uuid:jsonl-resp-plain>",
    @utf8.encode(
      "HTTP/1.1 200 OK\r\nContent-Type: text/plain; charset=utf-8\r\nContent-Length: " +
      body_bytes.length().to_string() +
      "\r\n\r\n",
    ) +
    body_bytes,
  )
  let parsed_resp_plain_obj = @json.parse(@pipeline.export_jsonl([resp_plain])) catch {
    _ => fail("resp plain JSON invalid")
  }
  let resp_plain_obj = match parsed_resp_plain_obj {
    Json::Object(o) => o
    _ => fail("resp plain not object")
  }
  assert_eq(exp_fuzz_json_str(resp_plain_obj, "text"), Some(body_text))
  assert_eq(exp_fuzz_json_str(resp_plain_obj, "mime"), Some("text/plain"))
  assert_eq(exp_fuzz_json_int64(resp_plain_obj, "status"), Some(200L))
  let resp_gz = exp_fuzz_make_response(
    "<urn:uuid:jsonl-resp-gz>",
    @utf8.encode(
      "HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Encoding: gzip\r\nContent-Length: " +
      @gzip.compress(body_bytes).length().to_string() +
      "\r\n\r\n",
    ) +
    @gzip.compress(body_bytes),
  )
  let parsed_resp_gz_obj = @json.parse(@pipeline.export_jsonl([resp_gz])) catch {
    _ => fail("resp gz JSON invalid")
  }
  let resp_gz_obj = match parsed_resp_gz_obj {
    Json::Object(o) => o
    _ => fail("resp gz not object")
  }
  assert_eq(exp_fuzz_json_str(resp_gz_obj, "text"), Some(body_text))
  let resp_chunked = exp_fuzz_make_response(
    "<urn:uuid:jsonl-resp-chunked>",
    @utf8.encode(
      "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nTransfer-Encoding: chunked\r\n\r\n",
    ) +
    exp_fuzz_chunked([body_bytes]),
  )
  let parsed_resp_chunked_obj = @json.parse(
    @pipeline.export_jsonl([resp_chunked]),
  ) catch {
    _ => fail("resp chunked JSON invalid")
  }
  let resp_chunked_obj = match parsed_resp_chunked_obj {
    Json::Object(o) => o
    _ => fail("resp chunked not object")
  }
  assert_eq(exp_fuzz_json_str(resp_chunked_obj, "text"), Some(body_text))
  let resp_br = exp_fuzz_make_response(
    "<urn:uuid:jsonl-resp-br>",
    @utf8.encode(
      "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Encoding: br\r\nContent-Length: 5\r\n\r\nhello",
    ),
  )
  let parsed_resp_br_obj = @json.parse(@pipeline.export_jsonl([resp_br])) catch {
    _ => fail("resp br JSON invalid")
  }
  let resp_br_obj = match parsed_resp_br_obj {
    Json::Object(o) => o
    _ => fail("resp br not object")
  }
  assert_true(!resp_br_obj.contains("text"))
  let resp_204 = exp_fuzz_make_response(
    "<urn:uuid:jsonl-resp-204>", b"HTTP/1.1 204 No Content\r\nContent-Type: text/plain\r\n\r\n",
  )
  let parsed_resp_204_obj = @json.parse(@pipeline.export_jsonl([resp_204])) catch {
    _ => fail("resp 204 JSON invalid")
  }
  let resp_204_obj = match parsed_resp_204_obj {
    Json::Object(o) => o
    _ => fail("resp 204 not object")
  }
  assert_eq(exp_fuzz_json_str(resp_204_obj, "text"), Some(""))
  let resp_interim = exp_fuzz_make_response(
    "<urn:uuid:jsonl-resp-interim>",
    @utf8.encode(
      "HTTP/1.1 100 Continue\r\n\r\nHTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: " +
      body_bytes.length().to_string() +
      "\r\n\r\n",
    ) +
    body_bytes,
  )
  let parsed_resp_interim_obj = @json.parse(
    @pipeline.export_jsonl([resp_interim]),
  ) catch {
    _ => fail("resp interim JSON invalid")
  }
  let resp_interim_obj = match parsed_resp_interim_obj {
    Json::Object(o) => o
    _ => fail("resp interim not object")
  }
  assert_eq(exp_fuzz_json_str(resp_interim_obj, "text"), Some(body_text))
  assert_eq(exp_fuzz_json_int64(resp_interim_obj, "status"), Some(200L))
  let resp_warc_fallback = exp_fuzz_make_response(
    "<urn:uuid:jsonl-resp-fallback>",
    @utf8.encode(
      "HTTP/1.1 200 OK\r\nContent-Length: " +
      body_bytes.length().to_string() +
      "\r\n\r\n",
    ) +
    body_bytes,
    warc_ct="text/plain",
  )
  let parsed_resp_fallback_obj = @json.parse(
    @pipeline.export_jsonl([resp_warc_fallback]),
  ) catch {
    _ => fail("resp fallback JSON invalid")
  }
  let resp_fallback_obj = match parsed_resp_fallback_obj {
    Json::Object(o) => o
    _ => fail("resp fallback not object")
  }
  assert_eq(exp_fuzz_json_str(resp_fallback_obj, "mime"), Some("text/plain"))
  assert_eq(exp_fuzz_json_str(resp_fallback_obj, "text"), Some(body_text))
  let resp_http_wins = exp_fuzz_make_response(
    "<urn:uuid:jsonl-resp-wins>",
    @utf8.encode(
      "HTTP/1.1 200 OK\r\nContent-Type: application/octet-stream\r\nContent-Length: " +
      body_bytes.length().to_string() +
      "\r\n\r\n",
    ) +
    body_bytes,
    warc_ct="text/plain",
  )
  let parsed_resp_wins_obj = @json.parse(
    @pipeline.export_jsonl([resp_http_wins]),
  ) catch {
    _ => fail("resp wins JSON invalid")
  }
  let resp_wins_obj = match parsed_resp_wins_obj {
    Json::Object(o) => o
    _ => fail("resp wins not object")
  }
  assert_eq(
    exp_fuzz_json_str(resp_wins_obj, "mime"),
    Some("application/octet-stream"),
  )
  assert_true(!resp_wins_obj.contains("text"))
  let revisit_rec = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "revisit"),
      ("WARC-Record-ID", "<urn:uuid:jsonl-revisit>"),
      ("WARC-Date", "2026-12-24T00:00:00Z"),
      ("WARC-Target-URI", "https://example.org/jsonl"),
      ("Content-Type", "application/http; msgtype=response"),
      ("Content-Length", "45"),
    ],
    b"HTTP/1.1 304 Not Modified\r\nETag: \"x\"\r\n\r\n",
  )
  let parsed_revisit_obj = @json.parse(@pipeline.export_jsonl([revisit_rec])) catch {
    _ => fail("revisit JSON invalid")
  }
  let revisit_obj = match parsed_revisit_obj {
    Json::Object(o) => o
    _ => fail("revisit not object")
  }
  assert_true(!revisit_obj.contains("text"))
  assert_eq(exp_fuzz_json_int64(revisit_obj, "status"), Some(304L))
}

///|
fn exp_fuzz_strip_mime(ct : String) -> String? {
  let mime = match ct.split_once(";") {
    Some((m, _)) => m.trim().to_owned()
    None => ct.trim().to_owned()
  }
  if mime.is_empty() {
    None
  } else {
    Some(mime.to_lower())
  }
}

///|
fn exp_fuzz_mime_status(rec : @codec.WarcRecord) -> (String?, Int32?) {
  let warc_mime = match rec.header.content_type() {
    Some(ct) => exp_fuzz_strip_mime(ct)
    None => None
  }
  match rec.header.warc_type() {
    Some(@header.Response) | Some(@header.Revisit) =>
      match @http_payload.parse_http_response(rec.payload) {
        Ok(resp) => {
          let mime = match resp.content_type_mime() {
            Some(m) => Some(m)
            None => warc_mime
          }
          (mime, Some(resp.status_code))
        }
        Err(_) => (warc_mime, None)
      }
    _ => (warc_mime, None)
  }
}

///|
fn exp_fuzz_normalize_ts(raw : String) -> String? {
  let s = raw.trim().to_owned()
  match @header.WarcDate::parse(s) {
    Ok(d) => Some(d.to_cdxj_timestamp())
    Err(_) =>
      match @header.WarcDate::parse_cdxj_timestamp(s) {
        Ok(d) => Some(d.to_cdxj_timestamp())
        Err(_) => None
      }
  }
}

///|
fn exp_fuzz_expected_match(
  rec : @codec.WarcRecord,
  filter : @pipeline.ArchiveFilter,
) -> Bool {
  match filter.warc_types {
    Some(allowed) => {
      let wt = match rec.header.warc_type() {
        Some(t) => t
        None => return false
      }
      if !allowed.contains(wt) {
        return false
      }
    }
    None => ()
  }
  match filter.surt_prefix {
    Some(prefix) => {
      let uri = match rec.header.target_uri() {
        Some(u) => u
        None => return false
      }
      let key = match @surt.to_surt(uri) {
        Ok(k) => k
        Err(_) => return false
      }
      if !key.has_prefix(prefix) {
        return false
      }
    }
    None => ()
  }
  let (mime_opt, status_opt) = exp_fuzz_mime_status(rec)
  match filter.mime_prefix {
    Some(mp) => {
      let target = mp.trim().to_owned().to_lower()
      match mime_opt {
        Some(m) => if !m.has_prefix(target) { return false }
        None => return false
      }
    }
    None => ()
  }
  if filter.status_min is Some(_) || filter.status_max is Some(_) {
    let st = match status_opt {
      Some(v) => v
      None => return false
    }
    match filter.status_min {
      Some(lo) => if st < lo { return false }
      None => ()
    }
    match filter.status_max {
      Some(hi) => if st > hi { return false }
      None => ()
    }
  }
  if filter.date_from is Some(_) || filter.date_to is Some(_) {
    let ts = match rec.header.warc_date() {
      Some(d) =>
        match exp_fuzz_normalize_ts(d) {
          Some(v) => v
          None => return false
        }
      None => return false
    }
    match filter.date_from {
      Some(df) =>
        match exp_fuzz_normalize_ts(df) {
          Some(lo) => if ts.lexical_compare(lo) < 0 { return false }
          None => return false
        }
      None => ()
    }
    match filter.date_to {
      Some(dt) =>
        match exp_fuzz_normalize_ts(dt) {
          Some(hi) => if ts.lexical_compare(hi) > 0 { return false }
          None => return false
        }
      None => ()
    }
  }
  true
}

///|
test "filter fuzz: matches_filter/filter_records/extract_subset parity and invariants" {
  let st : Array[UInt64] = [0x2468ace013579bdfUL]
  let recs : Array[@codec.WarcRecord] = []
  for idx in 0..<80 {
    recs.push(exp_fuzz_make_record(st, idx))
  }
  let all = @pipeline.ArchiveFilter::all()
  for rec in recs {
    assert_true(@pipeline.matches_filter(rec, all))
  }
  assert_eq(@pipeline.filter_records(recs, all), recs)
  let none_types = @pipeline.ArchiveFilter::new(warc_types=[])
  for rec in recs {
    assert_false(@pipeline.matches_filter(rec, none_types))
  }
  assert_eq(@pipeline.filter_records(recs, none_types).length(), 0)
  let inverted = @pipeline.ArchiveFilter::new(status_min=500, status_max=200)
  for rec in recs {
    assert_false(@pipeline.matches_filter(rec, inverted))
  }
  let bad_dates : Array[String] = [
    "not-a-date", "2026-02-30T00:00:00Z", "20269999999999",
  ]
  for bad in bad_dates {
    let f = @pipeline.ArchiveFilter::new(date_from=bad)
    let g = @pipeline.ArchiveFilter::new(date_to=bad)
    for rec in recs {
      assert_false(@pipeline.matches_filter(rec, f))
      assert_false(@pipeline.matches_filter(rec, g))
    }
  }
  let warc_type_choices : Array[@header.WarcType] = [
    @header.Response,
    @header.Resource,
    @header.Revisit,
    @header.Conversion,
    @header.Request,
    @header.WarcInfo,
    @header.Metadata,
    @header.Continuation,
  ]
  let surt_prefixes : Array[String] = [
    "org,example)", "org,example,", "com,", "org,", "dns:", "mailto:", "", "nonexistent",
  ]
  let mime_prefixes : Array[String] = [
    "text/", "TEXT/", "application/json", "application/", "image/", "", "warc/revisit",
    "text/html",
  ]
  let status_vals : Array[Int32] = [
    -1, 0, 100, 200, 204, 299, 300, 302, 399, 400, 404, 499, 500, 600,
  ]
  let date_vals : Array[String] = [
    "2026-12-24T00:00:00Z", "20261224000000", "2026-12-24T12:00:00Z", "2026-12-25T00:00:00Z",
    "2026-02-30T00:00:00Z", "not-a-date", "",
  ]
  for case_idx in 0..<60 {
    let warc_types : Array[@header.WarcType]? = if exp_fuzz_pick(st, 3) == 0 {
      None
    } else {
      let arr : Array[@header.WarcType] = []
      let n = exp_fuzz_pick(st, 4)
      for _ in 0..<n {
        arr.push(
          warc_type_choices[exp_fuzz_pick(st, warc_type_choices.length())],
        )
      }
      Some(arr)
    }
    let surt_prefix : String? = if exp_fuzz_pick(st, 3) == 0 {
      None
    } else {
      Some(surt_prefixes[exp_fuzz_pick(st, surt_prefixes.length())])
    }
    let mime_prefix : String? = if exp_fuzz_pick(st, 3) == 0 {
      None
    } else {
      Some(mime_prefixes[exp_fuzz_pick(st, mime_prefixes.length())])
    }
    let status_min : Int32? = if exp_fuzz_pick(st, 3) == 0 {
      None
    } else {
      Some(status_vals[exp_fuzz_pick(st, status_vals.length())])
    }
    let status_max : Int32? = if exp_fuzz_pick(st, 3) == 0 {
      None
    } else {
      Some(status_vals[exp_fuzz_pick(st, status_vals.length())])
    }
    let date_from : String? = if exp_fuzz_pick(st, 3) == 0 {
      None
    } else {
      Some(date_vals[exp_fuzz_pick(st, date_vals.length())])
    }
    let date_to : String? = if exp_fuzz_pick(st, 3) == 0 {
      None
    } else {
      Some(date_vals[exp_fuzz_pick(st, date_vals.length())])
    }
    let filter = @pipeline.ArchiveFilter::new(
      warc_types?,
      surt_prefix?,
      mime_prefix?,
      status_min?,
      status_max?,
      date_from?,
      date_to?,
    )
    let expected : Array[@codec.WarcRecord] = []
    for rec in recs {
      let m = exp_fuzz_expected_match(rec, filter)
      assert_eq(@pipeline.matches_filter(rec, filter), m)
      if m {
        expected.push(rec)
      }
    }
    let filtered = @pipeline.filter_records(recs, filter)
    assert_eq(filtered.length(), expected.length())
    for i in 0..<expected.length() {
      assert_eq(filtered[i], expected[i])
    }
    let with_wi : Array[@codec.WarcRecord] = []
    for rec in recs {
      if rec.header.warc_type() == Some(@header.WarcInfo) ||
        exp_fuzz_expected_match(rec, filter) {
        with_wi.push(rec)
      }
    }
    let filtered_wi = @pipeline.filter_records(
      recs,
      filter,
      include_warcinfo=true,
    )
    assert_eq(filtered_wi.length(), with_wi.length())
    for i in 0..<with_wi.length() {
      assert_eq(filtered_wi[i], with_wi[i])
    }
    for include_wi in [false, true] {
      let expected_subset = if include_wi { with_wi } else { expected }
      let wire = @pipeline.extract_subset(
        recs,
        filter,
        include_warcinfo=include_wi,
      )
      let parsed = match @codec.parse_all(wire) {
        Ok(p) => p
        Err(e) =>
          fail(
            "extract_subset parse failed case=\{case_idx} include_wi=\{include_wi}: \{Debug::to_repr(e)}",
          )
      }
      assert_eq(parsed.length(), expected_subset.length())
      let mut expected_offset = 0L
      for i in 0..<parsed.length() {
        let p = parsed[i]
        let e = expected_subset[i]
        assert_eq(p.offset, expected_offset)
        expected_offset = expected_offset + p.record_length
        assert_eq(p.payload, e.payload)
        assert_eq(p.header.record_id(), e.header.record_id())
        assert_eq(p.header.warc_type(), e.header.warc_type())
        assert_eq(p.header.target_uri(), e.header.target_uri())
        assert_eq(p.header.warc_date(), e.header.warc_date())
      }
      assert_eq(expected_offset, wire.length().to_int64())
    }
  }
  // empty subset and all-records subset
  let empty_wire = @pipeline.extract_subset(
    recs,
    @pipeline.ArchiveFilter::new(warc_types=[]),
    include_warcinfo=false,
  )
  assert_eq(empty_wire, b"")
  let empty_parsed = @codec.parse_all(empty_wire).unwrap()
  assert_eq(empty_parsed.length(), 0)
  let all_wire = @pipeline.extract_subset(recs, all, include_warcinfo=false)
  let all_parsed = @codec.parse_all(all_wire).unwrap()
  assert_eq(all_parsed.length(), recs.length())
  for i in 0..<recs.length() {
    assert_eq(all_parsed[i].payload, recs[i].payload)
    assert_eq(all_parsed[i].header.record_id(), recs[i].header.record_id())
  }
  // deterministic filter checks
  let wi = @codec.build_warcinfo(
    record_id="<urn:uuid:filter-wi>",
    date="2026-12-24T00:00:00Z",
    b"software: fuzz\r\n",
  )
  let resp = exp_fuzz_make_response(
    "<urn:uuid:filter-resp>", b"HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: 2\r\n\r\nhi",
  )
  let res = @codec.build_resource(
    record_id="<urn:uuid:filter-res>",
    date="2026-12-24T01:00:00Z",
    target_uri="https://example.org/data.json",
    content_type="application/json",
    b"{}",
  )
  let mixed : Array[@codec.WarcRecord] = [wi, resp, res]
  let only_resp = @pipeline.filter_records(
    mixed,
    @pipeline.ArchiveFilter::new(warc_types=[@header.Response]),
  )
  assert_eq(only_resp.length(), 1)
  assert_eq(only_resp[0].header.record_id(), Some("<urn:uuid:filter-resp>"))
  let with_wi = @pipeline.filter_records(
    mixed,
    @pipeline.ArchiveFilter::new(warc_types=[@header.Response]),
    include_warcinfo=true,
  )
  assert_eq(with_wi.length(), 2)
  assert_eq(with_wi[0].header.warc_type(), Some(@header.WarcInfo))
  let by_mime = @pipeline.filter_records(
    mixed,
    @pipeline.ArchiveFilter::new(mime_prefix="TEXT/HTML"),
  )
  assert_eq(by_mime.length(), 1)
  assert_eq(by_mime[0].header.record_id(), Some("<urn:uuid:filter-resp>"))
  let by_status = @pipeline.filter_records(
    mixed,
    @pipeline.ArchiveFilter::new(status_min=200, status_max=299),
  )
  assert_eq(by_status.length(), 1)
  assert_eq(by_status[0].header.record_id(), Some("<urn:uuid:filter-resp>"))
  let by_date = @pipeline.filter_records(
    mixed,
    @pipeline.ArchiveFilter::new(
      date_from="2026-12-24T00:30:00Z",
      date_to="20261224020000",
    ),
  )
  assert_eq(by_date.length(), 1)
  assert_eq(by_date[0].header.record_id(), Some("<urn:uuid:filter-res>"))
  let by_surt = @pipeline.filter_records(
    mixed,
    @pipeline.ArchiveFilter::new(surt_prefix="org,example)/data.json"),
  )
  assert_eq(by_surt.length(), 1)
  assert_eq(by_surt[0].header.record_id(), Some("<urn:uuid:filter-res>"))
}
