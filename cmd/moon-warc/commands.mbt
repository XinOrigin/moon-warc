///|
fn json_int64(v : Int64) -> Json {
  Json::number(v.to_double(), repr=v.to_string())
}

///|
fn json_opt_string(v : String?) -> Json {
  match v {
    Some(s) => Json::string(s)
    None => Json::null()
  }
}

///|
fn json_opt_int64(v : Int64?) -> Json {
  match v {
    Some(n) => json_int64(n)
    None => Json::null()
  }
}

///|
fn opt_int64_string(v : Int64?) -> String {
  match v {
    Some(n) => n.to_string()
    None => "-"
  }
}

///|
fn severity_name(s : @validate.Severity) -> String {
  match s {
    @validate.Error => "error"
    @validate.Warning => "warning"
  }
}

///|
fn inspect_json_value(
  path : String,
  format : ArchiveFormat,
  size_bytes : Int64,
  stats : RecordStats,
  wacz : @pipeline.WaczInspection?,
) -> Json {
  let obj : Map[String, Json] = Map([])
  obj["file"] = Json::string(path)
  obj["format"] = Json::string(format.name())
  obj["size_bytes"] = json_int64(size_bytes)
  obj["records"] = Json::number(stats.count.to_double())
  let types : Map[String, Json] = Map([])
  for k, v in stats.type_counts {
    types[k] = Json::number(v.to_double())
  }
  obj["types"] = Json::object(types)
  let offsets : Map[String, Json] = Map([])
  offsets["first"] = json_opt_int64(stats.first_offset)
  offsets["last"] = json_opt_int64(stats.last_offset)
  offsets["total_record_bytes"] = json_int64(stats.total_record_bytes)
  offsets["total_payload_bytes"] = json_int64(stats.total_payload_bytes)
  offsets["min_record_length"] = json_opt_int64(stats.min_record_length)
  offsets["max_record_length"] = json_opt_int64(stats.max_record_length)
  obj["offsets"] = Json::object(offsets)
  match wacz {
    Some(info) => {
      let w : Map[String, Json] = Map([])
      w["wacz_version"] = Json::string(info.wacz_version)
      w["title"] = json_opt_string(info.title)
      w["entry_count"] = Json::number(info.entry_count.to_double())
      w["resource_count"] = Json::number(info.resource_count.to_double())
      w["page_count"] = Json::number(info.page_count.to_double())
      w["cdxj_entry_count"] = Json::number(info.cdxj_entry_count.to_double())
      w["range_verified_records"] = Json::number(
        info.range_verified_records.to_double(),
      )
      w["archive_paths"] = Json::array(
        info.archive_paths.map(p => Json::string(p)),
      )
      w["index_paths"] = Json::array(info.index_paths.map(p => Json::string(p)))
      w["datapackage_digest"] = Json::string(info.datapackage_digest_json)
      obj["wacz"] = Json::object(w)
    }
    None => ()
  }
  Json::object(obj)
}

///|
fn inspect_json(
  path : String,
  format : ArchiveFormat,
  size_bytes : Int64,
  stats : RecordStats,
  wacz : @pipeline.WaczInspection?,
) -> String {
  inspect_json_value(path, format, size_bytes, stats, wacz).stringify(
    escape_slash=false,
  )
}

///|
fn print_inspect_text(
  path : String,
  format : ArchiveFormat,
  size_bytes : Int64,
  stats : RecordStats,
  wacz : @pipeline.WaczInspection?,
) -> Unit {
  println("File: " + path)
  println("Format: " + format.name())
  println("Size: " + size_bytes.to_string() + " bytes")
  println("Records: " + stats.count.to_string())
  println("Types:")
  for k, v in stats.type_counts {
    println("  " + k + ": " + v.to_string())
  }
  println("Offsets:")
  println("  first: " + opt_int64_string(stats.first_offset))
  println("  last: " + opt_int64_string(stats.last_offset))
  println("  total_record_bytes: " + stats.total_record_bytes.to_string())
  println("  total_payload_bytes: " + stats.total_payload_bytes.to_string())
  println("  min_record_length: " + opt_int64_string(stats.min_record_length))
  println("  max_record_length: " + opt_int64_string(stats.max_record_length))
  match wacz {
    Some(info) => {
      println("WACZ version: " + info.wacz_version)
      println("WACZ title: " + info.title.unwrap_or("-"))
      println("WACZ entries: " + info.entry_count.to_string())
      println("WACZ resources: " + info.resource_count.to_string())
      println("WACZ pages: " + info.page_count.to_string())
      println("WACZ CDXJ entries: " + info.cdxj_entry_count.to_string())
      println(
        "WACZ range-verified records: " +
        info.range_verified_records.to_string(),
      )
      println("WACZ archive paths: " + info.archive_paths.join(", "))
      println("WACZ index paths: " + info.index_paths.join(", "))
      println("WACZ datapackage digest: " + info.datapackage_digest_json)
    }
    None => ()
  }
}

