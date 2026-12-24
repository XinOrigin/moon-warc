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
  t_ia0(@zip.ByteRange::new(-1L, 10L))
  t_ia0(@zip.ByteRange::new(10L, 9L))
  t_ia0(@zip.plan_tail_probe(21L))
  t_ia0(@zip.plan_tail_probe(1000L, tail_bytes=21L))
  let small = @zip.plan_tail_probe(128L).unwrap()
  assert_eq(small, @zip.ByteRange::new(0L, 127L).unwrap())
  assert_eq(small.length(), 128L)
  let big = @zip.plan_tail_probe(100000L).unwrap()
  assert_eq(big, @zip.ByteRange::new(100000L - 65664L, 99999L).unwrap())
  assert_eq(big.length(), 65664L)
}

///|
test "Full simulated remote HTTP Range flow over encode_store_zip with inner member slicing" {
  let m1 = @gzip.compress(b"WARC-member-one-body", level=6)
  let m2 = @gzip.compress(b"WARC-member-two-body-payload", level=6)
  let warc = m1 + m2
  let dp = b"{\"profile\":\"data-package\",\"wacz_version\":\"1.1.1\"}\n"
  let page = b"{\"url\":\"https://example.org/caf\\u00e9\"}\n"
  let archive = @zip.encode_store_zip([
    @zip.ZipInputEntry::new("archive/data.warc.gz", warc),
    @zip.ZipInputEntry::new("datapackage.json", dp),
    @zip.ZipInputEntry::new("pages/café.jsonl", page),
  ]).unwrap()
  let total = archive.length().to_int64()
  let tail = @zip.plan_tail_probe(total).unwrap()
  let tail_slice = t_slice(archive, tail)
  let plan = @zip.parse_remote_eocd(total, tail.start, tail_slice).unwrap()
  assert_eq(plan.total_size, total)
  assert_eq(plan.entry_count, 3L)
  assert_eq(plan.cd_in_tail, true)
  assert_eq(plan.cd_range.start, plan.cd_offset)
  assert_eq(plan.cd_range.length(), plan.cd_size)
  let cd_rel = (plan.cd_offset - tail.start).to_int()
  let cd_slice = tail_slice[cd_rel:cd_rel + plan.cd_size.to_int()]
  let entries = @zip.parse_remote_central_directory(cd_slice, plan).unwrap()
  assert_eq(entries.length(), 3)
  assert_eq(entries[0].name, "archive/data.warc.gz")
  assert_eq(entries[0].data_offset, -1L)
  assert_eq(entries[1].name, "datapackage.json")
  assert_eq(entries[2].name, "pages/café.jsonl")
  let ext = fn(e : @zip.ZipEntryMeta, r : @zip.ByteRange) {
    @zip.extract_from_lfh_window(e, r.start, t_slice(archive, r)).unwrap()
  }
  let dp_range = @zip.plan_entry_fetch(entries[1], total).unwrap()
  let (dp_out, dp_off) = ext(entries[1], dp_range)
  assert_eq(dp_out, dp)
  assert_eq(dp_off, entries[1].local_header_offset + 30L + 16L)
  let page_range = @zip.plan_entry_fetch(entries[2], total).unwrap()
  let (page_out, page_off) = ext(entries[2], page_range)
  assert_eq(page_out, page)
  let page_nl = @utf8.encode("pages/café.jsonl").length().to_int64()
  assert_eq(page_off, entries[2].local_header_offset + 30L + page_nl)
  let probe = @zip.plan_lfh_header_probe(entries[0], total).unwrap()
  let warc_nl = @utf8.encode("archive/data.warc.gz").length().to_int64()
  assert_eq(probe.length(), 30L + warc_nl)
  let warc_off = @zip.parse_lfh_data_offset(entries[0], t_slice(archive, probe)).unwrap()
  assert_eq(warc_off, 30L + 20L)
  let m1l = m1.length().to_int64()
  let m2l = m2.length().to_int64()
  let m2_range = @zip.plan_store_member_range(entries[0], warc_off, m1l, m2l).unwrap()
  let m2_bytes = t_slice(archive, m2_range)
  assert_eq(m2_bytes.to_owned(), m2)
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
  let total = archive.length().to_int64()
  let tail = @zip.plan_tail_probe(total, tail_bytes=64L).unwrap()
  assert_eq(tail.length(), 64L)
  let plan = @zip.parse_remote_eocd(total, tail.start, t_slice(archive, tail)).unwrap()
  assert_eq(plan.cd_in_tail, false)
  assert_eq(plan.entry_count, 3L)
  let entries = @zip.parse_remote_central_directory(
    t_slice(archive, plan.cd_range),
    plan,
  ).unwrap()
  assert_eq(entries.length(), 3)
  assert_eq(entries[1].name, "archive/part-02.warc.gz")
  let fetch2 = @zip.plan_entry_fetch(entries[1], total).unwrap()
  let (out2, _) = @zip.extract_from_lfh_window(
    entries[1],
    fetch2.start,
    t_slice(archive, fetch2),
  ).unwrap()
  assert_eq(out2, blob2)
  t_ia0(@zip.parse_remote_eocd(total, tail.start - 1L, t_slice(archive, tail)))
}

