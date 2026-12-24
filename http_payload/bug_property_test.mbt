///|
fn bugprop_http_next(state : UInt64) -> UInt64 {
  state * 6364136223846793005UL + 1442695040888963407UL
}

///|
fn bugprop_http_pick(state : UInt64, n : Int32) -> Int32 {
  if n <= 0 {
    0
  } else {
    ((state >> 33) & 0x7fffffffUL).to_int() % n
  }
}

///|
fn bugprop_http_str(seed : UInt64, max_len : Int32, charset : String) -> String {
  let mut state = seed
  state = bugprop_http_next(state)
  let len = bugprop_http_pick(state, max_len + 1)
  let sb = StringBuilder()
  for _ in 0..<len {
    state = bugprop_http_next(state)
    let idx = bugprop_http_pick(state, charset.length())
    sb.write_char(charset[idx].to_int().to_char().unwrap())
  }
  sb.to_string()
}

///|
fn bugprop_http_insert(s : String, pos : Int32, ch : Char) -> String {
  let sb = StringBuilder()
  sb.write_string(s[0:pos].to_owned())
  sb.write_char(ch)
  sb.write_string(s[pos:s.length()].to_owned())
  sb.to_string()
}

///|
fn bugprop_http_bytes(s : String) -> Bytes {
  @utf8.encode(s)
}

///|
fn bugprop_http_pad3(v : Int32) -> String {
  if v < 10 {
    "00" + v.to_string()
  } else if v < 100 {
    "0" + v.to_string()
  } else {
    v.to_string()
  }
}

///|
fn bugprop_http_chunked(
  chunks : Array[String],
  trailers : Array[String],
) -> String {
  let sb = StringBuilder()
  for c in chunks {
    sb.write_string(c.length().to_string(radix=16))
    sb.write_string("\r\n")
    sb.write_string(c)
    sb.write_string("\r\n")
  }
  sb.write_string("0\r\n")
  for t in trailers {
    sb.write_string(t)
    sb.write_string("\r\n")
  }
  sb.write_string("\r\n")
  sb.to_string()
}

///|
test "bug v0.8.2 P1-5: HTTP status codes must be exactly three digits" {
  for seed in 0..<24 {
    let mut state = (seed.to_uint64() + 1UL) * 0x9e3779b97f4a7c15UL
    state = bugprop_http_next(state)
    let status = 100 + bugprop_http_pick(state, 500)
    let code = bugprop_http_pad3(status)
    let good = "HTTP/1.1 " + code + " OK\r\nContent-Length: 0\r\n\r\n"
    let resp = @http_payload.parse_http_response(bugprop_http_bytes(good)[:]).unwrap()
    assert_eq(resp.status_code, status)
    let padded = "HTTP/1.1 0" + code + " OK\r\nContent-Length: 0\r\n\r\n"
    assert_true(
      @http_payload.parse_http_response(bugprop_http_bytes(padded)[:])
      is Err(@http_payload.InvalidStartLine(_)),
    )
    let padded2 = "HTTP/1.1 00" + code + " OK\r\nContent-Length: 0\r\n\r\n"
    assert_true(
      @http_payload.parse_http_response(bugprop_http_bytes(padded2)[:])
      is Err(@http_payload.InvalidStartLine(_)),
    )
    let short = "HTTP/1.1 " +
      code[1:3].to_owned() +
      " OK\r\nContent-Length: 0\r\n\r\n"
    assert_true(
      @http_payload.parse_http_response(bugprop_http_bytes(short)[:])
      is Err(@http_payload.InvalidStartLine(_)),
    )
  }
}

///|
test "bug v0.8.2 P1-5: broken final response after 1xx interim propagates error" {
  let bad_finals = [
    "HTTP/1.1 20 OK\r\n\r\n", "HTTP/1.1 200 OK\r\nBad Header\r\n\r\n", "HTTP/1.1 200 OK\r\nX: a\rb\r\n\r\n",
    "HTTP/1.1 200 OK\r\nX: a\u0001b\r\n\r\n",
  ]
  for seed in 0..<24 {
    let mut state = (seed.to_uint64() + 3UL) * 0x9e3779b97f4a7c15UL
    state = bugprop_http_next(state)
    let interim = if seed % 2 == 0 {
      "HTTP/1.1 100 Continue\r\n\r\n"
    } else {
      "HTTP/1.1 103 Early Hints\r\nLink: </a>\r\n\r\n"
    }
    let bad = bad_finals[bugprop_http_pick(state, bad_finals.length())]
    let raw = interim + bad
    assert_true(
      @http_payload.parse_http_response(bugprop_http_bytes(raw)[:]) is Err(_),
    )
    let good = interim + "HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nhi"
    let resp = @http_payload.parse_http_response(bugprop_http_bytes(good)[:]).unwrap()
    assert_eq(resp.status_code, 200)
    assert_eq(resp.body, b"hi")
  }
}

