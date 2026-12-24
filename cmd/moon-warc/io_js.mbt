///|
extern "js" fn node_open_sync(path : String) -> Int32 =
  #| (path) => {
  #|   try { return require("node:fs").openSync(path, "r"); }
  #|   catch (e) {
  #|     globalThis.__moon_warc_cli_err = String((e && e.message) || e);
  #|     return -1;
  #|   }
  #| }

///|
extern "js" fn node_read_sync(
  fd : Int32,
  buf : Bytes,
  offset : Int32,
  len : Int32,
) -> Int32 =
  #| (fd, buf, offset, len) => {
  #|   try { return require("node:fs").readSync(fd, buf, offset, len, null); }
  #|   catch (e) {
  #|     globalThis.__moon_warc_cli_err = String((e && e.message) || e);
  #|     return -1;
  #|   }
  #| }

///|
extern "js" fn node_close_sync(fd : Int32) -> Unit =
  #| (fd) => {
  #|   try { require("node:fs").closeSync(fd); } catch (e) {}
  #| }

///|
extern "js" fn node_read_file_sync(path : String) -> Bytes =
  #| (path) => {
  #|   try { return new Uint8Array(require("node:fs").readFileSync(path)); }
  #|   catch (e) {
  #|     globalThis.__moon_warc_cli_err = String((e && e.message) || e);
  #|     return new Uint8Array(0);
  #|   }
  #| }

///|
extern "js" fn node_write_file_sync(path : String, data : Bytes) -> Unit =
  #| (path, data) => {
  #|   try { require("node:fs").writeFileSync(path, data); }
  #|   catch (e) {
  #|     globalThis.__moon_warc_cli_err = String((e && e.message) || e);
  #|   }
  #| }

///|
extern "js" fn node_last_error() -> String =
  #| () => {
  #|   const e = globalThis.__moon_warc_cli_err || "";
  #|   globalThis.__moon_warc_cli_err = "";
  #|   return e;
  #| }

///|
fn cli_args() -> Array[String] {
  let args = @env.args()
  if args.length() <= 2 {
    []
  } else {
    args[2:].to_owned()
  }
}

///|
async fn stream_file(
  path : String,
  chunk_size : Int32,
  on_chunk : (BytesView) -> Bool,
) -> Unit raise CliError {
  @async.pause()
  let fd = node_open_sync(path)
  if fd < 0 {
    raise Io("failed to open '" + path + "': " + node_last_error())
  }
  defer node_close_sync(fd)
  let buf = Bytes::make(chunk_size, b'\x00')
  while true {
    let n = node_read_sync(fd, buf, 0, chunk_size)
    if n < 0 {
      raise Io("failed to read '" + path + "': " + node_last_error())
    }
    if n == 0 {
      break
    }
    if !on_chunk(buf[:n]) {
      break
    }
  }
}

///|
async fn read_file_bytes(path : String) -> Bytes raise CliError {
  @async.pause()
  let data = node_read_file_sync(path)
  let err = node_last_error()
  if !err.is_empty() {
    raise Io("failed to read '" + path + "': " + err)
  }
  data
}

///|
async fn write_file_bytes(path : String, data : Bytes) -> Unit raise CliError {
  @async.pause()
  node_write_file_sync(path, data)
  let err = node_last_error()
  if !err.is_empty() {
    raise Io("failed to write '" + path + "': " + err)
  }
}

///|
async fn read_prefix(path : String, max_len : Int32) -> Bytes raise CliError {
  @async.pause()
  let fd = node_open_sync(path)
  if fd < 0 {
    raise Io("failed to open '" + path + "': " + node_last_error())
  }
  defer node_close_sync(fd)
  let buf = Bytes::make(max_len, b'\x00')
  let n = node_read_sync(fd, buf, 0, max_len)
  if n < 0 {
    raise Io("failed to read '" + path + "': " + node_last_error())
  }
  buf[:n].to_owned()
}

///|
extern "js" fn node_stat_kind_sync(
  path : String,
  follow_symlink : Bool,
) -> Int32 =
  #| (path, follow) => {
  #|   try {
  #|     const fs = require("node:fs");
  #|     const st = follow ? fs.statSync(path) : fs.lstatSync(path);
  #|     if (st.isDirectory()) return 1;
  #|     if (st.isFile()) return 0;
  #|     return 2;
  #|   } catch (e) {
  #|     globalThis.__moon_warc_cli_err = String((e && e.message) || e);
  #|     return -1;
  #|   }
  #| }

///|
extern "js" fn node_readdir_sync(path : String) -> FixedArray[String] =
  #| (path) => {
  #|   try { return require("node:fs").readdirSync(path).sort(); }
  #|   catch (e) {
  #|     globalThis.__moon_warc_cli_err = String((e && e.message) || e);
  #|     return [];
  #|   }
  #| }

///|
async fn path_kind(
  path : String,
  follow_symlink~ : Bool = true,
) -> PathKind raise CliError {
  @async.pause()
  let code = node_stat_kind_sync(path, follow_symlink)
  if code < 0 {
    raise Io("failed to stat '" + path + "': " + node_last_error())
  }
  if code == 1 {
    PathDir
  } else if code == 0 {
    PathFile
  } else {
    PathOther
  }
}

///|
async fn list_dir(path : String) -> Array[String] raise CliError {
  @async.pause()
  let names = node_readdir_sync(path)
  let err = node_last_error()
  if !err.is_empty() {
    raise Io("failed to list directory '" + path + "': " + err)
  }
  Array::from_iter(names.iter())
}

///|
extern "js" fn cli_exit(code : Int32) -> Unit =
  #| (code) => {
  #|   if (typeof process !== "undefined") {
  #|     process.exitCode = code;
  #|   }
  #| }
