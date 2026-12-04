///|
test "sha1 RFC 3174 vectors" {
  assert_eq(
    @digest.hex_encode(@digest.sha1(b"")),
    "da39a3ee5e6b4b0d3255bfef95601890afd80709",
  )
  assert_eq(
    @digest.hex_encode(@digest.sha1(b"abc")),
    "a9993e364706816aba3e25717850c26c9cd0d89d",
  )
  assert_eq(
    @digest.hex_encode(
      @digest.sha1(b"abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq"),
    ),
    "84983e441c3bd26ebaae4aa1f95129e5e54670f1",
  )
}

///|
test "sha256 FIPS 180-4 vectors" {
  assert_eq(
    @digest.hex_encode(@digest.sha256(b"")),
    "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
  )
  assert_eq(
    @digest.hex_encode(@digest.sha256(b"abc")),
    "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
  )
  assert_eq(
    @digest.hex_encode(
      @digest.sha256(
        b"abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq",
      ),
    ),
    "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1",
  )
}

///|
test "sha1 and sha256 block-boundary lengths and incremental feeding" {
  for len in [55, 56, 63, 64, 65, 119, 120, 128, 129] {
    let payload = Bytes::makei(len, i => (i * 31 % 251).to_byte())
    let expected1 = @digest.sha1(payload)
    let expected256 = @digest.sha256(payload)
    for chunk in [1, 3, 7, 17, 64] {
      let h1 = @digest.Sha1Hasher::new()
      let h256 = @digest.Sha256Hasher::new()
      let mut pos = 0
      while pos < len {
        let end = if pos + chunk > len { len } else { pos + chunk }
        h1.update(payload[pos:end])
        h256.update(payload[pos:end])
        pos = end
      }
      assert_eq(h1.finalize(), expected1)
      assert_eq(h256.finalize(), expected256)
    }
  }
}

///|
test "base32 RFC 4648 vectors" {
  let cases : Array[(Bytes, String)] = [
    (b"", ""),
    (b"f", "MY======"),
    (b"fo", "MZXQ===="),
    (b"foo", "MZXW6==="),
    (b"foob", "MZXW6YQ="),
    (b"fooba", "MZXW6YTB"),
    (b"foobar", "MZXW6YTBOI======"),
  ]
  for pair in cases {
    let (raw, enc) = pair
    assert_eq(@digest.base32_encode(raw), enc)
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
  assert_eq(d1.length(), 5 + 32)
  assert_eq(d256.length(), 7 + 56)
  assert_eq(@digest.verify_warc_digest(d1, body), Ok(true))
  assert_eq(@digest.verify_warc_digest(d256, body), Ok(true))
  assert_eq(
    @digest.verify_warc_digest(
      "sha1:" + @digest.hex_encode(@digest.sha1(body)),
      body,
    ),
    Ok(true),
  )
  assert_eq(
    @digest.verify_warc_digest(
      "sha256:" + @digest.hex_encode(@digest.sha256(body)),
      body,
    ),
    Ok(true),
  )
  assert_eq(@digest.verify_warc_digest(d1, b"tampered"), Ok(false))
  assert_eq(@digest.verify_warc_digest(d256, b"tampered"), Ok(false))
  assert_true(
    @digest.verify_warc_digest("md5:d41d8cd98f00b204e9800998ecf8427e", b"")
    is Err(_),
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
  let h1 = @digest.Sha1Hasher::new()
  let h256 = @digest.Sha256Hasher::new()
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
  // Known empty-string SHA-256 Base64: 47DEQpj8HBSa+/TImW+5JCeuQeRkm5NMpJWZG3hSuFU=
  // Known empty-string SHA-1 Base64: 2jmj7l5rSw0yVb/vlWAYkK/YBwk=
  assert_eq(
    @digest.verify_warc_digest(
      "sha-256:47DEQpj8HBSa+/TImW+5JCeuQeRkm5NMpJWZG3hSuFU=", b"",
    ),
    Ok(true),
  )
  assert_eq(
    @digest.verify_warc_digest(
      "sha256:47DEQpj8HBSa-_TImW-5JCeuQeRkm5NMpJWZG3hSuFU", b"",
    ),
    Ok(true),
  )
  assert_eq(
    @digest.verify_warc_digest("sha-1:2jmj7l5rSw0yVb/vlWAYkK/YBwk=", b""),
    Ok(true),
  )
  assert_eq(
    @digest.verify_warc_digest("sha1:2jmj7l5rSw0yVb_vlWAYkK_YBwk", b""),
    Ok(true),
  )
  assert_eq(
    @digest.verify_warc_digest(
      "sha-256:47DEQpj8HBSa+/TImW+5JCeuQeRkm5NMpJWZG3hSuFU=", b"x",
    ),
    Ok(false),
  )
  // Non-zero trailing Base64 padding bits must be rejected
  assert_true(@digest.base64_decode("AB==") is Err(@digest.InvalidEncoding(_)))
  // Other ISO 28500 algorithms validate strict token characters
  assert_true(
    @digest.parse_warc_digest(
      "sha512:cf83e1357eefb8bdf1542850d66d8007d620e4050b5715dc83f4a921d36ce9ce",
    )
    is Ok(@digest.Other("sha512", _)),
  )
  assert_true(
    @digest.parse_warc_digest("bad algo:1234") is Err(@digest.InvalidFormat(_)),
  )
  assert_true(
    @digest.parse_warc_digest("sha512:bad space")
    is Err(@digest.InvalidFormat(_)),
  )
}
