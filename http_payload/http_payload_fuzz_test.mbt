///|
fn http_next(state : UInt64) -> UInt64 {
  state * 6364136223846793005UL + 1442695040888963407UL
}

///|
fn http_pick(state : UInt64, n : Int32) -> Int32 {
  let _ = if n <= 0 { return 0 } else { () }
  ((state >> 33) & 0x7fffffffUL).to_int() % n
}

///|
fn http_byte(state : UInt64) -> Byte {
  ((state >> 32) & 0xffUL).to_int().to_byte()
}

///|
fn http_bytes(seed : UInt64, max_len : Int32) -> Bytes {
  let mut state = seed
  state = http_next(state)
  let len = http_pick(state, max_len + 1)
  let buf = @buffer.Buffer(capacity=len)
  for _ in 0..<len {
    state = http_next(state)
    buf.write_byte(http_byte(state))
  }
  buf.to_bytes()
}

///|
fn http_ascii(seed : UInt64, max_len : Int32, charset : String) -> String {
  let mut state = seed
  state = http_next(state)
  let (len, chars) = (http_pick(state, max_len + 1), charset.to_array())
  let sb = StringBuilder()
  for _ in 0..<len {
    state = http_next(state)
    sb.write_char(chars[http_pick(state, chars.length())])
  }
  sb.to_string()
}

///|
fn http_tchar(c : Int32) -> Bool {
  (c >= 48 && c <= 57) ||
  (c >= 65 && c <= 90) ||
  (c >= 97 && c <= 122) ||
  "!#$%&'*+-.^_`|~".contains_char(c.to_char().unwrap())
}

///|
fn http_headers_ok(headers : Array[(String, String)]) -> Bool {
  headers.all(fn(pair) {
    let (name, value) = pair
    name.length() > 0 &&
    name.to_array().all(fn(ch) { http_tchar(ch.to_int()) }) &&
    value.to_array().all(fn(ch) { ch != '\r' && ch != '\n' })
  })
}

///|
fn http_bodiless(status : Int32) -> Bool {
  status == 204 || status == 304 || (status >= 100 && status < 200)
}

///|
fn http_chunked(
  chunks : Array[Bytes],
  trailers : Array[String],
  ext : String,
) -> Bytes {
  let buf = @buffer.Buffer()
  for chunk in chunks {
    let hex = chunk.length().to_string(radix=16)
    buf.write_bytesview(@utf8.encode(hex)[:])
    let _ = if !ext.is_empty() {
      buf.write_bytesview(@utf8.encode(";" + ext)[:])
    } else {
      ()
    }
    buf.write_bytesview(b"\r\n")
    buf.write_bytesview(chunk[:])
    buf.write_bytesview(b"\r\n")
  }
  buf.write_bytesview(b"0\r\n")
  for tr in trailers {
    buf.write_bytesview(@utf8.encode(tr)[:])
    buf.write_bytesview(b"\r\n")
  }
  buf.write_bytesview(b"\r\n")
  buf.to_bytes()
}

///|
fn http_build(
  start : String,
  headers : Array[(String, String)],
  body : Bytes,
  eol : String,
) -> Bytes {
  let hs = headers.map(fn(p) { p.0 + ": " + p.1 + eol }).join("")
  @utf8.encode(start + eol + hs + eol) + body
}

///|
test "http_payload fuzz: random bytes never panic and parsed responses preserve framing invariants" {
  let parse = @http_payload.parse_http_response
  let parse_req = @http_payload.parse_http_request
  let extract = @http_payload.extract_entity_body
  let extract_req = @http_payload.extract_request_entity_body
  let decode = @http_payload.decode_chunked
  let mut state = 0x0123456789abcdefUL
  for _ in 0..<800 {
    state = http_next(state)
    let raw = http_bytes(state, 80)
    if parse(raw) is Ok(resp) {
      assert_true(resp.status_code >= 100 && resp.status_code <= 599)
      assert_true(resp.version.has_prefix("HTTP/"))
      assert_true(http_headers_ok(resp.headers))
      if resp.content_type_mime() is Some(m) {
        assert_true(m.length() > 0)
        assert_false(m.contains(";"))
        assert_eq(m, m.to_lower())
      }
      let entity = extract(resp)
      if http_bodiless(resp.status_code) {
        assert_eq(entity, Ok(b""))
      } else if entity is Ok(body) {
        assert_true(body.length() <= resp.body.length())
        if resp.is_chunked() {
          assert_eq(decode(resp.body), Ok(body))
        } else {
          assert_true(
            resp.body.length() >= body.length() &&
            resp.body[0:body.length()] == body,
          )
        }
      }
    }
    if parse_req(raw) is Ok(req) {
      assert_true(req.method_name.length() > 0 && req.target.length() > 0)
      assert_true(req.version.has_prefix("HTTP/"))
      assert_true(http_headers_ok(req.headers))
      if extract_req(req) is Ok(body) {
        assert_true(body.length() <= req.body.length())
        if req.is_chunked() {
          assert_eq(decode(req.body), Ok(body))
        } else {
          assert_true(
            req.body.length() >= body.length() &&
            req.body[0:body.length()] == body,
          )
        }
      }
    }
    if decode(raw) is Ok(decoded) {
      assert_true(decoded.length() <= raw.length())
    }
  }
}

