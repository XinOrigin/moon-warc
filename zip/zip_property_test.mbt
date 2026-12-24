///|
test "zip property: random STORE archives round-trip metadata, extraction, and range slices" {
  let pool = [
    "a.txt", "dir/file.bin", "目录/文件.txt", "a b/c:d.bin", "deep/nested/path/leaf.dat",
    "x", "file-with-dots.v1.2.3",
  ]
  for seed in 0..<16 {
    let count = 1 + seed % 5
    let (entries, payloads) = t_gen_entries(seed, count, pool, 220)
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
      t_store_entry(
        z,
        metas[i],
        entries[i],
        payload,
        off,
        take,
        raw,
        check_remote=true,
      )
    }
    if count > 0 {
      t_ip(
        @zip.encode_store_zip([
          @zip.ZipInputEntry::new(entries[0].name, b"a"),
          @zip.ZipInputEntry::new(entries[0].name, b"b"),
        ]),
      )
    }
  }
  let ez = zparse(@zip.encode_store_zip([]).unwrap())
  assert_eq(ez.entries().length(), 0)
  let dz = zparse(t_raw_zip([("dir/", b"")]))
  assert_eq(dz.entries().length(), 1)
  assert_eq(dz.extract("dir/"), Ok(b""))
  t_ip(@zip.ZipArchive::parse(t_raw_zip([("dir/", b"x")])))
}

///|
test "zip property: random DEFLATE archives round-trip and reject trailing/CRC/size mismatches" {
  for seed in 0..<12 {
    let mut state = (seed.to_uint64() + 3UL) * 0xbf58476d1ce4e5b9UL
    state = t_next(state)
    let len = t_pick(state, 600)
    let plain = t_bytes(len, state ^ 0x7777777777777777UL)
    let deflated = @gzip.deflate_raw(plain, level=[0, 1, 6, 9][seed % 4])
    let name = "deflate-\{seed}.bin"
    let crc = @gzip.crc32(plain)
    let raw = t_def(name, plain, deflated=Some(deflated))
    let z = zparse(raw)
    assert_eq(z.extract(name), Ok(plain))
    assert_eq(z.extract_view(name).unwrap().to_owned(), plain)
    t_um(z.read_range(name, 0L, 1L), 8)
    assert_eq(z.extract(name, max_output_bytes=plain.length()), Ok(plain))
    if plain.length() > 0 {
      t_lim(z.extract(name, max_output_bytes=plain.length() - 1))
    }
    assert_eq(z.extract(name, max_output_bytes=-1), Ok(plain))
    assert_eq(t_remote(raw, name), Ok(plain))
    let tz = zparse(t_def(name, plain, deflated=Some(deflated + b"TRAILING")))
    t_ia0(tz.extract(name))
    let cz = zparse(
      t_def(name, plain, deflated=Some(deflated), crc=Some(crc ^ 1U)),
    )
    t_crc(cz.extract(name))
    let sz = zparse(
      t_def(name, plain, deflated=Some(deflated), ul=Some(plain.length() + 1)),
    )
    t_te(sz.extract(name))
    let d = fn(lf, cf, lr, lc, lu) {
      t_def(name, plain, deflated=Some(deflated), lf~, cf~, lr~, lc~, lu~)
    }
    let b3raw = d(0x0808, 0x0808, Some(0U), Some(0U), Some(0U))
    let b3z = zparse(b3raw)
    assert_eq(b3z.extract(name), Ok(plain))
    assert_eq(t_remote(b3raw, name), Ok(plain))
    t_ia(d(0x0800, 0x0808, None, None, None))
    let base = t_def(name, plain, deflated=Some(deflated))
    t_ia(t_set(base, 8, b'\x09'))
    t_ia(t_zip(name, plain, v=true, lf=0x0801, cf=0x0801))
    let method_raw = t_zip(name, plain, v=true, lm=93, cm=93)
    t_um(zparse(method_raw).extract(name), 93)
    t_um_r(method_raw, name, 93)
  }
}

