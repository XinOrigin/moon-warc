///|
fn bugprop_zip_next(state : UInt64) -> UInt64 {
  state * 6364136223846793005UL + 1442695040888963407UL
}

///|
fn bugprop_zip_pick(state : UInt64, n : Int32) -> Int32 {
  if n <= 0 {
    0
  } else {
    ((state >> 33) & 0x7fffffffUL).to_int() % n
  }
}

///|
fn bugprop_zip_bytes(len : Int32, seed : UInt64) -> Bytes {
  let mut state = seed
  Bytes::makei(len, fn(_i) {
    state = bugprop_zip_next(state)
    ((state >> 33) & 0xffUL).to_int().to_byte()
  })
}

///|
fn bugprop_zip_u16(buf : @buffer.Buffer, v : Int32) -> Unit {
  buf.write_byte((v & 0xff).to_byte())
  buf.write_byte(((v >> 8) & 0xff).to_byte())
}

///|
fn bugprop_zip_u32(buf : @buffer.Buffer, v : UInt32) -> Unit {
  buf.write_byte((v & 0xffU).to_byte())
  buf.write_byte(((v >> 8) & 0xffU).to_byte())
  buf.write_byte(((v >> 16) & 0xffU).to_byte())
  buf.write_byte(((v >> 24) & 0xffU).to_byte())
}

///|
fn bugprop_zip_u64(buf : @buffer.Buffer, v : Int64) -> Unit {
  let u = v.reinterpret_as_uint64()
  for shift in [0, 8, 16, 24, 32, 40, 48, 56] {
    buf.write_byte(((u >> shift) & 0xffUL).to_int().to_byte())
  }
}

///|
fn bugprop_zip_extra(id : Int32, payload : Bytes) -> Bytes {
  let out = @buffer.Buffer()
  bugprop_zip_u16(out, id)
  bugprop_zip_u16(out, payload.length())
  out.write_bytesview(payload[:])
  out.to_bytes()
}

///|
fn bugprop_zip_z64_extra(uncomp : Int64, comp : Int64) -> Bytes {
  let payload = @buffer.Buffer()
  bugprop_zip_u64(payload, uncomp)
  bugprop_zip_u64(payload, comp)
  bugprop_zip_extra(0x0001, payload.to_bytes())
}

