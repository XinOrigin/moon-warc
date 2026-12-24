///|
fn zip_fuzz_next(state : UInt64) -> UInt64 {
  state * 6364136223846793005UL + 1442695040888963407UL
}

///|
fn zip_fuzz_bytes(len : Int32, seed : UInt64) -> Bytes {
  let mut state = seed
  Bytes::makei(len, fn(_i) {
    state = zip_fuzz_next(state)
    ((state >> 33) & 0xffUL).to_int().to_byte()
  })
}

///|
fn zip_fuzz_set(src : Bytes, idx : Int32, value : Byte) -> Bytes {
  let out = @buffer.Buffer()
  out.write_bytesview(src[0:idx][:])
  out.write_byte(value)
  out.write_bytesview(src[idx + 1:][:])
  out.to_bytes()
}

///|
fn zip_fuzz_flip(src : Bytes, idx : Int32) -> Bytes {
  zip_fuzz_set(src, idx, (src[idx].to_int() ^ 0x01).to_byte())
}

///|
fn zip_fuzz_append_comment(zip : Bytes, comment : Bytes) -> Bytes {
  let out = @buffer.Buffer()
  out.write_bytesview(zip[0:zip.length() - 2][:])
  zip_test_u16_le(out, comment.length())
  out.write_bytesview(comment[:])
  out.to_bytes()
}

///|
fn zip_fuzz_build_deflate_zip(
  name : String,
  plain : Bytes,
  deflated : Bytes,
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
) -> Bytes {
  let nb = @utf8.encode(name)
  let real_crc = @gzip.crc32(plain)
  let real_comp = deflated.length().reinterpret_as_uint()
  let real_uncomp = plain.length().reinterpret_as_uint()
  let lc = match lfh_comp {
    Some(v) => v
    None => real_comp
  }
  let lu = match lfh_uncomp {
    Some(v) => v
    None => real_uncomp
  }
  let cc = match cd_comp {
    Some(v) => v
    None => real_comp
  }
  let cu = match cd_uncomp {
    Some(v) => v
    None => real_uncomp
  }
  let lcrc = match lfh_crc {
    Some(v) => v
    None => real_crc
  }
  let ccrc = match cd_crc {
    Some(v) => v
    None => real_crc
  }
  let out = @buffer.Buffer()
  zip_test_u32_le(out, 0x04034b50U)
  zip_test_u16_le(out, 20)
  zip_test_u16_le(out, lfh_flags)
  zip_test_u16_le(out, 8)
  zip_test_u16_le(out, 0)
  zip_test_u16_le(out, 0x0021)
  zip_test_u32_le(out, lcrc)
  zip_test_u32_le(out, lc)
  zip_test_u32_le(out, lu)
  zip_test_u16_le(out, nb.length())
  zip_test_u16_le(out, lfh_extra.length())
  out.write_bytesview(nb[:])
  out.write_bytesview(lfh_extra[:])
  out.write_bytesview(deflated[:])

  let cd_offset = 30 + nb.length() + lfh_extra.length() + deflated.length()
  zip_test_u32_le(out, 0x02014b50U)
  zip_test_u16_le(out, 0x0314)
  zip_test_u16_le(out, 20)
  zip_test_u16_le(out, cd_flags)
  zip_test_u16_le(out, 8)
  zip_test_u16_le(out, 0)
  zip_test_u16_le(out, 0x0021)
  zip_test_u32_le(out, ccrc)
  zip_test_u32_le(out, cc)
  zip_test_u32_le(out, cu)
  zip_test_u16_le(out, nb.length())
  zip_test_u16_le(out, cd_extra.length())
  zip_test_u16_le(out, 0)
  zip_test_u16_le(out, 0)
  zip_test_u16_le(out, 0)
  zip_test_u32_le(out, 0x81a40000U)
  zip_test_u32_le(out, 0U)
  out.write_bytesview(nb[:])
  out.write_bytesview(cd_extra[:])

  let cd_size = 46 + nb.length() + cd_extra.length()
  zip_test_u32_le(out, 0x06054b50U)
  zip_test_u16_le(out, 0)
  zip_test_u16_le(out, 0)
  zip_test_u16_le(out, 1)
  zip_test_u16_le(out, 1)
  zip_test_u32_le(out, cd_size.reinterpret_as_uint())
  zip_test_u32_le(out, cd_offset.reinterpret_as_uint())
  zip_test_u16_le(out, 0)
  out.to_bytes()
}

