///|
test "encode_store_zip produces ReplayWeb.page zero-RTT layout and round-trips via ZipArchive::parse" {
  let e1_data = @gzip.compress(b"member-1-warc-payload", level=6)
  let e2_data = b"{\"profile\":\"data-package\",\"wacz_version\":\"1.1.1\"}\n"
  let (mt, md) = @zip.dos_date_time(2026, 12, 4, 1, 30, 0)
  let raw = @zip.encode_store_zip([
    @zip.ZipInputEntry::new(
      "archive/data.warc.gz",
      e1_data,
      mod_time=mt,
      mod_date=md,
    ),
    @zip.ZipInputEntry::new(
      "datapackage.json",
      e2_data,
      mod_time=mt,
      mod_date=md,
    ),
  ]).unwrap()

  let z = @zip.ZipArchive::parse(raw).unwrap()
  let entries = z.entries()
  assert_eq(entries.length(), 2)
  assert_eq(entries[0].name, "archive/data.warc.gz")
  assert_eq(entries[0].compression_method, 0)
  assert_eq(entries[0].gp_flags, 0x0800)
  assert_eq(entries[0].extra_field_length, 0)
  // Verify wabac.js zero-RTT formula: data_offset == local_header_offset + 30 + name_len
  assert_eq(
    entries[0].data_offset,
    entries[0].local_header_offset +
    30L +
    "archive/data.warc.gz".length().to_int64(),
  )
  assert_eq(z.extract("archive/data.warc.gz"), Ok(e1_data))
  assert_eq(z.extract("datapackage.json"), Ok(e2_data))
  // Range slice direct verification
  let range = z
    .read_range("archive/data.warc.gz", 0L, e1_data.length().to_int64())
    .unwrap()
  assert_eq(range, e1_data)
  assert_eq(@gzip.decompress(range), Ok(b"member-1-warc-payload"))
}

///|
test "dos_date_time clamps pre-1980 dates to 0x0021 and rejects path traversal or bad CRC" {
  let (t0, d0) = @zip.dos_date_time(1970, 1, 1, 0, 0, 0)
  assert_eq(t0, 0U)
  assert_eq(d0, 0x0021U)

  assert_true(
    @zip.encode_store_zip([@zip.ZipInputEntry::new("../evil", b"x")])
    is Err(@zip.InvalidPath(_)),
  )
  assert_true(
    @zip.encode_store_zip([@zip.ZipInputEntry::new("/abs", b"x")])
    is Err(@zip.InvalidPath(_)),
  )
  assert_true(
    @zip.encode_store_zip([
      @zip.ZipInputEntry::new("a.txt", b"1"),
      @zip.ZipInputEntry::new("a.txt", b"2"),
    ])
    is Err(@zip.InvalidPath(_)),
  )

  let ok_zip = @zip.encode_store_zip([
    @zip.ZipInputEntry::new("hello.txt", b"world"),
  ]).unwrap()
  let meta = @zip.ZipArchive::parse(ok_zip).unwrap().find("hello.txt").unwrap()
  let corrupt_idx = meta.data_offset.to_int()
  let bad_zip = Bytes::makei(ok_zip.length(), i => {
    if i == corrupt_idx {
      (ok_zip[i].to_int() ^ 0xff).to_byte()
    } else {
      ok_zip[i]
    }
  })
  let parsed_bad = @zip.ZipArchive::parse(bad_zip).unwrap()
  assert_true(parsed_bad.extract("hello.txt") is Err(@zip.ChecksumMismatch(_)))
}

///|
fn zip_test_u16_le(buf : @buffer.Buffer, v : Int32) -> Unit {
  buf.write_byte((v & 0xff).to_byte())
  buf.write_byte(((v >> 8) & 0xff).to_byte())
}

///|
fn zip_test_u32_le(buf : @buffer.Buffer, v : UInt32) -> Unit {
  buf.write_byte((v & 0xffU).to_byte())
  buf.write_byte(((v >> 8) & 0xffU).to_byte())
  buf.write_byte(((v >> 16) & 0xffU).to_byte())
  buf.write_byte(((v >> 24) & 0xffU).to_byte())
}

