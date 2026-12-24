///|
test "zip fuzz: random STORE archives round-trip, range slices, and metadata invariants" {
  let pool = ["目录/文件.txt", "a b/c:d.bin", "dir/file.dat", "x", "a.txt"]
  for seed in 0..<12 {
    let count = 1 + seed % 5
    let (entries, payloads) = t_gen_entries(seed, count, pool, 180)
    let raw = @zip.encode_store_zip(entries).unwrap()
    let z = zparse(raw)
    let metas = z.entries()
    assert_eq(metas.length(), count)
    let mut state = (seed.to_uint64() + 1UL) * 0x9e3779b97f4a7c15UL
    for i in 0..<count {
      let payload = payloads[i]
      let pl = payload.length()
      state = t_next(state)
      let off = if pl == 0 { 0 } else { t_pick(state, pl) }
      state = t_next(state)
      let max_len = pl - off
      let take = if max_len == 0 { 0 } else { t_pick(state, max_len + 1) }
      t_store_entry(z, metas[i], entries[i], payload, off, take, raw)
    }
    assert_true(z.find("missing.txt") is None)
    t_ip(z.extract("missing.txt"))
    t_ip(z.read_range("missing.txt", 0L, 0L))
    let raw_entries = entries.map(fn(e) { (e.name, e.data) })
    let z2 = zparse(t_raw_zip(raw_entries))
    for i in 0..<count {
      assert_eq(z2.extract(entries[i].name), Ok(payloads[i]))
    }
  }
  let ez = zparse(@zip.encode_store_zip([]).unwrap())
  assert_eq(ez.entries().length(), 0)
  assert_true(ez.find("x") is None)
  t_ip(ez.extract("x"))
}

///|
test "zip fuzz: random and mutated archives never panic and reject malformed structures" {
  for len in [0, 1, 2, 4, 21, 22, 23, 64, 128] {
    let raw = t_bytes(len, (len.to_uint64() + 7UL) * 0x94d049bb133111ebUL)
    assert_true(@zip.ZipArchive::parse(raw) is Err(_))
  }
  let store_raw = @zip.encode_store_zip([
    @zip.ZipInputEntry::new("a.txt", b"alpha-payload"),
    @zip.ZipInputEntry::new("dir/b.bin", t_bytes(64, 42UL)),
  ]).unwrap()
  let deflate_raw = t_def("d.bin", t_bytes(120, 99UL))
  for raw in [store_raw, deflate_raw] {
    for cut in 0..<raw.length() {
      assert_true(@zip.ZipArchive::parse(raw[0:cut]) is Err(_))
    }
    for extra in [b"\x00", b"x", b"PK\x05\x06"] {
      assert_true(@zip.ZipArchive::parse(raw + extra) is Err(_))
    }
  }
  let zc = zparse(t_append_comment(store_raw, Bytes::make(65535, b'c')))
  assert_eq(zc.extract("a.txt"), Ok(b"alpha-payload"))
  let over = t_append_comment(store_raw, Bytes::make(65536, b'c'))
  assert_true(@zip.ZipArchive::parse(over) is Err(_))
  for raw in [store_raw, deflate_raw] {
    for i in 0..<raw.length() {
      for m in [t_flip(raw, i), t_set(raw, i, b'\x00'), t_set(raw, i, b'\xff')] {
        t_mut_local(m)
        t_mut_remote(m)
      }
    }
  }
}

