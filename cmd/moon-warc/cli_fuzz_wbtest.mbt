///|
fn wb20_next(state : UInt64) -> UInt64 {
  state * 6364136223846793005UL + 1442695040888963407UL
}

///|
fn wb20_parse_got(args : Array[String]) -> Result[Options, String] {
  let mut out : Result[Options, String] = Err("unreachable")
  try {
    out = Ok(parse_options(args))
  } catch {
    Usage(msg) => out = Err(msg)
    Io(msg) => out = Err("io:" + msg)
    Data(msg) => out = Err("data:" + msg)
  }
  out
}

///|
fn wb20_parse_positive_ref(
  flag : String,
  value : String,
) -> Result[Int64, String] {
  let parsed = @string.parse_int64(value.trim()) catch {
    _ => return Err(flag + " requires a positive integer, got '" + value + "'")
  }
  if parsed <= 0L {
    Err(flag + " requires a positive integer, got '" + value + "'")
  } else {
    Ok(parsed)
  }
}

///|
fn wb20_parse_ref(args : Array[String]) -> Result[Options, String] {
  let opts = new_options()
  let mut i = 0
  let mut end_of_opts = false
  while i < args.length() {
    let arg = args[i]
    if end_of_opts {
      opts.positionals.push(arg)
      i = i + 1
      continue
    }
    if arg == "--" {
      end_of_opts = true
      i = i + 1
      continue
    }
    if arg == "--json" {
      opts.json = true
      i = i + 1
      continue
    }
    if arg == "--strict" {
      opts.strict = true
      i = i + 1
      continue
    }
    if arg == "--compat" {
      opts.compat = true
      i = i + 1
      continue
    }
    if arg == "--help" || arg == "-h" {
      opts.help = true
      i = i + 1
      continue
    }
    if arg == "--version" || arg == "-V" {
      opts.version = true
      i = i + 1
      continue
    }
    if arg == "--format" {
      if i + 1 >= args.length() {
        return Err("--format requires a value")
      }
      opts.format = Some(args[i + 1])
      i = i + 2
      continue
    }
    if arg.has_prefix("--format=") {
      opts.format = Some(arg[9:].to_owned())
      i = i + 1
      continue
    }
    if arg == "-o" || arg == "--output" {
      if i + 1 >= args.length() {
        return Err(arg + " requires a value")
      }
      opts.output = Some(args[i + 1])
      i = i + 2
      continue
    }
    if arg.has_prefix("--output=") {
      opts.output = Some(arg[9:].to_owned())
      i = i + 1
      continue
    }
    if arg == "--title" {
      if i + 1 >= args.length() {
        return Err("--title requires a value")
      }
      opts.title = Some(args[i + 1])
      i = i + 2
      continue
    }
    if arg.has_prefix("--title=") {
      opts.title = Some(arg[8:].to_owned())
      i = i + 1
      continue
    }
    if arg == "--url" {
      if i + 1 >= args.length() {
        return Err("--url requires a value")
      }
      opts.url = Some(args[i + 1])
      i = i + 2
      continue
    }
    if arg.has_prefix("--url=") {
      opts.url = Some(arg[6:].to_owned())
      i = i + 1
      continue
    }
    if arg == "--date" {
      if i + 1 >= args.length() {
        return Err("--date requires a value")
      }
      opts.date = Some(args[i + 1])
      i = i + 2
      continue
    }
    if arg.has_prefix("--date=") {
      opts.date = Some(arg[7:].to_owned())
      i = i + 1
      continue
    }
    if arg == "--timestamp" {
      if i + 1 >= args.length() {
        return Err("--timestamp requires a value")
      }
      opts.timestamp = Some(args[i + 1])
      i = i + 2
      continue
    }
    if arg.has_prefix("--timestamp=") {
      opts.timestamp = Some(arg[12:].to_owned())
      i = i + 1
      continue
    }
    if arg == "--tail-bytes" {
      if i + 1 >= args.length() {
        return Err("--tail-bytes requires a value")
      }
      match wb20_parse_positive_ref("--tail-bytes", args[i + 1]) {
        Ok(v) => opts.tail_bytes = Some(v)
        Err(msg) => return Err(msg)
      }
      i = i + 2
      continue
    }
    if arg.has_prefix("--tail-bytes=") {
      match wb20_parse_positive_ref("--tail-bytes", arg[13:].to_owned()) {
        Ok(v) => opts.tail_bytes = Some(v)
        Err(msg) => return Err(msg)
      }
      i = i + 1
      continue
    }
    if arg.has_prefix("-") && arg != "-" {
      return Err("unknown option '" + arg + "'")
    }
    opts.positionals.push(arg)
    i = i + 1
  }
  Ok(opts)
}

///|
fn wb20_options_eq(a : Options, b : Options) -> Bool {
  a.json == b.json &&
  a.strict == b.strict &&
  a.compat == b.compat &&
  a.help == b.help &&
  a.version == b.version &&
  a.format == b.format &&
  a.output == b.output &&
  a.title == b.title &&
  a.url == b.url &&
  a.date == b.date &&
  a.timestamp == b.timestamp &&
  a.tail_bytes == b.tail_bytes &&
  a.positionals == b.positionals
}

///|
fn wb20_random_args(state : UInt64) -> (Array[String], UInt64) {
  let pool : Array[String] = [
    "--json", "--strict", "--compat", "--help", "-h", "--version", "-V", "--format",
    "--format=cdxj", "--format=", "--format=cdx11", "--formatx", "-o", "--output",
    "--output=out.cdx", "--output=", "--title", "--title=Hello", "--title=", "--url",
    "--url=https://example.org/a", "--url=", "--date", "--date=2026-12-24", "--date=",
    "--timestamp", "--timestamp=20261204080000", "--timestamp=", "--tail-bytes",
    "--tail-bytes=2048", "--tail-bytes=0", "--tail-bytes=-1", "--tail-bytes=abc",
    "--tail-bytes=", "--", "-", "in.warc", "out.cdx", "", "--bogus", "-x", "--json=1",
    "--strict=1", "中文.warc", "a b", "--outputx", "-O",
  ]
  let mut s = state
  let args : Array[String] = []
  s = wb20_next(s)
  let len = (s % 13UL).to_int()
  for _ in 0..<len {
    s = wb20_next(s)
    let idx = (s % pool.length().to_uint64()).to_int()
    args.push(pool[idx])
  }
  (args, s)
}

///|
fn wb20_detect_got(
  path : String,
  prefix : Bytes,
) -> Result[ArchiveFormat, String] {
  let mut out : Result[ArchiveFormat, String] = Err("unreachable")
  try {
    out = Ok(detect_format(path, prefix))
  } catch {
    Data(msg) => out = Err(msg)
    Usage(msg) => out = Err("usage:" + msg)
    Io(msg) => out = Err("io:" + msg)
  }
  out
}

