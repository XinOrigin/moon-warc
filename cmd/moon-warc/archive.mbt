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
fn detect_format(path : String, prefix : Bytes) -> ArchiveFormat raise CliError {
  let is_zip = prefix.length() >= 4 &&
    prefix[0] == b'P' &&
    prefix[1] == b'K' &&
    (
      (prefix[2] == b'\x03' && prefix[3] == b'\x04') ||
      (prefix[2] == b'\x05' && prefix[3] == b'\x06')
    )
  if is_zip {
    return Wacz
  }
  let is_gzip = prefix.length() >= 2 &&
    prefix[0] == b'\x1f' &&
    prefix[1] == b'\x8b'
  if is_gzip {
    return WarcGz
  }
  let is_warc = prefix.length() >= 5 &&
    prefix[0] == b'W' &&
    prefix[1] == b'A' &&
    prefix[2] == b'R' &&
    prefix[3] == b'C' &&
    prefix[4] == b'/'
  if is_warc {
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
      "unrecognized archive format for '" +
      path +
      "' (expected .warc, .warc.gz, or .wacz)",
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
  stats.count = stats.count + 1
  let wt = match rec.header.warc_type() {
    Some(t) => t.to_wire_string()
    None => "unknown"
  }
  let prev = match stats.type_counts.get(wt) {
    Some(c) => c
    None => 0
  }
  stats.type_counts[wt] = prev + 1
  if stats.first_offset is None {
    stats.first_offset = Some(rec.offset)
  }
  stats.last_offset = Some(rec.offset)
  stats.total_record_bytes = stats.total_record_bytes + rec.record_length
  stats.total_payload_bytes = stats.total_payload_bytes +
    rec.payload.length().to_int64()
  match stats.min_record_length {
    None => stats.min_record_length = Some(rec.record_length)
    Some(v) =>
      if rec.record_length < v {
        stats.min_record_length = Some(rec.record_length)
      }
  }
  match stats.max_record_length {
    None => stats.max_record_length = Some(rec.record_length)
    Some(v) =>
      if rec.record_length > v {
        stats.max_record_length = Some(rec.record_length)
      }
  }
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
    @codec.UnexpectedEof(_) | @codec.InvalidTrailingSeparator(_) =>
      "TRUNCATED_ARCHIVE"
    @codec.GzipError(@gzip.UnexpectedEof(_)) => "TRUNCATED_ARCHIVE"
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
  let chunk_size = 65536
  match format {
    WarcGz => {
      let reader = @warc.new_gz_reader()
      stream_file(path, chunk_size, fn(chunk) {
        bytes_read = bytes_read + chunk.length().to_int64()
        reader.feed(chunk)
        while true {
          match reader.next_record() {
            Ok(Some(rec)) => on_record(rec)
            Ok(None) => break
            Err(e) => {
              parse_error = Some(
                "WARC gzip parse error: " + Debug::to_repr(e).to_string(),
              )
              parse_error_code = Some(classify_parse_error(e))
              parse_error_offset = reader.bytes_consumed()
              return false
            }
          }
        }
        true
      })
      if parse_error is None {
        match reader.finish() {
          Ok(_) => ()
          Err(e) => {
            parse_error = Some(
              "WARC gzip finish error: " + Debug::to_repr(e).to_string(),
            )
            parse_error_code = Some(classify_parse_error(e))
            parse_error_offset = reader.bytes_consumed()
          }
        }
      }
    }
    Warc => {
      let reader = @warc.new_reader()
      stream_file(path, chunk_size, fn(chunk) {
        bytes_read = bytes_read + chunk.length().to_int64()
        reader.feed(chunk)
        while true {
          match reader.next_record() {
            Ok(Some(rec)) => on_record(rec)
            Ok(None) => break
            Err(e) => {
              parse_error = Some(
                "WARC parse error: " + Debug::to_repr(e).to_string(),
              )
              parse_error_code = Some(classify_parse_error(e))
              parse_error_offset = reader.bytes_consumed()
              return false
            }
          }
        }
        true
      })
      if parse_error is None {
        match reader.finish() {
          Ok(_) => ()
          Err(e) => {
            parse_error = Some(
              "WARC finish error: " + Debug::to_repr(e).to_string(),
            )
            parse_error_code = Some(classify_parse_error(e))
            parse_error_offset = reader.bytes_consumed()
          }
        }
      }
    }
    Wacz =>
      raise Data("internal error: WACZ input must be loaded as a container")
  }
  { parse_error, parse_error_code, parse_error_offset, bytes_read, }
}

///|
struct LoadedWacz {
  inspection : @pipeline.WaczInspection
  records : Array[@codec.WarcRecord]
  source_filename : String
  file_size : Int64
}

///|
async fn load_wacz(path : String) -> LoadedWacz raise CliError {
  let bytes = read_file_bytes(path)
  let inspection = match @warc.verify_wacz(bytes) {
    Ok(info) => info
    Err(e) =>
      raise Data("WACZ verification failed: " + Debug::to_repr(e).to_string())
  }
  let archive = match @zip.ZipArchive::parse(bytes) {
    Ok(a) => a
    Err(e) =>
      raise Data("invalid WACZ ZIP container: " + Debug::to_repr(e).to_string())
  }
  let records : Array[@codec.WarcRecord] = []
  let mut source_filename = basename(path)
  let mut first_archive = true
  for archive_path in inspection.archive_paths {
    let view = match archive.extract_view(archive_path) {
      Ok(v) => v
      Err(e) =>
        raise Data(
          "failed to extract WACZ archive entry '" +
          archive_path +
          "': " +
          Debug::to_repr(e).to_string(),
        )
    }
    let is_gz = (view.length() >= 2 && view[0] == b'\x1f' && view[1] == b'\x8b') ||
      archive_path.to_lower().has_suffix(".gz")
    let parsed = if is_gz {
      @warc.parse_archive_gz(view)
    } else {
      @warc.parse_archive(view)
    }
    match parsed {
      Ok(recs) => {
        for rec in recs {
          records.push(rec)
        }
        if first_archive {
          source_filename = basename(archive_path)
          first_archive = false
        }
      }
      Err(e) =>
        raise Data(
          "failed to parse WACZ archive entry '" +
          archive_path +
          "': " +
          Debug::to_repr(e).to_string(),
        )
    }
  }
  {
    inspection,
    records,
    source_filename,
    file_size: bytes.length().to_int64(),
  }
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
      if lower.has_suffix(".warc.gz") || lower.has_suffix(".gz") {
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
        base[0:base.length() - 3].to_owned() + ".warc.gz"
      } else {
        base + ".warc.gz"
      }
  }
}

///|
fn find_main_page(records : Array[@codec.WarcRecord]) -> (String?, String?) {
  let mut fallback : (String?, String?)? = None
  for rec in records {
    if rec.header.warc_type() == Some(@header.Response) {
      let url = rec.header.target_uri()
      let date = rec.header.warc_date()
      if url is Some(_) && date is Some(_) {
        return (url, date)
      }
      if fallback is None && (url is Some(_) || date is Some(_)) {
        fallback = Some((url, date))
      }
    }
  }
  match fallback {
    Some(pair) => pair
    None => (None, None)
  }
}