///|
fn validate_json_value(
  path : String,
  format : ArchiveFormat,
  mode : ValidateMode,
  report : @validate.ValidationReport,
  wacz : @pipeline.WaczInspection?,
) -> Json {
  let obj : Map[String, Json] = Map([])
  obj["file"] = Json::string(path)
  obj["format"] = Json::string(format.name())
  obj["mode"] = Json::string(mode.name())
  obj["valid"] = Json::boolean(report.is_valid())
  obj["record_count"] = Json::number(report.record_count.to_double())
  obj["error_count"] = Json::number(report.error_count.to_double())
  obj["warning_count"] = Json::number(report.warning_count.to_double())
  let diags = report.diagnostics.map(d => {
    let dobj : Map[String, Json] = Map([])
    dobj["severity"] = Json::string(severity_name(d.severity))
    dobj["code"] = Json::string(d.code)
    dobj["record_index"] = Json::number(d.record_index.to_double())
    dobj["offset"] = json_int64(d.offset)
    dobj["message"] = Json::string(d.message)
    Json::object(dobj)
  })
  obj["diagnostics"] = Json::array(diags)
  match wacz {
    Some(info) => {
      obj["wacz_verified"] = Json::boolean(true)
      obj["wacz_version"] = Json::string(info.wacz_version)
    }
    None => ()
  }
  Json::object(obj)
}

///|
fn validate_json(
  path : String,
  format : ArchiveFormat,
  mode : ValidateMode,
  report : @validate.ValidationReport,
  wacz : @pipeline.WaczInspection?,
) -> String {
  validate_json_value(path, format, mode, report, wacz).stringify(
    escape_slash=false,
  )
}

///|
fn validate_error_json_value(
  path : String,
  format : ArchiveFormat,
  mode : ValidateMode,
  msg : String,
) -> Json {
  let obj : Map[String, Json] = Map([])
  obj["file"] = Json::string(path)
  obj["format"] = Json::string(format.name())
  obj["mode"] = Json::string(mode.name())
  obj["valid"] = Json::boolean(false)
  obj["error"] = Json::string(msg)
  Json::object(obj)
}

///|
fn validate_error_json(
  path : String,
  format : ArchiveFormat,
  mode : ValidateMode,
  msg : String,
) -> String {
  validate_error_json_value(path, format, mode, msg).stringify(
    escape_slash=false,
  )
}

///|
fn print_validate_text(
  path : String,
  format : ArchiveFormat,
  mode : ValidateMode,
  report : @validate.ValidationReport,
  wacz : @pipeline.WaczInspection?,
) -> Unit {
  println("File: " + path)
  println("Format: " + format.name())
  println("Mode: " + mode.name())
  println("Valid: " + report.is_valid().to_string())
  println("Records: " + report.record_count.to_string())
  println("Errors: " + report.error_count.to_string())
  println("Warnings: " + report.warning_count.to_string())
  match wacz {
    Some(info) => {
      println("WACZ verified: true")
      println("WACZ version: " + info.wacz_version)
    }
    None => ()
  }
  for d in report.diagnostics {
    println(
      "  [" +
      severity_name(d.severity) +
      "] #" +
      d.record_index.to_string() +
      " @" +
      d.offset.to_string() +
      " " +
      d.code +
      ": " +
      d.message,
    )
  }
}

