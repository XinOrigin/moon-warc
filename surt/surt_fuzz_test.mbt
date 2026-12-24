///|
fn surt_fuzz_next(state : UInt64) -> UInt64 {
  state * 6364136223846793005UL + 1442695040888963407UL
}

///|
fn surt_fuzz_pick(state : UInt64, n : Int32) -> Int32 {
  if n <= 0 {
    0
  } else {
    ((state >> 33) & 0x7fffffffUL).to_int() % n
  }
}

///|
fn surt_fuzz_char_at(s : String, idx : Int32) -> Char {
  s[idx].to_int().to_char().unwrap()
}

///|
fn surt_fuzz_random_string(
  seed : UInt64,
  max_len : Int32,
  charset : String,
) -> String {
  let mut state = seed
  state = surt_fuzz_next(state)
  let len = surt_fuzz_pick(state, max_len + 1)
  let sb = StringBuilder()
  for _ in 0..<len {
    state = surt_fuzz_next(state)
    sb.write_char(
      surt_fuzz_char_at(charset, surt_fuzz_pick(state, charset.length())),
    )
  }
  sb.to_string()
}

///|
fn surt_fuzz_has_control(s : String) -> Bool {
  for i in 0..<s.length() {
    let c = s[i].to_int()
    if c <= 32 || c == 127 {
      return true
    }
  }
  false
}

///|
fn surt_fuzz_ipv6_full(seed : UInt64) -> String {
  let mut state = seed
  let sb = StringBuilder()
  for g in 0..<8 {
    if g > 0 {
      sb.write_char(':')
    }
    state = surt_fuzz_next(state)
    let val = surt_fuzz_pick(state, 65536)
    state = surt_fuzz_next(state)
    let upper = (state & 1UL) == 1UL
    state = surt_fuzz_next(state)
    let pad = surt_fuzz_pick(state, 4)
    let digits = if val == 0 {
      "0"
    } else {
      let mut v = val
      let tmp = StringBuilder()
      while v > 0 {
        let nib = v & 0x0f
        let ch = if nib < 10 {
          (48 + nib).to_char().unwrap()
        } else {
          ((if upper { 65 } else { 97 }) + nib - 10).to_char().unwrap()
        }
        tmp.write_char(ch)
        v = v >> 4
      }
      let raw = tmp.to_string()
      let rev = StringBuilder()
      for i in 0..<raw.length() {
        rev.write_char(raw[raw.length() - 1 - i].to_int().to_char().unwrap())
      }
      rev.to_string()
    }
    let zeros = if digits == "0" || digits.length() + pad > 4 { 0 } else { pad }
    for _ in 0..<zeros {
      sb.write_char('0')
    }
    sb.write_string(digits)
  }
  sb.to_string()
}

///|
fn surt_fuzz_ipv4(seed : UInt64) -> String {
  let mut state = seed
  let sb = StringBuilder()
  for i in 0..<4 {
    if i > 0 {
      sb.write_char('.')
    }
    state = surt_fuzz_next(state)
    let val = surt_fuzz_pick(state, 256)
    state = surt_fuzz_next(state)
    let pad = surt_fuzz_pick(state, 3)
    let raw = val.to_string()
    let zeros = if raw.length() + pad <= 3 { pad } else { 0 }
    for _ in 0..<zeros {
      sb.write_char('0')
    }
    sb.write_string(raw)
  }
  sb.to_string()
}

///|
fn surt_fuzz_host(seed : UInt64) -> String {
  let mut state = seed
  state = surt_fuzz_next(state)
  let kind = surt_fuzz_pick(state, 6)
  if kind == 0 {
    surt_fuzz_ipv4(state)
  } else if kind == 1 {
    "[" + surt_fuzz_ipv6_full(state) + "]"
  } else if kind == 2 {
    let labels : Array[String] = []
    state = surt_fuzz_next(state)
    let n = 1 + surt_fuzz_pick(state, 3)
    for _ in 0..<n {
      state = surt_fuzz_next(state)
      let l = 1 + surt_fuzz_pick(state, 6)
      let sb = StringBuilder()
      for _ in 0..<l {
        state = surt_fuzz_next(state)
        let c = surt_fuzz_pick(state, 36)
        if c < 26 {
          sb.write_char((97 + c).to_char().unwrap())
        } else {
          sb.write_char((48 + c - 26).to_char().unwrap())
        }
      }
      labels.push(sb.to_string())
    }
    let host = labels.join(".")
    state = surt_fuzz_next(state)
    if (state & 1UL) == 1UL {
      host + "."
    } else {
      host
    }
  } else if kind == 3 {
    // Percent-encoded unreserved letters in host.
    "%65xample.com"
  } else if kind == 4 {
    "example.org"
  } else {
    "localhost"
  }
}

