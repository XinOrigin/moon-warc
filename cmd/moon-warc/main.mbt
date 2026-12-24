///|
fn print_version() -> Unit {
  println("moon-warc " + @warc.library_version())
}

///|
fn print_help(cmd : String) -> Unit {
  let text = match cmd {
    "inspect" =>
      "Usage: moon-warc inspect <file-or-dir>... [--json]\n\nDetect .warc / .warc.gz / .wacz and print record count, type\ndistribution, and offset summary. .warc and .warc.gz files are\nstreamed in 64 KiB chunks; .warc.gz offsets/lengths are compressed\ngzip member offsets as used by CDXJ/WACZ range reads.\n\nMultiple files and/or directories are accepted. Directories are\nscanned recursively for .warc, .warc.gz, and .wacz files; batch\noutput adds a summary (JSON: files[] + summary)."
    "validate" =>
      "Usage: moon-warc validate <file-or-dir>... [--strict|--compat] [--json]\n\nValidate ISO 28500 conformance. --strict is the default.\n--compat downgrades known producer quirks (raw-chunked payload\ndigest, truncated archive prefix) to warnings.\nExit codes: 0 valid, 1 invalid, 2 usage or I/O error.\n\nMultiple files and/or directories are accepted. Directories are\nscanned recursively for .warc, .warc.gz, and .wacz files; batch\noutput adds a summary (JSON: files[] + summary). Batch exit code\nis 2 on any I/O error, else 1 if any file is invalid or failed."
    "index" =>
      "Usage: moon-warc index <file> [--format cdxj|cdx11] [-o <out>]\n\nBuild a CDXJ (default) or CDX-11 index. Without -o, print to stdout."
    "pack" =>
      "Usage: moon-warc pack <file> -o <out.wacz> [--title <title>] [--url <url>] [--date <date>] [--json]\n\nPackage a .warc or .warc.gz archive as WACZ 1.1.1."
    "verify" =>
      "Usage: moon-warc verify <file.wacz> [--json]\n\nVerify a WACZ 1.1.1 container, manifests, CDXJ, and WARC ranges."
    "clean" =>
      "Usage: moon-warc clean <file-or-dir>... -o <out.jsonl> [--json]\n\nClean and deduplicate HTML captures into LLM corpus JSONL.\nMultiple files and/or directories are accepted; directories are\nscanned recursively for .warc, .warc.gz, and .wacz files. All\ninputs are cleaned into one combined JSONL with cross-file\ndeduplication."
    "replay" =>
      "Usage: moon-warc replay <wacz-url> [--url <target-url>] [--timestamp <ts>] [--tail-bytes <n>] [-o <out>] [--json]\n\nReplay a capture from a remote .wacz over HTTP 206 Range requests.\nWithout --url, replays the first page in pages.jsonl; without\n--timestamp, replays the latest capture of that URL. -o writes the\nraw response body to a file. --tail-bytes sets the ZIP tail probe\nsize (default 65664)."
    _ =>
      "moon-warc \{@warc.library_version()}\n\nUsage:\n  moon-warc <command> [options]\n\nCommands:\n  inspect <file-or-dir>... [--json]\n      Detect .warc / .warc.gz / .wacz and print record count, type\n      distribution, and offset summary. Multiple files or a directory\n      (recursive .warc/.warc.gz/.wacz scan) produce a batch summary.\n  validate <file-or-dir>... [--strict|--compat] [--json]\n      Validate ISO 28500 conformance. Exit 0 valid, 1 invalid,\n      2 usage or I/O error. Batch mode exits 2 on any I/O error,\n      else 1 if any file is invalid or failed.\n  index <file> [--format cdxj|cdx11] [-o <out>]\n      Build a CDXJ (default) or CDX-11 index.\n  pack <file> -o <out.wacz> [--title <title>] [--url <url>] [--date <date>] [--json]\n      Package a .warc or .warc.gz archive as WACZ 1.1.1.\n  verify <file.wacz> [--json]\n      Verify a WACZ 1.1.1 container, manifests, CDXJ, and WARC ranges.\n  clean <file-or-dir>... -o <out.jsonl> [--json]\n      Clean and deduplicate HTML captures into LLM corpus JSONL.\n      Multiple files or a directory are cleaned into one combined\n      JSONL with cross-file deduplication.\n  replay <wacz-url> [--url <target-url>] [--timestamp <ts>] [--tail-bytes <n>] [-o <out>] [--json]\n      Replay a capture from a remote .wacz over HTTP 206 Range requests.\n  --help, -h\n      Show this help.\n  --version, -V\n      Show the moon-warc version.\n\nExit codes:\n  0  success / valid\n  1  validation, verification, or archive data error\n  2  usage or I/O error"
  }
  println(text)
}

