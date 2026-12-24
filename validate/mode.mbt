///|
/// Validation strictness profile.
#derive(Eq, Debug)
pub(all) enum ValidationMode {
  /// ISO 28500 strict conformance (default): known producer quirks are errors.
  Strict
  /// Compatibility profile: known real-world producer quirks are reported as
  /// explicit warnings; structural corruption remains an error.
  Compat
}

///|
/// Options controlling `validate_archive_with_options`.
#derive(Eq, Debug)
pub(all) struct ValidationOptions {
  mode : ValidationMode
}

///|
/// Default validation options (`Strict`).
pub fn ValidationOptions::default() -> ValidationOptions {
  { mode: Strict, }
}

///|
/// Strict ISO 28500 validation options.
pub fn ValidationOptions::strict() -> ValidationOptions {
  { mode: Strict, }
}

///|
/// Compatibility validation options (known producer quirks downgraded to warnings).
pub fn ValidationOptions::compat() -> ValidationOptions {
  { mode: Compat, }
}

///|
/// Result of a lenient WARC parse: the complete-record prefix plus diagnostics.
/// `complete` is `false` whenever the input ended mid-record or failed to parse,
/// and `diagnostics` always contains a `TRUNCATED_ARCHIVE` or `PARSE_ERROR` entry
/// in that case, so an incomplete archive is never silently treated as complete.
#derive(Eq, Debug)
pub(all) struct LenientParseResult {
  records : Array[@codec.WarcRecord]
  diagnostics : Array[Diagnostic]
  complete : Bool
}

///|
fn classify_lenient_error(err : @codec.CodecError) -> (String, String) {
  match err {
    @codec.UnexpectedEof(_) | @codec.InvalidTrailingSeparator(_) =>
      ("TRUNCATED_ARCHIVE", "truncated or corrupt WARC stream")
    @codec.GzipError(@gzip.UnexpectedEof(_)) =>
      ("TRUNCATED_ARCHIVE", "truncated gzip stream")
    _ => ("PARSE_ERROR", "WARC parse error")
  }
}

///|
fn lenient_result(
  records : Array[@codec.WarcRecord],
  err : @codec.CodecError?,
  offset : Int64,
) -> LenientParseResult {
  let diagnostics : Array[Diagnostic] = []
  let complete = err is None
  match err {
    Some(e) => {
      let (code, prefix) = classify_lenient_error(e)
      diagnostics.push({
        severity: Error,
        code,
        record_index: records.length(),
        offset,
        message: "\{prefix} after \{records.length().to_string()} complete record(s): \{Debug::to_repr(e).to_string()}",
      })
    }
    None => ()
  }
  { records, diagnostics, complete, }
}

///|
/// Parses a WARC byte stream leniently: returns every complete record parsed
/// before the first error, plus a `TRUNCATED_ARCHIVE` (or `PARSE_ERROR`)
/// diagnostic and `complete = false` when the stream is incomplete or corrupt.
/// Strict parsing (`parse_archive`) still fails on the same input.
pub fn parse_archive_lenient(
  raw : BytesView,
  limits~ : @codec.ReaderLimits = @codec.ReaderLimits::default(),
) -> LenientParseResult {
  let records : Array[@codec.WarcRecord] = []
  let reader = @codec.WarcReader::new(limits~)
  reader.feed(raw)
  let mut err : @codec.CodecError? = None
  while true {
    match reader.next_record() {
      Ok(Some(rec)) => records.push(rec)
      Ok(None) => break
      Err(e) => {
        err = Some(e)
        break
      }
    }
  }
  if err is None {
    match reader.finish() {
      Ok(_) => ()
      Err(e) => err = Some(e)
    }
  }
  lenient_result(records, err, reader.bytes_consumed())
}

///|
/// Parses a `.warc.gz` byte stream leniently: returns every complete record
/// parsed before the first error, plus a `TRUNCATED_ARCHIVE` (or `PARSE_ERROR`)
/// diagnostic and `complete = false` when the stream is incomplete or corrupt.
/// Strict parsing (`parse_archive_gz`) still fails on the same input.
pub fn parse_archive_gz_lenient(
  raw : BytesView,
  limits~ : @codec.ReaderLimits = @codec.ReaderLimits::default(),
) -> LenientParseResult {
  let records : Array[@codec.WarcRecord] = []
  let reader = @codec.WarcGzReader::new(limits~)
  reader.feed(raw)
  let mut err : @codec.CodecError? = None
  while true {
    match reader.next_record() {
      Ok(Some(rec)) => records.push(rec)
      Ok(None) => break
      Err(e) => {
        err = Some(e)
        break
      }
    }
  }
  if err is None {
    match reader.finish() {
      Ok(_) => ()
      Err(e) => err = Some(e)
    }
  }
  lenient_result(records, err, reader.bytes_consumed())
}
