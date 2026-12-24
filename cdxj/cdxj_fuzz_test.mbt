///|
fn cdx_next(state : UInt64) -> UInt64 {
  state * 6364136223846793005UL + 1442695040888963407UL
}

///|
fn cdx_pick(state : UInt64, n : Int32) -> Int32 {
  if n <= 0 {
    0
  } else {
    ((state >> 33) & 0x7fffffffUL).to_int() % n
  }
}

///|
fn cdx_str(
  seed : UInt64,
  max_len : Int32,
  charset : String,
  min_len : Int32,
) -> String {
  let mut state = seed
  state = cdx_next(state)
  let len = min_len + cdx_pick(state, max_len - min_len + 1)
  let sb = StringBuilder()
  for _ in 0..<len {
    state = cdx_next(state)
    sb.write_char(charset.get_char(cdx_pick(state, charset.length())).unwrap())
  }
  sb.to_string()
}

///|
fn cdx_ts(seed : UInt64) -> String {
  let mut state = seed
  state = cdx_next(state)
  let year = 1970 + cdx_pick(state, 80)
  state = cdx_next(state)
  let month = 1 + cdx_pick(state, 12)
  state = cdx_next(state)
  let day = 1 + cdx_pick(state, 28)
  state = cdx_next(state)
  let hour = cdx_pick(state, 24)
  state = cdx_next(state)
  let minute = cdx_pick(state, 60)
  state = cdx_next(state)
  let second = cdx_pick(state, 60)
  year.to_string().pad_start(4, '0') +
  month.to_string().pad_start(2, '0') +
  day.to_string().pad_start(2, '0') +
  hour.to_string().pad_start(2, '0') +
  minute.to_string().pad_start(2, '0') +
  second.to_string().pad_start(2, '0')
}

///|
fn cdx_epoch(ts : String) -> Int64? {
  match @header.WarcDate::parse_cdxj_timestamp(ts) {
    Err(_) => None
    Ok(d) => {
      let y = if d.month <= 2 {
        (d.year - 1).to_int64()
      } else {
        d.year.to_int64()
      }
      let era = if y >= 0L { y / 400L } else { (y - 399L) / 400L }
      let yoe = y - era * 400L
      let adj_m = d.month + (if d.month > 2 { -3 } else { 9 })
      let doy = (153L * adj_m.to_int64() + 2L) / 5L + d.day.to_int64() - 1L
      let doe = yoe * 365L + yoe / 4L - yoe / 100L + doy
      let days = era * 146097L + doe - 719468L
      Some(
        days * 86400L +
        d.hour.to_int64() * 3600L +
        d.minute.to_int64() * 60L +
        d.second.to_int64(),
      )
    }
  }
}

///|
fn cdx_cmp(a : @cdxj.CdxjEntry, b : @cdxj.CdxjEntry) -> Int32 {
  let cs = a.surt.lexical_compare(b.surt)
  let _ = if cs != 0 { return cs } else { () }
  let ct = a.timestamp.lexical_compare(b.timestamp)
  let _ = if ct != 0 { return ct } else { () }
  let co = a.offset.compare(b.offset)
  let _ = if co != 0 { return co } else { () }
  let cw = a.warc_type.lexical_compare(b.warc_type)
  let _ = if cw != 0 { return cw } else { () }
  let cu = a.url.lexical_compare(b.url)
  let _ = if cu != 0 { return cu } else { () }
  match (a.digest, b.digest) {
    (Some(da), Some(db)) => da.lexical_compare(db)
    (None, Some(_)) => -1
    (Some(_), None) => 1
    (None, None) => 0
  }
}

///|
test "cdxj fuzz: random lines never panic and parsed entries round-trip through format_line" {
  let charset = "abcXYZ019 ,)/:{}[]\"'\\\t\n\r%._-~中"
  let mut state = 0x0123456789abcdefUL
  for _ in 0..<600 {
    state = cdx_next(state)
    let line = cdx_str(state, 60, charset, 0)
    match @cdxj.parse_line(line) {
      Ok(e) => {
        let rendered = @cdxj.format_line(e)
        assert_eq(@cdxj.parse_line(rendered), Ok(e))
        assert_true(rendered.has_prefix(e.surt + " " + e.timestamp + " "))
        assert_false(rendered.contains("\n"))
        assert_false(rendered.contains("\r"))
      }
      Err(_) => ()
    }
  }
  let bad_lines = [
    "", " ", "a", "a b", "a b c", "a b {}", "a b []", "a b null", "a b {\"url\":1}",
    "a b {\"url\":\"u\"}", "a b {\"url\":\"u\",\"length\":1}", "a b {\"url\":\"u\",\"length\":1,\"offset\":0,\"status\":-1}",
    "a b {\"url\":\"u\",\"length\":1,\"offset\":0,\"status\":2147483648}", "a b {\"url\":\"u\",\"length\":1,\"offset\":0,\"status\":1.5}",
    "a b {\"url\":\"u\",\"length\":1,\"offset\":0,\"status\":true}", "a b {\"url\":\"u\",\"length\":1,\"offset\":0,\"status\":null}",
    "a b {\"url\":\"u\",\"length\":\"-1\",\"offset\":0}", "a b {\"url\":\"u\",\"length\":\"1\",\"offset\":\"-1\"}",
    "a b {\"url\":\"u\",\"length\":\"1\",\"offset\":\"0\"} trailing",
  ]
  for line in bad_lines {
    match @cdxj.parse_line(line) {
      Ok(e) => {
        assert_true(line.contains("\"status\":null"))
        assert_eq(e.status, None)
      }
      Err(_) => ()
    }
  }
}

