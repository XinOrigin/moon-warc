///|
fn vf_next(s : UInt64) -> UInt64 {
  s * 6364136223846793005UL + 1442695040888963407UL
}

///|
fn vf_pick(s : UInt64, n : Int32) -> Int32 {
  if n <= 0 {
    0
  } else {
    ((s >> 33) & 0x7fffffffUL).to_int() % n
  }
}

///|
fn vf_bytes(len : Int32, seed : UInt64) -> Bytes {
  let mut st = seed
  Bytes::makei(len, fn(_i) {
    st = vf_next(st)
    ((st >> 33) & 0xffUL).to_int().to_byte()
  })
}

///|
fn vf_flip(b : Bytes, idx : Int32, rep : Byte) -> Bytes {
  Bytes::makei(b.length(), fn(j) { if j == idx { rep } else { b[j] } })
}

///|
fn vf_ascii(seed : UInt64, max_len : Int32, charset : String) -> String {
  let mut st = vf_next(seed)
  let len = vf_pick(st, max_len + 1)
  let sb = StringBuilder()
  for _ in 0..<len {
    st = vf_next(st)
    sb.write_char(
      charset[vf_pick(st, charset.length())].to_int().to_char().unwrap(),
    )
  }
  sb.to_string()
}

///|
fn vf_ascii_bytes(s : String) -> Bytes {
  Bytes::makei(s.length(), fn(i) { s[i].to_int().to_byte() })
}

///|
fn vf_chunked_encode(chunks : Array[Bytes]) -> Bytes {
  let buf = @buffer.Buffer()
  for chunk in chunks {
    buf.write_bytesview(vf_ascii_bytes(chunk.length().to_string(radix=16))[:])
    buf.write_bytesview(b"\r\n")
    buf.write_bytesview(chunk[:])
    buf.write_bytesview(b"\r\n")
  }
  buf.write_bytesview(b"0\r\n\r\n")
  buf.to_bytes()
}

///|
fn vf_http_response(
  status : Int32,
  ct : String,
  body : Bytes,
  chunked : Bool,
  seed : UInt64,
) -> (Bytes, Bytes) {
  let te = if chunked { "Transfer-Encoding: chunked\r\n" } else { "" }
  let head = "HTTP/1.1 \{status.to_string()} OK\r\nContent-Type: \{ct}\r\n\{te}\r\n"
  let hb = vf_ascii_bytes(head)
  if chunked {
    let chunks : Array[Bytes] = []
    let mut pos = 0
    let mut st = seed
    while pos < body.length() {
      st = vf_next(st)
      let take = 1 + vf_pick(st, body.length() - pos)
      chunks.push(body[pos:pos + take].to_owned())
      pos = pos + take
    }
    (hb + vf_chunked_encode(chunks), body)
  } else {
    (hb + body, body)
  }
}

