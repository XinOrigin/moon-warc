///|
test "parse_http_response with binary body containing NUL and non-UTF8" {
  let raw = b"HTTP/1.1 200 OK\r\nContent-Type: Application/Octet-Stream; charset=binary\r\nX-Custom: val:with:colon\r\n\r\n\x00\xff\xfeWARC\x00"
  let resp = @http_payload.parse_http_response(raw).unwrap()
  assert_eq((resp.version, resp.status_code), ("HTTP/1.1", 200))
  assert_eq(resp.reason, "OK")
  assert_eq(resp.content_type_mime(), Some("application/octet-stream"))
  let hv = @http_payload.header_value
  assert_eq(hv(resp.headers, "x-custom"), Some("val:with:colon"))
  assert_eq(resp.body, b"\x00\xff\xfeWARC\x00")
  assert_eq(
    @http_payload.extract_entity_body(resp),
    Ok(b"\x00\xff\xfeWARC\x00"),
  )
}

///|
test "parse_http_response with redirect and chunked body" {
  let raw = b"HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nHello\r\n7;ext=1\r\n, WARC!\r\n0\r\nX-Trailer: done\r\n\r\n"
  let resp = @http_payload.parse_http_response(raw).unwrap()
  assert_true(resp.is_chunked())
  assert_eq(resp.content_type_mime(), Some("text/html"))
  assert_eq(@http_payload.extract_entity_body(resp), Ok(b"Hello, WARC!"))
}

///|
test "parse_http_request and LF fallback" {
  let raw = b"GET /archive/index.html HTTP/1.1\nHost: example.org\nUser-Agent: moon-warc\n\n"
  let req = @http_payload.parse_http_request(raw).unwrap()
  assert_eq((req.method_name, req.target), ("GET", "/archive/index.html"))
  assert_eq(req.version, "HTTP/1.1")
  assert_eq(
    @http_payload.header_value(req.headers, "HOST"),
    Some("example.org"),
  )
  assert_eq(req.body, b"")
}

///|
test "chunked binary data and empty chunked body" {
  let decode = @http_payload.decode_chunked
  assert_eq(decode(b"0\r\n\r\n"), Ok(b""))
  let raw = b"4\r\n\x00\xff\x0d\x0a\r\n2\r\nOK\r\n0\r\n\r\n"
  assert_eq(decode(raw), Ok(b"\x00\xff\x0d\x0aOK"))
}

///|
test "http_payload error rejection cases" {
  let parse = @http_payload.parse_http_response
  let decode = @http_payload.decode_chunked
  let r = parse(b"HTTP/1.1 200 OK\r\nHost: a")
  assert_eq(r, Err(@http_payload.MissingHeaderTerminator))
  assert_true(parse(b"BADLINE\r\n\r\n") is Err(_))
  assert_true(parse(b"HTTP/1.1 999 Weird\r\n\r\n") is Err(_))
  assert_true(parse(b"HTTP/1.1 200 OK\r\nNoColon\r\n\r\n") is Err(_))
  let r1 = decode(b"ZZ\r\nab\r\n0\r\n\r\n")
  assert_eq(r1, Err(@http_payload.InvalidChunkSize("ZZ")))
  assert_eq(decode(b"5\r\nabc"), Err(@http_payload.TruncatedChunkBody))
  assert_eq(decode(b"3\r\nabcXX0\r\n\r\n"), Err(@http_payload.MissingChunkCrlf))
  assert_eq(decode(b"3\r\nabc\r\n0\r\n"), Err(@http_payload.TruncatedChunkBody))
}

///|
test "http_payload extracts redirect location and preserves case-insensitive headers" {
  let raw = b"HTTP/1.1 301 Moved Permanently\r\nLocation: https://example.org/new\r\nContent-Length: 0\r\n\r\n"
  let resp = @http_payload.parse_http_response(raw).unwrap()
  assert_eq(resp.status_code, 301)
  assert_eq(resp.location(), Some("https://example.org/new"))
  assert_eq(resp.content_type_mime(), None)
  assert_false(resp.is_chunked())
}

