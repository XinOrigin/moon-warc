///|
fn remote_prop_next(state : UInt64) -> UInt64 {
  state * 6364136223846793005UL + 1442695040888963407UL
}

///|
fn remote_prop_pick(st : Array[UInt64], n : Int32) -> Int32 {
  if n <= 0 {
    0
  } else {
    st[0] = remote_prop_next(st[0])
    ((st[0] >> 33) & 0x7fffffffUL).to_int() % n
  }
}

///|
fn remote_prop_lower(s : String) -> String {
  let sb = StringBuilder()
  for ch in s {
    let c = ch.to_int()
    if c >= 65 && c <= 90 {
      sb.write_char((c + 32).to_char().unwrap())
    } else {
      sb.write_char(ch)
    }
  }
  sb.to_string()
}

///|
fn remote_prop_upper(s : String) -> String {
  let sb = StringBuilder()
  for ch in s {
    let c = ch.to_int()
    if c >= 97 && c <= 122 {
      sb.write_char((c - 32).to_char().unwrap())
    } else {
      sb.write_char(ch)
    }
  }
  sb.to_string()
}

///|
fn remote_prop_upper_host(url : String) -> String {
  match url.split_once("://") {
    Some((scheme, rest)) =>
      match rest.split_once("/") {
        Some((host, path)) =>
          scheme.to_owned() +
          "://" +
          remote_prop_upper(host.to_owned()) +
          "/" +
          path.to_owned()
        None => scheme.to_owned() + "://" + remote_prop_upper(rest.to_owned())
      }
    None => url
  }
}

///|
fn remote_prop_epoch(raw : String) -> Int64? {
  let s = raw.trim().to_owned()
  let mut all_digits = s.length() >= 14 && s.length() <= 17
  if all_digits {
    for i in 0..<s.length() {
      let c = s[i].to_int()
      if c < 48 || c > 57 {
        all_digits = false
        break
      }
    }
  }
  let base = if all_digits {
    s[0:14].to_owned()
  } else {
    match @header.WarcDate::parse(s) {
      Ok(d) => d.to_cdxj_timestamp()
      Err(_) => return None
    }
  }
  let wd = match @header.WarcDate::parse_cdxj_timestamp(base) {
    Ok(v) => v
    Err(_) => return None
  }
  let y = if wd.month <= 2 {
    (wd.year - 1).to_int64()
  } else {
    wd.year.to_int64()
  }
  let era = if y >= 0L { y / 400L } else { (y - 399L) / 400L }
  let yoe = y - era * 400L
  let adj_m = wd.month + (if wd.month > 2 { -3 } else { 9 })
  let doy = (153L * adj_m.to_int64() + 2L) / 5L + wd.day.to_int64() - 1L
  let doe = yoe * 365L + yoe / 4L - yoe / 100L + doy
  let days = era * 146097L + doe - 719468L
  Some(
    days * 86400L +
    wd.hour.to_int64() * 3600L +
    wd.minute.to_int64() * 60L +
    wd.second.to_int64(),
  )
}

///|
struct RemotePropCapture {
  url : String
  surt : String
  ts : String
  expected_body : Bytes
  status : Int32?
  mime : String
  warc_type : String
  filename : String
  offset : Int64
  length : Int64
  digest : String
}

///|
fn remote_prop_make_response_record(
  id : String,
  date : String,
  url : String,
  status : Int32,
  mime : String,
  body : Bytes,
  content_encoding~ : String = "",
  location~ : String = "",
) -> @codec.WarcRecord {
  let reason = match status {
    200 => "OK"
    204 => "No Content"
    302 => "Found"
    404 => "Not Found"
    _ => "Status"
  }
  let mut head = "HTTP/1.1 " +
    status.to_string() +
    " " +
    reason +
    "\r\nContent-Type: " +
    mime +
    "\r\n"
  if !content_encoding.is_empty() {
    head = head + "Content-Encoding: " + content_encoding + "\r\n"
  }
  if !location.is_empty() {
    head = head + "Location: " + location + "\r\n"
  }
  head = head + "Content-Length: " + body.length().to_string() + "\r\n\r\n"
  @codec.build_response(
    record_id=id,
    date~,
    target_uri=url,
    @utf8.encode(head) + body,
  )
}

///|
fn remote_prop_cdxj_line(cap : RemotePropCapture) -> String {
  let sb = StringBuilder()
  sb.write_string(
    cap.surt +
    " " +
    cap.ts +
    " {\"url\":\"" +
    cap.url +
    "\",\"mime\":\"" +
    cap.mime +
    "\"",
  )
  match cap.status {
    Some(st) => sb.write_string(",\"status\":" + st.to_string())
    None => ()
  }
  sb.write_string(
    ",\"digest\":\"" +
    cap.digest +
    "\",\"length\":" +
    cap.length.to_string() +
    ",\"offset\":" +
    cap.offset.to_string() +
    ",\"filename\":\"" +
    cap.filename +
    "\",\"warc-type\":\"" +
    cap.warc_type +
    "\"}\n",
  )
  sb.to_string()
}

///|
fn remote_prop_compare_capture(
  a : RemotePropCapture,
  b : RemotePropCapture,
) -> Int32 {
  let cs = a.surt.lexical_compare(b.surt)
  if cs != 0 {
    return cs
  }
  let ct = a.ts.lexical_compare(b.ts)
  if ct != 0 {
    return ct
  }
  let co = a.offset.compare(b.offset)
  if co != 0 {
    return co
  }
  let cw = a.warc_type.lexical_compare(b.warc_type)
  if cw != 0 {
    return cw
  }
  let cu = a.url.lexical_compare(b.url)
  if cu != 0 {
    return cu
  }
  a.digest.lexical_compare(b.digest)
}

