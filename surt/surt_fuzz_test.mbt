///|
fn sf_next(state : UInt64) -> UInt64 {
  state * 6364136223846793005UL + 1442695040888963407UL
}

///|
fn sf_pick(state : UInt64, n : Int32) -> Int32 {
  let _ = if n <= 0 { return 0 } else { () }
  ((state >> 33) & 0x7fffffffUL).to_int() % n
}

///|
fn sf_str(seed : UInt64, max_len : Int32, charset : String) -> String {
  let mut state = seed
  state = sf_next(state)
  let (len, chars) = (sf_pick(state, max_len + 1), charset.to_array())
  let sb = StringBuilder()
  for _ in 0..<len {
    state = sf_next(state)
    sb.write_char(chars[sf_pick(state, chars.length())])
  }
  sb.to_string()
}

///|
fn sf_ctrl(s : String) -> Bool {
  s
  .to_array()
  .any(fn(ch) {
    let c = ch.to_int()
    c <= 32 || c == 127
  })
}

///|
fn sf_v6(seed : UInt64) -> String {
  let mut state = seed
  let sb = StringBuilder()
  for g in 0..<8 {
    let _ = if g > 0 { sb.write_char(':') } else { () }
    state = sf_next(state)
    let val = sf_pick(state, 65536)
    state = sf_next(state)
    let upper = (state & 1UL) == 1UL
    state = sf_next(state)
    let (pad, raw) = (sf_pick(state, 4), val.to_string(radix=16))
    let digits = if upper { raw.to_upper() } else { raw }
    let zeros = if digits == "0" || digits.length() + pad > 4 { 0 } else { pad }
    ignore(Array::makei(zeros, fn(_) { sb.write_char('0') }))
    sb.write_string(digits)
  }
  sb.to_string()
}

///|
fn sf_v4(seed : UInt64) -> String {
  let mut state = seed
  let sb = StringBuilder()
  for i in 0..<4 {
    let _ = if i > 0 { sb.write_char('.') } else { () }
    state = sf_next(state)
    let val = sf_pick(state, 256)
    state = sf_next(state)
    let (pad, raw) = (sf_pick(state, 3), val.to_string())
    let zeros = if raw.length() + pad <= 3 { pad } else { 0 }
    ignore(Array::makei(zeros, fn(_) { sb.write_char('0') }))
    sb.write_string(raw)
  }
  sb.to_string()
}

///|
fn sf_host(seed : UInt64) -> String {
  let mut state = seed
  state = sf_next(state)
  let kind = sf_pick(state, 6)
  let _ = if kind == 0 { return sf_v4(state) } else { () }
  let _ = if kind == 1 { return "[" + sf_v6(state) + "]" } else { () }
  let _ = if kind == 3 { return "%65xample.com" } else { () }
  let _ = if kind == 4 { return "example.org" } else { () }
  let _ = if kind == 5 { return "localhost" } else { () }
  let labels : Array[String] = []
  state = sf_next(state)
  let n = 1 + sf_pick(state, 3)
  for _ in 0..<n {
    state = sf_next(state)
    let (l, sb) = (1 + sf_pick(state, 6), StringBuilder())
    for _ in 0..<l {
      state = sf_next(state)
      let c = sf_pick(state, 36)
      let _ = if c < 26 {
        sb.write_char((97 + c).to_char().unwrap())
      } else {
        sb.write_char((48 + c - 26).to_char().unwrap())
      }
    }
    labels.push(sb.to_string())
  }
  let host = labels.join(".")
  state = sf_next(state)
  if (state & 1UL) == 1UL {
    host + "."
  } else {
    host
  }
}

///|
fn sf_path(seed : UInt64) -> String {
  let mut state = seed
  state = sf_next(state)
  let n = sf_pick(state, 5)
  let _ = if n == 0 { return "/" } else { () }
  let segs : Array[String] = [
    "a", "b", "c", ".", "..", "", "%7e", "%2e", "%2E%2E", "a%2fb", "hello%20world",
    "x y", "A", "0",
  ]
  let sb = StringBuilder()
  for _ in 0..<n {
    state = sf_next(state)
    sb.write_char('/')
    sb.write_string(segs[sf_pick(state, segs.length())])
  }
  state = sf_next(state)
  let _ = if (state & 3UL) == 0UL { sb.write_char('/') } else { () }
  sb.to_string()
}

