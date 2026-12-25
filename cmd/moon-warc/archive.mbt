///|
enum ArchiveFormat {
  Warc
  WarcGz
  Wacz
}

///|
fn ArchiveFormat::name(self : ArchiveFormat) -> String {
  match self {
    Warc => "warc"
    WarcGz => "warc.gz"
    Wacz => "wacz"
  }
}

///|
fn env_reader_limit(name : String, fallback : Int32) -> Int32 {
  match @env.get_env_var(name) {
    Some(raw) => {
      let parsed = @string.parse_int(raw.trim()) catch { _ => -1 }
      if parsed > 0 {
        parsed
      } else {
        fallback
      }
    }
    None => fallback
  }
}

///|
fn cli_reader_limits() -> @codec.ReaderLimits {
  {
    max_header_bytes: env_reader_limit("MOON_WARC_MAX_HEADER_BYTES", 1048576),
    max_payload_bytes: env_reader_limit("MOON_WARC_MAX_RECORD_BYTES", 268435456),
  }
}

///|
fn[T : Debug] repr(e : T) -> String {
  Debug::to_repr(e).to_string()
}

///|
fn[T, E : Debug] od(r : Result[T, E], msg : String) -> T raise CliError {
  match r {
    Ok(v) => v
    Err(e) => raise Data(msg + repr(e))
  }
}

///|
fn starts(prefix : Bytes, pat : Bytes) -> Bool {
  prefix.length() >= pat.length() && prefix[:pat.length()] == pat
}

///|
fn detect_format(path : String, prefix : Bytes) -> ArchiveFormat raise CliError {
  if starts(prefix, b"PK\x03\x04") || starts(prefix, b"PK\x05\x06") {
    return Wacz
  }
  if starts(prefix, b"\x1f\x8b") {
    return WarcGz
  }
  if starts(prefix, b"WARC/") {
    return Warc
  }
  let lower = path.to_lower()
  if lower.has_suffix(".wacz") {
    Wacz
  } else if lower.has_suffix(".warc.gz") || lower.has_suffix(".gz") {
    WarcGz
  } else if lower.has_suffix(".warc") {
    Warc
  } else {
    raise Data(
      "unrecognized archive format for '\{path}' (expected .warc, .warc.gz, or .wacz)",
    )
  }
}

///|
struct RecordStats {
  mut count : Int32
  type_counts : Map[String, Int32]
  mut first_offset : Int64?
  mut last_offset : Int64?
  mut total_record_bytes : Int64
  mut total_payload_bytes : Int64
  mut min_record_length : Int64?
  mut max_record_length : Int64?
}

///|
fn new_record_stats() -> RecordStats {
  {
    count: 0,
    type_counts: Map([]),
    first_offset: None,
    last_offset: None,
    total_record_bytes: 0L,
    total_payload_bytes: 0L,
    min_record_length: None,
    max_record_length: None,
  }
}

///|
fn record_stats_add(stats : RecordStats, rec : @codec.WarcRecord) -> Unit {
  stats.count += 1
  let wt = rec.header
    .warc_type()
    .map(t => t.to_wire_string())
    .unwrap_or("unknown")
  stats.type_counts[wt] = stats.type_counts.get(wt).unwrap_or(0) + 1
  if stats.first_offset is None {
    stats.first_offset = Some(rec.offset)
  }
  stats.last_offset = Some(rec.offset)
  stats.total_record_bytes += rec.record_length
  stats.total_payload_bytes += rec.payload.length().to_int64()
  let len = rec.record_length
  stats.min_record_length = Some(
    stats.min_record_length.map(v => v.min(len)).unwrap_or(len),
  )
  stats.max_record_length = Some(
    stats.max_record_length.map(v => v.max(len)).unwrap_or(len),
  )
}

///|
struct ParseOutcome {
  parse_error : String?
  parse_error_code : String?
  parse_error_offset : Int64
  bytes_read : Int64
}

///|
fn classify_parse_error(err : @codec.CodecError) -> String {
  match err {
    @codec.UnexpectedEof(_)
    | @codec.InvalidTrailingSeparator(_)
    | @codec.GzipError(@gzip.UnexpectedEof(_)) => "TRUNCATED_ARCHIVE"
    _ => "PARSE_ERROR"
  }
}

