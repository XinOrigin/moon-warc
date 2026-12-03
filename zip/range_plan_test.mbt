///|
fn rp_test_slice(raw : Bytes, range : @zip.ByteRange) -> BytesView {
  let start = range.start.to_int()
  let end_excl = (range.end_inclusive + 1L).to_int()
  raw[start:end_excl]
}

///|
fn rp_test_u16_le(buf : @buffer.Buffer, v : Int32) -> Unit {
  buf.write_byte((v & 0xff).to_byte())
  buf.write_byte(((v >> 8) & 0xff).to_byte())
}

///|
fn rp_test_u32_le(buf : @buffer.Buffer, v : UInt32) -> Unit {
  buf.write_byte((v & 0xffU).to_byte())
  buf.write_byte(((v >> 8) & 0xffU).to_byte())
  buf.write_byte(((v >> 16) & 0xffU).to_byte())
  buf.write_byte(((v >> 24) & 0xffU).to_byte())
}

///|
fn rp_test_u64_le(buf : @buffer.Buffer, v : Int64) -> Unit {
  let u = v.reinterpret_as_uint64()
  for shift in [0, 8, 16, 24, 32, 40, 48, 56] {
    buf.write_byte(((u >> shift) & 0xffUL).to_int().to_byte())
  }
}

///|
fn rp_test_build_raw_store_zip(entries : Array[(String, Bytes)]) -> Bytes {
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
    rp_test_u32_le(out, 0x04034b50U)
    rp_test_u16_le(out, 20)
    rp_test_u16_le(out, 0x0800)
    rp_test_u16_le(out, 0)
    rp_test_u16_le(out, 0)
    rp_test_u16_le(out, 0x0021)
    rp_test_u32_le(out, crc)
    rp_test_u32_le(out, sz)
    rp_test_u32_le(out, sz)
    rp_test_u16_le(out, nb.length())
    rp_test_u16_le(out, 0)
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
    rp_test_u32_le(out, 0x02014b50U)
    rp_test_u16_le(out, 0x0314)
    rp_test_u16_le(out, 20)
    rp_test_u16_le(out, 0x0800)
    rp_test_u16_le(out, 0)
    rp_test_u16_le(out, 0)
    rp_test_u16_le(out, 0x0021)
    rp_test_u32_le(out, cd_crcs[i])
    rp_test_u32_le(out, cd_sizes[i])
    rp_test_u32_le(out, cd_sizes[i])
    rp_test_u16_le(out, nb.length())
    rp_test_u16_le(out, 0)
    rp_test_u16_le(out, 0)
    rp_test_u16_le(out, 0)
    rp_test_u16_le(out, 0)
    rp_test_u32_le(out, 0x81a40000U)
    rp_test_u32_le(out, cd_lfh_offsets[i])
    out.write_bytesview(nb[:])
    cd_size = cd_size + 46 + nb.length()
  }
  rp_test_u32_le(out, 0x06054b50U)
  rp_test_u16_le(out, 0)
  rp_test_u16_le(out, 0)
  rp_test_u16_le(out, entries.length())
  rp_test_u16_le(out, entries.length())
  rp_test_u32_le(out, cd_size.reinterpret_as_uint())
  rp_test_u32_le(out, cd_offset)
  rp_test_u16_le(out, 0)
  out.to_bytes()
}

///|
fn rp_test_build_single_zip(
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
  lfh_crc_override~ : UInt32? = None,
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
  let lfh_crc = match lfh_crc_override {
    Some(v) => v
    None => crc
  }

  let out = @buffer.Buffer()
  // Local File Header (30 bytes)
  rp_test_u32_le(out, 0x04034b50U)
  rp_test_u16_le(out, 20)
  rp_test_u16_le(out, lfh_flags)
  rp_test_u16_le(out, lfh_method)
  rp_test_u16_le(out, 0)
  rp_test_u16_le(out, 0x0021)
  rp_test_u32_le(out, lfh_crc)
  rp_test_u32_le(out, lc)
  rp_test_u32_le(out, lu)
  rp_test_u16_le(out, lfh_nb.length())
  rp_test_u16_le(out, lfh_extra.length())
  out.write_bytesview(lfh_nb[:])
  out.write_bytesview(lfh_extra[:])
  out.write_bytesview(payload[:])

  let cd_offset = (30 + lfh_nb.length() + lfh_extra.length() + payload.length()).reinterpret_as_uint()
  // Central Directory File Header (46 bytes)
  rp_test_u32_le(out, 0x02014b50U)
  rp_test_u16_le(out, 0x0314)
  rp_test_u16_le(out, 20)
  rp_test_u16_le(out, cd_flags)
  rp_test_u16_le(out, cd_method)
  rp_test_u16_le(out, 0)
  rp_test_u16_le(out, 0x0021)
  rp_test_u32_le(out, crc)
  rp_test_u32_le(out, cc)
  rp_test_u32_le(out, cu)
  rp_test_u16_le(out, cd_nb.length())
  rp_test_u16_le(out, 0)
  rp_test_u16_le(out, 0)
  rp_test_u16_le(out, 0)
  rp_test_u16_le(out, 0)
  rp_test_u32_le(out, 0x81a40000U)
  rp_test_u32_le(out, 0U)
  out.write_bytesview(cd_nb[:])
  out.write_bytesview(cd_trailing[:])

  let cd_size = (46 + cd_nb.length() + cd_trailing.length()).reinterpret_as_uint()
  // End of Central Directory Record (22 bytes)
  rp_test_u32_le(out, 0x06054b50U)
  rp_test_u16_le(out, eocd_disk_num)
  rp_test_u16_le(out, 0)
  rp_test_u16_le(out, 1)
  rp_test_u16_le(out, 1)
  rp_test_u32_le(out, cd_size)
  rp_test_u32_le(out, cd_offset)
  rp_test_u16_le(out, 0)
  out.to_bytes()
}

