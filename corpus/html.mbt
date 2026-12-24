///|
/// Structured output of linear-time `O(N)` HTML cleaning, title extraction,
/// and block-structure counting.
#derive(Eq, Debug)
pub(all) struct ExtractedHtml {
  title : String?
  text : String
  text_length : Int32
  link_count : Int32
  paragraph_count : Int32
}

///|
fn count_unicode_chars(s : String) -> Int32 {
  let mut count = 0
  for _ in s {
    count = count + 1
  }
  count
}

///|
fn is_ascii_ws_code(c : Int32) -> Bool {
  c == 32 || c == 9 || c == 10 || c == 13 || c == 11 || c == 12
}

///|
fn is_ascii_alpha_code(c : Int32) -> Bool {
  (c >= 65 && c <= 90) || (c >= 97 && c <= 122)
}

///|
fn is_tag_name_code(c : Int32) -> Bool {
  (c >= 65 && c <= 90) ||
  (c >= 97 && c <= 122) ||
  (c >= 48 && c <= 57) ||
  c == 45 ||
  c == 58 ||
  c == 95
}

///|
fn ascii_lower_code(c : Int32) -> Int32 {
  if c >= 65 && c <= 90 {
    c + 32
  } else {
    c
  }
}

///|
fn is_ws_char(ch : Char) -> Bool {
  let c = ch.to_int()
  c == 32 ||
  (c >= 9 && c <= 13) ||
  c == 0x0085 ||
  c == 0x00A0 ||
  c == 0x1680 ||
  (c >= 0x2000 && c <= 0x200A) ||
  c == 0x2028 ||
  c == 0x2029 ||
  c == 0x202F ||
  c == 0x205F ||
  c == 0x3000 ||
  c == 0xFEFF
}

///|
fn is_control_char(ch : Char) -> Bool {
  let c = ch.to_int()
  c < 0x20 || (c >= 0x7F && c <= 0x9F)
}

///|
fn collapse_line_whitespace(raw : String) -> String {
  let sb = StringBuilder()
  let mut in_ws = true
  for ch in raw {
    if is_ws_char(ch) {
      if !in_ws {
        sb.write_char(' ')
        in_ws = true
      }
    } else if !is_control_char(ch) {
      sb.write_char(ch)
      in_ws = false
    }
  }
  sb.to_string().trim().to_owned()
}

///|
fn decode_named_entity(name : String) -> Char? {
  match name {
    "amp" | "AMP" => Some('&')
    "lt" | "LT" => Some('<')
    "gt" | "GT" => Some('>')
    "quot" | "QUOT" => Some('"')
    "apos" => Some('\'')
    "nbsp" => Some(' ')
    "mdash" => (0x2014).to_char()
    "ndash" => (0x2013).to_char()
    "hellip" => (0x2026).to_char()
    "copy" | "COPY" => (0x00A9).to_char()
    "reg" | "REG" => (0x00AE).to_char()
    "trade" => (0x2122).to_char()
    "lsquo" => (0x2018).to_char()
    "rsquo" => (0x2019).to_char()
    "ldquo" => (0x201C).to_char()
    "rdquo" => (0x201D).to_char()
    "bull" => (0x2022).to_char()
    "middot" => (0x00B7).to_char()
    _ => None
  }
}

///|
priv enum NumericDecode {
  Emit(Char)
  Omit
  Invalid
}