///|
test "http_payload decodes uppercase hex chunks and multi-line trailers" {
  let raw = b"HTTP/1.1 200 OK\r\nTransfer-Encoding: gzip, CHUNKED\r\n\r\nA\r\n0123456789\r\nf\r\nabcdefghijklmno\r\n0\r\nX-A: 1\r\nX-B: 2\r\n\r\n"
  let resp = @http_payload.parse_http_response(raw).unwrap()
  assert_true(resp.is_chunked())
  let body = @http_payload.extract_entity_body(resp)
  assert_eq(body, Ok(b"0123456789abcdefghijklmno"))
}

///|
test "http_payload prefers earliest LF-LF header split over CRLF-CRLF inside body" {
  let raw = b"HTTP/1.1 200 OK\nContent-Type: text/plain\n\nhello\r\n\r\nworld"
  let resp = @http_payload.parse_http_response(raw).unwrap()
  assert_eq(resp.status_code, 200)
  assert_eq(resp.content_type_mime(), Some("text/plain"))
  assert_eq(resp.body, b"hello\r\n\r\nworld")
}

///|
test "http_payload handles obs-fold headers and multiple Transfer-Encoding headers accurately" {
  let parse = @http_payload.parse_http_response
  let extract = @http_payload.extract_entity_body
  let folded = b"HTTP/1.1 200 OK\r\nX-Custom: line1\r\n\tline2\r\nTransfer-Encoding: gzip\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nhello\r\n0\r\n\r\n"
  let (resp, hv) = (parse(folded).unwrap(), @http_payload.header_value)
  assert_eq(hv(resp.headers, "X-Custom"), Some("line1 line2"))
  assert_true(resp.is_chunked())
  assert_eq(extract(resp), Ok(b"hello"))
  let fake_te = b"HTTP/1.1 200 OK\r\nTransfer-Encoding: x-chunked-custom\r\n\r\nraw"
  assert_false(parse(fake_te).unwrap().is_chunked())
  let blank_in_hdr = b"HTTP/1.1 200 OK\n\r\nHost: example.org\r\n\r\nbody"
  assert_true(parse(blank_in_hdr) is Err(@http_payload.InvalidHeaderLine(_)))
  let bads = [
    b"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\nzz\r\nhi\r\n0\r\n\r\n",
    b"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nhi", b"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n2\r\nhiXX0\r\n\r\n",
    b"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n0\r\nX-Trailer: v",
  ]
  bads.each(fn(bad) raise {
    assert_true(extract(parse(bad).unwrap()) is Err(_))
  })
  assert_true(@http_payload.parse_http_request(b"BAD") is Err(_))
  assert_true(parse(b"NOTHTTP 200 OK\r\n\r\n") is Err(_))
}

///|
test "decode_chunked rejects Int32::MAX hex chunk size without integer overflow panic" {
  let decode = @http_payload.decode_chunked
  assert_eq(decode(b"7fffffff\r\n\r\n"), Err(@http_payload.TruncatedChunkBody))
  assert_eq(decode(b"7fffffff\r\nabc"), Err(@http_payload.TruncatedChunkBody))
}

///|
test "http_payload enforces 3-digit status, rejects broken final after 1xx, and checks final Transfer-Encoding token" {
  let parse = @http_payload.parse_http_response
  let r = parse(b"HTTP/1.1 00200 OK\r\n\r\n")
  assert_true(r is Err(@http_payload.InvalidStartLine(_)))
  let r2 = parse(b"HTTP/1.1 100 Continue\r\n\r\nHTTP/1.1 BAD\r\n\r\n")
  assert_true(r2 is Err(@http_payload.InvalidStartLine(_)))
  let raw = b"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked, gzip\r\n\r\nraw"
  assert_false(parse(raw).unwrap().is_chunked())
  let raw2 = b"HTTP/1.1 200 OK\r\nTransfer-Encoding: gzip, chunked\r\n\r\n0\r\n\r\n"
  assert_true(parse(raw2).unwrap().is_chunked())
}

