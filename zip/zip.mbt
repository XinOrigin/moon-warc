///|
#derive(Eq, Debug)
pub(all) enum ZipError {
  InvalidArchive(String)
  UnsupportedMethod(Int32)
  ChecksumMismatch(String)
  TruncatedEntry(String)
  InvalidPath(String)
  DecompressError(@gzip.GzipError)
}

///|
let errs : Array[String] = [
  "ZIP64 64-bit field exceeds Int64 range", "ZIP entry data exceeds Central Directory boundary",
  "missing ZIP End of Central Directory (EOCD)", "EOCD has ZIP64 sentinel without valid ZIP64 Locator",
  "EOCD non-sentinel fields disagree with ZIP64 EOCD", "ZIP Central Directory out of bounds",
  "ZIP archive has empty Central Directory", "ZIP entry data offset disagrees with parsed LFH",
  "ZIP entry data offset precedes LFH filename/extra field", "ZIP entry filename is not valid UTF-8",
  "ZIP entry has negative size or extra field length", "ZIP entry name exceeds 65535 bytes",
  "ZIP entry name must not be empty", "ZIP64 EOCD offset out of bounds", "encrypted ZIP entry is not supported",
  "encrypted ZIP local header is not supported", "invalid Central Directory signature",
  "invalid ZIP64 EOCD record size", "invalid ZIP64 EOCD signature", "invalid remote Central Directory plan",
  "missing ZIP64 compressed size", "missing ZIP64 disk start", "missing ZIP64 local header offset",
  "missing ZIP64 uncompressed size", "multi-disk ZIP archives are not supported",
  "multi-disk ZIP entry is not supported", "multi-disk ZIP64 Central Directory unsupported",
  "multi-disk ZIP64 archives are not supported", "multi-disk ZIP64 entry is not supported",
  "remote Central Directory plan out of bounds", "remote Central Directory plan range mismatch",
  "remote ZIP tail window overflows Int64", "remote ZIP tail_start must be non-negative",
  "truncated Central Directory File Header", "truncated Central Directory variable fields",
  "truncated ZIP extra field",
]

///|
fn[T] ia_r(msg : String) -> Result[T, ZipError] {
  Err(InvalidArchive(msg))
}

///|
fn[T] ip_r(msg : String) -> Result[T, ZipError] {
  Err(InvalidPath(msg))
}

///|
fn[T] te_r(msg : String) -> Result[T, ZipError] {
  Err(TruncatedEntry(msg))
}

///|
fn[T] cm_r(msg : String) -> Result[T, ZipError] {
  Err(ChecksumMismatch(msg))
}

///|
fn[T] um_r(m : Int32) -> Result[T, ZipError] {
  Err(UnsupportedMethod(m))
}

///|
fn[T] de_r(e : @gzip.GzipError) -> Result[T, ZipError] {
  Err(DecompressError(e))
}

///|
#derive(Eq, Debug)
pub(all) struct ZipInputEntry {
  name : String
  data : Bytes
  mod_time : UInt32
  mod_date : UInt32
}

///|
pub let default_dos_date : UInt32 = 0x0021U

///|
fn clamp_i32(v : Int32, lo : Int32, hi : Int32) -> Int32 {
  if v < lo {
    lo
  } else if v > hi {
    hi
  } else {
    v
  }
}

///|
pub fn dos_date_time(
  year : Int32,
  month : Int32,
  day : Int32,
  hour : Int32,
  minute : Int32,
  second : Int32,
) -> (UInt32, UInt32) {
  guard !(year < 1980) else { return (0U, default_dos_date) }
  let y = if year > 2107 { 2107 - 1980 } else { year - 1980 }
  let m = clamp_i32(month, 1, 12)
  let d = clamp_i32(day, 1, 31)
  let h = clamp_i32(hour, 0, 23)
  let min = clamp_i32(minute, 0, 59)
  let sec = clamp_i32(second, 0, 59)
  let mod_date = (y.reinterpret_as_uint() << 9) |
    (m.reinterpret_as_uint() << 5) |
    d.reinterpret_as_uint()
  let mod_time = (h.reinterpret_as_uint() << 11) |
    (min.reinterpret_as_uint() << 5) |
    (sec / 2).reinterpret_as_uint()
  (mod_time, mod_date)
}