///|
test "bug v0.8.2 P1-5: Transfer-Encoding chunked only when final coding is chunked" {
  let codings = ["chunked", "gzip", "deflate", "identity", "compress"]
  for seed in 0..<24 {
    let mut state = (seed.to_uint64() + 5UL) * 0x9e3779b97f4a7c15UL
    state = bugprop_http_next(state)
    let n = 1 + bugprop_http_pick(state, 3)
    let parts : Array[String] = []
    for _ in 0..<n {
      state = bugprop_http_next(state)
      let c = codings[bugprop_http_pick(state, codings.length())]
      parts.push(if seed % 2 == 0 { c.to_upper() } else { c })
    }
    let te = parts.join(", ")
    let raw = "HTTP/1.1 200 OK\r\nTransfer-Encoding: " +
      te +
      "\r\nContent-Length: 0\r\n\r\n"
    let resp = @http_payload.parse_http_response(bugprop_http_bytes(raw)[:]).unwrap()
    let last = parts[parts.length() - 1].to_lower()
    let mut chunked_count = 0
    for part in parts {
      if part.to_lower() == "chunked" {
        chunked_count = chunked_count + 1
      }
    }
    assert_eq(resp.is_chunked(), last == "chunked" && chunked_count == 1)
  }
}

///|
test "bug v0.8.4: extract_entity_body enforces bodiless statuses and Content-Length framing" {
  let bodiless = [100, 101, 103, 199, 204, 304]
  for seed in 0..<24 {
    let mut state = (seed.to_uint64() + 7UL) * 0x9e3779b97f4a7c15UL
    state = bugprop_http_next(state)
    let status = bodiless[bugprop_http_pick(state, bodiless.length())]
    let smuggled = bugprop_http_str(
      state, 12, "abcdefghijklmnopqrstuvwxyz0123456789",
    )
    let raw = "HTTP/1.1 " +
      bugprop_http_pad3(status) +
      " X\r\nContent-Length: 3\r\n\r\n" +
      smuggled
    let resp = @http_payload.parse_http_response(bugprop_http_bytes(raw)[:]).unwrap()
    assert_eq(@http_payload.extract_entity_body(resp), Ok(b""))
    state = bugprop_http_next(state)
    let cl = bugprop_http_pick(state, 8)
    state = bugprop_http_next(state)
    let body = bugprop_http_str(state, 12, "abcdefghijklmnopqrstuvwxyz")
    let raw2 = "HTTP/1.1 200 OK\r\nContent-Length: " +
      cl.to_string() +
      "\r\n\r\n" +
      body
    let resp2 = @http_payload.parse_http_response(bugprop_http_bytes(raw2)[:]).unwrap()
    let expected = if body.length() > cl {
      bugprop_http_bytes(body)[0:cl].to_owned()
    } else {
      bugprop_http_bytes(body)
    }
    assert_eq(@http_payload.extract_entity_body(resp2), Ok(expected))
    let conflict = "HTTP/1.1 200 OK\r\nContent-Length: " +
      cl.to_string() +
      "\r\nContent-Length: " +
      (cl + 1).to_string() +
      "\r\n\r\n" +
      body
    let resp3 = @http_payload.parse_http_response(
      bugprop_http_bytes(conflict)[:],
    ).unwrap()
    assert_true(
      @http_payload.extract_entity_body(resp3)
      is Err(@http_payload.InvalidHeaderLine(_)),
    )
    let malformed = "HTTP/1.1 200 OK\r\nContent-Length: abc\r\n\r\n" + body
    let resp4 = @http_payload.parse_http_response(
      bugprop_http_bytes(malformed)[:],
    ).unwrap()
    assert_true(
      @http_payload.extract_entity_body(resp4)
      is Err(@http_payload.InvalidHeaderLine(_)),
    )
    let same = "HTTP/1.1 200 OK\r\nContent-Length: " +
      cl.to_string() +
      ", " +
      cl.to_string() +
      "\r\n\r\n" +
      body
    let resp5 = @http_payload.parse_http_response(bugprop_http_bytes(same)[:]).unwrap()
    assert_eq(@http_payload.extract_entity_body(resp5), Ok(expected))
    let req_raw = "POST /x HTTP/1.1\r\nContent-Length: " +
      cl.to_string() +
      "\r\n\r\n" +
      body
    let req = @http_payload.parse_http_request(bugprop_http_bytes(req_raw)[:]).unwrap()
    assert_eq(@http_payload.extract_request_entity_body(req), Ok(expected))
  }
}