///|
test "zip fuzz: DEFLATE entries round-trip, trailing bytes, CRC/size mismatches, and bit-3 descriptors" {
  for len in [0, 1, 2, 3, 17, 100, 500] {
    let plain = t_bytes(len, (len.to_uint64() + 3UL) * 0xbf58476d1ce4e5b9UL)
    for level in [0, 1, 6, 9] {
      let z = zparse(t_def("d.bin", plain, level~))
      assert_eq(z.extract("d.bin"), Ok(plain))
      assert_eq(z.extract_view("d.bin").unwrap(), plain[:])
      t_um(z.read_range("d.bin", 0L, 1L), 8)
      assert_eq(z.extract("d.bin", max_output_bytes=plain.length()), Ok(plain))
      if plain.length() > 0 {
        t_lim(z.extract("d.bin", max_output_bytes=plain.length() - 1))
      }
    }
  }
  let plain = b"deflate-fuzz-payload-0123456789"
  let deflated = @gzip.deflate_raw(plain, level=6)
  let crc = @gzip.crc32(plain)
  let tz = zparse(t_def("t.bin", plain, deflated=Some(deflated + b"TRAILING")))
  t_ia_res(tz.extract("t.bin"), "trailing bytes")
  let cz = zparse(
    t_def("c.bin", plain, deflated=Some(deflated), crc=Some(crc ^ 1U)),
  )
  t_crc(cz.extract("c.bin"))
  let sz = zparse(
    t_def("s.bin", plain, deflated=Some(deflated), ul=Some(plain.length() + 1)),
  )
  t_te(sz.extract("s.bin"))
  let b3 = fn(lr, lc, lu) {
    t_def(
      "b3.bin",
      plain,
      deflated=Some(deflated),
      lf=0x0808,
      cf=0x0808,
      lr~,
      lc~,
      lu~,
    )
  }
  let b3z = zparse(b3(Some(0U), Some(0U), Some(0U)))
  assert_eq(b3z.extract("b3.bin"), Ok(plain))
  t_ia(b3(Some(1U), Some(0U), Some(0U)))
  t_ia(b3(Some(0U), Some(1U), Some(0U)))
}

///|
test "zip fuzz: ZIP64 EOCD/extra boundaries and remote range_plan parity" {
  let plain = t_bytes(257, 0x7777777777777777UL)
  let raw = t_zip("z64.bin", plain, v=true, z64=true)
  let z = zparse(raw)
  assert_eq(z.extract("z64.bin"), Ok(plain))
  let (plan, entries) = t_remote_entries(raw)
  assert_true(plan.cd_in_tail)
  assert_eq(entries.length(), 1)
  let cd = plan.cd_offset
  let (out, off) = @zip.extract_from_lfh_window(
    entries[0],
    0L,
    raw[:],
    cd_offset=cd,
  ).unwrap()
  assert_eq(out, plain)
  assert_eq(off, entries[0].local_header_offset + 30L + 7L)
  t_tail_checks(raw, cd_len=Some(1))
  for i in 0..<raw.length() {
    let m = t_flip(raw, i)
    match @zip.ZipArchive::parse(m) {
      Ok(mz) =>
        if mz.extract("z64.bin") is Ok(_) {
          assert_true(t_remote_ok(m))
        }
      Err(_) => ()
    }
  }
  let no_loc = t_zip("z64.bin", plain, v=true, z64=true)
  let eocd_pos = no_loc.length() - 22
  t_ia(t_set(no_loc, eocd_pos - 20, b'\x00'))
  t_ia(t_set(no_loc, eocd_pos - 12, b'\xff'))
  t_ia(t_set(no_loc, eocd_pos - 20 - 56 + 4, b'\x2b'))
  let pl = plain.length().to_int64()
  let z64 = t_z64_extra(uncomp=pl, comp=pl)
  let z64_ok = t_z64s("z64.bin", plain, le=z64, ce=z64)
  assert_eq(zparse(z64_ok).extract("z64.bin"), Ok(plain))
  let short = z64[0:z64.length() - 1].to_owned()
  t_ia(t_z64s("z64.bin", plain, le=short, ce=short))
}

