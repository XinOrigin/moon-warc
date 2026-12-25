///|
extern "js" fn nopen(path : String) -> Int32 =
  #| (path) => { try { return require("node:fs").openSync(path, "r"); } catch (e) { globalThis.__moon_warc_cli_err = String((e && e.message) || e); return -1; } }

///|
extern "js" fn nread(f : Int32, b : Bytes, o : Int32, n : Int32) -> Int32 =
  #| (fd, buf, offset, len) => { try { return require("node:fs").readSync(fd, buf, offset, len, null); } catch (e) { globalThis.__moon_warc_cli_err = String((e && e.message) || e); return -1; } }

///|
extern "js" fn nclose(fd : Int32) -> Unit =
  #| (fd) => { try { require("node:fs").closeSync(fd); } catch (e) {} }

///|
extern "js" fn nreadfile(path : String) -> Bytes =
  #| (path) => { try { return new Uint8Array(require("node:fs").readFileSync(path)); } catch (e) { globalThis.__moon_warc_cli_err = String((e && e.message) || e); return new Uint8Array(0); } }

///|
extern "js" fn nwritefile(path : String, data : Bytes) -> Unit =
  #| (path, data) => { try { require("node:fs").writeFileSync(path, data); } catch (e) { globalThis.__moon_warc_cli_err = String((e && e.message) || e); } }

///|
extern "js" fn nlast() -> String =
  #| () => { const e = globalThis.__moon_warc_cli_err || ""; globalThis.__moon_warc_cli_err = ""; return e; }

///|
extern "js" fn nmkdir(path : String) -> Unit =
  #| (path) => { try { require("node:fs").mkdirSync(path, { recursive: true }); } catch (e) { globalThis.__moon_warc_cli_err = String((e && e.message) || e); } }

///|
fn cli_args() -> Array[String] {
  @env.args()[2:].to_owned()
}

///|
async fn stream_file(
  path : String,
  chunk_size : Int32,
  on_chunk : (BytesView) -> Bool,
) -> Unit raise CliError {
  @async.pause()
  let fd = nopen(path)
  if fd < 0 {
    raise Io("failed to open '\{path}': \{nlast()}")
  }
  defer nclose(fd)
  let buf = Bytes::make(chunk_size, b'\x00')
  while true {
    let n = nread(fd, buf, 0, chunk_size)
    if n < 0 {
      raise Io("failed to read '\{path}': \{nlast()}")
    }
    if n == 0 || !on_chunk(buf[:n]) {
      break
    }
  }
}

///|
async fn read_file_bytes(path : String) -> Bytes raise CliError {
  @async.pause()
  let data = nreadfile(path)
  let err = nlast()
  if !err.is_empty() {
    raise Io("failed to read '\{path}': \{err}")
  }
  data
}

///|
async fn write_file_bytes(path : String, data : Bytes) -> Unit raise CliError {
  @async.pause()
  nwritefile(path, data)
  let err = nlast()
  if !err.is_empty() {
    raise Io("failed to write '\{path}': \{err}")
  }
}

///|
extern "js" fn nmtime(path : String) -> Double =
  #| (path) => { try { return require("node:fs").statSync(path).mtimeMs; } catch (e) { return -1; } }

///|
async fn file_mtime_ms(path : String) -> UInt64 raise CliError {
  @async.pause()
  let ms = nmtime(path)
  if ms < 0.0 {
    raise Io("failed to stat '\{path}'")
  }
  if ms == 0.0 {
    0UL
  } else {
    ms.to_uint64()
  }
}

///|
async fn ensure_dir(path : String) -> Unit raise CliError {
  @async.pause()
  nmkdir(path)
  let err = nlast()
  if !err.is_empty() {
    raise Io("failed to create directory '\{path}': \{err}")
  }
}

///|
async fn read_prefix(path : String, max_len : Int32) -> Bytes raise CliError {
  @async.pause()
  let fd = nopen(path)
  if fd < 0 {
    raise Io("failed to open '\{path}': \{nlast()}")
  }
  defer nclose(fd)
  let buf = Bytes::make(max_len, b'\x00')
  let n = nread(fd, buf, 0, max_len)
  if n < 0 {
    raise Io("failed to read '\{path}': \{nlast()}")
  }
  buf[:n].to_owned()
}

///|
extern "js" fn nstat(p : String, f : Bool) -> Int32 =
  #| (path, follow) => { try { const fs = require("node:fs"); const st = follow ? fs.statSync(path) : fs.lstatSync(path); if (st.isDirectory()) return 1; if (st.isFile()) return 0; return 2; } catch (e) { globalThis.__moon_warc_cli_err = String((e && e.message) || e); return -1; } }

///|
extern "js" fn nreaddir(path : String) -> FixedArray[String] =
  #| (path) => { try { return require("node:fs").readdirSync(path).sort(); } catch (e) { globalThis.__moon_warc_cli_err = String((e && e.message) || e); return []; } }

///|
async fn pkind(p : String, follow~ : Bool = true) -> PathKind raise CliError {
  @async.pause()
  let code = nstat(p, follow)
  if code < 0 {
    raise Io("failed to stat '\{p}': \{nlast()}")
  }
  match code {
    1 => PathDir
    0 => PathFile
    _ => PathOther
  }
}

///|
async fn list_dir(path : String) -> Array[String] raise CliError {
  @async.pause()
  let names = nreaddir(path)
  let err = nlast()
  if !err.is_empty() {
    raise Io("failed to list directory '\{path}': \{err}")
  }
  Array::from_iter(names.iter())
}

///|
extern "js" fn cli_exit(code : Int32) -> Unit =
  #| (code) => { if (typeof process !== "undefined") { process.exitCode = code; } }
