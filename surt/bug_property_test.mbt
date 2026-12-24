///|
fn bugprop_surt_next(state : UInt64) -> UInt64 {
  state * 6364136223846793005UL + 1442695040888963407UL
}

///|
fn bugprop_surt_pick(state : UInt64, n : Int32) -> Int32 {
  if n <= 0 {
    0
  } else {
    ((state >> 33) & 0x7fffffffUL).to_int() % n
  }
}

///|
fn bugprop_surt_str(seed : UInt64, max_len : Int32, charset : String) -> String {
  let mut state = seed
  state = bugprop_surt_next(state)
  let len = bugprop_surt_pick(state, max_len + 1)
  let sb = StringBuilder()
  for _ in 0..<len {
    state = bugprop_surt_next(state)
    let idx = bugprop_surt_pick(state, charset.length())
    sb.write_char(charset[idx].to_int().to_char().unwrap())
  }
  sb.to_string()
}

///|
fn bugprop_surt_is_ascii(s : String) -> Bool {
  for i in 0..<s.length() {
    if s[i].to_int() > 127 {
      return false
    }
  }
  true
}

///|
fn bugprop_surt_hex_upper_nibble(n : Int32) -> Char {
  let v = n & 0x0f
  if v < 10 {
    (48 + v).to_char().unwrap()
  } else {
    (65 + v - 10).to_char().unwrap()
  }
}

///|
fn bugprop_surt_percent_utf8(s : String) -> String {
  let sb = StringBuilder()
  for ch in s {
    let code = ch.to_int()
    if code <= 0x7f {
      sb.write_char('%')
      sb.write_char(bugprop_surt_hex_upper_nibble((code >> 4) & 0x0f))
      sb.write_char(bugprop_surt_hex_upper_nibble(code & 0x0f))
    } else if code <= 0x7ff {
      let b0 = 0xc0 | ((code >> 6) & 0x1f)
      let b1 = 0x80 | (code & 0x3f)
      sb.write_char('%')
      sb.write_char(bugprop_surt_hex_upper_nibble((b0 >> 4) & 0x0f))
      sb.write_char(bugprop_surt_hex_upper_nibble(b0 & 0x0f))
      sb.write_char('%')
      sb.write_char(bugprop_surt_hex_upper_nibble((b1 >> 4) & 0x0f))
      sb.write_char(bugprop_surt_hex_upper_nibble(b1 & 0x0f))
    } else if code <= 0xffff {
      let b0 = 0xe0 | ((code >> 12) & 0x0f)
      let b1 = 0x80 | ((code >> 6) & 0x3f)
      let b2 = 0x80 | (code & 0x3f)
      for b in [b0, b1, b2] {
        sb.write_char('%')
        sb.write_char(bugprop_surt_hex_upper_nibble((b >> 4) & 0x0f))
        sb.write_char(bugprop_surt_hex_upper_nibble(b & 0x0f))
      }
    } else {
      let b0 = 0xf0 | ((code >> 18) & 0x07)
      let b1 = 0x80 | ((code >> 12) & 0x3f)
      let b2 = 0x80 | ((code >> 6) & 0x3f)
      let b3 = 0x80 | (code & 0x3f)
      for b in [b0, b1, b2, b3] {
        sb.write_char('%')
        sb.write_char(bugprop_surt_hex_upper_nibble((b >> 4) & 0x0f))
        sb.write_char(bugprop_surt_hex_upper_nibble(b & 0x0f))
      }
    }
  }
  sb.to_string()
}

///|
fn bugprop_surt_hex_lower(v : Int32) -> String {
  if v == 0 {
    return "0"
  }
  let digits = "0123456789abcdef"
  let sb = StringBuilder()
  let mut started = false
  let mut shift = 12
  while shift >= 0 {
    let nib = (v >> shift) & 0x0f
    if nib != 0 || started {
      sb.write_char(digits[nib].to_int().to_char().unwrap())
      started = true
    }
    shift = shift - 4
  }
  sb.to_string()
}

///|
fn bugprop_surt_hex_raw(v : Int32, upper : Bool, pad : Int32) -> String {
  let digits = if upper { "0123456789ABCDEF" } else { "0123456789abcdef" }
  let sb = StringBuilder()
  let mut shift = 12
  while shift >= 0 {
    let nib = (v >> shift) & 0x0f
    sb.write_char(digits[nib].to_int().to_char().unwrap())
    shift = shift - 4
  }
  let full = sb.to_string()
  let mut start = 0
  while start < 3 && full[start] == '0' {
    start = start + 1
  }
  let trimmed = full[start:4].to_owned()
  let max_pad = 4 - trimmed.length()
  let actual_pad = if pad > max_pad { max_pad } else { pad }
  let out = StringBuilder()
  for _ in 0..<actual_pad {
    out.write_char('0')
  }
  out.write_string(trimmed)
  out.to_string()
}