///|
fn bugprop_zip_build(
  name : String,
  payload : Bytes,
  lfh_flags~ : Int32 = 0x0800,
  cd_flags~ : Int32 = 0x0800,
  lfh_crc~ : UInt32? = None,
  cd_crc~ : UInt32? = None,
  lfh_comp~ : UInt32? = None,
  lfh_uncomp~ : UInt32? = None,
  cd_comp~ : UInt32? = None,
  cd_uncomp~ : UInt32? = None,
  lfh_extra~ : Bytes = b"",
  cd_extra~ : Bytes = b"",
  cd_lfh_offset~ : UInt32? = None,
  use_zip64_eocd~ : Bool = false,
  z64_rec_size~ : Int64 = 44L,
  z64_gap~ : Bytes = b"",
  z64_cd_size~ : Int64? = None,
  z64_cd_offset~ : Int64? = None,
  eocd_cd_size~ : UInt32? = None,
  eocd_cd_offset~ : UInt32? = None,
  eocd_entry_count~ : Int32? = None,
  eocd_disk_entries~ : Int32? = None,
  eocd_comment~ : Bytes = b"",
) -> Bytes {
  let nb = @utf8.encode(name)
  let real_crc = @gzip.crc32(payload)
  let real_sz = payload.length().reinterpret_as_uint()
  let lc = match lfh_comp {
    Some(v) => v
    None => real_sz
  }
  let lu = match lfh_uncomp {
    Some(v) => v
    None => real_sz
  }
  let cc = match cd_comp {
    Some(v) => v
    None => real_sz
  }
  let cu = match cd_uncomp {
    Some(v) => v
    None => real_sz
  }
  let lcrc = match lfh_crc {
    Some(v) => v
    None => real_crc
  }
  let ccrc = match cd_crc {
    Some(v) => v
    None => real_crc
  }
  let cd_lfh = match cd_lfh_offset {
    Some(v) => v
    None => 0U
  }
  let out = @buffer.Buffer()
  bugprop_zip_u32(out, 0x04034b50U)
  bugprop_zip_u16(out, 45)
  bugprop_zip_u16(out, lfh_flags)
  bugprop_zip_u16(out, 0)
  bugprop_zip_u16(out, 0)
  bugprop_zip_u16(out, 0x0021)
  bugprop_zip_u32(out, lcrc)
  bugprop_zip_u32(out, lc)
  bugprop_zip_u32(out, lu)
  bugprop_zip_u16(out, nb.length())
  bugprop_zip_u16(out, lfh_extra.length())
  out.write_bytesview(nb[:])
  out.write_bytesview(lfh_extra[:])
  out.write_bytesview(payload[:])
  let cd_offset_i64 = (30 + nb.length() + lfh_extra.length() + payload.length()).to_int64()
  bugprop_zip_u32(out, 0x02014b50U)
  bugprop_zip_u16(out, 0x032d)
  bugprop_zip_u16(out, 45)
  bugprop_zip_u16(out, cd_flags)
  bugprop_zip_u16(out, 0)
  bugprop_zip_u16(out, 0)
  bugprop_zip_u16(out, 0x0021)
  bugprop_zip_u32(out, ccrc)
  bugprop_zip_u32(out, cc)
  bugprop_zip_u32(out, cu)
  bugprop_zip_u16(out, nb.length())
  bugprop_zip_u16(out, cd_extra.length())
  bugprop_zip_u16(out, 0)
  bugprop_zip_u16(out, 0)
  bugprop_zip_u16(out, 0)
  bugprop_zip_u32(out, 0x81a40000U)
  bugprop_zip_u32(out, cd_lfh)
  out.write_bytesview(nb[:])
  out.write_bytesview(cd_extra[:])
  let cd_size_i64 = (46 + nb.length() + cd_extra.length()).to_int64()
  if use_zip64_eocd {
    let z64_off = cd_offset_i64 + cd_size_i64
    bugprop_zip_u32(out, 0x06064b50U)
    bugprop_zip_u64(out, z64_rec_size)
    bugprop_zip_u16(out, 0x032d)
    bugprop_zip_u16(out, 45)
    bugprop_zip_u32(out, 0U)
    bugprop_zip_u32(out, 0U)
    bugprop_zip_u64(out, 1L)
    bugprop_zip_u64(out, 1L)
    bugprop_zip_u64(
      out,
      match z64_cd_size {
        Some(v) => v
        None => cd_size_i64
      },
    )
    bugprop_zip_u64(
      out,
      match z64_cd_offset {
        Some(v) => v
        None => cd_offset_i64
      },
    )
    out.write_bytesview(z64_gap[:])
    bugprop_zip_u32(out, 0x07064b50U)
    bugprop_zip_u32(out, 0U)
    bugprop_zip_u64(out, z64_off)
    bugprop_zip_u32(out, 1U)
  }
  let disk_entries = match eocd_disk_entries {
    Some(v) => v
    None => if use_zip64_eocd { 0xffff } else { 1 }
  }
  let entry_count = match eocd_entry_count {
    Some(v) => v
    None => if use_zip64_eocd { 0xffff } else { 1 }
  }
  let eocd_cd_size_u32 = match eocd_cd_size {
    Some(v) => v
    None =>
      if use_zip64_eocd {
        0xffffffffU
      } else {
        cd_size_i64.to_int().reinterpret_as_uint()
      }
  }
  let eocd_cd_offset_u32 = match eocd_cd_offset {
    Some(v) => v
    None =>
      if use_zip64_eocd {
        0xffffffffU
      } else {
        cd_offset_i64.to_int().reinterpret_as_uint()
      }
  }
  bugprop_zip_u32(out, 0x06054b50U)
  bugprop_zip_u16(out, 0)
  bugprop_zip_u16(out, 0)
  bugprop_zip_u16(out, disk_entries)
  bugprop_zip_u16(out, entry_count)
  bugprop_zip_u32(out, eocd_cd_size_u32)
  bugprop_zip_u32(out, eocd_cd_offset_u32)
  bugprop_zip_u16(out, eocd_comment.length())
  out.write_bytesview(eocd_comment[:])
  out.to_bytes()
}