///|
test "http_payload fuzz: structured responses and requests round-trip across framing modes and line endings" {
  let parse = @http_payload.parse_http_response
  let parse_req = @http_payload.parse_http_request
  let extract = @http_payload.extract_entity_body
  let extract_req = @http_payload.extract_request_entity_body
  let mut state = 0xfedcba9876543210UL
  let eols = ["\r\n", "\n"]
  for i in 0..<300 {
    state = http_next(state)
    let eol = eols[http_pick(state, 2)]
    state = http_next(state)
    let status_kind = http_pick(state, 6)
    let status = match status_kind {
      0 => 204
      1 => 304
      2 => 100 + http_pick(state, 100)
      3 => 200 + http_pick(state, 100)
      4 => 300 + http_pick(state, 100)
      _ => 400 + http_pick(state, 200)
    }
    state = http_next(state)
    let body_len = http_pick(state, 40)
    let body = http_bytes(state, body_len)
    let safe_body = if status >= 100 &&
      status < 200 &&
      body.has_prefix(b"HTTP/") {
      b"not-http"
    } else {
      body
    }
    state = http_next(state)
    let framing = http_pick(state, 5)
    let headers : Array[(String, String)] = [
      ("Content-Type", "text/plain; charset=utf-8"),
      ("X-Fuzz", "value-\{i.to_string()}"),
    ]
    let expected_entity = safe_body
    if framing == 0 {
      let chunks : Array[Bytes] = []
      let mut remaining = safe_body.length()
      let mut pos = 0
      while remaining > 0 {
        state = http_next(state)
        let take = 1 + http_pick(state, remaining)
        chunks.push(safe_body[pos:pos + take].to_owned())
        pos = pos + take
        remaining = remaining - take
      }
      let ext = ["ext=1", ""][(state & 1UL).to_int()]
      let trailers : Array[String] = [["X-Trailer: done"], []][((state & 2UL) >>
        1).to_int()]
      let encoded = http_chunked(chunks, trailers, ext)
      headers.push(("Transfer-Encoding", "chunked"))
      let raw = http_build("HTTP/1.1 \{status} OK", headers, encoded, eol)
      let resp = parse(raw).unwrap()
      assert_eq((resp.status_code, resp.is_chunked()), (status, true))
      let expected = if http_bodiless(status) { b"" } else { expected_entity }
      assert_eq(extract(resp), Ok(expected))
    } else if framing == 1 {
      state = http_next(state)
      let cl_kind = http_pick(state, 3)
      let cl = if cl_kind == 0 {
        safe_body.length()
      } else if cl_kind == 1 {
        safe_body.length() + 1 + http_pick(state, 5)
      } else if safe_body.length() == 0 {
        0
      } else {
        http_pick(state, safe_body.length())
      }
      headers.push(("Content-Length", cl.to_string()))
      let raw = http_build("HTTP/1.1 \{status} OK", headers, safe_body, eol)
      let resp = parse(raw).unwrap()
      assert_eq(resp.status_code, status)
      let expected = if http_bodiless(status) {
        b""
      } else if safe_body.length() > cl {
        safe_body[0:cl].to_owned()
      } else {
        safe_body
      }
      assert_eq(extract(resp), Ok(expected))
    } else if framing == 2 {
      headers.push(("Transfer-Encoding", "gzip"))
      headers.push(("Content-Length", "1"))
      let raw = http_build("HTTP/1.1 \{status} OK", headers, safe_body, eol)
      let resp = parse(raw).unwrap()
      assert_false(resp.is_chunked())
      let expected = if http_bodiless(status) { b"" } else { safe_body }
      assert_eq(extract(resp), Ok(expected))
    } else if framing == 3 {
      headers.push(("Content-Length", "not-a-number"))
      let raw = http_build("HTTP/1.1 \{status} OK", headers, safe_body, eol)
      let resp = parse(raw).unwrap()
      if http_bodiless(status) {
        assert_eq(extract(resp), Ok(b""))
      } else {
        assert_true(extract(resp) is Err(@http_payload.InvalidHeaderLine(_)))
      }
    } else {
      let raw = http_build("HTTP/1.1 \{status} OK", headers, safe_body, eol)
      let resp = parse(raw).unwrap()
      let expected = if http_bodiless(status) { b"" } else { safe_body }
      assert_eq(extract(resp), Ok(expected))
    }
  }
  for i in 0..<150 {
    state = http_next(state)
    let eol = eols[http_pick(state, 2)]
    state = http_next(state)
    let body = http_bytes(state, http_pick(state, 32))
    state = http_next(state)
    let framing = http_pick(state, 4)
    let headers : Array[(String, String)] = [
      ("Host", "example.org"),
      ("X-Req", i.to_string()),
    ]
    if framing == 0 {
      let chunks : Array[Bytes] = []
      let mut pos = 0
      while pos < body.length() {
        state = http_next(state)
        let take = 1 + http_pick(state, body.length() - pos)
        chunks.push(body[pos:pos + take].to_owned())
        pos = pos + take
      }
      let encoded = http_chunked(chunks, [], "")
      headers.push(("Transfer-Encoding", "chunked"))
      let raw = http_build("POST /submit HTTP/1.1", headers, encoded, eol)
      let req = parse_req(raw).unwrap()
      assert_true(req.is_chunked())
      assert_eq(extract_req(req), Ok(body))
    } else if framing == 1 {
      headers.push(("Content-Length", body.length().to_string()))
      let raw = http_build("POST /submit HTTP/1.1", headers, body, eol)
      let req = parse_req(raw).unwrap()
      assert_eq(extract_req(req), Ok(body))
    } else if framing == 2 {
      headers.push(("Transfer-Encoding", "gzip"))
      let raw = http_build("POST /submit HTTP/1.1", headers, body, eol)
      let req = parse_req(raw).unwrap()
      assert_true(extract_req(req) is Err(@http_payload.InvalidHeaderLine(_)))
    } else {
      let raw = http_build("GET / HTTP/1.1", headers, body, eol)
      let req = parse_req(raw).unwrap()
      assert_eq(extract_req(req), Ok(body))
    }
  }
}

