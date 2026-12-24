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
  lfh_extras~ : Map[String, Bytes] = Map([]),
  cd_extras~ : Map[String, Bytes] = Map([]),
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
    let lfh_extra = match lfh_extras.get(name) {
      Some(ex) => ex
      None => b""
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
    remote_test_u16_le(out, lfh_extra.length())
    out.write_bytesview(name_bytes[:])
    out.write_bytesview(lfh_extra[:])
    out.write_bytesview(comp_data[:])

    cursor = cursor +
      30 +
      name_bytes.length() +
      lfh_extra.length() +
      comp_data.length()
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
    let cd_extra = match cd_extras.get(entries[i].0) {
      Some(ex) => ex
      None => b""
    }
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
    remote_test_u16_le(out, cd_extra.length())
    remote_test_u16_le(out, 0)
    remote_test_u16_le(out, 0)
    remote_test_u16_le(out, 0)
    remote_test_u32_le(out, 0x81a40000U)
    remote_test_u32_le(out, cd_lfh_offsets[i])
    out.write_bytesview(nb[:])
    out.write_bytesview(cd_extra[:])
    cd_size = cd_size + 46 + nb.length() + cd_extra.length()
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

///|
fn remote_test_pad_gzip_to_len(gz : Bytes, target_len : Int32) -> Bytes {
  if gz.length() == target_len {
    return gz
  }
  let extra_len = target_len - gz.length() - 2
  let out = @buffer.Buffer(capacity=target_len)
  out.write_bytesview(gz[0:3])
  out.write_byte(b'\x04') // RFC 1952 FEXTRA flag
  out.write_bytesview(gz[4:10])
  remote_test_u16_le(out, extra_len)
  for _ in 0..<extra_len {
    out.write_byte(b'\x00')
  }
  out.write_bytesview(gz[10:gz.length()])
  out.to_bytes()
}

///|
fn remote_test_repeat_ascii(ch : String, count : Int32) -> String {
  let sb = StringBuilder()
  for _ in 0..<count {
    sb.write_string(ch)
  }
  sb.to_string()
}

///|
test "P0-01: supply_replay_range rejects forged HTML, wrong URL, wrong timestamp, wrong WARC-Type, bad CDXJ digest, and multi-record slices" {
  let pad_a = remote_test_repeat_ascii("A", 1200)
  let pad_b = remote_test_repeat_ascii("B", 1200)
  let orig_html = "HTTP/1.1 200 OK\r\nContent-Type: text/html\r\n\r\n<html><head><title>Trusted</title></head><body>TRUSTED-" +
    pad_a +
    "</body></html>"
  let forged_html = "HTTP/1.1 200 OK\r\nContent-Type: text/html\r\n\r\n<html><head><title>Forged!</title></head><body>FORGED!-" +
    pad_b +
    "</body></html>"
  assert_eq(orig_html.length(), forged_html.length())

  let orig_resp = @codec.build_response(
    record_id="<urn:uuid:p0-01-orig>",
    date="2026-12-04T07:00:00Z",
    target_uri="https://secure.example.org/page",
    @utf8.encode(orig_html),
  )
  // Compress original at level=0 (STORED) so its member byte length easily accommodates padded level=6 forged slices
  let orig_gz = @codec.encode_record_gz(orig_resp, level=0)
  let orig_recs = @codec.parse_all_gz(orig_gz).unwrap()
  let pkg = @pipeline.package_wacz(orig_recs, orig_gz).unwrap()

  let session = @pipeline.WaczRemoteSession::new(pkg.bytes.length().to_int64()).unwrap()
  ignore(remote_test_drive_to_index(session, pkg.bytes).unwrap())

  // 1. Forged HTML with equal byte length and valid self-consistent WARC digests -> caught by CDXJ digest binding
  let req1 = session
    .request_replay("https://secure.example.org/page", "20261204070000")
    .unwrap()
  let target_len = req1.range.length().to_int()
  let forged_resp = @codec.build_response(
    record_id="<urn:uuid:p0-01-forged>",
    date="2026-12-04T07:00:00Z",
    target_uri="https://secure.example.org/page",
    @utf8.encode(forged_html),
  )
  let forged_slice = remote_test_pad_gzip_to_len(
    @codec.encode_record_gz(forged_resp, level=6),
    target_len,
  )
  assert_eq(forged_slice.length(), target_len)
  match session.supply_replay_range(forged_slice[:]) {
    Err(@pipeline.WaczError(msg)) =>
      assert_true(msg.contains("cryptographic digest mismatch"))
    _ => fail("expected cryptographic digest mismatch for forged HTML replay")
  }

  // 2. Wrong WARC-Target-URI -> rejected
  ignore(
    session
    .request_replay("https://secure.example.org/page", "20261204070000")
    .unwrap(),
  )
  let wrong_url_resp = @codec.build_response(
    record_id="<urn:uuid:p0-01-url>",
    date="2026-12-04T07:00:00Z",
    target_uri="https://evil.example.org/phish",
    @utf8.encode(orig_html),
  )
  let wrong_url_slice = remote_test_pad_gzip_to_len(
    @codec.encode_record_gz(wrong_url_resp, level=6),
    target_len,
  )
  match session.supply_replay_range(wrong_url_slice[:]) {
    Err(@pipeline.WaczError(msg)) =>
      assert_true(msg.contains("WARC-Target-URI mismatch"))
    _ => fail("expected WARC-Target-URI mismatch")
  }

  // 3. Wrong WARC-Date timestamp -> rejected
  ignore(
    session
    .request_replay("https://secure.example.org/page", "20261204070000")
    .unwrap(),
  )
  let wrong_ts_resp = @codec.build_response(
    record_id="<urn:uuid:p0-01-ts>",
    date="2026-12-04T09:59:59Z",
    target_uri="https://secure.example.org/page",
    @utf8.encode(orig_html),
  )
  let wrong_ts_slice = remote_test_pad_gzip_to_len(
    @codec.encode_record_gz(wrong_ts_resp, level=6),
    target_len,
  )
  match session.supply_replay_range(wrong_ts_slice[:]) {
    Err(@pipeline.WaczError(msg)) =>
      assert_true(msg.contains("WARC-Date timestamp mismatch"))
    _ => fail("expected WARC-Date timestamp mismatch")
  }

  // 4. Wrong WARC-Type (resource instead of response) -> rejected
  ignore(
    session
    .request_replay("https://secure.example.org/page", "20261204070000")
    .unwrap(),
  )
  let wrong_type_rec = @codec.build_resource(
    record_id="<urn:uuid:p0-01-type>",
    date="2026-12-04T07:00:00Z",
    target_uri="https://secure.example.org/page",
    content_type="text/html",
    b"<html><body>resource</body></html>",
  )
  let wrong_type_slice = remote_test_pad_gzip_to_len(
    @codec.encode_record_gz(wrong_type_rec, level=6),
    target_len,
  )
  match session.supply_replay_range(wrong_type_slice[:]) {
    Err(@pipeline.WaczError(msg)) =>
      assert_true(msg.contains("WARC-Type mismatch"))
    _ => fail("expected WARC-Type mismatch")
  }

  // 5. Two concatenated WARC records inside a single gzip member -> rejected
  ignore(
    session
    .request_replay("https://secure.example.org/page", "20261204070000")
    .unwrap(),
  )
  let extra_rec = @codec.build_response(
    record_id="<urn:uuid:p0-01-smuggled>",
    date="2026-12-04T07:00:00Z",
    target_uri="https://secure.example.org/smuggled",
    b"HTTP/1.1 200 OK\r\nContent-Type: text/html\r\n\r\n<html><body>smuggled</body></html>",
  )
  let two_recs_wire = @codec.encode_all([orig_resp, extra_rec])
  let two_recs_slice = remote_test_pad_gzip_to_len(
    @gzip.compress(two_recs_wire[:], level=6),
    target_len,
  )
  match session.supply_replay_range(two_recs_slice[:]) {
    Err(@pipeline.WaczError(msg)) => assert_true(msg.contains("exactly 1 WARC"))
    _ => fail("expected rejection of 2 concatenated WARC records")
  }

  // 6. Bad CDXJ digest in a validly hashed WACZ -> rejected on replay
  let bad_cdxj_line = "org,example,secure)/page 20261204070000 {\"url\":\"https://secure.example.org/page\",\"mime\":\"text/html\",\"status\":\"200\",\"digest\":\"sha256:0000000000000000000000000000000000000000000000000000000000000000\",\"length\":\"" +
    orig_gz.length().to_string() +
    "\",\"offset\":\"0\",\"filename\":\"data.warc.gz\",\"warc-type\":\"response\"}\n"
  let bad_cdxj_bytes = @utf8.encode(bad_cdxj_line)
  let pages_bytes = @utf8.encode(pkg.pages_jsonl)
  let dp_str = remote_test_datapackage_json([
    remote_test_resource_json("data.warc.gz", "archive/data.warc.gz", orig_gz),
    remote_test_resource_json("index.cdx", "indexes/index.cdx", bad_cdxj_bytes),
    remote_test_resource_json("pages.jsonl", "pages/pages.jsonl", pages_bytes),
  ])
  let dp_bytes = @utf8.encode(dp_str)
  let dd_bytes = @utf8.encode(
    "{\"path\":\"datapackage.json\",\"hash\":\"\{remote_test_sha256_uri(dp_bytes)}\"}",
  )
  let bad_dig_wacz = remote_test_build_zip(
    [
      ("archive/data.warc.gz", orig_gz),
      ("indexes/index.cdx", bad_cdxj_bytes),
      ("pages/pages.jsonl", pages_bytes),
      ("datapackage.json", dp_bytes),
      ("datapackage-digest.json", dd_bytes),
    ],
    [],
  )
  match
    @pipeline.simulate_remote_wacz_replay(
      bad_dig_wacz[:],
      "https://secure.example.org/page",
      "20261204070000",
    ) {
    Err(@pipeline.WaczError(msg)) =>
      assert_true(msg.contains("cryptographic digest mismatch"))
    _ => fail("expected cryptographic digest mismatch for bad CDXJ digest")
  }
}

///|
test "P0-02: 2-member gzip bomb rejected and RemoteSessionLimits reject oversized CD/manifest/replay before NeedRanges" {
  let pad = remote_test_repeat_ascii("Z", 1200)
  let resp = @codec.build_response(
    record_id="<urn:uuid:p0-02-limits>",
    date="2026-12-04T08:00:00Z",
    target_uri="https://limits.example.org/doc",
    @utf8.encode(
      "HTTP/1.1 200 OK\r\nContent-Type: text/html\r\n\r\n<html><head><title>Limits</title></head><body>" +
      pad +
      "</body></html>",
    ),
  )
  let gz_wire = @codec.encode_record_gz(resp, level=0)
  let gz_recs = @codec.parse_all_gz(gz_wire).unwrap()
  let pkg = @pipeline.package_wacz(gz_recs, gz_wire).unwrap()
  let total_size = pkg.bytes.length().to_int64()

  // 1. 2-member gzip bomb slice rejected by supply_replay_range
  let sess_ok = @pipeline.WaczRemoteSession::new(total_size).unwrap()
  ignore(remote_test_drive_to_index(sess_ok, pkg.bytes).unwrap())
  let req = sess_ok
    .request_replay("https://limits.example.org/doc", "20261204080000")
    .unwrap()
  let req_len = req.range.length().to_int()
  let m1 = @codec.encode_record_gz(resp, level=6)
  let m2 = @gzip.compress(b"second-gzip-member-bomb", level=6)
  let padded_m1 = remote_test_pad_gzip_to_len(m1, req_len - m2.length())
  let bomb_buf = @buffer.Buffer(capacity=req_len)
  bomb_buf.write_bytesview(padded_m1[:])
  bomb_buf.write_bytesview(m2[:])
  let two_member_slice = bomb_buf.to_bytes()
  assert_eq(two_member_slice.length(), req_len)
  match sess_ok.supply_replay_range(two_member_slice[:]) {
    Err(@pipeline.WaczError(msg)) =>
      assert_true(msg.contains("multiple gzip members"))
    _ => fail("expected rejection of 2-member gzip bomb replay slice")
  }

  // 2. max_cd_bytes rejects oversized CD BEFORE emitting NeedRanges for CD
  let cd_limits : @pipeline.RemoteSessionLimits = {
    ..@pipeline.RemoteSessionLimits::default(),
    max_cd_bytes: 16L,
  }
  let sess_cd = @pipeline.WaczRemoteSession::new(
    total_size,
    tail_bytes=64L,
    limits=cd_limits,
  ).unwrap()
  match sess_cd.next_step() {
    @pipeline.NeedRanges(reqs) => {
      assert_eq(reqs.length(), 1)
      assert_eq(reqs[0].tag, "tail")
      let slice = remote_test_slice(pkg.bytes, reqs[0].range)
      match sess_cd.supply_range("tail", reqs[0].range.start, slice) {
        Err(@pipeline.WaczError(msg)) =>
          assert_true(msg.contains("max_cd_bytes"))
        _ => fail("expected max_cd_bytes error on tail supply")
      }
      assert_true(
        sess_cd.next_step() is @pipeline.Failed(@pipeline.WaczError(_)),
      )
    }
    _ => fail("expected initial tail NeedRanges")
  }

  // 3. max_manifest_bytes rejects oversized manifest BEFORE emitting NeedRanges for manifests
  let manifest_limits : @pipeline.RemoteSessionLimits = {
    ..@pipeline.RemoteSessionLimits::default(),
    max_manifest_bytes: 32L,
  }
  let sess_mf = @pipeline.WaczRemoteSession::new(
    total_size,
    limits=manifest_limits,
  ).unwrap()
  match sess_mf.next_step() {
    @pipeline.NeedRanges(reqs) => {
      assert_eq(reqs.length(), 1)
      assert_eq(reqs[0].tag, "tail")
      let slice = remote_test_slice(pkg.bytes, reqs[0].range)
      match sess_mf.supply_range("tail", reqs[0].range.start, slice) {
        Err(@pipeline.WaczError(msg)) =>
          assert_true(msg.contains("max_manifest_bytes"))
        _ => fail("expected max_manifest_bytes error before manifest fetches")
      }
      assert_true(
        sess_mf.next_step() is @pipeline.Failed(@pipeline.WaczError(_)),
      )
    }
    _ => fail("expected initial tail NeedRanges")
  }

  // 4. max_replay_compressed_bytes rejects oversized member BEFORE returning replay RemoteRangeRequest
  let replay_limits : @pipeline.RemoteSessionLimits = {
    ..@pipeline.RemoteSessionLimits::default(),
    max_replay_compressed_bytes: 64L,
  }
  let sess_rp = @pipeline.WaczRemoteSession::new(
    total_size,
    limits=replay_limits,
  ).unwrap()
  ignore(remote_test_drive_to_index(sess_rp, pkg.bytes).unwrap())
  match
    sess_rp.request_replay("https://limits.example.org/doc", "20261204080000") {
    Err(@pipeline.WaczError(msg)) =>
      assert_true(msg.contains("max_replay_compressed_bytes"))
    _ => fail("expected max_replay_compressed_bytes rejection")
  }
}

///|
test "P1-16 and P3-06: single-flight replay, cancel_pending_replay, unindexed entry rejection, and stats ordering" {
  let resp = @codec.build_response(
    record_id="<urn:uuid:p1-16-flight>",
    date="2026-12-04T09:00:00Z",
    target_uri="https://flight.example.org/item",
    b"HTTP/1.1 200 OK\r\nContent-Type: text/html\r\n\r\n<html><head><title>Flight</title></head><body>ok</body></html>",
  )
  let gz_wire = @codec.encode_all_gz([resp])
  let gz_recs = @codec.parse_all_gz(gz_wire).unwrap()
  let pkg = @pipeline.package_wacz(gz_recs, gz_wire).unwrap()

  let session = @pipeline.WaczRemoteSession::new(pkg.bytes.length().to_int64()).unwrap()
  let idx = remote_test_drive_to_index(session, pkg.bytes).unwrap()
  let valid_entry = idx.cdxj_entries[0]

  // 1. P1-16: second request_replay while first is in-flight fails
  ignore(
    session
    .request_replay("https://flight.example.org/item", "20261204090000")
    .unwrap(),
  )
  match
    session.request_replay("https://flight.example.org/item", "20261204090000") {
    Err(@pipeline.WaczError(msg)) =>
      assert_true(msg.contains("already in flight"))
    _ => fail("expected in-flight error on duplicate request_replay")
  }

  // 2. P1-16: cancel_pending_replay allows the next request_replay
  session.cancel_pending_replay()
  let req2 = session
    .request_replay("https://flight.example.org/item", "20261204090000")
    .unwrap()
  assert_eq(req2.tag, "replay")

  // 3. P3-06: wrong-size supply_replay_range returns Err WITHOUT inflating stats
  let stats_before = session.stats()
  match session.supply_replay_range(b"tiny"[:]) {
    Err(@pipeline.WaczError(msg)) =>
      assert_true(msg.contains("byte length mismatch"))
    _ => fail("expected byte length mismatch error")
  }
  let stats_after = session.stats()
  assert_eq(stats_after.fetched_bytes, stats_before.fetched_bytes)
  assert_eq(stats_after.request_count, stats_before.request_count)
  assert_eq(stats_after.round_trips, stats_before.round_trips)

  // 4. P1-16: forged unindexed CdxjEntry rejected by request_replay_entry
  let forged_entry : @cdxj.CdxjEntry = {
    ..valid_entry,
    offset: valid_entry.offset + 1L,
  }
  match session.request_replay_entry(forged_entry) {
    Err(@pipeline.WaczError(msg)) =>
      assert_true(msg.contains("does not exist in verified remote WACZ index"))
    _ => fail("expected rejection of forged unindexed CdxjEntry")
  }
}

///|
test "P2-10: py-wacz indexes/index.idx interop and automatic retry for 512-byte LFH extra field" {
  let resp = @codec.build_response(
    record_id="<urn:uuid:p2-10-pywacz>",
    date="2026-12-04T10:00:00Z",
    target_uri="https://pywacz.example.org/article",
    b"HTTP/1.1 200 OK\r\nContent-Type: text/html\r\n\r\n<html><head><title>py-wacz Interop</title></head><body>Hello py-wacz!</body></html>",
  )
  let gz_wire = @codec.encode_all_gz([resp])
  let gz_recs = @codec.parse_all_gz(gz_wire).unwrap()
  let pkg = @pipeline.package_wacz(gz_recs, gz_wire).unwrap()

  let cdx_gz_bytes = @gzip.compress(@utf8.encode(pkg.cdxj_text), level=6)
  let idx_bytes = b"!meta 0 {\"format\":\"cdxj-indexing-1.0\"}\n"
  let pages_bytes = @utf8.encode(pkg.pages_jsonl)
  let extra_pages_bytes = b"{\"format\":\"json-pages-1.0\",\"id\":\"extraPages\"}\n"
  let dp_str = remote_test_datapackage_json([
    remote_test_resource_json("data.warc.gz", "archive/data.warc.gz", gz_wire),
    remote_test_resource_json(
      "index.cdx.gz", "indexes/index.cdx.gz", cdx_gz_bytes,
    ),
    remote_test_resource_json("index.idx", "indexes/index.idx", idx_bytes),
    remote_test_resource_json("pages.jsonl", "pages/pages.jsonl", pages_bytes),
    remote_test_resource_json(
      "extraPages.jsonl", "pages/extraPages.jsonl", extra_pages_bytes,
    ),
  ])
  let dp_bytes = @utf8.encode(dp_str)
  let dd_bytes = @utf8.encode(
    "{\"path\":\"datapackage.json\",\"hash\":\"\{remote_test_sha256_uri(dp_bytes)}\"}",
  )

  // 1. py-wacz archive with indexes/index.idx and pages/extraPages.jsonl succeeds
  let pywacz_bytes = remote_test_build_zip(
    [
      ("archive/data.warc.gz", gz_wire),
      ("indexes/index.cdx.gz", cdx_gz_bytes),
      ("indexes/index.idx", idx_bytes),
      ("pages/pages.jsonl", pages_bytes),
      ("pages/extraPages.jsonl", extra_pages_bytes),
      ("datapackage.json", dp_bytes),
      ("datapackage-digest.json", dd_bytes),
    ],
    [],
  )
  let (py_idx, py_replay, py_log) = @pipeline.simulate_remote_wacz_replay(
    pywacz_bytes[:],
    "https://pywacz.example.org/article",
    "20261204100000",
  ).unwrap()
  assert_eq(py_idx.index_paths, ["indexes/index.cdx.gz", "indexes/index.idx"])
  assert_true(remote_test_has_tag(py_log, "file:indexes/index.idx"))
  assert_true(remote_test_has_tag(py_log, "file:pages/extraPages.jsonl"))
  assert_true(py_replay.body_text.contains("Hello py-wacz!"))

  // 2. Archive with a 512-byte LFH extra field on datapackage.json (>256 default slack) automatically retries and succeeds
  let extras : Map[String, Bytes] = Map([])
  extras["datapackage.json"] = Bytes::make(512, b'\x00')
  let big_extra_wacz = remote_test_build_zip(
    [
      ("archive/data.warc.gz", gz_wire),
      ("indexes/index.cdx.gz", cdx_gz_bytes),
      ("indexes/index.idx", idx_bytes),
      ("pages/pages.jsonl", pages_bytes),
      ("pages/extraPages.jsonl", extra_pages_bytes),
      ("datapackage.json", dp_bytes),
      ("datapackage-digest.json", dd_bytes),
    ],
    [],
    lfh_extras=extras,
  )
  let (_retry_idx, retry_replay, retry_log) = @pipeline.simulate_remote_wacz_replay(
    big_extra_wacz[:],
    "https://pywacz.example.org/article",
    "20261204100000",
  ).unwrap()
  let mut dp_fetches = 0
  for req in retry_log {
    if req.tag == "file:datapackage.json" {
      dp_fetches = dp_fetches + 1
    }
  }
  assert_eq(dp_fetches, 2)
  assert_true(retry_replay.body_text.contains("Hello py-wacz!"))
}

///|
test "v0.8.3: WaczRemoteSession replays py-wacz cdxj-indexer resource without warc-type, bare Base32 digest, and truncated/sha512 records" {
  // 1. Resource record indexed by cdxj-indexer (no "warc-type", no "status", bare 32-char Base32 SHA-1 digest)
  let res_body = b"{\"ok\":true,\"source\":\"py-wacz\"}"
  let sha1_prefixed = @digest.format_warc_digest_sha1(res_body)
  let bare_b32 = sha1_prefixed[5:sha1_prefixed.length()].to_owned()
  let res_rec = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "resource"),
      ("WARC-Record-ID", "<urn:uuid:rem-res-1>"),
      ("WARC-Date", "2026-12-04T11:00:00Z"),
      ("WARC-Target-URI", "https://cdn.example.org/data.json"),
      ("Content-Type", "application/json"),
      ("WARC-Block-Digest", sha1_prefixed),
      ("WARC-Payload-Digest", sha1_prefixed),
      ("Content-Length", res_body.length().to_string()),
    ],
    res_body,
  )
  let gz_wire = @codec.encode_record_gz(res_rec, auto_digest=false)
  let cdx_line = "org,example,cdn)/data.json 20261204110000 {\"url\":\"https://cdn.example.org/data.json\",\"mime\":\"application/json\",\"digest\":\"\{bare_b32}\",\"length\":\"\{gz_wire.length().to_string()}\",\"offset\":\"0\",\"filename\":\"data.warc.gz\"}\n"
  let cdx_bytes = @utf8.encode(cdx_line)
  let pages_bytes = @utf8.encode(
    "{\"format\":\"json-pages-1.0\",\"id\":\"pages\",\"title\":\"All Pages\"}\n",
  )
  let dp_str = remote_test_datapackage_json([
    remote_test_resource_json("data.warc.gz", "archive/data.warc.gz", gz_wire),
    remote_test_resource_json("index.cdx", "indexes/index.cdx", cdx_bytes),
    remote_test_resource_json("pages.jsonl", "pages/pages.jsonl", pages_bytes),
  ])
  let dp_bytes = @utf8.encode(dp_str)
  let dd_bytes = @utf8.encode(
    "{\"path\":\"datapackage.json\",\"hash\":\"sha256:" +
    @digest.hex_encode(@digest.sha256(dp_bytes[:])) +
    "\"}",
  )
  let wacz_bytes = remote_test_build_zip(
    [
      ("archive/data.warc.gz", gz_wire),
      ("indexes/index.cdx", cdx_bytes),
      ("pages/pages.jsonl", pages_bytes),
      ("datapackage.json", dp_bytes),
      ("datapackage-digest.json", dd_bytes),
    ],
    [],
  )
  let (_idx, replay, _log) = @pipeline.simulate_remote_wacz_replay(
    wacz_bytes[:],
    "https://cdn.example.org/data.json",
    "20261204110000",
  ).unwrap()
  assert_eq(replay.body_text, "{\"ok\":true,\"source\":\"py-wacz\"}")

  // 2. A09-P0-01: Truncated HTTP response with copied Base64 sha512 digest that does NOT
  // cryptographically hash the fetched bytes MUST fail closed (no untrusted header-match bypass).
  let trunc_http = b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nTransfer-Encoding: chunked\r\n\r\n20\r\npartial"
  let s512_empty_dig = "sha512:z4PhNX7vuL3xVChQ1m2AB9Yg5AULVxXcg/SpIdNs6c5H0NE8XYXysP+DGNKHfuwvY7kxvUdBeoGlODJ6+SfaPg=="
  let trunc_rec = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "response"),
      ("WARC-Record-ID", "<urn:uuid:rem-trunc-1>"),
      ("WARC-Date", "2026-12-04T11:05:00Z"),
      ("WARC-Target-URI", "https://example.org/cut.txt"),
      ("Content-Type", "application/http; msgtype=response"),
      ("WARC-Truncated", "length"),
      ("WARC-Block-Digest", @digest.format_warc_digest_sha256(trunc_http)),
      ("WARC-Payload-Digest", s512_empty_dig),
      ("Content-Length", trunc_http.length().to_string()),
    ],
    trunc_http,
  )
  let t_gz = @codec.encode_record_gz(trunc_rec, auto_digest=false)
  let t_cdx = @utf8.encode(
    "org,example)/cut.txt 20261204110500 {\"url\":\"https://example.org/cut.txt\",\"mime\":\"text/plain\",\"status\":\"200\",\"digest\":\"\{s512_empty_dig}\",\"length\":\"\{t_gz.length().to_string()}\",\"offset\":\"0\",\"filename\":\"cut.warc.gz\",\"warc-type\":\"response\"}\n",
  )
  let t_dp = @utf8.encode(
    remote_test_datapackage_json([
      remote_test_resource_json("cut.warc.gz", "archive/cut.warc.gz", t_gz),
      remote_test_resource_json("index.cdx", "indexes/index.cdx", t_cdx),
      remote_test_resource_json("pages.jsonl", "pages/pages.jsonl", pages_bytes),
    ]),
  )
  let t_dd = @utf8.encode(
    "{\"path\":\"datapackage.json\",\"hash\":\"sha256:" +
    @digest.hex_encode(@digest.sha256(t_dp[:])) +
    "\"}",
  )
  let t_wacz = remote_test_build_zip(
    [
      ("archive/cut.warc.gz", t_gz),
      ("indexes/index.cdx", t_cdx),
      ("pages/pages.jsonl", pages_bytes),
      ("datapackage.json", t_dp),
      ("datapackage-digest.json", t_dd),
    ],
    [],
  )
  match
    @pipeline.simulate_remote_wacz_replay(
      t_wacz[:],
      "https://example.org/cut.txt",
      "20261204110500",
    ) {
    Err(@pipeline.WaczError(msg)) =>
      assert_true(msg.contains("cryptographic digest mismatch"))
    _ =>
      fail(
        "expected fail-closed rejection for truncated record with unverified pre-truncation digest",
      )
  }

  // 3. Positive control: non-truncated HTTP response with Base64 sha512 digest matching actual entity body replays cleanly
  let b64_http = b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\n\r\n"
  let b64_rec = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "response"),
      ("WARC-Record-ID", "<urn:uuid:rem-b64-sha512-1>"),
      ("WARC-Date", "2026-12-04T11:06:00Z"),
      ("WARC-Target-URI", "https://example.org/empty-b64.txt"),
      ("Content-Type", "application/http; msgtype=response"),
      ("WARC-Block-Digest", @digest.format_warc_digest_sha256(b64_http)),
      ("WARC-Payload-Digest", s512_empty_dig),
      ("Content-Length", b64_http.length().to_string()),
    ],
    b64_http,
  )
  let b64_gz = @codec.encode_record_gz(b64_rec, auto_digest=false)
  let b64_wacz = remote_test_make_single_wacz(
    b64_gz,
    "org,example)/empty-b64.txt 20261204110600 {\"url\":\"https://example.org/empty-b64.txt\",\"mime\":\"text/plain\",\"status\":\"200\",\"digest\":\"\{s512_empty_dig}\",\"length\":\"\{b64_gz.length().to_string()}\",\"offset\":\"0\",\"filename\":\"data.warc.gz\",\"warc-type\":\"response\"}\n",
  )
  let (_, b64_replay, _) = @pipeline.simulate_remote_wacz_replay(
    b64_wacz[:],
    "https://example.org/empty-b64.txt",
    "20261204110600",
  ).unwrap()
  assert_eq(b64_replay.http_status, Some(200))
  assert_eq(b64_replay.body_bytes, b"")

  // 4. Positive control: truncated HTTP response whose CDXJ digest actually hash-matches record.payload[:] replays cleanly
  let trunc_block_dig = @digest.format_warc_digest_sha256(trunc_http[:])
  let t_auth_wacz = remote_test_make_single_wacz(
    t_gz,
    "org,example)/cut.txt 20261204110500 {\"url\":\"https://example.org/cut.txt\",\"mime\":\"text/plain\",\"status\":\"200\",\"digest\":\"\{trunc_block_dig}\",\"length\":\"\{t_gz.length().to_string()}\",\"offset\":\"0\",\"filename\":\"data.warc.gz\",\"warc-type\":\"response\"}\n",
  )
  let (_, t_auth_replay, _) = @pipeline.simulate_remote_wacz_replay(
    t_auth_wacz[:],
    "https://example.org/cut.txt",
    "20261204110500",
  ).unwrap()
  assert_eq(t_auth_replay.http_status, Some(200))
}