///|
fn zip_test_build_raw_store_zip(entries : Array[(String, Bytes)]) -> Bytes {
  let out = @buffer.Buffer()
  let cd_names : Array[Bytes] = []
  let cd_crcs : Array[UInt32] = []
  let cd_sizes : Array[UInt32] = []
  let cd_lfh_offsets : Array[UInt32] = []
  let mut cursor = 0
  for entry in entries {
    let (name, data) = entry
    let nb = @utf8.encode(name)
    let crc = @gzip.crc32(data)
    let sz = data.length().reinterpret_as_uint()
    let lfh_off = cursor.reinterpret_as_uint()
    zip_test_u32_le(out, 0x04034b50U)
    zip_test_u16_le(out, 20)
    zip_test_u16_le(out, 0x0800)
    zip_test_u16_le(out, 0)
    zip_test_u16_le(out, 0)
    zip_test_u16_le(out, 0x0021)
    zip_test_u32_le(out, crc)
    zip_test_u32_le(out, sz)
    zip_test_u32_le(out, sz)
    zip_test_u16_le(out, nb.length())
    zip_test_u16_le(out, 0)
    out.write_bytesview(nb[:])
    out.write_bytesview(data[:])
    cursor = cursor + 30 + nb.length() + data.length()
    cd_names.push(nb)
    cd_crcs.push(crc)
    cd_sizes.push(sz)
    cd_lfh_offsets.push(lfh_off)
  }
  let cd_offset = cursor.reinterpret_as_uint()
  let mut cd_size = 0
  for i in 0..<entries.length() {
    let nb = cd_names[i]
    zip_test_u32_le(out, 0x02014b50U)
    zip_test_u16_le(out, 0x0314)
    zip_test_u16_le(out, 20)
    zip_test_u16_le(out, 0x0800)
    zip_test_u16_le(out, 0)
    zip_test_u16_le(out, 0)
    zip_test_u16_le(out, 0x0021)
    zip_test_u32_le(out, cd_crcs[i])
    zip_test_u32_le(out, cd_sizes[i])
    zip_test_u32_le(out, cd_sizes[i])
    zip_test_u16_le(out, nb.length())
    zip_test_u16_le(out, 0)
    zip_test_u16_le(out, 0)
    zip_test_u16_le(out, 0)
    zip_test_u16_le(out, 0)
    zip_test_u32_le(out, 0x81a40000U)
    zip_test_u32_le(out, cd_lfh_offsets[i])
    out.write_bytesview(nb[:])
    cd_size = cd_size + 46 + nb.length()
  }
  zip_test_u32_le(out, 0x06054b50U)
  zip_test_u16_le(out, 0)
  zip_test_u16_le(out, 0)
  zip_test_u16_le(out, entries.length())
  zip_test_u16_le(out, entries.length())
  zip_test_u32_le(out, cd_size.reinterpret_as_uint())
  zip_test_u32_le(out, cd_offset)
  zip_test_u16_le(out, 0)
  out.to_bytes()
}

///|
fn zip_test_build_single_zip(
  lfh_name : String,
  cd_name : String,
  payload : Bytes,
  crc : UInt32,
  lfh_flags~ : Int32 = 0x0800,
  cd_flags~ : Int32 = 0x0800,
  lfh_method~ : Int32 = 0,
  cd_method~ : Int32 = 0,
  lfh_comp_size~ : UInt32 = 0U,
  cd_comp_size~ : UInt32 = 0U,
  lfh_uncomp_size~ : UInt32 = 0U,
  cd_uncomp_size~ : UInt32 = 0U,
  use_explicit_sizes~ : Bool = false,
  lfh_extra~ : Bytes = b"",
  eocd_disk_num~ : Int32 = 0,
  cd_trailing~ : Bytes = b"",
) -> Bytes {
  let lfh_nb = @utf8.encode(lfh_name)
  let cd_nb = @utf8.encode(cd_name)
  let payload_sz = payload.length().reinterpret_as_uint()
  let lc = if use_explicit_sizes { lfh_comp_size } else { payload_sz }
  let lu = if use_explicit_sizes { lfh_uncomp_size } else { payload_sz }
  let cc = if use_explicit_sizes { cd_comp_size } else { payload_sz }
  let cu = if use_explicit_sizes { cd_uncomp_size } else { payload_sz }

  let out = @buffer.Buffer()
  // Local File Header (30 bytes)
  zip_test_u32_le(out, 0x04034b50U)
  zip_test_u16_le(out, 20)
  zip_test_u16_le(out, lfh_flags)
  zip_test_u16_le(out, lfh_method)
  zip_test_u16_le(out, 0)
  zip_test_u16_le(out, 0x0021)
  zip_test_u32_le(out, crc)
  zip_test_u32_le(out, lc)
  zip_test_u32_le(out, lu)
  zip_test_u16_le(out, lfh_nb.length())
  zip_test_u16_le(out, lfh_extra.length())
  out.write_bytesview(lfh_nb[:])
  out.write_bytesview(lfh_extra[:])
  out.write_bytesview(payload[:])

  let cd_offset = (30 + lfh_nb.length() + lfh_extra.length() + payload.length()).reinterpret_as_uint()
  // Central Directory File Header (46 bytes)
  zip_test_u32_le(out, 0x02014b50U)
  zip_test_u16_le(out, 0x0314)
  zip_test_u16_le(out, 20)
  zip_test_u16_le(out, cd_flags)
  zip_test_u16_le(out, cd_method)
  zip_test_u16_le(out, 0)
  zip_test_u16_le(out, 0x0021)
  zip_test_u32_le(out, crc)
  zip_test_u32_le(out, cc)
  zip_test_u32_le(out, cu)
  zip_test_u16_le(out, cd_nb.length())
  zip_test_u16_le(out, 0)
  zip_test_u16_le(out, 0)
  zip_test_u16_le(out, 0)
  zip_test_u16_le(out, 0)
  zip_test_u32_le(out, 0x81a40000U)
  zip_test_u32_le(out, 0U)
  out.write_bytesview(cd_nb[:])
  out.write_bytesview(cd_trailing[:])

  let cd_size = (46 + cd_nb.length() + cd_trailing.length()).reinterpret_as_uint()
  // End of Central Directory Record (22 bytes)
  zip_test_u32_le(out, 0x06054b50U)
  zip_test_u16_le(out, eocd_disk_num)
  zip_test_u16_le(out, 0)
  zip_test_u16_le(out, 1)
  zip_test_u16_le(out, 1)
  zip_test_u32_le(out, cd_size)
  zip_test_u32_le(out, cd_offset)
  zip_test_u16_le(out, 0)
  out.to_bytes()
}