///|
test "H1/H2 decode_chunked rejects trailing garbage after terminator and malformed trailers" {
  let decode = @http_payload.decode_chunked
  let bads = [
    b"4\r\nWiki\r\n0\r\n\r\nEXTRA", b"0\r\n\r\n\r\n", b"0\r\nBadTrailerNoColon\r\n\r\n",
    b"0\r\n:empty-name\r\n\r\n", b"0\r\n folded: bad\r\n\r\n", b"0\r\nNoColon\nX:1\r\n\r\n",
    b"0\r\nA B :1\r\n\r\n",
  ]
  for bad in bads {
    assert_true(decode(bad) is Err(@http_payload.InvalidHeaderLine(_)))
  }
  assert_eq(decode(b"4\r\nWiki\r\n0\r\nX-Checksum: abc\r\n\r\n"), Ok(b"Wiki"))
}

///|
test "extract_entity_body enforces RFC 9112 Content-Length truncation, conflict rejection, and bodiless status codes" {
  let parse = @http_payload.parse_http_response
  let extract = @http_payload.extract_entity_body
  let extra = parse(
    b"HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\nHelloTRAILING_SMUGGLED",
  ).unwrap()
  assert_eq(extract(extra), Ok(b"Hello"))
  let zero_cl = parse(b"HTTP/1.1 200 OK\r\nContent-Length: 0\r\n\r\nsmuggled").unwrap()
  assert_eq(extract(zero_cl), Ok(b""))
  let head_like = parse(
    b"HTTP/1.1 200 OK\r\nContent-Length: 9999999999\r\n\r\n",
  ).unwrap()
  assert_eq(extract(head_like), Ok(b""))
  let short_body = parse(b"HTTP/1.1 200 OK\r\nContent-Length: 20\r\n\r\nshort").unwrap()
  assert_eq(extract(short_body), Ok(b"short"))
  let dup_same = parse(
    b"HTTP/1.1 200 OK\r\nContent-Length: 5, 5\r\nContent-Length: 5\r\n\r\nHelloEXTRA",
  ).unwrap()
  assert_eq(extract(dup_same), Ok(b"Hello"))
  let bad_cls = [
    b"HTTP/1.1 200 OK\r\nContent-Length: 5\r\nContent-Length: 10\r\n\r\nHelloWorld",
    b"HTTP/1.1 200 OK\r\nContent-Length: 5, 6\r\n\r\nHelloWorld", b"HTTP/1.1 200 OK\r\nContent-Length: -1\r\n\r\nHello",
    b"HTTP/1.1 200 OK\r\nContent-Length: abc\r\n\r\nHello", b"HTTP/1.1 200 OK\r\nContent-Length: \r\n\r\nHello",
  ]
  for bad in bad_cls {
    let r = extract(parse(bad).unwrap())
    assert_true(r is Err(@http_payload.InvalidHeaderLine(_)))
  }
  let te_and_cl = parse(
    b"HTTP/1.1 200 OK\r\nContent-Length: 2\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nHello\r\n0\r\n\r\n",
  ).unwrap()
  assert_eq(extract(te_and_cl), Ok(b"Hello"))
  let bodiless = [
    b"HTTP/1.1 204 No Content\r\nContent-Length: 5\r\n\r\nSMUGGLED", b"HTTP/1.1 304 Not Modified\r\nContent-Length: 12\r\n\r\nEXTRA",
    b"HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\n\r\nUPGRADED",
  ]
  bodiless.each(fn(raw) raise {
    assert_eq(extract(parse(raw).unwrap()), Ok(b""))
  })
  let parse_req = @http_payload.parse_http_request
  let extract_req = @http_payload.extract_request_entity_body
  let req_extra = parse_req(
    b"POST /submit HTTP/1.1\r\nHost: example.org\r\nContent-Length: 4\r\n\r\ndataSMUGGLED",
  ).unwrap()
  assert_eq(extract_req(req_extra), Ok(b"data"))
  let req_bad_cl = parse_req(
    b"POST /submit HTTP/1.1\r\nHost: example.org\r\nContent-Length: 4\r\nContent-Length: 8\r\n\r\ndatadata",
  ).unwrap()
  assert_true(
    extract_req(req_bad_cl) is Err(@http_payload.InvalidHeaderLine(_)),
  )
}