///|
fn bugprop_zip_append_comment(zip : Bytes, comment : Bytes) -> Bytes {
  let out = @buffer.Buffer()
  out.write_bytesview(zip[0:zip.length() - 2][:])
  bugprop_zip_u16(out, comment.length())
  out.write_bytesview(comment[:])
  out.to_bytes()
}

///|
fn bugprop_zip_remote_entries(
  raw : Bytes,
) -> Result[Array[@zip.ZipEntryMeta], @zip.ZipError] {
  let total = raw.length().to_int64()
  let plan = match @zip.parse_remote_eocd(total, 0L, raw[:]) {
    Ok(p) => p
    Err(e) => return Err(e)
  }
  let cd_start = plan.cd_range.start.to_int()
  let cd_end = (plan.cd_range.end_inclusive + 1L).to_int()
  @zip.parse_remote_central_directory(raw[cd_start:cd_end], plan)
}

///|
test "bug v0.8.3: LFH ZIP64 sentinel requires 16-byte 0x0001 extra with matching sizes" {
  for seed in 0..<20 {
    let mut state = (seed.to_uint64() + 1UL) * 0x9e3779b97f4a7c15UL
    state = bugprop_zip_next(state)
    let payload = bugprop_zip_bytes(1 + bugprop_zip_pick(state, 48), state)
    let sz = payload.length().to_int64()
    let name = "a\{seed.to_string()}.bin"
    let good = bugprop_zip_build(
      name,
      payload,
      lfh_comp=Some(0xffffffffU),
      lfh_uncomp=Some(0xffffffffU),
      lfh_extra=bugprop_zip_z64_extra(sz, sz),
    )
    let z = @zip.ZipArchive::parse(good).unwrap()
    assert_eq(z.extract(name), Ok(payload))
    let entries = bugprop_zip_remote_entries(good).unwrap()
    assert_eq(entries.length(), 1)
    let lfh_len = 30 + @utf8.encode(name).length() + 20
    assert_eq(
      @zip.parse_lfh_data_offset(
        entries[0],
        good[0:lfh_len],
        cd_offset=sz + 30L + @utf8.encode(name).length().to_int64() + 20L,
      ),
      Ok(30L + @utf8.encode(name).length().to_int64() + 20L),
    )
    let wrong_uncomp = bugprop_zip_build(
      name,
      payload,
      lfh_comp=Some(0xffffffffU),
      lfh_uncomp=Some(0xffffffffU),
      lfh_extra=bugprop_zip_z64_extra(sz + 1L, sz),
    )
    assert_true(
      @zip.ZipArchive::parse(wrong_uncomp) is Err(@zip.InvalidArchive(_)),
    )
    let wrong_comp = bugprop_zip_build(
      name,
      payload,
      lfh_comp=Some(0xffffffffU),
      lfh_uncomp=Some(0xffffffffU),
      lfh_extra=bugprop_zip_z64_extra(sz, sz + 1L),
    )
    assert_true(
      @zip.ZipArchive::parse(wrong_comp) is Err(@zip.InvalidArchive(_)),
    )
    let short_extra = bugprop_zip_build(
      name,
      payload,
      lfh_comp=Some(0xffffffffU),
      lfh_uncomp=Some(0xffffffffU),
      lfh_extra=bugprop_zip_extra(0x0001, b"\x00\x00\x00\x00\x00\x00\x00\x00"),
    )
    assert_true(
      @zip.ZipArchive::parse(short_extra) is Err(@zip.InvalidArchive(_)),
    )
    let missing_extra = bugprop_zip_build(
      name,
      payload,
      lfh_comp=Some(0xffffffffU),
      lfh_uncomp=Some(0xffffffffU),
    )
    assert_true(
      @zip.ZipArchive::parse(missing_extra) is Err(@zip.InvalidArchive(_)),
    )
    let remote_bad = bugprop_zip_remote_entries(wrong_uncomp)
    match remote_bad {
      Err(_) => ()
      Ok(es) =>
        assert_true(
          @zip.parse_lfh_data_offset(es[0], wrong_uncomp[0:lfh_len]) is Err(_),
        )
    }
  }
}

