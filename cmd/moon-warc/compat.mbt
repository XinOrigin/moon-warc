///|
fn is_raw_chunked_quirk(
  records : Array[@codec.WarcRecord],
  diag : @validate.Diagnostic,
) -> Bool {
  if diag.code != "PAYLOAD_DIGEST_MISMATCH" &&
    diag.code != "PAYLOAD_DIGEST_MATCHES_RAW_CHUNKED" {
    return false
  }
  if diag.record_index < 0 || diag.record_index >= records.length() {
    return false
  }
  let rec = records[diag.record_index]
  let pd = match rec.header.payload_digest() {
    Some(v) => v
    None => return false
  }
  match rec.header.warc_type() {
    Some(@header.Response) =>
      match @http_payload.parse_http_response(rec.payload) {
        Ok(resp) =>
          resp.is_chunked() &&
          @digest.verify_warc_digest(pd, resp.body[:]) == Ok(true)
        Err(_) => false
      }
    Some(@header.Request) =>
      match @http_payload.parse_http_request(rec.payload) {
        Ok(req) =>
          req.is_chunked() &&
          @digest.verify_warc_digest(pd, req.body[:]) == Ok(true)
        Err(_) => false
      }
    _ => false
  }
}

///|
fn apply_compat(
  records : Array[@codec.WarcRecord],
  report : @validate.ValidationReport,
  parse_warning : String?,
  bytes_read : Int64,
) -> @validate.ValidationReport {
  let diags : Array[@validate.Diagnostic] = []
  let mut errors = 0
  let mut warnings = 0
  for d in report.diagnostics {
    if is_raw_chunked_quirk(records, d) {
      diags.push({
        severity: @validate.Warning,
        code: "PAYLOAD_DIGEST_MATCHES_RAW_CHUNKED",
        record_index: d.record_index,
        offset: d.offset,
        message: "WARC-Payload-Digest matches the raw chunked HTTP body (known producer quirk); strict mode reports an error",
      })
      warnings = warnings + 1
    } else {
      diags.push(d)
      match d.severity {
        @validate.Error => errors = errors + 1
        @validate.Warning => warnings = warnings + 1
      }
    }
  }
  match parse_warning {
    Some(msg) => {
      diags.push({
        severity: @validate.Warning,
        code: "TRUNCATED_ARCHIVE",
        record_index: -1,
        offset: bytes_read,
        message: "archive ended early (" +
        msg +
        "); validated " +
        records.length().to_string() +
        " parsed prefix record(s)",
      })
      warnings = warnings + 1
    }
    None => ()
  }
  {
    record_count: report.record_count,
    error_count: errors,
    warning_count: warnings,
    diagnostics: diags,
  }
}
