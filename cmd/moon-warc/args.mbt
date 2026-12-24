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
fn set_option(o : Options, k : String, v : String) -> Bool raise CliError {
  match k {
    "format" => o.format = Some(v)
    "output" => o.output = Some(v)
    "title" => o.title = Some(v)
    "url" => o.url = Some(v)
    "date" => o.date = Some(v)
    "timestamp" => o.timestamp = Some(v)
    "tail-bytes" => o.tail_bytes = Some(parse_positive_int64("--tail-bytes", v))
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
    } else if arg == "-o" || arg.has_prefix("--") {
      let body = if arg == "-o" { "output" } else { arg[2:].to_owned() }
      let (key, inline) = match body.find("=") {
        Some(eq) => (body[:eq].to_owned(), Some(body[eq + 1:].to_owned()))
        None => (body, None)
      }
      let known = [
        "format", "output", "title", "url", "date", "timestamp", "tail-bytes",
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
fn basename(path : String) -> String {
  let last = path
    .rev_find("/")
    .unwrap_or(-1)
    .max(path.rev_find("\\").unwrap_or(-1))
  path[last + 1:].to_owned()
}
