///|
/// Errors returned by the zero-dependency PKWARE ZIP `STORE` / `DEFLATE` container codec.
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
/// Input entry specification for building a deterministic PKWARE ZIP `STORE` archive.
#derive(Eq, Debug)
pub(all) struct ZipInputEntry {
  name : String
  data : Bytes
  mod_time : UInt32
  mod_date : UInt32
}

///|
/// Legal default DOS date (`1980-01-01` = `0x0021`), avoiding invalid `0x0000` zero-dates.
pub let default_dos_date : UInt32 = 0x0021U

///|
/// Converts UTC calendar components into packed MS-DOS `(mod_time, mod_date)` fields,
/// clamping years before `1980` to `1980-01-01` (`0x0021`).
pub fn dos_date_time(
  year : Int32,
  month : Int32,
  day : Int32,
  hour : Int32,
  minute : Int32,
  second : Int32,
) -> (UInt32, UInt32) {
  if year < 1980 {
    return (0U, default_dos_date)
  }
  let y = if year > 2107 { 2107 - 1980 } else { year - 1980 }
  let m = if month < 1 { 1 } else if month > 12 { 12 } else { month }
  let d = if day < 1 { 1 } else if day > 31 { 31 } else { day }
  let h = if hour < 0 { 0 } else if hour > 23 { 23 } else { hour }
  let min = if minute < 0 { 0 } else if minute > 59 { 59 } else { minute }
  let sec = if second < 0 { 0 } else if second > 59 { 59 } else { second }
  let mod_date = (y.reinterpret_as_uint() << 9) |
    (m.reinterpret_as_uint() << 5) |
    d.reinterpret_as_uint()
  let mod_time = (h.reinterpret_as_uint() << 11) |
    (min.reinterpret_as_uint() << 5) |
    (sec / 2).reinterpret_as_uint()
  (mod_time, mod_date)
}

///|
/// Creates a `ZipInputEntry` with UTF-8 relative path `name` and safe default DOS date `1980-01-01`.
pub fn ZipInputEntry::new(
  name : String,
  data : Bytes,
  mod_time~ : UInt32 = 0U,
  mod_date~ : UInt32 = default_dos_date,
) -> ZipInputEntry {
  let d16 = mod_date & 0xffffU
  let safe_date = if d16 == 0U { default_dos_date } else { d16 }
  { name, data, mod_time: mod_time & 0xffffU, mod_date: safe_date, }
}

///|
/// Parsed metadata for a single entry inside a PKWARE ZIP archive, including exact
/// `local_header_offset` and `data_offset` for zero-extra-RTT HTTP Range reads.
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
/// Parsed in-memory PKWARE ZIP archive supporting `STORE` (`method=0`) and `DEFLATE` (`method=8`)
/// extraction as well as direct byte-range slicing over `STORE` entries.
struct ZipArchive {
  raw : BytesView
  entries : Array[ZipEntryMeta]
}

///|
fn write_u16_le(buf : @buffer.Buffer, v : Int32) -> Unit {
  buf.write_byte((v & 0xff).to_byte())
  buf.write_byte(((v >> 8) & 0xff).to_byte())
}

///|
fn write_u32_le(buf : @buffer.Buffer, v : UInt32) -> Unit {
  buf.write_byte((v & 0xffU).to_byte())
  buf.write_byte(((v >> 8) & 0xffU).to_byte())
  buf.write_byte(((v >> 16) & 0xffU).to_byte())
  buf.write_byte(((v >> 24) & 0xffU).to_byte())
}

///|
fn write_u64_le(buf : @buffer.Buffer, v : Int64) -> Unit {
  let u = v.reinterpret_as_uint64()
  for shift in [0, 8, 16, 24, 32, 40, 48, 56] {
    buf.write_byte(((u >> shift) & 0xffUL).to_int().to_byte())
  }
}

///|
fn read_u16_le(raw : BytesView, off : Int32) -> Result[Int32, ZipError] {
  if off < 0 || raw.length() - off < 2 {
    return Err(InvalidArchive("unexpected EOF reading ZIP u16 field"))
  }
  Ok(raw[off].to_int() | (raw[off + 1].to_int() << 8))
}

///|
fn read_u32_le(raw : BytesView, off : Int32) -> Result[UInt32, ZipError] {
  if off < 0 || raw.length() - off < 4 {
    return Err(InvalidArchive("unexpected EOF reading ZIP u32 field"))
  }
  Ok(
    raw[off].to_uint() |
    (raw[off + 1].to_uint() << 8) |
    (raw[off + 2].to_uint() << 16) |
    (raw[off + 3].to_uint() << 24),
  )
}