///|
test "zip property: random bytes and mutations never panic and local/remote agree" {
  for len in [0, 1, 2, 4, 21, 22, 23, 46, 64, 128, 256] {
    let raw = t_bytes(len, (len.to_uint64() + 7UL) * 0x94d049bb133111ebUL)
    assert_true(@zip.ZipArchive::parse(raw) is Err(_))
  }
  let store_raw = @zip.encode_store_zip([
    @zip.ZipInputEntry::new("a.txt", b"alpha-payload"),
    @zip.ZipInputEntry::new("dir/b.bin", t_bytes(64, 42UL)),
  ]).unwrap()
  let plain = t_bytes(120, 99UL)
  let deflate_raw = t_def("d.bin", plain)
  let zip64_raw = t_zip("z64.bin", plain, v=true, z64=true)
  for raw in [store_raw, deflate_raw, zip64_raw] {
    for cut in 0..<raw.length() {
      assert_true(@zip.ZipArchive::parse(raw[0:cut]) is Err(_))
    }
    for i in 0..<raw.length() {
      let a = raw[0:i].to_owned()
      let b = raw[i:raw.length()].to_owned()
      for
        m in [
          a + raw[i + 1:raw.length()].to_owned(),
          a + b"\x00" + b,
          a + raw[i:i + 1].to_owned() + b,
        ] {
        match @zip.ZipArchive::parse(m) {
          Ok(z) =>
            for meta in z.entries() {
              match z.extract(meta.name) {
                Ok(payload) => assert_eq(t_remote(m, meta.name), Ok(payload))
                Err(_) => ()
              }
            }
          Err(_) => ()
        }
        t_tail_checks(m)
      }
    }
  }
  for raw in [store_raw, deflate_raw, zip64_raw] {
    for i in 0..<raw.length() {
      for m in [t_flip(raw, i), t_set(raw, i, b'\x00'), t_set(raw, i, b'\xff')] {
        t_mut_local(m)
        t_mut_remote(m)
      }
    }
  }
}

///|
test "zip property: ZIP64 EOCD extensible data, non-sentinel agreement, and multi-disk/high-bit rejection" {
  let payload = t_bytes(257, 0x7777777777777777UL)
  let name = "z64.bin"
  t_parity(
    t_zip(name, payload, v=true, z64=true, zr=48L, zg=b"\xaa\xbb\xcc\xdd"),
    name,
    payload,
  )
  let bad_gap = t_zip(name, payload, v=true, z64=true, zg=b"\xaa\xbb\xcc\xdd")
  t_ia(bad_gap)
  t_ia0(t_remote(bad_gap, name))
  let bad_size = t_zip(name, payload, v=true, z64=true, zr=43L)
  t_ia(bad_size)
  let cd_offset = (30 + 7 + payload.length()).to_int64()
  let cd_size = (46 + 7).to_int64()
  let es = cd_size.to_int().reinterpret_as_uint()
  let eo = cd_offset.to_int().reinterpret_as_uint()
  let agree = t_zip(
    name,
    payload,
    v=true,
    z64=true,
    de=Some(1),
    ec=Some(1),
    es=Some(es),
    eo=Some(eo),
  )
  t_parity(agree, name, payload)
  let disagree : Array[Bytes] = [
    t_zip(name, payload, v=true, z64=true, de=Some(2), ec=Some(2)),
    t_zip(name, payload, v=true, z64=true, de=Some(2), ec=Some(1)),
    t_zip(name, payload, v=true, z64=true, de=Some(1), ec=Some(2)),
    t_zip(name, payload, v=true, z64=true, es=Some(es + 1U)),
    t_zip(name, payload, v=true, z64=true, eo=Some(eo + 1U)),
    t_zip(name, payload, v=true, z64=true, dn=1),
    t_zip(name, payload, v=true, z64=true, dd=1),
  ]
  let multi : Array[Bytes] = [
    t_zip(name, payload, v=true, z64=true, zd=1U),
    t_zip(name, payload, v=true, z64=true, zc=1U),
    t_zip(name, payload, v=true, z64=true, ze=2L, zt=1L),
    t_zip(name, payload, v=true, z64=true, zw=1U),
    t_zip(name, payload, v=true, z64=true, zq=2U),
  ]
  let high = -9223372036854775807L - 1L
  let high_cases : Array[Bytes] = [
    t_zip(name, payload, v=true, z64=true, zs=Some(high)),
    t_zip(name, payload, v=true, z64=true, zo=Some(high)),
    t_zip(name, payload, v=true, z64=true, zt=high),
    t_zip(name, payload, v=true, z64=true, ze=high),
    t_zip(name, payload, v=true, z64=true, zr=high),
    t_zip(name, payload, v=true, z64=true, zx=Some(high)),
    t_zip(name, payload, v=true, z64=true, zs=Some(-1L)),
    t_zip(name, payload, v=true, z64=true, zo=Some(-1L)),
  ]
  for raw in disagree + multi + high_cases {
    t_ia(raw)
    t_ia0(t_remote(raw, name))
  }
  let z64_off = cd_offset + cd_size
  let loc_pos = z64_off + 56L
  t_parity(
    t_zip(name, payload, v=true, z64=true, zx=Some(z64_off)),
    name,
    payload,
  )
  for off in [loc_pos - 55L, z64_off - 1L, cd_offset] {
    t_ia(t_zip(name, payload, v=true, z64=true, zx=Some(off)))
  }
}