///|
fn bugprop_surt_ipv6_canonical(groups : FixedArray[Int32]) -> String {
  let mut best_start = -1
  let mut best_len = 0
  let mut i = 0
  while i < 8 {
    if groups[i] == 0 {
      let start = i
      while i < 8 && groups[i] == 0 {
        i = i + 1
      }
      let len = i - start
      if len > best_len {
        best_len = len
        best_start = start
      }
    } else {
      i = i + 1
    }
  }
  if best_len < 2 {
    best_start = -1
    best_len = 0
  }
  let sb = StringBuilder()
  sb.write_char('[')
  let mut idx = 0
  while idx < 8 {
    if idx == best_start {
      sb.write_string("::")
      idx = idx + best_len
      continue
    }
    if idx > 0 && !(best_start != -1 && idx == best_start + best_len) {
      sb.write_char(':')
    }
    sb.write_string(bugprop_surt_hex_lower(groups[idx]))
    idx = idx + 1
  }
  sb.write_char(']')
  sb.to_string()
}

///|
fn bugprop_surt_ipv6_render(
  groups : FixedArray[Int32],
  comp_start : Int32,
  comp_len : Int32,
  upper : Bool,
  pad : Int32,
) -> String {
  let sb = StringBuilder()
  let mut idx = 0
  while idx < 8 {
    if comp_len > 0 && idx == comp_start {
      sb.write_string("::")
      idx = idx + comp_len
      continue
    }
    if idx > 0 && !(comp_len > 0 && idx == comp_start + comp_len) {
      sb.write_char(':')
    }
    sb.write_string(bugprop_surt_hex_raw(groups[idx], upper, pad))
    idx = idx + 1
  }
  sb.to_string()
}

///|
fn bugprop_surt_ipv6_groups(seed : UInt64) -> FixedArray[Int32] {
  let mut state = seed
  let groups = FixedArray::make(8, 0)
  for i in 0..<8 {
    state = bugprop_surt_next(state)
    if bugprop_surt_pick(state, 2) == 0 {
      groups[i] = 0
    } else {
      state = bugprop_surt_next(state)
      groups[i] = 1 + bugprop_surt_pick(state, 65535)
    }
  }
  groups
}

///|
test "bug v0.8.4: normalize_uri applies RFC 3986 case, port, percent, and dot-segment rules" {
  let seg_chars = "abcxyz0123-._~"
  for seed in 0..<24 {
    let mut state = (seed.to_uint64() + 1UL) * 0x9e3779b97f4a7c15UL
    state = bugprop_surt_next(state)
    let s1 = "a" + bugprop_surt_str(state, 5, seg_chars)
    state = bugprop_surt_next(state)
    let s2 = "b" + bugprop_surt_str(state, 5, seg_chars)
    state = bugprop_surt_next(state)
    let s3 = "c" + bugprop_surt_str(state, 5, seg_chars)
    let canonical = "http://example.org/" + s1 + "/" + s2 + "/" + s3 + "?k=~"
    let first = s1[0].to_int()
    let pct = "%" +
      bugprop_surt_hex_upper_nibble((first >> 4) & 0x0f).to_string() +
      bugprop_surt_hex_upper_nibble(first & 0x0f).to_string()
    let variant = "HTTP://EXAMPLE.ORG:80/" +
      pct +
      s1[1:s1.length()].to_owned() +
      "/./" +
      s2 +
      "/../" +
      s2 +
      "/" +
      s3 +
      "?k=%7e"
    assert_eq(@surt.normalize_uri(variant), Ok(canonical))
    assert_eq(@surt.normalize_uri(canonical), Ok(canonical))
    assert_true(@surt.uris_equivalent(variant, canonical))
    assert_true(
      !@surt.uris_equivalent(
        "https://example.org/" + s1 + "/" + s2 + "/" + s3 + "?k=~",
        canonical,
      ),
    )
    assert_true(!@surt.uris_equivalent(canonical + "&x=1", canonical))
    let ipv4 = "http://010.000.000.001/" + s1
    assert_eq(@surt.normalize_uri(ipv4), Ok("http://10.0.0.1/" + s1))
    let https = "HTTPS://Example.ORG:443/" + s1
    assert_eq(@surt.normalize_uri(https), Ok("https://example.org/" + s1))
  }
}