///|
test "zip fuzz: path validation, input limits, and remote range arithmetic bounds" {
  for
    name in [
      "", "/", "/a", "a/", "a//b", "a/./b", "a/../b", "..", ".", "a\\b", "a\u{0}b",
      "a\u{1f}b", "C:foo", "c:/foo", "Z:", "a/..", "a/.",
    ] {
    assert_true(t_enc_err(name))
  }
  assert_true(t_enc_err(String::make(65536, 'a')))
  for
    name in [
      "a", "a/b", "a/b/c.txt", "目录/文件.txt", "a b.txt", "ab:c.txt",
    ] {
    let raw = @zip.encode_store_zip([@zip.ZipInputEntry::new(name, b"ok")]).unwrap()
    assert_eq(zparse(raw).extract(name), Ok(b"ok"))
  }
  let dz = zparse(t_raw_zip([("dir/", b"")]))
  assert_eq(dz.entries().length(), 1)
  assert_eq(dz.extract("dir/"), Ok(b""))
  t_ip(@zip.ZipArchive::parse(t_raw_zip([("dir/", b"x")])))
  let e = @zip.ZipInputEntry::new("x", b"", mod_time=0x1ffffU, mod_date=0U)
  assert_eq(e.mod_time, 0xffffU)
  assert_eq(e.mod_date, @zip.default_dos_date)
  let (t1, d1) = @zip.dos_date_time(2108, 13, 32, 25, 61, 61)
  assert_eq(d1, (127U << 9) | (12U << 5) | 31U)
  assert_eq(t1, (23U << 11) | (59U << 5) | 29U)
  for r in [(-1L, 0L), (5L, 4L), (0L, 9223372036854775807L)] {
    t_ia0(@zip.ByteRange::new(r.0, r.1))
  }
  let br = @zip.ByteRange::new(10L, 19L).unwrap()
  assert_eq(br.length(), 10L)
  assert_eq(br.to_http_range_header(), "bytes=10-19")
  t_ia0(@zip.plan_tail_probe(21L))
  t_ia0(@zip.plan_tail_probe(22L, tail_bytes=21L))
  let tp = @zip.plan_tail_probe(22L).unwrap()
  assert_eq(tp, @zip.ByteRange::new(0L, 21L).unwrap())
  let tp2 = @zip.plan_tail_probe(100000L, tail_bytes=100L).unwrap()
  assert_eq(tp2, @zip.ByteRange::new(99900L, 99999L).unwrap())
  let raw = @zip.encode_store_zip([@zip.ZipInputEntry::new("a.txt", b"abc")]).unwrap()
  let total = raw.length().to_int64()
  t_eocd_bad(21L, 0L, raw[:])
  t_eocd_bad(total, -1L, raw[:])
  t_eocd_bad(total, 1L, raw[:])
  t_eocd_bad(total, 0L, raw[0:raw.length() - 1])
  let meta = zparse(raw).entries()[0]
  t_ia0(@zip.plan_entry_fetch(meta, 0L))
  t_ia_res(@zip.plan_entry_fetch(meta, total, lfh_extra_slack=-1L), "")
  let fetch = @zip.plan_entry_fetch(meta, total, cd_offset=total - 22L).unwrap()
  assert_eq(fetch.start, meta.local_header_offset)
  assert_true(fetch.end_inclusive < total - 22L)
  t_te_res(@zip.plan_lfh_header_probe(meta, 0L), "")
  let probe = @zip.plan_lfh_header_probe(meta, total).unwrap()
  assert_eq(probe.start, meta.local_header_offset)
  let lfh_len = (probe.end_inclusive - probe.start + 1L).to_int()
  let lo = meta.local_header_offset.to_int()
  let lfh_slice = raw[lo:lo + lfh_len]
  assert_eq(
    @zip.parse_lfh_data_offset(meta, lfh_slice[:], cd_offset=total - 22L),
    Ok(meta.data_offset),
  )
  let doff = meta.data_offset
  t_te_res(
    @zip.parse_lfh_data_offset(meta, lfh_slice[:], cd_offset=doff - 1L),
    "",
  )
  for
    r in [(meta.data_offset, 0L, 0L), (meta.data_offset, 0L, 4L), (-1L, 0L, 1L)] {
    t_psr_te(meta, r.0, r.1, r.2)
  }
  let mr = @zip.plan_store_member_range(meta, meta.data_offset, 1L, 2L).unwrap()
  assert_eq(mr.start, meta.data_offset + 1L)
  assert_eq(mr.end_inclusive, meta.data_offset + 2L)
  let big = { ..meta, local_header_offset: 9223372036854775800L, }
  t_psr_te(big, 9223372036854775800L, 10L, 1L)
  t_ext(meta, -1L, raw[:])
  t_ext(meta, 1L, raw[:])
  t_ext(meta, 0L, raw[0:meta.local_header_offset.to_int()][:], te=true)
  t_ext(meta, 0L, raw[:], cd=Some(meta.data_offset), te=true)
}