///|
fn read_u64_le_i64(raw : BytesView, off : Int32) -> Result[Int64, ZipError] {
  if off < 0 || raw.length() - off < 8 {
    return Err(InvalidArchive("unexpected EOF reading ZIP u64 field"))
  }
  let mut acc = 0UL
  for i in 0..<8 {
    acc = acc | (raw[off + i].to_uint().to_uint64() << (i * 8))
  }
  let signed = acc.reinterpret_as_int64()
  if signed < 0L {
    return Err(InvalidArchive("ZIP64 64-bit field exceeds Int64 range"))
  }
  Ok(signed)
}

///|
fn validate_entry_path(
  name : String,
  allow_dir~ : Bool = false,
) -> Result[Unit, ZipError] {
  if name.is_empty() {
    return Err(InvalidPath("ZIP entry name must not be empty"))
  }
  if name.has_prefix("/") {
    return Err(
      InvalidPath("ZIP entry path must be a relative file path: \{name}"),
    )
  }
  if name.length() >= 2 &&
    (
      (name[0].to_int() >= 65 && name[0].to_int() <= 90) ||
      (name[0].to_int() >= 97 && name[0].to_int() <= 122)
    ) &&
    name[1].to_int() == 58 {
    return Err(
      InvalidPath(
        "ZIP entry path must not contain a drive-letter prefix: \{name}",
      ),
    )
  }
  let check_name = if name.has_suffix("/") {
    if !allow_dir || name.length() == 1 {
      return Err(
        InvalidPath("ZIP entry path must be a relative file path: \{name}"),
      )
    }
    name[0:name.length() - 1].to_owned()
  } else {
    name
  }
  for ch in check_name {
    let code = ch.to_int()
    if code < 32 || code == 127 || (code >= 128 && code <= 159) || code == 92 {
      return Err(
        InvalidPath(
          "ZIP entry path contains control char or backslash: \{name}",
        ),
      )
    }
  }
  for seg in check_name.split("/") {
    let s = seg.to_owned()
    if s.is_empty() || s == "." || s == ".." {
      return Err(
        InvalidPath("ZIP entry path contains invalid segment: \{name}"),
      )
    }
  }
  Ok(())
}

///|
priv struct CdRecord {
  name_bytes : Bytes
  crc : UInt32
  size : Int32
  lfh_offset : Int64
  mod_time : UInt32
  mod_date : UInt32
}

