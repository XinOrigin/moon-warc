///|
fn remote_test_u16_le(buf : @buffer.Buffer, v : Int32) -> Unit {
  buf.write_byte((v & 0xff).to_byte())
  buf.write_byte(((v >> 8) & 0xff).to_byte())
}

///|
fn remote_test_u32_le(buf : @buffer.Buffer, v : UInt32) -> Unit {
  buf.write_byte((v & 0xffU).to_byte())
  buf.write_byte(((v >> 8) & 0xffU).to_byte())
  buf.write_byte(((v >> 16) & 0xffU).to_byte())
  buf.write_byte(((v >> 24) & 0xffU).to_byte())
}

///|
fn remote_test_sha256_uri(data : BytesView) -> String {
  "sha256:" + @digest.hex_encode(@digest.sha256(data))
}

///|
fn remote_test_resource_json(
  name : String,
  path : String,
  data : BytesView,
) -> String {
  let hash = remote_test_sha256_uri(data)
  let sz = data.length().to_string()
  "{\"name\":\"\{name}\",\"path\":\"\{path}\",\"hash\":\"\{hash}\",\"bytes\":\{sz}" +
  "}"
}

///|
fn remote_test_datapackage_json(resources_json : Array[String]) -> String {
  let sb = StringBuilder()
  sb.write_string(
    "{\"profile\":\"data-package\",\"wacz_version\":\"1.1.1\",\"title\":\"Remote Test WACZ\",\"resources\":[",
  )
  for i in 0..<resources_json.length() {
    if i > 0 {
      sb.write_char(',')
    }
    sb.write_string(resources_json[i])
  }
  sb.write_string("]}")
  sb.to_string()
}

///|
fn remote_test_build_zip(
  entries : Array[(String, Bytes)],
  raw_deflate_names : Array[String],
) -> Bytes {
  let out = @buffer.Buffer()
  let cd_names : Array[Bytes] = []
  let cd_comp_modes : Array[Int32] = []
  let cd_crcs : Array[UInt32] = []
  let cd_comp_sizes : Array[UInt32] = []
  let cd_uncomp_sizes : Array[UInt32] = []
  let cd_lfh_offsets : Array[UInt32] = []
  let mut cursor = 0
  for entry in entries {
    let (name, plain_data) = entry
    let mut use_deflate = false
    for dn in raw_deflate_names {
      if dn == name {
        use_deflate = true
        break
      }
    }
    let comp_mode = if use_deflate { 8 } else { 0 }
    let comp_data = if use_deflate {
      @gzip.deflate_raw(plain_data, level=6)
    } else {
      plain_data
    }
    let name_bytes = @utf8.encode(name)
    let crc = @gzip.crc32(plain_data)
    let comp_sz = comp_data.length().reinterpret_as_uint()
    let uncomp_sz = plain_data.length().reinterpret_as_uint()
    let lfh_off = cursor.reinterpret_as_uint()

    remote_test_u32_le(out, 0x04034b50U)
    remote_test_u16_le(out, 20)
    remote_test_u16_le(out, 0x0800)
    remote_test_u16_le(out, comp_mode)
    remote_test_u16_le(out, 0)
    remote_test_u16_le(out, 0x0021)
    remote_test_u32_le(out, crc)
    remote_test_u32_le(out, comp_sz)
    remote_test_u32_le(out, uncomp_sz)
    remote_test_u16_le(out, name_bytes.length())
    remote_test_u16_le(out, 0)
    out.write_bytesview(name_bytes[:])
    out.write_bytesview(comp_data[:])

    cursor = cursor + 30 + name_bytes.length() + comp_data.length()
    cd_names.push(name_bytes)
    cd_comp_modes.push(comp_mode)
    cd_crcs.push(crc)
    cd_comp_sizes.push(comp_sz)
    cd_uncomp_sizes.push(uncomp_sz)
    cd_lfh_offsets.push(lfh_off)
  }

  let cd_offset = cursor.reinterpret_as_uint()
  let mut cd_size = 0
  for i in 0..<entries.length() {
    let nb = cd_names[i]
    remote_test_u32_le(out, 0x02014b50U)
    remote_test_u16_le(out, 0x0314)
    remote_test_u16_le(out, 20)
    remote_test_u16_le(out, 0x0800)
    remote_test_u16_le(out, cd_comp_modes[i])
    remote_test_u16_le(out, 0)
    remote_test_u16_le(out, 0x0021)
    remote_test_u32_le(out, cd_crcs[i])
    remote_test_u32_le(out, cd_comp_sizes[i])
    remote_test_u32_le(out, cd_uncomp_sizes[i])
    remote_test_u16_le(out, nb.length())
    remote_test_u16_le(out, 0)
    remote_test_u16_le(out, 0)
    remote_test_u16_le(out, 0)
    remote_test_u16_le(out, 0)
    remote_test_u32_le(out, 0x81a40000U)
    remote_test_u32_le(out, cd_lfh_offsets[i])
    out.write_bytesview(nb[:])
    cd_size = cd_size + 46 + nb.length()
  }

  remote_test_u32_le(out, 0x06054b50U)
  remote_test_u16_le(out, 0)
  remote_test_u16_le(out, 0)
  remote_test_u16_le(out, entries.length())
  remote_test_u16_le(out, entries.length())
  remote_test_u32_le(out, cd_size.reinterpret_as_uint())
  remote_test_u32_le(out, cd_offset)
  remote_test_u16_le(out, 0)
  out.to_bytes()
}