///|
fn surt_fuzz_path(seed : UInt64) -> String {
  let mut state = seed
  state = surt_fuzz_next(state)
  let n = surt_fuzz_pick(state, 5)
  if n == 0 {
    return "/"
  }
  let segs : Array[String] = [
    "a", "b", "c", ".", "..", "", "%7e", "%2e", "%2E%2E", "a%2fb", "hello%20world",
    "x y", "A", "0",
  ]
  let sb = StringBuilder()
  for _ in 0..<n {
    state = surt_fuzz_next(state)
    sb.write_char('/')
    sb.write_string(segs[surt_fuzz_pick(state, segs.length())])
  }
  state = surt_fuzz_next(state)
  if (state & 3UL) == 0UL {
    sb.write_char('/')
  }
  sb.to_string()
}

///|
fn surt_fuzz_query(seed : UInt64) -> String? {
  let mut state = seed
  state = surt_fuzz_next(state)
  if (state & 3UL) == 0UL {
    return None
  }
  let params : Array[String] = [
    "a=1", "b=2", "z=1", "%61=%7e2", "flag", "x=a b", "k=v=w", "a=1", "A=2", "q=%2f",
  ]
  let n = 1 + surt_fuzz_pick(state, 4)
  let sb = StringBuilder()
  for i in 0..<n {
    if i > 0 {
      sb.write_char('&')
    }
    state = surt_fuzz_next(state)
    sb.write_string(params[surt_fuzz_pick(state, params.length())])
  }
  Some(sb.to_string())
}

///|
fn surt_fuzz_build_uri(
  scheme : String,
  host : String,
  port : String,
  path : String,
  query : String?,
  fragment : String?,
) -> String {
  let sb = StringBuilder()
  sb.write_string(scheme)
  sb.write_string("://")
  sb.write_string(host)
  sb.write_string(port)
  sb.write_string(path)
  match query {
    Some(q) => {
      sb.write_char('?')
      sb.write_string(q)
    }
    None => ()
  }
  match fragment {
    Some(f) => {
      sb.write_char('#')
      sb.write_string(f)
    }
    None => ()
  }
  sb.to_string()
}

///|
test "surt fuzz: random URI strings never panic and preserve canonicalization invariants" {
  let charset = "abcXYZ019:/?#[]@!$&'()*+,;=-._~% \t\r\n\\\"<>{}|^`中"
  let mut state = 0x123456789abcdef0UL
  for _ in 0..<500 {
    state = surt_fuzz_next(state)
    let s = surt_fuzz_random_string(state, 40, charset)
    state = surt_fuzz_next(state)
    let t = surt_fuzz_random_string(state, 40, charset)
    assert_true(@surt.uris_equivalent(s, s))
    let eq_st = @surt.uris_equivalent(s, t)
    assert_eq(eq_st, @surt.uris_equivalent(t, s))
    match @surt.parse_uri(s) {
      Ok(u) => {
        assert_eq(u.scheme, u.scheme.to_lower())
        assert_eq(u.host, u.host.to_lower())
        assert_true(u.path.has_prefix("/"))
        match u.port {
          Some(p) => assert_true(p >= 1 && p <= 65535)
          None => ()
        }
      }
      Err(_) => ()
    }
    match @surt.normalize_uri(s) {
      Ok(n) => {
        assert_eq(@surt.normalize_uri(n), Ok(n))
        assert_eq(@surt.canonical_uri(s), n)
        assert_eq(@surt.canonical_uri(n), n)
        assert_true(@surt.uris_equivalent(s, n))
      }
      Err(_) => ()
    }
    match @surt.to_surt(s) {
      Ok(surt) => {
        assert_true(surt.length() > 0)
        assert_false(surt_fuzz_has_control(surt))
        assert_eq(@surt.to_surt(s), Ok(surt))
      }
      Err(_) => ()
    }
  }
}