///|
test "P0-02: ZipArchive::parse rejects duplicate ZIP entry names" {
  let ok_raw = zip_test_build_raw_store_zip([
    ("a.txt", b"first"),
    ("b.txt", b"second"),
  ])
  assert_eq(@zip.ZipArchive::parse(ok_raw).unwrap().entries().length(), 2)

  let dup_raw = zip_test_build_raw_store_zip([
    ("dup.txt", b"first"),
    ("dup.txt", b"second"),
  ])
  match @zip.ZipArchive::parse(dup_raw) {
    Err(@zip.InvalidPath(msg)) => assert_true(msg.contains("duplicate"))
    _ => fail("expected InvalidPath for duplicate ZIP entry names")
  }
}

///|
test "P0-04: ZipArchive::parse rejects path traversal and unsafe entry names" {
  for bad_name in ["../escape.txt", "/abs.txt", "a\\b.txt", "a/./b.txt"] {
    let raw = zip_test_build_raw_store_zip([(bad_name, b"payload")])
    assert_true(@zip.ZipArchive::parse(raw) is Err(@zip.InvalidPath(_)))
  }
}

///|
test "P1-05: ZipArchive::parse validates encryption, STORE sizes, LFH/CDFH consistency, and LFH extra field" {
  // Encrypted gp_flags = 0x0001
  let enc_raw = zip_test_build_single_zip(
    "enc.txt",
    "enc.txt",
    b"secret",
    @gzip.crc32(b"secret"),
    lfh_flags=0x0001,
    cd_flags=0x0001,
  )
  match @zip.ZipArchive::parse(enc_raw) {
    Err(@zip.InvalidArchive(msg)) => assert_true(msg.contains("encrypted"))
    _ => fail("expected InvalidArchive for encrypted ZIP entry")
  }

  // STORE entry with comp_size != uncomp_size
  let bad_sz_raw = zip_test_build_single_zip(
    "sz.txt",
    "sz.txt",
    b"hello",
    @gzip.crc32(b"hello"),
    lfh_comp_size=5U,
    cd_comp_size=5U,
    lfh_uncomp_size=10U,
    cd_uncomp_size=10U,
    use_explicit_sizes=true,
  )
  match @zip.ZipArchive::parse(bad_sz_raw) {
    Err(@zip.InvalidArchive(msg)) => assert_true(msg.contains("size mismatch"))
    _ => fail("expected InvalidArchive for STORE comp/uncomp mismatch")
  }

  // LFH vs CDFH filename mismatch
  let bad_name_raw = zip_test_build_single_zip(
    "a.txt",
    "b.txt",
    b"hello",
    @gzip.crc32(b"hello"),
  )
  match @zip.ZipArchive::parse(bad_name_raw) {
    Err(@zip.InvalidArchive(msg)) =>
      assert_true(msg.contains("filename mismatch"))
    _ => fail("expected InvalidArchive for LFH/CDFH filename mismatch")
  }

  // LFH vs CDFH compression method mismatch
  let bad_meth_raw = zip_test_build_single_zip(
    "m.txt",
    "m.txt",
    b"hello",
    @gzip.crc32(b"hello"),
    lfh_method=8,
    cd_method=0,
  )
  match @zip.ZipArchive::parse(bad_meth_raw) {
    Err(@zip.InvalidArchive(msg)) =>
      assert_true(msg.contains("compression method mismatch"))
    _ =>
      fail("expected InvalidArchive for LFH/CDFH compression method mismatch")
  }

  // Valid STORE entry with 6-byte LFH extra field and 0-byte CDFH extra field
  let extra_payload = b"payload-after-lfh-extra"
  let with_extra_raw = zip_test_build_single_zip(
    "extra.txt",
    "extra.txt",
    extra_payload,
    @gzip.crc32(extra_payload),
    lfh_extra=b"\x99\x99\x02\x00\xaa\xbb",
  )
  let with_extra = @zip.ZipArchive::parse(with_extra_raw).unwrap()
  let extra_meta = with_extra.find("extra.txt").unwrap()
  assert_eq(extra_meta.extra_field_length, 6)
  assert_eq(with_extra.extract("extra.txt"), Ok(extra_payload))
}