///|
test "Z-OVL2 remote WACZ rejects ZIP entry overlap caused by inflated LFH extra field" {
  // Build a valid WACZ first, then craft a polyglot ZIP where archive/data.warc.gz's
  // LFH extra pushes its actual compressed data into the next entry's LFH while CD
  // min_end (without LFH extra) does not overlap.
  let http_raw = b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\n\r\nhi"
  let rec = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "response"),
      ("WARC-Record-ID", "<urn:uuid:zovl2-1>"),
      ("WARC-Date", "2026-12-04T12:00:00Z"),
      ("WARC-Target-URI", "https://example.org/hi"),
      ("Content-Type", "application/http; msgtype=response"),
      ("Content-Length", http_raw.length().to_string()),
    ],
    http_raw,
  )
  let gz_wire = @codec.encode_record_gz(rec)
  let pages_bytes = @utf8.encode(
    "{\"format\":\"json-pages-1.0\"}\n{\"url\":\"https://example.org/hi\",\"ts\":\"20261204120000\"}\n",
  )
  let cdx_bytes = @utf8.encode(
    "org,example)/hi 20261204120000 {\"url\":\"https://example.org/hi\",\"mime\":\"text/plain\",\"status\":\"200\",\"digest\":\"sha256:" +
    @digest.hex_encode(@digest.sha256(http_raw[:])) +
    "\",\"length\":\"\{gz_wire.length().to_string()}\",\"offset\":\"0\",\"filename\":\"data.warc.gz\",\"warc-type\":\"response\"}\n",
  )
  let dp_bytes = @utf8.encode(
    remote_test_datapackage_json([
      remote_test_resource_json("data.warc.gz", "archive/data.warc.gz", gz_wire),
      remote_test_resource_json("index.cdx", "indexes/index.cdx", cdx_bytes),
      remote_test_resource_json("pages.jsonl", "pages/pages.jsonl", pages_bytes),
    ]),
  )
  let dd_bytes = @utf8.encode(
    "{\"path\":\"datapackage.json\",\"hash\":\"sha256:" +
    @digest.hex_encode(@digest.sha256(dp_bytes[:])) +
    "\"}",
  )
  // Put a 64-byte extra field on pages/pages.jsonl whose LFH starts at offset 0,
  // and place datapackage.json's LFH starting inside pages/pages.jsonl's actual payload
  // (after min_end = 30 + len("pages/pages.jsonl") + len(pages_bytes), before actual_end = min_end + 64).
  let p_name = @utf8.encode("pages/pages.jsonl")
  let p_extra = Bytes::make(64, b'\x00')
  let p_min_end = 30 + p_name.length() + pages_bytes.length()
  let e1_off = p_min_end // Passes CD min_end overlap check, but overlaps real data by 64 bytes!
  // Build raw buffer manually: entry 0 at 0, entry 1 overlapping at e1_off (we'll put real entries after!)
  // Simplest valid overlap: place entry 0 (pages/pages.jsonl) at 0 with 64-byte extra + payload,
  // then write entry 1 (archive/data.warc.gz) at offset p_min_end + 4 (still < p_min_end + 64) by
  // setting pages_bytes = entry 1's prefix bytes? Even simpler: entry 0 is archive/data.warc.gz
  // (only LFH fetched via lfh:, not full body CRC verified during verify_and_build_index)!
  let a_name = @utf8.encode("archive/data.warc.gz")
  let a_extra = Bytes::make(64, b'\x00')
  let a_min_end = 30 + a_name.length() + gz_wire.length()
  let out = @buffer.Buffer()
  // Write archive/data.warc.gz LFH at offset 0 with 64-byte extra field (header = 30 + 20 + 64 = 114 bytes)
  remote_test_u32_le(out, 0x04034b50U)
  remote_test_u16_le(out, 20)
  remote_test_u16_le(out, 0x0800)
  remote_test_u16_le(out, 0)
  remote_test_u16_le(out, 0)
  remote_test_u16_le(out, 0)
  remote_test_u32_le(out, @gzip.crc32(gz_wire))
  remote_test_u32_le(out, gz_wire.length().reinterpret_as_uint())
  remote_test_u32_le(out, gz_wire.length().reinterpret_as_uint())
  remote_test_u16_le(out, a_name.length())
  remote_test_u16_le(out, a_extra.length())
  out.write_bytesview(a_name[:])
  out.write_bytesview(a_extra[:])
  // Pad up to a_min_end (which is < 114 + gz_wire.length() by 64 bytes!)
  let pad_len = a_min_end - out.length()
  assert_true(pad_len >= 0)
  out.write_bytesview(Bytes::make(pad_len, b'\x00')[:])

  // Now append remaining entries starting at a_min_end (passes CD min_end check, fails Z-OVL2!)
  let rest : Array[(String, Bytes)] = [
    ("indexes/index.cdx", cdx_bytes),
    ("pages/pages.jsonl", pages_bytes),
    ("datapackage.json", dp_bytes),
    ("datapackage-digest.json", dd_bytes),
  ]
  let cd_names : Array[Bytes] = [a_name]
  let cd_crcs : Array[UInt32] = [@gzip.crc32(gz_wire)]
  let cd_sizes : Array[UInt32] = [gz_wire.length().reinterpret_as_uint()]
  let cd_offs : Array[UInt32] = [0U]
  for item in rest {
    let (nm, body) = item
    let nb = @utf8.encode(nm)
    let off = out.length().reinterpret_as_uint()
    let crc = @gzip.crc32(body)
    let sz = body.length().reinterpret_as_uint()
    remote_test_u32_le(out, 0x04034b50U)
    remote_test_u16_le(out, 20)
    remote_test_u16_le(out, 0x0800)
    remote_test_u16_le(out, 0)
    remote_test_u16_le(out, 0)
    remote_test_u16_le(out, 0)
    remote_test_u32_le(out, crc)
    remote_test_u32_le(out, sz)
    remote_test_u32_le(out, sz)
    remote_test_u16_le(out, nb.length())
    remote_test_u16_le(out, 0)
    out.write_bytesview(nb[:])
    out.write_bytesview(body[:])
    cd_names.push(nb)
    cd_crcs.push(crc)
    cd_sizes.push(sz)
    cd_offs.push(off)
  }
  let cd_start = out.length().reinterpret_as_uint()
  for i in 0..<cd_names.length() {
    remote_test_u32_le(out, 0x02014b50U)
    remote_test_u16_le(out, 20)
    remote_test_u16_le(out, 20)
    remote_test_u16_le(out, 0x0800)
    remote_test_u16_le(out, 0)
    remote_test_u16_le(out, 0)
    remote_test_u16_le(out, 0)
    remote_test_u32_le(out, cd_crcs[i])
    remote_test_u32_le(out, cd_sizes[i])
    remote_test_u32_le(out, cd_sizes[i])
    remote_test_u16_le(out, cd_names[i].length())
    remote_test_u16_le(out, 0)
    remote_test_u16_le(out, 0)
    remote_test_u16_le(out, 0)
    remote_test_u16_le(out, 0)
    remote_test_u32_le(out, 0U)
    remote_test_u32_le(out, cd_offs[i])
    out.write_bytesview(cd_names[i][:])
  }
  let cd_sz = out.length().reinterpret_as_uint() - cd_start
  remote_test_u32_le(out, 0x06054b50U)
  remote_test_u16_le(out, 0)
  remote_test_u16_le(out, 0)
  remote_test_u16_le(out, cd_names.length())
  remote_test_u16_le(out, cd_names.length())
  remote_test_u32_le(out, cd_sz)
  remote_test_u32_le(out, cd_start)
  remote_test_u16_le(out, 0)
  let bad_wacz = out.to_bytes()
  let res = @pipeline.simulate_remote_wacz_replay(
    bad_wacz[:],
    "https://example.org/hi",
    "20261204120000",
  )
  match res {
    Err(@pipeline.WaczError(msg)) =>
      assert_true(msg.contains("overlapping ZIP entries"))
    _ => fail("expected Z-OVL2 overlap rejection")
  }
  ignore(p_extra)
  ignore(e1_off)
}