///|
fn wb20_detect_ref(
  path : String,
  prefix : Bytes,
) -> Result[ArchiveFormat, String] {
  let is_zip = prefix.length() >= 4 &&
    prefix[0] == b'P' &&
    prefix[1] == b'K' &&
    (
      (prefix[2] == b'\x03' && prefix[3] == b'\x04') ||
      (prefix[2] == b'\x05' && prefix[3] == b'\x06')
    )
  if is_zip {
    return Ok(Wacz)
  }
  let is_gzip = prefix.length() >= 2 &&
    prefix[0] == b'\x1f' &&
    prefix[1] == b'\x8b'
  if is_gzip {
    return Ok(WarcGz)
  }
  let is_warc = prefix.length() >= 5 &&
    prefix[0] == b'W' &&
    prefix[1] == b'A' &&
    prefix[2] == b'R' &&
    prefix[3] == b'C' &&
    prefix[4] == b'/'
  if is_warc {
    return Ok(Warc)
  }
  let lower = path.to_lower()
  if lower.has_suffix(".wacz") {
    Ok(Wacz)
  } else if lower.has_suffix(".warc.gz") || lower.has_suffix(".gz") {
    Ok(WarcGz)
  } else if lower.has_suffix(".warc") {
    Ok(Warc)
  } else {
    Err(
      "unrecognized archive format for '" +
      path +
      "' (expected .warc, .warc.gz, or .wacz)",
    )
  }
}

///|
fn wb20_basename_ref(path : String) -> String {
  let mut last = -1
  let mut idx = 0
  for ch in path {
    if ch == '/' || ch == '\\' {
      last = idx
    }
    idx = idx + 1
  }
  if last < 0 {
    return path
  }
  let sb = StringBuilder()
  let mut idx2 = 0
  for ch in path {
    if idx2 > last {
      sb.write_char(ch)
    }
    idx2 = idx2 + 1
  }
  sb.to_string()
}

///|
fn wb20_derive_ref(path : String, format : ArchiveFormat) -> String {
  let base = wb20_basename_ref(path).trim().to_owned()
  if base.is_empty() {
    return base
  }
  let lower = base.to_lower()
  match format {
    Wacz => base
    WarcGz =>
      if lower.has_suffix(".warc.gz") || lower.has_suffix(".gz") {
        base
      } else if lower.has_suffix(".warc") {
        base + ".gz"
      } else {
        base + ".warc.gz"
      }
    Warc =>
      if lower.has_suffix(".warc.gz") {
        base
      } else if lower.has_suffix(".warc") {
        base + ".gz"
      } else if lower.has_suffix(".gz") {
        base[0:base.length() - 3].to_owned() + ".warc.gz"
      } else {
        base + ".warc.gz"
      }
  }
}

///|
fn wb20_rec(
  wt : String?,
  uri : String?,
  date : String?,
  offset : Int64,
  record_length : Int64,
  payload_len : Int32,
) -> @codec.WarcRecord {
  let fields : Array[(String, String)] = []
  match wt {
    Some(t) => fields.push(("WARC-Type", t))
    None => ()
  }
  match uri {
    Some(u) => fields.push(("WARC-Target-URI", u))
    None => ()
  }
  match date {
    Some(d) => fields.push(("WARC-Date", d))
    None => ()
  }
  let base = @codec.make_record(
    @header.Warc1_1,
    fields,
    Bytes::make(payload_len, b'x'),
  )
  { header: base.header, payload: base.payload, offset, record_length, }
}

///|
fn wb20_obj(s : String) -> Map[String, Json] {
  let parsed = @json.parse(s) catch { _ => abort("invalid JSON: " + s) }
  match parsed {
    Json::Object(m) => m
    _ => abort("JSON root is not an object: " + s)
  }
}

///|
fn wb20_str(m : Map[String, Json], key : String) -> String {
  match m.get(key) {
    Some(Json::String(s)) => s
    _ => abort("missing string field " + key)
  }
}

///|
fn wb20_num(m : Map[String, Json], key : String) -> Double {
  match m.get(key) {
    Some(Json::Number(n, ..)) => n
    _ => abort("missing number field " + key)
  }
}

///|
fn wb20_bool(m : Map[String, Json], key : String) -> Bool {
  match m.get(key) {
    Some(Json::True) => true
    Some(Json::False) => false
    _ => abort("missing bool field " + key)
  }
}

///|
fn wb20_is_null(m : Map[String, Json], key : String) -> Bool {
  match m.get(key) {
    Some(Json::Null) => true
    _ => false
  }
}

///|
fn wb20_arr(m : Map[String, Json], key : String) -> Array[Json] {
  match m.get(key) {
    Some(Json::Array(a)) => a
    _ => abort("missing array field " + key)
  }
}

///|
fn wb20_nested(m : Map[String, Json], key : String) -> Map[String, Json] {
  match m.get(key) {
    Some(Json::Object(o)) => o
    _ => abort("missing object field " + key)
  }
}

///|
fn wb20_roundtrip_string(s : String) -> Unit {
  let encoded = Json::string(s).stringify(escape_slash=false)
  let parsed = @json.parse(encoded) catch {
    _ => abort("invalid JSON string encoding: " + encoded)
  }
  match parsed {
    Json::String(out) => if out != s { abort("JSON string did not round-trip") }
    _ => abort("JSON string did not round-trip")
  }
}

///|
fn wb20_raw_chunked_response(
  id : String,
  raw_body : Bytes,
) -> @codec.WarcRecord {
  let payload = b"HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nTransfer-Encoding: chunked\r\n\r\n" +
    raw_body
  let fields : Array[(String, String)] = [
    ("WARC-Type", "response"),
    ("WARC-Record-ID", "<urn:uuid:" + id + ">"),
    ("WARC-Date", "2026-12-24T00:00:00Z"),
    ("WARC-Target-URI", "https://example.org/" + id),
    ("Content-Type", "application/http; msgtype=response"),
    ("Content-Length", payload.length().to_string()),
    ("WARC-Block-Digest", @digest.format_warc_digest_sha1(payload)),
    ("WARC-Payload-Digest", @digest.format_warc_digest_sha1(raw_body)),
  ]
  @codec.make_record(@header.Warc1_1, fields, payload)
}

///|
fn wb20_raw_chunked_request(id : String, raw_body : Bytes) -> @codec.WarcRecord {
  let payload = b"POST /submit HTTP/1.1\r\nHost: example.org\r\nTransfer-Encoding: chunked\r\n\r\n" +
    raw_body
  let fields : Array[(String, String)] = [
    ("WARC-Type", "request"),
    ("WARC-Record-ID", "<urn:uuid:" + id + ">"),
    ("WARC-Date", "2026-12-24T00:00:00Z"),
    ("WARC-Target-URI", "https://example.org/" + id),
    ("Content-Type", "application/http; msgtype=request"),
    ("Content-Length", payload.length().to_string()),
    ("WARC-Block-Digest", @digest.format_warc_digest_sha1(payload)),
    ("WARC-Payload-Digest", @digest.format_warc_digest_sha1(raw_body)),
  ]
  @codec.make_record(@header.Warc1_1, fields, payload)
}

///|
test "B20 fuzz: parse_options matches reference parser on random args" {
  let mut state = 0x0123456789ABCDEFUL
  for _ in 0..<500 {
    let (args, next) = wb20_random_args(state)
    state = next
    let got = wb20_parse_got(args)
    let expected = wb20_parse_ref(args)
    match got {
      Ok(a) =>
        match expected {
          Ok(b) => assert_true(wb20_options_eq(a, b))
          Err(msg) => abort("expected error " + msg + " but parsed")
        }
      Err(a) =>
        match expected {
          Ok(_) => abort("unexpected parse error: " + a)
          Err(b) => assert_eq(a, b)
        }
    }
  }
}