///|
fn vf_valid_archive(
  seed : UInt64,
  n_records : Int32,
) -> Array[@codec.WarcRecord] {
  let mut st = seed
  let records : Array[@codec.WarcRecord] = []
  let ids : Array[String] = []
  let uris : Array[String] = []
  let cs = "abcdefghijklmnopqrstuvwxyz0123456789-_"
  for i in 0..<n_records {
    st = vf_next(st)
    ids.push("<u:\{i.to_string()}>")
    st = vf_next(st)
    uris.push("https://e" + vf_ascii(st, 12, cs))
  }
  for i in 0..<n_records {
    st = vf_next(st)
    let kind = vf_pick(st, 6)
    if kind == 0 {
      records.push(wi(ids[i], vf_bytes(vf_pick(st, 40), st)))
    } else if kind == 1 {
      let p = vf_bytes(vf_pick(st, 60), st)
      records.push(
        rx(ids[i], uris[i], p, [
          ("WARC-Block-Digest", dg(p, "sha256")),
          ("WARC-Payload-Digest", dg(p, "sha256")),
        ]),
      )
    } else if kind == 2 {
      let body = vf_bytes(vf_pick(st, 50), st)
      st = vf_next(st)
      let ch = (st & 1UL) == 0UL
      let (raw, entity) = vf_http_response(200, "text/plain", body, ch, st)
      records.push(rp(ids[i], uris[i], raw, dg(entity, "sha256")))
    } else if kind == 3 {
      let body = vf_bytes(vf_pick(st, 40), st)
      let raw = b"POST /submit HTTP/1.1\r\nHost: e\r\nContent-Length: " +
        vf_ascii_bytes(body.length().to_string()) +
        b"\r\n\r\n" +
        body
      records.push(rqp(ids[i], uris[i], raw, dg(body, "sha256")))
    } else if kind == 4 {
      let body = vf_bytes(vf_pick(st, 30), st)
      let bd = dg(body, "sha256")
      let x : F = [("Content-Type", "text/plain")]
      x.push(("WARC-Block-Digest", bd))
      x.push(("WARC-Payload-Digest", bd))
      if i > 0 {
        x.push(("WARC-Refers-To", ids[i - 1]))
      }
      records.push(rc("conversion", ids[i], body, uris[i], x))
    } else {
      let full = vf_bytes(20 + vf_pick(st, 30), st)
      let split = 1 + vf_pick(st, full.length() - 1)
      let first = full[0:split].to_owned()
      let second = full[split:full.length()].to_owned()
      let origin_id = ids[i]
      let cont_id = "<u:\{i.to_string()}-c>"
      let x : F = [
        ("Content-Type", "application/octet-stream"),
        ("WARC-Segment-Number", "1"),
      ]
      x.push(("WARC-Block-Digest", dg(first, "sha256")))
      x.push(("WARC-Payload-Digest", dg(full, "sha256")))
      records.push(rx(ids[i], uris[i], first, x))
      let y : F = [("WARC-Segment-Total-Length", full.length().to_string())]
      y.push(("WARC-Block-Digest", dg(second, "sha256")))
      records.push(ctx(cont_id, origin_id, "2", uris[i], second, y))
    }
  }
  records
}