///|
fn sf_query(seed : UInt64) -> String? {
  let mut state = seed
  state = sf_next(state)
  let _ = if (state & 3UL) == 0UL { return None } else { () }
  let params : Array[String] = [
    "a=1", "b=2", "z=1", "%61=%7e2", "flag", "x=a b", "k=v=w", "a=1", "A=2", "q=%2f",
  ]
  let (n, sb) = (1 + sf_pick(state, 4), StringBuilder())
  for i in 0..<n {
    let _ = if i > 0 { sb.write_char('&') } else { () }
    state = sf_next(state)
    sb.write_string(params[sf_pick(state, params.length())])
  }
  Some(sb.to_string())
}

///|
fn sf_uri(
  scheme : String,
  host : String,
  port : String,
  path : String,
  query : String?,
  fragment : String?,
) -> String {
  let q = query.map(fn(q) { "?" + q }).unwrap_or("")
  let f = fragment.map(fn(f) { "#" + f }).unwrap_or("")
  scheme + "://" + host + port + path + q + f
}

///|
test "surt fuzz: random URI strings never panic and preserve canonicalization invariants" {
  let charset = "abcXYZ019:/?#[]@!$&'()*+,;=-._~% \t\r\n\\\"<>{}|^`中"
  let mut state = 0x123456789abcdef0UL
  for _ in 0..<500 {
    state = sf_next(state)
    let s = sf_str(state, 40, charset)
    state = sf_next(state)
    let t = sf_str(state, 40, charset)
    assert_true(@surt.uris_equivalent(s, s))
    let eq_st = @surt.uris_equivalent(s, t)
    assert_eq(eq_st, @surt.uris_equivalent(t, s))
    if @surt.parse_uri(s) is Ok(u) {
      assert_eq((u.scheme, u.host), (u.scheme.to_lower(), u.host.to_lower()))
      assert_true(u.path.has_prefix("/"))
      let _ = if u.port is Some(p) {
        assert_true(p >= 1 && p <= 65535)
      } else {
        ()
      }
    }
    if @surt.normalize_uri(s) is Ok(n) {
      assert_eq((@surt.normalize_uri(n), @surt.canonical_uri(s)), (Ok(n), n))
      assert_eq(@surt.canonical_uri(n), n)
      assert_true(@surt.uris_equivalent(s, n))
    }
    if @surt.to_surt(s) is Ok(surt) {
      assert_true(surt.length() > 0)
      assert_false(sf_ctrl(surt))
      assert_eq(@surt.to_surt(s), Ok(surt))
    }
  }
}