///|
test "bug v0.8.4: canonical_uri and uris_equivalent normalize non-hierarchical URIs" {
  let schemes = ["dns", "urn", "mailto", "tag", "x-custom"]
  let rest_chars = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~"
  for seed in 0..<24 {
    let mut state = (seed.to_uint64() + 3UL) * 0x9e3779b97f4a7c15UL
    state = bugprop_surt_next(state)
    let scheme = schemes[bugprop_surt_pick(state, schemes.length())]
    state = bugprop_surt_next(state)
    let rest = "a" + bugprop_surt_str(state, 12, rest_chars)
    let first = rest[0].to_int()
    let pct = "%" +
      bugprop_surt_hex_upper_nibble((first >> 4) & 0x0f).to_string() +
      bugprop_surt_hex_upper_nibble(first & 0x0f).to_string()
    let canonical = scheme + ":" + rest
    let variant = scheme.to_upper() +
      ":" +
      pct +
      rest[1:rest.length()].to_owned()
    assert_eq(@surt.canonical_uri(variant), canonical)
    assert_eq(@surt.canonical_uri(canonical), canonical)
    assert_true(@surt.uris_equivalent(variant, canonical))
    assert_true(!@surt.uris_equivalent("other:" + rest, canonical))
  }
}

///|
test "bug v0.8.5: parse_uri accepts empty ports per RFC 3986 section 3.2.3" {
  for seed in 0..<24 {
    let mut state = (seed.to_uint64() + 5UL) * 0x9e3779b97f4a7c15UL
    state = bugprop_surt_next(state)
    let host = "h" +
      bugprop_surt_str(state, 8, "abcdefghijklmnopqrstuvwxyz0123456789") +
      ".example"
    let path = "/p" + bugprop_surt_str(state, 6, "abcdef0123456789")
    let raw = "http://" + host + ":/" + path[1:path.length()].to_owned()
    match @surt.parse_uri(raw) {
      Ok(uri) => {
        assert_eq(uri.port, None)
        assert_eq(uri.host, host)
        assert_eq(uri.path, path)
      }
      Err(e) => fail("empty port rejected: \{Debug::to_repr(e).to_string()}")
    }
    assert_eq(@surt.normalize_uri(raw), Ok("http://" + host + path))
    let explicit = "https://" + host + ":443" + path
    match @surt.parse_uri(explicit) {
      Ok(uri) => assert_eq(uri.port, Some(443))
      Err(e) => fail("explicit port rejected: \{Debug::to_repr(e).to_string()}")
    }
    assert_eq(@surt.normalize_uri(explicit), Ok("https://" + host + path))
  }
}

///|
test "bug v0.8.5: parse_uri validates bracketed IPv6 literals and rejects unbracketed multi-colon hosts" {
  for seed in 0..<24 {
    let mut state = (seed.to_uint64() + 7UL) * 0x9e3779b97f4a7c15UL
    state = bugprop_surt_next(state)
    let groups = bugprop_surt_ipv6_groups(state)
    let expected = bugprop_surt_ipv6_canonical(groups)
    let raw = bugprop_surt_ipv6_render(
      groups,
      0,
      0,
      seed % 2 == 0,
      bugprop_surt_pick(state, 4),
    )
    let uri = "http://[" + raw + "]:8080/x"
    match @surt.parse_uri(uri) {
      Ok(parsed) => {
        assert_eq(parsed.host, expected)
        assert_eq(parsed.port, Some(8080))
      }
      Err(e) => fail("valid IPv6 rejected: \{Debug::to_repr(e).to_string()}")
    }
    assert_eq(@surt.normalize_uri(uri), Ok("http://" + expected + ":8080/x"))
    assert_eq(@surt.to_surt(uri), Ok(expected + ":8080)/x"))
    let invalid = [
      ":::", "1:2:3:4:5:6:7:8:9", "12345::", "gggg::1", "1:2:3:4:5:6:7", "1:2:3:4:5:6:7:8::",
      "::1::2", "1::2::3", "1.2.3.4.5::", "1:2:3:4:5:6:7:256.1.1.1", "1:2:3:4:5:6:7:01.2.3.4",
    ]
    for bad in invalid {
      assert_true(
        @surt.parse_uri("http://[" + bad + "]/") is Err(@surt.MissingHost(_)),
      )
    }
    assert_true(
      @surt.parse_uri("http://2001:db8::1/") is Err(@surt.MissingHost(_)),
    )
    assert_true(
      @surt.parse_uri("http://[::1]extra/") is Err(@surt.MissingHost(_)),
    )
  }
}

