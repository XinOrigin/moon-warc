///|
fn t_w16s(buf : @buffer.Buffer, vs : Array[Int32]) -> Unit {
  for v in vs {
    buf.write_uint16_le(v.to_uint16())
  }
}

///|
fn t_w32s(buf : @buffer.Buffer, vs : Array[UInt32]) -> Unit {
  for v in vs {
    buf.write_uint_le(v)
  }
}

///|
fn t_w64s(buf : @buffer.Buffer, vs : Array[Int64]) -> Unit {
  for v in vs {
    buf.write_int64_le(v)
  }
}

///|
fn t_next(state : UInt64) -> UInt64 {
  state * 6364136223846793005UL + 1442695040888963407UL
}

///|
fn t_pick(state : UInt64, n : Int32) -> Int32 {
  ((state >> 33).to_int() % n + n) % n
}

///|
fn t_bytes(len : Int32, seed : UInt64) -> Bytes {
  let mut state = seed
  Bytes::makei(len, fn(_i) {
    state = t_next(state)
    ((state >> 33) & 0xffUL).to_int().to_byte()
  })
}

///|
fn t_gen_entries(
  seed : Int32,
  count : Int32,
  pool : Array[String],
  max_len : Int32,
) -> (Array[@zip.ZipInputEntry], Array[Bytes]) {
  let mut state = (seed.to_uint64() + 1UL) * 0x9e3779b97f4a7c15UL
  let entries : Array[@zip.ZipInputEntry] = []
  let payloads : Array[Bytes] = []
  for i in 0..<count {
    state = t_next(state)
    let len = if i == 0 && seed % 4 == 0 { 0 } else { t_pick(state, max_len) }
    state = t_next(state)
    let payload = t_bytes(len, state ^ 0x123456789abcdefUL)
    state = t_next(state)
    let name = pool[t_pick(state, pool.length())] + "-\{seed}-\{i}"
    state = t_next(state)
    let mt = (state & 0xffffUL).to_int().reinterpret_as_uint()
    state = t_next(state)
    let md = (state & 0xffffUL).to_int().reinterpret_as_uint()
    entries.push(
      @zip.ZipInputEntry::new(name, payload, mod_time=mt, mod_date=md),
    )
    payloads.push(payload)
  }
  (entries, payloads)
}

///|
fn t_set(src : Bytes, idx : Int32, value : Byte) -> Bytes {
  let out = @buffer.Buffer()
  out.write_bytesview(src[0:idx][:])
  out.write_byte(value)
  out.write_bytesview(src[idx + 1:][:])
  out.to_bytes()
}

///|
fn t_flip(src : Bytes, idx : Int32) -> Bytes {
  t_set(src, idx, (src[idx].to_int() ^ 0x01).to_byte())
}

///|
fn t_append_comment(zip : Bytes, comment : Bytes) -> Bytes {
  let out = @buffer.Buffer()
  out.write_bytesview(zip[0:zip.length() - 2][:])
  t_w16s(out, [comment.length()])
  out.write_bytesview(comment[:])
  out.to_bytes()
}

///|
fn t_u64_bytes(v : Int64) -> Bytes {
  let out = @buffer.Buffer()
  t_w64s(out, [v])
  out.to_bytes()
}

///|
fn t_extra_raw(id : Int32, size : Int32, payload : Bytes) -> Bytes {
  let out = @buffer.Buffer()
  t_w16s(out, [id, size])
  out.write_bytesview(payload[:])
  out.to_bytes()
}

///|
fn t_extra_field(id : Int32, payload : Bytes) -> Bytes {
  t_extra_raw(id, payload.length(), payload)
}

///|
fn t_z64_extra(
  uncomp? : Int64,
  comp? : Int64,
  lfh_off? : Int64,
  disk? : UInt32,
) -> Bytes {
  let payload = @buffer.Buffer()
  for v in [uncomp, comp, lfh_off] {
    if v is Some(x) {
      payload.write_bytesview(t_u64_bytes(x)[:])
    }
  }
  if disk is Some(v) {
    t_w32s(payload, [v])
  }
  t_extra_field(0x0001, payload.to_bytes())
}

///|
fn t_slice(raw : Bytes, range : @zip.ByteRange) -> BytesView {
  raw[range.start.to_int():(range.end_inclusive + 1L).to_int()]
}