///|
test "P1-06: ZipArchive::parse rejects multi-disk EOCD, trailing CD bytes, and missing ZIP64 extra" {
  // Multi-disk EOCD (disk_num = 1)
  let multi_disk_raw = zip_test_build_single_zip(
    "a.txt",
    "a.txt",
    b"hi",
    @gzip.crc32(b"hi"),
    eocd_disk_num=1,
  )
  match @zip.ZipArchive::parse(multi_disk_raw) {
    Err(@zip.InvalidArchive(msg)) => assert_true(msg.contains("multi-disk"))
    _ => fail("expected InvalidArchive for multi-disk EOCD")
  }

  // EOCD cd_size larger than parsed CD entries (trailing garbage in CD)
  let trail_cd_raw = zip_test_build_single_zip(
    "a.txt",
    "a.txt",
    b"hi",
    @gzip.crc32(b"hi"),
    cd_trailing=b"\xde\xad\xbe\xef",
  )
  match @zip.ZipArchive::parse(trail_cd_raw) {
    Err(@zip.InvalidArchive(msg)) =>
      assert_true(msg.contains("trailing unparsed bytes"))
    _ => fail("expected InvalidArchive for trailing CD bytes")
  }

  // CDFH with uncomp_size = 0xffffffffU but no 0x0001 ZIP64 extra field
  let missing_z64_raw = zip_test_build_single_zip(
    "z64.txt",
    "z64.txt",
    b"hi",
    @gzip.crc32(b"hi"),
    lfh_comp_size=2U,
    cd_comp_size=2U,
    lfh_uncomp_size=0xffffffffU,
    cd_uncomp_size=0xffffffffU,
    use_explicit_sizes=true,
  )
  match @zip.ZipArchive::parse(missing_z64_raw) {
    Err(@zip.InvalidArchive(msg)) => assert_true(msg.contains("0x0001"))
    _ => fail("expected InvalidArchive for ZIP64 sentinel without 0x0001 extra")
  }
}

///|
test "P1-07: ZipArchive enforces STORE max_output_bytes, DEFLATE trailing bytes, and mod_date mask" {
  // STORE max_output_bytes enforcement
  let payload64 = Bytes::makei(64, i => (65 + i % 26).to_byte())
  let store_raw = @zip.encode_store_zip([
    @zip.ZipInputEntry::new("a.txt", payload64),
  ]).unwrap()
  let store_z = @zip.ZipArchive::parse(store_raw).unwrap()
  assert_true(
    store_z.extract("a.txt", max_output_bytes=16)
    is Err(@zip.DecompressError(@gzip.LimitExceeded(_))),
  )
  assert_eq(store_z.extract("a.txt", max_output_bytes=64), Ok(payload64))

  // DEFLATE trailing garbage bytes after stream end rejected on extract
  let plain = b"hello moon-warc deflate trailing check"
  let deflated = @gzip.deflate_raw(plain, level=6)
  let ok_def_raw = zip_test_build_single_zip(
    "d.txt",
    "d.txt",
    deflated,
    @gzip.crc32(plain),
    lfh_method=8,
    cd_method=8,
    lfh_comp_size=deflated.length().reinterpret_as_uint(),
    cd_comp_size=deflated.length().reinterpret_as_uint(),
    lfh_uncomp_size=plain.length().reinterpret_as_uint(),
    cd_uncomp_size=plain.length().reinterpret_as_uint(),
    use_explicit_sizes=true,
  )
  assert_eq(
    @zip.ZipArchive::parse(ok_def_raw).unwrap().extract("d.txt"),
    Ok(plain),
  )

  let trail_buf = @buffer.Buffer(capacity=deflated.length() + 4)
  trail_buf.write_bytesview(deflated[:])
  trail_buf.write_bytesview(b"\x01\x02\x03\x04"[:])
  let deflated_trail = trail_buf.to_bytes()
  let bad_def_raw = zip_test_build_single_zip(
    "d.txt",
    "d.txt",
    deflated_trail,
    @gzip.crc32(plain),
    lfh_method=8,
    cd_method=8,
    lfh_comp_size=deflated_trail.length().reinterpret_as_uint(),
    cd_comp_size=deflated_trail.length().reinterpret_as_uint(),
    lfh_uncomp_size=plain.length().reinterpret_as_uint(),
    cd_uncomp_size=plain.length().reinterpret_as_uint(),
    use_explicit_sizes=true,
  )
  let bad_def_z = @zip.ZipArchive::parse(bad_def_raw).unwrap()
  match bad_def_z.extract("d.txt") {
    Err(@zip.InvalidArchive(msg)) => assert_true(msg.contains("trailing bytes"))
    _ => fail("expected InvalidArchive for DEFLATE trailing bytes")
  }

  // mod_date low-16-bit normalization to 0x0021U (not 0x0000U)
  let masked_entry = @zip.ZipInputEntry::new(
    "a.txt",
    b"hi",
    mod_date=0x00010000U,
  )
  assert_eq(masked_entry.mod_date, 0x0021U)
  let masked_raw = @zip.encode_store_zip([masked_entry]).unwrap()
  let masked_meta = @zip.ZipArchive::parse(masked_raw)
    .unwrap()
    .find("a.txt")
    .unwrap()
  assert_eq(masked_meta.mod_date, 0x0021U)

  // Also verify encode_store_zip itself normalizes raw struct literals
  let raw_struct_entry : @zip.ZipInputEntry = {
    name: "b.txt",
    data: b"ok",
    mod_time: 0x00010002U,
    mod_date: 0x00010000U,
  }
  let raw_struct_zip = @zip.encode_store_zip([raw_struct_entry]).unwrap()
  let raw_struct_meta = @zip.ZipArchive::parse(raw_struct_zip)
    .unwrap()
    .find("b.txt")
    .unwrap()
  assert_eq(raw_struct_meta.mod_date, 0x0021U)
  assert_eq(raw_struct_meta.mod_time, 0x0002U)
}

