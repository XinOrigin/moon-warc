///|
fn digest_prop_next(state : UInt64) -> UInt64 {
  state * 6364136223846793005UL + 1442695040888963407UL
}

///|
fn digest_prop_bytes(len : Int32, seed : UInt64) -> Bytes {
  let mut state = seed
  Bytes::makei(len, fn(_i) {
    state = digest_prop_next(state)
    ((state >> 33) & 0xffUL).to_int().to_byte()
  })
}

///|
fn digest_prop_pick(state : UInt64, n : Int32) -> Int32 {
  if n <= 0 {
    0
  } else {
    ((state >> 33) & 0x7fffffffUL).to_int() % n
  }
}

///|
fn digest_prop_base64_encode(data : BytesView) -> String {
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
fn digest_prop_strip_padding(s : String) -> String {
  let mut end = s.length()
  while end > 0 && s[end - 1] == '=' {
    end = end - 1
  }
  s[0:end].to_owned()
}

///|
fn digest_prop_urlsafe(s : String) -> String {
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
test "digest property: differential vectors against hashlib for all five algorithms" {
  let vectors : Array[(Int32, UInt64, Array[String])] = [
    (
      0,
      0x81af155173f23d65UL,
      [
        "d41d8cd98f00b204e9800998ecf8427e", "da39a3ee5e6b4b0d3255bfef95601890afd80709",
        "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855", "38b060a751ac96384cd9327eb1b1e36a21fdb71114be07434c0cc7bf63f6e1da274edebfe76f65fbd51ad2f14898b95b",
        "cf83e1357eefb8bdf1542850d66d8007d620e4050b5715dc83f4a921d36ce9ce47d0d13c5d85f2b0ff8318d2877eec2f63b931bd47417a81a538327af927da3e",
      ],
    ),
    (
      1,
      0x1fe68f0af33cb97aUL,
      [
        "9dd4e461268c8034f5c8564e155c67a6", "11f6ad8ec52a2984abaafd7c3b516503785c2072",
        "2d711642b726b04401627ca9fbac32f5c8530fb1903cc4db02258717921a4881", "d752c2c51fba0e29aa190570a9d4253e44077a058d3297fa3a5630d5bd012622f97c28acaed313b5c83bb990caa7da85",
        "a4abd4448c49562d828115d13a1fccea927f52b4d5459297f8b43e42da89238bc13626e43dcb38ddb082488927ec904fb42057443983e88585179d50551afe62",
      ],
    ),
    (
      2,
      0xbe1e08c47287358fUL,
      [
        "36971439cdb8538485c1d3e309f2900a", "10b35048cf4838a005220fcb125f9f94acf96115",
        "a71d88abf85a4cdff4ca234a175c53b60794fb525bfde48dc2a6fb72725d465a", "0f19cba155d5ca288a02599bd856913a4a385289b23be9f216d3e594ac908a9a8e9af0b0c09f24f0458fbcf97b7d5bdb",
        "d6018a0ae6b40ad1bba0b70c6d39c8b438cf06d194c18ef36f4b39da0f89b9d3d9aa322405d02d5bd9be9f76a265e4a1026dd9f47b9edb1614b7aa893f0d09a4",
      ],
    ),
    (
      3,
      0x5c55827df1d1b1a4UL,
      [
        "b87f757537e79f678e2bd997aa951e49", "a3d3fb26c548ddd09a6755d1d132b70687dc7469",
        "719ef46098124e55aa472ea691a5c1210ff94076dbfb43fa6c59ff6dc4e01064", "ae73e2cc0848a92e1cbfd3aba5a5544b524029e2a3c548f6a14b9cf3955cc7675f349e095b3e65523fe24214d87c9612",
        "0d18099dce845c8e98cbb6b5a46b88800e90054e5311060141581fdb3b9ed781410ae4b59c4b09d41c3ab76c561ace8fbc50be17c1e35f5e7f762fbb6b616575",
      ],
    ),
    (
      7,
      0xd5336963eefba1f8UL,
      [
        "fbacff3f4c2c86eaf378c509fba0bf2b", "bd99c14bbdb628de1f68c937638a2778e9c12eb3",
        "3ca1a7597c4ad1b9e45f7f519e20e8b1f2f124b7f8910a674cfaa382cbf6413d", "41f5f2e5e7aa761779b222d690bebf531445abfb442856a957b72e123af7d222437115772a36dade5a0ab4d740ed6771",
        "dbdc2b391c4be4a769ea1572288ce7ed379da777547613c8884184b48f1ecc603a916f9f0715f0e2a6bb4d4e78f76ed2b5b8228616cdc811e48c786c29513e4f",
      ],
    ),
    (
      31,
      0xaa66d2c7ddf743f0UL,
      [
        "2d85e708ed3647c29df924e0f4c58cf2", "e3cbb92bcd62e3a829e961da347752b663535a26",
        "bd06928f951ddf0d04a3f06bf85661e0c1fa4101ff67caef26a4ed3d0e18d6d6", "7a302ae2c0379986c0e818af45bc83093ee2fcbf60c0c7f1c027f2c8267311728511a95acfbb98a3f698ee930309ddb2",
        "3b791eef9fa92d9bb84f84727c7ab3098b960bfdbb1cf45882a1df3ccac9492938def2ee068088be4da06cae0e4948d99a3dbb5aecf6edc5ed1dd5b4b118c3f0",
      ],
    ),
    (
      55,
      0x7f9a3c2bccf2e5e8UL,
      [
        "f2b0401efdefe0224008e96a844c72a7", "602308dd04a8850d5b520ee763b572ea2f9a9e08",
        "58e4209e16422d9bbc2f83a9cca2b56006c4b241ffd09c706dc9680d1b24d2ab", "8b0b69deb9ac409cc7a3533aff4303873e5931c454409d1ff57648db46da325de72d3095224ac3ed13a94dafdf192d22",
        "a4620b83797b926caf536461652a98593beafd8d551adc74806a7ad1069db62e1a7341ac99d6177ff4907fb0b54461ee0125e95bce29bb152b5b5ee452409dc4",
      ],
    ),
    (
      56,
      0x1dd1b5e54c3d61fdUL,
      [
        "e682aab5136f6a18be20f76b1623ef0a", "c7786714b95fc32ffa0d3190be4666d184ec737d",
        "21183b236a093e361c1bbda4ed3641d5c7a82005ff804cbb219b9f386b0f3c7f", "b7a26b427863ae7f10b8804663604c5d6ffa75774f3927ffcfd95c0e8b3c6249a4906a78f3ef18bf6623f5ce0d80dff4",
        "d844a429bae593cbe1ed396471e7d0c0ece5a502539b16e8d30ce4dd983ac3b997654eb9dcb9bf381358cc75923dec025f4284d013265e62758b04c1b42a227b",
      ],
    ),
    (
      63,
      0x715609f7c746c690UL,
      [
        "6dfbe544ea2a2a5f5b2bd7cf695d4418", "97c9dfc69c13e02044d43f57d1a1c234a1a05479",
        "c3410dfdc6049814e840a1922806cebdc7e81a87826f4292052630b434f68cc0", "21cdeefafdd8248b2363546be35f872064bcb83c7ecb01e5e1a64b806cb1c203f5403887c2c81585c1bb8b0a700b17ae",
        "216f5833335bcdef06ebc560b25e12e721c84818e9184303320f08eeaf3394bbc04f0dba9d16ca184da077bec9b4d895c66647a67b2420b3dfa86020dc9721b1",
      ],
    ),
    (
      64,
      0x0f8d83b1469142a5UL,
      [
        "8fea58a269279428b1114054dcdaa83e", "a5fc24191bb094f95159ddb6b8e7e8da00a12b54",
        "257fe18efbf457d356e3cd5d1d895d43cda6faa964bf43cf83e4b16b7bbe28e9", "c728d88835b9f728004e8e927dd6200e209197e6b70dba1a333251472e8a6ee2cad294d416dd688a3633dad62223e203",
        "7c8306cfd5340f7e26391570980c824489f824e446256931da80515e238245f1e82f8c50ec33c532a22a04b4fa12fe69b2785c891c7c9189a5054fee790d8baf",
      ],
    ),
    (
      65,
      0xadc4fd6ac5dbbebaUL,
      [
        "e7e10ee584eb75d0e36c5794287bf29d", "b24b2af5f824f3da63d01c398b60925c241d0dc7",
        "d13d75f2c391560a19dc7ffc0751f0d78ddfd4f40a7bef3b08cd2304b7092177", "2a60c6c735b719e6f13385186e649ab49b113f9c580bfe4c66d5ff88bf7c27c607e42171a9e1073662249803b2883c9a",
        "c94ff286ecdc472e1562420e7641713aea3f2443d8cbb18417b76309d8ef8bf0ee2c052633e21ec1a5bb9ca5f8085edf3a02c8b790666ce3f031eff523b64302",
      ],
    ),
    (
      127,
      0xff34785799e5cbd0UL,
      [
        "79a59624cdce8def4d2fadb8b3cb4519", "4f6063cdaa33fba409b40904c012f90837541615",
        "cacae5fcfd4339d442ae95ea7035f581ae1fcb7f163a395884abdb6d66818fa8", "62bd30f3290107487b501ec8835b4247378618ad96d1e4aad0e2ee7ce648e7fcf1bc7e2ffde90c1ec71f4eed154440e7",
        "906934470d57d2d07f35890dfee04826e255ff2e9f0ade477b6ce8dab89e22f3e9d60e657ec0442368bc6536333ca6e457912851ec488a7dd17d328df5f0c65e",
      ],
    ),
    (
      128,
      0x9d6bf211193047e5UL,
      [
        "8694c9b8da30cfa20a3ddca9fd36cf81", "959f6224b176361e7dcaac5d74128b60618b942f",
        "287080f601f11329ea26d42b79156af5430c52fd69b39154222bf2bd1672e711", "7f85ee4b492bf8d715a87b3776bc13e1edfa5cf9778f1f9c490d98146add2b728a98ceffce8d315aced842c4beafb2ac",
        "4c4377d95650387333e51e8766bc33d08bd899af2f4a3314f71386ee83ede322110836b7dbf147d9f3c908b5551809988e59e0a3aa7e35007acdffb8d4ffe245",
      ],
    ),
    (
      129,
      0x3ba36bca987ac3faUL,
      [
        "5183cf6029c22f79fa5f7f743fa0a4ac", "88d8e112212ca96f3f0a88b40e17ea4b470565d9",
        "de98804c53b9e24daee684997aac24d80f3eb69414571caab83d9b7c1defedf9", "21b98455ef6da83554a0aa2fafdf4bdca986d3176e6d17f5485fcf1d148918a6afd15eaf5125b564ed3c1e4fec635f4a",
        "aa9697367acf8f8a069d54241afca82221b04f6a7bf2eb6d35d829d6d7b84d025b4fe67863d76700882b7cbb7daa69ee640fb0dd5fc50371b076e2f32539fecc",
      ],
    ),
    (
      255,
      0x1af155173f23d650UL,
      [
        "3e639b05c97a879e72dc943d45df47d3", "3c505829f4809326fa28233f93ac10b97d9038bf",
        "448b10700d0134a5cf53459bc3fdb2d22645cd2d21c9dbcc026aabadc787617a", "47329d5e3c50f937bc3bed650fb95c12a9b92a4fb77f22ac163b6f9faa014f842482dd08c96b327ae68ab93b01b343b3",
        "45b5f33208c889d47dedeaddfc68a6961f8a44cf25e6fa682a054b694eb415b99791a3fabeab1f2c68706bf34b84ee4268b465cd18e401382eeaa82979d5af8c",
      ],
    ),
    (
      256,
      0xb928ced0be6e5265UL,
      [
        "70fc5768e91d13f9fe9cd4dd2dc7572e", "7db72767fda34c5aa45eb5ff42bff26742644587",
        "8eba609d11396b3b5b34a3266ebcdc1beb90be778846bbffcd47f04e625f2db3", "8b1e7af395fa05fee055feaa64e2fa4af9a207d78bded1d8d3a894e030365669fb6c73987753f6ef874cb02f9779f6ef",
        "1439e33e7beab082360076453cc92019b12cfe2510ecd140a807b3cce9ecb31f2f1bdfbf6468f73509d9e0df5c4b2005408f220b0fabcd112931ae15777ef0df",
      ],
    ),
    (
      1000,
      0x8a6291eaaee6ef6dUL,
      [
        "3f3376093711e62b6985b5d6cb61847c", "f4cdd4f584831316dc2fb36a572237933ff2ec7e",
        "9a2e0c208e3c295eb6a79254a86b59be18c16a8a92700a9aef0921b42cc5408c", "24fcd5a15174b2edb9877ca0a83ba1304e3c0dfbbc0e0d00e6bb9146320a3cfc4a9cb0b552f866c4e559671369970dc4",
        "29f21c5c25638cc1f7e3eaa108a3282a3128c19f6f926d984a0ae596ba5f5661d9600a0e4025afc20b972acd34e80abe072e37decf25dd3f93be31eb5c08fba8",
      ],
    ),
  ]
  for v in vectors {
    let (len, seed, expected) = v
    let data = digest_prop_bytes(len, seed)
    assert_eq(@digest.hex_encode(@digest.md5(data)), expected[0])
    assert_eq(@digest.hex_encode(@digest.sha1(data)), expected[1])
    assert_eq(@digest.hex_encode(@digest.sha256(data)), expected[2])
    assert_eq(@digest.hex_encode(@digest.sha384(data)), expected[3])
    assert_eq(@digest.hex_encode(@digest.sha512(data)), expected[4])
  }
}

///|
test "digest property: incremental hashers match one-shot under random chunk splits and empty updates" {
  let mut state = 0x3141592653589793UL
  for round in 0..<40 {
    state = digest_prop_next(state)
    let len = digest_prop_pick(state, 1200)
    state = digest_prop_next(state)
    let data = digest_prop_bytes(len, state)
    let h_md5 = @digest.Md5Hasher::new()
    let h_sha1 = @digest.Sha1Hasher::new()
    let h_sha256 = @digest.Sha256Hasher::new()
    let h_sha384 = @digest.Sha384Hasher::new()
    let h_sha512 = @digest.Sha512Hasher::new()
    let mut pos = 0
    while pos < len {
      state = digest_prop_next(state)
      let chunk = 1 + digest_prop_pick(state, 97)
      let end = if pos + chunk > len { len } else { pos + chunk }
      let slice = data[pos:end]
      h_md5.update(slice)
      h_sha1.update(slice)
      h_sha256.update(slice)
      h_sha384.update(slice)
      h_sha512.update(slice)
      // Empty updates must be no-ops.
      h_md5.update(b"")
      h_sha1.update(b"")
      h_sha256.update(b"")
      h_sha384.update(b"")
      h_sha512.update(b"")
      pos = end
    }
    assert_eq(h_md5.finalize(), @digest.md5(data))
    assert_eq(h_sha1.finalize(), @digest.sha1(data))
    assert_eq(h_sha256.finalize(), @digest.sha256(data))
    assert_eq(h_sha384.finalize(), @digest.sha384(data))
    assert_eq(h_sha512.finalize(), @digest.sha512(data))
    // Repeated finalize must be stable.
    assert_eq(h_md5.finalize(), @digest.md5(data))
    assert_eq(h_sha512.finalize(), @digest.sha512(data))
    ignore(round)
  }
}

///|
test "digest property: base32/base64/hex RFC 4648 vectors and malformed inputs fail closed" {
  let b64_vectors : Array[(Bytes, String)] = [
    (b"", ""),
    (b"f", "Zg=="),
    (b"fo", "Zm8="),
    (b"foo", "Zm9v"),
    (b"foob", "Zm9vYg=="),
    (b"fooba", "Zm9vYmE="),
    (b"foobar", "Zm9vYmFy"),
  ]
  for pair in b64_vectors {
    let (raw, enc) = pair
    assert_eq(digest_prop_base64_encode(raw), enc)
    assert_eq(@digest.base64_decode(enc), Ok(raw))
    assert_eq(@digest.base64_decode(digest_prop_strip_padding(enc)), Ok(raw))
    assert_eq(
      @digest.base64_decode(digest_prop_urlsafe(digest_prop_strip_padding(enc))),
      Ok(raw),
    )
  }
  let b32_vectors : Array[(Bytes, String)] = [
    (b"", ""),
    (b"f", "MY======"),
    (b"fo", "MZXQ===="),
    (b"foo", "MZXW6==="),
    (b"foob", "MZXW6YQ="),
    (b"fooba", "MZXW6YTB"),
    (b"foobar", "MZXW6YTBOI======"),
  ]
  for pair in b32_vectors {
    let (raw, enc) = pair
    assert_eq(@digest.base32_encode(raw), enc)
    assert_eq(@digest.base32_decode(enc), Ok(raw))
    assert_eq(@digest.base32_decode(enc.to_lower()), Ok(raw))
    assert_eq(@digest.base32_decode(digest_prop_strip_padding(enc)), Ok(raw))
  }
  for
    bad_b32 in [
      "A", "AAA", "AAAAAA", "========", "A=======", "MZXW6==", "MZXW6======", "MZXW7===",
      "MZ======", "MZXW6YTBOI=====", "MZXW6!===", "MZXW6==A", "MZXW6YTB========",
      " MZXW6===", "MZXW6=== ",
    ] {
    assert_true(@digest.base32_decode(bad_b32) is Err(_))
  }
  for
    bad_b64 in [
      "A", "AA=A", "====", "AA===", "AAA==", "AB==", "AAB=", "AA==AA==", "Zg=", "Zg===",
      "Zg==Zg==", " Zg==", "Zg== ", "Zg==\n", "Zg==!", "////", "____", "-_-_",
    ] {
    match @digest.base64_decode(bad_b64) {
      Ok(_) =>
        // "////", "____", and "-_-_" are valid 3-byte Base64 payloads.
        assert_true(bad_b64 == "////" || bad_b64 == "____" || bad_b64 == "-_-_")
      Err(_) => ()
    }
  }
  for bad_hex in ["0", "abc", "zz", "0g", " 00", "00 ", "00\n", "0x00"] {
    assert_true(@digest.hex_decode(bad_hex) is Err(_))
  }
  assert_eq(@digest.hex_decode(""), Ok(b""))
  assert_eq(@digest.hex_decode("00ffABcd"), Ok(b"\x00\xff\xab\xcd"))
  assert_eq(@digest.base32_decode(""), Ok(b""))
  assert_eq(@digest.base64_decode(""), Ok(b""))
}

///|
test "digest property: random byte round-trips and random digest strings preserve parse/verify consistency" {
  let mut state = 0x2718281828459045UL
  for len in 0..<=96 {
    state = digest_prop_next(state)
    let data = digest_prop_bytes(len, state)
    let b32 = @digest.base32_encode(data)
    assert_eq(@digest.base32_decode(b32), Ok(data))
    assert_eq(@digest.base32_decode(b32.to_lower()), Ok(data))
    assert_eq(@digest.base32_decode(digest_prop_strip_padding(b32)), Ok(data))
    let b64 = digest_prop_base64_encode(data)
    assert_eq(@digest.base64_decode(b64), Ok(data))
    assert_eq(@digest.base64_decode(digest_prop_strip_padding(b64)), Ok(data))
    assert_eq(
      @digest.base64_decode(digest_prop_urlsafe(digest_prop_strip_padding(b64))),
      Ok(data),
    )
    let hex = @digest.hex_encode(data)
    assert_eq(@digest.hex_decode(hex), Ok(data))
    assert_eq(@digest.hex_decode(hex.to_upper()), Ok(data))
  }
  // Every algorithm/encoding combination must parse to the same digest bytes and verify.
  for len in [0, 1, 5, 31, 64, 127, 200] {
    state = digest_prop_next(state)
    let data = digest_prop_bytes(len, state)
    let other = digest_prop_bytes(len + 1, state)
    let md5 = @digest.md5(data)
    let sha1 = @digest.sha1(data)
    let sha256 = @digest.sha256(data)
    let sha384 = @digest.sha384(data)
    let sha512 = @digest.sha512(data)
    let cases : Array[(String, @digest.WarcDigest)] = [
      ("md5:" + @digest.hex_encode(md5), @digest.Md5(md5)),
      ("md5:" + @digest.base32_encode(md5), @digest.Md5(md5)),
      (
        "md5:" + digest_prop_strip_padding(@digest.base32_encode(md5)),
        @digest.Md5(md5),
      ),
      ("md5:" + digest_prop_base64_encode(md5), @digest.Md5(md5)),
      (
        "md5:" + digest_prop_strip_padding(digest_prop_base64_encode(md5)),
        @digest.Md5(md5),
      ),
      ("sha1:" + @digest.hex_encode(sha1), @digest.Sha1(sha1)),
      ("sha-1:" + @digest.base32_encode(sha1), @digest.Sha1(sha1)),
      ("sha1:" + digest_prop_base64_encode(sha1), @digest.Sha1(sha1)),
      (
        "sha1:" + digest_prop_strip_padding(digest_prop_base64_encode(sha1)),
        @digest.Sha1(sha1),
      ),
      ("sha256:" + @digest.hex_encode(sha256), @digest.Sha256(sha256)),
      ("sha-256:" + @digest.base32_encode(sha256), @digest.Sha256(sha256)),
      (
        "sha256:" + digest_prop_strip_padding(@digest.base32_encode(sha256)),
        @digest.Sha256(sha256),
      ),
      ("sha256:" + digest_prop_base64_encode(sha256), @digest.Sha256(sha256)),
      (
        "sha256:" + digest_prop_strip_padding(digest_prop_base64_encode(sha256)),
        @digest.Sha256(sha256),
      ),
      ("sha384:" + @digest.hex_encode(sha384), @digest.Sha384(sha384)),
      ("sha-384:" + @digest.base32_encode(sha384), @digest.Sha384(sha384)),
      (
        "sha384:" + digest_prop_strip_padding(@digest.base32_encode(sha384)),
        @digest.Sha384(sha384),
      ),
      ("sha384:" + digest_prop_base64_encode(sha384), @digest.Sha384(sha384)),
      ("sha512:" + @digest.hex_encode(sha512), @digest.Sha512(sha512)),
      ("sha-512:" + @digest.base32_encode(sha512), @digest.Sha512(sha512)),
      (
        "sha512:" + digest_prop_strip_padding(@digest.base32_encode(sha512)),
        @digest.Sha512(sha512),
      ),
      ("sha512:" + digest_prop_base64_encode(sha512), @digest.Sha512(sha512)),
      (
        "sha512:" + digest_prop_strip_padding(digest_prop_base64_encode(sha512)),
        @digest.Sha512(sha512),
      ),
    ]
    for pair in cases {
      let (header, expected) = pair
      assert_eq(@digest.parse_warc_digest(header), Ok(expected))
      assert_eq(@digest.verify_warc_digest(header, data), Ok(true))
      assert_eq(@digest.verify_warc_digest(header, other), Ok(false))
      assert_eq(@digest.parse_warc_digest("  " + header + "  "), Ok(expected))
      let (algo, val) = header.split_once(":").unwrap()
      assert_eq(
        @digest.parse_warc_digest(
          "  " + algo.to_owned().to_upper() + " : " + val.to_owned() + "  ",
        ),
        Ok(expected),
      )
    }
    assert_eq(
      @digest.parse_warc_digest(@digest.format_warc_digest_md5(data)),
      Ok(@digest.Md5(md5)),
    )
    assert_eq(
      @digest.parse_warc_digest(@digest.format_warc_digest_sha1(data)),
      Ok(@digest.Sha1(sha1)),
    )
    assert_eq(
      @digest.parse_warc_digest(@digest.format_warc_digest_sha256(data)),
      Ok(@digest.Sha256(sha256)),
    )
    assert_eq(
      @digest.parse_warc_digest(@digest.format_warc_digest_sha384(data)),
      Ok(@digest.Sha384(sha384)),
    )
    assert_eq(
      @digest.parse_warc_digest(@digest.format_warc_digest_sha512(data)),
      Ok(@digest.Sha512(sha512)),
    )
  }
  // Random digest-like strings: parse and verify must agree and never panic.
  let charset = "abcdefABCDEF0123456789:+-_= /!zZ"
  for _ in 0..<600 {
    state = digest_prop_next(state)
    let len = digest_prop_pick(state, 140)
    let sb = StringBuilder()
    for _ in 0..<len {
      state = digest_prop_next(state)
      let idx = digest_prop_pick(state, charset.length())
      sb.write_char(charset[idx].to_int().to_char().unwrap())
    }
    let header = sb.to_string()
    let data = digest_prop_bytes(17, state)
    match @digest.parse_warc_digest(header) {
      Ok(@digest.Md5(b)) =>
        assert_eq(
          @digest.verify_warc_digest(header, data),
          Ok(b == @digest.md5(data)),
        )
      Ok(@digest.Sha1(b)) =>
        assert_eq(
          @digest.verify_warc_digest(header, data),
          Ok(b == @digest.sha1(data)),
        )
      Ok(@digest.Sha256(b)) =>
        assert_eq(
          @digest.verify_warc_digest(header, data),
          Ok(b == @digest.sha256(data)),
        )
      Ok(@digest.Sha384(b)) =>
        assert_eq(
          @digest.verify_warc_digest(header, data),
          Ok(b == @digest.sha384(data)),
        )
      Ok(@digest.Sha512(b)) =>
        assert_eq(
          @digest.verify_warc_digest(header, data),
          Ok(b == @digest.sha512(data)),
        )
      Ok(@digest.Other(_, _)) =>
        assert_true(
          @digest.verify_warc_digest(header, data)
          is Err(@digest.InvalidAlgorithm(_)),
        )
      Err(_) => assert_true(@digest.verify_warc_digest(header, data) is Err(_))
    }
  }
}