///|
test "cdxj fuzz: arbitrary valid entries round-trip through format_line and parse_line" {
  let value_chars = "abcXYZ019 \"'\\\t\n\r\u0000\u0001\u001f\u007f中"
  let mut state = 0xfeedfacecafebeefUL
  for i in 0..<300 {
    state = cdx_next(state)
    let surt = cdx_str(
      state, 24, "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789,)/:._-~%",
      1,
    )
    state = cdx_next(state)
    let timestamp = cdx_ts(state)
    state = cdx_next(state)
    let url = "https://example.org/" + cdx_str(state, 30, value_chars, 0)
    state = cdx_next(state)
    let mime = if (state & 1UL) == 0UL {
      Some(cdx_str(state, 16, value_chars, 0))
    } else {
      None
    }
    state = cdx_next(state)
    let status = if (state & 1UL) == 0UL {
      Some(cdx_pick(state, 600))
    } else {
      None
    }
    state = cdx_next(state)
    let digest = if (state & 1UL) == 0UL {
      Some(cdx_str(state, 20, value_chars, 0))
    } else {
      None
    }
    state = cdx_next(state)
    let filename = cdx_str(state, 20, value_chars, 0)
    state = cdx_next(state)
    let warc_type = cdx_str(state, 12, value_chars, 0)
    let entry : @cdxj.CdxjEntry = {
      surt,
      timestamp,
      url,
      mime,
      status,
      digest,
      length: i.to_int64() * 1000000007L + 1L,
      offset: i.to_int64() * 5000000000L,
      filename,
      warc_type,
    }
    let line = @cdxj.format_line(entry)
    assert_false(line.contains("\n"))
    assert_false(line.contains("\r"))
    assert_eq(@cdxj.parse_line(line), Ok(entry))
  }
}

///|
test "cdxj fuzz: index sorting, prefix/exact lookup, and closest capture match brute-force reference" {
  let surts = [
    "com,example)/", "com,example)/a", "com,example)/a/b", "com,example)/ab", "com,example)/b",
    "org,example)/", "org,example)/x", "net,example)/",
  ]
  let urls = [
    "https://example.com/", "https://example.com/a", "https://example.com/a/b", "https://example.com/ab",
    "https://example.com/b", "https://example.org/", "https://example.org/x", "https://example.net/",
  ]
  let mut state = 0x13579bdf2468ace0UL
  for round in 0..<40 {
    let entries : Array[@cdxj.CdxjEntry] = []
    state = cdx_next(state)
    let n = 1 + cdx_pick(state, 30)
    for i in 0..<n {
      state = cdx_next(state)
      let si = cdx_pick(state, surts.length())
      state = cdx_next(state)
      let ts = cdx_ts(state)
      state = cdx_next(state)
      let status = if (state & 1UL) == 0UL {
        Some(200 + cdx_pick(state, 5))
      } else {
        None
      }
      state = cdx_next(state)
      let digest = if (state & 1UL) == 0UL {
        Some(
          "sha256:" +
          cdx_str(state, 12, "abcdefghijklmnopqrstuvwxyz0123456789", 1),
        )
      } else {
        None
      }
      state = cdx_next(state)
      let wt = if (state & 1UL) == 0UL { "response" } else { "resource" }
      entries.push({
        surt: surts[si],
        timestamp: ts,
        url: urls[si],
        mime: Some("text/html"),
        status,
        digest,
        length: 100L + i.to_int64(),
        offset: i.to_int64(),
        filename: "round-\{round.to_string()}.warc",
        warc_type: wt,
      })
    }
    let idx = @cdxj.CdxjIndex::from_entries(entries)
    assert_eq(idx.length(), entries.length())
    let sorted = idx.entries()
    for i in 1..<sorted.length() {
      assert_true(cdx_cmp(sorted[i - 1], sorted[i]) <= 0)
    }
    assert_eq(@cdxj.CdxjIndex::from_entries(entries.rev()), idx)
    for prefix in ["", "com,", "com,example)", "com,example)/a", "org,", "zzz"] {
      assert_eq(
        idx.lookup_prefix(prefix),
        sorted.filter(fn(e) { e.surt.has_prefix(prefix) }),
      )
    }
    for url in urls {
      let key = @surt.to_surt(url).unwrap()
      let expected = sorted.filter(fn(e) { e.surt == key })
      assert_eq(idx.lookup_exact(url), expected)
    }
    assert_eq(idx.lookup_exact("://invalid"), [])
    for url in urls {
      let key = @surt.to_surt(url).unwrap()
      let matches = sorted.filter(fn(e) { e.surt == key })
      state = cdx_next(state)
      let target = cdx_ts(state)
      let expected : @cdxj.CdxjEntry? = if matches.is_empty() {
        None
      } else {
        let target_sec = cdx_epoch(target).unwrap()
        let mut best = matches[0]
        let mut best_diff = (cdx_epoch(best.timestamp).unwrap() - target_sec).abs()
        for i in 1..<matches.length() {
          let diff = (cdx_epoch(matches[i].timestamp).unwrap() - target_sec).abs()
          if diff < best_diff {
            best = matches[i]
            best_diff = diff
          }
        }
        Some(best)
      }
      assert_eq(idx.lookup_closest(url, target), expected)
    }
  }
}

