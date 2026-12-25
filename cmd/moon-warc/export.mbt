///|
let export_fields : Array[String] = [
  "record_id", "url", "surt", "date", "title", "language", "text", "char_count",
  "word_count", "alpha_ratio", "duplicate_line_ratio", "unique_token_ratio", "quality_score",
  "content_sha256", "simhash", "warc_offset", "warc_length",
]

///|
struct ExportParams {
  format : String
  fields : Array[String]
  include_provenance : Bool
  split_bytes : Int64?
  name : String
  max_documents : Int32
  max_bytes : Int64
  archive_id : String?
  archive_sha256 : String?
  corpus_artifact_id : String
}

///|
struct ExportPart {
  part : Int32
  filename : String
  path : String
  documents : Int32
  size_bytes : Int32
  sha256 : String
  bytes : Bytes
}

///|
struct ExportOutcome {
  params : ExportParams
  parts : Array[ExportPart]
  documents : Int32
  total_bytes : Int64
  manifest_json : String
  summary_json : String
}

///|
fn valid_dataset_name(name : String) -> Bool {
  if name.is_empty() || name.length() > 64 {
    return false
  }
  for ch in name {
    let c = ch.to_int()
    let ok = (c >= 65 && c <= 90) ||
      (c >= 97 && c <= 122) ||
      (c >= 48 && c <= 57) ||
      c == 46 ||
      c == 95 ||
      c == 45
    if !ok {
      return false
    }
  }
  true
}

///|
fn export_params_from_options(opts : Options) -> ExportParams raise CliError {
  let format = opts.format.unwrap_or("jsonl.gz")
  if format != "jsonl" && format != "jsonl.gz" {
    raise Usage("--format must be jsonl or jsonl.gz, got '\{format}'")
  }
  let fields : Array[String] = []
  match opts.fields {
    Some(csv) => {
      let seen : Map[String, Bool] = Map([])
      for part in csv.split(",") {
        let f = part.trim().to_owned()
        if f.is_empty() {
          raise Usage("--fields requires a comma-separated list of field names")
        }
        if !export_fields.contains(f) {
          raise Usage(
            "unknown export field '\{f}' (expected one of: \{export_fields.join(", ")})",
          )
        }
        if seen.contains(f) {
          raise Usage("duplicate export field '\{f}'")
        }
        seen[f] = true
        fields.push(f)
      }
      if fields.is_empty() {
        raise Usage("--fields requires at least one field")
      }
    }
    None => fields.append(export_fields)
  }
  let name = opts.name.unwrap_or("dataset")
  if !valid_dataset_name(name) {
    raise Usage(
      "--name must be 1-64 characters of [A-Za-z0-9._-], got '\{name}'",
    )
  }
  let max_documents = opts.max_documents.unwrap_or(100000)
  if max_documents < 1 || max_documents > 1000000 {
    raise Usage(
      "--max-documents requires an integer in [1, 1000000], got '\{max_documents}'",
    )
  }
  let max_bytes = opts.max_bytes.unwrap_or(536870912L)
  if max_bytes < 1L || max_bytes > 1073741824L {
    raise Usage(
      "--max-bytes requires an integer in [1, 1073741824], got '\{max_bytes}'",
    )
  }
  let split_bytes = opts.split_bytes
  match split_bytes {
    Some(v) => {
      if v < 1048576L || v > 1073741824L {
        raise Usage(
          "--split-bytes requires an integer in [1048576, 1073741824], got '\{v}'",
        )
      }
      if v > max_bytes {
        raise Usage("--split-bytes must be <= --max-bytes")
      }
    }
    None => ()
  }
  match opts.archive_id {
    Some(v) =>
      if v.trim().is_empty() {
        raise Usage("--archive-id requires a non-empty value")
      }
    None => ()
  }
  match opts.archive_sha256 {
    Some(v) =>
      if v.trim().is_empty() {
        raise Usage("--archive-sha256 requires a non-empty value")
      }
    None => ()
  }
  let corpus_artifact_id = match opts.corpus_artifact_id {
    Some(v) =>
      if v.trim().is_empty() {
        raise Usage("--corpus-artifact-id requires a non-empty value")
      } else {
        v
      }
    None => raise Usage("export requires --corpus-artifact-id <id>")
  }
  {
    format,
    fields,
    include_provenance: opts.include_provenance,
    split_bytes,
    name,
    max_documents,
    max_bytes,
    archive_id: opts.archive_id,
    archive_sha256: opts.archive_sha256,
    corpus_artifact_id,
  }
}