///|
test "bug v0.8.3: ZIP64 EOCD record size gap and non-sentinel EOCD agreement" {
  for seed in 0..<16 {
    let mut state = (seed.to_uint64() + 3UL) * 0x9e3779b97f4a7c15UL
    state = bugprop_zip_next(state)
    let payload = bugprop_zip_bytes(1 + bugprop_zip_pick(state, 32), state)
    let name = "z\{seed.to_string()}.bin"
    state = bugprop_zip_next(state)
    let gap = bugprop_zip_bytes(1 + bugprop_zip_pick(state, 8), state)
    let gap_len = gap.length().to_int64()
    let valid_gap = bugprop_zip_build(
      name,
      payload,
      use_zip64_eocd=true,
      z64_rec_size=44L + gap_len,
      z64_gap=gap,
    )
    let z = @zip.ZipArchive::parse(valid_gap).unwrap()
    assert_eq(z.extract(name), Ok(payload))
    let bad_gap = bugprop_zip_build(
      name,
      payload,
      use_zip64_eocd=true,
      z64_rec_size=44L,
      z64_gap=gap,
    )
    assert_true(@zip.ZipArchive::parse(bad_gap) is Err(@zip.InvalidArchive(_)))
    let sz = payload.length().to_int64()
    let cd_size = 46L + @utf8.encode(name).length().to_int64()
    let cd_offset = 30L + @utf8.encode(name).length().to_int64() + sz
    let bad_eocd_size = bugprop_zip_build(
      name,
      payload,
      use_zip64_eocd=true,
      eocd_cd_size=Some((cd_size + 1L).to_int().reinterpret_as_uint()),
    )
    assert_true(
      @zip.ZipArchive::parse(bad_eocd_size) is Err(@zip.InvalidArchive(_)),
    )
    let bad_eocd_offset = bugprop_zip_build(
      name,
      payload,
      use_zip64_eocd=true,
      eocd_cd_offset=Some((cd_offset + 1L).to_int().reinterpret_as_uint()),
    )
    assert_true(
      @zip.ZipArchive::parse(bad_eocd_offset) is Err(@zip.InvalidArchive(_)),
    )
    let bad_eocd_entries = bugprop_zip_build(
      name,
      payload,
      use_zip64_eocd=true,
      eocd_entry_count=Some(2),
      eocd_disk_entries=Some(2),
    )
    assert_true(
      @zip.ZipArchive::parse(bad_eocd_entries) is Err(@zip.InvalidArchive(_)),
    )
  }
}