///|
fn verify_json(path : String, info : @pipeline.WaczInspection) -> String {
  let obj : Map[String, Json] = Map([])
  obj["file"] = Json::string(path)
  obj["valid"] = Json::boolean(true)
  obj["wacz_version"] = Json::string(info.wacz_version)
  obj["title"] = json_opt_string(info.title)
  obj["entry_count"] = Json::number(info.entry_count.to_double())
  obj["resource_count"] = Json::number(info.resource_count.to_double())
  obj["page_count"] = Json::number(info.page_count.to_double())
  obj["cdxj_entry_count"] = Json::number(info.cdxj_entry_count.to_double())
  obj["range_verified_records"] = Json::number(
    info.range_verified_records.to_double(),
  )
  obj["archive_paths"] = Json::array(
    info.archive_paths.map(p => Json::string(p)),
  )
  obj["index_paths"] = Json::array(info.index_paths.map(p => Json::string(p)))
  obj["datapackage_digest"] = Json::string(info.datapackage_digest_json)
  Json::object(obj).stringify(escape_slash=false)
}

///|
fn print_verify_text(path : String, info : @pipeline.WaczInspection) -> Unit {
  println("File: " + path)
  println("Valid: true")
  println("WACZ version: " + info.wacz_version)
  println("Title: " + info.title.unwrap_or("-"))
  println("Entries: " + info.entry_count.to_string())
  println("Resources: " + info.resource_count.to_string())
  println("Pages: " + info.page_count.to_string())
  println("CDXJ entries: " + info.cdxj_entry_count.to_string())
  println("Range-verified records: " + info.range_verified_records.to_string())
  println("Archive paths: " + info.archive_paths.join(", "))
  println("Index paths: " + info.index_paths.join(", "))
  println("Datapackage digest: " + info.datapackage_digest_json)
}

///|
fn pack_json(
  path : String,
  output : String,
  format : ArchiveFormat,
  records_count : Int32,
  warc_bytes_len : Int32,
  pkg : @pipeline.WaczPackage,
  main_url : String?,
  main_date : String?,
) -> String {
  let obj : Map[String, Json] = Map([])
  obj["file"] = Json::string(path)
  obj["output"] = Json::string(output)
  obj["format"] = Json::string(format.name())
  obj["records"] = Json::number(records_count.to_double())
  obj["warc_bytes"] = Json::number(warc_bytes_len.to_double())
  obj["wacz_bytes"] = Json::number(pkg.bytes.length().to_double())
  obj["warc_entry"] = Json::string(pkg.warc_entry_path)
  obj["index_entry"] = Json::string(pkg.index_entry_path)
  obj["pages_entry"] = Json::string(pkg.pages_entry_path)
  obj["datapackage_digest"] = Json::string(pkg.datapackage_digest_json)
  obj["main_page_url"] = json_opt_string(main_url)
  obj["main_page_date"] = json_opt_string(main_date)
  Json::object(obj).stringify(escape_slash=false)
}

///|
fn corpus_dropped_json(st : @corpus.CorpusStats) -> Json {
  let dropped : Map[String, Json] = Map([])
  dropped["non_html"] = Json::number(st.dropped_non_html.to_double())
  dropped["http_status"] = Json::number(st.dropped_http_status.to_double())
  dropped["too_short"] = Json::number(st.dropped_too_short.to_double())
  dropped["low_quality"] = Json::number(st.dropped_low_quality.to_double())
  dropped["language"] = Json::number(st.dropped_language.to_double())
  dropped["exact_dup"] = Json::number(st.dropped_exact_dup.to_double())
  dropped["near_dup"] = Json::number(st.dropped_near_dup.to_double())
  Json::object(dropped)
}

///|
fn clean_json(
  path : String,
  output : String,
  format : ArchiveFormat,
  st : @corpus.CorpusStats,
  jsonl_bytes : Int32,
) -> String {
  let obj : Map[String, Json] = Map([])
  obj["file"] = Json::string(path)
  obj["output"] = Json::string(output)
  obj["format"] = Json::string(format.name())
  obj["records"] = Json::number(st.total_records.to_double())
  obj["kept_documents"] = Json::number(st.kept_documents.to_double())
  obj["dropped"] = corpus_dropped_json(st)
  obj["jsonl_bytes"] = Json::number(jsonl_bytes.to_double())
  Json::object(obj).stringify(escape_slash=false)
}

