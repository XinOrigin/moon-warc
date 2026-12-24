///|
/// Result of a deterministic corpus quality-filter predicate.
#derive(Eq, Debug)
pub(all) struct FilterVerdict {
  passed : Bool
  reason : String
}

///|
fn filter_pass() -> FilterVerdict {
  { passed: true, reason: "", }
}

///|
fn filter_fail(reason : String) -> FilterVerdict {
  { passed: false, reason, }
}

///|
/// Deterministic quality-filter profile applied by `CorpusPipeline` after HTML
/// extraction and before deduplication.
///
/// - `Basic`: existing heuristics only (default, backwards compatible).
/// - `Gopher`: Gopher quality heuristics + Gopher repetition rules.
/// - `C4`: C4 line-level filter (drops boilerplate lines and rewrites the text).
/// - `FineWeb`: FineWeb-inspired subset (Gopher repetition + FineWeb quality +
///   Gopher quality).
/// - `Strict`: C4 line filter followed by the `FineWeb` checks.
#derive(Eq, Debug)
pub(all) enum QualityFilterProfile {
  Basic
  Gopher
  C4
  FineWeb
  Strict
}

///|
/// Outcome of applying a `QualityFilterProfile` to extracted text.
#derive(Eq, Debug)
pub(all) struct QualityFilterOutcome {
  text : String
  passed : Bool
  reason : String
}

///|
/// Result of the C4 line-level filter, including the rewritten text and line
/// telemetry.
#derive(Eq, Debug)
pub(all) struct C4FilterResult {
  text : String
  passed : Bool
  reason : String
  kept_lines : Int32
  dropped_lines : Int32
  sentence_count : Int32
}

///|
fn split_nonempty_lines(text : String) -> Array[String] {
  let lines : Array[String] = []
  for raw in text.split("\n") {
    let line = raw.trim().to_owned()
    if !line.is_empty() {
      lines.push(line)
    }
  }
  lines
}

///|
fn split_paragraphs(text : String) -> Array[String] {
  let paras : Array[String] = []
  let mut sb = StringBuilder()
  for raw in text.split("\n") {
    let line = raw.trim().to_owned()
    if line.is_empty() {
      if !sb.is_empty() {
        paras.push(sb.to_string())
        sb = StringBuilder()
      }
    } else {
      if !sb.is_empty() {
        sb.write_char('\n')
      }
      sb.write_string(line)
    }
  }
  if !sb.is_empty() {
    paras.push(sb.to_string())
  }
  paras
}

///|
fn duplicate_stats(elements : Array[String]) -> (Int32, Int32) {
  let seen : Map[String, Bool] = Map([])
  let mut dup_count = 0
  let mut dup_chars = 0
  for el in elements {
    if seen.contains(el) {
      dup_count = dup_count + 1
      dup_chars = dup_chars + el.char_length()
    } else {
      seen[el] = true
    }
  }
  (dup_count, dup_chars)
}

///|
fn n_gram_key(
  tokens : Array[String],
  start : Int32,
  n : Int32,
  sep : String,
) -> String {
  let sb = StringBuilder()
  for j in 0..<n {
    if j > 0 && !sep.is_empty() {
      sb.write_string(sep)
    }
    sb.write_string(tokens[start + j])
  }
  sb.to_string()
}

///|
fn top_n_gram_chars(tokens : Array[String], n : Int32) -> Int32 {
  let total = tokens.length()
  if total < n {
    return 0
  }
  let counts : Map[String, Int32] = Map([])
  let mut best = 0
  for i in 0..<=(total - n) {
    let key = n_gram_key(tokens, i, n, " ")
    let count = counts.get(key).unwrap_or(0) + 1
    counts[key] = count
    let chars = key.char_length() * count
    if chars > best {
      best = chars
    }
  }
  best
}

///|
fn duplicate_n_gram_chars(tokens : Array[String], n : Int32) -> Int32 {
  let total = tokens.length()
  if total < n {
    return 0
  }
  let unique : Map[String, Bool] = Map([])
  let mut repeated = 0
  let mut idx = 0
  while idx <= total - n {
    let key = n_gram_key(tokens, idx, n, "")
    if unique.contains(key) {
      repeated = repeated + key.char_length()
      idx = idx + n
    } else {
      unique[key] = true
      idx = idx + 1
    }
  }
  repeated
}