///|
/// Encodes `entries` into a deterministic PKWARE APPNOTE ZIP container using
/// `Method=0` (`STORE`), `GPFlag=0x0800` (UTF-8, Bit 3 Data Descriptor strictly `0`),
/// and `extra_field_length=0` for `< 4 GiB` archives so `ReplayWeb.page` / `wabac.js`
/// can compute exact entry data offsets in zero extra HTTP Range RTTs.
pub fn encode_store_zip(
  entries : Array[ZipInputEntry],
) -> Result[Bytes, ZipError] {
  let seen : Map[String, Bool] = Map([])
  let encoded_names : Array[Bytes] = []
  let mut est_data_and_lfh = 0L
  let mut est_cd = 0L
  for entry in entries {
    match validate_entry_path(entry.name) {
      Ok(_) => ()
      Err(e) => return Err(e)
    }
    if seen.contains(entry.name) {
      return Err(InvalidPath("duplicate ZIP entry name: \{entry.name}"))
    }
    seen[entry.name] = true
    let name_bytes = @utf8.encode(entry.name)
    if name_bytes.length() > 65535 {
      return Err(InvalidPath("ZIP entry name exceeds 65535 bytes"))
    }
    let need_z64 = est_data_and_lfh >= 0xffffffffL
    est_data_and_lfh = est_data_and_lfh +
      30L +
      name_bytes.length().to_int64() +
      entry.data.length().to_int64()
    est_cd = est_cd +
      46L +
      name_bytes.length().to_int64() +
      (if need_z64 { 12L } else { 0L })
    encoded_names.push(name_bytes)
  }
  let total_entries_i64 = entries.length().to_int64()
  let need_z64_eocd = total_entries_i64 >= 0xffffL ||
    est_cd >= 0xffffffffL ||
    est_data_and_lfh >= 0xffffffffL
  let est_total = est_data_and_lfh +
    est_cd +
    (if need_z64_eocd { 76L } else { 0L }) +
    22L
  if est_total > 2147483647L {
    return Err(
      InvalidArchive(
        "encoded ZIP archive (\{est_total.to_string()} bytes) exceeds 2 GiB in-memory Buffer limit",
      ),
    )
  }

  let cd_records : Array[CdRecord] = []
  let out = @buffer.Buffer(capacity=est_total.to_int())
  let mut cursor = 0L

  for idx in 0..<entries.length() {
    let entry = entries[idx]
    let name_bytes = encoded_names[idx]
    let size = entry.data.length()
    let crc = @gzip.crc32(entry.data)
    let d16 = entry.mod_date & 0xffffU
    let safe_date = if d16 == 0U { default_dos_date } else { d16 }
    let mod_time_i32 = (entry.mod_time & 0xffffU).reinterpret_as_int()
    let mod_date_i32 = safe_date.reinterpret_as_int()
    let lfh_offset = cursor

    // Local File Header (30 bytes + name_bytes, extra_len = 0)
    write_u32_le(out, 0x04034b50U)
    write_u16_le(out, 20) // version needed: 2.0
    write_u16_le(out, 0x0800) // GPFlag: UTF-8 only, Bit 3 = 0
    write_u16_le(out, 0) // Method = STORE (0)
    write_u16_le(out, mod_time_i32)
    write_u16_le(out, mod_date_i32)
    write_u32_le(out, crc)
    write_u32_le(out, size.reinterpret_as_uint())
    write_u32_le(out, size.reinterpret_as_uint())
    write_u16_le(out, name_bytes.length())
    write_u16_le(out, 0) // extra_field_length = 0 (wabac.js zero-RTT fast path)
    out.write_bytesview(name_bytes[:])
    out.write_bytesview(entry.data[:])

    cursor = cursor + 30L + name_bytes.length().to_int64() + size.to_int64()
    cd_records.push({
      name_bytes,
      crc,
      size,
      lfh_offset,
      mod_time: entry.mod_time & 0xffffU,
      mod_date: safe_date & 0xffffU,
    })
  }

  let cd_offset = cursor
  let mut cd_size = 0L
  for rec in cd_records {
    let need_zip64_off = rec.lfh_offset >= 0xffffffffL
    let extra_len = if need_zip64_off { 12 } else { 0 }
    let ver_needed = if need_zip64_off { 45 } else { 20 }
    let lfh_off_u32 = if need_zip64_off {
      0xffffffffU
    } else {
      rec.lfh_offset.to_int().reinterpret_as_uint()
    }
    write_u32_le(out, 0x02014b50U)
    write_u16_le(out, 0x0314) // Unix + PKWARE 2.0
    write_u16_le(out, ver_needed)
    write_u16_le(out, 0x0800) // UTF-8 flag
    write_u16_le(out, 0) // Method = STORE
    write_u16_le(out, rec.mod_time.reinterpret_as_int())
    write_u16_le(out, rec.mod_date.reinterpret_as_int())
    write_u32_le(out, rec.crc)
    write_u32_le(out, rec.size.reinterpret_as_uint())
    write_u32_le(out, rec.size.reinterpret_as_uint())
    write_u16_le(out, rec.name_bytes.length())
    write_u16_le(out, extra_len)
    write_u16_le(out, 0) // comment length
    write_u16_le(out, 0) // disk number start
    write_u16_le(out, 0) // internal file attributes
    write_u32_le(out, 0x81a40000U) // external file attributes (-rw-r--r--)
    write_u32_le(out, lfh_off_u32)
    out.write_bytesview(rec.name_bytes[:])
    if need_zip64_off {
      write_u16_le(out, 0x0001) // ZIP64 Extended Information Extra Field
      write_u16_le(out, 8)
      write_u64_le(out, rec.lfh_offset)
    }
    cd_size = cd_size +
      46L +
      rec.name_bytes.length().to_int64() +
      extra_len.to_int64()
  }

  let total_entries = cd_records.length().to_int64()
  let need_zip64_eocd = total_entries >= 0xffffL ||
    cd_size >= 0xffffffffL ||
    cd_offset >= 0xffffffffL
  if need_zip64_eocd {
    let zip64_eocd_offset = cd_offset + cd_size
    // ZIP64 End of Central Directory Record (56 bytes)
    write_u32_le(out, 0x06064b50U)
    write_u64_le(out, 44L)
    write_u16_le(out, 0x032d)
    write_u16_le(out, 45)
    write_u32_le(out, 0U)
    write_u32_le(out, 0U)
    write_u64_le(out, total_entries)
    write_u64_le(out, total_entries)
    write_u64_le(out, cd_size)
    write_u64_le(out, cd_offset)
    // ZIP64 End of Central Directory Locator (20 bytes)
    write_u32_le(out, 0x07064b50U)
    write_u32_le(out, 0U)
    write_u64_le(out, zip64_eocd_offset)
    write_u32_le(out, 1U)
  }

  let eocd_entries = if total_entries >= 0xffffL {
    0xffff
  } else {
    total_entries.to_int()
  }
  let eocd_cd_size = if cd_size >= 0xffffffffL {
    0xffffffffU
  } else {
    cd_size.to_int().reinterpret_as_uint()
  }
  let eocd_cd_off = if cd_offset >= 0xffffffffL {
    0xffffffffU
  } else {
    cd_offset.to_int().reinterpret_as_uint()
  }
  // End of Central Directory Record (22 bytes)
  write_u32_le(out, 0x06054b50U)
  write_u16_le(out, 0)
  write_u16_le(out, 0)
  write_u16_le(out, eocd_entries)
  write_u16_le(out, eocd_entries)
  write_u32_le(out, eocd_cd_size)
  write_u32_le(out, eocd_cd_off)
  write_u16_le(out, 0)

  Ok(out.to_bytes())
}