///|
test "WaczRemoteSession verifies sha512 cryptographically and rejects unknown digest algorithms (sha999)" {
  let body = b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\n\r\nverified-512"
  let good_s512_pd = "sha512:" +
    @digest.hex_encode(@digest.sha512(b"verified-512"))
  let good_s512_bd = @digest.format_warc_digest_sha512(body)
  let pages_bytes = @utf8.encode(
    "{\"format\":\"json-pages-1.0\",\"id\":\"pages\",\"title\":\"All Pages\"}\n",
  )

  // 1. Valid SHA-512 block + payload + CDXJ digest replays cleanly
  let ok_rec = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "response"),
      ("WARC-Record-ID", "<urn:uuid:rem-s512-ok>"),
      ("WARC-Date", "2026-12-07T12:00:00Z"),
      ("WARC-Target-URI", "https://example.org/s512"),
      ("Content-Type", "application/http; msgtype=response"),
      ("WARC-Block-Digest", good_s512_bd),
      ("WARC-Payload-Digest", good_s512_pd),
      ("Content-Length", body.length().to_string()),
    ],
    body,
  )
  let ok_gz = @codec.encode_record_gz(ok_rec, auto_digest=false)
  let ok_cdx = @utf8.encode(
    "org,example)/s512 20261207120000 {\"url\":\"https://example.org/s512\",\"mime\":\"text/plain\",\"status\":\"200\",\"digest\":\"\{good_s512_pd}\",\"length\":\"\{ok_gz.length().to_string()}\",\"offset\":\"0\",\"filename\":\"data.warc.gz\",\"warc-type\":\"response\"}\n",
  )
  let ok_dp = @utf8.encode(
    remote_test_datapackage_json([
      remote_test_resource_json("data.warc.gz", "archive/data.warc.gz", ok_gz),
      remote_test_resource_json("index.cdx", "indexes/index.cdx", ok_cdx),
      remote_test_resource_json("pages.jsonl", "pages/pages.jsonl", pages_bytes),
    ]),
  )
  let ok_dd = @utf8.encode(
    "{\"path\":\"datapackage.json\",\"hash\":\"sha256:" +
    @digest.hex_encode(@digest.sha256(ok_dp[:])) +
    "\"}",
  )
  let ok_wacz = remote_test_build_zip(
    [
      ("archive/data.warc.gz", ok_gz),
      ("indexes/index.cdx", ok_cdx),
      ("pages/pages.jsonl", pages_bytes),
      ("datapackage.json", ok_dp),
      ("datapackage-digest.json", ok_dd),
    ],
    [],
  )
  let (_, ok_replay, _) = @pipeline.simulate_remote_wacz_replay(
    ok_wacz[:],
    "https://example.org/s512",
    "20261207120000",
  ).unwrap()
  assert_eq(ok_replay.body_text, "verified-512")

  // 2. Unknown algorithm (sha999) in WARC-Block-Digest MUST be rejected fail-closed
  let bad_bd_rec = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "response"),
      ("WARC-Record-ID", "<urn:uuid:rem-sha999-bd>"),
      ("WARC-Date", "2026-12-07T12:00:00Z"),
      ("WARC-Target-URI", "https://example.org/s512"),
      ("Content-Type", "application/http; msgtype=response"),
      ("WARC-Block-Digest", "sha999:deadbeef"),
      ("WARC-Payload-Digest", good_s512_pd),
      ("Content-Length", body.length().to_string()),
    ],
    body,
  )
  let bad_bd_gz = @codec.encode_record_gz(bad_bd_rec, auto_digest=false)
  let bad_bd_cdx = @utf8.encode(
    "org,example)/s512 20261207120000 {\"url\":\"https://example.org/s512\",\"mime\":\"text/plain\",\"status\":\"200\",\"digest\":\"\{good_s512_pd}\",\"length\":\"\{bad_bd_gz.length().to_string()}\",\"offset\":\"0\",\"filename\":\"data.warc.gz\",\"warc-type\":\"response\"}\n",
  )
  let bad_bd_dp = @utf8.encode(
    remote_test_datapackage_json([
      remote_test_resource_json(
        "data.warc.gz", "archive/data.warc.gz", bad_bd_gz,
      ),
      remote_test_resource_json("index.cdx", "indexes/index.cdx", bad_bd_cdx),
      remote_test_resource_json("pages.jsonl", "pages/pages.jsonl", pages_bytes),
    ]),
  )
  let bad_bd_dd = @utf8.encode(
    "{\"path\":\"datapackage.json\",\"hash\":\"sha256:" +
    @digest.hex_encode(@digest.sha256(bad_bd_dp[:])) +
    "\"}",
  )
  let bad_bd_wacz = remote_test_build_zip(
    [
      ("archive/data.warc.gz", bad_bd_gz),
      ("indexes/index.cdx", bad_bd_cdx),
      ("pages/pages.jsonl", pages_bytes),
      ("datapackage.json", bad_bd_dp),
      ("datapackage-digest.json", bad_bd_dd),
    ],
    [],
  )
  match
    @pipeline.simulate_remote_wacz_replay(
      bad_bd_wacz[:],
      "https://example.org/s512",
      "20261207120000",
    ) {
    Err(@pipeline.WaczError(msg)) =>
      assert_true(msg.contains("unsupported WARC-Block-Digest algorithm"))
    _ => fail("expected fail-closed rejection for sha999 WARC-Block-Digest")
  }

  // 3. Unknown algorithm (sha999) in WARC-Payload-Digest & CDXJ MUST be rejected fail-closed
  let bad_pd_rec = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "response"),
      ("WARC-Record-ID", "<urn:uuid:rem-sha999-pd>"),
      ("WARC-Date", "2026-12-07T12:00:00Z"),
      ("WARC-Target-URI", "https://example.org/s512"),
      ("Content-Type", "application/http; msgtype=response"),
      ("WARC-Block-Digest", good_s512_bd),
      ("WARC-Payload-Digest", "sha999:deadbeef"),
      ("Content-Length", body.length().to_string()),
    ],
    body,
  )
  let bad_pd_gz = @codec.encode_record_gz(bad_pd_rec, auto_digest=false)
  let bad_pd_cdx = @utf8.encode(
    "org,example)/s512 20261207120000 {\"url\":\"https://example.org/s512\",\"mime\":\"text/plain\",\"status\":\"200\",\"digest\":\"sha999:deadbeef\",\"length\":\"\{bad_pd_gz.length().to_string()}\",\"offset\":\"0\",\"filename\":\"data.warc.gz\",\"warc-type\":\"response\"}\n",
  )
  let bad_pd_dp = @utf8.encode(
    remote_test_datapackage_json([
      remote_test_resource_json(
        "data.warc.gz", "archive/data.warc.gz", bad_pd_gz,
      ),
      remote_test_resource_json("index.cdx", "indexes/index.cdx", bad_pd_cdx),
      remote_test_resource_json("pages.jsonl", "pages/pages.jsonl", pages_bytes),
    ]),
  )
  let bad_pd_dd = @utf8.encode(
    "{\"path\":\"datapackage.json\",\"hash\":\"sha256:" +
    @digest.hex_encode(@digest.sha256(bad_pd_dp[:])) +
    "\"}",
  )
  let bad_pd_wacz = remote_test_build_zip(
    [
      ("archive/data.warc.gz", bad_pd_gz),
      ("indexes/index.cdx", bad_pd_cdx),
      ("pages/pages.jsonl", pages_bytes),
      ("datapackage.json", bad_pd_dp),
      ("datapackage-digest.json", bad_pd_dd),
    ],
    [],
  )
  match
    @pipeline.simulate_remote_wacz_replay(
      bad_pd_wacz[:],
      "https://example.org/s512",
      "20261207120000",
    ) {
    Err(@pipeline.WaczError(msg)) =>
      assert_true(msg.contains("unsupported WARC-Payload-Digest algorithm"))
    _ => fail("expected fail-closed rejection for sha999 WARC-Payload-Digest")
  }
}

///|
fn remote_test_u64_le(buf : @buffer.Buffer, v : Int64) -> Unit {
  let u = v.reinterpret_as_uint64()
  for shift in [0, 8, 16, 24, 32, 40, 48, 56] {
    buf.write_byte(((u >> shift) & 0xffUL).to_int().to_byte())
  }
}

///|
fn remote_test_make_single_wacz(gz_wire : Bytes, cdx_line : String) -> Bytes {
  let cdx_bytes = @utf8.encode(cdx_line)
  let pages_bytes = @utf8.encode(
    "{\"format\":\"json-pages-1.0\",\"id\":\"pages\",\"title\":\"All Pages\"}\n",
  )
  let dp_bytes = @utf8.encode(
    remote_test_datapackage_json([
      remote_test_resource_json("data.warc.gz", "archive/data.warc.gz", gz_wire),
      remote_test_resource_json("index.cdx", "indexes/index.cdx", cdx_bytes),
      remote_test_resource_json("pages.jsonl", "pages/pages.jsonl", pages_bytes),
    ]),
  )
  let dd_bytes = @utf8.encode(
    "{\"path\":\"datapackage.json\",\"hash\":\"\{remote_test_sha256_uri(dp_bytes[:])}\"}",
  )
  remote_test_build_zip(
    [
      ("archive/data.warc.gz", gz_wire),
      ("indexes/index.cdx", cdx_bytes),
      ("pages/pages.jsonl", pages_bytes),
      ("datapackage.json", dp_bytes),
      ("datapackage-digest.json", dd_bytes),
    ],
    [],
  )
}