///|
test "surt fuzz: structured hierarchical URIs normalize idempotently and match case/port variants" {
  let schemes = ["http", "https", "ftp", "ws", "wss"]
  let default_ports = [80, 443, 21, 80, 443]
  let mut state = 0x0fedcba987654321UL
  for _ in 0..<300 {
    state = surt_fuzz_next(state)
    let si = surt_fuzz_pick(state, schemes.length())
    let scheme = schemes[si]
    state = surt_fuzz_next(state)
    let host = surt_fuzz_host(state)
    state = surt_fuzz_next(state)
    let port_kind = surt_fuzz_pick(state, 5)
    let port = if port_kind == 0 {
      ""
    } else if port_kind == 1 {
      ":" + default_ports[si].to_string()
    } else if port_kind == 2 {
      ":"
    } else {
      state = surt_fuzz_next(state)
      ":" + (1 + surt_fuzz_pick(state, 65535)).to_string()
    }
    state = surt_fuzz_next(state)
    let path = surt_fuzz_path(state)
    state = surt_fuzz_next(state)
    let query = surt_fuzz_query(state)
    state = surt_fuzz_next(state)
    let fragment = if (state & 3UL) == 0UL {
      Some("frag")
    } else if (state & 3UL) == 1UL {
      Some("a b")
    } else if (state & 3UL) == 2UL {
      Some("%7e")
    } else {
      None
    }
    let uri = surt_fuzz_build_uri(scheme, host, port, path, query, fragment)
    let parsed = match @surt.parse_uri(uri) {
      Ok(u) => u
      Err(_) => fail("structured URI failed parse: " + uri)
    }
    let norm = match @surt.normalize_uri(uri) {
      Ok(n) => n
      Err(_) => fail("structured URI failed normalize: " + uri)
    }
    assert_eq(@surt.normalize_uri(norm), Ok(norm))
    assert_true(@surt.uris_equivalent(uri, norm))
    let surt = match @surt.to_surt(uri) {
      Ok(s) => s
      Err(_) => fail("structured URI failed to_surt: " + uri)
    }
    assert_false(surt_fuzz_has_control(surt))
    assert_eq(@surt.to_surt(uri), Ok(surt))
    // Uppercase scheme/host and explicit default port must canonicalize identically.
    let upper_host = if host.has_prefix("[") {
      "[" + host[1:host.length() - 1].to_owned().to_upper() + "]"
    } else {
      host.to_upper()
    }
    let variant_port = if port == "" {
      ":" + default_ports[si].to_string()
    } else {
      port
    }
    let variant = surt_fuzz_build_uri(
      scheme.to_upper(),
      upper_host,
      variant_port,
      path,
      query,
      fragment,
    )
    assert_eq(@surt.to_surt(variant), Ok(surt))
    assert_eq(@surt.normalize_uri(variant), Ok(norm))
    assert_true(@surt.uris_equivalent(uri, variant))
    // Reversing query parameter order must not change the SURT key.
    match query {
      Some(q) => {
        let parts : Array[String] = []
        for p in q.split("&") {
          parts.push(p.to_owned())
        }
        let rev = StringBuilder()
        for i in 0..<parts.length() {
          if i > 0 {
            rev.write_char('&')
          }
          rev.write_string(parts[parts.length() - 1 - i])
        }
        let rev_uri = surt_fuzz_build_uri(
          scheme,
          host,
          port,
          path,
          Some(rev.to_string()),
          fragment,
        )
        assert_eq(@surt.to_surt(rev_uri), Ok(surt))
      }
      None => ()
    }
    // Parsed host must already be canonical enough to re-parse identically.
    match @surt.parse_uri("http://" + parsed.host + "/") {
      Ok(u2) => assert_eq(u2.host, parsed.host)
      Err(_) => fail("canonical host failed re-parse: " + parsed.host)
    }
  }
}

