///|
fn split_str(s : String) -> Array[String] {
  s.split("\u0002").collect().map(fn(v) { v.to_owned() })
}

///|
fn check_surt(cases : String) -> Unit raise {
  for c in split_str(cases) {
    let (input, expected) = c.split_once("=>").unwrap()
    assert_eq(@surt.to_surt(input), Ok(expected.to_owned()))
  }
}

///|
fn check_norm(cases : String) -> Unit raise {
  for c in split_str(cases) {
    let (input, expected) = c.split_once("=>").unwrap()
    assert_eq(@surt.normalize_uri(input), Ok(expected.to_owned()))
  }
}

///|
fn check_equiv(cases : String, expected : Bool) -> Unit raise {
  for c in split_str(cases) {
    let (a, b) = c.split_once("=>").unwrap()
    assert_eq(@surt.uris_equivalent(a, b), expected)
  }
}

///|
test "parse_uri components" {
  let u = @surt.parse_uri("https://user@Docs.Example.com:8443/a/b?k=v#frag").unwrap()
  assert_eq((u.scheme, u.userinfo), ("https", Some("user")))
  assert_eq((u.host, u.port), ("docs.example.com", Some(8443)))
  assert_eq((u.path, u.query), ("/a/b", Some("k=v")))
  assert_eq(u.fragment, Some("frag"))
}

///|
test "to_surt canonicalization rules" {
  check_surt(
    "https://docs.example.com:443/a/./b/../c?z=1&a=2#top=>com,example,docs)/a/c?a=2&z=1\u0002HTTP://Example.COM:80=>com,example)/\u0002http://api.example.com:8080/v1/items/=>com,example,api:8080)/v1/items/\u0002https://example.org/a/b/../../..=>org,example)/\u0002https://example.org/a/b/..=>org,example)/a\u0002https://example.org./foo=>org,example)/foo",
  )
}

///|
test "to_surt IPv4 IPv6 and query edge cases" {
  check_surt(
    "http://192.0.2.10:80/status?b=2&a=1&b=1=>192.0.2.10)/status?a=1&b=1&b=2\u0002http://[::1]:8080/metrics?flag&&k=v=>[::1]:8080)/metrics?flag&k=v\u0002https://example.com/?#only-frag=>com,example)/",
  )
}

///|
test "surt error rejection cases" {
  split_str("").each(fn(c) raise {
    assert_eq(@surt.to_surt(c), Err(@surt.EmptyUri))
  })
  for c in split_str("   ") {
    assert_eq(@surt.to_surt(c), Err(@surt.EmptyUri))
  }
  for c in split_str("example.com/no-scheme") {
    assert_eq(@surt.to_surt(c), Err(@surt.MissingScheme))
  }
  for c in split_str("http:///missing-host\u0002http://user@/missing-host") {
    assert_eq(@surt.to_surt(c), Err(@surt.MissingHost))
  }
  for
    c in split_str(
      "http://example.com:99999/\u0002http://example.com:abc/\u0002http://example.com:0/",
    ) {
    assert_true(@surt.to_surt(c) is Err(_))
  }
}

///|
test "to_surt query lexical vs shortlex ordering" {
  check_surt(
    "https://example.com/search?z=1&alpha=2&a=3=>com,example)/search?a=3&alpha=2&z=1",
  )
}

///|
test "to_surt strips ftp default port and normalizes single label host" {
  check_surt(
    "ftp://files.example.org:21/pub/./warc/../archive.warc=>org,example,files)/pub/archive.warc\u0002http://localhost:8000/health=>localhost:8000)/health",
  )
}

///|
test "parse_uri preserves non-default port and query without path" {
  let u = @surt.parse_uri("https://example.org?page=2#sec").unwrap()
  assert_eq((u.path, u.query), ("/", Some("page=2")))
  assert_eq(u.fragment, Some("sec"))
}

///|
test "to_surt percent-encodes whitespace and control characters for CDXJ round-trip safety" {
  check_surt(
    "https://example.org/hello world?q=a b&a=1=>org,example)/hello%20world?a=1&q=a%20b\u0002https://example.org/a\tb?x=1&x=2=>org,example)/a%09b?x=1&x=2",
  )
  assert_true(
    @surt.parse_uri("example.org/no-scheme") is Err(@surt.MissingScheme),
  )
  assert_true(@surt.parse_uri("https://") is Err(@surt.MissingHost))
  let u = @surt.parse_uri("https://example.org:").unwrap()
  assert_eq(u.port, None)
  assert_true(@surt.parse_uri("https://[2001:db8::1]:8443/v6") is Ok(_))
}

///|
test "S6 to_surt canonicalizes leading zeros in 4-part decimal IPv4 hosts" {
  check_surt(
    "http://192.000.002.010:80/a=>192.0.2.10)/a\u0002https://000.000.000.000/=>0.0.0.0)/",
  )
  assert_eq(
    @surt.to_surt("http://192.0.2.10/a"),
    @surt.to_surt("http://192.000.002.010/a"),
  )
}

///|
test "RFC 3986 normalize_uri and uris_equivalent preserve scheme/host identity while normalizing syntax" {
  check_norm(
    "HTTP://Example.COM:80/a/b/c/./../../g?x=%7e1&b=%2f=>http://example.com/a/g?x=~1&b=%2F\u0002HTTPS://Example.ORG:443=>https://example.org/\u0002http://example.org/a/b/..=>http://example.org/a/\u0002http://example.org/a//b=>http://example.org/a//b\u0002http://%45xample.com:08080/%2e%2e/%7euser=>http://example.com:8080/~user\u0002http://192.000.002.010:80/status=>http://192.0.2.10/status",
  )
  check_equiv(
    "HTTP://Example.ORG:80/docs/./guide/../index.html?k=%7ev=>http://example.org/docs/index.html?k=~v\u0002https://example.org:443=>https://example.org/\u0002DNS:example.org=>dns:example.org",
    true,
  )
  check_equiv(
    "http://example.org/a=>https://example.org/a\u0002https://www.example.org/a=>https://example.org/a\u0002https://example.org/a?a=1&b=2=>https://example.org/a?b=2&a=1",
    false,
  )
}

