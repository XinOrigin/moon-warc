///|
#cfg(any(target="native", target="wasm"))
async fn check_validate_batch(
  paths : Array[String],
  code : Int32,
  mode~ : ValidateMode = Strict,
  valid~ : Array[String] = [],
  invalid~ : Array[String] = [],
  failed~ : Array[String] = [],
  errors~ : Int32 = 0,
  warnings~ : Int32 = 0,
) -> Unit {
  let mut output = ""
  let actual = cmd_validate((paths, mode, true), emit_batch=fn(s) {
    output += s
  })
  assert_eq(actual, code)
  guard @json.parse(output) is { "files": Array(files), "summary": summary, .. } else {
    fail("expected batch JSON with files and summary")
  }
  let passed = []
  let rejected = []
  let failures = []
  for file in files {
    match file {
      { "file": String(path), "valid": true, .. } => passed.push(path)
      { "file": String(path), "valid": false, "error": String(_), .. } =>
        failures.push(path)
      { "file": String(path), "valid": false, .. } => rejected.push(path)
      _ => fail("unexpected validate file result")
    }
  }
  passed.sort()
  rejected.sort()
  failures.sort()
  assert_eq(passed, valid)
  assert_eq(rejected, invalid)
  assert_eq(failures, failed)
  assert_eq(summary, {
    "files": files.length(),
    "valid": valid.length(),
    "invalid": invalid.length(),
    "failed": failed.length(),
    "error_count": errors,
    "warning_count": warnings,
  })
}

///|
#cfg(any(target="native", target="wasm"))
async test "validate empty directory exits 2 without a batch summary" {
  let dir = @fs.tmpdir(prefix="moon-warc-validate")
  defer @fs.remove(dir, recursive=true)
  let mut output = ""
  let code = cmd_validate(([dir], Strict, true), emit_batch=fn(s) {
    output += s
  }) catch {
    err => {
      assert_true(err is Usage(_))
      error_exit_code(err)
    }
  }
  assert_eq(code, 2)
  assert_eq(output, "")
}

///|
#cfg(any(target="native", target="wasm"))
async test "validate recursively counts archives and preserves repeated paths" {
  let dir = @fs.tmpdir(prefix="moon-warc-validate")
  defer @fs.remove(dir, recursive=true)
  ensure_dir(dir + "/nested/deep")
  let warc = dir + "/a.warc"
  let gz = dir + "/nested/b.warc.gz"
  let wacz = dir + "/nested/deep/c.wacz"
  let bytes = @warc.sample_archive_bytes()
  let records = @warc.parse_archive(bytes).unwrap()
  let compressed = @warc.encode_archive_gz(records)
  write_file_bytes(warc, bytes)
  write_file_bytes(gz, compressed)
  write_file_bytes(wacz, @warc.package_wacz(records, compressed).unwrap().bytes)
  write_file_bytes(dir + "/.hidden.warc", b"broken")
  write_file_bytes(dir + "/nested/notes.txt", b"broken")
  check_validate_batch([dir], 0, valid=[warc, gz, wacz])
  check_validate_batch([warc, dir, warc], 0, valid=[warc, warc, warc, gz, wacz])
}

///|
#cfg(any(target="native", target="wasm"))
async test "validate distinguishes invalid and failed files and prioritizes I/O" {
  let dir = @fs.tmpdir(prefix="moon-warc-validate")
  defer @fs.remove(dir, recursive=true)
  let good = dir + "/good.warc"
  let bad = dir + "/invalid.warc"
  let broken = dir + "/broken.warc"
  let missing = dir + "/missing.warc"
  write_file_bytes(good, @warc.sample_archive_bytes())
  // Each distinct duplicate ID gives one error in strict mode or warning in compat.
  let records = []
  for id in ["first", "second"] {
    let info = @codec.build_warcinfo(
      record_id="<https://example.org/\{id}>",
      date="2024-01-01T00:00:00Z",
      b"",
    )
    records.push(info)
    records.push(info)
  }
  write_file_bytes(bad, @warc.encode_archive(records))
  write_file_bytes(broken, b"broken\r\n")
  check_validate_batch([good, bad], 1, valid=[good], invalid=[bad], errors=2)
  check_validate_batch([broken, good], 1, valid=[good], failed=[broken])
  for paths in [[missing, good, bad], [good, bad, missing]] {
    check_validate_batch(
      paths,
      2,
      valid=[good],
      invalid=[bad],
      failed=[missing],
      errors=2,
    )
  }
  check_validate_batch([bad, bad], 1, invalid=[bad, bad], errors=4)
  check_validate_batch([bad, bad], 0, mode=Compat, valid=[bad, bad], warnings=4)
  let mut text = ""
  let paths = [missing, broken, bad, good]
  let code = cmd_validate((paths, Strict, false), emit_batch=fn(s) { text = s })
  assert_eq(code, 2)
  assert_true(
    text.has_suffix(
      "Summary: 4 file(s), 1 valid, 1 invalid, 2 failed, 2 error(s), 0 warning(s)",
    ),
  )
}
