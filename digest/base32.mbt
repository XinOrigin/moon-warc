///|
#derive(Eq, Debug)
pub(all) enum DigestError {
  InvalidAlgorithm(String)
  InvalidEncoding(String)
  InvalidFormat(String)
  InvalidLength(String)
}

///|
let base32_alphabet : String = "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567"

///|
let hex_alphabet : String = "0123456789abcdef"

///|
fn b32_char(idx : Int32) -> Char {
  base32_alphabet.get_char(idx).unwrap()
}

///|
fn hex_char(idx : Int32) -> Char {
  hex_alphabet.get_char(idx).unwrap()
}

///|
fn b32_val(code : Int32) -> Int32? {
  if code >= 65 && code <= 90 {
    Some(code - 65)
  } else if code >= 97 && code <= 122 {
    Some(code - 97)
  } else if code >= 50 && code <= 55 {
    Some(code - 50 + 26)
  } else {
    None
  }
}

///|
fn hex_val(code : Int32) -> Int32? {
  if code >= 48 && code <= 57 {
    Some(code - 48)
  } else if code >= 97 && code <= 102 {
    Some(code - 97 + 10)
  } else if code >= 65 && code <= 70 {
    Some(code - 65 + 10)
  } else {
    None
  }
}

///|
fn byte_at(data : BytesView, i : Int32) -> Int32 {
  if i < data.length() {
    data[i].to_int()
  } else {
    0
  }
}

///|
pub fn base32_encode(data : BytesView) -> String {
  let len = data.length()
  let _ = if len == 0 { return "" } else { () }
  let sb = StringBuilder()
  let mut i = 0
  while i < len {
    let b0 = byte_at(data, i)
    let has1 = i + 1 < len
    let has2 = i + 2 < len
    let has3 = i + 3 < len
    let has4 = i + 4 < len
    let b1 = byte_at(data, i + 1)
    let b2 = byte_at(data, i + 2)
    let b3 = byte_at(data, i + 3)
    let b4 = byte_at(data, i + 4)
    let c0 = (b0 >> 3) & 0x1f
    let c1 = ((b0 & 0x07) << 2) | ((b1 >> 6) & 0x03)
    let c2 = (b1 >> 1) & 0x1f
    let c3 = ((b1 & 0x01) << 4) | ((b2 >> 4) & 0x0f)
    let c4 = ((b2 & 0x0f) << 1) | ((b3 >> 7) & 0x01)
    let c5 = (b3 >> 2) & 0x1f
    let c6 = ((b3 & 0x03) << 3) | ((b4 >> 5) & 0x07)
    let c7 = b4 & 0x1f
    sb.write_char(b32_char(c0))
    sb.write_char(b32_char(c1))
    sb.write_char(if has1 { b32_char(c2) } else { '=' })
    sb.write_char(if has1 { b32_char(c3) } else { '=' })
    sb.write_char(if has2 { b32_char(c4) } else { '=' })
    sb.write_char(if has3 { b32_char(c5) } else { '=' })
    sb.write_char(if has3 { b32_char(c6) } else { '=' })
    sb.write_char(if has4 { b32_char(c7) } else { '=' })
    i = i + 5
  }
  sb.to_string()
}

///|
fn decode_bits(
  encoded : StringView,
  bits : Int32,
  decode_val : (Int32) -> Int32?,
  name : String,
  pad_multiple : Int32,
  max_pad : Int32,
) -> Result[Bytes, DigestError] {
  let raw = encoded.to_owned()
  let mut end = raw.length()
  let mut pad_count = 0
  while end > 0 && raw[end - 1].to_int() == 61 {
    end = end - 1
    pad_count = pad_count + 1
  }
  if pad_count > 0 && raw.length() % pad_multiple != 0 {
    return Err(
      InvalidEncoding(
        "padded \{name} length must be a multiple of \{pad_multiple}",
      ),
    )
  }
  if pad_count > max_pad {
    return Err(InvalidEncoding("too many \{name} padding characters"))
  }
  if end == 0 {
    if pad_count > 0 {
      return Err(
        InvalidEncoding("\{name} input cannot consist only of padding"),
      )
    }
    return Ok(b"")
  }
  let rem = end % pad_multiple
  if (bits == 5 && (rem == 1 || rem == 3 || rem == 6)) ||
    (bits == 6 && rem == 1) {
    return Err(InvalidEncoding("invalid \{name} non-padding character count"))
  }
  let out = @buffer.Buffer(capacity=end * bits / 8 + 1)
  let mut buf_bits = 0
  let mut bits_left = 0
  for i in 0..<end {
    match decode_val(raw[i].to_int()) {
      Some(v) => {
        buf_bits = (buf_bits << bits) | v
        bits_left = bits_left + bits
        if bits_left >= 8 {
          bits_left = bits_left - 8
          out.write_byte(((buf_bits >> bits_left) & 0xff).to_byte())
        }
      }
      None =>
        return Err(InvalidEncoding("invalid \{name} character at index \{i}"))
    }
  }
  if bits_left > 0 {
    let mask = (1 << bits_left) - 1
    if (buf_bits & mask) != 0 {
      return Err(InvalidEncoding("non-zero \{name} trailing padding bits"))
    }
  }
  Ok(out.to_bytes())
}

///|
pub fn base32_decode(encoded : StringView) -> Result[Bytes, DigestError] {
  decode_bits(encoded, 5, b32_val, "Base32", 8, 6)
}

///|
fn b64_val(code : Int32) -> Int32? {
  if code >= 65 && code <= 90 {
    Some(code - 65)
  } else if code >= 97 && code <= 122 {
    Some(code - 97 + 26)
  } else if code >= 48 && code <= 57 {
    Some(code - 48 + 52)
  } else if code == 43 || code == 45 {
    Some(62)
  } else if code == 47 || code == 95 {
    Some(63)
  } else {
    None
  }
}

///|
pub fn base64_decode(encoded : StringView) -> Result[Bytes, DigestError] {
  decode_bits(encoded, 6, b64_val, "Base64", 4, 2)
}

///|
pub fn hex_encode(data : BytesView) -> String {
  let sb = StringBuilder()
  for i in 0..<data.length() {
    let v = data[i].to_int()
    sb.write_char(hex_char((v >> 4) & 0x0f))
    sb.write_char(hex_char(v & 0x0f))
  }
  sb.to_string()
}

///|
pub fn hex_decode(encoded : StringView) -> Result[Bytes, DigestError] {
  let s = encoded.to_owned()
  let len = s.length()
  if len % 2 != 0 {
    return Err(InvalidEncoding("hex string must have even length"))
  }
  let out = @buffer.Buffer(capacity=len / 2)
  let mut i = 0
  while i < len {
    match (hex_val(s[i].to_int()), hex_val(s[i + 1].to_int())) {
      (Some(h), Some(l)) => out.write_byte(((h << 4) | l).to_byte())
      _ => return Err(InvalidEncoding("invalid hex character near index \{i}"))
    }
    i = i + 2
  }
  Ok(out.to_bytes())
}
