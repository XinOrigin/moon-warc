///|
fn opt_int64_string(v : Int64?) -> String {
  v.map(n => n.to_string()).unwrap_or("-")
}

///|
fn severity_name(s : @validate.Severity) -> String {
  match s {
    @validate.Error => "error"
    @validate.Warning => "warning"
  }
}

///|
fn q(s : String) -> String {
  Json::string(s).stringify(escape_slash=false)
}

///|
fn oq(v : String?) -> String {
  v.map(q).unwrap_or("null")
}

///|
fn oi(v : Int64?) -> String {
  v.map(n => n.to_string()).unwrap_or("null")
}

///|
fn wacz_json(info : @pipeline.WaczInspection) -> String {
  "\"wacz_version\":\{q(info.wacz_version)},\"title\":\{oq(info.title)},\"entry_count\":\{info.entry_count},\"resource_count\":\{info.resource_count},\"page_count\":\{info.page_count},\"cdxj_entry_count\":\{info.cdxj_entry_count},\"range_verified_records\":\{info.range_verified_records},\"archive_paths\":[\{info.archive_paths.map(q).join(",")}],\"index_paths\":[\{info.index_paths.map(q).join(",")}],\"datapackage_digest\":\{q(info.datapackage_digest_json)}"
}

///|
fn ijson(p : String, r : InspectResult) -> String {
  let types = r.stats.type_counts
    .iter()
    .map(p => q(p.0) + ":" + p.1.to_string())
    .join(",")
  let mut s = "{\"file\":\{q(p)},\"format\":\{q(r.format.name())},\"size_bytes\":\{r.size_bytes},\"records\":\{r.stats.count},\"types\":{\{types}},\"offsets\":{\"first\":\{oi(r.stats.first_offset)},\"last\":\{oi(r.stats.last_offset)},\"total_record_bytes\":\{r.stats.total_record_bytes},\"total_payload_bytes\":\{r.stats.total_payload_bytes},\"min_record_length\":\{oi(r.stats.min_record_length)},\"max_record_length\":\{oi(r.stats.max_record_length)}}"
  if r.wacz is Some(info) {
    s += ",\"wacz\":{\{wacz_json(info)}}"
  }
  s += "}"
  s
}

///|
fn itext(p : String, r : InspectResult) -> String {
  let st = r.stats
  let mut s = "File: \{p}\nFormat: \{r.format.name()}\nSize: \{r.size_bytes} bytes\nRecords: \{st.count}\nTypes:\n"
  for k, v in st.type_counts {
    s += "  \{k}: \{v}\n"
  }
  s += "Offsets:\n  first: \{opt_int64_string(st.first_offset)}\n  last: \{opt_int64_string(st.last_offset)}\n  total_record_bytes: \{st.total_record_bytes}\n  total_payload_bytes: \{st.total_payload_bytes}\n  min_record_length: \{opt_int64_string(st.min_record_length)}\n  max_record_length: \{opt_int64_string(st.max_record_length)}"
  if r.wacz is Some(info) {
    s += "\nWACZ version: \{info.wacz_version}\nWACZ title: \{info.title.unwrap_or("-")}\nWACZ entries: \{info.entry_count}\nWACZ resources: \{info.resource_count}\nWACZ pages: \{info.page_count}\nWACZ CDXJ entries: \{info.cdxj_entry_count}\nWACZ range-verified records: \{info.range_verified_records}\nWACZ archive paths: \{info.archive_paths.join(", ")}\nWACZ index paths: \{info.index_paths.join(", ")}\nWACZ datapackage digest: \{info.datapackage_digest_json}"
  }
  s
}

///|
fn vjson(p : String, m : ValidateMode, o : ValidateOutcome) -> String {
  let report = o.report
  let diags = report.diagnostics
    .map(d => {
      "{\"severity\":\{q(severity_name(d.severity))},\"code\":\{q(d.code)},\"record_index\":\{d.record_index},\"offset\":\{d.offset},\"message\":\{q(d.message)}}"
    })
    .join(",")
  let mut s = "{\"file\":\{q(p)},\"format\":\{q(o.format.name())},\"mode\":\{q(m.name())},\"valid\":\{report.is_valid()},\"record_count\":\{report.record_count},\"error_count\":\{report.error_count},\"warning_count\":\{report.warning_count},\"diagnostics\":[\{diags}]"
  if o.wacz is Some(info) {
    s += ",\"wacz_verified\":true,\"wacz_version\":\{q(info.wacz_version)}"
  }
  s += "}"
  s
}