///|
test "zip property: ZIP64 extra-field sentinel combinations and truncation matrix" {
  let payload = t_bytes(37, 0x1111111111111111UL)
  let name = "z64-extra.bin"
  let sz = payload.length().to_int64()
  let s = Some(0xffffffffU)
  let par = fn(raw) -> Unit raise { t_parity(raw, name, payload) }
  let combos : Array[(UInt32?, UInt32?, UInt32?, Int32, Bytes)] = [
    (s, None, None, 0, t_z64_extra(uncomp=sz)),
    (None, s, None, 0, t_z64_extra(comp=sz)),
    (s, s, None, 0, t_z64_extra(uncomp=sz, comp=sz)),
    (s, None, s, 0, t_z64_extra(uncomp=sz, lfh_off=0L)),
    (None, s, s, 0, t_z64_extra(comp=sz, lfh_off=0L)),
    (s, s, s, 0, t_z64_extra(uncomp=sz, comp=sz, lfh_off=0L)),
    (None, None, None, 0xffff, t_z64_extra(disk=0U)),
    (s, None, None, 0xffff, t_z64_extra(uncomp=sz, disk=0U)),
    (s, s, s, 0xffff, t_z64_extra(uncomp=sz, comp=sz, lfh_off=0L, disk=0U)),
  ]
  for c in combos {
    let (cu, cc, co, ds, ce) = c
    par(t_zip(name, payload, v=true, cu~, cc~, co~, ds~, ce~))
  }
  let zc = fn(ce) { t_z64s(name, payload, lc=None, lu=None, ce~) }
  let zl = fn(le) { t_z64s(name, payload, cc=None, cu=None, le~) }
  let zlc = fn(le) { t_z64s(name, payload, lu=None, cc=None, cu=None, le~) }
  let zlu = fn(le) { t_z64s(name, payload, lc=None, cc=None, cu=None, le~) }
  let zcu = fn(ce) { t_z64s(name, payload, lc=None, lu=None, cc=None, ce~) }
  let zco = fn(co, ce) {
    t_z64s(name, payload, lc=None, lu=None, cc=None, cu=None, co~, ce~)
  }
  let zds = fn(ds, ce) {
    t_z64s(name, payload, lc=None, lu=None, cc=None, cu=None, ds~, ce~)
  }
  let unknown = t_extra_field(0x9999, b"\x01\x02\x03\x04")
  let good = t_z64_extra(uncomp=sz, comp=sz)
  par(zc(unknown + good))
  par(zc(good + t_extra_field(0x0001, b"\xff\xff")))
  t_ia(zc(t_extra_field(0x0001, b"\xff\xff") + good))
  let trunc : Array[Bytes] = [
    zcu(t_extra_field(0x0001, b"\x01\x02\x03\x04")),
    zco(s, t_extra_field(0x0001, b"\x01\x02\x03\x04")),
    zds(0xffff, t_extra_field(0x0001, b"")),
    zcu(b"PK"),
    zcu(t_extra_field(0x9999, b"\x01\x02") + b"\x01\x00\xff\xff"),
  ]
  for raw in trunc {
    t_ia(raw)
    t_ia0(t_remote(raw, name))
  }
  par(zl(unknown + good))
  par(zl(good + b"\xaa\xbb\xcc\xdd"))
  let big_extra = t_extra_field(
    0x0001,
    t_u64_bytes(sz) + t_u64_bytes(sz) + b"\x00\x00\x00\x00\x00\x00\x00\x00",
  )
  par(zl(big_extra))
  t_ia(zl(t_extra_field(0x0001, t_u64_bytes(sz))))
  par(zlc(good))
  par(zlu(good))
  t_ia(zlc(t_z64_extra(uncomp=sz, comp=sz + 1L)))
  let zb = fn(uncomp, comp) {
    t_z64s(
      name,
      payload,
      cc=None,
      cu=None,
      lf=0x0808,
      cf=0x0808,
      lr=Some(0U),
      le=t_z64_extra(uncomp~, comp~),
    )
  }
  for
    c in [
      (0L, sz, true),
      (sz, 0L, true),
      (0L, 0L, true),
      (0L, sz + 1L, false),
      (sz + 1L, 0L, false),
    ] {
    let raw = zb(c.0, c.1)
    if c.2 {
      par(raw)
    } else {
      t_ia(raw)
      t_ia0(t_remote(raw, name))
    }
  }
  par(zl(good))
  t_ia(zl(t_z64_extra(uncomp=0L, comp=0L)))
}