///|
fn eocd_candidate_plausible(
  raw : BytesView,
  pos : Int32,
  base_offset : Int64,
) -> Bool {
  let abs_pos = base_offset + pos.to_int64()
  let disk_num = match read_u16_le(raw, pos + 4) {
    Ok(v) => v
    Err(_) => return false
  }
  let cd_disk = match read_u16_le(raw, pos + 6) {
    Ok(v) => v
    Err(_) => return false
  }
  let disk_entries = match read_u16_le(raw, pos + 8) {
    Ok(v) => v
    Err(_) => return false
  }
  let entry_count = match read_u16_le(raw, pos + 10) {
    Ok(v) => v
    Err(_) => return false
  }
  let cd_size = match read_u32_le(raw, pos + 12) {
    Ok(v) => v.to_uint64().reinterpret_as_int64()
    Err(_) => return false
  }
  let cd_offset = match read_u32_le(raw, pos + 16) {
    Ok(v) => v.to_uint64().reinterpret_as_int64()
    Err(_) => return false
  }
  let has_sentinel = disk_num == 0xffff ||
    cd_disk == 0xffff ||
    disk_entries == 0xffff ||
    entry_count == 0xffff ||
    cd_size == 0xffffffffL ||
    cd_offset == 0xffffffffL
  if has_sentinel {
    if pos < 20 {
      return false
    }
    let loc_pos = pos - 20
    match read_u32_le(raw, loc_pos) {
      Ok(0x07064b50U) => ()
      _ => return false
    }
    let z64_off = match read_u64_le_i64(raw, loc_pos + 8) {
      Ok(v) => v
      Err(_) => return false
    }
    if z64_off < 0L || z64_off > abs_pos - 76L {
      return false
    }
    if z64_off >= base_offset {
      let rel = (z64_off - base_offset).to_int()
      match read_u32_le(raw, rel) {
        Ok(0x06064b50U) => ()
        _ => return false
      }
    }
    return true
  }
  if cd_offset < 0L || cd_size < 0L || cd_offset + cd_size > abs_pos {
    return false
  }
  if entry_count == 0 {
    return cd_size == 0L && cd_offset == abs_pos
  }
  if cd_size < 46L {
    return false
  }
  if cd_offset >= base_offset {
    let rel = (cd_offset - base_offset).to_int()
    match read_u32_le(raw, rel) {
      Ok(0x02014b50U) => ()
      _ => return false
    }
  }
  true
}

///|
fn find_eocd(raw : BytesView, base_offset~ : Int64 = 0L) -> Int32? {
  let len = raw.length()
  if len < 22 {
    return None
  }
  let max_back = 65557
  let min_pos = if len > max_back { len - max_back } else { 0 }
  let mut pos = len - 22
  while pos >= min_pos {
    if raw[pos] == b'\x50' &&
      raw[pos + 1] == b'\x4b' &&
      raw[pos + 2] == b'\x05' &&
      raw[pos + 3] == b'\x06' {
      let comment_len = raw[pos + 20].to_int() | (raw[pos + 21].to_int() << 8)
      if pos + 22 + comment_len == len &&
        eocd_candidate_plausible(raw, pos, base_offset) {
        return Some(pos)
      }
    }
    if pos == 0 {
      break
    }
    pos = pos - 1
  }
  None
}