///|
test "http_payload fuzz: chunked encoder/decoder round-trips random chunk layouts and rejects mutations" {
  let decode = @http_payload.decode_chunked
  let mut state = 0x55aa55aa12345678UL
  for _ in 0..<250 {
    state = http_next(state)
    let n_chunks = http_pick(state, 6)
    let chunks : Array[Bytes] = []
    let expected_buf = @buffer.Buffer()
    for _ in 0..<n_chunks {
      state = http_next(state)
      let chunk = http_bytes(state, http_pick(state, 24))
      if chunk.length() > 0 {
        chunks.push(chunk)
        expected_buf.write_bytesview(chunk[:])
      }
    }
    state = http_next(state)
    let ext = ["a=b", ""][(state & 1UL).to_int()]
    state = http_next(state)
    let trailers : Array[String] = [["X-A: 1", "X-B: 2"], []][(state & 1UL).to_int()]
    let encoded = http_chunked(chunks, trailers, ext)
    assert_eq(decode(encoded), Ok(expected_buf.to_bytes()))
    for _ in 0..<8 {
      state = http_next(state)
      if encoded.length() > 0 {
        let idx = http_pick(state, encoded.length())
        state = http_next(state)
        let replacement = http_byte(state)
        let mutated = Bytes::makei(encoded.length(), fn(j) {
          if j == idx {
            replacement
          } else {
            encoded[j]
          }
        })
        if decode(mutated) is Ok(decoded) {
          assert_true(decoded.length() <= mutated.length())
        }
      }
    }
  }
}

///|
test "http_payload fuzz: header block mutations preserve parser safety and header invariants" {
  let parse = @http_payload.parse_http_response
  let parse_req = @http_payload.parse_http_request
  let header_chars = "abcXYZ019-_:; \t\r\n\u0000\u007f\"'(),/\\"
  let mut state = 0x9988776655443322UL
  for _ in 0..<500 {
    state = http_next(state)
    let start = ["HTTP/1.1 200 OK", "GET /path HTTP/1.1"][(state & 1UL).to_int()]
    state = http_next(state)
    let (n_lines, sb) = (http_pick(state, 5), StringBuilder())
    sb.write_string(start)
    sb.write_string("\r\n")
    for _ in 0..<n_lines {
      state = http_next(state)
      sb.write_string(http_ascii(state, 20, header_chars))
      sb.write_string("\r\n")
    }
    sb.write_string("\r\n")
    state = http_next(state)
    let body = http_bytes(state, 16)
    let raw = @utf8.encode(sb.to_string()) + body
    if parse(raw) is Ok(resp) {
      assert_true(http_headers_ok(resp.headers))
      assert_true(resp.status_code >= 100 && resp.status_code <= 599)
      ignore(@http_payload.extract_entity_body(resp))
    }
    if parse_req(raw) is Ok(req) {
      assert_true(http_headers_ok(req.headers))
      ignore(@http_payload.extract_request_entity_body(req))
    }
  }
}