///|
test "validate fuzz: strict/compat diagnostics correspondence and invariants on random records" {
  let mut s = 0x123456789abcdef0UL
  let types = [
    "warcinfo", "response", "request", "resource", "revisit", "metadata", "conversion",
    "continuation", "extension-x",
  ]
  let payloads = [
    b"", b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\n\r\nbody", b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nHello\r\n0\r\n\r\n",
    b"GET / HTTP/1.1\r\nHost: e\r\n\r\n",
  ]
  for round in 0..<250 {
    s = vf_next(s)
    let n = 1 + vf_pick(s, 5)
    let rs : Array[@codec.WarcRecord] = []
    for i in 0..<n {
      s = vf_next(s)
      let wt = types[vf_pick(s, types.length())]
      let f : F = []
      if (s & 7UL) != 0UL {
        f.push(("WARC-Type", wt))
      }
      s = vf_next(s)
      let ik = vf_pick(s, 5)
      if ik != 0 {
        let id = if ik == 1 && i > 0 {
          "<u:d\{round.to_string()}>"
        } else if ik == 2 {
          "not-angle-wrapped"
        } else {
          "<u:\{round.to_string()}-\{i.to_string()}>"
        }
        f.push(("WARC-Record-ID", id))
      }
      s = vf_next(s)
      let dk = vf_pick(s, 5)
      let dates = [
        "2026-12-24T10:00:0\{i.to_string()}Z",
        "2026-02-30T00:00:00Z",
        "not-a-date",
        "not-a-date",
      ]
      if dk != 0 {
        f.push(("WARC-Date", dates[dk - 1]))
      }
      s = vf_next(s)
      let pk = vf_pick(s, 6)
      let p = if pk < 4 { payloads[pk] } else { vf_bytes(vf_pick(s, 30), s) }
      s = vf_next(s)
      if (s & 3UL) != 0UL {
        let uri = if (s & 4UL) == 0UL {
          "https://e\{i.to_string()}"
        } else if (s & 8UL) == 0UL {
          ""
        } else {
          "not a uri"
        }
        f.push(("WARC-Target-URI", uri))
      }
      s = vf_next(s)
      if (s & 1UL) == 0UL {
        f.push(("Content-Type", "application/http; msgtype=response"))
      }
      s = vf_next(s)
      let ck = vf_pick(s, 4)
      if ck == 0 {
        f.push(("Content-Length", p.length().to_string()))
      } else if ck == 1 {
        f.push(("Content-Length", (p.length() + 3).to_string()))
      } else if ck == 2 {
        f.push(("Content-Length", "not-a-number"))
      }
      s = vf_next(s)
      let bk = vf_pick(s, 5)
      let bds = [
        ("WARC-Block-Digest", dg(p, "sha256")),
        ("WARC-Block-Digest", dg(b"wrong", "sha256")),
        ("WARC-Block-Digest", "sha999:deadbeef"),
        ("WARC-Block-Digest", "bad-digest"),
      ]
      if bk > 0 {
        f.push(bds[bk - 1])
      }
      s = vf_next(s)
      let qk = vf_pick(s, 6)
      let pds = [
        ("WARC-Payload-Digest", dg(p, "sha256")),
        ("WARC-Payload-Digest", dg(b"wrong", "sha256")),
        ("WARC-Payload-Digest", "sha999:deadbeef"),
        ("WARC-Payload-Digest", "bad-digest"),
        ("WARC-Payload-Digest", dg(b"Hello", "sha1")),
      ]
      if qk > 0 {
        f.push(pds[qk - 1])
      }
      let extras : Array[(UInt64, String, String)] = [
        (3UL, "WARC-Refers-To", "<u:\{round.to_string()}>"),
        (3UL, "WARC-Profile", ip),
        (7UL, "WARC-Truncated", "length"),
        (7UL, "WARC-Segment-Number", "1"),
        (7UL, "WARC-Segment-Origin-ID", "<u:\{round.to_string()}-0>"),
        (7UL, "WARC-Segment-Total-Length", "10"),
        (7UL, "WARC-Concurrent-To", "<u:\{round.to_string()}-0>"),
      ]
      for e in extras {
        s = vf_next(s)
        if (s & e.0) == 0UL {
          f.push((e.1, e.2))
        }
      }
      let r = mk(f, p)
      rs.push({ ..r, offset: (i * 1000).to_int64(), })
    }
    let a = @validate.validate_archive(rs)
    let so = @validate.ValidationOptions::strict()
    let co = @validate.ValidationOptions::compat()
    assert_eq(a, @validate.validate_archive_with_options(rs, so))
    let b = @validate.validate_archive_compat(rs)
    assert_eq(b, @validate.validate_archive_with_options(rs, co))
    assert_eq(a.record_count, rs.length())
    assert_eq(b.record_count, rs.length())
    assert_eq(a.error_count + a.warning_count, a.diagnostics.length())
    assert_eq(b.error_count + b.warning_count, b.diagnostics.length())
    assert_eq(a.is_valid(), a.error_count == 0)
    assert_eq(b.is_valid(), b.error_count == 0)
    assert_eq(a.diagnostics.length(), b.diagnostics.length())
    let mut rc = 0
    for i in 0..<a.diagnostics.length() {
      let x = a.diagnostics[i]
      let y = b.diagnostics[i]
      assert_eq(x.code, y.code)
      assert_eq(x.record_index, y.record_index)
      assert_eq(x.offset, y.offset)
      assert_true(x.record_index >= 0 && x.record_index < rs.length())
      assert_eq(x.offset, rs[x.record_index].offset)
      if x.code == "PAYLOAD_DIGEST_MATCHES_RAW_CHUNKED" {
        rc = rc + 1
        assert_eq(x.severity, @validate.Error)
        assert_eq(y.severity, @validate.Warning)
      } else {
        assert_eq(x.severity, y.severity)
        assert_eq(x.message, y.message)
      }
    }
    assert_eq(a.error_count - b.error_count, rc)
    assert_eq(b.warning_count - a.warning_count, rc)
    let z = @validate.resolve_revisits(rs)
    let rv = Some(@header.Revisit)
    let vc = rs.iter().filter(fn(r) { r.header.warc_type() == rv }).count()
    assert_eq(z.length(), vc)
    for r in z {
      assert_true(r.revisit_index >= 0 && r.revisit_index < rs.length())
      if r.target_index is Some(ti) {
        assert_true(ti >= 0 && ti < rs.length())
      }
    }
  }
}