///|
fn remote_test_slice(raw : Bytes, range : @zip.ByteRange) -> BytesView {
  let start = range.start.to_int()
  let end_excl = (range.end_inclusive + 1L).to_int()
  raw[start:end_excl]
}

///|
fn remote_test_drive_to_index(
  session : @pipeline.WaczRemoteSession,
  wacz_bytes : Bytes,
) -> Result[@pipeline.WaczRemoteIndex, @pipeline.PipelineError] {
  let mut steps = 0
  while steps < 16 {
    steps = steps + 1
    match session.next_step() {
      @pipeline.NeedRanges(reqs) =>
        for req in reqs {
          let slice = remote_test_slice(wacz_bytes, req.range)
          match session.supply_range(req.tag, req.range.start, slice) {
            Ok(_) => ()
            Err(e) => return Err(e)
          }
        }
      @pipeline.IndexReady(idx) => return Ok(idx)
      @pipeline.Failed(err) => return Err(err)
    }
  }
  Err(@pipeline.WaczError("session did not reach IndexReady"))
}

///|
fn remote_test_has_tag(
  reqs : Array[@pipeline.RemoteRangeRequest],
  tag : String,
) -> Bool {
  for r in reqs {
    if r.tag == tag {
      return true
    }
  }
  false
}

///|
test "remote WACZ 206 replay over padded multi-record archive achieves >70% bandwidth savings" {
  let resp_v1 = @codec.build_response(
    record_id="<urn:uuid:remote-home-1>",
    date="2026-12-04T01:30:00Z",
    target_uri="https://archive.example.org/home",
    b"HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nX-Archive: moon-warc\r\n\r\n<!doctype html><html><head><title>MoonBit Time Machine</title></head><body>Hello Remote 206!</body></html>",
  )
  // Large dummy binary member (300 KiB stored in gzip) that must NEVER be fetched during replay
  let dummy_payload = Bytes::makei(307200, i => (i * 31 % 251).to_byte())
  let dummy_res = @codec.build_resource(
    record_id="<urn:uuid:remote-dummy-big>",
    date="2026-12-04T01:31:00Z",
    target_uri="https://archive.example.org/assets/huge.bin",
    content_type="application/octet-stream",
    dummy_payload,
  )
  let resp_v2 = @codec.build_response(
    record_id="<urn:uuid:remote-home-2>",
    date="2026-12-04T05:00:00Z",
    target_uri="https://archive.example.org/home",
    b"HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\n\r\n<!doctype html><html><head><title>MoonBit Time Machine v2</title></head><body>Snapshot Two!</body></html>",
  )

  let gz_buf = @buffer.Buffer(capacity=320000)
  let m1 = @codec.encode_record_gz(resp_v1, level=6)
  let m2 = @codec.encode_record_gz(dummy_res, level=0)
  let m3 = @codec.encode_record_gz(resp_v2, level=6)
  gz_buf.write_bytesview(m1[:])
  gz_buf.write_bytesview(m2[:])
  gz_buf.write_bytesview(m3[:])
  let gz_wire = gz_buf.to_bytes()
  let gz_recs = @codec.parse_all_gz(gz_wire).unwrap()

  let pkg = @pipeline.package_wacz(
    gz_recs,
    gz_wire,
    title="Remote 206 Demo",
    main_page_url="https://archive.example.org/home",
    main_page_date="2026-12-04T01:30:00Z",
  ).unwrap()

  let (index, replay, req_log) = @pipeline.simulate_remote_wacz_replay(
    pkg.bytes,
    "https://archive.example.org/home",
    "20261204012900",
  ).unwrap()

  assert_eq(index.wacz_version, "1.1.1")
  assert_eq(index.title, Some("Remote 206 Demo"))
  assert_eq(index.entry_count, 5)
  assert_eq(index.archive_paths, ["archive/data.warc.gz"])
  assert_eq(index.index_paths, ["indexes/index.cdx"])
  assert_eq(index.pages.length(), 2)
  assert_eq(index.pages[0].url, "https://archive.example.org/home")
  assert_eq(index.pages[0].title, Some("MoonBit Time Machine"))
  assert_eq(index.cdxj_entries.length(), 3)
  assert_eq(index.stats.round_trips, 2)

  assert_eq(replay.cdxj_entry.timestamp, "20261204013000")
  assert_eq(replay.archive_path, "archive/data.warc.gz")
  assert_eq(replay.http_status, Some(200))
  assert_eq(replay.mime, Some("text/html"))
  assert_true(replay.http_headers_text.contains("HTTP/1.1 200 OK"))
  assert_true(replay.http_headers_text.contains("X-Archive: moon-warc"))
  assert_true(replay.body_text.contains("Hello Remote 206!"))
  assert_eq(replay.stats.round_trips, 3)
  assert_true(replay.stats.fetched_bytes < replay.stats.total_archive_bytes)
  assert_true(replay.stats.bandwidth_saved_pct > 70.0)

  assert_true(remote_test_has_tag(req_log, "tail"))
  assert_true(remote_test_has_tag(req_log, "file:datapackage.json"))
  assert_true(remote_test_has_tag(req_log, "file:datapackage-digest.json"))
  assert_true(remote_test_has_tag(req_log, "file:pages/pages.jsonl"))
  assert_true(remote_test_has_tag(req_log, "file:indexes/index.cdx"))
  assert_true(remote_test_has_tag(req_log, "lfh:archive/data.warc.gz"))
  assert_true(remote_test_has_tag(req_log, "replay"))
  assert_false(remote_test_has_tag(req_log, "file:archive/data.warc.gz"))
}