///|
fn remote_prop_expected_closest(
  captures : Array[RemotePropCapture],
  query_url : String,
  query_ts : String,
) -> RemotePropCapture? {
  let query_surt = match @surt.to_surt(query_url) {
    Ok(s) => Some(s)
    Err(_) => None
  }
  let matches : Array[RemotePropCapture] = []
  match query_surt {
    Some(qs) =>
      for cap in captures {
        if cap.surt == qs {
          matches.push(cap)
        }
      }
    None => ()
  }
  if matches.is_empty() {
    for cap in captures {
      if cap.url == query_url {
        matches.push(cap)
      }
    }
  }
  if matches.is_empty() {
    for cap in captures {
      if @surt.uris_equivalent(cap.url, query_url) {
        matches.push(cap)
      }
    }
  }
  if matches.is_empty() {
    let lower = remote_prop_lower(query_url)
    for cap in captures {
      if remote_prop_lower(cap.url) == lower {
        matches.push(cap)
      }
    }
  }
  if matches.is_empty() {
    return None
  }
  matches.sort_by(remote_prop_compare_capture)
  let target_sec = match remote_prop_epoch(query_ts) {
    Some(v) => v
    None => return Some(matches[0])
  }
  let mut best = matches[0]
  let mut best_diff = match remote_prop_epoch(best.ts) {
    Some(v) => (v - target_sec).abs()
    None => 9223372036854775807L
  }
  for i in 1..<matches.length() {
    let cand = matches[i]
    let diff = match remote_prop_epoch(cand.ts) {
      Some(v) => (v - target_sec).abs()
      None => 9223372036854775807L
    }
    if diff < best_diff {
      best = cand
      best_diff = diff
    }
  }
  Some(best)
}

///|
fn remote_prop_build_wacz(
  st : Array[UInt64],
) -> (Bytes, Array[RemotePropCapture]) {
  let url_count = remote_prop_pick(st, 4) + 1
  let archive_gz = remote_prop_pick(st, 2) == 0
  let archive_path = if archive_gz {
    "archive/data.warc.gz"
  } else {
    "archive/data.warc"
  }
  let filename = if archive_gz { "data.warc.gz" } else { "data.warc" }
  let ts_pool : Array[(String, String)] = [
    ("2026-01-01T00:00:00Z", "20260101000000000"),
    ("2026-01-01T00:00:01Z", "20260101000001000"),
    ("2026-01-01T00:00:02Z", "20260101000002000"),
    ("2026-01-02T12:34:56Z", "20260102123456000"),
    ("2026-02-28T23:59:59Z", "20260228235959000"),
    ("2026-03-01T00:00:00Z", "20260301000000000"),
    ("2026-12-31T23:59:59Z", "20261231235959000"),
    ("2027-01-01T00:00:00Z", "20270101000000000"),
  ]
  let captures : Array[RemotePropCapture] = []
  let archive_buf = @buffer.Buffer()
  let cdx_sb = StringBuilder()
  let mut offset = 0L
  for u in 0..<url_count {
    let url = "https://site" + u.to_string() + ".example.org/page"
    let surt = @surt.to_surt(url).unwrap()
    let cap_count = remote_prop_pick(st, 4) + 1
    let used : Array[Int32] = []
    for c in 0..<cap_count {
      let mut ts_idx = remote_prop_pick(st, ts_pool.length())
      while used.contains(ts_idx) {
        ts_idx = (ts_idx + 1) % ts_pool.length()
      }
      used.push(ts_idx)
      let (date, ts) = ts_pool[ts_idx]
      let kind = remote_prop_pick(st, 7)
      let marker = "CAP_" + u.to_string() + "_" + c.to_string() + "_MARKER"
      let marker_bytes = @utf8.encode(marker)
      let mut warc_type = "response"
      let mut status : Int32? = Some(200)
      let mut mime = "text/html"
      let mut stored_body = marker_bytes
      let mut expected_body = marker_bytes
      let mut content_encoding = ""
      let mut location = ""
      let mut rec : @codec.WarcRecord = @codec.build_resource(
        record_id="<urn:uuid:prop-" + u.to_string() + "-" + c.to_string() + ">",
        date~,
        target_uri=url,
        content_type="application/octet-stream",
        marker_bytes,
      )
      if kind == 0 {
        rec = remote_prop_make_response_record(
          "<urn:uuid:prop-" + u.to_string() + "-" + c.to_string() + ">",
          date,
          url,
          200,
          "text/html",
          marker_bytes,
        )
      } else if kind == 1 {
        mime = "text/plain"
        rec = remote_prop_make_response_record(
          "<urn:uuid:prop-" + u.to_string() + "-" + c.to_string() + ">",
          date,
          url,
          200,
          "text/plain",
          marker_bytes,
        )
      } else if kind == 2 {
        status = Some(404)
        mime = "text/plain"
        rec = remote_prop_make_response_record(
          "<urn:uuid:prop-" + u.to_string() + "-" + c.to_string() + ">",
          date,
          url,
          404,
          "text/plain",
          marker_bytes,
        )
      } else if kind == 3 {
        status = Some(302)
        mime = "text/html"
        location = "https://site" + u.to_string() + ".example.org/next"
        rec = remote_prop_make_response_record(
          "<urn:uuid:prop-" + u.to_string() + "-" + c.to_string() + ">",
          date,
          url,
          302,
          "text/html",
          marker_bytes,
          location~,
        )
      } else if kind == 4 {
        warc_type = "resource"
        status = None
        mime = "application/octet-stream"
        rec = @codec.build_resource(
          record_id="<urn:uuid:prop-" +
            u.to_string() +
            "-" +
            c.to_string() +
            ">",
          date~,
          target_uri=url,
          content_type=mime,
          marker_bytes,
        )
      } else if kind == 5 {
        mime = "text/html"
        content_encoding = "gzip"
        stored_body = @gzip.compress(marker_bytes, level=6)
        expected_body = marker_bytes
        rec = remote_prop_make_response_record(
          "<urn:uuid:prop-" + u.to_string() + "-" + c.to_string() + ">",
          date,
          url,
          200,
          "text/html",
          stored_body,
          content_encoding~,
        )
      } else {
        status = Some(204)
        mime = "text/plain"
        stored_body = b""
        expected_body = b""
        rec = remote_prop_make_response_record(
          "<urn:uuid:prop-" + u.to_string() + "-" + c.to_string() + ">",
          date,
          url,
          204,
          "text/plain",
          b"",
        )
      }
      let wire = if archive_gz {
        @codec.encode_record_gz(rec, level=6)
      } else {
        @codec.encode_record(rec, auto_digest=true)
      }
      let digest = "sha-256:" + @digest.hex_encode(@digest.sha256(stored_body))
      let cap : RemotePropCapture = {
        url,
        surt,
        ts,
        expected_body,
        status,
        mime,
        warc_type,
        filename,
        offset,
        length: wire.length().to_int64(),
        digest,
      }
      captures.push(cap)
      cdx_sb.write_string(remote_prop_cdxj_line(cap))
      archive_buf.write_bytesview(wire[:])
      offset = offset + wire.length().to_int64()
    }
  }
  let wacz = remote_fuzz_make_wacz(
    archive_path,
    archive_buf.to_bytes(),
    cdx_sb.to_string(),
  )
  (wacz, captures)
}