///|
test "bug v0.8.5: IPv6 literals canonicalize per RFC 5952 longest leftmost zero compression" {
  for seed in 0..<32 {
    let mut state = (seed.to_uint64() + 9UL) * 0x9e3779b97f4a7c15UL
    state = bugprop_surt_next(state)
    let groups = bugprop_surt_ipv6_groups(state)
    let expected = bugprop_surt_ipv6_canonical(groups)
    let mut comp_start = -1
    let mut comp_len = 0
    let mut i = 0
    while i < 8 {
      if groups[i] == 0 {
        let start = i
        while i < 8 && groups[i] == 0 {
          i = i + 1
        }
        if i - start > comp_len {
          comp_len = i - start
          comp_start = start
        }
      } else {
        i = i + 1
      }
    }
    let raw = bugprop_surt_ipv6_render(
      groups,
      comp_start,
      comp_len,
      seed % 2 == 1,
      bugprop_surt_pick(state, 4),
    )
    match @surt.parse_uri("http://[" + raw + "]/") {
      Ok(parsed) => assert_eq(parsed.host, expected)
      Err(e) => fail("IPv6 parse failed: \{Debug::to_repr(e).to_string()}")
    }
    match @surt.parse_uri("http://" + expected + "/") {
      Ok(parsed) => assert_eq(parsed.host, expected)
      Err(e) =>
        fail("canonical IPv6 reparse failed: \{Debug::to_repr(e).to_string()}")
    }
  }
}

///|
test "bug v0.8.5: to_surt normalizes percent-encoding on host, path, and query" {
  let seg_chars = "abcxyz0123-._~"
  for seed in 0..<24 {
    let mut state = (seed.to_uint64() + 11UL) * 0x9e3779b97f4a7c15UL
    state = bugprop_surt_next(state)
    let s1 = "a" + bugprop_surt_str(state, 5, seg_chars)
    state = bugprop_surt_next(state)
    let s2 = "b" + bugprop_surt_str(state, 5, seg_chars)
    let canonical = "http://example.org/" + s1 + "/" + s2 + "?a=~&b=1"
    let first = s1[0].to_int()
    let pct = "%" +
      bugprop_surt_hex_upper_nibble((first >> 4) & 0x0f).to_string() +
      bugprop_surt_hex_upper_nibble(first & 0x0f).to_string()
    let variants = [
      "http://ex%61mple.org/" + s1 + "/" + s2 + "?a=%7e&b=1",
      "http://example.org/" +
      pct +
      s1[1:s1.length()].to_owned() +
      "/" +
      s2 +
      "?a=%7E&b=1",
      "http://example.org/" + s1 + "/%2e/" + s2 + "?b=1&a=~",
      "http://example.org/" + s1 + "/x/%2e%2e/" + s2 + "?a=~&b=1",
    ]
    let expected = @surt.to_surt(canonical).unwrap()
    for v in variants {
      assert_eq(@surt.to_surt(v), Ok(expected))
    }
    let reserved = "http://example.org/a%2fb/" + s1
    let reserved_upper = "http://example.org/a%2Fb/" + s1
    assert_eq(@surt.to_surt(reserved), @surt.to_surt(reserved_upper))
  }
}

///|
test "bug v0.8.5: IPv4 SURT and normalize_uri strip leading zeros from octets" {
  for seed in 0..<24 {
    let mut state = (seed.to_uint64() + 13UL) * 0x9e3779b97f4a7c15UL
    state = bugprop_surt_next(state)
    let octets = FixedArray::make(4, 0)
    let padded = FixedArray::make(4, "")
    for i in 0..<4 {
      state = bugprop_surt_next(state)
      let v = bugprop_surt_pick(state, 100)
      octets[i] = v
      state = bugprop_surt_next(state)
      let digits = v.to_string()
      let max_zeros = 3 - digits.length()
      let zeros = 1 + bugprop_surt_pick(state, max_zeros)
      let sb = StringBuilder()
      for _ in 0..<zeros {
        sb.write_char('0')
      }
      sb.write_string(digits)
      padded[i] = sb.to_string()
    }
    let ip_padded = padded[0] +
      "." +
      padded[1] +
      "." +
      padded[2] +
      "." +
      padded[3]
    let ip_norm = octets[0].to_string() +
      "." +
      octets[1].to_string() +
      "." +
      octets[2].to_string() +
      "." +
      octets[3].to_string()
    assert_eq(
      @surt.normalize_uri("http://" + ip_padded + "/x"),
      Ok("http://" + ip_norm + "/x"),
    )
    assert_eq(@surt.to_surt("http://" + ip_padded + "/x"), Ok(ip_norm + ")/x"))
  }
}