///|
fn vejson(p : String, m : ValidateMode, o : ValidateOutcome) -> String {
  "{\"file\":\{q(p)},\"format\":\{q(o.format.name())},\"mode\":\{q(m.name())},\"valid\":false,\"error\":\{q(o.error.unwrap_or("unknown error"))}}"
}

///|
fn vtext(p : String, m : ValidateMode, o : ValidateOutcome) -> String {
  let report = o.report
  let mut s = "File: \{p}\nFormat: \{o.format.name()}\nMode: \{m.name()}\nValid: \{report.is_valid()}\nRecords: \{report.record_count}\nErrors: \{report.error_count}\nWarnings: \{report.warning_count}"
  if o.wacz is Some(info) {
    s += "\nWACZ verified: true\nWACZ version: \{info.wacz_version}"
  }
  for d in report.diagnostics {
    s += "\n  [\{severity_name(d.severity)}] #\{d.record_index} @\{d.offset} \{d.code}: \{d.message}"
  }
  s
}

///|
fn verify_json(path : String, info : @pipeline.WaczInspection) -> String {
  "{\"file\":\{q(path)},\"valid\":true,\{wacz_json(info)}}"
}

///|
fn pjson(
  p : String,
  out : String,
  f : ArchiveFormat,
  rc : Int32,
  wb : Int32,
  pkg : @pipeline.WaczPackage,
  mu : String?,
  md : String?,
) -> String {
  "{\"file\":\{q(p)},\"output\":\{q(out)},\"format\":\{q(f.name())},\"records\":\{rc},\"warc_bytes\":\{wb},\"wacz_bytes\":\{pkg.bytes.length()},\"warc_entry\":\{q(pkg.warc_entry_path)},\"index_entry\":\{q(pkg.index_entry_path)},\"pages_entry\":\{q(pkg.pages_entry_path)},\"datapackage_digest\":\{q(pkg.datapackage_digest_json)},\"main_page_url\":\{oq(mu)},\"main_page_date\":\{oq(md)}}"
}

///|
fn cjson(
  a : (String, String, ArchiveFormat, @corpus.CorpusStats, Int32),
) -> String {
  let (p, out, f, st, jb) = a
  "{\"file\":\{q(p)},\"output\":\{q(out)},\"format\":\{q(f.name())},\"records\":\{st.total_records},\"kept_documents\":\{st.kept_documents},\"dropped\":{\"non_html\":\{st.dropped_non_html},\"http_status\":\{st.dropped_http_status},\"too_short\":\{st.dropped_too_short},\"low_quality\":\{st.dropped_low_quality},\"language\":\{st.dropped_language},\"exact_dup\":\{st.dropped_exact_dup},\"near_dup\":\{st.dropped_near_dup}},\"jsonl_bytes\":\{jb}}"
}

///|
fn cbjson(a : (Array[String], String, @corpus.CorpusStats, Int32)) -> String {
  let (inputs, out, st, jb) = a
  "{\"output\":\{q(out)},\"files\":[\{inputs.map(q).join(",")}],\"file_count\":\{inputs.length()},\"records\":\{st.total_records},\"kept_documents\":\{st.kept_documents},\"dropped\":{\"non_html\":\{st.dropped_non_html},\"http_status\":\{st.dropped_http_status},\"too_short\":\{st.dropped_too_short},\"low_quality\":\{st.dropped_low_quality},\"language\":\{st.dropped_language},\"exact_dup\":\{st.dropped_exact_dup},\"near_dup\":\{st.dropped_near_dup}},\"jsonl_bytes\":\{jb}}"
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
  let format = detect_format(path, read_prefix(path, 8))
  let stats = new_record_stats()
  if format is Wacz {
    let loaded = load_wacz(path)
    loaded.records.each(rec => record_stats_add(stats, rec))
    return {
      format,
      size_bytes: loaded.file_size,
      stats,
      wacz: Some(loaded.inspection),
    }
  }
  let outcome = scan_warc_stream(path, format, fn(rec) {
    record_stats_add(stats, rec)
  })
  if outcome.parse_error is Some(msg) {
    raise Data(msg)
  }
  { format, size_bytes: outcome.bytes_read, stats, wacz: None, }
}