///|
test "RFC 9112 smuggling: reject invalid field names and bare CR inside header lines" {
  let parse = @http_payload.parse_http_response
  let bad_resp = [
    b"HTTP/1.1 200 OK\r\nContent-Length : 5\r\n\r\nhello", b"HTTP/1.1 200 OK\r\nX\x00-Bad: 1\r\n\r\n",
    b"HTTP/1.1 200 OK\r\nX\x07-Bad: 1\r\n\r\n", b"HTTP/1.1 200 OK\r\nHost: a\rX-Evil: b\r\n\r\n",
    b"HTTP/1.1 200 OK\r\nHost: a\r\r\n\r\n", b"HTTP/1.1 200 OK\r\nX-Fold: 1\r\n \rbad\r\n\r\n",
  ]
  for bad in bad_resp {
    assert_true(parse(bad) is Err(@http_payload.InvalidHeaderLine(_)))
  }
  let parse_req = @http_payload.parse_http_request
  let bad_req = [
    b"POST / HTTP/1.1\r\nHost: example.org\r\nContent-Length : 5\r\n\r\nhello", b"POST / HTTP/1.1\r\nHost: example.org\r\nX-Bad\x1f: 1\r\n\r\n",
    b"POST / HTTP/1.1\r\nHost: example.org\rX-Evil: 1\r\n\r\n",
  ]
  for bad in bad_req {
    assert_true(parse_req(bad) is Err(@http_payload.InvalidHeaderLine(_)))
  }
  let r = parse_req(b"GET / HTTP/1.1\rX-Evil\r\nHost: example.org\r\n\r\n")
  assert_true(r is Err(@http_payload.InvalidStartLine(_)))
}

///|
test "RFC 9112 §6.3 TE + CL smuggling: duplicate chunked, trailing empty tokens, and non-chunked TE" {
  let parse = @http_payload.parse_http_response
  let extract = @http_payload.extract_entity_body
  let bad_te_resp = [
    b"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked, chunked\r\n\r\n5\r\nhello\r\n0\r\n\r\n",
    b"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nhello\r\n0\r\n\r\n",
    b"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked, \r\n\r\n5\r\nhello\r\n0\r\n\r\n",
    b"HTTP/1.1 200 OK\r\nTransfer-Encoding: \r\n\r\nhello",
  ]
  for raw in bad_te_resp {
    let resp = parse(raw).unwrap()
    assert_false(resp.is_chunked())
    assert_true(extract(resp) is Err(@http_payload.InvalidHeaderLine(_)))
  }
  let parse_req = @http_payload.parse_http_request
  let extract_req = @http_payload.extract_request_entity_body
  let bad_te_req = [
    b"POST / HTTP/1.1\r\nHost: example.org\r\nTransfer-Encoding: chunked, chunked\r\n\r\n5\r\nhello\r\n0\r\n\r\n",
    b"POST / HTTP/1.1\r\nHost: example.org\r\nTransfer-Encoding: chunked,\r\n\r\n5\r\nhello\r\n0\r\n\r\n",
    b"POST / HTTP/1.1\r\nHost: example.org\r\nTransfer-Encoding: gzip\r\nContent-Length: 2\r\n\r\nHelloWorld",
    b"POST / HTTP/1.1\r\nHost: example.org\r\nTransfer-Encoding: gzip\r\n\r\nHelloWorld",
    b"POST / HTTP/1.1\r\nHost: example.org\r\nTransfer-Encoding: chunked, gzip\r\n\r\nraw",
  ]
  for raw in bad_te_req {
    let req = parse_req(raw).unwrap()
    assert_false(req.is_chunked())
    assert_true(extract_req(req) is Err(@http_payload.InvalidHeaderLine(_)))
  }
  let resp_te_gzip_cl = parse(
    b"HTTP/1.1 200 OK\r\nTransfer-Encoding: gzip\r\nContent-Length: 2\r\n\r\nHelloWorld",
  ).unwrap()
  assert_false(resp_te_gzip_cl.is_chunked())
  assert_eq(extract(resp_te_gzip_cl), Ok(b"HelloWorld"))
}

