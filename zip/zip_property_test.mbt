///|
fn zip_prop_next(state : UInt64) -> UInt64 {
  state * 6364136223846793005UL + 1442695040888963407UL
}

///|
fn zip_prop_pick(state : UInt64, n : Int32) -> Int32 {
  ((state >> 33).to_int() % n + n) % n
}

///|
fn zip_prop_bytes(len : Int32, seed : UInt64) -> Bytes {
  let mut state = seed
  Bytes::makei(len, fn(_i) {
    state = zip_prop_next(state)
    ((state >> 33) & 0xffUL).to_int().to_byte()
  })
}

///|
fn zip_prop_u16_le(buf : @buffer.Buffer, v : Int32) -> Unit {
  buf.write_byte((v & 0xff).to_byte())
  buf.write_byte(((v >> 8) & 0xff).to_byte())
}

///|
fn zip_prop_u32_le(buf : @buffer.Buffer, v : UInt32) -> Unit {
  buf.write_byte((v & 0xffU).to_byte())
  buf.write_byte(((v >> 8) & 0xffU).to_byte())
  buf.write_byte(((v >> 16) & 0xffU).to_byte())
  buf.write_byte(((v >> 24) & 0xffU).to_byte())
}

///|
fn zip_prop_u64_le(buf : @buffer.Buffer, v : Int64) -> Unit {
  let u = v.reinterpret_as_uint64()
  for shift in [0, 8, 16, 24, 32, 40, 48, 56] {
    buf.write_byte(((u >> shift) & 0xffUL).to_int().to_byte())
  }
}

///|
fn zip_prop_set(src : Bytes, idx : Int32, value : Byte) -> Bytes {
  let out = @buffer.Buffer()
  out.write_bytesview(src[0:idx][:])
  out.write_byte(value)
  out.write_bytesview(src[idx + 1:][:])
  out.to_bytes()
}

///|
fn zip_prop_flip(src : Bytes, idx : Int32) -> Bytes {
  zip_prop_set(src, idx, (src[idx].to_int() ^ 0x01).to_byte())
}

///|
fn zip_prop_append_comment(zip : Bytes, comment : Bytes) -> Bytes {
  let out = @buffer.Buffer()
  out.write_bytesview(zip[0:zip.length() - 2][:])
  zip_prop_u16_le(out, comment.length())
  out.write_bytesview(comment[:])
  out.to_bytes()
}

///|
fn zip_prop_u64_bytes(v : Int64) -> Bytes {
  let out = @buffer.Buffer()
  zip_prop_u64_le(out, v)
  out.to_bytes()
}

///|
fn zip_prop_extra_field(id : Int32, payload : Bytes) -> Bytes {
  let out = @buffer.Buffer()
  zip_prop_u16_le(out, id)
  zip_prop_u16_le(out, payload.length())
  out.write_bytesview(payload[:])
  out.to_bytes()
}

///|
fn zip_prop_z64_extra(
  uncomp? : Int64,
  comp? : Int64,
  lfh_off? : Int64,
  disk? : UInt32,
) -> Bytes {
  let payload = @buffer.Buffer()
  match uncomp {
    Some(v) => payload.write_bytesview(zip_prop_u64_bytes(v)[:])
    None => ()
  }
  match comp {
    Some(v) => payload.write_bytesview(zip_prop_u64_bytes(v)[:])
    None => ()
  }
  match lfh_off {
    Some(v) => payload.write_bytesview(zip_prop_u64_bytes(v)[:])
    None => ()
  }
  match disk {
    Some(v) => zip_prop_u32_le(payload, v)
    None => ()
  }
  zip_prop_extra_field(0x0001, payload.to_bytes())
}