///|
fn ientry(e : InspectBatchEntry) -> String {
  match e.result {
    Some(res) => itext(e.path, res)
    None => "File: \{e.path}\nError: \{e.error.unwrap_or("unknown error")}"
  }
}

///|
fn ibatch(a : (Array[InspectBatchEntry], Array[Int32], Int64)) -> String {
  let (e, c, total_bytes) = a
  let files = e
    .map(entry => {
      match entry.result {
        Some(res) => ijson(entry.path, res)
        None =>
          "{\"file\":\{q(entry.path)},\"error\":\{q(entry.error.unwrap_or("unknown error"))}}"
      }
    })
    .join(",")
  "{\"files\":[\{files}],\"summary\":{\"files\":\{e.length()},\"ok\":\{c[0]},\"failed\":\{c[1]},\"records\":\{c[2]},\"total_bytes\":\{total_bytes}}}"
}

///|
async fn cinspect(ps : Array[String], j : Bool) -> Int32 raise CliError {
  if !is_batch_inputs(ps) {
    let res = inspect_one(ps[0])
    if j {
      println(ijson(ps[0], res))
    } else {
      println(itext(ps[0], res))
    }
    return 0
  }
  let files = expand_inputs(ps)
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
      ok_count += 1
      total_records += res.stats.count
      total_bytes += res.size_bytes
    } catch {
      e => {
        entries.push({ path, result: None, error: Some(error_message(e)), })
        failed_count += 1
        exit_code = exit_code.max(error_exit_code(e))
      }
    }
  }
  if j {
    println(
      ibatch((entries, [ok_count, failed_count, total_records], total_bytes)),
    )
  } else {
    let s = entries.map(e => ientry(e)).join("\n\n")
    let s = "\{s}\n\nSummary: \{entries.length()} file(s), \{ok_count} ok, \{failed_count} failed, \{total_records} record(s), \{total_bytes} byte(s)"
    println(s)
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
fn verr(f : ArchiveFormat, msg : String) -> ValidateOutcome {
  {
    format: f,
    report: empty_validation_report(),
    wacz: None,
    error: Some(msg),
  }
}

///|
async fn vone(p : String, m : ValidateMode) -> ValidateOutcome raise CliError {
  let format = detect_format(p, read_prefix(p, 8))
  let records : Array[@codec.WarcRecord] = []
  let mut parse_warning : String? = None
  let mut parse_warning_offset = 0L
  let mut wacz : @pipeline.WaczInspection? = None
  match format {
    Wacz => {
      let loaded = load_wacz(p) catch {
        Data(msg) => return verr(format, msg)
        e => raise e
      }
      records.append(loaded.records)
      wacz = Some(loaded.inspection)
    }
    _ => {
      let outcome = scan_warc_stream(p, format, fn(rec) { records.push(rec) })
      match outcome.parse_error {
        Some(msg) =>
          if m is Compat &&
            outcome.parse_error_code == Some("TRUNCATED_ARCHIVE") &&
            records.length() > 0 {
            parse_warning = Some(msg)
            parse_warning_offset = outcome.parse_error_offset
          } else {
            return verr(format, msg)
          }
        None => ()
      }
    }
  }
  let opts = match m {
    Strict => @validate.ValidationOptions::strict()
    Compat => @validate.ValidationOptions::compat()
  }
  let report = @warc.validate_archive_with_options(records, opts)
  let report = match m {
    Strict => report
    Compat =>
      append_truncated_warning((report, parse_warning, parse_warning_offset))
  }
  { format, report, wacz, error: None, }
}

///|
fn ventry(e : ValidateBatchEntry, m : ValidateMode) -> String {
  match e.outcome {
    Some(o) =>
      match o.error {
        Some(msg) =>
          "File: \{e.path}\nFormat: \{o.format.name()}\nMode: \{m.name()}\nValid: false\nError: \{msg}"
        None => vtext(e.path, m, o)
      }
    None =>
      "File: \{e.path}\nMode: \{m.name()}\nValid: false\nError: \{e.error.unwrap_or("unknown error")}"
  }
}

///|
fn vbatch(
  a : (Array[ValidateBatchEntry], ValidateMode, Array[Int32]),
) -> String {
  let (e, m, c) = a
  let files = e
    .map(entry => {
      match entry.outcome {
        Some(o) =>
          if o.error is Some(_) {
            vejson(entry.path, m, o)
          } else {
            vjson(entry.path, m, o)
          }
        None =>
          "{\"file\":\{q(entry.path)},\"mode\":\{q(m.name())},\"valid\":false,\"error\":\{q(entry.error.unwrap_or("unknown error"))}}"
      }
    })
    .join(",")
  "{\"files\":[\{files}],\"summary\":{\"files\":\{e.length()},\"valid\":\{c[0]},\"invalid\":\{c[1]},\"failed\":\{c[2]},\"error_count\":\{c[3]},\"warning_count\":\{c[4]}}}"
}

///|
async fn cmd_validate(
  a : (Array[String], ValidateMode, Bool),
  emit_batch~ : (String) -> Unit = println,
) -> Int32 raise CliError {
  let (paths, mode, json) = a
  if !is_batch_inputs(paths) {
    let path = paths[0]
    let outcome = vone(path, mode)
    if outcome.error is Some(msg) && !json {
      raise Data(msg)
    }
    if json {
      let v = if outcome.error is Some(_) {
        vejson(path, mode, outcome)
      } else {
        vjson(path, mode, outcome)
      }
      println(v)
    } else {
      println(vtext(path, mode, outcome))
    }
    match outcome.error {
      Some(_) => 1
      None => (!outcome.report.is_valid()).to_int()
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
        let outcome = vone(path, mode)
        let err = outcome.error
        entries.push({ path, outcome: Some(outcome), error: err, })
        if err is Some(_) {
          failed_files += 1
          exit_code = exit_code.max(1)
        } else {
          error_count += outcome.report.error_count
          warning_count += outcome.report.warning_count
          if outcome.report.is_valid() {
            valid_files += 1
          } else {
            invalid_files += 1
            exit_code = exit_code.max(1)
          }
        }
      } catch {
        e => {
          entries.push({ path, outcome: None, error: Some(error_message(e)), })
          failed_files += 1
          exit_code = exit_code.max(error_exit_code(e))
        }
      }
    }
    if json {
      let counts = [
        valid_files, invalid_files, failed_files, error_count, warning_count,
      ]
      emit_batch(vbatch((entries, mode, counts)))
    } else {
      let s = entries.map(e => ventry(e, mode)).join("\n\n")
      let s = "\{s}\n\nSummary: \{entries.length()} file(s), \{valid_files} valid, \{invalid_files} invalid, \{failed_files} failed, \{error_count} error(s), \{warning_count} warning(s)"
      emit_batch(s)
    }
    exit_code
  }
}