///|
test "W5 P0-01: supply_replay_range rejects WARC-Segment-Number, truncated without block digest, revisit body injection, sha999, and zero-digest replay" {
  let orig_pd = @digest.format_warc_digest_sha256(b"trusted-original-entity"[:])

  // 1. WARC-Segment-Number: 1 bypass attempt MUST be rejected even with matching WARC-Payload-Digest & valid WARC-Block-Digest
  let seg_http = b"HTTP/1.1 200 OK\r\nContent-Type: text/html\r\n\r\n<html>FORGED-SEGMENT</html>"
  let seg_rec = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "response"),
      ("WARC-Record-ID", "<urn:uuid:w5-seg-1>"),
      ("WARC-Date", "2026-12-07T15:00:00Z"),
      ("WARC-Target-URI", "https://example.org/seg"),
      ("Content-Type", "application/http; msgtype=response"),
      ("WARC-Segment-Number", "1"),
      ("WARC-Block-Digest", @digest.format_warc_digest_sha256(seg_http[:])),
      ("WARC-Payload-Digest", orig_pd),
      ("Content-Length", seg_http.length().to_string()),
    ],
    seg_http,
  )
  let seg_gz = @codec.encode_record_gz(seg_rec, auto_digest=false)
  let seg_wacz = remote_test_make_single_wacz(
    seg_gz,
    "org,example)/seg 20261207150000 {\"url\":\"https://example.org/seg\",\"mime\":\"text/html\",\"status\":\"200\",\"digest\":\"\{orig_pd}\",\"length\":\"\{seg_gz.length().to_string()}\",\"offset\":\"0\",\"filename\":\"data.warc.gz\",\"warc-type\":\"response\"}\n",
  )
  match
    @pipeline.simulate_remote_wacz_replay(
      seg_wacz[:],
      "https://example.org/seg",
      "20261207150000",
    ) {
    Err(@pipeline.WaczError(msg)) =>
      assert_true(msg.contains("WARC-Segment-Number"))
    _ =>
      fail("expected rejection of WARC-Segment-Number: 1 single-record replay")
  }

  // 2. WARC-Truncated: length WITHOUT verified WARC-Block-Digest MUST be rejected even if WARC-Payload-Digest matches CDXJ
  let trunc_http = b"HTTP/1.1 200 OK\r\nContent-Type: text/html\r\n\r\n<html>FORGED-TRUNCATED</html>"
  let trunc_rec = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "response"),
      ("WARC-Record-ID", "<urn:uuid:w5-trunc-nobd>"),
      ("WARC-Date", "2026-12-07T15:01:00Z"),
      ("WARC-Target-URI", "https://example.org/trunc"),
      ("Content-Type", "application/http; msgtype=response"),
      ("WARC-Truncated", "length"),
      ("WARC-Payload-Digest", orig_pd),
      ("Content-Length", trunc_http.length().to_string()),
    ],
    trunc_http,
  )
  let trunc_gz = @codec.encode_record_gz(trunc_rec, auto_digest=false)
  let trunc_wacz = remote_test_make_single_wacz(
    trunc_gz,
    "org,example)/trunc 20261207150100 {\"url\":\"https://example.org/trunc\",\"mime\":\"text/html\",\"status\":\"200\",\"digest\":\"\{orig_pd}\",\"length\":\"\{trunc_gz.length().to_string()}\",\"offset\":\"0\",\"filename\":\"data.warc.gz\",\"warc-type\":\"response\"}\n",
  )
  match
    @pipeline.simulate_remote_wacz_replay(
      trunc_wacz[:],
      "https://example.org/trunc",
      "20261207150100",
    ) {
    Err(@pipeline.WaczError(msg)) =>
      assert_true(msg.contains("WARC-Block-Digest"))
    _ =>
      fail(
        "expected rejection of WARC-Truncated: length without verified WARC-Block-Digest",
      )
  }

  // 3a. Revisit body injection WITHOUT WARC-Block-Digest MUST be rejected
  let rev_evil = b"HTTP/1.1 200 OK\r\nContent-Type: text/html\r\n\r\n<script>alert('xss')</script>"
  let rev_evil_rec = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "revisit"),
      ("WARC-Record-ID", "<urn:uuid:w5-rev-evil-1>"),
      ("WARC-Date", "2026-12-07T15:02:00Z"),
      ("WARC-Target-URI", "https://example.org/rev"),
      (
        "WARC-Profile", "http://netpreserve.org/warc/1.1/revisit/identical-payload-digest",
      ),
      ("Content-Type", "application/http; msgtype=response"),
      ("WARC-Payload-Digest", orig_pd),
      ("Content-Length", rev_evil.length().to_string()),
    ],
    rev_evil,
  )
  let rev_evil_gz = @codec.encode_record_gz(rev_evil_rec, auto_digest=false)
  let rev_evil_wacz = remote_test_make_single_wacz(
    rev_evil_gz,
    "org,example)/rev 20261207150200 {\"url\":\"https://example.org/rev\",\"mime\":\"warc/revisit\",\"status\":\"200\",\"digest\":\"\{orig_pd}\",\"length\":\"\{rev_evil_gz.length().to_string()}\",\"offset\":\"0\",\"filename\":\"data.warc.gz\",\"warc-type\":\"revisit\"}\n",
  )
  match
    @pipeline.simulate_remote_wacz_replay(
      rev_evil_wacz[:],
      "https://example.org/rev",
      "20261207150200",
    ) {
    Err(@pipeline.WaczError(msg)) =>
      assert_true(msg.contains("revisit body injection"))
    _ =>
      fail("expected rejection of revisit body injection without block digest")
  }

  // 3b. Revisit body injection WITH self-forged WARC-Block-Digest MUST still be rejected when body != CDXJ digest
  let rev_forged_bd_rec = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "revisit"),
      ("WARC-Record-ID", "<urn:uuid:w5-rev-evil-2>"),
      ("WARC-Date", "2026-12-07T15:02:30Z"),
      ("WARC-Target-URI", "https://example.org/rev2"),
      (
        "WARC-Profile", "http://netpreserve.org/warc/1.1/revisit/identical-payload-digest",
      ),
      ("Content-Type", "application/http; msgtype=response"),
      ("WARC-Block-Digest", @digest.format_warc_digest_sha256(rev_evil[:])),
      ("WARC-Payload-Digest", orig_pd),
      ("Content-Length", rev_evil.length().to_string()),
    ],
    rev_evil,
  )
  let rev_forged_bd_gz = @codec.encode_record_gz(
    rev_forged_bd_rec,
    auto_digest=false,
  )
  let rev_forged_bd_wacz = remote_test_make_single_wacz(
    rev_forged_bd_gz,
    "org,example)/rev2 20261207150230 {\"url\":\"https://example.org/rev2\",\"mime\":\"warc/revisit\",\"status\":\"200\",\"digest\":\"\{orig_pd}\",\"length\":\"\{rev_forged_bd_gz.length().to_string()}\",\"offset\":\"0\",\"filename\":\"data.warc.gz\",\"warc-type\":\"revisit\"}\n",
  )
  match
    @pipeline.simulate_remote_wacz_replay(
      rev_forged_bd_wacz[:],
      "https://example.org/rev2",
      "20261207150230",
    ) {
    Err(@pipeline.WaczError(msg)) =>
      assert_true(msg.contains("cryptographic digest mismatch"))
    _ =>
      fail(
        "expected rejection of revisit body injection with self-forged block digest",
      )
  }

  // 3c. Legitimate ISO 28500 Revisit with headers-only empty body replays cleanly
  let rev_ok_http = b"HTTP/1.1 200 OK\r\nContent-Type: text/html\r\n\r\n"
  let rev_ok_rec = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "revisit"),
      ("WARC-Record-ID", "<urn:uuid:w5-rev-ok>"),
      ("WARC-Date", "2026-12-07T15:03:00Z"),
      ("WARC-Target-URI", "https://example.org/rev-ok"),
      (
        "WARC-Profile", "http://netpreserve.org/warc/1.1/revisit/identical-payload-digest",
      ),
      ("Content-Type", "application/http; msgtype=response"),
      ("WARC-Block-Digest", @digest.format_warc_digest_sha256(rev_ok_http[:])),
      ("WARC-Payload-Digest", orig_pd),
      ("Content-Length", rev_ok_http.length().to_string()),
    ],
    rev_ok_http,
  )
  let rev_ok_gz = @codec.encode_record_gz(rev_ok_rec, auto_digest=false)
  let rev_ok_wacz = remote_test_make_single_wacz(
    rev_ok_gz,
    "org,example)/rev-ok 20261207150300 {\"url\":\"https://example.org/rev-ok\",\"mime\":\"warc/revisit\",\"status\":\"200\",\"digest\":\"\{orig_pd}\",\"length\":\"\{rev_ok_gz.length().to_string()}\",\"offset\":\"0\",\"filename\":\"data.warc.gz\",\"warc-type\":\"revisit\"}\n",
  )
  let (_, rev_ok_replay, _) = @pipeline.simulate_remote_wacz_replay(
    rev_ok_wacz[:],
    "https://example.org/rev-ok",
    "20261207150300",
  ).unwrap()
  assert_eq(rev_ok_replay.http_status, Some(200))
  assert_eq(rev_ok_replay.body_bytes, b"")

  // 4a. Unknown algorithm sha999: in truncated record + CDXJ MUST fail closed (never match via remote_digests_equal)
  let s999_trunc_rec = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "response"),
      ("WARC-Record-ID", "<urn:uuid:w5-s999-trunc>"),
      ("WARC-Date", "2026-12-07T15:04:00Z"),
      ("WARC-Target-URI", "https://example.org/s999t"),
      ("Content-Type", "application/http; msgtype=response"),
      ("WARC-Truncated", "length"),
      ("WARC-Block-Digest", @digest.format_warc_digest_sha256(trunc_http[:])),
      ("WARC-Payload-Digest", "sha999:deadbeef"),
      ("Content-Length", trunc_http.length().to_string()),
    ],
    trunc_http,
  )
  let s999_trunc_gz = @codec.encode_record_gz(s999_trunc_rec, auto_digest=false)
  let s999_trunc_wacz = remote_test_make_single_wacz(
    s999_trunc_gz,
    "org,example)/s999t 20261207150400 {\"url\":\"https://example.org/s999t\",\"mime\":\"text/html\",\"status\":\"200\",\"digest\":\"sha999:deadbeef\",\"length\":\"\{s999_trunc_gz.length().to_string()}\",\"offset\":\"0\",\"filename\":\"data.warc.gz\",\"warc-type\":\"response\"}\n",
  )
  match
    @pipeline.simulate_remote_wacz_replay(
      s999_trunc_wacz[:],
      "https://example.org/s999t",
      "20261207150400",
    ) {
    Err(@pipeline.WaczError(msg)) =>
      assert_true(msg.contains("unsupported WARC-Payload-Digest algorithm"))
    _ => fail("expected fail-closed rejection for sha999: in truncated replay")
  }

  // 4b. Unknown algorithm sha999: in Revisit + CDXJ MUST fail closed
  let s999_rev_rec = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "revisit"),
      ("WARC-Record-ID", "<urn:uuid:w5-s999-rev>"),
      ("WARC-Date", "2026-12-07T15:05:00Z"),
      ("WARC-Target-URI", "https://example.org/s999r"),
      (
        "WARC-Profile", "http://netpreserve.org/warc/1.1/revisit/identical-payload-digest",
      ),
      ("Content-Type", "application/http; msgtype=response"),
      ("WARC-Block-Digest", @digest.format_warc_digest_sha256(rev_ok_http[:])),
      ("WARC-Payload-Digest", "sha999:deadbeef"),
      ("Content-Length", rev_ok_http.length().to_string()),
    ],
    rev_ok_http,
  )
  let s999_rev_gz = @codec.encode_record_gz(s999_rev_rec, auto_digest=false)
  let s999_rev_wacz = remote_test_make_single_wacz(
    s999_rev_gz,
    "org,example)/s999r 20261207150500 {\"url\":\"https://example.org/s999r\",\"mime\":\"warc/revisit\",\"status\":\"200\",\"digest\":\"sha999:deadbeef\",\"length\":\"\{s999_rev_gz.length().to_string()}\",\"offset\":\"0\",\"filename\":\"data.warc.gz\",\"warc-type\":\"revisit\"}\n",
  )
  match
    @pipeline.simulate_remote_wacz_replay(
      s999_rev_wacz[:],
      "https://example.org/s999r",
      "20261207150500",
    ) {
    Err(@pipeline.WaczError(msg)) =>
      assert_true(msg.contains("unsupported WARC-Payload-Digest algorithm"))
    _ => fail("expected fail-closed rejection for sha999: in revisit replay")
  }

  // 5. Missing BOTH CDXJ digest AND WARC block/payload digests MUST fail closed
  let nod_http = b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\n\r\nunverified-body"
  let nod_rec = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "response"),
      ("WARC-Record-ID", "<urn:uuid:w5-nodigest>"),
      ("WARC-Date", "2026-12-07T15:06:00Z"),
      ("WARC-Target-URI", "https://example.org/nodigest"),
      ("Content-Type", "application/http; msgtype=response"),
      ("Content-Length", nod_http.length().to_string()),
    ],
    nod_http,
  )
  let nod_gz = @codec.encode_record_gz(nod_rec, auto_digest=false)
  let nod_wacz = remote_test_make_single_wacz(
    nod_gz,
    "org,example)/nodigest 20261207150600 {\"url\":\"https://example.org/nodigest\",\"mime\":\"text/plain\",\"status\":\"200\",\"length\":\"\{nod_gz.length().to_string()}\",\"offset\":\"0\",\"filename\":\"data.warc.gz\",\"warc-type\":\"response\"}\n",
  )
  match
    @pipeline.simulate_remote_wacz_replay(
      nod_wacz[:],
      "https://example.org/nodigest",
      "20261207150600",
    ) {
    Err(@pipeline.WaczError(msg)) =>
      assert_true(msg.contains("cryptographic digest missing"))
    _ => fail("expected fail-closed rejection when all digests are missing")
  }

  // 6. Default `_` WARC-Type branch (metadata) normalizes bare Base32 CDXJ digest cleanly
  let meta_payload = b"outlink: https://example.org/linked\r\n"
  let meta_sha1 = @digest.format_warc_digest_sha1(meta_payload[:])
  let meta_bare = meta_sha1[5:meta_sha1.length()].to_owned()
  let meta_rec = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "metadata"),
      ("WARC-Record-ID", "<urn:uuid:w5-meta-bare>"),
      ("WARC-Date", "2026-12-07T15:07:00Z"),
      ("WARC-Target-URI", "https://example.org/meta"),
      ("Content-Type", "application/warc-fields"),
      ("WARC-Block-Digest", meta_sha1),
      ("Content-Length", meta_payload.length().to_string()),
    ],
    meta_payload,
  )
  let meta_gz = @codec.encode_record_gz(meta_rec, auto_digest=false)
  let meta_wacz = remote_test_make_single_wacz(
    meta_gz,
    "org,example)/meta 20261207150700 {\"url\":\"https://example.org/meta\",\"mime\":\"application/warc-fields\",\"digest\":\"\{meta_bare}\",\"length\":\"\{meta_gz.length().to_string()}\",\"offset\":\"0\",\"filename\":\"data.warc.gz\",\"warc-type\":\"metadata\"}\n",
  )
  let (_, meta_replay, _) = @pipeline.simulate_remote_wacz_replay(
    meta_wacz[:],
    "https://example.org/meta",
    "20261207150700",
  ).unwrap()
  assert_eq(meta_replay.body_bytes, meta_payload)
}

///|
fn remote_test_build_z64_lfh_wacz(
  gz_wire : Bytes,
  cdx_bytes : Bytes,
  pages_bytes : Bytes,
  dp_bytes : Bytes,
  dd_bytes : Bytes,
  archive_lfh_extra : Bytes,
  extra_entries~ : Array[(String, Bytes)] = [],
) -> Bytes {
  let entries : Array[(String, Bytes)] = [
    ("archive/data.warc.gz", gz_wire),
    ("indexes/index.cdx", cdx_bytes),
    ("pages/pages.jsonl", pages_bytes),
    ("datapackage.json", dp_bytes),
    ("datapackage-digest.json", dd_bytes),
  ]
  for pair in extra_entries {
    entries.push(pair)
  }
  let out = @buffer.Buffer()
  let cd_names : Array[Bytes] = []
  let cd_crcs : Array[UInt32] = []
  let cd_sizes : Array[UInt32] = []
  let cd_offs : Array[UInt32] = []
  for idx in 0..<entries.length() {
    let (nm, body) = entries[idx]
    let nb = @utf8.encode(nm)
    let off = out.length().reinterpret_as_uint()
    let crc = @gzip.crc32(body)
    let sz = body.length().reinterpret_as_uint()
    let is_arch = idx == 0
    let lfh_sz = if is_arch { 0xffffffffU } else { sz }
    let lfh_extra = if is_arch { archive_lfh_extra } else { b"" }
    remote_test_u32_le(out, 0x04034b50U)
    remote_test_u16_le(out, 45)
    remote_test_u16_le(out, 0x0800)
    remote_test_u16_le(out, 0)
    remote_test_u16_le(out, 0)
    remote_test_u16_le(out, 0x0021)
    remote_test_u32_le(out, crc)
    remote_test_u32_le(out, lfh_sz)
    remote_test_u32_le(out, lfh_sz)
    remote_test_u16_le(out, nb.length())
    remote_test_u16_le(out, lfh_extra.length())
    out.write_bytesview(nb[:])
    out.write_bytesview(lfh_extra[:])
    out.write_bytesview(body[:])
    cd_names.push(nb)
    cd_crcs.push(crc)
    cd_sizes.push(sz)
    cd_offs.push(off)
  }
  let cd_start = out.length().reinterpret_as_uint()
  for i in 0..<cd_names.length() {
    remote_test_u32_le(out, 0x02014b50U)
    remote_test_u16_le(out, 0x032d)
    remote_test_u16_le(out, 45)
    remote_test_u16_le(out, 0x0800)
    remote_test_u16_le(out, 0)
    remote_test_u16_le(out, 0)
    remote_test_u16_le(out, 0x0021)
    remote_test_u32_le(out, cd_crcs[i])
    remote_test_u32_le(out, cd_sizes[i])
    remote_test_u32_le(out, cd_sizes[i])
    remote_test_u16_le(out, cd_names[i].length())
    remote_test_u16_le(out, 0)
    remote_test_u16_le(out, 0)
    remote_test_u16_le(out, 0)
    remote_test_u16_le(out, 0)
    remote_test_u32_le(out, 0x81a40000U)
    remote_test_u32_le(out, cd_offs[i])
    out.write_bytesview(cd_names[i][:])
  }
  let cd_sz = out.length().reinterpret_as_uint() - cd_start
  remote_test_u32_le(out, 0x06054b50U)
  remote_test_u16_le(out, 0)
  remote_test_u16_le(out, 0)
  remote_test_u16_le(out, cd_names.length())
  remote_test_u16_le(out, cd_names.length())
  remote_test_u32_le(out, cd_sz)
  remote_test_u32_le(out, cd_start)
  remote_test_u16_le(out, 0)
  out.to_bytes()
}