///|
fn t_raw_zip(entries : Array[(String, Bytes)]) -> Bytes {
  let out = @buffer.Buffer()
  let recs : Array[(Bytes, UInt32, UInt32, UInt32)] = []
  let mut cursor = 0
  for entry in entries {
    let (name, data) = entry
    let nb = @utf8.encode(name)
    let crc = @gzip.crc32(data)
    let sz = data.length().reinterpret_as_uint()
    let lfh_off = cursor.reinterpret_as_uint()
    t_w32s(out, [0x04034b50U])
    t_w16s(out, [20, 0x0800, 0, 0, 0x0021])
    t_w32s(out, [crc, sz, sz])
    t_w16s(out, [nb.length(), 0])
    out.write_bytesview(nb[:])
    out.write_bytesview(data[:])
    cursor = cursor + 30 + nb.length() + data.length()
    recs.push((nb, crc, sz, lfh_off))
  }
  let cd_offset = cursor.reinterpret_as_uint()
  let mut cd_size = 0
  for r in recs {
    t_w32s(out, [0x02014b50U])
    t_w16s(out, [0x0314, 20, 0x0800, 0, 0, 0x0021])
    t_w32s(out, [r.1, r.2, r.2])
    t_w16s(out, [r.0.length(), 0, 0, 0, 0])
    t_w32s(out, [0x81a40000U, r.3])
    out.write_bytesview(r.0[:])
    cd_size = cd_size + 46 + r.0.length()
  }
  t_w32s(out, [0x06054b50U])
  t_w16s(out, [0, 0, entries.length(), entries.length()])
  t_w32s(out, [cd_size.reinterpret_as_uint(), cd_offset])
  t_w16s(out, [0])
  out.to_bytes()
}

///|
fn t_zip(
  name : String,
  payload : Bytes,
  ln~ : String = "",
  crc~ : UInt32? = None,
  lf~ : Int32 = 0x0800,
  cf~ : Int32 = 0x0800,
  lm~ : Int32 = 0,
  cm~ : Int32 = 0,
  lr~ : UInt32? = None,
  lc~ : UInt32? = None,
  lu~ : UInt32? = None,
  cc~ : UInt32? = None,
  cu~ : UInt32? = None,
  ul~ : Int32? = None,
  le~ : Bytes = b"",
  ce~ : Bytes = b"",
  co~ : UInt32? = None,
  ds~ : Int32 = 0,
  dn~ : Int32 = 0,
  dd~ : Int32 = 0,
  de~ : Int32? = None,
  ec~ : Int32? = None,
  es~ : UInt32? = None,
  eo~ : UInt32? = None,
  ct~ : Bytes = b"",
  z64~ : Bool = false,
  zr~ : Int64 = 44L,
  zg~ : Bytes = b"",
  zd~ : UInt32 = 0U,
  zc~ : UInt32 = 0U,
  ze~ : Int64 = 1L,
  zt~ : Int64 = 1L,
  zs~ : Int64? = None,
  zo~ : Int64? = None,
  zx~ : Int64? = None,
  zq~ : UInt32 = 1U,
  zw~ : UInt32 = 0U,
  v~ : Bool = false,
) -> Bytes {
  let l_n = if ln.is_empty() { name } else { ln }
  let l_nb = @utf8.encode(l_n)
  let c_nb = @utf8.encode(name)
  let r_crc = crc.unwrap_or(@gzip.crc32(payload))
  let r_comp = payload.length().reinterpret_as_uint()
  let r_unc = ul.unwrap_or(payload.length()).reinterpret_as_uint()
  let l_c = lc.unwrap_or(r_comp)
  let l_u = lu.unwrap_or(r_unc)
  let c_c = cc.unwrap_or(r_comp)
  let c_u = cu.unwrap_or(r_unc)
  let l_cr = lr.unwrap_or(r_crc)
  let c_lo = co.unwrap_or(0U)
  let ver = if v { 45 } else { 20 }
  let c_ver = if v { 0x032d } else { 0x0314 }
  let out = @buffer.Buffer()
  t_w32s(out, [0x04034b50U])
  t_w16s(out, [ver, lf, lm, 0, 0x0021])
  t_w32s(out, [l_cr, l_c, l_u])
  t_w16s(out, [l_nb.length(), le.length()])
  out.write_bytesview(l_nb[:])
  out.write_bytesview(le[:])
  out.write_bytesview(payload[:])
  let c_off = (30 + l_nb.length() + le.length() + payload.length()).to_int64()
  t_w32s(out, [0x02014b50U])
  t_w16s(out, [c_ver, ver, cf, cm, 0, 0x0021])
  t_w32s(out, [r_crc, c_c, c_u])
  t_w16s(out, [c_nb.length(), ce.length(), 0, ds, 0])
  t_w32s(out, [0x81a40000U, c_lo])
  out.write_bytesview(c_nb[:])
  out.write_bytesview(ce[:])
  out.write_bytesview(ct[:])
  let c_sz = (46 + c_nb.length() + ce.length() + ct.length()).to_int64()
  if z64 {
    let z_o = c_off + c_sz
    t_w32s(out, [0x06064b50U])
    t_w64s(out, [zr])
    t_w16s(out, [0x032d, 45])
    t_w32s(out, [zd, zc])
    let z_sz = zs.unwrap_or(c_sz)
    let z_of = zo.unwrap_or(c_off)
    t_w64s(out, [ze, zt, z_sz, z_of])
    out.write_bytesview(zg[:])
    t_w32s(out, [0x07064b50U, zw])
    t_w64s(out, [zx.unwrap_or(z_o)])
    t_w32s(out, [zq])
  }
  let d_ent = de.unwrap_or(if z64 { 0xffff } else { 1 })
  let e_cnt = ec.unwrap_or(if z64 { 0xffff } else { 1 })
  let sz_u = c_sz.to_int().reinterpret_as_uint()
  let off_u = c_off.to_int().reinterpret_as_uint()
  let es_u = es.unwrap_or(if z64 { 0xffffffffU } else { sz_u })
  let eo_u = eo.unwrap_or(if z64 { 0xffffffffU } else { off_u })
  t_w32s(out, [0x06054b50U])
  t_w16s(out, [dn, dd, d_ent, e_cnt])
  t_w32s(out, [es_u, eo_u])
  t_w16s(out, [0])
  out.to_bytes()
}