///|
fn safe_dos_date(d : UInt32) -> UInt32 {
  let d16 = d & 0xffffU
  if d16 == 0U {
    default_dos_date
  } else {
    d16
  }
}

///|
pub fn ZipInputEntry::new(
  name : String,
  data : Bytes,
  mod_time~ : UInt32 = 0U,
  mod_date~ : UInt32 = default_dos_date,
) -> ZipInputEntry {
  {
    name,
    data,
    mod_time: mod_time & 0xffffU,
    mod_date: safe_dos_date(mod_date),
  }
}

///|
#derive(Eq, Debug)
pub(all) struct ZipEntryMeta {
  name : String
  compression_method : Int32
  gp_flags : Int32
  crc32 : UInt32
  compressed_size : Int64
  uncompressed_size : Int64
  local_header_offset : Int64
  data_offset : Int64
  extra_field_length : Int32
  mod_time : UInt32
  mod_date : UInt32
}

///|
struct ZipArchive {
  raw : BytesView
  entries : Array[ZipEntryMeta]
}

///|
fn w16s(buf : @buffer.Buffer, vs : Array[Int32]) -> Unit {
  vs.each(fn(v) { buf.write_uint16_le(v.to_uint16()) })
}

///|
fn w32s(buf : @buffer.Buffer, vs : Array[UInt32]) -> Unit {
  vs.each(fn(v) { buf.write_uint_le(v) })
}

///|
fn w64s(buf : @buffer.Buffer, vs : Array[Int64]) -> Unit {
  vs.each(fn(v) { buf.write_int64_le(v) })
}

///|
fn u16_at(raw : BytesView, off : Int32) -> Int32 {
  raw[off].to_int() | (raw[off + 1].to_int() << 8)
}

///|
fn u32_at(raw : BytesView, off : Int32) -> UInt32 {
  raw[off].to_uint() |
  (raw[off + 1].to_uint() << 8) |
  (raw[off + 2].to_uint() << 16) |
  (raw[off + 3].to_uint() << 24)
}

///|
fn u64_at(raw : BytesView, off : Int32) -> Int64 {
  let mut acc = 0UL
  for i in 0..<8 {
    acc = acc | (raw[off + i].to_uint().to_uint64() << (i * 8))
  }
  acc.reinterpret_as_int64()
}

///|
fn u32_or_ffff(v : Int64) -> UInt32 {
  if v >= 0xffffffffL {
    0xffffffffU
  } else {
    v.to_int().reinterpret_as_uint()
  }
}

///|
fn validate_entry_path(
  n : String,
  allow_dir~ : Bool = false,
) -> Result[Unit, ZipError] {
  guard !n.is_empty() else { return ip_r(errs[12]) }
  guard !n.has_prefix("/") else {
    return ip_r("ZIP entry path must be a relative file path: \{n}")
  }
  if n.length() >= 2 && n[1].to_int() == 58 {
    let c0 = n[0].to_int()
    guard !((c0 >= 65 && c0 <= 90) || (c0 >= 97 && c0 <= 122)) else {
      return ip_r("ZIP entry path must not contain a drive-letter prefix: \{n}")
    }
  }
  let cn = if n.has_suffix("/") {
    guard !(!allow_dir || n.length() == 1) else {
      return ip_r("ZIP entry path must be a relative file path: \{n}")
    }
    n[0:n.length() - 1].to_owned()
  } else {
    n
  }
  for ch in cn {
    let c = ch.to_int()
    guard !(c < 32 || c == 92 || (c >= 127 && c <= 159)) else {
      return ip_r("ZIP entry path contains control char or backslash: \{n}")
    }
  }
  for sg in cn.split("/") {
    let s = sg.to_owned()
    guard !(s.is_empty() || s == "." || s == "..") else {
      return ip_r("ZIP entry path contains invalid segment: \{n}")
    }
  }
  Ok(())
}

///|
priv struct CdRecord {
  nb : Bytes
  crc : UInt32
  sz : Int32
  lo : Int64
  mt : UInt32
  md : UInt32
}

