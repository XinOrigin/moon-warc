///|
fn digest_fuzz_next(state : UInt64) -> UInt64 {
  state * 6364136223846793005UL + 1442695040888963407UL
}

///|
fn digest_fuzz_bytes(len : Int32, seed : UInt64) -> Bytes {
  let mut state = seed
  Bytes::makei(len, fn(_i) {
    state = digest_fuzz_next(state)
    ((state >> 33) & 0xffUL).to_int().to_byte()
  })
}

///|
fn digest_fuzz_strip_padding(s : String) -> String {
  let mut end = s.length()
  while end > 0 && s[end - 1] == '=' {
    end = end - 1
  }
  s[0:end].to_owned()
}

///|
fn digest_fuzz_base64_encode(data : BytesView) -> String {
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
test "digest fuzz: incremental hashers match one-shot across random lengths and chunk splits" {
  let lengths = [
    0, 1, 2, 3, 7, 15, 16, 31, 32, 55, 56, 57, 63, 64, 65, 111, 112, 113, 127, 128,
    129, 255, 256, 257, 511, 512,
  ]
  let chunk_sizes = [1, 2, 3, 5, 7, 13, 16, 31, 32, 63, 64, 65, 127, 128, 129]
  for len in lengths {
    let data = digest_fuzz_bytes(
      len,
      (len.to_uint64() + 17UL) * 0x9e3779b97f4a7c15UL,
    )
    let md5_ref = @digest.md5(data)
    let sha1_ref = @digest.sha1(data)
    let sha256_ref = @digest.sha256(data)
    let sha384_ref = @digest.sha384(data)
    let sha512_ref = @digest.sha512(data)
    for chunk in chunk_sizes {
      let h_md5 = @digest.Md5Hasher::new()
      let h_sha1 = @digest.Sha1Hasher::new()
      let h_sha256 = @digest.Sha256Hasher::new()
      let h_sha384 = @digest.Sha384Hasher::new()
      let h_sha512 = @digest.Sha512Hasher::new()
      let mut pos = 0
      while pos < len {
        let end = if pos + chunk > len { len } else { pos + chunk }
        let slice = data[pos:end]
        h_md5.update(slice)
        h_sha1.update(slice)
        h_sha256.update(slice)
        h_sha384.update(slice)
        h_sha512.update(slice)
        pos = end
      }
      assert_eq(h_md5.finalize(), md5_ref)
      assert_eq(h_sha1.finalize(), sha1_ref)
      assert_eq(h_sha256.finalize(), sha256_ref)
      assert_eq(h_sha384.finalize(), sha384_ref)
      assert_eq(h_sha512.finalize(), sha512_ref)
      // finalize is a non-destructive snapshot and can be called repeatedly
      assert_eq(h_md5.finalize(), md5_ref)
      assert_eq(h_sha512.finalize(), sha512_ref)
    }
  }
}

///|
test "digest fuzz: update after finalize continues the stream correctly" {
  let data = digest_fuzz_bytes(300, 0x123456789abcdef0UL)
  let h_md5 = @digest.Md5Hasher::new()
  let h_sha1 = @digest.Sha1Hasher::new()
  let h_sha256 = @digest.Sha256Hasher::new()
  let h_sha384 = @digest.Sha384Hasher::new()
  let h_sha512 = @digest.Sha512Hasher::new()
  h_md5.update(data[0:100])
  h_sha1.update(data[0:100])
  h_sha256.update(data[0:100])
  h_sha384.update(data[0:100])
  h_sha512.update(data[0:100])
  assert_eq(h_md5.finalize(), @digest.md5(data[0:100]))
  assert_eq(h_sha1.finalize(), @digest.sha1(data[0:100]))
  assert_eq(h_sha256.finalize(), @digest.sha256(data[0:100]))
  assert_eq(h_sha384.finalize(), @digest.sha384(data[0:100]))
  assert_eq(h_sha512.finalize(), @digest.sha512(data[0:100]))
  h_md5.update(data[100:300])
  h_sha1.update(data[100:300])
  h_sha256.update(data[100:300])
  h_sha384.update(data[100:300])
  h_sha512.update(data[100:300])
  assert_eq(h_md5.finalize(), @digest.md5(data))
  assert_eq(h_sha1.finalize(), @digest.sha1(data))
  assert_eq(h_sha256.finalize(), @digest.sha256(data))
  assert_eq(h_sha384.finalize(), @digest.sha384(data))
  assert_eq(h_sha512.finalize(), @digest.sha512(data))
}

///|
test "digest fuzz: base32/base64/hex round-trips and malformed inputs fail closed" {
  for len in 0..<=80 {
    let data = digest_fuzz_bytes(
      len,
      (len.to_uint64() + 3UL) * 0xbf58476d1ce4e5b9UL,
    )
    let b32 = @digest.base32_encode(data)
    assert_eq(@digest.base32_decode(b32), Ok(data))
    assert_eq(@digest.base32_decode(b32.to_lower()), Ok(data))
    let unpadded_b32 = digest_fuzz_strip_padding(b32)
    assert_eq(@digest.base32_decode(unpadded_b32), Ok(data))
    let b64 = digest_fuzz_base64_encode(data)
    assert_eq(@digest.base64_decode(b64), Ok(data))
    let unpadded_b64 = digest_fuzz_strip_padding(b64)
    assert_eq(@digest.base64_decode(unpadded_b64), Ok(data))
    let hex = @digest.hex_encode(data)
    assert_eq(@digest.hex_decode(hex), Ok(data))
    assert_eq(@digest.hex_decode(hex.to_upper()), Ok(data))
  }
  // Every single-character corruption of a valid Base32/Base64 string must either
  // decode to different bytes or fail closed; it must never panic.
  let alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567abcdefghijklmnopqrstuvwxyz0123456789+/=-_!"
  let sample = digest_fuzz_bytes(37, 0xfeedfacecafebeefUL)
  let b32 = @digest.base32_encode(sample)
  let b64 = digest_fuzz_base64_encode(sample)
  let hex = @digest.hex_encode(sample)
  for i in 0..<b32.length() {
    let mut state = (i.to_uint64() + 1UL) * 0x94d049bb133111ebUL
    state = digest_fuzz_next(state)
    let ch = alphabet[(state >> 33).to_int() % alphabet.length()]
      .to_int()
      .to_char()
      .unwrap()
    let mutated = b32[0:i].to_owned() +
      ch.to_string() +
      b32[i + 1:b32.length()].to_owned()
    match @digest.base32_decode(mutated) {
      Ok(decoded) => assert_true(decoded != sample || mutated == b32)
      Err(_) => ()
    }
  }
  for i in 0..<b64.length() {
    let mut state = (i.to_uint64() + 9UL) * 0x94d049bb133111ebUL
    state = digest_fuzz_next(state)
    let ch = alphabet[(state >> 33).to_int() % alphabet.length()]
      .to_int()
      .to_char()
      .unwrap()
    let mutated = b64[0:i].to_owned() +
      ch.to_string() +
      b64[i + 1:b64.length()].to_owned()
    match @digest.base64_decode(mutated) {
      Ok(decoded) => assert_true(decoded != sample || mutated == b64)
      Err(_) => ()
    }
  }
  for i in 0..<hex.length() {
    let mut state = (i.to_uint64() + 21UL) * 0x94d049bb133111ebUL
    state = digest_fuzz_next(state)
    let ch = alphabet[(state >> 33).to_int() % alphabet.length()]
      .to_int()
      .to_char()
      .unwrap()
    let mutated = hex[0:i].to_owned() +
      ch.to_string() +
      hex[i + 1:hex.length()].to_owned()
    match @digest.hex_decode(mutated) {
      Ok(decoded) => assert_true(decoded != sample || mutated == hex)
      Err(_) => ()
    }
  }
  assert_true(@digest.base32_decode("") is Ok(b""))
  assert_true(@digest.base64_decode("") is Ok(b""))
  assert_true(@digest.hex_decode("") is Ok(b""))
  assert_true(@digest.base32_decode("A") is Err(_))
  assert_true(@digest.base32_decode("AAA") is Err(_))
  assert_eq(@digest.base32_decode("AAAAA"), Ok(b"\x00\x00\x00"))
  assert_true(@digest.base32_decode("========") is Err(_))
  assert_true(@digest.base64_decode("A") is Err(_))
  assert_true(@digest.base64_decode("====") is Err(_))
  assert_true(@digest.hex_decode("0") is Err(_))
}

///|
test "digest fuzz: WARC digest parse/verify across algorithms, encodings, and unknown fail-closed" {
  for len in [0, 1, 5, 31, 64, 127, 200] {
    let data = digest_fuzz_bytes(
      len,
      (len.to_uint64() + 41UL) * 0x9e3779b97f4a7c15UL,
    )
    let encoded : Array[String] = [
      "md5:" + @digest.hex_encode(@digest.md5(data)),
      "md5:" + @digest.base32_encode(@digest.md5(data)),
      "md5:" + digest_fuzz_base64_encode(@digest.md5(data)),
      "sha1:" + @digest.hex_encode(@digest.sha1(data)),
      "sha-1:" + @digest.base32_encode(@digest.sha1(data)),
      "sha1:" + digest_fuzz_base64_encode(@digest.sha1(data)),
      "sha256:" + @digest.hex_encode(@digest.sha256(data)),
      "sha-256:" + @digest.base32_encode(@digest.sha256(data)),
      "sha256:" + digest_fuzz_base64_encode(@digest.sha256(data)),
      "sha384:" + @digest.hex_encode(@digest.sha384(data)),
      "sha-384:" + @digest.base32_encode(@digest.sha384(data)),
      "sha384:" + digest_fuzz_base64_encode(@digest.sha384(data)),
      "sha512:" + @digest.hex_encode(@digest.sha512(data)),
      "sha-512:" + @digest.base32_encode(@digest.sha512(data)),
      "sha512:" + digest_fuzz_base64_encode(@digest.sha512(data)),
    ]
    for d in encoded {
      assert_eq(@digest.verify_warc_digest(d, data), Ok(true))
      let tampered = digest_fuzz_bytes(
        len + 1,
        (len.to_uint64() + 43UL) * 0x9e3779b97f4a7c15UL,
      )
      assert_eq(@digest.verify_warc_digest(d, tampered), Ok(false))
    }
    // Unpadded Base32/Base64 variants for each algorithm
    let md5_b32 = @digest.format_warc_digest_md5(data)
    let sha1_b32 = @digest.format_warc_digest_sha1(data)
    let sha256_b32 = @digest.format_warc_digest_sha256(data)
    let sha384_b32 = @digest.format_warc_digest_sha384(data)
    let sha512_b32 = @digest.format_warc_digest_sha512(data)
    for
      d in [
        digest_fuzz_strip_padding(md5_b32),
        digest_fuzz_strip_padding(sha1_b32),
        digest_fuzz_strip_padding(sha256_b32),
        digest_fuzz_strip_padding(sha384_b32),
        digest_fuzz_strip_padding(sha512_b32),
      ] {
      assert_eq(@digest.verify_warc_digest(d, data), Ok(true))
    }
  }
  // Unknown algorithms parse as Other but verification is fail-closed.
  for algo in ["sha999", "blake2b", "sha3-256", "md4"] {
    let header = algo + ":deadbeef"
    match @digest.parse_warc_digest(header) {
      Ok(@digest.Other(a, _)) => assert_eq(a, algo)
      _ => fail("expected Other for unknown algorithm " + algo)
    }
    assert_true(
      @digest.verify_warc_digest(header, b"anything")
      is Err(@digest.InvalidAlgorithm(_)),
    )
  }
  // Malformed headers fail closed with typed errors.
  for
    bad in [
      "", "no-colon", ":value", "sha256:", "sha256: ", "bad algo:1234", "sha256:zzzz",
      "sha1:TOOSHORT", "md5:1234", "sha384:abcd", "sha512:abcd", "sha256:!!!!", "sha-256:!!!!",
    ] {
    assert_true(@digest.parse_warc_digest(bad) is Err(_))
    assert_true(@digest.verify_warc_digest(bad, b"x") is Err(_))
  }
  // Algorithm names are case-insensitive and whitespace-tolerant.
  let body = b"case-insensitive digest"
  let upper = "  SHA-256 :  " +
    @digest.hex_encode(@digest.sha256(body)).to_upper() +
    "  "
  assert_eq(@digest.verify_warc_digest(upper, body), Ok(true))
  // Random malformed digest strings never panic and never accept unknown algorithms.
  let chars = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789:+-_= /!"
  let mut state = 0x0123456789abcdefUL
  for _ in 0..<200 {
    state = digest_fuzz_next(state)
    let len = ((state >> 32) & 0x1fUL).to_int()
    let sb = StringBuilder()
    for _ in 0..<len {
      state = digest_fuzz_next(state)
      sb.write_char(
        chars[(state >> 33).to_int() % chars.length()]
        .to_int()
        .to_char()
        .unwrap(),
      )
    }
    let s = sb.to_string()
    match @digest.parse_warc_digest(s) {
      Ok(@digest.Other(_, _)) =>
        assert_true(
          @digest.verify_warc_digest(s, b"x")
          is Err(@digest.InvalidAlgorithm(_)),
        )
      Ok(_) | Err(_) => ()
    }
  }
}