///|
test "validate fuzz: generated valid archives pass strict/compat and lenient parsing cleanly" {
  let mut state = 0xabcdef0123456789UL
  for round in 0..<60 {
    state = vf_next(state)
    let n = 1 + vf_pick(state, 4)
    let records = vf_valid_archive(state, n)
    let wire = @codec.encode_all(records, auto_digest=true)
    let parsed = @codec.parse_all(wire).unwrap()
    let strict = @validate.validate_archive(parsed)
    if strict.error_count != 0 || strict.warning_count != 0 {
      let msgs = strict.diagnostics
        .map(fn(d) { d.code + ":" + d.message })
        .join(" | ")
      fail("valid generated archive produced diagnostics: " + msgs)
    }
    ignore(okc(parsed))
    let lenient = @validate.parse_archive_lenient(wire)
    assert_true(lenient.complete)
    assert_eq(lenient.diagnostics.length(), 0)
    assert_eq(lenient.records.length(), parsed.length())
    let gz = @codec.encode_all_gz(records)
    let gz_lenient = @validate.parse_archive_gz_lenient(gz)
    assert_true(gz_lenient.complete)
    assert_eq(gz_lenient.diagnostics.length(), 0)
    assert_eq(gz_lenient.records.length(), parsed.length())
    ignore(round)
  }
}

///|
test "validate fuzz: raw-chunked payload digest strict/compat matrix across algorithms and statuses" {
  let algorithms = ["md5", "sha1", "sha256", "sha384", "sha512"]
  let mut state = 0x0f1e2d3c4b5a6978UL
  for round in 0..<80 {
    state = vf_next(state)
    let body = vf_bytes(1 + vf_pick(state, 60), state)
    state = vf_next(state)
    let st = if (state & 1UL) == 0UL { 200 } else { 404 }
    let (raw, entity) = vf_http_response(st, "text/plain", body, true, state)
    state = vf_next(state)
    let algo = algorithms[vf_pick(state, algorithms.length())]
    let split = raw.find(b"\r\n\r\n").map(fn(p) { p + 4 }).unwrap_or(0)
    let chunked_body = raw[split:raw.length()].to_owned()
    let digest_raw = dg(chunked_body, algo)
    let digest_entity = dg(entity, algo)
    let digest_wrong = dg(b"neither", algo)
    let make = fn(pd : String) {
      rpx("<u:r>", "https://e\{round.to_string()}", raw, [
        ("WARC-Block-Digest", dg(raw, "sha256")),
        ("WARC-Payload-Digest", pd),
      ])
    }
    let sr = bad1([make(digest_raw)], "PAYLOAD_DIGEST_MATCHES_RAW_CHUNKED")
    assert_eq(cc(sr, "PAYLOAD_DIGEST_MISMATCH"), 0)
    let cr = warn1c([make(digest_raw)], "PAYLOAD_DIGEST_MATCHES_RAW_CHUNKED")
    assert_eq(cr.diagnostics[0].severity, @validate.Warning)
    ignore(ok([make(digest_entity)]))
    ignore(okc([make(digest_entity)]))
    ignore(bad1([make(digest_wrong)], "PAYLOAD_DIGEST_MISMATCH"))
    let cw = bad1c([make(digest_wrong)], "PAYLOAD_DIGEST_MISMATCH")
    assert_eq(cc(cw, "PAYLOAD_DIGEST_MATCHES_RAW_CHUNKED"), 0)
  }
}

///|
fn vf_check_lenient(
  rs : @validate.LenientParseResult,
  strict : Result[Array[@codec.WarcRecord], @codec.CodecError],
  full : Array[@codec.WarcRecord],
  check_prefix : Bool,
) -> Unit raise {
  if rs.complete {
    let recs = strict.unwrap()
    assert_eq(rs.records.length(), recs.length())
    assert_eq(rs.diagnostics.length(), 0)
  } else {
    assert_eq(rs.diagnostics.length(), 1)
    assert_eq(rs.diagnostics[0].severity, @validate.Error)
    let c = rs.diagnostics[0].code
    assert_true(c == "TRUNCATED_ARCHIVE" || c == "PARSE_ERROR")
    if check_prefix {
      assert_true(rs.records.length() <= full.length())
      for i in 0..<rs.records.length() {
        assert_eq(rs.records[i].header.record_id(), full[i].header.record_id())
        assert_eq(rs.records[i].payload, full[i].payload)
      }
    }
  }
}

