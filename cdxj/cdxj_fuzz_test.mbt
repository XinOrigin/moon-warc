///|
fn cdxj_fuzz_next(state : UInt64) -> UInt64 {
  state * 6364136223846793005UL + 1442695040888963407UL
}

///|
fn cdxj_fuzz_pick(state : UInt64, n : Int32) -> Int32 {
  if n <= 0 {
    0
  } else {
    ((state >> 33) & 0x7fffffffUL).to_int() % n
  }
}

///|
fn cdxj_fuzz_char_at(s : String, idx : Int32) -> Char {
  s[idx].to_int().to_char().unwrap()
}

///|
fn cdxj_fuzz_random_string(
  seed : UInt64,
  max_len : Int32,
  charset : String,
) -> String {
  let mut state = seed
  state = cdxj_fuzz_next(state)
  let len = cdxj_fuzz_pick(state, max_len + 1)
  let sb = StringBuilder()
  for _ in 0..<len {
    state = cdxj_fuzz_next(state)
    sb.write_char(
      cdxj_fuzz_char_at(charset, cdxj_fuzz_pick(state, charset.length())),
    )
  }
  sb.to_string()
}

///|
fn cdxj_fuzz_safe_token(seed : UInt64, max_len : Int32) -> String {
  let charset = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789,)/:._-~%"
  let mut state = seed
  state = cdxj_fuzz_next(state)
  let len = 1 + cdxj_fuzz_pick(state, max_len)
  let sb = StringBuilder()
  for _ in 0..<len {
    state = cdxj_fuzz_next(state)
    sb.write_char(
      cdxj_fuzz_char_at(charset, cdxj_fuzz_pick(state, charset.length())),
    )
  }
  sb.to_string()
}

///|
fn cdxj_fuzz_timestamp(seed : UInt64) -> String {
  let mut state = seed
  state = cdxj_fuzz_next(state)
  let year = 1970 + cdxj_fuzz_pick(state, 80)
  state = cdxj_fuzz_next(state)
  let month = 1 + cdxj_fuzz_pick(state, 12)
  state = cdxj_fuzz_next(state)
  let day = 1 + cdxj_fuzz_pick(state, 28)
  state = cdxj_fuzz_next(state)
  let hour = cdxj_fuzz_pick(state, 24)
  state = cdxj_fuzz_next(state)
  let minute = cdxj_fuzz_pick(state, 60)
  state = cdxj_fuzz_next(state)
  let second = cdxj_fuzz_pick(state, 60)
  let pad2 = fn(v : Int32) -> String {
    if v < 10 {
      "0" + v.to_string()
    } else {
      v.to_string()
    }
  }
  let pad4 = fn(v : Int32) -> String {
    if v < 10 {
      "000" + v.to_string()
    } else if v < 100 {
      "00" + v.to_string()
    } else if v < 1000 {
      "0" + v.to_string()
    } else {
      v.to_string()
    }
  }
  pad4(year) +
  pad2(month) +
  pad2(day) +
  pad2(hour) +
  pad2(minute) +
  pad2(second)
}

///|
fn cdxj_fuzz_epoch(ts : String) -> Int64? {
  if ts.length() != 14 {
    return None
  }
  let parse2 = fn(start : Int32) -> Int32? {
    let mut acc = 0
    for i in start..<(start + 2) {
      let c = ts[i].to_int()
      if c < 48 || c > 57 {
        return None
      }
      acc = acc * 10 + (c - 48)
    }
    Some(acc)
  }
  let mut year = 0
  for i in 0..<4 {
    let c = ts[i].to_int()
    if c < 48 || c > 57 {
      return None
    }
    year = year * 10 + (c - 48)
  }
  let month = parse2(4).unwrap()
  let day = parse2(6).unwrap()
  let hour = parse2(8).unwrap()
  let minute = parse2(10).unwrap()
  let second = parse2(12).unwrap()
  let y = if month <= 2 { (year - 1).to_int64() } else { year.to_int64() }
  let era = if y >= 0L { y / 400L } else { (y - 399L) / 400L }
  let yoe = y - era * 400L
  let adj_m = month + (if month > 2 { -3 } else { 9 })
  let doy = (153L * adj_m.to_int64() + 2L) / 5L + day.to_int64() - 1L
  let doe = yoe * 365L + yoe / 4L - yoe / 100L + doy
  let days = era * 146097L + doe - 719468L
  Some(
    days * 86400L +
    hour.to_int64() * 3600L +
    minute.to_int64() * 60L +
    second.to_int64(),
  )
}