///|
async fn scan_warc_stream(
  path : String,
  format : ArchiveFormat,
  on_record : (@codec.WarcRecord) -> Unit,
) -> ParseOutcome raise CliError {
  let mut parse_error : String? = None
  let mut parse_error_code : String? = None
  let mut parse_error_offset = 0L
  let mut bytes_read = 0L
  let fail = fn(prefix : String, e : @codec.CodecError, off : Int64) {
    parse_error = Some(prefix + repr(e))
    parse_error_code = Some(classify_parse_error(e))
    parse_error_offset = off
    false
  }
  match format {
    Wacz =>
      raise Data("internal error: WACZ input must be loaded as a container")
    WarcGz => {
      let reader = @warc.new_gz_reader(limits=cli_reader_limits())
      stream_file(path, 65536, fn(chunk) {
        bytes_read += chunk.length().to_int64()
        reader.feed(chunk)
        while true {
          match reader.next_record() {
            Ok(Some(rec)) => on_record(rec)
            Ok(None) => break
            Err(e) =>
              return fail("WARC gzip parse error: ", e, reader.bytes_consumed())
          }
        }
        true
      })
      if parse_error is None && reader.finish() is Err(e) {
        ignore(fail("WARC gzip finish error: ", e, reader.bytes_consumed()))
      }
    }
    Warc => {
      let reader = @warc.new_reader(limits=cli_reader_limits())
      stream_file(path, 65536, fn(chunk) {
        bytes_read += chunk.length().to_int64()
        reader.feed(chunk)
        while true {
          match reader.next_record() {
            Ok(Some(rec)) => on_record(rec)
            Ok(None) => break
            Err(e) =>
              return fail("WARC parse error: ", e, reader.bytes_consumed())
          }
        }
        true
      })
      if parse_error is None && reader.finish() is Err(e) {
        ignore(fail("WARC finish error: ", e, reader.bytes_consumed()))
      }
    }
  }
  { parse_error, parse_error_code, parse_error_offset, bytes_read, }
}

///|
struct LoadedWacz {
  inspection : @pipeline.WaczInspection
  records : Array[@codec.WarcRecord]
  record_filenames : Array[String]
  source_filename : String
  file_size : Int64
}

///|
async fn load_wacz(path : String) -> LoadedWacz raise CliError {
  let bytes = read_file_bytes(path)
  let inspection = od(@warc.verify_wacz(bytes), "WACZ verification failed: ")
  let archive = od(
    @zip.ZipArchive::parse(bytes),
    "invalid WACZ ZIP container: ",
  )
  let records : Array[@codec.WarcRecord] = []
  let record_filenames : Array[String] = []
  let mut source_filename = basename(path)
  let mut first = true
  let mut logical_base = 0L
  for archive_path in inspection.archive_paths {
    let view = od(
      archive.extract_view(archive_path),
      "failed to extract WACZ archive entry '\{archive_path}': ",
    )
    let is_gz = (view.length() >= 2 && view[0] == b'\x1f' && view[1] == b'\x8b') ||
      archive_path.to_lower().has_suffix(".gz")
    let limits = cli_reader_limits()
    let parsed = if is_gz {
      @warc.parse_archive_gz(view, limits~)
    } else {
      @warc.parse_archive(view, limits~)
    }
    let recs = od(
      parsed,
      "failed to parse WACZ archive entry '\{archive_path}': ",
    )
    let member_name = basename(archive_path)
    for rec in recs {
      record_filenames.push(member_name)
      records.push({ ..rec, logical_offset: logical_base + rec.logical_offset, })
      logical_base += rec.logical_length
    }
    if first {
      source_filename = member_name
      first = false
    }
  }
  let file_size = bytes.length().to_int64()
  { inspection, records, record_filenames, source_filename, file_size, }
}

///|
fn derive_warc_filename(path : String, format : ArchiveFormat) -> String {
  let base = basename(path).trim().to_owned()
  if base.is_empty() {
    return base
  }
  let lower = base.to_lower()
  match format {
    Wacz => base
    WarcGz =>
      if lower.has_suffix(".gz") {
        base
      } else if lower.has_suffix(".warc") {
        base + ".gz"
      } else {
        base + ".warc.gz"
      }
    Warc =>
      if lower.has_suffix(".warc.gz") {
        base
      } else if lower.has_suffix(".warc") {
        base + ".gz"
      } else if lower.has_suffix(".gz") {
        base[:base.length() - 3].to_owned() + ".warc.gz"
      } else {
        base + ".warc.gz"
      }
  }
}

///|
fn find_main_page(records : Array[@codec.WarcRecord]) -> (String?, String?) {
  let mut fb : (String?, String?)? = None
  for rec in records {
    if rec.header.warc_type() == Some(@header.Response) {
      let (u, d) = (rec.header.target_uri(), rec.header.warc_date())
      if u is Some(_) && d is Some(_) {
        return (u, d)
      }
      if fb is None && (u is Some(_) || d is Some(_)) {
        fb = Some((u, d))
      }
    }
  }
  fb.unwrap_or((None, None))
}