///|
fn t_z64_tail(
  rs : Int64,
  gap : Bytes,
  de : Int32,
  ec : Int32,
  off : Int64,
  cds : Int64,
  cdo : Int64,
) -> Bytes {
  let b = @buffer.Buffer()
  t_w32s(b, [0x06064b50U])
  t_w64s(b, [rs])
  t_w16s(b, [0x032d, 45])
  t_w32s(b, [0U, 0U])
  t_w64s(b, [1L, 1L, cds, cdo])
  b.write_bytesview(gap[:])
  t_w32s(b, [0x07064b50U, 0U])
  t_w64s(b, [off])
  t_w32s(b, [1U])
  t_w32s(b, [0x06054b50U])
  t_w16s(b, [0, 0, de, ec])
  t_w32s(b, [0xffffffffU, 0xffffffffU])
  t_w16s(b, [0])
  b.to_bytes()
}

///|
fn zparse(raw : BytesView) -> @zip.ZipArchive {
  @zip.ZipArchive::parse(raw).unwrap()
}

///|
fn t_enc_err(name : String) -> Bool {
  @zip.encode_store_zip([@zip.ZipInputEntry::new(name, b"x")])
  is Err(@zip.InvalidPath(_))
}

///|
fn t_remote(raw : Bytes, name : String) -> Result[Bytes, @zip.ZipError] {
  let total = raw.length().to_int64()
  let plan = match @zip.parse_remote_eocd(total, 0L, raw[:]) {
    Ok(p) => p
    Err(e) => return Err(e)
  }
  let entries = match
    @zip.parse_remote_central_directory(t_slice(raw, plan.cd_range), plan) {
    Ok(es) => es
    Err(e) => return Err(e)
  }
  for e in entries {
    if e.name == name {
      return @zip.extract_from_lfh_window(
        e,
        0L,
        raw[:],
        cd_offset=plan.cd_offset,
      ).map(fn(r) { r.0 })
    }
  }
  Err(@zip.InvalidPath("missing \{name}"))
}

///|
fn t_remote_entries(
  raw : Bytes,
) -> (@zip.ZipRemoteDirPlan, Array[@zip.ZipEntryMeta]) {
  let p = @zip.parse_remote_eocd(raw.length().to_int64(), 0L, raw[:]).unwrap()
  let es = @zip.parse_remote_central_directory(t_slice(raw, p.cd_range), p).unwrap()
  (p, es)
}

///|
fn t_parity(
  raw : Bytes,
  name : String,
  expected : Bytes,
  ok~ : Bool = true,
) -> Unit raise {
  let local_res : Result[Bytes, @zip.ZipError] = match
    @zip.ZipArchive::parse(raw) {
    Ok(z) => z.extract(name)
    Err(e) => Err(e)
  }
  let remote_res = t_remote(raw, name)
  if ok {
    assert_eq(local_res, Ok(expected))
    assert_eq(remote_res, Ok(expected))
    let z = zparse(raw)
    assert_eq(z.extract_view(name).unwrap().to_owned(), expected)
    assert_eq(z.find(name).unwrap().name, name)
  } else if !(local_res is Err(@zip.InvalidArchive(_))) ||
    !(remote_res is Err(@zip.InvalidArchive(_))) {
    fail("expected symmetric InvalidArchive")
  }
}