///|
test "P2-06: ZipArchive::extract_view supports STORE and DEFLATE, max_output_bytes, and CRC checks" {
  let store_payload = b"zero-copy store payload 0123456789"
  let store_raw = @zip.encode_store_zip([
    @zip.ZipInputEntry::new("hello.txt", store_payload),
    @zip.ZipInputEntry::new("empty.txt", b""),
  ]).unwrap()
  let store_z = @zip.ZipArchive::parse(store_raw).unwrap()
  let store_view = store_z.extract_view("hello.txt").unwrap()
  assert_eq(store_view.length(), store_payload.length())
  assert_eq(store_view.to_owned(), store_payload)
  assert_eq(store_z.extract("hello.txt"), Ok(store_payload))
  assert_eq(store_z.extract_view("empty.txt").unwrap().to_owned(), b"")
  assert_true(
    store_z.extract_view("hello.txt", max_output_bytes=8)
    is Err(@zip.DecompressError(@gzip.LimitExceeded(_))),
  )
  assert_eq(
    store_z
    .extract_view("hello.txt", max_output_bytes=store_payload.length())
    .unwrap()
    .to_owned(),
    store_payload,
  )
  assert_true(store_z.extract_view("missing.txt") is Err(@zip.InvalidPath(_)))

  // Sub-slice BytesView parsing (non-zero base offset) preserves zero-copy extraction
  let padded = @buffer.Buffer(capacity=store_raw.length() + 8)
  padded.write_bytesview(b"HEAD"[:])
  padded.write_bytesview(store_raw[:])
  padded.write_bytesview(b"TAIL"[:])
  let padded_bytes = padded.to_bytes()
  let sub_z = @zip.ZipArchive::parse(padded_bytes[4:4 + store_raw.length()]).unwrap()
  assert_eq(sub_z.extract_view("hello.txt").unwrap().to_owned(), store_payload)

  // CRC-32 mismatch rejection on STORE extract_view
  let meta = store_z.find("hello.txt").unwrap()
  let flip_idx = meta.data_offset.to_int()
  let bad_store_raw = Bytes::makei(store_raw.length(), i => {
    if i == flip_idx {
      (store_raw[i].to_int() ^ 0xff).to_byte()
    } else {
      store_raw[i]
    }
  })
  let bad_store_z = @zip.ZipArchive::parse(bad_store_raw).unwrap()
  assert_true(
    bad_store_z.extract_view("hello.txt") is Err(@zip.ChecksumMismatch(_)),
  )

  // DEFLATE extract_view exact bytes, max_output_bytes, and CRC-32 mismatch
  let def_plain = b"deflated payload for zero-copy extract_view verification"
  let deflated = @gzip.deflate_raw(def_plain, level=6)
  let def_crc = @gzip.crc32(def_plain)
  let def_raw = zip_test_build_single_zip(
    "d.txt",
    "d.txt",
    deflated,
    def_crc,
    lfh_method=8,
    cd_method=8,
    lfh_comp_size=deflated.length().reinterpret_as_uint(),
    cd_comp_size=deflated.length().reinterpret_as_uint(),
    lfh_uncomp_size=def_plain.length().reinterpret_as_uint(),
    cd_uncomp_size=def_plain.length().reinterpret_as_uint(),
    use_explicit_sizes=true,
  )
  let def_z = @zip.ZipArchive::parse(def_raw).unwrap()
  assert_eq(def_z.extract_view("d.txt").unwrap().to_owned(), def_plain)
  assert_eq(def_z.extract("d.txt"), Ok(def_plain))
  assert_true(
    def_z.extract_view("d.txt", max_output_bytes=8)
    is Err(@zip.DecompressError(@gzip.LimitExceeded(_))),
  )

  let bad_crc_def_raw = zip_test_build_single_zip(
    "d.txt",
    "d.txt",
    deflated,
    def_crc ^ 1U,
    lfh_method=8,
    cd_method=8,
    lfh_comp_size=deflated.length().reinterpret_as_uint(),
    cd_comp_size=deflated.length().reinterpret_as_uint(),
    lfh_uncomp_size=def_plain.length().reinterpret_as_uint(),
    cd_uncomp_size=def_plain.length().reinterpret_as_uint(),
    use_explicit_sizes=true,
  )
  let bad_crc_def_z = @zip.ZipArchive::parse(bad_crc_def_raw).unwrap()
  assert_true(
    bad_crc_def_z.extract_view("d.txt") is Err(@zip.ChecksumMismatch(_)),
  )
}