///|
test "bug v0.8.5: bare CR rejected in HTTP start lines and headers" {
  for seed in 0..<24 {
    let mut state = (seed.to_uint64() + 9UL) * 0x9e3779b97f4a7c15UL
    state = bugprop_http_next(state)
    let folded = "HTTP/1.1 200 OK\r\nX: a\r\n \rb\r\n\r\n"
    assert_true(
      @http_payload.parse_http_response(bugprop_http_bytes(folded)[:])
      is Err(@http_payload.InvalidHeaderLine(_)),
    )
    let header_cr = "HTTP/1.1 200 OK\r\nX: a\rb\r\n\r\n"
    assert_true(
      @http_payload.parse_http_response(bugprop_http_bytes(header_cr)[:])
      is Err(@http_payload.InvalidHeaderLine(_)),
    )
    let start_cr = "HTTP/1.1 200 O\rK\r\n\r\n"
    assert_true(
      @http_payload.parse_http_response(bugprop_http_bytes(start_cr)[:])
      is Err(@http_payload.InvalidStartLine(_)),
    )
    let req_cr = "GET /x HTTP/1.1\r\nX: a\r\n \rb\r\n\r\n"
    assert_true(
      @http_payload.parse_http_request(bugprop_http_bytes(req_cr)[:])
      is Err(@http_payload.InvalidHeaderLine(_)),
    )
    let good = "HTTP/1.1 200 OK\r\nX: a\r\n b\r\n\r\n"
    assert_true(
      @http_payload.parse_http_response(bugprop_http_bytes(good)[:]) is Ok(_),
    )
  }
}

///|
test "bug v0.8.5: HTTP header field names enforce RFC 7230 token characters" {
  let token_chars = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789!#$%&'*+-.^_`|~"
  let bad_chars = " \t()/@[]{};=\"<>?\\中"
  for seed in 0..<24 {
    let mut state = (seed.to_uint64() + 11UL) * 0x9e3779b97f4a7c15UL
    state = bugprop_http_next(state)
    let name = "X-" + bugprop_http_str(state, 8, token_chars)
    let good = "HTTP/1.1 200 OK\r\n" + name + ": value\r\n\r\n"
    let resp = @http_payload.parse_http_response(bugprop_http_bytes(good)[:]).unwrap()
    assert_eq(
      @http_payload.header_value(resp.headers, name.to_lower()),
      Some("value"),
    )
    state = bugprop_http_next(state)
    let pos = 1 + bugprop_http_pick(state, name.length() - 1)
    for bi in 0..<bad_chars.length() {
      let bad_ch = bad_chars[bi].to_int().to_char().unwrap()
      let bad_name = bugprop_http_insert(name, pos, bad_ch)
      let bad = "HTTP/1.1 200 OK\r\n" + bad_name + ": value\r\n\r\n"
      assert_true(
        @http_payload.parse_http_response(bugprop_http_bytes(bad)[:])
        is Err(@http_payload.InvalidHeaderLine(_)),
      )
    }
  }
}