///|
fn cdxj_fuzz_compare(a : @cdxj.CdxjEntry, b : @cdxj.CdxjEntry) -> Int32 {
  let cs = a.surt.lexical_compare(b.surt)
  if cs != 0 {
    return cs
  }
  let ct = a.timestamp.lexical_compare(b.timestamp)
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
    state = cdxj_fuzz_next(state)
    let line = cdxj_fuzz_random_string(state, 60, charset)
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
  // Structured malformed lines must fail closed without panicking.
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
        // Only the null-status line is valid among the malformed list.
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
    state = cdxj_fuzz_next(state)
    let surt = cdxj_fuzz_safe_token(state, 24)
    state = cdxj_fuzz_next(state)
    let timestamp = cdxj_fuzz_timestamp(state)
    state = cdxj_fuzz_next(state)
    let url = "https://example.org/" +
      cdxj_fuzz_random_string(state, 30, value_chars)
    state = cdxj_fuzz_next(state)
    let mime = if (state & 1UL) == 0UL {
      Some(cdxj_fuzz_random_string(state, 16, value_chars))
    } else {
      None
    }
    state = cdxj_fuzz_next(state)
    let status = if (state & 1UL) == 0UL {
      Some(cdxj_fuzz_pick(state, 600))
    } else {
      None
    }
    state = cdxj_fuzz_next(state)
    let digest = if (state & 1UL) == 0UL {
      Some(cdxj_fuzz_random_string(state, 20, value_chars))
    } else {
      None
    }
    state = cdxj_fuzz_next(state)
    let filename = cdxj_fuzz_random_string(state, 20, value_chars)
    state = cdxj_fuzz_next(state)
    let warc_type = cdxj_fuzz_random_string(state, 12, value_chars)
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
    state = cdxj_fuzz_next(state)
    let n = 1 + cdxj_fuzz_pick(state, 30)
    for i in 0..<n {
      state = cdxj_fuzz_next(state)
      let si = cdxj_fuzz_pick(state, surts.length())
      state = cdxj_fuzz_next(state)
      let ts = cdxj_fuzz_timestamp(state)
      state = cdxj_fuzz_next(state)
      let status = if (state & 1UL) == 0UL {
        Some(200 + cdxj_fuzz_pick(state, 5))
      } else {
        None
      }
      state = cdxj_fuzz_next(state)
      let digest = if (state & 1UL) == 0UL {
        Some("sha256:" + cdxj_fuzz_safe_token(state, 12))
      } else {
        None
      }
      state = cdxj_fuzz_next(state)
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
      assert_true(cdxj_fuzz_compare(sorted[i - 1], sorted[i]) <= 0)
    }
    // Reversing input must produce the same index because offsets are unique.
    let rev : Array[@cdxj.CdxjEntry] = []
    for i in 0..<entries.length() {
      rev.push(entries[entries.length() - 1 - i])
    }
    assert_eq(@cdxj.CdxjIndex::from_entries(rev), idx)
    // Prefix lookup matches brute-force filter in sorted order.
    for prefix in ["", "com,", "com,example)", "com,example)/a", "org,", "zzz"] {
      let expected : Array[@cdxj.CdxjEntry] = []
      for e in sorted {
        if e.surt.has_prefix(prefix) {
          expected.push(e)
        }
      }
      assert_eq(idx.lookup_prefix(prefix), expected)
    }
    // Exact lookup matches brute-force filter by canonical SURT.
    for url in urls {
      let key = @surt.to_surt(url).unwrap()
      let expected : Array[@cdxj.CdxjEntry] = []
      for e in sorted {
        if e.surt == key {
          expected.push(e)
        }
      }
      assert_eq(idx.lookup_exact(url), expected)
    }
    assert_eq(idx.lookup_exact("://invalid"), [])
    // Closest lookup matches brute-force nearest capture with first-in-sorted-order tie break.
    for url in urls {
      let key = @surt.to_surt(url).unwrap()
      let matches : Array[@cdxj.CdxjEntry] = []
      for e in sorted {
        if e.surt == key {
          matches.push(e)
        }
      }
      state = cdxj_fuzz_next(state)
      let target = cdxj_fuzz_timestamp(state)
      let expected : @cdxj.CdxjEntry? = if matches.is_empty() {
        None
      } else {
        let target_sec = cdxj_fuzz_epoch(target).unwrap()
        let mut best = matches[0]
        let mut best_diff = (cdxj_fuzz_epoch(best.timestamp).unwrap() -
        target_sec).abs()
        for i in 1..<matches.length() {
          let diff = (cdxj_fuzz_epoch(matches[i].timestamp).unwrap() -
          target_sec).abs()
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
    state = cdxj_fuzz_next(state)
    let kind = cdxj_fuzz_pick(state, 8)
    let wt = if kind == 0 {
      "response"
    } else if kind == 1 {
      "resource"
    } else if kind == 2 {
      "revisit"
    } else if kind == 3 {
      "conversion"
    } else if kind == 4 {
      "warcinfo"
    } else if kind == 5 {
      "request"
    } else if kind == 6 {
      "metadata"
    } else {
      "continuation"
    }
    state = cdxj_fuzz_next(state)
    let uri = if (state & 7UL) == 0UL {
      cdxj_fuzz_random_string(state, 20, uri_chars)
    } else {
      "https://example.org/" + cdxj_fuzz_safe_token(state, 12)
    }
    state = cdxj_fuzz_next(state)
    let date = if (state & 7UL) == 0UL {
      cdxj_fuzz_random_string(state, 24, date_chars)
    } else {
      let ts = cdxj_fuzz_timestamp(state)
      ts[0:4].to_owned() +
      "-" +
      ts[4:6].to_owned() +
      "-" +
      ts[6:8].to_owned() +
      "T" +
      ts[8:10].to_owned() +
      ":" +
      ts[10:12].to_owned() +
      ":" +
      ts[12:14].to_owned() +
      "Z"
    }
    state = cdxj_fuzz_next(state)
    let payload_kind = cdxj_fuzz_pick(state, 5)
    let payload = if payload_kind == 0 {
      b"HTTP/1.1 200 OK\r\nContent-Type: text/html\r\n\r\nbody"
    } else if payload_kind == 1 {
      b"HTTP/1.1 404 Not Found\r\n\r\n"
    } else if payload_kind == 2 {
      b"not-http-payload"
    } else if payload_kind == 3 {
      b""
    } else {
      b"HTTP/1.1 302 Found\r\nLocation: https://example.org/next\r\nContent-Type: text/plain; charset=utf-8\r\n\r\n"
    }
    state = cdxj_fuzz_next(state)
    let warc_ct = if (state & 1UL) == 0UL {
      Some("application/http; msgtype=response")
    } else if (state & 2UL) == 0UL {
      Some("text/plain; charset=utf-8")
    } else {
      None
    }
    state = cdxj_fuzz_next(state)
    let has_pd = (state & 1UL) == 0UL
    state = cdxj_fuzz_next(state)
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
        assert_eq(e.warc_type, wt)
        assert_eq(e.filename, "fuzz.warc")
        assert_eq(e.length, rec.record_length)
        assert_eq(e.offset, rec.offset)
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
        // Only indexable types with valid target URI and valid WARC-Date can be indexed.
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