///|
fn count_char_occurrences(text : String, target : Char) -> Int32 {
  let mut count = 0
  for ch in text {
    if ch == target {
      count = count + 1
    }
  }
  count
}

///|
fn count_substring_occurrences(text : String, needle : String) -> Int32 {
  if needle.is_empty() {
    return 0
  }
  let mut parts = 0
  for _ in text.split(needle) {
    parts = parts + 1
  }
  if parts > 1 {
    parts - 1
  } else {
    0
  }
}

///|
fn count_non_newline_chars(text : String) -> Int32 {
  let mut count = 0
  for ch in text {
    if ch != '\n' {
      count = count + 1
    }
  }
  count
}

///|
fn last_char(s : String) -> Char? {
  let mut last : Char? = None
  for ch in s {
    last = Some(ch)
  }
  last
}

///|
fn is_c4_terminal_char(ch : Char) -> Bool {
  let c = ch.to_int()
  c == 46 ||
  c == 63 ||
  c == 33 ||
  c == 34 ||
  c == 39 ||
  c == 0x3002 ||
  c == 0xFF01 ||
  c == 0xFF1F ||
  c == 0xFF0E ||
  c == 0xFF61
}

///|
fn is_fineweb_terminal_char(ch : Char) -> Bool {
  let c = ch.to_int()
  c == 46 ||
  c == 63 ||
  c == 33 ||
  c == 0x3002 ||
  c == 0xFF01 ||
  c == 0xFF1F ||
  c == 0xFF0E ||
  c == 0xFF61 ||
  c == 0x061F ||
  c == 0x06D4
}

///|
fn all_ascii_digits(s : String) -> Bool {
  for ch in s {
    if !ch.is_ascii_digit() {
      return false
    }
  }
  true
}

///|
fn strip_c4_citations(line : String) -> String {
  let chars : Array[Char] = []
  for ch in line {
    chars.push(ch)
  }
  let n = chars.length()
  let sb = StringBuilder()
  let mut i = 0
  while i < n {
    if chars[i] == '[' {
      let mut j = i + 1
      while j < n && chars[j] != ']' {
        j = j + 1
      }
      if j < n {
        let inner = StringBuilder()
        for k in (i + 1)..<j {
          inner.write_char(chars[k])
        }
        let s = inner.to_string()
        let lower = s.to_lower()
        if all_ascii_digits(s) || lower == "edit" || lower == "citation needed" {
          i = j + 1
          continue
        }
      }
    }
    sb.write_char(chars[i])
    i = i + 1
  }
  sb.to_string()
}

///|
fn count_c4_sentences(line : String) -> Int32 {
  let chars : Array[Char] = []
  for ch in line {
    chars.push(ch)
  }
  let n = chars.length()
  let mut count = 0
  let mut i = 0
  while i < n {
    let c = chars[i].to_int()
    if c == 0x3002 || c == 0xFF01 || c == 0xFF1F || c == 0xFF0E || c == 0xFF61 {
      count = count + 1
    } else if c == 46 || c == 33 || c == 63 {
      let mut j = i
      while j + 1 < n && chars[j + 1].to_int() == c {
        j = j + 1
      }
      let next_ok = j + 1 >= n || is_ws_char(chars[j + 1])
      if next_ok && !(c == 46 && j > i) {
        count = count + 1
      }
      i = j
    }
    i = i + 1
  }
  count
}

///|
fn contains_policy_phrase(lower : String) -> Bool {
  lower.contains("terms of use") ||
  lower.contains("privacy policy") ||
  lower.contains("cookie policy") ||
  lower.contains("uses cookies") ||
  lower.contains("use of cookies") ||
  lower.contains("use cookies")
}

