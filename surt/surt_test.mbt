///|
test "parse_uri components" {
  match @surt.parse_uri("https://user@Docs.Example.com:8443/a/b?k=v#frag") {
    Ok(u) => {
      assert_eq(u.scheme, "https")
      assert_eq(u.userinfo, Some("user"))
      assert_eq(u.host, "docs.example.com")
      assert_eq(u.port, Some(8443))
      assert_eq(u.path, "/a/b")
      assert_eq(u.query, Some("k=v"))
      assert_eq(u.fragment, Some("frag"))
    }
    Err(_) => fail("unexpected URI parse error")
  }
}

///|
test "to_surt canonicalization rules" {
  assert_eq(
    @surt.to_surt("https://docs.example.com:443/a/./b/../c?z=1&a=2#top"),
    Ok("com,example,docs)/a/c?a=2&z=1"),
  )
  assert_eq(@surt.to_surt("HTTP://Example.COM:80"), Ok("com,example)/"))
  assert_eq(
    @surt.to_surt("http://api.example.com:8080/v1/items/"),
    Ok("com,example,api:8080)/v1/items/"),
  )
  assert_eq(
    @surt.to_surt("https://example.org/a/b/../../.."),
    Ok("org,example)/"),
  )
  assert_eq(@surt.to_surt("https://example.org/a/b/.."), Ok("org,example)/a"))
  assert_eq(@surt.to_surt("https://example.org./foo"), Ok("org,example)/foo"))
}

///|
test "to_surt IPv4 IPv6 and query edge cases" {
  assert_eq(
    @surt.to_surt("http://192.0.2.10:80/status?b=2&a=1&b=1"),
    Ok("192.0.2.10)/status?a=1&b=1&b=2"),
  )
  assert_eq(
    @surt.to_surt("http://[::1]:8080/metrics?flag&&k=v"),
    Ok("[::1]:8080)/metrics?flag&k=v"),
  )
  assert_eq(
    @surt.to_surt("https://example.com/?#only-frag"),
    Ok("com,example)/"),
  )
}

///|
test "surt error rejection cases" {
  assert_eq(@surt.to_surt(""), Err(@surt.EmptyUri))
  assert_eq(@surt.to_surt("   "), Err(@surt.EmptyUri))
  assert_eq(@surt.to_surt("example.com/no-scheme"), Err(@surt.MissingScheme))
  assert_eq(@surt.to_surt("http:///missing-host"), Err(@surt.MissingHost))
  assert_eq(@surt.to_surt("http://user@/missing-host"), Err(@surt.MissingHost))
  assert_true(@surt.to_surt("http://example.com:99999/") is Err(_))
  assert_true(@surt.to_surt("http://example.com:abc/") is Err(_))
  assert_true(@surt.to_surt("http://example.com:0/") is Err(_))
}

///|
test "to_surt query lexical vs shortlex ordering" {
  assert_eq(
    @surt.to_surt("https://example.com/search?z=1&alpha=2&a=3"),
    Ok("com,example)/search?a=3&alpha=2&z=1"),
  )
}

///|
test "to_surt strips ftp default port and normalizes single label host" {
  assert_eq(
    @surt.to_surt("ftp://files.example.org:21/pub/./warc/../archive.warc"),
    Ok("org,example,files)/pub/archive.warc"),
  )
  assert_eq(
    @surt.to_surt("http://localhost:8000/health"),
    Ok("localhost:8000)/health"),
  )
}

///|
test "parse_uri preserves non-default port and query without path" {
  match @surt.parse_uri("https://example.org?page=2#sec") {
    Ok(u) => {
      assert_eq(u.path, "/")
      assert_eq(u.query, Some("page=2"))
      assert_eq(u.fragment, Some("sec"))
    }
    Err(_) => fail("unexpected URI parse error")
  }
}

///|
test "to_surt percent-encodes whitespace and control characters for CDXJ round-trip safety" {
  assert_eq(
    @surt.to_surt("https://example.org/hello world?q=a b&a=1"),
    Ok("org,example)/hello%20world?a=1&q=a%20b"),
  )
  assert_eq(
    @surt.to_surt("https://example.org/a\tb?x=1&x=2"),
    Ok("org,example)/a%09b?x=1&x=2"),
  )
  assert_true(
    @surt.parse_uri("example.org/no-scheme") is Err(@surt.MissingScheme),
  )
  assert_true(@surt.parse_uri("https://") is Err(@surt.MissingHost))
  match @surt.parse_uri("https://example.org:") {
    Ok(u) => assert_eq(u.port, None)
    Err(_) => fail("empty port should parse as None per RFC 3986 §3.2.3")
  }
  assert_true(@surt.parse_uri("https://[2001:db8::1]:8443/v6") is Ok(_))
}

///|
test "S6 to_surt canonicalizes leading zeros in 4-part decimal IPv4 hosts" {
  assert_eq(@surt.to_surt("http://192.000.002.010:80/a"), Ok("192.0.2.10)/a"))
  assert_eq(@surt.to_surt("https://000.000.000.000/"), Ok("0.0.0.0)/"))
  assert_eq(
    @surt.to_surt("http://192.0.2.10/a"),
    @surt.to_surt("http://192.000.002.010/a"),
  )
}

