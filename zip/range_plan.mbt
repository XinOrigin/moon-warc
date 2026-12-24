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
/// Inclusive HTTP byte range (`Range: bytes=<start>-<end_inclusive>`).
#derive(Eq, Debug)
pub(all) struct ByteRange {
  start : Int64
  end_inclusive : Int64
}

///|
/// Constructs a validated inclusive byte range (`0 <= start <= end_inclusive < Int64::MAX`).
pub fn ByteRange::new(
  start : Int64,
  end_inclusive : Int64,
) -> Result[ByteRange, ZipError] {
  if start < 0L || end_inclusive < start || end_inclusive == i64_max {
    return Err(
      InvalidArchive(
        "invalid byte range: start=\{start.to_string()}, end_inclusive=\{end_inclusive.to_string()}",
      ),
    )
  }
  Ok({ start, end_inclusive, })
}

///|
/// Returns the inclusive byte count (`end_inclusive - start + 1`).
pub fn ByteRange::length(self : ByteRange) -> Int64 {
  self.end_inclusive - self.start + 1L
}

///|
/// Formats an RFC 9110 `Range` header value (`bytes=<start>-<end_inclusive>`).
pub fn ByteRange::to_http_range_header(self : ByteRange) -> String {
  "bytes=" + self.start.to_string() + "-" + self.end_inclusive.to_string()
}

///|
/// Planned Central Directory location parsed from a remote ZIP tail window.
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
/// Plans the initial suffix HTTP `Range` request to fetch the EOCD (and, for small
/// archives, the Central Directory itself) from the end of a remote ZIP object.
pub fn plan_tail_probe(
  total_size : Int64,
  tail_bytes~ : Int64 = 65664L,
) -> Result[ByteRange, ZipError] {
  if total_size < 22L {
    return Err(
      InvalidArchive(
        "remote ZIP total_size (\{total_size.to_string()}) is smaller than minimum EOCD size (22)",
      ),
    )
  }
  if tail_bytes < 22L {
    return Err(
      InvalidArchive(
        "tail_bytes (\{tail_bytes.to_string()}) must be at least 22 bytes",
      ),
    )
  }
  let start = if total_size > tail_bytes { total_size - tail_bytes } else { 0L }
  let end_inclusive = total_size - 1L
  ByteRange::new(start, end_inclusive)
}

