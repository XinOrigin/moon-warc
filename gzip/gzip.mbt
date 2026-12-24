///|
#derive(Eq, Debug)
pub(all) struct GzipMember {
  compressed_offset : Int64
  compressed_length : Int64
  uncompressed : Bytes
  crc32 : UInt32
}

///|
#derive(Eq, Debug)
pub(all) enum MemberStep {
  Parsed(GzipMember, Int32)
  NeedMoreInput
  Failed(GzipError)
}

///|
fn ue(m : String) -> GzipError {
  UnexpectedEof(m)
}

///|
fn ih(m : String) -> MemberStep {
  Failed(InvalidHeader(m))
}

///|
fn cm(m : String) -> MemberStep {
  Failed(ChecksumMismatch(m))
}

///|
fn r16(d : BytesView, p : Int32) -> Result[Int32, GzipError] {
  let m = "unexpected EOF reading RFC 1952 u16 header field"
  guard p >= 0 && d.length() - p >= 2 else { return Err(ue(m)) }
  Ok(d[p].to_int() | (d[p + 1].to_int() << 8))
}

///|
fn r32(d : BytesView, p : Int32) -> Result[UInt32, GzipError] {
  guard p >= 0 && d.length() - p >= 4 else {
    return Err(ue("unexpected EOF reading RFC 1952 u32 trailer"))
  }
  Ok(
    d[p].to_uint() |
    (d[p + 1].to_uint() << 8) |
    (d[p + 2].to_uint() << 16) |
    (d[p + 3].to_uint() << 24),
  )
}

///|
fn w32(buf : @buffer.Buffer, v : UInt32) -> Unit {
  for i in 0..<4 {
    buf.write_byte(((v >> (i * 8)) & 0xffU).to_byte())
  }
}

///|
fn sz(d : BytesView, st : Int32, label : String) -> Result[Int32, GzipError] {
  let r = d[st:].find(b"\x00")
  let m = "unterminated gzip header \{label} field"
  guard r is Some(i) else { return Err(ue(m)) }
  Ok(st + i + 1)
}

///|
fn cap_i32(n : Int64) -> Int32 {
  let r = if n > 2147483647L { 2147483647 } else { n.to_int() }
  r
}

///|
pub fn compress(data : BytesView, level~ : Int32 = 6) -> Bytes {
  let deflated = deflate_raw(data, level~)
  let out = @buffer.Buffer(capacity=cap_i32(18L + deflated.length().to_int64()))
  out.write_bytesview(b"\x1f\x8b\x08\x00\x00\x00\x00\x00"[:])
  let xfl = if level >= 6 { 2 } else if level <= 0 { 4 } else { 0 }
  out.write_byte(xfl.to_byte())
  out.write_byte(b'\xff')
  out.write_bytesview(deflated[:])
  w32(out, crc32(data))
  w32(out, data.length().reinterpret_as_uint())
  out.to_bytes()
}

///|
fn cle(mc : Int64) -> MemberStep {
  let msg = "RFC 1952 Gzip member compressed length exceeds max_compressed_bytes (\{mc.to_string()})"
  Failed(LimitExceeded(msg))
}

///|
fn nol(capped : Bool, mc : Int64) -> MemberStep {
  let r = if capped { cle(mc) } else { NeedMoreInput }
  r
}

///|
fn eof_err(pos : Int32) -> GzipError {
  ue("truncated RFC 1952 Gzip member at compressed offset \{pos.to_string()}")
}