///|
test "validate fuzz: lenient parse completeness and prefix invariants on truncation and random bytes" {
  let mut state = 0xfeedfacecafebeefUL
  for round in 0..<40 {
    state = vf_next(state)
    let n = 1 + vf_pick(state, 4)
    let records = vf_valid_archive(state, n)
    let wire = @codec.encode_all(records, auto_digest=true)
    let full = @codec.parse_all(wire).unwrap()
    let fl = @validate.parse_archive_lenient(wire)
    assert_true(fl.complete)
    assert_eq(fl.diagnostics.length(), 0)
    assert_eq(fl.records.length(), full.length())
    let gz = @codec.encode_all_gz(records)
    let gl = @validate.parse_archive_gz_lenient(gz)
    assert_true(gl.complete)
    assert_eq(gl.diagnostics.length(), 0)
    assert_eq(gl.records.length(), full.length())
    for _ in 0..<8 {
      state = vf_next(state)
      let cut = vf_pick(state, wire.length())
      let tr = wire[0:cut]
      let a = @validate.parse_archive_lenient(tr)
      let b = @codec.parse_all(tr)
      vf_check_lenient(a, b, full, true)
      state = vf_next(state)
      let gz_cut = vf_pick(state, gz.length())
      let gz_tr = gz[0:gz_cut]
      let a = @validate.parse_archive_gz_lenient(gz_tr)
      let b = @codec.parse_all_gz(gz_tr)
      vf_check_lenient(a, b, full, true)
    }
    for _ in 0..<8 {
      state = vf_next(state)
      let raw = vf_bytes(vf_pick(state, 80), state)
      let a = @validate.parse_archive_lenient(raw)
      let b = @codec.parse_all(raw)
      vf_check_lenient(a, b, full, false)
      let a = @validate.parse_archive_gz_lenient(raw)
      let b = @codec.parse_all_gz(raw)
      vf_check_lenient(a, b, full, false)
      if wire.length() > 0 {
        state = vf_next(state)
        let idx = vf_pick(state, wire.length())
        state = vf_next(state)
        let rep = ((state >> 33) & 0xffUL).to_int().to_byte()
        let m = vf_flip(wire, idx, rep)
        let a = @validate.parse_archive_lenient(m)
        let b = @codec.parse_all(m)
        vf_check_lenient(a, b, full, false)
      }
      if gz.length() > 0 {
        state = vf_next(state)
        let idx = vf_pick(state, gz.length())
        state = vf_next(state)
        let rep = ((state >> 33) & 0xffUL).to_int().to_byte()
        let m = vf_flip(gz, idx, rep)
        let a = @validate.parse_archive_gz_lenient(m)
        let b = @codec.parse_all_gz(m)
        vf_check_lenient(a, b, full, false)
      }
    }
    ignore(round)
  }
}

///|
test "validate fuzz: segmented raw-chunked response propagates strict/compat mode" {
  let raw = b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nHello\r\n6\r\n World\r\n0\r\n\r\n"
  let split = raw.find(b"\r\n\r\n").map(fn(p) { p + 4 }).unwrap_or(0)
  let chunked_body = raw[split:raw.length()].to_owned()
  let raw_pd = dg(chunked_body, "sha1")
  let entity_pd = dg(b"Hello World", "sha1")
  let make_segments = fn(pd : String) {
    let cut = 17
    let first = raw[0:cut].to_owned()
    let second = raw[cut:raw.length()].to_owned()
    let f1 : F = [("WARC-Segment-Number", "1")]
    f1.push(("WARC-Payload-Digest", pd))
    f1.push(("WARC-Block-Digest", dg(first, "sha256")))
    let origin = rpx("<u:o>", "https://e", first, f1)
    let f2 : F = [("WARC-Segment-Total-Length", raw.length().to_string())]
    f2.push(("WARC-Block-Digest", dg(second, "sha256")))
    let ct = ctx("<u:c>", "<u:o>", "2", "https://e", second, f2)
    [origin, ct]
  }
  ignore(bad1(make_segments(raw_pd), "PAYLOAD_DIGEST_MATCHES_RAW_CHUNKED"))
  ignore(warn1c(make_segments(raw_pd), "PAYLOAD_DIGEST_MATCHES_RAW_CHUNKED"))
  ignore(ok(make_segments(entity_pd)))
  ignore(okc(make_segments(entity_pd)))
}