///|
test "surt fuzz: structured hierarchical URIs normalize idempotently and match case/port variants" {
  let schemes = ["http", "https", "ftp", "ws", "wss"]
  let default_ports = [80, 443, 21, 80, 443]
  let mut state = 0x0fedcba987654321UL
  for _ in 0..<300 {
    state = sf_next(state)
    let si = sf_pick(state, schemes.length())
    let scheme = schemes[si]
    state = sf_next(state)
    let host = sf_host(state)
    state = sf_next(state)
    let port_kind = sf_pick(state, 5)
    let port = if port_kind == 0 {
      ""
    } else if port_kind == 1 {
      ":" + default_ports[si].to_string()
    } else if port_kind == 2 {
      ":"
    } else {
      state = sf_next(state)
      ":" + (1 + sf_pick(state, 65535)).to_string()
    }
    state = sf_next(state)
    let path = sf_path(state)
    state = sf_next(state)
    let query = sf_query(state)
    state = sf_next(state)
    let fragment : String? = [Some("frag"), Some("a b"), Some("%7e"), None][(state &
      3UL).to_int()]
    let uri = sf_uri(scheme, host, port, path, query, fragment)
    let parsed = @surt.parse_uri(uri).unwrap()
    let norm = @surt.normalize_uri(uri).unwrap()
    assert_eq(@surt.normalize_uri(norm), Ok(norm))
    assert_true(@surt.uris_equivalent(uri, norm))
    let surt = @surt.to_surt(uri).unwrap()
    assert_false(sf_ctrl(surt))
    assert_eq(@surt.to_surt(uri), Ok(surt))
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
    let variant = sf_uri(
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
    if query is Some(q) {
      let parts = q.split("&").collect()
      let rev = parts.rev().map(fn(p) { p.to_owned() }).join("&")
      let rev_uri = sf_uri(scheme, host, port, path, Some(rev), fragment)
      assert_eq(@surt.to_surt(rev_uri), Ok(surt))
    }
    let u2 = @surt.parse_uri("http://" + parsed.host + "/").unwrap()
    assert_eq(u2.host, parsed.host)
  }
}

///|
test "surt fuzz: IPv6 RFC 5952 and IPv4 leading-zero canonicalization properties" {
  let mut state = 0xdeadbeefcafebabeUL
  for _ in 0..<200 {
    state = sf_next(state)
    let v6 = sf_v6(state)
    let uri = "http://[" + v6 + "]/a"
    let parsed = @surt.parse_uri(uri).unwrap()
    assert_true(parsed.host.has_prefix("[") && parsed.host.has_suffix("]"))
    let inner = parsed.host[1:parsed.host.length() - 1].to_owned()
    assert_eq(inner, inner.to_lower())
    assert_eq(
      @surt.parse_uri("http://" + parsed.host + "/a").unwrap().host,
      parsed.host,
    )
    let surt = @surt.to_surt(uri).unwrap()
    assert_true(surt.has_prefix(parsed.host + ")/a"))
    assert_eq(@surt.to_surt("http://[" + inner.to_upper() + "]/a"), Ok(surt))
    state = sf_next(state)
    let v4 = sf_v4(state)
    let v4_uri = "http://" + v4 + "/"
    let v4_surt = @surt.to_surt(v4_uri).unwrap()
    let v4_host = v4_surt[0:v4_surt.length() - 2].to_owned()
    assert_eq(@surt.to_surt("http://" + v4_host + "/"), Ok(v4_surt))
    assert_eq(
      @surt.normalize_uri("http://" + v4 + "/"),
      Ok("http://" + v4_host + "/"),
    )
  }
  let bracket_chars = "0123456789abcdefABCDEF:."
  let mut state2 = 0x1122334455667788UL
  for _ in 0..<400 {
    state2 = sf_next(state2)
    let inner = sf_str(state2, 24, bracket_chars)
    let uri = "http://[" + inner + "]/"
    if @surt.parse_uri(uri) is Ok(u) {
      assert_true(u.host.has_prefix("[") && u.host.has_suffix("]"))
      let u2 = @surt.parse_uri("http://" + u.host + "/").unwrap()
      assert_eq(u2.host, u.host)
      assert_true(@surt.to_surt(uri) is Ok(_))
    }
  }
}

///|
test "surt fuzz: non-hierarchical fallback is deterministic and case-normalized" {
  let schemes = ["dns", "urn", "mailto", "file", "tag", "custom+1"]
  let rest_chars = "abcXYZ019:/?#[]@!$&'()*+,;=-._~% "
  let mut state = 0xabcdef0123456789UL
  for _ in 0..<300 {
    state = sf_next(state)
    let scheme = schemes[sf_pick(state, schemes.length())]
    state = sf_next(state)
    let rest = sf_str(state, 30, rest_chars)
    let uri = scheme + ":" + rest
    if @surt.to_surt(uri) is Ok(surt) {
      assert_false(sf_ctrl(surt))
      assert_eq(@surt.to_surt(uri), Ok(surt))
      assert_eq(@surt.to_surt(scheme.to_upper() + ":" + rest), Ok(surt))
      if !rest.has_prefix("//") {
        assert_true(surt.has_prefix(scheme + ":"))
        assert_eq(@surt.to_surt(scheme + ":" + rest.to_upper()), Ok(surt))
      }
    }
  }
  assert_eq(@surt.to_surt("http:///x"), Err(@surt.MissingHost))
  assert_eq(@surt.to_surt("https:///x"), Err(@surt.MissingHost))
  assert_eq(@surt.to_surt("http:foo"), Err(@surt.MissingScheme))
  assert_eq(@surt.to_surt(""), Err(@surt.EmptyUri))
}
