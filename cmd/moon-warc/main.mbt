///|
fn print_version() -> Unit {
  println("moon-warc " + @warc.library_version())
}

///|
fn print_help() -> Unit {
  println("moon-warc " + @warc.library_version())
  println("")
  println("Usage:")
  println("  moon-warc <command> [options]")
  println("")
  println("Commands:")
  println("  inspect <file-or-dir>... [--json]")
  println("      Detect .warc / .warc.gz / .wacz and print record count, type")
  println(
    "      distribution, and offset summary. Multiple files or a directory",
  )
  println(
    "      (recursive .warc/.warc.gz/.wacz scan) produce a batch summary.",
  )
  println("  validate <file-or-dir>... [--strict|--compat] [--json]")
  println("      Validate ISO 28500 conformance. Exit 0 valid, 1 invalid,")
  println("      2 usage or I/O error. Batch mode exits 2 on any I/O error,")
  println("      else 1 if any file is invalid or failed.")
  println("  index <file> [--format cdxj|cdx11] [-o <out>]")
  println("      Build a CDXJ (default) or CDX-11 index.")
  println(
    "  pack <file> -o <out.wacz> [--title <title>] [--url <url>] [--date <date>] [--json]",
  )
  println("      Package a .warc or .warc.gz archive as WACZ 1.1.1.")
  println("  verify <file.wacz> [--json]")
  println(
    "      Verify a WACZ 1.1.1 container, manifests, CDXJ, and WARC ranges.",
  )
  println("  clean <file-or-dir>... -o <out.jsonl> [--json]")
  println("      Clean and deduplicate HTML captures into LLM corpus JSONL.")
  println("      Multiple files or a directory are cleaned into one combined")
  println("      JSONL with cross-file deduplication.")
  println(
    "  replay <wacz-url> [--url <target-url>] [--timestamp <ts>] [--tail-bytes <n>] [-o <out>] [--json]",
  )
  println(
    "      Replay a capture from a remote .wacz over HTTP 206 Range requests.",
  )
  println("  --help, -h")
  println("      Show this help.")
  println("  --version, -V")
  println("      Show the moon-warc version.")
  println("")
  println("Exit codes:")
  println("  0  success / valid")
  println("  1  validation, verification, or archive data error")
  println("  2  usage or I/O error")
}

///|
fn print_command_help(cmd : String) -> Unit {
  match cmd {
    "inspect" => {
      println("Usage: moon-warc inspect <file-or-dir>... [--json]")
      println("")
      println("Detect .warc / .warc.gz / .wacz and print record count, type")
      println("distribution, and offset summary. .warc and .warc.gz files are")
      println(
        "streamed in 64 KiB chunks; .warc.gz offsets/lengths are compressed",
      )
      println("gzip member offsets as used by CDXJ/WACZ range reads.")
      println("")
      println("Multiple files and/or directories are accepted. Directories are")
      println("scanned recursively for .warc, .warc.gz, and .wacz files; batch")
      println("output adds a summary (JSON: files[] + summary).")
    }
    "validate" => {
      println(
        "Usage: moon-warc validate <file-or-dir>... [--strict|--compat] [--json]",
      )
      println("")
      println("Validate ISO 28500 conformance. --strict is the default.")
      println("--compat downgrades known producer quirks (raw-chunked payload")
      println("digest, truncated archive prefix) to warnings.")
      println("Exit codes: 0 valid, 1 invalid, 2 usage or I/O error.")
      println("")
      println("Multiple files and/or directories are accepted. Directories are")
      println("scanned recursively for .warc, .warc.gz, and .wacz files; batch")
      println(
        "output adds a summary (JSON: files[] + summary). Batch exit code",
      )
      println("is 2 on any I/O error, else 1 if any file is invalid or failed.")
    }
    "index" => {
      println("Usage: moon-warc index <file> [--format cdxj|cdx11] [-o <out>]")
      println("")
      println(
        "Build a CDXJ (default) or CDX-11 index. Without -o, print to stdout.",
      )
    }
    "pack" => {
      println(
        "Usage: moon-warc pack <file> -o <out.wacz> [--title <title>] [--url <url>] [--date <date>] [--json]",
      )
      println("")
      println("Package a .warc or .warc.gz archive as WACZ 1.1.1.")
    }
    "verify" => {
      println("Usage: moon-warc verify <file.wacz> [--json]")
      println("")
      println(
        "Verify a WACZ 1.1.1 container, manifests, CDXJ, and WARC ranges.",
      )
    }
    "clean" => {
      println("Usage: moon-warc clean <file-or-dir>... -o <out.jsonl> [--json]")
      println("")
      println("Clean and deduplicate HTML captures into LLM corpus JSONL.")
      println("Multiple files and/or directories are accepted; directories are")
      println("scanned recursively for .warc, .warc.gz, and .wacz files. All")
      println("inputs are cleaned into one combined JSONL with cross-file")
      println("deduplication.")
    }
    "replay" => {
      println(
        "Usage: moon-warc replay <wacz-url> [--url <target-url>] [--timestamp <ts>] [--tail-bytes <n>] [-o <out>] [--json]",
      )
      println("")
      println(
        "Replay a capture from a remote .wacz over HTTP 206 Range requests.",
      )
      println("Without --url, replays the first page in pages.jsonl; without")
      println(
        "--timestamp, replays the latest capture of that URL. -o writes the",
      )
      println(
        "raw response body to a file. --tail-bytes sets the ZIP tail probe",
      )
      println("size (default 65664).")
    }
    _ => print_help()
  }
}