///|
async fn load_records_with_filenames(
  path : String,
) -> (Array[@codec.WarcRecord], ArchiveFormat, String, Array[String]) raise CliError {
  let format = detect_format(path, read_prefix(path, 8))
  let records : Array[@codec.WarcRecord] = []
  let filenames : Array[String] = []
  let mut source = basename(path)
  if format is Wacz {
    let loaded = load_wacz(path)
    records.append(loaded.records)
    filenames.append(loaded.record_filenames)
    source = loaded.source_filename
  } else {
    let outcome = scan_warc_stream(path, format, fn(rec) { records.push(rec) })
    if outcome.parse_error is Some(msg) {
      raise Data(msg)
    }
    for _ in records {
      filenames.push(source)
    }
  }
  (records, format, source, filenames)
}

///|
async fn load_records(
  path : String,
) -> (Array[@codec.WarcRecord], ArchiveFormat, String) raise CliError {
  let (records, format, source, _) = load_records_with_filenames(path)
  (records, format, source)
}

///|
fn index_jsonl_line(
  rec : @codec.WarcRecord,
  logical_offset : Int64,
  archive_id : String,
  filename : String,
) -> String {
  let hdr = rec.header
  let wt = hdr.warc_type()
  let record_type = wt.map(t => t.to_wire_string()).unwrap_or("unknown")
  let url = hdr.target_uri().unwrap_or("")
  let surt = if url.is_empty() { "" } else { @surt.to_surt(url).unwrap_or("") }
  let timestamp = hdr
    .warc_date()
    .bind(fn(d) {
      @header.WarcDate::parse(d)
      .to_option()
      .map(fn(p) { p.to_cdxj_timestamp() })
    })
    .unwrap_or("")
  let resp = @http_payload.parse_http_response(rec.payload).to_option()
  let (mime, status) = match wt {
    Some(@header.Response) =>
      resp
      .map(fn(r) { (r.content_type_mime(), Some(r.status_code)) })
      .unwrap_or((hdr.content_type().bind(strip_mime_params), None))
    Some(@header.Revisit) =>
      (Some("warc/revisit"), resp.map(fn(r) { r.status_code }))
    _ => (hdr.content_type().bind(strip_mime_params), None)
  }
  let pd = hdr.payload_digest()
  let digest = if pd is None &&
    (wt is Some(@header.Resource) || wt is Some(@header.Conversion)) {
    hdr.block_digest()
  } else {
    pd
  }
  "{\"snapshot_id\":" +
  q(snapshot_id_for(archive_id, logical_offset, rec.logical_length)) +
  ",\"record_id\":" +
  oq(hdr.record_id()) +
  ",\"offset\":" +
  logical_offset.to_string() +
  ",\"length\":" +
  rec.logical_length.to_string() +
  ",\"url\":" +
  q(url) +
  ",\"surt\":" +
  q(surt) +
  ",\"timestamp\":" +
  q(timestamp) +
  ",\"mime\":" +
  oq(mime) +
  ",\"status\":" +
  status.map(s => s.to_string()).unwrap_or("null") +
  ",\"digest\":" +
  oq(digest) +
  ",\"record_type\":" +
  q(record_type) +
  ",\"filename\":" +
  q(filename) +
  "}"
}