///|
test "B20 fuzz: parse_options flags, values, separators, and errors" {
  let empty = parse_options([])
  assert_true(!empty.json)
  assert_true(!empty.strict)
  assert_true(!empty.compat)
  assert_true(!empty.help)
  assert_true(!empty.version)
  assert_eq(empty.format, None)
  assert_eq(empty.output, None)
  assert_eq(empty.title, None)
  assert_eq(empty.url, None)
  assert_eq(empty.date, None)
  assert_eq(empty.timestamp, None)
  assert_eq(empty.tail_bytes, None)
  assert_eq(empty.positionals, [])
  let all = parse_options([
    "--json", "--strict", "--compat", "--help", "--version", "--format", "cdx11",
    "-o", "out.cdx", "--title", "T", "--url", "https://e/x", "--date", "2026-12-24",
    "--timestamp", "20261204080000", "--tail-bytes", "2048", "in.warc",
  ])
  assert_true(all.json)
  assert_true(all.strict)
  assert_true(all.compat)
  assert_true(all.help)
  assert_true(all.version)
  assert_eq(all.format, Some("cdx11"))
  assert_eq(all.output, Some("out.cdx"))
  assert_eq(all.title, Some("T"))
  assert_eq(all.url, Some("https://e/x"))
  assert_eq(all.date, Some("2026-12-24"))
  assert_eq(all.timestamp, Some("20261204080000"))
  assert_eq(all.tail_bytes, Some(2048L))
  assert_eq(all.positionals, ["in.warc"])
  let eq = parse_options([
    "--format=cdx11", "--output=out.cdx", "--title=T", "--url=https://e/x", "--date=2026-12-24",
    "--timestamp=20261204080000", "--tail-bytes=2048",
  ])
  assert_eq(eq.format, Some("cdx11"))
  assert_eq(eq.output, Some("out.cdx"))
  assert_eq(eq.title, Some("T"))
  assert_eq(eq.url, Some("https://e/x"))
  assert_eq(eq.date, Some("2026-12-24"))
  assert_eq(eq.timestamp, Some("20261204080000"))
  assert_eq(eq.tail_bytes, Some(2048L))
  let empties = parse_options([
    "--format=", "--output=", "--title=", "--url=", "--date=",
  ])
  assert_eq(empties.format, Some(""))
  assert_eq(empties.output, Some(""))
  assert_eq(empties.title, Some(""))
  assert_eq(empties.url, Some(""))
  assert_eq(empties.date, Some(""))
  let sep = parse_options(["--", "--json", "-o", "x", "--", "-"])
  assert_eq(sep.positionals, ["--json", "-o", "x", "--", "-"])
  assert_true(!sep.json)
  assert_eq(sep.output, None)
  let dash = parse_options(["-", "a", "--", "-"])
  assert_eq(dash.positionals, ["-", "a", "-"])
  let repeated = parse_options([
    "--format", "a", "--format=b", "-o", "x", "--output=y", "--json", "--json",
  ])
  assert_eq(repeated.format, Some("b"))
  assert_eq(repeated.output, Some("y"))
  assert_true(repeated.json)
  let value_is_flag = parse_options(["--format", "--json", "in.warc"])
  assert_eq(value_is_flag.format, Some("--json"))
  assert_true(!value_is_flag.json)
  assert_eq(value_is_flag.positionals, ["in.warc"])
  let value_is_sep = parse_options(["--format", "--", "--json"])
  assert_eq(value_is_sep.format, Some("--"))
  assert_true(value_is_sep.json)
  assert_eq(value_is_sep.positionals, [])
  let unicode = parse_options(["中文 文件.warc", ""])
  assert_eq(unicode.positionals, ["中文 文件.warc", ""])
  let errors : Array[(Array[String], String)] = [
    (["--format"], "--format requires a value"),
    (["-o"], "-o requires a value"),
    (["--output"], "--output requires a value"),
    (["--title"], "--title requires a value"),
    (["--url"], "--url requires a value"),
    (["--date"], "--date requires a value"),
    (["--timestamp"], "--timestamp requires a value"),
    (["--tail-bytes"], "--tail-bytes requires a value"),
    (["--tail-bytes", "0"], "--tail-bytes requires a positive integer, got '0'"),
    (["--tail-bytes=-1"], "--tail-bytes requires a positive integer, got '-1'"),
    (
      ["--tail-bytes=abc"],
      "--tail-bytes requires a positive integer, got 'abc'",
    ),
    (["--tail-bytes="], "--tail-bytes requires a positive integer, got ''"),
    (["--bogus"], "unknown option '--bogus'"),
    (["-x"], "unknown option '-x'"),
    (["--json=1"], "unknown option '--json=1'"),
    (["--strict=1"], "unknown option '--strict=1'"),
    (["--help=1"], "unknown option '--help=1'"),
    (["---"], "unknown option '---'"),
    (["--formatx"], "unknown option '--formatx'"),
  ]
  for e in errors {
    let (args, msg) = e
    match wb20_parse_got(args) {
      Ok(_) => abort("expected usage error for " + msg)
      Err(got) => assert_eq(got, msg)
    }
  }
  let help = parse_options(["-h", "-V"])
  assert_true(help.help)
  assert_true(help.version)
}

///|
test "B20 fuzz: detect_format magic precedence and extension fallback" {
  let fixed : Array[(String, Bytes, Result[ArchiveFormat, String])] = [
    ("x", b"PK\x03\x04rest", Ok(Wacz)),
    ("x.warc", b"PK\x03\x04", Ok(Wacz)),
    ("x.warc.gz", b"PK\x05\x06", Ok(Wacz)),
    (
      "x",
      b"PK\x07\x08",
      Err(
        "unrecognized archive format for 'x' (expected .warc, .warc.gz, or .wacz)",
      ),
    ),
    ("x", b"\x1f\x8b\x08\x00", Ok(WarcGz)),
    ("x.wacz", b"\x1f\x8b", Ok(WarcGz)),
    ("x", b"WARC/1.1\r\n", Ok(Warc)),
    ("x.wacz", b"WARC/", Ok(Warc)),
    (
      "x",
      b"WARC",
      Err(
        "unrecognized archive format for 'x' (expected .warc, .warc.gz, or .wacz)",
      ),
    ),
    (
      "x",
      b"warc/1.1",
      Err(
        "unrecognized archive format for 'x' (expected .warc, .warc.gz, or .wacz)",
      ),
    ),
    (
      "x",
      b"",
      Err(
        "unrecognized archive format for 'x' (expected .warc, .warc.gz, or .wacz)",
      ),
    ),
    ("a.warc", b"", Ok(Warc)),
    ("a.warc.gz", b"", Ok(WarcGz)),
    ("a.gz", b"", Ok(WarcGz)),
    ("a.wacz", b"", Ok(Wacz)),
    ("a.WARC", b"", Ok(Warc)),
    ("a.WARC.GZ", b"", Ok(WarcGz)),
    ("a.WACZ", b"", Ok(Wacz)),
    ("a.warc.gz.warc", b"", Ok(Warc)),
    (
      "a.warc.gz/",
      b"",
      Err(
        "unrecognized archive format for 'a.warc.gz/' (expected .warc, .warc.gz, or .wacz)",
      ),
    ),
    (
      "",
      b"",
      Err(
        "unrecognized archive format for '' (expected .warc, .warc.gz, or .wacz)",
      ),
    ),
    (".warc", b"", Ok(Warc)),
    ("dir/中文.warc", b"", Ok(Warc)),
    ("dir/中文.warc.gz", b"", Ok(WarcGz)),
    ("dir/中文.wacz", b"", Ok(Wacz)),
  ]
  for f in fixed {
    let (path, prefix, expected) = f
    let got = wb20_detect_got(path, prefix)
    match got {
      Ok(a) =>
        match expected {
          Ok(b) => assert_eq(a.name(), b.name())
          Err(_) => abort("expected error for " + path)
        }
      Err(a) =>
        match expected {
          Ok(_) => abort("unexpected error: " + a)
          Err(b) => assert_eq(a, b)
        }
    }
  }
  let paths : Array[String] = [
    "x", "a.warc", "a.warc.gz", "a.gz", "a.wacz", "a.WARC", "a.WARC.GZ", "a.WACZ",
    "dir/a.warc", "dir\\a.warc.gz", "a.warc.gz.warc", "a.warc.gz/", "", ".warc",
    "中文.warc", "a.b.c", "a.warc.bak", "a.wacz.gz",
  ]
  let prefixes : Array[Bytes] = [
    b"", b"P", b"PK", b"PK\x03", b"PK\x03\x04", b"PK\x05\x06", b"PK\x07\x08", b"\x1f",
    b"\x1f\x8b", b"\x1f\x8b\x08\x00", b"WARC", b"WARC/", b"WARC/1.1", b"warc/", b"XXXX",
    b"\x00\x00\x00\x00",
  ]
  for path in paths {
    for prefix in prefixes {
      let got = wb20_detect_got(path, prefix)
      let expected = wb20_detect_ref(path, prefix)
      match got {
        Ok(a) =>
          match expected {
            Ok(b) => assert_eq(a.name(), b.name())
            Err(_) => abort("expected error for " + path)
          }
        Err(a) =>
          match expected {
            Ok(_) => abort("unexpected error: " + a)
            Err(b) => assert_eq(a, b)
          }
      }
    }
  }
  let mut state = 0x1122334455667788UL
  for _ in 0..<300 {
    state = wb20_next(state)
    let len = (state % 9UL).to_int()
    let bytes : Array[Byte] = []
    for _ in 0..<len {
      state = wb20_next(state)
      bytes.push((state % 256UL).to_int().to_byte())
    }
    let prefix = Bytes::from_array(bytes)
    state = wb20_next(state)
    let path = paths[(state % paths.length().to_uint64()).to_int()]
    let got = wb20_detect_got(path, prefix)
    let expected = wb20_detect_ref(path, prefix)
    match got {
      Ok(a) =>
        match expected {
          Ok(b) => assert_eq(a.name(), b.name())
          Err(_) => abort("expected error for " + path)
        }
      Err(a) =>
        match expected {
          Ok(_) => abort("unexpected error: " + a)
          Err(b) => assert_eq(a, b)
        }
    }
  }
}

