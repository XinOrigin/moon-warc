///|
fn append_truncated_warning(
  a : (@validate.ValidationReport, String?, Int64),
) -> @validate.ValidationReport {
  let (r, w, n) = a
  match w {
    None => r
    Some(msg) => {
      let diags = r.diagnostics.copy()
      let text = "archive ended early (\{msg}); validated \{r.record_count} parsed prefix record(s)"
      diags.push({
        severity: @validate.Warning,
        code: "TRUNCATED_ARCHIVE",
        record_index: -1,
        offset: n,
        message: text,
      })
      { ..r, warning_count: r.warning_count + 1, diagnostics: diags, }
    }
  }
}