///|
test "remote WACZ with small tail_bytes=64 forces AwaitCd round-trip and succeeds" {
  let resp = @codec.build_response(
    record_id="<urn:uuid:remote-cd-split>",
    date="2026-12-04T02:00:00Z",
    target_uri="https://archive.example.org/cd-split",
    b"HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\n\r\n<html><head><title>CD Split</title></head><body>Split CD OK</body></html>",
  )
  let gz_wire = @codec.encode_all_gz([resp])
  let gz_recs = @codec.parse_all_gz(gz_wire).unwrap()
  let pkg = @pipeline.package_wacz(gz_recs, gz_wire).unwrap()

  let (index, replay, req_log) = @pipeline.simulate_remote_wacz_replay(
    pkg.bytes,
    "https://archive.example.org/cd-split",
    "20261204020000",
    tail_bytes=64L,
  ).unwrap()

  assert_true(remote_test_has_tag(req_log, "tail"))
  assert_true(remote_test_has_tag(req_log, "cd"))
  assert_eq(index.stats.round_trips, 3)
  assert_eq(replay.stats.round_trips, 4)
  assert_eq(replay.http_status, Some(200))
  assert_true(replay.body_text.contains("Split CD OK"))
}

///|
test "remote WACZ rejects tampered datapackage-digest.json during AwaitManifests -> Ready" {
  let resp = @codec.build_response(
    record_id="<urn:uuid:remote-tamper-dd>",
    date="2026-12-04T02:30:00Z",
    target_uri="https://example.org/tamper-dd",
    b"HTTP/1.1 200 OK\r\nContent-Type: text/html\r\n\r\n<html><body>ok</body></html>",
  )
  let gz_wire = @codec.encode_all_gz([resp])
  let gz_recs = @codec.parse_all_gz(gz_wire).unwrap()
  let pkg = @pipeline.package_wacz(gz_recs, gz_wire).unwrap()

  let dp_bytes = @utf8.encode(pkg.datapackage_json)
  let bad_dd_bytes = @utf8.encode(
    "{\"path\":\"datapackage.json\",\"hash\":\"sha256:0000000000000000000000000000000000000000000000000000000000000000\"}",
  )
  let tampered_wacz = remote_test_build_zip(
    [
      ("archive/data.warc.gz", gz_wire),
      ("indexes/index.cdx", @utf8.encode(pkg.cdxj_text)),
      ("pages/pages.jsonl", @utf8.encode(pkg.pages_jsonl)),
      ("datapackage.json", dp_bytes),
      ("datapackage-digest.json", bad_dd_bytes),
    ],
    [],
  )

  let session = @pipeline.WaczRemoteSession::new(
    tampered_wacz.length().to_int64(),
  ).unwrap()
  match remote_test_drive_to_index(session, tampered_wacz) {
    Err(@pipeline.WaczError(msg)) =>
      assert_true(msg.contains("SHA-256 mismatch"))
    _ => fail("expected WaczError for tampered datapackage-digest.json")
  }
  assert_true(session.next_step() is @pipeline.Failed(@pipeline.WaczError(_)))
}

