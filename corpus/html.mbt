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
  c == 9 ||
  c == 10 ||
  c == 13 ||
  c == 11 ||
  c == 12 ||
  c == 0x00A0 ||
  c == 0x3000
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
    } else {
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
fn decode_numeric_entity(raw : String, start : Int32, end : Int32) -> Char? {
  if start >= end {
    return None
  }
  let first = raw[start].to_int()
  let mut cp = 0
  if first == 120 || first == 88 {
    // Hexadecimal reference: &#x...; or &#X...;
    if start + 1 >= end {
      return None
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
        return None
      }
      if cp > 0x10FFFF {
        return None
      }
      cp = cp * 16 + digit
    }
  } else {
    // Decimal reference: &#...;
    for k in start..<end {
      let c = raw[k].to_int()
      if c < 48 || c > 57 {
        return None
      }
      if cp > 0x10FFFF {
        return None
      }
      cp = cp * 10 + (c - 48)
    }
  }
  if cp > 0 && cp <= 0x10FFFF && !(cp >= 0xD800 && cp <= 0xDFFF) {
    cp.to_char()
  } else {
    None
  }
}

///|
/// Decodes common named HTML entities (`&amp;`, `&lt;`, `&gt;`, `&quot;`, `&apos;`,
/// `&nbsp;`, `&mdash;`, `&ndash;`, `&hellip;`, `&copy;`, `&reg;`, `&trade;`,
/// curly quotes, `&bull;`, `&middot;`) and numeric decimal/hex character references
/// (`&#1234;`, `&#x1F680;`) in linear `O(N)` time while preserving invalid, surrogate,
/// or out-of-range references literally and keeping UTF-16 surrogate pairs intact.
pub fn decode_html_entities(raw : String) -> String {
  let len = raw.length()
  let sb = StringBuilder()
  let mut seg_start = 0
  let mut i = 0
  while i < len {
    if raw[i].to_int() == 38 {
      // Bound scan window to guarantee O(N) worst-case even on repeated '&'
      let max_end = if i + 16 < len { i + 16 } else { len }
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
          decode_named_entity(raw[i + 1:semi].to_owned())
        }
        match decoded {
          Some(ch) => {
            if i > seg_start {
              sb.write_view(raw[seg_start:i])
            }
            sb.write_char(ch)
            i = semi + 1
            seg_start = i
            continue
          }
          None => ()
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
fn is_skip_subtree_tag(tag : String) -> Bool {
  tag == "noscript" ||
  tag == "template" ||
  tag == "svg" ||
  tag == "iframe" ||
  tag == "nav" ||
  tag == "footer" ||
  tag == "aside" ||
  tag == "header"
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
fn finalize_title(raw_title : String) -> String? {
  let cleaned = collapse_line_whitespace(decode_html_entities(raw_title))
  if cleaned.is_empty() {
    None
  } else {
    Some(cleaned)
  }
}

///|
/// Extracts cleaned plain text, document `<title>`, link count, and non-empty block
/// paragraph count from raw HTML bytes in a single linear `O(N)` state-machine pass.
///
/// Strips comments, declarations, processing instructions, raw `<script>`/`<style>`
/// blocks, and boilerplate subtrees (`<noscript>`, `<template>`, `<svg>`, `<iframe>`,
/// `<nav>`, `<footer>`, `<aside>`, `<header>`), unwraps `<![CDATA[...]]>`, respects
/// quoted attribute values containing `>`, decodes HTML entities, and collapses
/// whitespace per paragraph line.
pub fn extract_html_text(
  html_bytes : BytesView,
  max_scan_bytes~ : Int32 = 1048576,
) -> ExtractedHtml {
  let bounded = if max_scan_bytes > 0 && html_bytes.length() > max_scan_bytes {
    html_bytes[0:max_scan_bytes]
  } else {
    html_bytes
  }
  let src = @utf8.decode_lossy(bounded)
  let len = src.length()

  let raw_text = StringBuilder()
  let mut title_buf = StringBuilder()
  let mut title_opt : String? = None
  let mut title_done = false
  let mut in_title = false
  let mut in_head = false
  let mut raw_tag = ""
  let mut skip_depth = 0
  let mut link_count = 0

  let mut text_start = 0
  let mut i = 0
  while i < len {
    if !raw_tag.is_empty() {
      // Raw-text mode for <script> and <style>: scan until matching </script> or </style>
      if src[i].to_int() == 60 &&
        i + 2 + raw_tag.length() <= len &&
        src[i + 1].to_int() == 47 &&
        ascii_match_lower_at(src, i + 2, raw_tag) {
        let after = i + 2 + raw_tag.length()
        let boundary = if after == len {
          true
        } else {
          let ac = src[after].to_int()
          is_ascii_ws_code(ac) || ac == 62 || ac == 47
        }
        if boundary {
          let mut j = after
          while j < len && src[j].to_int() != 62 {
            j = j + 1
          }
          i = if j < len { j + 1 } else { len }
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

    // Flush visible text before '<'
    if i > text_start && skip_depth == 0 {
      if in_title {
        title_buf.write_view(src[text_start:i])
      } else if !in_head {
        raw_text.write_view(src[text_start:i])
      }
    }

    if i + 1 >= len {
      if skip_depth == 0 {
        if in_title {
          title_buf.write_char('<')
        } else if !in_head {
          raw_text.write_char('<')
        }
      }
      text_start = len
      break
    }

    let next_code = src[i + 1].to_int()

    // HTML comment: <!-- ... -->
    if next_code == 33 &&
      i + 4 <= len &&
      src[i + 2].to_int() == 45 &&
      src[i + 3].to_int() == 45 {
      let mut j = i + 4
      let mut found = false
      while j + 2 < len {
        if src[j].to_int() == 45 &&
          src[j + 1].to_int() == 45 &&
          src[j + 2].to_int() == 62 {
          i = j + 3
          found = true
          break
        }
        j = j + 1
      }
      if !found {
        i = len
      }
      text_start = i
      continue
    }

    // CDATA section: <![CDATA[ ... ]]>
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
      if skip_depth == 0 && cdata_end > i + 9 {
        if in_title {
          title_buf.write_view(src[i + 9:cdata_end])
        } else if !in_head {
          raw_text.write_view(src[i + 9:cdata_end])
        }
      }
      i = if found { j + 3 } else { len }
      text_start = i
      continue
    }

    // Declaration: <!DOCTYPE ...> or <!...>
    if next_code == 33 {
      let mut j = i + 2
      let mut quote = 0
      while j < len {
        let c = src[j].to_int()
        if quote != 0 {
          if c == quote {
            quote = 0
          }
        } else if c == 34 || c == 39 {
          quote = c
        } else if c == 62 {
          break
        }
        j = j + 1
      }
      i = if j < len { j + 1 } else { len }
      text_start = i
      continue
    }

    // Processing instruction: <? ... ?>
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
        i = len
      }
      text_start = i
      continue
    }

    // Regular opening or closing tag
    let is_close = next_code == 47
    let name_start = if is_close { i + 2 } else { i + 1 }
    if name_start >= len || !is_ascii_alpha_code(src[name_start].to_int()) {
      // Bare '<' not starting a valid tag name: preserve literally
      if skip_depth == 0 {
        if in_title {
          title_buf.write_char('<')
        } else if !in_head {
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

    // Scan to closing '>' while respecting quoted attribute values ("..." and '...')
    let mut j = name_end
    let mut quote = 0
    let mut last_non_ws = 0
    while j < len {
      let c = src[j].to_int()
      if quote != 0 {
        if c == quote {
          quote = 0
        }
      } else if c == 34 || c == 39 {
        quote = c
        last_non_ws = c
      } else if c == 62 {
        break
      } else if !is_ascii_ws_code(c) {
        last_non_ws = c
      }
      j = j + 1
    }
    let self_closing = !is_close && last_non_ws == 47
    i = if j < len { j + 1 } else { len }
    text_start = i

    // Track <head> metadata region so non-<title> head content never leaks into body text
    if tag_name == "head" {
      if !is_close && !self_closing {
        in_head = true
      } else if is_close {
        in_head = false
      }
    } else if !is_close && tag_name == "body" {
      in_head = false
    }

    // Guard against unclosed <title> swallowing <body>
    if in_title &&
      ((is_close && tag_name == "head") || (!is_close && tag_name == "body")) {
      in_title = false
      match finalize_title(title_buf.to_string()) {
        Some(t) => {
          title_opt = Some(t)
          title_done = true
        }
        None => title_buf = StringBuilder()
      }
    }

    // Raw-text containers: <script> and <style>
    if !is_close &&
      !self_closing &&
      (tag_name == "script" || tag_name == "style") {
      raw_tag = tag_name
      continue
    }

    // Document <title> handling (ignored inside skip subtrees, comments, script/style)
    if tag_name == "title" {
      if !is_close && !self_closing {
        if skip_depth == 0 && !title_done && !in_title {
          in_title = true
        }
      } else if is_close && in_title {
        in_title = false
        match finalize_title(title_buf.to_string()) {
          Some(t) => {
            title_opt = Some(t)
            title_done = true
          }
          None => title_buf = StringBuilder()
        }
      }
      continue
    }

    // Boilerplate / non-content subtree depth tracking
    if is_skip_subtree_tag(tag_name) {
      if !is_close && !self_closing {
        skip_depth = skip_depth + 1
      } else if is_close && skip_depth > 0 {
        skip_depth = skip_depth - 1
      }
      continue
    }

    if skip_depth == 0 && !in_title && !in_head {
      if !is_close && tag_name == "a" {
        link_count = link_count + 1
      }
      if is_block_tag(tag_name) {
        raw_text.write_char('\n')
      }
    }
  }

  // Flush trailing visible text
  if raw_tag.is_empty() && text_start < len && skip_depth == 0 {
    if in_title {
      title_buf.write_view(src[text_start:len])
      if !title_done {
        match finalize_title(title_buf.to_string()) {
          Some(t) => title_opt = Some(t)
          None => ()
        }
      }
    } else if !in_head {
      raw_text.write_view(src[text_start:len])
    }
  }

  let raw_str = raw_text.to_string()
  let lines : Array[String] = []
  for part in raw_str.split("\n") {
    let decoded = decode_html_entities(part.to_owned())
    let collapsed = collapse_line_whitespace(decoded)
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