///|
pub fn encode_store_zip(es : Array[ZipInputEntry]) -> Result[Bytes, ZipError] {
  let seen : Map[String, Bool] = Map([])
  let en : Array[Bytes] = []
  let mut ed = 0L
  let mut ec = 0L
  for e in es {
    match validate_entry_path(e.name) {
      Ok(_) => ()
      Err(e) => return Err(e)
    }
    guard !seen.contains(e.name) else {
      return ip_r("duplicate ZIP entry name: \{e.name}")
    }
    seen[e.name] = true
    let nb = @utf8.encode(e.name)
    guard !(nb.length() > 65535) else { return ip_r(errs[11]) }
    let nz = ed >= 0xffffffffL
    ed = ed + 30L + nb.length().to_int64() + e.data.length().to_int64()
    ec = ec + 46L + nb.length().to_int64() + (if nz { 12L } else { 0L })
    en.push(nb)
  }
  let ti = es.length().to_int64()
  let ne = ti >= 0xffffL || ec >= 0xffffffffL || ed >= 0xffffffffL
  let et = ed + ec + (if ne { 76L } else { 0L }) + 22L
  guard !(et > 2147483647L) else {
    return ia_r(
      "encoded ZIP archive (\{et.to_string()} bytes) exceeds 2 GiB in-memory Buffer limit",
    )
  }
  let cr : Array[CdRecord] = []
  let o = @buffer.Buffer(capacity=et.to_int())
  let mut cur = 0L
  for i in 0..<es.length() {
    let e = es[i]
    let nb = en[i]
    let sz = e.data.length()
    let crc = @gzip.crc32(e.data)
    let sd = safe_dos_date(e.mod_date)
    let mt = e.mod_time & 0xffffU
    let lo = cur
    w32s(o, [0x04034b50U])
    w16s(o, [20, 0x0800, 0])
    w16s(o, [mt.reinterpret_as_int(), sd.reinterpret_as_int()])
    w32s(o, [crc, sz.reinterpret_as_uint(), sz.reinterpret_as_uint()])
    w16s(o, [nb.length(), 0])
    o.write_bytesview(nb[:])
    o.write_bytesview(e.data[:])
    cur = cur + 30L + nb.length().to_int64() + sz.to_int64()
    cr.push({ nb, crc, sz, lo, mt, md: sd, })
  }
  let co = cur
  let mut cs = 0L
  for r in cr {
    let nzo = r.lo >= 0xffffffffL
    let el = if nzo { 12 } else { 0 }
    let vn = if nzo { 45 } else { 20 }
    let lu = if nzo { 0xffffffffU } else { r.lo.to_int().reinterpret_as_uint() }
    w32s(o, [0x02014b50U])
    w16s(o, [0x0314, vn, 0x0800, 0])
    w16s(o, [r.mt.reinterpret_as_int()])
    w16s(o, [r.md.reinterpret_as_int()])
    w32s(o, [r.crc, r.sz.reinterpret_as_uint(), r.sz.reinterpret_as_uint()])
    w16s(o, [r.nb.length(), el, 0, 0, 0])
    w32s(o, [0x81a40000U, lu])
    o.write_bytesview(r.nb[:])
    if nzo {
      w16s(o, [0x0001, 8])
      w64s(o, [r.lo])
    }
    cs = cs + 46L + r.nb.length().to_int64() + el.to_int64()
  }
  let te = cr.length().to_int64()
  let nz2 = te >= 0xffffL || cs >= 0xffffffffL || co >= 0xffffffffL
  if nz2 {
    let zo = co + cs
    w32s(o, [0x06064b50U])
    w64s(o, [44L])
    w16s(o, [0x032d, 45])
    w32s(o, [0U, 0U])
    w64s(o, [te, te, cs, co])
    w32s(o, [0x07064b50U, 0U])
    w64s(o, [zo])
    w32s(o, [1U])
  }
  let ee = if te >= 0xffffL { 0xffff } else { te.to_int() }
  let ecs = u32_or_ffff(cs)
  let eco = u32_or_ffff(co)
  w32s(o, [0x06054b50U])
  w16s(o, [0, 0, ee, ee])
  w32s(o, [ecs, eco])
  w16s(o, [0])
  Ok(o.to_bytes())
}

