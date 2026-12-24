///|
async fn read_manifest_text(path : String) -> String {
  @fs.read_text(path)
}

///|
async fn read_html_bytes(path : String) -> Bytes {
  @fs.read_binary(path)
}

///|
async fn write_output_text(path : String, text : String) -> Unit {
  @fs.write_text(path, text)
}