///|
test "P2-06: ZipArchive::read_range_view slices STORE entries zero-copy and rejects OOB or DEFLATE" {
  let payload = b"0123456789abcdef"
  let store_raw = @zip.encode_store_zip([
    @zip.ZipInputEntry::new("archive/data.bin", payload),
  ]).unwrap()
  let store_z = @zip.ZipArchive::parse(store_raw).unwrap()

  let mid = store_z.read_range_view("archive/data.bin", 4L, 6L).unwrap()
  assert_eq(mid.length(), 6)
  assert_eq(mid.to_owned(), b"456789")
  assert_eq(store_z.read_range("archive/data.bin", 4L, 6L), Ok(b"456789"))
  assert_eq(
    store_z.read_range_view("archive/data.bin", 0L, 16L).unwrap().to_owned(),
    payload,
  )
  assert_eq(
    store_z.read_range_view("archive/data.bin", 16L, 0L).unwrap().to_owned(),
    b"",
  )

  // Out-of-bounds and missing entry rejections
  assert_true(
    store_z.read_range_view("archive/data.bin", -1L, 4L)
    is Err(@zip.TruncatedEntry(_)),
  )
  assert_true(
    store_z.read_range_view("archive/data.bin", 0L, -1L)
    is Err(@zip.TruncatedEntry(_)),
  )
  assert_true(
    store_z.read_range_view("archive/data.bin", 12L, 5L)
    is Err(@zip.TruncatedEntry(_)),
  )
  assert_true(
    store_z.read_range_view("archive/data.bin", 17L, 0L)
    is Err(@zip.TruncatedEntry(_)),
  )
  assert_true(
    store_z.read_range_view("missing.bin", 0L, 1L) is Err(@zip.InvalidPath(_)),
  )

  // DEFLATE entry rejected with UnsupportedMethod(8)
  let plain = b"compressed-entry-for-range-check"
  let deflated = @gzip.deflate_raw(plain, level=6)
  let def_raw = zip_test_build_single_zip(
    "archive/def.bin",
    "archive/def.bin",
    deflated,
    @gzip.crc32(plain),
    lfh_method=8,
    cd_method=8,
    lfh_comp_size=deflated.length().reinterpret_as_uint(),
    cd_comp_size=deflated.length().reinterpret_as_uint(),
    lfh_uncomp_size=plain.length().reinterpret_as_uint(),
    cd_uncomp_size=plain.length().reinterpret_as_uint(),
    use_explicit_sizes=true,
  )
  let def_z = @zip.ZipArchive::parse(def_raw).unwrap()
  assert_true(
    def_z.read_range_view("archive/def.bin", 0L, 4L)
    is Err(@zip.UnsupportedMethod(8)),
  )
  assert_true(
    def_z.read_range("archive/def.bin", 0L, 4L)
    is Err(@zip.UnsupportedMethod(8)),
  )
}

///|
fn zdiff_u64_le(buf : @buffer.Buffer, v : Int64) -> Unit {
  let u = v.reinterpret_as_uint64()
  for shift in [0, 8, 16, 24, 32, 40, 48, 56] {
    buf.write_byte(((u >> shift) & 0xffUL).to_int().to_byte())
  }
}

///|
fn zdiff_make_z64_extra_both(uncomp : Int64, comp : Int64) -> Bytes {
  let b = @buffer.Buffer()
  zip_test_u16_le(b, 0x0001)
  zip_test_u16_le(b, 16)
  zdiff_u64_le(b, uncomp)
  zdiff_u64_le(b, comp)
  b.to_bytes()
}