///|
test "RFC 3986 normalize_uri and uris_equivalent preserve scheme/host identity while normalizing syntax" {
  assert_eq(
    @surt.normalize_uri("HTTP://Example.COM:80/a/b/c/./../../g?x=%7e1&b=%2f"),
    Ok("http://example.com/a/g?x=~1&b=%2F"),
  )
  assert_eq(
    @surt.normalize_uri("HTTPS://Example.ORG:443"),
    Ok("https://example.org/"),
  )
  assert_eq(
    @surt.normalize_uri("http://example.org/a/b/.."),
    Ok("http://example.org/a/"),
  )
  assert_eq(
    @surt.normalize_uri("http://example.org/a//b"),
    Ok("http://example.org/a//b"),
  )
  assert_eq(
    @surt.normalize_uri("http://%45xample.com:08080/%2e%2e/%7euser"),
    Ok("http://example.com:8080/~user"),
  )
  assert_eq(
    @surt.normalize_uri("http://192.000.002.010:80/status"),
    Ok("http://192.0.2.10/status"),
  )
  assert_true(
    @surt.uris_equivalent(
      "HTTP://Example.ORG:80/docs/./guide/../index.html?k=%7ev", "http://example.org/docs/index.html?k=~v",
    ),
  )
  assert_true(
    @surt.uris_equivalent("https://example.org:443", "https://example.org/"),
  )
  assert_true(@surt.uris_equivalent("DNS:example.org", "dns:example.org"))
  // Distinct schemes, hosts, ports, and query orders remain distinct under RFC 3986
  assert_false(
    @surt.uris_equivalent("http://example.org/a", "https://example.org/a"),
  )
  assert_false(
    @surt.uris_equivalent("https://www.example.org/a", "https://example.org/a"),
  )
  assert_false(
    @surt.uris_equivalent(
      "https://example.org/a?a=1&b=2", "https://example.org/a?b=2&a=1",
    ),
  )
}

///|
test "to_surt normalizes percent-encoding on host, path, query and resolves %2e dot segments" {
  assert_eq(
    @surt.to_surt("https://example.org/%7euser"),
    @surt.to_surt("https://example.org/~user"),
  )
  assert_eq(
    @surt.to_surt("https://example.org/%7euser"),
    Ok("org,example)/~user"),
  )
  assert_eq(
    @surt.to_surt("https://example.org/a%2fb?q=%2f"),
    @surt.to_surt("https://example.org/a%2Fb?q=%2F"),
  )
  assert_eq(
    @surt.to_surt("https://example.org/a%2fb?q=%2f"),
    Ok("org,example)/a%2Fb?q=%2F"),
  )
  assert_eq(
    @surt.to_surt("https://%45xample.com/"),
    @surt.to_surt("https://example.com/"),
  )
  assert_eq(@surt.to_surt("https://%45xample.com/"), Ok("com,example)/"))
  assert_eq(
    @surt.to_surt("https://example.org/a/%2e%2e/b/%2e/c"),
    Ok("org,example)/b/c"),
  )
  assert_eq(
    @surt.to_surt("https://example.org/search?z=1&%61=%7e2"),
    Ok("org,example)/search?a=~2&z=1"),
  )
}

///|
test "parse_uri and to_surt accept RFC 3986 empty port, validate IPv6, and canonicalize RFC 5952" {
  match @surt.parse_uri("http://example.com:/foo") {
    Ok(u) => {
      assert_eq(u.host, "example.com")
      assert_eq(u.port, None)
      assert_eq(u.path, "/foo")
    }
    Err(_) => fail("empty port should succeed with port=None")
  }
  assert_eq(
    @surt.to_surt("http://example.com:/foo"),
    @surt.to_surt("http://example.com:80/foo"),
  )
  assert_eq(@surt.to_surt("http://example.com:/foo"), Ok("com,example)/foo"))
  assert_eq(
    @surt.normalize_uri("http://example.com:/foo"),
    Ok("http://example.com/foo"),
  )
  assert_true(
    @surt.uris_equivalent(
      "http://example.com:/foo", "http://example.com:80/foo",
    ),
  )
  assert_eq(@surt.to_surt("http://[::1]:/metrics"), Ok("[::1])/metrics"))
  // RFC 5952 lowercase + longest/leftmost zero-compression canonicalization
  assert_eq(
    @surt.to_surt("http://[2001:0db8:0:0:0:0:0:1]/a"),
    @surt.to_surt("http://[2001:DB8::1]/a"),
  )
  assert_eq(
    @surt.to_surt("http://[2001:0db8:0:0:0:0:0:1]/a"),
    Ok("[2001:db8::1])/a"),
  )
  assert_eq(
    @surt.to_surt("http://[2001:db8:0:1:1:1:1:1]/a"),
    Ok("[2001:db8:0:1:1:1:1:1])/a"),
  )
  assert_eq(
    @surt.to_surt("http://[2001:0:0:1:0:0:0:1]/a"),
    Ok("[2001:0:0:1::1])/a"),
  )
  assert_eq(
    @surt.to_surt("http://[2001:db8:0:0:1:0:0:1]/a"),
    Ok("[2001:db8::1:0:0:1])/a"),
  )
  assert_eq(@surt.to_surt("http://[0:0:0:0:0:0:0:0]/"), Ok("[::])/"))
  assert_true(
    @surt.uris_equivalent(
      "http://[2001:0DB8:0000:0000:0000:0000:0000:0001]/", "http://[2001:db8::1]/",
    ),
  )
  // Reject malformed bracketed IPv6 and unbracketed multi-colon hosts
  assert_eq(@surt.parse_uri("http://[]/"), Err(@surt.MissingHost))
  assert_eq(@surt.parse_uri("http://[invalid]/"), Err(@surt.MissingHost))
  assert_eq(@surt.parse_uri("http://[2001:db8::1::2]/"), Err(@surt.MissingHost))
  assert_eq(@surt.parse_uri("http://[2001:db8:::1]/"), Err(@surt.MissingHost))
  assert_eq(@surt.parse_uri("http://[1:2:3:4:5:6:7]/"), Err(@surt.MissingHost))
  assert_eq(@surt.parse_uri("http://[::1]garbage/"), Err(@surt.MissingHost))
  assert_eq(@surt.parse_uri("http://a:b:80/"), Err(@surt.MissingHost))
  assert_eq(@surt.parse_uri("http://2001:db8::1/"), Err(@surt.MissingHost))
}