///|
fn map_win1252_entity(cp : Int32) -> NumericDecode {
  let mapped = match cp {
    0x80 => 0x20AC
    0x82 => 0x201A
    0x83 => 0x0192
    0x84 => 0x201E
    0x85 => 0x2026
    0x86 => 0x2020
    0x87 => 0x2021
    0x88 => 0x02C6
    0x89 => 0x2030
    0x8A => 0x0160
    0x8B => 0x2039
    0x8C => 0x0152
    0x8E => 0x017D
    0x91 => 0x2018
    0x92 => 0x2019
    0x93 => 0x201C
    0x94 => 0x201D
    0x95 => 0x2022
    0x96 => 0x2013
    0x97 => 0x2014
    0x98 => 0x02DC
    0x99 => 0x2122
    0x9A => 0x0161
    0x9B => 0x203A
    0x9C => 0x0153
    0x9E => 0x017E
    0x9F => 0x0178
    0x81 | 0x8D | 0x8F | 0x90 | 0x9D => return Omit
    _ => return Invalid
  }
  match mapped.to_char() {
    Some(ch) => Emit(ch)
    None => Invalid
  }
}

///|
fn decode_numeric_entity(
  raw : String,
  start : Int32,
  end : Int32,
) -> NumericDecode {
  if start >= end {
    return Invalid
  }
  let first = raw[start].to_int()
  let mut cp = 0
  if first == 120 || first == 88 {
    // Hexadecimal reference: &#x...; or &#X...;
    if start + 1 >= end {
      return Invalid
    }
    for k in (start + 1)..<end {
      let c = raw[k].to_int()
      let digit = if c >= 48 && c <= 57 {
        c - 48
      } else if c >= 97 && c <= 102 {
        10 + c - 97
      } else if c >= 65 && c <= 70 {
        10 + c - 65
      } else {
        return Invalid
      }
      if cp > 0x10FFFF {
        return Invalid
      }
      cp = cp * 16 + digit
    }
  } else {
    // Decimal reference: &#...;
    for k in start..<end {
      let c = raw[k].to_int()
      if c < 48 || c > 57 {
        return Invalid
      }
      if cp > 0x10FFFF {
        return Invalid
      }
      cp = cp * 10 + (c - 48)
    }
  }
  if cp <= 0 || cp > 0x10FFFF || (cp >= 0xD800 && cp <= 0xDFFF) {
    return Invalid
  }
  if (cp >= 0x01 && cp <= 0x08) ||
    cp == 0x0B ||
    cp == 0x0C ||
    (cp >= 0x0E && cp <= 0x1F) ||
    cp == 0x7F {
    return Omit
  }
  if cp >= 0x80 && cp <= 0x9F {
    return map_win1252_entity(cp)
  }
  match cp.to_char() {
    Some(ch) => Emit(ch)
    None => Invalid
  }
}

///|
/// Decodes common named HTML entities (`&amp;`, `&lt;`, `&gt;`, `&quot;`, `&apos;`,
/// `&nbsp;`, `&mdash;`, `&ndash;`, `&hellip;`, `&copy;`, `&reg;`, `&trade;`,
/// curly quotes, `&bull;`, `&middot;`) and numeric decimal/hex character references
/// (`&#1234;`, `&#x1F680;`, including zero-padded numeric references and WHATWG HTML5
/// Windows-1252 `0x80..0x9F` mappings) in linear `O(N)` time while omitting
/// non-whitespace ASCII/C1 control references, preserving invalid, surrogate, NUL,
/// or out-of-range references literally, and keeping UTF-16 surrogate pairs intact.
pub fn decode_html_entities(raw : String) -> String {
  let len = raw.length()
  let sb = StringBuilder()
  let mut seg_start = 0
  let mut i = 0
  while i < len {
    if raw[i].to_int() == 38 {
      // Bound scan window to guarantee O(N) worst-case even on repeated '&'
      // while supporting long zero-padded numeric character references.
      let scan_limit = if i + 1 < len && raw[i + 1].to_int() == 35 {
        80
      } else {
        16
      }
      let max_end = if i + scan_limit < len { i + scan_limit } else { len }
      let mut semi = -1
      let mut j = i + 1
      while j < max_end {
        let c = raw[j].to_int()
        if c == 59 {
          semi = j
          break
        }
        if c == 38 || c == 60 || c <= 32 {
          break
        }
        j = j + 1
      }
      if semi > i + 1 {
        let decoded = if i + 2 < semi && raw[i + 1].to_int() == 35 {
          decode_numeric_entity(raw, i + 2, semi)
        } else {
          match decode_named_entity(raw[i + 1:semi].to_owned()) {
            Some(ch) => Emit(ch)
            None => Invalid
          }
        }
        match decoded {
          Emit(ch) => {
            if i > seg_start {
              sb.write_view(raw[seg_start:i])
            }
            sb.write_char(ch)
            i = semi + 1
            seg_start = i
            continue
          }
          Omit => {
            if i > seg_start {
              sb.write_view(raw[seg_start:i])
            }
            i = semi + 1
            seg_start = i
            continue
          }
          Invalid => ()
        }
      }
    }
    i = i + 1
  }
  if seg_start == 0 {
    return raw
  }
  if seg_start < len {
    sb.write_view(raw[seg_start:len])
  }
  sb.to_string()
}