///|
test "DEFLATE entry extracts via extract_from_lfh_window and is rejected by plan_store_member_range" {
  let plain = b"remote HTTP 206 Range DEFLATE extraction test payload repeated repeated repeated"
  let raw = t_def("indexes/index.cdx.gz", plain)
  let total = raw.length().to_int64()
  let tail = @zip.plan_tail_probe(total).unwrap()
  let plan = @zip.parse_remote_eocd(total, tail.start, t_slice(raw, tail)).unwrap()
  let entries = @zip.parse_remote_central_directory(
    t_slice(raw, plan.cd_range),
    plan,
  ).unwrap()
  assert_eq(entries.length(), 1)
  assert_eq(entries[0].compression_method, 8)
  let er = @zip.plan_entry_fetch(entries[0], total).unwrap()
  let (extracted, data_off) = @zip.extract_from_lfh_window(
    entries[0],
    er.start,
    t_slice(raw, er),
  ).unwrap()
  assert_eq(extracted, plain)
  assert_eq(
    data_off,
    30L + @utf8.encode("indexes/index.cdx.gz").length().to_int64(),
  )
  t_lim(
    @zip.extract_from_lfh_window(
      entries[0],
      er.start,
      t_slice(raw, er),
      max_output_bytes=16,
    ),
  )
  assert_eq(
    @zip.plan_store_member_range(entries[0], data_off, 0L, 8L),
    Err(@zip.UnsupportedMethod(8)),
  )
}

///|
test "Non-zero LFH extra field (12 bytes in LFH, 0 in CDFH) resolves exact data_offset in probe and window extract" {
  let payload = b"payload-strictly-after-12-byte-lfh-extra-field"
  let extra = b"\x55\x54\x08\x00\x01\x02\x03\x04\x05\x06\x07\x08"
  assert_eq(extra.length(), 12)
  let raw = t_zip("archive/extra.warc.gz", payload, le=extra)
  let total = raw.length().to_int64()
  let tail = @zip.plan_tail_probe(total).unwrap()
  let plan = @zip.parse_remote_eocd(total, tail.start, t_slice(raw, tail)).unwrap()
  let entries = @zip.parse_remote_central_directory(
    t_slice(raw, plan.cd_range),
    plan,
  ).unwrap()
  assert_eq(entries[0].extra_field_length, 0)
  let expected = 30L +
    @utf8.encode("archive/extra.warc.gz").length().to_int64() +
    12L
  let probe = @zip.plan_lfh_header_probe(entries[0], total).unwrap()
  let probed = @zip.parse_lfh_data_offset(entries[0], t_slice(raw, probe)).unwrap()
  assert_eq(probed, expected)
  let sub = @zip.plan_store_member_range(entries[0], probed, 8L, 8L).unwrap()
  assert_eq(t_slice(raw, sub).to_owned(), b"strictly")
  let win = @zip.plan_entry_fetch(entries[0], total).unwrap()
  let (extracted, win_off) = @zip.extract_from_lfh_window(
    entries[0],
    win.start,
    t_slice(raw, win),
  ).unwrap()
  assert_eq(extracted, payload)
  assert_eq(win_off, expected)
  let tight = @zip.plan_entry_fetch(entries[0], total, lfh_extra_slack=0L).unwrap()
  t_te(
    @zip.extract_from_lfh_window(entries[0], tight.start, t_slice(raw, tight)),
  )
}

