///|
let i64_max : Int64 = 9223372036854775807L

///|
fn checked_add_nonneg(a : Int64, b : Int64) -> Int64? {
  if a < 0L || b < 0L || b > i64_max - a {
    None
  } else {
    Some(a + b)
  }
}

///|
#derive(Eq, Debug)
pub(all) struct ByteRange {
  start : Int64
  end_inclusive : Int64
}

///|
pub fn ByteRange::new(
  start : Int64,
  end_inclusive : Int64,
) -> Result[ByteRange, ZipError] {
  guard !(start < 0L || end_inclusive < start || end_inclusive == i64_max) else {
    return ia_r(
      "invalid byte range: start=\{start.to_string()}, end_inclusive=\{end_inclusive.to_string()}",
    )
  }
  Ok({ start, end_inclusive, })
}

///|
pub fn ByteRange::length(self : ByteRange) -> Int64 {
  self.end_inclusive - self.start + 1L
}

///|
pub fn ByteRange::to_http_range_header(self : ByteRange) -> String {
  "bytes=" + self.start.to_string() + "-" + self.end_inclusive.to_string()
}

///|
#derive(Eq, Debug)
pub(all) struct ZipRemoteDirPlan {
  total_size : Int64
  cd_offset : Int64
  cd_size : Int64
  cd_upper_bound : Int64
  entry_count : Int64
  cd_range : ByteRange
  cd_in_tail : Bool
}

///|
pub fn plan_tail_probe(
  total_size : Int64,
  tail_bytes~ : Int64 = 65664L,
) -> Result[ByteRange, ZipError] {
  guard !(total_size < 22L) else {
    return ia_r(
      "remote ZIP total_size (\{total_size.to_string()}) is smaller than minimum EOCD size (22)",
    )
  }
  guard !(tail_bytes < 22L) else {
    return ia_r(
      "tail_bytes (\{tail_bytes.to_string()}) must be at least 22 bytes",
    )
  }
  let start = if total_size > tail_bytes { total_size - tail_bytes } else { 0L }
  ByteRange::new(start, total_size - 1L)
}

///|
pub fn parse_remote_eocd(
  total_size : Int64,
  tail_start : Int64,
  tail_bytes : BytesView,
) -> Result[ZipRemoteDirPlan, ZipError] {
  guard !(total_size < 22L) else {
    return ia_r(
      "remote ZIP total_size (\{total_size.to_string()}) is smaller than minimum EOCD size (22)",
    )
  }
  guard !(tail_start < 0L) else { return ia_r(errs[32]) }
  let tail_len = tail_bytes.length().to_int64()
  let tail_end = match checked_add_nonneg(tail_start, tail_len) {
    Some(v) => v
    None => return ia_r(errs[31])
  }
  guard !(tail_end != total_size) else {
    return ia_r(
      "remote ZIP tail window does not end at total_size (\{tail_end.to_string()} != \{total_size.to_string()})",
    )
  }
  let eocd_rel = match find_eocd(tail_bytes, base_offset=tail_start) {
    Some(p) => p
    None => return ia_r(errs[2])
  }
  let info = match parse_eocd_at(tail_bytes, tail_start, eocd_rel) {
    Ok(v) => v
    Err(e) => return Err(e)
  }
  guard !(info.cs <= 0L) else { return ia_r(errs[6]) }
  let cd_end = info.co + info.cs
  let cd_range = match ByteRange::new(info.co, cd_end - 1L) {
    Ok(r) => r
    Err(e) => return Err(e)
  }
  let cd_in_tail = info.co >= tail_start && cd_end <= total_size
  Ok({
    total_size,
    cd_offset: info.co,
    cd_size: info.cs,
    cd_upper_bound: info.cub,
    entry_count: info.ec,
    cd_range,
    cd_in_tail,
  })
}

///|
fn meta_of(
  p : CdfhParsed,
  data_offset : Int64,
  extra_len : Int32,
) -> ZipEntryMeta {
  {
    name: p.name,
    compression_method: p.m,
    gp_flags: p.gf,
    crc32: p.crc,
    compressed_size: p.cs,
    uncompressed_size: p.us,
    local_header_offset: p.off,
    data_offset,
    extra_field_length: extra_len,
    mod_time: p.mt,
    mod_date: p.md,
  }
}