///|
/// Parses the EOCD (and optional ZIP64 EOCD Locator / Record) from a suffix window
/// ending exactly at `total_size`, returning the planned Central Directory byte range.
pub fn parse_remote_eocd(
  total_size : Int64,
  tail_start : Int64,
  tail_bytes : BytesView,
) -> Result[ZipRemoteDirPlan, ZipError] {
  if total_size < 22L {
    return Err(
      InvalidArchive(
        "remote ZIP total_size (\{total_size.to_string()}) is smaller than minimum EOCD size (22)",
      ),
    )
  }
  if tail_start < 0L {
    return Err(InvalidArchive("remote ZIP tail_start must be non-negative"))
  }
  let tail_len = tail_bytes.length().to_int64()
  let tail_end = match checked_add_nonneg(tail_start, tail_len) {
    Some(v) => v
    None => return Err(InvalidArchive("remote ZIP tail window overflows Int64"))
  }
  if tail_end != total_size {
    return Err(
      InvalidArchive(
        "remote ZIP tail window does not end at total_size (\{tail_end.to_string()} != \{total_size.to_string()})",
      ),
    )
  }

  let eocd_rel = match find_eocd(tail_bytes, base_offset=tail_start) {
    Some(p) => p
    None =>
      return Err(InvalidArchive("missing ZIP End of Central Directory (EOCD)"))
  }
  let eocd_abs = tail_start + eocd_rel.to_int64()

  let disk_num = match read_u16_le(tail_bytes, eocd_rel + 4) {
    Ok(v) => v
    Err(e) => return Err(e)
  }
  let cd_disk = match read_u16_le(tail_bytes, eocd_rel + 6) {
    Ok(v) => v
    Err(e) => return Err(e)
  }
  let disk_entries = match read_u16_le(tail_bytes, eocd_rel + 8) {
    Ok(v) => v.to_int64()
    Err(e) => return Err(e)
  }
  let eocd_entry_count = match read_u16_le(tail_bytes, eocd_rel + 10) {
    Ok(v) => v.to_int64()
    Err(e) => return Err(e)
  }
  let eocd_cd_size = match read_u32_le(tail_bytes, eocd_rel + 12) {
    Ok(v) => v.to_uint64().reinterpret_as_int64()
    Err(e) => return Err(e)
  }
  let eocd_cd_offset = match read_u32_le(tail_bytes, eocd_rel + 16) {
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

  let mut cd_upper_bound = eocd_abs
  let mut used_zip64 = false
  // Optional ZIP64 EOCD Locator immediately before EOCD
  if eocd_rel >= 20 {
    let loc_rel = eocd_rel - 20
    let loc_abs = tail_start + loc_rel.to_int64()
    let cd_overlaps_locator = !has_eocd_sentinel &&
      cd_offset + cd_size > loc_abs
    if has_eocd_sentinel || !cd_overlaps_locator {
      match read_u32_le(tail_bytes, loc_rel) {
        Ok(0x07064b50U) => {
          let z64_disk_start = match read_u32_le(tail_bytes, loc_rel + 4) {
            Ok(v) => v
            Err(e) => return Err(e)
          }
          let z64_off = match read_u64_le_i64(tail_bytes, loc_rel + 8) {
            Ok(v) => v
            Err(e) => return Err(e)
          }
          let z64_total_disks = match read_u32_le(tail_bytes, loc_rel + 16) {
            Ok(v) => v
            Err(e) => return Err(e)
          }
          if z64_disk_start != 0U || z64_total_disks > 1U {
            return Err(
              InvalidArchive("multi-disk ZIP64 archives are not supported"),
            )
          }
          if z64_off < 0L || z64_off > loc_abs - 56L {
            return Err(InvalidArchive("ZIP64 EOCD offset out of bounds"))
          }
          if z64_off < tail_start {
            return Err(
              InvalidArchive(
                "ZIP64 EOCD record lies before fetched tail window; retry with larger tail_bytes",
              ),
            )
          }
          let z64_rel = (z64_off - tail_start).to_int()
          match read_u32_le(tail_bytes, z64_rel) {
            Ok(0x06064b50U) => ()
            _ => return Err(InvalidArchive("invalid ZIP64 EOCD signature"))
          }
          let z64_rec_size = match read_u64_le_i64(tail_bytes, z64_rel + 4) {
            Ok(v) => v
            Err(e) => return Err(e)
          }
          if z64_rec_size < 44L || z64_rec_size != loc_abs - z64_off - 12L {
            return Err(InvalidArchive("invalid ZIP64 EOCD record size"))
          }
          let z64_disk = match read_u32_le(tail_bytes, z64_rel + 16) {
            Ok(v) => v
            Err(e) => return Err(e)
          }
          let z64_cd_disk = match read_u32_le(tail_bytes, z64_rel + 20) {
            Ok(v) => v
            Err(e) => return Err(e)
          }
          let z64_disk_entries = match
            read_u64_le_i64(tail_bytes, z64_rel + 24) {
            Ok(v) => v
            Err(e) => return Err(e)
          }
          let z64_entry_count = match
            read_u64_le_i64(tail_bytes, z64_rel + 32) {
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
          let z64_cd_size = match read_u64_le_i64(tail_bytes, z64_rel + 40) {
            Ok(v) => v
            Err(e) => return Err(e)
          }
          let z64_cd_offset = match read_u64_le_i64(tail_bytes, z64_rel + 48) {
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
    if eocd_rel < 20 && eocd_abs >= 20L {
      return Err(
        InvalidArchive(
          "ZIP64 EOCD locator lies before fetched tail window; retry with larger tail_bytes",
        ),
      )
    }
    return Err(
      InvalidArchive("EOCD has ZIP64 sentinel without valid ZIP64 Locator"),
    )
  }

  if entry_count < 0L ||
    cd_offset < 0L ||
    cd_size < 0L ||
    cd_offset > cd_upper_bound ||
    cd_size > cd_upper_bound - cd_offset {
    return Err(InvalidArchive("ZIP Central Directory out of bounds"))
  }
  if cd_size <= 0L {
    return Err(InvalidArchive("ZIP archive has empty Central Directory"))
  }
  let cd_end = cd_offset + cd_size
  let cd_range = match ByteRange::new(cd_offset, cd_end - 1L) {
    Ok(r) => r
    Err(e) => return Err(e)
  }
  let cd_in_tail = cd_offset >= tail_start && cd_end <= total_size
  Ok({
    total_size,
    cd_offset,
    cd_size,
    cd_upper_bound,
    entry_count,
    cd_range,
    cd_in_tail,
  })
}

///|
/// Parses a fetched Central Directory slice matching `plan`, enforcing single-disk,
/// encryption, compression-method, ZIP64 extra-field, path-safety, duplicate-name,
/// and offset bounds checks. Returned entries have `data_offset = -1L` until verified
/// against their Local File Headers.
pub fn parse_remote_central_directory(
  cd_bytes : BytesView,
  plan : ZipRemoteDirPlan,
) -> Result[Array[ZipEntryMeta], ZipError] {
  if plan.cd_offset < 0L || plan.cd_size < 0L || plan.entry_count < 0L {
    return Err(InvalidArchive("invalid remote Central Directory plan"))
  }
  if plan.cd_upper_bound < 0L ||
    plan.total_size < 0L ||
    plan.cd_offset > plan.cd_upper_bound ||
    plan.cd_size > plan.cd_upper_bound - plan.cd_offset ||
    plan.cd_offset > plan.total_size ||
    plan.cd_size > plan.total_size - plan.cd_offset {
    return Err(InvalidArchive("remote Central Directory plan out of bounds"))
  }
  if plan.cd_size > 0L {
    let expected_end = plan.cd_offset + plan.cd_size - 1L
    if plan.cd_range.start != plan.cd_offset ||
      plan.cd_range.end_inclusive != expected_end {
      return Err(InvalidArchive("remote Central Directory plan range mismatch"))
    }
  }
  if cd_bytes.length().to_int64() != plan.cd_size {
    return Err(
      InvalidArchive(
        "Central Directory slice length (\{cd_bytes.length().to_string()}) does not match plan.cd_size (\{plan.cd_size.to_string()})",
      ),
    )
  }
  let cd_end = cd_bytes.length()
  let mut pos = 0
  let entries : Array[ZipEntryMeta] = []
  let entry_spans : Array[(Int64, Int64)] = []
  let seen : Map[String, Bool] = Map([])

  let mut idx = 0L
  while idx < plan.entry_count {
    if cd_end - pos < 46 {
      return Err(TruncatedEntry("truncated Central Directory File Header"))
    }
    match read_u32_le(cd_bytes, pos) {
      Ok(0x02014b50U) => ()
      _ => return Err(InvalidArchive("invalid Central Directory signature"))
    }
    let gp_flags = match read_u16_le(cd_bytes, pos + 8) {
      Ok(v) => v
      Err(e) => return Err(e)
    }
    if (gp_flags & 0x2041) != 0 {
      return Err(InvalidArchive("encrypted ZIP entry is not supported"))
    }
    let compression_method = match read_u16_le(cd_bytes, pos + 10) {
      Ok(v) => v
      Err(e) => return Err(e)
    }
    if compression_method != 0 && compression_method != 8 {
      return Err(UnsupportedMethod(compression_method))
    }
    let mod_time = match read_u16_le(cd_bytes, pos + 12) {
      Ok(v) => v.reinterpret_as_uint()
      Err(e) => return Err(e)
    }
    let mod_date = match read_u16_le(cd_bytes, pos + 14) {
      Ok(v) => v.reinterpret_as_uint()
      Err(e) => return Err(e)
    }
    let crc = match read_u32_le(cd_bytes, pos + 16) {
      Ok(v) => v
      Err(e) => return Err(e)
    }
    let comp_u32 = match read_u32_le(cd_bytes, pos + 20) {
      Ok(v) => v
      Err(e) => return Err(e)
    }
    let uncomp_u32 = match read_u32_le(cd_bytes, pos + 24) {
      Ok(v) => v
      Err(e) => return Err(e)
    }
    let name_len = match read_u16_le(cd_bytes, pos + 28) {
      Ok(v) => v
      Err(e) => return Err(e)
    }
    let extra_len = match read_u16_le(cd_bytes, pos + 30) {
      Ok(v) => v
      Err(e) => return Err(e)
    }
    let comment_len = match read_u16_le(cd_bytes, pos + 32) {
      Ok(v) => v
      Err(e) => return Err(e)
    }
    let entry_disk_start = match read_u16_le(cd_bytes, pos + 34) {
      Ok(v) => v
      Err(e) => return Err(e)
    }
    if entry_disk_start != 0 && entry_disk_start != 0xffff {
      return Err(InvalidArchive("multi-disk ZIP entry is not supported"))
    }
    let lfh_u32 = match read_u32_le(cd_bytes, pos + 42) {
      Ok(v) => v
      Err(e) => return Err(e)
    }
    let var_total = name_len + extra_len + comment_len
    if cd_end - (pos + 46) < var_total {
      return Err(TruncatedEntry("truncated Central Directory variable fields"))
    }
    let name_start = pos + 46
    let name = @utf8.decode(cd_bytes[name_start:name_start + name_len]) catch {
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
        let header_id = match read_u16_le(cd_bytes, ep) {
          Ok(v) => v
          Err(e) => return Err(e)
        }
        let field_sz = match read_u16_le(cd_bytes, ep + 2) {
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
            uncomp_size = match read_u64_le_i64(cd_bytes, fp) {
              Ok(v) => v
              Err(e) => return Err(e)
            }
            fp = fp + 8
          }
          if comp_u32 == 0xffffffffU {
            if f_end - fp < 8 {
              return Err(InvalidArchive("missing ZIP64 compressed size"))
            }
            comp_size = match read_u64_le_i64(cd_bytes, fp) {
              Ok(v) => v
              Err(e) => return Err(e)
            }
            fp = fp + 8
          }
          if lfh_u32 == 0xffffffffU {
            if f_end - fp < 8 {
              return Err(InvalidArchive("missing ZIP64 local header offset"))
            }
            lfh_offset = match read_u64_le_i64(cd_bytes, fp) {
              Ok(v) => v
              Err(e) => return Err(e)
            }
            fp = fp + 8
          }
          if entry_disk_start == 0xffff {
            if f_end - fp < 4 {
              return Err(InvalidArchive("missing ZIP64 disk start"))
            }
            let z64_d = match read_u32_le(cd_bytes, fp) {
              Ok(v) => v
              Err(e) => return Err(e)
            }
            if z64_d != 0U {
              return Err(
                InvalidArchive("multi-disk ZIP64 entry is not supported"),
              )
            }
          }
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
    if lfh_offset < 0L || lfh_offset > plan.cd_offset - 30L {
      return Err(
        TruncatedEntry("ZIP local header offset out of bounds: \{name}"),
      )
    }
    let avail_before_cd = plan.cd_offset - lfh_offset - 30L
    if avail_before_cd < name_len.to_int64() ||
      comp_size > avail_before_cd - name_len.to_int64() {
      return Err(
        TruncatedEntry("ZIP entry data exceeds archive bounds: \{name}"),
      )
    }

    let min_end = lfh_offset + 30L + name_len.to_int64() + comp_size
    entry_spans.push((lfh_offset, min_end))

    entries.push({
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
  Ok(entries)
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
    None =>
      return Err(
        TruncatedEntry("ZIP entry data exceeds Central Directory boundary"),
      )
  }
  if verified_data_offset < min_data_offset {
    return Err(
      TruncatedEntry("ZIP entry data offset precedes LFH filename/extra field"),
    )
  }
  if entry.data_offset >= 0L && verified_data_offset != entry.data_offset {
    return Err(
      TruncatedEntry("ZIP entry data offset disagrees with parsed LFH"),
    )
  }
  if cd_offset >= 0L {
    if verified_data_offset > cd_offset ||
      entry.compressed_size < 0L ||
      entry.compressed_size > cd_offset - verified_data_offset {
      return Err(
        TruncatedEntry("ZIP entry data exceeds Central Directory boundary"),
      )
    }
  }
  Ok(())
}

///|
/// Plans a single HTTP `Range` request covering an entry's Local File Header, optional
/// LFH extra-field slack, and compressed payload, clamped to `cd_offset - 1` (when provided)
/// or `total_size - 1`.
pub fn plan_entry_fetch(
  entry : ZipEntryMeta,
  total_size : Int64,
  lfh_extra_slack~ : Int64 = 256L,
  cd_offset~ : Int64 = -1L,
) -> Result[ByteRange, ZipError] {
  if entry.local_header_offset < 0L || total_size <= entry.local_header_offset {
    return Err(
      InvalidArchive(
        "invalid local_header_offset (\{entry.local_header_offset.to_string()}) for total_size (\{total_size.to_string()})",
      ),
    )
  }
  if lfh_extra_slack < 0L {
    return Err(
      InvalidArchive(
        "lfh_extra_slack (\{lfh_extra_slack.to_string()}) must be non-negative",
      ),
    )
  }
  if entry.compressed_size < 0L || entry.extra_field_length < 0 {
    return Err(
      InvalidArchive("ZIP entry has negative size or extra field length"),
    )
  }
  let name_len = @utf8.encode(entry.name).length().to_int64()
  if cd_offset >= 0L {
    let min_header_len = 30L + name_len
    if cd_offset < entry.local_header_offset ||
      cd_offset - entry.local_header_offset < min_header_len ||
      entry.compressed_size >
      cd_offset - entry.local_header_offset - min_header_len {
      return Err(
        TruncatedEntry("ZIP entry data exceeds Central Directory boundary"),
      )
    }
  }
  let max_end = if cd_offset >= 0L && cd_offset < total_size {
    cd_offset - 1L
  } else {
    total_size - 1L
  }
  if max_end < entry.local_header_offset {
    return Err(
      TruncatedEntry("ZIP entry data exceeds Central Directory boundary"),
    )
  }
  let avail = max_end - entry.local_header_offset
  let base_span = 30L + name_len + entry.extra_field_length.to_int64()
  let core_span = match checked_add_nonneg(base_span, entry.compressed_size) {
    Some(v) => v
    None => i64_max
  }
  let span = match checked_add_nonneg(core_span, lfh_extra_slack) {
    Some(v) => v
    None => i64_max
  }
  let end_inclusive = if span - 1L > avail {
    max_end
  } else {
    entry.local_header_offset + (span - 1L)
  }
  ByteRange::new(entry.local_header_offset, end_inclusive)
}

///|
fn verify_lfh_at(
  entry : ZipEntryMeta,
  buf : BytesView,
  rel_lfh : Int32,
) -> Result[(Int32, Int64), ZipError] {
  if entry.local_header_offset < 0L {
    return Err(
      InvalidArchive(
        "ZIP entry local_header_offset must be non-negative: \{entry.name}",
      ),
    )
  }
  if rel_lfh < 0 || buf.length() - rel_lfh < 30 {
    return Err(TruncatedEntry("truncated ZIP local file header: \{entry.name}"))
  }
  match read_u32_le(buf, rel_lfh) {
    Ok(0x04034b50U) => ()
    _ =>
      return Err(
        InvalidArchive("invalid ZIP local file header signature: \{entry.name}"),
      )
  }
  let lfh_flags = match read_u16_le(buf, rel_lfh + 6) {
    Ok(v) => v
    Err(e) => return Err(e)
  }
  if (lfh_flags & 0x2041) != 0 {
    return Err(InvalidArchive("encrypted ZIP local header is not supported"))
  }
  if (lfh_flags & 0x0808) != (entry.gp_flags & 0x0808) {
    return Err(
      InvalidArchive(
        "ZIP CDFH/LFH general purpose flags mismatch: \{entry.name}",
      ),
    )
  }
  let lfh_method = match read_u16_le(buf, rel_lfh + 8) {
    Ok(v) => v
    Err(e) => return Err(e)
  }
  if lfh_method != entry.compression_method {
    return Err(
      InvalidArchive("ZIP CDFH/LFH compression method mismatch: \{entry.name}"),
    )
  }
  let lfh_crc = match read_u32_le(buf, rel_lfh + 14) {
    Ok(v) => v
    Err(e) => return Err(e)
  }
  let lfh_comp = match read_u32_le(buf, rel_lfh + 18) {
    Ok(v) => v
    Err(e) => return Err(e)
  }
  let lfh_uncomp = match read_u32_le(buf, rel_lfh + 22) {
    Ok(v) => v
    Err(e) => return Err(e)
  }
  let lfh_name_len = match read_u16_le(buf, rel_lfh + 26) {
    Ok(v) => v
    Err(e) => return Err(e)
  }
  let lfh_extra_len = match read_u16_le(buf, rel_lfh + 28) {
    Ok(v) => v
    Err(e) => return Err(e)
  }
  let expected_name = @utf8.encode(entry.name)
  if lfh_name_len != expected_name.length() {
    return Err(
      InvalidArchive("ZIP CDFH/LFH filename length mismatch: \{entry.name}"),
    )
  }
  if buf.length() - rel_lfh - 30 < lfh_name_len {
    return Err(
      TruncatedEntry("truncated ZIP local header filename: \{entry.name}"),
    )
  }
  let name_start = rel_lfh + 30
  for k in 0..<lfh_name_len {
    if buf[name_start + k] != expected_name[k] {
      return Err(
        InvalidArchive("ZIP CDFH/LFH filename mismatch: \{entry.name}"),
      )
    }
  }
  if (entry.gp_flags & 0x0008) != 0 {
    if lfh_crc != 0U && lfh_crc != entry.crc32 {
      return Err(InvalidArchive("ZIP CDFH/LFH CRC-32 mismatch: \{entry.name}"))
    }
    if lfh_comp != 0U &&
      lfh_comp != 0xffffffffU &&
      lfh_comp.to_uint64().reinterpret_as_int64() != entry.compressed_size {
      return Err(
        InvalidArchive("ZIP CDFH/LFH compressed size mismatch: \{entry.name}"),
      )
    }
    if lfh_uncomp != 0U &&
      lfh_uncomp != 0xffffffffU &&
      lfh_uncomp.to_uint64().reinterpret_as_int64() != entry.uncompressed_size {
      return Err(
        InvalidArchive("ZIP CDFH/LFH uncompressed size mismatch: \{entry.name}"),
      )
    }
  } else {
    if lfh_crc != entry.crc32 {
      return Err(InvalidArchive("ZIP CDFH/LFH CRC-32 mismatch: \{entry.name}"))
    }
    if lfh_comp != 0xffffffffU &&
      lfh_comp.to_uint64().reinterpret_as_int64() != entry.compressed_size {
      return Err(
        InvalidArchive("ZIP CDFH/LFH compressed size mismatch: \{entry.name}"),
      )
    }
    if lfh_uncomp != 0xffffffffU &&
      lfh_uncomp.to_uint64().reinterpret_as_int64() != entry.uncompressed_size {
      return Err(
        InvalidArchive("ZIP CDFH/LFH uncompressed size mismatch: \{entry.name}"),
      )
    }
  }
  let rel_extra = name_start + lfh_name_len
  // Per PKWARE APPNOTE §4.5.3, any LFH 0xFFFFFFFF size sentinel requires a 0x0001
  // extra field carrying BOTH 64-bit original and compressed sizes (16 bytes).
  if lfh_comp == 0xffffffffU || lfh_uncomp == 0xffffffffU {
    if lfh_extra_len < 20 {
      return Err(
        InvalidArchive(
          "ZIP LFH has ZIP64 sentinel without 0x0001 extra field: \{entry.name}",
        ),
      )
    }
    if buf.length().to_int64() - rel_extra.to_int64() < lfh_extra_len.to_int64() {
      return Err(
        TruncatedEntry("truncated ZIP LFH ZIP64 extra field: \{entry.name}"),
      )
    }
    let extra_end = rel_extra + lfh_extra_len
    let mut ep = rel_extra
    let mut found_z64 = false
    while extra_end - ep >= 4 {
      let header_id = match read_u16_le(buf, ep) {
        Ok(v) => v
        Err(e) => return Err(e)
      }
      let field_sz = match read_u16_le(buf, ep + 2) {
        Ok(v) => v
        Err(e) => return Err(e)
      }
      ep = ep + 4
      if extra_end - ep < field_sz {
        return Err(
          InvalidArchive("truncated ZIP LFH extra field: \{entry.name}"),
        )
      }
      if header_id == 0x0001 {
        found_z64 = true
        if field_sz < 16 {
          return Err(
            InvalidArchive(
              "ZIP LFH 0x0001 extra field missing 64-bit sizes: \{entry.name}",
            ),
          )
        }
        let z64_uncomp = match read_u64_le_i64(buf, ep) {
          Ok(v) => v
          Err(e) => return Err(e)
        }
        let z64_comp = match read_u64_le_i64(buf, ep + 8) {
          Ok(v) => v
          Err(e) => return Err(e)
        }
        let has_data_descriptor = (entry.gp_flags & 0x0008) != 0
        if !(has_data_descriptor && z64_uncomp == 0L) &&
          z64_uncomp != entry.uncompressed_size {
          return Err(
            InvalidArchive(
              "ZIP CDFH/LFH ZIP64 uncompressed size mismatch: \{entry.name}",
            ),
          )
        }
        if !(has_data_descriptor && z64_comp == 0L) &&
          z64_comp != entry.compressed_size {
          return Err(
            InvalidArchive(
              "ZIP CDFH/LFH ZIP64 compressed size mismatch: \{entry.name}",
            ),
          )
        }
        break
      }
      ep = ep + field_sz
    }
    if !found_z64 {
      return Err(
        InvalidArchive(
          "ZIP LFH has ZIP64 sentinel without 0x0001 extra field: \{entry.name}",
        ),
      )
    }
  }
  let header_len = 30 + lfh_name_len + lfh_extra_len
  let verified_data_offset = match
    checked_add_nonneg(entry.local_header_offset, header_len.to_int64()) {
    Some(v) => v
    None =>
      return Err(
        InvalidArchive("ZIP verified data offset overflow: \{entry.name}"),
      )
  }
  Ok((header_len, verified_data_offset))
}

///|
/// Verifies an entry's Local File Header inside a fetched byte window starting at
/// `window_start`, extracts/decompresses and CRC-32 verifies its payload, and returns
/// `(payload, verified_data_offset)`.
pub fn extract_from_lfh_window(
  entry : ZipEntryMeta,
  window_start : Int64,
  window_bytes : BytesView,
  max_output_bytes~ : Int32 = 67108864,
  cd_offset~ : Int64 = -1L,
) -> Result[(Bytes, Int64), ZipError] {
  if window_start < 0L || entry.local_header_offset < window_start {
    return Err(
      InvalidArchive(
        "window_start (\{window_start.to_string()}) does not cover local_header_offset (\{entry.local_header_offset.to_string()})",
      ),
    )
  }
  let rel_lfh_i64 = entry.local_header_offset - window_start
  let win_len_i64 = window_bytes.length().to_int64()
  if rel_lfh_i64 > win_len_i64 {
    return Err(
      TruncatedEntry(
        "ZIP local header starts past fetched window: \{entry.name}",
      ),
    )
  }
  let rel_lfh = rel_lfh_i64.to_int()
  let (header_len, verified_data_offset) = match
    verify_lfh_at(entry, window_bytes, rel_lfh) {
    Ok(v) => v
    Err(e) => return Err(e)
  }
  if entry.compressed_size < 0L || entry.uncompressed_size < 0L {
    return Err(InvalidArchive("negative ZIP entry size: \{entry.name}"))
  }
  match validate_data_offset_bounds(entry, verified_data_offset, cd_offset) {
    Ok(_) => ()
    Err(e) => return Err(e)
  }
  if entry.compression_method == 0 &&
    entry.compressed_size != entry.uncompressed_size {
    return Err(
      InvalidArchive(
        "STORE ZIP entry compressed/uncompressed size mismatch: \{entry.name}",
      ),
    )
  }
  let rel_data_i64 = rel_lfh_i64 + header_len.to_int64()
  if rel_data_i64 > win_len_i64 ||
    entry.compressed_size > win_len_i64 - rel_data_i64 {
    return Err(
      TruncatedEntry("fetched LFH window too small for ZIP entry \{entry.name}"),
    )
  }
  let rel_data = rel_data_i64.to_int()
  let comp_len = entry.compressed_size.to_int()
  let slice = window_bytes[rel_data:rel_data + comp_len]
  let plain = if entry.compression_method == 0 {
    if max_output_bytes >= 0 &&
      entry.compressed_size > max_output_bytes.to_int64() {
      return Err(
        DecompressError(
          @gzip.LimitExceeded(
            "ZIP STORE entry \{entry.name} (\{entry.compressed_size.to_string()} bytes) exceeds max_output_bytes limit (\{max_output_bytes.to_string()})",
          ),
        ),
      )
    }
    slice.to_owned()
  } else if entry.compression_method == 8 {
    match @gzip.inflate_raw(slice, start=0, max_output_bytes~) {
      Ok((b, consumed)) => {
        if consumed != comp_len {
          return Err(
            InvalidArchive(
              "ZIP DEFLATE entry \{entry.name} has trailing bytes after stream end (\{consumed.to_string()} != \{comp_len.to_string()})",
            ),
          )
        }
        b
      }
      Err(e) => return Err(DecompressError(e))
    }
  } else {
    return Err(UnsupportedMethod(entry.compression_method))
  }
  if plain.length().to_int64() != entry.uncompressed_size {
    return Err(
      TruncatedEntry(
        "ZIP entry uncompressed size mismatch for \{entry.name}: expected \{entry.uncompressed_size.to_string()}, got \{plain.length().to_string()}",
      ),
    )
  }
  let actual_crc = @gzip.crc32(plain)
  if actual_crc != entry.crc32 {
    return Err(ChecksumMismatch("ZIP entry CRC-32 mismatch for \{entry.name}"))
  }
  Ok((plain, verified_data_offset))
}

///|
/// Plans a minimal HTTP `Range` request covering an entry's 30-byte fixed Local File
/// Header plus its UTF-8 filename so the true `data_offset` (including any LFH extra
/// field) can be resolved before range-reading large `STORE` members.
pub fn plan_lfh_header_probe(
  entry : ZipEntryMeta,
  total_size : Int64,
) -> Result[ByteRange, ZipError] {
  if entry.local_header_offset < 0L || total_size < 0L {
    return Err(
      InvalidArchive(
        "invalid local_header_offset or total_size for LFH probe: \{entry.name}",
      ),
    )
  }
  let name_len = @utf8.encode(entry.name).length().to_int64()
  let header_min = 30L + name_len
  let end_exclusive = match
    checked_add_nonneg(entry.local_header_offset, header_min) {
    Some(v) => v
    None =>
      return Err(
        InvalidArchive("LFH header probe offset overflow: \{entry.name}"),
      )
  }
  if end_exclusive > total_size {
    return Err(
      TruncatedEntry(
        "ZIP LFH header exceeds remote archive total_size: \{entry.name}",
      ),
    )
  }
  ByteRange::new(entry.local_header_offset, end_exclusive - 1L)
}

///|
/// Validates a fetched Local File Header slice starting at `entry.local_header_offset`
/// and returns the exact absolute `data_offset` (`local_header_offset + 30 + name_len + lfh_extra_len`).
pub fn parse_lfh_data_offset(
  entry : ZipEntryMeta,
  lfh_bytes : BytesView,
  cd_offset~ : Int64 = -1L,
) -> Result[Int64, ZipError] {
  let verified_data_offset = match verify_lfh_at(entry, lfh_bytes, 0) {
    Ok((_, off)) => off
    Err(e) => return Err(e)
  }
  match validate_data_offset_bounds(entry, verified_data_offset, cd_offset) {
    Ok(_) => Ok(verified_data_offset)
    Err(e) => Err(e)
  }
}

///|
/// Plans a direct HTTP `Range` request for an inner byte slice `[member_offset, member_offset + member_length)`
/// inside a `STORE` (`method=0`) entry using its verified absolute `verified_data_offset`.
pub fn plan_store_member_range(
  entry : ZipEntryMeta,
  verified_data_offset : Int64,
  member_offset : Int64,
  member_length : Int64,
  cd_offset~ : Int64 = -1L,
) -> Result[ByteRange, ZipError] {
  if entry.compression_method != 0 {
    return Err(UnsupportedMethod(entry.compression_method))
  }
  if verified_data_offset < 0L ||
    entry.compressed_size < 0L ||
    member_offset < 0L ||
    member_length <= 0L ||
    member_offset > entry.compressed_size ||
    member_length > entry.compressed_size - member_offset {
    return Err(
      TruncatedEntry(
        "remote STORE member range out of bounds for \{entry.name}",
      ),
    )
  }
  match validate_data_offset_bounds(entry, verified_data_offset, cd_offset) {
    Ok(_) => ()
    Err(e) => return Err(e)
  }
  let start = match checked_add_nonneg(verified_data_offset, member_offset) {
    Some(v) => v
    None =>
      return Err(
        TruncatedEntry(
          "remote STORE member start offset overflow: \{entry.name}",
        ),
      )
  }
  let end_inclusive = match checked_add_nonneg(start, member_length - 1L) {
    Some(v) => v
    None =>
      return Err(
        TruncatedEntry("remote STORE member end offset overflow: \{entry.name}"),
      )
  }
  ByteRange::new(start, end_inclusive)
}
