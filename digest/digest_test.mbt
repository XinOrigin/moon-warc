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
  assert_eq(
    @digest.verify_warc_digest("md5:d41d8cd98f00b204e9800998ecf8427e", b""),
    Ok(true),
  )
  assert_eq(
    @digest.verify_warc_digest("md5:d41d8cd98f00b204e9800998ecf8427e", b"x"),
    Ok(false),
  )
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
  // Short sha512 value is now strictly rejected as InvalidLength
  assert_true(
    @digest.parse_warc_digest(
      "sha512:cf83e1357eefb8bdf1542850d66d8007d620e4050b5715dc83f4a921d36ce9ce",
    )
    is Err(@digest.InvalidLength(_)),
  )
  // Other ISO 28500 algorithms validate strict token characters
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
  // RFC 1321 MD5 vectors
  assert_eq(
    @digest.hex_encode(@digest.md5(b"")),
    "d41d8cd98f00b204e9800998ecf8427e",
  )
  assert_eq(
    @digest.hex_encode(@digest.md5(b"abc")),
    "900150983cd24fb0d6963f7d28e17f72",
  )
  assert_eq(
    @digest.hex_encode(
      @digest.md5(
        b"abcdefghbcdefghicdefghijdefghijkefghijklfghijklmghijklmnhijklmnoijklmnopjklmnopqklmnopqrlmnopqrsmnopqrstnopqrstu",
      ),
    ),
    "03dd8807a93175fb062dfb55dc7d359c",
  )
  // FIPS 180-4 SHA-384 vectors
  assert_eq(
    @digest.hex_encode(@digest.sha384(b"")),
    "38b060a751ac96384cd9327eb1b1e36a21fdb71114be07434c0cc7bf63f6e1da274edebfe76f65fbd51ad2f14898b95b",
  )
  assert_eq(
    @digest.hex_encode(@digest.sha384(b"abc")),
    "cb00753f45a35e8bb5a03d699ac65007272c32ab0eded1631a8b605a43ff5bed8086072ba1e7cc2358baeca134c825a7",
  )
  assert_eq(
    @digest.hex_encode(
      @digest.sha384(
        b"abcdefghbcdefghicdefghijdefghijkefghijklfghijklmghijklmnhijklmnoijklmnopjklmnopqklmnopqrlmnopqrsmnopqrstnopqrstu",
      ),
    ),
    "09330c33f71147e83d192fc782cd1b4753111b173b3b05d22fa08086e3b0f712fcc7c71a557e2db966c3e9fa91746039",
  )
  // FIPS 180-4 SHA-512 vectors
  assert_eq(
    @digest.hex_encode(@digest.sha512(b"")),
    "cf83e1357eefb8bdf1542850d66d8007d620e4050b5715dc83f4a921d36ce9ce47d0d13c5d85f2b0ff8318d2877eec2f63b931bd47417a81a538327af927da3e",
  )
  assert_eq(
    @digest.hex_encode(@digest.sha512(b"abc")),
    "ddaf35a193617abacc417349ae20413112e6fa4e89a97ea20a9eeee64b55d39a2192992a274fc1a836ba3c23a3feebbd454d4423643ce80e2a9ac94fa54ca49f",
  )
  assert_eq(
    @digest.hex_encode(
      @digest.sha512(
        b"abcdefghbcdefghicdefghijdefghijkefghijklfghijklmghijklmnhijklmnoijklmnopjklmnopqklmnopqrlmnopqrsmnopqrstnopqrstu",
      ),
    ),
    "8e959b75dae313da8cf4f72814fc143f8f7779c6eb9f7fa17299aeadb6889018501d289e4900f7e4331b99dec4b5433ac7d329eeb6dd26545e96e55b874be909",
  )
  // Block-boundary lengths (64B for MD5, 128B for SHA-384/SHA-512) & incremental streaming
  for len in [55, 56, 63, 64, 65, 111, 112, 127, 128, 129, 255, 256] {
    let payload = Bytes::makei(len, i => (i * 37 % 251).to_byte())
    let h_md5 = @digest.Md5Hasher::new()
    let h_384 = @digest.Sha384Hasher::new()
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
  // Base32 (padded & unpadded), Base64, Hex, and hyphenated algorithm parsing/verification
  let sample = b"0123456789abcdef"
  let md5_b32 = @digest.format_warc_digest_md5(sample)
  let md5_b32_unpadded = md5_b32[0:md5_b32.length() - 6].to_owned()
  let md5_hex = "md5:" + @digest.hex_encode(@digest.md5(sample))
  let s384_b32 = @digest.format_warc_digest_sha384(sample)
  let s384_b32_unpadded = s384_b32[0:s384_b32.length() - 3].to_owned()
  let s384_hex = "sha-384:" + @digest.hex_encode(@digest.sha384(sample))
  let s512_b32 = @digest.format_warc_digest_sha512(sample)
  let s512_b32_unpadded = s512_b32[0:s512_b32.length() - 1].to_owned()
  let s512_hex = "sha-512:" + @digest.hex_encode(@digest.sha512(sample))
  for
    d in [
      md5_b32, md5_b32_unpadded, md5_hex, s384_b32, s384_b32_unpadded, s384_hex,
      s512_b32, s512_b32_unpadded, s512_hex,
    ] {
    assert_eq(@digest.verify_warc_digest(d, sample), Ok(true))
    assert_eq(@digest.verify_warc_digest(d, b"tampered"), Ok(false))
  }
  // Known empty-string Base64 digests for MD5, SHA-384, SHA-512
  assert_eq(
    @digest.verify_warc_digest("md5:1B2M2Y8AsgTpgAmY7PhCfg==", b""),
    Ok(true),
  )
  assert_eq(
    @digest.verify_warc_digest(
      "sha384:OLBgp1GsljhM2TJ+sbHjaiH9txEUvgdDTAzHv2P24donTt6/529l+9Ua0vFImLlb",
      b"",
    ),
    Ok(true),
  )
  assert_eq(
    @digest.verify_warc_digest(
      "sha512:z4PhNX7vuL3xVChQ1m2AB9Yg5AULVxXcg/SpIdNs6c5H0NE8XYXysP+DGNKHfuwvY7kxvUdBeoGlODJ6+SfaPg==",
      b"",
    ),
    Ok(true),
  )
  assert_eq(
    @digest.verify_warc_digest(
      "sha-512:z4PhNX7vuL3xVChQ1m2AB9Yg5AULVxXcg_SpIdNs6c5H0NE8XYXysP-DGNKHfuwvY7kxvUdBeoGlODJ6-SfaPg",
      b"",
    ),
    Ok(true),
  )
}