///|
fn clean_batch_json(
  inputs : Array[String],
  output : String,
  st : @corpus.CorpusStats,
  jsonl_bytes : Int32,
) -> String {
  let obj : Map[String, Json] = Map([])
  obj["output"] = Json::string(output)
  obj["files"] = Json::array(inputs.map(p => Json::string(p)))
  obj["file_count"] = Json::number(inputs.length().to_double())
  obj["records"] = Json::number(st.total_records.to_double())
  obj["kept_documents"] = Json::number(st.kept_documents.to_double())
  obj["dropped"] = corpus_dropped_json(st)
  obj["jsonl_bytes"] = Json::number(jsonl_bytes.to_double())
  Json::object(obj).stringify(escape_slash=false)
}

///|
struct InspectResult {
  format : ArchiveFormat
  size_bytes : Int64
  stats : RecordStats
  wacz : @pipeline.WaczInspection?
}

///|
struct InspectBatchEntry {
  path : String
  result : InspectResult?
  error : String?
}

///|
async fn inspect_one(path : String) -> InspectResult raise CliError {
  let prefix = read_prefix(path, 8)
  let format = detect_format(path, prefix)
  match format {
    Wacz => {
      let loaded = load_wacz(path)
      let stats = new_record_stats()
      for rec in loaded.records {
        record_stats_add(stats, rec)
      }
      {
        format,
        size_bytes: loaded.file_size,
        stats,
        wacz: Some(loaded.inspection),
      }
    }
    _ => {
      let stats = new_record_stats()
      let outcome = scan_warc_stream(path, format, fn(rec) {
        record_stats_add(stats, rec)
      })
      match outcome.parse_error {
        Some(msg) => raise Data(msg)
        None => ()
      }
      { format, size_bytes: outcome.bytes_read, stats, wacz: None, }
    }
  }
}

///|
fn inspect_batch_json(
  entries : Array[InspectBatchEntry],
  ok_count : Int32,
  failed_count : Int32,
  total_records : Int32,
  total_bytes : Int64,
) -> String {
  let files = entries.map(entry => {
    match entry.result {
      Some(res) =>
        inspect_json_value(
          entry.path,
          res.format,
          res.size_bytes,
          res.stats,
          res.wacz,
        )
      None => {
        let obj : Map[String, Json] = Map([])
        obj["file"] = Json::string(entry.path)
        obj["error"] = Json::string(entry.error.unwrap_or("unknown error"))
        Json::object(obj)
      }
    }
  })
  let obj : Map[String, Json] = Map([])
  obj["files"] = Json::array(files)
  let summary : Map[String, Json] = Map([])
  summary["files"] = Json::number(entries.length().to_double())
  summary["ok"] = Json::number(ok_count.to_double())
  summary["failed"] = Json::number(failed_count.to_double())
  summary["records"] = Json::number(total_records.to_double())
  summary["total_bytes"] = json_int64(total_bytes)
  obj["summary"] = Json::object(summary)
  Json::object(obj).stringify(escape_slash=false)
}

///|
async fn cmd_inspect(
  paths : Array[String],
  json : Bool,
) -> Int32 raise CliError {
  if !is_batch_inputs(paths) {
    let res = inspect_one(paths[0])
    if json {
      println(
        inspect_json(paths[0], res.format, res.size_bytes, res.stats, res.wacz),
      )
    } else {
      print_inspect_text(
        paths[0],
        res.format,
        res.size_bytes,
        res.stats,
        res.wacz,
      )
    }
    return 0
  }
  let files = expand_inputs(paths)
  let entries : Array[InspectBatchEntry] = []
  let mut ok_count = 0
  let mut failed_count = 0
  let mut total_records = 0
  let mut total_bytes = 0L
  let mut exit_code = 0
  for path in files {
    try {
      let res = inspect_one(path)
      entries.push({ path, result: Some(res), error: None, })
      ok_count = ok_count + 1
      total_records = total_records + res.stats.count
      total_bytes = total_bytes + res.size_bytes
    } catch {
      e => {
        let msg = error_message(e)
        entries.push({ path, result: None, error: Some(msg), })
        failed_count = failed_count + 1
        let code = error_exit_code(e)
        if code == 2 {
          exit_code = 2
        } else if exit_code == 0 {
          exit_code = 1
        }
      }
    }
  }
  if json {
    println(
      inspect_batch_json(
        entries, ok_count, failed_count, total_records, total_bytes,
      ),
    )
  } else {
    for i in 0..<entries.length() {
      if i > 0 {
        println("")
      }
      let entry = entries[i]
      match entry.result {
        Some(res) =>
          print_inspect_text(
            entry.path,
            res.format,
            res.size_bytes,
            res.stats,
            res.wacz,
          )
        None => {
          println("File: " + entry.path)
          println("Error: " + entry.error.unwrap_or("unknown error"))
        }
      }
    }
    println("")
    println(
      "Summary: " +
      entries.length().to_string() +
      " file(s), " +
      ok_count.to_string() +
      " ok, " +
      failed_count.to_string() +
      " failed, " +
      total_records.to_string() +
      " record(s), " +
      total_bytes.to_string() +
      " byte(s)",
    )
  }
  exit_code
}