///|
test "to_surt falls back for non-hierarchical and empty-authority URIs" {
  assert_eq(
    @surt.to_surt("file:///example%20with%20spaces.png"),
    Ok("file:/example%20with%20spaces.png"),
  )
  assert_eq(
    @surt.to_surt("file:///Example/Path.PNG"),
    Ok("file:/example/path.png"),
  )
  assert_eq(@surt.to_surt("file:///a?b=C&a=D"), Ok("file:/a?a=d&b=c"))
  assert_eq(@surt.to_surt("file:///a#Frag"), Ok("file:/a"))
  assert_eq(@surt.to_surt("file://"), Ok("file:"))
  assert_eq(@surt.to_surt("file:///"), Ok("file:/"))
  assert_eq(@surt.to_surt("dns:example.org"), Ok("dns:example.org"))
  assert_eq(@surt.to_surt("dns:Example.ORG"), Ok("dns:example.org"))
  assert_eq(@surt.to_surt("urn:uuid:ABCD"), Ok("urn:uuid:abcd"))
  assert_eq(
    @surt.to_surt("mailto:Foo@Example.COM"),
    Ok("mailto:foo@example.com"),
  )
  assert_eq(
    @surt.to_surt("tag:example.com,2020:foo"),
    Ok("tag:example.com,2020:foo"),
  )
  assert_eq(@surt.to_surt("ftp:///x"), Ok("ftp:/x"))
  assert_eq(
    @surt.to_surt("dns:example with space"),
    Ok("dns:example%20with%20space"),
  )
  assert_eq(
    @surt.to_surt("file:///a b?q=x y&a=1"),
    Ok("file:/a%20b?a=1&q=x%20y"),
  )
  assert_eq(@surt.to_surt("mailto:a\tb\nc"), Ok("mailto:a%09b%0Ac"))
  assert_eq(@surt.to_surt("dns:a\u0001b\u007fc"), Ok("dns:a%01b%7Fc"))
  assert_eq(@surt.to_surt("file://localhost/a/b"), Ok("localhost)/a/b"))
  assert_eq(@surt.to_surt("http:///missing-host"), Err(@surt.MissingHost))
  assert_eq(@surt.to_surt("https:///missing-host"), Err(@surt.MissingHost))
  assert_eq(@surt.to_surt("http:foo"), Err(@surt.MissingScheme))
  assert_eq(@surt.to_surt("example.com/no-scheme"), Err(@surt.MissingScheme))
}

///|
test "non-ASCII URIs normalize and canonicalize to UTF-8 percent-encoding" {
  assert_eq(
    @surt.normalize_uri("http://example.org/路径?q=值"),
    Ok("http://example.org/%E8%B7%AF%E5%BE%84?q=%E5%80%BC"),
  )
  assert_true(
    @surt.uris_equivalent(
      "http://example.org/路径", "http://example.org/%E8%B7%AF%E5%BE%84",
    ),
  )
  assert_eq(
    @surt.to_surt("http://example.org/路径?q=值"),
    Ok("org,example)/%E8%B7%AF%E5%BE%84?q=%E5%80%BC"),
  )
  assert_eq(
    @surt.to_surt("http://example.org/%e8%b7%af%e5%be%84?q=%e5%80%bc"),
    Ok("org,example)/%E8%B7%AF%E5%BE%84?q=%E5%80%BC"),
  )
  assert_eq(
    @surt.canonical_uri("dns:例子.测试"),
    "dns:%E4%BE%8B%E5%AD%90.%E6%B5%8B%E8%AF%95",
  )
}
