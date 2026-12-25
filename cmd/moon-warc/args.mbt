///|
suberror CliError {
  Usage(String)
  Io(String)
  Data(String)
}

///|
fn error_exit_code(err : CliError) -> Int32 {
  match err {
    Data(_) => 1
    _ => 2
  }
}

///|
fn error_message(err : CliError) -> String {
  match err {
    Usage(m) | Io(m) | Data(m) => m
  }
}

///|
enum ValidateMode {
  Strict
  Compat
}

///|
fn ValidateMode::name(self : ValidateMode) -> String {
  match self {
    Strict => "strict"
    Compat => "compat"
  }
}

///|
struct Options {
  mut json : Bool
  mut strict : Bool
  mut compat : Bool
  mut help : Bool
  mut version : Bool
  mut format : String?
  mut output : String?
  mut title : String?
  mut url : String?
  mut date : String?
  mut timestamp : String?
  mut tail_bytes : Int64?
  mut snapshot_id : String?
  mut offset : Int64?
  mut length : Int64?
  mut max_body_bytes : Int64?
  mut body_encoding : String?
  mut no_body : Bool
  mut archive_id : String?
  mut archive_sha256 : String?
  mut corpus_artifact_id : String?
  mut dedup_method : String?
  mut simhash_max_hamming : Int32?
  mut minhash_threshold : Double?
  mut keep : String?
  mut preview_clusters : Int32?
  mut max_documents : Int32?
  mut report : String?
  mut preview_examples : Int32?
  mut manifest : String?
  mut fields : String?
  mut include_provenance : Bool
  mut provenance_flag : Bool
  mut no_provenance : Bool
  mut split_bytes : Int64?
  mut name : String?
  mut max_bytes : Int64?
  positionals : Array[String]
}

///|
fn new_options() -> Options {
  {
    json: false,
    strict: false,
    compat: false,
    help: false,
    version: false,
    format: None,
    output: None,
    title: None,
    url: None,
    date: None,
    timestamp: None,
    tail_bytes: None,
    snapshot_id: None,
    offset: None,
    length: None,
    max_body_bytes: None,
    body_encoding: None,
    no_body: false,
    archive_id: None,
    archive_sha256: None,
    corpus_artifact_id: None,
    dedup_method: None,
    simhash_max_hamming: None,
    minhash_threshold: None,
    keep: None,
    preview_clusters: None,
    max_documents: None,
    report: None,
    preview_examples: None,
    manifest: None,
    fields: None,
    include_provenance: true,
    provenance_flag: false,
    no_provenance: false,
    split_bytes: None,
    name: None,
    max_bytes: None,
    positionals: [],
  }
}

///|
fn set_option(o : Options, k : String, v : String) -> Bool raise CliError {
  match k {
    "format" => o.format = Some(v)
    "output" => o.output = Some(v)
    "title" => o.title = Some(v)
    "url" => o.url = Some(v)
    "date" => o.date = Some(v)
    "timestamp" => o.timestamp = Some(v)
    "tail-bytes" => o.tail_bytes = Some(parse_positive_int64("--tail-bytes", v))
    "snapshot-id" => o.snapshot_id = Some(v)
    "offset" => o.offset = Some(parse_nonneg_int64("--offset", v))
    "length" => o.length = Some(parse_positive_int64("--length", v))
    "max-body-bytes" =>
      o.max_body_bytes = Some(parse_positive_int64("--max-body-bytes", v))
    "body-encoding" => o.body_encoding = Some(v)
    "archive-id" => o.archive_id = Some(v)
    "archive-sha256" => o.archive_sha256 = Some(v)
    "corpus-artifact-id" => o.corpus_artifact_id = Some(v)
    "method" => o.dedup_method = Some(v)
    "simhash-max-hamming" =>
      o.simhash_max_hamming = Some(
        parse_int32_range("--simhash-max-hamming", v, 0, 16),
      )
    "minhash-threshold" =>
      o.minhash_threshold = Some(
        parse_double_range("--minhash-threshold", v, 0.5, 1.0),
      )
    "keep" => o.keep = Some(v)
    "preview-clusters" =>
      o.preview_clusters = Some(
        parse_int32_range("--preview-clusters", v, 0, 100),
      )
    "max-documents" =>
      o.max_documents = Some(
        parse_int32_range("--max-documents", v, 1, 1000000),
      )
    "report" => o.report = Some(v)
    "preview-examples" =>
      o.preview_examples = Some(
        parse_int32_range("--preview-examples", v, 0, 20),
      )
    "manifest" => o.manifest = Some(v)
    "fields" => o.fields = Some(v)
    "split-bytes" =>
      o.split_bytes = Some(parse_positive_int64("--split-bytes", v))
    "name" => o.name = Some(v)
    "max-bytes" => o.max_bytes = Some(parse_positive_int64("--max-bytes", v))
    _ => return false
  }
  true
}

