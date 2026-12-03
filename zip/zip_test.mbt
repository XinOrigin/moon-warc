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