///|
fn t_def(
  name : String,
  plain : Bytes,
  level~ : Int32 = 6,
  deflated~ : Bytes? = None,
  crc~ : UInt32? = None,
  ul~ : Int32? = None,
  lf~ : Int32 = 0x0800,
  cf~ : Int32 = 0x0800,
  lr~ : UInt32? = None,
  lc~ : UInt32? = None,
  lu~ : UInt32? = None,
) -> Bytes {
  let d = deflated.unwrap_or(@gzip.deflate_raw(plain, level~))
  let c = crc.unwrap_or(@gzip.crc32(plain))
  let u = ul.unwrap_or(plain.length())
  t_zip(name, d, lm=8, cm=8, crc=Some(c), ul=Some(u), lf~, cf~, lr~, lc~, lu~)
}

///|
fn t_z64s(
  name : String,
  payload : Bytes,
  lc~ : UInt32? = Some(0xffffffffU),
  lu~ : UInt32? = Some(0xffffffffU),
  cc~ : UInt32? = Some(0xffffffffU),
  cu~ : UInt32? = Some(0xffffffffU),
  le~ : Bytes = b"",
  ce~ : Bytes = b"",
  lf~ : Int32 = 0x0800,
  cf~ : Int32 = 0x0800,
  lr~ : UInt32? = None,
  co~ : UInt32? = None,
  ds~ : Int32 = 0,
) -> Bytes {
  t_zip(
    name,
    payload,
    v=true,
    lc~,
    lu~,
    cc~,
    cu~,
    le~,
    ce~,
    lf~,
    cf~,
    lr~,
    co~,
    ds~,
  )
}

///|
fn t_b3(
  name : String,
  payload : Bytes,
  lr~ : UInt32? = Some(0U),
  lc~ : UInt32? = Some(0U),
  lu~ : UInt32? = Some(0U),
) -> Bytes {
  t_zip(name, payload, v=true, lf=0x0808, cf=0x0808, lr~, lc~, lu~)
}

///|
fn t_store_entry(
  z : @zip.ZipArchive,
  meta : @zip.ZipEntryMeta,
  entry : @zip.ZipInputEntry,
  payload : Bytes,
  off : Int32,
  take : Int32,
  raw : Bytes,
  check_remote~ : Bool = false,
) -> Unit raise {
  let n = meta.name
  let pl = payload.length()
  let pl64 = pl.to_int64()
  assert_eq(n, entry.name)
  assert_eq(meta.compression_method, 0)
  assert_eq(meta.gp_flags, 0x0800)
  assert_eq(meta.extra_field_length, 0)
  assert_eq(meta.compressed_size, pl64)
  assert_eq(meta.uncompressed_size, pl64)
  assert_eq(meta.crc32, @gzip.crc32(payload))
  let nl = @utf8.encode(n).length().to_int64()
  assert_eq(meta.data_offset, meta.local_header_offset + 30L + nl)
  assert_eq(z.extract(n), Ok(payload))
  assert_eq(z.extract_view(n).unwrap().to_owned(), payload)
  if check_remote {
    assert_eq(t_remote(raw, n), Ok(payload))
  }
  assert_eq(z.find(n).unwrap(), meta)
  let off64 = off.to_int64()
  let take64 = take.to_int64()
  let rng = payload[off:off + take].to_owned()
  assert_eq(z.read_range(n, off64, take64), Ok(rng))
  assert_eq(z.read_range_view(n, off64, take64).unwrap().to_owned(), rng)
  for r in [(-1L, 1L), (0L, -1L), (pl64 + 1L, 0L), (0L, pl64 + 1L)] {
    t_te(z.read_range(n, r.0, r.1))
  }
  assert_eq(z.extract(n, max_output_bytes=pl), Ok(payload))
  if pl > 0 {
    t_lim(z.extract(n, max_output_bytes=pl - 1))
  }
  assert_eq(z.extract(n, max_output_bytes=-1), Ok(payload))
}

///|
fn t_ia(raw : Bytes) -> Unit raise {
  assert_true(@zip.ZipArchive::parse(raw) is Err(@zip.InvalidArchive(_)))
}

///|
fn[T] t_ia0(r : Result[T, @zip.ZipError]) -> Unit raise {
  assert_true(r is Err(@zip.InvalidArchive(_)))
}

///|
fn[T] t_ip(r : Result[T, @zip.ZipError]) -> Unit raise {
  assert_true(r is Err(@zip.InvalidPath(_)))
}

///|
fn[T] t_te(r : Result[T, @zip.ZipError]) -> Unit raise {
  assert_true(r is Err(@zip.TruncatedEntry(_)))
}

///|
fn[T] t_crc(r : Result[T, @zip.ZipError]) -> Unit raise {
  assert_true(r is Err(@zip.ChecksumMismatch(_)))
}

///|
fn[T] t_lim(r : Result[T, @zip.ZipError]) -> Unit raise {
  assert_true(r is Err(@zip.DecompressError(@gzip.LimitExceeded(_))))
}

