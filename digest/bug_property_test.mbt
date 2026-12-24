///|
fn bugprop_digest_next(state : UInt64) -> UInt64 {
  state * 6364136223846793005UL + 1442695040888963407UL
}

///|
fn bugprop_digest_pick(state : UInt64, n : Int32) -> Int32 {
  if n <= 0 {
    0
  } else {
    ((state >> 33) & 0x7fffffffUL).to_int() % n
  }
}

///|
fn bugprop_digest_bytes(len : Int32, seed : UInt64) -> Bytes {
  let mut state = seed
  Bytes::makei(len, fn(_i) {
    state = bugprop_digest_next(state)
    ((state >> 33) & 0xffUL).to_int().to_byte()
  })
}

///|
fn bugprop_digest_str(
  seed : UInt64,
  max_len : Int32,
  charset : String,
) -> String {
  let mut state = seed
  state = bugprop_digest_next(state)
  let len = bugprop_digest_pick(state, max_len + 1)
  let sb = StringBuilder()
  for _ in 0..<len {
    state = bugprop_digest_next(state)
    let idx = bugprop_digest_pick(state, charset.length())
    sb.write_char(charset[idx].to_int().to_char().unwrap())
  }
  sb.to_string()
}

///|
fn bugprop_digest_base64_encode(data : BytesView) -> String {
  let alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
  let sb = StringBuilder()
  let len = data.length()
  let mut i = 0
  while i < len {
    let b0 = data[i].to_int()
    let has1 = i + 1 < len
    let has2 = i + 2 < len
    let b1 = if has1 { data[i + 1].to_int() } else { 0 }
    let b2 = if has2 { data[i + 2].to_int() } else { 0 }
    let c0 = (b0 >> 2) & 0x3f
    let c1 = ((b0 & 0x03) << 4) | ((b1 >> 4) & 0x0f)
    let c2 = ((b1 & 0x0f) << 2) | ((b2 >> 6) & 0x03)
    let c3 = b2 & 0x3f
    sb.write_char(alphabet[c0].to_int().to_char().unwrap())
    sb.write_char(alphabet[c1].to_int().to_char().unwrap())
    if has1 {
      sb.write_char(alphabet[c2].to_int().to_char().unwrap())
    } else {
      sb.write_char('=')
    }
    if has2 {
      sb.write_char(alphabet[c3].to_int().to_char().unwrap())
    } else {
      sb.write_char('=')
    }
    i = i + 3
  }
  sb.to_string()
}

///|
fn bugprop_digest_strip_padding(s : String) -> String {
  let mut end = s.length()
  while end > 0 && s[end - 1] == '=' {
    end = end - 1
  }
  s[0:end].to_owned()
}

///|
fn bugprop_digest_urlsafe(s : String) -> String {
  let sb = StringBuilder()
  for i in 0..<s.length() {
    let code = s[i].to_int()
    if code == 43 {
      sb.write_char('-')
    } else if code == 47 {
      sb.write_char('_')
    } else {
      sb.write_char(code.to_char().unwrap())
    }
  }
  sb.to_string()
}

///|
fn bugprop_digest_insert(s : String, pos : Int32, ch : Char) -> String {
  let sb = StringBuilder()
  sb.write_string(s[0:pos].to_owned())
  sb.write_char(ch)
  sb.write_string(s[pos:s.length()].to_owned())
  sb.to_string()
}

///|
test "bug v0.8.2 P0-2: parse_warc_digest rejects invalid algorithm and value tokens" {
  let bad_chars = " \t()/@[]{};=\"<>?\\中\u0001\u007f"
  let bad_value_chars = " \t()@[]{};\"<>?\\中\u0001\u007f"
  let token_chars = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789!#$%&'*+-.^_`|~"
  let value_chars = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/-_="
  for seed in 0..<32 {
    let mut state = (seed.to_uint64() + 1UL) * 0x9e3779b97f4a7c15UL
    state = bugprop_digest_next(state)
    let bad = bad_chars[bugprop_digest_pick(state, bad_chars.length())]
      .to_int()
      .to_char()
      .unwrap()
    state = bugprop_digest_next(state)
    let pos = 1 + bugprop_digest_pick(state, 2)
    let algo = bugprop_digest_insert("abc", pos, bad)
    let raw = algo + ":ABCD"
    assert_true(@digest.parse_warc_digest(raw) is Err(@digest.InvalidFormat(_)))
    let bad_val = bad_value_chars[bugprop_digest_pick(
        state,
        bad_value_chars.length(),
      )]
      .to_int()
      .to_char()
      .unwrap()
    let val = bugprop_digest_insert("abcd", pos, bad_val)
    let raw_val = "custom:" + val
    assert_true(
      @digest.parse_warc_digest(raw_val) is Err(@digest.InvalidFormat(_)),
    )
    state = bugprop_digest_next(state)
    let good_algo = "x" + bugprop_digest_str(state, 8, token_chars)
    state = bugprop_digest_next(state)
    let good_val = "v" + bugprop_digest_str(state, 12, value_chars)
    match @digest.parse_warc_digest(good_algo + ":" + good_val) {
      Ok(@digest.Other(a, v)) => {
        assert_eq(a, good_algo.to_lower())
        assert_eq(v, good_val)
      }
      other =>
        fail("expected Other digest, got \{Debug::to_repr(other).to_string()}")
    }
  }
}

