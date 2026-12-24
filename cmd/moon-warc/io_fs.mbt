///|
fn cli_args() -> Array[String] {
  let args = @env.args()
  if args.length() <= 1 {
    []
  } else {
    args[1:].to_owned()
  }
}

///|
async fn stream_file(
  path : String,
  chunk_size : Int32,
  on_chunk : (BytesView) -> Bool,
) -> Unit raise CliError {
  try {
    let file = @fs.open(path, mode=ReadOnly)
    defer file.close()
    let buf = FixedArray::make(chunk_size, b'\x00')
    while true {
      let n = file.read_into(buf.mut_view())
      if n <= 0 {
        break
      }
      if !on_chunk(buf.unsafe_reinterpret_as_bytes()[:n]) {
        break
      }
    }
  } catch {
    err => raise Io("failed to read '" + path + "': " + err.to_string())
  }
}

///|
async fn read_file_bytes(path : String) -> Bytes raise CliError {
  @fs.read_binary(path) catch {
    err => raise Io("failed to read '" + path + "': " + err.to_string())
  }
}

///|
async fn write_file_bytes(path : String, data : Bytes) -> Unit raise CliError {
  @fs.write_binary(path, data) catch {
    err => raise Io("failed to write '" + path + "': " + err.to_string())
  }
}

///|
async fn read_prefix(path : String, max_len : Int32) -> Bytes raise CliError {
  try {
    let file = @fs.open(path, mode=ReadOnly)
    defer file.close()
    let buf = FixedArray::make(max_len, b'\x00')
    let n = file.read_into(buf.mut_view())
    if n <= 0 {
      b""
    } else {
      buf.unsafe_reinterpret_as_bytes()[:n].to_owned()
    }
  } catch {
    err => raise Io("failed to read '" + path + "': " + err.to_string())
  }
}

///|
async fn path_kind(
  path : String,
  follow_symlink~ : Bool = true,
) -> PathKind raise CliError {
  let kind = @fs.kind(path, follow_symlink~) catch {
    err => raise Io("failed to stat '" + path + "': " + err.to_string())
  }
  match kind {
    @fs.Directory => PathDir
    @fs.Regular => PathFile
    _ => PathOther
  }
}

///|
async fn list_dir(path : String) -> Array[String] raise CliError {
  @fs.readdir(path, sort=true) catch {
    err =>
      raise Io("failed to list directory '" + path + "': " + err.to_string())
  }
}

///|
fn cli_exit(code : Int32) -> Unit {
  @env.exit(code)
}