///|
fn t_um_r(raw : Bytes, name : String, m : Int32) -> Unit raise {
  match t_remote(raw, name) {
    Err(@zip.UnsupportedMethod(x)) => assert_eq(x, m)
    _ => fail("expected UnsupportedMethod")
  }
}

///|
fn[T] t_um(r : Result[T, @zip.ZipError], m : Int32) -> Unit raise {
  match r {
    Err(@zip.UnsupportedMethod(x)) => assert_eq(x, m)
    _ => fail("expected UnsupportedMethod")
  }
}

///|
fn[T] t_ia_res(r : Result[T, @zip.ZipError], msg : String) -> Unit raise {
  match r {
    Err(@zip.InvalidArchive(m)) => assert_true(m.contains(msg))
    _ => fail("expected InvalidArchive")
  }
}

///|
fn[T] t_te_res(r : Result[T, @zip.ZipError], msg : String) -> Unit raise {
  match r {
    Err(@zip.TruncatedEntry(m)) => assert_true(m.contains(msg))
    _ => fail("expected TruncatedEntry")
  }
}

///|
fn t_eocd_bad(total : Int64, start : Int64, raw : BytesView) -> Unit raise {
  assert_true(
    @zip.parse_remote_eocd(total, start, raw) is Err(@zip.InvalidArchive(_)),
  )
}

///|
fn t_psr_te(
  meta : @zip.ZipEntryMeta,
  off : Int64,
  start : Int64,
  len : Int64,
  cd~ : Int64? = None,
) -> Unit raise {
  let r = match cd {
    Some(c) => @zip.plan_store_member_range(meta, off, start, len, cd_offset=c)
    None => @zip.plan_store_member_range(meta, off, start, len)
  }
  assert_true(r is Err(@zip.TruncatedEntry(_)))
}

///|
fn t_ext(
  meta : @zip.ZipEntryMeta,
  off : Int64,
  raw : BytesView,
  cd~ : Int64? = None,
  te~ : Bool = false,
) -> Unit raise {
  let r = match cd {
    Some(c) => @zip.extract_from_lfh_window(meta, off, raw, cd_offset=c)
    None => @zip.extract_from_lfh_window(meta, off, raw)
  }
  if te {
    assert_true(r is Err(@zip.TruncatedEntry(_)))
  } else {
    assert_true(r is Err(@zip.InvalidArchive(_)))
  }
}

///|
fn t_remote_ok(m : Bytes) -> Bool {
  match @zip.parse_remote_eocd(m.length().to_int64(), 0L, m[:]) {
    Ok(p) => {
      let cs = p.cd_range.start.to_int()
      let ce = (p.cd_range.end_inclusive + 1L).to_int()
      if cs >= 0 && ce <= m.length() && cs <= ce {
        match @zip.parse_remote_central_directory(m[cs:ce], p) {
          Ok(es) =>
            es.all(fn(e) {
              @zip.extract_from_lfh_window(e, 0L, m[:], cd_offset=p.cd_offset)
              is Ok(_)
            })
          Err(_) => false
        }
      } else {
        false
      }
    }
    Err(_) => false
  }
}

///|
fn t_cd_res(raw : Bytes) -> Result[Array[@zip.ZipEntryMeta], @zip.ZipError] {
  let p = match @zip.parse_remote_eocd(raw.length().to_int64(), 0L, raw[:]) {
    Ok(p) => p
    Err(e) => return Err(e)
  }
  @zip.parse_remote_central_directory(t_slice(raw, p.cd_range), p)
}

///|
fn t_eocd_ia(raw : Bytes, msg : String) -> Unit raise {
  match @zip.parse_remote_eocd(raw.length().to_int64(), 0L, raw[:]) {
    Err(@zip.InvalidArchive(m)) => assert_true(m.contains(msg))
    _ => fail("expected InvalidArchive")
  }
}

///|
fn t_mut_local(m : Bytes) -> Unit {
  match @zip.ZipArchive::parse(m) {
    Ok(z) =>
      for meta in z.entries() {
        ignore(z.extract(meta.name))
        ignore(z.read_range(meta.name, 0L, 1L))
      }
    Err(_) => ()
  }
}

///|
fn t_mut_remote(m : Bytes) -> Unit {
  let total = m.length().to_int64()
  match @zip.parse_remote_eocd(total, 0L, m[:]) {
    Ok(plan) => {
      let cs = plan.cd_range.start.to_int()
      let ce = (plan.cd_range.end_inclusive + 1L).to_int()
      if cs >= 0 && ce <= m.length() && cs <= ce {
        match @zip.parse_remote_central_directory(m[cs:ce], plan) {
          Ok(es) =>
            for e in es {
              ignore(
                @zip.extract_from_lfh_window(
                  e,
                  0L,
                  m[:],
                  cd_offset=plan.cd_offset,
                ),
              )
              ignore(@zip.plan_entry_fetch(e, total, cd_offset=plan.cd_offset))
              ignore(@zip.plan_lfh_header_probe(e, total))
            }
          Err(_) => ()
        }
      }
    }
    Err(_) => ()
  }
}