///|
fn export_record_line(
  rec : CorpusRecord,
  params : ExportParams,
  exported_at : String,
  tool_version : String,
) -> String {
  let out : Map[String, Json] = Map([])
  for field in params.fields {
    out[field] = match rec.fields.get(field) {
      Some(v) => v
      None => Json::null()
    }
  }
  if params.include_provenance {
    let prov : Map[String, Json] = Map([])
    prov["archive_id"] = params.archive_id
      .map(Json::string)
      .unwrap_or(Json::null())
    prov["archive_sha256"] = params.archive_sha256
      .map(Json::string)
      .unwrap_or(Json::null())
    prov["corpus_artifact_id"] = Json::string(params.corpus_artifact_id)
    prov["record_id"] = rec.fields.get("record_id").unwrap_or(Json::null())
    prov["url"] = rec.fields.get("url").unwrap_or(Json::null())
    prov["date"] = rec.fields.get("date").unwrap_or(Json::null())
    prov["warc_offset"] = rec.fields.get("warc_offset").unwrap_or(Json::null())
    prov["warc_length"] = rec.fields.get("warc_length").unwrap_or(Json::null())
    prov["exported_at"] = Json::string(exported_at)
    prov["tool_version"] = Json::string(tool_version)
    out["_provenance"] = Json::object(prov)
  }
  Json::object(out).stringify(escape_slash=false) + "\n"
}

///|
fn export_part_json(p : ExportPart, include_path : Bool) -> String {
  let mut s = "{\"part\":" +
    p.part.to_string() +
    ",\"artifact_id\":null,\"filename\":" +
    q(p.filename)
  if include_path {
    s += ",\"path\":" + q(p.path)
  }
  s +
  ",\"documents\":" +
  p.documents.to_string() +
  ",\"size_bytes\":" +
  p.size_bytes.to_string() +
  ",\"sha256\":" +
  q(p.sha256) +
  "}"
}

///|
fn export_manifest_part_json(p : ExportPart) -> String {
  "{\"part\":" +
  p.part.to_string() +
  ",\"filename\":" +
  q(p.filename) +
  ",\"documents\":" +
  p.documents.to_string() +
  ",\"size_bytes\":" +
  p.size_bytes.to_string() +
  ",\"sha256\":" +
  q(p.sha256) +
  "}"
}