///|
struct ValidateOutcome {
  format : ArchiveFormat
  report : @validate.ValidationReport
  wacz : @pipeline.WaczInspection?
  error : String?
}

///|
struct ValidateBatchEntry {
  path : String
  outcome : ValidateOutcome?
  error : String?
}

///|
fn empty_validation_report() -> @validate.ValidationReport {
  { record_count: 0, error_count: 0, warning_count: 0, diagnostics: [], }
}

///|
async fn validate_one(
  path : String,
  mode : ValidateMode,
) -> ValidateOutcome raise CliError {
  let prefix = read_prefix(path, 8)
  let format = detect_format(path, prefix)
  let records : Array[@codec.WarcRecord] = []
  let mut parse_warning : String? = None
  let mut parse_warning_offset = 0L
  let mut bytes_read = 0L
  let mut wacz : @pipeline.WaczInspection? = None
  match format {
    Wacz => {
      let loaded = load_wacz(path) catch {
        Data(msg) =>
          return {
            format,
            report: empty_validation_report(),
            wacz: None,
            error: Some(msg),
          }
        e => raise e
      }
      for rec in loaded.records {
        records.push(rec)
      }
      wacz = Some(loaded.inspection)
      bytes_read = loaded.file_size
    }
    _ => {
      let outcome = scan_warc_stream(path, format, fn(rec) { records.push(rec) })
      bytes_read = outcome.bytes_read
      match outcome.parse_error {
        Some(msg) =>
          match mode {
            Compat =>
              if outcome.parse_error_code == Some("TRUNCATED_ARCHIVE") &&
                records.length() > 0 {
                parse_warning = Some(msg)
                parse_warning_offset = outcome.parse_error_offset
              } else {
                return {
                  format,
                  report: empty_validation_report(),
                  wacz: None,
                  error: Some(msg),
                }
              }
            Strict =>
              return {
                format,
                report: empty_validation_report(),
                wacz: None,
                error: Some(msg),
              }
          }
        None => ()
      }
    }
  }
  let options = match mode {
    Strict => @validate.ValidationOptions::strict()
    Compat => @validate.ValidationOptions::compat()
  }
  let report = @warc.validate_archive_with_options(records, options)
  let report = match mode {
    Strict => report
    Compat =>
      append_truncated_warning(
        report,
        parse_warning,
        if parse_warning is Some(_) {
          parse_warning_offset
        } else {
          bytes_read
        },
      )
  }
  { format, report, wacz, error: None, }
}