///|
fn t_tail_checks(m : Bytes, cd_len~ : Int32? = None) -> Unit raise {
  let total = m.length().to_int64()
  for tail_bytes in [22L, 40L, 56L, 76L, 100L, 200L, total] {
    match @zip.plan_tail_probe(total, tail_bytes~) {
      Ok(range) =>
        match @zip.parse_remote_eocd(total, range.start, t_slice(m, range)) {
          Ok(plan) => {
            assert_true(plan.cd_offset >= 0L)
            assert_true(plan.cd_size > 0L)
            assert_true(plan.cd_offset + plan.cd_size <= plan.cd_upper_bound)
            assert_true(plan.cd_range.start == plan.cd_offset)
            assert_true(
              plan.cd_range.end_inclusive == plan.cd_offset + plan.cd_size - 1L,
            )
            if plan.cd_in_tail {
              if cd_len is Some(n) {
                let es = @zip.parse_remote_central_directory(
                  t_slice(m, plan.cd_range),
                  plan,
                ).unwrap()
                assert_eq(es.length(), n)
              }
            }
          }
          Err(_) => ()
        }
      Err(_) => ()
    }
  }
}

///|
test "encode_store_zip produces ReplayWeb.page zero-RTT layout and round-trips via ZipArchive::parse" {
  let e1 = @gzip.compress(b"member-1-warc-payload", level=6)
  let e2 = b"{\"profile\":\"data-package\",\"wacz_version\":\"1.1.1\"}\n"
  let (mt, md) = @zip.dos_date_time(2026, 12, 4, 1, 30, 0)
  let raw = @zip.encode_store_zip([
    @zip.ZipInputEntry::new(
      "archive/data.warc.gz",
      e1,
      mod_time=mt,
      mod_date=md,
    ),
    @zip.ZipInputEntry::new("datapackage.json", e2, mod_time=mt, mod_date=md),
  ]).unwrap()
  let z = zparse(raw)
  let es = z.entries()
  assert_eq(es.length(), 2)
  assert_eq(es[0].name, "archive/data.warc.gz")
  assert_eq(es[0].compression_method, 0)
  assert_eq(es[0].gp_flags, 0x0800)
  assert_eq(es[0].extra_field_length, 0)
  assert_eq(es[0].data_offset, es[0].local_header_offset + 30L + 20L)
  assert_eq(z.extract("archive/data.warc.gz"), Ok(e1))
  assert_eq(z.extract("datapackage.json"), Ok(e2))
  let range = z
    .read_range("archive/data.warc.gz", 0L, e1.length().to_int64())
    .unwrap()
  assert_eq(range, e1)
  assert_eq(@gzip.decompress(range), Ok(b"member-1-warc-payload"))
}

///|
test "dos_date_time clamps pre-1980 dates to 0x0021 and rejects path traversal or bad CRC" {
  assert_eq(@zip.dos_date_time(1970, 1, 1, 0, 0, 0), (0U, 0x0021U))
  for name in ["../evil", "/abs"] {
    assert_true(t_enc_err(name))
  }
  t_ip(
    @zip.encode_store_zip([
      @zip.ZipInputEntry::new("a.txt", b"1"),
      @zip.ZipInputEntry::new("a.txt", b"2"),
    ]),
  )
  let ok = @zip.encode_store_zip([
    @zip.ZipInputEntry::new("hello.txt", b"world"),
  ]).unwrap()
  let idx = zparse(ok).find("hello.txt").unwrap().data_offset.to_int()
  let bad = t_set(ok, idx, (ok[idx].to_int() ^ 0xff).to_byte())
  t_crc(zparse(bad).extract("hello.txt"))
}

///|
test "P0-02: ZipArchive::parse rejects duplicate ZIP entry names" {
  let ok = t_raw_zip([("a.txt", b"first"), ("b.txt", b"second")])
  assert_eq(zparse(ok).entries().length(), 2)
  let dup = t_raw_zip([("dup.txt", b"first"), ("dup.txt", b"second")])
  match @zip.ZipArchive::parse(dup) {
    Err(@zip.InvalidPath(msg)) => assert_true(msg.contains("duplicate"))
    _ => fail("expected InvalidPath for duplicate ZIP entry names")
  }
}

