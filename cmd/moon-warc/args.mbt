///|
suberror CliError {
  Usage(String)
  Io(String)
  Data(String)
}

///|
fn error_exit_code(err : CliError) -> Int32 {
  match err {
    Usage(_) => 2
    Io(_) => 2
    Data(_) => 1
  }
}

///|
fn error_message(err : CliError) -> String {
  match err {
    Usage(msg) => msg
    Io(msg) => msg
    Data(msg) => msg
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
    positionals: [],
  }
}

///|
fn parse_options(args : Array[String]) -> Options raise CliError {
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
        raise Usage("--format requires a value")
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
        raise Usage(arg + " requires a value")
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
        raise Usage("--title requires a value")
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
        raise Usage("--url requires a value")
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
        raise Usage("--date requires a value")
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
        raise Usage("--timestamp requires a value")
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
        raise Usage("--tail-bytes requires a value")
      }
      opts.tail_bytes = Some(parse_positive_int64("--tail-bytes", args[i + 1]))
      i = i + 2
      continue
    }
    if arg.has_prefix("--tail-bytes=") {
      opts.tail_bytes = Some(
        parse_positive_int64("--tail-bytes", arg[13:].to_owned()),
      )
      i = i + 1
      continue
    }
    if arg.has_prefix("-") && arg != "-" {
      raise Usage("unknown option '" + arg + "'")
    }
    opts.positionals.push(arg)
    i = i + 1
  }
  opts
}

///|
fn parse_positive_int64(flag : String, value : String) -> Int64 raise CliError {
  let parsed = @string.parse_int64(value.trim()) catch {
    _ => raise Usage(flag + " requires a positive integer, got '" + value + "'")
  }
  if parsed <= 0L {
    raise Usage(flag + " requires a positive integer, got '" + value + "'")
  }
  parsed
}

///|
fn basename(path : String) -> String {
  let mut last = -1
  for i in 0..<path.length() {
    let c = path[i]
    if c == '/' || c == '\\' {
      last = i
    }
  }
  if last < 0 {
    path
  } else {
    path[last + 1:].to_owned()
  }
}