///|
fn eocd_candidate_plausible(r : BytesView, p : Int32, bo : Int64) -> Bool {
  let ap = bo + p.to_int64()
  let dn = u16_at(r, p + 4)
  let cdd = u16_at(r, p + 6)
  let de = u16_at(r, p + 8)
  let ec = u16_at(r, p + 10)
  let cs = u32_at(r, p + 12).to_uint64().reinterpret_as_int64()
  let co = u32_at(r, p + 16).to_uint64().reinterpret_as_int64()
  let hs = dn == 0xffff ||
    cdd == 0xffff ||
    de == 0xffff ||
    ec == 0xffff ||
    cs == 0xffffffffL ||
    co == 0xffffffffL
  if hs {
    guard !(p < 20) else { return false }
    let lp = p - 20
    guard !(u32_at(r, lp) != 0x07064b50U) else { return false }
    let zo = u64_at(r, lp + 8)
    guard !(zo < 0L || zo > ap - 76L) else { return false }
    if zo >= bo {
      let rl = (zo - bo).to_int()
      guard !(u32_at(r, rl) != 0x06064b50U) else { return false }
    }
    return true
  }
  guard !(co < 0L || cs < 0L || co + cs > ap) else { return false }
  guard !(ec == 0) else { return cs == 0L && co == ap }
  guard !(cs < 46L) else { return false }
  if co >= bo {
    let rl = (co - bo).to_int()
    guard !(u32_at(r, rl) != 0x02014b50U) else { return false }
  }
  true
}

///|
fn find_eocd(r : BytesView, base_offset~ : Int64 = 0L) -> Int32? {
  let l = r.length()
  guard !(l < 22) else { return None }
  let mb = 65557
  let mp = if l > mb { l - mb } else { 0 }
  let mut p = l - 22
  while p >= mp {
    if u32_at(r, p) == 0x06054b50U {
      let cl = u16_at(r, p + 20)
      if p + 22 + cl == l && eocd_candidate_plausible(r, p, base_offset) {
        return Some(p)
      }
    }
    if p == 0 {
      break
    }
    p = p - 1
  }
  None
}

///|
priv struct EocdInfo {
  ec : Int64
  cs : Int64
  co : Int64
  cub : Int64
}

///|
fn parse_eocd_at(
  r : BytesView,
  bo : Int64,
  er : Int32,
) -> Result[EocdInfo, ZipError] {
  let ea = bo + er.to_int64()
  let dn = u16_at(r, er + 4)
  let cdd = u16_at(r, er + 6)
  let de = u16_at(r, er + 8).to_int64()
  let eec = u16_at(r, er + 10).to_int64()
  let ecs = u32_at(r, er + 12).to_uint64().reinterpret_as_int64()
  let eco = u32_at(r, er + 16).to_uint64().reinterpret_as_int64()
  let mut ec = eec
  let mut cs = ecs
  let mut co = eco
  let hs = dn == 0xffff ||
    cdd == 0xffff ||
    de == 0xffffL ||
    ec == 0xffffL ||
    cs == 0xffffffffL ||
    co == 0xffffffffL
  if !hs {
    guard !(dn != 0 || cdd != 0 || de != ec) else { return ia_r(errs[24]) }
  }
  let mut cub = ea
  let mut uz = false
  let lr = er - 20
  let la = ea - 20L
  let col = !hs && co + cs > la
  if er >= 20 && (hs || !col) {
    if u32_at(r, lr) == 0x07064b50U {
      let zds = u32_at(r, lr + 4)
      let zo = u64_at(r, lr + 8)
      guard !(zo < 0L) else { return ia_r(errs[0]) }
      let ztd = u32_at(r, lr + 16)
      guard !(zds != 0U || ztd > 1U) else { return ia_r(errs[27]) }
      guard !(zo > la - 56L) else { return ia_r(errs[13]) }
      guard !(zo < bo) else {
        return ia_r(
          "ZIP64 EOCD record lies before fetched tail window; retry with larger tail_bytes",
        )
      }
      let zr = (zo - bo).to_int()
      guard !(u32_at(r, zr) != 0x06064b50U) else { return ia_r(errs[18]) }
      let zrs = u64_at(r, zr + 4)
      guard !(zrs < 0L) else { return ia_r(errs[0]) }
      guard !(zrs < 44L || zrs != la - zo - 12L) else { return ia_r(errs[17]) }
      let zd = u32_at(r, zr + 16)
      let zcd = u32_at(r, zr + 20)
      let zde = u64_at(r, zr + 24)
      guard !(zde < 0L) else { return ia_r(errs[0]) }
      let zec = u64_at(r, zr + 32)
      guard !(zec < 0L) else { return ia_r(errs[0]) }
      if zd != 0U || zcd != 0U || zde != zec {
        return ia_r(errs[26])
      }
      let zcs = u64_at(r, zr + 40)
      guard !(zcs < 0L) else { return ia_r(errs[0]) }
      let zco = u64_at(r, zr + 48)
      guard !(zco < 0L) else { return ia_r(errs[0]) }
      if (dn != 0xffff && dn != 0) ||
        (cdd != 0xffff && cdd != 0) ||
        (de != 0xffffL && de != zde) ||
        (eec != 0xffffL && eec != zec) ||
        (ecs != 0xffffffffL && ecs != zcs) ||
        (eco != 0xffffffffL && eco != zco) {
        return ia_r(errs[4])
      }
      ec = zec
      cs = zcs
      co = zco
      cub = zo
      uz = true
    }
  }
  if hs && !uz {
    guard !(er < 20 && ea >= 20L) else {
      return ia_r(
        "ZIP64 EOCD locator lies before fetched tail window; retry with larger tail_bytes",
      )
    }
    return ia_r(errs[3])
  }
  if ec < 0L || co < 0L || cs < 0L || co > cub || cs > cub - co {
    return ia_r(errs[5])
  }
  Ok({ ec, cs, co, cub, })
}