///|
test "W5 P0-02: ZIP64 LFH 0xffffffffU sentinel triggers lfh: retry and rejects missing or mismatched 0x0001 extra" {
  let http_body = b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\n\r\nz64-verified"
  let rec = @codec.build_response(
    record_id="<urn:uuid:w5-z64-lfh>",
    date="2026-12-07T16:00:00Z",
    target_uri="https://example.org/z64",
    http_body,
  )
  let gz_wire = @codec.encode_record_gz(rec, level=6)
  let pd = @digest.format_warc_digest_sha256(b"z64-verified"[:])
  let cdx_bytes = @utf8.encode(
    "org,example)/z64 20261207160000 {\"url\":\"https://example.org/z64\",\"mime\":\"text/plain\",\"status\":\"200\",\"digest\":\"\{pd}\",\"length\":\"\{gz_wire.length().to_string()}\",\"offset\":\"0\",\"filename\":\"data.warc.gz\",\"warc-type\":\"response\"}\n",
  )
  let pages_bytes = @utf8.encode(
    "{\"format\":\"json-pages-1.0\",\"id\":\"pages\",\"title\":\"All Pages\"}\n",
  )
  let dp_bytes = @utf8.encode(
    remote_test_datapackage_json([
      remote_test_resource_json("data.warc.gz", "archive/data.warc.gz", gz_wire),
      remote_test_resource_json("index.cdx", "indexes/index.cdx", cdx_bytes),
      remote_test_resource_json("pages.jsonl", "pages/pages.jsonl", pages_bytes),
    ]),
  )
  let dd_bytes = @utf8.encode(
    "{\"path\":\"datapackage.json\",\"hash\":\"\{remote_test_sha256_uri(dp_bytes[:])}\"}",
  )

  // 1. Valid 20-byte 0x0001 ZIP64 extra field triggers automatic lfh: retry and succeeds
  let z64_ok_buf = @buffer.Buffer()
  remote_test_u16_le(z64_ok_buf, 0x0001)
  remote_test_u16_le(z64_ok_buf, 16)
  remote_test_u64_le(z64_ok_buf, gz_wire.length().to_int64())
  remote_test_u64_le(z64_ok_buf, gz_wire.length().to_int64())
  let ok_wacz = remote_test_build_z64_lfh_wacz(
    gz_wire,
    cdx_bytes,
    pages_bytes,
    dp_bytes,
    dd_bytes,
    z64_ok_buf.to_bytes(),
  )
  let (_, ok_replay, ok_log) = @pipeline.simulate_remote_wacz_replay(
    ok_wacz[:],
    "https://example.org/z64",
    "20261207160000",
  ).unwrap()
  assert_eq(ok_replay.body_text, "z64-verified")
  let mut lfh_fetches = 0
  for r in ok_log {
    if r.tag == "lfh:archive/data.warc.gz" {
      lfh_fetches = lfh_fetches + 1
    }
  }
  assert_eq(lfh_fetches, 2)

  // 2. Mismatched 64-bit size in 0x0001 extra field MUST be rejected after lfh: retry
  let z64_bad_buf = @buffer.Buffer()
  remote_test_u16_le(z64_bad_buf, 0x0001)
  remote_test_u16_le(z64_bad_buf, 16)
  remote_test_u64_le(z64_bad_buf, 999999L)
  remote_test_u64_le(z64_bad_buf, gz_wire.length().to_int64())
  let bad_size_wacz = remote_test_build_z64_lfh_wacz(
    gz_wire,
    cdx_bytes,
    pages_bytes,
    dp_bytes,
    dd_bytes,
    z64_bad_buf.to_bytes(),
  )
  match
    @pipeline.simulate_remote_wacz_replay(
      bad_size_wacz[:],
      "https://example.org/z64",
      "20261207160000",
    ) {
    Err(@pipeline.WaczError(msg)) =>
      assert_true(msg.contains("ZIP64 uncompressed size mismatch"))
    _ => fail("expected rejection of mismatched LFH ZIP64 0x0001 size")
  }

  // 3. 20-byte bogus extra field lacking 0x0001 block MUST be rejected after lfh: retry
  let bogus_extra_wacz = remote_test_build_z64_lfh_wacz(
    gz_wire,
    cdx_bytes,
    pages_bytes,
    dp_bytes,
    dd_bytes,
    Bytes::make(20, b'\x00'),
  )
  match
    @pipeline.simulate_remote_wacz_replay(
      bogus_extra_wacz[:],
      "https://example.org/z64",
      "20261207160000",
    ) {
    Err(@pipeline.WaczError(msg)) => assert_true(msg.contains("0x0001"))
    _ => fail("expected rejection of LFH ZIP64 sentinel without 0x0001 block")
  }
}

///|
test "W5 P0-03: WaczRemoteSession enforces cumulative total_manifest_bytes cap across auxiliary files before NeedRanges" {
  let resp = @codec.build_response(
    record_id="<urn:uuid:w5-oom-cap>",
    date="2026-12-07T16:30:00Z",
    target_uri="https://example.org/oom",
    b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\n\r\nok",
  )
  let gz_wire = @codec.encode_record_gz(resp, level=6)
  let pd = @digest.format_warc_digest_sha256(b"ok"[:])
  let cdx_bytes = @utf8.encode(
    "org,example)/oom 20261207163000 {\"url\":\"https://example.org/oom\",\"mime\":\"text/plain\",\"status\":\"200\",\"digest\":\"\{pd}\",\"length\":\"\{gz_wire.length().to_string()}\",\"offset\":\"0\",\"filename\":\"data.warc.gz\",\"warc-type\":\"response\"}\n",
  )
  let pages_bytes = @utf8.encode(
    "{\"format\":\"json-pages-1.0\",\"id\":\"pages\",\"title\":\"All Pages\"}\n",
  )
  let aux_blob = Bytes::make(1500, b'M')
  let resources : Array[String] = [
    remote_test_resource_json("data.warc.gz", "archive/data.warc.gz", gz_wire),
    remote_test_resource_json("index.cdx", "indexes/index.cdx", cdx_bytes),
    remote_test_resource_json("pages.jsonl", "pages/pages.jsonl", pages_bytes),
  ]
  let zip_entries : Array[(String, Bytes)] = [
    ("archive/data.warc.gz", gz_wire),
    ("indexes/index.cdx", cdx_bytes),
    ("pages/pages.jsonl", pages_bytes),
  ]
  for i in 0..<6 {
    let fname = "aux\{i.to_string()}.bin"
    let fpath = "extra/" + fname
    resources.push(remote_test_resource_json(fname, fpath, aux_blob[:]))
    zip_entries.push((fpath, aux_blob))
  }
  let dp_bytes = @utf8.encode(remote_test_datapackage_json(resources))
  let dd_bytes = @utf8.encode(
    "{\"path\":\"datapackage.json\",\"hash\":\"\{remote_test_sha256_uri(dp_bytes[:])}\"}",
  )
  zip_entries.push(("datapackage.json", dp_bytes))
  zip_entries.push(("datapackage-digest.json", dd_bytes))
  let oom_wacz = remote_test_build_zip(zip_entries, [])

  // Each individual file is <= 2000 bytes (passes per-file max_manifest_bytes),
  // but cumulative manifest/auxiliary bytes (>9000) exceeds total_manifest_bytes (4 * 2000 = 8000)
  let limits : @pipeline.RemoteSessionLimits = {
    ..@pipeline.RemoteSessionLimits::default(),
    max_manifest_bytes: 2000L,
  }
  let sess = @pipeline.WaczRemoteSession::new(
    oom_wacz.length().to_int64(),
    limits~,
  ).unwrap()
  match sess.next_step() {
    @pipeline.NeedRanges(reqs) => {
      assert_eq(reqs.length(), 1)
      assert_eq(reqs[0].tag, "tail")
      let slice = remote_test_slice(oom_wacz, reqs[0].range)
      match sess.supply_range("tail", reqs[0].range.start, slice) {
        Err(@pipeline.WaczError(msg)) =>
          assert_true(msg.contains("total_manifest_bytes"))
        _ =>
          fail(
            "expected cumulative total_manifest_bytes error before manifest NeedRanges",
          )
      }
      assert_true(sess.next_step() is @pipeline.Failed(@pipeline.WaczError(_)))
    }
    _ => fail("expected initial tail NeedRanges")
  }
}

///|
test "A09-P0-01: WARC-Truncated header-match cryptographic bypass rejected across HTTP Response, Resource, and metadata branches" {
  // 1. HTTP Response exploit: forged HTML padded via gzip FEXTRA to exact pending.range.length()
  // with WARC-Truncated: length + copied cdxj_entry.digest in WARC-Payload-Digest + self-signed WARC-Block-Digest
  let pad_a = remote_test_repeat_ascii("A", 1200)
  let orig_http = "HTTP/1.1 200 OK\r\nContent-Type: text/html\r\n\r\n<html><body>TRUSTED-" +
    pad_a +
    "</body></html>"
  let orig_resp = @codec.build_response(
    record_id="<urn:uuid:a09-p0-01-orig>",
    date="2026-12-08T01:00:00Z",
    target_uri="https://vault.example.org/page",
    @utf8.encode(orig_http),
  )
  let orig_gz = @codec.encode_record_gz(orig_resp, level=0)
  let orig_recs = @codec.parse_all_gz(orig_gz).unwrap()
  let pkg = @pipeline.package_wacz(orig_recs, orig_gz).unwrap()
  let session = @pipeline.WaczRemoteSession::new(pkg.bytes.length().to_int64()).unwrap()
  ignore(remote_test_drive_to_index(session, pkg.bytes).unwrap())
  let hit = session
    .lookup_closest("https://vault.example.org/page", "20261208010000")
    .unwrap()
  let cdxj_dig = hit.digest.unwrap()
  let req = session
    .request_replay("https://vault.example.org/page", "20261208010000")
    .unwrap()
  let target_len = req.range.length().to_int()
  let forged_http = b"HTTP/1.1 200 OK\r\nContent-Type: text/html\r\n\r\n<html><script>alert('pwn')</script></html>"
  let forged_rec = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "response"),
      ("WARC-Record-ID", "<urn:uuid:a09-p0-01-forged-http>"),
      ("WARC-Date", "2026-12-08T01:00:00Z"),
      ("WARC-Target-URI", "https://vault.example.org/page"),
      ("Content-Type", "application/http; msgtype=response"),
      ("WARC-Truncated", "length"),
      ("WARC-Block-Digest", @digest.format_warc_digest_sha256(forged_http[:])),
      ("WARC-Payload-Digest", cdxj_dig),
      ("Content-Length", forged_http.length().to_string()),
    ],
    forged_http,
  )
  let forged_slice = remote_test_pad_gzip_to_len(
    @codec.encode_record_gz(forged_rec, level=6, auto_digest=false),
    target_len,
  )
  assert_eq(forged_slice.length(), target_len)
  match session.supply_replay_range(forged_slice[:]) {
    Err(@pipeline.WaczError(msg)) =>
      assert_true(msg.contains("cryptographic digest mismatch"))
    _ => fail("expected A09-P0-01 fail-closed rejection on HTTP Response")
  }

  // 2. Non-HTTP Resource exploit: truncated resource with copied CDXJ digest + self-signed block digest
  let res_orig = @utf8.encode("{\"trusted\":true,\"pad\":\"" + pad_a + "\"}")
  let res_dig = @digest.format_warc_digest_sha256(res_orig[:])
  let res_rec = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "resource"),
      ("WARC-Record-ID", "<urn:uuid:a09-p0-01-res-orig>"),
      ("WARC-Date", "2026-12-08T01:01:00Z"),
      ("WARC-Target-URI", "https://vault.example.org/data.json"),
      ("Content-Type", "application/json"),
      ("WARC-Block-Digest", res_dig),
      ("WARC-Payload-Digest", res_dig),
      ("Content-Length", res_orig.length().to_string()),
    ],
    res_orig,
  )
  let res_gz = @codec.encode_record_gz(res_rec, level=0, auto_digest=false)
  let res_wacz = remote_test_make_single_wacz(
    res_gz,
    "org,example,vault)/data.json 20261208010100 {\"url\":\"https://vault.example.org/data.json\",\"mime\":\"application/json\",\"digest\":\"\{res_dig}\",\"length\":\"\{res_gz.length().to_string()}\",\"offset\":\"0\",\"filename\":\"data.warc.gz\",\"warc-type\":\"resource\"}\n",
  )
  let res_sess = @pipeline.WaczRemoteSession::new(res_wacz.length().to_int64()).unwrap()
  ignore(remote_test_drive_to_index(res_sess, res_wacz).unwrap())
  let res_req = res_sess
    .request_replay("https://vault.example.org/data.json", "20261208010100")
    .unwrap()
  let forged_res_body = b"{\"trusted\":false,\"evil\":true}"
  let forged_res_rec = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "resource"),
      ("WARC-Record-ID", "<urn:uuid:a09-p0-01-res-forged>"),
      ("WARC-Date", "2026-12-08T01:01:00Z"),
      ("WARC-Target-URI", "https://vault.example.org/data.json"),
      ("Content-Type", "application/json"),
      ("WARC-Truncated", "length"),
      (
        "WARC-Block-Digest",
        @digest.format_warc_digest_sha256(forged_res_body[:]),
      ),
      ("WARC-Payload-Digest", res_dig),
      ("Content-Length", forged_res_body.length().to_string()),
    ],
    forged_res_body,
  )
  let forged_res_slice = remote_test_pad_gzip_to_len(
    @codec.encode_record_gz(forged_res_rec, level=6, auto_digest=false),
    res_req.range.length().to_int(),
  )
  match res_sess.supply_replay_range(forged_res_slice[:]) {
    Err(@pipeline.WaczError(msg)) =>
      assert_true(msg.contains("cryptographic digest mismatch"))
    _ => fail("expected A09-P0-01 fail-closed rejection on Resource branch")
  }

  // 3. Fallback `_` Metadata branch exploit: truncated metadata with copied CDXJ digest + self-signed block digest
  let meta_orig = @utf8.encode(
    "outlink: https://vault.example.org/" + pad_a + "\r\n",
  )
  let meta_dig = @digest.format_warc_digest_sha256(meta_orig[:])
  let meta_rec = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "metadata"),
      ("WARC-Record-ID", "<urn:uuid:a09-p0-01-meta-orig>"),
      ("WARC-Date", "2026-12-08T01:02:00Z"),
      ("WARC-Target-URI", "https://vault.example.org/meta"),
      ("Content-Type", "application/warc-fields"),
      ("WARC-Block-Digest", meta_dig),
      ("Content-Length", meta_orig.length().to_string()),
    ],
    meta_orig,
  )
  let meta_gz = @codec.encode_record_gz(meta_rec, level=0, auto_digest=false)
  let meta_wacz = remote_test_make_single_wacz(
    meta_gz,
    "org,example,vault)/meta 20261208010200 {\"url\":\"https://vault.example.org/meta\",\"mime\":\"application/warc-fields\",\"digest\":\"\{meta_dig}\",\"length\":\"\{meta_gz.length().to_string()}\",\"offset\":\"0\",\"filename\":\"data.warc.gz\",\"warc-type\":\"metadata\"}\n",
  )
  let meta_sess = @pipeline.WaczRemoteSession::new(
    meta_wacz.length().to_int64(),
  ).unwrap()
  ignore(remote_test_drive_to_index(meta_sess, meta_wacz).unwrap())
  let meta_req = meta_sess
    .request_replay("https://vault.example.org/meta", "20261208010200")
    .unwrap()
  let forged_meta_body = b"outlink: https://evil.invalid/hijack\r\n"
  let forged_meta_rec = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "metadata"),
      ("WARC-Record-ID", "<urn:uuid:a09-p0-01-meta-forged>"),
      ("WARC-Date", "2026-12-08T01:02:00Z"),
      ("WARC-Target-URI", "https://vault.example.org/meta"),
      ("Content-Type", "application/warc-fields"),
      ("WARC-Truncated", "length"),
      (
        "WARC-Block-Digest",
        @digest.format_warc_digest_sha256(forged_meta_body[:]),
      ),
      ("WARC-Payload-Digest", meta_dig),
      ("Content-Length", forged_meta_body.length().to_string()),
    ],
    forged_meta_body,
  )
  let forged_meta_slice = remote_test_pad_gzip_to_len(
    @codec.encode_record_gz(forged_meta_rec, level=6, auto_digest=false),
    meta_req.range.length().to_int(),
  )
  match meta_sess.supply_replay_range(forged_meta_slice[:]) {
    Err(@pipeline.WaczError(msg)) =>
      assert_true(msg.contains("cryptographic digest mismatch"))
    _ => fail("expected A09-P0-01 fail-closed rejection on metadata `_` branch")
  }
}

