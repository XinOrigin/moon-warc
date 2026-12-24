///|
test "bench: parse_archive plain WARC/1.1" (b : @bench.T) {
  let wire = @moon_warc.sample_archive_bytes()
  b.bench(fn() { b.keep(@moon_warc.parse_archive(wire)) })
}

///|
test "bench: encode_archive_gz + parse_archive_gz (Dynamic Huffman)" (
  b : @bench.T,
) {
  let recs = @moon_warc.parse_archive(@moon_warc.sample_archive_bytes()).unwrap()
  b.bench(fn() {
    b.keep(@moon_warc.parse_archive_gz(@moon_warc.encode_archive_gz(recs)))
  })
}

///|
test "bench: scan_archive_gz streaming" (b : @bench.T) {
  let recs = @moon_warc.parse_archive(@moon_warc.sample_archive_bytes()).unwrap()
  let gz = @moon_warc.encode_archive_gz(recs)
  b.bench(fn() { b.keep(@moon_warc.scan_archive_gz(gz, fn(_r) { () })) })
}

///|
test "bench: sha256 FIPS 180-4 digest" (b : @bench.T) {
  b.bench(fn() { b.keep(@digest.sha256(@moon_warc.sample_archive_bytes())) })
}

///|
test "bench: build_cdxj_index + lookup_closest" (b : @bench.T) {
  let recs = @moon_warc.parse_archive(@moon_warc.sample_archive_bytes()).unwrap()
  let u = "https://example.org/index.html"
  b.bench(fn() {
    let idx = @moon_warc.build_cdxj_index(recs, filename="bench.warc")
    b.keep(idx.lookup_closest(u, "20261125121000"))
  })
}

///|
test "bench: WarcGzReader incremental 64B chunked streaming" (b : @bench.T) {
  let recs = @moon_warc.parse_archive(@moon_warc.sample_archive_bytes()).unwrap()
  let gz = @moon_warc.encode_archive_gz(recs)
  b.bench(fn() {
    let r = @moon_warc.new_gz_reader()
    let mut count = 0
    let mut pos = 0
    while pos < gz.length() {
      let end = if pos + 64 > gz.length() { gz.length() } else { pos + 64 }
      r.feed(gz[pos:end])
      while r.next_record() is Ok(Some(_)) {
        count = count + 1
      }
      pos = end
    }
    ignore(r.finish())
    b.keep(count)
  })
}

///|
test "bench: package_wacz + verify_wacz (PKWARE STORE + Range)" (b : @bench.T) {
  let recs = @moon_warc.parse_archive(@moon_warc.sample_archive_bytes()).unwrap()
  let gz = @moon_warc.encode_archive_gz(recs)
  let gz_recs = @moon_warc.parse_archive_gz(gz).unwrap()
  let wf = "bench.warc.gz"
  b.bench(fn() {
    let pkg = @moon_warc.package_wacz(gz_recs, gz, warc_filename=wf).unwrap()
    b.keep(@moon_warc.verify_wacz(pkg.bytes))
  })
}

///|
test "bench: build_corpus + SimHash/MinHash dedup (FineWeb-inspired pipeline)" (
  b : @bench.T,
) {
  let recs = @moon_warc.parse_archive(@moon_warc.sample_corpus_warc_bytes()).unwrap()
  b.bench(fn() { b.keep(@moon_warc.build_corpus(recs)) })
}

///|
test "bench: simulate_remote_wacz_replay (HTTP 206 Range Time Machine)" (
  b : @bench.T,
) {
  let recs = @moon_warc.parse_archive(@moon_warc.sample_archive_bytes()).unwrap()
  let pad_rec = @codec.build_resource(
    record_id="<urn:uuid:00000000-0000-4000-8000-000000000099>",
    date="2026-11-25T12:00:06Z",
    target_uri="https://cdn.example.org/assets/bench-32k.bin",
    content_type="application/octet-stream",
    Bytes::makei(32768, fn(i) { (i % 251).to_byte() }),
  )
  recs.push(pad_rec)
  let gz = @moon_warc.encode_archive_gz(recs)
  let pkg = @moon_warc.package_wacz(
    @moon_warc.parse_archive_gz(gz).unwrap(),
    gz,
    warc_filename="bench-remote.warc.gz",
    title="Bench Remote WACZ",
    main_page_url="https://example.org/index.html",
    main_page_date="2026-11-25T12:00:01Z",
  ).unwrap()
  let pb = pkg.bytes
  let u = "https://example.org/index.html"
  let ts = "20261125120001"
  b.bench(fn() {
    b.keep(@moon_warc.simulate_remote_wacz_replay(pb, u, ts, tail_bytes=2048L))
  })
}

///|
test "bench: export_cdx11 + export_jsonl (single-pass)" (b : @bench.T) {
  let recs = @moon_warc.parse_archive(@moon_warc.sample_archive_bytes()).unwrap()
  b.bench(fn() {
    b.keep(@moon_warc.export_cdx11(recs, filename="bench.warc"))
    b.keep(@moon_warc.export_jsonl(recs))
  })
}