///|
fn append_decoded_view(dst : StringBuilder, view : StringView) -> Unit {
  if view.contains_char('&') {
    dst.write_string(decode_html_entities(view.to_owned()))
  } else {
    dst.write_view(view)
  }
}

///|
fn ascii_match_lower_at(
  src : String,
  start : Int32,
  needle_lower : String,
) -> Bool {
  let nlen = needle_lower.length()
  if start < 0 || start + nlen > src.length() {
    return false
  }
  for k in 0..<nlen {
    if ascii_lower_code(src[start + k].to_int()) != needle_lower[k].to_int() {
      return false
    }
  }
  true
}

///|
fn is_tag_boundary_at(src : String, pos : Int32) -> Bool {
  if pos >= src.length() {
    true
  } else {
    let ac = src[pos].to_int()
    is_ascii_ws_code(ac) || ac == 62 || ac == 47
  }
}

///|
fn advance_past_gt(src : String, start : Int32) -> Int32 {
  let len = src.length()
  let mut j = start
  while j < len && src[j].to_int() != 62 {
    j = j + 1
  }
  if j < len {
    j + 1
  } else {
    len
  }
}

///|
fn read_lower_tag_name(src : String, start : Int32, end : Int32) -> String {
  let sb = StringBuilder()
  for k in start..<end {
    let lc = ascii_lower_code(src[k].to_int())
    match lc.to_char() {
      Some(ch) => sb.write_char(ch)
      None => ()
    }
  }
  sb.to_string()
}

///|
fn is_raw_text_tag(tag : String) -> Bool {
  tag == "script" || tag == "style" || tag == "iframe" || tag == "noscript"
}

///|
fn is_skip_subtree_tag(tag : String) -> Bool {
  tag == "template" ||
  tag == "svg" ||
  tag == "nav" ||
  tag == "footer" ||
  tag == "aside" ||
  tag == "header"
}

///|
fn is_head_content_tag(tag : String) -> Bool {
  tag == "head" ||
  tag == "title" ||
  tag == "meta" ||
  tag == "link" ||
  tag == "base" ||
  tag == "style" ||
  tag == "script" ||
  tag == "noscript" ||
  tag == "template"
}

///|
fn is_html_void_tag(tag : String) -> Bool {
  tag == "area" ||
  tag == "base" ||
  tag == "br" ||
  tag == "col" ||
  tag == "embed" ||
  tag == "hr" ||
  tag == "img" ||
  tag == "input" ||
  tag == "link" ||
  tag == "meta" ||
  tag == "param" ||
  tag == "source" ||
  tag == "track" ||
  tag == "wbr"
}

///|
fn is_foreign_self_closing_tag(tag : String) -> Bool {
  tag == "svg" || tag == "math"
}

///|
fn in_foreign_content(skip_stack : Array[String], math_depth : Int32) -> Bool {
  if math_depth > 0 {
    return true
  }
  for tag in skip_stack {
    if tag == "svg" {
      return true
    }
  }
  false
}