///|
test "A09-P1-01: unanchored CDXJ digest=None, HTTP status/MIME forgery, and Revisit header/profile/truncation hardening" {
  let orig_pd = @digest.format_warc_digest_sha256(b"trusted-entity"[:])

  // 1a. Missing CDXJ digest on HTTP Response WITH valid self-signed WARC-Block-Digest + WARC-Payload-Digest -> fail closed
  let http_ok = b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\n\r\ntrusted-entity"
  let no_cdxj_resp_rec = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "response"),
      ("WARC-Record-ID", "<urn:uuid:a09-p1-01-nodig-resp>"),
      ("WARC-Date", "2026-12-08T02:00:00Z"),
      ("WARC-Target-URI", "https://auth.example.org/resp"),
      ("Content-Type", "application/http; msgtype=response"),
      ("WARC-Block-Digest", @digest.format_warc_digest_sha256(http_ok[:])),
      ("WARC-Payload-Digest", orig_pd),
      ("Content-Length", http_ok.length().to_string()),
    ],
    http_ok,
  )
  let no_cdxj_resp_gz = @codec.encode_record_gz(
    no_cdxj_resp_rec,
    auto_digest=false,
  )
  let no_cdxj_resp_wacz = remote_test_make_single_wacz(
    no_cdxj_resp_gz,
    "org,example,auth)/resp 20261208020000 {\"url\":\"https://auth.example.org/resp\",\"mime\":\"text/plain\",\"status\":\"200\",\"length\":\"\{no_cdxj_resp_gz.length().to_string()}\",\"offset\":\"0\",\"filename\":\"data.warc.gz\",\"warc-type\":\"response\"}\n",
  )
  match
    @pipeline.simulate_remote_wacz_replay(
      no_cdxj_resp_wacz[:],
      "https://auth.example.org/resp",
      "20261208020000",
    ) {
    Err(@pipeline.WaczError(msg)) =>
      assert_true(msg.contains("cryptographic digest missing"))
    _ =>
      fail(
        "expected fail-closed rejection when CDXJ digest is absent on Response",
      )
  }

  // 1b. Missing CDXJ digest on Resource WITH valid WARC digests -> fail closed
  let no_cdxj_res_rec = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "resource"),
      ("WARC-Record-ID", "<urn:uuid:a09-p1-01-nodig-res>"),
      ("WARC-Date", "2026-12-08T02:00:10Z"),
      ("WARC-Target-URI", "https://auth.example.org/res"),
      ("Content-Type", "text/plain"),
      ("WARC-Block-Digest", orig_pd),
      ("WARC-Payload-Digest", orig_pd),
      ("Content-Length", "14"),
    ],
    b"trusted-entity",
  )
  let no_cdxj_res_gz = @codec.encode_record_gz(
    no_cdxj_res_rec,
    auto_digest=false,
  )
  let no_cdxj_res_wacz = remote_test_make_single_wacz(
    no_cdxj_res_gz,
    "org,example,auth)/res 20261208020010 {\"url\":\"https://auth.example.org/res\",\"mime\":\"text/plain\",\"length\":\"\{no_cdxj_res_gz.length().to_string()}\",\"offset\":\"0\",\"filename\":\"data.warc.gz\",\"warc-type\":\"resource\"}\n",
  )
  match
    @pipeline.simulate_remote_wacz_replay(
      no_cdxj_res_wacz[:],
      "https://auth.example.org/res",
      "20261208020010",
    ) {
    Err(@pipeline.WaczError(msg)) =>
      assert_true(msg.contains("cryptographic digest missing"))
    _ =>
      fail(
        "expected fail-closed rejection when CDXJ digest is absent on Resource",
      )
  }

  // 1c. Missing CDXJ digest on Revisit WITH valid WARC digests & WARC-Profile -> fail closed
  let rev_hdr = b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\n\r\n"
  let no_cdxj_rev_rec = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "revisit"),
      ("WARC-Record-ID", "<urn:uuid:a09-p1-01-nodig-rev>"),
      ("WARC-Date", "2026-12-08T02:00:20Z"),
      ("WARC-Target-URI", "https://auth.example.org/rev"),
      (
        "WARC-Profile", "http://netpreserve.org/warc/1.1/revisit/identical-payload-digest",
      ),
      ("Content-Type", "application/http; msgtype=response"),
      ("WARC-Block-Digest", @digest.format_warc_digest_sha256(rev_hdr[:])),
      ("WARC-Payload-Digest", orig_pd),
      ("Content-Length", rev_hdr.length().to_string()),
    ],
    rev_hdr,
  )
  let no_cdxj_rev_gz = @codec.encode_record_gz(
    no_cdxj_rev_rec,
    auto_digest=false,
  )
  let no_cdxj_rev_wacz = remote_test_make_single_wacz(
    no_cdxj_rev_gz,
    "org,example,auth)/rev 20261208020020 {\"url\":\"https://auth.example.org/rev\",\"mime\":\"warc/revisit\",\"status\":\"200\",\"length\":\"\{no_cdxj_rev_gz.length().to_string()}\",\"offset\":\"0\",\"filename\":\"data.warc.gz\",\"warc-type\":\"revisit\"}\n",
  )
  match
    @pipeline.simulate_remote_wacz_replay(
      no_cdxj_rev_wacz[:],
      "https://auth.example.org/rev",
      "20261208020020",
    ) {
    Err(@pipeline.WaczError(msg)) =>
      assert_true(msg.contains("cryptographic digest missing"))
    _ =>
      fail(
        "expected fail-closed rejection when CDXJ digest is absent on Revisit",
      )
  }

  // 1d. Missing CDXJ digest on Metadata (`_` branch) WITH valid WARC-Block-Digest -> fail closed
  let meta_body = b"outlink: https://auth.example.org/\r\n"
  let no_cdxj_meta_rec = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "metadata"),
      ("WARC-Record-ID", "<urn:uuid:a09-p1-01-nodig-meta>"),
      ("WARC-Date", "2026-12-08T02:00:30Z"),
      ("WARC-Target-URI", "https://auth.example.org/meta"),
      ("Content-Type", "application/warc-fields"),
      ("WARC-Block-Digest", @digest.format_warc_digest_sha256(meta_body[:])),
      ("Content-Length", meta_body.length().to_string()),
    ],
    meta_body,
  )
  let no_cdxj_meta_gz = @codec.encode_record_gz(
    no_cdxj_meta_rec,
    auto_digest=false,
  )
  let no_cdxj_meta_wacz = remote_test_make_single_wacz(
    no_cdxj_meta_gz,
    "org,example,auth)/meta 20261208020030 {\"url\":\"https://auth.example.org/meta\",\"mime\":\"application/warc-fields\",\"length\":\"\{no_cdxj_meta_gz.length().to_string()}\",\"offset\":\"0\",\"filename\":\"data.warc.gz\",\"warc-type\":\"metadata\"}\n",
  )
  match
    @pipeline.simulate_remote_wacz_replay(
      no_cdxj_meta_wacz[:],
      "https://auth.example.org/meta",
      "20261208020030",
    ) {
    Err(@pipeline.WaczError(msg)) =>
      assert_true(msg.contains("cryptographic digest missing"))
    _ =>
      fail(
        "expected fail-closed rejection when CDXJ digest is absent on Metadata",
      )
  }

  // 2. HTTP status & MIME forgery with AUTHENTIC entity body matching CDXJ digest
  let pad_s = remote_test_repeat_ascii("S", 1200)
  let auth_body_str = "safe-plain-text-" + pad_s
  let auth_http = @utf8.encode(
    "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\n\r\n" + auth_body_str,
  )
  let auth_resp = @codec.build_response(
    record_id="<urn:uuid:a09-p1-01-auth-http>",
    date="2026-12-08T02:05:00Z",
    target_uri="https://bank.example.org/doc",
    auth_http,
  )
  let auth_gz = @codec.encode_record_gz(auth_resp, level=0)
  let auth_recs = @codec.parse_all_gz(auth_gz).unwrap()
  let auth_pkg = @pipeline.package_wacz(auth_recs, auth_gz).unwrap()
  let auth_sess = @pipeline.WaczRemoteSession::new(
    auth_pkg.bytes.length().to_int64(),
  ).unwrap()
  ignore(remote_test_drive_to_index(auth_sess, auth_pkg.bytes).unwrap())

  // 2a. Forged HTTP status 302 with authentic body -> rejected
  let r_status = auth_sess
    .request_replay("https://bank.example.org/doc", "20261208020500")
    .unwrap()
  let target_len = r_status.range.length().to_int()
  let forged_302_http = @utf8.encode(
    "HTTP/1.1 302 Found\r\nLocation: https://evil.invalid/\r\nContent-Type: text/plain\r\n\r\n" +
    auth_body_str,
  )
  let forged_302_rec = @codec.build_response(
    record_id="<urn:uuid:a09-p1-01-302>",
    date="2026-12-08T02:05:00Z",
    target_uri="https://bank.example.org/doc",
    forged_302_http,
  )
  let forged_302_slice = remote_test_pad_gzip_to_len(
    @codec.encode_record_gz(forged_302_rec, level=6),
    target_len,
  )
  match auth_sess.supply_replay_range(forged_302_slice[:]) {
    Err(@pipeline.WaczError(msg)) =>
      assert_true(msg.contains("HTTP status mismatch"))
    _ => fail("expected HTTP status mismatch for forged 302 status")
  }

  // 2b. Forged MIME text/html (CDXJ expects text/plain) with authentic body -> rejected
  ignore(
    auth_sess
    .request_replay("https://bank.example.org/doc", "20261208020500")
    .unwrap(),
  )
  let forged_mime_http = @utf8.encode(
    "HTTP/1.1 200 OK\r\nContent-Type: text/html\r\n\r\n" + auth_body_str,
  )
  let forged_mime_rec = @codec.build_response(
    record_id="<urn:uuid:a09-p1-01-mime>",
    date="2026-12-08T02:05:00Z",
    target_uri="https://bank.example.org/doc",
    forged_mime_http,
  )
  let forged_mime_slice = remote_test_pad_gzip_to_len(
    @codec.encode_record_gz(forged_mime_rec, level=6),
    target_len,
  )
  match auth_sess.supply_replay_range(forged_mime_slice[:]) {
    Err(@pipeline.WaczError(msg)) => assert_true(msg.contains("MIME mismatch"))
    _ => fail("expected MIME mismatch for forged text/html Content-Type")
  }

  // 2c. Stripped BOTH HTTP Content-Type AND WARC Content-Type (echo fallback trap) -> rejected
  ignore(
    auth_sess
    .request_replay("https://bank.example.org/doc", "20261208020500")
    .unwrap(),
  )
  let stripped_http = @utf8.encode("HTTP/1.1 200 OK\r\n\r\n" + auth_body_str)
  let auth_body_bytes = @utf8.encode(auth_body_str)
  let stripped_rec = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "response"),
      ("WARC-Record-ID", "<urn:uuid:a09-p1-01-nomime>"),
      ("WARC-Date", "2026-12-08T02:05:00Z"),
      ("WARC-Target-URI", "https://bank.example.org/doc"),
      ("WARC-Block-Digest", @digest.format_warc_digest_sha256(stripped_http[:])),
      (
        "WARC-Payload-Digest",
        @digest.format_warc_digest_sha256(auth_body_bytes[:]),
      ),
      ("Content-Length", stripped_http.length().to_string()),
    ],
    stripped_http,
  )
  let stripped_slice = remote_test_pad_gzip_to_len(
    @codec.encode_record_gz(stripped_rec, level=6, auto_digest=false),
    target_len,
  )
  match auth_sess.supply_replay_range(stripped_slice[:]) {
    Err(@pipeline.WaczError(msg)) => assert_true(msg.contains("MIME mismatch"))
    _ =>
      fail(
        "expected MIME mismatch when both HTTP and WARC Content-Type are stripped",
      )
  }

  // 2d. Downgraded non-HTTP Response (stripped HTTP status line/headers, WARC Content-Type: text/plain) when CDXJ status=200 -> rejected
  ignore(
    auth_sess
    .request_replay("https://bank.example.org/doc", "20261208020500")
    .unwrap(),
  )
  let non_http_resp_rec = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "response"),
      ("WARC-Record-ID", "<urn:uuid:a09-p1-01-nonhttp>"),
      ("WARC-Date", "2026-12-08T02:05:00Z"),
      ("WARC-Target-URI", "https://bank.example.org/doc"),
      ("Content-Type", "text/plain"),
      (
        "WARC-Block-Digest",
        @digest.format_warc_digest_sha256(auth_body_bytes[:]),
      ),
      (
        "WARC-Payload-Digest",
        @digest.format_warc_digest_sha256(auth_body_bytes[:]),
      ),
      ("Content-Length", auth_body_bytes.length().to_string()),
    ],
    auth_body_bytes,
  )
  let non_http_resp_slice = remote_test_pad_gzip_to_len(
    @codec.encode_record_gz(non_http_resp_rec, level=6, auto_digest=false),
    target_len,
  )
  match auth_sess.supply_replay_range(non_http_resp_slice[:]) {
    Err(@pipeline.WaczError(msg)) =>
      assert_true(msg.contains("HTTP status mismatch"))
    _ => fail("expected HTTP status mismatch for downgraded non-HTTP Response")
  }

  // 3. Revisit hardening
  // 3a. Headers-only empty-body Revisit WITHOUT WARC-Block-Digest -> fail closed
  let rev_nobd_rec = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "revisit"),
      ("WARC-Record-ID", "<urn:uuid:a09-p1-01-rev-nobd>"),
      ("WARC-Date", "2026-12-08T02:10:00Z"),
      ("WARC-Target-URI", "https://auth.example.org/rev-nobd"),
      (
        "WARC-Profile", "http://netpreserve.org/warc/1.1/revisit/identical-payload-digest",
      ),
      ("Content-Type", "application/http; msgtype=response"),
      ("WARC-Payload-Digest", orig_pd),
      ("Content-Length", rev_hdr.length().to_string()),
    ],
    rev_hdr,
  )
  let rev_nobd_gz = @codec.encode_record_gz(rev_nobd_rec, auto_digest=false)
  let rev_nobd_wacz = remote_test_make_single_wacz(
    rev_nobd_gz,
    "org,example,auth)/rev-nobd 20261208021000 {\"url\":\"https://auth.example.org/rev-nobd\",\"mime\":\"warc/revisit\",\"status\":\"200\",\"digest\":\"\{orig_pd}\",\"length\":\"\{rev_nobd_gz.length().to_string()}\",\"offset\":\"0\",\"filename\":\"data.warc.gz\",\"warc-type\":\"revisit\"}\n",
  )
  match
    @pipeline.simulate_remote_wacz_replay(
      rev_nobd_wacz[:],
      "https://auth.example.org/rev-nobd",
      "20261208021000",
    ) {
    Err(@pipeline.WaczError(msg)) =>
      assert_true(msg.contains("WARC-Block-Digest"))
    _ =>
      fail(
        "expected rejection of headers-only revisit missing WARC-Block-Digest",
      )
  }

  // 3b. Headers-only Revisit with self-signed WARC-Block-Digest and forged 302 Location status when CDXJ status=200 -> fail closed
  let rev_302_hdr = b"HTTP/1.1 302 Found\r\nLocation: https://evil.invalid/\r\nContent-Type: text/html\r\n\r\n"
  let rev_302_rec = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "revisit"),
      ("WARC-Record-ID", "<urn:uuid:a09-p1-01-rev-302>"),
      ("WARC-Date", "2026-12-08T02:11:00Z"),
      ("WARC-Target-URI", "https://auth.example.org/rev-302"),
      (
        "WARC-Profile", "http://netpreserve.org/warc/1.1/revisit/identical-payload-digest",
      ),
      ("Content-Type", "application/http; msgtype=response"),
      ("WARC-Block-Digest", @digest.format_warc_digest_sha256(rev_302_hdr[:])),
      ("WARC-Payload-Digest", orig_pd),
      ("Content-Length", rev_302_hdr.length().to_string()),
    ],
    rev_302_hdr,
  )
  let rev_302_gz = @codec.encode_record_gz(rev_302_rec, auto_digest=false)
  let rev_302_wacz = remote_test_make_single_wacz(
    rev_302_gz,
    "org,example,auth)/rev-302 20261208021100 {\"url\":\"https://auth.example.org/rev-302\",\"mime\":\"warc/revisit\",\"status\":\"200\",\"digest\":\"\{orig_pd}\",\"length\":\"\{rev_302_gz.length().to_string()}\",\"offset\":\"0\",\"filename\":\"data.warc.gz\",\"warc-type\":\"revisit\"}\n",
  )
  match
    @pipeline.simulate_remote_wacz_replay(
      rev_302_wacz[:],
      "https://auth.example.org/rev-302",
      "20261208021100",
    ) {
    Err(@pipeline.WaczError(msg)) =>
      assert_true(msg.contains("HTTP status mismatch"))
    _ => fail("expected HTTP status mismatch on forged 302 revisit")
  }

  // 3c. Revisit missing WARC-Profile -> fail closed
  let rev_noprof_rec = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "revisit"),
      ("WARC-Record-ID", "<urn:uuid:a09-p1-01-rev-noprof>"),
      ("WARC-Date", "2026-12-08T02:12:00Z"),
      ("WARC-Target-URI", "https://auth.example.org/rev-noprof"),
      ("Content-Type", "application/http; msgtype=response"),
      ("WARC-Block-Digest", @digest.format_warc_digest_sha256(rev_hdr[:])),
      ("WARC-Payload-Digest", orig_pd),
      ("Content-Length", rev_hdr.length().to_string()),
    ],
    rev_hdr,
  )
  let rev_noprof_gz = @codec.encode_record_gz(rev_noprof_rec, auto_digest=false)
  let rev_noprof_wacz = remote_test_make_single_wacz(
    rev_noprof_gz,
    "org,example,auth)/rev-noprof 20261208021200 {\"url\":\"https://auth.example.org/rev-noprof\",\"mime\":\"warc/revisit\",\"status\":\"200\",\"digest\":\"\{orig_pd}\",\"length\":\"\{rev_noprof_gz.length().to_string()}\",\"offset\":\"0\",\"filename\":\"data.warc.gz\",\"warc-type\":\"revisit\"}\n",
  )
  match
    @pipeline.simulate_remote_wacz_replay(
      rev_noprof_wacz[:],
      "https://auth.example.org/rev-noprof",
      "20261208021200",
    ) {
    Err(@pipeline.WaczError(msg)) => assert_true(msg.contains("WARC-Profile"))
    _ => fail("expected rejection of revisit missing WARC-Profile")
  }

  // 3d. Revisit marked WARC-Truncated: length without payload hash match -> fail closed
  let rev_trunc_rec = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "revisit"),
      ("WARC-Record-ID", "<urn:uuid:a09-p1-01-rev-trunc>"),
      ("WARC-Date", "2026-12-08T02:13:00Z"),
      ("WARC-Target-URI", "https://auth.example.org/rev-trunc"),
      (
        "WARC-Profile", "http://netpreserve.org/warc/1.1/revisit/identical-payload-digest",
      ),
      ("WARC-Truncated", "length"),
      ("Content-Type", "application/http; msgtype=response"),
      ("WARC-Block-Digest", @digest.format_warc_digest_sha256(rev_hdr[:])),
      ("WARC-Payload-Digest", orig_pd),
      ("Content-Length", rev_hdr.length().to_string()),
    ],
    rev_hdr,
  )
  let rev_trunc_gz = @codec.encode_record_gz(rev_trunc_rec, auto_digest=false)
  let rev_trunc_wacz = remote_test_make_single_wacz(
    rev_trunc_gz,
    "org,example,auth)/rev-trunc 20261208021300 {\"url\":\"https://auth.example.org/rev-trunc\",\"mime\":\"warc/revisit\",\"status\":\"200\",\"digest\":\"\{orig_pd}\",\"length\":\"\{rev_trunc_gz.length().to_string()}\",\"offset\":\"0\",\"filename\":\"data.warc.gz\",\"warc-type\":\"revisit\"}\n",
  )
  match
    @pipeline.simulate_remote_wacz_replay(
      rev_trunc_wacz[:],
      "https://auth.example.org/rev-trunc",
      "20261208021300",
    ) {
    Err(@pipeline.WaczError(msg)) =>
      assert_true(msg.contains("cryptographic digest mismatch"))
    _ => fail("expected rejection of truncated revisit record")
  }

  // 3e. Headers-only Revisit with concrete CDXJ mime=text/plain and forged HTTP Content-Type: text/html -> fail closed
  let rev_html_hdr = b"HTTP/1.1 200 OK\r\nContent-Type: text/html\r\n\r\n"
  let rev_mime_rec = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "revisit"),
      ("WARC-Record-ID", "<urn:uuid:a09-p1-01-rev-mime>"),
      ("WARC-Date", "2026-12-08T02:14:00Z"),
      ("WARC-Target-URI", "https://auth.example.org/rev-mime"),
      (
        "WARC-Profile", "http://netpreserve.org/warc/1.1/revisit/identical-payload-digest",
      ),
      ("Content-Type", "application/http; msgtype=response"),
      ("WARC-Block-Digest", @digest.format_warc_digest_sha256(rev_html_hdr[:])),
      ("WARC-Payload-Digest", orig_pd),
      ("Content-Length", rev_html_hdr.length().to_string()),
    ],
    rev_html_hdr,
  )
  let rev_mime_gz = @codec.encode_record_gz(rev_mime_rec, auto_digest=false)
  let rev_mime_wacz = remote_test_make_single_wacz(
    rev_mime_gz,
    "org,example,auth)/rev-mime 20261208021400 {\"url\":\"https://auth.example.org/rev-mime\",\"mime\":\"text/plain\",\"status\":\"200\",\"digest\":\"\{orig_pd}\",\"length\":\"\{rev_mime_gz.length().to_string()}\",\"offset\":\"0\",\"filename\":\"data.warc.gz\",\"warc-type\":\"revisit\"}\n",
  )
  match
    @pipeline.simulate_remote_wacz_replay(
      rev_mime_wacz[:],
      "https://auth.example.org/rev-mime",
      "20261208021400",
    ) {
    Err(@pipeline.WaczError(msg)) => assert_true(msg.contains("MIME mismatch"))
    _ => fail("expected MIME mismatch on revisit with forged Content-Type")
  }
}

