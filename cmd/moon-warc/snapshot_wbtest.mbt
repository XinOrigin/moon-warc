///|
async fn assert_snapshot_usage(args : Array[String], reason : String) -> Unit {
  let code = run_cli(["snapshot", "docs/sample-cli.warc", ..args]) catch {
    Usage(msg) => {
      if !msg.contains(reason) {
        fail("expected '\{reason}' in usage error, got '\{msg}'")
      }
      return
    }
    e => raise e
  }
  fail("expected usage error containing '\{reason}', got exit code \{code}")
}

///|
async test "snapshot requires one selector and its companion options" {
  let url = "https://example.org/missing.html"
  let id = snapshot_id_for("sample", 765L, 1046L)
  let by_id = ["--snapshot-id", id, "--archive-id", "sample"]
  assert_snapshot_usage([], "requires --url, --offset, or --snapshot-id")
  for
    args in [
      ["--url", url, "--offset", "765"],
      ["--url", url, ..by_id],
      ["--offset", "765", ..by_id],
      ["--url", url, "--offset", "765", ..by_id],
    ] {
    assert_snapshot_usage(args, "mutually exclusive")
  }
  assert_snapshot_usage(
    ["--offset", "765", "--timestamp", "2026"],
    "--timestamp requires --url",
  )
  assert_snapshot_usage(
    ["--url", url, "--length", "1046"],
    "--length requires --offset",
  )
  assert_snapshot_usage(
    ["--snapshot-id", id],
    "--snapshot-id requires --archive-id",
  )
  assert_snapshot_usage(["--url", " "], "--url requires a non-empty value")
  assert_snapshot_usage(
    ["--snapshot-id", id, "--archive-id", " "],
    "--archive-id requires a non-empty value",
  )
}

///|
async test "snapshot rejects malformed timestamps and snapshot IDs" {
  for ts in ["202", "2026-12", "0".repeat(18)] {
    assert_snapshot_usage(
      ["--url", "https://example.org/missing.html", "--timestamp", ts],
      "--timestamp requires 4-17 digits",
    )
  }
  for
    id in [
      "bad__" + "0".repeat(26),
      "snap_" + "0".repeat(25),
      "snap_" + "0".repeat(27),
      "snap_" + "0".repeat(25) + "I",
    ] {
    assert_snapshot_usage(
      ["--snapshot-id", id, "--archive-id", "sample"],
      "--snapshot-id must match",
    )
  }
}

///|
async test "snapshot validates body size and encoding" {
  for size in ["0", "67108865"] {
    assert_snapshot_usage(
      ["--offset", "765", "--max-body-bytes", size],
      "--max-body-bytes requires",
    )
  }
  assert_snapshot_usage(
    ["--offset", "765", "--body-encoding", "hex"],
    "--body-encoding must be auto, utf8, or base64",
  )
  for (limit, encoding) in [(1, "auto"), (67108864, "utf8")] {
    let opts = parse_options([
      "--offset",
      "765",
      "--max-body-bytes",
      limit.to_string(),
      "--body-encoding",
      encoding,
    ])
    let query = snapshot_query_from_options(opts)
    assert_eq(query.max_body_bytes, limit)
    assert_eq(query.body_encoding, encoding)
  }
}

///|
async fn sample_snapshot_json(
  path : String,
  args : Array[String],
) -> Map[String, Json] {
  let query = snapshot_query_from_options(parse_options(args))
  let (records, _, _) = load_records(path)
  let offsets = logical_offsets(records)
  let (idx, record) = select_snapshot_record(records, offsets, query)
  let info = snapshot_info_from_record(
    record,
    path,
    query,
    logical_offset=offsets[idx],
  )
  guard @json.parse(snapshot_json(info)) is Object(obj) else {
    fail("expected snapshot JSON object")
  }
  obj
}

///|
async test "snapshot verifies logical offset and length for WARC and WARC.GZ" {
  for path in ["docs/sample-cli.warc", "docs/sample-cli.warc.gz"] {
    let obj = sample_snapshot_json(path, ["--offset", "765", "--length", "1046"])
    assert_eq(obj.get("http_status"), Some(Json::number(200.0)))
    assert_eq(obj.get("offset"), Some(Json::number(765.0)))
    assert_eq(obj.get("length"), Some(Json::number(1046.0)))
    let code = run_cli(["snapshot", path, "--offset", "765", "--length", "1045"])
    assert_eq(code, 1)
  }
}

///|
async test "snapshot --no-body preserves the timestamp-selected WACZ metadata" {
  for
    (ts, expected) in [
      ("2026", "20261204080000"),
      ("20261001080000000", "20261001080000"),
    ] {
    let obj = sample_snapshot_json("docs/sample-timemachine.wacz", [
      "--url", "https://moonbit-archive.org/index.html", "--timestamp", ts, "--no-body",
    ])
    assert_eq(obj.get("timestamp"), Some(Json::string(expected)))
    assert_eq(obj.get("http_status"), Some(Json::number(200.0)))
    assert_true(obj.get("body") is Some(Null))
  }
}

///|
async test "snapshot by ID encodes the bounded HTML body as base64" {
  let id = snapshot_id_for("sample", 765L, 1046L)
  let obj = sample_snapshot_json("docs/sample-cli.warc.gz", [
    "--snapshot-id", id, "--archive-id", "sample", "--body-encoding", "base64", "--max-body-bytes",
    "8",
  ])
  guard obj.get("body") is Some(Object(body)) else { fail("expected body") }
  assert_eq(body.get("encoding"), Some(Json::string("base64")))
  assert_eq(body.get("bytes"), Some(Json::number(8.0)))
  assert_eq(body.get("truncated"), Some(Json::boolean(true)))
  guard body.get("data") is Some(String(data)) else {
    fail("expected body data")
  }
  assert_true(data.has_suffix("="))
  assert_eq(@digest.base64_decode(data), Ok(b"<!doctyp"))
}