///|
async fn cmd_index(path : String, opts : Options) -> Int32 raise CliError {
  let format_name = opts.format.unwrap_or("cdxj")
  if !["cdxj", "cdx11", "jsonl"].contains(format_name) {
    raise Usage(
      "unsupported index format '\{format_name}' (expected cdxj, cdx11, or jsonl)",
    )
  }
  if format_name == "jsonl" {
    let (records, _format, _source, filenames) = load_records_with_filenames(
      path,
    )
    let offsets = logical_offsets(records)
    let archive_id = match opts.archive_id {
      Some(aid) =>
        if aid.trim().is_empty() {
          raise Usage("index --format jsonl requires a non-empty --archive-id")
        } else {
          aid
        }
      None => raise Usage("index --format jsonl requires --archive-id <id>")
    }
    let lines : Array[String] = []
    for idx, rec in records {
      lines.push(
        index_jsonl_line(rec, offsets[idx], archive_id, filenames[idx]),
      )
    }
    let text = lines.join("\n")
    match opts.output {
      Some(out_path) => {
        let content = if text.is_empty() { "" } else { text + "\n" }
        write_file_bytes(out_path, @utf8.encode(content))
        println(
          "Wrote jsonl index (\{records.length()} records) to \{out_path}",
        )
      }
      None => if !text.is_empty() { println(text) }
    }
    return 0
  }
  let (records, _format, source_filename) = load_records(path)
  let text = if format_name == "cdxj" {
    @warc.build_cdxj_index(records, filename=source_filename).format_all()
  } else {
    @warc.export_cdx11(records, filename=source_filename)
  }
  match opts.output {
    Some(out_path) => {
      let content = if text.is_empty() || text.has_suffix("\n") {
        text
      } else {
        text + "\n"
      }
      write_file_bytes(out_path, @utf8.encode(content))
      let s = "Wrote \{format_name} index (\{records.length()} records) to \{out_path}"
      println(s)
    }
    None => if !text.is_empty() { println(text) }
  }
  0
}