///|
fn remote_prop_find_entry(
  entries : Array[@cdxj.CdxjEntry],
  cap : RemotePropCapture,
) -> @cdxj.CdxjEntry raise {
  for e in entries {
    if e.surt == cap.surt &&
      e.timestamp == cap.ts &&
      e.offset == cap.offset &&
      e.length == cap.length &&
      e.filename == cap.filename {
      return e
    }
  }
  fail("missing CDXJ entry for capture \{cap.url} \{cap.ts}")
}

///|
test "remote property: random multi-capture WACZ closest/prefix/replay parity" {
  let st : Array[UInt64] = [0x0badf00dcafebabeUL]
  for case_idx in 0..<6 {
    let (wacz, captures) = remote_prop_build_wacz(st)
    let total = wacz.length().to_int64()
    let tail_bytes = if case_idx % 2 == 0 { 64L } else { 65664L }
    let session = @pipeline.WaczRemoteSession::new(total, tail_bytes~).unwrap()
    let idx = match remote_test_drive_to_index(session, wacz) {
      Ok(v) => v
      Err(e) =>
        fail("index drive failed case=\{case_idx}: \{Debug::to_repr(e)}")
    }
    assert_eq(idx.entry_count, 5)
    assert_eq(idx.cdxj_entries.length(), captures.length())
    assert_eq(idx.archive_paths.length(), 1)
    assert_eq(idx.index_paths.length(), 1)
    let init_stats = session.stats()
    assert_true(init_stats.request_count >= init_stats.round_trips)
    assert_true(init_stats.fetched_bytes >= 0L)
    assert_true(
      init_stats.bandwidth_saved_pct >= 0.0 &&
      init_stats.bandwidth_saved_pct <= 100.0,
    )
    // lookup_prefix parity
    let prefixes : Array[String] = [
      "", "org,example", "org,example,site0", "https://unknown.example/",
    ]
    for cap in captures {
      prefixes.push(cap.surt)
      prefixes.push(cap.url)
    }
    for prefix in prefixes {
      let got = session.lookup_prefix(prefix)
      let expected : Array[@cdxj.CdxjEntry] = []
      let clean = prefix.trim().to_owned()
      if clean.is_empty() {
        for e in idx.cdxj_entries {
          expected.push(e)
        }
      } else {
        let lower = remote_prop_lower(clean)
        if lower.has_prefix("http://") ||
          lower.has_prefix("https://") ||
          lower.has_prefix("ftp://") {
          let surt_prefix = match @surt.to_surt(clean) {
            Ok(s) => Some(s)
            Err(_) => None
          }
          let surt_hits : Array[@cdxj.CdxjEntry] = []
          match surt_prefix {
            Some(sp) =>
              for e in idx.cdxj_entries {
                if e.surt.has_prefix(sp) {
                  surt_hits.push(e)
                }
              }
            None => ()
          }
          if !surt_hits.is_empty() {
            for e in surt_hits {
              expected.push(e)
            }
          } else {
            for e in idx.cdxj_entries {
              if remote_prop_lower(e.url).has_prefix(lower) {
                expected.push(e)
              }
            }
          }
        } else {
          for e in idx.cdxj_entries {
            if e.surt.has_prefix(clean) {
              expected.push(e)
            }
          }
        }
      }
      assert_eq(got.length(), expected.length())
      for i in 0..<expected.length() {
        assert_eq(got[i], expected[i])
      }
    }
    // closest capture parity and replay
    let query_ts_pool : Array[String] = [
      "2025-01-01T00:00:00Z", "2026-01-01T00:00:00Z", "20260101000000", "2026-01-01T00:00:01Z",
      "20260102000000000", "2026-06-01T00:00:00Z", "2027-06-01T00:00:00Z", "2028-01-01T00:00:00Z",
      "not-a-date",
    ]
    let mut replay_count = 0
    let mut replay_bytes = 0L
    for cap in captures {
      let query_urls : Array[String] = [
        cap.url,
        remote_prop_upper_host(cap.url),
      ]
      for qurl in query_urls {
        for qts in query_ts_pool {
          let expected = match
            remote_prop_expected_closest(captures, qurl, qts) {
            Some(c) => c
            None => fail("expected closest capture missing")
          }
          let got = match session.lookup_closest(qurl, qts) {
            Some(e) => e
            None => fail("lookup_closest returned None")
          }
          assert_eq(got.surt, expected.surt)
          assert_eq(got.timestamp, expected.ts)
          assert_eq(got.url, expected.url)
          assert_eq(got.offset, expected.offset)
          assert_eq(got.length, expected.length)
          assert_eq(got.filename, expected.filename)
          assert_eq(got.warc_type, expected.warc_type)
          assert_eq(got.status, expected.status)
          assert_eq(got.mime, Some(expected.mime))
          assert_eq(got.digest, Some(expected.digest))
        }
      }
      let req = match session.request_replay(cap.url, cap.ts) {
        Ok(r) => r
        Err(e) =>
          fail(
            "request_replay failed case=\{case_idx} url=\{cap.url}: \{Debug::to_repr(e)}",
          )
      }
      assert_eq(req.range.length(), cap.length)
      let slice = remote_test_slice(wacz, req.range)
      let replay = match session.supply_replay_range(slice) {
        Ok(r) => r
        Err(e) =>
          fail(
            "supply_replay_range failed case=\{case_idx} url=\{cap.url}: \{Debug::to_repr(e)}",
          )
      }
      assert_eq(replay.cdxj_entry.timestamp, cap.ts)
      assert_eq(replay.body_bytes, cap.expected_body)
      assert_eq(replay.http_status, cap.status)
      assert_eq(replay.mime, Some(cap.mime))
      replay_count = replay_count + 1
      replay_bytes = replay_bytes + cap.length
    }
    let after_stats = session.stats()
    assert_eq(
      after_stats.request_count,
      init_stats.request_count + replay_count,
    )
    assert_eq(after_stats.round_trips, init_stats.round_trips + replay_count)
    assert_eq(
      after_stats.fetched_bytes,
      init_stats.fetched_bytes + replay_bytes,
    )
    assert_true(
      after_stats.bandwidth_saved_pct >= 0.0 &&
      after_stats.bandwidth_saved_pct <= 100.0,
    )
    // request_replay_entry for every capture and forged entry rejection
    for cap in captures {
      let entry = remote_prop_find_entry(idx.cdxj_entries, cap)
      let req = match session.request_replay_entry(entry) {
        Ok(r) => r
        Err(e) =>
          fail(
            "request_replay_entry failed case=\{case_idx}: \{Debug::to_repr(e)}",
          )
      }
      let slice = remote_test_slice(wacz, req.range)
      let replay = session.supply_replay_range(slice).unwrap()
      assert_eq(replay.cdxj_entry, entry)
      assert_eq(replay.body_bytes, cap.expected_body)
      let bad_offset : @cdxj.CdxjEntry = { ..entry, offset: entry.offset + 1L, }
      assert_true(
        session.request_replay_entry(bad_offset) is Err(@pipeline.WaczError(_)),
      )
      let bad_length : @cdxj.CdxjEntry = { ..entry, length: entry.length + 1L, }
      assert_true(
        session.request_replay_entry(bad_length) is Err(@pipeline.WaczError(_)),
      )
      let bad_file : @cdxj.CdxjEntry = { ..entry, filename: "other.warc", }
      assert_true(
        session.request_replay_entry(bad_file) is Err(@pipeline.WaczError(_)),
      )
      let bad_ts : @cdxj.CdxjEntry = { ..entry, timestamp: "19990101000000", }
      assert_true(
        session.request_replay_entry(bad_ts) is Err(@pipeline.WaczError(_)),
      )
      let bad_surt : @cdxj.CdxjEntry = { ..entry, surt: entry.surt + "x", }
      assert_true(
        session.request_replay_entry(bad_surt) is Err(@pipeline.WaczError(_)),
      )
      let forged_meta : @cdxj.CdxjEntry = {
        ..entry,
        url: "https://forged.example/x",
        mime: Some("application/octet-stream"),
        status: Some(500),
        digest: Some(
          "sha256:0000000000000000000000000000000000000000000000000000000000000000",
        ),
      }
      let forged_req = session.request_replay_entry(forged_meta).unwrap()
      let forged_slice = remote_test_slice(wacz, forged_req.range)
      let forged_replay = session.supply_replay_range(forged_slice).unwrap()
      assert_eq(forged_replay.cdxj_entry, entry)
      assert_eq(forged_replay.body_bytes, cap.expected_body)
    }
    // full simulate helper parity on one capture
    let sample = captures[0]
    let (sim_idx, sim_replay, sim_reqs) = match
      @pipeline.simulate_remote_wacz_replay(
        wacz[:],
        sample.url,
        sample.ts,
        tail_bytes~,
      ) {
      Ok(v) => v
      Err(e) =>
        fail(
          "simulate_remote_wacz_replay failed case=\{case_idx}: \{Debug::to_repr(e)}",
        )
    }
    assert_eq(sim_idx.entry_count, 5)
    assert_eq(sim_replay.cdxj_entry.timestamp, sample.ts)
    assert_eq(sim_replay.body_bytes, sample.expected_body)
    assert_true(remote_test_has_tag(sim_reqs, "tail"))
    assert_true(remote_test_has_tag(sim_reqs, "replay"))
  }
}

