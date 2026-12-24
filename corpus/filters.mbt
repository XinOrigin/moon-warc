///|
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
#derive(Eq, Debug)
pub(all) enum QualityFilterProfile {
  Basic
  Gopher
  C4
  FineWeb
  Strict
}

///|
#derive(Eq, Debug)
pub(all) struct QualityFilterOutcome {
  text : String
  passed : Bool
  reason : String
}

///|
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
    let l = raw.trim().to_owned()
    if !l.is_empty() {
      lines.push(l)
    }
  }
  lines
}

///|
fn split_paragraphs(text : String) -> Array[String] {
  let paras : Array[String] = []
  let mut sb = StringBuilder()
  for raw in text.split("\n") {
    let l = raw.trim().to_owned()
    if l.is_empty() {
      if !sb.is_empty() {
        paras.push(sb.to_string())
        sb = StringBuilder()
      }
    } else {
      if !sb.is_empty() {
        sb.write_char('\n')
      }
      sb.write_string(l)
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
  let mut dc = 0
  let mut dch = 0
  for el in elements {
    if seen.contains(el) {
      dc = dc + 1
      dch = dch + el.char_length()
    } else {
      seen[el] = true
    }
  }
  (dc, dch)
}

///|
fn n_gram_key(
  tokens : Array[String],
  start : Int32,
  n : Int32,
  sep : String,
) -> String {
  tokens[start:start + n].join(sep)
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
    let c = counts.get(key).unwrap_or(0) + 1
    counts[key] = c
    let chars = key.char_length() * c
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
  let mut rep = 0
  let mut idx = 0
  while idx <= total - n {
    let key = n_gram_key(tokens, idx, n, "")
    if unique.contains(key) {
      rep = rep + key.char_length()
      idx = idx + n
    } else {
      unique[key] = true
      idx = idx + 1
    }
  }
  rep
}

///|
fn count_char_occurrences(text : String, target : Char) -> Int32 {
  let mut c = 0
  for ch in text {
    c += if ch == target { 1 } else { 0 }
  }
  c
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
  let mut c = 0
  for ch in text {
    c += if ch != '\n' { 1 } else { 0 }
  }
  c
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
  match ch.to_int() {
    46 | 63 | 33 | 34 | 39 | 0x3002 | 0xFF01 | 0xFF1F | 0xFF0E | 0xFF61 => true
    _ => false
  }
}

///|
fn is_fineweb_terminal_char(ch : Char) -> Bool {
  match ch.to_int() {
    46 | 63 | 33 | 0x3002 | 0xFF01 | 0xFF1F => true
    0xFF0E | 0xFF61 | 0x061F | 0x06D4 => true
    _ => false
  }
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
  let chars = line.to_array()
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
        let lo = s.to_lower()
        if all_ascii_digits(s) || lo == "edit" || lo == "citation needed" {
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
  let chars = line.to_array()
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
pub fn gopher_repetition_verdict(text : String) -> FilterVerdict {
  if text.is_empty() {
    return filter_fail("empty")
  }
  let tc = text.char_length()
  if tc == 0 {
    return filter_fail("empty")
  }
  let paras = split_paragraphs(text)
  if !paras.is_empty() {
    let (dp, dpc) = duplicate_stats(paras)
    if dp.to_double() / paras.length().to_double() > 0.30 {
      return filter_fail("dup_para_frac")
    }
    if dpc.to_double() / tc.to_double() > 0.20 {
      return filter_fail("dup_para_char_frac")
    }
  }
  let lines = split_nonempty_lines(text)
  if !lines.is_empty() {
    let (dl, dlc) = duplicate_stats(lines)
    if dl.to_double() / lines.length().to_double() > 0.30 {
      return filter_fail("dup_line_frac")
    }
    if dlc.to_double() / tc.to_double() > 0.20 {
      return filter_fail("dup_line_char_frac")
    }
  }
  let tokens = tokenize_words_internal(text)
  for n in 2..<=4 {
    let top = top_n_gram_chars(tokens, n)
    if top.to_double() / tc.to_double() > 0.24 - 0.02 * n.to_double() {
      return filter_fail("top_" + n.to_string() + "_gram")
    }
  }
  for n in 5..<=10 {
    let dup = duplicate_n_gram_chars(tokens, n)
    if dup.to_double() / tc.to_double() > 0.20 - 0.01 * n.to_double() {
      return filter_fail("duplicated_" + n.to_string() + "_n_grams")
    }
  }
  filter_pass()
}

///|
pub fn gopher_quality_verdict(
  text : String,
  min_stop_words~ : Int32 = 0,
) -> FilterVerdict {
  if text.is_empty() {
    return filter_fail("empty")
  }
  let tokens = tokenize_words_internal(text)
  let nw = tokens.length()
  if nw < 50 {
    return filter_fail("gopher_short_doc")
  }
  if nw > 100000 {
    return filter_fail("gopher_long_doc")
  }
  let lang = detect_script_language(text)
  let cjk = lang == "zh" || lang == "ja" || lang == "ko"
  if !cjk {
    let mut tl = 0
    for tok in tokens {
      tl = tl + tok.char_length()
    }
    let avg = tl.to_double() / nw.to_double()
    if avg < 3.0 {
      return filter_fail("gopher_below_avg_threshold")
    }
    if avg > 10.0 {
      return filter_fail("gopher_above_avg_threshold")
    }
  }
  let hc = count_char_occurrences(text, '#')
  if hc.to_double() / nw.to_double() > 0.1 {
    return filter_fail("gopher_too_many_hashes")
  }
  let ec = count_substring_occurrences(text, "...") +
    count_char_occurrences(text, '…')
  if ec.to_double() / nw.to_double() > 0.1 {
    return filter_fail("gopher_too_many_ellipsis")
  }
  let lines = split_nonempty_lines(text)
  if !lines.is_empty() {
    let mut bl = 0
    let mut el = 0
    for line in lines {
      if line.has_prefix("•") || line.has_prefix("-") {
        bl = bl + 1
      }
      if line.has_suffix("...") || line.has_suffix("…") {
        el = el + 1
      }
    }
    if bl.to_double() / lines.length().to_double() > 0.9 {
      return filter_fail("gopher_too_many_bullets")
    }
    if el.to_double() / lines.length().to_double() > 0.3 {
      return filter_fail("gopher_too_many_end_ellipsis")
    }
  }
  let mut aw = 0
  for tok in tokens {
    let mut ha = false
    for ch in tok {
      if is_unified_letter_code(ch.to_int()) {
        ha = true
        break
      }
    }
    if ha {
      aw = aw + 1
    }
  }
  if aw.to_double() / nw.to_double() < 0.8 {
    return filter_fail("gopher_below_alpha_threshold")
  }
  if min_stop_words > 0 {
    let sw : Array[String] = [
      "the", "be", "to", "of", "and", "that", "have", "with",
    ]
    let seen : Map[String, Bool] = Map([])
    for tok in tokens {
      if sw.contains(tok) {
        seen[tok] = true
      }
    }
    if seen.length() < min_stop_words {
      return filter_fail("gopher_enough_stop_words")
    }
  }
  filter_pass()
}

///|
pub fn fineweb_quality_verdict(text : String) -> FilterVerdict {
  if text.is_empty() {
    return filter_fail("empty")
  }
  let lines = split_nonempty_lines(text)
  if lines.is_empty() {
    return filter_fail("empty")
  }
  let nl = lines.length()
  let mut pl = 0
  let mut sl = 0
  for line in lines {
    match last_char(line) {
      Some(ch) => if is_fineweb_terminal_char(ch) { pl = pl + 1 }
      None => ()
    }
    if line.char_length() <= 30 {
      sl = sl + 1
    }
  }
  if pl.to_double() / nl.to_double() < 0.12 {
    return filter_fail("line_punct_ratio")
  }
  if sl.to_double() / nl.to_double() > 0.67 {
    return filter_fail("short_line_ratio")
  }
  let (_, dlc) = duplicate_stats(lines)
  let nnc = count_non_newline_chars(text)
  if nnc > 0 && dlc.to_double() / nnc.to_double() > 0.01 {
    return filter_fail("char_dup_ratio")
  }
  let tokens = tokenize_words_internal(text)
  let nw = tokens.length()
  if nw == 0 {
    return filter_fail("empty")
  }
  let newlines = count_char_occurrences(text, '\n')
  if newlines.to_double() / nw.to_double() > 0.3 {
    return filter_fail("list_ratio")
  }
  filter_pass()
}

///|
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
  let mk = fn(passed : Bool, reason : String, text : String) -> C4FilterResult {
    {
      text,
      passed,
      reason,
      kept_lines: kept.length(),
      dropped_lines: dropped,
      sentence_count: sentences,
    }
  }
  let fail = fn(r : String) { mk(false, r, kept.join("\n")) }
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
      return fail("lorem_ipsum")
    }
    if lower.contains("javascript") {
      dropped = dropped + 1
      continue
    }
    if line.contains("{") {
      return fail("curly_bracket")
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
    return fail("too_few_sentences")
  }
  mk(true, "", out_text)
}

///|
fn is_c4_terminal_line(line : String) -> Bool {
  match last_char(line) {
    Some(ch) => is_c4_terminal_char(ch)
    None => false
  }
}

///|
fn qfail(text : String, reason : String) -> QualityFilterOutcome {
  { text, passed: false, reason, }
}

///|
pub fn apply_quality_profile(
  text : String,
  profile : QualityFilterProfile,
) -> QualityFilterOutcome {
  match profile {
    Basic => { text, passed: true, reason: "", }
    Gopher => {
      let q = gopher_quality_verdict(text)
      if !q.passed {
        return qfail(text, "gopher_quality: " + q.reason)
      }
      let r = gopher_repetition_verdict(text)
      if !r.passed {
        return qfail(text, "gopher_repetition: " + r.reason)
      }
      { text, passed: true, reason: "", }
    }
    C4 => {
      let res = c4_filter_text(text)
      if !res.passed {
        return qfail(res.text, "c4: " + res.reason)
      }
      { text: res.text, passed: true, reason: "", }
    }
    FineWeb => {
      let r = gopher_repetition_verdict(text)
      if !r.passed {
        return qfail(text, "gopher_repetition: " + r.reason)
      }
      let f = fineweb_quality_verdict(text)
      if !f.passed {
        return qfail(text, "fineweb_quality: " + f.reason)
      }
      let q = gopher_quality_verdict(text)
      if !q.passed {
        return qfail(text, "gopher_quality: " + q.reason)
      }
      { text, passed: true, reason: "", }
    }
    Strict => {
      let c4 = c4_filter_text(text)
      if !c4.passed {
        return qfail(c4.text, "c4: " + c4.reason)
      }
      let filtered = c4.text
      let r = gopher_repetition_verdict(filtered)
      if !r.passed {
        return qfail(filtered, "gopher_repetition: " + r.reason)
      }
      let f = fineweb_quality_verdict(filtered)
      if !f.passed {
        return qfail(filtered, "fineweb_quality: " + f.reason)
      }
      let q = gopher_quality_verdict(filtered)
      if !q.passed {
        return qfail(filtered, "gopher_quality: " + q.reason)
      }
      { text: filtered, passed: true, reason: "", }
    }
  }
}