///|
test "zip property: remote plan validation, store member range bounds, and LFH extra slack retry" {
  let payload = b"0123456789abcdef"
  let plen = payload.length().to_int64()
  let raw = @zip.encode_store_zip([
    @zip.ZipInputEntry::new("archive/item.bin", payload),
  ]).unwrap()
  let entry = zparse(raw).entries()[0]
  let name_len = @utf8.encode(entry.name).length().to_int64()
  let cd_offset = raw.length().to_int64() - 22L
  let lfh_end = entry.local_header_offset + 30L + name_len
  let psr = fn(e, off, start, len, cd) {
    @zip.plan_store_member_range(e, off, start, len, cd_offset=cd)
  }
  let exp = @zip.ByteRange::new(
    entry.data_offset,
    entry.data_offset + plen - 1L,
  ).unwrap()
  assert_eq(psr(entry, lfh_end, 0L, plen, cd_offset), Ok(exp))
  t_psr_te(entry, entry.local_header_offset + 30L, 0L, plen, cd=Some(cd_offset))
  t_psr_te(entry, entry.data_offset - 1L, 0L, plen, cd=Some(cd_offset))
  let extra12 = b"\x01\x02\x03\x04\x05\x06\x07\x08\x09\x0a\x0b\x0c"
  let extra_raw = t_zip("archive/item.bin", payload, v=true, le=extra12)
  let eentry = zparse(extra_raw).entries()[0]
  let ecd = extra_raw.length().to_int64() - 22L
  assert_eq(eentry.extra_field_length, 12)
  assert_eq(
    psr(eentry, eentry.data_offset, 0L, plen, ecd).unwrap().start,
    eentry.data_offset,
  )
  t_psr_te(eentry, eentry.data_offset - 1L, 0L, plen, cd=Some(ecd))
  let single = t_zip("a", b"", v=true)
  let scd = (46 + 1).to_int64()
  let single_cd = single[30 + 1:30 + 1 + scd.to_int()]
  let big = 1_000_000L
  let big_end = big + scd - 1L
  let fp = fn(total, off, cub, range, tail) -> @zip.ZipRemoteDirPlan {
    {
      total_size: total,
      cd_offset: off,
      cd_size: scd,
      cd_upper_bound: cub,
      entry_count: 1L,
      cd_range: range,
      cd_in_tail: tail,
    }
  }
  let br = fn(a, b) { @zip.ByteRange::new(a, b).unwrap() }
  let forged = fp(0L, big, 0L, br(big, big_end), false)
  t_ia_res(@zip.parse_remote_central_directory(single_cd, forged), "")
  let forged_upper = fp(1000L, 10L, 50L, br(10L, 10L + scd - 1L), false)
  t_ia_res(@zip.parse_remote_central_directory(single_cd, forged_upper), "")
  let forged_range = fp(1000L, 0L, 1000L, br(1L, scd), true)
  t_ia_res(@zip.parse_remote_central_directory(single_cd, forged_range), "")
  let slack_raw = t_zip("slack.bin", payload, v=true, le=Bytes::make(300, b'e'))
  let total = slack_raw.length().to_int64()
  let (plan, entries) = t_remote_entries(slack_raw)
  let sentry = entries[0]
  let cd = plan.cd_offset
  let ext = fn(e : @zip.ZipEntryMeta, r : @zip.ByteRange) {
    @zip.extract_from_lfh_window(
      e,
      r.start,
      t_slice(slack_raw, r),
      cd_offset=cd,
    )
  }
  let fetch = @zip.plan_entry_fetch(sentry, total, cd_offset=cd).unwrap()
  t_te(ext(sentry, fetch))
  let retry = @zip.plan_entry_fetch(
    sentry,
    total,
    lfh_extra_slack=300L,
    cd_offset=cd,
  ).unwrap()
  let (out, data_off) = ext(sentry, retry).unwrap()
  assert_eq(out, payload)
  assert_eq(data_off, sentry.local_header_offset + 30L + 9L + 300L)
  let base = t_raw_zip([("real.txt", b"real-payload")])
  let fixed = t_append_comment(t_raw_zip([]), b"tail")
  let with_fake = t_append_comment(base, fixed)
  let zf = zparse(with_fake)
  assert_eq(zf.entries().length(), 1)
  assert_eq(zf.extract("real.txt"), Ok(b"real-payload"))
  assert_eq(t_remote(with_fake, "real.txt"), Ok(b"real-payload"))
}

