///|
fn mutate_check(
  kind : Int32,
  original : String,
  sample : Bytes,
  alphabet : String,
  seed : UInt64,
) -> Unit raise {
  for i in 0..<original.length() {
    let mut state = (i.to_uint64() + seed) * 0x94d049bb133111ebUL
    state = test_next(state)
    let ch = alphabet[test_pick(state, alphabet.length())]
      .to_int()
      .to_char()
      .unwrap()
    let mutated = original[0:i].to_owned() +
      ch.to_string() +
      original[i + 1:original.length()].to_owned()
    let decoded = match kind {
      0 => @digest.base32_decode(mutated)
      1 => @digest.base64_decode(mutated)
      _ => @digest.hex_decode(mutated)
    }
    let _ = if decoded is Ok(d) {
      assert_true(d != sample || mutated == original)
    } else {
      ()
    }
  }
}

///|
test "digest fuzz: incremental hashers match one-shot across random lengths and chunk splits" {
  let lengths = [
    0, 1, 2, 3, 7, 15, 16, 31, 32, 55, 56, 57, 63, 64, 65, 111, 112, 113, 127, 128,
    129, 255, 256, 257, 511, 512,
  ]
  let chunk_sizes = [1, 2, 3, 5, 7, 13, 16, 31, 32, 63, 64, 65, 127, 128, 129]
  for len in lengths {
    let data = test_bytes(len, (len.to_uint64() + 17UL) * 0x9e3779b97f4a7c15UL)
    let (md5_ref, sha1_ref) = (@digest.md5(data), @digest.sha1(data))
    let (sha256_ref, sha384_ref) = (@digest.sha256(data), @digest.sha384(data))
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
      assert_eq((h_md5.finalize(), h_sha1.finalize()), (md5_ref, sha1_ref))
      assert_eq(h_sha256.finalize(), sha256_ref)
      assert_eq(h_sha384.finalize(), sha384_ref)
      assert_eq((h_sha512.finalize(), h_md5.finalize()), (sha512_ref, md5_ref))
      assert_eq(h_sha512.finalize(), sha512_ref)
    }
  }
}

///|
test "digest fuzz: update after finalize continues the stream correctly" {
  let data = test_bytes(300, 0x123456789abcdef0UL)
  let (h_md5, h_sha1) = (@digest.Md5Hasher::new(), @digest.Sha1Hasher::new())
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
    let data = test_bytes(len, (len.to_uint64() + 3UL) * 0xbf58476d1ce4e5b9UL)
    let b32 = @digest.base32_encode(data)
    assert_eq(@digest.base32_decode(b32), Ok(data))
    assert_eq(@digest.base32_decode(b32.to_lower()), Ok(data))
    assert_eq(@digest.base32_decode(strip_padding(b32)), Ok(data))
    let b64 = base64_encode_test(data)
    assert_eq(@digest.base64_decode(b64), Ok(data))
    assert_eq(@digest.base64_decode(strip_padding(b64)), Ok(data))
    let hex = @digest.hex_encode(data)
    assert_eq(@digest.hex_decode(hex), Ok(data))
    assert_eq(@digest.hex_decode(hex.to_upper()), Ok(data))
  }
  let alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567abcdefghijklmnopqrstuvwxyz0123456789+/=-_!"
  let sample = test_bytes(37, 0xfeedfacecafebeefUL)
  mutate_check(0, @digest.base32_encode(sample), sample, alphabet, 1UL)
  mutate_check(1, base64_encode_test(sample), sample, alphabet, 9UL)
  mutate_check(2, @digest.hex_encode(sample), sample, alphabet, 21UL)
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
    let data = test_bytes(len, (len.to_uint64() + 41UL) * 0x9e3779b97f4a7c15UL)
    let tampered = test_bytes(
      len + 1,
      (len.to_uint64() + 43UL) * 0x9e3779b97f4a7c15UL,
    )
    let digests = [
      ("md5", @digest.md5(data)),
      ("sha1", @digest.sha1(data)),
      ("sha256", @digest.sha256(data)),
      ("sha384", @digest.sha384(data)),
      ("sha512", @digest.sha512(data)),
    ]
    for pair in digests {
      let (name, dg) = pair
      let encoded = [
        name + ":" + @digest.hex_encode(dg),
        name + ":" + @digest.base32_encode(dg),
        name + ":" + base64_encode_test(dg),
      ]
      for d in encoded {
        assert_eq(@digest.verify_warc_digest(d, data), Ok(true))
        assert_eq(@digest.verify_warc_digest(d, tampered), Ok(false))
      }
    }
    let formatted = [
      @digest.format_warc_digest_md5(data),
      @digest.format_warc_digest_sha1(data),
      @digest.format_warc_digest_sha256(data),
      @digest.format_warc_digest_sha384(data),
      @digest.format_warc_digest_sha512(data),
    ]
    for d in formatted {
      assert_eq(@digest.verify_warc_digest(d, data), Ok(true))
      assert_eq(@digest.verify_warc_digest(strip_padding(d), data), Ok(true))
    }
  }
  for algo in ["sha999", "blake2b", "sha3-256", "md4"] {
    let header = algo + ":deadbeef"
    let parsed = @digest.parse_warc_digest(header)
    let _ = if parsed is Ok(@digest.Other(a, _)) {
      assert_eq(a, algo)
    } else {
      fail("expected Other for unknown algorithm " + algo)
    }
    assert_true(
      @digest.verify_warc_digest(header, b"anything")
      is Err(@digest.InvalidAlgorithm(_)),
    )
  }
  for
    bad in [
      "", "no-colon", ":value", "sha256:", "sha256: ", "bad algo:1234", "sha256:zzzz",
      "sha1:TOOSHORT", "md5:1234", "sha384:abcd", "sha512:abcd", "sha256:!!!!", "sha-256:!!!!",
    ] {
    assert_true(@digest.parse_warc_digest(bad) is Err(_))
    assert_true(@digest.verify_warc_digest(bad, b"x") is Err(_))
  }
  let body = b"case-insensitive digest"
  let upper = "  SHA-256 :  " +
    @digest.hex_encode(@digest.sha256(body)).to_upper() +
    "  "
  assert_eq(@digest.verify_warc_digest(upper, body), Ok(true))
  let chars = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789:+-_= /!"
  let mut state = 0x0123456789abcdefUL
  for _ in 0..<200 {
    state = test_next(state)
    let (len, sb) = (((state >> 32) & 0x1fUL).to_int(), StringBuilder())
    for _ in 0..<len {
      state = test_next(state)
      sb.write_char(
        chars[test_pick(state, chars.length())].to_int().to_char().unwrap(),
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