///|
test "to_surt normalizes percent-encoding on host, path, query and resolves %2e dot segments" {
  check_surt(
    "https://example.org/%7euser=>org,example)/~user\u0002https://example.org/a%2fb?q=%2f=>org,example)/a%2Fb?q=%2F\u0002https://%45xample.com/=>com,example)/\u0002https://example.org/a/%2e%2e/b/%2e/c=>org,example)/b/c\u0002https://example.org/search?z=1&%61=%7e2=>org,example)/search?a=~2&z=1",
  )
  assert_eq(
    @surt.to_surt("https://example.org/%7euser"),
    @surt.to_surt("https://example.org/~user"),
  )
  assert_eq(
    @surt.to_surt("https://example.org/a%2fb?q=%2f"),
    @surt.to_surt("https://example.org/a%2Fb?q=%2F"),
  )
  assert_eq(
    @surt.to_surt("https://%45xample.com/"),
    @surt.to_surt("https://example.com/"),
  )
}

///|
test "parse_uri and to_surt accept RFC 3986 empty port, validate IPv6, and canonicalize RFC 5952" {
  let u = @surt.parse_uri("http://example.com:/foo").unwrap()
  assert_eq((u.host, u.port), ("example.com", None))
  assert_eq(u.path, "/foo")
  check_surt(
    "http://example.com:/foo=>com,example)/foo\u0002http://[::1]:/metrics=>[::1])/metrics\u0002http://[2001:0db8:0:0:0:0:0:1]/a=>[2001:db8::1])/a\u0002http://[2001:db8:0:1:1:1:1:1]/a=>[2001:db8:0:1:1:1:1:1])/a\u0002http://[2001:0:0:1:0:0:0:1]/a=>[2001:0:0:1::1])/a\u0002http://[2001:db8:0:0:1:0:0:1]/a=>[2001:db8::1:0:0:1])/a\u0002http://[0:0:0:0:0:0:0:0]/=>[::])/",
  )
  check_norm("http://example.com:/foo=>http://example.com/foo")
  check_equiv("http://example.com:/foo=>http://example.com:80/foo", true)
  check_equiv(
    "http://[2001:0DB8:0000:0000:0000:0000:0000:0001]/=>http://[2001:db8::1]/", true,
  )
  assert_eq(
    @surt.to_surt("http://[2001:0db8:0:0:0:0:0:1]/a"),
    @surt.to_surt("http://[2001:DB8::1]/a"),
  )
  let bads = split_str(
    "http://[]/\u0002http://[invalid]/\u0002http://[2001:db8::1::2]/\u0002http://[2001:db8:::1]/\u0002http://[1:2:3:4:5:6:7]/\u0002http://[::1]garbage/\u0002http://a:b:80/\u0002http://2001:db8::1/",
  )
  bads.each(fn(bad) raise {
    assert_eq(@surt.parse_uri(bad), Err(@surt.MissingHost))
  })
}

///|
test "to_surt falls back for non-hierarchical and empty-authority URIs" {
  check_surt(
    "file:///example%20with%20spaces.png=>file:/example%20with%20spaces.png\u0002file:///Example/Path.PNG=>file:/example/path.png\u0002file:///a?b=C&a=D=>file:/a?a=d&b=c\u0002file:///a#Frag=>file:/a\u0002file://=>file:\u0002file:///=>file:/\u0002dns:example.org=>dns:example.org\u0002dns:Example.ORG=>dns:example.org\u0002urn:uuid:ABCD=>urn:uuid:abcd\u0002mailto:Foo@Example.COM=>mailto:foo@example.com\u0002tag:example.com,2020:foo=>tag:example.com,2020:foo\u0002ftp:///x=>ftp:/x\u0002dns:example with space=>dns:example%20with%20space\u0002file:///a b?q=x y&a=1=>file:/a%20b?a=1&q=x%20y\u0002mailto:a\tb\nc=>mailto:a%09b%0Ac\u0002dns:a\u0001b\u007fc=>dns:a%01b%7Fc\u0002file://localhost/a/b=>localhost)/a/b",
  )
  assert_eq(@surt.to_surt("http:///missing-host"), Err(@surt.MissingHost))
  assert_eq(@surt.to_surt("https:///missing-host"), Err(@surt.MissingHost))
  assert_eq(@surt.to_surt("http:foo"), Err(@surt.MissingScheme))
  assert_eq(@surt.to_surt("example.com/no-scheme"), Err(@surt.MissingScheme))
}

///|
test "non-ASCII URIs normalize and canonicalize to UTF-8 percent-encoding" {
  check_norm(
    "http://example.org/路径?q=值=>http://example.org/%E8%B7%AF%E5%BE%84?q=%E5%80%BC",
  )
  check_equiv(
    "http://example.org/路径=>http://example.org/%E8%B7%AF%E5%BE%84", true,
  )
  check_surt(
    "http://example.org/路径?q=值=>org,example)/%E8%B7%AF%E5%BE%84?q=%E5%80%BC\u0002http://example.org/%e8%b7%af%e5%be%84?q=%e5%80%bc=>org,example)/%E8%B7%AF%E5%BE%84?q=%E5%80%BC",
  )
  assert_eq(
    @surt.canonical_uri("dns:例子.测试"),
    "dns:%E4%BE%8B%E5%AD%90.%E6%B5%8B%E8%AF%95",
  )
}
