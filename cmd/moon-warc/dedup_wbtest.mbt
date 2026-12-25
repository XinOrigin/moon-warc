///|
test "dedup accepts all methods, keep policies and inclusive limits" {
  for mode in ["exact", "simhash", "minhash", "hybrid"] {
    let params = dedup_params_from_options(parse_options(["--method", mode]))
    assert_eq(params.dedup_method, mode)
  }
  for keep in ["first", "longest", "highest_quality"] {
    let params = dedup_params_from_options(parse_options(["--keep", keep]))
    assert_eq(params.keep, keep)
  }
  for
    (hamming, threshold, preview, limit) in [
      (0, 0.5, 0, 1),
      (16, 1.0, 100, 1000000),
    ] {
    let params = dedup_params_from_options(
      parse_options([
        "--simhash-max-hamming",
        hamming.to_string(),
        "--minhash-threshold",
        threshold.to_string(),
        "--preview-clusters",
        preview.to_string(),
        "--max-documents",
        limit.to_string(),
      ]),
    )
    assert_eq(params.simhash_max_hamming, hamming)
    assert_eq(params.minhash_threshold, threshold)
    assert_eq(params.preview_clusters, preview)
    assert_eq(params.max_documents, limit)
  }
}

///|
test "dedup rejects invalid options with a flag-specific usage error" {
  for
    (flag, value) in [
      ("--method", "none"),
      ("--keep", "last"),
      ("--simhash-max-hamming", "-1"),
      ("--simhash-max-hamming", "17"),
      ("--minhash-threshold", "0.49"),
      ("--minhash-threshold", "1.01"),
      ("--minhash-threshold", "NaN"),
      ("--preview-clusters", "-1"),
      ("--preview-clusters", "101"),
      ("--max-documents", "0"),
      ("--max-documents", "1000001"),
    ] {
    let msg = try {
      ignore(dedup_params_from_options(parse_options([flag, value])))
      fail("accepted \{flag} \{value}")
    } catch {
      Usage(msg) => msg
      e => raise e
    }
    assert_true(msg.contains(flag))
  }
}

///|
async test "dedup requires a nonempty report path before writing output" {
  let dir = ext_tmpdir()
  defer @async.protect_from_cancel(() => ext_cleanup(dir))
  let input = dir + "/in.jsonl"
  let output = dir + "/out.jsonl"
  write_file_bytes(input, b"{}\n")
  write_file_bytes(output, b"unchanged")
  for args in [[], ["--report"], ["--report="], ["--report", ""]] {
    let msg = try {
      ignore(dispatch("dedup", [input, "-o", output] + args))
      fail("accepted missing report path")
    } catch {
      Usage(msg) => msg
      e => raise e
    }
    assert_true(msg.contains("--report"))
    assert_eq(read_file_bytes(output), b"unchanged")
  }
}

///|
async test "dedup reports zero documents for empty or blank input" {
  let dir = ext_tmpdir()
  defer @async.protect_from_cancel(() => ext_cleanup(dir))
  let input = dir + "/in.jsonl"
  let output = dir + "/out.jsonl"
  let report = dir + "/report.json"
  for data in [b"", b"\n \t\r\n\n"] {
    write_file_bytes(input, data)
    write_file_bytes(output, b"old output")
    write_file_bytes(report, b"old report")
    assert_eq(dispatch("dedup", [input, "-o", output, "--report", report]), 0)
    assert_eq(read_file_bytes(output), b"")
    let full = @json.parse(@utf8.decode(read_file_bytes(report)))
    assert_true(
      full
      is {
        "documents_in": 0,
        "documents_kept": 0,
        "documents_dropped": 0,
        "clusters": [],
        "clusters_truncated": false,
        "mapping": [],
        ..
      },
    )
  }
}

///|
async test "dedup reports the physical line of malformed JSONL" {
  let dir = ext_tmpdir()
  defer @async.protect_from_cancel(() => ext_cleanup(dir))
  let input = dir + "/in.jsonl"
  write_file_bytes(input, b"{}\n\n{\n")
  let msg = try {
    ignore(load_corpus_docs(input))
    fail("accepted malformed JSONL")
  } catch {
    Data(msg) => msg
    e => raise e
  }
  assert_true(msg.contains("at line 3:"))
  assert_eq(
    dispatch("dedup", [
      input,
      "-o",
      dir + "/out.jsonl",
      "--report",
      dir + "/report.json",
    ]),
    1,
  )
}

///|
test "dedup preview limit zero omits clusters and mapping" {
  let params = dedup_params_from_options(
    parse_options(["--preview-clusters", "0"]),
  )
  let docs = v09_dedup_docs()
  let outcome = dedup_corpus_docs(docs, params)
  let preview = @json.parse(
    dedup_preview_json(
      outcome,
      docs,
      "in",
      "out",
      "report",
      params.preview_clusters,
    ),
  )
  assert_true(preview is { "clusters": [], "clusters_truncated": true, .. })
  assert_false(preview is { "mapping": _, .. })
}

///|
async test "dedup exact keeps the earliest top score and writes stable clusters and mapping" {
  let dir = ext_tmpdir()
  defer @async.protect_from_cancel(() => ext_cleanup(dir))
  let input = dir + "/in.jsonl"
  let output = dir + "/out.jsonl"
  let report = dir + "/report.json"
  let corpus =
    #|{"record_id":"seed","text":"same","quality_score":0.2}
    #|{"record_id":"other","text":"different"}
    #|{"record_id":"z","text":"same","quality_score":0.9}
    #|{"record_id":"a","text":"same","quality_score":0.9}
  write_file_bytes(input, @utf8.encode(corpus))
  let args = [
    input, "--method", "exact", "--keep", "highest_quality", "--preview-clusters",
    "0", "-o", output, "--report", report,
  ]
  assert_eq(dispatch("dedup", args), 0)
  let kept = read_file_bytes(output)
  let full = read_file_bytes(report)
  let lines = corpus.split("\n").to_array()
  assert_eq(kept, @utf8.encode("\{lines[1]}\n\{lines[2]}\n"))
  guard @json.parse(@utf8.decode(full))
    is {
      "clusters": [
        {
          "cluster_id": String(first),
          "kept_document": { "record_id": "z", .. },
          "size": 3,
          ..
        },
        {
          "cluster_id": String(second),
          "kept_document": { "record_id": "other", .. },
          ..
        },
      ],
      "clusters_truncated": false,
      "mapping": Array(mapping),
      ..
    } else {
    fail("unexpected dedup report")
  }
  assert_eq(first, cluster_id_for("z"))
  assert_eq(second, cluster_id_for("other"))
  assert_true(first != second)
  let ids = ["seed", "other", "z", "a"]
  assert_eq(mapping.length(), ids.length())
  for i, entry in mapping {
    guard entry
      is {
        "index": index,
        "record_id": String(id),
        "cluster_id": String(cluster),
        ..
      } else {
      fail("unexpected mapping at index \{i}")
    }
    assert_eq(index, Json::number(i.to_double()))
    assert_eq(id, ids[i])
    assert_eq(cluster, if i == 1 { second } else { first })
    if i == 0 || i == 3 {
      assert_true(
        entry is { "kept": false, "reason": "exact", "kept_record_id": "z", .. },
      )
    } else {
      assert_true(entry is { "kept": true, "reason": "kept", .. })
    }
  }
  write_file_bytes(output, b"")
  write_file_bytes(report, b"")
  assert_eq(dispatch("dedup", args), 0)
  assert_eq(read_file_bytes(output), kept)
  assert_eq(read_file_bytes(report), full)
}