///|
test "B20 fuzz: basename and derive_warc_filename handle separators and Unicode" {
  let cases : Array[(String, String)] = [
    ("a/b/c.warc.gz", "c.warc.gz"),
    ("c.warc", "c.warc"),
    ("a\\b\\c.warc", "c.warc"),
    ("/", ""),
    ("\\", ""),
    ("///", ""),
    ("a/", ""),
    ("a\\", ""),
    ("a//b///c", "c"),
    ("a/b\\c/d", "d"),
    ("", ""),
    ("中文/文件.warc", "文件.warc"),
    ("目录\\文件.warc.gz", "文件.warc.gz"),
    ("a/中文😀.wacz", "中文😀.wacz"),
    ("no-sep", "no-sep"),
    ("/leading", "leading"),
    ("\\leading", "leading"),
  ]
  for c in cases {
    let (path, expected) = c
    assert_eq(basename(path), expected)
    assert_eq(basename(path), wb20_basename_ref(path))
  }
  let paths : Array[String] = [
    "", "/", "a", "a.warc", "a.warc.gz", "a.wacz", "dir/a.warc", "dir/a.warc.gz",
    "dir/a.wacz", "dir\\a.warc", "中文/文件.warc", "a.WARC", "a/", "a//b//c.warc.gz",
    "noext", ".warc", "a.warc.gz.warc",
  ]
  for path in paths {
    for format in [Warc, WarcGz, Wacz] {
      assert_eq(
        derive_warc_filename(path, format),
        wb20_derive_ref(path, format),
      )
    }
  }
  assert_eq(derive_warc_filename("dir/a.warc", Warc), "a.warc.gz")
  assert_eq(derive_warc_filename("dir/a.warc.gz", Warc), "a.warc.gz")
  assert_eq(derive_warc_filename("dir/a.warc.gz", WarcGz), "a.warc.gz")
  assert_eq(derive_warc_filename("dir/a.wacz", Wacz), "a.wacz")
  assert_eq(derive_warc_filename("dir/a.WARC", Warc), "a.WARC.gz")
  assert_eq(derive_warc_filename("dir/a.WARC.GZ", Warc), "a.WARC.GZ")
  assert_eq(derive_warc_filename("dir/a.gz", Warc), "a.warc.gz")
  assert_eq(derive_warc_filename("dir/a.warc", WarcGz), "a.warc.gz")
  assert_eq(derive_warc_filename("dir/a", WarcGz), "a.warc.gz")
  assert_eq(derive_warc_filename("dir/a.warc ", Warc), "a.warc.gz")
  assert_eq(derive_warc_filename("", Warc), "")
  assert_eq(derive_warc_filename("", WarcGz), "")
  assert_eq(derive_warc_filename("", Wacz), "")
}

///|
test "B20 fuzz: record_stats_add matches reference accumulators" {
  let empty = new_record_stats()
  assert_eq(empty.count, 0)
  assert_eq(empty.first_offset, None)
  assert_eq(empty.last_offset, None)
  assert_eq(empty.total_record_bytes, 0L)
  assert_eq(empty.total_payload_bytes, 0L)
  assert_eq(empty.min_record_length, None)
  assert_eq(empty.max_record_length, None)
  let types = [
    "response", "request", "warcinfo", "resource", "metadata", "revisit", "custom",
    "unknown",
  ]
  let mut state = 0xCAFEBABE12345678UL
  for _ in 0..<100 {
    let stats = new_record_stats()
    let mut count = 0
    let type_counts : Map[String, Int32] = Map([])
    let mut first : Int64? = None
    let mut last : Int64? = None
    let mut total_rec = 0L
    let mut total_payload = 0L
    let mut min_len : Int64? = None
    let mut max_len : Int64? = None
    let n = ((state >> 4) % 9UL).to_int()
    for _ in 0..<n {
      state = wb20_next(state)
      let wt_idx = (state % (types.length() + 1).to_uint64()).to_int()
      let wt = if wt_idx == types.length() { None } else { Some(types[wt_idx]) }
      state = wb20_next(state)
      let offset = (state % 100000UL).to_int().to_int64()
      state = wb20_next(state)
      let rec_len = (state % 5000UL).to_int().to_int64()
      state = wb20_next(state)
      let payload_len = (state % 1000UL).to_int()
      let rec = wb20_rec(wt, None, None, offset, rec_len, payload_len)
      record_stats_add(stats, rec)
      count = count + 1
      let key = match wt {
        Some(t) => t
        None => "unknown"
      }
      let prev = match type_counts.get(key) {
        Some(v) => v
        None => 0
      }
      type_counts[key] = prev + 1
      if first is None {
        first = Some(offset)
      }
      last = Some(offset)
      total_rec = total_rec + rec_len
      total_payload = total_payload + payload_len.to_int64()
      match min_len {
        None => min_len = Some(rec_len)
        Some(v) => if rec_len < v { min_len = Some(rec_len) }
      }
      match max_len {
        None => max_len = Some(rec_len)
        Some(v) => if rec_len > v { max_len = Some(rec_len) }
      }
    }
    assert_eq(stats.count, count)
    assert_eq(stats.first_offset, first)
    assert_eq(stats.last_offset, last)
    assert_eq(stats.total_record_bytes, total_rec)
    assert_eq(stats.total_payload_bytes, total_payload)
    assert_eq(stats.min_record_length, min_len)
    assert_eq(stats.max_record_length, max_len)
    for k, v in type_counts {
      assert_eq(stats.type_counts.get(k), Some(v))
    }
    for k, v in stats.type_counts {
      assert_eq(type_counts.get(k), Some(v))
    }
  }
  let stats = new_record_stats()
  let r1 = wb20_rec(Some("response"), None, None, 100L, 300L, 10)
  let r2 = wb20_rec(Some("request"), None, None, 50L, 100L, 0)
  let r3 = wb20_rec(None, None, None, 400L, 200L, 20)
  record_stats_add(stats, r1)
  record_stats_add(stats, r2)
  record_stats_add(stats, r3)
  assert_eq(stats.count, 3)
  assert_eq(stats.first_offset, Some(100L))
  assert_eq(stats.last_offset, Some(400L))
  assert_eq(stats.total_record_bytes, 600L)
  assert_eq(stats.total_payload_bytes, 30L)
  assert_eq(stats.min_record_length, Some(100L))
  assert_eq(stats.max_record_length, Some(300L))
  assert_eq(stats.type_counts.get("response"), Some(1))
  assert_eq(stats.type_counts.get("request"), Some(1))
  assert_eq(stats.type_counts.get("unknown"), Some(1))
}