///|
test "A09-P1-04: WaczRemoteSession enforces wire-byte caps across LFH probes, extra fields, retries, and tight-budget slack clamping" {
  let resp = @codec.build_response(
    record_id="<urn:uuid:a09-p1-04-base>",
    date="2026-12-08T03:00:00Z",
    target_uri="https://wire.example.org/ok",
    b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\n\r\nok-wire",
  )
  let gz_wire = @codec.encode_record_gz(resp, level=6)
  let pd = @digest.format_warc_digest_sha256(b"ok-wire"[:])
  let cdx_bytes = @utf8.encode(
    "org,example,wire)/ok 20261208030000 {\"url\":\"https://wire.example.org/ok\",\"mime\":\"text/plain\",\"status\":\"200\",\"digest\":\"\{pd}\",\"length\":\"\{gz_wire.length().to_string()}\",\"offset\":\"0\",\"filename\":\"data.warc.gz\",\"warc-type\":\"response\"}\n",
  )
  let pages_bytes = @utf8.encode(
    "{\"format\":\"json-pages-1.0\",\"id\":\"pages\",\"title\":\"All Pages\"}\n",
  )

  // 1. Many archive/ LFH probes exceeding cumulative 4 * max_manifest_bytes BEFORE NeedRanges
  let many_arch_entries : Array[(String, Bytes)] = [
    ("indexes/index.cdx", cdx_bytes),
    ("pages/pages.jsonl", pages_bytes),
  ]
  let many_res : Array[String] = [
    remote_test_resource_json("index.cdx", "indexes/index.cdx", cdx_bytes),
    remote_test_resource_json("pages.jsonl", "pages/pages.jsonl", pages_bytes),
  ]
  let name_pad = remote_test_repeat_ascii("a", 120)
  for i in 0..<25 {
    let fname = "seg_\{i.to_string()}_" + name_pad + ".warc.gz"
    let fpath = "archive/" + fname
    many_arch_entries.push((fpath, gz_wire))
    if i == 0 {
      many_res.push(remote_test_resource_json(fname, fpath, gz_wire))
    }
  }
  let many_dp = @utf8.encode(remote_test_datapackage_json(many_res))
  let many_dd = @utf8.encode(
    "{\"path\":\"datapackage.json\",\"hash\":\"\{remote_test_sha256_uri(many_dp[:])}\"}",
  )
  many_arch_entries.push(("datapackage.json", many_dp))
  many_arch_entries.push(("datapackage-digest.json", many_dd))
  let many_wacz = remote_test_build_zip(many_arch_entries, [])
  let many_limits : @pipeline.RemoteSessionLimits = {
    ..@pipeline.RemoteSessionLimits::default(),
    max_manifest_bytes: 1024L,
  }
  let many_sess = @pipeline.WaczRemoteSession::new(
    many_wacz.length().to_int64(),
    limits=many_limits,
  ).unwrap()
  match many_sess.next_step() {
    @pipeline.NeedRanges(reqs) => {
      let slice = remote_test_slice(many_wacz, reqs[0].range)
      match many_sess.supply_range("tail", reqs[0].range.start, slice) {
        Err(@pipeline.WaczError(msg)) =>
          assert_true(msg.contains("total_manifest_bytes"))
        _ =>
          fail(
            "expected cumulative total_manifest_bytes rejection across many archive/ LFH probes",
          )
      }
      assert_true(
        many_sess.next_step() is @pipeline.Failed(@pipeline.WaczError(_)),
      )
    }
    _ => fail("expected initial tail NeedRanges")
  }

  // 2. Inflated CDFH extra_field_length pushing range.length() > max_manifest_bytes BEFORE NeedRanges
  let base_dp = @utf8.encode(
    remote_test_datapackage_json([
      remote_test_resource_json("data.warc.gz", "archive/data.warc.gz", gz_wire),
      remote_test_resource_json("index.cdx", "indexes/index.cdx", cdx_bytes),
      remote_test_resource_json("pages.jsonl", "pages/pages.jsonl", pages_bytes),
    ]),
  )
  let base_dd = @utf8.encode(
    "{\"path\":\"datapackage.json\",\"hash\":\"\{remote_test_sha256_uri(base_dp[:])}\"}",
  )
  let big_tlv = @buffer.Buffer(capacity=1204)
  remote_test_u16_le(big_tlv, 0x9999)
  remote_test_u16_le(big_tlv, 1200)
  for _ in 0..<1200 {
    big_tlv.write_byte(b'\x00')
  }
  let big_tlv_bytes = big_tlv.to_bytes()
  let inflated_lfh : Map[String, Bytes] = Map([])
  inflated_lfh["pages/pages.jsonl"] = big_tlv_bytes
  let inflated_cd : Map[String, Bytes] = Map([])
  inflated_cd["pages/pages.jsonl"] = big_tlv_bytes
  let inflated_wacz = remote_test_build_zip(
    [
      ("pages/pages.jsonl", pages_bytes),
      ("archive/data.warc.gz", gz_wire),
      ("indexes/index.cdx", cdx_bytes),
      ("datapackage.json", base_dp),
      ("datapackage-digest.json", base_dd),
    ],
    [],
    lfh_extras=inflated_lfh,
    cd_extras=inflated_cd,
  )
  let inflated_limits : @pipeline.RemoteSessionLimits = {
    ..@pipeline.RemoteSessionLimits::default(),
    max_manifest_bytes: 1024L,
  }
  let inflated_sess = @pipeline.WaczRemoteSession::new(
    inflated_wacz.length().to_int64(),
    limits=inflated_limits,
  ).unwrap()
  match inflated_sess.next_step() {
    @pipeline.NeedRanges(reqs) => {
      let slice = remote_test_slice(inflated_wacz, reqs[0].range)
      match inflated_sess.supply_range("tail", reqs[0].range.start, slice) {
        Err(@pipeline.WaczError(msg)) =>
          assert_true(msg.contains("max_manifest_bytes"))
        _ =>
          fail(
            "expected max_manifest_bytes rejection for inflated CDFH extra_field_length",
          )
      }
      assert_true(
        inflated_sess.next_step() is @pipeline.Failed(@pipeline.WaczError(_)),
      )
    }
    _ => fail("expected initial tail NeedRanges")
  }

  // 3a. file: 512-byte LFH extra-field retry pushing cumulative wire bytes > 4 * max_manifest_bytes
  let pad_blob = Bytes::make(480, b'P')
  let file_retry_dp = @utf8.encode(
    remote_test_datapackage_json([
      remote_test_resource_json("data.warc.gz", "archive/data.warc.gz", gz_wire),
      remote_test_resource_json("index.cdx", "indexes/index.cdx", cdx_bytes),
      remote_test_resource_json("pages.jsonl", "pages/pages.jsonl", pages_bytes),
      remote_test_resource_json("pad0.bin", "extra/pad0.bin", pad_blob[:]),
      remote_test_resource_json("pad1.bin", "extra/pad1.bin", pad_blob[:]),
    ]),
  )
  let file_retry_dd = @utf8.encode(
    "{\"path\":\"datapackage.json\",\"hash\":\"\{remote_test_sha256_uri(file_retry_dp[:])}\"}",
  )
  let file_retry_extras : Map[String, Bytes] = Map([])
  file_retry_extras["pages/pages.jsonl"] = Bytes::make(512, b'\x00')
  let file_retry_wacz = remote_test_build_zip(
    [
      ("pages/pages.jsonl", pages_bytes),
      ("extra/pad0.bin", pad_blob),
      ("extra/pad1.bin", pad_blob),
      ("indexes/index.cdx", cdx_bytes),
      ("datapackage.json", file_retry_dp),
      ("datapackage-digest.json", file_retry_dd),
      ("archive/data.warc.gz", gz_wire),
    ],
    [],
    lfh_extras=file_retry_extras,
  )
  // Measure initial planned wire with generous limits, then choose tight max_manifest_bytes so
  // initial NeedRanges fits in 4 * max_manifest_bytes, retry fits in max_manifest_bytes,
  // and initial + retry exceeds 4 * max_manifest_bytes.
  let probe_fr = @pipeline.WaczRemoteSession::new(
    file_retry_wacz.length().to_int64(),
  ).unwrap()
  match probe_fr.next_step() {
    @pipeline.NeedRanges(treqs) =>
      ignore(
        probe_fr
        .supply_range(
          "tail",
          treqs[0].range.start,
          remote_test_slice(file_retry_wacz, treqs[0].range),
        )
        .unwrap(),
      )
    _ => fail("expected tail probe")
  }
  let mut fr_initial_wire = 0L
  let mut fr_max_single = 0L
  match probe_fr.next_step() {
    @pipeline.NeedRanges(mreqs) =>
      for r in mreqs {
        let len = r.range.length()
        fr_initial_wire = fr_initial_wire + len
        if len > fr_max_single {
          fr_max_single = len
        }
      }
    _ => fail("expected AwaitManifests")
  }
  // Choose limit >= max(fr_max_single, retry_len~630) and 4*limit >= fr_initial_wire, yet 4*limit < fr_initial_wire + 600
  let fr_limit_floor = (fr_initial_wire + 3L) / 4L
  let fr_limit = if fr_max_single > fr_limit_floor {
    fr_max_single
  } else {
    fr_limit_floor
  }
  let file_retry_limits : @pipeline.RemoteSessionLimits = {
    ..@pipeline.RemoteSessionLimits::default(),
    max_manifest_bytes: fr_limit,
  }
  let file_retry_sess = @pipeline.WaczRemoteSession::new(
    file_retry_wacz.length().to_int64(),
    limits=file_retry_limits,
  ).unwrap()
  match file_retry_sess.next_step() {
    @pipeline.NeedRanges(treqs) =>
      ignore(
        file_retry_sess
        .supply_range(
          "tail",
          treqs[0].range.start,
          remote_test_slice(file_retry_wacz, treqs[0].range),
        )
        .unwrap(),
      )
    _ => fail("expected tail NeedRanges for file: retry test")
  }
  match file_retry_sess.next_step() {
    @pipeline.NeedRanges(mreqs) => {
      assert_true(remote_test_has_tag(mreqs, "file:pages/pages.jsonl"))
      let mut found = false
      for r in mreqs {
        if r.tag == "file:pages/pages.jsonl" {
          found = true
          match
            file_retry_sess.supply_range(
              r.tag,
              r.range.start,
              remote_test_slice(file_retry_wacz, r.range),
            ) {
            Err(@pipeline.WaczError(msg)) => {
              assert_true(msg.contains("with retry"))
              assert_true(msg.contains("total_manifest_bytes"))
            }
            _ =>
              fail(
                "expected cumulative total_manifest_bytes rejection specifically on file: LFH extra-field retry",
              )
          }
        }
      }
      assert_true(found)
    }
    _ => fail("expected AwaitManifests before file: retry rejection")
  }

  // 3b. lfh: 512-byte LFH extra-field retry pushing cumulative wire bytes > 4 * max_manifest_bytes
  let z64_retry_extra = @buffer.Buffer(capacity=540)
  remote_test_u16_le(z64_retry_extra, 0x0001)
  remote_test_u16_le(z64_retry_extra, 16)
  remote_test_u64_le(z64_retry_extra, gz_wire.length().to_int64())
  remote_test_u64_le(z64_retry_extra, gz_wire.length().to_int64())
  remote_test_u16_le(z64_retry_extra, 0x9999)
  remote_test_u16_le(z64_retry_extra, 512)
  for _ in 0..<512 {
    z64_retry_extra.write_byte(b'\x00')
  }
  let lfh_pad = Bytes::make(900, b'L')
  let lfh_retry_dp = @utf8.encode(
    remote_test_datapackage_json([
      remote_test_resource_json("data.warc.gz", "archive/data.warc.gz", gz_wire),
      remote_test_resource_json("index.cdx", "indexes/index.cdx", cdx_bytes),
      remote_test_resource_json("pages.jsonl", "pages/pages.jsonl", pages_bytes),
      remote_test_resource_json("lpad0.bin", "extra/lpad0.bin", lfh_pad[:]),
      remote_test_resource_json("lpad1.bin", "extra/lpad1.bin", lfh_pad[:]),
      remote_test_resource_json("lpad2.bin", "extra/lpad2.bin", lfh_pad[:]),
      remote_test_resource_json("lpad3.bin", "extra/lpad3.bin", lfh_pad[:]),
    ]),
  )
  let lfh_retry_dd = @utf8.encode(
    "{\"path\":\"datapackage.json\",\"hash\":\"\{remote_test_sha256_uri(lfh_retry_dp[:])}\"}",
  )
  let lfh_retry_wacz = remote_test_build_z64_lfh_wacz(
    gz_wire,
    cdx_bytes,
    pages_bytes,
    lfh_retry_dp,
    lfh_retry_dd,
    z64_retry_extra.to_bytes(),
    extra_entries=[
      ("extra/lpad0.bin", lfh_pad),
      ("extra/lpad1.bin", lfh_pad),
      ("extra/lpad2.bin", lfh_pad),
      ("extra/lpad3.bin", lfh_pad),
    ],
  )
  let probe_lr = @pipeline.WaczRemoteSession::new(
    lfh_retry_wacz.length().to_int64(),
  ).unwrap()
  match probe_lr.next_step() {
    @pipeline.NeedRanges(treqs) =>
      ignore(
        probe_lr
        .supply_range(
          "tail",
          treqs[0].range.start,
          remote_test_slice(lfh_retry_wacz, treqs[0].range),
        )
        .unwrap(),
      )
    _ => fail("expected tail probe for lfh: retry")
  }
  let mut lr_initial_wire = 0L
  let mut lr_max_single = 0L
  let mut lr_req_count = 0
  match probe_lr.next_step() {
    @pipeline.NeedRanges(mreqs) => {
      lr_req_count = mreqs.length()
      for r in mreqs {
        let len = r.range.length()
        lr_initial_wire = lr_initial_wire + len
        if len > lr_max_single {
          lr_max_single = len
        }
      }
    }
    _ => fail("expected AwaitManifests for lfh: retry probe")
  }
  let lr_limit_floor = (lr_initial_wire + 3L) / 4L
  let lr_limit = if lr_max_single > lr_limit_floor {
    lr_max_single
  } else {
    lr_limit_floor
  }
  let lfh_retry_limits : @pipeline.RemoteSessionLimits = {
    ..@pipeline.RemoteSessionLimits::default(),
    max_manifest_bytes: lr_limit,
  }
  let lfh_retry_sess = @pipeline.WaczRemoteSession::new(
    lfh_retry_wacz.length().to_int64(),
    limits=lfh_retry_limits,
  ).unwrap()
  match lfh_retry_sess.next_step() {
    @pipeline.NeedRanges(treqs) =>
      ignore(
        lfh_retry_sess
        .supply_range(
          "tail",
          treqs[0].range.start,
          remote_test_slice(lfh_retry_wacz, treqs[0].range),
        )
        .unwrap(),
      )
    _ => fail("expected tail NeedRanges for lfh: retry test")
  }
  match lfh_retry_sess.next_step() {
    @pipeline.NeedRanges(mreqs) => {
      assert_true(remote_test_has_tag(mreqs, "lfh:archive/data.warc.gz"))
      let mut found = false
      for r in mreqs {
        if r.tag == "lfh:archive/data.warc.gz" {
          found = true
          match
            lfh_retry_sess.supply_range(
              r.tag,
              r.range.start,
              remote_test_slice(lfh_retry_wacz, r.range),
            ) {
            Err(@pipeline.WaczError(msg)) => {
              assert_true(msg.contains("with retry"))
              assert_true(msg.contains("total_manifest_bytes"))
            }
            _ =>
              fail(
                "expected cumulative total_manifest_bytes rejection specifically on lfh: extra-field retry",
              )
          }
        }
      }
      assert_true(found)
    }
    _ => fail("expected AwaitManifests before lfh: retry rejection")
  }

  // 3c. max_manifest_requests strictly bounds initial requests + retry requests
  let req_cap_limits : @pipeline.RemoteSessionLimits = {
    ..@pipeline.RemoteSessionLimits::default(),
    max_manifest_requests: lr_req_count,
  }
  let req_cap_sess = @pipeline.WaczRemoteSession::new(
    lfh_retry_wacz.length().to_int64(),
    limits=req_cap_limits,
  ).unwrap()
  match req_cap_sess.next_step() {
    @pipeline.NeedRanges(treqs) =>
      ignore(
        req_cap_sess
        .supply_range(
          "tail",
          treqs[0].range.start,
          remote_test_slice(lfh_retry_wacz, treqs[0].range),
        )
        .unwrap(),
      )
    _ => fail("expected tail NeedRanges for request cap test")
  }
  match req_cap_sess.next_step() {
    @pipeline.NeedRanges(mreqs) => {
      let mut found = false
      for r in mreqs {
        if r.tag == "lfh:archive/data.warc.gz" {
          found = true
          match
            req_cap_sess.supply_range(
              r.tag,
              r.range.start,
              remote_test_slice(lfh_retry_wacz, r.range),
            ) {
            Err(@pipeline.WaczError(msg)) => {
              assert_true(msg.contains("with retry"))
              assert_true(msg.contains("max_manifest_requests"))
            }
            _ =>
              fail(
                "expected max_manifest_requests rejection on lfh: extra-field retry",
              )
          }
        }
      }
      assert_true(found)
    }
    _ => fail("expected AwaitManifests before retry request-cap rejection")
  }

  // 4. Positive control: tight-budget archive succeeds via clamped lfh_extra_slack
  let tight_wacz = remote_test_build_zip(
    [
      ("archive/data.warc.gz", gz_wire),
      ("indexes/index.cdx", cdx_bytes),
      ("pages/pages.jsonl", pages_bytes),
      ("datapackage.json", base_dp),
      ("datapackage-digest.json", base_dd),
    ],
    [],
  )
  // Set max_manifest_bytes tightly to base_dp wire size + 16 (< base_dp + 256 default slack)
  let tight_limit = 30L +
    @utf8.encode("datapackage.json").length().to_int64() +
    base_dp.length().to_int64() +
    16L
  let tight_limits : @pipeline.RemoteSessionLimits = {
    ..@pipeline.RemoteSessionLimits::default(),
    max_manifest_bytes: tight_limit,
  }
  let (_, tight_replay, tight_log) = @pipeline.simulate_remote_wacz_replay(
    tight_wacz[:],
    "https://wire.example.org/ok",
    "20261208030000",
    limits=tight_limits,
  ).unwrap()
  assert_eq(tight_replay.body_text, "ok-wire")
  let mut manifest_wire_sum = 0L
  for req in tight_log {
    if req.tag.has_prefix("file:") || req.tag.has_prefix("lfh:") {
      assert_true(req.range.length() <= tight_limit)
      manifest_wire_sum = manifest_wire_sum + req.range.length()
    }
  }
  assert_true(manifest_wire_sum <= tight_limit * 4L)
}