///|
fn early(opts : Options, cmd : String) -> Bool {
  match (opts.help, opts.version) {
    (true, _) => print_help(cmd)
    (false, true) => print_version()
    _ => return false
  }
  true
}

///|
fn reject(o : Options, c : String, a : String) -> Unit raise CliError {
  let bad = (o.strict && !a.contains("s")) ||
    (o.compat && !a.contains("c")) ||
    (o.json && !a.contains("j")) ||
    (o.format is Some(_) && !a.contains("f")) ||
    (o.output is Some(_) && !a.contains("o")) ||
    (o.title is Some(_) && !a.contains("t")) ||
    (o.url is Some(_) && !a.contains("u")) ||
    (o.date is Some(_) && !a.contains("d"))
  if bad {
    raise Usage("unsupported option for " + c)
  }
}

///|
fn require_output(opts : Options, msg : String) -> String raise CliError {
  match opts.output {
    Some(o) => o
    None => raise Usage(msg)
  }
}

///|
async fn dispatch(cmd : String, args : Array[String]) -> Int32 raise CliError {
  let opts = parse_options(args)
  if early(opts, cmd) {
    return 0
  }
  let (allowed, max_pos, err_msg) = match cmd {
    "inspect" => ("j", -1, "inspect requires at least one <file-or-directory>")
    "validate" =>
      ("jsc", -1, "validate requires at least one <file-or-directory>")
    "index" => ("fo", 1, "index requires exactly one <file>")
    "pack" => ("jotud", 1, "pack requires exactly one <file>")
    "verify" => ("j", 1, "verify requires exactly one <file.wacz>")
    "clean" => ("jo", -1, "clean requires at least one <file-or-directory>")
    _ => ("joud", 1, "replay requires exactly one <wacz-url>")
  }
  reject(opts, cmd, allowed)
  if cmd == "validate" && opts.strict && opts.compat {
    raise Usage("--strict and --compat are mutually exclusive")
  }
  let n = opts.positionals.length()
  if n < 1 || (max_pos > 0 && n > 1) {
    raise Usage(err_msg)
  }
  let mode = match opts.compat {
    true => Compat
    false => Strict
  }
  match cmd {
    "inspect" => cinspect(opts.positionals, opts.json)
    "validate" => cmd_validate((opts.positionals, mode, opts.json))
    "index" => cmd_index(opts.positionals[0], opts)
    "pack" =>
      cpack(
        opts.positionals[0],
        require_output(opts, "pack requires -o <out.wacz>"),
        opts,
      )
    "verify" => cmd_verify(opts.positionals[0], opts.json)
    "clean" =>
      cclean(
        opts.positionals,
        require_output(opts, "clean requires -o <out.jsonl>"),
        opts,
      )
    _ => cmd_replay(opts.positionals[0], opts)
  }
}

///|
async fn run_cli(args : Array[String]) -> Int32 raise CliError {
  if args.is_empty() {
    print_help("")
    return 0
  }
  let first = args[0]
  if first == "--help" || first == "-h" || first == "help" {
    print_help("")
    return 0
  }
  if first == "--version" || first == "-V" || first == "version" {
    print_version()
    return 0
  }
  let rest = args[1:].to_owned()
  match first {
    "inspect" | "validate" | "index" | "pack" | "verify" | "clean" | "replay" =>
      dispatch(first, rest)
    _ => raise Usage("unknown command '\{first}'")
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
      if err is Usage(_) {
        eprintln("Run 'moon-warc --help' for usage.")
      }
      code = error_exit_code(err)
    }
  }
  cli_exit(code)
}