///|
test "zip fuzz: random STORE archives round-trip, range slices, and metadata invariants" {
  for seed in 0..<12 {
    let mut state = (seed.to_uint64() + 1UL) * 0x9e3779b97f4a7c15UL
    let count = 1 + seed % 5
    let entries : Array[@zip.ZipInputEntry] = []
    let payloads : Array[Bytes] = []
    for i in 0..<count {
      state = zip_fuzz_next(state)
      let len = (state >> 33).to_int() % 180 + (if i == 0 { 0 } else { 1 })
      let payload = zip_fuzz_bytes(len, state ^ 0x123456789abcdefUL)
      let name = if seed % 3 == 0 && i == 0 {
        "目录/文件-\{seed}.txt"
      } else if seed % 4 == 0 && i == 1 {
        "a b/c:d-\{seed}-\{i}.bin"
      } else {
        "dir\{i}/file-\{seed}-\{i}.dat"
      }
      state = zip_fuzz_next(state)
      let mod_time = (state & 0xffffUL).to_int().reinterpret_as_uint()
      state = zip_fuzz_next(state)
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
      assert_eq(z.extract_view(meta.name).unwrap(), payload[:])
      assert_eq(z.find(meta.name).unwrap(), meta)
      // Random in-bounds range slice matches payload slice
      state = zip_fuzz_next(state)
      let off = if payload.length() == 0 {
        0
      } else {
        (state >> 33).to_int() % payload.length()
      }
      state = zip_fuzz_next(state)
      let max_len = payload.length() - off
      let take = if max_len == 0 {
        0
      } else {
        (state >> 33).to_int() % (max_len + 1)
      }
      assert_eq(
        z.read_range(meta.name, off.to_int64(), take.to_int64()),
        Ok(payload[off:off + take].to_owned()),
      )
      assert_eq(
        z.read_range_view(meta.name, off.to_int64(), take.to_int64()).unwrap(),
        payload[off:off + take][:],
      )
      // Out-of-bounds ranges fail closed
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
      // max_output_bytes exact vs one less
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
    }
    assert_true(z.find("missing.txt") is None)
    assert_true(z.extract("missing.txt") is Err(@zip.InvalidPath(_)))
    assert_true(z.read_range("missing.txt", 0L, 0L) is Err(@zip.InvalidPath(_)))
    // Raw builder archives parse and extract identically
    let raw_entries : Array[(String, Bytes)] = []
    for i in 0..<count {
      raw_entries.push((entries[i].name, payloads[i]))
    }
    let raw2 = zip_test_build_raw_store_zip(raw_entries)
    let z2 = @zip.ZipArchive::parse(raw2).unwrap()
    for i in 0..<count {
      assert_eq(z2.extract(entries[i].name), Ok(payloads[i]))
    }
  }
  // Empty archive round-trips
  let empty = @zip.encode_store_zip([]).unwrap()
  let ez = @zip.ZipArchive::parse(empty).unwrap()
  assert_eq(ez.entries().length(), 0)
  assert_true(ez.find("x") is None)
  assert_true(ez.extract("x") is Err(@zip.InvalidPath(_)))
}

