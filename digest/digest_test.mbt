///|
fn split_str(s : String) -> Array[String] {
  s.split("\u0002").collect().map(fn(v) { v.to_owned() })
}

///|
fn strip_padding(s : String) -> String {
  s.trim_end(chars="=").to_owned()
}

///|
fn test_next(state : UInt64) -> UInt64 {
  state * 6364136223846793005UL + 1442695040888963407UL
}

///|
fn test_bytes(len : Int32, seed : UInt64) -> Bytes {
  let mut state = seed
  Bytes::makei(len, fn(_i) {
    state = test_next(state)
    ((state >> 33) & 0xffUL).to_int().to_byte()
  })
}

///|
fn test_pick(state : UInt64, n : Int32) -> Int32 {
  if n <= 0 {
    0
  } else {
    ((state >> 33) & 0x7fffffffUL).to_int() % n
  }
}

///|
fn base64_encode_test(data : BytesView) -> String {
  let alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
  let (sb, len) = (StringBuilder(), data.length())
  let mut i = 0
  while i < len {
    let (b0, has1) = (data[i].to_int(), i + 1 < len)
    let (has2, b1) = (i + 2 < len, if has1 { data[i + 1].to_int() } else { 0 })
    let b2 = if has2 { data[i + 2].to_int() } else { 0 }
    let (c0, c1) = ((b0 >> 2) & 0x3f, ((b0 & 0x03) << 4) | ((b1 >> 4) & 0x0f))
    let (c2, c3) = (((b1 & 0x0f) << 2) | ((b2 >> 6) & 0x03), b2 & 0x3f)
    sb.write_char(alphabet[c0].to_int().to_char().unwrap())
    sb.write_char(alphabet[c1].to_int().to_char().unwrap())
    sb.write_char(
      if has1 {
        alphabet[c2].to_int().to_char().unwrap()
      } else {
        '='
      },
    )
    sb.write_char(
      if has2 {
        alphabet[c3].to_int().to_char().unwrap()
      } else {
        '='
      },
    )
    i = i + 3
  }
  sb.to_string()
}

///|
test "sha1 RFC 3174 vectors" {
  for
    c in split_str(
      "=>da39a3ee5e6b4b0d3255bfef95601890afd80709\u0002616263=>a9993e364706816aba3e25717850c26c9cd0d89d\u00026162636462636465636465666465666765666768666768696768696a68696a6b696a6b6c6a6b6c6d6b6c6d6e6c6d6e6f6d6e6f706e6f7071=>84983e441c3bd26ebaae4aa1f95129e5e54670f1",
    ) {
    let (inp, exp) = c.split_once("=>").unwrap()
    assert_eq(
      @digest.hex_encode(@digest.sha1(@digest.hex_decode(inp).unwrap())),
      exp.to_owned(),
    )
  }
}

///|
test "sha256 FIPS 180-4 vectors" {
  for
    c in split_str(
      "=>e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855\u0002616263=>ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad\u00026162636462636465636465666465666765666768666768696768696a68696a6b696a6b6c6a6b6c6d6b6c6d6e6c6d6e6f6d6e6f706e6f7071=>248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1",
    ) {
    let (inp, exp) = c.split_once("=>").unwrap()
    assert_eq(
      @digest.hex_encode(@digest.sha256(@digest.hex_decode(inp).unwrap())),
      exp.to_owned(),
    )
  }
}

///|
test "sha1 and sha256 block-boundary lengths and incremental feeding" {
  for len in [55, 56, 63, 64, 65, 119, 120, 128, 129] {
    let payload = Bytes::makei(len, i => (i * 31 % 251).to_byte())
    let expected1 = @digest.sha1(payload)
    let expected256 = @digest.sha256(payload)
    for chunk in [1, 3, 7, 17, 64] {
      let (h1, h256) = (@digest.Sha1Hasher::new(), @digest.Sha256Hasher::new())
      let mut pos = 0
      while pos < len {
        let end = if pos + chunk > len { len } else { pos + chunk }
        h1.update(payload[pos:end])
        h256.update(payload[pos:end])
        pos = end
      }
      assert_eq((h1.finalize(), h256.finalize()), (expected1, expected256))
    }
  }
}