///|
test "B20 fuzz: find_main_page selects first response url and date" {
  let empty : Array[@codec.WarcRecord] = []
  assert_eq(find_main_page(empty), (None, None))
  let only_other = [
    wb20_rec(
      Some("warcinfo"),
      Some("https://e/info"),
      Some("2026-01-01"),
      0L,
      10L,
      0,
    ),
    wb20_rec(
      Some("request"),
      Some("https://e/req"),
      Some("2026-01-02"),
      10L,
      10L,
      0,
    ),
  ]
  assert_eq(find_main_page(only_other), (None, None))
  let first_resp = [
    wb20_rec(
      Some("warcinfo"),
      Some("https://e/info"),
      Some("2026-01-01"),
      0L,
      10L,
      0,
    ),
    wb20_rec(
      Some("response"),
      Some("https://e/page"),
      Some("2026-01-02"),
      10L,
      10L,
      0,
    ),
    wb20_rec(
      Some("response"),
      Some("https://e/other"),
      Some("2026-01-03"),
      20L,
      10L,
      0,
    ),
  ]
  assert_eq(
    find_main_page(first_resp),
    (Some("https://e/page"), Some("2026-01-02")),
  )
  let split = [
    wb20_rec(Some("response"), Some("https://e/url-only"), None, 0L, 10L, 0),
    wb20_rec(Some("response"), None, Some("2026-01-02"), 10L, 10L, 0),
  ]
  assert_eq(find_main_page(split), (Some("https://e/url-only"), None))
  let date_only = [
    wb20_rec(Some("response"), None, Some("2026-01-02"), 0L, 10L, 0),
  ]
  assert_eq(find_main_page(date_only), (None, Some("2026-01-02")))
  let url_only = [
    wb20_rec(Some("response"), Some("https://e/url"), None, 0L, 10L, 0),
  ]
  assert_eq(find_main_page(url_only), (Some("https://e/url"), None))
  let case_insensitive = [
    wb20_rec(
      Some("Response"),
      Some("https://e/case"),
      Some("2026-01-02"),
      0L,
      10L,
      0,
    ),
  ]
  assert_eq(
    find_main_page(case_insensitive),
    (Some("https://e/case"), Some("2026-01-02")),
  )
  let empty_fields = [
    wb20_rec(Some("response"), Some(""), Some(""), 0L, 10L, 0),
  ]
  assert_eq(find_main_page(empty_fields), (Some(""), Some("")))
}

///|
test "B20 fuzz: JSON helpers preserve adversarial strings and Int64 exactness" {
  let evil = "a\"b\\c\n\t\r\u{0000}\u{001F}中文😀</script>&<>"
  wb20_roundtrip_string(evil)
  wb20_roundtrip_string("")
  wb20_roundtrip_string("plain")
  wb20_roundtrip_string("line1\nline2\r\nline3")
  wb20_roundtrip_string("quote\"backslash\\slash/")
  wb20_roundtrip_string("中文😀")
  let ints : Array[Int64] = [
    0L, 1L, -1L, 9007199254740991L, 9007199254740992L, 9007199254740993L, -9007199254740993L,
    9223372036854775807L, -9223372036854775808L, 1234567890123456789L,
  ]
  for v in ints {
    let encoded = json_int64(v).stringify(escape_slash=false)
    assert_eq(encoded, v.to_string())
    assert_eq(opt_int64_string(Some(v)), v.to_string())
  }
  assert_eq(opt_int64_string(None), "-")
  assert_eq(json_opt_int64(None).stringify(escape_slash=false), "null")
  assert_eq(
    json_opt_int64(Some(9007199254740993L)).stringify(escape_slash=false),
    "9007199254740993",
  )
  assert_eq(json_opt_string(None).stringify(escape_slash=false), "null")
  assert_eq(json_opt_string(Some("x")).stringify(escape_slash=false), "\"x\"")
  assert_eq(severity_name(@validate.Error), "error")
  assert_eq(severity_name(@validate.Warning), "warning")
  assert_eq(ValidateMode::name(Strict), "strict")
  assert_eq(ValidateMode::name(Compat), "compat")
  assert_eq(ArchiveFormat::name(Warc), "warc")
  assert_eq(ArchiveFormat::name(WarcGz), "warc.gz")
  assert_eq(ArchiveFormat::name(Wacz), "wacz")
  assert_eq(error_exit_code(Usage("x")), 2)
  assert_eq(error_exit_code(Io("x")), 2)
  assert_eq(error_exit_code(Data("x")), 1)
  assert_eq(error_message(Usage("u")), "u")
  assert_eq(error_message(Io("i")), "i")
  assert_eq(error_message(Data("d")), "d")
  assert_eq(error_message(Usage("")), "")
  assert_eq(error_message(Data("中文😀")), "中文😀")
}