///|
fn zdiff_build_archive(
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
  use_zip64_eocd~ : Bool = false,
  z64_gap_bytes~ : Bytes = b"",
  eocd_cd_size_override~ : UInt32? = None,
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
  let out = @buffer.Buffer()
  // LFH (30 bytes)
  zip_test_u32_le(out, 0x04034b50U)
  zip_test_u16_le(out, 45)
  zip_test_u16_le(out, lfh_flags)
  zip_test_u16_le(out, 0)
  zip_test_u16_le(out, 0)
  zip_test_u16_le(out, 0x0021)
  zip_test_u32_le(out, lcrc)
  zip_test_u32_le(out, lc)
  zip_test_u32_le(out, lu)
  zip_test_u16_le(out, nb.length())
  zip_test_u16_le(out, lfh_extra.length())
  out.write_bytesview(nb[:])
  out.write_bytesview(lfh_extra[:])
  out.write_bytesview(payload[:])

  let cd_offset_i64 = (30 + nb.length() + lfh_extra.length() + payload.length()).to_int64()
  // CDFH (46 bytes)
  zip_test_u32_le(out, 0x02014b50U)
  zip_test_u16_le(out, 0x032d)
  zip_test_u16_le(out, 45)
  zip_test_u16_le(out, cd_flags)
  zip_test_u16_le(out, 0)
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

  let cd_size_i64 = (46 + nb.length() + cd_extra.length()).to_int64()
  if use_zip64_eocd {
    let z64_off = cd_offset_i64 + cd_size_i64
    // ZIP64 EOCD Record (56 bytes)
    zip_test_u32_le(out, 0x06064b50U)
    zdiff_u64_le(out, 44L)
    zip_test_u16_le(out, 45)
    zip_test_u16_le(out, 45)
    zip_test_u32_le(out, 0U)
    zip_test_u32_le(out, 0U)
    zdiff_u64_le(out, 1L)
    zdiff_u64_le(out, 1L)
    zdiff_u64_le(out, cd_size_i64)
    zdiff_u64_le(out, cd_offset_i64)
    out.write_bytesview(z64_gap_bytes[:])
    // ZIP64 EOCD Locator (20 bytes)
    zip_test_u32_le(out, 0x07064b50U)
    zip_test_u32_le(out, 0U)
    zdiff_u64_le(out, z64_off)
    zip_test_u32_le(out, 1U)
    // Classic EOCD with entry_count sentinel (0xFFFF)
    let eocd_cd_sz = match eocd_cd_size_override {
      Some(v) => v
      None => 0xffffffffU
    }
    zip_test_u32_le(out, 0x06054b50U)
    zip_test_u16_le(out, 0)
    zip_test_u16_le(out, 0)
    zip_test_u16_le(out, 0xffff)
    zip_test_u16_le(out, 0xffff)
    zip_test_u32_le(out, eocd_cd_sz)
    zip_test_u32_le(out, 0xffffffffU)
    zip_test_u16_le(out, 0)
  } else {
    zip_test_u32_le(out, 0x06054b50U)
    zip_test_u16_le(out, 0)
    zip_test_u16_le(out, 0)
    zip_test_u16_le(out, 1)
    zip_test_u16_le(out, 1)
    zip_test_u32_le(out, cd_size_i64.to_int().reinterpret_as_uint())
    zip_test_u32_le(out, cd_offset_i64.to_int().reinterpret_as_uint())
    zip_test_u16_le(out, 0)
  }
  out.to_bytes()
}