///|
test "base32 RFC 4648 vectors" {
  for
    c in split_str(
      "=>\u000266=>MY======\u0002666f=>MZXQ====\u0002666f6f=>MZXW6===\u0002666f6f62=>MZXW6YQ=\u0002666f6f6261=>MZXW6YTB\u0002666f6f626172=>MZXW6YTBOI======",
    ) {
    let (inp, enc) = c.split_once("=>").unwrap()
    let raw = @digest.hex_decode(inp).unwrap()
    assert_eq(@digest.base32_encode(raw), enc.to_owned())
    assert_eq(@digest.base32_decode(enc), Ok(raw))
    assert_eq(@digest.base32_decode(enc.to_lower()), Ok(raw))
  }
  assert_eq(@digest.base32_decode("mzxw6"), Ok(b"foo"))
  assert_true(@digest.base32_decode("MZXW!===") is Err(_))
  assert_true(@digest.base32_decode("A") is Err(_))
  assert_true(@digest.base32_decode("========") is Err(_))
}

///|
test "warc digest format parse and verify" {
  let body = b"WARC/1.1 payload verification test"
  let d1 = @digest.format_warc_digest_sha1(body)
  let d256 = @digest.format_warc_digest_sha256(body)
  assert_eq((d1.length(), d256.length()), (5 + 32, 7 + 56))
  assert_eq(@digest.verify_warc_digest(d1, body), Ok(true))
  assert_eq(@digest.verify_warc_digest(d256, body), Ok(true))
  let s1 = "sha1:" + @digest.hex_encode(@digest.sha1(body))
  let s256 = "sha256:" + @digest.hex_encode(@digest.sha256(body))
  assert_eq(@digest.verify_warc_digest(s1, body), Ok(true))
  assert_eq(@digest.verify_warc_digest(s256, body), Ok(true))
  assert_eq(@digest.verify_warc_digest(d1, b"tampered"), Ok(false))
  assert_eq(@digest.verify_warc_digest(d256, b"tampered"), Ok(false))
  let md5_empty = "md5:d41d8cd98f00b204e9800998ecf8427e"
  assert_eq(@digest.verify_warc_digest(md5_empty, b""), Ok(true))
  assert_eq(@digest.verify_warc_digest(md5_empty, b"x"), Ok(false))
  assert_true(
    @digest.verify_warc_digest("sha999:deadbeef", b"")
    is Err(@digest.InvalidAlgorithm(_)),
  )
  assert_true(@digest.parse_warc_digest("badformat") is Err(_))
  assert_true(@digest.parse_warc_digest("sha1:TOOSHORT") is Err(_))
  assert_true(@digest.parse_warc_digest("sha256:TOOSHORT") is Err(_))
}

///|
test "digest hex uppercase and whitespace tolerance" {
  let msg = b"ISO 28500 WARC digest test"
  let upper_sha1 = "sha1: " + @digest.hex_encode(@digest.sha1(msg)).to_upper()
  let upper_sha256 = " SHA256 : " +
    @digest.hex_encode(@digest.sha256(msg)).to_upper()
  assert_eq(@digest.verify_warc_digest(upper_sha1, msg), Ok(true))
  assert_eq(@digest.verify_warc_digest(upper_sha256, msg), Ok(true))
}

///|
test "digest decode error edge cases" {
  assert_true(@digest.hex_decode("abc") is Err(_))
  assert_true(@digest.hex_decode("zzzz") is Err(_))
  assert_true(@digest.base32_decode("MZXW6===") is Ok(_))
  assert_true(@digest.base32_decode("MZXW6==") is Err(_))
  assert_true(@digest.base32_decode("MY======A") is Err(_))
  assert_true(@digest.parse_warc_digest("sha1:") is Err(_))
  assert_true(@digest.parse_warc_digest(":abc") is Err(_))
}

///|
test "digest incremental SHA-1 and SHA-256 hashers match one-shot over >1KB multi-block streams" {
  let data = Bytes::makei(1500, i => ((i * 31 + 7) % 256).to_byte())
  let (h1, h256) = (@digest.Sha1Hasher::new(), @digest.Sha256Hasher::new())
  let mut pos = 0
  let step = 67
  while pos < data.length() {
    let end = if pos + step > data.length() {
      data.length()
    } else {
      pos + step
    }
    h1.update(data[pos:end])
    h256.update(data[pos:end])
    pos = end
  }
  assert_eq(h1.finalize(), @digest.sha1(data))
  assert_eq(h256.finalize(), @digest.sha256(data))
}