///|
fn validate_batch_json(
  entries : Array[ValidateBatchEntry],
  mode : ValidateMode,
  valid_files : Int32,
  invalid_files : Int32,
  failed_files : Int32,
  error_count : Int32,
  warning_count : Int32,
) -> String {
  let files = entries.map(entry => {
    match entry.outcome {
      Some(outcome) =>
        match outcome.error {
          Some(msg) =>
            validate_error_json_value(entry.path, outcome.format, mode, msg)
          None =>
            validate_json_value(
              entry.path,
              outcome.format,
              mode,
              outcome.report,
              outcome.wacz,
            )
        }
      None => {
        let obj : Map[String, Json] = Map([])
        obj["file"] = Json::string(entry.path)
        obj["mode"] = Json::string(mode.name())
        obj["valid"] = Json::boolean(false)
        obj["error"] = Json::string(entry.error.unwrap_or("unknown error"))
        Json::object(obj)
      }
    }
  })
  let obj : Map[String, Json] = Map([])
  obj["files"] = Json::array(files)
  let summary : Map[String, Json] = Map([])
  summary["files"] = Json::number(entries.length().to_double())
  summary["valid"] = Json::number(valid_files.to_double())
  summary["invalid"] = Json::number(invalid_files.to_double())
  summary["failed"] = Json::number(failed_files.to_double())
  summary["error_count"] = Json::number(error_count.to_double())
  summary["warning_count"] = Json::number(warning_count.to_double())
  obj["summary"] = Json::object(summary)
  Json::object(obj).stringify(escape_slash=false)
}

///|
async fn cmd_validate(
  paths : Array[String],
  mode : ValidateMode,
  json : Bool,
) -> Int32 raise CliError {
  if !is_batch_inputs(paths) {
    let path = paths[0]
    let outcome = validate_one(path, mode)
    match outcome.error {
      Some(msg) =>
        if json {
          println(validate_error_json(path, outcome.format, mode, msg))
          1
        } else {
          raise Data(msg)
        }
      None => {
        let report = outcome.report
        if json {
          println(
            validate_json(path, outcome.format, mode, report, outcome.wacz),
          )
        } else {
          print_validate_text(path, outcome.format, mode, report, outcome.wacz)
        }
        if report.is_valid() {
          0
        } else {
          1
        }
      }
    }
  } else {
    let files = expand_inputs(paths)
    let entries : Array[ValidateBatchEntry] = []
    let mut valid_files = 0
    let mut invalid_files = 0
    let mut failed_files = 0
    let mut error_count = 0
    let mut warning_count = 0
    let mut exit_code = 0
    for path in files {
      try {
        let outcome = validate_one(path, mode)
        match outcome.error {
          Some(msg) => {
            entries.push({ path, outcome: Some(outcome), error: Some(msg), })
            failed_files = failed_files + 1
            if exit_code == 0 {
              exit_code = 1
            }
          }
          None => {
            entries.push({ path, outcome: Some(outcome), error: None, })
            error_count = error_count + outcome.report.error_count
            warning_count = warning_count + outcome.report.warning_count
            if outcome.report.is_valid() {
              valid_files = valid_files + 1
            } else {
              invalid_files = invalid_files + 1
              if exit_code == 0 {
                exit_code = 1
              }
            }
          }
        }
      } catch {
        e => {
          let msg = error_message(e)
          let code = error_exit_code(e)
          entries.push({ path, outcome: None, error: Some(msg), })
          failed_files = failed_files + 1
          if code == 2 {
            exit_code = 2
          } else if exit_code == 0 {
            exit_code = 1
          }
        }
      }
    }
    if json {
      println(
        validate_batch_json(
          entries, mode, valid_files, invalid_files, failed_files, error_count, warning_count,
        ),
      )
    } else {
      for i in 0..<entries.length() {
        if i > 0 {
          println("")
        }
        let entry = entries[i]
        match entry.outcome {
          Some(outcome) =>
            match outcome.error {
              Some(msg) => {
                println("File: " + entry.path)
                println("Format: " + outcome.format.name())
                println("Mode: " + mode.name())
                println("Valid: false")
                println("Error: " + msg)
              }
              None =>
                print_validate_text(
                  entry.path,
                  outcome.format,
                  mode,
                  outcome.report,
                  outcome.wacz,
                )
            }
          None => {
            println("File: " + entry.path)
            println("Mode: " + mode.name())
            println("Valid: false")
            println("Error: " + entry.error.unwrap_or("unknown error"))
          }
        }
      }
      println("")
      println(
        "Summary: " +
        entries.length().to_string() +
        " file(s), " +
        valid_files.to_string() +
        " valid, " +
        invalid_files.to_string() +
        " invalid, " +
        failed_files.to_string() +
        " failed, " +
        error_count.to_string() +
        " error(s), " +
        warning_count.to_string() +
        " warning(s)",
      )
    }
    exit_code
  }
}

