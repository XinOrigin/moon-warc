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