///|
priv struct CdfhParsed {
  name : String
  nl : Int32
  gf : Int32
  m : Int32
  mt : UInt32
  md : UInt32
  crc : UInt32
  cs : Int64
  us : Int64
  off : Int64
  el : Int32
  vt : Int32
}

///|
fn parse_cdfh_at(
  r : BytesView,
  p : Int32,
  ce : Int32,
  rm : Bool,
) -> Result[CdfhParsed, ZipError] {
  guard !(ce - p < 46) else { return te_r(errs[33]) }
  guard !(u32_at(r, p) != 0x02014b50U) else { return ia_r(errs[16]) }
  let gf = u16_at(r, p + 8)
  guard !((gf & 0x2041) != 0) else { return ia_r(errs[14]) }
  let m = u16_at(r, p + 10)
  guard !(rm && m != 0 && m != 8) else { return um_r(m) }
  let mt = u16_at(r, p + 12).reinterpret_as_uint()
  let md = u16_at(r, p + 14).reinterpret_as_uint()
  let crc = u32_at(r, p + 16)
  let cu = u32_at(r, p + 20)
  let uu = u32_at(r, p + 24)
  let nl = u16_at(r, p + 28)
  let el = u16_at(r, p + 30)
  let cl = u16_at(r, p + 32)
  let ds = u16_at(r, p + 34)
  guard !(ds != 0 && ds != 0xffff) else { return ia_r(errs[25]) }
  let lu = u32_at(r, p + 42)
  let vt = nl + el + cl
  guard !(ce - (p + 46) < vt) else { return te_r(errs[34]) }
  let ns = p + 46
  let n = @utf8.decode(r[ns:ns + nl]) catch { _ => return ip_r(errs[9]) }
  let mut cs = cu.to_uint64().reinterpret_as_int64()
  let mut us = uu.to_uint64().reinterpret_as_int64()
  let mut lo = lu.to_uint64().reinterpret_as_int64()
  let xs = ns + nl
  let xe = xs + el
  let nz = uu == 0xffffffffU ||
    cu == 0xffffffffU ||
    lu == 0xffffffffU ||
    ds == 0xffff
  if nz {
    let mut fz = false
    let mut ep = xs
    while xe - ep >= 4 {
      let hi = u16_at(r, ep)
      let fs = u16_at(r, ep + 2)
      ep = ep + 4
      guard !(xe - ep < fs) else { return ia_r(errs[35]) }
      if hi == 0x0001 {
        fz = true
        let mut fp = ep
        let fe = ep + fs
        if uu == 0xffffffffU {
          guard !(fe - fp < 8) else { return ia_r(errs[23]) }
          us = u64_at(r, fp)
          guard !(us < 0L) else { return ia_r(errs[0]) }
          fp = fp + 8
        }
        if cu == 0xffffffffU {
          guard !(fe - fp < 8) else { return ia_r(errs[20]) }
          cs = u64_at(r, fp)
          guard !(cs < 0L) else { return ia_r(errs[0]) }
          fp = fp + 8
        }
        if lu == 0xffffffffU {
          guard !(fe - fp < 8) else { return ia_r(errs[22]) }
          lo = u64_at(r, fp)
          guard !(lo < 0L) else { return ia_r(errs[0]) }
          fp = fp + 8
        }
        if ds == 0xffff {
          guard !(fe - fp < 4) else { return ia_r(errs[21]) }
          guard !(u32_at(r, fp) != 0U) else { return ia_r(errs[28]) }
        }
        break
      }
      ep = ep + fs
    }
    guard fz else {
      return ia_r("CDFH has ZIP64 sentinel without 0x0001 extra field: \{n}")
    }
  }
  let ed = n.has_suffix("/") && m == 0 && cs == 0L && us == 0L
  match validate_entry_path(n, allow_dir=ed) {
    Ok(_) => ()
    Err(e) => return Err(e)
  }
  Ok({ name: n, nl, gf, m, mt, md, crc, cs, us, off: lo, el, vt, })
}