///|
async fn cmd_index(
  path : String,
  format_name : String,
  output : String?,
) -> Int32 raise CliError {
  if format_name != "cdxj" && format_name != "cdx11" {
    raise Usage(
      "unsupported index format '" + format_name + "' (expected cdxj or cdx11)",
    )
  }
  let prefix = read_prefix(path, 8)
  let format = detect_format(path, prefix)
  let records : Array[@codec.WarcRecord] = []
  let mut source_filename = basename(path)
  match format {
    Wacz => {
      let loaded = load_wacz(path)
      for rec in loaded.records {
        records.push(rec)
      }
      source_filename = loaded.source_filename
    }
    _ => {
      let outcome = scan_warc_stream(path, format, fn(rec) { records.push(rec) })
      match outcome.parse_error {
        Some(msg) => raise Data(msg)
        None => ()
      }
    }
  }
  let text = match format_name {
    "cdxj" =>
      @warc.build_cdxj_index(records, filename=source_filename).format_all()
    "cdx11" => @warc.export_cdx11(records, filename=source_filename)
    _ =>
      raise Usage(
        "unsupported index format '" +
        format_name +
        "' (expected cdxj or cdx11)",
      )
  }
  match output {
    Some(out_path) => {
      let content = if text.is_empty() || text.has_suffix("\n") {
        text
      } else {
        text + "\n"
      }
      write_file_bytes(out_path, @utf8.encode(content))
      println(
        "Wrote " +
        format_name +
        " index (" +
        records.length().to_string() +
        " records) to " +
        out_path,
      )
    }
    None => if !text.is_empty() { println(text) }
  }
  0
}

///|
async fn cmd_pack(
  path : String,
  output : String,
  title : String?,
  url : String?,
  date : String?,
  json : Bool,
) -> Int32 raise CliError {
  let prefix = read_prefix(path, 8)
  let format = detect_format(path, prefix)
  match format {
    Wacz => raise Usage("pack expects a .warc or .warc.gz input, not .wacz")
    _ => ()
  }
  let records : Array[@codec.WarcRecord] = []
  let outcome = scan_warc_stream(path, format, fn(rec) { records.push(rec) })
  match outcome.parse_error {
    Some(msg) => raise Data(msg)
    None => ()
  }
  let archive_bytes = match format {
    WarcGz => read_file_bytes(path)
    Warc => @warc.encode_archive_gz(records)
    Wacz => b""
  }
  let package_records = match format {
    Warc =>
      match @warc.parse_archive_gz(archive_bytes) {
        Ok(recs) => recs
        Err(e) =>
          raise Data(
            "failed to re-parse encoded .warc.gz: " +
            Debug::to_repr(e).to_string(),
          )
      }
    _ => records
  }
  let warc_filename = derive_warc_filename(path, format)
  let title_val = match title {
    Some(t) => t
    None => "moon-warc archive"
  }
  let (auto_url, auto_date) = find_main_page(records)
  let main_url = match url {
    Some(u) => Some(u)
    None => auto_url
  }
  let main_date = match date {
    Some(d) => Some(d)
    None => auto_date
  }
  let pkg = match
    @warc.package_wacz(
      package_records,
      archive_bytes,
      warc_filename~,
      title=title_val,
      main_page_url?=main_url,
      main_page_date?=main_date,
    ) {
    Ok(p) => p
    Err(e) =>
      raise Data("WACZ packaging failed: " + Debug::to_repr(e).to_string())
  }
  write_file_bytes(output, pkg.bytes)
  if json {
    println(
      pack_json(
        path,
        output,
        format,
        package_records.length(),
        archive_bytes.length(),
        pkg,
        main_url,
        main_date,
      ),
    )
  } else {
    println("Packed: " + path + " -> " + output)
    println("Records: " + package_records.length().to_string())
    println("WARC bytes: " + archive_bytes.length().to_string())
    println("WACZ bytes: " + pkg.bytes.length().to_string())
    println("WARC entry: " + pkg.warc_entry_path)
    println("Index entry: " + pkg.index_entry_path)
    println("Pages entry: " + pkg.pages_entry_path)
    println("Datapackage digest: " + pkg.datapackage_digest_json)
  }
  0
}