///|
async fn dispatch_inspect(args : Array[String]) -> Int32 raise CliError {
  let opts = parse_options(args)
  if opts.help {
    print_command_help("inspect")
    return 0
  }
  if opts.version {
    print_version()
    return 0
  }
  if opts.strict ||
    opts.compat ||
    opts.format is Some(_) ||
    opts.output is Some(_) ||
    opts.title is Some(_) ||
    opts.url is Some(_) ||
    opts.date is Some(_) {
    raise Usage("unsupported option for inspect")
  }
  if opts.positionals.length() < 1 {
    raise Usage("inspect requires at least one <file-or-directory>")
  }
  cmd_inspect(opts.positionals, opts.json)
}

///|
async fn dispatch_validate(args : Array[String]) -> Int32 raise CliError {
  let opts = parse_options(args)
  if opts.help {
    print_command_help("validate")
    return 0
  }
  if opts.version {
    print_version()
    return 0
  }
  if opts.format is Some(_) ||
    opts.output is Some(_) ||
    opts.title is Some(_) ||
    opts.url is Some(_) ||
    opts.date is Some(_) {
    raise Usage("unsupported option for validate")
  }
  if opts.strict && opts.compat {
    raise Usage("--strict and --compat are mutually exclusive")
  }
  if opts.positionals.length() < 1 {
    raise Usage("validate requires at least one <file-or-directory>")
  }
  let mode = if opts.compat { Compat } else { Strict }
  cmd_validate(opts.positionals, mode, opts.json)
}

///|
async fn dispatch_index(args : Array[String]) -> Int32 raise CliError {
  let opts = parse_options(args)
  if opts.help {
    print_command_help("index")
    return 0
  }
  if opts.version {
    print_version()
    return 0
  }
  if opts.json ||
    opts.strict ||
    opts.compat ||
    opts.title is Some(_) ||
    opts.url is Some(_) ||
    opts.date is Some(_) {
    raise Usage("unsupported option for index")
  }
  if opts.positionals.length() != 1 {
    raise Usage("index requires exactly one <file>")
  }
  let format_name = match opts.format {
    Some(f) => f
    None => "cdxj"
  }
  cmd_index(opts.positionals[0], format_name, opts.output)
}