///|
test "digest rejects non-zero Base32 trailing bits, accepts 52-char unpadded sha256, and rejects bad chars at valid lengths" {
  assert_true(
    @digest.base32_decode("MZ======") is Err(@digest.InvalidEncoding(_)),
  )
  assert_true(
    @digest.base32_decode("MZXW7===") is Err(@digest.InvalidEncoding(_)),
  )
  let body = b"unpadded-sha256-digest-check"
  let padded = @digest.format_warc_digest_sha256(body)
  let unpadded = padded[0:padded.length() - 4].to_owned()
  assert_eq(@digest.verify_warc_digest(unpadded, body), Ok(true))
  assert_true(
    @digest.parse_warc_digest("sha1:" + "z".repeat(40))
    is Err(@digest.InvalidEncoding(_)),
  )
  assert_true(
    @digest.parse_warc_digest("sha1:" + "!".repeat(32))
    is Err(@digest.InvalidEncoding(_)),
  )
  assert_true(
    @digest.parse_warc_digest("sha256:" + "!".repeat(52))
    is Err(@digest.InvalidEncoding(_)),
  )
}

///|
test "digest supports sha-1/sha-256 hyphenated names and RFC 4648 Base64 digests" {
  let cases = [
    ("sha-256:47DEQpj8HBSa+/TImW+5JCeuQeRkm5NMpJWZG3hSuFU=", b"", true),
    ("sha256:47DEQpj8HBSa-_TImW-5JCeuQeRkm5NMpJWZG3hSuFU", b"", true),
    ("sha-1:2jmj7l5rSw0yVb/vlWAYkK/YBwk=", b"", true),
    ("sha1:2jmj7l5rSw0yVb_vlWAYkK_YBwk", b"", true),
    ("sha-256:47DEQpj8HBSa+/TImW+5JCeuQeRkm5NMpJWZG3hSuFU=", b"x", false),
  ]
  for (h, data, ok) in cases {
    assert_eq(@digest.verify_warc_digest(h, data), Ok(ok))
  }
  assert_true(@digest.base64_decode("AB==") is Err(@digest.InvalidEncoding(_)))
  assert_true(
    @digest.parse_warc_digest(
      "sha512:cf83e1357eefb8bdf1542850d66d8007d620e4050b5715dc83f4a921d36ce9ce",
    )
    is Err(@digest.InvalidLength(_)),
  )
  assert_true(
    @digest.parse_warc_digest(
      "blake2b:cf83e1357eefb8bdf1542850d66d8007d620e4050b5715dc83f4a921d36ce9ce",
    )
    is Ok(@digest.Other("blake2b", _)),
  )
  assert_true(
    @digest.parse_warc_digest("bad algo:1234") is Err(@digest.InvalidFormat(_)),
  )
  assert_true(
    @digest.parse_warc_digest("blake2b:bad space")
    is Err(@digest.InvalidFormat(_)),
  )
  assert_true(
    @digest.parse_warc_digest("sha512:bad space")
    is Err(@digest.InvalidLength(_)),
  )
}