///|
/// Applies the Gopher repetition heuristics (Table A1 of Rae et al. 2021):
/// duplicate paragraph/line fractions and character fractions, top 2/3/4-gram
/// character fractions, and duplicated 5..10-gram character fractions.
pub fn gopher_repetition_verdict(text : String) -> FilterVerdict {
  if text.is_empty() {
    return filter_fail("empty")
  }
  let text_chars = text.char_length()
  if text_chars == 0 {
    return filter_fail("empty")
  }
  let paragraphs = split_paragraphs(text)
  if !paragraphs.is_empty() {
    let (dup_paras, dup_para_chars) = duplicate_stats(paragraphs)
    if dup_paras.to_double() / paragraphs.length().to_double() > 0.30 {
      return filter_fail("dup_para_frac")
    }
    if dup_para_chars.to_double() / text_chars.to_double() > 0.20 {
      return filter_fail("dup_para_char_frac")
    }
  }
  let lines = split_nonempty_lines(text)
  if !lines.is_empty() {
    let (dup_lines, dup_line_chars) = duplicate_stats(lines)
    if dup_lines.to_double() / lines.length().to_double() > 0.30 {
      return filter_fail("dup_line_frac")
    }
    if dup_line_chars.to_double() / text_chars.to_double() > 0.20 {
      return filter_fail("dup_line_char_frac")
    }
  }
  let tokens = tokenize_words_internal(text)
  let top_rules : Array[(Int32, Double)] = [(2, 0.20), (3, 0.18), (4, 0.16)]
  for rule in top_rules {
    let (n, threshold) = rule
    let top_chars = top_n_gram_chars(tokens, n)
    if top_chars.to_double() / text_chars.to_double() > threshold {
      return filter_fail("top_" + n.to_string() + "_gram")
    }
  }
  let dup_rules : Array[(Int32, Double)] = [
    (5, 0.15),
    (6, 0.14),
    (7, 0.13),
    (8, 0.12),
    (9, 0.11),
    (10, 0.10),
  ]
  for rule in dup_rules {
    let (n, threshold) = rule
    let dup_chars = duplicate_n_gram_chars(tokens, n)
    if dup_chars.to_double() / text_chars.to_double() > threshold {
      return filter_fail("duplicated_" + n.to_string() + "_n_grams")
    }
  }
  filter_pass()
}

///|
/// Applies Gopher quality heuristics: document word-count bounds, mean word
/// length (3..10 characters for non-CJK scripts), hash/ellipsis symbol-to-word
/// ratios, bullet/ellipsis line ratios, and the alphabetic-word ratio.
/// The English stop-word rule is opt-in via `min_stop_words` (default `0`,
/// disabled) so multilingual Latin-script documents are not falsely dropped.
pub fn gopher_quality_verdict(
  text : String,
  min_stop_words~ : Int32 = 0,
) -> FilterVerdict {
  if text.is_empty() {
    return filter_fail("empty")
  }
  let tokens = tokenize_words_internal(text)
  let n_words = tokens.length()
  if n_words < 50 {
    return filter_fail("gopher_short_doc")
  }
  if n_words > 100000 {
    return filter_fail("gopher_long_doc")
  }
  let lang = detect_script_language(text)
  let cjk_like = lang == "zh" || lang == "ja" || lang == "ko"
  if !cjk_like {
    let mut total_len = 0
    for tok in tokens {
      total_len = total_len + tok.char_length()
    }
    let avg = total_len.to_double() / n_words.to_double()
    if avg < 3.0 {
      return filter_fail("gopher_below_avg_threshold")
    }
    if avg > 10.0 {
      return filter_fail("gopher_above_avg_threshold")
    }
  }
  let hash_count = count_char_occurrences(text, '#')
  if hash_count.to_double() / n_words.to_double() > 0.1 {
    return filter_fail("gopher_too_many_hashes")
  }
  let ellipsis_count = count_substring_occurrences(text, "...") +
    count_char_occurrences(text, '…')
  if ellipsis_count.to_double() / n_words.to_double() > 0.1 {
    return filter_fail("gopher_too_many_ellipsis")
  }
  let lines = split_nonempty_lines(text)
  if !lines.is_empty() {
    let mut bullet_lines = 0
    let mut ellipsis_lines = 0
    for line in lines {
      if line.has_prefix("•") || line.has_prefix("-") {
        bullet_lines = bullet_lines + 1
      }
      if line.has_suffix("...") || line.has_suffix("…") {
        ellipsis_lines = ellipsis_lines + 1
      }
    }
    if bullet_lines.to_double() / lines.length().to_double() > 0.9 {
      return filter_fail("gopher_too_many_bullets")
    }
    if ellipsis_lines.to_double() / lines.length().to_double() > 0.3 {
      return filter_fail("gopher_too_many_end_ellipsis")
    }
  }
  let mut alpha_words = 0
  for tok in tokens {
    let mut has_alpha = false
    for ch in tok {
      if is_unified_letter_code(ch.to_int()) {
        has_alpha = true
        break
      }
    }
    if has_alpha {
      alpha_words = alpha_words + 1
    }
  }
  if alpha_words.to_double() / n_words.to_double() < 0.8 {
    return filter_fail("gopher_below_alpha_threshold")
  }
  if min_stop_words > 0 {
    let stop_words : Array[String] = [
      "the", "be", "to", "of", "and", "that", "have", "with",
    ]
    let seen : Map[String, Bool] = Map([])
    for tok in tokens {
      for sw in stop_words {
        if tok == sw {
          seen[sw] = true
        }
      }
    }
    if seen.length() < min_stop_words {
      return filter_fail("gopher_enough_stop_words")
    }
  }
  filter_pass()
}