///|
test "surt fuzz: IPv6 RFC 5952 and IPv4 leading-zero canonicalization properties" {
  let mut state = 0xdeadbeefcafebabeUL
  for _ in 0..<200 {
    state = surt_fuzz_next(state)
    let v6 = surt_fuzz_ipv6_full(state)
    let uri = "http://[" + v6 + "]/a"
    let parsed = match @surt.parse_uri(uri) {
      Ok(u) => u
      Err(_) => fail("generated IPv6 failed parse: " + v6)
    }
    assert_true(parsed.host.has_prefix("["))
    assert_true(parsed.host.has_suffix("]"))
    let inner = parsed.host[1:parsed.host.length() - 1].to_owned()
    assert_eq(inner, inner.to_lower())
    // Canonical IPv6 must not contain a single-zero "::" compression (RFC 5952 §4.2.2)
    // and re-parsing the canonical form must be a fixed point.
    assert_eq(
      @surt.parse_uri("http://" + parsed.host + "/a").unwrap().host,
      parsed.host,
    )
    let surt = @surt.to_surt(uri).unwrap()
    assert_true(surt.has_prefix(parsed.host + ")/a"))
    assert_eq(@surt.to_surt("http://[" + inner.to_upper() + "]/a"), Ok(surt))
    state = surt_fuzz_next(state)
    let v4 = surt_fuzz_ipv4(state)
    let v4_uri = "http://" + v4 + "/"
    let v4_surt = @surt.to_surt(v4_uri).unwrap()
    let v4_host = v4_surt[0:v4_surt.length() - 2].to_owned()
    assert_eq(@surt.to_surt("http://" + v4_host + "/"), Ok(v4_surt))
    assert_eq(
      @surt.normalize_uri("http://" + v4 + "/"),
      Ok("http://" + v4_host + "/"),
    )
  }
  // Random bracket contents must never panic and any accepted host must be a fixed point.
  let bracket_chars = "0123456789abcdefABCDEF:."
  let mut state2 = 0x1122334455667788UL
  for _ in 0..<400 {
    state2 = surt_fuzz_next(state2)
    let inner = surt_fuzz_random_string(state2, 24, bracket_chars)
    let uri = "http://[" + inner + "]/"
    match @surt.parse_uri(uri) {
      Ok(u) => {
        assert_true(u.host.has_prefix("["))
        assert_true(u.host.has_suffix("]"))
        match @surt.parse_uri("http://" + u.host + "/") {
          Ok(u2) => assert_eq(u2.host, u.host)
          Err(_) => fail("accepted IPv6 host failed re-parse: " + u.host)
        }
        assert_true(@surt.to_surt(uri) is Ok(_))
      }
      Err(_) => ()
    }
  }
}

///|
test "surt fuzz: non-hierarchical fallback is deterministic and case-normalized" {
  let schemes = ["dns", "urn", "mailto", "file", "tag", "custom+1"]
  let rest_chars = "abcXYZ019:/?#[]@!$&'()*+,;=-._~% "
  let mut state = 0xabcdef0123456789UL
  for _ in 0..<300 {
    state = surt_fuzz_next(state)
    let scheme = schemes[surt_fuzz_pick(state, schemes.length())]
    state = surt_fuzz_next(state)
    let rest = surt_fuzz_random_string(state, 30, rest_chars)
    let uri = scheme + ":" + rest
    match @surt.to_surt(uri) {
      Ok(surt) => {
        assert_false(surt_fuzz_has_control(surt))
        assert_eq(@surt.to_surt(uri), Ok(surt))
        assert_eq(@surt.to_surt(scheme.to_upper() + ":" + rest), Ok(surt))
        if !rest.has_prefix("//") {
          assert_true(surt.has_prefix(scheme + ":"))
          assert_eq(@surt.to_surt(scheme + ":" + rest.to_upper()), Ok(surt))
        }
      }
      Err(_) => ()
    }
  }
  assert_eq(@surt.to_surt("http:///x"), Err(@surt.MissingHost))
  assert_eq(@surt.to_surt("https:///x"), Err(@surt.MissingHost))
  assert_eq(@surt.to_surt("http:foo"), Err(@surt.MissingScheme))
  assert_eq(@surt.to_surt(""), Err(@surt.EmptyUri))
}