///|
test "B20 fuzz: inspect_json and validate_json handle adversarial fields" {
  let evil = "a\"b\\c\n\t\r\u{0000}中文😀</script>"
  let stats = new_record_stats()
  let r1 = wb20_rec(
    Some("response"),
    None,
    None,
    9007199254740993L,
    9007199254740995L,
    10,
  )
  let r2 = wb20_rec(Some("request"), None, None, 2L, 3L, 0)
  record_stats_add(stats, r1)
  record_stats_add(stats, r2)
  let ij = inspect_json(evil, WarcGz, 9007199254740997L, stats, None)
  let obj = wb20_obj(ij)
  assert_eq(wb20_str(obj, "file"), evil)
  assert_eq(wb20_str(obj, "format"), "warc.gz")
  assert_eq(wb20_num(obj, "size_bytes"), 9007199254740997.0)
  assert_eq(wb20_num(obj, "records"), 2.0)
  let types = wb20_nested(obj, "types")
  assert_eq(wb20_num(types, "response"), 1.0)
  assert_eq(wb20_num(types, "request"), 1.0)
  let offsets = wb20_nested(obj, "offsets")
  assert_eq(wb20_num(offsets, "first"), 9007199254740993.0)
  assert_eq(wb20_num(offsets, "last"), 2.0)
  assert_eq(wb20_num(offsets, "total_record_bytes"), 9007199254740998.0)
  assert_eq(wb20_num(offsets, "total_payload_bytes"), 10.0)
  assert_eq(wb20_num(offsets, "min_record_length"), 3.0)
  assert_eq(wb20_num(offsets, "max_record_length"), 9007199254740995.0)
  assert_true(ij.contains("9007199254740997"))
  assert_true(ij.contains("9007199254740993"))
  assert_true(ij.contains("9007199254740995"))
  assert_true(ij.contains("9007199254740998"))
  assert_true(!obj.contains("wacz"))
  let empty_stats = new_record_stats()
  let ej = inspect_json("empty.warc", Warc, 0L, empty_stats, None)
  let eobj = wb20_obj(ej)
  assert_eq(wb20_num(eobj, "records"), 0.0)
  let eoffsets = wb20_nested(eobj, "offsets")
  assert_true(wb20_is_null(eoffsets, "first"))
  assert_true(wb20_is_null(eoffsets, "last"))
  assert_true(wb20_is_null(eoffsets, "min_record_length"))
  assert_true(wb20_is_null(eoffsets, "max_record_length"))
  let records = @warc.parse_archive(@warc.sample_archive_bytes()).unwrap()
  let archive_bytes = @warc.encode_archive_gz(records)
  let gz_records = @warc.parse_archive_gz(archive_bytes).unwrap()
  let pkg = @warc.package_wacz(
    gz_records,
    archive_bytes,
    warc_filename="sample.warc.gz",
    title="T",
  ).unwrap()
  let info = @warc.verify_wacz(pkg.bytes).unwrap()
  let wj = inspect_json(evil, Wacz, 123L, stats, Some(info))
  let wobj = wb20_obj(wj)
  let wacz = wb20_nested(wobj, "wacz")
  assert_eq(wb20_str(wacz, "wacz_version"), "1.1.1")
  assert_eq(wb20_str(wacz, "title"), "T")
  assert_eq(wb20_num(wacz, "entry_count"), info.entry_count.to_double())
  assert_eq(wb20_num(wacz, "resource_count"), info.resource_count.to_double())
  assert_eq(wb20_num(wacz, "page_count"), info.page_count.to_double())
  assert_eq(
    wb20_num(wacz, "cdxj_entry_count"),
    info.cdxj_entry_count.to_double(),
  )
  assert_eq(
    wb20_num(wacz, "range_verified_records"),
    info.range_verified_records.to_double(),
  )
  assert_eq(
    wb20_arr(wacz, "archive_paths").length(),
    info.archive_paths.length(),
  )
  assert_eq(wb20_arr(wacz, "index_paths").length(), info.index_paths.length())
  assert_eq(wb20_str(wacz, "datapackage_digest"), info.datapackage_digest_json)
  let diag1 : @validate.Diagnostic = {
    severity: @validate.Error,
    code: "CODE\"\\\n" + evil,
    record_index: 3,
    offset: 9007199254740993L,
    message: "msg " + evil,
  }
  let diag2 : @validate.Diagnostic = {
    severity: @validate.Warning,
    code: "WARN",
    record_index: -1,
    offset: 0L,
    message: "warn",
  }
  let report : @validate.ValidationReport = {
    record_count: 4,
    error_count: 1,
    warning_count: 1,
    diagnostics: [diag1, diag2],
  }
  let vj = validate_json(evil, Wacz, Compat, report, Some(info))
  let vobj = wb20_obj(vj)
  assert_eq(wb20_str(vobj, "file"), evil)
  assert_eq(wb20_str(vobj, "format"), "wacz")
  assert_eq(wb20_str(vobj, "mode"), "compat")
  assert_true(!wb20_bool(vobj, "valid"))
  assert_eq(wb20_num(vobj, "record_count"), 4.0)
  assert_eq(wb20_num(vobj, "error_count"), 1.0)
  assert_eq(wb20_num(vobj, "warning_count"), 1.0)
  assert_true(wb20_bool(vobj, "wacz_verified"))
  assert_eq(wb20_str(vobj, "wacz_version"), "1.1.1")
  let diags = wb20_arr(vobj, "diagnostics")
  assert_eq(diags.length(), 2)
  let d0 = match diags[0] {
    Json::Object(m) => m
    _ => abort("diagnostic 0 not object")
  }
  assert_eq(wb20_str(d0, "severity"), "error")
  assert_eq(wb20_str(d0, "code"), diag1.code)
  assert_eq(wb20_num(d0, "record_index"), 3.0)
  assert_eq(wb20_str(d0, "message"), diag1.message)
  assert_true(vj.contains("9007199254740993"))
  let d1 = match diags[1] {
    Json::Object(m) => m
    _ => abort("diagnostic 1 not object")
  }
  assert_eq(wb20_str(d1, "severity"), "warning")
  assert_eq(wb20_str(d1, "code"), "WARN")
  assert_eq(wb20_num(d1, "record_index"), -1.0)
  let valid_report : @validate.ValidationReport = {
    record_count: 0,
    error_count: 0,
    warning_count: 0,
    diagnostics: [],
  }
  let vj2 = validate_json("ok.warc", Warc, Strict, valid_report, None)
  let vobj2 = wb20_obj(vj2)
  assert_true(wb20_bool(vobj2, "valid"))
  assert_eq(wb20_arr(vobj2, "diagnostics").length(), 0)
  assert_true(!vobj2.contains("wacz_verified"))
  let ej2 = validate_error_json(evil, Wacz, Compat, "bad " + evil)
  let eobj2 = wb20_obj(ej2)
  assert_eq(wb20_str(eobj2, "file"), evil)
  assert_eq(wb20_str(eobj2, "format"), "wacz")
  assert_eq(wb20_str(eobj2, "mode"), "compat")
  assert_true(!wb20_bool(eobj2, "valid"))
  assert_eq(wb20_str(eobj2, "error"), "bad " + evil)
}