///|
test "bug v0.8.3: overlapping ZIP entry spans rejected in local and remote parsing" {
  // Local overlap: entry2 LFH starts inside entry1 payload.
  let nb1 = @utf8.encode("a.bin")
  let nb2 = @utf8.encode("b.bin")
  let p1 = Bytes::make(10, b'A')
  let p2 = b"x"
  let out = @buffer.Buffer()
  bugprop_zip_u32(out, 0x04034b50U)
  bugprop_zip_u16(out, 45)
  bugprop_zip_u16(out, 0x0800)
  bugprop_zip_u16(out, 0)
  bugprop_zip_u16(out, 0)
  bugprop_zip_u16(out, 0x0021)
  bugprop_zip_u32(out, @gzip.crc32(p1))
  bugprop_zip_u32(out, 10U)
  bugprop_zip_u32(out, 10U)
  bugprop_zip_u16(out, nb1.length())
  bugprop_zip_u16(out, 0)
  out.write_bytesview(nb1[:])
  let lfh2_off = out.to_bytes().length()
  bugprop_zip_u32(out, 0x04034b50U)
  bugprop_zip_u16(out, 45)
  bugprop_zip_u16(out, 0x0800)
  bugprop_zip_u16(out, 0)
  bugprop_zip_u16(out, 0)
  bugprop_zip_u16(out, 0x0021)
  bugprop_zip_u32(out, @gzip.crc32(p2))
  bugprop_zip_u32(out, 1U)
  bugprop_zip_u32(out, 1U)
  bugprop_zip_u16(out, nb2.length())
  bugprop_zip_u16(out, 0)
  out.write_bytesview(nb2[:])
  out.write_bytesview(p2[:])
  let cd_start = out.to_bytes().length()
  bugprop_zip_u32(out, 0x02014b50U)
  bugprop_zip_u16(out, 0x032d)
  bugprop_zip_u16(out, 45)
  bugprop_zip_u16(out, 0x0800)
  bugprop_zip_u16(out, 0)
  bugprop_zip_u16(out, 0)
  bugprop_zip_u16(out, 0x0021)
  bugprop_zip_u32(out, @gzip.crc32(p1))
  bugprop_zip_u32(out, 10U)
  bugprop_zip_u32(out, 10U)
  bugprop_zip_u16(out, nb1.length())
  bugprop_zip_u16(out, 0)
  bugprop_zip_u16(out, 0)
  bugprop_zip_u16(out, 0)
  bugprop_zip_u16(out, 0)
  bugprop_zip_u32(out, 0x81a40000U)
  bugprop_zip_u32(out, 0U)
  out.write_bytesview(nb1[:])
  bugprop_zip_u32(out, 0x02014b50U)
  bugprop_zip_u16(out, 0x032d)
  bugprop_zip_u16(out, 45)
  bugprop_zip_u16(out, 0x0800)
  bugprop_zip_u16(out, 0)
  bugprop_zip_u16(out, 0)
  bugprop_zip_u16(out, 0x0021)
  bugprop_zip_u32(out, @gzip.crc32(p2))
  bugprop_zip_u32(out, 1U)
  bugprop_zip_u32(out, 1U)
  bugprop_zip_u16(out, nb2.length())
  bugprop_zip_u16(out, 0)
  bugprop_zip_u16(out, 0)
  bugprop_zip_u16(out, 0)
  bugprop_zip_u16(out, 0)
  bugprop_zip_u32(out, 0x81a40000U)
  bugprop_zip_u32(out, lfh2_off.reinterpret_as_uint())
  out.write_bytesview(nb2[:])
  let cd_size_local = out.to_bytes().length() - cd_start
  bugprop_zip_u32(out, 0x06054b50U)
  bugprop_zip_u16(out, 0)
  bugprop_zip_u16(out, 0)
  bugprop_zip_u16(out, 2)
  bugprop_zip_u16(out, 2)
  bugprop_zip_u32(out, cd_size_local.reinterpret_as_uint())
  bugprop_zip_u32(out, cd_start.reinterpret_as_uint())
  bugprop_zip_u16(out, 0)
  let raw_local_overlap = out.to_bytes()
  assert_true(
    @zip.ZipArchive::parse(raw_local_overlap) is Err(@zip.InvalidArchive(_)),
  )
  // Remote Central Directory: an empty directory entry whose span overlaps a file.
  let nb_dir = @utf8.encode("d/")
  let nb_file = @utf8.encode("a")
  let out2 = @buffer.Buffer()
  out2.write_bytesview(Bytes::make(60, b'\x00')[:])
  let cd_start2 = 60
  bugprop_zip_u32(out2, 0x02014b50U)
  bugprop_zip_u16(out2, 0x032d)
  bugprop_zip_u16(out2, 45)
  bugprop_zip_u16(out2, 0x0800)
  bugprop_zip_u16(out2, 0)
  bugprop_zip_u16(out2, 0)
  bugprop_zip_u16(out2, 0x0021)
  bugprop_zip_u32(out2, 0U)
  bugprop_zip_u32(out2, 0U)
  bugprop_zip_u32(out2, 0U)
  bugprop_zip_u16(out2, nb_dir.length())
  bugprop_zip_u16(out2, 0)
  bugprop_zip_u16(out2, 0)
  bugprop_zip_u16(out2, 0)
  bugprop_zip_u16(out2, 0)
  bugprop_zip_u32(out2, 0x81a40000U)
  bugprop_zip_u32(out2, 0U)
  out2.write_bytesview(nb_dir[:])
  bugprop_zip_u32(out2, 0x02014b50U)
  bugprop_zip_u16(out2, 0x032d)
  bugprop_zip_u16(out2, 45)
  bugprop_zip_u16(out2, 0x0800)
  bugprop_zip_u16(out2, 0)
  bugprop_zip_u16(out2, 0)
  bugprop_zip_u16(out2, 0x0021)
  bugprop_zip_u32(out2, @gzip.crc32(b"x"))
  bugprop_zip_u32(out2, 1U)
  bugprop_zip_u32(out2, 1U)
  bugprop_zip_u16(out2, nb_file.length())
  bugprop_zip_u16(out2, 0)
  bugprop_zip_u16(out2, 0)
  bugprop_zip_u16(out2, 0)
  bugprop_zip_u16(out2, 0)
  bugprop_zip_u32(out2, 0x81a40000U)
  bugprop_zip_u32(out2, 10U)
  out2.write_bytesview(nb_file[:])
  let cd_size = out2.to_bytes().length() - cd_start2
  bugprop_zip_u32(out2, 0x06054b50U)
  bugprop_zip_u16(out2, 0)
  bugprop_zip_u16(out2, 0)
  bugprop_zip_u16(out2, 2)
  bugprop_zip_u16(out2, 2)
  bugprop_zip_u32(out2, cd_size.reinterpret_as_uint())
  bugprop_zip_u32(out2, cd_start2.reinterpret_as_uint())
  bugprop_zip_u16(out2, 0)
  let raw_overlap = out2.to_bytes()
  assert_true(
    bugprop_zip_remote_entries(raw_overlap) is Err(@zip.InvalidArchive(_)),
  )
}

