///|
/// Corpus extraction evaluation harness: reads a TSV manifest of
/// `<id>\t<html_path>` rows and writes one JSON object per page with the
/// `moon-warc` extracted title/text and extraction time in milliseconds.
async fn main {
  let args = @env.args()
  if args.length() < 3 {
    eprintln("usage: corpus_eval <manifest.tsv> <output.jsonl>")
    return
  }
  let manifest_path = args[1]
  let output_path = args[2]
  let manifest = read_manifest_text(manifest_path)
  let sb = StringBuilder()
  let mut total_ms = 0UL
  let mut count = 0
  let wall_start = @env.now()
  for raw in manifest.split("\n") {
    let line = raw.trim().to_owned()
    if line.is_empty() {
      continue
    }
    let parts = line.split("\t")
    let fields : Array[String] = []
    for part in parts {
      fields.push(part.to_owned())
    }
    if fields.length() < 2 {
      continue
    }
    let id = fields[0]
    let html_path = fields[1]
    let html = read_html_bytes(html_path)
    let t0 = @env.now()
    let extracted = @corpus.extract_html_text(html, max_scan_bytes=8388608)
    let t1 = @env.now()
    let elapsed = t1 - t0
    total_ms = total_ms + elapsed
    count = count + 1
    let obj : Map[String, Json] = Map([])
    obj["id"] = Json::string(id)
    obj["title"] = match extracted.title {
      Some(t) => Json::string(t)
      None => @json.null
    }
    obj["text"] = Json::string(extracted.text)
    obj["text_length"] = Json::number(extracted.text_length.to_double())
    obj["link_count"] = Json::number(extracted.link_count.to_double())
    obj["paragraph_count"] = Json::number(extracted.paragraph_count.to_double())
    obj["ms"] = Json::number(elapsed.to_double())
    sb.write_string(Json::object(obj).stringify(escape_slash=false))
    sb.write_char('\n')
  }
  write_output_text(output_path, sb.to_string())
  let wall_ms = @env.now() - wall_start
  eprintln(
    "pages=" +
    count.to_string() +
    " extraction_ms=" +
    total_ms.to_string() +
    " wall_ms=" +
    wall_ms.to_string(),
  )
}
