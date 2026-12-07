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

  // 2. Truncated HTTP response with valid Base64 sha512 digest replays cleanly when header digest matches CDXJ
  let trunc_http = b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nTransfer-Encoding: chunked\r\n\r\n20\r\npartial"
  let s512_dig = "sha512:z4PhNX7vuL3xVChQ1m2AB9Yg5AULVxXcg/SpIdNs6c5H0NE8XYXysP+DGNKHfuwvY7kxvUdBeoGlODJ6+SfaPg=="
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
      ("WARC-Payload-Digest", s512_dig),
      ("Content-Length", trunc_http.length().to_string()),
    ],
    trunc_http,
  )
  let t_gz = @codec.encode_record_gz(trunc_rec, auto_digest=false)
  let t_cdx = @utf8.encode(
    "org,example)/cut.txt 20261204110500 {\"url\":\"https://example.org/cut.txt\",\"mime\":\"text/plain\",\"status\":\"200\",\"digest\":\"\{s512_dig}\",\"length\":\"\{t_gz.length().to_string()}\",\"offset\":\"0\",\"filename\":\"cut.warc.gz\",\"warc-type\":\"response\"}\n",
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
  let (_t_idx, t_replay, _t_log) = @pipeline.simulate_remote_wacz_replay(
    t_wacz[:],
    "https://example.org/cut.txt",
    "20261204110500",
  ).unwrap()
  assert_eq(t_replay.http_status, Some(200))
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
) -> Bytes {
  let entries : Array[(String, Bytes)] = [
    ("archive/data.warc.gz", gz_wire),
    ("indexes/index.cdx", cdx_bytes),
    ("pages/pages.jsonl", pages_bytes),
    ("datapackage.json", dp_bytes),
    ("datapackage-digest.json", dd_bytes),
  ]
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