///|
/// Applies the FineWeb quality-filter subset: line terminal-punctuation ratio
/// (>= 0.12), short-line ratio (<= 0.67 for lines <= 30 chars), duplicate-line
/// character ratio (<= 0.01), and newline-to-word ratio (<= 0.3).
pub fn fineweb_quality_verdict(text : String) -> FilterVerdict {
  if text.is_empty() {
    return filter_fail("empty")
  }
  let lines = split_nonempty_lines(text)
  if lines.is_empty() {
    return filter_fail("empty")
  }
  let n_lines = lines.length()
  let mut punct_lines = 0
  let mut short_lines = 0
  for line in lines {
    match last_char(line) {
      Some(ch) =>
        if is_fineweb_terminal_char(ch) {
          punct_lines = punct_lines + 1
        }
      None => ()
    }
    if line.char_length() <= 30 {
      short_lines = short_lines + 1
    }
  }
  if punct_lines.to_double() / n_lines.to_double() < 0.12 {
    return filter_fail("line_punct_ratio")
  }
  if short_lines.to_double() / n_lines.to_double() > 0.67 {
    return filter_fail("short_line_ratio")
  }
  let (_, dup_line_chars) = duplicate_stats(lines)
  let non_newline_chars = count_non_newline_chars(text)
  if non_newline_chars > 0 &&
    dup_line_chars.to_double() / non_newline_chars.to_double() > 0.01 {
    return filter_fail("char_dup_ratio")
  }
  let tokens = tokenize_words_internal(text)
  let n_words = tokens.length()
  if n_words == 0 {
    return filter_fail("empty")
  }
  let newlines = count_char_occurrences(text, '\n')
  if newlines.to_double() / n_words.to_double() > 0.3 {
    return filter_fail("list_ratio")
  }
  filter_pass()
}