///|
test "bug v0.8.5: truncated LFH ZIP64 extra field is rejected instead of skipped" {
  for seed in 0..<16 {
    let mut state = (seed.to_uint64() + 5UL) * 0x9e3779b97f4a7c15UL
    state = bugprop_zip_next(state)
    let payload = bugprop_zip_bytes(1 + bugprop_zip_pick(state, 32), state)
    let sz = payload.length().to_int64()
    let name = "t\{seed.to_string()}.bin"
    let raw = bugprop_zip_build(
      name,
      payload,
      lfh_comp=Some(0xffffffffU),
      lfh_uncomp=Some(0xffffffffU),
      lfh_extra=bugprop_zip_z64_extra(sz, sz),
    )
    let z = @zip.ZipArchive::parse(raw).unwrap()
    let meta = z.find(name).unwrap()
    let entries = bugprop_zip_remote_entries(raw).unwrap()
    let lfh_only = raw[0:30 + @utf8.encode(name).length()]
    assert_true(@zip.parse_lfh_data_offset(entries[0], lfh_only[:]) is Err(_))
    assert_true(
      @zip.extract_from_lfh_window(entries[0], 0L, lfh_only[:]) is Err(_),
    )
    assert_eq(
      meta.data_offset,
      30L + @utf8.encode(name).length().to_int64() + 20L,
    )
  }
}