///|
test "bug v0.8.5: Transfer-Encoding validation rejects duplicates, empty tokens, and request non-chunked TE" {
  for seed in 0..<24 {
    let mut state = (seed.to_uint64() + 13UL) * 0x9e3779b97f4a7c15UL
    state = bugprop_http_next(state)
    let body = "b" + bugprop_http_str(state, 8, "abcdefghijklmnopqrstuvwxyz")
    let bad_tes = [
      "chunked, chunked", "chunked,", ",chunked", "", "gzip, chunked, chunked",
    ]
    for te in bad_tes {
      let raw = "HTTP/1.1 200 OK\r\nTransfer-Encoding: " +
        te +
        "\r\n\r\n" +
        body
      let resp = @http_payload.parse_http_response(bugprop_http_bytes(raw)[:]).unwrap()
      assert_true(
        @http_payload.extract_entity_body(resp)
        is Err(@http_payload.InvalidHeaderLine(_)),
      )
    }
    let non_chunked = "HTTP/1.1 200 OK\r\nTransfer-Encoding: gzip\r\nContent-Length: 2\r\n\r\n" +
      body
    let resp2 = @http_payload.parse_http_response(
      bugprop_http_bytes(non_chunked)[:],
    ).unwrap()
    assert_eq(
      @http_payload.extract_entity_body(resp2),
      Ok(bugprop_http_bytes(body)),
    )
    let chunked_body = bugprop_http_chunked([body], [])
    let chunked = "HTTP/1.1 200 OK\r\nTransfer-Encoding: gzip, chunked\r\nContent-Length: 1\r\n\r\n" +
      chunked_body
    let resp3 = @http_payload.parse_http_response(
      bugprop_http_bytes(chunked)[:],
    ).unwrap()
    assert_eq(
      @http_payload.extract_entity_body(resp3),
      Ok(bugprop_http_bytes(body)),
    )
    let req_bad = "POST /x HTTP/1.1\r\nTransfer-Encoding: gzip\r\n\r\n" + body
    let req = @http_payload.parse_http_request(bugprop_http_bytes(req_bad)[:]).unwrap()
    assert_true(
      @http_payload.extract_request_entity_body(req)
      is Err(@http_payload.InvalidHeaderLine(_)),
    )
    let req_ok = "POST /x HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n" +
      chunked_body
    let req2 = @http_payload.parse_http_request(bugprop_http_bytes(req_ok)[:]).unwrap()
    assert_eq(
      @http_payload.extract_request_entity_body(req2),
      Ok(bugprop_http_bytes(body)),
    )
  }
}

///|
test "bug v0.8.5: chunk-size lines reject control chars and whitespace padding" {
  for seed in 0..<24 {
    let mut state = (seed.to_uint64() + 15UL) * 0x9e3779b97f4a7c15UL
    state = bugprop_http_next(state)
    let chunk = "c" + bugprop_http_str(state, 8, "abcdefghijklmnopqrstuvwxyz")
    let size_hex = chunk.length().to_string(radix=16)
    let good = size_hex + ";ext=val\r\n" + chunk + "\r\n0\r\n\r\n"
    assert_eq(
      @http_payload.decode_chunked(bugprop_http_bytes(good)[:]),
      Ok(bugprop_http_bytes(chunk)),
    )
    let good_tab = size_hex + ";ext\tval\r\n" + chunk + "\r\n0\r\n\r\n"
    assert_eq(
      @http_payload.decode_chunked(bugprop_http_bytes(good_tab)[:]),
      Ok(bugprop_http_bytes(chunk)),
    )
    let bad_lines = [
      " " + size_hex,
      size_hex + " ",
      "\t" + size_hex,
      size_hex + "\t",
      size_hex + ";ext\u0001",
      size_hex + ";ext\u007f",
    ]
    for bad in bad_lines {
      let raw = bad + "\r\n" + chunk + "\r\n0\r\n\r\n"
      assert_true(
        @http_payload.decode_chunked(bugprop_http_bytes(raw)[:])
        is Err(@http_payload.InvalidChunkSize(_)),
      )
    }
  }
}

///|
test "bug v0.8.5: chunked trailers and EOF are strictly validated" {
  for seed in 0..<24 {
    let mut state = (seed.to_uint64() + 17UL) * 0x9e3779b97f4a7c15UL
    state = bugprop_http_next(state)
    let chunk = "c" + bugprop_http_str(state, 8, "abcdefghijklmnopqrstuvwxyz")
    let valid = bugprop_http_chunked([chunk], ["X-Trailer: ok"])
    assert_eq(
      @http_payload.decode_chunked(bugprop_http_bytes(valid)[:]),
      Ok(bugprop_http_bytes(chunk)),
    )
    let trailing = bugprop_http_chunked([chunk], []) + "garbage"
    assert_true(
      @http_payload.decode_chunked(bugprop_http_bytes(trailing)[:])
      is Err(@http_payload.InvalidHeaderLine(_)),
    )
    let bad_trailers = [
      "BadTrailer", "Bad Name: v", "X: a\rb", "X: a\u0001b", "X: a\u007fb",
    ]
    for t in bad_trailers {
      let raw = bugprop_http_chunked([chunk], [t])
      assert_true(
        @http_payload.decode_chunked(bugprop_http_bytes(raw)[:])
        is Err(@http_payload.InvalidHeaderLine(_)),
      )
    }
  }
}