///|
async fn dispatch_pack(args : Array[String]) -> Int32 raise CliError {
  let opts = parse_options(args)
  if opts.help {
    print_command_help("pack")
    return 0
  }
  if opts.version {
    print_version()
    return 0
  }
  if opts.strict || opts.compat || opts.format is Some(_) {
    raise Usage("unsupported option for pack")
  }
  if opts.positionals.length() != 1 {
    raise Usage("pack requires exactly one <file>")
  }
  let output = match opts.output {
    Some(o) => o
    None => raise Usage("pack requires -o <out.wacz>")
  }
  cmd_pack(
    opts.positionals[0],
    output,
    opts.title,
    opts.url,
    opts.date,
    opts.json,
  )
}

///|
async fn dispatch_verify(args : Array[String]) -> Int32 raise CliError {
  let opts = parse_options(args)
  if opts.help {
    print_command_help("verify")
    return 0
  }
  if opts.version {
    print_version()
    return 0
  }
  if opts.strict ||
    opts.compat ||
    opts.format is Some(_) ||
    opts.output is Some(_) ||
    opts.title is Some(_) ||
    opts.url is Some(_) ||
    opts.date is Some(_) {
    raise Usage("unsupported option for verify")
  }
  if opts.positionals.length() != 1 {
    raise Usage("verify requires exactly one <file.wacz>")
  }
  cmd_verify(opts.positionals[0], opts.json)
}

///|
async fn dispatch_clean(args : Array[String]) -> Int32 raise CliError {
  let opts = parse_options(args)
  if opts.help {
    print_command_help("clean")
    return 0
  }
  if opts.version {
    print_version()
    return 0
  }
  if opts.strict ||
    opts.compat ||
    opts.format is Some(_) ||
    opts.title is Some(_) ||
    opts.url is Some(_) ||
    opts.date is Some(_) {
    raise Usage("unsupported option for clean")
  }
  if opts.positionals.length() < 1 {
    raise Usage("clean requires at least one <file-or-directory>")
  }
  let output = match opts.output {
    Some(o) => o
    None => raise Usage("clean requires -o <out.jsonl>")
  }
  cmd_clean(opts.positionals, output, opts.json)
}

///|
async fn dispatch_replay(args : Array[String]) -> Int32 raise CliError {
  let opts = parse_options(args)
  if opts.help {
    print_command_help("replay")
    return 0
  }
  if opts.version {
    print_version()
    return 0
  }
  if opts.strict ||
    opts.compat ||
    opts.format is Some(_) ||
    opts.title is Some(_) {
    raise Usage("unsupported option for replay")
  }
  if opts.positionals.length() != 1 {
    raise Usage("replay requires exactly one <wacz-url>")
  }
  let timestamp = match opts.timestamp {
    Some(t) => Some(t)
    None => opts.date
  }
  cmd_replay(
    opts.positionals[0],
    opts.url,
    timestamp,
    opts.tail_bytes,
    opts.output,
    opts.json,
  )
}

///|
async fn run_cli(args : Array[String]) -> Int32 raise CliError {
  if args.is_empty() {
    print_help()
    return 0
  }
  let first = args[0]
  if first == "--help" || first == "-h" || first == "help" {
    print_help()
    return 0
  }
  if first == "--version" || first == "-V" || first == "version" {
    print_version()
    return 0
  }
  let rest : Array[String] = if args.length() > 1 {
    args[1:].to_owned()
  } else {
    []
  }
  match first {
    "inspect" => dispatch_inspect(rest)
    "validate" => dispatch_validate(rest)
    "index" => dispatch_index(rest)
    "pack" => dispatch_pack(rest)
    "verify" => dispatch_verify(rest)
    "clean" => dispatch_clean(rest)
    "replay" => dispatch_replay(rest)
    _ => raise Usage("unknown command '" + first + "'")
  }
}

///|
async fn main {
  let args = cli_args()
  let mut code = 0
  try {
    code = run_cli(args)
  } catch {
    err => {
      eprintln("error: " + error_message(err))
      match err {
        Usage(_) => eprintln("Run 'moon-warc --help' for usage.")
        _ => ()
      }
      code = error_exit_code(err)
    }
  }
  cli_exit(code)
}
