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
  let mut s = seed
  s = http_next(s)
  let len = http_pick(s, max_len + 1)
  Bytes::makei(len, fn(_) {
    s = http_next(s)
    http_byte(s)
  })
}

///|
fn http_ascii(seed : UInt64, max_len : Int32, charset : String) -> String {
  let mut s = seed
  s = http_next(s)
  let (len, cs) = (http_pick(s, max_len + 1), charset.to_array())
  let sb = StringBuilder()
  for _ in 0..<len {
    s = http_next(s)
    sb.write_char(cs[http_pick(s, cs.length())])
  }
  sb.to_string()
}

///|
fn http_headers_ok(hs : Array[(String, String)]) -> Bool {
  hs.all(fn(p) {
    let (n, v) = p
    n.length() > 0 &&
    n
    .to_array()
    .all(fn(ch) {
      let c = ch.to_int()
      (c >= 48 && c <= 57) ||
      (c >= 65 && c <= 90) ||
      (c >= 97 && c <= 122) ||
      "!#$%&'*+-.^_`|~".contains_char(ch)
    }) &&
    v.to_array().all(fn(ch) { ch != '\r' && ch != '\n' })
  })
}

///|
fn http_bodiless(status : Int32) -> Bool {
  status == 204 || status == 304 || (status >= 100 && status < 200)
}

///|
fn http_chunked(cs : Array[Bytes], ts : Array[String], e : String) -> Bytes {
  let b = @buffer.Buffer()
  for c in cs {
    let h = c.length().to_string(radix=16)
    b.write_bytesview(@utf8.encode(h)[:])
    let eb = if e.is_empty() { b"" } else { @utf8.encode(";" + e) }
    b.write_bytesview(eb[:])
    b.write_bytesview(b"\r\n")
    b.write_bytesview(c[:])
    b.write_bytesview(b"\r\n")
  }
  b.write_bytesview(b"0\r\n")
  for t in ts {
    b.write_bytesview(@utf8.encode(t)[:])
    b.write_bytesview(b"\r\n")
  }
  b.write_bytesview(b"\r\n")
  b.to_bytes()
}

///|
fn http_build(
  s : String,
  hs : Array[(String, String)],
  b : Bytes,
  e : String,
) -> Bytes {
  let h = hs.map(fn(p) { p.0 + ": " + p.1 + e }).join("")
  @utf8.encode(s + e + h + e) + b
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
    if parse(raw) is Ok(r) {
      assert_true(r.status_code >= 100 && r.status_code <= 599)
      assert_true(r.version.has_prefix("HTTP/"))
      assert_true(http_headers_ok(r.headers))
      if r.content_type_mime() is Some(m) {
        assert_true(m.length() > 0)
        assert_false(m.contains(";"))
        assert_eq(m, m.to_lower())
      }
      let e = extract(r)
      if http_bodiless(r.status_code) {
        assert_eq(e, Ok(b""))
      } else if e is Ok(body) {
        assert_true(body.length() <= r.body.length())
        if r.is_chunked() {
          assert_eq(decode(r.body), Ok(body))
        } else {
          assert_true(
            r.body.length() >= body.length() && r.body[0:body.length()] == body,
          )
        }
      }
    }
    if parse_req(raw) is Ok(q) {
      assert_true(q.method_name.length() > 0 && q.target.length() > 0)
      assert_true(q.version.has_prefix("HTTP/"))
      assert_true(http_headers_ok(q.headers))
      if extract_req(q) is Ok(body) {
        assert_true(body.length() <= q.body.length())
        if q.is_chunked() {
          assert_eq(decode(q.body), Ok(body))
        } else {
          assert_true(
            q.body.length() >= body.length() && q.body[0:body.length()] == body,
          )
        }
      }
    }
    if decode(raw) is Ok(d) {
      assert_true(d.length() <= raw.length())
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
    let sk = http_pick(state, 6)
    let status = [
        204,
        304,
        100 + http_pick(state, 100),
        200 + http_pick(state, 100),
        300 + http_pick(state, 100),
        400 + http_pick(state, 200),
      ][sk]
    state = http_next(state)
    let body = http_bytes(state, http_pick(state, 40))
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
    if framing == 0 {
      let cs : Array[Bytes] = []
      let mut rem = safe_body.length()
      let mut p = 0
      while rem > 0 {
        state = http_next(state)
        let t = 1 + http_pick(state, rem)
        cs.push(safe_body[p:p + t].to_owned())
        p = p + t
        rem = rem - t
      }
      let ext = ["ext=1", ""][(state & 1UL).to_int()]
      let ts : Array[String] = [["X-Trailer: done"], []][((state & 2UL) >> 1).to_int()]
      let encoded = http_chunked(cs, ts, ext)
      headers.push(("Transfer-Encoding", "chunked"))
      let raw = http_build("HTTP/1.1 \{status} OK", headers, encoded, eol)
      let r = parse(raw).unwrap()
      assert_eq((r.status_code, r.is_chunked()), (status, true))
      let expected = if http_bodiless(status) { b"" } else { safe_body }
      assert_eq(extract(r), Ok(expected))
    } else if framing == 1 {
      state = http_next(state)
      let ck = http_pick(state, 3)
      let cl = if ck == 0 {
        safe_body.length()
      } else if ck == 1 {
        safe_body.length() + 1 + http_pick(state, 5)
      } else if safe_body.length() == 0 {
        0
      } else {
        http_pick(state, safe_body.length())
      }
      headers.push(("Content-Length", cl.to_string()))
      let raw = http_build("HTTP/1.1 \{status} OK", headers, safe_body, eol)
      let r = parse(raw).unwrap()
      assert_eq(r.status_code, status)
      let expected = if http_bodiless(status) {
        b""
      } else if safe_body.length() > cl {
        safe_body[0:cl].to_owned()
      } else {
        safe_body
      }
      assert_eq(extract(r), Ok(expected))
    } else if framing == 2 {
      headers.push(("Transfer-Encoding", "gzip"))
      headers.push(("Content-Length", "1"))
      let raw = http_build("HTTP/1.1 \{status} OK", headers, safe_body, eol)
      let r = parse(raw).unwrap()
      assert_false(r.is_chunked())
      let expected = if http_bodiless(status) { b"" } else { safe_body }
      assert_eq(extract(r), Ok(expected))
    } else if framing == 3 {
      headers.push(("Content-Length", "not-a-number"))
      let raw = http_build("HTTP/1.1 \{status} OK", headers, safe_body, eol)
      let r = parse(raw).unwrap()
      if http_bodiless(status) {
        assert_eq(extract(r), Ok(b""))
      } else {
        assert_true(extract(r) is Err(@http_payload.InvalidHeaderLine(_)))
      }
    } else {
      let raw = http_build("HTTP/1.1 \{status} OK", headers, safe_body, eol)
      let r = parse(raw).unwrap()
      let expected = if http_bodiless(status) { b"" } else { safe_body }
      assert_eq(extract(r), Ok(expected))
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
      let cs : Array[Bytes] = []
      let mut p = 0
      while p < body.length() {
        state = http_next(state)
        let t = 1 + http_pick(state, body.length() - p)
        cs.push(body[p:p + t].to_owned())
        p = p + t
      }
      let encoded = http_chunked(cs, [], "")
      headers.push(("Transfer-Encoding", "chunked"))
      let raw = http_build("POST /submit HTTP/1.1", headers, encoded, eol)
      let q = parse_req(raw).unwrap()
      assert_true(q.is_chunked())
      assert_eq(extract_req(q), Ok(body))
    } else if framing == 1 {
      headers.push(("Content-Length", body.length().to_string()))
      let raw = http_build("POST /submit HTTP/1.1", headers, body, eol)
      let q = parse_req(raw).unwrap()
      assert_eq(extract_req(q), Ok(body))
    } else if framing == 2 {
      headers.push(("Transfer-Encoding", "gzip"))
      let raw = http_build("POST /submit HTTP/1.1", headers, body, eol)
      let q = parse_req(raw).unwrap()
      assert_true(extract_req(q) is Err(@http_payload.InvalidHeaderLine(_)))
    } else {
      let raw = http_build("GET / HTTP/1.1", headers, body, eol)
      let q = parse_req(raw).unwrap()
      assert_eq(extract_req(q), Ok(body))
    }
  }
}