///|
test "bug PR#25: non-hierarchical to_surt fallback canonicalizes scheme, path, and query" {
  let schemes = ["dns", "urn", "file", "mailto", "x-custom"]
  let path_chars = "abcdefghijklmnopqrstuvwxyz0123456789./-"
  for seed in 0..<24 {
    let mut state = (seed.to_uint64() + 15UL) * 0x9e3779b97f4a7c15UL
    state = bugprop_surt_next(state)
    let scheme = schemes[bugprop_surt_pick(state, schemes.length())]
    state = bugprop_surt_next(state)
    let path = "p" + bugprop_surt_str(state, 10, path_chars)
    let raw = scheme.to_upper() + ":" + path.to_upper() + "?b=2&a=1"
    let expected = scheme + ":" + path.to_lower() + "?a=1&b=2"
    assert_eq(@surt.to_surt(raw), Ok(expected))
    assert_eq(@surt.to_surt("file:///a/b"), Ok("file:/a/b"))
    assert_true(
      @surt.to_surt("http:example.org") is Err(@surt.MissingScheme(_)),
    )
    assert_true(
      @surt.to_surt("https:example.org") is Err(@surt.MissingScheme(_)),
    )
  }
}

///|
test "bug PR#35: non-hierarchical to_surt percent-encodes path and query components" {
  let bad_chars = " \t\u0001\u007f"
  for seed in 0..<24 {
    let mut state = (seed.to_uint64() + 17UL) * 0x9e3779b97f4a7c15UL
    state = bugprop_surt_next(state)
    let bad = bad_chars[bugprop_surt_pick(state, bad_chars.length())]
      .to_int()
      .to_char()
      .unwrap()
    let path = "a" + bad.to_string() + "b"
    let query = "k=v" + bad.to_string() + "x"
    let raw = "dns:" + path + "?" + query
    match @surt.to_surt(raw) {
      Ok(out) => {
        assert_true(bugprop_surt_is_ascii(out))
        for i in 0..<out.length() {
          let c = out[i].to_int()
          assert_true(c > 32 && c != 127)
        }
        assert_true(out.contains("%"))
      }
      Err(e) =>
        fail(
          "non-hierarchical to_surt failed: \{Debug::to_repr(e).to_string()}",
        )
    }
    assert_eq(@surt.to_surt("dns:a b"), Ok("dns:a%20b"))
    assert_eq(@surt.to_surt("mailto:a\tb"), Ok("mailto:a%09b"))
  }
}

///|
test "bug PR#39: raw non-ASCII URI code points are percent-encoded as uppercase UTF-8" {
  let non_ascii = "路径值中文日本語한국어éüñ🚀"
  let pool : Array[Char] = []
  for ch in non_ascii {
    pool.push(ch)
  }
  for seed in 0..<24 {
    let mut state = (seed.to_uint64() + 19UL) * 0x9e3779b97f4a7c15UL
    state = bugprop_surt_next(state)
    let len = 1 + bugprop_surt_pick(state, 6)
    let sb = StringBuilder()
    for _ in 0..<len {
      state = bugprop_surt_next(state)
      let idx = bugprop_surt_pick(state, pool.length())
      sb.write_char(pool[idx])
    }
    let s = sb.to_string()
    let encoded = bugprop_surt_percent_utf8(s)
    let raw = "http://example.org/" + s + "?q=" + s
    let canonical = "http://example.org/" + encoded + "?q=" + encoded
    assert_eq(@surt.normalize_uri(raw), Ok(canonical))
    assert_true(@surt.uris_equivalent(raw, canonical))
    assert_eq(@surt.canonical_uri(raw), @surt.canonical_uri(canonical))
    match @surt.to_surt(raw) {
      Ok(out) => {
        assert_true(bugprop_surt_is_ascii(out))
        assert_eq(@surt.to_surt(canonical), Ok(out))
      }
      Err(e) =>
        fail("non-ASCII to_surt failed: \{Debug::to_repr(e).to_string()}")
    }
    let host_raw = "http://" + s + ".example/x"
    let host_encoded = "http://" + encoded + ".example/x"
    assert_eq(@surt.normalize_uri(host_raw), @surt.normalize_uri(host_encoded))
    assert_true(@surt.uris_equivalent(host_raw, host_encoded))
  }
}