///|
test "Security negative tests on remote EOCD and Central Directory parsing" {
  let dup = t_raw_zip([("dup.txt", b"first"), ("dup.txt", b"second")])
  match t_cd_res(dup) {
    Err(@zip.InvalidPath(msg)) => assert_true(msg.contains("duplicate"))
    _ => fail("expected InvalidPath for duplicate remote CD entry")
  }
  for bad in ["../evil", "/abs.txt", "a\\b.txt"] {
    t_ip(t_cd_res(t_raw_zip([(bad, b"x")])))
  }
  t_ia_res(
    t_cd_res(t_zip("secret.txt", b"cipher", lf=0x0001, cf=0x0001)),
    "encrypted",
  )
  assert_eq(
    t_cd_res(t_zip("z.txt", b"data", lm=93, cm=93)),
    Err(@zip.UnsupportedMethod(93)),
  )
  t_eocd_ia(t_zip("a.txt", b"hi", dn=1), "multi-disk")
  t_ia_res(
    t_cd_res(t_zip("a.txt", b"hi", ct=b"\xde\xad\xbe\xef")),
    "trailing unparsed bytes",
  )
  t_eocd_ia(@zip.encode_store_zip([]).unwrap(), "empty Central Directory")
}

///|
test "Security negative tests on LFH cross-checks, CRC mismatch, and out-of-bounds member ranges" {
  let cases : Array[(Bytes, String)] = [
    (t_zip("cdfh.txt", b"hello", ln="lfh1.txt"), "filename mismatch"),
    (
      t_zip("cd.txt", b"hello", ln="long_lfh_name.txt"),
      "filename length mismatch",
    ),
    (t_zip("m.txt", b"hello", lm=8, cm=0), "compression method mismatch"),
    (
      t_zip("f.txt", b"hello", lf=0x0000, cf=0x0800),
      "general purpose flags mismatch",
    ),
    (t_zip("c.txt", b"hello", lr=Some(0x12345678U)), "CRC-32"),
  ]
  for c in cases {
    let raw = c.0
    let (_, es) = t_remote_entries(raw)
    t_ia_res(@zip.parse_lfh_data_offset(es[0], raw[:]), c.1)
  }
  let nm = t_zip("cdfh.txt", b"hello", ln="lfh1.txt")
  let (_, nes) = t_remote_entries(nm)
  t_ia0(@zip.extract_from_lfh_window(nes[0], 0L, nm[:]))
  let ok_raw = t_raw_zip([("data.bin", b"0123456789")])
  let (_, ok_entries) = t_remote_entries(ok_raw)
  let data_off = @zip.parse_lfh_data_offset(ok_entries[0], ok_raw[:]).unwrap()
  let idx = data_off.to_int()
  let corrupt = t_set(ok_raw, idx, (ok_raw[idx].to_int() ^ 0xff).to_byte())
  t_crc(@zip.extract_from_lfh_window(ok_entries[0], 0L, corrupt[:]))
  let d = data_off
  for r in [(-1L, 0L, 4L), (d, -1L, 4L), (d, 0L, 0L), (d, 6L, 5L)] {
    t_psr_te(ok_entries[0], r.0, r.1, r.2)
  }
  let last4 = @zip.plan_store_member_range(ok_entries[0], data_off, 6L, 4L).unwrap()
  assert_eq(t_slice(ok_raw, last4).to_owned(), b"6789")
}

