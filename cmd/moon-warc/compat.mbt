///|
fn append_truncated_warning(
  report : @validate.ValidationReport,
  parse_warning : String?,
  bytes_read : Int64,
) -> @validate.ValidationReport {
  match parse_warning {
    Some(msg) => {
      let diags : Array[@validate.Diagnostic] = []
      for d in report.diagnostics {
        diags.push(d)
      }
      diags.push({
        severity: @validate.Warning,
        code: "TRUNCATED_ARCHIVE",
        record_index: -1,
        offset: bytes_read,
        message: "archive ended early (" +
        msg +
        "); validated " +
        report.record_count.to_string() +
        " parsed prefix record(s)",
      })
      {
        record_count: report.record_count,
        error_count: report.error_count,
        warning_count: report.warning_count + 1,
        diagnostics: diags,
      }
    }
    None => report
  }
}