///|
fn remote_prop_build_boundary_wacz() -> (
  Bytes,
  Array[RemotePropCapture],
  String,
) {
  let archive_path = "archive/data.warc.gz"
  let filename = "data.warc.gz"
  let url = "https://boundary.example.org/page"
  let surt = @surt.to_surt(url).unwrap()
  let captures : Array[RemotePropCapture] = []
  let archive_buf = @buffer.Buffer()
  let cdx_sb = StringBuilder()
  let mut offset = 0L
  let plain_body = b"BOUNDARY_PLAIN_MARKER"
  let gzip_plain = b"BOUNDARY_GZIP_MARKER"
  let gzip_body = @gzip.compress(gzip_plain, level=6)
  let resource_body = b"BOUNDARY_RESOURCE_MARKER"
  let specs : Array[
    (String, String, Int32?, String, Bytes, Bytes, String, String),
  ] = [
    (
      "2026-01-01T00:00:00Z",
      "20260101000000000",
      Some(200),
      "text/html",
      plain_body,
      plain_body,
      "response",
      "text/html",
    ),
    (
      "2026-01-01T00:00:01Z",
      "20260101000001000",
      Some(200),
      "text/html",
      gzip_body,
      gzip_plain,
      "response",
      "text/html",
    ),
    (
      "2026-01-01T00:00:02Z",
      "20260101000002000",
      None,
      "application/octet-stream",
      resource_body,
      resource_body,
      "resource",
      "application/octet-stream",
    ),
  ]
  for i, spec in specs {
    let (date, ts, status, mime, stored_body, expected_body, warc_type, _) = spec
    let id = "<urn:uuid:boundary-" + i.to_string() + ">"
    let rec = if warc_type == "resource" {
      @codec.build_resource(
        record_id=id,
        date~,
        target_uri=url,
        content_type=mime,
        stored_body,
      )
    } else if i == 1 {
      remote_prop_make_response_record(
        id,
        date,
        url,
        200,
        mime,
        stored_body,
        content_encoding="gzip",
      )
    } else {
      remote_prop_make_response_record(id, date, url, 200, mime, stored_body)
    }
    let wire = @codec.encode_record_gz(rec, level=6)
    let digest = "sha-256:" + @digest.hex_encode(@digest.sha256(stored_body))
    let cap : RemotePropCapture = {
      url,
      surt,
      ts,
      expected_body,
      status,
      mime,
      warc_type,
      filename,
      offset,
      length: wire.length().to_int64(),
      digest,
    }
    captures.push(cap)
    cdx_sb.write_string(remote_prop_cdxj_line(cap))
    archive_buf.write_bytesview(wire[:])
    offset = offset + wire.length().to_int64()
  }
  let cdx_text = cdx_sb.to_string()
  let wacz = remote_fuzz_make_wacz(
    archive_path,
    archive_buf.to_bytes(),
    cdx_text,
  )
  (wacz, captures, cdx_text)
}