///|
test "ZIP64 remote >4 GiB EOCD, CD extra field, LFH probe, and member range planning without allocating 4 GiB" {
  let total = 5000000000L
  let cd_offset = 4500000000L
  let lfh_offset = 4400000000L
  let name = "archive/huge.warc.gz"
  let nb = @utf8.encode(name)
  let crc = 0xaabbccddU
  let cd_buf = @buffer.Buffer()
  t_w32s(cd_buf, [0x02014b50U])
  t_w16s(cd_buf, [0x032d, 45, 0x0800, 0, 0, 0x0021])
  let psz = 1048576U
  t_w32s(cd_buf, [crc, psz, psz])
  t_w16s(cd_buf, [nb.length(), 12, 0, 0, 0])
  t_w32s(cd_buf, [0x81a40000U, 0xffffffffU])
  cd_buf.write_bytesview(nb[:])
  t_w16s(cd_buf, [0x0001, 8])
  t_w64s(cd_buf, [lfh_offset])
  let cd_bytes = cd_buf.to_bytes()
  let cd_size = cd_bytes.length().to_int64()
  let z64_off = total - 22L - 20L - 56L
  let tail_bytes = b"0123456789" +
    t_z64_tail(44L, b"", 1, 1, z64_off, cd_size, cd_offset)
  let tail_start = total - tail_bytes.length().to_int64()
  let plan = @zip.parse_remote_eocd(total, tail_start, tail_bytes[:]).unwrap()
  assert_eq(plan.cd_offset, cd_offset)
  assert_eq(plan.cd_size, cd_size)
  assert_eq(plan.cd_upper_bound, z64_off)
  assert_eq(plan.entry_count, 1L)
  assert_eq(plan.cd_in_tail, false)
  let hdr = "bytes=4500000000-\{(cd_offset + cd_size - 1L).to_string()}"
  assert_eq(plan.cd_range.to_http_range_header(), hdr)
  let short = tail_bytes[tail_bytes.length() - 42:tail_bytes.length()]
  t_ia_res(@zip.parse_remote_eocd(total, total - 42L, short), "tail window")
  let entries = @zip.parse_remote_central_directory(cd_bytes[:], plan).unwrap()
  assert_eq(entries.length(), 1)
  assert_eq(entries[0].local_header_offset, lfh_offset)
  let probe = @zip.plan_lfh_header_probe(entries[0], total).unwrap()
  assert_eq(probe.start, lfh_offset)
  assert_eq(probe.length(), 30L + nb.length().to_int64())
  let lfh_buf = @buffer.Buffer()
  t_w32s(lfh_buf, [0x04034b50U])
  t_w16s(lfh_buf, [45, 0x0800, 0, 0, 0x0021])
  t_w32s(lfh_buf, [crc, psz, psz])
  t_w16s(lfh_buf, [nb.length(), 4])
  lfh_buf.write_bytesview(nb[:])
  let data_off = @zip.parse_lfh_data_offset(entries[0], lfh_buf.to_bytes()[:]).unwrap()
  assert_eq(data_off, lfh_offset + 30L + nb.length().to_int64() + 4L)
  let mr = @zip.plan_store_member_range(entries[0], data_off, 1000L, 4096L).unwrap()
  assert_eq(mr.start, data_off + 1000L)
  assert_eq(mr.end_inclusive, data_off + 5095L)
  assert_eq(mr.length(), 4096L)
}

///|
test "P2-08: ByteRange rejects Int64::MAX wraparound and plan_entry_fetch clamps near Int64::MAX cleanly" {
  let m = 9223372036854775807L
  t_ia0(@zip.ByteRange::new(0L, m))
  t_ia0(@zip.ByteRange::new(10L, m))
  assert_eq(@zip.ByteRange::new(0L, m - 1L).unwrap().length(), m)
  let meta : @zip.ZipEntryMeta = {
    name: "a.txt",
    compression_method: 0,
    gp_flags: 0x0800,
    crc32: 0U,
    compressed_size: 16L,
    uncompressed_size: 16L,
    local_header_offset: m - 100L,
    data_offset: -1L,
    extra_field_length: 0,
    mod_time: 0U,
    mod_date: @zip.default_dos_date,
  }
  let r1 = @zip.plan_entry_fetch(meta, m).unwrap()
  assert_eq(r1.start, m - 100L)
  assert_eq(r1.end_inclusive, m - 1L)
  let r2 = @zip.plan_entry_fetch(meta, m, lfh_extra_slack=m).unwrap()
  assert_eq(r2.start, m - 100L)
  assert_eq(r2.end_inclusive, m - 1L)
  let r3 = @zip.plan_entry_fetch(meta, m, lfh_extra_slack=m, cd_offset=m - 20L).unwrap()
  assert_eq(r3.start, m - 100L)
  assert_eq(r3.end_inclusive, m - 21L)
}

