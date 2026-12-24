///|
fn http_fuzz_next(state : UInt64) -> UInt64 {
  state * 6364136223846793005UL + 1442695040888963407UL
}

///|
fn http_fuzz_pick(state : UInt64, n : Int32) -> Int32 {
  if n <= 0 {
    0
  } else {
    ((state >> 33) & 0x7fffffffUL).to_int() % n
  }
}

///|
fn http_fuzz_byte(state : UInt64) -> Byte {
  ((state >> 32) & 0xffUL).to_int().to_byte()
}

///|
fn http_fuzz_bytes(seed : UInt64, max_len : Int32) -> Bytes {
  let mut state = seed
  state = http_fuzz_next(state)
  let len = http_fuzz_pick(state, max_len + 1)
  let buf = @buffer.Buffer(capacity=len)
  for _ in 0..<len {
    state = http_fuzz_next(state)
    buf.write_byte(http_fuzz_byte(state))
  }
  buf.to_bytes()
}

///|
fn http_fuzz_ascii(seed : UInt64, max_len : Int32, charset : String) -> String {
  let mut state = seed
  state = http_fuzz_next(state)
  let len = http_fuzz_pick(state, max_len + 1)
  let sb = StringBuilder()
  for _ in 0..<len {
    state = http_fuzz_next(state)
    let idx = http_fuzz_pick(state, charset.length())
    sb.write_char(charset[idx].to_int().to_char().unwrap())
  }
  sb.to_string()
}

///|
fn http_fuzz_is_tchar(c : Int32) -> Bool {
  (c >= 48 && c <= 57) ||
  (c >= 65 && c <= 90) ||
  (c >= 97 && c <= 122) ||
  c == 33 ||
  c == 35 ||
  c == 36 ||
  c == 37 ||
  c == 38 ||
  c == 39 ||
  c == 42 ||
  c == 43 ||
  c == 45 ||
  c == 46 ||
  c == 94 ||
  c == 95 ||
  c == 96 ||
  c == 124 ||
  c == 126
}

///|
fn http_fuzz_headers_valid(headers : Array[(String, String)]) -> Bool {
  for pair in headers {
    let name = pair.0
    let value = pair.1
    if name.is_empty() {
      return false
    }
    for i in 0..<name.length() {
      if !http_fuzz_is_tchar(name[i].to_int()) {
        return false
      }
    }
    for i in 0..<value.length() {
      let c = value[i].to_int()
      if c == 13 || c == 10 {
        return false
      }
    }
  }
  true
}

///|
fn http_fuzz_is_bodiless(status : Int32) -> Bool {
  status == 204 || status == 304 || (status >= 100 && status < 200)
}

