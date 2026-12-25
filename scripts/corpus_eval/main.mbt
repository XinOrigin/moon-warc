///|
async fn main {
  let args = @env.args()
  if args.length() < 3 {
    eprintln(
      "usage: corpus_eval <manifest.tsv> <output.jsonl> [basic|structural|link_density]",
    )
    return
  }
  let profile = if args.length() >= 4 {
    args[3]
  } else {
    @env.get_env_var("CORPUS_EVAL_PROFILE").unwrap_or("link_density")
  }
  let cleaning = match profile {
    "basic" | "off" => @corpus.Off
    "structural" => @corpus.Structural
    _ => @corpus.StructuralLinkDensity
  }
  let sb = StringBuilder()
  let mut total_ms = 0UL
  let mut count = 0
  let wall_start = @env.now()
  for raw in read_manifest_text(args[1]).split("\n") {
    let line = raw.trim().to_owned()
    if line.is_empty() {
      continue
    }
    let fields : Array[String] = []
    for part in line.split("\t") {
      fields.push(part.to_owned())
    }
    if fields.length() < 2 {
      continue
    }
    let html = read_html_bytes(fields[1])
    let t0 = @env.now()
    let extracted = @corpus.extract_html_text(
      html,
      max_scan_bytes=8388608,
      cleaning~,
    )
    let elapsed = @env.now() - t0
    total_ms = total_ms + elapsed
    count = count + 1
    let obj : Map[String, Json] = Map([])
    obj["id"] = Json::string(fields[0])
    obj["title"] = match extracted.title {
      Some(t) => Json::string(t)
      None => @json.null
    }
    obj["text"] = Json::string(extracted.text)
    obj["text_length"] = Json::number(extracted.text_length.to_double())
    obj["link_count"] = Json::number(extracted.link_count.to_double())
    obj["paragraph_count"] = Json::number(extracted.paragraph_count.to_double())
    obj["cleaning"] = Json::string(profile)
    obj["ms"] = Json::number(elapsed.to_double())
    sb.write_string(Json::object(obj).stringify(escape_slash=false))
    sb.write_char('\n')
  }
  write_output_text(args[2], sb.to_string())
  let wall_ms = @env.now() - wall_start
  eprintln(
    "pages=\{count} profile=\{profile} extraction_ms=\{total_ms} wall_ms=\{wall_ms}",
  )
}
