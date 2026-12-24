///|
#derive(Eq, Debug)
pub(all) enum ValidationMode {
  Strict
  Compat
}

///|
#derive(Eq, Debug)
pub(all) struct ValidationOptions {
  mode : ValidationMode
}

///|
pub fn ValidationOptions::default() -> ValidationOptions {
  { mode: Strict, }
}

///|
pub fn ValidationOptions::strict() -> ValidationOptions {
  { mode: Strict, }
}

///|
pub fn ValidationOptions::compat() -> ValidationOptions {
  { mode: Compat, }
}

///|
#derive(Eq, Debug)
pub(all) struct LenientParseResult {
  records : Array[@codec.WarcRecord]
  diagnostics : Array[Diagnostic]
  complete : Bool
}

///|
fn lenient_result(
  rs : Array[@codec.WarcRecord],
  er : @codec.CodecError?,
  o : Int64,
) -> LenientParseResult {
  let ds : Array[Diagnostic] = []
  if er is Some(e) {
    let (code, prefix) = match e {
      @codec.UnexpectedEof(_) | @codec.InvalidTrailingSeparator(_) =>
        ("TRUNCATED_ARCHIVE", "truncated or corrupt WARC stream")
      @codec.GzipError(@gzip.UnexpectedEof(_)) =>
        ("TRUNCATED_ARCHIVE", "truncated gzip stream")
      _ => ("PARSE_ERROR", "WARC parse error")
    }
    ds.push({
      severity: Error,
      code,
      record_index: rs.length(),
      offset: o,
      message: "\{prefix} after \{rs.length().to_string()} complete record(s): \{Debug::to_repr(e).to_string()}",
    })
  }
  { records: rs, diagnostics: ds, complete: er is None, }
}

///|
fn drain(
  next : () -> Result[@codec.WarcRecord?, @codec.CodecError],
  finish : () -> Result[Unit, @codec.CodecError],
  consumed : () -> Int64,
) -> LenientParseResult {
  let rs : Array[@codec.WarcRecord] = []
  let mut er : @codec.CodecError? = None
  while true {
    match next() {
      Ok(Some(r)) => rs.push(r)
      Ok(None) => break
      Err(e) => {
        er = Some(e)
        break
      }
    }
  }
  if er is None {
    match finish() {
      Ok(_) => ()
      Err(e) => er = Some(e)
    }
  }
  lenient_result(rs, er, consumed())
}

///|
pub fn parse_archive_lenient(
  raw : BytesView,
  limits~ : @codec.ReaderLimits = @codec.ReaderLimits::default(),
) -> LenientParseResult {
  let rd = @codec.WarcReader::new(limits~)
  rd.feed(raw)
  drain(fn() { rd.next_record() }, fn() { rd.finish() }, fn() {
    rd.bytes_consumed()
  })
}

///|
pub fn parse_archive_gz_lenient(
  raw : BytesView,
  limits~ : @codec.ReaderLimits = @codec.ReaderLimits::default(),
) -> LenientParseResult {
  let rd = @codec.WarcGzReader::new(limits~)
  rd.feed(raw)
  drain(fn() { rd.next_record() }, fn() { rd.finish() }, fn() {
    rd.bytes_consumed()
  })
}