///|
test "zip property: path validation fuzz, EOCD comments, and empty/method parity" {
  for
    bad in [
      "a\u{7f}b", "a\u{80}b", "a\u{9f}b", "a\u{0}b", "a\u{1f}b", "a\\b", "/abs",
      "a/../b", "a/./b", "a//b", "a/", "C:foo", "c:/foo", "Z:", "..", ".", "",
    ] {
    assert_true(t_enc_err(bad))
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
    assert_eq(zparse(raw).extract(ok), Ok(b"ok"))
  }
  let alphabet = "ab/..\\: \u{7f}\u{80}\u{9f}中文01-_"
  for seed in 0..<120 {
    let mut state = (seed.to_uint64() + 29UL) * 0x9e3779b97f4a7c15UL
    state = t_next(state)
    let len = t_pick(state, 12)
    let sb = StringBuilder()
    for _ in 0..<len {
      state = t_next(state)
      let idx = t_pick(state, alphabet.length())
      sb.write_char(alphabet[idx].to_int().to_char().unwrap())
    }
    let name = sb.to_string()
    match @zip.encode_store_zip([@zip.ZipInputEntry::new(name, b"x")]) {
      Ok(raw) => assert_eq(zparse(raw).extract(name), Ok(b"x"))
      Err(@zip.InvalidPath(_)) => ()
      Err(_) => fail("unexpected error kind for path validation")
    }
  }
  let base = t_raw_zip([("a.txt", b"alpha-payload")])
  for len in [0, 1, 21, 22, 100, 65535] {
    let raw = t_append_comment(base, Bytes::make(len, b'c'))
    assert_eq(zparse(raw).extract("a.txt"), Ok(b"alpha-payload"))
  }
  let over = t_append_comment(base, Bytes::make(65536, b'c'))
  assert_true(@zip.ZipArchive::parse(over) is Err(_))
  for extra in [b"\x00", b"x", b"PK\x05\x06"] {
    assert_true(@zip.ZipArchive::parse(base + extra) is Err(_))
  }
  let empty = @zip.encode_store_zip([]).unwrap()
  assert_eq(zparse(empty).entries().length(), 0)
  t_ia0(@zip.parse_remote_eocd(empty.length().to_int64(), 0L, empty[:]))
  let method_raw = t_zip("m.bin", b"data", v=true, lm=93, cm=93)
  assert_true(@zip.ZipArchive::parse(method_raw) is Ok(_))
  t_um_r(method_raw, "m.bin", 93)
}