///|
test "remote WACZ with DEFLATE archive reaches IndexReady cleanly but rejects request_replay" {
  let resp = @codec.build_response(
    record_id="<urn:uuid:remote-deflate-1>",
    date="2026-12-04T03:00:00Z",
    target_uri="https://example.org/deflate",
    b"HTTP/1.1 200 OK\r\nContent-Type: text/html\r\n\r\n<html><head><title>Deflate Test</title></head><body>Deflated</body></html>",
  )
  let gz_wire = @codec.encode_all_gz([resp])
  let gz_recs = @codec.parse_all_gz(gz_wire).unwrap()
  let pkg = @pipeline.package_wacz(gz_recs, gz_wire).unwrap()

  let cdx_gz_bytes = @gzip.compress(@utf8.encode(pkg.cdxj_text), level=6)
  let pages_bytes = @utf8.encode(pkg.pages_jsonl)
  let dp_str = remote_test_datapackage_json([
    remote_test_resource_json("data.warc.gz", "archive/data.warc.gz", gz_wire),
    remote_test_resource_json(
      "index.cdx.gz", "indexes/index.cdx.gz", cdx_gz_bytes,
    ),
    remote_test_resource_json("pages.jsonl", "pages/pages.jsonl", pages_bytes),
  ])
  let dp_bytes = @utf8.encode(dp_str)
  let dp_hash = remote_test_sha256_uri(dp_bytes)
  let dd_bytes = @utf8.encode(
    "{\"path\":\"datapackage.json\",\"hash\":\"\{dp_hash}\"}",
  )

  let deflate_wacz = remote_test_build_zip(
    [
      ("archive/data.warc.gz", gz_wire),
      ("indexes/index.cdx.gz", cdx_gz_bytes),
      ("pages/pages.jsonl", pages_bytes),
      ("datapackage.json", dp_bytes),
      ("datapackage-digest.json", dd_bytes),
    ],
    [
      "archive/data.warc.gz", "indexes/index.cdx.gz", "pages/pages.jsonl", "datapackage.json",
      "datapackage-digest.json",
    ],
  )

  let session = @pipeline.WaczRemoteSession::new(
    deflate_wacz.length().to_int64(),
  ).unwrap()
  let idx = remote_test_drive_to_index(session, deflate_wacz).unwrap()
  assert_eq(idx.archive_paths, ["archive/data.warc.gz"])
  assert_eq(idx.index_paths, ["indexes/index.cdx.gz"])
  assert_eq(idx.cdxj_entries.length(), 1)
  assert_eq(idx.pages.length(), 1)
  assert_true(
    session.lookup_closest("https://example.org/deflate", "20261204030000")
    is Some(_),
  )

  match
    session.request_replay("https://example.org/deflate", "20261204030000") {
    Err(@pipeline.WaczError(msg)) => assert_true(msg.contains("STORE"))
    _ => fail("expected WaczError rejecting DEFLATE archive replay")
  }
}