///|
/// Applies the C4 line-level filter: strips Wikipedia-style citations, drops
/// lines without terminal punctuation (including ellipsis endings), lines with
/// fewer than 3 words, lines mentioning `javascript`, and policy/cookie lines;
/// drops the whole document on `lorem ipsum` or `{`; and requires at least 5
/// sentences. CJK terminal punctuation (`。！？`) is accepted.
pub fn c4_filter_text(text : String) -> C4FilterResult {
  if text.is_empty() {
    return {
      text: "",
      passed: false,
      reason: "empty",
      kept_lines: 0,
      dropped_lines: 0,
      sentence_count: 0,
    }
  }
  let kept : Array[String] = []
  let mut dropped = 0
  let mut sentences = 0
  for raw in text.split("\n") {
    let trimmed = raw.trim().to_owned()
    if trimmed.is_empty() {
      continue
    }
    let line = strip_c4_citations(trimmed)
    let words = tokenize_words_internal(line)
    let mut too_long = false
    for w in words {
      if w.char_length() > 1000 {
        too_long = true
      }
    }
    if too_long {
      dropped = dropped + 1
      continue
    }
    if line.is_empty() ||
      !is_c4_terminal_line(line) ||
      line.has_suffix("...") ||
      line.has_suffix("…") {
      dropped = dropped + 1
      continue
    }
    if words.length() < 3 {
      dropped = dropped + 1
      continue
    }
    let lower = line.to_lower()
    if lower.contains("lorem ipsum") {
      return {
        text: kept.join("\n"),
        passed: false,
        reason: "lorem_ipsum",
        kept_lines: kept.length(),
        dropped_lines: dropped,
        sentence_count: sentences,
      }
    }
    if lower.contains("javascript") {
      dropped = dropped + 1
      continue
    }
    if line.contains("{") {
      return {
        text: kept.join("\n"),
        passed: false,
        reason: "curly_bracket",
        kept_lines: kept.length(),
        dropped_lines: dropped,
        sentence_count: sentences,
      }
    }
    if contains_policy_phrase(lower) {
      dropped = dropped + 1
      continue
    }
    sentences = sentences + count_c4_sentences(line)
    kept.push(line)
  }
  let out_text = kept.join("\n")
  if sentences < 5 {
    return {
      text: out_text,
      passed: false,
      reason: "too_few_sentences",
      kept_lines: kept.length(),
      dropped_lines: dropped,
      sentence_count: sentences,
    }
  }
  {
    text: out_text,
    passed: true,
    reason: "",
    kept_lines: kept.length(),
    dropped_lines: dropped,
    sentence_count: sentences,
  }
}

///|
fn is_c4_terminal_line(line : String) -> Bool {
  match last_char(line) {
    Some(ch) => is_c4_terminal_char(ch)
    None => false
  }
}

///|
/// Applies a `QualityFilterProfile` to extracted text and returns the possibly
/// rewritten text together with a pass/fail verdict. Reasons are prefixed with
/// the failing filter name (`gopher_quality:`, `gopher_repetition:`,
/// `fineweb_quality:`, `c4:`).
pub fn apply_quality_profile(
  text : String,
  profile : QualityFilterProfile,
) -> QualityFilterOutcome {
  match profile {
    Basic => { text, passed: true, reason: "", }
    Gopher => {
      let q = gopher_quality_verdict(text)
      if !q.passed {
        return { text, passed: false, reason: "gopher_quality: " + q.reason, }
      }
      let r = gopher_repetition_verdict(text)
      if !r.passed {
        return {
          text,
          passed: false,
          reason: "gopher_repetition: " + r.reason,
        }
      }
      { text, passed: true, reason: "", }
    }
    C4 => {
      let res = c4_filter_text(text)
      if !res.passed {
        return { text: res.text, passed: false, reason: "c4: " + res.reason, }
      }
      { text: res.text, passed: true, reason: "", }
    }
    FineWeb => {
      let r = gopher_repetition_verdict(text)
      if !r.passed {
        return {
          text,
          passed: false,
          reason: "gopher_repetition: " + r.reason,
        }
      }
      let f = fineweb_quality_verdict(text)
      if !f.passed {
        return { text, passed: false, reason: "fineweb_quality: " + f.reason, }
      }
      let q = gopher_quality_verdict(text)
      if !q.passed {
        return { text, passed: false, reason: "gopher_quality: " + q.reason, }
      }
      { text, passed: true, reason: "", }
    }
    Strict => {
      let c4 = c4_filter_text(text)
      if !c4.passed {
        return { text: c4.text, passed: false, reason: "c4: " + c4.reason, }
      }
      let filtered = c4.text
      let r = gopher_repetition_verdict(filtered)
      if !r.passed {
        return {
          text: filtered,
          passed: false,
          reason: "gopher_repetition: " + r.reason,
        }
      }
      let f = fineweb_quality_verdict(filtered)
      if !f.passed {
        return {
          text: filtered,
          passed: false,
          reason: "fineweb_quality: " + f.reason,
        }
      }
      let q = gopher_quality_verdict(filtered)
      if !q.passed {
        return {
          text: filtered,
          passed: false,
          reason: "gopher_quality: " + q.reason,
        }
      }
      { text: filtered, passed: true, reason: "", }
    }
  }
}