///|
test "bug v0.8.5: Bit-3 ZIP64 LFH zero placeholders accepted only with data descriptor flag" {
  for seed in 0..<16 {
    let mut state = (seed.to_uint64() + 7UL) * 0x9e3779b97f4a7c15UL
    state = bugprop_zip_next(state)
    let payload = bugprop_zip_bytes(1 + bugprop_zip_pick(state, 32), state)
    let sz = payload.length().to_int64()
    let name = "b\{seed.to_string()}.bin"
    let bit3 = bugprop_zip_build(
      name,
      payload,
      lfh_flags=0x0808,
      cd_flags=0x0808,
      lfh_crc=Some(0U),
      lfh_comp=Some(0xffffffffU),
      lfh_uncomp=Some(0xffffffffU),
      lfh_extra=bugprop_zip_z64_extra(0L, 0L),
    )
    let z = @zip.ZipArchive::parse(bit3).unwrap()
    assert_eq(z.extract(name), Ok(payload))
    let no_bit3 = bugprop_zip_build(
      name,
      payload,
      lfh_flags=0x0800,
      cd_flags=0x0800,
      lfh_crc=Some(0U),
      lfh_comp=Some(0xffffffffU),
      lfh_uncomp=Some(0xffffffffU),
      lfh_extra=bugprop_zip_z64_extra(0L, 0L),
    )
    assert_true(@zip.ZipArchive::parse(no_bit3) is Err(@zip.InvalidArchive(_)))
    let bit3_real = bugprop_zip_build(
      name,
      payload,
      lfh_flags=0x0808,
      cd_flags=0x0808,
      lfh_crc=Some(0U),
      lfh_comp=Some(0xffffffffU),
      lfh_uncomp=Some(0xffffffffU),
      lfh_extra=bugprop_zip_z64_extra(sz, sz),
    )
    assert_eq(
      @zip.ZipArchive::parse(bit3_real).unwrap().extract(name),
      Ok(payload),
    )
  }
}

///|
test "bug PR#24: Windows drive-letter ZIP entry paths are rejected" {
  let letters = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ"
  for seed in 0..<24 {
    let mut state = (seed.to_uint64() + 9UL) * 0x9e3779b97f4a7c15UL
    state = bugprop_zip_next(state)
    let letter = letters[bugprop_zip_pick(state, letters.length())]
      .to_int()
      .to_char()
      .unwrap()
    let rest = if seed % 3 == 0 {
      "foo.txt"
    } else if seed % 3 == 1 {
      "/dir/file.bin"
    } else {
      "\\evil.bin"
    }
    let name = letter.to_string() + ":" + rest
    assert_true(
      @zip.encode_store_zip([@zip.ZipInputEntry::new(name, b"x")])
      is Err(@zip.InvalidPath(_)),
    )
    let raw = bugprop_zip_build(name, b"x")
    assert_true(@zip.ZipArchive::parse(raw) is Err(@zip.InvalidPath(_)))
  }
}

///|
test "bug PR#33: fake EOCD inside ZIP comment is ignored in favor of the real EOCD" {
  for seed in 0..<20 {
    let mut state = (seed.to_uint64() + 11UL) * 0x9e3779b97f4a7c15UL
    state = bugprop_zip_next(state)
    let payload = bugprop_zip_bytes(1 + bugprop_zip_pick(state, 32), state)
    let name = "c\{seed.to_string()}.bin"
    let base = @zip.encode_store_zip([@zip.ZipInputEntry::new(name, payload)]).unwrap()
    let fake = @buffer.Buffer()
    bugprop_zip_u32(fake, 0x06054b50U)
    bugprop_zip_u16(fake, 0)
    bugprop_zip_u16(fake, 0)
    bugprop_zip_u16(fake, 1)
    bugprop_zip_u16(fake, 1)
    state = bugprop_zip_next(state)
    let fake_size = 46 + bugprop_zip_pick(state, 64)
    bugprop_zip_u32(fake, fake_size.reinterpret_as_uint())
    state = bugprop_zip_next(state)
    let fake_offset = if seed % 2 == 0 {
      0
    } else {
      base.length() + 1 + bugprop_zip_pick(state, 100)
    }
    bugprop_zip_u32(fake, fake_offset.reinterpret_as_uint())
    bugprop_zip_u16(fake, 0)
    let comment = b"junk" + fake.to_bytes()
    let with_comment = bugprop_zip_append_comment(base, comment)
    let z = @zip.ZipArchive::parse(with_comment).unwrap()
    assert_eq(z.entries().length(), 1)
    assert_eq(z.extract(name), Ok(payload))
  }
}

