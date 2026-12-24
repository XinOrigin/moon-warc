///|
fn bugprop_cdxj_next(state : UInt64) -> UInt64 {
  state * 6364136223846793005UL + 1442695040888963407UL
}

///|
fn bugprop_cdxj_pick(state : UInt64, n : Int32) -> Int32 {
  if n <= 0 {
    0
  } else {
    ((state >> 33) & 0x7fffffffUL).to_int() % n
  }
}

///|
fn bugprop_cdxj_str(seed : UInt64, max_len : Int32, charset : String) -> String {
  let mut state = seed
  state = bugprop_cdxj_next(state)
  let len = bugprop_cdxj_pick(state, max_len + 1)
  let sb = StringBuilder()
  for _ in 0..<len {
    state = bugprop_cdxj_next(state)
    let idx = bugprop_cdxj_pick(state, charset.length())
    sb.write_char(charset[idx].to_int().to_char().unwrap())
  }
  sb.to_string()
}

///|
fn bugprop_cdxj_pad2(v : Int32) -> String {
  if v < 10 {
    "0" + v.to_string()
  } else {
    v.to_string()
  }
}

///|
fn bugprop_cdxj_pad4(v : Int32) -> String {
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

///|
fn bugprop_cdxj_timestamp(state : UInt64) -> String {
  let mut s = state
  s = bugprop_cdxj_next(s)
  let year = 2000 + bugprop_cdxj_pick(s, 30)
  s = bugprop_cdxj_next(s)
  let month = 1 + bugprop_cdxj_pick(s, 12)
  s = bugprop_cdxj_next(s)
  let day = 1 + bugprop_cdxj_pick(s, 28)
  s = bugprop_cdxj_next(s)
  let hour = bugprop_cdxj_pick(s, 24)
  s = bugprop_cdxj_next(s)
  let minute = bugprop_cdxj_pick(s, 60)
  s = bugprop_cdxj_next(s)
  let second = bugprop_cdxj_pick(s, 60)
  bugprop_cdxj_pad4(year) +
  bugprop_cdxj_pad2(month) +
  bugprop_cdxj_pad2(day) +
  bugprop_cdxj_pad2(hour) +
  bugprop_cdxj_pad2(minute) +
  bugprop_cdxj_pad2(second)
}

///|
fn bugprop_cdxj_line(
  surt : String,
  timestamp : String,
  url : String,
  mime : String?,
  warc_type : String?,
) -> String {
  let sb = StringBuilder()
  sb.write_string("{\"url\":\"")
  sb.write_string(url)
  sb.write_string(
    "\",\"length\":\"42\",\"offset\":\"7\",\"filename\":\"a.warc\"",
  )
  match mime {
    Some(m) => {
      sb.write_string(",\"mime\":\"")
      sb.write_string(m)
      sb.write_string("\"")
    }
    None => ()
  }
  match warc_type {
    Some(t) => {
      sb.write_string(",\"warc-type\":\"")
      sb.write_string(t)
      sb.write_string("\"")
    }
    None => ()
  }
  sb.write_string("}")
  surt + " " + timestamp + " " + sb.to_string()
}

///|
fn bugprop_cdxj_ascii_bytes(s : String) -> Bytes {
  Bytes::makei(s.length(), fn(i) { s[i].to_int().to_byte() })
}

///|
fn bugprop_cdxj_insert(s : String, pos : Int32, ch : Char) -> String {
  let sb = StringBuilder()
  sb.write_string(s[0:pos].to_owned())
  sb.write_char(ch)
  sb.write_string(s[pos:s.length()].to_owned())
  sb.to_string()
}

///|
test "bug v0.8.2 P1-2: from_record revisit always emits warc/revisit MIME" {
  let content_types = [
    "text/html; charset=utf-8", "application/json", "image/png", "application/pdf",
    "text/plain",
  ]
  for seed in 0..<24 {
    let mut state = (seed.to_uint64() + 1UL) * 0x9e3779b97f4a7c15UL
    state = bugprop_cdxj_next(state)
    let ct = content_types[bugprop_cdxj_pick(state, content_types.length())]
    state = bugprop_cdxj_next(state)
    let status = [200, 203, 304, 404][bugprop_cdxj_pick(state, 4)]
    let payload = "HTTP/1.1 \{status.to_string()} OK\r\nContent-Type: \{ct}\r\nContent-Length: 5\r\n\r\nhello"
    let rec = @codec.build_revisit(
      record_id="<urn:uuid:bugprop-revisit-\{seed.to_string()}>",
      date="2026-12-24T00:00:00Z",
      target_uri="https://example.org/revisit/\{seed.to_string()}",
      profile="http://netpreserve.org/warc/1.1/revisit/identical-payload-digest",
      payload_digest="sha256:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA",
      payload=bugprop_cdxj_ascii_bytes(payload),
    )
    let entry = @cdxj.from_record(rec).unwrap()
    assert_eq(entry.mime, Some("warc/revisit"))
    assert_eq(entry.status, Some(status))
    let empty_rec = @codec.build_revisit(
      record_id="<urn:uuid:bugprop-revisit-empty-\{seed.to_string()}>",
      date="2026-12-24T00:00:00Z",
      target_uri="https://example.org/revisit-empty/\{seed.to_string()}",
      profile="http://netpreserve.org/warc/1.1/revisit/identical-payload-digest",
      payload_digest="sha256:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA",
    )
    let empty_entry = @cdxj.from_record(empty_rec).unwrap()
    assert_eq(empty_entry.mime, Some("warc/revisit"))
    assert_eq(empty_entry.status, None)
  }
}

///|
test "bug v0.8.3: parse_line infers revisit warc-type from warc/revisit MIME" {
  let mime_variants = [
    "warc/revisit", "WARC/REVISIT", "Warc/Revisit", " warc/revisit ",
  ]
  for seed in 0..<24 {
    let mut state = (seed.to_uint64() + 3UL) * 0x9e3779b97f4a7c15UL
    state = bugprop_cdxj_next(state)
    let mime = mime_variants[bugprop_cdxj_pick(state, mime_variants.length())]
    let ts = bugprop_cdxj_timestamp(state)
    let line = bugprop_cdxj_line(
      "org,example)/revisit/\{seed.to_string()}",
      ts,
      "https://example.org/revisit/\{seed.to_string()}",
      Some(mime),
      None,
    )
    let entry = @cdxj.parse_line(line).unwrap()
    assert_eq(entry.warc_type, "revisit")
    let other = bugprop_cdxj_line(
      "org,example)/other/\{seed.to_string()}",
      ts,
      "https://example.org/other/\{seed.to_string()}",
      Some("text/html"),
      None,
    )
    assert_eq(@cdxj.parse_line(other).unwrap().warc_type, "response")
    let explicit = bugprop_cdxj_line(
      "org,example)/res/\{seed.to_string()}",
      ts,
      "https://example.org/res/\{seed.to_string()}",
      Some("warc/revisit"),
      Some("resource"),
    )
    assert_eq(@cdxj.parse_line(explicit).unwrap().warc_type, "resource")
  }
}

///|
test "bug PR#25: from_record digest falls back to block digest only for resource/conversion" {
  let types = ["response", "resource", "revisit", "conversion"]
  for seed in 0..<24 {
    let mut state = (seed.to_uint64() + 5UL) * 0x9e3779b97f4a7c15UL
    state = bugprop_cdxj_next(state)
    let wt = types[bugprop_cdxj_pick(state, types.length())]
    state = bugprop_cdxj_next(state)
    let block_digest = "sha256:" +
      bugprop_cdxj_str(state, 52, "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567")
    let payload = if wt == "response" {
      bugprop_cdxj_ascii_bytes("HTTP/1.1 200 OK\r\nContent-Length: 0\r\n\r\n")
    } else {
      b"raw-payload"
    }
    let fields : Array[(String, String)] = [
      ("WARC-Type", wt),
      ("WARC-Record-ID", "<urn:uuid:bugprop-digest-\{seed.to_string()}>"),
      ("WARC-Date", "2026-12-24T00:00:00Z"),
      ("WARC-Target-URI", "https://example.org/digest/\{seed.to_string()}"),
      ("Content-Type", "text/plain"),
      ("Content-Length", payload.length().to_string()),
      ("WARC-Block-Digest", block_digest),
    ]
    if wt == "revisit" {
      fields.push(
        (
          "WARC-Profile", "http://netpreserve.org/warc/1.1/revisit/identical-payload-digest",
        ),
      )
    }
    let rec = @codec.make_record(@header.Warc1_1, fields, payload)
    let entry = @cdxj.from_record(rec).unwrap()
    if wt == "resource" || wt == "conversion" {
      assert_eq(entry.digest, Some(block_digest))
    } else {
      assert_eq(entry.digest, None)
    }
  }
}

///|
test "bug PR#35: parse_line rejects unsafe SURT tokens and invalid timestamps" {
  let surt_chars = "abcdefghijklmnopqrstuvwxyz0123456789,)/-._~"
  let bad_controls = "\u0001\u0002\t\u001f\u007f"
  for seed in 0..<24 {
    let mut state = (seed.to_uint64() + 7UL) * 0x9e3779b97f4a7c15UL
    state = bugprop_cdxj_next(state)
    let surt = "org,example)/" + bugprop_cdxj_str(state, 8, surt_chars)
    let ts = bugprop_cdxj_timestamp(state)
    state = bugprop_cdxj_next(state)
    let frac_len = bugprop_cdxj_pick(state, 4)
    let frac = bugprop_cdxj_str(state, frac_len, "0123456789")
    let full_ts = if frac.length() == frac_len {
      ts + frac
    } else {
      ts + "0".repeat(frac_len)
    }
    let line = bugprop_cdxj_line(
      surt,
      full_ts,
      "https://example.org/x",
      Some("text/html"),
      Some("response"),
    )
    let entry = @cdxj.parse_line(line).unwrap()
    assert_eq(entry.surt, surt)
    assert_eq(entry.timestamp, full_ts)
    assert_eq(entry.url, "https://example.org/x")
    // Control characters inside the SURT token are rejected.
    state = bugprop_cdxj_next(state)
    let bad = bad_controls[bugprop_cdxj_pick(state, bad_controls.length())]
      .to_int()
      .to_char()
      .unwrap()
    state = bugprop_cdxj_next(state)
    let pos = bugprop_cdxj_pick(state, surt.length() + 1)
    let bad_surt = bugprop_cdxj_insert(surt, pos, bad)
    let bad_line = bugprop_cdxj_line(
      bad_surt,
      full_ts,
      "https://example.org/x",
      Some("text/html"),
      Some("response"),
    )
    assert_true(@cdxj.parse_line(bad_line) is Err(@cdxj.InvalidLineFormat(_)))
    // Invalid timestamps: wrong length, non-digit, or invalid calendar.
    let invalid_ts = [
      ts[0:13].to_owned(),
      ts + "0000",
      "20261301000000",
      "20260230000000",
      "20260101240000",
      "20260101006000",
      "20260101000060",
      "2026010100000x",
    ]
    for bad_ts in invalid_ts {
      let bad_ts_line = bugprop_cdxj_line(
        surt,
        bad_ts,
        "https://example.org/x",
        Some("text/html"),
        Some("response"),
      )
      assert_true(
        @cdxj.parse_line(bad_ts_line) is Err(@cdxj.InvalidLineFormat(_)),
      )
    }
  }
}