///|
test "B20 fuzz: verify_json, pack_json, and clean_json serialize fields" {
  let evil = "a\"b\\c\n\t中文😀</script>"
  let records = @warc.parse_archive(@warc.sample_archive_bytes()).unwrap()
  let archive_bytes = @warc.encode_archive_gz(records)
  let gz_records = @warc.parse_archive_gz(archive_bytes).unwrap()
  let pkg = @warc.package_wacz(
    gz_records,
    archive_bytes,
    warc_filename="sample.warc.gz",
    title="T",
  ).unwrap()
  let info = @warc.verify_wacz(pkg.bytes).unwrap()
  let vj = verify_json(evil, info)
  let vobj = wb20_obj(vj)
  assert_eq(wb20_str(vobj, "file"), evil)
  assert_true(wb20_bool(vobj, "valid"))
  assert_eq(wb20_str(vobj, "wacz_version"), info.wacz_version)
  assert_eq(wb20_str(vobj, "title"), "T")
  assert_eq(wb20_num(vobj, "entry_count"), info.entry_count.to_double())
  assert_eq(wb20_num(vobj, "resource_count"), info.resource_count.to_double())
  assert_eq(wb20_num(vobj, "page_count"), info.page_count.to_double())
  assert_eq(
    wb20_num(vobj, "cdxj_entry_count"),
    info.cdxj_entry_count.to_double(),
  )
  assert_eq(
    wb20_num(vobj, "range_verified_records"),
    info.range_verified_records.to_double(),
  )
  assert_eq(
    wb20_arr(vobj, "archive_paths").length(),
    info.archive_paths.length(),
  )
  assert_eq(wb20_arr(vobj, "index_paths").length(), info.index_paths.length())
  assert_eq(wb20_str(vobj, "datapackage_digest"), info.datapackage_digest_json)
  let pj = pack_json(
    evil,
    "out " + evil,
    WarcGz,
    records.length(),
    archive_bytes.length(),
    pkg,
    Some("https://example.org/"),
    None,
  )
  let pobj = wb20_obj(pj)
  assert_eq(wb20_str(pobj, "file"), evil)
  assert_eq(wb20_str(pobj, "output"), "out " + evil)
  assert_eq(wb20_str(pobj, "format"), "warc.gz")
  assert_eq(wb20_num(pobj, "records"), records.length().to_double())
  assert_eq(wb20_num(pobj, "warc_bytes"), archive_bytes.length().to_double())
  assert_eq(wb20_num(pobj, "wacz_bytes"), pkg.bytes.length().to_double())
  assert_eq(wb20_str(pobj, "warc_entry"), pkg.warc_entry_path)
  assert_eq(wb20_str(pobj, "index_entry"), pkg.index_entry_path)
  assert_eq(wb20_str(pobj, "pages_entry"), pkg.pages_entry_path)
  assert_eq(wb20_str(pobj, "datapackage_digest"), pkg.datapackage_digest_json)
  assert_eq(wb20_str(pobj, "main_page_url"), "https://example.org/")
  assert_true(wb20_is_null(pobj, "main_page_date"))
  let pj2 = pack_json("a.warc", "b.wacz", Warc, 0, 0, pkg, None, None)
  let pobj2 = wb20_obj(pj2)
  assert_true(wb20_is_null(pobj2, "main_page_url"))
  assert_true(wb20_is_null(pobj2, "main_page_date"))
  let st : @corpus.CorpusStats = {
    total_records: 10,
    html_candidates: 8,
    kept_documents: 3,
    dropped_non_html: 2,
    dropped_http_status: 1,
    dropped_too_short: 1,
    dropped_low_quality: 1,
    dropped_language: 1,
    dropped_exact_dup: 1,
    dropped_near_dup: 1,
    total_input_bytes: 9007199254740993L,
    total_output_chars: 123L,
  }
  let cj = clean_json(evil, "out " + evil, Wacz, st, 456)
  let cobj = wb20_obj(cj)
  assert_eq(wb20_str(cobj, "file"), evil)
  assert_eq(wb20_str(cobj, "output"), "out " + evil)
  assert_eq(wb20_str(cobj, "format"), "wacz")
  assert_eq(wb20_num(cobj, "records"), 10.0)
  assert_eq(wb20_num(cobj, "kept_documents"), 3.0)
  assert_eq(wb20_num(cobj, "jsonl_bytes"), 456.0)
  let dropped = wb20_nested(cobj, "dropped")
  assert_eq(wb20_num(dropped, "non_html"), 2.0)
  assert_eq(wb20_num(dropped, "http_status"), 1.0)
  assert_eq(wb20_num(dropped, "too_short"), 1.0)
  assert_eq(wb20_num(dropped, "low_quality"), 1.0)
  assert_eq(wb20_num(dropped, "language"), 1.0)
  assert_eq(wb20_num(dropped, "exact_dup"), 1.0)
  assert_eq(wb20_num(dropped, "near_dup"), 1.0)
}

///|
fn wb20_segmented_raw_chunked() -> Array[@codec.WarcRecord] {
  let raw_body = b"5\r\nhello\r\n0\r\n\r\n"
  let full = b"HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nTransfer-Encoding: chunked\r\n\r\n" +
    raw_body
  let split = full.length() / 2
  let seg1 = full[0:split].to_owned()
  let seg2 = full[split:].to_owned()
  let origin = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "response"),
      ("WARC-Record-ID", "<urn:uuid:seg-orig>"),
      ("WARC-Date", "2026-12-24T00:00:00Z"),
      ("WARC-Target-URI", "https://example.org/segmented"),
      ("Content-Type", "application/http; msgtype=response"),
      ("WARC-Segment-Number", "1"),
      ("WARC-Payload-Digest", @digest.format_warc_digest_sha1(raw_body)),
      ("WARC-Block-Digest", @digest.format_warc_digest_sha1(seg1)),
      ("Content-Length", seg1.length().to_string()),
    ],
    seg1,
  )
  let cont = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "continuation"),
      ("WARC-Record-ID", "<urn:uuid:seg-cont>"),
      ("WARC-Date", "2026-12-24T00:00:00Z"),
      ("WARC-Target-URI", "https://example.org/segmented"),
      ("WARC-Segment-Origin-ID", "<urn:uuid:seg-orig>"),
      ("WARC-Segment-Number", "2"),
      ("WARC-Segment-Total-Length", full.length().to_string()),
      ("WARC-Payload-Digest", @digest.format_warc_digest_sha1(raw_body)),
      ("WARC-Block-Digest", @digest.format_warc_digest_sha1(seg2)),
      ("Content-Length", seg2.length().to_string()),
    ],
    seg2,
  )
  [origin, cont]
}

///|
fn wb20_compat_report(
  records : Array[@codec.WarcRecord],
) -> @validate.ValidationReport {
  @warc.validate_archive_with_options(
    records,
    @validate.ValidationOptions::compat(),
  )
}

///|
fn wb20_strict_report(
  records : Array[@codec.WarcRecord],
) -> @validate.ValidationReport {
  @warc.validate_archive_with_options(
    records,
    @validate.ValidationOptions::strict(),
  )
}

///|
fn wb20_count_code(report : @validate.ValidationReport, code : String) -> Int32 {
  let mut n = 0
  for d in report.diagnostics {
    if d.code == code {
      n = n + 1
    }
  }
  n
}