///|
fn remote_prop_collect_manifest_reqs(
  wacz : Bytes,
) -> Array[@pipeline.RemoteRangeRequest] raise {
  let session = @pipeline.WaczRemoteSession::new(wacz.length().to_int64()).unwrap()
  let manifest_reqs : Array[@pipeline.RemoteRangeRequest] = []
  let mut steps = 0
  while steps < 16 {
    steps = steps + 1
    match session.next_step() {
      @pipeline.NeedRanges(reqs) =>
        for req in reqs {
          if req.tag != "tail" && req.tag != "cd" {
            manifest_reqs.push(req)
          }
          let slice = remote_test_slice(wacz, req.range)
          ignore(session.supply_range(req.tag, req.range.start, slice).unwrap())
        }
      @pipeline.IndexReady(_) => break
      @pipeline.Failed(e) => fail("boundary index failed: \{Debug::to_repr(e)}")
    }
  }
  manifest_reqs
}

///|
fn remote_prop_uncompressed_len(slice : BytesView) -> Int32 raise {
  match @gzip.try_decompress_member(slice, max_member_output_bytes=100000000) {
    @gzip.Parsed(m, _) => m.uncompressed.length()
    @gzip.NeedMoreInput => fail("unexpected truncated gzip member")
    @gzip.Failed(e) => fail("unexpected gzip failure: \{Debug::to_repr(e)}")
  }
}