///|
test "bug PR#33: ZIP entry paths reject DEL and C1 control characters" {
  for seed in 0..<24 {
    let mut state = (seed.to_uint64() + 13UL) * 0x9e3779b97f4a7c15UL
    state = bugprop_zip_next(state)
    let code = if seed % 2 == 0 {
      127
    } else {
      128 + bugprop_zip_pick(state, 32)
    }
    let ch = code.to_char().unwrap()
    let name = "a" + ch.to_string() + "b.txt"
    assert_true(
      @zip.encode_store_zip([@zip.ZipInputEntry::new(name, b"x")])
      is Err(@zip.InvalidPath(_)),
    )
    let raw = bugprop_zip_build(name, b"x")
    assert_true(@zip.ZipArchive::parse(raw) is Err(@zip.InvalidPath(_)))
  }
}

///|
test "bug PR#33: range-plan rejects data offset mismatch and invalid remote CD plans" {
  for seed in 0..<16 {
    let mut state = (seed.to_uint64() + 15UL) * 0x9e3779b97f4a7c15UL
    state = bugprop_zip_next(state)
    let payload = bugprop_zip_bytes(1 + bugprop_zip_pick(state, 32), state)
    let name = "r\{seed.to_string()}.bin"
    let raw = bugprop_zip_build(name, payload)
    let z = @zip.ZipArchive::parse(raw).unwrap()
    let meta = z.find(name).unwrap()
    let wrong_meta : @zip.ZipEntryMeta = {
      name: meta.name,
      compression_method: meta.compression_method,
      gp_flags: meta.gp_flags,
      crc32: meta.crc32,
      compressed_size: meta.compressed_size,
      uncompressed_size: meta.uncompressed_size,
      local_header_offset: meta.local_header_offset,
      data_offset: meta.data_offset + 1L,
      extra_field_length: meta.extra_field_length,
      mod_time: meta.mod_time,
      mod_date: meta.mod_date,
    }
    let lfh_bytes = raw[0:meta.data_offset.to_int()]
    assert_true(@zip.parse_lfh_data_offset(wrong_meta, lfh_bytes[:]) is Err(_))
    assert_true(@zip.extract_from_lfh_window(wrong_meta, 0L, raw[:]) is Err(_))
    let total = raw.length().to_int64()
    let plan = @zip.parse_remote_eocd(total, 0L, raw[:]).unwrap()
    let cd_start = plan.cd_range.start.to_int()
    let cd_end = (plan.cd_range.end_inclusive + 1L).to_int()
    let cd_bytes = raw[cd_start:cd_end]
    let bad_range : @zip.ZipRemoteDirPlan = {
      total_size: plan.total_size,
      cd_offset: plan.cd_offset,
      cd_size: plan.cd_size,
      cd_upper_bound: plan.cd_upper_bound,
      entry_count: plan.entry_count,
      cd_range: @zip.ByteRange::new(
        plan.cd_range.start + 1L,
        plan.cd_range.end_inclusive,
      ).unwrap(),
      cd_in_tail: plan.cd_in_tail,
    }
    assert_true(
      @zip.parse_remote_central_directory(cd_bytes[:], bad_range)
      is Err(@zip.InvalidArchive(_)),
    )
    let bad_offset : @zip.ZipRemoteDirPlan = {
      total_size: plan.total_size,
      cd_offset: plan.cd_offset + 1L,
      cd_size: plan.cd_size,
      cd_upper_bound: plan.cd_upper_bound,
      entry_count: plan.entry_count,
      cd_range: plan.cd_range,
      cd_in_tail: plan.cd_in_tail,
    }
    assert_true(
      @zip.parse_remote_central_directory(cd_bytes[:], bad_offset)
      is Err(@zip.InvalidArchive(_)),
    )
    let bad_size : @zip.ZipRemoteDirPlan = {
      total_size: plan.total_size,
      cd_offset: plan.cd_offset,
      cd_size: plan.cd_size,
      cd_upper_bound: plan.cd_offset,
      entry_count: plan.entry_count,
      cd_range: plan.cd_range,
      cd_in_tail: plan.cd_in_tail,
    }
    assert_true(
      @zip.parse_remote_central_directory(cd_bytes[:], bad_size)
      is Err(@zip.InvalidArchive(_)),
    )
  }
}