///|
test "P0-04: ZipArchive::parse rejects path traversal and unsafe entry names" {
  for bad in ["../escape.txt", "/abs.txt", "a\\b.txt", "a/./b.txt"] {
    t_ip(@zip.ZipArchive::parse(t_raw_zip([(bad, b"payload")])))
  }
}

///|
test "P1-05: ZipArchive::parse validates encryption, STORE sizes, LFH/CDFH consistency, and LFH extra field" {
  let cases : Array[(Bytes, String)] = [
    (t_zip("enc.txt", b"secret", lf=0x0001, cf=0x0001), "encrypted"),
    (
      t_zip(
        "sz.txt",
        b"hello",
        lc=Some(5U),
        cc=Some(5U),
        lu=Some(10U),
        cu=Some(10U),
      ),
      "size mismatch",
    ),
    (t_zip("b.txt", b"hello", ln="a.txt"), "filename mismatch"),
    (t_zip("m.txt", b"hello", lm=8, cm=0), "compression method mismatch"),
  ]
  for c in cases {
    t_ia_res(@zip.ZipArchive::parse(c.0), c.1)
  }
  let payload = b"payload-after-lfh-extra"
  let raw = t_zip("extra.txt", payload, le=b"\x99\x99\x02\x00\xaa\xbb")
  let z = zparse(raw)
  assert_eq(z.find("extra.txt").unwrap().extra_field_length, 6)
  assert_eq(z.extract("extra.txt"), Ok(payload))
}

///|
test "P1-06: ZipArchive::parse rejects multi-disk EOCD, trailing CD bytes, and missing ZIP64 extra" {
  let cases : Array[(Bytes, String)] = [
    (t_zip("a.txt", b"hi", dn=1), "multi-disk"),
    (t_zip("a.txt", b"hi", ct=b"\xde\xad\xbe\xef"), "trailing unparsed bytes"),
    (
      t_zip(
        "z64.txt",
        b"hi",
        lc=Some(2U),
        cc=Some(2U),
        lu=Some(0xffffffffU),
        cu=Some(0xffffffffU),
      ),
      "0x0001",
    ),
  ]
  for c in cases {
    t_ia_res(@zip.ZipArchive::parse(c.0), c.1)
  }
}

///|
test "P1-07: ZipArchive enforces STORE max_output_bytes, DEFLATE trailing bytes, and mod_date mask" {
  let p64 = Bytes::makei(64, i => (65 + i % 26).to_byte())
  let sz = zparse(
    @zip.encode_store_zip([@zip.ZipInputEntry::new("a.txt", p64)]).unwrap(),
  )
  t_lim(sz.extract("a.txt", max_output_bytes=16))
  assert_eq(sz.extract("a.txt", max_output_bytes=64), Ok(p64))
  let plain = b"hello moon-warc deflate trailing check"
  let deflated = @gzip.deflate_raw(plain, level=6)
  assert_eq(
    zparse(t_def("d.txt", plain, deflated=Some(deflated))).extract("d.txt"),
    Ok(plain),
  )
  let trail = deflated + b"\x01\x02\x03\x04"
  let bad_raw = t_def("d.txt", plain, deflated=Some(trail))
  t_ia_res(zparse(bad_raw).extract("d.txt"), "trailing bytes")
  let masked = @zip.ZipInputEntry::new("a.txt", b"hi", mod_date=0x00010000U)
  assert_eq(masked.mod_date, 0x0021U)
  let mraw = @zip.encode_store_zip([masked]).unwrap()
  assert_eq(zparse(mraw).find("a.txt").unwrap().mod_date, 0x0021U)
  let raw_entry : @zip.ZipInputEntry = {
    name: "b.txt",
    data: b"ok",
    mod_time: 0x00010002U,
    mod_date: 0x00010000U,
  }
  let mraw2 = @zip.encode_store_zip([raw_entry]).unwrap()
  let m = zparse(mraw2).find("b.txt").unwrap()
  assert_eq(m.mod_date, 0x0021U)
  assert_eq(m.mod_time, 0x0002U)
}