///|
test "ByteRange construction, length, HTTP Range header, and plan_tail_probe bounds" {
  let r = @zip.ByteRange::new(100L, 199L).unwrap()
  assert_eq(r.start, 100L)
  assert_eq(r.end_inclusive, 199L)
  assert_eq(r.length(), 100L)
  assert_eq(r.to_http_range_header(), "bytes=100-199")

  let single = @zip.ByteRange::new(0L, 0L).unwrap()
  assert_eq(single.length(), 1L)
  assert_eq(single.to_http_range_header(), "bytes=0-0")

  assert_true(@zip.ByteRange::new(-1L, 10L) is Err(@zip.InvalidArchive(_)))
  assert_true(@zip.ByteRange::new(10L, 9L) is Err(@zip.InvalidArchive(_)))

  // plan_tail_probe validations
  assert_true(@zip.plan_tail_probe(21L) is Err(@zip.InvalidArchive(_)))
  assert_true(
    @zip.plan_tail_probe(1000L, tail_bytes=21L) is Err(@zip.InvalidArchive(_)),
  )

  let small = @zip.plan_tail_probe(128L).unwrap()
  assert_eq(small.start, 0L)
  assert_eq(small.end_inclusive, 127L)
  assert_eq(small.length(), 128L)

  let big = @zip.plan_tail_probe(100000L).unwrap()
  assert_eq(big.start, 100000L - 65558L)
  assert_eq(big.end_inclusive, 99999L)
  assert_eq(big.length(), 65558L)
}