///|
pub fn parse_remote_central_directory(
  cd_bytes : BytesView,
  plan : ZipRemoteDirPlan,
) -> Result[Array[ZipEntryMeta], ZipError] {
  guard !(plan.cd_offset < 0L || plan.cd_size < 0L || plan.entry_count < 0L) else {
    return ia_r(errs[19])
  }
  if plan.cd_upper_bound < 0L ||
    plan.total_size < 0L ||
    plan.cd_offset > plan.cd_upper_bound ||
    plan.cd_size > plan.cd_upper_bound - plan.cd_offset ||
    plan.cd_offset > plan.total_size ||
    plan.cd_size > plan.total_size - plan.cd_offset {
    return ia_r(errs[29])
  }
  if plan.cd_size > 0L {
    let expected_end = plan.cd_offset + plan.cd_size - 1L
    if plan.cd_range.start != plan.cd_offset ||
      plan.cd_range.end_inclusive != expected_end {
      return ia_r(errs[30])
    }
  }
  if cd_bytes.length().to_int64() != plan.cd_size {
    return ia_r(
      "Central Directory slice length (\{cd_bytes.length().to_string()}) does not match plan.cd_size (\{plan.cd_size.to_string()})",
    )
  }
  let cd_end = cd_bytes.length()
  let mut pos = 0
  let entries : Array[ZipEntryMeta] = []
  let entry_spans : Array[(Int64, Int64)] = []
  let seen : Map[String, Bool] = Map([])
  let mut idx = 0L
  while idx < plan.entry_count {
    let p = match parse_cdfh_at(cd_bytes, pos, cd_end, true) {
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
    guard !(p.off < 0L || p.off > plan.cd_offset - 30L) else {
      return te_r("ZIP local header offset out of bounds: \{p.name}")
    }
    let avail_before_cd = plan.cd_offset - p.off - 30L
    if avail_before_cd < p.nl.to_int64() ||
      p.cs > avail_before_cd - p.nl.to_int64() {
      return te_r("ZIP entry data exceeds archive bounds: \{p.name}")
    }
    entry_spans.push((p.off, p.off + 30L + p.nl.to_int64() + p.cs))
    entries.push(meta_of(p, -1L, p.el))
    pos = pos + 46 + p.vt
    idx = idx + 1L
  }
  guard !(pos != cd_end) else {
    return ia_r(
      "ZIP Central Directory has trailing unparsed bytes (\{(cd_end - pos).to_string()} bytes)",
    )
  }
  check_entry_overlaps(entry_spans).map(fn(_) { entries })
}

///|
fn validate_data_offset_bounds(
  entry : ZipEntryMeta,
  verified_data_offset : Int64,
  cd_offset : Int64,
) -> Result[Unit, ZipError] {
  let name_len = @utf8.encode(entry.name).length().to_int64()
  let min_data_offset = match
    checked_add_nonneg(entry.local_header_offset, 30L + name_len) {
    Some(v) => v
    None => return te_r(errs[1])
  }
  guard !(verified_data_offset < min_data_offset) else { return te_r(errs[8]) }
  guard !(entry.data_offset >= 0L && verified_data_offset != entry.data_offset) else {
    return te_r(errs[7])
  }
  if cd_offset >= 0L {
    if verified_data_offset > cd_offset ||
      entry.compressed_size < 0L ||
      entry.compressed_size > cd_offset - verified_data_offset {
      return te_r(errs[1])
    }
  }
  Ok(())
}

///|
pub fn plan_entry_fetch(
  entry : ZipEntryMeta,
  total_size : Int64,
  lfh_extra_slack~ : Int64 = 256L,
  cd_offset~ : Int64 = -1L,
) -> Result[ByteRange, ZipError] {
  if entry.local_header_offset < 0L || total_size <= entry.local_header_offset {
    return ia_r(
      "invalid local_header_offset (\{entry.local_header_offset.to_string()}) for total_size (\{total_size.to_string()})",
    )
  }
  guard !(lfh_extra_slack < 0L) else {
    return ia_r(
      "lfh_extra_slack (\{lfh_extra_slack.to_string()}) must be non-negative",
    )
  }
  guard !(entry.compressed_size < 0L || entry.extra_field_length < 0) else {
    return ia_r(errs[10])
  }
  let name_len = @utf8.encode(entry.name).length().to_int64()
  if cd_offset >= 0L {
    let min_header_len = 30L + name_len
    if cd_offset < entry.local_header_offset ||
      cd_offset - entry.local_header_offset < min_header_len ||
      entry.compressed_size >
      cd_offset - entry.local_header_offset - min_header_len {
      return te_r(errs[1])
    }
  }
  let cd_ok = cd_offset >= 0L && cd_offset < total_size
  let max_end = if cd_ok { cd_offset - 1L } else { total_size - 1L }
  guard !(max_end < entry.local_header_offset) else { return te_r(errs[1]) }
  let avail = max_end - entry.local_header_offset
  let base_span = 30L + name_len + entry.extra_field_length.to_int64()
  let core_span = checked_add_nonneg(base_span, entry.compressed_size).unwrap_or(
    i64_max,
  )
  let span = checked_add_nonneg(core_span, lfh_extra_slack).unwrap_or(i64_max)
  let end_inclusive = if span - 1L > avail {
    max_end
  } else {
    entry.local_header_offset + (span - 1L)
  }
  ByteRange::new(entry.local_header_offset, end_inclusive)
}

///|
fn lfh_size_bad(bit3 : Bool, v : UInt32, actual : Int64) -> Bool {
  !(bit3 && v == 0U) &&
  v != 0xffffffffU &&
  v.to_uint64().reinterpret_as_int64() != actual
}

///|
fn verify_lfh_at(
  entry : ZipEntryMeta,
  buf : BytesView,
  rel_lfh : Int32,
) -> Result[(Int32, Int64), ZipError] {
  guard !(entry.local_header_offset < 0L) else {
    return ia_r(
      "ZIP entry local_header_offset must be non-negative: \{entry.name}",
    )
  }
  guard !(rel_lfh < 0 || buf.length() - rel_lfh < 30) else {
    return te_r("truncated ZIP local file header: \{entry.name}")
  }
  guard !(u32_at(buf, rel_lfh) != 0x04034b50U) else {
    return ia_r("invalid ZIP local file header signature: \{entry.name}")
  }
  let lfh_flags = u16_at(buf, rel_lfh + 6)
  guard !((lfh_flags & 0x2041) != 0) else { return ia_r(errs[15]) }
  guard !((lfh_flags & 0x0808) != (entry.gp_flags & 0x0808)) else {
    return ia_r("ZIP CDFH/LFH general purpose flags mismatch: \{entry.name}")
  }
  let lfh_method = u16_at(buf, rel_lfh + 8)
  guard !(lfh_method != entry.compression_method) else {
    return ia_r("ZIP CDFH/LFH compression method mismatch: \{entry.name}")
  }
  let lfh_crc = u32_at(buf, rel_lfh + 14)
  let lfh_comp = u32_at(buf, rel_lfh + 18)
  let lfh_uncomp = u32_at(buf, rel_lfh + 22)
  let lfh_name_len = u16_at(buf, rel_lfh + 26)
  let lfh_extra_len = u16_at(buf, rel_lfh + 28)
  let expected_name = @utf8.encode(entry.name)
  guard !(lfh_name_len != expected_name.length()) else {
    return ia_r("ZIP CDFH/LFH filename length mismatch: \{entry.name}")
  }
  guard !(buf.length() - rel_lfh - 30 < lfh_name_len) else {
    return te_r("truncated ZIP local header filename: \{entry.name}")
  }
  let name_start = rel_lfh + 30
  guard !(buf[name_start:name_start + lfh_name_len] != expected_name[:]) else {
    return ia_r("ZIP CDFH/LFH filename mismatch: \{entry.name}")
  }
  let bit3 = (entry.gp_flags & 0x0008) != 0
  guard !(!(bit3 && lfh_crc == 0U) && lfh_crc != entry.crc32) else {
    return ia_r("ZIP CDFH/LFH CRC-32 mismatch: \{entry.name}")
  }
  if lfh_size_bad(bit3, lfh_comp, entry.compressed_size) {
    return ia_r("ZIP CDFH/LFH compressed size mismatch: \{entry.name}")
  }
  if lfh_size_bad(bit3, lfh_uncomp, entry.uncompressed_size) {
    return ia_r("ZIP CDFH/LFH uncompressed size mismatch: \{entry.name}")
  }
  let rel_extra = name_start + lfh_name_len
  if lfh_comp == 0xffffffffU || lfh_uncomp == 0xffffffffU {
    guard !(lfh_extra_len < 20) else {
      return ia_r(
        "ZIP LFH has ZIP64 sentinel without 0x0001 extra field: \{entry.name}",
      )
    }
    guard !(buf.length() - rel_extra < lfh_extra_len) else {
      return te_r("truncated ZIP LFH ZIP64 extra field: \{entry.name}")
    }
    let extra_end = rel_extra + lfh_extra_len
    let mut ep = rel_extra
    let mut found_z64 = false
    while extra_end - ep >= 4 {
      let header_id = u16_at(buf, ep)
      let field_sz = u16_at(buf, ep + 2)
      ep = ep + 4
      guard !(extra_end - ep < field_sz) else {
        return ia_r("truncated ZIP LFH extra field: \{entry.name}")
      }
      if header_id == 0x0001 {
        found_z64 = true
        guard !(field_sz < 16) else {
          return ia_r(
            "ZIP LFH 0x0001 extra field missing 64-bit sizes: \{entry.name}",
          )
        }
        let z64_uncomp = u64_at(buf, ep)
        guard !(z64_uncomp < 0L) else { return ia_r(errs[0]) }
        let z64_comp = u64_at(buf, ep + 8)
        guard !(z64_comp < 0L) else { return ia_r(errs[0]) }
        if !(bit3 && z64_uncomp == 0L) && z64_uncomp != entry.uncompressed_size {
          return ia_r(
            "ZIP CDFH/LFH ZIP64 uncompressed size mismatch: \{entry.name}",
          )
        }
        guard !(!(bit3 && z64_comp == 0L) && z64_comp != entry.compressed_size) else {
          return ia_r(
            "ZIP CDFH/LFH ZIP64 compressed size mismatch: \{entry.name}",
          )
        }
        break
      }
      ep = ep + field_sz
    }
    guard found_z64 else {
      return ia_r(
        "ZIP LFH has ZIP64 sentinel without 0x0001 extra field: \{entry.name}",
      )
    }
  }
  let header_len = 30 + lfh_name_len + lfh_extra_len
  let verified_data_offset = match
    checked_add_nonneg(entry.local_header_offset, header_len.to_int64()) {
    Some(v) => v
    None => return ia_r("ZIP verified data offset overflow: \{entry.name}")
  }
  Ok((header_len, verified_data_offset))
}

///|
pub fn extract_from_lfh_window(
  entry : ZipEntryMeta,
  window_start : Int64,
  window_bytes : BytesView,
  max_output_bytes~ : Int32 = 67108864,
  cd_offset~ : Int64 = -1L,
) -> Result[(Bytes, Int64), ZipError] {
  guard !(window_start < 0L || entry.local_header_offset < window_start) else {
    return ia_r(
      "window_start (\{window_start.to_string()}) does not cover local_header_offset (\{entry.local_header_offset.to_string()})",
    )
  }
  let rel_lfh_i64 = entry.local_header_offset - window_start
  let win_len_i64 = window_bytes.length().to_int64()
  guard !(rel_lfh_i64 > win_len_i64) else {
    return te_r("ZIP local header starts past fetched window: \{entry.name}")
  }
  let rel_lfh = rel_lfh_i64.to_int()
  let (header_len, verified_data_offset) = match
    verify_lfh_at(entry, window_bytes, rel_lfh) {
    Ok(v) => v
    Err(e) => return Err(e)
  }
  guard !(entry.compressed_size < 0L || entry.uncompressed_size < 0L) else {
    return ia_r("negative ZIP entry size: \{entry.name}")
  }
  match validate_data_offset_bounds(entry, verified_data_offset, cd_offset) {
    Ok(_) => ()
    Err(e) => return Err(e)
  }
  if entry.compression_method == 0 &&
    entry.compressed_size != entry.uncompressed_size {
    return ia_r(
      "STORE ZIP entry compressed/uncompressed size mismatch: \{entry.name}",
    )
  }
  let rel_data_i64 = rel_lfh_i64 + header_len.to_int64()
  if rel_data_i64 > win_len_i64 ||
    entry.compressed_size > win_len_i64 - rel_data_i64 {
    return te_r("fetched LFH window too small for ZIP entry \{entry.name}")
  }
  let rel_data = rel_data_i64.to_int()
  let slice = window_bytes[rel_data:rel_data + entry.compressed_size.to_int()]
  let (owned, view) = match
    decode_entry_payload(entry, slice, max_output_bytes) {
    Ok(v) => v
    Err(e) => return Err(e)
  }
  let plain = owned.unwrap_or_else(fn() { view.to_owned() })
  Ok((plain, verified_data_offset))
}

///|
pub fn plan_lfh_header_probe(
  entry : ZipEntryMeta,
  total_size : Int64,
) -> Result[ByteRange, ZipError] {
  if entry.local_header_offset < 0L || total_size < 0L {
    return ia_r(
      "invalid local_header_offset or total_size for LFH probe: \{entry.name}",
    )
  }
  let name_len = @utf8.encode(entry.name).length().to_int64()
  let end_exclusive = match
    checked_add_nonneg(entry.local_header_offset, 30L + name_len) {
    Some(v) => v
    None => return ia_r("LFH header probe offset overflow: \{entry.name}")
  }
  guard !(end_exclusive > total_size) else {
    return te_r(
      "ZIP LFH header exceeds remote archive total_size: \{entry.name}",
    )
  }
  ByteRange::new(entry.local_header_offset, end_exclusive - 1L)
}

///|
pub fn parse_lfh_data_offset(
  entry : ZipEntryMeta,
  lfh_bytes : BytesView,
  cd_offset~ : Int64 = -1L,
) -> Result[Int64, ZipError] {
  let verified_data_offset = match verify_lfh_at(entry, lfh_bytes, 0) {
    Ok((_, off)) => off
    Err(e) => return Err(e)
  }
  validate_data_offset_bounds(entry, verified_data_offset, cd_offset).map(fn(
    _,
  ) {
    verified_data_offset
  })
}

///|
pub fn plan_store_member_range(
  entry : ZipEntryMeta,
  verified_data_offset : Int64,
  member_offset : Int64,
  member_length : Int64,
  cd_offset~ : Int64 = -1L,
) -> Result[ByteRange, ZipError] {
  guard !(entry.compression_method != 0) else {
    return um_r(entry.compression_method)
  }
  if verified_data_offset < 0L ||
    entry.compressed_size < 0L ||
    member_offset < 0L ||
    member_length <= 0L ||
    member_offset > entry.compressed_size ||
    member_length > entry.compressed_size - member_offset {
    return te_r("remote STORE member range out of bounds for \{entry.name}")
  }
  match validate_data_offset_bounds(entry, verified_data_offset, cd_offset) {
    Ok(_) => ()
    Err(e) => return Err(e)
  }
  let start = match checked_add_nonneg(verified_data_offset, member_offset) {
    Some(v) => v
    None =>
      return te_r("remote STORE member start offset overflow: \{entry.name}")
  }
  let end_inclusive = match checked_add_nonneg(start, member_length - 1L) {
    Some(v) => v
    None =>
      return te_r("remote STORE member end offset overflow: \{entry.name}")
  }
  ByteRange::new(start, end_inclusive)
}