///|
test "B20 fuzz: library compat classification for raw-chunked and non-HTTP payloads" {
  let raw_body = b"5\r\nhello\r\n0\r\n\r\n"
  let resp = wb20_raw_chunked_response("resp", raw_body)
  let req = wb20_raw_chunked_request("req", raw_body)
  let non_chunked_payload = b"HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: 5\r\n\r\nhello"
  let non_chunked = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "response"),
      ("WARC-Record-ID", "<urn:uuid:non-chunked>"),
      ("WARC-Date", "2026-12-24T00:00:00Z"),
      ("WARC-Target-URI", "https://example.org/nc"),
      ("Content-Type", "application/http; msgtype=response"),
      ("Content-Length", non_chunked_payload.length().to_string()),
      ("WARC-Payload-Digest", @digest.format_warc_digest_sha1(b"hello")),
    ],
    non_chunked_payload,
  )
  let decoded_digest_resp = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "response"),
      ("WARC-Record-ID", "<urn:uuid:decoded>"),
      ("WARC-Date", "2026-12-24T00:00:00Z"),
      ("WARC-Target-URI", "https://example.org/decoded"),
      ("Content-Type", "application/http; msgtype=response"),
      (
        "Content-Length",
        (b"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n" + raw_body)
        .length()
        .to_string(),
      ),
      ("WARC-Payload-Digest", @digest.format_warc_digest_sha1(b"hello")),
    ],
    b"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n" + raw_body,
  )
  let malformed = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "response"),
      ("WARC-Record-ID", "<urn:uuid:malformed>"),
      ("WARC-Date", "2026-12-24T00:00:00Z"),
      ("WARC-Target-URI", "https://example.org/bad"),
      ("Content-Type", "application/http; msgtype=response"),
      ("WARC-Payload-Digest", @digest.format_warc_digest_sha1(raw_body)),
    ],
    b"not http at all",
  )
  let nonhttp_payload = b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nTransfer-Encoding: chunked\r\n\r\n" +
    raw_body
  let nonhttp = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "response"),
      ("WARC-Record-ID", "<urn:uuid:nonhttp>"),
      ("WARC-Date", "2026-12-24T00:00:00Z"),
      ("WARC-Target-URI", "https://example.org/nonhttp"),
      ("Content-Type", "text/plain"),
      ("Content-Length", nonhttp_payload.length().to_string()),
      ("WARC-Block-Digest", @digest.format_warc_digest_sha1(nonhttp_payload)),
      ("WARC-Payload-Digest", @digest.format_warc_digest_sha1(raw_body)),
    ],
    nonhttp_payload,
  )
  let wrong_digest = @codec.make_record(
    @header.Warc1_1,
    [
      ("WARC-Type", "response"),
      ("WARC-Record-ID", "<urn:uuid:wrong>"),
      ("WARC-Date", "2026-12-24T00:00:00Z"),
      ("WARC-Target-URI", "https://example.org/wrong"),
      ("Content-Type", "application/http; msgtype=response"),
      ("WARC-Payload-Digest", @digest.format_warc_digest_sha1(b"not the body")),
    ],
    b"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n" + raw_body,
  )
  for rec in [resp, req] {
    let strict = wb20_strict_report([rec])
    assert_false(strict.is_valid())
    assert_eq(strict.error_count, 1)
    assert_eq(wb20_count_code(strict, "PAYLOAD_DIGEST_MATCHES_RAW_CHUNKED"), 1)
    let compat = wb20_compat_report([rec])
    assert_true(compat.is_valid())
    assert_eq(compat.error_count, 0)
    assert_eq(compat.warning_count, 1)
    assert_eq(wb20_count_code(compat, "PAYLOAD_DIGEST_MATCHES_RAW_CHUNKED"), 1)
    assert_eq(compat.diagnostics[0].severity, @validate.Warning)
  }
  for rec in [non_chunked, decoded_digest_resp] {
    let strict = wb20_strict_report([rec])
    let compat = wb20_compat_report([rec])
    assert_true(strict.is_valid())
    assert_true(compat.is_valid())
    assert_eq(strict, compat)
  }
  let malformed_strict = wb20_strict_report([malformed])
  let malformed_compat = wb20_compat_report([malformed])
  assert_false(malformed_strict.is_valid())
  assert_eq(malformed_strict, malformed_compat)
  assert_eq(wb20_count_code(malformed_strict, "INVALID_HTTP_PAYLOAD"), 1)
  let nonhttp_strict = wb20_strict_report([nonhttp])
  let nonhttp_compat = wb20_compat_report([nonhttp])
  assert_false(nonhttp_strict.is_valid())
  assert_false(nonhttp_compat.is_valid())
  assert_eq(nonhttp_strict, nonhttp_compat)
  assert_eq(wb20_count_code(nonhttp_compat, "PAYLOAD_DIGEST_MISMATCH"), 1)
  assert_eq(
    wb20_count_code(nonhttp_compat, "PAYLOAD_DIGEST_MATCHES_RAW_CHUNKED"),
    0,
  )
  let wrong_strict = wb20_strict_report([wrong_digest])
  let wrong_compat = wb20_compat_report([wrong_digest])
  assert_false(wrong_strict.is_valid())
  assert_false(wrong_compat.is_valid())
  assert_eq(wrong_strict, wrong_compat)
  assert_eq(wb20_count_code(wrong_compat, "PAYLOAD_DIGEST_MISMATCH"), 1)
}

///|
test "B20 fuzz: library compat handles segmented raw-chunked digests" {
  let records = wb20_segmented_raw_chunked()
  let strict = wb20_strict_report(records)
  assert_false(strict.is_valid())
  assert_eq(strict.error_count, 2)
  assert_eq(wb20_count_code(strict, "PAYLOAD_DIGEST_MATCHES_RAW_CHUNKED"), 2)
  let compat = wb20_compat_report(records)
  assert_true(compat.is_valid())
  assert_eq(compat.error_count, 0)
  assert_eq(compat.warning_count, 2)
  assert_eq(wb20_count_code(compat, "PAYLOAD_DIGEST_MATCHES_RAW_CHUNKED"), 2)
  for d in compat.diagnostics {
    assert_eq(d.severity, @validate.Warning)
  }
}

///|
test "B20 fuzz: append_truncated_warning and classify_parse_error invariants" {
  let diag1 : @validate.Diagnostic = {
    severity: @validate.Error,
    code: "OTHER_ERROR",
    record_index: 0,
    offset: 7L,
    message: "err",
  }
  let diag2 : @validate.Diagnostic = {
    severity: @validate.Warning,
    code: "SOME_WARNING",
    record_index: 1,
    offset: 9L,
    message: "warn",
  }
  let report : @validate.ValidationReport = {
    record_count: 3,
    error_count: 1,
    warning_count: 1,
    diagnostics: [diag1, diag2],
  }
  let unchanged = append_truncated_warning(report, None, 123L)
  assert_eq(unchanged, report)
  let with_trunc = append_truncated_warning(
    report,
    Some("unexpected eof"),
    123L,
  )
  assert_eq(with_trunc.record_count, 3)
  assert_eq(with_trunc.error_count, 1)
  assert_eq(with_trunc.warning_count, 2)
  assert_eq(with_trunc.diagnostics.length(), 3)
  assert_eq(with_trunc.diagnostics[0], diag1)
  assert_eq(with_trunc.diagnostics[1], diag2)
  let trunc = with_trunc.diagnostics[2]
  assert_eq(trunc.severity, @validate.Warning)
  assert_eq(trunc.code, "TRUNCATED_ARCHIVE")
  assert_eq(trunc.record_index, -1)
  assert_eq(trunc.offset, 123L)
  assert_true(trunc.message.contains("unexpected eof"))
  assert_true(trunc.message.contains("validated 3 parsed prefix record(s)"))
  let empty_report : @validate.ValidationReport = {
    record_count: 0,
    error_count: 0,
    warning_count: 0,
    diagnostics: [],
  }
  let empty_trunc = append_truncated_warning(empty_report, Some("eof"), 0L)
  assert_eq(empty_trunc.record_count, 0)
  assert_eq(empty_trunc.error_count, 0)
  assert_eq(empty_trunc.warning_count, 1)
  assert_eq(empty_trunc.diagnostics.length(), 1)
  assert_true(
    empty_trunc.diagnostics[0].message.contains(
      "validated 0 parsed prefix record(s)",
    ),
  )
  assert_eq(
    classify_parse_error(@codec.UnexpectedEof("x")),
    "TRUNCATED_ARCHIVE",
  )
  assert_eq(
    classify_parse_error(@codec.InvalidTrailingSeparator("x")),
    "TRUNCATED_ARCHIVE",
  )
  assert_eq(
    classify_parse_error(@codec.GzipError(@gzip.UnexpectedEof("x"))),
    "TRUNCATED_ARCHIVE",
  )
  assert_eq(
    classify_parse_error(@codec.GzipError(@gzip.ChecksumMismatch("x"))),
    "PARSE_ERROR",
  )
  assert_eq(
    classify_parse_error(@codec.GzipError(@gzip.InvalidHeader("x"))),
    "PARSE_ERROR",
  )
  assert_eq(
    classify_parse_error(@codec.InvalidContentLength("x")),
    "PARSE_ERROR",
  )
  assert_eq(classify_parse_error(@codec.LimitExceeded("x")), "PARSE_ERROR")
}