///|
test "P2-06: ZipArchive::extract_view supports STORE and DEFLATE, max_output_bytes, and CRC checks" {
  let sp = b"zero-copy store payload 0123456789"
  let sraw = @zip.encode_store_zip([
    @zip.ZipInputEntry::new("hello.txt", sp),
    @zip.ZipInputEntry::new("empty.txt", b""),
  ]).unwrap()
  let sz = zparse(sraw)
  assert_eq(sz.extract_view("hello.txt").unwrap().to_owned(), sp)
  assert_eq(sz.extract("hello.txt"), Ok(sp))
  assert_eq(sz.extract_view("empty.txt").unwrap().to_owned(), b"")
  t_lim(sz.extract_view("hello.txt", max_output_bytes=8))
  let full = sz
    .extract_view("hello.txt", max_output_bytes=sp.length())
    .unwrap()
    .to_owned()
  assert_eq(full, sp)
  t_ip(sz.extract_view("missing.txt"))
  let padded = b"HEAD" + sraw + b"TAIL"
  let sub = zparse(padded[4:4 + sraw.length()])
  assert_eq(sub.extract_view("hello.txt").unwrap().to_owned(), sp)
  let idx = sz.find("hello.txt").unwrap().data_offset.to_int()
  let bad = t_set(sraw, idx, (sraw[idx].to_int() ^ 0xff).to_byte())
  t_crc(zparse(bad).extract_view("hello.txt"))
  let dp = b"deflated payload for zero-copy extract_view verification"
  let dz = zparse(t_def("d.txt", dp))
  assert_eq(dz.extract_view("d.txt").unwrap().to_owned(), dp)
  assert_eq(dz.extract("d.txt"), Ok(dp))
  t_lim(dz.extract_view("d.txt", max_output_bytes=8))
  let bad_crc = t_def("d.txt", dp, crc=Some(@gzip.crc32(dp) ^ 1U))
  t_crc(zparse(bad_crc).extract_view("d.txt"))
}

///|
test "P2-06: ZipArchive::read_range_view slices STORE entries zero-copy and rejects OOB or DEFLATE" {
  let payload = b"0123456789abcdef"
  let z = zparse(
    @zip.encode_store_zip([@zip.ZipInputEntry::new("archive/data.bin", payload)]).unwrap(),
  )
  let mid = z.read_range_view("archive/data.bin", 4L, 6L).unwrap()
  assert_eq(mid.length(), 6)
  assert_eq(mid.to_owned(), b"456789")
  assert_eq(z.read_range("archive/data.bin", 4L, 6L), Ok(b"456789"))
  let full = z.read_range_view("archive/data.bin", 0L, 16L).unwrap().to_owned()
  assert_eq(full, payload)
  let empty = z.read_range_view("archive/data.bin", 16L, 0L).unwrap().to_owned()
  assert_eq(empty, b"")
  for r in [(-1L, 4L), (0L, -1L), (12L, 5L), (17L, 0L)] {
    t_te(z.read_range_view("archive/data.bin", r.0, r.1))
  }
  t_ip(z.read_range_view("missing.bin", 0L, 1L))
  let plain = b"compressed-entry-for-range-check"
  let dz = zparse(t_def("archive/def.bin", plain))
  t_um(dz.read_range_view("archive/def.bin", 0L, 4L), 8)
  t_um(dz.read_range("archive/def.bin", 0L, 4L), 8)
}

///|
test "Muse-ZIP64-Diff: ZipArchive::parse and remote range_plan agree on D1..D9, Z-GAP, and controls" {
  let payload = b"wacz-zip64-differential-oracle"
  let sz = payload.length().to_int64()
  let z64 = t_z64_extra(uncomp=sz, comp=sz)
  let z64_u1 = t_z64_extra(uncomp=sz + 1L, comp=sz)
  let z64_c1 = t_z64_extra(uncomp=sz, comp=sz + 1L)
  let z64_one = t_extra_field(0x0001, t_u64_bytes(sz))
  let mixed = t_extra_raw(0x0001, 8, t_u64_bytes(sz)) +
    t_extra_field(0xcafe, b"\x00\x00\x00\x00")
  let raw24 = t_extra_raw(0x0001, 24, t_u64_bytes(sz) + t_u64_bytes(sz))
  let cases : Array[(Bytes, Bool)] = [
    (t_zip("a.bin", payload, v=true), true),
    (t_z64s("a.bin", payload, le=z64, ce=z64), true),
    (t_b3("a.bin", payload), true),
    (t_b3("a.bin", payload, lr=None, lc=None, lu=None), true),
    (t_zip("a.bin", payload, v=true, z64=true), true),
    (t_z64s("a.bin", payload, ce=z64), false),
    (t_b3("a.bin", payload, lr=Some(0xdeadbeefU), lc=None, lu=None), false),
    (t_b3("a.bin", payload, lr=None, lc=Some(999U), lu=Some(999U)), false),
    (t_z64s("a.bin", payload, le=z64_u1, ce=z64), false),
    (t_z64s("a.bin", payload, le=z64_c1, ce=z64), false),
    (t_z64s("a.bin", payload, lc=None, cc=None, le=mixed, ce=z64_one), false),
    (t_z64s("a.bin", payload, le=raw24, ce=z64), false),
    (t_zip("a.bin", payload, v=true, z64=true, zg=b"GAPBYTES"), false),
    (t_zip("a.bin", payload, v=true, z64=true, es=Some(999U)), false),
  ]
  for c in cases {
    t_parity(c.0, "a.bin", payload, ok=c.1)
  }
}