///|
/// Parses a PKWARE ZIP archive (including ZIP64 EOCD/extra fields) and validates
/// Central Directory + Local File Header offsets and bounds.
pub fn ZipArchive::parse(raw : BytesView) -> Result[ZipArchive, ZipError] {
  let eocd_pos = match find_eocd(raw) {
    Some(p) => p
    None =>
      return Err(InvalidArchive("missing ZIP End of Central Directory (EOCD)"))
  }
  let disk_num = match read_u16_le(raw, eocd_pos + 4) {
    Ok(v) => v
    Err(e) => return Err(e)
  }
  let cd_disk = match read_u16_le(raw, eocd_pos + 6) {
    Ok(v) => v
    Err(e) => return Err(e)
  }
  let disk_entries = match read_u16_le(raw, eocd_pos + 8) {
    Ok(v) => v.to_int64()
    Err(e) => return Err(e)
  }
  let eocd_entry_count = match read_u16_le(raw, eocd_pos + 10) {
    Ok(v) => v.to_int64()
    Err(e) => return Err(e)
  }
  let eocd_cd_size = match read_u32_le(raw, eocd_pos + 12) {
    Ok(v) => v.to_uint64().reinterpret_as_int64()
    Err(e) => return Err(e)
  }
  let eocd_cd_offset = match read_u32_le(raw, eocd_pos + 16) {
    Ok(v) => v.to_uint64().reinterpret_as_int64()
    Err(e) => return Err(e)
  }
  let mut entry_count = eocd_entry_count
  let mut cd_size = eocd_cd_size
  let mut cd_offset = eocd_cd_offset
  let has_eocd_sentinel = disk_num == 0xffff ||
    cd_disk == 0xffff ||
    disk_entries == 0xffffL ||
    entry_count == 0xffffL ||
    cd_size == 0xffffffffL ||
    cd_offset == 0xffffffffL
  if !has_eocd_sentinel {
    if disk_num != 0 || cd_disk != 0 || disk_entries != entry_count {
      return Err(InvalidArchive("multi-disk ZIP archives are not supported"))
    }
  }

  let mut cd_upper_bound = eocd_pos.to_int64()
  let mut used_zip64 = false
  // Optional ZIP64 EOCD Locator immediately before EOCD
  if eocd_pos >= 20 {
    let loc_pos = eocd_pos - 20
    let cd_overlaps_locator = !has_eocd_sentinel &&
      cd_offset + cd_size > loc_pos.to_int64()
    if has_eocd_sentinel || !cd_overlaps_locator {
      match read_u32_le(raw, loc_pos) {
        Ok(0x07064b50U) => {
          let z64_disk_start = match read_u32_le(raw, loc_pos + 4) {
            Ok(v) => v
            Err(e) => return Err(e)
          }
          let z64_off = match read_u64_le_i64(raw, loc_pos + 8) {
            Ok(v) => v
            Err(e) => return Err(e)
          }
          let z64_total_disks = match read_u32_le(raw, loc_pos + 16) {
            Ok(v) => v
            Err(e) => return Err(e)
          }
          if z64_disk_start != 0U || z64_total_disks > 1U {
            return Err(
              InvalidArchive("multi-disk ZIP64 archives are not supported"),
            )
          }
          if z64_off < 0L || z64_off > loc_pos.to_int64() - 56L {
            return Err(InvalidArchive("ZIP64 EOCD offset out of bounds"))
          }
          let z64_i = z64_off.to_int()
          match read_u32_le(raw, z64_i) {
            Ok(0x06064b50U) => ()
            _ => return Err(InvalidArchive("invalid ZIP64 EOCD signature"))
          }
          let z64_rec_size = match read_u64_le_i64(raw, z64_i + 4) {
            Ok(v) => v
            Err(e) => return Err(e)
          }
          if z64_rec_size < 44L ||
            z64_rec_size != loc_pos.to_int64() - z64_off - 12L {
            return Err(InvalidArchive("invalid ZIP64 EOCD record size"))
          }
          let z64_disk = match read_u32_le(raw, z64_i + 16) {
            Ok(v) => v
            Err(e) => return Err(e)
          }
          let z64_cd_disk = match read_u32_le(raw, z64_i + 20) {
            Ok(v) => v
            Err(e) => return Err(e)
          }
          let z64_disk_entries = match read_u64_le_i64(raw, z64_i + 24) {
            Ok(v) => v
            Err(e) => return Err(e)
          }
          let z64_entry_count = match read_u64_le_i64(raw, z64_i + 32) {
            Ok(v) => v
            Err(e) => return Err(e)
          }
          if z64_disk != 0U ||
            z64_cd_disk != 0U ||
            z64_disk_entries != z64_entry_count {
            return Err(
              InvalidArchive("multi-disk ZIP64 Central Directory unsupported"),
            )
          }
          let z64_cd_size = match read_u64_le_i64(raw, z64_i + 40) {
            Ok(v) => v
            Err(e) => return Err(e)
          }
          let z64_cd_offset = match read_u64_le_i64(raw, z64_i + 48) {
            Ok(v) => v
            Err(e) => return Err(e)
          }
          if (disk_num != 0xffff && disk_num != 0) ||
            (cd_disk != 0xffff && cd_disk != 0) ||
            (disk_entries != 0xffffL && disk_entries != z64_disk_entries) ||
            (eocd_entry_count != 0xffffL && eocd_entry_count != z64_entry_count) ||
            (eocd_cd_size != 0xffffffffL && eocd_cd_size != z64_cd_size) ||
            (eocd_cd_offset != 0xffffffffL && eocd_cd_offset != z64_cd_offset) {
            return Err(
              InvalidArchive(
                "EOCD non-sentinel fields disagree with ZIP64 EOCD",
              ),
            )
          }
          entry_count = z64_entry_count
          cd_size = z64_cd_size
          cd_offset = z64_cd_offset
          cd_upper_bound = z64_off
          used_zip64 = true
        }
        _ => ()
      }
    }
  }
  if has_eocd_sentinel && !used_zip64 {
    return Err(
      InvalidArchive("EOCD has ZIP64 sentinel without valid ZIP64 Locator"),
    )
  }

  if cd_offset < 0L || cd_size < 0L || cd_size > cd_upper_bound - cd_offset {
    return Err(InvalidArchive("ZIP Central Directory out of bounds"))
  }
  let cd_end = (cd_offset + cd_size).to_int()
  let mut pos = cd_offset.to_int()
  let entries : Array[ZipEntryMeta] = []
  let entry_spans : Array[(Int64, Int64)] = []
  let seen : Map[String, Bool] = Map([])

  let mut idx = 0L
  while idx < entry_count {
    if cd_end - pos < 46 {
      return Err(TruncatedEntry("truncated Central Directory File Header"))
    }
    match read_u32_le(raw, pos) {
      Ok(0x02014b50U) => ()
      _ => return Err(InvalidArchive("invalid Central Directory signature"))
    }
    let gp_flags = match read_u16_le(raw, pos + 8) {
      Ok(v) => v
      Err(e) => return Err(e)
    }
    if (gp_flags & 0x2041) != 0 {
      return Err(InvalidArchive("encrypted ZIP entry is not supported"))
    }
    let compression_method = match read_u16_le(raw, pos + 10) {
      Ok(v) => v
      Err(e) => return Err(e)
    }
    let mod_time = match read_u16_le(raw, pos + 12) {
      Ok(v) => v.reinterpret_as_uint()
      Err(e) => return Err(e)
    }
    let mod_date = match read_u16_le(raw, pos + 14) {
      Ok(v) => v.reinterpret_as_uint()
      Err(e) => return Err(e)
    }
    let crc = match read_u32_le(raw, pos + 16) {
      Ok(v) => v
      Err(e) => return Err(e)
    }
    let comp_u32 = match read_u32_le(raw, pos + 20) {
      Ok(v) => v
      Err(e) => return Err(e)
    }
    let uncomp_u32 = match read_u32_le(raw, pos + 24) {
      Ok(v) => v
      Err(e) => return Err(e)
    }
    let name_len = match read_u16_le(raw, pos + 28) {
      Ok(v) => v
      Err(e) => return Err(e)
    }
    let extra_len = match read_u16_le(raw, pos + 30) {
      Ok(v) => v
      Err(e) => return Err(e)
    }
    let comment_len = match read_u16_le(raw, pos + 32) {
      Ok(v) => v
      Err(e) => return Err(e)
    }
    let entry_disk_start = match read_u16_le(raw, pos + 34) {
      Ok(v) => v
      Err(e) => return Err(e)
    }
    if entry_disk_start != 0 && entry_disk_start != 0xffff {
      return Err(InvalidArchive("multi-disk ZIP entry is not supported"))
    }
    let lfh_u32 = match read_u32_le(raw, pos + 42) {
      Ok(v) => v
      Err(e) => return Err(e)
    }
    let var_total = name_len + extra_len + comment_len
    if cd_end - (pos + 46) < var_total {
      return Err(TruncatedEntry("truncated Central Directory variable fields"))
    }
    let name_start = pos + 46
    let name = @utf8.decode(raw[name_start:name_start + name_len]) catch {
      _ => return Err(InvalidPath("ZIP entry filename is not valid UTF-8"))
    }
    let mut comp_size = comp_u32.to_uint64().reinterpret_as_int64()
    let mut uncomp_size = uncomp_u32.to_uint64().reinterpret_as_int64()
    let mut lfh_offset = lfh_u32.to_uint64().reinterpret_as_int64()

    // Parse ZIP64 Extended Information Extra Field (0x0001) if any sentinel is present
    let extra_start = name_start + name_len
    let extra_end = extra_start + extra_len
    let need_z64_extra = uncomp_u32 == 0xffffffffU ||
      comp_u32 == 0xffffffffU ||
      lfh_u32 == 0xffffffffU ||
      entry_disk_start == 0xffff
    if need_z64_extra {
      let mut found_z64 = false
      let mut ep = extra_start
      while extra_end - ep >= 4 {
        let header_id = match read_u16_le(raw, ep) {
          Ok(v) => v
          Err(e) => return Err(e)
        }
        let field_sz = match read_u16_le(raw, ep + 2) {
          Ok(v) => v
          Err(e) => return Err(e)
        }
        ep = ep + 4
        if extra_end - ep < field_sz {
          return Err(InvalidArchive("truncated ZIP extra field"))
        }
        if header_id == 0x0001 {
          found_z64 = true
          let mut fp = ep
          let f_end = ep + field_sz
          if uncomp_u32 == 0xffffffffU {
            if f_end - fp < 8 {
              return Err(InvalidArchive("missing ZIP64 uncompressed size"))
            }
            uncomp_size = match read_u64_le_i64(raw, fp) {
              Ok(v) => v
              Err(e) => return Err(e)
            }
            fp = fp + 8
          }
          if comp_u32 == 0xffffffffU {
            if f_end - fp < 8 {
              return Err(InvalidArchive("missing ZIP64 compressed size"))
            }
            comp_size = match read_u64_le_i64(raw, fp) {
              Ok(v) => v
              Err(e) => return Err(e)
            }
            fp = fp + 8
          }
          if lfh_u32 == 0xffffffffU {
            if f_end - fp < 8 {
              return Err(InvalidArchive("missing ZIP64 local header offset"))
            }
            lfh_offset = match read_u64_le_i64(raw, fp) {
              Ok(v) => v
              Err(e) => return Err(e)
            }
            fp = fp + 8
          }
          if entry_disk_start == 0xffff {
            if f_end - fp < 4 {
              return Err(InvalidArchive("missing ZIP64 disk start"))
            }
            let z64_d = match read_u32_le(raw, fp) {
              Ok(v) => v
              Err(e) => return Err(e)
            }
            if z64_d != 0U {
              return Err(
                InvalidArchive("multi-disk ZIP64 entry is not supported"),
              )
            }
            fp = fp + 4
          }
          ignore(fp)
          break
        }
        ep = ep + field_sz
      }
      if !found_z64 {
        return Err(
          InvalidArchive(
            "CDFH has ZIP64 sentinel without 0x0001 extra field: \{name}",
          ),
        )
      }
    }

    let is_empty_dir = name.has_suffix("/") &&
      compression_method == 0 &&
      comp_size == 0L &&
      uncomp_size == 0L
    match validate_entry_path(name, allow_dir=is_empty_dir) {
      Ok(_) => ()
      Err(e) => return Err(e)
    }
    if seen.contains(name) {
      return Err(InvalidPath("duplicate ZIP entry name: \{name}"))
    }
    seen[name] = true
    if compression_method == 0 && comp_size != uncomp_size {
      return Err(
        InvalidArchive(
          "STORE ZIP entry compressed/uncompressed size mismatch: \{name}",
        ),
      )
    }

    // Verify Local File Header and cross-check CDFH vs LFH metadata via shared verify_lfh_at
    if lfh_offset < 0L || lfh_offset > cd_offset - 30L {
      return Err(
        TruncatedEntry("ZIP local header offset out of bounds: \{name}"),
      )
    }
    let prelim_meta : ZipEntryMeta = {
      name,
      compression_method,
      gp_flags,
      crc32: crc,
      compressed_size: comp_size,
      uncompressed_size: uncomp_size,
      local_header_offset: lfh_offset,
      data_offset: -1L,
      extra_field_length: extra_len,
      mod_time,
      mod_date,
    }
    let lfh_i = lfh_offset.to_int()
    let (header_len, data_offset) = match
      verify_lfh_at(prelim_meta, raw, lfh_i) {
      Ok(v) => v
      Err(e) => return Err(e)
    }
    let lfh_extra_len = header_len - 30 - name_len
    if comp_size < 0L ||
      data_offset > cd_offset ||
      comp_size > cd_offset - data_offset {
      return Err(
        TruncatedEntry("ZIP entry data exceeds archive bounds: \{name}"),
      )
    }
    entry_spans.push((lfh_offset, data_offset + comp_size))
    entries.push({
      name,
      compression_method,
      gp_flags,
      crc32: crc,
      compressed_size: comp_size,
      uncompressed_size: uncomp_size,
      local_header_offset: lfh_offset,
      data_offset,
      extra_field_length: lfh_extra_len,
      mod_time,
      mod_date,
    })
    pos = pos + 46 + var_total
    idx = idx + 1L
  }
  if pos != cd_end {
    return Err(
      InvalidArchive(
        "ZIP Central Directory has trailing unparsed bytes (\{(cd_end - pos).to_string()} bytes)",
      ),
    )
  }
  if entry_spans.length() > 1 {
    entry_spans.sort_by(fn(a, b) {
      let c = a.0.compare(b.0)
      if c != 0 {
        c
      } else {
        a.1.compare(b.1)
      }
    })
    for i in 1..<entry_spans.length() {
      let prev = entry_spans[i - 1]
      let cur = entry_spans[i]
      if prev.1 > cur.0 {
        return Err(
          InvalidArchive(
            "overlapping ZIP entries detected in Central Directory (\{prev.0.to_string()}..\{prev.1.to_string()} overlaps \{cur.0.to_string()}..\{cur.1.to_string()})",
          ),
        )
      }
    }
  }
  Ok({ raw, entries, })
}