///|
fn check_entry_overlaps(
  spans : Array[(Int64, Int64)],
) -> Result[Unit, ZipError] {
  if spans.length() > 1 {
    spans.sort_by(fn(a, b) { (a.0, a.1).compare((b.0, b.1)) })
    for i in 1..<spans.length() {
      let prev = spans[i - 1]
      let cur = spans[i]
      guard !(prev.1 > cur.0) else {
        return ia_r(
          "overlapping ZIP entries detected in Central Directory (\{prev.0.to_string()}..\{prev.1.to_string()} overlaps \{cur.0.to_string()}..\{cur.1.to_string()})",
        )
      }
    }
  }
  Ok(())
}

///|
pub fn ZipArchive::parse(raw : BytesView) -> Result[ZipArchive, ZipError] {
  let eocd_pos = match find_eocd(raw) {
    Some(p) => p
    None => return ia_r(errs[2])
  }
  let info = match parse_eocd_at(raw, 0L, eocd_pos) {
    Ok(v) => v
    Err(e) => return Err(e)
  }
  let cd_end = (info.co + info.cs).to_int()
  let mut pos = info.co.to_int()
  let entries : Array[ZipEntryMeta] = []
  let entry_spans : Array[(Int64, Int64)] = []
  let seen : Map[String, Bool] = Map([])
  let mut idx = 0L
  while idx < info.ec {
    let p = match parse_cdfh_at(raw, pos, cd_end, false) {
      Ok(v) => v
      Err(e) => return Err(e)
    }
    guard !seen.contains(p.name) else {
      return ip_r("duplicate ZIP entry name: \{p.name}")
    }
    seen[p.name] = true
    guard !(p.m == 0 && p.cs != p.us) else {
      return ia_r(
        "STORE ZIP entry compressed/uncompressed size mismatch: \{p.name}",
      )
    }
    guard !(p.off < 0L || p.off > info.co - 30L) else {
      return te_r("ZIP local header offset out of bounds: \{p.name}")
    }
    let prelim = meta_of(p, -1L, p.el)
    let (header_len, data_offset) = match
      verify_lfh_at(prelim, raw, p.off.to_int()) {
      Ok(v) => v
      Err(e) => return Err(e)
    }
    if p.cs < 0L || data_offset > info.co || p.cs > info.co - data_offset {
      return te_r("ZIP entry data exceeds archive bounds: \{p.name}")
    }
    entry_spans.push((p.off, data_offset + p.cs))
    entries.push({
      ..prelim,
      data_offset,
      extra_field_length: header_len - 30 - p.nl,
    })
    pos = pos + 46 + p.vt
    idx = idx + 1L
  }
  guard !(pos != cd_end) else {
    return ia_r(
      "ZIP Central Directory has trailing unparsed bytes (\{(cd_end - pos).to_string()} bytes)",
    )
  }
  match check_entry_overlaps(entry_spans) {
    Ok(_) => ()
    Err(e) => return Err(e)
  }
  Ok({ raw, entries, })
}