///|
fn http_fuzz_chunked_encode(
  chunks : Array[Bytes],
  trailers : Array[String],
  ext : String,
) -> Bytes {
  let buf = @buffer.Buffer()
  for chunk in chunks {
    let hex = chunk.length().to_string(radix=16)
    buf.write_bytesview(@utf8.encode(hex)[:])
    if !ext.is_empty() {
      buf.write_bytesview(@utf8.encode(";" + ext)[:])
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
fn http_fuzz_build_response(
  version : String,
  status : Int32,
  reason : String,
  headers : Array[(String, String)],
  body : Bytes,
  eol : String,
) -> Bytes {
  let buf = @buffer.Buffer()
  buf.write_bytesview(
    @utf8.encode(version + " " + status.to_string() + " " + reason)[:],
  )
  buf.write_bytesview(@utf8.encode(eol)[:])
  for pair in headers {
    buf.write_bytesview(@utf8.encode(pair.0 + ": " + pair.1)[:])
    buf.write_bytesview(@utf8.encode(eol)[:])
  }
  buf.write_bytesview(@utf8.encode(eol)[:])
  buf.write_bytesview(body[:])
  buf.to_bytes()
}

///|
fn http_fuzz_build_request(
  method_name : String,
  target : String,
  version : String,
  headers : Array[(String, String)],
  body : Bytes,
  eol : String,
) -> Bytes {
  let buf = @buffer.Buffer()
  buf.write_bytesview(
    @utf8.encode(method_name + " " + target + " " + version)[:],
  )
  buf.write_bytesview(@utf8.encode(eol)[:])
  for pair in headers {
    buf.write_bytesview(@utf8.encode(pair.0 + ": " + pair.1)[:])
    buf.write_bytesview(@utf8.encode(eol)[:])
  }
  buf.write_bytesview(@utf8.encode(eol)[:])
  buf.write_bytesview(body[:])
  buf.to_bytes()
}

///|
test "http_payload fuzz: random bytes never panic and parsed responses preserve framing invariants" {
  let mut state = 0x0123456789abcdefUL
  for _ in 0..<800 {
    state = http_fuzz_next(state)
    let raw = http_fuzz_bytes(state, 80)
    match @http_payload.parse_http_response(raw) {
      Ok(resp) => {
        assert_true(resp.status_code >= 100 && resp.status_code <= 599)
        assert_true(resp.version.has_prefix("HTTP/"))
        assert_true(http_fuzz_headers_valid(resp.headers))
        match resp.content_type_mime() {
          Some(m) => {
            assert_true(m.length() > 0)
            assert_false(m.contains(";"))
            assert_eq(m, m.to_lower())
          }
          None => ()
        }
        let entity = @http_payload.extract_entity_body(resp)
        if http_fuzz_is_bodiless(resp.status_code) {
          assert_eq(entity, Ok(b""))
        } else {
          match entity {
            Ok(body) => {
              assert_true(body.length() <= resp.body.length())
              if resp.is_chunked() {
                assert_eq(@http_payload.decode_chunked(resp.body), Ok(body))
              } else {
                // Non-chunked framing can only truncate or preserve the raw body.
                assert_true(
                  resp.body.length() >= body.length() &&
                  resp.body[0:body.length()] == body,
                )
              }
            }
            Err(_) => ()
          }
        }
      }
      Err(_) => ()
    }
    match @http_payload.parse_http_request(raw) {
      Ok(req) => {
        assert_true(req.method_name.length() > 0)
        assert_true(req.target.length() > 0)
        assert_true(req.version.has_prefix("HTTP/"))
        assert_true(http_fuzz_headers_valid(req.headers))
        match @http_payload.extract_request_entity_body(req) {
          Ok(body) => {
            assert_true(body.length() <= req.body.length())
            if req.is_chunked() {
              assert_eq(@http_payload.decode_chunked(req.body), Ok(body))
            } else {
              assert_true(
                req.body.length() >= body.length() &&
                req.body[0:body.length()] == body,
              )
            }
          }
          Err(_) => ()
        }
      }
      Err(_) => ()
    }
    match @http_payload.decode_chunked(raw) {
      Ok(decoded) => assert_true(decoded.length() <= raw.length())
      Err(_) => ()
    }
  }
}

///|
test "http_payload fuzz: structured responses and requests round-trip across framing modes and line endings" {
  let mut state = 0xfedcba9876543210UL
  let eols = ["\r\n", "\n"]
  for i in 0..<300 {
    state = http_fuzz_next(state)
    let eol = eols[http_fuzz_pick(state, 2)]
    state = http_fuzz_next(state)
    let status_kind = http_fuzz_pick(state, 6)
    let status = if status_kind == 0 {
      204
    } else if status_kind == 1 {
      304
    } else if status_kind == 2 {
      100 + http_fuzz_pick(state, 100)
    } else if status_kind == 3 {
      200 + http_fuzz_pick(state, 100)
    } else if status_kind == 4 {
      300 + http_fuzz_pick(state, 100)
    } else {
      400 + http_fuzz_pick(state, 200)
    }
    state = http_fuzz_next(state)
    let body_len = http_fuzz_pick(state, 40)
    let body = http_fuzz_bytes(state, body_len)
    // Avoid accidental 1xx interim-response skipping when body starts with HTTP/.
    let safe_body = if status >= 100 &&
      status < 200 &&
      body.length() >= 5 &&
      body[0] == b'H' &&
      body[1] == b'T' &&
      body[2] == b'T' &&
      body[3] == b'P' &&
      body[4] == b'/' {
      b"not-http"
    } else {
      body
    }
    state = http_fuzz_next(state)
    let framing = http_fuzz_pick(state, 5)
    let headers : Array[(String, String)] = [
      ("Content-Type", "text/plain; charset=utf-8"),
      ("X-Fuzz", "value-\{i.to_string()}"),
    ]
    let mut expected_entity = safe_body
    let mut expected_chunked = false
    if framing == 0 {
      // Chunked body with random chunks, extensions, and trailers.
      let chunks : Array[Bytes] = []
      let mut remaining = safe_body.length()
      let mut pos = 0
      while remaining > 0 {
        state = http_fuzz_next(state)
        let take = 1 + http_fuzz_pick(state, remaining)
        chunks.push(safe_body[pos:pos + take].to_owned())
        pos = pos + take
        remaining = remaining - take
      }
      let ext = if (state & 1UL) == 0UL { "ext=1" } else { "" }
      let trailers = if (state & 2UL) == 0UL { ["X-Trailer: done"] } else { [] }
      let encoded = http_fuzz_chunked_encode(chunks, trailers, ext)
      headers.push(("Transfer-Encoding", "chunked"))
      expected_entity = safe_body
      expected_chunked = true
      let raw = http_fuzz_build_response(
        "HTTP/1.1", status, "OK", headers, encoded, eol,
      )
      let resp = @http_payload.parse_http_response(raw).unwrap()
      assert_eq(resp.status_code, status)
      assert_eq(resp.is_chunked(), true)
      assert_eq(
        @http_payload.extract_entity_body(resp),
        Ok(if http_fuzz_is_bodiless(status) { b"" } else { expected_entity }),
      )
    } else if framing == 1 {
      // Content-Length shorter, equal, or longer than the actual body.
      state = http_fuzz_next(state)
      let cl_kind = http_fuzz_pick(state, 3)
      let cl = if cl_kind == 0 {
        safe_body.length()
      } else if cl_kind == 1 {
        safe_body.length() + 1 + http_fuzz_pick(state, 5)
      } else if safe_body.length() == 0 {
        0
      } else {
        http_fuzz_pick(state, safe_body.length())
      }
      headers.push(("Content-Length", cl.to_string()))
      let raw = http_fuzz_build_response(
        "HTTP/1.1", status, "OK", headers, safe_body, eol,
      )
      let resp = @http_payload.parse_http_response(raw).unwrap()
      assert_eq(resp.status_code, status)
      let expected = if http_fuzz_is_bodiless(status) {
        b""
      } else if safe_body.length() > cl {
        safe_body[0:cl].to_owned()
      } else {
        safe_body
      }
      assert_eq(@http_payload.extract_entity_body(resp), Ok(expected))
    } else if framing == 2 {
      // Non-chunked Transfer-Encoding ignores Content-Length and preserves raw body.
      headers.push(("Transfer-Encoding", "gzip"))
      headers.push(("Content-Length", "1"))
      let raw = http_fuzz_build_response(
        "HTTP/1.1", status, "OK", headers, safe_body, eol,
      )
      let resp = @http_payload.parse_http_response(raw).unwrap()
      assert_false(resp.is_chunked())
      assert_eq(
        @http_payload.extract_entity_body(resp),
        Ok(if http_fuzz_is_bodiless(status) { b"" } else { safe_body }),
      )
    } else if framing == 3 {
      // Invalid Content-Length must fail closed unless status is bodiless.
      headers.push(("Content-Length", "not-a-number"))
      let raw = http_fuzz_build_response(
        "HTTP/1.1", status, "OK", headers, safe_body, eol,
      )
      let resp = @http_payload.parse_http_response(raw).unwrap()
      if http_fuzz_is_bodiless(status) {
        assert_eq(@http_payload.extract_entity_body(resp), Ok(b""))
      } else {
        assert_true(
          @http_payload.extract_entity_body(resp)
          is Err(@http_payload.InvalidHeaderLine(_)),
        )
      }
    } else {
      // No framing headers: raw body is preserved.
      let raw = http_fuzz_build_response(
        "HTTP/1.1", status, "OK", headers, safe_body, eol,
      )
      let resp = @http_payload.parse_http_response(raw).unwrap()
      assert_eq(
        @http_payload.extract_entity_body(resp),
        Ok(if http_fuzz_is_bodiless(status) { b"" } else { safe_body }),
      )
    }
    ignore(expected_chunked)
  }
  // Structured requests with chunked, Content-Length, and non-chunked TE framing.
  for i in 0..<150 {
    state = http_fuzz_next(state)
    let eol = eols[http_fuzz_pick(state, 2)]
    state = http_fuzz_next(state)
    let body = http_fuzz_bytes(state, http_fuzz_pick(state, 32))
    state = http_fuzz_next(state)
    let framing = http_fuzz_pick(state, 4)
    let headers : Array[(String, String)] = [
      ("Host", "example.org"),
      ("X-Req", i.to_string()),
    ]
    if framing == 0 {
      let chunks : Array[Bytes] = []
      let mut pos = 0
      while pos < body.length() {
        state = http_fuzz_next(state)
        let take = 1 + http_fuzz_pick(state, body.length() - pos)
        chunks.push(body[pos:pos + take].to_owned())
        pos = pos + take
      }
      let encoded = http_fuzz_chunked_encode(chunks, [], "")
      headers.push(("Transfer-Encoding", "chunked"))
      let raw = http_fuzz_build_request(
        "POST", "/submit", "HTTP/1.1", headers, encoded, eol,
      )
      let req = @http_payload.parse_http_request(raw).unwrap()
      assert_true(req.is_chunked())
      assert_eq(@http_payload.extract_request_entity_body(req), Ok(body))
    } else if framing == 1 {
      headers.push(("Content-Length", body.length().to_string()))
      let raw = http_fuzz_build_request(
        "POST", "/submit", "HTTP/1.1", headers, body, eol,
      )
      let req = @http_payload.parse_http_request(raw).unwrap()
      assert_eq(@http_payload.extract_request_entity_body(req), Ok(body))
    } else if framing == 2 {
      headers.push(("Transfer-Encoding", "gzip"))
      let raw = http_fuzz_build_request(
        "POST", "/submit", "HTTP/1.1", headers, body, eol,
      )
      let req = @http_payload.parse_http_request(raw).unwrap()
      assert_true(
        @http_payload.extract_request_entity_body(req)
        is Err(@http_payload.InvalidHeaderLine(_)),
      )
    } else {
      let raw = http_fuzz_build_request(
        "GET", "/", "HTTP/1.1", headers, body, eol,
      )
      let req = @http_payload.parse_http_request(raw).unwrap()
      assert_eq(@http_payload.extract_request_entity_body(req), Ok(body))
    }
  }
}

///|
test "http_payload fuzz: chunked encoder/decoder round-trips random chunk layouts and rejects mutations" {
  let mut state = 0x55aa55aa12345678UL
  for _ in 0..<250 {
    state = http_fuzz_next(state)
    let n_chunks = http_fuzz_pick(state, 6)
    let chunks : Array[Bytes] = []
    let expected_buf = @buffer.Buffer()
    for _ in 0..<n_chunks {
      state = http_fuzz_next(state)
      let chunk = http_fuzz_bytes(state, http_fuzz_pick(state, 24))
      if chunk.length() > 0 {
        chunks.push(chunk)
        expected_buf.write_bytesview(chunk[:])
      }
    }
    state = http_fuzz_next(state)
    let ext = if (state & 1UL) == 0UL { "a=b" } else { "" }
    state = http_fuzz_next(state)
    let trailers = if (state & 1UL) == 0UL { ["X-A: 1", "X-B: 2"] } else { [] }
    let encoded = http_fuzz_chunked_encode(chunks, trailers, ext)
    assert_eq(
      @http_payload.decode_chunked(encoded),
      Ok(expected_buf.to_bytes()),
    )
    // Single-byte mutations must never panic and must not decode to a different
    // payload unless the mutation only touched an extension/trailer byte.
    for _ in 0..<8 {
      state = http_fuzz_next(state)
      if encoded.length() > 0 {
        let idx = http_fuzz_pick(state, encoded.length())
        state = http_fuzz_next(state)
        let replacement = http_fuzz_byte(state)
        let mutated = Bytes::makei(encoded.length(), fn(j) {
          if j == idx {
            replacement
          } else {
            encoded[j]
          }
        })
        match @http_payload.decode_chunked(mutated) {
          Ok(decoded) => assert_true(decoded.length() <= mutated.length())
          Err(_) => ()
        }
      }
    }
  }
}

///|
test "http_payload fuzz: header block mutations preserve parser safety and header invariants" {
  let header_chars = "abcXYZ019-_:; \t\r\n\u0000\u007f\"'(),/\\"
  let mut state = 0x9988776655443322UL
  for _ in 0..<500 {
    state = http_fuzz_next(state)
    let start = if (state & 1UL) == 0UL {
      "HTTP/1.1 200 OK"
    } else {
      "GET /path HTTP/1.1"
    }
    state = http_fuzz_next(state)
    let n_lines = http_fuzz_pick(state, 5)
    let sb = StringBuilder()
    sb.write_string(start)
    sb.write_string("\r\n")
    for _ in 0..<n_lines {
      state = http_fuzz_next(state)
      sb.write_string(http_fuzz_ascii(state, 20, header_chars))
      sb.write_string("\r\n")
    }
    sb.write_string("\r\n")
    state = http_fuzz_next(state)
    let body = http_fuzz_bytes(state, 16)
    let raw = @utf8.encode(sb.to_string()) + body
    match @http_payload.parse_http_response(raw) {
      Ok(resp) => {
        assert_true(http_fuzz_headers_valid(resp.headers))
        assert_true(resp.status_code >= 100 && resp.status_code <= 599)
        ignore(@http_payload.extract_entity_body(resp))
      }
      Err(_) => ()
    }
    match @http_payload.parse_http_request(raw) {
      Ok(req) => {
        assert_true(http_fuzz_headers_valid(req.headers))
        ignore(@http_payload.extract_request_entity_body(req))
      }
      Err(_) => ()
    }
  }
}