///|
fn has_non_ascii_ws(src : String, start : Int32, end : Int32) -> Bool {
  for k in start..<end {
    if !is_ascii_ws_code(src[k].to_int()) {
      return true
    }
  }
  false
}

///|
fn is_block_tag(tag : String) -> Bool {
  tag == "p" ||
  tag == "div" ||
  tag == "br" ||
  tag == "li" ||
  tag == "h1" ||
  tag == "h2" ||
  tag == "h3" ||
  tag == "h4" ||
  tag == "h5" ||
  tag == "h6" ||
  tag == "article" ||
  tag == "section" ||
  tag == "main" ||
  tag == "tr" ||
  tag == "td" ||
  tag == "th" ||
  tag == "blockquote" ||
  tag == "pre" ||
  tag == "hr" ||
  tag == "dt" ||
  tag == "dd" ||
  tag == "figcaption"
}

///|
fn finalize_title(decoded_title : String) -> String? {
  let cleaned = collapse_line_whitespace(decoded_title)
  if cleaned.is_empty() {
    None
  } else {
    Some(cleaned)
  }
}

///|
fn align_utf8_cut(data : BytesView, cut : Int32) -> Int32 {
  if cut <= 0 {
    return 0
  }
  let mut lead = cut - 1
  while lead >= 0 && cut - lead <= 4 && (data[lead].to_int() & 0xC0) == 0x80 {
    lead = lead - 1
  }
  if lead >= 0 {
    let b = data[lead].to_int()
    let expected = if b >= 0xC0 && b <= 0xDF {
      2
    } else if b >= 0xE0 && b <= 0xEF {
      3
    } else if b >= 0xF0 && b <= 0xF7 {
      4
    } else {
      1
    }
    if expected > 1 && lead + expected > cut {
      return lead
    }
  }
  cut
}

///|
fn has_utf8_bom(data : BytesView) -> Bool {
  data.length() >= 3 &&
  data[0] == b'\xef' &&
  data[1] == b'\xbb' &&
  data[2] == b'\xbf'
}

///|
fn is_win1252_charset(charset : String) -> Bool {
  charset == "iso-8859-1" ||
  charset == "iso_8859-1" ||
  charset == "windows-1252" ||
  charset == "cp1252" ||
  charset == "latin1" ||
  charset == "latin-1"
}

///|
fn decode_win1252_bytes(data : BytesView) -> String {
  let sb = StringBuilder()
  for i in 0..<data.length() {
    let b = data[i].to_int()
    if b >= 0x80 && b <= 0x9F {
      match map_win1252_entity(b) {
        Emit(ch) => sb.write_char(ch)
        Omit | Invalid => ()
      }
    } else if (b < 0x20 && !is_ascii_ws_code(b)) || b == 0x7F {
      ()
    } else {
      match b.to_char() {
        Some(ch) => sb.write_char(ch)
        None => ()
      }
    }
  }
  sb.to_string()
}

///|
/// Extracts cleaned plain text, document `<title>`, link count, and non-empty block
/// paragraph count from raw HTML bytes in a single linear `O(N)` state-machine pass.
///
/// Strips leading UTF-8 BOM (`\u{FEFF}`), comments (including HTML5 short forms
/// `<!-->`, `<!--->`, and `--!>`), declarations, processing instructions, raw
/// `<script>`/`<style>`/`<iframe>`/`<noscript>` blocks, and boilerplate subtrees
/// (`<template>`, `<svg>`, `<nav>`, `<footer>`, `<aside>`, `<header>`), handles
/// HTML5 RCDATA `<title>` and `<textarea>`, preserves literal `<![CDATA[...]]>`
/// payloads without double-decoding entities, respects HTML5 attribute quoting and
/// void-element self-closing rules, aligns `max_scan_bytes` to UTF-8 scalar
/// boundaries, decodes HTML entities, and collapses whitespace per paragraph line.
pub fn extract_html_text(
  html_bytes : BytesView,
  max_scan_bytes~ : Int32 = 1048576,
) -> ExtractedHtml {
  let effective_max = if max_scan_bytes > 0 { max_scan_bytes } else { 1048576 }
  let unbommed = if has_utf8_bom(html_bytes) {
    html_bytes[3:html_bytes.length()]
  } else {
    html_bytes
  }
  let bounded = if unbommed.length() > effective_max {
    let cut = align_utf8_cut(unbommed, effective_max)
    unbommed[0:cut]
  } else {
    unbommed
  }
  extract_html_text_from_str(@utf8.decode_lossy(bounded))
}