///|
pub fn ZipArchive::entries(self : ZipArchive) -> Array[ZipEntryMeta] {
  self.entries.copy()
}

///|
pub fn ZipArchive::find(self : ZipArchive, name : String) -> ZipEntryMeta? {
  for e in self.entries {
    guard !(e.name == name) else { return Some(e) }
  }
  None
}

///|
fn decode_entry_payload(
  meta : ZipEntryMeta,
  slice : BytesView,
  max_output_bytes : Int32,
) -> Result[(Bytes?, BytesView), ZipError] {
  let comp_len = slice.length()
  let (owned, view) : (Bytes?, BytesView) = if meta.compression_method == 0 {
    if max_output_bytes >= 0 &&
      meta.compressed_size > max_output_bytes.to_int64() {
      return de_r(
        @gzip.LimitExceeded(
          "ZIP STORE entry \{meta.name} (\{meta.compressed_size.to_string()} bytes) exceeds max_output_bytes limit (\{max_output_bytes.to_string()})",
        ),
      )
    }
    (None, slice)
  } else if meta.compression_method == 8 {
    match @gzip.inflate_raw(slice, start=0, max_output_bytes~) {
      Ok((b, consumed)) => {
        guard !(consumed != comp_len) else {
          return ia_r(
            "ZIP DEFLATE entry \{meta.name} has trailing bytes after stream end (\{consumed.to_string()} != \{comp_len.to_string()})",
          )
        }
        (Some(b), b[:])
      }
      Err(e) => return de_r(e)
    }
  } else {
    return um_r(meta.compression_method)
  }
  if view.length().to_int64() != meta.uncompressed_size {
    return te_r(
      "ZIP entry uncompressed size mismatch for \{meta.name}: expected \{meta.uncompressed_size.to_string()}, got \{view.length().to_string()}",
    )
  }
  if @gzip.crc32(view) != meta.crc32 {
    return cm_r("ZIP entry CRC-32 mismatch for \{meta.name}")
  }
  Ok((owned, view))
}

///|
fn ZipArchive::extract_impl(
  self : ZipArchive,
  name : String,
  max_output_bytes : Int32,
) -> Result[(Bytes?, BytesView), ZipError] {
  let meta = match self.find(name) {
    Some(m) => m
    None => return ip_r("ZIP entry not found: \{name}")
  }
  let start = meta.data_offset.to_int()
  let slice = self.raw[start:start + meta.compressed_size.to_int()]
  decode_entry_payload(meta, slice, max_output_bytes)
}

///|
pub fn ZipArchive::extract_view(
  self : ZipArchive,
  name : String,
  max_output_bytes~ : Int32 = 67108864,
) -> Result[BytesView, ZipError] {
  self.extract_impl(name, max_output_bytes).map(fn(r) { r.1 })
}

///|
pub fn ZipArchive::extract(
  self : ZipArchive,
  name : String,
  max_output_bytes~ : Int32 = 67108864,
) -> Result[Bytes, ZipError] {
  match self.extract_impl(name, max_output_bytes) {
    Ok((Some(owned), _)) => Ok(owned)
    Ok((None, view)) => Ok(view.to_owned())
    Err(e) => Err(e)
  }
}

///|
pub fn ZipArchive::read_range_view(
  self : ZipArchive,
  name : String,
  offset : Int64,
  length : Int64,
) -> Result[BytesView, ZipError] {
  let meta = match self.find(name) {
    Some(m) => m
    None => return ip_r("ZIP entry not found: \{name}")
  }
  guard !(meta.compression_method != 0) else {
    return um_r(meta.compression_method)
  }
  if offset < 0L || length < 0L || length > meta.compressed_size - offset {
    return te_r("ZIP range request out of bounds for \{name}")
  }
  let start = (meta.data_offset + offset).to_int()
  Ok(self.raw[start:start + length.to_int()])
}

///|
pub fn ZipArchive::read_range(
  self : ZipArchive,
  name : String,
  offset : Int64,
  length : Int64,
) -> Result[Bytes, ZipError] {
  self.read_range_view(name, offset, length).map(fn(v) { v.to_owned() })
}
