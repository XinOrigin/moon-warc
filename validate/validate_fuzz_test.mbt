///|
fn vf_next(state : UInt64) -> UInt64 {
  state * 6364136223846793005UL + 1442695040888963407UL
}

///|
fn vf_pick(state : UInt64, n : Int32) -> Int32 {
  if n <= 0 {
    0
  } else {
    ((state >> 33) & 0x7fffffffUL).to_int() % n
  }
}

///|
fn vf_bytes(len : Int32, seed : UInt64) -> Bytes {
  let mut state = seed
  Bytes::makei(len, fn(_i) {
    state = vf_next(state)
    ((state >> 33) & 0xffUL).to_int().to_byte()
  })
}

///|
fn vf_ascii(seed : UInt64, max_len : Int32, charset : String) -> String {
  let mut state = seed
  state = vf_next(state)
  let len = vf_pick(state, max_len + 1)
  let sb = StringBuilder()
  for _ in 0..<len {
    state = vf_next(state)
    let idx = vf_pick(state, charset.length())
    sb.write_char(charset[idx].to_int().to_char().unwrap())
  }
  sb.to_string()
}

///|
fn vf_count_code(report : @validate.ValidationReport, code : String) -> Int32 {
  let mut count = 0
  for d in report.diagnostics {
    if d.code == code {
      count = count + 1
    }
  }
  count
}

///|
fn vf_ascii_bytes(s : String) -> Bytes {
  Bytes::makei(s.length(), fn(i) { s[i].to_int().to_byte() })
}