///|
test "remote property: session limits exact and one-less boundaries" {
  let (wacz, captures, cdx_text) = remote_prop_build_boundary_wacz()
  let total = wacz.length().to_int64()
  let base = @pipeline.RemoteSessionLimits::default()
  let plan = @zip.parse_remote_eocd(total, 0L, wacz[:]).unwrap()
  let cd_size = plan.cd_size
  let manifest_reqs = remote_prop_collect_manifest_reqs(wacz)
  assert_true(manifest_reqs.length() >= 4)
  let mut max_manifest_range = 0L
  let mut total_manifest_wire = 0L
  for req in manifest_reqs {
    let len = req.range.length()
    if len > max_manifest_range {
      max_manifest_range = len
    }
    total_manifest_wire = total_manifest_wire + len
  }
  let ceil_quarter = (total_manifest_wire + 3L) / 4L
  let exact_manifest_bytes = if max_manifest_range > ceil_quarter {
    max_manifest_range
  } else {
    ceil_quarter
  }
  let exact_manifest_requests = manifest_reqs.length()
  // max_cd_bytes exact/one-less
  let exact_cd = { ..base, max_cd_bytes: cd_size, }
  assert_true(remote_fuzz_drive_with_limits(wacz, exact_cd) is Ok(_))
  let small_cd = { ..base, max_cd_bytes: cd_size - 1L, }
  match remote_fuzz_drive_with_limits(wacz, small_cd) {
    Err(@pipeline.WaczError(msg)) => assert_true(msg.contains("max_cd_bytes"))
    _ => fail("expected max_cd_bytes boundary failure")
  }
  // max_manifest_bytes exact/one-less (planner shrinks LFH slack to fit, so binary search the true boundary)
  let mut mb_lo = 0L
  let mut mb_hi = exact_manifest_bytes
  while mb_lo < mb_hi {
    let mid = mb_lo + (mb_hi - mb_lo) / 2L
    match
      remote_fuzz_drive_with_limits(wacz, { ..base, max_manifest_bytes: mid, }) {
      Ok(_) => mb_hi = mid
      Err(_) => mb_lo = mid + 1L
    }
  }
  let min_manifest_bytes = mb_lo
  assert_true(min_manifest_bytes > 0L)
  let exact_mb = { ..base, max_manifest_bytes: min_manifest_bytes, }
  assert_true(remote_fuzz_drive_with_limits(wacz, exact_mb) is Ok(_))
  let small_mb = { ..base, max_manifest_bytes: min_manifest_bytes - 1L, }
  match remote_fuzz_drive_with_limits(wacz, small_mb) {
    Err(@pipeline.WaczError(msg)) =>
      assert_true(
        msg.contains("max_manifest_bytes") ||
        msg.contains("total_manifest_bytes"),
      )
    _ => fail("expected max_manifest_bytes boundary failure")
  }
  // max_manifest_requests exact/one-less
  let exact_mr = { ..base, max_manifest_requests: exact_manifest_requests, }
  assert_true(remote_fuzz_drive_with_limits(wacz, exact_mr) is Ok(_))
  let small_mr = { ..base, max_manifest_requests: exact_manifest_requests - 1, }
  match remote_fuzz_drive_with_limits(wacz, small_mr) {
    Err(@pipeline.WaczError(msg)) =>
      assert_true(msg.contains("max_manifest_requests"))
    _ => fail("expected max_manifest_requests boundary failure")
  }
  // max_total_index_bytes exact/one-less (must also cover largest manifest file)
  let cd_slice = remote_test_slice(wacz, plan.cd_range)
  let zip_entries = @zip.parse_remote_central_directory(cd_slice, plan).unwrap()
  let mut max_manifest_uncompressed = 0
  for meta in zip_entries {
    if !meta.name.has_prefix("archive/") {
      let uncomp = meta.uncompressed_size.to_int()
      if uncomp > max_manifest_uncompressed {
        max_manifest_uncompressed = uncomp
      }
    }
  }
  let cdx_len = @utf8.encode(cdx_text).length()
  let exact_index = if cdx_len > max_manifest_uncompressed {
    cdx_len
  } else {
    max_manifest_uncompressed
  }
  let exact_idx = { ..base, max_total_index_bytes: exact_index, }
  assert_true(remote_fuzz_drive_with_limits(wacz, exact_idx) is Ok(_))
  let small_idx = { ..base, max_total_index_bytes: exact_index - 1, }
  match remote_fuzz_drive_with_limits(wacz, small_idx) {
    Err(@pipeline.WaczError(msg)) =>
      assert_true(
        msg.contains("max_total_index_bytes") ||
        msg.contains("total_manifest_bytes"),
      )
    _ => fail("expected max_total_index_bytes boundary failure")
  }
  // replay compressed/uncompressed and HTTP gzip boundaries per capture
  let base_session = @pipeline.WaczRemoteSession::new(total).unwrap()
  ignore(remote_test_drive_to_index(base_session, wacz).unwrap())
  for cap in captures {
    let base_req = base_session.request_replay(cap.url, cap.ts).unwrap()
    let base_slice = remote_test_slice(wacz, base_req.range)
    let uncomp_len = remote_prop_uncompressed_len(base_slice)
    base_session.cancel_pending_replay()
    let exact_comp = { ..base, max_replay_compressed_bytes: cap.length, }
    let s_comp = @pipeline.WaczRemoteSession::new(total, limits=exact_comp).unwrap()
    ignore(remote_test_drive_to_index(s_comp, wacz).unwrap())
    let req = s_comp.request_replay(cap.url, cap.ts).unwrap()
    let replay_slice = remote_test_slice(wacz, req.range)
    assert_true(s_comp.supply_replay_range(replay_slice) is Ok(_))
    let small_comp = { ..base, max_replay_compressed_bytes: cap.length - 1L, }
    let s_small_comp = @pipeline.WaczRemoteSession::new(
      total,
      limits=small_comp,
    ).unwrap()
    ignore(remote_test_drive_to_index(s_small_comp, wacz).unwrap())
    assert_true(
      s_small_comp.request_replay(cap.url, cap.ts)
      is Err(@pipeline.WaczError(_)),
    )
    let exact_uncomp = { ..base, max_replay_uncompressed_bytes: uncomp_len, }
    let s_uncomp = @pipeline.WaczRemoteSession::new(total, limits=exact_uncomp).unwrap()
    ignore(remote_test_drive_to_index(s_uncomp, wacz).unwrap())
    let req_u = s_uncomp.request_replay(cap.url, cap.ts).unwrap()
    let slice_u = remote_test_slice(wacz, req_u.range)
    let replay_u = s_uncomp.supply_replay_range(slice_u).unwrap()
    assert_eq(replay_u.body_bytes, cap.expected_body)
    let small_uncomp = {
      ..base,
      max_replay_uncompressed_bytes: uncomp_len - 1,
    }
    let s_small_uncomp = @pipeline.WaczRemoteSession::new(
      total,
      limits=small_uncomp,
    ).unwrap()
    ignore(remote_test_drive_to_index(s_small_uncomp, wacz).unwrap())
    let req_su = s_small_uncomp.request_replay(cap.url, cap.ts).unwrap()
    let slice_su = remote_test_slice(wacz, req_su.range)
    assert_true(
      s_small_uncomp.supply_replay_range(slice_su)
      is Err(@pipeline.WaczError(_)),
    )
  }
  // HTTP Content-Encoding: gzip boundary
  let gzip_cap = captures[1]
  let gzip_plain_len = gzip_cap.expected_body.length()
  let exact_http_gz = { ..base, max_http_gzip_bytes: gzip_plain_len, }
  let s_gz = @pipeline.WaczRemoteSession::new(total, limits=exact_http_gz).unwrap()
  ignore(remote_test_drive_to_index(s_gz, wacz).unwrap())
  let req_gz = s_gz.request_replay(gzip_cap.url, gzip_cap.ts).unwrap()
  let slice_gz = remote_test_slice(wacz, req_gz.range)
  let replay_gz = s_gz.supply_replay_range(slice_gz).unwrap()
  assert_eq(replay_gz.body_bytes, gzip_cap.expected_body)
  let small_http_gz = { ..base, max_http_gzip_bytes: gzip_plain_len - 1, }
  let s_small_gz = @pipeline.WaczRemoteSession::new(total, limits=small_http_gz).unwrap()
  ignore(remote_test_drive_to_index(s_small_gz, wacz).unwrap())
  let req_sgz = s_small_gz.request_replay(gzip_cap.url, gzip_cap.ts).unwrap()
  let slice_sgz = remote_test_slice(wacz, req_sgz.range)
  match s_small_gz.supply_replay_range(slice_sgz) {
    Err(@pipeline.WaczError(msg)) =>
      assert_true(msg.contains("Content-Encoding: gzip"))
    _ => fail("expected max_http_gzip_bytes boundary failure")
  }
  // all exact limits combined succeed
  let all_exact : @pipeline.RemoteSessionLimits = {
    max_cd_bytes: cd_size,
    max_manifest_bytes: min_manifest_bytes,
    max_manifest_requests: exact_manifest_requests,
    max_total_index_bytes: exact_index,
    max_replay_compressed_bytes: captures[0].length,
    max_replay_uncompressed_bytes: remote_prop_uncompressed_len(
      remote_test_slice(
        wacz,
        base_session.request_replay(captures[0].url, captures[0].ts).unwrap().range,
      ),
    ),
    max_http_gzip_bytes: gzip_plain_len,
  }
  assert_true(remote_fuzz_drive_with_limits(wacz, all_exact) is Ok(_))
}

///|
fn remote_prop_flip_last(data : BytesView) -> Bytes {
  let buf = @buffer.Buffer()
  buf.write_bytesview(data[0:data.length() - 1][:])
  buf.write_byte((data[data.length() - 1].to_int() ^ 0xff).to_byte())
  buf.to_bytes()
}

///|
fn remote_prop_append_byte(data : BytesView, byte : Byte) -> Bytes {
  let buf = @buffer.Buffer()
  buf.write_bytesview(data[:])
  buf.write_byte(byte)
  buf.to_bytes()
}

///|
fn remote_prop_safe_slice(raw : Bytes, range : @zip.ByteRange) -> BytesView? {
  let total = raw.length().to_int64()
  if range.start < 0L ||
    range.end_inclusive < range.start ||
    range.end_inclusive >= total {
    None
  } else {
    Some(remote_test_slice(raw, range))
  }
}

///|
fn remote_prop_drive_with_total(
  session : @pipeline.WaczRemoteSession,
  wacz : Bytes,
) -> Result[@pipeline.WaczRemoteIndex, @pipeline.PipelineError] {
  let mut steps = 0
  while steps < 16 {
    steps = steps + 1
    match session.next_step() {
      @pipeline.NeedRanges(reqs) =>
        for req in reqs {
          let slice = match remote_prop_safe_slice(wacz, req.range) {
            Some(s) => s
            None =>
              return Err(@pipeline.WaczError("simulated range out of bounds"))
          }
          match session.supply_range(req.tag, req.range.start, slice) {
            Ok(_) => ()
            Err(e) => return Err(e)
          }
        }
      @pipeline.IndexReady(idx) => return Ok(idx)
      @pipeline.Failed(e) => return Err(e)
    }
  }
  Err(@pipeline.WaczError("session did not reach IndexReady"))
}