///|
test "zip fuzz: random and mutated archives never panic and reject malformed structures" {
  // Random bytes: parse must fail closed and never panic.
  for len in [0, 1, 2, 4, 21, 22, 23, 64, 128] {
    let raw = zip_fuzz_bytes(
      len,
      (len.to_uint64() + 7UL) * 0x94d049bb133111ebUL,
    )
    assert_true(@zip.ZipArchive::parse(raw) is Err(_))
  }
  let store_raw = @zip.encode_store_zip([
    @zip.ZipInputEntry::new("a.txt", b"alpha-payload"),
    @zip.ZipInputEntry::new("dir/b.bin", zip_fuzz_bytes(64, 42UL)),
  ]).unwrap()
  let plain = zip_fuzz_bytes(120, 99UL)
  let deflated = @gzip.deflate_raw(plain, level=6)
  let deflate_raw = zip_fuzz_build_deflate_zip("d.bin", plain, deflated)
  // Truncation at every byte boundary must fail closed.
  for cut in 0..<store_raw.length() {
    assert_true(@zip.ZipArchive::parse(store_raw[0:cut]) is Err(_))
  }
  for cut in 0..<deflate_raw.length() {
    assert_true(@zip.ZipArchive::parse(deflate_raw[0:cut]) is Err(_))
  }
  // Trailing garbage after EOCD must fail closed.
  for extra in [b"\x00", b"x", b"PK\x05\x06"] {
    assert_true(@zip.ZipArchive::parse(store_raw + extra) is Err(_))
    assert_true(@zip.ZipArchive::parse(deflate_raw + extra) is Err(_))
  }
  // EOCD comment boundary: 65535 bytes accepted, 65536 bytes rejected.
  let comment_max = Bytes::make(65535, b'c')
  let with_max_comment = zip_fuzz_append_comment(store_raw, comment_max)
  let zc = @zip.ZipArchive::parse(with_max_comment).unwrap()
  assert_eq(zc.extract("a.txt"), Ok(b"alpha-payload"))
  let comment_over = Bytes::make(65536, b'c')
  let with_over_comment = zip_fuzz_append_comment(store_raw, comment_over)
  assert_true(@zip.ZipArchive::parse(with_over_comment) is Err(_))
  // Single-byte mutations: parse/extract/remote helpers never panic.
  for raw in [store_raw, deflate_raw] {
    for i in 0..<raw.length() {
      for
        mutated in [
          zip_fuzz_flip(raw, i),
          zip_fuzz_set(raw, i, b'\x00'),
          zip_fuzz_set(raw, i, b'\xff'),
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
            let cd_start = plan.cd_range.start.to_int()
            let cd_end = (plan.cd_range.end_inclusive + 1L).to_int()
            if cd_start >= 0 && cd_end <= mutated.length() && cd_start <= cd_end {
              match
                @zip.parse_remote_central_directory(
                  mutated[cd_start:cd_end],
                  plan,
                ) {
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
test "zip fuzz: DEFLATE entries round-trip, trailing bytes, CRC/size mismatches, and bit-3 descriptors" {
  for len in [0, 1, 2, 3, 17, 100, 500] {
    let plain = zip_fuzz_bytes(
      len,
      (len.to_uint64() + 3UL) * 0xbf58476d1ce4e5b9UL,
    )
    for level in [0, 1, 6, 9] {
      let deflated = @gzip.deflate_raw(plain, level~)
      let raw = zip_fuzz_build_deflate_zip("d.bin", plain, deflated)
      let z = @zip.ZipArchive::parse(raw).unwrap()
      assert_eq(z.extract("d.bin"), Ok(plain))
      assert_eq(z.extract_view("d.bin").unwrap(), plain[:])
      assert_true(
        z.read_range("d.bin", 0L, 1L) is Err(@zip.UnsupportedMethod(8)),
      )
      assert_eq(z.extract("d.bin", max_output_bytes=plain.length()), Ok(plain))
      if plain.length() > 0 {
        assert_true(
          z.extract("d.bin", max_output_bytes=plain.length() - 1)
          is Err(@zip.DecompressError(@gzip.LimitExceeded(_))),
        )
      }
    }
  }
  let plain = b"deflate-fuzz-payload-0123456789"
  let deflated = @gzip.deflate_raw(plain, level=6)
  // Trailing bytes inside the compressed entry are rejected by extract.
  let trailing = deflated + b"TRAILING"
  let trailing_raw = zip_fuzz_build_deflate_zip(
    "t.bin",
    plain,
    trailing,
    lfh_comp=Some(trailing.length().reinterpret_as_uint()),
    cd_comp=Some(trailing.length().reinterpret_as_uint()),
  )
  let tz = @zip.ZipArchive::parse(trailing_raw).unwrap()
  match tz.extract("t.bin") {
    Err(@zip.InvalidArchive(msg)) => assert_true(msg.contains("trailing bytes"))
    other =>
      fail(
        "expected trailing-bytes InvalidArchive, got \{Debug::to_repr(other).to_string()}",
      )
  }
  // CRC mismatch is caught at extract time.
  let bad_crc_raw = zip_fuzz_build_deflate_zip(
    "c.bin",
    plain,
    deflated,
    lfh_crc=Some(@gzip.crc32(plain) ^ 1U),
    cd_crc=Some(@gzip.crc32(plain) ^ 1U),
  )
  let cz = @zip.ZipArchive::parse(bad_crc_raw).unwrap()
  assert_true(cz.extract("c.bin") is Err(@zip.ChecksumMismatch(_)))
  // Uncompressed size mismatch is caught at extract time.
  let bad_size_raw = zip_fuzz_build_deflate_zip(
    "s.bin",
    plain,
    deflated,
    lfh_uncomp=Some((plain.length() + 1).reinterpret_as_uint()),
    cd_uncomp=Some((plain.length() + 1).reinterpret_as_uint()),
  )
  let sz = @zip.ZipArchive::parse(bad_size_raw).unwrap()
  assert_true(sz.extract("s.bin") is Err(@zip.TruncatedEntry(_)))
  // Bit-3 data descriptor with zero LFH CRC/sizes and real CDFH values.
  let bit3_raw = zip_fuzz_build_deflate_zip(
    "b3.bin",
    plain,
    deflated,
    lfh_flags=0x0808,
    cd_flags=0x0808,
    lfh_crc=Some(0U),
    lfh_comp=Some(0U),
    lfh_uncomp=Some(0U),
  )
  let b3z = @zip.ZipArchive::parse(bit3_raw).unwrap()
  assert_eq(b3z.extract("b3.bin"), Ok(plain))
  // Bit-3 LFH with a non-zero mismatching CRC is rejected at parse time.
  let bit3_bad_crc = zip_fuzz_build_deflate_zip(
    "b3.bin",
    plain,
    deflated,
    lfh_flags=0x0808,
    cd_flags=0x0808,
    lfh_crc=Some(1U),
    lfh_comp=Some(0U),
    lfh_uncomp=Some(0U),
  )
  assert_true(
    @zip.ZipArchive::parse(bit3_bad_crc) is Err(@zip.InvalidArchive(_)),
  )
  // Bit-3 LFH with a non-zero mismatching size is rejected at parse time.
  let bit3_bad_size = zip_fuzz_build_deflate_zip(
    "b3.bin",
    plain,
    deflated,
    lfh_flags=0x0808,
    cd_flags=0x0808,
    lfh_crc=Some(0U),
    lfh_comp=Some(1U),
    lfh_uncomp=Some(0U),
  )
  assert_true(
    @zip.ZipArchive::parse(bit3_bad_size) is Err(@zip.InvalidArchive(_)),
  )
}

///|
test "zip fuzz: ZIP64 EOCD/extra boundaries and remote range_plan parity" {
  let plain = zip_fuzz_bytes(257, 0x7777777777777777UL)
  let raw = zdiff_build_archive("z64.bin", plain, use_zip64_eocd=true)
  let z = @zip.ZipArchive::parse(raw).unwrap()
  assert_eq(z.extract("z64.bin"), Ok(plain))
  let total = raw.length().to_int64()
  // Full tail window parses and extracts via remote path.
  let plan = @zip.parse_remote_eocd(total, 0L, raw[:]).unwrap()
  assert_true(plan.cd_in_tail)
  let cd_start = plan.cd_range.start.to_int()
  let cd_end = (plan.cd_range.end_inclusive + 1L).to_int()
  let entries = @zip.parse_remote_central_directory(raw[cd_start:cd_end], plan).unwrap()
  assert_eq(entries.length(), 1)
  let (out, off) = @zip.extract_from_lfh_window(
    entries[0],
    0L,
    raw[:],
    cd_offset=plan.cd_offset,
  ).unwrap()
  assert_eq(out, plain)
  assert_eq(
    off,
    entries[0].local_header_offset + 30L + "z64.bin".length().to_int64(),
  )
  // Tail windows of varying sizes: parse either succeeds with a valid plan or fails closed.
  for tail_bytes in [22L, 40L, 56L, 76L, 100L, 200L, total] {
    let range = @zip.plan_tail_probe(total, tail_bytes~).unwrap()
    let start = range.start.to_int()
    let end = (range.end_inclusive + 1L).to_int()
    match @zip.parse_remote_eocd(total, range.start, raw[start:end]) {
      Ok(p) => {
        assert_true(p.cd_offset >= 0L)
        assert_true(p.cd_size > 0L)
        assert_true(p.cd_offset + p.cd_size <= p.cd_upper_bound)
        if p.cd_in_tail {
          let cs = p.cd_range.start.to_int()
          let ce = (p.cd_range.end_inclusive + 1L).to_int()
          let es = @zip.parse_remote_central_directory(raw[cs:ce], p).unwrap()
          assert_eq(es.length(), 1)
        }
      }
      Err(_) => ()
    }
  }
  // ZIP64 archive mutations never panic and stay symmetric between local and remote paths.
  for i in 0..<raw.length() {
    let mutated = zip_fuzz_flip(raw, i)
    let local_ok = @zip.ZipArchive::parse(mutated) is Ok(_)
    let remote_ok = match
      @zip.parse_remote_eocd(mutated.length().to_int64(), 0L, mutated[:]) {
      Ok(p) => {
        let cs = p.cd_range.start.to_int()
        let ce = (p.cd_range.end_inclusive + 1L).to_int()
        if cs >= 0 && ce <= mutated.length() && cs <= ce {
          match @zip.parse_remote_central_directory(mutated[cs:ce], p) {
            Ok(es) => {
              let mut ok = true
              for e in es {
                if @zip.extract_from_lfh_window(
                    e,
                    0L,
                    mutated[:],
                    cd_offset=p.cd_offset,
                  )
                  is Err(_) {
                  ok = false
                }
              }
              ok
            }
            Err(_) => false
          }
        } else {
          false
        }
      }
      Err(_) => false
    }
    // A mutation may break one path's metadata check before the other, but a
    // fully successful local parse+extract must agree with the remote path.
    if local_ok {
      let local_extract = match @zip.ZipArchive::parse(mutated) {
        Ok(mz) => mz.extract("z64.bin") is Ok(_)
        Err(_) => false
      }
      if local_extract {
        assert_true(remote_ok)
      }
    }
  }
  // ZIP64 sentinel without locator / bad locator offset / bad record size fail closed.
  let no_locator = zdiff_build_archive("z64.bin", plain, use_zip64_eocd=true)
  let eocd_pos = no_locator.length() - 22
  let bad_loc_sig = zip_fuzz_set(no_locator, eocd_pos - 20, b'\x00')
  assert_true(
    @zip.ZipArchive::parse(bad_loc_sig) is Err(@zip.InvalidArchive(_)),
  )
  let bad_z64_off = zip_fuzz_set(no_locator, eocd_pos - 12, b'\xff')
  assert_true(
    @zip.ZipArchive::parse(bad_z64_off) is Err(@zip.InvalidArchive(_)),
  )
  let bad_rec_size = zip_fuzz_set(no_locator, eocd_pos - 20 - 56 + 4, b'\x2b')
  assert_true(
    @zip.ZipArchive::parse(bad_rec_size) is Err(@zip.InvalidArchive(_)),
  )
  // ZIP64 extra field truncation fails closed.
  let z64_extra = zdiff_make_z64_extra_both(
    plain.length().to_int64(),
    plain.length().to_int64(),
  )
  let sentinel = 0xffffffffU
  let z64_ok = zdiff_build_archive(
    "z64.bin",
    plain,
    lfh_comp=Some(sentinel),
    lfh_uncomp=Some(sentinel),
    cd_comp=Some(sentinel),
    cd_uncomp=Some(sentinel),
    lfh_extra=z64_extra,
    cd_extra=z64_extra,
  )
  assert_eq(
    @zip.ZipArchive::parse(z64_ok).unwrap().extract("z64.bin"),
    Ok(plain),
  )
  let short_extra = z64_extra[0:z64_extra.length() - 1].to_owned()
  let z64_bad = zdiff_build_archive(
    "z64.bin",
    plain,
    lfh_comp=Some(sentinel),
    lfh_uncomp=Some(sentinel),
    cd_comp=Some(sentinel),
    cd_uncomp=Some(sentinel),
    lfh_extra=short_extra,
    cd_extra=short_extra,
  )
  assert_true(@zip.ZipArchive::parse(z64_bad) is Err(@zip.InvalidArchive(_)))
}

///|
test "zip fuzz: path validation, input limits, and remote range arithmetic bounds" {
  let bad_names = [
    "", "/", "/a", "a/", "a//b", "a/./b", "a/../b", "..", ".", "a\\b", "a\u{0}b",
    "a\u{1f}b", "C:foo", "c:/foo", "Z:", "a/..", "a/.",
  ]
  for name in bad_names {
    assert_true(
      @zip.encode_store_zip([@zip.ZipInputEntry::new(name, b"x")])
      is Err(@zip.InvalidPath(_)),
    )
  }
  let long_name = String::make(65536, 'a')
  assert_true(
    @zip.encode_store_zip([@zip.ZipInputEntry::new(long_name, b"x")])
    is Err(@zip.InvalidPath(_)),
  )
  // Valid names and directory entries.
  let ok_names = [
    "a", "a/b", "a/b/c.txt", "目录/文件.txt", "a b.txt", "ab:c.txt",
  ]
  for name in ok_names {
    let raw = @zip.encode_store_zip([@zip.ZipInputEntry::new(name, b"ok")]).unwrap()
    assert_eq(@zip.ZipArchive::parse(raw).unwrap().extract(name), Ok(b"ok"))
  }
  let dir_raw = zip_test_build_raw_store_zip([("dir/", b"")])
  let dz = @zip.ZipArchive::parse(dir_raw).unwrap()
  assert_eq(dz.entries().length(), 1)
  assert_eq(dz.extract("dir/"), Ok(b""))
  let dir_data_raw = zip_test_build_raw_store_zip([("dir/", b"x")])
  assert_true(@zip.ZipArchive::parse(dir_data_raw) is Err(@zip.InvalidPath(_)))
  // ZipInputEntry defaults and DOS date clamping.
  let e = @zip.ZipInputEntry::new("x", b"", mod_time=0x1ffffU, mod_date=0U)
  assert_eq(e.mod_time, 0xffffU)
  assert_eq(e.mod_date, @zip.default_dos_date)
  let (t1, d1) = @zip.dos_date_time(2108, 13, 32, 25, 61, 61)
  assert_eq(d1, (127U << 9) | (12U << 5) | 31U)
  assert_eq(t1, (23U << 11) | (59U << 5) | 29U)
  // ByteRange validation and header formatting.
  assert_true(@zip.ByteRange::new(-1L, 0L) is Err(@zip.InvalidArchive(_)))
  assert_true(@zip.ByteRange::new(5L, 4L) is Err(@zip.InvalidArchive(_)))
  assert_true(
    @zip.ByteRange::new(0L, 9223372036854775807L) is Err(@zip.InvalidArchive(_)),
  )
  let br = @zip.ByteRange::new(10L, 19L).unwrap()
  assert_eq(br.length(), 10L)
  assert_eq(br.to_http_range_header(), "bytes=10-19")
  // plan_tail_probe boundaries.
  assert_true(@zip.plan_tail_probe(21L) is Err(@zip.InvalidArchive(_)))
  assert_true(
    @zip.plan_tail_probe(22L, tail_bytes=21L) is Err(@zip.InvalidArchive(_)),
  )
  let tp = @zip.plan_tail_probe(22L).unwrap()
  assert_eq(tp.start, 0L)
  assert_eq(tp.end_inclusive, 21L)
  let tp2 = @zip.plan_tail_probe(100000L, tail_bytes=100L).unwrap()
  assert_eq(tp2.start, 99900L)
  assert_eq(tp2.end_inclusive, 99999L)
  // parse_remote_eocd input validation.
  let raw = @zip.encode_store_zip([@zip.ZipInputEntry::new("a.txt", b"abc")]).unwrap()
  let total = raw.length().to_int64()
  assert_true(
    @zip.parse_remote_eocd(21L, 0L, raw[:]) is Err(@zip.InvalidArchive(_)),
  )
  assert_true(
    @zip.parse_remote_eocd(total, -1L, raw[:]) is Err(@zip.InvalidArchive(_)),
  )
  assert_true(
    @zip.parse_remote_eocd(total, 1L, raw[:]) is Err(@zip.InvalidArchive(_)),
  )
  assert_true(
    @zip.parse_remote_eocd(total, 0L, raw[0:raw.length() - 1])
    is Err(@zip.InvalidArchive(_)),
  )
  // plan_entry_fetch / plan_lfh_header_probe / parse_lfh_data_offset / plan_store_member_range bounds.
  let meta = @zip.ZipArchive::parse(raw).unwrap().entries()[0]
  assert_true(@zip.plan_entry_fetch(meta, 0L) is Err(@zip.InvalidArchive(_)))
  assert_true(
    @zip.plan_entry_fetch(meta, total, lfh_extra_slack=-1L)
    is Err(@zip.InvalidArchive(_)),
  )
  let fetch = @zip.plan_entry_fetch(meta, total, cd_offset=total - 22L).unwrap()
  assert_eq(fetch.start, meta.local_header_offset)
  assert_true(fetch.end_inclusive < total - 22L)
  assert_true(
    @zip.plan_lfh_header_probe(meta, 0L) is Err(@zip.TruncatedEntry(_)),
  )
  let probe = @zip.plan_lfh_header_probe(meta, total).unwrap()
  assert_eq(probe.start, meta.local_header_offset)
  let lfh_len = (probe.end_inclusive - probe.start + 1L).to_int()
  let lfh_slice = raw[meta.local_header_offset.to_int():meta.local_header_offset.to_int() +
    lfh_len]
  assert_eq(
    @zip.parse_lfh_data_offset(meta, lfh_slice[:], cd_offset=total - 22L),
    Ok(meta.data_offset),
  )
  assert_true(
    @zip.parse_lfh_data_offset(
      meta,
      lfh_slice[:],
      cd_offset=meta.data_offset - 1L,
    )
    is Err(@zip.TruncatedEntry(_)),
  )
  assert_true(
    @zip.plan_store_member_range(meta, meta.data_offset, 0L, 0L)
    is Err(@zip.TruncatedEntry(_)),
  )
  assert_true(
    @zip.plan_store_member_range(meta, meta.data_offset, 0L, 4L)
    is Err(@zip.TruncatedEntry(_)),
  )
  assert_true(
    @zip.plan_store_member_range(meta, -1L, 0L, 1L)
    is Err(@zip.TruncatedEntry(_)),
  )
  let member_range = @zip.plan_store_member_range(
    meta,
    meta.data_offset,
    1L,
    2L,
  ).unwrap()
  assert_eq(member_range.start, meta.data_offset + 1L)
  assert_eq(member_range.end_inclusive, meta.data_offset + 2L)
  let big_meta : @zip.ZipEntryMeta = {
    ..meta,
    local_header_offset: 9223372036854775800L,
  }
  assert_true(
    @zip.plan_store_member_range(big_meta, 9223372036854775800L, 10L, 1L)
    is Err(@zip.TruncatedEntry(_)),
  )
  // extract_from_lfh_window rejects bad windows and bounds.
  assert_true(
    @zip.extract_from_lfh_window(meta, -1L, raw[:])
    is Err(@zip.InvalidArchive(_)),
  )
  assert_true(
    @zip.extract_from_lfh_window(meta, 1L, raw[:])
    is Err(@zip.InvalidArchive(_)),
  )
  assert_true(
    @zip.extract_from_lfh_window(
      meta,
      0L,
      raw[0:meta.local_header_offset.to_int()],
    )
    is Err(@zip.TruncatedEntry(_)),
  )
  assert_true(
    @zip.extract_from_lfh_window(meta, 0L, raw[:], cd_offset=meta.data_offset)
    is Err(@zip.TruncatedEntry(_)),
  )
}