///|
test "remote WACZ session lookup_prefix, lookup_closest, and unknown URL replay rejection" {
  let r1 = @codec.build_response(
    record_id="<urn:uuid:remote-q-1>",
    date="2026-12-04T01:00:00Z",
    target_uri="https://docs.example.org/a",
    b"HTTP/1.1 200 OK\r\nContent-Type: text/html\r\n\r\n<html><head><title>Doc Early</title></head><body>v1</body></html>",
  )
  let r2 = @codec.build_response(
    record_id="<urn:uuid:remote-q-2>",
    date="2026-12-04T04:00:00Z",
    target_uri="https://docs.example.org/a",
    b"HTTP/1.1 200 OK\r\nContent-Type: text/html\r\n\r\n<html><head><title>Doc Late</title></head><body>v2</body></html>",
  )
  let r3 = @codec.build_response(
    record_id="<urn:uuid:remote-q-3>",
    date="2026-12-04T02:00:00Z",
    target_uri="https://blog.example.org/post",
    b"HTTP/1.1 200 OK\r\nContent-Type: text/html\r\n\r\n<html><head><title>Blog</title></head><body>post</body></html>",
  )
  let gz_wire = @codec.encode_all_gz([r1, r2, r3])
  let gz_recs = @codec.parse_all_gz(gz_wire).unwrap()
  let pkg = @pipeline.package_wacz(gz_recs, gz_wire).unwrap()

  let session = @pipeline.WaczRemoteSession::new(pkg.bytes.length().to_int64()).unwrap()
  let idx = remote_test_drive_to_index(session, pkg.bytes).unwrap()
  assert_eq(idx.cdxj_entries.length(), 3)

  assert_eq(session.lookup_prefix("org,example,docs)").length(), 2)
  assert_eq(session.lookup_prefix("org,example,blog)").length(), 1)
  assert_eq(session.lookup_prefix("https://docs.example.org/").length(), 2)

  match session.lookup_closest("https://docs.example.org/a", "20261204033000") {
    Some(hit) => assert_eq(hit.timestamp, "20261204040000")
    None => fail("expected closest capture for docs.example.org/a")
  }
  match
    session.lookup_closest("https://docs.example.org/a", "2026-12-04T01:10:00Z") {
    Some(hit) => assert_eq(hit.timestamp, "20261204010000")
    None => fail("expected RFC 3339 timestamp closest lookup")
  }
  assert_eq(
    session.lookup_closest("https://unknown.invalid/nope", "20261204000000"),
    None,
  )
  assert_true(
    session.request_replay("https://unknown.invalid/nope", "20261204000000")
    is Err(@pipeline.WaczError(_)),
  )
}