///|
test "RFC 9112 §7.1 chunk-size whitespace and chunk-extension control char hardening" {
  let decode = @http_payload.decode_chunked
  let bads = [
    b" 5\r\nhello\r\n0\r\n\r\n", b"5 \r\nhello\r\n0\r\n\r\n", b"\t5\r\nhello\r\n0\r\n\r\n",
    b"5 ;ext=1\r\nhello\r\n0\r\n\r\n", b"5;ext=1\n\r\nhello\r\n0\r\n\r\n", b"5;ext=1\r\r\nhello\r\n0\r\n\r\n",
    b"5;ext=\x00\r\nhello\r\n0\r\n\r\n", b"5;ext=\x7f\r\nhello\r\n0\r\n\r\n",
  ]
  for bad in bads {
    assert_true(decode(bad) is Err(@http_payload.InvalidChunkSize(_)))
  }
  assert_eq(decode(b"5;ext=\t1\r\nhello\r\n0\r\n\r\n"), Ok(b"hello"))
}

///|
test "parse_http_response tolerates empty field-name lines and non-framing whitespace before colon" {
  let raw = b"HTTP/1.1 200 OK\r\n: frame-ancestors 'self';\r\n: form-action 'self'\r\nContent-Type: text/html\r\nP3P : CP=\"NOI DSP COR\"\r\nX-Custom : value\r\n\r\nhi"
  let parse = @http_payload.parse_http_response
  let resp = parse(raw).unwrap()
  assert_eq(resp.status_code, 200)
  assert_eq(resp.content_type_mime(), Some("text/html"))
  let hv = @http_payload.header_value
  assert_eq(hv(resp.headers, "p3p"), Some("CP=\"NOI DSP COR\""))
  assert_eq((hv(resp.headers, "x-custom"), resp.body), (Some("value"), b"hi"))
  let r1 = parse(b"HTTP/1.1 200 OK\r\nContent-Length : 5\r\n\r\nhello")
  assert_true(r1 is Err(@http_payload.InvalidHeaderLine("Content-Length : 5")))
  let r2 = parse(
    b"HTTP/1.1 200 OK\r\nTransfer-Encoding : chunked\r\n\r\n0\r\n\r\n",
  )
  assert_true(
    r2 is Err(@http_payload.InvalidHeaderLine("Transfer-Encoding : chunked")),
  )
  let r3 = parse(b"HTTP/1.1 200 OK\r\nHost : example.org\r\n\r\n")
  assert_true(r3 is Err(@http_payload.InvalidHeaderLine("Host : example.org")))
}

///|
test "http_payload rejects malformed versions, method tokens, and control chars in values" {
  let parse = @http_payload.parse_http_response
  let bad_resp = [
    b"HTTP/ 200 OK\r\n\r\n", b"HTTP/abc 200 OK\r\n\r\n", b"HTTP/1.10 200 OK\r\n\r\n",
    b"HTTP/1.1 200 O\x00K\r\n\r\n", b"HTTP/1.1 200 OK\r\nX-Bad: a\x00b\r\n\r\n",
    b"HTTP/1.1 200 OK\r\nX-Bad: a\x01b\r\n\r\n", b"HTTP/1.1 200 OK\r\nX-Bad: a\x7fb\r\n\r\n",
    b"HTTP/1.1 200 OK\r\nX-Fold: a\r\n b\x00c\r\n\r\n",
  ]
  bad_resp.each(fn(bad) raise { assert_true(parse(bad) is Err(_)) })
  let parse_req = @http_payload.parse_http_request
  let bad_req = [
    b"G@T / HTTP/1.1\r\nHost: a\r\n\r\n", b"GET / HTTP/abc\r\nHost: a\r\n\r\n", b"GET / HTTP/1.1 extra\r\nHost: a\r\n\r\n",
    b"GET /\x00 HTTP/1.1\r\nHost: a\r\n\r\n", b"GET / HTTP/1.1\r\nX-Bad: a\x00b\r\n\r\n",
  ]
  bad_req.each(fn(bad) raise { assert_true(parse_req(bad) is Err(_)) })
  assert_true(parse(b"HTTP/1.1 200 OK\r\nX-Tab: a\tb\r\n\r\n") is Ok(_))
  assert_true(parse_req(b"M-SEARCH * HTTP/2.0\r\nHost: a\r\n\r\n") is Ok(_))
  let decode = @http_payload.decode_chunked
  let r = decode(b"0\r\nX-Trailer: a\x00b\r\n\r\n")
  assert_true(r is Err(@http_payload.InvalidHeaderLine(_)))
  assert_true(decode(b"0\r\nX-Trailer: a\tb\r\n\r\n") is Ok(b""))
}
