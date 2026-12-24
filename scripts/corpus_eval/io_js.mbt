///|
extern "js" fn node_read_file_sync(path : String) -> Bytes =
  #| (path) => {
  #|   try { return new Uint8Array(require("node:fs").readFileSync(path)); }
  #|   catch (e) { return new Uint8Array(0); }
  #| }

///|
extern "js" fn node_read_text_sync(path : String) -> String =
  #| (path) => {
  #|   try { return require("node:fs").readFileSync(path, "utf8"); }
  #|   catch (e) { return ""; }
  #| }

///|
extern "js" fn node_write_file_sync(path : String, data : String) -> Unit =
  #| (path, data) => {
  #|   try { require("node:fs").writeFileSync(path, data, "utf8"); } catch (e) {}
  #| }

///|
async fn read_manifest_text(path : String) -> String {
  @async.pause()
  node_read_text_sync(path)
}

///|
async fn read_html_bytes(path : String) -> Bytes {
  @async.pause()
  node_read_file_sync(path)
}

///|
async fn write_output_text(path : String, text : String) -> Unit {
  @async.pause()
  node_write_file_sync(path, text)
}