///|
/// Returns all parsed entry metadata descriptors in Central Directory order.
pub fn ZipArchive::entries(self : ZipArchive) -> Array[ZipEntryMeta] {
  self.entries.copy()
}

///|
/// Looks up an entry by exact UTF-8 archive path.
pub fn ZipArchive::find(self : ZipArchive, name : String) -> ZipEntryMeta? {
  for e in self.entries {
    if e.name == name {
      return Some(e)
    }
  }
  None
}

///|
fn ZipArchive::extract_impl(
  self : ZipArchive,
  name : String,
  max_output_bytes : Int32,
) -> Result[(Bytes?, BytesView), ZipError] {
  let meta = match self.find(name) {
    Some(m) => m
    None => return Err(InvalidPath("ZIP entry not found: \{name}"))
  }
  let start = meta.data_offset.to_int()
  let comp_len = meta.compressed_size.to_int()
  let slice = self.raw[start:start + comp_len]
  let (owned, view) : (Bytes?, BytesView) = if meta.compression_method == 0 {
    if max_output_bytes >= 0 &&
      meta.compressed_size > max_output_bytes.to_int64() {
      return Err(
        DecompressError(
          @gzip.LimitExceeded(
            "ZIP STORE entry \{name} (\{meta.compressed_size.to_string()} bytes) exceeds max_output_bytes limit (\{max_output_bytes.to_string()})",
          ),
        ),
      )
    }
    (None, slice)
  } else if meta.compression_method == 8 {
    match @gzip.inflate_raw(slice, start=0, max_output_bytes~) {
      Ok((b, consumed)) => {
        if consumed != comp_len {
          return Err(
            InvalidArchive(
              "ZIP DEFLATE entry \{name} has trailing bytes after stream end (\{consumed.to_string()} != \{comp_len.to_string()})",
            ),
          )
        }
        (Some(b), b[:])
      }
      Err(e) => return Err(DecompressError(e))
    }
  } else {
    return Err(UnsupportedMethod(meta.compression_method))
  }
  if view.length().to_int64() != meta.uncompressed_size {
    return Err(
      TruncatedEntry(
        "ZIP entry uncompressed size mismatch for \{name}: expected \{meta.uncompressed_size.to_string()}, got \{view.length().to_string()}",
      ),
    )
  }
  let actual_crc = @gzip.crc32(view)
  if actual_crc != meta.crc32 {
    return Err(ChecksumMismatch("ZIP entry CRC-32 mismatch for \{name}"))
  }
  Ok((owned, view))
}