///|
fn parse_options(args : Array[String]) -> Options raise CliError {
  let opts = new_options()
  let mut i = 0
  let mut end = false
  while i < args.length() {
    let arg = args[i]
    let mut step = 1
    if end {
      opts.positionals.push(arg)
    } else if arg == "--" {
      end = true
    } else if arg == "--json" {
      opts.json = true
    } else if arg == "--strict" {
      opts.strict = true
    } else if arg == "--compat" {
      opts.compat = true
    } else if arg == "--help" || arg == "-h" {
      opts.help = true
    } else if arg == "--version" || arg == "-V" {
      opts.version = true
    } else if arg == "--include-provenance" {
      opts.include_provenance = true
      opts.provenance_flag = true
    } else if arg == "--no-provenance" {
      opts.include_provenance = false
      opts.provenance_flag = true
      opts.no_provenance = true
    } else if arg == "--no-body" {
      opts.no_body = true
    } else if arg == "-o" || arg.has_prefix("--") {
      let body = if arg == "-o" { "output" } else { arg[2:].to_owned() }
      let (key, inline) = match body.find("=") {
        Some(eq) => (body[:eq].to_owned(), Some(body[eq + 1:].to_owned()))
        None => (body, None)
      }
      let known = [
        "format", "output", "title", "url", "date", "timestamp", "tail-bytes", "snapshot-id",
        "offset", "length", "max-body-bytes", "body-encoding", "archive-id", "archive-sha256",
        "corpus-artifact-id", "method", "simhash-max-hamming", "minhash-threshold",
        "keep", "preview-clusters", "max-documents", "report", "preview-examples",
        "manifest", "fields", "split-bytes", "name", "max-bytes",
      ]
      if !known.contains(key) {
        raise Usage("unknown option '\{arg}'")
      }
      let value = match inline {
        Some(v) => v
        None => {
          if i + 1 >= args.length() {
            raise Usage(arg + " requires a value")
          }
          step = 2
          args[i + 1]
        }
      }
      if !set_option(opts, key, value) {
        raise Usage("unknown option '\{arg}'")
      }
    } else if arg.has_prefix("-") && arg != "-" {
      raise Usage("unknown option '\{arg}'")
    } else {
      opts.positionals.push(arg)
    }
    i = i + step
  }
  opts
}

///|
fn parse_positive_int64(flag : String, value : String) -> Int64 raise CliError {
  let parsed = @string.parse_int64(value.trim()) catch { _ => 0L }
  if parsed <= 0L {
    raise Usage("\{flag} requires a positive integer, got '\{value}'")
  }
  parsed
}

///|
fn parse_nonneg_int64(flag : String, value : String) -> Int64 raise CliError {
  let parsed = @string.parse_int64(value.trim()) catch { _ => -1L }
  if parsed < 0L {
    raise Usage("\{flag} requires a non-negative integer, got '\{value}'")
  }
  parsed
}

///|
fn parse_int32_range(
  flag : String,
  value : String,
  min : Int32,
  max : Int32,
) -> Int32 raise CliError {
  let parsed = @string.parse_int(value.trim()) catch { _ => min - 1 }
  if parsed < min || parsed > max {
    raise Usage(
      "\{flag} requires an integer in [\{min}, \{max}], got '\{value}'",
    )
  }
  parsed
}

///|
fn parse_double_range(
  flag : String,
  value : String,
  min : Double,
  max : Double,
) -> Double raise CliError {
  let parsed = @string.parse_double(value.trim()) catch { _ => -1.0 }
  if parsed.is_nan() || parsed < min || parsed > max {
    raise Usage("\{flag} requires a number in [\{min}, \{max}], got '\{value}'")
  }
  parsed
}

///|
fn basename(path : String) -> String {
  let last = path
    .rev_find("/")
    .unwrap_or(-1)
    .max(path.rev_find("\\").unwrap_or(-1))
  path[last + 1:].to_owned()
}