///|
test "bug v0.8.4: MD5/SHA-384/SHA-512 round-trip across Base32/Base64/Hex encodings" {
  for seed in 0..<16 {
    let mut state = (seed.to_uint64() + 3UL) * 0x9e3779b97f4a7c15UL
    state = bugprop_digest_next(state)
    let len = 1 + bugprop_digest_pick(state, 96)
    let data = bugprop_digest_bytes(len, state)
    let tampered = bugprop_digest_bytes(len, state ^ 0x5a5a5a5a5a5a5a5aUL)
    let cases : Array[(String, String, Bytes, String)] = [
      (
        "md5",
        @digest.format_warc_digest_md5(data),
        @digest.md5(data),
        @digest.format_warc_digest_md5(tampered),
      ),
      (
        "sha384",
        @digest.format_warc_digest_sha384(data),
        @digest.sha384(data),
        @digest.format_warc_digest_sha384(tampered),
      ),
      (
        "sha512",
        @digest.format_warc_digest_sha512(data),
        @digest.sha512(data),
        @digest.format_warc_digest_sha512(tampered),
      ),
    ]
    for c in cases {
      let (algo, formatted, raw, tampered_fmt) = c
      assert_eq(@digest.verify_warc_digest(formatted, data), Ok(true))
      assert_eq(@digest.verify_warc_digest(tampered_fmt, data), Ok(false))
      let parsed = @digest.parse_warc_digest(formatted).unwrap()
      match (algo, parsed) {
        ("md5", @digest.Md5(b)) => assert_eq(b, raw)
        ("sha384", @digest.Sha384(b)) => assert_eq(b, raw)
        ("sha512", @digest.Sha512(b)) => assert_eq(b, raw)
        _ => fail("unexpected digest variant for \{algo}")
      }
      let b32 = @digest.base32_encode(raw)
      let b32_unpadded = bugprop_digest_strip_padding(b32)
      let b64 = bugprop_digest_base64_encode(raw[:])
      let b64_unpadded = bugprop_digest_strip_padding(b64)
      let b64_url = bugprop_digest_urlsafe(b64)
      let hex = @digest.hex_encode(raw[:])
      let hex_upper = hex.to_upper()
      let hyphen = if algo == "sha384" {
        "sha-384"
      } else if algo == "sha512" {
        "sha-512"
      } else {
        "md5"
      }
      let variants = [
        algo + ":" + b32,
        algo + ":" + b32_unpadded,
        algo + ":" + b64,
        algo + ":" + b64_unpadded,
        algo + ":" + b64_url,
        algo + ":" + hex,
        algo + ":" + hex_upper,
        hyphen + ":" + b32,
        hyphen + ":" + hex,
      ]
      for v in variants {
        assert_eq(@digest.verify_warc_digest(v, data), Ok(true))
        assert_eq(@digest.parse_warc_digest(v), Ok(parsed))
      }
    }
  }
}

///|
test "bug v0.8.4: md5 32-char hex and padded Base32 disambiguation" {
  for seed in 0..<24 {
    let mut state = (seed.to_uint64() + 5UL) * 0x9e3779b97f4a7c15UL
    state = bugprop_digest_next(state)
    let raw = @digest.md5(
      bugprop_digest_bytes(1 + bugprop_digest_pick(state, 64), state),
    )
    let hex = @digest.hex_encode(raw[:])
    let b32 = @digest.base32_encode(raw[:])
    assert_eq(hex.length(), 32)
    assert_eq(b32.length(), 32)
    assert_true(b32.has_suffix("======"))
    assert_eq(@digest.parse_warc_digest("md5:" + hex), Ok(@digest.Md5(raw)))
    assert_eq(@digest.parse_warc_digest("md5:" + b32), Ok(@digest.Md5(raw)))
    assert_eq(
      @digest.parse_warc_digest("md5:" + b32.to_lower()),
      Ok(@digest.Md5(raw)),
    )
    assert_eq(
      @digest.parse_warc_digest("md5:" + hex.to_upper()),
      Ok(@digest.Md5(raw)),
    )
    let b32_unpadded = bugprop_digest_strip_padding(b32)
    assert_eq(
      @digest.parse_warc_digest("md5:" + b32_unpadded),
      Ok(@digest.Md5(raw)),
    )
  }
}

///|
test "bug v0.8.4: verify_warc_digest fails closed on unknown digest algorithms" {
  let token_chars = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789!#$%&'*+-.^_`|~"
  let value_chars = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/-_="
  let known = [
    "md5", "sha1", "sha-1", "sha256", "sha-256", "sha384", "sha-384", "sha512", "sha-512",
  ]
  for seed in 0..<24 {
    let mut state = (seed.to_uint64() + 7UL) * 0x9e3779b97f4a7c15UL
    state = bugprop_digest_next(state)
    let algo = "x" + bugprop_digest_str(state, 8, token_chars)
    if known.contains(algo) {
      continue
    }
    state = bugprop_digest_next(state)
    let val = "v" + bugprop_digest_str(state, 12, value_chars)
    let header = algo + ":" + val
    assert_eq(
      @digest.parse_warc_digest(header),
      Ok(@digest.Other(algo.to_lower(), val)),
    )
    assert_true(
      @digest.verify_warc_digest(header, b"payload")
      is Err(@digest.InvalidAlgorithm(_)),
    )
  }
}