///|
test "remote property: random range supply and replay slice mutations fail closed" {
  let (wacz, captures, _) = remote_prop_build_boundary_wacz()
  let total = wacz.length().to_int64()
  let st : Array[UInt64] = [0xdeadbeef12345678UL]
  for case_idx in 0..<20 {
    let tail_bytes = if remote_prop_pick(st, 2) == 0 { 64L } else { 65664L }
    let session = @pipeline.WaczRemoteSession::new(total, tail_bytes~).unwrap()
    let mut steps = 0
    while steps < 16 {
      steps = steps + 1
      match session.next_step() {
        @pipeline.NeedRanges(reqs) => {
          let order : Array[Int32] = []
          for i in 0..<reqs.length() {
            order.push(i)
          }
          for i in 0..<order.length() {
            let j = i + remote_prop_pick(st, order.length() - i)
            let tmp = order[i]
            order[i] = order[j]
            order[j] = tmp
          }
          for oi in order {
            let req = reqs[oi]
            let slice = remote_test_slice(wacz, req.range)
            if remote_prop_pick(st, 3) == 0 {
              let before = session.next_step()
              assert_true(
                session.supply_range("bogus", req.range.start, slice)
                is Err(@pipeline.WaczError(_)),
              )
              assert_eq(session.next_step(), before)
            }
            ignore(
              session.supply_range(req.tag, req.range.start, slice).unwrap(),
            )
            if remote_prop_pick(st, 3) == 0 {
              assert_true(
                session.supply_range(req.tag, req.range.start, slice)
                is Err(@pipeline.WaczError(_)),
              )
            }
          }
        }
        @pipeline.IndexReady(_) => break
        @pipeline.Failed(e) =>
          fail("random drive failed case=\{case_idx}: \{Debug::to_repr(e)}")
      }
    }
    assert_true(session.next_step() is @pipeline.IndexReady(_))
    let cap = captures[remote_prop_pick(st, captures.length())]
    let req = session.request_replay(cap.url, cap.ts).unwrap()
    let slice = remote_test_slice(wacz, req.range)
    assert_true(
      session.supply_replay_range(slice[0:slice.length() - 1])
      is Err(@pipeline.WaczError(_)),
    )
    let req2 = session.request_replay(cap.url, cap.ts).unwrap()
    let slice2 = remote_test_slice(wacz, req2.range)
    let flipped = remote_prop_flip_last(slice2)
    assert_true(
      session.supply_replay_range(flipped[:]) is Err(@pipeline.WaczError(_)),
    )
    let req3 = session.request_replay(cap.url, cap.ts).unwrap()
    let slice3 = remote_test_slice(wacz, req3.range)
    let appended = remote_prop_append_byte(slice3, b'\x00')
    assert_true(
      session.supply_replay_range(appended[:]) is Err(@pipeline.WaczError(_)),
    )
    let req4 = session.request_replay(cap.url, cap.ts).unwrap()
    let slice4 = remote_test_slice(wacz, req4.range)
    let zeros = Bytes::make(slice4.length(), b'\x00')
    assert_true(
      session.supply_replay_range(zeros[:]) is Err(@pipeline.WaczError(_)),
    )
    let req5 = session.request_replay(cap.url, cap.ts).unwrap()
    let slice5 = remote_test_slice(wacz, req5.range)
    let replay = session.supply_replay_range(slice5).unwrap()
    assert_eq(replay.body_bytes, cap.expected_body)
  }
  // wrong start/length in each phase fails the session
  let s_tail = @pipeline.WaczRemoteSession::new(total).unwrap()
  let tail_req = match s_tail.next_step() {
    @pipeline.NeedRanges(r) => r[0]
    _ => fail("expected tail request")
  }
  let tail_slice = remote_test_slice(wacz, tail_req.range)
  assert_true(
    s_tail.supply_range("tail", tail_req.range.start + 1L, tail_slice)
    is Err(@pipeline.WaczError(_)),
  )
  assert_true(s_tail.next_step() is @pipeline.Failed(_))
  let s_tail2 = @pipeline.WaczRemoteSession::new(total).unwrap()
  let tail_req2 = match s_tail2.next_step() {
    @pipeline.NeedRanges(r) => r[0]
    _ => fail("expected tail request")
  }
  let tail_slice2 = remote_test_slice(wacz, tail_req2.range)
  assert_true(
    s_tail2.supply_range(
      "tail",
      tail_req2.range.start,
      tail_slice2[0:tail_slice2.length() - 1],
    )
    is Err(@pipeline.WaczError(_)),
  )
  assert_true(s_tail2.next_step() is @pipeline.Failed(_))
  // AwaitCd phase
  let s_cd = @pipeline.WaczRemoteSession::new(total, tail_bytes=64L).unwrap()
  let tail_req_cd = match s_cd.next_step() {
    @pipeline.NeedRanges(r) => r[0]
    _ => fail("expected tail request")
  }
  ignore(
    s_cd
    .supply_range(
      "tail",
      tail_req_cd.range.start,
      remote_test_slice(wacz, tail_req_cd.range),
    )
    .unwrap(),
  )
  let cd_req = match s_cd.next_step() {
    @pipeline.NeedRanges(r) if r[0].tag == "cd" => r[0]
    _ => fail("expected cd request")
  }
  let cd_slice = remote_test_slice(wacz, cd_req.range)
  assert_true(
    s_cd.supply_range("cd", cd_req.range.start + 1L, cd_slice)
    is Err(@pipeline.WaczError(_)),
  )
  assert_true(s_cd.next_step() is @pipeline.Failed(_))
  let s_cd2 = @pipeline.WaczRemoteSession::new(total, tail_bytes=64L).unwrap()
  let tail_req_cd2 = match s_cd2.next_step() {
    @pipeline.NeedRanges(r) => r[0]
    _ => fail("expected tail request")
  }
  ignore(
    s_cd2
    .supply_range(
      "tail",
      tail_req_cd2.range.start,
      remote_test_slice(wacz, tail_req_cd2.range),
    )
    .unwrap(),
  )
  let cd_req2 = match s_cd2.next_step() {
    @pipeline.NeedRanges(r) if r[0].tag == "cd" => r[0]
    _ => fail("expected cd request")
  }
  let cd_slice2 = remote_test_slice(wacz, cd_req2.range)
  assert_true(
    s_cd2.supply_range(
      "cd",
      cd_req2.range.start,
      cd_slice2[0:cd_slice2.length() - 1],
    )
    is Err(@pipeline.WaczError(_)),
  )
  assert_true(s_cd2.next_step() is @pipeline.Failed(_))
  // AwaitManifests phase
  let s_man = @pipeline.WaczRemoteSession::new(total).unwrap()
  let mut man_req : @pipeline.RemoteRangeRequest? = None
  let mut man_steps = 0
  while man_steps < 8 {
    man_steps = man_steps + 1
    match s_man.next_step() {
      @pipeline.NeedRanges(reqs) =>
        if reqs.length() == 1 && reqs[0].tag == "tail" {
          ignore(
            s_man
            .supply_range(
              "tail",
              reqs[0].range.start,
              remote_test_slice(wacz, reqs[0].range),
            )
            .unwrap(),
          )
        } else if reqs.length() == 1 && reqs[0].tag == "cd" {
          ignore(
            s_man
            .supply_range(
              "cd",
              reqs[0].range.start,
              remote_test_slice(wacz, reqs[0].range),
            )
            .unwrap(),
          )
        } else {
          man_req = Some(reqs[0])
          break
        }
      _ => fail("expected manifest request")
    }
  }
  let mreq = match man_req {
    Some(r) => r
    None => fail("missing manifest request")
  }
  let mslice = remote_test_slice(wacz, mreq.range)
  assert_true(
    s_man.supply_range(mreq.tag, mreq.range.start + 1L, mslice)
    is Err(@pipeline.WaczError(_)),
  )
  assert_true(s_man.next_step() is @pipeline.Failed(_))
  let s_man2 = @pipeline.WaczRemoteSession::new(total).unwrap()
  let mut man_req2 : @pipeline.RemoteRangeRequest? = None
  let mut man_steps2 = 0
  while man_steps2 < 8 {
    man_steps2 = man_steps2 + 1
    match s_man2.next_step() {
      @pipeline.NeedRanges(reqs) =>
        if reqs.length() == 1 && reqs[0].tag == "tail" {
          ignore(
            s_man2
            .supply_range(
              "tail",
              reqs[0].range.start,
              remote_test_slice(wacz, reqs[0].range),
            )
            .unwrap(),
          )
        } else if reqs.length() == 1 && reqs[0].tag == "cd" {
          ignore(
            s_man2
            .supply_range(
              "cd",
              reqs[0].range.start,
              remote_test_slice(wacz, reqs[0].range),
            )
            .unwrap(),
          )
        } else {
          man_req2 = Some(reqs[0])
          break
        }
      _ => fail("expected manifest request")
    }
  }
  let mreq2 = match man_req2 {
    Some(r) => r
    None => fail("missing manifest request")
  }
  let mslice2 = remote_test_slice(wacz, mreq2.range)
  assert_true(
    s_man2.supply_range(
      mreq2.tag,
      mreq2.range.start,
      mslice2[0:mslice2.length() - 1],
    )
    is Err(@pipeline.WaczError(_)),
  )
  assert_true(s_man2.next_step() is @pipeline.Failed(_))
}