///|
test "Full simulated remote HTTP Range flow over encode_store_zip with inner member slicing" {
  let member1 = @gzip.compress(b"WARC-member-one-body", level=6)
  let member2 = @gzip.compress(b"WARC-member-two-body-payload", level=6)
  let warc_buf = @buffer.Buffer(capacity=member1.length() + member2.length())
  warc_buf.write_bytesview(member1[:])
  warc_buf.write_bytesview(member2[:])
  let warc_bytes = warc_buf.to_bytes()
  let dp_bytes = b"{\"profile\":\"data-package\",\"wacz_version\":\"1.1.1\"}\n"
  let utf8_page = b"{\"url\":\"https://example.org/caf\\u00e9\"}\n"

  let archive = @zip.encode_store_zip([
    @zip.ZipInputEntry::new("archive/data.warc.gz", warc_bytes),
    @zip.ZipInputEntry::new("datapackage.json", dp_bytes),
    @zip.ZipInputEntry::new("pages/café.jsonl", utf8_page),
  ]).unwrap()
  let total_size = archive.length().to_int64()

  // Step 1: Suffix probe & remote EOCD parse (CD fits inside tail)
  let tail_range = @zip.plan_tail_probe(total_size).unwrap()
  let tail_slice = rp_test_slice(archive, tail_range)
  let plan = @zip.parse_remote_eocd(total_size, tail_range.start, tail_slice).unwrap()
  assert_eq(plan.total_size, total_size)
  assert_eq(plan.entry_count, 3L)
  assert_eq(plan.cd_in_tail, true)
  assert_eq(plan.cd_range.start, plan.cd_offset)
  assert_eq(plan.cd_range.length(), plan.cd_size)

  // Step 2: Slice CD directly from tail window & parse Central Directory
  let cd_rel_start = (plan.cd_offset - tail_range.start).to_int()
  let cd_rel_end = cd_rel_start + plan.cd_size.to_int()
  let entries = @zip.parse_remote_central_directory(
    tail_slice[cd_rel_start:cd_rel_end],
    plan,
  ).unwrap()
  assert_eq(entries.length(), 3)
  assert_eq(entries[0].name, "archive/data.warc.gz")
  assert_eq(entries[0].data_offset, -1L)
  assert_eq(entries[1].name, "datapackage.json")
  assert_eq(entries[2].name, "pages/café.jsonl")

  // Step 3: Fetch & extract metadata entries via plan_entry_fetch + extract_from_lfh_window
  let dp_range = @zip.plan_entry_fetch(entries[1], total_size).unwrap()
  let (dp_out, dp_data_off) = @zip.extract_from_lfh_window(
    entries[1],
    dp_range.start,
    rp_test_slice(archive, dp_range),
  ).unwrap()
  assert_eq(dp_out, dp_bytes)
  assert_eq(
    dp_data_off,
    entries[1].local_header_offset +
    30L +
    @utf8.encode("datapackage.json").length().to_int64(),
  )

  let utf8_range = @zip.plan_entry_fetch(entries[2], total_size).unwrap()
  let (utf8_out, utf8_data_off) = @zip.extract_from_lfh_window(
    entries[2],
    utf8_range.start,
    rp_test_slice(archive, utf8_range),
  ).unwrap()
  assert_eq(utf8_out, utf8_page)
  assert_eq(
    utf8_data_off,
    entries[2].local_header_offset +
    30L +
    @utf8.encode("pages/café.jsonl").length().to_int64(),
  )

  // Step 4: Probe LFH header of STORE WARC entry, resolve verified data_offset, and Range-slice member 2
  let lfh_probe = @zip.plan_lfh_header_probe(entries[0], total_size).unwrap()
  assert_eq(
    lfh_probe.length(),
    30L + @utf8.encode("archive/data.warc.gz").length().to_int64(),
  )
  let warc_data_off = @zip.parse_lfh_data_offset(
    entries[0],
    rp_test_slice(archive, lfh_probe),
  ).unwrap()
  assert_eq(warc_data_off, 30L + 20L)

  let m2_range = @zip.plan_store_member_range(
    entries[0],
    warc_data_off,
    member1.length().to_int64(),
    member2.length().to_int64(),
  ).unwrap()
  let m2_bytes = rp_test_slice(archive, m2_range)
  assert_eq(m2_bytes.to_owned(), member2)
  assert_eq(@gzip.decompress(m2_bytes), Ok(b"WARC-member-two-body-payload"))
}

///|
test "Large archive simulation where tail_bytes=64 leaves cd_in_tail=false requiring separate CD Range fetch" {
  let blob1 = Bytes::makei(256, i => (65 + i % 26).to_byte())
  let blob2 = Bytes::makei(192, i => (97 + i % 26).to_byte())
  let archive = @zip.encode_store_zip([
    @zip.ZipInputEntry::new("archive/part-01.warc.gz", blob1),
    @zip.ZipInputEntry::new("archive/part-02.warc.gz", blob2),
    @zip.ZipInputEntry::new("datapackage.json", b"{\"ok\":true}\n"),
  ]).unwrap()
  let total_size = archive.length().to_int64()

  // Initial tail probe of only 64 bytes covers EOCD (22 bytes) but NOT the full CD (> 180 bytes)
  let tail_range = @zip.plan_tail_probe(total_size, tail_bytes=64L).unwrap()
  assert_eq(tail_range.length(), 64L)
  let plan = @zip.parse_remote_eocd(
    total_size,
    tail_range.start,
    rp_test_slice(archive, tail_range),
  ).unwrap()
  assert_eq(plan.cd_in_tail, false)
  assert_eq(plan.entry_count, 3L)

  // Separate second HTTP Range fetch specifically for plan.cd_range
  let cd_slice = rp_test_slice(archive, plan.cd_range)
  let entries = @zip.parse_remote_central_directory(cd_slice, plan).unwrap()
  assert_eq(entries.length(), 3)
  assert_eq(entries[1].name, "archive/part-02.warc.gz")

  let fetch2 = @zip.plan_entry_fetch(entries[1], total_size).unwrap()
  let (out2, _) = @zip.extract_from_lfh_window(
    entries[1],
    fetch2.start,
    rp_test_slice(archive, fetch2),
  ).unwrap()
  assert_eq(out2, blob2)

  // Misaligned tail window (does not end at total_size) must be rejected
  assert_true(
    @zip.parse_remote_eocd(
      total_size,
      tail_range.start - 1L,
      rp_test_slice(archive, tail_range),
    )
    is Err(@zip.InvalidArchive(_)),
  )
}