///|
async fn cpack(p : String, o : String, opt : Options) -> Int32 raise CliError {
  let format = detect_format(p, read_prefix(p, 8))
  if format is Wacz {
    raise Usage("pack expects a .warc or .warc.gz input, not .wacz")
  }
  let (records, _format, _source) = load_records(p)
  let archive_bytes = match format {
    WarcGz => read_file_bytes(p)
    _ => @warc.encode_archive_gz(records)
  }
  let package_records = match format {
    Warc =>
      match @warc.parse_archive_gz(archive_bytes, limits=cli_reader_limits()) {
        Ok(recs) => recs
        Err(e) => raise Data("failed to re-parse encoded .warc.gz: \{repr(e)}")
      }
    _ => records
  }
  let warc_filename = derive_warc_filename(p, format)
  let (auto_url, auto_date) = find_main_page(records)
  let main_url = opt.url.map_or(auto_url, u => Some(u))
  let main_date = opt.date.map_or(auto_date, d => Some(d))
  let pkg = od(
    @warc.package_wacz(
      package_records,
      archive_bytes,
      warc_filename~,
      title=opt.title.unwrap_or("moon-warc archive"),
      main_page_url?=main_url,
      main_page_date?=main_date,
    ),
    "WACZ packaging failed: ",
  )
  write_file_bytes(o, pkg.bytes)
  if opt.json {
    println(
      pjson(
        p,
        o,
        format,
        package_records.length(),
        archive_bytes.length(),
        pkg,
        main_url,
        main_date,
      ),
    )
  } else {
    let s = "Packed: \{p} -> \{o}\nRecords: \{package_records.length()}\nWARC bytes: \{archive_bytes.length()}\nWACZ bytes: \{pkg.bytes.length()}\nWARC entry: \{pkg.warc_entry_path}\nIndex entry: \{pkg.index_entry_path}\nPages entry: \{pkg.pages_entry_path}\nDatapackage digest: \{pkg.datapackage_digest_json}"
    println(s)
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
        println(
          "File: \{path}\nValid: true\nWACZ version: \{info.wacz_version}\nTitle: \{info.title.unwrap_or("-")}\nEntries: \{info.entry_count}\nResources: \{info.resource_count}\nPages: \{info.page_count}\nCDXJ entries: \{info.cdxj_entry_count}\nRange-verified records: \{info.range_verified_records}\nArchive paths: \{info.archive_paths.join(", ")}\nIndex paths: \{info.index_paths.join(", ")}\nDatapackage digest: \{info.datapackage_digest_json}",
        )
      }
      0
    }
    Err(e) => {
      let msg = "WACZ verification failed: \{repr(e)}"
      if json {
        println("{\"file\":\{q(path)},\"valid\":false,\"error\":\{q(msg)}}")
      } else {
        eprintln("error: " + msg)
      }
      1
    }
  }
}

///|
async fn cclean(
  ps : Array[String],
  o : String,
  opt : Options,
) -> Int32 raise CliError {
  let batch = is_batch_inputs(ps)
  let files = if batch { expand_inputs(ps) } else { [ps[0]] }
  let records : Array[@codec.WarcRecord] = []
  let mut format = Warc
  for path in files {
    let (recs, fmt, _source) = load_records(path)
    records.append(recs)
    format = fmt
  }
  let result = @warc.build_corpus(records)
  let jsonl = @warc.export_corpus_jsonl(result)
  let jsonl_bytes = @utf8.encode(jsonl)
  write_file_bytes(o, jsonl_bytes)
  let st = result.stats
  if opt.json {
    if batch {
      println(cbjson((files, o, st, jsonl_bytes.length())))
    } else {
      println(cjson((files[0], o, format, st, jsonl_bytes.length())))
    }
  } else {
    let head = match batch {
      true => "Cleaned: \{files.length()} file(s) -> \{o}"
      false => "Cleaned: \{files[0]} -> \{o}"
    }
    let s = "\{head}\nRecords: \{st.total_records}\nKept documents: \{st.kept_documents}\nDropped: non_html=\{st.dropped_non_html} http_status=\{st.dropped_http_status} too_short=\{st.dropped_too_short} low_quality=\{st.dropped_low_quality} language=\{st.dropped_language} exact_dup=\{st.dropped_exact_dup} near_dup=\{st.dropped_near_dup}\nJSONL bytes: \{jsonl_bytes.length()}"
    println(s)
  }
  0
}