///|
fn build_export_dataset(
  records : Array[CorpusRecord],
  params : ExportParams,
  input_path : String,
  out_path : String,
  manifest_path : String,
  input_hash : String,
  now_ms : UInt64,
) -> ExportOutcome raise CliError {
  if records.length() > params.max_documents {
    raise Data(
      "corpus has \{records.length()} documents, exceeding --max-documents \{params.max_documents}",
    )
  }
  let created_at = iso8601_utc(now_ms)
  let tool_version = @warc.library_version()
  let lines = records.map(r => {
    export_record_line(r, params, created_at, tool_version)
  })
  let ext = if params.format == "jsonl.gz" { "jsonl.gz" } else { "jsonl" }
  let encode_part = fn(text : String) -> Bytes {
    let raw = @utf8.encode(text)
    if params.format == "jsonl.gz" {
      @gzip.compress(raw[:])
    } else {
      raw
    }
  }
  let parts : Array[ExportPart] = []
  match params.split_bytes {
    None => {
      let text = lines.join("")
      let bytes = encode_part(text)
      parts.push({
        part: 1,
        filename: basename(out_path),
        path: out_path,
        documents: records.length(),
        size_bytes: bytes.length(),
        sha256: sha256_prefixed(bytes[:]),
        bytes,
      })
    }
    Some(limit) => {
      let budget = if params.format == "jsonl.gz" {
        limit - 1024L
      } else {
        limit
      }
      if budget <= 0L {
        raise Usage("--split-bytes is too small for the selected format")
      }
      let flush = fn(
        cur_lines : Array[String],
        cur_docs : Int32,
        part_no : Int32,
      ) -> ExportPart raise CliError {
        let text = cur_lines.join("")
        let bytes = encode_part(text)
        if bytes.length().to_int64() > limit {
          raise Data("export part \{part_no} exceeds --split-bytes \{limit}")
        }
        let filename = "part-" + pad_int(part_no.to_int64(), 5) + "." + ext
        {
          part: part_no,
          filename,
          path: join_path(out_path, filename),
          documents: cur_docs,
          size_bytes: bytes.length(),
          sha256: sha256_prefixed(bytes[:]),
          bytes,
        }
      }
      let cur_lines : Array[String] = []
      let mut cur_bytes = 0L
      let mut cur_docs = 0
      let mut part_no = 1
      for line in lines {
        let lb = @utf8.encode(line).length().to_int64()
        if lb > budget {
          raise Data(
            "record exceeds --split-bytes \{limit} (record is \{lb} bytes)",
          )
        }
        if !cur_lines.is_empty() && cur_bytes + lb > budget {
          if part_no > 64 {
            raise Data("dataset exceeds 64 parts (actual \{part_no})")
          }
          parts.push(flush(cur_lines, cur_docs, part_no))
          cur_lines.clear()
          cur_bytes = 0L
          cur_docs = 0
          part_no += 1
        }
        cur_lines.push(line)
        cur_bytes += lb
        cur_docs += 1
      }
      if !cur_lines.is_empty() || parts.is_empty() {
        if part_no > 64 {
          raise Data("dataset exceeds 64 parts (actual \{part_no})")
        }
        parts.push(flush(cur_lines, cur_docs, part_no))
      }
    }
  }
  let mut total_bytes = 0L
  for p in parts {
    total_bytes += p.size_bytes.to_int64()
  }
  if total_bytes > params.max_bytes {
    raise Data(
      "dataset is \{total_bytes} bytes, exceeding --max-bytes \{params.max_bytes}",
    )
  }
  let split_json = match params.split_bytes {
    Some(v) => v.to_string()
    None => "null"
  }
  let canonical = "{\"archive_id\":" +
    oq(params.archive_id) +
    ",\"archive_sha256\":" +
    oq(params.archive_sha256) +
    ",\"corpus_artifact_id\":" +
    q(params.corpus_artifact_id) +
    ",\"fields\":[" +
    params.fields.map(q).join(",") +
    "],\"format\":" +
    q(params.format) +
    ",\"include_provenance\":" +
    jbool(params.include_provenance) +
    ",\"input_sha256\":" +
    q(input_hash) +
    ",\"max_bytes\":" +
    params.max_bytes.to_string() +
    ",\"max_documents\":" +
    params.max_documents.to_string() +
    ",\"name\":" +
    q(params.name) +
    ",\"split_bytes\":" +
    split_json +
    "}"
  let inputs_hash = "sha256:" + sha256_hex(@utf8.encode(canonical))
  let request_id = request_id_for(inputs_hash, created_at)
  let mut prov = "{\"schema\":\"moon-warc.provenance/1\",\"tool\":\"export_dataset\",\"tool_version\":" +
    q(tool_version) +
    ",\"contract_version\":\"moon-warc.mcp/1\",\"engine_version\":\"cli\",\"moon_warc_version\":" +
    q(tool_version) +
    ",\"adapter\":\"cli\",\"request_id\":" +
    q(request_id) +
    ",\"tenant_id\":\"local\",\"agent_id\":\"local\""
  match params.archive_id {
    Some(v) => prov += ",\"archive_id\":" + q(v)
    None => ()
  }
  match params.archive_sha256 {
    Some(v) => prov += ",\"archive_sha256\":" + q(v)
    None => ()
  }
  prov += ",\"inputs_hash\":" +
    q(inputs_hash) +
    ",\"generated_at\":" +
    q(created_at) +
    ",\"content_trust\":\"untrusted\"}"
  let manifest_parts = parts.map(export_manifest_part_json).join(",")
  let fields_json = params.fields.map(q).join(",")
  let manifest = "{\"schema\":\"moon-warc.dataset/1\",\"created_at\":" +
    q(created_at) +
    ",\"name\":" +
    q(params.name) +
    ",\"format\":" +
    q(params.format) +
    ",\"documents\":" +
    records.length().to_string() +
    ",\"bytes\":" +
    total_bytes.to_string() +
    ",\"parts\":[" +
    manifest_parts +
    "],\"source\":{\"corpus_artifact_id\":" +
    q(params.corpus_artifact_id) +
    ",\"archive_id\":" +
    oq(params.archive_id) +
    ",\"archive_sha256\":" +
    oq(params.archive_sha256) +
    "},\"fields\":[" +
    fields_json +
    "],\"include_provenance\":" +
    jbool(params.include_provenance) +
    ",\"provenance\":" +
    prov +
    ",\"license_note\":\"Dataset provenance is recorded; verify the source archive's license before redistribution.\"}"
  let summary_parts = parts.map(p => export_part_json(p, true)).join(",")
  let summary = "{\"ok\":true,\"file\":" +
    q(input_path) +
    ",\"output\":" +
    q(out_path) +
    ",\"manifest_path\":" +
    q(manifest_path) +
    ",\"dataset\":{\"name\":" +
    q(params.name) +
    ",\"format\":" +
    q(params.format) +
    ",\"documents\":" +
    records.length().to_string() +
    ",\"bytes\":" +
    total_bytes.to_string() +
    ",\"parts\":[" +
    summary_parts +
    "],\"manifest_artifact_id\":null,\"manifest\":" +
    manifest +
    "}}"
  {
    params,
    parts,
    documents: records.length(),
    total_bytes,
    manifest_json: manifest,
    summary_json: summary,
  }
}