///|
fn pm(a : (BytesView, Int32, Int64, Int32, Sc, Int64)) -> MemberStep {
  let (r, st, b, mo, sc, mc) = a
  let ol = r.length()
  guard st >= 0 && ol >= st else { return NeedMoreInput }
  let capped = mc > 0L && (ol - st).to_int64() > mc
  let v = if capped { r[0:(st.to_int64() + mc).to_int()] } else { r }
  let total = v.length()
  let mut pos = st
  let abs = b + st.to_int64()
  guard total - pos >= 10 else { return nol(capped, mc) }
  let m = "invalid gzip magic bytes at offset \{abs.to_string()}"
  guard v[pos] == b'\x1f' && v[pos + 1] == b'\x8b' else { return ih(m) }
  let m = "unsupported gzip compression method \{v[pos + 2].to_int().to_string()}"
  guard v[pos + 2] == b'\x08' else { return ih(m) }
  let flg = v[pos + 3].to_int()
  guard (flg & 0xe0) == 0 else { return ih("reserved gzip header flags set") }
  pos = pos + 10
  if (flg & 0x04) != 0 {
    guard total - pos >= 2 else { return nol(capped, mc) }
    let xlen = r16(v, pos).unwrap()
    let end = pos + 2 + xlen
    guard mc <= 0L || (end - st).to_int64() + 8L <= mc else { return cle(mc) }
    guard total >= end else { return NeedMoreInput }
    pos = end
  }
  for (bit, label) in [(0x08, "FNAME"), (0x10, "FCOMMENT")] {
    if (flg & bit) != 0 {
      let r = sz(v, pos, label)
      guard r is Ok(p) else { return nol(capped, mc) }
      pos = p
    }
  }
  if (flg & 0x02) != 0 {
    guard total - pos >= 2 else { return nol(capped, mc) }
    let exp = r16(v, pos).unwrap()
    let act = (crc32(v[st:pos]) & 0xffffU).reinterpret_as_int()
    guard exp == act else { return cm("gzip header FHCRC16 mismatch") }
    pos = pos + 2
  }
  let _ = if mc > 0L && (pos - st).to_int64() + 8L > mc { return cle(mc) }
  let (u, de) = match isc(v, pos, mo, sc) {
    Ok(pair) => pair
    Err(UnexpectedEof(_)) => return nol(capped, mc)
    Err(e) => return Failed(e)
  }
  if mc > 0L && de.to_int64() + 8L - st.to_int64() > mc {
    return cle(mc)
  }
  guard total - de >= 8 else { return NeedMoreInput }
  let (ec, ei) = (r32(v, de).unwrap(), r32(v, de + 4).unwrap())
  let ac = crc32(u)
  let m = "gzip member CRC-32 mismatch at offset \{abs.to_string()}"
  guard ac == ec else { return cm(m) }
  let m = "gzip member ISIZE mismatch at offset \{abs.to_string()}"
  guard u.length().reinterpret_as_uint() == ei else {
    return Failed(SizeMismatch(m))
  }
  let me = de + 8
  Parsed(
    {
      compressed_offset: abs,
      compressed_length: (me - st).to_int64(),
      uncompressed: u,
      crc32: ac,
    },
    me,
  )
}

///|
pub fn try_decompress_member(
  raw : BytesView,
  base_offset~ : Int64 = 0L,
  max_member_output_bytes~ : Int32 = 67108864,
) -> MemberStep {
  let sc = Sc::new()
  pm((raw, 0, base_offset, max_member_output_bytes, sc, 0L))
}

///|
pub fn scan_members_while(
  raw : BytesView,
  max_member_output_bytes~ : Int32 = 67108864,
  max_compressed_bytes~ : Int64 = 0L,
  on_member : (GzipMember) -> Bool,
) -> Result[Int64, GzipError] {
  let sc = Sc::new()
  let total = raw.length()
  let mut pos = 0
  let mut count = 0L
  while pos < total {
    let a = (raw, pos, 0L, max_member_output_bytes, sc, max_compressed_bytes)
    let step = pm(a)
    if step is Parsed(m, next) {
      count = count + 1L
      pos = next
      guard on_member(m) else { break }
    } else if step is NeedMoreInput {
      return Err(eof_err(pos))
    } else if step is Failed(e) {
      return Err(e)
    }
  }
  Ok(count)
}

///|
pub fn scan_members(
  raw : BytesView,
  max_member_output_bytes~ : Int32 = 67108864,
  on_member : (GzipMember) -> Unit,
) -> Result[Int64, GzipError] {
  scan_members_while(raw, max_member_output_bytes~, fn(m) {
    on_member(m)
    true
  })
}

///|
pub fn decompress_members(
  raw : BytesView,
  max_member_output_bytes~ : Int32 = 67108864,
) -> Result[Array[GzipMember], GzipError] {
  let members : Array[GzipMember] = []
  let r = scan_members(raw, max_member_output_bytes~, fn(m) { members.push(m) })
  r.map(fn(_) { members })
}

///|
pub fn decompress(
  raw : BytesView,
  max_output_bytes~ : Int32 = 67108864,
) -> Result[Bytes, GzipError] {
  guard raw.length() > 0 else { return Ok(b"") }
  let sc = Sc::new()
  let out = @buffer.Buffer()
  let mut pos = 0
  let mut total = 0L
  let msg = "total decompressed gzip output exceeds max_output_bytes"
  let mo = max_output_bytes
  while pos < raw.length() {
    let lim = if mo < 0 { 2147483647L } else { mo.to_int64() }
    let rem = lim - total
    guard rem >= 0L else { return Err(LimitExceeded(msg)) }
    let step = pm((raw, pos, 0L, rem.to_int(), sc, 0L))
    if step is Parsed(m, next) {
      pos = next
      total = total + m.uncompressed.length().to_int64()
      out.write_bytesview(m.uncompressed[:])
    } else if step is NeedMoreInput {
      return Err(eof_err(pos))
    } else if step is Failed(e) {
      return Err(e)
    }
  }
  Ok(out.to_bytes())
}
