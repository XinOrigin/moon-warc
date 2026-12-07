///|
/// Parsed `WARC-Block-Digest` or `WARC-Payload-Digest` header value.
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
/// Formats a WARC `md5:<base32>` digest string over `data`.
pub fn format_warc_digest_md5(data : BytesView) -> String {
  "md5:" + base32_encode(md5(data))
}

///|
/// Formats a WARC `sha1:<base32>` digest string over `data`.
pub fn format_warc_digest_sha1(data : BytesView) -> String {
  "sha1:" + base32_encode(sha1(data))
}

///|
/// Formats a WARC `sha256:<base32>` digest string over `data`.
pub fn format_warc_digest_sha256(data : BytesView) -> String {
  "sha256:" + base32_encode(sha256(data))
}

///|
/// Formats a WARC `sha384:<base32>` digest string over `data`.
pub fn format_warc_digest_sha384(data : BytesView) -> String {
  "sha384:" + base32_encode(sha384(data))
}

///|
/// Formats a WARC `sha512:<base32>` digest string over `data`.
pub fn format_warc_digest_sha512(data : BytesView) -> String {
  "sha512:" + base32_encode(sha512(data))
}

///|
fn is_digest_algo_token(s : String) -> Bool {
  if s.is_empty() {
    return false
  }
  for i in 0..<s.length() {
    let c = s[i].to_int()
    let ok = (c >= 48 && c <= 57) ||
      (c >= 65 && c <= 90) ||
      (c >= 97 && c <= 122) ||
      c == 33 ||
      c == 35 ||
      c == 36 ||
      c == 37 ||
      c == 38 ||
      c == 39 ||
      c == 42 ||
      c == 43 ||
      c == 45 ||
      c == 46 ||
      c == 94 ||
      c == 95 ||
      c == 96 ||
      c == 124 ||
      c == 126
    if !ok {
      return false
    }
  }
  true
}

///|
fn is_digest_value_token(s : String) -> Bool {
  if s.is_empty() {
    return false
  }
  for i in 0..<s.length() {
    let c = s[i].to_int()
    let ok = (c >= 48 && c <= 57) ||
      (c >= 65 && c <= 90) ||
      (c >= 97 && c <= 122) ||
      c == 43 ||
      c == 45 ||
      c == 47 ||
      c == 61 ||
      c == 95
    if !ok {
      return false
    }
  }
  true
}

///|
/// Parses a WARC digest header value (`<algorithm>:<encoded-value>`).
/// Supports Base32 (RFC 4648), Base64 (RFC 4648 standard/URL-safe), and Hex for
/// `md5`, `sha1`/`sha-1`, `sha256`/`sha-256`, `sha384`/`sha-384`, and `sha512`/`sha-512`.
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
      if !is_digest_algo_token(algo) {
        return Err(InvalidFormat("invalid digest algorithm token: \{algo}"))
      }
      if algo == "md5" {
        let bytes = if val.length() == 32 && val.has_suffix("======") {
          match base32_decode(val) {
            Ok(b) => b
            Err(e) => return Err(e)
          }
        } else if val.length() == 32 {
          match hex_decode(val) {
            Ok(b) => b
            Err(e) => return Err(e)
          }
        } else if val.length() == 26 {
          match base32_decode(val) {
            Ok(b) => b
            Err(e) => return Err(e)
          }
        } else if val.length() == 22 || val.length() == 24 {
          match base64_decode(val) {
            Ok(b) => b
            Err(e) => return Err(e)
          }
        } else {
          return Err(
            InvalidLength(
              "md5 digest expects 26/32 Base32, 22/24 Base64, or 32 hex chars, got \{val.length().to_string()}",
            ),
          )
        }
        if bytes.length() != 16 {
          return Err(InvalidLength("decoded md5 digest must be 16 bytes"))
        }
        Ok(Md5(bytes))
      } else if algo == "sha1" || algo == "sha-1" {
        let bytes = if val.length() == 40 {
          match hex_decode(val) {
            Ok(b) => b
            Err(e) => return Err(e)
          }
        } else if val.length() == 32 {
          match base32_decode(val) {
            Ok(b) => b
            Err(e) => return Err(e)
          }
        } else if val.length() == 27 || val.length() == 28 {
          match base64_decode(val) {
            Ok(b) => b
            Err(e) => return Err(e)
          }
        } else {
          return Err(
            InvalidLength(
              "sha1 digest expects 32 Base32, 27/28 Base64, or 40 hex chars, got \{val.length().to_string()}",
            ),
          )
        }
        if bytes.length() != 20 {
          return Err(InvalidLength("decoded sha1 digest must be 20 bytes"))
        }
        Ok(Sha1(bytes))
      } else if algo == "sha256" || algo == "sha-256" {
        let bytes = if val.length() == 64 {
          match hex_decode(val) {
            Ok(b) => b
            Err(e) => return Err(e)
          }
        } else if val.length() == 52 || val.length() == 56 {
          match base32_decode(val) {
            Ok(b) => b
            Err(e) => return Err(e)
          }
        } else if val.length() == 43 || val.length() == 44 {
          match base64_decode(val) {
            Ok(b) => b
            Err(e) => return Err(e)
          }
        } else {
          return Err(
            InvalidLength(
              "sha256 digest expects 52/56 Base32, 43/44 Base64, or 64 hex chars, got \{val.length().to_string()}",
            ),
          )
        }
        if bytes.length() != 32 {
          return Err(InvalidLength("decoded sha256 digest must be 32 bytes"))
        }
        Ok(Sha256(bytes))
      } else if algo == "sha384" || algo == "sha-384" {
        let bytes = if val.length() == 96 {
          match hex_decode(val) {
            Ok(b) => b
            Err(e) => return Err(e)
          }
        } else if val.length() == 77 || val.length() == 80 {
          match base32_decode(val) {
            Ok(b) => b
            Err(e) => return Err(e)
          }
        } else if val.length() == 64 {
          match base64_decode(val) {
            Ok(b) => b
            Err(e) => return Err(e)
          }
        } else {
          return Err(
            InvalidLength(
              "sha384 digest expects 77/80 Base32, 64 Base64, or 96 hex chars, got \{val.length().to_string()}",
            ),
          )
        }
        if bytes.length() != 48 {
          return Err(InvalidLength("decoded sha384 digest must be 48 bytes"))
        }
        Ok(Sha384(bytes))
      } else if algo == "sha512" || algo == "sha-512" {
        let bytes = if val.length() == 128 {
          match hex_decode(val) {
            Ok(b) => b
            Err(e) => return Err(e)
          }
        } else if val.length() == 103 || val.length() == 104 {
          match base32_decode(val) {
            Ok(b) => b
            Err(e) => return Err(e)
          }
        } else if val.length() == 86 || val.length() == 88 {
          match base64_decode(val) {
            Ok(b) => b
            Err(e) => return Err(e)
          }
        } else {
          return Err(
            InvalidLength(
              "sha512 digest expects 103/104 Base32, 86/88 Base64, or 128 hex chars, got \{val.length().to_string()}",
            ),
          )
        }
        if bytes.length() != 64 {
          return Err(InvalidLength("decoded sha512 digest must be 64 bytes"))
        }
        Ok(Sha512(bytes))
      } else {
        if !is_digest_value_token(val) {
          return Err(InvalidFormat("invalid digest value encoding characters"))
        }
        Ok(Other(algo, val))
      }
    }
  }
}

///|
/// Verifies a WARC digest header value against raw `data`.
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