///|
fn export_text(outcome : ExportOutcome) -> String {
  "Exported: \{outcome.documents} document(s), \{outcome.total_bytes} byte(s), \{outcome.parts.length()} part(s)\nFormat: \{outcome.params.format}\nName: \{outcome.params.name}"
}

///|
async fn cmd_export(path : String, opts : Options) -> Int32 raise CliError {
  let params = export_params_from_options(opts)
  let out_path = require_output(opts, "export requires -o <out>")
  let manifest_path = match opts.manifest {
    Some(p) => p
    None => raise Usage("export requires --manifest <manifest.json>")
  }
  let input_bytes = read_file_bytes(path)
  let input_hash = sha256_hex(input_bytes[:])
  let text = @utf8.decode(input_bytes) catch {
    _ =>
      return report_data_error(
        opts.json,
        "invalid UTF-8 in corpus file '\{path}'",
      )
  }
  let records = parse_corpus_records_from_text(text, path) catch {
    Data(msg) => return report_data_error(opts.json, msg)
    e => raise e
  }
  let mtime = file_mtime_ms(path)
  let outcome = build_export_dataset(
    records, params, path, out_path, manifest_path, input_hash, mtime,
  ) catch {
    Data(msg) => return report_data_error(opts.json, msg)
    e => raise e
  }
  match params.split_bytes {
    Some(_) => {
      ensure_dir(out_path)
      for p in outcome.parts {
        write_file_bytes(p.path, p.bytes)
      }
    }
    None => write_file_bytes(out_path, outcome.parts[0].bytes)
  }
  write_file_bytes(manifest_path, @utf8.encode(outcome.manifest_json + "\n"))
  if opts.json {
    println(outcome.summary_json)
  } else {
    println(export_text(outcome))
  }
  0
}