///|
test "remote replay accepts plain WARC CDXJ length excluding trailing CRLFCRLF" {
  let resp = @codec.build_response(
    record_id="<urn:uuid:remote-plain-1>",
    date="2026-12-04T01:00:00Z",
    target_uri="http://example.org/plain",
    b"HTTP/1.1 200 OK\r\nContent-Type: text/html\r\n\r\n<html><body>Plain WARC replay</body></html>",
  )
  let wire = @codec.encode_all([resp])
  let recs = @codec.parse_all(wire).unwrap()
  let r0 = recs[0]
  let pd = r0.header.payload_digest().unwrap()
  let cdxj = "org,example)/plain 20261204010000 {\"url\":\"http://example.org/plain\",\"mime\":\"text/html\",\"status\":\"200\",\"digest\":\"" +
    pd +
    "\",\"length\":\"" +
    (r0.record_length - 4L).to_string() +
    "\",\"offset\":\"" +
    r0.offset.to_string() +
    "\",\"filename\":\"plain.warc\"}\n"
  let cdx_bytes = @utf8.encode(cdxj)
  let pages = "{\"format\":\"json-pages-1.0\",\"id\":\"pages\",\"title\":\"All Pages\"}\n{\"url\":\"http://example.org/plain\",\"ts\":\"2026-12-04T01:00:00Z\"}\n"
  let pages_bytes = @utf8.encode(pages)
  let dp = remote_test_datapackage_json([
    remote_test_resource_json("plain.warc", "archive/plain.warc", wire),
    remote_test_resource_json("index.cdx", "indexes/index.cdx", cdx_bytes),
    remote_test_resource_json("pages.jsonl", "pages/pages.jsonl", pages_bytes),
  ])
  let dp_bytes = @utf8.encode(dp)
  let dd = "{\"path\":\"datapackage.json\",\"hash\":\"" +
    remote_test_sha256_uri(dp_bytes) +
    "\"}"
  let wacz = remote_test_build_zip(
    [
      ("archive/plain.warc", wire),
      ("indexes/index.cdx", cdx_bytes),
      ("pages/pages.jsonl", pages_bytes),
      ("datapackage.json", dp_bytes),
      ("datapackage-digest.json", @utf8.encode(dd)),
    ],
    [],
  )
  let (index, replay, _log) = @pipeline.simulate_remote_wacz_replay(
    wacz, "http://example.org/plain", "20261204010000",
  ).unwrap()
  assert_eq(index.cdxj_entries.length(), 1)
  assert_eq(replay.http_status, Some(200))
  assert_true(replay.body_text.contains("Plain WARC replay"))
}

///|
test "remote replay accepts known raw-chunked WARC-Payload-Digest producer quirk" {
  let raw_body = b"5\r\nhello\r\n0\r\n\r\n"
  let payload = b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nTransfer-Encoding: chunked\r\n\r\n" +
    raw_body
  let fields : Array[(String, String)] = [
    ("WARC-Type", "response"),
    ("WARC-Record-ID", "<urn:uuid:remote-raw-chunked-1>"),
    ("WARC-Date", "2026-12-04T02:00:00Z"),
    ("WARC-Target-URI", "http://example.org/chunked"),
    ("Content-Type", "application/http; msgtype=response"),
    ("Content-Length", payload.length().to_string()),
    ("WARC-Block-Digest", @digest.format_warc_digest_sha1(payload)),
    ("WARC-Payload-Digest", @digest.format_warc_digest_sha1(raw_body)),
  ]
  let rec = @codec.make_record(@header.Warc1_1, fields, payload)
  let wire = @codec.encode_all([rec], auto_digest=false)
  let recs = @codec.parse_all(wire).unwrap()
  let r0 = recs[0]
  let cdxj = "org,example)/chunked 20261204020000 {\"url\":\"http://example.org/chunked\",\"mime\":\"text/plain\",\"status\":\"200\",\"digest\":\"" +
    @digest.format_warc_digest_sha1(raw_body) +
    "\",\"length\":\"" +
    (r0.record_length - 4L).to_string() +
    "\",\"offset\":\"" +
    r0.offset.to_string() +
    "\",\"filename\":\"chunked.warc\"}\n"
  let cdx_bytes = @utf8.encode(cdxj)
  let pages = "{\"format\":\"json-pages-1.0\",\"id\":\"pages\",\"title\":\"All Pages\"}\n{\"url\":\"http://example.org/chunked\",\"ts\":\"2026-12-04T02:00:00Z\"}\n"
  let pages_bytes = @utf8.encode(pages)
  let dp = remote_test_datapackage_json([
    remote_test_resource_json("chunked.warc", "archive/chunked.warc", wire),
    remote_test_resource_json("index.cdx", "indexes/index.cdx", cdx_bytes),
    remote_test_resource_json("pages.jsonl", "pages/pages.jsonl", pages_bytes),
  ])
  let dp_bytes = @utf8.encode(dp)
  let dd = "{\"path\":\"datapackage.json\",\"hash\":\"" +
    remote_test_sha256_uri(dp_bytes) +
    "\"}"
  let wacz = remote_test_build_zip(
    [
      ("archive/chunked.warc", wire),
      ("indexes/index.cdx", cdx_bytes),
      ("pages/pages.jsonl", pages_bytes),
      ("datapackage.json", dp_bytes),
      ("datapackage-digest.json", @utf8.encode(dd)),
    ],
    [],
  )
  let (index, replay, _log) = @pipeline.simulate_remote_wacz_replay(
    wacz, "http://example.org/chunked", "20261204020000",
  ).unwrap()
  assert_eq(index.cdxj_entries.length(), 1)
  assert_eq(replay.http_status, Some(200))
  assert_eq(replay.body_text, "hello")
}

///|
test "remote replay accepts stale HTTP Content-Length when WARC payload digest matches raw body" {
  let full_body = b"<html><body>ArchiveWeb.page stale content-length body</body></html>"
  let payload = b"HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: 5\r\n\r\n" +
    full_body
  let fields : Array[(String, String)] = [
    ("WARC-Type", "response"),
    ("WARC-Record-ID", "<urn:uuid:remote-stale-cl-1>"),
    ("WARC-Date", "2026-12-04T03:00:00Z"),
    ("WARC-Target-URI", "http://example.org/stale-cl"),
    ("Content-Type", "application/http; msgtype=response"),
    ("Content-Length", payload.length().to_string()),
    ("WARC-Block-Digest", @digest.format_warc_digest_sha1(payload)),
    ("WARC-Payload-Digest", @digest.format_warc_digest_sha1(full_body)),
  ]
  let rec = @codec.make_record(@header.Warc1_1, fields, payload)
  let wire = @codec.encode_all([rec], auto_digest=false)
  let recs = @codec.parse_all(wire).unwrap()
  let r0 = recs[0]
  let cdxj = "org,example)/stale-cl 20261204030000 {\"url\":\"http://example.org/stale-cl\",\"mime\":\"text/html\",\"status\":\"200\",\"digest\":\"" +
    @digest.format_warc_digest_sha1(full_body) +
    "\",\"length\":\"" +
    (r0.record_length - 4L).to_string() +
    "\",\"offset\":\"" +
    r0.offset.to_string() +
    "\",\"filename\":\"stale-cl.warc\"}\n"
  let cdx_bytes = @utf8.encode(cdxj)
  let pages = "{\"format\":\"json-pages-1.0\",\"id\":\"pages\",\"title\":\"All Pages\"}\n{\"url\":\"http://example.org/stale-cl\",\"ts\":\"2026-12-04T03:00:00Z\"}\n"
  let pages_bytes = @utf8.encode(pages)
  let dp = remote_test_datapackage_json([
    remote_test_resource_json("stale-cl.warc", "archive/stale-cl.warc", wire),
    remote_test_resource_json("index.cdx", "indexes/index.cdx", cdx_bytes),
    remote_test_resource_json("pages.jsonl", "pages/pages.jsonl", pages_bytes),
  ])
  let dp_bytes = @utf8.encode(dp)
  let dd = "{\"path\":\"datapackage.json\",\"hash\":\"" +
    remote_test_sha256_uri(dp_bytes) +
    "\"}"
  let wacz = remote_test_build_zip(
    [
      ("archive/stale-cl.warc", wire),
      ("indexes/index.cdx", cdx_bytes),
      ("pages/pages.jsonl", pages_bytes),
      ("datapackage.json", dp_bytes),
      ("datapackage-digest.json", @utf8.encode(dd)),
    ],
    [],
  )
  let (index, replay, _log) = @pipeline.simulate_remote_wacz_replay(
    wacz, "http://example.org/stale-cl", "20261204030000",
  ).unwrap()
  assert_eq(index.cdxj_entries.length(), 1)
  assert_eq(replay.http_status, Some(200))
  assert_eq(
    replay.body_text,
    "<html><body>ArchiveWeb.page stale content-length body</body></html>",
  )
}