///|
test "P1-15: cd_offset upper bound enforced in extract_from_lfh_window, parse_lfh_data_offset, and plan_store_member_range" {
  let payload = b"0123456789abcdef"
  let raw = @zip.encode_store_zip([
    @zip.ZipInputEntry::new("archive/item.bin", payload),
  ]).unwrap()
  let (plan, entries) = t_remote_entries(raw)
  let entry = entries[0]
  let bloated = t_set(t_set(raw, 28, b'\xc8'), 29, b'\x00')
  let ext = fn(b : Bytes) {
    @zip.extract_from_lfh_window(entry, 0L, b[:], cd_offset=plan.cd_offset)
  }
  t_te_res(ext(bloated), "Central Directory boundary")
  t_te_res(
    @zip.parse_lfh_data_offset(entry, bloated[:], cd_offset=plan.cd_offset),
    "Central Directory boundary",
  )
  t_te(
    @zip.plan_store_member_range(entry, entry.local_header_offset + 10L, 0L, 4L),
  )
  let cd = plan.cd_offset
  t_te_res(
    @zip.plan_store_member_range(entry, cd - 4L, 0L, 4L, cd_offset=cd),
    "Central Directory boundary",
  )
}

///|
test "P0-02: overlapping ZIP entry ranges in remote Central Directory are rejected" {
  let na = @utf8.encode("a.txt")
  let nb = @utf8.encode("b.txt")
  let cd_buf = @buffer.Buffer()
  for c in [(na, 0U), (nb, 40U)] {
    t_w32s(cd_buf, [0x02014b50U])
    t_w16s(cd_buf, [0x0314, 20, 0x0800, 0, 0, 0x0021])
    t_w32s(cd_buf, [0U, 20U, 20U])
    t_w16s(cd_buf, [c.0.length(), 0, 0, 0, 0])
    t_w32s(cd_buf, [0x81a40000U, c.1])
    cd_buf.write_bytesview(c.0[:])
  }
  let cd_bytes = cd_buf.to_bytes()
  let cd_size = cd_bytes.length().to_int64()
  let cd_offset = 200L
  let cd_end = cd_offset + cd_size
  let plan : @zip.ZipRemoteDirPlan = {
    total_size: cd_end + 22L,
    cd_offset,
    cd_size,
    cd_upper_bound: cd_end,
    entry_count: 2L,
    cd_range: @zip.ByteRange::new(cd_offset, cd_end - 1L).unwrap(),
    cd_in_tail: true,
  }
  t_ia_res(
    @zip.parse_remote_central_directory(cd_bytes[:], plan),
    "overlapping",
  )
}

