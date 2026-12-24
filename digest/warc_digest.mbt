///|
#derive(Eq, Debug)
pub(all) enum WarcDigest {
  Md5(Bytes)
  Sha1(Bytes)
  Sha256(Bytes)
  Sha384(Bytes)
  Sha512(Bytes)
  Other(String, String)
}

///|
pub fn format_warc_digest_md5(data : BytesView) -> String {
  "md5:" + base32_encode(md5(data))
}

///|
pub fn format_warc_digest_sha1(data : BytesView) -> String {
  "sha1:" + base32_encode(sha1(data))
}

///|
pub fn format_warc_digest_sha256(data : BytesView) -> String {
  "sha256:" + base32_encode(sha256(data))
}

///|
pub fn format_warc_digest_sha384(data : BytesView) -> String {
  "sha384:" + base32_encode(sha384(data))
}

///|
pub fn format_warc_digest_sha512(data : BytesView) -> String {
  "sha512:" + base32_encode(sha512(data))
}

///|
fn tok_ok(s : String, extra : String) -> Bool {
  let _ = if s.is_empty() { return false } else { () }
  for ch in s {
    let c = ch.to_int()
    let ok = (c >= 48 && c <= 57) ||
      (c >= 65 && c <= 90) ||
      (c >= 97 && c <= 122) ||
      extra.contains_char(ch)
    let _ = if !ok { return false } else { () }
  }
  true
}

///|
fn dv(
  val : String,
  hex_len : Int32,
  b32_lens : Array[Int32],
  b64_lens : Array[Int32],
  expects : String,
  decoded_msg : String,
  byte_len : Int32,
) -> Result[Bytes, DigestError] {
  let len = val.length()
  let bytes = if len == hex_len && !(hex_len == 32 && val.has_suffix("======")) {
    hex_decode(val)
  } else if b32_lens.contains(len) {
    base32_decode(val)
  } else if b64_lens.contains(len) {
    base64_decode(val)
  } else {
    return Err(InvalidLength("\{expects}, got \{len}"))
  }
  let _ = if bytes is Err(e) { return Err(e) } else { () }
  let bytes = bytes.unwrap()
  if bytes.length() != byte_len {
    return Err(InvalidLength(decoded_msg))
  }
  Ok(bytes)
}

///|
pub fn parse_warc_digest(
  header_value : StringView,
) -> Result[WarcDigest, DigestError] {
  let trimmed = header_value.trim().to_owned()
  match trimmed.split_once(":") {
    None =>
      Err(InvalidFormat("digest header missing ':' separator: \{trimmed}"))
    Some((algo_view, val_view)) => {
      let algo = algo_view.trim().to_owned().to_lower()
      let val = val_view.trim().to_owned()
      if algo.is_empty() || val.is_empty() {
        return Err(
          InvalidFormat("digest algorithm and value must be non-empty"),
        )
      }
      if !tok_ok(algo, "!#$%&'*+-.^_`|~") {
        return Err(InvalidFormat("invalid digest algorithm token: \{algo}"))
      }
      let md5_e = "md5 digest expects 26/32 Base32, 22/24 Base64, or 32 hex chars"
      let md5_m = "decoded md5 digest must be 16 bytes"
      let sha1_e = "sha1 digest expects 32 Base32, 27/28 Base64, or 40 hex chars"
      let sha1_m = "decoded sha1 digest must be 20 bytes"
      let sha256_e = "sha256 digest expects 52/56 Base32, 43/44 Base64, or 64 hex chars"
      let sha256_m = "decoded sha256 digest must be 32 bytes"
      let sha384_e = "sha384 digest expects 77/80 Base32, 64 Base64, or 96 hex chars"
      let sha384_m = "decoded sha384 digest must be 48 bytes"
      let sha512_e = "sha512 digest expects 103/104 Base32, 86/88 Base64, or 128 hex chars"
      let sha512_m = "decoded sha512 digest must be 64 bytes"
      match algo {
        "md5" => {
          let r = dv(val, 32, [26, 32], [22, 24], md5_e, md5_m, 16)
          return r.map(fn(b) { Md5(b) })
        }
        "sha1" | "sha-1" => {
          let r = dv(val, 40, [32], [27, 28], sha1_e, sha1_m, 20)
          return r.map(fn(b) { Sha1(b) })
        }
        "sha256" | "sha-256" => {
          let r = dv(val, 64, [52, 56], [43, 44], sha256_e, sha256_m, 32)
          return r.map(fn(b) { Sha256(b) })
        }
        "sha384" | "sha-384" => {
          let r = dv(val, 96, [77, 80], [64], sha384_e, sha384_m, 48)
          return r.map(fn(b) { Sha384(b) })
        }
        "sha512" | "sha-512" => {
          let r = dv(val, 128, [103, 104], [86, 88], sha512_e, sha512_m, 64)
          return r.map(fn(b) { Sha512(b) })
        }
        _ => {
          if !tok_ok(val, "+-/=_") {
            return Err(
              InvalidFormat("invalid digest value encoding characters"),
            )
          }
          Ok(Other(algo, val))
        }
      }
    }
  }
}

///|
pub fn verify_warc_digest(
  header_value : StringView,
  data : BytesView,
) -> Result[Bool, DigestError] {
  match parse_warc_digest(header_value) {
    Err(e) => Err(e)
    Ok(Md5(expected)) => Ok(md5(data) == expected)
    Ok(Sha1(expected)) => Ok(sha1(data) == expected)
    Ok(Sha256(expected)) => Ok(sha256(data) == expected)
    Ok(Sha384(expected)) => Ok(sha384(data) == expected)
    Ok(Sha512(expected)) => Ok(sha512(data) == expected)
    Ok(Other(algo, _)) =>
      Err(InvalidAlgorithm("unsupported digest algorithm: \{algo}"))
  }
}