///|
test "bug PR#25: header name trailing whitespace tolerated except for framing headers" {
  let framing = [
    "Content-Length", "Transfer-Encoding", "Host", "Connection", "Trailer", "TE",
    "Upgrade",
  ]
  for seed in 0..<24 {
    let mut state = (seed.to_uint64() + 19UL) * 0x9e3779b97f4a7c15UL
    state = bugprop_http_next(state)
    let name = "X-" + bugprop_http_str(state, 8, "abcdefghijklmnopqrstuvwxyz")
    let ws = if seed % 2 == 0 { " " } else { "\t" }
    let good = "HTTP/1.1 200 OK\r\n" + name + ws + ": value\r\n\r\n"
    let resp = @http_payload.parse_http_response(bugprop_http_bytes(good)[:]).unwrap()
    assert_eq(
      @http_payload.header_value(resp.headers, name.to_lower()),
      Some("value"),
    )
    for f in framing {
      let bad = "HTTP/1.1 200 OK\r\n" + f + ws + ": 1\r\n\r\n"
      assert_true(
        @http_payload.parse_http_response(bugprop_http_bytes(bad)[:])
        is Err(@http_payload.InvalidHeaderLine(_)),
      )
    }
  }
}

///|
test "bug PR#35: malformed HTTP versions, methods, and control chars are rejected" {
  let versions = ["HTTP/0.9", "HTTP/1.0", "HTTP/1.1", "HTTP/2.0", "HTTP/9.9"]
  let bad_versions = [
    "HTTP/1.10", "HTTP/11", "http/1.1", "HTTP/1.x", "HTTP/1", "HTTP/1.1x",
  ]
  let methods = ["GET", "POST", "X-Custom", "M-SEARCH"]
  let bad_methods = ["G(T", "G@T", "G/T", "G\u0001T", "G中T", "G\"T"]
  let controls = ["\u0001", "\u0002", "\u001f", "\u007f"]
  for seed in 0..<24 {
    let mut state = (seed.to_uint64() + 21UL) * 0x9e3779b97f4a7c15UL
    state = bugprop_http_next(state)
    let v = versions[bugprop_http_pick(state, versions.length())]
    let good_resp = v + " 200 OK\r\nContent-Length: 0\r\n\r\n"
    assert_true(
      @http_payload.parse_http_response(bugprop_http_bytes(good_resp)[:])
      is Ok(_),
    )
    for bv in bad_versions {
      let bad_resp = bv + " 200 OK\r\nContent-Length: 0\r\n\r\n"
      assert_true(
        @http_payload.parse_http_response(bugprop_http_bytes(bad_resp)[:])
        is Err(@http_payload.InvalidStartLine(_)),
      )
    }
    let m = methods[bugprop_http_pick(state, methods.length())]
    let good_req = m + " /x HTTP/1.1\r\nHost: example.org\r\n\r\n"
    assert_true(
      @http_payload.parse_http_request(bugprop_http_bytes(good_req)[:]) is Ok(_),
    )
    for bm in bad_methods {
      let bad_req = bm + " /x HTTP/1.1\r\nHost: example.org\r\n\r\n"
      assert_true(
        @http_payload.parse_http_request(bugprop_http_bytes(bad_req)[:])
        is Err(@http_payload.InvalidStartLine(_)),
      )
    }
    state = bugprop_http_next(state)
    let ctrl = controls[bugprop_http_pick(state, controls.length())]
    let bad_header = "HTTP/1.1 200 OK\r\nX: a" + ctrl + "b\r\n\r\n"
    assert_true(
      @http_payload.parse_http_response(bugprop_http_bytes(bad_header)[:])
      is Err(@http_payload.InvalidHeaderLine(_)),
    )
    let bad_fold = "HTTP/1.1 200 OK\r\nX: a\r\n b" + ctrl + "c\r\n\r\n"
    assert_true(
      @http_payload.parse_http_response(bugprop_http_bytes(bad_fold)[:])
      is Err(@http_payload.InvalidHeaderLine(_)),
    )
    let bad_reason = "HTTP/1.1 200 O" + ctrl + "K\r\n\r\n"
    assert_true(
      @http_payload.parse_http_response(bugprop_http_bytes(bad_reason)[:])
      is Err(@http_payload.InvalidStartLine(_)),
    )
    let bad_target = "GET /a" + ctrl + "b HTTP/1.1\r\nHost: example.org\r\n\r\n"
    assert_true(
      @http_payload.parse_http_request(bugprop_http_bytes(bad_target)[:])
      is Err(@http_payload.InvalidStartLine(_)),
    )
    let tab_header = "HTTP/1.1 200 OK\r\nX: a\tb\r\n\r\n"
    assert_true(
      @http_payload.parse_http_response(bugprop_http_bytes(tab_header)[:])
      is Ok(_),
    )
  }
}