///|
test "P2-07 and P2-09: ZIP64 EOCD non-sentinel disagreement, z64_rec_size gap, LFH hint bit parity, and LFH ZIP64 sentinel validation" {
  let total = 5000000000L
  let cd_offset = 4500000000L
  let cd_size = 64L
  let z64_off = total - 22L - 20L - 56L
  let bad_eocd = t_z64_tail(44L, b"", 2, 2, z64_off, cd_size, cd_offset)
  let bad_len = bad_eocd.length().to_int64()
  t_ia_res(
    @zip.parse_remote_eocd(total, total - bad_len, bad_eocd[:]),
    "disagree",
  )
  let gap_off = total - 22L - 20L - 60L
  let gap = t_z64_tail(
    44L, b"\x00\x00\x00\x00", 1, 1, gap_off, cd_size, cd_offset,
  )
  let gap_len = gap.length().to_int64()
  t_ia_res(
    @zip.parse_remote_eocd(total, total - gap_len, gap[:]),
    "record size",
  )
  let plain = b"deflate-hint-bit-parity-payload"
  let hint = t_def("hint.txt", plain, lf=0x0802, cf=0x0800)
  let (hp, he) = t_remote_entries(hint)
  let ext = fn(raw : Bytes, e : @zip.ZipEntryMeta, p : @zip.ZipRemoteDirPlan) {
    @zip.extract_from_lfh_window(e, 0L, raw[:], cd_offset=p.cd_offset).unwrap()
  }
  let (hout, _) = ext(hint, he[0], hp)
  assert_eq(hout, plain)
  let s = Some(0xffffffffU)
  let c5 = Some(5U)
  let z = fn(name, le) { t_zip(name, b"hello", lc=s, cc=c5, lu=s, cu=c5, le~) }
  let sne = z("z64.txt", b"")
  let (_, se) = t_remote_entries(sne)
  t_ia_res(@zip.parse_lfh_data_offset(se[0], sne[:]), "0x0001")
  let z64ok = t_extra_field(0x0001, t_u64_bytes(5L) + t_u64_bytes(5L))
  let sok = z("z64ok.txt", z64ok)
  let (sop, soe) = t_remote_entries(sok)
  let (sout, _) = ext(sok, soe[0], sop)
  assert_eq(sout, b"hello")
  let z64bad = t_extra_field(0x0001, t_u64_bytes(999L) + t_u64_bytes(5L))
  let sbad = z("z64bad.txt", z64bad)
  let (sbp, sbe) = t_remote_entries(sbad)
  t_ext(sbe[0], 0L, sbad[:], cd=Some(sbp.cd_offset))
  let b3 = t_zip("b3.txt", b"hello", lf=0x0808, cf=0x0808, lr=Some(0xdeadbeefU))
  let (_, be) = t_remote_entries(b3)
  t_ia_res(@zip.parse_lfh_data_offset(be[0], b3[:]), "CRC-32")
}

///|
test "A09-P1-04: Bit-3 ZIP64 LFH 0x0001 0L placeholder handling in parse_lfh_data_offset and extract_from_lfh_window" {
  let payload = b"hello"
  let s = Some(0xffffffffU)
  let z64_zero = t_extra_field(0x0001, t_u64_bytes(0L) + t_u64_bytes(0L))
  let c5 = Some(5U)
  let z = fn(name, lf, lr, le) {
    t_zip(name, payload, lf~, cf=lf, lc=s, cc=c5, lu=s, cu=c5, lr~, le~)
  }
  let ok_raw = z("b3z64.txt", 0x0808, Some(0U), z64_zero)
  let (op, oe) = t_remote_entries(ok_raw)
  let expected = 30L + 9L + 20L
  assert_eq(
    @zip.parse_lfh_data_offset(oe[0], ok_raw[:], cd_offset=op.cd_offset).unwrap(),
    expected,
  )
  let (extracted, off) = @zip.extract_from_lfh_window(
    oe[0],
    0L,
    ok_raw[:],
    cd_offset=op.cd_offset,
  ).unwrap()
  assert_eq(extracted, payload)
  assert_eq(off, expected)
  assert_eq(zparse(ok_raw).extract("b3z64.txt").unwrap(), payload)
  let nb3 = z("nb3z64.txt", 0x0800, None, z64_zero)
  let (np, ne) = t_remote_entries(nb3)
  let umsg = "ZIP64 uncompressed size mismatch"
  t_ia_res(
    @zip.parse_lfh_data_offset(ne[0], nb3[:], cd_offset=np.cd_offset),
    umsg,
  )
  t_ext(ne[0], 0L, nb3[:], cd=Some(np.cd_offset))
  let bad_u_extra = t_extra_field(0x0001, t_u64_bytes(999L) + t_u64_bytes(5L))
  let bad_u = z("b3badu.txt", 0x0808, Some(0U), bad_u_extra)
  let (bup, bue) = t_remote_entries(bad_u)
  t_ia_res(
    @zip.parse_lfh_data_offset(bue[0], bad_u[:], cd_offset=bup.cd_offset),
    umsg,
  )
  let bad_c_extra = t_extra_field(0x0001, t_u64_bytes(0L) + t_u64_bytes(999L))
  let bad_c = z("b3badc.txt", 0x0808, Some(0U), bad_c_extra)
  let (bcp, bce) = t_remote_entries(bad_c)
  t_ia_res(
    @zip.parse_lfh_data_offset(bce[0], bad_c[:], cd_offset=bcp.cd_offset),
    "ZIP64 compressed size mismatch",
  )
}