///|
test "remote WACZ supply_replay_range rejects wrong-size and corrupted gzip slices" {
  let resp = @codec.build_response(
    record_id="<urn:uuid:remote-bad-replay>",
    date="2026-12-04T04:00:00Z",
    target_uri="https://example.org/corrupt",
    b"HTTP/1.1 200 OK\r\nContent-Type: text/html\r\n\r\n<html><body>good</body></html>",
  )
  let gz_wire = @codec.encode_all_gz([resp])
  let gz_recs = @codec.parse_all_gz(gz_wire).unwrap()
  let pkg = @pipeline.package_wacz(gz_recs, gz_wire).unwrap()

  let session = @pipeline.WaczRemoteSession::new(pkg.bytes.length().to_int64()).unwrap()
  ignore(remote_test_drive_to_index(session, pkg.bytes).unwrap())

  // 1. Wrong byte length
  let req1 = session
    .request_replay("https://example.org/corrupt", "20261204040000")
    .unwrap()
  assert_true(req1.range.length() > 5L)
  match session.supply_replay_range(b"short"[:]) {
    Err(@pipeline.WaczError(msg)) =>
      assert_true(msg.contains("byte length mismatch"))
    _ => fail("expected byte length mismatch error")
  }

  // 2. Exact length but corrupted gzip payload bytes
  let req2 = session
    .request_replay("https://example.org/corrupt", "20261204040000")
    .unwrap()
  let expected_len = req2.range.length().to_int()
  let corrupt_gz = Bytes::makei(expected_len, i => {
    if i == 0 {
      b'\x1f'
    } else if i == 1 {
      b'\x8b'
    } else if i == 2 {
      b'\x08'
    } else {
      b'\xff'
    }
  })
  assert_true(
    session.supply_replay_range(corrupt_gz[:]) is Err(@pipeline.WaczError(_)),
  )

  // 3. Exact length but missing RFC 1952 gzip magic on .warc.gz archive
  let req3 = session
    .request_replay("https://example.org/corrupt", "20261204040000")
    .unwrap()
  let non_gz = Bytes::make(req3.range.length().to_int(), b'X')
  match session.supply_replay_range(non_gz[:]) {
    Err(@pipeline.WaczError(msg)) =>
      assert_true(msg.contains("RFC 1952 gzip magic"))
    _ => fail("expected RFC 1952 gzip magic error")
  }
}

///|
test "remote WACZ replay transparently decompresses HTTP Content-Encoding: gzip responses" {
  let inner_html = b"<html><head><title>Inner Gzip</title></head><body>Decompressed HTTP Body OK!</body></html>"
  let gz_http_body = @gzip.compress(inner_html, level=6)
  let http_buf = @buffer.Buffer(capacity=128 + gz_http_body.length())
  http_buf.write_bytesview(
    b"HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Encoding: gzip\r\n\r\n"[:],
  )
  http_buf.write_bytesview(gz_http_body[:])
  let resp = @codec.build_response(
    record_id="<urn:uuid:remote-http-gzip>",
    date="2026-12-04T06:00:00Z",
    target_uri="https://example.org/gzipped-http",
    http_buf.to_bytes(),
  )
  let gz_wire = @codec.encode_all_gz([resp])
  let gz_recs = @codec.parse_all_gz(gz_wire).unwrap()
  let pkg = @pipeline.package_wacz(gz_recs, gz_wire).unwrap()

  let (_index, replay, _log) = @pipeline.simulate_remote_wacz_replay(
    pkg.bytes,
    "https://example.org/gzipped-http",
    "20261204060000",
  ).unwrap()

  assert_eq(replay.http_status, Some(200))
  assert_eq(replay.mime, Some("text/html"))
  assert_eq(replay.body_bytes, inner_html)
  assert_true(replay.body_text.contains("Decompressed HTTP Body OK!"))
  assert_true(replay.stats.request_count > 0)
}