///|
test "md5, sha384, and sha512 RFC/FIPS vectors, incremental streaming, and multi-encoding WARC digests" {
  for
    c in split_str(
      "md5=>=>d41d8cd98f00b204e9800998ecf8427e\u0002md5=>616263=>900150983cd24fb0d6963f7d28e17f72\u0002md5=>61626364656667686263646566676869636465666768696a6465666768696a6b65666768696a6b6c666768696a6b6c6d6768696a6b6c6d6e68696a6b6c6d6e6f696a6b6c6d6e6f706a6b6c6d6e6f70716b6c6d6e6f7071726c6d6e6f707172736d6e6f70717273746e6f707172737475=>03dd8807a93175fb062dfb55dc7d359c\u0002sha384=>=>38b060a751ac96384cd9327eb1b1e36a21fdb71114be07434c0cc7bf63f6e1da274edebfe76f65fbd51ad2f14898b95b\u0002sha384=>616263=>cb00753f45a35e8bb5a03d699ac65007272c32ab0eded1631a8b605a43ff5bed8086072ba1e7cc2358baeca134c825a7\u0002sha384=>61626364656667686263646566676869636465666768696a6465666768696a6b65666768696a6b6c666768696a6b6c6d6768696a6b6c6d6e68696a6b6c6d6e6f696a6b6c6d6e6f706a6b6c6d6e6f70716b6c6d6e6f7071726c6d6e6f707172736d6e6f70717273746e6f707172737475=>09330c33f71147e83d192fc782cd1b4753111b173b3b05d22fa08086e3b0f712fcc7c71a557e2db966c3e9fa91746039\u0002sha512=>=>cf83e1357eefb8bdf1542850d66d8007d620e4050b5715dc83f4a921d36ce9ce47d0d13c5d85f2b0ff8318d2877eec2f63b931bd47417a81a538327af927da3e\u0002sha512=>616263=>ddaf35a193617abacc417349ae20413112e6fa4e89a97ea20a9eeee64b55d39a2192992a274fc1a836ba3c23a3feebbd454d4423643ce80e2a9ac94fa54ca49f\u0002sha512=>61626364656667686263646566676869636465666768696a6465666768696a6b65666768696a6b6c666768696a6b6c6d6768696a6b6c6d6e68696a6b6c6d6e6f696a6b6c6d6e6f706a6b6c6d6e6f70716b6c6d6e6f7071726c6d6e6f707172736d6e6f70717273746e6f707172737475=>8e959b75dae313da8cf4f72814fc143f8f7779c6eb9f7fa17299aeadb6889018501d289e4900f7e4331b99dec4b5433ac7d329eeb6dd26545e96e55b874be909",
    ) {
    let (algo, rest) = c.split_once("=>").unwrap()
    let (inp, exp) = rest.split_once("=>").unwrap()
    let data = @digest.hex_decode(inp).unwrap()
    let got = match algo {
      "md5" => @digest.md5(data)
      "sha384" => @digest.sha384(data)
      _ => @digest.sha512(data)
    }
    assert_eq(@digest.hex_encode(got), exp.to_owned())
  }
  for len in [55, 56, 63, 64, 65, 111, 112, 127, 128, 129, 255, 256] {
    let payload = Bytes::makei(len, i => (i * 37 % 251).to_byte())
    let (h_md5, h_384) = (@digest.Md5Hasher::new(), @digest.Sha384Hasher::new())
    let h_512 = @digest.Sha512Hasher::new()
    let mut pos = 0
    while pos < len {
      let end = if pos + 19 > len { len } else { pos + 19 }
      h_md5.update(payload[pos:end])
      h_384.update(payload[pos:end])
      h_512.update(payload[pos:end])
      pos = end
    }
    assert_eq(h_md5.finalize(), @digest.md5(payload))
    assert_eq(h_384.finalize(), @digest.sha384(payload))
    assert_eq(h_512.finalize(), @digest.sha512(payload))
  }
  let sample = b"0123456789abcdef"
  let md5_b32 = @digest.format_warc_digest_md5(sample)
  let md5_hex = "md5:" + @digest.hex_encode(@digest.md5(sample))
  let s384_b32 = @digest.format_warc_digest_sha384(sample)
  let s384_hex = "sha-384:" + @digest.hex_encode(@digest.sha384(sample))
  let s512_b32 = @digest.format_warc_digest_sha512(sample)
  let s512_hex = "sha-512:" + @digest.hex_encode(@digest.sha512(sample))
  let digests = [
    md5_b32,
    strip_padding(md5_b32),
    md5_hex,
    s384_b32,
    strip_padding(s384_b32),
    s384_hex,
    s512_b32,
    strip_padding(s512_b32),
    s512_hex,
  ]
  for d in digests {
    assert_eq(@digest.verify_warc_digest(d, sample), Ok(true))
    assert_eq(@digest.verify_warc_digest(d, b"tampered"), Ok(false))
  }
  let empty_cases = [
    "md5:1B2M2Y8AsgTpgAmY7PhCfg==", "sha384:OLBgp1GsljhM2TJ+sbHjaiH9txEUvgdDTAzHv2P24donTt6/529l+9Ua0vFImLlb",
    "sha512:z4PhNX7vuL3xVChQ1m2AB9Yg5AULVxXcg/SpIdNs6c5H0NE8XYXysP+DGNKHfuwvY7kxvUdBeoGlODJ6+SfaPg==",
    "sha-512:z4PhNX7vuL3xVChQ1m2AB9Yg5AULVxXcg_SpIdNs6c5H0NE8XYXysP-DGNKHfuwvY7kxvUdBeoGlODJ6-SfaPg",
  ]
  for d in empty_cases {
    assert_eq(@digest.verify_warc_digest(d, b""), Ok(true))
  }
}