///|
test "cdxj fuzz: from_record invariants across random record shapes and invalid inputs" {
  let uri_chars = "abcXYZ019:/?#[]@!$&'()*+,;=-._~% "
  let date_chars = "0123456789TZ-:. "
  let mut state = 0x2468ace013579bdfUL
  for i in 0..<200 {
    state = cdx_next(state)
    let kind = cdx_pick(state, 8)
    let wt = [
        "response", "resource", "revisit", "conversion", "warcinfo", "request", "metadata",
        "continuation",
      ][kind]
    state = cdx_next(state)
    let uri = if (state & 7UL) == 0UL {
      cdx_str(state, 20, uri_chars, 0)
    } else {
      "https://example.org/" +
      cdx_str(state, 12, "abcdefghijklmnopqrstuvwxyz0123456789,)/:._-~%", 1)
    }
    state = cdx_next(state)
    let date = if (state & 7UL) == 0UL {
      cdx_str(state, 24, date_chars, 0)
    } else {
      @header.WarcDate::parse_cdxj_timestamp(cdx_ts(state))
      .unwrap()
      .to_iso_string()
    }
    state = cdx_next(state)
    let payload_kind = cdx_pick(state, 5)
    let payload = [
        b"HTTP/1.1 200 OK\r\nContent-Type: text/html\r\n\r\nbody", b"HTTP/1.1 404 Not Found\r\n\r\n",
        b"not-http-payload", b"", b"HTTP/1.1 302 Found\r\nLocation: https://example.org/next\r\nContent-Type: text/plain; charset=utf-8\r\n\r\n",
      ][payload_kind]
    state = cdx_next(state)
    let warc_ct : String? = [
        Some("application/http; msgtype=response"),
        Some("text/plain; charset=utf-8"),
        Some("application/http; msgtype=response"),
        None,
      ][(state & 3UL).to_int()]
    state = cdx_next(state)
    let has_pd = (state & 1UL) == 0UL
    state = cdx_next(state)
    let has_bd = (state & 1UL) == 0UL
    let fields : Array[(String, String)] = [
      ("WARC-Type", wt),
      ("WARC-Record-ID", "<urn:uuid:fuzz-\{i.to_string()}>"),
      ("WARC-Date", date),
      ("Content-Length", payload.length().to_string()),
    ]
    if (state & 4UL) != 0UL {
      fields.push(("WARC-Target-URI", uri))
    }
    match warc_ct {
      Some(ct) => fields.push(("Content-Type", ct))
      None => ()
    }
    if has_pd {
      fields.push(("WARC-Payload-Digest", "sha256:AAAA"))
    }
    if has_bd {
      fields.push(("WARC-Block-Digest", "sha256:BBBB"))
    }
    let rec = @codec.make_record(@header.Warc1_1, fields, payload)
    match @cdxj.from_record(rec, filename="fuzz.warc") {
      Some(e) => {
        assert_eq(e.url, rec.header.target_uri().unwrap())
        assert_eq(e.surt, @surt.to_surt(e.url).unwrap())
        assert_eq(
          e.timestamp,
          @header.WarcDate::parse(date).unwrap().to_cdxj_timestamp(),
        )
        assert_eq((e.warc_type, e.filename), (wt, "fuzz.warc"))
        assert_eq((e.length, e.offset), (rec.record_length, rec.offset))
        assert_eq(@cdxj.parse_line(@cdxj.format_line(e)), Ok(e))
        if wt == "response" || wt == "revisit" {
          assert_eq(e.digest, if has_pd { Some("sha256:AAAA") } else { None })
        } else if wt == "resource" || wt == "conversion" {
          assert_eq(
            e.digest,
            if has_pd {
              Some("sha256:AAAA")
            } else if has_bd {
              Some("sha256:BBBB")
            } else {
              None
            },
          )
        }
        if wt == "revisit" {
          assert_eq(e.mime, Some("warc/revisit"))
        }
      }
      None => {
        let indexable = wt == "response" ||
          wt == "resource" ||
          wt == "revisit" ||
          wt == "conversion"
        let has_uri = rec.header.target_uri() is Some(_)
        let valid_date = @header.WarcDate::parse(date) is Ok(_)
        let valid_surt = match rec.header.target_uri() {
          Some(u) => @surt.to_surt(u) is Ok(_)
          None => false
        }
        assert_true(!indexable || !has_uri || !valid_date || !valid_surt)
      }
    }
  }
}