///|
fn remote_prop_mutate_bytes(src : Bytes, st : Array[UInt64]) -> Bytes {
  let mode = remote_prop_pick(st, 4)
  if mode == 0 {
    let idx = remote_prop_pick(st, src.length())
    let buf = @buffer.Buffer()
    buf.write_bytesview(src[0:idx][:])
    buf.write_byte((src[idx].to_int() ^ 0xff).to_byte())
    buf.write_bytesview(src[idx + 1:][:])
    buf.to_bytes()
  } else if mode == 1 {
    let cut = remote_prop_pick(st, src.length())
    src[0:cut].to_owned()
  } else if mode == 2 {
    let extra_len = remote_prop_pick(st, 8) + 1
    let buf = @buffer.Buffer()
    buf.write_bytesview(src[:])
    for _ in 0..<extra_len {
      buf.write_byte(remote_prop_pick(st, 256).to_byte())
    }
    buf.to_bytes()
  } else {
    let start = remote_prop_pick(st, src.length())
    let len = remote_prop_pick(st, 8) + 1
    let end = if start + len > src.length() {
      src.length()
    } else {
      start + len
    }
    let buf = @buffer.Buffer()
    buf.write_bytesview(src[0:start][:])
    for _ in start..<end {
      buf.write_byte(b'\x00')
    }
    buf.write_bytesview(src[end:][:])
    buf.to_bytes()
  }
}

///|
test "remote property: random WACZ byte mutations never panic and preserve invariants" {
  let (wacz, captures, _) = remote_prop_build_boundary_wacz()
  let st : Array[UInt64] = [0xfeedfacecafebeefUL]
  let cap = captures[0]
  for _ in 0..<40 {
    let mutated = remote_prop_mutate_bytes(wacz, st)
    match @pipeline.simulate_remote_wacz_replay(mutated[:], cap.url, cap.ts) {
      Ok((idx, replay, _)) => {
        assert_true(idx.cdxj_entries.length() >= 1)
        let mut body_ok = false
        for c in captures {
          if replay.body_bytes == c.expected_body {
            body_ok = true
          }
        }
        assert_true(body_ok)
        assert_true(replay.stats.request_count >= replay.stats.round_trips)
        assert_true(
          replay.stats.bandwidth_saved_pct >= 0.0 &&
          replay.stats.bandwidth_saved_pct <= 100.0,
        )
      }
      Err(_) => ()
    }
    let deltas : Array[Int64] = [-1L, 1L, 100L, -100L]
    for delta in deltas {
      let total = mutated.length().to_int64() + delta
      if total >= 0L {
        match @pipeline.WaczRemoteSession::new(total) {
          Ok(session) =>
            match remote_prop_drive_with_total(session, mutated) {
              Ok(_) => ()
              Err(_) => ()
            }
          Err(_) => ()
        }
      }
    }
  }
}