///|
fn vf_chunked_encode(chunks : Array[Bytes], ext : String) -> Bytes {
  let buf = @buffer.Buffer()
  for chunk in chunks {
    let hex = chunk.length().to_string(radix=16)
    buf.write_bytesview(vf_ascii_bytes(hex)[:])
    if !ext.is_empty() {
      buf.write_bytesview(vf_ascii_bytes(";" + ext)[:])
    }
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
  content_type : String,
  body : Bytes,
  chunked : Bool,
  seed : UInt64,
) -> (Bytes, Bytes) {
  let head = "HTTP/1.1 " +
    status.to_string() +
    " OK\r\nContent-Type: " +
    content_type +
    "\r\n" +
    (if chunked { "Transfer-Encoding: chunked\r\n" } else { "" }) +
    "\r\n"
  let head_bytes = vf_ascii_bytes(head)
  if chunked {
    let chunks : Array[Bytes] = []
    let mut pos = 0
    let mut state = seed
    while pos < body.length() {
      state = vf_next(state)
      let take = 1 + vf_pick(state, body.length() - pos)
      chunks.push(body[pos:pos + take].to_owned())
      pos = pos + take
    }
    let raw_body = vf_chunked_encode(chunks, "")
    (head_bytes + raw_body, body)
  } else {
    (head_bytes + body, body)
  }
}

///|
fn vf_valid_archive(
  seed : UInt64,
  n_records : Int32,
) -> Array[@codec.WarcRecord] {
  let mut state = seed
  let records : Array[@codec.WarcRecord] = []
  let ids : Array[String] = []
  let uris : Array[String] = []
  for i in 0..<n_records {
    state = vf_next(state)
    let id = "<urn:uuid:vf-\{seed.to_string()}-\{i.to_string()}>"
    ids.push(id)
    state = vf_next(state)
    let uri = "https://example.org/vf/" +
      vf_ascii(state, 12, "abcdefghijklmnopqrstuvwxyz0123456789-_")
    uris.push(uri)
  }
  for i in 0..<n_records {
    state = vf_next(state)
    let kind = vf_pick(state, 6)
    let date = "2026-12-24T10:00:" +
      (if i < 10 { "0" + i.to_string() } else { i.to_string() }) +
      "Z"
    if kind == 0 {
      let payload = vf_bytes(vf_pick(state, 40), state)
      records.push(@codec.build_warcinfo(record_id=ids[i], date~, payload))
    } else if kind == 1 {
      let payload = vf_bytes(vf_pick(state, 60), state)
      let ct = if (state & 1UL) == 0UL {
        "text/plain"
      } else {
        "application/octet-stream"
      }
      let rec = @codec.build_resource(
        record_id=ids[i],
        date~,
        target_uri=uris[i],
        content_type=ct,
        payload,
      )
      let h = rec.header
        .with_field(
          "WARC-Block-Digest",
          @digest.format_warc_digest_sha256(payload),
        )
        .with_field(
          "WARC-Payload-Digest",
          @digest.format_warc_digest_sha256(payload),
        )
      records.push(@codec.make_record(h.version, h.fields, payload))
    } else if kind == 2 {
      let body = vf_bytes(vf_pick(state, 50), state)
      state = vf_next(state)
      let chunked = (state & 1UL) == 0UL
      let (raw, entity) = vf_http_response(
        200, "text/plain", body, chunked, state,
      )
      let rec = @codec.build_response(
        record_id=ids[i],
        date~,
        target_uri=uris[i],
        raw,
      )
      let h = rec.header
        .with_field("WARC-Block-Digest", @digest.format_warc_digest_sha256(raw))
        .with_field(
          "WARC-Payload-Digest",
          @digest.format_warc_digest_sha256(entity),
        )
      records.push(@codec.make_record(h.version, h.fields, raw))
    } else if kind == 3 {
      let body = vf_bytes(vf_pick(state, 40), state)
      let raw = b"POST /submit HTTP/1.1\r\nHost: example.org\r\nContent-Length: " +
        vf_ascii_bytes(body.length().to_string()) +
        b"\r\n\r\n" +
        body
      let rec = @codec.build_request(
        record_id=ids[i],
        date~,
        target_uri=uris[i],
        raw,
      )
      let h = rec.header
        .with_field("WARC-Block-Digest", @digest.format_warc_digest_sha256(raw))
        .with_field(
          "WARC-Payload-Digest",
          @digest.format_warc_digest_sha256(body),
        )
      records.push(@codec.make_record(h.version, h.fields, raw))
    } else if kind == 4 {
      let body = vf_bytes(vf_pick(state, 30), state)
      let rec = if i > 0 {
        @codec.build_conversion(
          record_id=ids[i],
          date~,
          target_uri=uris[i],
          content_type="text/plain",
          refers_to=ids[i - 1],
          body,
        )
      } else {
        @codec.build_conversion(
          record_id=ids[i],
          date~,
          target_uri=uris[i],
          content_type="text/plain",
          body,
        )
      }
      let h = rec.header
        .with_field(
          "WARC-Block-Digest",
          @digest.format_warc_digest_sha256(body),
        )
        .with_field(
          "WARC-Payload-Digest",
          @digest.format_warc_digest_sha256(body),
        )
      records.push(@codec.make_record(h.version, h.fields, body))
    } else {
      // Segmented resource: origin segment 1 + one continuation segment.
      let full = vf_bytes(20 + vf_pick(state, 30), state)
      let split = 1 + vf_pick(state, full.length() - 1)
      let first = full[0:split].to_owned()
      let second = full[split:full.length()].to_owned()
      let origin_id = ids[i]
      let cont_id = "<urn:uuid:vf-cont-\{seed.to_string()}-\{i.to_string()}>"
      let origin_fields : Array[(String, String)] = [
        ("WARC-Type", "resource"),
        ("WARC-Record-ID", origin_id),
        ("WARC-Date", date),
        ("WARC-Target-URI", uris[i]),
        ("Content-Type", "application/octet-stream"),
        ("WARC-Segment-Number", "1"),
        ("WARC-Block-Digest", @digest.format_warc_digest_sha256(first)),
        ("WARC-Payload-Digest", @digest.format_warc_digest_sha256(full)),
        ("Content-Length", first.length().to_string()),
      ]
      let cont_fields : Array[(String, String)] = [
        ("WARC-Type", "continuation"),
        ("WARC-Record-ID", cont_id),
        ("WARC-Date", date),
        ("WARC-Target-URI", uris[i]),
        ("WARC-Segment-Origin-ID", origin_id),
        ("WARC-Segment-Number", "2"),
        ("WARC-Segment-Total-Length", full.length().to_string()),
        ("WARC-Block-Digest", @digest.format_warc_digest_sha256(second)),
        ("Content-Length", second.length().to_string()),
      ]
      records.push(@codec.make_record(@header.Warc1_1, origin_fields, first))
      records.push(@codec.make_record(@header.Warc1_1, cont_fields, second))
    }
  }
  records
}

///|
test "validate fuzz: strict/compat diagnostics correspondence and invariants on random records" {
  let mut state = 0x123456789abcdef0UL
  let type_names = [
    "warcinfo", "response", "request", "resource", "revisit", "metadata", "conversion",
    "continuation", "extension-x",
  ]
  for round in 0..<250 {
    state = vf_next(state)
    let n = 1 + vf_pick(state, 5)
    let records : Array[@codec.WarcRecord] = []
    for i in 0..<n {
      state = vf_next(state)
      let wt = type_names[vf_pick(state, type_names.length())]
      let fields : Array[(String, String)] = []
      if (state & 7UL) != 0UL {
        fields.push(("WARC-Type", wt))
      }
      state = vf_next(state)
      let id_kind = vf_pick(state, 5)
      if id_kind != 0 {
        let id = if id_kind == 1 && i > 0 {
          "<urn:uuid:vf-dup-\{round.to_string()}>"
        } else if id_kind == 2 {
          "not-angle-wrapped"
        } else {
          "<urn:uuid:vf-\{round.to_string()}-\{i.to_string()}>"
        }
        fields.push(("WARC-Record-ID", id))
      }
      state = vf_next(state)
      let date_kind = vf_pick(state, 5)
      if date_kind != 0 {
        let date = if date_kind == 1 {
          "2026-12-24T10:00:0\{i.to_string()}Z"
        } else if date_kind == 2 {
          "2026-02-30T00:00:00Z"
        } else {
          "not-a-date"
        }
        fields.push(("WARC-Date", date))
      }
      state = vf_next(state)
      let payload_kind = vf_pick(state, 6)
      let payload = if payload_kind == 0 {
        b""
      } else if payload_kind == 1 {
        b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\n\r\nbody"
      } else if payload_kind == 2 {
        b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nHello\r\n0\r\n\r\n"
      } else if payload_kind == 3 {
        b"GET / HTTP/1.1\r\nHost: example.org\r\n\r\n"
      } else {
        vf_bytes(vf_pick(state, 30), state)
      }
      state = vf_next(state)
      if (state & 3UL) != 0UL {
        let uri = if (state & 4UL) == 0UL {
          "https://example.org/r-\{i.to_string()}"
        } else if (state & 8UL) == 0UL {
          ""
        } else {
          "not a uri"
        }
        fields.push(("WARC-Target-URI", uri))
      }
      state = vf_next(state)
      if (state & 1UL) == 0UL {
        fields.push(("Content-Type", "application/http; msgtype=response"))
      }
      state = vf_next(state)
      let cl_kind = vf_pick(state, 4)
      if cl_kind == 0 {
        fields.push(("Content-Length", payload.length().to_string()))
      } else if cl_kind == 1 {
        fields.push(("Content-Length", (payload.length() + 3).to_string()))
      } else if cl_kind == 2 {
        fields.push(("Content-Length", "not-a-number"))
      }
      state = vf_next(state)
      let bd_kind = vf_pick(state, 5)
      if bd_kind == 1 {
        fields.push(
          ("WARC-Block-Digest", @digest.format_warc_digest_sha256(payload)),
        )
      } else if bd_kind == 2 {
        fields.push(
          ("WARC-Block-Digest", @digest.format_warc_digest_sha256(b"wrong")),
        )
      } else if bd_kind == 3 {
        fields.push(("WARC-Block-Digest", "sha999:deadbeef"))
      } else if bd_kind == 4 {
        fields.push(("WARC-Block-Digest", "bad-digest"))
      }
      state = vf_next(state)
      let pd_kind = vf_pick(state, 6)
      if pd_kind == 1 {
        fields.push(
          ("WARC-Payload-Digest", @digest.format_warc_digest_sha256(payload)),
        )
      } else if pd_kind == 2 {
        fields.push(
          ("WARC-Payload-Digest", @digest.format_warc_digest_sha256(b"wrong")),
        )
      } else if pd_kind == 3 {
        fields.push(("WARC-Payload-Digest", "sha999:deadbeef"))
      } else if pd_kind == 4 {
        fields.push(("WARC-Payload-Digest", "bad-digest"))
      } else if pd_kind == 5 {
        fields.push(
          ("WARC-Payload-Digest", @digest.format_warc_digest_sha1(b"Hello")),
        )
      }
      state = vf_next(state)
      if (state & 3UL) == 0UL {
        fields.push(("WARC-Refers-To", "<urn:uuid:vf-\{round.to_string()}>"))
      }
      state = vf_next(state)
      if (state & 3UL) == 0UL {
        fields.push(
          (
            "WARC-Profile", "http://netpreserve.org/warc/1.1/revisit/identical-payload-digest",
          ),
        )
      }
      state = vf_next(state)
      if (state & 7UL) == 0UL {
        fields.push(("WARC-Truncated", "length"))
      }
      state = vf_next(state)
      if (state & 7UL) == 0UL {
        fields.push(("WARC-Segment-Number", "1"))
      }
      state = vf_next(state)
      if (state & 7UL) == 0UL {
        fields.push(
          ("WARC-Segment-Origin-ID", "<urn:uuid:vf-\{round.to_string()}-0>"),
        )
      }
      state = vf_next(state)
      if (state & 7UL) == 0UL {
        fields.push(("WARC-Segment-Total-Length", "10"))
      }
      state = vf_next(state)
      if (state & 7UL) == 0UL {
        fields.push(
          ("WARC-Concurrent-To", "<urn:uuid:vf-\{round.to_string()}-0>"),
        )
      }
      let rec = @codec.make_record(@header.Warc1_1, fields, payload)
      records.push({ ..rec, offset: (i * 1000).to_int64(), })
    }
    let strict = @validate.validate_archive(records)
    let strict_opts = @validate.validate_archive_with_options(
      records,
      @validate.ValidationOptions::strict(),
    )
    let compat = @validate.validate_archive_compat(records)
    let compat_opts = @validate.validate_archive_with_options(
      records,
      @validate.ValidationOptions::compat(),
    )
    assert_eq(strict, strict_opts)
    assert_eq(compat, compat_opts)
    assert_eq(strict.record_count, records.length())
    assert_eq(compat.record_count, records.length())
    assert_eq(
      strict.error_count + strict.warning_count,
      strict.diagnostics.length(),
    )
    assert_eq(
      compat.error_count + compat.warning_count,
      compat.diagnostics.length(),
    )
    assert_eq(strict.is_valid(), strict.error_count == 0)
    assert_eq(compat.is_valid(), compat.error_count == 0)
    assert_eq(strict.diagnostics.length(), compat.diagnostics.length())
    let mut raw_chunked_count = 0
    for i in 0..<strict.diagnostics.length() {
      let sd = strict.diagnostics[i]
      let cd = compat.diagnostics[i]
      assert_eq(sd.code, cd.code)
      assert_eq(sd.record_index, cd.record_index)
      assert_eq(sd.offset, cd.offset)
      assert_true(sd.record_index >= 0 && sd.record_index < records.length())
      assert_eq(sd.offset, records[sd.record_index].offset)
      if sd.code == "PAYLOAD_DIGEST_MATCHES_RAW_CHUNKED" {
        raw_chunked_count = raw_chunked_count + 1
        assert_eq(sd.severity, @validate.Error)
        assert_eq(cd.severity, @validate.Warning)
      } else {
        assert_eq(sd.severity, cd.severity)
        assert_eq(sd.message, cd.message)
      }
    }
    assert_eq(strict.error_count - compat.error_count, raw_chunked_count)
    assert_eq(compat.warning_count - strict.warning_count, raw_chunked_count)
    let resolved = @validate.resolve_revisits(records)
    let mut revisit_count = 0
    for rec in records {
      if rec.header.warc_type() == Some(@header.Revisit) {
        revisit_count = revisit_count + 1
      }
    }
    assert_eq(resolved.length(), revisit_count)
    for r in resolved {
      assert_true(r.revisit_index >= 0 && r.revisit_index < records.length())
      match r.target_index {
        Some(ti) => assert_true(ti >= 0 && ti < records.length())
        None => ()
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
    let parsed = match @codec.parse_all(wire) {
      Ok(p) => p
      Err(e) =>
        fail(
          "valid generated archive failed parse: \{Debug::to_repr(e).to_string()}",
        )
    }
    let strict = @validate.validate_archive(parsed)
    if strict.error_count != 0 || strict.warning_count != 0 {
      let msgs : Array[String] = []
      for d in strict.diagnostics {
        msgs.push(d.code + ":" + d.message)
      }
      fail("valid generated archive produced diagnostics: " + msgs.join(" | "))
    }
    let compat = @validate.validate_archive_compat(parsed)
    assert_eq(compat.error_count, 0)
    assert_eq(compat.warning_count, 0)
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
    let status = if (state & 1UL) == 0UL { 200 } else { 404 }
    let (raw, entity) = vf_http_response(
      status, "text/plain", body, true, state,
    )
    state = vf_next(state)
    let algo = algorithms[vf_pick(state, algorithms.length())]
    // Extract the chunked body bytes after the HTTP header terminator.
    let split = match raw.find(b"\r\n\r\n") {
      Some(p) => p + 4
      None => 0
    }
    let chunked_body = raw[split:raw.length()].to_owned()
    let digest_raw = match algo {
      "md5" => "md5:" + @digest.base32_encode(@digest.md5(chunked_body))
      "sha1" => "sha1:" + @digest.base32_encode(@digest.sha1(chunked_body))
      "sha256" =>
        "sha256:" + @digest.base32_encode(@digest.sha256(chunked_body))
      "sha384" =>
        "sha384:" + @digest.base32_encode(@digest.sha384(chunked_body))
      _ => "sha512:" + @digest.base32_encode(@digest.sha512(chunked_body))
    }
    let digest_entity = match algo {
      "md5" => "md5:" + @digest.base32_encode(@digest.md5(entity))
      "sha1" => "sha1:" + @digest.base32_encode(@digest.sha1(entity))
      "sha256" => "sha256:" + @digest.base32_encode(@digest.sha256(entity))
      "sha384" => "sha384:" + @digest.base32_encode(@digest.sha384(entity))
      _ => "sha512:" + @digest.base32_encode(@digest.sha512(entity))
    }
    let digest_wrong = match algo {
      "md5" => "md5:" + @digest.base32_encode(@digest.md5(b"neither"))
      "sha1" => "sha1:" + @digest.base32_encode(@digest.sha1(b"neither"))
      "sha256" => "sha256:" + @digest.base32_encode(@digest.sha256(b"neither"))
      "sha384" => "sha384:" + @digest.base32_encode(@digest.sha384(b"neither"))
      _ => "sha512:" + @digest.base32_encode(@digest.sha512(b"neither"))
    }
    let make = fn(pd : String) {
      @codec.make_record(
        @header.Warc1_1,
        [
          ("WARC-Type", "response"),
          ("WARC-Record-ID", "<urn:uuid:vf-raw-\{round.to_string()}>"),
          ("WARC-Date", "2026-12-24T10:00:00Z"),
          ("WARC-Target-URI", "https://example.org/raw-\{round.to_string()}"),
          ("Content-Type", "application/http; msgtype=response"),
          ("WARC-Block-Digest", @digest.format_warc_digest_sha256(raw)),
          ("WARC-Payload-Digest", pd),
          ("Content-Length", raw.length().to_string()),
        ],
        raw,
      )
    }
    let strict_raw = @validate.validate_archive([make(digest_raw)])
    assert_false(strict_raw.is_valid())
    assert_eq(strict_raw.error_count, 1)
    assert_eq(strict_raw.warning_count, 0)
    assert_eq(
      vf_count_code(strict_raw, "PAYLOAD_DIGEST_MATCHES_RAW_CHUNKED"),
      1,
    )
    assert_eq(vf_count_code(strict_raw, "PAYLOAD_DIGEST_MISMATCH"), 0)
    let compat_raw = @validate.validate_archive_compat([make(digest_raw)])
    assert_true(compat_raw.is_valid())
    assert_eq(compat_raw.error_count, 0)
    assert_eq(compat_raw.warning_count, 1)
    assert_eq(
      vf_count_code(compat_raw, "PAYLOAD_DIGEST_MATCHES_RAW_CHUNKED"),
      1,
    )
    assert_eq(compat_raw.diagnostics[0].severity, @validate.Warning)
    let strict_entity = @validate.validate_archive([make(digest_entity)])
    assert_true(strict_entity.is_valid())
    assert_eq(strict_entity.error_count, 0)
    assert_eq(strict_entity.warning_count, 0)
    let compat_entity = @validate.validate_archive_compat([make(digest_entity)])
    assert_true(compat_entity.is_valid())
    assert_eq(compat_entity.error_count, 0)
    assert_eq(compat_entity.warning_count, 0)
    let strict_wrong = @validate.validate_archive([make(digest_wrong)])
    assert_false(strict_wrong.is_valid())
    assert_eq(vf_count_code(strict_wrong, "PAYLOAD_DIGEST_MISMATCH"), 1)
    let compat_wrong = @validate.validate_archive_compat([make(digest_wrong)])
    assert_false(compat_wrong.is_valid())
    assert_eq(compat_wrong.error_count, 1)
    assert_eq(vf_count_code(compat_wrong, "PAYLOAD_DIGEST_MISMATCH"), 1)
    assert_eq(
      vf_count_code(compat_wrong, "PAYLOAD_DIGEST_MATCHES_RAW_CHUNKED"),
      0,
    )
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
    let full = match @codec.parse_all(wire) {
      Ok(p) => p
      Err(_) => fail("generated archive failed strict parse")
    }
    let full_lenient = @validate.parse_archive_lenient(wire)
    assert_true(full_lenient.complete)
    assert_eq(full_lenient.diagnostics.length(), 0)
    assert_eq(full_lenient.records.length(), full.length())
    let gz = @codec.encode_all_gz(records)
    let full_gz_lenient = @validate.parse_archive_gz_lenient(gz)
    assert_true(full_gz_lenient.complete)
    assert_eq(full_gz_lenient.diagnostics.length(), 0)
    assert_eq(full_gz_lenient.records.length(), full.length())
    // Truncate at random byte positions.
    for _ in 0..<8 {
      state = vf_next(state)
      let cut = vf_pick(state, wire.length())
      let truncated = wire[0:cut]
      let res = @validate.parse_archive_lenient(truncated)
      if res.complete {
        match @codec.parse_all(truncated) {
          Ok(strict_recs) =>
            assert_eq(res.records.length(), strict_recs.length())
          Err(_) => fail("lenient reported complete but strict parse failed")
        }
        assert_eq(res.diagnostics.length(), 0)
      } else {
        assert_eq(res.diagnostics.length(), 1)
        assert_eq(res.diagnostics[0].severity, @validate.Error)
        assert_true(
          res.diagnostics[0].code == "TRUNCATED_ARCHIVE" ||
          res.diagnostics[0].code == "PARSE_ERROR",
        )
        assert_true(res.records.length() <= full.length())
        for i in 0..<res.records.length() {
          assert_eq(
            res.records[i].header.record_id(),
            full[i].header.record_id(),
          )
          assert_eq(res.records[i].payload, full[i].payload)
        }
      }
      state = vf_next(state)
      let gz_cut = vf_pick(state, gz.length())
      let gz_trunc = gz[0:gz_cut]
      let gz_res = @validate.parse_archive_gz_lenient(gz_trunc)
      if gz_res.complete {
        match @codec.parse_all_gz(gz_trunc) {
          Ok(strict_recs) =>
            assert_eq(gz_res.records.length(), strict_recs.length())
          Err(_) => fail("gz lenient reported complete but strict parse failed")
        }
        assert_eq(gz_res.diagnostics.length(), 0)
      } else {
        assert_eq(gz_res.diagnostics.length(), 1)
        assert_eq(gz_res.diagnostics[0].severity, @validate.Error)
        assert_true(
          gz_res.diagnostics[0].code == "TRUNCATED_ARCHIVE" ||
          gz_res.diagnostics[0].code == "PARSE_ERROR",
        )
        assert_true(gz_res.records.length() <= full.length())
        for i in 0..<gz_res.records.length() {
          assert_eq(
            gz_res.records[i].header.record_id(),
            full[i].header.record_id(),
          )
          assert_eq(gz_res.records[i].payload, full[i].payload)
        }
      }
    }
    // Random bytes and random single-byte corruptions must never panic.
    for _ in 0..<8 {
      state = vf_next(state)
      let raw = vf_bytes(vf_pick(state, 80), state)
      let res = @validate.parse_archive_lenient(raw)
      if res.complete {
        match @codec.parse_all(raw) {
          Ok(strict_recs) =>
            assert_eq(res.records.length(), strict_recs.length())
          Err(_) =>
            fail("lenient reported complete on random bytes but strict failed")
        }
        assert_eq(res.diagnostics.length(), 0)
      } else {
        assert_eq(res.diagnostics.length(), 1)
        assert_true(
          res.diagnostics[0].code == "TRUNCATED_ARCHIVE" ||
          res.diagnostics[0].code == "PARSE_ERROR",
        )
      }
      let gz_res = @validate.parse_archive_gz_lenient(raw)
      if gz_res.complete {
        match @codec.parse_all_gz(raw) {
          Ok(strict_recs) =>
            assert_eq(gz_res.records.length(), strict_recs.length())
          Err(_) =>
            fail(
              "gz lenient reported complete on random bytes but strict failed",
            )
        }
        assert_eq(gz_res.diagnostics.length(), 0)
      } else {
        assert_eq(gz_res.diagnostics.length(), 1)
        assert_true(
          gz_res.diagnostics[0].code == "TRUNCATED_ARCHIVE" ||
          gz_res.diagnostics[0].code == "PARSE_ERROR",
        )
      }
      if wire.length() > 0 {
        state = vf_next(state)
        let idx = vf_pick(state, wire.length())
        state = vf_next(state)
        let replacement = ((state >> 33) & 0xffUL).to_int().to_byte()
        let mutated = Bytes::makei(wire.length(), fn(j) {
          if j == idx {
            replacement
          } else {
            wire[j]
          }
        })
        let mres = @validate.parse_archive_lenient(mutated)
        if mres.complete {
          match @codec.parse_all(mutated) {
            Ok(strict_recs) =>
              assert_eq(mres.records.length(), strict_recs.length())
            Err(_) =>
              fail(
                "lenient reported complete on mutated bytes but strict failed",
              )
          }
          assert_eq(mres.diagnostics.length(), 0)
        } else {
          assert_eq(mres.diagnostics.length(), 1)
          assert_true(
            mres.diagnostics[0].code == "TRUNCATED_ARCHIVE" ||
            mres.diagnostics[0].code == "PARSE_ERROR",
          )
        }
      }
      if gz.length() > 0 {
        state = vf_next(state)
        let gz_idx = vf_pick(state, gz.length())
        state = vf_next(state)
        let gz_replacement = ((state >> 33) & 0xffUL).to_int().to_byte()
        let gz_mutated = Bytes::makei(gz.length(), fn(j) {
          if j == gz_idx {
            gz_replacement
          } else {
            gz[j]
          }
        })
        let gmres = @validate.parse_archive_gz_lenient(gz_mutated)
        if gmres.complete {
          match @codec.parse_all_gz(gz_mutated) {
            Ok(strict_recs) =>
              assert_eq(gmres.records.length(), strict_recs.length())
            Err(_) =>
              fail(
                "gz lenient reported complete on mutated bytes but strict failed",
              )
          }
          assert_eq(gmres.diagnostics.length(), 0)
        } else {
          assert_eq(gmres.diagnostics.length(), 1)
          assert_true(
            gmres.diagnostics[0].code == "TRUNCATED_ARCHIVE" ||
            gmres.diagnostics[0].code == "PARSE_ERROR",
          )
        }
      }
    }
    ignore(round)
  }
}

///|
test "validate fuzz: segmented raw-chunked response propagates strict/compat mode" {
  let raw = b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nHello\r\n6\r\n World\r\n0\r\n\r\n"
  let split = match raw.find(b"\r\n\r\n") {
    Some(p) => p + 4
    None => 0
  }
  let chunked_body = raw[split:raw.length()].to_owned()
  let raw_pd = @digest.format_warc_digest_sha1(chunked_body)
  let entity_pd = @digest.format_warc_digest_sha1(b"Hello World")
  let make_segments = fn(pd : String) {
    let cut = 17
    let first = raw[0:cut].to_owned()
    let second = raw[cut:raw.length()].to_owned()
    let origin = @codec.make_record(
      @header.Warc1_1,
      [
        ("WARC-Type", "response"),
        ("WARC-Record-ID", "<urn:uuid:vf-seg-raw-origin>"),
        ("WARC-Date", "2026-12-24T10:00:00Z"),
        ("WARC-Target-URI", "https://example.org/seg-raw"),
        ("Content-Type", "application/http; msgtype=response"),
        ("WARC-Segment-Number", "1"),
        ("WARC-Block-Digest", @digest.format_warc_digest_sha256(first)),
        ("WARC-Payload-Digest", pd),
        ("Content-Length", first.length().to_string()),
      ],
      first,
    )
    let cont = @codec.make_record(
      @header.Warc1_1,
      [
        ("WARC-Type", "continuation"),
        ("WARC-Record-ID", "<urn:uuid:vf-seg-raw-cont>"),
        ("WARC-Date", "2026-12-24T10:00:00Z"),
        ("WARC-Target-URI", "https://example.org/seg-raw"),
        ("WARC-Segment-Origin-ID", "<urn:uuid:vf-seg-raw-origin>"),
        ("WARC-Segment-Number", "2"),
        ("WARC-Segment-Total-Length", raw.length().to_string()),
        ("WARC-Block-Digest", @digest.format_warc_digest_sha256(second)),
        ("Content-Length", second.length().to_string()),
      ],
      second,
    )
    [origin, cont]
  }
  let strict_raw = @validate.validate_archive(make_segments(raw_pd))
  assert_false(strict_raw.is_valid())
  assert_eq(vf_count_code(strict_raw, "PAYLOAD_DIGEST_MATCHES_RAW_CHUNKED"), 1)
  assert_eq(strict_raw.error_count, 1)
  let compat_raw = @validate.validate_archive_compat(make_segments(raw_pd))
  assert_true(compat_raw.is_valid())
  assert_eq(vf_count_code(compat_raw, "PAYLOAD_DIGEST_MATCHES_RAW_CHUNKED"), 1)
  assert_eq(compat_raw.warning_count, 1)
  assert_eq(compat_raw.error_count, 0)
  let strict_entity = @validate.validate_archive(make_segments(entity_pd))
  assert_true(strict_entity.is_valid())
  assert_eq(strict_entity.error_count, 0)
  assert_eq(strict_entity.warning_count, 0)
  let compat_entity = @validate.validate_archive_compat(
    make_segments(entity_pd),
  )
  assert_true(compat_entity.is_valid())
  assert_eq(compat_entity.error_count, 0)
  assert_eq(compat_entity.warning_count, 0)
}