///|
test "DEFLATE entry extracts via extract_from_lfh_window and is rejected by plan_store_member_range" {
  let plain = b"remote HTTP 206 Range DEFLATE extraction test payload repeated repeated repeated"
  let deflated = @gzip.deflate_raw(plain, level=6)
  let raw = rp_test_build_single_zip(
    "indexes/index.cdx.gz",
    "indexes/index.cdx.gz",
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
  let total_size = raw.length().to_int64()
  let tail_range = @zip.plan_tail_probe(total_size).unwrap()
  let plan = @zip.parse_remote_eocd(
    total_size,
    tail_range.start,
    rp_test_slice(raw, tail_range),
  ).unwrap()
  let entries = @zip.parse_remote_central_directory(
    rp_test_slice(raw, plan.cd_range),
    plan,
  ).unwrap()
  assert_eq(entries.length(), 1)
  assert_eq(entries[0].compression_method, 8)

  let entry_range = @zip.plan_entry_fetch(entries[0], total_size).unwrap()
  let (extracted, data_off) = @zip.extract_from_lfh_window(
    entries[0],
    entry_range.start,
    rp_test_slice(raw, entry_range),
  ).unwrap()
  assert_eq(extracted, plain)
  assert_eq(
    data_off,
    30L + @utf8.encode("indexes/index.cdx.gz").length().to_int64(),
  )

  // max_output_bytes limit enforced on DEFLATE extraction
  assert_true(
    @zip.extract_from_lfh_window(
      entries[0],
      entry_range.start,
      rp_test_slice(raw, entry_range),
      max_output_bytes=16,
    )
    is Err(@zip.DecompressError(@gzip.LimitExceeded(_))),
  )

  // plan_store_member_range MUST reject DEFLATE (method=8) with UnsupportedMethod(8)
  assert_eq(
    @zip.plan_store_member_range(entries[0], data_off, 0L, 8L),
    Err(@zip.UnsupportedMethod(8)),
  )
}

///|
test "Non-zero LFH extra field (12 bytes in LFH, 0 in CDFH) resolves exact data_offset in probe and window extract" {
  let payload = b"payload-strictly-after-12-byte-lfh-extra-field"
  let lfh_extra = b"\x55\x54\x08\x00\x01\x02\x03\x04\x05\x06\x07\x08"
  assert_eq(lfh_extra.length(), 12)
  let raw = rp_test_build_single_zip(
    "archive/extra.warc.gz",
    "archive/extra.warc.gz",
    payload,
    @gzip.crc32(payload),
    lfh_extra~,
  )
  let total_size = raw.length().to_int64()
  let tail_range = @zip.plan_tail_probe(total_size).unwrap()
  let plan = @zip.parse_remote_eocd(
    total_size,
    tail_range.start,
    rp_test_slice(raw, tail_range),
  ).unwrap()
  let entries = @zip.parse_remote_central_directory(
    rp_test_slice(raw, plan.cd_range),
    plan,
  ).unwrap()
  assert_eq(entries[0].extra_field_length, 0)

  let expected_data_offset = 30L +
    @utf8.encode("archive/extra.warc.gz").length().to_int64() +
    12L

  // Minimal 30 + name_len LFH header probe still resolves exact data_offset including 12-byte extra field
  let probe_range = @zip.plan_lfh_header_probe(entries[0], total_size).unwrap()
  let probed_offset = @zip.parse_lfh_data_offset(
    entries[0],
    rp_test_slice(raw, probe_range),
  ).unwrap()
  assert_eq(probed_offset, expected_data_offset)

  // Member range using probed_offset slices exact inner substring
  let sub_range = @zip.plan_store_member_range(
    entries[0],
    probed_offset,
    8L,
    8L,
  ).unwrap()
  assert_eq(rp_test_slice(raw, sub_range).to_owned(), b"strictly")

  // Default plan_entry_fetch (lfh_extra_slack=256) covers the 12-byte LFH extra cleanly
  let win_range = @zip.plan_entry_fetch(entries[0], total_size).unwrap()
  let (extracted, win_data_off) = @zip.extract_from_lfh_window(
    entries[0],
    win_range.start,
    rp_test_slice(raw, win_range),
  ).unwrap()
  assert_eq(extracted, payload)
  assert_eq(win_data_off, expected_data_offset)

  // Zero slack window is 12 bytes short and must fail cleanly with TruncatedEntry
  let tight_range = @zip.plan_entry_fetch(
    entries[0],
    total_size,
    lfh_extra_slack=0L,
  ).unwrap()
  assert_true(
    @zip.extract_from_lfh_window(
      entries[0],
      tight_range.start,
      rp_test_slice(raw, tight_range),
    )
    is Err(@zip.TruncatedEntry(_)),
  )
}

///|
test "Security negative tests on remote EOCD and Central Directory parsing" {
  // 1. Duplicate entry in remote CD
  let dup_raw = rp_test_build_raw_store_zip([
    ("dup.txt", b"first"),
    ("dup.txt", b"second"),
  ])
  let dup_size = dup_raw.length().to_int64()
  let dup_plan = @zip.parse_remote_eocd(dup_size, 0L, dup_raw[:]).unwrap()
  match
    @zip.parse_remote_central_directory(
      rp_test_slice(dup_raw, dup_plan.cd_range),
      dup_plan,
    ) {
    Err(@zip.InvalidPath(msg)) => assert_true(msg.contains("duplicate"))
    _ => fail("expected InvalidPath for duplicate remote CD entry")
  }

  // 2. Path traversal (../evil) and absolute path (/abs) in remote CD
  for bad_name in ["../evil", "/abs.txt", "a\\b.txt"] {
    let bad_raw = rp_test_build_raw_store_zip([(bad_name, b"x")])
    let bad_size = bad_raw.length().to_int64()
    let bad_plan = @zip.parse_remote_eocd(bad_size, 0L, bad_raw[:]).unwrap()
    assert_true(
      @zip.parse_remote_central_directory(
        rp_test_slice(bad_raw, bad_plan.cd_range),
        bad_plan,
      )
      is Err(@zip.InvalidPath(_)),
    )
  }

  // 3. Encrypted flag in remote CD
  let enc_raw = rp_test_build_single_zip(
    "secret.txt",
    "secret.txt",
    b"cipher",
    @gzip.crc32(b"cipher"),
    lfh_flags=0x0001,
    cd_flags=0x0001,
  )
  let enc_size = enc_raw.length().to_int64()
  let enc_plan = @zip.parse_remote_eocd(enc_size, 0L, enc_raw[:]).unwrap()
  match
    @zip.parse_remote_central_directory(
      rp_test_slice(enc_raw, enc_plan.cd_range),
      enc_plan,
    ) {
    Err(@zip.InvalidArchive(msg)) => assert_true(msg.contains("encrypted"))
    _ => fail("expected InvalidArchive for encrypted remote CD entry")
  }

  // 4. Unsupported compression method in remote CD
  let zstd_raw = rp_test_build_single_zip(
    "z.txt",
    "z.txt",
    b"data",
    @gzip.crc32(b"data"),
    lfh_method=93,
    cd_method=93,
  )
  let zstd_size = zstd_raw.length().to_int64()
  let zstd_plan = @zip.parse_remote_eocd(zstd_size, 0L, zstd_raw[:]).unwrap()
  assert_eq(
    @zip.parse_remote_central_directory(
      rp_test_slice(zstd_raw, zstd_plan.cd_range),
      zstd_plan,
    ),
    Err(@zip.UnsupportedMethod(93)),
  )

  // 5. Multi-disk EOCD rejected by parse_remote_eocd
  let md_raw = rp_test_build_single_zip(
    "a.txt",
    "a.txt",
    b"hi",
    @gzip.crc32(b"hi"),
    eocd_disk_num=1,
  )
  match @zip.parse_remote_eocd(md_raw.length().to_int64(), 0L, md_raw[:]) {
    Err(@zip.InvalidArchive(msg)) => assert_true(msg.contains("multi-disk"))
    _ => fail("expected InvalidArchive for multi-disk EOCD")
  }

  // 6. Trailing unparsed bytes in remote CD rejected
  let trail_raw = rp_test_build_single_zip(
    "a.txt",
    "a.txt",
    b"hi",
    @gzip.crc32(b"hi"),
    cd_trailing=b"\xde\xad\xbe\xef",
  )
  let trail_plan = @zip.parse_remote_eocd(
    trail_raw.length().to_int64(),
    0L,
    trail_raw[:],
  ).unwrap()
  match
    @zip.parse_remote_central_directory(
      rp_test_slice(trail_raw, trail_plan.cd_range),
      trail_plan,
    ) {
    Err(@zip.InvalidArchive(msg)) =>
      assert_true(msg.contains("trailing unparsed bytes"))
    _ => fail("expected InvalidArchive for trailing unparsed CD bytes")
  }

  // 7. Empty zero-entry archive (cd_size == 0) rejected by parse_remote_eocd
  let empty_raw = @zip.encode_store_zip([]).unwrap()
  match
    @zip.parse_remote_eocd(empty_raw.length().to_int64(), 0L, empty_raw[:]) {
    Err(@zip.InvalidArchive(msg)) =>
      assert_true(msg.contains("empty Central Directory"))
    _ => fail("expected InvalidArchive for empty Central Directory")
  }
}

///|
test "Security negative tests on LFH cross-checks, CRC mismatch, and out-of-bounds member ranges" {
  // 1. LFH/CDFH filename mismatch (same length and different length)
  let name_mismatch = rp_test_build_single_zip(
    "lfh1.txt",
    "cdfh.txt",
    b"hello",
    @gzip.crc32(b"hello"),
  )
  let nm_size = name_mismatch.length().to_int64()
  let nm_plan = @zip.parse_remote_eocd(nm_size, 0L, name_mismatch[:]).unwrap()
  let nm_entries = @zip.parse_remote_central_directory(
    rp_test_slice(name_mismatch, nm_plan.cd_range),
    nm_plan,
  ).unwrap()
  match @zip.parse_lfh_data_offset(nm_entries[0], name_mismatch[:]) {
    Err(@zip.InvalidArchive(msg)) =>
      assert_true(msg.contains("filename mismatch"))
    _ => fail("expected InvalidArchive for LFH/CDFH filename mismatch")
  }
  assert_true(
    @zip.extract_from_lfh_window(nm_entries[0], 0L, name_mismatch[:])
    is Err(@zip.InvalidArchive(_)),
  )

  let name_len_mismatch = rp_test_build_single_zip(
    "long_lfh_name.txt",
    "cd.txt",
    b"hello",
    @gzip.crc32(b"hello"),
  )
  let nlm_size = name_len_mismatch.length().to_int64()
  let nlm_plan = @zip.parse_remote_eocd(nlm_size, 0L, name_len_mismatch[:]).unwrap()
  let nlm_entries = @zip.parse_remote_central_directory(
    rp_test_slice(name_len_mismatch, nlm_plan.cd_range),
    nlm_plan,
  ).unwrap()
  match @zip.parse_lfh_data_offset(nlm_entries[0], name_len_mismatch[:]) {
    Err(@zip.InvalidArchive(msg)) =>
      assert_true(msg.contains("filename length mismatch"))
    _ => fail("expected InvalidArchive for LFH/CDFH filename length mismatch")
  }

  // 1b. LFH/CDFH compression method and flags mismatch
  let meth_mismatch = rp_test_build_single_zip(
    "m.txt",
    "m.txt",
    b"hello",
    @gzip.crc32(b"hello"),
    lfh_method=8,
    cd_method=0,
  )
  let mm_plan = @zip.parse_remote_eocd(
    meth_mismatch.length().to_int64(),
    0L,
    meth_mismatch[:],
  ).unwrap()
  let mm_entries = @zip.parse_remote_central_directory(
    rp_test_slice(meth_mismatch, mm_plan.cd_range),
    mm_plan,
  ).unwrap()
  match @zip.parse_lfh_data_offset(mm_entries[0], meth_mismatch[:]) {
    Err(@zip.InvalidArchive(msg)) =>
      assert_true(msg.contains("compression method mismatch"))
    _ => fail("expected InvalidArchive for LFH/CDFH method mismatch")
  }

  let flags_mismatch = rp_test_build_single_zip(
    "f.txt",
    "f.txt",
    b"hello",
    @gzip.crc32(b"hello"),
    lfh_flags=0x0000,
    cd_flags=0x0800,
  )
  let fm_plan = @zip.parse_remote_eocd(
    flags_mismatch.length().to_int64(),
    0L,
    flags_mismatch[:],
  ).unwrap()
  let fm_entries = @zip.parse_remote_central_directory(
    rp_test_slice(flags_mismatch, fm_plan.cd_range),
    fm_plan,
  ).unwrap()
  match @zip.parse_lfh_data_offset(fm_entries[0], flags_mismatch[:]) {
    Err(@zip.InvalidArchive(msg)) =>
      assert_true(msg.contains("general purpose flags mismatch"))
    _ => fail("expected InvalidArchive for LFH/CDFH flags mismatch")
  }

  // 2. LFH/CDFH CRC-32 mismatch (when Bit 3 is clear)
  let bad_crc_hdr = rp_test_build_single_zip(
    "c.txt",
    "c.txt",
    b"hello",
    @gzip.crc32(b"hello"),
    lfh_crc_override=Some(0x12345678U),
  )
  let bc_plan = @zip.parse_remote_eocd(
    bad_crc_hdr.length().to_int64(),
    0L,
    bad_crc_hdr[:],
  ).unwrap()
  let bc_entries = @zip.parse_remote_central_directory(
    rp_test_slice(bad_crc_hdr, bc_plan.cd_range),
    bc_plan,
  ).unwrap()
  match @zip.parse_lfh_data_offset(bc_entries[0], bad_crc_hdr[:]) {
    Err(@zip.InvalidArchive(msg)) => assert_true(msg.contains("CRC-32"))
    _ => fail("expected InvalidArchive for LFH/CDFH CRC-32 mismatch")
  }

  // 3. Payload bitflip caught by CRC-32 in extract_from_lfh_window
  let ok_raw = @zip.encode_store_zip([
    @zip.ZipInputEntry::new("data.bin", b"0123456789"),
  ]).unwrap()
  let ok_size = ok_raw.length().to_int64()
  let ok_plan = @zip.parse_remote_eocd(ok_size, 0L, ok_raw[:]).unwrap()
  let ok_entries = @zip.parse_remote_central_directory(
    rp_test_slice(ok_raw, ok_plan.cd_range),
    ok_plan,
  ).unwrap()
  let data_off = @zip.parse_lfh_data_offset(ok_entries[0], ok_raw[:]).unwrap()
  let corrupt_idx = data_off.to_int()
  let corrupt_raw = Bytes::makei(ok_raw.length(), i => {
    if i == corrupt_idx {
      (ok_raw[i].to_int() ^ 0xff).to_byte()
    } else {
      ok_raw[i]
    }
  })
  assert_true(
    @zip.extract_from_lfh_window(ok_entries[0], 0L, corrupt_raw[:])
    is Err(@zip.ChecksumMismatch(_)),
  )

  // 4. Out-of-bounds plan_store_member_range calls
  assert_true(
    @zip.plan_store_member_range(ok_entries[0], -1L, 0L, 4L)
    is Err(@zip.TruncatedEntry(_)),
  )
  assert_true(
    @zip.plan_store_member_range(ok_entries[0], data_off, -1L, 4L)
    is Err(@zip.TruncatedEntry(_)),
  )
  assert_true(
    @zip.plan_store_member_range(ok_entries[0], data_off, 0L, 0L)
    is Err(@zip.TruncatedEntry(_)),
  )
  assert_true(
    @zip.plan_store_member_range(ok_entries[0], data_off, 6L, 5L)
    is Err(@zip.TruncatedEntry(_)),
  )
  // Exact end boundary succeeds
  let last4 = @zip.plan_store_member_range(ok_entries[0], data_off, 6L, 4L).unwrap()
  assert_eq(rp_test_slice(ok_raw, last4).to_owned(), b"6789")
}

///|
test "ZIP64 remote >4 GiB EOCD, CD extra field, LFH probe, and member range planning without allocating 4 GiB" {
  let total_size = 5000000000L
  let cd_offset = 4500000000L
  let lfh_offset = 4400000000L
  let entry_name = "archive/huge.warc.gz"
  let name_bytes = @utf8.encode(entry_name)
  let payload_size = 1048576L
  let dummy_crc = 0xaabbccddU

  // Build synthetic Central Directory entry with 0xffffffffU LFH offset + 0x0001 ZIP64 extra (12 bytes)
  let cd_buf = @buffer.Buffer()
  rp_test_u32_le(cd_buf, 0x02014b50U)
  rp_test_u16_le(cd_buf, 0x032d)
  rp_test_u16_le(cd_buf, 45)
  rp_test_u16_le(cd_buf, 0x0800)
  rp_test_u16_le(cd_buf, 0)
  rp_test_u16_le(cd_buf, 0)
  rp_test_u16_le(cd_buf, 0x0021)
  rp_test_u32_le(cd_buf, dummy_crc)
  rp_test_u32_le(cd_buf, payload_size.to_int().reinterpret_as_uint())
  rp_test_u32_le(cd_buf, payload_size.to_int().reinterpret_as_uint())
  rp_test_u16_le(cd_buf, name_bytes.length())
  rp_test_u16_le(cd_buf, 12) // ZIP64 extra field length
  rp_test_u16_le(cd_buf, 0)
  rp_test_u16_le(cd_buf, 0)
  rp_test_u16_le(cd_buf, 0)
  rp_test_u32_le(cd_buf, 0x81a40000U)
  rp_test_u32_le(cd_buf, 0xffffffffU)
  cd_buf.write_bytesview(name_bytes[:])
  rp_test_u16_le(cd_buf, 0x0001)
  rp_test_u16_le(cd_buf, 8)
  rp_test_u64_le(cd_buf, lfh_offset)
  let cd_bytes = cd_buf.to_bytes()
  let cd_size = cd_bytes.length().to_int64()

  // Build synthetic ZIP64 tail window: 10-byte prefix + 56-byte ZIP64 EOCD + 20-byte Locator + 22-byte EOCD
  let z64_eocd_offset = total_size - 22L - 20L - 56L
  let tail_buf = @buffer.Buffer()
  tail_buf.write_bytesview(b"0123456789"[:])
  // ZIP64 EOCD Record (56 bytes)
  rp_test_u32_le(tail_buf, 0x06064b50U)
  rp_test_u64_le(tail_buf, 44L)
  rp_test_u16_le(tail_buf, 0x032d)
  rp_test_u16_le(tail_buf, 45)
  rp_test_u32_le(tail_buf, 0U)
  rp_test_u32_le(tail_buf, 0U)
  rp_test_u64_le(tail_buf, 1L)
  rp_test_u64_le(tail_buf, 1L)
  rp_test_u64_le(tail_buf, cd_size)
  rp_test_u64_le(tail_buf, cd_offset)
  // ZIP64 EOCD Locator (20 bytes)
  rp_test_u32_le(tail_buf, 0x07064b50U)
  rp_test_u32_le(tail_buf, 0U)
  rp_test_u64_le(tail_buf, z64_eocd_offset)
  rp_test_u32_le(tail_buf, 1U)
  // Standard EOCD with sentinels (22 bytes)
  rp_test_u32_le(tail_buf, 0x06054b50U)
  rp_test_u16_le(tail_buf, 0)
  rp_test_u16_le(tail_buf, 0)
  rp_test_u16_le(tail_buf, 1)
  rp_test_u16_le(tail_buf, 1)
  rp_test_u32_le(tail_buf, 0xffffffffU)
  rp_test_u32_le(tail_buf, 0xffffffffU)
  rp_test_u16_le(tail_buf, 0)
  let tail_bytes = tail_buf.to_bytes()
  let tail_start = total_size - tail_bytes.length().to_int64()

  let plan = @zip.parse_remote_eocd(total_size, tail_start, tail_bytes[:]).unwrap()
  assert_eq(plan.cd_offset, cd_offset)
  assert_eq(plan.cd_size, cd_size)
  assert_eq(plan.cd_upper_bound, z64_eocd_offset)
  assert_eq(plan.entry_count, 1L)
  assert_eq(plan.cd_in_tail, false)
  assert_eq(
    plan.cd_range.to_http_range_header(),
    "bytes=4500000000-\{(cd_offset + cd_size - 1L).to_string()}",
  )

  // Tail window that only includes Locator + EOCD (missing ZIP64 EOCD record) asks caller to retry
  let short_tail = tail_bytes[tail_bytes.length() - 42:tail_bytes.length()]
  let short_start = total_size - 42L
  match @zip.parse_remote_eocd(total_size, short_start, short_tail) {
    Err(@zip.InvalidArchive(msg)) => assert_true(msg.contains("tail window"))
    _ => fail("expected InvalidArchive when ZIP64 EOCD lies before tail window")
  }

  // Parse remote ZIP64 CD and plan >4 GiB LFH probe + member range
  let entries = @zip.parse_remote_central_directory(cd_bytes[:], plan).unwrap()
  assert_eq(entries.length(), 1)
  assert_eq(entries[0].local_header_offset, lfh_offset)
  let lfh_probe = @zip.plan_lfh_header_probe(entries[0], total_size).unwrap()
  assert_eq(lfh_probe.start, lfh_offset)
  assert_eq(lfh_probe.length(), 30L + name_bytes.length().to_int64())

  // Synthesize matching LFH header (with 4-byte LFH extra) and verify >4 GiB member range
  let lfh_buf = @buffer.Buffer()
  rp_test_u32_le(lfh_buf, 0x04034b50U)
  rp_test_u16_le(lfh_buf, 45)
  rp_test_u16_le(lfh_buf, 0x0800)
  rp_test_u16_le(lfh_buf, 0)
  rp_test_u16_le(lfh_buf, 0)
  rp_test_u16_le(lfh_buf, 0x0021)
  rp_test_u32_le(lfh_buf, dummy_crc)
  rp_test_u32_le(lfh_buf, payload_size.to_int().reinterpret_as_uint())
  rp_test_u32_le(lfh_buf, payload_size.to_int().reinterpret_as_uint())
  rp_test_u16_le(lfh_buf, name_bytes.length())
  rp_test_u16_le(lfh_buf, 4)
  lfh_buf.write_bytesview(name_bytes[:])
  let data_off = @zip.parse_lfh_data_offset(entries[0], lfh_buf.to_bytes()[:]).unwrap()
  assert_eq(data_off, lfh_offset + 30L + name_bytes.length().to_int64() + 4L)

  let member_range = @zip.plan_store_member_range(
    entries[0],
    data_off,
    1000L,
    4096L,
  ).unwrap()
  assert_eq(member_range.start, data_off + 1000L)
  assert_eq(member_range.end_inclusive, data_off + 5095L)
  assert_eq(member_range.length(), 4096L)
}