///|
fn zip_prop_build_single(
  name : String,
  payload : Bytes,
  lfh_method~ : Int32 = 0,
  cd_method~ : Int32 = 0,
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
  cd_disk_start~ : Int32 = 0,
  eocd_disk_num~ : Int32 = 0,
  eocd_cd_disk~ : Int32 = 0,
  eocd_disk_entries~ : Int32? = None,
  eocd_entry_count~ : Int32? = None,
  eocd_cd_size~ : UInt32? = None,
  eocd_cd_offset~ : UInt32? = None,
  eocd_comment~ : Bytes = b"",
  use_zip64_eocd~ : Bool = false,
  z64_rec_size~ : Int64 = 44L,
  z64_gap~ : Bytes = b"",
  z64_disk~ : UInt32 = 0U,
  z64_cd_disk~ : UInt32 = 0U,
  z64_disk_entries~ : Int64 = 1L,
  z64_entry_count~ : Int64 = 1L,
  z64_cd_size~ : Int64? = None,
  z64_cd_offset~ : Int64? = None,
  z64_off_override~ : Int64? = None,
  z64_total_disks~ : UInt32 = 1U,
  z64_disk_start~ : UInt32 = 0U,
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
  // Local File Header
  zip_prop_u32_le(out, 0x04034b50U)
  zip_prop_u16_le(out, 45)
  zip_prop_u16_le(out, lfh_flags)
  zip_prop_u16_le(out, lfh_method)
  zip_prop_u16_le(out, 0)
  zip_prop_u16_le(out, 0x0021)
  zip_prop_u32_le(out, lcrc)
  zip_prop_u32_le(out, lc)
  zip_prop_u32_le(out, lu)
  zip_prop_u16_le(out, nb.length())
  zip_prop_u16_le(out, lfh_extra.length())
  out.write_bytesview(nb[:])
  out.write_bytesview(lfh_extra[:])
  out.write_bytesview(payload[:])
  let cd_offset_i64 = (30 + nb.length() + lfh_extra.length() + payload.length()).to_int64()
  // Central Directory File Header
  zip_prop_u32_le(out, 0x02014b50U)
  zip_prop_u16_le(out, 0x032d)
  zip_prop_u16_le(out, 45)
  zip_prop_u16_le(out, cd_flags)
  zip_prop_u16_le(out, cd_method)
  zip_prop_u16_le(out, 0)
  zip_prop_u16_le(out, 0x0021)
  zip_prop_u32_le(out, ccrc)
  zip_prop_u32_le(out, cc)
  zip_prop_u32_le(out, cu)
  zip_prop_u16_le(out, nb.length())
  zip_prop_u16_le(out, cd_extra.length())
  zip_prop_u16_le(out, 0)
  zip_prop_u16_le(out, cd_disk_start)
  zip_prop_u16_le(out, 0)
  zip_prop_u32_le(out, 0x81a40000U)
  zip_prop_u32_le(out, cd_lfh)
  out.write_bytesview(nb[:])
  out.write_bytesview(cd_extra[:])
  let cd_size_i64 = (46 + nb.length() + cd_extra.length()).to_int64()
  if use_zip64_eocd {
    let z64_off = cd_offset_i64 + cd_size_i64
    zip_prop_u32_le(out, 0x06064b50U)
    zip_prop_u64_le(out, z64_rec_size)
    zip_prop_u16_le(out, 0x032d)
    zip_prop_u16_le(out, 45)
    zip_prop_u32_le(out, z64_disk)
    zip_prop_u32_le(out, z64_cd_disk)
    zip_prop_u64_le(out, z64_disk_entries)
    zip_prop_u64_le(out, z64_entry_count)
    zip_prop_u64_le(
      out,
      match z64_cd_size {
        Some(v) => v
        None => cd_size_i64
      },
    )
    zip_prop_u64_le(
      out,
      match z64_cd_offset {
        Some(v) => v
        None => cd_offset_i64
      },
    )
    out.write_bytesview(z64_gap[:])
    zip_prop_u32_le(out, 0x07064b50U)
    zip_prop_u32_le(out, z64_disk_start)
    zip_prop_u64_le(
      out,
      match z64_off_override {
        Some(v) => v
        None => z64_off
      },
    )
    zip_prop_u32_le(out, z64_total_disks)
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
  zip_prop_u32_le(out, 0x06054b50U)
  zip_prop_u16_le(out, eocd_disk_num)
  zip_prop_u16_le(out, eocd_cd_disk)
  zip_prop_u16_le(out, disk_entries)
  zip_prop_u16_le(out, entry_count)
  zip_prop_u32_le(out, eocd_cd_size_u32)
  zip_prop_u32_le(out, eocd_cd_offset_u32)
  zip_prop_u16_le(out, eocd_comment.length())
  out.write_bytesview(eocd_comment[:])
  out.to_bytes()
}

///|
fn zip_prop_remote_extract(
  raw : Bytes,
  name : String,
) -> Result[Bytes, @zip.ZipError] {
  let total = raw.length().to_int64()
  let plan = match @zip.parse_remote_eocd(total, 0L, raw[:]) {
    Ok(p) => p
    Err(e) => return Err(e)
  }
  let cd_start = plan.cd_range.start.to_int()
  let cd_end = (plan.cd_range.end_inclusive + 1L).to_int()
  let entries = match
    @zip.parse_remote_central_directory(raw[cd_start:cd_end], plan) {
    Ok(es) => es
    Err(e) => return Err(e)
  }
  for e in entries {
    if e.name == name {
      return match
        @zip.extract_from_lfh_window(e, 0L, raw[:], cd_offset=plan.cd_offset) {
        Ok((b, _)) => Ok(b)
        Err(err) => Err(err)
      }
    }
  }
  Err(@zip.InvalidPath("missing \{name}"))
}

///|
fn zip_prop_assert_parity(
  raw : Bytes,
  name : String,
  expected : Bytes,
) -> Unit raise {
  let z = @zip.ZipArchive::parse(raw).unwrap()
  assert_eq(z.extract(name), Ok(expected))
  assert_eq(z.extract_view(name).unwrap().to_owned(), expected)
  assert_eq(z.find(name).unwrap().name, name)
  assert_eq(zip_prop_remote_extract(raw, name), Ok(expected))
}

///|
test "zip property: random STORE archives round-trip metadata, extraction, and range slices" {
  let name_pool = [
    "a.txt", "dir/file.bin", "目录/文件.txt", "a b/c:d.bin", "deep/nested/path/leaf.dat",
    "x", "file-with-dots.v1.2.3",
  ]
  for seed in 0..<16 {
    let mut state = (seed.to_uint64() + 1UL) * 0x9e3779b97f4a7c15UL
    state = zip_prop_next(state)
    let count = 1 + zip_prop_pick(state, 5)
    let entries : Array[@zip.ZipInputEntry] = []
    let payloads : Array[Bytes] = []
    for i in 0..<count {
      state = zip_prop_next(state)
      let len = if i == 0 && seed % 4 == 0 {
        0
      } else {
        zip_prop_pick(state, 220)
      }
      state = zip_prop_next(state)
      let payload = zip_prop_bytes(len, state ^ 0x123456789abcdefUL)
      state = zip_prop_next(state)
      let name = name_pool[zip_prop_pick(state, name_pool.length())] +
        "-\{seed.to_string()}-\{i.to_string()}"
      state = zip_prop_next(state)
      let mod_time = (state & 0xffffUL).to_int().reinterpret_as_uint()
      state = zip_prop_next(state)
      let mod_date = (state & 0xffffUL).to_int().reinterpret_as_uint()
      entries.push(@zip.ZipInputEntry::new(name, payload, mod_time~, mod_date~))
      payloads.push(payload)
    }
    let raw = @zip.encode_store_zip(entries).unwrap()
    let z = @zip.ZipArchive::parse(raw).unwrap()
    let metas = z.entries()
    assert_eq(metas.length(), count)
    for i in 0..<count {
      let meta = metas[i]
      let payload = payloads[i]
      assert_eq(meta.name, entries[i].name)
      assert_eq(meta.compression_method, 0)
      assert_eq(meta.gp_flags, 0x0800)
      assert_eq(meta.extra_field_length, 0)
      assert_eq(meta.compressed_size, payload.length().to_int64())
      assert_eq(meta.uncompressed_size, payload.length().to_int64())
      assert_eq(meta.crc32, @gzip.crc32(payload))
      assert_eq(
        meta.data_offset,
        meta.local_header_offset +
        30L +
        @utf8.encode(meta.name).length().to_int64(),
      )
      assert_eq(z.extract(meta.name), Ok(payload))
      assert_eq(z.extract_view(meta.name).unwrap().to_owned(), payload)
      assert_eq(zip_prop_remote_extract(raw, meta.name), Ok(payload))
      // Random in-bounds range slices match payload slices.
      state = zip_prop_next(state)
      let off = if payload.length() == 0 {
        0
      } else {
        zip_prop_pick(state, payload.length())
      }
      state = zip_prop_next(state)
      let max_len = payload.length() - off
      let take = if max_len == 0 {
        0
      } else {
        zip_prop_pick(state, max_len + 1)
      }
      assert_eq(
        z.read_range(meta.name, off.to_int64(), take.to_int64()),
        Ok(payload[off:off + take].to_owned()),
      )
      assert_eq(
        z
        .read_range_view(meta.name, off.to_int64(), take.to_int64())
        .unwrap()
        .to_owned(),
        payload[off:off + take].to_owned(),
      )
      // Out-of-bounds ranges fail closed.
      assert_true(
        z.read_range(meta.name, -1L, 1L) is Err(@zip.TruncatedEntry(_)),
      )
      assert_true(
        z.read_range(meta.name, 0L, -1L) is Err(@zip.TruncatedEntry(_)),
      )
      assert_true(
        z.read_range(meta.name, payload.length().to_int64() + 1L, 0L)
        is Err(@zip.TruncatedEntry(_)),
      )
      assert_true(
        z.read_range(meta.name, 0L, payload.length().to_int64() + 1L)
        is Err(@zip.TruncatedEntry(_)),
      )
      // max_output_bytes exact vs one less; negative means unlimited.
      assert_eq(
        z.extract(meta.name, max_output_bytes=payload.length()),
        Ok(payload),
      )
      if payload.length() > 0 {
        assert_true(
          z.extract(meta.name, max_output_bytes=payload.length() - 1)
          is Err(@zip.DecompressError(@gzip.LimitExceeded(_))),
        )
      }
      assert_eq(z.extract(meta.name, max_output_bytes=-1), Ok(payload))
    }
    // Duplicate names are rejected by encode_store_zip.
    if count > 0 {
      assert_true(
        @zip.encode_store_zip([
          @zip.ZipInputEntry::new(entries[0].name, b"a"),
          @zip.ZipInputEntry::new(entries[0].name, b"b"),
        ])
        is Err(@zip.InvalidPath(_)),
      )
    }
  }
  // Empty archive and directory entries via raw builder.
  let empty = @zip.encode_store_zip([]).unwrap()
  let ez = @zip.ZipArchive::parse(empty).unwrap()
  assert_eq(ez.entries().length(), 0)
  let dir_raw = zip_test_build_raw_store_zip([("dir/", b"")])
  let dz = @zip.ZipArchive::parse(dir_raw).unwrap()
  assert_eq(dz.entries().length(), 1)
  assert_eq(dz.extract("dir/"), Ok(b""))
  let dir_data_raw = zip_test_build_raw_store_zip([("dir/", b"x")])
  assert_true(@zip.ZipArchive::parse(dir_data_raw) is Err(@zip.InvalidPath(_)))
}

///|
test "zip property: random DEFLATE archives round-trip and reject trailing/CRC/size mismatches" {
  for seed in 0..<12 {
    let mut state = (seed.to_uint64() + 3UL) * 0xbf58476d1ce4e5b9UL
    state = zip_prop_next(state)
    let len = zip_prop_pick(state, 600)
    let plain = zip_prop_bytes(len, state ^ 0x7777777777777777UL)
    let level = [0, 1, 6, 9][seed % 4]
    let deflated = @gzip.deflate_raw(plain, level~)
    let name = "deflate-\{seed.to_string()}.bin"
    let raw = zip_fuzz_build_deflate_zip(name, plain, deflated)
    let z = @zip.ZipArchive::parse(raw).unwrap()
    assert_eq(z.extract(name), Ok(plain))
    assert_eq(z.extract_view(name).unwrap().to_owned(), plain)
    assert_true(z.read_range(name, 0L, 1L) is Err(@zip.UnsupportedMethod(8)))
    assert_eq(z.extract(name, max_output_bytes=plain.length()), Ok(plain))
    if plain.length() > 0 {
      assert_true(
        z.extract(name, max_output_bytes=plain.length() - 1)
        is Err(@zip.DecompressError(@gzip.LimitExceeded(_))),
      )
    }
    assert_eq(z.extract(name, max_output_bytes=-1), Ok(plain))
    assert_eq(zip_prop_remote_extract(raw, name), Ok(plain))
    // Trailing bytes inside the compressed entry are rejected.
    let trailing = deflated + b"TRAILING"
    let trailing_raw = zip_fuzz_build_deflate_zip(
      name,
      plain,
      trailing,
      lfh_comp=Some(trailing.length().reinterpret_as_uint()),
      cd_comp=Some(trailing.length().reinterpret_as_uint()),
    )
    let tz = @zip.ZipArchive::parse(trailing_raw).unwrap()
    assert_true(tz.extract(name) is Err(@zip.InvalidArchive(_)))
    // CRC mismatch is caught at extract time.
    let bad_crc_raw = zip_fuzz_build_deflate_zip(
      name,
      plain,
      deflated,
      lfh_crc=Some(@gzip.crc32(plain) ^ 1U),
      cd_crc=Some(@gzip.crc32(plain) ^ 1U),
    )
    let cz = @zip.ZipArchive::parse(bad_crc_raw).unwrap()
    assert_true(cz.extract(name) is Err(@zip.ChecksumMismatch(_)))
    // Uncompressed size mismatch is caught at extract time.
    let bad_size_raw = zip_fuzz_build_deflate_zip(
      name,
      plain,
      deflated,
      lfh_uncomp=Some((plain.length() + 1).reinterpret_as_uint()),
      cd_uncomp=Some((plain.length() + 1).reinterpret_as_uint()),
    )
    let sz = @zip.ZipArchive::parse(bad_size_raw).unwrap()
    assert_true(sz.extract(name) is Err(@zip.TruncatedEntry(_)))
    // Bit-3 data descriptor with zero LFH CRC/sizes and real CDFH values.
    let bit3_raw = zip_fuzz_build_deflate_zip(
      name,
      plain,
      deflated,
      lfh_flags=0x0808,
      cd_flags=0x0808,
      lfh_crc=Some(0U),
      lfh_comp=Some(0U),
      lfh_uncomp=Some(0U),
    )
    let b3z = @zip.ZipArchive::parse(bit3_raw).unwrap()
    assert_eq(b3z.extract(name), Ok(plain))
    assert_eq(zip_prop_remote_extract(bit3_raw, name), Ok(plain))
    // LFH/CDFH flag, method, and size mismatches fail closed.
    let bad_flag = zip_fuzz_build_deflate_zip(
      name,
      plain,
      deflated,
      lfh_flags=0x0800,
      cd_flags=0x0808,
    )
    assert_true(@zip.ZipArchive::parse(bad_flag) is Err(@zip.InvalidArchive(_)))
    let bad_method = zip_fuzz_build_deflate_zip(
      name,
      plain,
      deflated,
      lfh_flags=0x0800,
      cd_flags=0x0800,
    )
    let bad_method_raw = zip_prop_set(bad_method, 8, b'\x09')
    assert_true(
      @zip.ZipArchive::parse(bad_method_raw) is Err(@zip.InvalidArchive(_)),
    )
    // Encrypted flag rejected in both LFH and CDFH.
    let enc_raw = zip_prop_build_single(
      name,
      plain,
      lfh_flags=0x0801,
      cd_flags=0x0801,
    )
    assert_true(@zip.ZipArchive::parse(enc_raw) is Err(@zip.InvalidArchive(_)))
    // Unsupported compression method: local parse accepts, extract rejects; remote rejects at parse.
    let method_raw = zip_prop_build_single(
      name,
      plain,
      lfh_method=93,
      cd_method=93,
    )
    let mz = @zip.ZipArchive::parse(method_raw).unwrap()
    assert_true(mz.extract(name) is Err(@zip.UnsupportedMethod(93)))
    assert_true(
      zip_prop_remote_extract(method_raw, name)
      is Err(@zip.UnsupportedMethod(93)),
    )
  }
}

///|
test "zip property: random bytes and mutations never panic and local/remote agree" {
  for len in [0, 1, 2, 4, 21, 22, 23, 46, 64, 128, 256] {
    let raw = zip_prop_bytes(
      len,
      (len.to_uint64() + 7UL) * 0x94d049bb133111ebUL,
    )
    assert_true(@zip.ZipArchive::parse(raw) is Err(_))
  }
  let store_raw = @zip.encode_store_zip([
    @zip.ZipInputEntry::new("a.txt", b"alpha-payload"),
    @zip.ZipInputEntry::new("dir/b.bin", zip_prop_bytes(64, 42UL)),
  ]).unwrap()
  let plain = zip_prop_bytes(120, 99UL)
  let deflated = @gzip.deflate_raw(plain, level=6)
  let deflate_raw = zip_fuzz_build_deflate_zip("d.bin", plain, deflated)
  let zip64_raw = zdiff_build_archive("z64.bin", plain, use_zip64_eocd=true)
  for raw in [store_raw, deflate_raw, zip64_raw] {
    // Truncation at every byte boundary fails closed.
    for cut in 0..<raw.length() {
      assert_true(@zip.ZipArchive::parse(raw[0:cut]) is Err(_))
    }
    // Delete/insert/duplicate mutations never panic; local success implies remote success.
    for i in 0..<raw.length() {
      let deleted = raw[0:i].to_owned() + raw[i + 1:raw.length()].to_owned()
      let inserted = raw[0:i].to_owned() +
        b"\x00" +
        raw[i:raw.length()].to_owned()
      let doubled = raw[0:i].to_owned() +
        raw[i:i + 1].to_owned() +
        raw[i:raw.length()].to_owned()
      for mutated in [deleted, inserted, doubled] {
        match @zip.ZipArchive::parse(mutated) {
          Ok(z) =>
            for meta in z.entries() {
              match z.extract(meta.name) {
                Ok(payload) =>
                  assert_eq(
                    zip_prop_remote_extract(mutated, meta.name),
                    Ok(payload),
                  )
                Err(_) => ()
              }
            }
          Err(_) => ()
        }
        // Remote tail probe never panics for any tail window size.
        let total = mutated.length().to_int64()
        for tail_bytes in [22L, 40L, 100L, total] {
          match @zip.plan_tail_probe(total, tail_bytes~) {
            Ok(range) => {
              let start = range.start.to_int()
              let end = (range.end_inclusive + 1L).to_int()
              match
                @zip.parse_remote_eocd(total, range.start, mutated[start:end]) {
                Ok(plan) => {
                  assert_true(plan.cd_offset >= 0L)
                  assert_true(plan.cd_size > 0L)
                  assert_true(
                    plan.cd_offset + plan.cd_size <= plan.cd_upper_bound,
                  )
                  assert_true(plan.cd_range.start == plan.cd_offset)
                  assert_true(
                    plan.cd_range.end_inclusive ==
                    plan.cd_offset + plan.cd_size - 1L,
                  )
                }
                Err(_) => ()
              }
            }
            Err(_) => ()
          }
        }
      }
    }
  }
  // Single-byte mutations of STORE/DEFLATE/ZIP64 archives never panic.
  for raw in [store_raw, deflate_raw, zip64_raw] {
    for i in 0..<raw.length() {
      for
        mutated in [
          zip_prop_flip(raw, i),
          zip_prop_set(raw, i, b'\x00'),
          zip_prop_set(raw, i, b'\xff'),
        ] {
        match @zip.ZipArchive::parse(mutated) {
          Ok(z) =>
            for meta in z.entries() {
              ignore(z.extract(meta.name))
              ignore(z.read_range(meta.name, 0L, 1L))
            }
          Err(_) => ()
        }
        let total = mutated.length().to_int64()
        match @zip.parse_remote_eocd(total, 0L, mutated[:]) {
          Ok(plan) => {
            let cs = plan.cd_range.start.to_int()
            let ce = (plan.cd_range.end_inclusive + 1L).to_int()
            if cs >= 0 && ce <= mutated.length() && cs <= ce {
              match @zip.parse_remote_central_directory(mutated[cs:ce], plan) {
                Ok(entries) =>
                  for e in entries {
                    ignore(
                      @zip.extract_from_lfh_window(
                        e,
                        0L,
                        mutated[:],
                        cd_offset=plan.cd_offset,
                      ),
                    )
                    ignore(
                      @zip.plan_entry_fetch(e, total, cd_offset=plan.cd_offset),
                    )
                    ignore(@zip.plan_lfh_header_probe(e, total))
                  }
                Err(_) => ()
              }
            }
          }
          Err(_) => ()
        }
      }
    }
  }
}

///|
test "zip property: ZIP64 EOCD extensible data, non-sentinel agreement, and multi-disk/high-bit rejection" {
  let payload = zip_prop_bytes(257, 0x7777777777777777UL)
  // Extensible data sector: z64_rec_size=48 with 4-byte gap accepted.
  let ext_raw = zip_prop_build_single(
    "z64.bin",
    payload,
    use_zip64_eocd=true,
    z64_rec_size=48L,
    z64_gap=b"\xaa\xbb\xcc\xdd",
  )
  zip_prop_assert_parity(ext_raw, "z64.bin", payload)
  // Record size mismatch with gap rejected.
  let bad_gap = zip_prop_build_single(
    "z64.bin",
    payload,
    use_zip64_eocd=true,
    z64_rec_size=44L,
    z64_gap=b"\xaa\xbb\xcc\xdd",
  )
  assert_true(@zip.ZipArchive::parse(bad_gap) is Err(@zip.InvalidArchive(_)))
  assert_true(
    zip_prop_remote_extract(bad_gap, "z64.bin") is Err(@zip.InvalidArchive(_)),
  )
  let bad_size = zip_prop_build_single(
    "z64.bin",
    payload,
    use_zip64_eocd=true,
    z64_rec_size=43L,
  )
  assert_true(@zip.ZipArchive::parse(bad_size) is Err(@zip.InvalidArchive(_)))
  // Non-sentinel EOCD fields matching ZIP64 EOCD are accepted.
  let cd_offset = (30 + "z64.bin".length() + payload.length()).to_int64()
  let cd_size = (46 + "z64.bin".length()).to_int64()
  let agree = zip_prop_build_single(
    "z64.bin",
    payload,
    use_zip64_eocd=true,
    eocd_disk_num=0,
    eocd_cd_disk=0,
    eocd_disk_entries=Some(1),
    eocd_entry_count=Some(1),
    eocd_cd_size=Some(cd_size.to_int().reinterpret_as_uint()),
    eocd_cd_offset=Some(cd_offset.to_int().reinterpret_as_uint()),
  )
  zip_prop_assert_parity(agree, "z64.bin", payload)
  // Non-sentinel disagreement matrix rejected by local and remote.
  let disagree_cases = [
    zip_prop_build_single(
      "z64.bin",
      payload,
      use_zip64_eocd=true,
      eocd_disk_entries=Some(2),
      eocd_entry_count=Some(2),
    ),
    zip_prop_build_single(
      "z64.bin",
      payload,
      use_zip64_eocd=true,
      eocd_disk_entries=Some(2),
      eocd_entry_count=Some(1),
    ),
    zip_prop_build_single(
      "z64.bin",
      payload,
      use_zip64_eocd=true,
      eocd_disk_entries=Some(1),
      eocd_entry_count=Some(2),
    ),
    zip_prop_build_single(
      "z64.bin",
      payload,
      use_zip64_eocd=true,
      eocd_cd_size=Some((cd_size + 1L).to_int().reinterpret_as_uint()),
    ),
    zip_prop_build_single(
      "z64.bin",
      payload,
      use_zip64_eocd=true,
      eocd_cd_offset=Some((cd_offset + 1L).to_int().reinterpret_as_uint()),
    ),
    zip_prop_build_single(
      "z64.bin",
      payload,
      use_zip64_eocd=true,
      eocd_disk_num=1,
    ),
    zip_prop_build_single(
      "z64.bin",
      payload,
      use_zip64_eocd=true,
      eocd_cd_disk=1,
    ),
  ]
  for raw in disagree_cases {
    assert_true(@zip.ZipArchive::parse(raw) is Err(@zip.InvalidArchive(_)))
    assert_true(
      zip_prop_remote_extract(raw, "z64.bin") is Err(@zip.InvalidArchive(_)),
    )
  }
  // Multi-disk ZIP64 fields rejected.
  let multi_cases = [
    zip_prop_build_single("z64.bin", payload, use_zip64_eocd=true, z64_disk=1U),
    zip_prop_build_single(
      "z64.bin",
      payload,
      use_zip64_eocd=true,
      z64_cd_disk=1U,
    ),
    zip_prop_build_single(
      "z64.bin",
      payload,
      use_zip64_eocd=true,
      z64_disk_entries=2L,
      z64_entry_count=1L,
    ),
    zip_prop_build_single(
      "z64.bin",
      payload,
      use_zip64_eocd=true,
      z64_disk_start=1U,
    ),
    zip_prop_build_single(
      "z64.bin",
      payload,
      use_zip64_eocd=true,
      z64_total_disks=2U,
    ),
  ]
  for raw in multi_cases {
    assert_true(@zip.ZipArchive::parse(raw) is Err(@zip.InvalidArchive(_)))
    assert_true(
      zip_prop_remote_extract(raw, "z64.bin") is Err(@zip.InvalidArchive(_)),
    )
  }
  // High-bit u64 fields rejected without panic.
  let high_bit = -9223372036854775807L - 1L
  let high_cases = [
    zip_prop_build_single(
      "z64.bin",
      payload,
      use_zip64_eocd=true,
      z64_cd_size=Some(high_bit),
    ),
    zip_prop_build_single(
      "z64.bin",
      payload,
      use_zip64_eocd=true,
      z64_cd_offset=Some(high_bit),
    ),
    zip_prop_build_single(
      "z64.bin",
      payload,
      use_zip64_eocd=true,
      z64_entry_count=high_bit,
    ),
    zip_prop_build_single(
      "z64.bin",
      payload,
      use_zip64_eocd=true,
      z64_disk_entries=high_bit,
    ),
    zip_prop_build_single(
      "z64.bin",
      payload,
      use_zip64_eocd=true,
      z64_rec_size=high_bit,
    ),
    zip_prop_build_single(
      "z64.bin",
      payload,
      use_zip64_eocd=true,
      z64_off_override=Some(high_bit),
    ),
    zip_prop_build_single(
      "z64.bin",
      payload,
      use_zip64_eocd=true,
      z64_cd_size=Some(-1L),
    ),
    zip_prop_build_single(
      "z64.bin",
      payload,
      use_zip64_eocd=true,
      z64_cd_offset=Some(-1L),
    ),
  ]
  for raw in high_cases {
    assert_true(@zip.ZipArchive::parse(raw) is Err(@zip.InvalidArchive(_)))
    assert_true(
      zip_prop_remote_extract(raw, "z64.bin") is Err(@zip.InvalidArchive(_)),
    )
  }
  // z64_off boundary matrix.
  let z64_off = cd_offset + cd_size
  let loc_pos = z64_off + 56L
  let off_ok = zip_prop_build_single(
    "z64.bin",
    payload,
    use_zip64_eocd=true,
    z64_off_override=Some(z64_off),
  )
  zip_prop_assert_parity(off_ok, "z64.bin", payload)
  let off_too_far = zip_prop_build_single(
    "z64.bin",
    payload,
    use_zip64_eocd=true,
    z64_off_override=Some(loc_pos - 55L),
  )
  assert_true(
    @zip.ZipArchive::parse(off_too_far) is Err(@zip.InvalidArchive(_)),
  )
  let off_wrong_sig = zip_prop_build_single(
    "z64.bin",
    payload,
    use_zip64_eocd=true,
    z64_off_override=Some(z64_off - 1L),
  )
  assert_true(
    @zip.ZipArchive::parse(off_wrong_sig) is Err(@zip.InvalidArchive(_)),
  )
  let off_into_cd = zip_prop_build_single(
    "z64.bin",
    payload,
    use_zip64_eocd=true,
    z64_off_override=Some(cd_offset),
  )
  assert_true(
    @zip.ZipArchive::parse(off_into_cd) is Err(@zip.InvalidArchive(_)),
  )
}

///|
test "zip property: ZIP64 extra-field sentinel combinations and truncation matrix" {
  let payload = zip_prop_bytes(37, 0x1111111111111111UL)
  let name = "z64-extra.bin"
  let sz = payload.length().to_int64()
  let sentinel = 0xffffffffU
  // CDFH sentinel combinations (LFH keeps actual sizes).
  let combos : Array[(UInt32?, UInt32?, UInt32?, Int32, Bytes)] = [
    (Some(sentinel), None, None, 0, zip_prop_z64_extra(uncomp=sz)),
    (None, Some(sentinel), None, 0, zip_prop_z64_extra(comp=sz)),
    (
      Some(sentinel),
      Some(sentinel),
      None,
      0,
      zip_prop_z64_extra(uncomp=sz, comp=sz),
    ),
    (
      Some(sentinel),
      None,
      Some(sentinel),
      0,
      zip_prop_z64_extra(uncomp=sz, lfh_off=0L),
    ),
    (
      None,
      Some(sentinel),
      Some(sentinel),
      0,
      zip_prop_z64_extra(comp=sz, lfh_off=0L),
    ),
    (
      Some(sentinel),
      Some(sentinel),
      Some(sentinel),
      0,
      zip_prop_z64_extra(uncomp=sz, comp=sz, lfh_off=0L),
    ),
    (None, None, None, 0xffff, zip_prop_z64_extra(disk=0U)),
    (Some(sentinel), None, None, 0xffff, zip_prop_z64_extra(uncomp=sz, disk=0U)),
    (
      Some(sentinel),
      Some(sentinel),
      Some(sentinel),
      0xffff,
      zip_prop_z64_extra(uncomp=sz, comp=sz, lfh_off=0L, disk=0U),
    ),
  ]
  for combo in combos {
    let (cu, cc, cl, disk, extra) = combo
    let raw = zip_prop_build_single(
      name,
      payload,
      cd_uncomp=cu,
      cd_comp=cc,
      cd_lfh_offset=cl,
      cd_disk_start=disk,
      cd_extra=extra,
    )
    zip_prop_assert_parity(raw, name, payload)
  }
  // Unknown extra field before 0x0001 is skipped; multiple 0x0001 fields use the first.
  let unknown = zip_prop_extra_field(0x9999, b"\x01\x02\x03\x04")
  let good_extra = zip_prop_z64_extra(uncomp=sz, comp=sz)
  let with_unknown = zip_prop_build_single(
    name,
    payload,
    cd_uncomp=Some(sentinel),
    cd_comp=Some(sentinel),
    cd_extra=unknown + good_extra,
  )
  zip_prop_assert_parity(with_unknown, name, payload)
  let first_wins = zip_prop_build_single(
    name,
    payload,
    cd_uncomp=Some(sentinel),
    cd_comp=Some(sentinel),
    cd_extra=good_extra + zip_prop_extra_field(0x0001, b"\xff\xff"),
  )
  zip_prop_assert_parity(first_wins, name, payload)
  let first_bad = zip_prop_build_single(
    name,
    payload,
    cd_uncomp=Some(sentinel),
    cd_comp=Some(sentinel),
    cd_extra=zip_prop_extra_field(0x0001, b"\xff\xff") + good_extra,
  )
  assert_true(@zip.ZipArchive::parse(first_bad) is Err(@zip.InvalidArchive(_)))
  // Truncated/oversized extra fields fail closed.
  let trunc_cases = [
    zip_prop_build_single(
      name,
      payload,
      cd_uncomp=Some(sentinel),
      cd_extra=zip_prop_extra_field(0x0001, b"\x01\x02\x03\x04"),
    ),
    zip_prop_build_single(
      name,
      payload,
      cd_lfh_offset=Some(sentinel),
      cd_extra=zip_prop_extra_field(0x0001, b"\x01\x02\x03\x04"),
    ),
    zip_prop_build_single(
      name,
      payload,
      cd_disk_start=0xffff,
      cd_extra=zip_prop_extra_field(0x0001, b""),
    ),
    zip_prop_build_single(
      name,
      payload,
      cd_uncomp=Some(sentinel),
      cd_extra=b"PK",
    ),
    zip_prop_build_single(
      name,
      payload,
      cd_uncomp=Some(sentinel),
      cd_extra=zip_prop_extra_field(0x9999, b"\x01\x02") + b"\x01\x00\xff\xff",
    ),
  ]
  for raw in trunc_cases {
    assert_true(@zip.ZipArchive::parse(raw) is Err(@zip.InvalidArchive(_)))
    assert_true(
      zip_prop_remote_extract(raw, name) is Err(@zip.InvalidArchive(_)),
    )
  }
  // LFH ZIP64 extra ordering/unknown extras and one-sentinel cases.
  let lfh_unknown = zip_prop_build_single(
    name,
    payload,
    lfh_comp=Some(sentinel),
    lfh_uncomp=Some(sentinel),
    lfh_extra=unknown + good_extra,
  )
  zip_prop_assert_parity(lfh_unknown, name, payload)
  let lfh_trailing = zip_prop_build_single(
    name,
    payload,
    lfh_comp=Some(sentinel),
    lfh_uncomp=Some(sentinel),
    lfh_extra=good_extra + b"\xaa\xbb\xcc\xdd",
  )
  zip_prop_assert_parity(lfh_trailing, name, payload)
  let lfh_field24 = zip_prop_build_single(
    name,
    payload,
    lfh_comp=Some(sentinel),
    lfh_uncomp=Some(sentinel),
    lfh_extra=zip_prop_extra_field(
      0x0001,
      zip_prop_u64_bytes(sz) +
      zip_prop_u64_bytes(sz) +
      b"\x00\x00\x00\x00\x00\x00\x00\x00",
    ),
  )
  zip_prop_assert_parity(lfh_field24, name, payload)
  let lfh_short = zip_prop_build_single(
    name,
    payload,
    lfh_comp=Some(sentinel),
    lfh_uncomp=Some(sentinel),
    lfh_extra=zip_prop_extra_field(0x0001, zip_prop_u64_bytes(sz)),
  )
  assert_true(@zip.ZipArchive::parse(lfh_short) is Err(@zip.InvalidArchive(_)))
  let lfh_only_comp = zip_prop_build_single(
    name,
    payload,
    lfh_comp=Some(sentinel),
    lfh_extra=good_extra,
  )
  zip_prop_assert_parity(lfh_only_comp, name, payload)
  let lfh_only_uncomp = zip_prop_build_single(
    name,
    payload,
    lfh_uncomp=Some(sentinel),
    lfh_extra=good_extra,
  )
  zip_prop_assert_parity(lfh_only_uncomp, name, payload)
  let lfh_mismatch = zip_prop_build_single(
    name,
    payload,
    lfh_comp=Some(sentinel),
    lfh_extra=zip_prop_z64_extra(uncomp=sz, comp=sz + 1L),
  )
  assert_true(
    @zip.ZipArchive::parse(lfh_mismatch) is Err(@zip.InvalidArchive(_)),
  )
  // Bit-3 ZIP64 LFH placeholder matrix.
  let bit3_cases : Array[(Int64, Int64, Bool)] = [
    (0L, sz, true),
    (sz, 0L, true),
    (0L, 0L, true),
    (0L, sz + 1L, false),
    (sz + 1L, 0L, false),
  ]
  for c in bit3_cases {
    let (zu, zc, ok) = c
    let raw = zip_prop_build_single(
      name,
      payload,
      lfh_flags=0x0808,
      cd_flags=0x0808,
      lfh_crc=Some(0U),
      lfh_comp=Some(sentinel),
      lfh_uncomp=Some(sentinel),
      lfh_extra=zip_prop_z64_extra(uncomp=zu, comp=zc),
    )
    if ok {
      zip_prop_assert_parity(raw, name, payload)
    } else {
      assert_true(@zip.ZipArchive::parse(raw) is Err(@zip.InvalidArchive(_)))
      assert_true(
        zip_prop_remote_extract(raw, name) is Err(@zip.InvalidArchive(_)),
      )
    }
  }
  // Bit-3 clear: only exact match accepted; (0,0) rejected.
  let bit3_clear_ok = zip_prop_build_single(
    name,
    payload,
    lfh_comp=Some(sentinel),
    lfh_uncomp=Some(sentinel),
    lfh_extra=good_extra,
  )
  zip_prop_assert_parity(bit3_clear_ok, name, payload)
  let bit3_clear_zero = zip_prop_build_single(
    name,
    payload,
    lfh_comp=Some(sentinel),
    lfh_uncomp=Some(sentinel),
    lfh_extra=zip_prop_z64_extra(uncomp=0L, comp=0L),
  )
  assert_true(
    @zip.ZipArchive::parse(bit3_clear_zero) is Err(@zip.InvalidArchive(_)),
  )
}

///|
test "zip property: remote plan validation, store member range bounds, and LFH extra slack retry" {
  // plan_store_member_range rejects offsets inside LFH filename/extra.
  let payload = b"0123456789abcdef"
  let raw = @zip.encode_store_zip([
    @zip.ZipInputEntry::new("archive/item.bin", payload),
  ]).unwrap()
  let z = @zip.ZipArchive::parse(raw).unwrap()
  let entry = z.entries()[0]
  let name_len = @utf8.encode(entry.name).length().to_int64()
  let cd_offset = raw.length().to_int64() - 22L
  assert_eq(
    @zip.plan_store_member_range(
      entry,
      entry.local_header_offset + 30L + name_len,
      0L,
      payload.length().to_int64(),
      cd_offset~,
    ),
    Ok(
      @zip.ByteRange::new(
        entry.data_offset,
        entry.data_offset + payload.length().to_int64() - 1L,
      ).unwrap(),
    ),
  )
  assert_true(
    @zip.plan_store_member_range(
      entry,
      entry.local_header_offset + 30L,
      0L,
      payload.length().to_int64(),
      cd_offset~,
    )
    is Err(@zip.TruncatedEntry(_)),
  )
  assert_true(
    @zip.plan_store_member_range(
      entry,
      entry.data_offset - 1L,
      0L,
      payload.length().to_int64(),
      cd_offset~,
    )
    is Err(@zip.TruncatedEntry(_)),
  )
  // With LFH extra, offsets inside the extra field are rejected too.
  let extra_raw = zip_prop_build_single(
    "archive/item.bin",
    payload,
    lfh_extra=b"\x01\x02\x03\x04\x05\x06\x07\x08\x09\x0a\x0b\x0c",
  )
  let ez = @zip.ZipArchive::parse(extra_raw).unwrap()
  let eentry = ez.entries()[0]
  let ecd_offset = extra_raw.length().to_int64() - 22L
  assert_eq(eentry.extra_field_length, 12)
  assert_eq(
    @zip.plan_store_member_range(
      eentry,
      eentry.data_offset,
      0L,
      payload.length().to_int64(),
      cd_offset=ecd_offset,
    ).unwrap().start,
    eentry.data_offset,
  )
  assert_true(
    @zip.plan_store_member_range(
      eentry,
      eentry.data_offset - 1L,
      0L,
      payload.length().to_int64(),
      cd_offset=ecd_offset,
    )
    is Err(@zip.TruncatedEntry(_)),
  )
  // Forged ZipRemoteDirPlan out of bounds is rejected.
  let single = zip_prop_build_single("a", b"", lfh_extra=b"")
  let single_cd_offset = 30 + 1
  let single_cd_size = 46 + 1
  let single_cd = single[single_cd_offset:single_cd_offset + single_cd_size]
  let forged : @zip.ZipRemoteDirPlan = {
    total_size: 0L,
    cd_offset: 1_000_000L,
    cd_size: single_cd_size.to_int64(),
    cd_upper_bound: 0L,
    entry_count: 1L,
    cd_range: @zip.ByteRange::new(
      1_000_000L,
      1_000_000L + single_cd_size.to_int64() - 1L,
    ).unwrap(),
    cd_in_tail: false,
  }
  assert_true(
    @zip.parse_remote_central_directory(single_cd, forged)
    is Err(@zip.InvalidArchive(_)),
  )
  let forged_upper : @zip.ZipRemoteDirPlan = {
    total_size: 1000L,
    cd_offset: 10L,
    cd_size: single_cd_size.to_int64(),
    cd_upper_bound: 50L,
    entry_count: 1L,
    cd_range: @zip.ByteRange::new(10L, 10L + single_cd_size.to_int64() - 1L).unwrap(),
    cd_in_tail: false,
  }
  assert_true(
    @zip.parse_remote_central_directory(single_cd, forged_upper)
    is Err(@zip.InvalidArchive(_)),
  )
  let forged_range : @zip.ZipRemoteDirPlan = {
    total_size: 1000L,
    cd_offset: 0L,
    cd_size: single_cd_size.to_int64(),
    cd_upper_bound: 1000L,
    entry_count: 1L,
    cd_range: @zip.ByteRange::new(1L, single_cd_size.to_int64()).unwrap(),
    cd_in_tail: true,
  }
  assert_true(
    @zip.parse_remote_central_directory(single_cd, forged_range)
    is Err(@zip.InvalidArchive(_)),
  )
  // LFH extra > default slack: first fetch window is too small, retry with larger slack succeeds.
  let big_extra = Bytes::make(300, b'e')
  let slack_raw = zip_prop_build_single(
    "slack.bin",
    payload,
    lfh_extra=big_extra,
  )
  let total = slack_raw.length().to_int64()
  let plan = @zip.parse_remote_eocd(total, 0L, slack_raw[:]).unwrap()
  let cs = plan.cd_range.start.to_int()
  let ce = (plan.cd_range.end_inclusive + 1L).to_int()
  let entries = @zip.parse_remote_central_directory(slack_raw[cs:ce], plan).unwrap()
  let sentry = entries[0]
  let fetch = @zip.plan_entry_fetch(sentry, total, cd_offset=plan.cd_offset).unwrap()
  let fs = fetch.start.to_int()
  let fe = (fetch.end_inclusive + 1L).to_int()
  assert_true(
    @zip.extract_from_lfh_window(
      sentry,
      fetch.start,
      slack_raw[fs:fe],
      cd_offset=plan.cd_offset,
    )
    is Err(@zip.TruncatedEntry(_)),
  )
  let retry = @zip.plan_entry_fetch(
    sentry,
    total,
    lfh_extra_slack=300L,
    cd_offset=plan.cd_offset,
  ).unwrap()
  let rs = retry.start.to_int()
  let re = (retry.end_inclusive + 1L).to_int()
  let (out, data_off) = @zip.extract_from_lfh_window(
    sentry,
    retry.start,
    slack_raw[rs:re],
    cd_offset=plan.cd_offset,
  ).unwrap()
  assert_eq(out, payload)
  assert_eq(
    data_off,
    sentry.local_header_offset + 30L + "slack.bin".length().to_int64() + 300L,
  )
  // EOCD comment containing a fake PK\x05\x06 signature with matching comment length
  // must not hijack parsing of the real archive.
  let base = @zip.encode_store_zip([
    @zip.ZipInputEntry::new("real.txt", b"real-payload"),
  ]).unwrap()
  let fake = @buffer.Buffer()
  zip_prop_u32_le(fake, 0x06054b50U)
  zip_prop_u16_le(fake, 0)
  zip_prop_u16_le(fake, 0)
  zip_prop_u16_le(fake, 0)
  zip_prop_u16_le(fake, 0)
  zip_prop_u32_le(fake, 0U)
  zip_prop_u32_le(fake, 0U)
  zip_prop_u16_le(fake, 0)
  let fake_comment = fake.to_bytes() + b"tail"
  // Fix comment_len at fake+20 so fake_pos + 22 + comment_len == total length.
  let total_len = base.length() + fake_comment.length()
  let fake_pos = base.length()
  let fake_comment_len = total_len - fake_pos - 22
  let fake_comment_fixed = zip_prop_set(
    zip_prop_set(fake_comment, 20, (fake_comment_len & 0xff).to_byte()),
    21,
    ((fake_comment_len >> 8) & 0xff).to_byte(),
  )
  let with_fake = zip_prop_append_comment(base, fake_comment_fixed)
  let zf = @zip.ZipArchive::parse(with_fake).unwrap()
  assert_eq(zf.entries().length(), 1)
  assert_eq(zf.extract("real.txt"), Ok(b"real-payload"))
  assert_eq(zip_prop_remote_extract(with_fake, "real.txt"), Ok(b"real-payload"))
}

///|
test "zip property: path validation fuzz, EOCD comments, and empty/method parity" {
  // DEL and C1 control characters are rejected as path control chars.
  for
    bad in [
      "a\u{7f}b", "a\u{80}b", "a\u{9f}b", "a\u{0}b", "a\u{1f}b", "a\\b", "/abs",
      "a/../b", "a/./b", "a//b", "a/", "C:foo", "c:/foo", "Z:", "..", ".", "",
    ] {
    assert_true(
      @zip.encode_store_zip([@zip.ZipInputEntry::new(bad, b"x")])
      is Err(@zip.InvalidPath(_)),
    )
  }
  for
    ok in [
      "a",
      "a/b",
      "a/b/c.txt",
      "目录/文件.txt",
      "a b.txt",
      "ab:c.txt",
      "a!b#c$d%e&f'g(h)i+j,k;l=m@n[o]p{q}r.txt",
      "x".repeat(200),
    ] {
    let raw = @zip.encode_store_zip([@zip.ZipInputEntry::new(ok, b"ok")]).unwrap()
    let z = @zip.ZipArchive::parse(raw).unwrap()
    assert_eq(z.extract(ok), Ok(b"ok"))
  }
  // Random path strings: encode_store_zip either succeeds and round-trips or rejects with InvalidPath.
  let alphabet = "ab/..\\: \u{7f}\u{80}\u{9f}中文01-_"
  for seed in 0..<120 {
    let mut state = (seed.to_uint64() + 29UL) * 0x9e3779b97f4a7c15UL
    state = zip_prop_next(state)
    let len = zip_prop_pick(state, 12)
    let sb = StringBuilder()
    for _ in 0..<len {
      state = zip_prop_next(state)
      let idx = zip_prop_pick(state, alphabet.length())
      sb.write_char(Int32::unsafe_to_char(alphabet[idx].to_int()))
    }
    let name = sb.to_string()
    match @zip.encode_store_zip([@zip.ZipInputEntry::new(name, b"x")]) {
      Ok(raw) => {
        let z = @zip.ZipArchive::parse(raw).unwrap()
        assert_eq(z.extract(name), Ok(b"x"))
      }
      Err(@zip.InvalidPath(_)) => ()
      Err(_) => fail("unexpected error kind for path validation")
    }
  }
  // EOCD comment boundaries: 0, 1, 21, 22, 100, 65535 accepted; 65536 rejected.
  let base = @zip.encode_store_zip([
    @zip.ZipInputEntry::new("a.txt", b"alpha-payload"),
  ]).unwrap()
  for len in [0, 1, 21, 22, 100, 65535] {
    let comment = Bytes::make(len, b'c')
    let with_comment = zip_prop_append_comment(base, comment)
    let z = @zip.ZipArchive::parse(with_comment).unwrap()
    assert_eq(z.extract("a.txt"), Ok(b"alpha-payload"))
  }
  let over = zip_prop_append_comment(base, Bytes::make(65536, b'c'))
  assert_true(@zip.ZipArchive::parse(over) is Err(_))
  // Trailing garbage after EOCD rejected.
  for extra in [b"\x00", b"x", b"PK\x05\x06"] {
    assert_true(@zip.ZipArchive::parse(base + extra) is Err(_))
  }
  // Empty archive parity: local accepts, remote rejects empty CD.
  let empty = @zip.encode_store_zip([]).unwrap()
  assert_eq(@zip.ZipArchive::parse(empty).unwrap().entries().length(), 0)
  assert_true(
    @zip.parse_remote_eocd(empty.length().to_int64(), 0L, empty[:])
    is Err(@zip.InvalidArchive(_)),
  )
  // Unsupported method parity: local parse accepts, remote parse rejects.
  let method_raw = zip_prop_build_single(
    "m.bin",
    b"data",
    lfh_method=93,
    cd_method=93,
  )
  assert_true(@zip.ZipArchive::parse(method_raw) is Ok(_))
  assert_true(
    zip_prop_remote_extract(method_raw, "m.bin")
    is Err(@zip.UnsupportedMethod(93)),
  )
}