///|
async fn cmd_verify(path : String, json : Bool) -> Int32 raise CliError {
  let bytes = read_file_bytes(path)
  match @warc.verify_wacz(bytes) {
    Ok(info) => {
      if json {
        println(verify_json(path, info))
      } else {
        print_verify_text(path, info)
      }
      0
    }
    Err(e) => {
      let msg = "WACZ verification failed: " + Debug::to_repr(e).to_string()
      if json {
        let obj : Map[String, Json] = Map([])
        obj["file"] = Json::string(path)
        obj["valid"] = Json::boolean(false)
        obj["error"] = Json::string(msg)
        println(Json::object(obj).stringify(escape_slash=false))
      } else {
        eprintln("error: " + msg)
      }
      1
    }
  }
}

///|
async fn load_records_for_clean(
  path : String,
) -> (Array[@codec.WarcRecord], ArchiveFormat) raise CliError {
  let prefix = read_prefix(path, 8)
  let format = detect_format(path, prefix)
  let records : Array[@codec.WarcRecord] = []
  match format {
    Wacz => {
      let loaded = load_wacz(path)
      for rec in loaded.records {
        records.push(rec)
      }
    }
    _ => {
      let outcome = scan_warc_stream(path, format, fn(rec) { records.push(rec) })
      match outcome.parse_error {
        Some(msg) => raise Data(msg)
        None => ()
      }
    }
  }
  (records, format)
}

///|
async fn cmd_clean(
  paths : Array[String],
  output : String,
  json : Bool,
) -> Int32 raise CliError {
  if !is_batch_inputs(paths) {
    let path = paths[0]
    let (records, format) = load_records_for_clean(path)
    let result = @warc.build_corpus(records)
    let jsonl = @warc.export_corpus_jsonl(result)
    let jsonl_bytes = @utf8.encode(jsonl)
    write_file_bytes(output, jsonl_bytes)
    let st = result.stats
    if json {
      println(clean_json(path, output, format, st, jsonl_bytes.length()))
    } else {
      println("Cleaned: " + path + " -> " + output)
      println("Records: " + st.total_records.to_string())
      println("Kept documents: " + st.kept_documents.to_string())
      println(
        "Dropped: non_html=" +
        st.dropped_non_html.to_string() +
        " http_status=" +
        st.dropped_http_status.to_string() +
        " too_short=" +
        st.dropped_too_short.to_string() +
        " low_quality=" +
        st.dropped_low_quality.to_string() +
        " language=" +
        st.dropped_language.to_string() +
        " exact_dup=" +
        st.dropped_exact_dup.to_string() +
        " near_dup=" +
        st.dropped_near_dup.to_string(),
      )
      println("JSONL bytes: " + jsonl_bytes.length().to_string())
    }
    return 0
  }
  let files = expand_inputs(paths)
  let records : Array[@codec.WarcRecord] = []
  for path in files {
    let (recs, _format) = load_records_for_clean(path)
    for rec in recs {
      records.push(rec)
    }
  }
  let result = @warc.build_corpus(records)
  let jsonl = @warc.export_corpus_jsonl(result)
  let jsonl_bytes = @utf8.encode(jsonl)
  write_file_bytes(output, jsonl_bytes)
  let st = result.stats
  if json {
    println(clean_batch_json(files, output, st, jsonl_bytes.length()))
  } else {
    println("Cleaned: " + files.length().to_string() + " file(s) -> " + output)
    println("Records: " + st.total_records.to_string())
    println("Kept documents: " + st.kept_documents.to_string())
    println(
      "Dropped: non_html=" +
      st.dropped_non_html.to_string() +
      " http_status=" +
      st.dropped_http_status.to_string() +
      " too_short=" +
      st.dropped_too_short.to_string() +
      " low_quality=" +
      st.dropped_low_quality.to_string() +
      " language=" +
      st.dropped_language.to_string() +
      " exact_dup=" +
      st.dropped_exact_dup.to_string() +
      " near_dup=" +
      st.dropped_near_dup.to_string(),
    )
    println("JSONL bytes: " + jsonl_bytes.length().to_string())
  }
  0
}