///|
fn extract_html_text_with_charset(
  html_bytes : BytesView,
  charset : String?,
  max_scan_bytes~ : Int32 = 1048576,
) -> ExtractedHtml {
  if !has_utf8_bom(html_bytes) {
    match charset {
      Some(cs) =>
        if is_win1252_charset(cs) {
          let effective_max = if max_scan_bytes > 0 {
            max_scan_bytes
          } else {
            1048576
          }
          let bounded = if html_bytes.length() > effective_max {
            html_bytes[0:effective_max]
          } else {
            html_bytes
          }
          return extract_html_text_from_str(decode_win1252_bytes(bounded))
        }
      None => ()
    }
  }
  extract_html_text(html_bytes, max_scan_bytes~)
}

///|
fn extract_html_text_from_str(src : String) -> ExtractedHtml {
  let len = src.length()

  let raw_text = StringBuilder()
  let mut title_opt : String? = None
  let mut title_done = false
  let mut in_head = false
  let mut raw_tag = ""
  let skip_stack : Array[String] = []
  let mut math_depth = 0
  let mut link_count = 0
  let mut no_more_title_close = false
  let mut no_more_textarea_close = false
  let mut no_more_dquote = false
  let mut no_more_squote = false
  let mut balanced_eof_rewound = false

  let mut text_start = 0
  let mut i = 0
  while i < len {
    if !raw_tag.is_empty() {
      // Raw-text mode for <script>, <style>, <iframe>, <noscript>
      if src[i].to_int() == 60 &&
        i + 2 + raw_tag.length() <= len &&
        src[i + 1].to_int() == 47 &&
        ascii_match_lower_at(src, i + 2, raw_tag) {
        let after = i + 2 + raw_tag.length()
        if is_tag_boundary_at(src, after) {
          i = advance_past_gt(src, after)
          text_start = i
          raw_tag = ""
          continue
        }
      }
      i = i + 1
      continue
    }

    if src[i].to_int() != 60 {
      i = i + 1
      continue
    }

    // Flush visible text before '<' (decode HTML entities before appending)
    if i > text_start && skip_stack.is_empty() {
      if in_head && has_non_ascii_ws(src, text_start, i) {
        in_head = false
      }
      if !in_head {
        append_decoded_view(raw_text, src[text_start:i])
      }
    }

    if i + 1 >= len {
      if skip_stack.is_empty() {
        in_head = false
        raw_text.write_char('<')
      }
      text_start = len
      break
    }

    let next_code = src[i + 1].to_int()

    // HTML5 comment: <!-->, <!--->, <!-- ... -->, <!-- ... --!>
    if next_code == 33 &&
      i + 4 <= len &&
      src[i + 2].to_int() == 45 &&
      src[i + 3].to_int() == 45 {
      if i + 4 < len && src[i + 4].to_int() == 62 {
        i = i + 5
        text_start = i
        continue
      }
      if i + 5 < len && src[i + 4].to_int() == 45 && src[i + 5].to_int() == 62 {
        i = i + 6
        text_start = i
        continue
      }
      let mut j = i + 4
      let mut found = false
      while j + 2 < len {
        if src[j].to_int() == 45 && src[j + 1].to_int() == 45 {
          if src[j + 2].to_int() == 62 {
            i = j + 3
            found = true
            break
          }
          if j + 3 < len &&
            src[j + 2].to_int() == 33 &&
            src[j + 3].to_int() == 62 {
            i = j + 4
            found = true
            break
          }
        }
        j = j + 1
      }
      if !found {
        i = len
      }
      text_start = i
      continue
    }

    // CDATA section: <![CDATA[ ... ]]> (preserve literal payload without entity decoding)
    if next_code == 33 &&
      i + 9 <= len &&
      ascii_match_lower_at(src, i, "<![cdata[") {
      let mut j = i + 9
      let mut found = false
      while j + 2 < len {
        if src[j].to_int() == 93 &&
          src[j + 1].to_int() == 93 &&
          src[j + 2].to_int() == 62 {
          found = true
          break
        }
        j = j + 1
      }
      let cdata_end = if found { j } else { len }
      if skip_stack.is_empty() && !in_head && cdata_end > i + 9 {
        raw_text.write_view(src[i + 9:cdata_end])
      }
      i = if found { j + 3 } else { len }
      text_start = i
      continue
    }

    // Declaration: <!DOCTYPE ...> or <!...>
    if next_code == 33 {
      let mut j = i + 2
      let mut quote = 0
      let mut first_gt = -1
      while j < len {
        let c = src[j].to_int()
        if c == 62 && first_gt < 0 {
          first_gt = j
        }
        if quote != 0 {
          if c == quote {
            quote = 0
          }
        } else if c == 34 && !no_more_dquote {
          quote = 34
        } else if c == 39 && !no_more_squote {
          quote = 39
        } else if c == 62 {
          break
        }
        j = j + 1
      }
      if j >= len {
        if quote == 34 {
          no_more_dquote = true
          if first_gt >= 0 {
            j = first_gt
          }
        } else if quote == 39 {
          no_more_squote = true
          if first_gt >= 0 {
            j = first_gt
          }
        } else if first_gt >= 0 && !balanced_eof_rewound {
          balanced_eof_rewound = true
          j = first_gt
        }
      }
      i = if j < len { j + 1 } else { len }
      text_start = i
      continue
    }

    // Processing instruction: <? ... ?> (fall back to first '>' when unclosed)
    if next_code == 63 {
      let mut j = i + 2
      let mut found = false
      while j + 1 < len {
        if src[j].to_int() == 63 && src[j + 1].to_int() == 62 {
          i = j + 2
          found = true
          break
        }
        j = j + 1
      }
      if !found {
        let mut k = i + 2
        let mut gt = -1
        while k < len {
          if src[k].to_int() == 62 {
            gt = k
            break
          }
          k = k + 1
        }
        i = if gt >= 0 { gt + 1 } else { len }
      }
      text_start = i
      continue
    }

    // Regular opening or closing tag
    let is_close = next_code == 47
    let name_start = if is_close { i + 2 } else { i + 1 }
    if name_start >= len || !is_ascii_alpha_code(src[name_start].to_int()) {
      // Bare '<' not starting a valid tag name: preserve literally
      if skip_stack.is_empty() {
        if !is_close {
          in_head = false
        }
        if !in_head {
          raw_text.write_char('<')
        }
      }
      i = i + 1
      text_start = i
      continue
    }

    let mut name_end = name_start + 1
    while name_end < len && is_tag_name_code(src[name_end].to_int()) {
      name_end = name_end + 1
    }
    let tag_name = read_lower_tag_name(src, name_start, name_end)

    // HTML5 attribute-value scanner:
    // 0=normal/attr-name, 1=after '=', 2=unquoted value, 3=double-quoted, 4=single-quoted
    let mut j = name_end
    let mut attr_state = 0
    let mut first_gt = -1
    let mut saw_trailing_slash = false
    while j < len {
      let c = src[j].to_int()
      if c == 62 && first_gt < 0 {
        first_gt = j
      }
      if attr_state == 3 {
        if c == 34 {
          attr_state = 0
          saw_trailing_slash = false
        }
      } else if attr_state == 4 {
        if c == 39 {
          attr_state = 0
          saw_trailing_slash = false
        }
      } else if attr_state == 1 {
        if is_ascii_ws_code(c) {
          ()
        } else if c == 34 && !no_more_dquote {
          attr_state = 3
          saw_trailing_slash = false
        } else if c == 39 && !no_more_squote {
          attr_state = 4
          saw_trailing_slash = false
        } else if c == 62 {
          break
        } else {
          attr_state = 2
          saw_trailing_slash = false
        }
      } else if attr_state == 2 {
        if c == 62 {
          break
        } else if is_ascii_ws_code(c) {
          attr_state = 0
          saw_trailing_slash = false
        }
      } else if c == 62 {
        break
      } else if c == 61 {
        attr_state = 1
        saw_trailing_slash = false
      } else if c == 47 {
        saw_trailing_slash = true
      } else if !is_ascii_ws_code(c) {
        saw_trailing_slash = false
      }
      j = j + 1
    }
    if j >= len {
      if attr_state == 3 {
        no_more_dquote = true
        if first_gt >= 0 {
          j = first_gt
          saw_trailing_slash = false
        }
      } else if attr_state == 4 {
        no_more_squote = true
        if first_gt >= 0 {
          j = first_gt
          saw_trailing_slash = false
        }
      } else if first_gt >= 0 && !balanced_eof_rewound {
        balanced_eof_rewound = true
        j = first_gt
        saw_trailing_slash = false
      }
    }
    if j >= len {
      i = len
      text_start = len
      break
    }
    let self_closing = !is_close &&
      saw_trailing_slash &&
      (is_html_void_tag(tag_name) || is_foreign_self_closing_tag(tag_name))
    i = j + 1
    text_start = i

    // Track <head> metadata region only outside skip subtrees, with HTML5
    // implicit head closure when optional </head> and <body> are omitted.
    if skip_stack.is_empty() {
      if tag_name == "head" {
        if !is_close && !self_closing {
          in_head = true
        } else if is_close {
          in_head = false
        }
      } else if !is_close && tag_name == "body" {
        in_head = false
      } else if in_head && !is_close && !is_head_content_tag(tag_name) {
        in_head = false
      }
    }

    // Raw-text containers: <script>, <style>, <iframe>, <noscript>
    // (foreign-content SVG/MathML elements keep data-state tokenization)
    if !is_close &&
      !self_closing &&
      is_raw_text_tag(tag_name) &&
      !in_foreign_content(skip_stack, math_depth) {
      raw_tag = tag_name
      continue
    }

    if tag_name == "math" && skip_stack.is_empty() {
      if !is_close && !self_closing {
        math_depth = math_depth + 1
      } else if is_close && math_depth > 0 {
        math_depth = math_depth - 1
      }
    }

    // HTML5 RCDATA <title> handling (ignored inside skip subtrees)
    if tag_name == "title" {
      if !is_close &&
        !self_closing &&
        skip_stack.is_empty() &&
        (in_head || !no_more_title_close) {
        let rc_start = i
        let mut k = rc_start
        let mut rc_end = -1
        let mut next_i = -1
        while k < len {
          if src[k].to_int() == 60 {
            if k + 7 <= len &&
              src[k + 1].to_int() == 47 &&
              ascii_match_lower_at(src, k + 2, "title") &&
              is_tag_boundary_at(src, k + 7) {
              rc_end = k
              next_i = advance_past_gt(src, k + 7)
              break
            }
            if in_head {
              if (
                  k + 6 <= len &&
                  src[k + 1].to_int() == 47 &&
                  ascii_match_lower_at(src, k + 2, "head") &&
                  is_tag_boundary_at(src, k + 6)
                ) ||
                (
                  k + 5 <= len &&
                  ascii_match_lower_at(src, k + 1, "body") &&
                  is_tag_boundary_at(src, k + 5)
                ) {
                rc_end = k
                next_i = k
                break
              }
            }
          }
          k = k + 1
        }
        if rc_end >= 0 {
          if !title_done {
            let raw_t = src[rc_start:rc_end]
            let decoded_t = if raw_t.contains_char('&') {
              decode_html_entities(raw_t.to_owned())
            } else {
              raw_t.to_owned()
            }
            match finalize_title(decoded_t) {
              Some(t) => {
                title_opt = Some(t)
                title_done = true
              }
              None => ()
            }
          }
          i = next_i
          text_start = i
        } else if in_head {
          if !title_done {
            let raw_t = src[rc_start:len]
            let decoded_t = if raw_t.contains_char('&') {
              decode_html_entities(raw_t.to_owned())
            } else {
              raw_t.to_owned()
            }
            match finalize_title(decoded_t) {
              Some(t) => {
                title_opt = Some(t)
                title_done = true
              }
              None => ()
            }
          }
          i = len
          text_start = len
        } else {
          no_more_title_close = true
        }
      }
      continue
    }

    // HTML5 RCDATA <textarea> handling: never interpret tags inside textarea
    if tag_name == "textarea" {
      if !is_close && !self_closing && !no_more_textarea_close {
        let rc_start = i
        let mut k = rc_start
        let mut rc_end = -1
        let mut next_i = -1
        while k < len {
          if src[k].to_int() == 60 &&
            k + 10 <= len &&
            src[k + 1].to_int() == 47 &&
            ascii_match_lower_at(src, k + 2, "textarea") &&
            is_tag_boundary_at(src, k + 10) {
            rc_end = k
            next_i = advance_past_gt(src, k + 10)
            break
          }
          k = k + 1
        }
        if rc_end >= 0 {
          if skip_stack.is_empty() && !in_head && rc_end > rc_start {
            append_decoded_view(raw_text, src[rc_start:rc_end])
          }
          i = next_i
          text_start = i
        } else {
          no_more_textarea_close = true
        }
      }
      continue
    }

    // Boilerplate / non-content subtree stack tracking
    if is_skip_subtree_tag(tag_name) {
      if !is_close && !self_closing {
        skip_stack.push(tag_name)
      } else if is_close {
        let mut k = skip_stack.length() - 1
        while k >= 0 {
          if skip_stack[k] == tag_name {
            skip_stack.truncate(k)
            break
          }
          k = k - 1
        }
      }
      continue
    }

    if skip_stack.is_empty() && !in_head {
      if !is_close && tag_name == "a" {
        link_count = link_count + 1
      }
      if is_block_tag(tag_name) {
        raw_text.write_char('\n')
      }
    }
  }

  // Flush trailing visible text
  if raw_tag.is_empty() && text_start < len && skip_stack.is_empty() {
    if in_head && has_non_ascii_ws(src, text_start, len) {
      in_head = false
    }
    if !in_head {
      append_decoded_view(raw_text, src[text_start:len])
    }
  }

  let raw_str = raw_text.to_string()
  let lines : Array[String] = []
  for part in raw_str.split("\n") {
    let collapsed = collapse_line_whitespace(part.to_owned())
    if !collapsed.is_empty() {
      lines.push(collapsed)
    }
  }
  let text = lines.join("\n")
  let text_length = count_unicode_chars(text)
  let paragraph_count = lines.length()
  { title: title_opt, text, text_length, link_count, paragraph_count, }
}

///|
/// Extracts and cleans the document `<title>` from raw HTML bytes, ignoring `<title>`
/// tags inside comments, `<script>`, `<style>`, `<svg>`, `<noscript>`, or `<template>`.
pub fn extract_html_title(
  html_bytes : BytesView,
  max_scan_bytes~ : Int32 = 262144,
) -> String? {
  extract_html_text(html_bytes, max_scan_bytes~).title
}