///|
fn zdiff_run_remote(raw : Bytes, name : String) -> Result[Bytes, @zip.ZipError] {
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
fn zdiff_assert_parity(
  label : String,
  raw : Bytes,
  name : String,
  expect_ok : Bool,
  expected_payload : Bytes,
) -> Unit raise {
  let local_res : Result[Bytes, @zip.ZipError] = match
    @zip.ZipArchive::parse(raw) {
    Ok(z) => z.extract(name)
    Err(e) => Err(e)
  }
  let remote_res = zdiff_run_remote(raw, name)
  if expect_ok {
    assert_eq(local_res, Ok(expected_payload))
    assert_eq(remote_res, Ok(expected_payload))
  } else if !(local_res is Err(@zip.InvalidArchive(_))) ||
    !(remote_res is Err(@zip.InvalidArchive(_))) {
    fail("expected symmetric InvalidArchive for \{label}")
  }
}

///|
test "Muse-ZIP64-Diff: ZipArchive::parse and remote range_plan agree on D1..D9, Z-GAP, and controls" {
  let payload = b"wacz-zip64-differential-oracle"
  let sz_i64 = payload.length().to_int64()
  let valid_z64_extra = zdiff_make_z64_extra_both(sz_i64, sz_i64)

  // Controls C0, C6, C7, C8, Z-GAP0
  zdiff_assert_parity(
    "C0",
    zdiff_build_archive("a.bin", payload),
    "a.bin",
    true,
    payload,
  )
  zdiff_assert_parity(
    "C6",
    zdiff_build_archive(
      "a.bin",
      payload,
      lfh_comp=Some(0xffffffffU),
      lfh_uncomp=Some(0xffffffffU),
      cd_comp=Some(0xffffffffU),
      cd_uncomp=Some(0xffffffffU),
      lfh_extra=valid_z64_extra,
      cd_extra=valid_z64_extra,
    ),
    "a.bin",
    true,
    payload,
  )
  zdiff_assert_parity(
    "C7",
    zdiff_build_archive(
      "a.bin",
      payload,
      lfh_flags=0x0808,
      cd_flags=0x0808,
      lfh_crc=Some(0U),
      lfh_comp=Some(0U),
      lfh_uncomp=Some(0U),
    ),
    "a.bin",
    true,
    payload,
  )
  zdiff_assert_parity(
    "C8",
    zdiff_build_archive("a.bin", payload, lfh_flags=0x0808, cd_flags=0x0808),
    "a.bin",
    true,
    payload,
  )
  zdiff_assert_parity(
    "Z-GAP0",
    zdiff_build_archive("a.bin", payload, use_zip64_eocd=true),
    "a.bin",
    true,
    payload,
  )

  // D1: LFH has 0xFFFFFFFF sentinel without 0x0001 extra field
  zdiff_assert_parity(
    "D1",
    zdiff_build_archive(
      "a.bin",
      payload,
      lfh_comp=Some(0xffffffffU),
      lfh_uncomp=Some(0xffffffffU),
      cd_comp=Some(0xffffffffU),
      cd_uncomp=Some(0xffffffffU),
      lfh_extra=b"",
      cd_extra=valid_z64_extra,
    ),
    "a.bin",
    false,
    payload,
  )

  // D2: Bit-3 set with non-zero LFH CRC mismatching CDFH CRC
  zdiff_assert_parity(
    "D2",
    zdiff_build_archive(
      "a.bin",
      payload,
      lfh_flags=0x0808,
      cd_flags=0x0808,
      lfh_crc=Some(0xdeadbeefU),
    ),
    "a.bin",
    false,
    payload,
  )

  // D3: Bit-3 set with non-zero LFH compressed/uncompressed sizes mismatching CDFH
  zdiff_assert_parity(
    "D3",
    zdiff_build_archive(
      "a.bin",
      payload,
      lfh_flags=0x0808,
      cd_flags=0x0808,
      lfh_comp=Some(999U),
      lfh_uncomp=Some(999U),
    ),
    "a.bin",
    false,
    payload,
  )

  // D4: LFH 0x0001 z64_uncomp disagrees with CDFH uncompressed_size
  zdiff_assert_parity(
    "D4",
    zdiff_build_archive(
      "a.bin",
      payload,
      lfh_comp=Some(0xffffffffU),
      lfh_uncomp=Some(0xffffffffU),
      cd_comp=Some(0xffffffffU),
      cd_uncomp=Some(0xffffffffU),
      lfh_extra=zdiff_make_z64_extra_both(sz_i64 + 1L, sz_i64),
      cd_extra=valid_z64_extra,
    ),
    "a.bin",
    false,
    payload,
  )

  // D5: LFH 0x0001 z64_comp disagrees with CDFH compressed_size
  zdiff_assert_parity(
    "D5",
    zdiff_build_archive(
      "a.bin",
      payload,
      lfh_comp=Some(0xffffffffU),
      lfh_uncomp=Some(0xffffffffU),
      cd_comp=Some(0xffffffffU),
      cd_uncomp=Some(0xffffffffU),
      lfh_extra=zdiff_make_z64_extra_both(sz_i64, sz_i64 + 1L),
      cd_extra=valid_z64_extra,
    ),
    "a.bin",
    false,
    payload,
  )

  // D5b: LFH 0x0001 has field_sz=8 (< 16, violating APPNOTE §4.5.3) padded to 20 bytes
  let d5b_lfh_extra = {
    let b = @buffer.Buffer()
    zip_test_u16_le(b, 0x0001)
    zip_test_u16_le(b, 8)
    zdiff_u64_le(b, sz_i64)
    zip_test_u16_le(b, 0xcafe)
    zip_test_u16_le(b, 4)
    zip_test_u32_le(b, 0U)
    b.to_bytes()
  }
  let d5b_cd_extra = {
    let b = @buffer.Buffer()
    zip_test_u16_le(b, 0x0001)
    zip_test_u16_le(b, 8)
    zdiff_u64_le(b, sz_i64)
    b.to_bytes()
  }
  zdiff_assert_parity(
    "D5b",
    zdiff_build_archive(
      "a.bin",
      payload,
      lfh_uncomp=Some(0xffffffffU),
      cd_uncomp=Some(0xffffffffU),
      lfh_extra=d5b_lfh_extra,
      cd_extra=d5b_cd_extra,
    ),
    "a.bin",
    false,
    payload,
  )

  // D9: LFH 0x0001 field_sz=24 overflows 20-byte LFH extra buffer
  let d9_lfh_extra = {
    let b = @buffer.Buffer()
    zip_test_u16_le(b, 0x0001)
    zip_test_u16_le(b, 24)
    zdiff_u64_le(b, sz_i64)
    zdiff_u64_le(b, sz_i64)
    b.to_bytes()
  }
  zdiff_assert_parity(
    "D9",
    zdiff_build_archive(
      "a.bin",
      payload,
      lfh_comp=Some(0xffffffffU),
      lfh_uncomp=Some(0xffffffffU),
      cd_comp=Some(0xffffffffU),
      cd_uncomp=Some(0xffffffffU),
      lfh_extra=d9_lfh_extra,
      cd_extra=valid_z64_extra,
    ),
    "a.bin",
    false,
    payload,
  )

  // Z-GAP: unparsed gap bytes between ZIP64 EOCD record and ZIP64 EOCD Locator
  zdiff_assert_parity(
    "Z-GAP",
    zdiff_build_archive(
      "a.bin",
      payload,
      use_zip64_eocd=true,
      z64_gap_bytes=b"GAPBYTES",
    ),
    "a.bin",
    false,
    payload,
  )

  // Z-DISAGREE: non-sentinel EOCD cd_size disagrees with ZIP64 EOCD cd_size
  zdiff_assert_parity(
    "Z-DISAGREE",
    zdiff_build_archive(
      "a.bin",
      payload,
      use_zip64_eocd=true,
      eocd_cd_size_override=Some(999U),
    ),
    "a.bin",
    false,
    payload,
  )
}