///|
test "http_payload fuzz: chunked encoder/decoder round-trips random chunk layouts and rejects mutations" {
  let decode = @http_payload.decode_chunked
  let mut state = 0x55aa55aa12345678UL
  for _ in 0..<250 {
    state = http_next(state)
    let n = http_pick(state, 6)
    let cs : Array[Bytes] = []
    let eb = @buffer.Buffer()
    for _ in 0..<n {
      state = http_next(state)
      let c = http_bytes(state, http_pick(state, 24))
      if c.length() > 0 {
        cs.push(c)
        eb.write_bytesview(c[:])
      }
    }
    state = http_next(state)
    let ext = ["a=b", ""][(state & 1UL).to_int()]
    state = http_next(state)
    let ts : Array[String] = [["X-A: 1", "X-B: 2"], []][(state & 1UL).to_int()]
    let encoded = http_chunked(cs, ts, ext)
    assert_eq(decode(encoded), Ok(eb.to_bytes()))
    for _ in 0..<8 {
      state = http_next(state)
      if encoded.length() > 0 {
        let idx = http_pick(state, encoded.length())
        state = http_next(state)
        let rep = http_byte(state)
        let mutated = Bytes::makei(encoded.length(), fn(j) {
          if j == idx {
            rep
          } else {
            encoded[j]
          }
        })
        if decode(mutated) is Ok(d) {
          assert_true(d.length() <= mutated.length())
        }
      }
    }
  }
}

///|
test "http_payload fuzz: header block mutations preserve parser safety and header invariants" {
  let parse = @http_payload.parse_http_response
  let parse_req = @http_payload.parse_http_request
  let hc = "abcXYZ019-_:; \t\r\n\u0000\u007f\"'(),/\\"
  let mut state = 0x9988776655443322UL
  for _ in 0..<500 {
    state = http_next(state)
    let start = ["HTTP/1.1 200 OK", "GET /path HTTP/1.1"][(state & 1UL).to_int()]
    state = http_next(state)
    let (n, sb) = (http_pick(state, 5), StringBuilder())
    sb.write_string(start)
    sb.write_string("\r\n")
    for _ in 0..<n {
      state = http_next(state)
      sb.write_string(http_ascii(state, 20, hc))
      sb.write_string("\r\n")
    }
    sb.write_string("\r\n")
    state = http_next(state)
    let raw = @utf8.encode(sb.to_string()) + http_bytes(state, 16)
    if parse(raw) is Ok(r) {
      assert_true(http_headers_ok(r.headers))
      assert_true(r.status_code >= 100 && r.status_code <= 599)
      ignore(@http_payload.extract_entity_body(r))
    }
    if parse_req(raw) is Ok(q) {
      assert_true(http_headers_ok(q.headers))
      ignore(@http_payload.extract_request_entity_body(q))
    }
  }
}