///|
/// Extracts and CRC-32 verifies an entry by path as a `BytesView`, supporting
/// `STORE` (`method=0`, zero-copy slice into the archive) and `DEFLATE` (`method=8`).
pub fn ZipArchive::extract_view(
  self : ZipArchive,
  name : String,
  max_output_bytes~ : Int32 = 67108864,
) -> Result[BytesView, ZipError] {
  match self.extract_impl(name, max_output_bytes) {
    Ok((_, view)) => Ok(view)
    Err(e) => Err(e)
  }
}

///|
/// Extracts and CRC-32 verifies an entry by path, supporting `STORE` (`method=0`)
/// and `DEFLATE` (`method=8`).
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
/// Performs a zero-copy direct byte-range slice into an uncompressed `STORE` (`method=0`)
/// entry, mirroring `wabac.js` / `ReplayWeb.page` HTTP `206` Range requests without copying
/// or decompressing the ZIP.
pub fn ZipArchive::read_range_view(
  self : ZipArchive,
  name : String,
  offset : Int64,
  length : Int64,
) -> Result[BytesView, ZipError] {
  let meta = match self.find(name) {
    Some(m) => m
    None => return Err(InvalidPath("ZIP entry not found: \{name}"))
  }
  if meta.compression_method != 0 {
    return Err(UnsupportedMethod(meta.compression_method))
  }
  if offset < 0L || length < 0L || length > meta.compressed_size - offset {
    return Err(TruncatedEntry("ZIP range request out of bounds for \{name}"))
  }
  let start = (meta.data_offset + offset).to_int()
  let end = start + length.to_int()
  Ok(self.raw[start:end])
}

///|
/// Performs a direct byte-range slice into an uncompressed `STORE` (`method=0`) entry,
/// mirroring `wabac.js` / `ReplayWeb.page` HTTP `206` Range requests without decompressing the ZIP.
pub fn ZipArchive::read_range(
  self : ZipArchive,
  name : String,
  offset : Int64,
  length : Int64,
) -> Result[Bytes, ZipError] {
  match self.read_range_view(name, offset, length) {
    Ok(v) => Ok(v.to_owned())
    Err(e) => Err(e)
  }
}
